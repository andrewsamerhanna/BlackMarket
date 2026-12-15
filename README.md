# Black Market

A WoW: Forever addon for trading directly with other players. List items for sale
or post what you want to buy. There's no deposit, no auction house cut and no
listing timer. Buyers find you on the board, whisper you, and you trade face to face
or by mail.

Version 0.9 beta covers direct trades. Craft requests (1.0) are in progress: post
a request for any crafted item or enchant and crafters bid a fee. Bot detection
(2.0) comes later.

## Community and support

Join the Black Market Discord: https://discord.gg/M84m4ZEEDc

- Report bugs in **#bug-reports**. Include the line from `/bm version` (addon
  version, realm and faction), and for sync problems the output of `/bm diag`.
- Beta builds are posted in **#beta-downloads**.

In game, the window's **About** tab shows the creator (KaleidoFuse), the GitHub
and Discord links and your bug report line, each in a box you can copy from.
`/bm discord` shows the invite in a copy box too.

## Install

The addon lives in this repo's root. Link it into the game's AddOns folder once
from an elevated Command Prompt:

```
mklink /J "D:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\BlackMarket" "D:\dev\black-market"
```

Then `/reload` or restart the game. Open the board with `/bm` or from the addon
compartment menu, if your client has one.

## Using it

The window works like the auction house.

- **Browse** shows every listing your client knows about. Search by item, seller or
  note. Switch between *For Sale* and *Requests* (see *Craft requests* below). Pick a category on the left
  (Weapons > One-Handed > Daggers, Armor > Leather > Chest, Trade Goods > Herb...) to
  narrow the list; a category opens to show its subcategories, with counts. Set a
  required *Level* range (the level to wear or use the item), and tick one or more
  rarities in the *Rarity* dropdown: ticking *Uncommon*, *Rare* and *Epic* shows
  items of those three only; *Any rarity* clears the ticks. Click
  *Price each* or *Age* to sort. *Contact* opens a
  whisper to the seller (or requester) with the item, quantity and price filled in.
- **Post**: drop an item on the slot or Shift-click it in your bags, then set the
  quantity (it starts at 1; *Max* fills in everything you have of it in your bags that isn't already
  listed) and the price per item, and click *Post listing*. You can't list more for sale
  than you hold in bags and bank across all your listings of that item: with 98 Light
  Leather and four stacks of 20 up, the fifth can be at most 18. On the right, *For sale now* lists everyone's
  current listings of that item, cheapest per item first, so you can compare. It shows how many you
  have in your bags and in your bank (as of your last bank visit) and the lowest price on the board. Items that can't be traded (Bind on Pickup,
  quest, account-bound) can't be posted at all, and soulbound items can't be listed
  for sale.
- **Delivery and materials**: below the listing type, a sale picks *Direct trades
  only* or *Direct or mail delivery*, and a request picks *Will provide mats* or *Mats
  not provided*. Other players see it when they hover the listing in Browse.
  Listings from older versions of the addon show neither (and count as direct trade only).
