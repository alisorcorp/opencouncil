use crate::protocol::{Action, Choice, Launch, Protocol, Resources, Turn};
use serde_json::Value;
use std::collections::VecDeque;

mod claude;
mod codex;
#[cfg(test)]
mod tests;

pub fn start(turn: &Turn, _resources: &Resources) -> Result<(Launch, Box<dyn Protocol>), String> {
    if !matches!(
        turn.effort.as_str(),
        "low" | "medium" | "high" | "xhigh" | "default"
    ) {
        return Err("The selected reasoning effort is unavailable.".into());
    }
    if let Some(id) = &turn.resume {
        // Both CLIs report UUIDs. An unchecked ID could be parsed as another CLI switch.
        if id.len() != 36
            || !id.bytes().enumerate().all(|(index, byte)| match index {
                8 | 13 | 18 | 23 => byte == b'-',
                _ => byte.is_ascii_hexdigit(),
            })
        {
            return Err("The saved CLI session ID is invalid.".into());
        }
    }
    match turn.member.as_str() {
        "claude" => Ok(claude::start(turn)),
        "codex" => Ok(codex::start(turn)),
        _ => Err(format!("Unknown CLI member: {}.", turn.member)),
    }
}

fn event(line: &str, member: &str) -> Result<Option<Value>, Vec<Action>> {
    let line = line.trim();
    if line.is_empty() {
        return Ok(None);
    }
    match serde_json::from_str::<Value>(line) {
        Ok(value) if value.is_object() => Ok(Some(value)),
        _ => Err(vec![Action::Error(format!(
            "{member} emitted invalid protocol output. Check the installed CLI version."
        ))]),
    }
}

fn choices(allow: &str) -> Vec<Choice> {
    vec![
        Choice {
            id: "allow".into(),
            label: allow.into(),
        },
        Choice {
            id: "deny".into(),
            label: "Deny".into(),
        },
    ]
}

struct ApprovalQueue<T> {
    requests: VecDeque<(String, String, Vec<Choice>, T)>,
}

impl<T> ApprovalQueue<T> {
    fn new() -> Self {
        Self {
            requests: VecDeque::new(),
        }
    }

    fn push(
        &mut self,
        id: String,
        description: String,
        choices: Vec<Choice>,
        request: T,
    ) -> Vec<Action> {
        if self.requests.iter().any(|(pending, ..)| pending == &id) {
            return vec![Action::Error(
                "The CLI reused a pending permission request ID.".into(),
            )];
        }
        self.requests.push_back((id, description, choices, request));
        if self.requests.len() == 1 {
            self.next().into_iter().collect()
        } else {
            Vec::new()
        }
    }

    fn take(&mut self, id: &str, choice: &str) -> Option<T> {
        let (pending, _, choices, _) = self.requests.front()?;
        if pending != id || !choices.iter().any(|option| option.id == choice) {
            return None;
        }
        self.requests.pop_front().map(|(_, _, _, request)| request)
    }

    fn cancel(&mut self, id: &str) -> Vec<Action> {
        let index = self.requests.iter().position(|(pending, ..)| pending == id);
        if let Some(index) = index {
            self.requests.remove(index);
            if index == 0 {
                let mut actions = vec![Action::DismissPermission(id.into())];
                actions.extend(self.next());
                return actions;
            }
        }
        Vec::new()
    }

    fn next(&self) -> Option<Action> {
        let (id, description, choices, _) = self.requests.front()?;
        Some(Action::Permission {
            id: id.clone(),
            description: description.clone(),
            choices: choices.clone(),
        })
    }
}

fn message(value: &Value) -> Option<String> {
    let text = value.as_str().or_else(|| value["message"].as_str())?;
    (!text.trim().is_empty()).then(|| text.chars().take(4000).collect())
}
