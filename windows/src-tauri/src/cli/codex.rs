use super::{choices, event, message, ApprovalQueue};
use crate::protocol::{Action, Launch, Protocol, Turn, Usage};
use serde_json::{json, Map, Value};
use std::collections::HashMap;

const MODEL: &str = "gpt-6.3-astra";
const INIT: u64 = 1;
const SANDBOX: u64 = 2;
const CONFIG: u64 = 3;
const THREAD: u64 = 4;
const TURN: u64 = 5;

pub(super) fn start(turn: &Turn) -> (Launch, Box<dyn Protocol>) {
    let mut args = vec!["app-server".into(), "--listen".into(), "stdio://".into()];
    if turn.read_only {
        for feature in [
            "apps",
            "plugins",
            "hooks",
            "browser_use",
            "in_app_browser",
            "computer_use",
            "image_generation",
            "multi_agent",
            "multi_agent_v2",
            "skill_mcp_dependency_install",
        ] {
            args.extend(["--disable".into(), feature.into()]);
        }
    }
    let launch = Launch {
        args,
        initial: vec![rpc(
            INIT,
            "initialize",
            json!({"clientInfo": {"name": "council", "title": "Council", "version": env!("CARGO_PKG_VERSION")}}),
        )],
        ..Launch::default()
    };
    let protocol = Codex {
        turn: turn.clone(),
        request: INIT,
        thread_id: None,
        turn_id: None,
        pending: ApprovalQueue::new(),
        files: HashMap::new(),
        last_delta: String::new(),
        last_answer: String::new(),
        partial_answer: Vec::new(),
        final_answer: Vec::new(),
        total_tokens: None,
        usage: Usage::default(),
    };
    (launch, Box::new(protocol))
}

struct Codex {
    turn: Turn,
    request: u64,
    thread_id: Option<String>,
    turn_id: Option<String>,
    pending: ApprovalQueue<Approval>,
    files: HashMap<String, Value>,
    last_delta: String,
    last_answer: String,
    partial_answer: Vec<String>,
    final_answer: Vec<String>,
    total_tokens: Option<u64>,
    usage: Usage,
}

struct Approval {
    id: Value,
    kind: ApprovalKind,
}

enum ApprovalKind {
    Tool,
    Legacy,
    Permissions(Value),
}

impl Protocol for Codex {
    fn on_line(&mut self, line: &str) -> Vec<Action> {
        let data = match event(line, "Codex") {
            Ok(Some(data)) => data,
            Ok(None) => return Vec::new(),
            Err(actions) => return actions,
        };
        match (data["method"].as_str(), data.get("id")) {
            (Some(method), Some(id)) => self.server_request(method, id, &data["params"]),
            (Some(method), None) => self.notification(method, &data["params"]),
            (None, Some(id)) if id.as_u64() == Some(self.request) => self.response(data),
            _ => Vec::new(),
        }
    }

    fn approve(&mut self, id: &str, choice: &str) -> Vec<Action> {
        let Some(approval) = self.pending.take(id, choice) else {
            return Vec::new();
        };
        let mut actions = vec![self.decision(&approval, choice == "allow")];
        actions.extend(self.pending.next());
        actions
    }
}

impl Codex {
    fn response(&mut self, data: Value) -> Vec<Action> {
        if let Some(error) = message(&data["error"]) {
            return vec![Action::Error(error)];
        }
        let Some(result) = data.get("result").filter(|result| result.is_object()) else {
            return vec![Action::Error("Codex returned an invalid response.".into())];
        };
        match self.request {
            INIT => {
                let windows = result["platformFamily"] == "windows";
                if cfg!(windows) && !windows {
                    return vec![Action::Error(
                        "Council requires a native Windows Codex CLI.".into(),
                    )];
                }
                let next = if windows {
                    self.request = SANDBOX;
                    Action::Send(json!({"id": SANDBOX, "method": "windowsSandbox/readiness"}))
                } else {
                    self.prepare_thread()
                };
                vec![Action::Send(json!({"method": "initialized"})), next]
            }
            SANDBOX => {
                if result["status"] != "ready" {
                    return vec![Action::Error(
                        "Codex's Windows sandbox needs setup. Run Codex in a terminal and complete its sandbox setup, then retry.".into()
                    )];
                }
                vec![self.prepare_thread()]
            }
            CONFIG => {
                let Some(config) = result["config"].as_object() else {
                    return vec![Action::Error(
                        "Codex could not verify its reviewer configuration.".into(),
                    )];
                };
                let mut disabled = Map::new();
                if let Some(servers) = config.get("mcp_servers") {
                    let Some(servers) = servers.as_object() else {
                        return vec![Action::Error(
                            "Codex could not verify its MCP configuration.".into(),
                        )];
                    };
                    for name in servers.keys() {
                        disabled.insert(name.clone(), json!({"enabled": false}));
                    }
                }
                vec![self.open_thread(disabled)]
            }
            THREAD => self.begin_turn(result),
            TURN => {
                if self.identify_turn(&result["turn"]) {
                    self.request = 0;
                    Vec::new()
                } else {
                    vec![Action::Error("Codex returned an invalid turn ID.".into())]
                }
            }
            _ => Vec::new(),
        }
    }

