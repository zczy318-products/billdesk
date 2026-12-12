import { categoryLabel, invoiceKindLabel, categoryValues, locale, t } from "./i18n.js";
// Ledger-owner helpers for the shared workspace UI.
// A client owns one ledger. Tags name unrelated projects and never copy an amount.

export const CATEGORIES = categoryValues;

const CLASSIFICATION_STATUSES = ["matched", "unassigned", "ambiguous", "conflict", "manual"];

export const STATUS_LABELS = {
  matched: t("assignedAutomatically"),
  unassigned: t("unassigned"),
  ambiguous: t("multipleMatches"),
  conflict: t("conflictsWithSpecifiedCompany"),
  manual: t("confirmedManually"),
};

export function fieldText(value) {
  return String(value ?? "").trim();
}

function positiveId(value) {
  if (typeof value === "boolean" || value == null || value === "") return null;
  const id = typeof value === "number"
    ? value
    : typeof value === "string" && /^\d+$/.test(value)
      ? Number(value)
      : Number.NaN;
  if (!Number.isInteger(id) || id <= 0) return null;
  return id;
}

export function normalizeClients(payload) {
  const rows = Array.isArray(payload?.clients) ? payload.clients : [];
  const seen = new Set();
  const clients = [];
  for (const row of rows) {
    const id = positiveId(row?.id);
    if (id == null || seen.has(id)) continue;
    seen.add(id);
    clients.push({
      id,
      name: typeof row?.name === "string" ? row.name : String(row?.name ?? ""),
      tax_id: typeof row?.tax_id === "string" ? row.tax_id : String(row?.tax_id ?? ""),
      active: row?.active !== false,
      ...(row?.is_default ? { is_default: true } : {}),
    });
  }
  return clients;
}

// Pickers offer active clients. Deactivated ones still name the invoices they own.
export function activeClients(clients) {
  return sortedClients((clients || []).filter((client) => client.active !== false));
}

export function catalogOrder(clients) {
  return [...activeClients(clients), ...sortedClients((clients || []).filter((client) => client.active === false))];
}

export const QUEUE_KINDS = [
  ["attribution", t("assignmentConflict")],
  ["duplicate", t("possibleDuplicate")],
  ["amount", t("amountMismatch")],
  ["missing", t("missingFields")],
  ["kind", t("invoiceType")],
  ["failed", t("recognitionFailed")],
  ["other", t("other")],
];

export function normalizeQueue(payload) {
  const items = [];
  for (const row of Array.isArray(payload?.items) ? payload.items : []) {
    const id = positiveId(row?.id);
    if (id == null) continue;
    items.push({
      id,
      kinds: Array.isArray(row.kinds) ? row.kinds.map(String) : [],
      issues: Array.isArray(row.issues) ? row.issues.map(String) : [],
    });
  }
  return items;
}

export function queueChips(items) {
  const chips = [];
  for (const [kind, label] of QUEUE_KINDS) {
    const count = items.filter((item) => item.kinds.includes(kind)).length;
    if (count) chips.push({ kind, label, count });
  }
  return chips;
}

export function queueIds(items, kind) {
  return items.filter((item) => item.kinds.includes(kind)).map((item) => item.id);
}

// The next invoice to open after one in the queue is handled. Order follows the queue.
export function nextQueued(ids, currentId) {
  const at = ids.indexOf(currentId);
  const rest = at < 0 ? ids : [...ids.slice(at + 1), ...ids.slice(0, at)];
  return rest.find((id) => id !== currentId) ?? null;
}

export const ROLE_LABELS = { buyer: t("buyer"), seller: t("seller") };

export function selectableDocs(candidate) {
  return (candidate?.docs || []).filter((doc) => !doc.locked);
}

// Rows with a note (the other side is also a client) start unticked and need an explicit tick.
export function defaultChecked(candidate) {
  return selectableDocs(candidate).filter((doc) => !fieldText(doc.note)).map((doc) => doc.id);
}

export function assignRequest(candidate, chosenIds) {
  const chosen = new Set(chosenIds);
  const picked = selectableDocs(candidate).filter((doc) => chosen.has(doc.id));
  const docs = picked.map((doc) => ({ id: doc.id, revision: doc.revision }));
  if (!docs.length) return null;
  const body = positiveId(candidate.client_id) != null
    ? { client_id: candidate.client_id, docs }
    : { name: fieldText(candidate.name), tax_id: fieldText(candidate.tax_id), docs };
  if (picked.some((doc) => fieldText(doc.note))) body.allow_two_client = true;
  return body;
}

