import { locale, serverMessage, t } from "./i18n.js";
import { messages } from "./messages.js";

export const MAIL_PRESETS = [
  { key: "exmail", name: t("tencentExmail"), host: "imap.exmail.qq.com", port: 993 },
  { key: "qq", name: t("qqMail"), host: "imap.qq.com", port: 993 },
  { key: "163", name: t("netease163Mail"), host: "imap.163.com", port: 993 },
  { key: "126", name: t("netease126Mail"), host: "imap.126.com", port: 993 },
  { key: "aliyun", name: t("alibabaMail"), host: "imap.qiye.aliyun.com", port: 993 },
  { key: "qiye163", name: t("neteaseEnterpriseMail"), host: "imap.qiye.163.com", port: 993 },
  { key: "gmail", name: "Gmail / Google Workspace", host: "imap.gmail.com", port: 993 },
  { key: "microsoft", name: t("microsoft365OutlookUnsupported"), host: "", port: 993, unsupported: true },
  { key: "custom", name: t("otherProvider"), host: "", port: 993 },
];

export const AUTH_CODE_NOTE =
  t("enableImapInWebmailSettingsAnd");
export const GMAIL_NOTE =
  t("forGmailEnable2StepVerification");
export const OAUTH_NOTE = t("microsoft365AndOutlookRequireOauth");

export function presetForHost(host) {
  const clean = String(host || "").trim().toLowerCase();
  if (!clean) return "exmail";
  const found = MAIL_PRESETS.find((preset) => preset.host && preset.host === clean);
  return found ? found.key : "custom";
}

export function presetNote(key) {
  if (key === "microsoft") return OAUTH_NOTE;
  return key === "gmail" ? GMAIL_NOTE : AUTH_CODE_NOTE;
}

function mailError(value) {
  if (locale === "en") {
    for (const key of ["mailFolderMissing", "mailServerError"]) {
      const [start, end] = messages[key][0].split("{0}");
      if (value.startsWith(start) && value.endsWith(end)) {
        return t(key, value.slice(start.length, value.length - end.length));
      }
    }
  }
  return serverMessage(value);
}

export function mailResultText(entry) {
  const reason = mailError(String(entry?.reason || ""));
  switch (entry?.result) {
    case "imported":
      return t("importedStatus");
    case "duplicate":
      return t("duplicateStatus");
    case "skipped":
      return reason ? t("skippedReason", reason) : t("skippedStatus");
    default:
      return reason ? t("failureReason", reason) : t("failedStatus");
  }
}

export function formatMailTime(value) {
  const text = String(value || "");
  const match = text.match(/^(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2})/);
  return match ? match[1] + " " + match[2] : text;
}

export function syncSummary(result) {
  if (!result) return "";
  const messages = Number(result.messages) || 0;
  const failures = result.failed_accounts ? t("mailboxesFailed", result.failed_accounts) : "";
  if (!messages) return failures || t("noNewMessages");
  const parts = [];
  if (result.imported) parts.push(t("addedForReview", result.imported));
  if (result.duplicate) parts.push(t("duplicateInvoices", result.duplicate));
  if (result.skipped) parts.push(t("skippedItems", result.skipped));
  if (result.failed) parts.push(t("failedItems", result.failed));
  let text = t("mailSummary", t("checkedMessage", messages), parts.length ? t("detailSuffix", parts.join(t("comma"))) : "");
  if (result.more) text += t("moreMessagesWillBeFetchedLater");
  return [text, failures].filter(Boolean).join(" ");
}

export function statusLine(status) {
  if (!status?.configured) return t("noInvoiceMailboxConfigured");
  const parts = [t("mailboxAddress", status.address)];
  parts.push(status.enabled ? t("fetchEveryMinutes", status.interval_minutes) : t("automaticFetchingOff"));
  if (status.last_sync) parts.push(t("lastFetch", formatMailTime(status.last_sync)));
  return parts.join(" · ");
}

export function settingsPayload(values) {
  const number = (value, fallback) => {
    const parsed = Number.parseInt(String(value ?? "").trim(), 10);
    return Number.isFinite(parsed) ? parsed : fallback;
  };
  const payload = {
    host: String(values.host || "").trim(),
    port: number(values.port, 993),
    username: String(values.username || "").trim(),
    folder: String(values.folder || "").trim() || "INBOX",
    enabled: !!values.enabled,
    interval_minutes: number(values.interval_minutes, 10),
    lookback_days: number(values.lookback_days, 30),
  };
  for (const key of ["link_hosts", "link_senders"]) {
    if (values[key] !== undefined) payload[key] = String(values[key]).trim();
  }
  if (values.name !== undefined) payload.name = String(values.name || "").trim();
  const password = String(values.password || "").trim();
  if (password) payload.password = password;
  return payload;
}

