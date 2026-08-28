--[[
    Greyline :: Design System (Shared)

    A single source of truth for every visual and audible decision in the UI.
    No panel in the gamemode defines its own colour, font, easing curve or
    click sound; they all resolve through this module.

    The module is loaded early and unconditionally by the module loader, before
    any cl_ file that draws anything, so Greyline.UI is always populated by the
    time a panel's Paint runs.

    ─────────────────────────────────────────────────────────────────────────
    NOTE FOR READERS OF THIS SHOWCASE

    Font faces are declared by family name only. This repository ships no font
    binaries; supply Inter (or substitute a family below) through your own
    resource.AddFile calls. Sound aliases point at stock engine UI sounds --
    swap Greyline.UI.Sounds for your own paths if you would rather not depend
    on those.
    ─────────────────────────────────────────────────────────────────────────
]]

Greyline = Greyline or {}
Greyline.UI = {}

-- ── Colour tokens ────────────────────────────────────────────────────────────
--
-- Faction palettes are five-stop scales rather than single colours, so a panel
-- can express hierarchy (primary / secondary / dim / glow / text) without any
-- caller doing ad-hoc alpha maths on a base colour.

Greyline.UI.Colors = {
    civilian = {
        primary   = Color(220, 160, 80),
        secondary = Color(180, 120, 50),
        dim       = Color(220, 160, 80, 60),
        glow      = Color(220, 160, 80, 20),
        text      = Color(230, 200, 140),
    },
    authority = {
        primary   = Color(80, 160, 220),
        secondary = Color(50, 120, 180),
        dim       = Color(80, 160, 220, 60),
        glow      = Color(80, 160, 220, 20),
        text      = Color(140, 190, 230),
    },

    white    = Color(240, 240, 240),
    grey     = Color(140, 140, 140),
    darkgrey = Color(60, 60, 60),
    black    = Color(0, 0, 0),
    bg       = Color(6, 6, 8, 220),
    bglight  = Color(12, 12, 16, 180),
    danger   = Color(220, 60, 60),
    success  = Color(80, 200, 120),
}

Greyline.UI.DefaultFaction = "civilian"

-- ── Font registry ────────────────────────────────────────────────────────────
--
-- Two things happen here. First, the gamemode's own scale is registered as a
-- named set (Tiny through Display) plus per-context faces for chat and
-- character creation. Second -- and this is the part that matters -- the
-- engine's own built-in font names are re-registered against the same family.
--
-- Overriding "Default", "ChatFont" and "TargetID" means any stock or
-- third-party panel that was never written against this design system still
-- renders in the gamemode's typeface, without touching that panel's code.

local FONT_FAMILY = "Inter"
local FONT_MONO   = "Courier New"

local fontScale = {
    { name = "Greyline.UI.Tiny",    size = 9,  weight = 400 },
    { name = "Greyline.UI.Small",   size = 11, weight = 300 },
    { name = "Greyline.UI.Body",    size = 13, weight = 400 },
    { name = "Greyline.UI.Label",   size = 12, weight = 500 },
    { name = "Greyline.UI.Title",   size = 24, weight = 300 },
    { name = "Greyline.UI.Display", size = 48, weight = 300 },
    { name = "Greyline.UI.Ammo",    size = 36, weight = 300 },

    -- Chat
    { name = "Greyline.Chat.Name",    size = 13, weight = 600 },
    { name = "Greyline.Chat.Message", size = 13, weight = 400 },
    { name = "Greyline.Chat.Mode",    size = 10, weight = 500 },

    -- Character creation
    { name = "Greyline.CC.Title",    size = 52, weight = 300 },
    { name = "Greyline.CC.Subtitle", size = 11, weight = 400 },
    { name = "Greyline.CC.Label",    size = 12, weight = 500 },
    { name = "Greyline.CC.Input",    size = 14, weight = 400 },
    { name = "Greyline.CC.Button",   size = 11, weight = 500 },

    -- Engine font overrides: every unstyled panel inherits the family.
    { name = "Default",  size = 13, weight = 400 },
    { name = "ChatFont", size = 13, weight = 400 },
    { name = "TargetID", size = 13, weight = 500 },
}

