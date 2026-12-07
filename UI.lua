local _, ns = ...

-- The LazyPharm report, the largest step of the Mini / Normal / Report ladder:
-- live recording state, the estimated net headline and a sectioned gain/loss
-- report built from one Report model. Closing the window only hides it;
-- recording continues.
local UI = {}
ns.UI = UI

local Money, Report, Valuation, Session = ns.Money, ns.Report, ns.Valuation, ns.Session

local frame, db
local quietHide = false -- set only while a view change hides the report
local ROW_HEIGHT = 16
local MAX_ROWS = 400
local rows = {}
local dirty = true
local shownR -- the report shown, for its row hovers

-- Window geometry in the frame's own units, so it holds at any UI scale. The
-- default size is also the smallest; a dragged size is saved in ui.size.
local FULL_W, FULL_H = ns.Store.SIZES.report.w, ns.Store.SIZES.report.h
local INSET_L, INSET_R = 14, 32 -- the vertical scrollbar sits in the right inset
local VIEW_W = FULL_W - INSET_L - INSET_R -- the viewport at the default size
local CONTROLS_Y = -100
local TAB_Y, TAB_W, TAB_H, TAB_GAP, TAB_PER_ROW = -128, 180, 22, 4, 4
local KV_LABEL = 220
-- Default geometry; UI.ViewWidth() is the live viewport.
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

