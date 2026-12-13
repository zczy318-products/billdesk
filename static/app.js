import { categoryLabel, classificationReason, initLanguage, invoiceKindLabel, invoiceKindValues, locale, originLabel, serverMessage, t } from "./i18n.js";
import { initRuleCenter } from "./rule_center.js";
import { initBackups } from "./backups.js";
import { initAiSettings, AI_FILLABLE, applyFill, blankKeys, fillMessage, showAnalysis } from "./ai.js?v=20261213-intake";
import { initAuth, parseInviteHash } from "./auth.js?v=20261212-languages";
import { initMembers } from "./members.js?v=20261212-languages";
import { initOdoo } from "./odoo.js?v=20261212-languages";
import { initOverview } from "./overview.js?v=20261212-languages";
import { initSources } from "./sources.js?v=20261213-intake";
import { expenseKinds, suggestedOwner, directionFor,
  activeFilters,
  appendClientHint,
  applyLedgerFields,
  attributionView,
  categoryChoices,
  categoryOptions,
  classificationOf,
  clientById,
  clientDraft,
  clientFilterEntries,
  clientHintValue,
  clientInvoiceCounts,
  clientInvoices,
  clientLabel,
  distinctValues,
  exportPath,
  fieldText,
  ledgerMeta,
  matchesFilters,
  mergeClient,
  normalizeClients,
  rememberRuleRequest,
  reviewDecision,
  sortedClients,
  activeClients,
  catalogOrder,
  normalizeQueue,
  queueChips,
  queueIds,
  nextQueued,
  ROLE_LABELS,
  defaultChecked,
  assignRequest,
  assignSummary,
  tagChoices,
} from "./clients.js?v=20261212-languages";
import {
  monthLabel,
  monthlyBasis,
  monthlyExportPath,
  monthlyFilename,
  normalizeMonths,
  pickMonth,
} from "./monthly.js?v=20261212-languages";

import { initAppearance } from "./appearance.js?v=20261213-appearance";

initLanguage(document);
for (const option of document.querySelectorAll("#filterCategory option[value]:not([value=''])")) {
  option.textContent = categoryLabel(option.value);
}
const $ = (id) => document.getElementById(id);
const categories = categoryOptions("");
const invoiceKinds = ["", ...invoiceKindValues];
const labels = {
  document_type: t("documentType"),
  number: t("documentNumber"),
  supplier: t("supplier"),
  supplier_tax_id: t("supplierTaxId"),
  buyer: t("buyer"),
  buyer_tax_id: t("buyerTaxId"),
  date: t("documentDate"),
  client_id: t("assignedCompany"),
  expense_kind: t("expenseOwnership"),
  advanced_by: t("paidUpfrontBy"),
  direction: t("purchaseOrSale"),
  invoice_kind: t("invoiceType"),
  category: t("expenseCategory"),
  tags: t("projectTags"),
  item: t("goodsOrServices"),
  currency: t("currency"),
  subtotal: t("subtotalExclTax"),
  tax: t("tax"),
  total: t("invoiceTotalInclTax"),
  paid: t("amountPaid"),
  balance: t("outstandingBalance"),
};
const moneyKeys = ["subtotal", "tax", "total", "paid", "balance"];
const typeNames = {invoice: t("invoice"), receipt: t("receipt"), credit_note: t("creditNoteRedLetterInvoice"), quote: t("quote"), proforma: t("proFormaInvoice"), unsupported: t("unsupportedDocument")};
function grossEvidence(doc) {
  const lines = (doc.raw || "").replace(/>\s*</g, ">\n<").split(/\r?\n/);
  const label = /价税合计|含税总额|发票总额|^\s*(?:invoice total|grand total|total)\s*[:： ]|<(?:cbc:)?TaxInclusiveAmount\b|<TotalTax-includedAmount>/i;
  return lines.filter(line => label.test(line) && /\d/.test(line)).slice(0, 4);
}
// Active ISO 4217 alphabetic codes. Aliases such as RMB are not codes.
const ISO_CURRENCIES = new Set(
  `AED AFN ALL AMD ANG AOA ARS AUD AWG AZN
BAM BBD BDT BGN BHD BIF BMD BND BOB BOV BRL BSD BTN BWP BYN BZD
CAD CDF CHE CHF CHW CLF CLP CNY COP COU CRC CUP CVE CZK
DJF DKK DOP DZD
EGP ERN ETB EUR
FJD FKP
GBP GEL GHS GIP GMD GNF GTQ GYD
HKD HNL HTG HUF
IDR ILS INR IQD IRR ISK
JMD JOD JPY
KES KGS KHR KMF KPW KRW KWD KYD KZT
LAK LBP LKR LRD LSL LYD
MAD MDL MGA MKD MMK MNT MOP MRU MUR MVR MWK MXN MXV MYR MZN
NAD NGN NIO NOK NPR NZD
OMR
PAB PEN PGK PHP PKR PLN PYG
QAR
RON RSD RUB RWF
SAR SBD SCR SDG SEK SGD SHP SLE SOS SRD SSP STN SVC SYP SZL
THB TJS TMT TND TOP TRY TTD TWD TZS
UAH UGX USD USN UYI UYU UYW UZS
VED VES VND VUV
WST
XAF XAG XAU XBA XBB XBC XBD XCD XDR XOF XPD XPF XPT XSU XTS XUA XXX
YER
ZAR ZMW ZWG ZWL`.split(/\s+/),
);
const statusNames = {
  processing: t("processing"),
  review: t("awaitingReview"),
  failed: t("needsManualAttention"),
  mismatch: t("originalFileConflict"),
  approved: t("reviewed"),
};
const state = {
  auth: null,
  rows: [],
  clients: [],
  clientHint: "",
  view: null,
  selected: null,
  tab: "original",
  invitation: null,
  queue: [],
  queueKind: "",
  discover: null,
  monthly: { key: "", months: normalizeMonths(null), month: "", basis: "invoice_date" },
};
let listRequest = 0,
  detailRequest = 0,
  clientsRequest = 0,
  toastTimer,
  pollTimer = null,
  busy = false,
  importing = false,
  clientSaving = false,
  authRedirecting = false,
  openClientId = "",
  editClientId = "",
  queueRequest = 0,
  discoverOpen = "";
const discoverChecked = new Map();
const isAdmin = () => state.auth?.user?.role === "admin";
const element = (tag, value) => {
  const node = document.createElement(tag);
  if (value !== undefined) node.textContent = value;
  return node;
};
function toast(message) {
  $("toast").textContent = message;
  $("toast").hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => ($("toast").hidden = true), 4300);
}
async function api(path, options = {}) {
  const { skipAuthReset = false, ...fetchOptions } = options;
  let r;
  try {
    r = await fetch(path, { cache: "no-store", ...fetchOptions, headers: { ...fetchOptions.headers, "Accept-Language": locale } });
  } catch {
    throw Error(t("couldnTConnectToTheDesktop"));
  }
  const data = await r.json().catch(() => ({}));
  if (!r.ok) {
    const e = Error(
      typeof data.detail === "string"
        ? serverMessage(data.detail)
        : t("requestFailed", r.status),
    );
    e.status = r.status;
    const skipReset = typeof skipAuthReset === "function" ? skipAuthReset() : skipAuthReset;
    if (r.status === 401 && !skipReset && state.auth) {
      handleUnauthorized(t("yourSessionExpiredOrYourAccount"));
    }
    throw e;
  }
  return data;
}
const post = (path, data, options = {}) =>
  api(path, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(data),
    ...options,
  });
const patch = (path, data) =>
  api(path, { method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify(data) });
