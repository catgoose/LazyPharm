local addonName, ns = ...

ns.name = addonName or "LazyPharm"
ns.callerID = "LazyPharm"

-- Small helpers shared by the pure modules. Nothing here may touch WoW globals
-- at load time so the session, observer and report modules load in tests.

function ns.Copy(t)
	if type(t) ~= "table" then
		return t
	end
	local out = {}
	for k, v in pairs(t) do
		out[k] = ns.Copy(v)
	end
	return out
end

function ns.SortedKeys(t)
	local keys = {}
	for k in pairs(t) do
		keys[#keys + 1] = k
	end
	table.sort(keys, function(a, b)
		if type(a) == type(b) then
			return a < b
		end
		return tostring(a) < tostring(b)
	end)
	return keys
end

-- Item IDs from links ("item:1234:...") or numbers.
function ns.ItemID(value)
	if type(value) == "number" then
		return value
	end
	if type(value) == "string" then
		local id = value:match("item:(%d+)") or value:match("^%s*(%d+)%s*$")
		return id and tonumber(id)
	end
	return nil
end

-- Quantity per hour over `seconds` of active time; nil until there is time.
function ns.PerHour(qty, seconds)
	if qty == nil or not seconds or seconds <= 0 then
		return nil
	end
	return qty * 3600 / seconds
end

function ns.Duration(seconds)
	seconds = math.max(0, math.floor(seconds or 0))
	local h = math.floor(seconds / 3600)
	local m = math.floor((seconds % 3600) / 60)
	local s = seconds % 60
	if h > 0 then
		return ("%dh %02dm %02ds"):format(h, m, s)
	end
	return ("%dm %02ds"):format(m, s)
end

local listeners = {}

function ns.On(name, fn)
	listeners[name] = listeners[name] or {}
	table.insert(listeners[name], fn)
end

function ns.Fire(name, ...)
	local list = listeners[name]
	if not list then
		return
	end
	for i = 1, #list do
		list[i](...)
	end
end
