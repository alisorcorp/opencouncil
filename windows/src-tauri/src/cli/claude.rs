use super::{choices, event, message, ApprovalQueue};
use crate::protocol::{Action, Launch, Protocol, Turn, Usage};
use serde_json::{json, Value};
use std::collections::HashSet;

const MODEL: &str = "claude-opus-5-6";
const REVIEW_TOOLS: &[&str] = &["Read", "Glob", "Grep", "WebSearch", "WebFetch"];
const INIT: &str = "council-initialize";

pub(super) fn start(turn: &Turn) -> (Launch, Box<dyn Protocol>) {
    let mode = if turn.read_only {
        "manual"
    } else {
        "acceptEdits"
    };
    let mut args: Vec<String> = [
        "--print",
        "--input-format",
        "stream-json",
        "--output-format",
        "stream-json",
        "--verbose",
        "--include-partial-messages",
        "--permission-prompt-tool",
        "stdio",
        "--permission-mode",
        mode,
        "--model",
        MODEL,
    ]
    .map(str::to_owned)
    .into();
    if turn.effort != "default" {
        args.extend(["--effort".into(), turn.effort.clone()]);
    }
    if turn.lean || turn.read_only {
        args.push("--strict-mcp-config".into());
    }
    if turn.read_only {
        args.extend(
            [
                "--safe-mode",
                "--no-chrome",
                "--disable-slash-commands",
                "--setting-sources",
                "",
                "--mcp-config",
                r#"{"mcpServers":{}}"#,
                "--settings",
                r#"{"disableAllHooks":true,"autoMemoryEnabled":false}"#,
            ]
            .map(str::to_owned),
        );
        let tools = REVIEW_TOOLS.join(",");
        args.extend([
            "--tools".into(),
            tools.clone(),
            "--allowedTools".into(),
            tools,
        ]);
    } else {
        args.extend(["--allowedTools".into(), "WebSearch,WebFetch".into()]);
    }
    if let Some(id) = &turn.resume {
        args.extend(["--resume".into(), id.clone()]);
    }
    let launch = Launch {
        args,
        env: vec![("CLAUDE_CODE_FORCE_SYNC_OUTPUT".into(), "1".into())],
        initial: vec![json!({
            "type": "control_request",
            "request_id": INIT,
            "request": {"subtype": "initialize"}
        })],
        ..Launch::default()
    };
    let protocol = Claude {
        prompt: Some(turn.prompt.clone()),
        mode,
        read_only: turn.read_only,
        session: turn.resume.clone(),
        tools_seen: HashSet::new(),
        pending: ApprovalQueue::new(),
        last_text: String::new(),
        context_used: None,
    };
    (launch, Box::new(protocol))
}

struct Claude {
    prompt: Option<String>,
    mode: &'static str,
    read_only: bool,
    session: Option<String>,
    tools_seen: HashSet<String>,
    pending: ApprovalQueue<Value>,
    last_text: String,
    context_used: Option<u64>,
}

impl Protocol for Claude {
    fn on_line(&mut self, line: &str) -> Vec<Action> {
        let data = match event(line, "Claude") {
            Ok(Some(data)) => data,
            Ok(None) => return Vec::new(),
            Err(actions) => return actions,
        };
        match data["type"].as_str() {
            Some("control_response") => self.initialized(&data["response"]),
            Some("control_request") => self.permission(&data),
            Some("control_cancel_request") => data["request_id"]
                .as_str()
                .map(|id| self.pending.cancel(id))
                .unwrap_or_default(),
            Some("system") if data["subtype"] == "init" => {
                if data["model"] != MODEL {
                    return vec![Action::Error(format!(
                        "Claude could not confirm the selected model {MODEL}."
                    ))];
                }
                if data["permissionMode"]
                    .as_str()
                    .is_some_and(|mode| !self.matches_mode(mode))
                {
                    return vec![Action::Error(
                        "Claude changed the requested permission mode.".into(),
                    )];
                }
                self.session = data["session_id"]
                    .as_str()
                    .map(str::to_owned)
                    .or(self.session.take());
                Vec::new()
            }
            Some("stream_event") if data["parent_tool_use_id"].is_null() => {
                let stream_event = &data["event"];
                match stream_event["type"].as_str() {
                    Some("content_block_delta")
                        if stream_event["delta"]["type"] == "text_delta" =>
                    {
                        stream_event["delta"]["text"]
                            .as_str()
                            .map(|text| vec![Action::Delta(text.into())])
                            .unwrap_or_default()
                    }
                    Some("content_block_start") => self
                        .tool_status(&stream_event["content_block"])
                        .into_iter()
                        .collect(),
                    _ => Vec::new(),
                }
            }
            Some("assistant") if data["parent_tool_use_id"].is_null() => {
                self.assistant(&data["message"])
            }
            Some("result") => self.finish(&data),
            _ => Vec::new(),
        }
    }

    fn approve(&mut self, id: &str, choice: &str) -> Vec<Action> {
        let Some(input) = self.pending.take(id, choice) else {
            return Vec::new();
        };
        let decision = if choice == "allow" {
            json!({"behavior": "allow", "updatedInput": input})
        } else {
            json!({"behavior": "deny", "message": "The user denied this tool request."})
        };
        let mut actions = vec![Action::Send(control_response(id, decision))];
        actions.extend(self.pending.next());
        actions
    }
}

