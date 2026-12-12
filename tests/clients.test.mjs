import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

import {
  CATEGORIES,
  directionFor,
  suggestedOwner,
  activeFilters,
  appendClientHint,
  applyLedgerFields,
  attributionView,
  categoryChoices,
  categoryOptions,
  classificationOf,
  clientDraft,
  clientFilterEntries,
  clientInvoiceCounts,
  clientInvoices,
  exportPath,
  joinTags,
  matchesFilters,
  mergeClient,
  normalizeClients,
  rememberRuleRequest,
  reviewDecision,
  splitTags,
} from "../static/clients.js";

const hostile = "<img src=x onerror=alert(1)>";

test("cloud category is available once", () => {
  assert.equal(CATEGORIES.filter((item) => item === "云服务费").length, 1);
  assert.deepEqual(categoryOptions("云服务费").filter((item) => item === "云服务费"), ["云服务费"]);
  const choices = categoryChoices([
    { fields: { category: "云服务费" } },
    { fields: { category: "办公采购" } },
    { fields: { category: "自定义" } },
    { fields: { category: "自定义" } },
  ]);
  assert.equal(choices.filter((item) => item === "云服务费").length, 1);
  assert.equal(choices.filter((item) => item === "自定义").length, 1);
});

test("clients keep server strings and drop bad rows", () => {
  const clients = normalizeClients({
    clients: [
      { id: 2, name: hostile, tax_id: "A&B" },
      { id: "2", name: "duplicate", tax_id: "X" },
      { id: 0, name: "zero", tax_id: "0" },
      { id: 1.5, name: "float", tax_id: "F" },
      { id: true, name: "bool", tax_id: "B" },
      { id: 4, name: "丁", tax_id: "9144" },
    ],
  });
  assert.deepEqual(clients.map((client) => client.id), [2, 4]);
  assert.equal(clients[0].name, hostile);
  assert.equal(clients[0].tax_id, "A&B");
  assert.deepEqual(mergeClient(clients, { id: 4, name: "丁公司", tax_id: "9144" }).find((c) => c.id === 4).name, "丁公司");
});

test("client draft requires a name and preserves an absent tax ID", () => {
  assert.equal(clientDraft("  ", "9133").ok, false);
  assert.deepEqual(clientDraft("甲公司", "  ").body, {name: "甲公司", tax_id: ""});
  assert.deepEqual(clientDraft(" 甲公司 ", " 9133 "), { ok: true, body: { name: "甲公司", tax_id: "9133" } });
});

test("batch hint is optional and never uses an unknown client", () => {
  const clients = [{ id: 3, name: "丙", tax_id: "9" }];
  const empty = new FormData();
  assert.equal(appendClientHint(empty, "", clients), "");
  assert.equal([...empty.keys()].length, 0);
  const stale = new FormData();
  assert.equal(appendClientHint(stale, "8", clients), "");
  const form = new FormData();
  assert.equal(appendClientHint(form, "3", clients), "3");
  assert.equal(form.get("client_hint"), "3");
});

test("tags are exact tokens and are counted once", () => {
  assert.deepEqual(splitTags(" 华东, 华东，一期 , 云服务费 "), ["华东", "一期", "云服务费"]);
  assert.equal(joinTags("华东,华东"), "华东");
  const doc = { fields: { tags: "华东项目, 一期" } };
  assert.equal(matchesFilters(doc, { tag: "华东" }), false);
  assert.equal(matchesFilters(doc, { tag: "一期" }), true);
});

test("filters combine with AND and missing export params stay absent", () => {
  const doc = {
    fields: {
      client_id: "2",
      invoice_kind: "增值税专用发票",
      direction: "purchase",
      category: "云服务费",
      tags: "华东, 一期",
    },
  };
  const filters = activeFilters({
    client_id: "2",
    invoice_kind: "增值税专用发票",
    direction: "purchase",
    category: "云服务费",
    tag: "一期",
  });
  assert.equal(matchesFilters(doc, filters), true);
  assert.equal(matchesFilters(doc, { ...filters, category: "办公采购" }), false);
  assert.equal(matchesFilters({ fields: { client_id: "" } }, { client_id: "__unassigned__" }), true);
  assert.equal(matchesFilters(doc, { client_id: "__unassigned__" }), false);
  assert.equal(matchesFilters({ fields: { direction: "" } }, { direction: "__blank__" }), true);
  assert.equal(exportPath("/api/export", {}), "/api/export");
  assert.equal(exportPath("/api/export.csv", {}), "/api/export.csv");
  const path = exportPath("/api/export", filters);
  const params = new URL(path, "http://ledger.local").searchParams;
  assert.deepEqual([...params.keys()], ["client_id", "invoice_kind", "direction", "category", "tag"]);
  assert.equal(params.get("category"), "云服务费");
  assert.equal(exportPath("/api/export", { client_id: "__unassigned__", direction: "__blank__" }), "/api/export?client_id=&direction=");
  assert.equal(Object.keys(activeFilters({})).length, 0);
});