    fn prepare_thread(&mut self) -> Action {
        if self.turn.read_only {
            self.request = CONFIG;
            Action::Send(rpc(
                CONFIG,
                "config/read",
                json!({"cwd": self.turn.cwd, "includeLayers": false}),
            ))
        } else {
            self.open_thread(Map::new())
        }
    }

    fn open_thread(&mut self, disabled_mcp: Map<String, Value>) -> Action {
        let read_only = self.turn.read_only;
        let mut params = json!({
            "cwd": self.turn.cwd,
            "model": MODEL,
            "approvalPolicy": if read_only { "never" } else { "on-request" },
            "approvalsReviewer": "user",
            "sandbox": if read_only { "read-only" } else { "workspace-write" },
            "config": {}
        });
        if self.turn.effort != "default" {
            params["config"]["model_reasoning_effort"] = json!(self.turn.effort);
        }
        if read_only {
            params["config"]["mcp_servers"] = Value::Object(disabled_mcp);
            params["config"]["web_search"] = json!(if self.turn.web_check {
                "live"
            } else {
                "disabled"
            });
            params["config"]["project_doc_max_bytes"] = json!(0);
        } else {
            params["config"]["sandbox_workspace_write"] = json!({
                "writable_roots": [],
                "network_access": false,
                "exclude_tmpdir_env_var": true,
                "exclude_slash_tmp": true
            });
        }
        self.request = THREAD;
        let method = if let Some(id) = &self.turn.resume {
            params["threadId"] = json!(id);
            params["excludeTurns"] = json!(true);
            "thread/resume"
        } else {
            "thread/start"
        };
        Action::Send(rpc(THREAD, method, params))
    }

    fn begin_turn(&mut self, result: &Value) -> Vec<Action> {
        if result["model"] != MODEL {
            return vec![Action::Error(format!(
                "Codex could not confirm the selected model {MODEL}."
            ))];
        }
        let read_only = self.turn.read_only;
        let requested = if read_only {
            "readOnly"
        } else {
            "workspaceWrite"
        };
        let sandbox = &result["sandbox"];
        let has_extra_roots = sandbox["writableRoots"].as_array().is_some_and(|roots| {
            roots
                .iter()
                .any(|root| root.as_str() != Some(&self.turn.cwd))
        });
        if sandbox["type"] != requested
            || sandbox["networkAccess"] == true
            || has_extra_roots
            || result["approvalPolicy"] != if read_only { "never" } else { "on-request" }
            || result["approvalsReviewer"] != "user"
        {
            return vec![Action::Error(
                "Codex could not confirm the requested sandbox and approval settings.".into(),
            )];
        }
        let Some(id) = result["thread"]["id"].as_str().filter(|id| !id.is_empty()) else {
            return vec![Action::Error("Codex returned an invalid thread ID.".into())];
        };
        if self
            .turn
            .resume
            .as_deref()
            .is_some_and(|resume| resume != id)
        {
            return vec![Action::Error(
                "Codex opened a different thread from the saved session.".into(),
            )];
        }
        self.thread_id = Some(id.into());
        self.request = TURN;
        vec![Action::Send(rpc(
            TURN,
            "turn/start",
            json!({
                "threadId": id,
                "input": [{"type": "text", "text": self.turn.prompt, "text_elements": []}],
            }),
        ))]
    }

    fn identify_turn(&mut self, turn: &Value) -> bool {
        let Some(id) = turn["id"].as_str().filter(|id| !id.is_empty()) else {
            return false;
        };
        if let Some(current) = &self.turn_id {
            return current == id;
        }
        self.turn_id = Some(id.into());
        true
    }

