local _, ns = ...

-- The LazyPharm report, the largest step of the Mini / Normal / Report ladder.
-- A compact header shows the selected session: its status icon, name and
-- active time, Per hour and Net total, the latest session's icons and the
-- history navigation. One strip of section buttons chooses a list below it,
-- built once per refresh from one Report model and drawn through a small pool
-- of rows, so long lists scroll to their last entry. Closing the window only
-- hides it; recording continues.
local UI = {}
ns.UI = UI

local Money, Report, Valuation, Session = ns.Money, ns.Report, ns.Valuation, ns.Session

local frame, db
local A -- the panel's shared look (ns.Panel.Art), set at Init
local quietHide = false -- set only while a view change hides the report
local dirty = true
local viewed -- the history session shown, kept by identity while history grows

-- Window geometry in the frame's own units, so it holds at any UI scale. The
-- default size is also the smallest; a dragged size is saved in ui.size.
local FULL_W, FULL_H = ns.Store.SIZES.report.w, ns.Store.SIZES.report.h
local INSET = 14
local META_Y = -28 -- status icon, session name and time; navigation at the right
local FIG_Y, FIG_W = -52, 150 -- Per hour and Net total: labels over amounts
local ICON = 24 -- the latest session's icons, right of the figures
local TAB_Y, TAB_W, TAB_H, TAB_GAP = -90, 86, 20, 4 -- one strip of section buttons
local CONTENT_Y, BOTTOM = -116, 18 -- the list, clear of the corner grip
local SCROLL_W = 10
local ROW_H, SUB_H = 16, 13
local KIND_H = { head = 20, note = 15 }
local ICON_W, SRC_W, GAP = 18, 14, 6
local VAL_W, QTY_W = 96, 64
local VIEW_W = FULL_W - 2 * INSET
UI.LAYOUT = { width = FULL_W, height = FULL_H, view = VIEW_W, tabWidth = TAB_W, tabHeight = TAB_H }

local function main()
	return ns.Main
end

------------------------------------------------------------------------------
-- Formatting
------------------------------------------------------------------------------

local function signed(n)
	if n == nil then
		return "?"
	end
	if n > 0 then
		return "+" .. n
	end
	return tostring(n)
end

-- A rate or comparison that needs more recorded time: three dots, lit one
-- more at each tick while recording (the unlit ones keep the width), all lit
-- and still while paused. A stopped run never gets that time: "n/a".
local pendingPhase, phaseAt = 0, -math.huge
local function pending(R)
	local state = R and R.state
	if state == "recording" then
		local n = pendingPhase % 3 + 1
		return Money.Colorize(("."):rep(n), "unknown") .. (n < 3 and Money.Colorize(("."):rep(3 - n), "faint") or "")
	elseif state == "paused" then
		return Money.Colorize("...", "unknown")
	end
	return Money.Colorize("n/a", "unknown")
end

-- A nil rate has no active time yet: pending for R's run, "n/a" without one.
local function rate(x, signedRate, R)
	if x == nil then
		return pending(R)
	end
	local v = math.floor(x * 10 + (x >= 0 and 0.5 or -0.5)) / 10
	local s = (v == math.floor(v)) and ("%d"):format(v) or ("%.1f"):format(v)
	if signedRate and v > 0 then
		s = "+" .. s
	end
	return s
end

local function gold(v, signedValue)
	if v == nil then
		return Money.Colorize("?", "unknown")
	end
	return Money.Format(v, { sign = signedValue })
end

local function goldRate(v, R)
	if v == nil then
		return pending(R)
	end
	return Money.Format(v, { sign = true }) .. "/h"
end

local function itemText(row)
	local info = row.info
	return (info and info.link) or row.link or row.name
end

local function itemName(row)
	return (row.info and row.info.name) or row.name
end

-- Recent pace: net per hour over the last 10 minutes of active recording time.
local function recentText(R)
	local c = R.recent
	if c.unavailable then
		return Money.Colorize("n/a", "unknown")
	end
	return goldRate(c.perHour, R) .. (c.complete and "" or Money.Colorize("*", "risk"))
end

-- Pace trend: the change in estimated net per hour between the last W
-- seconds of active recording and the W before them (see Report.Trend).
local WINDOW_LABEL = { [60] = "1m", [300] = "5m", [600] = "10m" }
local function windowLabel(W)
	return WINDOW_LABEL[W] or ns.Duration(W)
end

local function trendWindow()
	return db and db.ui.panel and db.ui.panel.window or 300
end

-- A rate rounded for a narrow label: whole gold from 1g/h, whole silver below.
local function compactRate(v)
	local unit = math.abs(v) >= 10000 and 10000 or 100
	return Money.Format(Money.Round(v / unit) * unit, { sign = true }) .. "/h"
end

local TREND_TONE = { up = "gain", down = "loss" }

-- { state, short (narrow label), text (one line), tip (hover rows: each a
-- { label, value } pair or a muted note) }
local function trendText(R, W)
	local tr = Report.Trend(R, W)
	local L = windowLabel(W)
	local out = { state = tr.state }
	if tr.state == "unavailable" then
		out.short = Money.Colorize("n/a", "unknown")
		out.text = Money.Colorize("unavailable: " .. tr.reason, "unknown")
		out.tip = { { ("Pace (%s)"):format(L), out.short }, Money.Colorize("History unavailable", "unknown") }
	elseif tr.state == "warming" then
		out.short = pending(R)
		out.text = out.short
		out.pending = true
		out.tip = { { ("Pace (%s)"):format(L), out.short }, Money.Colorize(("Needs two %s windows"):format(L), "unknown") }
	else
		local cmp = ("previous %s %s, last %s %s"):format(L, goldRate(tr.prev.perHour), L, goldRate(tr.cur.perHour))
		local function windowRate(w)
			return goldRate(w.perHour) .. (w.complete and "" or Money.Colorize("*", "risk"))
		end
		local tip = {
			{ "Previous " .. L, windowRate(tr.prev) },
			{ "Current " .. L, windowRate(tr.cur) },
		}
		if tr.state == "partial" then
			local ids = {}
			for _, w in ipairs({ tr.prev, tr.cur }) do
				for _, id in ipairs(w.unpriced) do
					ids[id] = true
				end
			end
			local n = #ns.SortedKeys(ids)
			out.short = Money.Colorize("partial", "risk")
			out.text = Money.Colorize("partial", "risk") .. "  (" .. cmp .. ")"
			tip[3] = { "Change", Money.Colorize("Partial", "risk") }
			if n > 0 then
				tip[4] = { Money.Colorize("Prices", "risk"), Money.Colorize(n .. " unpriced", "risk") }
			end
		elseif tr.state == "flat" then
			out.short = Money.Colorize("flat", "unknown")
			out.text = "flat  (" .. cmp .. ")"
			tip[3] = { "Change", Money.Colorize(goldRate(tr.delta), "unknown") }
		else
			local tone = TREND_TONE[tr.state]
			out.short = Money.Colorize(compactRate(tr.delta), tone)
			out.text = Money.Colorize((tr.state == "up" and "up " or "down ") .. goldRate(tr.delta), tone) .. "  (" .. cmp .. ")"
			tip[3] = { "Change", Money.Colorize(goldRate(tr.delta), tone) }
		end
		out.tip = tip
	end
	return out
end

