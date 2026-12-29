use crate::environment::Installation;
use crate::protocol::{Action, Launch, Protocol, Turn, Usage};
use process_wrap::std::*;
use serde::Serialize;
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    io::{BufRead, BufReader, Read, Write},
    path::Path,
    process::{Command, Stdio},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{self, SyncSender},
        Arc, Mutex,
    },
    thread,
    time::{Duration, Instant},
};

const MAX_LINE: u64 = 16 * 1024 * 1024;
const MAX_PROMPT: usize = 4 * 1024 * 1024;

#[derive(Debug, Serialize)]
pub struct Reply {
    pub text: String,
    pub session: Option<String>,
    pub usage: Usage,
}

enum Signal {
    Line(String),
    Failed,
    End,
    Cancel,
    Decide(String, String),
}

#[derive(Clone)]
struct Handle {
    cancelled: Arc<AtomicBool>,
    tx: SyncSender<Signal>,
}

impl Handle {
    fn stop(&self) {
        self.cancelled.store(true, Ordering::Release);
        let _ = self.tx.try_send(Signal::Cancel);
    }
}

#[derive(Default, Clone)]
pub struct Jobs(Arc<Mutex<HashMap<String, Handle>>>);

pub struct Ticket {
    jobs: Jobs,
    id: String,
    handle: Handle,
    rx: mpsc::Receiver<Signal>,
}

impl Drop for Ticket {
    fn drop(&mut self) {
        if let Ok(mut jobs) = self.jobs.0.lock() {
            jobs.remove(&self.id);
        }
    }
}

impl Jobs {
    pub fn register(&self, id: &str) -> Result<Ticket, String> {
        if id.is_empty()
            || id.len() > 100
            || !id.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
        {
            return Err("Invalid turn identifier.".into());
        }
        let mut active = self
            .0
            .lock()
            .map_err(|_| "Could not access member state.")?;
        if active.contains_key(id) {
            return Err("This turn is already running.".into());
        }
        if active.len() >= 16 {
            return Err("Too many active members. Stop a round first.".into());
        }
        let (tx, rx) = mpsc::sync_channel(64);
        let handle = Handle {
            cancelled: Arc::new(AtomicBool::new(false)),
            tx,
        };
        active.insert(id.to_owned(), handle.clone());
        Ok(Ticket {
            jobs: self.clone(),
            id: id.to_owned(),
            handle,
            rx,
        })
    }

    pub fn cancel(&self, id: &str) {
        if let Ok(active) = self.0.lock() {
            if let Some(job) = active.get(id) {
                job.stop();
            }
        }
    }

    pub fn stop_all(&self) {
        if let Ok(active) = self.0.lock() {
            for job in active.values() {
                job.stop();
            }
        }
    }

    pub fn decide(&self, id: &str, request: String, choice: String) -> Result<(), String> {
        let active = self
            .0
            .lock()
            .map_err(|_| "Could not access member state.")?;
        let job = active.get(id).ok_or("This turn ended.")?;
        job.tx
            .try_send(Signal::Decide(request, choice))
            .map_err(|_| "Could not send the decision. Try again.".into())
    }
}

fn clean_env(cmd: &mut Command, member: &str) {
    for key in [
        "COUNCIL_CHAT",
        "COUNCIL_AS",
        "COUNCIL_AGY_PERMISSIONS",
        "NODE_OPTIONS",
        "NODE_PATH",
        "CLAUDECODE",
        "CLAUDE_CODE_ENTRYPOINT",
        "CLAUDE_CODE_EFFORT_LEVEL",
        "CLAUDE_CODE_SAFE_MODE",
        "CODEX_THREAD_ID",
        "CODEX_INTERNAL_ORIGINATOR_OVERRIDE",
        "OPENAI_API_KEY",
        "ANTHROPIC_API_KEY",
    ] {
        cmd.env_remove(key);
    }
    if member != "deepseek" {
        cmd.env_remove("OPENROUTER_API_KEY");
        cmd.env_remove("VALYU_API_KEY");
    }
    if member == "gemini" {
        for key in [
            "GEMINI_API_KEY",
            "GOOGLE_API_KEY",
            "AGY_ADC_AUTH",
            "GOOGLE_APPLICATION_CREDENTIALS",
            "GOOGLE_GENAI_USE_VERTEXAI",
            "GOOGLE_CLOUD_PROJECT",
            "GOOGLE_CLOUD_LOCATION",
        ] {
            cmd.env_remove(key);
        }
    }
}

pub fn execute(
    installation: &Installation,
    turn: &Turn,
    ticket: Ticket,
    notify: impl Fn(Value) -> Result<(), String>,
) -> Result<Reply, String> {
    let folder = Path::new(&turn.cwd);
    if !folder.is_absolute() || !folder.is_dir() {
        return Err("Choose an existing project folder in the chat settings.".into());
    }
    if turn.prompt.trim().is_empty() || turn.prompt.len() > MAX_PROMPT {
        return Err("The message is empty or too long. Try a shorter selection.".into());
    }
    let mut cmd = installation.program(&turn.member)?.command();
    let (launch, protocol) = match turn.member.as_str() {
        "claude" | "codex" => crate::cli::start(turn, &installation.resources)?,
        "gemini" | "deepseek" => crate::acp::start(turn, &installation.resources)?,
        _ => return Err("Unknown member.".into()),
    };
    clean_env(&mut cmd, &turn.member);
    cmd.current_dir(folder)
        .args(&launch.args)
        .envs(launch.env.iter().cloned());
    run(cmd, launch, protocol, ticket, notify)
}

