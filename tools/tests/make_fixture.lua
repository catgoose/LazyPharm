-- Builds LazyPharmDB with the real addon modules and writes it the way the WoW
-- client writes SavedVariables. Used by test_sync.py.
--   lua5.1 make_fixture.lua <addon dir> <out file> <stage>
-- stage 1: one stopped Summit of Eternity run (potions, skinning) and a
--          recording Nordrassil run.
-- stage 2: the same recording run continued (more events, stopped), a new
--          Summit of Eternity run, and the stage-1 history run omitted.

local root, out, stage = arg[1], arg[2], tonumber(arg[3] or "1")
local ns = {}
for _, f in ipairs({ "Core", "Money", "Rules", "Valuation", "Session", "Observer", "Report", "Store" }) do
	assert(loadfile(root .. "/" .. f .. ".lua"))("LazyPharm", ns)
end
local Session, Observer, Report, Store = ns.Session, ns.Observer, ns.Report, ns.Store
math.randomseed(7)

local POTION, LEATHER = 3385, 4304
local INFO = {
	[POTION] = { name = "Mana Potion", quality = 1, stackSize = 5, sellPrice = 100, classID = 0 },
	[LEATHER] = { name = "Thick Leather", quality = 1, stackSize = 20, sellPrice = 150, classID = 7 },
}
local function env(t)
	return {
		now = t,
		info = function(id)
			return INFO[id]
		end,
		quote = function(id)
			return ({ [LEATHER] = { itemID = LEATHER, unit = 1000, ageDays = 0.5, provider = "Auctionator" }, [POTION] = { itemID = POTION, unit = 400, ageDays = 1, provider = "Auctionator" } })[id]
		end,
		disposition = function(_, info)
			return Report.DefaultDisposition(info)
		end,
		feeBps = 500,
		feeSource = "assumed",
		maxAgeDays = 3,
	}
end

local pickupQuote = { [LEATHER] = 1000, [POTION] = 400 }
local function valuer(id)
	return { ah = pickupQuote[id], ahAge = 0.5, vend = INFO[id] and INFO[id].sellPrice }
end

local function receipt(o, s, id, qty, line, t)
	o.valuer = valuer
	o:Receipt(s, { itemID = id, qty = qty, link = "|cffffffff|Hitem:" .. id .. "::::::::60:::::|h[x]|h|r", kind = "loot", identity = "loot:" .. line }, t, {})
end

local function stopRun(s, t, counts, money)
	s:Stop(t, counts, money)
	s.snapshot = Report.Snapshot(s, env(t))
	s.summary = Report.Summary(Report.Build(s, Report.SnapshotEnv(s.snapshot, t)))
end

local function summitRun(start, tag)
	local s = Session.New({ zone = "Hyjal", area = "Summit of Eternity", character = "Tester-Forever", realm = "Forever", faction = "Horde" }, start, { [POTION] = 10 }, 10000)
	local o = Observer.New()
	local t = start
	for i = 1, 5 do
		t = t + 10
		receipt(o, s, POTION, 1, tag .. "p" .. i, t)
	end
	o:Reconcile(s, { [POTION] = 15 }, t)
	for i = 1, 3 do
		t = t + 10
		o:ExpectOut(POTION, 1, "consumed", t)
		o:Reconcile(s, { [POTION] = 15 - i }, t)
	end
	for i = 1, 16 do
		t = t + 10
		o:CastSucceeded("skinning", t)
		o:LootOpened({ { itemID = LEATHER, qty = 5, sourceGUID = "Creature-0-1-2-3-100-" .. i } }, t)
		receipt(o, s, LEATHER, 5, tag .. "s" .. i, t)
		o:LootClosed(t)
	end
	for i = 1, 6 do
		t = t + 10
		o:LootOpened({ { itemID = LEATHER, qty = 1, sourceGUID = "Creature-0-1-2-3-200-" .. i } }, t)
		receipt(o, s, LEATHER, 1, tag .. "l" .. i, t)
		o:LootClosed(t)
	end
	s:Money(1234, "loot", t)
	s:Note("Ganked at the shrine \"twice\"\nback\\slash", t, "gank")
	s:SetDead(true, t, true, "pvp", "Rogue")
	s:SetDead(false, t + 60)
	s:Fold(start + 1800)
	stopRun(s, start + 1800, { [POTION] = 12, [LEATHER] = 86 }, 11234)
	return s
end

local db = Store.Normalize({})
local c = Store.Char(db, "Tester-Forever")
local first = summitRun(100000, "a")
c.history = { first }

local live = Session.New({ zone = "Hyjal", area = "Nordrassil", spot = "Ridge", character = "Tester-Forever", realm = "Forever", faction = "Horde" }, 200000, {}, 11234)
local lo = Observer.New()
receipt(lo, live, LEATHER, 2, "n1", 200010)
live:Locate("Hyjal", "Darkwhisper Gorge", 200020)
receipt(lo, live, LEATHER, 1, "n2", 200030)
live:Fold(200600)
live.savedAt = 200600
live.summary = Report.Summary(Report.Build(live, env(200600)), true)
c.current = live

if stage >= 2 then
	-- The same live run continues, then stops; a new Summit run follows. The
	-- stage-1 history entry was pruned from the addon.
	live = Session.Load(live)
	receipt(lo, live, LEATHER, 3, "n3", 200700)
	live:Fold(201200)
	stopRun(live, 201200, { [LEATHER] = 6 }, 11234)
	local second = summitRun(300000, "b")
	c.history = { second, live }
	c.current = nil
end

-- WoW-style SavedVariables writer.
local function key(k)
	if type(k) == "number" then
		return "[" .. k .. "]"
	end
	return "[" .. ("%q"):format(k) .. "]"
end
local function value(v, indent, buf)
	local t = type(v)
	if t == "table" then
		buf[#buf + 1] = "{\n"
		local n = #v
		for i = 1, n do
			buf[#buf + 1] = indent .. "\t"
			value(v[i], indent .. "\t", buf)
			buf[#buf + 1] = ", -- [" .. i .. "]\n"
		end
		local keys = {}
		for k in pairs(v) do
			if not (type(k) == "number" and k >= 1 and k <= n and k == math.floor(k)) then
				keys[#keys + 1] = k
			end
		end
		table.sort(keys, function(a, b)
			return tostring(a) < tostring(b)
		end)
		for _, k in ipairs(keys) do
			buf[#buf + 1] = indent .. "\t" .. key(k) .. " = "
			value(v[k], indent .. "\t", buf)
			buf[#buf + 1] = ",\n"
		end
		buf[#buf + 1] = indent .. "}"
	elseif t == "string" then
		buf[#buf + 1] = ("%q"):format(v)
	elseif t == "number" then
		buf[#buf + 1] = (v == math.floor(v)) and ("%d"):format(v) or ("%.17g"):format(v)
	elseif t == "boolean" then
		buf[#buf + 1] = tostring(v)
	else
		buf[#buf + 1] = "nil"
	end
end

-- Metatables are not saved by the client.
local function plain(v, seen)
	if type(v) ~= "table" then
		return v
	end
	local o = {}
	for k, x in pairs(v) do
		o[k] = plain(x)
	end
	return o
end

local buf = { "\nLazyPharmDB = " }
value(plain(db), "", buf)
buf[#buf + 1] = "\n"
local f = assert(io.open(out, "w"))
f:write(table.concat(buf))
f:close()
