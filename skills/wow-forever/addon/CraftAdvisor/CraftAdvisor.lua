-- CraftAdvisor: collects inventory, known recipes and Auctionator prices
-- into CraftAdvisorDB (SavedVariables) so they can be analysed outside the game.
-- Data is written to disk by the game on /reload or logout.

local ADDON = "CraftAdvisor"
local AH_CUT = 0.05

CraftAdvisorDB = CraftAdvisorDB or {}

local charKey
local f = CreateFrame("Frame")

local function ItemIDFromLink(link)
    if not link then return nil end
    local id = link:match("item:(%d+)")
    return id and tonumber(id)
end

local function Char()
    CraftAdvisorDB.chars = CraftAdvisorDB.chars or {}
    local c = CraftAdvisorDB.chars[charKey]
    if not c then
        c = { professions = {} }
        CraftAdvisorDB.chars[charKey] = c
    end
    c.professions = c.professions or {}
    return c
end

---------------------------------------------------------------------------
-- Containers
---------------------------------------------------------------------------
local GetNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
local GetSlotLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink

local function SlotCount(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        return info and info.stackCount or 0
    end
    local _, count = GetContainerItemInfo(bag, slot)
    return count or 0
end

local function ScanBags(bagList)
    local items = {}
    for _, bag in ipairs(bagList) do
        local n = GetNumSlots(bag) or 0
        for slot = 1, n do
            local id = ItemIDFromLink(GetSlotLink(bag, slot))
            if id then
                items[id] = (items[id] or 0) + SlotCount(bag, slot)
            end
        end
    end
    return items
end

local function ScanInventory()
    local bags = {}
    for b = 0, (NUM_BAG_SLOTS or 4) do table.insert(bags, b) end
    local c = Char()
    c.bags = ScanBags(bags)
    c.money = GetMoney()
    c.bagsScanned = time()
end

local function ScanBank()
    local bags = { BANK_CONTAINER or -1 }
    local first = (NUM_BAG_SLOTS or 4) + 1
    for b = first, first + (NUM_BANKBAGSLOTS or 6) - 1 do table.insert(bags, b) end
    local c = Char()
    c.bank = ScanBags(bags)
    c.bankScanned = time()
end

---------------------------------------------------------------------------
-- Location: last known position of the character (zone, subzone, map coords).
-- Updated on zone changes and before every save; reaches disk on /reload or logout,
-- so it is "where the character was at the last save", not live.
---------------------------------------------------------------------------
local function ScanLocation()
    local loc = {
        zone = GetRealZoneText and GetRealZoneText() or nil,
        subZone = GetSubZoneText and GetSubZoneText() or nil,
        t = time(),
    }
    if loc.subZone == "" then loc.subZone = nil end
    if IsInInstance then
        local inInst, kind = IsInInstance()
        if inInst then loc.instance = kind end   -- "party" | "raid" | "pvp" | "arena" | "scenario"
    end
    if C_Map and C_Map.GetBestMapForUnit then
        local mapID = C_Map.GetBestMapForUnit("player")
        if mapID then
            loc.mapID = mapID
            local info = C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
            if info and info.name then loc.map = info.name end
            -- nil inside instances: the game hides coordinates there
            local pos = C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(mapID, "player")
            if pos then
                local x, y = pos:GetXY()
                if x and y and (x > 0 or y > 0) then
                    loc.x = math.floor(x * 1000 + 0.5) / 10   -- percent, 1 decimal, like /way
                    loc.y = math.floor(y * 1000 + 0.5) / 10
                end
            end
        end
    end
    Char().location = loc
end

local function LocationText(loc)
    if not loc then return "unknown" end
    local s = loc.zone or loc.map or "?"
    if loc.subZone then s = s .. " - " .. loc.subZone end
    if loc.x then s = s .. string.format(" (%.1f, %.1f)", loc.x, loc.y) end
    return s
end

---------------------------------------------------------------------------
-- Professions (classic trade skill + craft windows)
---------------------------------------------------------------------------
-- Modern profession window (WoW Forever uses this, like Mastercraft's ScanModern)
local DIFFICULTY = { [0] = "optimal", "medium", "easy", "trivial" }

local function ScanModern()
    local T = C_TradeSkillUI
    if (T.IsTradeSkillLinked and T.IsTradeSkillLinked()) or (T.IsTradeSkillGuild and T.IsTradeSkillGuild()) then return end
    local base = T.GetBaseProfessionInfo and T.GetBaseProfessionInfo()
    local prof = base and base.professionName
    if not prof or prof == "" then return end
    local recipes = {}
    for _, id in ipairs(T.GetAllRecipeIDs() or {}) do
        local info = T.GetRecipeInfo(id)
        if info and info.name and info.learned then
            local r = { id = id, name = info.name, difficulty = DIFFICULTY[info.relativeDifficulty], reagents = {},
                        minMade = 1, maxMade = 1 }
            local schematic = T.GetRecipeSchematic and T.GetRecipeSchematic(id, false)
            if schematic then
                r.output = schematic.outputItemID
                if schematic.quantityMin and schematic.quantityMin > 0 then r.minMade = schematic.quantityMin end
                r.maxMade = (schematic.quantityMax and schematic.quantityMax > 0) and schematic.quantityMax or r.minMade
                for _, slot in ipairs(schematic.reagentSlotSchematics or {}) do
                    local basic = not Enum.CraftingReagentType or slot.reagentType == Enum.CraftingReagentType.Basic
                    local reagent = slot.reagents and slot.reagents[1]
                    if basic and reagent and reagent.itemID then
                        table.insert(r.reagents, { id = reagent.itemID, qty = slot.quantityRequired or 1 })
                    end
                end
            end
            if T.GetRecipeCooldown then
                local ok, cd = pcall(T.GetRecipeCooldown, id)
                if ok then r.cooldown = cd end
            end
            table.insert(recipes, r)
        end
    end
    if #recipes == 0 then return end
    -- skill level: the child profession line has it on modern clients
    local rank, maxRank = base.skillLevel, base.maxSkillLevel
    if T.GetChildProfessionInfo then
        local ok, child = pcall(T.GetChildProfessionInfo)
        if ok and child and child.skillLevel and child.skillLevel > 0 then rank, maxRank = child.skillLevel, child.maxSkillLevel end
    end
    Char().professions[prof] = { rank = rank, maxRank = maxRank, recipes = recipes, scanned = time() }
    print(string.format("|cff33ff99CraftAdvisor|r scanned %s: %d recipes", prof, #recipes))
    return true
end

local function ScanTradeSkill()
    if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs then
        local ok, res = pcall(ScanModern)
        if not ok then print("|cffff4444CraftAdvisor scan error:|r " .. tostring(res)) end
        if ok and res then return end
        -- modern API found nothing: fall through to the classic one
    end
    if not GetTradeSkillLine or not GetNumTradeSkills then return end
    local prof, rank, maxRank = GetTradeSkillLine()
    if not prof or prof == "UNKNOWN" then return end
    local recipes = {}
    for i = 1, GetNumTradeSkills() do
        local name, kind = GetTradeSkillInfo(i)
        if name and kind ~= "header" and kind ~= "subheader" then
            local minMade, maxMade = 1, 1
            if GetTradeSkillNumMade then minMade, maxMade = GetTradeSkillNumMade(i) end
            local r = {
                name = name,
                difficulty = kind,
                output = ItemIDFromLink(GetTradeSkillItemLink(i)),
                minMade = minMade or 1,
                maxMade = maxMade or minMade or 1,
                reagents = {},
            }
            if GetTradeSkillCooldown then r.cooldown = GetTradeSkillCooldown(i) end
            for j = 1, GetTradeSkillNumReagents(i) do
                local _, _, qty = GetTradeSkillReagentInfo(i, j)
                local id = ItemIDFromLink(GetTradeSkillReagentItemLink(i, j))
                if id then table.insert(r.reagents, { id = id, qty = qty or 1 }) end
            end
            table.insert(recipes, r)
        end
    end
    if #recipes == 0 then return end -- list still loading or filtered empty
    Char().professions[prof] = { rank = rank, maxRank = maxRank, recipes = recipes, scanned = time() }
    print(string.format("|cff33ff99CraftAdvisor|r scanned %s: %d recipes", prof, #recipes))
end

local function ScanCraft()
    if not GetNumCrafts then return end
    local prof, rank, maxRank
    if GetCraftDisplaySkillLine then prof, rank, maxRank = GetCraftDisplaySkillLine() end
    if not prof or prof == "" then return end
    local recipes = {}
    for i = 1, GetNumCrafts() do
        local name, _, kind = GetCraftInfo(i)
        if name and kind ~= "header" then
            local r = {
                name = name,
                difficulty = kind,
                output = GetCraftItemLink and ItemIDFromLink(GetCraftItemLink(i)) or nil, -- enchants usually have no item
                minMade = 1, maxMade = 1,
                reagents = {},
            }
            for j = 1, GetCraftNumReagents(i) do
                local _, _, qty = GetCraftReagentInfo(i, j)
                local id = ItemIDFromLink(GetCraftReagentItemLink(i, j))
                if id then table.insert(r.reagents, { id = id, qty = qty or 1 }) end
            end
            table.insert(recipes, r)
        end
    end
    if #recipes == 0 then return end
    Char().professions[prof] = { rank = rank, maxRank = maxRank, recipes = recipes, scanned = time(), isCraft = true }
end

---------------------------------------------------------------------------
-- Prices (via Auctionator public API)
---------------------------------------------------------------------------
local function HasAuctionator()
    return Auctionator and Auctionator.API and Auctionator.API.v1
end

local function CollectItemIDs()
    local ids = {}
    for _, c in pairs(CraftAdvisorDB.chars or {}) do
        for id in pairs(c.bags or {}) do ids[id] = true end
        for id in pairs(c.bank or {}) do ids[id] = true end
        for _, p in pairs(c.professions or {}) do
            for _, r in ipairs(p.recipes or {}) do
                if r.output then ids[r.output] = true end
                for _, rg in ipairs(r.reagents) do ids[rg.id] = true end
            end
        end
    end
    return ids
end

local function RefreshPrices()
    local api = HasAuctionator()
    local items = {}
    for id in pairs(CollectItemIDs()) do
        local name, _, quality, _, _, _, _, stack, _, _, sellPrice = GetItemInfo(id)
        local e = { name = name, quality = quality, stack = stack, vendorSell = sellPrice }
        if api then
            e.ah = api.GetAuctionPriceByItemID(ADDON, id)
            e.ageDays = api.GetAuctionAgeByItemID(ADDON, id)
            e.vendorBuy = api.GetVendorPriceByItemID(ADDON, id)
        end
        items[id] = e
    end
    CraftAdvisorDB.items = items
    CraftAdvisorDB.pricesUpdated = time()
    CraftAdvisorDB.auctionator = api and true or false
end

---------------------------------------------------------------------------
-- In-game quick report: /ca top
---------------------------------------------------------------------------
local function UnitCost(id)
    local e = CraftAdvisorDB.items and CraftAdvisorDB.items[id]
    if not e then return nil end
    local best
    if e.ah then best = e.ah end
    if e.vendorBuy and (not best or e.vendorBuy < best) then best = e.vendorBuy end
    return best
end

local function Money(c)
    if not c then return "?" end
    return GetCoinTextureString and GetCoinTextureString(math.floor(c)) or tostring(c)
end

local function TopReport(n)
    RefreshPrices()
    local rows = {}
    for _, p in pairs(Char().professions) do
        for _, r in ipairs(p.recipes) do
            local out = r.output and CraftAdvisorDB.items[r.output]
            if out and out.ah then
                local cost, ok = 0, true
                for _, rg in ipairs(r.reagents) do
                    local uc = UnitCost(rg.id)
                    if not uc then ok = false break end
                    cost = cost + uc * rg.qty
                end
                if ok then
                    local made = ((r.minMade or 1) + (r.maxMade or 1)) / 2
                    local revenue = out.ah * made * (1 - AH_CUT)
                    table.insert(rows, { name = r.name, profit = revenue - cost, cost = cost })
                end
            end
        end
    end
    table.sort(rows, function(a, b) return a.profit > b.profit end)
    print("|cff33ff99CraftAdvisor|r top recipes (AH price -5% minus reagent cost):")
    for i = 1, math.min(n, #rows) do
        local r = rows[i]
        print(string.format("%d. %s: %s%s (cost %s)", i, r.name, r.profit < 0 and "-" or "", Money(math.abs(r.profit)), Money(r.cost)))
    end
    if #rows == 0 then print("No data yet: open your profession windows and do an Auctionator scan.") end
end

---------------------------------------------------------------------------
-- Market scan: our own reading of the whole auction house.
-- Forever uses the modern AH: C_AuctionHouse.ReplicateItems() returns every
-- listing at once (server limit: once per 15 min). We read the replicate list
-- whenever it arrives - from our /ca scan or from Auctionator's full scan.
-- Per item we store depth (listings, quantity, sellers count) and price
-- points; seller names are stored only with the "Save seller names" setting.
-- The addon keeps only the last few scans (market.latest + market.older);
-- the skill's scripts archive every scan into separate files after a Reload,
-- so history lives outside the game and this file stays small.
---------------------------------------------------------------------------
local MAX_ITEM_SELLERS = 10      -- per item: the biggest sellers kept by name
local MAX_SCANS = 3              -- upper limit of the scansToKeep setting

-- Settings: changed in the CraftAdvisor window, stored in CraftAdvisorDB.settings
local DEFAULTS = { trackSellers = false, scansToKeep = 3 }
local function Settings()
    local s = CraftAdvisorDB.settings
    if type(s) ~= "table" then s = {}; CraftAdvisorDB.settings = s end
    for k, v in pairs(DEFAULTS) do if s[k] == nil then s[k] = v end end
    if type(s.minimap) ~= "table" then s.minimap = {} end   -- LibDBIcon position / hidden
    return s
end
local function TrackSellers() return Settings().trackSellers == true end
local function ScansToKeep() return math.max(1, math.min(MAX_SCANS, math.floor(tonumber(Settings().scansToKeep) or MAX_SCANS))) end

local ahOpen, marketBusy, scanRequested = false, false, false
local marketProgress, scanRequestedAt = 0, 0 -- for the progress bar in the CraftAdvisor window
local owned = {}   -- auctionID -> what we know about our own auction (filled on OWNED_AUCTIONS_UPDATED)
local replicateBy  -- who asked for the full scan being read: CraftAdvisor | Auctionator | Blackthornes (Tradeskills) | another addon

local function Market()
    CraftAdvisorDB.market = CraftAdvisorDB.market or {}
    return CraftAdvisorDB.market
end

-- number of scans held in the file now (latest + older)
local function ScansHeld()
    local m = CraftAdvisorDB.market
    if not (m and m.latest) then return 0 end
    return 1 + #(m.older or {})
end

-- price at which `share` of the total quantity is reached (prices sorted asc)
local function QtyPercentile(list, total, share)
    local need, acc = total * share, 0
    for _, e in ipairs(list) do
        acc = acc + e[2]
        if acc >= need then return e[1] end
    end
    return list[#list] and list[#list][1]
end

-- price points of one item from its listings { {unitPrice, qty}, ... } (sorted here, cheapest first):
-- total qty, min, p25, median (by quantity) and the ladder "price:qty,..." of the first 8 distinct prices
local function PriceStats(list)
    table.sort(list, function(x, y) return x[1] < y[1] end)
    local total = 0
    for _, e in ipairs(list) do total = total + e[2] end
    local ladder, levels, lastP = {}, 0, nil
    for _, e in ipairs(list) do
        local p = math.floor(e[1] + 0.5)
        if p == lastP then
            ladder[levels][2] = ladder[levels][2] + e[2]
        else
            if levels >= 8 then break end
            levels = levels + 1
            ladder[levels] = { p, e[2] }
            lastP = p
        end
    end
    local parts = {}
    for i, l in ipairs(ladder) do parts[i] = l[1] .. ":" .. l[2] end
    return {
        q = total,
        min = math.floor(list[1][1] + 0.5),
        p25 = math.floor(QtyPercentile(list, total, 0.25) + 0.5),
        med = math.floor(QtyPercentile(list, total, 0.5) + 0.5),
        ladder = table.concat(parts, ","),
    }
end

local function FinishMarket(acc, numListings, startedAt)
    local m = Market()
    local items, now = {}, time()
    local itemCount = 0
    local track = TrackSellers()
    local bySeller = {}   -- name -> { listings, qty, value, items }
    for id, a in pairs(acc) do
        local st = PriceStats(a.p)
        local sellers = 0
        local sellerList = {}
        for name, s in pairs(a.s) do
            sellers = sellers + 1
            if track then
                table.insert(sellerList, { name, s.q, s.min, s.n })
                local g = bySeller[name]
                if not g then g = { listings = 0, qty = 0, value = 0, items = 0 }; bySeller[name] = g end
                g.listings = g.listings + s.n; g.qty = g.qty + s.q; g.value = g.value + s.v; g.items = g.items + 1
            end
        end
        local sellerStr
        if track and #sellerList > 0 then
            table.sort(sellerList, function(x, y) return x[2] > y[2] end)
            local parts = {}
            for i = 1, math.min(MAX_ITEM_SELLERS, #sellerList) do
                local s = sellerList[i]
                parts[i] = string.format("%s:%d:%d:%d", s[1], s[2], math.floor(s[3] + 0.5), s[4])
            end
            sellerStr = table.concat(parts, ",")
        end
        st.name, st.n, st.s = a.name, #a.p, sellers
        st.sellers = sellerStr   -- "name:qty:minUnitPrice:listings,..." (only with seller tracking)
        items[id] = st
        itemCount = itemCount + 1
    end
    -- the previous scan moves to market.older (oldest first) until the buffer is full;
    -- the scripts archive each scan by its time, so a scan dropped here after a Reload is not lost
    local older = m.older or {}
    if m.latest then table.insert(older, m.latest) end
    while #older > ScansToKeep() - 1 do table.remove(older, 1) end
    m.older = (#older > 0) and older or nil
    m.latest = { time = now, listings = numListings, itemCount = itemCount, seconds = now - startedAt, items = items,
                 sellers = track and bySeller or nil, by = replicateBy }
    marketBusy = false
    print(string.format("|cff33ff99CraftAdvisor|r market scan saved: %d listings, %d items.", numListings, itemCount))
    StaticPopup_Show("CRAFTADVISOR_SAVE")
end

-- REPLICATE_ITEM_LIST_UPDATE fires many times for one full scan (again each time the client loads
-- info for more items), so read the list only once per ReplicateItems() request - ours or Auctionator's
-- (hooked below), like Auctionator does. Otherwise the same 400k listings are re-read in a loop.
local replicatePending = false
-- who asked for the full scan: other addons stamp their request time just before calling ReplicateItems
local function AuctionatorReplicateTime()
    local st = type(Auctionator) == "table" and type(Auctionator.SavedState) == "table" and Auctionator.SavedState
    return st and tonumber(st.TimeOfLastReplicateScan) or 0
end
local function BlackthornesReplicateTime()   -- Blackthornes Tradeskills (its "Auto Scan" runs one on every AH visit)
    return type(BlackthornesTSDB) == "table" and tonumber(BlackthornesTSDB.lastReplicateRequest) or 0
end
local function HookReplicate()
    if C_AuctionHouse and C_AuctionHouse.ReplicateItems then
        hooksecurefunc(C_AuctionHouse, "ReplicateItems", function()
            replicatePending = true
            local now = time()
            if scanRequested then replicateBy = "CraftAdvisor"
            elseif now - AuctionatorReplicateTime() <= 2 then replicateBy = "Auctionator"
            elseif now - BlackthornesReplicateTime() <= 2 then replicateBy = "Blackthornes"
            else replicateBy = "another addon" end
        end)
    end
end

local function ReadReplicate()
    if marketBusy or not replicatePending then return end
    local AH = C_AuctionHouse
    local n = AH and AH.GetNumReplicateItems and AH.GetNumReplicateItems() or 0
    if n == 0 then   -- keep waiting for the real data
        if scanRequested then print("CraftAdvisor: the server answered the full-scan request with an empty list.") end
        return
    end
    replicatePending = false
    marketBusy = true
    marketProgress = 0
    scanRequested = false
    print(string.format("|cff33ff99CraftAdvisor|r reading %d auction listings (full scan asked for by %s)...", n, replicateBy or "?"))
    local acc, idx, startedAt = {}, 0, time()
    local ticker
    ticker = C_Timer.NewTicker(0, function()
        if not ahOpen then
            ticker:Cancel(); marketBusy = false
            print("|cffff4444CraftAdvisor|r AH closed during market scan - not saved. Keep the AH open until it finishes.")
            return
        end
        local last = math.min(idx + 1000, n) - 1
        for i = idx, last do
            -- name, texture, count, quality, usable, level, levelType, minBid, minIncrement,
            -- buyout, bid, highBidder, bidderFullName, owner, ownerFullName, saleStatus, itemID, hasAllInfo
            local name, _, count, _, _, _, _, _, _, buyout, _, _, _, owner, _, _, itemID = AH.GetReplicateItemInfo(i)
            if itemID and buyout and buyout > 0 and count and count > 0 then
                local a = acc[itemID]
                if not a then a = { p = {}, s = {} }; acc[itemID] = a end
                local unit = buyout / count
                table.insert(a.p, { unit, count })
                if owner and owner ~= "" then
                    local s = a.s[owner]
                    if not s then s = { q = 0, n = 0, v = 0, min = unit }; a.s[owner] = s end
                    s.q, s.n, s.v = s.q + count, s.n + 1, s.v + buyout
                    if unit < s.min then s.min = unit end
                end
                if name and not a.name then a.name = name end
            end
        end
        idx = last + 1
        marketProgress = idx / n
        if idx >= n then
            ticker:Cancel()
            FinishMarket(acc, n, startedAt)
        end
    end)
end

-- The server allows one full scan per 15 min, counted from the REQUEST (like Auctionator does), and
-- a request made too early may itself restart that timer. So count from the newest of: our last
-- request, our last finished scan, and Auctionator's last full-scan request.
local SCAN_LIMIT, SCAN_WAIT = 15 * 60, 120
local function LastScanRequest()
    local m = CraftAdvisorDB.market or {}
    -- the limit is per player, whichever addon asked: other addons' requests count too
    return math.max(tonumber(m.lastRequest) or 0, (m.latest and tonumber(m.latest.time)) or 0,
        AuctionatorReplicateTime(), BlackthornesReplicateTime())
end

local function RequestMarketScan()
    if not ahOpen then return print("CraftAdvisor: open the auction house first") end
    if marketBusy then return print("CraftAdvisor: market scan already running") end
    if not (C_AuctionHouse and C_AuctionHouse.ReplicateItems) then
        return print("CraftAdvisor: this client has no full-scan API")
    end
    local left = SCAN_LIMIT - (time() - LastScanRequest())
    if left > 0 then
        print(string.format("CraftAdvisor: the last full-scan request was under 15 min ago - the server will likely send nothing. Next try in %d:%02d.", math.floor(left / 60), left % 60))
    end
    local m = Market()
    m.lastRequest = time()
    scanRequested = true
    scanRequestedAt = time()
    C_AuctionHouse.ReplicateItems()
    print("|cff33ff99CraftAdvisor|r full AH scan requested - keep the AH open (usually under a minute)...")
    C_Timer.After(SCAN_WAIT, function()
        if scanRequested and not marketBusy then
            scanRequested = false
            print("|cffff4444CraftAdvisor|r no scan data from the server in 2 min (15-min limit?). If it still arrives while the AH is open, it is read anyway. Next try after 15 min.")
        end
    end)
end

---------------------------------------------------------------------------
-- Refresh my items: LIVE listings of the items that matter to this account
-- (own auctions + outputs and reagents of every scanned character's recipes).
-- One click = one pass over that list with ordinary per-item AH searches
-- (C_AuctionHouse.SendSearchQuery, as Auctionator's shopping list does): no 15-min
-- limit, only the normal AH throttle. It never repeats by itself; clicking again stops it.
-- Saved per item in market.live.items[id] with its own time t; analyze.ps1 uses an
-- item's live entry instead of the snapshot when it is newer.
-- (A full scan is a snapshot the server refreshes rarely; this is the price right now.)
---------------------------------------------------------------------------
local LIVE_KEEP = 3 * 86400   -- live entries older than this are dropped at the next refresh
local LIVE_TIMEOUT = 6        -- seconds to wait for one item's results
local LIVE_WAIT = 15          -- seconds to wait for an item's key info before skipping it
local LIVE_TRIES = 3          -- searches per item when the server answers with an empty, not-final result
local LIVE_PAGES = 4          -- extra result pages requested for deep markets
-- The AH request channel is shared with the player and other addons, and going over it puts the whole
-- AH into "doing that too fast" (blocks the player's own posts). IsThrottledMessageSystemReady only says
-- "one may go now", so we also keep our own gap and back off after a dropped message.
local LIVE_SPACING = 1.5      -- seconds between two of our requests
local LIVE_BACKOFF = 10       -- pause after the client reports a dropped (throttled) message
local live = { busy = false, queue = {}, seen = {}, idx = 0, done = 0, none = 0, failed = 0, token = 0,
               lastSend = 0, backoffUntil = 0, state = "" }

local function LiveData()
    local m = Market()
    m.live = m.live or {}
    m.live.items = m.live.items or {}
    return m.live
end

local function LiveAdd(id)
    id = tonumber(id)
    if not id or live.seen[id] then return end
    local it = CraftAdvisorDB.items and CraftAdvisorDB.items[id]
    if it and it.vendorBuy then return end            -- a merchant sells it: the AH price doesn't decide anything
    if select(14, GetItemInfo(id)) == 1 then return end -- bind on pickup: never on the AH
    live.seen[id] = true
    table.insert(live.queue, id)
end

local function LiveFillQueue()
    for _, o in pairs(owned) do LiveAdd(o.id) end   -- own auctions first
    for _, c in pairs(CraftAdvisorDB.chars or {}) do
        for _, p in pairs(c.professions or {}) do
            for _, r in ipairs(p.recipes or {}) do
                LiveAdd(r.output)
                for _, rg in ipairs(r.reagents or {}) do LiveAdd(rg.id) end
            end
        end
    end
end

local function LiveProgress()   -- finished items, plus half an item once its search is out
    local n = #live.queue
    local cur = (live.cur and live.cur.sent) and 0.5 or 0
    return n > 0 and math.min(1, (live.done + live.none + live.failed + cur) / n) or 0
end

local function LiveEnd(msg)
    live.busy, live.cur = false, nil
    live.token = live.token + 1
    local got = live.done + live.none
    if got > 0 then LiveData().time = time() end
    print(string.format("|cff33ff99CraftAdvisor|r %s: %d item(s) refreshed (%d listed, %d not on the AH now)%s.", msg, got,
        live.done, live.none, (live.failed > 0 and string.format(", %d no answer", live.failed) or "") ..
        ((live.drops or 0) > 0 and string.format(", AH said 'too fast' %d time(s)", live.drops) or "")))
    if got > 0 then StaticPopup_Show("CRAFTADVISOR_SAVE") end
end

local LiveNext
local function LiveItemDone(result)   -- result: "done" | "none" | "failed"
    live[result] = live[result] + 1
    live.cur = nil
    live.token = live.token + 1
    C_Timer.After(0, LiveNext)
end

local function LiveSave(c, rows, total, partial)
    local e
    if #rows == 0 then
        e = { t = time(), none = true }
    else
        local owners, s = {}, 0
        for _, r in ipairs(rows) do
            for _, name in ipairs(r[3] or {}) do if not owners[name] then owners[name] = true; s = s + 1 end end
            if r[4] and r[4] > s then s = r[4] end   -- a commodity price row lists only some of its owners
        end
        e = PriceStats(rows)
        e.t, e.n, e.s = time(), #rows, s
        if total and total > e.q then e.q = total end   -- server total, when not every page was loaded
        e.partial = partial or nil
    end
    e.name = GetItemInfo(c.id)
    LiveData().items[c.id] = e
    LiveItemDone(e.none and "none" or "done")
end

local LiveSend, LiveSafe, LiveError

-- run send() once our own gap, a back-off and the client throttle all allow it; live.state says what we wait for
local function LiveGate(c, send)
    local token = live.token
    local function try()
        if not (live.busy and live.token == token and live.cur == c) then return end
        if not ahOpen then return LiveEnd("AH closed - stopped") end
        local now, AH = GetTime(), C_AuctionHouse
        if now < live.backoffUntil then
            live.state = string.format("AH said 'too fast' - pause %ds", math.ceil(live.backoffUntil - now))
        elseif now - live.lastSend < LIVE_SPACING then
            live.state = "pacing"
        elseif AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then
            live.state = "AH busy (other requests)"
        else
            live.lastSend = now
            local ok, err = pcall(send)
            if not ok then LiveError(err) end
            return
        end
        C_Timer.After(0.2, try)
    end
    try()
end

local function LiveWaitTimeout(c)
    local token = live.token
    C_Timer.After(LIVE_TIMEOUT, function()
        if not (live.busy and live.token == token and live.cur == c) then return end
        if c.pages > 0 then   -- an extra page never came: keep the pages already loaded
            c.noMore = true
            LiveSafe(c.isCommodity, c.isCommodity and c.id or c.key)
        else
            LiveItemDone("failed")
        end
    end)
end

-- the server sometimes answers a search with an empty, not-final result: search again (as Auctionator does)
local function LiveRetry(c)
    c.tries = c.tries + 1
    if c.tries >= LIVE_TRIES then return LiveItemDone("failed") end
    live.token = live.token + 1
    c.started = GetTime()
    LiveSend()
end

local function LiveOnResults(isCommodity, ref)
    local c = live.cur
    if not (live.busy and c and c.sent) then return end
    local AH = C_AuctionHouse
    local id = isCommodity and ref or (type(ref) == "table" and ref.itemID)
    if id ~= c.id then return end   -- another addon's or the AH window's search
    c.isCommodity = isCommodity
    local key = c.key
    local has = AH.HasSearchResults(key)
    local full, n, total
    if isCommodity then
        full = AH.HasFullCommoditySearchResults(id)
        n = AH.GetNumCommoditySearchResults(id) or 0
        total = AH.GetCommoditySearchResultsQuantity(id) or 0
    else
        full = AH.HasFullItemSearchResults(key)
        n = AH.GetNumItemSearchResults(key) or 0
        total = AH.GetItemSearchResultsQuantity(key) or 0
    end
    if not has or (not full and n == 0) then return LiveRetry(c) end
    if not full and c.pages < LIVE_PAGES and not c.noMore then   -- deep market: load more pages, the cheap ones come first
        local more = isCommodity and AH.RequestMoreCommoditySearchResults or AH.RequestMoreItemSearchResults
        if more then
            c.pages = c.pages + 1
            live.token = live.token + 1
            LiveGate(c, function()
                live.state = "loading more results"
                LiveWaitTimeout(c)
                more(isCommodity and id or key)
            end)
            return
        end
    end
    local rows = {}
    for i = 1, n do
        if isCommodity then
            local r = AH.GetCommoditySearchResultInfo(id, i)
            if r and r.unitPrice and (r.quantity or 0) > 0 then
                table.insert(rows, { r.unitPrice, r.quantity, r.owners, r.totalNumberOfOwners })
            end
        else
            -- non-commodity: buyoutAmount is PER UNIT, also when a row holds several (checked against the
            -- full scan in 1.4.2: dividing by quantity gave quivers at 1c instead of ~80c)
            local r = AH.GetItemSearchResultInfo(key, i)
            if r and r.buyoutAmount and r.buyoutAmount > 0 and (r.quantity or 0) > 0 then
                table.insert(rows, { r.buyoutAmount, r.quantity, r.owners, r.totalNumberOfOwners })
            end
        end
    end
    LiveSave(c, rows, total, not full)
end

LiveSafe = function(isCommodity, ref)   -- search result events: show an error once instead of hiding it
    local ok, err = pcall(LiveOnResults, isCommodity, ref)
    if not ok then LiveError(err) end
end

local LiveSendRaw
-- every step of a refresh runs from timers/events, where a Lua error would vanish silently
-- (script errors are hidden by default): show it once and skip the item instead of hanging
LiveError = function(err)
    if not live.errShown then live.errShown = true; print("|cffff4444CraftAdvisor refresh error:|r " .. tostring(err)) end
    if live.busy and live.cur then LiveItemDone("failed") end
end
LiveSend = function()
    local ok, err = pcall(LiveSendRaw)
    if not ok then LiveError(err) end
end

LiveSendRaw = function()
    local c = live.cur
    if not (live.busy and c) then return end
    if not ahOpen then return LiveEnd("AH closed - stopped") end
    local AH = C_AuctionHouse
    -- the server ignores searches for an item whose key info isn't cached yet (see Auctionator's SearchScan);
    -- asking for it starts the loading
    if not AH.GetItemKeyInfo(c.key) then
        if GetTime() - c.started > LIVE_WAIT then return LiveItemDone("failed") end
        live.state = "loading item info"
        local token = live.token
        C_Timer.After(0.2, function() if live.token == token then LiveSend() end end)
        return
    end
    -- cheapest first for commodities and gear alike (as Blackthornes does). Not GetItemCommodityStatus:
    -- on this client it takes an ItemLocation (an item in the bags) and raises for an item ID.
    local order = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0
    LiveGate(c, function()
        c.sent = true
        live.state = "waiting for the answer"
        LiveWaitTimeout(c)
        AH.SendSearchQuery(c.key, { { sortOrder = order, reverseSort = false } }, false)
    end)
end

-- the client dropped a throttled AH message (ours or anyone's): pause, then search the current item again
local function LiveOnDropped()
    if not live.busy then return end
    live.backoffUntil = GetTime() + LIVE_BACKOFF
    live.drops = (live.drops or 0) + 1
    local c = live.cur
    if c and c.sent then LiveRetry(c) end
end

LiveNext = function()
    if not live.busy then return end
    if not ahOpen then return LiveEnd("AH closed - stopped") end
    live.idx = live.idx + 1
    local id = live.queue[live.idx]
    if not id then return LiveEnd("my items refreshed") end
    live.cur = { id = id, key = C_AuctionHouse.MakeItemKey(id), started = GetTime(), tries = 0, pages = 0 }
    LiveSend()
end

local function RefreshMyItems()
    if live.busy then return LiveEnd("stopped") end   -- the button doubles as Stop
    if not ahOpen then return print("CraftAdvisor: open the auction house first") end
    if marketBusy then return print("CraftAdvisor: wait until the market scan is read") end
    local AH = C_AuctionHouse
    if not (AH and AH.SendSearchQuery and AH.MakeItemKey and AH.GetItemKeyInfo) then
        return print("CraftAdvisor: this client has no item search API")
    end
    live.queue, live.seen = {}, {}
    LiveFillQueue()
    if #live.queue == 0 then return print("CraftAdvisor: no items to refresh yet - press Scan professions first.") end
    local d = LiveData()
    for id, e in pairs(d.items) do if time() - (tonumber(e.t) or 0) > LIVE_KEEP then d.items[id] = nil end end
    live.idx, live.done, live.none, live.failed, live.errShown, live.drops = 0, 0, 0, 0, nil, 0
    live.state = "starting"
    live.busy = true
    -- own auctions join the list when the server answers (ReadOwned -> LiveAdd)
    if AH.QueryOwnedAuctions then pcall(AH.QueryOwnedAuctions, {}); live.lastSend = GetTime() end
    print(string.format("|cff33ff99CraftAdvisor|r refreshing %d item(s) - keep the AH open (about %d s)...", #live.queue,
        math.ceil(#live.queue * (LIVE_SPACING + 0.3))))
    LiveNext()
end

---------------------------------------------------------------------------
-- /ca update: open every profession window in turn, scan it, close it,
-- then offer a reload so the game writes the data to disk.
-- (Bank and auction house need their NPC, so those can't be opened from here.)
---------------------------------------------------------------------------
local updating = false
local profIndex, profTotal = 0, 0 -- progress of /ca update

local function ProfessionLines()
    local lines = {}
    if not (GetProfessions and GetProfessionInfo) then return lines end
    local idx = { GetProfessions() }
    for i = 1, 6 do
        if idx[i] then
            local name, _, _, _, _, _, line = GetProfessionInfo(idx[i])
            if line and line ~= 356 then -- 356 = Fishing, no recipe window
                table.insert(lines, { line = line, name = name })
            end
        end
    end
    return lines
end

StaticPopupDialogs["CRAFTADVISOR_SAVE"] = {
    text = "CraftAdvisor: data updated.\nReload the UI to write it to disk?",
    button1 = "Reload", button2 = CANCEL or "Cancel",
    OnAccept = function() ReloadUI() end,
    timeout = 0, whileDead = true, hideOnEscape = true,
}

local function FinishUpdate(scanned)
    updating = false
    pcall(ScanInventory)
    pcall(RefreshPrices)
    print(string.format("|cff33ff99CraftAdvisor|r update done: %d profession(s) scanned.", scanned))
    print("Bank / AH prices: open the bank and do an Auctionator scan yourself if they are stale.")
    StaticPopup_Show("CRAFTADVISOR_SAVE")
end

local function UpdateAll()
    local T = C_TradeSkillUI
    if updating then return print("CraftAdvisor: update already running") end
    if InCombatLockdown() then return print("CraftAdvisor: not in combat") end
    if not (T and T.OpenTradeSkill) then
        return print("CraftAdvisor: this client can't open professions from an addon - open them by hand")
    end
    local queue = ProfessionLines()
    if #queue == 0 then FinishUpdate(0) return end
    updating = true
    local scanned, i = 0, 0

    local function Next()
        i = i + 1
        profIndex, profTotal = math.min(i, #queue), #queue
        local p = queue[i]
        if not p then
            if T.CloseTradeSkill then pcall(T.CloseTradeSkill) end
            return FinishUpdate(scanned)
        end
        if not pcall(T.OpenTradeSkill, p.line) then return Next() end
        local tries = 0
        local function Wait()
            tries = tries + 1
            local base = T.GetBaseProfessionInfo and T.GetBaseProfessionInfo()
            local ready = base and (base.professionID == p.line or base.professionName == p.name)
                and #(T.GetAllRecipeIDs() or {}) > 0
            if ready then
                local ok, res = pcall(ScanModern)
                if ok and res then scanned = scanned + 1 end
            end
            if ready or tries >= 16 then -- ~4 s max per profession (gathering ones have no recipes)
                if T.CloseTradeSkill then pcall(T.CloseTradeSkill) end
                C_Timer.After(0.3, Next)
            else
                C_Timer.After(0.25, Wait)
            end
        end
        C_Timer.After(0.25, Wait)
    end
    print("|cff33ff99CraftAdvisor|r updating " .. #queue .. " profession(s)...")
    Next()
end

---------------------------------------------------------------------------
-- Scan buttons state (they live in the CraftAdvisor window, not on the AH frame)
---------------------------------------------------------------------------
local function MarketCooldown()
    local left = SCAN_LIMIT - (time() - LastScanRequest())
    return left > 0 and left or 0
end

-- scan / professions / refresh buttons + progress bar of the CraftAdvisor window
local function RefreshScanButtons(w)
    local scan, prof, bar, liveBtn = w.scan, w.prof, w.bar, w.live
    if live.busy then
        liveBtn:SetText(string.format("Stop (%d/%d)", live.done + live.none + live.failed, #live.queue)); liveBtn:Enable()
    else
        liveBtn:SetText("Refresh my items")
        if ahOpen and not marketBusy then liveBtn:Enable() else liveBtn:Disable() end
    end
    if live.busy then
        local n = live.done + live.none + live.failed
        bar:SetStatusBarColor(0.7, 0.4, 1); bar:SetValue(LiveProgress()); bar:Show()
        bar.text:SetText(string.format("My items %d/%d: %s", math.min(n + 1, #live.queue), #live.queue, live.state or ""))
    elseif marketBusy then
        scan:SetText(string.format("Reading AH %d%%", math.floor(marketProgress * 100))); scan:Disable()
        bar:SetStatusBarColor(0.2, 0.8, 0.3); bar:SetValue(marketProgress); bar:Show()
        bar.text:SetText(string.format("Reading full scan (by %s): %d%%", replicateBy or "?", math.floor(marketProgress * 100)))
    elseif scanRequested then
        -- the server gives no progress while preparing the snapshot: show elapsed time
        -- and a bar that creeps toward SCAN_WAIT (the timeout)
        local waited = time() - scanRequestedAt
        scan:SetText(string.format("Waiting for server %ds", waited)); scan:Disable()
        bar:SetStatusBarColor(0.9, 0.7, 0.1); bar:SetValue(math.min(waited / SCAN_WAIT, 1)); bar:Show()
        bar.text:SetText(string.format("Full scan: waiting for the server %ds", waited))
    elseif updating then
        bar:SetStatusBarColor(0.3, 0.6, 1); bar:SetValue(profTotal > 0 and (profIndex - 1) / profTotal or 0); bar:Show()
        bar.text:SetText(string.format("Professions %d/%d", profIndex, profTotal))
    else
        bar:Hide()
    end
    if not (marketBusy or scanRequested) then
        local cd = MarketCooldown()
        if cd > 0 then
            scan:SetText(string.format("Scan market (%d:%02d)", math.floor(cd / 60), cd % 60))
        else
            scan:SetText("Scan market")
        end
        if ahOpen then scan:Enable() else scan:Disable() end -- at the AH still clickable during the cooldown: Auctionator's scan may have reset the server timer differently
    end
    if updating then prof:SetText(string.format("Professions %d/%d", profIndex, profTotal)); prof:Disable() else prof:SetText("Scan professions"); prof:Enable() end
end

-- text may be a function, so the tooltip shows current settings
local function Tooltip(btn, title, text)
    btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine(title)
        GameTooltip:AddLine(type(text) == "function" and text() or text, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local SCAN_TIP = function()
    return "Full snapshot of the auction house for Claude's analysis (depth, prices, sellers).\n" ..
        "Server allows one per 15 min. Auctionator's Full Scan is captured too, but only in its replicate mode\n" ..
        "(Auctionator options > Advanced > 'Use alternate slower scan mode').\n" ..
        "Other addons' full scans (e.g. Blackthornes 'Auto Scan' on every AH visit) are read too and use the same 15-min limit.\n" ..
        "Seller names: " .. (TrackSellers() and "saved" or "not saved") .. " (CraftAdvisor window: minimap icon or /ca).\n" ..
        "Keep the AH open until it finishes, then press Reload."
end
local PROF_TIP = "Opens each profession window for a moment, reads recipes and bags, then offers Reload."
local LIVE_TIP = "Live prices right now for your items only: your auctions plus the products and reagents of your recipes " ..
    "(items sold by merchants are skipped). One search per item, about 2 s each; no 15-min limit.\n" ..
    "Use it right before crafting or posting, then Reload so Claude sees it. Click again to stop.\nOnly at the auction house."

local function SaveAndReload()
    pcall(ScanInventory)
    pcall(ScanLocation)
    pcall(RefreshPrices)
    ReloadUI()
end

local function ProgressBar(parent)
    local bar = CreateFrame("StatusBar", nil, parent)
    bar:SetHeight(14)
    bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    bar:SetMinMaxValues(0, 1)
    local bg = bar:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.6)
    bar.text = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bar.text:SetPoint("CENTER", 0, 0)
    bar:Hide()
    return bar
end


---------------------------------------------------------------------------
-- CraftAdvisor window (minimap icon or /ca): actions, status, settings
---------------------------------------------------------------------------
local win

local function AgoText(t)
    if not t then return "never" end
    local m = math.floor((time() - t) / 60)
    if m < 60 then return m .. " min ago" end
    if m < 2880 then return string.format("%dh%02d ago", math.floor(m / 60), m % 60) end
    return math.floor(m / 1440) .. " days ago"
end

local function StatusLines()
    local lines = {}
    table.insert(lines, "v" .. tostring(CraftAdvisorDB.addonVersion) .. "   " ..
        (HasAuctionator() and "|cff33ff99Auctionator OK|r" or "|cffff4444Auctionator not found|r"))
    local profs = {}
    for name, p in pairs(Char().professions or {}) do
        table.insert(profs, string.format("%s %s/%s", name, p.rank or "?", p.maxRank or "?"))
    end
    table.insert(lines, "Professions: " .. (#profs > 0 and table.concat(profs, ", ") or "none scanned yet"))
    table.insert(lines, "Bags: scanned " .. AgoText(Char().bagsScanned))
    local m = CraftAdvisorDB.market and CraftAdvisorDB.market.latest
    table.insert(lines, "Market scan: " .. (m and string.format("%s, %d items%s", AgoText(m.time), m.itemCount or 0, (m.by and m.by ~= "CraftAdvisor") and (" (by " .. m.by .. ")") or "") or "none yet") ..
        string.format("  (%d/%d kept)", ScansHeld(), ScansToKeep()))
    local lv = CraftAdvisorDB.market and CraftAdvisorDB.market.live
    local nLive = 0
    for _ in pairs(lv and lv.items or {}) do nLive = nLive + 1 end
    table.insert(lines, "My items refresh: " .. (lv and lv.time and string.format("%s, %d items", AgoText(lv.time), nLive) or "never"))
    table.insert(lines, string.format("Logged: %d auction mails, %d AH actions", #(CraftAdvisorDB.mySales or {}), #(CraftAdvisorDB.ahLog or {})))
    return table.concat(lines, "\n")
end

local function RefreshWindow()
    if not (win and win:IsShown()) then return end
    RefreshScanButtons(win)
    win.status:SetText(StatusLines())
    win.sellers:SetChecked(TrackSellers())
    win.keepText:SetText(tostring(ScansToKeep()))
    if ScansToKeep() <= 1 then win.keepMinus:Disable() else win.keepMinus:Enable() end
    if ScansToKeep() >= MAX_SCANS then win.keepPlus:Disable() else win.keepPlus:Enable() end
end

local function Button(parent, text, width, onClick, tipTitle, tip)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 22)
    b:SetText(text)
    b:SetScript("OnClick", function() onClick(); RefreshWindow() end)
    if tipTitle then Tooltip(b, tipTitle, tip) end
    return b
end

local function CreateWindow()
    local ok, w = pcall(CreateFrame, "Frame", "CraftAdvisorFrame", UIParent, "BasicFrameTemplateWithInset")
    if not ok then   -- fallback: plain dark panel with a close button
        w = CreateFrame("Frame", "CraftAdvisorFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
        if w.SetBackdrop then
            w:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background", edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
                tile = true, tileSize = 32, edgeSize = 24, insets = { left = 6, right = 6, top = 6, bottom = 6 } })
        end
        local close = CreateFrame("Button", nil, w, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", -2, -2)
    end
    w:SetSize(340, 394)
    w:SetPoint("CENTER")
    w:SetFrameStrata("DIALOG")
    w:SetClampedToScreen(true)
    w:SetMovable(true)
    w:EnableMouse(true)
    w:RegisterForDrag("LeftButton")
    w:SetScript("OnDragStart", w.StartMoving)
    w:SetScript("OnDragStop", w.StopMovingOrSizing)
    table.insert(UISpecialFrames, "CraftAdvisorFrame")   -- Esc closes it
    w:Hide()

    local title = w:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -6)
    title:SetText("CraftAdvisor")

    -- actions
    w.prof = Button(w, "Scan professions", 150, UpdateAll, "Scan professions", PROF_TIP)
    w.prof:SetPoint("TOPLEFT", 16, -34)
    w.scan = Button(w, "Scan market", 150, RequestMarketScan, "Scan market", function() return SCAN_TIP() .. "\nOnly at the auction house." end)
    w.scan:SetPoint("LEFT", w.prof, "RIGHT", 8, 0)
    w.live = Button(w, "Refresh my items", 150, RefreshMyItems, "Refresh my items", LIVE_TIP)
    w.live:SetPoint("TOPLEFT", w.prof, "BOTTOMLEFT", 0, -6)
    local top = Button(w, "Top recipes", 150, function() TopReport(10) end, "Top recipes",
        "Prints the 10 most profitable recipes you know into chat (Auctionator prices).")
    top:SetPoint("LEFT", w.live, "RIGHT", 8, 0)
    local save = Button(w, "Save + Reload", 308, SaveAndReload, "Save + Reload",
        "Writes everything to disk (the game does it only on Reload / logout), so Claude sees fresh data.")
    save:SetPoint("TOPLEFT", w.live, "BOTTOMLEFT", 0, -6)
    w.bar = ProgressBar(w)
    w.bar:SetPoint("TOPLEFT", save, "BOTTOMLEFT", 2, -6)
    w.bar:SetPoint("RIGHT", save, "RIGHT", -2, 0)

    -- status
    local hdr = w:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    hdr:SetPoint("TOPLEFT", save, "BOTTOMLEFT", 0, -30)
    hdr:SetText("Status")
    w.status = w:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    w.status:SetPoint("TOPLEFT", hdr, "BOTTOMLEFT", 0, -4)
    w.status:SetWidth(308)
    w.status:SetJustifyH("LEFT")
    w.status:SetSpacing(2)

    -- settings
    local shdr = w:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    shdr:SetPoint("TOPLEFT", hdr, "BOTTOMLEFT", 0, -120)
    shdr:SetText("Settings")
    local cb = CreateFrame("CheckButton", nil, w, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    cb:SetPoint("TOPLEFT", shdr, "BOTTOMLEFT", -4, -2)
    local cbText = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    cbText:SetPoint("LEFT", cb, "RIGHT", 2, 0)
    cbText:SetText("Save seller names in market scans")
    cb:SetScript("OnClick", function(self) Settings().trackSellers = self:GetChecked() and true or false; RefreshWindow() end)
    Tooltip(cb, "Save seller names", "Who sells what, for Claude's seller analysis. Applies to the next market scan; makes the saved file about twice as big.")
    w.sellers = cb

    local keepLbl = w:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    keepLbl:SetPoint("TOPLEFT", cb, "BOTTOMLEFT", 4, -8)
    keepLbl:SetText("Market scans kept until Reload:")
    w.keepMinus = CreateFrame("Button", nil, w, "UIPanelButtonTemplate")
    w.keepMinus:SetSize(22, 20)
    w.keepMinus:SetPoint("LEFT", keepLbl, "RIGHT", 8, 0)
    w.keepMinus:SetText("-")
    w.keepText = w:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    w.keepText:SetPoint("LEFT", w.keepMinus, "RIGHT", 8, 0)
    w.keepPlus = CreateFrame("Button", nil, w, "UIPanelButtonTemplate")
    w.keepPlus:SetSize(22, 20)
    w.keepPlus:SetPoint("LEFT", w.keepText, "RIGHT", 8, 0)
    w.keepPlus:SetText("+")
    w.keepMinus:SetScript("OnClick", function() Settings().scansToKeep = ScansToKeep() - 1; RefreshWindow() end)
    w.keepPlus:SetScript("OnClick", function() Settings().scansToKeep = ScansToKeep() + 1; RefreshWindow() end)
    local keepTip = "How many market scans the addon holds in its saved file. After a Reload the skill's scripts copy every scan " ..
        "into its own file, so 1 is enough if you Reload after each scan; more protects scans made without a Reload. " ..
        "Each scan adds about 2 MB (4 MB with seller names)."
    Tooltip(w.keepMinus, "Market scans kept", keepTip)
    Tooltip(w.keepPlus, "Market scans kept", keepTip)
    local note = w:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    note:SetPoint("TOPLEFT", keepLbl, "BOTTOMLEFT", 0, -10)
    note:SetWidth(308)
    note:SetJustifyH("LEFT")
    note:SetText("Settings are saved on Reload / logout. /ca help - chat commands.")

    local elapsed = 0
    w:SetScript("OnShow", RefreshWindow)
    w:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        if elapsed >= 0.5 then elapsed = 0; RefreshWindow() end
    end)
    return w
end

local function ToggleWindow()
    if not win then win = CreateWindow() end
    if win:IsShown() then win:Hide() else win:Show() end
end

-- minimap icon through LibDBIcon (the same round button as Questie and most other addons)
local function SetupMinimap()
    local ldb = LibStub and LibStub("LibDataBroker-1.1", true)
    local icon = LibStub and LibStub("LibDBIcon-1.0", true)
    if not (ldb and icon) or icon:IsRegistered(ADDON) then return end
    local obj = ldb:NewDataObject(ADDON, {
        type = "launcher",
        text = ADDON,
        icon = "Interface\\Icons\\INV_Misc_Coin_01",
        OnClick = function() ToggleWindow() end,
        OnTooltipShow = function(tt)
            tt:AddLine(ADDON)
            local m = CraftAdvisorDB.market and CraftAdvisorDB.market.latest
            tt:AddLine("Market scan: " .. (m and AgoText(m.time) or "none yet"), 1, 1, 1)
            tt:AddLine("Bags: " .. AgoText(Char().bagsScanned), 1, 1, 1)
            tt:AddLine("Click: open the menu. Drag: move the icon.", 0.6, 0.6, 0.6)
        end,
    })
    icon:Register(ADDON, obj, Settings().minimap)
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
-- Own AH results, read from the mailbox while it is open (no automation:
-- we only read mail headers/invoices the game already shows). Stored in
-- CraftAdvisorDB.mySales: { kind = sold|bought|expired|cancelled, item, qty, price (total
-- buyout), net, t (approx. time the mail arrived), exp (mail expiry), char }.
---------------------------------------------------------------------------
local MAIL_LIFE = 30 * 86400
local function SubjectPattern(fmt)   -- "Auction expired: %s" -> "^Auction expired: (.+)$"
    if type(fmt) ~= "string" then return nil end
    local p = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1"):gsub("%%s", "(.+)")
    return "^" .. p .. "$"
end

local function SameSale(a, b)
    return a.kind == b.kind and a.item == b.item and a.price == b.price and a.qty == b.qty
        and math.abs((a.exp or 0) - (b.exp or 0)) < 600
end

local function ScanMail()
    if not GetInboxNumItems or not GetInboxHeaderInfo then return end
    local log = CraftAdvisorDB.mySales or {}
    CraftAdvisorDB.mySales = log
    local pats = { expired = SubjectPattern(AUCTION_EXPIRED_MAIL_SUBJECT), cancelled = SubjectPattern(AUCTION_REMOVED_MAIL_SUBJECT) }
    local now, nBefore, found = time(), #log, {}
    for i = 1, (GetInboxNumItems() or 0) do
        local _, _, _, subject, money, _, daysLeft = GetInboxHeaderInfo(i)
        local e
        local ok, invType, itemName, player, bid, buyout, _, consignment, _, _, _, count = false
        if GetInboxInvoiceInfo then
            ok, invType, itemName, player, bid, buyout, _, consignment, _, _, _, count = pcall(GetInboxInvoiceInfo, i)
        end
        if ok and invType == "seller" and itemName then
            e = { kind = "sold", item = itemName, qty = count or 1, price = buyout or bid, net = money, cut = consignment }
        elseif ok and invType == "buyer" and itemName then
            e = { kind = "bought", item = itemName, qty = count or 1, price = buyout or bid }
        elseif type(subject) == "string" then
            for kind, p in pairs(pats) do
                local name = p and subject:match(p)
                if name then
                    e = { kind = kind, item = name }
                    if GetInboxItem then   -- returned item: count is the 4th value on new clients, 3rd on old ones
                        local r = { GetInboxItem(i, 1) }
                        e.qty = (#r >= 6 and r[4]) or r[3]
                    end
                    e.id = GetInboxItemLink and ItemIDFromLink(GetInboxItemLink(i, 1))
                end
            end
        end
        if e then
            e.exp = math.floor(now + (daysLeft or 0) * 86400)
            table.insert(found, e)
        end
    end
    -- add only mails not logged by an earlier scan (identical sales in one scan are all kept)
    local added = 0
    for k, e in ipairs(found) do
        local inScan, inLog = 0, 0
        for j = 1, k do if SameSale(found[j], e) then inScan = inScan + 1 end end
        for j = math.max(1, nBefore - 500), nBefore do if SameSale(log[j], e) then inLog = inLog + 1 end end
        if inScan > inLog then
            e.t = e.exp - MAIL_LIFE; e.char = charKey
            table.insert(log, e); added = added + 1
        end
    end
    while #log > 3000 do table.remove(log, 1) end
    if added > 0 then
        print(string.format("|cff33ff99CraftAdvisor|r logged %d new auction mail(s) (sales/expired); /reload or logout saves them", added))
    end
end

local function SafeScanMail() pcall(ScanMail) end
local function SafeScanLocation() pcall(ScanLocation) end   -- one function value, so Soon() can coalesce events

---------------------------------------------------------------------------
-- Own AH actions, logged live. Passive post-hooks (hooksecurefunc) on calls the USER makes:
-- nothing here calls the AH or the mailbox by itself.
-- CraftAdvisorDB.ahLog = { { t, char, kind, id?, item?, qty?, unit?, price? (total copper),
--   bid?, deposit?, duration?, auction?, ok? (server confirmed), from?, subject? } }
-- kind: posted | cancelled | bought (commodity, exact) | buyout (gear buyout/bid) | mailMoney | mailItem
---------------------------------------------------------------------------
local function AhLog(e)
    CraftAdvisorDB.ahLog = CraftAdvisorDB.ahLog or {}
    local log = CraftAdvisorDB.ahLog
    e.t = e.t or time(); e.char = charKey
    table.insert(log, e)
    while #log > 5000 do table.remove(log, 1) end
    return e
end

local function NameFromLink(link) return type(link) == "string" and link:match("%[(.-)%]") or nil end

local function LocInfo(loc)   -- ItemLocation -> itemID, name
    if not (C_Item and loc) then return nil, nil end
    local okI, id = pcall(C_Item.GetItemID, loc)
    local okL, link = pcall(C_Item.GetItemLink, loc)
    return okI and id or nil, okL and NameFromLink(link) or nil
end

local lastPosts = {}   -- recent "posted" entries still waiting for their auctionID
local function ReadOwned()
    if not (C_AuctionHouse and C_AuctionHouse.GetNumOwnedAuctions) then return end
    for i = 1, (C_AuctionHouse.GetNumOwnedAuctions() or 0) do
        local a = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if a and a.auctionID then
            local o = { id = a.itemKey and a.itemKey.itemID, item = NameFromLink(a.itemLink), qty = a.quantity, buyout = a.buyoutAmount, bid = a.bidAmount }
            owned[a.auctionID] = o
            if live.busy then LiveAdd(o.id) end   -- Refresh my items: own auctions join the running pass
            for _, p in ipairs(lastPosts) do   -- fill a post whose item we couldn't read at post time
                if p.auction == a.auctionID then p.id = p.id or o.id; p.item = p.item or o.item end
            end
        end
    end
end

local pendingCancel, pendingBuy, quote = {}, nil, nil
local hooked = false
-- post-hook that can never raise a Lua error at the user (the original call has already run)
local function HookSafe(a, b, c)
    if c then hooksecurefunc(a, b, function(...) pcall(c, ...) end)
    else hooksecurefunc(a, function(...) pcall(b, ...) end) end
end
local function HookActions()
    if hooked then return end
    hooked = true
    if C_AuctionHouse then
        if C_AuctionHouse.PostItem then
            HookSafe(C_AuctionHouse, "PostItem", function(loc, duration, qty, bid, buyout)
                local id, name = LocInfo(loc)
                local okD, dep = pcall(C_AuctionHouse.CalculateItemDeposit, loc, duration, qty)
                local e = AhLog({ kind = "posted", id = id, item = name, qty = qty, unit = buyout, price = buyout and qty and buyout * qty,
                    bid = bid, duration = duration, deposit = okD and dep or nil })
                table.insert(lastPosts, e); if #lastPosts > 20 then table.remove(lastPosts, 1) end
            end)
        end
        if C_AuctionHouse.PostCommodity then
            HookSafe(C_AuctionHouse, "PostCommodity", function(loc, duration, qty, unitPrice)
                local id, name = LocInfo(loc)
                local okD, dep = pcall(C_AuctionHouse.CalculateCommodityDeposit, id, duration, qty)
                local e = AhLog({ kind = "posted", id = id, item = name, qty = qty, unit = unitPrice, price = unitPrice and qty and unitPrice * qty,
                    duration = duration, deposit = okD and dep or nil })
                table.insert(lastPosts, e); if #lastPosts > 20 then table.remove(lastPosts, 1) end
            end)
        end
        if C_AuctionHouse.CancelAuction then
            HookSafe(C_AuctionHouse, "CancelAuction", function(auctionID)
                local o = owned[auctionID] or {}
                pendingCancel[auctionID] = AhLog({ kind = "cancelled", auction = auctionID, id = o.id, item = o.item, qty = o.qty,
                    unit = o.buyout, price = o.buyout and o.qty and o.buyout * o.qty })
            end)
        end
        if C_AuctionHouse.ConfirmCommoditiesPurchase then
            HookSafe(C_AuctionHouse, "ConfirmCommoditiesPurchase", function(itemID, qty)
                pendingBuy = { kind = "bought", id = itemID, qty = qty, unit = quote and quote.unit, price = quote and quote.total }
            end)
        end
        if C_AuctionHouse.PlaceBid then
            HookSafe(C_AuctionHouse, "PlaceBid", function(auctionID, amount)
                local e = { kind = "buyout", auction = auctionID, price = amount }
                if C_AuctionHouse.GetAuctionInfoByID then
                    local ok, info = pcall(C_AuctionHouse.GetAuctionInfoByID, auctionID)
                    if ok and type(info) == "table" then
                        e.id = info.itemKey and info.itemKey.itemID; e.item = NameFromLink(info.itemLink); e.qty = info.quantity
                        e.bidOnly = info.buyoutAmount and amount < info.buyoutAmount or nil
                    end
                end
                AhLog(e)
            end)
        end
    end
    -- taking gold / items out of the mailbox (any mail: AH, players, COD)
    local function MailFrom(i) local _, _, sender, subject = GetInboxHeaderInfo(i); return sender, subject end
    local function LogMoney(i)
        local _, _, sender, subject, money = GetInboxHeaderInfo(i)
        if money and money > 0 then AhLog({ kind = "mailMoney", price = money, from = sender, subject = subject }) end
    end
    local function LogItem(i, a)
        local link = GetInboxItemLink and GetInboxItemLink(i, a)
        if not link then return end
        local r = { GetInboxItem(i, a) }
        local sender, subject = MailFrom(i)
        AhLog({ kind = "mailItem", id = ItemIDFromLink(link), item = NameFromLink(link), qty = (#r >= 6 and r[4]) or r[3], from = sender, subject = subject })
    end
    if TakeInboxMoney then HookSafe("TakeInboxMoney", function(i) pcall(LogMoney, i) end) end
    if TakeInboxItem then HookSafe("TakeInboxItem", function(i, a) pcall(LogItem, i, a) end) end
    if AutoLootMailItem then
        HookSafe("AutoLootMailItem", function(i)
            pcall(LogMoney, i)
            for a = 1, (ATTACHMENTS_MAX_RECEIVE or 16) do pcall(LogItem, i, a) end
        end)
    end
end

---------------------------------------------------------------------------
local pending = {}
local function Soon(fn)
    if pending[fn] then return end
    pending[fn] = true
    C_Timer.After(0.5, function() pending[fn] = nil; fn() end)
end

f:SetScript("OnEvent", function(_, event, arg1, arg2)
    if event == "ADDON_LOADED" and arg1 == ADDON then
        CraftAdvisorDB = CraftAdvisorDB or {}
        CraftAdvisorDB.version = 1
        -- which addon build the game actually loaded (scripts compare it with the skill's .toc)
        local meta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
        CraftAdvisorDB.addonVersion = meta and meta(ADDON, "Version") or "?"
        CraftAdvisorDB.addonLoaded = time()
        Settings()
        -- before 1.3 the addon kept per-item price history in the file; the scripts keep it now
        if CraftAdvisorDB.market then CraftAdvisorDB.market.history = nil; CraftAdvisorDB.market.sellerHistory = nil end
    elseif event == "PLAYER_LOGIN" then
        local realm = GetRealmName()
        charKey = UnitName("player") .. ((realm and realm ~= "") and ("-" .. realm) or "")
        -- Forever has rulesets instead of realms, so the realm can be empty: migrate the old "Name-" key
        local old = CraftAdvisorDB.chars and CraftAdvisorDB.chars[UnitName("player") .. "-"]
        if old and old ~= CraftAdvisorDB.chars[charKey] then
            CraftAdvisorDB.chars[charKey] = old
            CraftAdvisorDB.chars[UnitName("player") .. "-"] = nil
        end
        pcall(HookActions)
        pcall(HookReplicate)
        pcall(SetupMinimap)
        Char().class = select(2, UnitClass("player"))
        Char().level = UnitLevel("player")
        ScanInventory()
        pcall(ScanLocation)
    elseif not charKey then
        return
    elseif event == "BAG_UPDATE_DELAYED" or event == "PLAYER_MONEY" then
        Soon(ScanInventory)
    elseif event == "BANKFRAME_OPENED" or event == "PLAYERBANKSLOTS_CHANGED" then
        Soon(ScanBank)
    elseif event == "TRADE_SKILL_SHOW" or event == "TRADE_SKILL_UPDATE" or event == "TRADE_SKILL_LIST_UPDATE"
        or event == "TRADE_SKILL_DATA_SOURCE_CHANGED" then
        Soon(ScanTradeSkill)
    elseif event == "CRAFT_SHOW" or event == "CRAFT_UPDATE" then
        Soon(ScanCraft)
    elseif event == "AUCTION_HOUSE_SHOW" then
        ahOpen = true
    elseif event == "AUCTION_HOUSE_CLOSED" then
        ahOpen = false
        if live.busy then LiveEnd("AH closed - stopped") end
    elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" or event == "COMMODITY_SEARCH_RESULTS_ADDED" then
        if live.busy then LiveSafe(true, arg1) end
    elseif event == "ITEM_SEARCH_RESULTS_UPDATED" or event == "ITEM_SEARCH_RESULTS_ADDED" then
        if live.busy then LiveSafe(false, arg1) end
    elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
        LiveOnDropped()
    elseif event == "OWNED_AUCTIONS_UPDATED" then
        pcall(ReadOwned)
    elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
        -- arg1 = auctionID of our newest post: attach it to the oldest post still waiting for one
        for _, p in ipairs(lastPosts) do if not p.auction then p.auction = arg1; p.ok = true; break end end
    elseif event == "AUCTION_CANCELED" then
        local e = arg1 and pendingCancel[arg1]
        if e then e.ok = true; pendingCancel[arg1] = nil end
    elseif event == "COMMODITY_PRICE_UPDATED" then
        quote = { unit = arg1, total = arg2 }
    elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
        if pendingBuy then pendingBuy.ok = true; AhLog(pendingBuy); pendingBuy = nil end
    elseif event == "COMMODITY_PURCHASE_FAILED" then
        pendingBuy = nil
    elseif event == "MAIL_SHOW" or event == "MAIL_INBOX_UPDATE" then
        Soon(SafeScanMail)
    elseif event == "REPLICATE_ITEM_LIST_UPDATE" then
        -- our scan or Auctionator's full scan; read once, shortly after the first event (see ReadReplicate)
        if replicatePending and not marketBusy then C_Timer.After(0.5, ReadReplicate) end
    elseif event == "ZONE_CHANGED_NEW_AREA" or event == "ZONE_CHANGED" or event == "ZONE_CHANGED_INDOORS"
        or event == "PLAYER_ENTERING_WORLD" then
        Soon(SafeScanLocation)
    elseif event == "PLAYER_LOGOUT" then
        pcall(ScanInventory)
        pcall(ScanLocation)
        pcall(RefreshPrices)
    end
end)

for _, e in ipairs({
    "ADDON_LOADED", "PLAYER_LOGIN", "PLAYER_LOGOUT", "BAG_UPDATE_DELAYED", "PLAYER_MONEY",
    "BANKFRAME_OPENED", "PLAYERBANKSLOTS_CHANGED",
    "TRADE_SKILL_SHOW", "TRADE_SKILL_UPDATE", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_DATA_SOURCE_CHANGED",
    "CRAFT_SHOW", "CRAFT_UPDATE",
    "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "REPLICATE_ITEM_LIST_UPDATE",
    "MAIL_SHOW", "MAIL_INBOX_UPDATE",
    "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "PLAYER_ENTERING_WORLD",
    "OWNED_AUCTIONS_UPDATED", "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_CANCELED",
    "COMMODITY_PRICE_UPDATED", "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
    "COMMODITY_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_ADDED", "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
}) do
    pcall(f.RegisterEvent, f, e) -- some events may not exist on this client
end

SLASH_CRAFTADVISOR1 = "/ca"
SLASH_CRAFTADVISOR2 = "/craftadvisor"
SlashCmdList.CRAFTADVISOR = function(msg)
    msg = (msg or ""):lower()
    if msg == "" then
        ToggleWindow()
    elseif msg == "update" or msg == "u" then
        UpdateAll()
    elseif msg == "scan" then
        RequestMarketScan()
    elseif msg == "refresh" then
        RefreshMyItems()
    elseif msg == "save" then
        SaveAndReload()
    elseif msg:match("^top") then
        TopReport(tonumber(msg:match("%d+")) or 10)
    elseif msg == "minimap" then
        local s, icon = Settings(), LibStub and LibStub("LibDBIcon-1.0", true)
        s.minimap.hide = not s.minimap.hide
        if icon then if s.minimap.hide then icon:Hide(ADDON) else icon:Show(ADDON) end end
        print("CraftAdvisor: minimap icon " .. (s.minimap.hide and "hidden (/ca minimap to show it again)" or "shown"))
    elseif msg == "status" then
        print("|cff33ff99CraftAdvisor|r")
        for line in StatusLines():gmatch("[^\n]+") do print(line) end
        pcall(ScanLocation)
        print("Location: " .. LocationText(Char().location))
        print("Seller names: " .. (TrackSellers() and "saved" or "not saved") .. ";  market scans kept: " .. ScansToKeep())
    else
        print("|cff33ff99CraftAdvisor|r /ca - open the window;  /ca status;  /ca scan - full AH scan (at the AH);  /ca refresh - live prices of your items (at the AH);  /ca update - scan all professions + save;  " ..
            "/ca top [N] - best recipes now;  /ca save - write data to disk (reload);  /ca minimap - hide/show the icon")
    end
end
