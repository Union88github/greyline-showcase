--[[
    Greyline :: Character (Server)

    Three things live here, and the interesting part is that they are one thing:

      1. A three-state player lifecycle  (menu -> creation -> playing)
      2. SQLite persistence with a runtime schema migration
      3. The authoritative validator for character creation

    The lifecycle is the spine. A player in Garry's Mod spawns into the world
    immediately and unconditionally -- there is no engine-level "not yet
    playing" state. Every roleplay gamemode has to invent one, and the usual
    invention is a pile of boolean flags (isInMenu, hasCharacter, isCreating)
    that inevitably drift out of sync and strand a player frozen in a wall.

    Greyline.PlayerState is that invention done as an actual state machine:
    one variable, one setter, and the physical consequences (freeze, nodraw,
    movetype) applied as a side effect of the transition rather than scattered
    across the call sites that trigger it.

    Dependencies: ../00-shared-core/sv_core.lua (LogEvent, Security)
                  sh_character.lua              (validation predicates)
                  sv_mainmenu.lua               (Greyline.MainMenu.Open)
]]

Greyline = Greyline or {}
Greyline.Character = Greyline.Character or {}
Greyline.PlayerState = Greyline.PlayerState or {}

util.AddNetworkString("greyline_opencharactercreation")
util.AddNetworkString("greyline_character_create")
util.AddNetworkString("greyline_character_created")

local DEFAULT_FACTION = "civilian"

-- ── SQL plumbing ─────────────────────────────────────────────────────────────
--
-- Every query in this module goes through one wrapper. sql.Query returns false
-- on failure and nil on "succeeded, no rows" -- two very different things that
-- are easy to conflate. Returning an explicit (result, ok) pair forces every
-- call site to distinguish them, and gives us one place to attach context to
-- the error log: subsystem, SteamID, and the logical operation that failed.

local function runCharacterQuery(operation, steamid, query)
    local result = sql.Query(query)

    if result == false then
        local sid = steamid or "unknown"
        print(string.format("[Greyline][Character][SQL][%s][%s] %s",
            sid, operation, sql.LastError() or "unknown error"))

        return nil, false
    end

    return result, true
end

runCharacterQuery("schema_init", "system", [[
    CREATE TABLE IF NOT EXISTS gl_characters (
        steamid    TEXT PRIMARY KEY,
        name       TEXT NOT NULL,
        model      TEXT NOT NULL,
        skin       INTEGER NOT NULL DEFAULT 0,
        bodygroups TEXT NOT NULL DEFAULT '{}',
        faction    TEXT NOT NULL DEFAULT ']] .. DEFAULT_FACTION .. [['
    )
]])

--[[
    Runtime schema migration.

    CREATE TABLE IF NOT EXISTS does nothing to a table that already exists, so
    a column added in a later version never appears on a server that has been
    running since before it was written. Rather than version-stamping the
    schema, this inspects the live table via PRAGMA and adds what is missing.

    Idempotent, safe to run on every boot, and it means a server operator can
    drop in a new build without a migration step.
]]
local function characterColumnExists(columnName)
    local columns = sql.Query("PRAGMA table_info(gl_characters)")
    if not istable(columns) then return false end

    for _, column in ipairs(columns) do
        if column.name == columnName then return true end
    end

    return false
end

if not characterColumnExists("faction") then
    runCharacterQuery("schema_add_faction", "system",
        "ALTER TABLE gl_characters ADD COLUMN faction TEXT NOT NULL DEFAULT '" .. DEFAULT_FACTION .. "'")
end

-- Bodygroups are a sparse integer map, stored as a JSON blob rather than a
-- column per bodygroup. Adding a new customisable bodygroup then costs nothing
-- at the schema level.
local function encodeBodygroups(bodygroups)
    return util.TableToJSON(bodygroups or {}) or "{}"
end

local function decodeBodygroups(raw)
    local decoded = util.JSONToTable(raw or "{}")
    if istable(decoded) then return decoded end

    return {}
end

local function normalizeCharacterFaction(data)
    data = data or {}
    data.faction = DEFAULT_FACTION

    return data
end

local function applyFactionState(ply, data)
    data = normalizeCharacterFaction(data or {})

    ply.GLFaction = data.faction or DEFAULT_FACTION
    ply:SetNWString("gl_faction", ply.GLFaction)
end

-- ── Player lifecycle state machine ───────────────────────────────────────────

Greyline.PlayerState.Menu     = "menu"
Greyline.PlayerState.Creation = "creation"
Greyline.PlayerState.Playing  = "playing"

function Greyline.PlayerState.Get(ply)
    return IsValid(ply) and ply.GLState or Greyline.PlayerState.Menu
end

