local _, ns = ...

-- Optional floating gold/hour feedback for newly obtained world gains (see the
-- Session "gain" notifications). Presentation only: it never books, saves or
-- changes a run, and does no work while switched off.
--
-- A burst of gains (a loot window's items and coins, a gathered node) is
-- merged and shown once as its contribution to the session rate at that
-- moment: known captured value * 3600 / active seconds. With no active time
-- yet the raw amount is shown without "/h".
local Floating = {}
ns.Floating = Floating

Floating.QUIET = 0.25 -- seconds without a new gain that end a burst
Floating.MAX_WAIT = 0.75 -- the longest a burst waits for more
Floating.MAX_ITEMS = 64 -- pending item gains; beyond this older ones are valued early
Floating.SLOTS = 3
Floating.DURATION = 1.3
Floating.RISE = 30
Floating.BASE_Y = 40 -- above screen center, over the player's usual position
Floating.STAGGER = 18 -- a line started just after another starts this much lower
local COLOR = { 0.2, 0.87, 0.2 } -- Money.Colors.gain

local enabled = false
local batch -- { first, last, cash, value, unknown, items = { {id, link, q, val} } }
local frame
local lines = {} -- FontStrings
local anim = {} -- [line] = { start, y0 } while it floats

-- The captured value of `q` copies gained with pickup values `val`, or nil if
-- unpriced. Only values captured at pickup count; item data still loading
-- completes them as the report does, and no current quote is used.
local function pieceValue(p, info, env)
	local val = p.val
	if not (val and val.best) or not info then
		return nil
	end
	local unit = ns.Report.LotValue(p.id, p.link, { val = val }, info, nil, env, true)
	return unit and unit * p.q or nil
end

-- The popup text for a known `gain` (copper) at `active` seconds, or nil when
-- there is nothing positive to show. partial: some gains were unpriced.
function Floating.Text(gain, active, partial)
	if not gain or gain ~= gain or gain <= 0 then
		return nil
	end
	local rate = ns.PerHour(gain, active)
	local text = ns.Panel.Art.heroAmounts(rate or gain, true)[1]
	return text .. (rate and "/h" or "") .. (partial and ns.Money.Colorize("*", "risk") or "")
end

-- Values the pending items of `b` into its running total.
local function valueItems(b)
	if #b.items == 0 then
		return
	end
	local Main = ns.Main
	local env = Main.Env()
	for _, p in ipairs(b.items) do
		local v = pieceValue(p, Main.ItemInfo(p.id, p.link), env)
		if v then
			b.value = b.value + v
		else
			b.unknown = true
		end
	end
	b.items = {}
end

local function recording()
	local s = ns.Main.Current()
	return s and s:Recording() and s or nil
end

local update

local function run()
	if frame and not frame:GetScript("OnUpdate") then
		frame:SetScript("OnUpdate", update)
	end
end

local function show(text)
	local t = GetTime()
	local slot, oldest
	for _, l in ipairs(lines) do
		local a = anim[l]
		if not a then
			slot = slot or l
		elseif not oldest or a.start < anim[oldest].start then
			oldest = l
		end
	end
	slot = slot or oldest -- all busy: the oldest line is reused
	local young = 0
	for _, l in ipairs(lines) do
		local a = anim[l]
		if l ~= slot and a and t - a.start < Floating.DURATION / 3 then
			young = young + 1
		end
	end
	local a = { start = t, y0 = -Floating.STAGGER * young }
	anim[slot] = a
	slot:SetText(text)
	slot:ClearAllPoints()
	slot:SetPoint("CENTER", frame, "CENTER", 0, a.y0)
	slot:SetAlpha(1)
	slot:Show()
	run()
end

local function flush()
	local b = batch
	batch = nil
	local s = recording()
	if not s then
		return
	end
	valueItems(b)
	local text = Floating.Text(b.cash + b.value, (s:ActiveSeconds(time())), b.unknown)
	if text then
		show(text)
	end
end

function update()
	local t = GetTime()
	if batch and (t - batch.last >= Floating.QUIET or t - batch.first >= Floating.MAX_WAIT) then
		if not pcall(flush) then
			batch = nil
		end
	end
	local busy = false
	for _, l in ipairs(lines) do
		local a = anim[l]
		if a then
			local p = (t - a.start) / Floating.DURATION
			if p >= 1 then
				anim[l] = nil
				l:Hide()
			else
				l:ClearAllPoints()
				l:SetPoint("CENTER", frame, "CENTER", 0, a.y0 + Floating.RISE * p)
				l:SetAlpha(p < 0.4 and 1 or (1 - p) / 0.6)
				busy = true
			end
		end
	end
	if not busy and not batch then
		frame:SetScript("OnUpdate", nil)
	end
end

local function onGain(g)
	if not enabled or g.session ~= recording() then
		return
	end
	local t = GetTime()
	batch = batch or { first = t, cash = 0, value = 0, items = {} }
	batch.last = t
	batch.cash = batch.cash + (g.m or 0)
	for _, p in ipairs(g.items or {}) do
		if #batch.items >= Floating.MAX_ITEMS then
			valueItems(batch)
		end
		batch.items[#batch.items + 1] = p
	end
	run()
end

-- Drops pending gains and visible lines (lifecycle changes, switching off).
function Floating.Reset()
	batch = nil
	for _, l in ipairs(lines) do
		anim[l] = nil
		l:Hide()
	end
	if frame then
		frame:SetScript("OnUpdate", nil)
	end
end

function Floating.SetEnabled(on)
	enabled = on and true or false
	Floating.Reset()
end

function Floating.Enabled()
	return enabled
end

-- Called at each login; the frame and listener are made once.
function Floating.Init(settings)
	if not frame then
		frame = CreateFrame("Frame", "LazyPharmFloating", UIParent)
		frame:SetSize(1, 1)
		frame:SetPoint("CENTER", UIParent, "CENTER", 0, Floating.BASE_Y)
		frame:SetFrameStrata("HIGH")
		frame:EnableMouse(false)
		local font = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
		for i = 1, Floating.SLOTS do
			local l = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
			l:SetFont(font, 18, "OUTLINE")
			l:SetTextColor(COLOR[1], COLOR[2], COLOR[3])
			l:Hide()
			lines[i] = l
		end
		Floating.lines = lines
		ns.On("gain", onGain)
	end
	Floating.SetEnabled(settings.floatingGains)
end