impl Claude {
    fn matches_mode(&self, mode: &str) -> bool {
        mode == self.mode || (self.read_only && mode == "default")
    }

    fn initialized(&mut self, response: &Value) -> Vec<Action> {
        if response["request_id"] != INIT || self.prompt.is_none() {
            return Vec::new();
        }
        if response["subtype"] != "success" {
            return vec![Action::Error(message(&response["error"]).unwrap_or_else(
                || "Claude could not start its stream-json session.".into(),
            ))];
        }
        if !response["response"]["current_permission_mode"]
            .as_str()
            .is_some_and(|mode| self.matches_mode(mode))
        {
            return vec![Action::Error(
                "Claude could not confirm the requested permission mode.".into(),
            )];
        }
        vec![Action::Send(json!({
            "type": "user",
            "session_id": self.session.as_deref().unwrap_or(""),
            "parent_tool_use_id": null,
            "message": {"role": "user", "content": self.prompt.take()}
        }))]
    }

    fn permission(&mut self, data: &Value) -> Vec<Action> {
        let Some(id) = data["request_id"].as_str() else {
            return vec![Action::Error(
                "Claude sent a permission request without an ID.".into(),
            )];
        };
        let request = &data["request"];
        if request["subtype"] != "can_use_tool" {
            return vec![Action::Send(json!({
                "type": "control_response",
                "response": {"subtype": "error", "request_id": id, "error": "Unsupported request"}
            }))];
        }
        let tool = request["tool_name"].as_str().unwrap_or("tool");
        if self.read_only || self.prompt.is_some() || tool == "AskUserQuestion" {
            return vec![Action::Send(control_response(
                id,
                json!({"behavior": "deny", "message": "This tool request is unavailable for this turn."}),
            ))];
        }
        let input = &request["input"];
        if !input.is_object() {
            return vec![Action::Error("Claude sent an invalid tool request.".into())];
        }
        self.pending.push(
            id.into(),
            format!(
                "{tool}\n{}",
                serde_json::to_string_pretty(input).unwrap_or_default()
            ),
            choices("Allow once"),
            input.clone(),
        )
    }

    fn assistant(&mut self, msg: &Value) -> Vec<Action> {
        let usage = &msg["usage"];
        self.context_used = count(usage, "input_tokens")
            .map(|uncached| {
                uncached
                    .saturating_add(count(usage, "cache_read_input_tokens").unwrap_or(0))
                    .saturating_add(count(usage, "cache_creation_input_tokens").unwrap_or(0))
            })
            .or(self.context_used);
        let Some(blocks) = msg["content"].as_array() else {
            return Vec::new();
        };
        let mut actions = Vec::new();
        let mut text = Vec::new();
        for block in blocks {
            if block["type"] == "text" {
                if let Some(part) = block["text"].as_str() {
                    text.push(part);
                }
            } else if let Some(action) = self.tool_status(block) {
                actions.push(action);
            }
        }
        if !text.is_empty() {
            self.last_text = text.join("\n\n");
        }
        actions
    }

    fn tool_status(&mut self, block: &Value) -> Option<Action> {
        if block["type"] != "tool_use" && block["type"] != "server_tool_use" {
            return None;
        }
        let name = block["name"].as_str()?;
        if let Some(id) = block["id"].as_str() {
            if !self.tools_seen.insert(id.into()) {
                return None;
            }
        }
        Some(Action::Status(format!("Using {name}")))
    }

    fn finish(&mut self, data: &Value) -> Vec<Action> {
        if data["subtype"] != "success" || data["is_error"] == true {
            let details = data["errors"]
                .as_array()
                .and_then(|errors| errors.iter().find_map(message))
                .or_else(|| message(&data["result"]))
                .unwrap_or_else(|| "Claude could not complete the reply.".into());
            return vec![Action::Error(details)];
        }
        let text = data["result"]
            .as_str()
            .filter(|text| !text.trim().is_empty())
            .map(str::to_owned)
            .unwrap_or_else(|| std::mem::take(&mut self.last_text));
        if self.prompt.is_some() || text.trim().is_empty() {
            return vec![Action::Error(
                "Claude completed the turn without a reply.".into(),
            )];
        }
        let usage = &data["usage"];
        let cached = count(usage, "cache_read_input_tokens");
        let cost = data["total_cost_usd"].as_f64().filter(|cost| *cost >= 0.0);
        vec![Action::Done {
            text,
            session: data["session_id"]
                .as_str()
                .map(str::to_owned)
                .or(self.session.take()),
            usage: Usage {
                input: count(usage, "input_tokens").map(|uncached| {
                    uncached
                        .saturating_add(cached.unwrap_or(0))
                        .saturating_add(count(usage, "cache_creation_input_tokens").unwrap_or(0))
                }),
                output: count(usage, "output_tokens"),
                cached,
                cost,
                currency: cost.map(|_| "USD".into()),
                context_used: self.context_used,
                context_size: count(&data["modelUsage"][MODEL], "contextWindow"),
            },
        }]
    }
}

fn control_response(id: &str, decision: Value) -> Value {
    json!({
        "type": "control_response",
        "response": {"subtype": "success", "request_id": id, "response": decision}
    })
}

fn count(value: &Value, key: &str) -> Option<u64> {
    value[key].as_u64()
}
