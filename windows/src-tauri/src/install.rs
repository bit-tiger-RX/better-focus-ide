// SPDX-License-Identifier: GPL-3.0-or-later
//! 把 Windows 版 hook / 插件写入各宿主配置。只增删自己的条目。

use crate::logging;
use crate::paths;
use crate::settings::Settings;
use crate::tomlcfg;
use serde_json::{json, Map, Value};
use std::fs;
use std::path::{Path, PathBuf};

use once_cell::sync::OnceCell;
use std::sync::Mutex;

static HOOKS_DIR: OnceCell<Mutex<PathBuf>> = OnceCell::new();

pub fn set_hooks_dir(path: PathBuf) {
    let cell = HOOKS_DIR.get_or_init(|| Mutex::new(path.clone()));
    *cell.lock().unwrap_or_else(|e| e.into_inner()) = path;
}

fn hooks_dir() -> PathBuf {
    if let Some(cell) = HOOKS_DIR.get() {
        return cell.lock().unwrap_or_else(|e| e.into_inner()).clone();
    }
    if let Ok(override_dir) = std::env::var("BETTERFOCUS_HOOKS_DIR") {
        if !override_dir.is_empty() {
            return PathBuf::from(override_dir);
        }
    }
    let manifest = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../hooks");
    if manifest.is_dir() {
        return manifest;
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(parent) = exe.parent() {
            for candidate in [
                parent.join("hooks"),
                parent.join("resources").join("hooks"),
                parent.join("../resources/hooks"),
            ] {
                if candidate.is_dir() {
                    return candidate;
                }
            }
        }
    }
    manifest
}

#[derive(Clone, Copy)]
struct HostBake {
    provider: &'static str,
    style: &'static str,
    host_name: &'static str,
    host_path: &'static str,
}

pub fn install_all() -> Result<Vec<String>, String> {
    let mut done = Vec::new();
    for id in host_ids() {
        if host_present(id) {
            install_one(id)?;
            done.push(id.to_string());
        }
    }
    Ok(done)
}

pub fn install_one(id: &str) -> Result<(), String> {
    match id {
        "cursor" => install_cursor(),
        "claude_code" => install_group_host(
            "claude_code",
            &paths::host_dir(".claude").join("settings.json"),
            ".claude",
            false,
            claude_specs(),
            HostBake {
                provider: "claude_code",
                style: "claude",
                host_name: "",
                host_path: "",
            },
        ),
        "workbuddy" => install_workbuddy(),
        "trae" => install_group_host(
            "trae",
            &paths::host_dir(".trae").join("hooks.json"),
            ".trae",
            true,
            trae_specs(),
            HostBake {
                provider: "trae",
                style: "claude",
                host_name: "Trae",
                host_path: "",
            },
        ),
        "trae_cn" => install_group_host(
            "trae_cn",
            &paths::host_dir(".trae-cn").join("hooks.json"),
            ".trae-cn",
            true,
            trae_specs(),
            HostBake {
                provider: "trae_cn",
                style: "claude",
                host_name: "Trae CN",
                host_path: "",
            },
        ),
        "codex" => install_codex(),
        "copilot" => install_copilot(),
        "kimi" => install_kimi(),
        "qoder" => install_qoder(".qoder", false),
        "qoder_cn" => install_qoder(".qoder-cn", true),
        "opencode" => install_opencode(),
        "jetbrains_acp" => install_acp(),
        other => Err(format!("unknown host {other}")),
    }
}

pub fn uninstall_one(id: &str) -> Result<(), String> {
    match id {
        "cursor" => uninstall_cursor(),
        "claude_code" => uninstall_group(&paths::host_dir(".claude").join("settings.json"), ".claude"),
        "workbuddy" => uninstall_group(&paths::host_dir(".workbuddy").join("settings.json"), ".workbuddy"),
        "trae" => uninstall_group(&paths::host_dir(".trae").join("hooks.json"), ".trae"),
        "trae_cn" => uninstall_group(&paths::host_dir(".trae-cn").join("hooks.json"), ".trae-cn"),
        "codex" => uninstall_codex(),
        "copilot" => uninstall_copilot(),
        "kimi" => uninstall_kimi(),
        "qoder" => uninstall_qoder(".qoder"),
        "qoder_cn" => uninstall_qoder(".qoder-cn"),
        "opencode" => {
            let _ = fs::remove_file(paths::opencode_plugin_path());
            Ok(())
        }
        "jetbrains_acp" => uninstall_acp(),
        other => Err(format!("unknown host {other}")),
    }
}

