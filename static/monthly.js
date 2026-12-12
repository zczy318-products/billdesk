import { locale, t } from "./i18n.js";
export const MONTHLY_BASES = [
  ["invoice_date", t("invoiceDate")],
  ["approved", t("reviewDate")],
];

const MONTH = /^(?:19|20)\d{2}-(?:0[1-9]|1[0-2])$/;

export function monthlyBasis(value) {
  return MONTHLY_BASES.some(([key]) => key === value) ? value : "invoice_date";
}

export function normalizeMonths(payload) {
  const result = {};
  for (const [basis] of MONTHLY_BASES) {
    const raw = Array.isArray(payload?.[basis]) ? payload[basis] : [];
    const months = new Set(raw.map((item) => String(item ?? "")).filter((item) => MONTH.test(item)));
    result[basis] = [...months].sort().reverse();
  }
  return result;
}

export function pickMonth(months, previous) {
  const list = Array.isArray(months) ? months : [];
  return list.includes(previous) ? previous : list[0] || "";
}

export function monthLabel(month) {
  if (!MONTH.test(String(month ?? ""))) return "";
  const [year, part] = month.split("-");
  if (locale === "en") return new Date(Number(year), Number(part) - 1).toLocaleString(locale, { month: "long", year: "numeric" });
  return t("monthYear", year, Number(part));
}

// basePath may already carry the dimension filter query from exportPath.
export function monthlyExportPath(basePath, month, basis) {
  const [path, query = ""] = String(basePath).split("?");
  const params = new URLSearchParams(query);
  params.set("month", month);
  params.set("basis", monthlyBasis(basis));
  return path + "?" + params.toString();
}

export function monthlyFilename(month, basis) {
  return "billdesk-monthly-" + month + (monthlyBasis(basis) === "approved" ? "-approved" : "") + ".xlsx";
}
