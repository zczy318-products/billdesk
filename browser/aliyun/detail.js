() => {
  const row = {};
  const labels = {"发票号":"number","发票号码":"number","发票代码":"code","发票金额":"amount",
    "发票总额":"amount","发票抬头":"buyer","发票状态":"status","开票日期":"date","开票时间":"date"};
  for (const item of document.querySelectorAll(".invoice-info-form-item")) {
    const label = item.querySelector(".form-title")?.innerText.trim().replace(/[：:]$/, "");
    const value = item.querySelector(".form-text")?.innerText.trim();
    if (labels[label] && value) row[labels[label]] = value.slice(0, 180);
  }
  for (const step of document.querySelectorAll(".next-step-item")) {
    if (!/^(已开票|已开具|开票成功)$/.test(step.querySelector(".next-step-item-title")?.innerText.trim())) continue;
    const date = step.querySelector(".next-step-item-content")?.innerText.match(/\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}/);
    if (date) row.date = date[0];
  }
  row.download = [...document.querySelectorAll('button,a,[role="button"],button .next-btn-helper')].some(n =>
    n.getClientRects().length && /^(下载发票|下载PDF|PDF下载)$/i.test(n.innerText.replace(/\s/g, "")));
  for (const head of document.querySelectorAll("thead tr")) {
    const titles = [...head.cells].map(cell => cell.innerText.trim());
    const consumed = titles.indexOf("消费时间"), amount = titles.indexOf("开票金额"), bill = titles.indexOf("订单/账单");
    if (consumed < 0 || amount < 0) continue;
    const table = head.closest(".next-table") || head.closest("table");
    const pager = [...document.querySelectorAll('.next-pagination [aria-label*="下一页"],.next-pagination .next-next')]
      .find(node => node.getClientRects().length);
    if (pager && !pager.matches(":disabled,[disabled],[aria-disabled=true],.next-disabled")) break;
    row.billingLines = [...table.querySelectorAll("tbody tr")].filter(tr => tr.getClientRects().length && tr.cells.length === titles.length).map(tr => {
      const invoiceMonth = bill >= 0 ? tr.cells[bill].innerText.trim() : "";
      return {bill: /^20\d{4}$/.test(invoiceMonth) ? invoiceMonth : "", consumed: tr.cells[consumed].innerText.trim(),
        amount: tr.cells[amount].innerText.trim()};
    });
    break;
  }
  return row;
}
