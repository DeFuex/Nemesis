# Nemesis

Nemesis watches a fight and designs the next encounter around it. A rough fight comes back easier. A clean fight comes back harder, with one clear counter to the habit the player relied on. The same loop is meant to work beside other games, not only one title.

The first game beside this loop is [Destination Empire](https://store.steampowered.com/app/4756640/Destination_Empire/). The designer does not take over that game. A small local service reads a compact summary of the last fight and returns one enemy definition: how tough it should be, which single habit it answers, and how the player can deal with that answer. The game keeps its own combat, spawning, and rewards. Nemesis only stamps the next encounter.

## What a judge can check

A judge should be able to see one real designer call, then see that call change the next fight. The summary sent out is small: how the player fought, and whether that fight went well or badly. The encounter that comes back is easier after a rough fight and harder after a clean one, with a single counter the player can read and play around. The game still runs if the service is down. Keys, generated creatures, and the game's own sprite generator stay out of this repository.

## What one encounter changes

- **Toughness.** Heavy damage or low health produces a weaker encounter. A clean fight produces a tougher one.
- **One counter.** If the player leaned on one kind of attack, the next encounter answers that habit and leaves another attack intact. A player is never left with no way to win.
- **A readable tell.** The counter is something the player can see and play around, not a silent stat change.

The opening encounter of a demo should stay easy, with no counter, so the first fight can show the creature itself.

## What stays on your machine

API keys and generated creatures are local. They are not part of this repository. This README names the variables only. Put the values in `service/.env`, which is gitignored. Copy `service/.env.example` to that path and fill it in there.

| Variable | What it is |
| --- | --- |
| `XAI_API_KEY` | A Grok API key for the designer. This is the key from the xAI console, not a Grok Build key. Without it, the service still returns a local encounter. |
| `MESHY_API_KEY` | A Meshy key for creating the 3D creature. The service calls Meshy with this variable. A Meshy MCP connection in an editor uses a Meshy key of the same kind, and that key stays in the editor or in `.env`, not in the repo. |
| `BLENDER_PATH` | Path to a local Blender install. Refinement is headless Blender, not a hosted API. Blender MCP is optional: it lets an editor session drive Blender directly. The service does not need that port open. |
| `XAI_MODEL` | Which Grok model the designer calls. |
| `NEMESIS_TOKEN_BUDGET` | Cap on designer tokens for one service process. |
| `PORT` | Local port. The default is `8787`. |

Generated models, blends, and sprite sheets belong in `assets/creatures/`. That directory is ignored. A game can load a finished sprite sheet from that folder while a session is already running. The sheet does not have to be imported by the editor first.

Destination Empire also has its own `sprite_generator.gd`. That script stays in the game project. It bakes the game's directional sheets, including the top gameplay view and the front view used in first person. It is part of the demo, and it is not published in this repository.

## Layout

| Path | Role |
| --- | --- |
| `service/` | Local HTTP service. Designs the next encounter and can build a creature asset. |
| `runtime/` | Game-side bridge. The first bridge is for Destination Empire. |
| `assets/creatures/` | Local output only. Not published. |

Another game adds its own bridge under `runtime/games/` and sends the same kind of fight summary. It does not need to share rules, scenes, or art with the first game.

## Run the service

Node 22 or newer:

```bash
cd service
cp .env.example .env
./start.sh
```

`start.sh` selects Node 22 with nvm, reads `service/.env` when those variables are not already set, and starts the service on `127.0.0.1:8787`.

Without `XAI_API_KEY`, design falls back to a local encounter. Creature generation needs `MESHY_API_KEY` and Blender, and writes only into `assets/creatures/`.

Check the design rules:

```bash
cd service
npm test
```
