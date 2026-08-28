# Design System

`sh_designsystem.lua` — ~200 lines, shared realm, zero dependencies.

The styling layer for the entire gamemode. Colours, typography, UI sounds,
easing curves and the two most-repeated draw primitives all resolve through this
one module. No panel anywhere in the codebase defines its own colour value or
calls `surface.CreateFont`.

## What it does

**Colour tokens.** Faction palettes are five-stop scales (`primary`, `secondary`,
`dim`, `glow`, `text`) rather than single colours. A panel that needs a dimmed
variant asks for `dim`; it does not construct `Color(base.r, base.g, base.b, 60)`
inline. That distinction is what stops twelve slightly different "dimmed accent"
alphas accumulating across a codebase.

**Font registry.** One declarative table drives every `surface.CreateFont` call,
registered once on `Initialize`.

**Sound tokens.** Callers ask for an *intent* — `PlaySound("confirm")`,
`PlaySound("error")` — never a file path. Rethemeing the entire audio surface of
the UI is a single-table edit.

**Animation primitives.** `AnimProgress`, `Ease` and `Flicker`, shared by every
animated panel.

**Draw helpers.** `DrawPanel` and `DrawLabel` — the two shapes that appear often
enough to be worth centralising.

## Why it is architecturally interesting

**The engine font override is the load-bearing trick.** Alongside its own scale,
the registry re-registers Garry's Mod's *built-in* font names — `Default`,
`ChatFont`, `TargetID` — against the same family:

```lua
{ name = "Default",  size = 13, weight = 400 },
{ name = "ChatFont", size = 13, weight = 400 },
{ name = "TargetID", size = 13, weight = 500 },
```

Every stock panel, every third-party addon panel, every derived VGUI element
that was never written against this design system now renders in the gamemode's
typeface — without touching a line of that panel's code. It is a hook into a
global namespace used as a theming seam, and it is the difference between a
gamemode that looks custom and one that looks custom *except* for the six places
someone forgot.

**Faction colour is resolved centrally, from replicated state.** `GetFactionColor`
reads the networked `gl_faction` string that the character module sets on spawn,
and falls back to the default palette for an invalid player or an unrecognised
faction:

```lua
local faction = string.lower(ply:GetNWString("gl_faction", Greyline.UI.DefaultFaction))
return palette[faction] or fallback
```

Call sites only ever ask "what colour is this player." Adding a third faction is
one new entry in `Greyline.UI.Colors` — every HUD element, chat name and panel
accent picks it up with no further edits.

**One easing curve, deliberately.** `Ease` is cubic ease-out and it is the *only*
curve in the codebase. Every panel opens and closes with identical character.
Giving each panel its own curve is the kind of freedom that produces a UI where
nothing feels related to anything else.

**`Flicker` avoids the obvious mistake.** A fluorescent-light flicker built on
`math.random` is frame-rate dependent — it flickers faster on a 240 Hz monitor
than a 60 Hz one. This layers three sine waves at incommensurate frequencies
against `CurTime()`, so it is deterministic, frame-rate independent, and never
visibly loops. The `seed` argument offsets the phase so two elements on screen
flicker independently.

## Changes from the private version

- Faction palette keys renamed to `civilian` / `authority` (they were named after
  factions specific to the full gamemode's setting).
- `GetFactionColor` now actually reads replicated faction state. In the private
  build it had an unreachable second branch and always returned the default
  palette — a genuine dead-code bug, fixed here.
- The font list was flattened from 20 near-identical `surface.CreateFont` calls
  into a declarative table plus a loop.
- Font binaries are not shipped; the family is declared by name.
