local _, ns = ...

-- The settings window: price assumptions (a draft applied together with
-- Apply prices), immediate panel and pin actions, and read-only status. It
-- never starts, pauses or stops a run and never reprices recorded pickups.
local Config = {}
ns.Config = Config

local Money = ns.Money

local frame
-- The price draft: text last shown from saved settings, boxes filled by
-- Pricing defaults, and the fee source those defaults restore.
local shown, pending, draftSource = {}, {}, nil
local WIDTH, HEIGHT = 400, 536
local PAD = 16
local INNER = WIDTH - 2 * PAD
local FIELD_X = 196 -- numeric inputs, their errors and the fee source
local LINE = 12 -- small font line height, for wrapped text blocks
Config.LAYOUT = { width = WIDTH, height = HEIGHT, inner = INNER, line = LINE }

local function main()
	return ns.Main
end

local function err(text)
	return "|cffff5555" .. text .. "|r"
end

local function label(font, x, y, width, lines)
	local fs = frame:CreateFontString(nil, "OVERLAY", font)
	fs:SetPoint("TOPLEFT", frame, "TOPLEFT", x, y)
	fs:SetWidth(width)
	fs:SetJustifyH("LEFT")
	lines = lines or 1
	fs:SetWordWrap(lines > 1)
	if lines > 1 then
		fs:SetHeight(lines * LINE)
		fs:SetJustifyV("TOP")
	end
	fs.lines = lines
	return fs
end

local function button(text, x, y, width, onClick, tip)
	local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	b:SetPoint("TOPLEFT", frame, "TOPLEFT", x, y)
	b:SetSize(width, 22)
	b:SetText(text)
	b:SetScript("OnClick", onClick)
	if tip then
		b:SetScript("OnEnter", function(self)
			if GameTooltip then
				GameTooltip:SetOwner(self, "ANCHOR_TOP")
				GameTooltip:AddLine(tip, 1, 1, 1, true)
				GameTooltip:Show()
			end
		end)
		b:SetScript("OnLeave", function()
			if GameTooltip then
				GameTooltip:Hide()
			end
		end)
	end
	return b
end

------------------------------------------------------------------------------
-- Pricing draft
------------------------------------------------------------------------------

local function feeText(bps)
	return ("%g"):format(bps / 100)
end

local function ageText(days)
	return ("%g"):format(days)
end

-- A box is part of the draft once its text differs from what was last shown
-- from saved settings, or after Pricing defaults filled it.
local function edited(box)
	return pending[box] or box:GetText() ~= shown[box]
end

-- Shows saved values in boxes the player has not edited and is not typing in.
local function syncBoxes(force)
	local s = main().Settings()
	for _, pair in ipairs({ { frame.fee, feeText(s.feeBps) }, { frame.age, ageText(s.maxAgeDays) } }) do
		local box, value = pair[1], pair[2]
		if force or not (edited(box) or box:HasFocus()) then
			box:SetText(value)
			shown[box], pending[box] = value, nil
			box.error:SetText("")
		end
	end
	if force then
		draftSource = nil
		frame.priceStatus:SetText("")
	end
end

local function applyPrices()
	local draft = {
		fee = edited(frame.fee) and frame.fee:GetText() or nil,
		age = edited(frame.age) and frame.age:GetText() or nil,
		feeSource = draftSource,
	}
	local ok, r = main().SetPrices(draft)
	frame.fee.error:SetText(not ok and r.fee and err(r.fee) or "")
	frame.age.error:SetText(not ok and r.age and err(r.age) or "")
	if not ok then
		frame.priceStatus:SetText(err(r.data or "Not applied: nothing changed."))
		return
	end
	frame.fee:ClearFocus()
	frame.age:ClearFocus()
	syncBoxes(true)
	frame.priceStatus:SetText(Money.Colorize("Prices applied.", "gain"))
end

local function priceDefaults()
	local d = ns.Store.DEFAULT_SETTINGS
	frame.fee:SetText(feeText(d.feeBps))
	frame.age:SetText(ageText(d.maxAgeDays))
	pending[frame.fee], pending[frame.age] = true, true
	frame.fee.error:SetText("")
	frame.age.error:SetText("")
	draftSource = d.feeSource
	frame.priceStatus:SetText(Money.Colorize("Defaults filled; Apply prices to save.", "risk"))
