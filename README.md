# LazyPharm

Records a farming run for an area you choose. While it records, it keeps a rolling
tally of everything you gain and lose: gold, loot, skinning, mining, herbalism,
fishing, crafting, disenchant materials and consumables. When you stop, you get an
end-of-run report with totals and rates per active hour.

LazyPharm stands alone. Auctionator is optional and only adds AH values. LazyPharm
does not need LazyProphets or LazyXPBar.

First version, not yet verified in game.

## Recording

- `/lph` or `/lazypharm` shows the small session panel. Running it again does
  nothing else: it never starts, stops or resets a run. Closing the panel or the
  full report only hides it; recording continues.
- `/lph start [farm spot]` starts recording. Recording is off until you start it.
  The run stores the **Zone** and **Area** (subzone) you are in as separate
  fields, for example `Hyjal` and `Summit of Eternity`. If the game reports no
  subzone, the area is shown as `Unknown area` and recording still starts. The
  farm spot name is an optional extra label. `/lph spot <name>` renames it later
  and never changes the recorded Zone or Area.
- `/lph pause`, `/lph resume` and `/lph stop`. Time and flows while paused are left
  out. Resume takes a fresh look at your bags and wallet, so anything you did during
  the break is not counted. Stop freezes the final report and its prices.
- Starting again while a run is recording or paused does nothing. After a stop,
  `/lph start` begins a new run and moves the stopped one to history.
- After a `/reload` or a login, a recording run is paused at the last moment it was
  saved, so offline time never counts. Use `/lph resume` to continue.
- Walking into another subzone does not pause or rename the run. Each recorded
  gain, loss and event keeps the zone and area you were in at that moment, and
  the report lists the places you visited. Leaving the area does not pause
  recording.
- `/lph note <text>` and `/lph gank <text>` add incident notes.

## Session panel

The panel is a small window you can drag by its header. It remembers where you
put it and whether it was open. It shows:

- the state (Idle, Recording, Paused or Stopped) and the active time;
- **Est. net/h**, the same estimate as the full report, with the net total below
  it. A `*` marks an incomplete estimate; hover for what is missing;
- up to three materials by units acquired per hour, such as `Thick Leather 27/h`.
  Rates count what you looted, skinned, mined, gathered, fished or disenchanted,
  even if you used or sold it later. Purchases and transfers are not counted.
  Hover a material for stacks per hour and its sources. `+N more` lists the rest.

**Start** begins a run (**Resume** when paused) and is unavailable while
recording. **Stop** freezes the run and keeps the panel open with the final
figures. **Full report** opens the full report of the current run.

Completed runs are kept per character until you delete them. Use **< Older**,
**Newer >** and **Latest** in the full report, or `/lph history`. **Areas** (or
`/lph areas`) lists runs grouped by the Zone and Area where they started, with
each group's total active time and estimated net per hour. Repeated
`Hyjal / Summit of Eternity` runs share a group, other Hyjal areas get their own
groups, and an area with the same name in another zone stays separate. Click a
run to open its report. Looking at an old report never sends new loot to it.

LazyPharm never deletes runs on its own, because it cannot tell whether the
SQLite archive has copied them yet. `/lph status` shows how many runs and raw
events are saved. `/lph prune <keep>` deletes all but the newest `<keep>`
stopped runs from the game's saved data. Runs the archive already holds stay
there.

## What is counted

The inventory LazyPharm tracks is your carried bags plus your equipped items.
Moving items between bags, or equipping them, is not a gain or loss. Moving items
into or out of the bank, mail or a trade is a transfer, even when the bag count
settles after you close that window. Opening another window afterwards does not
change that; a change spread over two different windows is left unexplained.
Transfers are shown but do not count as farming.

- **Receipts** come from your own "You receive loot/item" and "You create" lines.
  Each line counts once. Other players' loot and items left in the loot window are
  not counted. If your bags go up and no line explains it within 3 seconds, the
  gain is counted under **Unknown source**. A line that arrives later takes over
  that gain and gives it a source, so the item is never counted twice. Likewise,
  if your bags show a loss that a late bag update later reverses, the loss is
  withdrawn. Totals always match what your bags actually show.