function sessionKey() {
  const user = state.auth?.user;
  if (!user) return "";
  return String(user.id ?? user.email ?? "") + "\0" + String(state.auth.workspace?.domain || "");
}
const ruleCenter = initRuleCenter({
  $, element, api, post, patch, refresh, toast, categories, invoiceKinds,
  clients: () => activeClients(state.clients).map((client) => [String(client.id), clientLabel(client)]),
});
const odoo = initOdoo({
  api,
  post,
  isActive: () => !!state.auth,
  sessionKey,
});
let odooSync = 0;
let odooPaintKey = "";
function approvedIds(rows) {
  const ids = [];
  const seen = new Set();
  for (const row of rows || []) {
    if (row.status !== "approved" || seen.has(row.id)) continue;
    seen.add(row.id);
    ids.push(row.id);
  }
  return ids;
}
function invalidateOdoo() {
  odooSync++;
  odooPaintKey = "";
  odoo.reset();
}
function findDoc(id) {
  return state.rows.find((row) => row.id === id) || (state.selected?.id === id ? state.selected : null);
}
function paintOdooPanel() {
  const panel = $("odooPanel");
  if (!panel) return;
  const doc = state.selected;
  const open = !!($("reviewDialog").open && doc && doc.status === "approved");
  panel.hidden = !open;
  if (!open) return;
  const status = odoo.statusOf(doc.id);
  const sending = odoo.isSending(doc.id);
  const button = $("odooSend");
  const actionable = odoo.canSend(doc, status);
  button.hidden = !sending && !actionable && !!status;
  button.disabled = sending || !actionable;
  button.textContent = odoo.actionLabel(status);
  button.setAttribute("aria-busy", sending ? "true" : "false");
  const draft = $("odooDraft");
  draft.textContent = odoo.draftLabel(status);
  draft.hidden = !draft.textContent;
  const detail = $("odooDetail");
  detail.textContent = odoo.message(status, sending);
  detail.classList.toggle("bad", !sending && !!status && (status.state === "failed" || status.state === "uncertain"));
}
function renderOdooSurface() {
  if (state.view === "approved") render();
  paintOdooPanel();
  odooPaintKey = odoo.viewKey(approvedIds(state.rows));
}
async function syncOdoo(rows) {
  const generation = odoo.generation();
  const sync = ++odooSync;
  const ids = approvedIds(rows);
  await odoo.load(ids);
  if (sync !== odooSync || generation !== odoo.generation() || !state.auth) return;
  const key = odoo.viewKey(ids);
  const changed = key !== odooPaintKey;
  odooPaintKey = key;
  if (changed && state.view === "approved") render();
  paintOdooPanel();
}
async function sendToOdoo(id) {
  const doc = findDoc(id);
  if (!state.auth || !doc || doc.status !== "approved") return;
  if (odoo.isSending(id) || !odoo.canSend(doc, odoo.statusOf(id))) return;
  const generation = odoo.generation();
  const key = sessionKey();
  const pending = odoo.send(id);
  renderOdooSurface();
  const row = await pending;
  if (!row || generation !== odoo.generation() || sessionKey() !== key || !state.auth) return;
  renderOdooSurface();
  const text = odoo.summary(row, false);
  if (text) toast(text);
}
function cents(value) {
  if (!/^\d{1,12}(\.\d{1,2})?$/.test(value || "")) return null;
  const [a, b = ""] = value.split(".");
  return BigInt(a) * 100n + BigInt(b.padEnd(2, "0"));
}
function formatted(value) {
  return (
    (value / 100n).toLocaleString("en-US") +
    "." +
    (value % 100n).toString().padStart(2, "0")
  );
}
function hasOwnCurrency(fields) {
  return !!fields && Object.prototype.hasOwnProperty.call(fields, "currency");
}
function statedCurrency(fields) {
  if (!hasOwnCurrency(fields)) return "CNY";
  return String(fields.currency ?? "").trim();
}
function originalCurrency(fields) {
  const stated = statedCurrency(fields);
  if (!stated) return "";
  return /^[A-Za-z]{3}$/.test(stated) ? stated.toUpperCase() : stated;
}
function isoCurrency(fields) {
  if (!hasOwnCurrency(fields)) return "CNY";
  const code = originalCurrency(fields);
  return ISO_CURRENCIES.has(code) ? code : "";
}
function classifyFile(kind, name) {
  const mime = String(kind || "").toLowerCase();
  const file = String(name || "").toLowerCase();
  if (file.endsWith(".ofd") || mime.includes("ofd")) return "ofd";
  if (file.endsWith(".xml") || mime.includes("xml")) return "xml";
  if (mime === "application/pdf" || file.endsWith(".pdf")) return "pdf";
  if (mime.startsWith("image/") || /\.(png|jpe?g|webp|gif)$/.test(file)) return "image";
  return "file";
}
function fileTypeLabel(doc) {
  const kind = classifyFile(doc.kind || "", doc.name || "");
  if (kind === "pdf") return "PDF";
  if (kind === "xml") return "XML";
  if (kind === "ofd") return "OFD";
  if (kind === "image" || !doc.kind || String(doc.kind).startsWith("image/")) return t("image");
  return t("file");
}
function fillAmount(cell, fields) {
  const value = cents(fields.total);
  if (value === null) {
    cell.textContent = "—";
    return;
  }
  const code = element("span", originalCurrency(fields) || t("unspecified"));
  code.className = "amount-code";
  cell.append(code, element("span", formatted(value)));
}
function fillLedgerSum(rows) {
  const done = rows.filter((d) => d.status === "approved");
  const sum = $("sum");
  sum.classList.remove("currency-totals");
  const legacyOnly = done.every((d) => isoCurrency(d.fields) === "CNY");
  if (legacyOnly) {
    const total = done.reduce((s, d) => s + (cents(d.fields.total) ?? 0n), 0n);
    sum.textContent = "¥ " + formatted(total);
    return;
  }
  const groups = new Map();
  const unlabeled = [];
  for (const d of done) {
    const value = cents(d.fields.total);
    if (value === null) continue;
    const code = isoCurrency(d.fields);
    if (!code) unlabeled.push(value);
    else groups.set(code, (groups.get(code) || 0n) + value);
  }
  sum.classList.add("currency-totals");
  sum.replaceChildren();
  const codes = [...groups.keys()].sort((a, b) =>
    a === "CNY" ? -1 : b === "CNY" ? 1 : a.localeCompare(b),
  );
  for (const code of codes) {
    const text = code === "CNY" ? "¥ " + formatted(groups.get(code)) : code + " " + formatted(groups.get(code));
    sum.append(element("span", text));
  }
  if (unlabeled.length === 1) {
    sum.append(element("span", formatted(unlabeled[0])));
    const note = element("small", t("currencyUnspecifiedExcludedFromOtherTotals"));
    note.className = "currency-note";
    sum.append(note);
  } else if (unlabeled.length > 1) {
    const note = element("small", t("excludedFromTotalsDueToUnspecified", unlabeled.length));
    note.className = "currency-note";
    sum.append(note);
  }
  if (!sum.childElementCount) sum.textContent = "—";
}
function drawReceipt() {
  const ctx = document.querySelector("canvas").getContext("2d");
  ctx.scale(2, 2);
  ctx.lineWidth = 1.5;
  ctx.strokeStyle = "#141414";
  ctx.fillStyle = "#e8590c";
  ctx.fillRect(54, 11, 70, 71);
  function outline(points, fill) {
    ctx.beginPath();
    points.forEach(([x, y], i) => (i ? ctx.lineTo(x, y) : ctx.moveTo(x, y)));
    ctx.closePath();
    ctx.fillStyle = fill;
    ctx.fill();
    ctx.stroke();
  }
  function line(x, y, a, b) {
    ctx.beginPath();
    ctx.moveTo(x, y);
    ctx.lineTo(a, b);
    ctx.stroke();
  }
  outline(
    [
      [43, 26],
      [108, 19],
      [116, 95],
      [51, 104],
    ],
    "#f3f3f1",
  );
  outline(
    [
      [26, 15],
      [88, 15],
      [99, 26],
      [99, 98],
      [93, 93],
      [87, 98],
      [81, 93],
      [75, 98],
      [69, 93],
      [63, 98],
      [57, 93],
      [51, 98],
      [45, 93],
      [39, 98],
      [33, 93],
      [26, 98],
    ],
    "#fff",
  );
  line(88, 15, 88, 26);
  line(88, 26, 99, 26);
  line(37, 30, 63, 30);
  line(37, 36, 54, 36);
  line(36, 44, 88, 44);
  for (const y of [52, 60, 68]) {
    line(37, y, 61, y);
    line(75, y, 87, y);
  }
  line(36, 76, 88, 76);
  line(65, 84, 87, 84);
  line(12, 105, 132, 105);
}
function readDimensionFilters() {
  return activeFilters({
    client_id: $("filterClient")?.value || "",
    invoice_kind: $("filterKind")?.value || "",
    direction: $("filterDirection")?.value || "",
    category: $("filterCategory")?.value || "",
    tag: $("filterTag")?.value || "",
  });
}
function fillSelect(select, pairs) {
  if (!select) return;
  const previous = select.value;
  select.replaceChildren();
  for (const [value, label] of pairs) {
    const option = element("option", label);
    option.value = value;
    select.append(option);
  }
  select.value = [...select.options].some((option) => option.value === previous) ? previous : "";
}
function updateLedgerFilterChoices() {
  fillSelect($("filterClient"), clientFilterEntries(state.clients, state.rows));
  fillSelect(
    $("filterKind"),
    [["", t("allTypes")], ...distinctValues(state.rows, (doc) => doc.fields?.invoice_kind).map((value) => [value, invoiceKindLabel(value)])],
  );
  fillSelect(
    $("filterCategory"),
    [["", t("allCategories")], ...categoryChoices(state.rows).map((value) => [value, categoryLabel(value)])],
  );
  fillSelect(
    $("filterTag"),
    [["", t("allTags")], ...tagChoices(state.rows).map((value) => [value, value])],
  );
}
function resetDimensionFilters() {
  for (const id of ["filterClient", "filterKind", "filterDirection", "filterCategory", "filterTag"]) {
    const node = $(id);
    if (node) node.value = "";
  }
}
function paintClientHintStatus() {
  const status = $("clientHintStatus");
  if (!status) return;
  const client = clientById(state.clients, state.clientHint);
  if (!state.clients.length) {
    status.textContent = t("unconfiguredCompaniesHint");
    return;
  }
  status.textContent = client
    ? t("importHintConfirmManuallyIfThe", clientLabel(client))
    : t("noCompanySpecifiedForThisBatch");
}
function paintClientHint() {
  const select = $("clientHint");
  if (!select) return;
  state.clientHint = clientHintValue(state.clientHint, activeClients(state.clients));
  const options = [element("option", t("noCompanySpecified"))];
  options[0].value = "";
  for (const client of activeClients(state.clients)) {
    const option = element("option", clientLabel(client));
    option.value = String(client.id);
    options.push(option);
  }
  select.replaceChildren(...options);
  select.value = state.clientHint;
  paintClientHintStatus();
}
function paintClients() {
  const picker = $("defaultCompany");
  picker.replaceChildren(new Option(t("noDefaultCompany"), ""));
  for (const client of activeClients(state.clients)) {
    picker.add(new Option(client.name, String(client.id), false, !!client.is_default));
  }
  picker.disabled = picker.options.length === 1;
  picker.onchange = async () => {
    picker.disabled = true;
    try {
      await post("/api/preferences/company", {client_id: Number(picker.value) || null}, {method: "PUT"});
      await loadClients();
      toast(t("defaultCompanyUpdated"));
    } catch (error) {
      paintClients();
      toast(error.message);
    }
  };
  const admin = isAdmin();
  const create = $("clientsCreate");
  if (create) create.hidden = !admin;
  const note = $("clientAdminNote");
  if (note) note.hidden = !state.auth || admin;
  const rows = catalogOrder(state.clients);
  const count = $("clientsCount");
  if (count) count.textContent = t("companyCount", rows.length);
  const body = $("clientRows");
  if (body) {
    const frag = document.createDocumentFragment();
    for (const client of rows) {
      const invoices = clientInvoices(state.rows, client.id);
      const counts = clientInvoiceCounts(invoices);
      const id = String(client.id);
      const open = openClientId === id;
      const name = client.name || "—";
      const tr = element("tr");
      if (open) tr.className = "client-open";
      const nameCell = element("td");
      const toggle = element("button");
      toggle.type = "button";
      toggle.className = "client-name";
      toggle.dataset.clientId = id;
      toggle.setAttribute("aria-expanded", open ? "true" : "false");
      if (open) toggle.setAttribute("aria-controls", "client-invoices-" + id);
      toggle.setAttribute("aria-label", t("documentsForTotal", open ? t("collapse") : t("view"), name, counts.total));
      toggle.append(element("span", name), element("small", t("document", counts.total)));
      if (client.active === false) {
        const off = element("em", t("disabled"));
        off.className = "client-retired";
        toggle.append(off);
        tr.classList.add("client-inactive");
      }
      toggle.onclick = () => {
        openClientId = open ? "" : id;
        paintClients();
        document.querySelector('#clientRows .client-name[data-client-id="' + id + '"]')?.focus();
      };
      nameCell.append(toggle);
      tr.append(nameCell, element("td", client.tax_id || "—"));
      frag.append(tr);
      if (!open) continue;
      const detail = element("tr");
      const cell = element("td");
      cell.colSpan = 2;
      cell.className = "client-invoice-cell";
      cell.id = "client-invoices-" + id;
      const box = element("div");
      box.className = "client-invoices";
      box.setAttribute("role", "region");
      box.setAttribute("aria-label", t("documentsFor", name));
      const summary = element("p", t("totalPendingReviewed", counts.total, counts.pending, counts.approved));
      summary.className = "meta";
      box.append(summary);
      if (admin) box.append(clientActions(client, counts.total));
      if (!invoices.length) {
        box.append(element("p", t("noCompanyDocuments")));
      } else {
        const sheet = element("div");
        sheet.className = "client-invoice-sheet";
        const head = element("div");
        head.className = "client-invoice-head";
        const headVendor = element("span", t("supplier"));
        const headNumber = element("span", t("invoiceNumber"));
        const headAmount = element("span", t("totalInclTax"));
        const headStatus = element("span", t("status"));
        headVendor.className = "client-col-vendor";
        headNumber.className = "client-col-number";
        headAmount.className = "client-col-amount";
        headStatus.className = "client-col-status";
        head.append(headVendor, headNumber, headAmount, headStatus);
        const list = element("ul");
        list.className = "client-invoice-list";
        for (const invoice of invoices) {
          const item = element("li");
          const openDoc = element("button");
          openDoc.type = "button";
          openDoc.className = "client-invoice";
          openDoc.disabled = invoice.status === "processing";
          const vendor = element("span", fieldText(invoice.fields?.supplier) || "—");
          vendor.className = "client-invoice-vendor client-col-vendor";
          const number = element("span", fieldText(invoice.fields?.number) || "—");
          number.className = "client-col-number";
          const money = element("span");
          money.className = "client-invoice-money client-col-amount";
          fillAmount(money, invoice.fields || {});
          const mark = element("span", invoice.mismatch ? t("originalFileConflict") : (statusNames[invoice.status] || t("pending")));
          mark.className = "client-invoice-status client-col-status";
          openDoc.append(vendor, number, money, mark);
          openDoc.onclick = () => openReview(invoice.id);
          item.append(openDoc);
          list.append(item);
        }
        sheet.append(head, list);
        box.append(sheet);
      }
      cell.append(box);
      detail.append(cell);
      frag.append(detail);
    }
    body.replaceChildren(frag);
  }
  const empty = $("clientsEmpty");
  if (empty) empty.hidden = rows.length > 0;
  paintClientHint();
  updateLedgerFilterChoices();
}
function clientActions(client, owned) {
  const id = String(client.id);
  const bar = element("div");
  bar.className = "client-actions";
  if (editClientId === id) {
    const form = element("form");
    form.className = "client-edit";
    const name = element("input");
    name.value = client.name;
    name.maxLength = 80;
    name.setAttribute("aria-label", t("companyName"));
    const tax = element("input");
    tax.value = client.tax_id;
    tax.maxLength = 64;
    tax.placeholder = t("taxIdOptional");
    tax.setAttribute("aria-label", t("taxId"));
    const save = element("button", t("save"));
    save.type = "submit";
    save.className = "primary";
    const cancel = element("button", t("cancel"));
    cancel.type = "button";
    cancel.className = "outline";
    cancel.onclick = () => { editClientId = ""; paintClients(); };
    form.onsubmit = (event) => {
      event.preventDefault();
      const draft = clientDraft(name.value, tax.value);
      if (!draft.ok) return toast(draft.message);
      changeClient(() => patch("/api/clients/" + id, draft.body), t("companyUpdated", draft.body.name), () => { editClientId = ""; });
    };
    form.append(name, tax, save, cancel);
    bar.append(form);
    return bar;
  }
  const button = (label, onclick, disabled = false) => {
    const node = element("button", label);
    node.type = "button";
    node.className = "outline";
    node.disabled = disabled;
    node.onclick = onclick;
    bar.append(node);
    return node;
  };
  button(t("edit"), () => { editClientId = id; paintClients(); });
  if (client.active === false) {
    button(t("enable"), () => changeClient(() => patch("/api/clients/" + id, { active: true }), t("enabled", clientLabel(client))));
  } else {
    button(t("disable"), () => {
      if (!confirm(t("disableNewDocumentsWillNoLonger", clientLabel(client)))) return;
      changeClient(() => patch("/api/clients/" + id, { active: false }), t("disabledCompany", clientLabel(client)));
    });
  }
  const targets = activeClients(state.clients).filter((item) => item.id !== client.id);
  if (targets.length) {
    const pick = element("select");
    pick.setAttribute("aria-label", t("destinationCompany"));
    const blank = element("option", t("mergeInto"));
    blank.value = "";
    pick.append(blank);
    for (const item of targets) {
      const option = element("option", clientLabel(item));
      option.value = String(item.id);
      pick.append(option);
    }
    pick.onchange = () => {
      const target = clientById(state.clients, pick.value);
      if (!target) return;
      const ok = confirm(t("moveDocumentFromToThisWill", clientLabel(client), owned, clientLabel(target), clientLabel(client)));
      if (!ok) { pick.value = ""; return; }
      changeClient(() => post("/api/clients/" + id + "/merge", { into: target.id }), t("mergedInto", clientLabel(target)), () => { openClientId = String(target.id); });
    };
    bar.append(pick);
  }
  const remove = button(t("delete"), () => {
    if (!confirm(t("deleteCompany", clientLabel(client)))) return;
    changeClient(() => api("/api/clients/" + id, { method: "DELETE" }), t("deleted", clientLabel(client)), () => { openClientId = ""; });
  }, owned > 0);
  if (owned > 0) remove.title = t("mergeOrDisableThisCompanyFirst");
  return bar;
}
async function changeClient(request, message, after) {
  if (clientSaving) return;
  clientSaving = true;
  try {
    await request();
    if (!state.auth) return;
    after?.();
    await Promise.all([loadClients(), refresh()]);
    if (state.discover) await loadDiscovery();
    toast(message);
  } catch (e) {
    if (state.auth) toast(e.message);
  } finally {
    clientSaving = false;
  }
}
async function loadDiscovery() {
  const button = $("discoverClients");
  const alert = $("discoverAlert");
  if (button) button.disabled = true;
  try {
    const data = await api("/api/clients/discover");
    if (!state.auth) return;
    state.discover = Array.isArray(data.candidates) ? data.candidates : [];
    if (alert) alert.hidden = true;
  } catch (e) {
    if (alert) { alert.hidden = false; alert.textContent = e.message; }
  } finally {
    if (button) { button.disabled = false; button.textContent = t("searchAgain"); }
  }
  paintDiscovery();
}
function paintDiscovery() {
  const list = $("discoverList");
  if (!list) return;
  if (state.discover === null) return list.replaceChildren();
  if (!state.discover.length) {
    const empty = element("p", t("noUnassignedInvoices"));
    empty.className = "meta";
    return list.replaceChildren(empty);
  }
  const frag = document.createDocumentFragment();
  for (const candidate of state.discover) {
    const open = discoverOpen === candidate.key;
    const card = element("div");
    card.className = "discover-card" + (open ? " open" : "");
    const head = element("button");
    head.type = "button";
    head.className = "discover-head";
    head.dataset.key = candidate.key;
    head.setAttribute("aria-expanded", open ? "true" : "false");
    const title = element("strong", candidate.name || t("nameNotRecognized"));
    if (candidate.client_id != null) {
      const tag = element("em", t("alreadyListed"));
      tag.className = "discover-known";
      title.append(tag);
    }
    head.append(
      title,
      element("span", candidate.tax_id ? t("taxIdValue", candidate.tax_id) : t("noTaxId")),
      element("small", t("buyerOnSellerOn", candidate.buyer_count, candidate.seller_count)),
    );
    head.onclick = () => {
      discoverOpen = open ? "" : candidate.key;
      if (!open && !discoverChecked.has(candidate.key)) {
        discoverChecked.set(candidate.key, new Set(defaultChecked(candidate)));
      }
      paintDiscovery();
    };
    card.append(head);
    if (open) card.append(discoveryDocs(candidate));
    frag.append(card);
  }
  list.replaceChildren(frag);
}
function discoveryDocs(candidate) {
  const box = element("div");
  box.className = "discover-docs";
  const checked = discoverChecked.get(candidate.key) || new Set();
  const list = element("ul");
  for (const doc of candidate.docs) {
    const item = element("li");
    const label = element("label");
    const tick = element("input");
    tick.type = "checkbox";
    tick.disabled = !!doc.locked;
    tick.checked = !doc.locked && checked.has(doc.id);
    tick.onchange = () => {
      if (tick.checked) checked.add(doc.id); else checked.delete(doc.id);
      paintDiscovery();
    };
    const money = element("span");
    money.className = "discover-money";
    fillAmount(money, { total: doc.total, currency: doc.currency });
    label.append(
      tick,
      element("span", ROLE_LABELS[doc.role] || ""),
      element("span", (doc.role === "buyer" ? doc.supplier : doc.buyer) || "—"),
      element("span", doc.number || "—"),
      money,
      element("span", doc.status === "approved" ? t("reviewed") : t("awaitingReview")),
    );
    item.append(label);
    if (doc.note) {
      const note = element("small", doc.note);
      note.className = "discover-note" + (doc.locked ? " locked" : "");
      item.append(note);
    }
    list.append(item);
  }
  box.append(list);
  const request = assignRequest(candidate, [...checked]);
  const count = request ? request.docs.length : 0;
  const known = candidate.client_id != null;
  const act = element("button", known
    ? t("assignToThisCompany", count)
    : isAdmin() ? t("addCompanyAndAssign", count) : t("onlyAdministratorsCanAddCompanies"));
  act.type = "button";
  act.className = "primary";
  act.disabled = !request || (!known && !isAdmin()) || clientSaving;
  act.onclick = async () => {
    if (!request || clientSaving) return;
    clientSaving = true;
    act.disabled = true;
    try {
      const result = await post("/api/clients/assign", request);
      if (!state.auth) return;
      discoverChecked.delete(candidate.key);
      discoverOpen = "";
      await Promise.all([loadClients(), refresh()]);
      await loadDiscovery();
      toast(assignSummary(result));
    } catch (e) {
      if (state.auth) toast(e.message);
    } finally {
      clientSaving = false;
      act.disabled = false;
    }
  };
  box.append(act);
  return box;
}
function clearClientSession() {
  clientsRequest++;
  openClientId = "";
  editClientId = "";
  discoverOpen = "";
  discoverChecked.clear();
  state.discover = null;
  queueRequest++;
  state.queue = [];
  state.queueKind = "";
  paintDiscovery();
  state.clients = [];
  state.clientHint = "";
  resetDimensionFilters();
  const search = $("search");
  if (search) search.value = "";
  const origin = $("sourceFilter");
  if (origin) origin.value = "";
  const name = $("clientName");
  if (name) name.value = "";
  const tax = $("clientTaxId");
  if (tax) tax.value = "";
  const alert = $("clientAlert");
  if (alert) {
    alert.hidden = true;
    alert.textContent = "";
  }
  const nameErr = $("clientNameErr");
  if (nameErr) nameErr.textContent = "";
  const taxErr = $("clientTaxIdErr");
  if (taxErr) taxErr.textContent = "";
  paintClients();
  resetReviewResolution();
}
async function loadClients() {
  const seq = ++clientsRequest;
  try {
    const data = await api("/api/clients?all=1");
    if (seq !== clientsRequest || !state.auth) return;
    state.clients = normalizeClients(data);
    state.clientHint = clientHintValue(state.clientHint, state.clients);
    paintClients();
    if ($("reviewDialog").open && state.selected) paintAttribution(state.selected);
    if (state.view === "review" || state.view === "approved" || state.view === "clients") render();
  } catch (e) {
    if (seq !== clientsRequest || !state.auth) return;
    const alert = $("clientAlert");
    if (alert) {
      alert.hidden = false;
      alert.textContent = e.message;
    }
    if (!state.clients.length && $("clientHintStatus")) $("clientHintStatus").textContent = e.message;
  }
}
function updateClientNameNote(value, doc) {
  const note = $("clientNameNote");
  if (!note) return;
  const id = fieldText(value);
  if (!id) {
    note.textContent = t("noCompanyAssigned");
    return;
  }
  const client = clientById(state.clients, id);
  const storedId = fieldText(doc?.fields?.client_id);
  const storedName = fieldText(doc?.fields?.client_name);
  note.textContent = t("shownInLedger", client ? clientLabel(client) : storedId === id && storedName ? storedName : t("companyById", id));
}
function resetReviewResolution() {
  const confirm = $("confirmClient");
  if (confirm) confirm.checked = false;
  const remember = $("rememberRule");
  if (remember) remember.checked = false;
  const keyword = $("ruleKeyword");
  if (keyword) keyword.value = "";
  const panel = $("attribution");
  if (panel) {
    panel.hidden = true;
    panel.classList.remove("needs-confirm");
  }
  for (const id of ["attributionStatus", "attributionReason", "attributionHint"]) {
    const node = $(id);
    if (!node) continue;
    node.textContent = "";
    if (id !== "attributionStatus") node.hidden = true;
  }
  const candidates = $("attributionCandidates");
  if (candidates) candidates.replaceChildren();
  const resolution = $("clientResolution");
  if (resolution) resolution.hidden = true;
  const note = $("clientNameNote");
  if (note) note.textContent = "";
  const fields = $("fields");
  if (fields) fields.replaceChildren();
}
function selectCandidate(candidate) {
  const select = $("f-client_id");
  if (!select || select.disabled) return;
  const value = String(candidate.id);
  if (![...select.options].some((option) => option.value === value)) {
    const option = element("option", candidate.name || t("companyById", value));
    option.value = value;
    select.append(option);
  }
  select.value = value;
  select.dispatchEvent(new Event("change"));
  $("confirmClient")?.focus();
}
function paintAttribution(doc, { reset = false } = {}) {
  const view = attributionView(doc, state.clients);
  const panel = $("attribution");
  if (!panel) return;
  panel.hidden = false;
  panel.classList.toggle("needs-confirm", view.needsConfirm);
  $("attributionStatus").textContent = view.statusLabel + " · " + view.title;
  const reason = $("attributionReason");
  reason.textContent = classificationReason(view.reason) || view.warning;
  reason.hidden = !reason.textContent;
  const hint = $("attributionHint");
  if (view.hint_id) {
    hint.hidden = false;
    hint.textContent = t("specifiedAtImport", view.hintName || t("companyById", view.hint_id));
  } else {
    hint.hidden = true;
    hint.textContent = "";
  }
  const box = $("attributionCandidates");
  box.replaceChildren();
  if (view.candidates.length) {
    box.append(element("span", t("candidates")));
    for (const candidate of view.candidates) {
      const button = element("button", candidate.name || t("companyById", candidate.id));
      button.type = "button";
      button.className = "outline candidate";
      button.disabled = doc.status === "approved";
      button.onclick = () => selectCandidate(candidate);
      box.append(button);
    }
  }
  const resolution = $("clientResolution");
  resolution.hidden = doc.status === "approved";
  $("confirmClientHint").textContent = view.needsConfirm
    ? t("assignmentUnresolvedCheckTheBoxTo")
    : t("checkTheBoxToConfirmA");
  if (reset) {
    $("confirmClient").checked = false;
    $("rememberRule").checked = false;
    $("ruleKeyword").value = "";
  }
}
function attributionCell(doc) {
  const view = attributionView(doc, state.clients);
  const cell = element("td");
  cell.className = "attribution";
  cell.append(element("strong", view.title));
  const status = element("small", view.statusLabel);
  status.className = "class-status " + view.status;
  cell.append(status);
  const needsChoice = view.status === "conflict" || view.status === "ambiguous";
  if (needsChoice && view.warning) cell.append(element("small", view.warning));
  if (view.hint_id && view.status === "conflict") {
    cell.append(element("small", t("importHint", view.hintName || t("companyById", view.hint_id))));
  }
  if (needsChoice && view.candidates.length) {
    cell.append(element("small", t("candidateList", view.candidates.map((item) => item.name || t("companyById", item.id)).join(t("listSeparator")))));
  }
  if (doc.fields?.expense_kind) {
    cell.append(element("small", [expenseKinds[doc.fields.expense_kind], doc.fields.advanced_by].filter(Boolean).join(" · ")));
  }
  const meta = ledgerMeta(doc.fields || {});
  if (meta) cell.append(element("small", meta));
  return cell;
}
function paintOverviewTitle(layout) {
  if (state.view === "overview") $("title").textContent = layout === "modern" ? t("financeOverview") : t("workspaceOverview");
}
const appearance = initAppearance($, paintOverviewTitle);

