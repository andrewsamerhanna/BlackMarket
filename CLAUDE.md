# Black Market

WoW: Forever addon: a player-to-player trade board synced between clients over a
hidden addon channel, with whisper and guild fallback. README.md covers design and the wire format.

## Roadmap
- v0.9 beta: direct trades (this code).
- v1.0: craft requests. Crafters bid a fee. Listing kind "craft", side "B", itemID = crafted item (0 for enchants), extra[2] = recipe spell id. Bids = whisper + Negotiations price offer. Old clients relay but don't show them.
- v2.0: bot detection (flag sellers posting impossible farm volumes). Subscribe to BM:On("LISTING_CHANGED").

## Files
Util (helpers), Core (DB, events, slash), Categories (Browse category tree; matches English subtype names), Store (cache + merge rules), Comm (transport),
Sync (gossip protocol), Inventory (bag/bank counts, warnings, shrinking listings to what you hold, soulbound checks), AHScan (full auction house scan: lowest buyout per unit, last scanned), Inquiries (who whispered about each own listing, from incoming whispers that link the item), Presence (online/AFK/offline name colours), Deliveries (deals we started with Contact; delivery requests V/W), Negotiations (joins Inquiries and Deliveries into seller/buyer views; price offers O), MailDelivery (mailbox popup that fills the Send Mail form for agreed mail deals), RecipeData (generated: every Forever recipe, see tools/build_recipes.lua), Recipes (recipe lookups, profession > slot > recipe tree, mats cost), UI (window), CraftUI (Browse > Requests: recipe browser, post request, bid), Minimap (draggable minimap button).

## Rules
- Plain Lua + FrameXML, no libraries, interface 16001.
- Andrew tests in game; you can't. When something needs an in-game check, stop and
  say exactly what to do and what to report back.
- Run `lua5.1 tests/sim.lua` after any change to Util, Store, Comm, Sync or Inventory.
- `lua5.1 tests/scale.lua [online] [minutes] [cap] [rate]` load-tests sync with hundreds of players on one realm (slow: 200 online takes ~15 min). Run it after changes to Comm or Sync timing.
- Breaking wire changes bump BM.PROTOCOL. Additive changes go in trailing fields.
- Small commits with clear messages, one per working step. Don't push.
