use super::start;
use crate::protocol::{Action, Protocol, Resources, Turn};
use serde_json::{json, Value};

const SESSION: &str = "00000000-0000-4000-8000-000000000001";
const PROMPT: &str = "First line\n--something that belongs in the prompt ☀";

fn turn(member: &str, read_only: bool) -> Turn {
    Turn {
        id: "council-turn".into(),
        member: member.into(),
        cwd: r"C:\Project Files".into(),
        prompt: PROMPT.into(),
        resume: None,
        read_only,
        web_check: false,
        lean: false,
        yolo: true,
        effort: "high".into(),
    }
}

fn ingest(protocol: &mut dyn Protocol, event: Value) -> Vec<Action> {
    protocol.on_line(&event.to_string())
}

fn sent(actions: &[Action], index: usize) -> &Value {
    let Action::Send(payload) = &actions[index] else {
        panic!("expected a protocol write, got {:?}", actions[index]);
    };
    payload
}

fn claude_init(protocol: &mut dyn Protocol, mode: &str) -> Vec<Action> {
    ingest(
        protocol,
        json!({
            "type": "control_response",
            "response": {
                "subtype": "success",
                "request_id": "council-initialize",
                "response": {"current_permission_mode": mode}
            }
        }),
    )
}

fn claude_approval(protocol: &mut dyn Protocol, id: &str, input: Value) -> Vec<Action> {
    ingest(
        protocol,
        json!({
            "type": "control_request",
            "request_id": id,
            "request": {"subtype": "can_use_tool", "tool_name": "Bash", "input": input}
        }),
    )
}

#[test]
fn claude_serializes_prompt_after_permission_handshake() {
    let (launch, mut protocol) = start(&turn("claude", false), &Resources::default()).unwrap();
    assert!(launch
        .args
        .windows(2)
        .any(|args| args == ["--model", "claude-opus-5-6"]));
    assert!(!launch
        .args
        .iter()
        .any(|arg| arg.contains(PROMPT) || arg.contains("dangerously")));
    assert!(!launch.close_stdin);
    assert_eq!(launch.initial[0]["request"]["subtype"], "initialize");
    let request = claude_init(&mut *protocol, "acceptEdits");
    assert_eq!(sent(&request, 0)["message"]["content"], PROMPT);
    assert!(claude_init(&mut *protocol, "acceptEdits").is_empty());
}

#[test]
fn claude_enforces_reviewer_flags_and_denies_escalation() {
    let mut turn = turn("claude", true);
    turn.resume = Some(SESSION.into());
    let (launch, mut protocol) = start(&turn, &Resources::default()).unwrap();
    assert!(launch.args.contains(&"--strict-mcp-config".into()));
    assert!(launch.args.contains(&"--safe-mode".into()));
    assert!(launch
        .args
        .windows(2)
        .any(|args| args == ["--resume", SESSION]));
    assert!(launch
        .args
        .windows(2)
        .any(|args| args == ["--tools", "Read,Glob,Grep,WebSearch,WebFetch"]));
    let request = claude_init(&mut *protocol, "default");
    assert_eq!(sent(&request, 0)["session_id"], SESSION);
    let approval = claude_approval(&mut *protocol, "escape", json!({"command": "dir"}));
    assert_eq!(
        sent(&approval, 0)["response"]["response"]["behavior"],
        "deny"
    );
    assert!(protocol.approve("escape", "allow").is_empty());

    let (_, mut protocol) = start(&turn, &Resources::default()).unwrap();
    assert!(matches!(
        claude_init(&mut *protocol, "bypassPermissions").as_slice(),
        [Action::Error(_)]
    ));
}

#[test]
fn claude_queues_concurrent_permissions_and_returns_original_input() {
    let (_, mut protocol) = start(&turn("claude", false), &Resources::default()).unwrap();
    claude_init(&mut *protocol, "acceptEdits");
    let input = json!({"command": "git status"});
    let first = claude_approval(&mut *protocol, "one", input.clone());
    let [Action::Permission {
        id,
        description,
        choices,
    }] = first.as_slice()
    else {
        panic!("{first:?}");
    };
    assert_eq!(id, "one");
    assert!(description.contains("git status"));
    assert!(choices.iter().any(|choice| choice.id == "deny"));
    assert!(claude_approval(&mut *protocol, "two", json!({"command": "git diff"})).is_empty());
    assert!(protocol.approve("two", "allow").is_empty());
    assert!(protocol.approve("one", "always").is_empty());

    let answer = protocol.approve("one", "allow");
    assert_eq!(
        sent(&answer, 0)["response"]["response"]["updatedInput"],
        input
    );
    assert!(matches!(&answer[1], Action::Permission {id, ..} if id == "two"));
    let denial = protocol.approve("two", "deny");
    assert_eq!(sent(&denial, 0)["response"]["response"]["behavior"], "deny");
    assert!(protocol.approve("one", "allow").is_empty());
}

