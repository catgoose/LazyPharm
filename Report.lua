local _, ns = ...

-- One report model for the live tally, the Stop report and history. Pure: it
-- reads a session and an environment of lookups and never changes either.
--
-- env = {
--   now,
--   info(itemID, link) -> { name, quality, stackSize, sellPrice, classID,
--                           subclassID, itemLevel, equipLoc, bindType } | nil,
--   quote(itemID, link) -> { unit, ageDays, provider } | nil,
--   disposition(itemID, info) -> "AH" | "Vendor", explicit,
--   feeBps, feeSource, maxAgeDays,
-- }
--
-- Estimated net value = recorded wallet change - net cash transfers + the
-- valued per-item resource change (in - out, transfers excluded). Each item has
-- one unit basis (its selected AH or Vendor value) for both of its sides, so a
-- found-and-used potion nets to zero and opening stock is never revalued.
local Report = {}
ns.Report = Report

local Session, Money, Rules, Valuation = ns.Session, ns.Money, ns.Rules, ns.Valuation
local sum = Session.Sum

Report.SECTIONS = {
	{ key = "overview", title = "Overview" },
	{ key = "items", title = "All items" },
	{ key = "materials", title = "Materials & professions" },
	{ key = "disenchant", title = "Disenchanting" },
	{ key = "consumables", title = "Consumables" },
	{ key = "gold", title = "Gold & expenses" },
	{ key = "scenarios", title = "Intact vs DE" },
	{ key = "deaths", title = "Deaths & downtime" },
}

Report.SOURCE_LABEL = {
	loot = "Ordinary loot",
	skinning = "Skinning",
	mining = "Mining",
	herbalism = "Herbalism",
	fishing = "Fishing",
	disenchant = "Disenchanting",
	crafting = "Crafting",
	purchase = "Vendor purchase",
	mail = "Mail",
	bank = "Bank",
	trade = "Trade",
	unknown = "Unknown source",
}
Report.MATERIAL_GROUPS = { "skinning", "mining", "herbalism", "fishing", "disenchant", "crafting", "loot", "unknown" }

local BOUND = { [1] = true, [4] = true } -- bind on pickup, quest item

local function isGear(info)
	return info and (info.classID == 2 or info.classID == 4)
end
Report.IsGear = isGear

-- Default valuation destination: poor-quality trash and items that cannot be
-- auctioned but sell to a vendor go to Vendor; everything else to AH.
function Report.DefaultDisposition(info)
	if not info then
		return "AH"
	end
	if info.quality == 0 then
		return "Vendor"
	end
	if BOUND[info.bindType] and (info.sellPrice or 0) > 0 then
		return "Vendor"
	end
	return "AH"
end

local function quoteStatus(quote, env)
	return Valuation.QuoteStatus(quote, { maxAgeDays = env.maxAgeDays })
end

local function statusReason(st)
	return st == "stale" and "stale quote" or (st == "unknown-age" and "quote age unknown" or nil)
end

-- Unit value of one valuation lot (see Session) on the item's selected basis.
-- A lot priced at pickup keeps that quote and that fee; a quote missing at
-- pickup stays missing. Only a lot without pickup values (opening stock, or
-- nil for a draw with no lot) uses env's current or frozen quote.
-- Returns value (copper, may be fractional after the cut), status, reason.
function Report.LotValue(id, link, lot, info, disp, env)
	local val = lot and lot.val
	if disp == "Vendor" then
		local v = (val and val.vend) or info.sellPrice
		if type(v) ~= "number" then
			return nil, "pending", "vendor price unknown"
		end
		return v, "ok", v == 0 and "no vendor value" or nil
	end
	if BOUND[info.bindType] then
		return nil, "incomplete", "bound: not auctionable"
	end
	local q, fee
	if val then
		if not val.ah then
			return nil, "incomplete", "no AH quote at pickup"
		end
		q, fee = { unit = val.ah, ageDays = val.ahAge }, val.feeBps or env.feeBps
	else
		q, fee = env.quote(id, link), env.feeBps
	end
	local st = quoteStatus(q, env)
	if st == "incomplete" then
		return nil, "incomplete", "no AH quote"
	end
	if fee == nil then
		return nil, "no-fee", "AH cut unknown"
	end
	return Money.Net(q.unit, fee), st, statusReason(st)
end

local function transferQty(t)
	local n = 0
	for k in pairs(Session.TRANSFER) do
		n = n + (t[k] or 0)
	end
	return n