pub fn host_ids() -> &'static [&'static str] {
    &[
        "cursor",
        "claude_code",
        "codex",
        "opencode",
        "copilot",
        "qoder",
        "qoder_cn",
        "workbuddy",
        "trae",
        "trae_cn",
        "kimi",
        "jetbrains_acp",
    ]
}

pub fn doctor() -> Vec<(String, bool, String)> {
    let mut rows = Vec::new();
    rows.push((
        "数据目录".into(),
        paths::data_dir().is_dir(),
        paths::data_dir().display().to_string(),
    ));
    rows.push((
        "套接字".into(),
        paths::socket_path().exists(),
        paths::socket_path().display().to_string(),
    ));
    rows.push((
        "应答目录".into(),
        paths::answer_dir().is_dir(),
        paths::answer_dir().display().to_string(),
    ));
    for id in host_ids() {
        rows.push((
            format!("宿主 {id}"),
            host_present(id),
            if is_installed(id) {
                "已安装 hook".into()
            } else {
                "未安装 hook".into()
            },
        ));
    }
    rows
}

fn host_present(id: &str) -> bool {
    match id {
        "cursor" => paths::host_dir(".cursor").is_dir(),
        "claude_code" => paths::host_dir(".claude").is_dir(),
        "codex" => paths::host_dir(".codex").is_dir(),
        "opencode" => {
            paths::home_dir().join(".config").join("opencode").is_dir()
                || paths::host_dir(".opencode").is_dir()
        }
        "copilot" => paths::copilot_dir().is_dir(),
        "qoder" => paths::host_dir(".qoder").is_dir(),
        "qoder_cn" => paths::host_dir(".qoder-cn").is_dir(),
        "workbuddy" => paths::host_dir(".workbuddy").is_dir(),
        "trae" => paths::host_dir(".trae").is_dir(),
        "trae_cn" => paths::host_dir(".trae-cn").is_dir(),
        "kimi" => paths::host_dir(".kimi-code").is_dir() || paths::host_dir(".kimi").is_dir(),
        "jetbrains_acp" => paths::jetbrains_acp_registry().is_file(),
        _ => false,
    }
}

fn is_installed(id: &str) -> bool {
    match id {
        "opencode" => paths::opencode_plugin_path().is_file(),
        "jetbrains_acp" => paths::acp_bridge_script().is_file(),
        "copilot" => paths::copilot_dir().join("hooks").join(paths::SCRIPT_NAME).is_file(),
        "kimi" => kimi_dir().join("hooks").join(paths::SCRIPT_NAME).is_file(),
        "qoder" => paths::script_path(".qoder").is_file(),
        "qoder_cn" => paths::script_path(".qoder-cn").is_file(),
        "claude_code" => paths::script_path(".claude").is_file(),
        "workbuddy" => paths::script_path(".workbuddy").is_file(),
        "trae" => paths::script_path(".trae").is_file(),
        "trae_cn" => paths::script_path(".trae-cn").is_file(),
        "codex" => paths::script_path(".codex").is_file(),
        "cursor" => paths::script_path(".cursor").is_file(),
        _ => false,
    }
}

fn install_cursor() -> Result<(), String> {
    write_hook_files(
        ".cursor",
        HostBake {
            provider: "cursor",
            style: "cursor",
            host_name: "Cursor",
            host_path: "",
        },
        false,
    )?;
    let config = paths::host_dir(".cursor").join("hooks.json");
    let mut root = load_json(&config);
    root["version"] = json!(1);
    let mut hooks = root.get("hooks").cloned().unwrap_or(json!({}));
    hooks = remove_our_cursor_hooks(hooks);
    let command = path_json(&paths::script_path(".cursor"));
    for event in ["beforeSubmitPrompt", "stop", "sessionEnd", "subagentStop", "preCompact"] {
        let mut list = hooks.get(event).and_then(|v| v.as_array()).cloned().unwrap_or_default();
        list.push(json!({"command": command, "timeout": 5}));
        hooks[event] = Value::Array(list);
    }
    root["hooks"] = hooks;
    write_json(&config, &root)
}

