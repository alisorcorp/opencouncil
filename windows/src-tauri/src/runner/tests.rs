use super::*;
use crate::protocol::Resources;
use std::{cell::RefCell, env, fs, path::PathBuf};
use tempfile::TempDir;

const SESSION: &str = "00000000-0000-4000-8000-000000000001";
const PROMPT: &str = "Literal \"quotes\", $ and &\n--this-is-still-the-prompt ☀";
const FIXTURE: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../tests/standins/cli.mjs");

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Decision {
    Allow,
    Deny,
    ReadOnly,
    Stop,
}

struct Fixture {
    root: TempDir,
    project: PathBuf,
    resources: Resources,
}

impl Fixture {
    fn new() -> Self {
        let node_name = format!("node{}", env::consts::EXE_SUFFIX);
        let node = env::split_paths(&env::var_os("PATH").unwrap_or_default())
            .filter(|dir| dir.is_absolute())
            .map(|dir| dir.join(&node_name))
            .find(|path| path.is_file())
            .expect("subprocess tests require Node.js on PATH");
        let root = tempfile::Builder::new()
            .prefix("council runner & fixtures ")
            .tempdir()
            .unwrap();
        let project = root.path().join("project with spaces");
        fs::create_dir(&project).unwrap();
        let resources = Resources {
            home: root.path().join("home"),
            patch: root.path().join("dsh-openrouter.yml"),
            node: Some(node),
            search: Some(root.path().join("mcp-cli.js")),
        };
        Self {
            root,
            project,
            resources,
        }
    }

    fn turn(&self, member: &str, session: Option<String>, decision: Decision) -> Option<Reply> {
        let turn = Turn {
            id: "fixture-turn".into(),
            member: member.into(),
            cwd: self.project.to_str().unwrap().into(),
            prompt: PROMPT.into(),
            resume: session,
            read_only: decision == Decision::ReadOnly,
            web_check: false,
            lean: false,
            yolo: decision == Decision::ReadOnly,
            effort: "high".into(),
        };
        let (launch, protocol) = match member {
            "claude" | "codex" => crate::cli::start(&turn, &self.resources),
            "deepseek" | "gemini" => crate::acp::start(&turn, &self.resources),
            _ => panic!("unknown fixture member: {member}"),
        }
        .unwrap();

        let scenario = self.root.path().join(format!("{member}-{decision:?}"));
        fs::create_dir(&scenario).unwrap();
        let errors = scenario.join("fixture-error.txt");
        let eof = scenario.join("fixture-stdin.txt");
        let pids = scenario.join("fixture-processes.json");
        let node = self.resources.node.as_ref().unwrap();
        let mut cmd = Command::new(node);
        cmd.env_clear();
        #[cfg(windows)]
        if let Some(root) = env::var_os("SystemRoot") {
            cmd.env("SystemRoot", root);
        }
        cmd.current_dir(&self.project)
            .arg(FIXTURE)
            .arg(member)
            .args(&launch.args)
            .envs(launch.env.iter().cloned())
            .env("STANDIN_EXPECT_PROMPT", PROMPT)
            .env("STANDIN_EXPECT_CLEAN_ENV", "1")
            .env("STANDIN_ERROR_FILE", &errors)
            .env("STANDIN_EOF_FILE", &eof)
            .env("STANDIN_TIMEOUT_MS", "15000")
            .env("COUNCIL_CHAT", "fixture-chat")
            .env("OPENROUTER_API_KEY", "fixture-provider")
            .env("VALYU_API_KEY", "fixture-search")
            .env("CODEX_THREAD_ID", "unrelated")
            .env("CLAUDECODE", "unrelated")
            .env("NODE_OPTIONS", "--fixture-options-must-be-removed");
        if turn.read_only {
            cmd.env("STANDIN_EXPECT_READ_ONLY", "1");
        }
        if decision == Decision::Stop {
            cmd.env("STANDIN_PIDS_FILE", &pids);
        }
        clean_env(&mut cmd, member);

        let jobs = Jobs::default();
        let ticket = jobs.register(&turn.id).unwrap();
        let events = RefCell::new(Vec::new());
        let reply = run(cmd, launch, protocol, ticket, |event| {
            if event["type"] == "permission" {
                let permission = &event["permission"];
                let id = permission["id"].as_str().unwrap();
                assert!(permission["description"]
                    .as_str()
                    .unwrap()
                    .contains("fixture-only"));
                let choice = match decision {
                    Decision::Stop => {
                        jobs.cancel(&turn.id);
                        events.borrow_mut().push(event);
                        return Ok(());
                    }
                    Decision::ReadOnly => panic!("a reviewer requested tool permission"),
                    Decision::Deny => "deny",
                    Decision::Allow if matches!(member, "claude" | "codex") => "allow",
                    Decision::Allow => "allow-once",
                };
                assert!(permission["choices"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|option| option["id"] == choice));
                jobs.decide(&turn.id, "stale".into(), choice.into())?;
                jobs.decide(&turn.id, id.into(), "invalid-choice".into())?;
                jobs.decide(&turn.id, id.into(), choice.into())?;
            }
            events.borrow_mut().push(event);
            Ok(())
        });
        assert_eq!(
            jobs.decide(&turn.id, "stale".into(), "deny".into()),
            Err("This turn ended.".into())
        );
        assert!(jobs.register(&turn.id).is_ok());

        let events = events.into_inner();
        let fixture_error = fs::read_to_string(errors).unwrap_or_default();
        let permissions = events
            .iter()
            .filter(|event| event["type"] == "permission")
            .count();
        assert_eq!(
            permissions,
            usize::from(!turn.read_only),
            "{reply:?}\n{fixture_error}"
        );
        let status = match member {
            "claude" => "Using Bash",
            "codex" => "Running a command",
            _ => "Command started",
        };
        assert!(
            events.contains(&json!({"type":"status","text":status})),
            "{events:?}"
        );
        if decision == Decision::Stop {
            assert_eq!(reply.unwrap_err(), "Stopped by you.");
            assert!(!eof.exists());
            let exited = Command::new(node)
                .arg(FIXTURE)
                .arg("--assert-exited")
                .arg(pids)
                .output()
                .unwrap();
            assert!(
                exited.status.success(),
                "{}",
                String::from_utf8_lossy(&exited.stderr)
            );
            return None;
        }

        let reply = reply.unwrap_or_else(|error| panic!("{member}: {error}\n{fixture_error}"));
        assert!(fixture_error.is_empty(), "{fixture_error}");
        assert_eq!(fs::read_to_string(eof).unwrap(), "closed");
        let phase = if turn.resume.is_some() {
            "follow-up"
        } else {
            "reply"
        };
        let outcome = if decision == Decision::Allow {
            "allowed"
        } else {
            "denied"
        };
        assert_eq!(
            reply.text,
            format!("{member} fixture {phase} · {outcome} ☀")
        );
        assert_eq!(reply.session.as_deref(), Some(SESSION));
        assert_eq!(reply.usage.input, Some(12));
        assert_eq!(reply.usage.output, Some(3));
        assert_eq!(reply.usage.cached, Some(2));
        if matches!(member, "claude" | "codex") {
            assert!(
                events.contains(&json!({"type":"delta","text":reply.text})),
                "{events:?}"
            );
        } else {
            assert!(
                events.contains(&json!({"type":"status","text":"Command completed"})),
                "{events:?}"
            );
        }
        Some(reply)
    }
}