function mailboxLabel(account) {
  const name = account.name !== account.address ? account.name : "";
  return [name, account.address, account.folder].filter(Boolean).join(" · ");
}

export function initMail({ $, element, api, post, refresh, openReview }) {
  let active = false, admin = false, busy = false, loading = false, timer;
  let version = 0, status = null, editing = null;
  const accountsPath = "/api/mail/accounts";
  const put = (id, data) => api(`${accountsPath}/${id}`, {
    method: "PUT", headers: { "Content-Type": "application/json" }, body: JSON.stringify(data),
  });

  for (const preset of MAIL_PRESETS) {
    $("mailPreset").append(new Option(preset.name, preset.key));
  }

  function controls() {
    const accounts = status?.accounts || [];
    const running = status?.running || accounts.some(account => account.running);
    $("mailSync").disabled = busy || running || !accounts.some(account => account.configured);
    $("mailSync").textContent = running ? t("fetching") : t("fetchAllMailboxes");
    $("mailAdd").hidden = !admin || !!editing;
    $("mailAdd").disabled = busy;
    $("mailSettings").hidden = !admin || !editing;
    for (const field of $("mailForm").elements) field.disabled = busy || !admin || !editing;
    if ($("mailPreset").value === "microsoft") {
      $("mailTest").disabled = $("mailSave").disabled = true;
    }
    for (const button of $("mailAccounts").querySelectorAll("button")) {
      const action = button.dataset.action;
      if (action === "history") continue;
      button.disabled = busy || button.dataset.running === "true" ||
        (action === "sync" ? button.dataset.ready !== "true" : !!editing);
    }
  }

  function paintHistory() {
    const selected = status.accounts.find(item => item.id === Number($("mailFilter").value));
    const log = (selected || status).log || [];
    $("mailEmpty").hidden = log.length > 0;
    $("mailEmptyHint").textContent = (selected ? selected.configured : status.accounts.some(item => item.configured))
      ? t("selectFetchNowOrWaitFor")
      : admin ? t("enterAndSaveTheMailboxSettings") : t("askYourAdministratorToSetUp");
    $("mailRows").replaceChildren(...log.map(entry => {
      const tr = element("tr");
      tr.dataset.accountId = entry.account_id ?? selected?.id ?? "";
      tr.insertCell().textContent = entry.mailbox || (selected && mailboxLabel(selected)) || "—";
      tr.insertCell().textContent = formatMailTime(entry.sent || entry.created);
      tr.insertCell().textContent = entry.sender;
      tr.insertCell().textContent = entry.subject;
      tr.insertCell().textContent = entry.filename || "—";
      const result = tr.insertCell();
      if (entry.doc && ["imported", "duplicate"].includes(entry.result)) {
        const view = element("button", entry.result === "duplicate" ? mailResultText(entry) : t("importedView"));
        view.className = "imported-document";
        view.setAttribute("aria-label", t("viewImportedInvoice", entry.filename || entry.subject));
        view.onclick = () => openReview(entry.doc);
        result.append(view);
      } else {
        result.textContent = mailResultText(entry);
      }
      result.className = "mail-result-" + entry.result;
      return tr;
    }));
  }

  function accountRow(account) {
    const row = element("li"), info = element("div"), actions = element("div");
    row.dataset.accountId = account.id;
    actions.className = "client-actions";
    info.append(element("strong", account.name || account.address));
    const detail = account.configured ? statusLine(account) : t("mailboxResult", account.address, t("notConfigured"));
    const caption = element("p", [detail, account.folder].filter(Boolean).join(" · "));
    caption.className = "source-caption";
    info.append(caption);
    if (account.last_error || account.last_result) {
      const summary = element("p", account.last_error
        ? t("lastFetchFailed", mailError(account.last_error)) : syncSummary(account.last_result));
      summary.className = account.last_error ? "source-caption mail-error" : "source-caption";
      info.append(summary);
    }
    function action(key, label, handler) {
      const button = element("button", label);
      button.type = "button";
      button.className = "outline";
      button.dataset.action = key;
      button.dataset.running = String(!!account.running);
      button.onclick = handler;
      actions.append(button);
      return button;
    }
    const sync = action("sync", account.running ? t("fetching") : t("fetchNow"), () => fetchMail(account));
    sync.dataset.ready = String(account.configured);
    action("history", t("fetchHistory"), () => {
      $("mailFilter").value = String(account.id);
      paintHistory();
      $("mailFilter").focus();
    });
    if (admin) {
      action("edit", t("edit"), () => manage(account, "edit"));
      if (account.configured || account.enabled) {
        action("toggle", account.enabled ? t("pauseFetching") : t("resumeFetching"), () => manage(account, "toggle"));
      }
      action("delete", t("delete"), () => manage(account, "delete"));
    }
    row.append(info, actions);
    return row;
  }

  function paintStatus() {
    const accounts = status.accounts;
    $("mailStatus").textContent = accounts.length
      ? t("mailboxCount", accounts.length, accounts.filter(account => account.enabled).length)
      : t("noInvoiceMailboxConfigured");
    $("mailAccounts").replaceChildren(...accounts.map(accountRow));
    const filter = $("mailFilter"), selected = Number(filter.value);
    filter.hidden = !accounts.length;
    filter.replaceChildren(new Option(t("allMailboxes"), ""),
      ...accounts.map(account => new Option(mailboxLabel(account), account.id)));
    filter.value = accounts.some(account => account.id === selected) ? String(selected) : "";
    if (editing?.id && !accounts.some(account => account.id === editing.id)) {
      closeSettings();
      message(t("mailboxChanged"));
    }
    paintHistory();
    controls();
  }

  function paintPreset() {
    $("mailProviderNote").textContent = presetNote($("mailPreset").value);
    controls();
  }

  function closeSettings() {
    editing = null;
    $("mailForm").reset();
    $("mailPassword").placeholder = "";
    $("mailPasswordHint").textContent = "";
    $("mailSettingsTitle").textContent = t("mailboxSettings");
    $("mailFormMessage").textContent = "";
    controls();
  }

  function fillSettings(settings) {
    editing = settings;
    $("mailSettingsTitle").textContent = settings.id ? t("editMailbox", settings.name || settings.username) : t("addMailbox");
    $("mailFormMessage").textContent = "";
    $("mailName").value = settings.name || "";
    $("mailPreset").value = presetForHost(settings.host);
    $("mailHost").value = settings.host || "";
    $("mailPort").value = settings.port || 993;
    $("mailUser").value = settings.username || "";
    $("mailFolder").value = settings.folder || "INBOX";
    $("mailInterval").value = settings.interval_minutes || 10;
    $("mailLookback").value = settings.lookback_days || 30;
    $("mailEnabled").checked = !!settings.enabled;
    $("mailLinkHosts").value = settings.link_hosts || "";
    $("mailLinkSenders").value = settings.link_senders || "";
    $("mailPassword").value = "";
    $("mailPassword").placeholder = settings.has_password ? t("savedLeaveBlankToKeepUnchanged") : "";
    $("mailPasswordHint").textContent = settings.has_password ? t("saved") : t("noAuthorizationCodeSaved");
    if (!settings.host) {
      const preset = MAIL_PRESETS.find((item) => item.key === $("mailPreset").value);
      $("mailHost").value = preset?.host || "";
    }
    paintPreset();
  }

  function formValues() {
    return settingsPayload({
      name: $("mailName").value,
      host: $("mailHost").value,
      port: $("mailPort").value,
      username: $("mailUser").value,
      password: $("mailPassword").value,
      folder: $("mailFolder").value,
      enabled: $("mailEnabled").checked,
      link_hosts: $("mailLinkHosts").value || (editing.link_hosts ? "" : undefined),
      link_senders: $("mailLinkSenders").value || (editing.link_senders ? "" : undefined),
      interval_minutes: $("mailInterval").value,
      lookback_days: $("mailLookback").value,
    });
  }

  function message(text, imported = false) {
    $("mailMessage").textContent = text;
    $("mailInbox").hidden = !imported;
  }

  async function loadStatus() {
    if (!active || loading) return;
    const request = version;
    loading = true;
    try {
      const next = await api("/api/mail/status");
      if (request !== version) return;
      $("mailAlert").hidden = true;
      $("mailAlert").textContent = "";
      if (JSON.stringify(next) === JSON.stringify(status)) return;
      const first = !status;
      status = next;
      if (first && admin && !editing && !status.accounts.length) fillSettings({});
      paintStatus();
    } catch (error) {
      if (request !== version) return;
      $("mailAlert").textContent = mailError(error.message);
      $("mailAlert").hidden = false;
    } finally {
      if (request === version) loading = false;
    }
  }

  async function run(task, form = false) {
    if (busy || !active) return;
    // Supersede any poll started before this action or in a previous session.
    const request = ++version;
    const current = () => request === version;
    loading = false;
    busy = true;
    controls();
    try {
      await task(current);
    } catch (error) {
      if (current()) {
        if (form && editing) $("mailFormMessage").textContent = mailError(error.message);
        else message(mailError(error.message));
      }
    } finally {
      if (current()) await loadStatus();
      if (current()) {
        busy = false;
        controls();
      }
    }
  }

  async function settingsFor(id) {
    const { accounts } = await api(accountsPath);
    const settings = accounts.find(item => item.id === id);
    if (!settings) throw Error(t("mailboxChanged"));
    return settings;
  }

  async function manage(account, action) {
    if (!admin || editing || busy) return;
    if (action === "delete" && !window.confirm(t("confirmDeleteMailbox", mailboxLabel(account)))) return;
    await run(async current => {
      const settings = await settingsFor(account.id);
      if (!current()) return;
      if (settings.username !== account.address || settings.folder !== account.folder ||
          settings.name !== account.name || settings.enabled !== account.enabled) {
        throw Error(t("mailboxChanged"));
      }
      if (action === "edit") {
        message("");
        fillSettings(settings);
      } else if (action === "toggle") {
        await put(account.id, settingsPayload({ ...settings, enabled: !settings.enabled }));
        if (current()) message(t("savedNotice"));
      } else if (action === "delete") {
        await api(`${accountsPath}/${account.id}`, { method: "DELETE" });
        if (current()) message(t("mailboxDeleted"));
      }
    });
    if (editing?.id === account.id) $("mailName").focus();
  }

  function fetchMail(account) {
    return run(async current => {
      message(t("fetchingMessages"));
      const result = await post(account ? `/api/mail/sync?account_id=${account.id}` : "/api/mail/sync-all", {});
      if (!current()) return;
      const lines = [account ? t("mailboxResult", mailboxLabel(account), syncSummary(result)) : syncSummary(result)];
      for (const item of result.results || []) {
        if (!item.error) continue;
        const failed = status.accounts.find(row => row.id === item.id);
        lines.push(t("mailboxResult", failed ? mailboxLabel(failed) : item.id, mailError(item.error)));
      }
      message(lines.join("\n"), result.imported > 0);
      await refresh();
    });
  }

  $("mailFilter").onchange = paintHistory;
  $("mailSync").onclick = () => fetchMail();
  $("mailAdd").onclick = () => {
    if (!admin || busy || editing) return;
    message("");
    fillSettings({});
    $("mailName").focus();
  };
  $("mailCancel").onclick = () => {
    closeSettings();
    $("mailAdd").focus();
  };
  $("mailForm").oninput = () => { $("mailFormMessage").textContent = ""; };
  $("mailPreset").onchange = () => {
    const preset = MAIL_PRESETS.find((item) => item.key === $("mailPreset").value);
    if (preset?.host) {
      $("mailHost").value = preset.host;
      $("mailPort").value = preset.port;
    }
    paintPreset();
  };
  $("mailTest").onclick = () => {
    if (!admin || !editing || $("mailTest").disabled) return;
    return run(async current => {
      $("mailFormMessage").textContent = t("connectingToMailbox");
      const result = await post(`/api/mail/test?account_id=${editing.id || 0}`, formValues());
      if (current()) $("mailFormMessage").textContent = t("connectedContainsMessage", result.folder, result.messages);
    }, true);
  };
  $("mailForm").onsubmit = event => {
    event.preventDefault();
    if (!admin || !editing || $("mailSave").disabled) return;
    return run(async current => {
      const values = formValues();
      if (editing.id) {
        const latest = await settingsFor(editing.id);
        if (!current()) return;
        if (Object.keys(editing).some(key => latest[key] !== editing[key])) throw Error(t("mailboxChanged"));
        await put(editing.id, values);
      } else {
        await post(accountsPath, values);
      }
      if (!current()) return;
      closeSettings();
      message(t("savedNotice"));
    }, true);
  };

  function reset() {
    version++;
    loading = busy = false;
    status = null;
    closeSettings();
    message("");
    $("mailAlert").textContent = "";
    $("mailAlert").hidden = $("mailEmpty").hidden = $("mailFilter").hidden = true;
    $("mailStatus").textContent = t("loading");
    for (const id of ["mailAccounts", "mailRows", "mailFilter"]) $(id).replaceChildren();
    if (active) loadStatus();
  }

  return {
    setAdmin(value) {
      admin = !!value;
      reset();
    },
    setActive(value) {
      if (active === value) return;
      active = value;
      clearInterval(timer);
      reset();
      if (active) timer = setInterval(() => { if (!document.hidden && !busy) loadStatus(); }, 15000);
    },
  };
}
