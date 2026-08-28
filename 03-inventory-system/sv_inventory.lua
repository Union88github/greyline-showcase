--[[
    Greyline :: Inventory (Server)

    Authoritative inventory state, SQLite persistence, and the net receivers for
    every client-initiated inventory action.

    The core invariant: the client never sends inventory *state*, only
    *intent*. Every message is "use slot 3", "drop slot 7", "move 2 to 9" --
    never "here is my inventory". The server holds the only real copy and
    broadcasts it down after every mutation. A modified client can lie about
    which slot it wants to act on, and every one of those lies is caught by a
    bounds check plus a lookup that finds nothing.

    Dependencies: ../00-shared-core/sv_core.lua (LogEvent)
                  sh_items.lua                  (registry, CanAccess)
                  sh_inventory.lua              (capacity, weight maths)
]]

Greyline = Greyline or {}
Greyline.Inventory = Greyline.Inventory or {}

util.AddNetworkString("greyline_invsync")
util.AddNetworkString("greyline_inv_use")
util.AddNetworkString("greyline_inv_drop")
util.AddNetworkString("greyline_inv_give")
util.AddNetworkString("greyline_inv_move")
util.AddNetworkString("greyline_inv_request")

local GIVE_RANGE = 150
local AUTOSAVE_INTERVAL = 300

-- ── SQL plumbing ─────────────────────────────────────────────────────────────
--
-- Same wrapper pattern as the character module: sql.Query returns false on
-- error and nil on "no rows", so an explicit (result, ok) pair forces call
-- sites to distinguish them and gives one place to attach failure context.

local function runInventoryQuery(operation, steamid, query)
    local result = sql.Query(query)

    if result == false then
        local sid = steamid or "unknown"
        print(string.format("[Greyline][Inventory][SQL][%s][%s] %s",
            sid, operation, sql.LastError() or "unknown error"))

        return nil, false
    end

    return result, true
end

--[[
    One row per occupied slot, rather than one row per player holding a blob.

    A blob column would be a smaller schema and a worse one: it cannot be
    queried ("how many bandages exist on this server?"), it cannot be indexed,
    and a single corrupt byte destroys the whole inventory instead of one slot.
    The row-per-slot layout costs a delete-and-reinsert on save and buys
    inspectability.
]]
runInventoryQuery("schema_init", "system", [[
    CREATE TABLE IF NOT EXISTS gl_inventory (
        id       INTEGER PRIMARY KEY AUTOINCREMENT,
        steamid  TEXT NOT NULL,
        item_id  TEXT NOT NULL,
        quantity INTEGER NOT NULL DEFAULT 1,
        slot     INTEGER NOT NULL
    )
]])

local function getInventory(ply)
    if not IsValid(ply) then return nil end

    return ply.GLInventory
end

-- ── Sync ─────────────────────────────────────────────────────────────────────
--
-- Called after every mutation. The client's copy is a render cache, never a
-- source of truth, so the correct response to any doubt is simply to resend.

function Greyline.Inventory.Sync(ply)
    if not IsValid(ply) then return end

    net.Start("greyline_invsync")
        net.WriteTable(ply.GLInventory or {})
    net.Send(ply)
end

-- ── Load / save ──────────────────────────────────────────────────────────────

--[[
    Every row is validated on the way out of the database, not trusted because
    it was validated on the way in:

      - item_id must still exist in the registry (items get removed)
      - slot must be within the current MaxSlots (capacity gets reduced)
      - quantity must be positive

    An invalid row is logged and skipped, not fatal. One bad row costs one item;
    aborting the load would cost the player everything.
]]
function Greyline.Inventory.Load(ply)
    if not IsValid(ply) then return end

    local sid = ply:SteamID()
    local rows, ok = runInventoryQuery("load_inventory", sid,
        "SELECT item_id, quantity, slot FROM gl_inventory WHERE steamid = " .. sql.SQLStr(sid))

    if not ok then
        ply.GLInventory = {}
        Greyline.Inventory.Sync(ply)
        return
    end

    ply.GLInventory = {}

    local rowCount = rows and #rows or 0
    local loaded = 0

    for _, row in ipairs(rows or {}) do
        local slot = tonumber(row.slot)
        local quantity = tonumber(row.quantity)

        local validSlot = slot and slot >= 1 and slot <= Greyline.Inventory.MaxSlots
        local validQuantity = quantity and quantity > 0

        if Greyline.Items[row.item_id] and validSlot and validQuantity then
            ply.GLInventory[slot] = {
                item_id = row.item_id,
                quantity = quantity
            }
            loaded = loaded + 1
        else
            print(string.format("[Greyline][Inventory] Discarded invalid row for %s (item=%s slot=%s qty=%s)",
                sid, tostring(row.item_id), tostring(row.slot), tostring(row.quantity)))
        end
    end

    Greyline.Inventory.Sync(ply)
    Greyline.LogEvent("Inventory", ply, "load", string.format("rows=%d loaded=%d", rowCount, loaded))
