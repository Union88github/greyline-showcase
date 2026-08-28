# Inventory System

Four files, ~1,100 lines. Slot-and-weight inventory with SQLite persistence,
server-authoritative mutation, and an immediate-mode grid UI.

```
sh_items.lua       Item registry, faction access predicate   (shared)
sh_inventory.lua   Capacity limits, weight arithmetic        (shared)
sv_inventory.lua   Persistence, mutation, net receivers      (server)
cl_inventory.lua   Grid UI, detail pane, actions             (client)
```

## The invariant

**The client never sends inventory state. Only intent.**

Every message is `use slot 3`, `drop slot 7`, `move 2 → 9` — never "here is my
inventory." The server holds the only real copy and broadcasts it down after
every mutation. `cl_inventory.lua`'s `inventoryData` is a render cache and
nothing else.

A modified client can lie about which slot it wants to act on. Every one of
those lies is caught by a bounds check followed by a lookup that finds nothing:

```lua
local slot = net.ReadUInt(8)
if not slot or slot < 1 or slot > Greyline.Inventory.MaxSlots then return end

local data = inv[slot]
if not data then return end

local item = Greyline.Items[data.item_id]
if not item then return end
```

Note the third line: the item id comes from the *server's* copy of that slot,
never from the packet. There is no message in this system that lets a client
name an item.

## Persistence

**Row-per-slot, not a serialized blob.** A blob column would be a smaller schema
and a worse one — it cannot be queried ("how many bandages exist on this
server?"), it cannot be indexed, and a single corrupt byte destroys the whole
inventory instead of one slot. Row-per-slot costs a delete-and-reinsert on save
and buys inspectability.

**Delete-then-reinsert, not a differential update.** A diff needs a dirty set
maintained through every mutation path. For an inventory capped at 24 rows, the
full rewrite is cheaper to run and far cheaper to reason about — there is no
tracking state that can be wrong. The delete result is checked before any insert
runs; a failed delete followed by successful inserts would silently duplicate
the player's entire inventory.

**Rows are validated on the way out.** Item ids get removed from the registry,
capacity gets reduced between builds. An invalid row is logged and skipped, not
fatal — one bad row costs one item, aborting the load would cost everything.

**Autosave exists because disconnect is not a reliable save point.** A crash, a
timeout or a hard kill never fires `PlayerDisconnected`. A 5-minute periodic
save bounds worst-case data loss to one interval regardless of how the session
ends.

## The allocator

`Inventory.Add` runs five steps in a deliberate order:

1. **Registry lookup** — is this a real item?
2. **Faction access** — is this player allowed to hold it?
3. **Weight budget** — how many fit, given what is already carried?
4. **Stack topping** — fill partial stacks of the same item first
5. **Slot allocation** — spill the remainder into empty slots

**Step 3 clamps rather than rejects.** Asked for 10 bandages with room for 4,
the player gets 4 and the call reports success. Rejecting the whole request
because part of it does not fit is the more surprising behaviour, and it makes
"pick up everything in this container" fail in a way players read as a bug.

**Step 4 before step 5** is what stops an inventory filling with single-item
stacks of something that stacks to five.

**Two independent constraints.** `MaxSlots` and `MaxWeight` are not proxies for
each other — a player can be full by volume (24 light stacks) or full by mass
(three heavy items), and both are handled without either limit standing in for
the other.

## Player-to-player transfer

The ordering here is the whole design:

```lua
if not Greyline.Inventory.Add(target, data.item_id, data.quantity) then
    ply:ChatPrint("[GREYLINE] " .. target:Nick() .. " cannot receive that item.")
    return
end

Greyline.Inventory.Remove(ply, slot, data.quantity)
```

**Add on the recipient first; remove from the sender only if it succeeded.**
Remove-then-add destroys the item when the recipient is full or barred from
holding it. Add-then-remove can at worst leave the transfer un-completed, which
is recoverable. In a persistent game, item destruction is the failure mode that
generates support tickets.

Because the transfer routes through `Add`, it also re-runs `CanAccess` — a
faction-restricted item cannot be laundered through a second player.

The client picks the target (nearest player in front, within range) but the
server re-resolves the entity, re-checks that it is a valid other player, and
re-measures the distance. The client's idea of where anyone is standing is not
evidence.

## Effects as a dispatch table

Item use resolves through a table keyed by item id, with a per-item `OnUse`
override in the registry taking precedence:

```lua
local handler = item.OnUse or defaultUseHandlers[data.item_id]
if not handler then return end

local consumed = handler(ply, slot, data)
```

Adding a consumable never touches the net receiver. The private build had this
as an `if/elseif` chain inside the receiver, which meant every new item made the
security-critical path longer.

## The client UI

**Immediate mode, not a VGUI tree.** The grid is drawn in a single `Paint` pass
over one full-screen panel. For a grid whose contents change on every server
sync, rebuilding a panel hierarchy per update costs more than redrawing 24
rectangles.

**Geometry is computed once and shared.** `GetLayout`, `GetSlotRect` and
`GetActionButtons` are called by both the paint pass and the mouse handlers.
Duplicating layout maths in a click handler is exactly how a UI ends up with
buttons whose hitbox has drifted from where they are drawn — and the action
buttons here are variable-length (the USE row is omitted for unusable items), so
a fixed index offset would have been wrong from the start.

**Movement suppression uses `SetupMove`, not `Freeze`.** `Freeze` and
`SetWalkSpeed` are server-authoritative; calling them client-side affects only
local prediction and desyncs the moment the server disagrees. Zeroing the move
command every tick is the mechanism that actually works on the client, and it
needs no cleanup beyond removing the hook.

**Sorted filter results.** `pairs()` ordering is unspecified, so without an
explicit sort the grid would reshuffle itself on every sync.

## Changes from the private version

The private build had a handful of real defects in the client file, fixed here:

- **`util.AddNetworkString` was being called client-side.** It is a server-only
  function; on the client it errors and aborts the rest of the file, so the
  panel never registered. Removed.
- **`Lerp(0.5, Color(...), Color(...))`** appeared in several hover states.
  `Lerp` is numeric in Garry's Mod and does not blend colours. Replaced with an
  explicit per-channel `blend` helper.
- **`surface.GetTextSize(x)` used in single-value arithmetic** where height was
  intended — it returns width first. All call sites now destructure both.
- **`DrawBlur` is not a stock global.** Replaced with `Derma_DrawBackgroundBlur`.
- **`Panel:IsCursorOver(x, y, w, h)` was called throughout but never defined**
  and is not a stock method. Implemented against `LocalCursorPos`.
- **The GIVE button sent only a slot** while the server's receiver read a slot
  *and* a target entity index — a mismatched payload that could never work.
  Added a target picker, and widened the index from 8 to 16 bits (entity indices
  exceed 255).
- **`Inventory.Move` had no net message driving it.** Wired up as
  right-click-to-move, with the server deciding relocate / merge / swap.
- **The panel never requested a sync on open**, so it rendered a stale cache.
  Added `greyline_inv_request`.
- Item descriptions now word-wrap against the pane width instead of overflowing.
- Item world models replaced with placeholder paths.
- Admin surface trimmed to one read-only dump and one grant command.
