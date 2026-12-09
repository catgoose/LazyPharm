-- Deterministic tests for the pure LazyPharm modules (session, observer,
-- report, store). Run from the repository root:  lua5.1 LazyPharm/tests/run.lua
-- These fake only module inputs; they say nothing about in-client API behavior.

local root = (arg and arg[0] or ""):match("^(.*)/tests/run%.lua$") or "LazyPharm"
local ns = {}
for _, f in ipairs({ "Core", "Money", "Rules", "Valuation", "Session", "Observer", "Report", "Store" }) do
	local chunk = assert(loadfile(root .. "/" .. f .. ".lua"))
	chunk("LazyPharm", ns)
end
local Session, Observer, Report, Store, Money, Rules = ns.Session, ns.Observer, ns.Report, ns.Store, ns.Money, ns.Rules
local M = Rules.Materials

local passed, failed, current = 0, 0, ""
local function check(cond, msg)
	if cond then
		passed = passed + 1
	else
		failed = failed + 1
		print(("FAIL [%s] %s"):format(current, msg))
	end
end
local function eq(a, b, msg)
	check(a == b, ("%s: expected %s, got %s"):format(msg, tostring(b), tostring(a)))
end
local function near(a, b, msg)
	check(a ~= nil and math.abs(a - b) < 1e-6, ("%s: expected %s, got %s"):format(msg, tostring(b), tostring(a)))
end
local function test(name, fn)
	current = name
	local ok, err = pcall(fn)
	if not ok then
		failed = failed + 1
		print(("ERROR [%s] %s"):format(name, tostring(err)))
	end
end

-- Items used by the fixtures.
local POTION, LEATHER, ORE, HERB, FISH, SHARD, SWORD, TRASH, CLOTH, BREAD, BOUND = 3385, 4304, 2772, 3818, 6362, M.LARGE_BRILLIANT, 15000, 5000, 4338, 4540, 9000
local RING, STONE, GEM = 9100, 2836, 1705
local INFO = {
	[RING] = { name = "Blue Ring", quality = 3, stackSize = 1, sellPrice = 800, classID = 4, subclassID = 0, itemLevel = 50, equipLoc = "INVTYPE_FINGER" },
	[STONE] = { name = "Coarse Stone", quality = 1, stackSize = 20, sellPrice = 15, classID = 7 },
	[GEM] = { name = "Lesser Moonstone", quality = 2, stackSize = 20, sellPrice = 400, classID = 7 },
	[POTION] = { name = "Mana Potion", quality = 1, stackSize = 5, sellPrice = 100, classID = 0 },
	[LEATHER] = { name = "Thick Leather", quality = 1, stackSize = 20, sellPrice = 150, classID = 7 },
	[ORE] = { name = "Iron Ore", quality = 1, stackSize = 20, sellPrice = 150, classID = 7 },
	[HERB] = { name = "Fadeleaf", quality = 1, stackSize = 20, sellPrice = 50, classID = 7 },
	[FISH] = { name = "Raw Fish", quality = 1, stackSize = 20, sellPrice = 4, classID = 0 },
	[SHARD] = { name = "Large Brilliant Shard", quality = 3, stackSize = 20, sellPrice = 0, classID = 7 },
	[SWORD] = { name = "Green Sword", quality = 2, stackSize = 1, sellPrice = 2000, classID = 2, subclassID = 7, itemLevel = 58, equipLoc = "INVTYPE_WEAPON" },
	[TRASH] = { name = "Broken Fang", quality = 0, stackSize = 10, sellPrice = 300, classID = 15 },
	[CLOTH] = { name = "Mageweave", quality = 1, stackSize = 20, sellPrice = 25, classID = 7 },
	[BREAD] = { name = "Bread", quality = 1, classID = 0, sellPrice = 1 }, -- stack size unknown
	[BOUND] = { name = "Bound Trinket", quality = 2, stackSize = 1, sellPrice = 500, classID = 4, subclassID = 0, itemLevel = 50, bindType = 1, equipLoc = "INVTYPE_TRINKET" },
}

local function env(quotes, disp, extra)
	local e = {
		now = extra and extra.now or 0,
		info = function(id)
			return INFO[id]
		end,
		quote = function(id)
			local u = quotes and quotes[id]
			if u then
				return { itemID = id, unit = u, ageDays = 0, provider = "test" }
			end
			return nil
		end,
		disposition = function(id, info)
			if disp and disp[id] then
				return disp[id], true
			end
			return Report.DefaultDisposition(info), false
		end,
		feeBps = 500,
		feeSource = "user",
		maxAgeDays = 3,
	}
	for k, v in pairs(extra or {}) do
		e[k] = v
	end
	return e
end