end

--[[
    Delete-then-reinsert rather than a differential update.

    A diff would need to track which slots changed since the last write, which
    means maintaining a dirty set through every mutation path. For an inventory
    capped at 24 rows, the full rewrite is cheaper to run and far cheaper to
    reason about -- there is no state that can be wrong.

    The delete is checked before any insert runs: a failed delete followed by
    successful inserts would silently duplicate the entire inventory.
]]
function Greyline.Inventory.Save(ply)
    if not IsValid(ply) then return end

    local sid = ply:SteamID()

    local _, deleteOk = runInventoryQuery("clear_inventory", sid,
        "DELETE FROM gl_inventory WHERE steamid = " .. sql.SQLStr(sid))
    if not deleteOk then return end

    local inv = getInventory(ply)
    if not inv then return end

    for slot, data in pairs(inv) do
        local _, insertOk = runInventoryQuery("save_slot_" .. tostring(slot), sid,
            "INSERT INTO gl_inventory (steamid, item_id, quantity, slot) VALUES ("
                .. sql.SQLStr(sid) .. ", "
                .. sql.SQLStr(data.item_id) .. ", "
                .. sql.SQLStr(data.quantity) .. ", "
                .. slot .. ")")

        if not insertOk then break end
    end
end

-- ── Mutation ─────────────────────────────────────────────────────────────────

--[[
    Add.

    Ordering matters and is deliberate:

      1. Registry lookup  -- is this a real item?
      2. Faction access   -- is this player allowed to hold it?
      3. Weight budget    -- how many fit, given what is already carried?
      4. Stack topping    -- fill partial stacks of the same item first
      5. Slot allocation  -- spill the remainder into empty slots

    Step 3 clamps rather than rejects: asked for 10 bandages with room for 4,
    the player gets 4 and the call reports success. Rejecting the whole request
    because part of it does not fit is the more surprising behaviour.

    Step 4 before step 5 is what stops an inventory filling with single-item
    stacks of something that stacks to five.
]]
function Greyline.Inventory.Add(ply, item_id, quantity)
    if not IsValid(ply) then return false end

    local item = Greyline.Items[item_id]
    if not item then
        Greyline.LogEvent("Inventory", ply, "add_rejected", "unknown_item=" .. tostring(item_id))
        return false
    end

    if Greyline.Items.CanAccess and not Greyline.Items.CanAccess(ply, item_id) then
        Greyline.LogEvent("Inventory", ply, "add_rejected", "access_denied item=" .. item_id)
        return false
    end

    quantity = math.max(1, math.floor(quantity or 1))

    local inv = getInventory(ply)
    if not inv then return false end

    -- Weight budget.
    local itemWeight = Greyline.Inventory.GetItemWeight(item_id)
    if itemWeight > 0 then
        local maxByWeight = math.floor(Greyline.Inventory.GetRemainingWeight(inv) / itemWeight)

        if maxByWeight <= 0 then return false end

        quantity = math.min(quantity, maxByWeight)
    end

    -- Top up existing partial stacks first.
    if item.stackable then
        for _, data in pairs(inv) do
            if data.item_id == item_id and data.quantity < item.maxStack then
                local add = math.min(item.maxStack - data.quantity, quantity)

                data.quantity = data.quantity + add
                quantity = quantity - add

                if quantity <= 0 then
                    Greyline.Inventory.Sync(ply)
                    return true
                end
            end
        end
    end

    -- Spill the remainder into empty slots, one stack at a time.
    local addedAny = false

    while quantity > 0 do
        local emptySlot

        for slot = 1, Greyline.Inventory.MaxSlots do
            if not inv[slot] then
                emptySlot = slot
                break
            end
        end

        if not emptySlot then
            -- Out of slots. Whatever was placed stays placed; report partial
            -- success so the caller knows something happened.
            if addedAny then Greyline.Inventory.Sync(ply) end
            return addedAny
        end

        local add = math.min(quantity, item.stackable and item.maxStack or 1)

        inv[emptySlot] = { item_id = item_id, quantity = add }
        quantity = quantity - add
        addedAny = true
    end

    Greyline.Inventory.Sync(ply)
    return true
