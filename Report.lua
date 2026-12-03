local _, ns = ...

-- One report model for the live tally, the Stop report and history. Pure: it
-- reads a session and an environment of lookups and never changes either.
--
-- env = {
--   now,
--   info(itemID, link) -> { name, quality, stackSize, sellPrice, classID,
--                           subclassID, itemLevel, equipLoc, bindType } | nil,
--   quote(itemID, link) -> { unit, ageDays, provider } | nil,
--   disposition(itemID, info) -> "AH" | "Vendor", explicit  (runs recorded
--                                 before best-route valuation only),
--   feeBps, feeSource, maxAgeDays,
-- }
--
-- Estimated net value = recorded wallet change - net cash transfers + the
-- valued per-item resource change (in - out, transfers and AH escrow
-- excluded; see Session.TRANSFER). Each copy keeps the unit value of the lot
-- it came from (see Report.LotValue) for both of its sides, so a found-and-used
-- potion nets to zero, a bought-and-used material is charged once (its cash),
-- and opening stock is valued once, when it leaves.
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
	["ah-purchase"] = "AH purchase",
	["ah-owned"] = "AH delivery not matched to a payment this session",
	["ah-return"] = "AH listing returned",
	cod = "COD purchase",
	mail = "Mail",
	bank = "Bank",
	trade = "Trade",
	unknown = "Unknown source",
}
Report.MATERIAL_GROUPS = { "skinning", "mining", "herbalism", "fishing", "disenchant", "crafting", "loot", "unknown" }
-- Sources of items acquired this session, for per-item rates and ranking.
-- Purchases and transfers are not acquisitions; opening and paused stock never
-- reach these sources. Unknown-source gains count under that honest label.
Report.ACQUIRED = { loot = true, skinning = true, mining = true, herbalism = true, fishing = true, disenchant = true, crafting = true, unknown = true }

local BOUND = Valuation.BOUND

local function isGear(info)
	return info and (info.classID == 2 or info.classID == 4)
end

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

-- Best-route inputs from the facts captured with a lot (see Session valuation
-- lots), completed only by static item data that was not loaded at pickup.
local function pickupFacts(val, info, env)
	return {
		info = info,
		vend = val.vend,
		ah = val.ah and { unit = val.ah, ageDays = val.ahAge } or nil,
		feeBps = val.feeBps,
		maxAgeDays = env.maxAgeDays,
		deOn = val.deOn,
		deModel = val.deModel,
		de = val.deMin and { netMin = val.deMin, netMax = val.deMax, netExp = val.deExp, status = val.deSt } or nil,
	}
end

local function bestValue(b)
	if not b.route then
		return nil, "incomplete", b.why, nil, b.gap
	end
	return b.unit, b.st or "ok", b.why or statusReason(b.st), b.route, b.gap
end

-- Unit value of one valuation lot (see Session).
-- * A lot captured with best-route valuation (`val.best`) keeps the route and
--   unit chosen at pickup; one picked up before its item data loaded is decided
--   from its own pickup facts. A missing pickup price stays missing.
-- * Without pickup values (opening or paused stock, or nil for a draw with no
--   lot) a best-route run takes the best vendor/AH value from env's current or
--   frozen quote. Disenchanting is never assumed for stock that was not picked up.
-- * Runs recorded before best-route valuation keep their AH/Vendor basis `disp`.
-- Returns value (copper, may be fractional after the cut), status, reason,
-- route, gap (routes that could not be evaluated).
function Report.LotValue(id, link, lot, info, disp, env, best)
	local val = lot and lot.val
	if val and val.best then
		if val.route then
			return val.unit, val.st or "ok", val.why or statusReason(val.st), val.route, val.gap
		end
		return bestValue(Valuation.Best(pickupFacts(val, info, env)))
	end
	if not val and best then
		return bestValue(Valuation.Best({ info = info, ah = env.quote(id, link), feeBps = env.feeBps, maxAgeDays = env.maxAgeDays }))
	end
	if disp == "Vendor" then
		local v = (val and val.vend) or info.sellPrice
		if type(v) ~= "number" then
			return nil, "pending", "vendor price unknown", disp
		end
		return v, "ok", v == 0 and "no vendor value" or nil, disp
	end
	if BOUND[info.bindType] then
		return nil, "incomplete", "bound: not auctionable", disp
	end
	local q, fee
	if val then
		if not val.ah then
			return nil, "incomplete", "no AH quote at pickup", disp
		end
		q, fee = { unit = val.ah, ageDays = val.ahAge }, val.feeBps or env.feeBps
	else
		q, fee = env.quote(id, link), env.feeBps
	end
	local st = quoteStatus(q, env)
	if st == "incomplete" then
		return nil, "incomplete", "no AH quote", disp
	end
	if fee == nil then
		return nil, "no-fee", "AH cut unknown", disp
	end
	return Money.Net(q.unit, fee), st, statusReason(st), disp
