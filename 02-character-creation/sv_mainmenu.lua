--[[
    Greyline :: Main Menu (Server)

    The branch point of the onboarding flow. Small on purpose -- it holds one
    decision and delegates everything else.

    A player who presses ENTER either has a stored character or does not:

        no character  -> Character.OpenCreation  (state -> creation)
        has character -> state -> playing, Spawn

    The decision is made here, on the server, from server-side state. The client
    never tells the server which branch to take; it only reports that the button
    was pressed.

    Dependencies: ../00-shared-core/sv_core.lua (LogEvent, Security)
                  sv_character.lua              (PlayerState, OpenCreation)
]]

Greyline = Greyline or {}
Greyline.MainMenu = Greyline.MainMenu or {}

util.AddNetworkString("greyline_openmainmenu")
util.AddNetworkString("greyline_mainmenu_enter")

function Greyline.MainMenu.Open(ply)
    if not IsValid(ply) then return end

    net.Start("greyline_openmainmenu")
    net.Send(ply)
end

net.Receive("greyline_mainmenu_enter", function(_, ply)
    if not IsValid(ply) then return end

    local secCfg = Greyline.Config and Greyline.Config.Security or {}
    if not Greyline.Security.AllowNetEvent(
        ply,
        "mainmenu_enter",
        secCfg.MainMenuEnterBurstPerWindow or 4,
        secCfg.NetWindow or 1.0
    ) then
        Greyline.LogEvent("Security", ply, "rate_limited_mainmenu_enter")
        return
    end

    local state = Greyline.PlayerState and Greyline.PlayerState.Get(ply) or "menu"

    -- Two conditions route to creation, not one: no character at all, or a
    -- player who was already mid-creation and re-entered the menu. Without the
    -- second, a player who disconnected during creation would be spawned into
    -- the world with no character applied.
    if not ply.GLHasCharacter or state == Greyline.PlayerState.Creation then
        Greyline.Character.OpenCreation(ply)
        return
    end

    Greyline.PlayerState.Set(ply, Greyline.PlayerState.Playing)
    ply:Spawn()

    Greyline.LogEvent("MainMenu", ply, "enter_world")
end)
