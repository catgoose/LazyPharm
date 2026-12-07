local _, ns = ...

-- The session panel: the Mini and Normal steps of the Mini / Normal / Report
-- ladder on one frame. Normal shows the recording state, the estimated net per
-- hour and total, the last 10 minutes' net per hour, a price coverage badge and
-- the most valuable acquired items of the current session. Mini shows state,
-- time, net per hour and total side by side (the rest on hover). Both
-- views end in the same Start/Pause/Resume, Stop and Clear icons, smaller on
-- Mini, then the pace trend arrow, its 1m / 5m / 10m window button and the
-- graph button. Each view's graph button opens its own graph below its body: a
-- saved height below Normal, a fixed compact one below Mini. They read the same
-- Report model as the report. Header + and - move one step along the ladder;
-- only one farming view is shown at a time. The corner grip resizes the shown
-- view; Mini and Normal each keep their own saved size without their graph (see
-- Store).
local Panel = {}
ns.Panel = Panel

local Money, Report, F = ns.Money, ns.Report, ns.UI.Format

local frame, db
local graphs = {} -- [mode] = that view's graph, created when first opened
local dirty = true
local SIZES = ns.Store.SIZES -- defaults and minimums of Mini, Normal and the graph
local HEADER_BUTTON = 20 -- collapse, expand and settings icons; the close button is 24
local MINI_ICON, NORMAL_ICON = 20, 24 -- session icons: the same set, smaller on Mini
local ICON_GAP = 4
local FOOTER_H = 32 -- the control row and its margins; Normal's body or the graph ends above it
-- Top items: one line per item, the icon and name, then Each, Total and
-- Items/h right-aligned under the list header's column labels. The columns
-- fit the narrowest Normal beside the scroll bar: 300 - 20 - 10 = ROW_MIN.
-- Wider rows give the name NAME_GROW more, then the money columns up to
-- MONEY_GROW each, then the name the rest. Row height never changes.
local ITEM_STEP = 17
local ICON_W, NAME_MIN, COL_GAP = 18, 80, 4 -- the icon and its gap; the name
local EACH_W, TOTAL_W, RATE_W = 54, 60, 46
local ROW_MIN = ICON_W + NAME_MIN + 3 * COL_GAP + EACH_W + TOTAL_W + RATE_W
local NAME_GROW, MONEY_GROW = 100, 60
local TITLE_W = 34 -- the list title; the price indicator follows it
local MORE_H = 14 -- the list's range line, shown when not every item fits
local SCROLL_W = 10 -- the list's scroll bar and its gap
local LIST_Y = -86 -- list header: title, price indicator and column labels
local ITEMS_Y = LIST_Y - 16 -- the first item line
-- Graph profiles: Normal's labelled drawer and Mini's compact one, with only
-- the time endpoints and the zero line; Mini's figures are on hover.
local GRAPH = {
	standard = { inset = 10, plot = { left = 52, right = 4, top = 16, bottom = 14 }, full = true },
	mini = { inset = 8, plot = { left = 0, right = 0, top = 2, bottom = 12 } },
}
local TIP_ROWS = 8 -- change rows in a graph hover
local STATUS_X = 24 -- Mini's elapsed time, right of the status icon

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
local STATUS_NAME = { recording = "Recording", paused = "Paused", stopped = "Stopped", idle = "Idle" }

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

local function ownsTip(owner)
	return GameTooltip ~= nil and GameTooltip.IsOwned ~= nil and GameTooltip:IsOwned(owner)
end

-- OnHide of a hover owner: its tooltip goes with it.
local function dropTip(self)
	if ownsTip(self) then
		hideTooltip()
	end
end

-- What a tip shows, to tell whether an open hover changed.
local function tipText(tip)
	local out = {}
	for i, l in ipairs(tip) do
		out[i] = type(l) ~= "table" and l or l[2] and (l[1] .. "\t" .. l[2]) or l[1]
	end
	return table.concat(out, "\n")
end

-- Hovering owner shows the lines in owner.tip, if any: a string is a wrapped
-- line, a { label, value } pair a quiet label with its value right-aligned.
local function hover(owner)
	owner.tipShown = false
	owner:EnableMouse(true)
	owner:SetScript("OnEnter", function(self)
		if GameTooltip and self.tip then
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			for _, l in ipairs(self.tip) do
				if type(l) == "table" then
					GameTooltip:AddDoubleLine(l[1], l[2], 0.75, 0.75, 0.75, 1, 1, 1)
				else
					GameTooltip:AddLine(l, 1, 1, 1, true)
				end
			end
			GameTooltip:Show()
			self.tipShown = tipText(self.tip)
		end
	end)
	owner:SetScript("OnLeave", hideTooltip)
end

-- An open hover follows its owner's new lines (a pending value's dots, a
-- changed state); an unchanged one is left alone.
local function retip(owner)
	if not ownsTip(owner) then
		return
	end
	if not owner.tip then
		hideTooltip()
	elseif tipText(owner.tip) ~= owner.tipShown then
		owner:GetScript("OnEnter")(owner)
	end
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

-- Places a widget's top-left corner at (x, y) from parent's, at width w.
local function at(widget, parent, x, y, w)
	widget:ClearAllPoints()
	widget:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
	if w then
		widget:SetWidth(w)
	end
end

local function text(parent, font, x, y, width, justify)
	local fs = parent:CreateFontString(nil, "OVERLAY", font)
	at(fs, parent, x, y, width)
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

-- Pace trend window in seconds, shared by Mini, Normal, the graph and the report.
function Panel.Window()
	return db and db.ui.panel.window or 300
end

-- Whether Normal's graph is open; Mini's is remembered separately.
function Panel.GraphOpen()
	return db ~= nil and db.ui.panel.graph == true
end

function Panel.MiniGraphOpen()
	return db ~= nil and db.ui.panel.miniGraph == true
end

-- Whether the graph of view `mode` is open.
local function graphOpen(mode)
	if mode == "mini" then
		return Panel.MiniGraphOpen()
	end
	return Panel.GraphOpen()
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

-- Bar-chart glyph for the graph button, drawn like the session icons' glyphs.
local CHART_GLYPH = { { -4, -2.5, 2, 5 }, { 0, -1, 2, 8 }, { 4, 0.5, 2, 11 } }

-- The rest of one view's control row, right of the session icons: the pace
-- trend (arrow and change), its window button and the graph button, which
-- opens or closes that view's own graph. Placed by placeTrend().
local function trendControls(view, size, mini)
	view.iconSize, view.windowWidth, view.arrowSize = size, mini and 26 or 30, mini and 10 or 12
	local g = CreateFrame("Button", nil, view)
	g:SetSize(size, size)
	g:SetNormalTexture(SQUARE.up)
	g:SetPushedTexture(SQUARE.down)
	g:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	g.glyph = glyph(g, CHART_GLYPH)
	g:SetScript("OnClick", function()
		if mini then
			Panel.SetMiniGraph(not Panel.MiniGraphOpen())
		else
			Panel.SetGraph(not Panel.GraphOpen())
		end
	end)
	hover(g)
	view.graphButton = g
	local ww = view.windowWidth
	local w = CreateFrame("Button", nil, view)
	w:SetSize(ww, size)
	w:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	w.text = text(w, "GameFontNormalSmall", 0, -math.floor((size - 10) / 2), ww, "CENTER")
	w:SetScript("OnClick", function()
		Panel.CycleWindow()
	end)
	hover(w)
	view.window = w
	local t = CreateFrame("Frame", nil, view)
	local a = view.arrowSize
	t.arrow = t:CreateTexture(nil, "ARTWORK")
	t.arrow:SetSize(a, a)
	t.arrow:SetPoint("LEFT", t, "LEFT", 0, 0)
	t.flat = t:CreateTexture(nil, "ARTWORK")
	t.flat:SetColorTexture(1, 1, 1)
	t.flat:SetVertexColor(0.6, 0.6, 0.6)
	t.flat:SetSize(a - 2, 2)
	t.flat:SetPoint("LEFT", t, "LEFT", 1, 0)
	t.text = text(t, "GameFontHighlightSmall", a + 3, -math.floor((size - 10) / 2), 0)
	hover(t)
	view.trend = t
