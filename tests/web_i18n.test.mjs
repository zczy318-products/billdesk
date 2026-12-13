import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";
import { messages, serverMessages } from "../static/messages.js";

const root = new URL("../static/", import.meta.url);
const source = name => readFileSync(new URL(name, root), "utf8");
const html = source("index.html");

// Each test file runs in its own Node process, like an independent browser session.
const storage = new Map();
let reloads = 0;
globalThis.window = {
  localStorage: {
    getItem: key => storage.get(key),
    setItem: (key, value) => storage.set(key, value),
  },
  location: { reload: () => reloads++ },
};
const initial = await import("../static/i18n.js?default");
storage.set("billdesk.locale", "en");
const english = await import("../static/i18n.js");

test("both workspace pickers persist the same choice and default to zh-CN", () => {
  assert.equal(initial.locale, "zh-CN");
  assert.equal(initial.t("signIn"), messages.signIn[0]);
  assert.equal(english.locale, "en");
  assert.match(html, /id="authView"[\s\S]*?data-language[\s\S]*?id="setupPanel"/);
  assert.match(html, /id="appHeader"[\s\S]*?data-language[\s\S]*?<\/header>/);
  const pickers = [{}, {}];
  const label = { dataset: { i18n: "signIn" } };
  const root = {
    documentElement: {},
    querySelectorAll: selector => ({ "[data-language]": pickers, "[data-i18n]": [label] })[selector] || [],
  };
  english.initLanguage(root);
  assert.equal(root.documentElement.lang, "en");
  assert.equal(label.textContent, "Sign in");
  assert.deepEqual(pickers.map(p => p.value), ["en", "en"]);
  pickers[1].value = "zh-CN";
  pickers[1].onchange();
  assert.equal(english.readLocale(), "zh-CN");
  assert.equal(reloads, 1);
  storage.set("billdesk.locale", "unknown");
  assert.equal(english.readLocale(), "zh-CN");
  storage.set("billdesk.locale", "en");
});

test("all marked text, attributes and dynamic message keys have both translations", () => {
  for (const [key, [zh, en]] of Object.entries(messages)) {
    assert.ok(zh && en, key);
    const args = text => (text.match(/\{\d+\}/g) || []).sort();
    assert.deepEqual(args(zh), args(en), key);
    if (key !== "simplifiedChinese") assert.doesNotMatch(en, /\p{Script=Han}/u, key);
  }
  for (const file of readdirSync(root).filter(name => /\.(js|html)$/.test(name))) {
    for (const match of source(file).matchAll(/(?:\bt\("|data-i18n(?:-[\w-]+)?=")([\w-]+)"/g)) {
      assert.ok(Object.hasOwn(messages, match[1]), `${file} ${match[1]}`);
    }
  }
});

test("English dynamic modules preserve protocol values, user text and interpolation tokens", async () => {
  const clients = await import("../static/clients.js");
  const { scopeSummary } = await import("../static/members.js");
  const { monthLabel } = await import("../static/monthly.js");
  const { mailResultText, syncSummary } = await import("../static/mail.js");
  const { shortMonth, monthChange } = await import("../static/dashboard.js");
  const name = `${messages.save[0]} {0} $& <b>`;
  assert.equal(clients.clientLabel({ name }), name);
  assert.equal(english.t("companyUpdated", name), `Company updated: ${name}`);
  assert.equal(clients.CATEGORIES[0], messages.officeSupplies[0]);
  assert.equal(english.categoryLabel(clients.CATEGORIES[0]), "Office supplies");
  assert.equal(english.categoryLabel(name), name);
  assert.equal(english.serverMessage(name), name);
  assert.equal(english.serverMessage(Object.keys(serverMessages)[0]), Object.values(serverMessages)[0]);
  assert.equal(clients.STATUS_LABELS.unassigned, "Unassigned");
  assert.equal(scopeSummary({ mode: "limited", client_ids: [1] }), "1 selected company");
  assert.equal(scopeSummary({ mode: "limited", client_ids: [1, 2] }), "2 selected companies");
  assert.equal(monthLabel("2026-03"), "March 2026");
  assert.equal(shortMonth("2026-03"), "Mar");
  assert.equal(monthChange({ total: "1" }, []), "No comparable amount last month");
  assert.equal(syncSummary({ messages: 1, imported: 1 }), "Checked 1 message: 1 awaiting review.");
  assert.equal(syncSummary({ messages: 0, failed_accounts: 1 }), "Fetch failed for 1 mailbox.");
  assert.equal(syncSummary({ messages: 3, failed_accounts: 2 }), "Checked 3 messages. Fetch failed for 2 mailboxes.");
  assert.match(english.t("confirmDeleteMailbox", name), /Imported documents will be kept/);
  assert.ok(english.t("confirmDeleteMailbox", name).includes(name));
  for (const [reason, translated] of Object.entries(serverMessages).filter(([, text]) => /mailbox|attachment/i.test(text))) {
    assert.equal(mailResultText({ result: "failed", reason }), english.t("failureReason", translated));
    assert.doesNotMatch(translated, /\p{Script=Han}/u);
  }
  const reason = initial.t("mailFolderMissing", name);
  assert.equal(mailResultText({ result: "failed", reason }), english.t("failureReason", english.t("mailFolderMissing", name)));
});

test("classification translates fixed explanations while keeping quoted evidence literal", () => {
  const company = `${messages.save[0]} {1} $&`;
  const keyword = `${messages.reviewedLedger[0]} {0}`;
  const reason = initial.t("buyerIdMatch", company) + initial.t("summarySeparator") +
    initial.t("classifiedBy", keyword, messages.officeSupplies[0]);
  assert.equal(initial.classificationReason(reason), reason);
  assert.equal(english.classificationReason(reason),
    `Buyer tax ID matches “${company}”. This is a purchase. Classified as Office supplies based on “${keyword}”.`);
  assert.equal(english.classificationReason(company), company);
});

test("pairing switches language without changing the invitation URL or requiring extra scripts", async () => {
  const page = source("../resources/pairing.html");
  assert.deepEqual([...page.matchAll(/<script[^>]+src="([^"]+)"/g)].map(m => m[1]), ["/pairing.js"]);
  const nodes = Object.fromEntries([...page.matchAll(/id="(\w+)"/g)].map(m => [m[1], {}]));
  const labels = Object.fromEntries([...page.matchAll(/data-key="(\w+)" data-en="([^"]+)"[^>]*>([^<]+)/g)]
    .map(([, key, en, textContent]) => [key, { dataset: { en }, textContent }]));
  nodes.messages.content = { querySelector: selector => labels[selector.split('"')[1]] };
  Object.assign(nodes.language, { getAttribute: () => messages.language[0], setAttribute() {} });
  const document = { documentElement: {}, getElementById: id => nodes[id], querySelectorAll: () => [] };
  const location = { origin: "https://example.org", protocol: "https:", search: "", hash: "#abcdef01234512345678" };
  let copied;
  const localStorage = { getItem: () => "en", setItem: (key, value) => { localStorage[key] = value; } };
  vm.runInNewContext(source("../resources/pairing.js"), {
    document, location, localStorage, window: { addEventListener() {} },
    navigator: { clipboard: { writeText: value => { copied = value; } } },
  });
  assert.match(nodes.guide.textContent, /Copy the pairing link/);
  nodes.language.value = "zh-CN";
  nodes.language.onchange();
  assert.equal(localStorage["billdesk.locale"], "zh-CN");
  assert.equal(nodes.guide.textContent, labels.invite.textContent);
  await nodes.copy.onclick();
  assert.equal(copied, "https://example.org#abcdef01234512345678");
});