local made = {} -- every fixture session, replayed against its event log later
local function fresh(opening, money, t)
	t = t or 0
	local s = Session.New({ spot = "Camp", zone = "Feralas", area = "Camp Mojache", character = "Me-Realm" }, t, opening or {}, money or 0)
	made[#made + 1] = s
	return s, Observer.New()
end

local function loot(o, s, id, qty, line, t, kind)
	return o:Receipt(s, { itemID = id, qty = qty, link = "item:" .. id, kind = kind or "loot", identity = line and ("loot:" .. line) or nil }, t or 0, {})
end

-- Applies a reconcile and then lets residuals settle.
local function settle(o, s, counts, t, ctx)
	o:Reconcile(s, counts, t, ctx)
	o:Reconcile(s, counts, t + Observer.SETTLE, ctx)
end

------------------------------------------------------------------------------
-- 1. Receipts, opening stock and transfers
------------------------------------------------------------------------------

test("opening balances are not income; identical pickups count, duplicates do not", function()
	local s, o = fresh({ [CLOTH] = 40 })
	for i = 1, 5 do
		loot(o, s, CLOTH, 1, i)
	end
	loot(o, s, CLOTH, 1, 3) -- the same line delivered again
	eq(s.items[CLOTH].inBy.unknown, 5, "five receipts without a loot window are unknown source")
	eq(s:Expected(CLOTH), 45, "expected balance")
	settle(o, s, { [CLOTH] = 45 }, 10)
	eq(Session.Sum(s.items[CLOTH].inBy), 5, "bag counts never book the receipts again")
	local R = Report.Build(s, env({ [CLOTH] = 100 }))
	eq(R.byID[CLOTH].gained, 5, "opening stock is not gained")
end)

test("party loot and failed pickups are excluded; slot moves are no flow", function()
	local parse = Observer.LootParser({ { fmt = "You receive loot: %s.", kind = "loot" }, { fmt = "You receive loot: %sx%d.", kind = "loot", multiple = true } })
	check(parse("Bob receives loot: |cff|Hitem:4338::|h[Mageweave]|h|r.") == nil, "another player's loot does not match")
	local s, o = fresh({ [CLOTH] = 10 })
	-- Full bags: no receipt line and no count change.
	settle(o, s, { [CLOTH] = 10 }, 5)
	eq(Session.Sum(s.items[CLOTH].inBy), 0, "no receipt booked")
	-- Moving stacks between bags leaves the total unchanged.
	settle(o, s, { [CLOTH] = 10 }, 20)
	eq(Session.Sum(s.items[CLOTH].outBy), 0, "no outflow for a slot move")
end)

test("bank and mail crossings are transfers, not consumption", function()
	local s, o = fresh({ [CLOTH] = 20, [POTION] = 4 })
	settle(o, s, { [CLOTH] = 0, [POTION] = 4 }, 5, { bank = true })
	eq(s.items[CLOTH].outBy.bank, 20, "bank deposit labeled")
	check(s.items[CLOTH].outBy.consumed == nil, "not consumption")
	settle(o, s, { [CLOTH] = 0, [POTION] = 2 }, 20, { mail = true })
	eq(s.items[POTION].outBy.mail, 2, "mail attachment labeled")
	local R = Report.Build(s, env({ [CLOTH] = 100, [POTION] = 50 }))
	eq(R.byID[CLOTH].resourceNet, 0, "transfers excluded from resource change")
	eq(R.inventory, 0, "no estimated value lost to a transfer")
end)

------------------------------------------------------------------------------
-- 2. Consumables
------------------------------------------------------------------------------

test("ten potions, five gained and three used", function()
	local s, o = fresh({ [POTION] = 10 })
	for i = 1, 5 do
		loot(o, s, POTION, 1, "p" .. i)
	end
	settle(o, s, { [POTION] = 15 }, 1)
	for i = 1, 3 do
		o:ExpectOut(POTION, 1, "consumed", 10 + i)
		o:Reconcile(s, { [POTION] = 15 - i }, 10 + i)
	end
	local R = Report.Build(s, env({ [POTION] = 50 }))
	local row = R.byID[POTION]
	eq(row.inQty, 5, "+5 gained")
	eq(row.outBy.consumed, 3, "-3 used")
	eq(row.net, 2, "net +2")
	eq(row.current, 12, "closing twelve")
	eq(#R.consumables, 1, "listed under consumables")
	eq(R.consumables[1].used, 3, "consumable use")
end)

test("gain and use in the same update keep both gross flows", function()
	local s, o = fresh({ [POTION] = 1 })
	o:Reconcile(s, { [POTION] = 1 }, 0)
	loot(o, s, POTION, 1, "a")
	o:ExpectOut(POTION, 1, "consumed", 1, nil, nil, { spell = 437 })
	-- The bags never show a change: the use spell succeeding is the evidence.
	o:Reconcile(s, { [POTION] = 1 }, 1)
	check(s.items[POTION].outBy.consumed == nil, "not confirmed by an unchanged count alone")
	check(not o:SpellSucceeded(999), "an unrelated spell confirms nothing")
	check(o:SpellSucceeded(437), "the potion's spell succeeded")
	o:Reconcile(s, { [POTION] = 1 }, 2)
	eq(s.items[POTION].inBy.unknown, 1, "gained")
	eq(s.items[POTION].outBy.consumed, 1, "used")
	local R = Report.Build(s, env({}))
	eq(R.byID[POTION].contribution, 0, "found-and-used nets to zero even unpriced")
	check(R.complete, "a zero net needs no price")
end)

test("failed use, interrupted channel and charged items", function()
	local s, o = fresh({ [POTION] = 3, [BREAD] = 2, [SWORD] = 1 })
	o:ExpectOut(POTION, 1, "consumed", 0) -- failed: nothing consumed
	o:Reconcile(s, { [POTION] = 3, [BREAD] = 2, [SWORD] = 1 }, 1)
	o:Reconcile(s, { [POTION] = 3, [BREAD] = 2, [SWORD] = 1 }, 1 + Observer.CLAIM_TTL + 1)
	eq(Session.Sum(s.items[POTION].outBy), 0, "failed use counts zero")
	-- Food consumed at channel start counts even if the channel is interrupted.
	o:ExpectOut(BREAD, 1, "consumed", 20)
	o:Reconcile(s, { [POTION] = 3, [BREAD] = 1, [SWORD] = 1 }, 21)
	eq(s.items[BREAD].outBy.consumed, 1, "interrupted channel after consumption")
	-- A reusable/charged item keeps its count: nothing is charged.
	o:ExpectOut(SWORD, 1, "consumed", 30)
	settle(o, s, { [POTION] = 3, [BREAD] = 1, [SWORD] = 1 }, 31)
	eq(Session.Sum(s.items[SWORD].outBy), 0, "charged item not consumed")
	-- A decrease without a use is unexplained, not consumption.
	settle(o, s, { [POTION] = 2, [BREAD] = 1, [SWORD] = 1 }, 60)
	eq(s.items[POTION].outBy.unclassified, 1, "ambiguous loss stays unclassified")
end)

------------------------------------------------------------------------------
-- 3. Gathering and crafting provenance
------------------------------------------------------------------------------

local function lootWindow(o, slots, t, fishing)
	return o:LootOpened(slots, t, fishing)
end

test("skinning versus ordinary loot of the same material", function()
	local s, o = fresh()
	local t = 0
	for i = 1, 16 do
		t = t + 10
		o:CastSucceeded("skinning", t)
		lootWindow(o, { { itemID = LEATHER, qty = 5, sourceGUID = "Creature-0-1-2-3-100-" .. i } }, t + 1)
		loot(o, s, LEATHER, 5, "s" .. i, t + 1)
		o:LootClosed(t + 2)
	end
	for i = 1, 6 do
		t = t + 10
		lootWindow(o, { { itemID = LEATHER, qty = 1, sourceGUID = "Creature-0-1-2-3-200-" .. i } }, t)
		loot(o, s, LEATHER, 1, "l" .. i, t)
		o:LootClosed(t + 1)
	end
	local it = s.items[LEATHER]
	eq(it.inBy.skinning, 80, "skinning +80")
	eq(it.inBy.loot, 6, "ordinary +6")
	s.active = 1800
	s.state = "stopped"
	local R = Report.Build(s, env({ [LEATHER] = 200 }))
	eq(R.byID[LEATHER].gained, 86, "total +86")
	near(R.byID[LEATHER].gainedPerHour, 172, "total rate")
	local skin
	for _, g in ipairs(R.groups) do
		if g.source == "skinning" then
			skin = g
		end
	end
	near(skin.rows[1].perHour, 160, "skinning-only rate 160/h")
	-- Selling later does not erase gross production.
	s.state = "recording"
	settle(o, s, { [LEATHER] = 0 }, t + 100, { merchant = true })
	s.state = "stopped"
	R = Report.Build(s, env({ [LEATHER] = 200 }))
	eq(R.byID[LEATHER].inBy.skinning, 80, "gross skinning kept after sale")
	eq(R.byID[LEATHER].outBy["vendor-sale"], 86, "sale recorded as an outflow")
end)

test("failed and expired casts cannot claim unrelated loot", function()
	local s, o = fresh()
	o:CastSucceeded("skinning", 0)
	o:CastFailed("skinning")
	lootWindow(o, { { itemID = LEATHER, qty = 1, sourceGUID = "Creature-1" } }, 1)
	loot(o, s, LEATHER, 1, "a", 1)
	o:LootClosed(2)
	eq(s.items[LEATHER].inBy.loot, 1, "after a failed cast it is loot")
	o:CastSucceeded("skinning", 10)
	lootWindow(o, { { itemID = LEATHER, qty = 1, sourceGUID = "Creature-2" } }, 10 + Observer.CAST_WINDOW + 1)
	loot(o, s, LEATHER, 1, "b", 17)
	eq(s.items[LEATHER].inBy.loot, 2, "after an expired cast it is loot")
	check(s.items[LEATHER].inBy.skinning == nil, "no stolen provenance")
	-- One cast tags one window only.
	o:LootClosed(18)
	o:CastSucceeded("skinning", 30)
	lootWindow(o, { { itemID = LEATHER, qty = 2, sourceGUID = "Creature-3" } }, 31)
	loot(o, s, LEATHER, 2, "c", 31)
	o:LootClosed(32)
	lootWindow(o, { { itemID = LEATHER, qty = 1, sourceGUID = "Creature-4" } }, 33)
	loot(o, s, LEATHER, 1, "d", 33)
	eq(s.items[LEATHER].inBy.skinning, 2, "skinning window")
	eq(s.items[LEATHER].inBy.loot, 3, "the next corpse is ordinary loot")
end)

test("mining, herbalism, fishing and crafting keep separate sources", function()
	local s, o = fresh()
	o:CastSucceeded("mining", 0)
	lootWindow(o, { { itemID = ORE, qty = 3, sourceGUID = "GameObject-0-1-2-3-1731-1" } }, 1)
	loot(o, s, ORE, 3, "m1", 1)
	o:LootClosed(2)
	lootWindow(o, { { itemID = ORE, qty = 1, sourceGUID = "Creature-0-1-2-3-9-1" } }, 10)
	loot(o, s, ORE, 1, "m2", 10)
	o:LootClosed(11)
	o:CastSucceeded("herbalism", 20)
	lootWindow(o, { { itemID = HERB, qty = 2, sourceGUID = "GameObject-0-1-2-3-1-2" } }, 21)
	loot(o, s, HERB, 2, "h1", 21)
	o:LootClosed(22)
	lootWindow(o, { { itemID = FISH, qty = 1 } }, 30, true)
	loot(o, s, FISH, 1, "f1", 30)
	o:LootClosed(31)
	-- A chest is ordinary loot without a gather cast.
	lootWindow(o, { { itemID = HERB, qty = 1, sourceGUID = "GameObject-0-1-2-3-2-3" } }, 40)
	loot(o, s, HERB, 1, "h2", 40)
	o:LootClosed(41)
	o:CastSucceeded("craft", 50, { profession = "Alchemy" })
	loot(o, s, POTION, 2, "c1", 51, "created")
	o:ExpectOut(HERB, 3, "craft-input", 51, nil, nil, { confirmed = true })
	settle(o, s, { [ORE] = 4, [HERB] = 0, [FISH] = 1, [POTION] = 2 }, 52)
	eq(s.items[ORE].inBy.mining, 3, "mined ore")
	eq(s.items[ORE].inBy.loot, 1, "looted ore stays separate")
	eq(s.items[HERB].inBy.herbalism, 2, "herbs gathered")
	eq(s.items[HERB].inBy.loot, 1, "chest herb is loot")
	eq(s.items[FISH].inBy.fishing, 1, "fishing")
	eq(s.items[POTION].inBy.crafting, 2, "crafted output")
	eq(s.items[POTION].prof.Alchemy, 2, "profession metadata")
	eq(s.items[HERB].outBy["craft-input"], 3, "craft input recorded as use")
	local R = Report.Build(s, env({}))
	local total = 0
	for _, g in ipairs(R.groups) do
		total = total + g.total
	end
	eq(total, 10, "group subtotals equal receipts (no double counting)")
	eq(#R.coverage.unpriced, 0, "vendor values price every row when AH quotes are absent")
	eq(#R.coverage.gaps, 4, "and say an AH price might have been higher")
	eq(R.byID[ORE].gained, 4, "quantities survive missing prices")
end)

------------------------------------------------------------------------------
-- 4. Disenchanting
------------------------------------------------------------------------------

local function disenchant(o, s, input, t, outputs, line)
	local tid = s:Transform("disenchant", t, { itemID = input })
	o:CastSucceeded("disenchant", t, { transform = tid })
	o:ExpectOut(input, 1, "de-input", t, { transform = tid }, nil, { confirmed = true })
	local slots = {}
	for id, q in pairs(outputs) do
		slots[#slots + 1] = { itemID = id, qty = q, sourceGUID = "Item-0-1-" .. t }
	end
	lootWindow(o, slots, t + 1)
	lootWindow(o, slots, t + 1) -- LOOT_OPENED after LOOT_READY: same window
	for id, q in pairs(outputs) do
		loot(o, s, id, q, line .. id, t + 1)
	end
	o:LootClosed(t + 2)
	return tid
end

test("observed DE links input and outputs; opening stock is not found loot", function()
	local s, o = fresh({ [SWORD] = 1 })
	lootWindow(o, { { itemID = SWORD, qty = 1, sourceGUID = "Creature-5" } }, 1)
	loot(o, s, SWORD, 1, "g1", 1)
	o:LootClosed(2)
	o:Reconcile(s, { [SWORD] = 2 }, 2)
	local t1 = disenchant(o, s, SWORD, 10, { [SHARD] = 1 }, "d1")
	o:Reconcile(s, { [SWORD] = 1, [SHARD] = 1 }, 12)
	local t2 = disenchant(o, s, SWORD, 20, { [SHARD] = 1 }, "d2")
	o:Reconcile(s, { [SWORD] = 0, [SHARD] = 2 }, 22)
	local tr1, tr2 = s.transforms[t1], s.transforms[t2]
	eq(tr1.outputs[SHARD], 1, "first output linked")
	eq(tr1.input.itemID, SWORD, "first input linked")
	eq(tr1.input.found, true, "found gear")
	eq(tr2.input.found, false, "second copy came from opening stock")
	eq(s.items[SHARD].inBy.disenchant, 2, "outputs counted once despite duplicate windows")
	check(s.items[SHARD].inBy.loot == nil, "outputs are not fresh drops")
	local R = Report.Build(s, env({ [SHARD] = 10000, [SWORD] = 5000 }))
	eq(R.byID[SWORD].resourceNet, -1, "net intact gear: +1 found, -2 DE")
	-- DE replaces input value: shards 2 x 9500 minus swords 2 x 4750 plus found 4750.
	near(R.inventory, 2 * 9500 - 4750, "DE swaps input value for outputs")
end)

test("creature loot near a DE cast is not relabeled; unlinked DE is flagged", function()
	local s, o = fresh()
	local tid = s:Transform("disenchant", 0)
	o:CastSucceeded("disenchant", 0, { transform = tid })
	lootWindow(o, { { itemID = SHARD, qty = 1, sourceGUID = "Creature-9" } }, 1)
	loot(o, s, SHARD, 1, "x", 1)
	eq(s.items[SHARD].inBy.loot, 1, "creature loot stays loot")
	local R = Report.Build(s, env({}))
	eq(R.transforms[1].confidence, "no input or output observed", "unresolved transform flagged")
end)

------------------------------------------------------------------------------
-- 5. Timing and lifecycle
------------------------------------------------------------------------------

test("rates, pause, resume rebase, stop, repeated commands and reload", function()
	local s, o = fresh({ [CLOTH] = 0 }, 1000, 0)
	loot(o, s, CLOTH, 10, "a", 0)
	s:Fold(1800)
	eq(s.active, 1800, "active seconds")
	local R = Report.Build(s, env({ [CLOTH] = 100 }, nil, { now = 1800 }))
	near(R.byID[CLOTH].gainedPerHour, 20, "exact gain rate")
	check(s:Pause(1800), "pause")
	check(not s:Pause(1900), "repeated pause is a no-op")
	check(not s:In(CLOTH, 5, "loot"), "flows excluded while paused")
	-- During the break: 3 cloth vendored and 500 copper spent.
	check(s:Resume(5400, { [CLOTH] = 7 }, 500, false), "resume")
	eq(s.active, 1800, "paused time excluded")
	eq(s.items[CLOTH].paused, -3, "pause change rebased, not a flow")
	eq(Session.Sum(s.items[CLOTH].outBy), 0, "no outflow from the break")
	eq(s:Wallet(), 500, "wallet rebased")
	eq(Session.Sum(s.money.outBy), 0, "no spending booked from the break")
	check(not s:Resume(5400, {}, 0), "repeated resume is a no-op")
	-- Reload: the run pauses at its last saved moment, offline time excluded.
	s:Fold(6000)
	s:Pause(s.intervalAt, "reload")
	eq(s.active, 2400, "reload adds no offline time")
	s:Resume(90000, { [CLOTH] = 7 }, 500, false)
	s:Fold(90060)
	check(s:Stop(90060), "stop")
	check(not s:Stop(99999), "repeated stop is a no-op")
	eq(s.active, 2460, "stop freezes time")
	check(not s:In(CLOTH, 1, "loot"), "stopped run takes no observations")
	local a = s:ActiveSeconds(200000)
	eq(a, 2460, "stopped time does not grow")
end)

test("stable spot identity across location changes; rates warm up", function()
	local s = fresh()
	s:Locate("Feralas", "Lower Wilds", 10)
	s:Locate("Feralas", "Lower Wilds", 11)
	eq(s:Label(), "Camp", "spot name unchanged")
	eq(#s.locations, 2, "location change recorded once")
	local R = Report.Build(s, env({}, nil, { now = 0 }))
	check(R.netPerHour == nil, "no rate without active time")
	check(R.warming, "warming flag")
end)

test("history viewing does not redirect observations; no automatic pruning", function()
	local db = Store.Normalize({})
	local c = Store.Char(db, "Me-Realm")
	for i = 1, 12 do
		c.current = Session.New({ spot = "S" .. i }, i, {}, 0)
		c.current:Stop(i + 1)
		Store.Archive(c)
	end
	eq(#c.history, 12, "unarchived runs are not dropped to fit a display limit")
	eq(c.history[1].spot, "S12", "newest first")
	c.current = Session.New({ spot = "Live" }, 100, {}, 0)
	local viewing = c.history[3]
	c.current:In(CLOTH, 1, "loot")
	eq(viewing.items[CLOTH], nil, "old report unchanged")
	-- Saved sessions reload with behavior.
	local reloaded = Store.Char({ chars = { k = { current = c.current, history = c.history } } }, "k")
	eq(reloaded.current:Label(), "Live", "session methods after load")
	local u = Store.Usage(c)
	eq(u.runs, 13, "usage counts every run")
	check(u.events > 0, "usage counts raw events")
	eq(Store.Prune(c, 10), 2, "explicit prune removes only the oldest beyond keep")
	eq(#c.history, 10, "kept")
	eq(c.history[10].spot, "S3", "oldest kept")
	eq(c.current:Label(), "Live", "current run untouched by prune")
end)

test("a newer saved schema is not modified", function()
	local saved = { schema = 99, chars = { x = 1 } }
	local db, ro = Store.Normalize(saved)
	check(ro, "read-only")
	eq(db.chars.x, 1, "untouched")
	check(db.settings == nil, "no defaults written")
end)

------------------------------------------------------------------------------
-- 6. Wallet and valuation
------------------------------------------------------------------------------

test("vendor sales, purchases, repairs and preexisting stock reconcile", function()
	local s, o = fresh({ [TRASH] = 4, [POTION] = 0 }, 10000)
	loot(o, s, TRASH, 2, "t", 1)
	s:Money(500, o:ClassifyMoney(500, 1, { lootOpen = true }))
	-- Sell all six trash at 300 each.
	settle(o, s, { [TRASH] = 0 }, 10, { merchant = true })
	s:Money(1800, o:ClassifyMoney(1800, 10, { merchant = true }))
	-- Buy one potion for 400, then drink it.
	s:Money(-400, o:ClassifyMoney(-400, 11, { merchant = true }))
	o:Receipt(s, { itemID = POTION, qty = 1, kind = "pushed", identity = "buy" }, 11, { merchant = true })
	o:Reconcile(s, { [POTION] = 1 }, 11, { merchant = true })
	eq(s.items[POTION].inBy.purchase, 1, "purchase receipt booked once")
	o:ExpectOut(POTION, 1, "consumed", 20)
	o:Reconcile(s, { [POTION] = 0 }, 20)
	-- Repair 2000.
	s:Money(-2000, o:ClassifyMoney(-2000, 21, { merchant = true, repairAt = 21 }))
	eq(s.money.inBy.loot, 500, "coins looted")
	eq(s.money.inBy["vendor-sale"], 1800, "vendor cash")
	eq(s.money.outBy.purchase, 400, "purchase")
	eq(s.money.outBy.repair, 2000, "repair")
	local R = Report.Build(s, env({ [POTION] = 1000 }))
	-- Trash: +2 found, -6 sold at vendor value 300 => -1200; potion +1 -1 => 0.
	near(R.inventory, -1200, "sold inventory value replaced by cash")
	eq(R.wallet.change, 500 + 1800 - 400 - 2000, "wallet change")
	near(R.net, 500 + 1800 - 400 - 2000 - 1200, "net: purchase and repair charged once; preexisting trash sale is not profit")
end)

test("pushed receipts at a merchant are purchases", function()
	local s, o = fresh()
	o:Receipt(s, { itemID = POTION, qty = 1, kind = "pushed", identity = "p" }, 1, { merchant = true })
	eq(s.items[POTION].inBy.purchase, 1, "purchase source")
	local R = Report.Build(s, env({ [POTION] = 1000 }))
	eq(R.byID[POTION].farmIn, 0, "purchases are not farm production")
end)

test("coin message arriving after the money event reclassifies once", function()
	local s, o = fresh()
	s:Money(1234, o:ClassifyMoney(1234, 1, {}))
	eq(s.money.inBy.unclassified, 1234, "unexplained at first")
	eq(o:Coins(s, 1234, 2), "reclassified", "matched")
	eq(s.money.inBy.loot, 1234, "coins looted")
	eq(s.money.inBy.unclassified, nil, "moved, not duplicated")
	eq(o:Coins(s, 50, 3), "pending", "coin message first")
	eq(o:ClassifyMoney(50, 3, {}), "loot", "then the money event")
end)

test("external transfers are adjusted symmetrically", function()
	local s, o = fresh({}, 0)
	s:Money(5000, o:ClassifyMoney(5000, 1, { mail = true }))
	s:Money(-1000, o:ClassifyMoney(-1000, 2, { trade = true }))
	local R = Report.Build(s, env({}))
	eq(R.wallet.change, 4000, "actual wallet change")
	eq(R.wallet.transfers, 4000, "net transfer")
	near(R.net, 0, "transfers are not farm income")
end)

test("quote changes do not invent value from opening stock", function()
	local s = fresh({ [LEATHER] = 100 })
	local R1 = Report.Build(s, env({ [LEATHER] = 100 }))
	local R2 = Report.Build(s, env({ [LEATHER] = 900 }))
	eq(R1.net, 0, "no flows, no value")
	eq(R2.net, 0, "repricing opening stock adds nothing")
end)

test("runs recorded before best-route valuation keep AH and vendor destinations and overrides", function()
	eq(Report.DefaultDisposition(INFO[TRASH]), "Vendor", "trash defaults to vendor")
	eq(Report.DefaultDisposition(INFO[LEATHER]), "AH", "materials default to AH")
	eq(Report.DefaultDisposition(INFO[BOUND]), "Vendor", "bound vendor-sellable defaults to vendor")
	local s, o = fresh()
	s.valuation = nil -- as saved by an earlier build
	loot(o, s, LEATHER, 10, "a")
	loot(o, s, TRASH, 2, "b")
	local R = Report.Build(s, env({}))
	check(R.byID[LEATHER].contribution == nil, "missing AH quote stays unpriced")
	eq(R.byID[LEATHER].valueReason, "no AH quote", "reason shown")
	eq(R.byID[LEATHER].vendorUnit, 150, "vendor alternative still visible")
	check(not R.complete, "estimate marked incomplete")
	eq(R.byID[TRASH].contribution, 600, "vendor trash valued at sell price")
	R = Report.Build(s, env({ [LEATHER] = 1000, [TRASH] = 9999 }))
	near(R.byID[LEATHER].contribution, 10 * 950, "AH after the 5% cut")
	eq(R.byID[TRASH].contribution, 600, "vendor destination ignores AH quote")
	eq(R.byID[TRASH].ahUnit, 9999, "AH quote still visible for a vendor item")
	near(R.ahPart, 9500, "AH component")
	eq(R.vendorPart, 600, "vendor component")
	R = Report.Build(s, env({ [LEATHER] = 1000 }, { [LEATHER] = "Vendor" }))
	eq(R.byID[LEATHER].contribution, 1500, "override to vendor")
	-- Stale quotes are used but flagged.
	local e = env({ [LEATHER] = 1000 })
	e.quote = function(id)
		return id == LEATHER and { unit = 1000, ageDays = 10 } or nil
	end
	R = Report.Build(s, e)
	eq(R.byID[LEATHER].valueStatus, "stale", "stale quote flagged")
	eq(#R.coverage.stale, 1, "stale coverage")
end)

test("stopped report snapshot is not repriced", function()
	local s, o = fresh()
	loot(o, s, LEATHER, 10, "a")
	local live = env({ [LEATHER] = 1000 }, { [LEATHER] = "AH" })
	s:Stop(100)
	s.snapshot = Report.Snapshot(s, live)
	local later = Report.Build(s, Report.SnapshotEnv(s.snapshot, 200))
	near(later.byID[LEATHER].contribution, 9500, "frozen basis")
	eq(later.byID[LEATHER].disposition, "AH", "frozen destination")
end)

------------------------------------------------------------------------------
-- 7. Message formats
------------------------------------------------------------------------------

test("localized and positional formats; malformed lines", function()
	local parse = Observer.LootParser({
		{ fmt = "Beute: %s.", kind = "loot" },
		{ fmt = "Beute: %sx%d.", kind = "loot", multiple = true },
		{ fmt = "%2$d x %1$s erhalten.", kind = "pushed", multiple = true },
	})
	local link = "|cffffffff|Hitem:4304::::::::60:::::|h[Thick Leather]|h|r"
	local r = parse("Beute: " .. link .. "x3.")
	eq(r and r.qty, 3, "multiple form wins")
	eq(r and r.itemID, LEATHER, "item from link")
	r = parse("Beute: " .. link .. ".")
	eq(r and r.qty, 1, "single form")
	r = parse("7 x " .. link .. " erhalten.")
	eq(r and r.qty, 7, "positional quantity")
	eq(r and r.kind, "pushed", "kind")
	local bad, why = parse("Beute: [no link].")
	check(bad == nil and why == "unparsed", "malformed line is reported, not invented")
	check(Observer.Pattern("%q bad") == nil, "unsupported format rejected")
	local money = Observer.MoneyParser({ gold = "%d Gold", silver = "%d Silver", copper = "%d Copper" })
	eq(money("You loot 1 Gold, 2 Silver, 3 Copper"), 10203, "coin denominations")
	eq(money("You loot 45 Copper"), 45, "copper only")
	eq(money("nothing"), nil, "no amount")
end)

test("receipt identities are bounded", function()
	local o = Observer.New()
	for i = 1, 400 do
		o:FirstSeen("id" .. i)
	end
	check(#o.seenOrder <= 256, "bounded")
	check(not o:FirstSeen("id400"), "recent duplicate still detected")
	check(o:FirstSeen(nil) and o:FirstSeen(nil), "no identity: each delivery counts")
end)

------------------------------------------------------------------------------
-- 8. Sell intact versus DE
------------------------------------------------------------------------------

test("intact versus DE scenario uses the same cohort and common costs", function()
	local s, o = fresh({ [SWORD] = 1 }, 0)
	lootWindow(o, { { itemID = SWORD, qty = 2, sourceGUID = "Creature-1" } }, 1)
	loot(o, s, SWORD, 2, "a", 1)
	o:LootClosed(2)
	s:Money(-1000, "repair")
	s.active = 3600
	local quotes = { [SWORD] = 6000, [M.LARGE_BRILLIANT] = 10000, [M.ILLUSION_DUST] = 2000, [M.GREATER_ETERNAL] = 8000 }
	local R = Report.Build(s, env(quotes))
	local S = R.scenarios
	eq(#S.gear, 1, "one farmed gear row")
	eq(S.gear[1].qty, 2, "opening-stock copy excluded from the cohort")
	near(S.intact, 2 * 5700 - 1000, "intact route: AH net minus common repair")
	-- Uncommon 56-60 weapon: dust 1-2 / essence 1-2 / shard 1, mutually exclusive.
	near(S.gear[1].deMin, 2 * Money.Net(2000, 500), "low: one dust each")
	near(S.gear[1].deMax, 2 * Money.Net(16000, 500), "high: two essences each")
	near(S.deMin, -1000 + 2 * 1900, "DE route low total")
	near(S.diffMin, S.deMin - S.intact, "difference")
	check(S.deExp == nil, "no expected value without quantity odds")
	near(S.intactPerHour, S.intact, "same hour denominator")
	-- Actual DE of a found sword: its intact value and outputs are not both counted.
	local tid = s:Transform("disenchant", 10)
	o:CastSucceeded("disenchant", 10, { transform = tid })
	o:Reconcile(s, { [SWORD] = 3 }, 10)
	o:ExpectOut(SWORD, 1, "de-input", 10, { transform = tid })
	lootWindow(o, { { itemID = M.LARGE_BRILLIANT, qty = 1, sourceGUID = "Item-1" } }, 11)
	loot(o, s, M.LARGE_BRILLIANT, 1, "o", 11)
	o:Reconcile(s, { [SWORD] = 2, [M.LARGE_BRILLIANT] = 1 }, 12)
	local R2 = Report.Build(s, env(quotes))
	near(R2.scenarios.intact, S.intact, "intact route unchanged by an actual DE")
	near(R2.scenarios.deMin, S.deMin, "DE route unchanged too")
	near(R2.net, 2 * 5700 - 1000 - 5700 + 9500, "actual result kept separately")
end)

test("unsupported gear and missing material prices are incomplete", function()
	local s, o = fresh()
	lootWindow(o, { { itemID = BOUND, qty = 1, sourceGUID = "Creature-1" } }, 1)
	loot(o, s, BOUND, 1, "a", 1)
	lootWindow(o, { { itemID = SWORD, qty = 1, sourceGUID = "Creature-2" } }, 3)
	loot(o, s, SWORD, 1, "b", 3)
	local R = Report.Build(s, env({ [SWORD] = 6000 }))
	local S = R.scenarios
	check(S.incomplete, "missing DE material prices")
	local bound
	for _, g in ipairs(S.gear) do
		if g.row.itemID == BOUND then
			bound = g
		end
	end
	check(bound and bound.intact == 2 * 0 + 500, "bound gear valued at vendor by default")
	eq(R.byID[BOUND].ahReason, "bound: not auctionable", "no AH value for bound items")
end)

------------------------------------------------------------------------------
-- 9. Deaths and downtime
------------------------------------------------------------------------------

test("death, ghost release and resurrection", function()
	local s = fresh({}, 0, 0)
	check(s:SetDead(true, 100, true, "pvp", "Rogue"), "death counted")
	check(not s:SetDead(true, 110, true, "pvp"), "duplicate notification ignored")
	s:SetDead(true, 130, false) -- released to ghost: still dead
	s:SetDead(false, 400) -- resurrected
	s:Fold(1000)
	eq(s.deaths.count, 1, "one death")
	eq(s.deaths.pvp, 1, "pvp cause")
	eq(s.dead, 300, "continuous dead interval through the corpse run")
	eq(s.active, 1000, "active includes death time")
	local R = Report.Build(s, env({}, nil, { now = 1000 }))
	eq(R.alive + R.dead, R.active, "alive + dead = active")
	near(R.deadShare, 0.3, "share")
end)

test("start or resume while dead, pause while dead, zero alive time", function()
	local s = fresh({}, 0, 0)
	s.isDead = true
	s:SetDead(true, 50, false)
	s:Fold(100)
	eq(s.deaths.count, 0, "no invented death")
	eq(s.dead, 100, "dead time recorded")
	s:Money(100, "loot")
	local R = Report.Build(s, env({}, nil, { now = 100 }))
	check(R.netPerAliveHour == nil, "alive-hour rate guarded at zero alive time")
	check(R.netPerHour ~= nil, "primary rate uses all active time")
	s:Pause(100)
	s:Fold(500)
	eq(s.dead, 100, "pause excludes dead time")
	s:Resume(500, {}, 100, true)
	s:Fold(560)
	eq(s.dead, 160, "resumed dead")
	s:Note("Ganked twice at the camp", 560, "gank")
	eq(s.deaths.count, 0, "notes do not change counts")
end)

test("death cause attribution", function()
	local o = Observer.New()
	o:Hit("Player-1-ABC", "Rogue", 0x548, 10)
	eq(o:DeathCause(11), "pvp", "player killer")
	o:Hit("Creature-0-1-2-3-4-5", "Wolf", 0x1000 + 0x100 + 0x40, 10)
	eq(o:DeathCause(11), "pvp", "player-controlled pet")
	o:Hit("Creature-0-1-2-3-4-5", "Ogre", 0xa48, 10)
	eq(o:DeathCause(11), "npc", "npc")
	o:Hit("Creature-0", "Ogre", 0xa48, 10)
	eq(o:DeathCause(100), "unknown", "stale hit")
	eq(o:DeathCause(100), "unknown", "no evidence")
end)

------------------------------------------------------------------------------
-- 10. Universal per-item rates
------------------------------------------------------------------------------

test("every item gets units/hour and stack-equivalents/hour", function()
	local s, o = fresh()
	loot(o, s, CLOTH, 20, "a")
	loot(o, s, CLOTH, 20, "b")
	loot(o, s, TRASH, 3, "c")
	loot(o, s, BREAD, 2, "d")
	loot(o, s, SWORD, 1, "e")
	s.active = 3600
	s.state = "stopped"
	local R = Report.Build(s, env({}))
	near(R.byID[CLOTH].gainedPerHour, 40, "cloth units/hour")
	near(R.byID[CLOTH].stacksPerHour, 2, "40/h at stack 20 = 2 stacks/h")
	near(R.byID[TRASH].stacksPerHour, 0.3, "junk stacks")
	check(R.byID[BREAD].stacksPerHour == nil, "unknown stack size not guessed")
	near(R.byID[BREAD].gainedPerHour, 2, "units still shown")
	near(R.byID[SWORD].gainedPerHour, 1, "nonstackable item/hour")
	-- Later sale keeps the gross acquisition rate.
	s.state = "recording"
	local o2 = o
	settle(o2, s, { [CLOTH] = 0, [TRASH] = 3, [BREAD] = 2, [SWORD] = 1 }, 10, { merchant = true })
	s.state = "stopped"
	R = Report.Build(s, env({}))
	near(R.byID[CLOTH].gainedPerHour, 40, "gross rate survives sale")
	near(R.byID[CLOTH].usedPerHour, 40, "used rate separate")
	eq(R.byID[CLOTH].vendorTotal, 40 * 25, "vendor total over gross receipts")
end)

------------------------------------------------------------------------------
-- 11. Late evidence, raw event log and Zone/Area history
------------------------------------------------------------------------------

-- Rebuilds item and wallet aggregates from the raw event log alone.
local function replay(s)
	local items, money = {}, { inBy = {}, outBy = {} }
	local function item(id)
		items[id] = items[id] or { inBy = {}, outBy = {}, paused = 0 }
		return items[id]
	end
	local function add(t, k, q)
		t[k] = (t[k] or 0) + q
		if t[k] == 0 then
			t[k] = nil
		end
	end
	for _, e in ipairs(s.events) do
		if e.k == "in" then
			add(item(e.id).inBy, e.src, e.q)
		elseif e.k == "out" then
			add(item(e.id).outBy, e.why, -e.q)
		elseif e.k == "reclass" then
			add(item(e.id).inBy, e.from, -e.q)
			add(item(e.id).inBy, e.src, e.q)
		elseif e.k == "unbook" then
			add(item(e.id).outBy, e.why, -e.q)
		elseif e.k == "rebase" and e.id then
			item(e.id).paused = item(e.id).paused + e.q
		elseif e.k == "money" then
			if e.m > 0 then
				add(money.inBy, e.why, e.m)
			else
				add(money.outBy, e.why, -e.m)
			end
		elseif e.k == "money-reclass" then
			add(money.inBy, e.from, -e.m)
			add(money.inBy, e.why, e.m)
		end
	end
	return items, money
end

local function sameMap(a, b)
	for k, v in pairs(a) do
		if v ~= 0 and b[k] ~= v then
			return false
		end
	end
	for k, v in pairs(b) do
		if v ~= 0 and a[k] ~= v then
			return false
		end
	end
	return true
end

local function checkReplay(s, label)
	local items, money = replay(s)
	for id, it in pairs(s.items) do
		local r = items[id] or { inBy = {}, outBy = {}, paused = 0 }
		check(sameMap(r.inBy, it.inBy), label .. ": inflows of " .. id .. " replay from events")
		check(sameMap(r.outBy, it.outBy), label .. ": outflows of " .. id .. " replay from events")
		eq(r.paused, it.paused, label .. ": rebase of " .. id)
	end
	check(sameMap(money.inBy, s.money.inBy) and sameMap(money.outBy, s.money.outBy), label .. ": wallet replays from events")
	local last = 0
	for _, e in ipairs(s.events) do
		check(e.n == last + 1, label .. ": events are densely ordered")
		last = e.n
	end
end

test("every fixture run's aggregates replay from its raw events", function()
	check(#made > 20, "fixtures collected")
	for i, s in ipairs(made) do
		checkReplay(s, "fixture " .. i)
	end
end)

test("a loot line arriving after its bag gain settled counts once", function()
	local s, o = fresh({ [LEATHER] = 0 })
	o:CastSucceeded("skinning", 0)
	lootWindow(o, { { itemID = LEATHER, qty = 4, sourceGUID = "Creature-0-1-2-3-100-1" } }, 1)
	-- The bag gain is seen and settles before any receipt line.
	settle(o, s, { [LEATHER] = 4 }, 2)
	eq(s.items[LEATHER].inBy.unknown, 4, "provisional unexplained gain")
	-- The receipt arrives well after the three-second settle window.
	loot(o, s, LEATHER, 4, "late", 3)
	o:Reconcile(s, { [LEATHER] = 4 }, 30)
	eq(Session.Sum(s.items[LEATHER].inBy), 4, "not counted twice")
	eq(s.items[LEATHER].inBy.skinning, 4, "the receipt supplies the source")
	check(s.items[LEATHER].inBy.unknown == nil, "no leftover unknown")
	o:LootClosed(4)
	-- A genuinely new receipt whose bag gain is still in flight still counts.
	o:CastSucceeded("skinning", 39)
	lootWindow(o, { { itemID = LEATHER, qty = 2, sourceGUID = "Creature-0-1-2-3-100-2" } }, 40)
	loot(o, s, LEATHER, 2, "next", 40)
	o:LootClosed(40)
	settle(o, s, { [LEATHER] = 6 }, 41)
	eq(Session.Sum(s.items[LEATHER].inBy), 6, "second acquisition counted")
	-- Three unexplained units, then a new line whose own bag gain lands after
	-- it: quantities follow the bags; the coincident labels may swap, the
	-- per-source totals do not double.
	settle(o, s, { [LEATHER] = 9 }, 50)
	o:CastSucceeded("skinning", 59)
	lootWindow(o, { { itemID = LEATHER, qty = 1, sourceGUID = "Creature-0-1-2-3-100-3" } }, 60)
	loot(o, s, LEATHER, 1, "late2", 60)
	o:LootClosed(60)
	settle(o, s, { [LEATHER] = 10 }, 61)
	eq(Session.Sum(s.items[LEATHER].inBy), 10, "total equals observed gain")
	eq(s.items[LEATHER].inBy.skinning, 7, "every skinning line counted once")
	eq(s.items[LEATHER].inBy.unknown, 3, "unexplained units stay unknown")
	eq(s:Expected(LEATHER), 10, "balance reconciles")
	checkReplay(s, "late receipt")
end)

test("a bag update lagging its receipt does not invent an outflow", function()
	local s, o = fresh({ [CLOTH] = 2 })
	loot(o, s, CLOTH, 3, "c", 0)
	settle(o, s, { [CLOTH] = 2 }, 1) -- bags still show the old count
	eq(s.items[CLOTH].outBy.unclassified, 3, "provisional unexplained decrease")
	settle(o, s, { [CLOTH] = 5 }, 10) -- the bag update finally lands
	eq(Session.Sum(s.items[CLOTH].inBy), 3, "one receipt")
	eq(Session.Sum(s.items[CLOTH].outBy), 0, "the phantom decrease is withdrawn")
	-- A real later loss is still recorded.
	settle(o, s, { [CLOTH] = 4 }, 20)
	eq(s.items[CLOTH].outBy.unclassified, 1, "real unexplained loss kept")
	local R = Report.Build(s, env({}))
	eq(R.byID[CLOTH].gained, 3, "gross gain")
	eq(R.byID[CLOTH].used, 1, "gross loss")
	checkReplay(s, "lagging bags")
end)

test("raw events reproduce gain/use/source totals", function()
	local s, o = fresh({ [POTION] = 10, [LEATHER] = 0 }, 1000)
	for i = 1, 5 do
		loot(o, s, POTION, 1, "p" .. i, i)
	end
	settle(o, s, { [POTION] = 15, [LEATHER] = 0 }, 6)
	for i = 1, 3 do
		o:ExpectOut(POTION, 1, "consumed", 10 + i)
		o:Reconcile(s, { [POTION] = 15 - i, [LEATHER] = 0 }, 10 + i)
	end
	o:CastSucceeded("skinning", 20)
	lootWindow(o, { { itemID = LEATHER, qty = 80, sourceGUID = "Creature-1" } }, 21)
	loot(o, s, LEATHER, 80, "s", 21)
	o:LootClosed(22)
	lootWindow(o, { { itemID = LEATHER, qty = 6, sourceGUID = "Creature-2" } }, 30)
	loot(o, s, LEATHER, 6, "l", 30)
	o:LootClosed(31)
	s:Money(250, o:ClassifyMoney(250, 32, {}), 32)
	o:Coins(s, 250, 33)
	s:Pause(40)
	s:Resume(100, { [POTION] = 11, [LEATHER] = 86 }, 1250, false)
	checkReplay(s, "potions and leather")
	local ins, outs = {}, {}
	for _, e in ipairs(s.events) do
		if e.k == "in" and e.id == POTION then
			ins[#ins + 1] = e
		elseif e.k == "out" and e.id == POTION then
			outs[#outs + 1] = e
		end
	end
	eq(#ins, 5, "five potion receipts")
	eq(#outs, 3, "three potion uses")
	eq(outs[1].why, "consumed", "use reason")
	eq(outs[1].q, -1, "signed quantity")
	eq(ins[1].ev, "receipt", "receipt evidence")
	eq(ins[1].ref, "loot:p1", "receipt identity kept")
	eq(s.money.inBy.loot, 250, "coins")
	local skins
	for _, e in ipairs(s.events) do
		if e.k == "in" and e.src == "skinning" then
			skins = e
		end
	end
	eq(skins and skins.q, 80, "skinning receipt event")
	eq(skins and skins.conf, "linked", "attribution confidence")
	check(skins.t ~= nil and skins.at == 21, "wall time and active offset")
end)

test("observations carry the named zone and area of the moment", function()
	local s, o = fresh()
	loot(o, s, CLOTH, 1, "a", 1)
	s:Locate("Feralas", "Lower Wilds", 5)
	loot(o, s, CLOTH, 1, "b", 6)
	s:Rename("Ogre camp", 7)
	local first, second
	for _, e in ipairs(s.events) do
		if e.k == "in" then
			if not first then
				first = e
			else
				second = e
			end
		end
	end
	eq(first.a, "Camp Mojache", "first receipt area")
	eq(second.a, "Lower Wilds", "second receipt area")
	eq(second.z, "Feralas", "zone recorded")
	eq(s.area, "Camp Mojache", "originating area is stable")
	eq(s.spot, "Ogre camp", "spot label set")
	eq(s:AreaName(), "Camp Mojache", "spot label does not replace the area")
	local u = Session.New({ zone = "Hyjal", area = "" }, 0, {}, 0)
	eq(u.area, nil, "empty subzone is an unknown area")
	eq(u:AreaName(), Session.UNKNOWN_AREA, "honest fallback")
	eq(u:Label(), "Session " .. os.date("%Y-%m-%d %H:%M", 0), "unnamed session label is its start time, not a location")
end)

test("history lists every Start-to-Stop session separately, newest first", function()
	local runs = {
		{ "Hyjal", "Summit of Eternity", 3600, 10000 },
		{ "Hyjal", "Summit of Eternity", 1800, 8000 }, -- same place, separate session
		{ "Winterspring", nil, 3600, 500 },
		{ nil, nil, 600, 0 },
	}
	local entries = {}
	for i, r in ipairs(runs) do
		local s = Session.New({ zone = r[1], area = r[2], spot = i == 2 and "Ridge" or nil }, i * 10000, {}, 0)
		s:Money(r[4], "loot", i * 10000)
		s:Fold(i * 10000 + r[3])
		s:Stop(i * 10000 + r[3])
		s.summary = Report.Summary(Report.Build(s, env({})))
		entries[#entries + 1] = { session = s, index = i }
	end
	local list = Report.Sessions(entries, function(s)
		return s.summary
	end)
	eq(#list, 4, "one entry per session; same-place sessions are not merged")
	eq(list[1].session.startedAt, 40000, "newest first")
	eq(list[4].session.startedAt, 10000, "oldest last")
	eq(list[3].session.spot, "Ridge", "optional name kept")
	eq(list[3].summary.net, 8000, "each session keeps its own total")
	check(list[3].session.id ~= list[4].session.id, "distinct identities")
	eq(list[1].index, 4, "history position kept for opening the report")
end)

test("saved schema 1 runs upgrade; unreadable runs are kept", function()
	local v1 = { schema = 1, id = "x", state = "stopped", zone = "Hyjal", subZone = "Summit of Eternity", startedAt = 1, active = 10, dead = 0,
		deaths = { count = 0, pvp = 0, npc = 0, unknown = 0, log = {} }, items = {}, money = { opening = 0, paused = 0, inBy = {}, outBy = {} },
		transforms = {}, locations = { { at = 1, zone = "Hyjal", subZone = "Summit of Eternity" } }, notes = {}, issues = {}, nextTransform = 1 }
	local future = { schema = 99, id = "future" }
	local db = Store.Normalize({ schema = 1, chars = { k = { history = { v1, future } } } })
	eq(db.schema, Store.SCHEMA, "store schema upgraded")
	local c = Store.Char(db, "k")
	eq(#c.history, 1, "upgraded run loaded")
	eq(c.history[1].area, "Summit of Eternity", "subzone becomes area")
	eq(c.history[1].locations[1].area, "Summit of Eternity", "location area")
	eq(c.unreadable and c.unreadable[1].id, "future", "unknown run preserved, not dropped")
end)

test("a backwards clock step does not double count time", function()
	local s = fresh({}, 0, 100)
	s:Fold(160)
	s:Fold(150) -- clock stepped back
	s:Fold(170)
	eq(s.active, 70, "only forward time accumulates")
end)

test("stop records observed closing balances beside expected ones", function()
	local s, o = fresh({ [CLOTH] = 2 }, 100)
	loot(o, s, CLOTH, 1, "a", 1)
	s:Stop(10, { [CLOTH] = 3 }, 100)
	eq(s.closing.counts[CLOTH], 3, "closing count")
	eq(s:Expected(CLOTH), 3, "expected count")
	eq(s.closing.money, 100, "closing money")
	eq(s.events[#s.events].state, "stopped", "stop event")
end)

------------------------------------------------------------------------------
-- 12. Review regressions
------------------------------------------------------------------------------

test("a bank deposit keeps its context after the bank closes before settling", function()
	local s, o = fresh({ [LEATHER] = 20 })
	o:Reconcile(s, { [LEATHER] = 20 }, 0, { bank = true })
	o:Reconcile(s, {}, 1, { bank = true }) -- deposited
	o:Reconcile(s, {}, 2, {}) -- bank closed
	o:Reconcile(s, {}, 5, {})
	eq(s.items[LEATHER].outBy.bank, 20, "deposit labeled bank")
	check(s.items[LEATHER].outBy.unclassified == nil, "not an unexplained loss")
	local R = Report.Build(s, env({ [LEATHER] = 100 }, nil, { now = 10 }))
	eq(R.net, 0, "a transfer is not a farming loss")
	-- Mail sent just before closing the mailbox: same.
	local s2, o2 = fresh({ [CLOTH] = 5 })
	o2:Reconcile(s2, { [CLOTH] = 5 }, 0, { mail = true })
	o2:Reconcile(s2, { [CLOTH] = 0 }, 1, { mail = true })
	settle(o2, s2, { [CLOTH] = 0 }, 2, {})
	eq(s2.items[CLOTH].outBy.mail, 5, "mail labeled")
end)

test("a failed use cannot consume a receipt whose bag update is pending", function()
	local s, o = fresh({ [POTION] = 10 })
	o:Reconcile(s, { [POTION] = 10 }, 0)
	loot(o, s, POTION, 1, "new-potion", 1)
	o:ExpectOut(POTION, 1, "consumed", 2) -- the use fails
	o:Reconcile(s, { [POTION] = 10 }, 2) -- bag still shows 10
	settle(o, s, { [POTION] = 11 }, 3) -- the loot lands
	o:Reconcile(s, { [POTION] = 11 }, 20)
	eq(s.items[POTION].outBy.consumed, nil, "failed use counts zero")
	eq(Session.Sum(s.items[POTION].inBy), 1, "one receipt, one gain")
	eq(Session.Sum(s.items[POTION].outBy), 0, "no outflow at all")
	-- A real use while a loot update is pending is still counted.
	loot(o, s, POTION, 1, "p2", 30)
	o:ExpectOut(POTION, 1, "consumed", 31)
	o:Reconcile(s, { [POTION] = 10 }, 31) -- the use landed first
	settle(o, s, { [POTION] = 11 }, 32) -- then the loot
	eq(s.items[POTION].outBy.consumed, 1, "real use counted")
	eq(Session.Sum(s.items[POTION].inBy), 2, "two gains")
	-- A decrease with a pending claim that never confirms becomes unexplained.
	o:ExpectOut(POTION, 1, "consumed", 40)
	o:Reconcile(s, { [POTION] = 11 }, 40)
	o:Reconcile(s, { [POTION] = 11 }, 41)
	eq(s.items[POTION].outBy.consumed, 1, "unchanged count does not confirm")
end)

test("disenchant input ownership follows the order of events", function()
	local s = fresh()
	s:In(SWORD, 1, "loot", { at = 1 })
	s:Out(SWORD, 1, "vendor-sale", { at = 2 })
	s:In(SWORD, 1, "purchase", { at = 3 })
	local tr = s:Transform("disenchant", 4, { itemID = SWORD })
	s:Out(SWORD, 1, "de-input", { at = 4, transform = tr })
	eq(s.transforms[tr].input.found, false, "the farmed copy was sold before the purchase")
	check(not s.transforms[tr].input.ambiguous, "no farmed copy could be held")
	-- Farmed and bought copies held together: found but ambiguous.
	local s2 = fresh()
	s2:In(SWORD, 1, "loot", { at = 1 })
	s2:In(SWORD, 1, "purchase", { at = 2 })
	local t1 = s2:Transform("disenchant", 3, { itemID = SWORD })
	s2:Out(SWORD, 1, "de-input", { at = 3, transform = t1 })
	eq(s2.transforms[t1].input.found, true, "a farmed copy may be the input")
	eq(s2.transforms[t1].input.ambiguous, true, "flagged ambiguous")
	local t2 = s2:Transform("disenchant", 4, { itemID = SWORD })
	s2:Out(SWORD, 1, "de-input", { at = 4, transform = t2 })
	eq(s2.transforms[t2].input.found, false, "the one farmed copy is not used twice")
	-- Only farmed copies held: certain.
	local s3 = fresh()
	s3:In(SWORD, 2, "loot", { at = 1 })
	local t3 = s3:Transform("disenchant", 2, { itemID = SWORD })
	s3:Out(SWORD, 1, "de-input", { at = 2, transform = t3 })
	eq(s3.transforms[t3].input.found, true, "found")
	check(not s3.transforms[t3].input.ambiguous, "unambiguous")
end)

test("receipts keep the price they were picked up at", function()
	local quote = 100
	local s, o = fresh({ [LEATHER] = 3 })
	o.valuer = function(id)
		return { ah = id == LEATHER and quote or nil, ahAge = 0, vend = INFO[id] and INFO[id].sellPrice }
	end
	loot(o, s, LEATHER, 1, "a", 1)
	quote = 300
	loot(o, s, LEATHER, 1, "b", 2)
	quote = 9999
	local R = Report.Build(s, env({ [LEATHER] = 9999 }))
	local row = R.byID[LEATHER]
	eq(row.ahTotal, 400, "100 + 300, not twice the current quote")
	eq(row.ahUnit, 200, "pickup-weighted unit")
	eq(row.ahProvider, "Auctionator", "provider")
	near(row.contribution, 2 * Money.Net(200, 500), "net uses the pickup basis")
	-- Using found units removes them at the same basis: no gain from repricing.
	o:Reconcile(s, { [LEATHER] = 5 }, 3)
	o:ExpectOut(LEATHER, 2, "consumed", 4)
	o:Reconcile(s, { [LEATHER] = 3 }, 4)
	R = Report.Build(s, env({ [LEATHER] = 9999 }))
	eq(R.byID[LEATHER].contribution, 0, "found and used nets to zero")
	-- Opening stock used without any pickup falls back to the current quote.
	local s2, o2 = fresh({ [CLOTH] = 4 })
	o2:Reconcile(s2, { [CLOTH] = 4 }, 0)
	o2:ExpectOut(CLOTH, 1, "consumed", 1)
	o2:Reconcile(s2, { [CLOTH] = 3 }, 1)
	R = Report.Build(s2, env({ [CLOTH] = 1000 }))
	near(R.byID[CLOTH].contribution, -Money.Net(1000, 500), "opening stock at the current quote")
	-- The pickup values are raw facts on the receipt events.
	local priced = 0
	for _, e in ipairs(s.events) do
		if e.k == "in" and e.ah then
			priced = priced + e.q * e.ah
		end
	end
	eq(priced, 400, "events carry pickup prices")
end)

test("the intact/DE comparison uses DE estimates captured at pickup", function()
	local s, o = fresh()
	o.valuer = function(id)
		if id == SWORD then
			return { ah = 6000, ahAge = 0, vend = 2000, deMin = 1000, deMax = 5000 }
		end
	end
	lootWindow(o, { { itemID = SWORD, qty = 1, sourceGUID = "Creature-1" } }, 1)
	loot(o, s, SWORD, 1, "a", 1)
	local quotes = { [SWORD] = 1, [M.LARGE_BRILLIANT] = 10000, [M.ILLUSION_DUST] = 2000, [M.GREATER_ETERNAL] = 8000 }
	local R = Report.Build(s, env(quotes))
	local g = R.scenarios.gear[1]
	eq(g.deMin, 1000, "pickup DE low")
	eq(g.deMax, 5000, "pickup DE high")
	eq(g.intact, Money.Net(6000, 500), "intact at the pickup quote, not the later 1c")
end)

------------------------------------------------------------------------------
-- 13. Second review: historical bases, use evidence, witnesses, DE ownership
------------------------------------------------------------------------------

test("missing pickup quote never backfills from report time",function()
 local s,o=fresh()
 o.valuer=function()return {ahAge=0,vend=150}end
 loot(o,s,LEATHER,1,"missing-at-pickup",1)
 local R=Report.Build(s,env({[LEATHER]=1000},nil,{now=2}))
 check(R.byID[LEATHER].ahTotal==nil and not R.complete,"missing-at-pickup must remain incomplete, not use a new quote")
end)

test("mixed priced and unpriced pickups retain coverage",function()
 local s,o=fresh();local price=100
 o.valuer=function()return {ah=price,ahAge=0,vend=150}end
 loot(o,s,LEATHER,1,"priced",1)
 price=nil;loot(o,s,LEATHER,1,"unpriced",2)
 local R=Report.Build(s,env({[LEATHER]=900},nil,{now=3}))
 check(not R.complete,"one missing historical quote cannot become fully priced")
 check(R.byID[LEATHER].ahTotal~=1000,"missing unit cannot be silently valued at current 900")
end)

test("changing fee cannot rewrite pickup proceeds",function()
 local s,o=fresh()
 o.valuer=function()return {ah=100,ahAge=0,vend=150,feeBps=500,feeSource="user"}end
 loot(o,s,LEATHER,1,"a",1)
 local original=Report.Build(s,env({[LEATHER]=100},nil,{now=2,feeBps=500})).net
 local changed=Report.Build(s,env({[LEATHER]=100},nil,{now=3,feeBps=2000})).net
 eq(changed,original,"pickup fee basis must remain frozen")
end)

test("later pickup cannot reprice an already consumed one",function()
 local s,o=fresh();local price=100
 o.valuer=function()return {ah=price,ahAge=0,vend=100}end
 loot(o,s,POTION,1,"a",1)
 o:Reconcile(s,{[POTION]=1},1,{})
 o:ExpectOut(POTION,1,"consumed",2)
 o:Reconcile(s,{},2,{})
 price=300;loot(o,s,POTION,1,"b",3)
 local R=Report.Build(s,env({[POTION]=9999},nil,{now=4}))
 eq(R.byID[POTION].contribution,Money.Net(300,500),"only later 300c pickup remains after the earlier 100c pickup was consumed")
end)

test("failed use cannot be confirmed only by waiting",function()
 local s,o=fresh({[POTION]=10})
 o:Reconcile(s,{[POTION]=10},0,{})
 loot(o,s,POTION,1,"pending",1)
 o:ExpectOut(POTION,1,"consumed",2)
 o:Reconcile(s,{[POTION]=10},2,{})
 o:Reconcile(s,{[POTION]=10},6,{}) -- no use and no real observed decrease
 settle(o,s,{[POTION]=11},10,{})
 eq(s.items[POTION].outBy.consumed or 0,0,"failed use with a delayed receipt cannot become consumed")
 eq(Session.Sum(s.items[POTION].inBy),1,"one receipt stays one acquired")
end)

test("increasing bag count cannot prove a failed use consumed",function()
 local s,o=fresh({[POTION]=10})
 o:Reconcile(s,{[POTION]=10},0,{})
 loot(o,s,POTION,5,"five-pending",1)
 o:ExpectOut(POTION,1,"consumed",2)
 o:Reconcile(s,{[POTION]=11},2,{}) -- first partial loot update, count rose
 settle(o,s,{[POTION]=15},3,{})
 eq(s.items[POTION].outBy.consumed or 0,0,"upward count change is not use evidence")
end)

test("later merchant window cannot steal pending bank deposit",function()
 local s,o=fresh({[LEATHER]=20})
 o:Reconcile(s,{},1,{bank=true})
 o:Reconcile(s,{},2,{})
 o:Reconcile(s,{},5,{merchant=true})
 eq(s.items[LEATHER].outBy.bank or 0,20,"bank witness must not be overridden by an unrelated later merchant context")
end)

test("uncertain DE ownership makes scenario uncertain",function()
 local s,o=fresh({[SWORD]=1})
 s:In(SWORD,1,"loot",{at=1,val={ah=6000,ahAge=0,deMin=1000,deMax=5000}})
 local tr=s:Transform("disenchant",2,{itemID=SWORD})
 s:Out(SWORD,1,"de-input",{at=2,transform=tr})
 s:In(SHARD,1,"disenchant",{at=3,transform=tr,val={ah=10000,ahAge=0}})
 check(s.transforms[tr].input.ambiguous,"precondition: input could have been opening stock")
 local R=Report.Build(s,env({[SWORD]=6000,[SHARD]=10000,[M.ILLUSION_DUST]=2000,[M.GREATER_ETERNAL]=8000},nil,{now=10}))
 check(R.scenarios.incomplete,"uncertain input cannot support a complete farm-loot disposal comparison")
end)

test("a stopped run is not revalued by later settings or quotes", function()
	local s, o = fresh()
	o.valuer = function()
		return { ah = 1000, ahAge = 0, vend = 150, feeBps = 500, feeSource = "user" }
	end
	loot(o, s, LEATHER, 2, "a", 1)
	s:Stop(10)
	local live = env({ [LEATHER] = 1000 }, nil, { now = 10 })
	s.snapshot = Report.Snapshot(s, live)
	local before = Report.Build(s, Report.SnapshotEnv(s.snapshot, 20)).net
	near(before, 2 * Money.Net(1000, 500), "valued at pickup")
	s.snapshot.feeBps = 3000 -- even a tampered frozen setting cannot reach pickup lots
	eq(Report.Build(s, Report.SnapshotEnv(s.snapshot, 30)).net, before, "unchanged")
end)

test("a merchant opened after a mail send leaves the mail label", function()
	local s, o = fresh({ [CLOTH] = 5 })
	o:Reconcile(s, { [CLOTH] = 5 }, 0, { mail = true })
	o:Reconcile(s, { [CLOTH] = 0 }, 1, { mail = true })
	o:Reconcile(s, { [CLOTH] = 0 }, 2, { merchant = true })
	o:Reconcile(s, { [CLOTH] = 0 }, 5, { merchant = true })
	eq(s.items[CLOTH].outBy.mail, 5, "first witness kept")
	-- A residual that grows under a second window is ambiguous, not relabeled.
	local s2, o2 = fresh({ [CLOTH] = 10 })
	o2:Reconcile(s2, { [CLOTH] = 10 }, 0, { bank = true })
	o2:Reconcile(s2, { [CLOTH] = 6 }, 1, { bank = true })
	o2:Reconcile(s2, { [CLOTH] = 3 }, 2, { merchant = true })
	o2:Reconcile(s2, { [CLOTH] = 3 }, 6, {})
	eq(s2.items[CLOTH].outBy.unclassified, 7, "mixed evidence stays unexplained")
	local last = s2.events[#s2.events]
	eq(last.conf, "ambiguous", "and says why")
end)

------------------------------------------------------------------------------
-- 14. Best-route valuation and Start-to-Stop sessions
------------------------------------------------------------------------------

-- The live valuer (Main.AcquisitionValue) with test lookups: quotes and the
-- character's Disenchant knowledge are read at each pickup.
local function bestValuer(quotes, opts)
	return function(id)
		local e = env(quotes)
		return Report.PickupValue(id, INFO[id], e.quote(id), e, opts.deOn)
	end
end

test("best route: vendor, AH after the cut, DE expected value or range low end", function()
	local B = ns.Valuation.Best
	local function q(unit)
		return { unit = unit, ageDays = 0 }
	end
	local b = B({ info = INFO[LEATHER], ah = q(100), feeBps = 500, maxAgeDays = 3 })
	eq(b.route, "Vendor", "vendor 150 beats AH 95 after the cut")
	eq(b.unit, 150, "vendor unit")
	b = B({ info = INFO[LEATHER], ah = q(1000), feeBps = 500, maxAgeDays = 3 })
	eq(b.route, "AH", "AH wins after the cut")
	eq(b.unit, 950, "AH net of the cut")
	b = B({ info = INFO[LEATHER], feeBps = 500, maxAgeDays = 3 })
	eq(b.route, "Vendor", "missing AH quote: the known vendor value")
	eq(b.gap, "AH", "and says the AH could not be evaluated")
	b = B({ info = INFO[LEATHER], ah = q(1000), maxAgeDays = 3 })
	eq(b.route .. "/" .. b.gap, "Vendor/AH", "unknown AH cut: the AH route is unavailable, not unreduced")
	local sword = { info = INFO[SWORD], ah = q(6000), feeBps = 500, maxAgeDays = 3, deModel = true }
	sword.de = { netExp = 8000, netMin = 1000, netMax = 12000, status = "fee-assumed" }
	b = B(sword)
	eq(b.route, "AH", "without Disenchant known, DE never participates")
	sword.deOn = true
	b = B(sword)
	eq(b.route .. "/" .. b.unit .. "/" .. b.deBasis, "DE/8000/expected", "expected DE value wins for an enchanter")
	eq(b.st, "ok", "assumed fee alone is not a stale quote")
	sword.de = { netMin = 7000, netMax = 12000 }
	b = B(sword)
	eq(b.route .. "/" .. b.unit .. "/" .. b.deBasis, "DE/7000/range", "range-only DE uses its low end, never the best roll")
	eq(b.why, "DE range low end", "and says so")
	sword.de = { netMin = 1000, netMax = 3000 }
	eq(B(sword).route, "AH", "a higher intact AH return still wins for an enchanter")
	sword.de = nil
	b = B(sword)
	eq(b.route .. "/" .. b.gap, "AH/DE", "missing DE material prices: DE unavailable, not zero")
	b = B({ info = INFO[HERB], ah = q(500), feeBps = 500, maxAgeDays = 3, deOn = true })
	check(b.route == "AH" and b.gap == nil, "materials have no DE route and no DE gap")
	local bound = { info = INFO[BOUND], ah = q(99999), feeBps = 500, maxAgeDays = 3, deModel = true, de = { netMin = 800, netMax = 900 } }
	eq(B(bound).route, "Vendor", "bound gear cannot be sold intact on the AH")
	bound.deOn = true
	eq(B(bound).route, "DE", "bound gear can still be disenchanted")
	b = B({ info = INFO[SHARD], feeBps = 500, maxAgeDays = 3 })
	check(b.route == nil and b.unit == nil and b.why:find("no AH quote"), "no vendor value and no quote: unpriced, not zero")
	b = B({ ah = q(1000), feeBps = 500, maxAgeDays = 3 })
	eq(b.route, "AH", "a quote prices an item whose data is still loading")
	b = B({ feeBps = 500, maxAgeDays = 3 })
	check(b.route == nil and b.why:find("item data pending"), "nothing known: pending")
end)

test("pickups freeze their route and value; learning Disenchant applies to later pickups", function()
	local quotes = { [LEATHER] = 1000, [SWORD] = 3000, [M.ILLUSION_DUST] = 4000, [M.GREATER_ETERNAL] = 8000, [M.LARGE_BRILLIANT] = 10000 }
	local opts = { deOn = false }
	local s, o = fresh()
	o.valuer = bestValuer(quotes, opts)
	loot(o, s, LEATHER, 2, "l", 1)
	loot(o, s, SWORD, 1, "s1", 2)
	opts.deOn = true
	loot(o, s, SWORD, 1, "s2", 3)
	local lots = s.items[SWORD].lots
	check(lots[1].val.route == "AH" and lots[1].val.deOn == false, "pickup without Disenchant valued intact")
	check(lots[2].val.route == "DE" and lots[2].val.deOn == true and lots[2].val.deBasis == "range", "pickup with Disenchant valued by DE range")
	eq(lots[2].val.unit, Money.Net(4000, 500), "DE low end: one Illusion Dust after the cut")
	local function value()
		return Report.Build(s, env(quotes, { [LEATHER] = "Vendor", [SWORD] = "Vendor" }))
	end
	local R = value()
	eq(R.byID[LEATHER].contribution, 2 * 950, "legacy Vendor override cannot force a lower route")
	eq(R.byID[SWORD].contribution, Money.Net(3000, 500) + Money.Net(4000, 500), "each copy keeps its own route")
	eq(R.byID[SWORD].basis, "Mixed", "mixed routes are labeled")
	near(R.dePart, Money.Net(4000, 500), "DE component")
	local before = R.net
	quotes[LEATHER], quotes[SWORD], quotes[M.ILLUSION_DUST] = 1, 1, 1
	opts.deOn = false
	eq(value().net, before, "later scans and unlearning Disenchant do not reprice earlier pickups")
	eq(Report.Build(s, env(quotes, nil, { feeBps = 3000 })).net, before, "nor does a later fee")
	-- The chosen route travels with the raw receipt events.
	local routed = 0
	for _, e in ipairs(s.events) do
		if e.k == "in" and e.id == SWORD then
			routed = routed + 1
			check(e.best and e.route and e.unit and e.deOn ~= nil, "receipt event carries the chosen route")
		end
	end
	eq(routed, 2, "both sword receipts")
end)

test("DE-valued gear disenchanted or sold to a vendor is counted once", function()
	local quotes = { [SWORD] = 3000, [M.ILLUSION_DUST] = 4000, [M.GREATER_ETERNAL] = 8000, [M.LARGE_BRILLIANT] = 10000 }
	local opts = { deOn = true }
	local s, o = fresh({}, 0)
	o.valuer = bestValuer(quotes, opts)
	lootWindow(o, { { itemID = SWORD, qty = 2, sourceGUID = "Creature-7" } }, 1)
	loot(o, s, SWORD, 2, "g", 1)
	o:LootClosed(2)
	o:Reconcile(s, { [SWORD] = 2 }, 2)
	opts.deOn = false -- actual DE materials count whatever the character knows
	disenchant(o, s, SWORD, 10, { [SHARD] = 1 }, "d")
	o:Reconcile(s, { [SWORD] = 1, [SHARD] = 1 }, 12)
	settle(o, s, { [SHARD] = 1 }, 20, { merchant = true })
	s:Money(2000, o:ClassifyMoney(2000, 20, { merchant = true }), 20)
	eq(s.items[SHARD].inBy.disenchant, 1, "actual DE material counted without Disenchant valuation")
	eq(s.items[SWORD].outBy["vendor-sale"], 1, "one sword sold")
	local R = Report.Build(s, env(quotes))
	near(R.net, 2000 + Money.Net(10000, 500), "net: vendor cash plus the actual shard; the swords' modeled value is gone")
	eq(R.byID[SWORD].contribution, 0, "sword value replaced, not added")
	local g = R.scenarios.gear[1]
	eq(g.intact, 2 * Money.Net(3000, 500), "the comparison still values the swords intact")
	near(R.scenarios.intact, R.net - (Money.Net(10000, 500) - Money.Net(4000, 500)) - (2000 - Money.Net(4000, 500)) + (2 * Money.Net(3000, 500) - 2 * Money.Net(4000, 500)),
		"sell-intact what-if: both swords at their intact value")
	checkReplay(s, "DE-valued gear")
end)

test("expected DE value of rare gear; old lots keep their recorded basis", function()
	local quotes = { [RING] = 500, [M.LARGE_RADIANT] = 3000 }
	local s, o = fresh()
	o.valuer = bestValuer(quotes, { deOn = true })
	loot(o, s, RING, 1, "r", 1)
	local v = s.items[RING].lots[1].val
	eq(v.route .. "/" .. v.deBasis, "DE/expected", "single-outcome DE has an expected value")
	eq(v.unit, Money.Net(3000, 500), "one Large Radiant Shard after the cut")
	-- A lot saved before best-route valuation stays on its AH basis.
	s:In(RING, 1, "loot", { at = 2, val = { ah = 500, ahAge = 0, vend = 800, feeBps = 500 } })
	local R = Report.Build(s, env(quotes))
	near(R.byID[RING].contribution, Money.Net(3000, 500) + Money.Net(500, 500), "old lot not re-optimized")
end)

-- The AH cut is retired: new pickups capture an explicit zero and use full
-- quotes. Lots recorded with a cut keep it.
local FULL = { feeBps = 0, feeSource = "none" } -- Main.Env's pricing policy

test("retired AH cut: full AH and DE quotes, still checked for data problems", function()
	local B = ns.Valuation.Best
	local function q(unit, age)
		return { unit = unit, ageDays = age or 0 }
	end
	local b = B({ info = INFO[LEATHER], vend = 9800, ah = q(10000), feeBps = 0, maxAgeDays = 3 })
	eq(b.route .. "/" .. b.unit .. "/" .. b.st, "AH/10000/ok", "1g quote beats 98s vendor at full value")
	b = B({ info = INFO[LEATHER], vend = 9800, ah = q(10000), feeBps = 500, maxAgeDays = 3 })
	eq(b.route .. "/" .. b.unit, "Vendor/9800", "an old 5% lot would have chosen Vendor")
	b = B({ info = INFO[LEATHER], vend = 9800, ah = q(10000, 5), feeBps = 0, maxAgeDays = 3 })
	eq(b.route .. "/" .. b.st, "AH/stale", "a stale quote is still marked stale")
	b = B({ info = INFO[LEATHER], feeBps = 0, maxAgeDays = 3 })
	eq(b.route .. "/" .. b.gap, "Vendor/AH", "a missing quote is still a gap")
	-- Disenchant model: known zero is not an assumed or unknown cut.
	local rule = Rules.ForItem({ itemID = RING, quality = INFO[RING].quality, itemLevel = INFO[RING].itemLevel, classID = INFO[RING].classID,
		subclassID = INFO[RING].subclassID, equipLoc = INFO[RING].equipLoc, bindType = INFO[RING].bindType })
	local d = ns.Valuation.Disenchant(rule, { [M.LARGE_RADIANT] = q(3000) }, { feeBps = 0, feeSource = "none", maxAgeDays = 3 })
	check(d.status == "ok" and d.netExp == 3000 and d.netMin == 3000 and d.netExp == d.grossExp, "DE materials at full quote, status ok")
	local quotes = { [LEATHER] = 1000, [RING] = 500, [SWORD] = 3000, [M.LARGE_RADIANT] = 3000, [M.ILLUSION_DUST] = 4000, [M.GREATER_ETERNAL] = 8000, [M.LARGE_BRILLIANT] = 10000 }
	local e = env(quotes, nil, FULL)
	local v = Report.PickupValue(RING, INFO[RING], e.quote(RING), e, true)
	check(v.route == "DE" and v.deBasis == "expected" and v.unit == 3000 and v.deExp == 3000 and v.st == "ok" and v.deSt == "ok",
		"expected DE value: one Large Radiant Shard at 3000")
	check(v.feeBps == 0 and v.feeSource == "none", "the zero is captured with the pickup")
	v = Report.PickupValue(SWORD, INFO[SWORD], e.quote(SWORD), e, true)
	check(v.route == "DE" and v.deBasis == "range" and v.unit == 4000 and v.deMin == 4000 and v.deSt == "ok" and v.why == "DE range low end",
		"unknown odds: the low end, one Illusion Dust at 4000")
	v = Report.PickupValue(LEATHER, INFO[LEATHER], e.quote(LEATHER), e, false)
	check(v.route == "AH" and v.unit == 1000 and v.st == "ok" and v.why == nil, "intact AH at the full quote")
end)

test("retired AH cut: mixed old and new lots keep their own values", function()
	local quotes = { [LEATHER] = 1000 }
	local s, o = fresh()
	local policy = {}
	o.valuer = function(id)
		local e = env(quotes, nil, policy)
		return Report.PickupValue(id, INFO[id], e.quote(id), e, false)
	end
	loot(o, s, LEATHER, 1, "old", 1) -- recorded with the old 5% cut
	-- An old pickup whose item data had not loaded: its route is decided later.
	local old = env(quotes, nil, {})
	s:In(LEATHER, 1, "loot", { at = 2, val = Report.PickupValue(LEATHER, nil, old.quote(LEATHER), old, false) })
	policy = FULL
	loot(o, s, LEATHER, 1, "new", 3)
	local fresh_ = env(quotes, nil, FULL)
	s:In(LEATHER, 1, "loot", { at = 4, val = Report.PickupValue(LEATHER, nil, fresh_.quote(LEATHER), fresh_, false) })
	local lots = s.items[LEATHER].lots
	check(lots[1].val.feeBps == 500 and lots[1].val.unit == 950 and lots[2].val.feeBps == 500 and lots[2].val.route == nil
		and lots[3].val.feeBps == 0 and lots[3].val.unit == 1000 and lots[4].val.feeBps == 0 and lots[4].val.route == nil, "each lot keeps its basis")
	local function acquired(e)
		local R = Report.Build(s, e)
		return R.byID[LEATHER].contribution, Report.Acquired(R)[1].value
	end
	local c, a = acquired(env(quotes, nil, FULL))
	check(c == 950 + 950 + 1000 + 1000 and a == c, "pending lots decided by their own pickup cut: 1g90s + 2g")
	quotes[LEATHER] = 1
	local c2, a2 = acquired(env(quotes, nil, { feeBps = 2000 }))
	check(c2 == c and a2 == a, "later quotes and env fees reprice nothing")
	-- Uses take the oldest copies first, at their own values.
	s:Out(LEATHER, 1, "consumed", { at = 5 })
	local R = Report.Build(s, env(quotes, nil, FULL))
	check(R.byID[LEATHER].contribution == 950 + 1000 + 1000 and Report.Acquired(R)[1].value == c, "the old 95c copy is used first; acquired keeps all four")
	-- Stop freezes the lookups; the snapshot records the policy it was taken under.
	s:Stop(10)
	s.snapshot = Report.Snapshot(s, env(quotes, nil, FULL))
	local frozen = Report.SnapshotEnv(s.snapshot, 20)
	check(frozen.feeBps == 0 and frozen.feeSource == "none", "snapshot keeps the zero")
	eq(Report.Build(s, frozen).net, R.net, "stopped report unchanged")
	local legacy = Report.SnapshotEnv({ items = {}, quotes = {}, linkQuotes = {}, feeBps = 500, feeSource = "assumed", maxAgeDays = 3 }, 20)
	check(legacy.feeBps == 500 and legacy.feeSource == "assumed", "an older snapshot keeps its recorded cut")
	checkReplay(s, "mixed fee lots")
end)

test("retired AH cut: a saved legacy run without a fee setting keeps the old 5% default on reload", function()
	local s = fresh()
	s.valuation = nil -- recorded before best-route valuation
	s:In(LEATHER, 1, "loot", { at = 1, val = { ah = 1000, ahAge = 0, vend = 150 } })
	-- The old build filled a missing saved fee with its 5% default.
	eq(Report.Build(s, env({ [LEATHER] = 1000 }, nil, { feeBps = 500 })).byID[LEATHER].contribution, 950, "the old build: 5% off")
	local saved = { schema = 2, settings = { maxAgeDays = 3 }, chars = { k = { current = s, history = {} } } }
	for load = 1, 2 do
		local db = Store.Normalize(saved)
		local cur = Store.Char(db, "k").current
		local e = env({ [LEATHER] = 1000 }, nil, { feeBps = 0, feeSource = "none", legacyFeeBps = db.settings.legacyFeeBps })
		eq(Report.Build(cur, e).byID[LEATHER].contribution, 950, "reload " .. load .. ": the recorded 950 is kept")
		eq(Report.PickupValue(LEATHER, INFO[LEATHER], e.quote(LEATHER), e, false).unit, 1000, "reload " .. load .. ": a new pickup is unreduced")
		saved = db
	end
end)

test("retired AH cut: lots that never captured a fee keep the old setting", function()
	local s = fresh()
	s.valuation = nil -- recorded before best-route valuation
	s:In(LEATHER, 1, "loot", { at = 1, val = { ah = 1000, ahAge = 0, vend = 150 } })
	local old = env({ [LEATHER] = 1000 }, nil, { feeBps = 1000 })
	local now = env({ [LEATHER] = 1000 }, nil, { feeBps = 0, feeSource = "none", legacyFeeBps = 1000 })
	eq(Report.Build(s, old).byID[LEATHER].contribution, 900, "the old build: 10% off")
	eq(Report.Build(s, now).byID[LEATHER].contribution, 900, "retiring the setting keeps it for this lot")
	s:Stop(5)
	s.snapshot = Report.Snapshot(s, now)
	eq(Report.Build(s, Report.SnapshotEnv(s.snapshot, 9)).byID[LEATHER].contribution, 900, "and Stop freezes it")
	local older = { items = { [LEATHER] = { info = INFO[LEATHER] } }, quotes = {}, linkQuotes = {}, feeBps = 700, feeSource = "user", maxAgeDays = 3 }
	eq(Report.SnapshotEnv(older, 9).legacyFeeBps, nil, "an older snapshot has only its feeBps, used as before")
	eq(Report.Build(s, Report.SnapshotEnv(older, 9)).byID[LEATHER].contribution, 930, "an older snapshot's cut still applies")
end)

test("mining and herbalism session: per-item rates and one combined net per hour", function()
	local quotes = { [ORE] = 600, [HERB] = 300, [GEM] = 2000 }
	local s, o = fresh({ [POTION] = 2 }, 10000)
	o.valuer = bestValuer(quotes, { deOn = false })
	o:CastSucceeded("mining", 0)
	lootWindow(o, { { itemID = ORE, qty = 4, sourceGUID = "GameObject-1" }, { itemID = STONE, qty = 2, sourceGUID = "GameObject-1" }, { itemID = GEM, qty = 1, sourceGUID = "GameObject-1" } }, 1)
	loot(o, s, ORE, 4, "o", 1)
	loot(o, s, STONE, 2, "st", 1)
	loot(o, s, GEM, 1, "gm", 1)
	o:LootClosed(2)
	o:CastSucceeded("herbalism", 100)
	lootWindow(o, { { itemID = HERB, qty = 3, sourceGUID = "GameObject-2" } }, 101)
	loot(o, s, HERB, 3, "h", 101)
	o:LootClosed(102)
	s:Locate("Badlands", "Kargath", 200) -- travel does not split the session
	o:Reconcile(s, { [POTION] = 2, [ORE] = 4, [STONE] = 2, [GEM] = 1, [HERB] = 3 }, 300)
	o:ExpectOut(POTION, 1, "consumed", 301)
	o:Reconcile(s, { [POTION] = 1, [ORE] = 4, [STONE] = 2, [GEM] = 1, [HERB] = 3 }, 301)
	s:Money(-500, "repair", 400)
	s:Fold(1800)
	local R = Report.Build(s, env(quotes, nil, { now = 1800 }))
	eq(R.active, 1800, "one active-time denominator across zones")
	eq(R.byID[ORE].inBy.mining, 4, "ore mined")
	eq(R.byID[STONE].inBy.mining, 2, "stone mined")
	eq(R.byID[GEM].inBy.mining, 1, "gem mined")
	eq(R.byID[HERB].inBy.herbalism, 3, "herbs gathered")
	eq(R.byID[ORE].gainedPerHour, 8, "ore per hour")
	eq(R.byID[HERB].gainedPerHour, 6, "herbs per hour")
	local inv = 4 * 570 + 2 * 15 + 1 * 1900 + 3 * 285 - 100 -- potion: opening stock at its vendor value
	near(R.inventory, inv, "each item at its best known return; the potion used once")
	near(R.net, inv - 500, "repair counted once in the same total")
	near(R.netPerHour, (inv - 500) * 2, "combined net per hour")
	eq(R.byID[STONE].basis, "Vendor", "stone without a quote at its vendor value")
	check(R.complete, "every flow priced")
	eq(s.where.zone, "Badlands", "location is metadata")
	check(s.id and s:Label():find("^Camp"), "the session keeps its own identity")
end)

test("items whose data is still loading: zero net builds, nonzero net stays unpriced", function()
	local GHOST, PARCEL, LOST = 77001, 77002, 77003 -- no INFO entry: item data pending
	local s, o = fresh({ [PARCEL] = 3 })
	loot(o, s, GHOST, 2, "g", 1)
	o:Reconcile(s, { [GHOST] = 2, [PARCEL] = 3 }, 1)
	o:ExpectOut(GHOST, 2, "consumed", 2)
	o:Reconcile(s, { [GHOST] = 0, [PARCEL] = 3 }, 2)
	settle(o, s, { [GHOST] = 0, [PARCEL] = 0 }, 3, { mail = true })
	loot(o, s, LOST, 1, "l", 10)
	local ok, R = pcall(Report.Build, s, env({}))
	check(ok, "report builds: " .. tostring(not ok and R or ""))
	if ok then
		eq(s.items[GHOST].outBy.consumed, 2, "precondition: acquired and used")
		eq(s.items[PARCEL].outBy.mail, 3, "precondition: transfer only")
		eq(R.byID[GHOST].contribution, 0, "acquired and used nets to zero")
		eq(R.byID[PARCEL].contribution, 0, "transfer-only nets to zero")
		eq(R.byID[GHOST].valueStatus, "pending", "still marked pending")
		check(R.byID[LOST].contribution == nil and not R.complete, "unknown price stays unpriced")
		eq(R.coverage.pending, 1, "one pending row counted")
		eq(R.vendorPart + R.ahPart + R.dePart, 0, "no route value invented")
	end
end)

------------------------------------------------------------------------------
-- 15. Live panel: value ranking, recent pace and price issues
------------------------------------------------------------------------------

-- Acquisition values as Main.AcquisitionValue captures them.
local function pickup(quotes, id, deOn, quoteFn)
	local e = env(quotes)
	return Report.PickupValue(id, INFO[id], (quoteFn or e.quote)(id), e, deOn)
end

test("items rank by gross value acquired at pickup, not quantity or net", function()
	local s = fresh({}, 0, 0)
	local q = { [GEM] = 20000, [CLOTH] = 100 }
	s:In(CLOTH, 40, "loot", { at = 10, val = pickup(q, CLOTH) }) -- 40 x 95
	s:In(GEM, 1, "loot", { at = 20, val = pickup(q, GEM) }) -- 19000
	s:In(LEATHER, 2, "skinning", { at = 30, val = pickup({ [LEATHER] = 1000 }, LEATHER) }) -- 2 x 950
	s:In(LEATHER, 1, "skinning", { at = 40, val = pickup({ [LEATHER] = 3000 }, LEATHER) }) -- 2850 at its own price
	s:In(ORE, 50, "purchase", { at = 50, val = pickup({ [ORE] = 100000 }, ORE) })
	s:In(HERB, 9, "mail", { at = 60, val = pickup({ [HERB] = 100000 }, HERB) })
	s:Out(GEM, 1, "vendor-sale", { at = 70 })
	local R = Report.Build(s, env({}, nil, { now = 3600 }))
	local list = Report.Acquired(R)
	local ids = {}
	for i, e in ipairs(list) do
		ids[i] = e.itemID
	end
	eq(table.concat(ids, ","), table.concat({ GEM, LEATHER, CLOTH }, ","), "one gem outranks forty cloth; purchases and mail are not acquisitions")
	eq(list[1].value, 19000, "a sold item keeps its acquired value")
	eq(list[1].qty, 1, "and its acquired quantity")
	eq(R.byID[GEM].contribution, 0, "while its net contribution is zero")
	eq(list[2].value, 2 * 950 + 2850, "same item at two frozen pickup prices")
	near(list[3].valuePerHour, 3800, "value per hour")
	-- Partly and wholly unpriced acquisitions.
	s:In(TRASH, 1, "loot", { at = 80, val = pickup({}, TRASH) }) -- vendor 300
	local s2 = fresh({}, 0, 0)
	s2:In(SHARD, 3, "loot", { at = 1, val = pickup({ [SHARD] = 1000 }, SHARD) })
	s2:In(SHARD, 5, "loot", { at = 2, val = pickup({}, SHARD) }) -- no vendor value, no AH quote at pickup
	s2:In(77010, 2, "loot", { at = 3 }) -- item data pending
	s2:In(77011, 9, "loot", { at = 4 })
	R = Report.Build(s2, env({}, nil, { now = 60 }))
	list = Report.Acquired(R)
	eq(list[1].itemID, SHARD, "partly priced item ranks by its known subtotal")
	eq(list[1].value, 3 * 950, "known subtotal")
	eq(list[1].unknown, 5, "unpriced units retained")
	check(list[2].value == nil and list[2].itemID == 77011 and list[3].itemID == 77010, "unknown values after known ones, by quantity")
	eq(list[3].unknown, 2, "unknown is not zero value")
end)

test("Each and Total: pickup values averaged over priced copies, never repriced", function()
	local s = fresh({}, 0, 0)
	-- AH, Vendor and DE routes chosen at pickup.
	s:In(LEATHER, 2, "skinning", { at = 10, val = pickup({ [LEATHER] = 1000 }, LEATHER) }) -- AH 950
	s:In(TRASH, 3, "loot", { at = 20, val = pickup({}, TRASH) }) -- Vendor 300
	local deQuotes = { [SWORD] = 3000, [M.ILLUSION_DUST] = 4000, [M.GREATER_ETERNAL] = 8000, [M.LARGE_BRILLIANT] = 10000 }
	s:In(SWORD, 1, "loot", { at = 30, val = pickup(deQuotes, SWORD, true) }) -- DE low end: 4000 after the cut
	-- Two copies at 1g and one at 4g (AH after the 5% cut): 6g in all, 2g each.
	s:In(HERB, 2, "herbalism", { at = 40, val = pickup({ [HERB] = 10527 }, HERB) })
	s:In(HERB, 1, "herbalism", { at = 50, val = pickup({ [HERB] = 42106 }, HERB) })
	-- 3 priced at 950, 5 with no price at pickup.
	s:In(SHARD, 3, "loot", { at = 60, val = pickup({ [SHARD] = 1000 }, SHARD) })
	s:In(SHARD, 5, "loot", { at = 70, val = pickup({}, SHARD) })
	s:In(77011, 4, "loot", { at = 80 }) -- item data pending: wholly unpriced
	s:In(GEM, 2, "loot", { at = 90, val = { best = true, route = "AH", unit = 0, st = "ok" } }) -- captured at zero
	-- Sold and used copies keep their acquisition price.
	s:Out(LEATHER, 2, "vendor-sale", { at = 100 })
	s:Out(HERB, 1, "consumed", { at = 110 })
	local function byID(R)
		local t = {}
		for _, e in ipairs(Report.Acquired(R)) do
			t[e.itemID] = e
		end
		return t
	end
	local R = Report.Build(s, env({}, nil, { now = 3600 }))
	local A = byID(R)
	local function same(e, value, unit, known, label)
		eq(e.value, value, label .. ": total")
		near(e.unit, unit, label .. ": each")
		eq(e.known, known, label .. ": priced copies")
	end
	same(A[LEATHER], 1900, 950, 2, "AH, both sold")
	eq(A[LEATHER].row.acquiredRoutes.AH, 2, "AH route")
	same(A[TRASH], 900, 300, 3, "vendor")
	eq(A[TRASH].row.acquiredRoutes.Vendor, 3, "vendor route")
	same(A[SWORD], Money.Net(4000, 500), Money.Net(4000, 500), 1, "DE")
	check(A[SWORD].row.acquiredRoutes.DE == 1 and #A[SWORD].row.acquiredNotes > 0, "DE route with its low-end note")
	same(A[HERB], 60000, 20000, 3, "unequal pickup prices")
	eq(A[HERB].qty, 3, "quantity counts every copy")
	check(A[HERB].row.acquiredVaried and not A[TRASH].row.acquiredVaried, "averaged only where pickup values differ")
	same(A[SHARD], 2850, 950, 3, "partial: priced copies only")
	eq(A[SHARD].unknown, 5, "unpriced copies kept apart")
	check(A[77011].value == nil and A[77011].unit == nil and A[77011].known == 0, "wholly unpriced: no value, no division")
	same(A[GEM], 0, 0, 2, "known zero")
	-- Later quotes, another cut and Disenchant knowledge change nothing captured.
	local later = { [LEATHER] = 99999, [TRASH] = 99999, [SWORD] = 1, [HERB] = 1, [SHARD] = 99999, [GEM] = 99999 }
	local B = byID(Report.Build(s, env(later, nil, { now = 7200, feeBps = 1500 })))
	for id, e in pairs(A) do
		check(B[id].value == e.value and B[id].unit == e.unit and B[id].qty == e.qty, "not repriced: " .. id)
		for _, r in ipairs({ "AH", "Vendor", "DE" }) do
			eq((B[id].row.acquiredRoutes or {})[r], (e.row.acquiredRoutes or {})[r], "pickup route kept: " .. id .. " " .. r)
		end
	end
	-- Totals come from the unrounded facts.
	local s2 = fresh({}, 0, 0)
	s2:In(LEATHER, 1, "skinning", { at = 1, val = pickup({ [LEATHER] = 1001 }, LEATHER) }) -- 1001 - 51 = 950
	s2:In(LEATHER, 2, "skinning", { at = 2, val = { best = true, route = "AH", unit = 950.5, st = "ok" } })
	local e = Report.Acquired(Report.Build(s2, env({}, nil, { now = 60 })))[1]
	eq(e.value, 950 + 2 * 950.5, "fractional captured values summed unrounded")
	near(e.unit, (950 + 1901) / 3, "average from the unrounded total")
end)

test("retired pins are dropped from every character; runs and future schemas kept", function()
	local s = fresh({ [CLOTH] = 3 }, 0, 0)
	s:In(CLOTH, 2, "loot", { at = 10 })
	local stopped = fresh({}, 0, 0)
	stopped:Stop(20)
	local db = Store.Normalize({ chars = {
		k = { pins = { CLOTH, ORE }, current = s, history = { stopped }, keep = 1 },
		j = { pins = "bad", keep = 2 },
		other = "not a table",
	} })
	check(db.chars.k.pins == nil and db.chars.j.pins == nil, "pins retired for every character")
	check(db.chars.k.keep == 1 and db.chars.j.keep == 2 and db.chars.other == "not a table", "other character data untouched")
	local c = Store.Char(db, "k")
	check(c.pins == nil and c.current and c.current.items[CLOTH] and #c.history == 1, "current run and history kept")
	check(Store.TogglePin == nil and Store.Unpin == nil and Store.MAX_PINS == nil, "no pin store API")
	local future = { schema = Store.SCHEMA + 1, chars = { k = { pins = { CLOTH } } } }
	local fdb, ro = Store.Normalize(future)
	check(ro and fdb.chars.k.pins[1] == CLOTH, "a newer schema keeps its pins untouched")
end)

test("recent pace: warmup, window expiry, expenses, inputs used now, pause and stop", function()
	local q = { [LEATHER] = 1000 }
	local s = fresh({}, 0, 0)
	local function build(now, quotes)
		return Report.Build(s, env(quotes or q, nil, { now = now }))
	end
	local R = build(0)
	check(R.recent.perHour == nil and R.recent.span == 0 and R.recent.warming, "time 0: no invented rate")
	s:In(LEATHER, 1, "loot", { at = 100, val = pickup(q, LEATHER) })
	s:Money(500, "loot", 200)
	R = build(300)
	eq(R.recent.span, 300, "warming window is the tracked time so far")
	eq(R.recent.net, 1450, "cash and item gains in the window")
	near(R.recent.perHour, 1450 * 12, "divided by the actual span, not 10 minutes")
	check(R.recent.warming and R.recent.complete, "warming, complete")
	s:Money(-200, "repair", 800)
	s:Out(LEATHER, 1, "consumed", { at = 850 })
	R = build(900)
	eq(R.recent.from, 300, "window is the last 600 active seconds")
	check(not R.recent.warming, "full window")
	eq(R.recent.net, -200 - 950, "expired gains drop out; a repair and an older pickup used now count")
	eq(R.net, 500 - 200, "session total keeps its own accounting")
	eq(build(900, { [LEATHER] = 99999 }).recent.net, R.recent.net, "a changed AH quote invents nothing")
	-- Pause: no time, no flows; the window freezes.
	check(s:Pause(900), "pause")
	check(not s:In(LEATHER, 5, "loot", { at = 950 }) and not s:Money(999, "loot", 960), "paused flows excluded")
	R = build(5000)
	check(R.active == 900 and R.recent.net == -1150 and R.recent.from == 300, "recent pace frozen while paused")
	-- Changes during the break are rebased, never counted.
	check(s:Resume(5000, { [LEATHER] = 3 }, 9300, false), "resume")
	eq(build(5000).recent.net, -1150, "paused gains not included at Resume")
	s:Money(100, "loot", 5100)
	R = build(5100)
	eq(R.recent.from, 400, "the same recording-time window continues after Resume")
	eq(R.recent.net, -1050, "window spans the pause without counting it")
	-- Reload: saved and loaded again, the same facts.
	local loaded = Session.Load(ns.Copy(s))
	eq(Report.Build(loaded, env(q, nil, { now = 5100 })).recent.net, -1050, "reload keeps the recent facts")
	check(s:Stop(5200), "stop")
	local stopped = build(5200)
	R = build(99999)
	check(R.recent.net == stopped.recent.net and R.recent.from == stopped.recent.from and R.recent.perHour == stopped.recent.perHour, "stop freezes the recent window")
	eq(R.recent.from, 500, "final window")
	local nxt = fresh({}, 0, 99999)
	eq(Report.Build(nxt, env(q, nil, { now = 99999 })).recent.net, 0, "a new run starts its own window")
end)

test("recent pace: corrections, withdrawals, vendor and DE replacement, window coverage", function()
	local q = { [LEATHER] = 1000, [SHARD] = 20000 }
	local s = fresh({ [SWORD] = 1 }, 0, 0)
	s:In(LEATHER, 2, "unknown", { at = 100, val = pickup(q, LEATHER) })
	s:In(77020, 1, "loot", { at = 100 }) -- unpriced, outside the later window
	s:Fold(900)
	-- A late receipt relabels the source: no new income.
	check(s:Reclassify(LEATHER, 2, "unknown", "skinning", { at = 900 }), "late source correction")
	local R = Report.Build(s, env(q, nil, { now = 900 }))
	eq(R.recent.net, 0, "reclassification is not income")
	check(R.recent.complete and not R.complete, "an unpriced item outside the window leaves recent pace complete")
	-- A provisional loss later withdrawn undoes its effect.
	s:Out(LEATHER, 1, "unclassified", { at = 910 })
	eq(Report.Build(s, env(q, nil, { now = 920 })).recent.net, -950, "provisional loss counted")
	check(s:Unbook(LEATHER, 1, "unclassified", 930), "withdrawn")
	eq(Report.Build(s, env(q, nil, { now = 930 })).recent.net, 0, "withdrawal undoes it")
	-- Vendor sale: the item at its pickup value leaves, the observed cash arrives.
	s:Out(LEATHER, 2, "vendor-sale", { at = 940 })
	s:Money(300, "vendor-sale", 940)
	eq(Report.Build(s, env(q, nil, { now = 950 })).recent.net, 300 - 1900, "vendor sale once: cash minus the sold copies")
	-- Disenchanting opening stock: the input loss and the output gain once each.
	local tr = s:Transform("disenchant", 960)
	s:Out(SWORD, 1, "de-input", { at = 960, transform = tr })
	s:In(SHARD, 1, "disenchant", { at = 961, transform = tr, val = pickup(q, SHARD) })
	R = Report.Build(s, env(q, nil, { now = 1000 }))
	local swordValue = R.byID[SWORD].inputValue[tr]
	near(R.recent.net, 300 - 1900 - swordValue + 19000, "DE conversion counted once")
	-- An unpriced loss inside the window makes it incomplete.
	s:Out(77020, 1, "consumed", { at = 990 })
	R = Report.Build(s, env(q, nil, { now = 1000 }))
	check(not R.recent.complete and R.recent.unpriced[1] == 77020, "unpriced flow inside the window: incomplete")
	-- Late receipt dedup through the observer.
	local s2, o = fresh({}, 0, 0)
	o.valuer = bestValuer(q, {})
	loot(o, s2, LEATHER, 1, "x", 50)
	loot(o, s2, LEATHER, 1, "x", 60)
	eq(Report.Build(s2, env(q, nil, { now = 100 })).recent.net, 950, "duplicate receipt counted once")
end)

test("recent pace: old runs, raw event cap and bounded storage", function()
	local s = Session.New({ character = "Me" }, 0, {}, 0)
	s:Money(100, "loot", 10)
	s:Stop(100)
	local old = ns.Copy(s)
	old.recent = nil
	old = Session.Load(old)
	local R = Report.Build(old, env({}, nil, { now = 100 }))
	check(R.recent.unavailable and R.recent.perHour == nil, "stopped run without timed facts: unavailable")
	eq(R.net, 100, "its totals still load")
	local live = ns.Copy(s)
	live.recent, live.state, live.stoppedAt = nil, "paused", nil
	live = Session.Load(live)
	eq(live.recent.from, 100, "an unfinished old run tracks from its observation start")
	R = Report.Build(live, env({}, nil, { now = 100 }))
	check(R.recent.span == 0 and R.recent.perHour == nil and R.net == 100, "no window reconstructed from aggregate totals")
	-- The raw event cap does not limit the recent pace.
	local cap = Session.MAX_EVENTS
	Session.MAX_EVENTS = 1
	local c = Session.New({ character = "Me" }, 0, {}, 0)
	c:Money(50, "loot", 10)
	c:In(LEATHER, 1, "loot", { at = 20, val = pickup({ [LEATHER] = 1000 }, LEATHER) })
	Session.MAX_EVENTS = cap
	check(c.eventsDropped > 0, "raw events beyond the cap dropped")
	eq(Report.Build(c, env({}, nil, { now = 60 })).recent.net, 1000, "recent pace still complete")
	-- Rolling cash facts keep only the window.
	local b = Session.New({ character = "Me" }, 0, {}, 0)
	for t = 1, 5000 do
		b:Money(1, "loot", t)
		b:Money(-1, "mail", t) -- transfers never enter the recent pace
	end
	check(#b.recent.cash <= Session.LOOKBACK + 1, "bounded rolling storage: " .. #b.recent.cash)
	eq(b.recent.cover, 5000 - Session.LOOKBACK, "coverage starts where the oldest kept second does")
	R = Report.Build(b, env({}, nil, { now = 5000 }))
	eq(R.recent.net, 601, "the last 600 seconds of cash (both ends inclusive), transfers excluded")
end)

------------------------------------------------------------------------------
-- 15b. Pace trend and rolling graph
------------------------------------------------------------------------------

test("pace trend: windows, exact boundaries, states and tolerance", function()
	local s = fresh({}, 0, 0)
	local function trend(now, W)
		return Report.Trend(Report.Build(s, env({}, nil, { now = now })), W)
	end
	s:Money(200, "loot", 0) -- T - 2W: previous window
	s:Money(1000, "loot", 100)
	s:Money(500, "loot", 300) -- T - W: current window only
	s:Money(3000, "loot", 400)
	s:Fold(600)
	local tr = trend(600, 300)
	eq(tr.prev.net, 1200, "previous [T-2W, T-W)")
	eq(tr.cur.net, 3500, "current [T-W, T]")
	eq(tr.prev.perHour, 1200 * 12, "previous rate")
	eq(tr.cur.perHour, 3500 * 12, "current rate")
	eq(tr.delta, (3500 - 1200) * 12, "signed change in copper per hour")
	eq(tr.state, "up", "faster: up")
	check(tr.prev.from == 0 and tr.prev.to == 300 and tr.cur.from == 300 and tr.cur.to == 600, "window bounds")
	-- 1m: [480, 540) vs [540, 600]: nothing in either is a real zero.
	tr = trend(600, 60)
	check(tr.state == "flat" and tr.prev.net == 0 and tr.cur.net == 0 and tr.delta == 0, "fully observed empty windows: flat at zero")
	-- 10m needs 20 recorded minutes.
	tr = trend(600, 600)
	check(tr.state == "warming" and tr.need == 1200 and tr.have == 600 and tr.cur == nil, "10m warming at 10 minutes")
	-- Slower and negative.
	s:Money(-5000, "repair", 650)
	tr = trend(660, 60)
	eq(tr.state, "down", "a repair in the current minute: down")
	eq(tr.delta, -5000 * 60, "negative magnitude")

	-- Tolerance: below 1 silver/hour is flat, compared unrounded.
	local f = fresh({}, 0, 0)
	f:Money(10, "loot", 10)
	f:Money(11, "loot", 70) -- +60 copper/h in 1m mode
	tr = Report.Trend(Report.Build(f, env({}, nil, { now = 120 })), 60)
	check(tr.state == "flat" and tr.delta == 60, "+60c/h is flat")
	f:Money(1, "loot", 119)
	tr = Report.Trend(Report.Build(f, env({}, nil, { now = 120 })), 60)
	check(tr.state == "up" and tr.delta == 120, "+120c/h is up")
	-- Crossing zero, and improving while still losing.
	local z = fresh({}, 0, 0)
	z:Money(-3000, "repair", 10)
	z:Money(-1000, "repair", 70)
	tr = Report.Trend(Report.Build(z, env({}, nil, { now = 120 })), 60)
	check(tr.state == "up" and tr.prev.perHour == -180000 and tr.cur.perHour == -60000, "-18s/h to -6s/h points up")
	z:Money(4000, "loot", 150)
	tr = Report.Trend(Report.Build(z, env({}, nil, { now = 180 })), 60)
	check(tr.state == "up" and tr.prev.perHour == -60000 and tr.cur.perHour == 240000, "crossing zero")
end)

test("pace trend: warm-up per interval, partial prices, stop and reload", function()
	local s = fresh({}, 0, 0)
	local function state(now, W)
		return Report.Trend(Report.Build(s, env({}, nil, { now = now })), W).state
	end
	for _, c in ipairs({ { 60, 120 }, { 300, 600 }, { 600, 1200 } }) do
		local W, need = c[1], c[2]
		s:Fold(need - 1)
		eq(state(need - 1, W), "warming", W .. "s: warming one second short of two windows")
		s:Fold(need)
		eq(state(need, W), "flat", W .. "s: ready at two full windows")
	end
	-- An unpriced flow in either window: partial, never a green or red verdict.
	s:Money(100000, "loot", 1190)
	s:In(77030, 1, "loot", { at = 1195 })
	s:Fold(1200)
	local R = Report.Build(s, env({}, nil, { now = 1200 }))
	local tr = Report.Trend(R, 60)
	check(tr.state == "partial" and not tr.cur.complete and tr.cur.unpriced[1] == 77030 and tr.prev.complete, "unpriced in the current window: partial")
	s:Fold(1330)
	tr = Report.Trend(Report.Build(s, env({}, nil, { now = 1330 })), 60)
	eq(tr.state, "flat", "unpriced flow out of both windows: a verdict again")
	-- Paused: frozen; reload: same facts.
	s:Money(600, "loot", 1320)
	s:Pause(1330)
	local a = Report.Trend(Report.Build(s, env({}, nil, { now = 9000 })), 60)
	local loaded = Session.Load(ns.Copy(s))
	local b = Report.Trend(Report.Build(loaded, env({}, nil, { now = 9999 })), 60)
	check(a.state == "up" and a.delta == b.delta and a.cur.net == 600 and b.cur.net == 600, "pause freezes, reload keeps the trend")
	-- Stopped runs shorter than two windows: unavailable, not warming.
	local short = fresh({}, 0, 0)
	short:Money(10, "loot", 30)
	short:Stop(90)
	tr = Report.Trend(Report.Build(short, env({}, nil, { now = 99999 })), 60)
	check(tr.state == "unavailable" and tr.reason:find("shorter"), "stopped 90s run: 1m unavailable")
	-- A run without timed facts.
	local old = ns.Copy(short)
	old.recent = nil
	tr = Report.Trend(Report.Build(Session.Load(old), env({}, nil, { now = 99999 })), 60)
	eq(tr.state, "unavailable", "no timed facts: unavailable")
end)

test("pace trend: retention, old cash detail, coverage and repeated reads", function()
	-- Opposite cash legs in the same second keep their own entries.
	local s = fresh({}, 0, 0)
	s:Money(500, "loot", 10)
	s:Money(-500, "repair", 10)
	s:Money(200, "loot", 10)
	eq(#s.recent.cash, 2, "one entry per second, category and sign")
	check(s.recent.cash[1].m == 700 and s.recent.cash[1].why == "loot" and s.recent.cash[2].m == -500 and s.recent.cash[2].why == "repair", "legs kept apart")
	-- A capped list drops whole seconds and moves the coverage start.
	local cap = Session.MAX_CASH
	Session.MAX_CASH = 10
	local c = fresh({}, 0, 0)
	for t = 1, 20 do
		c:Money(1, "loot", t)
	end
	Session.MAX_CASH = cap
	check(#c.recent.cash == 10 and c.recent.cover == 11 and c.recent.cash[1].t == 11, "capped: the newest 10 seconds, covered from 11")
	local R = Report.Build(c, env({}, nil, { now = 20 }))
	eq(R.paceFrom, 11, "report coverage start")
	-- An old run saved with the 10-minute cash window and no coverage marker.
	local o = fresh({}, 0, 0)
	for t = 1, 1600 do
		o:Money(1, "loot", t)
	end
	local saved = ns.Copy(o)
	saved.recent.cover = nil
	local kept = {}
	for _, e in ipairs(saved.recent.cash) do
		if e.t >= 1000 then
			kept[#kept + 1] = { t = e.t, m = e.m } -- no category: old net-only entries
		end
	end
	saved.recent.cash = kept
	local old = Session.Load(saved)
	eq(old.recent.cover, 1000, "covered only from the newest entry minus 10 minutes")
	R = Report.Build(old, env({}, nil, { now = 1600 }))
	eq(R.recent.net, 601, "Last 10m unchanged")
	eq(Report.Trend(R, 300).state, "flat", "5m: two windows covered")
	eq(Report.Trend(R, 600).state, "warming", "10m: not asserted from run age")
	local tl = Report.Timeline(R, 300)
	local e = tl.buckets[12].entered[1]
	check(e and e.cash and e.why == nil and e.v > 0, "old net-only cash keeps its value without a category")
	old:Stop(1600)
	local tr = Report.Trend(Report.Build(old, env({}, nil, { now = 1600 })), 600)
	check(tr.state == "unavailable" and tr.reason:find("less timed cash"), "stopped: unavailable, missing cash not invented as zero")
	-- Repeated reads and interval switches change nothing.
	local before = #old.events
	local snap = ns.Copy(old.recent)
	for _ = 1, 3 do
		local RR = Report.Build(old, env({}, nil, { now = 1600 }))
		for _, W in ipairs(Report.TREND_WINDOWS) do
			Report.Trend(RR, W)
			Report.Timeline(RR, W)
		end
	end
	check(#old.events == before and #old.recent.cash == #snap.cash and old.recent.cover == snap.cover, "reads store nothing")
end)

-- Independent rolling rate: brute force over hand-listed { t, value } flows.
local function rolling(list, t, W)
	local n = 0
	for _, f in ipairs(list) do
		if f[1] >= t - W and f[1] <= t then
			n = n + f[2]
		end
	end
	return n * 3600 / W
end

test("rolling graph: sampled points, latest point and contributions", function()
	local q = { [GEM] = 52632, [LEATHER] = 1000, [ORE] = 1000 }
	local s = fresh({ [SWORD] = 1 }, 0, 0)
	local list = {}
	local function add(t, v)
		list[#list + 1] = { t, v }
	end
	s:Money(1000, "loot", 50)
	add(50, 1000)
	s:Money(-1000, "repair", 50) -- offsetting legs in the same second
	add(50, -1000)
	s:In(GEM, 1, "loot", { at = 130, val = pickup(q, GEM) }) -- 5g after the cut
	add(130, 50000)
	s:In(LEATHER, 3, "unknown", { at = 200, val = pickup(q, LEATHER) })
	add(200, 3 * 950)
	s:In(ORE, 2, "purchase", { at = 210, val = pickup(q, ORE) })
	s:Money(-300, "purchase", 210)
	add(210, 2 * 950)
	add(210, -300)
	s:Out(LEATHER, 1, "consumed", { at = 230 })
	add(230, -950)
	s:Out(LEATHER, 2, "vendor-sale", { at = 260 })
	s:Money(300, "vendor-sale", 260)
	add(260, -1900)
	add(260, 300)
	local tr = s:Transform("disenchant", 280)
	s:Out(SWORD, 1, "de-input", { at = 280, transform = tr, val = pickup(q, SWORD) })
	s:In(SHARD, 1, "disenchant", { at = 281, transform = tr, val = pickup({ [SHARD] = 20000 }, SHARD) })
	s:Fold(300)
	local R = Report.Build(s, env(q, nil, { now = 300 }))
	local swordValue = R.byID[SWORD].inputValue[tr]
	add(280, -swordValue)
	add(281, 19000)
	local W = 60
	local tl = Report.Timeline(R, W)
	eq(#tl.points, Report.SAMPLES, "bounded samples")
	check(tl.from == 180 and tl.to == 300, "x axis: the last 2W")
	local trend = Report.Trend(R, W)
	eq(tl.points[#tl.points].rate, trend.cur.perHour, "latest point is the arrow's current rate")
	eq(tl.prev, trend.prev.perHour, "reference line is the previous window")
	for _, k in ipairs({ 1, 13, 40, 61, 88, 101, 119, 120 }) do
		local p = tl.points[k]
		near(p.rate, rolling(list, p.t, W), "sampled point " .. k)
	end
	-- Buckets of 10 seconds: [180,190], (190,200] ... (290,300].
	local function bucketAt(t)
		for _, b in ipairs(tl.buckets) do
			if t >= b.from and t <= b.to then
				return b
			end
		end
	end
	-- The 5g pickup at 130 is older than the chart; it ages out at 190.
	local b = bucketAt(190.5)
	local aged = b.aged[1]
	check(aged and aged.id == GEM and aged.src == "loot" and aged.effect == 50000 * 60, "a 5g pickup leaving 1m: -300g/h aging out")
	b = bucketAt(205)
	local u = b.entered[1]
	check(u and u.id == LEATHER and u.src == "unknown" and u.q == 3 and u.v == 2850 and u.effect == 2850 * 60, "unknown source kept, quantity and captured value")
	b = bucketAt(215)
	local kinds = {}
	for _, e in ipairs(b.entered) do
		kinds[(e.cash and "$" or "") .. tostring(e.src or e.why)] = e.v
	end
	check(kinds.purchase == 1900 and kinds["$purchase"] == -300, "purchase: the item gain and the cash leg")
	b = bucketAt(265)
	kinds = {}
	for _, e in ipairs(b.entered) do
		kinds[(e.cash and "$" or "") .. tostring(e.src or e.why)] = e.v
	end
	check(kinds["vendor-sale"] == -1900 and kinds["$vendor-sale"] == 300, "vendor sale: copies leave at pickup value, cash arrives")
	b = bucketAt(285)
	kinds = {}
	for _, e in ipairs(b.entered) do
		kinds[tostring(e.src or e.why)] = e.v
	end
	check(kinds["de-input"] == -swordValue and kinds.disenchant == 19000, "DE: input value out, output in, not both held")
	-- The opposite legs at 50 age out at 110, before the chart; a 5m chart keeps them.
	local tl5 = Report.Timeline(R, 300)
	for _, x in ipairs(tl5.buckets) do
		if x.from <= 50 and 50 <= x.to then
			b = x
		end
	end
	local legs = {}
	for _, e in ipairs(b.entered) do
		legs[#legs + 1] = e.v
	end
	table.sort(legs)
	check(#legs >= 2 and legs[1] == -1000 and legs[#legs] == 1000, "equal and opposite legs keep their explanations")
	-- Repeated reads give the same memoized result.
	check(Report.Timeline(R, W) == tl and Report.Trend(R, W) == trend, "memoized per window")
end)

test("rolling graph: hover rates at each bucket's displayed end", function()
	-- A 5g pickup one second before a 10m bucket boundary.
	local q = { [GEM] = 52632 }
	local s = fresh({}, 0, 0)
	s:In(GEM, 1, "loot", { at = 1199, val = pickup(q, GEM) })
	s:Fold(1800)
	local tl = Report.Timeline(Report.Build(s, env(q, nil, { now = 1800 })), 600)
	local list = { { 1199, 50000 } }
	local b = tl.buckets[6]
	eq(b.to, 1200, "bucket ends at 1200")
	eq(b.rate, 300000, "the pickup counts at 1200: 30g/h")
	for j, x in ipairs(tl.buckets) do
		near(x.rate, rolling(list, x.to, 600), "bucket " .. j .. " rate at its end")
	end
	eq(tl.buckets[12].to, 1800, "last bucket ends now")
	-- Coverage at the displayed time: the first bucket ending one full window
	-- after the coverage start has a rate; earlier ends do not.
	local c = fresh({}, 0, 0)
	c:Money(1000, "loot", 10)
	c:Fold(100)
	tl = Report.Timeline(Report.Build(c, env({}, nil, { now = 100 })), 60)
	for _, x in ipairs(tl.buckets) do
		if x.to - 60 >= 0 then
			near(x.rate, rolling({ { 10, 1000 } }, x.to, 60), "covered bucket ending at " .. x.to)
		else
			check(x.rate == nil, "uncovered bucket ending at " .. x.to)
		end
	end
	check(tl.buckets[8].to == 60 and tl.buckets[8].rate == 60000, "bucket ending exactly one window in is covered")
	-- An unpriced flow inside the displayed window marks that rate partial.
	c:In(77050, 1, "loot", { at = 95 })
	tl = Report.Timeline(Report.Build(c, env({}, nil, { now = 100 })), 60)
	check(tl.buckets[12].ratePartial and not tl.buckets[11].ratePartial, "hover rate partial only when its own window holds the unpriced flow")
end)

test("rolling graph: item flow of the window ending at a hovered point", function()
	local q = { [LEATHER] = 1000, [ORE] = 1000, [GEM] = 52632 }
	local s = fresh({}, 0, 0)
	s:In(GEM, 1, "loot", { at = 99, val = pickup(q, GEM) }) -- just before [100, 160]
	s:In(LEATHER, 2, "skinning", { at = 100, val = pickup(q, LEATHER) }) -- lower bound
	s:In(LEATHER, 1, "loot", { at = 110, val = pickup(q, LEATHER) }) -- same item, another source
	s:Money(700, "loot", 120) -- cash: no item row
	s:In(77060, 2, "loot", { at = 130 }) -- no item data: unpriced
	s:Out(LEATHER, 1, "consumed", { at = 150 }) -- removal kept apart from the gains
	s:In(ORE, 1, "loot", { at = 160, val = pickup(q, ORE) }) -- upper bound
	s:In(GEM, 1, "loot", { at = 161, val = pickup(q, GEM) }) -- after the hovered point
	s:Fold(300)
	local R = Report.Build(s, env(q, nil, { now = 300 }))
	local tl = Report.Timeline(R, 60)
	local function shape()
		local out = { #R.flows, R.net, R.recent.net }
		for _, b in ipairs(tl.buckets) do
			out[#out + 1] = ("%s/%s/%d/%d"):format(tostring(b.rate), tostring(b.ratePartial), #b.entered, #b.aged)
		end
		for _, p in ipairs(tl.points) do
			out[#out + 1] = tostring(p.rate) .. tostring(p.partial)
		end
		return table.concat(out, ",")
	end
	local before, events = shape(), #s.events
	local g = Report.ItemFlow(R, 60, 160)
	local by = {}
	for _, e in ipairs(g) do
		by[e.id .. (e.q > 0 and "+" or "-")] = e
	end
	check(#g == 4 and by[LEATHER .. "+"].q == 3 and by[LEATHER .. "-"].q == -1 and by[ORE .. "+"].q == 1 and by[77060 .. "+"].q == 2,
		"gains and removals per item, sources collapsed, both bounds inside")
	check(not by[GEM .. "+"], "just before the window and after the point excluded")
	check(g[1] == by[LEATHER .. "+"] and g[1].mag == 3 * 950 and g[4] == by[77060 .. "+"] and g[4].mag == 0,
		"largest captured value first; an unpriced group keeps its units, last")
	check(Report.ItemFlow(R, 60, 160) == g, "memoized per window and point")
	local now = Report.ItemFlow(R, 60, 161)
	by = {}
	for _, e in ipairs(now) do
		by[e.id .. (e.q > 0 and "+" or "-")] = e
	end
	check(#now == 5 and by[GEM .. "+"].q == 1 and by[LEATHER .. "+"].q == 1, "one second on: the lower-bound pickup ages out, never a negative row")
	eq(#Report.ItemFlow(R, 60, 300), 0, "an item-quiet window: no rows")
	eq(#Report.ItemFlow(R, 60, 40), 0, "before any flow: nothing claimed")
	check(shape() == before and #s.events == events, "reading changes no fact, rate or bucket")
	-- Zero-quantity corrections and cash are not item flow.
	local syn = { flows = { { t = 5, id = ORE, q = 0, v = 0 }, { t = 5, cash = true, v = 100 }, { t = 6, id = ORE, q = 4 } }, byID = {} }
	local sg = Report.ItemFlow(syn, 60, 10)
	check(#sg == 1 and sg[1].q == 4 and sg[1].mag == 0, "zero quantities and cash excluded")
	-- A run without timed facts has no item flow.
	local old = ns.Copy(s)
	old.recent, old.state = nil, "stopped"
	check(Report.ItemFlow(Report.Build(Session.Load(old), env(q, nil, { now = 300 })), 60, 300) == nil, "no flow from aggregate totals")
end)

test("rolling graph: captured item values per group, with coverage", function()
	local s = fresh({}, 0, 0)
	s:In(LEATHER, 2, "skinning", { at = 100, val = pickup({ [LEATHER] = 1000 }, LEATHER) }) -- 2 x 950
	s:In(LEATHER, 1, "loot", { at = 110, val = pickup({ [LEATHER] = 3000 }, LEATHER) }) -- 2850, its own price
	s:In(77060, 2, "loot", { at = 120 }) -- never priced
	s:Out(LEATHER, 2, "consumed", { at = 150 }) -- the oldest copies leave at their captured value
	s:Fold(300)
	local later = { [LEATHER] = 90000, [77060] = 50000 }
	local R = Report.Build(s, env(later, nil, { now = 300 }))
	local before, events = #R.flows, #s.events
	local g = Report.ItemFlow(R, 60, 160)
	local by = {}
	for _, e in ipairs(g) do
		by[e.id .. (e.q > 0 and "+" or "-")] = e
	end
	local gain, loss, none = by[LEATHER .. "+"], by[LEATHER .. "-"], by[77060 .. "+"]
	check(gain.q == 3 and gain.v == 2 * 950 + 2850 and gain.known == 3 and gain.unknown == 0,
		"several pickup prices and sources: each copy's captured value summed, not a quote times quantity")
	check(loss.q == -2 and loss.v == -2 * 950 and loss.known == 2 and loss.unknown == 0, "the removal: its own signed captured sum")
	check(none.q == 2 and none.v == nil and none.known == 0 and none.unknown == 2, "never priced: units, no value")
	check(gain.mag == 2 * 950 + 2850 and g[1] == gain and g[#g] == none, "ranking by captured value kept; unpriced units last")
	check(Report.ItemFlow(R, 60, 160) == g and #R.flows == before and #s.events == events, "memoized; reading changes no fact")
	local R2 = Report.Build(s, env({ [LEATHER] = 1, [77060] = 1 }, nil, { now = 300 }))
	local g2 = Report.ItemFlow(R2, 60, 160)
	check(g2[1].v == gain.v and g2[#g2].v == nil, "a later quote never reprices captured facts")
	-- Known zero, fractional estimates and all-unknown removals, synthetic.
	local syn = {
		flows = {
			{ t = 1, id = ORE, q = 2, v = 0 },
			{ t = 2, id = GEM, q = 1, v = 10.4 },
			{ t = 3, id = GEM, q = 2, v = 20.3 },
			{ t = 4, id = GEM, q = -1, v = -0.4 },
			{ t = 5, id = CLOTH, q = -3 },
			{ t = 6, id = CLOTH, q = -1, v = -50 },
			{ t = 6, id = CLOTH, q = 2 },
			{ t = 11, id = GEM, q = 9, v = 900 }, -- after the point
		},
		byID = {},
	}
	by = {}
	for _, e in ipairs(Report.ItemFlow(syn, 10, 10)) do
		by[e.id .. (e.q > 0 and "+" or "-")] = e
	end
	check(by[ORE .. "+"].v == 0 and by[ORE .. "+"].known == 2 and by[ORE .. "+"].unknown == 0, "a known zero is a value, not unknown")
	near(by[GEM .. "+"].v, 30.7, "fractional estimates kept unrounded")
	check(by[GEM .. "+"].q == 3 and by[GEM .. "-"].v == -0.4 and by[GEM .. "-"].known == 1, "opposite directions apart")
	check(by[CLOTH .. "-"].q == -4 and by[CLOTH .. "-"].v == -50 and by[CLOTH .. "-"].known == 1 and by[CLOTH .. "-"].unknown == 3,
		"partly priced removal: known subtotal only, missing units counted")
	check(by[CLOTH .. "+"].v == nil and by[CLOTH .. "+"].unknown == 2, "all-unknown gain: no value")
end)

test("rolling graph: warm-up suffix, partial gaps, zero and one-sided flows", function()
	local s = fresh({}, 0, 0)
	s:Fold(90)
	local tl = Report.Timeline(Report.Build(s, env({}, nil, { now = 90 })), 60)
	local first
	for k, p in ipairs(tl.points) do
		if p.rate and not first then
			first = k
		end
		if first then
			check(p.rate ~= nil, "supported suffix stays supported")
		end
	end
	check(tl.points[1].rate == nil and first and tl.points[first].t >= 60 and tl.points[first - 1].t < 60, "points before one full window are unavailable")
	eq(tl.points[#tl.points].rate, 0, "observed zero-loot time is zero, not missing")
	-- An unpriced pickup marks the points whose window holds it.
	s:In(77040, 1, "loot", { at = 100 })
	s:Money(-500, "repair", 110)
	s:Fold(150)
	tl = Report.Timeline(Report.Build(s, env({}, nil, { now = 150 })), 60)
	for _, p in ipairs(tl.points) do
		if p.rate then
			eq(p.partial, p.t >= 100 and p.t - 60 <= 100, "partial exactly while the unpriced flow is in the window at " .. p.t)
		end
	end
	local losses = 0
	for _, b in ipairs(tl.buckets) do
		losses = losses + b.loss
		check(b.gain >= 0 and b.loss <= 0, "one-sided sums keep their signs")
	end
	eq(losses, -500 * 60, "an expense-only chart")
	local unpriced
	for _, b in ipairs(tl.buckets) do
		for _, e in ipairs(b.entered) do
			if e.id == 77040 then
				unpriced = e
			end
		end
	end
	check(unpriced and unpriced.v == nil and unpriced.effect == nil and unpriced.q == 1, "unpriced contribution listed without a value")
	-- No timed facts: unavailable.
	local old = ns.Copy(s)
	old.recent, old.state = nil, "stopped"
	tl = Report.Timeline(Report.Build(Session.Load(old), env({}, nil, { now = 150 })), 60)
	check(tl.unavailable and #tl.points == 0, "no graph from aggregate totals")
	-- Huge values keep finite rates.
	local h = fresh({}, 0, 0)
	h:Money(2 ^ 40, "loot", 30)
	h:Fold(120)
	tl = Report.Timeline(Report.Build(h, env({}, nil, { now = 120 })), 60)
	local mx = 0
	for _, p in ipairs(tl.points) do
		mx = math.max(mx, p.rate or 0)
	end
	check(mx == 2 ^ 40 * 60 and mx < math.huge, "huge rates stay finite")
end)

test("pace trend: Last 10m and session totals unchanged by the trend data", function()
	local q = { [LEATHER] = 1000 }
	local s = fresh({}, 0, 0)
	s:In(LEATHER, 2, "skinning", { at = 100, val = pickup(q, LEATHER) })
	s:Money(700, "loot", 650)
	s:Out(LEATHER, 1, "consumed", { at = 700 })
	s:Fold(1000)
	local R = Report.Build(s, env(q, nil, { now = 1000 }))
	eq(R.recent.net, 700 - 950, "Last 10m: [400, 1000]")
	eq(R.net, 700 + 950, "session total")
	eq(Report.Window(R, R.recent.from, R.active).net, R.recent.net, "one window calculation")
end)

test("price issues: distinct items across unpriced, stale and missing-route sets", function()
	local s = fresh({}, 0, 0)
	local stale = function(id)
		return id == STONE and { unit = 1000, ageDays = 9 } or nil
	end
	s:In(STONE, 1, "loot", { at = 1, val = pickup({}, STONE, false, stale) }) -- stale AH quote
	s:In(STONE, 1, "loot", { at = 2, val = pickup({}, STONE) }) -- no AH quote: vendor fallback, AH gap
	s:In(LEATHER, 1, "loot", { at = 3, val = pickup({}, LEATHER) }) -- vendor fallback, AH gap
	s:In(77030, 1, "loot", { at = 4 }) -- unpriced
	s:In(TRASH, 1, "loot", { at = 5, val = pickup({}, TRASH) }) -- vendor trash: no gap
	local R = Report.Build(s, env({}, nil, { now = 60 }))
	local c = R.coverage
	eq(table.concat(c.issues, ","), table.concat({ STONE, LEATHER, 77030 }, ","), "union of distinct item IDs")
	check(c.why[STONE].stale and c.why[STONE].gap and not c.why[STONE].unpriced, "both reasons kept for one item")
	check(c.why[LEATHER].gap and R.byID[LEATHER].contribution == 150, "a known fallback stays a real estimate")
	check(c.why[77030].unpriced and R.byID[77030].contribution == nil, "unpriced stays unpriced")
	check(not c.why[TRASH], "vendor trash is no issue")
	R = Report.Build(fresh(), env({}, nil, { now = 60 }))
	eq(#R.coverage.issues, 0, "no issues")
end)

-- 16. Settings: validated price edits and panel view preference
test("price edits", function()
	local saved = { maxAgeDays = 3 }
	local function propose(draft)
		local p, errs = Store.ProposePrices(saved, draft)
		eq(saved.maxAgeDays, 3, "proposing never mutates")
		return p, errs
	end
	eq(propose({}).maxAgeDays, 3, "unchanged form keeps the age")
	eq(propose({ age = "0" }).maxAgeDays, 0, "zero days allowed")
	eq(propose({ age = "1.5" }).maxAgeDays, 1.5, "fractional days kept")
	for _, bad in ipairs({ "", "x", "-1", "nan", "inf", "1e999" }) do
		local q, errs = propose({ age = bad })
		check(q == nil and errs.age, "invalid age rejected, nothing proposed: " .. bad)
	end
	-- A retired fee draft cannot bring the cut back.
	local p = propose({ fee = "7", feeSource = "user", age = "2" })
	check(p.maxAgeDays == 2 and p.feeBps == nil and p.feeSource == nil, "a fee draft is ignored")
	local s2 = { maxAgeDays = 6 }
	Store.ApplyPrices(s2, propose({ fee = "9" }))
	check(s2.maxAgeDays == 3 and s2.feeBps == nil and s2.feeSource == nil, "applying writes only the age")
end)

test("retired AH cut: saved settings normalize to one policy", function()
	for _, case in ipairs({
		{ name = "fresh install", legacy = 500, legacySource = "assumed" },
		{ name = "old default", settings = { feeBps = 500, feeSource = "assumed", maxAgeDays = 3 }, legacy = 500, legacySource = "assumed" },
		{ name = "custom 10%", settings = { feeBps = 1000, feeSource = "user", maxAgeDays = 2 }, legacy = 1000, legacySource = "user" },
		{ name = "malformed", settings = { feeBps = "x", feeSource = 7, maxAgeDays = 2 }, legacy = 500, legacySource = "assumed" },
		{ name = "fee missing", settings = { maxAgeDays = 2 }, legacy = 500, legacySource = "assumed" },
		{ name = "migrated 10%", settings = { maxAgeDays = 2, legacyFeeBps = 1000, legacyFeeSource = "user" }, legacy = 1000, legacySource = "user" },
		{ name = "migrated, corrupt", settings = { maxAgeDays = 2, legacyFeeBps = -1, legacyFeeSource = "user" }, legacy = 500, legacySource = "assumed" },
	}) do
		local db = Store.Normalize({ settings = case.settings })
		local st = db.settings
		check(st.feeBps == nil and st.feeSource == nil, case.name .. ": no saved cut")
		check(st.legacyFeeBps == case.legacy and st.legacyFeeSource == case.legacySource, case.name .. ": legacy basis " .. tostring(st.legacyFeeBps))
		eq(st.maxAgeDays, case.settings and case.settings.maxAgeDays or 3, case.name .. ": age kept")
		local again = Store.Normalize(db).settings
		check(again.feeBps == nil and again.maxAgeDays == st.maxAgeDays and again.legacyFeeBps == case.legacy, case.name .. ": reload is stable")
	end
	check(Store.DEFAULT_SETTINGS.feeBps == nil and Store.DEFAULT_SETTINGS.feeSource == nil, "defaults hold no cut")
	local future = { schema = 99, settings = { feeBps = 1000, feeSource = "user" } }
	local db, ro = Store.Normalize(future)
	check(ro and db.settings.feeBps == 1000 and db.settings.feeSource == "user", "a newer schema keeps its settings untouched")
end)

test("panel view preference", function()
	eq(Store.Normalize({}).ui.panel.mode, "standard", "default view is Normal (saved as standard)")
	eq(Store.Normalize({ ui = { panel = { mode = "mini" } } }).ui.panel.mode, "mini", "Mini kept")
	eq(Store.Normalize({ ui = { panel = { mode = "huge" } } }).ui.panel.mode, "standard", "invalid view falls back to Normal")
	eq(Store.Normalize({ ui = { panel = { mode = "report" } } }).ui.panel.mode, "standard", "the report is never a saved panel view")
	local future = { schema = Store.SCHEMA + 1, ui = { panel = { mode = "huge" } } }
	local db, ro = Store.Normalize(future)
	check(ro and db.ui.panel.mode == "huge", "a newer schema is left untouched")
end)

test("Mini graph preference: separate from Normal's, closed by default", function()
	local p = Store.Normalize({}).ui.panel
	check(p.miniGraph == false and p.graph == false, "older saves: both graphs closed")
	p = Store.Normalize({ ui = { panel = { graph = true } } }).ui.panel
	check(p.miniGraph == false and p.graph == true, "Normal's open graph does not open Mini's")
	p = Store.Normalize({ ui = { panel = { miniGraph = true } } }).ui.panel
	check(p.miniGraph == true and p.graph == false, "Mini's open graph kept alone")
	p = Store.Normalize({ ui = { panel = { miniGraph = "yes", mini = { w = 240, h = 110 } } } }).ui.panel
	check(p.miniGraph == false and p.mini.w == 240 and p.mini.h == 110, "a malformed value closes it; Mini's body size is separate")
	local again = Store.Normalize(Store.Normalize({ ui = { panel = { miniGraph = true } } }))
	check(again.ui.panel.miniGraph == true, "normalizing again keeps it")
	eq(Store.SIZES.miniGraph, 80, "fixed Mini graph height")
	local future = { schema = Store.SCHEMA + 1, ui = { panel = { miniGraph = "x" } } }
	local fdb, ro = Store.Normalize(future)
	check(ro and fdb.ui.panel.miniGraph == "x", "a newer schema's Mini graph value is left untouched")
end)

test("retired Mini layout preference is cleared", function()
	for _, v in ipairs({ "split", "rows", "huge", 1, true, {} }) do
		local p = Store.Normalize({ ui = { panel = { miniLayout = v, mode = "mini", miniGraph = true, graph = true, window = 600,
			mini = { w = 250, h = 120 }, standard = { w = 400, h = 300 }, graphHeight = 150 } } }).ui.panel
		check(p.miniLayout == nil and p.mode == "mini" and p.miniGraph == true and p.graph == true and p.window == 600
			and p.mini.w == 250 and p.mini.h == 120 and p.standard.w == 400 and p.graphHeight == 150,
			tostring(v) .. " cleared; other panel choices untouched")
	end
	local again = Store.Normalize(Store.Normalize({ ui = { panel = { miniLayout = "rows", mode = "mini" } } }))
	check(again.ui.panel.miniLayout == nil and again.ui.panel.mode == "mini", "normalizing again is stable")
	local future = { schema = Store.SCHEMA + 1, ui = { panel = { miniLayout = "x", mode = "huge" } } }
	local fdb, ro = Store.Normalize(future)
	check(ro and fdb.ui.panel.miniLayout == "x" and fdb.ui.panel.mode == "huge" and fdb.schema == Store.SCHEMA + 1, "a newer schema's layout is left untouched")
end)

test("window size preferences", function()
	local db = Store.Normalize({})
	local p = db.ui.panel
	check(p.mini.w == 232 and p.mini.h == 100 and p.standard.w == 300 and p.standard.h == 202 and p.graphHeight == 150
		and db.ui.size.w == 760 and db.ui.size.h == 560, "older saves get each view's default size")
	local inf, nan = math.huge, 0 / 0
	db = Store.Normalize({ ui = { point = { "CENTER", "CENTER", 5, 6 }, section = "items", size = { w = 900, h = nan },
		panel = { mode = "mini", window = 60, graph = true, point = { "TOPLEFT", "BOTTOMLEFT", 1, 2 },
			mini = { w = 300, h = 120 }, standard = { w = "wide", h = -inf }, graphHeight = 1e9 } } })
	p = db.ui.panel
	check(p.mini.w == 300 and p.mini.h == 120, "valid Mini size kept")
	check(p.standard.w == 300 and p.standard.h == 202, "malformed and infinite Normal size restored to defaults")
	check(p.graphHeight == Store.MAX_SIZE, "oversized graph height capped")
	check(db.ui.size.w == 900 and db.ui.size.h == 560, "report width kept, NaN height restored")
	check(p.mode == "mini" and p.window == 60 and p.graph == true and p.point[3] == 1 and db.ui.point[1] == "CENTER" and db.ui.section == "items",
		"other preferences kept")
	db = Store.Normalize({ ui = { size = "big", panel = { mini = { w = 10, h = 20 }, standard = 5, graphHeight = 40 } } })
	check(db.ui.size.w == 760 and db.ui.panel.mini.w == 232 and db.ui.panel.mini.h == 100 and db.ui.panel.standard.h == 202
		and db.ui.panel.graphHeight == 150, "sizes below the minimum and non-tables restored")
	local again = Store.Normalize(db)
	check(again.ui.panel.mini.w == 232 and again.ui.size.h == 560, "normalizing again changes nothing")
	local future = { schema = Store.SCHEMA + 1, ui = { size = { w = "x" }, panel = { mini = 3 } } }
	local fdb, ro = Store.Normalize(future)
	check(ro and fdb.ui.size.w == "x" and fdb.ui.panel.mini == 3 and fdb.ui.panel.standard == nil, "a newer schema's sizes are left untouched")
end)

------------------------------------------------------------------------------
-- 17. Profession leveling flows: AH, mail, vendors, crafting and DE
------------------------------------------------------------------------------

-- Every expected figure below is worked out by hand from the stated captured
-- values (copper), never read back from the helpers under test.
local ROBE = 10050
INFO[ROBE] = { name = "Mageweave Robe", quality = 2, stackSize = 1, sellPrice = 800000, classID = 4, subclassID = 1, itemLevel = 40, equipLoc = "INVTYPE_ROBE" }
local G = 10000 -- one gold

-- A captured acquisition value: best route already chosen at pickup.
local function V(unit)
	return { best = true, route = "AH", unit = unit, st = "ok" }
end
-- Observer valuer returning fixed captured unit values per item.
local function fixed(units)
	return function(id)
		return units[id] and V(units[id]) or nil
	end
end
local function byName(name, s)
	for id in pairs(s.items) do
		if INFO[id] and INFO[id].name == name then
			return id
		end
	end
end
local function build(s, t)
	return Report.Build(s, env({}, nil, { now = t or 600 }))
end
-- Inventory identity for every item: opening + paused + in - out = observed.
local function identity(s, counts, label)
	for id in pairs(s.items) do
		eq(s:Expected(id), counts[id] or 0, label .. ": balance of " .. id)
	end
end

test("spec example: buy mats on the AH, craft, vendor the result", function()
	local s, o = fresh({}, 500 * G, 0)
	o.valuer = fixed({ [CLOTH] = 5 * G, [ROBE] = 125 * G })
	-- 1. Buy 20 cloth for 100g: the wallet change only; the mats are in the mail.
	eq(o:BookMoney(s, -100 * G, 10, { auction = true, buyAt = 9, buy = { itemID = CLOTH, qty = 20 } }), "ah-purchase", "AH debit after a confirmed buy call")
	local R = build(s)
	eq(R.wallet.change, -100 * G, "stage 1 wallet")
	eq(R.net, -100 * G, "paid, not yet collected: nothing to value yet")
	eq(R.ah.pendingBuys, 1, "one purchase awaiting the mailbox")
	-- Collect the buyer invoice's attachment: an in-session AH purchase, valued 100g.
	o:MailTake({ kind = "buyer", paid = 100 * G, count = 20, name = "Mageweave", items = { [CLOTH] = 20 } }, 20)
	settle(o, s, { [CLOTH] = 20 }, 21, { mail = true })
	eq(s.items[CLOTH].inBy["ah-purchase"], 20, "delivery is an AH purchase, not mail")
	R = build(s)
	eq(R.wallet.change, -100 * G, "collection moves no cash")
	eq(R.net, 0, "cash swapped for an asset of the same captured value")
	eq(R.ah.pendingBuys, 0, "purchase delivered")
	eq(R.wallet.spent, 100 * G, "cash spent stays visible")
	-- 2. Craft: 20 cloth in, one robe (125g) out.
	o:CastSucceeded("craft", 40, { profession = "Tailoring" })
	o:Receipt(s, { itemID = ROBE, qty = 1, link = "item:" .. ROBE, kind = "created", identity = "loot:c1" }, 41, {})
	settle(o, s, { [ROBE] = 1 }, 41, {})
	eq(s.items[CLOTH].outBy["craft-input"], 20, "inputs consumed once")
	R = build(s)
	eq(R.wallet.change, -100 * G, "stage 2 wallet")
	eq(R.net, 25 * G, "after output: -100 cash + 125 robe; the mats are not charged again")
	eq(R.byID[ROBE].inBy.crafting, 1, "robe is a crafting output")
	-- 3. Vendor the robe for 80g.
	eq(o:BookMoney(s, 80 * G, 60, { merchant = true }), "vendor-sale", "vendor cash")
	settle(o, s, {}, 61, { merchant = true })
	R = build(s)
	eq(R.wallet.change, -20 * G, "stage 3 wallet")
	eq(R.net, -20 * G, "after sale: actual cash only, the robe's 125g estimate is gone")
	eq(R.recent.net, R.net, "last 10 minutes use the same accounting")
	identity(s, {}, "spec example")
	checkReplay(s, "spec example")
end)

test("AH green -> collect -> disenchant -> keep or sell the materials", function()
	local s, o = fresh({}, 100 * G, 0)
	o.valuer = fixed({ [SWORD] = 6 * G, [SHARD] = 4 * G })
	o:BookMoney(s, -5 * G, 10, { auction = true, buyAt = 9, buy = {} }) -- item bid: no item named
	o:MailTake({ kind = "buyer", paid = 5 * G, count = 1, name = "Green Sword", items = { [SWORD] = 1 }, sentAt = 15 }, 20)
	settle(o, s, { [SWORD] = 1 }, 21, { mail = true })
	eq(s.items[SWORD].inBy["ah-purchase"], 1, "bought gear arrives as an AH purchase")
	eq(build(s).net, 1 * G, "-5g cash +6g captured value")
	disenchant(o, s, SWORD, 30, { [SHARD] = 2 }, "de")
	settle(o, s, { [SHARD] = 2 }, 33, {})
	eq(s.items[SWORD].outBy["de-input"], 1, "the green is the DE input once")
	local R = build(s)
	eq(R.net, -5 * G + 8 * G, "the sword's value is replaced by the shards (2 x 4g), never both")
	eq(R.byID[SHARD].inBy.disenchant, 2, "shards come from disenchanting")
	check(R.byID[SHARD].acquiredQty == 2 and R.byID[SWORD].acquiredQty == 0, "bought gear is not a farmed yield; DE output is")
	-- Sell one shard to a vendor for 1g, keep the other.
	o:BookMoney(s, 1 * G, 50, { merchant = true })
	settle(o, s, { [SHARD] = 1 }, 51, { merchant = true })
	R = build(s)
	eq(R.wallet.change, -4 * G, "wallet: -5 + 1")
	eq(R.net, -4 * G + 4 * G, "one shard kept at 4g; the sold one is its cash")
	checkReplay(s, "AH green DE")
end)

test("mixed lots and overlapping crafts: each copy charged at its own value once", function()
	local s, o = fresh({ [CLOTH] = 4 }, 50 * G, 0)
	o.valuer = fixed({ [CLOTH] = 1 * G, [ROBE] = 30 * G })
	-- 4 opening cloth, 6 looted (1g), 10 bought from a vendor for 20g (valued 1g each).
	o:Receipt(s, { itemID = CLOTH, qty = 6, link = "item:" .. CLOTH, kind = "loot", identity = "loot:l1" }, 5, {})
	o:BookMoney(s, -20 * G, 10, { merchant = true })
	settle(o, s, { [CLOTH] = 20 }, 11, { merchant = true })
	eq(s.items[CLOTH].inBy.purchase, 10, "vendor purchase delivered to the bags")
	-- Two crafts of 8 cloth each; one robe each.
	for i, t in ipairs({ 30, 40 }) do
		o:CastSucceeded("craft", t, { profession = "Tailoring" })
		o:Receipt(s, { itemID = ROBE, qty = 1, link = "item:" .. ROBE, kind = "created", identity = "loot:r" .. i }, t + 1, {})
		settle(o, s, { [CLOTH] = 20 - 8 * i, [ROBE] = i }, t + 1, {})
	end
	-- Opening cloth (4) is valued as it leaves: the craft drew the 16 gained copies first.
	local R = build(s)
	eq(s.items[CLOTH].outBy["craft-input"], 16, "16 inputs")
	eq(R.byID[CLOTH].contribution, 0, "16 gained copies used: 6 looted + 10 bought net to zero")
	eq(R.net, -20 * G + 6 * G + 60 * G - 6 * G, "cash -20, loot +6, robes +60, the looted cloth used -6 (the bought cloth nets against its own value)")
	identity(s, { [CLOTH] = 4, [ROBE] = 2 }, "mixed lots")
	checkReplay(s, "mixed lots")
end)

test("AH post, deposit, pending listing, collected sale and returned listing", function()
	local s, o = fresh({}, 10 * G, 0)
	o.valuer = fixed({ [LEATHER] = 950 })
	o.resolveName = byName
	for i = 1, 10 do
		o:Receipt(s, { itemID = LEATHER, qty = 1, link = "item:" .. LEATHER, kind = "loot", identity = "loot:k" .. i }, i, {})
	end
	eq(build(s).net, 9500, "ten farmed leather at 950")
	-- Post 6 and 4 at the AH at 1000 each: deposits are a cost, the listed
	-- copies stay owned.
	s:AuctionPosted({ itemID = LEATHER, qty = 6, unit = 1000 }, 20)
	eq(o:BookMoney(s, -120, 20, { auction = true, postAt = 20 }), "ah-deposit", "first deposit")
	s:AuctionPosted({ itemID = LEATHER, qty = 4, unit = 1000 }, 22)
	eq(o:BookMoney(s, -80, 22, { auction = true, postAt = 22 }), "ah-deposit", "second deposit")
	settle(o, s, {}, 23, { auction = true })
	eq(s.items[LEATHER].outBy["ah-post"], 10, "ten copies left the bags to the AH")
	eq(s:Listed(LEATHER), 10, "ten listed")
	local R = build(s)
	eq(R.net, 9500 - 200, "posting is not a sale and not a loss; only the deposits cost")
	eq(R.byID[LEATHER].used, 0, "listing is not use")
	-- Viewing the mailbox and a take that never pays books nothing.
	o:MailTake({ kind = "seller", money = 5820, gross = 6000, count = 6, name = "Thick Leather" }, 100)
	eq(build(s).net, 9300, "an invoice in the inbox is not cash")
	-- The 6 sell for 6000: the invoice pays 5700 after the 5% cut plus the 120 deposit back.
	eq(o:BookMoney(s, 5820, 101, { mail = true }), "ah-sale", "collected sale proceeds")
	eq(s:Listed(LEATHER), 4, "four still listed")
	eq(s.items[LEATHER].ahSold, 6, "six sold")
	R = build(s)
	eq(R.wallet.change, -200 + 5820, "actual cash")
	eq(R.net, -200 + 5820 + 4 * 950, "six copies replaced by their actual proceeds once; no second AH cut")
	-- The other 4 expire and return by mail: restored to their lots, no new earnings.
	o:MailTake({ kind = "return", items = { [LEATHER] = 4 } }, 200)
	settle(o, s, { [LEATHER] = 4 }, 201, { mail = true })
	eq(s.items[LEATHER].inBy["ah-return"], 4, "returned copies visible as a return")
	eq(s:Listed(LEATHER), 0, "nothing listed")
	R = build(s)
	eq(R.net, -200 + 5820 + 4 * 950, "a return creates no value; the lost deposit stays a cost")
	check(s.ahListings[2].left == 0, "the returned listing is closed: no later invoice can settle it")
	eq(R.byID[LEATHER].acquiredQty, 10, "farmed yield unchanged by the round trip")
	-- Vendor the returned 4 for 150 each: drawn from the original farmed lots.
	o:BookMoney(s, 600, 300, { merchant = true })
	settle(o, s, {}, 301, { merchant = true })
	R = build(s)
	eq(R.net, -200 + 5820 + 600, "everything sold: actual cash only")
	eq(R.recent.net, R.net, "recent pace agrees")
	identity(s, {}, "post and sale")
	checkReplay(s, "post and sale")
end)

test("AH sale and refund cash for activity outside recording is not earnings", function()
	local s, o = fresh({}, 0, 0)
	o.resolveName = byName
	o.valuer = fixed({ [LEATHER] = 950 })
	-- Proceeds for a listing posted before Start: owned stock turned into cash.
	o:MailTake({ kind = "seller", money = 5000, count = 5, name = "Thick Leather" }, 10)
	eq(o:BookMoney(s, 5000, 11, { mail = true }), "ah-prior", "unlinked proceeds")
	-- Two looted and listed this run at 1000 each.
	o:Receipt(s, { itemID = LEATHER, qty = 2, link = "item:" .. LEATHER, kind = "loot", identity = "loot:p" }, 20, {})
	s:AuctionPosted({ itemID = LEATHER, qty = 2, unit = 1000 }, 21)
	settle(o, s, {}, 21, { auction = true })
	-- An invoice for 4 cannot come from that listing of 2: excluded, still listed.
	o:MailTake({ kind = "seller", money = 3800, gross = 4000, count = 4, name = "Thick Leather" }, 30)
	eq(o:BookMoney(s, 3800, 31, { mail = true }), "ah-prior", "more copies sold than listed this run")
	eq(s:Listed(LEATHER), 2, "this run's listing stays open")
	-- A same-name invoice at another price is not this listing either.
	o:MailTake({ kind = "seller", money = 1425, gross = 1500, count = 2, name = "Thick Leather" }, 32)
	eq(o:BookMoney(s, 1425, 33, { mail = true }), "ah-prior", "price does not fit the listing")
	-- The real sale of the two: 2000 gross, 1900 after the cut.
	o:MailTake({ kind = "seller", money = 1900, gross = 2000, count = 2, name = "Thick Leather" }, 34)
	eq(o:BookMoney(s, 1900, 35, { mail = true }), "ah-sale", "the listing's own sale")
	local R = build(s)
	eq(s.money.inBy["ah-sale"], 1900, "linked cash")
	eq(s.money.inBy["ah-prior"], 5000 + 3800 + 1425, "unsupported proceeds excluded")
	eq(R.net, 1900, "two farmed copies sold for their proceeds; nothing else counts")
	-- An outbid refund for a bid made before Start.
	o:MailTake({ kind = "refund", money = 700 }, 40)
	eq(o:BookMoney(s, 700, 41, { mail = true }), "ah-prior", "refund of an unrecorded bid is excluded")
	-- A bid placed and refunded while recording nets to zero.
	o:BookMoney(s, -900, 50, { auction = true, buyAt = 50, buy = {} })
	o:MailTake({ kind = "refund", money = 900, sentAt = 55 }, 60)
	eq(o:BookMoney(s, 900, 61, { mail = true }), "ah-refund", "outbid refund sent after the bid")
	R = build(s)
	eq(R.net, 1900, "bid and refund cancel")
	eq(R.ah.pendingBuys, 0, "refunded bid no longer pending")
	eq(R.ah.prior, 5000 + 3800 + 1425 + 700, "excluded owned-stock cash reported")
	checkReplay(s, "prior AH cash")
end)

test("ordinary mail, identical invoices, repeated takes and bought-before-Start deliveries", function()
	local s, o = fresh({}, 50 * G, 0)
	o.valuer = fixed({ [ORE] = 200 })
	-- Two identical purchases of 10 ore for 2000 each, then three identical buyer mails.
	o:BookMoney(s, -2000, 10, { auction = true, buyAt = 10, buy = { itemID = ORE, qty = 10 } })
	o:BookMoney(s, -2000, 12, { auction = true, buyAt = 12, buy = { itemID = ORE, qty = 10 } })
	local function invoice(t)
		o:MailTake({ kind = "buyer", paid = 2000, count = 10, name = "Iron Ore", items = { [ORE] = 10 }, sentAt = t - 5 }, t)
	end
	invoice(20)
	invoice(20) -- the same row clicked twice: one delivery follows
	settle(o, s, { [ORE] = 10 }, 21, { mail = true })
	invoice(30)
	settle(o, s, { [ORE] = 20 }, 31, { mail = true })
	invoice(40) -- a third identical mail: no debit left to match
	settle(o, s, { [ORE] = 30 }, 41, { mail = true })
	local it = s.items[ORE]
	eq(it.inBy["ah-purchase"], 20, "two deliveries pair with the two recorded debits")
	eq(it.inBy["ah-owned"], 10, "the third is owned stock, not a purchase or free loot")
	local R = build(s)
	eq(R.net, -4000 + 20 * 200, "no acquisition cost or income invented for the earlier purchase")
	eq(R.byID[ORE].acquiredQty, 0, "purchases are not farmed yields")
	-- Using the owned delivery is a resource cost, like opening stock.
	o:ExpectOut(ORE, 10, "consumed", 50, nil, nil, { confirmed = true })
	settle(o, s, { [ORE] = 20 }, 51, {})
	-- Personal mail: money and items are transfers.
	o:MailTake({ kind = "mail", money = 300, items = { [HERB] = 2 } }, 60)
	eq(o:BookMoney(s, 300, 61, { mail = true }), "mail", "personal mail cash is a transfer")
	settle(o, s, { [ORE] = 20, [HERB] = 2 }, 62, { mail = true })
	eq(s.items[HERB].inBy.mail, 2, "personal mail item")
	eq(o:BookMoney(s, 450, 63, { mail = true }), "mail-unresolved", "mailbox cash without a take is unresolved, not a transfer")
	R = build(s)
	eq(R.wallet.transfers, 750, "mail and unresolved mailbox cash excluded")
	eq(R.ah.unresolvedMail, 450, "and the unresolved part reported")
	eq(R.net, -4000 + 20 * 200 - 10 * 200, "only the used owned ore costs; mail neither earns nor costs")
	identity(s, { [ORE] = 20, [HERB] = 2 }, "mail kinds")
	checkReplay(s, "mail kinds")
end)

test("AH debit and delivery across pause and Stop", function()
	local s, o = fresh({}, 10 * G, 0)
	o.valuer = fixed({ [ORE] = 200 })
	o:BookMoney(s, -2000, 10, { auction = true, buyAt = 10, buy = { itemID = ORE, qty = 10 } })
	s:Pause(20)
	o:Reset()
	-- Delivered while paused: rebased, not a flow.
	s:Resume(100, { [ORE] = 10 }, 10 * G - 2000)
	local R = build(s, 200)
	eq(s.items[ORE].paused, 10, "delivery while paused is outside the run")
	eq(R.net, -2000, "the paid cash stays; no value invented for the pause")
	eq(R.ah.pendingBuys, 1, "the boundary is visible as an uncollected purchase")
	s:Stop(300, { [ORE] = 10 }, 10 * G - 2000)
	local frozen = build(s, 300).net
	o:MailTake({ kind = "buyer", paid = 2000, count = 10, name = "Iron Ore", items = { [ORE] = 10 } }, 400)
	eq(o:BookMoney(s, 5, 401, { mail = true }), nil, "nothing books after Stop")
	eq(build(s, 500).net, frozen, "the stopped report is not rewritten")
end)

test("COD purchase, direct AH delivery and late wallet change after a window closes", function()
	local s, o = fresh({}, 10 * G, 0)
	o.valuer = fixed({ [ORE] = 200, [GEM] = 5000 })
	o:MailTake({ kind = "cod", cod = 1500, items = { [ORE] = 5 } }, 10)
	eq(o:BookMoney(s, -1500, 11, { mail = true }), "cod", "COD payment")
	settle(o, s, { [ORE] = 5 }, 12, { mail = true })
	eq(s.items[ORE].inBy.cod, 5, "COD item is a purchase")
	eq(build(s).net, -1500 + 1000, "cash for an asset")
	-- A client that puts AH purchases straight into the bags.
	o:BookMoney(s, -4000, 20, { auction = true, buyAt = 20, buy = { itemID = GEM, qty = 1 } })
	settle(o, s, { [ORE] = 5, [GEM] = 1 }, 21, { auction = true })
	eq(s.items[GEM].inBy["ah-purchase"], 1, "direct delivery pairs with its debit")
	-- Late wallet change just after the vendor closed.
	eq(o:ClassifyMoney(300, 31, { closedAt = { merchant = 30 } }), "vendor-sale", "vendor cash just after closing")
	eq(o:ClassifyMoney(300, 40, { closedAt = { merchant = 30 } }), "unclassified", "not long after")
	eq(o:ClassifyMoney(-50, 31, { mail = true, closedAt = { merchant = 30 } }), "mail-unresolved", "an open window wins over a closed one")
	-- An unidentified AH debit (no hook seen) is still a cost and may pair later.
	eq(o:BookMoney(s, -700, 50, { auction = true }), "auction", "unidentified AH debit")
	eq(#s.ahBuys, 1, "kept as a possible purchase")
	checkReplay(s, "COD and direct")
end)

test("opening stock used: valued when it leaves, never repriced; failed crafts cost nothing", function()
	local s, o = fresh({ [CLOTH] = 10, [HERB] = 3 }, 0, 0)
	o.valuer = fixed({ [CLOTH] = 100 })
	o:CastSucceeded("craft", 10, { profession = "Tailoring" })
	-- The bag drop is seen inside the craft window but settles after it.
	o:Reconcile(s, { [CLOTH] = 4, [HERB] = 3 }, 14, {})
	o:Reconcile(s, { [CLOTH] = 4, [HERB] = 3 }, 17, {})
	eq(s.items[CLOTH].outBy["craft-input"], 6, "witnessed craft input after the window")
	local R1 = Report.Build(s, env({ [CLOTH] = 50 }, nil, { now = 60 }))
	local R2 = Report.Build(s, env({ [CLOTH] = 99999 }, nil, { now = 60 }))
	eq(R1.byID[CLOTH].contribution, -600, "valued at the 100 captured when it left")
	eq(R2.byID[CLOTH].contribution, -600, "a later quote does not reprice it")
	-- A failed craft or a use that never happened changes nothing.
	o:CastSucceeded("craft", 30, {})
	o:CastFailed("craft")
	o:ExpectOut(HERB, 1, "consumed", 30, nil, 3, {})
	settle(o, s, { [CLOTH] = 4, [HERB] = 3 }, 40, {})
	eq(s:Expected(HERB), 3, "no herb booked out")
	eq(build(s).net, -600, "no loss for the failed attempts")
	-- An old run's draw without a captured value still follows the env quote.
	local old = fresh({ [CLOTH] = 2 }, 0, 0)
	old:Out(CLOTH, 2, "consumed", { at = 5 })
	eq(Report.Build(old, env({ [CLOTH] = 1000 }, nil, { now = 60 })).byID[CLOTH].contribution, -2 * 950, "uncaptured draws keep their original semantics")
	checkReplay(s, "opening captured")
end)

------------------------------------------------------------------------------
-- 18. Review: delayed deliveries, combined collections, matching evidence
------------------------------------------------------------------------------

test("mail items arriving after the mailbox closed keep their mail evidence", function()
	local s, o = fresh({}, 10 * G, 0)
	o.valuer = fixed({ [ORE] = 200, [LEATHER] = 950 })
	-- Bought before Start (no debit): taken, mailbox closed, bags update later.
	o:MailTake({ kind = "buyer", paid = 3000, count = 10, name = "Iron Ore", items = { [ORE] = 10 }, sentAt = -86400 }, 10)
	settle(o, s, { [ORE] = 10 }, 14, { closedAt = { mail = 11 } })
	eq(s.items[ORE].inBy["ah-owned"], 10, "late delivery is still the AH delivery, not Unknown source")
	eq(s.items[ORE].inBy.unknown, nil, "nothing under Unknown source")
	eq(build(s).net, 0, "an earlier purchase adds no earnings")
	-- A receipt line after the mailbox closed: same evidence.
	o:MailTake({ kind = "mail", items = { [LEATHER] = 2 } }, 20)
	o:Receipt(s, { itemID = LEATHER, qty = 2, link = "item:" .. LEATHER, kind = "pushed", identity = "loot:m1" }, 25, {})
	eq(s.items[LEATHER].inBy.mail, 2, "late personal mail receipt stays a transfer")
	-- Once the take has expired the item is unexplained again, as before.
	o:MailTake({ kind = "mail", items = { [HERB] = 1 } }, 30)
	settle(o, s, { [ORE] = 10, [LEATHER] = 2, [HERB] = 1 }, 30 + Observer.MAIL_TAKE_TTL + 1, {})
	eq(s.items[HERB].inBy.unknown, 1, "an expired take explains nothing")
	eq(build(s).net, INFO[HERB].sellPrice, "only the unexplained herb is valued (vendor 50)")
	checkReplay(s, "late mail")
end)

test("several collections in one wallet update, in either order, without duplicates", function()
	local s, o = fresh({}, 0, 0)
	o.valuer = fixed({ [LEATHER] = 950 })
	o.resolveName = byName
	o:Receipt(s, { itemID = LEATHER, qty = 3, link = "item:" .. LEATHER, kind = "loot", identity = "loot:c" }, 1, {})
	s:AuctionPosted({ itemID = LEATHER, qty = 1, unit = 100 }, 5)
	s:AuctionPosted({ itemID = LEATHER, qty = 2, unit = 100 }, 6)
	settle(o, s, {}, 6, { auction = true })
	-- Two sales collected (95 and 190 after the cut), one 285 wallet update.
	o:MailTake({ kind = "seller", money = 95, gross = 100, count = 1, name = "Thick Leather" }, 50)
	o:MailTake({ kind = "seller", money = 190, gross = 200, count = 2, name = "Thick Leather" }, 51)
	eq(o:BookMoney(s, 285, 52, { mail = true }), "ah-sale", "one update settles both collections")
	eq(s.money.inBy["ah-sale"], 285, "cash booked once")
	eq(s.money.inBy.mail, nil, "no neutral mail left over")
	eq(s:Listed(LEATHER), 0, "both listings settled")
	eq(build(s).net, 285, "three copies replaced by their proceeds")
	-- Identical collections: two mails of 50 each, updates arriving after the mailbox closed.
	local s2, o2 = fresh({}, 0, 0)
	o2.valuer, o2.resolveName = fixed({ [LEATHER] = 950 }), byName
	o2:Receipt(s2, { itemID = LEATHER, qty = 2, link = "item:" .. LEATHER, kind = "loot", identity = "loot:d" }, 1, {})
	s2:AuctionPosted({ itemID = LEATHER, qty = 1, unit = 50 }, 5)
	s2:AuctionPosted({ itemID = LEATHER, qty = 1, unit = 50 }, 5)
	settle(o2, s2, {}, 6, { auction = true })
	for _, t in ipairs({ 50, 51 }) do
		o2:MailTake({ kind = "seller", money = 50, gross = 50, count = 1, name = "Thick Leather" }, t)
	end
	eq(o2:BookMoney(s2, 50, 52, { closedAt = { mail = 51 } }), "ah-sale", "first of two identical collections")
	eq(o2:BookMoney(s2, 50, 60, {}), "ah-sale", "the second arrives later, mailbox closed")
	eq(s2.money.inBy["ah-sale"], 100, "each identical collection counted once")
	eq(o2:BookMoney(s2, 50, 61, {}), "unclassified", "a third equal amount has no take left")
	eq(s2:Listed(LEATHER), 0, "both settled")
	-- A personal mail and a sale combined: each keeps its own category.
	local s3, o3 = fresh({}, 0, 0)
	o3.valuer, o3.resolveName = fixed({ [LEATHER] = 950 }), byName
	o3:Receipt(s3, { itemID = LEATHER, qty = 1, link = "item:" .. LEATHER, kind = "loot", identity = "loot:e" }, 1, {})
	s3:AuctionPosted({ itemID = LEATHER, qty = 1, unit = 400 }, 5)
	settle(o3, s3, {}, 6, { auction = true })
	o3:MailTake({ kind = "mail", money = 1000 }, 50)
	o3:MailTake({ kind = "seller", money = 380, gross = 400, count = 1, name = "Thick Leather" }, 51)
	o3:BookMoney(s3, 1380, 52, { mail = true })
	check(s3.money.inBy.mail == 1000 and s3.money.inBy["ah-sale"] == 380, "combined update split by take")
	eq(build(s3).net, 380, "only the sale earns")
	checkReplay(s, "combined")
	checkReplay(s2, "identical")
	checkReplay(s3, "mixed combined")
end)

test("old mail with an equal amount or the same item name is not this session's transaction", function()
	local s, o = fresh({}, 50 * G, 1000000)
	o.valuer = fixed({ [ORE] = 200, [LEATHER] = 950 })
	o.resolveName = byName
	-- A bid this session (no item known) for 2000, and an older mail for 2000.
	o:BookMoney(s, -2000, 1000010, { auction = true, buyAt = 1000010, buy = {} })
	o:MailTake({ kind = "buyer", paid = 2000, count = 10, name = "Iron Ore", items = { [ORE] = 10 }, sentAt = 1000010 - 2 * 86400 }, 1000020)
	settle(o, s, { [ORE] = 10 }, 1000021, { mail = true })
	eq(s.items[ORE].inBy["ah-owned"], 10, "older mail is owned stock, not the new bid's delivery")
	eq(#s.ahBuys, 1, "the bid stays an explicit unmatched payment")
	eq(build(s, 1000100).ah.pendingBuys, 1, "and the report says so")
	-- Same amount, no sent-time and no item on either side: unresolved too.
	o:MailTake({ kind = "buyer", paid = 2000, count = 10, name = "Iron Ore", items = { [ORE] = 10 } }, 1000030)
	settle(o, s, { [ORE] = 20 }, 1000031, { mail = true })
	eq(s.items[ORE].inBy["ah-owned"], 20, "an equal amount alone is no identity")
	eq(#s.ahBuys, 1, "still unmatched")
	-- The real delivery, sent after the bid, pairs.
	o:MailTake({ kind = "buyer", paid = 2000, count = 10, name = "Iron Ore", items = { [ORE] = 10 }, sentAt = 1000012 }, 1000040)
	settle(o, s, { [ORE] = 30 }, 1000041, { mail = true })
	eq(s.items[ORE].inBy["ah-purchase"], 10, "mail sent after the debit is its delivery")
	eq(#s.ahBuys, 0, "matched once")
	-- A sale invoice for a listing older than this session's, same item and price.
	o:Receipt(s, { itemID = LEATHER, qty = 1, link = "item:" .. LEATHER, kind = "loot", identity = "loot:o" }, 1000050, {})
	s:AuctionPosted({ itemID = LEATHER, qty = 1, unit = 500 }, 1000060)
	settle(o, s, { [ORE] = 30 }, 1000061, { auction = true })
	o:MailTake({ kind = "seller", money = 475, gross = 500, count = 1, name = "Thick Leather", sentAt = 1000060 - 86400 }, 1000070)
	eq(o:BookMoney(s, 475, 1000071, { mail = true }), "ah-prior", "a sale mailed before this listing existed is not its sale")
	eq(s:Listed(LEATHER), 1, "listing stays open")
	-- A listing recorded without a price needs the mail's age.
	s:AuctionPosted({ itemID = LEATHER, qty = 1 }, 1000080)
	s.ahListings[1].left = 0
	o:MailTake({ kind = "seller", money = 600, gross = 640, count = 1, name = "Thick Leather" }, 1000090)
	eq(o:BookMoney(s, 600, 1000091, { mail = true }), "ah-prior", "no price and no age: unresolved")
	o:MailTake({ kind = "seller", money = 600, gross = 640, count = 1, name = "Thick Leather", sentAt = 1000085 }, 1000092)
	eq(o:BookMoney(s, 600, 1000093, { mail = true }), "ah-sale", "mail sent after the listing settles it")
	eq(s:Listed(LEATHER), 0, "settled once")
	checkReplay(s, "matching evidence")
end)

------------------------------------------------------------------------------
-- 19. Second review: no timing-only identity, uncertain dates, bulk mail
------------------------------------------------------------------------------

test("a direct AH delivery needs the debit's item; timing alone matches nothing", function()
	local s, o = fresh({}, 10 * G, 0)
	o.valuer = fixed({ [GEM] = 5000, [ORE] = 200 })
	o:BookMoney(s, -4000, 20, { auction = true, buyAt = 20, buy = {} }) -- item unknown
	settle(o, s, { [GEM] = 1 }, 21, { auction = true })
	eq(s.items[GEM].inBy["ah-owned"], 1, "an untyped debit seconds earlier is not this item's payment")
	eq(#s.ahBuys, 1, "the debit stays unmatched and reported")
	eq(build(s).net, -4000, "no value invented for the unmatched pair")
	-- A debit naming another item does not match either.
	o:BookMoney(s, -1000, 30, { auction = true, buyAt = 30, buy = { itemID = ORE, qty = 5 } })
	settle(o, s, { [GEM] = 2 }, 31, { auction = true })
	eq(s.items[GEM].inBy["ah-owned"], 2, "item mismatch stays unmatched")
	eq(#s.ahBuys, 2, "both debits still open")
	checkReplay(s, "direct delivery")
end)

test("mail dated even slightly before the payment or listing stays unresolved", function()
	local s, o = fresh({}, 10 * G, 0)
	o.valuer = fixed({ [ORE] = 200, [LEATHER] = 950 })
	o.resolveName = byName
	o:BookMoney(s, -2000, 1000, { auction = true, buyAt = 1000, buy = {} })
	o:MailTake({ kind = "buyer", paid = 2000, count = 10, name = "Iron Ore", items = { [ORE] = 10 }, sentAt = 1000 - 600 }, 1010)
	settle(o, s, { [ORE] = 10 }, 1011, { mail = true })
	eq(s.items[ORE].inBy["ah-owned"], 10, "a mail 10 minutes older than the bid is not its delivery")
	eq(#s.ahBuys, 1, "bid unmatched")
	o:MailTake({ kind = "refund", money = 2000, sentAt = 999 }, 1020)
	eq(o:BookMoney(s, 2000, 1021, { mail = true }), "ah-prior", "a refund mailed a second before the bid is not its refund")
	-- Listing without a price: a sale mailed 10 minutes before it is not its sale.
	o:Receipt(s, { itemID = LEATHER, qty = 1, link = "item:" .. LEATHER, kind = "loot", identity = "loot:x" }, 1030, {})
	s:AuctionPosted({ itemID = LEATHER, qty = 1 }, 1040)
	settle(o, s, { [ORE] = 10 }, 1041, { auction = true })
	o:MailTake({ kind = "seller", money = 900, gross = 950, count = 1, name = "Thick Leather", sentAt = 1040 - 600 }, 1050)
	eq(o:BookMoney(s, 900, 1051, { mail = true }), "ah-prior", "older sale mail does not settle the newer listing")
	eq(s:Listed(LEATHER), 1, "listing stays open")
	-- The same with a price that fits is still ruled out by the older date.
	s:AuctionPosted({ itemID = LEATHER, qty = 1, unit = 950 }, 1060)
	o:MailTake({ kind = "seller", money = 900, gross = 950, count = 1, name = "Thick Leather", sentAt = 1035 }, 1070)
	eq(o:BookMoney(s, 900, 1071, { mail = true }), "ah-prior", "a fitting price cannot override an older mail")
	eq(s:Listed(LEATHER), 1, "still listed")
	checkReplay(s, "uncertain dates")
end)

test("bulk collections: thirteen or more sales in one wallet update", function()
	local s, o = fresh({}, 0, 0)
	o.valuer = fixed({ [LEATHER] = 90 })
	o.resolveName = byName
	o:Receipt(s, { itemID = LEATHER, qty = 20, link = "item:" .. LEATHER, kind = "loot", identity = "loot:b" }, 1, {})
	for i = 1, 20 do
		s:AuctionPosted({ itemID = LEATHER, qty = 1, unit = 100 }, 2)
	end
	settle(o, s, {}, 3, { auction = true })
	for i = 1, 13 do
		o:MailTake({ kind = "seller", money = 100, gross = 100, count = 1, name = "Thick Leather" }, 10 + i)
	end
	eq(o:BookMoney(s, 1300, 30, { mail = true }), "ah-sale", "13 collections in one update")
	eq(s.money.inBy["ah-sale"], 1300, "all sale income booked once")
	eq(s.money.inBy["mail-unresolved"], nil, "nothing left unresolved")
	eq(s:Listed(LEATHER), 7, "13 copies settled")
	-- Twenty more, collected as two updates of 700 and 1300 (also personal mail between).
	for i = 1, 7 do
		o:MailTake({ kind = "seller", money = 100, gross = 100, count = 1, name = "Thick Leather" }, 40 + i)
	end
	o:MailTake({ kind = "mail", money = 5 }, 48)
	eq(o:BookMoney(s, 705, 49, { mail = true }), "mail", "a run including personal mail keeps each category")
	check(s.money.inBy["ah-sale"] == 2000 and s.money.inBy.mail == 5, "seven more sales and the personal 5")
	eq(s:Listed(LEATHER), 0, "all twenty settled")
	-- Unexplained mailbox cash with takes pending is reported, not a transfer.
	o:MailTake({ kind = "seller", money = 100, gross = 100, count = 1, name = "Thick Leather" }, 50)
	eq(o:BookMoney(s, 150, 51, { mail = true }), "mail-unresolved", "an amount no takes add up to")
	local R = build(s)
	eq(R.ah.unresolvedMail, 150, "reported as unresolved")
	eq(R.net, 2000 - 20 * 90 + 20 * 90, "net: actual sale cash only; unresolved cash excluded")
	-- A large batch still costs at most one pass per run start (no exhaustive search).
	local o2 = Observer.New()
	for i = 1, 200 do
		o2:MailTake({ kind = "mail", money = 7 }, 100)
	end
	local takes = o2:MatchTakes(1400, 101)
	eq(takes and #takes, 200, "200 collections combined")
	checkReplay(s, "bulk")
end)

------------------------------------------------------------------------------
-- 20. Third review: one bulk delivery from several mails
------------------------------------------------------------------------------

test("a combined bag delivery is split across its mails' sources", function()
	local s, o = fresh({}, 10 * G, 0)
	o.valuer = fixed({ [ORE] = 100 })
	-- 10 ore bought this session (item named), 10 ore from an alt, collected together.
	o:BookMoney(s, -1000, 10, { auction = true, buyAt = 10, buy = { itemID = ORE, qty = 10 } })
	o:MailTake({ kind = "buyer", paid = 1000, count = 10, name = "Iron Ore", items = { [ORE] = 10 } }, 20)
	o:MailTake({ kind = "mail", items = { [ORE] = 10 } }, 21)
	settle(o, s, { [ORE] = 20 }, 22, { mail = true })
	local it = s.items[ORE]
	eq(it.inBy["ah-purchase"], 10, "ten bought")
	eq(it.inBy.mail, 10, "ten from personal mail")
	check(not o:AwaitingMail(ORE, 22), "both mails' evidence used")
	eq(build(s).net, 0, "-1000 cash + 10 x 100 bought; the personal ten are neutral")
	-- Two purchases of the same item, delivered in one update, plus a return.
	o:BookMoney(s, -500, 30, { auction = true, buyAt = 30, buy = { itemID = ORE, qty = 5 } })
	o:BookMoney(s, -600, 31, { auction = true, buyAt = 31, buy = { itemID = ORE, qty = 5 } })
	o:MailTake({ kind = "buyer", paid = 500, count = 5, name = "Iron Ore", items = { [ORE] = 5 } }, 40)
	o:MailTake({ kind = "buyer", paid = 600, count = 5, name = "Iron Ore", items = { [ORE] = 5 } }, 41)
	o:MailTake({ kind = "buyer", paid = 999, count = 3, name = "Iron Ore", items = { [ORE] = 3 } }, 42) -- no debit
	settle(o, s, { [ORE] = 33 }, 43, { mail = true })
	eq(it.inBy["ah-purchase"], 20, "both same-item purchases paired, each with its own debit")
	eq(it.inBy["ah-owned"], 3, "the unpaid third stays owned stock")
	eq(#(s.ahBuys or {}), 0, "no debit left")
	eq(build(s).net, -1000 - 1100 + 20 * 100, "cash for 20 bought ore and their value only")
	-- More bags than the mails hold: the excess is ordinary mail, not a purchase.
	o:MailTake({ kind = "mail", items = { [ORE] = 2 } }, 50)
	settle(o, s, { [ORE] = 37 }, 51, { mail = true })
	eq(it.inBy.mail, 14, "2 from the take, 2 more with only the mailbox open")
	identity(s, { [ORE] = 37 }, "split delivery")
	checkReplay(s, "split delivery")
end)

test("late receipt lines after a split bag delivery are not counted again", function()
	local s, o = fresh({}, 10 * G, 0)
	o.valuer = fixed({ [ORE] = 100 })
	o:BookMoney(s, -1000, 10, { auction = true, buyAt = 10, buy = { itemID = ORE, qty = 10 } })
	o:MailTake({ kind = "buyer", paid = 1000, count = 10, name = "Iron Ore", items = { [ORE] = 10 } }, 20)
	o:MailTake({ kind = "mail", items = { [ORE] = 10 } }, 21)
	settle(o, s, { [ORE] = 20 }, 22, { mail = true })
	-- The two "You receive item" lines arrive after the bags settled.
	local function line(id, t, q)
		return o:Receipt(s, { itemID = ORE, qty = q or 10, link = "item:" .. ORE, kind = "pushed", identity = "loot:" .. id }, t, {})
	end
	line("r1", 26)
	line("r2", 27)
	local it = s.items[ORE]
	check(it.inBy["ah-purchase"] == 10 and it.inBy.mail == 10 and s:Expected(ORE) == 20, "late lines change neither quantity nor source")
	eq(build(s).net, 0, "no extra value")
	line("r1", 28) -- the same line again
	eq(s:Expected(ORE), 20, "repeated line ignored")
	-- Receipt lines first, bags after: each line books from its own mail.
	o:BookMoney(s, -700, 40, { auction = true, buyAt = 40, buy = { itemID = ORE, qty = 7 } })
	o:MailTake({ kind = "buyer", paid = 700, count = 7, name = "Iron Ore", items = { [ORE] = 7 } }, 50)
	o:MailTake({ kind = "mail", items = { [ORE] = 4 } }, 51)
	line("r3", 52, 7)
	line("r4", 52, 4)
	settle(o, s, { [ORE] = 31 }, 52, {})
	check(it.inBy["ah-purchase"] == 17 and it.inBy.mail == 14 and s:Expected(ORE) == 31, "lines before bags: 7 bought, 4 personal; the bags add nothing")
	eq(it.inBy.unknown, nil, "nothing unknown")
	-- A genuine new item after the delivery window still counts.
	settle(o, s, { [ORE] = 32 }, 52 + Observer.MAIL_TAKE_TTL + 1, {})
	eq(it.inBy.unknown, 1, "a later unexplained gain is new")
	checkReplay(s, "late lines")
end)

test("floating gains setting: off by default, kept apart from prices", function()
	eq(Store.Normalize({}).settings.floatingGains, false, "fresh install: off")
	eq(Store.Normalize({ settings = { floatingGains = true } }).settings.floatingGains, true, "saved on kept")
	eq(Store.Normalize(Store.Normalize({ settings = { floatingGains = true } })).settings.floatingGains, true, "reload is stable")
	for _, v in ipairs({ "yes", 1, {} }) do
		eq(Store.Normalize({ settings = { floatingGains = v } }).settings.floatingGains, false, "malformed is off: " .. tostring(v))
	end
	local st = Store.Normalize({ settings = { floatingGains = true } }).settings
	local p = Store.ProposePrices(st, { age = "5" })
	Store.ApplyPrices(st, p)
	check(st.floatingGains == true and st.maxAgeDays == 5 and p.floatingGains == nil, "applying prices leaves it alone")
	local fdb, ro = Store.Normalize({ schema = Store.SCHEMA + 1, settings = { floatingGains = "x" } })
	check(ro and fdb.settings.floatingGains == "x", "a newer schema is left untouched")
end)

test("gain notifications: world gains once, when booked", function()
	local got = {}
	ns.On("gain", function(g)
		got[#got + 1] = g
	end)
	local s = Session.New({ character = "Me-Realm" }, 0, {}, 0)
	local val = { best = true, route = "Vendor", unit = 150 }
	-- Farm sources announce their new copies with the pickup values.
	for _, src in ipairs({ "loot", "skinning", "mining", "herbalism", "fishing" }) do
		got = {}
		s:In(ORE, 2, src, { at = 1, val = val })
		local it = got[1] and got[1].items or {}
		check(#got == 1 and got[1].session == s and #it == 1 and it[1].id == ORE and it[1].q == 2 and it[1].val == val, src .. " announced")
	end
	-- Anything else is no world gain.
	got = {}
	for _, src in ipairs({ "unknown", "purchase", "crafting", "disenchant", "mail", "bank", "trade", "ah-purchase", "ah-return", "ah-owned" }) do
		s:In(ORE, 1, src, { at = 1, val = val })
	end
	s:Out(ORE, 1, "vendor-sale", { at = 2 })
	s:Money(500, "vendor-sale", 2)
	s:Money(500, "unclassified", 2)
	s:Money(-100, "loot", 2)
	s:Money(300, "quest", 2)
	eq(#got, 0, "transfers, purchases, transformations, sales and other cash are silent")
	-- An unidentified gain later proven to be loot is announced then, at its own lot's values.
	s:In(HERB, 3, "unknown", { at = 3, val = val })
	got = {}
	s:Reclassify(HERB, 2, "unknown", "loot", { at = 4, val = { best = true, unit = 9999 } })
	local it = got[1] and got[1].items or {}
	check(#got == 1 and #it == 1 and it[1].q == 2 and it[1].val == val, "reclassified to loot: announced once at the captured value")
	got = {}
	s:Reclassify(HERB, 2, "loot", "skinning", { at = 5 })
	s:Reclassify(HERB, 1, "unknown", "crafting", { at = 5 })
	eq(#got, 0, "farm to farm, or to a non-world source, is silent")
	-- Loot cash: booked directly or reclassified from an unexplained wallet gain.
	got = {}
	s:Money(250, "loot", 6)
	s:ReclassifyMoney(500, "unclassified", "loot", 6)
	check(#got == 2 and got[1].m == 250 and got[2].m == 500, "loot cash announced once each")
	-- Nothing while paused, and a listener error never breaks booking.
	s:Pause(7)
	got = {}
	s:In(ORE, 1, "loot", { at = 7 })
	s:Money(100, "loot", 7)
	eq(#got, 0, "paused: nothing booked or announced")
	s:Resume(8, { [ORE] = s:Expected(ORE), [HERB] = s:Expected(HERB) }, s:Wallet())
	ns.On("gain", function()
		error("broken listener")
	end)
	local before = s.items[ORE].inBy.loot
	check(s:In(ORE, 1, "loot", { at = 9 }) and s.items[ORE].inBy.loot == before + 1 and s:Money(10, "loot", 9), "a failing listener does not stop booking")
end)

print(("%d passed, %d failed"):format(passed, failed))
if failed > 0 then
	os.exit(1)
end