function paintReviewProgress(rows) {
  const pending = rows.filter(row => ["review", "failed", "mismatch"].includes(row.status));
  const approved = rows.filter(row => row.status === "approved").length;
  const review = pending.filter(row => row.status === "review").length;
  const percent = count => rows.length ? count * 100 / rows.length : 0;
  $("progressApproved").textContent = approved;
  $("progressReview").textContent = review;
  $("progressCheck").textContent = pending.length - review;
  $("progressProcessing").textContent = rows.length - approved - pending.length;
  $("reviewRate").textContent = rows.length ? Number(percent(approved).toFixed(1)) + "%" : "—";
  const ring = $("reviewRing").style;
  ring.setProperty("--approved", percent(approved) + "%");
  ring.setProperty("--review", percent(approved + review) + "%");
  ring.setProperty("--check", percent(approved + pending.length) + "%");
  $("recentRows").closest("section").hidden = !pending.length;
  $("recentRows").replaceChildren(...pending.slice(0, 5).map(row => {
    const tr = element("tr");
    const supplier = element("td");
    const name = row.fields.supplier || row.name;
    supplier.append(element("strong", name));
    const amount = element("td");
    amount.className = "amount";
    fillAmount(amount, row.fields);
    const status = element("td");
    const mark = element("span", row.mismatch ? t("originalFileConflict") : statusNames[row.status]);
    mark.className = "status " + row.status;
    status.append(mark);
    const action = element("td");
    const button = element("button", t("review"));
    button.className = "row-action";
    button.setAttribute("aria-label", t("reviewPrefix") + name);
    button.onclick = () => openReview(row.id);
    action.append(button);
    tr.append(supplier, element("td", originLabel(row.origin)), element("td", row.fields.date || "—"), amount, status, action);
    return tr;
  }));
}

