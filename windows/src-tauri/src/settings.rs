// SPDX-License-Identifier: GPL-3.0-or-later

use crate::paths;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::fs;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Settings {
    pub question_enabled: bool,
    pub permission_enabled: bool,
    pub turn_notify_enabled: bool,
    pub pin_by_default: bool,
    pub notify_banner_duration: f64,
    pub agent_wait_limit: i64,
    pub launch_at_login: bool,
    pub card_width: f64,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            question_enabled: true,
            permission_enabled: true,
            turn_notify_enabled: true,
            pin_by_default: false,
            notify_banner_duration: 6.0,
            agent_wait_limit: 120,
            launch_at_login: false,
            card_width: 440.0,
        }
    }
}

impl Settings {
    pub fn load() -> Self {
        let mut settings = Self::default();
        let Ok(data) = fs::read(paths::settings_path()) else {
            return settings;
        };
        let Ok(root) = serde_json::from_slice::<Value>(&data) else {
            return settings;
        };
        let values = root.get("values").cloned().unwrap_or(Value::Null);
        settings.question_enabled = bool_or(&values, "questionEnabled", settings.question_enabled);
        settings.permission_enabled = bool_or(&values, "permissionEnabled", settings.permission_enabled);
        settings.turn_notify_enabled = bool_or(&values, "turnNotifyEnabled", settings.turn_notify_enabled);
        settings.pin_by_default = bool_or(&values, "pinByDefault", settings.pin_by_default);
        settings.notify_banner_duration =
            num_or(&values, "notifyBannerDuration", settings.notify_banner_duration);
        settings.agent_wait_limit = int_or(&values, "agentWaitLimit", settings.agent_wait_limit);
        settings.launch_at_login = bool_or(&values, "launchAtLogin", settings.launch_at_login);
        settings.card_width = num_or(&values, "cardWidth", settings.card_width);
        settings
    }

    pub fn save(&self) -> std::io::Result<()> {
        paths::ensure_data_dirs()?;
        let mut values = match fs::read(paths::settings_path())
            .ok()
            .and_then(|d| serde_json::from_slice::<Value>(&d).ok())
            .and_then(|v| v.get("values").cloned())
        {
            Some(Value::Object(map)) => Value::Object(map),
            _ => json!({}),
        };
        values["questionEnabled"] = json!(self.question_enabled);
        values["permissionEnabled"] = json!(self.permission_enabled);
        values["turnNotifyEnabled"] = json!(self.turn_notify_enabled);
        values["pinByDefault"] = json!(self.pin_by_default);
        values["notifyBannerDuration"] = json!(self.notify_banner_duration);
        values["agentWaitLimit"] = json!(self.agent_wait_limit);
        values["launchAtLogin"] = json!(self.launch_at_login);
        values["cardWidth"] = json!(self.card_width);
        let stored = json!({ "version": 1, "values": values });
        fs::write(paths::settings_path(), serde_json::to_vec_pretty(&stored)?)?;
        Ok(())
    }
}

fn bool_or(values: &Value, key: &str, fallback: bool) -> bool {
    values.get(key).and_then(|v| v.as_bool()).unwrap_or(fallback)
}

fn num_or(values: &Value, key: &str, fallback: f64) -> f64 {
    values
        .get(key)
        .and_then(|v| v.as_f64().or_else(|| v.as_i64().map(|n| n as f64)))
        .unwrap_or(fallback)
}

fn int_or(values: &Value, key: &str, fallback: i64) -> i64 {
    values.get(key).and_then(|v| v.as_i64()).unwrap_or(fallback)
}
