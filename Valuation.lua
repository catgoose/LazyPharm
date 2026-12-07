local _, ns = ...

-- Disenchant valuation (addon-local copy of the LazyProphets model). Pure:
-- callers pass quotes and options; nothing here reads WoW state.
local Valuation = {}
ns.Valuation = Valuation

local Money = ns.Money

local STATUS_RANK = { ok = 0, ["fee-assumed"] = 1, ["unknown-age"] = 2, stale = 3, ["no-fee"] = 4, incomplete = 5 }

-- An AH cut that was neither measured from an invoice nor set by the user is a
-- guess: net values are shown but never trusted (neutral colour, no green verdict).
local function feeStatus(opts)
	if opts.feeBps == nil then
		return "no-fee"
	end
	if opts.feeSource == "assumed" then
		return "fee-assumed"
	end
	return "ok"
end

local function worse(a, b)
	return (STATUS_RANK[b] or 0) > (STATUS_RANK[a] or 0) and b or a
end
Valuation.WorseStatus = worse

-- quote: { itemID, unit, provider, ageDays (nil = unknown), live }
function Valuation.QuoteStatus(quote, opts)
	if not quote or type(quote.unit) ~= "number" or quote.unit <= 0 then
		return "incomplete"
	end
	if quote.ageDays == nil then
		return "unknown-age"
	end
	if opts and opts.maxAgeDays and quote.ageDays > opts.maxAgeDays then
		return "stale"
	end
	return "ok"
end

-- Quantity distribution for one item line: explicit `dist` ({[qty]=p}) or, when
-- allowed, a uniform assumption over min..max. Returns dist, assumed.
local function distribution(line, opts)
	if line.dist then
		return line.dist, false
	end
	if line.min == line.max then
		return { [line.min] = 1 }, false
	end
	if opts.assumeUniform then
		local d, n = {}, line.max - line.min + 1
		for q = line.min, line.max do
			d[q] = 1 / n
		end
		return d, true
	end
	return nil, false
end

