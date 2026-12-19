# Guidance for working on Nemesis

Nemesis is an encounter designer that sits beside a game. It watches one fight and returns one enemy definition for the next fight. The game keeps spawning, combat, and rewards. Nemesis does not add a second scheduler.

The first host is Destination Empire. Another game uses the same bridge and sends the same kind of fight summary. Recognize enemies from the live scene: group `enemies` or `nemesis_enemy`, metadata `nemesis_enemy`, or a keyword such as `enemy` in the node name or scene path. Do not treat a `.glb` or scene file as an enemy from its extension alone.

## Ownership

The existing director decides when, where, and how many enemies spawn, and whether the player needs a recovery. Nemesis decides which variant is interesting, which one behaviour it uses, how the player can answer it, and whether the last fight went well or badly.

Stamp a variant onto an enemy the director already spawned. Do not replace the director, the recipes, or the pool.

## What one design may change

A design is one closed definition:

- Toughness moves in a small range. A rough fight comes back easier. A clean fight comes back harder.
- At most one counter. A sword-heavy fight softens sword damage and leaves magic bullets intact. A ranged-heavy fight reflects bullets for a short, visible window and leaves the sword intact. A mixed fight changes health only.
- The counter has a tell, a cooldown, and a recovery. The player always has another way to win.
- Allowed ability ids are `cap_reflect` and `offset_volley`. Archetype is the recognized enemy kind, not a fixed creature name. Reject any other ability id, any second counter, and any definition the game cannot execute.

Dash direction may be recorded. It does not choose the counter.

## Calls and budget

The service is the only holder of `XAI_API_KEY`. Live Grok runs only when that key is set. Otherwise fill the same schema with a local encounter so the game still plays.

- One design call per completed group, and only when adaptation is allowed.
- No per-frame or per-input calls.
- Session budget is `NEMESIS_TOKEN_BUDGET`, default 40000, read from API usage. At zero, return the last valid design or the local encounter.
- Cache a repeated fight profile instead of spending again.
- Invalid JSON, a timeout, or a failed health check must not stop the fight. Keep the local encounter.
- `PEAK`, `RELAX`, or intensity at 61 or above: do not apply a new counter. Keep the pending design for a later group.

## Assets

Behaviour does not wait on art. Meshy and Blender may build a creature and a sprite sheet in the background. A missing key, a failed job, or a missing file leaves the current enemy playing. Status is shown to the player. Finished sheets stay in `assets/creatures/` and are not committed. Do not put key values in the repo, the README, or logs. Name the variables only in `service/.env.example`.

## Where code lives

```
service/     local HTTP service: designs and optional creature jobs
runtime/     game-side loader, enemy scan, and bridge
```

The host game loads `runtime/loader.gd` from this folder at play time. Do not move Nemesis into the game repo, and do not require a symlink. The host game's own sprite baker stays in that game.

## Checks

- Service down: ordinary enemies, no crash.
- Local mode: a ranged-heavy fight yields `cap_reflect`; a sword-heavy fight yields a softer sword; a bad fight yields less health.
- Invalid JSON never replaces the local encounter.
- A pooled enemy returns without the variant, the sword multiplier, or a generated sheet.
