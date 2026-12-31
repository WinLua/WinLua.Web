"use strict";
const byId = id => document.getElementById(id);
const systemTheme = matchMedia("(prefers-color-scheme: dark)");
const choices = document.querySelectorAll("[data-theme-choice]");
let theme = "system";
try { theme = localStorage.getItem("winlua.theme") || "system"; } catch {}
function applyTheme(choice) {
    theme = ["dark", "light"].includes(choice) ? choice : "system";
    document.documentElement.dataset.theme = theme === "system"
        ? (systemTheme.matches ? "dark" : "light") : theme;
    for (const option of choices) {
        option.setAttribute("aria-pressed", String(option.dataset.themeChoice === theme));
    }
}
for (const option of choices) option.onclick = () => {
    applyTheme(option.dataset.themeChoice);
    try { localStorage.setItem("winlua.theme", theme); } catch {}
};
applyTheme(theme);
systemTheme.addEventListener("change", () => applyTheme(theme));

const narrow = matchMedia("(max-width: 800px)");
function drawer(open) {
    const wasOpen = byId("workspace").classList.toggle("drawer", Boolean(open));
    byId("menu").setAttribute("aria-expanded", String(wasOpen));
    byId("scrim").hidden = !open;
    document.querySelector(".main").inert = open;
    document.querySelector(".themes").inert = open;
    if (open) byId("new-chat").focus();
}
byId("menu").onclick = () => drawer(true);
function closeMenu() { drawer(false); byId("menu").focus(); }
byId("scrim").onclick = closeMenu;
narrow.addEventListener("change", () => drawer(false));
document.addEventListener("keydown", event => {
    if (event.key === "Escape" && !byId("scrim").hidden) closeMenu();
});
const el = (tag, cls, text) => {
    const node = document.createElement(tag);
    if (cls) node.className = cls;
    if (text !== undefined) node.textContent = text;
    return node;
};
const icon = name => {
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("class", "icon");
    svg.setAttribute("aria-hidden", "true");
    const use = document.createElementNS(svg.namespaceURI, "use");
    use.setAttribute("href", "#" + name);
    svg.append(use);
    return svg;
};
let session = null, current = null, active = null, navigation = 0, chats = [];
const modelPicker = byId("chat-model");
let currentModel = null, modelSave = null;
const sidebarMode = byId("sidebar-mode")?.textContent.trim() || "baseline";
const initialSession = byId("sidebar-session")?.textContent.trim();
if (byId("sidebar-session")) byId("sidebar-session").textContent = "";
let listGeneration = 0, signingOut = false;
const htmxClient = sidebarMode === "htmx" ? window.htmx : null;
if (htmxClient) Object.assign(htmxClient.config, {
    allowEval: false, allowScriptTags: false, includeIndicatorStyles: false,
    historyEnabled: false, historyCacheSize: 0, selfRequestsOnly: true, refreshOnHistoryMiss: false
});
const encoder = new TextEncoder();
const notice = text => { byId("notice").textContent = text || ""; };
const chatPath = id => "/api/chats/" + encodeURIComponent(id);
async function api(path, options = {}) {
    const headers = new Headers(options.headers);
    if (options.method && options.method !== "GET" && session && path !== "/api/login")
        headers.set("x-csrf-token", session.csrf);
    const response = await fetch(path, {...options, headers, credentials: "same-origin"});
    if (!response.ok) {
        const error = new Error((await response.text()).trim() || "Request failed.");
        error.status = response.status;
        if (response.status === 503) error.message = "The model is busy. Please retry shortly.";
        throw error;
    }
    return response;
}
const post = (path, data = {}) => api(path, {method: "POST", body: new URLSearchParams(data)});
function showLogin(message = "") {
    drawer(false);
    session = null; current = null; chats = []; navigation++; listGeneration++;
    currentModel = null;
    modelSave = null;
    modelPicker.replaceChildren();
    byId("studio-actions").hidden = true;
    byId("messages").replaceChildren();
    byId("empty").hidden = false;
    byId("chat-list").replaceChildren();
    for (const count of document.querySelectorAll("[data-chat-count]")) count.textContent = "0";
    if (byId("trial-links")) byId("trial-links").hidden = true;
    byId("avatar").textContent = "";
    byId("message").value = "";
    byId("account-name").textContent = "";
    byId("chat-title").textContent = "";
    setBusy(false);
    updateCount();
    byId("workspace").hidden = true;
    byId("login-screen").hidden = false;
    byId("password").value = "";
    byId("login-error").textContent = message;
    byId("username").focus();
}
function report(error) {
    if (error.status === 401) {
        if (active) active.controller.abort();
        active = null;
        showLogin("Your session expired. Sign in again.");
    } else notice(error.message || "Connection failed.");
}
function showWorkspace(data) {
    session = data;
    byId("login-screen").hidden = true;
    byId("workspace").hidden = false;
    byId("account-name").textContent = data.username;
    byId("avatar").textContent = data.username.slice(0, 1).toUpperCase();
    byId("mode").textContent = data.mode === "gguf" ? "Torch-N" : "Test mode";
    const studio = data.mode === "studio";
    byId("studio-actions").hidden = !studio;
    if (studio) loadModels(data);
    byId("password").value = "";
    byId("login-error").textContent = "";
    if (byId("trial-links")) byId("trial-links").hidden = false;
}
function selectChatModel() {
    if (!current || !modelPicker.options.length) return;
    if (currentModel) modelPicker.value = currentModel;
    else modelPicker.selectedIndex = 0;
}
async function loadModels(owner) {
    try {
        const models = await (await api("/api/chats/models")).json();
        if (owner !== session || signingOut) return;
        modelPicker.replaceChildren(...models.map(model => {
            const option = el("option", "", model);
            option.value = model;
            return option;
        }));
        selectChatModel();
    } catch (error) {
        if (owner === session && !signingOut) report(error);
    }
}
function drawList() {
    const list = byId("chat-list");
    if (sidebarMode !== "baseline") {
        for (const button of list.querySelectorAll("[data-chat-id]")) {
            if (button.dataset.chatId === current) button.setAttribute("aria-current", "true");
            else button.removeAttribute("aria-current");
        }
        chats = Array.from(list.querySelectorAll("[data-chat-id]"), button => ({
            id: button.dataset.chatId, title: button.querySelector("span").textContent
        }));
        for (const count of document.querySelectorAll("[data-chat-count]")) count.textContent = String(chats.length);
        return;
    }
    list.replaceChildren();
    if (!chats.length) list.append(el("p", "footnote", "No saved conversations yet."));
    for (const chat of chats) {
        const button = el("button", "chat-link");
        button.type = "button";
        if (chat.id === current) button.setAttribute("aria-current", "true");
        button.append(icon("bubble"), el("span", "", chat.title || "New conversation"));
        button.onclick = () => openChat(chat.id).catch(report);
        list.append(button);
    }
}
async function refreshList() {
    if (sidebarMode !== "baseline") return refreshHtmlList();
    const owner = session;
    const list = await (await api("/api/chats")).json();
    if (owner !== session) return;
    chats = list;
    const selected = chats.find(chat => chat.id === current);
    if (selected) byId("chat-title").textContent = selected.title;
    drawList();
}
async function refreshHtmlList() {
    const owner = session, ticket = navigation, generation = ++listGeneration;
    const list = byId("chat-list");
    const valid = () => owner && !signingOut && owner === session && ticket === navigation && generation === listGeneration;
    let focusId;
    function beforeReplace() {
        focusId = list.contains(document.activeElement) ? document.activeElement.dataset.chatId : null;
    }
    function afterReplace() {
        drawList();
        const selected = chats.find(chat => chat.id === current);
        if (selected) byId("chat-title").textContent = selected.title;
        if (focusId) {
            const match = Array.from(list.querySelectorAll("[data-chat-id]"))
                .find(button => button.dataset.chatId === focusId);
            (match || byId("new-chat")).focus();
        }
    }
    if (htmxClient) {
        // Each request has its own source so overlapping refreshes can be rejected before swapping.
        const source = el("button");
        source.type = "button"; source.hidden = true;
        document.body.append(source);
        let xhr;
        source.addEventListener("htmx:beforeRequest", event => { xhr = event.detail.xhr; });
        const guard = event => {
            if (event.detail.xhr !== xhr) return;
            if (!valid()) event.preventDefault();
            else beforeReplace();
        };
        const swapped = event => { if (event.detail.xhr === xhr && valid()) afterReplace(); };
        list.addEventListener("htmx:beforeSwap", guard);
        list.addEventListener("htmx:afterSwap", swapped);
        try {
            await htmxClient.ajax("GET", "/ui/chats", {source, target: list, swap: "innerHTML"});
            if (valid() && xhr && xhr.status === 401) {
                const error = new Error("Sign in required"); error.status = 401; throw error;
            }
            if (valid() && xhr && xhr.status >= 400) throw new Error("Could not refresh conversations.");
        } catch (error) {
            if (valid()) throw error;
        } finally {
            list.removeEventListener("htmx:beforeSwap", guard);
            list.removeEventListener("htmx:afterSwap", swapped);
            source.remove();
        }
    } else {
        try {
            const html = await (await api("/ui/chats")).text();
            if (!valid()) return;
            beforeReplace();
            list.innerHTML = html;
            afterReplace();
        } catch (error) { if (valid()) throw error; }
    }
}
if (sidebarMode !== "baseline") {
    byId("chat-list").addEventListener("click", event => {
        const button = event.target.closest("[data-chat-id]");
        if (button && byId("chat-list").contains(button)) openChat(button.dataset.chatId).catch(report);
    });
    // A restored history entry may belong to a different session.
    window.addEventListener("pagehide", () => {
        listGeneration++; navigation++;
        byId("chat-list").replaceChildren();
        byId("messages").replaceChildren();
        byId("workspace").hidden = true;
    });
    window.addEventListener("pageshow", event => { if (event.persisted) location.reload(); });
}
function setBusy(busy) {
    byId("send").hidden = busy;
    byId("send").disabled = busy || modelSave?.id === current;
    byId("stop").hidden = !busy;
    modelPicker.disabled = busy || Boolean(modelSave);
}
function clearTranscript() {
    byId("messages").replaceChildren();
    byId("empty").hidden = false;
}
function scrollDown() {
    const pane = byId("transcript");
    pane.scrollTop = pane.scrollHeight;
}
function addMessage(role, content = "", status = "") {
    byId("empty").hidden = true;
    const assistant = role === "assistant";
    const row = el("article", "message " + (assistant ? "assistant" : "user"));
    const avatar = el("div", "message-avatar", assistant ? "W" : "U");
    if (assistant) {
        const logo = icon("mark");
        logo.setAttribute("class", "brand-mark");
        avatar.replaceChildren(logo);
    }
    avatar.setAttribute("aria-hidden", "true");
    const body = el("div", "message-body");
    const label = el("div", "message-label", assistant ? "WinLua" : "You");
    const text = el("div", "message-text", content);
    const state = el("div", "message-status", status);
    body.append(label, text, state);
    row.append(avatar, body);
    byId("messages").append(row);
    scrollDown();
    return {row, body, text, state};
}
function retryButton(message, requestId, id, replay = false) {
    const button = el("button", "quiet", "Retry");
    button.type = "button";
    button.onclick = () => {
        if (!active && current === id) sendMessage(message, requestId, replay).catch(report);
    };
    return button;
}
function renderChat(chat) {
    current = chat.id;
    currentModel = chat.model_alias || null;
    selectChatModel();
    setBusy(Boolean(active));
    byId("chat-title").textContent = chat.title || "New conversation";
    byId("delete-chat").hidden = false;
    clearTranscript();
    let previous = "";
    for (const message of chat.messages || []) {
        if (message.role === "user") previous = message.content;
        const row = addMessage(message.role, message.content || "",
            ["interrupted", "failed", "pending", "generating"].includes(message.status) ? message.status : "");
        if (message.role === "assistant" && ["interrupted", "failed"].includes(message.status) && previous)
            row.body.append(retryButton(previous, crypto.randomUUID(), chat.id));
    }
    if (chat.before) {
        const older = el("button", "quiet", "Show earlier messages");
        older.type = "button";
        older.onclick = async () => {
            const ticket = navigation;
            older.disabled = true;
            try {
                const page = await (await api(chatPath(chat.id) + "?before=" + chat.before)).json();
                if (ticket !== navigation || current !== chat.id || active) return;
                const pane = byId("transcript");
                const previousHeight = pane.scrollHeight;
                page.messages.push(...chat.messages);
                renderChat(page);
                pane.scrollTop = pane.scrollHeight - previousHeight;
            } catch (error) { report(error); }
            finally { older.disabled = false; }
        };
        byId("messages").prepend(older);
    }
    drawList();
}
async function stopGeneration() {
    const run = active;
    if (!run) return;
    run.controller.abort();
    if (run.id) {
        try { await post(chatPath(run.id) + "/stop", {request_id: run.requestId}); }
        catch (error) { if (error.status !== 404 && error.status !== 409) report(error); }
    }
}
async function openChat(id) {
    drawer(false);
    const ticket = ++navigation;
    if (active) await stopGeneration();
    const chat = await (await api(chatPath(id))).json();
    if (ticket !== navigation) return;
    notice("");
    renderChat(chat);
}
async function newChat() {
    drawer(false);
    const ticket = ++navigation;
    if (active) await stopGeneration();
    if (ticket !== navigation) return;
    current = null;
    currentModel = null;
    setBusy(Boolean(active));
    byId("chat-title").textContent = "New conversation";
    byId("delete-chat").hidden = true;
    clearTranscript();
    drawList();
    notice("");
    byId("message").focus();
}
async function sendMessage(message, requestId = crypto.randomUUID(), retry = false) {
    if (active || signingOut || modelSave?.id === current || !message.trim() || encoder.encode(message).length > 768) return;
    const run = {controller: new AbortController(), requestId, id: current, ticket: ++navigation};
    active = run;
    setBusy(true);
    notice("");
    let output;
    try {
        if (!run.id) {
            const selected = session?.mode === "studio" && modelPicker.value;
            const created = await (await post("/api/chats", selected ? {model: selected} : {})).json();
            run.id = created.id;
            if (run.controller.signal.aborted || run.ticket !== navigation) {
                await api(chatPath(created.id), {method: "DELETE"});
                return;
            }
            current = created.id;
            currentModel = created.model_alias || null;
            selectChatModel();
            byId("chat-title").textContent = created.title || "New conversation";
            byId("delete-chat").hidden = false;
            await refreshList();
        }
        if (run.controller.signal.aborted) return;
        if (!retry) addMessage("user", message);
        output = addMessage("assistant", "", "Generating…");
        byId("message").value = "";
        updateCount();
        const response = await api(chatPath(run.id) + "/message", {
            method: "POST", body: new URLSearchParams({message, request_id: requestId}),
            signal: run.controller.signal
        });
        const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
        while (true) {
            const {value, done} = await reader.read();
            if (done) break;
            output.text.textContent += value;
            if (current === run.id) scrollDown();
        }
        output.state.textContent = "";
        // Reconcile retries and the history cursor against the committed transcript.
        if (run.ticket === navigation && !run.controller.signal.aborted) {
            const saved = await (await api(chatPath(run.id))).json();
            if (run.ticket === navigation && !run.controller.signal.aborted) renderChat(saved);
        }
    } catch (error) {
        if (output) {
            output.state.textContent = run.controller.signal.aborted ? "Interrupted" : "Failed";
            if (current === run.id && !run.controller.signal.aborted) {
                const key = error.status ? crypto.randomUUID() : requestId;
                output.body.append(retryButton(message, key, run.id, true));
            }
        }
        if (!run.controller.signal.aborted) report(error);
    } finally {
        if (active === run) { active = null; setBusy(false); }
        if (session) {
            try { await refreshList(); } catch (error) { report(error); }
        }
    }
}
function updateCount() {
    const count = encoder.encode(byId("message").value).length;
    byId("byte-count").textContent = count + " / 768 bytes";
    byId("byte-count").classList.toggle("error", count > 768);
}
byId("login-form").onsubmit = async event => {
    event.preventDefault();
    byId("login-error").textContent = "";
    try {
        const data = new URLSearchParams(new FormData(event.currentTarget));
        const result = await (await api("/api/login", {method: "POST", body: data})).json();
        showWorkspace(result);
        await refreshList();
        if (chats.length) await openChat(chats[0].id); else await newChat();
    } catch (error) {
        if (session) report(error); else byId("login-error").textContent = error.message;
    }
};
byId("logout").onclick = async () => {
    signingOut = true;
    listGeneration++; navigation++;
    try {
        if (active) await stopGeneration();
        await post("/api/logout");
        clearTranscript();
        byId("chat-list").replaceChildren();
        byId("message").value = "";
        updateCount();
        showLogin();
    } catch (error) { report(error); }
    finally { signingOut = false; }
};
byId("new-chat").onclick = () => newChat().catch(report);
modelPicker.onchange = async () => {
    if (!current || !session || signingOut || active || modelSave) return;
    const save = {id: current, owner: session, navigation};
    modelSave = save;
    setBusy(false);
    const isCurrent = () => save.owner === session && !signingOut && save.navigation === navigation && save.id === current;
    try {
        const result = await (await post(chatPath(save.id) + "/model", {model: modelPicker.value})).json();
        if (isCurrent()) {
            currentModel = result.model_alias;
            selectChatModel();
        }
    } catch (error) {
        if (isCurrent()) {
            selectChatModel();
            report(error);
        }
    } finally {
        if (modelSave === save) {
            modelSave = null;
            setBusy(Boolean(active));
        }
    }
};
byId("stop").onclick = () => stopGeneration();
byId("delete-chat").onclick = async () => {
    const id = current;
    if (!id || !window.confirm("Delete this conversation? This cannot be undone.")) return;
    try {
        if (active) await stopGeneration();
        await api(chatPath(id), {method: "DELETE"});
        await newChat();
        await refreshList();
    } catch (error) { report(error); }
};
byId("message").oninput = updateCount;
byId("message").addEventListener("keydown", event => {
    if (event.key !== "Enter" || event.shiftKey || event.isComposing) return;
    event.preventDefault();
    if (!active) byId("compose").requestSubmit();
});
for (const starter of document.querySelectorAll(".starter")) {
    starter.addEventListener("click", () => {
        byId("message").value = starter.dataset.prompt;
        updateCount();
        byId("message").focus();
    });
}
byId("compose").onsubmit = event => {
    event.preventDefault();
    const message = byId("message").value;
    if (encoder.encode(message).length > 768) { notice("Message exceeds 768 bytes."); return; }
    sendMessage(message).catch(report);
};
(async () => {
    try {
        const data = await (await api("/api/session")).json();
        showWorkspace(data);
        if (sidebarMode !== "baseline" && initialSession === data.csrf) drawList();
        else {
            if (sidebarMode !== "baseline") byId("chat-list").replaceChildren();
            await refreshList();
        }
        if (chats.length) await openChat(chats[0].id); else await newChat();
    } catch (error) {
        if (error.status === 401) showLogin();
        else { showLogin(); byId("login-error").textContent = error.message; }
    }
})();
