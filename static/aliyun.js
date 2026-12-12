import { monthLabel } from "./monthly.js?v=20261212-languages";
import { t } from "./i18n.js";
export function initAliyun({ $, element, api, post, refresh, openReview }) {
  const picks = new Map();
  let data = { state: "closed", page: 1, rows: [], next: false };
  let active = false, busy = false, timer, sequence = 0, rowVersion = "";
  let month = "", pending = 0, checkingLogin = false;

  function pick(row, checked) {
    if (checked) picks.set(row.id, { id: row.id, page: row.page || data.page, record_only: !row.pdf });
    else picks.delete(row.id);
  }

  function controls() {
    const eligible = data.rows.filter(row => row.id && !row.imported);
    const pagePicks = eligible.filter(row => picks.has(row.id)).length;
    const connected = data.state === "records";
    $("aliyunAll").disabled = busy || !eligible.length;
    $("aliyunAll").checked = eligible.length > 0 && pagePicks === eligible.length;
    $("aliyunAll").indeterminate = pagePicks > 0 && pagePicks < eligible.length;
    $("aliyunImport").disabled = busy || !connected || !picks.size;
    $("aliyunStage").disabled = busy || !connected || !picks.size || [...picks.values()].some(item => item.record_only);
    $("aliyunImport").textContent = picks.size ? t("importSelectedCount", picks.size) : t("importSelected");
    $("aliyunSelection").textContent = t("selected", picks.size);
    $("aliyunOpen").disabled = busy;
    $("aliyunSearch").disabled = busy;
    $("aliyunClear").hidden = !month;
    $("aliyunClear").disabled = busy;
    $("aliyunPrev").parentElement.hidden = !!month;
    $("aliyunRefresh").disabled = busy || !connected;
    $("aliyunPrev").disabled = busy || !connected || data.page <= 1;
    $("aliyunNext").disabled = busy || !connected || !data.next;
    for (const check of $("aliyunRows").querySelectorAll("input")) {
      check.checked = picks.has(check.value);
      check.disabled = busy || !check.dataset.eligible;
      check.closest("tr").classList.toggle("picked", check.checked);
    }
  }

  function render() {
    const connected = data.state === "records";
    const titles = {
      closed: t("alibabaCloudDisconnected"),
      signin: t("waitingForAlibabaCloudSignIn"),
      waiting: t("waitingForAlibabaCloudInvoices"),
      records: t("noIssuedInvoicesOnThisPage"),
    };
    const hints = {
      closed: t("selectConnectToAlibabaCloudTo"),
      signin: t("finishSigningInInTheAlibaba"),
      waiting: t("theInvoiceListHasnTLoaded"),
      records: t("refreshTheListOrSwitchPages"),
    };
    const scope = month ? monthLabel(month) : t("thisPage");
    $("aliyunStatus").textContent = connected ? t("invoiceRecord", scope, data.rows.length) +
      (data.unknown_dates ? t("excludedFromThisMonthDueTo", data.unknown_dates) : "") : t("sourceAlibabaCloudBillingAndCost");
    $("aliyunOpen").textContent = connected ? t("reconnectToAlibabaCloud") : data.state === "signin" ? t("showSignInWindow") : data.state === "waiting" ? t("retry") : t("connectToAlibabaCloud");
    $("aliyunEmpty").hidden = data.rows.length > 0;
    $("aliyunKeyHelp").hidden = connected;
    $("aliyunEmptyTitle").textContent = titles[data.state];
    $("aliyunHint").textContent = hints[data.state];
    $("aliyunFoot").hidden = !connected;
    $("aliyunPage").textContent = t("page", data.page);
    $("aliyunAttachmentHint").hidden = !data.rows.some(row => row.id && !row.pdf && !row.imported);
    const version = JSON.stringify([data.page, data.rows]);
    if (version !== rowVersion) {
      rowVersion = version;
      $("aliyunRows").replaceChildren(...data.rows.map(row => {
        const tr = element("tr"), cell = element("td"), check = element("input");
        cell.className = "check-cell";
        check.type = "checkbox";
        check.value = row.id || "";
        check.setAttribute("aria-label", t("selectInvoice", row.number || row.ref || t("identityUnconfirmed")));
        if (row.id && !row.imported) check.dataset.eligible = "true";
        if (row.imported) check.title = t("alreadyImportedViewTheDocumentIn");
        check.onchange = () => { pick(row, check.checked); controls(); };
        cell.append(check);
        const identity = element("td", row.number || row.ref || "—");
        identity.className = "invoice-number";
        const amount = element("td", row.amount || "—");
        amount.className = "num";
        const attachment = element("td");
        if (row.imported) {
          const view = element("button", t("importedView"));
          view.type = "button";
          view.className = "imported-document";
          view.setAttribute("aria-label", t("viewImportedInvoice", row.number || row.ref));
          view.onclick = () => openReview(row.imported);
          attachment.append(view);
        } else {
          attachment.textContent = !row.id ? t("unavailable") : row.pdf ? t("originalPdf") : t("recordOnly");
        }
        tr.append(cell, identity, element("td", row.date || "—"), element("td", row.buyer || "—"),
          amount, element("td", row.status || "—"), attachment);
        return tr;
      }));
    }
    controls();
  }

  async function load() {
    if (!active) return;
    const request = ++sequence;
    pending++;
    try {
      const result = await api("/api/aliyun/invoices" + (month ? "?month=" + encodeURIComponent(month) : ""));
      if (request !== sequence || !active) return;
      data = result;
      if (["closed", "signin"].includes(data.state)) picks.clear();
      if (data.state === "records") {
        const eligible = new Map(data.rows.filter(row => row.id && !row.imported).map(row => [row.id, row]));
        for (const [id, item] of picks) {
          if (!month && item.page !== data.page) continue;
          const row = eligible.get(id);
          if (!row || item.record_only !== !row.pdf) picks.delete(id);
        }
      }
      render();
    } catch (err) {
      if (request !== sequence || !active) return;
      data = { state: "waiting", page: 1, rows: [], next: false };
      render();
      $("aliyunEmptyTitle").textContent = t("unableToReadInvoices");
      $("aliyunHint").textContent = err.message;
    } finally {
      pending--;
    }
  }

  async function action(run, message) {
    if (busy) return;
    busy = true;
    sequence++;
    $("aliyunMessage").textContent = message;
    $("aliyunInbox").hidden = true;
    controls();
    try {
      await run();
    } catch (e) {
      $("aliyunMessage").textContent = e.message;
    } finally {
      await load();
      if ($("aliyunMessage").textContent === message) $("aliyunMessage").textContent = "";
      busy = false;
      controls();
    }
  }

  $("aliyunAll").onchange = () => {
    const checked = $("aliyunAll").checked;
    data.rows.filter(row => row.id && !row.imported).forEach(row => pick(row, checked));
    controls();
  };
  $("aliyunOpen").onclick = () => action(() => post("/api/aliyun/open", {resume:data.state === "signin"}), t("readingInvoiceRecordsViaAgentBrowser"));
  $("aliyunQuery").onsubmit = e => {
    e.preventDefault();
    action(async () => {
      const result = await post("/api/aliyun/query", {text:$("aliyunInstruction").value.trim()});
      if (data.state === "closed") await post("/api/aliyun/open", {});
      month = result.month;
      picks.clear();
      $("aliyunEmptyTitle").textContent = t("checkingIssueDatesOnEachPage");
    }, t("localQwenIsIdentifyingTheMonth"));
  };
  $("aliyunClear").onclick = () => action(async () => { month = ""; picks.clear(); $("aliyunInstruction").value = ""; }, t("loadingInvoiceList"));
  function go(page) {
    return action(() => post("/api/aliyun/page", { page }), t("readingInvoices"));
  }
  $("aliyunRefresh").onclick = () => month ? action(async () => {}, t("checkingIssueDates")) : go(data.page);
  $("aliyunNext").onclick = () => go(data.page + 1);
  $("aliyunPrev").onclick = () => go(data.page - 1);
  function transfer(destination) { return action(async () => {
    const selected = [...picks.values()], errors = [];
    let pdfs = 0, records = 0, duplicates = 0, staged = 0, alreadyStaged = 0, outside = 0;
    for (let i = 0; i < selected.length; i += 100) {
      let results;
      try {
        results = await post("/api/aliyun/import", {selected: selected.slice(i, i + 100), destination});
      } catch (err) {
        errors.push(err.message);
        break;
      }
      for (const result of results) {
        if (result.result === "error") { errors.push(result.message); continue; }
        picks.delete(result.id);
        if (result.result === "staged") staged++;
        else if (result.result === "already_staged") alreadyStaged++;
        else if (result.result === "duplicate") duplicates++;
        else if (result.result === "out_of_scope") outside++;
        else if (result.attachment === "pdf") pdfs++;
        else records++;
      }
    }
    const parts = [];
    if (staged) parts.push(t("exportedPdfToTheIntakeFolder", staged));
    if (alreadyStaged) parts.push(t("alreadyInTheIntakeFolder", alreadyStaged));
    if (pdfs) parts.push(t("importedOriginalPdf", pdfs));
    if (records) parts.push(t("savedInvoiceRecordWithScreenshots", records));
    if (duplicates) parts.push(t("alreadyInBilldesk", duplicates));
    if (outside) parts.push(t("importedOutsideYourAccessScope", outside));
    if (errors.length) parts.push(...new Set(errors));
    $("aliyunMessage").textContent = parts.join(t("sentenceBreak"));
    $("aliyunInbox").hidden = !(pdfs || records || duplicates);
    if (pdfs || records || duplicates) await refresh();
  }, destination === "folder" ? t("exportingSelectedOriginals") : t("importingSelectedInvoices")); }
  $("aliyunImport").onclick = () => transfer("ledger");
  $("aliyunStage").onclick = () => transfer("folder");

  const poll = async () => {
    if (!active || document.hidden) return;
    if (pending && month) {
      try {
        const stage = await api("/api/aliyun/progress");
        if (pending && stage && active) $("aliyunStatus").textContent = stage.pages
          ? t("verifyingIssueDatesPageOf", stage.page, stage.pages)
          : t("verifyingIssueDatesPage", stage.page);
      } catch { /* The list request reports connection errors. */ }
    } else if (!busy && !pending && !checkingLogin && data.state === "signin") {
      const request = sequence;
      checkingLogin = true;
      try {
        const session = await api("/api/aliyun/session");
        if (active && !busy && !pending && request === sequence && ["ready", "closed"].includes(session.state)) {
          await load();
        }
      } catch { /* A subsequent state check can recover a transient connection failure. */ }
      finally { checkingLogin = false; }
    }
  };
  document.addEventListener("visibilitychange", poll);
  window.addEventListener("focus", poll);
  return {
    setActive(value) {
      if (active === value) return;
      active = value;
      clearInterval(timer);
      sequence++;
      if (active) {
        load();
        timer = setInterval(poll, 3500);
      }
    },
  };
}