end

-- Unit value of a lot as an intact sale (vendor or AH), for the intact/DE
-- comparison: a lot valued by its DE route at pickup is re-decided without it.
local function intactValue(id, link, lot, info, disp, env, best)
	local val = lot and lot.val
	if val and val.best and val.route == "DE" then
		local f = pickupFacts(val, info, env)
		f.deOn = false
		return bestValue(Valuation.Best(f))
	end
	return Report.LotValue(id, link, lot, info, disp, env, best)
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

local function acquiredQty(it)
	local n = 0
	for src, q in pairs(it.inBy) do
		if Report.ACQUIRED[src] then
			n = n + q
		end
	end
	return n
end

-- recentFrom: active-time offset where the recent window starts, nil if the
-- run has no recent pace.
local function itemRow(s, id, it, env, active, recentFrom)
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
		acquiredQty = acquiredQty(it),
	}
	row.net = row.inQty - row.outQty
	row.listed = s:Listed(id)
	row.ahSold = it.ahSold or 0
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
		row.acquiredValue, row.acquiredUnknown = 0, row.acquiredQty
		if row.resourceNet == 0 then
			row.contribution, row.parts = 0, {}
		end
		if recentFrom then
			-- Only flows inside the window matter; any nonzero one is unpriced.
			local n = 0
			for _, lot in ipairs(Session.Lots(it)) do
				if lot.t and lot.t >= recentFrom and lot.src ~= "opening" and lot.src ~= "paused" and not Session.TRANSFER[lot.src] then
					n = n + lot.q
				end
			end
			for _, d in ipairs(it.draws) do
				if d.t and d.t >= recentFrom and d.why ~= "paused" and not Session.TRANSFER[d.why] then
					n = n - d.n
				end
			end
			row.recentValue = n == 0 and 0 or nil
		end
		return row
	end
	local best = s.valuation == "best"
	local disp = env.disposition(id, info)
	row.disposition = disp
	row.vendorUnit = info.sellPrice
	row.vendorTotal = info.sellPrice and info.sellPrice * row.gained
	local lots = Session.Lots(it)
	local units = {}
	local status = "ok"
	-- Key of a draw's value: its lot, or the draw itself ("d" .. index) when
	-- it carries the value captured as it left a lot without pickup values.
	local function drawKey(j, d)
		if d.val and not (d.lot and lots[d.lot].val) then
			return "d" .. j
		end
		return d.lot or 0
	end
	local function unit(i)
		local key = i or 0
		local u = units[key]
		if u == nil then
			local lot = i and lots[i]
			if type(i) == "string" then
				lot = { val = it.draws[tonumber(i:sub(2))].val }
			end
			local v, st, why, route, gap = Report.LotValue(id, it.link, lot, info, disp, env, best)
			u = { v = v, st = st, why = why, route = route, gap = gap }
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
	-- nonzero part is unpriced, with that part's reason. `byRoute`, if given,
	-- collects the value per valuation route.
	local function value(parts, byRoute)
		local total = 0
		for key, n in pairs(parts) do
			if n ~= 0 then
				local u = unit(key ~= 0 and key or nil)
				if u.v == nil then
					return nil, u.why
				end
				total = total + n * u.v
				status = Valuation.WorseStatus(status, u.st)
				if byRoute and u.route then
					byRoute[u.route] = (byRoute[u.route] or 0) + n * u.v
				end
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
	for j, d in ipairs(it.draws) do
		local key = drawKey(j, d)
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
			sold[d.lot] = (sold[d.lot] or 0) + d.n
		end
	end
	local parts = {}
	row.contribution, row.unpricedReason = value(net, parts)
	-- The same net, limited to flows inside the recent window.
	if recentFrom then
		local recent = {}
		for i, lot in ipairs(lots) do
			if gain(lot) and lot.t and lot.t >= recentFrom then
				recent[i] = (recent[i] or 0) + lot.q
			end
		end
		for j, d in ipairs(it.draws) do
			if valued(d.why) and d.t and d.t >= recentFrom then
				local key = drawKey(j, d)
				recent[key] = (recent[key] or 0) - d.n
			end
		end
		local saved = status
		row.recentValue = value(recent)
		status = saved
	end
	row.valueStatus = row.contribution and status or "incomplete"
	row.valueReason = row.unpricedReason or statusReason(status)
	if row.contribution then
		row.parts = parts
	end
	-- Route each gained unit was valued by, and routes that could not be evaluated.
	local routes, gaps = {}, {}
	for i, lot in ipairs(lots) do
		if gain(lot) then
			local u = unit(i)
			if u.route then
				routes[u.route] = (routes[u.route] or 0) + lot.q
			end
			if u.v and u.gap then
				gaps[u.gap] = true
			end
			if u.st == "ok" and u.why and not row.valueReason then
				row.valueReason = u.why -- e.g. a DE range valued at its low end
			end
		end
	end
	row.routes = routes
	-- Gross value acquired: each acquired lot at its pickup value, kept after
	-- the copies are sold or used. Unpriced units are counted, not zeroed.
	local acqValue, acqUnknown = 0, 0
	for i, lot in ipairs(lots) do
		if Report.ACQUIRED[lot.src] then
			local u = unit(i)
			if u.v then
				acqValue = acqValue + lot.q * u.v
			else
				acqUnknown = acqUnknown + lot.q
			end
		end
	end
	row.acquiredValue, row.acquiredUnknown = acqValue, acqUnknown
	local keys = ns.SortedKeys(next(routes) and routes or parts)
	row.basis = #keys == 1 and keys[1] or (#keys > 1 and "Mixed") or (not best and disp) or nil
	local gapKeys = ns.SortedKeys(gaps)
	row.gap = #gapKeys > 0 and table.concat(gapKeys, ", ") or nil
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
	-- Farmed copies, for the intact/DE comparison: their recorded value, their
	-- value as an intact sale, the DE model captured with each pickup, and the
	-- effect of selling them.
	local f = { qty = 0, recorded = 0, intact = 0, deMin = 0, deMax = 0, deExp = 0, expOK = true }
	for _, i in ipairs(farmLots) do
		local lot = lots[i]
		f.qty = f.qty + lot.q
		local u = unit(i)
		f.recorded = (f.recorded and u.v) and f.recorded + lot.q * u.v or nil
		local iv, _, iwhy = intactValue(id, it.link, lot, info, disp, env, best)
		f.intact = (f.intact and iv) and f.intact + lot.q * iv or nil
		f.reason = f.reason or (not iv and iwhy) or nil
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
		local lot = lots[key] -- farmed lots only: their own pickup values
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

