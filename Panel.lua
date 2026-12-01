local _, ns = ...

-- The small session panel: recording state, the estimated net per hour and
-- total, the last 10 minutes' net per hour, a price coverage badge, pinned and
-- most valuable acquired items of the current session, Start/Pause/Resume, Stop
-- and a button for the full report. It reads the same Report model as the report.
-- Its Mini view shows only state, time, net per hour and total on the same
-- frame (the rest on hover); clicking it expands to the Standard view.
local Panel = {}
ns.Panel = Panel

local Money, Report, F = ns.Money, ns.Report, ns.UI.Format

local frame, db
local dirty = true
local WIDTH, HEIGHT = 300, 202
local MINI_W, MINI_H = 232, 72
local HEADER_BUTTON = 20 -- settings and expand buttons; the close button is 24
local ITEM_LINES = 3
local LIST_Y = -86 -- list header and price badge; item lines follow

local function main()
	return ns.Main
end

------------------------------------------------------------------------------
-- Acquired items: pins first, then by gross value acquired
------------------------------------------------------------------------------

-- The panel's item list for report R: the pinned item IDs in pin order (an
-- item not acquired this session shows zero), then Report.Acquired without
-- duplicates. info(id) -> item info or nil names pinned items not in R.
function Panel.Items(R, pins, info)
	local ranked = Report.Acquired(R)
	local byID = {}
	for _, e in ipairs(ranked) do
		byID[e.itemID] = e
	end
	local out, pinned = {}, {}
	for _, id in ipairs(pins or {}) do
		local e = byID[id]
		if not e then
			local row = R.byID and R.byID[id]
			local i = (row and row.info) or (info and info(id))
			e = { itemID = id, name = (i and i.name) or (row and row.name) or ("item:" .. id), qty = 0, unknown = 0,
				perHour = R.active > 0 and 0 or nil, row = row }
		end
		e.pinned = true
		pinned[id] = true
		out[#out + 1] = e
	end
	for _, e in ipairs(ranked) do
		if not pinned[e.itemID] then
			out[#out + 1] = e
		end
	end
	return out
end

------------------------------------------------------------------------------
-- Widgets
------------------------------------------------------------------------------

local STATE = {
	recording = Money.Colorize("Recording", "gain"),
	paused = Money.Colorize("Paused", "risk"),
	stopped = Money.Colorize("Stopped", "neutral"),
}

local function icon(id)
	local get = (C_Item and C_Item.GetItemIconByID) or _G.GetItemIcon
	if not get then
		return nil
	end
	local ok, tex = pcall(get, id)
	return ok and tex or nil
end

local function hideTooltip()
	if GameTooltip then
		GameTooltip:Hide()
	end
end

-- Hovering owner shows the lines in owner.tip, if any.
local function hover(owner)
	owner:EnableMouse(true)
	owner:SetScript("OnEnter", function(self)
		if GameTooltip and self.tip then
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			for _, l in ipairs(self.tip) do
				GameTooltip:AddLine(l, 1, 1, 1, true)
			end
			GameTooltip:Show()
		end
	end)
	owner:SetScript("OnLeave", hideTooltip)
end

local function savePosition()
	local point, _, relPoint, x, y = frame:GetPoint()
	db.ui.panel.point = { point, relPoint, x, y }
end

local function place()
	frame:ClearAllPoints()
	local p = db.ui.panel.point
	if p then
		frame:SetPoint(p[1], UIParent, p[2] or p[1], p[3] or 0, p[4] or 0)
	else
		frame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -220, -220)
	end
end

local function button(parent, text, width, onClick)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 22)
	b:SetText(text)
	b:SetScript("OnClick", onClick)
	return b
end

local function act(fn)
	local _, msg = fn()
	if msg then
		ns.Print(msg)
	end
	Panel.Refresh()
	ns.UI.Refresh()
end

