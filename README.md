# Greyline — Systems Showcase

Greyline is a Half-Life 2 roleplay gamemode for Garry's Mod, built from scratch
in Lua rather than on top of an existing framework — no DarkRP, no Helix, no
NutScript. It implements its own module loader, player lifecycle, persistence
layer, design system, inventory, proximity chat and HUD, across roughly 6,600
lines of shared/server/client Lua. This repository is a curated excerpt of that
work.

**The full gamemode is private.** What is here is three systems lifted out of it,
cleaned of third-party and licensed content, and documented for reading rather
than for running. The bootstrap, the gamemode manifest, the server tuning
config, the weapon integration layer and several gameplay systems are
deliberately not included — this is a portfolio excerpt, not a distribution.

---

## What is in here

| Folder | System | Lines | Why it is here |
|---|---|---|---|
| [`00-shared-core/`](00-shared-core/) | Logging & rate limiting | ~86 | The support layer the two server systems sit on |
| [`01-design-system/`](01-design-system/) | UI token layer | ~200 | Colours, typography, sound and motion as one system |
| [`02-character-creation/`](02-character-creation/) | Onboarding & persistence | ~1,000 | A server-authoritative lifecycle with SQLite persistence and a hand-built UI |
| [`03-inventory-system/`](03-inventory-system/) | Slot & weight inventory | ~1,100 | Authoritative mutation, row-per-slot persistence, an allocator with real constraints |

Each folder has its own README covering what the system does, the design
decisions behind it, and what changed between the private build and this excerpt.

---

## Architecture overview

Greyline is organised as a flat set of modules loaded by a deterministic staged
loader. There are three realms — `sh_` shared, `sv_` server, `cl_` client — and a
module's prefix is the only thing that decides where it runs and whether it is
sent to clients.

```
                        ┌──────────────────┐
                        │   Module loader  │   deterministic, 5-stage
                        └────────┬─────────┘
                                 │
        ┌────────────────────────┼────────────────────────┐
        │                        │                        │
   ┌────▼─────┐          ┌───────▼──────┐        ┌────────▼───────┐
   │  SHARED  │          │    SERVER    │        │     CLIENT     │
   │  sh_*    │          │    sv_*      │        │     cl_*       │
   ├──────────┤          ├──────────────┤        ├────────────────┤
   │ config   │          │ core         │        │ character      │
   │ design   │◄─────────┤ character    │───────►│ main menu      │
   │ character│  shared  │ main menu    │  net   │ inventory      │
   │ items    │predicates│ inventory    │ intent │ chat / HUD     │
   │ inventory│          │ chat, ...    │◄───────┤ ...            │
   └──────────┘          └──────┬───────┘  sync  └────────────────┘
                                │
                         ┌──────▼──────┐
                         │   SQLite    │  gl_characters, gl_inventory
                         └─────────────┘
```

### The load order is explicit, not alphabetical

Garry's Mod gives you `file.Find` and nothing else. The loader in the private
build runs five stages: an explicitly ordered list of core shared modules first,
then remaining shared, then server, then client, then anything unrecognised as a
deterministic fallback.

```lua
local coreShared = {
    "sh_config.lua",
    "sh_designsystem.lua",
    "sh_character.lua",
    "sh_items.lua",
    "sh_inventory.lua",
    ...
}
```

That explicit list is the point. `sh_designsystem` must exist before any `cl_`
file draws anything; `sh_items` must exist before `sh_inventory` can compute a
weight. Alphabetical ordering happens to satisfy some of those constraints and
silently breaks the moment a file is renamed. Encoding the dependency order as
data makes it reviewable.

### Three realms, one predicate

The pattern that recurs across every system here: **validation logic lives in
the shared realm and is called from both sides.**

```
sh_character.lua : IsValidName()
      │
      ├── client → grey out the submit button, filter keystrokes  (UX)
      └── server → accept or reject the request                   (truth)
```

The client half is pure user experience. Deleting it would change nothing about
what the server accepts. But because there is exactly one implementation, the
client's idea of a valid name cannot drift from the server's — which is the
failure mode you get from writing the check twice.

### Intent in, state out

No client message in this codebase carries game state. Clients send *intent* —
"use slot 3", "create this character" — and the server responds by mutating its
own authoritative copy and broadcasting the result. Client-side tables are
render caches.

Every client-triggered receiver passes through the rate limiter in
`00-shared-core/` before it touches state or the database, and logs through the
same structured logger, so a live server produces a greppable audit trail:

```
[Greyline][Inventory][STEAM_0:1:12345][Jane Doe][inv_give] slot=3 item=bandage target=STEAM_0:0:6789
[Greyline][Security][STEAM_0:1:99999][Someone][rate_limited_character_create]
```

### Persistence

Both persistent systems use Garry's Mod's built-in `sql.*` API (file-local
SQLite — there is no external database and no connection string). Both wrap
every query in a helper that distinguishes `false` (error) from `nil` (no rows)
and attaches subsystem, SteamID and logical operation to any failure. The
character table performs a runtime schema migration via `PRAGMA table_info`, so
a new build can be dropped onto a running server with no migration step.

---

## What is deliberately not here

- **The bootstrap** — `init.lua`, `cl_init.lua`, `shared.lua`, `greyline.txt`.
  The loader is quoted above; the runnable skeleton is not included.
- **Server tuning config** — movement speeds, stamina curves, fall-damage
  constants, rate-limit windows.
- **Weapon integration** — the ARC9 resolver layer and its Workshop
  dependencies. Third-party addon coupling, not my code to redistribute.
- **Third-party libraries** — the vendored leg-rendering system belongs to its
  authors.
- **Everything referencing Half-Life 2 assets** — model paths, sound paths, and
  the voice-line system. Model and sound paths in the surviving files have been
  replaced with placeholders; the mechanisms around them are unchanged.
- **Font binaries** — the UI is designed around Inter (SIL OFL 1.1); supply it
  yourself if you want to run any of this.

Nothing in this repository will start a server, and that is intentional.

---

## Reading order

If you have five minutes, read [`01-design-system/`](01-design-system/) — it is
one self-contained file and it shows how the whole UI is held together.

If you have twenty, read [`02-character-creation/`](02-character-creation/)
front to back. It is the most complete vertical slice: shared validation,
server-authoritative state machine, SQLite persistence with a live migration,
and a hand-built UI that never derives from `DFrame`.

---

## Contact

union88github

Licensed under the [MIT License](LICENSE).
