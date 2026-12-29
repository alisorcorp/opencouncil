use super::*;

fn turn(member: &str) -> Turn {
    Turn {
        id: "turn-1".into(),
        member: member.into(),
        cwd: r"C:\Work\A $project".into(),
        prompt: "A $`literal` prompt\n↩".into(),
        resume: None,
        read_only: false,
        web_check: false,
        lean: false,
        yolo: false,
        effort: "default".into(),
    }
}

fn resources() -> Resources {
    Resources {
        home: PathBuf::from("config home"),
        patch: "bundled patch.yml".into(),
        node: Some(PathBuf::from("node.exe")),
        search: Some(PathBuf::from("pi-web-access.js")),
    }
}

fn receive(protocol: &mut dyn Protocol, message: Value) -> Vec<Action> {
    let mut message = message;
    message["jsonrpc"] = json!("2.0");
    protocol.on_line(&message.to_string())
}

fn response(protocol: &mut dyn Protocol, id: &Value, result: Value) -> Vec<Action> {
    receive(protocol, json!({"id": id, "result": result}))
}

fn outgoing(actions: &[Action]) -> &Value {
    let sends: Vec<_> = actions
        .iter()
        .filter_map(|action| match action {
            Action::Send(message) => Some(message),
            _ => None,
        })
        .collect();
    assert_eq!(sends.len(), 1, "{actions:?}");
    sends[0]
}

fn opened_session(protocol: &mut dyn Protocol, launch: &Launch) -> Value {
    assert!(!launch.close_stdin);
    assert_eq!(launch.initial.len(), 1);
    assert_eq!(launch.initial[0]["method"], "initialize");
    assert_eq!(launch.initial[0]["params"]["protocolVersion"], 1);
    outgoing(&response(
        protocol,
        &launch.initial[0]["id"],
        json!({"protocolVersion": 1}),
    ))
    .clone()
}

fn dsh_session(id: &str, route: &str) -> Value {
    json!({"sessionId": id, "configOptions": [{"id": "model", "currentValue": route}]})
}

fn pro_session(id: &str) -> Value {
    json!({
        "sessionId": id,
        "_meta": {"antigravity": {"tier": {"id": GEMINI_TIER}}},
        "configOptions": [{"id": "thought_level", "currentValue": "high"}]
    })
}

fn selected(model: &str, effort: &str) -> Value {
    json!({"configOptions": [
        {"id": "model", "currentValue": model},
        {"id": "thought_level", "currentValue": effort}
    ]})
}

fn active(turn: &Turn) -> (Box<dyn Protocol>, Value) {
    let (launch, mut protocol) = start(turn, &resources()).unwrap();
    let open = opened_session(&mut *protocol, &launch);
    let next = if turn.member == "deepseek" {
        response(
            &mut *protocol,
            &open["id"],
            dsh_session(
                "session-1",
                &json!(["openrouter", DEEPSEEK_MODEL]).to_string(),
            ),
        )
    } else {
        let choose = response(&mut *protocol, &open["id"], pro_session("session-1"));
        let choose = outgoing(&choose);
        assert_eq!(choose["method"], "session/set_config_option");
        assert_eq!(choose["params"]["value"], GEMINI_EXTRA_HIGH);
        response(
            &mut *protocol,
            &choose["id"],
            selected(GEMINI_MODEL, "xhigh"),
        )
    };
    let prompt = outgoing(&next);
    assert_eq!(prompt["method"], "session/prompt");
    assert_eq!(
        prompt["params"]["prompt"],
        json!([{"type": "text", "text": turn.prompt}])
    );
    (protocol, prompt["id"].clone())
}

fn update(protocol: &mut dyn Protocol, id: &str, update: Value) -> Vec<Action> {
    receive(
        protocol,
        json!({"method": "session/update", "params": {"sessionId": id, "update": update}}),
    )
}

fn chunk(protocol: &mut dyn Protocol, id: &str, message_id: &str, text: &str) {
    assert!(update(
        protocol,
        id,
        json!({
            "sessionUpdate": "agent_message_chunk", "messageId": message_id,
            "content": {"type": "text", "text": text}
        })
    )
    .is_empty());
}

