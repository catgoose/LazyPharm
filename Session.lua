local _, ns = ...

-- One farming run: timing, death/downtime partition and every recorded flow.
-- Pure: callers pass the wall-clock time (whole seconds) and normalized facts.
--
-- Inventory scope is the carried bags plus equipped slots. Moving items between
-- bag slots or equipping them is no flow; crossing into the bank, mail or a
-- trade is a labeled transfer. Each item keeps
--   opening + paused + in - out = expected balance
-- where `paused` holds changes made while not recording (rebased at Resume) so
-- they never count as farm flows.
--
-- Besides the aggregates, every booked fact is appended to `events` with a
-- per-session sequence number. The aggregates are what the in-game report
-- reads; the events are the raw facts behind them.
local Session = {}
Session.__index = Session
ns.Session = Session

Session.SCHEMA = 2

-- Each acquired quantity has one source. Profession detail (e.g. Alchemy) is
-- metadata on a crafting receipt, never a second source for the same quantity.
-- Farm sources: newly obtained in the world during the run.
Session.FARM = { loot = true, skinning = true, mining = true, herbalism = true, fishing = true }
-- Economically neutral flows: true transfers (mail, bank, trade) and auction
-- house escrow. An item posted to the AH ("ah-post") is still an owned asset
-- until its sale is collected (see SettleSale); an expired or cancelled listing
-- coming back ("ah-return") restores it. Stock bought or listed outside the
-- recorded time ("ah-owned" deliveries, "ah-prior" sale cash) is owned stock
-- changing form, never session income or an invented acquisition cost.
-- Mailbox cash no observed take explains ("mail-unresolved") is left out and
-- reported, never guessed to be a sale or a personal transfer.
Session.TRANSFER = { mail = true, bank = true, trade = true, ["ah-post"] = true, ["ah-return"] = true, ["ah-owned"] = true, ["ah-prior"] = true, ["mail-unresolved"] = true }
Session.UNKNOWN_AREA = "Unknown area"

local MAX_LOCATIONS = 500
local MAX_ISSUES = 60
local MAX_DEATH_LOG = 50
-- Raw event log cap per run. Aggregates stay complete beyond it; the run then
-- reports how many raw events were not kept.
Session.MAX_EVENTS = 50000
-- Recent pace window, in seconds of active recording time.
Session.RECENT = 600
-- Timed cash is kept this far back (active seconds): the longest pace trend
-- compares two 10-minute windows and its graph plots that comparison's rolling
-- rate over 20 minutes, which needs 30 minutes of flows. At most MAX_CASH
-- per-second entries are kept; anything older counts as not covered.
Session.LOOKBACK = 1800
Session.MAX_CASH = 4000

local function blank(v)
	return v == nil or v == ""
end

local function sum(t)
	local n = 0
	for _, v in pairs(t) do
		n = n + v
	end
	return n
end
Session.Sum = sum

-- meta: { spot, zone, area, mapID, character, realm, faction }
function Session.New(meta, now, opening, money)
	local zone = not blank(meta.zone) and meta.zone or nil
	local area = not blank(meta.area) and meta.area or nil
	local s = setmetatable({
		schema = Session.SCHEMA,
		id = ("%s-%d-%04d"):format(meta.character or "?", now, math.random(0, 9999)),
		character = meta.character,
		realm = meta.realm,
		faction = meta.faction,
		state = "recording",
		-- Acquisitions are valued by their best route at pickup (see Report.LotValue).
		valuation = "best",
		spot = not blank(meta.spot) and meta.spot or nil,
		zone = zone,
		area = area,
		mapID = meta.mapID,
		startedAt = now,
		active = 0,
		dead = 0,
		intervalAt = now,
		isDead = false,
		deaths = { count = 0, pvp = 0, npc = 0, unknown = 0, log = {} },
		items = {},
		money = { opening = money or 0, paused = 0, inBy = {}, outBy = {} },
		transforms = {},
		locations = {},
		notes = {},
		issues = {},
		nextTransform = 1,
		events = {},
		seq = 0,
		eventsDropped = 0,
		recent = { from = 0, cover = 0, cash = {} },
	}, Session)
	s.where = { zone = zone, area = area }
	for id, qty in pairs(opening or {}) do
		local it = s:Item(id)
		it.opening, it.nMax = qty, qty
		if qty > 0 then
			it.lots[1] = { src = "opening", q = qty, left = qty }
		end
	end
	s:Log("state", now, { state = "recording", money = money or 0 })
	s:Locate(zone, area, now)
	return s
