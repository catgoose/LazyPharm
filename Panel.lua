local _, ns = ...

-- The session panel: the Mini and Normal steps of the Mini / Normal / Report
-- ladder on one frame. Both share the header's status icon and elapsed time
-- and the hero: net per hour and net total side by side, exact amounts on
-- hover. Below it Normal lists every item acquired this session with the
-- source of its captured value. Both views end in the same Start/Pause/Resume,
-- Stop and Clear icons, smaller on Mini, then the pace trend arrow, its
-- 1m / 5m / 10m window button and the graph button. Each view's graph button opens its own
-- graph below its body: a saved height below Normal, a fixed compact one below
-- Mini. They read the same Report model as the report. Header + and - move
-- one step along the ladder; only one farming view is shown at a time. The
-- corner grip resizes the shown view; Mini and Normal each keep their own
-- saved size without their graph (see Store).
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
-- Items: one unlabelled line per item: the icon, name and acquired count,
-- then the item's acquired value per hour at the right.
-- The parts fit the narrowest Normal beside the scroll bar: 300 - 20 - 10 =
-- ROW_MIN. Wider rows give the name NAME_GROW more, then the rate up to
-- MONEY_GROW, then the name the rest. Row height never changes.
local ITEM_STEP = 17
local ICON_W, NAME_MIN, NAME_GAP = 18, 184, 4 -- the icon and its gap; the name and count
local RATE_W = 64 -- the rate; its shortest form fits (">999T" with coin, "/h" and "*")
local COUNT_GAP, COUNT_MAX = 4, 44 -- the count after the name; longer counts shorten
local ROW_MIN = ICON_W + NAME_MIN + NAME_GAP + RATE_W
local NAME_GROW, MONEY_GROW = 100, 60
-- Each row's share bar: its length is the item's share of the list's known
-- acquired value; its hue runs from yellow (the baseline, never bad) to green
-- by barSignal(). Slightly lighter to the right but never fading out, so its
-- end stays visible; the opacity never depends on the hue.
local SHARE_YELLOW, SHARE_GREEN = { 0.95, 0.78, 0.20 }, { 0.25, 0.85, 0.35 }
local SHARE_ALPHA, SHARE_FADE, SHARE_SOLID = 0.32, 0.20, 0.26 -- left, right; without a gradient
local STANDOUT = 4 -- a unit value this many times the session's average is fully green
local MORE_H = 14 -- the list's range line, shown when not every item fits
local SCROLL_W = 10 -- the list's scroll bar and its gap
local HERO_Y, HERO_H = -28, 34 -- Normal's hero: labels over amounts, below the header
local ITEMS_Y = -66 -- the first item line, below the hero
-- Graph profiles: Normal's labelled drawer, its plot the list's width with the
-- scale drawn inside it, and Mini's compact one, with only the time endpoints
-- and the zero line; Mini's figures are on hover.
local GRAPH = {
	standard = { inset = 10, plot = { left = 0, right = 0, top = 16, bottom = 14 }, full = true },
	mini = { inset = 8, plot = { left = 0, right = 0, top = 2, bottom = 12 } },
}
local TIP_ROWS = 8 -- item rows in a graph hover
local SCALE_X, SCALE_W, SCALE_H = 3, 90, 10 -- Normal's scale labels at the plot's left edge
local STATUS_X = 24 -- the elapsed time, right of the status icon

local function main()
	return ns.Main
end

------------------------------------------------------------------------------
-- Widgets
------------------------------------------------------------------------------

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
	fn()
	ns.UI.Reselect()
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

