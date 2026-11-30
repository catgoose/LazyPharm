local _, ns = ...

-- The small session panel: recording state, the estimated net per hour and
-- total, the top acquired-item rates of the current session, Start/Stop and a
-- button for the full report. It reads the same Report model as the report.
local Panel = {}
ns.Panel = Panel

local Money, Report, F = ns.Money, ns.Report, ns.UI.Format

local frame, db
local dirty = true
local WIDTH, HEIGHT = 300, 186
local ITEM_LINES = 3
local LIST_Y = -70 -- list header; item lines follow

local function main()
	return ns.Main
end

------------------------------------------------------------------------------
-- Acquired-item rates
------------------------------------------------------------------------------

-- Sources of items gained this session, of any item class. Purchases and
-- transfers (mail, bank, trade) are not gains; opening and paused stock never
-- reach inBy. Unknown-source gains are listed under that honest label.
local ACQUIRED = { loot = true, skinning = true, mining = true, herbalism = true, fishing = true, disenchant = true, crafting = true, unknown = true }

-- Gross units acquired per active hour for each item of report R, one entry
-- per item, highest quantity first. Later use or sale does not lower the rate.
function Panel.Items(R)
	local out = {}
	for _, row in ipairs(R.rows) do
		local qty = 0
		for src in pairs(ACQUIRED) do
			qty = qty + (row.inBy[src] or 0)
		end
		if qty > 0 then
			local perHour = ns.PerHour(qty, R.active)
			out[#out + 1] = {
				itemID = row.itemID,
				name = (row.info and row.info.name) or row.name,
				qty = qty,
				perHour = perHour,
				stackSize = row.stackSize,
				stacksPerHour = row.stackSize and perHour and perHour / row.stackSize or nil,
				row = row,
			}
		end
	end
	table.sort(out, function(a, b)
		if a.qty ~= b.qty then
			return a.qty > b.qty
		end
		if a.name ~= b.name then
			return a.name < b.name
		end
		return a.itemID < b.itemID
	end)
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

local function button(text, width, onClick)
	local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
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
	local p = db.ui.panel.point
	if p then
		frame:SetPoint(p[1], UIParent, p[2] or p[1], p[3] or 0, p[4] or 0)
	else
		frame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -220, -220)
	end

	-- Only the header drags, so moving the panel never presses a button.
	local handle = CreateFrame("Frame", nil, frame)
	handle:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
	handle:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -28, 0)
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

	frame.title = text(frame, "GameFontNormal", 10, -8, 80)
	frame.title:SetText("LazyPharm")
	frame.state = text(frame, "GameFontHighlightSmall", 90, -9, WIDTH - 90 - 30)

	frame.close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	frame.close:SetSize(24, 24)
	frame.close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2, -2)
	frame.close:SetScript("OnClick", function()
		Panel.Hide()
	end)

	-- Headline: estimated net per hour, the report's figure.
	local head = CreateFrame("Frame", nil, frame)
	head:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -30)
	head:SetSize(WIDTH - 20, 36)
	frame.headLabel = text(head, "GameFontNormal", 0, -2, 80)
	frame.headValue = text(head, "GameFontHighlightLarge", 80, 0, WIDTH - 20 - 80, "RIGHT")
	frame.sub = text(head, "GameFontHighlightSmall", 0, -21, WIDTH - 20)
	hover(head)
	frame.head = head

	frame.listLabel = text(frame, "GameFontNormalSmall", 10, LIST_Y, 120)
	frame.listLabel:SetText("Top items")
	frame.listRate = text(frame, "GameFontNormalSmall", WIDTH - 10 - 120, LIST_Y, 120, "RIGHT")
	frame.listRate:SetText("Acquired/h")

	frame.items = {}
	for i = 1, ITEM_LINES do
		local m = CreateFrame("Frame", nil, frame)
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
	local more = CreateFrame("Frame", nil, frame)
	more:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, LIST_Y - 16 - ITEM_LINES * 17)
	more:SetSize(WIDTH - 20, 14)
	more.text = text(more, "GameFontDisableSmall", 18, -1, WIDTH - 20 - 18)
	hover(more)
	frame.more = more

	frame.start = button("Start", 76, function()
		local M = main()
		local cur = M.Current()
		local before = #M.History()
		act(cur and cur.state == "paused" and M.Resume or M.Start)
		-- Starting archives a stopped run; keep an open history view on the same run.
		if ns.UI.viewIndex and #M.History() > before then
			ns.UI.viewIndex = ns.UI.viewIndex + (#M.History() - before)
			ns.UI.Refresh()
		end
	end)
	frame.start:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 8, 8)
	frame.stop = button("Stop", 64, function()
		act(main().Stop)
	end)
	frame.stop:SetPoint("LEFT", frame.start, "RIGHT", 4, 0)
	frame.popout = button("Full report", 100, function()
		ns.UI.OpenReport()
	end)
	frame.popout:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -8, 8)
	frame.popout.tip = { "Open full report" }
	hover(frame.popout)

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
	local parts = {}
	for _, src in ipairs(ns.SortedKeys(e.row.inBy)) do
		if ACQUIRED[src] and e.row.inBy[src] > 0 then
			parts[#parts + 1] = ("%s %d"):format(Report.SOURCE_LABEL[src] or src, e.row.inBy[src])
		end
	end
	tip[#tip + 1] = "From " .. table.concat(parts, ", ")
	return tip
end

local function showItems(R)
	local list = R and Panel.Items(R) or {}
	for i, m in ipairs(frame.items) do
		local e = list[i]
		if e then
			local tex = icon(e.itemID)
			m.icon:SetTexture(tex)
			m.icon:SetShown(tex ~= nil)
			m.name:SetText(e.name)
			m.rate:SetText(e.perHour and (F.rate(e.perHour) .. "/h") or F.rate(nil))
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

function Panel.Refresh()
	if not frame or not frame:IsShown() then
		return
	end
	dirty = false
	local cur = main().Current()
	local R = cur and main().Build(cur)
	frame.start:SetText(cur and cur.state == "paused" and "Resume" or "Start")
	frame.start:SetEnabled(not (cur and cur.state == "recording"))
	frame.stop:SetEnabled(cur ~= nil and cur.state ~= "stopped")
	if not R then
		frame.state:SetText("Idle")
		frame.headLabel:SetText("No session yet")
		frame.headValue:SetText("")
		frame.sub:SetText("Press Start; it records until you Stop.")
		frame.head.tip = nil
		showItems(nil)
		return
	end
	frame.state:SetText(("%s  %s"):format(STATE[cur.state] or cur.state, ns.Duration(R.active)))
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
end

function Panel.Hide()
	if not frame then
		return
	end
	db.ui.panel.shown = false
	frame:Hide()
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
