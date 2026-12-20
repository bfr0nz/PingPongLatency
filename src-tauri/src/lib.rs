#[cfg(not(all(target_os = "windows", target_arch = "x86_64", target_env = "msvc")))]
compile_error!("Build for x86_64-pc-windows-msvc (Intel or AMD Windows x64).");

mod commands;
mod db;
mod models;
mod ping;
mod scheduler;

use std::sync::mpsc::Sender;
use std::{path::PathBuf, sync::Arc};
use tauri::Manager;

#[derive(Clone)]
pub struct AppState {
    pub db_path: Arc<PathBuf>,
    pub scheduler: Sender<scheduler::Message>,
}

pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_log::Builder::new().build())
        .plugin(tauri_plugin_opener::init())
        .setup(|app| {
            let db_path = app.path().app_data_dir()?.join("latency.sqlite3");

            if let Some(parent) = db_path.parent() {
                std::fs::create_dir_all(parent)?;
            }

            db::initialize_database(&db_path)?;

            let state = AppState {
                db_path: Arc::new(db_path.clone()),
                scheduler: scheduler::start(app.handle().clone(), db::open_connection(&db_path)?)?,
            };

            app.manage(state);
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            commands::add_host,
            commands::delete_host,
            commands::get_history,
            commands::list_hosts,
            commands::update_host_interval
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}