- **Source**: a loot window opened right after your own Skinning, Mining, Herb
  Gathering or Disenchant cast takes that source. Fishing loot counts as fishing,
  and items created while a profession window is open count as crafting for that
  profession. Other loot windows are ordinary loot. If the source can't be
  established, the item is counted under **Unknown source**, never guessed.
- **Use**: a potion, food or other item counts as used when you use it and then
  either your bags drop below the count before the use, or the item's own use
  spell succeeds. The spell matters when a loot of the same item lands at the
  same moment, so the count doesn't drop. Waiting, or a count that went up, is
  not proof: a failed use counts nothing, and a shortfall nothing explains stays
  **unexplained**. Charges that leave the item in place count nothing.
- **Other losses** at a merchant are vendor sales. Losses during crafting are craft
  inputs, and an item you deleted is destroyed. Any other change is left
  **unexplained** rather than called consumption.
- **Disenchanting** links the item you disenchanted to the materials you actually
  got. The input counts as found on this run only if a farmed copy could still
  be in your bags, in the order things happened. A farmed copy you sold before
  buying another is not it. When farmed and other copies are both held, the link
  is marked ambiguous, and the intact versus DE comparison is marked incomplete.
- **Gold** is split into coins looted, vendor sales, quest rewards, repairs,
  purchases, flights, training, mail and trade. Anything else is unclassified.
- **Deaths** count one per death. Dead and ghost time, including the corpse run,
  lasts until you are resurrected. A death counts as PvP only when the last damage
  came from a player or a player's pet, and as NPC only for creature damage.
  Anything else is unknown. Combat-log access is optional: if the client restricts
  it or cannot confirm permission, killer attribution stays unknown. Death counts
  and dead/ghost time still work without that access.

## Report

The full report shows the recording state, active time and the **estimated net
value** with its rate per hour. Session controls and history buttons sit on one
row; **Small panel** closes the report and shows the panel. Below them, two rows
of buttons choose the section. Hover a section button for its full name. Tables
too wide for the window, such as **Items**, scroll sideways with the bar under
the table. Hover a cut-off name to read it in full. The sections are:

1. **Overview**: farm spot, date, net value, actual wallet change, the estimated
   inventory change, yields by profession, deaths, coverage notes, and the rolling
   table (**Metric / + In / - Out / Net change / Net per hour**).
