# Greyline: systems showcase

Greyline is a Half-Life 2 roleplay gamemode for Garry's Mod. I wrote it from
scratch in Lua instead of building on DarkRP, Helix or NutScript, which meant
writing my own module loader, player lifecycle, persistence layer, design
system, inventory, proximity chat and HUD. It runs to about 6,600 lines of
shared, server and client Lua.

This repo is not that gamemode. It's three systems pulled out of it, stripped of
anything I don't have the rights to hand out, and written up so you can read
them. The full gamemode stays private.

I've left out the bootstrap, the gamemode manifest, the server tuning config,
the weapon integration layer and most of the gameplay systems. That's on
purpose. This is meant to be read, not run.

---

## What's in here

| Folder | System | Lines | Why it's here |
|---|---|---|---|
| [`00-shared-core/`](00-shared-core/) | Logging and rate limiting | ~86 | The support layer the two server systems sit on |
| [`01-design-system/`](01-design-system/) | UI token layer | ~200 | Colour, type, sound and motion handled as one system |
| [`02-character-creation/`](02-character-creation/) | Onboarding and persistence | ~1,000 | Server-authoritative lifecycle, SQLite persistence, hand-built UI |
| [`03-inventory-system/`](03-inventory-system/) | Slot and weight inventory | ~1,100 | Authoritative mutation, row-per-slot persistence, an allocator with real constraints |

Each folder has its own README covering what the system does, why it's built
that way, and what I changed between the private build and this excerpt.

---

## Architecture

Greyline is a flat set of modules loaded by a staged loader. Three realms:
`sh_` shared, `sv_` server, `cl_` client. A module's prefix is the only thing
deciding where it runs and whether it gets sent to clients.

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

Garry's Mod hands you `file.Find` and nothing else. No dependency graph, no
`require`. So the loader runs five stages: an explicit list of core shared
modules, then whatever shared files are left, then server, then client, then
anything with an unrecognised prefix as a fallback.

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

That list is the whole trick. `sh_designsystem` has to exist before any `cl_`
file draws a pixel. `sh_items` has to exist before `sh_inventory` can work out a
weight. Sorting alphabetically satisfies some of those constraints by luck, then
breaks silently the first time someone renames a file. Writing the order down as
data means you can review it.

### One predicate, two callers

Validation lives in the shared realm and both sides call the same function.

```
sh_character.lua : IsValidName()
      │
      ├── client → grey out the submit button, filter keystrokes  (UX)
      └── server → accept or reject the request                   (truth)
```

The client half is pure UX. Delete it and the server still accepts and rejects
exactly the same things. But there's only one implementation, so the client's
idea of a valid name can't drift from the server's. That drift is what you get
for free when you write the check twice, and it's miserable to track down.

### Intent in, state out

No client message here carries game state. Clients send intent ("use slot 3",
"create this character") and the server mutates its own copy, then broadcasts
the result back. Every client-side table is a render cache.

Every receiver a client can trigger goes through the rate limiter in
`00-shared-core/` before it touches state or the database, and logs through the
same structured logger. A live server produces something you can actually grep:

```
[Greyline][Inventory][STEAM_0:1:12345][Jane Doe][inv_give] slot=3 item=bandage target=STEAM_0:0:6789
[Greyline][Security][STEAM_0:1:99999][Someone][rate_limited_character_create]
```

### Persistence

Both persistent systems use Garry's Mod's built-in `sql.*` API. That's
file-local SQLite, so there's no external database and no connection string
anywhere in this repo.

Both wrap every query in a helper that tells `false` (the query failed) apart
from `nil` (the query worked and matched nothing). Conflating those two is how
you get silent data loss, and the API makes it easy to do by accident. Failures
carry the subsystem, the SteamID and the operation that failed.

The character table migrates itself at boot: it reads `PRAGMA table_info` and
adds whatever columns are missing. A new build can go onto a running server with
no migration step.

---

## What I left out

- The bootstrap: `init.lua`, `cl_init.lua`, `shared.lua`, `greyline.txt`. The
  loader is quoted above, but the runnable skeleton isn't here.
- Server tuning config. Movement speeds, stamina curves, fall-damage constants,
  rate-limit windows.
- The weapon integration layer and its Workshop dependencies. Someone else's
  addon, not mine to hand out.
- The vendored leg-rendering library, which belongs to its authors.
- Anything pointing at Half-Life 2 assets. Model and sound paths in the
  surviving files are placeholders; the mechanisms around them are untouched.
- Font binaries. The UI is built around Inter (SIL OFL 1.1), so bring your own.

Nothing here will start a server. That's the point.

---

## Where to start

Five minutes: read [`01-design-system/`](01-design-system/). One file, and it
shows how the rest of the UI holds together.

Twenty: read [`02-character-creation/`](02-character-creation/) end to end. It's
the most complete slice of the codebase, with shared validation, a
server-authoritative state machine, SQLite persistence with a live migration,
and a UI that never touches `DFrame`.

---

## Contact

union88github

Licensed under the [MIT License](LICENSE).