end

local function farmQty(it)
	local n = 0
	for k in pairs(Session.FARM) do
		n = n + (it.inBy[k] or 0)
	end
	return n
end

local function itemRow(s, id, it, env, active)
	local info = env.info(id, it.link)
	local row = {
		itemID = id,
		link = it.link,
		info = info,
		name = (info and info.name) or (Rules.MaterialNames[id]) or ("item:" .. id),
		opening = it.opening,
		paused = it.paused,
		inQty = sum(it.inBy),
		outQty = sum(it.outBy),
		inBy = it.inBy,
		outBy = it.outBy,
		prof = it.prof,
		current = s:Expected(id),
		farmIn = farmQty(it),
	}
	row.net = row.inQty - row.outQty
	row.transferIn = transferQty(it.inBy)
	row.transferOut = transferQty(it.outBy)
	row.gained = row.inQty - row.transferIn
	row.used = row.outQty - row.transferOut
	row.resourceNet = row.gained - row.used
	row.gainedPerHour = ns.PerHour(row.gained, active)
	row.usedPerHour = ns.PerHour(row.used, active)
	row.netPerHour = ns.PerHour(row.net, active)
	row.stackSize = info and info.stackSize
	if row.stackSize and row.stackSize > 0 and row.gainedPerHour then
		row.stacksPerHour = row.gainedPerHour / row.stackSize
	end
	if not info then
		row.valueStatus, row.valueReason = "pending", "item data pending"
		if row.resourceNet == 0 then
			row.contribution = 0
		end
		return row
	end
	local disp = env.disposition(id, info)
	row.disposition, row.basis = disp, disp
	row.vendorUnit = info.sellPrice
	row.vendorTotal = info.sellPrice and info.sellPrice * row.gained
	local lots = Session.Lots(it)
	local units = {}
	local status = "ok"
	local function unit(i)
		local key = i or 0
		local u = units[key]
		if u == nil then
			local v, st, why = Report.LotValue(id, it.link, i and lots[i], info, disp, env)
			u = { v = v, st = st, why = why }
			units[key] = u
		end
		return u
	end
	local function gain(lot)
		return lot.src ~= "opening" and lot.src ~= "paused" and not Session.TRANSFER[lot.src]
	end
	local function valued(why)
		return why ~= "paused" and not Session.TRANSFER[why]
	end
	-- Value of a set of quantities per lot ({[index or 0] = n}); nil if any
	-- nonzero part is unpriced, with that part's reason.
	local function value(parts)
		local total = 0
		for key, n in pairs(parts) do
			if n ~= 0 then
				local u = unit(key ~= 0 and key or nil)
				if u.v == nil then
					return nil, u.why
				end
				total = total + n * u.v
				status = Valuation.WorseStatus(status, u.st)
			end
		end
		return total
	end
	local net, consumed, byTr, sold = {}, {}, {}, {}
	local bySource, farmLots = {}, {}
	for i, lot in ipairs(lots) do
		if gain(lot) then
			net[i] = (net[i] or 0) + lot.q
			bySource[lot.src] = bySource[lot.src] or {}
			bySource[lot.src][i] = lot.q
		end
		if Session.FARM[lot.src] then
			farmLots[#farmLots + 1] = i
		end
	end
	for _, d in ipairs(it.draws) do
		local key = d.lot or 0
		if valued(d.why) then
			net[key] = (net[key] or 0) - d.n
		end
		if d.why == "consumed" then
			consumed[key] = (consumed[key] or 0) + d.n
		end
		if d.tr then
			byTr[d.tr] = byTr[d.tr] or {}
			byTr[d.tr][key] = (byTr[d.tr][key] or 0) + d.n
		end
		if d.why == "vendor-sale" and d.lot and Session.FARM[lots[d.lot].src] then
			sold[key] = (sold[key] or 0) + d.n
		end
	end
	row.contribution, row.unpricedReason = value(net)
	row.valueStatus = row.contribution and status or "incomplete"
	row.valueReason = row.unpricedReason or statusReason(status)
	row.consumedValue = value(consumed)
	row.inputValue = {}
	for tr, parts in pairs(byTr) do
		row.inputValue[tr] = value(parts) or false
	end
	row.sourceValue = {}
	for src, parts in pairs(bySource) do
		row.sourceValue[src] = value(parts) or false
	end
	-- Output lots of each observed transformation.
	row.outputValue = {}
	for i, lot in ipairs(lots) do
		if lot.tr then
			local v = value({ [i] = lot.q })
			local prev = row.outputValue[lot.tr]
			row.outputValue[lot.tr] = (v and prev ~= false) and ((prev or 0) + v) or false
		end
	end
	-- Farmed copies, for the intact/DE comparison: value as found, the DE model
	-- captured with each pickup, and the effect of selling them.
	local f = { qty = 0, intact = 0, deMin = 0, deMax = 0, deExp = 0, expOK = true }
	for _, i in ipairs(farmLots) do
		local lot = lots[i]
		f.qty = f.qty + lot.q
		local u = unit(i)
		f.intact = (f.intact and u.v) and f.intact + lot.q * u.v or nil
		f.reason = f.reason or (not u.v and u.why) or nil
		local val = lot.val
		if val and val.deMin then
			f.deMin, f.deMax = f.deMin and f.deMin + lot.q * val.deMin, f.deMax and f.deMax + lot.q * val.deMax
			if val.deExp then
				f.deExp = f.deExp + lot.q * val.deExp
			else
				f.expOK = false
			end
		elseif val then
			f.deMin, f.deMax, f.deMissing = nil, nil, true -- no DE model at pickup
		else
			f.legacy = (f.legacy or 0) + lot.q -- no pickup values at all
		end
	end
	f.soldEffect = 0
	for key, n in pairs(sold) do
		local u = unit(key)
		local lot = lots[key]
		local vend = (lot.val and lot.val.vend) or info.sellPrice
		if u.v and vend then
			f.soldEffect = f.soldEffect + n * (vend - u.v)
		else
			f.soldEffect = nil
			break
		end
	end
	row.farm = f
	-- AH alternative for the gained units: each at its pickup quote.
	if BOUND[info.bindType] then
		row.ahReason = "bound: not auctionable"
	else
		local total, priced, age, ageUnknown, missing = 0, 0, nil, false, 0
		for _, lot in ipairs(lots) do
			if gain(lot) then
				local qu
				if lot.val then
					qu = lot.val.ah and { unit = lot.val.ah, ageDays = lot.val.ahAge }
				else
					qu = env.quote(id, it.link)
				end
				if qu and qu.unit then
					total, priced = total + lot.q * qu.unit, priced + lot.q
					if qu.ageDays == nil then
						ageUnknown = true
					elseif not age or qu.ageDays > age then
						age = qu.ageDays
					end
				else
					missing = missing + lot.q
				end
			end
		end
		if priced > 0 then
			row.ahTotal, row.ahUnit = total, total / priced
			row.ahAgeDays = (not ageUnknown) and age or nil
			row.ahProvider = "Auctionator"
			row.ahPartial = missing > 0 and missing or nil
		else
			local qu = env.quote(id, it.link)
			if row.gained == 0 and qu and qu.unit then
				row.ahUnit, row.ahAgeDays, row.ahProvider = qu.unit, qu.ageDays, qu.provider
			else
				row.ahReason = missing > 0 and "no AH quote at pickup" or "no AH quote"
			end
		end
	end
	return row
end

local function deEstimate(id, info, env)
	local facts = ns.Copy(info)
	facts.itemID = id
	local rule, why = Rules.ForItem(facts)
	if not rule then
		return nil, why
	end
	local quotes = {}
	for _, mat in ipairs(Rules.Outputs(rule)) do
		quotes[mat] = env.quote(mat)
	end
	local res = Valuation.Disenchant(rule, quotes, { feeBps = env.feeBps, feeSource = env.feeSource, maxAgeDays = env.maxAgeDays })
	return res
end
Report.DEEstimate = deEstimate

function Report.Build(s, env)
	local now = env.now
	local active, dead = s:ActiveSeconds(now)
	local alive = active - dead
	local R = {
		session = s,
		state = s.state,
		label = s:Label(),
		active = active,
		dead = dead,
		alive = alive,
		warming = active < 60,
		rows = {},
		byID = {},
		coverage = { unpriced = {}, stale = {}, pending = 0 },
	}
	local cov = R.coverage
	local vendorPart, ahPart, inventory = 0, 0, 0
	for _, id in ipairs(ns.SortedKeys(s.items)) do
		local it = s.items[id]
		if sum(it.inBy) > 0 or sum(it.outBy) > 0 then
			local row = itemRow(s, id, it, env, active)
			R.rows[#R.rows + 1] = row
			R.byID[id] = row
			if row.contribution then
				inventory = inventory + row.contribution
				if row.basis == "Vendor" then
					vendorPart = vendorPart + row.contribution
				elseif row.basis == "AH" then
					ahPart = ahPart + row.contribution
				end
				if row.valueStatus == "stale" or row.valueStatus == "unknown-age" then
					cov.stale[#cov.stale + 1] = id
				end
			else
				cov.unpriced[#cov.unpriced + 1] = id
				if row.valueStatus == "pending" then
					cov.pending = cov.pending + 1
				end
			end
		end
	end
	table.sort(R.rows, function(a, b)
		if a.gained ~= b.gained then
			return a.gained > b.gained
		end
		return a.name < b.name
	end)

	-- Wallet: recorded flows only; changes while paused are not part of the run.
	local m = s.money
	local walletIn, walletOut = sum(m.inBy), sum(m.outBy)
	R.wallet = { inBy = m.inBy, outBy = m.outBy, inTotal = walletIn, outTotal = walletOut, change = walletIn - walletOut }
	R.wallet.transfers = transferQty(m.inBy) - transferQty(m.outBy)
	R.wallet.unclassifiedIn = m.inBy.unclassified or 0
	R.wallet.unclassifiedOut = m.outBy.unclassified or 0
	R.inventory = inventory
	R.vendorPart, R.ahPart = vendorPart, ahPart
	R.net = R.wallet.change - R.wallet.transfers + inventory
	R.complete = #cov.unpriced == 0
	R.netPerHour = ns.PerHour(R.net, active)
	R.netPerAliveHour = alive > 0 and ns.PerHour(R.net, alive) or nil
	R.vendorPerHour = ns.PerHour(vendorPart, active)
	R.ahPerHour = ns.PerHour(ahPart, active)
	R.walletPerHour = ns.PerHour(R.wallet.change, active)

	-- Attribution coverage.
	local unknownIn, unclassifiedOut = 0, 0
	for _, row in ipairs(R.rows) do
		unknownIn = unknownIn + (row.inBy.unknown or 0)
		unclassifiedOut = unclassifiedOut + (row.outBy.unclassified or 0)
	end
	cov.unknownIn, cov.unclassifiedOut = unknownIn, unclassifiedOut

	-- Materials & professions: physical yields by canonical source.
	R.groups = {}
	for _, src in ipairs(Report.MATERIAL_GROUPS) do
		local g = { source = src, label = Report.SOURCE_LABEL[src], rows = {}, total = 0 }
		for _, row in ipairs(R.rows) do
			local q = row.inBy[src]
			if q and q > 0 then
				g.rows[#g.rows + 1] = { row = row, qty = q, perHour = ns.PerHour(q, active), prof = src == "crafting" and row.prof or nil }
				g.total = g.total + q
			end
		end
		if #g.rows > 0 then
			R.groups[#R.groups + 1] = g
		end
	end

	-- Consumables: anything observed being used, plus consumable-class items.
	R.consumables = {}
	for _, row in ipairs(R.rows) do
		local used = row.outBy.consumed or 0
		if used > 0 or (row.info and row.info.classID == 0) then
			R.consumables[#R.consumables + 1] = {
				row = row,
				used = used,
				usePerHour = ns.PerHour(used, active),
				spent = row.consumedValue,
			}
		end
	end

	-- Disenchanting: observed transformations.
	R.transforms = {}
	for _, id in ipairs(ns.SortedKeys(s.transforms)) do
		local tr = s.transforms[id]
		local t = { tr = tr, outputs = {}, outputValue = 0 }
		local complete = true
		for mat, q in pairs(tr.outputs) do
			local mrow = R.byID[mat]
			local v = mrow and mrow.outputValue and mrow.outputValue[id]
			t.outputs[#t.outputs + 1] = { itemID = mat, qty = q, value = v or nil }
			if v then
				t.outputValue = t.outputValue + v
			else
				complete = false
			end
		end
		if not tr.input then
			t.confidence = next(tr.outputs) and "input unidentified" or "no input or output observed"
		elseif not next(tr.outputs) then
			t.confidence = "no output observed"
		elseif tr.input.ambiguous then
			t.confidence = "linked; found vs other copies ambiguous"
		else
			t.confidence = "linked"
		end
		if tr.input then
			local irow = R.byID[tr.input.itemID]
			t.inputValue = (irow and irow.inputValue and irow.inputValue[id]) or nil
			local info = env.info(tr.input.itemID, tr.input.link)
			if info then
				t.model = deEstimate(tr.input.itemID, info, env)
			end
		end
		t.valueComplete = complete
		R.transforms[#R.transforms + 1] = t
	end

	R.scenarios = Report.Scenarios(R, s, env)
	R.deaths = s.deaths
	R.deadShare = active > 0 and dead / active or nil
	return R
end

-- Sell-intact versus DE-all-eligible-gear what-ifs over the same farmed gear,
-- the same active time and the same recorded common costs.
function Report.Scenarios(R, s, env)
	local S = { gear = {}, excluded = 0, incomplete = false, notes = {} }
	-- Common = actual net minus the disposal effects of farmed gear (its linked
	-- disenchants and vendor sales), so neither route double counts them.
	local effects = 0
	for _, t in ipairs(R.transforms) do
		local inp = t.tr.input
		if inp and inp.ambiguous then
			-- Unknown whether a farmed copy was disenchanted: the cohort itself
			-- is uncertain.
			S.incomplete = true
			S.ambiguousInputs = (S.ambiguousInputs or 0) + 1
		end
		if inp and inp.found then
			if t.inputValue and t.valueComplete then
				effects = effects + t.outputValue - t.inputValue
			else
				S.incomplete = true
			end
		end
	end
	local intactGear, deMin, deMax, deExp = 0, 0, 0, 0
	local expOK = true
	for _, row in ipairs(R.rows) do
		if isGear(row.info) and row.farmIn > 0 then
			local g = { row = row, qty = row.farmIn }
			local f = row.farm
			if f.soldEffect then
				effects = effects + f.soldEffect
			else
				S.incomplete = true
			end
			g.intact = f.intact
			if not g.intact then
				S.incomplete = true
				g.reason = f.reason or row.valueReason
			end
			local res, why = deEstimate(row.itemID, row.info, env)
			if res and not f.legacy then
				-- Modeled with the material quotes captured when each copy dropped.
				if f.deMissing or f.deMin == nil then
					res = { rule = res.rule, status = "incomplete" }
				else
					res = { rule = res.rule, status = "ok", atPickup = true, netMin = f.deMin / f.qty, netMax = f.deMax / f.qty,
						netExp = f.expOK and f.deExp / f.qty or nil }
				end
			end
			if not res then
				g.deReason = why
				S.excluded = S.excluded + 1
			elseif res.netMin == nil then
				g.deReason = res.status == "no-fee" and "AH cut unknown" or (res.status == "incomplete" and not res.outcomes and "no DE model at pickup" or "DE material prices missing")
				g.de = res
				S.incomplete = true
			else
				g.de = res
				g.deMin, g.deMax = res.netMin * row.farmIn, res.netMax * row.farmIn
				g.deExp = res.netExp and res.netExp * row.farmIn or nil
				if g.intact then
					g.diffMin, g.diffMax = g.deMin - g.intact, g.deMax - g.intact
					intactGear = intactGear + g.intact
					deMin, deMax = deMin + g.deMin, deMax + g.deMax
					if g.deExp then
						deExp = deExp + g.deExp
					else
						expOK = false
					end
				end
			end
			S.gear[#S.gear + 1] = g
		end
	end
	if not R.complete then
		S.incomplete = true
	end
	S.common = R.net - effects
	S.intact = S.common
	S.deMin = S.common - intactGear + deMin
	S.deMax = S.common - intactGear + deMax
	if expOK and #S.gear > 0 then
		S.deExp = S.common - intactGear + deExp
	end
	S.intactPerHour = ns.PerHour(S.intact, R.active)
	S.deMinPerHour = ns.PerHour(S.deMin, R.active)
	S.deMaxPerHour = ns.PerHour(S.deMax, R.active)
	S.diffMin, S.diffMax = S.deMin - S.intact, S.deMax - S.intact
	S.source = Rules.SOURCE_NOTE
	return S
end

------------------------------------------------------------------------------
-- Frozen valuation for stopped reports
------------------------------------------------------------------------------

-- Captures every lookup the report uses so history is never silently repriced.
function Report.Snapshot(s, env)
	local snap = { items = {}, quotes = {}, linkQuotes = {}, feeBps = env.feeBps, feeSource = env.feeSource, maxAgeDays = env.maxAgeDays, at = env.now }
	local function keepQuote(id, link)
		if link then
			snap.linkQuotes[link] = ns.Copy(env.quote(id, link))
		end
		if snap.quotes[id] == nil then
			snap.quotes[id] = ns.Copy(env.quote(id)) or false
		end
	end
	local function keep(id, link)
		if snap.items[id] then
			return
		end
		local info = env.info(id, link)
		local disp = info and env.disposition(id, info)
		snap.items[id] = { info = ns.Copy(info), disposition = disp }
		keepQuote(id, link)
		if info and isGear(info) then
			local facts = ns.Copy(info)
			facts.itemID = id
			local rule = Rules.ForItem(facts)
			if rule then
				for _, mat in ipairs(Rules.Outputs(rule)) do
					keepQuote(mat)
				end
			end
		end
	end
	for id, it in pairs(s.items) do
		keep(id, it.link)
	end
	for _, tr in pairs(s.transforms) do
		for mat in pairs(tr.outputs) do
			keep(mat)
		end
		if tr.input then
			keep(tr.input.itemID, tr.input.link)
		end
	end
	return snap
end

function Report.SnapshotEnv(snap, now)
	return {
		now = now,
		frozen = true,
		feeBps = snap.feeBps,
		feeSource = snap.feeSource,
		maxAgeDays = snap.maxAgeDays,
		info = function(id)
			local e = snap.items[id]
			return e and e.info
		end,
		quote = function(id, link)
			if link and snap.linkQuotes[link] then
				return snap.linkQuotes[link]
			end
			return snap.quotes[id] or nil
		end,
		disposition = function(id, info)
			local e = snap.items[id]
			return (e and e.disposition) or Report.DefaultDisposition(info)
		end,
	}
end

------------------------------------------------------------------------------
-- Compact summaries and Zone/Area history
------------------------------------------------------------------------------

-- The headline numbers saved with a run (frozen at Stop, refreshed as a live
-- estimate on logout) so history and the external archive need not reprice.
function Report.Summary(R, live)
	local c = R.coverage
	local sc = R.scenarios
	return {
		live = live or nil,
		active = R.active,
		dead = R.dead,
		net = R.net,
		netPerHour = R.netPerHour,
		netPerAliveHour = R.netPerAliveHour,
		wallet = R.wallet.change,
		transfers = R.wallet.transfers,
		inventory = R.inventory,
		ahPart = R.ahPart,
		vendorPart = R.vendorPart,
		complete = R.complete,
		unpriced = #c.unpriced,
		stale = #c.stale,
		unknownIn = c.unknownIn,
		unclassifiedOut = c.unclassifiedOut,
		deaths = R.deaths.count,
		intact = sc.intact,
		deMin = sc.deMin,
		deMax = sc.deMax,
		scenariosComplete = not sc.incomplete,
	}
end

-- Groups runs by their originating Zone and Area pair (the caller passes one
-- character's runs). Same-named areas in different zones stay separate, and so
-- do different areas of one zone. Each entry is { session, summary, index }
-- where index is the history position (nil for the current run).
-- summarize(session) -> summary or nil.
function Report.AreaGroups(entries, summarize)
	local groups, byKey = {}, {}
	for _, e in ipairs(entries) do
		local s = e.session
		local key = s:AreaKey()
		local g = byKey[key]
		if not g then
			g = { key = key, zone = s.zone, area = s.area, runs = {}, active = 0, net = 0, complete = true, deaths = 0 }
			byKey[key] = g
			groups[#groups + 1] = g
		end
		local sum = summarize(s)
		g.runs[#g.runs + 1] = { session = s, summary = sum, index = e.index }
		if sum then
			g.active = g.active + (sum.active or 0)
			g.deaths = g.deaths + (sum.deaths or 0)
			if sum.net then
				g.net = g.net + sum.net
			end
			if not sum.complete then
				g.complete = false
			end
		else
			g.complete = false
		end
	end
	for _, g in ipairs(groups) do
		g.netPerHour = ns.PerHour(g.net, g.active)
		table.sort(g.runs, function(a, b)
			return (a.session.startedAt or 0) > (b.session.startedAt or 0)
		end)
		g.latest = g.runs[1].session.startedAt or 0
	end
	table.sort(groups, function(a, b)
		return a.latest > b.latest
	end)
	return groups
end
