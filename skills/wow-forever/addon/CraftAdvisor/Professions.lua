-- CraftAdvisor: known recipes (modern profession window + classic trade skill / craft windows), /ca update
local _, ns = ...
local Char, ItemIDFromLink = ns.Char, ns.ItemIDFromLink

---------------------------------------------------------------------------
-- Professions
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
-- /ca update: open every profession window in turn, scan it, close it,
-- then offer a reload so the game writes the data to disk.
-- (Bank and auction house need their NPC, so those can't be opened from here.)
---------------------------------------------------------------------------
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

local function FinishUpdate(scanned)
    ns.updating = false
    pcall(ns.ScanInventory)
    pcall(ns.RefreshPrices)
    print(string.format("|cff33ff99CraftAdvisor|r update done: %d profession(s) scanned.", scanned))
    print("Bank / AH prices: open the bank and do an Auctionator scan yourself if they are stale.")
    StaticPopup_Show("CRAFTADVISOR_SAVE")
end

function ns.UpdateAll()
    local T = C_TradeSkillUI
    if ns.updating then return print("CraftAdvisor: update already running") end
    if InCombatLockdown() then return print("CraftAdvisor: not in combat") end
    if not (T and T.OpenTradeSkill) then
        return print("CraftAdvisor: this client can't open professions from an addon - open them by hand")
    end
    local queue = ProfessionLines()
    if #queue == 0 then FinishUpdate(0) return end
    ns.updating = true
    local scanned, i = 0, 0

    local function Next()
        i = i + 1
        ns.profIndex, ns.profTotal = math.min(i, #queue), #queue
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
-- Events
---------------------------------------------------------------------------
for _, e in ipairs({ "TRADE_SKILL_SHOW", "TRADE_SKILL_UPDATE", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_DATA_SOURCE_CHANGED" }) do
    ns.On(e, function() ns.Soon(ScanTradeSkill) end)
end
for _, e in ipairs({ "CRAFT_SHOW", "CRAFT_UPDATE" }) do
    ns.On(e, function() ns.Soon(ScanCraft) end)
end
