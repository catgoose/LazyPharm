local _, ns = ...

-- Optional price lookups. AH quotes come only from Auctionator's public API v1
-- (its last scan, with age in days); LazyPharm never queries the auction house.
-- Vendor values are the client's sell-to-vendor price from item info.
local Prices = {}
ns.Prices = Prices

local function api()
	local a = _G.Auctionator
	return a and a.API and a.API.v1
end

function Prices.Available()
	return api() ~= nil
end

local function call(fn, ...)
	if type(fn) ~= "function" then
		return nil
	end
	local ok, v = pcall(fn, ns.callerID, ...)
	if ok then
		return v
	end
	return nil
end

-- Item links carry the variant (suffix) for gear; plain IDs suffice for
-- materials. Returns { unit, ageDays, provider } or nil.
function Prices.Quote(itemID, link)
	local a = api()
	if not a or not itemID then
		return nil
	end
	local unit, age
	if link and a.GetAuctionPriceByItemLink then
		unit = call(a.GetAuctionPriceByItemLink, link)
		if type(unit) == "number" and unit > 0 then
			age = call(a.GetAuctionAgeByItemLink, link)
		end
	end
	if type(unit) ~= "number" or unit <= 0 then
		unit = call(a.GetAuctionPriceByItemID, itemID)
		age = (type(unit) == "number" and unit > 0) and call(a.GetAuctionAgeByItemID, itemID) or nil
	end
	if type(unit) ~= "number" or unit <= 0 then
		return nil
	end
	return { itemID = itemID, unit = unit, ageDays = type(age) == "number" and age or nil, provider = "Auctionator" }
end

function Prices.AgeText(ageDays)
	if ageDays == nil then
		return "age unknown"
	end
	if ageDays < 1 then
		return "today"
	end
	return ("%dd old"):format(math.floor(ageDays + 0.5))
end
