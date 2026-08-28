--[[
    Greyline :: Main Menu (Client)

    The first screen a connecting player sees. Deliberately one decision wide:
    a title, a button, and a fade.

    The client does not know -- and does not need to know -- whether pressing
    ENTER leads to character creation or straight into the world. It reports the
    press; the server decides. That keeps the branch in exactly one place
    (sv_mainmenu.lua) rather than duplicated as client-side state that could
    disagree with the database.

    Dependencies: ../01-design-system/sh_designsystem.lua
]]

Greyline = Greyline or {}

local ACCENT = Color(200, 140, 80)

local function fadeColor(a, r, g, b)
    return Color(r or 255, g or 255, b or 255, math.Clamp(a, 0, 255))
end

local PANEL = {}

function PANEL:Init()
    self:SetSize(ScrW(), ScrH())
    self:SetPos(0, 0)
    self:SetKeyboardInputEnabled(true)
    self:SetMouseInputEnabled(true)
    self:MakePopup()
    self:SetCursor("arrow")

    self.StartTime = CurTime()
    self.ExitAlpha = 0
    self.Exiting = false
    self.Hover = 0
    self.ClickFlash = 0

    gui.EnableScreenClicker(true)
    Greyline.MainMenuOpen = true
end

function PANEL:OnRemove()
    Greyline.MainMenuOpen = false

    -- The creation screen may already have taken over the cursor. Releasing it
    -- unconditionally here would strand that panel with no pointer.
    if not Greyline.CharacterCreationOpen then
        gui.EnableScreenClicker(false)
    end
end

function PANEL:OnKeyCodePressed(key)
    if key == KEY_ESCAPE then return true end
end

function PANEL:Think()
    local mx, my = self:LocalCursorPos()
    local w, h = self:GetWide(), self:GetTall()
    local bw, bh = 250, 42
    local bx, by = w * 0.5 - bw * 0.5, h * 0.68
    local over = mx >= bx and mx <= bx + bw and my >= by and my <= by + bh

    self.Hover = Lerp(FrameTime() * 8, self.Hover, over and 1 or 0)
    self.ClickFlash = math.Approach(self.ClickFlash, 0, FrameTime() * 180)
    self:SetCursor(over and "hand" or "arrow")

    --[[
        The screen fades to black *before* the request is sent, not after.

        Whatever the server does next -- open creation, or spawn into the world
        -- happens behind an opaque screen, so the player never sees a spawn
        pop, a model snap, or a frame of the map through a half-faded menu.
        The Sent guard prevents Think from re-transmitting every frame.
    ]]
    if self.Exiting then
        self.ExitAlpha = math.Approach(self.ExitAlpha, 255, FrameTime() * 460)

        if self.ExitAlpha >= 255 and not self.Sent then
            self.Sent = true

            net.Start("greyline_mainmenu_enter")
            net.SendToServer()

            self:Remove()
        end
    end
end

function PANEL:OnMousePressed(code)
    if code ~= MOUSE_LEFT or self.Exiting then return end

    local mx, my = self:LocalCursorPos()
    local w, h = self:GetWide(), self:GetTall()
    local bw, bh = 250, 42
    local bx, by = w * 0.5 - bw * 0.5, h * 0.68

    if mx >= bx and mx <= bx + bw and my >= by and my <= by + bh then
        Greyline.UI.PlaySound("confirm")

        self.ClickFlash = 30
        self.Exiting = true
    end
end

function PANEL:Paint(w, h)
    -- One clock, three staggered offsets -- the same pattern as the creation
    -- screen, so both entrances feel like the same product.
    local elapsed = CurTime() - self.StartTime
    local bg = math.Clamp(elapsed / 0.8, 0, 1)
    local title = math.Clamp((elapsed - 0.35) / 0.9, 0, 1)
    local button = math.Clamp((elapsed - 0.9) / 0.65, 0, 1)
    local pulse = 0.5 + math.sin(CurTime() * 0.8) * 0.5

    surface.SetDrawColor(0, 0, 0, 255 * bg)
    surface.DrawRect(0, 0, w, h)

    -- 18 stacked rounded boxes at falling alpha: a wide soft bloom behind the
    -- wordmark, breathing on a slow sine.
    local cx, cy = w * 0.5, h * 0.45
    local glowA = (18 + pulse * 10) * title

    for i = 1, 18 do
        local radius = i * 28
        draw.RoundedBox(999,
            cx - radius * 1.4, cy - radius * 0.55,
            radius * 2.8, radius * 1.1,
            Color(ACCENT.r, ACCENT.g, ACCENT.b, glowA * 0.08 * (1 - i / 18)))
    end

    draw.SimpleText("GREYLINE", "Greyline.UI.Display", cx, h * 0.36 - 18 * (1 - title),
        fadeColor(245 * title), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
    draw.SimpleText("CITIZENSHIP INTAKE TERMINAL", "Greyline.UI.Small", cx, h * 0.43 + 10 * (1 - title),
        fadeColor(130 * title, 150, 150, 150), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)

    local bw, bh = 250, 42
    local bx, by = cx - bw * 0.5, h * 0.68
    local accent = self.Hover

    surface.SetDrawColor(ACCENT.r, ACCENT.g, ACCENT.b, (12 * accent + self.ClickFlash) * button)
    surface.DrawRect(bx, by, bw, bh)

    surface.SetDrawColor(
        Lerp(accent, 255, ACCENT.r),
        Lerp(accent, 255, ACCENT.g),
        Lerp(accent, 255, ACCENT.b),
        Lerp(accent, 42, 220) * button
    )
    surface.DrawOutlinedRect(bx, by, bw, bh, 1)

    draw.SimpleText("ENTER", "Greyline.UI.Label", cx, by + bh * 0.5,
        Color(
            Lerp(accent, 180, ACCENT.r),
            Lerp(accent, 180, ACCENT.g),
            Lerp(accent, 180, ACCENT.b),
            235 * button
        ), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)

    if self.ExitAlpha > 0 then
        surface.SetDrawColor(0, 0, 0, self.ExitAlpha)
        surface.DrawRect(0, 0, w, h)
    end
end

vgui.Register("Greyline.MainMenu", PANEL, "EditablePanel")

hook.Add("PlayerBindPress", "Greyline.MainMenu.BlockEscape", function(_, bind)
    if Greyline.MainMenuOpen and (bind == "cancelselect" or bind == "togglemenu") then
        return true
    end
end)

net.Receive("greyline_openmainmenu", function()
    if IsValid(Greyline.MainMenuPanel) then
        Greyline.MainMenuPanel:Remove()
    end

    Greyline.MainMenuPanel = vgui.Create("Greyline.MainMenu")
end)
