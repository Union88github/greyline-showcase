--[[
    Greyline :: Core Services (Server)

    Two cross-cutting concerns that every other server module depends on:

      Greyline.LogEvent(subsystem, ply, action, details)
          Structured, greppable audit logging. Every line carries the
          subsystem, SteamID, display name and action, so a production log
          can be filtered down to one player or one subsystem without
          bolting on a log framework.

      Greyline.Security.AllowNetEvent(ply, key, maxHits, windowSeconds)
          A fixed-window rate limiter keyed on (SteamID, event). Every net
          receiver that a client can trigger passes through this before it
          touches game state or the database.

    Design note: buckets are held in a plain table and swept on disconnect
    rather than on a timer. The sweep is O(buckets) but only runs once per
    disconnect, which is far cheaper than a periodic scan of a table that is
    empty most of the time.
]]

Greyline = Greyline or {}
Greyline.Security = Greyline.Security or {}

local rateBuckets = {}

local function now()
    return CurTime()
end

function Greyline.LogEvent(subsystem, ply, action, details)
    local cfg = Greyline.Config and Greyline.Config.Admin
    if cfg and cfg.LogEvents == false then return end

    local sid = IsValid(ply) and ply:SteamID() or "system"
    local name = IsValid(ply) and ply:Nick() or "system"
    local suffix = details and (" | " .. tostring(details)) or ""

    print(string.format("[Greyline][%s][%s][%s][%s]%s",
        subsystem or "Core", sid, name, action or "event", suffix))
end

--[[
    Fixed-window limiter.

    Returns true if the event is allowed and consumes one token, false if the
    caller has exceeded maxHits inside the current window. The window resets
    lazily on the first call after it expires, so an idle player costs nothing.
]]
function Greyline.Security.AllowNetEvent(ply, key, maxHits, windowSeconds)
    if not IsValid(ply) then return false end

    local sid = ply:SteamID()
    local bucketKey = sid .. "::" .. tostring(key)
    local bucket = rateBuckets[bucketKey]
    local t = now()
    local window = math.max(tonumber(windowSeconds) or 1, 0.1)
    local limit = math.max(math.floor(tonumber(maxHits) or 1), 1)

    if not bucket or t >= bucket.resetAt then
        rateBuckets[bucketKey] = {
            count = 1,
            resetAt = t + window
        }
        return true
    end

    if bucket.count >= limit then
        return false
    end

    bucket.count = bucket.count + 1
    return true
end

hook.Add("PlayerDisconnected", "Greyline.SecurityCleanup", function(ply)
    if not IsValid(ply) then return end

    local prefix = ply:SteamID() .. "::"
    for key in pairs(rateBuckets) do
        if string.StartWith(key, prefix) then
            rateBuckets[key] = nil
        end
    end
end)