--[[
    The only place player state changes, and the only place the physical
    consequences of that state are applied.

    Unknown states collapse to Menu rather than erroring: a held player is a
    recoverable bug, a player loose in the world in an undefined state is not.
    This is a deliberate fail-safe direction.
]]
function Greyline.PlayerState.Set(ply, state)
    if not IsValid(ply) then return end

    local states = Greyline.PlayerState
    local nextState = state or states.Menu

    if nextState ~= states.Menu and nextState ~= states.Creation and nextState ~= states.Playing then
        nextState = states.Menu
    end

    ply.GLState = nextState
    ply.GLNeedsCharacter = nextState == states.Creation
    ply.GLInMainMenu = nextState == states.Menu or nextState == states.Creation

    if nextState == states.Playing then
        ply:Freeze(false)
        ply:SetNoDraw(false)
        ply:SetMoveType(MOVETYPE_WALK)

        return
    end

    -- Held: frozen, invisible, and physically inert. All three matter --
    -- Freeze alone still leaves a visible, collidable body in the world.
    ply:Freeze(true)
    ply:SetNoDraw(true)
    ply:SetMoveType(MOVETYPE_NONE)
end

function Greyline.Character.HoldForMenu(ply, state)
    Greyline.PlayerState.Set(ply, state or Greyline.PlayerState.Menu)
end

function Greyline.Character.OpenCreation(ply)
    if not IsValid(ply) then return end

    Greyline.Character.HoldForMenu(ply, Greyline.PlayerState.Creation)
    Greyline.LogEvent("Character", ply, "open_creation")

    net.Start("greyline_opencharactercreation")
    net.Send(ply)
end

-- ── Applying a character to a player ─────────────────────────────────────────

function Greyline.Character.Apply(ply, data)
    if not IsValid(ply) or not data then return end

    normalizeCharacterFaction(data)

    ply.GLCharacter = data
    ply.GLHasCharacter = true
    applyFactionState(ply, data)

    ply:SetModel(data.model)
    ply:SetSkin(tonumber(data.skin) or 0)

    for id, value in pairs(data.bodygroups or {}) do
        ply:SetBodygroup(tonumber(id) or id, tonumber(value) or 0)
    end

    ply:SetupHands()
end

-- ── Load / save ──────────────────────────────────────────────────────────────

-- Every failure path in Load ends the same way: no character, held in the menu,
-- menu opened. Routing them through one function keeps that guarantee visible
-- instead of relying on four copies of the same three lines staying in step.
local function failToMenu(ply)
    ply.GLHasCharacter = false
    Greyline.Character.HoldForMenu(ply, Greyline.PlayerState.Menu)

    if Greyline.MainMenu and Greyline.MainMenu.Open then
        Greyline.MainMenu.Open(ply)
    end
end

function Greyline.Character.Load(ply)
    if not IsValid(ply) then return end

    local sid = ply:SteamID()
    local rows, ok = runCharacterQuery(
        "load_character",
        sid,
        "SELECT name, model, skin, bodygroups, faction FROM gl_characters WHERE steamid = "
            .. sql.SQLStr(sid) .. " LIMIT 1"
    )

    -- Query failed outright.
    if not ok then return failToMenu(ply) end

    -- No stored character: a first-time player.
    if not rows or not rows[1] then return failToMenu(ply) end

    local row = rows[1]
    local data = {
        name       = row.name,
        model      = row.model,
        skin       = tonumber(row.skin) or 0,
        bodygroups = decodeBodygroups(row.bodygroups),
        faction    = row.faction or DEFAULT_FACTION
    }

    normalizeCharacterFaction(data)

    -- Re-validate on the way *out* of the database, not just on the way in.
    -- A model can be removed from the whitelist between sessions; a row written
    -- by an older build may not satisfy today's rules. Trusting stored data
    -- because it was validated once is how a player ends up as an error model.
    if not Greyline.Character.IsValidName(data.name)
        or not Greyline.Character.IsValidModel(data.model) then
        return failToMenu(ply)
    end

    Greyline.Character.Apply(ply, data)
    Greyline.Character.HoldForMenu(ply, Greyline.PlayerState.Menu)
    Greyline.LogEvent("Character", ply, "load_existing_character")

    if Greyline.MainMenu and Greyline.MainMenu.Open then
        Greyline.MainMenu.Open(ply)
    end
end

function Greyline.Character.Save(ply, data)
    if not IsValid(ply) or not data then return false end

    local sid = ply:SteamID()
    normalizeCharacterFaction(data)

    local _, ok = runCharacterQuery("save_character", sid,
        "REPLACE INTO gl_characters (steamid, name, model, skin, bodygroups, faction) VALUES ("
            .. sql.SQLStr(sid) .. ", "
            .. sql.SQLStr(data.name) .. ", "
            .. sql.SQLStr(data.model) .. ", "
            .. sql.SQLStr(tonumber(data.skin) or 0) .. ", "
            .. sql.SQLStr(encodeBodygroups(data.bodygroups)) .. ", "
            .. sql.SQLStr(data.faction or DEFAULT_FACTION) .. ")")

    return ok
end

-- ── Creation request ─────────────────────────────────────────────────────────

local function sendCreated(ply, ok, message)
    net.Start("greyline_character_created")
        net.WriteBool(ok)
        net.WriteString(message or "")
    net.Send(ply)
end