end

function Greyline.Inventory.Remove(ply, slot, quantity)
    if not IsValid(ply) then return false end
    if not slot or slot < 1 or slot > Greyline.Inventory.MaxSlots then return false end

    local inv = getInventory(ply)
    if not inv then return false end

    local data = inv[slot]
    if not data then return false end

    quantity = math.max(1, math.floor(quantity or data.quantity))
    data.quantity = data.quantity - quantity

    -- Empty stacks are removed, not left at zero. A zero-quantity slot would
    -- read as occupied to the allocator and as empty to the renderer.
    if data.quantity <= 0 then
        inv[slot] = nil
    end

    Greyline.Inventory.Sync(ply)
    return true
end

--[[
    Move.

    Three distinct outcomes depending on what is in the destination:

      empty              -> relocate
      same stackable id  -> merge, capped at maxStack, remainder stays behind
      anything else      -> swap

    The merge case is the one worth reading: a partial transfer is a valid
    result. Dragging a stack of 5 onto a stack of 3 with maxStack 5 leaves 3
    in the source and 5 in the destination, rather than refusing the move.
]]
function Greyline.Inventory.Move(ply, fromSlot, toSlot)
    if not IsValid(ply) then return false end

    local maxSlots = Greyline.Inventory.MaxSlots
    if not fromSlot or not toSlot then return false end
    if fromSlot < 1 or fromSlot > maxSlots or toSlot < 1 or toSlot > maxSlots then return false end
    if fromSlot == toSlot then return false end

    local inv = getInventory(ply)
    if not inv then return false end

    local fromData = inv[fromSlot]
    if not fromData then return false end

    local toData = inv[toSlot]

    if not toData then
        inv[toSlot] = fromData
        inv[fromSlot] = nil

        Greyline.Inventory.Sync(ply)
        return true
    end

    local toItem = Greyline.Items[toData.item_id]

    if toItem and toData.item_id == fromData.item_id
        and toItem.stackable and toData.quantity < toItem.maxStack then
        local transfer = math.min(toItem.maxStack - toData.quantity, fromData.quantity)

        toData.quantity = toData.quantity + transfer
        fromData.quantity = fromData.quantity - transfer

        if fromData.quantity <= 0 then
            inv[fromSlot] = nil
        end
    else
        inv[fromSlot] = toData
        inv[toSlot] = fromData
    end

    Greyline.Inventory.Sync(ply)
    return true
end

-- ── Item use effects ─────────────────────────────────────────────────────────
--
-- A dispatch table keyed by item id, not an if/elseif chain. An item defines
-- its own OnUse in the registry if it needs bespoke behaviour; otherwise it
-- falls through to here. Either way, adding an effect never touches the
-- receiver below.
--
-- A handler returns true if the item was consumed.

local function heal(amount, message)
    return function(ply)
        ply:SetHealth(math.min(ply:GetMaxHealth(), ply:Health() + amount))
        ply:ChatPrint("[GREYLINE] " .. message)

        return true
    end
end

local defaultUseHandlers = {
    bandage     = heal(15, "You apply the bandage. +15 HP"),
    antibiotics = heal(30, "You take the antibiotics. +30 HP"),

    ration = function(ply)
        ply:ChatPrint("[GREYLINE] You eat the ration.")
        return true
    end,

    water = function(ply)
        ply:ChatPrint("[GREYLINE] You drink the water.")
        return true
    end,
}

