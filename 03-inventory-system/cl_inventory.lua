--[[
    Greyline :: Inventory (Client)

    The inventory screen: a category-filtered slot grid with a detail pane.

    Rendered as a single immediate-mode Paint pass over a full-screen panel
    rather than as a tree of child VGUI elements. For a grid whose contents
    change on every server sync, rebuilding a panel hierarchy per update costs
    more than redrawing 24 rectangles -- and hit-testing against the same
    geometry the paint pass computes keeps the two from ever disagreeing.

    The panel holds no authoritative state. `inventoryData` is a render cache
    populated by greyline_invsync; every action sends an intent and waits for
    the server to send the result back down.

    Dependencies: ../01-design-system/sh_designsystem.lua
                  sh_items.lua, sh_inventory.lua
]]

Greyline = Greyline or {}
Greyline.Inventory = Greyline.Inventory or {}

local PANEL = {}

local UIColors = Greyline.UI.Colors
local UIFonts = {
    Tiny  = "Greyline.UI.Tiny",
    Small = "Greyline.UI.Small",
    Label = "Greyline.UI.Label",
    Title = "Greyline.UI.Title"
}

local ACCENT = Color(200, 140, 80)

-- Layout constants.
local CONTAINER_WIDTH    = 920
local CONTAINER_HEIGHT   = 580
local TOP_BAR_HEIGHT     = 40
local SIDEBAR_WIDTH      = 180
local SLOT_SIZE          = 78
local SLOT_GAP           = 8
local DETAIL_PANEL_WIDTH = 240
local GRID_COLUMNS       = 6
local CATEGORY_ROW_H     = 34
local BUTTON_HEIGHT      = 32
local BUTTON_GAP         = 4
local GIVE_RANGE         = 150

local openAnimStartTime = 0
local closeAnimStartTime = 0
local isOpen = false
local selectedSlot = nil

local categories = { "ALL", "WEAPONS", "MEDICAL", "FOOD", "MISC" }
local activeCategory = "ALL"

-- ── Draw helpers ─────────────────────────────────────────────────────────────

local function DrawSharpRect(x, y, w, h, color)
    surface.SetDrawColor(color)
    surface.DrawRect(x, y, w, h)
end

local function DrawSharpOutlinedRect(x, y, w, h, thickness, color)
    DrawSharpRect(x, y, w, thickness, color)
    DrawSharpRect(x, y + h - thickness, w, thickness, color)
    DrawSharpRect(x, y + thickness, thickness, h - thickness * 2, color)
    DrawSharpRect(x + w - thickness, y + thickness, thickness, h - thickness * 2, color)
end

-- Per-channel colour interpolation. Lerp is numeric in Garry's Mod and will not
-- blend two Color values, so hover and selection states mix explicitly here.
local function blend(frac, a, b)
    return Color(
        Lerp(frac, a.r, b.r),
        Lerp(frac, a.g, b.g),
        Lerp(frac, a.b, b.b),
        Lerp(frac, a.a, b.a)
    )
end

-- ── Panel ────────────────────────────────────────────────────────────────────

-- Rectangle hit test in panel-local space. Immediate-mode drawing means there
-- are no child panels to receive hover or click events, so every interactive
-- region is tested against the same coordinates the paint pass used to draw it.
function PANEL:IsCursorOver(x, y, w, h)
    local mx, my = self:LocalCursorPos()

    return mx >= x and mx <= x + w and my >= y and my <= y + h
end

function PANEL:Init()
    self:SetSize(ScrW(), ScrH())
    self:SetPos(0, 0)
    self:SetAlpha(0)
    self:MakePopup()
    self:SetKeyboardInputEnabled(false)
    self:SetMouseInputEnabled(false)
    self:SetPaintBackground(false)
    self:SetPaintShadow(false)

    self.containerX = (ScrW() - CONTAINER_WIDTH) / 2
    self.containerY = (ScrH() - CONTAINER_HEIGHT) / 2
    self.currentContainerY = self.containerY + 12

    self.inventoryData = {}
    self.filteredSlots = {}

    self:PopulateInventory()
    self:Open()
end

