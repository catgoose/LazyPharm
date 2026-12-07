local _, ns = ...

-- All monetary facts are integer copper. Estimates (expected values) may carry
-- fractional copper and are rounded only for display.
local Money = {}
ns.Money = Money

local floor, abs = math.floor, math.abs
local GOLD = "|TInterface\\MoneyFrame\\UI-GoldIcon:12:12:0:0|t"
local SILVER = "|TInterface\\MoneyFrame\\UI-SilverIcon:12:12:0:0|t"
local COPPER = "|TInterface\\MoneyFrame\\UI-CopperIcon:12:12:0:0|t"
Money.GOLD_ICON, Money.SILVER_ICON, Money.COPPER_ICON = GOLD, SILVER, COPPER

function Money.Round(x)
	if x == nil then
		return nil
	end
	if x >= 0 then
		return floor(x + 0.5)
	end
	return -floor(-x + 0.5)
end

-- Estimated AH cut for selling `gross` copper. Rounded up so estimates never
-- overstate proceeds. Returns nil when the fee is unknown.
function Money.Cut(gross, feeBps)
	if gross == nil or feeBps == nil then
		return nil
	end
	if gross <= 0 then
		return 0
	end
	return math.ceil(gross * feeBps / 10000 - 1e-9)
end

function Money.Net(gross, feeBps)
	local cut = Money.Cut(gross, feeBps)
	return cut and (gross - cut) or nil
end

function Money.Format(copper, opts)
	if copper == nil then
		return "?"
	end
	opts = opts or {}
	local value = Money.Round(copper)
	local sign = ""
	if value < 0 then
		sign = "-"
	elseif opts.sign and value > 0 then
		sign = "+"
	end
	value = abs(value)
	-- Use the standard textures directly: Forever does not always expose the
	-- GetCoinTextureString global. Keep zero denominations out for compactness.
	local g = floor(value / 10000)
	local s = floor((value % 10000) / 100)
	local c = value % 100
	local parts = {}
	if g > 0 then
		parts[#parts + 1] = g .. " " .. GOLD
	end
	if s > 0 then
		parts[#parts + 1] = s .. " " .. SILVER
	end
	if c > 0 or #parts == 0 then
		parts[#parts + 1] = c .. " " .. COPPER
	end
	return sign .. table.concat(parts, " ")
end

Money.Colors = {
	gain = "ff33dd33",
	risk = "ffffcc33",
	loss = "ffff5544",
	neutral = "ffdddddd",
	unknown = "ff999999",
	faint = "ff444444", -- the unlit dots of a pending value
}

function Money.Colorize(text, tone)
	return "|c" .. (Money.Colors[tone] or Money.Colors.neutral) .. text .. "|r"
end
