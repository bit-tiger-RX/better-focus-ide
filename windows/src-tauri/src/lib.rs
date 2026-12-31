// SPDX-License-Identifier: GPL-3.0-or-later

mod answers;
mod focus;
mod install;
mod logging;
mod paths;
mod protocol;
mod settings;
mod socket;
mod state;
mod tomlcfg;

use crate::protocol::AgentSocketMessage;
use crate::settings::Settings;
use crate::socket::{SocketServer, StartOutcome};
use crate::state::{AppState, OverlaySnapshot};
use parking_lot::Mutex;
use std::sync::Arc;
use tauri::menu::{Menu, MenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Emitter, Manager, WebviewUrl, WebviewWindowBuilder};

pub struct Runtime {
    pub state: Mutex<AppState>,
    pub socket: Mutex<SocketServer>,
}

impl Runtime {
    fn new() -> Self {
        Self {
            state: Mutex::new(AppState::new(Settings::load())),
            socket: Mutex::new(SocketServer::new()),
        }
    }
}

pub fn run() {
    let runtime = Arc::new(Runtime::new());
    tauri::Builder::default()
        .manage(runtime.clone())
        .setup(move |app| {
            resolve_hooks_dir(app.handle());
            start_socket(app.handle().clone(), runtime.clone())?;
            build_tray(app.handle())?;
            position_overlay(app.handle());
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            snapshot,
            toggle_expand,
            toggle_pin,
            answer_question,
            answer_permission,
            open_notice,
            save_settings,
            install_hooks,
            uninstall_hook,
            doctor_report,
            collapse_notice
        ])
        .run(tauri::generate_context!())
        .expect("error while running BetterFocusIDE");
}

