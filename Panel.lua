local _, ns = ...

-- The session panel: the Mini and Normal steps of the Mini / Normal / Report
-- ladder on one frame. Normal shows the recording state, the estimated net per
-- hour and total, the last 10 minutes' net per hour, a price coverage badge
-- and the most valuable acquired items of the current session. Mini shows
-- state, time, net per hour and total (the rest on hover). Both views end in
-- the same Start/Pause/Resume, Stop and Clear icons, smaller on Mini. It reads
-- the same Report model as the report. Header + and - move one step along the ladder;
-- only one farming view is shown at a time.
local Panel = {}
ns.Panel = Panel

local Money, Report, F = ns.Money, ns.Report, ns.UI.Format

local frame, db
local dirty = true
local WIDTH, HEIGHT = 300, 202
local MINI_W, MINI_H = 232, 100
local MINI_BODY_H = 44 -- the metric body below the header; the control row is under it
local HEADER_BUTTON = 20 -- collapse, expand and settings icons; the close button is 24
local MINI_ICON, NORMAL_ICON = 20, 24 -- session icons: the same set, smaller on Mini
local ICON_GAP = 4
local ITEM_LINES = 3
local LIST_Y = -86 -- list header and price badge; item lines follow

local function main()
	return ns.Main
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

-- A small textured button with a hover label: the header's and Mini's.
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

-- Saving a run to history shifts the older runs; keep an open history view on
-- the run it showed.
local function keepHistoryView(fn)
	local before = #main().History()
	fn()
	local added = #main().History() - before
	if ns.UI.viewIndex and added > 0 then
		ns.UI.viewIndex = ns.UI.viewIndex + added
		ns.UI.Refresh()
	end
end

-- The one primary control of Normal and Mini: Start a run (archiving a stopped
-- one), Pause it while recording, Resume it while paused.
local function primary()
	local M = main()
	local cur = M.Current()
	if cur and cur.state == "recording" then
		act(M.Pause)
	elseif cur and cur.state == "paused" then
		act(M.Resume)
	else
		keepHistoryView(function()
			act(M.Start)
		end)
	end
end

local function stop()
	act(main().Stop)
end

local function clear()
	keepHistoryView(function()
		act(main().Clear)
	end)
end

-- Session icon art: the client's square button, play arrow and refresh
-- arrows, with pause bars and the stop square drawn on the square button.
local SQUARE = {
	up = "Interface\\Buttons\\UI-SquareButton-Up",
	down = "Interface\\Buttons\\UI-SquareButton-Down",
	disabled = "Interface\\Buttons\\UI-SquareButton-Disabled",
}
local PLAY = {
	up = "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up",
	down = "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Down",
}

local GOLD = { 1, 0.82, 0 }
local WHITE = { 1, 1, 1 }

-- Gold rectangles { x, y, w, h } about the button's centre, drawn for a
-- 20-unit icon and scaled to the button.
local function glyph(b, rects)
	local parts = {}
	local k = b:GetWidth() / MINI_ICON
	for i, r in ipairs(rects) do
		local t = b:CreateTexture(nil, "OVERLAY")
		t:SetColorTexture(1, 1, 1)
		t:SetSize(r[3] * k, r[4] * k)
		t:SetPoint("CENTER", b, "CENTER", r[1] * k, r[2] * k)
		t.color = GOLD
		t:SetVertexColor(unpack(GOLD))
		parts[i] = t
	end
	return parts
end

-- Enables a session icon and greys its glyph while disabled.
local function setIconEnabled(b, on)
	b:SetEnabled(on)
	for _, t in ipairs(b.glyph) do
		t:SetDesaturated(not on)
		if on then
			t:SetVertexColor(unpack(t.color))
		else
			t:SetVertexColor(0.5, 0.5, 0.5)
		end
	end
end

function Panel.Mode()
	return db and db.ui.panel.mode or "standard"
end

-- One view's Start/Pause/Resume, Stop and Clear icons along the bottom, below
-- its body and clear of the header. Both views get the same set and handlers;
-- `size` is the only difference. Hover labels come from showControls().
local function sessionIcons(view, size)
	local function control(x, onClick)
		local b = CreateFrame("Button", nil, view)
		b:SetSize(size, size)
		b:SetNormalTexture(SQUARE.up)
		b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		b:SetPushedTexture(SQUARE.down)
		b:SetDisabledTexture(SQUARE.disabled)
		b:SetScript("OnClick", onClick)
		hover(b)
		b:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 8 + x * (size + ICON_GAP), 8)
		b:SetMotionScriptsWhileDisabled(true) -- disabled icons still explain themselves
		return b
	end
	view.start = control(0, primary)
	view.start.glyph = glyph(view.start, { { -3, 0, 3, 10 }, { 3, 0, 3, 10 } }) -- pause bars
	view.stop = control(1, stop)
	view.stop.glyph = glyph(view.stop, { { 0, 0, 9, 9 } })
	view.clear = control(2, clear)
	local reset = view.clear:CreateTexture(nil, "OVERLAY")
	reset:SetTexture("Interface\\Buttons\\UI-RefreshButton")
	reset:SetSize(size * 0.6, size * 0.6)
	reset:SetPoint("CENTER", view.clear, "CENTER", 0, 0)
	reset.color = WHITE
	view.clear.glyph = { reset }