fn permission(
    protocol: &mut dyn Protocol,
    id: Value,
    session: &str,
    options: Value,
) -> Vec<Action> {
    receive(
        protocol,
        json!({
            "id": id,
            "method": "session/request_permission",
            "params": {"sessionId": session, "toolCall": {"toolCallId": "tool-1"}, "options": options}
        }),
    )
}

fn once_options() -> Value {
    json!([
        {"kind": "allow_once", "optionId": "yes"},
        {"kind": "reject_once", "optionId": "no"}
    ])
}

#[test]
fn deepseek_launch_pins_openrouter_and_adds_search_on_new_and_resume() {
    for saved in [None, Some("session-1".into())] {
        let mut turn = turn("deepseek");
        turn.resume = saved;
        turn.yolo = true;
        let (launch, mut protocol) = start(&turn, &resources()).unwrap();
        assert_eq!(
            launch.args,
            ["--profile", "acp", "--patch", "bundled patch.yml"]
        );
        assert!(launch
            .env
            .contains(&("DSH_PERMISSION_MODE".into(), "workspace-write".into())));
        let open = opened_session(&mut *protocol, &launch);
        assert_eq!(
            open["method"],
            if turn.resume.is_some() {
                "session/resume"
            } else {
                "session/new"
            }
        );
        assert_eq!(open["params"]["sessionId"].as_str(), turn.resume.as_deref());
        assert_eq!(open["params"]["cwd"], turn.cwd);
        let server = &open["params"]["mcpServers"][0];
        assert_eq!(server["name"], "web");
        assert_eq!(server["command"], "node.exe");
        assert!(server["args"][0]
            .as_str()
            .unwrap()
            .starts_with("--env-file-if-exists="));
        assert_eq!(server["args"][1], "pi-web-access.js");
        assert_eq!(server["env"][0]["name"], "PI_CODING_AGENT_DIR");
        let route = json!(["openrouter", DEEPSEEK_MODEL]).to_string();
        let result = response(
            &mut *protocol,
            &open["id"],
            dsh_session("session-1", &route),
        );
        assert_eq!(outgoing(&result)["method"], "session/prompt");
    }
}

#[test]
fn deepseek_fails_before_prompt_if_search_or_route_is_missing() {
    let turn = turn("deepseek");
    let mut resources = resources();
    resources.search = None;
    assert!(start(&turn, &resources).is_err());
    resources.search = Some(PathBuf::from("pi-web-access.js"));
    let (launch, mut protocol) = start(&turn, &resources).unwrap();
    let open = opened_session(&mut *protocol, &launch);
    let route = json!(["other-provider", DEEPSEEK_MODEL]).to_string();
    let result = response(
        &mut *protocol,
        &open["id"],
        dsh_session("session-1", &route),
    );
    assert!(
        matches!(result.as_slice(), [Action::Error(message)] if message.contains("pinned OpenRouter"))
    );
    assert!(protocol.on_exit(false).is_empty());
}

#[test]
fn rejected_resume_never_sends_prompt_or_exposes_provider_diagnostics() {
    let mut turn = turn("deepseek");
    turn.resume = Some("saved".into());
    let (launch, mut protocol) = start(&turn, &resources()).unwrap();
    let open = opened_session(&mut *protocol, &launch);
    let result = receive(
        &mut *protocol,
        json!({
            "id": open["id"], "error": {"code": -32000, "message": "private upstream detail"}
        }),
    );
    assert!(matches!(result.as_slice(), [Action::Error(message)]
        if message.contains("resume") && message.contains("-32000") && !message.contains("private")));

    let (launch, mut protocol) = start(&turn, &resources()).unwrap();
    let open = opened_session(&mut *protocol, &launch);
    let result = response(
        &mut *protocol,
        &open["id"],
        dsh_session("different-session", ""),
    );
    assert!(
        matches!(result.as_slice(), [Action::Error(message)] if message.contains("expected session"))
    );
}