export function assignSummary(result) {
  const assigned = Array.isArray(result?.assigned) ? result.assigned.length : 0;
  const skipped = Array.isArray(result?.skipped) ? result.skipped : [];
  const name = fieldText(result?.client?.name);
  let text = t("assignedInvoiceTo", assigned, name);
  if (skipped.length) text += t("skipped", skipped.length, [...new Set(skipped.map((item) => item.reason))].join(t("summarySeparator")));
  return text;
}

export function clientById(clients, id) {
  const key = positiveId(id);
  if (key == null) return null;
  return (clients || []).find((client) => client.id === key) || null;
}

export function clientLabel(client) {
  const name = fieldText(client?.name);
  return name || t("unnamedCompany", client.id);
}

export function sortedClients(clients) {
  return [...(clients || [])].sort(
    (a, b) => a.name.localeCompare(b.name, locale) || a.id - b.id,
  );
}

export function mergeClient(clients, created) {
  const [client] = normalizeClients({ clients: [created] });
  if (!client) return [...(clients || [])];
  return sortedClients([...(clients || []).filter((item) => item.id !== client.id), client]);
}

export function clientDraft(name, taxId) {
  const nextName = fieldText(name);
  const nextTax = fieldText(taxId);
  if (!nextName) return { ok: false, field: "name", message: t("enterACompanyName") };
  if (nextName.length > 80) return { ok: false, field: "name", message: t("companyNameIsTooLong") };
  if (nextTax.length > 64) return { ok: false, field: "tax_id", message: t("taxIdIsTooLong") };
  return { ok: true, body: { name: nextName, tax_id: nextTax } };
}

export function clientHintValue(hint, clients) {
  const client = clientById(clients, hint);
  return client ? String(client.id) : "";
}

export function appendClientHint(form, hint, clients) {
  const value = clientHintValue(hint, clients);
  if (!value) return "";
  form.append("client_hint", value);
  return value;
}

export function splitTags(value) {
  const seen = new Set();
  const tags = [];
  for (const part of String(value ?? "").split(/[,，]/)) {
    const tag = part.trim().replace(/\s+/g, " ");
    if (!tag || seen.has(tag)) continue;
    seen.add(tag);
    tags.push(tag);
  }
  return tags;
}

export function joinTags(value) {
  return splitTags(value).join(", ");
}

export function directionLabel(value) {
  const text = fieldText(value);
  if (text === "purchase") return t("purchase");
  if (text === "sale") return t("sale");
  return text;
}

export function classificationOf(doc) {
  const raw = doc?.classification;
  const status = CLASSIFICATION_STATUSES.includes(raw?.status) ? raw.status : "unassigned";
  const seen = new Set();
  const candidates = [];
  for (const item of Array.isArray(raw?.candidates) ? raw.candidates : []) {
    const id = positiveId(item?.id);
    if (id == null || seen.has(id)) continue;
    seen.add(id);
    candidates.push({
      id,
      name: typeof item?.name === "string" ? item.name : String(item?.name ?? ""),
    });
  }
  const hint = raw && Object.prototype.hasOwnProperty.call(raw, "hint_id")
    ? positiveId(raw.hint_id)
    : null;
  return {
    status,
    reason: typeof raw?.reason === "string" ? raw.reason : String(raw?.reason ?? ""),
    candidates,
    hint_id: hint,
  };
}

export function attributionView(doc, clients) {
  const info = classificationOf(doc);
  const fields = doc?.fields || {};
  const clientId = fieldText(fields.client_id);
  const known = clientById(clients, clientId);
  const storedName = fieldText(fields.client_name);
  const title = known ? clientLabel(known) : storedName || (clientId ? t("companyById", clientId) : t("unassigned"));
  let hintName = "";
  if (info.hint_id) {
    const known = clientById(clients, info.hint_id);
    const candidate = info.candidates.find((item) => item.id === info.hint_id);
    if (known) hintName = clientLabel(known);
    else if (candidate && fieldText(candidate.name)) hintName = fieldText(candidate.name);
    else hintName = t("companyById", info.hint_id);
  }
  const warning = info.status === "conflict"
    ? (hintName
      ? t("theImportHintDiffersFromThe", hintName)
      : t("theSpecifiedAndDetectedCompaniesDiffer"))
    : info.status === "ambiguous"
      ? t("multipleCompaniesMatchSelectAndConfirm")
      : "";
  return {
    ...info,
    title,
    hintName,
    warning,
    statusLabel: STATUS_LABELS[info.status],
    needsConfirm: info.status === "conflict" || info.status === "ambiguous",
  };
}

