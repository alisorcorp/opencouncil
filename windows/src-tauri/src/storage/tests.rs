use super::Store;
use serde_json::{json, Value};
use std::sync::Arc;
use tempfile::tempdir;

fn chat(id: &str, updated: i64) -> Value {
    json!({
        "id": id,
        "title": "A proposal",
        "folder": "",
        "members": ["claude", "codex"],
        "mode": "chat",
        "lean": false,
        "effort": "high",
        "budget": 12,
        "created": 1,
        "updated": updated,
        "muted": [],
        "messages": [],
        "sessions": {}
    })
}

fn settings() -> Value {
    json!({
        "theme": "dark",
        "geminiYolo": false,
        "lastFolder": "",
        "lastMembers": ["claude", "codex"],
        "lean": false,
        "effort": "high",
        "budget": 12
    })
}

fn decision(id: &str, at: i64) -> Value {
    json!({
        "id": id,
        "folder": "",
        "at": at,
        "chatId": "a",
        "messageId": "m",
        "title": "A verdict",
        "rationale": "",
        "objections": ""
    })
}

#[test]
fn persists_updates_and_deletions_in_date_order() {
    let temp = tempdir().unwrap();
    let dir = temp.path().join("nested").join("council");
    let earlier_chat = chat("a", 1);
    let other_chat = chat("b", 2);
    let mut latest_chat = chat("a", 3);
    latest_chat["title"] = json!("Updated proposal");
    let earlier_decision = decision("a", 4);
    let other_decision = decision("b", 5);
    let latest_decision = decision("a", 6);
    let mut preferences = settings();
    preferences["theme"] = json!("light");
    preferences["extension"] = json!({"widget": true});

    {
        let store = Store::open(&dir).unwrap();
        assert_eq!(
            store.load().unwrap(),
            json!({"chats": [], "settings": null, "decisions": []})
        );
        store.put("chat", earlier_chat).unwrap();
        store.put("chat", other_chat.clone()).unwrap();
        store.put("chat", latest_chat.clone()).unwrap();
        store.put("decision", earlier_decision).unwrap();
        store.put("decision", other_decision.clone()).unwrap();
        store.put("decision", latest_decision.clone()).unwrap();
        store.put("settings", settings()).unwrap();
        store.put("settings", preferences.clone()).unwrap();
    }

    assert!(dir.join("council.sqlite3").is_file());
    let store = Store::open(&dir).unwrap();
    assert_eq!(
        store.load().unwrap(),
        json!({
            "chats": [latest_chat, other_chat],
            "settings": preferences,
            "decisions": [latest_decision, other_decision]
        })
    );
    store.remove("chat", "a").unwrap();
    store.remove("chat", "a").unwrap();
    store.remove("decision", "b").unwrap();
    drop(store);

    assert_eq!(
        Store::open(&dir).unwrap().load().unwrap(),
        json!({
            "chats": [other_chat],
            "settings": preferences,
            "decisions": [latest_decision]
        })
    );
}

#[test]
fn rejects_invalid_records_before_writing() {
    let temp = tempdir().unwrap();
    let store = Store::open(temp.path()).unwrap();
    store.put("chat", chat("a", 1)).unwrap();
    store.put("settings", settings()).unwrap();
    store.put("decision", decision("a", 2)).unwrap();
    let before = store.load().unwrap();

    let mut missing_members = chat("a", 2);
    missing_members.as_object_mut().unwrap().remove("members");
    let mut malformed_message = chat("a", 2);
    malformed_message["messages"] =
        json!([{"id": "m", "at": "2", "from": "user", "text": "", "kind": "question"}]);
    let mut wrong_timestamp = decision("a", 2);
    wrong_timestamp["at"] = json!("now");
    let mut wrong_theme = settings();
    wrong_theme["theme"] = json!(false);

    for (kind, rejected, expected) in [
        ("bogus", json!({}), "Unknown Council record kind"),
        ("chat", chat(" ", 2), "chat.id"),
        ("chat", missing_members, "chat.members"),
        ("chat", malformed_message, "chat.messages entry.at"),
        ("settings", wrong_theme, "settings.theme"),
        ("decision", wrong_timestamp, "decision.at"),
    ] {
        let error = store.put(kind, rejected).unwrap_err();
        assert!(error.contains(expected), "{error}");
    }
    assert!(store.remove("settings", "").is_err());
    assert!(store.remove("chat", "").is_err());
    assert_eq!(store.load().unwrap(), before);
}

#[test]
fn rolls_back_a_failed_sqlite_update() {
    let temp = tempdir().unwrap();
    let store = Store::open(temp.path()).unwrap();
    store.put("chat", chat("a", 1)).unwrap();
    let before = store.load().unwrap();
    store
        .lock()
        .unwrap()
        .execute_batch(
            "CREATE TRIGGER reject_update AFTER UPDATE ON records
             BEGIN SELECT RAISE(ABORT, 'test write failure'); END;",
        )
        .unwrap();

    let error = store.put("chat", chat("a", 2)).unwrap_err();
    assert!(error.contains("test write failure"), "{error}");
    assert_eq!(store.load().unwrap(), before);
    drop(store);
    assert_eq!(Store::open(temp.path()).unwrap().load().unwrap(), before);
}

#[test]
fn preserves_unicode_and_unknown_fields_in_a_large_history() {
    let temp = tempdir().unwrap();
    let dir = temp.path().join("資料 🗂");
    let id = "../chat's 日本語";
    let mut record = chat(id, 10);
    record["title"] = json!("Décision — خبر — 🗂");
    record["folder"] = json!(r"C:\Users\資料");
    record["futureField"] = json!({"flag": true});
    record["draftQuote"] = json!({"messageId": "0", "text": "引用"});
    record["sessions"] = json!({"claude": "réunion", "futureMember": "会話"});

    let text = "📚\n".repeat(8 * 1024);
    let messages: Vec<Value> = (0..200)
        .map(|index| {
            json!({
                "id": index.to_string(),
                "at": index,
                "from": "codex",
                "kind": "answer",
                "text": text,
                "usage": { "input": 12, "cost": null, "currency": null },
                "extension": [null, true, "🗣"]
            })
        })
        .collect();
    record["messages"] = Value::Array(messages);
    assert!(text.len() * 200 > 8_000_000);
    Store::open(&dir)
        .unwrap()
        .put("chat", record.clone())
        .unwrap();

    let store = Store::open(&dir).unwrap();
    assert_eq!(store.load().unwrap()["chats"][0], record);
    store.remove("chat", id).unwrap();
    assert_eq!(store.load().unwrap()["chats"], json!([]));
    assert!(!temp.path().join("chat's 日本語").exists());
}

#[test]
fn serializes_concurrent_writes() {
    let temp = tempdir().unwrap();
    let store = Arc::new(Store::open(temp.path()).unwrap());
    std::thread::scope(|scope| {
        for group in 0..4 {
            let store = store.clone();
            scope.spawn(move || {
                for record in 0..8 {
                    let index = group * 8 + record;
                    store.put("chat", chat(&format!("{index}"), index)).unwrap();
                }
            });
        }
    });
    let loaded = store.load().unwrap();
    let chats = loaded["chats"].as_array().unwrap();
    assert_eq!(chats.len(), 32);
    assert_eq!(chats[0]["updated"], 31);
    assert_eq!(chats[31]["updated"], 0);
}
