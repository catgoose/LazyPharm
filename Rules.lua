local _, ns = ...

-- Disenchant reference rules, an addon-local copy of the LazyProphets model.
--
-- The brackets are widely published Classic (1.12-era) figures. They are a
-- *reference model*, not verified Forever server data: outcome chances are
-- Classic reference figures and the odds of each quantity inside a range are
-- unknown. Observed disenchants are recorded by the session and never rewrite
-- these rules.
local Rules = {}
ns.Rules = Rules

Rules.SOURCE = "classic-reference"
Rules.SOURCE_NOTE = "Classic reference brackets; not confirmed on Forever. Quantity odds unknown."

local M = {
	STRANGE_DUST = 10940,
	SOUL_DUST = 11083,
	VISION_DUST = 11137,
	DREAM_DUST = 11176,
	ILLUSION_DUST = 16204,
	LESSER_MAGIC = 10938,
	GREATER_MAGIC = 10939,
	LESSER_ASTRAL = 10998,
	GREATER_ASTRAL = 11082,
	LESSER_MYSTIC = 11134,
	GREATER_MYSTIC = 11135,
	LESSER_NETHER = 11174,
	GREATER_NETHER = 11175,
	LESSER_ETERNAL = 16202,
	GREATER_ETERNAL = 16203,
	SMALL_GLIMMERING = 10978,
	LARGE_GLIMMERING = 11084,
	SMALL_GLOWING = 11138,
	LARGE_GLOWING = 11139,
	SMALL_RADIANT = 11177,
	LARGE_RADIANT = 11178,
	SMALL_BRILLIANT = 14343,
	LARGE_BRILLIANT = 14344,
	NEXUS_CRYSTAL = 20725,
}
Rules.Materials = M

-- English fallback names, shown when the client has not cached the localized name.
Rules.MaterialNames = {
	[M.STRANGE_DUST] = "Strange Dust",
	[M.SOUL_DUST] = "Soul Dust",
	[M.VISION_DUST] = "Vision Dust",
	[M.DREAM_DUST] = "Dream Dust",
	[M.ILLUSION_DUST] = "Illusion Dust",
	[M.LESSER_MAGIC] = "Lesser Magic Essence",
	[M.GREATER_MAGIC] = "Greater Magic Essence",
	[M.LESSER_ASTRAL] = "Lesser Astral Essence",
	[M.GREATER_ASTRAL] = "Greater Astral Essence",
	[M.LESSER_MYSTIC] = "Lesser Mystic Essence",
	[M.GREATER_MYSTIC] = "Greater Mystic Essence",
	[M.LESSER_NETHER] = "Lesser Nether Essence",
	[M.GREATER_NETHER] = "Greater Nether Essence",
	[M.LESSER_ETERNAL] = "Lesser Eternal Essence",
	[M.GREATER_ETERNAL] = "Greater Eternal Essence",
	[M.SMALL_GLIMMERING] = "Small Glimmering Shard",
	[M.LARGE_GLIMMERING] = "Large Glimmering Shard",
	[M.SMALL_GLOWING] = "Small Glowing Shard",
	[M.LARGE_GLOWING] = "Large Glowing Shard",
	[M.SMALL_RADIANT] = "Small Radiant Shard",
	[M.LARGE_RADIANT] = "Large Radiant Shard",
	[M.SMALL_BRILLIANT] = "Small Brilliant Shard",
	[M.LARGE_BRILLIANT] = "Large Brilliant Shard",
	[M.NEXUS_CRYSTAL] = "Nexus Crystal",
}

