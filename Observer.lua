local _, ns = ...

-- Evidence-to-flow attribution. Pure: the event adapter passes normalized
-- events, the current transfer context and the observed inventory; this module
-- decides which source or reason a quantity gets and books it on the session.
--
-- One authoritative receipt path: the server's own "you receive" chat line for
-- the local player books the receipt (deduplicated by line identity), tagged
-- with whatever loot window or cast it belongs to. Bag counts never book that
-- receipt again; they only reconcile what no receipt or expected outflow
-- explains, after it has stayed unexplained for SETTLE seconds.
--
-- A settled residual is provisional, not proof of a separate acquisition: a
-- receipt line that arrives later first claims the item's unexplained gain
-- (reclassifying it to the receipt's source) instead of adding to it, and a
-- later unexplained increase first withdraws an earlier unexplained decrease.
-- Quantities therefore always follow the observed inventory; only the source
-- label of a coincident unexplained gain can be imprecise.
local Observer = {}
Observer.__index = Observer
ns.Observer = Observer

Observer.CAST_WINDOW = 6 -- seconds from a gather/DE cast to its loot window
Observer.LOOT_GRACE = 3 -- seconds a closed loot window still claims late lines
Observer.CRAFT_WINDOW = 5
Observer.SETTLE = 3 -- seconds an unexplained count change must persist
Observer.CLAIM_TTL = 6
Observer.MONEY_WINDOW = 3
Observer.DAMAGE_WINDOW = 15
local SEEN_MAX = 256

function Observer.New()
	local o = setmetatable({}, Observer)
	o.seen, o.seenOrder = {}, {}
	o:Reset()
	return o
end

-- valuer(itemID, link) -> acquisition-time values (see Session valuation lots), set by
-- the event adapter; nil in tests that do not price receipts.
function Observer:Value(itemID, link)
	return self.valuer and self.valuer(itemID, link) or nil
end

-- Clears every transient correlation (pause, stop, new run, reload). Receipt
-- identities stay so a late duplicate delivery still counts once.
function Observer:Reset()
	self.counts = nil
	self.ctx = {}
	self.loot = nil
	self.claims = {}
	self.stable = {}
	self.coins = {}
	self.looseMoney = {}
	self.lastHit = nil
end

-- True the first time a receipt identity is seen. Bounded storage.
function Observer:FirstSeen(identity)
	if identity == nil then
		return true -- no identity: each delivery is a separate receipt
	end
	if self.seen[identity] then
		return false
	end
	self.seen[identity] = true
	self.seenOrder[#self.seenOrder + 1] = identity
	if #self.seenOrder > SEEN_MAX then
		self.seen[table.remove(self.seenOrder, 1)] = nil
	end
	return true
end

------------------------------------------------------------------------------
-- Casts and loot windows
------------------------------------------------------------------------------

-- kind: skinning | mining | herbalism | fishing | disenchant | craft
function Observer:CastSucceeded(kind, now, meta)
	self.ctx[kind] = { at = now, meta = meta }
end

function Observer:CastFailed(kind)
	self.ctx[kind] = nil
end

local function recent(c, now, window)
	return c and now - c.at <= window
end

function Observer:Context(kind, now)
	local c = self.ctx[kind]
	if recent(c, now, kind == "craft" and Observer.CRAFT_WINDOW or Observer.CAST_WINDOW) then
		return c
	end
	return nil
end

local function guidType(guid)
	return type(guid) == "string" and guid:match("^(%a+)%-") or nil
end

local function signature(slots)
	local parts = {}
	for i, s in ipairs(slots) do
		parts[i] = tostring(s.itemID) .. "x" .. tostring(s.qty) .. "@" .. tostring(s.sourceGUID)
	end
	return table.concat(parts, ";")
end

-- slots: { {itemID, qty, sourceGUID, link} } of item slots (coins excluded).
-- LOOT_READY and LOOT_OPENED deliver the same window: the second is ignored.
function Observer:LootOpened(slots, now, fishing)
	local sig = signature(slots)
	if self.loot and not self.loot.closedAt and self.loot.sig == sig then
		return "duplicate"
	end
	local used = {}
	local function take(kind)
		local c = self:Context(kind, now)
		if c then
			used[kind] = true
		end
		return c
	end
	local loot = { sig = sig, at = now, slots = {} }
	for _, s in ipairs(slots) do
		local t = guidType(s.sourceGUID)
		local source, meta = "loot", nil
		if fishing then
			source = "fishing"
			used.fishing = true
		elseif t == "Item" then
			local c = take("disenchant")
			if c then
				source, meta = "disenchant", c.meta
			end
		elseif t == "Creature" or t == "Vehicle" then
			if take("skinning") then
				source = "skinning"
			end
		elseif t == "GameObject" then
			if take("mining") then
				source = "mining"
			elseif take("herbalism") then
				source = "herbalism"
			elseif take("fishing") then
				source = "fishing"
			end
		elseif t == nil then
			-- No source GUID: one unambiguous recent gather cast may claim it.
			local only
			for _, k in ipairs({ "skinning", "mining", "herbalism", "fishing", "disenchant" }) do
				if self:Context(k, now) then
					only = only == nil and k or false
				end
			end
			if only then
				local c = take(only)
				source, meta = only, c.meta
			end
		end
		loot.slots[#loot.slots + 1] = { itemID = s.itemID, remaining = s.qty or 1, source = source, meta = meta }
	end
	-- A cast's context is spent by the window it produced.
	for k in pairs(used) do
		self.ctx[k] = nil
	end
	self.loot = loot
	return "opened"
end

function Observer:LootClosed(now)
	if self.loot and not self.loot.closedAt then
		self.loot.closedAt = now
	end
end

function Observer:LootOpen()
	return self.loot ~= nil and self.loot.closedAt == nil
end

local function fromLoot(self, itemID, qty, now)
	local loot = self.loot
	if not loot or (loot.closedAt and now - loot.closedAt > Observer.LOOT_GRACE) then
		return nil
	end
	for _, slot in ipairs(loot.slots) do
		if slot.itemID == itemID and slot.remaining > 0 then
			slot.remaining = math.max(0, slot.remaining - qty)
			return slot.source, slot.meta
		end
	end
	return nil
end

-- kind: "loot" (you receive loot), "pushed" (you receive item), "created".
-- ctx: transfer context { merchant, mail, bank, trade }. Returns source, meta.
function Observer:Classify(itemID, qty, kind, now, ctx)
	ctx = ctx or {}
	local craft = self:Context("craft", now)
	if kind == "created" then
		return "crafting", { profession = craft and craft.meta and craft.meta.profession }
	end
	local source, meta = fromLoot(self, itemID, qty, now)
	if source then
		return source, meta
	end
	if kind == "pushed" then
		if ctx.merchant then
			return "purchase"
		elseif ctx.mail then
			return "mail"
		elseif ctx.trade then
			return "trade"
		elseif ctx.bank then
			return "bank"
		elseif craft then
			return "crafting", { profession = craft.meta and craft.meta.profession }
		end
	end
	return "unknown"
end

-- Books a receipt line once per identity. Returns the source, or nil for a
-- duplicate or a receipt outside recording.
function Observer:Receipt(session, r, now, ctx)
	if not self:FirstSeen(r.identity) then
		return nil, "duplicate"
	end
	if not session or not session:Recording() then
		return nil, "not-recording"
	end
	local source, shared = self:Classify(r.itemID, r.qty, r.kind, now, ctx)
	local meta = { link = r.link, at = now, ref = r.identity, ev = "receipt", conf = source == "unknown" and "unknown" or "linked", val = self:Value(r.itemID, r.link) }
	for k, v in pairs(shared or {}) do
		meta[k] = v
	end
	-- A bag gain already booked as unexplained is this receipt arriving late.
	local left = r.qty
	local it = session.items[r.itemID]
	local pool = it and it.unexplainedIn
	if pool then
		for _, src in ipairs(ns.SortedKeys(pool)) do
			if left <= 0 then
				break
			end
			local take = math.min(left, pool[src])
			if take > 0 and session:Reclassify(r.itemID, take, src, source, meta) then
				pool[src] = pool[src] - take
				if pool[src] <= 0 then
					pool[src] = nil
				end
				left = left - take
			end
		end
		if not next(pool) then
			it.unexplainedIn = nil
		end
	end
	if left > 0 then
		session:In(r.itemID, left, source, meta)
	end
	return source
end

------------------------------------------------------------------------------
-- Expected outflows and reconciliation
------------------------------------------------------------------------------

-- A use, DE input or similar that must be confirmed before it explains a
-- shortfall. Evidence is either the bag count dropping below `base` (the count
-- observed before the use; it books at most that drop) or a confirmation of
-- the action itself: the item's use spell succeeding (`spell`, see
-- SpellSucceeded) or `evidence.confirmed` (a successful Disenchant cast).
-- Waiting, or a count that rose, proves nothing: a failed use while a receipt
-- is still arriving stays zero, and its shortfall settles as unexplained.
-- evidence: { confirmed, spell = spellID, spellName }
function Observer:ExpectOut(itemID, qty, reason, now, meta, ttl, evidence)
	evidence = evidence or {}
	self.claims[#self.claims + 1] = {
		itemID = itemID,
		qty = qty,
		reason = reason,
		meta = meta,
		at = now,
		base = self.counts and (self.counts[itemID] or 0) or nil,
		untilAt = now + (ttl or Observer.CLAIM_TTL),
		confirmed = evidence.confirmed or nil,
		spell = evidence.spell,
		spellName = evidence.spellName,
	}
end

-- The local player's spell succeeded: confirms the newest unconfirmed use of
-- an item with that use spell.
function Observer:SpellSucceeded(spellID, name)
	for i = #self.claims, 1, -1 do
		local c = self.claims[i]
		if not c.confirmed and ((c.spell and c.spell == spellID) or (c.spellName and c.spellName == name)) then
			c.confirmed = true
			return true
		end
	end
	return false
end

local function residualSource(self, now, ctx)
	if ctx.merchant then
		return "purchase"
	elseif ctx.mail then
		return "mail"
	elseif ctx.bank then
		return "bank"
	elseif ctx.trade then
		return "trade"
	end
	local craft = self:Context("craft", now)
	if craft then
		return "crafting", { profession = craft.meta and craft.meta.profession }
	end
	return "unknown"
end

-- Transfer windows are short-lived: a deposit made just before closing the
-- bank settles after the window is gone. A residual keeps the context seen
-- when its change was observed; a window opened later cannot relabel it. If
-- the residual grew under a different window, it carries both and is
-- ambiguous.
local CONTEXT_KEYS = { "merchant", "mail", "bank", "trade", "destroyedAt" }
local TRANSFER_KEYS = { "merchant", "mail", "bank", "trade" }
local function witness(prev, ctx)
	local w = {}
	for _, k in ipairs(CONTEXT_KEYS) do
		w[k] = (prev and prev[k]) or ctx[k] or nil
	end
	return w
end

local function ambiguous(w)
	local n = 0
	for _, k in ipairs(TRANSFER_KEYS) do
		if w[k] then
			n = n + 1
		end
	end
	return n > 1
end

local function residualReason(self, now, ctx)
	if ctx.merchant then
		return "vendor-sale"
	elseif ctx.mail then
		return "mail"
	elseif ctx.bank then
		return "bank"
	elseif ctx.trade then
		return "trade"
	elseif ctx.destroyedAt and now - ctx.destroyedAt <= Observer.SETTLE + 2 then
		return "destroyed"
	elseif self:Context("craft", now) then
		return "craft-input"
	end
	return "unclassified"
end

-- observed: {[itemID] = count} for the whole tracked scope. Returns a list of
-- { itemID, qty, kind = "in"|"out", tag } describing what was booked.
function Observer:Reconcile(session, observed, now, ctx)
	ctx = ctx or {}
	local booked = {}
	if not session or not session:Recording() then
		self.stable = {}
		return booked
	end
	local ids = {}
	for id in pairs(observed) do
		ids[id] = true
	end
	for id in pairs(session.items) do
		ids[id] = true
	end
	for _, c in ipairs(self.claims) do
		ids[c.itemID] = true
	end
	local keep = {}
	for _, c in ipairs(self.claims) do
		keep[#keep + 1] = c
	end
	for id in pairs(ids) do
		local r = (observed[id] or 0) - session:Expected(id)
		if r < 0 then
			for _, c in ipairs(keep) do
				if r >= 0 then
					break
				end
				local drop = (c.base ~= nil) and (c.base - (observed[id] or 0)) or 0
				if c.itemID == id and c.qty > 0 and (c.confirmed or drop > 0) then
					local take = math.min(c.qty, -r)
					if not c.confirmed then
						take = math.min(take, drop)
						c.base = c.base - take
					end
					local meta = { at = now, ev = "claim", conf = "linked" }
					for k, v in pairs(c.meta or {}) do
						meta[k] = v
					end
					session:Out(id, take, c.reason, meta)
					booked[#booked + 1] = { itemID = id, qty = take, kind = "out", tag = c.reason }
					c.qty = c.qty - take
					r = r + take
				end
			end
		end
		if r == 0 then
			self.stable[id] = nil
		else
			local st = self.stable[id]
			local claimed = false
			if r < 0 then
				for _, c in ipairs(keep) do
					if c.itemID == id and c.qty > 0 and now <= c.untilAt then
						claimed = true
					end
				end
			end
			if st and st.r == r then
				-- A use still awaiting confirmation explains a shortfall first.
				if now - st.since >= Observer.SETTLE and not claimed then
					local wctx = st.ctx
					local it = session:Item(id)
					if r > 0 and (it.unexplainedOut or 0) > 0 then
						-- The earlier unexplained decrease was a lagging bag update.
						local back = math.min(r, it.unexplainedOut)
						if session:Unbook(id, back, "unclassified", now) then
							it.unexplainedOut = it.unexplainedOut - back
							r = r - back
							booked[#booked + 1] = { itemID = id, qty = back, kind = "unbook", tag = "unclassified" }
						end
						if it.unexplainedOut <= 0 then
							it.unexplainedOut = nil
						end
					end
					local mixed = ambiguous(wctx)
					if r > 0 then
						local src, shared
						if mixed then
							src = "unknown"
						else
							src, shared = residualSource(self, now, wctx)
						end
						local meta = { at = now, ev = "bags", conf = mixed and "ambiguous" or (src == "unknown" and "unknown" or "context"), val = self:Value(id) }
						for k, v in pairs(shared or {}) do
							meta[k] = v
						end
						session:In(id, r, src, meta)
						it.unexplainedIn = it.unexplainedIn or {}
						it.unexplainedIn[src] = (it.unexplainedIn[src] or 0) + r
						booked[#booked + 1] = { itemID = id, qty = r, kind = "in", tag = src }
					elseif r < 0 then
						local reason = mixed and "unclassified" or residualReason(self, now, wctx)
						session:Out(id, -r, reason, { at = now, ev = "bags", conf = mixed and "ambiguous" or (reason == "unclassified" and "unknown" or "context") })
						if reason == "unclassified" then
							it.unexplainedOut = (it.unexplainedOut or 0) - r
						end
						booked[#booked + 1] = { itemID = id, qty = -r, kind = "out", tag = reason }
					end
					self.stable[id] = nil
				end
			else
				self.stable[id] = { r = r, since = now, ctx = witness(st and st.ctx, ctx) }
			end
		end
	end
	self.counts = observed
	local live = {}
	for _, c in ipairs(keep) do
		if c.qty > 0 and now <= c.untilAt then
			live[#live + 1] = c
		end
	end
	self.claims = live
	return booked
end

------------------------------------------------------------------------------
-- Wallet movements
------------------------------------------------------------------------------

-- A parsed "you loot N copper" amount. Reclassifies a just-booked unexplained
-- gain of the same amount, or waits briefly for the matching money event.
function Observer:Coins(session, amount, now)
	for i, m in ipairs(self.looseMoney) do
		if m.amount == amount and now - m.at <= Observer.MONEY_WINDOW then
			table.remove(self.looseMoney, i)
			if session then
				session:ReclassifyMoney(amount, "unclassified", "loot", now)
			end
			return "reclassified"
		end
	end
	self.coins[#self.coins + 1] = { amount = amount, at = now }
	return "pending"
end

-- ctx: { lootOpen, merchant, repairAt, mail, trade, taxiAt, trainer, questAt }
function Observer:ClassifyMoney(delta, now, ctx)
	ctx = ctx or {}
	if delta > 0 then
		for i, c in ipairs(self.coins) do
			if c.amount == delta and now - c.at <= Observer.MONEY_WINDOW then
				table.remove(self.coins, i)
				return "loot"
			end
		end
	end
	local function within(at)
		return at and now - at <= Observer.MONEY_WINDOW
	end
	if ctx.lootOpen and delta > 0 then
		return "loot"
	elseif ctx.merchant then
		if delta > 0 then
			return "vendor-sale"
		end
		return within(ctx.repairAt) and "repair" or "purchase"
	elseif ctx.mail then
		return "mail"
	elseif ctx.trade then
		return "trade"
	elseif delta < 0 and within(ctx.taxiAt) then
		return "travel"
	elseif delta < 0 and ctx.trainer then
		return "training"
	elseif delta > 0 and within(ctx.questAt) then
		return "quest"
	end
	if delta > 0 then
		self.looseMoney[#self.looseMoney + 1] = { amount = delta, at = now }
		if #self.looseMoney > 8 then
			table.remove(self.looseMoney, 1)
		end
	end
	return "unclassified"
end

------------------------------------------------------------------------------
-- Death cause
------------------------------------------------------------------------------

local CONTROL_PLAYER = 0x100
local TYPE_PET_OR_GUARDIAN = 0x1000 + 0x2000

local function bit(flags, mask)
	flags = flags or 0
	return math.floor(flags / mask) % 2 == 1
end

-- Damage to the player from the combat log.
function Observer:Hit(sourceGUID, sourceName, sourceFlags, now)
	self.lastHit = { guid = sourceGUID, name = sourceName, flags = sourceFlags, at = now }
end

-- PvP only for a player or a player-controlled pet/guardian; NPC only for a
-- creature not controlled by a player; everything else stays unknown.
function Observer:DeathCause(now)
	local h = self.lastHit
	self.lastHit = nil
	if not h or now - h.at > Observer.DAMAGE_WINDOW then
		return "unknown"
	end
	local t = guidType(h.guid)
	if t == "Player" then
		return "pvp", h.name
	end
	local playerControlled = bit(h.flags, CONTROL_PLAYER)
	local petLike = bit(h.flags, 0x1000) or bit(h.flags, 0x2000)
	if (t == "Pet" or t == "Creature") and playerControlled and petLike then
		return "pvp", h.name
	end
	if (t == "Creature" or t == "Vehicle") and h.flags and not playerControlled then
		return "npc", h.name
	end
	return "unknown", h.name
end
Observer.TYPE_PET_OR_GUARDIAN = TYPE_PET_OR_GUARDIAN

------------------------------------------------------------------------------
-- Localized message parsing
------------------------------------------------------------------------------

-- Turns a client format string into a Lua pattern. Returns pattern and the
-- argument order: order[i] = which format argument capture i holds.
function Observer.Pattern(fmt)
	if type(fmt) ~= "string" or fmt == "" then
		return nil
	end
	local order, n = {}, 0
	local out = {}
	local i = 1
	while i <= #fmt do
		local ch = fmt:sub(i, i)
		if ch == "%" then
			local pos, conv, len = fmt:match("^%%(%d)%$([sd])()", i)
			if pos then
				n = n + 1
				order[n] = tonumber(pos)
				out[#out + 1] = conv == "d" and "(%d+)" or "(.-)"
				i = len
			else
				local c = fmt:sub(i + 1, i + 1)
				if c == "s" or c == "d" then
					n = n + 1
					order[n] = n
					out[#out + 1] = c == "d" and "(%d+)" or "(.-)"
					i = i + 2
				elseif c == "%" then
					out[#out + 1] = "%%"
					i = i + 2
				else
					return nil
				end
			end
		else
			out[#out + 1] = ch:find("[%^%$%(%)%.%[%]%*%+%-%?]") and ("%" .. ch) or ch
			i = i + 1
		end
	end
	return "^" .. table.concat(out) .. "$", order
end

-- Returns the format arguments, in argument order, or nil.
function Observer.Match(text, pattern, order)
	if not pattern then
		return nil
	end
	local caps = { text:match(pattern) }
	if #caps == 0 then
		return nil
	end
	local args = {}
	for i, v in ipairs(caps) do
		args[order[i]] = v
	end
	return args
end

-- formats: list of { fmt, kind, multiple } built from the client globals.
function Observer.LootParser(formats)
	local compiled = {}
	for _, f in ipairs(formats) do
		local p, order = Observer.Pattern(f.fmt)
		if p then
			compiled[#compiled + 1] = { pattern = p, order = order, kind = f.kind, multiple = f.multiple }
		end
	end
	-- Multi-quantity forms first: "x%d" must win over the single form.
	table.sort(compiled, function(a, b)
		if a.multiple ~= b.multiple then
			return a.multiple and true or false
		end
		return #a.pattern > #b.pattern
	end)
	return function(text)
		if type(text) ~= "string" then
			return nil
		end
		for _, c in ipairs(compiled) do
			local args = Observer.Match(text, c.pattern, c.order)
			if args then
				local link = args[1]
				local qty = c.multiple and tonumber(args[2]) or 1
				local itemID = ns.ItemID(link)
				if itemID and qty and qty > 0 then
					return { itemID = itemID, qty = qty, link = link, kind = c.kind }
				end
				return nil, "unparsed"
			end
		end
		return nil
	end
end

-- denominations: { gold = "%d Gold", silver = "%d Silver", copper = "%d Copper" }.
function Observer.MoneyParser(denoms)
	local pats = {}
	for k, mult in pairs({ gold = 10000, silver = 100, copper = 1 }) do
		local fmt = denoms[k]
		if type(fmt) == "string" then
			local word = fmt:gsub("%%d", ""):gsub("^%s+", ""):gsub("%s+$", "")
			word = word:gsub("[%^%$%(%)%.%[%]%*%+%-%?]", "%%%0")
			if word ~= "" then
				pats[#pats + 1] = { pattern = "(%d+)%s*" .. word, mult = mult }
			end
		end
	end
	return function(text)
		if type(text) ~= "string" then
			return nil
		end
		local total, any = 0, false
		for _, p in ipairs(pats) do
			local n = text:match(p.pattern)
			if n then
				total = total + tonumber(n) * p.mult
				any = true
			end
		end
		return any and total or nil
	end
end