#[test]
fn cancelled_requests_clear_the_banner_before_the_next_approval() {
    let (_, mut protocol) = start(&turn("claude", false), &Resources::default()).unwrap();
    claude_init(&mut *protocol, "acceptEdits");
    claude_approval(&mut *protocol, "one", json!({"command":"test"}));
    claude_approval(&mut *protocol, "two", json!({"command":"test"}));
    let result = ingest(
        &mut *protocol,
        json!({"type":"control_cancel_request","request_id":"one"}),
    );
    assert!(
        matches!(result.as_slice(), [Action::DismissPermission(first),Action::Permission{id,..}] if first=="one" && id=="two")
    );
    assert!(protocol.approve("one", "allow").is_empty());
    let result = ingest(
        &mut *protocol,
        json!({"type":"control_cancel_request","request_id":"two"}),
    );
    assert!(matches!(result.as_slice(), [Action::DismissPermission(id)] if id=="two"));
}

#[test]
fn claude_reports_final_text_and_usage() {
    let mut turn = turn("claude", false);
    turn.lean = true;
    let (launch, mut protocol) = start(&turn, &Resources::default()).unwrap();
    assert!(launch.args.contains(&"--strict-mcp-config".into()));
    assert!(!launch.args.contains(&"--safe-mode".into()));
    claude_init(&mut *protocol, "acceptEdits");
    ingest(
        &mut *protocol,
        json!({
            "type": "system",
            "subtype": "init",
            "model": "claude-opus-5-6",
            "session_id": SESSION,
        }),
    );
    let delta = ingest(
        &mut *protocol,
        json!({
            "type": "stream_event",
            "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "Part"}}
        }),
    );
    assert!(matches!(delta.as_slice(), [Action::Delta(text)] if text == "Part"));
    let done = ingest(
        &mut *protocol,
        json!({
            "type": "result",
            "subtype": "success",
            "is_error": false,
            "result": "Final answer",
            "usage": {
                "input_tokens": 7,
                "cache_read_input_tokens": 11,
                "cache_creation_input_tokens": 13,
                "output_tokens": 23
            },
            "total_cost_usd": 0.02,
            "modelUsage": {"claude-opus-5-6": {"contextWindow": 100_000}}
        }),
    );
    assert!(
        matches!(done.as_slice(), [Action::Done {text, session, usage}]
        if text == "Final answer" && session.as_deref() == Some(SESSION)
        && usage.input == Some(31) && usage.cached == Some(11) && usage.output == Some(23)
        && usage.cost == Some(0.02) && usage.context_size == Some(100_000))
    );
}

fn codex_response(protocol: &mut dyn Protocol, id: u64, result: Value) -> Vec<Action> {
    ingest(protocol, json!({"id": id, "result": result}))
}

fn codex_start_turn(protocol: &mut dyn Protocol, read_only: bool) -> Vec<Action> {
    codex_response(
        protocol,
        4,
        json!({
            "model": "gpt-6.3-astra",
            "sandbox": {"type": if read_only { "readOnly" } else { "workspaceWrite" }, "networkAccess": false},
            "approvalPolicy": if read_only { "never" } else { "on-request" },
            "approvalsReviewer": "user",
            "thread": {"id": SESSION}
        }),
    )
}

fn codex_notification(protocol: &mut dyn Protocol, method: &str, params: Value) -> Vec<Action> {
    let mut params = params;
    params["threadId"] = json!(SESSION);
    params["turnId"] = json!("current-turn");
    ingest(protocol, json!({"method": method, "params": params}))
}