local function text(parent, font, x, y, width, justify)
	local fs = parent:CreateFontString(nil, "OVERLAY", font)
	fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
	fs:SetWidth(width)
	fs:SetJustifyH(justify or "LEFT")
	fs:SetWordWrap(false)
	return fs
end

-- A small textured header button with a hover label.
local function iconButton(parent, texture, tip, onClick)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(HEADER_BUTTON, HEADER_BUTTON)
	b:SetNormalTexture(texture)
	b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	b:SetScript("OnClick", onClick)
	b.tip = tip
	hover(b)
	return b
end

function Panel.Mode()
	return db and db.ui.panel.mode or "standard"
end

local function createMini()
	local mini = CreateFrame("Frame", nil, frame)
	mini:SetAllPoints(frame)
	-- The metric body expands to Standard; it sits below the drag header.
	local body = CreateFrame("Button", nil, mini)
	body:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -24)
	body:SetSize(MINI_W - 16, MINI_H - 28)
	body.value = text(body, "GameFontHighlightLarge", 0, -1, MINI_W - 16)
	body.sub = text(body, "GameFontHighlightSmall", 0, -24, MINI_W - 16)
	hover(body)
	body:SetScript("OnClick", function()
		Panel.SetMode("standard")
	end)
	mini.body = body
	mini.expand = iconButton(mini, "Interface\\Buttons\\UI-PlusButton-Up", { "Expand", "Switch to the standard panel with items and session buttons" }, function()
		Panel.SetMode("standard")
	end)
	mini.expand:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2 - 24 - HEADER_BUTTON, -4)
	frame.mini = mini
end

-- Shows the saved view; the anchor, visibility and run are left as they are.
local function layout()
	local mini = Panel.Mode() == "mini"
	frame:SetSize(mini and MINI_W or WIDTH, mini and MINI_H or HEIGHT)
	frame.std:SetShown(not mini)
	frame.mini:SetShown(mini)
	local left = mini and 8 or 90
	local right = 2 + 24 + HEADER_BUTTON * (mini and 2 or 1) + 4
	frame.state:ClearAllPoints()
	frame.state:SetPoint("TOPLEFT", frame, "TOPLEFT", left, -9)
	frame.state:SetWidth((mini and MINI_W or WIDTH) - left - right)
	frame.handle:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -right, 0)
end

