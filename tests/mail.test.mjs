import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";
import { t } from "../static/i18n.js";

import {
  MAIL_PRESETS,
  OAUTH_NOTE,
  formatMailTime,
  initMail,
  mailResultText,
  presetForHost,
  presetNote,
  settingsPayload,
  statusLine,
  syncSummary,
} from "../static/mail.js";

test("presets cover the common Chinese enterprise mailboxes on SSL port 993", () => {
  const hosts = Object.fromEntries(MAIL_PRESETS.map((preset) => [preset.key, preset.host]));
  assert.equal(hosts.exmail, "imap.exmail.qq.com");
  assert.equal(hosts.qq, "imap.qq.com");
  assert.equal(hosts["163"], "imap.163.com");
  assert.equal(hosts.aliyun, "imap.qiye.aliyun.com");
  assert.equal(hosts.qiye163, "imap.qiye.163.com");
  assert.ok(MAIL_PRESETS.every((preset) => preset.port === 993));
  assert.equal(MAIL_PRESETS.find((preset) => preset.key === "microsoft").unsupported, true);
  assert.equal(presetNote("microsoft"), OAUTH_NOTE);
  assert.match(presetNote("qq"), /授权码/);
  assert.match(presetNote("gmail"), /应用专用密码/);
});

test("a saved host selects its preset, anything else is custom", () => {
  assert.equal(presetForHost(" IMAP.163.com "), "163");
  assert.equal(presetForHost("imap.qiye.aliyun.com"), "aliyun");
  assert.equal(presetForHost("imap.gmail.com"), "gmail");
  assert.equal(presetForHost("mail.example.cn"), "custom");
  assert.equal(presetForHost(""), "exmail");
});

test("log results read as plain Chinese", () => {
  assert.equal(mailResultText({ result: "imported" }), "已导入");
  assert.equal(mailResultText({ result: "duplicate" }), "重复，未新建");
  assert.equal(mailResultText({ result: "skipped", reason: "图片过小，可能是签名或图标" }), "已跳过：图片过小，可能是签名或图标");
  assert.equal(mailResultText({ result: "failed", reason: "保存到收件箱失败" }), "失败：保存到收件箱失败");
  assert.equal(mailResultText({ result: "failed" }), "失败");
});

test("times drop seconds and the offset", () => {
  assert.equal(formatMailTime("2026-12-11T10:20:33+08:00"), "2026-12-11 10:20");
  assert.equal(formatMailTime("Thu, 11 Dec 2026"), "Thu, 11 Dec 2026");
  assert.equal(formatMailTime(null), "");
});

test("sync summary counts outcomes and mentions remaining mail", () => {
  assert.equal(syncSummary({ messages: 0 }), "没有新邮件。");
  assert.equal(
    syncSummary({ messages: 3, imported: 2, duplicate: 1, skipped: 4, failed: 0, more: true }),
    "已检查 3 封邮件：2 张已进入待复核，1 张重复，未新建，4 项已跳过。还有更多邮件，稍后继续收取。",
  );
  assert.equal(syncSummary(null), "");
});

test("status line reflects configuration and schedule", () => {
  assert.equal(statusLine({ configured: false }), "尚未配置收票邮箱。");
  assert.equal(
    statusLine({ configured: true, address: "fapiao@ledger.example.test", enabled: true, interval_minutes: 10, last_sync: "2026-12-11T09:00:00+08:00" }),
    "收票邮箱 fapiao@ledger.example.test · 每 10 分钟自动收取 · 上次收取 2026-12-11 09:00",
  );
  assert.match(statusLine({ configured: true, address: "a@b.cn", enabled: false }), /未开启自动收取/);
});

test("settings payload omits an empty auth code so the saved one is kept", () => {
  const kept = settingsPayload({
    host: " imap.qq.com ", port: "993", username: " fapiao@ledger.example.test ", password: "  ",
    folder: "", enabled: true, interval_minutes: "15", lookback_days: "",
  });
  assert.deepEqual(kept, {
    host: "imap.qq.com", port: 993, username: "fapiao@ledger.example.test", folder: "INBOX",
    enabled: true, interval_minutes: 15, lookback_days: 30,
  });
  assert.equal(settingsPayload({ password: " code " }).password, "code");
});

test("the workbench wires the mail page into the source directory", () => {
  const sources = fs.readFileSync(new URL("../static/sources.js", import.meta.url), "utf8");
  const html = fs.readFileSync(new URL("../static/index.html", import.meta.url), "utf8");
  assert.match(sources, /key: "mail"[\s\S]*panel: "mailPanel", init: initMail/);
  for (const id of ["mailPanel", "mailPreset", "mailPassword", "mailTest", "mailSave", "mailSync", "mailRows", "mailEnabled",
    "mailName", "mailAdd", "mailCancel", "mailAccounts", "mailFilter", "mailInbox"]) {
    assert.ok(html.includes(`id="${id}"`), id);
  }
});

