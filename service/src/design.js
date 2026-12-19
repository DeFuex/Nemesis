const { z } = require("zod");

const ABILITIES = {
  cap_reflect: {
    telegraph_duration: [0.5, 1.2],
    duration: [0.8, 1.8],
    recovery: [1.0, 2.2],
    cooldown: [6.0, 14.0],
  },
  offset_volley: {
    aim_lead: [0.2, 1.2],
    cooldown: [4.0, 12.0],
  },
};

const enemySchema = z.object({
  schema_version: z.literal(1),
  id: z.string().min(1).max(40),
  name: z.string().min(1).max(48),
  archetype: z.string().min(1).max(40),
  design: z.object({
    observation: z.string().min(1).max(240),
    objective: z.string().min(1).max(240),
    counterplay: z.string().min(1).max(240),
  }),
  stats: z.object({
    health_multiplier: z.number().min(0.75).max(1.25),
  }),
  abilities: z.array(z.object({
    id: z.enum(["cap_reflect", "offset_volley"]),
    telegraph_duration: z.number().optional(),
    duration: z.number().optional(),
    recovery: z.number().optional(),
    cooldown: z.number().optional(),
    aim_lead: z.number().optional(),
  })).min(1).max(2),
  appearance: z.object({
    palette: z.literal("violet"),
    scale: z.number().min(1.0).max(1.2),
  }),
});

function inRange(value, bounds, fallback) {
  const number = Number(value);
  if (!Number.isFinite(number)) return fallback;
  return Math.min(bounds[1], Math.max(bounds[0], number));
}

function validateEnemy(raw) {
  const candidate = raw && typeof raw === "object" ? JSON.parse(JSON.stringify(raw)) : raw;
  if (candidate && candidate.stats) {
    candidate.stats.health_multiplier = inRange(candidate.stats.health_multiplier, [0.75, 1.25], 1.0);
  }
  if (candidate && candidate.appearance) {
    candidate.appearance.palette = "violet";
    candidate.appearance.scale = inRange(candidate.appearance.scale, [1.0, 1.2], 1.1);
  }
  const parsed = enemySchema.safeParse(candidate);
  if (!parsed.success) {
    return { ok: false, error: parsed.error.issues.map((issue) => issue.message).join("; ") };
  }
  const enemy = parsed.data;
  const seen = new Set();
  for (const ability of enemy.abilities) {
    if (seen.has(ability.id)) return { ok: false, error: "duplicate ability" };
    seen.add(ability.id);
    const bounds = ABILITIES[ability.id];
    if (ability.id === "cap_reflect") {
      ability.telegraph_duration = inRange(ability.telegraph_duration, bounds.telegraph_duration, 0.8);
      ability.duration = inRange(ability.duration, bounds.duration, 1.2);
      ability.recovery = inRange(ability.recovery, bounds.recovery, 1.5);
      ability.cooldown = inRange(ability.cooldown, bounds.cooldown, 7.0);
    } else {
      ability.aim_lead = inRange(ability.aim_lead, bounds.aim_lead, 0.9);
      ability.cooldown = inRange(ability.cooldown, bounds.cooldown, 6.0);
    }
  }
  return { ok: true, enemy };
}

function adaptationAllowed(summary) {
  const director = summary && summary.director ? summary.director : {};
  const intensity = Number(director.intensity || 0);
  const phase = String(director.phase || "BUILD");
  if (phase === "PEAK" || phase === "RELAX") return false;
  if (intensity >= 61) return false;
  return true;
}

function mockEnemy(summary) {
  const player = summary && summary.player ? summary.player : {};
  const ranged = Number(player.ranged_ratio || 0);
  const dash = String(player.preferred_dash_direction || "");
  const archetype = String((summary && summary.enemies && summary.enemies.archetype) || "enemy").slice(0, 40);
  const reflect = ranged >= 0.55 || dash.length === 0;
  const health = Number(player.health_ratio || 1);
  const damage = Number(player.fight_damage != null ? player.fight_damage : player.damage_received || 0);
  let multiplier = 1.0;
  let tone = "steady";
  if (health < 0.55 || damage >= 18) {
    multiplier = 0.78;
    tone = "easier";
  } else if (health >= 0.8 && damage <= 8) {
    multiplier = 1.22;
    tone = "harder";
  }
  const ability = reflect
    ? { id: "cap_reflect", telegraph_duration: 0.8, duration: 1.2, recovery: 1.5, cooldown: 7.0 }
    : { id: "offset_volley", aim_lead: 0.9, cooldown: 6.0 };
  return {
    schema_version: 1,
    id: (tone + "_" + archetype).slice(0, 40),
    name: tone === "easier" ? "Easier enemy" : tone === "harder" ? "Harder enemy" : (reflect ? "Reflecting enemy" : "Adapted enemy"),
    archetype,
    design: {
      observation: reflect
        ? "The player is relying on ranged attacks and keeping distance."
        : "The player keeps escaping toward " + (dash || "one side") + ".",
      objective: reflect
        ? "Make a blaster shot come back at the player."
        : "Punish a repeated escape direction.",
      counterplay: reflect
        ? "Stop shooting during the cap glow, or step in during the recovery window."
        : "Change dodge direction, or interrupt the volley.",
    },
    stats: { health_multiplier: multiplier },
    abilities: [ability],
    appearance: { palette: "violet", scale: 1.1 },
  };
}

function designFromSummary(summary) {
  if (!adaptationAllowed(summary)) {
    return { enemy: null, reason: "intensity suppresses a new counter" };
  }
  const checked = validateEnemy(mockEnemy(summary));
  if (!checked.ok) return { enemy: null, reason: checked.error };
  return { enemy: checked.enemy, reason: "mock" };
}

module.exports = { enemySchema, validateEnemy, adaptationAllowed, mockEnemy, designFromSummary };
