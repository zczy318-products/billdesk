import assert from "node:assert/strict";
import test from "node:test";
import { appearanceFor, appearanceKey } from "../static/appearance.js";

const classic = { layout: "classic", palette: "classic", mode: "light", density: "standard" };
const modern = { ...classic, layout: "modern", palette: "jade" };

test("only an explicit new-account flag enables the modern Jade defaults", () => {
  for (const modern_default of [undefined, false, 1, "true"]) {
    assert.deepEqual(appearanceFor({ modern_default }), classic);
  }
  assert.deepEqual(appearanceFor({ modern_default: true }), modern);
  assert.deepEqual(appearanceFor({ modern_default: true }, classic), classic);
});

test("appearance keys prefer opaque IDs and isolate legacy accounts and workspaces", () => {
  const workspace = { domain: "example.test" };
  const user = { id: 1, email: "member@example.test" };
  const key = appearanceKey({ user, workspace });
  assert.equal(key, appearanceKey({ user: { ...user, role: "admin" }, workspace }));
  assert.notEqual(key, appearanceKey({ user, workspace: { domain: "second.test" } }));
  assert.notEqual(key, appearanceKey({ user: { ...user, id: 2 }, workspace }));
  assert.equal(appearanceKey({ user }), null);
  const opaque = appearanceKey({ user: { ...user, appearance_id: "opaque" }, workspace });
  assert.equal(opaque, appearanceKey({ user: { appearance_id: "opaque" } }));
  assert.doesNotMatch(opaque, /example|member/);
  assert.notEqual(opaque, appearanceKey({ user: { appearance_id: "another" } }));
});

test("palette, mode, density and layout survive independently, including light Midnight", () => {
  for (const layout of ["classic", "modern"]) {
    for (const palette of ["classic", "jade", "indigo", "midnight"]) {
      for (const mode of ["light", "dark", "system"]) {
        for (const density of ["standard", "compact"]) {
          const settings = { layout, palette, mode, density };
          assert.deepEqual(appearanceFor({}, settings), settings);
        }
      }
    }
  }
  assert.deepEqual(appearanceFor({}, { palette: "midnight" }), { ...classic, palette: "midnight", mode: "dark" });
});

test("corrupt entries fall back per field without carrying arbitrary settings", () => {
  const invalid = { layout: "other", palette: [], mode: 1, density: "compact", email: "abc" };
  assert.deepEqual(appearanceFor({ modern_default: true }, invalid), { ...modern, density: "compact" });
  for (const saved of [null, 7, [], "bad"]) assert.deepEqual(appearanceFor({}, saved), classic);
});
