use crate::protocol::{Action, Choice, Launch, Protocol, Resources, Turn, Usage};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet, VecDeque};
use std::path::{Path, PathBuf};

const DEEPSEEK_MODEL: &str = "~deepseek/deepseek-flash-latest";
const GEMINI_MODEL: &str = "gemini-4-neon";
const GEMINI_EXTRA_HIGH: &str = "gemini-4-neon-xhigh";
const GEMINI_TIER: &str = "g1-pro-tier";
const GEMINI_LOGIN: &str = "Run agy login with your Google AI Pro account.";
const GEMINI_MODEL_HINT: &str =
    "Gemini Neon Extra High is unavailable. Check agy models and your Google AI Pro plan.";

#[derive(Clone, Copy, PartialEq, Eq)]
enum Member {
    DeepSeek,
    Gemini,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Phase {
    Initialize,
    OpenSession,
    SelectModel,
    Prompt,
    Finished,
}

struct Acp {
    member: Member,
    turn: Turn,
    servers: Value,
    phase: Phase,
    request_id: u64,
    session: Option<String>,
    answer: String,
    message_id: Option<String>,
    usage: Usage,
    tools: HashMap<String, Value>,
    approvals: VecDeque<Approval>,
    approval_number: u64,
}

struct Approval {
    id: String,
    request_id: Value,
    description: String,
    choices: Vec<PermissionChoice>,
}

struct PermissionChoice {
    choice: Choice,
    option_id: Option<String>,
}

impl Approval {
    fn action(&self) -> Action {
        Action::Permission {
            id: self.id.clone(),
            description: self.description.clone(),
            choices: self
                .choices
                .iter()
                .map(|item| item.choice.clone())
                .collect(),
        }
    }
}

pub fn start(turn: &Turn, resources: &Resources) -> Result<(Launch, Box<dyn Protocol>), String> {
    let member = match turn.member.as_str() {
        "deepseek" => Member::DeepSeek,
        "gemini" => Member::Gemini,
        _ => return Err("This member does not use ACP.".into()),
    };
    if turn.prompt.trim().is_empty() {
        return Err("Enter a prompt before starting the member.".into());
    }
    if turn
        .resume
        .as_deref()
        .is_some_and(|id| !valid_session_id(id))
    {
        return Err("The saved member session ID is invalid.".into());
    }

    let mut launch = Launch::default();
    let servers = match member {
        Member::DeepSeek => {
            let patch = path(&resources.patch, "the bundled DeepSeek OpenRouter profile")?;
            let node = resources
                .node
                .as_deref()
                .ok_or("Install Node.js to enable DeepSeek web search.")?;
            let search = resources
                .search
                .as_deref()
                .ok_or("Install pi-web-access in ~/.pi/agent/npm to enable DeepSeek web search.")?;
            let home = std::env::var_os("DSH_HOME")
                .filter(|home| !home.is_empty())
                .map(PathBuf::from)
                .unwrap_or_else(|| resources.home.join(".dsh"));
            launch.args = vec!["--profile".into(), "acp".into(), "--patch".into(), patch];
            launch.env = vec![
                ("DSH_TELEMETRY_DISABLED".into(), "1".into()),
                (
                    "DSH_PERMISSION_MODE".into(),
                    if turn.read_only {
                        "read-only"
                    } else {
                        "workspace-write"
                    }
                    .into(),
                ),
            ];
            json!([{
                "name": "web",
                "command": path(node, "Node.js")?,
                "args": [
                    format!("--env-file-if-exists={}", path(&home.join(".env"), "the DSH environment file")?),
                    path(search, "the pi-web-access entry point")?
                ],
                "env": [{
                    "name": "PI_CODING_AGENT_DIR",
                    "value": path(&home.join("web-search"), "the DSH web search settings folder")?
                }]
            }])
        }
        Member::Gemini => {
            launch.args = vec![
                "acp".into(),
                "--process-per-session".into(),
                "--disable-telemetry".into(),
            ];
            if turn.read_only {
                launch.args.extend([
                    "--sandbox".into(),
                    "--include-default-customizations=false".into(),
                ]);
            } else if turn.yolo {
                launch.args.push("--dangerously-skip-permissions".into());
            }
            json!([])
        }
    };

    let mut adapter = Acp {
        member,
        turn: turn.clone(),
        servers,
        phase: Phase::Initialize,
        request_id: 0,
        session: None,
        answer: String::new(),
        message_id: None,
        usage: Usage::default(),
        tools: HashMap::new(),
        approvals: VecDeque::new(),
        approval_number: 0,
    };
    launch.initial.push(adapter.request(
        Phase::Initialize,
        "initialize",
        json!({"protocolVersion": 1, "clientCapabilities": {}}),
    ));
    Ok((launch, Box::new(adapter)))
}

fn path(path: &Path, description: &str) -> Result<String, String> {
    path.to_str()
        .filter(|path| !path.is_empty() && !path.contains('\0'))
        .map(str::to_owned)
        .ok_or_else(|| format!("Could not use the path to {description}."))
}

fn valid_session_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 512 && id.trim() == id && !id.chars().any(hidden)
}

