local _, ns = ...

-- The settings window: the price age limit (a draft applied with Apply
-- prices), immediate panel actions and floating gains, and read-only status. It
-- never starts, pauses or stops a run and never reprices recorded pickups.
local Config = {}
ns.Config = Config

local Money = ns.Money

local frame
-- The price draft: text last shown from saved settings, and boxes filled by
-- Pricing defaults.
local shown, pending = {}, {}
local WIDTH, HEIGHT = 400, 434
local PAD = 16
local INNER = WIDTH - 2 * PAD
local FIELD_X = 196 -- numeric inputs and their errors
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
	local box, value = frame.age, ageText(s.maxAgeDays)
	if force or not (edited(box) or box:HasFocus()) then
		box:SetText(value)
		shown[box], pending[box] = value, nil
		box.error:SetText("")
	end
	if force then
		frame.priceStatus:SetText("")
	end
end

local function applyPrices()
	local ok, r = main().SetPrices({ age = edited(frame.age) and frame.age:GetText() or nil })
	frame.age.error:SetText(not ok and r.age and err(r.age) or "")
	if not ok then
		frame.priceStatus:SetText(err(r.data or "Not applied: nothing changed."))
		return
	end
	frame.age:ClearFocus()
	syncBoxes(true)
	frame.priceStatus:SetText(Money.Colorize("Prices applied.", "gain"))
end

local function priceDefaults()
	local d = ns.Store.DEFAULT_SETTINGS
	frame.age:SetText(ageText(d.maxAgeDays))
	pending[frame.age] = true
	frame.age.error:SetText("")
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

-- A visible farming view (panel or report) switches to the chosen panel view;
-- with none visible only the saved choice changes.
local function chooseView(mode)
	ns.Panel.SetMode(mode)
	if ns.UI.IsShown() then
		ns.Panel.Show()
	end
end

local FLOATING_TIP = "While recording, loot, coins and gathered materials briefly show what they add to the session's gold per hour."
local PRICE_HELP = "AH values use Auctionator's full quote; no sale cut is deducted. Changes apply to future pickups only; recorded values keep theirs. LazyPharm never scans the AH."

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
	frame.ageLabel = label("GameFontHighlight", PAD, -56, FIELD_X - PAD)
	frame.ageLabel:SetText("Stale price after (days)")
	frame.age = numberBox(-52, "LazyPharmConfigAge")
	frame.priceHelp = label("GameFontHighlightSmall", PAD, -94, INNER, 3)
	frame.priceHelp:SetText(PRICE_HELP)
	frame.apply = button("Apply prices", PAD, -134, 110, applyPrices, "Validate and save the stale-price limit")
	frame.defaults = button("Pricing defaults", PAD + 114, -134, 128, priceDefaults, "Fill in 3 days; Apply prices saves it")
	frame.priceStatus = label("GameFontHighlightSmall", PAD, -160, INNER)

	-- Panel: each button acts at once.
	frame.panelHeader = label("GameFontNormal", PAD, -182, INNER)
	frame.panelHeader:SetText("Panel (applies immediately)")
	frame.viewLabel = label("GameFontHighlight", PAD, -206, 100)
	frame.viewLabel:SetText("Panel view")
	frame.mini = button("Mini", 120, -202, 80, function()
		chooseView("mini")
	end, "Net per hour, total, time and state; the rest on hover")
	frame.standard = button("Normal", 204, -202, 90, function()
		chooseView("standard")
	end, "Items, price coverage and session buttons")
	frame.showPanel = button("Show panel", PAD, -230, 100, function()
		ns.Panel.Show()
	end)
	frame.hidePanel = button("Hide panel", PAD + 104, -230, 100, function()
		ns.Panel.Hide()
	end, "Recording continues; /lph shows it again")
	frame.resetPanel = button("Reset panel position", PAD, -256, 160, function()
		ns.Panel.ResetPosition()
	end)
	frame.resetReport = button("Reset report position", PAD + 164, -256, 164, function()
		ns.UI.ResetPosition()
	end)
	frame.floating = CreateFrame("CheckButton", "LazyPharmConfigFloating", frame, "UICheckButtonTemplate")
	frame.floating:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD - 4, -282)
	frame.floating:SetSize(22, 22)
	frame.floating:SetScript("OnClick", function(self)
		if not main().SetFloating(self:GetChecked()) then
			self:SetChecked(main().Settings().floatingGains)
		end
	end)
	frame.floating:SetScript("OnEnter", function(self)
		if GameTooltip then
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(FLOATING_TIP, 1, 1, 1, true)
			GameTooltip:Show()
		end
	end)
	frame.floating:SetScript("OnLeave", function()
		if GameTooltip then
			GameTooltip:Hide()
		end
	end)
	frame.floatingLabel = label("GameFontHighlight", PAD + 24, -286, INNER - 24)
	frame.floatingLabel:SetText("Floating gold/hour gains")

	-- Read-only status.
	frame.statusHeader = label("GameFontNormal", PAD, -312, INNER)
	frame.statusHeader:SetText("Status")
	frame.auctionator = label("GameFontHighlightSmall", PAD, -330, INNER, 2)
	frame.disenchant = label("GameFontHighlightSmall", PAD, -356, INNER, 2)
	frame.scope = label("GameFontDisableSmall", PAD, -382, INNER)
	frame.scope:SetText("Settings and layout: account-wide. Runs: this character.")

	frame.closeButton = button("Close", WIDTH - PAD - 80, -(HEIGHT - 34), 80, function()
		frame:Hide()
	end, "Un-applied price edits are discarded")

	frame:Hide()
end

-- Status and the view selector; price boxes only where untouched.
function Config.Refresh()
	if not frame or not frame:IsShown() then
		return
	end
	syncBoxes(false)
	local mini = ns.Panel.Mode() == "mini"
	if mini then
		frame.mini:LockHighlight()
		frame.standard:UnlockHighlight()
	else
		frame.standard:LockHighlight()
		frame.mini:UnlockHighlight()
	end
	frame.floating:SetChecked(main().Settings().floatingGains)
	local visible = ns.Panel.IsShown()
	frame.showPanel:SetEnabled(not visible)
	frame.hidePanel:SetEnabled(visible)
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
	ns.UI.StopSizing(LazyPharmFrame) -- a farming window's resize ends here
	ns.UI.StopSizing(LazyPharmPanel)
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
