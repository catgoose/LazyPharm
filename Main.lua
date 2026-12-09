local addonName, ns = ...

-- WoW adapter: saved data, events, hooks and /lph. Decisions live in the pure
-- modules (Session, Observer, Report); this file translates client events into
-- their inputs and reads the client's inventory, wallet and item data.
local Session, Observer, Report, Store, Prices, Money = ns.Session, ns.Observer, ns.Report, ns.Store, ns.Prices, ns.Money

local Main = {}
ns.Main = Main

local events = CreateFrame("Frame")
local db, char, readOnly
local obs = Observer.New()
local lastMoney
local ctx = {}
local pendingHint, deCast

local function Print(msg)
	DEFAULT_CHAT_FRAME:AddMessage("|cff66cc66LazyPharm|r: " .. msg)
end
ns.Print = Print

local function now()
	return time()
end

local function realm()
	return (GetNormalizedRealmName and GetNormalizedRealmName()) or (GetRealmName and GetRealmName()) or "?"
end

local function charKey()
	return (UnitName("player") or "?") .. "-" .. realm()
end

------------------------------------------------------------------------------
-- Client reads
------------------------------------------------------------------------------

local getItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
local infoCache = {}

-- Item facts used by the report. nil while the client has not loaded the item.
function Main.ItemInfo(id, link)
	local key = link or id
	local hit = infoCache[key]
	if hit then
		return hit
	end
	if not getItemInfo then
		return nil
	end
	local ok, name, ilink, quality, itemLevel, _, _, _, stackSize, equipLoc, _, sellPrice, classID, subclassID, bindType = pcall(getItemInfo, link or id)
	if not ok or not name then
		if C_Item and C_Item.RequestLoadItemDataByID then
			pcall(C_Item.RequestLoadItemDataByID, id)
		end
		return nil
	end
	local info = {
		name = name,
		link = ilink,
		quality = quality,
		itemLevel = itemLevel,
		stackSize = (type(stackSize) == "number" and stackSize > 0) and stackSize or nil,
		equipLoc = equipLoc,
		sellPrice = sellPrice,
		classID = classID,
		subclassID = subclassID,
		bindType = bindType,
		itemID = id,
	}
	infoCache[key] = info
	return info
end

function Main.Disposition(id, info)
	local d = db and db.dispositions[id]
	if d then
		return d, true
	end
	return Report.DefaultDisposition(info), false
end

function Main.Env(session)
	if session and session.state == "stopped" and session.snapshot then
		return Report.SnapshotEnv(session.snapshot, now())
	end
	local s = db and db.settings or Store.DEFAULT_SETTINGS
	return {
		now = now(),
		info = Main.ItemInfo,
		quote = Prices.Quote,
		disposition = Main.Disposition,
		-- Estimates use Auctionator's full quote: no AH sale cut is assumed. The
		-- explicit zero is captured with each pickup, so lots recorded with an
		-- older cut keep theirs.
		feeBps = 0,
		feeSource = "none",
		legacyFeeBps = s.legacyFeeBps,
		maxAgeDays = s.maxAgeDays,
	}
end

local DISENCHANT_SPELL = 13262

-- Whether this character knows Disenchant (not whether it is castable now).
-- Asks only the first spell-known API present; anything but a readable true
-- (missing API, error, secret or non-boolean) counts as not known.
function Main.CanDisenchant()
	local api = (C_SpellBook and C_SpellBook.IsSpellKnown) or IsPlayerSpell or IsSpellKnown
	if not api then
		return false
	end
	local ok, known = pcall(api, DISENCHANT_SPELL)
	if not ok or (issecretvalue and issecretvalue(known)) then
		return false
	end
	return known == true
end

-- Values captured at the moment of each acquisition (see Report.PickupValue),
-- or as held stock leaves (`held`). Disenchanting is considered for a pickup
-- when the character knows it at that time, never for held stock.
function Main.AcquisitionValue(id, link, held)
	return Report.PickupValue(id, Main.ItemInfo(id, link), Prices.Quote(id, link), Main.Env(), not held and Main.CanDisenchant())
end
obs.valuer = Main.AcquisitionValue

-- AH invoices name the item; the run's own items (listed ones first) say which.
function obs.resolveName(name, s)
	local found
	for id, it in pairs(s.items) do
		local info = Main.ItemInfo(id, it.link)
		if info and info.name == name then
			if s:Listed(id) > 0 then
				return id
			end
			found = found or id
		end
	end
	return found
end

local function container()
	return C_Container or _G
end

