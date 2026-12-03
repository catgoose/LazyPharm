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
Observer.AUCTION_WINDOW = 10 -- seconds from a post/bid/buy call to its wallet change
Observer.MAIL_TAKE_TTL = 30 -- seconds a mailbox take waits for its delivery
local SEEN_MAX = 256

function Observer.New()
	local o = setmetatable({}, Observer)
	o.seen, o.seenOrder = {}, {}
	o:Reset()
	return o
end

-- valuer(itemID, link) -> acquisition-time values (see Session valuation lots), set by
-- the event adapter; nil in tests that do not price receipts.
-- held: the value of stock leaving (opening or paused copies), for which
-- disenchanting is never assumed.
function Observer:Value(itemID, link, held)
	return self.valuer and self.valuer(itemID, link, held) or nil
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
	self.mailTakes = {}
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
-- ctx: transfer context { merchant, mail, bank, trade }. Returns source, meta
-- and, for a mailbox delivery, its parts (see MailItemParts).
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
		elseif ctx.mail or self:AwaitingMail(itemID, now) then
			local parts = self:MailItemParts(itemID, qty, now)
			return parts[1].src, nil, parts
		elseif ctx.auction then
			return self:AuctionDeliverySource(itemID, qty)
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

-- Books `qty` of a receipt under `source`. A bag gain already booked as
-- unexplained is this receipt arriving late: it takes that gain's quantity.
local function bookReceipt(session, id, qty, source, meta)
	local left = qty
	local it = session.items[id]
	local pool = it and it.unexplainedIn
	if pool then
		for _, src in ipairs(ns.SortedKeys(pool)) do
			if left <= 0 then
				break
			end
			local take = math.min(left, pool[src])
			if take > 0 and session:Reclassify(id, take, src, source, meta) then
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
		session:In(id, left, source, meta)
	end
end

