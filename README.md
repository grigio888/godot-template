# godot-template

A Godot 4.7 (Forward Plus) starting point: seeded dungeon generation, debug scenes, agent definitions and design-doc skeletons.

## Local skills

`.agents/skills/` holds upstream skills, tracked in `skills-lock.json`, and five local skills that are **not** in the lock file:

- `code-review`
- `design-review`
- `gate-check`
- `godot-video-capture`
- `scope-check`

## Running

- `make debug-scene` lists the scenes; `make debug-scene scene=<name>` runs one.
- On a fresh checkout, import first: `godot --headless --path . --import`.