const tick = () => new Promise(resolve => setImmediate(resolve));

function mailPage(context, admin, settings) {
  const element = (tag, textContent = "") => ({
    tag, textContent, children: [], dataset: {}, value: "",
    append(...nodes) { this.children.push(...nodes); },
    replaceChildren(...nodes) { this.children = nodes; },
    insertCell() { const cell = element("td"); this.append(cell); return cell; },
    querySelectorAll(name) {
      return this.children.flatMap(child => child.tag === name ? [child] : child.querySelectorAll(name));
    },
    focus() {}, setAttribute() {},
  });
  const html = fs.readFileSync(new URL("../static/index.html", import.meta.url), "utf8");
  const nodes = Object.fromEntries([...html.matchAll(/id="(mail\w+)"/g)].map(([, key]) => [key, element(key)]));
  const $ = id => nodes[id];
  $("mailForm").elements = [...html.match(/<form id="mailForm"[\s\S]*?<\/form>/)[0].matchAll(/id="(mail\w+)"/g)]
    .map(([, id]) => $(id));
  $("mailForm").reset = () => { for (const field of $("mailForm").elements) field.value = ""; };
  let poll;
  context.mock.method(globalThis, "setInterval", fn => { poll = fn; });
  globalThis.Option = class { constructor(text, value) { this.text = text; this.value = value; } };
  globalThis.document = { hidden: false };
  globalThis.window = { confirm: () => false };
  const calls = [], opened = [];
  const backend = {
    settings, log: [],
    status() {
      return { accounts: this.settings.map(item => ({ ...item, configured: item.has_password, address: item.username })), log: this.log };
    },
  };
  const api = async (path, options = {}) => {
    const method = options.method || "GET", body = options.body && JSON.parse(options.body);
    calls.push({ method, path, body });
    if (path === "/api/mail/status") return backend.status();
    if (path === "/api/mail/accounts" && method === "GET") return { accounts: structuredClone(backend.settings) };
    if (method === "PUT") Object.assign(backend.settings.find(item => path.endsWith(`/${item.id}`)), body);
    if (method === "DELETE") backend.settings = backend.settings.filter(item => !path.endsWith(`/${item.id}`));
    if (method === "POST" && path === "/api/mail/accounts") {
      const { password, ...values } = body;
      backend.settings.push({ ...values, has_password: !!password, id: 71 });
    }
    return backend.result || {};
  };
  const post = (path, data) => api(path, { method: "POST", body: JSON.stringify(data) });
  const page = initMail({ $, element, api, post, refresh() {}, openReview: id => opened.push(id) });
  page.setAdmin(admin);
  page.setActive(true);
  context.after(() => {
    page.setActive(false);
    delete globalThis.Option;
    delete globalThis.document;
    delete globalThis.window;
  });
  const action = (id, key) => $("mailAccounts").children.find(row => Number(row.dataset.accountId) === id)
    ?.querySelectorAll("button").find(button => button.dataset.action === key);
  const save = () => $("mailForm").onsubmit({ preventDefault() {} });
  return { $, page, backend, calls, action, opened, save, poll: () => poll() };
}

function mailbox(id, name, enabled = true) {
  return { id, name, enabled, username: `user${id}@example.test`, host: "imap.example.test", port: 993,
    folder: "Bills", interval_minutes: 15, lookback_days: 45, has_password: true };
}

test("an admin creates, tests, edits, pauses and removes only the chosen mailbox", async context => {
  const { $, calls, backend, action, save } = mailPage(context, true, []);
  await tick();
  assert.equal($("mailSettings").hidden, false);
  assert.equal($("mailSync").disabled, true);
  $("mailName").value = "  Sales  ";
  $("mailUser").value = "sales@example.test";
  $("mailPassword").value = "test-only";
  backend.result = { folder: "INBOX", messages: 2 };
  await $("mailTest").onclick();
  assert.equal(calls.find(call => call.method === "POST").path, "/api/mail/test?account_id=0");
  assert.equal($("mailFormMessage").textContent, t("connectedContainsMessage", "INBOX", 2));
  await save();
  assert.equal(backend.settings[0].name, "Sales");
  assert.equal($("mailPassword").value, "");
  $("mailAdd").onclick();
  assert.equal($("mailName").value, "");
  $("mailCancel").onclick();
  backend.settings.push(mailbox(91, "Ops"));
  await action(71, "toggle").onclick();
  assert.equal(backend.settings[0].enabled, true);
  await action(91, "edit").onclick();
  assert.equal($("mailName").value, "Ops");
  assert.equal($("mailPassword").value, "");
  await $("mailTest").onclick();
  assert.ok(calls.some(call => call.path === "/api/mail/test?account_id=91" && !("password" in call.body)));
  $("mailFolder").value = "Receipts";
  $("mailInterval").value = "35";
  $("mailLookback").value = "65";
  await save();
  await action(91, "toggle").onclick();
  const update = calls.filter(call => call.method === "PUT").at(-1);
  assert.equal(update.path, "/api/mail/accounts/91");
  assert.deepEqual(update.body, { ...settingsPayload(mailbox(91, "Ops")), enabled: false,
    folder: "Receipts", interval_minutes: 35, lookback_days: 65 });
  await action(91, "delete").onclick();
  assert.equal(backend.settings.length, 2);
  window.confirm = text => text.includes("Ops") && text.includes("Receipts");
  await action(91, "delete").onclick();
  assert.deepEqual(backend.settings.map(item => item.id), [71]);
});

