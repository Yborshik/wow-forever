-- CraftAdvisor: item prices via the Auctionator public API, and the /ca top report
local ADDON, ns = ...
local Char, Money = ns.Char, ns.Money

---------------------------------------------------------------------------
-- Prices (via Auctionator public API)
---------------------------------------------------------------------------
function ns.HasAuctionator()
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

function ns.RefreshPrices()
    local api = ns.HasAuctionator()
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

function ns.TopReport(n)
    ns.RefreshPrices()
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
                    local revenue = out.ah * made * (1 - ns.AH_CUT)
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

-- after Inventory.lua's logout handler (load order), so prices cover the final bag contents
ns.On("PLAYER_LOGOUT", function() pcall(ns.RefreshPrices) end)