end

-- Saved sessions lose their metatable; restore it. Schema 1 (the first build)
-- is upgraded in place; an unknown schema is not loaded.
function Session.Load(t)
	if type(t) ~= "table" then
		return nil
	end
	if t.schema == 1 then
		t.area = t.area or t.subZone
		t.subZone = nil
		for _, l in ipairs(t.locations or {}) do
			l.area = l.area or l.subZone
			l.subZone = nil
		end
		t.events = t.events or {}
		t.seq = t.seq or 0
		t.eventsDropped = t.eventsDropped or 0
		t.schema = 2
	end
	if t.schema ~= Session.SCHEMA then
		return nil
	end
	if not t.where then
		local last = t.locations and t.locations[#t.locations]
		t.where = { zone = last and last.zone or t.zone, area = last and last.area or t.area }
	end
	local r = t.recent
	if type(r) ~= "table" or type(r.from) ~= "number" or type(r.cash) ~= "table" then
		-- A run saved before recent pace tracking: an unfinished one tracks from
		-- here on; a stopped one has no timed facts to show.
		t.recent = t.state ~= "stopped" and type(t.active) == "number" and { from = t.active, cover = t.active, cash = {} } or nil
	elseif type(r.cover) ~= "number" then
		-- Saved before the longer lookback: cash was kept only for the RECENT
		-- seconds before its newest entry.
		local last = r.cash[#r.cash]
		r.cover = last and math.max(r.from, last.t - Session.RECENT) or r.from
	end
	return setmetatable(t, Session)
end

-- Newly obtained world gains (Session.FARM items and looted cash), announced
-- once when booked for optional live feedback: { session, m = copper } or
-- { session, items = { { id, link, q, val } } }. Transient; a listener error
-- never affects the booked flow.
local function gained(self, g)
	g.session = self
	pcall(ns.Fire, "gain", g)
end

function Session:Item(id)
	local it = self.items[id]
	if not it then
		it = { opening = 0, paused = 0, inBy = {}, outBy = {}, prof = {}, fMax = 0, nMax = 0, lots = {}, draws = {} }
		self.items[id] = it
	end
	return it
end

-- Ownership bounds: at most `fMax` held copies of an item were farmed this run
-- and at most `nMax` were not (opening stock, purchases, transfers, unknown).
-- They follow the order of events, so a farmed copy that was sold before a
-- copy was bought cannot later be the disenchanted one.
local function bounds(it)
	if not it.fMax then -- runs saved before the bounds existed
		local farmed, other = 0, it.opening + math.max(0, it.paused)
		for src, q in pairs(it.inBy) do
			if Session.FARM[src] then
				farmed = farmed + q
			else
				other = other + q
			end
		end
		it.fMax, it.nMax = farmed, other
	end
end

function Session:ClampBounds(id)
	local it = self.items[id]
	if it then
		bounds(it)
		local h = math.max(0, self:Expected(id))
		it.fMax, it.nMax = math.min(it.fMax, h), math.min(it.nMax, h)
	end
end

-- Valuation lots. Every held quantity belongs to a lot that keeps the values
-- captured when it was acquired, so a later quote, fee setting or pickup never
-- revalues it.
--   lot  = { src, q, left, val, tr, t }
--          src: the acquisition source, or "opening" / "paused" for stock that
--               was held but not gained during the run
--          val: { ah = raw AH unit or nil (no quote at pickup), ahAge, vend,
--                 feeBps, feeSource, deMin, deMax, deExp, deSt, deModel,
--                 best, deOn, route, unit, st, why, gap, deBasis } captured at
--               pickup (route .. deBasis: the chosen best route, see
--               Valuation.Best; route is nil if item data was still loading);
--               nil when nothing was captured (opening stock), in which case
--               the report uses the current (or frozen Stop) quote
--   draw = { lot = index or nil, n, why, tr, t, val }
-- `t` is the active-time offset of the acquisition or outflow (see Recent);
-- facts recorded before recent pace tracking have none.
-- Outflows draw first-in first-out, in event order, from the copies gained
-- during the run before opening or paused stock: a found potion that is drunk
-- nets to zero at its own pickup price, and opening stock is valued only when
-- more is used than was gained. A draw with no lot (more went out than the
-- lots hold) is valued like opening stock.
local HELD = { opening = true, paused = true }
-- `val`: values captured when the outflow was observed, kept on draws from a
-- lot without pickup values (opening or paused stock) so they are never
-- repriced later.
local function draw(it, qty, why, tr, t, val)
	for pass = 1, 2 do
		for i, lot in ipairs(it.lots) do
			if qty <= 0 then
				break
			end
			if lot.left > 0 and (HELD[lot.src] and 2 or 1) == pass then
				local n = math.min(lot.left, qty)
				lot.left, qty = lot.left - n, qty - n
				it.draws[#it.draws + 1] = { lot = i, n = n, why = why, tr = tr, t = t, val = (not lot.val) and val or nil }
			end
		end
	end
	if qty > 0 then
		it.draws[#it.draws + 1] = { n = qty, why = why, tr = tr, t = t, val = val }
	end
end

-- Quantity currently listed on the AH: posted and neither returned nor sold.
local function listed(it)
	local n = 0
	for _, d in ipairs(it.draws or {}) do
		if d.why == "ah-post" then
			n = n + d.n
		end
	end
	return n
end

-- Returns the most recent draws for `why` to their lots.
local function undraw(it, qty, why)
	for i = #it.draws, 1, -1 do
		if qty <= 0 then
			break
		end
		local d = it.draws[i]
		if d.why == why then
			local n = math.min(d.n, qty)
			d.n, qty = d.n - n, qty - n
			if d.lot then
				it.lots[d.lot].left = it.lots[d.lot].left + n
			end
			if d.n == 0 then
				table.remove(it.draws, i)
			end
		end
	end
end

-- Returned copies close the oldest open listings of the item.
local function closeListings(self, id, qty)
	for _, l in ipairs(self.ahListings or {}) do
		if qty <= 0 then
			break
		end
		if l.id == id and l.left > 0 then
			local n = math.min(l.left, qty)
			l.left, qty = l.left - n, qty - n
		end
	end
end

local function lots(it)
	if not it.lots then -- runs saved before lots: rebuilt without pickup values
		it.lots, it.draws = {}, {}
		if it.opening > 0 then
			it.lots[1] = { src = "opening", q = it.opening, left = it.opening }
		end
		if it.paused > 0 then
			it.lots[#it.lots + 1] = { src = "paused", q = it.paused, left = it.paused }
		end
		for _, src in ipairs(ns.SortedKeys(it.inBy)) do
			it.lots[#it.lots + 1] = { src = src, q = it.inBy[src], left = it.inBy[src] }
		end
		for _, why in ipairs(ns.SortedKeys(it.outBy)) do
			draw(it, it.outBy[why], why)
		end
	end
	return it.lots
end
Session.Lots = lots

function Session:Expected(id)
	local it = self.items[id]
	if not it then
		return 0
	end
	return it.opening + it.paused + sum(it.inBy) - sum(it.outBy)
end

function Session:Recording()
	return self.state == "recording"
end

-- Folds elapsed recording time into the active and dead partitions. Clock
-- steps backwards are ignored so time only ever accumulates.
function Session:Fold(now)
	if self.state == "recording" then
		local d = now - (self.intervalAt or now)
		if d > 0 then
			self.active = self.active + d
			if self.isDead then
				self.dead = self.dead + d
			end
		end
	end
	if not self.intervalAt or now > self.intervalAt or self.state ~= "recording" then
		self.intervalAt = now
	end
end

function Session:ActiveSeconds(now)
	if self.state == "recording" and now then
		local d = math.max(0, now - (self.intervalAt or now))
		return self.active + d, self.dead + (self.isDead and d or 0)
	end
	return self.active, self.dead
end

-- Active-time offset of wall time `at` (default: the last folded moment).
function Session:Offset(at)
	return (self:ActiveSeconds(at or self.intervalAt or self.startedAt))
end

-- Appends one raw fact. `at` is wall time; `t` is the active-time offset; `z`
-- and `a` are the zone and area the player was in. Returns the event.
function Session:Log(kind, now, fields)
	now = now or self.intervalAt or self.startedAt
	self.seq = self.seq + 1
	local e = fields or {}
	e.n, e.k, e.at = self.seq, kind, now
	e.t = (self:ActiveSeconds(now))
	local w = self.where
	if w then
		e.z, e.a = w.zone, w.area
	end
	if #self.events < Session.MAX_EVENTS then
		self.events[#self.events + 1] = e
	else
		self.eventsDropped = self.eventsDropped + 1
	end
	return e
end

function Session:Pause(now, reason)
	if self.state ~= "recording" then
		return false
	end
	self:Fold(now)
	self.state = "paused"
	self.pauseReason = reason
	self:Log("state", now, { state = "paused", why = reason })
	return true
end

-- Rebases inventory and wallet: whatever changed while paused is booked to the
-- non-flow `paused` term so it cannot leak into the next active interval.
function Session:Rebase(counts, money, now)
	local ids = {}
	for id in pairs(self.items) do
		ids[id] = true
	end
	for id in pairs(counts or {}) do
		ids[id] = true
	end
	for _, id in ipairs(ns.SortedKeys(ids)) do
		local d = ((counts and counts[id]) or 0) - self:Expected(id)
		if d ~= 0 then
			local it = self:Item(id)
			bounds(it)
			lots(it)
			it.paused = it.paused + d
			if d > 0 then
				it.nMax = it.nMax + d
				it.lots[#it.lots + 1] = { src = "paused", q = d, left = d }
			else
				draw(it, -d, "paused")
			end
			self:ClampBounds(id)
			self:Log("rebase", now, { id = id, q = d })
		end
	end
	if money then
		local d = money - self:Wallet()
		self.money.paused = self.money.paused + d
		if d ~= 0 then
			self:Log("rebase", now, { m = d })
		end
	end
end

function Session:Resume(now, counts, money, isDead)
	if self.state ~= "paused" then
		return false
	end
	self:Rebase(counts, money, now)
	self.state = "recording"
	self.pauseReason = nil
	self.intervalAt = now
	-- Resuming while dead records dead time without inventing a death.
	self.isDead = isDead and true or false
	self:Log("state", now, { state = "recording", dead = self.isDead or nil })
	return true
end

-- counts/money: the observed closing balances, kept beside the expected ones so
-- unexplained differences stay visible.
function Session:Stop(now, counts, money)
	if self.state == "stopped" then
		return false
	end
	self:Fold(now)
	self.state = "stopped"
	self.stoppedAt = now
	if self.isDead then
		self:Log("alive", now, { why = "stopped" })
	end
	self.isDead = false
	if counts or money then
		self.closing = { at = now, counts = counts and ns.Copy(counts) or nil, money = money }
	end
	self:Log("state", now, { state = "stopped", money = money })
	return true
end

-- Deaths: `died` comes from an observed death event; a state refresh (ghost
-- release, login while dead) only sets the flag. Dead time runs until actual
-- resurrection, so a corpse run is downtime.
function Session:SetDead(isDead, now, died, cause, killer)
	self:Fold(now)
	if isDead and not self.isDead then
		self.isDead = true
		if died and self.state == "recording" then
			local d = self.deaths
			d.count = d.count + 1
			cause = (cause == "pvp" or cause == "npc") and cause or "unknown"
			d[cause] = d[cause] + 1
			if #d.log < MAX_DEATH_LOG then
				d.log[#d.log + 1] = { at = now, cause = cause, killer = killer }
			end
			self:Log("death", now, { cause = cause, killer = killer })
			return true
		end
		self:Log("dead", now) -- already dead when observed: no new death
	elseif not isDead and self.isDead then
		self.isDead = false
		self:Log("alive", now)
	end
	return false
end

-- meta: { at, link, profession, transform, ref, ev, conf, val }
function Session:In(id, qty, source, meta)
	if self.state ~= "recording" or not id or not qty or qty <= 0 then
		return false
	end
	meta = meta or {}
	local it = self:Item(id)
	bounds(it)
	it.inBy[source] = (it.inBy[source] or 0) + qty
	lots(it)
	local fresh = qty
	if source == "ah-return" then
		-- A returned listing restores the posted copies to their own lots (with
		-- their pickup values); only copies listed before recording are new stock.
		local back = math.min(qty, listed(it))
		closeListings(self, id, back)
		if back > 0 then
			undraw(it, back, "ah-post")
			it.fMax, it.nMax = it.fMax + back, it.nMax + back
			fresh = qty - back
		end
	end
	if Session.FARM[source] then
		it.fMax = it.fMax + fresh
	else
		it.nMax = it.nMax + fresh
	end
	if fresh > 0 then
		it.lots[#it.lots + 1] = { src = source, q = fresh, left = fresh, val = meta.val, tr = meta.transform, t = self.recent and self:Offset(meta.at) or nil }
	end
	if fresh < qty then
		self:ClampBounds(id)
	end
	if meta.profession then
		it.prof[meta.profession] = (it.prof[meta.profession] or 0) + qty
	end
	if meta.link and not it.link then
		it.link = meta.link
	end
	if meta.transform then
		local tr = self.transforms[meta.transform]
		if tr then
			tr.outputs[id] = (tr.outputs[id] or 0) + qty
		end
	end
	local v = meta.val or {}
	self:Log("in", meta.at, { id = id, q = qty, src = source, prof = meta.profession, link = meta.link, tr = meta.transform, ref = meta.ref, ev = meta.ev, conf = meta.conf,
		ah = v.ah, ahAge = v.ahAge, vend = v.vend, fee = v.feeBps, feeSrc = v.feeSource, deMin = v.deMin, deMax = v.deMax, deExp = v.deExp,
		best = v.best, deOn = v.deOn, route = v.route, unit = v.unit, vst = v.st, gap = v.gap, deBasis = v.deBasis })
	if Session.FARM[source] and fresh > 0 then
		gained(self, { items = { { id = id, link = it.link, q = fresh, val = meta.val } } })
	end
	return true
end

-- Moves an already booked acquisition to the source a later receipt proves.
function Session:Reclassify(id, qty, from, to, meta)
	local it = self.items[id]
	if self.state ~= "recording" or not it or qty <= 0 or (it.inBy[from] or 0) < qty then
		return false
	end
	meta = meta or {}
	bounds(it)
	it.inBy[from] = it.inBy[from] - qty
	if it.inBy[from] == 0 then
		it.inBy[from] = nil
	end
	it.inBy[to] = (it.inBy[to] or 0) + qty
	-- The newest lots of the old source take the new one.
	local established = Session.FARM[to] and not Session.FARM[from]
	local pieces = established and {}
	local left = qty
	for i = #lots(it), 1, -1 do
		local lot = it.lots[i]
		if left <= 0 then
			break
		end
		if lot.src == from then
			if established then
				pieces[#pieces + 1] = { id = id, q = math.min(lot.q, left), val = lot.val }
			end
			if lot.q <= left then
				lot.src, left = to, left - lot.q
			else
				local part = { src = to, q = left, left = math.min(left, lot.left), val = lot.val, tr = lot.tr, t = lot.t }
				lot.q, lot.left = lot.q - left, lot.left - part.left
				it.lots[#it.lots + 1] = part
				left = 0
			end
		end
	end
	if meta.transform then
		for i = #it.lots, 1, -1 do
			if it.lots[i].src == to and not it.lots[i].tr then
				it.lots[i].tr = meta.transform
				break
			end
		end
	end
	if Session.FARM[to] and not Session.FARM[from] then
		it.fMax, it.nMax = it.fMax + qty, math.max(0, it.nMax - qty)
	elseif Session.FARM[from] and not Session.FARM[to] then
		it.nMax, it.fMax = it.nMax + qty, math.max(0, it.fMax - qty)
	end
	if meta.profession then
		it.prof[meta.profession] = (it.prof[meta.profession] or 0) + qty
	end
	if meta.link and not it.link then
		it.link = meta.link
	end
	if meta.transform then
		local tr = self.transforms[meta.transform]
		if tr then
			tr.outputs[id] = (tr.outputs[id] or 0) + qty
		end
	end
	self:Log("reclass", meta.at, { id = id, q = qty, from = from, src = to, prof = meta.profession, link = meta.link, tr = meta.transform, ref = meta.ref, ev = meta.ev, conf = meta.conf })
	if established then
		-- A gain first booked from an unidentified source, now a world gain.
		if left > 0 then
			pieces[#pieces + 1] = { id = id, q = left } -- no lot holds it: unpriced
		end
		for _, p in ipairs(pieces) do
			p.link = it.link
		end
		gained(self, { items = pieces })
	end
	return true
end

-- Withdraws an earlier unexplained outflow that a later inventory increase
-- shows never happened (a bag update that lagged its receipt).
function Session:Unbook(id, qty, reason, now)
	local it = self.items[id]
	if self.state ~= "recording" or not it or qty <= 0 or (it.outBy[reason] or 0) < qty then
		return false
	end
	bounds(it)
	it.outBy[reason] = it.outBy[reason] - qty
	if it.outBy[reason] == 0 then
		it.outBy[reason] = nil
	end
	lots(it)
	undraw(it, qty, reason)
	-- Either kind of copy may have come back: both upper bounds stay valid.
	it.fMax, it.nMax = it.fMax + qty, it.nMax + qty
	self:ClampBounds(id)
	self:Log("unbook", now, { id = id, q = qty, why = reason })
	return true
end

-- meta: { at, link, transform, ev, conf }
function Session:Out(id, qty, reason, meta)
	if self.state ~= "recording" or not id or not qty or qty <= 0 then
		return false
	end
	meta = meta or {}
	local it = self:Item(id)
	bounds(it)
	local found
	local tr = meta.transform and self.transforms[meta.transform]
	if tr then
		tr.input = tr.input or { itemID = id, link = meta.link, qty = 0 }
		tr.input.qty = tr.input.qty + qty
		-- A DE input counts as found loot only if enough farmed copies can still
		-- be held; it is ambiguous when other copies could be held too.
		if it.fMax >= qty then
			tr.input.found = true
			tr.input.ambiguous = it.nMax > 0 or nil
			it.fMax = it.fMax - qty
		else
			tr.input.found = false
			tr.input.ambiguous = it.fMax > 0 or nil
			it.nMax = math.max(0, it.nMax - qty)
		end
		found = tr.input.found
	end
	it.outBy[reason] = (it.outBy[reason] or 0) + qty
	lots(it)
	draw(it, qty, reason, meta.transform, self.recent and self:Offset(meta.at) or nil, meta.val)
	self:ClampBounds(id)
	self:Log("out", meta.at, { id = id, q = -qty, why = reason, link = meta.link, tr = meta.transform, found = found, ev = meta.ev, conf = meta.conf })
	return true
end

function Session:Listed(id)
	local it = self.items[id]
	return it and listed(it) or 0
end

-- A collected AH sale: up to `qty` listed copies (oldest first) stop being an
-- owned asset now. Quantities are unchanged (the copies left at posting); the
-- draws become valued "ah-sold" outflows dated to the collection. Returns the
-- number settled.
function Session:SettleSale(id, qty, now)
	local it = self.items[id]
	if self.state ~= "recording" or not it or not qty or qty <= 0 then
		return 0
	end
	local t = self.recent and self:Offset(now) or nil
	local left = qty
	local i = 1
	while i <= #it.draws and left > 0 do
		local d = it.draws[i]
		if d.why == "ah-post" then
			local n = math.min(d.n, left)
			if n < d.n then
				table.insert(it.draws, i, { lot = d.lot, n = n, why = "ah-sold", tr = d.tr, t = t, val = d.val })
				d.n = d.n - n
				i = i + 1
			else
				d.why, d.t = "ah-sold", t
			end
			left = left - n
		end
		i = i + 1
	end
	local n = qty - left
	if n > 0 then
		it.ahSold = (it.ahSold or 0) + n
		self:Log("settle", now, { id = id, q = n, why = "ah-sold" })
	end
	return n
end

-- AH debits observed while recording that may still be delivered by mail:
-- { m = copper paid, id = itemID or nil, q = quantity or nil, at }.
function Session:AuctionDebit(amount, info, now)
	self.ahBuys = self.ahBuys or {}
	info = info or {}
	self.ahBuys[#self.ahBuys + 1] = { m = amount, id = info.itemID, q = info.qty, at = now }
end

-- Mail older than a transaction cannot be its result. The send time is an
-- estimate (see the adapter's readTake), so only a mail dated at or after the
-- transaction supports a match; anything earlier, however close, stays
-- unresolved rather than risk pairing an older mail.
local function sentAfter(sentAt, at)
	return sentAt ~= nil and at ~= nil and sentAt >= at
end

-- Removes and returns the pending debit a delivery or refund proves, or nil.
-- The paid amount must match exactly (when given), item and quantity must
-- agree when both sides know them, and something beyond the amount must tie
-- them: the same item, or a mail sent after the debit. An equal amount alone
-- is no identity: an older mail stays unmatched (owned stock) instead.
function Session:MatchAuctionBuy(id, qty, paid, sentAt)
	local list = self.ahBuys
	if not list then
		return nil
	end
	local function fits(b)
		if paid and b.m ~= paid then
			return false
		end
		if (b.id and id and b.id ~= id) or (b.q and qty and b.q ~= qty) then
			return false
		end
		if sentAt ~= nil and b.at and not sentAfter(sentAt, b.at) then
			return false
		end
		return (b.id ~= nil and b.id == id) or (paid ~= nil and sentAfter(sentAt, b.at))
	end
	for i, b in ipairs(list) do
		if fits(b) then
			table.remove(list, i)
			return b
		end
	end
	return nil
end

-- Listings posted while recording, as the post call described them:
-- { id, q, left, unit (commodity price each) or buyout (item auction), at }.
function Session:AuctionPosted(info, now)
	if self.state ~= "recording" or not info or not info.itemID or not info.qty or info.qty <= 0 then
		return
	end
	self.ahListings = self.ahListings or {}
	self.ahListings[#self.ahListings + 1] = { id = info.itemID, q = info.qty, left = info.qty, unit = info.unit, buyout = info.buyout, at = now }
end

-- The listing a sale invoice (count, gross, mail sent time) settles, consumed
-- by `count`; nil when nothing supports it. Evidence beyond the item name is
-- required: a price that fits the listing (commodity unit price x count, or no
-- more than the item auction's buyout), or a mail sent after the listing. A
-- known price that does not fit rules the listing out.
function Session:MatchListing(id, count, gross, sentAt)
	for _, l in ipairs(self.ahListings or {}) do
		if l.id == id and l.left >= count and not (sentAt ~= nil and not sentAfter(sentAt, l.at)) then
			local priced = l.unit ~= nil or l.buyout ~= nil
			local fits
			if l.unit then
				fits = gross == l.unit * count
			elseif l.buyout then
				fits = gross ~= nil and gross <= l.buyout * count / l.q
			end
			if (priced and fits) or (not priced and sentAfter(sentAt, l.at)) then
				l.left = l.left - count
				return l
			end
		end
	end
	return nil
end

-- An observed transformation (disenchant). Input and outputs are attached as
-- their evidence arrives.
function Session:Transform(kind, now, hint)
	if self.state ~= "recording" then
		return nil
	end
	local id = self.nextTransform
	self.nextTransform = id + 1
	self.transforms[id] = { id = id, kind = kind, at = now, outputs = {}, hint = hint }
	self:Log("transform", now, { tr = id, kind = kind, id = hint and hint.itemID, link = hint and hint.link })
	return id
end

function Session:Wallet()
	return self.money.opening + self.money.paused + sum(self.money.inBy) - sum(self.money.outBy)
end

function Session:Money(delta, category, now)
	if self.state ~= "recording" or delta == 0 then
		return false
	end
	if delta > 0 then
		self.money.inBy[category] = (self.money.inBy[category] or 0) + delta
	else
		self.money.outBy[category] = (self.money.outBy[category] or 0) - delta
	end
	if not Session.TRANSFER[category] then
		self:RecentCash(delta, now, category)
	end
	self:Log("money", now, { m = delta, why = category })
	if delta > 0 and category == "loot" then
		gained(self, { m = delta })
	end
	return true
end

-- Timed cash facts for the recent pace and the pace trend: non-transfer
-- amounts with their active-time offsets, one entry per second, category and
-- sign (so opposite legs keep their explanations). `re`: a reclassification.
-- Only the last LOOKBACK seconds are kept; `cover` is the earliest offset from
-- which the kept entries are complete.
function Session:RecentCash(delta, now, why, re)
	local r = self.recent
	if not r then
		return
	end
	local t = self:Offset(now)
	local cash = r.cash
	local merged = false
	for i = #cash, 1, -1 do
		local c = cash[i]
		if c.t ~= t then
			break
		end
		if c.why == why and c.re == re and (c.m > 0) == (delta > 0) then
			c.m, merged = c.m + delta, true
			break
		end
	end
	if not merged then
		cash[#cash + 1] = { t = t, m = delta, why = why, re = re }
	end
	local keep = t - Session.LOOKBACK
	local drop = 0
	while cash[drop + 1] and (cash[drop + 1].t < keep or #cash - drop > Session.MAX_CASH) do
		drop = drop + 1
	end
	-- Never keep part of a second.
	while drop > 0 and cash[drop + 1] and cash[drop + 1].t == cash[drop].t do
		drop = drop + 1
	end
	if drop > 0 then
		r.cover = math.max(r.cover or r.from, cash[drop].t + 1)
		for i = 1, #cash do
			cash[i] = cash[i + drop]
		end
	end
end

-- Moves an already booked positive amount to a better supported category.
function Session:ReclassifyMoney(amount, from, to, now)
	local m = self.money.inBy
	if (m[from] or 0) >= amount and amount > 0 then
		m[from] = m[from] - amount
		if m[from] == 0 then
			m[from] = nil
		end
		m[to] = (m[to] or 0) + amount
		-- Relabeling within counted cash changes nothing; into or out of a
		-- transfer it does, from now on.
		if Session.TRANSFER[from] and not Session.TRANSFER[to] then
			self:RecentCash(amount, now, to, true)
		elseif Session.TRANSFER[to] and not Session.TRANSFER[from] then
			self:RecentCash(-amount, now, from, true)
		end
		self:Log("money-reclass", now, { m = amount, from = from, why = to })
		if to == "loot" and from ~= "loot" and self.state == "recording" then
			gained(self, { m = amount })
		end
		return true
	end
	return false
end

-- Named zone/area changes annotate the run and later events. Location is
-- metadata only: a run is identified by its Start, never by where it is.
function Session:Locate(zone, area, now)
	zone = not blank(zone) and zone or nil
	area = not blank(area) and area or nil
	local last = self.locations[#self.locations]
	if last and last.zone == zone and last.area == area then
		return false
	end
	if #self.locations >= MAX_LOCATIONS then
		table.remove(self.locations, 2)
	end
	self.locations[#self.locations + 1] = { at = now, zone = zone, area = area }
	self.where = { zone = zone, area = area }
	self:Log("area", now)
	return true
end

function Session:Rename(spot, now)
	self.spot = not blank(spot) and spot or nil
	self:Log("spot", now, { text = self.spot })
end

function Session:Note(text, now, tag)
	self.notes[#self.notes + 1] = { at = now, text = text, tag = tag }
	self:Log("note", now, { text = text, tag = tag })
end

function Session:Issue(text, now)
	if #self.issues >= MAX_ISSUES then
		table.remove(self.issues, 1)
	end
	self.issues[#self.issues + 1] = { at = now, text = text }
end

function Session:AreaName()
	return self.area or Session.UNKNOWN_AREA
end

-- The optional session name, else the start date and time.
function Session:Label()
	if self.spot then
		return self.spot
	end
	local fmt = date or (os and os.date)
	return "Session " .. (fmt and self.startedAt and fmt("%Y-%m-%d %H:%M", self.startedAt) or "?")
end