fn uninstall_cursor() -> Result<(), String> {
    let _ = fs::remove_file(paths::script_path(".cursor"));
    let _ = fs::remove_file(paths::helper_path(".cursor"));
    let config = paths::host_dir(".cursor").join("hooks.json");
    if !config.exists() {
        return Ok(());
    }
    let mut root = load_json(&config);
    if let Some(hooks) = root.get("hooks").cloned() {
        root["hooks"] = remove_our_cursor_hooks(hooks);
    }
    write_json(&config, &root)
}

fn install_workbuddy() -> Result<(), String> {
    write_hook_files(
        ".workbuddy",
        HostBake {
            provider: "workbuddy",
            style: "claude",
            host_name: "WorkBuddy",
            host_path: "",
        },
        false,
    )?;
    merge_group_hooks(
        &paths::host_dir(".workbuddy").join("settings.json"),
        &paths::script_path(".workbuddy"),
        workbuddy_specs(),
        false,
        false,
    )
}

fn install_group_host(
    _id: &str,
    config: &Path,
    host: &str,
    version_one: bool,
    specs: Vec<GroupSpec>,
    bake: HostBake,
) -> Result<(), String> {
    write_hook_files(host, bake, false)?;
    merge_group_hooks(config, &paths::script_path(host), specs, version_one, true)
}

fn uninstall_group(config: &Path, host: &str) -> Result<(), String> {
    let _ = fs::remove_file(paths::script_path(host));
    let _ = fs::remove_file(paths::helper_path(host));
    if !config.exists() {
        return Ok(());
    }
    let mut root = load_json(config);
    if let Some(hooks) = root.get("hooks").cloned() {
        root["hooks"] = strip_our_groups(hooks);
    }
    write_json(config, &root)
}

fn install_qoder(host: &str, cn: bool) -> Result<(), String> {
    write_hook_files(
        host,
        HostBake {
            provider: if cn { "qoder_cn" } else { "qoder" },
            style: "qoder",
            host_name: "",
            host_path: "",
        },
        true,
    )?;
    if cn {
        // 启动器额外带上国内版标记，识别结果才会落到 qoder_cn*。
        let script = paths::script_path(host);
        let mut text = fs::read_to_string(&script).map_err(|e| e.to_string())?;
        if !text.contains("BETTERFOCUS_VARIANT") {
            text = text.replace(
                "setlocal\r\n",
                "setlocal\r\nset \"BETTERFOCUS_VARIANT=cn\"\r\n",
            );
            fs::write(&script, text).map_err(|e| e.to_string())?;
        }
    }
    let config = paths::host_dir(host).join("settings.json");
    let mut root = load_json(&config);
    let mut hooks = root.get("hooks").cloned().unwrap_or(json!({}));
    hooks = strip_our_groups(hooks);
    let command = path_json(&paths::script_path(host));
    let wait = hook_timeout();
    let specs = [
        ("PreToolUse", "*", wait),
        ("PermissionRequest", "*", wait),
        ("PostToolUse", "*", 5),
        ("SessionEnd", "*", 5),
        ("Stop", "*", 5),
        ("SubagentStop", "*", 5),
        ("PreCompact", "*", 5),
        ("Notification", paths::ATTENTION_MATCHER, 5),
    ];
    for (event, matcher, timeout) in specs {
        let mut groups = hooks.get(event).and_then(|v| v.as_array()).cloned().unwrap_or_default();
        groups.push(json!({
            "_betterfocus_marker": paths::MARKER,
            "matcher": matcher,
            "hooks": [{"type": "command", "command": command, "timeout": timeout}]
        }));
        hooks[event] = Value::Array(groups);
    }
    root["hooks"] = hooks;
    write_json(&config, &root)
}

fn uninstall_qoder(host: &str) -> Result<(), String> {
    uninstall_group(&paths::host_dir(host).join("settings.json"), host)
}