test("members can fetch paused accounts and inspect scoped history without loading credentials", async context => {
  const one = { ...mailbox(7, "One"), running: true, log: [] };
  const two = { ...mailbox(9, "Two", false), log: [{ doc: 42, result: "imported", filename: "sample.pdf" }] };
  const { $, action, calls, backend, opened, poll } = mailPage(context, false, [one, two]);
  await tick();
  assert.ok($("mailAdd").hidden && $("mailSettings").hidden);
  for (const key of ["edit", "toggle", "delete"]) assert.equal(action(9, key), undefined);
  assert.ok(action(7, "sync").disabled && $("mailSync").disabled);
  assert.equal(action(9, "sync").disabled, false);
  action(9, "history").onclick();
  $("mailRows").querySelectorAll("button")[0].onclick();
  assert.deepEqual(opened, [42]);
  one.running = false;
  backend.result = { imported: 1, messages: 1 };
  await action(9, "sync").onclick();
  assert.equal($("mailInbox").hidden, false);
  assert.equal($("mailFilter").value, "9");
  backend.result = { failed_accounts: 1, results: [{ id: 7, error: "Offline" }] };
  await $("mailSync").onclick();
  assert.match($("mailMessage").textContent, /One.*Offline/);
  assert.equal($("mailInbox").hidden, true);
  backend.settings.pop();
  backend.log = [{ account_id: 9, mailbox: "Two", result: "duplicate" }];
  poll();
  await tick();
  assert.equal($("mailFilter").value, "");
  assert.equal($("mailRows").children[0].children[0].textContent, "Two");
  assert.deepEqual(calls.filter(call => call.path !== "/api/mail/status").map(call => call.path),
    ["/api/mail/sync?account_id=9", "/api/mail/sync-all"]);
});

test("polling keeps drafts, blocks stale saves and discards replies after a session change", async context => {
  const { $, page, backend, action, calls, poll, save } = mailPage(context, true, [mailbox(4, "Ops")]);
  await tick();
  await action(4, "edit").onclick();
  $("mailName").value = "Draft";
  $("mailPassword").value = "test-only";
  backend.settings[0].folder = "Other";
  poll();
  await tick();
  assert.equal($("mailName").value, "Draft");
  await save();
  assert.equal($("mailFormMessage").textContent, t("mailboxChanged"));
  assert.ok(!calls.some(call => call.method === "PUT"));
  let finish;
  backend.status = () => new Promise(resolve => { finish = resolve; });
  poll();
  backend.status = () => ({ accounts: [], log: [] });
  page.setAdmin(false);
  await tick();
  finish({ accounts: [mailbox(4, "Old")], log: [] });
  await tick();
  assert.equal($("mailPassword").value, "");
  assert.equal($("mailAccounts").children.length, 0);
  assert.equal($("mailEmptyHint").textContent, t("askYourAdministratorToSetUp"));
});

test("trusted download settings stay with their mailbox and can be cleared", async context => {
  const { $, backend, action, save } = mailPage(context, true, [mailbox(4, "Ops"), mailbox(9, "Sales")]);
  await tick();
  await action(4, "edit").onclick();
  $("mailLinkHosts").value = " bills.example.com ";
  $("mailLinkSenders").value = "billing@example.com";
  await save();
  await action(4, "toggle").onclick();
  assert.equal(backend.settings[0].link_hosts, "bills.example.com");
  assert.equal(backend.settings[0].link_senders, "billing@example.com");
  await action(9, "edit").onclick();
  assert.equal($("mailLinkHosts").value, "");
  assert.equal($("mailLinkSenders").value, "");
  $("mailCancel").onclick();
  await action(4, "edit").onclick();
  assert.equal($("mailLinkHosts").value, "bills.example.com");
  $("mailLinkHosts").value = $("mailLinkSenders").value = "";
  await save();
  assert.equal(backend.settings[0].link_hosts, "");
  assert.equal(backend.settings[0].link_senders, "");
});