    fn notification(&mut self, method: &str, params: &Value) -> Vec<Action> {
        if self.thread_id.is_none() || params["threadId"].as_str() != self.thread_id.as_deref() {
            return Vec::new();
        }
        if method == "turn/started" && self.request == TURN {
            self.identify_turn(&params["turn"]);
            return Vec::new();
        }
        if method == "serverRequest/resolved" {
            return self.pending.cancel(&params["requestId"].to_string());
        }
        let turn_id = params["turnId"]
            .as_str()
            .or_else(|| params["turn"]["id"].as_str());
        if self.turn_id.is_none() || self.turn_id.as_deref() != turn_id {
            return Vec::new();
        }
        match method {
            "item/agentMessage/delta" => params["delta"]
                .as_str()
                .filter(|delta| !delta.is_empty())
                .map(|delta| {
                    let item_id = params["itemId"].as_str().unwrap_or_default();
                    let mut text = String::new();
                    if self.last_delta != item_id {
                        if !self.last_delta.is_empty() {
                            text.push_str("\n\n");
                        }
                        self.last_delta = item_id.into();
                    }
                    text.push_str(delta);
                    vec![Action::Delta(text)]
                })
                .unwrap_or_default(),
            "item/started" => self.item_started(&params["item"]).into_iter().collect(),
            "item/completed" => {
                self.collect_answer(&params["item"]);
                Vec::new()
            }
            "thread/tokenUsage/updated" => {
                self.update_usage(&params["tokenUsage"]);
                Vec::new()
            }
            "turn/completed" => self.finish(&params["turn"]),
            "error" if params["willRetry"] == false => vec![Action::Error(
                message(&params["error"])
                    .unwrap_or_else(|| "Codex could not complete the reply.".into()),
            )],
            _ => Vec::new(),
        }
    }

    fn item_started(&mut self, item: &Value) -> Option<Action> {
        let status = match item["type"].as_str()? {
            "commandExecution" => "Running a command",
            "fileChange" => {
                if let (Some(id), Some(changes)) = (item["id"].as_str(), item.get("changes")) {
                    self.files.insert(id.into(), changes.clone());
                }
                "Applying file changes"
            }
            "mcpToolCall" => {
                return Some(Action::Status(format!(
                    "Using {}",
                    item["tool"].as_str().unwrap_or("a tool")
                )))
            }
            "webSearch" => "Searching the web",
            "contextCompaction" => "Compacting session context",
            _ => return None,
        };
        Some(Action::Status(status.into()))
    }

    fn collect_answer(&mut self, item: &Value) {
        if item["type"] != "agentMessage" {
            return;
        }
        let Some(text) = item["text"].as_str().filter(|text| !text.trim().is_empty()) else {
            return;
        };
        match item["phase"].as_str() {
            Some("commentary") => {}
            Some("final_answer") => push_unique(&mut self.final_answer, text),
            Some("partial_answer") => push_unique(&mut self.partial_answer, text),
            _ => text.clone_into(&mut self.last_answer),
        }
    }

    fn update_usage(&mut self, token_usage: &Value) {
        let last = &token_usage["last"];
        let total = &token_usage["total"];
        let reported_total = total["totalTokens"].as_u64();
        if reported_total != self.total_tokens || reported_total.is_none() {
            self.usage.input = add_count(self.usage.input, last["inputTokens"].as_u64());
            self.usage.output = add_count(self.usage.output, last["outputTokens"].as_u64());
            self.usage.cached = add_count(self.usage.cached, last["cachedInputTokens"].as_u64());
            self.total_tokens = reported_total;
        }
        self.usage.context_used = last["totalTokens"].as_u64();
        self.usage.context_size = token_usage["modelContextWindow"].as_u64();
    }

    fn finish(&mut self, turn: &Value) -> Vec<Action> {
        if turn["status"] != "completed" {
            let fallback = if turn["status"] == "interrupted" {
                "Codex interrupted the turn."
            } else {
                "Codex could not complete the reply."
            };
            return vec![Action::Error(
                message(&turn["error"]).unwrap_or_else(|| fallback.into()),
            )];
        }
        if let Some(items) = turn["items"].as_array() {
            for item in items {
                self.collect_answer(item);
            }
        }
        let text = if !self.final_answer.is_empty() {
            self.final_answer.join("\n\n")
        } else if !self.last_answer.is_empty() {
            std::mem::take(&mut self.last_answer)
        } else {
            self.partial_answer.join("\n\n")
        };
        if text.is_empty() {
            return vec![Action::Error(
                "Codex completed the turn without a reply.".into(),
            )];
        }
        vec![Action::Done {
            text,
            session: self.thread_id.clone(),
            usage: self.usage.clone(),
        }]
    }

