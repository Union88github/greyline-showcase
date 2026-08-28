# Character Creation & Onboarding

Five files, ~1,000 lines across both realms. A complete vertical slice: menu →
creation → world, with server-authoritative state, SQLite persistence, and a
hand-built UI layer.

```
sh_character.lua    Model whitelist, name rules, appearance bounds  (shared)
sv_character.lua    Lifecycle state machine, persistence, validator  (server)
sv_mainmenu.lua     The branch point                                (server)
cl_character.lua    Creation screen: 3 custom VGUI elements, 3D preview
cl_mainmenu.lua     Title screen
```

## The problem this solves

A player in Garry's Mod spawns into the world immediately and unconditionally.
There is no engine-level "connected but not yet playing" state. Every roleplay
gamemode has to invent one.

The usual invention is a pile of booleans — `isInMenu`, `hasCharacter`,
`isCreating` — set from a dozen call sites. They drift. A player dies during
character creation, `PlayerSpawn` fires, the engine un-freezes them, and now
they are walking around the map as an unconfigured T-pose. Or a save fails, the
flags say "playing", and they are stranded frozen inside a wall.

## The design

**One variable, one setter, physical consequences applied as a side effect of
the transition.**

```lua
Greyline.PlayerState.Menu     = "menu"
Greyline.PlayerState.Creation = "creation"
Greyline.PlayerState.Playing  = "playing"
```

`PlayerState.Set` is the only function that writes state, and it is also the
only function that touches `Freeze`, `SetNoDraw` and `SetMoveType`. Held players
get all three — freeze alone still leaves a visible, collidable body standing in
the spawn room.

Unknown states collapse to `Menu` rather than raising an error. That direction is
deliberate: a wrongly-held player is a recoverable bug, a player loose in the
world in an undefined state is not.

**`PlayerSpawn` re-asserts the state machine over the engine.**

```lua
hook.Add("PlayerSpawn", "Greyline.CharacterApplyOnSpawn", function(ply)
    local state = Greyline.PlayerState.Get(ply)
    if state ~= Greyline.PlayerState.Playing then
        Greyline.PlayerState.Set(ply, state)   -- re-apply the hold
        return
    end
    if ply.GLCharacter then
        Greyline.Character.Apply(ply, ply.GLCharacter)
    end
end)
```

This hook is what makes the state machine authoritative rather than advisory.
`PlayerSpawn` fires on every respawn including mid-session deaths; without the
re-assert, the engine silently undoes the hold. It is four lines and it closes
the single most common failure class in this kind of system.

## Persistence

**A runtime schema migration, not a version stamp.** `CREATE TABLE IF NOT EXISTS`
does nothing to a table that already exists — so a column added in a later build
never appears on a server that has been running since before it was written. Rather
than maintaining a schema version and a migration ladder:

```lua
local function characterColumnExists(columnName)
    local columns = sql.Query("PRAGMA table_info(gl_characters)")
    if not istable(columns) then return false end
    for _, column in ipairs(columns) do
        if column.name == columnName then return true end
    end
    return false
end

if not characterColumnExists("faction") then
    runCharacterQuery("schema_add_faction", "system", "ALTER TABLE ...")
end
```

It inspects the live table and adds what is missing. Idempotent, safe on every
boot, and an operator can drop in a new build with no migration step.

**Every query carries context into its error log.** `sql.Query` returns `false`
on failure and `nil` on "succeeded, no rows" — two very different things that are
easy to conflate. One wrapper returns an explicit `(result, ok)` pair, forcing
every call site to distinguish them, and attaches subsystem, SteamID and logical
operation to the failure:

```
[Greyline][Character][SQL][STEAM_0:1:12345][load_character] no such column: faction
```

**Data is re-validated on the way *out* of the database.** A model can be removed
from the whitelist between sessions; a row written by an older build may not
satisfy today's rules. Trusting stored data because it was validated once is how
a player ends up as an error model.

**Save before apply.** If the write fails the player stays in creation with an
actionable message, rather than walking around as a character that will not
survive a reconnect.

## Validation: shared predicate, dual enforcement

`sh_character.lua` is loaded in the *shared* realm on purpose. `IsValidName`,
`IsValidModel` and `IsValidAppearance` have exactly one implementation, called
from both sides:

- **Client** — to grey out the submit button and strip illegal characters as
  they are typed
- **Server** — to make the authoritative decision, trusting nothing

There is no way for the two to drift, because there is only one copy. The client
half is pure UX; deleting it would change nothing about what the server accepts.
Slider bounds come from the same shared `Appearance` table that the server
bounds-checks against, so the UI cannot offer a value the server would reject.

Rate limiting runs before any of it — the cheapest request to serve is the one
rejected before it reaches the database.

## The UI layer

Three custom VGUI elements built on bare `Panel`, not on `DFrame`/`DForm`. Those
bring Garry's Mod default chrome with them, and fighting that chrome costs more
than drawing the four rectangles the design actually needs.

**Slider tracks two values.** `Value` is the logical integer state the callback
and network layer see; `Display` is a smoothed float only the renderer reads. The
handle glides while the value snaps, and the callback fires only on real changes
— no bodygroup update every frame during a drag.

**Model swaps are queued, not immediate.** `ClientsideModel` is rebuilt at the
midpoint of a 0.15s fade-out / 0.15s fade-in, so the entity is only ever
reconstructed while it is invisible.

**The preview is lit by hand.**

```lua
render.SuppressEngineLighting(true)
render.ResetModelLighting(0.02, 0.02, 0.025)
render.SetModelLighting(BOX_FRONT, 1.0, 0.92, 0.72)  -- warm key
render.SetModelLighting(BOX_RIGHT, 0.36, 0.45, 0.78) -- cool rim
```

Without this the preview inherits whatever the player happens to be standing in
— a character created in a dark room would be an unreadable silhouette. Fixing
the lighting makes the screen identical for every player, everywhere on the map.

**Animation is derived from one clock, never chained.** Background, left column
and right column all read `CurTime() - StartTime` with different offsets:

```
background   0.00s → 0.60s
left column  0.30s → 0.80s
right column 0.50s → 1.00s
```

Nothing can desync, and a panel opened during a frame spike catches up to the
correct position instead of playing back late.

**Submit is a sequenced exit with a send guard.** The right column retracts, then
the left fades, and only when both finish does the net message go out. `Think`
runs every frame and the exit state persists until the server replies — without
the `Sent` guard the panel would transmit a creation request per frame.

**Rejection rewinds the animation.** By the time a failure arrives the panel has
already played its exit, so the handler resets `Submitting`, `Sent` and both exit
progressions. The player lands on a fully interactive screen with their input
intact and a specific reason, not a frozen panel or a fresh empty form.

## Changes from the private version

- Model whitelist replaced with placeholder paths; the private build whitelists
  the base game's citizen models.
- Sound calls routed through the design system's aliases (`PlaySound("confirm")`)
  instead of hardcoded engine sound paths.
- Appearance bounds extracted into the shared `Greyline.Character.Appearance`
  table, so the sliders and the server validator read the same numbers. The
  private build had these as magic numbers in two places.
- Four duplicated copies of the load-failure path collapsed into one `failToMenu`
  helper.
- Destructive admin command (`gl_char_reset`) removed; the read-only diagnostic
  (`gl_char_inspect`) kept.
- Two unused local functions removed.