#[test]
fn gemini_rechecks_pro_and_extra_high_on_resume() {
    for resume in [false, true] {
        let mut turn = turn("gemini");
        turn.resume = resume.then(|| "session-1".into());
        for (tier, model, effort) in [
            ("free", GEMINI_MODEL, "xhigh"),
            (GEMINI_TIER, GEMINI_MODEL, "high"),
            (GEMINI_TIER, "gemini-other", "xhigh"),
            (GEMINI_TIER, GEMINI_MODEL, "xhigh"),
        ] {
            let (launch, mut protocol) = start(&turn, &resources()).unwrap();
            assert_eq!(
                launch.args,
                ["acp", "--process-per-session", "--disable-telemetry"]
            );
            let open = opened_session(&mut *protocol, &launch);
            assert_eq!(open["params"]["mcpServers"], json!([]));
            let mut session = pro_session("session-1");
            session["_meta"]["antigravity"]["tier"]["id"] = json!(tier);
            if resume {
                session.as_object_mut().unwrap().remove("sessionId");
            }
            let choose = response(&mut *protocol, &open["id"], session);
            if tier != GEMINI_TIER {
                assert!(
                    matches!(choose.as_slice(), [Action::Error(message)] if message.contains("Google AI Pro"))
                );
                continue;
            }
            let configure = outgoing(&choose);
            assert_eq!(configure["method"], "session/set_config_option");
            assert_eq!(
                configure["params"],
                json!({
                    "sessionId": "session-1", "configId": "model", "value": GEMINI_EXTRA_HIGH
                })
            );
            let result = response(&mut *protocol, &configure["id"], selected(model, effort));
            if model == GEMINI_MODEL && effort == "xhigh" {
                assert_eq!(outgoing(&result)["method"], "session/prompt");
            } else {
                assert!(
                    matches!(result.as_slice(), [Action::Error(message)] if message.contains("Extra High"))
                );
            }
        }
    }
}

#[test]
fn gemini_yolo_flag_applies_only_to_regular_turns_with_yolo() {
    for (read_only, yolo, expected) in [
        (false, false, false),
        (false, true, true),
        (true, true, false),
    ] {
        let turn = Turn {
            read_only,
            yolo,
            ..turn("gemini")
        };
        let (launch, _) = start(&turn, &resources()).unwrap();
        assert_eq!(
            launch
                .args
                .iter()
                .any(|arg| arg == "--dangerously-skip-permissions"),
            expected
        );
        assert_eq!(launch.args.iter().any(|arg| arg == "--sandbox"), read_only);
        assert_eq!(
            launch
                .args
                .iter()
                .any(|arg| arg == "--include-default-customizations=false"),
            read_only
        );
    }
}

#[test]
fn final_answer_excludes_progress_thoughts_other_messages_and_other_sessions() {
    let (mut protocol, prompt_id) = active(&turn("deepseek"));
    assert!(protocol.on_line("CLI log: ignore").is_empty());
    assert!(response(
        &mut *protocol,
        &json!(700),
        json!({"stopReason": "end_turn"})
    )
    .is_empty());
    chunk(&mut *protocol, "session-1", "old", "private progress");
    assert!(matches!(
        update(&mut *protocol, "session-1", json!({
            "sessionUpdate": "tool_call", "toolCallId": "tool-1", "title": "mcp__web__web_search"
        })).as_slice(), [Action::Status(status)] if status == "Web search started"
    ));
    assert!(matches!(
        update(&mut *protocol, "session-1", json!({
            "sessionUpdate": "tool_call_update", "toolCallId": "tool-1", "status": "completed"
        })).as_slice(), [Action::Status(status)] if status == "Web search completed"
    ));
    update(
        &mut *protocol,
        "session-1",
        json!({
            "sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "private thought"}
        }),
    );
    chunk(&mut *protocol, "session-1", "old", "superseded");
    chunk(&mut *protocol, "session-1", "latest", "  Orchid");
    chunk(&mut *protocol, "other-session", "latest", "unrelated");
    chunk(&mut *protocol, "session-1", "latest", " 43\n");
    let done = response(
        &mut *protocol,
        &prompt_id,
        json!({"stopReason": "end_turn"}),
    );
    assert!(
        matches!(done.as_slice(), [Action::Done {text, session, usage}]
        if text == "Orchid 43" && session.as_deref() == Some("session-1") && usage == &Usage::default())
    );
    assert!(protocol.on_exit(true).is_empty());
}