end

-- Window and graph buttons at the right, left of the corner grip; the trend
-- takes the width between them and the session icons.
local function placeTrend(view, width)
	local size, ww, a = view.iconSize, view.windowWidth, view.arrowSize
	local right = width - ns.UI.GRIP_SPACE
	view.graphButton:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", right - size, 8)
	view.window:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", right - size - ICON_GAP - ww, 8)
	local x0 = 8 + 3 * (size + ICON_GAP)
	local tw = right - size - ICON_GAP - ww - ICON_GAP - x0
	local t = view.trend
	t:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", x0, 8)
	t:SetSize(tw, size)
	t.text:SetWidth(tw - a - 3)
end

-- Mini's run status, left of its elapsed time: a steady green dot while
-- recording, amber pause bars, a grey square when stopped, a hollow grey
-- circle when idle. Its hover names the state; dragging it moves the panel.
local DISC = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local function createStatus(handle)
	local st = CreateFrame("Frame", nil, frame)
	st:SetSize(16, 16)
	st:SetPoint("TOPLEFT", frame, "TOPLEFT", 5, -5)
	st:SetFrameLevel(handle:GetFrameLevel() + 1)
	local function part(w, h, x, rgb, tex)
		local t = st:CreateTexture(nil, "ARTWORK")
		if tex then
			t:SetTexture(tex)
		else
			t:SetColorTexture(1, 1, 1)
		end
		t:SetVertexColor(unpack(rgb))
		t:SetSize(w, h)
		t:SetPoint("CENTER", st, "CENTER", x, 0)
		return t
	end
	local grey = { 0.6, 0.6, 0.6 }
	st.parts = {
		recording = { part(10, 10, 0, { 0.2, 0.87, 0.2 }, DISC) },
		paused = { part(3, 9, -2.5, { 1, 0.8, 0.2 }), part(3, 9, 2.5, { 1, 0.8, 0.2 }) },
		stopped = { part(8, 8, 0, grey) },
		idle = { part(10, 10, 0, grey, DISC), part(6, 6, 0, { 0.05, 0.05, 0.05 }, DISC) },
	}
	hover(st)
	st:RegisterForDrag("LeftButton")
	st:SetScript("OnDragStart", handle:GetScript("OnDragStart"))
	st:SetScript("OnDragStop", handle:GetScript("OnDragStop"))
	frame.status = st
end

local function createMini()
	local mini = CreateFrame("Frame", nil, frame)
	mini:SetAllPoints(frame)
	-- The metric body: a click expands to Normal. It sits below the drag
	-- header and takes the height above the control row. Sized by reflow(),
	-- its figures placed by renderMini().
	local body = CreateFrame("Button", nil, mini)
	body:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -24)
	body.rateLabel = text(body, "GameFontDisableSmall", 0, 0, 0)
	body.totalLabel = text(body, "GameFontDisableSmall", 0, 0, 0)
	body.rateLabel:SetText("Per hour")
	body.totalLabel:SetText("Net total")
	body.value = text(body, "GameFontHighlightLarge", 0, 0, 0) -- the rate, or "No session"
	body.sub = text(body, "GameFontHighlightLarge", 0, 0, 0) -- the net total, or the start hint
	hover(body)
	body:RegisterForClicks("LeftButtonUp")
	body:SetScript("OnClick", function()
		Panel.SetMode("standard")
	end)
	mini.body = body
	-- Expanding or hiding takes the body's hover with it.
	mini:SetScript("OnHide", function()
		dropTip(body)
	end)
	sessionIcons(mini, MINI_ICON)
	trendControls(mini, MINI_ICON, true)
	frame.mini = mini
end

local bucketTip

-- One view's graph: plot, axis labels, partial shading, loot and expense
-- markers and one hover region per Report.Timeline bucket. Line segments are
-- created as they are first needed. Built the first time the view's graph
-- opens; placeGraph() sizes it. Mini's has no title, scale or previous-window
-- label.
local function createGraph(view, mode)
	local P = GRAPH[mode]
	local g = CreateFrame("Frame", nil, view)
	g.profile, g.full = P, P.full == true
	g.shows = {} -- R and tl: the report and timeline shown
	local plot = CreateFrame("Frame", nil, g)
	plot:SetPoint("TOPLEFT", g, "TOPLEFT", P.plot.left, -P.plot.top)
	g.plot = plot
	local bg = plot:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints(plot)
	bg:SetColorTexture(1, 1, 1, 0.05)
	-- Time without a full window of covered recording.
	g.missing = plot:CreateTexture(nil, "BORDER")
	g.missing:SetColorTexture(0.5, 0.5, 0.5, 0.2)
	g.note = text(plot, "GameFontDisableSmall", 4, -4, 0)
	g.zero = plot:CreateTexture(nil, "ARTWORK")
	g.zero:SetColorTexture(0.75, 0.75, 0.75, 0.7)
	g.xLeft = text(g, "GameFontDisableSmall", 0, 0, 60)
	g.xRight = text(g, "GameFontDisableSmall", 0, 0, 60, "RIGHT")
	if g.full then
		local left = P.plot.left
		g.title = text(g, "GameFontNormalSmall", 0, -1, 0)
		g.prev = plot:CreateTexture(nil, "ARTWORK")
		g.prev:SetColorTexture(0.45, 0.65, 1, 0.9)
		g.prevLabel = text(plot, "GameFontDisableSmall", 0, 0, 90, "RIGHT")
		g.yHi = text(g, "GameFontDisableSmall", 0, -P.plot.top, left - 4, "RIGHT")
		g.yZero = text(g, "GameFontDisableSmall", 0, 0, left - 4, "RIGHT")
		g.yLo = text(g, "GameFontDisableSmall", 0, 0, left - 4, "RIGHT")
		g.xMid = text(g, "GameFontDisableSmall", 0, 0, 60, "CENTER")
	end
	g.lines, g.hits, g.shade, g.up, g.down = {}, {}, {}, {}, {}
	for j = 1, Report.BUCKETS do
		local sh = plot:CreateTexture(nil, "BORDER")
		sh:SetColorTexture(1, 0.8, 0.2, 0.15)
		g.shade[j] = sh
		local up = plot:CreateTexture(nil, "OVERLAY")
		up:SetColorTexture(0.2, 0.87, 0.2)
		up:SetSize(4, 4)
		g.up[j] = up
		local down = plot:CreateTexture(nil, "OVERLAY")
		down:SetColorTexture(1, 0.33, 0.27)
		down:SetSize(4, 4)
		g.down[j] = down
		local hit = CreateFrame("Frame", nil, plot)
		hit:EnableMouse(true)
		hit.bucket, hit.chart, hit.pending = j, g, false
		hit:SetScript("OnEnter", bucketTip)
		hit:SetScript("OnLeave", hideTooltip)
		g.hits[j] = hit
	end
	g:SetScript("OnHide", function()
		for _, h in ipairs(g.hits) do
			dropTip(h)
		end
	end)
	graphs[mode] = g
	view.graph = g
	if mode == "standard" then
		frame.graph = g
	end
	return g
end

-- Graph g below its view's body (base high) in a window w wide, ext of it
-- below the body. Moves the existing widgets; nothing is created.
local function placeGraph(g, w, base, ext)
	local P = g.profile
	local gw, gh = w - 2 * P.inset, ext - 4
	at(g, frame, P.inset, -(base - FOOTER_H))
	g:SetSize(gw, gh)
	local pw, ph = gw - P.plot.left - P.plot.right, gh - P.plot.top - P.plot.bottom
	g.plot:SetSize(pw, ph)
	g.pw, g.ph = pw, ph
	g.note:SetWidth(pw - 8)
	local xy = -(P.plot.top + ph + 2)
	at(g.xLeft, g, P.plot.left, xy)
	at(g.xRight, g, P.plot.left + pw - 60, xy)
	if g.full then
		g.title:SetWidth(gw)
		at(g.yLo, g, 0, -(P.plot.top + ph - 10))
		at(g.xMid, g, P.plot.left + pw / 2 - 30, xy)
	end
	local hw = pw / Report.BUCKETS
	for j = 1, Report.BUCKETS do
		local x = (j - 1) * hw
		at(g.shade[j], g.plot, x, 0)
		g.shade[j]:SetSize(hw, ph)
		at(g.up[j], g.plot, x + hw / 2 - 2, -1)
		g.down[j]:ClearAllPoints()
		g.down[j]:SetPoint("BOTTOMLEFT", g.plot, "BOTTOMLEFT", x + hw / 2 - 2, 1)
		at(g.hits[j], g.plot, x, 0)
		g.hits[j]:SetSize(hw, ph)
	end