-- Every material any outcome of `rule` can yield, in first-seen order.
function Rules.Outputs(rule)
	local ids, seen = {}, {}
	for _, o in ipairs(rule.outcomes) do
		for _, line in ipairs(o.items) do
			if not seen[line.itemID] then
				seen[line.itemID] = true
				ids[#ids + 1] = line.itemID
			end
		end
	end
	return ids
end

local function one(itemID, chance, min, max)
	return { chance = chance, items = { { itemID = itemID, min = min, max = max or min } } }
end

-- Uncommon (green) brackets. Armor favours dust; weapons swap the dust/essence
-- chances. `shard` is optional.
local UNCOMMON = {
	{ lo = 5, hi = 15, dust = { M.STRANGE_DUST, 1, 2 }, ess = { M.LESSER_MAGIC, 1, 2 }, armor = { 0.80, 0.20 } },
	{ lo = 16, hi = 20, dust = { M.STRANGE_DUST, 2, 3 }, ess = { M.GREATER_MAGIC, 1, 2 }, shard = { M.SMALL_GLIMMERING, 1, 1 } },
	{ lo = 21, hi = 25, dust = { M.STRANGE_DUST, 4, 6 }, ess = { M.LESSER_ASTRAL, 1, 2 }, shard = { M.SMALL_GLIMMERING, 1, 1 }, armor = { 0.75, 0.15, 0.10 } },
	{ lo = 26, hi = 30, dust = { M.SOUL_DUST, 1, 2 }, ess = { M.GREATER_ASTRAL, 1, 2 }, shard = { M.LARGE_GLIMMERING, 1, 1 } },
	{ lo = 31, hi = 35, dust = { M.SOUL_DUST, 2, 5 }, ess = { M.LESSER_MYSTIC, 1, 2 }, shard = { M.SMALL_GLOWING, 1, 1 } },
	{ lo = 36, hi = 40, dust = { M.VISION_DUST, 1, 2 }, ess = { M.GREATER_MYSTIC, 1, 2 }, shard = { M.LARGE_GLOWING, 1, 1 } },
	{ lo = 41, hi = 45, dust = { M.VISION_DUST, 2, 5 }, ess = { M.LESSER_NETHER, 1, 2 }, shard = { M.SMALL_RADIANT, 1, 1 } },
	{ lo = 46, hi = 50, dust = { M.DREAM_DUST, 1, 2 }, ess = { M.GREATER_NETHER, 1, 2 }, shard = { M.LARGE_RADIANT, 1, 1 } },
	{ lo = 51, hi = 55, dust = { M.DREAM_DUST, 2, 5 }, ess = { M.LESSER_ETERNAL, 1, 2 }, shard = { M.SMALL_BRILLIANT, 1, 1 } },
	{ lo = 56, hi = 60, dust = { M.ILLUSION_DUST, 1, 2 }, ess = { M.GREATER_ETERNAL, 1, 2 }, shard = { M.LARGE_BRILLIANT, 1, 1 } },
	{ lo = 61, hi = 65, dust = { M.ILLUSION_DUST, 2, 5 }, ess = { M.GREATER_ETERNAL, 2, 3 }, shard = { M.LARGE_BRILLIANT, 1, 1 } },
}

local RARE = {
	{ lo = 11, hi = 25, shard = M.SMALL_GLIMMERING },
	{ lo = 26, hi = 30, shard = M.LARGE_GLIMMERING },
	{ lo = 31, hi = 35, shard = M.SMALL_GLOWING },
	{ lo = 36, hi = 40, shard = M.LARGE_GLOWING },
	{ lo = 41, hi = 45, shard = M.SMALL_RADIANT },
	{ lo = 46, hi = 50, shard = M.LARGE_RADIANT },
	{ lo = 51, hi = 55, shard = M.SMALL_BRILLIANT },
	{ lo = 56, hi = 65, shard = M.LARGE_BRILLIANT, nexus = 0.005 },
}

local EPIC = {
	{ lo = 40, hi = 45, item = M.SMALL_RADIANT, min = 2, max = 4 },
	{ lo = 46, hi = 50, item = M.LARGE_RADIANT, min = 2, max = 4 },
	{ lo = 51, hi = 55, item = M.SMALL_BRILLIANT, min = 2, max = 4 },
	{ lo = 56, hi = 60, item = M.NEXUS_CRYSTAL, min = 1, max = 1 },
	{ lo = 61, hi = 80, item = M.NEXUS_CRYSTAL, min = 1, max = 2 },
}

local function bracket(list, level)
	for _, b in ipairs(list) do
		if level >= b.lo and level <= b.hi then
			return b
		end
	end
	return nil
end

local EXCLUDED_ITEMS = {
	-- Crafted wands and quest-only items that cannot be disenchanted in Classic.
	[11287] = true, [11288] = true, [11289] = true, [11290] = true,
	[20406] = true, [20407] = true, [20408] = true,
}

local EXCLUDED_EQUIP = { INVTYPE_BAG = true, INVTYPE_TABARD = true, INVTYPE_BODY = true }

-- info: { itemID, classID, subclassID, quality, itemLevel, equipLoc }
-- Returns rule { key, source, note, outcomes = { {chance, items = {{itemID,min,max,dist}}} } }
-- or nil, reason. Eligibility here is a model; the server decides what can be
-- disenchanted. No Enchanting skill gate is applied.
function Rules.ForItem(info)
	if not info or not info.itemID then
		return nil, "Unknown item."
	end
	if EXCLUDED_ITEMS[info.itemID] then
		return nil, "Known non-disenchantable item."
	end
	if info.classID ~= 2 and info.classID ~= 4 then
		return nil, "Not weapon or armor."
	end
	if info.classID == 2 and info.subclassID == 20 then
		return nil, "Fishing poles are excluded."
	end
	if info.equipLoc and EXCLUDED_EQUIP[info.equipLoc] then
		return nil, "Item type is excluded."
	end
	local level, quality = info.itemLevel, info.quality
	if not level then
		return nil, "Item level unknown."
	end
	local weapon = info.classID == 2
	local outcomes, key
	if quality == 2 then
		local b = bracket(UNCOMMON, level)
		if b then
			local dustChance, essChance, shardChance
			if b.armor then
				dustChance, essChance, shardChance = b.armor[1], b.armor[2], b.armor[3]
			else
				dustChance, essChance, shardChance = 0.75, 0.20, 0.05
			end
			if weapon then
				dustChance, essChance = essChance, dustChance
			end
			outcomes = {
				one(b.dust[1], dustChance, b.dust[2], b.dust[3]),
				one(b.ess[1], essChance, b.ess[2], b.ess[3]),
			}
			if b.shard then
				outcomes[#outcomes + 1] = one(b.shard[1], shardChance, b.shard[2], b.shard[3])
			end
			key = ("U%s:%d-%d"):format(weapon and "W" or "A", b.lo, b.hi)
		end
	elseif quality == 3 then
		local b = bracket(RARE, level)
		if b then
			if b.nexus then
				outcomes = { one(b.shard, 1 - b.nexus, 1, 1), one(M.NEXUS_CRYSTAL, b.nexus, 1, 1) }
			else
				outcomes = { one(b.shard, 1, 1, 1) }
			end
			key = ("R:%d-%d"):format(b.lo, b.hi)
		end
	elseif quality == 4 then
		local b = bracket(EPIC, level)
		if b then
			outcomes = { one(b.item, 1, b.min, b.max) }
			key = ("E:%d-%d"):format(b.lo, b.hi)
		end
	end
	if not outcomes then
		return nil, "No disenchant reference for this quality and item level."
	end
	return { key = key, source = Rules.SOURCE, note = Rules.SOURCE_NOTE, outcomes = outcomes }
end