-- ── Net receivers ────────────────────────────────────────────────────────────
--
-- Every receiver below follows the same shape:
--     validate the shape of the message
--  -> bounds-check the slot
--  -> look up the slot and bail if empty
--  -> look up the item and bail if unknown
--  -> act, then log
--
-- No receiver reads item data from the client. Slot indices are the only
-- client-supplied values, and they are all range-checked before use.

-- The client asks for a fresh copy when it opens the inventory UI, rather than
-- rendering whatever it last cached.
net.Receive("greyline_inv_request", function(_, ply)
    if not IsValid(ply) then return end

    Greyline.Inventory.Sync(ply)
end)

net.Receive("greyline_inv_use", function(_, ply)
    if not IsValid(ply) then return end

    local slot = net.ReadUInt(8)
    if not slot or slot < 1 or slot > Greyline.Inventory.MaxSlots then return end

    local inv = getInventory(ply)
    if not inv then return end

    local data = inv[slot]
    if not data then return end

    local item = Greyline.Items[data.item_id]
    if not item then return end

    if not item.usable then
        ply:ChatPrint("[GREYLINE] That item cannot be used.")
        return
    end

    -- Registry-defined behaviour wins; the default table is the fallback.
    local handler = item.OnUse or defaultUseHandlers[data.item_id]
    if not handler then return end

    local consumed = handler(ply, slot, data)

    if consumed then
        Greyline.Inventory.Remove(ply, slot, 1)
        Greyline.LogEvent("Inventory", ply, "inv_use", string.format("slot=%d item=%s", slot, data.item_id))
    end
end)

net.Receive("greyline_inv_drop", function(_, ply)
    if not IsValid(ply) then return end

    local slot = net.ReadUInt(8)
    if not slot or slot < 1 or slot > Greyline.Inventory.MaxSlots then return end

    local inv = getInventory(ply)
    if not inv then return end

    local data = inv[slot]
    if not data then return end

    local item = Greyline.Items[data.item_id]
    local model = (item and item.model) or Greyline.Items.PlaceholderModel

    local prop = ents.Create("prop_physics")
    if IsValid(prop) then
        prop:SetModel(model)
        local fwd = ply:GetAimVector()
        prop:SetPos(ply:GetPos() + fwd * 40 + Vector(0, 0, 20))
        prop:SetAngles(Angle(0, ply:EyeAngles().y, 0))
        prop:Spawn()
        prop:Activate()

        local phys = prop:GetPhysicsObject()
        if IsValid(phys) then
            phys:ApplyForceCenter(fwd * 220)
        end
    end

    Greyline.Inventory.Remove(ply, slot, data.quantity)
    Greyline.LogEvent("Inventory", ply, "inv_drop",
        string.format("slot=%d item=%s qty=%d", slot, data.item_id, data.quantity))
end)

net.Receive("greyline_inv_move", function(_, ply)
    if not IsValid(ply) then return end

    local fromSlot = net.ReadUInt(8)
    local toSlot = net.ReadUInt(8)

    Greyline.Inventory.Move(ply, fromSlot, toSlot)
end)

