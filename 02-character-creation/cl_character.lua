--[[
    Greyline :: Character Creation (Client)

    The creation screen. Three custom VGUI elements built from scratch on bare
    Panel -- a slider, a filtered text entry, and the screen itself -- plus a
    lit 3D model preview and a staged enter/exit animation.

    Nothing here derives from DFrame or DForm. Those bring Garry's Mod's default
    chrome with them and fighting that chrome costs more than drawing the four
    rectangles the design actually needs.

    Every colour, font, easing curve and sound resolves through
    ../01-design-system/sh_designsystem.lua.

    Dependencies: sh_character.lua                     (models, validation, ranges)
                  ../01-design-system/sh_designsystem.lua
]]

Greyline = Greyline or {}
Greyline.Character = Greyline.Character or {}

local ACCENT = Color(200, 140, 80)

local function characterModels()
    return Greyline.Character.Models or {}
end

local function ease(t)
    return Greyline.UI.Ease(math.Clamp(t, 0, 1))
end

-- Concentric outlined rects at decreasing alpha. Cheaper than a gradient
-- material and it scales to any resolution without a texture.
local function drawVignette(w, h, a)
    for i = 1, 28 do
        local f = i / 28
        surface.SetDrawColor(0, 0, 0, a * f)
        surface.DrawOutlinedRect(-i, -i, w + i * 2, h + i * 2, 2)
    end
end

-- ─────────────────────────────────────────────────────────────────────────────
-- Slider
--
-- Two values are tracked, not one: Value is the logical (integer, clamped)
-- state that the callback and the network layer see, Display is a smoothed
-- float that only the renderer reads. The handle glides while the underlying
-- value snaps -- without the callback ever firing on an intermediate frame.
-- ─────────────────────────────────────────────────────────────────────────────

local SLIDER = {}

function SLIDER:Init()
    self.Min = 0
    self.Max = 1
    self.Value = 0
    self.Display = 0
    self.Dragging = false
    self.Hover = 0
end

function SLIDER:Setup(label, min, max, value, callback)
    self.Label = label
    self.Min = min
    self.Max = max
    self.Value = value or min
    self.Display = self.Value
    self.Callback = callback
end

function SLIDER:SetValue(value)
    value = math.Clamp(math.Round(value), self.Min, self.Max)

    -- Guard: the callback fires only on an actual change, so dragging within
    -- one step does not spam a bodygroup update every frame.
    if self.Value == value then return end

    self.Value = value
    if self.Callback then self.Callback(value) end
end

function SLIDER:Think()
    local mx, my = self:LocalCursorPos()
    local over = mx >= 0 and mx <= self:GetWide() and my >= 18 and my <= self:GetTall()

    self.Hover = Lerp(FrameTime() * 10, self.Hover, (over or self.Dragging) and 1 or 0)
    self.Display = Lerp(FrameTime() * 14, self.Display, self.Value)
    self:SetCursor(over and "hand" or "arrow")

    if self.Dragging then
        local x = math.Clamp(mx, 0, self:GetWide())
        local frac = x / math.max(self:GetWide(), 1)
        self:SetValue(self.Min + frac * (self.Max - self.Min))
    end
end

function SLIDER:OnMousePressed(code)
    if code ~= MOUSE_LEFT then return end

    self.Dragging = true
    self:MouseCapture(true)
end

function SLIDER:OnMouseReleased(code)
    if code ~= MOUSE_LEFT then return end

    self.Dragging = false
    self:MouseCapture(false)
end

function SLIDER:Paint(w, h)
    draw.SimpleText(self.Label, "Greyline.CC.Label", 0, 0,
        Color(125, 125, 125, 230), TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)
    draw.SimpleText(tostring(self.Value), "Greyline.CC.Label", w, 0,
        Color(190, 190, 190, 225), TEXT_ALIGN_RIGHT, TEXT_ALIGN_TOP)

    local y = h - 14
    local frac = (self.Display - self.Min) / math.max(self.Max - self.Min, 1)
    local x = math.Clamp(frac, 0, 1) * w

    surface.SetDrawColor(18, 18, 18, 255)
    surface.DrawRect(0, y, w, 3)
    surface.SetDrawColor(ACCENT.r, ACCENT.g, ACCENT.b, 205)
    surface.DrawRect(0, y, x, 3)

    local r = 5 + self.Hover * 2
    draw.RoundedBox(r, x - r, y + 1 - r, r * 2, r * 2,
        Color(210, 160, 95, 205 + self.Hover * 40))
