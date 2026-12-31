// SPDX-License-Identifier: GPL-3.0-or-later

use std::path::Path;
use std::process::Command;

pub fn activate(host_path: &str, host_url: &str, cwd: &str) {
    if !host_url.is_empty() {
        let _ = open_url(host_url);
        return;
    }
    if !host_path.is_empty() && try_vscode_fork(host_path, cwd) {
        return;
    }
    if !host_path.is_empty() && Path::new(host_path).exists() {
        let _ = Command::new(host_path).spawn();
        return;
    }
    if !cwd.is_empty() {
        let _ = Command::new("explorer").arg(cwd).spawn();
    }
}

fn try_vscode_fork(host_path: &str, cwd: &str) -> bool {
    let lower = host_path.to_ascii_lowercase();
    let cli = if lower.contains("cursor") {
        "cursor"
    } else if lower.contains("qoder") {
        "qoder"
    } else {
        return false;
    };
    if cwd.is_empty() {
        return Command::new(cli).spawn().is_ok();
    }
    Command::new(cli).args(["-r", cwd]).spawn().is_ok()
}

fn open_url(url: &str) -> std::io::Result<()> {
    #[cfg(windows)]
    {
        Command::new("cmd").args(["/C", "start", "", url]).spawn()?;
        return Ok(());
    }
    #[cfg(not(windows))]
    {
        Command::new("xdg-open").arg(url).spawn()?;
        Ok(())
    }
}

pub fn set_launch_at_login(enabled: bool) -> Result<(), String> {
    #[cfg(windows)]
    {
        use winreg::enums::*;
        use winreg::RegKey;
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        let (key, _) = hkcu
            .create_subkey("Software\\Microsoft\\Windows\\CurrentVersion\\Run")
            .map_err(|e| e.to_string())?;
        if enabled {
            let exe = std::env::current_exe().map_err(|e| e.to_string())?;
            key.set_value("BetterFocusIDE", &exe.to_string_lossy().to_string())
                .map_err(|e| e.to_string())?;
        } else {
            let _ = key.delete_value("BetterFocusIDE");
        }
        return Ok(());
    }
    #[cfg(not(windows))]
    {
        let _ = enabled;
        Ok(())
    }
}
