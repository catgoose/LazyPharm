-- Load-order and wiring smoke test: loads every TOC file against permissive WoW
-- API fakes, then drives login, start, loot, skinning, money, item use, a
-- disenchant, death, vendor, stop, reload and history through the real event
-- handlers, slash commands and window. It catches nil references and wiring
-- mistakes; it does not prove client API behavior.
-- Run from the repository root:  lua5.1 LazyPharm/tests/smoke.lua

local root = (arg and arg[0] or ""):match("^(.*)/tests/smoke%.lua$") or "LazyPharm"
local failures = 0
local combatMode = arg and arg[1] or "available"
local combatAvailable = combatMode == "available"
local forbiddenAttempts = 0
local function check(cond, msg)
	if not cond then
		failures = failures + 1
		print("FAIL " .. msg)
	end
end

-- Approximate glyph widths (frame units) for the fonts the addon uses, so
-- layout checks can tell whether text fits its assigned width. Real fit still
-- needs the game client.
local FONT_W = {
	GameFontNormal = 7, GameFontHighlight = 7, GameFontNormalSmall = 6, GameFontHighlightSmall = 6,
	GameFontDisableSmall = 6, GameFontHighlightLarge = 9, GameFontNormalLarge = 9,
}
local function measure(text, font)
	local t = tostring(text or "")
	local icons = 0
	t = t:gsub("|T.-|t", function()
		icons = icons + 1
		return ""
	end)
	t = t:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h(.-)|h", "%1"):gsub("||", "|")
	local chars = #(t:gsub("[\128-\191]", ""))
	return chars * (FONT_W[font] or 7) + icons * 12
end

