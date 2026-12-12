import assert from "node:assert/strict";
import test from "node:test";

import { exportPath } from "../static/clients.js";
import {
  MONTHLY_BASES,
  monthLabel,
  monthlyBasis,
  monthlyExportPath,
  monthlyFilename,
  normalizeMonths,
  pickMonth,
} from "../static/monthly.js";

test("months are validated, deduplicated and newest first per basis", () => {
  assert.deepEqual(
    normalizeMonths({
      invoice_date: ["2026-10", "2026-12", "2026-10", "2026-13", "<b>", null, 202611],
      approved: "2026-11",
    }),
    { invoice_date: ["2026-12", "2026-10"], approved: [] },
  );
  assert.deepEqual(normalizeMonths(null), { invoice_date: [], approved: [] });
  assert.deepEqual(MONTHLY_BASES.map(([key]) => key), ["invoice_date", "approved"]);
});

test("picker keeps the chosen month while it is still listed", () => {
  assert.equal(pickMonth(["2026-12", "2026-11"], "2026-11"), "2026-11");
  assert.equal(pickMonth(["2026-12", "2026-11"], "2026-01"), "2026-12");
  assert.equal(pickMonth([], "2026-01"), "");
  assert.equal(pickMonth(undefined, ""), "");
  assert.equal(monthLabel("2026-03"), "2026 年 3 月");
  assert.equal(monthLabel("2026-3"), "");
});

test("monthly path keeps dimension filters and pins month and basis", () => {
  const base = exportPath("/api/export/monthly", { client_id: "__unassigned__", tag: "项目 A&B" });
  const path = monthlyExportPath(base, "2026-11", "approved");
  const url = new URL(path, "http://127.0.0.1");
  assert.equal(url.pathname, "/api/export/monthly");
  assert.equal(url.searchParams.get("client_id"), "");
  assert.equal(url.searchParams.get("tag"), "项目 A&B");
  assert.equal(url.searchParams.get("month"), "2026-11");
  assert.equal(url.searchParams.get("basis"), "approved");
  assert.equal(
    monthlyExportPath("/api/export/monthly", "2026-11", "sideways"),
    "/api/export/monthly?month=2026-11&basis=invoice_date",
  );
  assert.equal(monthlyBasis("approved"), "approved");
  assert.equal(monthlyBasis(""), "invoice_date");
});

test("filename follows the server naming", () => {
  assert.equal(monthlyFilename("2026-11", "invoice_date"), "billdesk-monthly-2026-11.xlsx");
  assert.equal(monthlyFilename("2026-11", "approved"), "billdesk-monthly-2026-11-approved.xlsx");
});