export function ledgerMeta(fields) {
  const parts = [];
  const direction = directionLabel(fields?.direction);
  if (direction === t("purchase") || direction === t("sale")) parts.push(direction);
  const kind = fieldText(fields?.invoice_kind);
  if (kind) parts.push(invoiceKindLabel(kind));
  const category = fieldText(fields?.category);
  if (category) parts.push(categoryLabel(category));
  const tags = joinTags(fields?.tags);
  if (tags) parts.push(tags);
  return parts.join(" · ");
}

export function categoryOptions(current) {
  const values = [...CATEGORIES];
  const extra = fieldText(current);
  if (extra && !values.includes(extra)) values.push(extra);
  return values;
}

export function categoryChoices(docs) {
  const extras = [];
  const seen = new Set(CATEGORIES);
  for (const doc of docs || []) {
    const category = fieldText(doc?.fields?.category);
    if (!category || seen.has(category)) continue;
    seen.add(category);
    extras.push(category);
  }
  extras.sort((a, b) => a.localeCompare(b, locale));
  return [...CATEGORIES, ...extras];
}

export function distinctValues(docs, read) {
  const values = new Set();
  for (const doc of docs || []) {
    const value = fieldText(read(doc));
    if (value) values.add(value);
  }
  return [...values].sort((a, b) => a.localeCompare(b, locale));
}

export function tagChoices(docs) {
  const tags = new Set();
  for (const doc of docs || []) {
    for (const tag of splitTags(doc?.fields?.tags)) tags.add(tag);
  }
  return [...tags].sort((a, b) => a.localeCompare(b, locale));
}

export function clientFilterEntries(clients, docs) {
  const entries = [["", t("allCompanies")], ["__unassigned__", t("unassigned")]];
  const seen = new Set();
  for (const client of sortedClients(clients)) {
    seen.add(String(client.id));
    entries.push([String(client.id), clientLabel(client)]);
  }
  for (const doc of docs || []) {
    const id = fieldText(doc?.fields?.client_id);
    if (!id || seen.has(id) || !positiveId(id)) continue;
    seen.add(id);
    const name = fieldText(doc?.fields?.client_name);
    entries.push([id, name || t("companyById", id)]);
  }
  return entries;
}

// Missing keys are omitted. Empty sentinels stay present so they do not mean "no filter".
export function activeFilters(input) {
  const filters = {};
  const client = fieldText(input?.client_id);
  if (client) filters.client_id = client;
  const kind = fieldText(input?.invoice_kind);
  if (kind) filters.invoice_kind = kind;
  const direction = fieldText(input?.direction);
  if (direction) filters.direction = direction;
  const category = fieldText(input?.category);
  if (category) filters.category = category;
  const tag = fieldText(input?.tag);
  if (tag) filters.tag = tag;
  return filters;
}

export function matchesFilters(doc, filters) {
  const fields = doc?.fields || {};
  if (Object.prototype.hasOwnProperty.call(filters, "client_id")) {
    const id = fieldText(fields.client_id);
    if (filters.client_id === "__unassigned__") {
      if (id) return false;
    } else if (id !== String(filters.client_id)) return false;
  }
  if (Object.prototype.hasOwnProperty.call(filters, "invoice_kind")
    && fieldText(fields.invoice_kind) !== filters.invoice_kind) return false;
  if (Object.prototype.hasOwnProperty.call(filters, "direction")) {
    const direction = fieldText(fields.direction);
    if (filters.direction === "__blank__") {
      if (direction) return false;
    } else if (direction !== filters.direction) return false;
  }
  if (Object.prototype.hasOwnProperty.call(filters, "category")
    && fieldText(fields.category) !== filters.category) return false;
  if (Object.prototype.hasOwnProperty.call(filters, "tag")
    && !splitTags(fields.tags).includes(filters.tag)) return false;
  return true;
}

// Assigned rows only. Empty and the unassigned sentinel never belong to a client.
export function clientInvoices(rows, clientId) {
  const id = fieldText(clientId);
  if (!positiveId(id)) return [];
  const matched = [];
  for (const row of rows || []) {
    if (fieldText(row?.fields?.client_id) !== id) continue;
    matched.push(row);
  }
  return matched;
}

