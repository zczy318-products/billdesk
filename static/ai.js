import { serverMessage, t } from "./i18n.js";
export const AI_FILLABLE = [
  "supplier", "supplier_tax_id", "buyer", "buyer_tax_id", "date", "number", "item",
  "subtotal", "tax", "total", "currency", "category",
];
export const AI_KEY_NOTE =
  t("aiKeyNote");
export const AI_PRIVACY_NOTE = t("aiPrivacyNote");
export const AI_MODEL_HINT = t("popularModelsIncludeQwenPlusQwen");
export const AI_KEY_SAVED = t("savedLeaveBlankToKeepUnchanged");

const blank = (value) => String(value ?? "").trim() === "";

// Keys missing from `values` have no input on the form and are never requested.
export function blankKeys(values) {
  return AI_FILLABLE.filter((key) => Object.prototype.hasOwnProperty.call(values || {}, key) && blank(values[key]));
}

// Values the reviewer still left blank take the model result; anything typed meanwhile is kept.
export function applyFill(values, result, categories) {
  const next = { ...(values || {}) };
  const applied = [];
  for (const [key, raw] of Object.entries(result?.fields || {})) {
    if (!AI_FILLABLE.includes(key) || !Object.prototype.hasOwnProperty.call(next, key) || !blank(next[key])) continue;
    const value = String(raw ?? "").trim();
    if (!value || (key === "category" && !(categories || []).includes(value))) continue;
    next[key] = value;
    applied.push(key);
  }
  return { values: next, applied };
}

export function fillMessage(result, appliedCount) {
  const count = Number(appliedCount) || 0;
  const label = String(result?.label || "").trim() || "AI";
  let text = count ? t("filledBlankFieldCheckAgainstThe", label, count) : t("noMissingInformationFound");
  const rejected = Array.isArray(result?.rejected) ? result.rejected.length : 0;
  if (rejected) text += t("anotherResultDidNotMatchThe", rejected);
  return text;
}

export function showAnalysis(result, fields, select, onChoose) {
  const panel = document.createElement("section");
  const issues = result.anomalies || [];
  panel.id = "aiAnalysis";
  panel.className = "attribution-panel" + (issues.length ? " needs-confirm" : "");
  panel.setAttribute("role", "status");
  const add = (tag, text) => {
    const node = document.createElement(tag);
    node.textContent = text;
    panel.append(node);
    return node;
  };
  add("h3", t("invoiceAnalysisVerifyBeforeSaving"));
  for (const issue of issues) add("p", t("evidenceWithContext", issue.message, issue.evidence));
  for (const company of result.company_suggestions || []) {
    const id = company.client_id;
    if (!select || !id || !Array.from(select.options).some(option => option.value === id && !option.disabled)) continue;
    const button = add("button", t("assignTo", company.name));
    button.type = "button";
    button.className = "link";
    button.onclick = () => onChoose(id);
    add("p", t("originalText", company.evidence));
  }
  if (panel.childElementCount === 1) add("p", t("noMatchingCompanyOrPotentialIssues"));
  fields.prepend(panel);
}

export function providerPreset(providers, key) {
  return (providers || []).find((item) => item.key === key) || null;
}

export function aiSettingsPayload(values) {
  const key = String(values?.api_key || "").trim();
  return {
    provider: String(values?.provider || "bailian"),
    base_url: String(values?.base_url || "").trim(),
    model: String(values?.model || "").trim(),
    ...(values?.vision_model == null ? {} : { vision_model: values.vision_model.trim() }),
    api_key: key || null,
    enabled: !!values?.enabled,
  };
}