test("attribution keeps untrusted text and shows conflict without switching", () => {
  const doc = {
    fields: { client_id: "2", client_name: hostile },
    classification: {
      status: "conflict",
      reason: "税号指向乙，导入提示为甲",
      hint_id: 1,
      candidates: [
        { id: 1, name: "甲<script>" },
        { id: 1, name: "重复" },
        { id: "nope", name: "坏" },
      ],
    },
  };
  const view = attributionView(doc, [{ id: 1, name: "甲公司", tax_id: "1" }]);
  assert.equal(view.status, "conflict");
  assert.equal(view.title, hostile);
  assert.equal(view.hintName, "甲公司");
  assert.equal(view.candidates.length, 1);
  assert.equal(view.candidates[0].name, "甲<script>");
  assert.match(view.warning, /不会自动改记/);
  assert.equal(classificationOf({}).status, "unassigned");
  assert.equal(classificationOf({ classification: { status: "manual", reason: "会计确认" } }).hint_id, null);
});

test("review never resolves a conflict unless the person confirms", () => {
  const conflict = classificationOf({
    classification: { status: "conflict", reason: "不一致", hint_id: 1, candidates: [{ id: 2, name: "乙" }] },
  });
  const blocked = reviewDecision({
    classification: conflict,
    storedClientId: "2",
    selectedClientId: "1",
    confirm: false,
    approve: true,
    remember: { send: false, ok: true, message: "" },
  });
  assert.equal(blocked.ok, false);
  assert.equal(blocked.extras, undefined);
  const draft = reviewDecision({
    classification: conflict,
    storedClientId: "2",
    selectedClientId: "2",
    confirm: false,
    approve: false,
    remember: { send: false, ok: true, message: "" },
  });
  assert.equal(draft.ok, true);
  assert.deepEqual(draft.extras, {});
  const confirmed = reviewDecision({
    classification: conflict,
    storedClientId: "2",
    selectedClientId: "1",
    confirm: true,
    approve: true,
    remember: { send: false, ok: true, message: "" },
  });
  assert.deepEqual(confirmed.extras, { confirm_client: true });
});

test("remember rule requires an explicit opt-in, active client, supplier, and keyword", () => {
  const clients = [{ id: 2, name: "乙", tax_id: "9" }];
  assert.deepEqual(
    rememberRuleRequest({ optedIn: false, clientId: "", clients, supplier: "", keyword: "" }),
    { send: false, ok: true, focus: "", message: "", keyword: "" },
  );
  assert.equal(rememberRuleRequest({ optedIn: true, clientId: "9", clients, supplier: "阿里云", keyword: "云服务器" }).ok, false);
  assert.equal(rememberRuleRequest({ optedIn: true, clientId: "2", clients, supplier: "  ", keyword: "云服务器" }).ok, false);
  assert.equal(rememberRuleRequest({ optedIn: true, clientId: "2", clients, supplier: "阿里云", keyword: " " }).ok, false);
  const ready = rememberRuleRequest({ optedIn: true, clientId: "2", clients, supplier: "阿里云", keyword: " 云服务器 " });
  assert.equal(ready.keyword, "云服务器");
  const decision = reviewDecision({
    classification: { status: "matched" },
    storedClientId: "2",
    selectedClientId: "2",
    confirm: false,
    approve: false,
    remember: ready,
  });
  assert.deepEqual(decision.extras, { remember_rule: true, rule_keyword: "云服务器" });
});

test("ledger fields echo the chosen client without inventing a name", () => {
  const fields = applyLedgerFields(
    { client_id: "2", direction: "sale", invoice_kind: " 电子发票 ", category: "云服务费", tags: "一期,一期" },
    { client_id: "2", client_name: "旧名" },
    [{ id: 2, name: "乙公司", tax_id: "9" }],
  );
  assert.equal(fields.client_name, "乙公司");
  assert.equal(fields.client_id, "2");
  assert.equal(fields.direction, "sale");
  assert.equal(fields.tags, "一期");
  const kept = applyLedgerFields(
    { client_id: "8", direction: "purchase" },
    { client_id: "8", client_name: hostile },
    [],
  );
  assert.equal(kept.client_name, hostile);
  const cleared = applyLedgerFields({ client_id: "" }, { client_id: "8", client_name: "乙" }, []);
  assert.equal(cleared.client_id, "");
  assert.equal(cleared.client_name, "");
});

