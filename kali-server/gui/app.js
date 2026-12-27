"use strict";

/*
 * PrivateAgent — console web do PC.
 *
 * Fala com o mesmo servidor que serve esta pagina:
 *   - GET  /api/snapshot  -> estado atual do telemovel
 *   - GET  /api/stream    -> eventos em tempo real (SSE)
 *   - POST /api/send      -> envia chat/acao para o telemovel
 *   - POST /api/run       -> corre um comando aqui no PC
 *
 * O token vem de ?token= na URL ou do guardado em localStorage.
 */

const TOKEN_KEY = "pa_token";

const state = {
  token: null,
  messages: [],
  notes: [],
  eventSource: null,
  reconnectTimer: null,
  lastRender: "",
};

// ── Token ────────────────────────────────────────────────────────────

function tokenFromUrl() {
  const p = new URLSearchParams(location.search);
  return p.get("token");
}

function loadToken() {
  const url = tokenFromUrl();
  if (url) {
    localStorage.setItem(TOKEN_KEY, url);
    return url;
  }
  return localStorage.getItem(TOKEN_KEY);
}

function authHeaders() {
  return { "X-Auth-Token": state.token, "Content-Type": "application/json" };
}

function showGate(errorText) {
  document.getElementById("gate").classList.remove("hidden");
  document.getElementById("app").classList.add("hidden");
  document.getElementById("gateError").textContent = errorText || "";
}

function showApp() {
  document.getElementById("gate").classList.add("hidden");
  document.getElementById("app").classList.remove("hidden");
}

// ── API ──────────────────────────────────────────────────────────────

async function api(path, options = {}) {
  const res = await fetch(path, {
    ...options,
    headers: { ...authHeaders(), ...(options.headers || {}) },
  });
  if (res.status === 401) {
    localStorage.removeItem(TOKEN_KEY);
    state.token = null;
    showGate("Token inválido.");
    throw new Error("unauthorized");
  }
  const text = await res.text();
  let data = null;
  try {
    data = text ? JSON.parse(text) : null;
  } catch {
    data = text;
  }
  if (!res.ok) throw new Error((data && data.error) || `HTTP ${res.status}`);
  return data;
}

// ── Render ───────────────────────────────────────────────────────────

function fmtTime(iso) {
  if (!iso) return "";
  const d = new Date(iso);
  if (isNaN(d)) return iso;
  return d.toLocaleTimeString("pt-PT", { hour: "2-digit", minute: "2-digit" });
}

function escapeHtml(s) {
  return String(s)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;");
}

function msgClass(m) {
  if (m.role === "user") return "user";
  if (m.role === "assistant" && m.author === "autopiloto") return "auto";
  return "ai";
}

function renderMessages() {
  const box = document.getElementById("messages");
  const html = state.messages
    .map((m) => {
      const cls = msgClass(m);
      const seal = cls === "auto" ? '<span class="seal">IA · AUTOPILOTO</span>' : "";
      const content = m.pending
        ? `<em>${escapeHtml(m.content || "…")}</em>`
        : escapeHtml(m.content);
      return `<div class="msg ${cls}${m.pending ? " pending" : ""}">${seal}${content}
        <span class="time">${fmtTime(m.timestamp)}</span></div>`;
    })
    .join("");
  const signature = html + "|" + state.messages.length;
  if (signature === state.lastRender) return;
  state.lastRender = signature;
  box.innerHTML = html || '<div class="empty">Sem mensagens.</div>';
  box.scrollTop = box.scrollHeight;
  document.getElementById("msgCount").textContent =
    state.messages.length ? `${state.messages.length} mensagens` : "";
}

function renderStatus(status, phoneOnline, phoneSeenAt) {
  document.getElementById("stPhone").textContent = phoneOnline ? "online" : "offline";
  document.getElementById("stSeen").textContent = phoneSeenAt || "—";
  const sys = status.system || status || {};
  document.getElementById("stBattery").textContent =
    sys.batteryPercent != null ? `${sys.batteryPercent}%` : "—";
  document.getElementById("stCpu").textContent =
    sys.cpuPercent != null ? `${sys.cpuPercent.toFixed ? sys.cpuPercent.toFixed(1) : sys.cpuPercent}%` : "—";
  document.getElementById("stRam").textContent =
    sys.ramPercent != null ? `${sys.ramPercent}%` : "—";
  const ap = status.autopilot;
  document.getElementById("stAutopilot").textContent = ap
    ? ap.enabled
      ? `ON · ${ap.sentThisHour}/${ap.maxPerHour}h`
      : "OFF"
    : "—";
  document.getElementById("stTask").textContent =
    status.task && status.task.running ? status.task.label || "em curso" : "nenhuma";
}

function renderNotes(notes) {
  const box = document.getElementById("notes");
  if (!notes || !notes.length) {
    box.innerHTML = '<li class="muted">—</li>';
    return;
  }
  box.innerHTML = notes
    .map((n) => {
      const sev = (n.severity || "nota").toLowerCase();
      return `<li><span class="sev ${escapeHtml(sev)}">${escapeHtml(sev.toUpperCase())}</span>${escapeHtml(n.text || "")}</li>`;
    })
    .join("");
}

