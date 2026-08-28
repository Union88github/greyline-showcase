--[[
    Greyline :: Item Registry (Shared)

    A flat, data-only item definition table. Adding an item is adding a table
    entry; no new code, no registration call, no subclass.

    Shared realm because both sides need it for different reasons: the server
    validates against it and computes weight, the client renders names,
    descriptions and category filters from it. One definition, no drift.

    ─────────────────────────────────────────────────────────────────────────
    NOTE FOR READERS OF THIS SHOWCASE

    World models are placeholder paths. The private build points these at the
    base game's prop and weapon models; those paths are omitted here. The drop
    handler falls back to PLACEHOLDER_MODEL for any item whose model is missing.
    ─────────────────────────────────────────────────────────────────────────
]]

Greyline = Greyline or {}
Greyline.Items = {}

local PLACEHOLDER_MODEL = "models/showcase/placeholder_item.mdl"

Greyline.Items["bandage"] = {
    id          = "bandage",
    name        = "Bandage",
    description = "A simple cloth bandage. Restores a small amount of health.",
    model       = PLACEHOLDER_MODEL,
    weight      = 0.2,
    stackable   = true,
    maxStack    = 5,
    usable      = true,
    category    = "medical",
    faction     = nil
}

Greyline.Items["antibiotics"] = {
    id          = "antibiotics",
    name        = "Antibiotics",
    description = "A small course of antibiotics. Significantly aids recovery.",
    model       = PLACEHOLDER_MODEL,
    weight      = 0.1,
    stackable   = true,
    maxStack    = 3,
    usable      = true,
    category    = "medical",
    faction     = nil
}

Greyline.Items["ration"] = {
    id          = "ration",
    name        = "Ration Pack",
    description = "A sealed field ration. Restores hunger slightly.",
    model       = PLACEHOLDER_MODEL,
    weight      = 0.5,
    stackable   = true,
    maxStack    = 3,
    usable      = true,
    category    = "food",
    faction     = nil
}

Greyline.Items["water"] = {
    id          = "water",
    name        = "Water Bottle",
    description = "A half-litre of purified water. Quenches thirst.",
    model       = PLACEHOLDER_MODEL,
    weight      = 0.3,
    stackable   = true,
    maxStack    = 5,
    usable      = true,
    category    = "food",
    faction     = nil
}

Greyline.Items["flashlight"] = {
    id          = "flashlight",
    name        = "Flashlight",
    description = "A handheld flashlight. Reveals what lurks in the dark.",
    model       = PLACEHOLDER_MODEL,
    weight      = 0.4,
    stackable   = false,
    maxStack    = 1,
    usable      = false,
    category    = "misc",
    faction     = nil
}

Greyline.Items["lockpick"] = {
    id          = "lockpick",
    name        = "Lockpick",
    description = "A crude but effective tool for bypassing simple locks.",
    model       = PLACEHOLDER_MODEL,
    weight      = 0.1,
    stackable   = true,
    maxStack    = 3,
    usable      = false,
    category    = "misc",
    faction     = nil
}

Greyline.Items["prybar"] = {
    id          = "prybar",
    name        = "Prybar",
    description = "A heavy steel prybar. Useful for forcing doors open.",
    model       = PLACEHOLDER_MODEL,
    weight      = 1.2,
    stackable   = false,
    maxStack    = 1,
    usable      = false,
    category    = "weapons",
    faction     = nil
}

-- Example of a faction-gated item. `faction = nil` means "anyone"; a string
-- restricts the item to players whose replicated faction matches.
Greyline.Items["requisition_slip"] = {
    id          = "requisition_slip",
    name        = "Requisition Slip",
    description = "An official supply authorisation. Restricted issue.",
    model       = PLACEHOLDER_MODEL,
    weight      = 0.05,
    stackable   = true,
    maxStack    = 10,
    usable      = false,
    category    = "misc",
    faction     = "authority"
}

Greyline.Items.PlaceholderModel = PLACEHOLDER_MODEL

-- ── Faction access ───────────────────────────────────────────────────────────

-- Two sources, checked in order: an explicit override set by an admin or an
-- event, then the persisted character record. Falling through rather than
-- reading only one means a temporary faction change takes effect immediately
-- without a database write.
local function playerFaction(ply)
    if not IsValid(ply) then return nil end

    if ply.GLFaction and ply.GLFaction ~= "" then
        return string.lower(ply.GLFaction)
    end

    if ply.GLCharacter and ply.GLCharacter.faction then
        return string.lower(tostring(ply.GLCharacter.faction))
    end

    return nil
end

--[[
    The single access predicate.

    Called by Inventory.Add on the server before an item can enter a player's
    inventory at all -- including on a player-to-player transfer, which is why
    a restricted item cannot be laundered through a second player.
]]
function Greyline.Items.CanAccess(ply, item_id)
    local item = Greyline.Items[item_id]
    if not item then return false end
    if not item.faction then return true end

    local faction = playerFaction(ply)

    return faction == string.lower(tostring(item.faction))
end
