use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::path::PathBuf;

#[derive(Debug, Deserialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct Turn {
    pub id: String,
    pub member: String,
    pub cwd: String,
    pub prompt: String,
    pub resume: Option<String>,
    pub read_only: bool,
    #[serde(default)]
    pub web_check: bool,
    pub lean: bool,
    pub yolo: bool,
    pub effort: String,
}

#[derive(Debug, Default, Clone)]
pub struct Resources {
    pub home: PathBuf,
    pub patch: PathBuf,
    pub node: Option<PathBuf>,
    pub search: Option<PathBuf>,
}

#[derive(Debug, Default, Clone)]
pub struct Launch {
    pub args: Vec<String>,
    pub env: Vec<(String, String)>,
    pub initial: Vec<Value>,
    pub close_stdin: bool,
}

#[derive(Default, Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Usage {
    pub input: Option<u64>,
    pub output: Option<u64>,
    pub cached: Option<u64>,
    pub cost: Option<f64>,
    pub currency: Option<String>,
    pub context_used: Option<u64>,
    pub context_size: Option<u64>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Choice {
    pub id: String,
    pub label: String,
}

#[derive(Debug, Clone)]
pub enum Action {
    Send(Value),
    Status(String),
    Delta(String),
    DismissPermission(String),
    Permission {
        id: String,
        description: String,
        choices: Vec<Choice>,
    },
    Done {
        text: String,
        session: Option<String>,
        usage: Usage,
    },
    Error(String),
}

pub trait Protocol: Send {
    fn on_line(&mut self, line: &str) -> Vec<Action>;
    fn approve(&mut self, id: &str, choice: &str) -> Vec<Action>;
    fn on_exit(&mut self, _success: bool) -> Vec<Action> {
        vec![Action::Error(
            "Member disconnected before replying. Check its installation and sign-in.".into(),
        )]
    }
}
