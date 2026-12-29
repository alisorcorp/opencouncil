use crate::protocol::Resources;
use serde_json::{json, Value};
use std::{
    env,
    path::{Path, PathBuf},
    process::Command,
};

const COMMANDS: [(&str, &str, &str); 4] = [
    ("claude", "claude", "@anthropic-ai/claude-code/cli.js"),
    ("codex", "codex", "@openai/codex/bin/codex.js"),
    ("deepseek", "dsh", "@deepseek-ai/dsh/lib/bin.js"),
    ("gemini", "agy", ""),
];

#[derive(Debug)]
pub struct Executable {
    path: PathBuf,
    script: Option<PathBuf>,
}

impl Executable {
    pub fn command(&self) -> Command {
        let mut cmd = Command::new(&self.path);
        if let Some(script) = &self.script {
            cmd.arg(script);
        }
        cmd
    }
}

pub struct Installation {
    roots: Vec<PathBuf>,
    pub resources: Resources,
}

fn native(roots: &[PathBuf], name: &str) -> Option<PathBuf> {
    let file = format!("{name}{}", env::consts::EXE_SUFFIX);
    roots.iter().map(|d| d.join(&file)).find(|p| p.is_file())
}

fn npm_entry(roots: &[PathBuf], path: &str) -> Option<PathBuf> {
    if path.is_empty() {
        return None;
    }
    roots
        .iter()
        .flat_map(|dir| {
            let mut dirs = vec![dir.join("node_modules"), dir.join("../lib/node_modules")];
            if dir.ends_with(".bin") {
                if let Some(root) = dir.parent() {
                    dirs.push(root.to_owned());
                }
            }
            dirs
        })
        .map(|d| d.join(path))
        .find(|file| file.is_file())
}

impl Installation {
    pub fn discover(home: PathBuf, resources: &Path) -> Self {
        // Never search the selected project or resolve relative PATH entries there.
        let mut roots: Vec<_> = env::split_paths(&env::var_os("PATH").unwrap_or_default())
            .filter(|d| d.is_absolute())
            .collect();
        for path in [
            ".local/bin",
            ".codex/packages/standalone/current/bin",
            "AppData/Roaming/npm",
            ".npm-global/bin",
            ".npm-global",
            ".bun/bin",
            ".antigravity/antigravity/bin",
            "AppData/Local/agy/bin",
            "AppData/Local/Programs/Antigravity/bin",
        ] {
            roots.push(home.join(path));
        }
        if let Some(roaming) = env::var_os("APPDATA")
            .map(PathBuf::from)
            .filter(|d| d.is_absolute())
        {
            roots.push(roaming.join("npm"));
        }
        // An optional per-user runtime keeps the tools independent of the
        // Node version selected for project builds.
        let tools = home.join(".local/share/opencouncil/members");
        let node = native(std::slice::from_ref(&tools), "node").or_else(|| native(&roots, "node"));
        roots.push(tools);
        let search = Some(home.join(".pi/agent/npm/node_modules/pi-web-access/dist/mcp-cli.js"))
            .filter(|path| path.is_file())
            .or_else(|| npm_entry(&roots, "pi-web-access/dist/mcp-cli.js"));
        let patch = resources.join("dsh-openrouter.yml");
        Self {
            roots,
            resources: Resources {
                home,
                node,
                search,
                patch,
            },
        }
    }

    pub fn program(&self, member: &str) -> Result<Executable, String> {
        let (_, name, js) = COMMANDS
            .iter()
            .find(|(m, _, _)| *m == member)
            .ok_or("Unknown member.")?;
        let program = if let Some(path) = native(&self.roots, name) {
            Executable { path, script: None }
        } else if let Some(script) = npm_entry(&self.roots, js) {
            Executable {
                path: self
                    .resources
                    .node
                    .clone()
                    .ok_or("Install Node.js and reopen Council.")?,
                script: Some(script),
            }
        } else {
            return Err(format!(
                "Couldn’t find {name}. Install the CLI, sign in and reopen Council."
            ));
        };
        if member == "deepseek" {
            if self.resources.node.is_none() || self.resources.search.is_none() {
                return Err("DeepSeek requires Node.js and pi-web-access for web search.".into());
            }
            if !self.resources.patch.is_file() {
                return Err("Missing the DeepSeek profile. Reinstall Open Council.".into());
            }
        }
        Ok(program)
    }

    pub fn status(&self) -> Value {
        let mut results = json!({});
        for (member, _, _) in COMMANDS {
            results[member] = match self.program(member) {
                Ok(exe) => {
                    json!({"available": true, "detail": exe.script.unwrap_or(exe.path).display().to_string()})
                }
                Err(detail) => json!({"available": false, "detail": detail}),
            };
        }
        results
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn per_user_runtime_is_used_without_changing_path() {
        let home = tempfile::tempdir().unwrap();
        let root = home.path().join(".local/share/opencouncil/members");
        std::fs::create_dir_all(&root).unwrap();
        let node = root.join(format!("node{}", env::consts::EXE_SUFFIX));
        std::fs::write(&node, "").unwrap();
        let installation = Installation::discover(home.path().into(), home.path());
        assert_eq!(installation.resources.node, Some(node));
        assert!(installation.roots.contains(&root));
    }
    #[test]
    fn node_packages_run_directly_without_a_shell() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().join("tools & scripts");
        let entry = root.join("node_modules/@openai/codex/bin/codex.js");
        std::fs::create_dir_all(entry.parent().unwrap()).unwrap();
        std::fs::write(&entry, "").unwrap();
        let node = root.join("node.exe");
        let install = Installation {
            roots: vec![root.clone()],
            resources: Resources {
                node: Some(node.clone()),
                ..Default::default()
            },
        };
        let cmd = install.program("codex").unwrap().command();
        assert_eq!(cmd.get_program(), node.as_os_str());
        assert_eq!(
            cmd.get_args().map(Path::new).collect::<Vec<_>>(),
            vec![entry.as_path()]
        );
        std::fs::write(root.join("agy.cmd"), "ignore me").unwrap();
        assert!(!install.status()["gemini"]["available"].as_bool().unwrap());
        assert!(install.program("../claude").is_err());
    }
    #[test]
    fn requires_the_search_dependencies_before_sending() {
        let tmp = tempfile::tempdir().unwrap();
        let file = tmp.path().join(format!("dsh{}", env::consts::EXE_SUFFIX));
        std::fs::write(file, "").unwrap();
        let i = Installation {
            roots: vec![tmp.path().into()],
            resources: Resources::default(),
        };
        assert!(i.program("deepseek").unwrap_err().contains("pi-web-access"));
    }
}
