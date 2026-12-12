import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

import {
  MAIL_PRESETS,
  OAUTH_NOTE,
  formatMailTime,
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
  for (const id of ["mailPanel", "mailPreset", "mailPassword", "mailTest", "mailSave", "mailSync", "mailRows", "mailEnabled"]) {
    assert.ok(html.includes(`id="${id}"`), id);
  }
});