-- List amounts: the exact amount first, then shorter ones for fitText (see
-- the panel's moneyTexts). `o.sign` adds + to a gain, `o.suffix` follows the
-- amount (such as "/h") and `o.partial` marks a known subtotal with *. A loss
-- is in the loss color, a zero muted, an unknown amount "?".
local function amount(v, o)
	o = o or {}
	if v == nil then
		return { Money.Colorize("?", "unknown") }
	end
	local out = A.moneyTexts(v)
	local r = Money.Round(v)
	local mark = o.partial and Money.Colorize("*", "risk") or ""
	for i, t in ipairs(out) do
		t = t .. (o.suffix or "")
		if r < 0 then
			t = Money.Colorize(t, "loss")
		elseif r == 0 and v <= 0 then
			t = Money.Colorize(t, "unknown")
		elseif o.sign then
			t = "+" .. t
		end
		out[i] = t .. mark
	end
	return out
end

-- An hourly amount; pending for R's run before it has active time.
local function perHour(v, R, partial)
	if v == nil then
		return { pending(R) }
	end
	return amount(v, { sign = true, suffix = "/h", partial = partial })
end

-- Both ends of a range, each shortened alike; one amount when they round equal.
local function range(lo, hi, o)
	if lo == nil or hi == nil then
		return { Money.Colorize("?", "unknown") }
	end
	if Money.Round(lo) == Money.Round(hi) then
		return amount(lo, o)
	end
	local a, b = amount(lo, o), amount(hi, o)
	local out = {}
	for i = 1, math.max(#a, #b) do
		out[i] = a[math.min(i, #a)] .. " – " .. b[math.min(i, #b)]
	end
	return out
end

-- A quantity, shortened from 10000 (x 12k).
local function count(q, prefix)
	prefix = prefix or ""
	local out = { prefix .. q }
	if math.abs(q) >= 10000 then
		for _, n in ipairs(A.shortNumbers(math.abs(q))) do
			out[#out + 1] = prefix .. (q < 0 and "-" or "") .. n[1]
		end
	end
	return out
end

local function muted(t)
	return Money.Colorize(t, "unknown")
end

local function mutedAll(texts)
	for i, t in ipairs(texts) do
		texts[i] = muted(t)
	end
	return texts
end

local function when(t, fmt)
	return date and date(fmt, t) or tostring(t)
end

------------------------------------------------------------------------------
-- Section models: { lines = { entry ... }, cols = { qty, value, value2 } }.
-- An entry is one logical line: kind "head" (a short group label), "fact"
-- (a label and its amounts), "item", "note" (muted text), "session" or
-- "action"; with text, an icon (itemID or a state dot), qty, value and value2
-- (texts, most precise first), src (a valuation source icon), an optional sub
-- (one quieter second line) and tip (hover lines, or a function giving them).
-- `key` names the entry across refreshes, to keep the scroll position.
------------------------------------------------------------------------------

local COLS = { value = VAL_W }
local QTY_COLS = { qty = QTY_W, value = VAL_W }

local function add(lines, e)
	lines[#lines + 1] = e
	return e
end
local function head(lines, text, e)
	e = e or {}
	e.kind, e.text = "head", text
	return add(lines, e)
end
local function fact(lines, label, value, tip, e)
	e = e or {}
	e.kind, e.text, e.value, e.tip = "fact", label, value, tip
	return add(lines, e)
end
local function note(lines, text, tip)
	return add(lines, { kind = "note", text = text, tip = tip })
end

local OUT_LABEL = {
	["vendor-sale"] = "Vendor sale",
	consumed = "Used",
	["craft-input"] = "Crafting input",
	["de-input"] = "Disenchanted",
	["ah-post"] = "Posted to AH",
	["ah-sold"] = "AH sale collected",
	destroyed = "Destroyed",
	unclassified = "Unexplained",
}

-- Each nonzero part of t as an indented { label, count } hover row.
local function parts(tip, t, labels)
	for _, k in ipairs(ns.SortedKeys(t)) do
		if t[k] > 0 then
			tip[#tip + 1] = { "  " .. (labels and labels[k] or k), tostring(t[k]) }
		end
	end
end

-- The valuation source icon of the routes in t ({ [route] = amount }): one
-- route's icon, Mixed for several, none when nothing is recorded.
local function sourceIcon(t)
	local found
	for _, src in ipairs(A.SOURCES) do
		local v = t and t[src.route]
		if v and v ~= 0 then
			if found then
				return A.MIXED_ICON, "Mixed"
			end
			found = src
		end
	end
	return found and found.icon, found and found.name
end

-- An item's report hover: its flows, stock, rates and valuation in short
-- label/value rows. R gives the pending state of its rates.
local function itemTip(row, R)
	local tip = { itemText(row) }
	if row.inQty > 0 then
		tip[#tip + 1] = { "In", "+" .. row.inQty }
		parts(tip, row.inBy, Report.SOURCE_LABEL)
	end
	if row.outQty > 0 then
		tip[#tip + 1] = { "Out", "-" .. row.outQty }
		parts(tip, row.outBy, OUT_LABEL)
	end
	tip[#tip + 1] = { "Net", signed(row.net) }
	tip[#tip + 1] = { "Opening / now", ("%d / %d"):format(row.opening, row.current) }
	if row.paused ~= 0 then
		tip[#tip + 1] = { "Changed while paused", signed(row.paused) }
	end
	if row.listed > 0 or row.ahSold > 0 then
		tip[#tip + 1] = { "AH listed / sold", ("%d / %d"):format(row.listed, row.ahSold) }
	end
	tip[#tip + 1] = { "Gained/h", rate(row.gainedPerHour, nil, R) }
	tip[#tip + 1] = { "Used/h", rate(row.usedPerHour, nil, R) }
	tip[#tip + 1] = { "Net/h", rate(row.netPerHour, true, R) }
	tip[#tip + 1] = { "Stacks/h", row.stackSize and rate(row.stacksPerHour, nil, R) or muted("unknown") }
	if (row.acquiredQty or 0) > 0 then
		local unknown = row.acquiredUnknown or row.acquiredQty
		tip[#tip + 1] = { "Acquired (gross)", ("%d, %s"):format(row.acquiredQty, unknown < row.acquiredQty and gold(row.acquiredValue)
			.. (unknown > 0 and Money.Colorize("*", "risk") or "") or muted("unpriced")) }
	end
	tip[#tip + 1] = { "Net contribution", row.contribution and gold(row.contribution, true) or muted(row.valueReason or "unpriced") }
	tip[#tip + 1] = { "Valued at", (row.basis or "?") .. (row.valueReason and row.contribution and (", " .. row.valueReason) or "") }
	if row.ahUnit then
		tip[#tip + 1] = { "AH each", ("%s (%s, %s)"):format(gold(row.ahUnit), row.ahProvider or "?", ns.Prices.AgeText(row.ahAgeDays)) }
		if row.ahPartial then
			tip[#tip + 1] = { "No AH quote", ("%d unit(s)"):format(row.ahPartial) }
		end
	elseif row.ahReason then
		tip[#tip + 1] = { "AH", muted(row.ahReason) }
	end
	if row.vendorUnit then
		tip[#tip + 1] = { "Vendor each", gold(row.vendorUnit) }
	end
	if row.gap then
		tip[#tip + 1] = { "Not evaluated", row.gap .. " price missing" }
	end
	return tip
end

-- Why an item is listed among price issues: the problem, the chosen route and
-- value if there is one, quote age and the routes that could not be priced.
local function issueText(R, row)
	local why = R.coverage.why[row.itemID] or {}
	local out = {}
	if why.unpriced then
		out[#out + 1] = Money.Colorize("No usable value", "risk") .. (row.valueReason and (": " .. row.valueReason) or "")
	else
		out[#out + 1] = ("Valued at %s, %s"):format(row.basis or "?", gold(row.contribution, true))
	end
	if why.stale then
		out[#out + 1] = Money.Colorize(row.valueStatus == "unknown-age" and "quote age unknown" or "stale quote", "risk")
			.. (row.ahAgeDays and (" (" .. ns.Prices.AgeText(row.ahAgeDays) .. ")") or "")
	end
	if why.gap then
		local missing = {}
		for route in tostring(row.gap):gmatch("[^%s,+]+") do
			missing[#missing + 1] = route == "DE" and "DE material quotes missing" or (route == "AH" and "AH price missing" or (route .. " missing"))
		end
		out[#out + 1] = (row.vendorUnit and row.vendorUnit > 0 and not why.unpriced and "vendor value available; " or "") .. table.concat(missing, ", ")
	end
	return table.concat(out, "; ")
end

-- Coverage notes of R: each a short fact; empty when complete.
local function coverage(R)
	local c = R.coverage
	local out = {}
	if #c.unpriced > 0 then
		out[#out + 1] = { "Unpriced items", #c.unpriced .. (c.pending > 0 and (" (" .. c.pending .. " loading)") or "") }
	end
	if #c.stale > 0 then
		out[#out + 1] = { "Stale or undated quotes", tostring(#c.stale) }
	end
	if #c.gaps > 0 then
		out[#out + 1] = { "Valued without AH or DE", tostring(#c.gaps) }
	end
	if c.unknownIn > 0 then
		out[#out + 1] = { "Unknown source", c.unknownIn .. " unit(s)" }
	end
	if c.unclassifiedOut > 0 then
		out[#out + 1] = { "Unexplained removals", c.unclassifiedOut .. " unit(s)" }
	end
	if R.wallet.unclassifiedIn + R.wallet.unclassifiedOut > 0 then
		out[#out + 1] = { "Unclassified cash", gold(R.wallet.unclassifiedIn - R.wallet.unclassifiedOut, true) }
	end
	local ah = R.ah
	if ah.listed > 0 then
		out[#out + 1] = { "Listed on the AH (still owned)", ah.listed .. " unit(s)" }
	end
	if ah.pendingBuys > 0 then
		out[#out + 1] = { "AH paid, not delivered", ("%d (%s)"):format(ah.pendingBuys, gold(ah.pendingCash)) }
	end
	if ah.prior > 0 then
		out[#out + 1] = { "Earlier AH cash (excluded)", gold(ah.prior) }
	end
	if ah.unresolvedMail > 0 then
		out[#out + 1] = { "Unmatched mailbox cash (excluded)", gold(ah.unresolvedMail) }
	end
	if c.trade then
		out[#out + 1] = { "Trades", "shown, not valued" }
	end
	if not ns.Prices.Available() and not R.frozen then
		out[#out + 1] = { "Auctionator", "not loaded" }
	end
	return out
end

local sections = {}

function sections.overview(R)
	local lines = {}
	local w, sc, d = R.wallet, R.scenarios, R.deaths
	fact(lines, "Wallet change (actual)", amount(w.change, { sign = true }), function()
		return { "Wallet change (actual)", { "Change", gold(w.change, true) }, { "Transfers excluded from the estimate", gold(w.transfers, true) } }
	end, { key = "wallet" })
	fact(lines, "Cash earned", amount(w.earned), nil, { key = "earned" })
	fact(lines, "Cash spent", amount(w.spent > 0 and -w.spent or 0), nil, { key = "spent" })
	fact(lines, "Inventory change (est.)", amount(R.inventory, { sign = true, partial = not R.complete }), function()
		return { "Inventory change (est.)", { "Vendor route", gold(R.vendorPart, true) }, { "AH route", gold(R.ahPart, true) },
			{ "DE route", gold(R.dePart, true) }, { "Vendor cash received", gold(w.inBy["vendor-sale"] or 0) } }
	end, { key = "inventory" })
	fact(lines, "Active time", { ns.Duration(R.active) }, function()
		return { "Active time", { "Alive", ns.Duration(R.alive) }, { "Dead or ghost", ns.Duration(R.dead) } }
	end, { key = "active" })
	fact(lines, "Deaths", { tostring(d.count) }, function()
		return { "Deaths", { "PvP", tostring(d.pvp) }, { "NPC", tostring(d.npc) }, { "Unknown cause", tostring(d.unknown) }, { "Dead or ghost", ns.Duration(R.dead) } }
	end, { key = "deaths" })
	local rc = R.recent
	fact(lines, "Last 10m", { recentText(R) }, function()
		if rc.unavailable then
			return { "Last 10m", muted("Unavailable: " .. rc.unavailable) }
		end
		return { "Last 10m", { "Net", gold(rc.net, true) }, { "Over", ns.Duration(rc.span) }, { "Per hour", goldRate(rc.perHour, R) },
			not rc.complete and Money.Colorize("Incomplete: some flows unpriced", "risk") or nil }
	end, { key = "recent" })
	local W = trendWindow()
	local tt = trendText(R, W)
	fact(lines, ("Pace trend (%s)"):format(windowLabel(W)), { tt.short }, tt.tip, { key = "trend" })
	if #sc.gear > 0 then
		fact(lines, "Sell gear intact", amount(sc.intact, { sign = true, partial = sc.incomplete }), nil,
			{ key = "scenario", sub = "Disenchant eligible gear " .. Valuation.ProceedsText(sc.deMin, sc.deMax) })
	end
	local notes = coverage(R)
	local issues = #R.coverage.issues
	fact(lines, "Coverage", { #notes == 0 and muted("complete") or Money.Colorize(#notes .. (#notes == 1 and " note" or " notes"), "risk") }, function()
		local tip = { "Coverage" }
		for _, n in ipairs(notes) do
			tip[#tip + 1] = n
		end
		if #notes == 0 then
			tip[#tip + 1] = muted("Every flow is priced and explained")
		elseif issues > 0 then
			tip[#tip + 1] = muted("Click for the items with price issues")
		end
		return tip
	end, { key = "coverage", issues = issues > 0 or nil })
	local s = R.session
	head(lines, "Session", { key = "meta" })
	fact(lines, "Name", { s:Label() }, nil, { key = "name" })
	fact(lines, "Character", { s.character or "?" }, nil, { key = "character" })
	fact(lines, "Started", { when(s.startedAt, "%Y-%m-%d %H:%M") }, nil, { key = "started" })
	local first, last = s.locations and s.locations[1], s.locations and s.locations[#s.locations]
	if first then
		local function place(l)
			return (l.zone or "unknown zone") .. " / " .. (l.area or Session.UNKNOWN_AREA)
		end
		fact(lines, "Started in", { place(first) }, nil, { key = "from" })
		if #s.locations > 1 then
			fact(lines, "Places visited", { tostring(#s.locations) }, { "Places visited", { "Last", place(last) } }, { key = "places" })
		end
	end
	return { lines = lines, cols = { value = 200 } }
end

-- Every item with a flow this run, gains and removals alike: its signed
-- quantities and its signed net value contribution, with the route of that
-- contribution. A price-issue filter lists only those items, each with why.
function sections.items(R)
	local lines = {}
	local filter = UI.filter == "prices" and R.coverage.why or nil
	if filter then
		local n = #R.coverage.issues
		add(lines, {
			kind = "action",
			showAll = true,
			key = "showAll",
			text = Money.Colorize(n == 0 and "No price issues in this report" or ("%d item(s) with price issues"):format(n), "risk"),
			value = { Money.Colorize("Show all", "gain") },
		})
	end
	for _, row in ipairs(R.rows) do
		if not filter or filter[row.itemID] then
			local q
			if row.inQty > 0 and row.outQty > 0 then
				local i, o = count(row.inQty, "+"), count(-row.outQty)
				q = { i[1] .. " " .. o[1], i[#i] .. " " .. o[#o] }
			elseif row.inQty > 0 then
				q = count(row.inQty, "+")
			else
				q = count(-row.outQty)
			end
			local src = row.contribution and sourceIcon(row.parts)
			add(lines, {
				kind = "item",
				key = "item:" .. row.itemID,
				itemID = row.itemID,
				row = row,
				text = itemName(row),
				qty = q,
				value = amount(row.contribution, { sign = true }),
				src = src,
				sub = filter and issueText(R, row) or nil,
				tip = function()
					return itemTip(row, R)
				end,
			})
		end
	end
	if #R.rows == 0 then
		note(lines, "No items yet")
	end
	return { lines = lines, cols = QTY_COLS, names = { qty = "In / out", value = "Net contribution" } }
end

-- Receipts grouped by source: the same receipts as Items, not extra income.
function sections.materials(R)
	local lines = {}
	for _, g in ipairs(R.groups) do
		head(lines, ("%s · %d"):format(g.label, g.total), {
			key = "group:" .. g.source,
			tip = { g.label, { "Units", tostring(g.total) }, { "Items", tostring(#g.rows) }, muted("The same receipts as Items, grouped by source") },
		})
		for _, e in ipairs(g.rows) do
			local row = e.row
			local v = row.sourceValue and row.sourceValue[g.source]
			add(lines, {
				kind = "item",
				key = g.source .. ":" .. row.itemID,
				itemID = row.itemID,
				row = row,
				text = itemName(row),
				qty = count(e.qty),
				value = v and amount(v) or { muted("?") },
				tip = function()
					local tip = { itemText(row), { "From " .. g.label:lower(), tostring(e.qty) }, { "Per hour", rate(e.perHour, nil, R) },
						{ "Out (all sources)", tostring(row.outQty) }, { "Net (all sources)", signed(row.net) },
						{ "Value", v and gold(v) or muted(row.valueReason or "unpriced") } }
					if e.prof and next(e.prof) then
						tip[#tip + 1] = { "By profession", "" }
						parts(tip, e.prof)
					end
					return tip
				end,
			})
		end
	end
	if #R.groups == 0 then
		note(lines, "No items received yet")
	end
	return { lines = lines, cols = QTY_COLS, names = { qty = "Received", value = "Value" } }
end

-- Observed disenchants: input and actual outputs; the modeled range after
-- them, labeled Reference.
function sections.disenchant(R)
	local lines = {}
	local M = main()
	for _, t in ipairs(R.transforms) do
		local tr, inp = t.tr, t.tr.input
		head(lines, ("Disenchant #%d"):format(tr.id), {
			key = "de:" .. tr.id,
			value = { t.confidence == "linked" and muted("linked") or Money.Colorize(t.confidence, "risk") },
			tip = { ("Disenchant #%d"):format(tr.id), { "Confidence", t.confidence } },
		})
		if inp then
			local info = M.ItemInfo(inp.itemID, inp.link)
			local name = (info and info.name) or ("item:" .. inp.itemID)
			add(lines, {
				kind = "item",
				key = "de:" .. tr.id .. ":in",
				itemID = inp.itemID,
				text = name,
				qty = { muted(inp.found and "found" or "opening") },
				value = amount(t.inputValue),
				tip = { (info and info.link) or inp.link or name, { "Input", inp.found and "found this run" or "opening stock" },
					{ "Recorded value", gold(t.inputValue) }, inp.ambiguous and Money.Colorize("Found vs other copies ambiguous", "risk") or nil },
			})
		end
		for _, o in ipairs(t.outputs) do
			local info = M.ItemInfo(o.itemID)
			local name = (info and info.name) or ns.Rules.MaterialNames[o.itemID] or ("item:" .. o.itemID)
			add(lines, {
				kind = "item",
				key = "de:" .. tr.id .. ":" .. o.itemID,
				itemID = o.itemID,
				text = name,
				qty = count(o.qty, "+"),
				value = amount(o.value),
				tip = { (info and info.link) or name, { "Output", "x" .. o.qty }, { "Actual value", gold(o.value) } },
			})
		end
		if t.model and t.model.netMin then
			add(lines, {
				kind = "note",
				key = "de:" .. tr.id .. ":model",
				text = "Reference (modeled)",
				value = mutedAll(range(t.model.netMin, t.model.netMax)),
				tip = { "Reference (modeled)", { "Range", Valuation.ProceedsText(t.model.netMin, t.model.netMax) }, muted(ns.Rules.SOURCE_NOTE) },
			})
		end
	end
	if #R.transforms == 0 then
		note(lines, "No disenchants observed")
	end
	return { lines = lines, cols = QTY_COLS, names = { value = "Value" } }
end

-- Observed use: amount used and its value; stock and rates on hover.
function sections.consumables(R)
	local lines = {}
	for _, c in ipairs(R.consumables) do
		local row = c.row
		local v
		if c.spent then
			v = amount(c.spent)
		elseif c.used > 0 then
			v = { muted("?") }
		else
			v = { muted("-") }
		end
		add(lines, {
			kind = "item",
			key = "used:" .. row.itemID,
			itemID = row.itemID,
			row = row,
			text = itemName(row),
			qty = c.used > 0 and count(-c.used) or { muted("0") },
			value = v,
			tip = function()
				return { itemText(row), { "Opening", tostring(row.opening) }, { "In", signed(row.inQty) }, { "Used", tostring(c.used) },
					{ "Now", tostring(row.current) }, { "Used/h", rate(c.usePerHour, nil, R) },
					{ "Value used", c.spent and gold(c.spent) or (c.used > 0 and muted(row.valueReason or "unpriced") or "-") },
					muted("Counted only when a use is followed by the matching decrease") }
			end,
		})
	end
	if #R.consumables == 0 then
		note(lines, "Nothing used yet")
	end
	return { lines = lines, cols = QTY_COLS, names = { qty = "Used", value = "Value used" } }
end

local MONEY_LABEL = {
	loot = "Coins looted",
	["vendor-sale"] = "Vendor sales",
	quest = "Quest rewards",
	mail = "Mail (transfer)",
	["mail-unresolved"] = "Unmatched mailbox (excluded)",
	trade = "Trade (transfer)",
	repair = "Repairs",
	purchase = "Vendor purchases",
	["ah-purchase"] = "AH purchases and bids",
	["ah-deposit"] = "AH deposits",
	["ah-sale"] = "AH sales collected",
	["ah-refund"] = "AH outbid refunds",
	["ah-prior"] = "Earlier AH cash (excluded)",
	auction = "AH, unidentified",
	cod = "COD payments",
	travel = "Flight paths",
	training = "Training",
	unclassified = "Unclassified",
}
local MONEY_TIP = {
	["vendor-sale"] = "Actual cash",
	["mail-unresolved"] = "Mailbox cash not matched to a collected mail, left out",
	["ah-sale"] = "Net of the AH cut, deposit back",
	["ah-prior"] = "AH cash not linked to this session's listings or bids, not counted as earnings",
	mail = "A transfer, excluded from the estimate",
	trade = "A transfer, excluded from the estimate",
}

-- Actual cash in and out by category, then the totals that reconcile them
-- with the estimate.
function sections.gold(R)
	local lines = {}
	local w = R.wallet
	local function list(by, sign, title, total)
		head(lines, title, { key = title, value = amount(sign * total, { sign = sign > 0 }) })
		for _, k in ipairs(ns.SortedKeys(by)) do
			local label = MONEY_LABEL[k] or k
			fact(lines, label, amount(sign * by[k], { sign = sign > 0 }), MONEY_TIP[k] and { label, muted(MONEY_TIP[k]) } or nil, { key = title .. k })
		end
	end
	list(w.inBy, 1, "Cash in", w.inTotal)
	list(w.outBy, -1, "Cash out", w.outTotal)
	head(lines, "Totals", { key = "totals" })
	fact(lines, "Wallet change (actual)", amount(w.change, { sign = true }), nil, { key = "change" })
	fact(lines, "Transfers excluded", amount(w.transfers, { sign = true }), nil, { key = "transfers" })
	fact(lines, "Cash earned", amount(w.earned), { "Cash earned", muted("Transfers left out") }, { key = "earned" })
	fact(lines, "Cash spent", amount(w.spent > 0 and -w.spent or 0), { "Cash spent", muted("Transfers left out") }, { key = "spent" })
	if R.ah.listed > 0 or R.ah.sold > 0 or R.ah.pendingBuys > 0 then
		fact(lines, "AH listed / sold", { ("%d / %d"):format(R.ah.listed, R.ah.sold) }, { "AH listed / sold", muted("Listed copies stay owned at their recorded value") }, { key = "ah" })
		fact(lines, ("AH paid, not delivered (%d)"):format(R.ah.pendingBuys), amount(R.ah.pendingCash), nil, { key = "ahPending" })
	end
	fact(lines, "Inventory change (est.)", amount(R.inventory, { sign = true, partial = not R.complete }), nil, { key = "inventory" })
	fact(lines, "Net total (est.)", amount(R.net, { sign = true, partial = not R.complete }), {
		"Net total (est.)", { "Wallet change", gold(w.change, true) }, { "Transfers", gold(-w.transfers, true) }, { "Inventory", gold(R.inventory, true) },
		muted("Expenses count once, in the wallet change"), muted("A purchase swaps cash for an item valued at its best return"),
	}, { key = "net" })
	fact(lines, "Net per hour (est.)", perHour(R.netPerHour, R, not R.complete), nil, { key = "rate" })
	return { lines = lines, cols = { value = 160 } }
end

-- Sell intact versus disenchant eligible gear: what-ifs over the same farmed
-- gear, then each gear item with both routes.
function sections.scenarios(R)
	local sc = R.scenarios
	local lines = {}
	fact(lines, "Sell as found", amount(sc.intact, { sign = true }), nil, { key = "intact", value2 = perHour(sc.intactPerHour, R) })
	fact(lines, "Disenchant eligible gear", range(sc.deMin, sc.deMax, { sign = true }), nil, {
		key = "de",
		value2 = sc.deMinPerHour and range(sc.deMinPerHour, sc.deMaxPerHour, { sign = true, suffix = "/h" }) or { pending(R) },
	})
	fact(lines, "Difference (DE - intact)", range(sc.diffMin, sc.diffMax, { sign = true }), nil, { key = "diff" })
	if sc.deExp then
		fact(lines, "DE expected", amount(sc.deExp, { sign = true }), { "DE expected", muted("Reference odds, not an observed result") }, { key = "exp" })
	end
	fact(lines, "Actual result", amount(R.net, { sign = true, partial = not R.complete }), nil, { key = "actual" })
	if sc.incomplete then
		note(lines, Money.Colorize("Incomplete: some intact values, DE prices or disposal links missing", "risk"))
	end
	if sc.excluded > 0 then
		note(lines, ("%d gear item(s) without a DE reference stay intact in both"):format(sc.excluded))
	end
	head(lines, "Farmed gear", { key = "gear" })
	for _, g in ipairs(sc.gear) do
		local row = g.row
		add(lines, {
			kind = "item",
			key = "gear:" .. row.itemID,
			itemID = row.itemID,
			row = row,
			text = itemName(row),
			qty = count(g.qty),
			value = g.intact and amount(g.intact) or { muted("?") },
			value2 = g.deMin and range(g.deMin, g.deMax) or { muted("?") },
			names = { value = "Intact", value2 = "DE range" },
			sub = g.diffMin and ("DE - intact " .. Valuation.ProceedsText(g.diffMin, g.diffMax)) or nil,
			tip = { itemText(row), { "Farmed", tostring(g.qty) }, { "Intact", g.intact and gold(g.intact) or muted(g.reason or "?") },
				{ "DE range", g.deMin and Valuation.ProceedsText(g.deMin, g.deMax) or muted(g.deReason or "?") },
				{ "DE - intact", g.diffMin and Valuation.ProceedsText(g.diffMin, g.diffMax) or muted("?") },
				g.deExp and { "DE expected (reference)", gold(g.deExp) } or nil },
		})
	end
	if #sc.gear == 0 then
		note(lines, "No farmed gear")
	end
	note(lines, ns.Rules.SOURCE_NOTE)
	return { lines = lines, cols = { qty = 40, value = 120, value2 = 170 }, names = { qty = "Farmed", value2 = "Per hour" } }
end

function sections.deaths(R)
	local lines = {}
	local d = R.deaths
	fact(lines, "Deaths", { tostring(d.count) }, { "Deaths", { "PvP", tostring(d.pvp) }, { "NPC", tostring(d.npc) }, { "Unknown cause", tostring(d.unknown) } }, { key = "count" })
	fact(lines, "Dead or ghost", { ns.Duration(R.dead) .. (R.deadShare and (" (%.0f%%)"):format(R.deadShare * 100) or "") }, nil, { key = "dead" })
	fact(lines, "Alive", { ns.Duration(R.alive) }, { "Alive", muted("Still includes travel and waiting") }, { key = "alive" })
	fact(lines, "Net per hour", perHour(R.netPerHour, R), { "Net per hour", muted("All active time, deaths and corpse runs included") }, { key = "rate" })
	fact(lines, "Net per alive hour", R.netPerAliveHour and perHour(R.netPerAliveHour) or { muted("n/a") }, nil, { key = "alive rate" })
	if #d.log > 0 then
		head(lines, "Deaths", { key = "log" })
		for i, e in ipairs(d.log) do
			fact(lines, when(e.at, "%H:%M:%S") .. "  " .. e.cause, { e.killer or "" }, nil, { key = "death" .. i })
		end
	end
	local notes = R.session.notes
	if #notes > 0 then
		head(lines, "Notes", { key = "notes" })
		for i, n in ipairs(notes) do
			note(lines, (n.tag == "gank" and "Gank: " or "Note: ") .. n.text).key = "note" .. i
		end
	end
	return { lines = lines, cols = { value = 160 } }
end

------------------------------------------------------------------------------
-- Session history: every Start-to-Stop run, newest first
------------------------------------------------------------------------------

local DOT_RGB = { recording = { 0.2, 0.87, 0.2 }, paused = { 1, 0.8, 0.2 }, stopped = { 0.6, 0.6, 0.6 } }

local function sessionLines()
	local M = main()
	local entries = {}
	local cur = M.Current()
	if cur then
		entries[#entries + 1] = { session = cur }
	end
	for i, h in ipairs(M.History()) do
		entries[#entries + 1] = { session = h, index = i }
	end
	local lines = {}
	for _, r in ipairs(Report.Sessions(entries, M.Summary)) do
		local s, sum = r.session, r.summary
		local partial = sum and not sum.complete
		add(lines, {
			kind = "session",
			key = "session:" .. tostring(s.id),
			session = s,
			current = r.index == nil or nil,
			dot = s.state,
			text = when(s.startedAt, "%m-%d %H:%M") .. "  " .. s:Label(),
			qty = { ns.Duration(sum and sum.active or s.active) },
			value = sum and amount(sum.net, { sign = true, partial = partial }) or { muted("?") },
			value2 = sum and perHour(sum.netPerHour, nil, partial) or { muted("?") },
			tip = { s:Label(), { "Started", when(s.startedAt, "%Y-%m-%d %H:%M") }, { "Active", ns.Duration(sum and sum.active or s.active) },
				{ "Net total (est.)", sum and gold(sum.net, true) or "?" }, { "Per hour", sum and goldRate(sum.netPerHour) or "?" },
				{ "State", r.index and "History" or (s.state == "stopped" and "Latest, stopped" or s.state) },
				muted("Click to open its report"), partial and Money.Colorize("Incomplete: some values unpriced", "risk") or nil },
		})
	end
	if #lines == 0 then
		note(lines, "No sessions recorded yet")
	end
	return { lines = lines, cols = { qty = 90, value = 110, value2 = 110 }, names = { qty = "Active", value = "Net total (est.)", value2 = "Per hour" } }
end

------------------------------------------------------------------------------
-- The list: a pool of rows over the cached model, from `offset`
------------------------------------------------------------------------------

local pool = {}
-- The model shown and what it shows (to keep or reset the offset), the first
-- entry shown and the viewport.
local shown = { model = nil, view = nil, offset = 0, room = 0, width = VIEW_W }
local render -- defined below

local function height(e)
	return (KIND_H[e.kind] or ROW_H) + (e.sub and SUB_H or 0)
end

local function at(widget, parent, x, y, w)
	widget:ClearAllPoints()
	widget:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
	if w then
		widget:SetWidth(w)
	end
end

local function text(parent, font, justify)
	local fs = parent:CreateFontString(nil, "OVERLAY", font)
	fs:SetJustifyH(justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end

local function scroll(_, delta)
	shown.offset = shown.offset - 3 * delta
	render()
end

local function clickRow(self)
	local d = self.data
	if not d then
		return
	end
	if d.session then
		UI.sessions = false
		if d.current then
			UI.Select(nil)
		else
			for i, h in ipairs(main().History()) do
				if h == d.session then
					UI.Select(i)
				end
			end
		end
		UI.Refresh()
	elseif d.showAll then
		UI.filter = nil
		UI.Refresh()
	elseif d.issues then
		db.ui.section = "items"
		UI.filter = "prices"
		UI.Refresh()
	end
end

local QUESTION = "Interface\\Icons\\INV_Misc_QuestionMark"

local function poolRow(i)
	local r = pool[i]
	if r then
		return r
	end
	r = CreateFrame("Button", nil, frame.list)
	r.icon = r:CreateTexture(nil, "ARTWORK")
	r.src = r:CreateTexture(nil, "ARTWORK")
	r.src:SetSize(12, 12)
	r.name = text(r, "GameFontHighlightSmall")
	r.qty = text(r, "GameFontHighlightSmall", "RIGHT")
	r.value = text(r, "GameFontHighlightSmall", "RIGHT")
	r.value2 = text(r, "GameFontHighlightSmall", "RIGHT")
	r.sub = text(r, "GameFontDisableSmall")
	r.cells = { r.name, r.qty, r.value, r.value2, r.sub }
	A.hover(r)
	r:SetScript("OnHide", A.dropTip)
	r:SetScript("OnClick", clickRow)
	r:EnableMouseWheel(true)
	r:SetScript("OnMouseWheel", scroll)
	pool[i] = r
	return r
end

-- Column positions in a row w wide for the model's columns (cols.qty, value,
-- value2 widths), right to left; amounts widen a little in a wide window.
local function columns(w, cols)
	local extra = math.max(0, math.min(60, math.floor((w - 700) / 4)))
	local c, x = {}, w
	if cols.value2 then
		c.v2W = cols.value2 + extra
		x = x - c.v2W
		c.v2 = x
		x = x - GAP
	end
	c.vW = (cols.value or VAL_W) + extra
	x = x - c.vW
	c.v = x
	x = x - SRC_W
	if cols.qty then
		c.qW = cols.qty
		x = x - c.qW
		c.q = x
		x = x - GAP
	end
	c.name = x
	return c
end

local function fit(fs, texts)
	if texts then
		A.fitText(fs, type(texts) == "table" and texts or { texts })
	else
		fs:SetText("")
	end
end

-- Hover names of the amounts that may be shortened, unless the entry or its
-- model names them: a fact's or heading's amount is named by its label.
local AMOUNT_NAME = { qty = "Quantity", value = "Amount", value2 = "Amount" }

-- Row r's hover for entry e: the entry's own lines, then the exact text of
-- each amount shown shortened or cut (once, unless already listed). Without
-- its own lines, a row with a cut name or a shortened amount gets its full
-- text and those amounts.
local function rowTip(r, e, names)
	local own = e.tip
	if type(own) == "function" then
		own = own()
	end
	local exact = {}
	for _, k in ipairs({ "qty", "value", "value2" }) do
		local t, shownText = e[k], r[k]:GetText()
		local full = type(t) == "table" and t[1] or t
		if full and shownText ~= "" and (shownText ~= full or r[k]:IsTruncated()) then
			local name = (e.names and e.names[k]) or (k == "value" and (e.kind == "fact" or e.kind == "head") and e.text) or names[k] or AMOUNT_NAME[k]
			exact[#exact + 1] = { name, full }
		end
	end
	local cut = r.name:IsTruncated() or r.sub:IsTruncated()
	if not own and not cut and #exact == 0 then
		return false
	end
	local tip, listed = {}, {}
	if own then
		for i, l in ipairs(own) do
			tip[i] = l
			if type(l) == "table" then
				listed[tostring(l[2])] = true
			end
		end
	else
		tip[1] = e.text or ""
		tip[2] = e.sub
	end
	for _, l in ipairs(exact) do
		if not listed[l[2]] then
			tip[#tip + 1] = l
		end
	end
	return tip
end

-- Binds entry e to row r at y in a row w wide with columns c; `names` names
-- the model's amounts on hover. Every part is set or cleared, so a reused row
-- keeps nothing of its last entry.
local function bind(r, e, y, w, c, names)
	local h = height(e)
	at(r, frame.list, 0, -y)
	r:SetSize(w, h)
	r.data = e
	local top = e.kind == "head" and -7 or (e.kind == "note" and -2 or -3)
	local font = e.kind == "head" and "GameFontNormalSmall" or (e.kind == "note" and "GameFontDisableSmall" or "GameFontHighlightSmall")
	r.name:SetFontObject(font)
	local x0 = 0
	if e.itemID then
		r.icon:SetTexture(A.icon(e.itemID) or QUESTION)
		r.icon:SetVertexColor(1, 1, 1)
		r.icon:SetSize(14, 14)
		at(r.icon, r, 0, -1)
		r.icon:Show()
		x0 = ICON_W
	elseif e.dot then
		r.icon:SetTexture(A.DISC)
		r.icon:SetVertexColor(unpack(DOT_RGB[e.dot] or DOT_RGB.stopped))
		r.icon:SetSize(8, 8)
		at(r.icon, r, 3, -4)
		r.icon:Show()
		x0 = ICON_W
	else
		r.icon:SetTexture(nil)
		r.icon:Hide()
	end
	-- The name ends at the first column this entry uses.
	local nameEnd = w
	if e.qty and c.q then
		nameEnd = c.q - GAP
	elseif e.value then
		nameEnd = c.v - SRC_W
	elseif e.value2 and c.v2 then
		nameEnd = c.v2 - GAP
	end
	at(r.name, r, x0, top, math.max(1, nameEnd - x0))
	r.name:SetText(e.text or "")
	at(r.qty, r, c.q or 0, top, c.qW or 1)
	fit(r.qty, c.q and e.qty)
	at(r.value, r, c.v, top, c.vW)
	fit(r.value, e.value)
	at(r.value2, r, c.v2 or 0, top, c.v2W or 1)
	fit(r.value2, c.v2 and e.value2)
	r.src:SetTexture(e.src)
	r.src:SetShown(e.src ~= nil)
	if e.src then
		local sw = math.min(c.vW, math.ceil(r.value:GetStringWidth()))
		at(r.src, r, c.v + c.vW - sw - SRC_W + 1, top + 1)
	end
	at(r.sub, r, x0, -ROW_H - 1, w - x0)
	r.sub:SetText(e.sub or "")
	r.tip = rowTip(r, e, names)
end

-- The entries from `offset` that fit the viewport, through the row pool. When
-- not all fit, the bar at the right takes some width. Rebinds rows only:
-- scrolling and resizing rebuild nothing.
function render()
	local lines = shown.model and shown.model.lines or {}
	local n, room = #lines, shown.room
	-- The last offset: the most entries from the end that fit.
	local acc, last = 0, n
	while last > 0 and acc + height(lines[last]) <= room do
		acc = acc + height(lines[last])
		last = last - 1
	end
	local over = last > 0
	shown.offset = math.max(0, math.min(shown.offset, last))
	local w = shown.width - (over and SCROLL_W or 0)
	local c = columns(w, shown.model and shown.model.cols or COLS)
	local y, k = 0, 0
	for i = shown.offset + 1, n do
		local e = lines[i]
		local h = height(e)
		if y + h > room and k > 0 then
			break
		end
		k = k + 1
		local r = poolRow(k)
		bind(r, e, y, w, c, shown.model and shown.model.names or {})
		r:Show()
		y = y + h
	end
	for j = k + 1, #pool do
		local r = pool[j]
		r:Hide()
		r.data, r.tip = false, false
	end
	local bar = frame.bar
	bar:SetShown(over)
	if over then
		bar:ClearAllPoints()
		bar:SetPoint("TOPRIGHT", frame.list, "TOPRIGHT", 0, 0)
		bar:SetHeight(room)
		bar.syncing = true
		bar:SetMinMaxValues(0, last)
		bar:SetValue(shown.offset)
		bar.syncing = false
	end
	-- An open row hover follows its row's new entry or values.
	for j = 1, k do
		A.retip(pool[j])
	end
end

-- Shows a new model. The same view keeps its first entry in place (or its
-- position); another section, filter or session starts at the top.
local function show(model, view)
	if view ~= shown.view then
		shown.offset = 0
	elseif shown.model and shown.offset > 0 then
		local first = shown.model.lines[shown.offset + 1]
		local key = first and first.key
		if key then
			for i, e in ipairs(model.lines) do
				if e.key == key then
					shown.offset = i - 1
					break
				end
			end
		end
	end
	shown.model, shown.view = model, view
	render()
end

------------------------------------------------------------------------------
-- Widgets
------------------------------------------------------------------------------

-- A one-line hover hint above owner.
local function hint(owner, text)
	owner:SetScript("OnEnter", function(self)
		if GameTooltip then
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(text)
			GameTooltip:Show()
		end
	end)
	owner:SetScript("OnLeave", function()
		if GameTooltip then
			GameTooltip:Hide()
		end
	end)
end

local function button(parent, label, width, onClick)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, TAB_H)
	b:SetText(label)
	b:SetScript("OnClick", onClick)
	return b
end

------------------------------------------------------------------------------
-- Window
------------------------------------------------------------------------------

-- Chooses history entry i (nil: the latest session) and remembers which run it is.
function UI.Select(i)
	local h = i and main().History()[i]
	UI.viewIndex, viewed = h and i or nil, h or nil
end

-- Keeps an open history view on the run it showed when runs are saved to or
-- pruned from history; a run that is gone gives the nearest position.
function UI.Reselect()
	if not UI.viewIndex then
		viewed = nil
		return
	end
	local hist = main().History()
	if viewed and hist[UI.viewIndex] ~= viewed then
		for i, h in ipairs(hist) do
			if h == viewed then
				UI.viewIndex = i
				return
			end
		end
	end
	if #hist == 0 then
		UI.viewIndex, viewed = nil, nil
		return
	end
	UI.viewIndex = math.max(1, math.min(UI.viewIndex, #hist))
	viewed = hist[UI.viewIndex]
end

local function selected()
	UI.Reselect()
	if UI.viewIndex then
		return viewed
	end
	return main().Current()
end

local function savePosition()
	local point, _, relPoint, x, y = frame:GetPoint()
	db.ui.point = { point, relPoint, x, y }
end

------------------------------------------------------------------------------
-- Resizing: the corner grip shared by the report and the session panel
------------------------------------------------------------------------------

local GRIP, GRIP_INSET = 12, 3
-- Bottom-row controls keep this far from the right edge, clear of the grip.
UI.GRIP_SPACE = GRIP + GRIP_INSET + 2

local sizing, onSized = {}, {} -- [frame] = true while a drag runs; [frame] = its end handler

-- v within lo..hi; a hi below lo (a small screen) gives lo.
function UI.Clamp(v, lo, hi)
	return math.max(lo, math.min(v, math.max(lo, hi)))
end

-- The screen size in f's own units: the largest f can be. Unknown screen
-- sizes give Store.MAX_SIZE.
function UI.ScreenMax(f)
	local max = ns.Store.MAX_SIZE
	local pw, ph = UIParent:GetWidth(), UIParent:GetHeight()
	if type(pw) ~= "number" or type(ph) ~= "number" or pw <= 0 or ph <= 0 then
		return max, max
	end
	local fs, ps = f:GetEffectiveScale(), UIParent:GetEffectiveScale()
	local k = (type(fs) == "number" and fs > 0 and type(ps) == "number" and ps > 0) and ps / fs or 1
	return math.min(pw * k, max), math.min(ph * k, max)
end

-- Native size limits: SetResizeBounds, or the older min/max setters.
function UI.SetBounds(f, minW, minH, maxW, maxH)
	maxW, maxH = math.max(minW, maxW), math.max(minH, maxH)
	if f.SetResizeBounds then
		f:SetResizeBounds(minW, minH, maxW, maxH)
	else
		if f.SetMinResize then
			f:SetMinResize(minW, minH)
		end
		if f.SetMaxResize then
			f:SetMaxResize(maxW, maxH)
		end
	end
end

function UI.IsSizing(f)
	return sizing[f] == true
end

-- Ends a drag on f, if one runs, and saves its outcome through done().
function UI.StopSizing(f)
	if f and sizing[f] then
		sizing[f] = nil
		f:StopMovingOrSizing()
		f:SetUserPlaced(false) -- the saved variables are the one source of size and placement
		onSized[f]()
	end
end

-- A bottom-right grip on f: left-drag resizes with the top-left corner held,
-- right-click calls reset(). done() runs once when a drag ends, however it ends.
function UI.Grip(f, done, reset)
	f:SetResizable(true)
	onSized[f] = done
	local g = CreateFrame("Button", nil, f)
	g:SetSize(GRIP, GRIP)
	g:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -GRIP_INSET, GRIP_INSET)
	g:SetFrameLevel((f:GetFrameLevel() or 0) + 20) -- above the report's list
	g:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
	g:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
	g:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
	g:SetScript("OnMouseDown", function(_, button)
		if button ~= "LeftButton" or sizing[f] then
			return
		end
		local l, t = f:GetLeft(), f:GetTop()
		if l and t then
			f:ClearAllPoints()
			f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
		end
		sizing[f] = true
		f:StartSizing("BOTTOMRIGHT")
	end)
	g:SetScript("OnMouseUp", function(_, button)
		if button == "LeftButton" then
			UI.StopSizing(f)
		elseif button == "RightButton" and not sizing[f] then
			reset()
		end
	end)
	g:SetScript("OnHide", function()
		UI.StopSizing(f)
	end)
	hint(g, "Drag to resize. Right-click to reset this view's size.")
	return g
end

-- The viewport width at the window's current size.
function UI.ViewWidth()
	local w = frame and frame:GetWidth()
	return (w and w > 0) and (w - 2 * INSET) or VIEW_W
end

-- Moves and sizes the parts that follow the window to its current size and
-- redraws the cached list: no build per size step.
local function reflow()
	local w, h = frame:GetWidth(), frame:GetHeight()
	if not w or w <= 0 then
		w, h = FULL_W, FULL_H
	end
	frame.meta:SetWidth(math.max(40, w - INSET - frame.navWidth - 8 - (INSET + 20)))
	frame.metaText:SetWidth(frame.meta:GetWidth())
	shown.width, shown.room = w - 2 * INSET, h + CONTENT_Y - BOTTOM
	frame.list:SetSize(shown.width, shown.room)
	render()
end

-- Fits the saved report size to the screen; the saved size is unchanged.
local function applySize()
	local d, s = ns.Store.SIZES.report, db.ui.size
	local maxW, maxH = UI.ScreenMax(frame)
	UI.SetBounds(frame, d.w, d.h, maxW, maxH)
	frame:SetSize(UI.Clamp(s.w, d.w, maxW), UI.Clamp(s.h, d.h, maxH))
end

local function sized()
	local d, Dim = ns.Store.SIZES.report, ns.Store.Dimension
	db.ui.size = { w = Dim(frame:GetWidth(), d.w), h = Dim(frame:GetHeight(), d.h) }
	savePosition()
	applySize()
end

local function resetSize()
	local d = ns.Store.SIZES.report
	db.ui.size = { w = d.w, h = d.h }
	applySize()
end

-- Short section labels on one strip; the full title is the hover and window title.
local TAB_LABEL = {
	overview = "Overview",
	items = "Items",
	materials = "Sources",
	disenchant = "Disenchant",
	consumables = "Used",
	gold = "Gold",
	scenarios = "Compare",
	deaths = "Deaths",
}

-- The latest session's actions: they act on the latest run whatever report is
-- open, and show that run afterwards.
local function act(fn)
	local _, msg = fn()
	if msg then
		ns.Print(msg)
	end
	UI.Select(nil)
	UI.sessions = false
	UI.Refresh()
	ns.Panel.Refresh()
end

local function primary()
	local M = main()
	local cur = M.Current()
	if cur and cur.state == "recording" then
		act(M.Pause)
	elseif cur and cur.state == "paused" then
		act(M.Resume)
	else
		act(M.Start)
	end
end

local function create()
	frame = CreateFrame("Frame", "LazyPharmFrame", UIParent, "BasicFrameTemplateWithInset")
	frame:SetFrameStrata("HIGH")
	frame:SetMovable(true)
	frame:SetClampedToScreen(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", function()
		frame:StartMoving()
	end)
	frame:SetScript("OnDragStop", function()
		frame:StopMovingOrSizing()
		savePosition()
	end)
	frame:SetScript("OnHide", function()
		UI.StopSizing(frame)
		for _, w in ipairs({ frame.status, frame.meta, frame.figures, frame.start, frame.stop, frame.clear }) do
			A.dropTip(w)
		end
		for _, r in ipairs(pool) do
			A.dropTip(r)
		end
		local s = main().Current()
		if not quietHide and s and s.state == "recording" then
			ns.Print("Report closed; still recording. /lph shows the session panel, /lph pause or stop ends recording.")
		end
	end)
	local p = db.ui.point
	if p then
		frame:SetPoint(p[1], UIParent, p[2] or p[1], p[3] or 0, p[4] or 0)
	else
		frame:SetPoint("CENTER")
	end
	-- Escape closes this frame only; Blizzard's registry entries are kept.
	tinsert(UISpecialFrames, "LazyPharmFrame")
	local title = frame.TitleText or frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	title:SetText("LazyPharm")
	if not frame.TitleText then
		title:SetPoint("TOP", 0, -5)
	end
	frame.title = title

	-- Header, left of the close button: - back to Normal, then Settings.
	local function headerButton(texture, label, x, onClick)
		local b = CreateFrame("Button", nil, frame)
		b:SetSize(18, 18)
		b:SetPoint("TOPRIGHT", frame, "TOPRIGHT", x, -2)
		b:SetNormalTexture(texture)
		b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		b:SetScript("OnClick", onClick)
		hint(b, label)
		return b
	end
	frame.settings = headerButton("Interface\\Icons\\INV_Misc_Gear_01", "Settings", -28, function()
		ns.Config.Show()
	end)
	frame.collapse = headerButton("Interface\\Buttons\\UI-MinusButton-Up", "Collapse to Normal", -48, function()
		ns.Panel.SetMode("standard")
		ns.Panel.Show()
	end)

	-- Selected session: status icon, then its name and time (details on hover).
	frame.status = A.statusIcon(frame, frame)
	frame.status:SetPoint("TOPLEFT", frame, "TOPLEFT", INSET, META_Y)
	local meta = CreateFrame("Frame", nil, frame)
	meta:SetHeight(16)
	at(meta, frame, INSET + 20, META_Y)
	meta:RegisterForDrag("LeftButton")
	meta:SetScript("OnDragStart", frame:GetScript("OnDragStart"))
	meta:SetScript("OnDragStop", frame:GetScript("OnDragStop"))
	frame.metaText = text(meta, "GameFontHighlight")
	at(frame.metaText, meta, 0, -2)
	A.hover(meta)
	frame.meta = meta

	-- History navigation at the right: older, latest, newer, then the list.
	local function arrow(dir, onClick)
		local b = CreateFrame("Button", nil, frame)
		b:SetSize(TAB_H, TAB_H)
		b:SetNormalTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. dir .. "Page-Up")
		b:SetPushedTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. dir .. "Page-Down")
		b:SetDisabledTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. dir .. "Page-Disabled")
		b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		b:SetScript("OnClick", onClick)
		b:SetMotionScriptsWhileDisabled(true)
		A.hover(b)
		return b
	end
	frame.older = arrow("Prev", function()
		UI.ViewHistory((UI.viewIndex or 0) + 1)
	end)
	frame.live = button(frame, "Latest", 56, function()
		UI.Select(nil)
		UI.sessions = false
		UI.Refresh()
	end)
	A.hover(frame.live)
	frame.newer = arrow("Next", function()
		local i = (UI.viewIndex or 1) - 1
		UI.sessions = false
		UI.Select(i >= 1 and i or nil)
		UI.Refresh()
	end)
	frame.sessionsButton = button(frame, "History", 64, function()
		UI.ShowSessions(not UI.sessions)
	end)
	A.hover(frame.sessionsButton)
	local x = -INSET
	for _, b in ipairs({ frame.sessionsButton, false, frame.newer, frame.live, frame.older }) do
		if b then
			b:SetPoint("TOPRIGHT", frame, "TOPRIGHT", x, META_Y + 2)
			x = x - b:GetWidth() - 4
		else
			x = x - 8 -- the list apart from the steps
		end
	end
	frame.navWidth = -x - INSET - 4

	-- Per hour and Net total of the selected session, exact on hover.
	local fig = CreateFrame("Frame", nil, frame)
	at(fig, frame, INSET, FIG_Y)
	fig:SetSize(2 * FIG_W + 8, 32)
	fig.rateLabel = text(fig, "GameFontDisableSmall")
	fig.totalLabel = text(fig, "GameFontDisableSmall")
	fig.rateLabel:SetText("Per hour")
	fig.totalLabel:SetText("Net total")
	fig.rate = text(fig, "GameFontHighlightLarge")
	fig.total = text(fig, "GameFontHighlightLarge")
	at(fig.rateLabel, fig, 0, 0, FIG_W)
	at(fig.totalLabel, fig, FIG_W + 8, 0, FIG_W)
	at(fig.rate, fig, 0, -13, FIG_W)
	at(fig.total, fig, FIG_W + 8, -13, FIG_W)
	A.hover(fig)
	fig:RegisterForDrag("LeftButton")
	fig:SetScript("OnDragStart", frame:GetScript("OnDragStart"))
	fig:SetScript("OnDragStop", frame:GetScript("OnDragStop"))
	frame.figures = fig

	-- The latest session's Start/Pause/Resume, Stop and Clear, right of the figures.
	A.controlIcons(frame, ICON, { primary = primary, stop = function()
		act(main().Stop)
	end, clear = function()
		act(main().Clear)
	end })
	for i, b in ipairs({ frame.start, frame.stop, frame.clear }) do
		b:SetPoint("TOPLEFT", frame, "TOPLEFT", INSET + 2 * FIG_W + 8 + 24 + (i - 1) * (ICON + 4), FIG_Y - 4)
	end

	-- Report sections: one strip.
	frame.tabs = {}
	for i, sec in ipairs(Report.SECTIONS) do
		local b = button(frame, TAB_LABEL[sec.key] or sec.title, TAB_W, function()
			db.ui.section = sec.key
			UI.sessions = false
			UI.filter = nil
			UI.Refresh()
		end)
		b:SetPoint("TOPLEFT", frame, "TOPLEFT", INSET + (i - 1) * (TAB_W + TAB_GAP), TAB_Y)
		hint(b, sec.title)
		frame.tabs[sec.key] = b
	end

	-- The list: rows over a clipped viewport and a bar when not all fit. The
	-- mouse wheel scrolls anywhere over it.
	local list = CreateFrame("Frame", nil, frame)
	at(list, frame, INSET, CONTENT_Y)
	if list.SetClipsChildren then
		list:SetClipsChildren(true)
	end
	list:EnableMouseWheel(true)
	list:SetScript("OnMouseWheel", scroll)
	frame.list = list
	local bar = CreateFrame("Slider", nil, frame)
	bar:SetOrientation("VERTICAL")
	bar:SetWidth(SCROLL_W - 2)
	local track = bar:CreateTexture(nil, "BACKGROUND")
	track:SetAllPoints(bar)
	track:SetColorTexture(1, 1, 1, 0.08)
	local thumb = bar:CreateTexture(nil, "OVERLAY")
	thumb:SetColorTexture(0.8, 0.8, 0.8, 0.6)
	thumb:SetSize(SCROLL_W - 2, 16)
	bar:SetThumbTexture(thumb)
	bar:SetValueStep(1)
	if bar.SetObeyStepOnDrag then
		bar:SetObeyStepOnDrag(true)
	end
	bar:EnableMouse(true)
	bar:EnableMouseWheel(true)
	bar:SetScript("OnMouseWheel", scroll)
	bar:SetScript("OnValueChanged", function(self, v)
		if not self.syncing and math.floor(v + 0.5) ~= shown.offset then
			shown.offset = math.floor(v + 0.5)
			render()
		end
	end)
	bar.syncing = false
	bar:Hide()
	frame.bar = bar

	frame.grip = UI.Grip(frame, sized, resetSize)
	-- A drag reflows the cached report: no rebuild or repricing per size step.
	frame:SetScript("OnSizeChanged", function()
		if frame:IsShown() then
			reflow()
		end
	end)
	-- A changed screen or UI scale refits the saved size.
	frame:SetScript("OnEvent", function()
		if not sizing[frame] then
			applySize()
		end
	end)
	for _, e in ipairs({ "UI_SCALE_CHANGED", "DISPLAY_SIZE_CHANGED" }) do
		pcall(frame.RegisterEvent, frame, e)
	end
	applySize()
	frame:Hide()
end

function UI.Init(database)
	db = database
	A = ns.Panel.Art
	pool = {}
	shown = { model = nil, view = nil, offset = 0, room = 0, width = VIEW_W }
	create()
	ns.On("changed", function()
		dirty = true
	end)
	-- Pending dots advance with the one-second tick, before the views refresh;
	-- at most one step per tick time, however many tick handlers fire.
	ns.On("tick", function()
		local now = GetTime()
		if now - phaseAt >= 0.5 then
			pendingPhase, phaseAt = pendingPhase + 1, now
		end
	end)
	ns.On("tick", function()
		if frame:IsShown() then
			local s = selected()
			if dirty or (s and s.state == "recording" and not UI.sessions) then
				UI.Refresh()
			end
		end
	end)
end

-- Back to the centered default, shown or hidden; the saved position is cleared.
function UI.ResetPosition()
	if not frame then
		return
	end
	db.ui.point = nil
	frame:SetUserPlaced(false)
	frame:ClearAllPoints()
	frame:SetPoint("CENTER")
end

function UI.IsShown()
	return frame and frame:IsShown()
end

-- Shows the report in place of the session panel.
function UI.Show()
	if frame then
		ns.Panel.Hide(true)
		frame:Show()
		reflow()
		UI.Refresh()
	end
end

-- Hides the report for a move to another farming view, without the
-- recording-continues note.
function UI.Hide()
	if frame then
		quietHide = true
		frame:Hide()
		quietHide = false
	end
end

-- The report of the current run, whatever history view was open before.
-- It never changes which run records.
function UI.OpenReport()
	UI.Select(nil)
	UI.sessions = false
	UI.Show()
end

-- The current run's Items report, filtered to items with price issues. A view
-- filter only: nothing is repriced. "Show all" (or the Items button) clears it.
function UI.OpenPriceIssues()
	if not main().Current() then
		return
	end
	db.ui.section = "items"
	UI.filter = "prices"
	UI.OpenReport()
end

-- The flat session history list.
function UI.ShowSessions(on)
	UI.sessions = on and true or false
	UI.Refresh()
end

-- Viewing history never changes which run receives observations.
function UI.ViewHistory(i)
	UI.sessions = false
	local n = #main().History()
	UI.Select(n > 0 and math.max(1, math.min(i, n)) or nil)
	UI.Refresh()
end

local function sectionKey()
	local key = db.ui.section
	return sections[key] and key or "overview"
end

-- The header: the selected session's status, name and time with its details
-- on hover, and its figures. A history report says so.
local function showHeader(s, R)
	A.setStatus(frame.status, s and s.state)
	local meta = frame.meta
	if not s then
		frame.metaText:SetText(muted("No session"))
		meta.tip = false
	else
		local hist = UI.viewIndex
		local label = s:Label() .. "  " .. muted(ns.Duration(R.active))
		frame.metaText:SetText(hist and (Money.Colorize("History", "risk") .. "  " .. muted(when(s.startedAt, "%m-%d %H:%M")) .. "  " .. label) or label)
		local tip = { s:Label(), { "Character", s.character or "?" }, { "Started", when(s.startedAt, "%Y-%m-%d %H:%M") }, { "Active", ns.Duration(R.active) } }
		local first = s.locations and s.locations[1]
		if first then
			tip[#tip + 1] = { "Started in", (first.zone or "unknown zone") .. " / " .. (first.area or Session.UNKNOWN_AREA) }
		end
		if hist then
			tip[#tip + 1] = { "History", ("%d of %d"):format(hist, #main().History()) }
			tip[#tip + 1] = muted("New observations go to the latest session")
		end
		meta.tip = tip
	end
	A.retip(meta)
	local fig = frame.figures
	fig.rateLabel:SetShown(R ~= nil)
	fig.totalLabel:SetShown(R ~= nil)
	if not R then
		fig.rate:SetText(muted("No session"))
		fig.total:SetText("")
		fig.tip = false
	else
		local mark = R.complete and "" or Money.Colorize("*", "risk")
		local function texts(v, sign, none)
			if v == nil then
				return { none .. mark }
			end
			local out = A.heroAmounts(v, sign)
			for i, t in ipairs(out) do
				out[i] = t .. mark
			end
			return out
		end
		A.fitText(fig.rate, texts(R.netPerHour, false, goldRate(nil, R)))
		A.fitText(fig.total, texts(R.net, true, gold(nil)))
		fig.tip = { { "Session average", goldRate(R.netPerHour, R) .. mark }, { "Net total", gold(R.net, true) .. mark }, { "Last 10m", (A.recentPace(R)) } }
		if not R.complete then
			fig.tip[#fig.tip + 1] = Money.Colorize("* Some values unpriced", "risk")
		end
	end
	A.retip(fig)
end

-- The latest session's icons and the history navigation. Session actions
-- always act on the latest run; a history report says so on hover.
local function showControls(cur)
	local a = A.actions(cur)
	if UI.viewIndex then
		local function latest(tip)
			local out = { tip[1], "Acts on the latest session" }
			for i = 2, #tip do
				out[#out + 1] = tip[i]
			end
			return out
		end
		a.primary, a.stopTip, a.clearTip = latest(a.primary), latest(a.stopTip), latest(a.clearTip)
	end
	A.paintControls(frame, a)
	local n, i = #main().History(), UI.viewIndex
	frame.older:SetEnabled((i or 0) < n)
	frame.older.tip = { "Older session", (i or 0) < n and ("%d of %d in history"):format((i or 0) + 1, n) or "No older session" }
	frame.newer:SetEnabled(i ~= nil)
	frame.newer.tip = { "Newer session", i and (i > 1 and ("%d of %d in history"):format(i - 1, n) or "The latest session") or "Showing the latest session" }
	frame.live:SetEnabled(i ~= nil or UI.sessions == true)
	frame.live.tip = { "Latest", "The latest session's report" }
	frame.sessionsButton.tip = { "History", "Every session, newest first" }
	if UI.sessions then
		frame.sessionsButton:LockHighlight()
	else
		frame.sessionsButton:UnlockHighlight()
	end
	for _, b in ipairs({ frame.start, frame.stop, frame.clear, frame.older, frame.newer, frame.live, frame.sessionsButton }) do
		A.retip(b)
	end
end

function UI.Refresh()
	if not frame or not frame:IsShown() then
		return
	end
	dirty = false
	local M = main()
	local s = selected()
	local key = sectionKey()
	for k, b in pairs(frame.tabs) do
		if k == key and not UI.sessions then
			b:LockHighlight()
		else
			b:UnlockHighlight()
		end
	end
	local secTitle
	for _, sec in ipairs(Report.SECTIONS) do
		if sec.key == key then
			secTitle = sec.title
		end
	end
	frame.title:SetText("LazyPharm — " .. (UI.sessions and "Sessions" or secTitle))
	local R = s and M.Build(s)
	if R then
		R.frozen = s.state == "stopped"
	end
	showHeader(s, R)
	showControls(M.Current())
	if UI.sessions then
		show(sessionLines(), "sessions")
	elseif R then
		show(sections[key](R), key .. ":" .. tostring(UI.filter) .. ":" .. tostring(s.id))
	else
		show({ lines = { { kind = "note", text = "No session" } } }, "none")
	end
end

UI.Sections = sections
-- Shared with the session panel so both show the same figures the same way.
UI.Format = {
	gold = gold,
	goldRate = goldRate,
	rate = rate,
	pending = pending,
	compactRate = compactRate,
	trend = trendText,
	window = windowLabel,
}
