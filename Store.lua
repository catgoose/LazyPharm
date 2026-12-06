local _, ns = ...

-- Saved data: one account-wide LazyPharmDB.
--   settings      AH cut and price age limit
--   dispositions  [itemID] = "AH" | "Vendor": retired overrides, kept for runs
--                 recorded before best-route valuation
--   ui            report position and open section;
--                 panel = { shown, point, mode = "standard" | "mini",
--                           window = pace trend seconds (60 | 300 | 600),
--                           graph = whether Normal shows the rolling graph }
--   chars[key]    { current = session, history = { stopped sessions, newest first },
--                   unreadable = { saved runs this build cannot load, kept as-is } }
-- A newer schema than this build understands is never modified.
--
-- History is never trimmed automatically. Only an explicit `/lph prune <keep>`
-- removes older stopped runs.
local Store = {}
ns.Store = Store

Store.SCHEMA = 2

Store.DEFAULT_SETTINGS = {
	feeBps = 500, -- 5% AH cut: an explicit, unverified assumption
	feeSource = "assumed",
	maxAgeDays = 3, -- quotes older than this are stale
}

local function normalizeSettings(s)
	s = type(s) == "table" and s or {}
	for k, v in pairs(Store.DEFAULT_SETTINGS) do
		if s[k] == nil then
			s[k] = v
		end
	end
	if type(s.feeBps) ~= "number" or s.feeBps < 0 or s.feeBps > 5000 then
		s.feeBps, s.feeSource = Store.DEFAULT_SETTINGS.feeBps, "assumed"
	end
	if s.feeSource ~= "assumed" and s.feeSource ~= "user" then
		s.feeSource = "assumed"
	end
	if type(s.maxAgeDays) ~= "number" or s.maxAgeDays < 0 then
		s.maxAgeDays = Store.DEFAULT_SETTINGS.maxAgeDays
	end
	s.disenchant = nil -- retired checkbox; DE eligibility follows the character's spells
	return s
end

local ANCHORS = {
	TOPLEFT = true, TOP = true, TOPRIGHT = true, LEFT = true, CENTER = true,
	RIGHT = true, BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true,
}

-- A saved window position { point, relativePoint, x, y }, or nil if unusable.
local function validPoint(p)
	if type(p) == "table" and ANCHORS[p[1]] and (p[2] == nil or ANCHORS[p[2]])
		and (p[3] == nil or type(p[3]) == "number") and (p[4] == nil or type(p[4]) == "number") then
		return p
	end
	return nil
end

-- Returns db, readOnly. A newer schema is returned untouched with readOnly set.
function Store.Normalize(db)
	if type(db) ~= "table" then
		db = {}
	end
	if type(db.schema) == "number" and db.schema > Store.SCHEMA then
		return db, true
	end
	db.schema = Store.SCHEMA
	db.settings = normalizeSettings(db.settings)
	db.dispositions = type(db.dispositions) == "table" and db.dispositions or {}
	for id, d in pairs(db.dispositions) do
		if type(id) ~= "number" or (d ~= "AH" and d ~= "Vendor") then
			db.dispositions[id] = nil
		end
	end
	db.ui = type(db.ui) == "table" and db.ui or {}
	if type(db.ui.expanded) ~= "table" then
		db.ui.expanded = {}
	end
	db.ui.point = validPoint(db.ui.point)
	db.ui.compact = nil -- replaced by the session panel; the report always opens full size
	local panel = type(db.ui.panel) == "table" and db.ui.panel or {}
	panel.shown = panel.shown == true
	panel.point = validPoint(panel.point)
	panel.mode = panel.mode == "mini" and "mini" or "standard"
	panel.window = (panel.window == 60 or panel.window == 600) and panel.window or 300
	panel.graph = panel.graph == true
	db.ui.panel = panel
	db.chars = type(db.chars) == "table" and db.chars or {}
	for _, c in pairs(db.chars) do
		if type(c) == "table" then
			c.pins = nil -- retired: items are no longer pinned to the panel
		end
	end
	return db, false
end

function Store.Char(db, key)
	local c = db.chars[key]
	if type(c) ~= "table" then
		c = {}
		db.chars[key] = c
	end
	if type(c.history) ~= "table" then
		c.history = {}
	end
	c.unreadable = type(c.unreadable) == "table" and c.unreadable or {}
	if c.current ~= nil then
		local cur = ns.Session.Load(c.current)
		if not cur then
			c.unreadable[#c.unreadable + 1] = c.current
		end
		c.current = cur
	end
	local kept = {}
	for _, h in ipairs(c.history) do
		local s = ns.Session.Load(h)
		if s then
			kept[#kept + 1] = s
		else
			c.unreadable[#c.unreadable + 1] = h
		end
	end
	c.history = kept
	if #c.unreadable == 0 then
		c.unreadable = nil
	end
	return c
end

-- A finite number from typed text (an optional trailing % is allowed), or nil.
local function number(text)
	if type(text) ~= "string" then
		return nil
	end
	local n = tonumber((text:gsub("^%s+", ""):gsub("%s*%%?%s*$", "")))
	if not n or n ~= n or n == math.huge or n == -math.huge then
		return nil
	end
	return n
end

-- Validates a proposed price edit against the saved settings without
-- changing anything. draft = { fee = text, age = text, feeSource = source };
-- an absent field keeps its saved value. A changed fee becomes user-set
-- unless draft.feeSource says otherwise. Returns the complete new settings,
-- or nil and { fee = message, age = message } for the invalid fields.
function Store.ProposePrices(settings, draft)
	local out = { feeBps = settings.feeBps, feeSource = settings.feeSource, maxAgeDays = settings.maxAgeDays }
	local errs, bad = {}, false
	if draft.fee ~= nil then
		local pct = number(draft.fee)
		if not pct or pct < 0 or pct > 50 then
			errs.fee, bad = "Enter a percent from 0 to 50.", true
		else
			out.feeBps = math.floor(pct * 100 + 0.5)
			out.feeSource = draft.feeSource or (out.feeBps ~= settings.feeBps and "user" or settings.feeSource)
		end
	end
	if draft.age ~= nil then
		local days = number(draft.age)
		if not days or days < 0 then
			errs.age, bad = "Enter 0 or more days.", true
		else
			out.maxAgeDays = days
		end
	end
	if bad then
		return nil, errs
	end
	return out
end

function Store.ApplyPrices(settings, p)
	settings.feeBps, settings.feeSource, settings.maxAgeDays = p.feeBps, p.feeSource, p.maxAgeDays
end

-- Moves the stopped current run into history, newest first.
function Store.Archive(char)
	local cur = char.current
	if cur and cur.state == "stopped" then
		table.insert(char.history, 1, cur)
		char.current = nil
		return true
	end
	return false
end

-- Deliberate cleanup: keeps the newest `keep` stopped runs. Returns how many
-- were removed.
function Store.Prune(char, keep)
	local removed = 0
	while #char.history > math.max(0, keep) do
		table.remove(char.history)
		removed = removed + 1
	end
	return removed
end

-- Saved-data size visibility: runs and raw events held for this character.
function Store.Usage(char)
	local runs, events, dropped = 0, 0, 0
	local function add(s)
		if s then
			runs = runs + 1
			events = events + #(s.events or {})
			dropped = dropped + (s.eventsDropped or 0)
		end
	end
	add(char.current)
	for _, s in ipairs(char.history) do
		add(s)
	end
	return { runs = runs, events = events, dropped = dropped }
end