fn install_codex() -> Result<(), String> {
    install_group_host(
        "codex",
        &paths::host_dir(".codex").join("hooks.json"),
        ".codex",
        false,
        vec![
            GroupSpec::new("PermissionRequest", "", 5),
            GroupSpec::new("UserPromptSubmit", "", 5),
            GroupSpec::new("Stop", "", 5),
            GroupSpec::new("SessionEnd", "", 3),
            GroupSpec::new("SubagentStop", "", 5),
            GroupSpec::new("PostCompact", "", 5),
        ],
        HostBake {
            provider: "codex",
            style: "codex",
            host_name: "",
            host_path: "",
        },
    )?;
    let config = paths::host_dir(".codex").join("config.toml");
    let current = fs::read_to_string(&config).unwrap_or_default();
    if tomlcfg::has_key_outside_block("notify", &current) {
        return Ok(());
    }
    let script = paths::path_string(&paths::script_path(".codex"));
    let block = tomlcfg::block(&[format!("notify = [\"cmd.exe\", \"/c\", \"{script}\"]")]);
    if let Some(parent) = config.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    fs::write(&config, tomlcfg::applying(&block, &current)).map_err(|e| e.to_string())
}

fn uninstall_codex() -> Result<(), String> {
    uninstall_group(&paths::host_dir(".codex").join("hooks.json"), ".codex")?;
    let config = paths::host_dir(".codex").join("config.toml");
    if let Ok(current) = fs::read_to_string(&config) {
        if tomlcfg::has_block(&current) {
            fs::write(&config, tomlcfg::removing(&current)).map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}

fn install_copilot() -> Result<(), String> {
    let dir = paths::copilot_dir().join("hooks");
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    write_hook_files_at(
        &dir,
        HostBake {
            provider: "copilot",
            style: "copilot",
            host_name: "",
            host_path: "",
        },
        false,
    )?;
    let command = path_json(&dir.join(paths::SCRIPT_NAME));
    let wait = hook_timeout();
    let todos = format!("{}|update_todo|sql", paths::TODO_MATCHER);
    let doc = json!({
        "version": 1,
        "hooks": {
            "PreToolUse": [{"type":"command","command": command, "timeoutSec": wait, "matcher": "AskUserQuestion"}],
            "PermissionRequest": [{"type":"command","command": command, "timeoutSec": 5}],
            "Notification": [{"type":"command","command": command, "timeoutSec": 5, "matcher": paths::ATTENTION_MATCHER}],
            "PostToolUse": [{"type":"command","command": command, "timeoutSec": 5, "matcher": todos}],
            "UserPromptSubmit": [{"type":"command","command": command, "timeoutSec": 5}],
            "Stop": [{"type":"command","command": command, "timeoutSec": 5}],
            "SessionEnd": [{"type":"command","command": command, "timeoutSec": 5}],
            "ErrorOccurred": [{"type":"command","command": command, "timeoutSec": 5}],
            "SubagentStop": [{"type":"command","command": command, "timeoutSec": 5}],
            "PreCompact": [{"type":"command","command": command, "timeoutSec": 5}],
        }
    });
    write_json(&dir.join("betterfocus.json"), &doc)
}

fn uninstall_copilot() -> Result<(), String> {
    let dir = paths::copilot_dir().join("hooks");
    let _ = fs::remove_file(dir.join(paths::SCRIPT_NAME));
    let _ = fs::remove_file(dir.join(paths::HELPER_NAME));
    let _ = fs::remove_file(dir.join("betterfocus.json"));
    Ok(())
}

fn kimi_dir() -> PathBuf {
    if paths::host_dir(".kimi-code").is_dir() {
        paths::host_dir(".kimi-code")
    } else if paths::host_dir(".kimi").is_dir() {
        paths::host_dir(".kimi")
    } else {
        paths::host_dir(".kimi-code")
    }
}

fn install_kimi() -> Result<(), String> {
    let dir = kimi_dir();
    let hooks = dir.join("hooks");
    fs::create_dir_all(&hooks).map_err(|e| e.to_string())?;
    write_hook_files_at(
        &hooks,
        HostBake {
            provider: "kimi",
            style: "claude",
            host_name: "",
            host_path: "",
        },
        false,
    )?;
    let command = paths::path_string(&hooks.join(paths::SCRIPT_NAME));
    let wait = hook_timeout().min(600);
    let mut lines = Vec::new();
    let specs = [
        ("PreToolUse", "AskUserQuestion", wait),
        ("PermissionRequest", "", 5),
        ("PostToolUse", paths::TODO_MATCHER, 5),
        ("Stop", "", 5),
        ("SessionEnd", "", 5),
    ];
    for (i, (event, matcher, timeout)) in specs.iter().enumerate() {
        if i > 0 {
            lines.push(String::new());
        }
        lines.push("[[hooks]]".into());
        lines.push(format!("event = \"{event}\""));
        if !matcher.is_empty() {
            lines.push(format!("matcher = \"{matcher}\""));
        }
        lines.push(format!("command = \"{command}\""));
        lines.push(format!("timeout = {timeout}"));
    }
    let config = dir.join("config.toml");
    let current = fs::read_to_string(&config).unwrap_or_default();
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    fs::write(config, tomlcfg::applying(&tomlcfg::block(&lines), &current)).map_err(|e| e.to_string())
}

fn uninstall_kimi() -> Result<(), String> {
    let dir = kimi_dir();
    let _ = fs::remove_file(dir.join("hooks").join(paths::SCRIPT_NAME));
    let _ = fs::remove_file(dir.join("hooks").join(paths::HELPER_NAME));
    let config = dir.join("config.toml");
    if let Ok(current) = fs::read_to_string(&config) {
        fs::write(config, tomlcfg::removing(&current)).map_err(|e| e.to_string())?;
    }
    Ok(())
}

fn install_opencode() -> Result<(), String> {
    let dest = paths::opencode_plugin_path();
    if let Some(parent) = dest.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    let mut body = read_hook("opencode-plugin.js")?;
    body = inject_common(&body);
    fs::write(dest, body).map_err(|e| e.to_string())
}

fn install_acp() -> Result<(), String> {
    paths::ensure_data_dirs().map_err(|e| e.to_string())?;
    let source = read_hook("acp-bridge.py")?;
    fs::write(paths::acp_bridge_script(), source).map_err(|e| e.to_string())?;
    let registry_path = paths::jetbrains_acp_registry();
    if !registry_path.is_file() {
        return Err("还没有 ACP 代理登记。先在 IDE 里打开一次 AI 会话，再安装".into());
    }
    let mut registry = load_json(&registry_path);
    let mut sidecar = load_json(&paths::acp_bridge_sidecar());
    let wrapped = wrap_acp(&mut registry, &mut sidecar);
    if wrapped == 0 {
        return Err("登记里没有本机平台的 ACP 代理".into());
    }
    write_json(&paths::acp_bridge_sidecar(), &sidecar)?;
    write_json(&registry_path, &registry)
}

fn uninstall_acp() -> Result<(), String> {
    let registry_path = paths::jetbrains_acp_registry();
    let mut registry = load_json(&registry_path);
    let sidecar = load_json(&paths::acp_bridge_sidecar());
    restore_acp(&mut registry, &sidecar);
    if registry_path.exists() {
        write_json(&registry_path, &registry)?;
    }
    let _ = fs::remove_file(paths::acp_bridge_script());
    let _ = fs::remove_file(paths::acp_bridge_sidecar());
    Ok(())
}

fn wrap_acp(registry: &mut Value, sidecar: &mut Value) -> usize {
    let platform = acp_platform();
    let Some(agents) = registry.get_mut("agents").and_then(|v| v.as_object_mut()) else {
        return 0;
    };
    let mut saved = sidecar
        .get("agents")
        .and_then(|v| v.as_object())
        .cloned()
        .unwrap_or_default();
    let script = path_json(&paths::acp_bridge_script());
    let mut count = 0;
    for (id, entry) in agents.iter_mut() {
        let Some(slot) = binary_slot(entry, &platform) else {
            continue;
        };
        let cmd = slot.get("cmd").and_then(|v| v.as_str()).unwrap_or("").to_string();
        if cmd.is_empty() {
            continue;
        }
        if !cmd.contains("acp-bridge.py") {
            saved.insert(
                id.clone(),
                json!({
                    "cmd": cmd,
                    "args": slot.get("args").cloned().unwrap_or(json!([])),
                }),
            );
        }
        slot["cmd"] = json!(script);
        slot["args"] = json!([id]);
        count += 1;
    }
    sidecar["agents"] = Value::Object(saved);
    count
}

fn restore_acp(registry: &mut Value, sidecar: &Value) {
    let platform = acp_platform();
    let Some(agents) = registry.get_mut("agents").and_then(|v| v.as_object_mut()) else {
        return;
    };
    let saved = sidecar.get("agents").and_then(|v| v.as_object());
    for (id, entry) in agents.iter_mut() {
        let Some(record) = saved.and_then(|m| m.get(id)) else {
            continue;
        };
        if let Some(slot) = binary_slot(entry, &platform) {
            if let Some(cmd) = record.get("cmd") {
                slot["cmd"] = cmd.clone();
            }
            if let Some(args) = record.get("args") {
                slot["args"] = args.clone();
            }
        }
    }
}

fn binary_slot<'a>(entry: &'a mut Value, platform: &str) -> Option<&'a mut Value> {
    if entry.get("binary").and_then(|b| b.get(platform)).is_some() {
        return entry.get_mut("binary")?.get_mut(platform);
    }
    if entry.get(platform).is_some() {
        return entry.get_mut(platform);
    }
    None
}

