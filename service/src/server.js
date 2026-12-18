const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const fastify = require("fastify")({ logger: true });
const { z } = require("zod");
const { validateEnemy, adaptationAllowed, designFromSummary } = require("./design");
const { designWithGrok } = require("./grok");
const { runtimeStatus, startAsset, getAsset, safeAssetId } = require("./assets");

const envFile = path.join(__dirname, "..", ".env");
if (fs.existsSync(envFile)) {
  for (const line of fs.readFileSync(envFile, "utf8").split("\n")) {
    const match = line.match(/^([A-Z0-9_]+)=(.*)$/);
    if (match && !process.env[match[1]]) process.env[match[1]] = match[2].trim();
  }
}

const PORT = Number(process.env.PORT || 8787);
const BUDGET = Number(process.env.NEMESIS_TOKEN_BUDGET || 40000);
const MODEL = process.env.XAI_MODEL || "grok-4.20-0309-non-reasoning";
const DATA_DIR = path.join(__dirname, "..", "data");
let tokensUsed = 0;
const cache = new Map();

const summarySchema = z.object({
  schema_version: z.literal(1).optional(),
  player: z.object({
    health_ratio: z.number().optional(),
    ranged_ratio: z.number().optional(),
    melee_ratio: z.number().optional(),
    preferred_dash_direction: z.string().optional(),
    dash_count: z.number().optional(),
    damage_received: z.number().optional(),
  }).passthrough(),
  director: z.object({
    intensity: z.number().optional(),
    phase: z.string().optional(),
  }).passthrough().optional(),
}).passthrough();

const JSON_SCHEMA = {
  type: "object",
  additionalProperties: false,
  required: ["schema_version", "id", "name", "archetype", "design", "stats", "abilities", "appearance"],
  properties: {
    schema_version: { type: "integer" },
    id: { type: "string" },
    name: { type: "string" },
    archetype: { type: "string" },
    design: {
      type: "object",
      additionalProperties: false,
      required: ["observation", "objective", "counterplay"],
      properties: {
        observation: { type: "string" },
        objective: { type: "string" },
        counterplay: { type: "string" },
      },
    },
    stats: {
      type: "object",
      additionalProperties: false,
      required: ["health_multiplier"],
      properties: { health_multiplier: { type: "number", minimum: 0.75, maximum: 1.25 } },
    },
    abilities: {
      type: "array",
      items: {
        type: "object",
        additionalProperties: false,
        required: ["id"],
        properties: {
          id: { type: "string", enum: ["cap_reflect", "offset_volley"] },
          telegraph_duration: { type: "number", minimum: 0.5, maximum: 1.2 },
          duration: { type: "number", minimum: 0.8, maximum: 1.8 },
          recovery: { type: "number", minimum: 1.0, maximum: 2.2 },
          cooldown: { type: "number", minimum: 4.0, maximum: 14.0 },
          aim_lead: { type: "number", minimum: 0.2, maximum: 1.2 },
        },
      },
    },
    appearance: {
      type: "object",
      additionalProperties: false,
      required: ["palette", "scale"],
      properties: {
        palette: { type: "string", enum: ["violet"] },
        scale: { type: "number", minimum: 1.0, maximum: 1.2 },
      },
    },
  },
};

function cacheKey(summary) {
  return crypto.createHash("sha1").update(JSON.stringify({
    ranged: summary.player && summary.player.ranged_ratio,
    dash: summary.player && summary.player.preferred_dash_direction,
    health: summary.player && summary.player.health_ratio,
    damage: summary.player && (summary.player.fight_damage || summary.player.damage_received),
    intensity: summary.director && summary.director.intensity,
    phase: summary.director && summary.director.phase,
  })).digest("hex");
}