-- Start/Pause/Resume, Stop and Clear icons of `size` on view, with their
-- handlers in on = { primary, stop, clear }; the caller places them. Hover
-- labels and enabled states come from paintControls().
local function controlIcons(view, size, on)
	local function control(onClick)
		local b = CreateFrame("Button", nil, view)
		b:SetSize(size, size)
		b:SetNormalTexture(SQUARE.up)
		b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		b:SetPushedTexture(SQUARE.down)
		b:SetDisabledTexture(SQUARE.disabled)
		b:SetScript("OnClick", onClick)
		hover(b)
		b:SetMotionScriptsWhileDisabled(true) -- disabled icons still explain themselves
		return b
	end
	view.start = control(on.primary)
	view.start.glyph = glyph(view.start, { { -3, 0, 3, 10 }, { 3, 0, 3, 10 } }) -- pause bars
	view.stop = control(on.stop)
	view.stop.glyph = glyph(view.stop, { { 0, 0, 9, 9 } })
	view.clear = control(on.clear)
	local reset = view.clear:CreateTexture(nil, "OVERLAY")
	reset:SetTexture("Interface\\Buttons\\UI-RefreshButton")
	reset:SetSize(size * 0.6, size * 0.6)
	reset:SetPoint("CENTER", view.clear, "CENTER", 0, 0)
	reset.color = WHITE
	view.clear.glyph = { reset }
end

-- One view's session icons along the bottom, below its body and clear of the
-- header. Both views get the same set and handlers; `size` is the only
-- difference.
local function sessionIcons(view, size)
	controlIcons(view, size, { primary = primary, stop = stop, clear = clear })
	for x, b in ipairs({ view.start, view.stop, view.clear }) do
		b:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 8 + (x - 1) * (size + ICON_GAP), 8)
	end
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

-- The run status, left of the elapsed time: a steady green dot while
-- recording, amber pause bars, a grey square when stopped, a hollow grey
-- circle when idle. Its hover names the state; dragging it moves the panel.
local DISC = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local function statusIcon(parent, handle)
	local st = CreateFrame("Frame", nil, parent)
	st:SetSize(16, 16)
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
	st:Show()
	return st
end

local function createStatus(handle)
	frame.status = statusIcon(frame, handle)
	frame.status:SetPoint("TOPLEFT", frame, "TOPLEFT", 5, -5)
end

-- The hero's figures in b, Mini's body or Normal's hero: quiet Per hour and
-- Net total labels over their amounts. Placed by renderHero().
local function heroFigures(b)
	b.rateLabel = text(b, "GameFontDisableSmall", 0, 0, 0)
	b.totalLabel = text(b, "GameFontDisableSmall", 0, 0, 0)
	b.rateLabel:SetText("Per hour")
	b.totalLabel:SetText("Net total")
	b.value = text(b, "GameFontHighlightLarge", 0, 0, 0) -- the rate, or "No session"
	b.sub = text(b, "GameFontHighlightLarge", 0, 0, 0) -- the net total
	hover(b)
end

local function createMini()
	local mini = CreateFrame("Frame", nil, frame)
	mini:SetAllPoints(frame)
	-- The metric body: a click expands to Normal. It sits below the drag
	-- header and takes the height above the control row. Sized by reflow().
	local body = CreateFrame("Button", nil, mini)
	body:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -24)
	heroFigures(body)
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
		g.title = text(g, "GameFontNormalSmall", 0, -1, 0)
		g.prev = plot:CreateTexture(nil, "ARTWORK")
		g.prev:SetColorTexture(0.45, 0.65, 1, 0.9)
		g.prevLabel = text(plot, "GameFontDisableSmall", 0, 0, 90, "RIGHT")
		-- The scale: top, bottom and zero, over the plot's left edge.
		g.yHi = text(plot, "GameFontDisableSmall", SCALE_X, -2, SCALE_W)
		g.yZero = text(plot, "GameFontDisableSmall", SCALE_X, 0, SCALE_W)
		g.yLo = text(plot, "GameFontDisableSmall", SCALE_X, 0, SCALE_W)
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
		hit.bucket, hit.chart = j, g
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
		at(g.yLo, g.plot, SCALE_X, -(ph - SCALE_H - 2))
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
	mini = { "Expand to Normal", "Acquired items and their values" },
	standard = { "Expand to Report", "The report of the current run" },
}