-- Mailbox deliveries the bags showed before their receipt line: booked from
-- the mails' evidence, so a late "You receive item" line for them is no new
-- item. Returns the quantity of `qty` they already account for.
local function bookedFromMail(it, qty, now)
	local list = it and it.mailIn
	if not list then
		return 0
	end
	local n, live = 0, {}
	for _, e in ipairs(list) do
		if now - e.at <= Observer.MAIL_TAKE_TTL then
			local k = math.min(e.q, qty - n)
			e.q, n = e.q - k, n + k
			if e.q > 0 then
				live[#live + 1] = e
			end
		end
	end
	it.mailIn = #live > 0 and live or nil
	return n
end

-- Books a receipt line once per identity. Returns the source, or nil for a
-- duplicate or a receipt outside recording. A mailbox delivery may be split
-- across several mails' sources.
function Observer:Receipt(session, r, now, ctx)
	if not self:FirstSeen(r.identity) then
		return nil, "duplicate"
	end
	if not session or not session:Recording() then
		return nil, "not-recording"
	end
	self.session = session
	local qty = r.qty
	if r.kind == "pushed" then
		qty = qty - bookedFromMail(session.items[r.itemID], qty, now)
		if qty <= 0 then
			return "mail", "booked"
		end
	end
	local source, shared, parts = self:Classify(r.itemID, qty, r.kind, now, ctx)
	local meta = { link = r.link, at = now, ref = r.identity, ev = "receipt", conf = source == "unknown" and "unknown" or "linked", val = self:Value(r.itemID, r.link) }
	for k, v in pairs(shared or {}) do
		meta[k] = v
	end
	for _, p in ipairs(parts or { { src = source, q = qty } }) do
		bookReceipt(session, r.itemID, p.q, p.src, meta)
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

local function residualSource(self, now, ctx, id, qty)
	if ctx.merchant then
		return "purchase"
	elseif ctx.mail or (not (ctx.auction or ctx.bank or ctx.trade) and self:AwaitingMail(id, now)) then
		-- An item taken from the mailbox may arrive after the mailbox closed.
		local parts = self:MailItemParts(id, qty, now)
		return parts[1].src, nil, parts
	elseif ctx.auction then
		return self:AuctionDeliverySource(id, qty)
	elseif ctx.bank then
		return "bank"
	elseif ctx.trade then
		return "trade"
	end
	local craft = ctx.craft or self:Context("craft", now)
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
-- A craft cast seen with the change is witnessed the same way, so an input
-- that settles after the craft window still counts as craft input.
local CONTEXT_KEYS = { "merchant", "mail", "auction", "bank", "trade", "destroyedAt" }
local TRANSFER_KEYS = { "merchant", "mail", "auction", "bank", "trade" }
local function witness(self, prev, ctx, now)
	local w = {}
	for _, k in ipairs(CONTEXT_KEYS) do
		w[k] = (prev and prev[k]) or ctx[k] or nil
	end
	w.craft = (prev and prev.craft) or self:Context("craft", now)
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
	elseif ctx.auction then
		return "ah-post" -- listed, still owned until the sale is collected
	elseif ctx.bank then
		return "bank"
	elseif ctx.trade then
		return "trade"
	elseif ctx.destroyedAt and now - ctx.destroyedAt <= Observer.SETTLE + 2 then
		return "destroyed"
	elseif ctx.craft or self:Context("craft", now) then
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
	self.session = session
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
					local meta = { at = now, ev = "claim", conf = "linked", val = self:Value(id, nil, true) }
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
						local src, shared, parts
						if mixed then
							src = "unknown"
						else
							src, shared, parts = residualSource(self, now, wctx, id, r)
						end
						local meta = { at = now, ev = "bags", conf = mixed and "ambiguous" or (src == "unknown" and "unknown" or "context"), val = self:Value(id) }
						for k, v in pairs(shared or {}) do
							meta[k] = v
						end
						for _, p in ipairs(parts or { { src = src, q = r } }) do
							session:In(id, p.q, p.src, meta)
							if p.take then
								-- Explained by a mail taken: a late receipt line is this delivery.
								it.mailIn = it.mailIn or {}
								it.mailIn[#it.mailIn + 1] = { q = p.q, at = now }
							else
								it.unexplainedIn = it.unexplainedIn or {}
								it.unexplainedIn[p.src] = (it.unexplainedIn[p.src] or 0) + p.q
							end
							booked[#booked + 1] = { itemID = id, qty = p.q, kind = "in", tag = p.src }
						end
					elseif r < 0 then
						local reason = mixed and "unclassified" or residualReason(self, now, wctx)
						session:Out(id, -r, reason, { at = now, ev = "bags", conf = mixed and "ambiguous" or (reason == "unclassified" and "unknown" or "context"), val = self:Value(id, nil, true) })
						if reason == "unclassified" then
							it.unexplainedOut = (it.unexplainedOut or 0) - r
						end
						booked[#booked + 1] = { itemID = id, qty = -r, kind = "out", tag = reason }
					end
					self.stable[id] = nil
				end
			else
				self.stable[id] = { r = r, since = now, ctx = witness(self, st and st.ctx, ctx, now) }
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

------------------------------------------------------------------------------
-- Mailbox and auction house
------------------------------------------------------------------------------

-- A mailbox take the player just asked for (TakeInboxItem/Money,
-- AutoLootMailItem), read from the row at that moment. Nothing is booked
-- here: only an observed wallet or bag change consumes it, and an unanswered
-- take expires. take = { kind = "buyer" | "seller" | "return" | "refund" |
-- "cod" | "mail" | "invoice", money, cod, items = {[itemID] = n}, name,
-- count, paid (buyer total), gross (seller total), sentAt (estimated) }.
function Observer:MailTake(take, now)
	local live = {}
	for _, t in ipairs(self.mailTakes) do
		if now - t.at <= Observer.MAIL_TAKE_TTL then
			live[#live + 1] = t
		end
	end
	take.at = now
	take.items = take.items or {}
	live[#live + 1] = take
	self.mailTakes = live
end

local function liveTake(self, now, fits)
	for _, t in ipairs(self.mailTakes) do
		if now - t.at <= Observer.MAIL_TAKE_TTL and fits(t) then
			return t
		end
	end
end

-- Whether a recent take still waits for this item.
function Observer:AwaitingMail(itemID, now)
	return liveTake(self, now, function(t)
		return (t.items[itemID] or 0) > 0
	end) ~= nil
end

-- The recent takes whose money (delta > 0) or COD charge (delta < 0) add up to
-- one wallet change: several collections can arrive as one update. Mails are
-- collected in order, so the shortest run of consecutive takes (earliest
-- first) that adds up is tried first, at any batch size. Only when no run
-- fits are the first MAX_COMBINE takes searched for a subset (fewest takes,
-- then oldest). Returns { {take, amount} } or nil.
local MAX_COMBINE = 12
function Observer:MatchTakes(delta, now)
	local cands = {}
	for _, t in ipairs(self.mailTakes) do
		local amt = delta > 0 and t.money or (delta < 0 and t.cod) or nil
		if amt and amt > 0 and now - t.at <= Observer.MAIL_TAKE_TTL then
			cands[#cands + 1] = { take = t, amount = amt }
		end
	end
	local want = math.abs(delta)
	local from, to
	for i = 1, #cands do
		local total = 0
		for j = i, #cands do
			total = total + cands[j].amount
			if total == want then
				if not from or j - i < to - from then
					from, to = i, j
				end
				break
			elseif total > want then
				break
			end
		end
	end
	if from then
		local run = {}
		for i = from, to do
			run[#run + 1] = cands[i]
		end
		return run
	end
	local n = math.min(#cands, MAX_COMBINE)
	local best, bestCount
	for mask = 1, 2 ^ n - 1 do
		local total, count, m, pick = 0, 0, mask, {}
		for i = 1, n do
			if m % 2 == 1 then
				total, count = total + cands[i].amount, count + 1
				pick[#pick + 1] = cands[i]
			end
			m = math.floor(m / 2)
		end
		if total == want and (not bestCount or count < bestCount) then
			best, bestCount = pick, count
		end
	end
	return best
end

local MAIL_ITEM_SOURCE = { ["return"] = "ah-return", cod = "cod" }

-- Sources of `qty` of an item arriving from the mailbox, split across the
-- recent takes that hold it (oldest first): { {src, q, take = true} }, plus
-- { src = "mail", q } for any quantity no take explains. An AH buyer invoice
-- is an in-session purchase only if it matches an AH debit recorded while
-- recording (see Session:MatchAuctionBuy); otherwise it is owned stock.
function Observer:MailItemParts(itemID, qty, now)
	local parts, bySrc, left = {}, {}, qty or 1
	local function add(src, n, take)
		local key = src .. (take and "+" or "")
		if bySrc[key] then
			bySrc[key].q = bySrc[key].q + n
		else
			bySrc[key] = { src = src, q = n, take = take }
			parts[#parts + 1] = bySrc[key]
		end
	end
	for _, t in ipairs(self.mailTakes) do
		if left <= 0 then
			break
		end
		local have = t.items[itemID] or 0
		if have > 0 and now - t.at <= Observer.MAIL_TAKE_TTL then
			local n = math.min(have, left)
			t.items[itemID], left = have - n, left - n
			local src = MAIL_ITEM_SOURCE[t.kind] or "mail"
			if t.kind == "buyer" then
				if t.pair == nil then
					t.pair = (self.session and self.session:MatchAuctionBuy(itemID, t.count, t.paid, t.sentAt)) or false
				end
				src = t.pair and "ah-purchase" or "ah-owned"
			end
			add(src, n, true)
		end
	end
	if left > 0 then
		add("mail", left, false)
	end
	return parts
end

-- An item arriving in the bags at the AH (a client that delivers purchases
-- directly): an in-session purchase only when an AH debit names this item.
-- A debit without an item stays unmatched; timing alone is no identity.
function Observer:AuctionDeliverySource(itemID, qty)
	local s = self.session
	if s and s:MatchAuctionBuy(itemID, qty, nil) then
		return "ah-purchase"
	end
	return "ah-owned"
end

-- ctx: { lootOpen, merchant, repairAt, mail, auction, postAt, buyAt, buy,
--        trade, taxiAt, trainer, questAt, closedAt = {[window] = time} }
-- A window closed within MONEY_WINDOW still explains a late wallet change
-- when no window is open. Returns the category and, for mailbox takes and AH
-- debits, the evidence (see BookMoney).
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
	local open = {}
	local any = false
	for _, k in ipairs({ "merchant", "mail", "auction", "trade", "trainer" }) do
		open[k] = ctx[k] and true or nil
		any = any or open[k] ~= nil
	end
	if not any and ctx.closedAt then
		for k, at in pairs(ctx.closedAt) do
			open[k] = within(at) or nil
		end
	end
	if ctx.lootOpen and delta > 0 then
		return "loot"
	elseif open.merchant then
		if delta > 0 then
			return "vendor-sale"
		end
		return within(ctx.repairAt) and "repair" or "purchase"
	end
	-- Mailbox collections, also when the wallet updates after the mailbox closed.
	if open.mail or not any then
		local takes = self:MatchTakes(delta, now)
		if takes then
			for _, p in ipairs(takes) do
				if delta > 0 then
					p.take.money = nil
				else
					p.take.cod = nil
				end
			end
			return "mailbox", takes
		elseif open.mail then
			-- Mailbox cash no observed take explains: kept apart and reported,
			-- neither a sale nor a personal transfer.
			return "mail-unresolved"
		end
	end
	if open.auction then
		if delta > 0 then
			return "auction"
		end
		local aw = function(at)
			return at and now - at <= Observer.AUCTION_WINDOW
		end
		if aw(ctx.postAt) and not (aw(ctx.buyAt) and ctx.buyAt > ctx.postAt) then
			return "ah-deposit"
		end
		local buy = aw(ctx.buyAt) and (ctx.buy or {}) or nil
		return buy and "ah-purchase" or "auction", { debit = buy or {} }
	elseif open.trade then
		return "trade"
	elseif delta < 0 and within(ctx.taxiAt) then
		return "travel"
	elseif delta < 0 and open.trainer then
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

-- Books the cash of one mailbox take. A collected AH sale settles the listed
-- copies it sold when a listing recorded this session supports it (see
-- Session:MatchListing); proceeds for an unsupported or unidentified sale,
-- like a refund of a bid not recorded this session, are owned stock turned
-- into cash ("ah-prior"), never new earnings. Returns the category.
local function bookTake(self, session, t, amount, now)
	if t.kind == "seller" then
		local count = t.count or 0
		local id = t.name and self.resolveName and self.resolveName(t.name, session)
		local listing = id and count > 0 and session:MatchListing(id, count, t.gross, t.sentAt)
		local n = listing and session:SettleSale(id, math.min(count, session:Listed(id)), now) or 0
		if n >= count and n > 0 then
			session:Money(amount, "ah-sale", now)
			return "ah-sale"
		elseif n > 0 then
			-- Fewer copies still listed than the invoice sold: the rest left
			-- the bags before recording.
			local part = math.floor(amount * n / count + 0.5)
			session:Money(part, "ah-sale", now)
			session:Money(amount - part, "ah-prior", now)
			return "ah-sale"
		end
		session:Money(amount, "ah-prior", now)
		return "ah-prior"
	elseif t.kind == "refund" then
		local cat = session:MatchAuctionBuy(nil, nil, amount, t.sentAt) and "ah-refund" or "ah-prior"
		session:Money(amount, cat, now)
		return cat
	elseif t.kind == "cod" and amount < 0 then
		session:Money(amount, "cod", now)
		return "cod"
	end
	session:Money(amount, "mail", now)
	return "mail"
end

-- Classifies and books one observed wallet change; one change may collect
-- several mails at once. An AH debit may later be matched by its delivery.
-- Returns the category booked last.
function Observer:BookMoney(session, delta, now, ctx)
	if not session or not session:Recording() or delta == 0 then
		return nil
	end
	self.session = session
	local cat, ev = self:ClassifyMoney(delta, now, ctx)
	if cat == "mailbox" then
		local last
		for _, p in ipairs(ev) do
			last = bookTake(self, session, p.take, delta > 0 and p.amount or -p.amount, now)
		end
		return last
	elseif (cat == "ah-purchase" or cat == "auction") and delta < 0 then
		session:AuctionDebit(-delta, ev and ev.debit, now)
	end
	session:Money(delta, cat, now)
	return cat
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
