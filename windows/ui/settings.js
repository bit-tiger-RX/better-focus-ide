const invoke = window.__TAURI__.core.invoke;

async function load() {
  const snap = await invoke("snapshot");
  const s = snap.settings;
  document.getElementById("questionEnabled").checked = s.question_enabled;
  document.getElementById("permissionEnabled").checked = s.permission_enabled;
  document.getElementById("turnNotifyEnabled").checked = s.turn_notify_enabled;
  document.getElementById("pinByDefault").checked = s.pin_by_default;
  document.getElementById("launchAtLogin").checked = s.launch_at_login;
  document.getElementById("agentWaitLimit").value = s.agent_wait_limit;
  document.getElementById("notifyBannerDuration").value = s.notify_banner_duration;
  const rows = await invoke("doctor_report");
  document.getElementById("doctor").innerHTML = rows.map(([name, ok, detail]) =>
    `<li>${ok ? "就绪" : "缺失"} · ${name} · ${detail}</li>`
  ).join("");
}

document.getElementById("save").onclick = async () => {
  const snap = await invoke("snapshot");
  const settings = {
    ...snap.settings,
    question_enabled: document.getElementById("questionEnabled").checked,
    permission_enabled: document.getElementById("permissionEnabled").checked,
    turn_notify_enabled: document.getElementById("turnNotifyEnabled").checked,
    pin_by_default: document.getElementById("pinByDefault").checked,
    launch_at_login: document.getElementById("launchAtLogin").checked,
    agent_wait_limit: Number(document.getElementById("agentWaitLimit").value || 120),
    notify_banner_duration: Number(document.getElementById("notifyBannerDuration").value || 6),
  };
  await invoke("save_settings", { settings });
  document.getElementById("status").textContent = "已保存";
};

document.getElementById("install").onclick = async () => {
  try {
    const done = await invoke("install_hooks");
    document.getElementById("status").textContent = done.length
      ? "已安装：" + done.join("、")
      : "没有检测到已安装的宿主目录";
    await load();
  } catch (err) {
    document.getElementById("status").textContent = String(err);
  }
};

load();