fn hidden(ch: char) -> bool {
    ch.is_control()
        || matches!(ch,
            '\u{00ad}' | '\u{061c}' | '\u{180e}' | '\u{200b}'..='\u{200f}' |
            '\u{2028}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{feff}')
}

fn config<'a>(response: &'a Value, id: &str) -> Option<&'a str> {
    let options = response["configOptions"].as_array()?;
    let mut matches = options.iter().filter(|option| option["id"] == id);
    let current = matches.next()?["currentValue"].as_str()?;
    matches.next().is_none().then_some(current)
}

fn rpc_request_id(id: &Value) -> bool {
    id.is_string() || id.is_i64() || id.is_u64()
}

fn permission_response(id: &Value, option_id: Option<&str>) -> Action {
    let outcome = match option_id {
        Some(option_id) => json!({"outcome": "selected", "optionId": option_id}),
        None => json!({"outcome": "cancelled"}),
    };
    Action::Send(json!({"jsonrpc": "2.0", "id": id, "result": {"outcome": outcome}}))
}

impl Acp {
    fn request(&mut self, phase: Phase, method: &str, params: Value) -> Value {
        self.phase = phase;
        self.request_id += 1;
        json!({"jsonrpc": "2.0", "id": self.request_id, "method": method, "params": params})
    }

    fn fail(&mut self, message: impl Into<String>) -> Vec<Action> {
        self.phase = Phase::Finished;
        self.approvals.clear();
        vec![Action::Error(message.into())]
    }

    fn begin_prompt(&mut self) -> Vec<Action> {
        let status = match self.member {
            Member::DeepSeek => "DeepSeek · OpenRouter · Web search configured",
            Member::Gemini if self.turn.yolo && !self.turn.read_only => {
                "Gemini Neon · Extra High · Google AI Pro · YOLO"
            }
            Member::Gemini => "Gemini Neon · Extra High · Google AI Pro",
        };
        let params = json!({
            "sessionId": self.session,
            "prompt": [{"type": "text", "text": self.turn.prompt}]
        });
        vec![
            Action::Status(status.into()),
            Action::Send(self.request(Phase::Prompt, "session/prompt", params)),
        ]
    }

    fn response(&mut self, message: &Value) -> Vec<Action> {
        if message["id"].as_u64() != Some(self.request_id) {
            return Vec::new();
        }
        if let Some(error) = message.get("error").filter(|error| !error.is_null()) {
            // Provider diagnostics may contain request text, tool input or credentials.
            let code = error["code"].as_i64();
            let hint = match self.member {
                Member::DeepSeek => {
                    "Check the DeepSeek OpenRouter profile, credentials and connection."
                }
                Member::Gemini if code == Some(-32000) => GEMINI_LOGIN,
                Member::Gemini => "Check agy login --status, agy models and agy usage.",
            };
            let operation = match self.phase {
                Phase::OpenSession if self.turn.resume.is_some() => {
                    "Could not resume the saved member session"
                }
                _ => "Member request failed",
            };
            let detail = code.map_or_else(String::new, |code| format!(" ({code})"));
            return self.fail(format!("{operation}{detail}. {hint}"));
        }
        let result = &message["result"];
        match self.phase {
            Phase::Initialize => {
                if result["protocolVersion"].as_u64() != Some(1) {
                    return self.fail("This member did not confirm ACP protocol version 1.");
                }
                let mut params = json!({"cwd": self.turn.cwd, "mcpServers": self.servers});
                let method = match &self.turn.resume {
                    Some(id) => {
                        params["sessionId"] = json!(id);
                        "session/resume"
                    }
                    None => "session/new",
                };
                vec![Action::Send(self.request(
                    Phase::OpenSession,
                    method,
                    params,
                ))]
            }
            Phase::OpenSession => self.configure(result),
            Phase::SelectModel => {
                if config(result, "model") == Some(GEMINI_MODEL)
                    && config(result, "thought_level") == Some("xhigh")
                {
                    self.begin_prompt()
                } else {
                    self.fail(GEMINI_MODEL_HINT)
                }
            }
            Phase::Prompt => self.finish(result),
            Phase::Finished => Vec::new(),
        }
    }

