// SPDX-License-Identifier: GPL-3.0-or-later
//! Windows 路径中枢。数据目录默认 `%LOCALAPPDATA%\BetterFocusIDE`。

use std::env;
use std::path::{Path, PathBuf};

pub const NAMESPACE: &str = "BetterFocusIDE";
pub const MARKER: &str = "betterfocus";
pub const SCRIPT_NAME: &str = "betterfocus-notify.cmd";
pub const HELPER_NAME: &str = "betterfocus-hook.py";
pub const TODO_MATCHER: &str = "TodoWrite|todo_write|todowrite|SetTodoList|TaskCreate|TaskUpdate";
pub const ATTENTION_MATCHER: &str = "permission_prompt|ask_user_question|elicitation_dialog|elicitation_url_dialog|document_review|browser_interaction|agent_needs_input|auth_storage_failure|quota_";

pub fn home_dir() -> PathBuf {
    dirs::home_dir().unwrap_or_else(|| PathBuf::from("."))
}

pub fn data_dir() -> PathBuf {
    if let Ok(override_dir) = env::var("BETTERFOCUS_DATA_DIR") {
        if !override_dir.is_empty() {
            return PathBuf::from(override_dir);
        }
    }
    #[cfg(windows)]
    {
        let base = env::var("LOCALAPPDATA").unwrap_or_else(|_| home_dir().to_string_lossy().into());
        return PathBuf::from(base).join(NAMESPACE);
    }
    #[cfg(not(windows))]
    {
        dirs::data_local_dir()
            .unwrap_or_else(home_dir)
            .join(NAMESPACE)
    }
}

pub fn socket_path() -> PathBuf {
    data_dir().join("agent-events.sock")
}

pub fn lock_path() -> PathBuf {
    data_dir().join("agent-events.sock.lock")
}

pub fn answer_dir() -> PathBuf {
    data_dir().join("answers")
}

pub fn settings_path() -> PathBuf {
    data_dir().join("settings.json")
}

pub fn log_path() -> PathBuf {
    data_dir().join("logs").join("betterfocus.log")
}

pub fn acp_bridge_script() -> PathBuf {
    data_dir().join("acp-bridge.py")
}

pub fn acp_bridge_sidecar() -> PathBuf {
    data_dir().join("acp-bridge.json")
}

pub fn jetbrains_acp_registry() -> PathBuf {
    #[cfg(windows)]
    {
        let appdata = env::var("APPDATA").unwrap_or_else(|_| {
            home_dir()
                .join("AppData")
                .join("Roaming")
                .to_string_lossy()
                .into()
        });
        return PathBuf::from(appdata)
            .join("JetBrains")
            .join("acp-agents")
            .join("installed.json");
    }
    #[cfg(not(windows))]
    {
        home_dir()
            .join("Library")
            .join("Application Support")
            .join("JetBrains")
            .join("acp-agents")
            .join("installed.json")
    }
}

pub fn host_dir(name: &str) -> PathBuf {
    home_dir().join(name)
}

pub fn hooks_dir(host: &str) -> PathBuf {
    host_dir(host).join("hooks")
}

pub fn script_path(host: &str) -> PathBuf {
    hooks_dir(host).join(SCRIPT_NAME)
}

pub fn helper_path(host: &str) -> PathBuf {
    hooks_dir(host).join(HELPER_NAME)
}

pub fn opencode_plugin_path() -> PathBuf {
    home_dir()
        .join(".config")
        .join("opencode")
        .join("plugins")
        .join("betterfocus-notify.js")
}

pub fn copilot_dir() -> PathBuf {
    if let Ok(home) = env::var("COPILOT_HOME") {
        if !home.is_empty() {
            return PathBuf::from(home);
        }
    }
    host_dir(".copilot")
}

pub fn ensure_data_dirs() -> std::io::Result<()> {
    std::fs::create_dir_all(data_dir())?;
    std::fs::create_dir_all(answer_dir())?;
    std::fs::create_dir_all(data_dir().join("logs"))?;
    Ok(())
}

pub fn path_string(path: &Path) -> String {
    path.to_string_lossy().replace('\\', "/")
}

pub fn python_escape(path: &Path) -> String {
    path_string(path).replace('\\', "\\\\")
}
