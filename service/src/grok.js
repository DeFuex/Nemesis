const SYSTEM = [
  "You design one enemy variant for the host game.",
  "Return only JSON matching the schema.",
  "Archetype must match the enemy archetype in the fight summary.",
  "Use only abilities cap_reflect or offset_volley.",
  "Every design needs an observation, an objective, and counterplay.",
  "Do not emit GDScript.",
  "If the player is ranged-heavy, prefer cap_reflect.",
  "If the player repeats one dash direction, prefer offset_volley.",
  "health_multiplier must be between 0.75 and 1.25.",
  "If the player is hurt or taking heavy damage, lower health_multiplier so the enemy gets weaker.",
  "If the player is healthy and barely hurt, raise health_multiplier so the enemy gets harder.",
  "appearance.palette must be violet.",
  "appearance.scale must be between 1.0 and 1.2.",
].join(" ");

function extractText(response) {
  if (typeof response.output_text === "string" && response.output_text.trim()) return response.output_text;
  const output = Array.isArray(response.output) ? response.output : [];
  for (const item of output) {
    const content = Array.isArray(item.content) ? item.content : [];
    for (const part of content) {
      if (part && typeof part.text === "string" && part.text.trim()) return part.text;
    }
  }
  return "";
}

async function designWithGrok(apiKey, model, summary, schema) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 20000);
  try {
    const response = await fetch("https://api.x.ai/v1/responses", {
      method: "POST",
      signal: controller.signal,
      headers: {
        "Content-Type": "application/json",
        Authorization: "Bearer " + apiKey,
      },
      body: JSON.stringify({
        model,
        input: [
          { role: "system", content: SYSTEM },
          { role: "user", content: JSON.stringify(summary) },
        ],
        text: {
          format: {
            type: "json_schema",
            name: "enemy_definition",
            schema,
            strict: true,
          },
        },
        max_output_tokens: 700,
      }),
    });
    const text = await response.text();
    if (!response.ok) {
      throw new Error("Grok HTTP " + response.status + ": " + text.slice(0, 400));
    }
    const parsed = JSON.parse(text);
    const usage = parsed.usage || {};
    const tokens = Number(usage.total_tokens || (Number(usage.input_tokens || 0) + Number(usage.output_tokens || 0)) || 0);
    return { raw: JSON.parse(extractText(parsed)), tokens, usage };
  } finally {
    clearTimeout(timer);
  }
}

module.exports = { designWithGrok };