end

local function numberBox(y, name)
	local box = CreateFrame("EditBox", name, frame, "InputBoxTemplate")
	box:SetPoint("TOPLEFT", frame, "TOPLEFT", FIELD_X + 6, y)
	box:SetSize(60, 20)
	box:SetAutoFocus(false)
	box:SetMaxLetters(8)
	box:SetScript("OnEnterPressed", applyPrices)
	-- Escape in a field closes Settings like Escape anywhere else, discarding the draft.
	box:SetScript("OnEscapePressed", function(self)
		self:ClearFocus()
		frame:Hide()
	end)
	box.error = label("GameFontHighlightSmall", FIELD_X, y - 22, WIDTH - PAD - FIELD_X)
	return box
end

------------------------------------------------------------------------------
-- Window
------------------------------------------------------------------------------

local PRICE_HELP = "Changes apply to future pickups only; recorded pickup values and stopped reports keep theirs. A quote older than the day limit is marked stale; LazyPharm never scans the AH."

local function create()
	frame = CreateFrame("Frame", "LazyPharmConfig", UIParent, "BasicFrameTemplateWithInset")
	frame:SetSize(WIDTH, HEIGHT)
	frame:SetPoint("CENTER")
	frame:SetFrameStrata("DIALOG")
	frame:SetMovable(true)
	frame:SetClampedToScreen(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
	-- Escape closes this frame only; other registry entries are kept.
	local registered = false
	for _, name in ipairs(UISpecialFrames) do
		registered = registered or name == "LazyPharmConfig"
	end
	if not registered then
		tinsert(UISpecialFrames, "LazyPharmConfig")
	end
	local title = frame.TitleText or frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	title:SetText("LazyPharm Settings")
	if not frame.TitleText then
		title:SetPoint("TOP", 0, -5)
	end
	frame.title = title

	-- Pricing: a draft, saved only by Apply prices.
	frame.pricing = label("GameFontNormal", PAD, -32, INNER)
	frame.pricing:SetText("Pricing")
	frame.feeLabel = label("GameFontHighlight", PAD, -56, FIELD_X - PAD)
	frame.feeLabel:SetText("AH cut (%)")
	frame.fee = numberBox(-52, "LazyPharmConfigFee")
	frame.fee:SetScript("OnTextChanged", function(_, userInput)
		if userInput then
			draftSource = nil -- a typed fee is the player's own
		end
	end)
	frame.feeStatus = label("GameFontHighlightSmall", FIELD_X + 74, -57, WIDTH - PAD - FIELD_X - 74)
	frame.ageLabel = label("GameFontHighlight", PAD, -96, FIELD_X - PAD)
	frame.ageLabel:SetText("Stale price after (days)")
	frame.age = numberBox(-92, "LazyPharmConfigAge")
	frame.priceHelp = label("GameFontHighlightSmall", PAD, -134, INNER, 3)
	frame.priceHelp:SetText(PRICE_HELP)
	frame.apply = button("Apply prices", PAD, -174, 110, applyPrices, "Validate and save both price fields together")
	frame.defaults = button("Pricing defaults", PAD + 114, -174, 128, priceDefaults, "Fill in 5% (assumed) and 3 days; Apply prices saves them")
	frame.priceStatus = label("GameFontHighlightSmall", PAD, -200, INNER)

	-- Panel and pins: each button acts at once.
	frame.panelHeader = label("GameFontNormal", PAD, -222, INNER)
	frame.panelHeader:SetText("Panel and pins (apply immediately)")
	frame.viewLabel = label("GameFontHighlight", PAD, -246, 100)
	frame.viewLabel:SetText("Panel view")
	frame.mini = button("Mini", 120, -242, 80, function()
		ns.Panel.SetMode("mini")
	end, "Net per hour, total, time and state; the rest on hover")
	frame.standard = button("Standard", 204, -242, 90, function()
		ns.Panel.SetMode("standard")
	end, "Items, price coverage and session buttons")
	frame.showPanel = button("Show panel", PAD, -270, 100, function()
		ns.Panel.Show()
	end)
	frame.hidePanel = button("Hide panel", PAD + 104, -270, 100, function()
		ns.Panel.Hide()
	end, "Recording continues; /lph shows it again")
	frame.resetPanel = button("Reset panel position", PAD, -296, 160, function()
		ns.Panel.ResetPosition()
	end)
	frame.resetReport = button("Reset report position", PAD + 164, -296, 164, function()
		ns.UI.ResetPosition()
	end)
	frame.pinsLabel = label("GameFontNormalSmall", PAD, -326, INNER)
	frame.pinsLabel:SetText("Pinned items (this character)")
	frame.pins = {}
	for i = 1, ns.Store.MAX_PINS do
		local y = -342 - (i - 1) * 22
		local row = { name = label("GameFontHighlightSmall", PAD, y - 5, INNER - 78) }
		row.remove = button("Remove", WIDTH - PAD - 74, y, 74, function()
			if row.itemID then
				main().Unpin(row.itemID)
				ns.Panel.Refresh()
				ns.UI.Refresh()
			end
		end)
		frame.pins[i] = row
	end

	-- Read-only status.
	frame.statusHeader = label("GameFontNormal", PAD, -414, INNER)
	frame.statusHeader:SetText("Status")
	frame.auctionator = label("GameFontHighlightSmall", PAD, -432, INNER, 2)
	frame.disenchant = label("GameFontHighlightSmall", PAD, -458, INNER, 2)
	frame.scope = label("GameFontDisableSmall", PAD, -484, INNER)
	frame.scope:SetText("Prices and panel layout: account-wide. Pins: this character.")

	frame.closeButton = button("Close", WIDTH - PAD - 80, -(HEIGHT - 34), 80, function()
		frame:Hide()
	end, "Un-applied price edits are discarded")

	frame:Hide()
end

local function showPins()
	local M = main()
	local pins = M.Pins()
	for i, row in ipairs(frame.pins) do
		local id = pins[i]
		if id then
			local info = M.ItemInfo(id)
			row.name:SetText(info and info.name or ("Item " .. id .. " (name not loaded)"))
			row.itemID = id
			row.remove:Show()
		else
			row.name:SetText(i == 1 and Money.Colorize("None. Click a panel or report item to pin it.", "unknown") or "")
			row.itemID = nil
			row.remove:Hide()
		end
	end
end

-- Status, pins and the view selector; price boxes only where untouched.
function Config.Refresh()
	if not frame or not frame:IsShown() then
		return
	end
	local s = main().Settings()
	frame.feeStatus:SetText(s.feeSource == "user" and "set by you" or Money.Colorize("assumed default", "risk"))
	syncBoxes(false)
	local mini = ns.Panel.Mode() == "mini"
	if mini then
		frame.mini:LockHighlight()
		frame.standard:UnlockHighlight()
	else
		frame.standard:LockHighlight()
		frame.mini:UnlockHighlight()
	end
	local visible = ns.Panel.IsShown()
	frame.showPanel:SetEnabled(not visible)
	frame.hidePanel:SetEnabled(visible)
	showPins()
	frame.auctionator:SetText(ns.Prices.Available()
		and "Auctionator: available. AH values use its last scan; some items may still have no usable quote."
		or "Auctionator: not found. Recording and vendor estimates still work; AH values are unavailable.")
	frame.disenchant:SetText(main().CanDisenchant()
		and "Disenchant: known by this character, so future eligible pickups include their disenchant value."
		or "Disenchant: not known by this character, so disenchant value is not included.")
end

-- Opens the one settings window, or raises it if open. Reopening reads the
-- saved settings; closing discards un-applied price edits.
function Config.Show()
	if not frame then
		return
	end
	if frame:IsShown() then
		frame:Raise()
		return
	end
	frame:ClearAllPoints()
	frame:SetPoint("CENTER")
	frame:Show()
	syncBoxes(true)
	Config.Refresh()
end

function Config.IsShown()
	return frame ~= nil and frame:IsShown()
end

function Config.Init()
	create()
	ns.On("changed", Config.Refresh)
	ns.On("panel", Config.Refresh)
end
