--[[
    Greyline :: Character (Shared)

    The model whitelist and the name validation rules. Deliberately shared
    rather than server-only: the client uses these to give immediate feedback
    while typing, and the server uses the exact same functions to make the
    authoritative decision.

    Sharing the predicate -- not duplicating it -- is the point. There is no
    way for the client's idea of a valid name to drift from the server's,
    because there is only one implementation.

    ─────────────────────────────────────────────────────────────────────────
    NOTE FOR READERS OF THIS SHOWCASE

    The model paths below are placeholders. The private build whitelists the
    base game's citizen models; those paths are omitted here. Substitute your
    own model paths -- the whitelist mechanism is unchanged.
    ─────────────────────────────────────────────────────────────────────────
]]

Greyline = Greyline or {}
Greyline.Character = Greyline.Character or {}

Greyline.Character.Models = {
    { model = "models/showcase/placeholder_male_01.mdl",   label = "Male 01" },
    { model = "models/showcase/placeholder_male_02.mdl",   label = "Male 02" },
    { model = "models/showcase/placeholder_male_03.mdl",   label = "Male 03" },
    { model = "models/showcase/placeholder_male_04.mdl",   label = "Male 04" },
    { model = "models/showcase/placeholder_female_01.mdl", label = "Female 01" },
    { model = "models/showcase/placeholder_female_02.mdl", label = "Female 02" },
    { model = "models/showcase/placeholder_female_03.mdl", label = "Female 03" },
}

-- Bodygroup ranges the creation UI exposes. The server re-checks incoming
-- values against these bounds; the client uses them to configure its sliders,
-- so the two can never disagree about what the maximum is.
Greyline.Character.Appearance = {
    hair = { min = 0, max = 4, bodygroup = 1 },
    eyes = { min = 0, max = 3, bodygroup = 2 },
}

function Greyline.Character.IsValidModel(model)
    for _, entry in ipairs(Greyline.Character.Models) do
        if entry.model == model then return true end
    end

    return false
end

function Greyline.Character.GetModelLabel(model)
    for _, entry in ipairs(Greyline.Character.Models) do
        if entry.model == model then return entry.label end
    end

    return "Unknown"
end

-- Collapse runs of whitespace and trim. Applied on both sides so that the
-- string the server validates is byte-identical to the one the client showed
-- the player.
function Greyline.Character.SanitizeName(name)
    name = tostring(name or "")
    name = string.Trim(name)
    name = string.gsub(name, "%s+", " ")

    return name
end

-- Letters, spaces and hyphens only, 3-32 characters. Note that this validates
-- the *sanitized* form, so "  Jane   Doe  " and "Jane Doe" are the same input.
function Greyline.Character.IsValidName(name)
    name = Greyline.Character.SanitizeName(name)

    if #name < 3 or #name > 32 then return false end
    if string.find(name, "[^%a%s%-]") then return false end

    return true
end

-- Bounds check for an appearance value, by key. Used by the creation UI to
-- clamp its sliders and by the server to reject out-of-range submissions.
function Greyline.Character.IsValidAppearance(key, value)
    local spec = Greyline.Character.Appearance[key]
    if not spec then return false end

    value = tonumber(value)
    if not value then return false end

    return value >= spec.min and value <= spec.max
end
