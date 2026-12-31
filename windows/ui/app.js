const invoke = window.__TAURI__.core.invoke;
const listen = window.__TAURI__.event.listen;

const island = document.getElementById("island");
const pill = document.getElementById("pill");
const cardEl = document.getElementById("card");
let current = null;

function render(state) {
  current = state;
  island.classList.toggle("collapsed", !state.expanded);
  pill.querySelector(".pill-label").textContent = state.unread ? "有新通知" : "BetterFocus";
  if (!state.expanded || state.card.kind === "none") {
    cardEl.classList.add("hidden");
    cardEl.innerHTML = "";
    return;
  }
  cardEl.classList.remove("hidden");
  cardEl.innerHTML = cardHtml(state);
  bindCard(state);
}

function cardHtml(state) {
  const pin = `<button class="pin" data-act="pin">${state.pinned ? "已固定" : "固定"}</button>`;
  const card = state.card;
  if (card.kind === "question") {
    const opts = card.options.map((opt, i) => {
      if (card.multi_select) {
        return `<label class="option"><input type="checkbox" data-index="${i}" /> <b>${i + 1}. ${escapeHtml(opt.label)}</b><div>${escapeHtml(opt.description || "")}</div></label>`;
      }
      return `<button class="option" data-index="${i}"><b>${i + 1}. ${escapeHtml(opt.label)}</b><div>${escapeHtml(opt.description || "")}</div></button>`;
    }).join("");
    const submit = card.multi_select ? `<button data-act="multi">提交所选</button>` : "";
    return `${pin}<div class="meta">${escapeHtml(card.provider_label)} · ${card.index + 1}/${card.total}</div>
      <h2>${escapeHtml(card.header)}</h2><p>${escapeHtml(card.question)}</p>
      <div class="options">${opts}</div>
      <div class="actions">${submit}<button data-act="custom">其他…</button></div>`;
  }
  if (card.kind === "permission") {
    return `${pin}<div class="meta">${escapeHtml(card.provider_label)}</div>
      <h2>${escapeHtml(card.title)}</h2><p>${escapeHtml(card.detail)}</p>
      <div class="actions">
        <button class="allow" data-decision="once">允许</button>
        <button data-decision="always">${escapeHtml(card.always_label)}</button>
        <button class="reject" data-decision="reject">拒绝</button>
      </div>`;
  }
  if (card.kind === "notice") {
    return `${pin}<div class="meta">${escapeHtml(card.provider_label)}${card.project ? " · " + escapeHtml(card.project) : ""}</div>
      <h2>${escapeHtml(card.title)}</h2><p>${escapeHtml(card.body || "")}</p>`;
  }
  if (card.kind === "todo") {
    const segs = card.items.map((item) => {
      const cls = item.status === "completed" || item.status === "done" ? "done" : (item.status === "in_progress" ? "doing" : "");
      return `<span class="${cls}" title="${escapeHtml(item.text)}"></span>`;
    }).join("");
    return `${pin}<h2>${escapeHtml(card.title)}</h2><div class="todo">${segs}</div>
      <p>${card.done}/${card.total} 已完成</p>`;
  }
  if (card.kind === "history") {
    const rows = (card.entries || []).map((e) =>
      `<p><b>${escapeHtml(e.provider_label)}</b> ${escapeHtml(e.title)}</p>`
    ).join("") || "<p>还没有通知</p>";
    return `${pin}<h2>最近通知</h2>${rows}`;
  }
  return pin;
}

function bindCard(state) {
  cardEl.querySelector("[data-act=pin]")?.addEventListener("click", async (ev) => {
    ev.stopPropagation();
    render(await invoke("toggle_pin"));
  });
  cardEl.querySelectorAll(".option").forEach((btn) => {
    btn.addEventListener("click", async () => {
      render(await invoke("answer_question", { index: Number(btn.dataset.index), custom: null, selected: [] }));
    });
  });
  cardEl.querySelector("[data-act=multi]")?.addEventListener("click", async () => {
    const selected = [...cardEl.querySelectorAll("input[type=checkbox]:checked")].map((el) => Number(el.dataset.index));
    render(await invoke("answer_question", { index: -3, custom: null, selected }));
  });
  cardEl.querySelector("[data-act=custom]")?.addEventListener("click", async () => {
    const text = prompt("输入回答");
    if (text) render(await invoke("answer_question", { index: -2, custom: text, selected: [] }));
  });
  cardEl.querySelectorAll("[data-decision]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      render(await invoke("answer_permission", { decision: btn.dataset.decision }));
    });
  });
  if (state.card.kind === "notice") {
    cardEl.addEventListener("click", async () => { await invoke("open_notice"); }, { once: true });
  }
}

function escapeHtml(text) {
  return String(text || "").replace(/[&<>"']/g, (ch) => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
  }[ch]));
}

pill.addEventListener("click", async () => {
  render(await invoke("toggle_expand"));
});

window.addEventListener("keydown", async (ev) => {
  if (!current || current.card.kind !== "question") {
    if (ev.key === "Escape") render(await invoke("collapse_notice"));
    return;
  }
  if (ev.key >= "1" && ev.key <= "9") {
    const index = Number(ev.key) - 1;
    if (current.card.options[index]) {
      render(await invoke("answer_question", { index, custom: null, selected: [] }));
    }
  } else if (ev.key === "Escape") {
    render(await invoke("collapse_notice"));
  }
});

listen("overlay://state", (event) => render(event.payload));
invoke("snapshot").then(render);
