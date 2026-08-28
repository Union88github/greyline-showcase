--[[
    Greyline :: Inventory Constraints (Shared)

    Capacity limits and weight arithmetic. Shared because the client needs to
    render "12.4 / 20.0 KG" from the same function the server uses to decide
    whether a pickup fits.

    Two independent constraints apply to every inventory:

        MaxSlots   -- how many distinct stacks can be held
        MaxWeight  -- how much total mass can be held

    Keeping them independent means a player can be full by volume (24 stacks of
    light items) or full by mass (three heavy ones) and the system handles both
    without either limit being a proxy for the other.
]]

Greyline = Greyline or {}
Greyline.Inventory = Greyline.Inventory or {}

Greyline.Inventory.MaxSlots = 24
Greyline.Inventory.MaxWeight = 20.0

-- Unknown item ids weigh zero rather than erroring. An item removed from the
-- registry should not make a stored inventory unloadable; the row is filtered
-- out at load time instead.
function Greyline.Inventory.GetItemWeight(item_id)
    local item = Greyline.Items and Greyline.Items[item_id]

    return item and math.max(tonumber(item.weight) or 0, 0) or 0
end

function Greyline.Inventory.CalculateWeight(inv)
    if not inv then return 0 end

    local total = 0

    -- pairs, not ipairs: the inventory is a sparse map keyed by slot number.
    -- Slot 1 and slot 17 occupied with everything between empty is normal.
    for _, slotData in pairs(inv) do
        local qty = math.max(tonumber(slotData.quantity) or 0, 0)
        local weight = Greyline.Inventory.GetItemWeight(slotData.item_id)

        total = total + (qty * weight)
    end

    return total
end

function Greyline.Inventory.GetRemainingWeight(inv)
    return math.max((Greyline.Inventory.MaxWeight or 0) - Greyline.Inventory.CalculateWeight(inv), 0)
end
