# LazyPharm

Shows your estimated gold per hour while you farm. Press **Start**, go wherever
you like, and press **Stop** when you are done. In between, LazyPharm keeps a
rolling estimate of the value you gained and spent: gold, mob loot, gathered and
fished items, crafted items, disenchant materials and the consumables you used.
It works with any professions or none, and needs no setup.

The figure is an estimate, not completed sales. When you stop, you get a report
with totals and rates per active hour.

LazyPharm stands alone. Auctionator is optional and only adds AH values. LazyPharm
does not need LazyProphets or LazyXPBar.

First version, not yet verified in game.

## Recording

- `/lph` or `/lazypharm` shows the session panel in the view you last chose
  (Mini or Normal), closing the report if it is open. Running it again does
  nothing else: it never starts, stops or resets a run. Closing the panel or the
  report only hides it; recording continues.
- `/lph config` or `/lph settings` opens the settings window (see
  [Settings](#settings)).
- `/lph start [name]` starts a session. Recording is off until you start it. A
  session runs from Start to Stop wherever you go: changing zones or subzones
  never splits, restarts or resets it. The name is optional; without one the
  session is labeled by its start date and time. `/lph name <name>` names it
  later.
- `/lph pause`, `/lph resume` and `/lph stop`. Time and flows while paused are left
  out. Resume takes a fresh look at your bags and wallet, so anything you did during
  the break is not counted. Stop freezes the final report and its prices.
- Starting again while a session is recording or paused does nothing. After a
  stop, `/lph start` begins a new session and moves the stopped one to history,
  even if you are still in the same place.
- After a `/reload` or a login, a recording run is paused at the last moment it was
  saved, so offline time never counts. Use `/lph resume` to continue.
- Each recorded gain, loss and event also keeps the zone and area you were in at
  that moment, and the report notes where the session started and how many
  places it visited. That is background detail only.
- `/lph note <text>` and `/lph gank <text>` add incident notes.

## Views

LazyPharm shows one of three views of the same session at a time, from
smallest to largest:

| View | - | + |
| --- | --- | --- |
| **Mini** | | Normal |
| **Normal** | Mini | Report |
| **Report** | Normal | |

The **+** and **-** buttons in a window's header step one view up or down; hover
one to see where it goes. Next to them, the gear opens [Settings](#settings) and
the X hides the window (Escape also closes the report). Hiding never stops
recording and never opens another view; `/lph` shows the panel again in its
last view. Changing view only changes what is shown: the run, its time, the
report's own section and history choice, and each window's saved position stay
as they are.

### Window size

Drag the grip in the bottom-right corner of Mini, Normal or the report to
resize it; the top-left corner stays put. Text keeps its size and the content
uses the room: wider windows give names and figures more width, a taller
Normal lists more items and a larger report shows more rows and
wider names and amounts before you need to scroll. Each view remembers its own size, saved when
you let go; the defaults are also the smallest sizes. Right-click the grip to
reset the shown view's size; its position, the run and the other views keep
theirs. A saved size larger than the screen is fitted to it without being
forgotten.

With the graph open, dragging the height changes Normal's item list; the
graph keeps its height below the list. Closing or reopening the graph keeps the
same list. Right-click resets Normal and the graph's height. Mini's graph is a
fixed 80 units below Mini's own size: dragging changes Mini's body, closing the
graph returns Mini to that size, and right-click resets Mini without closing it.

## Session panel

Mini and Normal are the same small window, which you can drag by its header. It
remembers where you put it, whether it was open, its view, the pace trend
window and whether each view's graph is open.

- **Mini**, for watching while you farm: a status icon and the active time in
  the header, then two labelled figures: **Per hour**, the estimated net per
  hour (the session average), and the session's estimated **Net total**, side
  by side with each label above its amount. Each amount shows one coin: gold to one decimal from 1 gold (`48.6g`), else silver, else
  copper (`<1c` for a tiny estimate); an amount too wide for its column
  is shortened (`12.3M`) rather than cut. The status icon is a steady green dot
  while recording, amber pause bars when paused, a grey square
  when stopped and a hollow grey circle when idle; hover it for the state's
  name. Losses keep their minus sign and show in red, a `*` marks an incomplete
  estimate and a small `...` shows until there is any active time for a rate.
  Hover the figures for a short summary: session average, net total and the last
  10 minutes. Items are in Normal; price details are in the report. With no
  session the figures read `No session`; press **Start** to record.
  The session icons run the session without expanding (see below); hover one for
  its name and what it does. Click the figures, or **+**, to expand to Normal.
  Drag Mini by its header; dragging never expands it.
- **Normal**, described below, with the item list and the same session icons,
  a little larger. **-**
  returns to Mini and **+** opens the report of the current run.

Normal shows:

- Mini's header and figures: the status icon and active time, then **Per
  hour** and **Net total** side by side in the same compact coins. Hover the
  figures for the exact session average, net total and **Last 10m** (the net
  per hour over the last 10 minutes of active recording time, `n/a` for
  sessions recorded before this was tracked);
- **Items**, the main body: every item you acquired, by estimated value (five
  rows at the default size, more when Normal is taller), each pickup at the
  value it had when picked up. The list has no headings; each item is one
  line, read left to right, such as
  `[icon] Tender Wolf Meat x 3   3g/h`:
  - its icon, name and how many you acquired this run, including copies
    later used or sold;
  - at the right, the gold per hour the item contributed: the captured value
    of every copy acquired this run divided by the run's active time. Six
    gold of meat over two active hours shows `3g/h`. It is an estimated gross
    acquisition rate, not sale proceeds, current bag value or net profit; the
    header's per hour is the net figure. Each copy keeps the value captured at
    pickup, by the route LazyPharm chose then (vendor, AH at the full quote,
    or disenchant for an enchanter).
    The hover names the valuation source (**AH**, **Vendor** or
    **Disenchant**), or **Mixed** with each source's priced-copy count.
    Sources stay as recorded at pickup; later quotes, selling or using the
    item never change them. Valuation-source icons are not shown in the list.
  - behind the line, a bar. Its length is the item's share of the captured
    value of everything acquired this run, including items scrolled out of
    view: an item worth 60% of it fills 60% of the line; the hover shows the
    percent as **Loot value share**. Unpriced copies are left out of both the
    item and the whole, so while any item has unpriced copies the hover says
    **Share of known loot value**. An unpriced or zero-value item has no bar.
  - the bar's color runs from yellow to green. Yellow is the baseline, never
    a warning. A bar turns greener when the item makes a large part of the
    value, or when its copies are worth well above this run's average copy
    (fully green at four times it). The greener of the two applies, so a
    cheap material that makes most of the value stays green, and a rare
    valuable drop stands out too. Colors compare items within this run only;
    they do not say one farm is better than another.

  Later quotes or learning Disenchant never reprice earlier pickups. Any item
  counts, whatever its kind or quality: vendor trash, meat, cloth, reagents,
  consumables, gear, gathered or fished items, disenchant materials and things
  you created. Ranks and rates are gross: an item you used or sold later still
  counts as acquired.
  Purchases (vendor, AH or COD), mail, bank and trade are not counted. An item
  whose source LazyPharm could not establish still counts. An item with no
  price at pickup is listed after priced ones and shows `?`, never zero. When
  only some copies had a price, the amount uses those copies and a `*`
  marks it; the hover says how many copies were priced. Until the run has
  active time the amount shows the pending dots. Each item takes one
  line at every width. A long name is cut before its count. An amount too wide
  for its space is shortened to one coin, such as `12.3` gold for 12g 34s 56c, or `4.5k` gold.
  Compact amounts are rounded. Large counts shorten the same way (`x 123k`).
  A wider window gives the item room first, then shows more exact amounts.
  Hover an item for its full name, exact quantity, Items/h and exact Each,
  Total, Value/h, share and its source. Each is the value of one copy as
  captured at pickup; copies picked up at different prices are averaged by
  quantity (two at 1g and one at 4g show 2g each), called **Avg each** when
  pickups differ. Each and Total are rounded separately and only priced
  copies count, so Each times the count need not equal Total. Pricing details (unpriced items, stale or
  missing quotes) are in the report. When not every item fits,
  scroll the list with the mouse wheel or the bar at its right; a line such as
  `1-12 of 16` below it shows which ones are in view.

Mini and Normal have the same three session icons along the bottom, with the
same hover labels; they are only smaller on Mini. Clicking one never changes
the view or moves the panel.

- The first is **Start** (a play arrow) with no run or a stopped one, **Pause**
  (pause bars) while recording and **Resume** (play) while paused; pausing books
  any bag change that was still settling first.
- **Stop** (a square) freezes the run and keeps the panel open with the final
  figures. It is greyed out when there is no run to stop.
- **Clear** (circular arrows) saves the session to history and returns the
  panel to Idle, stopping a recording or paused run first. Nothing is deleted;
  the run stays in the report's **History** with its final figures. It is greyed out with no
  session. Recording stays off until you press **Start** again, which begins a
  new session.

### Pace trend and graph

Right of the session icons, both views show the **pace trend**, a window
button and a graph button.

- **Pace trend**: whether your recent estimated net per hour is rising or
  falling. With the window W (1, 5 or 10 minutes of active recording time) it
  compares the last W (from W ago up to now) with the W before it (from 2W ago
  up to, but not including, W ago), each as net per hour, and shows the change:
  a green up arrow with the signed amount (for example `+20g/h` when the
  previous window ran at 40g/h and the last at 60g/h), a red down arrow with
  the signed amount, or a grey dash with **flat** when the change is under
  1 silver/h. Improving from -30g/h to -10g/h points up. It is a change in
  copper per hour, never a percentage. The label is rounded (whole gold from
  1g/h, whole silver below); hover for the exact previous and current rates
  and the change. It needs two full windows (2, 10 or 20 recorded minutes)
  and shows `...` until then; **partial**, with no direction, when either
  window holds an unpriced flow (the hover marks that window with `*` and
  counts the unpriced items). Windows with no loot at all count as zero. It is not the session average (**Per hour**)
  and not a forecast: one rare drop can swing a short window.
- **Window button** (`1m`, `5m` or `10m`, 5m by default): click to cycle
  1m -> 5m -> 10m. Mini, Normal, the graph and the report's Overview all use
  it. Changing it only changes the view; nothing is recorded or repriced.
- **Graph button** (three bars): opens or closes the shown view's own graph,
  remembered separately for Mini and Normal; it never changes the view. On
  Mini it is a compact graph below the figures with only the time span, **Now**
  and the zero line; hover it for the figures. On Normal the drawer shows a
  line of the rolling net per hour of the selected window over the last 2W
  (left edge, midpoint and **Now** labelled), with a zero line and a blue line
  for the previous window's rate. The plot spans the list's full width; its
  scale (top, bottom and `0`) is drawn small over the plot's left edge. Its
  last point is the trend's current window. Each point uses the same full W of
  flows ending at that moment, so a pickup raises the line for W and then
  drops out of it again: that drop is
  the value **aging out**, not a loss. The line is not drawn (and the stretch
  is shaded yellow) where the window holds an unpriced flow, and grey where
  there is not yet a full window of recording behind it. Green and red marks
  show where gains and losses (cash spent, items used, sold or disenchanted)
  entered the window. Hovering either graph shows the same short snapshot: the
  window and point (such as `10m at -2m 00s`) with its rate, then one row per
  item and direction that moved during that whole window, its icon, name and
  signed quantity (`+3`, `-1`), and on the right the total value captured for
  those units (`+2g 40s`, `-35s`). A `*` after the total means some of the
  units have no captured value: the total counts the priced ones only. `?`
  means none of them has one. Cash counts in the rate but has no row, and
  value that aged out is not listed; **No item flow** means no item moved in
  that window. **Partial** marks a rate that counts known value only; up to
  eight item rows show, then how many more.

The trend and graph use the same accounting as everything else: values
captured at pickup, actual cash, transfers and AH escrow excluded, and a sold
or disenchanted item leaving at its pickup value as the cash or materials
arrive. LazyPharm keeps timed cash for the last 30 minutes of recording. Runs
recorded by an earlier version only kept 10 minutes of it, so their longer
windows need that time again; a stopped run without enough timed detail, or
shorter than two windows, shows **n/a**.

A figure that needs more recorded time shows `...`, the dots filling one by one
each second while recording and standing still while paused. A stopped run
that never got that time shows **n/a**. Missing prices are never shown this
way: they stay **Unpriced**, `?` or **Partial**.

Completed sessions are kept per character until you delete them. **History**
in the report (or `/lph history`) lists every session, newest first, with
its start time, name, active time, estimated total and gold per hour. Two
sessions in the same place stay separate. Click one to open its report, or step
through reports with the older and newer arrows and **Latest**. Looking at an old
report never sends new loot to it. The old `/lph areas` command opens the same
list.

LazyPharm never deletes runs on its own. `/lph status` shows how many runs and
raw events are saved. `/lph prune <keep>` permanently deletes all but the newest
`<keep>` stopped runs from the game's saved data.

## Settings

Open Settings with the gear in the panel's or the report's header, or
`/lph config` (also `/lph settings`). It works with no session, while recording
or paused, and while you look at an old report, and never changes a run.
Escape, the X or **Close** closes it.

**Pricing** is a draft that only **Apply prices** saves. If the field is not a
valid number, nothing is saved and the problem is shown next to it. Closing
without applying discards your edit, and reopening shows the saved value. A
field you have not edited never overwrites a change made meanwhile with
`/lph age`. AH values always use Auctionator's full quote; there is no AH cut
setting (see [Values](#values)).

- **Stale price after (days)**: Auctionator quotes older than this are marked
  stale. Zero and fractions are allowed. It does not scan the AH or refresh
  prices.
- **Pricing defaults** fills in 3 days; Apply prices saves it.
  It does not reset positions or recorded data.
- Changes apply to items you pick up from then on. Pickups already recorded keep
  the values they were given, and stopped reports never change. Stock you had
  before Start and then use is still valued at current prices (see
  [Values](#values)).

**Panel** actions apply immediately; closing Settings does not undo them.

- **Panel view**: Mini or Normal. A panel or report on screen switches to the
  chosen view; with neither on screen only the choice is saved.
- **Show panel** (in place of the report, if it is open) and **Hide panel**.
  Hiding never stops recording, and Settings stays open so you can show it
  again.
- **Reset panel position** and **Reset report position** move a window back to
  where it first appeared, even while it is hidden. Sizes are kept; right-click
  a window's corner grip to reset its size.

**Floating gold/hour gains** (off by default) also applies immediately. While
a session records, each new burst of loot, loot coins and skinned, mined,
picked or fished items shows briefly as a green number above your character,
such as `+6g/h`, even with every LazyPharm window hidden. It appears when the
loot is actually booked, not when a mob dies, so an empty or unlooted kill
shows nothing.

- The number is what that burst adds to the session's gold per hour at that
  moment: its value * 3600 / active seconds, the same active time as the
  panel. 1g at 10 minutes shows `+6g/h`; at two hours, `+50s/h`. With no active
  time yet it shows the amount without `/h`.
- Items count at the value captured at pickup, like the report. An unpriced
  item adds nothing: a burst with some unpriced items shows its known part with
  `*`, and one with nothing priced shows no number.
- A loot window's items and coins are merged into one number (gains within
  about a quarter second, waiting at most 0.75s); duplicate messages and bag
  updates count once.
- It is an estimate of value gained, not cash from sales or a measured kill
  payout. Purchases, sales, mail, bank, trade, the AH, crafting, disenchanting
  and costs never show one; they still count in the session as usual.

**Status** shows whether Auctionator is available (recording and vendor values
work without it) and whether this character knows Disenchant, which decides if
future eligible pickups include disenchant value. Settings and panel layout
are account-wide; runs and history belong to each character.

## What is counted

The inventory LazyPharm tracks is your carried bags plus your equipped items.
Moving items between bags, or equipping them, is not a gain or loss. Moving items
into or out of the bank, personal mail or a trade is a transfer, even when the
bag count settles after you close that window. Opening another window
afterwards does not change that; a change spread over two different windows is left unexplained.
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
- **Auction house and mailbox.** Only what actually changes your wallet and
  bags is booked; a post, bid or buy call (from the Blizzard UI, Auctionator or
  any addon) only says what the change that follows was. Looking at the inbox
  books nothing; taking from a mail does, and the mail's invoice says what it is:
  - **Buying**: the AH debit is an **AH purchase**. The item, collected from the
    mailbox (or put in your bags directly), is that purchase only when its
    invoice amount matches a debit recorded during the session and something
    more ties them: the same item, or a mail sent after the debit (dated from
    the mail's days left). An equal amount alone is not enough. Anything else
    arrives as owned stock (**AH delivery not matched to a payment this
    session**): neither income nor an invented cost, and the unmatched payment
    stays listed in the report. Items taken from a mail still count as that mail
    when they land in your bags after you close the mailbox.
  - **Selling**: the deposit is a cost. Posted items leave your bags as
    **Posted to AH** and stay counted as yours at their recorded value while
    listed. Collecting the sale's gold settles the listed copies once when a
    listing posted this session supports the invoice: same item, a price that
    fits the listing (or, without a recorded price, a mail sent after it). Their
    value is then replaced by the actual proceeds (already net of the AH cut,
    with the deposit back), and no cut is taken again. Several mails collected
    in one wallet update are split back into their own amounts. An expired or
    cancelled listing that comes back is restored to its copies, so it earns nothing; the
    lost deposit stays a cost. Proceeds the session's listings do not support
    (listings posted before the session, or an invoice that does not fit), and
    refunds of bids not recorded this session, are treated as your own stock
    turned into cash and left out of the estimate; the listing stays open.
    Outbid refunds of bids made during the session cancel the bid.
  - **COD** payments are purchases of the attached items. Gold and items from any
    other mail are personal transfers. Mails collected together are matched to
    one wallet update in the order you took them, however many there are.
    Mailbox gold that no mail you took explains is left out of the estimate
    and named in the coverage note, rather than guessed to be a sale or a
    transfer. An invoice or bag delivery is matched only by an item or a mail
    dated at or after the payment or listing; anything less certain stays
    unmatched and visible.
- **Gold** is split into coins looted, vendor sales, quest rewards, repairs,
  vendor purchases, AH purchases, deposits, sales and refunds, COD payments,
  flights, training, mail and trade. A wallet change just after you close a
  vendor, mailbox, AH, trade or trainer window still counts for it. Anything
  else is unclassified.
- **Deaths** count one per death. Dead and ghost time, including the corpse run,
  lasts until you are resurrected. A death counts as PvP only when the last damage
  came from a player or a player's pet, and as NPC only for creature damage.
  Anything else is unknown. Combat-log access is optional: if the client restricts
  it or cannot confirm permission, killer attribution stays unknown. Death counts
  and dead/ghost time still work without that access.

## Report

The report is the detailed view of one session: how it went, what came in and
went out, and where the result came from. **-** in the header returns to the
Normal panel.

- **Header**: the status icon of the session shown (as on Mini and Normal), its
  name and active time. Hover the name for its character, start time and
  place. An older session says **History** and its start date and time first.
- **Per hour** and **Net total** of that session, the same compact estimates
  as Mini and Normal. Hover them for the exact amounts and the last 10 minutes.
- The **Start/Pause/Resume**, **Stop** and **Clear** icons, as on Mini and
  Normal. They always act on the latest session and then show it, even when an
  older report is open; their hover says so. Clear saves the session to
  history; nothing is deleted.
- At the top right, the older and newer arrows and **Latest** step through
  sessions, and **History** lists them all. History works with no current
  session too, such as after Clear or a reload. An open older report stays on
  the same session when a newer one is saved.
- One strip of section buttons; hover one for its full name.

Each section is a plain list: a name on the left, amounts at the right in
gold, silver and copper coins. Losses are red with a minus sign, a `*` marks an
amount with unpriced parts and `?` an unknown one; an amount too wide for its
space is shortened. Hover a row for the details and exact amounts, and the
full text of anything cut short. Long lists scroll with the mouse wheel or the
bar at the right. The sections are:

1. **Overview**: actual wallet change, cash earned and spent, the estimated
   inventory change, active time, deaths, the last 10 minutes' rate, the pace
   trend for the selected window (hover for both windows), the intact versus
   disenchant comparison when you found gear, and **Coverage**: hover it for
   anything missing or left out (unpriced items, stale quotes, unexplained
   changes, AH listings, cash left out); click it to see the items with price
   issues. Below, the session's name, character, start and places.
2. **Items**: every item that moved this session, not only loot: what came in
   and went out (`+5 -2`), and its net estimated value contribution at the
   right. A small icon by the amount shows the route that value used (AH,
   Vendor, Disenchant, or a note for Mixed). Bought materials you used up,
   transfers and opening stock you used are listed too. Hover an item for its
   sources and removals, opening and current stock, rates, AH listings and
   sales, its gross acquired amount and value, and its AH and vendor prices
   with the quote's age. Normal's acquired value is gross; this list's amount
   is the item's net effect on the estimate.
3. **Sources**: the same receipts grouped by Skinning, Mining, Herbalism,
   Fishing, Disenchanting, Crafting, Ordinary loot and Unknown source, with the
   value from each source. They overlap Items; they are not extra income.
4. **Disenchant**: each observed disenchant: its input (found this run or
   opening stock) and the materials you actually got, with their values. The
   modeled range is shown greyed as **Reference**.
5. **Used**: items you used, how many and the value used; hover for opening,
   received and current amounts and the use rate.
6. **Gold**: actual cash in and out by category, then the totals: wallet
   change, transfers left out, cash earned and spent, AH listings and
   undelivered purchases, the estimated inventory change and net total.
7. **Compare**: selling the gear you found as it is, against disenchanting all
   eligible gear and selling the materials, with both ends of each range; then
   each gear item.
8. **Deaths**: deaths by cause (hover), dead time and its share, alive time,
   net per hour alongside net per alive hour, then each death and your notes.

Items filtered to price issues (from **Coverage**) show why under each item,
with **Show all** to return. The sections overlap on purpose. Leather you
skinned appears in both Items and Sources. Do not add section totals together.

## Values

- **Estimated net value** = wallet change, minus transfer cash (personal mail,
  trade and AH cash for activity outside the session), plus the value of the
  net change in each item (gained minus used; transfers, AH listings and
  returns left out). It is an estimate of what the session changed, not a
  realized-profit ledger and not your cash spending: the overview and **Gold**
  show **cash earned / spent** separately, so profession costs stay obvious.
  The per-hour rate divides by all active recording time, including deaths, corpse
  runs, travel and vendor trips.
- Each copy is valued the same way when gained and when used. A
  potion you found and drank adds nothing. A potion or material you bought and
  used costs only its purchase price: buying swaps cash for the item's value,
  and using it removes that value once. For example, mats bought for 100g and
  valued at 100g, crafted into an item valued at 125g, then vendored for 80g:
  the wallet reads -100g, -100g, -20g, and the estimate 0g, +25g, -20g.
  Crafting and disenchanting remove the inputs once and add the actual outputs
  once; a failed or interrupted craft costs nothing. Repairs come out once.
  Selling an item swaps its value for the actual cash. Disenchanting swaps the item's value for the materials' value. Items
  you already had at the start are never revalued.
- **Best value when you pick an item up.** Each pickup is valued at the best of
  selling it to a vendor or its Auctionator quote. If this
  character knows Disenchant (has Enchanting), the quoted value of the expected
  disenchant materials is a third choice; otherwise only vendor and AH are
  compared. Only one choice counts; they are never added. A higher vendor or AH
  value still wins for an enchanter. Herbs, ore and other non-gear items have no
  disenchant value, and bound items cannot be sold on the AH. There is no
  setting: each pickup checks the character at that moment.
- **Learning or dropping Enchanting** affects items you pick up from then on,
  not items already counted. Materials you actually get from disenchanting
  always count, whatever the character's professions.
- **Disenchant values** use the expected value when the odds are known (one
  shard from a blue item, for example). For most green items only a range is
  known, so the low end of the range is used and the item says so.
- **Prices are fixed when you pick an item up.** Each receipt keeps the chosen
  value together with the Auctionator quote, the vendor
  price and, for gear, the modeled DE value from that moment. Two pickups at 1g
  and 3g are worth 4g, whatever the quote or professions are later. Uses and
  sales take the copies you gained during the session first, oldest first, at
  their own pickup values. Stock you already had at the start, when you use
  more than you gained, is valued once, at its best vendor or AH value when it
  leaves, and is never repriced afterwards (sessions recorded before this
  version keep their old behavior of using the current quote). A stopped
  report keeps everything as it was.
- **Trades** with other players are shown as transfers; what you gave or got is
  not valued, and the coverage note says so.
- AH and disenchant-material values use Auctionator's last scan price in full:
  **no AH sale cut is deducted**, so they estimate what you gathered, not what a
  sale will pay. Earlier versions deducted an assumed 5% (or the cut you set);
  values already recorded that way, including stopped reports, keep it, so a
  session spanning the change can hold both. Actual sales still count the gold
  you receive, already net of the game's cut. Vendor values use the item's
  sell-to-vendor price. Quotes older than 3 days
  (Settings or `/lph age <days>`) are marked stale.
- **Missing prices**: a choice without data is skipped, never valued at zero.
  Without Auctionator, items are valued at their vendor price, and the report
  notes that an AH price might have been higher. An item with no usable price
  at all, such as a shard with no AH quote, leaves the estimate marked
  **incomplete**. Quantities and rates are always shown.
- Per-item AH/Vendor choices from earlier versions are retired: they only keep
  the values of sessions recorded before this version.
- Item values are estimates, not completed sales. The actual cash you received is
  shown separately.
- The disenchant model uses Classic reference brackets, which are **not verified on
  Forever**. Mutually exclusive outcomes are never added together. An expected value
  is shown only when the odds are known. Otherwise you get a low-to-high range.
  The **Intact vs DE** section stays a separate what-if: it compares selling all
  found gear intact with disenchanting it, whatever route each pickup chose.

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
bash tests/check.sh           # syntax, TOC, unit and smoke tests
bash build.sh                 # dist/LazyPharm.zip, verified
```

## Automated packages and releases

CI runs the Lua checks and the same `build.sh` used for manual packaging.
Every push to `main`, pull request and manual workflow run produces a
downloadable build artifact containing **LazyPharm.zip**, the addon package to
install or upload to CurseForge.

To make a versioned release, update `## Version` in `LazyPharm.toc` and publish
the change. Open **Actions → Package and release → Run workflow**, select
`main`, leave **Publish a GitHub release using the TOC version** checked, and run
the workflow. CI tests and packages the addon, creates the matching tag (such as
`v0.1.0`) at that tested commit, and publishes the ZIP on the Releases page.
Uncheck the option to build downloadable artifacts without publishing a release.
An existing version tag must point to the same commit; bump the TOC version
before publishing a newer build.

You can also create a matching tag in this public repository yourself.
Pushing the tag creates a GitHub release with the verified ZIP attached.
Publishing a release through GitHub's website also builds and attaches the ZIP.
The tag must match the TOC version; tags like `v0.2.0-beta.1` create prereleases.

### Automatic CurseForge uploads

The release workflow can upload the same **LazyPharm.zip** to CurseForge after
the GitHub release succeeds. Configure these in the **public LazyPharm repo**
under **Settings → Secrets and variables → Actions**:

- Secret `CURSEFORGE_API_TOKEN`: a publishing token from your CurseForge account.
- Variable `CURSEFORGE_PROJECT_ID`: the numeric ID of the LazyPharm project.
- Variable `CURSEFORGE_GAME_VERSION_IDS`: CurseForge's numeric game version IDs,
  comma-separated without spaces. Use the Forever versions supported by the
  addon; these are CurseForge IDs, not the TOC's Interface number.

The CurseForge job stays disabled until a project ID is configured. Once it is
configured, missing credentials or game version IDs fail the upload visibly.
Ordinary pushes, pull requests and manual build-only runs do not upload files.
Versioned releases upload automatically; CurseForge may process or review them
before they become publicly downloadable.

For an existing GitHub release, run **Package and release** on `main` and fill
**Upload an existing GitHub release to CurseForge instead**, for example
`v0.1.3`. This uploads that release's ZIP and skips building/publishing another
GitHub release. The publishing checkbox is ignored in this mode. Use this only
for a release not already uploaded to CurseForge. If an upload times out, check
the CurseForge dashboard before retrying, since it may have been accepted.

Uploads use the GitHub release notes as the changelog, verify the published
asset's SHA-256 digest, and classify alpha/beta tags accordingly. API tokens
belong in GitHub secrets, never the repository or addon package.

The addon source is synchronized from `LazyPharm/` in the maintainer's
LazyAddons repository. Keep this workflow under that source folder too, so the
sync preserves it. Version tags are created in **catgoose/LazyPharm** after its
`main` branch receives the source update.