export function initAiSettings({ $, api, post }) {
  let active = false, busy = false, providers = [];
  const put = (path, data) =>
    api(path, { method: "PUT", headers: { "Content-Type": "application/json" }, body: JSON.stringify(data) });
  const message = (text) => { $("aiFormMessage").textContent = text; };

  function controls() {
    for (const id of ["aiProvider", "aiBaseUrl", "aiModel", "aiVisionModel", "aiKey", "aiEnabled", "aiSave", "aiTest"]) $(id).disabled = busy;
  }

  function fill(settings) {
    providers = Array.isArray(settings.providers) ? settings.providers : [];
    const select = $("aiProvider");
    select.replaceChildren(...providers.map((item) => new Option(serverMessage(item.name), item.key)));
    select.value = settings.provider || "bailian";
    $("aiBaseUrl").value = settings.base_url || "";
    $("aiModel").value = settings.model || "";
    $("aiVisionModel").value = settings.vision_model || "";
    $("aiKey").value = "";
    $("aiKey").placeholder = settings.has_api_key ? AI_KEY_SAVED : "";
    $("aiKeyHint").textContent = settings.has_api_key ? t("saved") : t("noApiKeySaved");
    $("aiEnabled").checked = !!settings.enabled;
  }

  async function load() {
    if (!active) return;
    message("");
    try {
      const settings = await api("/api/ai/settings");
      if (active) fill(settings);
    } catch (error) {
      if (active) message(error.message);
    }
  }

  async function run(task) {
    if (busy) return;
    busy = true;
    controls();
    try { await task(); }
    finally { busy = false; controls(); }
  }

  $("aiProvider").onchange = () => {
    const preset = providerPreset(providers, $("aiProvider").value);
    if (!preset) return;
    $("aiBaseUrl").value = preset.base_url || "";
    $("aiModel").value = preset.model || "";
    $("aiVisionModel").value = preset.vision_model || "";
  };
  $("aiForm").onsubmit = (event) => {
    event.preventDefault();
    run(async () => {
      try {
        fill(await put("/api/ai/settings", aiSettingsPayload({
          provider: $("aiProvider").value,
          base_url: $("aiBaseUrl").value,
          model: $("aiModel").value,
          vision_model: $("aiVisionModel").value,
          api_key: $("aiKey").value,
          enabled: $("aiEnabled").checked,
        })));
        message(t("savedNotice"));
      } catch (error) {
        message(error.message === "vision_invalid_model" ? t("visionInvalidModel") : error.message);
      }
    });
  };
  $("aiTest").onclick = () => run(async () => {
    message(t("connectingToTheModelWithSaved"));
    try {
      const result = await post("/api/ai/test", {});
      message(t("connectedTo", result.label));
    } catch (error) {
      message(error.message);
    }
  });

  return {
    bindVision(doc, ai, labels, current) {
      bindVisionCheck({ $, doc, ai, labels, post, current });
    },
    setActive(value) {
      const next = !!value;
      if (active === next) return;
      active = next;
      if (active) load();
    },
    clear() {
      active = false;
      providers = [];
      $("aiVision").onclick = null;
      $("aiVisionResult").replaceChildren();
      message("");
      $("aiKey").value = "";
    },
  };
}

export function visionError(error) {
  switch (error.message) {
    case "vision_changed": return t("visionChanged");
    case "vision_unavailable": return t("visionUnavailable");
    case "vision_invalid_result": return t("visionInvalidResult");
    default: return t("visionFailed");
  }
}

export function bindVisionCheck({ $, doc, ai, labels, post, current }) {
  const button = $("aiVision"), panel = $("aiVisionResult");
  const vision = ai.vision;
  panel.hidden = true;
  panel.replaceChildren();
  button.hidden = !ai.enabled || $("aiFill").hidden || doc.status !== "review" || !vision?.target ||
    !["application/pdf", "image/jpeg", "image/png", "image/webp"].includes(doc.kind) ||
    !(doc.pages > 0 && doc.pages <= 5);
  button.disabled = false;
  button.textContent = t("visionCheck");
  button.onclick = async () => {
    if (button.hidden || button.disabled || !current()) return;
    if (!window.confirm(t("visionConfirm", doc.pages, vision.host, vision.model))) return;
    button.disabled = true;
    button.textContent = t("visionChecking");
    panel.hidden = true;
    panel.replaceChildren();
    try {
      const result = await post(`/api/docs/${doc.id}/ai-vision`, {
        confirm_image: true, target: vision.target, digest: doc.digest, revision: doc.revision,
      });
      if (!current()) return;
      panel.classList.toggle("needs-confirm", result.differences > 0);
      const title = document.createElement("h3");
      title.textContent = t("visionSummary", result.differences);
      panel.append(title);
      for (const row of result.comparisons) {
        if (!Object.hasOwn(labels, row.field)) continue;
        const line = document.createElement("p");
        line.style.overflowWrap = "anywhere";
        const label = document.createElement(row.different ? "strong" : "span");
        label.textContent = row.different ? t("visionDifference", labels[row.field]) : labels[row.field];
        line.append(label, document.createElement("br"), t("visionValues", row.ocr || t("visionMissing"), row.vision || t("visionMissing")));
        panel.append(line);
      }
    } catch (error) {
      if (!current()) return;
      panel.classList.add("needs-confirm");
      panel.textContent = visionError(error);
    } finally {
      if (current()) {
        panel.hidden = false;
        button.disabled = false;
        button.textContent = t("visionCheck");
      }
    }
  };
}
