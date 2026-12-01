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
	check(#b.recent.cash <= Session.RECENT + 1, "bounded rolling storage: " .. #b.recent.cash)
	R = Report.Build(b, env({}, nil, { now = 5000 }))
	eq(R.recent.net, 601, "the last 600 seconds of cash (both ends inclusive), transfers excluded")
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
	local saved = { feeBps = 500, feeSource = "assumed", maxAgeDays = 3 }
	local function propose(draft)
		local before = { saved.feeBps, saved.feeSource, saved.maxAgeDays }
		local p, errs = Store.ProposePrices(saved, draft)
		check(saved.feeBps == before[1] and saved.feeSource == before[2] and saved.maxAgeDays == before[3], "proposing never mutates")
		return p, errs
	end
	local p = propose({})
	check(p.feeBps == 500 and p.feeSource == "assumed" and p.maxAgeDays == 3, "unchanged form keeps everything, including the assumed source")
	p = propose({ fee = "5", age = "3" })
	eq(p.feeSource, "assumed", "same fee typed again keeps the assumed source")
	p = propose({ fee = "7.25" })
	check(p.feeBps == 725 and p.feeSource == "user" and p.maxAgeDays == 3, "changed fee is user-set; age untouched")
	eq(propose({ fee = " 7.255 " }).feeBps, 726, "rounded to basis points")
	eq(propose({ fee = "0" }).feeBps, 0, "zero fee allowed")
	eq(propose({ fee = "50%" }).feeBps, 5000, "50% allowed, trailing % accepted")
	eq(propose({ fee = "5", feeSource = "user" }).feeSource, "user", "explicit source (slash /lph fee) confirms an unchanged fee")
	eq(propose({ fee = "5", feeSource = "assumed" }).feeSource, "assumed", "defaults restore the assumed source")
	p = propose({ age = "0" })
	check(p.maxAgeDays == 0 and p.feeSource == "assumed", "zero days allowed; unrelated change keeps the fee source")
	eq(propose({ age = "1.5" }).maxAgeDays, 1.5, "fractional days kept")
	for _, bad in ipairs({ "", " ", "abc", "-0.01", "50.01", "nan", "inf", "-inf", "1e999", "5 5" }) do
		local q, errs = propose({ fee = bad, age = "2" })
		check(q == nil and errs.fee and not errs.age, "invalid fee rejected, nothing proposed: " .. bad)
	end
	for _, bad in ipairs({ "", "x", "-1", "nan", "inf", "1e999" }) do
		local q, errs = propose({ fee = "7", age = bad })
		check(q == nil and errs.age and not errs.fee, "invalid age rejected, valid fee not proposed alone: " .. bad)
	end
	local q, errs = propose({ fee = "x", age = "y" })
	check(q == nil and errs.fee and errs.age, "both errors reported")
	local s2 = { feeBps = 900, feeSource = "user", maxAgeDays = 6 }
	Store.ApplyPrices(s2, Store.ProposePrices(s2, { age = "2" }))
	check(s2.feeBps == 900 and s2.feeSource == "user" and s2.maxAgeDays == 2, "applying keeps untouched fields")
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

print(("%d passed, %d failed"):format(passed, failed))
if failed > 0 then
	os.exit(1)
end
