use rusqlite::{params, Connection};
use serde_json::{Map, Value};
use std::{
    fs,
    path::Path,
    sync::{Mutex, MutexGuard},
    time::Duration,
};

pub struct Store {
    connection: Mutex<Connection>,
}

impl Store {
    pub fn open(dir: &Path) -> Result<Self, String> {
        fs::create_dir_all(dir)
            .map_err(|error| format!("Create the Council data directory: {error}"))?;
        let connection = Connection::open(dir.join("council.sqlite3")).map_err(database_error)?;
        connection
            .busy_timeout(Duration::from_secs(5))
            .map_err(database_error)?;
        connection
            .execute_batch(
                "PRAGMA synchronous = FULL;
                 BEGIN;
                 CREATE TABLE IF NOT EXISTS records (
                     kind TEXT NOT NULL CHECK (kind IN ('chat', 'settings', 'decision')),
                     id TEXT NOT NULL,
                     sort_at REAL NOT NULL,
                     body TEXT NOT NULL,
                     PRIMARY KEY (kind, id)
                 );
                 CREATE INDEX IF NOT EXISTS records_by_date
                     ON records (kind, sort_at DESC, id);
                 COMMIT;",
            )
            .map_err(database_error)?;
        Ok(Self {
            connection: Mutex::new(connection),
        })
    }

    pub fn load(&self) -> Result<Value, String> {
        let connection = self.lock()?;
        let mut statement = connection
            .prepare("SELECT kind, body FROM records ORDER BY kind, sort_at DESC, id")
            .map_err(database_error)?;
        let mut rows = statement.query([]).map_err(database_error)?;
        let mut chats = Vec::new();
        let mut settings = Value::Null;
        let mut decisions = Vec::new();

        while let Some(row) = rows.next().map_err(database_error)? {
            let kind: String = row.get(0).map_err(database_error)?;
            let body: String = row.get(1).map_err(database_error)?;
            let value: Value = serde_json::from_str(&body)
                .map_err(|error| format!("Read stored Council {kind}: {error}"))?;
            match kind.as_str() {
                "chat" => chats.push(value),
                "settings" => settings = value,
                "decision" => decisions.push(value),
                _ => return Err(format!("Unknown stored Council record kind: {kind}")),
            }
        }

        Ok(Value::Object(Map::from_iter([
            ("chats".to_owned(), Value::Array(chats)),
            ("settings".to_owned(), settings),
            ("decisions".to_owned(), Value::Array(decisions)),
        ])))
    }

    pub fn put(&self, kind: &str, value: Value) -> Result<(), String> {
        let (id, sort_at) = match kind {
            "chat" => {
                validate_chat(&value)?;
                record_key(&value, kind, "updated")?
            }
            "settings" => {
                validate_settings(&value)?;
                ("", 0.0)
            }
            "decision" => {
                let decision = Fields::new(&value, "decision")?;
                decision.check(
                    &[
                        "folder",
                        "chatId",
                        "messageId",
                        "title",
                        "rationale",
                        "objections",
                    ],
                    Value::is_string,
                )?;
                record_key(&value, kind, "at")?
            }
            _ => return Err(format!("Unknown Council record kind: {kind}")),
        };

        let body = serde_json::to_string(&value)
            .map_err(|error| format!("Encode Council {kind}: {error}"))?;
        self.lock()?
            .execute(
                "INSERT INTO records (kind, id, sort_at, body) VALUES (?1, ?2, ?3, ?4)
                 ON CONFLICT (kind, id) DO UPDATE
                 SET sort_at = excluded.sort_at, body = excluded.body",
                params![kind, id, sort_at, body],
            )
            .map_err(database_error)?;
        Ok(())
    }

    pub fn remove(&self, kind: &str, id: &str) -> Result<(), String> {
        if !matches!(kind, "chat" | "decision") {
            return Err(format!("Cannot remove Council record kind: {kind}"));
        }
        if id.trim().is_empty() {
            return Err(format!("Invalid {kind}.id"));
        }
        self.lock()?
            .execute(
                "DELETE FROM records WHERE kind = ?1 AND id = ?2",
                params![kind, id],
            )
            .map_err(database_error)?;
        Ok(())
    }

    fn lock(&self) -> Result<MutexGuard<'_, Connection>, String> {
        self.connection
            .lock()
            .map_err(|_| "Council database lock is poisoned".to_owned())
    }
}

fn database_error(error: rusqlite::Error) -> String {
    format!("Council database: {error}")
}

fn record_key<'a>(
    value: &'a Value,
    kind: &str,
    time_field: &str,
) -> Result<(&'a str, f64), String> {
    let id = value["id"]
        .as_str()
        .filter(|id| !id.trim().is_empty())
        .ok_or_else(|| format!("Invalid {kind}.id"))?;
    let sort_at = value[time_field]
        .as_f64()
        .ok_or_else(|| format!("Invalid {kind}.{time_field}"))?;
    Ok((id, sort_at))
}

