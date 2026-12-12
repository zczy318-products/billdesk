import { serverMessage, t } from "./i18n.js";
// Browser controls for the server-owned Odoo draft connector.
// The browser never creates a bill itself and never sees an API key.

const RETRY_STATES = new Set(["failed", "uncertain", "none"]);

function normalize(row) {
  if (!row || !Number.isInteger(row.doc_id) || row.doc_id <= 0) return null;
  const remote = Number.isInteger(row.remote_id) && row.remote_id > 0 ? row.remote_id : null;
  return {
    doc_id: row.doc_id,
    ok: row.ok === true,
    state: typeof row.state === "string" ? row.state : "",
    remote_id: remote,
    retry: row.retry === true,
    detail: typeof row.detail === "string" ? row.detail : "",
  };
}

function uncertain(id, previous, detail) {
  return {
    doc_id: id,
    ok: false,
    state: "uncertain",
    remote_id: previous && Number.isInteger(previous.remote_id) ? previous.remote_id : null,
    retry: true,
    detail: detail || t("deliveryCouldNotBeConfirmedTry"),
  };
}

export function initOdoo({ api, post, isActive, sessionKey }) {
  const byId = new Map();
  const sending = new Set();
  const sendGen = new Map();
  let epoch = 0;
  let loadError = "";

  function generation() {
    return epoch;
  }

  function reset() {
    epoch++;
    byId.clear();
    sending.clear();
    sendGen.clear();
    loadError = "";
  }

  function statusOf(id) {
    return byId.get(id) || null;
  }

  function isSending(id) {
    return sending.has(id);
  }

  function canSend(doc, status) {
    if (!doc || doc.status !== "approved" || !status || status.retry !== true) return false;
    if (sending.has(doc.id)) return false;
    return RETRY_STATES.has(status.state);
  }

  function actionLabel(status) {
    if (status && (status.state === "failed" || status.state === "uncertain")) return t("retrySendingToOdoo");
    return t("sendToOdoo");
  }

  function draftLabel(status) {
    return status && status.remote_id ? t("draft", status.remote_id) : "";
  }

  function message(status, pending) {
    if (pending) return t("sendingToOdoo");
    if (!status) return loadError || t("loadingOdooStatus");
    const parts = [];
    if (status.state === "failed") parts.push(t("failedStatus"));
    else if (status.state === "uncertain") parts.push(t("uncertain"));
    if (status.detail) parts.push(serverMessage(status.detail));
    return parts.join(" · ");
  }

  function summary(status, pending) {
    return [draftLabel(status), message(status, pending)].filter(Boolean).join(" · ");
  }

  function viewKey(ids) {
    return ids.map((id) => {
      const status = byId.get(id);
      const body = status
        ? [status.state, status.remote_id || "", status.retry ? 1 : 0, status.detail].join("\u001f")
        : "";
      return id + "=" + (sending.has(id) ? "1" : "0") + body;
    }).join("\u001e") + "#" + loadError;
  }

  function live(token, key) {
    return token === epoch && sessionKey() === key && isActive();
  }

  async function load(ids) {
    const token = epoch;
    const key = sessionKey();
    if (!live(token, key)) return false;
    const unique = [];
    const seenIds = new Set();
    for (const id of ids) {
      if (!Number.isInteger(id) || id <= 0 || seenIds.has(id)) continue;
      seenIds.add(id);
      unique.push(id);
    }
    if (!unique.length) {
      if (!live(token, key)) return false;
      loadError = "";
      return true;
    }
    for (let index = 0; index < unique.length; index += 200) {
      const chunk = unique.slice(index, index + 200);
      const started = new Map(chunk.map((id) => [id, sendGen.get(id) || 0]));
      let data;
      try {
        const query = chunk.map((id) => "doc_id=" + encodeURIComponent(id)).join("&");
        data = await api("/api/odoo/vendor-bills?" + query);
      } catch (error) {
        if (!live(token, key) || error.status === 401) return false;
        loadError = t("unableToLoadOdooStatus");
        return false;
      }
      if (!live(token, key)) return false;
      const results = Array.isArray(data.results) ? data.results : [];
      for (const raw of results) {
        const row = normalize(raw);
        if (!row || !started.has(row.doc_id)) continue;
        // A read that overlaps a send must not replace that send's result.
        if ((sendGen.get(row.doc_id) || 0) !== started.get(row.doc_id)) continue;
        if (sending.has(row.doc_id)) continue;
        byId.set(row.doc_id, row);
      }
    }
    if (!live(token, key)) return false;
    loadError = "";
    return true;
  }

  async function send(id) {
    if (!Number.isInteger(id) || id <= 0 || sending.has(id)) return null;
    const token = epoch;
    const key = sessionKey();
    if (!live(token, key)) return null;
    const gen = (sendGen.get(id) || 0) + 1;
    sendGen.set(id, gen);
    sending.add(id);
    try {
      const data = await post("/api/odoo/vendor-bills", { doc_ids: [id] });
      if (!live(token, key) || sendGen.get(id) !== gen) return null;
      const results = Array.isArray(data.results) ? data.results : [];
      const row = results.map(normalize).find((item) => item && item.doc_id === id);
      const stored = row || uncertain(id, byId.get(id), t("deliveryCouldNotBeConfirmedTry"));
      byId.set(id, stored);
      return stored;
    } catch (error) {
      if (!live(token, key) || sendGen.get(id) !== gen || error.status === 401) return null;
      const stored = uncertain(id, byId.get(id), error.message || t("deliveryCouldNotBeConfirmedTry"));
      byId.set(id, stored);
      return stored;
    } finally {
      if (token === epoch && sendGen.get(id) === gen) sending.delete(id);
    }
  }

  return {
    generation,
    reset,
    statusOf,
    isSending,
    canSend,
    actionLabel,
    draftLabel,
    message,
    summary,
    viewKey,
    load,
    send,
  };
}
