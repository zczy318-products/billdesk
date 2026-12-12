import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

import {
  compactMoney,
  currentMonth,
  formatMoney,
  kindChips,
  monthChange,
  monthOptions,
  normalizeDashboard,
  otherCurrencyLines,
  parseCents,
  runTime,
  shortMonth,
  sourceView,
  trendBars,
} from "../static/dashboard.js";

test("money is parsed as exact cents and grouped for display", () => {
  assert.equal(parseCents("1234.5"), 123450n);
  assert.equal(parseCents("-10.60"), -1060n);
  assert.equal(parseCents("1e3"), null);
  assert.equal(parseCents(""), null);
  assert.equal(formatMoney("CNY", "1234567.80"), "¥ 1,234,567.80");
  assert.equal(formatMoney("USD", "50"), "USD 50.00");
  assert.equal(formatMoney("CNY", -1060n), "¥ -10.60");
  assert.equal(formatMoney("CNY", "abc"), "—");
});

test("months: current month, picker choices and labels", () => {
  assert.equal(currentMonth(new Date(2026, 0, 5)), "2026-01");
  assert.deepEqual(monthOptions("2026-12", ["2026-10", "2026-12", "bad", "2026-13", null]), ["2026-12", "2026-11", "2026-10", "2026-09", "2026-08", "2026-07"]);
  assert.deepEqual(monthOptions("2026-01", ["2024-12"]), ["2026-01", "2025-12", "2025-11", "2025-10", "2025-09", "2025-08", "2024-12"]);
  assert.equal(shortMonth("2026-07"), "7 月");
  assert.equal(shortMonth("2026-7"), "");
});

test("payload is normalized and kind chips follow the queue order", () => {
  const data = normalizeDashboard({
    todo: { pending: 5, kinds: { failed: 1, attribution: 2, other: 0, bogus: 9 }, processing: "x" },
    month: {
      month: "2026-11", approved_count: 2,
      totals: [{ currency: "CNY", total: "10.00", tax: "1.00", count: 2 }, { currency: "USD", total: "oops" }],
      previous_totals: [], deductible_tax: "1.00",
      by_entity: [{ client_id: "", name: "未归属", currency: "CNY", total: "10.00", count: 2 }],
      by_category: [{ category: "", name: "未分类", currency: "CNY", total: "10.00", count: 2 }],
    },
    trend: [{ month: "2026-11", totals: [] }, { month: "nope", totals: [] }],
    sources: [{ key: "mail", name: "邮箱收票", configured: true, last_run: "", ok: false, message: "失败了" }, null],
  });
  assert.equal(data.todo.processing, 0);
  assert.equal(data.todo.kinds.bogus, undefined);
  assert.deepEqual(data.month.totals, [{ currency: "CNY", total: "10.00", tax: "1.00", count: 2 }]);
  assert.equal(data.month.byEntity[0].key, "");
  assert.equal(data.trend.length, 1);
  assert.equal(data.sources[0].ok, false);
  assert.deepEqual(kindChips(data.todo.kinds), [
    { kind: "attribution", label: "归属冲突", count: 2 },
    { kind: "failed", label: "识别失败", count: 1 },
  ]);
  assert.deepEqual(normalizeDashboard(null).month.totals, []);
});

test("change versus the previous month is computed per currency", () => {
  const previous = [{ currency: "CNY", total: "100.00" }, { currency: "USD", total: "0.00" }];
  assert.equal(monthChange({ currency: "CNY", total: "112.35" }, previous), "比上月增加 12.3%");
  assert.equal(monthChange({ currency: "CNY", total: "50.00" }, previous), "比上月减少 50.0%");
  assert.equal(monthChange({ currency: "CNY", total: "100.00" }, previous), "与上月持平");
  assert.equal(monthChange({ currency: "USD", total: "5.00" }, previous), "上月没有可比金额");
  assert.equal(monthChange({ currency: "EUR", total: "5.00" }, previous), "上月没有可比金额");
});

test("trend bars scale to the tallest CNY month and list other currencies as text", () => {
  const trend = [
    { month: "2026-10", totals: [{ currency: "CNY", total: "50.00", count: 1 }, { currency: "USD", total: "9.00", count: 1 }] },
    { month: "2026-11", totals: [{ currency: "CNY", total: "200.00", count: 3 }] },
    { month: "2026-12", totals: [] },
  ];
  assert.deepEqual(trendBars(trend).map((bar) => [bar.label, bar.height, bar.text, bar.count]), [
    ["10 月", 25, "¥ 50.00", 1],
    ["11 月", 100, "¥ 200.00", 3],
    ["12 月", 0, "¥ 0.00", 0],
  ]);
  assert.deepEqual(trendBars(trend).map((bar) => bar.short), ["50", "200", "0"]);
  assert.equal(compactMoney("15910.60"), "1.5 万");
  assert.equal(compactMoney("4200.99"), "4,200");
  assert.equal(compactMoney("-123456.00"), "-12.3 万");
  assert.deepEqual(otherCurrencyLines(trend), ["10 月：USD 9.00（1 张）"]);
});

test("source rows link to their pages and flag failures", () => {
  assert.equal(runTime("2026-12-01T09:30:12+08:00"), "2026-12-01 09:30");
  assert.equal(runTime(""), "");
  assert.deepEqual(sourceView({ key: "mail", configured: true, lastRun: "2026-12-01T09:30:00+08:00", ok: false, message: "登录失败" }), {
    href: "#sources/mail", state: "failed", status: "失败", time: "上次 2026-12-01 09:30", message: "登录失败",
  });
  assert.equal(sourceView({ key: "drop", configured: true, lastRun: "", ok: true, message: "" }).href, "#sources/intake");
  assert.equal(sourceView({ key: "aliyun", configured: false, lastRun: "", ok: null, message: "" }).status, "未设置");
  assert.equal(sourceView({ key: "other", configured: true, lastRun: "", ok: null, message: "" }).time, "尚无记录");
});

test("overview is the first navigation item and assets carry dated versions", () => {
  const html = readFileSync(new URL("../static/index.html", import.meta.url), "utf8");
  const app = readFileSync(new URL("../static/app.js", import.meta.url), "utf8");
  const overview = readFileSync(new URL("../static/overview.js", import.meta.url), "utf8");
  const nav = html.slice(html.indexOf("<nav"), html.indexOf("</nav>"));
  assert.ok(nav.indexOf('data-view="overview"') < nav.indexOf('data-view="review"'));
  assert.match(app, /overview\.js\?v=\d{8}-[a-z-]+/);
  assert.match(overview, /dashboard\.js\?v=\d{8}-[a-z-]+/);
  assert.match(html, /style\.css\?v=\d{8}-[a-z-]+/);
});