const MEMBERS: &[&str] = &["claude", "codex", "deepseek", "gemini"];
const EFFORTS: &[&str] = &["low", "medium", "high", "xhigh"];

fn one_of(choices: &'static [&'static str]) -> impl Fn(&Value) -> bool {
    move |value| value.as_str().is_some_and(|text| choices.contains(&text))
}

fn members(value: &Value) -> bool {
    value
        .as_array()
        .is_some_and(|entries| entries.iter().all(one_of(MEMBERS)))
}

fn validate_settings(value: &Value) -> Result<(), String> {
    let settings = Fields::new(value, "settings")?;
    settings.check(&["theme"], one_of(&["dark", "light", "system"]))?;
    settings.check(&["geminiYolo", "lean"], Value::is_boolean)?;
    settings.check(&["lastFolder"], Value::is_string)?;
    settings.check(&["lastMembers"], members)?;
    settings.check(&["effort"], one_of(EFFORTS))?;
    settings.check(&["budget"], Value::is_number)
}

fn validate_chat(value: &Value) -> Result<(), String> {
    let chat = Fields::new(value, "chat")?;
    chat.check(&["title", "folder"], Value::is_string)?;
    chat.check(&["created", "budget"], Value::is_number)?;
    chat.check(&["members", "muted"], members)?;
    chat.check(&["mode"], one_of(&["chat", "verdict"]))?;
    chat.check(&["lean"], Value::is_boolean)?;
    chat.check(&["effort"], one_of(EFFORTS))?;
    chat.check_optional(&["writer", "moderator"], one_of(MEMBERS))?;
    chat.check_optional(&["rounds", "unread"], Value::is_number)?;
    chat.check_optional(&["anonymous", "archived"], Value::is_boolean)?;
    chat.check_optional(&["independentId", "draft"], Value::is_string)?;

    let sessions = Fields::new(&value["sessions"], "chat.sessions")?;
    sessions.check_optional(MEMBERS, Value::is_string)?;
    if let Some(origin) = chat.fields.get("origin") {
        Fields::new(origin, "chat.origin")?
            .check(&["id", "title", "messageId"], Value::is_string)?;
    }
    if let Some(draft_quote) = chat.fields.get("draftQuote") {
        Fields::new(draft_quote, "chat.draftQuote")?
            .check(&["messageId", "text"], Value::is_string)?;
    }
    let messages = value["messages"]
        .as_array()
        .ok_or_else(|| chat.invalid("messages"))?;
    for message in messages {
        validate_message(message)?;
    }
    Ok(())
}

fn validate_message(value: &Value) -> Result<(), String> {
    let message = Fields::new(value, "chat.messages entry")?;
    message.check(&["id", "text"], Value::is_string)?;
    message.check(&["at"], Value::is_number)?;
    message.check(&["from"], |value| value == "user" || one_of(MEMBERS)(value))?;
    message.check(
        &["kind"],
        one_of(&[
            "question",
            "answer",
            "wrap",
            "summary",
            "challenge",
            "check",
            "revision",
            "review",
            "verdict",
            "error",
            "quiet",
        ]),
    )?;
    message.check_optional(&["to"], members)?;
    message.check_optional(&["questionId", "sourceId", "quote"], Value::is_string)?;
    message.check_optional(&["checkMode"], one_of(&["reasoning", "files", "web"]))?;
    message.check_optional(&["independent", "bookmarked"], Value::is_boolean)?;
    message.check_optional(&["round"], Value::is_number)?;
    message.check_optional(
        &["revision"],
        one_of(&["revised", "unchanged", "uncertain"]),
    )?;

    if let Some(usage) = message.fields.get("usage") {
        let usage = Fields::new(usage, "chat.messages entry usage")?;
        usage.check_optional(
            &[
                "input",
                "output",
                "cached",
                "cost",
                "contextUsed",
                "contextSize",
            ],
            |value| value.is_number() || value.is_null(),
        )?;
        usage.check_optional(&["currency"], |value| value.is_string() || value.is_null())?;
    }
    Ok(())
}

struct Fields<'a> {
    fields: &'a Map<String, Value>,
    name: &'static str,
}

impl<'a> Fields<'a> {
    fn new(value: &'a Value, name: &'static str) -> Result<Self, String> {
        let fields = value.as_object().ok_or_else(|| format!("Invalid {name}"))?;
        Ok(Self { fields, name })
    }

    fn check(&self, names: &[&str], valid: impl Fn(&Value) -> bool) -> Result<(), String> {
        for name in names {
            if !self.fields.get(*name).is_some_and(&valid) {
                return Err(self.invalid(name));
            }
        }
        Ok(())
    }

    fn check_optional(&self, names: &[&str], valid: impl Fn(&Value) -> bool) -> Result<(), String> {
        for name in names {
            if self.fields.get(*name).is_some_and(|value| !valid(value)) {
                return Err(self.invalid(name));
            }
        }
        Ok(())
    }

    fn invalid(&self, field: &str) -> String {
        format!("Invalid {}.{field}", self.name)
    }
}

#[cfg(test)]
mod tests;