function renderOverview() {
  paintOverviewTitle(document.documentElement.dataset.layout);
  document.title = t("workspaceOverviewBilldesk");
  $("today").hidden = false;
  for (const id of ["sourceDirectory", "sourceBack", "ledgerBalance", "ledgerQueue", "drop", "membersPanel", "clientsPanel"]) {
    const node = $(id);
    if (node) node.hidden = true;
  }
  document.querySelectorAll("[data-view]").forEach(button => {
    if (button.dataset.view === "overview") button.setAttribute("aria-current", "page");
    else button.removeAttribute("aria-current");
  });
}
function render() {
  if (!state.auth) return;
  if (state.view === "overview") return renderOverview();
  const members = state.view === "members" && isAdmin();
  const clientsView = state.view === "clients";
  const source = sourcePages.get(state.view);
  const directory = state.view === "sources";
  const sourceArea = directory || !!source;
  const approved = state.view === "approved";
  const title = members
    ? t("members")
    : clientsView
      ? t("companies")
      : source?.name ?? (directory ? t("sources") : approved ? t("reviewedLedger") : t("documentInbox"));
  $("title").textContent = title;
  document.title = t("pageTitle", title);
  $("today").hidden = sourceArea || members || clientsView;
  $("sourceDirectory").hidden = !directory;
  $("sourceBack").hidden = !source;
  $("ledgerBalance").hidden = sourceArea || members || clientsView;
  $("ledgerQueue").hidden = sourceArea || members || clientsView;
  $("drop").hidden = sourceArea || approved || members || clientsView;
  $("membersPanel").hidden = !members;
  const clientsPanel = $("clientsPanel");
  if (clientsPanel) clientsPanel.hidden = !clientsView;
  const currentNav = members ? "members" : clientsView ? "clients" : sourceArea ? "sources" : state.view;
  document.querySelectorAll("[data-view]").forEach(button => {
    if (button.dataset.view === currentNav) button.setAttribute("aria-current", "page");
    else button.removeAttribute("aria-current");
  });
  if (clientsView) paintClients();
  if (sourceArea || members || clientsView) return;
  $("sectionTitle").textContent = approved ? t("ledgerEntries") : t("pendingDocuments");
  $("samples").hidden = approved;
  $("export").hidden = $("exportCsv").hidden = !approved;
  fillLedgerSum(state.rows);
  const filters = readDimensionFilters();
  const filtering = Object.keys(filters).length > 0;
  const exportable = state.rows.filter((d) => d.status === "approved" && matchesFilters(d, filters));
  $("export").disabled = $("exportCsv").disabled = !exportable.length;
  paintMonthly(approved, filters);
  const scope = $("exportScope");
  if (scope) {
    scope.hidden = !approved || !filtering;
    scope.textContent = approved && filtering ? t("exportsIncludeOnlyReviewedDocumentsMatching") : "";
  }
  const query = $("search").value.trim().toLocaleLowerCase();
  const origin = $("sourceFilter").value;
  paintQueueChips(!approved);
  const queued = !approved && state.queueKind ? new Set(queueIds(state.queue, state.queueKind)) : null;
  const queueIssues = new Map(state.queue.map((item) => [item.id, item.issues]));
  const rows = state.rows.filter(
    (d) =>
      (d.status === "approved") === approved &&
      (!queued || queued.has(d.id)) &&
      (!origin || d.origin === origin) &&
      matchesFilters(d, filters) &&
      [d.name, d.fields.supplier, d.fields.number, d.fields.advanced_by, expenseKinds[d.fields.expense_kind]]
        .join(" ")
        .toLocaleLowerCase()
        .includes(query),
  );
  ruleCenter.setRows(approved ? [] : rows.filter((row) => row.status === "review"), approved);
  $("count").textContent = t("document", rows.length);
  const frag = document.createDocumentFragment();
  for (const d of rows) {
    const tr = element("tr"),
      identity = element("td");
    identity.append(
      element("strong", d.fields.supplier || d.name),
      element(
        "small",
        d.fields.number || (d.fields.supplier ? d.name : fileTypeLabel(d)),
      ),
    );
    if (queued && queueIssues.get(d.id)?.length) {
      const issue = element("small", serverMessage(queueIssues.get(d.id)[0]));
      issue.className = "queue-issue";
      identity.append(issue);
    }
    tr.append(
      identity,
      element("td", originLabel(d.origin)),
      attributionCell(d),
      element("td", d.fields.date || "—"),
    );
    const status = element("td"),
      mark = element("span", d.mismatch ? t("originalFileConflict") : statusNames[d.status]);
    mark.className = "status " + d.status;
    status.append(mark);
    tr.append(status);
    const amount = element("td");
    amount.className = "amount";
    fillAmount(amount, d.fields);
    tr.append(amount);
    const action = element("button", approved ? t("view") : t("review"));
    action.className = "row-action";
    action.disabled = d.status === "processing";
    action.setAttribute(
      "aria-label",
      (approved ? t("viewPrefix") : t("reviewPrefix")) + (d.fields.supplier || d.name),
    );
    action.onclick = () => openReview(d.id);
    const cell = element("td");
    if (approved && d.status === "approved") {
      cell.className = "odoo-cell";
      const group = element("div");
      group.className = "row-actions";
      group.append(action);
      const status = odoo.statusOf(d.id);
      const sending = odoo.isSending(d.id);
      if (sending || !status || odoo.canSend(d, status)) {
        const send = element("button", odoo.actionLabel(status));
        send.type = "button";
        send.className = "outline odoo-send";
        send.disabled = sending || !odoo.canSend(d, status);
        if (sending) send.setAttribute("aria-busy", "true");
        send.setAttribute("aria-label", odoo.actionLabel(status) + " " + (d.fields.supplier || d.name || ""));
        send.onclick = () => sendToOdoo(d.id);
        group.append(send);
      }
      cell.append(group);
      const draft = odoo.draftLabel(status);
      if (draft) {
        const number = element("strong", draft);
        number.className = "odoo-draft";
        cell.append(number);
      }
      const note = element("small", odoo.message(status, sending));
      note.className = "odoo-note";
      if (!sending && status && (status.state === "failed" || status.state === "uncertain")) note.classList.add("bad");
      cell.append(note);
    } else {
      cell.append(action);
    }
    tr.append(cell);
    frag.append(tr);
  }
  $("rows").replaceChildren(frag);
  $("empty").hidden = rows.length > 0;
  $("emptyTitle").textContent = queued
    ? t("allIssuesOfThisTypeResolved")
    : query || origin || filtering
    ? t("noMatchingDocuments")
    : approved
      ? t("noLedgerEntriesYet")
      : t("noDocumentsAwaitingReview");
  $("emptyHint").textContent = filtering
    ? t("tryChangingTheCompanyInvoiceType")
    : origin
    ? t("tryAnotherSourceOrClearThe")
    : query
    ? t("tryTheSupplierNameOrDocument")
    : approved
      ? t("documentsAppearInTheLedgerAfter")
      : t("importFilesPairAPhoneTo");
}
function updateSourceFilter(rows) {
  const filter = $("sourceFilter");
  const previous = filter.value;
  const origins = [...new Set(rows.map(row => row.origin).filter(Boolean))]
    .sort((a, b) => a.localeCompare(b, locale));
  filter.replaceChildren(new Option(t("allSources"), ""), ...origins.map(name => new Option(originLabel(name), name)));
  if (origins.includes(previous)) filter.value = previous;
}
async function refresh(options) {
  const sequence = ++listRequest;
  try {
    const rows = await api("/api/docs", options || {});
    if (sequence !== listRequest) return;
    const changed = JSON.stringify(rows) !== JSON.stringify(state.rows);
    state.rows = rows;
    if (changed) {
      paintReviewProgress(rows);
      updateSourceFilter(rows);
      updateLedgerFilterChoices();
    }
    $("net").textContent = "";
    if (changed) {
      loadQueue();
      overviewController.refresh();
    }
    // Clients repaint when rows change. An untouched inbox count would rebuild that table on every poll.
    if (changed || ($("count").textContent === "—" && state.view !== "clients")) render();
    if (state.view === "approved") syncOdoo(state.rows);
    if (state.selected && $("reviewDialog").open) {
      const newer = rows.find((d) => d.id === state.selected.id);
      if (newer && newer.revision !== state.selected.revision && !busy) stale();
    }
  } catch (e) {
    if (sequence === listRequest) $("net").textContent = e.message;
  }
}
async function loadQueue() {
  const seq = ++queueRequest;
  try {
    const data = await api("/api/review-queue");
    if (seq !== queueRequest || !state.auth) return;
    state.queue = normalizeQueue(data);
    if (state.queueKind && !queueIds(state.queue, state.queueKind).length && !queueHolding) state.queueKind = "";
    if (state.view === "review") render();
  } catch {
    // The inbox stays usable without the queue summary.
  }
}
let queueHolding = false;
function paintQueueChips(show) {
  const box = $("queueChips");
  if (!box) return;
  const chips = queueChips(state.queue);
  box.hidden = !show || !chips.length;
  if (box.hidden) return box.replaceChildren();
  const frag = document.createDocumentFragment();
  const chip = (kind, label) => {
    const node = element("button", label);
    node.type = "button";
    node.className = "queue-chip";
    node.dataset.kind = kind;
    node.setAttribute("aria-pressed", state.queueKind === kind ? "true" : "false");
    node.onclick = () => {
      state.queueKind = state.queueKind === kind ? "" : kind;
      render();
    };
    frag.append(node);
  };
  chip("", t("allPending"));
  for (const item of chips) chip(item.kind, item.label + " " + item.count);
  box.replaceChildren(frag);
}
let importItems = [];
let importGeneration = 0;
let importAbort = null;

function setImportBusy(busy) {
  importing = busy;
  const pick = $("pick");
  if (pick) pick.disabled = busy;
  const sourceUpload = $("source-upload");
  if (sourceUpload) sourceUpload.disabled = busy;
}

function showImportItems() {
  const box = $("importOutcomes");
  box.replaceChildren();
  box.hidden = !importItems.length;
  if (!importItems.length) return;
  const list = element("ul");
  for (const item of importItems) list.append(element("li", item.text));
  box.append(list);
  const failed = importItems.filter((item) => item.file);
  if (failed.length) {
    const retry = element("button", t("retryFailedFiles"));
    retry.type = "button";
    retry.className = "outline";
    retry.onclick = () => upload(failed.map((item) => item.file), true);
    box.append(retry);
  }
}

function endImportSession() {
  importGeneration++;
  const pending = importAbort;
  importAbort = null;
  if (pending) pending.abort();
  importItems = [];
  showImportItems();
  const fileInput = $("files");
  if (fileInput) fileInput.value = "";
  setImportBusy(false);
}

async function upload(files, retrying = false) {
  if (importing || !files.length) return;
  const generation = importGeneration;
  const batchHint = clientHintValue(state.clientHint, state.clients);
  const hinted = clientById(state.clients, batchHint);
  const hintClients = hinted ? [hinted] : [];
  const controller = new AbortController();
  importAbort = controller;
  setImportBusy(true);
  let added = 0,
    skipped = 0,
    outside = 0,
    failed = 0;
  const fresh = [];
  const retriedFiles = new Set(files);
  const ended = () => {
    if (generation !== importGeneration || controller.signal.aborted) return true;
    if (!state.auth) {
      if (importAbort === controller) importAbort = null;
      setImportBusy(false);
      return true;
    }
    return false;
  };
  for (const file of files) {
    if (ended()) return;
    try {
      const data = new FormData();
      data.append("file", file);
      const hintValue = appendClientHint(data, batchHint, hintClients);
      const res = await api("/api/import", {
        method: "POST",
        body: data,
        signal: controller.signal,
      });
      if (ended()) return;
      if (res.duplicate || res.result === "duplicate") {
        skipped++;
        fresh.push({ name: file.name, text: t("duplicateSkipped", file.name) });
      } else if (res.result === "out_of_scope") {
        outside++;
        fresh.push({ name: file.name, text: file.name + "　" + (serverMessage(res.message) || t("importOutOfScope")) });
      } else if (res.result === "error") {
        failed++;
        fresh.push({
          name: file.name,
          text: t("failed", file.name, res.message ? t("detailSuffix", res.message) : ""),
          file,
        });
      } else {
        added++;
        fresh.push({
          name: file.name,
          text: res.id == null && res.message
            ? file.name + "　" + serverMessage(res.message)
            : hintValue && hinted
              ? t("importedWithCompanyHint", file.name, clientLabel(hinted))
              : t("imported", file.name),
        });
      }
    } catch (e) {
      if (ended()) return;
      failed++;
      fresh.push({ name: file.name, text: t("fileError", file.name, e.message), file });
    }
  }
  if (ended()) return;
  importItems = [
    ...(retrying ? importItems.filter((item) => !retriedFiles.has(item.file)) : []),
    ...fresh,
  ];
  showImportItems();
  if (importAbort === controller) importAbort = null;
  setImportBusy(false);
  const fileInput = $("files");
  if (fileInput) fileInput.value = "";
  await refresh({
    signal: controller.signal,
    skipAuthReset: () => generation !== importGeneration,
  });
  if (ended()) return;
  toast(
    [
      t("importedCount", added),
      ...(skipped ? [t("duplicatesSkipped", skipped)] : []),
      ...(outside ? [t("outsideYourAccessScope", outside)] : []),
      ...(failed ? [t("failedCount", failed)] : []),
    ].join(t("summarySeparator")),
  );
}
function stale() {
  $("formMsg").textContent =
    t("thisDocumentChangedOnAnotherDevice");
  $("reloadDoc").hidden = false;
  $("approve").disabled = true;
  $("save").disabled = true;
}

