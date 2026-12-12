import { t } from "./i18n.js";
export function initIntake({ $, element, api, post, refresh }) {
  const selected = new Set();
  const labels = {pending: t("pendingImport"), imported: t("importedStatus"), metadata: t("billingPeriodsAvailable"), conflict: t("checkDetails")};
  const eligible = row => row.status === "pending" || row.status === "metadata";
  let active = false, busy = false, loading = false, timer, version = "", rows = [];

  function controls() {
    const available = rows.filter(eligible);
    $("intakeAll").disabled = busy || !available.length;
    $("intakeAll").checked = available.length > 0 && selected.size === available.length;
    $("intakeAll").indeterminate = selected.size > 0 && selected.size < available.length;
    $("intakeImport").disabled = busy || !selected.size;
    $("intakeImport").textContent = selected.size ? t("importSelectedCount", selected.size) : t("importSelected");
    $("intakeRefresh").disabled = busy;
    for (const box of $("intakeRows").querySelectorAll("input")) {
      box.checked = selected.has(box.value);
      box.disabled = busy || box.dataset.eligible !== "true";
    }
  }

  async function load() {
    if (loading || !active) return;
    loading = true;
    try {
      const data = await api("/api/intake");
      if (!active) return;
      $("intakePath").textContent = data.path;
      $("intakeWarnings").textContent = data.warnings.join("\n");
      const next = JSON.stringify(data.rows);
      if (next !== version) {
        version = next;
        rows = data.rows;
        const eligibleIds = new Set(rows.filter(eligible).map(row => row.id));
        for (const id of selected) if (!eligibleIds.has(id)) selected.delete(id);
        $("intakeEmpty").hidden = rows.length > 0;
        $("intakeRows").replaceChildren(...rows.map(row => {
          const tr = element("tr"), box = element("input");
          box.type = "checkbox";
          box.value = row.id;
          box.dataset.eligible = String(eligible(row));
          box.setAttribute("aria-label", t("selectInvoice", row.number));
          box.onchange = () => {
            if (box.checked) selected.add(row.id); else selected.delete(row.id);
            controls();
          };
          tr.insertCell().append(box);
          const title = tr.insertCell();
          title.append(element("strong", row.number), element("small", row.seller));
          tr.insertCell().textContent = row.date;
          const amount = tr.insertCell();
          amount.className = "num";
          amount.textContent = row.amount;
          const periods = Object.entries(row.periods);
          const cell = tr.insertCell();
          if (!periods.length) cell.textContent = t("unconfirmed");
          for (const [month, value] of periods) cell.append(element("div", month + "　" + value));
          tr.insertCell().textContent = labels[row.status];
          return tr;
        }));
      }
      controls();
    } catch (error) {
      $("intakeWarnings").textContent = error.message;
    } finally { loading = false; }
  }

  $("intakeAll").onchange = () => {
    selected.clear();
    if ($("intakeAll").checked) rows.filter(eligible).forEach(row => selected.add(row.id));
    controls();
  };
  $("intakeRefresh").onclick = load;
  $("intakeOpen").onclick = async () => {
    try { await post("/api/intake/open", {}); }
    catch (error) { $("intakeMessage").textContent = error.message; }
  };
  $("intakeCopy").onclick = async () => {
    try {
      await navigator.clipboard.writeText($("intakePath").textContent);
      $("intakeMessage").textContent = t("intakeFolderPathCopied");
    } catch { $("intakeMessage").textContent = t("selectThePathAboveToCopy"); }
  };
  const outcomeLabels = {imported: t("importedStatus"), duplicate: t("duplicateStatus"), metadata: t("billingPeriodsAdded"),
    out_of_scope: t("importOutOfScope"), error: t("failedStatus")};
  let failedIds = [];
  let intakeOutcomes = [];

  function showOutcomes(results, keepSuccesses) {
    const fresh = results.map(row => {
      const label = outcomeLabels[row.result] || t("failedStatus");
      const name = row.name || row.id;
      const detail = row.result === "error" && row.message ? t("detailSuffix", row.message) : "";
      return {id: row.id, result: row.result, text: name + "　" + label + detail};
    });
    const shown = keepSuccesses
      ? [...intakeOutcomes.filter(item => item.result !== "error"), ...fresh]
      : fresh;
    intakeOutcomes = shown;
    failedIds = shown.filter(item => item.result === "error").map(item => item.id);
    $("intakeOutcomes").textContent = shown.map(item => item.text).join("\n");
    $("intakeRetry").hidden = !failedIds.length;
  }

  async function importIds(ids, keepSuccesses = false) {
    if (!ids.length || busy) return;
    busy = true;
    controls();
    const results = [];
    $("intakeMessage").textContent = t("checkingSelectedOriginals");
    try {
      for (let start = 0; start < ids.length; start += 100) {
        const batch = await post("/api/intake/import", {selected: ids.slice(start, start + 100)});
        results.push(...batch);
        for (const result of batch) if (result.result !== "error") selected.delete(result.id);
      }
      const count = kind => results.filter(row => row.result === kind).length;
      const messages = [];
      if (count("imported")) messages.push(t("addedForReview", count("imported")));
      if (count("duplicate")) messages.push(t("duplicateInvoices", count("duplicate")));
      if (count("metadata")) messages.push(t("periodsUpdatedCount", count("metadata")));
      if (count("out_of_scope")) messages.push(t("outOfScopeCount", count("out_of_scope")));
      if (count("error")) messages.push(t("failedInvoices", count("error")));
      $("intakeMessage").textContent = messages.join(t("sentenceBreak"));
      showOutcomes(results, keepSuccesses);
      $("intakeInbox").hidden = !results.some(r => r.doc);
      await refresh();
    } catch (error) { $("intakeMessage").textContent = error.message; }
    finally { busy = false; await load(); controls(); }
  }

  $("intakeImport").onclick = () => importIds([...selected]);
  $("intakeRetry").onclick = () => importIds(failedIds, true);
  return {setActive(value) {
    if (active === value) return;
    active = value;
    clearInterval(timer);
    if (active) {
      load();
      timer = setInterval(() => { if (!document.hidden && !busy) load(); }, 5000);
    }
  }};
}