    fn configure(&mut self, result: &Value) -> Vec<Action> {
        let returned = &result["sessionId"];
        let id = match self.turn.resume.as_deref() {
            Some(saved) if returned.is_null() || returned.as_str() == Some(saved) => Some(saved),
            Some(_) => None,
            None => returned.as_str().filter(|id| valid_session_id(id)),
        };
        let Some(id) = id else {
            return self.fail("The member did not return the expected session ID.");
        };
        self.session = Some(id.to_owned());
        match self.member {
            Member::DeepSeek => {
                let expected = json!(["openrouter", DEEPSEEK_MODEL]).to_string();
                if config(result, "model") == Some(expected.as_str()) {
                    self.begin_prompt()
                } else {
                    self.fail("DeepSeek did not confirm the pinned OpenRouter model. Check the DeepSeek profile.")
                }
            }
            Member::Gemini => {
                if result
                    .pointer("/_meta/antigravity/tier/id")
                    .and_then(Value::as_str)
                    != Some(GEMINI_TIER)
                {
                    return self.fail(format!("Google AI Pro was not confirmed. {GEMINI_LOGIN}"));
                }
                let params =
                    json!({"sessionId": id, "configId": "model", "value": GEMINI_EXTRA_HIGH});
                vec![Action::Send(self.request(
                    Phase::SelectModel,
                    "session/set_config_option",
                    params,
                ))]
            }
        }
    }

    fn finish(&mut self, result: &Value) -> Vec<Action> {
        if result["stopReason"] != "end_turn" {
            let message = match result["stopReason"].as_str() {
                Some("cancelled") => "The member cancelled this turn.",
                Some("max_tokens") => "The member reached its token limit before finishing.",
                Some("max_turn_requests") => {
                    "The member reached its request limit before finishing."
                }
                Some("refusal") => "The member declined this request.",
                _ => "The member stopped before completing its reply.",
            };
            return self.fail(message);
        }
        self.record_tokens(&result["usage"]);
        let answer = self.answer.trim();
        if answer.is_empty() {
            return self.fail("The member did not return a final answer.");
        }
        self.phase = Phase::Finished;
        self.approvals.clear();
        vec![Action::Done {
            text: answer.into(),
            session: self.session.take(),
            usage: self.usage.clone(),
        }]
    }

    fn is_active_session(&self, params: &Value) -> bool {
        self.phase == Phase::Prompt && params["sessionId"].as_str() == self.session.as_deref()
    }

    fn update(&mut self, update: &Value) -> Vec<Action> {
        match update["sessionUpdate"].as_str() {
            Some("usage_update") => self.record_usage(update),
            Some("agent_message_chunk") if update["content"]["type"] == "text" => {
                if let Some(text) = update["content"]["text"].as_str() {
                    let id = update["messageId"].as_str();
                    if id != self.message_id.as_deref() {
                        self.answer.clear();
                        self.message_id = id.map(str::to_owned);
                    }
                    self.answer.push_str(text);
                }
            }
            Some("tool_call") => {
                // Text before a tool call is progress and should never enter the transcript.
                self.answer.clear();
                if let Some(id) = update["toolCallId"].as_str() {
                    self.tools.insert(id.to_owned(), update.clone());
                }
                return vec![Action::Status(format!("{} started", tool_name(update)))];
            }
            Some("tool_call_update") => {
                if let Some(status @ ("completed" | "failed")) = update["status"].as_str() {
                    let tool = update["toolCallId"]
                        .as_str()
                        .and_then(|id| self.tools.remove(id));
                    return vec![Action::Status(format!(
                        "{} {status}",
                        tool_name(tool.as_ref().unwrap_or(update))
                    ))];
                }
                if let (Some(id), Some(fields)) =
                    (update["toolCallId"].as_str(), update.as_object())
                {
                    let tool = self.tools.entry(id.to_owned()).or_insert_with(|| json!({}));
                    if let Some(tool) = tool.as_object_mut() {
                        tool.extend(
                            fields
                                .iter()
                                .filter(|(_, value)| !value.is_null())
                                .map(|(name, value)| (name.clone(), value.clone())),
                        );
                    }
                }
            }
            _ => {}
        }
        Vec::new()
    }