- **Auction house prices**: open the auction house, then click *Scan AH* at the bottom
  of the Black Market window (or type `/bm scan`). The game sends every auction at
  once; about 30 seconds later the addon has the lowest buyout per item for everything
  listed. From then on the Post tab fills the price with the auction house's lowest
  price when you pick an item, for sales and requests alike, and shows it beside the
  price boxes with how long ago the scan ran. If you type your own price it's left
  alone; *AH price* puts the scanned price back. Hovering *Scan AH* says
  when the last scan was. (The status line at the bottom shows only the sync state
  and how many Black Market players you've heard from in the last hour.) The game allows one full scan every 15 minutes (shared with
  other addons' full scans), and a full scan started by another addon, such as
  Auctionator's, is captured too.
- **Craft requests**: *Browse > Requests* lists every WoW Forever recipe on the left,
  by profession, then slot or kind, then recipe: *Leatherworking > Waist > Fine
  Leather Belt*, *Enchanting > Chest > Enchant Chest - Minor Stats*, *Alchemy >
  Potion > ...*. Each line shows how many open requests it has. The search box
  filters the recipes too, and *Only recipes with requests* shows just what people
  want made. *Rarity* and *Level* filter recipes by the item they make, and *Skill*
  (shown on Requests only) by the profession skill needed to craft them, so a
  crafter at 150 can enter 0-150. Enchants make no item, so rarity and level don't
  apply to them and they always show; *Skill* does. Pick a recipe to see its required skill, where the recipe comes from,
  each material with its auction house price and the total, what the mats cost
  altogether and what the item itself goes for on the AH (from your last *Scan AH*).
  To ask for it, set the quantity, the *Fee each*, whether you'll provide the mats
  or the crafter brings them, an optional note, and click *Post request*. With mats
  provided the fee starts empty; without, it starts at the item's AH price (or the
  mats cost). Leave the fee empty to take bids. Only things that can change hands are
  listed: recipes whose item binds on pickup are left out, since the item binds to
  whoever crafts it. Bind on Equip items, items that don't bind (potions, trade
  goods) and enchants stay. Enchants can't be traded, but an enchanter can enchant
  someone else's item in a trade window: the requester puts the item in the *Will not
  be traded* slot and the enchanter casts on it. So every Enchanting enchant that goes
  on gear is listed under its slot (Chest, Wrist, Back, Feet, Hands, One-Hand,
  Two-Hand, Off Hand, and Forever's Neck enchants). Engineering tinkers are left out,
  since only engineers can use them. The addon learns each item's binding from the game in
  the background the first time you open Requests (about a minute) and remembers it,
  so a few bind on pickup recipes may show until then. Below the recipe are the open
  requests for it (or for the whole profession or slot you picked).

  Crafters click *Bid* on a request, set their fee and click *Send bid*. That
  whispers the requester with the item (or enchant) linked and the fee, and puts the
  fee in front of them as an offer in *Negotiations > As Buyer*, where they *Accept*,
  *Decline* or *Counter*. The crafter follows it in *Negotiations > As Seller*. Every
  bid on a request shows under it, so the requester can compare them. Your own
  requests are in *My Listings > Requests*; *Edit* reopens the recipe with your
  request filled in, and *Filled* takes it down.

  **Lockboxes:** the last entry, *Lockpicking (Rogue) > Lockboxes*, lists the
  lockboxes a rogue can open for you, with the Lockpicking skill each needs (the
  Classic values, which Forever guides still list): Ornate Bronze (1), Small Locked
  Chest (1), Heavy Bronze (25), Iron (70), Sturdy Locked Chest (70), Strong Iron
  (125), Steel (175), Ironbound Locked Chest (175), Reinforced Steel, Mithril,
  Thorium and Eternium (225) and Reinforced Locked Chest (250). Pick one, set how
  many and your fee per box, and post; rogues bid the same way crafters do. You
  trade the box to the rogue, who opens it and trades it back.

  The Post tab is for selling now. Picking *I'm requesting it* there jumps to the
  item's recipe under Requests, if a profession makes it. Requests made with older
  versions can still be edited and cancelled from My Listings.
- **My Listings** has two views. *Selling* shows what you have for sale, *Requests*
  your requests. Each line shows how many of the item are in your bags and bank (red
  when you don't have enough; the bank count is from your last bank visit) and has
  four buttons:
  - *Sold* (*Filled* for requests) takes it off the market everywhere.
  - *Pending* holds it for a buyer. Other players see it greyed out as pending, and
    it goes back on sale by itself after 24 hours. *Release* ends the hold early.
  - *Edit* reopens it in the Post tab so you can change the quantity, price or note and
    relist it. The edit screen also has *Cancel listing*.
  - *Cancel* takes it down. Click it twice to confirm.

  When someone contacts you about a listing, it gets an *N asked* button that opens it
  in Negotiations. It turns yellow with a "!" while someone waits for your answer.
- **Negotiations** shows every deal in progress, with the same two views:
  - *As Seller*: each of your sales, with everyone who contacted you about it under it,
    plus other players' requests you contacted.
  - *As Buyer*: each of your requests, with everyone who offered to fill it, plus other
    players' sales you contacted.

  Each player's line shows their name coloured by status, the current price offer,
  the delivery arrangement, where the deal stands and when you last whispered each other.
  Click a line to work on it below:
  - *Delivery*: the player who made contact picks *Direct trade* or *Mail delivery*
    (mail only if the seller offers it), adds details such as where to meet or which
    character to mail, and clicks *Ask*. The lister sees the request and clicks
    *Accept* or *Decline*.
  - *Price*: either side can *Offer* a different price per item. The other side can
    *Accept*, *Decline* or *Counter* with their own price. An accepted offer shows as
    the agreed price on both sides. It doesn't change the listing's price for anyone else.
  - *Whisper* opens a whisper; *Remove from list* hides a finished deal.

  Requests and offers to a player who's offline are sent again once they're back
  online. A completed trade with the other player is noted automatically.

  **Mail delivery:** once you're the seller in a deal with mail delivery accepted,
  opening a mailbox pops up "Deliver X to Y by mail?". It warns that mail with items
  takes 1 hour to arrive and says whether Cash on Delivery is available. *Yes, fill in
  mail* switches to Send Mail and fills in To (the buyer), Subject and a Body with the
  trade details (item, quantity, price each and total, the agreed offer if any, the
  buyer's delivery details). Attach the items and press Send yourself. The deal is then
  marked *Mailed* on both sides. *Not now* skips it until you next open a mailbox; with
  several deliveries, the next one pops up after each.

  Contacts are picked up from whispers: anyone who whispers you a link to an item you
  have listed (which is what the *Contact* button sends) shows up under that listing,
  even if they don't have the addon. With several listings of one item, the price in
  the whisper picks the listing. Contacts are kept until the listing is gone.

### Protecting your listings

Listings follow what you actually hold, so nobody contacts you about something you
no longer have. When listed items leave your bags and bank and you're left with fewer
than you listed, the listing drops to what you have left, and is removed at zero.
List 105 Light Leather, use or vendor 26, and the listing shows 79. This covers
using, destroying, mailing, trading, auctioning and vendoring. Trading to a
player who contacted you about the listing always counts what you traded them as
sold, even if you had enough unlisted to cover it. Listings
never grow back by themselves: use *Edit* if you get more.

Losing items you didn't list changes nothing (hold 200, list 100, use 50: still 100).
Splitting a stack doesn't count. The bank counts as of your last visit.

You're warned first. A popup appears when you attach a listed item to mail, put it
in a trade window, or place it in an auction house sell slot, but only if it would
leave you with fewer than you listed: with 35 potions and 15 listed, mailing 20 is
quiet and mailing 21 warns that your listing drops to 14. It warns again each time
you put the item back in or change the amount. Tooltips on listed
items say they're listed, and while a vendor is open they warn that selling lowers
the listed quantity. A vendor sale can't be intercepted before it happens, so you also get a
chat warning when you open a vendor with listed items in your bags.

Only *for sale* listings are affected. Requests are left alone.

When a trade window opens with someone whose listing you contacted, the addon prints
what they listed so you can check the price.

Player names are coloured by status in Browse, the Post tab's *For sale now* list and
the contacts under your listings: **green** online, **orange** AFK, **red** offline.
Hover a row to see it in words, with when an offline player was last seen. Status
comes from Black Market's own sync traffic (plus a tiny "still here" message every
9 minutes from a player who has been quiet, and an AFK message when they go AFK or
come back), so it's accurate for players with the addon to within about 12 minutes.
For a contact without the addon, a whisper from them shows them online, the game's
AFK auto-reply shows AFK, and "No player named ... is currently playing" shows
offline; until one of those happens their name stays white.

A `*` after a seller's name means another player relayed the listing while the
seller was away. Relayed listings are almost always accurate, but confirm with the
seller before you pay.

The coin button on the minimap opens the board (right-click opens My Listings).
Drag it to move it around the minimap edge; its spot is saved per character.

### Slash commands

`/blackmarket` works anywhere `/bm` does.

| Command | What it does |
| --- | --- |
| `/bm` (or `/bm show`) | Opens or closes the Black Market window. |
| `/bm status` | Prints how many listings you have cached, from how many sellers and how many are yours, plus the sync state and how many other Black Market users you've heard from in the last hour. |
| `/bm sync` | Asks other players for updates right now instead of waiting for the next automatic sync. Use it if the board looks out of date. The *Sync* button at the bottom of the window does the same. |
| `/bm scan` | Scans the auction house for the lowest price of every item (the auction house must be open). Same as the *Scan AH* button. Allowed once every 15 minutes. |
| `/bm diag` | Prints sync diagnostics: your name as the addon sees it, the hidden channel's state and probe result, message backoff and queue, trial and guild status, recent peers and the last few messages received. Send this output when reporting a sync problem. |
| `/bm channel on\|off` | Turns the hidden sync channel on or off. Off means syncing only through your guild and whispers. Takes effect after `/reload`. |
| `/bm minimap` | Hides or shows the minimap button. |
| `/bm wipe` | Forgets every other player's listings stored on your computer. Your own listings are kept. The board fills back up as you sync with other players. |
| `/bm debug` | Turns debug messages in chat on or off. Only useful when tracking down a bug. |
| `/bm version` | Prints the addon version, your realm and faction on one line, and opens a box so you can copy it. Paste it into bug reports. |
| `/bm discord` | Opens a box with the Discord invite so you can copy it. |
| `/bm help` (or anything else) | Lists the commands in chat. |

## How sync works

WoW addons can't reach the internet, so clients share listings with each other.

- Every client joins a sync channel, `BlackMarketA` or `BlackMarketH` by faction.
  Addon messages never appear in chat, and the addon filters out the channel's
  join and leave notices. If that name is full or locked, it tries
  `...2` and `...3`.
- When you post or remove, your client sends that one listing on the channel.
- Each seller has a version counter. Every few minutes a client sends a 128-character
  digest of everything it holds. Anyone whose digest differs asks for just the
  sellers that changed, by whisper. That's how players who were offline catch up,
  and how listings stay visible after their seller logs off.
- Listings stay up indefinitely while the seller logs in at least once every 14
  days. If a seller doesn't log in for 14 days, other clients drop that seller's
  listings.
- If the server refuses addon messages on the channel, the addon backs off (60
  seconds, doubling to 15 minutes) and falls back to guild chat and whispers to
  players it has seen recently. It probes the channel again every 10 minutes.

WoW: Forever blocked addon messages on custom channels at launch and turned them
back on in Live Update 1. Channels still have a player cap and a per-channel message
limit, so the channel only carries small messages and bulk data goes by whisper.

### Wire format

Prefix `BlkMkt`. Each message is split into frames of at most 255 bytes:
`S<body>` for a single frame, or `F|M|L` plus a two-character id for multi-frame
messages. Bodies are `^`-separated and percent-escaped. Field 2 is the protocol
version. See the header of `Sync.lua` for the message types and `Store.lua` for
the listing fields. Unknown trailing fields and unknown listing kinds are kept and
relayed, so older clients can carry 1.0 craft requests.

## Known limits

- Anyone can relay a listing, so a relayed listing could be forged. The seller's own
  client corrects any forgery the next time they log in, and the UI marks relayed
  listings. Confirm with the seller before paying.
- A brand new player who isn't in a guild only syncs through the channel. If the
  channel is refused, they won't see listings until they hear from someone.
- Trial accounts can't send addon messages, so they can browse but not post.

## Recipe data

`RecipeData.lua` holds every WoW Forever recipe (about 2,460, all 12 professions)
as one compact line each: recipe spell, crafted item, required skill, where the
recipe comes from, enchant slot, materials and name. It's generated from
[LibProfessionDB](https://www.curseforge.com/wow/addons/libprofessiondb)'s Forever
data, which is built from the Forever client's own game files (build 1.60.1.70938).
LibProfessionDB is MIT licensed (`licenses/LibProfessionDB-LICENSE.txt`); Black Market
doesn't load the library, it only ships the generated file. Recipes that were never
in the game, unnamed placeholders and skill rank spells are left out. Slots come
from the game itself at run time (the crafted item's equip slot or item type), so
they match what the client calls them.

To refresh it after a Forever patch, get a newer LibProfessionDB and run:

```
lua5.1 tools/build_recipes.lua <path to the LibProfessionDB folder> > RecipeData.lua
```

The script reads the library's data files as text; it doesn't run them.

## Development

Plain Lua and FrameXML, no libraries, interface 16001.

`tests/sim.lua` runs several copies of the addon against a fake WoW API and network,
and checks that their caches converge (live posts, relay to newcomers, removals,
lost SavedVariables, channel refused, expiry, and a 30-player realm). Run it with Lua
5.1 from the repo root:

```
lua5.1 tests/sim.lua
```

It can't check the window or the real server's channel limits. Those need testing
in game.