function renderFromSnapshot(snap) {
  state.messages = (snap.messages || []).map((m) => ({ ...m }));
  state.notes = snap.selfNotes || [];
  const dot = document.getElementById("phoneDot");
  const label = document.getElementById("phoneLabel");
  dot.classList.toggle("online", !!snap.phoneOnline);
  label.textContent = snap.phoneOnline
    ? "telemóvel online"
    : "telemóvel offline";
  renderMessages();
  renderStatus(snap.status || {}, snap.phoneOnline, snap.phoneSeenAt);
  renderNotes(state.notes);
}

// ── SSE ──────────────────────────────────────────────────────────────

function connectStream() {
  if (state.eventSource) state.eventSource.close();
  const url = `/api/stream?token=${encodeURIComponent(state.token)}`;
  const es = new EventSource(url);
  state.eventSource = es;

  es.addEventListener("hello", () => {
    document.getElementById("phoneDot").classList.add("online");
  });
  es.addEventListener("phone", () => refreshSnapshot());
  es.addEventListener("outbox", () => {});
  es.addEventListener("outbox-ack", () => {});
  es.onerror = () => {
    es.close();
    scheduleReconnect();
  };

  // Reforco: caso os eventos SSE se percam, sincroniza de vez em quando.
  if (!state._pollTimer) {
    state._pollTimer = setInterval(refreshSnapshot, 15000);
  }
}

function scheduleReconnect() {
  if (state.reconnectTimer) return;
  state.reconnectTimer = setTimeout(() => {
    state.reconnectTimer = null;
    if (state.token) connectStream();
  }, 4000);
}

async function refreshSnapshot() {
  try {
    const snap = await api("/api/snapshot");
    renderFromSnapshot(snap);
  } catch (e) {
    if (e.message !== "unauthorized") {
      document.getElementById("phoneLabel").textContent = "sem ligação ao servidor";
    }
  }
}

// ── Ações ────────────────────────────────────────────────────────────

async function sendChat(text) {
  const cleaned = text.trim();
  if (!cleaned) return;
  // Mostra logo como pendente; o telemovel confirma ao empurrar o estado.
  state.messages.push({
    role: "user",
    content: cleaned,
    timestamp: new Date().toISOString(),
    pending: true,
  });
  state.lastRender = "";
  renderMessages();
  try {
    await api("/api/send", {
      method: "POST",
      body: JSON.stringify({ kind: "chat", payload: { text: cleaned } }),
    });
  } catch (e) {
    if (e.message !== "unauthorized") {
      state.messages.push({
        role: "assistant",
        content: `Falha ao enviar: ${e.message}`,
        timestamp: new Date().toISOString(),
      });
      state.lastRender = "";
      renderMessages();
    }
  }
}

async function runCommand(cmd) {
  const out = document.getElementById("cmdOut");
  const cleaned = cmd.trim();
  if (!cleaned) return;
  out.textContent = `$ ${cleaned}\n…`;
  try {
    const res = await api("/api/run", {
      method: "POST",
      body: JSON.stringify({ command: cleaned }),
    });
    const status = res.status === "blocked" ? "BLOQUEADO" : res.status;
    out.textContent = `$ ${cleaned}\n[${status}] ${
      res.output != null ? res.output : res.message || ""
    }`;
  } catch (e) {
    out.textContent = `$ ${cleaned}\nErro: ${e.message}`;
  }
}

// ── Arranque ─────────────────────────────────────────────────────────

document.getElementById("gateBtn").addEventListener("click", async () => {
  const value = document.getElementById("gateToken").value.trim();
  if (!value) return;
  state.token = value;
  localStorage.setItem(TOKEN_KEY, value);
  await start();
});

document.getElementById("gateToken").addEventListener("keydown", (e) => {
  if (e.key === "Enter") document.getElementById("gateBtn").click();
});

document.getElementById("logoutBtn").addEventListener("click", () => {
  localStorage.removeItem(TOKEN_KEY);
  location.reload();
});

document.getElementById("chatForm").addEventListener("submit", (e) => {
  e.preventDefault();
  const input = document.getElementById("chatInput");
  sendChat(input.value);
  input.value = "";
});

document.getElementById("cmdForm").addEventListener("submit", (e) => {
  e.preventDefault();
  const input = document.getElementById("cmdInput");
  runCommand(input.value);
  input.value = "";
});

setInterval(() => {
  document.getElementById("clock").textContent = new Date().toLocaleTimeString("pt-PT");
}, 1000);

async function start() {
  try {
    await refreshSnapshot();
    showApp();
    connectStream();
  } catch (e) {
    if (e.message === "unauthorized") return;
    showGate(`Servidor inacessível: ${e.message}`);
  }
}

(function boot() {
  const token = loadToken();
  if (token) {
    state.token = token;
    start();
  } else {
    showGate("");
  }
})();