fn connected_codex(read_only: bool) -> Box<dyn Protocol> {
    let (_, mut protocol) = start(&turn("codex", read_only), &Resources::default()).unwrap();
    codex_response(&mut *protocol, 1, json!({"platformFamily": "windows"}));
    codex_response(&mut *protocol, 2, json!({"status": "ready"}));
    if read_only {
        codex_response(&mut *protocol, 3, json!({"config": {}}));
    }
    codex_start_turn(&mut *protocol, read_only);
    codex_response(&mut *protocol, 5, json!({"turn": {"id": "current-turn"}}));
    protocol
}

#[test]
fn codex_checks_windows_sandbox_before_starting_thread() {
    let (launch, mut protocol) = start(&turn("codex", false), &Resources::default()).unwrap();
    assert_eq!(launch.args, ["app-server", "--listen", "stdio://"]);
    assert_eq!(launch.initial[0]["method"], "initialize");
    let actions = codex_response(&mut *protocol, 1, json!({"platformFamily": "windows"}));
    assert_eq!(sent(&actions, 0)["method"], "initialized");
    assert_eq!(sent(&actions, 1)["method"], "windowsSandbox/readiness");
    let actions = codex_response(&mut *protocol, 2, json!({"status": "notConfigured"}));
    assert!(matches!(actions.as_slice(), [Action::Error(_)]));
}

#[test]
fn web_verification_uses_managed_search_without_shell_network_access() {
    for web_check in [false, true] {
        let mut turn = turn("codex", true);
        turn.web_check = web_check;
        let (_, mut protocol) = start(&turn, &Resources::default()).unwrap();
        codex_response(&mut *protocol, 1, json!({"platformFamily": "windows"}));
        codex_response(&mut *protocol, 2, json!({"status": "ready"}));
        let actions = codex_response(&mut *protocol, 3, json!({"config": {}}));
        let params = &sent(&actions, 0)["params"];
        assert_eq!(
            params["config"]["web_search"],
            if web_check { "live" } else { "disabled" }
        );
        assert_eq!(params["sandbox"], "read-only");
        assert_eq!(params["approvalPolicy"], "never");
    }
}

#[test]
fn codex_applies_review_and_resume_settings_before_prompt() {
    let mut turn = turn("codex", true);
    turn.resume = Some(SESSION.into());
    let (launch, mut protocol) = start(&turn, &Resources::default()).unwrap();
    assert!(launch
        .args
        .windows(2)
        .any(|args| args == ["--disable", "hooks"]));
    codex_response(&mut *protocol, 1, json!({"platformFamily": "windows"}));
    let actions = codex_response(&mut *protocol, 2, json!({"status": "ready"}));
    assert_eq!(sent(&actions, 0)["method"], "config/read");
    let actions = codex_response(
        &mut *protocol,
        3,
        json!({
            "config": {"mcp_servers": {"test-server": {"enabled": true}}}
        }),
    );
    let open = sent(&actions, 0);
    assert_eq!(open["method"], "thread/resume");
    assert_eq!(open["params"]["threadId"], SESSION);
    assert_eq!(open["params"]["cwd"], turn.cwd);
    assert_eq!(open["params"]["model"], "gpt-6.3-astra");
    assert_eq!(open["params"]["approvalPolicy"], "never");
    assert_eq!(
        open["params"]["config"]["mcp_servers"]["test-server"]["enabled"],
        false
    );
    let actions = codex_start_turn(&mut *protocol, true);
    assert_eq!(sent(&actions, 0)["params"]["input"][0]["text"], PROMPT);
}

#[test]
fn codex_rejects_wrong_sandbox_on_resume() {
    let (_, mut protocol) = start(&turn("codex", true), &Resources::default()).unwrap();
    codex_response(&mut *protocol, 1, json!({"platformFamily": "windows"}));
    codex_response(&mut *protocol, 2, json!({"status": "ready"}));
    codex_response(&mut *protocol, 3, json!({"config": {}}));
    assert!(matches!(
        codex_start_turn(&mut *protocol, false).as_slice(),
        [Action::Error(_)]
    ));
}

fn codex_permission(
    protocol: &mut dyn Protocol,
    id: Value,
    method: &str,
    details: Value,
) -> Vec<Action> {
    let mut params = details;
    params["threadId"] = json!(SESSION);
    params["turnId"] = json!("current-turn");
    ingest(
        protocol,
        json!({"id": id, "method": method, "params": params}),
    )
}