if CLIENT then
    hook.Add("Initialize", "Greyline.UI.Fonts", function()
        for _, entry in ipairs(fontScale) do
            surface.CreateFont(entry.name, {
                font      = FONT_FAMILY,
                size      = entry.size,
                weight    = entry.weight,
                antialias = true,
                extended  = true
            })
        end

        surface.CreateFont("Greyline.UI.Mono", {
            font      = FONT_MONO,
            size      = 12,
            weight    = 400,
            antialias = true
        })
    end)
end

-- ── Sound tokens ─────────────────────────────────────────────────────────────
--
-- Callers ask for an intent ("confirm", "error"), never a file path. Retheming
-- the entire audio surface of the UI is a single-table edit.

Greyline.UI.Sounds = {
    open    = "ui/buttonclick.wav",
    close   = "ui/buttonclickrelease.wav",
    hover   = "ui/mouseclick.wav",
    confirm = "ui/completequest.wav",
    error   = "ui/cancel.wav",
    notify  = "ui/hint.wav",
    tick    = "ui/buttonrollover.wav",
}

function Greyline.UI.PlaySound(name)
    if not CLIENT then return end

    local path = Greyline.UI.Sounds[name]
    if not path then return end

    surface.PlaySound(path)
end

-- ── Faction resolution ───────────────────────────────────────────────────────
--
-- Faction is replicated on the player as a networked string by the character
-- module. Resolving it here rather than at each call site means a panel only
-- ever asks "what colour is this player", and gains a correct answer the
-- moment a new faction is added to the palette table above.

function Greyline.UI.GetFactionColor(ply)
    local palette = Greyline.UI.Colors
    local fallback = palette[Greyline.UI.DefaultFaction]

    if not IsValid(ply) then return fallback end

    local faction = string.lower(ply:GetNWString("gl_faction", Greyline.UI.DefaultFaction))

    return palette[faction] or fallback
end

-- ── Animation primitives ─────────────────────────────────────────────────────

-- Normalised 0..1 progress through a duration that began at startTime.
function Greyline.UI.AnimProgress(startTime, duration)
    return math.Clamp((CurTime() - startTime) / duration, 0, 1)
end

-- Cubic ease-out. The single easing curve the whole UI uses, so every panel
-- opens and closes with the same character.
function Greyline.UI.Ease(t)
    return 1 - math.pow(1 - t, 3)
end

-- Deterministic pseudo-random brightness multiplier for fluorescent flicker.
-- Layering three sine waves at incommensurate frequencies gives a signal that
-- never visibly repeats, without the frame-rate dependence of math.random.
-- "seed" offsets the phase so two elements on screen flicker independently.
function Greyline.UI.Flicker(seed)
    local t = CurTime() * 8 + seed
    local noise = math.sin(t) * math.sin(t * 2.3) * math.sin(t * 0.7)

    return 1 - (math.abs(noise) * 0.08)
end

-- ── Draw helpers ─────────────────────────────────────────────────────────────

-- The gamemode's standard surface: dark fill, hairline border, accent top rule.
function Greyline.UI.DrawPanel(x, y, w, h, accentColor)
    if not CLIENT then return end

    local accent = accentColor or Greyline.UI.Colors[Greyline.UI.DefaultFaction].primary

    draw.RoundedBox(4, x, y, w, h, Greyline.UI.Colors.bg)

    surface.SetDrawColor(accentColor or Greyline.UI.Colors.darkgrey)
    surface.DrawOutlinedRect(x, y, w, h, 1)

    surface.SetDrawColor(accent)
    surface.DrawRect(x, y, w, 1)
end

function Greyline.UI.DrawLabel(text, x, y, font, color)
    if not CLIENT then return end

    draw.SimpleText(
        text,
        font or "Greyline.UI.Body",
        x, y,
        color or Greyline.UI.Colors.white,
        TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP
    )
end