local renderItems, renderHero, drawGraph -- defined with the refresh code
local ext = 0 -- the open graph's height below the shown view's body, fixed while a drag lasts
-- Normal's item list: the room below its header and above the control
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
	at(frame.state, frame, STATUS_X, -9, w - STATUS_X - right)
	frame.handle:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -right, 0)
	local graph = graphOpen(mode) and graphs[mode]
	local body = graph and h - ext or h
	if graph then
		placeGraph(graph, w, body, ext)
	end
	if mini then
		frame.mini.body:SetSize(w - 16, body - 24 - FOOTER_H)
		renderHero(true)
		placeTrend(frame.mini, w)
		if graph then
			drawGraph(graph)
		end
		return
	end
	local cw = w - 20
	frame.hero:SetSize(cw, HERO_H)
	renderHero(false)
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
	-- Hiding the panel takes a graph or hero hover with it.
	frame:SetScript("OnHide", function()
		dropTip(frame.mini.body)
		dropTip(frame.hero)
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
	-- The hero: Mini's figures, hover only.
	local hero = CreateFrame("Frame", nil, std)
	hero:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, HERO_Y)
	heroFigures(hero)
	frame.hero = hero
	std:SetScript("OnHide", function()
		dropTip(hero)
	end)

	-- Items: rows reused over a clipped viewport, created as the viewport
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
-- estimate "<1c", an unpriced amount "?". The last text is short enough for
-- the narrowest cell.
local function moneyTexts(v)
	if v == nil or v ~= v then
		return { Money.Colorize("?", "unknown") }
	end
	if v > 0 and v < 0.5 then
		return { "<" .. Money.Format(1) }
	end
	local exact = Money.Round(v)
	local out = { Money.Format(v) }
	if exact == 0 then
		return out
	end
	if v >= 10000 then
		local r = Money.Round(v / 100) * 100
		out[#out + 1] = Money.Format(r)
	end
	local sign, a = v < 0 and "-" or "", math.abs(exact)
	local unit, coin = 1, Money.COPPER_ICON
	if a >= 10000 then
		unit, coin = 10000, Money.GOLD_ICON
	elseif a >= 100 then
		unit, coin = 100, Money.SILVER_ICON
	end
	for _, n in ipairs(shortNumbers(a / unit)) do
		out[#out + 1] = sign .. n[1] .. coin
	end
	return out
end

-- An item's captured acquired value per hour for its list cell, as
-- moneyTexts() with "/h": "?" unpriced, pending for R's run before it has
-- active time.
local function valueRateTexts(e, R)
	if e.value == nil then
		return { Money.Colorize("?", "unknown") }
	elseif e.valuePerHour == nil then
		return { F.pending(R) }
	end
	local mark = e.unknown > 0 and Money.Colorize("*", "risk") or ""
	local out = moneyTexts(e.valuePerHour)
	for i, t in ipairs(out) do
		out[i] = t .. "/h" .. mark
	end
	return out
end

-- Items per hour for an item's hover; pending for R's run before it has
-- active time.
local function rateText(x, R)
	if x == nil then
		return F.pending(R)
	end
	if x > 0 and x < 0.05 then
		return "<0.1/h"
	end
	return F.rate(x) .. "/h"
end

-- Valuation sources of the acquired copies, by the route recorded when each
-- priced copy was picked up, in a fixed order.
local SOURCES = {
	{ route = "AH", name = "AH", icon = "Interface\\Minimap\\Tracking\\Auctioneer" },
	{ route = "Vendor", name = "Vendor", icon = "Interface\\Icons\\INV_Misc_Coin_01" },
	{ route = "DE", name = "Disenchant", icon = "Interface\\Icons\\INV_Enchant_Disenchant" },
}
local MIXED_ICON = "Interface\\Icons\\INV_Misc_Note_01"

-- The sources behind an acquired item's captured Each and Total: those of its
-- priced copies, { { source, copies } ... }; empty when none is recorded.
local function itemSources(e)
	local out, routes = {}, e.value ~= nil and e.row.acquiredRoutes or {}
	for _, src in ipairs(SOURCES) do
		local q = routes[src.route]
		if q and q > 0 then
			out[#out + 1] = { src, q }
		end
	end
	return out
end

-- An item row's hover: its full name and exact figures, plus share, its
-- shareLine(), when given. Each is the average
-- over priced copies when their captured values differ; a partly priced item
-- says how many copies are counted. The source names the valuation of the
-- priced copies, with each source's copies when there are several. Pricing
-- details are in the Items report.
local function itemTip(e, R, share)
	local tip = { e.name, { "Acquired", tostring(e.qty) }, { "Items/h", rateText(e.perHour, R) } }
	if e.value == nil then
		local none = Money.Colorize("Unpriced", "unknown")
		tip[#tip + 1] = { "Each", none }
		tip[#tip + 1] = { "Total", none }
		return tip
	end
	local partial = e.unknown > 0
	local mark = partial and Money.Colorize("*", "risk") or ""
	tip[#tip + 1] = { e.row.acquiredVaried and "Avg each" or "Each", Money.Format(e.unit) }
	tip[#tip + 1] = { "Total", Money.Format(e.value) .. mark }
	tip[#tip + 1] = { "Value/h", F.goldRate(e.valuePerHour, R) .. mark }
	if share then
		tip[#tip + 1] = share
	end
	local sources = itemSources(e)
	if #sources == 1 then
		tip[#tip + 1] = { "Source", sources[1][1].name }
	elseif #sources > 1 then
		tip[#tip + 1] = { "Source", "Mixed" }
		for _, s in ipairs(sources) do
			tip[#tip + 1] = { "  " .. s[1].name, tostring(s[2]) }
		end
	end
	if partial then
		tip[#tip + 1] = Money.Colorize(("%d of %d priced"):format(e.known, e.qty), "risk")
	end
	return tip
end

local items = {} -- the acquired-item list Normal shows
local itemsLive = false -- whether a session is shown (an empty list then says so)
local itemsOf -- the session the list shows
local itemsR -- the report it came from
local itemsKnown = 0 -- the list's known acquired value: the shares' denominator
local itemsPartial = false -- whether any listed copy is unpriced
local itemsTint = {} -- [entry] = its bar's color, from showItems()

-- A share bar: a texture behind row m's icons and text, hidden until
-- paintBar() colors it.
local function shareBar(m)
	local t = m:CreateTexture(nil, "BACKGROUND")
	t:SetPoint("TOPLEFT", m, "TOPLEFT", 0, 0)
	t:SetHeight(ITEM_STEP - 1)
	t:Hide()
	return t
end

-- Colors share bar t rgb: a gradient where the client draws gradients, else a
-- solid fill of similar strength. The base is reset to white first so an
-- earlier row's tint never carries over; an unchanged color is left alone.
local function paintBar(t, rgb)
	local r, g, b = rgb[1], rgb[2], rgb[3]
	local was = t.shareRGB
	if type(was) == "table" and was[1] == r and was[2] == g and was[3] == b then
		return
	end
	t.shareRGB = rgb
	t:SetColorTexture(1, 1, 1, 1)
	local ok = false
	if t.SetGradientAlpha then
		ok = pcall(t.SetGradientAlpha, t, "HORIZONTAL", r, g, b, SHARE_ALPHA, r, g, b, SHARE_FADE)
	elseif t.SetGradient and type(CreateColor) == "function" then
		ok = pcall(t.SetGradient, t, "HORIZONTAL", CreateColor(r, g, b, SHARE_ALPHA), CreateColor(r, g, b, SHARE_FADE))
	end
	if not ok then
		t:SetColorTexture(r, g, b, SHARE_SOLID)
	end
end

-- How strongly item e's bar leans green, 0 to 1: the larger of its share of
-- the known acquired value V and how far its unit value exceeds avg, the
-- quantity-weighted unit value of every priced copy (full strength at
-- STANDOUT times avg). Neither lowers the other, so a bulk material that
-- makes most of the value stays green. A session-relative hint only.
local function barSignal(e, V, avg)
	local c = math.max(0, math.min(1, e.value / V))
	local b = 0
	if e.unit and e.unit > avg then
		b = math.min(1, math.log(e.unit / avg) / math.log(STANDOUT))
	end
	return math.max(c, b)
end

local function tint(s)
	local y, g = SHARE_YELLOW, SHARE_GREEN
	return { y[1] + (g[1] - y[1]) * s, y[2] + (g[2] - y[2]) * s, y[3] + (g[3] - y[3]) * s }
end

-- Item e's share of the list's known acquired value, 0 to 1; nil when
-- unpriced or nothing listed has a known value.
local function shareOf(e)
	if e.value and itemsKnown > 0 then
		return math.max(0, math.min(1, e.value / itemsKnown))
	end
end

-- The hover's share line: a percent to one decimal, <0.1% for a positive
-- share that would round to 0.
local function shareLine(share)
	local pct = share * 100
	local txt = pct > 0 and pct < 0.05 and "<0.1" or (("%.1f"):format(pct):gsub("%.0$", ""))
	return { itemsPartial and "Share of known loot value" or "Loot value share", txt .. "%" }
end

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
	m.count = text(m, "GameFontHighlightSmall", 0, -3, 0)
	m.amount = text(m, "GameFontHighlightSmall", 0, -3, 0, "RIGHT")
	m.share = shareBar(m)
	hover(m)
	m:SetScript("OnHide", dropTip)
	m:EnableMouseWheel(true)
	m:SetScript("OnMouseWheel", scrollItems)
	m:Hide()
	frame.items[i] = m
	return m
end

-- The x and width of a row's parts in a row w wide (see ROW_MIN), right to
-- left: the rate, then itemW for the name and count together.
local function columns(w)
	local rw = RATE_W + math.max(0, math.min(MONEY_GROW, w - ROW_MIN - NAME_GROW))
	local c = { rateW = rw, rate = w - rw }
	c.itemW = c.rate - NAME_GAP - ICON_W
	return c
end

-- The acquired count after an item's name, then shorter forms for a large
-- one; the exact count is on hover.
local function countTexts(q)
	local out = { "x " .. q }
	if q >= 1000 then
		for _, n in ipairs(shortNumbers(q)) do
			out[#out + 1] = "x " .. n[1]
		end
	end
	return out
end

-- An item's name and count in its cell itemW wide: the count follows the
-- name, and a long name is cut before the count is.
local function placeItem(m, e, itemW)
	m.count:SetWidth(COUNT_MAX)
	fitText(m.count, countTexts(e.qty))
	local cw = math.min(COUNT_MAX, math.ceil(m.count:GetStringWidth()))
	m.name:SetText(e.name)
	local nw = math.min(math.ceil(m.name:GetStringWidth()), itemW - COUNT_GAP - cw)
	m.name:SetWidth(nw)
	at(m.count, m, ICON_W + nw + COUNT_GAP, -3, cw)
end

local function clearRow(m)
	m.name:SetText("")
	m.count:SetText("")
	m.amount:SetText("")
	m.share:Hide()
	m.tip = nil
end

-- The rows of the cached list from `offset` that fit listRoom. When not all
-- fit, a range line below and a bar at the right take some of the room.
-- Rebinds rows only: scrolling and resizing rebuild nothing.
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
	for i = 1, math.min(rows, math.max(n, 1)) do
		itemRow(i)
	end
	for i, m in ipairs(frame.items) do
		local e = i <= rows and items[offset + i]
		at(m, frame.list, 0, -(i - 1) * ITEM_STEP)
		m:SetSize(w, ITEM_STEP - 1)
		at(m.amount, m, c.rate, -3, c.rateW)
		if e then
			local tex = icon(e.itemID)
			m.icon:SetTexture(tex)
			m.icon:SetShown(tex ~= nil)
			placeItem(m, e, c.itemW)
			fitText(m.amount, valueRateTexts(e, itemsR))
			local share = shareOf(e)
			local fill = share and w * share or 0
			m.share:SetWidth(fill)
			if fill > 0 then
				paintBar(m.share, itemsTint[e])
			end
			m.share:SetShown(fill > 0)
			m.tip = itemTip(e, itemsR, share and shareLine(share))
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
	itemsKnown, itemsPartial, itemsTint = 0, false, {}
	local copies = 0 -- priced copies, known zeros included: the average's denominator
	for _, e in ipairs(list) do
		if e.value then
			copies = copies + e.known
			if e.value > 0 then
				itemsKnown = itemsKnown + e.value
			end
		end
		itemsPartial = itemsPartial or e.unknown > 0
	end
	if itemsKnown > 0 and copies > 0 then
		local avg = itemsKnown / copies
		for _, e in ipairs(list) do
			if e.value and e.value > 0 then
				itemsTint[e] = tint(barSignal(e, itemsKnown, avg))
			end
		end
	end
	renderItems()
end

-- The last 10 minutes' net per hour, for the hero's hover.
local function recentPace(R)
	local c = R.recent
	if c.unavailable then
		return Money.Colorize("n/a", "unknown")
	end
	return F.goldRate(c.perHour, R) .. (c.complete and "" or Money.Colorize("*", "risk"))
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
		("Rolling %s net/h over the last %s"):format(L, spanLabel(W)) }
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
-- the tick: any change to its rate or item flow.
local function showGraph(g, R)
	g.shows.R, g.shows.tl = R, R and Report.Timeline(R, Panel.Window())
	drawGraph(g)
	for _, h in ipairs(g.hits) do
		if ownsTip(h) then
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
		g.title:SetText(("Rolling %s net/h, last %s"):format(L, spanLabel(W)))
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
		at(g.note, g.plot, 4, -4)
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
	local note = gap >= 70
	g.note:SetText(note and ("Needs a full %s window"):format(L) or "")
	-- Normal's scale: top and bottom at the plot's left edge with the note
	-- below the top one, and 0 at the zero line when clear of them both.
	at(g.note, g.plot, 4, g.full and -(SCALE_H + 4) or -4)
	if g.full then
		g.yHi:SetText(F.compactRate(hi))
		g.yLo:SetText(F.compactRate(lo))
		local zTop = ph - Y(0) - SCALE_H / 2
		local above = (note and 2 * SCALE_H + 4 or SCALE_H + 2) + 2
		at(g.yZero, g.plot, SCALE_X, -zTop)
		g.yZero:SetText((zTop >= above and zTop + SCALE_H <= ph - SCALE_H - 4) and "0" or "")
	end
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

-- A graph hover row's captured total: signed coins, an amber * when some units
-- have no captured value (the known subtotal only), ? when none has.
local function groupValue(e)
	if not e.v then
		return Money.Colorize("?", "unknown")
	end
	local r = Money.Round(e.v)
	local text = Money.Colorize(Money.Format(e.v, { sign = true }), r > 0 and "gain" or r < 0 and "loss" or "neutral")
	return e.unknown > 0 and text .. Money.Colorize("*", "risk") or text
end

-- Hover of one graph bucket, alike on Mini and Normal: the rolling rate at its
-- end, then the item units that moved in that rolling window, signed, with
-- their captured total. Cash counts in the rate without a row. An open hover
-- is redrawn only when its text changed.
local function snapshotTip(self, tl, R, b)
	local W = tl.window
	local d = tl.to - b.to
	local when = d < 0.5 and "now" or ("at -" .. ns.Duration(d))
	local lines = { { ("%s %s"):format(F.window(W), when), F.goldRate(b.rate, R), "head" } }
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

function bucketTip(self)
	local tl, R = self.chart.shows.tl, self.chart.shows.R
	local b = tl and not tl.unavailable and tl.buckets[self.bucket]
	if not b then
		dropTip(self) -- an open hover whose report or bucket is gone
		return
	end
	if GameTooltip then
		snapshotTip(self, tl, R, b)
	end
end

-- The hero's visible amount of v: one coin, gold to one decimal from 1g, else
-- silver to one decimal, else whole copper, "<1" for a tiny nonzero estimate.
-- Texts most precise first, then k/M forms for fitText. A loss is in the loss
-- color; `signed` adds + to a gain. The hover has the exact amount.
local function heroAmounts(v, signed)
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

-- The hero's figures: a Per hour and a Net total column, each a quiet label
-- over its amount, each amount kept to its own column.
local HERO_GAP = 8 -- between the columns

-- The hero's display, cached so a resize refits it without a build: nil when
-- idle, else the rate's and total's texts (most precise first, for fitText)
-- and the hover rows.
local heroShown

-- Places the shown view's hero figures in its current size, fits the cached
-- texts to them and updates the hover. Mini's body is also its expand button.
function renderHero(mini)
	local b, m = mini and frame.mini.body or frame.hero, heroShown
	local W, H = b:GetWidth(), b:GetHeight()
	b.rateLabel:SetShown(m ~= nil)
	b.totalLabel:SetShown(m ~= nil)
	if not m then
		b.sub:SetFontObject("GameFontHighlightSmall")
		at(b.value, b, 0, -1, W)
		at(b.sub, b, 0, -24, W)
		b.value:SetText(Money.Colorize("No session", "unknown"))
		b.sub:SetText("")
		b.tip = mini and { "No session" } or nil
		retip(b)
		return
	end
	-- Labels on one line, amounts on the next, centered in the body's height.
	local colW = math.floor((W - HERO_GAP) / 2)
	local x2, y = W - colW, -math.max(0, math.floor((H - HERO_H) / 2))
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
	if mini then
		tip[#tip + 1] = Money.Colorize("Click to expand", "unknown")
	end
	b.tip = tip
	retip(b)
end

-- The hero of either view: the session's net per hour and net total; the
-- hover sums up the run with exact amounts: session average, net total and
-- last 10 minutes.
local function showHero(R, mini)
	if not R then
		heroShown = nil
		renderHero(mini)
		return
	end
	local mark = R.complete and "" or Money.Colorize("*", "risk")
	local function texts(v, signed, unavailable)
		if v == nil then
			return { unavailable .. mark }
		end
		local out = heroAmounts(v, signed)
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
	heroShown = {
		rates = texts(R.netPerHour, false, F.goldRate(nil, R)),
		totals = texts(R.net, true, F.gold(nil)),
		tip = tip,
	}
	renderHero(mini)
end

-- A status icon: the run's state as a shape, and its name on hover.
local function setStatus(st, state)
	local k = state or "idle"
	for name, parts in pairs(st.parts) do
		for _, t in ipairs(parts) do
			t:SetShown(name == k)
		end
	end
	st.tip = { STATUS_NAME[k] or k }
	retip(st)
end

local function showStatus(state)
	setStatus(frame.status, state)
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

-- One view's session icons for action state a (see actions()).
local function paintControls(view, a)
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

-- Normal's and Mini's session icons, both kept current whichever is shown.
local function showControls(cur)
	local a = actions(cur)
	for _, view in ipairs({ frame.std, frame.mini }) do
		paintControls(view, a)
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
	frame.state:SetText(R and ns.Duration(R.active) or "")
	showStatus(state)
	local mode = Panel.Mode()
	local mini = mode == "mini"
	showTrend(mini and frame.mini or frame.std, R)
	if graphOpen(mode) then
		showGraph(graphs[mode], R)
	end
	showHero(R, mini)
	if not mini then
		showItems(R)
	end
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

-- The panel's look, shared with the report so its status icon, figures,
-- amounts and session icons match Mini and Normal.
Panel.Art = {
	hover = hover,
	retip = retip,
	dropTip = dropTip,
	fitText = fitText,
	moneyTexts = moneyTexts,
	heroAmounts = heroAmounts,
	shortNumbers = shortNumbers,
	icon = icon,
	statusIcon = statusIcon,
	setStatus = setStatus,
	controlIcons = controlIcons,
	paintControls = paintControls,
	actions = actions,
	recentPace = recentPace,
	SOURCES = SOURCES,
	MIXED_ICON = MIXED_ICON,
	DISC = DISC,
}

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