end

local EXPAND_TIP = {
	mini = { "Expand to Normal", "Recent pace, price coverage and top items" },
	standard = { "Expand to Report", "The report of the current run" },
}

local renderItems, renderMini, drawGraph -- defined with the refresh code
local ext = 0 -- the open graph's height below the shown view's body, fixed while a drag lasts
-- Normal's top items list: the room below its header and above the control
-- row, its width, and the index before the first item shown.
local listRoom, listWidth, offset = 0, 0, 0

local function scrollItems(_, delta)
	offset = offset - delta
	renderItems()
end

-- Moves and sizes the shown view's widgets to a w x h window, from cached
-- display data: called on every step of a drag, so nothing is rebuilt.
local function reflow(w, h)
	local mode = Panel.Mode()
	local mini = mode == "mini"
	local right = 2 + 24 + HEADER_BUTTON * (mini and 2 or 3) + 4
	local x = mini and STATUS_X or 8
	at(frame.state, frame, x, -9, w - x - right)
	frame.handle:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -right, 0)
	local graph = graphOpen(mode) and graphs[mode]
	local body = graph and h - ext or h
	if graph then
		placeGraph(graph, w, body, ext)
	end
	if mini then
		frame.mini.body:SetSize(w - 16, body - 24 - FOOTER_H)
		renderMini()
		placeTrend(frame.mini, w)
		if graph then
			drawGraph(graph)
		end
		return
	end
	local cw = w - 20
	frame.head:SetSize(cw, 36)
	frame.headValue:SetWidth(cw - 80)
	frame.sub:SetWidth(cw)
	frame.recent:SetSize(cw, 14)
	frame.recent.value:SetWidth(cw - 80)
	-- The item list fills the body above the control row.
	listRoom, listWidth = body + ITEMS_Y - FOOTER_H - 3, cw
	frame.more:SetSize(cw, MORE_H)
	frame.more.text:SetWidth(cw - 18)
	renderItems()
	placeTrend(frame.std, w)
	if graph then
		drawGraph(graph)
	end
end

-- Shows the saved view at its saved size, fitted to the screen without
-- saving the fit; the anchor, visibility and run are left as they are.
-- Header, left to right: state and time (the drag region), then -, +, the
-- settings gear and X. Mini has no -.
local function layout()
	local mode = Panel.Mode()
	local mini = mode == "mini"
	local view = mini and frame.mini or frame.std
	local graph = graphOpen(mode)
	if graph and not graphs[mode] then
		createGraph(view, mode)
	end
	local UI, p = ns.UI, db.ui.panel
	local maxW, maxH = UI.ScreenMax(frame)
	local d, saved = SIZES[mode], p[mode]
	-- With the graph open, Normal's saved graph height is fitted to leave room
	-- for its minimum body; Mini's is fixed. The body takes the rest.
	ext = 0
	if graph then
		ext = mini and SIZES.miniGraph or UI.Clamp(p.graphHeight, SIZES.graph, maxH - d.h)
	end
	local w = UI.Clamp(saved.w, d.w, maxW)
	local h, minH = UI.Clamp(saved.h, d.h, maxH - ext) + ext, d.h + ext
	UI.SetBounds(frame, d.w, minH, maxW, maxH)
	for m, g in pairs(graphs) do
		g:SetShown(m == mode and graph)
	end
	frame.std:SetShown(not mini)
	frame.mini:SetShown(mini)
	frame.status:SetShown(mini)
	frame.collapse:SetShown(not mini)
	frame.expand.tip = EXPAND_TIP[mode]
	frame:SetSize(w, h)
	reflow(w, h)
end

-- A finished drag: the shown view's new size. With the graph open the height
-- change goes to the view's body; the graph keeps its height.
local function sized()
	local p, Dim = db.ui.panel, ns.Store.Dimension
	local mode = Panel.Mode()
	local w, h = frame:GetWidth(), frame:GetHeight()
	p[mode].w = Dim(w, SIZES[mode].w)
	p[mode].h = Dim(h - ext, SIZES[mode].h)
	savePosition()
	layout()
	Panel.Refresh()
end

-- Right-click on the grip: the shown view back to its default size (Normal
-- with the graph open: the graph too; Mini's is fixed). Position and other
-- views are kept.
local function resetSize()
	local p, mode = db.ui.panel, Panel.Mode()
	p[mode] = { w = SIZES[mode].w, h = SIZES[mode].h }
	if mode == "standard" and Panel.GraphOpen() then
		p.graphHeight = SIZES.graph
	end
	layout()
	Panel.Refresh()
end

local function create()
	graphs = {}
	frame = CreateFrame("Frame", "LazyPharmPanel", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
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
	createStatus(handle)
	-- Hiding the panel takes a graph or Mini hover with it.
	frame:SetScript("OnHide", function()
		dropTip(frame.mini.body)
		for _, g in pairs(graphs) do
			for _, h in ipairs(g.hits) do
				dropTip(h)
			end
		end
	end)

	-- Normal view widgets; anchored to the frame, shown and hidden together.
	local std = CreateFrame("Frame", nil, frame)
	std:SetAllPoints(frame)
	frame.std = std

	frame.state = text(frame, "GameFontHighlightSmall", 8, -9, 0) -- width set by reflow()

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

	-- Normal's widths follow the window: see reflow().
	-- Headline: estimated net per hour, the report's figure.
	local head = CreateFrame("Frame", nil, std)
	head:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -30)
	frame.headLabel = text(head, "GameFontNormal", 0, -2, 80)
	frame.headValue = text(head, "GameFontHighlightLarge", 80, 0, 0, "RIGHT")
	frame.sub = text(head, "GameFontHighlightSmall", 0, -21, 0)
	hover(head)
	frame.head = head

	-- Recent pace: the last 10 minutes of active recording time.
	local recent = CreateFrame("Frame", nil, std)
	recent:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -66)
	recent.label = text(recent, "GameFontNormalSmall", 0, -1, 80)
	recent.value = text(recent, "GameFontHighlightSmall", 80, -1, 0, "RIGHT")
	hover(recent)
	frame.recent = recent

	frame.listLabel = text(std, "GameFontNormalSmall", 10, LIST_Y, TITLE_W)
	frame.listLabel:SetText("Items")

	-- Price coverage indicator after the list title: opens the Items report
	-- filtered to price issues. Placed and fitted by renderItems().
	local badge = CreateFrame("Button", nil, std)
	badge:SetHeight(14)
	badge.text = text(badge, "GameFontNormalSmall", 0, -1, 0)
	badge.texts = { "" }
	hover(badge)
	badge:SetScript("OnClick", function()
		ns.UI.OpenPriceIssues()
	end)
	frame.badge = badge

	-- Top items: rows reused over a clipped viewport, created as the viewport
	-- first needs them (see renderItems), and a bar when not all of them fit.
	-- The mouse wheel scrolls anywhere over the list.
	local list = CreateFrame("Frame", nil, std)
	at(list, frame, 10, ITEMS_Y)
	if list.SetClipsChildren then
		list:SetClipsChildren(true)
	end
	list:EnableMouseWheel(true)
	list:SetScript("OnMouseWheel", scrollItems)
	frame.list = list
	frame.items = {}
	-- Column labels in the list header; placed by renderItems().
	local cols = {}
	for _, k in ipairs({ "each", "total", "rate" }) do
		cols[k] = text(std, "GameFontNormalSmall", 0, LIST_Y, 0, "RIGHT")
	end
	cols.each:SetText("Each")
	cols.total:SetText("Total")
	frame.cols = cols
	local bar = CreateFrame("Slider", nil, std)
	bar:SetOrientation("VERTICAL")
	bar:SetWidth(SCROLL_W - 2)
	local track = bar:CreateTexture(nil, "BACKGROUND")
	track:SetAllPoints(bar)
	track:SetColorTexture(1, 1, 1, 0.08)
	local thumb = bar:CreateTexture(nil, "OVERLAY")
	thumb:SetColorTexture(0.8, 0.8, 0.8, 0.6)
	thumb:SetSize(SCROLL_W - 2, 16)
	bar:SetThumbTexture(thumb)
	bar:SetValueStep(1)
	if bar.SetObeyStepOnDrag then
		bar:SetObeyStepOnDrag(true)
	end
	bar:EnableMouse(true)
	bar:EnableMouseWheel(true)
	bar:SetScript("OnMouseWheel", scrollItems)
	bar:SetScript("OnValueChanged", function(self, v)
		if not self.syncing and math.floor(v + 0.5) ~= offset then
			offset = math.floor(v + 0.5)
			renderItems()
		end
	end)
	bar:Hide()
	frame.itemBar = bar
	local more = CreateFrame("Frame", nil, std)
	more.text = text(more, "GameFontDisableSmall", 18, -1, 0)
	hover(more)
	more:EnableMouseWheel(true)
	more:SetScript("OnMouseWheel", scrollItems)
	frame.more = more

	sessionIcons(std, NORMAL_ICON)
	trendControls(std, NORMAL_ICON, false)
	frame.start, frame.stop, frame.clear = std.start, std.stop, std.clear

	createMini()
	frame.grip = ns.UI.Grip(frame, sized, resetSize)
	-- A drag reflows the shown view at each size step; the end saves it.
	frame:SetScript("OnSizeChanged", function(_, w, h)
		if ns.UI.IsSizing(frame) then
			reflow(w or frame:GetWidth(), h or frame:GetHeight())
		end
	end)
	-- A changed screen or UI scale refits the saved size.
	frame:SetScript("OnEvent", function()
		if not ns.UI.IsSizing(frame) then
			layout()
		end
	end)
	for _, e in ipairs({ "UI_SCALE_CHANGED", "DISPLAY_SIZE_CHANGED" }) do
		pcall(frame.RegisterEvent, frame, e)
	end
	layout()
	frame:Hide()
