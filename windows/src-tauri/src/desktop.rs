use crate::environment::Installation;
use crate::protocol::Turn;
use crate::runner::{self, Jobs, Reply};
use crate::storage::Store;
use serde_json::Value;
use std::{
    path::{Path, PathBuf},
    sync::Arc,
};
use tauri::{ipc::Channel, AppHandle, Manager, State};
use url::Url;

fn installation(app: &AppHandle) -> Result<Installation, String> {
    let home = app.path().home_dir().map_err(|e| e.to_string())?;
    let resources = app.path().resource_dir().map_err(|e| e.to_string())?;
    Ok(Installation::discover(home, &resources))
}

async fn blocking<T: Send + 'static>(
    task: impl FnOnce() -> Result<T, String> + Send + 'static,
) -> Result<T, String> {
    tauri::async_runtime::spawn_blocking(task)
        .await
        .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn environment(app: AppHandle) -> Result<Value, String> {
    blocking(move || Ok(installation(&app)?.status())).await
}

#[tauri::command]
async fn load_state(store: State<'_, Arc<Store>>) -> Result<Value, String> {
    let db = store.inner().clone();
    blocking(move || db.load()).await
}

#[tauri::command]
async fn save_record(
    store: State<'_, Arc<Store>>,
    kind: String,
    value: Value,
) -> Result<(), String> {
    let db = store.inner().clone();
    blocking(move || db.put(&kind, value)).await
}

#[tauri::command]
async fn remove_record(
    store: State<'_, Arc<Store>>,
    kind: String,
    id: String,
) -> Result<(), String> {
    let db = store.inner().clone();
    blocking(move || db.remove(&kind, &id)).await
}

#[tauri::command]
async fn run_turn(app: AppHandle, turn: Turn, on_event: Channel<Value>) -> Result<Reply, String> {
    // Register before dispatch so Stop also reaches a queued launch.
    let ticket = app.state::<Jobs>().register(&turn.id)?;
    blocking(move || {
        runner::execute(&installation(&app)?, &turn, ticket, move |value| {
            on_event
                .send(value)
                .map_err(|_| "Chat window closed.".to_owned())
        })
    })
    .await
}

#[tauri::command]
fn cancel_turn(jobs: State<'_, Jobs>, id: String) {
    jobs.cancel(&id);
}

#[tauri::command]
fn decide(
    jobs: State<'_, Jobs>,
    id: String,
    request: String,
    choice: String,
) -> Result<(), String> {
    jobs.decide(&id, request, choice)
}

#[tauri::command]
async fn pick_folder() -> Result<Option<String>, String> {
    blocking(|| {
        Ok(rfd::FileDialog::new()
            .set_title("Choose project folder")
            .pick_folder()
            .map(|p| p.display().to_string()))
    })
    .await
}

#[tauri::command]
async fn project_folder(path: String) -> Result<String, String> {
    blocking(move || {
        let dir = Path::new(&path);
        if !dir.is_absolute() || !dir.is_dir() {
            return Err("Choose an existing project folder using its full path.".into());
        }
        let real = dir
            .canonicalize()
            .map_err(|e| format!("Cannot access this folder. {e}"))?;
        // Present conventional drive/UNC paths to member tools.
        let path = real.to_string_lossy();
        if let Some(share) = path.strip_prefix(r"\\?\UNC\") {
            return Ok(format!(r"\\{share}"));
        }
        Ok(path.strip_prefix(r"\\?\").unwrap_or(&path).to_owned())
    })
    .await
}

#[tauri::command]
async fn open_link(href: String) -> Result<(), String> {
    let url = Url::parse(&href).map_err(|_| "Invalid link.")?;
    if !matches!(url.scheme(), "http" | "https")
        || !url.has_host()
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return Err("Only public web links can be opened.".into());
    }
    blocking(move || open::that(url.as_str()).map_err(|e| e.to_string())).await
}

#[tauri::command]
async fn reveal_file(folder: String, path: String) -> Result<(), String> {
    blocking(move || {
        let file = crate::files::project_file(Path::new(&folder), Path::new(&path))?;
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            let explorer = std::env::var_os("SystemRoot")
                .map(PathBuf::from)
                .ok_or("Could not locate Explorer.")?
                .join("explorer.exe");
            let name = file.to_string_lossy();
            std::process::Command::new(explorer)
                .raw_arg("/select,")
                .arg(name.strip_prefix(r"\\?\").unwrap_or(&name))
                .spawn()
                .map_err(|e| e.to_string())?;
        }
        #[cfg(not(windows))]
        open::that(file.parent().ok_or("Missing parent folder.")?).map_err(|e| e.to_string())?;
        Ok(())
    })
    .await
}

#[tauri::command]
async fn export_chat(name: String, content: String, format: String) -> Result<bool, String> {
    blocking(move || {
        let (label, extension) = match format.as_str() {
            "md" => ("Markdown", "md"),
            "html" => ("Web page", "html"),
            _ => return Err("Unsupported export format.".into()),
        };
        let base: String = name
            .chars()
            .filter(|c| c.is_alphanumeric() || " -_".contains(*c))
            .take(96)
            .collect();
        let base = if base.trim().is_empty() {
            "Council"
        } else {
            base.trim()
        };
        let Some(path) = rfd::FileDialog::new()
            .set_title("Export conversation")
            .set_file_name(format!("{base}.{extension}"))
            .add_filter(label, &[extension])
            .save_file()
        else {
            return Ok(false);
        };
        if !path
            .extension()
            .and_then(|s| s.to_str())
            .is_some_and(|s| s.eq_ignore_ascii_case(extension))
        {
            return Err(format!("Use the .{extension} extension."));
        }
        std::fs::write(path, content).map_err(|e| format!("Couldn’t save the file. {e}"))?;
        Ok(true)
    })
    .await
}

fn data_dir(app: &AppHandle) -> tauri::Result<PathBuf> {
    app.path().app_local_data_dir()
}

pub fn run() {
    let jobs = Jobs::default();
    let cleanup = jobs.clone();
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _, _| {
            if let Some(window) = app.get_webview_window("main") {
                let _ = window.unminimize();
                let _ = window.show();
                let _ = window.set_focus();
            }
        }))
        .setup(|app| {
            let dir = data_dir(app.handle())?;
            app.manage(Arc::new(Store::open(&dir).map_err(std::io::Error::other)?));
            Ok(())
        })
        .manage(jobs)
        .invoke_handler(tauri::generate_handler![
            environment,
            load_state,
            save_record,
            remove_record,
            run_turn,
            cancel_turn,
            decide,
            pick_folder,
            project_folder,
            open_link,
            reveal_file,
            export_chat
        ])
        .build(tauri::generate_context!())
        .expect("Could not start Open Council")
        .run(move |_, event| {
            if matches!(
                event,
                tauri::RunEvent::Exit | tauri::RunEvent::ExitRequested { .. }
            ) {
                cleanup.stop_all();
            }
        });
}