function transcriptField(list, label, value, className = "") {
  const term = element("dt", label);
  const entry = element("dd", value || "—");
  term.className = entry.className = className;
  list.append(term, entry);
}

function printedAmount(value) {
  return (value || "—").replace(/^([¥￥]?\s*-?)(\d+)(\.\d+)?$/, (_, sign, whole, fraction) =>
    sign + whole.replace(/\B(?=(\d{3})+(?!\d))/g, ",") + (fraction || ""));
}

function transcriptItems(rows) {
  const area = element("div");
  area.className = "transcript-items";
  const table = element("table");
  table.setAttribute("aria-label", t("invoiceLineItems"));
  const columns = [["item", t("item")], ["net", t("amount")], ["rate", t("taxRate")], ["tax", t("tax")]];
  const head = table.createTHead().insertRow();
  for (const [, label] of columns) {
    const th = element("th", label);
    th.scope = "col";
    head.append(th);
  }
  for (const item of rows) {
    const body = table.createTBody();
    const row = body.insertRow();
    for (const [key] of columns) {
      row.insertCell().textContent = key === "net" || key === "tax" ? printedAmount(item[key]) : item[key] || "—";
    }
    const specs = element("dl");
    specs.className = "transcript-specs";
    for (const [key, label] of [["spec", t("specification")], ["quantity", t("quantity")], ["unit", t("unit")], ["price", t("unitPrice")]]) {
      if (!item[key]) continue;
      const pair = element("div");
      transcriptField(pair, label, item[key]);
      specs.append(pair);
    }
    if (specs.childElementCount) {
      const cell = body.insertRow().insertCell();
      cell.colSpan = columns.length;
      cell.append(specs);
    }
  }
  area.append(table);
  return area;
}

function invoiceSheet(invoice) {
  const sheet = element("article");
  sheet.className = "transcript-sheet";
  const heading = element("h3", invoice.title);
  const meta = element("dl");
  meta.className = "transcript-fields";
  transcriptField(meta, t("invoiceNumber"), invoice.number);
  transcriptField(meta, t("issueDate"), invoice.date);
  sheet.append(heading, meta);
  const parties = element("div");
  parties.className = "transcript-parties";
  for (const [label, party] of [[t("buyer"), invoice.buyer], [t("seller"), invoice.seller]]) {
    const section = element("section");
    const id = element("dl");
    transcriptField(id, t("taxId"), party.tax_id);
    section.append(element("h4", label), element("p", party.name || "—"), id);
    parties.append(section);
  }
  sheet.append(parties);
  if (invoice.items.length) sheet.append(transcriptItems(invoice.items));
  const sums = element("dl");
  sums.className = "transcript-sums";
  transcriptField(sums, t("subtotal"), printedAmount(invoice.net));
  transcriptField(sums, t("totalTax"), printedAmount(invoice.tax));
  transcriptField(sums, t("grossTotal"), printedAmount(invoice.total), "gross");
  if (invoice.uppercase) transcriptField(sums, t("cnyInWords"), invoice.uppercase);
  sheet.append(sums);
  const footer = element("dl");
  footer.className = "transcript-fields";
  if (invoice.notes) transcriptField(footer, t("notes"), invoice.notes);
  if (invoice.issuer) transcriptField(footer, t("issuedBy"), invoice.issuer);
  if (footer.childElementCount) sheet.append(footer);
  return sheet;
}

function plainTranscript(raw) {
  const sheet = element("div");
  sheet.className = "transcript-sheet";
  let pairs = null;
  const lines = raw.trim()
    .replace(/购\s*买\s*方\s*信\s*息/g, "购买方信息")
    .replace(/销\s*售\s*方\s*信\s*息/g, "销售方信息")
    .replace(/备\s*\n\s*注/g, "备注");
  for (const line of lines.split(/\r?\n/)) {
    if (!line.trim()) continue;
    const match = /^([^:：]{1,24})[:：]\s*(\S.*)$/.exec(line.trim());
    if (match) {
      if (!pairs) {
        pairs = element("dl");
        pairs.className = "transcript-fields";
        sheet.append(pairs);
      }
      transcriptField(pairs, match[1], match[2]);
    } else {
      pairs = null;
      sheet.append(element("p", line));
    }
  }
  return sheet;
}

function labeledMoney(fields, key) {
  const amount = cents(fields[key]);
  if (amount === null) return fields[key] ? String(fields[key]) : "";
  const code = originalCurrency(fields);
  return (code ? code + " " : "") + formatted(amount);
}
function structuredEvidence(doc) {
  const fields = doc.fields || {};
  const currency = hasOwnCurrency(fields) ? originalCurrency(fields) || t("unspecified") : "CNY";
  const pairs = [
    [t("documentType"), typeNames[fields.document_type] || fields.document_type],
    [t("currency"), currency],
    [t("supplier"), fields.supplier],
    [t("supplierTaxId"), fields.supplier_tax_id],
    [t("buyer"), fields.buyer],
    [t("buyerTaxId"), fields.buyer_tax_id],
    [t("documentDate"), fields.date],
    [t("documentNumber"), fields.number],
    [t("goodsOrServices"), fields.item],
    [t("expenseCategory"), categoryLabel(fields.category)],
    [t("assignedCompany"), fields.client_name || (fields.client_id ? t("companyById", fields.client_id) : "")],
    [t("purchaseOrSale"), fields.direction === "purchase" ? t("purchase") : fields.direction === "sale" ? t("sale") : ""],
    [t("invoiceType"), invoiceKindLabel(fields.invoice_kind)],
    [t("projectTags"), fields.tags],
  ].filter(([, value]) => value);
  const sums = [
    [t("subtotalExclTax"), labeledMoney(fields, "subtotal")],
    [t("tax"), labeledMoney(fields, "tax")],
    [t("invoiceTotalInclTax"), labeledMoney(fields, "total")],
    [t("amountPaid"), labeledMoney(fields, "paid")],
    [t("outstandingBalance"), labeledMoney(fields, "balance")],
  ].filter(([, value]) => value);
  const onlyLegacyCurrency =
    !hasOwnCurrency(fields) && pairs.length === 1 && pairs[0][0] === t("currency") && !sums.length;
  if (onlyLegacyCurrency || (!pairs.length && !sums.length)) return null;
  const sheet = element("article");
  sheet.className = "transcript-sheet";
  sheet.append(element("h3", t("currentReviewFields")));
  if (pairs.length) {
    const meta = element("dl");
    meta.className = "transcript-fields";
    for (const [label, value] of pairs) transcriptField(meta, label, String(value));
    sheet.append(meta);
  }
  if (sums.length) {
    const list = element("dl");
    list.className = "transcript-sums";
    for (const [label, value] of sums)
      transcriptField(list, label, value, label === t("invoiceTotalInclTax") ? "gross" : "");
    sheet.append(list);
  }
  return sheet;
}
async function displayTranscript(doc, box) {
  const evidence = structuredEvidence(doc);
  if (evidence) box.append(evidence);
  if (!doc.raw?.trim()) {
    box.append(element("p", t("noTextExtracted")));
    return;
  }
  const original = element("details");
  original.className = "transcript-original";
  const raw = doc.kind === "application/xml" ? doc.raw.replace(/>\s*</g, ">\n<") : doc.raw;
  original.append(element("summary", t("viewOriginalTextLineByLine")), element("pre", raw));
  if (doc.kind === "application/xml") {
    box.append(original);
    return;
  }
  if (doc.kind !== "application/pdf" || doc.pages > 1 || !doc.raw.replace(/\s/g, "").includes("电子发票")) {
    box.append(plainTranscript(doc.raw), original);
    return;
  }
  const pending = element("p", t("formattingInvoiceText"));
  pending.setAttribute("role", "status");
  box.append(pending, original);
  try {
    doc.transcriptRequest ??= api("/api/docs/" + doc.id + "/transcript");
    const invoice = await doc.transcriptRequest;
    if (pending.isConnected) pending.replaceWith(invoice ? invoiceSheet(invoice) : plainTranscript(doc.raw));
  } catch {
    delete doc.transcriptRequest;
    if (pending.isConnected) {
      pending.textContent = t("unableToFormatTheInvoiceExpand");
      original.open = true;
    }
  }
}

function isSourceRecord(doc) {
  return doc.kind?.startsWith("image/") && !!doc.source &&
    [...sourcePages.values()].some(page => page.recordSource === doc.source);
}
function legacyPreviewKind(doc) {
  const kind = classifyFile(doc.kind || "", doc.name || "");
  if (kind !== "file") return kind;
  if (!doc.kind || String(doc.kind).startsWith("image/")) return "image";
  return "file";
}
function originalDownloadUrl(doc, original) {
  if (original && typeof original.url === "string" && original.url.trim()) return original.url.trim();
  if (original && original.id != null && String(original.id) !== "") {
    return "/api/docs/" + encodeURIComponent(doc.id) + "/originals/" + encodeURIComponent(original.id);
  }
  return "/api/docs/" + encodeURIComponent(doc.id) + "/original";
}
function resolvedKind(original, doc) {
  const ownKind = original.kind || original.mime || original.content_type || original.media_type || original.type || "";
  const ownName = original.name || "";
  const classified = classifyFile(ownKind, ownName);
  if (classified !== "file") return classified;
  if (ownKind || ownName) return "file";
  return legacyPreviewKind(doc);
}
function appendOriginalView(parent, doc, spec) {
  const { name, kind, url, rowImage, multiple, own } = spec;
  if (kind === "pdf") {
    const frame = element("iframe");
    frame.title = multiple && name ? t("originalPdfName", name) : t("originalPdfDocument");
    frame.src = url.includes("#") ? url : url + "#toolbar=1";
    parent.append(frame);
  } else if (kind === "image") {
    const image = element("img");
    image.alt = rowImage ? t("sourceScreenshotFor", doc.source) : multiple && name ? t("originalDocument", name) : t("original");
    image.src = url;
    parent.append(image);
  } else {
    const card = element("div");
    card.className = "original-file";
    const title = name || (kind === "xml" ? t("originalXml") : kind === "ofd" ? t("originalOfd") : t("originalFile"));
    const transcript = own && kind === "ofd" && doc.kind === "application/ofd" && doc.raw?.trim();
    const note = element("p", transcript
      ? t("ofdPreviewIsUnavailableCheckThe")
      : t("previewIsUnavailableForThisFormat"));
    note.className = "source-caption";
    card.append(element("strong", title), note);
    if (transcript) card.append(element("pre", doc.raw));
    parent.append(card);
  }
  const named = name ? t("detailSuffix", name) : "";
  const previewable = kind === "pdf" || kind === "image";
  const base = previewable ? (rowImage && kind === "image" ? t("openSourceScreenshot") : t("openOriginalSeparately")) : t("downloadOriginal");
  const link = element("a", previewable && !multiple ? base : base + named);
  link.href = url;
  link.target = "_blank";
  link.rel = "noopener";
  if (!previewable) link.download = name || "";
  parent.append(link);
}
function showOriginals(doc, box) {
  const originals = Array.isArray(doc.originals)
    ? doc.originals.filter((item) => item && typeof item === "object")
    : [];
  const rowImage = isSourceRecord(doc);
  if (originals.length > 1) {
    box.classList.add("multi-original");
    for (const [index, original] of originals.entries()) {
      const entry = element("section");
      entry.className = "original-entry";
      appendOriginalView(entry, doc, {
        name: original.name || "",
        kind: resolvedKind(original, doc),
        url: originalDownloadUrl(doc, original),
        rowImage: false,
        multiple: true,
        own: index === 0,
      });
      box.append(entry);
    }
    return;
  }
  const original = originals[0];
  const spec = original
    ? { name: original.name || "", kind: resolvedKind(original, doc), url: originalDownloadUrl(doc, original) }
    : { name: doc.name || "", kind: legacyPreviewKind(doc), url: "/api/docs/" + doc.id + "/original" };
  if (spec.kind !== "pdf" && spec.kind !== "image") box.classList.add("file-original");
  if (rowImage && spec.kind === "image") box.append(element("p", t("screenshotCaption", doc.source)));
  appendOriginalView(box, doc, { ...spec, rowImage, multiple: false, own: true });
}
const linkActions = {link: t("link"), merge: t("merge"), ignore: t("ignore"), undo: t("undo")};
const linkStates = {
  candidate: t("needsVerification"), auto: t("linkedAutomatically"), linked: t("linked"),
  merged: t("merged"), ignored: t("ignored"),
};