2. **Items**: every item with in, out and net; gained/hour; stacks/hour (from
   the item's real stack size, or `unknown`); valuation destination; AH and vendor
   unit prices; and its value contribution. Click a row to switch that item
   between AH and Vendor. LazyPharm remembers the choice. Hover a row for its
   sources and uses.
3. **Materials**: yields grouped by Skinning, Mining, Herbalism,
   Fishing, Disenchanting, Crafting, Ordinary loot and Unknown source.
4. **Disenchanting**: each observed disenchant, with its input, actual outputs and
   their values, and the modeled range next to them.
5. **Consumables**: opening, gained, used and current amounts, use per hour and the
   value used.
6. **Gold**: actual cash in and out by category.
7. **Intact vs DE**: selling the gear you found as it is, compared with
   disenchanting all eligible gear and selling the materials.
8. **Deaths**: deaths by cause, dead time and its share, notes, and net
   per hour alongside net per alive hour.

The sections overlap on purpose. Leather you skinned appears in both the item table
and the materials section. Do not add section totals together.

## Values

- **Estimated net value** = wallet change, minus mail and trade cash, plus the
  value of the net change in each item (gained minus used, transfers left out).
  The per-hour rate divides by all active recording time, including deaths, corpse
  runs, travel and vendor trips.
- Each copy is valued the same way when gained and when used. A
  potion you found and drank adds nothing. A potion you bought and drank costs only
  its purchase price. Repairs come out once. Selling an item swaps its value for the
  actual cash. Disenchanting swaps the item's value for the materials' value. Items
  you already had at the start are never revalued.
- **Prices are taken when you pick an item up.** Each receipt keeps the
  Auctionator quote, the AH cut setting, the vendor price and, for gear, the
  modeled DE value from that moment. Two pickups at 1g and 3g are worth 4g,
  whatever the quote or cut is later. A pickup with no AH quote stays unpriced
  and never borrows a later one. Uses and sales take the copies you gained
  during the run first, oldest first, at their own pickup values. Only stock you
  already had at the start, when you use more than you gained, takes the current
  quote. A stopped report keeps everything as it was.
- **AH or Vendor**: poor-quality items and bound items that sell to a vendor default
  to Vendor; everything else defaults to AH. AH values use Auctionator's last scan
  price at pickup less a **5% AH cut, which is an assumption** (`/lph fee <percent>` changes
  it). Vendor values use the item's sell-to-vendor price. A missing or bound AH price
  is shown as unpriced and never falls back to the vendor price. Quotes older than
  3 days (`/lph age <days>`) are marked stale.
- If an item has no price, the estimate is marked **incomplete**. Quantities and
  rates are always shown.
- Item values are estimates, not completed sales. The actual cash you received is
  shown separately.
- The disenchant model uses Classic reference brackets, which are **not verified on
  Forever**. Mutually exclusive outcomes are never added together. An expected value
  is shown only when the odds are known. Otherwise you get a low-to-high range.

## Session history in SQLite (optional)

`tools/lazypharm_sync.py` is a small companion program that runs outside the
game. It watches `LazyPharm.lua` in your SavedVariables folder and copies every
run's raw events and totals into a local SQLite database after each `/reload`
or logout. The database keeps runs that the addon has stopped keeping. The addon
works without it. See [tools/README.md](tools/README.md) for its paths,
commands, tables and backups. It is packaged separately as
`dist/LazyPharm-sync.zip`.

## Install

1. Download **LazyPharm.zip** from [Releases](https://github.com/catgoose/LazyPharm/releases).
   Development builds are also available from completed **Package and release**
   runs under [Actions](https://github.com/catgoose/LazyPharm/actions/workflows/release.yml).
2. Extract the addon ZIP into `World of Warcraft\_forever_\Interface\AddOns\`.
   You should end up with `AddOns\LazyPharm\LazyPharm.toc`.
3. Optionally install and enable **Auctionator** for AH values.
4. Start the game and check that LazyPharm is enabled in the AddOns list.

## Development

```bash
cd LazyPharm                  # or open a terminal at the standalone repository root
bash tests/check.sh           # syntax, TOC, unit, smoke and SQLite importer tests
bash build.sh                 # dist/LazyPharm.zip and dist/LazyPharm-sync.zip, verified
```

## Automated packages and releases

CI runs the Lua and SQLite checks and the same `build.sh` used for manual
packaging. Every push to `main`, pull request and manual workflow run produces
a downloadable build artifact containing:

- **LazyPharm.zip** — the addon package to install or upload to CurseForge.
- **LazyPharm-sync.zip** — the optional external SQLite companion.

To make a versioned release, update `## Version` in `LazyPharm.toc` and publish
the change. Open **Actions → Package and release → Run workflow**, select
`main`, leave **Publish a GitHub release using the TOC version** checked, and run
the workflow. CI tests and packages the addon, creates the matching tag (such as
`v0.1.0`) at that tested commit, and publishes both ZIPs on the Releases page.
Uncheck the option to build downloadable artifacts without publishing a release.
An existing version tag must point to the same commit; bump the TOC version
before publishing a newer build.

You can also create a matching tag in this public repository yourself.
Pushing the tag creates a GitHub release with both verified ZIPs attached.
Publishing a release through GitHub's website also builds and attaches the ZIPs.
The tag must match the TOC version; tags like `v0.2.0-beta.1` create prereleases.

The addon source is synchronized from `LazyPharm/` in the maintainer's
LazyAddons repository. Keep this workflow under that source folder too, so the
sync preserves it. Version tags are created in **catgoose/LazyPharm** after its
`main` branch receives the source update.