function PANEL:Open()
    if isOpen then return end

    isOpen = true
    openAnimStartTime = CurTime()
    closeAnimStartTime = 0

    self:SetKeyboardInputEnabled(true)
    self:SetMouseInputEnabled(true)
    gui.EnableScreenClicker(true)

    --[[
        Movement is suppressed through SetupMove, not by calling Freeze or
        SetWalkSpeed on the client.

        Those are server-authoritative -- calling them here affects only local
        prediction and desyncs the moment the server disagrees. Zeroing the
        move command every tick is the mechanism that actually works
        client-side, and it needs no cleanup beyond removing the hook.
    ]]
    hook.Add("SetupMove", "Greyline.Inventory.BlockMove", function(ply, mv)
        if ply ~= LocalPlayer() or not isOpen then return end

        mv:SetForwardSpeed(0)
        mv:SetSideSpeed(0)
        mv:SetButtons(bit.band(mv:GetButtons(), bit.bnot(IN_ATTACK)))
        mv:SetButtons(bit.band(mv:GetButtons(), bit.bnot(IN_ATTACK2)))
    end)

    -- Ask for a fresh copy rather than rendering a stale cache. The panel may
    -- have been closed across a session in which items changed.
    net.Start("greyline_inv_request")
    net.SendToServer()

    Greyline.UI.PlaySound("open")
end

function PANEL:Close()
    if not isOpen then return end

    isOpen = false
    closeAnimStartTime = CurTime()
    openAnimStartTime = 0
    selectedSlot = nil

    self:SetKeyboardInputEnabled(false)
    self:SetMouseInputEnabled(false)
    gui.EnableScreenClicker(false)

    hook.Remove("SetupMove", "Greyline.Inventory.BlockMove")

    Greyline.UI.PlaySound("close")
end

function PANEL:Think()
    if openAnimStartTime > 0 then
        local progress = Greyline.UI.AnimProgress(openAnimStartTime, 0.25)
        local eased = Greyline.UI.Ease(progress)

        self:SetAlpha(eased * 255)
        self.currentContainerY = Lerp(eased, self.containerY + 12, self.containerY)

        if progress >= 1 then openAnimStartTime = 0 end

    elseif closeAnimStartTime > 0 then
        local progress = Greyline.UI.AnimProgress(closeAnimStartTime, 0.15)
        local eased = 1 - Greyline.UI.Ease(progress)

        self:SetAlpha(eased * 255)
        self.currentContainerY = Lerp(progress, self.containerY, self.containerY + 8)

        -- Removal is deferred to the end of the close animation, so the panel
        -- paints its own exit rather than vanishing on the click.
        if progress >= 1 then
            closeAnimStartTime = 0
            self:Remove()
        end
    end
end

-- ── Geometry ─────────────────────────────────────────────────────────────────
--
-- Layout is computed once here and consumed by both Paint and the mouse
-- handlers. Duplicating these calculations in the click handler is how a UI
-- ends up with buttons whose hitbox has drifted from where they are drawn.

function PANEL:GetLayout()
    local cx = self.containerX
    local cy = self.currentContainerY
    local sidebarX = cx + 1
    local sidebarY = cy + TOP_BAR_HEIGHT + 1

    surface.SetFont(UIFonts.Tiny)
    local _, catLabelH = surface.GetTextSize("CATEGORIES")

    return {
        containerX = cx,
        containerY = cy,
        sidebarX   = sidebarX,
        sidebarY   = sidebarY,
        categoryY  = sidebarY + 12 + catLabelH + 8,
        gridX      = sidebarX + SIDEBAR_WIDTH + 1 + 12,
        gridY      = sidebarY + 12,
        detailX    = cx + CONTAINER_WIDTH - DETAIL_PANEL_WIDTH - 1,
    }
end

function PANEL:GetSlotRect(layout, index)
    local col = (index - 1) % GRID_COLUMNS
    local row = math.floor((index - 1) / GRID_COLUMNS)

    return layout.gridX + col * (SLOT_SIZE + SLOT_GAP),
           layout.gridY + row * (SLOT_SIZE + SLOT_GAP)
end