end

------------------------------------------------------------------------------
-- Refresh
------------------------------------------------------------------------------

-- The first of the texts that fits fs, else the last one.
local function fitText(fs, texts)
	for i, t in ipairs(texts) do
		fs:SetText(t)
		if i == #texts or fs:GetStringWidth() <= fs:GetWidth() then
			return
		end
	end
end

local SUFFIX = { "", "k", "M", "B", "T" }

-- Short forms of x >= 1, most precise first, as { text, value } ("12.3",
-- "12", "4.5k", "45k" ... "999T"); { ">999T" } beyond, without a value.
local function shortNumbers(x)
	for i, suf in ipairs(SUFFIX) do
		local scale = 1000 ^ (i - 1)
		local y = x / scale
		if Money.Round(y) < 1000 then
			local out = {}
			if y < 100 then
				local d = ("%.1f"):format(y):gsub("%.0$", "")
				out[1] = { d .. suf, tonumber(d) * scale }
			end
			local whole = ("%d"):format(Money.Round(y))
			if not out[1] or out[1][1] ~= whole .. suf then
				out[#out + 1] = { whole .. suf, tonumber(whole) * scale }
			end
			return out
		end
	end
	return { { ">999T" } }
end

-- Texts of a captured amount for a list cell, exact first, then shorter ones:
-- rounded to silver, then one coin with a short number. Compact amounts are
-- assumed rounded; the hover has the exact amount. A known zero shows zero, a tiny
-- estimate "<1c", an unpriced amount "?". `partial` marks a known subtotal or
-- its average. The last text is short enough for the narrowest cell.
local function moneyTexts(v, partial)
	if v == nil or v ~= v then
		return { Money.Colorize("?", "unknown") }
	end
	local mark = partial and Money.Colorize("*", "risk") or ""
	if v > 0 and v < 0.5 then
		return { "<" .. Money.Format(1) .. mark }
	end
	local exact = Money.Round(v)
	local out = { Money.Format(v) .. mark }
	if exact == 0 then
		return out
	end
	if v >= 10000 then
		local r = Money.Round(v / 100) * 100
		out[#out + 1] = Money.Format(r) .. mark
	end
	local sign, a = v < 0 and "-" or "", math.abs(exact)
	local unit, coin = 1, Money.COPPER_ICON
	if a >= 10000 then
		unit, coin = 10000, Money.GOLD_ICON
	elseif a >= 100 then
		unit, coin = 100, Money.SILVER_ICON
	end
	for _, n in ipairs(shortNumbers(a / unit)) do
		out[#out + 1] = sign .. n[1] .. coin .. mark
	end
	return out
end

-- Items per hour, then shorter forms for a large rate; pending for R's run
-- before it has active time.
local function rateTexts(x, R)
	if x == nil then
		return { F.pending(R) }
	end
	if x > 0 and x < 0.05 then
		return { "<0.1/h" }
	end
	local out = { F.rate(x) .. "/h" }
	if x >= 1000 then
		out[#out + 1] = ("%d/h"):format(Money.Round(x))
		for _, n in ipairs(shortNumbers(x)) do
			out[#out + 1] = n[1] .. "/h"
		end
	end
	return out
end

-- "AH" or "AH 3, DE 1": the pickup routes of an item's priced copies.
local function routesText(routes)
	local keys = ns.SortedKeys(routes or {})
	if #keys == 1 then
		return keys[1]
	end
	local parts = {}
	for _, k in ipairs(keys) do
		parts[#parts + 1] = ("%s %d"):format(k, routes[k])
	end
	return table.concat(parts, ", ")
end

local function itemTip(e, R)
	local tip = { e.name, ("Acquired %d (%s/h)"):format(e.qty, F.rate(e.perHour, nil, R)) }
	if not e.perHour then
		tip[#tip + 1] = "Items/h needs recorded active time"
	end
	if e.stacksPerHour then
		tip[#tip + 1] = ("%s stacks/h (stack of %d)"):format(F.rate(e.stacksPerHour), e.stackSize)
	end
	local r = e.row
	if e.value == nil then
		tip[#tip + 1] = "Unit value: unpriced (no price at pickup)"
		tip[#tip + 1] = "Total: unpriced, not counted as zero"
	else
		local partial = e.unknown > 0
		local of = partial and (" (%d of %d priced)"):format(e.known, e.qty) or ""
		tip[#tip + 1] = ("%s %s%s"):format(r.acquiredVaried and "Average unit value" or "Unit value", Money.Format(e.unit), of)
		if partial then
			tip[#tip + 1] = ("Total: known subtotal %s (%s); %d unpriced not counted"):format(Money.Format(e.value), F.goldRate(e.valuePerHour, R), e.unknown)
		else
			tip[#tip + 1] = ("Total: captured acquisition value %s (%s)"):format(Money.Format(e.value), F.goldRate(e.valuePerHour, R))
		end
		local routes = routesText(r.acquiredRoutes)
		tip[#tip + 1] = Money.Colorize(("Valued at pickup%s; later quotes, sales and use do not change it. Not sale proceeds or net profit."):format(
			routes ~= "" and (" by " .. routes) or ""), "unknown")
		for _, note in ipairs(r.acquiredNotes or {}) do
			tip[#tip + 1] = Money.Colorize(note, "risk")
		end
	end
	local parts = {}
	for _, src in ipairs(ns.SortedKeys(r.inBy)) do
		if Report.ACQUIRED[src] and r.inBy[src] > 0 then
			parts[#parts + 1] = ("%s %d"):format(Report.SOURCE_LABEL[src] or src, r.inBy[src])
		end
	end
	tip[#tip + 1] = "From " .. table.concat(parts, ", ")
	return tip
end

local items = {} -- the acquired-item list Normal shows
local itemsLive = false -- whether a session is shown (an empty list then says so)
local itemsOf -- the session the list shows
local itemsR -- the report it came from

-- Row i of the list's viewport, created the first time it is needed; placed
-- by renderItems().
local function itemRow(i)
	local m = frame.items[i]
	if m then
		return m
	end
	m = CreateFrame("Frame", nil, frame.list)
	m.icon = m:CreateTexture(nil, "ARTWORK")
	m.icon:SetSize(14, 14)
	m.icon:SetPoint("TOPLEFT", m, "TOPLEFT", 0, -1)
	m.name = text(m, "GameFontHighlightSmall", ICON_W, -3, 0)
	m.each = text(m, "GameFontHighlightSmall", 0, -3, 0, "RIGHT")
	m.total = text(m, "GameFontHighlightSmall", 0, -3, 0, "RIGHT")
	m.rate = text(m, "GameFontHighlightSmall", 0, -3, 0, "RIGHT")
	hover(m)
	m:SetScript("OnHide", dropTip)
	m:EnableMouseWheel(true)
	m:SetScript("OnMouseWheel", scrollItems)
	m:Hide()
	frame.items[i] = m
	return m
end

-- The x and width of a row's cells in a row w wide (see ROW_MIN).
local function columns(w)
	local grow = math.max(0, math.min(2 * MONEY_GROW, w - ROW_MIN - NAME_GROW))
	local ew = EACH_W + math.floor(grow / 2)
	local tw = TOTAL_W + grow - math.floor(grow / 2)
	local c = { rate = w - RATE_W, rateW = RATE_W, totalW = tw, eachW = ew }
	c.total = c.rate - COL_GAP - tw
	c.each = c.total - COL_GAP - ew
	c.nameW = c.each - COL_GAP - ICON_W
	return c
end

local function clearRow(m)
	m.rate:SetText("")
	m.each:SetText("")
	m.total:SetText("")
	m.tip = nil
end

-- The rows of the cached list from `offset` that fit listRoom. When not all
-- fit, a range line below and a bar at the right take some of the room. The
-- header's labels and price indicator follow the rows' columns. Rebinds rows
-- only: scrolling and resizing rebuild nothing.
function renderItems()
	local n = #items
	local fit = math.max(1, math.floor(listRoom / ITEM_STEP))
	local over = n > fit
	local rows = over and math.max(1, math.floor((listRoom - MORE_H) / ITEM_STEP)) or fit
	local last = over and n - rows or 0
	offset = math.max(0, math.min(offset, last))
	local w = listWidth - (over and SCROLL_W or 0)
	local c = columns(w)
	frame.list:SetSize(listWidth, rows * ITEM_STEP)
	local cols, badge = frame.cols, frame.badge
	for _, k in ipairs({ "each", "total", "rate" }) do
		at(cols[k], frame, 10 + c[k], LIST_Y, c[k .. "W"])
	end
	fitText(cols.rate, { "Items/h", "/h" })
	local bw = c.each - COL_GAP - TITLE_W
	at(badge, frame, 10 + TITLE_W, LIST_Y + 1, bw)
	badge.text:SetWidth(bw)
	fitText(badge.text, badge.texts)
	for i = 1, math.min(rows, math.max(n, 1)) do
		itemRow(i)
	end
	for i, m in ipairs(frame.items) do
		local e = i <= rows and items[offset + i]
		at(m, frame.list, 0, -(i - 1) * ITEM_STEP)
		m:SetSize(w, ITEM_STEP - 1)
		m.name:SetWidth(c.nameW)
		at(m.each, m, c.each, -3, c.eachW)
		at(m.total, m, c.total, -3, c.totalW)
		at(m.rate, m, c.rate, -3, c.rateW)
		if e then
			local tex = icon(e.itemID)
			m.icon:SetTexture(tex)
			m.icon:SetShown(tex ~= nil)
			m.name:SetText(e.name)
			fitText(m.rate, rateTexts(e.perHour, itemsR))
			local partial = e.unknown > 0
			fitText(m.each, moneyTexts(e.unit, partial))
			fitText(m.total, moneyTexts(e.value, partial))
			m.tip = itemTip(e, itemsR)
			m:Show()
			retip(m) -- the hover follows the row's new item or pending rate
		elseif i == 1 and itemsLive and n == 0 then
			clearRow(m)
			m.icon:Hide()
			m.name:SetWidth(w - ICON_W)
			m.name:SetText(Money.Colorize("No items yet", "unknown"))
			dropTip(m)
			m:Show()
		else
			clearRow(m)
			m:Hide()
		end
	end
	local bar, more = frame.itemBar, frame.more
	bar:SetShown(over)
	more:SetShown(over)
	if over then
		bar:ClearAllPoints()
		bar:SetPoint("TOPRIGHT", frame.list, "TOPRIGHT", 0, 0)
		bar:SetHeight(rows * ITEM_STEP)
		bar.syncing = true
		bar:SetMinMaxValues(0, last)
		bar:SetValue(offset)
		bar.syncing = false
		at(more, frame, 10, ITEMS_Y - rows * ITEM_STEP)
		more.text:SetText(("%d-%d of %d"):format(offset + 1, offset + rows, n))
		more.tip = { ("%d items acquired"):format(n), "Scroll with the mouse wheel or the bar" }
	else
		more.tip = nil
	end
end

-- A new list keeps the first item shown in view when it is still listed (or
-- the same position), stays at the top if it was there, and starts at the
-- top for another session.
local function showItems(R)
	local list, of = R and Report.Acquired(R) or {}, R and R.session
	if of ~= itemsOf then
		offset = 0
	elseif offset > 0 then
		local first = items[offset + 1]
		for i, e in ipairs(list) do
			if first and e.itemID == first.itemID then
				offset = i - 1
				break
			end
		end
	end
	items, itemsLive, itemsOf, itemsR = list, R ~= nil, of, R
	renderItems()
end

-- The last 10 minutes' pace: its value text and hover lines.
local function recentPace(R)
	local c = R.recent
	if c.unavailable then
		return Money.Colorize("n/a", "unknown"), { "Recent pace unavailable: this session was " .. c.unavailable .. "." }
	end
	local v = F.goldRate(c.perHour, R) .. (c.complete and "" or Money.Colorize("*", "risk"))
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
	retip(r)
end

-- The price indicator's texts, longest first; renderItems() fits one.
local function showBadge(R)
	local b = frame.badge
	if not R then
		b.texts = { Money.Colorize("Prices --", "unknown"), Money.Colorize("--", "unknown") }
		fitText(b.text, b.texts)
		b:SetEnabled(false)
		b.tip = { "No session: price coverage shows once a run records items." }
		return
	end
	b:SetEnabled(true)
	local c = R.coverage
	local n = #c.issues
	if n == 0 then
		b.texts = { Money.Colorize("Prices OK", "gain"), Money.Colorize("OK", "gain") }
	else
		b.texts = {}
		for _, t in ipairs({ ("%d price issue%s"):format(n, n == 1 and "" or "s"), ("%d issue%s"):format(n, n == 1 and "" or "s"), n .. "!" }) do
			b.texts[#b.texts + 1] = Money.Colorize(t, "risk")
		end
	end
	fitText(b.text, b.texts)
	b.tip = {
		n == 0 and "Every item flow has a current price." or ("%d item(s) with price issues:"):format(n),
		("Unpriced %d, stale or undated quote %d, valued without a missing AH or DE price %d"):format(#c.unpriced, #c.stale, #c.gaps),
		Money.Colorize("Click to list them in the Items report", "unknown"),
	}
end

-- Twice the window, as the graph's time span label.
local function spanLabel(W)
	return ("%dm"):format(2 * W / 60)
end

local ARROW = { up = "Interface\\Buttons\\Arrow-Up-Up", down = "Interface\\Buttons\\Arrow-Down-Up" }
local ARROW_RGB = { up = { 0.2, 0.87, 0.2 }, down = { 1, 0.33, 0.27 } }

-- One view's trend arrow, change, window button and graph button.
local function showTrend(view, R)
	local W = Panel.Window()
	local L = F.window(W)
	view.window.text:SetText(L)
	view.window.tip = { "Trend window: " .. L, "Click to cycle: 1m / 5m / 10m" }
	retip(view.window)
	view.graphButton.tip = { graphOpen(view == frame.mini and "mini" or "standard") and "Hide graph" or "Show graph",
		("Rolling %s net/h over the last %s, with what entered and left the window"):format(L, spanLabel(W)) }
	local t = view.trend
	if not R then
		t.arrow:Hide()
		t.flat:Hide()
		t.text:SetText("")
		t.tip = nil
		retip(t)
		return
	end
	local tt = F.trend(R, W)
	local dir = ARROW[tt.state]
	t.arrow:SetShown(dir ~= nil)
	t.flat:SetShown(dir == nil and not tt.pending) -- the dots alone while pending
	if dir then
		t.arrow:SetTexture(dir)
		t.arrow:SetDesaturated(true)
		t.arrow:SetVertexColor(unpack(ARROW_RGB[tt.state]))
	end
	fitText(t.text, { tt.short, (tt.short:gsub("/h", "")) })
	t.tip = tt.tip
	retip(t)
end

local function hideFrom(list, first)
	for i = first, #list do
		list[i]:Hide()
	end
end

-- An open graph: rolling net per hour of the selected window over twice that
-- span (see Report.Timeline). Partial and uncovered stretches are left
-- undrawn and shaded rather than bridged. Each graph keeps the report and
-- timeline it shows, for redraws and its own hovers. An open hover follows
-- the tick: a pending rate's dots, and on Mini any change to its window.
local function showGraph(g, R)
	g.shows.R, g.shows.tl = R, R and Report.Timeline(R, Panel.Window())
	drawGraph(g)
	for _, h in ipairs(g.hits) do
		if (h.pending or not g.full) and ownsTip(h) then
			bucketTip(h)
		end
	end
end

-- Draws g's cached timeline at its current size.
function drawGraph(g)
	local tl = g.shows.tl
	local W = Panel.Window()
	local L = F.window(W)
	g.xLeft:SetText("-" .. spanLabel(W))
	g.xRight:SetText("Now")
	if g.full then
		g.title:SetText(("Rolling %s net/h, last %s"):format(L, spanLabel(W)) .. Money.Colorize("  hover for flows", "unknown"))
		g.xMid:SetText("-" .. L)
		g.prev:Hide()
		g.prevLabel:Hide()
	end
	hideFrom(g.lines, 1)
	hideFrom(g.shade, 1)
	hideFrom(g.up, 1)
	hideFrom(g.down, 1)
	local pw, ph = g.pw, g.ph
	if not tl or tl.unavailable then
		g.missing:ClearAllPoints()
		g.missing:SetPoint("TOPLEFT", g.plot, "TOPLEFT", 0, 0)
		g.missing:SetSize(pw, ph)
		g.missing:Show()
		g.note:SetText(tl and (g.full and ("Unavailable: this session was " .. tl.unavailable .. ".") or "Unavailable") or "No session")
		g.zero:Hide()
		if g.full then
			g.yHi:SetText("")
			g.yZero:SetText("")
			g.yLo:SetText("")
		end
		return
	end
	local pts = tl.points
	local lo, hi = 0, 0
	for _, p in ipairs(pts) do
		if p.rate then
			lo, hi = math.min(lo, p.rate), math.max(hi, p.rate)
		end
	end
	local prev = g.full and tl.prev
	if prev then
		lo, hi = math.min(lo, prev), math.max(hi, prev)
	end
	if hi - lo <= 0 then
		hi = 10000 -- all zero: a 1g/h scale rather than a flat, undivided one
	end
	local pad = (hi - lo) * 0.08
	lo, hi = lo < 0 and lo - pad or lo, hi > 0 and hi + pad or hi
	local function X(t)
		return (t - tl.from) / (tl.to - tl.from) * pw
	end
	local function Y(v)
		return (v - lo) / (hi - lo) * ph
	end
	g.zero:ClearAllPoints()
	g.zero:SetPoint("BOTTOMLEFT", g.plot, "BOTTOMLEFT", 0, Y(0))
	g.zero:SetSize(pw, 1)
	g.zero:Show()
	if prev then
		g.prev:ClearAllPoints()
		g.prev:SetPoint("BOTTOMLEFT", g.plot, "BOTTOMLEFT", 0, Y(prev))
		g.prev:SetSize(pw, 1)
		g.prev:Show()
		g.prevLabel:ClearAllPoints()
		g.prevLabel:SetPoint("BOTTOMLEFT", g.plot, "BOTTOMLEFT", pw - 92, math.min(ph - 10, Y(prev) + 1))
		g.prevLabel:SetText("previous " .. L)
		g.prevLabel:Show()
	end
	if g.full then
		g.yHi:SetText(F.compactRate(hi))
		g.yLo:SetText(F.compactRate(lo))
		local zy = Y(0)
		g.yZero:ClearAllPoints()
		g.yZero:SetPoint("TOPLEFT", g, "TOPLEFT", 0, -(g.profile.plot.top + ph - zy - 5))
		g.yZero:SetText((zy > 12 and zy < ph - 12) and "0" or "")
	end
	-- Uncovered prefix (not yet a full window, or older runs with less timed detail).
	local first
	for k, p in ipairs(pts) do
		if p.rate then
			first = k
			break
		end
	end
	local gap = first and X(pts[first].t) or pw
	g.missing:ClearAllPoints()
	g.missing:SetPoint("TOPLEFT", g.plot, "TOPLEFT", 0, 0)
	g.missing:SetSize(gap, ph)
	g.missing:SetShown(gap > 0.5)
	g.note:SetText(gap >= 70 and ("Needs a full %s window"):format(L) or "")
	local n = 0
	for k = 2, #pts do
		local a, b = pts[k - 1], pts[k]
		if a.rate and b.rate and not a.partial and not b.partial then
			n = n + 1
			local l = g.lines[n]
			if not l then
				l = g.plot:CreateLine(nil, "ARTWORK")
				l:SetThickness(1.5)
				l:SetColorTexture(1, 0.82, 0)
				g.lines[n] = l
			end
			l:SetStartPoint("BOTTOMLEFT", g.plot, X(a.t), Y(a.rate))
			l:SetEndPoint("BOTTOMLEFT", g.plot, X(b.t), Y(b.rate))
			l:Show()
		end
	end
	for j, b in ipairs(tl.buckets) do
		g.shade[j]:SetShown(b.partial == true)
		g.up[j]:SetShown(b.gain > 0)
		g.down[j]:SetShown(b.loss < 0)
	end
end

-- Short cues for why a graph hover row changed value: item sources, item
-- removals and cash categories.
local ITEM_CUE = {
	loot = "Loot", skinning = "Skinning", mining = "Mining", herbalism = "Herbalism", fishing = "Fishing",
	disenchant = "DE", crafting = "Crafted", purchase = "Bought", ["ah-purchase"] = "AH buy",
	["ah-owned"] = "AH delivery", ["ah-return"] = "AH return", cod = "COD", mail = "Mail", bank = "Bank",
	trade = "Trade", unknown = "Unknown source",
	["vendor-sale"] = "Sold", consumed = "Used", ["craft-input"] = "Craft input", ["de-input"] = "DE input",
	["ah-post"] = "Posted", ["ah-sold"] = "AH sold", destroyed = "Destroyed", unclassified = "Unexplained",
}
local CASH_CUE = {
	loot = "Looted", ["vendor-sale"] = "Sold", quest = "Quest", mail = "Mail", ["mail-unresolved"] = "Mailbox",
	trade = "Trade", repair = "Repair", purchase = "Bought", ["ah-purchase"] = "AH buy", ["ah-deposit"] = "AH deposit",
	["ah-sale"] = "AH sale", ["ah-refund"] = "AH refund", ["ah-prior"] = "AH earlier", auction = "AH", cod = "COD",
	travel = "Flight", training = "Training", unclassified = "Unclassified",
}
local COIN = "Interface\\Icons\\INV_Misc_Coin_01"
local QUESTION = "Interface\\Icons\\INV_Misc_QuestionMark"
local TIP_NAME = 30 -- longer item names are shortened so the amounts stay on screen

local function texture(path, size)
	return ("|T%s:%d:%d:0:0|t"):format(tostring(path), size, size)
end

-- An item's report name, shortened past TIP_NAME characters.
local function tipName(R, id)
	local row = R.byID[id]
	local name = row and row.name or ("item:" .. tostring(id))
	if #name > TIP_NAME then
		name = name:sub(1, TIP_NAME - 3):gsub("[\192-\255][\128-\191]*$", "") .. "..."
	end
	return name
end

-- A muted arrow for value aging out: up when the rate rises, down when it falls.
local function agedMark(up)
	return ("|T%s:12:12:0:0:16:16:0:16:0:16:%s|t"):format(up and ARROW.up or ARROW.down, up and "110:170:110" or "190:120:110")
end

-- One graph hover row: mark, icon, name and quantity, cue, then the captured
-- value. Entered rows carry the value's sign; aged rows the original value,
-- muted, with an arrow for their effect on the rate.
local function flowRow(R, e, aged)
	local ic, name, cue
	if e.cash then
		ic, name = COIN, "Cash"
		cue = e.why and (CASH_CUE[e.why] or e.why) or "Older entry"
		if e.re then
			cue = cue .. " (reclassified)"
		end
	else
		name = ("%s x%d"):format(tipName(R, e.id), math.abs(e.q))
		ic = icon(e.id) or QUESTION
		local k = e.src or e.why
		cue = k and (ITEM_CUE[k] or k) or "?"
	end
	local v = e.v
	local gain -- by value, else (unpriced or zero) by quantity
	if v and v ~= 0 then
		gain = v > 0
	else
		gain = e.q >= 0
	end
	local mark, amount
	if aged then
		mark = v == 0 and Money.Colorize("=", "unknown") or agedMark(not gain)
		amount = v == nil and Money.Colorize("Unpriced", "unknown") or Money.Colorize(Money.Format(v, { sign = true }), "unknown")
	else
		local tone = (v == nil or v == 0) and "neutral" or (gain and "gain" or "loss")
		mark = Money.Colorize(gain and "+" or "-", tone)
		amount = v == nil and Money.Colorize("Unpriced", "unknown") or Money.Colorize(Money.Format(v, { sign = true }), tone)
	end
	GameTooltip:AddDoubleLine(("%s %s %s  %s"):format(mark, texture(ic, 14), name, Money.Colorize(cue, "unknown")), amount, 1, 1, 1, 1, 1, 1)
end

-- The TIP_ROWS largest known rate effects of a bucket across what entered and
-- what aged out, then unpriced ones while room is left; each list keeps its
-- order. Returns them and the count left out.
local function pickFlows(b)
	local all = {}
	for _, list in ipairs({ b.entered, b.aged }) do
		for _, e in ipairs(list) do
			all[#all + 1] = { e = e, k = #all + 1 }
		end
	end
	table.sort(all, function(x, y)
		local a, c = x.e.effect, y.e.effect
		if (a ~= nil) ~= (c ~= nil) then
			return a ~= nil
		end
		if a and math.abs(a) ~= math.abs(c) then
			return math.abs(a) > math.abs(c)
		end
		return x.k < y.k
	end)
	local keep = {}
	for i = 1, math.min(TIP_ROWS, #all) do
		keep[all[i].e] = true
	end
	local function kept(list)
		local out = {}
		for _, e in ipairs(list) do
			if keep[e] then
				out[#out + 1] = e
			end
		end
		return out
	end
	return kept(b.entered), kept(b.aged), math.max(0, #all - TIP_ROWS)
end

-- A Mini graph row's captured total: signed coins, an amber * when some units
-- have no captured value (the known subtotal only), ? when none has.
local function groupValue(e)
	if not e.v then
		return Money.Colorize("?", "unknown")
	end
	local r = Money.Round(e.v)
	local text = Money.Colorize(Money.Format(e.v, { sign = true }), r > 0 and "gain" or r < 0 and "loss" or "neutral")
	return e.unknown > 0 and text .. Money.Colorize("*", "risk") or text
end

-- Mini's hover of one graph bucket: the rolling rate at its end, then the item
-- units that moved in that rolling window, signed, with their captured total.
-- An open hover is redrawn only when its text changed.
local function miniBucketTip(self, tl, R, b)
	local W = tl.window
	local d = tl.to - b.to
	local when = d < 0.5 and "now" or ("at -" .. ns.Duration(d))
	local lines = { { ("%s %s"):format(F.window(W), when), F.goldRate(b.rate, R), "head" } }
	self.pending = b.rate == nil
	if b.ratePartial then
		lines[#lines + 1] = { "Partial: known value only", nil, "warn" }
	end
	local groups = Report.ItemFlow(R, W, b.to) or {}
	for i = 1, math.min(TIP_ROWS, #groups) do
		local e = groups[i]
		lines[#lines + 1] = {
			texture(icon(e.id) or QUESTION, 14) .. " " .. tipName(R, e.id) .. " "
				.. Money.Colorize(("%+d"):format(e.q), e.q > 0 and "gain" or "loss"),
			groupValue(e),
		}
	end
	if #groups == 0 then
		lines[#lines + 1] = { "No item flow", nil, "note" }
	elseif #groups > TIP_ROWS then
		lines[#lines + 1] = { ("%d more"):format(#groups - TIP_ROWS), nil, "note" }
	end
	local text = tipText(lines)
	if ownsTip(self) and self.tipShown == text then
		return
	end
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	for _, l in ipairs(lines) do
		if l[3] == "head" then
			GameTooltip:AddDoubleLine(l[1], l[2], 1, 0.82, 0, 1, 1, 1)
		elseif l[3] == "warn" then
			GameTooltip:AddLine(l[1], 1, 0.8, 0.2)
		elseif l[3] == "note" then
			GameTooltip:AddLine(l[1], 0.6, 0.6, 0.6)
		else
			GameTooltip:AddDoubleLine(l[1], l[2], 1, 1, 1, 1, 1, 1)
		end
	end
	GameTooltip:Show()
	self.tipShown = text
end

-- Hover of one graph bucket: its time range and the rolling rate at its end,
-- then the value that entered the window and the value that aged out of it.
-- Mini shows its shorter item hover instead.
function bucketTip(self)
	local tl, R = self.chart.shows.tl, self.chart.shows.R
	local b = tl and not tl.unavailable and tl.buckets[self.bucket]
	self.pending = false
	if not b then
		dropTip(self) -- an open hover whose report or bucket is gone
		return
	end
	if not GameTooltip then
		return
	end
	if not self.chart.full then
		return miniBucketTip(self, tl, R, b)
	end
	local function ago(t)
		local d = tl.to - t
		return d < 0.5 and "now" or ("-" .. ns.Duration(d))
	end
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	local pace = F.goldRate(b.rate, R)
	self.pending = b.rate == nil
	GameTooltip:AddDoubleLine(("%s to %s"):format(ago(b.from), ago(b.to)), ("%s pace: %s"):format(F.window(tl.window), pace), 1, 0.82, 0, 1, 1, 1)
	if b.ratePartial then
		GameTooltip:AddLine("Partial: known value only", 1, 0.8, 0.2)
	elseif b.partial then
		GameTooltip:AddLine("Partial: unpriced items, line not drawn", 1, 0.8, 0.2)
	end
	local entered, aged, more = pickFlows(b)
	if #entered > 0 then
		GameTooltip:AddLine("Value in / out", 1, 0.82, 0)
		for _, e in ipairs(entered) do
			flowRow(R, e)
		end
	end
	if #aged > 0 then
		GameTooltip:AddLine("Aged out", 1, 0.82, 0)
		for _, e in ipairs(aged) do
			flowRow(R, e, true)
		end
		GameTooltip:AddLine("Earlier value; no new gain/loss", 0.6, 0.6, 0.6)
	end
	if #b.entered + #b.aged == 0 then
		GameTooltip:AddLine("No changes", 0.6, 0.6, 0.6)
	elseif more > 0 then
		GameTooltip:AddLine(("+%d more, all counted"):format(more), 0.6, 0.6, 0.6)
	end
	GameTooltip:Show()
end

-- Mini's price warning, nil without price issues: distinct issues, unpriced
-- among them.
local function priceWarning(R)
	local c = R.coverage
	local n, u = #c.issues, #c.unpriced
	if n == 0 then
		return not R.complete and "Incomplete" or nil
	end
	return ("%d issue%s"):format(n, n == 1 and "" or "s") .. (u > 0 and (" (%d unpriced)"):format(u) or "")
end

-- Mini's visible amount of v: one coin, gold to one decimal from 1g, else
-- silver to one decimal, else whole copper, "<1" for a tiny nonzero estimate.
-- Texts most precise first, then k/M forms for fitText. A loss is in the loss
-- color; `signed` adds + to a gain. The hover has the exact amount.
local function miniAmounts(v, signed)
	local a = math.abs(v)
	local sign = (v < 0 and "-") or (signed and v > 0 and "+") or ""
	local function oneDecimal(x)
		return (("%.1f"):format(x):gsub("%.0$", ""))
	end
	local nums, coin = {}, Money.COPPER_ICON
	if a >= 9995 then
		local g = a / 10000
		nums[1], coin = oneDecimal(g), Money.GOLD_ICON
		if g >= 1000 then
			for _, n in ipairs(shortNumbers(g)) do
				nums[#nums + 1] = n[1]
			end
		end
	elseif a >= 99.5 then
		nums[1], coin = oneDecimal(a / 100), Money.SILVER_ICON
	elseif a >= 0.5 then
		nums[1] = ("%d"):format(Money.Round(a))
	else
		nums[1] = a > 0 and "<1" or "0"
	end
	local out = {}
	for i, n in ipairs(nums) do
		-- Beyond the short forms (">999T") the bound carries the sign.
		local amount = n:sub(1, 1) == ">" and (v < 0 and "<-" .. n:sub(2) or ">" .. sign .. n:sub(2)) or sign .. n
		out[i] = (v < 0 and Money.Colorize(amount, "loss") or amount) .. " " .. coin
	end
	return out
end

-- Mini's figures in the body: a Per hour and a Net total column, each a
-- quiet label over its amount, each amount kept to its own column.
local MINI_GAP = 8 -- between the columns

-- Mini's display, cached so a resize refits it without a build: nil when
-- idle, else the rate's and total's texts (most precise first, for fitText)
-- and the hover rows above its click hint.
local miniShown

-- Places Mini's figures in the body's current size, fits the cached texts to
-- them and updates the hover.
function renderMini()
	local b, m = frame.mini.body, miniShown
	local W, H = b:GetWidth(), b:GetHeight()
	b.rateLabel:SetShown(m ~= nil)
	b.totalLabel:SetShown(m ~= nil)
	if not m then
		b.sub:SetFontObject("GameFontHighlightSmall")
		at(b.value, b, 0, -1, W)
		at(b.sub, b, 0, -24, W)
		b.value:SetText(Money.Colorize("No session", "unknown"))
		b.sub:SetText("Click play below to start recording")
		b.tip = { "No session", Money.Colorize("Click play to start", "unknown") }
		retip(b)
		return
	end
	-- Labels on one line, amounts on the next, centered in the body's height.
	local colW = math.floor((W - MINI_GAP) / 2)
	local x2, y = W - colW, -math.max(0, math.floor((H - 34) / 2))
	at(b.rateLabel, b, 0, y, colW)
	at(b.totalLabel, b, x2, y, colW)
	b.sub:SetFontObject("GameFontHighlightLarge")
	at(b.value, b, 0, y - 14, colW)
	at(b.sub, b, x2, y - 14, colW)
	fitText(b.value, m.rates)
	fitText(b.sub, m.totals)
	local tip = {}
	for i, row in ipairs(m.tip) do
		tip[i] = row
	end
	tip[#tip + 1] = Money.Colorize("Click to expand", "unknown")
	b.tip = tip
	retip(b)
end

-- Mini: status and time in the header, the session's net per hour and net
-- total in the body; the hover sums up the run with exact amounts: session
-- average, net total, last 10 minutes and any price warning. The details are
-- in Normal and the report.
local function showMini(R)
	if not R then
		miniShown = nil
		renderMini()
		return
	end
	local mark = R.complete and "" or Money.Colorize("*", "risk")
	local function texts(v, signed, unavailable)
		if v == nil then
			return { unavailable .. mark }
		end
		local out = miniAmounts(v, signed)
		for i, t in ipairs(out) do
			out[i] = t .. mark
		end
		return out
	end
	local tip = {
		{ "Session average", F.goldRate(R.netPerHour, R) .. mark },
		{ "Net total", F.gold(R.net, true) .. mark },
		{ "Last 10m", (recentPace(R)) },
	}
	local warn = priceWarning(R)
	if warn then
		tip[#tip + 1] = { Money.Colorize("Prices", "risk"), Money.Colorize(warn, "risk") }
	end
	miniShown = {
		rates = texts(R.netPerHour, false, F.goldRate(nil, R)),
		totals = texts(R.net, true, F.gold(nil)),
		tip = tip,
	}
	renderMini()
end

-- Mini's status icon: the run's state as a shape, and its name on hover.
local function showStatus(state)
	local st, k = frame.status, state or "idle"
	for name, parts in pairs(st.parts) do
		for _, t in ipairs(parts) do
			t:SetShown(name == k)
		end
	end
	st.tip = { STATUS_NAME[k] or k }
	retip(st)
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
	showControls(cur)
	if Panel.Mode() == "mini" then
		frame.state:SetText(R and ns.Duration(R.active) or "")
		showStatus(state)
		showTrend(frame.mini, R)
		if Panel.MiniGraphOpen() then
			showGraph(graphs.mini, R)
		end
		showMini(R)
		return
	end
	frame.state:SetText(R and ("%s  %s"):format(STATE[state] or state, ns.Duration(R.active)) or "Idle")
	showTrend(frame.std, R)
	if Panel.GraphOpen() then
		showGraph(graphs.standard, R)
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
	frame.headValue:SetText(F.goldRate(R.netPerHour, R) .. (R.complete and "" or Money.Colorize("*", "risk")))
	frame.sub:SetText(("Total %s%s"):format(F.gold(R.net, true), R.complete and "" or ("  " .. Money.Colorize("* incomplete", "risk"))))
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
	ns.UI.StopSizing(frame) -- saved to the view being left
	db.ui.panel.mode = mode
	if frame then
		layout()
		Panel.Refresh()
	end
	ns.Fire("panel")
end

-- Moves to the next pace trend window (1m -> 5m -> 10m -> 1m). Presentation
-- only: the run and its facts are unchanged.
function Panel.CycleWindow()
	if not db then
		return
	end
	local W, list = Panel.Window(), Report.TREND_WINDOWS
	local nxt = list[1]
	for i, w in ipairs(list) do
		if w == W then
			nxt = list[i % #list + 1]
		end
	end
	db.ui.panel.window = nxt
	Panel.Refresh()
	ns.UI.Refresh()
end

-- Opens or closes one view's graph: saved key "graph" (Normal) or "miniGraph".
-- The view, the run and the other view's graph are unchanged.
local function setGraph(key, open)
	if not db then
		return
	end
	ns.UI.StopSizing(frame)
	db.ui.panel[key] = open and true or false
	if frame then
		layout()
		Panel.Refresh()
	end
end

-- Normal's graph drawer (a Mini panel stays Mini).
function Panel.SetGraph(open)
	setGraph("graph", open)
end

-- Mini's compact graph (a Normal panel stays Normal).
function Panel.SetMiniGraph(open)
	setGraph("miniGraph", open)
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
	ns.UI.StopSizing(frame)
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
