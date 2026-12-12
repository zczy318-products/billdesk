import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

import { scopeEntityOptions, scopePayload, scopeSummary } from "../static/members.js";

test("scope summary reads as one short phrase per member", () => {
  assert.equal(scopeSummary(undefined), "全部主体");
  assert.equal(scopeSummary({ mode: "all", client_ids: [3], include_unassigned: true }), "全部主体");
  assert.equal(scopeSummary({ mode: "limited", client_ids: [1, 2], include_unassigned: false }), "指定 2 个主体");
  assert.equal(scopeSummary({ mode: "limited", client_ids: [4], include_unassigned: true }), "指定 1 个主体，含未归属");
  assert.equal(scopeSummary({ mode: "limited", client_ids: [], include_unassigned: false }), "未指定主体");
  assert.equal(scopeSummary({ mode: "limited", client_ids: [], include_unassigned: true }), "未指定主体，含未归属");
});

test("entity options list deactivated entities last and mark them", () => {
  const options = scopeEntityOptions([
    { id: 3, name: "丙公司", active: false },
    { id: 2, name: "乙公司", active: true },
    { id: 1, name: "甲公司" },
  ], [3, "1"]);
  assert.deepEqual(options.map((item) => [item.id, item.label, item.checked, item.inactive]), [
    [1, "甲公司", true, false],
    [2, "乙公司", false, false],
    [3, "丙公司（已停用）", true, true],
  ]);
  assert.deepEqual(scopeEntityOptions(null, [1]), []);
});

test("scope payload is normalized before it is sent", () => {
  assert.deepEqual(scopePayload("all", [1, 2], true), { mode: "all", client_ids: [], include_unassigned: false });
  assert.deepEqual(scopePayload("limited", [5, "2", 5, 0, -1, "x"], 1), {
    mode: "limited", client_ids: [2, 5], include_unassigned: true,
  });
  assert.deepEqual(scopePayload("limited", [], false), { mode: "limited", client_ids: [], include_unassigned: false });
});

test("members panel has the entity column and versioned assets", () => {
  const html = fs.readFileSync(new URL("../static/index.html", import.meta.url), "utf8");
  const app = fs.readFileSync(new URL("../static/app.js", import.meta.url), "utf8");
  assert.match(html, /<th scope="col" data-i18n="companyAccess"><\/th>/);
  assert.match(app, /members\.js\?v=\d{8}-[a-z-]+/);
  assert.match(html, /app\.js\?v=\d{8}-[a-z-]+/);
});