fn acp_platform() -> String {
    "windows-amd64".into()
}

fn write_hook_files(host: &str, bake: HostBake, qoder: bool) -> Result<(), String> {
    let dir = paths::hooks_dir(host);
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    write_hook_files_at(&dir, bake, qoder)
}

fn write_hook_files_at(dir: &Path, bake: HostBake, qoder: bool) -> Result<(), String> {
    let launcher = read_hook("betterfocus-notify.cmd")?;
    fs::write(dir.join(paths::SCRIPT_NAME), launcher).map_err(|e| e.to_string())?;
    let template = if qoder { "qoder-hook.py" } else { "host-hook.py" };
    let mut body = read_hook(template)?;
    body = inject_common(&body);
    body = body.replace("__PROVIDER__", bake.provider);
    body = body.replace("__EVENT_STYLE__", bake.style);
    body = body.replace("__HOST_BUNDLE__", "");
    body = body.replace("__HOST_NAME__", bake.host_name);
    body = body.replace("__HOST_PATH__", bake.host_path);
    fs::write(dir.join(paths::HELPER_NAME), body).map_err(|e| e.to_string())?;
    logging::info("install", &format!("wrote hooks to {}", dir.display()));
    Ok(())
}

fn inject_common(body: &str) -> String {
    let settings = Settings::load();
    body.replace("__SOCKET_PATH__", &paths::python_escape(&paths::socket_path()))
        .replace("__ANSWER_DIR__", &paths::python_escape(&paths::answer_dir()))
        .replace("__SETTINGS_PATH__", &paths::python_escape(&paths::settings_path()))
        .replace("__QUESTION_TIMEOUT__", &settings.agent_wait_limit.to_string())
        .replace("__PERMISSION_TIMEOUT__", &settings.agent_wait_limit.to_string())
        .replace(
            "__ANSWER_TIMEOUT_MS__",
            &(settings.agent_wait_limit * 1000).to_string(),
        )
}