#[test]
fn codex_preserves_approval_id_type_and_scope() {
    let mut protocol = connected_codex(false);
    let request = codex_permission(
        &mut *protocol,
        json!(42),
        "item/commandExecution/requestApproval",
        json!({"command": "git status"}),
    );
    let [Action::Permission {
        id, description, ..
    }] = request.as_slice()
    else {
        panic!("{request:?}");
    };
    assert!(description.contains("git status"));
    let approved = protocol.approve(id, "allow");
    assert_eq!(sent(&approved, 0)["id"], 42);
    assert_eq!(sent(&approved, 0)["result"]["decision"], "accept");

    let profile = json!({"network": {"enabled": true}});
    let request = codex_permission(
        &mut *protocol,
        json!("profile-1"),
        "item/permissions/requestApproval",
        json!({"permissions": profile, "reason": "Fetch dependencies"}),
    );
    let [Action::Permission {
        id,
        description,
        choices,
    }] = request.as_slice()
    else {
        panic!("{request:?}");
    };
    assert!(description.contains("Fetch dependencies"));
    assert_eq!(choices[0].label, "Allow for this turn");
    let approved = protocol.approve(id, "allow");
    assert_eq!(sent(&approved, 0)["id"], "profile-1");
    assert_eq!(sent(&approved, 0)["result"]["scope"], "turn");
    assert_eq!(sent(&approved, 0)["result"]["permissions"], profile);
}

#[test]
fn codex_declines_review_permissions_without_user_override() {
    let mut protocol = connected_codex(true);
    let actions = codex_permission(
        &mut *protocol,
        json!(7),
        "item/fileChange/requestApproval",
        json!({"grantRoot": "C:\\Project Files"}),
    );
    assert_eq!(sent(&actions, 0)["result"]["decision"], "decline");
    assert!(protocol.approve("7", "allow").is_empty());
}

#[test]
fn codex_reports_final_answer_and_ignores_unrelated_turns() {
    let mut protocol = connected_codex(false);
    assert!(ingest(
        &mut *protocol,
        json!({
            "method": "turn/completed",
            "params": {"threadId": SESSION, "turn": {"id": "other-turn", "status": "completed"}}
        })
    )
    .is_empty());
    codex_notification(
        &mut *protocol,
        "item/completed",
        json!({
            "item": {"type": "agentMessage", "text": "Working", "phase": "commentary"}
        }),
    );
    let delta = codex_notification(
        &mut *protocol,
        "item/agentMessage/delta",
        json!({
            "itemId": "answer", "delta": "Final"
        }),
    );
    assert!(matches!(delta.as_slice(), [Action::Delta(text)] if text == "Final"));
    let tokens = json!({"tokenUsage": {
        "last": {"inputTokens": 10, "cachedInputTokens": 4, "outputTokens": 2, "totalTokens": 12},
        "total": {"totalTokens": 30},
        "modelContextWindow": 400_000
    }});
    codex_notification(&mut *protocol, "thread/tokenUsage/updated", tokens.clone());
    codex_notification(&mut *protocol, "thread/tokenUsage/updated", tokens);
    let result = codex_notification(
        &mut *protocol,
        "turn/completed",
        json!({
            "turn": {"id": "current-turn", "status": "completed", "items": [
                {"type": "agentMessage", "text": "Final answer", "phase": "final_answer"}
            ]}
        }),
    );
    assert!(
        matches!(result.as_slice(), [Action::Done { text, session, usage }]
        if text == "Final answer" && session.as_deref() == Some(SESSION)
        && usage.input == Some(10) && usage.cached == Some(4) && usage.context_size == Some(400_000))
    );
}

#[test]
fn invalid_resume_and_broken_stream_are_errors() {
    let mut turn = turn("claude", false);
    turn.resume = Some("--dangerously-skip-permissions".into());
    assert!(start(&turn, &Resources::default()).is_err());
    turn.resume = None;
    let (_, mut protocol) = start(&turn, &Resources::default()).unwrap();
    assert!(matches!(
        protocol.on_line("unexpected plain text").as_slice(),
        [Action::Error(_)]
    ));
    assert!(matches!(
        protocol.on_exit(true).as_slice(),
        [Action::Error(_)]
    ));
}