local function create()
	frame = CreateFrame("Frame", "LazyPharmPanel", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
	frame:SetSize(WIDTH, HEIGHT)
	frame:SetFrameStrata("MEDIUM")
	frame:SetMovable(true)
	frame:SetClampedToScreen(true)
	frame:EnableMouse(true)
	if frame.SetBackdrop then
		frame:SetBackdrop({
			bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
			edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			edgeSize = 14,
			insets = { left = 3, right = 3, top = 3, bottom = 3 },
		})
		frame:SetBackdropColor(0.05, 0.05, 0.05, 0.85)
		frame:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)
	end
	place()

	-- Only the header drags, so moving the panel never presses a button.
	local handle = CreateFrame("Frame", nil, frame)
	handle:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0) -- right edge set by layout()
	handle:SetHeight(24)
	handle:EnableMouse(true)
	handle:RegisterForDrag("LeftButton")
	handle:SetScript("OnDragStart", function()
		frame:StartMoving()
	end)
	handle:SetScript("OnDragStop", function()
		frame:StopMovingOrSizing()
		frame:SetUserPlaced(false) -- the saved variable is the one source of placement
		savePosition()
	end)
	frame.handle = handle

	-- Standard view widgets; anchored to the frame, shown and hidden together.
	local std = CreateFrame("Frame", nil, frame)
	std:SetAllPoints(frame)
	frame.std = std

	frame.title = text(std, "GameFontNormal", 10, -8, 80)
	frame.title:SetText("LazyPharm")
	frame.state = text(frame, "GameFontHighlightSmall", 90, -9, WIDTH - 90 - 54)

	frame.close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	frame.close:SetSize(24, 24)
	frame.close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2, -2)
	frame.close:SetScript("OnClick", function()
		Panel.Hide()
	end)
	frame.close.tip = { "Hide panel", "Recording continues; /lph shows it again" }
	hover(frame.close)
	frame.settings = iconButton(frame, "Interface\\Icons\\INV_Misc_Gear_01", { "Settings", "Prices, panel view and position, pins" }, function()
		ns.Config.Show()
	end)
	frame.settings:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2 - 24, -4)

	-- Headline: estimated net per hour, the report's figure.
	local head = CreateFrame("Frame", nil, std)
	head:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -30)
	head:SetSize(WIDTH - 20, 36)
	frame.headLabel = text(head, "GameFontNormal", 0, -2, 80)
	frame.headValue = text(head, "GameFontHighlightLarge", 80, 0, WIDTH - 20 - 80, "RIGHT")
	frame.sub = text(head, "GameFontHighlightSmall", 0, -21, WIDTH - 20)
	hover(head)
	frame.head = head

	-- Recent pace: the last 10 minutes of active recording time.
	local recent = CreateFrame("Frame", nil, std)
	recent:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -66)
	recent:SetSize(WIDTH - 20, 14)
	recent.label = text(recent, "GameFontNormalSmall", 0, -1, 80)
	recent.value = text(recent, "GameFontHighlightSmall", 80, -1, WIDTH - 20 - 80, "RIGHT")
	hover(recent)
	frame.recent = recent

	frame.listLabel = text(std, "GameFontNormalSmall", 10, LIST_Y, 120)
	frame.listLabel:SetText("Top items")

	-- Price coverage badge: opens the Items report filtered to price issues.
	local badge = CreateFrame("Button", nil, std)
	badge:SetPoint("TOPLEFT", frame, "TOPLEFT", WIDTH - 10 - 150, LIST_Y + 1)
	badge:SetSize(150, 14)
	badge.text = text(badge, "GameFontNormalSmall", 0, -1, 150, "RIGHT")
	hover(badge)
	badge:SetScript("OnClick", function()
		ns.UI.OpenPriceIssues()
	end)
	frame.badge = badge

	frame.items = {}
	for i = 1, ITEM_LINES do
		local m = CreateFrame("Button", nil, std)
		m:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, LIST_Y - 16 - (i - 1) * 17)
		m:SetSize(WIDTH - 20, 16)
		m.icon = m:CreateTexture(nil, "ARTWORK")
		m.icon:SetSize(14, 14)
		m.icon:SetPoint("LEFT", m, "LEFT", 0, 0)
		m.name = text(m, "GameFontHighlight", 18, -2, WIDTH - 20 - 18 - 70)
		m.rate = text(m, "GameFontHighlight", WIDTH - 20 - 70, -2, 70, "RIGHT")
		hover(m)
		-- Clicking an item pins or unpins it.
		m:SetScript("OnClick", function(self)
			if self.itemID then
				act(function()
					return main().TogglePin(self.itemID)
				end)
			end
		end)
		frame.items[i] = m
	end
	local more = CreateFrame("Frame", nil, std)
	more:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, LIST_Y - 16 - ITEM_LINES * 17)
	more:SetSize(WIDTH - 20, 14)
	more.text = text(more, "GameFontDisableSmall", 18, -1, WIDTH - 20 - 18)
	hover(more)
	frame.more = more

	-- One primary control: Start a run, Pause it while recording, Resume it.
	frame.start = button(std, "Start", 76, function()
		local M = main()
		local cur = M.Current()
		local before = #M.History()
		if cur and cur.state == "recording" then
			act(M.Pause)
			return
		end
		act(cur and cur.state == "paused" and M.Resume or M.Start)
		-- Starting archives a stopped run; keep an open history view on the same run.
		if ns.UI.viewIndex and #M.History() > before then
			ns.UI.viewIndex = ns.UI.viewIndex + (#M.History() - before)
			ns.UI.Refresh()
		end
	end)
	frame.start:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 8, 8)
	frame.stop = button(std, "Stop", 64, function()
		act(main().Stop)
	end)
	frame.stop:SetPoint("LEFT", frame.start, "RIGHT", 4, 0)
	frame.popout = button(std, "Full report", 100, function()
		ns.UI.OpenReport()
	end)
	frame.popout:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -8, 8)
	frame.popout.tip = { "Open full report" }
	hover(frame.popout)

	createMini()
	layout()
	frame:Hide()
