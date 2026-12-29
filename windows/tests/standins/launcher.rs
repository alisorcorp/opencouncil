use std::{env, path::Path, process::Command};

fn main() {
    let exe = env::current_exe().unwrap();
    let member = match exe.file_stem().and_then(|s| s.to_str()) {
        Some("claude") => "claude",
        Some("codex") => "codex",
        Some("agy") => "gemini",
        Some("dsh") => "deepseek",
        _ => panic!("Unknown fixture"),
    };
    let fixture = exe.parent().unwrap().parent().unwrap().join("cli.mjs");
    let node = env::var_os("STANDIN_NODE").unwrap();
    assert!(Path::new(&node).is_absolute());
    let status = Command::new(node)
        .arg(fixture)
        .arg(member)
        .args(env::args_os().skip(1))
        .status()
        .unwrap();
    std::process::exit(status.code().unwrap_or(1));
}