async function showDocumentLinks(doc, box) {
  const path = `/api/docs/${doc.id}/links`;
  const status = element("p", t("loadingRelatedDocuments"));
  status.setAttribute("role", "status");
  box.append(status);
  try {
    const { items } = await api(path);
    if (!status.isConnected) return;
    status.textContent = items.length ? "" : t("noDocumentsToCompare");
    for (const item of items) {
      const card = element("section");
      card.className = "document-link";
      const relation = item.relation === "receipt" ? t("invoiceAndReceipt") : t("duplicateDocuments");
      const primary = item.primary_id == null ? "" : t("primaryDocument", item.primary_id === doc.id ? doc.name : item.name);
      const caption = element("p", `${relation} · ${linkStates[item.state]}${primary}`);
      caption.className = "source-caption";
      const table = element("table");
      table.setAttribute("aria-label", `${doc.name} / ${item.name}`);
      const headers = table.createTHead().insertRow();
      headers.append(element("th", t("field")));
      for (const entry of [doc, item]) {
        const title = element("th");
        const original = element("a", entry.name);
        original.href = originalDownloadUrl(entry);
        original.target = "_blank";
        original.rel = "noopener";
        title.append(original, element("small", statusNames[entry.status] || ""));
        headers.append(title);
      }
      const fields = table.createTBody();
      for (const key of ["document_type", "number", "supplier", "supplier_tax_id", "buyer", "buyer_tax_id",
        "date", "currency", "subtotal", "tax", "total", "paid", "balance"]) {
        const left = doc.fields[key], right = item.fields[key];
        if (!left && !right) continue;
        const row = fields.insertRow();
        const label = element("th", labels[key]);
        label.scope = "row";
        row.append(label);
        for (const value of [left, right]) row.insertCell().textContent = (key === "document_type" ? typeNames[value] : value) || "—";
        if (item.reasons.includes(key)) row.className = "document-link-match";
      }
      const actions = element("div");
      actions.className = "candidate-row";
      for (const action of item.actions) {
        const button = element("button", linkActions[action]);
        button.type = "button";
        button.className = "outline";
        button.onclick = async () => {
          if (busy || state.selected !== doc) return;
          const warning = doc.status === "approved" ? t("thisMayChangeTheLedgerAnd") : t("theReviewWillReloadAndUnsaved");
          if (!window.confirm(t("confirmLinkAction", linkActions[action], item.name, warning))) return;
          busy = true;
          button.disabled = true;
          try {
            try {
              await post(path, { other_id: item.id, action, revision: doc.revision, other_revision: item.revision });
            } catch (e) {
              toast(e.message);
              if (e.status !== 409) return;
            }
            await refresh();
            if (state.selected === doc && $("reviewDialog").open) await openReview(doc.id, state.tab);
          } finally {
            busy = false;
            button.disabled = false;
          }
        };
        actions.append(button);
      }
      card.append(element("h3", item.name), caption, table, actions);
      box.append(card);
    }
  } catch (e) {
    status.textContent = e.message;
  }
}

function displayTab(tab) {
  state.tab = tab;
  const d = state.selected,
    box = $("preview");
  box.classList.remove("file-original", "multi-original");
  box.replaceChildren();
  document
    .querySelectorAll("[data-tab]")
    .forEach((b) =>
      b.setAttribute("aria-pressed", String(b.dataset.tab === tab)),
    );
  if (tab === "links") {
    showDocumentLinks(d, box);
    return;
  }
  if (tab === "raw") {
    displayTranscript(d, box);
    return;
  }
  if (tab === "history") {
    if (!d.history.length) {
      box.append(element("p", t("noActivityYet")));
      return;
    }
    const ul = element("ul");
    for (const h of d.history)
      ul.append(
        element("li", h.stamp.replace("T", " ").slice(0, 19) + "　" + h.action),
      );
    box.append(ul);
    return;
  }
  showOriginals(d, box);
}
function setupOwnership(doc) {
  const owner = $("f-client_id"), kind = $("f-expense_kind"), direction = $("f-direction");
  const preferred = suggestedOwner(doc, state.clients);
  const parties = ["supplier", "supplier_tax_id", "buyer", "buyer_tax_id"];
  let manual = null;
  function update() {
    const personal = kind.value && kind.value !== "pending";
    const advance = ["advance", "personal_advance"].includes(kind.value);
    $("f-advanced_by").closest(".field").hidden = !advance;
    const needsConfirm = attributionView(doc, state.clients).needsConfirm || owner.value !== (doc.fields.client_id || "");
    $("confirmClient").closest("label").hidden = !needsConfirm;
    $("confirmClientHint").hidden = !needsConfirm;
    if (owner.value !== owner.dataset.previous) $("confirmClient").checked = false;
    owner.dataset.previous = owner.value;
    if (doc.status !== "approved") {
      const current = Object.fromEntries(parties.map(key => [key, $("f-" + key).value]));
      const inferred = directionFor(clientById(state.clients, owner.value), current);
      const stored = doc.fields.direction || "";
      const sameOwner = owner.value === fieldText(doc.fields.client_id);
      direction.disabled = !!personal;
      direction.value = personal ? "purchase" : manual ?? (sameOwner && stored ? stored : inferred || stored);
    }
    updateClientNameNote(owner.value, doc);
    if (preferred && owner.value === preferred) $("clientNameNote").textContent += t("defaultCompanyAwaitingConfirmation");
  }
  if (preferred) owner.value = preferred;
  owner.onchange = update;
  kind.onchange = () => {
    if (kind.value === "pending" && !doc.fields.client_id) owner.value = "";
    update();
  };
  direction.onchange = () => { manual = direction.value; };
  for (const key of parties) $("f-" + key).addEventListener("input", update);
  update();
}

async function openReview(id, tab = "original") {
  const seq = ++detailRequest;
  try {
    const [d, ai, catalog] = await Promise.all([
      api("/api/docs/" + id + "/detail"),
      api("/api/ai/status").catch(() => ({ enabled: false })),
      api("/api/clients?all=1").catch(() => null),
    ]);
    if (seq !== detailRequest) return;
    if (catalog) state.clients = normalizeClients(catalog);
    state.selected = d;
    const listRecord = isSourceRecord(d);
    document.querySelector('[data-tab="original"]').textContent = listRecord ? t("sourceScreenshot") : t("original");
    document.querySelector('[data-tab="raw"]').textContent = listRecord ? t("invoiceHistory") : t("extractedText");
    const approved = d.status === "approved";
    $("docName").textContent = d.fields.supplier || d.name;
    $("docStatus").textContent = originLabel(d.origin) + " · " + statusNames[d.status];
    const periods = Object.entries(d.periods || {});
    $("docPeriods").hidden = !periods.length;
    $("docPeriods").textContent = t("billingPeriods", periods.map(([month, amount]) => month + "  " + (originalCurrency(d.fields) || t("currencyUnconfirmed")) + " " + amount).join(" / "));
    $("actions").hidden = approved;
    $("suggest").hidden = approved || !d.raw;
    $("suggest").disabled = false;
    $("aiFill").hidden = approved || !d.raw || !ai.enabled;
    $("aiFill").disabled = false;
    $("aiFill").textContent = t("aiAutofillAndAnalysis");
    $("formMsg").textContent = d.detail || "";
    $("reloadDoc").hidden = true;
    $("save").disabled = false;
    $("approve").disabled = false;
    const fields = $("fields");
    fields.replaceChildren();
    const choiceFields = new Set(["category", "document_type", "client_id", "expense_kind", "direction", "invoice_kind"]);
    for (const [key, label] of Object.entries(labels)) {
      const wrap = element("div");
      wrap.className = "field" + (moneyKeys.includes(key) ? " money" : "");
      const name = element("label", label);
      name.htmlFor = "f-" + key;
      const input = element(choiceFields.has(key) ? "select" : "input");
      input.id = name.htmlFor;
      input.dataset.field = key;
      input.disabled = approved;
      if (key === "category") {
        for (const option of ["", ...categoryOptions(d.fields.category)]) {
          const item = element("option", categoryLabel(option) || t("chooseAnExpenseCategory"));
          item.value = option;
          input.append(item);
        }
      }
      if (key === "client_id") {
        const current = fieldText(d.fields.client_id);
        const blank = element("option", t("unassigned"));
        blank.value = "";
        input.append(blank);
        const seen = new Set();
        for (const client of activeClients(state.clients)) {
          seen.add(String(client.id));
          const item = element("option", clientLabel(client));
          item.value = String(client.id);
          input.append(item);
        }
        const retired = clientById(state.clients, current);
        if (current && !seen.has(current) && retired) {
          seen.add(current);
          const item = element("option", t("disabledName", clientLabel(retired)));
          item.value = current;
          input.append(item);
        }
        if (current && !seen.has(current)) {
          const item = element("option", fieldText(d.fields.client_name) || t("companyById", current));
          item.value = current;
          input.append(item);
        }
      }
      if (key === "expense_kind") {
        for (const [value, label] of Object.entries(expenseKinds)) input.add(new Option(label, value));
      }
      if (key === "advanced_by") input.maxLength = 80;
      if (key === "direction") {
        const current = fieldText(d.fields.direction);
        const options = [["", t("unspecified")], ["purchase", t("purchase")], ["sale", t("sale")]];
        if (current && !options.some(([value]) => value === current)) options.push([current, current]);
        for (const [value, text] of options) {
          const item = element("option", text);
          item.value = value;
          input.append(item);
        }
      }
      if (key === "document_type") {
        const current = String(d.fields[key] || "");
        const options = { "": t("unconfirmed"), ...typeNames };
        if (current && !Object.prototype.hasOwnProperty.call(options, current)) options[current] = current;
        for (const [value, text] of Object.entries(options)) {
          const option = element("option", text);
          option.value = value;
          input.append(option);
        }
      }
      if (key === "date") input.type = "date";
      if (moneyKeys.includes(key)) input.inputMode = "decimal";
      if (key === "currency") {
        input.value = originalCurrency(d.fields);
        input.placeholder = t("eGCnyOrLeaveBlank");
        input.spellcheck = false;
        input.autocapitalize = "characters";
        input.autocomplete = "off";
      } else if (key === "client_id") input.value = fieldText(d.fields.client_id);
      else if (key === "invoice_kind") {
        for (const kind of invoiceKinds) {
          const option = element("option", invoiceKindLabel(kind) || t("unconfirmed"));
          option.value = kind;
          input.append(option);
        }
        input.value = d.fields[key] || "";
      } else if (key === "tags") {
        input.value = d.fields[key] || "";
        input.placeholder = t("separateWithCommasEGEast");
        input.maxLength = 500;
        input.autocomplete = "off";
        input.spellcheck = false;
      } else input.value = d.fields[key] || "";
      let basis = null;
      if (key === "category") {
        basis = element("small", classificationReason(d.category_basis));
        basis.id = "categoryBasis";
        basis.className = "source-caption";
        input.addEventListener("change", () => {
          state.categoryManual = input.value !== "";
          if (state.categoryManual) basis.textContent = t("keptTheManuallySelectedExpenseCategory");
        });
      }
      const hint = element("small");
      hint.id = "err-" + key;
      input.setAttribute("aria-describedby", hint.id);
      input.oninput = () => {
        hint.textContent = "";
        input.removeAttribute("aria-invalid");
      };
      wrap.append(name, input, hint);
      if (key === "total" && d.raw) {
        const lines = grossEvidence(d);
        if (lines.length) {
          const source = element("details");
          source.className = "field-evidence";
          source.append(element("summary", t("viewAmountsInTheOriginalText")), element("pre", lines.join("\n")));
          wrap.append(source);
        }
      }
      if (basis) wrap.append(basis);
      if (key === "client_id") {
        const note = element("span");
        note.className = "note";
        note.id = "clientNameNote";
        wrap.append(note);
        updateClientNameNote(input.value, d);
        input.addEventListener("change", () => updateClientNameNote(input.value, d));
      }
      fields.append(wrap);
    }
    paintAttribution(d, { reset: true });
    setupOwnership(d);
    state.categoryManual = !!d.category_manual;
    showReviewIssues(d.issues || []);
    aiSettingsController.bindVision(d, ai, labels, () => seq === detailRequest && state.selected === d);
    displayTab(tab);
    if (!$("reviewDialog").open) $("reviewDialog").showModal();
    if (approved) paintOdooPanel();
    else $("odooPanel").hidden = true;
    if (approved) {
      const generation = odoo.generation();
      const key = sessionKey();
      odoo.load([d.id]).then(() => {
        if (generation !== odoo.generation() || sessionKey() !== key || seq !== detailRequest || state.selected?.id !== d.id) return;
        paintOdooPanel();
        if (state.view !== "approved") return;
        const nextKey = odoo.viewKey(approvedIds(state.rows));
        if (nextKey === odooPaintKey) return;
        odooPaintKey = nextKey;
        render();
      });
    }
  } catch (e) {
    toast(e.message);
  }
}
function showReviewIssues(list) {
  const box = $("reviewIssues");
  const items = list || [];
  box.replaceChildren();
  box.hidden = !items.length;
  if (!items.length) return;
  const ul = element("ul");
  for (const item of items) ul.append(element("li", serverMessage(item)));
  box.append(ul);
}
function validate(f) {
  const issues = {};
  if (f.expense_kind === "pending") issues.expense_kind = t("confirmExpenseOwnershipOrSaveA");
  if (["advance", "personal_advance"].includes(f.expense_kind) && !f.advanced_by) issues.advanced_by = t("enterTheNameOfThePerson");
  if (!f.supplier) issues.supplier = t("enterTheSupplierSName");
  if (!f.date) issues.date = t("selectAValidDocumentDate");
  if (!categories.includes(f.category)) issues.category = t("selectAnExpenseCategory");
  const gross = cents(f.total),
    tax = cents(f.tax);
  if (gross === null) issues.total = t("enterANonnegativeAmountWithUp");
  if (f.tax && (tax === null || (gross !== null && tax > gross)))
    issues.tax = t("taxMustBeBetweenZeroAnd");
  if (f.currency && !ISO_CURRENCIES.has(f.currency))
    issues.currency = t("enterAThreeLetterIsoCurrency");
  for (const key of ["subtotal", "paid", "balance"]) {
    if (f[key] && cents(f[key]) === null) issues[key] = t("enterANonnegativeAmountWithUp");
  }
  for (const [k, v] of Object.entries(issues)) {
    $("f-" + k).setAttribute("aria-invalid", "true");
    $("err-" + k).textContent = v;
  }
  const first = Object.keys(issues)[0];
  if (first) $("f-" + first).focus();
  return !first;
}
async function save(approve) {
  if (busy || !state.selected) return;
  const d = state.selected;
  const edited = Object.fromEntries(
    [...document.querySelectorAll("#fields [data-field]")].map((i) => {
      const value = i.value.trim();
      if (i.dataset.field === "currency" && /^[A-Za-z]{3}$/.test(value))
        return [i.dataset.field, value.toUpperCase()];
      return [i.dataset.field, value];
    }),
  );
  const fields = applyLedgerFields({ ...(d.fields || {}), ...edited }, d.fields || {}, state.clients);
  if (approve && !validate(fields)) return;
  const decision = reviewDecision({
    classification: classificationOf(d),
    storedClientId: d.fields?.client_id,
    selectedClientId: fields.client_id,
    confirm: !!$("confirmClient")?.checked,
    approve,
    remember: rememberRuleRequest({
      optedIn: !!$("rememberRule")?.checked,
      clientId: fields.client_id,
      clients: state.clients,
      supplier: fields.supplier,
      keyword: $("ruleKeyword")?.value || "",
    }),
  });
  if (!decision.ok) {
    $("formMsg").textContent = decision.message;
    const focusId = {
      confirm: "confirmClient",
      keyword: "ruleKeyword",
      supplier: "f-supplier",
      client: "f-client_id",
    }[decision.focus] || "confirmClient";
    $(focusId)?.focus();
    return;
  }
  if (approve) {
    try {
      const preview = await post("/api/docs/" + d.id + "/issues", { fields, confirm_client: !!decision.extras.confirm_client });
      if (state.selected !== d) return;
      if (preview.issues && preview.issues.length) {
        showReviewIssues(preview.issues);
        $("formMsg").textContent = t("resolveTheFollowingIssuesBeforeConfirming");
        return;
      }
      showReviewIssues([]);
    } catch (e) {
      if (e.status === 401 || state.selected !== d) return;
    }
  }
  busy = true;
  $("save").disabled = $("approve").disabled = true;
  try {
    await post("/api/docs/" + d.id + "/review", {
      fields,
      approve,
      revision: d.revision,
      category_manual: !!state.categoryManual,
      ...decision.extras,
    });
    const kind = state.view === "review" ? state.queueKind : "";
    const following = kind ? nextQueued(queueIds(state.queue, kind), d.id) : null;
    $("reviewDialog").close();
    queueHolding = !!kind;
    await refresh();
    await loadQueue();
    queueHolding = false;
    toast(approve ? t("reviewConfirmedViewTheDocumentIn") : t("draftSaved"));
    if (kind) {
      const remaining = queueIds(state.queue, kind);
      const next = remaining.includes(following) ? following : nextQueued(remaining, d.id);
      if (next != null) openReview(next);
      else {
        state.queueKind = "";
        render();
        toast(t("issuesResolvedNotice"));
      }
    }
  } catch (e) {
    if (e.status === 409) stale();
    else $("formMsg").textContent = e.message;
  } finally {
    busy = false;
    if ($("reloadDoc").hidden)
      $("save").disabled = $("approve").disabled = false;
  }
}
async function showDevices() {
  const previous = state.invitation;
  const data = await api("/api/devices");
  if (previous && state.invitation === previous && data.invitation) {
    if (data.invitation.id !== previous.id) {
      clearInvitation(t("pairingCodeUpdatedGenerateANew"));
    } else if (data.invitation.status === "used") {
      clearInvitation(t("pairedGenerateANewQrCode"));
    } else if (data.invitation.status !== "active") {
      clearInvitation(t("pairingCodeExpiredGenerateANew"));
    }
  }
  $("address").value = data.address;
  if (data.address) {
    const u = new URL(data.address);
    $("androidAddr").textContent = "https://10.0.2.2:" + u.port;
    $("iosAddr").textContent = "https://127.0.0.1:" + u.port;
  }
  $("devices").replaceChildren();
  if (!data.devices.length)
    $("devices").append(element("li", t("noPairedDevices")));
  for (const dev of data.devices) {
    const li = element("li");
    li.append(element("span", dev.name));
    const b = element("button", t("unpair"));
    b.className = "link";
    b.onclick = async () => {
      if (!confirm(t("revokeAccessFor", dev.name))) return;
      try {
        await api("/api/devices/" + dev.id, { method: "DELETE" });
        await showDevices();
      } catch (e) {
        $("pairMsg").textContent = e.message;
      }
    };
    li.append(b);
    $("devices").append(li);
  }
}
function chooseFiles() {
  if (!importing) $("files").click();
}
$("overviewImport").onclick = () => {
  navigate("review");
  chooseFiles();
};
const overviewController = initOverview({ $, element, api }, {
  openQueue(kind) {
    state.queueKind = kind;
    openInbox();
    loadQueue();
  },
  openEntity(clientId) {
    $("sourceFilter").value = "";
    $("search").value = "";
    resetDimensionFilters();
    $("filterClient").value = clientId || "__unassigned__";
    navigate("approved");
  },
});
const sourceDirectory = initSources({ $, element, api, post, refresh, openReview }, { chooseFiles, connectPhone: openPairing });
const sourcePages = sourceDirectory.pages;
const membersController = initMembers({
  $,
  element,
  api,
  post,
  toast,
  currentUser: () => state.auth?.user || null,
});
const backupController = initBackups({ $, api, post });
const aiSettingsController = initAiSettings({ $, api, post });
const authController = initAuth({
  $,
  element,
  api,
  post,
  onAuthenticated(session, { fromInvite }) {
    enterWorkspace(session, { cleanHash: fromInvite });
  },
  onLogoutForInvite() {
    return logoutUser({ showGateAfter: false });
  },
  onReturnWorkspace() {
    if (parseInviteHash()) history.replaceState(null, "", location.pathname + location.search);
    bootAuth();
  },
});