-- Buttons are laid out bottom-up from the container floor. The USE row is
-- omitted entirely for unusable items, so the list is built rather than
-- indexed by a fixed offset.
function PANEL:GetActionButtons(layout, itemDef)
    local buttons = {}

    if itemDef and itemDef.usable then buttons[#buttons + 1] = "USE" end
    buttons[#buttons + 1] = "DROP"
    buttons[#buttons + 1] = "GIVE"

    local total = #buttons * BUTTON_HEIGHT + (#buttons - 1) * BUTTON_GAP
    local y = layout.containerY + CONTAINER_HEIGHT - 12 - total

    local out = {}
    for i, label in ipairs(buttons) do
        out[i] = {
            label = label,
            x = layout.detailX + 12,
            y = y + (i - 1) * (BUTTON_HEIGHT + BUTTON_GAP),
            w = DETAIL_PANEL_WIDTH - 24,
            h = BUTTON_HEIGHT
        }
    end

    return out
end

-- ── Paint ────────────────────────────────────────────────────────────────────

function PANEL:Paint(w, h)
    if not isOpen and closeAnimStartTime == 0 then return end

    local a = self:GetAlpha() / 255
    local L = self:GetLayout()

    local function fade(color, mul)
        return Color(color.r, color.g, color.b, (color.a or 255) * (mul or 1) * a)
    end

    Derma_DrawBackgroundBlur(self, openAnimStartTime > 0 and openAnimStartTime or CurTime() - 1)
    DrawSharpRect(0, 0, w, h, fade(Color(0, 0, 0, 160)))

    -- Container.
    DrawSharpRect(L.containerX, L.containerY, CONTAINER_WIDTH, CONTAINER_HEIGHT, fade(Color(8, 8, 10, 250)))
    DrawSharpOutlinedRect(L.containerX, L.containerY, CONTAINER_WIDTH, CONTAINER_HEIGHT, 1, fade(Color(35, 35, 35)))
    DrawSharpRect(L.containerX, L.containerY, CONTAINER_WIDTH, 1, fade(ACCENT))

    -- Top bar.
    local topBarY = L.containerY + 1
    DrawSharpRect(L.containerX + 1, topBarY, CONTAINER_WIDTH - 2, TOP_BAR_HEIGHT, fade(Color(4, 4, 6)))
    DrawSharpRect(L.containerX + 1, topBarY + TOP_BAR_HEIGHT, CONTAINER_WIDTH - 2, 1, fade(Color(25, 25, 25)))

    surface.SetFont(UIFonts.Label)
    local _, invTextH = surface.GetTextSize("INVENTORY")
    draw.SimpleText("INVENTORY", UIFonts.Label, L.containerX + 12,
        topBarY + (TOP_BAR_HEIGHT - invTextH) / 2, fade(ACCENT), TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)

    -- Weight readout, computed with the same shared function the server uses to
    -- decide whether a pickup fits.
    local ply = LocalPlayer()
    local charName = (IsValid(ply) and ply.GLCharacter and ply.GLCharacter.name) or "Unknown"
    local weightText = string.format("%.1f / %.1f KG",
        Greyline.Inventory.CalculateWeight(self.inventoryData or {}),
        Greyline.Inventory.MaxWeight or 20.0)

    surface.SetFont(UIFonts.Small)
    local weightTextW, weightTextH = surface.GetTextSize(weightText)
    draw.SimpleText(weightText, UIFonts.Small, L.containerX + CONTAINER_WIDTH - 12,
        topBarY + (TOP_BAR_HEIGHT - weightTextH) / 2, fade(Color(80, 80, 80)),
        TEXT_ALIGN_RIGHT, TEXT_ALIGN_TOP)

    local _, charNameH = surface.GetTextSize(charName)
    draw.SimpleText(charName, UIFonts.Small, L.containerX + CONTAINER_WIDTH - 12 - weightTextW - 8,
        topBarY + (TOP_BAR_HEIGHT - charNameH) / 2, fade(Color(120, 120, 120)),
        TEXT_ALIGN_RIGHT, TEXT_ALIGN_TOP)

    -- Sidebar.
    DrawSharpRect(L.sidebarX, L.sidebarY, SIDEBAR_WIDTH, CONTAINER_HEIGHT - TOP_BAR_HEIGHT - 1, fade(Color(4, 4, 6)))
    DrawSharpRect(L.sidebarX + SIDEBAR_WIDTH, L.sidebarY, 1, CONTAINER_HEIGHT - TOP_BAR_HEIGHT - 1, fade(Color(20, 20, 20)))

    draw.SimpleText("CATEGORIES", UIFonts.Tiny, L.sidebarX + 12, L.sidebarY + 12,
        fade(Color(60, 60, 60)), TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)

    for i, cat in ipairs(categories) do
        local catY = L.categoryY + (i - 1) * CATEGORY_ROW_H
        local hovered = self:IsCursorOver(L.sidebarX, catY, SIDEBAR_WIDTH, CATEGORY_ROW_H)
        local active = activeCategory == cat
        local font = active and UIFonts.Label or UIFonts.Small

        if active then
            DrawSharpRect(L.sidebarX, catY, 2, CATEGORY_ROW_H, fade(ACCENT))
        elseif hovered then
            DrawSharpRect(L.sidebarX, catY, SIDEBAR_WIDTH, CATEGORY_ROW_H, fade(Color(255, 255, 255, 6)))
        end

        local textColor = Color(80, 80, 80)
        if active then
            textColor = ACCENT
        elseif hovered then
            textColor = blend(0.5, Color(80, 80, 80, 255), Color(255, 255, 255, 255))
        end

        draw.SimpleText(cat, font, L.sidebarX + 12, catY + CATEGORY_ROW_H / 2,
            fade(textColor), TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
    end

    -- Slot grid.
    for i = 1, #self.filteredSlots do
        local slotData = self.filteredSlots[i]
        local slotX, slotY = self:GetSlotRect(L, i)

        local hovered = self:IsCursorOver(slotX, slotY, SLOT_SIZE, SLOT_SIZE)
        local selected = selectedSlot == slotData.slot

        local bgColor = Color(12, 12, 15, 255)
        local borderColor = Color(22, 22, 22, 255)

        if selected then
            borderColor = ACCENT
            bgColor = Color(ACCENT.r, ACCENT.g, ACCENT.b, 12)
        elseif hovered then
            borderColor = blend(0.5, Color(22, 22, 22, 255), Color(ACCENT.r, ACCENT.g, ACCENT.b, 150))
            bgColor = Color(ACCENT.r, ACCENT.g, ACCENT.b, 6)
        end

        DrawSharpRect(slotX, slotY, SLOT_SIZE, SLOT_SIZE, fade(bgColor))
        DrawSharpOutlinedRect(slotX, slotY, SLOT_SIZE, SLOT_SIZE, 1, fade(borderColor))

        if slotData.item_id then
            local itemDef = Greyline.Items[slotData.item_id]
            local itemName = (itemDef and itemDef.name) or slotData.item_id

            surface.SetFont(UIFonts.Tiny)
            local _, nameH = surface.GetTextSize(itemName)

            draw.SimpleText(itemName, UIFonts.Tiny, slotX + SLOT_SIZE / 2, slotY + SLOT_SIZE - nameH - 4,
                fade(UIColors.white), TEXT_ALIGN_CENTER, TEXT_ALIGN_TOP)

            if slotData.quantity > 1 then
                draw.SimpleText("x" .. slotData.quantity, UIFonts.Tiny, slotX + SLOT_SIZE - 4, slotY + 4,
                    fade(ACCENT), TEXT_ALIGN_RIGHT, TEXT_ALIGN_TOP)
            end
        else
            draw.SimpleText("+", UIFonts.Title, slotX + SLOT_SIZE / 2, slotY + SLOT_SIZE / 2,
                fade(Color(25, 25, 25)), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
        end
    end

    -- Detail pane.
    if not selectedSlot then return end

    local itemData = self.inventoryData[selectedSlot]
    if not itemData then return end

    local itemDef = Greyline.Items[itemData.item_id]
    local itemName = string.upper((itemDef and itemDef.name) or itemData.item_id)

    DrawSharpRect(L.detailX, L.sidebarY, DETAIL_PANEL_WIDTH, CONTAINER_HEIGHT - TOP_BAR_HEIGHT - 1, fade(Color(4, 4, 6)))
    DrawSharpRect(L.detailX - 1, L.sidebarY, 1, CONTAINER_HEIGHT - TOP_BAR_HEIGHT - 1, fade(Color(25, 25, 25)))

    surface.SetFont(UIFonts.Title)
    local _, nameH = surface.GetTextSize(itemName)

    draw.SimpleText(itemName, UIFonts.Title, L.detailX + 12, L.sidebarY + 12,
        fade(UIColors.white), TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)

    local sepY = L.sidebarY + 12 + nameH + 8
    DrawSharpRect(L.detailX + 12, sepY, DETAIL_PANEL_WIDTH - 24, 1, fade(Color(30, 30, 30)))

    surface.SetFont(UIFonts.Tiny)
    local _, descLabelH = surface.GetTextSize("DESCRIPTION")

    draw.SimpleText("DESCRIPTION", UIFonts.Tiny, L.detailX + 12, sepY + 12,
        fade(Color(60, 60, 60)), TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)

    -- Word wrap, computed against the pane width rather than assuming the
    -- description fits on one line.
    local description = (itemDef and itemDef.description) or "No description available."
    local lineY = sepY + 12 + descLabelH + 4

    surface.SetFont(UIFonts.Small)
    local _, lineH = surface.GetTextSize("A")
    local line = ""

    for word in string.gmatch(description, "%S+") do
        local test = line == "" and word or (line .. " " .. word)

        if surface.GetTextSize(test) > DETAIL_PANEL_WIDTH - 24 then
            draw.SimpleText(line, UIFonts.Small, L.detailX + 12, lineY,
                fade(Color(120, 120, 120)), TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)
            lineY = lineY + lineH
            line = word
        else
            line = test
        end
    end

    if line ~= "" then
        draw.SimpleText(line, UIFonts.Small, L.detailX + 12, lineY,
            fade(Color(120, 120, 120)), TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)
    end

    -- Stats.
    local statY = L.sidebarY + 210

    local function stat(label, value, y)
        surface.SetFont(UIFonts.Tiny)
        local _, labelH = surface.GetTextSize(label)

        draw.SimpleText(label, UIFonts.Tiny, L.detailX + 12, y,
            fade(Color(60, 60, 60)), TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)
        draw.SimpleText(value, UIFonts.Small, L.detailX + 12, y + labelH + 4,
            fade(Color(120, 120, 120)), TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)
    end

    stat("WEIGHT", string.format("%.2f KG",
        Greyline.Inventory.GetItemWeight(itemData.item_id) * itemData.quantity), statY)
    stat("QUANTITY", tostring(itemData.quantity), statY + 50)

    -- Action buttons.
    for _, btn in ipairs(self:GetActionButtons(L, itemDef)) do
        local hovered = self:IsCursorOver(btn.x, btn.y, btn.w, btn.h)

        local borderColor = Color(50, 50, 50)
        local textColor = Color(140, 140, 140)
        local bgColor = Color(0, 0, 0, 0)

        if hovered then
            borderColor = blend(0.5, borderColor, ACCENT)
            textColor = blend(0.5, textColor, ACCENT)
            bgColor = Color(ACCENT.r, ACCENT.g, ACCENT.b, 10)
        end

        DrawSharpRect(btn.x, btn.y, btn.w, btn.h, fade(bgColor))
        DrawSharpOutlinedRect(btn.x, btn.y, btn.w, btn.h, 1, fade(borderColor))
        draw.SimpleText(btn.label, UIFonts.Small, btn.x + btn.w / 2, btn.y + btn.h / 2,
            fade(textColor), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
    end
end

-- ── Input ────────────────────────────────────────────────────────────────────

function PANEL:OnKeyCodePressed(key)
    if key == KEY_F2 or key == KEY_ESCAPE then
        self:Close()
        return true
    end
end

-- Nearest player inside GIVE_RANGE and roughly in front. The server re-measures
-- the distance and re-checks the target, so this only has to be a reasonable
-- guess -- it cannot be exploited into a long-range transfer.
local function findGiveTarget()
    local ply = LocalPlayer()
    if not IsValid(ply) then return nil end

    local origin = ply:GetPos()
    local aim = ply:GetAimVector()
    local best, bestDot = nil, 0.35

    for _, target in ipairs(player.GetAll()) do
        if target ~= ply and IsValid(target) and target:Alive() then
            local delta = target:GetPos() - origin

            if delta:Length() <= GIVE_RANGE then
                local dot = aim:Dot(delta:GetNormalized())

                if dot > bestDot then
                    best, bestDot = target, dot
                end
            end
        end
    end

    return best
end

function PANEL:OnMousePressed(code)
    local L = self:GetLayout()

    -- Right click on a slot moves the current selection into it. The server
    -- decides whether that is a relocate, a merge or a swap.
    if code == MOUSE_RIGHT then
        if not selectedSlot then return end

        for i = 1, #self.filteredSlots do
            local slotX, slotY = self:GetSlotRect(L, i)

            if self:IsCursorOver(slotX, slotY, SLOT_SIZE, SLOT_SIZE) then
                local target = self.filteredSlots[i].slot
                if target == selectedSlot then return true end

                net.Start("greyline_inv_move")
                    net.WriteUInt(selectedSlot, 8)
                    net.WriteUInt(target, 8)
                net.SendToServer()

                selectedSlot = target
                Greyline.UI.PlaySound("tick")

                return true
            end
        end

        return
    end

    if code ~= MOUSE_LEFT then return end

    -- Categories.
    for i, cat in ipairs(categories) do
        local catY = L.categoryY + (i - 1) * CATEGORY_ROW_H

        if self:IsCursorOver(L.sidebarX, catY, SIDEBAR_WIDTH, CATEGORY_ROW_H) then
            activeCategory = cat
            self:PopulateInventory()
            Greyline.UI.PlaySound("tick")

            return true
        end
    end

    -- Slots.
    for i = 1, #self.filteredSlots do
        local slotX, slotY = self:GetSlotRect(L, i)

        if self:IsCursorOver(slotX, slotY, SLOT_SIZE, SLOT_SIZE) then
            local slot = self.filteredSlots[i].slot
            selectedSlot = (selectedSlot == slot) and nil or slot
            Greyline.UI.PlaySound("tick")

            return true
        end
    end

    -- Actions. Buttons are resolved from the same builder the paint pass uses,
    -- so the hitboxes cannot drift from what is drawn.
    if not selectedSlot then return end

    local itemData = self.inventoryData[selectedSlot]
    if not itemData then return end

    local itemDef = Greyline.Items[itemData.item_id]

    for _, btn in ipairs(self:GetActionButtons(L, itemDef)) do
        if self:IsCursorOver(btn.x, btn.y, btn.w, btn.h) then
            if btn.label == "USE" then
                net.Start("greyline_inv_use")
                    net.WriteUInt(selectedSlot, 8)
                net.SendToServer()

                Greyline.UI.PlaySound("confirm")
                self:Close()

            elseif btn.label == "DROP" then
                net.Start("greyline_inv_drop")
                    net.WriteUInt(selectedSlot, 8)
                net.SendToServer()

                selectedSlot = nil
                Greyline.UI.PlaySound("confirm")

            elseif btn.label == "GIVE" then
                local target = findGiveTarget()

                if not IsValid(target) then
                    Greyline.UI.PlaySound("error")
                    chat.AddText(ACCENT, "[GREYLINE] ", UIColors.white,
                        "Stand closer to someone and look at them to give an item.")
                    return true
                end

                net.Start("greyline_inv_give")
                    net.WriteUInt(selectedSlot, 8)
                    net.WriteUInt(target:EntIndex(), 16)
                net.SendToServer()

                selectedSlot = nil
                Greyline.UI.PlaySound("confirm")
            end

            return true
        end
    end
end

-- ── Data ─────────────────────────────────────────────────────────────────────

-- Rebuilds the filtered view from the render cache. Called on category change
-- and on every server sync, so the grid always reflects the last authoritative
-- state and the current filter together.
function PANEL:PopulateInventory()
    self.filteredSlots = {}

    local filter = string.lower(activeCategory)

    for slot, data in pairs(self.inventoryData) do
        local itemDef = Greyline.Items[data.item_id]
        local category = (itemDef and itemDef.category) or "misc"

        if activeCategory == "ALL" or category == filter then
            self.filteredSlots[#self.filteredSlots + 1] = {
                slot = slot,
                item_id = data.item_id,
                quantity = data.quantity
            }
        end
    end

    -- Sorted so grid position is stable across syncs. Without this, pairs()
    -- ordering would reshuffle the grid every time the server sent an update.
    table.sort(self.filteredSlots, function(a, b) return a.slot < b.slot end)
end

net.Receive("greyline_invsync", function()
    local invTable = net.ReadTable()

    if IsValid(Greyline.InventoryPanel) then
        Greyline.InventoryPanel.inventoryData = invTable
        Greyline.InventoryPanel:PopulateInventory()

        -- A slot can disappear underneath the selection when an item is
        -- consumed or given away.
        if selectedSlot and not invTable[selectedSlot] then
            selectedSlot = nil
        end
    end
end)

hook.Add("PlayerButtonDown", "Greyline.OpenInventory", function(ply, key)
    if ply ~= LocalPlayer() or key ~= KEY_F2 then return end

    if IsValid(Greyline.InventoryPanel) then
        Greyline.InventoryPanel:Close()
    else
        Greyline.InventoryPanel = vgui.Create("Greyline.InventoryPanel")
    end
end)

vgui.Register("Greyline.InventoryPanel", PANEL, "EditablePanel")