-- Carried bags plus equipped items. The bank is outside the tracked scope.
local function readCounts()
	local counts = {}
	local C = container()
	local lastBag = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
	for bag = 0, lastBag do
		local slots = C.GetContainerNumSlots and C.GetContainerNumSlots(bag) or 0
		for slot = 1, slots do
			local id, qty
			if C_Container and C_Container.GetContainerItemInfo then
				local info = C_Container.GetContainerItemInfo(bag, slot)
				if info then
					id, qty = info.itemID, info.stackCount
				end
			elseif GetContainerItemInfo then
				local _, count, _, _, _, _, link = GetContainerItemInfo(bag, slot)
				id, qty = ns.ItemID(link), count
			end
			if id then
				counts[id] = (counts[id] or 0) + (qty or 1)
			end
		end
	end
	for slot = 1, 19 do
		local id = GetInventoryItemID and GetInventoryItemID("player", slot)
		if id then
			counts[id] = (counts[id] or 0) + 1
		end
	end
	return counts
end

local function location()
	local mapID
	if C_Map and C_Map.GetBestMapForUnit then
		local ok, m = pcall(C_Map.GetBestMapForUnit, "player")
		mapID = ok and m or nil
	end
	-- Human-readable names: the zone and its named area (subzone). An empty
	-- subzone is an unknown area, never a reason to refuse recording.
	local zone = GetRealZoneText and GetRealZoneText() or nil
	local area = GetSubZoneText and GetSubZoneText() or nil
	if zone == "" then
		zone = nil
	end
	if area == "" then
		area = nil
	end
	return zone, area, mapID
end

local function isDead()
	return UnitIsDeadOrGhost and UnitIsDeadOrGhost("player") and true or false
end

------------------------------------------------------------------------------
-- Session control
------------------------------------------------------------------------------

function Main.Current()
	return char and char.current
end

function Main.History()
	return char and char.history or {}
end

local function changed()
	ns.Fire("changed")
end

local UNAVAILABLE = "Saved data unavailable or from a newer LazyPharm version."

function Main.Start(spot)
	if not char then
		return false, UNAVAILABLE
	end
	local cur = char.current
	if cur and cur.state == "recording" then
		return false, "Already recording " .. cur:Label() .. "."
	elseif cur and cur.state == "paused" then
		return false, "A run is paused. Resume it, or stop it before starting a new one."
	end
	Store.Archive(char)
	local zone, area, mapID = location()
	local t = now()
	local faction = UnitFactionGroup and UnitFactionGroup("player") or nil
	local s = Session.New({
		spot = spot,
		zone = zone,
		area = area,
		mapID = mapID,
		character = charKey(),
		realm = realm(),
		faction = faction,
	}, t, readCounts(), GetMoney())
	if isDead() then
		s:SetDead(true, t, false)
	end
	char.current = s
	obs:Reset()
	ns.Floating.Reset()
	lastMoney = GetMoney()
	changed()
	return true, ("Recording %s."):format(s:Label())
end

function Main.Pause(reason)
	local s = Main.Current()
	if not s or s.state ~= "recording" then
		return false, "Nothing is recording."
	end
	-- Book whatever was still settling, as Stop does, so a change observed
	-- while recording is not rebased away as a paused change at Resume.
	local counts, t = readCounts(), now()
	obs:Reconcile(s, counts, t, ctx)
	obs:Reconcile(s, counts, t + Observer.SETTLE, ctx)
	s:Pause(t, reason or "manual")
	obs:Reset()
	ns.Floating.Reset()
	changed()
	return true, "Paused. Time and flows are excluded until you resume."
end

function Main.Resume()
	local s = Main.Current()
	if not s or not s:Resume(now(), readCounts(), GetMoney(), isDead()) then
		return false, "No paused run to resume."
	end
	obs:Reset()
	ns.Floating.Reset()
	lastMoney = GetMoney()
	changed()
	return true, "Resumed " .. s:Label() .. "."
end

function Main.Stop()
	local s = Main.Current()
	if not s or s.state == "stopped" then
		return false, "No run to stop."
	end
	-- Book whatever was still settling before freezing.
	local counts, t = readCounts(), now()
	obs:Reconcile(s, counts, t, ctx)
	obs:Reconcile(s, counts, t + Observer.SETTLE, ctx)
	s:Stop(t, counts, GetMoney())
	s.snapshot = Report.Snapshot(s, Main.Env())
	s.summary = Report.Summary(Report.Build(s, Main.Env(s)))
	obs:Reset()
	ns.Floating.Reset()
	changed()
	return true, "Stopped. The final report is frozen; /lph start begins a new run."
end

-- Saves the current run to history and leaves no current run. A recording or
-- paused run is stopped first; a stopped run keeps its frozen report.
function Main.Clear()
	if readOnly or not char then
		return false, UNAVAILABLE
	end
	local s = char.current
	if not s then
		return false, "No session to clear."
	end
	if s.state ~= "stopped" then
		local ok, msg = Main.Stop()
		if not ok then
			return false, msg
		end
	end
	Store.Archive(char)
	obs:Reset()
	ns.Floating.Reset()
	lastMoney = GetMoney()
	changed()
	return true, ("Saved %s to history; /lph start begins a new run."):format(s:Label())