    fn server_request(&mut self, method: &str, id: &Value, params: &Value) -> Vec<Action> {
        let (label, details, kind) = match method {
            "item/commandExecution/requestApproval" => {
                let has_command = params["command"]
                    .as_str()
                    .is_some_and(|cmd| !cmd.is_empty());
                let has_network = params["networkApprovalContext"]["host"].is_string();
                (
                    "Command approval",
                    has_command || has_network,
                    ApprovalKind::Tool,
                )
            }
            "item/fileChange/requestApproval" => (
                "File change approval",
                params["grantRoot"].is_string()
                    || self
                        .files
                        .contains_key(params["itemId"].as_str().unwrap_or("")),
                ApprovalKind::Tool,
            ),
            "execCommandApproval" => (
                "Command approval",
                params["command"].is_array(),
                ApprovalKind::Legacy,
            ),
            "applyPatchApproval" => (
                "File change approval",
                params["fileChanges"].is_object(),
                ApprovalKind::Legacy,
            ),
            "item/permissions/requestApproval" => {
                let permissions = &params["permissions"];
                let displayed = permissions.as_object().is_some_and(|fields| {
                    !fields.is_empty()
                        && fields
                            .keys()
                            .all(|key| matches!(key.as_str(), "network" | "fileSystem"))
                });
                (
                    "Additional permissions",
                    displayed,
                    ApprovalKind::Permissions(permissions.clone()),
                )
            }
            "mcpServer/elicitation/request" => {
                return vec![Action::Send(
                    json!({"id": id, "result": {"action": "decline"}}),
                )];
            }
            _ => {
                return vec![Action::Send(json!({
                    "id": id, "error": {"code": -32601, "message": "Unsupported request"}
                }))];
            }
        };
        let correct_thread = if matches!(kind, ApprovalKind::Legacy) {
            params["conversationId"].as_str() == self.thread_id.as_deref()
        } else {
            params["threadId"].as_str() == self.thread_id.as_deref()
                && params["turnId"].as_str() == self.turn_id.as_deref()
        };
        let allow = if matches!(kind, ApprovalKind::Permissions(_)) {
            "Allow for this turn"
        } else {
            "Allow once"
        };
        let approval = Approval {
            id: id.clone(),
            kind,
        };
        if self.turn.read_only || self.turn_id.is_none() || !correct_thread || !details {
            return vec![self.decision(&approval, false)];
        }
        let mut visible = Map::new();
        for field in [
            "command",
            "cwd",
            "reason",
            "fileChanges",
            "grantRoot",
            "networkApprovalContext",
            "permissions",
        ] {
            if let Some(value) = params.get(field).filter(|value| !value.is_null()) {
                visible.insert(field.into(), value.clone());
            }
        }
        if let Some(changes) = self.files.get(params["itemId"].as_str().unwrap_or("")) {
            visible.insert("changes".into(), changes.clone());
        }
        let description = format!(
            "{label}\n{}",
            serde_json::to_string_pretty(&visible).unwrap_or_default()
        );
        self.pending
            .push(id.to_string(), description, choices(allow), approval)
    }

    fn decision(&self, approval: &Approval, allow: bool) -> Action {
        let result = match (&approval.kind, allow) {
            (ApprovalKind::Permissions(permissions), true) => {
                json!({"permissions": permissions, "scope": "turn"})
            }
            (ApprovalKind::Permissions(_), false) => json!({"permissions": {}, "scope": "turn"}),
            (ApprovalKind::Legacy, true) => json!({"decision": "approved"}),
            (ApprovalKind::Legacy, false) => {
                json!({"decision": {"denied": {"rejection": "The user or Council denied this request."}}})
            }
            (ApprovalKind::Tool, true) => json!({"decision": "accept"}),
            (ApprovalKind::Tool, false) => json!({"decision": "decline"}),
        };
        Action::Send(json!({"id": approval.id, "result": result}))
    }
}

fn rpc(id: u64, method: &str, params: Value) -> Value {
    json!({"id": id, "method": method, "params": params})
}

fn push_unique(parts: &mut Vec<String>, text: &str) {
    if !parts.iter().any(|part| part == text) {
        parts.push(text.into());
    }
}

fn add_count(previous: Option<u64>, next: Option<u64>) -> Option<u64> {
    next.map(|next| previous.unwrap_or(0).saturating_add(next))
        .or(previous)
}