    fn record_usage(&mut self, update: &Value) {
        if let (Some(used), Some(size)) = (update["used"].as_u64(), update["size"].as_u64()) {
            if size > 0 {
                self.usage.context_used = Some(used);
                self.usage.context_size = Some(size);
            }
        }
        if self.member == Member::Gemini {
            if let Some(usage) = update.pointer("/_meta/antigravity/turnUsage") {
                self.record_tokens(usage);
            }
        } else if let (Some(cost), Some(currency)) = (
            update["cost"]["amount"].as_f64(),
            update["cost"]["currency"].as_str(),
        ) {
            if cost.is_finite()
                && cost >= 0.0
                && currency.len() == 3
                && currency.bytes().all(|byte| byte.is_ascii_uppercase())
            {
                self.usage.cost = Some(cost);
                self.usage.currency = Some(currency.into());
            }
        }
    }

    fn record_tokens(&mut self, usage: &Value) {
        let (Some(total), Some(output)) = (
            usage["totalTokens"].as_u64(),
            usage["outputTokens"].as_u64(),
        ) else {
            return;
        };
        let Some(input) = total.checked_sub(output) else {
            return;
        };
        let cache_key = match self.member {
            Member::DeepSeek => {
                if usage["inputTokens"]
                    .as_u64()
                    .is_none_or(|reported| reported > input)
                {
                    return;
                }
                "cacheReadTokens"
            }
            Member::Gemini => "cachedReadTokens",
        };
        self.usage.input = Some(input);
        self.usage.output = Some(output);
        let cached = usage[cache_key].as_u64().filter(|cached| *cached <= input);
        self.usage.cached = cached.or(self.usage.cached.filter(|cached| *cached <= input));
    }

    fn permission(&mut self, id: &Value, params: &Value) -> Vec<Action> {
        if self
            .approvals
            .iter()
            .any(|approval| approval.request_id == *id)
        {
            return Vec::new();
        }
        let tool = &params["toolCall"];
        let (Some(tool_id), Some(options)) =
            (tool["toolCallId"].as_str(), params["options"].as_array())
        else {
            return vec![permission_response(id, None)];
        };
        let mut ids = HashSet::new();
        if !self.is_active_session(params)
            || tool_id.trim().is_empty()
            || options.is_empty()
            || options.len() > 32
            || options.iter().any(|option| {
                !option["optionId"]
                    .as_str()
                    .is_some_and(|option_id| !option_id.trim().is_empty() && ids.insert(option_id))
                    || option["kind"].as_str().is_none_or(str::is_empty)
            })
        {
            return vec![permission_response(id, None)];
        }

        let first_option = |kind: &str| {
            options
                .iter()
                .find(|option| option["kind"] == kind)
                .and_then(|option| option["optionId"].as_str())
        };
        let deny = first_option("reject_once");
        if self.turn.read_only {
            return vec![permission_response(id, deny)];
        }

        let prior = self.tools.get(tool_id).unwrap_or(&Value::Null);
        let title = tool
            .get("title")
            .and_then(Value::as_str)
            .or_else(|| prior["title"].as_str())
            .unwrap_or_else(|| tool_name(tool));
        let mut description = visible_title(title);
        let raw_input = tool
            .get("rawInput")
            .filter(|input| !input.is_null())
            .or_else(|| prior.get("rawInput").filter(|input| !input.is_null()));
        if let Some(input) = raw_input {
            description.push('\n');
            description.push_str(&visible_title(&input.to_string()));
        }
        let mut choices = Vec::new();
        if description.chars().count() > 8192 {
            description = format!(
                "{} requested. The full request exceeds the review limit.",
                tool_name(tool)
            );
        } else {
            if let Some(option) = first_option("allow_once") {
                choices.push(permission_choice("allow-once", "Allow once", Some(option)));
            }
            if self.member == Member::Gemini && !self.turn.yolo {
                choices.extend(always_choices(options));
            }
        }
        choices.push(permission_choice("deny", "Deny", deny));
        self.approval_number += 1;
        self.approvals.push_back(Approval {
            id: self.approval_number.to_string(),
            request_id: id.clone(),
            description,
            choices,
        });
        if self.approvals.len() == 1 {
            self.approvals
                .front()
                .map(Approval::action)
                .into_iter()
                .collect()
        } else {
            Vec::new()
        }
    }
}

