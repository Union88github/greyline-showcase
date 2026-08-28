# Shared Core

`sv_core.lua` — 86 lines. The support layer both showcased server systems sit on
top of. It is not one of the three showcase systems; it is included because
without it the other folders would be reading against undefined globals.

## What it provides

**`Greyline.LogEvent(subsystem, ply, action, details)`**
Structured audit logging with a fixed field order:

```
[Greyline][Inventory][STEAM_0:1:12345][Jane Doe][inv_give] slot=3 item=bandage target=STEAM_0:0:6789
```

Every line is greppable by subsystem, by SteamID, or by action. On a live server
with a dozen concurrent players this is the difference between "someone duped an
item" and "here is the exact sequence of calls that did it."

**`Greyline.Security.AllowNetEvent(ply, key, maxHits, windowSeconds)`**
A fixed-window rate limiter keyed on `(SteamID, event name)`. Every net receiver
a client can trigger calls this first, before touching game state or the database.

## Why it is interesting

The limiter is deliberately *not* a token bucket or a sliding window. In this
threat model — a modified client spamming `net.SendToServer` in a loop — a fixed
window is sufficient, and it costs one table lookup and one integer compare per
call instead of maintaining a timestamp queue per player per event.

The window resets lazily, on the first call after expiry, so an idle player
consumes no CPU at all. Bucket cleanup is likewise deferred to `PlayerDisconnected`
rather than run on a repeating timer: the sweep is O(buckets) but fires once per
disconnect, which beats periodically scanning a table that is usually empty.

Both are examples of the same judgement call — pick the cheap mechanism that
actually covers the threat, rather than the sophisticated one that covers threats
this system does not face.

## Consumed by

- `../02-character-creation/` — rate limits character creation and menu-enter,
  logs every lifecycle transition
- `../03-inventory-system/` — logs use / drop / give and all admin item grants