test("client invoices are exact client_id rows, pending and approved together", () => {
  const rows = [
    { id: 1, status: "approved", fields: { client_id: "2", number: "A1", supplier: "甲", total: "10.00", currency: "CNY" } },
    { id: 2, status: "review", fields: { client_id: 2, number: "B2", supplier: hostile, total: "3.50", currency: "USD" } },
    { id: 3, status: "review", fields: { client_id: "", client_name: "乙公司", number: "U", supplier: "未归属" } },
    { id: 4, status: "approved", fields: { client_id: "21", number: "C", supplier: "丙" } },
    { id: 5, status: "failed", fields: { client_id: "02", number: "D", supplier: "丁" } },
    { id: 6, status: "approved", fields: { client_id: "__unassigned__", number: "E", supplier: "戊" } },
    { id: 7, status: "processing", fields: { client_id: " 2 ", number: "F", supplier: "己" } },
  ];
  const open = clientInvoices(rows, 2);
  assert.deepEqual(open.map((row) => row.id), [1, 2, 7]);
  assert.equal(open[1].fields.supplier, hostile);
  assert.deepEqual(clientInvoiceCounts(open), { pending: 2, approved: 1, total: 3 });
  assert.deepEqual(clientInvoices(rows, ""), []);
  assert.deepEqual(clientInvoices(rows, "__unassigned__"), []);
  assert.deepEqual(clientInvoices([], 2), []);
  assert.deepEqual(clientInvoiceCounts([]), { pending: 0, approved: 0, total: 0 });
  const refreshed = clientInvoices(
    rows.filter((row) => row.id !== 2).concat({
      id: 8,
      status: "approved",
      fields: { client_id: "2", number: "G", supplier: "庚" },
    }),
    "2",
  );
  assert.deepEqual(refreshed.map((row) => row.id), [1, 7, 8]);
  assert.deepEqual(clientInvoiceCounts(refreshed), { pending: 1, approved: 2, total: 3 });
});

test("page wires the shared contract without markup injection", () => {
  const root = new URL("../static/", import.meta.url);
  const html = fs.readFileSync(new URL("index.html", root), "utf8");
  const app = fs.readFileSync(new URL("app.js", root), "utf8");
  for (const id of [
    "navClients",
    "clientForm",
    "clientName",
    "clientTaxId",
    "clientHint",
    "attribution",
    "confirmClient",
    "rememberRule",
    "ruleKeyword",
    "filterClient",
    "filterKind",
    "filterDirection",
    "filterCategory",
    "filterTag",
  ]) {
    assert.match(html, new RegExp("id=\"" + id + "\""));
  }
  assert.equal((html.match(/<option value="云服务费">/g) || []).length, 1);
  assert.equal(app.includes("innerHTML"), false);
  assert.match(app, /appendClientHint\(/);
  assert.match(app, /clientInvoices\(state\.rows/);
  assert.match(app, /openReview\(invoice\.id\)/);
  assert.match(app, /if \(clientsView\) paintClients\(\)/);
  assert.match(app, /t\("noCompanyDocuments"\)/);
  assert.match(app, /clearClientSession\(/);
  assert.match(app, /openClientId = ""/);
  assert.match(app, /state\.clients = \[\]/);
  assert.match(app, /state\.clientHint = ""/);
  assert.match(app, /clientsRequest\+\+/);
  assert.match(app, /exportPath\(/);
  assert.doesNotMatch(app, /innerHTML|insertAdjacentHTML/);
  const entries = clientFilterEntries(
    [{ id: 1, name: hostile, tax_id: "1" }],
    [{ fields: { client_id: "5", client_name: "戊" } }],
  );
  assert.equal(entries[2][1], hostile);
  assert.equal(entries.some((entry) => entry[0] === "5"), true);
});


test("preferences cannot override evidence or a pending draft", () => {
  const client = {id: 17, name: "Example", tax_id: "12345678", active: true, is_default: true};
  const doc = {status: "review", fields: {}, classification: {status: "unassigned"}};
  assert.equal(suggestedOwner(doc, [client]), "17");
  for (const patch of [{status: "approved"}, {fields:{client_id:"15"}}, {fields:{client_name:"Existing"}}, {fields:{expense_kind:"pending"}},
    {classification:{status:"conflict"}}, {classification:{status:"unassigned",hint_id:3}}]) {
    assert.equal(suggestedOwner({...doc, ...patch}, [client]), "");
  }
  assert.equal(directionFor(client, {buyer:"EXAMPLE"}), "purchase");
  assert.equal(directionFor(client, {supplier_tax_id:"12345678"}), "sale");
  assert.equal(directionFor(client, {supplier:"Example", buyer:"Example"}), "");
  assert.equal(directionFor(client, {supplier:"Example", supplier_tax_id:"12345679"}), "");
});