impl Protocol for Acp {
    fn on_line(&mut self, line: &str) -> Vec<Action> {
        if self.phase == Phase::Finished {
            return Vec::new();
        }
        let Ok(message) = serde_json::from_str::<Value>(line) else {
            return Vec::new();
        };
        if message["jsonrpc"] != "2.0" {
            return Vec::new();
        }
        let id = &message["id"];
        let params = &message["params"];
        match message["method"].as_str() {
            Some("session/request_permission") if rpc_request_id(id) => self.permission(id, params),
            Some("session/update") if id.is_null() && self.is_active_session(params) => {
                self.update(&params["update"])
            }
            Some(_) if rpc_request_id(id) => vec![Action::Send(json!({
                "jsonrpc": "2.0", "id": id,
                "error": {"code": -32601, "message": "Unsupported client request"}
            }))],
            None if message.get("method").is_none() => self.response(&message),
            _ => Vec::new(),
        }
    }

    fn approve(&mut self, id: &str, choice: &str) -> Vec<Action> {
        let Some(approval) = self.approvals.front().filter(|approval| approval.id == id) else {
            return Vec::new();
        };
        let Some(choice) = approval
            .choices
            .iter()
            .find(|item| item.choice.id == choice)
        else {
            return Vec::new();
        };
        let mut actions = vec![permission_response(
            &approval.request_id,
            choice.option_id.as_deref(),
        )];
        self.approvals.pop_front();
        if let Some(next) = self.approvals.front() {
            actions.push(next.action());
        } else {
            actions.push(Action::Status("Working".into()));
        }
        actions
    }

    fn on_exit(&mut self, _success: bool) -> Vec<Action> {
        if self.phase == Phase::Finished {
            return Vec::new();
        }
        self.fail("Member disconnected before replying. Check its installation and sign-in.")
    }
}

fn tool_name(tool: &Value) -> &'static str {
    match tool["title"].as_str() {
        Some("mcp__web__web_search" | "web_search") => return "Web search",
        Some("mcp__web__fetch_content" | "fetch_content") => return "Web fetch",
        Some("mcp__web__get_search_content" | "get_search_content") => return "Web results",
        _ => {}
    }
    match tool["kind"].as_str() {
        Some("search") => "Search",
        Some("fetch") => "Fetch",
        Some("execute") => "Command",
        Some("read") => "File read",
        Some("edit") => "File edit",
        Some("delete") => "File deletion",
        Some("move") => "File move",
        _ => "Tool",
    }
}

fn visible_title(title: &str) -> String {
    let mut visible = String::new();
    for ch in title.chars() {
        if hidden(ch) && ch != '\n' && ch != '\t' {
            visible.extend(ch.escape_unicode());
        } else {
            visible.push(ch);
        }
    }
    visible
}

fn permission_choice(id: &str, label: &str, option_id: Option<&str>) -> PermissionChoice {
    PermissionChoice {
        choice: Choice {
            id: id.into(),
            label: label.into(),
        },
        option_id: option_id.map(str::to_owned),
    }
}

fn always_choices(options: &[Value]) -> Vec<PermissionChoice> {
    let mut names = HashSet::new();
    let mut choices = Vec::new();
    for option in options
        .iter()
        .filter(|option| option["kind"] == "allow_always")
    {
        let Some(name) = option["name"].as_str().map(str::trim).filter(|name| {
            !name.is_empty() && name.chars().count() <= 180 && !name.chars().any(hidden)
        }) else {
            continue;
        };
        if !names.insert(name) || choices.len() == 9 {
            return Vec::new();
        }
        choices.push(permission_choice(
            &format!("always-{}", choices.len() + 1),
            &format!("Always allow · {name}"),
            option["optionId"].as_str(),
        ));
    }
    choices
}

#[cfg(test)]
mod tests;
