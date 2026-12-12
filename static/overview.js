import { categoryLabel, originLabel, serverMessage, t } from "./i18n.js";
import {
  currentMonth,
  formatMoney,
  kindChips,
  monthChange,
  monthOptions,
  normalizeDashboard,
  otherCurrencyLines,
  sourceView,
  trendBars,
} from "./dashboard.js?v=20261212-languages";
import { monthLabel } from "./monthly.js?v=20261212-languages";

export function initOverview({ $, element, api }, { openQueue, openEntity }) {
  let active = false;
  let request = 0;
  let month = "";
  let listed = [];
  let displayedMonth = "";
  let monthsRequest = 0;

  function paintMonths() {
    const today = currentMonth();
    const select = $("overviewMonth");
    const options = monthOptions(today, [...listed, month, displayedMonth]);
    if (!options.includes(month)) month = today;
    select.replaceChildren(...options.map((value) => {
      const option = element("option", value === today ? t("currentMonthLabel", monthLabel(value)) : monthLabel(value));
      option.value = value;
      return option;
    }));
    select.value = displayedMonth || month;
  }

  function paintTodo(todo) {
    $("overviewPending").textContent = String(todo.pending);
    $("overviewUnit").textContent = t("pendingUnit", todo.pending);
    const chips = kindChips(todo.kinds);
    $("overviewKinds").replaceChildren(...chips.map((chip) => {
      const node = element("button", chip.label + " " + chip.count);
      node.type = "button";
      node.className = "queue-chip";
      node.dataset.kind = chip.kind;
      node.onclick = () => openQueue(chip.kind);
      return node;
    }));
    $("overviewKinds").hidden = !chips.length;
    $("overviewTodoNone").hidden = todo.pending > 0;
    $("overviewProcessing").hidden = !todo.processing;
    $("overviewProcessing").textContent = todo.processing ? t("stillProcessing", todo.processing) : "";
  }

  function rankedRow(item, onClick) {
    const node = element(onClick ? "button" : "div");
    node.className = "overview-row";
    if (onClick) {
      node.type = "button";
      node.onclick = onClick;
      node.setAttribute("aria-label", t("viewInTheReviewedLedger", item.name));
    }
    const name = element("span", item.name);
    name.className = "overview-row-name";
    const amount = element("span", formatMoney(item.currency, item.total));
    amount.className = "amount";
    const count = element("small", t("invoiceCount", item.count));
    node.append(name, amount, count);
    const li = element("li");
    li.append(node);
    return li;
  }

  function paintMonth(data) {
    const isCurrent = data.month === currentMonth();
    $("overviewMonthTitle").textContent = isCurrent ? t("thisMonth") : monthLabel(data.month);
    const empty = !data.approvedCount;
    $("overviewMonthEmpty").hidden = !empty;
    $("overviewMonthEmpty").textContent = isCurrent ? t("noReviewedInvoicesThisMonthYet") : t("noReviewedInvoicesForThisMonth");
    $("overviewMonthBody").hidden = empty;
    if (empty) return;
    $("overviewTotals").replaceChildren(...data.totals.map((line) => {
      const box = element("div");
      box.className = "overview-total";
      const label = element("span", t("reviewedAmount", line.currency));
      const figure = element("strong", formatMoney(line.currency, line.total));
      figure.className = "overview-figure";
      const change = element("small", monthChange(line, data.previousTotals));
      const count = element("small", t("invoiceCount", line.count));
      box.append(label, figure, change, count);
      return box;
    }));
    $("overviewCount").textContent = t("invoiceCount", data.approvedCount);
    $("overviewTax").textContent = formatMoney("CNY", data.deductibleTax);
    $("overviewEntities").replaceChildren(...data.byEntity.map((item) =>
      rankedRow(item.key ? item : { ...item, name: t("unassigned") }, () => openEntity(item.key))));
    $("overviewCategories").replaceChildren(...data.byCategory.map((item) => rankedRow({ ...item, name: item.key ? categoryLabel(item.name) : t("uncategorized") }, null)));
  }

  function paintTrend(trend) {
    const bars = trendBars(trend, "CNY");
    const hasCny = bars.some((bar) => bar.count > 0);
    const box = $("overviewTrend");
    box.hidden = !hasCny;
    $("overviewTrendEmpty").hidden = hasCny;
    box.replaceChildren(...bars.map((bar) => {
      const column = element("li");
      column.className = "trend-column";
      column.title = t("trendTitle", bar.text, bar.count);
      column.setAttribute("aria-label", t("trendLabel", bar.label, bar.text, bar.count));
      const value = element("span", bar.count ? bar.short : "—");
      value.className = "trend-value";
      const track = element("span");
      track.className = "trend-track";
      const fill = element("span");
      fill.className = "trend-bar";
      fill.style.height = bar.height + "%";
      track.append(fill);
      column.append(value, track, element("span", bar.label));
      return column;
    }));
    const others = otherCurrencyLines(trend);
    $("overviewTrendOther").hidden = !others.length;
    $("overviewTrendOther").replaceChildren(...others.map((line) => element("li", t("otherCurrencies", line))));
  }

  function paintSources(sources) {
    $("overviewSources").replaceChildren(...sources.map((source) => {
      const view = sourceView(source);
      const li = element("li");
      li.className = "overview-source " + view.state;
      const head = element("div");
      head.className = "overview-source-head";
      head.append(element("strong", originLabel(source.name)));
      if (view.status) {
        const status = element("span", view.status);
        status.className = "overview-source-status";
        head.append(status);
      }
      const message = element("p", serverMessage(view.message));
      message.className = "overview-source-message";
      const foot = element("div");
      foot.className = "overview-source-foot";
      const link = element("a", t("viewSource"));
      link.href = view.href;
      foot.append(element("small", view.time), link);
      li.append(head, message, foot);
      return li;
    }));
  }

  async function load() {
    const seq = ++request;
    const path = "/api/dashboard" + (month ? "?month=" + encodeURIComponent(month) : "");
    try {
      const data = normalizeDashboard(await api(path));
      if (seq !== request || !active) return;
      $("overviewAlert").hidden = true;
      paintTodo(data.todo);
      displayedMonth = data.month.month;
      paintMonths();
      paintMonth(data.month);
      paintTrend(data.trend);
      paintSources(data.sources);
      $("overviewBody").hidden = false;
    } catch (error) {
      if (seq !== request || !active) return;
      if (displayedMonth) month = displayedMonth;
      paintMonths();
      $("overviewAlert").hidden = false;
      $("overviewAlert").textContent = error.message || t("overviewTemporarilyUnavailable");
    }
  }

  async function loadMonths() {
    const seq = ++monthsRequest;
    try {
      const payload = await api("/api/export/months");
      if (!active || seq !== monthsRequest) return;
      listed = Array.isArray(payload?.invoice_date) ? payload.invoice_date : [];
    } catch {
      if (!active || seq !== monthsRequest) return;
      listed = [];
    }
    if (active) paintMonths();
  }

  $("overviewMonth").onchange = () => {
    month = $("overviewMonth").value;
    paintMonths();
    load();
  };

  return {
    setActive(next) {
      const entering = next && !active;
      active = next;
      $("overviewPanel").hidden = !next;
      if (!entering) return;
      paintMonths();
      loadMonths();
      load();
    },
    refresh() {
      if (!active) return;
      loadMonths();
      load();
    },
    clear() {
      active = false;
      request++;
      monthsRequest++;
      displayedMonth = "";
      month = "";
      listed = [];
      $("overviewPanel").hidden = true;
      $("overviewBody").hidden = true;
      $("overviewAlert").hidden = true;
    },
  };
}