-- Values a disenchant rule. Outcomes are mutually exclusive: min/max are taken
-- across outcomes, never summed. Expected value is only produced when every
-- outcome chance and quantity distribution is known (or explicitly assumed).
function Valuation.Disenchant(rule, quotes, opts)
	opts = opts or {}
	local fee = opts.feeBps
	local res = {
		rule = rule,
		outcomes = {},
		missing = {},
		staleItems = {},
		status = "ok",
		feeBps = fee,
		feeSource = opts.feeSource,
	}
	local gMin, gMax, nMin, nMax
	local gExp, nExp = 0, 0
	local expectedOK, assumed, chanceSum = true, rule.chancesAssumed ~= false, 0
	local seenMissing = {}
	for _, outcome in ipairs(rule.outcomes) do
		local o = { chance = outcome.chance, lines = {} }
		local oGMin, oGMax, oNMin, oNMax, oGExp, oNExp = 0, 0, 0, 0, 0, 0
		local complete = true
		for _, line in ipairs(outcome.items) do
			local quote = quotes[line.itemID]
			local qs = Valuation.QuoteStatus(quote, opts)
			local l = { itemID = line.itemID, min = line.min, max = line.max, quote = quote, quoteStatus = qs }
			o.lines[#o.lines + 1] = l
			if qs == "incomplete" then
				complete = false
				if not seenMissing[line.itemID] then
					seenMissing[line.itemID] = true
					res.missing[#res.missing + 1] = line.itemID
				end
			else
				if qs == "stale" then
					res.staleItems[#res.staleItems + 1] = line.itemID
				end
				res.status = worse(res.status, qs)
				local unit = quote.unit
				oGMin = oGMin + line.min * unit
				oGMax = oGMax + line.max * unit
				if fee then
					oNMin = oNMin + Money.Net(line.min * unit, fee)
					oNMax = oNMax + Money.Net(line.max * unit, fee)
				end
				local dist, wasAssumed = distribution(line, opts)
				if dist then
					assumed = assumed or wasAssumed
					l.distAssumed = wasAssumed
					local ge, ne = 0, 0
					for q, p in pairs(dist) do
						ge = ge + p * q * unit
						if fee then
							ne = ne + p * Money.Net(q * unit, fee)
						end
					end
					oGExp, oNExp = oGExp + ge, oNExp + ne
				else
					expectedOK = false
				end
			end
		end
		if complete then
			o.grossMin, o.grossMax = oGMin, oGMax
			if fee then
				o.netMin, o.netMax = oNMin, oNMax
			end
			gMin = gMin and math.min(gMin, oGMin) or oGMin
			gMax = gMax and math.max(gMax, oGMax) or oGMax
			if fee then
				nMin = nMin and math.min(nMin, oNMin) or oNMin
				nMax = nMax and math.max(nMax, oNMax) or oNMax
			end
		end
		if outcome.chance == nil then
			expectedOK = false
		else
			chanceSum = chanceSum + outcome.chance
			gExp = gExp + outcome.chance * oGExp
			nExp = nExp + outcome.chance * oNExp
		end
		res.outcomes[#res.outcomes + 1] = o
	end
	if #res.missing > 0 then
		res.status = "incomplete"
		return res
	end
	if math.abs(chanceSum - 1) > 1e-6 then
		expectedOK = false
	end
	res.grossMin, res.grossMax = gMin, gMax
	if expectedOK then
		res.grossExp = gExp
		res.expectedBasis = assumed and "assumed" or "known"
	end
	if fee then
		res.netMin, res.netMax = nMin, nMax
		if expectedOK then
			res.netExp = nExp
		end
	end
	res.status = worse(res.status, feeStatus(opts))
	return res
end

local BOUND = { [1] = true, [4] = true } -- bind on pickup, quest item
Valuation.BOUND = BOUND

local function dataStatus(st)
	return (st == "stale" or st == "unknown-age") and st or "ok"
end

-- The best supported value of one unit: selling to a vendor, selling intact
-- on the AH or, only when `deOn`, disenchanting and selling the materials. AH
-- values are net of `feeBps`: 0 for current pickups, an older lot's recorded
-- cut. Routes are alternatives, never summed; a route whose data is missing is
-- unavailable, never zero.
-- c = { info, vend, ah = { unit, ageDays } | nil, feeBps, maxAgeDays,
--       deOn, deModel (a DE rule applies), de = { netMin, netMax, netExp, status } | nil }
-- Returns { route = "Vendor" | "AH" | "DE" | nil, unit, st, why, gap, deBasis }.
-- `gap` names applicable routes that could not be evaluated ("AH", "DE", "AH+DE").
function Valuation.Best(c)
	local info = c.info
	local b = {}
	local gaps, whys = {}, {}
	local function offer(route, unit, st)
		if not b.route or unit > b.unit then
			b.route, b.unit, b.st = route, unit, st
		end
	end
	local vend = c.vend
	if vend == nil and info then
		vend = info.sellPrice
	end
	if type(vend) == "number" and vend > 0 then
		offer("Vendor", vend, "ok")
	elseif vend == nil then
		whys[#whys + 1] = info and "vendor price unknown" or "item data pending"
	end
	if info and BOUND[info.bindType] then
		whys[#whys + 1] = "bound: not auctionable"
	else
		local qs = Valuation.QuoteStatus(c.ah, { maxAgeDays = c.maxAgeDays })
		if qs == "incomplete" then
			if not (info and info.quality == 0) then
				gaps[#gaps + 1] = "AH"
			end
			whys[#whys + 1] = "no AH quote"
		elseif c.feeBps == nil then
			gaps[#gaps + 1] = "AH"
			whys[#whys + 1] = "AH cut unknown"
		else
			offer("AH", Money.Net(c.ah.unit, c.feeBps), qs)
		end
	end
	if c.deOn and c.deModel then
		local de = c.de
		local unit = de and (de.netExp or de.netMin)
		if unit then
			offer("DE", unit, dataStatus(de.status))
			if b.route == "DE" then
				b.deBasis = de.netExp and "expected" or "range"
			end
		else
			gaps[#gaps + 1] = "DE"
			whys[#whys + 1] = "DE material prices missing"
		end
	end
	if #gaps > 0 then
		b.gap = table.concat(gaps, "+")
	end
	if not b.route then
		b.why = #whys > 0 and table.concat(whys, "; ") or "no sale route"
	elseif b.route == "DE" and b.deBasis == "range" then
		b.why = "DE range low end"
	end
	return b
end

-- Unsigned range for proceeds (not profit), neutral colour.
function Valuation.ProceedsText(lo, hi)
	if lo == nil then
		return "?"
	end
	if Money.Round(lo) == Money.Round(hi) then
		return Money.Format(lo)
	end
	return Money.Format(lo) .. "–" .. Money.Format(hi)
end