function showView(view) {
  if (view === "members" && !isAdmin()) view = "review";
  const changed = state.view !== null && state.view !== view;
  state.view = view;
  for (const [route, source] of sourcePages) {
    const active = view === route;
    source.panel.hidden = !active;
    source.controller.setActive(active);
  }
  membersController.setActive(view === "members");
  backupController.setActive(view === "members" && isAdmin());
  aiSettingsController.setActive(view === "members" && isAdmin());
  overviewController.setActive(view === "overview");
  render();
  if (view === "approved") syncOdoo(state.rows);
  if (changed) {
    $("title").focus({ preventScroll: true });
    window.scrollTo(0, 0);
  }
}
function navigate(view) {
  if (view === "members" && !isAdmin()) view = "review";
  const hash = view === "overview" ? "" : "#" + view;
  if (location.hash !== hash) history.pushState(null, "", location.pathname + location.search + hash);
  showView(view);
}
function route() {
  if (!state.auth) return;
  let view = location.hash.slice(1);
  if (view === "members" && !isAdmin()) {
    view = "overview";
    history.replaceState(null, "", location.pathname + location.search);
  }
  const legacy = "sources/" + view;
  if (sourcePages.has(legacy)) {
    view = legacy;
    history.replaceState(null, "", "#" + view);
  } else if (view.startsWith("sources/") && !sourcePages.has(view)) {
    view = "sources";
    history.replaceState(null, "", "#sources");
  }
  const views = ["review", "sources", "approved", "clients"];
  showView(views.includes(view) || (view === "members" && isAdmin()) || sourcePages.has(view) ? view : "overview");
}
document.querySelectorAll("[data-view]").forEach(button => {
  button.onclick = () => navigate(button.dataset.view);
});
function openInbox() {
  $("sourceFilter").value = "";
  $("search").value = "";
  resetDimensionFilters();
  navigate("review");
}
document.querySelectorAll("[data-inbox]").forEach(button => { button.onclick = openInbox; });
$("sourceFilter").onchange = render;
for (const id of ["filterClient", "filterKind", "filterDirection", "filterCategory", "filterTag"]) {
  const node = $(id);
  if (node) node.onchange = render;
}
const clientHint = $("clientHint");
if (clientHint) clientHint.onchange = () => {
  state.clientHint = clientHintValue(clientHint.value, state.clients);
  paintClientHintStatus();
};
const discoverButton = $("discoverClients");
if (discoverButton) discoverButton.onclick = loadDiscovery;
const clientForm = $("clientForm");
if (clientForm) clientForm.onsubmit = async (event) => {
  event.preventDefault();
  if (!isAdmin() || clientSaving) return;
  const draft = clientDraft($("clientName").value, $("clientTaxId").value);
  $("clientNameErr").textContent = "";
  $("clientTaxIdErr").textContent = "";
  $("clientAlert").hidden = true;
  $("clientAlert").textContent = "";
  if (!draft.ok) {
    const err = $(draft.field === "name" ? "clientNameErr" : "clientTaxIdErr");
    err.textContent = draft.message;
    $(draft.field === "name" ? "clientName" : "clientTaxId").focus();
    return;
  }
  clientSaving = true;
  $("clientSubmit").disabled = true;
  try {
    const created = await post("/api/clients", draft.body);
    if (!state.auth) return;
    state.clients = mergeClient(state.clients, created);
    $("clientName").value = "";
    $("clientTaxId").value = "";
    paintClients();
    await loadClients();
    if (state.view === "review" || state.view === "approved" || state.view === "clients") render();
    toast(t("companyAdded", draft.body.name));
    $("clientName").focus();
  } catch (e) {
    if (!state.auth) return;
    $("clientAlert").hidden = false;
    $("clientAlert").textContent = e.message;
  } finally {
    clientSaving = false;
    if ($("clientSubmit")) $("clientSubmit").disabled = false;
  }
};
window.addEventListener("hashchange", () => {
  const inviteToken = parseInviteHash();
  if (inviteToken) {
    authController.openInvite(inviteToken, {
      initialized: true,
      authenticated: Boolean(state.auth),
      user: state.auth?.user || null,
    });
    return;
  }
  if (state.auth) {
    $("authView").hidden = true;
    $("appHeader").hidden = false;
    $("main").hidden = false;
    route();
  } else {
    bootAuth();
  }
});
document
  .querySelectorAll("[data-tab]")
  .forEach((b) => (b.onclick = () => displayTab(b.dataset.tab)));
document
  .querySelectorAll(".close")
  .forEach((b) => (b.onclick = () => b.closest("dialog").close()));
