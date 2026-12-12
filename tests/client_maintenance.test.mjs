import assert from "node:assert/strict";
import test from "node:test";

import {
  activeClients,
  assignRequest,
  assignSummary,
  catalogOrder,
  defaultChecked,
  nextQueued,
  normalizeClients,
  normalizeQueue,
  queueChips,
  queueIds,
  selectableDocs,
} from "../static/clients.js";

test("deactivated clients leave pickers and sort last in the catalog", () => {
  const clients = normalizeClients({ clients: [
    { id: 1, name: "乙公司", tax_id: "", active: false },
    { id: 2, name: "甲公司", tax_id: "" },
    { id: 3, name: "丙公司", tax_id: "", active: true },
  ] });
  assert.equal(clients[1].active, true);
  assert.deepEqual(activeClients(clients).map((c) => c.id), [3, 2]);
  assert.deepEqual(catalogOrder(clients).map((c) => c.id), [3, 2, 1]);
});

test("queue chips count each kind and skip empty kinds", () => {
  const items = normalizeQueue({ items: [
    { id: 9, kinds: ["attribution", "missing"], issues: ["公司归属存在冲突"] },
    { id: 7, kinds: ["missing"], issues: ["日期缺失或无效"] },
    { id: "bad", kinds: ["missing"] },
  ] });
  assert.equal(items.length, 2);
  assert.deepEqual(queueChips(items), [
    { kind: "attribution", label: "归属冲突", count: 1 },
    { kind: "missing", label: "缺字段", count: 2 },
  ]);
  assert.deepEqual(queueIds(items, "missing"), [9, 7]);
});

test("the next queued invoice follows queue order and wraps", () => {
  assert.equal(nextQueued([9, 7, 5], 7), 5);
  assert.equal(nextQueued([9, 7, 5], 5), 9);
  assert.equal(nextQueued([9, 5], 7), 9);
  assert.equal(nextQueued([7], 7), null);
  assert.equal(nextQueued([], 7), null);
});

test("assign request keeps checked selectable rows only", () => {
  const candidate = {
    key: "tax:X", name: "客户甲", tax_id: "91310000123456789A", client_id: null,
    docs: [
      { id: 1, revision: 3, note: "" },
      { id: 2, revision: 1, note: "另一方也是公司", locked: false },
      { id: 3, revision: 1, note: "购买方和销售方是同一家公司", locked: true },
      { id: 4, revision: 2, note: "" },
    ],
  };
  assert.deepEqual(selectableDocs(candidate).map((d) => d.id), [1, 2, 4]);
  assert.deepEqual(defaultChecked(candidate), [1, 4]);
  assert.deepEqual(assignRequest(candidate, [1, 3]), {
    name: "客户甲", tax_id: "91310000123456789A", docs: [{ id: 1, revision: 3 }],
  });
  assert.deepEqual(assignRequest({ ...candidate, client_id: 5 }, [4]), {
    client_id: 5, docs: [{ id: 4, revision: 2 }],
  });
  assert.deepEqual(assignRequest({ ...candidate, client_id: 5 }, [2]), {
    client_id: 5, docs: [{ id: 2, revision: 1 }], allow_two_client: true,
  });
  assert.equal(assignRequest(candidate, [3]), null);
});

test("assign summary names the client and each distinct skip reason", () => {
  assert.equal(
    assignSummary({ client: { name: "客户甲" }, assigned: [1, 2], skipped: [
      { id: 3, reason: "已有归属" }, { id: 4, reason: "已有归属" },
    ] }),
    "已把 2 张发票归入「客户甲」。另有 2 张未归入：已有归属。",
  );
});