end

-- Applies a price edit only if every field is valid (see Store.ProposePrices).
-- Returns true and the new settings, or false and per-field messages
-- ({ data = message } when settings cannot be changed at all).
function Main.SetPrices(draft)
	if readOnly or not db or not char then
		return false, { data = UNAVAILABLE }
	end
	local p, errs = Store.ProposePrices(db.settings, draft)
	if not p then
		return false, errs
	end
	Store.ApplyPrices(db.settings, p)
	changed()
	return true, p
end

function Main.Settings()
	return db and db.settings or Store.DEFAULT_SETTINGS
end

-- Floating gold/hour gains: saved and applied at once, apart from the price draft.
function Main.SetFloating(on)
	if readOnly or not db or not char then
		return false
	end
	db.settings.floatingGains = on and true or false
	ns.Floating.SetEnabled(db.settings.floatingGains)
	return true
end

function Main.Rename(spot)
	local s = Main.Current()
	if not s or not spot or spot == "" then
		return false, "Usage: /lph name <session name>"
	end
	s:Rename(spot, now())
	changed()
	return true, "Session named " .. spot .. "."
end

function Main.Note(text, tag)
	local s = Main.Current()
	if not s or not text or text == "" then
		return false, "Usage: /lph note <text> (or /lph gank <text>)"
	end
	s:Note(text, now(), tag)
	changed()
	return true, "Note added."
end

function Main.Build(session)
	return Report.Build(session, Main.Env(session))
end

-- Headline numbers for the history list. Stopped runs carry their frozen
-- summary; others are built live (cheap enough for the current run only).
local summaries = setmetatable({}, { __mode = "k" })
function Main.Summary(session)
	if session.state == "stopped" then
		if session.summary then
			return session.summary
		end
		local hit = summaries[session]
		if not hit then
			hit = Report.Summary(Main.Build(session))
			summaries[session] = hit
		end
		return hit
	end
	return Report.Summary(Main.Build(session), true)
end