-- The valuation facts of one acquisition and the best route chosen from them
-- (see Session valuation lots and Valuation.Best). info and quote are what the
-- client knew at pickup; env supplies the fee, age limit and material quotes.
-- deOn: whether disenchanting may be the chosen route for this pickup.
function Report.PickupValue(id, info, quote, env, deOn)
	local v = { ah = quote and quote.unit, ahAge = quote and quote.ageDays, vend = info and info.sellPrice, feeBps = env.feeBps, feeSource = env.feeSource,
		best = true, deOn = deOn and true or false }
	if info and isGear(info) then
		local res = deEstimate(id, info, env)
		v.deModel = res ~= nil or nil
		if res and res.netMin then
			v.deMin, v.deMax, v.deExp, v.deSt = res.netMin, res.netMax, res.netExp, res.status
		end
	end
	if info then
		local b = Valuation.Best(pickupFacts(v, info, env))
		v.route, v.unit, v.st, v.why, v.gap, v.deBasis = b.route or false, b.unit, b.st, b.why, b.gap, b.deBasis
	end
	return v
end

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
		coverage = { unpriced = {}, stale = {}, pending = 0, gaps = {} },
	}
	local cov = R.coverage
	-- Recent pace: the last Session.RECENT seconds of active recording time, or
	-- the tracked time so far while warming up.
	local rc = s.recent
	local recent
	if rc then
		local from = math.max(active - Session.RECENT, rc.from)
		recent = { from = from, span = math.max(0, active - from), net = 0, unpriced = {} }
		recent.warming = recent.span < Session.RECENT
		for _, c in ipairs(rc.cash) do
			if c.t >= from then
				recent.net = recent.net + c.m
			end
		end
	else
		recent = { unavailable = "recorded before recent pace tracking" }
	end
	R.recent = recent
	local vendorPart, ahPart, dePart, inventory = 0, 0, 0, 0
	-- AH escrow: copies listed now (still owned, valued as held) and sold.
	local ah = { listed = 0, sold = 0, pendingBuys = 0, pendingCash = 0 }
	for _, b in ipairs(s.ahBuys or {}) do
		ah.pendingBuys, ah.pendingCash = ah.pendingBuys + 1, ah.pendingCash + b.m
	end
	R.ah = ah
	for _, id in ipairs(ns.SortedKeys(s.items)) do
		local it = s.items[id]
		if sum(it.inBy) > 0 or sum(it.outBy) > 0 then
			local row = itemRow(s, id, it, env, active, recent.from)
			if recent.from then
				if row.recentValue then
					recent.net = recent.net + row.recentValue
				else
					recent.unpriced[#recent.unpriced + 1] = id
				end
			end
			R.rows[#R.rows + 1] = row
			R.byID[id] = row
			ah.listed = ah.listed + row.listed
			ah.sold = ah.sold + row.ahSold
			if row.contribution then
				inventory = inventory + row.contribution
				vendorPart = vendorPart + (row.parts.Vendor or 0)
				ahPart = ahPart + (row.parts.AH or 0)
				dePart = dePart + (row.parts.DE or 0)
				if row.valueStatus == "stale" or row.valueStatus == "unknown-age" then
					cov.stale[#cov.stale + 1] = id
				end
				if row.gap then
					cov.gaps[#cov.gaps + 1] = id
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
	-- Actual cash earned and spent, transfers and owned-stock cash excluded:
	-- what purchases, training, repairs and fees cost, and what sales paid.
	R.wallet.earned = walletIn - transferQty(m.inBy)
	R.wallet.spent = walletOut - transferQty(m.outBy)
	ah.prior = m.inBy["ah-prior"] or 0
	ah.unresolvedMail = (m.inBy["mail-unresolved"] or 0) + (m.outBy["mail-unresolved"] or 0)
	R.wallet.unclassifiedIn = m.inBy.unclassified or 0
	R.wallet.unclassifiedOut = m.outBy.unclassified or 0
	R.inventory = inventory
	R.vendorPart, R.ahPart, R.dePart = vendorPart, ahPart, dePart
	R.net = R.wallet.change - R.wallet.transfers + inventory
	R.complete = #cov.unpriced == 0
	R.netPerHour = ns.PerHour(R.net, active)
	if recent.from then
		recent.complete = #recent.unpriced == 0
		recent.perHour = ns.PerHour(recent.net, recent.span)
	end
	-- Price issues: distinct items unpriced, valued from a stale or undated
	-- quote, or valued without a route whose price was missing.
	local why, issues = {}, {}
	local function issue(list, key)
		for _, id in ipairs(list) do
			if not why[id] then
				why[id] = {}
				issues[#issues + 1] = id
			end
			why[id][key] = true
		end
	end
	issue(cov.unpriced, "unpriced")
	issue(cov.stale, "stale")
	issue(cov.gaps, "gap")
	table.sort(issues)
	cov.issues, cov.why = issues, why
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
	-- Trades move items and cash between players without a value: shown, but
	-- whatever they were worth is outside the estimate.
	local tradeQty = 0
	for _, row in ipairs(R.rows) do
		tradeQty = tradeQty + (row.inBy.trade or 0) + (row.outBy.trade or 0)
	end
	cov.trade = tradeQty > 0 or (m.inBy.trade or 0) + (m.outBy.trade or 0) > 0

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
			-- Copies valued by their DE route at pickup are held intact here.
			if f.recorded and f.intact then
				effects = effects + f.recorded - f.intact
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

-- Acquired items of report R ranked by gross value acquired: priced value
-- first (a partly priced item by its known subtotal), then items with no known
-- value, then quantity, name and item ID. One entry per item with
-- { itemID, name, qty, value, unknown, perHour, valuePerHour, stackSize,
--   stacksPerHour, row }.
function Report.Acquired(R)
	local out = {}
	for _, row in ipairs(R.rows) do
		local qty = row.acquiredQty or 0
		if qty > 0 then
			local perHour = ns.PerHour(qty, R.active)
			local unknown = row.acquiredUnknown or qty
			local value = unknown < qty and (row.acquiredValue or 0) or nil
			out[#out + 1] = {
				itemID = row.itemID,
				name = (row.info and row.info.name) or row.name,
				qty = qty,
				value = value,
				unknown = unknown,
				perHour = perHour,
				valuePerHour = value and ns.PerHour(value, R.active) or nil,
				stackSize = row.stackSize,
				stacksPerHour = row.stackSize and perHour and perHour / row.stackSize or nil,
				row = row,
			}
		end
	end
	table.sort(out, function(a, b)
		if (a.value ~= nil) ~= (b.value ~= nil) then
			return a.value ~= nil
		end
		if a.value and a.value ~= b.value then
			return a.value > b.value
		end
		if a.qty ~= b.qty then
			return a.qty > b.qty
		end
		if a.name ~= b.name then
			return a.name < b.name
		end
		return a.itemID < b.itemID
	end)
	return out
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
-- Compact summaries and session history
------------------------------------------------------------------------------

-- The headline numbers saved with a run (frozen at Stop, refreshed as a live
-- estimate on logout) so history need not reprice.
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
		dePart = R.dePart,
		complete = R.complete,
		unpriced = #c.unpriced,
		stale = #c.stale,
		unknownIn = c.unknownIn,
		unclassifiedOut = c.unclassifiedOut,
		spent = R.wallet.spent,
		earned = R.wallet.earned,
		listed = R.ah.listed,
		deaths = R.deaths.count,
		intact = sc.intact,
		deMin = sc.deMin,
		deMax = sc.deMax,
		scenariosComplete = not sc.incomplete,
	}
end

-- Session history: every Start-to-Stop run is its own entry, newest first,
-- wherever it was recorded. Each entry is { session, index } where index is the
-- history position (nil for the current run). summarize(session) -> summary or nil.
-- Returns { session, summary, index } in chronological order, newest first.
function Report.Sessions(entries, summarize)
	local list = {}
	for _, e in ipairs(entries) do
		list[#list + 1] = { session = e.session, summary = summarize(e.session), index = e.index }
	end
	table.sort(list, function(a, b)
		local ta, tb = a.session.startedAt or 0, b.session.startedAt or 0
		if ta ~= tb then
			return ta > tb
		end
		return tostring(a.session.id) > tostring(b.session.id)
	end)
	return list
end