export function clientInvoiceCounts(rows) {
  let pending = 0;
  let approved = 0;
  for (const row of rows || []) {
    if (row?.status === "approved") approved += 1;
    else pending += 1;
  }
  return { pending, approved, total: pending + approved };
}

export function exportPath(path, filters) {
  const params = new URLSearchParams();
  if (filters?.client_id === "__unassigned__") params.append("client_id", "");
  else if (filters?.client_id) params.append("client_id", String(filters.client_id));
  if (filters?.invoice_kind) params.append("invoice_kind", filters.invoice_kind);
  if (filters?.direction === "__blank__") params.append("direction", "");
  else if (filters?.direction) params.append("direction", filters.direction);
  if (filters?.category) params.append("category", filters.category);
  if (filters?.tag) params.append("tag", filters.tag);
  const query = params.toString();
  return query ? path + "?" + query : path;
}

export function applyLedgerFields(fields, stored, clients) {
  const next = { ...(fields || {}) };
  const rawId = fieldText(next.client_id);
  const storedId = fieldText(stored?.client_id);
  if (!rawId) {
    next.client_id = "";
    next.client_name = "";
  } else {
    const client = clientById(clients, rawId);
    next.client_id = client ? String(client.id) : rawId;
    if (client) next.client_name = client.name;
    else if (rawId === storedId) next.client_name = typeof stored?.client_name === "string" ? stored.client_name : "";
    else next.client_name = "";
  }
  next.direction = fieldText(next.direction);
  next.invoice_kind = fieldText(next.invoice_kind);
  next.tags = joinTags(next.tags);
  next.category = fieldText(next.category);
  return next;
}

export function rememberRuleRequest({ optedIn, clientId, clients, supplier, keyword }) {
  if (!optedIn) return { send: false, ok: true, focus: "", message: "", keyword: "" };
  if (!clientById(clients, clientId)) {
    return { send: false, ok: false, focus: "client", message: t("selectAnExistingCompanyBeforeSaving"), keyword: "" };
  }
  if (!fieldText(supplier)) {
    return { send: false, ok: false, focus: "supplier", message: t("enterASupplierToSaveA"), keyword: "" };
  }
  const word = fieldText(keyword);
  if (!word) {
    return { send: false, ok: false, focus: "keyword", message: t("enterARuleKeyword"), keyword: "" };
  }
  return { send: true, ok: true, focus: "", message: "", keyword: word };
}

// confirm_client and remember_rule are sent only after an explicit check.
export function reviewDecision({
  classification,
  storedClientId,
  selectedClientId,
  confirm,
  approve,
  remember,
}) {
  const stored = fieldText(storedClientId);
  const selected = fieldText(selectedClientId);
  const changed = selected !== stored;
  const unresolved = classification?.status === "conflict" || classification?.status === "ambiguous";
  if ((unresolved || changed) && !confirm && (approve || changed)) {
    return {
      ok: false,
      focus: "confirm",
      message: unresolved
        ? t("selectACompanyAndCheckThe")
        : t("checkTheBoxToConfirmReassignment"),
    };
  }
  if (!remember?.ok) {
    return { ok: false, focus: remember?.focus || "keyword", message: remember?.message || t("unableToSaveRule") };
  }
  const extras = {};
  if (confirm) extras.confirm_client = true;
  if (remember.send) {
    extras.remember_rule = true;
    extras.rule_keyword = remember.keyword;
  }
  return { ok: true, extras, message: "" };
}

export const expenseKinds = {
  '': t("companyExpense"), personal: t("billedToIndividual"), advance: t("paidUpfrontByIndividual"),
  personal_advance: t("billedToAndPaidByIndividual"), pending: t("unassignedExpense"),
};

export function suggestedOwner(doc, clients) {
  const info = doc.classification || {};
  if (doc.status !== 'review' || doc.fields.client_id || doc.fields.client_name?.trim() || doc.fields.expense_kind ||
      info.status !== 'unassigned' || info.hint_id || info.candidates?.length) return '';
  return String(clients.find(c => c.active && c.is_default)?.id || '');
}

export function directionFor(client, fields) {
  if (!client) return '';
  const norm = text => String(text || '').normalize('NFKC').replace(/\s/g, '').toLowerCase();
  const matches = side => {
    const tax = norm(fields[side + '_tax_id']);
    if (tax && client.tax_id) return tax === norm(client.tax_id);
    return !!client.name && norm(client.name) === norm(fields[side]);
  };
  const buyer = matches('buyer'), seller = matches('supplier');
  return buyer === seller ? '' : buyer ? 'purchase' : 'sale';
}
