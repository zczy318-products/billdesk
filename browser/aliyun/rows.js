({url, match, slot, action, marker}) => {
  if (location.href !== url) return null;
  const labels = {
    account: /^申请账号$/,
    number: /^(?:数电|电子)?发票号(?:码)?$/, code: /^发票代码$/,
    ref: /^(?:申请单号|开票单号|申请编号|开票申请号|开票申请单号|申请流水号|开票流水号|申请ID)$/i,
    date: /^(?:开票|开具)(?:日期|时间)$/, requested: /^申请(?:日期|时间)$/,
    amount: /^(?:发票总额|开票金额|发票金额|含税金额|价税合计|金额|申请开票金额)(?:[（(].*?[）)])?$/,
    tax: /^(?:税额|合计税额)(?:[（(].*?[）)])?$/, status: /^(?:开票状态|发票状态|申请状态|状态)$/,
    buyer: /^(?:发票抬头|开票抬头|购买方名称|购方名称|抬头名称)$/,
    seller: /^(?:销方名称|销售方名称|开票主体|开票公司|开票单位)$/, item: /^(?:开票内容|发票内容|项目名称)$/,
  };
  const visible = node => node.getClientRects().length > 0;
  const norm = value => value.replace(/\s+/g, "");
  for (const header of document.querySelectorAll('thead tr, [role="row"]')) {
    if (!visible(header)) continue;
    const headings = [...header.querySelectorAll('th, [role="columnheader"]')];
    const names = headings.map(cell => norm(cell.innerText));
    const columns = names.map(name => Object.keys(labels).find(key => labels[key].test(name)));
    if (columns.filter(Boolean).length < 2 || !names.some(n => /发票|开票/.test(n))) continue;
    const table = header.closest('.next-table, .ant-table, .el-table, [role="grid"], [role="table"]') || header.closest("table");
    if (!table) continue;
    const rows = [], matches = [];
    for (const row of table.querySelectorAll('tbody tr, [role="row"]')) {
      if (!visible(row)) continue;
      const cells = [...row.children];
      if (cells.length !== headings.length || !cells.some(c => c.matches('td,[role="cell"],[role="gridcell"]'))) continue;
      const record = {};
      columns.forEach((key, i) => {
        if (!key) return;
        const value = cells[i].innerText.trim().slice(0, 180);
        if (value && !/^[-—]+$/.test(value)) record[key] = value;
      });
      if (!Object.keys(record).length) continue;
      const index = rows.length;
      const links = [...row.querySelectorAll('a,button,[role="button"]')].filter(visible);
      const detail = links.find(a => norm(a.innerText) === "详情");
      const download = links.find(a => /^(?:下载|下载发票|下载PDF|PDF下载|PDF)$/i.test(norm(a.innerText)));
      const direct = links.find(a => a.matches("a[href]") && /^https?:/.test(a.href) &&
        !a.getAttribute("href").startsWith("#") && !/OFD|XML/i.test(a.innerText) &&
        /下载|PDF/i.test(a.innerText) && a.href !== location.href);
      if (match && (slot === undefined || slot === index) &&
          Object.entries(match).every(([key, value]) => record[key] === value)) {
        matches.push({row, detail, download});
      }
      rows.push({...record, ...(direct ? {pdf: direct.href} : {}),
        ...(detail ? {hasDetail: true} : {}), ...(download ? {download: true} : {}), slot: index});
    }
    if (match) {
      if (matches.length !== 1) return null;
      const hit = matches[0];
      if (marker) {
        const target = action === "row" ? hit.row : hit[action];
        if (!target) return false;
        target.dataset.qingInvoice = marker;
        return true;
      }
      if (action === "detail" || action === "download") {
        if (!hit[action]) return false;
        hit[action].click();
        return true;
      }
      if (action === "rect") {
        hit.row.scrollIntoView({block:"center"});
        const r = hit.row.getBoundingClientRect();
        return {x:r.x + scrollX, y:r.y + scrollY, width:r.width, height:r.height, scale:1};
      }
      return hit.row;
    }
    const pager = [...document.querySelectorAll('.next-pagination,.ant-pagination,.el-pagination,[aria-label="分页"]')].find(visible);
    const active = pager?.querySelector('[aria-current="page"],.next-current,.ant-pagination-item-active,.is-active');
    const next = pager?.querySelector('[aria-label*="下一页"],[title="下一页"],.next-next,.ant-pagination-next,.btn-next');
    const page = Number(active?.textContent.trim()) || Number(new URL(url).searchParams.get("pageIndex")) || 1;
    const hasNext = next ? !next.matches(':disabled,[disabled],[aria-disabled="true"],.disabled,.next-disabled,.ant-pagination-disabled') : rows.length >= 20;
    const pageCount = pager?.querySelector('[aria-label*="共"][aria-label*="页"]')?.getAttribute("aria-label")?.match(/共\s*(\d+)\s*页/);
    const total = pager?.innerText.match(/共\s*(\d+)\s*[个条张]/);
    return {rows, page, next: hasNext, pages: pageCount ? Number(pageCount[1]) : null, total: total ? Number(total[1]) : null};
  }
  return null;
}