end

local function createMini()
	local mini = CreateFrame("Frame", nil, frame)
	mini:SetAllPoints(frame)
	-- The metric body expands to Normal; it sits below the drag header.
	local body = CreateFrame("Button", nil, mini)
	body:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -24)
	body:SetSize(MINI_W - 16, MINI_BODY_H)
	body.value = text(body, "GameFontHighlightLarge", 0, -1, MINI_W - 16)
	body.sub = text(body, "GameFontHighlightSmall", 0, -24, MINI_W - 16)
	hover(body)
	body:SetScript("OnClick", function()
		Panel.SetMode("standard")
	end)
	mini.body = body
	sessionIcons(mini, MINI_ICON)
	frame.mini = mini
end

local EXPAND_TIP = {
	mini = { "Expand to Normal", "Recent pace, price coverage and top items" },
	standard = { "Expand to Report", "The report of the current run" },
}

-- Shows the saved view; the anchor, visibility and run are left as they are.
-- Header, left to right: state and time (the drag region), then -, +, the
-- settings gear and X. Mini has no -.
local function layout()
	local mini = Panel.Mode() == "mini"
	frame:SetSize(mini and MINI_W or WIDTH, mini and MINI_H or HEIGHT)
	frame.std:SetShown(not mini)
	frame.mini:SetShown(mini)
	frame.collapse:SetShown(not mini)
	frame.expand.tip = EXPAND_TIP[Panel.Mode()]
	local right = 2 + 24 + HEADER_BUTTON * (mini and 2 or 3) + 4
	frame.state:SetWidth((mini and MINI_W or WIDTH) - 8 - right)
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

	-- Normal view widgets; anchored to the frame, shown and hidden together.
	local std = CreateFrame("Frame", nil, frame)
	std:SetAllPoints(frame)
	frame.std = std

	frame.state = text(frame, "GameFontHighlightSmall", 8, -9, WIDTH - 8) -- width set by layout()

	frame.close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	frame.close:SetSize(24, 24)
	frame.close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2, -2)
	frame.close:SetScript("OnClick", function()
		Panel.Hide()
	end)
	frame.close.tip = { "Hide panel", "Recording continues; /lph shows it again" }
	hover(frame.close)
	frame.settings = iconButton(frame, "Interface\\Icons\\INV_Misc_Gear_01", { "Settings", "Prices, panel view and position" }, function()
		ns.Config.Show()
	end)
	frame.settings:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2 - 24, -4)
	-- One step along Mini / Normal / Report; the hover names the destination.
	frame.expand = iconButton(frame, "Interface\\Buttons\\UI-PlusButton-Up", nil, function()
		if Panel.Mode() == "mini" then
			Panel.SetMode("standard")
		else
			ns.UI.OpenReport()
		end
	end)
	frame.expand:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2 - 24 - HEADER_BUTTON, -4)
	frame.collapse = iconButton(frame, "Interface\\Buttons\\UI-MinusButton-Up", { "Collapse to Mini", "Net per hour, total and session buttons" }, function()
		Panel.SetMode("mini")
	end)
	frame.collapse:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2 - 24 - HEADER_BUTTON * 2, -4)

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
		local m = CreateFrame("Frame", nil, std)
		m:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, LIST_Y - 16 - (i - 1) * 17)
		m:SetSize(WIDTH - 20, 16)
		m.icon = m:CreateTexture(nil, "ARTWORK")
		m.icon:SetSize(14, 14)
		m.icon:SetPoint("LEFT", m, "LEFT", 0, 0)
		m.name = text(m, "GameFontHighlight", 18, -2, WIDTH - 20 - 18 - 70)
		m.rate = text(m, "GameFontHighlight", WIDTH - 20 - 70, -2, 70, "RIGHT")
		hover(m)
		frame.items[i] = m
	end
	local more = CreateFrame("Frame", nil, std)
	more:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, LIST_Y - 16 - ITEM_LINES * 17)
	more:SetSize(WIDTH - 20, 14)
	more.text = text(more, "GameFontDisableSmall", 18, -1, WIDTH - 20 - 18)
	hover(more)
	frame.more = more

	sessionIcons(std, NORMAL_ICON)
	frame.start, frame.stop, frame.clear = std.start, std.stop, std.clear

	createMini()
	layout()
	frame:Hide()