local function breakdown(t, labels)
	local parts = {}
	for _, k in ipairs(ns.SortedKeys(t)) do
		if t[k] > 0 then
			parts[#parts + 1] = ("%s %d"):format(labels and labels[k] or k, t[k])
		end
	end
	return #parts > 0 and table.concat(parts, ", ") or "none"
end

------------------------------------------------------------------------------
-- Section renderers: each returns columns and lines of cells.
------------------------------------------------------------------------------

-- Label/value rows: the value takes all width right of the label column.
local KV = { { w = KV_LABEL } }
local function kv(lines, label, value)
	lines[#lines + 1] = { kv = true, label, value }
end
local function header(lines, text)
	lines[#lines + 1] = { span = true, header = true, Money.Colorize(text, "risk") }
end
local function span(lines, text)
	lines[#lines + 1] = { span = true, text }
end

local METRIC_COLS = { { w = 200, title = "Metric" }, { w = 120, title = "+ In" }, { w = 120, title = "- Out" }, { w = 130, title = "Net change" }, { w = 140, title = "Net per hour" } }

-- The rolling table: wallet first, then items by gross acquisition.
local function metricLines(R)
	local lines = {}
	local w = R.wallet
	lines[#lines + 1] = {
		"Gold in wallet",
		gold(w.inTotal, true),
		gold(-w.outTotal, true),
		gold(w.change, true),
		goldRate(R.walletPerHour, R),
	}
	for _, row in ipairs(R.rows) do
		lines[#lines + 1] = {
			itemText(row),
			signed(row.inQty),
			row.outQty > 0 and ("-" .. row.outQty) or "0",
			signed(row.net),
			rate(row.netPerHour, true, R),
			itemID = row.itemID,
			row = row,
		}
	end
	return lines
end

local function coverageText(R)
	local c = R.coverage
	local parts = {}
	if #c.unpriced > 0 then
		parts[#parts + 1] = ("%d item(s) unpriced%s"):format(#c.unpriced, c.pending > 0 and (" (" .. c.pending .. " loading)") or "")
	end
	if #c.stale > 0 then
		parts[#parts + 1] = ("%d stale or undated quote(s)"):format(#c.stale)
	end
	if #c.gaps > 0 then
		parts[#parts + 1] = ("%d item(s) valued without an AH or DE price that might be higher"):format(#c.gaps)
	end
	if c.unknownIn > 0 then
		parts[#parts + 1] = ("%d unit(s) from unknown source"):format(c.unknownIn)
	end
	if c.unclassifiedOut > 0 then
		parts[#parts + 1] = ("%d unit(s) left unexplained"):format(c.unclassifiedOut)
	end
	if R.wallet.unclassifiedIn + R.wallet.unclassifiedOut > 0 then
		parts[#parts + 1] = "unclassified wallet movement"
	end
	local ah = R.ah
	if ah.listed > 0 then
		parts[#parts + 1] = ("%d unit(s) listed on the AH, still counted as owned until a sale is collected"):format(ah.listed)
	end
	if ah.pendingBuys > 0 then
		parts[#parts + 1] = ("%d AH payment(s) (%s) not yet matched to a collected delivery"):format(ah.pendingBuys, gold(ah.pendingCash))
	end
	if ah.prior > 0 then
		parts[#parts + 1] = ("%s AH cash not linked to this session's listings or bids, not counted as earnings"):format(gold(ah.prior))
	end
	if ah.unresolvedMail > 0 then
		parts[#parts + 1] = ("%s mailbox cash not matched to a collected mail, left out"):format(gold(ah.unresolvedMail))
	end
	if c.trade then
		parts[#parts + 1] = "trades shown but not valued"
	end
	if not ns.Prices.Available() and not R.frozen then
		parts[#parts + 1] = "Auctionator not loaded"
	end
	if #parts == 0 then
		return "Coverage: complete."
	end
	return "Coverage: " .. table.concat(parts, "; ") .. "."
end

-- Recent pace: net per hour over the last 10 minutes of active recording time.
local function recentText(R)
	local c = R.recent
	if c.unavailable then
		return Money.Colorize("unavailable: " .. c.unavailable, "unknown")
	end
	return goldRate(c.perHour, R) .. ("  (%s over %s)"):format(gold(c.net, true), ns.Duration(c.span))
		.. (c.complete and "" or Money.Colorize("  incomplete", "risk"))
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

local sections = {}

function sections.overview(R)
	local lines = {}
	local s = R.session
	kv(lines, "Session", s:Label())
	kv(lines, "Character", s.character or "?")
	kv(lines, "Started", date and date("%Y-%m-%d %H:%M", s.startedAt) or tostring(s.startedAt))
	kv(lines, "Active time", ns.Duration(R.active))
	kv(lines, "Estimated net value", gold(R.net, true) .. "  " .. goldRate(R.netPerHour, R) .. (R.complete and "" or Money.Colorize("  incomplete", "risk")))
	kv(lines, "Last 10 minutes", recentText(R))
	local W = trendWindow()
	kv(lines, ("Pace trend (%s)"):format(windowLabel(W)), trendText(R, W).text)
	kv(lines, "  Actual wallet change", gold(R.wallet.change, true) .. (R.wallet.transfers ~= 0 and ("  (transfers " .. gold(R.wallet.transfers, true) .. " excluded)") or ""))
	kv(lines, "  Cash earned / spent", gold(R.wallet.earned) .. " / " .. gold(R.wallet.spent))
	kv(lines, "  Estimated inventory change", gold(R.inventory, true) .. ("  (vendor %s, AH %s, DE %s)"):format(gold(R.vendorPart, true), gold(R.ahPart, true), gold(R.dePart, true)))
	local sc = R.scenarios
	if #sc.gear > 0 then
		kv(lines, "Sell intact / DE gear", gold(sc.intact, true) .. "  vs  " .. Valuation.ProceedsText(sc.deMin, sc.deMax) .. (sc.incomplete and Money.Colorize("  incomplete", "risk") or ""))
	end
	kv(lines, "Deaths", ("%d (PvP %d, NPC %d, unknown %d), dead %s"):format(R.deaths.count, R.deaths.pvp, R.deaths.npc, R.deaths.unknown, ns.Duration(R.dead)))
	for _, g in ipairs(R.groups) do
		if g.source ~= "loot" and g.source ~= "unknown" then
			local top = g.rows[1]
			kv(lines, g.label, ("%d unit(s) of %d item(s)%s"):format(g.total, #g.rows, top and (", e.g. " .. itemText(top.row) .. " " .. rate(top.perHour, nil, R) .. "/h") or ""))
		end
	end
	span(lines, coverageText(R))
	local first, last = s.locations and s.locations[1], s.locations and s.locations[#s.locations]
	if first then
		span(lines, ("Started in %s / %s%s."):format(first.zone or "unknown zone", first.area or Session.UNKNOWN_AREA,
			#s.locations > 1 and ("; %d named locations visited, last %s / %s"):format(#s.locations, last.zone or "unknown zone", last.area or Session.UNKNOWN_AREA) or ""))
	end
	header(lines, "Rolling tally")
	local cols = METRIC_COLS
	lines[#lines + 1] = { header = true, cols[1].title, cols[2].title, cols[3].title, cols[4].title, cols[5].title }
	for _, l in ipairs(metricLines(R)) do
		lines[#lines + 1] = l
	end
	return { columns = METRIC_COLS, lines = lines }
end

-- Wider than the window: the report scrolls sideways rather than clip prices.
local ITEM_COLS = {
	{ w = 180, title = "Item" }, { w = 44, title = "+In" }, { w = 44, title = "-Out" }, { w = 44, title = "Net" },
	{ w = 64, title = "Gained/h" }, { w = 64, title = "Stacks/h" }, { w = 60, title = "Value at" },
	{ w = 110, title = "AH unit" }, { w = 110, title = "Vendor unit" }, { w = 120, title = "Contribution" },
}

-- Why an item is listed among price issues: the problem, the chosen route and
-- value if there is one, quote age and the routes that could not be priced.
local function issueText(R, row)
	local why = R.coverage.why[row.itemID] or {}
	local parts = {}
	if why.unpriced then
		parts[#parts + 1] = Money.Colorize("No usable value", "risk") .. (row.valueReason and (": " .. row.valueReason) or "")
	else
		parts[#parts + 1] = ("Valued at %s, %s"):format(row.basis or "?", gold(row.contribution, true))
	end
	if why.stale then
		parts[#parts + 1] = Money.Colorize(row.valueStatus == "unknown-age" and "quote age unknown" or "stale quote", "risk")
			.. (row.ahAgeDays and (" (" .. ns.Prices.AgeText(row.ahAgeDays) .. ")") or "")
	end
	if why.gap then
		local missing = {}
		for route in tostring(row.gap):gmatch("[^%s,+]+") do
			missing[#missing + 1] = route == "DE" and "DE material quotes missing" or (route == "AH" and "AH price missing" or (route .. " missing"))
		end
		parts[#parts + 1] = (row.vendorUnit and row.vendorUnit > 0 and not why.unpriced and "vendor value available; " or "") .. table.concat(missing, ", ")
	end
	return "      " .. table.concat(parts, "; ")
end

function sections.items(R)
	local lines = { { header = true } }
	for i, c in ipairs(ITEM_COLS) do
		lines[1][i] = c.title
	end
	local filter = UI.filter == "prices" and R.coverage.why or nil
	if filter then
		local n = #R.coverage.issues
		lines[#lines + 1] = {
			span = true,
			showAll = true,
			Money.Colorize(n == 0 and "No price issues in this report." or ("Showing %d item(s) with price issues."):format(n), "risk") .. "  " .. Money.Colorize("[Show all]", "gain"),
		}
	end
	for _, row in ipairs(R.rows) do
		if not filter or filter[row.itemID] then
			lines[#lines + 1] = {
				itemText(row),
				signed(row.inQty),
				row.outQty > 0 and ("-" .. row.outQty) or "0",
				signed(row.net),
				rate(row.gainedPerHour, nil, R),
				row.stackSize and rate(row.stacksPerHour, nil, R) or Money.Colorize("unknown", "unknown"),
				row.basis or "?",
				row.ahUnit and gold(row.ahUnit) or Money.Colorize(row.ahReason or "?", "unknown"),
				row.vendorUnit and gold(row.vendorUnit) or "?",
				row.contribution and gold(row.contribution, true) or Money.Colorize(row.valueReason or "unpriced", "unknown"),
				itemID = row.itemID,
				row = row,
			}
			if filter then
				lines[#lines + 1] = { span = true, issueText(R, row) }
			end
		end
	end
	span(lines, "Each pickup is valued at its best vendor, AH or (if the character knew Disenchant) disenchant return when picked up. Hover for sources and uses.")
	span(lines, ("Selected-route components: vendor %s (%s), AH %s (%s), DE %s. Actual vendor cash received: %s."):format(gold(R.vendorPart, true), goldRate(R.vendorPerHour, R),
		gold(R.ahPart, true), goldRate(R.ahPerHour, R), gold(R.dePart, true), gold(R.wallet.inBy["vendor-sale"] or 0)))
	return { columns = ITEM_COLS, lines = lines }
end

local MAT_COLS = { { w = 200, title = "Item" }, { w = 90, title = "From source" }, { w = 90, title = "Gained/h" }, { w = 80, title = "Used/out" }, { w = 80, title = "Net" }, { w = 150, title = "Value" } }

function sections.materials(R)
	local lines = {}
	if #R.groups == 0 then
		span(lines, "No items received yet.")
	end
	for _, g in ipairs(R.groups) do
		header(lines, ("%s — %d unit(s)"):format(g.label, g.total))
		lines[#lines + 1] = { header = true, "Item", "From source", "Gained/h", "Used/out", "Net", "Value" }
		for _, e in ipairs(g.rows) do
			local row = e.row
			lines[#lines + 1] = {
				itemText(row),
				tostring(e.qty),
				rate(e.perHour, nil, R),
				tostring(row.outQty),
				signed(row.net),
				row.sourceValue and row.sourceValue[g.source] and gold(row.sourceValue[g.source]) or Money.Colorize(row.valueReason or "unpriced", "unknown"),
				itemID = row.itemID,
				row = row,
			}
			if e.prof and next(e.prof) then
				span(lines, "    by profession: " .. breakdown(e.prof))
			end
		end
	end
	span(lines, "Sections overlap the item table: these are the same receipts grouped by source, not extra income.")
	return { columns = MAT_COLS, lines = lines }
end

local DE_COLS = { { w = 260 }, { w = 100 }, { w = 330 } }

function sections.disenchant(R)
	local lines = {}
	if #R.transforms == 0 then
		span(lines, "No disenchants observed in this run.")
	end
	for _, t in ipairs(R.transforms) do
		local inp = t.tr.input
		local name = inp and ((main().ItemInfo(inp.itemID, inp.link) or {}).link or inp.link or ("item:" .. inp.itemID)) or "unidentified input"
		header(lines, ("Disenchant #%d: %s — %s"):format(t.tr.id, name, t.confidence))
		if inp then
			lines[#lines + 1] = { "  Input", inp.found and "found this run" or "opening stock", "recorded value " .. gold(t.inputValue) }
		end
		for _, o in ipairs(t.outputs) do
			local info = main().ItemInfo(o.itemID)
			lines[#lines + 1] = { "  Output " .. ((info and info.link) or ns.Rules.MaterialNames[o.itemID] or ("item:" .. o.itemID)), "x" .. o.qty, "actual value " .. gold(o.value) }
		end
		if t.model and t.model.netMin then
			lines[#lines + 1] = { "  Modeled (reference)", "", Valuation.ProceedsText(t.model.netMin, t.model.netMax) .. " — " .. ns.Rules.SOURCE_NOTE }
		end
	end
	span(lines, "Observed results are facts; modeled ranges are Classic reference brackets not verified on Forever.")
	return { columns = DE_COLS, lines = lines }
end

local CON_COLS = { { w = 190, title = "Item" }, { w = 70, title = "Opening" }, { w = 70, title = "+In" }, { w = 70, title = "-Used" }, { w = 70, title = "Current" }, { w = 80, title = "Used/h" }, { w = 140, title = "Value spent" } }

function sections.consumables(R)
	local lines = { { header = true, "Item", "Opening", "+In", "-Used", "Current", "Used/h", "Value spent" } }
	for _, c in ipairs(R.consumables) do
		local row = c.row
		lines[#lines + 1] = {
			itemText(row),
			tostring(row.opening),
			signed(row.inQty),
			c.used > 0 and ("-" .. c.used) or "0",
			tostring(row.current),
			rate(c.usePerHour, nil, R),
			c.spent and gold(c.spent) or (c.used > 0 and Money.Colorize(row.valueReason or "unpriced", "unknown") or "-"),
			itemID = row.itemID,
			row = row,
		}
	end
	if #R.consumables == 0 then
		span(lines, "No consumables received or used yet.")
	end
	span(lines, "Use is counted only when a deliberate use is followed by the matching inventory decrease.")
	return { columns = CON_COLS, lines = lines }
end

local MONEY_LABEL = {
	loot = "Coins looted",
	["vendor-sale"] = "Vendor sales (actual cash)",
	quest = "Quest rewards",
	mail = "Mail (transfer)",
	["mail-unresolved"] = "Mailbox, not matched to a mail (excluded)",
	trade = "Trade (transfer)",
	repair = "Repairs",
	purchase = "Vendor purchases",
	["ah-purchase"] = "AH purchases and bids",
	["ah-deposit"] = "AH deposits",
	["ah-sale"] = "AH sales collected (net of cut, deposit back)",
	["ah-refund"] = "AH outbid refunds",
	["ah-prior"] = "AH cash not linked to this session's listings or bids (excluded)",
	auction = "AH, unidentified",
	cod = "COD payments",
	travel = "Flight paths",
	training = "Training",
	unclassified = "Unclassified",
}

function sections.gold(R)
	local lines = {}
	local w = R.wallet
	header(lines, "Cash in (actual)")
	for _, k in ipairs(ns.SortedKeys(w.inBy)) do
		kv(lines, "  " .. (MONEY_LABEL[k] or k), gold(w.inBy[k]))
	end
	header(lines, "Cash out (actual)")
	for _, k in ipairs(ns.SortedKeys(w.outBy)) do
		kv(lines, "  " .. (MONEY_LABEL[k] or k), gold(w.outBy[k]))
	end
	kv(lines, "Wallet change", gold(w.change, true))
	kv(lines, "Cash earned / spent", gold(w.earned) .. " / " .. gold(w.spent))
	kv(lines, "Excluded transfers", gold(w.transfers, true))
	if R.ah.listed > 0 or R.ah.sold > 0 or R.ah.pendingBuys > 0 then
		kv(lines, "AH listed / sold", ("%d / %d unit(s)"):format(R.ah.listed, R.ah.sold))
		kv(lines, "AH paid, not matched to a delivery", ("%d (%s)"):format(R.ah.pendingBuys, gold(R.ah.pendingCash)))
	end
	kv(lines, "Estimated inventory change", gold(R.inventory, true))
	kv(lines, "Estimated net value", gold(R.net, true) .. "  " .. goldRate(R.netPerHour, R))
	span(lines, "Expenses are part of the wallet change once; the breakdown is not subtracted again. Item values are estimates, not sales.")
	span(lines, "A purchase swaps cash for an item valued at its best return, so buying alone barely moves the estimate; using, selling or listing the item settles it once.")
	return { columns = KV, lines = lines }
end

local SC_COLS = { { w = 170 }, { w = 50 }, { w = 120 }, { w = 170 }, { w = 180 } }

function sections.scenarios(R)
	local sc = R.scenarios
	local lines = {}
	lines[#lines + 1] = { header = true, "Result", "", "Sell as found", "DE eligible gear", "Difference" }
	lines[#lines + 1] = { "Net total", "", gold(sc.intact, true), Valuation.ProceedsText(sc.deMin, sc.deMax), Valuation.ProceedsText(sc.diffMin, sc.diffMax) }
	lines[#lines + 1] = { "Net per hour", "", goldRate(sc.intactPerHour, R), sc.deMinPerHour and (Valuation.ProceedsText(sc.deMinPerHour, sc.deMaxPerHour) .. "/h") or pending(R), "" }
	if sc.deExp then
		lines[#lines + 1] = { "DE expected value", "", "", gold(sc.deExp, true), "reference odds" }
	end
	span(lines, "What-if estimates for the same farmed gear, active time and recorded costs. Actual result: " .. gold(R.net, true) .. ".")
	if sc.incomplete then
		span(lines, Money.Colorize("Incomplete: some intact values, DE material prices or disposal links are missing.", "risk"))
	end
	if sc.excluded > 0 then
		span(lines, ("%d gear item(s) have no supported DE reference and stay intact in both routes."):format(sc.excluded))
	end
	header(lines, "Farmed gear")
	lines[#lines + 1] = { header = true, "Item", "Qty", "Intact", "DE range", "DE minus intact" }
	for _, g in ipairs(sc.gear) do
		lines[#lines + 1] = {
			itemText(g.row),
			tostring(g.qty),
			g.intact and gold(g.intact) or Money.Colorize(g.reason or "?", "unknown"),
			g.deMin and Valuation.ProceedsText(g.deMin, g.deMax) or Money.Colorize(g.deReason or "?", "unknown"),
			g.diffMin and Valuation.ProceedsText(g.diffMin, g.diffMax) or "",
			itemID = g.row.itemID,
			row = g.row,
		}
	end
	span(lines, ns.Rules.SOURCE_NOTE)
	return { columns = SC_COLS, lines = lines }
end

function sections.deaths(R)
	local lines = {}
	local d = R.deaths
	kv(lines, "Deaths", ("%d (PvP %d, NPC %d, unknown cause %d)"):format(d.count, d.pvp, d.npc, d.unknown))
	kv(lines, "Dead / ghost time", ns.Duration(R.dead) .. (R.deadShare and ("  (%.0f%% of active time)"):format(R.deadShare * 100) or ""))
	kv(lines, "Alive time", ns.Duration(R.alive))
	kv(lines, "Net per hour (all active time)", goldRate(R.netPerHour, R))
	kv(lines, "Net per alive hour (excludes death time)", R.netPerAliveHour and goldRate(R.netPerAliveHour) or "n/a")
	span(lines, "The primary rate includes deaths and corpse runs. Alive time still includes travel and waiting.")
	for _, e in ipairs(d.log) do
		kv(lines, "  " .. (date and date("%H:%M:%S", e.at) or tostring(e.at)), e.cause .. (e.killer and (" — " .. e.killer) or ""))
	end
	local notes = R.session.notes
	if #notes > 0 then
		header(lines, "Notes")
		for _, n in ipairs(notes) do
			kv(lines, "  " .. (n.tag == "gank" and "Gank" or "Note"), n.text)
		end
	end
	return { columns = KV, lines = lines }
end

------------------------------------------------------------------------------
-- Session history: every Start-to-Stop run, newest first
------------------------------------------------------------------------------

local SESSION_COLS = {
	{ w = 110, title = "Started" }, { w = 210, title = "Session" }, { w = 74, title = "Active" },
	{ w = 120, title = "Est. net" }, { w = 120, title = "Net/h" }, { w = 80, title = "" },
}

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
	local lines = { { header = true, "Started", "Session", "Active", "Est. net", "Net/h", "" } }
	local list = Report.Sessions(entries, M.Summary)
	if #list == 0 then
		span(lines, "No sessions recorded yet.")
	end
	for _, r in ipairs(list) do
		local s, sum = r.session, r.summary
		lines[#lines + 1] = {
			date and date("%Y-%m-%d %H:%M", s.startedAt) or tostring(s.startedAt),
			s.spot or "",
			ns.Duration(sum and sum.active or s.active),
			sum and gold(sum.net, true) or "?",
			sum and goldRate(sum.netPerHour) or "?",
			r.index and ((sum and not sum.complete) and Money.Colorize("incomplete", "risk") or "") or (s.state == "stopped" and "latest" or s.state),
			open = r.index or 0,
		}
	end
	span(lines, "Each Start to Stop is one session, wherever it went. Click a session to open its report.")
	return { columns = SESSION_COLS, lines = lines }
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

local function button(parent, text, width, onClick)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 20)
	b:SetText(text)
	b:SetScript("OnClick", onClick)
	return b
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

local function tooltip(owner, row)
	if not row or not GameTooltip then
		return
	end
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	GameTooltip:AddLine(itemText(row))
	GameTooltip:AddLine("Sources: " .. breakdown(row.inBy, Report.SOURCE_LABEL), 1, 1, 1, true)
	GameTooltip:AddLine("Out: " .. breakdown(row.outBy, OUT_LABEL), 1, 1, 1, true)
	if row.listed > 0 or row.ahSold > 0 then
		GameTooltip:AddLine(("On the AH: %d listed (still owned), %d sold"):format(row.listed, row.ahSold), 0.8, 0.8, 0.8)
	end
	GameTooltip:AddLine(("Opening %d, current %d%s"):format(row.opening, row.current, row.paused ~= 0 and (", changed while paused " .. signed(row.paused)) or ""), 0.8, 0.8, 0.8)
	GameTooltip:AddLine(("Gained/h %s, used/h %s, net/h %s"):format(rate(row.gainedPerHour, nil, shownR), rate(row.usedPerHour, nil, shownR), rate(row.netPerHour, true, shownR)), 0.8, 0.8, 0.8)
	if row.ahUnit then
		GameTooltip:AddLine(("AH %s each, %s total (%s, %s)%s"):format(gold(row.ahUnit), gold(row.ahTotal), row.ahProvider or "?", ns.Prices.AgeText(row.ahAgeDays),
			row.ahPartial and "; some units had no quote" or ""), 0.8, 0.8, 0.8)
	end
	if row.vendorUnit then
		GameTooltip:AddLine(("Vendor %s each, %s total"):format(gold(row.vendorUnit), gold(row.vendorTotal)), 0.8, 0.8, 0.8)
	end
	GameTooltip:AddLine(("Valued at %s%s"):format(row.basis or "?", row.valueReason and (" — " .. row.valueReason) or ""), 0.8, 0.8, 0.8)
	if row.gap then
		GameTooltip:AddLine(("Not evaluated: %s price missing; that route might be worth more"):format(row.gap), 0.8, 0.8, 0.8, true)
	end
	GameTooltip:Show()
end

-- Rows without an item tooltip still show their full text when a cell is cut.
local function cellsTooltip(r)
	if not GameTooltip then
		return
	end
	local cut
	for _, fs in ipairs(r.cells) do
		if fs:IsShown() and fs.IsTruncated and fs:IsTruncated() then
			cut = true
		end
	end
	if not cut then
		return
	end
	GameTooltip:SetOwner(r, "ANCHOR_RIGHT")
	for _, fs in ipairs(r.cells) do
		local t = fs:IsShown() and fs:GetText()
		if t and t ~= "" then
			GameTooltip:AddLine(t, 1, 1, 1, true)
		end
	end
	GameTooltip:Show()
end

local function getRow(i)
	local r = rows[i]
	if r then
		return r
	end
	r = CreateFrame("Button", nil, frame.content)
	r:SetHeight(ROW_HEIGHT)
	r:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
	r:SetPoint("RIGHT", frame.content, "RIGHT", 0, 0)
	r.cells = {}
	r:SetScript("OnEnter", function(self)
		local row = self.data and self.data.row
		if row then
			tooltip(self, row)
		else
			cellsTooltip(self)
		end
	end)
	r:SetScript("OnLeave", function()
		if GameTooltip then
			GameTooltip:Hide()
		end
	end)
	r:SetScript("OnClick", function(self)
		local d = self.data
		if d and d.open then
			UI.sessions = false
			UI.viewIndex = d.open > 0 and d.open or nil
			UI.Refresh()
		elseif d and d.showAll then
			UI.filter = nil
			UI.Refresh()
		end
	end)
	rows[i] = r
	return r
end

local function cell(r, j)
	local fs = r.cells[j]
	if not fs then
		fs = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		fs:SetJustifyH("LEFT")
		fs:SetWordWrap(false)
		r.cells[j] = fs
	end
	return fs
end

local function place(fs, r, x, w, text)
	fs:ClearAllPoints()
	fs:SetPoint("LEFT", r, "LEFT", x, 0)
	fs:SetWidth(w)
	fs:SetText(text or "")
	fs:Show()
end

-- Sideways scrolling, shown only for a table wider than the viewport.
local function setOverflow(over, key)
	local hs = frame.hscroll
	if over > 0 then
		local v = (key == frame.overflowKey) and math.min(hs:GetValue() or 0, over) or 0
		hs:SetMinMaxValues(0, over)
		hs:SetValue(v)
		frame.scroll:SetHorizontalScroll(v)
		hs:Show()
	else
		hs:Hide()
		hs:SetMinMaxValues(0, 0)
		hs:SetValue(0)
		frame.scroll:SetHorizontalScroll(0)
	end
	frame.overflowKey = key
end

-- The viewport width at the window's current size.
function UI.ViewWidth()
	local w = frame and frame:GetWidth()
	return (w and w > 0) and (w - INSET_L - INSET_R) or VIEW_W
end

local painted -- { model, key, view }: the last paint, redrawn when the width changes

local function paint(model, key)
	local view = UI.ViewWidth()
	painted = { model = model, key = key, view = view }
	local tableW = 0
	for _, c in ipairs(model.columns) do
		tableW = tableW + c.w
	end
	local width = math.max(view, tableW)
	frame.content:SetWidth(width)
	setOverflow(width - view, key)
	local n = 0
	for i, line in ipairs(model.lines) do
		if i > MAX_ROWS then
			break
		end
		n = i
		local r = getRow(i)
		r.data = line
		local x = 0
		for j = 1, math.max(#model.columns, #r.cells, 2) do
			local fs = cell(r, j)
			local col = model.columns[j]
			if line.span then
				if j == 1 then
					place(fs, r, 0, width, line[1])
				else
					fs:Hide()
				end
			elseif line.kv then
				if j == 1 then
					place(fs, r, 0, KV_LABEL - 4, line[1])
				elseif j == 2 then
					place(fs, r, KV_LABEL, width - KV_LABEL, line[2])
				else
					fs:Hide()
				end
			elseif col then
				place(fs, r, x, col.w - 4, line[j])
				x = x + col.w
			else
				fs:Hide()
			end
			if fs.SetFontObject then
				fs:SetFontObject(line.header and "GameFontNormalSmall" or "GameFontHighlightSmall")
			end
		end
		r:Show()
	end
	for i = n + 1, #rows do
		rows[i]:Hide()
		rows[i].data = nil
	end
	frame.content:SetHeight(math.max(1, n * ROW_HEIGHT))
	-- An open row hover follows the repainted row (a pending rate becoming ready).
	for i = 1, n do
		if GameTooltip and GameTooltip:IsOwned(rows[i]) then
			rows[i]:GetScript("OnEnter")(rows[i])
		end
	end
end

------------------------------------------------------------------------------
-- Window
------------------------------------------------------------------------------

local function selected()
	local M = main()
	if UI.viewIndex then
		return M.History()[UI.viewIndex]
	end
	return M.Current()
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
	g:SetFrameLevel((f:GetFrameLevel() or 0) + 20) -- above the report's scroll frame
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

local STATE_TEXT = {
	recording = Money.Colorize("● RECORDING", "gain"),
	paused = Money.Colorize("|| PAUSED", "risk"),
	stopped = Money.Colorize("■ STOPPED (final report)", "neutral"),
}

-- Short tab labels; the full section title is the tooltip and window title.
local TAB_LABEL = {
	overview = "Overview",
	items = "Items",
	materials = "Materials",
	disenchant = "Disenchanting",
	consumables = "Consumables",
	gold = "Gold",
	scenarios = "Intact vs DE",
	deaths = "Deaths",
}

local function create()
	frame = CreateFrame("Frame", "LazyPharmFrame", UIParent, "BasicFrameTemplateWithInset")
	frame:SetFrameStrata("HIGH")
	frame:SetMovable(true)
	frame:SetClampedToScreen(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		savePosition()
	end)
	frame:SetScript("OnHide", function()
		UI.StopSizing(frame)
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
	local function headerButton(texture, text, x, onClick)
		local b = CreateFrame("Button", nil, frame)
		b:SetSize(18, 18)
		b:SetPoint("TOPRIGHT", frame, "TOPRIGHT", x, -2)
		b:SetNormalTexture(texture)
		b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		b:SetScript("OnClick", onClick)
		hint(b, text)
		return b
	end
	frame.settings = headerButton("Interface\\Icons\\INV_Misc_Gear_01", "Settings", -28, function()
		ns.Config.Show()
	end)
	frame.collapse = headerButton("Interface\\Buttons\\UI-MinusButton-Up", "Collapse to Normal", -48, function()
		ns.Panel.SetMode("standard")
		ns.Panel.Show()
	end)

	frame.lines = {}
	for i = 1, 4 do
		local fs = frame:CreateFontString(nil, "OVERLAY", i == 2 and "GameFontNormal" or "GameFontHighlightSmall")
		fs:SetPoint("TOPLEFT", frame, "TOPLEFT", INSET_L, -28 - (i - 1) * 17)
		fs:SetPoint("RIGHT", frame, "RIGHT", -INSET_L, 0)
		fs:SetJustifyH("LEFT")
		fs:SetWordWrap(false)
		frame.lines[i] = fs
	end

	-- Session controls, then history navigation, on one row above the tabs.
	frame.primary = button(frame, "Start", 80, function()
		local M = main()
		local s = M.Current()
		local ok, msg
		if s and s.state == "recording" then
			ok, msg = M.Pause()
		elseif s and s.state == "paused" then
			ok, msg = M.Resume()
		else
			ok, msg = M.Start()
		end
		UI.viewIndex = nil
		if msg then
			ns.Print(msg)
		end
		UI.Refresh()
		ns.Panel.Refresh()
	end)
	frame.primary:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, CONTROLS_Y)
	frame.stop = button(frame, "Stop", 60, function()
		local _, msg = main().Stop()
		if msg then
			ns.Print(msg)
		end
		UI.viewIndex = nil
		UI.Refresh()
		ns.Panel.Refresh()
	end)
	frame.stop:SetPoint("LEFT", frame.primary, "RIGHT", 4, 0)
	frame.older = button(frame, "< Older", 70, function()
		UI.ViewHistory((UI.viewIndex or 0) + 1)
	end)
	frame.older:SetPoint("LEFT", frame.stop, "RIGHT", 24, 0)
	frame.live = button(frame, "Latest", 64, function()
		UI.viewIndex = nil
		UI.sessions = false
		UI.Refresh()
	end)
	frame.live:SetPoint("LEFT", frame.older, "RIGHT", 4, 0)
	frame.newer = button(frame, "Newer >", 70, function()
		local i = (UI.viewIndex or 1) - 1
		UI.viewIndex = i >= 1 and i or nil
		UI.Refresh()
	end)
	frame.newer:SetPoint("LEFT", frame.live, "RIGHT", 4, 0)
	frame.sessionsButton = button(frame, "Sessions", 80, function()
		UI.ShowSessions(not UI.sessions)
	end)
	frame.sessionsButton:SetPoint("LEFT", frame.newer, "RIGHT", 4, 0)

	-- Report sections: two rows of four.
	frame.tabs = {}
	for i, sec in ipairs(Report.SECTIONS) do
		local b = button(frame, TAB_LABEL[sec.key] or sec.title, TAB_W, function()
			db.ui.section = sec.key
			UI.sessions = false
			UI.filter = nil
			UI.Refresh()
		end)
		b:SetHeight(TAB_H)
		local col, row = (i - 1) % TAB_PER_ROW, math.floor((i - 1) / TAB_PER_ROW)
		b:SetPoint("TOPLEFT", frame, "TOPLEFT", 12 + col * (TAB_W + TAB_GAP), TAB_Y - row * (TAB_H + 2))
		hint(b, sec.title)
		frame.tabs[sec.key] = b
	end
	local tabRows = math.ceil(#Report.SECTIONS / TAB_PER_ROW)
	local scrollTop = TAB_Y - tabRows * (TAB_H + 2) - 6

	frame.scroll = CreateFrame("ScrollFrame", "LazyPharmScroll", frame, "UIPanelScrollFrameTemplate")
	frame.scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", INSET_L, scrollTop)
	frame.scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -INSET_R, 48)
	frame.content = CreateFrame("Frame", nil, frame.scroll)
	frame.content:SetSize(VIEW_W, 1)
	frame.scroll:SetScrollChild(frame.content)

	local hs = CreateFrame("Slider", "LazyPharmHScroll", frame)
	hs:SetOrientation("HORIZONTAL")
	hs:SetHeight(14)
	hs:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", INSET_L, 30)
	hs:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -INSET_R, 30)
	local track = hs:CreateTexture(nil, "BACKGROUND")
	track:SetAllPoints(hs)
	track:SetColorTexture(0, 0, 0, 0.5)
	hs:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
	hs:SetMinMaxValues(0, 0)
	hs:SetValueStep(1)
	hs:SetValue(0)
	hs:EnableMouseWheel(true)
	hs:SetScript("OnValueChanged", function(_, v)
		frame.scroll:SetHorizontalScroll(v)
	end)
	hs:SetScript("OnMouseWheel", function(self, delta)
		self:SetValue((self:GetValue() or 0) - delta * 40)
	end)
	hint(hs, "Scroll sideways for more columns")
	hs:Hide()
	frame.hscroll = hs

	frame.footer = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	frame.footer:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", INSET_L, 10)
	frame.footer:SetPoint("RIGHT", frame, "RIGHT", -UI.GRIP_SPACE, 0)
	frame.footer:SetJustifyH("LEFT")
	frame.footer:SetWordWrap(false)
	frame.footer:SetText("Closing this window does not stop recording. Estimates are not completed sales.")

	frame.grip = UI.Grip(frame, sized, resetSize)
	-- A drag reflows the cached report: no rebuild or repricing per size step.
	frame:SetScript("OnSizeChanged", function()
		if painted and frame:IsShown() and UI.ViewWidth() ~= painted.view then
			paint(painted.model, painted.key)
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
	UI.viewIndex = nil
	UI.sessions = false
	UI.Show()
end

-- The current run's Items report, filtered to items with price issues. A view
-- filter only: nothing is repriced. "Show all" (or the Items tab) clears it.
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
	if n == 0 then
		UI.viewIndex = nil
	else
		UI.viewIndex = math.max(1, math.min(i, n))
	end
	UI.Refresh()
end

local function headerLines(s, R)
	local M = main()
	local where = UI.viewIndex and Money.Colorize(("Viewing history %d of %d — new observations still go to the latest run"):format(UI.viewIndex, #M.History()), "risk") or ""
	if not s then
		frame.lines[1]:SetText("No session yet. Press Start (or /lph start [name]) to begin recording.")
		frame.lines[2]:SetText("")
		frame.lines[3]:SetText("Recording starts off; once started it follows you anywhere until you stop.")
		frame.lines[4]:SetText(where)
		return
	end
	frame.lines[1]:SetText(("%s  %s  %s"):format(STATE_TEXT[s.state] or s.state, s:Label(), ns.Duration(R.active)))
	frame.lines[2]:SetText(("Estimated net value %s   %s%s"):format(gold(R.net, true), goldRate(R.netPerHour, R), R.complete and "" or Money.Colorize("  (incomplete)", "risk")))
	frame.lines[3]:SetText(("Wallet (actual) %s · inventory (est.) %s · deaths %d, dead %s"):format(gold(R.wallet.change, true), gold(R.inventory, true), R.deaths.count, ns.Duration(R.dead)))
	frame.lines[4]:SetText(where ~= "" and where or coverageText(R))
end

local function sectionKey()
	local key = db.ui.section
	return sections[key] and key or "overview"
end

function UI.Refresh()
	if not frame or not frame:IsShown() then
		return
	end
	dirty = false
	local M = main()
	local s = selected()
	local cur = M.Current()
	frame.primary:SetText((cur and cur.state == "recording") and "Pause" or ((cur and cur.state == "paused") and "Resume" or "Start"))
	frame.stop:SetEnabled(cur ~= nil and cur.state ~= "stopped")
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
	shownR = R
	headerLines(s, R)
	if not R then
		paint({ columns = KV, lines = {} }, "none")
		return
	end
	if UI.sessions then
		paint(sessionLines(), "sessions")
		return
	end
	paint(sections[key](R), key)
end

UI.Sections = sections
-- Shared with the session panel so both show the same figures the same way.
UI.Format = {
	gold = gold,
	goldRate = goldRate,
	rate = rate,
	pending = pending,
	coverage = coverageText,
	compactRate = compactRate,
	trend = trendText,
	window = windowLabel,
}