--[[
    The authoritative validator.

    The client already sanitized this name and already clamped these sliders.
    None of that is trusted. Everything is re-derived here from the shared
    predicates in sh_character.lua, and every rejection returns a specific
    reason so the UI can tell the player what to fix rather than failing
    silently.

    Rate limited before any of it, because the cheapest request to serve is the
    one rejected before it reaches the database.
]]
net.Receive("greyline_character_create", function(_, ply)
    if not IsValid(ply) then return end

    local secCfg = Greyline.Config and Greyline.Config.Security or {}
    if not Greyline.Security.AllowNetEvent(
        ply,
        "character_create",
        secCfg.CharacterCreateBurstPerWindow or 2,
        secCfg.NetWindow or 1.0
    ) then
        Greyline.LogEvent("Security", ply, "rate_limited_character_create")
        return
    end

    local name  = Greyline.Character.SanitizeName(net.ReadString())
    local model = net.ReadString()
    local hair  = math.floor(net.ReadUInt(3) or 0)
    local eyes  = math.floor(net.ReadUInt(2) or 0)

    if not Greyline.Character.IsValidName(name) then
        return sendCreated(ply, false, "Name must be 3-32 letters, spaces, or hyphens.")
    end

    if not Greyline.Character.IsValidModel(model) then
        return sendCreated(ply, false, "Invalid model.")
    end

    if not Greyline.Character.IsValidAppearance("hair", hair)
        or not Greyline.Character.IsValidAppearance("eyes", eyes) then
        return sendCreated(ply, false, "Invalid appearance.")
    end

    local appearance = Greyline.Character.Appearance
    local data = {
        name    = name,
        model   = model,
        skin    = 0,
        faction = DEFAULT_FACTION,
        bodygroups = {
            [appearance.hair.bodygroup] = hair,
            [appearance.eyes.bodygroup] = eyes
        }
    }

    -- Persist before applying. If the write fails the player stays in creation
    -- with an actionable error, rather than walking around as a character that
    -- will not survive a reconnect.
    if not Greyline.Character.Save(ply, data) then
        return sendCreated(ply, false, "Failed to save character.")
    end

    Greyline.Character.Apply(ply, data)
    Greyline.PlayerState.Set(ply, Greyline.PlayerState.Playing)
    ply:Spawn()

    Greyline.LogEvent("Character", ply, "character_created", "name=" .. name)
    sendCreated(ply, true, "")
end)

-- ── Hooks ────────────────────────────────────────────────────────────────────

-- Deferred by one frame: at PlayerInitialSpawn the player entity exists but is
-- not yet fully networked, and SetModel/SetNoDraw applied here can be lost.
hook.Add("PlayerInitialSpawn", "Greyline.CharacterLoad", function(ply)
    timer.Simple(0, function()
        if IsValid(ply) then
            Greyline.Character.Load(ply)
        end
    end)
end)

--[[
    PlayerSpawn fires for every respawn, including deaths mid-session. Without
    this the engine would happily un-freeze and re-draw a player who is
    supposed to be held in the menu.

    Re-asserting the current state on every spawn makes the state machine
    authoritative over the engine, rather than something the engine can quietly
    undo. This single hook is what stops the classic "died while in the menu,
    now walking around as a T-pose" failure.
]]
hook.Add("PlayerSpawn", "Greyline.CharacterApplyOnSpawn", function(ply)
    local state = Greyline.PlayerState.Get(ply)

    if state ~= Greyline.PlayerState.Playing then
        Greyline.PlayerState.Set(ply, state)
        return
    end

    if ply.GLCharacter then
        Greyline.Character.Apply(ply, ply.GLCharacter)
    end
end)

hook.Add("PlayerDisconnected", "Greyline.CharacterSave", function(ply)
    if ply.GLCharacter then
        Greyline.Character.Save(ply, ply.GLCharacter)
    end
end)

-- ── Diagnostics ──────────────────────────────────────────────────────────────
--
-- Read-only. Dumps the full lifecycle state of a player in one line, which is
-- the first thing worth looking at for any "stuck in the menu" report.

concommand.Add("gl_char_inspect", function(ply, _, args)
    if IsValid(ply) and not ply:IsAdmin() then return end
    if Greyline.Config and Greyline.Config.Admin and Greyline.Config.Admin.EnableDebugCommands == false then return end

    local target = IsValid(ply) and ply or nil
    if args[1] and args[1] ~= "" then
        target = player.GetBySteamID(args[1]) or target
    end
    if not IsValid(target) then return end

    local data = target.GLCharacter or {}

    print(string.format(
        "[Greyline][Character] %s | state=%s | hasChar=%s | faction=%s | name=%s | model=%s | skin=%s | bodygroups=%s",
        target:SteamID(),
        tostring(Greyline.PlayerState.Get(target)),
        tostring(target.GLHasCharacter == true),
        tostring(data.faction or DEFAULT_FACTION),
        tostring(data.name or "nil"),
        tostring(data.model or "nil"),
        tostring(data.skin or "nil"),
        util.TableToJSON(data.bodygroups or {}) or "{}"
    ))
end)