#[test]
fn failed_or_empty_turn_never_posts_a_partial_answer() {
    let (mut protocol, prompt_id) = active(&turn("gemini"));
    chunk(&mut *protocol, "session-1", "answer", "partial");
    let fail = response(
        &mut *protocol,
        &prompt_id,
        json!({"stopReason": "opaque private detail"}),
    );
    assert!(matches!(fail.as_slice(), [Action::Error(message)] if !message.contains("private")));
    let (mut protocol, prompt_id) = active(&turn("gemini"));
    let fail = response(
        &mut *protocol,
        &prompt_id,
        json!({"stopReason": "end_turn"}),
    );
    assert!(
        matches!(fail.as_slice(), [Action::Error(message)] if message.contains("final answer"))
    );
}

#[test]
fn permissions_require_exact_current_ui_choice_and_hide_tool_details_from_status() {
    let (mut protocol, _) = active(&turn("gemini"));
    let status = update(
        &mut *protocol,
        "session-1",
        json!({
            "sessionUpdate": "tool_call", "toolCallId": "tool-1", "kind": "execute",
            "title": "Command with private argv", "rawInput": {"CommandLine": "echo private argv"}
        }),
    );
    assert!(matches!(status.as_slice(), [Action::Status(status)] if status == "Command started"));
    let mut scoped = once_options();
    scoped.as_array_mut().unwrap().extend([
        json!({"kind": "allow_always", "optionId": "repo", "name": "This project"}),
        json!({"kind": "allow_always", "optionId": "command", "name": "This command"}),
    ]);
    let first = permission(&mut *protocol, json!("rpc-1"), "session-1", scoped);
    let [Action::Permission {
        id,
        description,
        choices,
    }] = first.as_slice()
    else {
        panic!("{first:?}")
    };
    assert!(description.contains("echo private argv"));
    assert_eq!(
        choices
            .iter()
            .map(|choice| choice.label.as_str())
            .collect::<Vec<_>>(),
        [
            "Allow once",
            "Always allow · This project",
            "Always allow · This command",
            "Deny"
        ]
    );
    assert!(permission(&mut *protocol, json!(272), "session-1", once_options()).is_empty());
    assert!(protocol.approve("stale", "allow-once").is_empty());
    assert!(protocol.approve(id, "command").is_empty());
    let approved = protocol.approve(id, &choices[2].id);
    let reply = outgoing(&approved);
    assert_eq!(reply["id"], "rpc-1");
    assert_eq!(reply["result"]["outcome"]["optionId"], "command");
    let [_, Action::Permission { id: next, .. }] = approved.as_slice() else {
        panic!("{approved:?}")
    };
    assert!(protocol.approve(id, "allow-once").is_empty());
    let denied = protocol.approve(next, "deny");
    assert_eq!(outgoing(&denied)["result"]["outcome"]["optionId"], "no");
}

#[test]
fn malformed_and_out_of_session_permissions_cancel_and_read_only_denies() {
    let turn = Turn {
        read_only: true,
        yolo: true,
        ..turn("deepseek")
    };
    let (launch, _) = start(&turn, &resources()).unwrap();
    assert!(launch
        .env
        .contains(&("DSH_PERMISSION_MODE".into(), "read-only".into())));
    let (mut protocol, _) = active(&turn);
    for (id, session, options, expected) in [
        (
            json!(900),
            "session-1",
            once_options(),
            json!({"outcome": "selected", "optionId": "no"}),
        ),
        (
            json!(901),
            "other",
            once_options(),
            json!({"outcome": "cancelled"}),
        ),
        (
            json!("902"),
            "session-1",
            json!([
                {"kind": "allow_once", "optionId": "duplicate"},
                {"kind": "reject_once", "optionId": "duplicate"},
            ]),
            json!({"outcome": "cancelled"}),
        ),
        (
            json!(903),
            "session-1",
            json!([]),
            json!({"outcome": "cancelled"}),
        ),
    ] {
        let result = permission(&mut *protocol, id.clone(), session, options);
        assert_eq!(result.len(), 1);
        let reply = outgoing(&result);
        assert_eq!(reply["id"], id);
        assert_eq!(reply["result"]["outcome"], expected);
    }
}

