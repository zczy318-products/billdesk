import { t } from "./i18n.js";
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
export const LINK_NOTE = t("billdeskCannotFollowDownloadLinksIn");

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

export function mailResultText(entry) {
  const reason = String(entry?.reason || "");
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
  if (!messages) return t("noNewMessages");
  const parts = [];
  if (result.imported) parts.push(t("addedForReview", result.imported));
  if (result.duplicate) parts.push(t("duplicateInvoices", result.duplicate));
  if (result.skipped) parts.push(t("skippedItems", result.skipped));
  if (result.failed) parts.push(t("failedItems", result.failed));
  let text = t("mailSummary", t("checkedMessage", messages), parts.length ? t("detailSuffix", parts.join(t("comma"))) : "");
  if (result.more) text += t("moreMessagesWillBeFetchedLater");
  return text;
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
  const password = String(values.password || "").trim();
  if (password) payload.password = password;
  return payload;
}

export function initMail({ $, element, api, post, refresh }) {
  let active = false, admin = false, busy = false, timer, loaded = false, status = null;
  const put = (path, data) =>
    api(path, { method: "PUT", headers: { "Content-Type": "application/json" }, body: JSON.stringify(data) });

  for (const preset of MAIL_PRESETS) {
    $("mailPreset").append(new Option(preset.name, preset.key));
  }

  function controls() {
    const configured = !!status?.configured;
    $("mailSync").disabled = busy || !configured || !!status?.running;
    $("mailSync").textContent = status?.running ? t("fetching") : t("fetchNow");
    const unsupported = $("mailPreset").value === "microsoft";
    $("mailTest").disabled = busy || unsupported;
    $("mailSave").disabled = busy || unsupported;
  }

  function paintStatus() {
    $("mailStatus").textContent = statusLine(status);
    const error = status?.last_error || "";
    $("mailAlert").hidden = !error;
    $("mailAlert").textContent = error ? t("lastFetchFailed", error) : "";
    const log = status?.log || [];
    $("mailEmpty").hidden = log.length > 0;
    $("mailEmptyHint").textContent = status?.configured
      ? t("selectFetchNowOrWaitFor")
      : admin ? t("enterAndSaveTheMailboxSettings") : t("askYourAdministratorToSetUp");
    $("mailRows").replaceChildren(...log.map((entry) => {
      const tr = element("tr");
      tr.insertCell().textContent = formatMailTime(entry.sent || entry.created);
      tr.insertCell().textContent = entry.sender;
      tr.insertCell().textContent = entry.subject;
      tr.insertCell().textContent = entry.filename || "—";
      const result = tr.insertCell();
      result.textContent = mailResultText(entry);
      result.className = "mail-result-" + entry.result;
      return tr;
    }));
    controls();
  }

  function paintPreset() {
    $("mailProviderNote").textContent = presetNote($("mailPreset").value);
    controls();
  }

  function fillSettings(settings) {
    $("mailPreset").value = presetForHost(settings.host);
    $("mailHost").value = settings.host || "";
    $("mailPort").value = settings.port || 993;
    $("mailUser").value = settings.username || "";
    $("mailFolder").value = settings.folder || "INBOX";
    $("mailInterval").value = settings.interval_minutes || 10;
    $("mailLookback").value = settings.lookback_days || 30;
    $("mailEnabled").checked = !!settings.enabled;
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
      host: $("mailHost").value,
      port: $("mailPort").value,
      username: $("mailUser").value,
      password: $("mailPassword").value,
      folder: $("mailFolder").value,
      enabled: $("mailEnabled").checked,
      interval_minutes: $("mailInterval").value,
      lookback_days: $("mailLookback").value,
    });
  }

  async function loadStatus() {
    if (!active) return;
    try {
      status = await api("/api/mail/status");
      if (active) paintStatus();
    } catch (error) {
      $("mailMessage").textContent = error.message;
    }
  }

  async function loadSettings() {
    if (!admin || !active) return;
    try {
      fillSettings(await api("/api/mail/settings"));
      loaded = true;
    } catch (error) {
      $("mailFormMessage").textContent = error.message;
    }
  }

  async function run(task) {
    if (busy) return;
    busy = true;
    controls();
    try { await task(); }
    finally { busy = false; controls(); }
  }

  $("mailPreset").onchange = () => {
    const preset = MAIL_PRESETS.find((item) => item.key === $("mailPreset").value);
    if (preset?.host) {
      $("mailHost").value = preset.host;
      $("mailPort").value = preset.port;
    }
    paintPreset();
  };
  $("mailTest").onclick = () => run(async () => {
    $("mailFormMessage").textContent = t("connectingToMailbox");
    try {
      const result = await post("/api/mail/test", formValues());
      $("mailFormMessage").textContent = t("connectedContainsMessage", result.folder, result.messages);
    } catch (error) {
      $("mailFormMessage").textContent = error.message;
    }
  });
  $("mailForm").onsubmit = (event) => {
    event.preventDefault();
    run(async () => {
      try {
        fillSettings(await put("/api/mail/settings", formValues()));
        $("mailFormMessage").textContent = t("savedNotice");
        await loadStatus();
      } catch (error) {
        $("mailFormMessage").textContent = error.message;
      }
    });
  };
  $("mailSync").onclick = () => run(async () => {
    $("mailMessage").textContent = t("fetchingMessages");
    $("mailInbox").hidden = true;
    try {
      const result = await post("/api/mail/sync", {});
      $("mailMessage").textContent = syncSummary(result);
      $("mailInbox").hidden = !(result.imported > 0);
      await refresh();
    } catch (error) {
      $("mailMessage").textContent = error.message;
    }
    await loadStatus();
  });

  return {
    setAdmin(value) {
      admin = !!value;
      $("mailSettings").hidden = !admin;
      loaded = false;
      if (active) loadSettings();
    },
    setActive(value) {
      if (active === value) return;
      active = value;
      clearInterval(timer);
      if (active) {
        $("mailSettings").hidden = !admin;
        loadStatus();
        if (!loaded) loadSettings();
        timer = setInterval(() => { if (!document.hidden && !busy) loadStatus(); }, 15000);
      }
    },
  };
}