fn read_lines(reader: impl Read, tx: SyncSender<Signal>) {
    let mut reader = BufReader::new(reader);
    loop {
        let mut line = String::new();
        match reader.by_ref().take(MAX_LINE + 1).read_line(&mut line) {
            Ok(0) => {
                let _ = tx.send(Signal::End);
                return;
            }
            Ok(n) if n as u64 <= MAX_LINE => {
                if tx.send(Signal::Line(line)).is_err() {
                    return;
                }
            }
            _ => {
                let _ = tx.send(Signal::Failed);
                return;
            }
        }
    }
}

fn run(
    mut cmd: Command,
    launch: Launch,
    mut protocol: Box<dyn Protocol>,
    ticket: Ticket,
    notify: impl Fn(Value) -> Result<(), String>,
) -> Result<Reply, String> {
    const STOPPED: &str = "Stopped by you.";
    if ticket.handle.cancelled.load(Ordering::Acquire) {
        return Err(STOPPED.into());
    }
    cmd.stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    let mut wrapped = CommandWrap::from(cmd);
    #[cfg(windows)]
    wrapped.wrap(CreationFlags(0x08000000)).wrap(JobObject);
    #[cfg(unix)]
    wrapped.wrap(ProcessGroup::leader());
    let mut child = wrapped
        .wrap(KillOnDrop)
        .spawn()
        .map_err(|e| format!("Couldn’t launch the member. Check its installation. ({e})"))?;
    let stdout = child.stdout().take().ok_or("Missing member output.")?;
    let mut stdin = child.stdin().take().ok_or("Missing member input.")?;
    let read_tx = ticket.handle.tx.clone();
    thread::spawn(move || read_lines(stdout, read_tx));

    // A blocked pipe must never prevent Stop from terminating a stuck process.
    let (write_tx, write_rx) = mpsc::sync_channel::<Value>(64);
    let fail = ticket.handle.tx.clone();
    thread::spawn(move || {
        for value in write_rx {
            if serde_json::to_writer(&mut stdin, &value).is_err()
                || stdin.write_all(b"\n").is_err()
                || stdin.flush().is_err()
            {
                let _ = fail.send(Signal::Failed);
                break;
            }
        }
    });
    let mut writer = Some(write_tx);
    let send = |tx: &Option<SyncSender<Value>>, value| -> Result<(), String> {
        tx.as_ref()
            .ok_or("Member input closed.")?
            .try_send(value)
            .map_err(|_| "Member stopped reading requests.".into())
    };
    for value in launch.initial {
        send(&writer, value)?;
    }
    if launch.close_stdin {
        writer.take();
    }

    let mut last_activity = Instant::now();
    let mut permissions = HashMap::<String, Vec<String>>::new();
    let result = 'turn: loop {
        if ticket.handle.cancelled.load(Ordering::Acquire) {
            break Err(STOPPED.into());
        }
        let actions = match ticket.rx.recv_timeout(Duration::from_millis(400)) {
            Ok(Signal::Cancel) => break Err(STOPPED.into()),
            Ok(Signal::Decide(id, choice)) => {
                if !permissions
                    .get(&id)
                    .is_some_and(|ids| ids.contains(&choice))
                {
                    continue;
                }
                permissions.remove(&id);
                protocol.approve(&id, &choice)
            }
            Ok(Signal::Line(line)) => protocol.on_line(&line),
            Ok(Signal::End) => {
                let success = child
                    .try_wait()
                    .ok()
                    .flatten()
                    .is_some_and(|status| status.success());
                let actions = protocol.on_exit(success);
                if !actions
                    .iter()
                    .any(|a| matches!(a, Action::Error(_) | Action::Done { .. }))
                {
                    break Err("Member closed its output without replying.".into());
                }
                actions
            }
            Ok(Signal::Failed) | Err(mpsc::RecvTimeoutError::Disconnected) => {
                break Err("Member connection failed. Check its CLI and sign-in.".into())
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {
                if permissions.is_empty() && last_activity.elapsed() > Duration::from_secs(1800) {
                    break Err("The member sent no activity for 30 minutes. Try again.".into());
                }
                continue;
            }
        };
        last_activity = Instant::now();
        for action in actions {
            match action {
                Action::Send(msg) => send(&writer, msg)?,
                Action::Status(text) => notify(json!({"type":"status","text":text}))?,
                Action::Delta(text) => notify(json!({"type":"delta","text":text}))?,
                Action::DismissPermission(id) => {
                    permissions.remove(&id);
                    notify(json!({"type":"dismiss","id":id}))?;
                }
                Action::Permission {
                    id,
                    description,
                    choices,
                } => {
                    permissions.insert(id.clone(), choices.iter().map(|c| c.id.clone()).collect());
                    notify(
                        json!({"type":"permission","permission":{"id":id,"description":description,"choices":choices}}),
                    )?;
                }
                Action::Error(error) => break 'turn Err(error),
                Action::Done {
                    text,
                    session,
                    usage,
                } => {
                    break 'turn Ok(Reply {
                        text,
                        session,
                        usage,
                    })
                }
            }
        }
    };
    drop(writer);
    // Give providers a chance to persist session metadata before closing the job.
    if result.is_ok() {
        let end = Instant::now() + Duration::from_millis(650);
        while Instant::now() < end && !ticket.handle.cancelled.load(Ordering::Acquire) {
            if child.try_wait().ok().flatten().is_some() {
                break;
            }
            thread::sleep(Duration::from_millis(25));
        }
    }
    let _ = child.start_kill();
    let _ = child.wait();
    result
}

#[cfg(test)]
mod tests;
