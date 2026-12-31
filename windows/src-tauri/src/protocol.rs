// SPDX-License-Identifier: GPL-3.0-or-later
//! 与 macOS 版相同的换行 JSON 线协议。

use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct AgentSocketMessage {
    pub provider: String,
    #[serde(default)]
    pub product: Option<String>,
    pub event: String,
    #[serde(default, rename = "session_id")]
    pub session_id: String,
    #[serde(default)]
    pub timestamp: Option<String>,
    #[serde(default)]
    pub payload: Option<Value>,
    #[serde(default)]
    pub host: Option<Value>,
    #[serde(default)]
    pub cwd: Option<String>,
}

impl AgentSocketMessage {
    pub fn resolved_provider(&self) -> String {
        self.product
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or(self.provider.as_str())
            .to_ascii_lowercase()
    }

    pub fn host_name(&self) -> String {
        self.host
            .as_ref()
            .and_then(|h| h.get("name"))
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string()
    }

    pub fn host_path(&self) -> String {
        self.host
            .as_ref()
            .and_then(|h| h.get("path"))
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string()
    }

    pub fn host_url(&self) -> String {
        self.host
            .as_ref()
            .and_then(|h| h.get("url"))
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string()
    }
}

pub fn parse_line(line: &str) -> Option<AgentSocketMessage> {
    let trimmed = line.trim();
    if trimmed.is_empty() {
        return None;
    }
    serde_json::from_str(trimmed).ok()
}

pub fn payload_str(payload: &Option<Value>, key: &str) -> String {
    payload
        .as_ref()
        .and_then(|p| p.get(key))
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string()
}

pub fn display_name(provider: &str) -> &'static str {
    match provider {
        "qoder" | "qoder_ide" => "Qoder",
        "qoder_cli" => "Qoder CLI",
        "qoder_cn" | "qoder_cn_ide" => "Qoder CN",
        "qoder_cn_cli" => "Qoder CN CLI",
        "opencode" => "OpenCode",
        "cursor" => "Cursor",
        "workbuddy" => "WorkBuddy",
        "claude_code" => "Claude Code",
        "codex" => "ChatGPT",
        "trae" => "Trae",
        "trae_cn" => "Trae CN",
        "kimi" => "Kimi",
        "copilot" => "Copilot",
        "jetbrains_plugin" | "jetbrains_cn_plugin" => "",
        _ => "Unknown",
    }
}
