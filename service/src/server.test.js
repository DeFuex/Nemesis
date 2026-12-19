const assert = require("assert");
const { validateEnemy, designFromSummary, adaptationAllowed } = require("./design");
const { safeAssetId, startAsset, getAsset, runtimeStatus } = require("./assets");

const ranged = {
  player: { ranged_ratio: 0.9, preferred_dash_direction: "right" },
  director: { intensity: 20, phase: "BUILD" },
};
const designed = designFromSummary(ranged);
assert.equal(designed.enemy.abilities[0].id, "cap_reflect");
assert.equal(designed.enemy.appearance.palette, "violet");

const hot = designFromSummary({ player: { ranged_ratio: 1 }, director: { intensity: 80, phase: "PEAK" } });
assert.equal(hot.enemy, null);
assert.equal(adaptationAllowed({ director: { intensity: 20, phase: "RELAX" } }), false);

const bad = validateEnemy({ schema_version: 1, id: "x", name: "x", archetype: "goblin" });
assert.equal(bad.ok, false);
const other = validateEnemy(Object.assign({}, designed.enemy, { archetype: "goblin", id: "harder_goblin" }));
assert.equal(other.ok, true);
assert.equal(other.enemy.archetype, "goblin");

const injected = validateEnemy(Object.assign({}, designed.enemy, {
  abilities: [{ id: "execute_gdscript", cooldown: 1 }],
}));
assert.equal(injected.ok, false);

assert.equal(safeAssetId("mirrorcap_001"), "mirrorcap_001");
assert.equal(safeAssetId("anticipator_001"), "anticipator_001");
assert.equal(safeAssetId("Spore-Cap"), "spore-cap");
assert.equal(safeAssetId("../etc"), "");
assert.equal(safeAssetId("foo/bar"), "");
assert.equal(safeAssetId(".."), "");
assert.equal(safeAssetId(""), "");
assert.equal(safeAssetId("a".repeat(40)), "");
assert.equal(getAsset("../secret"), null);
assert.throws(() => startAsset("../escape", "prompt"), /invalid asset id/);

const previousMeshy = process.env.MESHY_API_KEY;
delete process.env.MESHY_API_KEY;
const blocked = startAsset("blocked_test_creature", "a violet mushroom creature");
assert.equal(blocked.status, "blocked");
assert.equal(blocked.stage, "needs_meshy_key");
assert.match(blocked.error, /MESHY_API_KEY/);
assert.equal(startAsset("blocked_test_creature", "a violet mushroom creature").status, "blocked");
if (previousMeshy) process.env.MESHY_API_KEY = previousMeshy;

runtimeStatus().then((status) => {
  assert.equal(typeof status.meshy_key, "boolean");
  assert.equal(status.meshy_key, Boolean(process.env.MESHY_API_KEY && String(process.env.MESHY_API_KEY).trim()));
  assert.equal(status.meshy_key_hint, "set MESHY_API_KEY in service/.env");
  assert.equal(JSON.stringify(status).includes(String(previousMeshy || "___no_meshy_key___")), false);
  console.log("nemesis design tests passed");
}).catch((error) => {
  console.error(error);
  process.exit(1);
});
