import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

import {
  AI_FILLABLE,
  AI_KEY_NOTE,
  AI_PRIVACY_NOTE,
  aiSettingsPayload,
  applyFill,
  blankKeys,
  bindVisionCheck,
  fillMessage,
  providerPreset,
} from "../static/ai.js";

const categories = ["办公采购", "技术服务", "其他"];

test("only blank inputs that exist on the form are requested", () => {
  const values = {
    supplier: "沪东文具商行", date: "", number: "  ", total: "113.00", tax: "", category: "",
    currency: "CNY", client_id: "",
  };
  assert.deepEqual(blankKeys(values), ["date", "number", "tax", "category"]);
  assert.deepEqual(blankKeys({}), []);
  assert.deepEqual(blankKeys(null), []);
  assert.equal(AI_FILLABLE.length, 12);
});

test("results fill only fields that are still blank", () => {
  const values = { supplier: "", date: "2026-03-01", tax: "", category: "", item: "" };
  const result = {
    fields: {
      supplier: "沪东文具商行", date: "2026-03-18", tax: "13.00", category: "云服务费",
      buyer: "甲公司", item: "  ", document_type: "invoice",
    },
  };
  const { values: next, applied } = applyFill(values, result, categories);
  assert.deepEqual(applied, ["supplier", "tax"]);
  assert.equal(next.supplier, "沪东文具商行");
  assert.equal(next.date, "2026-03-01");
  assert.equal(next.category, "");
  assert.equal(next.item, "");
  assert.equal("buyer" in next, false);
  assert.equal(values.supplier, "");
  assert.deepEqual(applyFill(values, { fields: { category: "技术服务" } }, categories).applied, ["category"]);
  assert.deepEqual(applyFill(values, null, categories).applied, []);
});

test("message counts filled and rejected results", () => {
  assert.equal(
    fillMessage({ label: "阿里云百炼 qwen-plus", rejected: [] }, 3),
    "已由 阿里云百炼 qwen-plus 补全 3 个空白字段，请对照原件确认。",
  );
  assert.equal(
    fillMessage({ label: "阿里云百炼 qwen-plus", rejected: ["total", "tax"] }, 1),
    "已由 阿里云百炼 qwen-plus 补全 1 个空白字段，请对照原件确认。另有 2 个结果与原文不符，未采用。",
  );
  assert.equal(fillMessage({ label: "x", rejected: [] }, 0), "没有找到可补全的内容。");
  assert.equal(
    fillMessage({ rejected: ["date"] }, 0),
    "没有找到可补全的内容。另有 1 个结果与原文不符，未采用。",
  );
});

test("settings payload keeps the saved key when the field is left blank", () => {
  assert.deepEqual(
    aiSettingsPayload({ provider: "bailian", base_url: " https://dashscope.aliyuncs.com/compatible-mode/v1 ", model: " qwen-plus ", api_key: "  ", enabled: 1 }),
    { provider: "bailian", base_url: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen-plus", api_key: null, enabled: true },
  );
  assert.equal(aiSettingsPayload({ api_key: " sk-new " }).api_key, "sk-new");
  const providers = [{ key: "bailian", base_url: "https://a", model: "qwen-plus" }, { key: "custom", base_url: "", model: "" }];
  assert.equal(providerPreset(providers, "custom").base_url, "");
  assert.equal(providerPreset(providers, "nope"), null);
});

test("the workbench wires AI fill into review and member settings", () => {
  const html = fs.readFileSync(new URL("../static/index.html", import.meta.url), "utf8");
  const app = fs.readFileSync(new URL("../static/app.js", import.meta.url), "utf8");
  for (const id of ["aiFill", "suggest", "aiSettings", "aiProvider", "aiBaseUrl", "aiModel", "aiVisionModel", "aiVision", "aiVisionResult", "aiKey", "aiEnabled", "aiSave", "aiTest"]) {
    assert.ok(html.includes(`id="${id}"`), id);
  }
  assert.ok(html.indexOf('id="aiSettings"') > html.indexOf('id="membersPanel"'));
  assert.ok(html.indexOf('id="aiSettings"') < html.indexOf('id="reviewDialog"'));
  assert.ok(html.includes(AI_KEY_NOTE));
  assert.ok(html.includes(AI_PRIVACY_NOTE));
  assert.match(app, /ai\.js\?v=\d{8}-[a-z-]+/);
  assert.match(app, /\/api\/ai\/status/);
  assert.doesNotMatch(app, /innerHTML|insertAdjacentHTML/);
});


test("vision model stays separate from the text model", () => {
  const settings = aiSettingsPayload({ model: "text", vision_model: " vl-test " });
  assert.equal(settings.vision_model, "vl-test");
  assert.equal(settings.model, "text");
});

test("image check requires confirmation and ignores a result after switching documents", async () => {
  const nodes = { aiVision: {}, aiFill: { hidden: false }, aiVisionResult: { replaceChildren() {} } };
  const calls = [];
  const doc = { id: 7, kind: "image/png", status: "review", pages: 1, digest: "abc", revision: 2 };
  const vision = { target: "identity", host: "mock.example.test", model: "vl-test" };
  let active = true;
  const original = globalThis.window;
  try {
    globalThis.window = { confirm: () => false };
    bindVisionCheck({ $: id => nodes[id], doc, ai: { enabled: true, vision }, current: () => active,
      post: async (...args) => { calls.push(args); active = false; },
    });
    await nodes.aiVision.onclick();
    assert.equal(calls.length, 0);
    window.confirm = text => text.includes(vision.host) && text.includes(vision.model);
    await nodes.aiVision.onclick();
    assert.deepEqual(calls, [["/api/docs/7/ai-vision", {
      confirm_image: true, target: "identity", digest: "abc", revision: 2,
    }]]);
    assert.equal(nodes.aiVisionResult.hidden, true);
  } finally {
    globalThis.window = original;
  }
});