#[test]
fn deny_is_available_with_allow_only_and_ambiguous_scopes_are_hidden() {
    for member in ["deepseek", "gemini"] {
        let (mut protocol, _) = active(&turn(member));
        let result = permission(
            &mut *protocol,
            json!(31),
            "session-1",
            json!([
                {"kind": "allow_once", "optionId": "yes"},
                {"kind": "allow_always", "optionId": "a", "name": "Same scope"},
                {"kind": "allow_always", "optionId": "b", "name": "Same scope"},
                {"kind": "allow_always", "optionId": "c", "name": "\u{202e}fake"},
            ]),
        );
        let [Action::Permission { id, choices, .. }] = result.as_slice() else {
            panic!("{result:?}")
        };
        assert_eq!(
            choices
                .iter()
                .map(|choice| choice.id.as_str())
                .collect::<Vec<_>>(),
            ["allow-once", "deny"]
        );
        assert_eq!(
            outgoing(&protocol.approve(id, "deny"))["result"]["outcome"]["outcome"],
            "cancelled"
        );
    }
}

#[test]
fn usage_keeps_occupancy_separate_and_only_reports_valid_turn_counts() {
    for (member, token_usage, expected) in [
        (
            "deepseek",
            json!({"inputTokens": 62, "outputTokens": 20, "totalTokens": 100, "cacheReadTokens": 16}),
            Usage {
                input: Some(80),
                output: Some(20),
                cached: Some(16),
                cost: Some(0.005),
                currency: Some("USD".into()),
                context_used: Some(50),
                context_size: Some(200),
            },
        ),
        (
            "gemini",
            Value::Null,
            Usage {
                input: Some(70),
                output: Some(21),
                cached: Some(38),
                context_used: Some(50),
                context_size: Some(200),
                ..Usage::default()
            },
        ),
    ] {
        let (mut protocol, prompt_id) = active(&turn(member));
        update(
            &mut *protocol,
            "session-1",
            json!({
                "sessionUpdate": "usage_update", "used": 50, "size": 200,
                "cost": {"amount": 0.005, "currency": "USD", "private": "ignore"},
                "_meta": {"antigravity": {"turnUsage": {"totalTokens": 91, "outputTokens": 21,
                    "thoughtTokens": 9, "cachedReadTokens": 38}}}
            }),
        );
        update(
            &mut *protocol,
            "session-1",
            json!({
                "sessionUpdate": "usage_update", "used": 45, "size": 0, "cost": {"amount": -2, "currency": "usd"}
            }),
        );
        chunk(&mut *protocol, "session-1", "answer", "answer");
        let done = response(
            &mut *protocol,
            &prompt_id,
            json!({"stopReason": "end_turn", "usage": token_usage}),
        );
        assert!(
            matches!(done.as_slice(), [Action::Done { usage, .. }] if usage == &expected),
            "{done:?}"
        );
    }
}

#[test]
fn deepseek_does_not_turn_context_occupancy_into_spent_tokens() {
    let (mut protocol, prompt_id) = active(&turn("deepseek"));
    update(
        &mut *protocol,
        "session-1",
        json!({"sessionUpdate": "usage_update", "used": 75, "size": 100}),
    );
    chunk(&mut *protocol, "session-1", "answer", "[NO_REPLY]");
    let done = response(
        &mut *protocol,
        &prompt_id,
        json!({
            "stopReason": "end_turn", "usage": {"inputTokens": 80, "totalTokens": 51, "outputTokens": 30}
        }),
    );
    assert!(matches!(done.as_slice(), [Action::Done {text, usage, ..}]
        if text == "[NO_REPLY]" && usage.input.is_none() && usage.output.is_none() && usage.context_used == Some(75)));
}