fn read_hook(name: &str) -> Result<String, String> {
    let path = hooks_dir().join(name);
    fs::read_to_string(&path).map_err(|e| format!("read {}: {e}", path.display()))
}

#[derive(Clone)]
struct GroupSpec {
    event: &'static str,
    matcher: &'static str,
    timeout: i64,
    omit_matcher: bool,
}

impl GroupSpec {
    fn new(event: &'static str, matcher: &'static str, timeout: i64) -> Self {
        Self {
            event,
            matcher,
            timeout,
            omit_matcher: matcher.is_empty(),
        }
    }
}

fn claude_specs() -> Vec<GroupSpec> {
    let wait = hook_timeout();
    vec![
        GroupSpec::new("PreToolUse", "AskUserQuestion", wait),
        GroupSpec::new("PermissionRequest", "", 5),
        GroupSpec::new("Notification", paths::ATTENTION_MATCHER, 5),
        GroupSpec::new("PostToolUse", paths::TODO_MATCHER, 5),
        GroupSpec::new("Stop", "", 5),
        GroupSpec::new("SessionEnd", "", 5),
        GroupSpec::new("StopFailure", "", 5),
        GroupSpec::new("PermissionDenied", "", 5),
        GroupSpec::new("SubagentStop", "", 5),
        GroupSpec::new("PostCompact", "", 5),
        GroupSpec::new("Elicitation", "", 5),
    ]
}

