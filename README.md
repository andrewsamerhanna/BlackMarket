# Black Market

A WoW: Forever addon for trading directly with other players. List items for sale
or post what you want to buy. There's no deposit, no auction house cut and no
listing timer. Buyers find you on the board, whisper you, and you trade face to face
or by mail.

Version 0.9 beta covers direct trades. Craft requests (1.0) and bot detection (2.0)
come later, and the data model already leaves room for them.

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
  note. Switch between *For sale* and *Wanted*. Click *Price each* or *Age* to sort.
  *Contact* opens a whisper to the seller with the item, quantity and price already
  filled in.
- **Post**: drop an item on the slot or Shift-click it in your bags, then set the
  quantity and the price per item, and click *Post listing*. It shows how many you
  have and the lowest price on the board.
- **My Listings** shows what you have up, with how many of each item are in your bags
  and bank (red when you don't have enough). The bank count is from your last bank
  visit. Each listing has three buttons:
  - *Sold* takes it off the market everywhere.
  - *Pending* holds it for a buyer. Other players see it greyed out as pending, and
    it goes back on sale by itself after 24 hours. *Release* ends the hold early.
  - *Edit* reopens it in the Post tab so you can change the quantity, price or note and
    relist it.

### Protecting your listings

If a listed item leaves your inventory, its listing is cancelled automatically, so
nobody contacts you about something you no longer have. This applies when you:

- send it in the mail,
- complete a trade with it (if the other player is the one who contacted you about
  it, the listing is marked sold instead),
- post it on the auction house,
- sell it to a vendor.

You're warned first. A popup appears when you attach a listed item to mail, put it
in a trade window, or place it in an auction house sell slot. Tooltips on listed
items say they're listed, and while a vendor is open they warn that selling cancels
the listing. A vendor sale can't be intercepted before it happens, so you also get a
chat warning when you open a vendor with listed items in your bags.

Only *for sale* listings are affected. *Wanted* listings are left alone.

When a trade window opens with someone whose listing you contacted, the addon prints
what they listed so you can check the price.

Grey seller names mean another player relayed the listing while the seller was
offline. They're almost always accurate, but confirm with the seller before you
pay.

Slash commands: `/bm status`, `/bm sync`, `/bm channel on|off`, `/bm wipe`,
`/bm debug`.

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
