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
--   legacyFeeBps: the retired AH cut setting, for runs recorded before
--                 best-route valuation (feeBps when absent),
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
-- Returns value (copper, may be fractional), status, reason,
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
	local legacyFee = env.legacyFeeBps or env.feeBps
	if val then
		if not val.ah then
			return nil, "incomplete", "no AH quote at pickup", disp
		end
		q, fee = { unit = val.ah, ageDays = val.ahAge }, val.feeBps or legacyFee
	else
		q, fee = env.quote(id, link), legacyFee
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

-- Flows that change the estimate: gains are acquisitions (not opening or
-- paused stock, not transfers); outflows are valued unless paused or transfers.
local function gain(lot)
	return lot.src ~= "opening" and lot.src ~= "paused" and not Session.TRANSFER[lot.src]
end
local function valued(why)
	return why ~= "paused" and not Session.TRANSFER[why]
end

-- flows: list to append the item's timed contributions to (see Report.Build),
-- nil if the run has no timed facts; since: the earliest offset kept.
local function itemRow(s, id, it, env, active, flows, since)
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
		if flows then
			-- Unpriced: a window is incomplete if its flows of the item do not net to zero.
			local uk = id .. ":p"
			for _, lot in ipairs(Session.Lots(it)) do
				if lot.t and lot.t >= since and gain(lot) then
					flows[#flows + 1] = { t = lot.t, id = id, q = lot.q, src = lot.src, uk = uk }
				end
			end
			for _, d in ipairs(it.draws) do
				if d.t and d.t >= since and valued(d.why) then
					flows[#flows + 1] = { t = d.t, id = id, q = -d.n, why = d.why, uk = uk }
				end
			end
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
	-- The same net as timed contributions, each at its own lot's unit value.
	-- An unpriced one carries its lot key instead: a window is incomplete only
	-- if that lot's flows inside it do not net to zero.
	if flows then
		local function emit(t, key, n, f)
			local u = unit(key ~= 0 and key or nil)
			f.t, f.id, f.q = t, id, n
			if u.v == nil then
				f.uk = id .. ":" .. tostring(key)
			else
				f.v = n * u.v
			end
			flows[#flows + 1] = f
		end
		for i, lot in ipairs(lots) do
			if gain(lot) and lot.t and lot.t >= since then
				emit(lot.t, i, lot.q, { src = lot.src, tr = lot.tr })
			end
		end
		for j, d in ipairs(it.draws) do
			if valued(d.why) and d.t and d.t >= since then
				emit(d.t, drawKey(j, d), -d.n, { why = d.why, tr = d.tr })
			end
		end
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
	-- Also the priced quantity per pickup route, whether priced lots differ in
	-- unit value, and their valuation notes (e.g. a DE range at its low end).
	local acqValue, acqUnknown = 0, 0
	local acqRoutes, acqNotes, firstUnit, varied = {}, {}, nil, false
	for i, lot in ipairs(lots) do
		if Report.ACQUIRED[lot.src] then
			local u = unit(i)
			if u.v then
				acqValue = acqValue + lot.q * u.v
				if u.route then
					acqRoutes[u.route] = (acqRoutes[u.route] or 0) + lot.q
				end
				if u.why then
					acqNotes[u.why] = true
				end
				if firstUnit == nil then
					firstUnit = u.v
				elseif u.v ~= firstUnit then
					varied = true
				end
			else
				acqUnknown = acqUnknown + lot.q
			end
		end
	end
	row.acquiredValue, row.acquiredUnknown = acqValue, acqUnknown
	row.acquiredRoutes, row.acquiredNotes, row.acquiredVaried = acqRoutes, ns.SortedKeys(acqNotes), varied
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
-- client knew at pickup; env supplies the AH cut (0 since it was retired),
-- age limit and material quotes.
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
	local recent, flows
	local since = active - Session.LOOKBACK
	if rc then
		local from = math.max(active - Session.RECENT, rc.from)
		recent = { from = from, span = math.max(0, active - from) }
		recent.warming = recent.span < Session.RECENT
		-- Timed economic contributions (see Report.Window), and the earliest
		-- offset from which both item and cash flows are complete.
		flows = {}
		R.paceFrom = math.max(rc.from, rc.cover or rc.from)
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
			local row = itemRow(s, id, it, env, active, flows, since)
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
	if flows then
		for _, c in ipairs(rc.cash) do
			if c.t >= since then
				flows[#flows + 1] = { t = c.t, v = c.m, cash = true, why = c.why, re = c.re }
			end
		end
		for i, f in ipairs(flows) do
			f.n = i
		end
		table.sort(flows, function(a, b)
			if a.t ~= b.t then
				return a.t < b.t
			end
			return a.n < b.n
		end)
		R.flows = flows
		local w = Report.Window(R, recent.from, active)
		recent.net, recent.unpriced, recent.complete = w.net, w.unpriced, w.complete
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

------------------------------------------------------------------------------
-- Pace trend and rolling rate
------------------------------------------------------------------------------

-- Estimated net of the timed contributions with offsets in [a, b], or [a, b)
-- when openEnd is set: { net, unpriced = sorted item IDs, complete }.
function Report.Window(R, a, b, openEnd)
	local net, open, ids = 0, {}, {}
	for _, f in ipairs(R.flows or {}) do
		if f.t >= a and (f.t < b or (not openEnd and f.t == b)) then
			if f.v then
				net = net + f.v
			else
				open[f.uk] = (open[f.uk] or 0) + f.q
				ids[f.uk] = f.id
			end
		end
	end
	local seen, unpriced = {}, {}
	for uk, n in pairs(open) do
		if n ~= 0 and not seen[ids[uk]] then
			seen[ids[uk]] = true
			unpriced[#unpriced + 1] = ids[uk]
		end
	end
	table.sort(unpriced)
	return { net = net, unpriced = unpriced, complete = #unpriced == 0 }
end

-- Item units that moved in the rolling window [T-W, T] (Report.Window's
-- inclusive bounds), from the timed flows only: one group per item and
-- direction, gains and removals kept apart, cash excluded. groups[k] = { id,
-- q (signed units), v (signed sum of the captured values known, nil when none
-- is), known and unknown (units with and without a captured value), mag
-- (summed |captured value| of its valued flows) }, largest captured value
-- first, then quantity, name and ID. nil when the run has no timed flows.
-- Memoized on R.
function Report.ItemFlow(R, W, T)
	if not R.flows then
		return nil
	end
	R.itemFlows = R.itemFlows or {}
	local key = W .. ":" .. T
	if R.itemFlows[key] then
		return R.itemFlows[key]
	end
	local groups, byKey = {}, {}
	for _, f in ipairs(R.flows) do
		if f.t > T then
			break
		end
		if f.t >= T - W and not f.cash and f.q and f.q ~= 0 then
			local k = f.id .. (f.q > 0 and "+" or "-")
			local e = byKey[k]
			if not e then
				e = { id = f.id, q = 0, mag = 0, known = 0, unknown = 0 }
				byKey[k] = e
				groups[#groups + 1] = e
			end
			e.q = e.q + f.q
			if f.v then
				e.v = (e.v or 0) + f.v
				e.known = e.known + math.abs(f.q)
				e.mag = e.mag + math.abs(f.v)
			else
				e.unknown = e.unknown + math.abs(f.q)
			end
		end
	end
	local function name(id)
		local row = R.byID and R.byID[id]
		return row and row.name or ""
	end
	table.sort(groups, function(a, b)
		if a.mag ~= b.mag then
			return a.mag > b.mag
		end
		if math.abs(a.q) ~= math.abs(b.q) then
			return math.abs(a.q) > math.abs(b.q)
		end
		if a.id ~= b.id then
			local na, nb = name(a.id), name(b.id)
			if na ~= nb then
				return na < nb
			end
			return a.id < b.id
		end
		return a.q > b.q
	end)
	R.itemFlows[key] = groups
	return groups
end

-- Pace trend window lengths (seconds) and the change below which it is flat.
Report.TREND_WINDOWS = { 60, 300, 600 }
Report.TREND_FLAT = 100 -- copper per hour: 1 silver/h

-- The estimated net per hour of the last W active seconds against the W
-- before them: previous [T-2W, T-W), current [T-W, T]. Memoized on R.
-- state: "up" | "down" | "flat" | "partial" (unpriced flows in either window) |
-- "warming" (fewer than 2W covered yet) | "unavailable" (never will be).
function Report.Trend(R, W)
	R.trends = R.trends or {}
	if R.trends[W] then
		return R.trends[W]
	end
	local T = R.active
	local tr = { window = W, need = 2 * W }
	R.trends[W] = tr
	if not R.flows then
		tr.state, tr.reason = "unavailable", "recorded before recent pace tracking"
		return tr
	end
	tr.have = math.max(0, T - R.paceFrom)
	if T - 2 * W < R.paceFrom then
		if R.state ~= "stopped" then
			tr.state = "warming"
		else
			tr.state = "unavailable"
			tr.reason = R.paceFrom > (R.session.recent.from or 0) and "the run kept less timed cash detail than two windows"
				or "the run was shorter than two windows"
		end
		return tr
	end
	local function side(a, b, openEnd)
		local w = Report.Window(R, a, b, openEnd)
		w.from, w.to, w.perHour = a, b, w.net * 3600 / W
		return w
	end
	tr.prev = side(T - 2 * W, T - W, true)
	tr.cur = side(T - W, T)
	tr.delta = tr.cur.perHour - tr.prev.perHour
	if not (tr.prev.complete and tr.cur.complete) then
		tr.state = "partial"
	elseif math.abs(tr.delta) < Report.TREND_FLAT then
		tr.state = "flat"
	else
		tr.state = tr.delta > 0 and "up" or "down"
	end
	return tr
end

Report.SAMPLES = 120
Report.BUCKETS = 12

-- Rolling W-second estimated net per hour over the last 2W active seconds, for
-- the graph. points[k] = { t, rate (nil where the W seconds before t are not
-- covered), partial (unpriced flows in them) }; the last point is the trend's
-- current window. buckets[j] = { from, to, rate, ratePartial, partial,
-- entered, aged }: rate is the rolling rate at `to` (nil if not covered),
-- ratePartial whether that window holds unpriced flows, partial whether any
-- point in the bucket does; entered and aged are the contributions entering
-- the rolling window during the bucket and those leaving it (W seconds after
-- they happened), grouped per item and source or
-- reason (or cash category) and sign, with `effect` = value x 3600 / W, the
-- change to the rolling rate. Memoized on R.
function Report.Timeline(R, W)
	R.timelines = R.timelines or {}
	if R.timelines[W] then
		return R.timelines[W]
	end
	local T = R.active
	local span = 2 * W
	local tl = { window = W, from = T - span, to = T, points = {}, buckets = {} }
	R.timelines[W] = tl
	if not R.flows then
		tl.unavailable = R.recent.unavailable
		return tl
	end
	local flows, avail = R.flows, R.paceFrom
	local N = Report.SAMPLES
	local sum, add, rem, open, nOpen = 0, 1, 1, {}, 0
	local function touch(f, sign)
		if f.v then
			sum = sum + sign * f.v
		else
			local before = open[f.uk] or 0
			local after = before + sign * f.q
			open[f.uk] = after
			if before == 0 and after ~= 0 then
				nOpen = nOpen + 1
			elseif before ~= 0 and after == 0 then
				nOpen = nOpen - 1
			end
		end
	end
	for k = 0, N - 1 do
		local t = k == N - 1 and T or tl.from + span * k / (N - 1)
		while flows[add] and flows[add].t <= t do
			touch(flows[add], 1)
			add = add + 1
		end
		while rem < add and flows[rem].t < t - W do
			touch(flows[rem], -1)
			rem = rem + 1
		end
		local p = { t = t }
		if t - W >= avail then
			p.rate, p.partial = sum * 3600 / W, nOpen > 0
		end
		tl.points[k + 1] = p
	end
	-- The latest point is exactly the current window (no rolling rounding).
	local last = tl.points[N]
	if last.rate then
		local w = Report.Window(R, T - W, T)
		last.rate, last.partial = w.net * 3600 / W, not w.complete
	end
	local trend = Report.Trend(R, W)
	tl.prev = trend.prev and trend.prev.perHour or nil

	local B = Report.BUCKETS
	local bw = span / B
	for j = 1, B do
		tl.buckets[j] = { from = tl.from + (j - 1) * bw, to = j == B and T or tl.from + j * bw, entered = {}, aged = {}, byKey = {} }
	end
	local function bucketOf(t)
		if t < tl.from or t > T then
			return nil
		end
		return tl.buckets[math.min(B, math.floor((t - tl.from) / bw) + 1)]
	end
	local function group(b, list, f, tag)
		local sign = f.v and (f.v >= 0 and "+" or "-") or (f.q >= 0 and "u+" or "u-")
		local key = tag .. (f.cash and ("$" .. tostring(f.why) .. (f.re and "r" or "")) or (f.id .. ":" .. tostring(f.src or f.why))) .. sign
		local e = b.byKey[key]
		if not e then
			e = { id = f.id, cash = f.cash, why = f.why, src = f.src, re = f.re, q = 0, v = f.v and 0 or nil }
			b.byKey[key] = e
			list[#list + 1] = e
		end
		e.q = e.q + (f.q or 0)
		if f.v then
			e.v = e.v + f.v
			e.effect = e.v * 3600 / W
		end
	end
	for _, f in ipairs(flows) do
		local b = bucketOf(f.t)
		if b then
			group(b, b.entered, f, "e")
		end
		-- Leaves the rolling window once it is more than W seconds old.
		if f.t + W < T then
			b = bucketOf(f.t + W)
			if b then
				group(b, b.aged, f, "a")
			end
		end
	end
	local function order(a, b)
		if (a.effect ~= nil) ~= (b.effect ~= nil) then
			return a.effect ~= nil
		end
		if a.effect and math.abs(a.effect) ~= math.abs(b.effect) then
			return math.abs(a.effect) > math.abs(b.effect)
		end
		return tostring(a.id or a.why) < tostring(b.id or b.why)
	end
	for j, b in ipairs(tl.buckets) do
		b.byKey = nil
		table.sort(b.entered, order)
		table.sort(b.aged, order)
		b.gain, b.loss = 0, 0
		for _, e in ipairs(b.entered) do
			if e.effect and e.effect > 0 then
				b.gain = b.gain + e.effect
			elseif e.effect then
				b.loss = b.loss + e.effect
			end
		end
		-- The rolling rate at exactly the bucket's end, as the hover shows it.
		if b.to - W >= avail then
			local w = Report.Window(R, b.to - W, b.to)
			b.rate, b.ratePartial = w.net * 3600 / W, not w.complete or nil
		end
		for _, p in ipairs(tl.points) do
			if p.t >= b.from and p.t <= b.to and p.rate and p.partial then
				b.partial = true
			end
		end
	end
	return tl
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
-- { itemID, name, qty, value, unknown, known, unit, perHour, valuePerHour,
--   stackSize, stacksPerHour, row }. `value` is the captured pickup value of
-- the priced copies (nil when none is priced); `unit` is its average over the
-- `known` priced copies, never over unpriced ones.
function Report.Acquired(R)
	local out = {}
	for _, row in ipairs(R.rows) do
		local qty = row.acquiredQty or 0
		if qty > 0 then
			local perHour = ns.PerHour(qty, R.active)
			local unknown = row.acquiredUnknown or qty
			local value = unknown < qty and (row.acquiredValue or 0) or nil
			local known = math.max(0, qty - unknown)
			out[#out + 1] = {
				itemID = row.itemID,
				name = (row.info and row.info.name) or row.name,
				qty = qty,
				value = value,
				unknown = unknown,
				known = known,
				unit = value and known > 0 and value / known or nil,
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
	local snap = { items = {}, quotes = {}, linkQuotes = {}, feeBps = env.feeBps, feeSource = env.feeSource, maxAgeDays = env.maxAgeDays, at = env.now,
		legacyFeeBps = env.legacyFeeBps }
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
		legacyFeeBps = snap.legacyFeeBps, -- older snapshots: their feeBps was that setting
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