fn workbuddy_specs() -> Vec<GroupSpec> {
    let wait = hook_timeout();
    vec![
        GroupSpec::new("PreToolUse", "AskUserQuestion", wait),
        GroupSpec::new("Notification", paths::ATTENTION_MATCHER, 5),
        GroupSpec::new("PermissionRequest", "", 5),
        GroupSpec::new("PostToolUse", paths::TODO_MATCHER, 5),
        GroupSpec::new("UserPromptSubmit", "", 5),
        GroupSpec::new("Stop", "", 5),
        GroupSpec::new("SessionEnd", "", 5),
        GroupSpec::new("StopFailure", "", 5),
        GroupSpec::new("PermissionDenied", "", 5),
        GroupSpec::new("SubagentStop", "", 5),
        GroupSpec::new("PostCompact", "", 5),
        GroupSpec::new("Elicitation", "", 5),
    ]
}

fn trae_specs() -> Vec<GroupSpec> {
    let wait = hook_timeout();
    vec![
        GroupSpec::new("PreToolUse", "AskUserQuestion", wait),
        GroupSpec::new(
            "Notification",
            "permission_prompt|ask_user_question|document_review|browser_interaction|idle_prompt",
            5,
        ),
        GroupSpec::new("UserPromptSubmit", "", 5),
        GroupSpec::new("Stop", "", 5),
    ]
}

fn hook_timeout() -> i64 {
    Settings::load().agent_wait_limit + 60
}

fn merge_group_hooks(
    config: &Path,
    script: &Path,
    specs: Vec<GroupSpec>,
    version_one: bool,
    typed: bool,
) -> Result<(), String> {
    let mut root = load_json(config);
    if version_one {
        root["version"] = json!(1);
    }
    let mut hooks = strip_our_groups(root.get("hooks").cloned().unwrap_or(json!({})));
    let command = path_json(script);
    for spec in specs {
        let mut groups = hooks
            .get(spec.event)
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let mut group = Map::new();
        if !spec.omit_matcher {
            group.insert("matcher".into(), json!(spec.matcher));
        }
        let hook = if typed {
            json!({"type": "command", "command": command, "timeout": spec.timeout})
        } else {
            json!({"type": "command", "command": command, "timeout": spec.timeout})
        };
        group.insert("hooks".into(), json!([hook]));
        groups.push(Value::Object(group));
        hooks[spec.event] = Value::Array(groups);
    }
    root["hooks"] = hooks;
    write_json(config, &root)
}

fn strip_our_groups(hooks: Value) -> Value {
    let Some(map) = hooks.as_object() else {
        return json!({});
    };
    let mut out = Map::new();
    for (event, value) in map {
        let Some(groups) = value.as_array() else {
            out.insert(event.clone(), value.clone());
            continue;
        };
        let kept: Vec<Value> = groups.iter().filter(|g| !is_our_group(g)).cloned().collect();
        if !kept.is_empty() {
            out.insert(event.clone(), Value::Array(kept));
        }
    }
    Value::Object(out)
}

fn remove_our_cursor_hooks(hooks: Value) -> Value {
    let Some(map) = hooks.as_object() else {
        return json!({});
    };
    let mut out = Map::new();
    for (event, value) in map {
        let Some(list) = value.as_array() else {
            continue;
        };
        let kept: Vec<Value> = list
            .iter()
            .filter(|item| !is_our_command(item.get("command").and_then(|v| v.as_str()).unwrap_or("")))
            .cloned()
            .collect();
        if !kept.is_empty() {
            out.insert(event.clone(), Value::Array(kept));
        }
    }
    Value::Object(out)
}

fn is_our_group(group: &Value) -> bool {
    if group.get("_betterfocus_marker").and_then(|v| v.as_str()) == Some(paths::MARKER) {
        return true;
    }
    group
        .get("hooks")
        .and_then(|v| v.as_array())
        .map(|hooks| {
            hooks.iter().any(|h| {
                is_our_command(h.get("command").and_then(|v| v.as_str()).unwrap_or(""))
            })
        })
        .unwrap_or(false)
        || is_our_command(group.get("command").and_then(|v| v.as_str()).unwrap_or(""))
}

fn is_our_command(command: &str) -> bool {
    command.contains(paths::SCRIPT_NAME) || command.contains("betterfocus-notify.sh")
}

fn load_json(path: &Path) -> Value {
    fs::read(path)
        .ok()
        .and_then(|d| serde_json::from_slice(&d).ok())
        .unwrap_or(json!({}))
}

fn write_json(path: &Path, value: &Value) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    fs::write(path, serde_json::to_vec_pretty(value).unwrap_or_default()).map_err(|e| e.to_string())
}

fn path_json(path: &Path) -> String {
    path.to_string_lossy().into_owned()
}