--[[
    Give.

    The client sends a slot and a target entity index. Neither is trusted:

      - the index is resolved to an entity, which must be a valid, other player
      - the distance is re-measured server-side, because the client's idea of
        where anyone is standing is not evidence
      - the transfer runs Add on the recipient *first*, and only removes from
        the sender if it succeeded

    That ordering is the important one. Remove-then-add can destroy an item when
    the recipient is full or barred from holding it; add-then-remove can at
    worst leave the transfer un-completed, which is recoverable.

    Add on the recipient also re-runs CanAccess, so a faction-restricted item
    cannot be laundered through a second player.
]]
net.Receive("greyline_inv_give", function(_, ply)
    if not IsValid(ply) then return end

    local slot = net.ReadUInt(8)
    local entIndex = net.ReadUInt(16)

    if not slot or slot < 1 or slot > Greyline.Inventory.MaxSlots then return end

    local target = Entity(entIndex)
    if not IsValid(target) or not target:IsPlayer() or target == ply then
        ply:ChatPrint("[GREYLINE] Invalid target player.")
        return
    end

    if ply:GetPos():Distance(target:GetPos()) > GIVE_RANGE then
        ply:ChatPrint("[GREYLINE] " .. target:Nick() .. " is too far away.")
        return
    end

    local inv = getInventory(ply)
    if not inv then return end

    local data = inv[slot]
    if not data then return end

    local item = Greyline.Items[data.item_id]
    local itemName = (item and item.name) or data.item_id

    if not Greyline.Inventory.Add(target, data.item_id, data.quantity) then
        ply:ChatPrint("[GREYLINE] " .. target:Nick() .. " cannot receive that item.")
        return
    end

    Greyline.Inventory.Remove(ply, slot, data.quantity)

    ply:ChatPrint("[GREYLINE] You gave " .. itemName .. " to " .. target:Nick() .. ".")
    target:ChatPrint("[GREYLINE] " .. ply:Nick() .. " gave you " .. itemName .. ".")

    Greyline.LogEvent("Inventory", ply, "inv_give",
        string.format("slot=%d item=%s qty=%d target=%s", slot, data.item_id, data.quantity, target:SteamID()))
end)

-- ── Lifecycle ────────────────────────────────────────────────────────────────

hook.Add("PlayerInitialSpawn", "Greyline.InventoryLoad", function(ply)
    Greyline.Inventory.Load(ply)
end)

hook.Add("PlayerDisconnected", "Greyline.InventorySave", function(ply)
    Greyline.Inventory.Save(ply)
end)

-- Disconnect is not a reliable save point: a server crash, a timeout, or a
-- hard kill never fires PlayerDisconnected. The periodic save bounds worst-case
-- data loss to one interval regardless of how the session ends.
timer.Create("Greyline.InventoryAutoSave", AUTOSAVE_INTERVAL, 0, function()
    for _, ply in ipairs(player.GetAll()) do
        if IsValid(ply) then
            Greyline.Inventory.Save(ply)
        end
    end
end)

-- ── Admin ────────────────────────────────────────────────────────────────────

local function adminAllowed(ply)
    if IsValid(ply) and not ply:IsAdmin() then return false end
    if Greyline.Config and Greyline.Config.Admin and Greyline.Config.Admin.EnableDebugCommands == false then return false end

    return true
end

-- Read-only dump. Goes through the same weight function the UI uses, so a
-- discrepancy between what the player sees and what the server holds shows up
-- here rather than being invisible.
concommand.Add("gl_inv_dump", function(ply, _, args)
    if not adminAllowed(ply) then return end

    local target = IsValid(ply) and ply or nil
    if args[1] and args[1] ~= "" then
        target = player.GetBySteamID(args[1]) or target
    end
    if not IsValid(target) then return end

    local inv = getInventory(target) or {}

    print(string.format("[Greyline][Inventory] %s (%s):", target:Nick(), target:SteamID()))

    local slots = {}
    for slot in pairs(inv) do slots[#slots + 1] = slot end
    table.sort(slots)

    if #slots == 0 then
        print("  [empty]")
    end

    for _, slot in ipairs(slots) do
        local data = inv[slot]
        local item = Greyline.Items[data.item_id]
        print(string.format("  Slot %2d: %-20s x%d", slot, (item and item.name) or data.item_id, data.quantity))
    end

    print(string.format("  Weight: %.2f / %.2f",
        Greyline.Inventory.CalculateWeight(inv), Greyline.Inventory.MaxWeight))
end)

concommand.Add("gl_inv_give", function(ply, _, args)
    if not adminAllowed(ply) then return end

    local sid = tostring(args[1] or "")
    local item_id = tostring(args[2] or "")
    local qty = tonumber(args[3] or 1) or 1
    local target = player.GetBySteamID(sid)

    if not IsValid(target) or item_id == "" then
        if IsValid(ply) then
            ply:ChatPrint("[GREYLINE] Usage: gl_inv_give <steamid> <item_id> [qty]")
        end
        return
    end

    local ok = Greyline.Inventory.Add(target, item_id, qty)

    Greyline.LogEvent("Inventory", ply, "admin_inv_give",
        string.format("target=%s item=%s qty=%d ok=%s", sid, item_id, qty, tostring(ok)))
end)