$("reviewDialog").addEventListener("close", () => {
  detailRequest++;
  state.selected = null;
  $("preview").replaceChildren();
  paintOdooPanel();
  resetReviewResolution();
});
$("odooSend").onclick = () => {
  const doc = state.selected;
  if (doc && doc.status === "approved") sendToOdoo(doc.id);
};
$("pick").onclick = chooseFiles;
$("files").onchange = () => {
  const files = [...$("files").files];
  if (!files.length) return;
  if (state.view === "sources") openInbox();
  upload(files);
};
$("drop").ondragover = (e) => {
  e.preventDefault();
  $("drop").classList.add("dragging");
};
$("drop").ondragleave = () => $("drop").classList.remove("dragging");
$("drop").ondrop = (e) => {
  e.preventDefault();
  $("drop").classList.remove("dragging");
  upload([...e.dataTransfer.files]);
};
$("samples").onclick = async () => {
  try {
    $("samples").disabled = true;
    const result = await post("/api/samples", {});
    await refresh();
    toast(
      t("loadedNewSample", result.filter((r) => !r.duplicate).length),
    );
  } catch (e) {
    toast(e.message);
  } finally {
    $("samples").disabled = false;
  }
};
$("search").oninput = render;
function paintMonthly(approved, filters) {
  const box = $("monthlyExport");
  if (!box) return;
  box.hidden = !approved;
  if (!approved) return;
  const monthly = state.monthly;
  const signature = state.rows
    .filter((d) => d.status === "approved")
    .map((d) => d.id + ":" + (d.revision ?? ""))
    .join(",");
  const path = exportPath("/api/export/months", filters);
  const key = sessionKey() + "|" + path + "|" + signature;
  if (key !== monthly.key) {
    monthly.key = key;
    loadMonths(path, key);
  }
  const list = monthly.months[monthly.basis] || [];
  monthly.month = pickMonth(list, monthly.month);
  const select = $("monthlyMonth");
  const listed = list.join(",");
  if (select.dataset.months !== listed) {
    select.dataset.months = listed;
    select.replaceChildren(
      ...(list.length ? list.map((month) => new Option(monthLabel(month), month)) : [new Option(t("noMonthsAvailable"), "")]),
    );
  }
  select.value = monthly.month;
  select.disabled = !list.length;
  box.querySelectorAll("[data-basis]").forEach((button) => {
    button.setAttribute("aria-pressed", String(button.dataset.basis === monthly.basis));
  });
  $("exportMonthly").disabled = !monthly.month;
}
async function loadMonths(path, key) {
  let months = normalizeMonths(null);
  try {
    months = normalizeMonths(await api(path));
  } catch {
    // The picker stays empty; the export buttons still report server errors.
  }
  if (state.monthly.key !== key) return;
  state.monthly.months = months;
  if (state.auth) render();
}
$("monthlyMonth").onchange = () => {
  state.monthly.month = $("monthlyMonth").value;
  render();
};
document.querySelectorAll("#monthlyExport [data-basis]").forEach((button) => {
  button.onclick = () => {
    state.monthly.basis = monthlyBasis(button.dataset.basis);
    render();
  };
});
$("exportMonthly").onclick = () => {
  const { month, basis } = state.monthly;
  if (!month) return;
  const base = exportPath("/api/export/monthly", readDimensionFilters());
  downloadExport(monthlyExportPath(base, month, basis), monthlyFilename(month, basis));
};
async function downloadExport(path, filename) {
  $("export").disabled = true;
  $("exportCsv").disabled = true;
  $("exportMonthly").disabled = true;
  try {
    const r = await fetch(path, { cache: "no-store" });
    if (r.status === 401) {
      handleUnauthorized(t("yourSessionExpiredOrYourAccount"));
      return;
    }
    if (!r.ok) {
      const data = await r.json().catch(() => ({}));
      throw Error(typeof data.detail === "string" ? serverMessage(data.detail) : t("exportFailed", r.status));
    }
    const blob = await r.blob();
    const url = URL.createObjectURL(blob);
    const link = element("a");
    link.href = url;
    link.download = filename;
    document.body.append(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  } catch (e) {
    toast(e.message || t("exportFailedTryAgainLater"));
  } finally {
    if (state.auth) render();
  }
}
$("export").onclick = () => downloadExport(exportPath("/api/export", readDimensionFilters()), "billdesk-reviewed.xlsx");
$("exportCsv").onclick = () => downloadExport(exportPath("/api/export.csv", readDimensionFilters()), "billdesk-reviewed.csv");
$("save").onclick = () => save(false);
$("edit").onsubmit = (e) => {
  e.preventDefault();
  save(true);
};
$("reloadDoc").onclick = () => openReview(state.selected.id);
$("suggest").onclick = async () => {
  const doc = state.selected;
  $("suggest").disabled = true;
  $("suggest").textContent = t("generatingSuggestions");
  try {
    const r = await post("/api/docs/" + doc.id + "/suggest", {});
    if (state.selected !== doc) return;
    const basis = $("categoryBasis");
    if (r.manual || state.categoryManual) {
      state.categoryManual = true;
      if (basis) basis.textContent = classificationReason(r.basis) || t("keptTheManuallySelectedExpenseCategory");
      $("formMsg").textContent = classificationReason(r.basis) || t("keptTheManuallySelectedExpenseCategory");
      return;
    }
    for (const [k, v] of Object.entries(r.fields || {})) {
      if (k === "category") continue;
      if ($("f-" + k) && !$("f-" + k).value) $("f-" + k).value = v;
    }
    $("f-client_id").dispatchEvent(new Event("change"));
    const category = r.category || (r.fields && r.fields.category) || "";
    if ($("f-category") && !$("f-category").value && category) $("f-category").value = category;
    if (basis) basis.textContent = classificationReason(r.basis) || "";
    $("formMsg").textContent = classificationReason(r.basis) || t("checkedBlankFieldsVerifyAgainstThe");
  } catch (e) {
    if (state.selected === doc) $("formMsg").textContent = e.message;
  } finally {
    if (state.selected === doc) {
      $("suggest").disabled = false;
      $("suggest").textContent = t("suggestCategory");
    }
  }
};
function aiFormValues() {
  const values = {};
  for (const key of AI_FILLABLE) {
    const input = $("f-" + key);
    if (input && !input.disabled) values[key] = input.value.trim();
  }
  return values;
}
function clearAiMark(input) {
  const wrap = input.closest(".field");
  if (!wrap?.classList.contains("ai-filled")) return;
  wrap.classList.remove("ai-filled");
  wrap.querySelectorAll(".ai-tag, .ai-evidence").forEach((node) => node.remove());
}
function markAiFilled(input, evidence) {
  const wrap = input.closest(".field");
  if (!wrap) return;
  clearAiMark(input);
  wrap.classList.add("ai-filled");
  const tag = element("span", t("aiSuggestion"));
  tag.className = "ai-tag";
  wrap.querySelector("label")?.append(tag);
  if (evidence) {
    const note = element("small", t("originalText", evidence));
    note.className = "ai-evidence";
    input.after(note);
  }
  const clear = () => clearAiMark(input);
  input.addEventListener("input", clear, { once: true });
  input.addEventListener("change", clear, { once: true });
}
$("aiFill").onclick = async () => {
  const doc = state.selected;
  if (!doc) return;
  const blank = blankKeys(aiFormValues());
  $("aiAnalysis")?.remove();
  $("aiFill").disabled = true;
  $("aiFill").textContent = t("fillingFields");
  try {
    const r = await post("/api/docs/" + doc.id + "/ai-fill", { blank });
    if (state.selected !== doc) return;
    const { values, applied } = applyFill(aiFormValues(), r, categories);
    let count = 0;
    for (const key of applied) {
      const input = $("f-" + key);
      input.value = values[key];
      // A date input silently drops values it cannot parse.
      if (input.value !== values[key]) continue;
      markAiFilled(input, r.evidence?.[key] || "");
      if (key === "category" && $("categoryBasis")) $("categoryBasis").textContent = "";
      count++;
    }
    const select = $("f-client_id");
    if (applied.length) $("f-client_id").dispatchEvent(new Event("change"));
    showAnalysis(r, $("fields"), select, (id) => {
      if (state.selected !== doc || select.disabled) return;
      select.value = id;
      $("confirmClient").checked = false;
      $("rememberRule").checked = false;
      select.dispatchEvent(new Event("change", { bubbles: true }));
      select.focus();
    });
    $("formMsg").textContent = fillMessage(r, count);
  } catch (e) {
    if (state.selected === doc) $("formMsg").textContent = e.message;
  } finally {
    if (state.selected === doc) {
      $("aiFill").disabled = false;
      $("aiFill").textContent = t("aiAutofillAndAnalysis");
    }
  }
};
let inviteRequest = 0;
let expiryTimer;

function clearInvitation(message = "") {
  clearTimeout(expiryTimer);
  state.invitation = null;
  $("pairQr").removeAttribute("src");
  $("pairCode").textContent = "";
  $("inviteBox").hidden = true;
  $("pairMsg").textContent = message;
}

async function generateInvitation(reuse) {
  const request = ++inviteRequest;
  clearInvitation(t("generatingPairingQrCode"));
  $("invite").disabled = true;
  try {
    const invite = await post("/api/devices/invite" + (reuse ? "?reuse=true" : ""), {});
    if (request !== inviteRequest) return;
    state.invitation = invite;
    $("address").value = invite.address;
    $("pairCode").textContent = (invite.pin + invite.code).match(/.{4}/g).join("-");
    $("pairQr").src = invite.qr_image;
    const expires = new Date(Date.now() + invite.expires_in * 1000);
    const time = expires.toLocaleTimeString(locale, {hour:"2-digit", minute:"2-digit", second:"2-digit", hour12:false});
    $("pairExpiry").textContent = t("validUntilForOneDeviceOnly", time);
    $("inviteBox").hidden = false;
    $("pairMsg").textContent = "";
    expiryTimer = setTimeout(() => clearInvitation(t("qrCodeExpiredGenerateANew")), invite.expires_in * 1000);
  } catch(e) {
    if (request === inviteRequest) clearInvitation(e.message);
  } finally {
    if (request === inviteRequest) $("invite").disabled = false;
  }
}

function openPairing() {
  if (!isAdmin()) return;
  $("manualPair").open = false;
  $("pairDialog").showModal();
  generateInvitation(true);
  showDevices().catch(e => {if ($("pairDialog").open) $("pairMsg").textContent = e.message;});
}
$("connect").onclick = openPairing;
$("invite").onclick = () => generateInvitation(false);
$("pairDialog").addEventListener("close", () => {
  inviteRequest++;
  clearInvitation();
});
$("copyPair").onclick = async () => {
  const invite = state.invitation;
  if (!invite) return;
  try {
    await navigator.clipboard.writeText(invite.link);
    if (state.invitation === invite) $("pairMsg").textContent = t("copiedPasteIntoTheAddressField");
  } catch {
    if (state.invitation === invite) $("pairMsg").textContent = t("copyTheAddressAndPairingCode");
  }
};
function stopPolling() {
  if (pollTimer !== null) {
    clearInterval(pollTimer);
    pollTimer = null;
  }
}

function startPolling() {
  stopPolling();
  pollTimer = setInterval(() => {
    if (!document.hidden && state.auth) {
      refresh();
      if ($("pairDialog").open && isAdmin()) showDevices().catch(() => {});
    }
  }, 3500);
}

function teardownWorkspace() {
  appearance.clear();
  paintReviewProgress([]);
  ruleCenter.clear();
  endImportSession();
  stopPolling();
  listRequest++;
  detailRequest++;
  inviteRequest++;
  invalidateOdoo();
  state.auth = null;
  state.rows = [];
  state.monthly = { key: "", months: normalizeMonths(null), month: "", basis: "invoice_date" };
  state.selected = null;
  state.view = null;
  if ($("reviewDialog").open) $("reviewDialog").close();
  if ($("pairDialog").open) $("pairDialog").close();
  clearInvitation();
  for (const source of sourcePages.values()) {
    source.panel.hidden = true;
    source.controller.setActive(false);
  }
  backupController.setActive(false);
  membersController.clear();
  aiSettingsController.clear();
  overviewController.clear();
  $("membersPanel").hidden = true;
  clearClientSession();
  const clientsPanel = $("clientsPanel");
  if (clientsPanel) clientsPanel.hidden = true;
  $("rows").replaceChildren();
  $("preview").classList.remove("file-original", "multi-original");
  $("preview").replaceChildren();
  $("devices").replaceChildren();
  $("count").textContent = "—";
  $("sum").classList.remove("currency-totals");
  $("sum").textContent = "—";
  $("net").textContent = "";
  $("accountBadge").textContent = "";
  $("accountBadge").removeAttribute("title");
  $("navMembers").hidden = true;
  $("connect").hidden = true;
  sourceDirectory.setAdmin(false);
}

async function handleUnauthorized(notice) {
  if (authRedirecting || !state.auth) return;
  authRedirecting = true;
  teardownWorkspace();
  let initialized = true;
  try {
    const status = await api("/api/auth/status", { skipAuthReset: true });
    initialized = Boolean(status.initialized);
  } catch { /* Keep initialized=true fallback when status probe fails. */ }
  authController.showGate({ isInitialized: initialized, notice });
  authRedirecting = false;
}

function enterWorkspace(session, { cleanHash = false } = {}) {
  appearance.enter(session);
  paintReviewProgress(state.rows);
  endImportSession();
  invalidateOdoo();
  state.auth = { user: session.user, workspace: session.workspace };
  clearClientSession();
  const admin = isAdmin();
  $("navMembers").hidden = !admin;
  $("connect").hidden = !admin;
  sourceDirectory.setAdmin(admin);
  $("accountBadge").textContent = session.user.email + (admin ? t("admin") : "");
  $("accountBadge").title = session.user.email;
  $("authView").hidden = true;
  $("appHeader").hidden = false;
  $("main").hidden = false;
  if (cleanHash || parseInviteHash()) {
    history.replaceState(null, "", location.pathname + location.search);
  }
  route();
  refresh();
  loadClients();
  startPolling();
}

async function logoutUser({ showGateAfter = true, notice = "" } = {}) {
  try {
    await post("/api/auth/logout", {}, { skipAuthReset: true });
  } catch {
    toast(t("couldnTConfirmSignOutReconnect"));
    return false;
  }
  teardownWorkspace();
  if (showGateAfter) {
    authController.showGate({ isInitialized: true, notice });
  }
  return true;
}

async function bootAuth() {
  authController.showLoading();
  try {
    const status = await api("/api/auth/status", { skipAuthReset: true });
    authController.setInitialized(status.initialized);
    const inviteToken = parseInviteHash();
    if (inviteToken) {
      await authController.openInvite(inviteToken, status);
      return;
    }
    if (status.authenticated && status.user) {
      enterWorkspace(status);
    } else {
      authController.showGate({ isInitialized: Boolean(status.initialized) });
    }
  } catch (err) {
    authController.showGate({
      isInitialized: true,
      notice: err.message || t("canTConnectToTheWorkspace"),
    });
  }
}

$("logout").onclick = () => logoutUser({ showGateAfter: true, notice: t("signedOut") });

$("today").textContent = new Intl.DateTimeFormat(locale, {
  year: "numeric",
  month: "long",
  day: "numeric",
  weekday: "long",
}).format(new Date());
drawReceipt();
bootAuth();
document.addEventListener("visibilitychange", () => {
  if (!document.hidden && state.auth) refresh();
});
