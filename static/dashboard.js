import { locale, t } from "./i18n.js";
import { QUEUE_KINDS } from "./clients.js?v=20261212-languages";

const MONTH = /^(?:19|20)\d{2}-(?:0[1-9]|1[0-2])$/;
const AMOUNT = /^(-?)(\d{1,15})(?:\.(\d{1,2}))?$/;
const SOURCE_ROUTES = { mail: "#sources/mail", drop: "#sources/intake", aliyun: "#sources/aliyun" };

export function parseCents(value) {
  const match = AMOUNT.exec(String(value ?? "").trim());
  if (!match) return null;
  const amount = BigInt(match[2]) * 100n + BigInt((match[3] || "").padEnd(2, "0"));
  return match[1] ? -amount : amount;
}

function grouped(value) {
  const negative = value < 0n;
  const abs = negative ? -value : value;
  const whole = (abs / 100n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  return (negative ? "-" : "") + whole + "." + (abs % 100n).toString().padStart(2, "0");
}

export function formatMoney(currency, value) {
  const amount = typeof value === "bigint" ? value : parseCents(value);
  if (amount === null) return "—";
  const code = String(currency || "");
  return (code === "CNY" ? "¥ " : code ? code + " " : "") + grouped(amount);
}

export function currentMonth(today = new Date()) {
  return today.getFullYear() + "-" + String(today.getMonth() + 1).padStart(2, "0");
}

export function shortMonth(month) {
  if (!MONTH.test(String(month ?? ""))) return "";
  const number = Number(month.slice(5, 7));
  return locale === "en" ? new Date(2000, number - 1).toLocaleString(locale, { month: "short" }) : t("monthNumber", number);
}

// Keep all six trend months selectable even when there are no invoices.
export function monthOptions(current, listed) {
  const months = new Set();
  if (MONTH.test(current)) {
    const [year, month] = current.split("-").map(Number);
    for (let offset = 0; offset < 6; offset++) {
      months.add(currentMonth(new Date(year, month - 1 - offset, 1)));
    }
  }
  for (const month of Array.isArray(listed) ? listed : []) {
    if (MONTH.test(String(month ?? ""))) months.add(String(month));
  }
  return [...months].sort().reverse();
}

function count(value) {
  const number = Number(value);
  return Number.isInteger(number) && number > 0 ? number : 0;
}

function totals(raw) {
  return (Array.isArray(raw) ? raw : [])
    .filter((line) => line && typeof line.currency === "string" && parseCents(line.total) !== null)
    .map((line) => ({
      currency: line.currency,
      total: String(line.total),
      tax: parseCents(line.tax) === null ? "0.00" : String(line.tax),
      count: count(line.count),
    }));
}

function ranked(raw, key) {
  return (Array.isArray(raw) ? raw : [])
    .filter((line) => line && parseCents(line.total) !== null)
    .map((line) => ({
      key: String(line[key] ?? ""),
      name: String(line.name ?? ""),
      currency: String(line.currency ?? ""),
      total: String(line.total),
      count: count(line.count),
    }));
}

export function normalizeDashboard(payload) {
  const todo = payload?.todo || {};
  const month = payload?.month || {};
  const kinds = {};
  for (const [kind] of QUEUE_KINDS) kinds[kind] = count(todo.kinds?.[kind]);
  return {
    todo: { pending: count(todo.pending), kinds, processing: count(todo.processing) },
    month: {
      month: MONTH.test(String(month.month ?? "")) ? month.month : "",
      approvedCount: count(month.approved_count),
      totals: totals(month.totals),
      previousTotals: totals(month.previous_totals),
      deductibleTax: parseCents(month.deductible_tax) === null ? "0.00" : String(month.deductible_tax),
      byEntity: ranked(month.by_entity, "client_id"),
      byCategory: ranked(month.by_category, "category"),
    },
    trend: (Array.isArray(payload?.trend) ? payload.trend : [])
      .filter((entry) => MONTH.test(String(entry?.month ?? "")))
      .map((entry) => ({ month: entry.month, totals: totals(entry.totals) })),
    sources: (Array.isArray(payload?.sources) ? payload.sources : [])
      .filter((source) => source && typeof source.key === "string")
      .map((source) => ({
        key: source.key,
        name: String(source.name ?? source.key),
        configured: source.configured === true,
        lastRun: String(source.last_run ?? ""),
        ok: source.ok === true ? true : source.ok === false ? false : null,
        message: String(source.message ?? ""),
      })),
  };
}

export function kindChips(kinds) {
  return QUEUE_KINDS.filter(([kind]) => count(kinds?.[kind]) > 0).map(([kind, label]) => ({
    kind, label, count: count(kinds[kind]),
  }));
}

// Compared per currency only; a change across currencies has no meaning.
export function monthChange(line, previousTotals) {
  const current = parseCents(line?.total);
  const before = (previousTotals || []).find((item) => item.currency === line?.currency);
  const previous = before ? parseCents(before.total) : null;
  if (current === null) return "";
  if (previous === null || previous === 0n) return t("noComparableAmountLastMonth");
  if (current === previous) return t("unchangedFromLastMonth");
  const delta = current - previous;
  const base = previous < 0n ? -previous : previous;
  const tenths = (delta < 0n ? -delta : delta) * 1000n / base;
  const percent = (tenths / 10n).toString() + "." + (tenths % 10n).toString();
  return t("fromLastMonth", delta > 0n ? t("up") : t("down"), percent);
}

// Short bar label: whole yuan below 10,000, else tenths of 万.
export function compactMoney(value) {
  const amount = typeof value === "bigint" ? value : parseCents(value);
  if (amount === null) return "—";
  const negative = amount < 0n;
  const yuan = (negative ? -amount : amount) / 100n;
  if (locale === "en") return new Intl.NumberFormat(locale, { notation: "compact", maximumFractionDigits: 1 }).format(amount / 100n);
  const text = yuan < 10000n
    ? yuan.toString().replace(/\B(?=(\d{3})+(?!\d))/g, ",")
    : t("tenThousands", (yuan / 10000n).toString(), ((yuan % 10000n) / 1000n).toString());
  return (negative ? "-" : "") + text;
}

export function trendBars(trend, currency = "CNY") {
  const values = (trend || []).map((entry) => {
    const line = entry.totals.find((item) => item.currency === currency);
    return { month: entry.month, value: line ? parseCents(line.total) : 0n, count: line ? line.count : 0 };
  });
  const top = values.reduce((max, item) => (item.value > max ? item.value : max), 0n);
  return values.map((item) => ({
    month: item.month,
    label: shortMonth(item.month),
    count: item.count,
    text: formatMoney(currency, item.value),
    short: compactMoney(item.value),
    // Whole percent of the tallest bar; negative months draw no bar.
    height: top > 0n && item.value > 0n ? Math.max(2, Number(item.value * 100n / top)) : 0,
  }));
}

export function otherCurrencyLines(trend) {
  const lines = [];
  for (const entry of trend || []) {
    const parts = entry.totals
      .filter((item) => item.currency !== "CNY")
      .map((item) => t("currencyWithCount", formatMoney(item.currency, item.total), item.count));
    if (parts.length) lines.push(t("labeledValue", shortMonth(entry.month), parts.join(t("comma"))));
  }
  return lines;
}

export function runTime(value) {
  const match = /^(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2})/.exec(String(value ?? ""));
  return match ? match[1] + " " + match[2] : "";
}

export function sourceView(source) {
  const time = runTime(source.lastRun);
  return {
    href: SOURCE_ROUTES[source.key] || "#sources",
    state: source.ok === false ? "failed" : source.ok === true ? "ok" : "idle",
    status: source.ok === false ? t("failedStatus") : source.ok === true ? t("ok") : source.configured ? "" : t("notConfigured"),
    time: time ? t("lastRun", time) : t("noActivity"),
    message: source.message,
  };
}