function Main.Prune(keep)
	if not char then
		return false, "Saved data unavailable."
	end
	local n = Store.Prune(char, keep)
	changed()
	return true, ("Removed %d older stopped run(s) from history; %d kept."):format(n, #char.history)
end

function Main.Usage()
	return char and Store.Usage(char)
end

------------------------------------------------------------------------------
-- Spells
------------------------------------------------------------------------------

local SPELLS = {
	skinning = { 8613, 8617, 8618, 10768 },
	mining = { 2575, 2576, 3564, 10248 },
	herbalism = { 2366, 2368, 3570, 11993 },
	fishing = { 7620, 7731, 7732, 18248 },
	disenchant = { DISENCHANT_SPELL },
}
local FALLBACK_NAMES = { skinning = "Skinning", mining = "Mining", herbalism = "Herb Gathering", fishing = "Fishing", disenchant = "Disenchant" }
local spellKind, nameKind = {}, {}

local function spellName(id)
	if C_Spell and C_Spell.GetSpellName then
		local ok, n = pcall(C_Spell.GetSpellName, id)
		if ok and n then
			return n
		end
	end
	if GetSpellInfo then
		local ok, n = pcall(GetSpellInfo, id)
		if ok then
			return n
		end
	end
	return nil
end

local function buildSpells()
	for kind, ids in pairs(SPELLS) do
		nameKind[FALLBACK_NAMES[kind]] = kind
		for _, id in ipairs(ids) do
			spellKind[id] = kind
			local n = spellName(id)
			if n then
				nameKind[n] = kind
			end
		end
	end
end

local function kindOf(spellID)
	return spellKind[spellID] or nameKind[spellName(spellID) or ""]
end

local function profession()
	if ctx.craftFrame and GetCraftDisplaySkillLine then
		local n = GetCraftDisplaySkillLine()
		if n then
			return n
		end
	end
	if GetTradeSkillLine then
		local n = GetTradeSkillLine()
		if n and n ~= "UNKNOWN" then
			return n
		end
	end
	return nil
end

------------------------------------------------------------------------------
-- Message formats
------------------------------------------------------------------------------

local parseLoot, parseMoney, moneyLines

local function buildParsers()
	parseLoot = Observer.LootParser({
		{ fmt = LOOT_ITEM_SELF or "You receive loot: %s.", kind = "loot" },
		{ fmt = LOOT_ITEM_SELF_MULTIPLE or "You receive loot: %sx%d.", kind = "loot", multiple = true },
		{ fmt = LOOT_ITEM_PUSHED_SELF or "You receive item: %s.", kind = "pushed" },
		{ fmt = LOOT_ITEM_PUSHED_SELF_MULTIPLE or "You receive item: %sx%d.", kind = "pushed", multiple = true },
		{ fmt = LOOT_ITEM_CREATED_SELF or "You create: %s.", kind = "created" },
		{ fmt = LOOT_ITEM_CREATED_SELF_MULTIPLE or "You create: %sx%d.", kind = "created", multiple = true },
	})
	parseMoney = Observer.MoneyParser({
		gold = GOLD_AMOUNT or "%d Gold",
		silver = SILVER_AMOUNT or "%d Silver",
		copper = COPPER_AMOUNT or "%d Copper",
	})
	moneyLines = {}
	for _, fmt in ipairs({ YOU_LOOT_MONEY or "You loot %s", LOOT_MONEY_SPLIT or "Your share of the loot is %s." }) do
		local p, order = Observer.Pattern(fmt)
		if p then
			moneyLines[#moneyLines + 1] = { pattern = p, order = order }
		end
	end
end

------------------------------------------------------------------------------
-- Events
------------------------------------------------------------------------------

local handlers = {}

local function recording()
	local s = Main.Current()
	return s and s.state == "recording" and s or nil
end

local function reconcile()
	local s = recording()
	if not s then
		return
	end
	local booked = obs:Reconcile(s, readCounts(), now(), ctx)
	if #booked > 0 then
		changed()
	end
end

function handlers.ADDON_LOADED(name)
	if name ~= addonName then
		return
	end
	LazyPharmDB, readOnly = Store.Normalize(LazyPharmDB)
	db = LazyPharmDB
	ns.db = db
	if readOnly then
		Print("Saved data is from a newer LazyPharm version; recording is disabled to protect it.")
	end
end

function handlers.PLAYER_LOGIN()
	buildSpells()
	buildParsers()
	if readOnly then
		return
	end
	char = Store.Char(db, charKey())
	local s = char.current
	-- After a reload or login the run is paused at its last saved moment, so
	-- offline time never counts. Resume rebases inventory and wallet.
	if s and s.state == "recording" then
		s:Pause(s.intervalAt or now(), "reload")
		Print(("%s was paused by the reload or login. /lph resume to continue."):format(s:Label()))
	end
	lastMoney = GetMoney()
	ns.UI.Init(db)
	ns.Panel.Init(db)
	ns.Config.Init()
	ns.Floating.Init(db.settings)
	C_Timer.NewTicker(1, function()
		local cur = recording()
		if cur then
			cur:Fold(now())
			reconcile()
		end
		ns.Fire("tick")
	end)
end

-- The last chance to write before SavedVariables are saved: fold the final
-- active interval and keep a live estimate for the history list.
function handlers.PLAYER_LOGOUT()
	ns.Floating.Reset()
	local s = Main.Current()
	if not s or readOnly then
		return
	end
	local t = now()
	if s.state == "recording" then
		s:Fold(t)
	end
	s.savedAt = t
	if s.state ~= "stopped" then
		local ok, R = pcall(Report.Build, s, Main.Env(s))
		if ok then
			s.summary = Report.Summary(R, true)
		end
	end
end

function handlers.BAG_UPDATE_DELAYED()
	reconcile()
end

function handlers.PLAYER_MONEY()
	local m = GetMoney()
	local d = m - (lastMoney or m)
	lastMoney = m
	local s = recording()
	if not s or d == 0 then
		return
	end
	ctx.lootOpen = obs:LootOpen()
	obs:BookMoney(s, d, now(), ctx)
	changed()
end

function handlers.CHAT_MSG_MONEY(text)
	local s = recording()
	if not s or not parseMoney then
		return
	end
	for _, l in ipairs(moneyLines) do
		local args = Observer.Match(text or "", l.pattern, l.order)
		if args then
			local amount = parseMoney(args[1])
			if amount then
				obs:Coins(s, amount, now())
				changed()
			else
				s:Issue("Coin message not understood: " .. tostring(text), now())
			end
			return
		end
	end
end

function handlers.CHAT_MSG_LOOT(text, _, _, _, _, _, _, _, _, _, lineID)
	local s = recording()
	if not s or not parseLoot then
		return
	end
	local r, why = parseLoot(text)
	if not r then
		if why then
			s:Issue("Loot message not understood: " .. tostring(text), now())
		end
		return -- other players' loot and unrelated lines do not match
	end
	r.identity = lineID and ("loot:" .. tostring(lineID)) or nil
	if obs:Receipt(s, r, now(), ctx) then
		changed()
	end
end

local function onLoot()
	if not recording() then
		return
	end
	local slots = {}
	for i = 1, (GetNumLootItems and GetNumLootItems() or 0) do
		local isItem = true
		if GetLootSlotType then
			isItem = GetLootSlotType(i) == (Enum and Enum.LootSlotType and Enum.LootSlotType.Item or 1)
		end
		local link = GetLootSlotLink and GetLootSlotLink(i)
		if isItem and link then
			local _, _, qty = GetLootSlotInfo(i)
			local source = GetLootSourceInfo and GetLootSourceInfo(i)
			slots[#slots + 1] = { itemID = ns.ItemID(link), qty = qty, sourceGUID = source, link = link }
		end
	end
	obs:LootOpened(slots, now(), IsFishingLoot and IsFishingLoot() or false)
end
handlers.LOOT_READY = onLoot
handlers.LOOT_OPENED = onLoot

function handlers.LOOT_CLOSED()
	obs:LootClosed(now())
end

function handlers.UNIT_SPELLCAST_SENT(unit, _, castGUID, spellID)
	if unit == "player" and kindOf(spellID) == "disenchant" then
		local hint = pendingHint and GetTime() - pendingHint.at <= 5 and pendingHint or nil
		deCast = { castGUID = castGUID, hint = hint }
		pendingHint = nil
	end
end

function handlers.UNIT_SPELLCAST_SUCCEEDED(unit, castGUID, spellID)
	if unit ~= "player" then
		return
	end
	local s = recording()
	if not s then
		return
	end
	local kind = kindOf(spellID)
	local t = now()
	obs:SpellSucceeded(spellID, spellName(spellID))
	if kind == "disenchant" then
		local hint = deCast and deCast.castGUID == castGUID and deCast.hint or (deCast and deCast.hint)
		deCast = nil
		local tid = s:Transform("disenchant", t, hint and { itemID = hint.itemID, link = hint.link })
		obs:CastSucceeded("disenchant", t, { transform = tid })
		if hint then
			obs:ExpectOut(hint.itemID, 1, "de-input", t, { transform = tid, link = hint.link }, nil, { confirmed = true })
		else
			s:Issue("Disenchant cast without an identified input item.", t)
		end
	elseif kind then
		obs:CastSucceeded(kind, t)
	elseif ctx.tradeSkill or ctx.craftFrame then
		obs:CastSucceeded("craft", t, { profession = profession() })
	end
end

local function castFailed(unit, castGUID, spellID)
	if unit ~= "player" then
		return
	end
	local kind = kindOf(spellID)
	if kind then
		obs:CastFailed(kind)
		if kind == "disenchant" then
			deCast = nil
		end
	end
end
handlers.UNIT_SPELLCAST_FAILED = castFailed
handlers.UNIT_SPELLCAST_FAILED_QUIET = castFailed
handlers.UNIT_SPELLCAST_INTERRUPTED = castFailed

local function deathState(died)
	local s = Main.Current()
	if not s or s.state == "stopped" then
		return
	end
	local t = now()
	local cause, killer
	if died then
		cause, killer = obs:DeathCause(t)
	end
	if s:SetDead(died or isDead(), t, died, cause, killer) then
		changed()
	end
end

function handlers.PLAYER_DEAD()
	deathState(true)
end

function handlers.PLAYER_ALIVE()
	deathState(false)
end

function handlers.PLAYER_UNGHOST()
	deathState(false)
end

local DAMAGE = { SWING_DAMAGE = true, RANGE_DAMAGE = true, SPELL_DAMAGE = true, SPELL_PERIODIC_DAMAGE = true, DAMAGE_SHIELD = true }

function handlers.COMBAT_LOG_EVENT_UNFILTERED()
	if not recording() or not CombatLogGetCurrentEventInfo then
		return
	end
	local _, sub, _, srcGUID, srcName, srcFlags, _, dstGUID = CombatLogGetCurrentEventInfo()
	if DAMAGE[sub] and dstGUID and dstGUID == UnitGUID("player") then
		obs:Hit(srcGUID, srcName, srcFlags, now())
	end
end

local function zone()
	local s = recording()
	if s then
		local z, sub = location()
		if s:Locate(z, sub, now()) then
			changed()
		end
	end
end
handlers.ZONE_CHANGED = zone
handlers.ZONE_CHANGED_INDOORS = zone
handlers.ZONE_CHANGED_NEW_AREA = zone

-- Closing a window reconciles while its context still applies, so a change
-- made just before closing keeps it (the residual remembers what it saw).
local function flag(key, value)
	return function()
		if not value then
			reconcile()
		end
		ctx[key] = value
		if not value then
			ctx.closedAt = ctx.closedAt or {}
			ctx.closedAt[key] = now()
			reconcile()
		end
	end
end
handlers.MERCHANT_SHOW = flag("merchant", true)
handlers.MERCHANT_CLOSED = flag("merchant", false)
handlers.BANKFRAME_OPENED = flag("bank", true)
handlers.BANKFRAME_CLOSED = flag("bank", false)
handlers.MAIL_SHOW = flag("mail", true)
handlers.MAIL_CLOSED = flag("mail", false)
handlers.AUCTION_HOUSE_SHOW = flag("auction", true)
handlers.AUCTION_HOUSE_CLOSED = flag("auction", false)
handlers.TRADE_SHOW = flag("trade", true)
handlers.TRADE_CLOSED = flag("trade", false)
handlers.TRAINER_SHOW = flag("trainer", true)
handlers.TRAINER_CLOSED = flag("trainer", false)
handlers.TRADE_SKILL_SHOW = flag("tradeSkill", true)
handlers.TRADE_SKILL_CLOSE = flag("tradeSkill", false)
handlers.CRAFT_SHOW = flag("craftFrame", true)
handlers.CRAFT_CLOSE = flag("craftFrame", false)

function handlers.QUEST_TURNED_IN()
	ctx.questAt = now()
end

function handlers.GET_ITEM_INFO_RECEIVED()
	changed()
end

events:SetScript("OnEvent", function(_, event, ...)
	local h = handlers[event]
	if h then
		h(...)
	end
end)
-- Restricted events can raise ADDON_ACTION_FORBIDDEN even inside pcall.
-- Combat-log access is optional (killer attribution only). Do not probe by
-- registering: require the client's explicit permission before subscribing.
local function combatLogAvailable()
	if not (C_CombatLog and type(C_CombatLog.IsCombatLogRestricted) == "function")
		or type(CombatLogGetCurrentEventInfo) ~= "function" then
		return false
	end
	local ok, restricted = pcall(C_CombatLog.IsCombatLogRestricted)
	if not ok or restricted ~= false then
		return false
	end
	if C_EventUtils and type(C_EventUtils.IsCallbackEvent) == "function" then
		local valid, callback = pcall(C_EventUtils.IsCallbackEvent, "COMBAT_LOG_EVENT_UNFILTERED")
		if not valid or callback ~= false then
			return false
		end
	end
	return true
end

-- Unknown events only disable their feature; restricted ones are skipped first.
ns.missingEvents = {}
for event in pairs(handlers) do
	if (event == "COMBAT_LOG_EVENT_UNFILTERED" and not combatLogAvailable())
		or not pcall(events.RegisterEvent, events, event) then
		ns.missingEvents[#ns.missingEvents + 1] = event
	end
end

------------------------------------------------------------------------------
-- Hooks (post-hooks only)
------------------------------------------------------------------------------

local function transferOpen()
	return ctx.merchant or ctx.bank or ctx.mail or ctx.trade or ctx.auction
end

-- A deliberate item use: either the target of a pending Disenchant or a use
-- that may consume the item. Only an observed decrease books consumption.
local function used(itemID, link)
	if not itemID or not recording() then
		return
	end
	if SpellIsTargeting and SpellIsTargeting() then
		pendingHint = { itemID = itemID, link = link, at = GetTime() }
		return
	end
	if transferOpen() then
		return -- right-click sells, banks, mails or trades instead of using
	end
	-- The item's use spell succeeding is the evidence that it was used.
	local spell, spellID
	if GetItemSpell then
		local ok, n, sid = pcall(GetItemSpell, itemID)
		if ok then
			spell, spellID = n, sid
		end
	end
	obs:ExpectOut(itemID, 1, "consumed", now(), nil, nil, { spell = spellID, spellName = spell })
end

local useContainer = (C_Container and C_Container.UseContainerItem) and C_Container or (_G.UseContainerItem and _G)
if useContainer then
	hooksecurefunc(useContainer, "UseContainerItem", function(bag, slot)
		local id, link
		if C_Container and C_Container.GetContainerItemInfo then
			local info = C_Container.GetContainerItemInfo(bag, slot)
			id, link = info and info.itemID, info and info.hyperlink
		elseif GetContainerItemLink then
			link = GetContainerItemLink(bag, slot)
			id = ns.ItemID(link)
		end
		used(id, link)
	end)
end

for _, t in ipairs({ { C_Item, "UseItemByName" }, { _G, "UseItemByName" } }) do
	if t[1] and type(t[1][t[2]]) == "function" then
		hooksecurefunc(t[1], t[2], function(name)
			local id = ns.ItemID(name)
			if not id and C_Item and C_Item.GetItemInfoInstant then
				id = C_Item.GetItemInfoInstant(name)
			end
			used(id)
		end)
		break
	end
end

if UseAction then
	hooksecurefunc("UseAction", function(slot)
		local kind, id = GetActionInfo(slot)
		if kind == "item" then
			used(id)
		end
	end)
end

if RepairAllItems then
	hooksecurefunc("RepairAllItems", function()
		ctx.repairAt = now()
	end)
end
if TakeTaxiNode then
	hooksecurefunc("TakeTaxiNode", function()
		ctx.taxiAt = now()
	end)
end
-- Auction house calls (native UI, Auctionator or any other caller): context
-- for the wallet change that follows, never proof the post or purchase
-- happened. Only the observed wallet and bag changes are booked.
local function hookAll(list, fn)
	for _, t in ipairs(list) do
		local tbl, name = t[1], t[2]
		if tbl and type(tbl[name]) == "function" then
			hooksecurefunc(tbl, name, fn)
		end
	end
end
local function locationItem(location)
	if C_Item and C_Item.GetItemID and location then
		local ok, id = pcall(C_Item.GetItemID, location)
		return ok and tonumber(id) or nil
	end
end
-- A post also records the listing (item, quantity, price) so a later sale
-- invoice can be tied to it (see Session:MatchListing).
local function posted(info)
	ctx.postAt = now()
	local s = recording()
	if s and info then
		s:AuctionPosted(info, now())
	end
end
hookAll({ { C_AuctionHouse, "PostItem" } }, function(location, _, quantity, _, buyout)
	local id = locationItem(location)
	posted(id and { itemID = id, qty = tonumber(quantity), buyout = tonumber(buyout) })
end)
hookAll({ { C_AuctionHouse, "PostCommodity" } }, function(location, _, quantity, unitPrice)
	local id = locationItem(location)
	posted(id and { itemID = id, qty = tonumber(quantity), unit = tonumber(unitPrice) })
end)
hookAll({ { _G, "PostAuction" }, { _G, "StartAuction" } }, function()
	posted(nil)
end)
hookAll({ { C_AuctionHouse, "ConfirmCommoditiesPurchase" } }, function(itemID, quantity)
	ctx.buyAt, ctx.buy = now(), { itemID = tonumber(itemID), qty = tonumber(quantity) }
end)
-- An item auction bid names only the auction; the client may know its item.
hookAll({ { C_AuctionHouse, "PlaceBid" } }, function(auctionID)
	local id
	if C_AuctionHouse.GetAuctionInfoByID then
		local ok, info = pcall(C_AuctionHouse.GetAuctionInfoByID, auctionID)
		if ok and type(info) == "table" then
			id = (type(info.itemKey) == "table" and tonumber(info.itemKey.itemID)) or ns.ItemID(info.itemLink)
		end
	end
	ctx.buyAt, ctx.buy = now(), { itemID = id }
end)
hookAll({ { _G, "PlaceAuctionBid" } }, function()
	ctx.buyAt, ctx.buy = now(), {}
end)

-- Mailbox takes: the row is read when the player takes from it, before the
-- server answers (row numbers are reused afterwards). Viewing the inbox books
-- nothing; only the wallet and bag changes that follow do.
local function subjectPattern(fmt)
	if type(fmt) ~= "string" or fmt == "" then
		return nil
	end
	local p = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
	p = p:gsub("%%s", "(.+)") -- the item name in "Auction expired: %s"
	return "^" .. p .. "$"
end
local RETURNED = { subjectPattern(_G.AUCTION_EXPIRED_MAIL_SUBJECT), subjectPattern(_G.AUCTION_REMOVED_MAIL_SUBJECT) }
local OUTBID = subjectPattern(_G.AUCTION_OUTBID_MAIL_SUBJECT)
local AH_MAIL_DAYS = 30

local function readTake(i, only)
	if not GetInboxHeaderInfo then
		return nil
	end
	local ok, _, _, _, subject, money, cod, daysLeft = pcall(GetInboxHeaderInfo, i)
	if not ok then
		return nil
	end
	local take = { kind = "mail", items = {} }
	local invoiceType, itemName, _, bid, _, _, _, _, _, _, count
	if GetInboxInvoiceInfo then
		local okI
		okI, invoiceType, itemName, _, bid, _, _, _, _, _, _, count = pcall(GetInboxInvoiceInfo, i)
		if not okI then
			invoiceType = nil
		end
	end
	if invoiceType == "buyer" then
		take.kind, take.paid, take.count, take.name = "buyer", bid, count, itemName
	elseif invoiceType == "seller" then
		take.kind, take.count, take.name, take.gross = "seller", count, itemName, bid
	elseif invoiceType then
		take.kind = "invoice" -- seller_temp_invoice: no money is collected yet
	elseif type(subject) == "string" then
		for _, p in ipairs(RETURNED) do
			if subject:match(p) then
				take.kind = "return"
			end
		end
		if OUTBID and subject:match(OUTBID) then
			take.kind = "refund"
		end
	end
	-- Auction house mail is kept AH_MAIL_DAYS: what is left dates when it was
	-- sent, so a mail older than a transaction is never taken for its result.
	if take.kind ~= "mail" and type(daysLeft) == "number" and daysLeft > 0 and daysLeft <= AH_MAIL_DAYS then
		take.sentAt = now() - (AH_MAIL_DAYS - daysLeft) * 86400
	end
	if type(cod) == "number" and cod > 0 and take.kind == "mail" then
		take.kind, take.cod = "cod", cod
	end
	if only ~= "items" and type(money) == "number" and money > 0 then
		take.money = money
	end
	if only ~= "money" and GetInboxItem then
		for a = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
			if type(only) ~= "number" or only == a then
				local okA, name, itemID, _, n = pcall(GetInboxItem, i, a)
				if okA and name and itemID then
					take.items[itemID] = (take.items[itemID] or 0) + (n or 1)
				end
			end
		end
	end
	return take
end

local function onTake(i, only)
	if recording() then
		local take = readTake(i, only)
		if take then
			obs:MailTake(take, now())
		end
	end
end
if TakeInboxItem then
	hooksecurefunc("TakeInboxItem", function(i, a)
		onTake(i, a or "items")
	end)
end
if TakeInboxMoney then
	hooksecurefunc("TakeInboxMoney", function(i)
		onTake(i, "money")
	end)
end
if AutoLootMailItem then
	hooksecurefunc("AutoLootMailItem", function(i)
		onTake(i)
	end)
end

if DeleteCursorItem then
	hooksecurefunc("DeleteCursorItem", function()
		ctx.destroyedAt = now()
	end)
end

------------------------------------------------------------------------------
-- Slash commands
------------------------------------------------------------------------------

local HELP = {
	"/lph - show the session panel in its saved Mini or Normal view; + and - in a window's header step through Mini, Normal and Report (closing any never stops recording)",
	"/lph config (or /lph settings) - price age limit, panel view and position; also the gear in each window's header",
	"/lph start [name] | pause | resume | stop - one session from Start to Stop, wherever you go",
	"/lph name <name> - name the current session",
	"Click Prices on the panel to list items with price issues",
	"/lph note <text>, /lph gank <text> - add an incident note",
	"/lph age <days> - Auctionator quotes older than this are stale (no AH scan is made)",
	"/lph history - list of sessions, newest first",
	"/lph status - state, estimate and saved-data size",
	"/lph prune <keep> - delete all but the newest <keep> stopped runs from saved data",
}

local function report(ok, msg)
	if msg then
		Print(msg)
	end
end

SLASH_LAZYPHARM1 = "/lph"
SLASH_LAZYPHARM2 = "/lazypharm"
SlashCmdList.LAZYPHARM = function(msg)
	local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
	cmd = cmd:lower()
	if readOnly or not char then
		Print("Not recording: saved data unavailable or from a newer version.")
		return
	end
	if cmd == "" or cmd == "show" then
		ns.Panel.Show()
	elseif cmd == "config" or cmd == "settings" then
		ns.Config.Show()
	elseif cmd == "start" then
		report(Main.Start(rest))
	elseif cmd == "pause" then
		report(Main.Pause())
	elseif cmd == "resume" then
		report(Main.Resume())
	elseif cmd == "stop" then
		report(Main.Stop())
		ns.UI.Show()
	elseif cmd == "name" or cmd == "spot" then
		report(Main.Rename(rest))
	elseif cmd == "note" then
		report(Main.Note(rest))
	elseif cmd == "gank" then
		report(Main.Note(rest ~= "" and rest or "Ganked", "gank"))
	elseif cmd == "vendor" or cmd == "ah" then
		Print("Items are valued automatically at their best vendor or AH return (and disenchanting, if this character knows Disenchant); per-item overrides are retired.")
	elseif cmd == "fee" then
		Print("The AH cut setting is retired: estimates use full Auctionator quotes; recorded pickups keep their values.")
	elseif cmd == "age" then
		local ok, r = Main.SetPrices({ age = rest })
		Print(ok and ("Quotes older than %g days are stale."):format(r.maxAgeDays) or r.data or "Usage: /lph age <days>")
	elseif cmd == "history" or cmd == "sessions" or cmd == "areas" then
		ns.UI.Show()
		ns.UI.ShowSessions(true)
	elseif cmd == "prune" then
		local keep = tonumber(rest)
		if not keep or keep < 0 or keep ~= math.floor(keep) then
			Print("Usage: /lph prune <keep> (e.g. /lph prune 10). Nothing is removed automatically.")
		else
			report(Main.Prune(keep))
		end
	elseif cmd == "status" then
		local s = Main.Current()
		if not s then
			Print("No session. /lph start [name] to begin recording.")
		else
			local R = Main.Build(s)
			Print(("%s: %s, %s active, estimated net %s (%s/h)%s."):format(s:Label(), s.state, ns.Duration(R.active), Money.Format(R.net),
				R.netPerHour and Money.Format(R.netPerHour) or "?", R.complete and "" or ", incomplete"))
		end
		local u = Main.Usage()
		if u then
			Print(("Saved data: %d run(s), %d raw event(s)%s for this character."):format(u.runs, u.events, u.dropped > 0 and (", " .. u.dropped .. " beyond the per-run cap not kept") or ""))
		end
		if not Prices.Available() then
			Print("Auctionator not found: AH values are unavailable; quantities and vendor values still work.")
		end
		if #ns.missingEvents > 0 then
			Print("Unavailable client events: " .. table.concat(ns.missingEvents, ", "))
		end
	else
		for _, line in ipairs(HELP) do
			Print(line)
		end
	end
end
