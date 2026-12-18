# Nemesis

Nemesis watches a fight and designs the next encounter around it. A rough fight comes back easier. A clean fight comes back harder, with one clear counter to the habit the player relied on. The same loop is meant to work beside other games, not only one title.

The designer does not take over the game. A small local service reads a compact summary of the last fight and returns one enemy definition: how tough it should be, which single habit it answers, and how the player can deal with that answer. The game keeps its own combat, spawning, and rewards. Nemesis only stamps the next encounter.

## What one encounter changes

- **Toughness.** Heavy damage or low health produces a weaker encounter. A clean fight produces a tougher one.
- **One counter.** If the player leaned on one kind of attack, the next encounter answers that habit and leaves another attack intact. A player is never left with no way to win.
- **A readable tell.** The counter is something the player can see and play around, not a silent stat change.

The opening encounter of a demo should stay easy, with no counter, so the first fight can show the creature itself.

## What stays on your machine

API keys and generated creatures are local. They are not part of this repository.

- Copy `service/.env.example` to `service/.env` and fill in the keys there.
- Generated models, blends, and sprite sheets belong in `assets/creatures/`. That directory is ignored.

A game can load a finished sprite sheet from that local folder while a session is already running. The sheet does not have to be imported by the editor first.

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

Without a model key, design still works and falls back to a local encounter. Asset generation needs the model key and Blender, and writes only into `assets/creatures/`.

Check the design rules:

```bash
cd service
npm test
```