fn round_trip(member: &str) {
    let fixture = Fixture::new();
    let reply = fixture.turn(member, None, Decision::Deny).unwrap();
    fixture.turn(member, reply.session.clone(), Decision::Allow);
    fixture.turn(member, reply.session.clone(), Decision::ReadOnly);
    fixture.turn(member, reply.session, Decision::Stop);
}

#[test]
fn claude_cli_round_trip() {
    round_trip("claude");
}

#[test]
fn codex_cli_round_trip() {
    round_trip("codex");
}

#[test]
fn deepseek_cli_round_trip() {
    round_trip("deepseek");
}

#[test]
fn gemini_cli_round_trip() {
    round_trip("gemini");
}

#[test]
fn queued_turn_can_be_cancelled_before_spawn() {
    let jobs = Jobs::default();
    let ticket = jobs.register("queued").unwrap();
    assert!(jobs.register("queued").is_err());
    jobs.cancel("queued");
    let (launch, protocol) = crate::cli::start(
        &Turn {
            id: "queued".into(),
            member: "claude".into(),
            cwd: ".".into(),
            prompt: PROMPT.into(),
            resume: None,
            read_only: true,
            web_check: false,
            lean: true,
            yolo: false,
            effort: "low".into(),
        },
        &Resources::default(),
    )
    .unwrap();
    let result = run(
        Command::new("nonexistent-council-fixture"),
        launch,
        protocol,
        ticket,
        |_| panic!("cancelled work must not emit progress"),
    );
    assert_eq!(result.unwrap_err(), "Stopped by you.");
    assert!(jobs.register("queued").is_ok());
}

#[cfg(windows)]
#[test]
#[ignore = "makes one live request through the user's signed-in Claude account"]
fn live_claude() {
    assert_eq!(
        std::env::var("COUNCIL_ALLOW_LIVE_CLAUDE").as_deref(),
        Ok("yes")
    );
    let home = PathBuf::from(env::var_os("USERPROFILE").unwrap());
    let folder = TempDir::new().unwrap();
    let install = Installation::discover(home, folder.path());
    let data = Turn {
        id: "one-live-turn".into(),
        member: "claude".into(),
        cwd: folder.path().to_str().unwrap().into(),
        prompt: concat!(
            "This is a synthetic connectivity check. Do not use tools, files, or the web. ",
            "Reply with exactly the single word COUNCILOK."
        )
        .into(),
        resume: None,
        read_only: true,
        web_check: false,
        lean: true,
        yolo: false,
        effort: "low".into(),
    };
    let jobs = Jobs::default();
    let result = execute(&install, &data, jobs.register(&data.id).unwrap(), |event| {
        if event["type"] == "permission" {
            return Err("Unexpected tool permission".into());
        }
        Ok(())
    })
    .unwrap();
    assert_eq!(result.text.trim(), "COUNCILOK");
    assert!(result.session.is_some());
    println!(
        "Received expected reply and session. Reported token counts: {:?} input, {:?} output",
        result.usage.input, result.usage.output
    );
}