fn resolve_hooks_dir(app: &AppHandle) {
    let mut candidates = Vec::new();
    if let Ok(dir) = app.path().resource_dir() {
        candidates.push(dir.join("hooks"));
        candidates.push(dir.join("resources").join("hooks"));
    }
    candidates.push(std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../hooks"));
    if let Some(found) = candidates.into_iter().find(|path| path.join("host-hook.py").is_file()) {
        install::set_hooks_dir(found);
    }
}

fn start_socket(app: AppHandle, runtime: Arc<Runtime>) -> Result<(), Box<dyn std::error::Error>> {
    let handle = app.clone();
    let runtime_cb = runtime.clone();
    let outcome = runtime.socket.lock().start(move |message: AgentSocketMessage| {
        let notice_token = {
            let mut state = runtime_cb.state.lock();
            state.handle_message(message);
            state.notice_token()
        };
        emit_snapshot(&handle, &runtime_cb);
        schedule_notice_collapse(handle.clone(), runtime_cb.clone(), notice_token);
    });
    match outcome {
        StartOutcome::Started => Ok(()),
        StartOutcome::AlreadyRunning => {
            logging::info("app", "another instance is already running");
            std::process::exit(0);
        }
        StartOutcome::Failed(err) => Err(err.into()),
    }
}

fn schedule_notice_collapse(app: AppHandle, runtime: Arc<Runtime>, token: Option<(u64, f64)>) {
    let Some((generation, seconds)) = token else {
        return;
    };
    std::thread::spawn(move || {
        let millis = (seconds.max(1.0) * 1000.0) as u64;
        std::thread::sleep(std::time::Duration::from_millis(millis));
        {
            let mut state = runtime.state.lock();
            if !state.collapse_notice_if(generation) {
                return;
            }
        }
        emit_snapshot(&app, &runtime);
    });
}

fn emit_snapshot(app: &AppHandle, runtime: &Runtime) {
    let snap = runtime.state.lock().snapshot();
    resize_for_snapshot(app, &snap);
    let _ = app.emit("overlay://state", snap);
}

fn resize_for_snapshot(app: &AppHandle, snap: &OverlaySnapshot) {
    let Some(window) = app.get_webview_window("overlay") else {
        return;
    };
    let (width, height) = if snap.expanded {
        (snap.settings.card_width.max(360.0), 280.0)
    } else {
        (220.0, 64.0)
    };
    let _ = window.set_size(tauri::Size::Logical(tauri::LogicalSize { width, height }));
    position_overlay(app);
}

fn position_overlay(app: &AppHandle) {
    let Some(window) = app.get_webview_window("overlay") else {
        return;
    };
    if let Ok(Some(monitor)) = window.current_monitor() {
        let size = monitor.size();
        let scale = monitor.scale_factor();
        let win = window.outer_size().unwrap_or(tauri::PhysicalSize {
            width: 220,
            height: 64,
        });
        let x = ((size.width as f64 - win.width as f64) / 2.0 / scale).round();
        let _ = window.set_position(tauri::Position::Logical(tauri::LogicalPosition {
            x,
            y: 8.0,
        }));
    }
}

fn build_tray(app: &AppHandle) -> tauri::Result<()> {
    let settings = MenuItem::with_id(app, "settings", "设置", true, None::<&str>)?;
    let install = MenuItem::with_id(app, "install", "安装 Hook / Plugin", true, None::<&str>)?;
    let doctor = MenuItem::with_id(app, "doctor", "自检", true, None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit", "退出", true, None::<&str>)?;
    let menu = Menu::with_items(app, &[&settings, &install, &doctor, &quit])?;
    let handle = app.clone();
    TrayIconBuilder::new()
        .menu(&menu)
        .on_menu_event(move |app, event| match event.id.as_ref() {
            "settings" | "doctor" | "install" => {
                let _ = open_settings(app);
            }
            "quit" => app.exit(0),
            _ => {}
        })
        .on_tray_icon_event(move |_tray, event| {
            if let TrayIconEvent::Click {
                button: MouseButton::Left,
                button_state: MouseButtonState::Up,
                ..
            } = event
            {
                let _ = open_settings(&handle);
            }
        })
        .build(app)?;
    Ok(())
}

fn open_settings(app: &AppHandle) -> tauri::Result<()> {
    if let Some(existing) = app.get_webview_window("settings") {
        let _ = existing.show();
        let _ = existing.set_focus();
        return Ok(());
    }
    WebviewWindowBuilder::new(app, "settings", WebviewUrl::App("settings.html".into()))
        .title("BetterFocusIDE 设置")
        .inner_size(520.0, 640.0)
        .build()?;
    Ok(())
}

#[tauri::command]
fn snapshot(runtime: tauri::State<Arc<Runtime>>) -> OverlaySnapshot {
    runtime.state.lock().snapshot()
}

#[tauri::command]
fn toggle_expand(app: AppHandle, runtime: tauri::State<Arc<Runtime>>) -> OverlaySnapshot {
    runtime.state.lock().toggle_expand();
    let snap = runtime.state.lock().snapshot();
    resize_for_snapshot(&app, &snap);
    snap
}

#[tauri::command]
fn toggle_pin(app: AppHandle, runtime: tauri::State<Arc<Runtime>>) -> OverlaySnapshot {
    runtime.state.lock().toggle_pin();
    let snap = runtime.state.lock().snapshot();
    resize_for_snapshot(&app, &snap);
    snap
}

#[tauri::command]
fn answer_question(
    app: AppHandle,
    runtime: tauri::State<Arc<Runtime>>,
    index: i64,
    custom: Option<String>,
    selected: Option<Vec<i64>>,
) -> OverlaySnapshot {
    runtime
        .state
        .lock()
        .answer_question(index, custom, selected.unwrap_or_default());
    let snap = runtime.state.lock().snapshot();
    resize_for_snapshot(&app, &snap);
    snap
}

#[tauri::command]
fn answer_permission(
    app: AppHandle,
    runtime: tauri::State<Arc<Runtime>>,
    decision: String,
) -> OverlaySnapshot {
    runtime.state.lock().answer_permission(&decision);
    let snap = runtime.state.lock().snapshot();
    resize_for_snapshot(&app, &snap);
    snap
}

#[tauri::command]
fn open_notice(runtime: tauri::State<Arc<Runtime>>) {
    let state = runtime.state.lock();
    if let state::ActiveCard::Notice(card) = &state.card {
        focus::activate(&card.host_path, &card.host_url, &card.cwd);
    }
}

#[tauri::command]
fn collapse_notice(app: AppHandle, runtime: tauri::State<Arc<Runtime>>) -> OverlaySnapshot {
    runtime.state.lock().collapse_if_unpinned();
    let snap = runtime.state.lock().snapshot();
    resize_for_snapshot(&app, &snap);
    snap
}

#[tauri::command]
fn save_settings(runtime: tauri::State<Arc<Runtime>>, settings: Settings) -> Result<Settings, String> {
    settings.save().map_err(|e| e.to_string())?;
    focus::set_launch_at_login(settings.launch_at_login)?;
    runtime.state.lock().settings = settings.clone();
    runtime.state.lock().pinned = settings.pin_by_default;
    Ok(settings)
}

#[tauri::command]
fn install_hooks() -> Result<Vec<String>, String> {
    install::install_all()
}

#[tauri::command]
fn uninstall_hook(id: String) -> Result<(), String> {
    install::uninstall_one(&id)
}

#[tauri::command]
fn doctor_report() -> Vec<(String, bool, String)> {
    install::doctor()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::parse_line;
    use std::io::Write;
    use tempfile::tempdir;

    #[test]
    fn parse_turn_finished_line() {
        let line = r#"{"provider":"qoder","event":"turn_finished","session_id":"s1","payload":{"cwd":"/tmp"},"host":{"name":"Qoder"}}"#;
        let msg = parse_line(line).expect("parse");
        assert_eq!(msg.event, "turn_finished");
        assert_eq!(msg.session_id, "s1");
    }

    #[test]
    fn question_answer_writes_file() {
        let dir = tempdir().unwrap();
        std::env::set_var("BETTERFOCUS_DATA_DIR", dir.path());
        paths::ensure_data_dirs().unwrap();
        let mut state = AppState::new(Settings::default());
        let line = r#"{"provider":"claude_code","event":"question_requested","session_id":"sess","payload":{"request_id":"r1","questions":[{"id":"q1","header":"选","question":"哪一个","options":[{"label":"A"},{"label":"B"}]}]}}"#;
        state.handle_message(parse_line(line).unwrap());
        state.answer_question(1, None, vec![]);
        let path = answers::question_path("sess", "q1", "r1");
        let body: serde_json::Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
        assert_eq!(body["answer_index"], 1);
        assert_eq!(body["answer_label"], "B");
    }

    #[test]
    fn socket_accepts_newline_json() {
        let dir = tempdir().unwrap();
        std::env::set_var("BETTERFOCUS_DATA_DIR", dir.path());
        let received = Arc::new(Mutex::new(Vec::new()));
        let received_cb = received.clone();
        let mut server = SocketServer::new();
        match server.start(move |msg| received_cb.lock().push(msg.event)) {
            StartOutcome::Started => {}
            StartOutcome::AlreadyRunning => panic!("socket already running"),
            StartOutcome::Failed(err) => panic!("{err}"),
        }
        let mut stream = {
            #[cfg(unix)]
            {
                std::os::unix::net::UnixStream::connect(paths::socket_path()).unwrap()
            }
            #[cfg(windows)]
            {
                uds_windows::UnixStream::connect(paths::socket_path()).unwrap()
            }
        };
        writeln!(
            stream,
            r#"{{"provider":"cursor","event":"turn_finished","session_id":"t-{}"}}"#,
            1
        )
        .unwrap();
        std::thread::sleep(std::time::Duration::from_millis(200));
        server.stop();
        assert!(received.lock().iter().any(|e| e == "turn_finished"));
    }

    #[test]
    fn cursor_installer_only_adds_own_command() {
        let dir = tempdir().unwrap();
        std::env::set_var("HOME", dir.path());
        std::env::set_var("BETTERFOCUS_DATA_DIR", dir.path().join("data"));
        std::fs::create_dir_all(dir.path().join(".cursor")).unwrap();
        install::install_one("cursor").unwrap();
        let hooks: serde_json::Value = serde_json::from_slice(
            &std::fs::read(dir.path().join(".cursor").join("hooks.json")).unwrap(),
        )
        .unwrap();
        let stop = hooks["hooks"]["stop"].as_array().unwrap();
        assert!(stop.iter().any(|item| item["command"]
            .as_str()
            .unwrap_or("")
            .contains("betterfocus-notify.cmd")));
        install::uninstall_one("cursor").unwrap();
        let hooks: serde_json::Value = serde_json::from_slice(
            &std::fs::read(dir.path().join(".cursor").join("hooks.json")).unwrap(),
        )
        .unwrap();
        let leftover = hooks["hooks"]["stop"].as_array().cloned().unwrap_or_default();
        assert!(leftover.is_empty());
    }

    #[test]
    fn toml_block_roundtrip() {
        let block = tomlcfg::block(&["notify = 1".into()]);
        let applied = tomlcfg::applying(&block, "model = \"x\"\n");
        assert!(tomlcfg::has_block(&applied));
        let removed = tomlcfg::removing(&applied);
        assert!(!removed.contains("betterfocus"));
        assert!(removed.contains("model"));
    }
}
