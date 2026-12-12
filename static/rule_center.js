import { categoryLabel, classificationReason, invoiceKindLabel, serverMessage, t } from "./i18n.js";
export function initRuleCenter({ $, element, api, post, patch, refresh, toast, categories, invoiceKinds, clients }) {
  const dialog = $("classificationDialog");
  const message = $("classificationMessage");
  const content = $("classificationContent");
  let ids = [];
  let generation = 0;

  function clear() {
    generation++;
    dialog.close();
    content.replaceChildren();
    message.textContent = "";
  }
  $("classificationClose").onclick = clear;
  dialog.oncancel = clear;

  function button(text, action, style = "outline") {
    const node = element("button", text);
    node.className = style;
    node.onclick = action;
    return node;
  }

  function group(style) {
    const node = element("div");
    node.className = style;
    return node;
  }

  async function open(title, load) {
    const token = ++generation;
    $("classificationTitle").textContent = title;
    message.textContent = t("loading");
    content.replaceChildren();
    if (!dialog.open) dialog.showModal();
    dialog.scrollTop = 0;
    try {
      const render = await load();
      if (token === generation) render();
    } catch (error) {
      if (token === generation) message.textContent = error.message;
    }
  }

  function renderRule(rule) {
    const card = group("discover-card");
    const header = group("tablehead");
    const controls = group("tools");
    const details = group("discover-docs");
    const matches = group("discover-list");
    const path = `/api/rules/${rule.id}`;
    const status = element("strong");
    const toggle = button("", () => run(async () => {
      const enabled = !rule.enabled;
      await patch(path, { enabled });
      rule.enabled = enabled;
      paint();
    }));
    function paint() {
      status.textContent = `${rule.client_name} · ${rule.enabled ? t("enabledStatus") : t("disabled")}`;
      toggle.textContent = rule.enabled ? t("disable") : t("enable");
    }
    const preview = button(t("testRule"), () => run(async () => {
      const { count, items } = await post(path + "/dry-run", {});
      matches.replaceChildren(element("strong", t("thisRuleAloneMatchesDocument", count, count > 100 ? t("showingTheLatest100") : "")));
      for (const item of items) {
        const state = item.status === "approved" ? t("reviewed") : t("awaitingReview");
        matches.append(element("small", t("currentCategoryTags", item.name, state, item.item, categoryLabel(item.category) || "—", item.tags || "—")));
      }
    }));
    async function run(action) {
      toggle.disabled = preview.disabled = true;
      matches.textContent = t("working");
      try {
        matches.replaceChildren();
        await action();
      } catch (error) {
        matches.textContent = error.message;
      } finally {
        toggle.disabled = preview.disabled = false;
      }
    }
    paint();
    controls.append(preview, toggle);
    header.append(status, controls);
    details.append(element("p", t("itemContains", rule.supplier_name, rule.supplier_tax_id, rule.keyword)),
      element("small", t("suggestedCategoryTags", categoryLabel(rule.category) || "—", rule.tags || "—")), matches);
    card.append(header, details);
    content.append(card);
  }

  $("rulesOpen").onclick = () => open(t("classificationRules"), async () => {
    const { rules } = await api("/api/rules");
    return () => {
      message.textContent = rules.length
        ? t("ruleEachTestChecksOnlyThat", rules.length)
        : t("noRulesYetSaveOneWhen");
      rules.forEach(renderRule);
    };
  });

  function checkbox(parent, text) {
    const input = element("input");
    input.type = "checkbox";
    const label = element("label");
    label.append(input, " " + text);
    parent.append(label);
    return input;
  }

  function renderBatch({ items, skipped }, total) {
    const token = generation;
    const tools = group("tools");
    tools.style.cssText = "position:sticky;top:0;background:white;padding:12px 0;z-index:1;flex-wrap:wrap";
    content.append(tools);
    const rows = new Map();
    const all = checkbox(tools, t("selectAll"));
    const summary = element("span");
    const draft = button(t("saveDraft"), () => submit(false));
    const approve = button(t("confirmReview"), () => submit(true), "primary");
    const options = {
      client_id: [["", t("unassigned")], ...clients()],
      direction: [["", t("unconfirmed")], ["purchase", t("purchase")], ["sale", t("sale")]],
      category: [["", t("unconfirmed")], ...categories.map((c) => [c, categoryLabel(c)])],
      invoice_kind: invoiceKinds.map((k) => [k, invoiceKindLabel(k) || t("unconfirmed")]),
    };
    const labels = { client_id: t("assignedCompany"), direction: t("direction"), invoice_kind: t("invoiceType"), category: t("expenseCategory"), tags: t("projectTags") };
    function controls(parent, values, ownerName) {
      const inputs = {};
      const grid = group("auth-field");
      grid.style.cssText = "display:grid;grid-template-columns:repeat(auto-fit,minmax(145px,1fr));gap:10px;margin:10px 0";
      for (const [key, label] of Object.entries(labels)) {
        const wrapper = element("label", label);
        const input = element(options[key] ? "select" : "input");
        input.style.cssText = "width:100%;min-width:0";
        if (options[key]) {
          if (!values) input.add(new Option(t("keepExisting"), "keep"));
          for (const [id, name] of options[key]) input.add(new Option(name, id));
          if (values && !options[key].some(([id]) => id === values[key])) {
            input.add(new Option(key === "client_id" ? ownerName : values[key], values[key]));
          }
        } else {
          input.maxLength = 500;
          input.placeholder = values ? t("commaSeparated") : t("leaveBlankToKeepExisting");
        }
        if (values) input.value = values[key];
        wrapper.append(input);
        grid.append(wrapper);
        inputs[key] = input;
      }
      parent.append(grid);
      return inputs;
    }
    const common = group("discover-docs");
    const edits = controls(common);
    common.append(button(t("applyToSelectedDocuments"), () => {
      for (const row of selected()) {
        for (const [key, input] of Object.entries(edits)) {
          if (options[key] ? input.value === "keep" : !input.value.trim()) continue;
          if (key === "client_id" && row.inputs[key].value !== input.value) row.confirm.checked = false;
          row.inputs[key].value = input.value;
        }
      }
    }));
    tools.append(summary, draft, approve);
    content.append(common);
    message.textContent = t("suggestionsAreUnsavedConfirmEachDocument", total > 500 ? t("showingOnlyTheFirst500Documents") : "");
    for (const skip of skipped) content.append(element("p", `#${skip.id} ${skip.reason}`));
    for (const item of items) {
      const card = group("discover-card");
      const head = group("tablehead");
      const fields = item.fields;
      const selected = checkbox(head, `${fields.supplier || item.name} · ${fields.number || item.name} · ${fields.currency} ${fields.total}`);
      selected.onchange = update;
      const confirm = checkbox(head, t("confirmCompany"));
      const body = group("discover-docs");
      const current = Object.keys(labels).map((key) => {
        if (key === "client_id") return fields.client_name || t("unassigned");
        return options[key]?.find(([id]) => id === fields[key])?.[1] || fields[key] || "—";
      });
      body.append(element("small", `${fields.item} · ${classificationReason(item.reason)}`),
        element("small", t("current", current.join(" · "))));
      const inputs = controls(body, item.suggested, fields.client_name);
      inputs.client_id.onchange = () => { confirm.checked = false; };
      const issue = element("p", item.issues.map(serverMessage).join(t("comma")));
      issue.className = "field-error";
      body.append(issue);
      card.append(head, body);
      content.append(card);
      rows.set(item.id, { item, card, selected, inputs, confirm, issue });
    }
    function selected() { return [...rows.values()].filter((row) => row.selected.checked); }
    function update() {
      const count = selected().length;
      all.checked = !!count && count === rows.size;
      all.indeterminate = !!count && count < rows.size;
      summary.textContent = t("ofSelected", count, rows.size);
      draft.disabled = approve.disabled = !count;
    }
    all.onchange = () => {
      for (const row of rows.values()) row.selected.checked = all.checked;
      update();
    };
    update();
    async function submit(approve) {
      const docs = selected().map(({ item, inputs, confirm }) => ({
        id: item.id, revision: item.revision, confirm_client: confirm.checked,
        fields: Object.fromEntries(Object.entries(inputs).map(([key, input]) => [key, input.value])),
      }));
      if (approve && !window.confirm(t("confirmReviewOfSelectedDocumentOnly", docs.length))) return;
      content.inert = true;
      try {
        const result = await post("/api/batch/review", { approve, docs });
        await refresh();
        if (token !== generation) return;
        for (const id of result.updated) {
          rows.get(id).card.remove();
          rows.delete(id);
        }
        for (const skip of result.skipped) rows.get(skip.id).issue.textContent = skip.reason;
        const report = t("batchReport", approve ? t("reviewed") : t("draftsSaved"), result.updated.length, result.skipped.length);
        if (!rows.size) { clear(); toast(report); }
        else { message.textContent = report; update(); dialog.scrollTop = 0; }
      } catch (error) {
        if (token === generation) message.textContent = error.message;
      } finally {
        content.inert = false;
      }
    }
  }
  $("batchOpen").onclick = () => open(t("batchReview"), async () => {
    const total = ids.length;
    const result = await post("/api/batch/suggestions", { ids: ids.slice(0, 500) });
    return () => renderBatch(result, total);
  });
  return {
    clear,
    setRows(rows, hidden) {
      ids = rows.map((row) => row.id);
      $("batchOpen").hidden = hidden;
      $("batchOpen").disabled = !ids.length;
    },
  };
}