-- Text without color codes, as it reads.
local function plain(text)
	return (tostring(text or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
end
-- Normal graph G's labels inside its plot: the scale, note and previous-window
-- label within the plot and clear of each other; the title and time labels
-- outside it. Returns nil or what failed.
local function graphLabelsFit(G)
	local pw, ph, boxes = G.pw, G.ph, {}
	for _, k in ipairs({ "yHi", "yZero", "yLo", "note", "prevLabel" }) do
		local fs = G[k]
		local t = fs:GetText()
		-- Font strings show unless hidden; only the previous-window label is.
		if (k ~= "prevLabel" or fs:IsShown()) and t and t ~= "" then
			local p = fs._point
			if p[2] ~= G.plot then
				return k .. " outside the plot"
			end
			-- A long unavailable note is cut at the plot's width; the rest must fit.
			local cut = k == "note" and fs:IsTruncated()
			local tw = cut and fs._w or fs:GetStringWidth()
			local x = fs._justify == "RIGHT" and p[4] + fs._w - tw or p[4]
			local top = p[1] == "BOTTOMLEFT" and ph - p[5] - 10 or -p[5]
			if (fs:IsTruncated() and not cut) or x < 0 or x + tw > pw or top < 0 or top + 10 > ph or fs._w <= 0 then
				return k .. " out of bounds: " .. plain(t)
			end
			for _, b in ipairs(boxes) do
				if x < b.x + b.w and b.x < x + tw and top < b.top + 10 and b.top < top + 10 then
					return k .. " overlaps " .. b.k
				end
			end
			boxes[#boxes + 1] = { k = k, x = x, w = tw, top = top }
		end
	end
	local P = G.profile.plot
	local xs = {}
	for _, k in ipairs({ "xLeft", "xMid", "xRight" }) do
		local fs = G[k]
		if fs._point[5] ~= -(P.top + ph + 2) or fs:IsTruncated() then
			return k .. " not below the plot"
		end
		xs[#xs + 1] = fs._point[4]
	end
	if xs[1] ~= 0 or xs[1] + 60 > xs[2] or xs[2] + 60 > xs[3] or xs[3] + 60 > pw then
		return "time labels overlap"
	end
	if G.title._point[5] ~= -1 or G.title:IsTruncated() or plain(G.title:GetText()):find("hover", 1, true) then
		return "title: " .. plain(G.title:GetText())
	end
	return nil
end

-- No rendered "warming" wording anywhere.
local function noWarming(text)
	return not plain(text):lower():find("warm", 1, true)
end

-- The client's texture gradient: "color" (SetGradient with color objects,
-- as current clients have), "alpha" (an older client's SetGradientAlpha) or
-- "none". Textures get exactly that method, never the permissive default.
local gradientAPI = "color"
_G.CreateColor = function(r, g, b, a)
	return { GetRGBA = function()
		return r, g, b, a
	end }
end

local function widget(name)
	local w = { _scripts = {}, _shown = false, _name = name, _text = "" }
	setmetatable(w, {
		__index = function()
			return function()
				return nil
			end
		end,
	})
	function w:SetScript(k, f)
		self._scripts[k] = f
	end
	function w:GetScript(k)
		return self._scripts[k]
	end
	function w:SetParent(p)
		self._parent = p
	end
	function w:RegisterForClicks(...)
		self._clicks = { ... }
	end
	function w:SetJustifyH(j)
		self._justify = j
	end
	function w:SetPoint(...)
		self._point = { ... }
		self._points = rawget(self, "_points") or {}
		self._points[(...)] = self._point
	end
	function w:ClearAllPoints()
		self._points = {}
	end
	function w:GetPoint()
		local p = self._point or { "CENTER" }
		return p[1], nil, p[3] or p[1], p[4] or 0, p[5] or 0
	end
	function w:Show()
		local was = self._shown
		self._shown = true
		if not was and self._scripts.OnShow then
			self._scripts.OnShow(self)
		end
	end
	function w:Hide()
		local was = self._shown
		self._shown = false
		if was and self._scripts.OnHide then
			self._scripts.OnHide(self)
		end
	end
	function w:SetShown(v)
		if v then
			self:Show()
		else
			self:Hide()
		end
	end
	function w:IsShown()
		return self._shown
	end
	function w:SetAlpha(a)
		self._alpha = a
	end
	function w:GetAlpha()
		return rawget(self, "_alpha") or 1
	end
	function w:SetText(t)
		self._text = t
	end
	function w:GetText()
		return self._text
	end
	function w:CreateFontString(n, _, font)
		local fs = widget(n)
		fs._font = font
		fs._parent = self
		return fs
	end
	function w:SetFontObject(f)
		self._font = f
	end
	function w:SetWidth(x)
		self._w = x
	end
	function w:GetWidth()
		return self._w or 0
	end
	function w:SetHeight(y)
		self._h = y
	end
	function w:GetStringWidth()
		return measure(self._text, self._font)
	end
	function w:IsTruncated()
		return self._font ~= nil and (self._w or 0) > 0 and measure(self._text, self._font) > self._w
	end
	function w:SetTextColor(r, g, b)
		self._rgb = { r, g, b }
	end
	function w:LockHighlight()
		self._locked = true
	end
	function w:UnlockHighlight()
		self._locked = false
	end
	function w:IsEnabled()
		return self._enabled ~= false
	end
	function w:SetMinMaxValues(a, b)
		self._min, self._max = a, b
	end
	function w:GetMinMaxValues()
		return self._min, self._max
	end
	function w:SetValue(v)
		local lo, hi = rawget(self, "_min"), rawget(self, "_max")
		if lo and hi then
			v = math.max(lo, math.min(hi, v)) -- a slider keeps its value in range
		end
		self._value = v
		if self._scripts.OnValueChanged then
			self._scripts.OnValueChanged(self, v)
		end
	end
	function w:GetValue()
		return self._value
	end
	-- Scrolling: wheel and clipping state, and a slider's look and steps.
	function w:EnableMouseWheel(v)
		self._wheel = v
	end
	function w:SetClipsChildren(v)
		self._clips = v
	end
	function w:SetOrientation(v)
		self._orientation = v
	end
	function w:SetThumbTexture(t)
		self._thumb = t
	end
	function w:SetValueStep(v)
		self._step = v
	end
	function w:SetHorizontalScroll(v)
		self._hscroll = v
	end
	function w:SetScale(v)
		self._scale = v
	end
	function w:GetScale()
		return self._scale or 1
	end
	-- Line segments: their end points, relative to `rel`, kept for layout checks.
	function w:CreateLine(n, layer)
		local l = widget(n)
		l._parent, l._layer = self, layer
		function l:SetStartPoint(p, rel, x, y)
			self._start = { p, rel, x or 0, y or 0 }
		end
		function l:SetEndPoint(p, rel, x, y)
			self._end = { p, rel, x or 0, y or 0 }
		end
		function l:SetThickness(v)
			self._thickness = v
		end
		self._lines = rawget(self, "_lines") or {}
		self._lines[#self._lines + 1] = l
		return l
	end
	function w:CreateTexture(n, layer)
		local t = widget(n)
		t._parent, t._layer = self, layer
		t.SetGradient, t.SetGradientAlpha = false, false
		if gradientAPI == "color" then
			function t:SetGradient(o, a, b)
				assert(type(a) == "table" and type(b) == "table", "SetGradient takes color objects")
				self._gradient = { o, { a.GetRGBA() }, { b.GetRGBA() } }
			end
		elseif gradientAPI == "alpha" then
			function t:SetGradientAlpha(o, ...)
				local c = { ... }
				assert(#c == 8, "SetGradientAlpha takes two RGBA colors")
				self._gradient = { o, { c[1], c[2], c[3], c[4] }, { c[5], c[6], c[7], c[8] } }
			end
		end
		self._textures = rawget(self, "_textures") or {}
		self._textures[#self._textures + 1] = t
		return t
	end
	-- Texture state, recorded so layout checks can read the art a button shows.
	function w:SetNormalTexture(t)
		self._normalTex = t
	end
	function w:SetPushedTexture(t)
		self._pushedTex = t
	end
	function w:SetDisabledTexture(t)
		self._disabledTex = t
	end
	function w:SetHighlightTexture(t, mode)
		self._highlightTex, self._highlightMode = t, mode
	end
	function w:SetTexture(t)
		self._tex = t
	end
	function w:SetColorTexture(...)
		self._colorTex = { ... }
	end
	function w:SetVertexColor(...)
		self._vertex = { ... }
	end
	function w:SetDesaturated(v)
		self._desaturated = v
	end
	function w:SetMotionScriptsWhileDisabled(v)
		self._motionWhileDisabled = v
	end
	function w:SetSize(x, y)
		local changed = x ~= rawget(self, "_w") or y ~= rawget(self, "_h")
		self._w, self._h = x, y
		if changed and self._scripts.OnSizeChanged then
			self._scripts.OnSizeChanged(self, x, y)
		end
	end
	function w:GetHeight()
		return rawget(self, "_h") or 0
	end
	-- Native resizing: bounds, the sizing corner and stops are recorded; a
	-- test moves the corner with SetSize, which fires OnSizeChanged.
	function w:SetResizable(v)
		self._resizable = v
	end
	function w:SetResizeBounds(...)
		self._bounds = { ... }
	end
	function w:StartSizing(point)
		self._sizingFrom = point
	end
	function w:StopMovingOrSizing()
		self._sizingFrom = nil
		self._stops = (rawget(self, "_stops") or 0) + 1
	end
	function w:GetLeft()
		return rawget(self, "_left") or 100
	end
	function w:GetTop()
		return rawget(self, "_top") or 700
	end
	function w:GetEffectiveScale()
		return rawget(self, "_scale") or 1
	end
	function w:SetFrameLevel(v)
		self._level = v
	end
	function w:GetFrameLevel()
		return rawget(self, "_level") or 1
	end
	function w:SetUserPlaced(v)
		self._userPlaced = v
	end
	function w:SetEnabled(v)
		self._enabled = v
	end
	function w:SetChecked(v)
		self._checked = v and true or false
	end
	function w:GetChecked()
		return self._checked == true
	end
	function w:RegisterEvent(e)
		if e == "COMBAT_LOG_EVENT_UNFILTERED" and not combatAvailable then
			-- A protected-action popup is a side effect, not a catchable error.
			forbiddenAttempts = forbiddenAttempts + 1
			return
		end
		if e == "CRAFT_SHOW" then
			error("unknown event") -- one missing event must not break the rest
		end
		self._events = rawget(self, "_events") or {}
		self._events[e] = true
	end
	return w
end

local frames = {}
_G.CreateFrame = function(kind, name, parent, template)
	local w = widget(name)
	w._kind, w._template = kind, template
	w:SetParent(parent)
	if template == "UIPanelButtonTemplate" then
		w._font = "GameFontNormal"
	end
	if template and template:find("BasicFrameTemplate") then
		w.TitleText = widget()
	end
	frames[#frames + 1] = w
	if name then
		_G[name] = w
	end
	return w
end
_G.UIParent = widget("UIParent")
_G.UISpecialFrames = { "GameMenuFrame", "CharacterFrame" }
_G.tinsert = table.insert
local printed = {}
_G.DEFAULT_CHAT_FRAME = {
	AddMessage = function(_, m)
		printed[#printed + 1] = m
	end,
}
_G.GameTooltip = widget("GameTooltip")
-- The tooltip's owner and lines, both single and double, kept until the next
-- SetOwner; hiding releases the owner.
function GameTooltip:SetOwner(o)
	self._owner, self._tipLines = o, {}
end
function GameTooltip:AddLine(t)
	self._tipLines = rawget(self, "_tipLines") or {}
	self._tipLines[#self._tipLines + 1] = { t }
end
function GameTooltip:AddDoubleLine(l, r)
	self._tipLines = rawget(self, "_tipLines") or {}
	self._tipLines[#self._tipLines + 1] = { l, r }
end
function GameTooltip:Hide()
	self._shown, self._owner = false, nil
end
function GameTooltip:IsOwned(o)
	return self._shown and self._owner == o
end
_G.SlashCmdList = {}
_G.date = os.date

local clock = 1000000
_G.time = function()
	return clock
end
_G.GetTime = function()
	return clock
end

local tickers = {}
_G.C_Timer = {
	NewTicker = function(_, fn)
		tickers[#tickers + 1] = fn
	end,
	After = function(_, fn)
		fn()
	end,
}
local function tick(n)
	for _ = 1, n or 1 do
		clock = clock + 1
		for _, f in ipairs(tickers) do
			f()
		end
	end
end

-- Hooks: wrap the original so the real call path runs the post-hook.
_G.hooksecurefunc = function(a, b, c)
	local tbl, name, fn = a, b, c
	if type(a) == "string" then
		tbl, name, fn = _G, a, b
	end
	local orig = tbl[name]
	tbl[name] = function(...)
		local r = { orig(...) }
		fn(...)
		return unpack(r)
	end
end

-- Auction house and mailbox: the calls do nothing here (no transaction is
-- ever performed); the addon's post-hooks read the inbox row as the client
-- still shows it when the call returns.
_G.C_AuctionHouse = {
	PostItem = function() end,
	PostCommodity = function() end,
	PlaceBid = function() end,
	ConfirmCommoditiesPurchase = function() end,
}
_G.AUCTION_EXPIRED_MAIL_SUBJECT = "Auction expired: %s"
_G.AUCTION_REMOVED_MAIL_SUBJECT = "Auction cancelled: %s"
_G.AUCTION_OUTBID_MAIL_SUBJECT = "Outbid on %s"
local inbox = {} -- [row] = { subject, money, cod, items = {{id, n}}, invoice = {type, name, bid, count} }
local mailNames = { [2589] = "Linen Cloth", [2580] = "Linen Robe" }
_G.GetInboxHeaderInfo = function(i)
	local m = inbox[i]
	if m then
		return nil, nil, "Sender", m.subject, m.money or 0, m.cod or 0, 30, #(m.items or {})
	end
end
_G.GetInboxInvoiceInfo = function(i)
	local v = inbox[i] and inbox[i].invoice
	if v then
		return v.type, v.name, "Buyer", v.bid, v.bid, 0, 0, 0, 0, 0, v.count
	end
end
_G.GetInboxItem = function(i, a)
	local it = inbox[i] and inbox[i].items and inbox[i].items[a]
	if it then
		return mailNames[it[1]] or "?", it[1], nil, it[2]
	end
end
_G.TakeInboxItem = function() end
_G.TakeInboxMoney = function() end
_G.AutoLootMailItem = function() end

-- Character state.
local money = 50000
local bags = {} -- [bag] = { [slot] = {itemID, stackCount, hyperlink} }
local equipped = {}
local dead = false
local targeting = false
_G.GetMoney = function()
	return money
end
_G.UnitName = function()
	return "Tester"
end
_G.GetRealmName = function()
	return "Forever"
end
_G.UnitGUID = function()
	return "Player-1-0001"
end
_G.UnitIsDeadOrGhost = function()
	return dead
end
local zoneName = "Feralas"
_G.GetRealZoneText = function()
	return zoneName
end
local subzone = "Camp Mojache"
_G.GetSubZoneText = function()
	return subzone
end
_G.C_Map = { GetBestMapForUnit = function()
	return 1444
end }
_G.SpellIsTargeting = function()
	return targeting
end
_G.GetSpellInfo = function(id)
	local names = { [8613] = "Skinning", [13262] = "Disenchant", [2575] = "Mining" }
	return names[id] or (id == 3170 and "Brew Potion" or nil)
end
_G.GetInventoryItemID = function(_, slot)
	return equipped[slot]
end
_G.NUM_BAG_SLOTS = 4
_G.C_Container = {
	GetContainerNumSlots = function(bag)
		return bag <= 4 and 16 or 0
	end,
	GetContainerItemInfo = function(bag, slot)
		return bags[bag] and bags[bag][slot]
	end,
	UseContainerItem = function() end,
}

local ITEMS = {
	[4304] = { "Thick Leather", 1, 40, 20, "", 150, 7, 0, nil },
	[3385] = { "Mana Potion", 1, 40, 5, "", 100, 0, 0, nil },
	[5000] = { "Broken Fang", 0, 30, 10, "", 300, 15, 0, nil },
	[15000] = { "Green Sword", 2, 58, 1, "INVTYPE_WEAPON", 2000, 2, 7, 2 },
	[15001] = { "Blue Sword", 3, 52, 1, "INVTYPE_WEAPON", 3000, 2, 7, 2 },
	[14344] = { "Large Brilliant Shard", 3, 55, 20, "", 0, 7, 0, nil },
	[2772] = { "Iron Ore", 1, 30, 20, "", 150, 7, 0, nil },
	[3818] = { "Fadeleaf", 1, 32, 20, "", 50, 7, 0, nil },
	[2589] = { "Linen Cloth", 1, 10, 20, "", 13, 7, 0, nil },
	[2580] = { "Linen Robe", 1, 12, 1, "INVTYPE_ROBE", 300, 4, 1, 2 },
}
local function link(id)
	return ("|cffffffff|Hitem:%d::::::::60:::::|h[%s]|h|r"):format(id, ITEMS[id] and ITEMS[id][1] or "?")
end
_G.C_Item = {
	GetItemIconByID = function(id)
		return ITEMS[id] and ("icon:" .. id) or nil
	end,
	GetItemInfo = function(v)
		local id = type(v) == "number" and v or tonumber(tostring(v):match("item:(%d+)"))
		local t = ITEMS[id]
		if not t then
			return nil
		end
		return t[1], link(id), t[2], t[3], 1, "", "", t[4], t[5], 0, t[6], t[7], t[8], t[9]
	end,
	GetItemInfoInstant = function(name)
		for id, t in pairs(ITEMS) do
			if t[1] == name then
				return id
			end
		end
	end,
	RequestLoadItemDataByID = function() end,
	GetItemID = function(location)
		return type(location) == "table" and location.itemID or nil
	end,
}

local function setBag(id, qty, bag, slot)
	bags[bag or 0] = bags[bag or 0] or {}
	if qty and qty > 0 then
		bags[bag or 0][slot or 1] = { itemID = id, stackCount = qty, hyperlink = link(id) }
	else
		bags[bag or 0][slot or 1] = nil
	end
end

-- Loot window.
local lootSlots = {}
_G.GetNumLootItems = function()
	return #lootSlots
end
_G.GetLootSlotLink = function(i)
	return link(lootSlots[i].id)
end
_G.GetLootSlotInfo = function(i)
	return nil, nil, lootSlots[i].qty
end
_G.GetLootSourceInfo = function(i)
	return lootSlots[i].guid
end
_G.GetLootSlotType = function()
	return 1
end
_G.IsFishingLoot = function()
	return false
end
local combat = {}
_G.CombatLogGetCurrentEventInfo = function()
	return unpack(combat)
end
if combatMode ~= "unknown" then
	_G.C_CombatLog = { IsCombatLogRestricted = function()
		if combatMode == "broken" then
			error("unavailable permission query")
		end
		return combatMode == "restricted"
	end }
end
_G.C_EventUtils = { IsCallbackEvent = function()
	return combatMode == "callback"
end }

-- Auctionator public API v1.
_G.Auctionator = { API = { v1 = {
	GetAuctionPriceByItemID = function(_, id)
		return ({ [4304] = 1000, [3385] = 500, [14344] = 20000, [11176] = 1000, [16203] = 9000, [16204] = 1500 })[id]
	end,
	GetAuctionAgeByItemID = function()
		return 0
	end,
	GetAuctionPriceByItemLink = function(_, l)
		return l:find("item:15000") and 7000 or nil
	end,
	GetAuctionAgeByItemLink = function()
		return 1
	end,
} } }

-- Load the addon in TOC order.
local ns = {}
local toc = {}
for line in io.lines(root .. "/LazyPharm.toc") do
	line = line:gsub("\r$", "")
	if line ~= "" and not line:match("^##") then
		toc[#toc + 1] = line
	end
end
for _, f in ipairs(toc) do
	local chunk = assert(loadfile(root .. "/" .. f))
	chunk("LazyPharm", ns)
end
check(forbiddenAttempts == 0, "startup never attempts restricted combat-log registration")

local eventFrame
for _, w in ipairs(frames) do
	if rawget(w, "_events") and w._events.CHAT_MSG_LOOT then
		eventFrame = w
	end
end
assert(eventFrame, "event frame registered")
local function fire(event, ...)
	if eventFrame._events[event] then
		eventFrame._scripts.OnEvent(eventFrame, event, ...)
	end
end
local function slash(msg)
	SlashCmdList.LAZYPHARM(msg)
end
check(SLASH_LAZYPHARM1 == "/lph" and SLASH_LAZYPHARM2 == "/lazypharm", "slash aliases")
local missing = {}
for _, event in ipairs(ns.missingEvents) do
	missing[event] = true
end
check(missing.CRAFT_SHOW and #ns.missingEvents == (combatAvailable and 1 or 2), "missing events recorded")
check(not not eventFrame._events.COMBAT_LOG_EVENT_UNFILTERED == combatAvailable,
	"combat-log subscription requires explicit client permission")

local lineID = 0
local function chatLoot(text)
	lineID = lineID + 1
	fire("CHAT_MSG_LOOT", text, "", "", "", "", "", 0, 0, "", 0, lineID)
	return lineID
end

-- Login with opening stock.
setBag(3385, 10, 0, 1)
setBag(5000, 4, 0, 2)
fire("ADDON_LOADED", "LazyPharm")
fire("PLAYER_LOGIN")
check(type(LazyPharmDB) == "table" and LazyPharmDB.schema == 2, "saved data initialized")
do
	local own = {}
	for i = 3, #UISpecialFrames do
		own[UISpecialFrames[i]] = (own[UISpecialFrames[i]] or 0) + 1
	end
	check(UISpecialFrames[1] == "GameMenuFrame" and UISpecialFrames[2] == "CharacterFrame" and #UISpecialFrames == 4
		and own.LazyPharmFrame == 1 and own.LazyPharmConfig == 1, "Escape registry preserved, own report and settings frames added once")
end

local M = ns.Main
local UI, Panel, Config = ns.UI, ns.Panel, ns.Config
local P = LazyPharmPanel
-- The one visible farming view: "mini", "standard", "report", "both" or nil.
local function visibleView()
	local p, r = P:IsShown(), LazyPharmFrame:IsShown()
	if p and r then
		return "both"
	end
	return r and "report" or (p and Panel.Mode() or nil)
end
-- Bottom of Normal's item list (y from the panel's top): the viewport, or the
-- range line below it when shown.
local function listBottom()
	local y = P.list._point[5] - P.list._h
	if P.more:IsShown() then
		y = math.min(y, P.more._point[5] - P.more._h)
	end
	return y
end
-- Number of item rows shown, and whether each shown row is inside the viewport.
local function shownItems()
	local n = 0
	for _, m in ipairs(P.items) do
		if m:IsShown() then
			n = n + 1
			check(m._parent == P.list and -m._point[5] + 16 <= P.list._h, "item row inside the list viewport")
		end
	end
	return n
end
-- Hover line of a one-line report hint.
local function hintText(b)
	local lines, addLine = {}, GameTooltip.AddLine
	GameTooltip.AddLine = function(_, t)
		lines[#lines + 1] = t
	end
	b._scripts.OnEnter(b)
	GameTooltip.AddLine = addLine
	return lines[1]
end
-- A report list entry's visible texts, one line.
function entryText(e)
	local out = { e.text or "" }
	for _, k in ipairs({ "qty", "value", "value2" }) do
		local v = e[k]
		out[#out + 1] = type(v) == "table" and v[1] or v
	end
	out[#out + 1] = e.sub
	local parts = {}
	for _, t in pairs(out) do
		parts[#parts + 1] = tostring(t)
	end
	return table.concat(parts, "  ")
end
-- The state the report's status icon shows: the one part group shown.
function reportStatus()
	for name, parts in pairs(LazyPharmFrame.status.parts) do
		if parts[1]:IsShown() then
			return name
		end
	end
end
-- A hover's lines as GameTooltip shows them: "left\tright" or the line.
function tipOf(owner)
	owner._scripts.OnEnter(owner)
	local out = {}
	for i, l in ipairs(GameTooltip._tipLines or {}) do
		out[i] = plain(l[2] and (l[1] .. "\t" .. l[2]) or l[1])
	end
	return table.concat(out, "\n")
end
-- Mini's body hover as GameTooltip shows it: rows of { left[, right] }.
local function miniTip()
	local b = P.mini.body
	b._scripts.OnEnter(b)
	local rows = GameTooltip._tipLines
	b._scripts.OnLeave(b)
	return rows
end
-- Mini's visible amount of v as it reads: one coin, gold from 1g or silver
-- from 1s to one decimal (a trailing .0 dropped), else whole copper or "<1".
local function miniAmount(v, signed)
	local Mo = ns.Money
	local a = math.abs(v)
	local sign = v < 0 and "-" or (signed and v > 0 and "+" or "")
	local n, coin = nil, Mo.COPPER_ICON
	-- A lower coin whose display would read 100 moves up a coin.
	if a >= 10000 or ("%.1f"):format(a / 100) == "100.0" then
		n, coin = ("%.1f"):format(a / 10000), Mo.GOLD_ICON
	elseif a >= 100 or Mo.Round(a) == 100 then
		n, coin = ("%.1f"):format(a / 100), Mo.SILVER_ICON
	else
		n = a == 0 and "0" or (Mo.Round(a) == 0 and "<1" or tostring(Mo.Round(a)))
	end
	return sign .. n:gsub("%.0$", "") .. " " .. coin
end
-- Approximate line heights of the fonts Mini's figures use.
local FONT_H = { GameFontHighlightLarge = 18, GameFontHighlight = 14, GameFontHighlightSmall = 12, GameFontDisableSmall = 12 }
-- Mini's labels and amounts placed in the body: the two labels whole, every
-- box inside the body, no two boxes overlapping, as two equal columns with
-- aligned labels and amounts. Returns ok and the first problem.
local function miniLayout(b)
	local fs = { b.rateLabel, b.totalLabel, b.value, b.sub }
	local box = {}
	for i, f in ipairs(fs) do
		local p = f._point
		-- Fake font strings start hidden; only the labels are ever hidden.
		if (i <= 2 and not f:IsShown()) or not p or p[2] ~= b or p[1] ~= "TOPLEFT" then
			return false, "not placed in the body: " .. i
		end
		box[i] = { x = p[4], y = -p[5], w = f._w, h = FONT_H[f._font] or 14 }
		local r = box[i]
		if r.x < 0 or r.y < 0 or r.x + r.w > b._w or r.y + r.h > b._h then
			return false, "outside the body: " .. i
		end
		if f:IsTruncated() then
			return false, "truncated: " .. tostring(f:GetText())
		end
	end
	for i = 1, 4 do
		for j = i + 1, 4 do
			local p, q = box[i], box[j]
			if p.x < q.x + q.w and q.x < p.x + p.w and p.y < q.y + q.h and q.y < p.y + p.h then
				return false, ("overlap %d %d"):format(i, j)
			end
		end
	end
	if plain(b.rateLabel:GetText()) ~= "Per hour" or plain(b.totalLabel:GetText()) ~= "Net total" then
		return false, "labels"
	end
	local rl, tl, v, t = box[1], box[2], box[3], box[4]
	local ok = rl.x == 0 and v.x == 0 and tl.x == t.x and tl.x > v.w and t.x + t.w == b._w and rl.w == tl.w and v.w == t.w
		and rl.y == tl.y and v.y == t.y and v.y > rl.y and b.value._justify == "LEFT" and b.sub._justify == "LEFT"
		and b.value._font == "GameFontHighlightLarge" and b.sub._font == "GameFontHighlightLarge"
	return ok, ok or "columns"
end
-- Where a font string's text starts and ends as drawn, by its justification.
local function textSpan(fs)
	local tw = math.min(fs._w, fs:GetStringWidth())
	local x = fs._point[4]
	if fs._justify == "RIGHT" then
		x = x + fs._w - tw
	elseif fs._justify == "CENTER" then
		x = x + (fs._w - tw) / 2
	end
	return x, x + tw
end
-- Item row m: icon, name and count, then the one amount, its value per
-- hour, at the right edge, on one line in order with
-- gaps, inside the row, none cut. Returns nil or what failed.
local function rowFit(m)
	local y = m.name._point[5]
	if m._h ~= 16 or m.name._point[4] ~= 18 or m.icon._w ~= 14 then
		return "not a one-line row with an icon and a name"
	end
	if not m.count:GetText():find("^x %d") or m.count:IsTruncated() or m.count._point[4] ~= 18 + m.name._w + 4 then
		return "count not after the name: " .. tostring(m.count:GetText())
	end
	local x = m.count._point[4] + m.count._w + 4
	local fs = m.amount
	local a, b = textSpan(fs)
	if fs:IsTruncated() or fs._point[5] ~= y or fs._w <= 0 or fs._point[4] < x or a < x then
		return "amount cut, off the line or overlapping: " .. plain(fs:GetText())
	end
	if b > m._w or fs._point[4] + fs._w ~= m._w then
		return "amount not at the row's right edge"
	end
	local t = plain(fs:GetText())
	if fs._font ~= "GameFontHighlightSmall" or rawget(fs, "_rgb") or not (t == "?" or t:find("/h%*?$") or not t:find("%w")) then
		return "not one bright per-hour amount: " .. t
	end
	for _, k in ipairs({ "each", "ea", "sep", "total", "source" }) do
		if rawget(m, k) ~= nil then
			return "retired " .. k .. " widget"
		end
	end
end
-- Whether an item row's amount is one of value v's per-hour list forms (the
-- exact amount or a shortened one), marked when partial.
local function isRate(text, v, partial)
	local mark = partial and ns.Money.Colorize("*", "risk") or ""
	for _, t in ipairs(ns.Panel.Art.moneyTexts(v)) do
		if text == t .. "/h" .. mark then
			return true
		end
	end
	return false
end
-- A hover's text, color codes removed.
local function rowsText(rows)
	local out = {}
	for i, r in ipairs(rows) do
		out[i] = plain(type(r) == "table" and table.concat(r, "\t") or r)
	end
	return table.concat(out, "\n")
end
-- The state Mini's status icon shows: the one part group shown.
local function miniStatus()
	local found
	for name, parts in pairs(P.status.parts) do
		local on = true
		for _, t in ipairs(parts) do
			on = on and t:IsShown()
		end
		if on then
			check(found == nil, "one status shape at a time")
			found = name
		end
	end
	return found
end
-- Header, left to right: drag region with the state, then -, +, gear and X.
local function headerChecks(label)
	local W = P._w
	local function left(b)
		return W + b._point[4] - b._w
	end
	local handleRight = W + P.handle._point[4]
	local first = P.collapse:IsShown() and P.collapse or P.expand
	check(handleRight <= left(first), label .. "drag region clear of the header buttons")
	if P.collapse:IsShown() then
		check(left(P.collapse) + P.collapse._w <= left(P.expand), label .. "- left of +")
	end
	check(left(P.expand) + P.expand._w <= left(P.settings) and left(P.settings) + P.settings._w <= left(P.close), label .. "+, gear and X in order")
	check(P.state._point[4] + P.state._w <= handleRight, label .. "state text within the drag region")
	check(P.status:IsShown() and P.status._point[4] + P.status._w <= P.state._point[4], label .. "status icon left of the elapsed time")
	local text = P.state:GetText()
	P.state:SetText(ns.Duration(123 * 3600 + 45 * 60 + 12))
	check(not P.state:IsTruncated(), label .. "long recording time fits the header")
	P.state:SetText(text)
end
-- Mini -> + Normal -> + Report -> - Normal -> - Mini, and the Mini body: one
-- visible view each step, no chat, the run and both saved anchors unchanged.
local function ladder(label)
	slash("")
	local cur = M.Current()
	local state, events, active, nhist = cur and cur.state, cur and #cur.events, cur and cur.active, #M.History()
	local panelPoint, reportPoint = ns.Copy(LazyPharmDB.ui.panel.point), ns.Copy(LazyPharmDB.ui.point)
	local printed0 = #printed
	Panel.SetMode("mini")
	check(visibleView() == "mini" and P._w == 232 and P._h == 100 and not P.collapse:IsShown() and P.expand.tip[1] == "Expand to Normal", label .. "Mini: + only")
	P.expand._scripts.OnClick(P.expand)
	check(visibleView() == "standard" and P._w == 300 and P._h == 202 and P.collapse:IsShown() and P.collapse.tip[1] == "Collapse to Mini"
		and P.expand.tip[1] == "Expand to Report", label .. "Mini + -> Normal")
	UI.ViewHistory(1)
	UI.ShowSessions(true)
	P.expand._scripts.OnClick(P.expand)
	check(visibleView() == "report" and UI.viewIndex == nil and not UI.sessions and Panel.Mode() == "standard", label .. "Normal + -> Report of the current run")
	check(hintText(LazyPharmFrame.collapse) == "Collapse to Normal" and hintText(LazyPharmFrame.settings) == "Settings", label .. "report header hovers")
	LazyPharmFrame.collapse._scripts.OnClick(LazyPharmFrame.collapse)
	check(visibleView() == "standard" and LazyPharmDB.ui.panel.shown, label .. "Report - -> Normal")
	P.collapse._scripts.OnClick(P.collapse)
	check(visibleView() == "mini", label .. "Normal - -> Mini")
	P.mini.body._scripts.OnClick(P.mini.body)
	check(visibleView() == "standard", label .. "Mini body -> Normal")
	check(#printed == printed0, label .. "view changes print nothing")
	check(M.Current() == cur and #M.History() == nhist and (not cur or (cur.state == state and #cur.events == events and cur.active == active)),
		label .. "navigation leaves the run alone")
	local pp, rp = LazyPharmDB.ui.panel.point, LazyPharmDB.ui.point
	check((pp == nil) == (panelPoint == nil) and (not pp or pp[3] == panelPoint[3]) and (rp == nil) == (reportPoint == nil) and (not rp or rp[3] == reportPoint[3]),
		label .. "navigation keeps both saved positions")
end
check(P and not P:IsShown() and LazyPharmDB.ui.panel.shown == false, "session panel hidden before first /lph")
slash("")
check(P:IsShown() and not LazyPharmFrame:IsShown(), "/lph opens the small panel, not the report")
check(M.Current() == nil and P.state:GetText() == "" and miniStatus() == "idle" and P.status:IsShown() and plain(P.hero.value:GetText()) == "No session"
	and P.hero.sub:GetText() == "", "Normal idle: hollow status icon, no start instruction")
check(not P.hero.rateLabel:IsShown() and rawget(P.hero, "tip") == nil and not P.hero.value:GetText():find("/h", 1, true) and not P.items[1]:IsShown(),
	"no invented earnings or items without a run")
check(LazyPharmDB.settings.disenchant == nil and rawget(P, "disenchant") == nil and _G.LazyPharmPanelDisenchant == nil, "no Disenchant checkbox or setting")
check(P.start:IsEnabled() and not P.stop:IsEnabled(), "Start available, Stop unavailable without a run")
slash("show")
slash("")
check(P:IsShown() and M.Current() == nil and LazyPharmDB.ui.panel.shown == true, "repeated /lph is safe and records nothing")
slash("config")
check(LazyPharmConfig:IsShown() and M.Current() == nil and LazyPharmConfig.age:GetText() == "3", "settings open without a session")
LazyPharmConfig:Hide()
check(M.Current() == nil and P:IsShown(), "closing settings records nothing")
UI.Show()
check(plain(LazyPharmFrame.metaText:GetText()) == "No session" and plain(LazyPharmFrame.figures.rate:GetText()) == "No session"
	and not LazyPharmFrame.figures.rateLabel:IsShown() and reportStatus() == "idle", "recording starts off: idle header, no start instruction")
check(LazyPharmFrame.start:IsEnabled() and not LazyPharmFrame.stop:IsEnabled() and not LazyPharmFrame.clear:IsEnabled(), "report: Start only without a run")
check(visibleView() == "report" and LazyPharmDB.ui.panel.shown == false, "the report replaces the panel")
LazyPharmFrame:Hide()
check(visibleView() == nil, "report X hides it without opening another view")
slash("")
check(visibleView() == "standard", "/lph recovers the panel after the report closes")
ladder("no run: ")
slash("start Ogre Camp")
local s = M.Current()
check(s and s.state == "recording" and s:Label() == "Ogre Camp", "start with farm spot")
slash("start")
check(M.Current() == s, "repeated start cannot reset")
Panel.Refresh()
check(P.start.tip[1] == "Pause" and P.start:IsEnabled() and P.stop:IsEnabled(), "primary button offers Pause while recording")
P.start._scripts.OnClick(P.start)
check(M.Current() == s and s.state == "paused" and #M.History() == 0 and P.start.tip[1] == "Resume", "panel Pause pauses the same run")
check(printed[#printed]:find("^|cff66cc66LazyPharm|r: Paused"), "pause confirmation")
P.start._scripts.OnClick(P.start)
check(M.Current() == s and s.state == "recording" and #M.History() == 0 and P.start.tip[1] == "Pause", "panel Resume continues the same run")
check(miniStatus() == "recording" and plain(P.hero.value:GetText()) == "..." and noWarming(P.hero.value:GetText()) and noWarming(P.hero.sub:GetText()),
	"zero active time shows pending dots, not a rate or warming text")
-- No active time yet: the report shows the same pending dots, never warming text.
do
	local F, Mo = UI.Format, ns.Money
	local R0 = M.Build(s)
	check(R0.active == 0 and R0.netPerHour == nil and R0.state == "recording", "pending: a recording run without active time")
	local texts = {}
	for _, sec in ipairs(ns.Report.SECTIONS) do
		for _, l in ipairs(UI.Sections[sec.key](R0).lines) do
			texts[#texts + 1] = entryText(l)
		end
	end
	UI.OpenReport()
	texts[#texts + 1] = LazyPharmFrame.metaText:GetText()
	texts[#texts + 1] = LazyPharmFrame.figures.rate:GetText()
	local all = table.concat(texts, "\n")
	check(noWarming(all) and plain(LazyPharmFrame.figures.rate:GetText()) == "...", "report: pending net/h dots, no warming wording in any section")
	local trendRow
	for _, l in ipairs(UI.Sections.overview(R0).lines) do
		if l.text == "Pace trend (5m)" then
			trendRow = l.value[1]
		end
	end
	check(trendRow and plain(trendRow) == "...", "report: pending pace trend shows the dots alone")
	LazyPharmFrame:Hide()
	slash("")
	-- Pending formatting by run state: animated while recording, still while
	-- paused, unavailable for a stopped run or no run.
	local rec, paused, stopped = { state = "recording" }, { state = "paused" }, { state = "stopped" }
	local r1, p1 = F.pending(rec), F.pending(paused)
	tick(1)
	check(plain(r1) == "..." and plain(F.pending(rec)) == "..." and F.pending(rec) ~= r1, "pending: recording dots advance with the tick")
	check(F.pending(paused) == p1 and p1 == Mo.Colorize("...", "unknown"), "pending: paused dots are still")
	check(plain(F.pending(stopped)) == "n/a" and plain(F.pending(nil)) == "n/a" and plain(F.goldRate(nil)) == "n/a" and plain(F.rate(nil)) == "n/a",
		"pending: a stopped run or none is unavailable, not spinning")
	check(F.goldRate(0, rec) == Mo.Format(0, { sign = true }) .. "/h" and F.rate(0, nil, rec) == "0", "pending: a measured zero stays zero")
	-- The pace hover for each trend state, from a given Report.Trend result:
	-- a few aligned rows, labelled with the selected window.
	local function trendTip(state, tr, W)
		local R = { state = state, trends = { [W] = tr } }
		return F.trend(R, W).tip
	end
	local function win(perHour, unpriced)
		return { perHour = perHour, net = perHour, unpriced = unpriced or {}, complete = not unpriced }
	end
	local flat = trendTip("recording", { state = "flat", prev = win(5000), cur = win(5050), delta = 50 }, 600)
	check(#flat == 3 and flat[1][1] == "Previous 10m" and flat[1][2] == F.goldRate(5000) and flat[2][1] == "Current 10m" and flat[2][2] == F.goldRate(5050)
		and flat[3][2] == Mo.Colorize(F.goldRate(50), "unknown"), "pace hover: flat keeps its actual figures, quiet change")
	local part = trendTip("recording", { state = "partial", prev = win(-2000, { 7, 9 }), cur = win(3000, { 9, 11 }), delta = 5000 }, 60)
	local star = Mo.Colorize("*", "risk")
	check(#part == 4 and part[1][2] == F.goldRate(-2000) .. star and part[2][2] == F.goldRate(3000) .. star and part[3][1] == "Change"
		and part[3][2] == Mo.Colorize("Partial", "risk") and part[4][2] == Mo.Colorize("3 unpriced", "risk"), "pace hover: partial, deduplicated unpriced count")
	for _, st in ipairs({ "recording", "paused" }) do
		local w = trendTip(st, { state = "warming", need = 120, have = 30 }, 60)
		check(#w == 2 and w[1][1] == "Pace (1m)" and w[1][2] == F.pending({ state = st }) and w[2] == Mo.Colorize("Needs two 1m windows", "unknown"),
			"pace hover: " .. st .. " pending, two lines")
	end
	local na = trendTip("stopped", { state = "unavailable", reason = "the run was shorter than two windows" }, 300)
	check(#na == 2 and na[1][1] == "Pace (5m)" and plain(na[1][2]) == "n/a" and plain(na[2]) == "History unavailable", "pace hover: unavailable, brief")
end
do
	local m = P.items[1]
	check(m:IsShown() and m.name:GetText():find("No items yet") and m.count:GetText() == "" and m.amount:GetText() == ""
		and rawget(m, "source") == nil and not m.share:IsShown() and rawget(m, "tip") == nil, "no items yet, with no amount or fill")
end

-- Skinning: cast, loot window from a creature, receipt line.
fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-1", 8613)
lootSlots = { { id = 4304, qty = 5, guid = "Creature-0-1-2-3-100-1" } }
fire("LOOT_READY")
fire("LOOT_OPENED")
local id1 = chatLoot("You receive loot: " .. link(4304) .. "x5.")
fire("CHAT_MSG_LOOT", "You receive loot: " .. link(4304) .. "x5.", "", "", "", "", "", 0, 0, "", 0, id1) -- duplicate delivery
fire("LOOT_CLOSED")
setBag(4304, 5, 1, 1)
fire("BAG_UPDATE_DELAYED")
chatLoot("Bob receives loot: " .. link(4304) .. ".")
check(s.items[4304].inBy.skinning == 5, "skinning receipt booked once")

-- Coins.
lootSlots = {}
fire("LOOT_OPENED")
money = money + 250
fire("PLAYER_MONEY")
fire("CHAT_MSG_MONEY", "You loot 2 Silver, 50 Copper")
fire("LOOT_CLOSED")
check(s.money.inBy.loot == 250, "coins looted")

-- Potion use from bags.
C_Container.UseContainerItem(0, 1)
setBag(3385, 9, 0, 1)
fire("BAG_UPDATE_DELAYED")
check(s.items[3385].outBy.consumed == 1, "consumable use booked from use + decrease")

-- Loot a sword, then disenchant it.
lootSlots = { { id = 15000, qty = 1, guid = "Creature-0-1-2-3-100-2" } }
fire("LOOT_OPENED")
chatLoot("You receive loot: " .. link(15000) .. ".")
fire("LOOT_CLOSED")
setBag(15000, 1, 1, 2)
fire("BAG_UPDATE_DELAYED")
targeting = true
C_Container.UseContainerItem(1, 2)
targeting = false
fire("UNIT_SPELLCAST_SENT", "player", "", "cast-de", 13262)
fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-de", 13262)
lootSlots = { { id = 14344, qty = 1, guid = "Item-0-1-2-3" } }
fire("LOOT_READY")
chatLoot("You receive loot: " .. link(14344) .. ".")
fire("LOOT_CLOSED")
setBag(15000, 0, 1, 2)
setBag(14344, 1, 1, 3)
fire("BAG_UPDATE_DELAYED")
local tr = s.transforms[1]
check(tr and tr.input and tr.input.itemID == 15000 and tr.input.found, "DE input linked and found")
check(tr and tr.outputs[14344] == 1, "DE output linked")
check(s.items[14344].inBy.disenchant == 1, "shard from disenchanting")
check(M.CanDisenchant() == false, "no spell-known API: Disenchant not assumed known")
do
	local lootedSword
	for _, e in ipairs(s.events) do
		if e.k == "in" and e.id == 15000 then
			lootedSword = e
		end
	end
	check(lootedSword and lootedSword.deOn == false, "sword looted without capability detection is valued intact")
end

-- Death by a player, ghost release, resurrection.
combat = { 0, "SWING_DAMAGE", false, "Player-2-0002", "Rogue", 0x548, 0, "Player-1-0001" }
fire("COMBAT_LOG_EVENT_UNFILTERED")
dead = true
fire("PLAYER_DEAD")
fire("PLAYER_DEAD")
tick(30)
fire("PLAYER_ALIVE") -- ghost: still dead
tick(30)
dead = false
fire("PLAYER_UNGHOST")
check(s.deaths.count == 1, "one death regardless of combat-log access")
check(combatAvailable and s.deaths.pvp == 1 or not combatAvailable and s.deaths.unknown == 1,
	"killer attribution is unknown without permitted combat-log access")
check(s.dead >= 59 and s.dead <= 61, "dead time through the corpse run")

-- Crossing subzones and zones keeps one session and one time denominator.
local id0, active0 = s.id, s:ActiveSeconds(clock)
subzone = "Lower Wilds"
fire("ZONE_CHANGED")
zoneName, subzone = "Thousand Needles", "Freewind Post"
fire("ZONE_CHANGED_NEW_AREA")
tick(2)
check(M.Current() == s and s.id == id0 and s:Label() == "Ogre Camp" and #s.locations == 3, "location annotated, same session")
check(s:ActiveSeconds(clock) == active0 + 2 and s.state == "recording", "travel neither resets nor splits time")
zoneName, subzone = "Feralas", "Camp Mojache"
fire("ZONE_CHANGED_NEW_AREA")

-- Vendor trash and repair.
fire("MERCHANT_SHOW")
setBag(5000, 0, 0, 2)
money = money + 1200
fire("PLAYER_MONEY")
RepairAllItems = RepairAllItems or nil
fire("BAG_UPDATE_DELAYED")
tick(4)
fire("MERCHANT_CLOSED")
check(s.items[5000].outBy["vendor-sale"] == 4, "trash sale classified")
check(s.money.inBy["vendor-sale"] == 1200, "vendor cash")

-- Session panel: the report's figures, gross acquired-item rates.
tick(1)
Panel.Refresh()
do
	local F = UI.Format
	local R = M.Build(s)
	local H = P.hero
	check(H.rateLabel:GetText() == "Per hour" and H.totalLabel:GetText() == "Net total" and H.rateLabel:IsShown() and H.totalLabel._point[4] > H.value._point[4] + H.value._w
		and H.value._font == "GameFontHighlightLarge" and H.sub._font == "GameFontHighlightLarge", "Normal hero: Per hour and Net total side by side")
	check(H.tip[1][1] == "Session average" and H.tip[1][2]:find(F.goldRate(R.netPerHour), 1, true) == 1, "panel net/h is the report's net/h")
	check(H.tip[2][1] == "Net total" and H.tip[2][2]:find(F.gold(R.net, true), 1, true) == 1, "panel net total is the report's")
	check(H.value:GetText():find("Interface\\MoneyFrame", 1, true) and not plain(H.value:GetText()):find("^[+~]") and H.sub:GetText():find("Interface\\MoneyFrame", 1, true),
		"hero amounts in native coins, no plus on the rate")
	local herotip = rowsText(H.tip)
	check(#H.tip <= 4 and not herotip:find("Click", 1, true) and not herotip:find("Estimated", 1, true), "Normal hero hover: exact figures only, no prose or click hint: " .. herotip)
	-- One 190g shard and one 66g sword outrank five 9g leathers. The minimum
	-- Normal shows all three on one unlabelled line each.
	check(P.items[1].name:GetText() == "Large Brilliant Shard" and P.items[2].name:GetText() == "Green Sword" and P.items[3].name:GetText() == "Thick Leather"
		and not P.more:IsShown() and shownItems() == 3, "looted gear and DE material ranked by value acquired; opening potions and sold trash are not gains")
	check(rawget(P, "cols") == nil and rawget(P, "listLabel") == nil and not P.items[1].amount:GetText():find("Each", 1, true)
		and not P.items[1].amount:GetText():find("Total", 1, true) and not plain(P.items[1].amount:GetText()):find("ea", 1, true),
		"no list title or column headings; rows unlabelled, no ea")
	for i = 1, 3 do
		local bad = rowFit(P.items[i])
		check(not bad, "Normal row " .. i .. ": " .. tostring(bad))
	end
	local leather = ns.Report.Acquired(R)[3]
	check(P.items[3].count:GetText() == "x 5" and leather.qty == 5 and P.items[3].count._point[4] == 18 + P.items[3].name._w + 4
		and rawget(P.items[3], "rate") == nil, "panel leather: acquired count after its name, no rate")
	check(leather.value == leather.unit * 5 and leather.valuePerHour and isRate(P.items[3].amount:GetText(), leather.valuePerHour),
		"leather shows its captured acquired value per hour: " .. plain(P.items[3].amount:GetText()))
	local tip = P.items[3].tip
	check(tip and #tip == 8 and tip[1] == "Thick Leather" and tip[2][1] == "Acquired" and tip[2][2] == "5" and tip[3][1] == "Items/h"
		and tip[3][2] == F.rate(R.byID[4304].gainedPerHour) .. "/h" and tip[4][1] == "Each" and tip[4][2] == ns.Money.Format(leather.unit)
		and tip[5][1] == "Total" and tip[5][2] == ns.Money.Format(leather.value) and tip[6][1] == "Value/h" and tip[6][2] == F.goldRate(leather.valuePerHour, R)
		and tip[7][1] == "Loot value share" and tip[7][2]:find("^%d+%.?%d?%%$") and tip[8][1] == "Source" and tip[8][2] == "AH",
		"item hover: aligned facts with exact Each, Total, Value/h and source: " .. rowsText(tip))
	check(rawget(P.items[3], "source") == nil and rowsText(P.items[3].tip):find("Source\tAH", 1, true),
		"leather row: no source icon; AH stays on hover")
	check(not P.items[1].name:IsTruncated() and P.items[1].tip[1] == "Large Brilliant Shard", "the name has the room the unit amount left; whole on hover")
	check(rawget(P, "recent") == nil and rawget(P, "head") == nil and rawget(P, "headValue") == nil, "no standalone Last 10m row or old headline")
	check(H.tip[3][1] == "Last 10m" and H.tip[3][2] == F.goldRate(R.recent.perHour) and R.recent.warming, "partial-span recent pace in the hero hover at once")
	check(R.recent.span == R.active and R.recent.from == 0, "short window covers the tracked time so far")
	check(noWarming(H.sub:GetText()) and noWarming(herotip), "Normal: no warming wording")
	check(rawget(P, "badge") == nil and #H.tip == 3, "no price badge; the hero hover has its three figures only")
	for _, fs in ipairs({ P.state, H.rateLabel, H.totalLabel, H.value, H.sub, P.items[1].count, P.items[1].amount, P.items[2].name,
		P.items[2].count, P.items[2].amount }) do
		check(not fs:IsTruncated(), "panel text fits: " .. tostring(fs:GetText()))
	end
	check(rawget(P, "popout") == nil and rawget(P, "title") == nil, "no Full report button")
	-- Shares come from pickup values: a later quote leaves them as they were.
	do
		local function shares()
			local out = {}
			for i = 1, 3 do
				local m = P.items[i]
				local pct
				for _, l in ipairs(m.tip) do
					pct = type(l) == "table" and l[1]:lower():find("share", 1, true) and l[2] or pct
				end
				out[i] = m.name:GetText() .. "=" .. tostring(m.share:IsShown() and m.share._w) .. "/" .. tostring(pct)
			end
			return table.concat(out, ",")
		end
		local before = shares()
		local quote = Auctionator.API.v1.GetAuctionPriceByItemID
		Auctionator.API.v1.GetAuctionPriceByItemID = function()
			return 99999999
		end
		Panel.Refresh()
		local after = shares()
		Auctionator.API.v1.GetAuctionPriceByItemID = quote
		Panel.Refresh()
		check(before == after and not before:find("nil", 1, true) and P.items[1].share:IsShown() and P.items[3].share:IsShown(), "share: a later quote keeps captured shares: " .. before .. " | " .. after)
	end
	-- Normal's session icons: Mini's set, larger, untemplated, no text, in a row.
	local nb = { P.start, P.stop, P.clear }
	for i, btn in ipairs(nb) do
		check(btn._parent == P.std and rawget(btn, "_template") == nil and btn._text == "" and btn._w == 24 and btn._h == 24
			and btn._w > P.mini.start._w and btn._point[1] == "BOTTOMLEFT" and btn._point[5] == 8, "Normal session icon, larger than Mini's: " .. i)
		check(i == 1 or nb[i - 1]._point[4] + nb[i - 1]._w < btn._point[4], "Normal icons do not overlap: " .. i)
		check(btn._scripts.OnClick == P.mini[({ "start", "stop", "clear" })[i]]._scripts.OnClick, "Normal and Mini share the handler: " .. i)
	end
	check(P._w == 300 and P._h <= 210, "panel stays small")
	headerChecks("Normal: ")
	-- The list ends above the buttons and starts just below the hero.
	local buttonTop = -(P._h - P.start._point[5] - P.start._h)
	check(P.clear._point[4] + P.clear._w <= 300 - 8, "Normal icons inside the frame")
	check(listBottom() > buttonTop and P.list._clips and P.list._wheel, "item list clipped, scrollable and clear of the buttons")
	local heroBottom = H._point[5] - H._h
	check(H._point[5] <= -24 and heroBottom - 4 >= P.list._point[5] and heroBottom - 8 <= P.list._point[5],
		"header, hero and item rows do not overlap; no header strip between hero and rows")
end

-- Item ranking over a synthetic report: gross value acquired, one entry per
-- item, deterministic ties, unknown values after known ones.
do
	local ACQ = ns.Report.ACQUIRED
	local function row(id, name, inBy, classID, outBy, value, unknown)
		local qty = 0
		for src, q in pairs(inBy) do
			qty = qty + (ACQ[src] and q or 0)
		end
		return { itemID = id, name = name, inBy = inBy, outBy = outBy or {}, info = classID and { name = name, classID = classID } or nil,
			acquiredQty = qty, acquiredValue = value or 0, acquiredUnknown = unknown or (value and 0 or qty) }
	end
	local R = M.Build(s)
	R.active = 3600
	R.rows = {
		row(1, "Alpha", { skinning = 3, loot = 2 }, 7, { consumed = 5 }, 500),
		row(2, "Bravo", { purchase = 10 }, 7, nil, 9999),
		row(3, "Charlie", { mail = 4, trade = 1 }, 7, nil, 9999),
		row(4, "Delta", { loot = 5 }, 7, nil, 500),
		row(5, "item:5", { mining = 2 }, nil),
		row(6, "Fang", { loot = 9 }, 15, { ["vendor-sale"] = 9 }, 2700),
		row(7, "Golf", { herbalism = 1 }, 0, nil, 40000),
		row(8, "Hotel", { crafting = 3 }, 2, nil, 600, 2),
		row(9, "India", { unknown = 4 }, 4),
		row(10, "Juliet", { fishing = 2, disenchant = 1 }, 7, nil, 0),
	}
	R.byID = {}
	for _, r in ipairs(R.rows) do
		R.byID[r.itemID] = r
	end
	local list = ns.Report.Acquired(R)
	local names = {}
	for i, e in ipairs(list) do
		names[i] = e.name .. "=" .. e.qty
	end
	check(table.concat(names, ",") == "Golf=1,Fang=9,Hotel=3,Alpha=5,Delta=5,Juliet=3,India=4,item:5=2", "value ranking: " .. table.concat(names, ","))
	check(list[2].perHour == 9 and list[2].value == 2700, "sold items keep their gross rate and acquired value")
	check(list[3].value == 600 and list[3].unknown == 2, "partly priced: known subtotal, unpriced units kept")
	check(list[7].value == nil and list[8].stacksPerHour == nil and list[8].name == "item:5", "unknown values rank after known ones, never as zero")
	R.active = 0
	check(ns.Report.Acquired(R)[1].perHour == nil, "no rate without active time")
	R.active = 3600
	local realBuild = M.Build
	M.Build = function()
		return R
	end
	Panel.Refresh()
	local Mo = ns.Money
	local function cells(i)
		local m = P.items[i]
		return m.name:GetText(), m.amount:GetText(), m.count:GetText()
	end
	local star = Mo.Colorize("*", "risk")
	-- Minimum Normal: five one-line rows above the range line. Golf 1 x 4g, Fang 9 copies 2700c, over one active hour.
	local n1, a1, r1 = cells(1)
	check(n1 == "Golf" and r1 == "x 1" and a1 == Mo.Format(40000) .. "/h", "valuable herb outranks plentiful loot")
	local _, a2 = cells(2)
	check(a2 == Mo.Format(2700) .. "/h" and list[2].value == 2700 and list[2].unit == 300, "the row shows total value per hour, not Each")
	-- Over two active hours the row halves: the captured total over active
	-- time, not the unit or the total; the hover keeps all three exactly.
	R.active = 7200
	Panel.Refresh()
	local gtip = rowsText(P.items[1].tip)
	check(select(2, cells(1)) == Mo.Format(20000) .. "/h" and isRate(select(2, cells(2)), 1350) and select(3, cells(2)) == "x 9"
		and gtip:find("Each\t" .. plain(Mo.Format(40000)) .. "\nTotal\t" .. plain(Mo.Format(40000)) .. "\nValue/h\t" .. plain(ns.UI.Format.goldRate(20000, R)), 1, true),
		"two hours: 4g acquired shows 2g/h; Each, Total and Value/h exact on hover: " .. gtip)
	R.active = 3600
	Panel.Refresh()
	check(P._w == 300 and P._h == 202 and P.more:IsShown() and P.more.text:GetText() == "1-5 of 8" and P.itemBar:IsShown() and shownItems() == 5,
		"minimum Normal: five rows and the range line, with the bar")
	local moreBottom = P.more._point[5] - P.more._h
	check(moreBottom >= -(P._h - P.start._point[5] - P.start._h) and P.items[5]._h == 16 and P.more._point[5] <= P.list._point[5] - 5 * 17,
		"five rows and the range line clear of the buttons, rows not squeezed")
	for i = 1, 5 do
		local bad = rowFit(P.items[i])
		check(not bad, "minimum Normal row " .. i .. " beside the bar: " .. tostring(bad))
	end
	check(P.itemBar._orientation == "VERTICAL" and P.itemBar._min == 0 and P.itemBar._max == 3 and P.itemBar._value == 0 and P.itemBar._step == 1,
		"bar spans every item, one row per step")
	-- The wheel and the bar reach every item; the open hover follows its row.
	P.items[1]._scripts.OnEnter(P.items[1])
	check(GameTooltip:IsOwned(P.items[1]) and GameTooltip._tipLines[1][1] == "Golf", "row hover")
	P.list._scripts.OnMouseWheel(P.list, -1)
	check(P.items[1].name:GetText() == "Fang" and P.more.text:GetText() == "2-6 of 8" and P.itemBar._value == 1, "wheel scrolls one row")
	check(GameTooltip:IsOwned(P.items[1]) and GameTooltip._tipLines[1][1] == "Fang", "hover rebound to the scrolled row's item")
	-- Hotel: 3 crafted, 1 priced at 600c. Each over the priced copy, the known subtotal, both marked.
	local n3, a3, r3 = cells(2)
	check(n3 == "Hotel" and a3 == Mo.Format(600) .. "/h" .. star and r3 == "x 3", "partly priced item marked on its rate, not its acquired count")
	local htip = rowsText(P.items[2].tip)
	check(htip:find("Each\t" .. plain(Mo.Format(600)) .. "\n", 1, true) and htip:find("Total\t" .. plain(Mo.Format(600)) .. "*", 1, true)
		and htip:find("\n1 of 3 priced$") and #P.items[2].tip <= 8, "partial hover: exact known values marked, a known-copy count: " .. htip)
	P.itemBar:SetValue(3)
	local n6, a6 = cells(3)
	check(n6 == "Juliet" and a6 == Mo.Format(0) .. "/h" and not P.items[3].share:IsShown(), "a known zero shows zero, no fill")
	check(rowsText(P.items[3].tip):find("Total\t" .. plain(Mo.Format(0)), 1, true), "a known zero is zero on hover")
	local n7, a7 = cells(4)
	check(n7 == "India" and a7 == Mo.Colorize("?", "unknown") and not P.items[4].share:IsShown(), "unpriced is ?, not zero, no fill")
	local utip = rowsText(P.items[4].tip)
	check(utip:find("Each\tUnpriced", 1, true) and utip:find("Total\tUnpriced", 1, true), "unpriced, not zero, on hover: " .. utip)
	for i = 1, 5 do
		local bad = rowFit(P.items[i])
		check(not bad, "scrolled minimum Normal row " .. i .. ": " .. tostring(bad))
	end
	check(P.items[5].name:GetText() == "item:5" and P.items[3].name:GetText() == "Juliet" and P.more.text:GetText() == "4-8 of 8", "bar reaches the last item")
	P.items[5]._scripts.OnMouseWheel(P.items[5], -1)
	P.more._scripts.OnMouseWheel(P.more, -3)
	check(P.items[5].name:GetText() == "item:5" and P.itemBar._value == 3, "wheel stops at the last item")
	P.itemBar._scripts.OnMouseWheel(P.itemBar, 10)
	check(P.items[1].name:GetText() == "Golf" and P.more.text:GetText() == "1-5 of 8", "wheel stops at the first item")
	GameTooltip:Hide()
	for _, m in ipairs(P.items) do
		check(not m.name:GetText():find("|T", 1, true) and m._scripts.OnClick == nil and rawget(m, "itemID") == nil, "panel items carry no pin state or click")
	end
	Panel.SetMode("mini")
	do
		local realAcquired, n = ns.Report.Acquired, 0
		ns.Report.Acquired = function(...)
			n = n + 1
			return realAcquired(...)
		end
		Panel.Refresh()
		local rows = miniTip()
		ns.Report.Acquired = realAcquired
		local tip = rowsText(rows)
		check(n == 0 and #rows == 4 and not tip:find("Golf", 1, true) and not tip:find("more", 1, true)
			and not tip:find("RaidTargeting", 1, true), "Mini hover: no item list, no item ranking work")
	end
	Panel.SetMode("standard")
	M.Build = realBuild
	P.items[1].tip = nil
	Panel.Refresh()
end

-- Settings window: one window from every entry point; opening, closing and its
-- actions never touch the run, its time or the report selection.
do
	local C = LazyPharmConfig
	local S = LazyPharmDB.settings
	local function unchanged(events0, active0, label)
		check(M.Current() == s and s.state == "recording" and #s.events == events0 and s.active == active0
			and UI.viewIndex == nil and not UI.sessions, label .. " leaves the run and report selection alone")
	end
	local events0, active0 = #s.events, s.active
	check(C and not C:IsShown(), "settings window created hidden")
	slash("config")
	check(C:IsShown(), "/lph config opens settings")
	C:Hide()
	slash("settings")
	check(C:IsShown() and P:IsShown(), "/lph settings opens settings; the panel stays")
	P.settings._scripts.OnClick(P.settings)
	UI.Show()
	LazyPharmFrame.settings._scripts.OnClick(LazyPharmFrame.settings)
	local n = 0
	for _, w in ipairs(frames) do
		n = n + (w._name == "LazyPharmConfig" and 1 or 0)
	end
	check(n == 1 and C:IsShown() and LazyPharmFrame:IsShown() and not P:IsShown(), "panel gear and report gear raise the same window")
	check(P.settings.tip[1] == "Settings" and C.title:GetText() == "LazyPharm Settings", "gear hover label and window title")
	C:Hide() -- Escape
	unchanged(events0, active0, "opening and Escape")
	check(visibleView() == "report", "closing Settings returns to the open view")
	slash("")
	check(visibleView() == "standard", "/lph closes the report and shows the panel")

	-- Pricing draft: the age limit, applied only by Apply prices. The AH cut is
	-- retired: no field, no status, no saved value.
	slash("config")
	check(rawget(C, "fee") == nil and rawget(C, "feeLabel") == nil and rawget(C, "feeStatus") == nil and _G.LazyPharmConfigFee == nil,
		"no AH cut field or source")
	check(C.age:GetText() == "3" and S.feeBps == nil and S.feeSource == nil, "form shows the saved age; no cut saved")
	check(C.priceHelp:GetText():find("full quote") and C.priceHelp:GetText():find("no sale cut"), "help states the full-quote policy")
	C.apply._scripts.OnClick(C.apply)
	check(S.maxAgeDays == 3 and S.feeBps == nil, "applying an unchanged form keeps the age")
	local function try(age)
		C.age:SetText(age)
		C.apply._scripts.OnClick(C.apply)
	end
	for _, bad in ipairs({ "", "x", "-0.5", "nan", "-inf" }) do
		try(bad)
		check(S.maxAgeDays == 3 and C.age.error:GetText() ~= "", "invalid age: nothing applied: " .. bad)
	end
	check(C.age:GetText() == "-inf" and C.priceStatus:GetText():find("Not applied"), "invalid draft kept for correction")
	try("2.5")
	check(S.maxAgeDays == 2.5 and C.age.error:GetText() == "" and C.priceStatus:GetText():find("applied"), "valid edit applied, error cleared")
	try("0")
	check(S.maxAgeDays == 0, "zero boundary")

	-- Untouched fields follow /lph; a focused box is not replaced.
	slash("age 4")
	tick(2)
	check(C.age:GetText() == "4", "untouched age follows /lph age")
	C.age.HasFocus = function()
		return true
	end
	slash("age 6")
	check(C.age:GetText() == "4", "a focused box is not replaced")
	C.age.HasFocus = nil
	C.age:SetText("5")
	slash("age 6")
	tick(2)
	check(C.age:GetText() == "5", "a typed age survives background updates")
	C.age:SetText("6")
	C.apply._scripts.OnClick(C.apply)
	check(S.maxAgeDays == 6 and C.age:GetText() == "6", "applied form shows saved values")

	-- Close discards; defaults are a draft until applied.
	C.age:SetText("12")
	C.defaults._scripts.OnClick(C.defaults)
	check(C.age:GetText() == "3" and S.maxAgeDays == 6, "defaults fill the draft only")
	C.closeButton._scripts.OnClick(C.closeButton)
	check(not C:IsShown() and S.maxAgeDays == 6, "Close discards un-applied edits")
	slash("config")
	C.age:SetText("42")
	C.age._scripts.OnEscapePressed(C.age)
	check(not C:IsShown() and S.maxAgeDays == 6, "Escape in the price field closes and discards")
	slash("config")
	check(C.age:GetText() == "6" and C.priceStatus:GetText() == "", "reopening reads saved settings")
	C.defaults._scripts.OnClick(C.defaults)
	C.apply._scripts.OnClick(C.apply)
	check(S.maxAgeDays == 3 and S.feeBps == nil and S.feeSource == nil, "defaults applied: 3 days, no cut")
	for _, cmd in ipairs({ "age -1", "age inf" }) do
		slash(cmd)
		check(S.maxAgeDays == 3 and printed[#printed]:find("Usage"), "slash shares validation: " .. cmd)
	end

	-- The retired /lph fee changes nothing and is not advertised.
	local function picked()
		local R = M.Build(s)
		return R.byID[4304].contribution, R.byID[15000].contribution, R.byID[14344].contribution
	end
	local before, early = { picked() }, M.AcquisitionValue(4304, link(4304))
	for _, cmd in ipairs({ "fee 10", "fee 0", "fee abc" }) do
		slash(cmd)
		check(printed[#printed]:find("retired") and S.feeBps == nil and S.feeSource == nil, "/lph fee is retired: " .. cmd)
	end
	slash("help")
	local helpText = table.concat(printed, "\n", #printed - 9)
	check(not helpText:find("/lph fee", 1, true) and not helpText:find("AH cut", 1, true) and helpText:find("/lph age", 1, true), "help lists no AH cut")
	try("1")
	local after, later = { picked() }, M.AcquisitionValue(4304, link(4304))
	check(after[1] == before[1] and after[2] == before[2] and after[3] == before[3], "applying prices does not reprice recorded pickups")
	check(early.feeBps == 0 and early.feeSource == "none" and early.route == "AH" and early.unit == 1000 and later.unit == 1000,
		"the next pickup is valued at the full 1000 quote")
	C.defaults._scripts.OnClick(C.defaults)
	C.apply._scripts.OnClick(C.apply)
	check(S.maxAgeDays == 3, "restored defaults")

	-- Status: Auctionator and Disenchant are reported, not configured.
	Config.Refresh()
	check(C.auctionator:GetText():find("available") and C.disenchant:GetText():find("not known"), "status: Auctionator available, Disenchant not known")
	local auc = _G.Auctionator
	_G.Auctionator = nil
	_G.IsPlayerSpell = function(id)
		return id == 13262
	end
	Config.Refresh()
	check(C.auctionator:GetText():find("not found") and C.auctionator:GetText():find("still work") and C.disenchant:GetText():find("^Disenchant: known"), "status: no Auctionator, enchanter")
	_G.Auctionator, _G.IsPlayerSpell = auc, nil
	check(rawget(C, "deCheck") == nil and C.scope:GetText():find("account%-wide") and C.scope:GetText():find("this character"), "no DE checkbox; scopes stated")

	check(rawget(C, "pins") == nil and rawget(C, "pinsLabel") == nil and not C.panelHeader:GetText():find("pin"), "no pinned-items section")
	check(M.Pins == nil and M.TogglePin == nil and M.Unpin == nil and LazyPharmDB.chars["Tester-Forever"].pins == nil, "no pin state or API")
	check(C.standard:GetText() == "Normal", "the view is called Normal")

	-- Panel visibility and positions: immediate, shown or hidden.
	P._point = { "TOPLEFT", UIParent, "BOTTOMLEFT", 50, 60 }
	P.handle._scripts.OnDragStop(P.handle)
	C.hidePanel._scripts.OnClick(C.hidePanel)
	check(not P:IsShown() and LazyPharmDB.ui.panel.shown == false and C:IsShown() and s.state == "recording", "Hide panel keeps settings and recording")
	check(C.showPanel:IsEnabled() and not C.hidePanel:IsEnabled(), "only Show panel offered while hidden")
	C.resetPanel._scripts.OnClick(C.resetPanel)
	check(LazyPharmDB.ui.panel.point == nil and P._point[1] == "TOPRIGHT" and P._point[4] == -220 and not P:IsShown(), "reset panel position while hidden")
	C.showPanel._scripts.OnClick(C.showPanel)
	check(P:IsShown() and LazyPharmDB.ui.panel.shown == true and not C.showPanel:IsEnabled(), "Show panel recovers it")
	LazyPharmFrame._point = { "TOPLEFT", nil, "TOPLEFT", 10, -10 }
	LazyPharmFrame._scripts.OnDragStop(LazyPharmFrame)
	C.resetReport._scripts.OnClick(C.resetReport)
	check(LazyPharmDB.ui.point == nil and LazyPharmFrame._point[1] == "CENTER" and not LazyPharmFrame:IsShown(), "reset report position while hidden")
	check(LazyPharmDB.ui.panel.point == nil and LazyPharmDB.ui.panel.mode == "standard", "report reset leaves panel preferences")
	check(s.state == "recording" and M.Current() == s and UI.viewIndex == nil, "position actions leave the run alone")

	-- Layout: everything inside the window, text fits or wraps into its room.
	local L = Config.LAYOUT
	C.age.error:SetText("|cffff5555Enter 0 or more days.|r")
	C.priceStatus:SetText("Defaults filled; Apply prices to save.")
	Config.Refresh()
	for _, fs in ipairs({ C.pricing, C.ageLabel, C.age.error, C.priceStatus, C.panelHeader, C.viewLabel,
		C.floatingLabel, C.statusHeader, C.scope, C.priceHelp, C.auctionator, C.disenchant }) do
		local x = fs._point[4]
		check(x >= 8 and x + fs._w <= L.width - 8, "settings text inside the window: " .. tostring(fs:GetText()))
		check(measure(fs:GetText(), fs._font) <= fs._w * fs.lines, "settings text fits its lines: " .. tostring(fs:GetText()))
	end
	_G.Auctionator = nil
	_G.IsPlayerSpell = function()
		return true
	end
	Config.Refresh()
	for _, fs in ipairs({ C.auctionator, C.disenchant }) do
		check(measure(fs:GetText(), fs._font) <= fs._w * fs.lines, "status fits: " .. fs:GetText())
	end
	_G.Auctionator, _G.IsPlayerSpell = auc, nil
	local buttons = { C.apply, C.defaults, C.mini, C.standard, C.showPanel, C.hidePanel, C.resetPanel, C.resetReport, C.closeButton }
	for _, b in ipairs(buttons) do
		local x, y = b._point[4], b._point[5]
		check(x >= 8 and x + b._w <= L.width - 8 and y - b._h >= -L.height + 8, "settings button inside the window: " .. b:GetText())
		check(measure(b:GetText(), "GameFontNormal") <= b._w - 12, "settings button label fits: " .. b:GetText())
	end
	-- Vertical order: each block ends above the next one starts.
	local function bottom(w)
		local lines = rawget(w, "lines")
		return w._point[5] - (lines and lines * L.line or w._h or 12)
	end
	local order = { C.pricing, C.ageLabel, C.age.error, C.priceHelp, C.apply, C.priceStatus, C.panelHeader, C.mini, C.showPanel, C.resetPanel, C.floating, C.statusHeader,
		C.auctionator, C.disenchant, C.scope, C.closeButton }
	for i = 2, #order do
		check(bottom(order[i - 1]) >= order[i]._point[5], "settings blocks do not overlap: " .. i)
		check(bottom(order[i - 1]) - order[i]._point[5] <= 12, "no blank block in settings: " .. i)
	end
	check(L.height < 500, "settings window shrank with the pins section gone")
	check(C.age._point[4] > C.ageLabel._point[4] + measure(C.ageLabel:GetText(), C.ageLabel._font), "age label and input do not overlap")
	C.closeButton._scripts.OnClick(C.closeButton)
	unchanged(events0, s.active, "the settings window")
end

-- Mini view: the same frame, much smaller, the report's essential figures.
do
	local C = LazyPharmConfig
	local F = UI.Format
	local events0, active0 = #s.events, s.active
	slash("config")
	C.mini._scripts.OnClick(C.mini)
	check(Panel.Mode() == "mini" and LazyPharmDB.ui.panel.mode == "mini" and C.mini._locked and not C.standard._locked, "Mini selected and saved")
	check(P:IsShown() and P.mini:IsShown() and not P.std:IsShown() and P._w <= 240 and P._h <= 104, "one small frame, Standard widgets hidden")
	check(P._point[1] == "TOPRIGHT" and P._point[4] == -220, "mode change keeps the anchor")
	local R = M.Build(s)
	local b = P.mini.body
	local rmark = R.complete and "" or "*"
	check(plain(b.value:GetText()) == miniAmount(R.netPerHour) .. rmark and plain(b.rateLabel:GetText()) == "Per hour", "Mini net/h is the report's, one coin, labelled")
	check(plain(b.sub:GetText()) == miniAmount(R.net, true) .. rmark and plain(b.totalLabel:GetText()) == "Net total", "Mini net total is the report's, labelled")
	check(P.state:GetText() == ns.Duration(R.active) and P.status:IsShown() and miniStatus() == "recording" and P.status.tip[1] == "Recording",
		"Mini shows the status icon and elapsed time, no status word")
	check(hintText(P.status) == "Recording" and not P.status._scripts.OnClick and P.status._scripts.OnDragStart == P.handle._scripts.OnDragStart
		and P.status._scripts.OnDragStop == P.handle._scripts.OnDragStop, "status icon: hover names the state, drags the panel, no click action")
	check(P.status._point[1] == "TOPLEFT" and P.status._point[4] >= 4 and P.status._point[4] + P.status._w <= P.state._point[4]
		and -P.status._point[5] + P.status._h <= P.handle._h and P.status:GetFrameLevel() > P.handle:GetFrameLevel(), "status icon: in the header, left of the time")
	-- The recording dot stays solid green across ticks, one build per tick.
	do
		local dot, realBuild, n = P.status.parts.recording[1], M.Build, 0
		M.Build = function(...)
			n = n + 1
			return realBuild(...)
		end
		local steady = true
		for _ = 1, 4 do
			tick(1)
			steady = steady and dot:IsShown() and dot:GetAlpha() == 1
		end
		local rgb = dot._vertex
		check(steady and n == 4 and rgb[1] < 0.5 and rgb[2] > 0.8 and rgb[3] < 0.5, "status icon: solid green across ticks, one build per tick")
		Panel.Hide(true)
		n = 0
		tick(3)
		check(n == 0 and dot:GetAlpha() == 1, "status icon: a hidden panel does no work")
		Panel.Show()
		M.Build = realBuild
	end
	do
		local rows, R = miniTip(), M.Build(s)
		local mark = R.complete and "" or "*"
		check(#rows == 4 and rows[1][1] == "Session average" and plain(rows[1][2]) == plain(F.goldRate(R.netPerHour, R)) .. mark
			and rows[2][1] == "Net total" and plain(rows[2][2]) == F.gold(R.net, true) .. mark
			and rows[3][1] == "Last 10m" and #rows[#rows] == 1 and plain(rows[#rows][1]) == "Click to expand",
			"Mini hover: session average, net total, last 10m, then the click hint")
		local tip = rowsText(rows)
		check(not tip:find("Coverage", 1, true) and not tip:find("trend", 1, true) and not tip:find("more", 1, true)
			and not tip:find("\n\n", 1, true) and not tip:find("complete", 1, true), "Mini hover: no coverage, trend or item paragraphs")
		for i = 1, 3 do
			check(#rows[i] == 2 and not rows[i][2]:find("\n", 1, true), "Mini hover: aligned label and value " .. i)
		end
	end
	for _, fs in ipairs({ P.state, b.value, b.sub }) do
		check(not fs:IsTruncated(), "Mini text fits: " .. tostring(fs:GetText()))
	end
	check(P._w == 232 and b._w == 216 and b._h == 44 and LazyPharmDB.ui.panel.miniLayout == nil and Panel.MiniLayout == nil,
		"Mini default: side by side in the 216 x 44 body, no layout choice")
	check(select(2, miniLayout(b)) == true, "Mini: two columns inside the body: " .. tostring(select(2, miniLayout(b))))
	-- Left click only: a right-click is not registered, so it neither switches
	-- nor expands; a left click expands and takes the hover with it.
	do
		check(#b._clicks == 1 and b._clicks[1] == "LeftButtonUp", "Mini body takes left clicks only")
		-- With Mini's graph open the figures keep to the same body.
		local realBuild, n = M.Build, 0
		M.Build = function(...)
			n = n + 1
			return realBuild(...)
		end
		Panel.SetMiniGraph(true)
		n = 0
		local ok, why = miniLayout(b)
		check(ok == true and b._h == 44 and b._point[5] - b._h >= P.mini.graph._point[5], "graph open: Mini above the graph: " .. tostring(why))
		Panel.SetMiniGraph(false)
		M.Build = realBuild
		b._scripts.OnEnter(b)
		b._scripts.OnClick(b, "LeftButton")
		check(Panel.Mode() == "standard" and not GameTooltip:IsOwned(b), "left click expands and dismisses the body hover")
		Panel.SetMode("mini")
		check(Panel.Mode() == "mini" and select(2, miniLayout(b)) == true, "back to Mini: same figures")
	end
	-- Hit regions: drag header, buttons and body are separate and inside.
	check(not P.collapse:IsShown() and P.expand._scripts.OnClick, "Mini has + but no -")
	headerChecks("Mini: ")
	check(b._point[5] <= -P.handle._h and b._point[5] - b._h >= -P._h, "body below the drag header, inside the frame")
	P.handle._scripts.OnDragStart(P.handle)
	P._point = { "TOPLEFT", UIParent, "BOTTOMLEFT", 70, 80 }
	P.handle._scripts.OnDragStop(P.handle)
	check(Panel.Mode() == "mini" and LazyPharmDB.ui.panel.point[3] == 70, "dragging Mini moves it without expanding")

	-- Honest values: losses, large amounts, pending, incomplete, idle and stopped.
	local realBuild, realCurrent = M.Build, M.Current
	local fake = M.Build(s)
	M.Build = function()
		return fake
	end
	fake.netPerHour, fake.net, fake.complete, fake.warming = -98765432, -123456789, false, true
	Panel.Refresh()
	-- Hover rows: signed native coin amounts and the incomplete marker; price
	-- issues stay in the report.
	do
		local cov0, recent0, Money = fake.coverage, fake.recent, ns.Money
		local function cov(unpriced, stale, issues)
			return setmetatable({ unpriced = unpriced, stale = stale, gaps = {}, issues = issues, why = {} }, { __index = cov0 })
		end
		fake.coverage = cov({ 7 }, { 7, 8 }, { 7, 8 })
		fake.recent = { span = 600, net = 4200, perHour = 25200, complete = true, unpriced = {}, from = 0 }
		Panel.Refresh()
		local rows = miniTip()
		check(#rows == 4 and plain(rows[1][2]) == plain(F.goldRate(-98765432)) .. "*" and plain(rows[2][2]) == Money.Format(-123456789, { sign = true }) .. "*"
			and rows[2][2]:find("^%-") and rows[2][2]:find("|T", 1, true), "Mini hover: losses keep their sign, coins and incomplete marker")
		check(plain(rows[3][2]) == plain(F.goldRate(25200)) and plain(rows[4][1]) == "Click to expand" and not plain(rowsText(rows)):find("issue", 1, true)
			and not plain(rowsText(rows)):find("Prices", 1, true), "Mini hover: no price issue row, the expand hint last")
		fake.net, fake.netPerHour, fake.complete = 0, 0, true
		fake.coverage = cov({}, { 8 }, { 8 })
		fake.recent = { span = 120, net = 50, perHour = 1500, complete = false, unpriced = { 9 }, from = 0, warming = true }
		Panel.Refresh()
		rows = miniTip()
		check(#rows == 4 and plain(rows[2][2]) == Money.Format(0, { sign = true }) and not plain(rows[1][2]):find("*", 1, true)
			and plain(rows[3][2]) == plain(F.goldRate(1500)) .. "*" and plain(rows[4][1]) == "Click to expand",
			"Mini hover: zero total, no stale price warning, a partial recent window marked on its own")
		fake.net, fake.netPerHour = 98765, 4321
		fake.coverage = cov({}, {}, {})
		fake.recent = { unavailable = "recorded before recent pace tracking" }
		Panel.Refresh()
		rows = miniTip()
		check(#rows == 4 and plain(rows[2][2]) == "+" .. Money.Format(98765) and plain(rows[3][2]) == "n/a", "Mini hover: gain signed, no warning, older run's recent pace n/a")
		-- An open hover follows new figures without re-entering.
		b._scripts.OnEnter(b)
		fake.net = 12345
		Panel.Refresh()
		check(GameTooltip:IsOwned(b) and plain(GameTooltip._tipLines[2][2]) == "+" .. Money.Format(12345), "Mini hover: open hover follows the figures")
		b._scripts.OnLeave(b)
		fake.coverage, fake.recent = cov0, recent0
		fake.netPerHour, fake.net, fake.complete = -98765432, -123456789, false
		Panel.Refresh()
	end
	do
		local G = ns.Money.GOLD_ICON
		check(plain(b.value:GetText()) == "-9876.5 " .. G .. "*" and b.value:GetText():find("|cffff5544-9876.5|r", 1, true) and not b.value:IsTruncated(),
			"large loss: one gold decimal, sign, loss color and marker without truncation")
		check(plain(b.sub:GetText()) == "-12345.7 " .. G .. "*" and not b.sub:IsTruncated(), "large negative total fits its column with its marker")
	end
	-- One coin per amount: thresholds, rounding, zero, tiny and signs; the
	-- hover keeps the exact amounts.
	do
		local Mo = ns.Money
		local G, S, C = Mo.GOLD_ICON, Mo.SILVER_ICON, Mo.COPPER_ICON
		local cases = {
			{ 486000, 184000, "48.6 " .. G, "+18.4 " .. G },
			{ 10000, 10000, "1 " .. G, "+1 " .. G },
			{ 12345, -12345, "1.2 " .. G, "-1.2 " .. G },
			{ 9995, 9994, "1 " .. G, "+99.9 " .. S },
			{ 150, 100, "1.5 " .. S, "+1 " .. S },
			{ 99.5, 99.4, "1 " .. S, "+99 " .. C },
			{ -2500, -1, "-25 " .. S, "-1 " .. C },
			{ 0, 0, "0 " .. C, "0 " .. C },
			{ 0.3, 0.3, "<1 " .. C, "+<1 " .. C },
			{ -0.3, -0.3, "-<1 " .. C, "-<1 " .. C },
		}
		for _, c in ipairs(cases) do
			fake.netPerHour, fake.net, fake.complete = c[1], c[2], true
			Panel.Refresh()
			local rows = miniTip()
			local v, t = b.value:GetText(), b.sub:GetText()
			check(plain(v) == c[3] and plain(t) == c[4] and miniAmount(c[1]) == c[3] and miniAmount(c[2], true) == c[4]
				and not b.value:IsTruncated() and not b.sub:IsTruncated(), "Mini one-coin amounts: " .. c[1] .. "/h, " .. c[2])
			check(plain(rows[1][2]) == plain(F.goldRate(c[1])) and plain(rows[2][2]) == F.gold(c[2], true), "Mini hover exact: " .. c[1] .. "/h, " .. c[2])
			check((c[1] < 0) == (v:find("|cffff5544", 1, true) ~= nil) and (c[2] < 0) == (t:find("|cffff5544", 1, true) ~= nil), "Mini loss color only on losses: " .. c[1] .. ", " .. c[2])
			local ok, why = miniLayout(b)
			check(ok == true, "Mini fits: " .. c[1] .. "/h, " .. c[2] .. ": " .. tostring(why))
		end
		-- Rounded display differs from the exact hover.
		fake.netPerHour, fake.net = 486123, 184321
		Panel.Refresh()
		local rows = miniTip()
		check(plain(b.value:GetText()) == "48.6 " .. G and plain(rows[1][2]) == Mo.Format(486123, { sign = true }) .. "/h"
			and plain(rows[2][2]) == Mo.Format(184321, { sign = true }), "Mini rounds to one coin; the hover is exact")
		-- Beyond the width: bounded short forms, sign, label and marker kept.
		fake.netPerHour, fake.net, fake.complete = -1e22, 1e30, false
		Panel.Refresh()
		check(plain(b.value:GetText()) == "<-999T " .. G .. "*" and plain(b.sub:GetText()) == ">+999T " .. G .. "*"
			and not b.value:IsTruncated() and not b.sub:IsTruncated(), "Mini amounts beyond the width: bounded, signed, labelled, marked")
		local ok, why = miniLayout(b)
		check(ok == true and plain(b.value:GetText()):find("%*$") and plain(b.sub:GetText()):find("%*$"), "Mini keeps the marker at the bounds: " .. tostring(why))
		fake.netPerHour, fake.net = 123456789012, -123456789012
		Panel.Refresh()
		check(plain(b.value:GetText()) == "12.3M " .. G .. "*" and plain(b.sub:GetText()) == "-12.3M " .. G .. "*" and not b.value:IsTruncated()
			and not b.sub:IsTruncated(), "Mini shortens large gold to fit its column, sign and marker kept")
		fake.netPerHour, fake.net, fake.complete = -98765432, -123456789, false
		Panel.Refresh()
	end
	fake.netPerHour, fake.net, fake.complete, fake.warming = 1234, 1234, true, true
	Panel.Refresh()
	check(plain(b.value:GetText()) == "12.3 " .. ns.Money.SILVER_ICON and noWarming(b.sub:GetText()) and noWarming(rowsText(miniTip()))
		and plain(miniTip()[1][2]) == plain(F.goldRate(1234)), "first-minute rate shown at once, no startup notice")
	-- No active time yet: pending dots in a fixed footprint, advanced by ticks.
	fake.netPerHour = nil
	Panel.Refresh()
	local v1 = b.value:GetText()
	tick(1)
	local v2 = b.value:GetText()
	check(plain(v1) == "..." and plain(v2) == "..." and v1 ~= v2 and measure(v1) == measure(v2) and not plain(v1):find("0", 1, true),
		"pending dots cycle with the tick at a fixed width, no fictitious zero")
	check(miniTip()[1][1] == "Session average" and plain(miniTip()[1][2]) == "..." and noWarming(rowsText(miniTip())), "Mini hover: pending rate named, no warming")
	check(miniLayout(b) == true, "Mini: pending dots in the rate's column")
	do
		local realBuild2, n = M.Build, 0
		M.Build = function(...)
			n = n + 1
			return realBuild2(...)
		end
		b._scripts.OnEnter(b)
		local shown = GameTooltip._tipLines[1][2]
		tick(1)
		check(GameTooltip:IsOwned(b) and GameTooltip._tipLines[1][2] ~= shown and plain(GameTooltip._tipLines[1][2]) == plain(shown) and n == 1,
			"an open pending hover follows the tick, no extra builds")
		M.Build = realBuild2
	end
	b._scripts.OnLeave(b)
	for _, st in ipairs({ "paused", "stopped" }) do
		M.Current = function()
			return setmetatable({ state = st }, { __index = s })
		end
		fake.state = st
		Panel.Refresh()
		local v3 = b.value:GetText()
		tick(2)
		Panel.Refresh()
		check(miniStatus() == st and P.status.tip[1]:lower() == st and P.status.parts.recording[1]:GetAlpha() == 1 and P.state:GetText() == ns.Duration(fake.active),
			"Mini shows the " .. st .. " status, the recording dot steady")
		check(b.value:GetText() == v3 and plain(v3) == (st == "paused" and "..." or "n/a"), "Mini " .. st .. ": " .. (st == "paused" and "static dots" or "unavailable, not spinning"))
		b._scripts.OnEnter(b)
		local open = GameTooltip._tipLines[1][2]
		tick(2)
		check(GameTooltip:IsOwned(b) and GameTooltip._tipLines[1][2] == open and open == v3, "Mini hover " .. st .. ": " .. (st == "paused" and "static dots" or "n/a"))
		check(miniLayout(b) == true and #b._clicks == 1, "Mini " .. st .. ": figures fit, left click only")
		b._scripts.OnLeave(b)
	end
	fake.state = s.state
	M.Current = function()
		return nil
	end
	Panel.Refresh()
	check(P.state:GetText() == "" and miniStatus() == "idle" and P.status.tip[1] == "Idle" and b.value:GetText():find("No session") and not b.value:GetText():find("/h", 1, true),
		"idle Mini: hollow status icon, invents no earnings")
	check(rowsText(miniTip()) == "No session" and b.sub:GetText() == "", "idle Mini: no start instruction in the body or its hover")
	check(not b.rateLabel:IsShown() and not b.totalLabel:IsShown() and b.value._w == b._w and not b.value:IsTruncated(),
		"idle Mini: no session across the body, no empty labels")
	M.Build, M.Current = realBuild, realCurrent
	Panel.Refresh()
	active0 = s.active -- the ticks above ran the clock; only the view actions below must not

	-- Expanding, by body or button, only changes the view and drops the hover;
	-- hiding drops it too, but never another owner's tooltip.
	b._scripts.OnEnter(b)
	b._scripts.OnClick(b)
	check(not GameTooltip:IsShown(), "expanding drops the Mini hover")
	Panel.SetMode("mini")
	b._scripts.OnEnter(b)
	Panel.Hide(true)
	check(not GameTooltip:IsShown(), "hiding the panel drops the Mini hover")
	Panel.Show()
	GameTooltip:SetOwner(UIParent)
	GameTooltip:Show()
	Panel.SetMode("standard")
	check(GameTooltip:IsOwned(UIParent), "switching views leaves another owner's tooltip")
	GameTooltip:Hide()
	Panel.SetMode("mini")
	b._scripts.OnClick(b)
	check(Panel.Mode() == "standard" and P._w == 300 and P.std:IsShown() and not P.mini:IsShown() and P:IsShown(), "clicking the body expands")
	check(C.standard._locked and not C.mini._locked, "settings selector follows the panel")
	check(LazyPharmDB.ui.panel.point[3] == 70, "expanding keeps the saved anchor")
	Panel.SetMode("mini")
	P.expand._scripts.OnClick(P.expand)
	check(Panel.Mode() == "standard" and visibleView() == "standard", "Expand button expands")
	Panel.SetMode("mini")
	C.resetPanel._scripts.OnClick(C.resetPanel)
	check(LazyPharmDB.ui.panel.point == nil and P._point[1] == "TOPRIGHT" and Panel.Mode() == "mini", "reset position applies to Mini")
	P.close._scripts.OnClick(P.close)
	check(not P:IsShown() and Panel.Mode() == "mini", "closing Mini hides it")
	slash("")
	check(P:IsShown() and Panel.Mode() == "mini" and P._w <= 240, "/lph reopens the saved Mini view")
	check(M.Current() == s and s.state == "recording" and #s.events == events0 and s.active == active0 and UI.viewIndex == nil, "Mini actions leave the run alone")
	-- One refresh lifecycle: ticks refresh the Mini figures.
	tick(1)
	check(P.state:GetText():find(ns.Duration(s.active), 1, true), "Mini ticks with the run")
	C.standard._scripts.OnClick(C.standard)
	check(Panel.Mode() == "standard" and P._w == 300, "Normal restored from settings")
	-- Settings view choice replaces a visible report; with nothing visible it only saves.
	UI.Show()
	C.mini._scripts.OnClick(C.mini)
	check(visibleView() == "mini" and C:IsShown(), "choosing Mini replaces the report")
	P.close._scripts.OnClick(P.close)
	C.standard._scripts.OnClick(C.standard)
	check(visibleView() == nil and Panel.Mode() == "standard", "choosing a view while hidden opens nothing")
	C.showPanel._scripts.OnClick(C.showPanel)
	check(visibleView() == "standard", "Show panel opens the chosen view")
	UI.Show()
	C.showPanel._scripts.OnClick(C.showPanel)
	check(visibleView() == "standard" and C:IsShown(), "Show panel replaces the report")
	C:Hide()
	check(visibleView() == "standard", "returning from Settings keeps the view")
	ladder("recording: ")
end

-- Render every section and tooltips.
UI.OpenReport()
for _, sec in ipairs(ns.Report.SECTIONS) do
	LazyPharmDB.ui.section = sec.key
	local ok, err = pcall(UI.Refresh)
	check(ok, "section " .. sec.key .. " renders: " .. tostring(err))
end
LazyPharmDB.ui.section = "items"
UI.Refresh()
local R = M.Build(s)
check(R.byID[4304].gained == 5 and R.byID[4304].stacksPerHour, "item rates available")
check(R.net ~= nil and R.netPerHour ~= nil, "net headline")
-- Hover shows the breakdown; clicking an item no longer forces a route.
local clicked
for _, w in ipairs(frames) do
	local d = rawget(w, "data")
	if d and d.itemID == 4304 and w._shown then
		w._scripts.OnEnter(w)
		w._scripts.OnClick(w)
		clicked = w
		break
	end
end
check(clicked and LazyPharmDB.dispositions[4304] == nil, "row click does not override the best route")
check(clicked and clicked.data.pin == nil and not clicked.cells[1]:GetText():find("|T", 1, true) and LazyPharmDB.chars["Tester-Forever"].pins == nil,
	"item row clicks are inert: no pin state or star")
do
	local all = tipOf(clicked)
	check(all:find("\nIn\t+", 1, true) and all:find("\n  Skinning\t", 1, true) and all:find("\nNet contribution\t", 1, true)
		and all:find("\nGained/h\t", 1, true) and not all:lower():find("pin"), "item hover keeps sources, flows and rates, no pin hint: " .. all)
end
slash("vendor 4304")
check(LazyPharmDB.dispositions[4304] == nil and printed[#printed]:find("automatically"), "retired override command explains automatic valuation")
LazyPharmFrame._point = { "TOPLEFT", nil, "TOPLEFT", 100, -50 }
LazyPharmFrame._scripts.OnDragStop(LazyPharmFrame)
check(LazyPharmDB.ui.point and LazyPharmDB.ui.point[3] == 100, "position persisted")

-- Full report layout: a compact header, one strip of section buttons and the
-- list below them, at the default size; values that fit their columns.
-- A widget's box { x, y (top, downward from the frame's top), w, h } in a
-- frame W wide, from its TOPLEFT or TOPRIGHT anchor on the frame or a child.
function boxOf(w, W)
	local p = w._point
	local x, y = p[4], -p[5]
	if p[1] == "TOPRIGHT" then
		x = W + p[4] - w._w
	end
	if p[2] ~= LazyPharmFrame then
		local parent = boxOf(p[2], W)
		x, y = x + parent.x, y + parent.y
	end
	return { x = x, y = y, w = w._w or 0, h = w._h or 0 }
end
local function overlaps(a, b)
	return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h
end
local function layoutChecks(label)
	local L = UI.LAYOUT
	local F = LazyPharmFrame
	F:Show()
	UI.Refresh()
	local W = F._w
	-- One strip of section buttons inside the window, labels fitting.
	local tabs, prev = {}, nil
	for _, sec in ipairs(ns.Report.SECTIONS) do
		local b = F.tabs[sec.key]
		local bx = boxOf(b, W)
		tabs[#tabs + 1] = bx
		check(bx.y == tabs[1].y, label .. "sections on one strip: " .. sec.key)
		check(bx.x >= 8 and bx.x + bx.w <= L.width - 8 and (not prev or prev.x + prev.w < bx.x), label .. "section button inside the window, apart: " .. sec.key)
		check(measure(b:GetText(), "GameFontNormal") <= b._w - 12, label .. "section label fits: " .. b:GetText())
		prev = bx
	end
	local stripBottom = tabs[1].y + tabs[1].h
	-- Header parts: no overlap, all above the strip.
	local parts = { status = F.status, meta = F.meta, figures = F.figures, start = F.start, stop = F.stop, clear = F.clear,
		older = F.older, live = F.live, newer = F.newer, history = F.sessionsButton }
	local boxes = {}
	for k, w in pairs(parts) do
		local bx = boxOf(w, W)
		check(bx.x >= 8 and bx.x + bx.w <= W - 8 and bx.y >= 22 and bx.y + bx.h <= tabs[1].y, label .. "header part inside, above the sections: " .. k)
		for k2, b2 in pairs(boxes) do
			check(not overlaps(bx, b2), label .. "header parts apart: " .. k .. " / " .. k2)
		end
		boxes[k] = bx
	end
	for _, k in ipairs({ "live", "history" }) do
		local b = parts[k]
		check(measure(b:GetText(), "GameFontNormal") <= b._w - 12, label .. "navigation label fits: " .. b:GetText())
	end
	check(boxes.older.x < boxes.live.x and boxes.live.x < boxes.newer.x and boxes.newer.x + boxes.newer.w + 6 <= boxes.history.x,
		label .. "older, latest, newer, then history apart")
	local list = boxOf(F.list, W)
	check(list.y > stripBottom and list.y <= 140 and F.list._h >= 400 and list.y + F.list._h <= F._h - 15, label .. "list below the strip, starting by 140, more room, clear of the grip")
	check(rawget(F, "hscroll") == nil and rawget(F, "footer") == nil and rawget(F, "lines") == nil, label .. "no sideways scroll, footer or prose header")
	local st, co = F.settings, F.collapse
	check(st._point[1] == "TOPRIGHT" and co._point[1] == "TOPRIGHT" and co._point[4] <= st._point[4] - st._w and st._point[4] <= -24
		and st._point[5] > -24 and co._point[5] == st._point[5], label .. "- and gear in the header, left of the close button")
	check(rawget(F, "panelButton") == nil, label .. "no Small panel button")
	for _, sec in ipairs(ns.Report.SECTIONS) do
		LazyPharmDB.ui.section = sec.key
		UI.Refresh()
		check(F.tabs[sec.key]._locked, label .. "active section highlighted: " .. sec.key)
		local n = 0
		for _, r in ipairs(rows_of(F)) do
			n = n + 1
			check(r._point[4] == 0 and r._w <= F.list._w, label .. "row inside the list: " .. sec.key)
			local spans = {}
			for j, fs in ipairs(r.cells) do
				local t = fs:GetText()
				if j < 5 and t and t ~= "" then
					local x = fs._point[4]
					local tw = fs._justify == "RIGHT" and math.min(fs._w, fs:GetStringWidth()) or fs._w
					local left = fs._justify == "RIGHT" and x + fs._w - tw or x
					check(x >= 0 and x + fs._w <= r._w, label .. "cell inside its row: " .. sec.key .. " " .. plain(t))
					for _, sp in ipairs(spans) do
						check(left >= sp[2] or left + tw <= sp[1], label .. "cells apart: " .. sec.key .. " " .. plain(t))
					end
					spans[#spans + 1] = { left, left + tw }
					if j > 1 then
						check(not fs:IsTruncated(), label .. "amount fits: " .. sec.key .. " " .. plain(t))
					elseif fs:IsTruncated() then
						check(r.tip ~= nil, label .. "cut name has a hover: " .. plain(t))
					end
				end
			end
		end
		check(n > 0, label .. "section lists something: " .. sec.key)
	end
	LazyPharmDB.ui.section = "overview"
	UI.Refresh()
	local want = { ["Wallet change (actual)"] = true, ["Inventory change (est.)"] = true, ["Active time"] = true, ["Coverage"] = true, ["Pace trend (5m)"] = true }
	local seen = 0
	for _, r in ipairs(rows_of(F)) do
		if want[r.data.text] then
			seen = seen + 1
			check(r.value:GetText() ~= "" and not r.value:IsTruncated() and r.tip ~= nil, label .. "overview fact with its hover: " .. r.data.text)
		end
	end
	check(seen == 5, label .. "overview facts present")
	UI.ShowSessions(true)
	check(F.sessionsButton._locked and not F.tabs.overview._locked and #rows_of(F) > 0, label .. "history list shown, no section active")
	UI.ShowSessions(false)
end
function rows_of(F)
	local out = {}
	for _, w in ipairs(frames) do
		if w._parent == F.list and w._shown and rawget(w, "data") then
			out[#out + 1] = w
		end
	end
	return out
end
layoutChecks("")
UIParent:SetScale(0.75)
layoutChecks("scale 0.75: ")
UIParent:SetScale(1)

-- Report -: back to Normal, recording continues, no close note.
do
	local n0 = #printed
	LazyPharmDB.ui.section = "items"
	UI.filter = "prices"
	Panel.SetMode("mini")
	LazyPharmFrame.collapse._scripts.OnClick(LazyPharmFrame.collapse)
	check(visibleView() == "standard" and s.state == "recording" and #printed == n0, "Report - always returns to Normal, quietly")
	check(LazyPharmDB.ui.section == "items" and UI.filter == "prices", "collapsing leaves the report's own state")
	UI.filter = nil
end

-- Dragging the panel header saves its own position and presses nothing.
local reportPoint = ns.Copy(LazyPharmDB.ui.point)
check(not P.handle._kind or P.handle._kind == "Frame", "drag handle is not a button")
for _, scale in ipairs({ 1, 0.64 }) do
	P:SetScale(scale)
	P.handle._scripts.OnDragStart(P.handle)
	P._point = { "TOPLEFT", UIParent, "BOTTOMLEFT", 300 * scale, 400 }
	P.handle._scripts.OnDragStop(P.handle)
	local pp = LazyPharmDB.ui.panel.point
	check(pp and pp[1] == "TOPLEFT" and pp[2] == "BOTTOMLEFT" and pp[3] == 300 * scale and pp[4] == 400, "panel position saved in its own units")
end
P:SetScale(1)
check(LazyPharmDB.ui.point[3] == reportPoint[3] and s.state == "recording" and M.Current() == s, "panel drag leaves the report position and run alone")

-- Closing the window keeps recording.
UI.Show()
LazyPharmFrame:Hide()
check(s.state == "recording" and visibleView() == nil, "hidden window still recording, nothing reopened")
check(printed[#printed]:find("still recording"), "hide explains recording continues")
slash("")
check(visibleView() == "standard", "/lph recovers the last panel view")

-- Profession leveling through the real handlers and hooks: AH purchase ->
-- mailbox -> craft -> AH post -> collected sale; mats posted, expired, returned
-- and vendored; personal mail on a reused row. Only observed wallet and bag
-- changes book; every item ends sold or used, so the run's estimated net
-- moves by exactly the economic cash.
do
	local net0, wallet0 = M.Build(s).net, s:Wallet()
	-- Buy 20 linen for 2000 (Auctionator and the native UI call the same API).
	fire("AUCTION_HOUSE_SHOW")
	C_AuctionHouse.ConfirmCommoditiesPurchase(2589, 20)
	money = money - 2000
	fire("PLAYER_MONEY")
	fire("AUCTION_HOUSE_CLOSED")
	check(s.money.outBy["ah-purchase"] == 2000 and #s.ahBuys == 1, "AH purchase debit recorded, delivery pending")
	check(M.Build(s).ah.pendingBuys == 1, "report shows the uncollected purchase")
	-- The invoice in the inbox: viewing it books nothing.
	fire("MAIL_SHOW")
	inbox[1] = { subject = "Auction won: Linen Cloth", items = { { 2589, 20 } }, invoice = { type = "buyer", name = "Linen Cloth", bid = 2000, count = 20 } }
	fire("MAIL_INBOX_UPDATE")
	tick(4)
	check(s.items[2589] == nil, "inbox contents are not collected")
	TakeInboxItem(1, 1)
	inbox[1] = nil
	setBag(2589, 20, 3, 1)
	fire("BAG_UPDATE_DELAYED")
	tick(4)
	check(s.items[2589].inBy["ah-purchase"] == 20 and #s.ahBuys == 0, "mailed delivery is the in-session AH purchase")
	-- Row 1 is reused by a personal mail with money.
	inbox[1] = { subject = "from my alt", money = 500 }
	TakeInboxMoney(1)
	inbox[1] = nil
	money = money + 500
	fire("PLAYER_MONEY")
	check(s.money.inBy.mail == 500, "personal mail on a reused row stays a transfer")
	fire("MAIL_CLOSED")
	-- Craft one robe from 10 linen.
	fire("TRADE_SKILL_SHOW")
	fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-robe", 7623)
	chatLoot("You create: " .. link(2580) .. ".")
	setBag(2589, 10, 3, 1)
	setBag(2580, 1, 3, 2)
	fire("BAG_UPDATE_DELAYED")
	tick(4)
	fire("TRADE_SKILL_CLOSE")
	check(s.items[2589].outBy["craft-input"] == 10 and s.items[2580].inBy.crafting == 1, "craft: inputs out once, output in once")
	-- Post the robe and the other 10 linen; deposits cost, listings stay owned.
	fire("AUCTION_HOUSE_SHOW")
	C_AuctionHouse.PostItem({ itemID = 2580 }, 12, 1, nil, 5000)
	money = money - 60
	fire("PLAYER_MONEY")
	C_AuctionHouse.PostCommodity({ itemID = 2589 }, 12, 10, 30)
	money = money - 15
	fire("PLAYER_MONEY")
	setBag(2580, 0, 3, 2)
	setBag(2589, 0, 3, 1)
	fire("BAG_UPDATE_DELAYED")
	tick(4)
	fire("AUCTION_HOUSE_CLOSED")
	check(s.money.outBy["ah-deposit"] == 75, "deposits classified")
	check(#s.ahListings == 2 and s.ahListings[1].id == 2580 and s.ahListings[1].buyout == 5000 and s.ahListings[2].unit == 30, "post calls record the listings")
	check(s:Listed(2580) == 1 and s:Listed(2589) == 10, "posted copies listed, not sold or lost")
	-- The robe sells: collect 4810 (net of the cut, deposit back); the linen expires.
	fire("MAIL_SHOW")
	inbox[1] = { subject = "Auction successful: Linen Robe", money = 4810, invoice = { type = "seller", name = "Linen Robe", bid = 5000, count = 1 } }
	inbox[2] = { subject = "Auction expired: Linen Cloth", items = { { 2589, 10 } } }
	AutoLootMailItem(1)
	inbox[1] = inbox[2]
	inbox[2] = nil
	money = money + 4810
	fire("PLAYER_MONEY")
	check(s.money.inBy["ah-sale"] == 4810 and s.items[2580].ahSold == 1 and s:Listed(2580) == 0, "collected sale settles the listed robe")
	AutoLootMailItem(1)
	inbox[1] = nil
	fire("MAIL_CLOSED") -- the returned items land after the mailbox closed
	tick(2)
	setBag(2589, 10, 3, 1)
	fire("BAG_UPDATE_DELAYED")
	tick(4)
	check(s.items[2589].inBy["ah-return"] == 10 and s:Listed(2589) == 0, "expired listing returned to its lots")
	-- Vendor the returned linen.
	fire("MERCHANT_SHOW")
	setBag(2589, 0, 3, 1)
	money = money + 130
	fire("PLAYER_MONEY")
	fire("BAG_UPDATE_DELAYED")
	tick(4)
	fire("MERCHANT_CLOSED")
	local R = M.Build(s)
	check(R.byID[2589].contribution == 0 and R.byID[2580].contribution == 0, "every linen and robe copy valued in and out once")
	check(R.net - net0 == -2000 - 75 + 4810 + 130, "estimated net moves by the economic cash only")
	check(s:Wallet() - wallet0 == -2000 + 500 - 75 + 4810 + 130 and s:Wallet() == money, "wallet identity holds")
	check(R.byID[2589].acquiredQty == 0 and R.byID[2580].acquiredQty == 1, "bought mats are not a farmed yield; the crafted robe is")
	check(s:Expected(2589) == 0 and s:Expected(2580) == 0, "inventory identity holds")
end

-- Pause, resume, stop.
slash("pause")
check(s.state == "paused", "paused")
Panel.Refresh()
check(P.start.tip[1] == "Resume" and P.start:IsEnabled() and P.stop:IsEnabled(), "panel offers Resume while paused")
setBag(4304, 0, 1, 1) -- mailed while paused
P.start._scripts.OnClick(P.start)
check(s.state == "recording" and s.items[4304].paused == -5, "resume rebased")
check(P.start.tip[1] == "Pause" and P.start:IsEnabled(), "panel back to recording")
slash("note Ganked at the bonfire")
slash("gank")
check(#s.notes == 2, "notes")
tick(5)
setBag(5000, 1, 0, 2) -- an unexplained gain still settling at Stop
fire("BAG_UPDATE_DELAYED")
LazyPharmFrame:Hide()
P.stop._scripts.OnClick(P.stop)
local stoppedAt = s.stoppedAt
check(s.state == "stopped" and P:IsShown() and not LazyPharmFrame:IsShown(), "panel Stop keeps the panel, does not open the report")
check(miniStatus() == "stopped" and not P.stop:IsEnabled() and P.start.tip[1] == "Start", "panel shows the stopped run")
P.stop._scripts.OnClick(P.stop)
check(s.stoppedAt == stoppedAt and s.state == "stopped", "Stop applies once")
check(s.items[5000].inBy.unknown == 1, "settling residual booked before the freeze")
check(s.state == "stopped" and s.snapshot, "stop freezes with a valuation snapshot")
local frozen = M.Build(s).net
Auctionator.API.v1.GetAuctionPriceByItemID = function()
	return 1
end
check(M.Build(s).net == frozen, "stopped report is not repriced")
slash("status")
slash("history")
check(visibleView() == "report" and UI.sessions, "/lph history replaces the panel")
slash("help")
ladder("stopped: ")

-- New run archives the stopped one; history viewing does not redirect.
P.start._scripts.OnClick(P.start)
local s2 = M.Current()
check(s2 ~= s and s2.state == "recording" and M.History()[1] == s, "stopped run archived")
check(s2.id ~= s.id and s2.zone == s.zone and s2.area == s.area, "Stop then Start at the same spot is a separate session")
check(s2:Label():find("^Session %d%d%d%d%-%d%d%-%d%d %d%d:%d%d$"), "an unnamed session is labeled by its start time")
UI.ViewHistory(1)
check(UI.viewIndex == 1, "viewing history")
chatLoot("You receive loot: " .. link(4304) .. ".")
check(s2.items[4304] and s2.items[4304].inBy.unknown == 1 and s.items[4304].inBy.unknown == nil, "observations go to the latest run")
Panel.Refresh()
check(miniStatus() == "recording" and P.items[1].name:GetText() == "Thick Leather" and P.items[1].tip[2][2] == "1",
	"panel shows the current run while the report shows history")
-- Settings from a historical report: the view and the recording run stay.
do
	local C = LazyPharmConfig
	UI.Show()
	local events0 = #s2.events
	LazyPharmFrame.settings._scripts.OnClick(LazyPharmFrame.settings)
	C:Hide()
	check(UI.viewIndex == 1 and #s2.events == events0 and s2.state == "recording" and visibleView() == "report",
		"settings while viewing history keep the view and the run")
	-- Report - from history returns to the live Normal panel.
	LazyPharmFrame.collapse._scripts.OnClick(LazyPharmFrame.collapse)
	check(visibleView() == "standard" and miniStatus() == "recording" and UI.viewIndex == 1, "collapsing a historical report shows the live panel")
	UI.Show()
end
LazyPharmFrame.live._scripts.OnClick()
check(UI.viewIndex == nil, "back to latest")

-- Normal +: the full report of the current run; recording facts unchanged.
UI.ViewHistory(1)
UI.ShowSessions(true)
slash("")
local events0 = #s2.events
P.expand._scripts.OnClick(P.expand)
check(LazyPharmFrame:IsShown() and LazyPharmFrame._w == 760 and LazyPharmFrame._h == 560, "Normal + opens the full-size report")
check(UI.viewIndex == nil and not UI.sessions and reportStatus() == "recording" and not plain(LazyPharmFrame.metaText:GetText()):find("History", 1, true),
	"Normal + shows the current run")
check(M.Current() == s2 and s2.state == "recording" and #s2.events == events0 and visibleView() == "report", "Normal + changes no recording state")
-- Reached from Mini directly, Report - still goes to Normal; X then /lph recovers Mini.
Panel.SetMode("mini")
slash("history")
LazyPharmFrame:Hide()
slash("")
check(visibleView() == "mini", "/lph after report X recovers the saved Mini view")
slash("history")
LazyPharmFrame.collapse._scripts.OnClick(LazyPharmFrame.collapse)
check(visibleView() == "standard", "Report - from a Mini start goes to Normal")
P.close._scripts.OnClick(P.close)
check(not P:IsShown() and LazyPharmDB.ui.panel.shown == false and s2.state == "recording", "closing the panel keeps recording")
check(printed[#printed]:find("still recording"), "panel close explains recording continues")
slash("")
P._point = { "TOPLEFT", UIParent, "BOTTOMLEFT", 333, 444 }
P.handle._scripts.OnDragStop(P.handle)

-- Session history: a flat list, newest first; click opens a stopped report.
check(s.zone == "Feralas" and s.area == "Camp Mojache" and s.spot == "Ogre Camp", "location stays metadata beside the session name")
slash("history")
check(UI.sessions == true and LazyPharmFrame.title:GetText():find("Sessions"), "history lists sessions")
do
	local listed = {}
	for _, r in ipairs(rows_of(LazyPharmFrame)) do
		if r.data.session then
			listed[#listed + 1] = r.data
		end
	end
	check(#listed == 2 and listed[1].current and listed[1].session == M.Current() and listed[2].session == M.History()[1]
		and plain(listed[2].text):find("  Ogre Camp$") and listed[2].dot == "stopped" and listed[1].dot == "recording", "one row per session, current first, state dots")
	for _, r in ipairs(rows_of(LazyPharmFrame)) do
		for _, fs in ipairs(r.cells) do
			check(not (fs:IsShown() and tostring(fs:GetText()):find("Camp Mojache")), "no Zone/Area grouping in the list")
		end
	end
end
UI.ShowSessions(false)
slash("areas")
check(UI.sessions == true, "old /lph areas opens the session list")
local opened
for _, w in ipairs(frames) do
	local d = rawget(w, "data")
	if d and d.session == M.History()[1] and w._shown then
		w._scripts.OnClick(w)
		opened = true
		break
	end
end
check(opened and UI.viewIndex == 1 and not UI.sessions, "session row opens that run")
check(plain(LazyPharmFrame.metaText:GetText()):find("^History  %d%d%-%d%d %d%d:%d%d  Ogre Camp  ") and not LazyPharmFrame.metaText:GetText():find("Camp Mojache")
	and reportStatus() == "stopped", "report heading says History, names the session, not the area")
check(tipOf(LazyPharmFrame.meta):find("Started in\tFeralas / Camp Mojache", 1, true) and tipOf(LazyPharmFrame.meta):find("History\t1 of 1", 1, true),
	"session details on the heading's hover")
check(tipOf(LazyPharmFrame.start):find("Acts on the latest session", 1, true) and LazyPharmFrame.start.tip[1] == "Pause"
	and LazyPharmFrame.stop:IsEnabled() and LazyPharmFrame.clear:IsEnabled(), "history report: icons follow the latest session and say so")
LazyPharmFrame.sessionsButton._scripts.OnClick()
check(UI.sessions == true, "sessions button")
LazyPharmFrame.live._scripts.OnClick()
check(not UI.sessions and UI.viewIndex == nil, "latest leaves the session list")
check(s.summary and not s.summary.live and s.summary.net == M.Build(s).net, "stopped run keeps its frozen summary")

-- A cut-off name in a table without an item tooltip shows in full on hover.
do
	local long = ("Very long farm spot name "):rep(3) .. "end"
	local oldSpot = s2.spot
	s2.spot = long
	UI.Show()
	UI.ShowSessions(true)
	local tipLines, hovered = {}, false
	local addLine = GameTooltip.AddLine
	GameTooltip.AddLine = function(_, t)
		tipLines[#tipLines + 1] = t
	end
	for _, r in ipairs(rows_of(LazyPharmFrame)) do
		if r.data.session == s2 then
			check(r.name:IsTruncated(), "long session name is cut in its column")
			r._scripts.OnEnter(r)
			hovered = true
		end
	end
	GameTooltip.AddLine = addLine
	local full
	for _, t in ipairs(tipLines) do
		full = full or t == long
	end
	check(hovered and full, "hover shows the full text")
	s2.spot = oldSpot
	UI.ShowSessions(false)
	slash("")
end

-- Disenchant capability: read from the character's spells at each pickup.
do
	local sword = link(15001) -- no intact AH quote; its shard is worth more than the vendor price
	local byID = Auctionator.API.v1.GetAuctionPriceByItemID
	Auctionator.API.v1.GetAuctionPriceByItemID = function(_, id)
		return id == 14343 and 15000 or 1
	end
	local SPELL_APIS = { "C_SpellBook", "IsPlayerSpell", "IsSpellKnown", "issecretvalue", "GetSpellInfo" }
	local function de(fakes, id)
		local saved = {}
		for _, k in ipairs(SPELL_APIS) do
			saved[k], _G[k] = _G[k], fakes[k]
		end
		local ok, v = pcall(M.AcquisitionValue, id or 15001, id and link(id) or sword)
		for _, k in ipairs(SPELL_APIS) do
			_G[k] = saved[k]
		end
		check(ok, "acquisition value never errors on spell-known queries")
		return ok and v
	end
	local function knows(answer)
		return function(id)
			return id == 13262 and answer
		end
	end
	local off = de({})
	local on = de({ C_SpellBook = { IsSpellKnown = knows(true) } })
	check(off.deOn == false and on.deOn == true, "modern spell-known API enables DE valuation")
	check(off.route == "Vendor" and on.route == "DE" and on.unit > off.unit, "enchanter picks a higher DE return; non-enchanter keeps vendor")
	local green = de({ IsPlayerSpell = knows(true) }, 15000)
	check(green.deOn and green.deModel and green.route == "AH", "enchanter still sells intact when the AH return is higher")
	check(de({ IsPlayerSpell = knows(true) }).deOn and de({ IsSpellKnown = knows(true) }).deOn, "legacy spell-known APIs")
	check(not de({ C_SpellBook = { IsSpellKnown = knows(false) }, IsPlayerSpell = knows(true) }).deOn, "a readable false is not overridden by another API")
	check(not de({ C_SpellBook = { IsSpellKnown = function() error("restricted") end } }).deOn, "erroring query: no DE")
	check(not de({ IsPlayerSpell = knows(1) }).deOn, "non-boolean answer: no DE")
	check(not de({ IsPlayerSpell = knows(true), issecretvalue = function() return true end }).deOn, "secret answer: no DE")
	check(not de({ GetSpellInfo = GetSpellInfo }).deOn, "a resolvable spell name is not proof")
	-- A stale account-wide flag never overrides the character.
	LazyPharmDB.settings.disenchant = true
	check(not de({}).deOn, "old disenchant=true does not enable DE for a non-enchanter")
	LazyPharmDB.settings.disenchant = false
	check(de({ IsPlayerSpell = knows(true) }).deOn, "old disenchant=false does not disable DE for an enchanter")
	LazyPharmDB.settings.disenchant = true -- left for the reload check below

	-- Learning and unlearning between pickups: new pickups change, old ones stay.
	local function lootSword()
		chatLoot("You receive loot: " .. sword .. ".")
		setBag(15001, 1, 4, 1)
		fire("BAG_UPDATE_DELAYED")
		setBag(15001, 0, 4, 1)
		fire("BAG_UPDATE_DELAYED")
		local last
		for _, e in ipairs(s2.events) do
			if e.k == "in" and e.id == 15001 then
				last = e
			end
		end
		return last
	end
	local a = lootSword()
	_G.IsPlayerSpell = knows(true)
	local before = M.Build(s2).net
	local b = lootSword()
	_G.IsPlayerSpell = nil
	local c = lootSword()
	check(a and b and c and a.deOn == false and b.deOn == true and c.deOn == false, "learning/unlearning affects later pickups only")
	check(b.route == "DE" and a.route == "Vendor" and c.route == "Vendor", "each pickup keeps its own route")
	_G.IsPlayerSpell = knows(true)
	local seen = M.Build(s2)
	_G.IsPlayerSpell = nil
	check(M.Build(s2).net == seen.net and seen.net ~= before, "later capability changes do not reprice recorded pickups")
	Auctionator.API.v1.GetAuctionPriceByItemID = byID
end

-- Reload: the recording run pauses at its last saved moment.
Panel.SetMode("mini")
LazyPharmDB.ui.panel.miniLayout = "rows" -- an older build's Rows choice
tick(10)
-- A lot recorded by an older build under its 5% AH cut, and that build's
-- custom 10% setting.
check(s2.state == "recording", "recording before the reload")
local oldVal = { ah = 1000, ahAge = 0, vend = 150, feeBps = 500, feeSource = "assumed", best = true, deOn = false, route = "AH", unit = 950, st = "ok" }
s2:In(4304, 1, "loot", { at = clock, val = oldVal })
-- An older raw-quote lot that never captured a fee: the old build valued it
-- with its saved 10% setting.
local rawVal = { ah = 1000, ahAge = 0, vend = 150 }
s2:In(4304, 1, "loot", { at = clock, val = rawVal })
local oldBuild = M.Env(s2)
oldBuild.legacyFeeBps = 1000
local rawBefore = ns.Report.LotValue(4304, link(4304), { val = rawVal }, M.ItemInfo(4304), "AH", oldBuild, true)
check(rawBefore == 900, "the old build valued the raw lot at 10% off")
local feeNetBefore = ns.Report.Build(s2, oldBuild).net
local feeLeatherBefore = ns.Report.Build(s2, oldBuild).byID[4304].contribution
fire("PLAYER_LOGOUT")
local saved = LazyPharmDB
LazyPharmDB.settings.feeBps, LazyPharmDB.settings.feeSource = 1000, "user"
local activeBefore = s2.active
clock = clock + 3600
fire("ADDON_LOADED", "LazyPharm")
fire("PLAYER_LOGIN")
local again = M.Current()
local S2 = LazyPharmDB.settings
check(S2.feeBps == nil and S2.feeSource == nil and S2.maxAgeDays == 3 and S2.legacyFeeBps == 1000 and S2.legacyFeeSource == "user",
	"reload: an old saved cut is retired, kept only for lots without their own")
check(ns.Report.LotValue(4304, link(4304), { val = rawVal }, M.ItemInfo(4304), "AH", M.Env(again), true) == rawBefore, "reload: the raw lot keeps 900")
local reloadQuote = Auctionator.API.v1.GetAuctionPriceByItemID
Auctionator.API.v1.GetAuctionPriceByItemID = function(_, id)
	return id == 4304 and 1000 or reloadQuote(_, id)
end
local nextPickup = M.AcquisitionValue(4304, link(4304))
Auctionator.API.v1.GetAuctionPriceByItemID = reloadQuote
check(nextPickup.feeBps == 0 and nextPickup.route == "AH" and nextPickup.unit == 1000, "reload: the next pickup uses the full 1000 quote, not 10% off")
local oldLot
for _, lot in ipairs(again.items[4304].lots) do
	oldLot = lot.val and lot.val.feeBps == 500 and lot or oldLot
end
check(oldLot and oldLot.val.unit == 950 and oldLot.val.feeSource == "assumed", "reload: the old lot keeps its recorded cut")
check(M.Build(again).net == feeNetBefore and M.Build(again).byID[4304].contribution == feeLeatherBefore, "reload: no automatic revaluation")
check(again.state == "paused" and again.pauseReason == "reload", "reload pauses")
check(again.active == activeBefore, "offline time excluded")
check(again.summary and again.summary.live and again.savedAt, "logout keeps a live estimate")
check(#again.events > 0 and again.events[#again.events].state == "paused", "reload pause logged")
check(saved == LazyPharmDB, "same saved table")
P = LazyPharmPanel
check(Panel.Mode() == "mini" and P._w <= 240 and P.mini:IsShown() and not P.std:IsShown(), "reload restores the Mini view")
check(LazyPharmDB.ui.panel.miniLayout == nil and select(2, miniLayout(P.mini.body)) == true, "reload: an old Rows save shows the side-by-side figures")
Panel.SetMode("standard")
check(P:IsShown() and P._point[1] == "TOPLEFT" and P._point[3] == "BOTTOMLEFT" and P._point[4] == 333 and P._point[5] == 444, "reload restores panel visibility and position")
check(not LazyPharmFrame:IsShown(), "reload does not open the report")
Panel.Refresh()
check(miniStatus() == "paused" and P.start.tip[1] == "Resume", "reloaded panel shows the paused run")
check(LazyPharmDB.settings.disenchant == nil, "retired Disenchant flag dropped on reload")
check(not M.AcquisitionValue(15001, link(15001)).deOn, "after reload the current character's spells decide, not an old flag")
do
	local prefs = { schema = 2, ui = { compact = true, section = "items", point = { "TOPLEFT", "TOPLEFT", 5, -5 }, keep = 1,
		panel = { shown = "yes", point = { "NOWHERE", "TOPLEFT", 1, 2 } } } }
	ns.Store.Normalize(prefs)
	local u = prefs.ui
	check(u.compact == nil and u.section == "items" and u.keep == 1 and u.point[3] == 5, "old compact preference dropped, other settings kept")
	check(u.panel.shown == false and u.panel.point == nil, "invalid panel preferences fall back to defaults")
	local fresh = ns.Store.Normalize({})
	check(fresh.ui.panel.shown == false and fresh.ui.panel.point == nil and fresh.ui.point == nil, "default panel hidden at default placement")
	local bad = ns.Store.Normalize({ ui = { point = { "TOPLEFT", "TOPLEFT", "x" }, panel = "bad" } })
	check(bad.ui.point == nil and type(bad.ui.panel) == "table", "unusable positions ignored")
end

-- Missing Auctionator: factual flows still work; vendor values stand in.
_G.Auctionator = nil
slash("resume")
chatLoot("You receive loot: " .. link(3385) .. ".")
setBag(3385, 10, 0, 1)
chatLoot("You receive loot: " .. link(14344) .. ".")
setBag(14344, 1, 3, 1)
fire("BAG_UPDATE_DELAYED")
local R3 = M.Build(again)
check(R3.byID[3385].gained == 1, "quantities without Auctionator")
check(R3.byID[3385].contribution == 100 and R3.byID[3385].basis == "Vendor" and R3.byID[3385].gap == "AH", "vendor value used, AH marked not evaluated")
check(R3.byID[14344].contribution == nil and not R3.complete, "no vendor value and no AH quote: incomplete, not zero")
Panel.Refresh()
check(P.hero.value:GetText():find("*", 1, true) and P.hero.sub:GetText():find("*", 1, true) and #P.hero.tip == 3 and P.hero.tip[1][2]:find("*", 1, true)
	and not rowsText(P.hero.tip):find("Prices", 1, true), "panel marks an incomplete estimate; price issues stay in the report")
do
	-- The vendor-valued potion shows its source; the unpriced shard none.
	local function rowOf(id)
		for i, e in ipairs(ns.Report.Acquired(R3)) do
			if e.itemID == id then
				return P.items[i], e
			end
		end
	end
	local potion, pe = rowOf(3385)
	local shard, se = rowOf(14344)
	check(potion and potion:IsShown() and rawget(potion, "source") == nil and rowsText(potion.tip):find("Source\tVendor", 1, true),
		"vendor-valued item: no source icon, Vendor on hover")
	check(shard and shard:IsShown() and rawget(shard, "source") == nil and se.value == nil and not rowsText(shard.tip):find("Source", 1, true)
		and plain(shard.amount:GetText()) == "?" and not shard.share:IsShown(), "unpriced item: no source icon, source guessed or fill")
	check(pe.row.acquiredRoutes.Vendor == 1, "potion source from its recorded pickup route")
end
UI.Show()
LazyPharmDB.ui.section = "overview"
UI.Refresh()

-- Price issues without Auctionator: the filtered Items view and Show all.
do
	-- Report rows of the window created at the latest login.
	local function shownRows()
		return rows_of(LazyPharmFrame)
	end
	local cov = R3.coverage
	check(#cov.issues >= 2, "price issues: distinct items counted")
	UI.ViewHistory(1)
	slash("")
	UI.OpenPriceIssues()
	check(visibleView() == "report" and UI.viewIndex == nil and UI.filter == "prices" and LazyPharmDB.ui.section == "items", "price issues open the current Items report filtered")
	local listed, showAll, whyPotion, whyShard = {}, nil, nil, nil
	for _, r in ipairs(shownRows()) do
		if r.data.row then
			listed[#listed + 1] = r.data.itemID
			if r.data.itemID == 3385 then
				whyPotion = r.sub:GetText()
			elseif r.data.itemID == 14344 then
				whyShard = r.sub:GetText()
			end
		elseif r.data.showAll then
			showAll = r
		end
	end
	check(#listed == #cov.issues and showAll, "only price issues listed, with Show all")
	check(whyPotion and whyPotion:find("Valued at Vendor") and whyPotion:find("vendor value available; AH price missing"), "fallback explained: " .. tostring(whyPotion))
	check(whyShard and whyShard:find("No usable value"), "unpriced explained: " .. tostring(whyShard))
	local events0 = #again.events
	-- The filter on a history report lists that run's recorded issues.
	UI.ViewHistory(1)
	local hist = M.Build(M.History()[1])
	local hn = 0
	for _, r in ipairs(shownRows()) do
		hn = hn + ((r.data.row and hist.coverage.why[r.data.itemID]) and 1 or 0)
		check(not r.data.row or hist.coverage.why[r.data.itemID], "history filter lists only that run's issues")
	end
	check(UI.filter == "prices" and hn == #hist.coverage.issues, "history filter derived from the recorded report")
	UI.viewIndex = nil
	UI.Refresh()
	for _, r in ipairs(shownRows()) do
		showAll = r.data.showAll and r or showAll
	end
	showAll._scripts.OnClick(showAll)
	local all = 0
	for _, r in ipairs(shownRows()) do
		all = all + (r.data.row and 1 or 0)
	end
	check(UI.filter == nil and all == #M.Build(again).rows and all > #listed, "Show all returns to every item")
	check(M.Current() == again and #again.events == events0, "filtering changes no recording state")
	-- Overview's coverage fact: its notes on hover, a click to the price issues.
	LazyPharmDB.ui.section = "overview"
	UI.Refresh()
	local covRow
	for _, r in ipairs(shownRows()) do
		if r.data.text == "Coverage" then
			covRow = r
		end
	end
	check(covRow and covRow.data.issues and plain(covRow.value:GetText()):find("notes?$") and tipOf(covRow):find("Unpriced items", 1, true),
		"overview coverage: notes on hover")
	covRow._scripts.OnLeave(covRow)
	covRow._scripts.OnClick(covRow)
	check(UI.filter == "prices" and LazyPharmDB.ui.section == "items" and UI.viewIndex == nil and #shownRows() == #M.Build(again).coverage.issues + 1,
		"overview coverage opens the price issues")
	UI.filter = nil
	-- Old sessions without timed facts show recent pace as unavailable.
	slash("")
	local saved = again.recent
	again.recent = nil
	Panel.Refresh()
	check(P.hero.tip[3][1] == "Last 10m" and plain(P.hero.tip[3][2]) == "n/a", "recent pace unavailable for old runs")
	again.recent = saved
	Panel.Refresh()
end

ladder("recording after reload: ")

-- Pause books a bag change still settling instead of rebasing it away.
do
	setBag(5000, 3, 0, 2)
	fire("BAG_UPDATE_DELAYED")
	local before = again.items[5000] and again.items[5000].inBy.unknown or 0
	Panel.Refresh()
	P.start._scripts.OnClick(P.start)
	check(again.state == "paused" and again.items[5000].inBy.unknown == before + 2, "settling gain booked at Pause")
	P.start._scripts.OnClick(P.start)
	check(again.state == "recording" and again.items[5000].paused == 0, "Resume rebases nothing twice")
end

slash("prune")
check(#M.History() == 1, "prune needs an explicit count")
slash("prune 0")
check(#M.History() == 0 and M.Current() == again, "explicit prune keeps the current run")

-- Receipts keep the AH quote captured at pickup.
slash("stop")
check(visibleView() == "report" and again.state == "stopped", "/lph stop shows the report in place of the panel")
slash("")
local liveQuote = 100
_G.Auctionator = { API = { v1 = {
	GetAuctionPriceByItemID = function(_, id)
		return id == 4304 and liveQuote or nil
	end,
	GetAuctionAgeByItemID = function()
		return 0
	end,
} } }
M.Start("Historical prices")
local hist = M.Current()
chatLoot("You receive loot: " .. link(4304) .. ".")
check(M.Build(hist).byID[4304].ahTotal == 100, "first pickup at 100")
liveQuote = 300
chatLoot("You receive loot: " .. link(4304) .. ".")
check(M.Build(hist).byID[4304].ahTotal == 400, "pickups sum 100 + 300")
-- Closing the bank right after a deposit keeps the transfer context.
tick(1)
setBag(4304, 0, 1, 1)
setBag(4304, 2, 2, 1)
fire("BAG_UPDATE_DELAYED")
fire("BANKFRAME_OPENED")
setBag(4304, 0, 2, 1)
fire("BANKFRAME_CLOSED")
tick(5)
check(hist.items[4304].outBy.bank == 2 and not hist.items[4304].outBy.unclassified, "quick deposit is a bank transfer")

-- A potion looted and drunk in the same bag update: confirmed by its spell.
_G.GetItemSpell = function(id)
	if id == 3385 then
		return "Restore Mana", 437
	end
end
tick(1)
local before = (hist.items[3385] and hist.items[3385].outBy.consumed) or 0
chatLoot("You receive loot: " .. link(3385) .. ".")
C_Container.UseContainerItem(0, 1)
fire("BAG_UPDATE_DELAYED") -- count unchanged: +1 looted, -1 drunk
check(((hist.items[3385].outBy.consumed) or 0) == before, "no use without evidence")
fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-pot", 437)
fire("BAG_UPDATE_DELAYED")
check(hist.items[3385].outBy.consumed == before + 1 and hist.items[3385].inBy.loot == nil and hist.items[3385].inBy.unknown == 1, "spell-confirmed use")
-- A failed use (no spell, no decrease) counts nothing.
C_Container.UseContainerItem(0, 1)
tick(10)
check(hist.items[3385].outBy.consumed == before + 1 and not hist.items[3385].outBy.unclassified, "failed use counts zero")

-- Another gatherer and a craft with optional profession APIs absent and no
-- AH quotes: quantities, vendor values and the reagent loss still count.
check(GetTradeSkillLine == nil and GetCraftDisplaySkillLine == nil, "profession APIs absent")
do
	local o0 = hist.items[2772]
	tick(1)
	fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-mine", 2575)
	lootSlots = { { id = 2772, qty = 3, guid = "GameObject-0-1-2-3-1735-1" }, { id = 3818, qty = 2, guid = "GameObject-0-1-2-3-1735-1" } }
	fire("LOOT_OPENED")
	chatLoot("You receive loot: " .. link(2772) .. "x3.")
	chatLoot("You receive loot: " .. link(3818) .. "x2.")
	fire("LOOT_CLOSED")
	setBag(2772, 3, 3, 2)
	setBag(3818, 2, 3, 3)
	fire("BAG_UPDATE_DELAYED")
	check(o0 == nil and hist.items[2772].inBy.mining == 3 and hist.items[3818].inBy.mining == 2, "mining yields counted")
	fire("TRADE_SKILL_SHOW")
	fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-brew", 3170)
	chatLoot("You create: " .. link(3385) .. ".")
	setBag(3818, 0, 3, 3)
	setBag(3385, 11, 0, 1)
	fire("BAG_UPDATE_DELAYED")
	tick(4)
	fire("TRADE_SKILL_CLOSE")
	check(hist.items[3385].inBy.crafting == 1 and hist.items[3818].outBy["craft-input"] == 2, "created item and reagent loss recorded")
	local R = M.Build(hist)
	check(R.byID[2772].contribution == 3 * 150 and R.byID[3818].contribution == 0, "gathered ore at vendor value; used herbs net to zero")
	check(R.byID[3385].routes.Vendor == 2, "potions valued at vendor without a quote")
	Panel.Refresh()
	local shown = {}
	for v = 0, P.itemBar:IsShown() and P.itemBar._max or 0 do
		P.itemBar:SetValue(v)
		for _, m in ipairs(P.items) do
			if m:IsShown() then
				shown[m.name:GetText()] = true
			end
		end
	end
	P.itemBar:SetValue(0)
	check(shown["Iron Ore"] and shown["Mana Potion"], "gathered and created items on the panel")
end

-- Session controls: Mini and Normal offer the same Start/Pause/Resume, Stop
-- and Clear icons with the same handlers and state; only the size differs.
local function lifecycle(mode)
	local F = UI.Format
	local V = mode == "mini" and "Mini" or "Normal"
	local function viewOf()
		return mode == "mini" and P.mini or P.std
	end
	local view, b = viewOf(), P.mini.body
	local size = mode == "mini" and 20 or 24
	local function click(btn)
		btn._scripts.OnClick(btn)
	end
	-- Independent expectations for the icon art (client textures; the pause bars
	-- and stop square are drawn on the square button).
	local SQUARE_UP, SQUARE_OFF = "Interface\\Buttons\\UI-SquareButton-Up", "Interface\\Buttons\\UI-SquareButton-Disabled"
	local PLAY_UP = "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up"
	-- An icon reads as disabled: not enabled, grey overlay art, disabled base.
	local function looks(btn, on)
		for _, t in ipairs(btn._textures) do
			local v = t._vertex or {}
			local grey = v[1] == 0.5 and v[2] == 0.5 and v[3] == 0.5 and t._desaturated == true
			if on == grey then
				return false
			end
		end
		return btn:IsEnabled() == on and btn._disabledTex == SQUARE_OFF
	end
	-- What the controls offer, identically in both views: primary action, Stop
	-- enabled, Clear enabled, and the same hover labels.
	local function offers(label, stopOn, clearOn, msg)
		local pausing = label == "Pause"
		local ok = true
		for _, v in ipairs({ P.mini, P.std }) do
			local art = v.start._normalTex == (pausing and SQUARE_UP or PLAY_UP)
			local bars = 0
			for _, t in ipairs(v.start._textures) do
				if t._shown then
					bars = bars + 1
				end
			end
			ok = ok and art and bars == (pausing and 2 or 0) and hintText(v.start) == label and v.start:IsEnabled()
				and looks(v.stop, stopOn) and looks(v.clear, clearOn) and hintText(v.stop) == "Stop" and hintText(v.clear) == "Clear"
				and table.concat(v.clear.tip, " ") == table.concat(P.mini.clear.tip, " ") and table.concat(v.stop.tip, " ") == table.concat(P.mini.stop.tip, " ")
		end
		check(ok, V .. ": " .. msg)
	end
	slash("")
	Panel.SetMode(mode)
	local point = ns.Copy(LazyPharmDB.ui.panel.point)
	local function stillView(msg)
		local pp = LazyPharmDB.ui.panel.point
		check(visibleView() == mode and LazyPharmDB.ui.panel.shown and (pp == point or (pp[3] == point[3] and pp[4] == point[4])), V .. " " .. msg .. ": view stays, anchor kept")
	end

	-- Layout: three icons in a row at the bottom, inside the frame, highlighted
	-- like the header's + and gear, with no text.
	local buttons = { view.start, view.stop, view.clear }
	local bodyBottom = mode == "mini" and (b._point[5] - b._h) or listBottom()
	for i, btn in ipairs(buttons) do
		local x, y = btn._point[4], btn._point[5]
		check(btn._point[1] == "BOTTOMLEFT" and x >= 8 and x + btn._w <= P._w - 8 and y >= 8, V .. " control inside the frame: " .. i)
		check(-(P._h - y - btn._h) <= bodyBottom, V .. " control below the body: " .. i)
		check(i == 1 or buttons[i - 1]._point[4] + buttons[i - 1]._w < x, V .. " controls do not overlap: " .. i)
		check(btn._parent == view and btn._scripts.OnEnter, V .. " control hovers and hides with its view: " .. i)
		check(rawget(btn, "_template") == nil and btn._text == "" and btn._w == size and btn._h == size,
			V .. " control is an untemplated icon with no label: " .. i)
		check(btn._highlightTex == P.expand._highlightTex and btn._highlightTex == "Interface\\Buttons\\ButtonHilight-Square" and btn._highlightMode == "ADD",
			V .. " control highlights like +: " .. i)
		check(btn._motionWhileDisabled == true, "disabled " .. V .. " control still hovers: " .. i)
	end
	check(P.mini.start._w < P.std.start._w and P.mini.start._scripts.OnClick == P.std.start._scripts.OnClick
		and P.mini.stop._scripts.OnClick == P.std.stop._scripts.OnClick and P.mini.clear._scripts.OnClick == P.std.clear._scripts.OnClick,
		"Mini icons smaller than Normal's, same handlers")
	local square = view.stop._textures[1]
	check(view.stop._normalTex == SQUARE_UP and #view.stop._textures == 1 and square._colorTex and square._w == square._h,
		V .. " Stop is a square on the square button")
	local reset = view.clear._textures[1]
	check(view.clear._normalTex == SQUARE_UP and #view.clear._textures == 1 and reset._tex == "Interface\\Buttons\\UI-RefreshButton"
		and rawget(reset, "_colorTex") == nil, V .. " Clear shows the client's refresh arrows, distinct from the Stop square")
	for _, t in ipairs(view.start._textures) do
		check(t._colorTex and t._w < t._h, V .. " pause bars are tall bars")
	end

	-- Recording: Pause and Resume, nothing else changes.
	local cur = M.Current()
	offers("Pause", true, true, "recording offers Pause, Stop and Clear")
	click(view.start)
	check(cur.state == "paused" and M.Current() == cur, V .. " Pause")
	offers("Resume", true, true, "paused offers Resume")
	click(view.start)
	check(cur.state == "recording" and M.Current() == cur, V .. " Resume")
	stillView("pause and resume")

	-- Clear while recording: a settling gain counted once, the run stopped and
	-- saved, an open history view kept on its run.
	UI.ViewHistory(1)
	local viewed, nhist = M.History()[1], #M.History()
	-- Bag 1 slot 5 holds the run's leather: +2 while recording, +3 after Clear.
	local base = mode == "mini" and 0 or 5
	setBag(4304, base + 2, 1, 5)
	fire("BAG_UPDATE_DELAYED")
	local before = cur.items[4304] and cur.items[4304].inBy.unknown or 0
	check(table.concat(view.clear.tip, " "):find("Save the session to history and return to Idle", 1, true), V .. " Clear explains itself")
	click(view.clear)
	check(M.Current() == nil and cur.state == "stopped" and cur.snapshot and cur.summary and M.History()[1] == cur and #M.History() == nhist + 1,
		V .. " Clear from Recording stops and saves the run")
	check(cur.items[4304].inBy.unknown == before + 2, V .. " settling gain counted at Clear")
	check(M.History()[UI.viewIndex] == viewed, V .. " open history view stays on its run")
	stillView("Clear")
	if mode == "mini" then
		check(miniStatus() == "idle" and P.state:GetText() == "" and b.value:GetText():find("No session") and not b.value:GetText():find("/h", 1, true), "cleared Mini is idle, no invented earnings")
	else
		check(miniStatus() == "idle" and P.state:GetText() == "" and plain(P.hero.value:GetText()) == "No session" and not P.hero.rateLabel:IsShown(),
			"cleared Normal is idle, no invented earnings")
	end
	offers("Start", false, false, "idle offers Start only")
	-- Disabled or repeated actions change nothing.
	local events0 = #cur.events
	click(view.clear)
	click(view.stop)
	check(M.Current() == nil and #M.History() == nhist + 1 and #cur.events == events0, V .. " repeated Clear and Stop do nothing")
	-- Nothing records until Start.
	setBag(4304, base + 5, 1, 5)
	fire("BAG_UPDATE_DELAYED")
	tick(10)
	chatLoot("You receive loot: " .. link(4304) .. ".")
	check(M.Current() == nil and cur.items[4304].inBy.unknown == before + 2 and #cur.events == events0, V .. " nothing records after Clear")

	-- Start from idle: a distinct run with a clean baseline.
	click(view.start)
	local s3 = M.Current()
	check(s3 and s3 ~= cur and s3.state == "recording" and #M.History() == nhist + 1
		and s3.items[4304].opening == base + 5 and not next(s3.items[4304].inBy) and M.Build(s3).net == 0, V .. " Start after Clear: a new run, clean baseline")
	offers("Pause", true, true, "new run offers Pause, Stop and Clear")
	stillView("Start")

	-- Clear while paused.
	click(view.start)
	check(s3.state == "paused", V .. " paused before Clear")
	click(view.clear)
	check(M.Current() == nil and s3.state == "stopped" and M.History()[1] == s3 and #M.History() == nhist + 2, V .. " Clear from Paused")
	check(M.History()[UI.viewIndex] == viewed, V .. " history view still on its run")

	-- Stop keeps the final figures; Clear then keeps them frozen.
	click(view.start)
	local s4 = M.Current()
	chatLoot("You receive loot: " .. link(4304) .. ".")
	tick(30)
	click(view.stop)
	check(s4.state == "stopped" and M.Current() == s4 and miniStatus() == "stopped", V .. " Stop freezes the run")
	stillView("Stop")
	local R = M.Build(s4)
	if mode == "mini" then
		local rmark = R.complete and "" or "*"
		check(plain(b.value:GetText()) == miniAmount(R.netPerHour) .. rmark and plain(b.sub:GetText()) == miniAmount(R.net, true) .. rmark,
			"stopped Mini keeps the final figures")
	else
		local rmark = R.complete and "" or "*"
		check(plain(P.hero.value:GetText()) == miniAmount(R.netPerHour) .. rmark and plain(P.hero.sub:GetText()) == miniAmount(R.net, true) .. rmark
			and P.hero.tip[1][2]:find(F.goldRate(R.netPerHour), 1, true) == 1, "stopped Normal keeps the final figures")
	end
	offers("Start", false, true, "stopped offers Start and Clear")
	local snap, sum, net = s4.snapshot, s4.summary, R.net
	click(view.stop)
	check(s4.snapshot == snap and #M.History() == nhist + 2, V .. " Stop again does nothing")
	click(view.clear)
	check(M.Current() == nil and M.History()[1] == s4 and s4.snapshot == snap and s4.summary == sum and M.Build(s4).net == net
		and #M.History() == nhist + 3, V .. " Clear of a stopped run keeps its frozen values")
	check(M.History()[UI.viewIndex] == viewed, V .. " history view still on its run after three saves")
	UI.viewIndex = nil

	-- Reload after Clear: idle, history kept, the view restored.
	fire("PLAYER_LOGOUT")
	fire("ADDON_LOADED", "LazyPharm")
	fire("PLAYER_LOGIN")
	P = LazyPharmPanel
	view = viewOf()
	check(M.Current() == nil and #M.History() == nhist + 3 and M.History()[1] == s4, V .. " reload after Clear: idle, history kept")
	check(visibleView() == mode and miniStatus() == "idle", V .. " reload after Clear restores the idle view")
	offers("Start", false, false, "reloaded idle offers Start only")
	-- An uncleared recording run comes back paused.
	click(view.start)
	local s5 = M.Current()
	tick(5)
	fire("PLAYER_LOGOUT")
	fire("ADDON_LOADED", "LazyPharm")
	fire("PLAYER_LOGIN")
	P = LazyPharmPanel
	view = viewOf()
	check(M.Current() and M.Current().state == "paused" and M.Current().startedAt == s5.startedAt and #M.History() == nhist + 3, V .. " reload keeps an uncleared run, paused")
	offers("Resume", true, true, "reloaded paused offers Resume, Stop and Clear")
	check(mode ~= "mini" or (miniStatus() == "paused" and P.status.parts.recording[1]:GetAlpha() == 1), "reloaded paused Mini shows pause bars")
	click(view.start)
	check(M.Current().state == "recording", V .. " Resume after reload")
end
lifecycle("mini")
lifecycle("standard")

-- Pace trend arrow, its window button and the graph drawer.
do
	-- An owner's hover as text, a double line's two sides joined by " | ",
	-- and its lines.
	local function tipLines(owner)
		owner._scripts.OnEnter(owner)
		check(GameTooltip:IsOwned(owner), "pace: hover owned by what is hovered")
		local out = {}
		for i, l in ipairs(GameTooltip._tipLines) do
			out[i] = l[2] and (l[1] .. " | " .. l[2]) or l[1]
		end
		return table.concat(out, "\n"), GameTooltip._tipLines
	end
	local function click(b)
		b._scripts.OnClick(b)
	end
	-- The pace hover stays a few aligned facts: no totals, equations or prose.
	local function terse(tip)
		for _, w in ipairs({ "Not the session", "forecast", "Coverage", "=", "priced.", "average", "rare drop", "Last ", "has " }) do
			if tip:find(w, 1, true) then
				return false
			end
		end
		return true
	end
	-- Report rows still shown (the fake reload leaves the row pool on the
	-- first window's content).
	-- The shown Overview row labelled `label`.
	local function overviewValue(label)
		for _, w in ipairs(rows_of(LazyPharmFrame)) do
			if w.data.text == label then
				return w
			end
		end
	end
	slash("")
	Panel.SetMode("standard")
	if M.Current() then
		M.Clear()
	end
	M.Start()
	local s = M.Current()
	local panel = LazyPharmDB.ui.panel
	check(panel.window == 300 and panel.graph == false, "pace: 5m window, graph closed by default")
	Panel.Refresh()
	check(P._h == 202 and P.std.window.text:GetText() == "5m" and plain(P.std.trend.text:GetText()) == "..." and not P.std.trend.flat:IsShown()
		and not P.std.trend.arrow:IsShown(), "pace: Normal footer shows 5m, the trend pending")
	do
		local tip, l = tipLines(P.std.trend)
		check(#l == 2 and l[1][1] == "Pace (5m)" and plain(l[1][2]) == "..." and plain(l[2][1]) == "Needs two 5m windows" and not l[2][2]
			and noWarming(tip) and terse(tip), "pace: pending trend hover: dots and its requirement, two lines")
		local t1, d1 = P.std.trend.text:GetText(), l[1][2]
		tick(1)
		check(P.std.trend.text:GetText() ~= t1 and plain(P.std.trend.text:GetText()) == "...", "pace: pending trend dots follow the tick")
		check(GameTooltip:IsOwned(P.std.trend) and #GameTooltip._tipLines == 2 and GameTooltip._tipLines[1][2] ~= d1 and plain(GameTooltip._tipLines[1][2]) == "...",
			"pace: an open pending trend hover follows the tick")
		P.std.trend._scripts.OnLeave(P.std.trend)
	end
	-- Footer: session icons, trend, window and graph buttons in one row inside
	-- the frame, clear of the corner grip.
	for _, mode in ipairs({ "mini", "standard" }) do
		Panel.SetMode(mode)
		local v = mode == "mini" and P.mini or P.std
		local width = mode == "mini" and 232 or 300
		local row = { v.start, v.stop, v.clear, v.trend, v.window, v.graphButton }
		for i, b in ipairs(row) do
			check(b._point[1] == "BOTTOMLEFT" and b._point[4] >= 8 and b._point[4] + b._w <= width - 8 and b._point[5] == 8, "pace: footer control inside the frame " .. i)
			check(i == 1 or row[i - 1]._point[4] + row[i - 1]._w <= b._point[4], "pace: footer controls do not overlap " .. i)
			check(b._parent == v and b._scripts.OnEnter, "pace: footer control hovers with its view " .. i)
		end
		check(v.graphButton._point[4] + v.graphButton._w <= width - P.grip._w - 3, "pace: footer clear of the grip")
	end
	-- Mini's trend gives up a few units to the grip.
	check(P.std.trend.arrow._w <= 12 and P.std.trend.text._w >= 100 and P.mini.trend.text._w >= 64, "pace: room for the change")
	-- Graph with nothing covered yet: uncovered, no line.
	click(P.std.graphButton)
	local G = P.graph
	check(panel.graph == true and P._h == 352 and G:IsShown() and G._parent == P.std, "pace: graph drawer opens below Normal")
	check(G._point[5] - G._h >= -(352 - 32) and G._point[5] <= -(202 - 32) + 0, "pace: drawer between the body and the control row")
	local lines0 = 0
	for _, l in ipairs(rawget(G.plot, "_lines") or {}) do
		lines0 = lines0 + (l:IsShown() and 1 or 0)
	end
	check(lines0 == 0 and G.missing:IsShown() and G.missing._w == G.pw, "pace: nothing covered yet, nothing drawn")
	check(G.note:GetText() ~= "" and G.yHi:GetText() ~= "" and graphLabelsFit(G) == nil, "pace: pending note below the scale: " .. tostring(graphLabelsFit(G)))
	check(plain(G.title:GetText()) == "Rolling 5m net/h, last 10m", "pace: title names the window and span only")
	do
		local h1 = G.hits[#G.hits]
		local htip, hl = tipLines(h1)
		local before = hl[1][2]
		check(hl[1][1] == "5m now" and plain(before) == "..." and noWarming(htip), "pace: graph hover before a full window: pending dots")
		tick(1)
		check(GameTooltip:IsOwned(h1) and GameTooltip._tipLines[1][2] ~= before and plain(GameTooltip._tipLines[1][2]) == "...",
			"pace: an open pending graph hover follows the tick")
		h1._scripts.OnLeave(h1)
	end
	check(#G.hits == ns.Report.BUCKETS, "pace: one hover region per bucket")
	for j, h in ipairs(G.hits) do
		check(h._point[4] >= 0 and h._point[4] + h._w <= G.pw + 1e-6 and (j == 1 or G.hits[j - 1]._point[4] + G.hits[j - 1]._w <= h._point[4] + 1e-6), "pace: hover regions inside the plot, not overlapping " .. j)
	end
	-- Flows: 1g at 60s, 3g at 130s (1m windows).
	click(P.std.window)
	click(P.std.window)
	check(panel.window == 60 and P.std.window.text:GetText() == "1m", "pace: 5m -> 10m -> 1m")
	tick(60)
	s:Money(10000, "loot", time())
	tick(70)
	Panel.Refresh()
	local t = P.std.trend
	check(t.arrow:IsShown() and t.arrow._tex == "Interface\\Buttons\\Arrow-Down-Up" and t.text:GetText():find("-60", 1, true), "pace: slower minute: red down arrow with -60g/h")
	-- The hover: both windows' exact rates and the signed change, three rows.
	local function paceRows(tone, label)
		local tr = ns.Report.Trend(M.Build(s), 60)
		local tip, l = tipLines(t)
		check(#l == 3 and l[1][1] == "Previous 1m" and l[1][2] == UI.Format.goldRate(tr.prev.perHour) and l[2][1] == "Current 1m"
			and l[2][2] == UI.Format.goldRate(tr.cur.perHour) and l[3][1] == "Change" and l[3][2] == ns.Money.Colorize(UI.Format.goldRate(tr.delta), tone)
			and terse(tip), "pace: " .. label .. " hover: previous, current and the change, exact: " .. tip)
		t._scripts.OnLeave(t)
		return tr
	end
	local down = paceRows("loss", "down")
	check(not t.flat:IsShown() and down.prev.perHour == 600000 and down.cur.perHour == 0 and down.delta == -600000, "pace: down figures are the windows' own")
	s:Money(30000, "loot", time())
	Panel.Refresh()
	check(t.arrow._tex == "Interface\\Buttons\\Arrow-Up-Up" and t.arrow._vertex[2] > t.arrow._vertex[1] and t.text:GetText():find("+120", 1, true), "pace: faster minute: green up arrow with +120g/h")
	paceRows("gain", "up")
	-- Line, markers and hover breakdown.
	local shown, finite = 0, true
	for _, l in ipairs(rawget(G.plot, "_lines") or {}) do
		if l:IsShown() then
			shown = shown + 1
			for _, p in ipairs({ l._start, l._end }) do
				finite = finite and p[3] >= -1e-6 and p[3] <= G.pw + 1e-6 and p[4] >= -1e-6 and p[4] <= G.ph + 1e-6
			end
		end
	end
	check(shown > 0 and shown <= ns.Report.SAMPLES - 1 and finite, "pace: line drawn inside the plot: " .. shown)
	check(G.prev:IsShown() and G.zero:IsShown() and G.yHi:GetText() ~= "" and G.missing._w < G.pw / 2, "pace: zero line, previous-window line and scale; only the uncovered start shaded")
	check(graphLabelsFit(G) == nil and G.pw == P._w - 20, "pace: scale and previous-window label inside the full-width plot: " .. tostring(graphLabelsFit(G)))
	local last = G.hits[#G.hits]
	check(G.up[#G.up]:IsShown(), "pace: gain marker in the latest bucket")
	local R = M.Build(s)
	local tl = ns.Report.Timeline(R, 60)
	local F, Money = UI.Format, ns.Money
	local lines
	tip, lines = tipLines(last)
	-- Normal's hover is Mini's snapshot: the window's rate, then item rows.
	-- Cash counts in the rate without a row; what aged out is not a loss.
	check(lines[1][1] == "1m now" and lines[1][2] == F.goldRate(tl.buckets[#tl.buckets].rate) and lines[2][1] == "No item flow" and #lines == 2,
		"pace: Normal hover: the endpoint's exact rate; cash in and aged out add no rows: " .. tip)
	check(not tip:find("Cash", 1, true) and not tip:find("Aged", 1, true) and not tip:find("Value in", 1, true) and not tip:find("Looted", 1, true),
		"pace: Normal hover: no aged-out, value-in or cue sections")
	check(tl.points[#tl.points].rate == ns.Report.Trend(R, 60).cur.perHour, "pace: graph ends at the arrow's current rate")
	-- Item rows over a set window: signed units, captured coins, known zero,
	-- unknown, the eight-group bound; a live update redraws the owned hover.
	do
		local R2 = M.Build(s)
		local T, W = ns.Report.Timeline(R2, 60).to, 60
		local realBuild = M.Build
		M.Build = function()
			return R2
		end
		R2.byID[2589], R2.byID[3385] = { name = "Linen Cloth" }, { name = "Lesser Mana Potion" }
		local function set(flows)
			R2.flows, R2.itemFlows = flows, nil
			Panel.Refresh()
		end
		local function row(rows, text)
			for _, l in ipairs(rows) do
				if l[2] and l[1]:find(text, 1, true) then
					return l
				end
			end
		end
		local coins = function(v)
			local r = Money.Round(v)
			return Money.Colorize(Money.Format(v, { sign = true }), r > 0 and "gain" or r < 0 and "loss" or "neutral")
		end
		set({
			{ t = T - W - 5, id = 4304, q = 9, v = 9000, src = "skinning" }, -- aged out: no row, no loss
			{ t = T - 30, id = 2589, q = 20, v = 20000, src = "ah-purchase" },
			{ t = T - 30, cash = true, v = -20000, why = "ah-purchase" },
			{ t = T - 20, id = 3385, q = -1, v = -300, why = "consumed" },
			{ t = T - 10, id = 2770, q = 3, v = 0, src = "loot" },
			{ t = T - 5, id = 777777, q = 1, src = "loot", uk = "777777:p" },
		})
		tip, lines = tipLines(last)
		local l = row(lines, "Linen Cloth")
		check(l and l[1] == "|Ticon:2589:14:14:0:0|t Linen Cloth " .. Money.Colorize("+20", "gain") and l[2] == coins(20000), "Normal hover: item, signed units, captured gold")
		l = row(lines, "Lesser Mana Potion")
		check(l and l[1]:sub(-#Money.Colorize("-1", "loss")) == Money.Colorize("-1", "loss") and l[2] == coins(-300), "Normal hover: a removal, negative")
		check(row(lines, "item:2770")[2] == coins(0) and row(lines, "item:777777")[2] == Money.Colorize("?", "unknown"), "Normal hover: a known zero and an unknown value kept apart")
		check(#lines == 5 and not row(lines, "Thick Leather") and not tip:find("Cash", 1, true), "Normal hover: aged-out pickup and cash leg take no row: " .. tip)
		set({ { t = T - 1, id = 3385, q = -2, v = -600, why = "consumed" } })
		check(GameTooltip:IsOwned(last) and #GameTooltip._tipLines == 2 and GameTooltip._tipLines[2][2] == coins(-600), "Normal hover: an open hover follows the live update")
		local many = {}
		for i = 1, 10 do
			many[i] = { t = T - i, id = 60000 + i, q = i, v = i * 100, src = "loot" }
		end
		set(many)
		check(GameTooltip._tipLines[#GameTooltip._tipLines][1] == "2 more" and #GameTooltip._tipLines == 10, "Normal hover: eight groups and an exact remainder")
		-- Owner-aware clearing: another widget's tooltip survives the graph closing.
		local other = P.std.window
		other._scripts.OnEnter(other)
		Panel.SetGraph(false)
		check(GameTooltip:IsOwned(other) and GameTooltip:IsShown(), "hover: closing the graph leaves another owner's hover")
		other._scripts.OnLeave(other)
		Panel.SetGraph(true)
		last._scripts.OnEnter(last)
		Panel.SetGraph(false)
		check(not GameTooltip:IsOwned(last) and not GameTooltip:IsShown(), "hover: closing the graph hides its hover")
		Panel.SetGraph(true)
		last._scripts.OnEnter(last)
		last._scripts.OnLeave(last)
		check(not GameTooltip:IsShown(), "hover: leaving hides it")
		M.Build = realBuild
		Panel.Refresh()
	end
	-- An unpriced pickup: partial, no direction, shaded and not bridged.
	local events = #s.events
	s:In(99999, 1, "loot", { at = time() })
	Panel.Refresh()
	check(t.text:GetText():find("partial") and not t.arrow:IsShown() and t.flat:IsShown(), "pace: unpriced flow: partial, no arrow")
	do
		local tr = ns.Report.Trend(M.Build(s), 60)
		local tip, l = tipLines(t)
		local star = ns.Money.Colorize("*", "risk")
		check(#l == 4 and l[1][1] == "Previous 1m" and l[1][2] == UI.Format.goldRate(tr.prev.perHour) and l[2][1] == "Current 1m"
			and l[2][2] == UI.Format.goldRate(tr.cur.perHour) .. star and plain(l[3][2]) == "Partial" and plain(l[4][1]) == "Prices"
			and plain(l[4][2]) == "1 unpriced" and terse(tip), "pace: partial hover: known subtotals, * on the unpriced window, one price row: " .. tip)
		t._scripts.OnLeave(t)
	end
	check(G.shade[#G.shade]:IsShown(), "pace: partial bucket shaded")
	check(graphLabelsFit(G) == nil, "pace: partial graph labels fit: " .. tostring(graphLabelsFit(G)))
	-- Scale labels for all-zero, losing, mixed-sign and missing timelines at
	-- the minimum width: inside the plot, clear of each other and the note.
	do
		local realTimeline = ns.Report.Timeline
		local function fake(rates, prev, missing)
			local tl = { window = 300, from = 0, to = 600, points = {}, buckets = {}, prev = prev }
			for k, r in ipairs(rates) do
				tl.points[k] = { t = (k - 1) * 600 / (#rates - 1), rate = not (missing and k <= missing) and r or nil }
			end
			for j = 1, ns.Report.BUCKETS do
				tl.buckets[j] = { from = (j - 1) * 50, to = j * 50, gain = 0, loss = 0, rate = 0 }
			end
			return tl
		end
		local cases = {
			{ "all zero", fake({ 0, 0, 0, 0 }) },
			{ "losing", fake({ -50000, -20000, -90000, -1000 }, -40000) },
			{ "mixed", fake({ -3000, 900000, -2000, 400000 }, 10000) },
			{ "mostly losing", fake({ -900000, 1000, -400000, -800000 }, -1000) },
			{ "pending", fake({ 0, 0, 0, 50000, 60000 }, nil, 3) },
			{ "unavailable", { window = 300, from = 0, to = 600, points = {}, buckets = {}, unavailable = "recorded before recent pace tracking" } },
		}
		for _, c in ipairs(cases) do
			ns.Report.Timeline = function()
				return c[2]
			end
			Panel.Refresh()
			local why = graphLabelsFit(G)
			check(why == nil and P._w == 300 and G.pw == 280, "pace labels " .. c[1] .. ": " .. tostring(why))
		end
		check(G.yHi:GetText() == "" and G.note:GetText():find("Unavailable", 1, true) and G.note._point[5] == -4, "pace labels: unavailable note in the scale's place")
		ns.Report.Timeline = realTimeline
		Panel.Refresh()
	end
	-- Display actions change nothing.
	events = #s.events
	local active = s.active
	click(P.std.window)
	click(P.std.graphButton)
	click(P.std.graphButton)
	Panel.SetMode("mini")
	check(P._h == 100 and not G:IsShown() and P.mini.window.text:GetText() == "5m", "pace: Mini keeps its size and shares the window")
	check(P.mini.trend.text:GetText() ~= "" and not P.mini.trend.text:IsTruncated(), "pace: Mini trend fits")
	do
		local tip, l = tipLines(P.mini.trend)
		local want = UI.Format.trend(M.Build(s), 300).tip
		local same = #l == #want
		for i, r in ipairs(want) do
			same = same and (type(r) == "table" and l[i][1] == r[1] and l[i][2] == r[2] or l[i][1] == r)
		end
		check(same and #l <= 4 and l[1][1]:find("5m", 1, true) and terse(tip), "pace: Mini's trend hover is the same short form, 5m window: " .. tip)
		P.mini.trend._scripts.OnLeave(P.mini.trend)
	end
	-- Mini's chart button: its own compact graph, below its body, in Mini.
	check(panel.miniGraph == false and hintText(P.mini.graphButton) == "Show graph", "pace: Mini graph closed by default")
	check(panel.graph == true, "pace: Normal's graph left open")
	click(P.mini.graphButton)
	local MG = P.mini.graph
	check(Panel.Mode() == "mini" and visibleView() == "mini" and panel.miniGraph == true and panel.graph == true and P._w == 232 and P._h == 180
		and MG:IsShown() and MG._parent == P.mini and MG ~= G and not G:IsShown() and hintText(P.mini.graphButton) == "Hide graph",
		"pace: Mini chart opens Mini's own 80-unit graph, Normal's untouched")
	check(panel.mini.w == 232 and panel.mini.h == 100 and P._bounds[2] == 180, "pace: Mini's saved body size kept; the graph adds its fixed height")
	local mb = P.mini.body
	check(mb._point[5] - mb._h >= MG._point[5] and MG._point[5] == -(100 - 32) and MG._point[5] - MG._h >= -(180 - 32) and MG._point[4] == 8 and MG._w == 216 and MG._h == 76,
		"pace: Mini graph between the metric body and the control row, Mini's width")
	check(rawget(MG, "title") == nil and rawget(MG, "yHi") == nil and rawget(MG, "prevLabel") == nil and MG.xLeft:GetText() == "-10m" and MG.xRight:GetText() == "Now"
		and MG.zero:IsShown(), "pace: Mini graph: time endpoints and the zero line only")
	check(#MG.hits == ns.Report.BUCKETS and MG.ph >= 50 and MG.pw == 216, "pace: Mini graph keeps one hover region per bucket")
	for j, h in ipairs(MG.hits) do
		check(h._point[4] >= 0 and h._point[4] + h._w <= MG.pw + 1e-6 and h._w >= 16 and h._h == MG.ph and h.chart == MG,
			"pace: Mini hover regions inside its plot, owned by it " .. j)
	end
	for _, c in ipairs({ P.mini.start, P.mini.trend, P.mini.window, P.mini.graphButton }) do
		check(c._point[5] == 8 and c._point[5] + c._h <= 180 + MG._point[5] - MG._h, "pace: Mini controls below its graph")
	end
	-- The same timeline as Normal's graph: endpoints and hovers.
	do
		local R2 = M.Build(s)
		local tl2 = ns.Report.Timeline(R2, 300)
		local mtl = MG.shows.tl
		check(mtl.to == tl2.to and mtl.points[#mtl.points].rate == tl2.points[#tl2.points].rate and #mtl.points == #tl2.points,
			"pace: Mini graph shows the same timeline as the report")
		local mtip, mlines = tipLines(MG.hits[#MG.hits])
		local lastB = MG.shows.tl.buckets[#MG.shows.tl.buckets]
		check(mlines[1][1] == "5m now" and mlines[1][2] == F.goldRate(lastB.rate, MG.shows.R) and noWarming(mtip), "pace: Mini graph hover gives the endpoint's exact rate")
		-- Mini's hover: the hovered point's window, then signed item units and
		-- their captured total.
		do
			local R3 = M.Build(s)
			local tl3 = ns.Report.Timeline(R3, 300)
			local T, W = tl3.to, 300
			for _, b in ipairs(tl3.buckets) do
				b.ratePartial = nil -- the unpriced pickup above; set below where tested
			end
			local realBuild, builds = M.Build, 0
			M.Build = function()
				builds = builds + 1
				return R3
			end
			R3.byID[4304], R3.byID[3385], R3.byID[2589], R3.byID[5000] = { name = "Thick Leather" }, { name = "Mana Potion" }, { name = "Linen Cloth" }, { name = "Trash" }
			R3.byID[888888] = { name = "An Extraordinarily Long Item Name of the Ages" }
			local function set(flows)
				R3.flows, R3.itemFlows = flows, nil
				Panel.Refresh()
			end
			local hit = MG.hits[#MG.hits]
			local function row(lines, text)
				for _, l in ipairs(lines) do
					if l[2] and l[1]:find(text, 1, true) then
						return l
					end
				end
			end
			local plus = function(n)
				return Money.Colorize("+" .. n, "gain")
			end
			local minus = function(n)
				return Money.Colorize("-" .. n, "loss")
			end
			local coins = function(v)
				local r = Money.Round(v)
				return Money.Colorize(Money.Format(v, { sign = true }), r > 0 and "gain" or r < 0 and "loss" or "neutral")
			end
			local star, unknown = Money.Colorize("*", "risk"), Money.Colorize("?", "unknown")
			set({
				{ t = T - W - 10, id = 4304, q = 50, v = 10 ^ 9, src = "loot" }, -- aged out: no row
				{ t = T - W, id = 4304, q = 2, v = 1900, src = "skinning" }, -- lower bound
				{ t = T - 250, id = 4304, q = 1, v = 950, src = "loot" }, -- before the bucket, in W
				{ t = T - 200, id = 2589, q = 20, v = 20000, src = "ah-purchase" },
				{ t = T - 200, cash = true, v = -20000, why = "ah-purchase" },
				{ t = T - 100, id = 4304, q = -1, v = -950, why = "consumed" },
				{ t = T - 50, id = 3385, q = -1, v = -300, why = "consumed" },
				{ t = T - 40, id = 5000, q = -4, v = -600.4, why = "vendor-sale" }, -- an estimate, rounded on display
				{ t = T - 40, cash = true, v = 600, why = "vendor-sale" },
				{ t = T - 30, id = 777777, q = 1, src = "loot", uk = "777777:p" },
				{ t = T - 20, id = 888888, q = 1, v = 100, src = "loot" },
				{ t = T - 15, id = 888888, q = 2, src = "loot", uk = "888888:p" }, -- partly priced
				{ t = T - 10, id = 2770, q = 3, v = 0, src = "loot" }, -- a known zero
				{ t = T, id = 3385, q = 0, v = 0, why = "consumed" }, -- a zero correction
			})
			builds = 0
			local tip, lines = tipLines(hit)
			check(builds == 0, "Mini hover: no report build")
			check(lines[1][1] == "5m now" and lines[1][2] == F.goldRate(tl3.buckets[#tl3.buckets].rate, R3), "Mini hover: endpoint and window, exact rate once")
			local l = row(lines, "Thick Leather")
			check(l and l[1] == "|Ticon:4304:14:14:0:0|t Thick Leather " .. plus(3) and l[2] == coins(2850)
				and plain(l[2]) == "+28 |TInterface\\MoneyFrame\\UI-SilverIcon:12:12:0:0|t 50 |TInterface\\MoneyFrame\\UI-CopperIcon:12:12:0:0|t",
				"Mini hover: icon, name and signed units, then the window's captured total in coins; aged pickups not counted")
			l = row(lines, "Linen Cloth")
			check(l[1]:sub(-#plus(20)) == plus(20) and l[2] == coins(20000) and plain(l[2]) == "+2 " .. Money.GOLD_ICON,
				"Mini hover: a total, not a unit price")
			local leather, signed = {}, true
			for i, x in ipairs(lines) do
				if x[2] and x[1]:find("Thick Leather", 1, true) then
					leather[#leather + 1] = x
				end
				signed = signed and (i == 1 or x[1]:match("|c%x+[+-]%d+|r$") ~= nil and (x[2] == unknown or x[2]:find("|T", 1, true) ~= nil))
			end
			check(#leather == 2 and leather[1][1]:sub(-#plus(3)) == plus(3) and leather[2][1]:sub(-#minus(1)) == minus(1)
				and leather[2][2] == coins(-950), "Mini hover: a removal kept apart from the gains, its value negative")
			check(signed, "Mini hover: every row signs its units on the left and shows coins or ? on the right")
			l = row(lines, "Mana Potion")
			check(l[1]:sub(-#minus(1)) == minus(1) and l[2] == coins(-300) and l[2]:find("^|cffff5544%-"), "Mini hover: a used item leaves at a red, signed loss")
			l = row(lines, "Trash")
			check(l[1]:sub(-#minus(4)) == minus(4) and l[2] == coins(-600) and plain(l[2]) == "-6 " .. Money.SILVER_ICON,
				"Mini hover: sold items leave; estimates rounded only on display")
			l = row(lines, "item:777777")
			check(l and l[1]:find("INV_Misc_QuestionMark", 1, true) and l[1]:sub(-#plus(1)) == plus(1) and l[2] == unknown,
				"Mini hover: unpriced, no item data: units still shown, value ?, never zero")
			l = row(lines, "...")
			check(l and #(l[1]:match("|t (.-) |c") or "") <= 30, "Mini hover: long name shortened")
			check(l[1]:sub(-#plus(3)) == plus(3) and l[2] == coins(100) .. star,
				"Mini hover: partly priced: every unit counted, the known subtotal marked *")
			l = row(lines, "item:2770")
			check(l and l[2] == coins(0) and plain(l[2]) == "0 " .. Money.COPPER_ICON and l[2]:find("|cffdddddd", 1, true),
				"Mini hover: a known zero shows a neutral zero, not ?")
			check(#lines == 9 and not tip:find("Cash", 1, true) and not tip:find("Aged", 1, true) and not tip:find("Value in", 1, true)
				and not tip:find("Loot", 1, true) and not tip:find("Used", 1, true) and not tip:find("Sold", 1, true) and not tip:find("more", 1, true),
				"Mini hover: item rows only, no cash, aged, value or cue text: " .. tip)
			-- Normal's graph shows the same snapshot for the same point.
			Panel.SetMode("standard")
			local ntip = tipLines(G.hits[#G.hits])
			check(G:IsShown() and G.shows.tl.to == T and ntip == tip, "Normal graph hover: Mini's snapshot for the same point: " .. ntip)
			Panel.SetMode("mini")
			-- A past point: its own window, later flows excluded.
			local j = 6
			local bj = tl3.buckets[j]
			set({
				{ t = bj.to - W - 1, id = 4304, q = 7, v = 7000, src = "loot" },
				{ t = bj.to - W, id = 2589, q = 2, v = 200, src = "loot" },
				{ t = bj.to, id = 3385, q = -1, v = -300, why = "consumed" },
				{ t = bj.to + 1, id = 5000, q = 9, v = 900, src = "loot" },
			})
			tip, lines = tipLines(MG.hits[j])
			check(lines[1][1] == "5m at -" .. ns.Duration(T - bj.to) and lines[1][2] == F.goldRate(bj.rate, R3) and #lines == 3
				and row(lines, "Linen Cloth")[1]:sub(-#plus(2)) == plus(2) and row(lines, "Linen Cloth")[2] == coins(200)
				and row(lines, "Mana Potion")[1]:sub(-#minus(1)) == minus(1) and row(lines, "Mana Potion")[2] == coins(-300),
				"Mini hover: a past point's window, both bounds in, outside and future out: " .. tip)
			-- Aged-only and cash-only windows.
			set({ { t = T - W - 1, id = 4304, q = 500, v = 10 ^ 12, src = "loot" }, { t = T - 5, cash = true, v = 700, why = "loot" } })
			tip, lines = tipLines(hit)
			check(#lines == 2 and lines[2][1] == "No item flow" and lines[1][2] == F.goldRate(tl3.buckets[#tl3.buckets].rate, R3),
				"Mini hover: a huge aged-out pickup and cash only: no item rows, rate kept")
			-- More groups than rows: cash never takes a slot or the count.
			local many = {}
			for i = 1, 11 do
				many[#many + 1] = { t = T - i, id = 60000 + i, q = i, v = i * 100, src = "loot" }
				many[#many + 1] = { t = T - i, cash = true, v = 10 ^ 6, why = "loot" }
			end
			set(many)
			tip, lines = tipLines(hit)
			local rows = 0
			for _, x in ipairs(lines) do
				rows = rows + (x[2] and 1 or 0)
			end
			check(rows - 1 == 8 and lines[#lines][1] == "3 more" and row(lines, "item:60011") and not row(lines, "item:60001"),
				"Mini hover: eight largest item groups and an exact remainder")
			-- Partial rate: one short note.
			tl3.buckets[#tl3.buckets].ratePartial = true
			tip, lines = tipLines(hit)
			check(lines[2][1] == "Partial: known value only" and lines[3][2] == coins(1100) and not tip:find("*", 1, true),
				"Mini hover: partial note once; fully priced rows unmarked")
			tl3.buckets[#tl3.buckets].ratePartial = nil
			-- An open hover follows a changed window and leaves an unchanged one alone.
			tipLines(hit)
			local owners, realOwner = 0, GameTooltip.SetOwner
			GameTooltip.SetOwner = function(...)
				owners = owners + 1
				return realOwner(...)
			end
			Panel.Refresh()
			check(owners == 0 and GameTooltip:IsOwned(hit), "Mini hover: unchanged on a tick, not redrawn")
			set({ { t = T - 1, id = 3385, q = -2, v = -600, why = "consumed" } })
			check(owners == 1 and GameTooltip:IsOwned(hit) and GameTooltip._tipLines[2][1]:sub(-#minus(2)) == minus(2)
				and GameTooltip._tipLines[2][2] == coins(-600) and #GameTooltip._tipLines == 2,
				"Mini hover: an open hover follows new flow on the tick")
			set({ { t = T - 1, id = 3385, q = -2, v = -900, why = "consumed" } })
			check(owners == 2 and GameTooltip._tipLines[2][1]:sub(-#minus(2)) == minus(2) and GameTooltip._tipLines[2][2] == coins(-900),
				"Mini hover: same units, new captured value: redrawn without re-entering")
			set({ { t = T - 1, id = 3385, q = -2, why = "consumed" } })
			check(owners == 3 and GameTooltip._tipLines[2][2] == unknown, "Mini hover: coverage lost: redrawn as ?")
			set({ { t = T - 2, id = 3385, q = -1, v = -300, why = "consumed" }, { t = T - 1, id = 3385, q = -1, why = "consumed" } })
			check(owners == 4 and GameTooltip._tipLines[2][2] == coins(-300) .. star, "Mini hover: partial coverage: redrawn with *")
			Panel.Refresh()
			check(owners == 4, "Mini hover: unchanged value, not redrawn")
			GameTooltip.SetOwner = realOwner
			-- Clearing the session with the hover open dismisses it.
			local realCurrent = M.Current
			M.Current = function()
				return nil
			end
			Panel.Refresh()
			check(not GameTooltip:IsOwned(hit) and not GameTooltip:IsShown(), "Mini hover: dismissed when its session is cleared")
			M.Current = realCurrent
			M.Build = realBuild
			Panel.Refresh()
		end
		MG.hits[#MG.hits]._scripts.OnEnter(MG.hits[#MG.hits])
		Panel.SetMode("standard")
		check(not GameTooltip:IsShown() and panel.miniGraph == true and panel.graph and P._h == 352 and G:IsShown() and not MG:IsShown(),
			"pace: switching views closes Mini's graph hover; Normal keeps its own graph")
		Panel.SetMode("mini")
		check(P._h == 180 and MG:IsShown(), "pace: Mini graph state remembered")
		MG.hits[1]._scripts.OnEnter(MG.hits[1])
		Panel.Hide(true)
		check(not GameTooltip:IsShown(), "pace: hiding the panel closes a graph hover")
		slash("")
	end
	check(#s.events == events and s.active == active and M.Current() == s, "pace: display actions record nothing")
	P.mini.body._scripts.OnClick(P.mini.body)
	check(Panel.Mode() == "standard" and panel.graph and P._h == 352, "pace: Mini body still expands to Normal")
	Panel.SetMode("mini")
	P.expand._scripts.OnClick(P.expand)
	check(Panel.Mode() == "standard", "pace: + still expands to Normal")
	click(P.std.graphButton)
	check(not panel.graph and panel.miniGraph and P._h == 202 and not G:IsShown() and not MG:IsShown(), "pace: Normal's chart closes only Normal's graph")
	click(P.std.graphButton)
	check(panel.graph and panel.miniGraph and P._h == 352 and G:IsShown(), "pace: and reopens it")
	-- Report overview follows the selected window, live and for history.
	UI.Show()
	LazyPharmDB.ui.section = "overview"
	UI.Refresh()
	local found
	found = overviewValue("Pace trend (5m)")
	check(found ~= nil, "pace: overview row for the selected window")
	-- Mini's open graph hover stands still while paused and once stopped.
	do
		UI.Hide()
		Panel.SetMode("mini")
		Panel.Show()
		local hit = MG.hits[#MG.hits]
		local function shown()
			local out = {}
			for i, l in ipairs(GameTooltip._tipLines) do
				out[i] = l[1] .. "|" .. tostring(l[2])
			end
			return table.concat(out, "\n")
		end
		for _, st in ipairs({ "paused", "stopped" }) do
			if st == "paused" then
				M.Pause()
			else
				M.Stop()
			end
			Panel.Refresh()
			hit._scripts.OnEnter(hit)
			local before = shown()
			local owners, realOwner = 0, GameTooltip.SetOwner
			GameTooltip.SetOwner = function(...)
				owners = owners + 1
				return realOwner(...)
			end
			tick(5)
			Panel.Refresh()
			GameTooltip.SetOwner = realOwner
			check(MG:IsShown() and GameTooltip:IsOwned(hit) and owners == 0 and shown() == before and before:find("|T", 1, true),
				"pace: Mini graph hover frozen while " .. st .. ": " .. before)
			if st == "paused" then
				M.Resume()
			end
		end
		hit._scripts.OnLeave(hit)
		Panel.SetMode("standard")
		UI.Show()
	end
	M.Clear()
	UI.ViewHistory(1)
	UI.Refresh()
	found = nil
	found = overviewValue("Pace trend (5m)")
	check(found and plain(found.value:GetText()) == "n/a" and tipOf(found):find("History unavailable", 1, true), "pace: a short stopped run shows unavailable in history")
	UI.viewIndex = nil
	slash("")
	-- Reload keeps the choices; closing the drawer restores Normal's size.
	fire("PLAYER_LOGOUT")
	fire("ADDON_LOADED", "LazyPharm")
	fire("PLAYER_LOGIN")
	P = LazyPharmPanel
	check(LazyPharmDB.ui.panel.window == 300 and LazyPharmDB.ui.panel.graph == true and LazyPharmDB.ui.panel.miniGraph == true, "pace: window and both graphs kept across reload")
	Panel.SetGraph(false)
	check(P._h == 202, "pace: closed drawer restores Normal")
	Panel.SetMode("mini")
	check(P._h == 180 and P.mini.graph:IsShown(), "pace: Mini graph reopened after reload")
	click(P.mini.graphButton)
	check(Panel.Mode() == "mini" and P._h == 100 and LazyPharmDB.ui.panel.miniGraph == false and LazyPharmDB.ui.panel.mini.h == 100, "pace: closing Mini's graph returns to its saved body")
	Panel.SetMode("standard")
	ladder("pace: ")
end

-- Resizing: the corner grip on Mini, Normal (with and without the graph) and
-- the report. Sizes are saved per view when a drag ends.
do
	UIParent:SetSize(1920, 1080)
	local function down(g)
		g._scripts.OnMouseDown(g, "LeftButton")
	end
	local function up(g, button)
		g._scripts.OnMouseUp(g, button or "LeftButton")
	end
	local function drag(f, w, h)
		down(f.grip)
		f:SetSize(w, h)
		up(f.grip)
	end
	-- Twenty acquired items with long names, and counts of model rebuilds.
	local Rpt = ns.Report
	local acquired, build, timeline = Rpt.Acquired, M.Build, Rpt.Timeline
	local list, builds, timelines = {}, 0, 0
	for i = 1, 20 do
		list[i] = { itemID = 100000 + i, name = ("Item %d with a rather long descriptive name"):format(i), qty = i, perHour = 100 * i,
			unknown = 0, known = i, value = 10, unit = 10 / i, valuePerHour = 10, row = { inBy = {} } }
	end
	Rpt.Acquired = function()
		return list
	end
	M.Build = function(...)
		builds = builds + 1
		return build(...)
	end
	Rpt.Timeline = function(...)
		timelines = timelines + 1
		return timeline(...)
	end

	slash("")
	Panel.SetGraph(false)
	Panel.SetMode("standard")
	if not M.Current() then
		M.Start()
	end
	local s = M.Current()
	local state, events, active, nhist = s.state, #s.events, s.active, #M.History()
	local panel = LazyPharmDB.ui.panel
	local g = P.grip
	check(g._parent == P and g._point[1] == "BOTTOMRIGHT" and g._point[4] < 0 and g._point[5] > 0 and g._w <= 16 and P._resizable,
		"resize: grip inset in the panel's corner")
	check(hintText(g) == "Drag to resize. Right-click to reset this view's size.", "resize: grip hover")
	check(P._w == 300 and P._h == 202 and P._bounds[1] == 300 and P._bounds[2] == 202 and P._bounds[3] == 1920 and P._bounds[4] == 1080,
		"resize: Normal defaults are its minimum; the screen its maximum")
	Panel.Refresh()
	check(shownItems() == 5 and P.more:IsShown() and P.more.text:GetText() == "1-5 of 20" and P.itemBar:IsShown(), "resize: default Normal shows five one-line items")

	-- Grow Normal: wider rows, more items, nothing saved or rebuilt mid-drag.
	local pool, b0, point0 = #P.items, builds, ns.Copy(panel.point)
	down(g)
	check(P._sizingFrom == "BOTTOMRIGHT" and P._point[1] == "TOPLEFT" and P._point[4] == 100 and P._point[5] == 700 and UI.IsSizing(P),
		"resize: sizing from the corner, top-left held")
	for h = 210, 300, 10 do
		P:SetSize(300 + h - 202, h)
	end
	check(builds == b0 and panel.standard.w == 300 and panel.standard.h == 202, "resize: drag steps rebuild and save nothing")
	check(shownItems() == 10 and P.more.text:GetText() == "1-10 of 20", "resize: taller Normal shows more items during the drag")
	up(g)
	check(not UI.IsSizing(P) and rawget(P, "_sizingFrom") == nil and panel.standard.w == 398 and panel.standard.h == 300,
		"resize: release saves Normal's size")
	check(panel.point[1] == "TOPLEFT" and panel.point[3] == 100 and panel.point[4] == 700 and panel.mini.w == 232 and panel.mini.h == 100,
		"resize: position saved with it; Mini untouched")
	check(pool == 5 and #P.items == 10 and shownItems() == 10 and P.more.text:GetText() == "1-10 of 20", "resize: rows for the viewport only, range from those shown")
	local W, H = P._w, P._h
	local m5 = P.items[5]
	local fit5 = rowFit(m5)
	check(-listBottom() <= H - 32 and m5._w == W - 30 and not fit5 and m5.count:GetText() == "x 5" and not m5.name:IsTruncated() and m5._point[5] == -4 * 17
		and P.itemBar._point[1] == "TOPRIGHT" and P.itemBar._point[2] == P.list and P.list._w == W - 20 and P.itemBar._h == P.list._h,
		"resize: item rows use the width beside the bar and stay above the controls: " .. tostring(fit5))
	check(P.hero._w == W - 20 and P.hero.sub._point[4] + P.hero.sub._w == W - 20, "resize: hero uses the width")
	check(P.std.graphButton._point[4] + P.std.graphButton._w <= W - g._w - 3 and P.std.trend.text._w >= 200, "resize: trend takes the extra width, grip kept clear")
	headerChecks("resize: ")
	check(s.state == state and #s.events == events and s.active == active and #M.History() == nhist, "resize: the run is untouched")

	-- Bogus sizes from the client clamp to the minimum; repeated events are harmless.
	down(g)
	P:SetSize(50, 0 / 0)
	P:SetSize(50, 0 / 0)
	up(g)
	check(panel.standard.w == 300 and panel.standard.h == 202 and P._w == 300 and P._h == 202 and shownItems() == 5, "resize: unusable sizes fall back to the minimum")
	up(g)
	check((P._stops or 0) >= 2 and not UI.IsSizing(P), "resize: a second release does nothing")

	-- Graph open: the drag changes Normal's body and its item list; the graph
	-- keeps its height and moves below the list.
	drag(P, 340, 260)
	Panel.SetGraph(true)
	local G = P.graph
	check(P._w == 340 and P._h == 410 and G:IsShown() and G._h == 146 and shownItems() == 8, "resize: graph opens below the saved Normal")
	check(P._bounds[2] == 202 + 150 and P._bounds[1] == 300, "resize: graph open shrinks to Normal's minimum plus the graph")
	local nlines, t0 = #(rawget(G.plot, "_lines") or {}), timelines
	b0 = builds
	local function graphKept(label, body, w)
		check(G._h == 146 and G.ph == 146 - 30 and G.pw == w - 20 and G._point[4] == 10 and G.plot._point[4] == 0 and G.pw == P.list._w and G._point[5] == -(body - 32),
			label .. ": graph height kept, plot the list's full width, below the list")
		check(-listBottom() <= body - 32 and body - 32 + G._h <= P._h - 32, label .. ": list, graph and controls do not overlap")
	end
	local function eight(label)
		check(shownItems() == 15 and P.more:IsShown() and P.more.text:GetText() == "1-15 of 20" and P.items[15].name:GetText() == list[15].name,
			label .. ": fifteen one-line rows fill the list, the range shows the rest")
		for i = 1, 15 do
			local bad = rowFit(P.items[i])
			check(not bad, label .. ": row " .. i .. ": " .. tostring(bad))
		end
	end
	down(g)
	for h = 420, 520, 20 do
		P:SetSize(400, h)
	end
	check(builds == b0 and timelines == t0 and #(rawget(G.plot, "_lines") or {}) == nlines, "resize: graph redraws from the cached timeline, no new lines")
	check(panel.standard.w == 340 and panel.standard.h == 260 and panel.graphHeight == 150, "resize: graph drag saves nothing mid-drag")
	eight("resize: drag")
	graphKept("resize: drag", 370, 400)
	up(g)
	check(panel.graphHeight == 150 and panel.standard.h == 370 and panel.standard.w == 400 and P._h == 520, "resize: the extra height goes to Normal's list")
	eight("resize: release")
	graphKept("resize: release", 370, 400)
	local hw = G.pw / ns.Report.BUCKETS
	for j, h in ipairs(G.hits) do
		check(math.abs(h._point[4] - (j - 1) * hw) < 1e-6 and math.abs(h._w - hw) < 1e-6 and h._h == G.ph and G.shade[j]._h == G.ph,
			"resize: hover region and shade follow the plot " .. j)
	end
	check(math.abs(G.hits[#G.hits]._point[4] + G.hits[#G.hits]._w - G.pw) < 1e-6, "resize: hover regions reach the plot's right edge")
	check(G.xRight._point[4] == G.pw - 60 and G.yLo._point[2] == G.plot and G.yLo._point[5] == -(G.ph - 12) and G.yHi._point[2] == G.plot
		and G.yLo._point[4] == 3 and G.yLo._w > 0 and G.yLo._w < G.pw / 2, "resize: axis labels follow the plot, the scale inside it")
	for _, l in ipairs(rawget(G.plot, "_lines") or {}) do
		if l:IsShown() then
			for _, p in ipairs({ l._start, l._end }) do
				check(p[3] == p[3] and p[3] >= -1e-6 and p[3] <= G.pw + 1e-6 and p[4] >= -1e-6 and p[4] <= G.ph + 1e-6, "resize: line inside the plot")
			end
		end
	end
	Panel.SetGraph(false)
	check(P._h == 370 and P._w == 400 and not G:IsShown() and shownItems() == 15, "resize: closing the graph keeps the list")
	Panel.SetGraph(true)
	check(P._h == 520 and G:IsShown(), "resize: reopening adds the graph below the same list")
	eight("resize: reopened")
	-- Mini, Normal and the report keep the grown Normal with its graph.
	Panel.SetMode("mini")
	check(P._w == 232 and P._h == 100 and not G:IsShown(), "resize: Mini keeps its own size with the graph open")
	P.expand._scripts.OnClick(P.expand)
	check(visibleView() == "standard" and P._w == 400 and P._h == 520 and G:IsShown(), "resize: Mini + -> grown Normal with its graph")
	P.expand._scripts.OnClick(P.expand)
	check(visibleView() == "report", "resize: Normal + -> Report")
	LazyPharmFrame.collapse._scripts.OnClick(LazyPharmFrame.collapse)
	check(visibleView() == "standard" and P._w == 400 and P._h == 520 and shownItems() == 15, "resize: Report - -> the same grown Normal")
	-- Shrinking with the graph open returns the list to its minimum.
	down(g)
	P:SetSize(400, 352)
	check(shownItems() == 5 and P.more.text:GetText() == "1-5 of 20", "resize: shrinking shows fewer items during the drag")
	graphKept("resize: shrink", 202, 400)
	up(g)
	check(panel.standard.h == 202 and panel.graphHeight == 150 and P._h == 352 and shownItems() == 5, "resize: graph open shrinks to the minimum list")
	drag(P, 400, 300)
	check(panel.standard.h == 202 and panel.graphHeight == 150 and P._h == 352, "resize: below the minimum falls back to it")
	-- An older, taller saved graph keeps its height through a resize.
	panel.graphHeight = 200
	Panel.SetGraph(false)
	Panel.SetGraph(true)
	check(P._h == 402 and G._h == 196 and P._bounds[2] == 402, "resize: a saved taller graph is kept")
	drag(P, 400, 500)
	check(panel.graphHeight == 200 and panel.standard.h == 300 and P._h == 500 and G._h == 196 and shownItems() == 10, "resize: resizing leaves a saved taller graph alone")
	-- Right-click: Normal and its graph back to defaults, position kept.
	point0 = ns.Copy(panel.point)
	up(g, "RightButton")
	check(P._w == 300 and P._h == 352 and panel.standard.w == 300 and panel.standard.h == 202 and panel.graphHeight == 150, "resize: reset Normal and the graph")
	check(panel.point[1] == point0[1] and panel.point[3] == point0[3] and panel.graph and Panel.Window() == panel.window, "resize: reset keeps position, graph and window")
	-- The plot spans the list's width at every size, through closing, reopening
	-- and another view; its hover regions tile it.
	local function fullWidth(label, w)
		local hw, tiled = G.pw / ns.Report.BUCKETS, true
		for j, h in ipairs(G.hits) do
			tiled = tiled and math.abs(h._point[4] - (j - 1) * hw) < 1e-6 and math.abs(h._w - hw) < 1e-6 and h._h == G.ph
		end
		local why = graphLabelsFit(G)
		check(P._w == w and G.pw == w - 20 and G._w == w - 20 and G.plot._w == G.pw and G.pw == P.list._w and tiled and why == nil,
			label .. ": plot the content width, hover regions tiled, labels fit: " .. tostring(why))
	end
	for _, w in ipairs({ 300, 310, 408, 600, 300 }) do
		drag(P, w, 352)
		fullWidth("graph width " .. w, w)
	end
	Panel.SetGraph(false)
	Panel.SetGraph(true)
	fullWidth("graph reopened", 300)
	Panel.SetMode("mini")
	Panel.SetMode("standard")
	fullWidth("graph after Mini", 300)
	Panel.SetGraph(false)

	-- Mini keeps its own size; the body still expands.
	Panel.SetMode("mini")
	check(P._w == 232 and P._h == 100, "resize: Mini at its own default")
	drag(P, 320, 140)
	local body = P.mini.body
	check(panel.mini.w == 320 and panel.mini.h == 140 and panel.standard.w == 300 and body._w == 304 and body._h == 140 - 56,
		"resize: Mini saved alone; its body takes the room")
	if M.Current() then
		local ok, why = miniLayout(body)
		check(ok == true and body.value._w == 148, "resize: Mini refits the resized body: " .. tostring(why))
	else
		check(plain(body.value:GetText()) == "No session" and body.value._w == 304 and not body.sub:IsTruncated(), "resize: idle Mini hint takes the resized body")
	end
	check(P.mini.graphButton._point[4] + P.mini.graphButton._w <= 320 - g._w - 3 and P.mini.trend.text._w >= 140, "resize: Mini controls follow the width")
	-- A paused run gets no live tick: each drag step refits the shown figures
	-- from the cache without a build.
	do
		local cur = M.Current()
		if cur.state == "recording" then
			M.Pause()
		end
		Panel.Refresh()
		local b1, rate = builds, body.value:GetText()
		down(g)
		P:SetSize(232, 100)
		local ok1, why1 = miniLayout(body)
		local narrow = body.value._w
		P:SetSize(400, 160)
		local ok2, why2 = miniLayout(body)
		check(ok1 == true and ok2 == true and body.value._w > narrow and body._w == 384 and builds == b1 and P.mini:IsShown(),
			"resize: paused Mini refits each drag step, no build: " .. tostring(why1) .. " " .. tostring(why2))
		up(g)
		check(builds == b1 + 1 and M.Current().state == "paused" and panel.mini.w == 400, "resize: the drag end refreshes once per drag")
		check(body.value:GetText() == rate, "resize: the paused figures are unchanged")
		M.Resume()
		drag(P, 320, 140)
		events, active = #s.events, s.active -- the deliberate pause and resume above
	end
	Panel.SetMode("standard")
	check(P._w == 300 and P._h == 202, "resize: Normal keeps its own size")
	Panel.SetMode("mini")
	check(P._w == 320 and P._h == 140, "resize: Mini restored")
	-- Mini's graph adds a fixed 80 below the saved body; the drag height goes to the body.
	Panel.SetMiniGraph(true)
	local MG = P.mini.graph
	check(P._w == 320 and P._h == 220 and MG:IsShown() and MG._w == 304 and MG._h == 76 and P._bounds[2] == 180 and body._h == 140 - 56,
		"resize: Mini graph below the resized body, at Mini's width")
	drag(P, 360, 300)
	check(panel.mini.w == 360 and panel.mini.h == 220 and MG._h == 76 and MG._w == 344 and body._h == 220 - 56 and MG._point[5] == -(220 - 32),
		"resize: Mini graph keeps its height; the body takes the drag")
	check(P.mini.graphButton._point[4] + P.mini.graphButton._w <= 360 - g._w - 3 and body._point[5] - body._h >= MG._point[5], "resize: Mini controls and body clear of its graph")
	UIParent:SetSize(1920, 250)
	P._scripts.OnEvent(P)
	check(P._h == 250 and MG._h == 76 and panel.mini.h == 220 and body._h == 170 - 56, "resize: a short screen fits Mini's body, not its graph, without saving")
	UIParent:SetSize(1920, 1080)
	P._scripts.OnEvent(P)
	up(g, "RightButton")
	check(P._w == 232 and P._h == 180 and panel.mini.w == 232 and panel.mini.h == 100 and MG:IsShown() and Panel.MiniGraphOpen(), "resize: reset Mini keeps its graph open")
	drag(P, 320, 220)
	Panel.SetMiniGraph(false)
	check(P._w == 320 and P._h == 140 and panel.mini.h == 140 and not MG:IsShown() and Panel.Mode() == "mini", "resize: closing Mini's graph returns to the saved body")
	-- A view switch, hide or settings ends a drag and saves it to the view being left.
	down(g)
	P:SetSize(330, 150)
	Panel.SetMode("standard")
	check(not UI.IsSizing(P) and panel.mini.w == 330 and panel.mini.h == 150 and panel.standard.w == 300 and P._w == 300, "resize: view switch ends the drag for Mini")
	down(g)
	P:SetSize(310, 220)
	Panel.Hide(true)
	check(not UI.IsSizing(P) and rawget(P, "_sizingFrom") == nil and panel.standard.w == 310 and panel.standard.h == 220, "resize: hiding ends the drag")
	slash("")
	check(P._w == 310 and P._h == 220 and not UI.IsSizing(P), "resize: showing again does not resume a drag")
	down(g)
	Config.Show()
	check(not UI.IsSizing(P), "resize: opening settings ends the drag")
	LazyPharmConfig:Hide()
	Panel.SetMode("mini")
	up(g, "RightButton")
	check(P._w == 232 and P._h == 100 and panel.mini.w == 232 and panel.standard.w == 310, "resize: reset Mini only")
	body._scripts.OnClick(body)
	check(Panel.Mode() == "standard", "resize: Mini body still expands")

	-- Top items: every item reachable by wheel or bar; rows follow the
	-- viewport, never the item count; scrolling rebuilds nothing.
	do
		local cur = list
		Rpt.Acquired = function()
			return cur
		end
		local sixteen = {}
		for i = 1, 16 do
			sixteen[i] = list[i]
		end
		cur = sixteen
		drag(P, 310, 540)
		check(shownItems() == 16 and not P.more:IsShown() and not P.itemBar:IsShown() and P.items[16].name:GetText() == list[16].name and P.items[16]._w == 290,
			"list: sixteen items in a tall window all show, no range or bar")
		local many = {}
		for i = 1, 200 do
			many[i] = { itemID = 200000 + i, name = ("Many %d"):format(i), qty = i, perHour = i, unknown = 0, known = i, value = 1, unit = 1 / i, valuePerHour = 1, row = { inBy = {} } }
		end
		cur = many
		Panel.Refresh()
		check(shownItems() == 25 and #P.items == 25 and P.more.text:GetText() == "1-25 of 200" and P.itemBar._max == 175, "list: 200 items, rows for the viewport")
		b0 = builds
		local acquiredCalls, realAcquired = 0, Rpt.Acquired
		Rpt.Acquired = function(...)
			acquiredCalls = acquiredCalls + 1
			return realAcquired(...)
		end
		for _ = 1, 3 do
			P.list._scripts.OnMouseWheel(P.list, -1)
		end
		check(P.more.text:GetText() == "4-28 of 200" and P.items[1].name:GetText() == "Many 4" and P.itemBar._value == 3, "list: wheel scrolls")
		P.itemBar:SetValue(175)
		check(P.items[25].name:GetText() == "Many 200" and P.more.text:GetText() == "176-200 of 200", "list: bar reaches the last item")
		P.items[25]._scripts.OnEnter(P.items[25])
		check(GameTooltip._tipLines[1][1] == "Many 200" and GameTooltip._tipLines[2][1] == "Acquired" and GameTooltip._tipLines[2][2] == "200", "list: last item's own hover")
		P.items[25]._scripts.OnMouseWheel(P.items[25], -1)
		check(P.items[25].name:GetText() == "Many 200" and P.itemBar._value == 175, "list: wheel stops at the end")
		check(builds == b0 and acquiredCalls == 0, "list: scrolling rebuilds and reprices nothing")
		Rpt.Acquired = realAcquired
		drag(P, 310, 540)
		drag(P, 310, 540)
		check(#P.items == 25 and P.items[25].name:GetText() == "Many 200", "list: repeated resizes keep the pool and the position")
		-- Ranking change: the first item shown stays first.
		local reversed = {}
		for i = 200, 1, -1 do
			reversed[#reversed + 1] = many[i]
		end
		cur = reversed
		Panel.Refresh()
		check(P.items[1].name:GetText() == "Many 176" and P.more.text:GetText() == "25-49 of 200", "list: ranking change keeps the first item in view")
		cur = many
		Panel.Refresh()
		check(P.items[1].name:GetText() == "Many 176", "list: and back")
		-- Growing at the end of the list shows more items, not empty rows.
		drag(P, 310, 815)
		check(shownItems() == 41 and P.more.text:GetText() == "160-200 of 200" and P.items[41].name:GetText() == "Many 200", "list: growing at the end clamps")
		-- Graph and view changes keep the position.
		P.itemBar:SetValue(50)
		Panel.SetGraph(true)
		check(P.graph:IsShown() and P.graph._h == 146 and P.more.text:GetText() == "51-91 of 200", "list: graph open keeps the position")
		Panel.SetGraph(false)
		Panel.SetMode("mini")
		local mrows = miniTip()
		check(#mrows == 4 and not rowsText(mrows):find("Many", 1, true) and not rowsText(mrows):find("more", 1, true),
			"list: Mini hover stays small with 200 items")
		Panel.SetMode("standard")
		check(P.more.text:GetText() == "51-91 of 200", "list: Mini and back keeps the position")
		-- Largest and smallest sizes.
		drag(P, 1920, 1080)
		check(shownItems() == 56 and #P.items == 56 and P.more.text:GetText() == "51-106 of 200" and -listBottom() <= 1080 - 32 and P.items[1]._h == 16,
			"list: screen-size window, one-line rows bounded by the screen")
		drag(P, 300, 202)
		check(shownItems() == 5 and #P.items == 56 and P.more.text:GetText() == "51-55 of 200" and P.items[1]._h == 16, "list: smallest window")
		-- Fewer items than rows: back to the top; another session starts at the top.
		drag(P, 310, 540)
		cur = sixteen
		Panel.Refresh()
		check(shownItems() == 16 and not P.itemBar:IsShown() and P.items[1].name:GetText() == list[1].name, "list: shorter list clamps to the top")
		cur = many
		Panel.Refresh()
		P.itemBar:SetValue(40)
		local realBuild = M.Build
		M.Build = function(...)
			local R = realBuild(...)
			R.session = {}
			return R
		end
		Panel.Refresh()
		check(P.more.text:GetText() == "1-25 of 200" and P.items[1].name:GetText() == "Many 1", "list: another session starts at the top")
		M.Build = realBuild
		Rpt.Acquired = function()
			return list
		end
		drag(P, 310, 220)
		Panel.Refresh()
		GameTooltip:Hide()
	end

	-- Item with its count, unit amount and total: one line per item at every
	-- width; amounts fit their cells or shorten without a rounding mark, with
	-- the exact amounts on hover.
	do
		local Mo = ns.Money
		-- routes: the priced copies' recorded pickup routes.
		local function entry(i, name, qty, value, unknown, perHour, routes, varied)
			local known = qty - unknown
			return { itemID = 300000 + i, name = name, qty = qty, value = value, unknown = unknown, known = known,
				unit = value and known > 0 and value / known or nil, perHour = perHour, valuePerHour = perHour and value,
				row = { inBy = { loot = qty }, acquiredRoutes = routes, acquiredVaried = varied, acquiredNotes = {} } }
		end
		local cur = {
			entry(1, "A Very Long Item Name That Never Fits Beside Three Columns", 3, 60000, 0, 3, { DE = 1, AH = 2 }, true), -- 2g each, 6g in all
			entry(2, "Huge", 2, 2 * 123456789, 0, 12345.6, { Vendor = 2 }),
			entry(3, "Partial", 8, 4500, 5, 8, { DE = 3 }), -- 3 priced at 15s
			entry(4, "Tiny", 4, 1.2, 0, 4, { Vendor = 4, AH = 0 }), -- 0.3c each
			entry(5, "None", 2, nil, 2, 2, {}),
			entry(6, "Zero", 1, 0, 0, nil, { AH = 1 }), -- pending: no rate yet
			entry(7, "Coins", 1, 123456, 0, 1234567, { AH = 1 }), -- 12g 34s 56c
			entry(8, "Partial Coins", 4, 3 * 123456, 1, 0.01, { Vendor = 1, AH = 2 }),
			entry(9, "Hoard", 1, 1.234567891e19, 0, 5e15, {}), -- past every short form; no route recorded
		}
		cur[4].valuePerHour = 0.3 -- 0.3c an hour
		local star = Mo.Colorize("*", "risk")
		local realAcquired, calls = Rpt.Acquired, 0
		Rpt.Acquired = function()
			calls = calls + 1
			return cur
		end
		local function row(i)
			local m = P.items[i]
			return m, m.amount:GetText(), m.count:GetText()
		end
		-- Every shown row: icon, name and count, then the source and the value
		-- per hour on one unlabelled line, in order, inside the row; values
		-- fit; a cut name keeps a useful width.
		local function fits(label)
			check(rawget(P, "cols") == nil and rawget(P, "listLabel") == nil and rawget(P, "badge") == nil, label .. ": no headings or price indicator")
			for _, m in ipairs(P.items) do
				if m:IsShown() then
					local bad = rowFit(m)
					check(not bad and (m.name._w >= 54 or not m.name:IsTruncated()), label .. ": " .. tostring(m.name:GetText()) .. ": " .. tostring(bad or "name squeezed"))
				end
			end
		end
		drag(P, 407, 540)
		check(P.items[2]._point[5] == -17 and P.list._point[5] == -66 and shownItems() == 9 and not P.itemBar:IsShown(), "values: 407 wide, one line per item")
		local m1, a1 = row(1)
		local name407 = m1.name._w
		check(a1 == Mo.Format(60000) .. "/h" and m1.name:IsTruncated(), "values: 6g an hour, not 2g each; long name cut")
		fits("values 407")
		local b0 = calls
		down(P.grip)
		P:SetSize(408, 540)
		check(calls == b0, "values: resizing reprices nothing")
		up(P.grip)
		check(P.items[2]._point[5] == -17 and P.list._point[5] == -66 and m1.name._w >= name407 and rawget(m1, "rate") == nil,
			"values: nothing changes at the old two-line threshold")
		fits("values 408")
		local m2, a2, r2 = row(2)
		check(a2 == "24.7k" .. Mo.GOLD_ICON .. "/h" and r2 == "x 2", "values: large amounts compact without a rounding mark")
		local tip2 = rowsText(m2.tip)
		check(tip2:find(Mo.Format(123456789), 1, true) and tip2:find(Mo.Format(2 * 123456789), 1, true), "values: exact amounts on hover")
		local m3, a3 = row(3)
		check(a3 == Mo.Format(4500) .. "/h" .. star, "values: partial subtotal's rate marked")
		check(rowsText(m3.tip):find("\nSource\tDisenchant\n3 of 8 priced$") and #m3.tip == 9 and rawget(m3, "source") == nil,
			"values: partial hover counts priced copies; their Disenchant source shown")
		local _, a4 = row(4)
		check(a4 == "<" .. Mo.Format(1) .. "/h", "values: a tiny rate is not zero")
		local m5, a5 = row(5)
		check(a5 == Mo.Colorize("?", "unknown") and rowsText(m5.tip):find("Each\tUnpriced\nTotal\tUnpriced$") and rawget(m5, "source") == nil,
			"values: unpriced, no source")
		local m6, a6, r6 = row(6)
		check(plain(a6) == "..." and a6 == m6.tip[3][2] and r6 == "x 1" and m6.tip[2][2] == "1"
			and m6.tip[5][2] == Mo.Format(0) and noWarming(rowsText(m6.tip)), "values: known zero; rate pending, total on hover")
		check(rawget(m6, "source") == nil and rowsText(m6.tip):find("\nSource\tAH$"), "values: a known zero keeps its AH source")
		local m7, a7, r7 = row(7)
		check(a7 == Mo.Format(123500) .. "/h" and r7 == "x 1" and rowsText(m7.tip):find(Mo.Format(123456), 1, true),
			"values: compact amounts keep the coin detail that fits, exact on hover")
		local _, a8, r8 = row(8)
		check(isRate(a8, 3 * 123456, true) and a8 ~= Mo.Format(3 * 123456) .. "/h" .. star and r8 == "x 4", "values: partial marks kept on short amounts")
		local _, a9, r9 = row(9)
		check(a9 == ">999T" .. Mo.GOLD_ICON .. "/h" and r9 == "x 1", "values: the last short form for huge amounts")
		local tip1 = P.items[1].tip
		check(tip1[1] == cur[1].name and tip1[4][1] == "Avg each" and tip1[4][2] == Mo.Format(20000) and #tip1 == 10, "values: hover names the full item and its average")
		check(rawget(P.items[1], "source") == nil and rowsText(tip1):find("\nSource\tMixed\n  AH\t2\n  Disenchant\t1$"),
			"values: Mixed and source counts stay on hover")
		check(rowsText(P.items[2].tip):find("\nSource\tVendor$") and rowsText(P.items[4].tip):find("\nSource\tVendor$")
			and rowsText(P.items[7].tip):find("\nSource\tAH$"), "values: Vendor and AH kept on hover; a zero-count route ignored")
		check(rowsText(P.items[8].tip):find("\nSource\tMixed\n  AH\t2\n  Vendor\t1\n3 of 4 priced$")
			and not rowsText(P.items[9].tip):find("Source", 1, true), "values: partial Mixed and unpriced source facts stay honest")
		for _, w in ipairs({ 500, 700, 1000 }) do
			drag(P, w, 540)
			fits("values " .. w)
		end
		local _, a7w = row(7)
		check(a7w == Mo.Format(123456) .. "/h", "values: a wide window shows the exact amount")
		-- Minimum with the bar: five rows beside it, all on one line.
		drag(P, 300, 202)
		check(shownItems() == 5 and P.itemBar:IsShown() and P.items[1]._w == 300 - 30 and P.items[1].amount._point[4] + P.items[1].amount._w == 270
			and P.itemBar._point[4] == 0, "values: minimum with the bar")
		fits("values 300 with bar")
		P.itemBar:SetValue(4)
		check(P.items[5].name:GetText() == "Hoard" and P.more.text:GetText() == "5-9 of 9", "values: the bar reaches the last item")
		fits("values 300 scrolled")
		-- Recycled rows: a re-rank rebinds values to their items; emptied rows keep nothing.
		drag(P, 408, 540)
		cur = { cur[3], cur[1] }
		Panel.Refresh()
		_, a1 = row(1)
		local _, ab = row(2)
		check(P.items[1].name:GetText() == "Partial" and a1 == Mo.Format(4500) .. "/h" .. star and ab == Mo.Format(60000) .. "/h", "values: re-rank rebinds values")
		check(rowsText(P.items[1].tip):find("Source\tDisenchant", 1, true) and rowsText(P.items[2].tip):find("Source\tMixed", 1, true), "values: re-rank rebinds source facts on hover")
		for i = 3, #P.items do
			local m = P.items[i]
			check(not m:IsShown() and m.name:GetText() == "" and m.count:GetText() == "" and m.amount:GetText() == ""
				and rawget(m, "source") == nil and not m.share:IsShown(),
				"values: no stale values in hidden row " .. i)
		end
		-- Counts: a short name keeps its count beside it; large counts shorten
		-- within their bound, exact on hover; a long name is cut first.
		cur = { entry(10, "Short", 1, 100, 0, 1), entry(11, "Thousands", 1234, 123400, 0, 1),
			entry(12, "A Very Long Item Name That Never Fits Beside Its Count", 123456, 1234560, 0, 1), entry(13, "Bulk", 98765432, 98765432, 0, 1) }
		for _, w in ipairs({ 300, 408 }) do
			drag(P, w, 202)
			fits("counts " .. w)
			local counts = {}
			for i = 1, 4 do
				counts[i] = P.items[i].count:GetText()
			end
			check(table.concat(counts, ",") == "x 1,x 1234,x 123k,x 98.8M", "counts " .. w .. ": " .. table.concat(counts, ","))
			check(P.items[1].count._point[4] == 18 + P.items[1].name:GetStringWidth() + 4 and not P.items[1].name:IsTruncated(), "counts " .. w .. ": beside a short name")
			check(P.items[3].name:IsTruncated() and P.items[3].count._point[4] + P.items[3].count._w + 4 <= P.items[3].amount._point[4],
				"counts " .. w .. ": a long name is cut before its count")
			check(P.items[4].tip[2][1] == "Acquired" and P.items[4].tip[2][2] == "98765432", "counts " .. w .. ": exact count on hover")
		end
		Rpt.Acquired = realAcquired
		drag(P, 310, 220)
		Panel.Refresh()
	end

	-- Share bars: each row's fill is its item's share of the whole list's
	-- known acquired value, behind its icons and text; the hover gives the
	-- percent. Its hue runs from yellow to green by the larger of that share
	-- and how far the item's unit value exceeds the session's average. Only a
	-- new list renormalizes or recolors, never scrolling or resizing.
	do
		local function entry(i, name, value, unknown)
			local qty = 4
			unknown = unknown or (value == nil and qty or 0)
			local known = qty - unknown
			return { itemID = 310000 + i, name = name, qty = qty, value = value, unknown = unknown, known = known,
				unit = value and known > 0 and value / known or nil, perHour = qty, valuePerHour = value,
				row = { inBy = { loot = qty }, acquiredRoutes = { AH = known }, acquiredNotes = {} } }
		end
		local function shareTip(m)
			for _, l in ipairs(m.tip or {}) do
				if type(l) == "table" and (l[1] == "Loot value share" or l[1] == "Share of known loot value") then
					return l[2], l[1]
				end
			end
		end
		local function filled(m)
			return m.share:IsShown() and m.share._w or 0
		end
		local function near(a, b)
			return math.abs(a - b) < 1e-9
		end
		-- Row m's bar hue: 0 yellow to 1 green, read from its left color (the
		-- gradient's, or the solid fill's), and whether it is one consistent
		-- yellow-to-green mix at the approved strength.
		local Y, G = { 0.95, 0.78, 0.20 }, { 0.25, 0.85, 0.35 }
		local function hue(m)
			local t = m.share
			local g = rawget(t, "_gradient")
			local c = g and g[2] or t._colorTex
			local h = (c[1] - Y[1]) / (G[1] - Y[1])
			local ok = h >= -1e-9 and h <= 1 + 1e-9
			for k = 1, 3 do
				ok = ok and near(c[k], Y[k] + (G[k] - Y[k]) * h) and (not g or near(g[3][k], c[k]))
			end
			ok = ok and (g and near(c[4], 0.32) and near(g[3][4], 0.20) or not g and near(c[4], 0.26))
			return h, ok
		end
		-- The hue the list should give entry e: max(share, unit standout).
		local function expected(list, e)
			local V, Q = 0, 0
			for _, x in ipairs(list) do
				if x.value then
					Q = Q + x.known
					V = V + math.max(0, x.value)
				end
			end
			local b = e.unit > V / Q and math.min(1, math.log(e.unit / (V / Q)) / math.log(4)) or 0
			return math.max(e.value / V, b)
		end
		-- Every shown filled row's hue matches the formula for its item.
		local function huesMatch(list, label)
			for _, m in ipairs(P.items) do
				if m:IsShown() and m.share:IsShown() then
					local e
					for _, x in ipairs(list) do
						e = x.name == m.name:GetText() and x or e
					end
					local h, ok = hue(m)
					check(ok and near(h, expected(list, e)), label .. ": " .. e.name .. " hue " .. h)
				end
			end
		end
		-- Row i's fill as a fraction of its row's width.
		local function frac(i)
			return filled(P.items[i]) / P.items[i]._w
		end
		local function zeros(from, to)
			local out = {}
			for i = from, to do
				out[#out + 1] = entry(i, "Zero " .. i, 0)
			end
			return out
		end
		local A, B, C = entry(1, "Alpha", 6000), entry(2, "Bravo", 3000), entry(3, "Charlie", 1000)
		local cur = { A, B, C }
		for _, z in ipairs(zeros(4, 7)) do
			cur[#cur + 1] = z
		end
		local realAcquired, realBuild, lists, builds = Rpt.Acquired, M.Build, 0, 0
		Rpt.Acquired = function()
			lists = lists + 1
			return cur
		end
		local session = {}
		M.Build = function(...)
			builds = builds + 1
			local R = realBuild(...)
			R.session = session
			return R
		end
		drag(P, 300, 202)
		Panel.Refresh()
		local SH = P.items[1].share
		check(SH._layer == "BACKGROUND" and SH._parent == P.items[1] and SH._point[1] == "TOPLEFT" and SH._point[4] == 0 and SH._point[5] == 0
			and SH._h == 16 and P.items[1].icon._layer == "ARTWORK", "share: a background fill at the row's left, within its 16px line, under icon and text")
		check(SH._colorTex[1] == 1 and SH._colorTex[4] == 1 and rawget(SH, "_gradient") and SH._gradient[1] == "HORIZONTAL" and near(SH._gradient[2][4], 0.32)
			and near(SH._gradient[3][4], 0.20) and select(2, hue(P.items[1])), "share: one yellow-to-green hue on a white base, lighter to the right")
		-- Alpha (unit 15s) is over four times the 3.57s average copy: fully
		-- green; Bravo (7.5s) part way; Charlie (2.5s) below it, by its 10%.
		check(near(hue(P.items[1]), 1) and near(hue(P.items[2]), math.log(750 / (10000 / 28)) / math.log(4)) and near(hue(P.items[3]), 0.1),
			"share: standout or share, whichever is greater: " .. hue(P.items[1]) .. "," .. hue(P.items[2]) .. "," .. hue(P.items[3]))
		huesMatch(cur, "share: hues")
		check(SH._gradient[3][4] >= 0.15 and SH._gradient[3][4] < SH._gradient[2][4], "share: the right end stays visible, never transparent")
		local w = P.items[1]._w
		check(w == 270 and P.itemBar:IsShown(), "share: minimum with the bar")
		check(near(filled(P.items[1]), w * 0.6) and near(filled(P.items[2]), w * 0.3) and near(filled(P.items[3]), w * 0.1)
			and not P.items[4].share:IsShown() and not P.items[5].share:IsShown(), "share: 60/30/10 of the row; zeros unfilled; the top item is not full width")
		check(shareTip(P.items[1]) == "60%" and shareTip(P.items[2]) == "30%" and shareTip(P.items[3]) == "10%" and shareTip(P.items[4]) == "0%"
			and select(2, shareTip(P.items[1])) == "Loot value share", "share: hover percents of loot value")
		check(P.items[1].name:GetText() == "Alpha" and P.items[3].name:GetText() == "Charlie", "share: value order unchanged")
		-- Scrolling and resizing repaint cached shares: no list or report work.
		local l0, b0 = lists, builds
		down(P.grip)
		P.itemBar:SetValue(2)
		check(P.items[1].name:GetText() == "Charlie" and near(filled(P.items[1]), w * 0.1) and shareTip(P.items[1]) == "10%"
			and not P.items[2].share:IsShown(), "share: an offscreen leader still counts; scrolling does not renormalize the page")
		check(near(hue(P.items[1]), 0.1), "share: a rebound row takes its new item's hue, not the old one's")
		P.itemBar:SetValue(0)
		P:SetSize(408, 540)
		local w2 = P.items[1]._w
		check(w2 == 388 and not P.itemBar:IsShown() and near(filled(P.items[1]), w2 * 0.6) and near(filled(P.items[3]), w2 * 0.1)
			and shareTip(P.items[1]) == "60%", "share: a wider, taller window without the bar: same percent, the row's width")
		P:SetSize(300, 600)
		check(near(frac(2), 0.3) and shareTip(P.items[2]) == "30%", "share: taller window")
		P:SetSize(300, 202)
		check(lists == l0 and builds == b0, "share: scroll and resize rebuild nothing")
		check(near(hue(P.items[1]), 1) and near(hue(P.items[3]), 0.1), "share: scroll and resize keep each item's hue")
		up(P.grip)
		for i, m in ipairs(P.items) do
			check(#m._textures == 2, "share: one fill per pooled row " .. i)
		end
		-- A new pickup renormalizes every row and the open hover.
		P.items[2]._scripts.OnEnter(P.items[2])
		local D = entry(8, "Delta", 10000)
		cur = { D, A, B, C }
		Panel.Refresh()
		local function tipShare()
			for _, l in ipairs(GameTooltip._tipLines) do
				if l[1] == "Loot value share" then
					return l[2]
				end
			end
		end
		check(P.items[1].name:GetText() == "Delta" and near(frac(1), 0.5) and near(frac(2), 0.3) and near(frac(3), 0.15) and near(frac(4), 0.05) and not P.items[5]:IsShown() and not P.items[5].share:IsShown(),
			"share: a new pickup changes every share; a freed row keeps no fill")
		check(GameTooltip:IsOwned(P.items[2]) and GameTooltip._tipLines[1][1] == "Alpha" and tipShare() == "30%", "share: the open hover follows")
		GameTooltip:Hide()
		-- Unknown copies: the known subtotal counts, the hover says so; unpriced and tiny.
		cur = { entry(9, "Echo", 7999), entry(10, "Partial", 2000, 2), entry(11, "Tiny", 1), entry(12, "Unpriced", nil) }
		Panel.Refresh()
		local _, label = shareTip(P.items[1])
		check(label == "Share of known loot value" and shareTip(P.items[1]) == "80%" and shareTip(P.items[2]) == "20%"
			and near(frac(2), 0.2), "share: known subtotals over the known value, labelled honestly")
		check(shareTip(P.items[3]) == "<0.1%" and P.items[3].share:IsShown() and near(frac(3), 1 / 10000),
			"share: a tiny share is its true sliver, <0.1% on hover")
		check(P.items[4].name:GetText() == "Unpriced" and not P.items[4].share:IsShown() and shareTip(P.items[4]) == nil
			and P.items[4].amount:GetText() == ns.Money.Colorize("?", "unknown"), "share: unpriced keeps ?, no fill or share")
		huesMatch(cur, "share: partial hues")
		cur = { entry(13, "Third", 1000), entry(14, "Thirds", 2000) }
		Panel.Refresh()
		check(shareTip(P.items[1]) == "33.3%" and shareTip(P.items[2]) == "66.7%" and select(2, shareTip(P.items[1])) == "Loot value share", "share: one decimal")
		-- Nothing known: no fills, no share, no division.
		cur = { entry(15, "Nil", nil), entry(16, "Naught", 0) }
		Panel.Refresh()
		for i = 1, 2 do
			check(not P.items[i].share:IsShown() and shareTip(P.items[i]) == nil, "share: no known value, no fill or share " .. i)
		end
		-- Another session, then an empty one: no stale fills.
		cur = { A, B, C }
		Panel.Refresh()
		session = {}
		cur = { entry(17, "Solo", 500) }
		Panel.Refresh()
		check(near(frac(1), 1) and shareTip(P.items[1]) == "100%" and not P.items[2].share:IsShown() and not P.items[3].share:IsShown(),
			"share: another session's sole item is all of it; old fills gone")
		check(near(hue(P.items[1]), 1), "share: a sole contributor is green")
		-- Hue examples over one active hour; qty copies, value in copper.
		local function lot(i, name, qty, value, unknown)
			unknown = unknown or 0
			local known = qty - unknown
			return { itemID = 320000 + i, name = name, qty = qty, value = value, unknown = unknown, known = known,
				unit = value and known > 0 and value / known or nil, perHour = qty, valuePerHour = value,
				row = { inBy = { loot = qty }, acquiredRoutes = { AH = known }, acquiredNotes = {} } }
		end
		-- 100 cheap copies and two dear ones, 10g each: equal bars and rates;
		-- the dear pair is greener, the bulk not punished below its half.
		cur = { lot(1, "Bulk", 100, 100000), lot(2, "Gems", 2, 100000) }
		Panel.Refresh()
		check(near(frac(1), 0.5) and near(frac(2), 0.5) and P.items[1].amount:GetText() == ns.Money.Format(100000) .. "/h"
			and P.items[2].amount:GetText() == P.items[1].amount:GetText(), "hue: equal shares, equal 10g/h")
		check(hue(P.items[2]) > hue(P.items[1]) and near(hue(P.items[2]), 1) and hue(P.items[1]) >= 0.5, "hue: the dear pair is greener; bulk keeps its share: "
			.. hue(P.items[1]) .. "," .. hue(P.items[2]))
		huesMatch(cur, "hue: bulk and gems")
		-- A bulk material making 80% of the value, each copy 0.05%: still strongly green.
		cur = { lot(3, "Cloth", 2000, 800000), lot(4, "Ore", 5, 50000), lot(5, "Herb", 5, 50000), lot(6, "Leather", 10, 50000), lot(7, "Meat", 20, 50000) }
		Panel.Refresh()
		check(P.items[1].name:GetText() == "Cloth" and near(frac(1), 0.8) and near(hue(P.items[1]), 0.8), "hue: an 80% bulk contributor is strongly green: " .. hue(P.items[1]))
		huesMatch(cur, "hue: bulk majority")
		-- Equal unit values: hue follows share, monotonic, small ones yellow-side.
		cur = { lot(8, "Six", 6, 600), lot(9, "Three", 3, 300), lot(10, "One", 1, 100) }
		Panel.Refresh()
		check(near(hue(P.items[1]), 0.6) and near(hue(P.items[2]), 0.3) and near(hue(P.items[3]), 0.1), "hue: equal unit values follow share, none green by tying")
		-- Same share, rising unit value: never less green; full at four times the average.
		cur = { lot(11, "Three", 400, 1200), lot(12, "Four", 300, 1200), lot(13, "Six", 200, 1200), lot(14, "Twelve", 100, 1200) }
		Panel.Refresh()
		local hs = {}
		for i = 1, 4 do
			hs[i] = hue(P.items[i])
		end
		local order = {}
		for i = 1, 4 do
			order[i] = P.items[i].name:GetText()
		end
		check(table.concat(order, ",") == "Three,Four,Six,Twelve" and near(hs[1], 0.25) and near(hs[2], 0.25) and near(hs[3], 0.25)
			and near(hs[4], math.log(2.5) / math.log(4)) and hs[4] > hs[3], "hue: a higher unit value never lowers the hue: " .. table.concat(hs, ","))
		-- Unknown copies dilute neither an item's unit value nor the average,
		-- including an unpriced item scrolled out of view; a known zero's
		-- copies count in the average but it gets no fill.
		cur = { lot(15, "Half", 10, 2000, 8), lot(16, "Other", 2, 2000), lot(17, "Nought", 1, 0) }
		for _, z in ipairs(zeros(18, 21)) do
			z.value, z.unknown, z.known, z.unit = nil, 4, 0, nil
			cur[#cur + 1] = z
		end
		cur[#cur + 1] = lot(22, "Hidden", 500, nil, 500)
		Panel.Refresh()
		check(P.more:IsShown() and near(hue(P.items[1]), 0.5) and near(hue(P.items[2]), 0.5) and not P.items[3].share:IsShown(),
			"hue: unknown copies excluded; equal known units follow share: " .. hue(P.items[1]) .. "," .. hue(P.items[2]))
		huesMatch(cur, "hue: unknown copies")
		for _ = 1, 3 do
			Panel.Refresh()
		end
		for i, m in ipairs(P.items) do
			check(#m._textures == 2, "hue: recoloring adds no textures " .. i)
		end
		cur = {}
		Panel.Refresh()
		check(P.items[1]:IsShown() and plain(P.items[1].name:GetText()) == "No items yet" and not P.items[1].share:IsShown(), "share: the empty row has no fill")
		-- Clients: the older gradient call, or a solid fill where none exists;
		-- either way the same widths, and no errors.
		cur = { A, B, C }
		for _, api in ipairs({ "alpha", "none" }) do
			gradientAPI = api
			for i = #P.items, 1, -1 do
				P.items[i]:Hide()
				P.items[i] = nil
			end
			Panel.Refresh()
			local m = P.items[1]
			local t = m.share
			check(near(frac(1), 0.6) and near(frac(2), 0.3) and shareTip(m) == "60%", api .. " client: same widths and percents")
			if api == "alpha" then
				check(rawget(t, "_gradient") and t._gradient[1] == "HORIZONTAL" and near(t._gradient[2][4], 0.32) and near(t._gradient[3][4], 0.20), "alpha client: the same visible gradient")
			else
				check(rawget(t, "_gradient") == nil and t._colorTex[1] < 1 and near(t._colorTex[4], 0.26), "no-gradient client: a visible solid fill")
			end
			check(select(2, hue(m)) and near(hue(m), 0.6) and near(hue(P.items[3]), 0.1), api .. " client: the same hues")
			huesMatch(cur, api .. " client")
		end
		gradientAPI = "color"
		Rpt.Acquired, M.Build = realAcquired, realBuild
		drag(P, 310, 220)
		Panel.Refresh()
	end

	-- Smaller screen: sizes fit without saving the fit; bounds never invert.
	UIParent:SetSize(700, 240)
	P._scripts.OnEvent(P, "DISPLAY_SIZE_CHANGED")
	check(P._w == 310 and P._h == 220 and P._bounds[4] >= P._bounds[2] and P._bounds[3] >= P._bounds[1], "resize: fits a small screen")
	Panel.SetGraph(true)
	check(P._h == 352 and P._bounds[4] >= P._bounds[2] and panel.standard.h == 220, "resize: graph on a too-small screen keeps the minimum, saved size kept")
	Panel.SetGraph(false)
	UIParent:SetSize(1920, 1080)
	P._scripts.OnEvent(P, "DISPLAY_SIZE_CHANGED")

	-- Report: a wider and taller window refits the cached list; size saved; no
	-- rebuild per step.
	UI.Show()
	local F = LazyPharmFrame
	check(F._w == 760 and F._h == 560 and F.grip._parent == F and F._bounds[1] == 760 and F._bounds[2] == 560, "resize: report at its default and minimum")
	local grip = boxOf(F.grip, F._w)
	local list = boxOf(F.list, F._w)
	check(list.y + F.list._h <= F._h - (F._h - grip.y) - 0 or list.y + F.list._h <= F._h - 15, "resize: list clear of the grip")
	LazyPharmDB.ui.section = "items"
	UI.Refresh()
	local rows0, nameW0 = #rows_of(F), rows_of(F)[1].name._w
	b0 = builds
	down(F.grip)
	F:SetSize(1000, 700)
	local rows1 = #rows_of(F)
	check(builds == b0 and UI.ViewWidth() == 1000 - 28 and F.list._w == 972 and rows_of(F)[1].name._w > nameW0 and rows1 >= rows0,
		"resize: a larger report refits names and shows as many rows or more without a build")
	F:SetSize(860, 700)
	check(builds == b0 and F.list._w == 860 - 28, "resize: shrinking refits without a build")
	up(F.grip)
	check(LazyPharmDB.ui.size.w == 860 and LazyPharmDB.ui.size.h == 700 and LazyPharmDB.ui.point[1] == "TOPLEFT" and panel.standard.w == 310, "resize: report size saved alone")
	LazyPharmDB.ui.section = "overview"
	UI.Refresh()
	local r1 = rows_of(F)[1]
	check(r1._w == 860 - 28 - (F.bar:IsShown() and 10 or 0) and r1.value._point[4] + r1.value._w == r1._w, "resize: overview rows use the width")
	F:Hide()
	check(not UI.IsSizing(F), "resize: closing the report is clean")
	UI.Show()
	down(F.grip)
	F:SetSize(900, 720)
	F:Hide()
	check(not UI.IsSizing(F) and LazyPharmDB.ui.size.w == 900, "resize: hiding mid-drag ends it")
	UI.Show()
	check(s.state == state and #s.events == events and s.active == active and #M.History() == nhist, "resize: no view or size action records")

	-- Reload keeps every view's size.
	Rpt.Acquired, M.Build, Rpt.Timeline = acquired, build, timeline
	fire("PLAYER_LOGOUT")
	fire("ADDON_LOADED", "LazyPharm")
	fire("PLAYER_LOGIN")
	P = LazyPharmPanel
	check(LazyPharmFrame._w == 900 and LazyPharmFrame._h == 720, "resize: report size kept across reload")
	slash("")
	Panel.SetMode("standard")
	check(P._w == 310 and P._h == 220, "resize: Normal size kept across reload")
	Panel.SetGraph(true)
	check(P._w == 310 and P._h == 220 + 150 and LazyPharmDB.ui.panel.graphHeight == 150, "resize: reload keeps Normal's list above the graph")
	Panel.SetGraph(false)
	Panel.SetMode("mini")
	check(P._w == 232 and P._h == 100, "resize: Mini size kept across reload")
	UI.Show()
	up(LazyPharmFrame.grip, "RightButton")
	check(LazyPharmFrame._w == 760 and LazyPharmFrame._h == 560 and LazyPharmDB.ui.size.w == 760, "resize: report reset to default")
	Panel.SetMode("standard")
	slash("")
end

-- An open report item hover follows its row: pending dots until the rate is
-- ready, still while paused, then the number, frozen again by a pause.
do
	if M.Current() then
		M.Stop()
		M.Clear()
	end
	M.Start()
	local cur = M.Current()
	cur:In(4304, 1, "loot", { at = clock })
	UI.filter = nil
	LazyPharmDB.ui.section = "items"
	UI.OpenReport()
	local row
	for _, f in ipairs(rows_of(LazyPharmFrame)) do
		if f.data.row and f.data.row.itemID == 4304 then
			row = f
		end
	end
	-- The hover's three rates, as one line.
	local function rateLine()
		local v = {}
		for _, l in ipairs(GameTooltip._tipLines or {}) do
			if l[1] == "Gained/h" or l[1] == "Used/h" or l[1] == "Net/h" then
				v[#v + 1] = l[2]
			end
		end
		return #v == 3 and ("Gained/h %s, used/h %s, net/h %s"):format(v[1], v[2], v[3]) or nil
	end
	check(row ~= nil, "report hover: item row shown")
	row._scripts.OnEnter(row)
	local d1 = rateLine()
	check(plain(d1) == "Gained/h ..., used/h ..., net/h ..." and noWarming(d1), "report hover: pending dots before active time")
	M.Pause()
	UI.Refresh()
	local paused = rateLine()
	tick(2)
	UI.Refresh()
	check(GameTooltip:IsOwned(row) and rateLine() == paused and plain(paused) == "Gained/h ..., used/h ..., net/h ...", "report hover: paused pending dots stand still")
	M.Resume()
	tick(1)
	UI.Refresh()
	local ready = rateLine()
	check(GameTooltip:IsOwned(row) and ready and ready:find("^Gained/h %d") and not plain(ready):find("...", 1, true),
		"report hover: an open hover shows the rate once ready: " .. tostring(ready))
	M.Pause()
	UI.Refresh()
	local frozen = rateLine()
	tick(3)
	UI.Refresh()
	check(rateLine() == frozen and frozen == ready, "report hover: the rate freezes while paused")
	row._scripts.OnLeave(row)
	LazyPharmFrame:Hide()
	M.Stop()
end

-- Every kind of loot reaches Normal's list through the real events: vendor
-- trash, cooking meat, a random reagent, a worthless item and one without item
-- data, each with its acquired count and the value captured at pickup.
do
	ITEMS[33001] = { "Tender Wolf Meat", 1, 40, 20, "", 6, 7, 8, nil }
	ITEMS[33002] = { "Vibrant Plume", 1, 40, 20, "", 50, 15, 1, nil }
	ITEMS[33003] = { "Torn Fur", 0, 30, 10, "", 85, 15, 0, nil }
	ITEMS[33005] = { "Plain Pebble", 0, 1, 20, "", 0, 15, 0, nil }
	local quotes = { [33001] = 2500, [33002] = 4000 }
	local auc = _G.Auctionator
	_G.Auctionator = { API = { v1 = {
		GetAuctionPriceByItemID = function(_, id)
			return quotes[id]
		end,
		GetAuctionAgeByItemID = function()
			return 0
		end,
	} } }
	if M.Current() then
		M.Stop()
		M.Clear()
	end
	Panel.SetMode("standard")
	P.grip._scripts.OnMouseDown(P.grip, "LeftButton")
	P:SetSize(300, 202)
	P.grip._scripts.OnMouseUp(P.grip, "LeftButton")
	for slot = 1, 16 do
		setBag(nil, 0, 4, slot)
	end
	fire("BAG_UPDATE_DELAYED")
	M.Start("All loot")
	local cur = M.Current()
	LazyPharmFrame:Hide()
	if visibleView() ~= "standard" then
		slash("")
	end
	check(visibleView() == "standard" and P._w == 300 and P._h == 202, "all loot: minimum Normal shown")
	local slot, held = 0, {}
	local function loot(id, qty, twice)
		lootSlots = { { id = id, qty = qty, guid = "Creature-0-1-2-3-200-" .. id } }
		fire("LOOT_READY")
		fire("LOOT_OPENED")
		local line = "You receive loot: " .. link(id) .. (qty > 1 and ("x" .. qty) or "") .. "."
		local lid = chatLoot(line)
		if twice then
			fire("CHAT_MSG_LOOT", line, "", "", "", "", "", 0, 0, "", 0, lid) -- duplicate delivery
		end
		fire("LOOT_CLOSED")
		if not held[id] then
			slot = slot + 1
			held[id] = { slot = slot, qty = 0 }
		end
		held[id].qty = held[id].qty + qty
		setBag(id, held[id].qty, 4, held[id].slot)
		fire("BAG_UPDATE_DELAYED")
		tick(1)
	end
	loot(33003, 2)
	loot(33001, 2, true)
	loot(33003, 1)
	loot(33002, 1)
	loot(33001, 1)
	loot(33004, 1)
	loot(33005, 2)
	loot(5000, 1)
	chatLoot("Bob receives loot: " .. link(33001) .. "x4.")
	fire("BAG_UPDATE_DELAYED")
	local R = M.Build(cur)
	local byID = {}
	for _, e in ipairs(ns.Report.Acquired(R)) do
		byID[e.itemID] = e
	end
	local Mo = ns.Money
	local trash, meat, plume, unknown, pebble = byID[33003], byID[33001], byID[33002], byID[33004], byID[33005]
	check(trash and trash.qty == 3 and trash.value == 3 * 85 and trash.unit == 85, "all loot: vendor trash listed at its vendor price")
	check(meat and meat.qty == 3 and meat.unknown == 0 and meat.unit == R.byID[33001].acquiredValue / 3 and meat.unit > 6,
		"all loot: meat counted once through duplicate delivery and bags, at its AH quote")
	check(plume and plume.qty == 1 and plume.unknown == 0 and plume.unit > meat.unit, "all loot: a random reagent at its AH quote")
	check(unknown and unknown.qty == 1 and unknown.value == nil and unknown.name ~= nil and unknown.name ~= "", "all loot: an item without data is listed unpriced")
	check(pebble and pebble.qty == 2 and pebble.value == nil, "all loot: an item with no sale route is listed unpriced, not filtered")
	local n = 0
	for _ in pairs(byID) do
		n = n + 1
	end
	check(n == 6 and byID[5000].qty == 1, "all loot: exactly the six looted items, none from other players")
	-- Later quotes do not reprice what was looted.
	local meatValue, plumeValue = meat.value, plume.value
	quotes[33001], quotes[33002] = 9000, 1
	local R2 = M.Build(cur)
	check(R2.byID[33001].acquiredValue == meatValue and R2.byID[33002].acquiredValue == plumeValue, "all loot: captured values kept after quotes change")
	-- Selling the meat leaves its acquired count.
	fire("MERCHANT_SHOW")
	setBag(33001, 0, 4, held[33001].slot)
	money = money + 18
	fire("PLAYER_MONEY")
	fire("BAG_UPDATE_DELAYED")
	tick(4)
	fire("MERCHANT_CLOSED")
	check(cur.items[33001].outBy["vendor-sale"] == 3, "all loot: meat sold")
	Panel.Refresh()
	local seen = {}
	local function collect()
		for _, m in ipairs(P.items) do
			if m:IsShown() then
				seen[m.name:GetText()] = { m.count:GetText(), m.amount:GetText(), plain(m.amount:GetText()), rowsText(m.tip):match("\nSource\t([^\n]+)"), rowsText(m.tip) }
				local bad = rowFit(m)
				check(not bad, "all loot row " .. m.name:GetText() .. ": " .. tostring(bad))
			end
		end
	end
	check(shownItems() == 5 and P.itemBar:IsShown() and P.more.text:GetText() == "1-5 of 6", "all loot: five rows at the minimum, the rest by scrolling")
	collect()
	P.list._scripts.OnMouseWheel(P.list, -2)
	check(P.more.text:GetText() == "2-6 of 6", "all loot: the wheel reaches the last item")
	collect()
	-- Each row shows its value per hour; exact Each and Total stay on hover.
	local meatRow = seen["Tender Wolf Meat"]
	check(meatRow and meatRow[1] == "x 3" and meatRow[3]:find("/h$") and meatRow[5]:find("Total\t" .. plain(Mo.Format(meatValue)), 1, true)
		and meatRow[5]:find("\nValue/h\t", 1, true), "all loot: sold meat keeps its count and captured total")
	check(seen["Tender Wolf Meat"][4] == "AH" and seen["Vibrant Plume"][4] == "AH"
		and seen["Torn Fur"][4] == "Vendor" and seen[unknown.name][4] == nil and seen["Plain Pebble"][4] == nil,
		"all loot: sources on hover as captured after new quotes and a sale; none for unpriced items")
	check(seen["Torn Fur"] and seen["Torn Fur"][1] == "x 3" and seen["Torn Fur"][3]:find("/h$") and seen["Torn Fur"][5]:find("Each\t" .. plain(Mo.Format(85)), 1, true)
		and seen["Torn Fur"][5]:find("Total\t" .. plain(Mo.Format(255)), 1, true), "all loot: trash row")
	check(seen["Vibrant Plume"] and seen["Vibrant Plume"][1] == "x 1" and seen["Plain Pebble"] and seen["Plain Pebble"][1] == "x 2"
		and seen[unknown.name] and seen[unknown.name][1] == "x 1" and seen[unknown.name][2] == Mo.Colorize("?", "unknown") and seen["Broken Fang"][1] == "x 1", "all loot: reagent, worthless and unknown rows")
	-- A cleared session leaves no stale rows behind.
	M.Stop()
	M.Clear()
	Panel.Refresh()
	for i, m in ipairs(P.items) do
		check(m.count:GetText() == "" and m.amount:GetText() == "" and rawget(m, "source") == nil and not m.share:IsShown() and rawget(m, "tip") == nil,
			"all loot: cleared row " .. i)
	end
	_G.Auctionator = auc
end

-- The report's own session icons and history navigation: they act on the
-- latest session, keep a history view on its run by identity, and History
-- stays reachable with no current run.
do
	local F = LazyPharmFrame
	local function click(b)
		b._scripts.OnClick(b)
	end
	local function sessionRows()
		local out = {}
		for _, r in ipairs(rows_of(F)) do
			if r.data.session then
				out[#out + 1] = r
			end
		end
		return out
	end
	if M.Current() then
		M.Stop()
		M.Clear()
	end
	UI.filter = nil
	LazyPharmDB.ui.section = "overview"
	UI.OpenReport()
	local nhist = #M.History()
	check(M.Current() == nil and nhist >= 3 and reportStatus() == "idle" and plain(F.metaText:GetText()) == "No session", "report idle: no session, history kept")
	check(F.start:IsEnabled() and F.start.tip[1] == "Start" and not F.stop:IsEnabled() and not F.clear:IsEnabled(), "report idle: Start only")
	click(F.sessionsButton)
	check(UI.sessions and #sessionRows() == nhist and F.sessionsButton._locked, "report idle: History lists every saved session")
	click(F.live)
	check(not UI.sessions and UI.viewIndex == nil, "report idle: Latest leaves History")
	-- Step through history: older and newer are bounded.
	click(F.older)
	check(UI.viewIndex == 1 and F.newer:IsEnabled() and plain(F.metaText:GetText()):find("^History") and reportStatus() == "stopped", "report: Older opens the newest saved run")
	UI.ViewHistory(nhist)
	check(UI.viewIndex == nhist and not F.older:IsEnabled() and F.older.tip[2] == "No older session", "report: Older disabled at the oldest run")
	click(F.older)
	check(UI.viewIndex == nhist, "report: disabled Older stays put")
	click(F.newer)
	check(UI.viewIndex == nhist - 1, "report: Newer steps toward the latest")
	UI.ViewHistory(1)
	click(F.newer)
	check(UI.viewIndex == nil and not F.newer:IsEnabled(), "report: Newer from the newest saved run returns to the latest")

	-- Start, Pause, Resume, Stop and Clear from the report act on the latest run.
	local builds0 = 0
	UI.ViewHistory(2)
	local viewed = M.History()[2]
	click(F.start)
	local cur = M.Current()
	check(cur and cur.state == "recording" and #M.History() == nhist and UI.viewIndex == nil and reportStatus() == "recording"
		and F.start.tip[1] == "Pause" and F.stop:IsEnabled() and F.clear:IsEnabled(), "report Start records a new latest session and shows it")
	click(F.start)
	check(cur.state == "paused" and reportStatus() == "paused" and F.start.tip[1] == "Resume", "report Pause")
	click(F.start)
	check(cur.state == "recording" and M.Current() == cur, "report Resume")
	-- A history view keeps its run while the latest one is saved to history.
	UI.ViewHistory(2)
	check(M.History()[UI.viewIndex] == viewed and tipOf(F.clear):find("Acts on the latest session", 1, true), "report: history view, icons name the latest")
	M.Stop()
	M.Clear()
	UI.Refresh()
	check(UI.viewIndex == 3 and M.History()[UI.viewIndex] == viewed and #M.History() == nhist + 1, "report: history view stays on its run when a run is saved")
	M.Start("Report icons")
	cur = M.Current()
	UI.Refresh()
	check(M.History()[UI.viewIndex] == viewed and reportStatus() == "stopped" and F.start.tip[1] == "Pause", "report: a new latest run leaves the history view; icons follow the latest")
	click(F.stop)
	check(cur.state == "stopped" and UI.viewIndex == nil and M.Current() == cur and reportStatus() == "stopped" and F.start.tip[1] == "Start"
		and not F.stop:IsEnabled() and F.clear:IsEnabled(), "report Stop freezes the latest run and shows it")
	local net = M.Build(cur).net
	click(F.clear)
	check(M.Current() == nil and M.History()[1] == cur and #M.History() == nhist + 2 and cur.summary and M.Build(cur).net == net
		and UI.viewIndex == nil and reportStatus() == "idle", "report Clear saves the run to history and returns to idle")
	click(F.sessionsButton)
	local rows = sessionRows()
	check(#rows == nhist + 2 and rows[1].data.session == cur, "report: History after Clear lists the cleared run first")
	click(rows[1])
	check(UI.viewIndex == 1 and not UI.sessions and plain(F.metaText:GetText()):find("Report icons", 1, true), "report: a History row opens that exact run")

	-- Items lists every flow, not only acquisitions: purchases used up,
	-- transfers and opening stock used.
	UI.Select(nil)
	M.Start("Flows")
	cur = M.Current()
	cur:In(2589, 4, "ah-purchase", { at = clock })
	cur:Out(2589, 4, "craft-input", { at = clock })
	cur:In(4304, 2, "bank", { at = clock })
	cur:Out(3385, 1, "consumed", { at = clock })
	LazyPharmDB.ui.section = "items"
	UI.Refresh()
	local byID = {}
	for _, e in ipairs(UI.Sections.items(M.Build(cur)).lines) do
		if e.itemID then
			byID[e.itemID] = e
		end
	end
	local acquired = {}
	for _, e in ipairs(ns.Report.Acquired(M.Build(cur))) do
		acquired[e.itemID] = true
	end
	check(byID[2589] and byID[2589].qty[1] == "+4 -4" and byID[4304] and byID[4304].qty[1] == "+2" and byID[3385] and byID[3385].qty[1] == "-1"
		and not acquired[2589] and not acquired[4304] and not acquired[3385], "report Items: bought-and-used, transfer and opening-stock flows listed")
	local tip = {}
	for i, l in ipairs(byID[2589].tip()) do
		tip[i] = plain(type(l) == "table" and (l[1] .. "\t" .. tostring(l[2])) or l)
	end
	tip = table.concat(tip, "\n")
	check(tip:find("  AH purchase\t4", 1, true) and tip:find("  Crafting input\t4", 1, true) and not tip:find("Acquired", 1, true),
		"report Items: purchase hover names its flows, no acquired value")
	M.Stop()
	M.Clear()
end

-- A long list: a small pool of rows reaches the last of over 400 entries by
-- bar and wheel; scrolling and resizing build nothing; reused rows carry
-- their own entry; an open hover follows, freezes and closes cleanly.
do
	local F = LazyPharmFrame
	UI.OpenReport()
	M.Start("Long list")
	local cur = M.Current()
	for i = 1, 450 do
		cur:In(900000 + i, 1, "loot", { at = clock })
	end
	cur:In(4304, 3, "loot", { at = clock })
	LazyPharmDB.ui.section = "items"
	UI.Refresh()
	local realBuild, builds = M.Build, 0
	M.Build = function(...)
		builds = builds + 1
		return realBuild(...)
	end
	local lines = UI.Sections.items(realBuild(cur)).lines
	local rows = rows_of(F)
	local pool = #rows
	check(#lines == 451 and pool >= 20 and pool <= math.ceil(F.list._h / 16) + 1 and F.bar:IsShown(), "long list: a pool of rows for 451 entries: " .. pool)
	local _, max = F.bar:GetMinMaxValues()
	F.bar:SetValue(max)
	rows = rows_of(F)
	local last = rows[#rows]
	check(builds == 0 and last.data.key == lines[#lines].key and #rows == pool, "long list: the bar reaches the last entry, no build")
	check(tipOf(last):find(lines[#lines].text, 1, true) and last.name:GetText() == lines[#lines].text and not last.src:IsShown(),
		"long list: a reused row carries its own entry, hover and no stale source icon")
	last._scripts.OnLeave(last)
	rows[1]._scripts.OnMouseWheel(rows[1], 1)
	check(builds == 0 and rows_of(F)[1].data.key == lines[max - 2].key, "long list: the wheel scrolls back")
	F.bar:SetValue(100)
	local key = rows_of(F)[1].data.key
	cur:In(900300, 5, "loot", { at = clock })
	M.Build = realBuild
	UI.Refresh()
	check(rows_of(F)[1].data.key == key, "long list: a live rerank keeps the first entry shown")
	M.Build = function(...)
		builds = builds + 1
		return realBuild(...)
	end
	builds = 0
	F.grip._scripts.OnMouseDown(F.grip, "LeftButton")
	F:SetSize(900, 760)
	check(builds == 0 and #rows_of(F) > pool and rows_of(F)[1].data.key == key, "long list: a taller window shows more entries, no build")
	F.grip._scripts.OnMouseUp(F.grip, "LeftButton")
	F.grip._scripts.OnMouseUp(F.grip, "RightButton")
	LazyPharmDB.ui.section = "overview"
	M.Build = realBuild
	UI.Refresh()
	check(rows_of(F)[1].data.key == "wallet" and not F.bar:IsShown() or F.bar:GetValue() == 0, "long list: another section starts at the top")
	-- Hover lifecycle: follows live values, freezes while paused or stopped,
	-- closes with its row, never closes another owner's tooltip.
	LazyPharmDB.ui.section = "items"
	UI.Refresh()
	local row = rows_of(F)[1]
	row._scripts.OnEnter(row)
	local before = tipOf(row)
	M.Pause()
	UI.Refresh()
	local paused = tipOf(row)
	tick(3)
	UI.Refresh()
	check(GameTooltip:IsOwned(row) and tipOf(row) == paused, "long list: an open hover stands still while paused")
	M.Resume()
	M.Stop()
	UI.Refresh()
	local stopped = tipOf(row)
	tick(3)
	UI.Refresh()
	check(GameTooltip:IsOwned(row) and tipOf(row) == stopped and before ~= nil, "long list: an open hover stands still once stopped")
	M.Clear()
	UI.Refresh()
	check(not GameTooltip:IsOwned(row) and row.data.kind == "note" and #rows_of(F) == 1, "long list: Clear closes the hover with its row")
	local other = UIParent
	GameTooltip:SetOwner(other)
	GameTooltip:Show()
	UI.Refresh()
	F:Hide()
	check(GameTooltip:IsOwned(other), "report: another owner's tooltip is left alone")
	GameTooltip:Hide()
	-- Hidden, the report does no work.
	M.Start("Quiet")
	Panel.Hide(true)
	M.Build = function(...)
		builds = builds + 1
		return realBuild(...)
	end
	builds = 0
	tick(5)
	check(builds == 0 and not Panel.IsShown() and not F:IsShown(), "report: hidden report builds nothing")
	M.Build = realBuild
	M.Stop()
	M.Clear()
	-- History after a reload with no current run.
	fire("PLAYER_LOGOUT")
	fire("ADDON_LOADED", "LazyPharm")
	fire("PLAYER_LOGIN")
	UI.Show()
	UI.ShowSessions(true)
	local n = 0
	for _, r in ipairs(rows_of(LazyPharmFrame)) do
		n = n + (r.data.session and 1 or 0)
	end
	check(M.Current() == nil and n == #M.History() and n > 0, "report: History after reload with no current run")
	LazyPharmFrame:Hide()
end

-- Session icons pressed while History is listed return to the latest report.
-- Shortened amounts keep their exact text on hover, beside a row's own hover
-- lines or as the whole hover, and follow a resize.
do
	local F = LazyPharmFrame
	local function click(b)
		b._scripts.OnClick(b)
	end
	if M.Current() then
		M.Stop()
		M.Clear()
	end
	UI.filter = nil
	LazyPharmDB.ui.section = "overview"
	UI.OpenReport()
	local nhist = #M.History()
	local steps = {
		{ "Start", "recording" }, { "Pause", "paused" }, { "Resume", "recording" }, { "Stop", "stopped" }, { "Clear", nil },
	}
	for _, st in ipairs(steps) do
		UI.ShowSessions(true)
		local b = (st[1] == "Stop" and F.stop) or (st[1] == "Clear" and F.clear) or F.start
		click(b)
		local cur = M.Current()
		check(not UI.sessions and not F.sessionsButton._locked and not F.title:GetText():find("Sessions", 1, true) and UI.viewIndex == nil
			and (cur and cur.state) == st[2] and reportStatus() == (st[2] or "idle"), "History " .. st[1] .. " returns to the latest report")
	end
	check(#M.History() == nhist + 1, "History actions saved the run once")

	-- A huge vendor sale among many cash categories: shortened beside the bar.
	M.Start("Exact amounts")
	local cur = M.Current()
	local v = 1234567890123456
	cur:Money(v, "vendor-sale", time())
	for i = 1, 30 do
		cur:Money(1, "smoke-" .. i, time())
	end
	cur:Money(v, "loot", time())
	LazyPharmDB.ui.section = "gold"
	UI.Refresh()
	local _, last = F.bar:GetMinMaxValues()
	F.bar:SetValue(last)
	local function rowOf(key)
		for _, r in ipairs(rows_of(F)) do
			if r.data.key == key then
				return r
			end
		end
	end
	local exact = plain(ns.Money.Format(v, { sign = true }))
	local sale = rowOf("Cash invendor-sale")
	local hover = sale and tipOf(sale) or ""
	check(sale and plain(sale.value:GetText()) ~= exact and hover:find("Actual cash", 1, true) and hover:find("\nVendor sales\t" .. exact, 1, true),
		"shortened amount: exact value after the row's own hover: " .. hover)
	_, last = F.bar:GetMinMaxValues()
	F.bar:SetValue(0)
	local coins = rowOf("Cash inloot")
	hover = coins and tipOf(coins) or ""
	check(coins and plain(coins.value:GetText()) ~= exact and hover == "Coins looted\nCoins looted\t" .. exact, "shortened amount: exact value as the whole hover: " .. hover)
	-- A wider window shows the exact amount; the open hover drops the extra line.
	sale = rowOf("Cash invendor-sale") or coins
	sale._scripts.OnEnter(sale)
	F.grip._scripts.OnMouseDown(F.grip, "LeftButton")
	F:SetSize(1600, 560)
	F.grip._scripts.OnMouseUp(F.grip, "LeftButton")
	local function lines()
		local out = {}
		for i, l in ipairs(GameTooltip._tipLines or {}) do
			out[i] = plain(l[2] and (l[1] .. "\t" .. l[2]) or l[1])
		end
		return table.concat(out, "\n")
	end
	check(plain(sale.value:GetText()) == exact and (not GameTooltip:IsOwned(sale) or not lines():find(exact, 1, true)),
		"shortened amount: an open hover follows the resize: " .. lines())
	F.grip._scripts.OnMouseUp(F.grip, "RightButton")
	GameTooltip:Hide()

	-- A range keeps both endpoints on hover; quantities and per-hour amounts are named.
	local gold = UI.Sections.gold
	UI.Sections.gold = function()
		return {
			cols = { qty = 20, value = 60, value2 = 60 },
			names = { qty = "Farmed", value2 = "Per hour" },
			lines = {
				{ kind = "item", key = "r", itemID = 4304, text = "Range", qty = { "123456", "123k" }, value = { "1111111 low – 9999999 high", "1M – 10M" },
					value2 = { "+5555555555555/h", "+5.6T/h" } },
			},
		}
	end
	UI.Refresh()
	local r = rows_of(F)[1]
	hover = tipOf(r)
	check(plain(r.value:GetText()) == "1M – 10M" and hover:find("\nAmount\t1111111 low – 9999999 high", 1, true) and hover:find("\nFarmed\t123456", 1, true)
		and hover:find("\nPer hour\t+5555555555555/h", 1, true), "shortened range, quantity and rate: exact on hover: " .. hover)
	r._scripts.OnLeave(r)
	UI.Sections.gold = gold
	LazyPharmDB.ui.section = "overview"
	M.Stop()
	M.Clear()
	F:Hide()
end

-- Floating gold/hour gains: optional, off by default, shown only for newly
-- booked world loot, gathering and loot cash, once each, as the burst's
-- contribution to the session rate. They never change the run.
do
	local Fl, Mo, C, S = ns.Floating, ns.Money, LazyPharmConfig, LazyPharmDB.settings
	local FF = LazyPharmFloating
	local GOLD, SILVER, COPPER = Mo.GOLD_ICON, Mo.SILVER_ICON, Mo.COPPER_ICON
	local auc = _G.Auctionator
	local quotes = { [4304] = 1000 }
	_G.Auctionator = { API = { v1 = {
		GetAuctionPriceByItemID = function(_, id)
			return quotes[id]
		end,
		GetAuctionAgeByItemID = function()
			return 0
		end,
	} } }
	if M.Current() then
		M.Stop()
		M.Clear()
	end
	-- Every LazyPharm window hidden: popups do not depend on them.
	P:Hide()
	LazyPharmFrame:Hide()
	-- Free bag slots for the fixtures.
	for slot = 1, 16 do
		setBag(nil, 0, 2, slot)
	end
	local held, nextSlot = {}, 0
	local function bag(id, delta)
		if not held[id] then
			nextSlot = nextSlot + 1
			held[id] = { slot = nextSlot, qty = 0 }
		end
		held[id].qty = held[id].qty + delta
		setBag(id, held[id].qty, 2, held[id].slot)
		fire("BAG_UPDATE_DELAYED")
	end
	local function shown()
		local out = {}
		for _, l in ipairs(Fl.lines) do
			if l:IsShown() then
				out[#out + 1] = l:GetText()
			end
		end
		return out
	end
	-- Runs the floating frame's update at a later moment of GetTime only, so
	-- the run's active time stays as it is.
	local function frameAt(dt)
		local f = FF:GetScript("OnUpdate")
		if f then
			local gt = _G.GetTime
			_G.GetTime = function()
				return clock + dt
			end
			f(FF, dt)
			_G.GetTime = gt
		end
	end
	-- Ends any pending burst; returns the texts it showed, then lets every
	-- line finish.
	local function popups()
		frameAt(1)
		local out = shown()
		frameAt(10)
		return out
	end
	local function lootWindow(slots)
		lootSlots = slots
		fire("LOOT_READY")
		fire("LOOT_OPENED")
	end
	local function clickBox(on)
		C.floating:SetChecked(on)
		C.floating._scripts.OnClick(C.floating)
	end

	check(S.floatingGains == false and not Fl.Enabled(), "floating gains: off by default")
	check(FF and #Fl.lines == 3 and FF._parent == UIParent, "floating gains: one screen-space frame, three lines")
	M.Start("Floating")
	local cur = M.Current()
	local t0 = clock
	-- Off: no popup work at all.
	lootWindow({})
	money = money + 10000
	fire("PLAYER_MONEY")
	fire("LOOT_CLOSED")
	check(FF:GetScript("OnUpdate") == nil and #popups() == 0, "floating gains: off does nothing")

	-- The checkbox applies at once and saves; earlier gains are not replayed.
	slash("config")
	check(C.floating:GetChecked() == false and C.floatingLabel:GetText() == "Floating gold/hour gains", "floating gains: unchecked box, labelled")
	clickBox(true)
	check(S.floatingGains == true and Fl.Enabled() and FF:GetScript("OnUpdate") == nil and #popups() == 0,
		"floating gains: enabled at once, no replay of the session so far")
	-- The price draft and its defaults never change it.
	C.defaults._scripts.OnClick(C.defaults)
	C.apply._scripts.OnClick(C.apply)
	C:Hide()
	check(S.floatingGains == true and S.maxAgeDays == 3, "floating gains: pricing defaults, apply and closing keep the checkbox")
	slash("config")
	check(C.floating:GetChecked() == true, "floating gains: reopened settings show it on")
	C:Hide()

	-- 1g of loot cash at 600 active seconds adds 6g/h; at 7200, 50s/h.
	local function cashAt(active, amount)
		clock = t0 + active
		lootWindow({})
		money = money + amount
		fire("PLAYER_MONEY")
		fire("LOOT_CLOSED")
		fire("CHAT_MSG_MONEY", "You loot " .. amount .. " Copper") -- the coin line for the same cash
	end
	local loot0, events0 = cur.money.inBy.loot or 0, cur.seq
	cashAt(600, 10000)
	local p = popups()
	check(#p == 1 and p[1] == "+6 " .. GOLD .. "/h", "floating gains: 1g at 10 minutes is +6g/h: " .. tostring(p[1]))
	check(cur.money.inBy.loot == loot0 + 10000 and cur.seq > events0, "floating gains: the cash is booked once, as before")
	cashAt(7200, 10000)
	p = popups()
	check(#p == 1 and p[1] == "+50 " .. SILVER .. "/h", "floating gains: 1g at two hours is +50s/h: " .. tostring(p[1]))
	-- A tiny gain stays positive; a large one is not capped.
	cashAt(7250, 1)
	p = popups()
	check(#p == 1 and p[1] == "+<1 " .. COPPER .. "/h", "floating gains: a tiny gain is <1c/h, never +0: " .. tostring(p[1]))
	cashAt(7260, 2000000000)
	p = popups()
	check(#p == 1 and p[1] == "+99173.6 " .. GOLD .. "/h", "floating gains: a large gain is shown in full: " .. tostring(p[1]))
	-- No drift from idle time: the denominator is active time only.
	clock = t0 + 7300
	M.Pause()
	clock = clock + 5000
	M.Resume()
	check(FF:GetScript("OnUpdate") == nil and #popups() == 0, "floating gains: pause and resume show nothing")
	clock = clock + 10800 - cur:ActiveSeconds(clock)
	lootWindow({})
	money = money + 10000
	fire("PLAYER_MONEY")
	fire("LOOT_CLOSED")
	p = popups()
	check(cur:ActiveSeconds(clock) == 10800 and #p == 1 and p[1] == "+33.3 " .. SILVER .. "/h", "floating gains: paused time is excluded: " .. tostring(p[1]))

	-- Wallet first, then the coin line: one reward. Coin line first: one reward.
	local base = cur:ActiveSeconds(clock)
	money = money + 3600
	fire("PLAYER_MONEY")
	check(FF:GetScript("OnUpdate") == nil, "floating gains: an unexplained wallet gain is no reward yet")
	fire("CHAT_MSG_MONEY", "You loot 36 Silver")
	p = popups()
	check(#p == 1 and plain(p[1]) == plain(Fl.Text(3600, base)) and cur.money.inBy.loot >= 3600,
		"floating gains: wallet then coin line is one reward")
	fire("CHAT_MSG_MONEY", "You loot 36 Silver")
	money = money + 3600
	fire("PLAYER_MONEY")
	p = popups()
	check(#p == 1, "floating gains: coin line then wallet is one reward")

	-- Items and coins from one loot window merge into one line at their captured values.
	clock = clock + 3600 - cur:ActiveSeconds(clock) % 3600
	local act = cur:ActiveSeconds(clock)
	lootWindow({ { id = 4304, qty = 2, guid = "Creature-0-1-2-3-300-1" } })
	chatLoot("You receive loot: " .. link(4304) .. "x2.")
	money = money + 250
	fire("PLAYER_MONEY")
	fire("LOOT_CLOSED")
	bag(4304, 2)
	quotes[4304] = 999999 -- a newer quote does not reprice the pickup
	p = popups()
	local expect = math.floor((2 * 1000 + 250) * 3600 / act * 10 + 0.5) / 10
	check(#p == 1 and plain(p[1]) == "+" .. (("%.1f"):format(expect / 100):gsub("%.0$", "")) .. " " .. SILVER .. "/h",
		"floating gains: items and coins merge, at captured values: " .. tostring(p[1]) .. " want " .. expect)
	quotes[4304] = 1000

	-- Bags first, receipt later: one reward, when the receipt establishes it.
	lootWindow({ { id = 4304, qty = 1, guid = "Creature-0-1-2-3-300-2" } })
	bag(4304, 1)
	tick(4)
	check(cur.items[4304].inBy.unknown == 1 and FF:GetScript("OnUpdate") == nil, "floating gains: an unexplained bag gain is no reward")
	local lid = chatLoot("You receive loot: " .. link(4304) .. ".")
	fire("CHAT_MSG_LOOT", "You receive loot: " .. link(4304) .. ".", "", "", "", "", "", 0, 0, "", 0, lid) -- duplicate
	fire("LOOT_CLOSED")
	p = popups()
	check(#p == 1 and cur.items[4304].inBy.unknown == nil and plain(p[1]) == plain(Fl.Text(1000, (cur:ActiveSeconds(clock)))),
		"floating gains: bags then receipt is one reward: " .. tostring(p[1]))
	tick(4)
	check(#popups() == 0, "floating gains: settled bags add no second reward")

	-- Gathering: same semantics; a failed cast or another player's loot shows nothing.
	fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-fl-mine", 2575)
	lootWindow({ { id = 2772, qty = 3, guid = "GameObject-0-1-2-3-1735-9" } })
	chatLoot("You receive loot: " .. link(2772) .. "x3.")
	fire("LOOT_CLOSED")
	bag(2772, 3)
	p = popups()
	check(#p == 1 and cur.items[2772].inBy.mining == 3 and plain(p[1]) == plain(Fl.Text(3 * 150, (cur:ActiveSeconds(clock)))),
		"floating gains: mining counts at its captured vendor value: " .. tostring(p[1]))
	fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-fl-herb", 2366)
	fire("UNIT_SPELLCAST_FAILED", "player", "cast-fl-herb", 2366)
	chatLoot("Bob receives loot: " .. link(3818) .. "x2.")
	check(#popups() == 0, "floating gains: failed gather and other players' loot show nothing")

	-- Purchases, sales and transfers are no rewards.
	fire("MERCHANT_SHOW")
	money = money - 500
	fire("PLAYER_MONEY")
	chatLoot("You receive item: " .. link(3385) .. ".")
	bag(3385, 1)
	money = money + 300
	bag(2772, -3)
	fire("PLAYER_MONEY")
	tick(4)
	fire("MERCHANT_CLOSED")
	check(cur.items[3385].inBy.purchase == 1 and cur.items[2772].outBy["vendor-sale"] == 3 and #popups() == 0,
		"floating gains: purchases and vendor sales show nothing")

	-- Unpriced: no number alone; with coins, the known part and a partial mark.
	lootWindow({ { id = 55555, qty = 1, guid = "Creature-0-1-2-3-300-3" } })
	chatLoot("You receive loot: |cffffffff|Hitem:55555::::::::60:::::|h[Mystery]|h|r.")
	fire("LOOT_CLOSED")
	bag(55555, 1)
	check(cur.items[55555].inBy.loot == 1 and #popups() == 0, "floating gains: a wholly unpriced gain shows no number")
	lootWindow({ { id = 55555, qty = 1, guid = "Creature-0-1-2-3-300-4" } })
	chatLoot("You receive loot: |cffffffff|Hitem:55555::::::::60:::::|h[Mystery]|h|r.")
	money = money + 100
	fire("PLAYER_MONEY")
	fire("LOOT_CLOSED")
	bag(55555, 1)
	p = popups()
	check(#p == 1 and plain(p[1]) == plain(Fl.Text(100, (cur:ActiveSeconds(clock)))) .. "*", "floating gains: partial batch marked: " .. tostring(p[1]))

	-- Separate bursts keep separate lines; at most three at once; idle stops.
	for i = 1, 5 do
		lootWindow({})
		money = money + 100 * i
		fire("PLAYER_MONEY")
		fire("LOOT_CLOSED")
		frameAt(0.3 * i)
	end
	local n = #shown()
	check(n == 3, "floating gains: separate bursts reuse at most three lines: " .. n)
	for _, l in ipairs(Fl.lines) do
		check(not l:IsShown() or (l:GetAlpha() > 0 and l:GetAlpha() <= 1), "floating gains: line alpha in range")
	end
	frameAt(10)
	check(#shown() == 0 and FF:GetScript("OnUpdate") == nil, "floating gains: lines fade out and the update stops")

	-- Raw event log full: rewards still come from the booked facts.
	local maxEvents = ns.Session.MAX_EVENTS
	ns.Session.MAX_EVENTS = #cur.events
	lootWindow({})
	money = money + 500
	fire("PLAYER_MONEY")
	fire("LOOT_CLOSED")
	check(cur.eventsDropped > 0 and #popups() == 1, "floating gains: shown with the raw log full")
	ns.Session.MAX_EVENTS = maxEvents

	-- Switching off or a lifecycle change drops pending and visible gains.
	lootWindow({})
	money = money + 500
	fire("PLAYER_MONEY")
	fire("LOOT_CLOSED")
	slash("config")
	clickBox(false)
	check(S.floatingGains == false and FF:GetScript("OnUpdate") == nil and #popups() == 0, "floating gains: off cancels a pending burst")
	clickBox(true)
	check(#popups() == 0, "floating gains: on again replays nothing")
	C:Hide()
	for _, act in ipairs({ "Pause", "Stop" }) do
		lootWindow({})
		money = money + 500
		fire("PLAYER_MONEY")
		fire("LOOT_CLOSED")
		frameAt(0.5)
		lootWindow({})
		money = money + 500
		fire("PLAYER_MONEY")
		fire("LOOT_CLOSED")
		M[act]()
		check(FF:GetScript("OnUpdate") == nil and #shown() == 0 and #popups() == 0, "floating gains: " .. act .. " clears lines and pending gains")
		if act == "Pause" then
			M.Resume()
		end
	end
	-- Stopped, cleared and history runs never show gains.
	M.Clear()
	UI.ViewHistory(1)
	UI.Show()
	LazyPharmFrame:Hide()
	check(#popups() == 0, "floating gains: viewing history shows nothing")

	-- With no active time yet: the raw amount, without /h.
	M.Start("Floating zero")
	lootWindow({})
	money = money + 250
	fire("PLAYER_MONEY")
	fire("LOOT_CLOSED")
	p = popups()
	check(M.Current():ActiveSeconds(clock) == 0 and #p == 1 and p[1] == "+2.5 " .. SILVER, "floating gains: zero active time shows the amount only: " .. tostring(p[1]))
	M.Stop()
	M.Clear()

	-- Reload: the setting persists; nothing is replayed.
	fire("PLAYER_LOGOUT")
	LazyPharmDB = ns.Store.Normalize(LazyPharmDB)
	check(LazyPharmDB.settings.floatingGains == true and #popups() == 0, "floating gains: saved across reload, no replay")
	_G.Auctionator = auc
end

-- A newer saved schema disables recording without touching data.
LazyPharmDB = { schema = 3, keep = true }
fire("ADDON_LOADED", "LazyPharm")
check(LazyPharmDB.keep == true and LazyPharmDB.settings == nil, "newer schema left untouched")
do
	local cur, nhist = M.Current(), #M.History()
	local ok = M.Clear()
	check(not ok and M.Current() == cur and #M.History() == nhist, "Clear refuses newer saved data")
end

if failures > 0 then
	print(("smoke: %d failure(s)"):format(failures))
	os.exit(1)
end
print("smoke ok")