end

vgui.Register("Greyline.CC.Slider", SLIDER, "Panel")

-- ─────────────────────────────────────────────────────────────────────────────
-- Name input
--
-- A DTextEntry with its background painted off, wrapped in a panel that draws
-- the surround. Filtering happens in OnChange rather than on submit, so an
-- illegal character is never displayed at all -- the caret is restored
-- explicitly afterwards, since SetText resets it to zero.
-- ─────────────────────────────────────────────────────────────────────────────

local INPUT = {}

function INPUT:Init()
    self.Entry = vgui.Create("DTextEntry", self)
    self.Entry:SetFont("Greyline.CC.Input")
    self.Entry:SetTextColor(Color(220, 220, 220))
    self.Entry:SetCursorColor(ACCENT)
    self.Entry:SetPaintBackground(false)
    self.Entry:SetDrawLanguageID(false)
    self.Entry:SetUpdateOnType(true)
    self.Entry:SetMouseInputEnabled(true)
    self.Entry:SetKeyboardInputEnabled(true)
    self.Focus = 0

    self.Entry.OnChange = function(entry)
        local text = entry:GetValue()

        -- Mirrors Greyline.Character.IsValidName's character class. The server
        -- re-checks; this exists so the player never types a character that
        -- would be silently stripped later.
        local clean = string.gsub(text, "[^%a%s%-]", "")
        clean = string.sub(clean, 1, 32)

        if clean ~= text then
            entry:SetText(clean)
            entry:SetCaretPos(#clean)
        end

        if self.OnValueChanged then self:OnValueChanged(clean) end
    end
end

function INPUT:OnMousePressed(code)
    if code ~= MOUSE_LEFT then return end

    self.Entry:RequestFocus()
end

function INPUT:PerformLayout(w, h)
    self.Entry:SetPos(14, 22)
    self.Entry:SetSize(w - 28, 30)
end

function INPUT:GetValue()
    return self.Entry:GetValue()
end

function INPUT:Think()
    self.Focus = Lerp(FrameTime() * 10, self.Focus, self.Entry:HasFocus() and 1 or 0)
end

function INPUT:Paint(w, h)
    draw.SimpleText("FULL NAME", "Greyline.CC.Subtitle", 0, 0,
        Color(120, 120, 120, 230), TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)

    local y = 18
    surface.SetDrawColor(15, 15, 15, 255)
    surface.DrawRect(0, y, w, h - y)

    -- Border colour is interpolated per-channel against focus, so the frame
    -- warms toward the accent as the field gains focus.
    local border = Color(
        Lerp(self.Focus, 50, ACCENT.r),
        Lerp(self.Focus, 50, ACCENT.g),
        Lerp(self.Focus, 50, ACCENT.b),
        Lerp(self.Focus, 180, 220)
    )

    surface.SetDrawColor(border)
    surface.DrawOutlinedRect(0, y, w, h - y, 1)

    if self.Entry:GetValue() == "" and not self.Entry:HasFocus() then
        draw.SimpleText("Enter your character's name...", "Greyline.CC.Input", 14, y + 18,
            Color(60, 60, 60, 230), TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
    end

    draw.SimpleText(#self.Entry:GetValue() .. "/32", "Greyline.CC.Subtitle", w - 10, h - 8,
        Color(90, 90, 90, 230), TEXT_ALIGN_RIGHT, TEXT_ALIGN_BOTTOM)
end

vgui.Register("Greyline.CC.NameInput", INPUT, "Panel")

-- ─────────────────────────────────────────────────────────────────────────────
-- The creation screen
-- ─────────────────────────────────────────────────────────────────────────────

local PANEL = {}

function PANEL:Init()
    self:SetSize(ScrW(), ScrH())
    self:SetPos(0, 0)
    self:SetKeyboardInputEnabled(true)
    self:SetMouseInputEnabled(true)
    self:MakePopup()

    self.StartTime = CurTime()
    self.ModelIndex = 1
    self.ModelYaw = 0
    self.TargetYaw = 0
    self.LastDrag = 0
    self.DraggingModel = false
    self.ModelFade = 1
    self.ModelSwap = nil
    self.Hair = 0
    self.Eyes = 0
    self.RightExit = 0
    self.LeftExit = 0
    self.Submitting = false
    self.ButtonHover = 0
    self.ButtonFlash = 0

    self:Build()
    self:CreatePreview()

    gui.EnableScreenClicker(true)
    Greyline.CharacterCreationOpen = true
end

function PANEL:OnRemove()
    Greyline.CharacterCreationOpen = false

    -- ClientsideModel is not parented to this panel and will leak if the panel
    -- is removed without an explicit teardown.
    if IsValid(self.Preview) then self.Preview:Remove() end

    gui.EnableScreenClicker(false)
end

function PANEL:Build()
    self.NameInput = vgui.Create("Greyline.CC.NameInput", self)
    self.NameInput.OnValueChanged = function() end

    -- Slider bounds come from the shared appearance spec, so the UI can never
    -- offer a value the server would reject.
    local appearance = Greyline.Character.Appearance

    self.HairSlider = vgui.Create("Greyline.CC.Slider", self)
    self.HairSlider:Setup("HAIR COLOR", appearance.hair.min, appearance.hair.max, 0, function(v)
        self.Hair = v
        if IsValid(self.Preview) then self.Preview:SetBodygroup(appearance.hair.bodygroup, v) end
    end)

    self.EyeSlider = vgui.Create("Greyline.CC.Slider", self)
    self.EyeSlider:Setup("EYE COLOR", appearance.eyes.min, appearance.eyes.max, 0, function(v)
        self.Eyes = v
        if IsValid(self.Preview) then self.Preview:SetBodygroup(appearance.eyes.bodygroup, v) end
    end)
end

-- Layout is driven by the animation, not by PerformLayout alone: `slide` is the
-- current horizontal offset of the whole right-hand column, so the controls
-- travel with the painted content instead of snapping into place.
function PANEL:LayoutControls(slide, panelAlpha)
    local w, h = self:GetWide(), self:GetTall()
    local rightX = w * 0.55
    local pad = math.max(42, w * 0.045)
    local x = rightX + pad + (slide or 0)
    local cw = w - x - pad
    local y = h * 0.25
    local a = math.Clamp((panelAlpha or 1) * 255, 0, 255)

    self.NameInput:SetPos(x, y + 84)
    self.NameInput:SetSize(cw, 72)
    self.NameInput:SetAlpha(a)

    self.HairSlider:SetPos(x, y + 230)
    self.HairSlider:SetSize(cw, 42)
    self.HairSlider:SetAlpha(a)

    self.EyeSlider:SetPos(x, y + 292)
    self.EyeSlider:SetSize(cw, 42)
    self.EyeSlider:SetAlpha(a)
end

function PANEL:PerformLayout()
    self:LayoutControls(0, 1)
end

function PANEL:CreatePreview()
    if IsValid(self.Preview) then self.Preview:Remove() end

    local entry = characterModels()[self.ModelIndex]
    if not entry then return end

    self.Preview = ClientsideModel(entry.model, RENDERGROUP_OPAQUE)
    self.Preview:SetNoDraw(true)   -- drawn manually inside cam.Start3D
    self.Preview:SetSkin(0)
    self.Preview:SetBodygroup(Greyline.Character.Appearance.hair.bodygroup, self.Hair)
    self.Preview:SetBodygroup(Greyline.Character.Appearance.eyes.bodygroup, self.Eyes)
end

-- Model changes are queued rather than applied immediately: the swap happens at
-- the midpoint of a fade-out/fade-in so the entity is only ever rebuilt while
-- it is invisible.
function PANEL:CycleModel(dir)
    if self.ModelSwap or self.Submitting then return end
    if #characterModels() == 0 then return end

    Greyline.UI.PlaySound("tick")

    self.ModelSwap = {
        nextIndex = ((self.ModelIndex - 1 + dir) % #characterModels()) + 1,
        started = CurTime(),
        swapped = false
    }
end

function PANEL:OnKeyCodePressed(key)
    if key == KEY_ESCAPE then return true end
end

function PANEL:OnMousePressed(code)
    if code ~= MOUSE_LEFT then return end

    local mx, my = self:LocalCursorPos()
    local w, h = self:GetWide(), self:GetTall()
    local leftW = w * 0.55

    if mx < leftW then
        local ay = h * 0.5

        if mx >= leftW * 0.16 and mx <= leftW * 0.16 + 42 and my >= ay - 21 and my <= ay + 21 then
            return self:CycleModel(-1)
        end

        if mx >= leftW * 0.84 - 42 and mx <= leftW * 0.84 and my >= ay - 21 and my <= ay + 21 then
            return self:CycleModel(1)
        end

        self.DraggingModel = true
        self.DragStartX = mx
        self.DragStartYaw = self.TargetYaw
        self:MouseCapture(true)
    else
        local bx, by, bw, bh = self:GetButtonBounds()

        if mx >= bx and mx <= bx + bw and my >= by and my <= by + bh
            and self:IsNameValid() and not self.Submitting then
            self:Submit()
        end
    end
end

function PANEL:OnMouseReleased(code)
    if code ~= MOUSE_LEFT then return end

    self.DraggingModel = false
    self.LastDrag = CurTime()
    self:MouseCapture(false)
end

function PANEL:Think()
    local ft = FrameTime()
    local elapsed = CurTime() - self.StartTime
    local rightA = ease((elapsed - 0.5) / 0.5) * (1 - self.RightExit)
    local mx, my = self:LocalCursorPos()
    local bx, by, bw, bh = self:GetButtonBounds()
    local overButton = mx >= bx and mx <= bx + bw and my >= by and my <= by + bh and self:IsNameValid()

    self:LayoutControls(20 * (1 - rightA), rightA)

    self.ButtonHover = Lerp(ft * 8, self.ButtonHover, overButton and 1 or 0)
    self.ButtonFlash = math.Approach(self.ButtonFlash, 0, ft * 90)

    -- Drag to rotate; idle for two seconds and it resumes a slow turntable.
    if self.DraggingModel then
        self.TargetYaw = self.DragStartYaw + (mx - self.DragStartX) * 0.55
    elseif CurTime() - self.LastDrag > 2 then
        self.TargetYaw = self.TargetYaw + 0.4 * ft * 60
    end

    self.ModelYaw = Lerp(ft * 9, self.ModelYaw, self.TargetYaw)

    -- Model swap: 0.15s fade out, rebuild at the midpoint, 0.15s fade in.
    if self.ModelSwap then
        local t = CurTime() - self.ModelSwap.started

        if not self.ModelSwap.swapped and t >= 0.15 then
            self.ModelIndex = self.ModelSwap.nextIndex
            self:CreatePreview()
            self.ModelSwap.swapped = true
        end

        if t < 0.15 then
            self.ModelFade = 1 - t / 0.15
        else
            self.ModelFade = math.Clamp((t - 0.15) / 0.15, 0, 1)

            if t >= 0.3 then
                self.ModelSwap = nil
                self.ModelFade = 1
            end
        end
    end

    --[[
        Submit is a sequenced exit, not an instant send. The right column
        retracts, then the left column fades, and only when both have finished
        does the net message go out.

        The Sent guard matters: Think runs every frame and the exit state
        persists until the server replies, so without it the panel would
        transmit a creation request once per frame.
    ]]
    if self.Submitting then
        self.RightExit = math.Approach(self.RightExit, 1, ft / 0.4)

        if self.RightExit >= 1 then
            self.LeftExit = math.Approach(self.LeftExit, 1, ft / 0.35)
        end

        if self.LeftExit >= 1 and not self.Sent then
            self.Sent = true

            local entry = characterModels()[self.ModelIndex]
            if not entry then return end

            net.Start("greyline_character_create")
                net.WriteString(Greyline.Character.SanitizeName(self.NameInput:GetValue()))
                net.WriteString(entry.model)
                net.WriteUInt(self.Hair, 3)
                net.WriteUInt(self.Eyes, 2)
            net.SendToServer()
        end
    end
end

-- The same predicate the server will apply. One implementation, two callers.
function PANEL:IsNameValid()
    return Greyline.Character.IsValidName(self.NameInput:GetValue())
end

function PANEL:GetButtonBounds()
    local w, h = self:GetWide(), self:GetTall()
    local rightX = w * 0.55
    local pad = math.max(42, w * 0.045)
    local x = rightX + pad

    return x, h - math.max(82, h * 0.1), w - x - pad, 46
end

function PANEL:Submit()
    Greyline.UI.PlaySound("confirm")

    self.ButtonFlash = 30
    self.Submitting = true
end

function PANEL:DrawSection(text, x, y, w, a)
    draw.SimpleText(text, "Greyline.CC.Label", x, y,
        Color(235, 235, 235, 235 * a), TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)

    surface.SetDrawColor(ACCENT.r, ACCENT.g, ACCENT.b, 140 * a)
    surface.DrawRect(x + 82, y - 5, 3, 10)
end

--[[
    The preview is lit by hand rather than by the map.

    render.SuppressEngineLighting detaches the model from world lighting, then
    ResetModelLighting sets an almost-black ambient and two directional boxes
    are placed explicitly: a warm key from the front, a cool rim from the right.

    Without this the preview inherits whatever the player happens to be standing
    in -- a character created in a dark room would be an unreadable silhouette.
    Fixing the lighting makes the screen look identical for every player,
    everywhere on the map.
]]
function PANEL:DrawPreview(x, y, w, h, a)
    if not IsValid(self.Preview) then return end

    -- Stacked rounded boxes at falling alpha: a soft floor pool under the model.
    local glowY = y + h * 0.82
    for i = 18, 1, -1 do
        local f = i / 18
        draw.RoundedBox(999, x + w * 0.5 - 120 * f, glowY - 22 * f, 240 * f, 44 * f,
            Color(ACCENT.r, ACCENT.g, ACCENT.b, 30 * f * a))
    end

    self.Preview:SetAngles(Angle(0, self.ModelYaw, 0))
    self.Preview:SetPos(Vector(0, 0, 0))

    cam.Start3D(Vector(118, 0, 38), Angle(0, 180, 0), 46, x, y, w, h)
        render.SuppressEngineLighting(true)
        render.ResetModelLighting(0.02, 0.02, 0.025)
        render.SetModelLighting(BOX_FRONT, 1.0, 0.92, 0.72)  -- warm key
        render.SetModelLighting(BOX_RIGHT, 0.36, 0.45, 0.78) -- cool rim
        render.SetColorModulation(1, 1, 1)
        render.SetBlend(a)
            self.Preview:DrawModel()
        render.SetBlend(1)
        render.SuppressEngineLighting(false)
    cam.End3D()
end

--[[
    Staged entrance. Three elements share one clock (CurTime() - StartTime) with
    different offsets and durations:

        background   0.00s -> 0.60s
        left column  0.30s -> 0.80s
        right column 0.50s -> 1.00s

    Deriving all of them from elapsed time rather than chaining timers means the
    animation cannot desync, and a panel opened during a frame spike catches up
    to the correct position instead of playing back late.
]]
function PANEL:Paint(w, h)
    local elapsed = CurTime() - self.StartTime
    local bgA = ease(elapsed / 0.6)
    local leftA = ease((elapsed - 0.3) / 0.5) * (1 - self.LeftExit)
    local rightA = ease((elapsed - 0.5) / 0.5) * (1 - self.RightExit)
    local rightX = w * 0.55

    surface.SetDrawColor(0, 0, 0, 255 * bgA)
    surface.DrawRect(0, 0, w, h)

    local leftSlide = -20 * (1 - leftA)
    self:DrawPreview(leftSlide, h * 0.1, rightX, h * 0.78, leftA * self.ModelFade)

    local entry = characterModels()[self.ModelIndex]
    if not entry then return end

    draw.SimpleText(entry.label, "Greyline.CC.Subtitle", rightX * 0.5 + leftSlide, h * 0.89,
        Color(180, 180, 180, 210 * leftA), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)

    local mx, my = self:LocalCursorPos()
    local arrowY = h * 0.5
    local leftHover = mx >= rightX * 0.16 and mx <= rightX * 0.16 + 42 and my >= arrowY - 21 and my <= arrowY + 21
    local rightHover = mx >= rightX * 0.84 - 42 and mx <= rightX * 0.84 and my >= arrowY - 21 and my <= arrowY + 21

    draw.SimpleText("<", "Greyline.CC.Title", rightX * 0.16, arrowY,
        leftHover and Color(ACCENT.r, ACCENT.g, ACCENT.b, 240 * leftA)
                   or Color(255, 255, 255, 160 * leftA), TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
    draw.SimpleText(">", "Greyline.CC.Title", rightX * 0.84, arrowY,
        rightHover and Color(ACCENT.r, ACCENT.g, ACCENT.b, 240 * leftA)
                    or Color(255, 255, 255, 160 * leftA), TEXT_ALIGN_RIGHT, TEXT_ALIGN_CENTER)

    local pad = math.max(42, w * 0.045)
    local x = rightX + pad + 20 * (1 - rightA)
    local cw = w - (rightX + pad) - pad
    local y = h * 0.25

    draw.SimpleText("CHARACTER CREATION", "Greyline.CC.Subtitle", x, y,
        Color(150, 150, 150, 220 * rightA), TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)

    -- Section headers stagger again inside the right column.
    self:DrawSection("IDENTITY",   x, y + 54,  cw, rightA * ease((elapsed - 0.6) / 0.3))
    self:DrawSection("APPEARANCE", x, y + 198, cw, rightA * ease((elapsed - 0.8) / 0.3))

    -- Submit button. Validity is expressed as colour and contrast rather than a
    -- separate error label -- the button simply does not look pressable until
    -- the name passes.
    local bx, by, bw, bh = self:GetButtonBounds()
    local valid = self:IsNameValid()
    local accent = valid and self.ButtonHover or 0

    surface.SetDrawColor(ACCENT.r, ACCENT.g, ACCENT.b, (12 * accent + self.ButtonFlash) * rightA)
    surface.DrawRect(bx, by, bw, bh)

    if valid then
        surface.SetDrawColor(ACCENT.r, ACCENT.g, ACCENT.b, Lerp(accent, 40, 220) * rightA)
        draw.SimpleText("ENTER THE CITY", "Greyline.CC.Button", bx + bw * 0.5, by + bh * 0.5,
            Color(
                Lerp(accent, 255, ACCENT.r),
                Lerp(accent, 255, ACCENT.g),
                Lerp(accent, 255, ACCENT.b),
                Lerp(accent, 170, 240) * rightA
            ), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
    else
        surface.SetDrawColor(40, 40, 40, 255 * rightA)
        draw.SimpleText("ENTER THE CITY", "Greyline.CC.Button", bx + bw * 0.5, by + bh * 0.5,
            Color(60, 60, 60, 220 * rightA), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
    end

    surface.DrawOutlinedRect(bx, by, bw, bh, 1)

    drawVignette(w, h, 160 * bgA)

    if self.LeftExit > 0 then
        surface.SetDrawColor(0, 0, 0, 255 * self.LeftExit)
        surface.DrawRect(0, 0, w, h)
    end
end

vgui.Register("Greyline.CharacterCreation", PANEL, "EditablePanel")

-- ── Input containment ────────────────────────────────────────────────────────
--
-- MakePopup alone does not stop Escape reaching the engine, which would open
-- the game menu over the creation screen and let the player disconnect out of
-- a half-created character.

hook.Add("PlayerBindPress", "Greyline.Character.BlockEscape", function(_, bind)
    if Greyline.CharacterCreationOpen and (bind == "cancelselect" or bind == "togglemenu") then
        return true
    end
end)

-- ── Net ──────────────────────────────────────────────────────────────────────

net.Receive("greyline_opencharactercreation", function()
    if IsValid(Greyline.MainMenuPanel) then Greyline.MainMenuPanel:Remove() end
    if IsValid(Greyline.CharacterPanel) then Greyline.CharacterPanel:Remove() end

    Greyline.CharacterPanel = vgui.Create("Greyline.CharacterCreation")
end)

--[[
    Rejection handling.

    The panel has already played its exit animation by the time a rejection
    arrives, so a failure has to rewind it: clear Submitting, clear the Sent
    guard, and reset both exit progressions to zero. The player lands back on a
    fully interactive screen with their input intact and a specific reason,
    rather than on a frozen panel or a fresh empty form.
]]
net.Receive("greyline_character_created", function()
    local ok = net.ReadBool()
    local message = net.ReadString()

    if ok then
        if IsValid(Greyline.CharacterPanel) then Greyline.CharacterPanel:Remove() end
        return
    end

    if IsValid(Greyline.CharacterPanel) then
        Greyline.CharacterPanel.Submitting = false
        Greyline.CharacterPanel.Sent = false
        Greyline.CharacterPanel.RightExit = 0
        Greyline.CharacterPanel.LeftExit = 0
    end

    if message ~= "" then
        chat.AddText(ACCENT, "[GREYLINE] ", Color(220, 220, 220), message)
    end
end)