fastify.get("/health", async () => {
  const runtime = await runtimeStatus();
  return {
    ok: true,
    mode: process.env.XAI_API_KEY ? "live" : "mock",
    tokens_used: tokensUsed,
    tokens_remaining: Math.max(0, BUDGET - tokensUsed),
    blender: runtime.blender,
    blender_mcp: runtime.blender_mcp,
    meshy_key: Boolean(runtime.meshy_key),
    meshy_key_hint: runtime.meshy_key_hint || "set MESHY_API_KEY in service/.env",
  };
});

fastify.post("/v1/assets", async (request, reply) => {
  const id = request.body && request.body.id;
  const prompt = request.body && request.body.prompt;
  if (!id || !prompt) {
    reply.code(400);
    return { ok: false, error: "id and prompt are required" };
  }
  const slug = safeAssetId(id);
  if (!slug) {
    reply.code(400);
    return { ok: false, error: "id must be a short slug of letters, digits, hyphen, or underscore" };
  }
  return { ok: true, asset: startAsset(slug, String(prompt)) };
});

fastify.get("/v1/assets/:id", async (request, reply) => {
  const slug = safeAssetId(request.params.id);
  if (!slug) {
    reply.code(400);
    return { ok: false, error: "id must be a short slug of letters, digits, hyphen, or underscore" };
  }
  const asset = getAsset(slug);
  if (!asset) {
    reply.code(404);
    return { ok: false, error: "unknown asset" };
  }
  return { ok: true, asset };
});

fastify.post("/v1/designs", async (request, reply) => {
  const parsed = summarySchema.safeParse(request.body);
  if (!parsed.success) {
    reply.code(400);
    return { ok: false, error: "invalid summary" };
  }
  const summary = parsed.data;
  if (!adaptationAllowed(summary)) {
    return {
      ok: true,
      source: "policy",
      enemy: null,
      reason: "intensity suppresses a new counter",
      tokens_used: tokensUsed,
      tokens_remaining: Math.max(0, BUDGET - tokensUsed),
    };
  }
  const key = cacheKey(summary);
  if (cache.has(key)) {
    return Object.assign({ ok: true, source: "cache", cached: true }, cache.get(key), {
      tokens_used: tokensUsed,
      tokens_remaining: Math.max(0, BUDGET - tokensUsed),
    });
  }
  let source = "mock";
  let enemy = null;
  let reason = "mock";
  const apiKey = process.env.XAI_API_KEY || "";
  if (apiKey && tokensUsed < BUDGET) {
    try {
      const live = await designWithGrok(apiKey, MODEL, summary, JSON_SCHEMA);
      tokensUsed += live.tokens;
      const checked = validateEnemy(live.raw);
      if (checked.ok) {
        enemy = checked.enemy;
        source = "grok";
        reason = "grok";
      } else {
        reason = "grok definition rejected: " + checked.error;
      }
    } catch (error) {
      reason = "grok failed: " + error.message;
    }
  } else if (apiKey && tokensUsed >= BUDGET) {
    source = "budget";
    reason = "token budget spent";
  }
  if (!enemy) {
    const fallback = designFromSummary(summary);
    enemy = fallback.enemy;
    if (source === "mock" && reason === "mock") reason = fallback.reason;
  }
  const result = { enemy, reason };
  if (enemy) cache.set(key, result);
  return {
    ok: true,
    source,
    enemy,
    reason,
    tokens_used: tokensUsed,
    tokens_remaining: Math.max(0, BUDGET - tokensUsed),
  };
});

fastify.post("/v1/evaluations", async (request, reply) => {
  if (!request.body || typeof request.body !== "object") {
    reply.code(400);
    return { ok: false, error: "invalid evaluation" };
  }
  fs.mkdirSync(DATA_DIR, { recursive: true });
  fs.appendFileSync(path.join(DATA_DIR, "evaluations.jsonl"), JSON.stringify(request.body) + "\n");
  return { ok: true };
});

fastify.listen({ port: PORT, host: "127.0.0.1" }).catch((error) => {
  fastify.log.error(error);
  process.exit(1);
});