end

------------------------------------------------------------------------------
-- Refresh
------------------------------------------------------------------------------

local function itemTip(e)
	local tip = { e.name, ("Acquired %d (%s/h)"):format(e.qty, F.rate(e.perHour)) }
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
	return tip
end

local function showItems(R)
	local list = R and Report.Acquired(R) or {}
	for i, m in ipairs(frame.items) do
		local e = list[i]
		if e then
			local tex = icon(e.itemID)
			m.icon:SetTexture(tex)
			m.icon:SetShown(tex ~= nil)
			m.name:SetText(e.name)
			local r = e.perHour and (F.rate(e.perHour) .. "/h") or "--"
			if e.unknown > 0 then
				r = r .. Money.Colorize("*", "risk") -- value partly or wholly unknown
			end
			m.rate:SetText(r)
			m.tip = itemTip(e)
			m:Show()
		elseif i == 1 and R then
			m.icon:Hide()
			m.name:SetText(Money.Colorize("No items yet", "unknown"))
			m.rate:SetText("")
			m.tip = nil
			m:Show()
		else
			m.tip = nil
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
		b.sub:SetText("Click play below to start recording")
		b.tip = { "No session yet", Money.Colorize("Click to expand to Normal", "unknown") }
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
	local list = Report.Acquired(R)
	for i = 1, math.min(#list, ITEM_LINES) do
		local e = list[i]
		tip[#tip + 1] = ("%s: %d (%s/h)"):format(e.name, e.qty, e.perHour and F.rate(e.perHour) or "--")
	end
	if #list > ITEM_LINES then
		tip[#tip + 1] = ("+%d more"):format(#list - ITEM_LINES)
	elseif #list == 0 then
		tip[#tip + 1] = "No items yet"
	end
	tip[#tip + 1] = Money.Colorize("Click to expand to Normal", "unknown")
	b.tip = tip
end

local PRIMARY = {
	recording = { "Pause", "Time and flows are excluded until you resume" },
	paused = { "Resume", "Continue recording this run" },
	stopped = { "Start", "Save the stopped run to history and record a new one" },
	idle = { "Start", "Record a new run until you stop it" },
}

-- The one action state both views show: hover labels and what is enabled.
local function actions(cur)
	local state = cur and cur.state
	local active = state == "recording" or state == "paused"
	return {
		pausing = state == "recording",
		primary = PRIMARY[state or "idle"],
		stop = active,
		stopTip = { "Stop", active and "End the run and freeze its final figures" or "No run is recording or paused" },
		clear = cur ~= nil,
		clearTip = { "Clear", cur and "Save the session to history and return to Idle; history is kept" or "No session to clear",
			active and "Stops the run first" or nil },
	}
end

-- Normal's and Mini's session icons, both kept current whichever is shown.
local function showControls(cur)
	local a = actions(cur)
	for _, view in ipairs({ frame.std, frame.mini }) do
		-- The primary: the play arrow for Start and Resume, pause bars while recording.
		local art = a.pausing and SQUARE or PLAY
		view.start:SetNormalTexture(art.up)
		view.start:SetPushedTexture(art.down)
		for _, t in ipairs(view.start.glyph) do
			t:SetShown(a.pausing)
		end
		view.start.tip = a.primary
		setIconEnabled(view.stop, a.stop)
		view.stop.tip = a.stopTip
		setIconEnabled(view.clear, a.clear)
		view.clear.tip = a.clearTip
	end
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
	showControls(cur)
	if Panel.Mode() == "mini" then
		showMini(R)
		return
	end
	showRecent(R)
	showBadge(R)
	if not R then
		frame.headLabel:SetText("No session yet")
		frame.headValue:SetText("")
		frame.sub:SetText("Press play below; it records until you Stop.")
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
		"Estimated net value per active hour and in total this session: cash gained or spent plus items at their best vendor, AH or (for an enchanter) disenchant value, minus items used. An estimate, not completed sales; same figures as the report.",
		F.coverage(R),
	}
	showItems(R)
end

-- Shows the panel in its saved view in place of the report. Showing again only
-- refreshes; it never starts, stops or resets a run.
function Panel.Show()
	if not frame then
		return
	end
	ns.UI.Hide()
	db.ui.panel.shown = true
	frame:Show()
	Panel.Refresh()
	ns.Fire("panel")
end

-- Switches between the Mini and Normal views of the same panel. It never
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

-- quiet: a move to another farming view, so no recording-continues note.
function Panel.Hide(quiet)
	if not frame then
		return
	end
	db.ui.panel.shown = false
	frame:Hide()
	ns.Fire("panel")
	local s = main().Current()
	if not quiet and s and s.state == "recording" then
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