end

------------------------------------------------------------------------------
-- Refresh
------------------------------------------------------------------------------

local function itemTip(e)
	local tip = { e.name }
	if e.qty == 0 then
		tip[#tip + 1] = "Pinned; none acquired this session"
	else
		tip[#tip + 1] = ("Acquired %d (%s/h)"):format(e.qty, F.rate(e.perHour))
		if e.stacksPerHour then
			tip[#tip + 1] = ("%s stacks/h (stack of %d)"):format(F.rate(e.stacksPerHour), e.stackSize)
		end
		if e.value == nil then
			tip[#tip + 1] = "Value acquired: unknown (no price at pickup)"
		else
			tip[#tip + 1] = ("Value acquired %s (%s)%s"):format(F.gold(e.value), F.goldRate(e.valuePerHour),
				e.unknown > 0 and (", partial: %d unit(s) unpriced"):format(e.unknown) or "")
		end
		local parts = {}
		for _, src in ipairs(ns.SortedKeys(e.row.inBy)) do
			if Report.ACQUIRED[src] and e.row.inBy[src] > 0 then
				parts[#parts + 1] = ("%s %d"):format(Report.SOURCE_LABEL[src] or src, e.row.inBy[src])
			end
		end
		tip[#tip + 1] = "From " .. table.concat(parts, ", ")
	end
	tip[#tip + 1] = Money.Colorize(e.pinned and "Click to unpin" or "Click to pin to the top of this list", "unknown")
	return tip
end

local function showItems(R)
	local list = R and Panel.Items(R, main().Pins(), main().ItemInfo) or {}
	for i, m in ipairs(frame.items) do
		local e = list[i]
		if e then
			local tex = icon(e.itemID)
			m.icon:SetTexture(tex)
			m.icon:SetShown(tex ~= nil)
			m.name:SetText((e.pinned and (ns.UI.PIN .. " ") or "") .. e.name)
			local r = e.perHour and (F.rate(e.perHour) .. "/h") or "--"
			if e.qty > 0 and e.unknown > 0 then
				r = r .. Money.Colorize("*", "risk") -- value partly or wholly unknown
			end
			m.rate:SetText(r)
			m.tip = itemTip(e)
			m.itemID = e.itemID
			m:Show()
		elseif i == 1 and R then
			m.icon:Hide()
			m.name:SetText(Money.Colorize("No items yet", "unknown"))
			m.rate:SetText("")
			m.tip, m.itemID = nil, nil
			m:Show()
		else
			m.tip, m.itemID = nil, nil
			m:Hide()
		end
	end
	local extra = #list - ITEM_LINES
	if extra > 0 then
		frame.more.text:SetText(("+%d more"):format(extra))
		local tip = {}
		for i = ITEM_LINES + 1, #list do
			tip[#tip + 1] = ("%s %s/h"):format(list[i].name, F.rate(list[i].perHour))
		end
		tip[#tip + 1] = Money.Colorize("Pin one from the full report's Items list to show it here", "unknown")
		frame.more.tip = tip
		frame.more:Show()
	else
		frame.more.tip = nil
		frame.more:Hide()
	end
end

-- The last 10 minutes' pace: its value text and hover lines.
local function recentPace(R)
	local c = R.recent
	if c.unavailable then
		return Money.Colorize("n/a", "unknown"), { "Recent pace unavailable: this session was " .. c.unavailable .. "." }
	end
	local v = F.goldRate(c.perHour) .. (c.complete and "" or Money.Colorize("*", "risk"))
	if c.warming and c.perHour then
		v = Money.Colorize("warming ", "unknown") .. v
	end
	return v, {
		"Estimated net value per hour over the last 10 minutes of active recording time: the same cash and item values as the session rate, counted when they happened. Paused time is excluded; deaths, travel and idle time count.",
		c.warming and ("Covers %s of recording so far."):format(ns.Duration(c.span)) or ("Covers the last %s: %s."):format(ns.Duration(c.span), F.gold(c.net, true)),
		c.complete and "All flows in the window are priced." or Money.Colorize(("%d item(s) in the window unpriced: incomplete."):format(#c.unpriced), "risk"),
	}
end

local function showRecent(R)
	local r = frame.recent
	r.label:SetText("Last 10m")
	if not R then
		r.value:SetText("")
		r.tip = nil
		return
	end
	local v, tip = recentPace(R)
	r.value:SetText(v)
	r.tip = tip
end

local function showBadge(R)
	local b = frame.badge
	if not R then
		b.text:SetText(Money.Colorize("Prices: --", "unknown"))
		b:SetEnabled(false)
		b.tip = { "No session: price coverage shows once a run records items." }
		return
	end
	b:SetEnabled(true)
	local c = R.coverage
	local n = #c.issues
	if n == 0 then
		b.text:SetText(Money.Colorize("Prices: OK", "gain"))
	else
		b.text:SetText(Money.Colorize(("Prices: %d issue%s"):format(n, n == 1 and "" or "s"), "risk"))
	end
	b.tip = {
		n == 0 and "Every item flow has a current price." or ("%d item(s) with price issues:"):format(n),
		("Unpriced %d, stale or undated quote %d, valued without a missing AH or DE price %d"):format(#c.unpriced, #c.stale, #c.gaps),
		Money.Colorize("Click to list them in the Items report", "unknown"),
	}
end

-- The first of the texts that fits fs, else the last one.
local function fitText(fs, texts)
	for i, t in ipairs(texts) do
		fs:SetText(t)
		if i == #texts or fs:GetStringWidth() <= fs:GetWidth() then
			return
		end
	end
end

-- Mini: state and time in the header, net per hour large, total below; the
-- recent pace, price coverage and item rates are on hover.
local function showMini(R)
	local b = frame.mini.body
	if not R then
		b.value:SetFontObject("GameFontHighlightLarge")
		b.value:SetText(Money.Colorize("No session", "unknown"))
		b.sub:SetText("Click to expand, then press Start")
		b.tip = { "No session yet", Money.Colorize("Click to expand the panel", "unknown") }
		return
	end
	local rate = F.goldRate(R.netPerHour) .. (R.complete and "" or Money.Colorize("*", "risk"))
	b.value:SetFontObject("GameFontHighlightLarge")
	b.value:SetText(rate)
	if b.value:GetStringWidth() > b.value:GetWidth() then
		b.value:SetFontObject("GameFontHighlight") -- a smaller font rather than a cut amount
	end
	local total = "Total " .. F.gold(R.net, true)
	local warming = R.warming and ("  " .. Money.Colorize("warming", "unknown")) or ""
	local incomplete = R.complete and "" or ("  " .. Money.Colorize("* incomplete", "risk"))
	fitText(b.sub, { total .. warming .. incomplete, total .. warming, F.gold(R.net, true) .. warming })
	local recent = recentPace(R)
	local tip = {
		"Est. net/h " .. rate .. ", total " .. F.gold(R.net, true),
		"Last 10m " .. recent,
		F.coverage(R),
	}
	local list = Panel.Items(R, main().Pins(), main().ItemInfo)
	for i = 1, math.min(#list, ITEM_LINES) do
		local e = list[i]
		tip[#tip + 1] = ("%s%s: %d (%s/h)"):format(e.pinned and (ns.UI.PIN .. " ") or "", e.name, e.qty, e.perHour and F.rate(e.perHour) or "--")
	end
	if #list > ITEM_LINES then
		tip[#tip + 1] = ("+%d more"):format(#list - ITEM_LINES)
	elseif #list == 0 then
		tip[#tip + 1] = "No items yet"
	end
	tip[#tip + 1] = Money.Colorize("Click to expand", "unknown")
	b.tip = tip
end

function Panel.Refresh()
	if not frame or not frame:IsShown() then
		return
	end
	dirty = false
	local cur = main().Current()
	local R = cur and main().Build(cur)
	local state = cur and cur.state
	frame.state:SetText(R and ("%s  %s"):format(STATE[state] or state, ns.Duration(R.active)) or "Idle")
	if Panel.Mode() == "mini" then
		showMini(R)
		return
	end
	frame.start:SetText(state == "recording" and "Pause" or (state == "paused" and "Resume" or "Start"))
	frame.stop:SetEnabled(cur ~= nil and state ~= "stopped")
	showRecent(R)
	showBadge(R)
	if not R then
		frame.headLabel:SetText("No session yet")
		frame.headValue:SetText("")
		frame.sub:SetText("Press Start; it records until you Stop.")
		frame.head.tip = nil
		showItems(nil)
		return
	end
	frame.headLabel:SetText("Est. net/h")
	frame.headValue:SetText(F.goldRate(R.netPerHour) .. (R.complete and "" or Money.Colorize("*", "risk")))
	local notes = {}
	if R.warming then
		notes[#notes + 1] = Money.Colorize("warming up", "unknown")
	end
	if not R.complete then
		notes[#notes + 1] = Money.Colorize("* incomplete", "risk")
	end
	frame.sub:SetText(("Total %s%s"):format(F.gold(R.net, true), #notes > 0 and ("  " .. table.concat(notes, ", ")) or ""))
	frame.head.tip = {
		"Estimated net value per active hour and in total this session: cash gained or spent plus items at their best vendor, AH or (for an enchanter) disenchant value, minus items used. An estimate, not completed sales; same figures as the full report.",
		F.coverage(R),
	}
	showItems(R)
end

-- Showing again only refreshes; it never starts, stops or resets a run.
function Panel.Show()
	if not frame then
		return
	end
	db.ui.panel.shown = true
	frame:Show()
	Panel.Refresh()
	ns.Fire("panel")
end

-- Switches between the Mini and Standard views of the same panel. It never
-- changes the run, its time or the panel's visibility and saved anchor.
function Panel.SetMode(mode)
	if not db or (mode ~= "mini" and mode ~= "standard") then
		return
	end
	db.ui.panel.mode = mode
	if frame then
		layout()
		Panel.Refresh()
	end
	ns.Fire("panel")
end

-- Back to the default anchor, shown or hidden; the saved position is cleared.
function Panel.ResetPosition()
	if not frame then
		return
	end
	db.ui.panel.point = nil
	frame:SetUserPlaced(false)
	place()
end

function Panel.IsShown()
	return frame ~= nil and frame:IsShown()
end

function Panel.Hide()
	if not frame then
		return
	end
	db.ui.panel.shown = false
	frame:Hide()
	ns.Fire("panel")
	local s = main().Current()
	if s and s.state == "recording" then
		ns.Print("Panel hidden; still recording. /lph shows it again.")
	end
end

function Panel.Init(database)
	db = database
	create()
	ns.On("changed", function()
		dirty = true
	end)
	ns.On("tick", function()
		if frame:IsShown() then
			local s = main().Current()
			if dirty or (s and s.state == "recording") then
				Panel.Refresh()
			end
		end
	end)
	if db.ui.panel.shown then
		frame:Show()
		Panel.Refresh()
	end
end
