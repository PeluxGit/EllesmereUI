if EUI_CLIENT_BLOCKED then return end -- pre-12.1 client failsafe (EllesmereUI_ClientGate.lua)
-- Blocks\EquipSets.lua
-- Equipment Sets block factory.

local ADDON_NAME, ns = ...
local L = ns.L
local K = ns.BlockKit
local max, min, floor = math.max, math.min, math.floor
local format = string.format

local CES = C_EquipmentSet

local LOC_EMPTY   = EQUIPMENT_SET_EMPTY_SLOT or 0
local LOC_IGNORED = EQUIPMENT_SET_IGNORED_SLOT or 1
local LOC_MISSING = EQUIPMENT_SET_ITEM_MISSING or -1

local SLOT_MH, SLOT_OH, SLOT_RANGED = 16, 17, 18

local ILVL_SLOTS
local function IlvlSlots()
    if ILVL_SLOTS then return ILVL_SLOTS end
    ILVL_SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, SLOT_MH, SLOT_OH }
    if EllesmereUI.IS_FOREVER and _G.CharacterRangedSlot then
        ILVL_SLOTS[#ILVL_SLOTS + 1] = SLOT_RANGED
    end
    return ILVL_SLOTS
end

-- A two-hander in the main hand with nothing in the off hand counts twice.
local TWO_HAND = { INVTYPE_2HWEAPON = true, INVTYPE_RANGED = true, INVTYPE_RANGEDRIGHT = true }

local function Plain(v)
    if v == nil or (issecretvalue and issecretvalue(v)) then return nil end
    return v
end

local function ReadLocation(loc)
    if loc and loc:IsValid() and C_Item.DoesItemExist(loc) then
        return Plain(C_Item.GetCurrentItemLevel(loc)), C_Item.GetItemID(loc)
    end
end

local function ReadEquipped(slot)
    return ReadLocation(ItemLocation:CreateFromEquipmentSlot(slot))
end

local function ReadBag(bag, slot)
    return ReadLocation(ItemLocation:CreateFromBagAndSlot(bag, slot))
end

local function ReadPacked(location)
    if EquipmentManager_GetLocationData then
        local ld = EquipmentManager_GetLocationData(location)
        if not ld or ld.slot == nil then return end
        if ld.isBags then return ReadBag(ld.bag, ld.slot) end
        if ld.isPlayer then return ReadEquipped(ld.slot) end
    elseif EquipmentManager_UnpackLocation then
        local player, _, bags, voidStorage, slot, bag = EquipmentManager_UnpackLocation(location)
        if voidStorage or slot == nil then return end
        if bags then return ReadBag(bag, slot) end
        if player then return ReadEquipped(slot) end
    end
end

local function EquipLoc(itemID)
    if not itemID then return nil end
    local _, _, _, loc = C_Item.GetItemInfoInstant(itemID)
    return loc
end

local function SetItemLevel(setID)
    local locations = CES.GetItemLocations(setID)
    if not locations then return nil end
    local itemIDs = CES.GetItemIDs(setID) or {}
    local ignored = CES.GetIgnoredSlots(setID) or {}
    local slots = IlvlSlots()
    local levels, ids = {}, {}
    local partial = false
    for _, slot in ipairs(slots) do
        local loc = locations[slot]
        local lvl, id
        if ignored[slot] or loc == nil or loc == LOC_IGNORED then
            lvl, id = ReadEquipped(slot)
        elseif loc == LOC_EMPTY then
            lvl = 0
        else
            if loc ~= LOC_MISSING then lvl, id = ReadPacked(loc) end
            if not lvl then
                id = itemIDs[slot]
                lvl = id and Plain(C_Item.GetDetailedItemLevelInfo(id)) or nil
                partial = true
            end
        end
        levels[slot], ids[slot] = lvl or 0, id
    end
    local total = 0
    for _, slot in ipairs(slots) do total = total + levels[slot] end
    local count = #slots
    if levels[SLOT_OH] == 0 and TWO_HAND[EquipLoc(ids[SLOT_MH]) or ""] then
        total = total + levels[SLOT_MH]
    end
    return total / count, partial
end

local function EquipSet(setID)
    if EquipmentManager_EquipSet then
        EquipmentManager_EquipSet(setID)
    else
        CES.UseEquipmentSet(setID)
    end
end

local function EquipmentTabIndex()
    local pane = _G.PaperDollFrame and _G.PaperDollFrame.EquipmentManagerPane
    if not (pane and GetPaperDollSideBarFrame) then return nil end
    for i = 1, 8 do
        if not _G["PaperDollSidebarTab" .. i] then return nil end
        if GetPaperDollSideBarFrame(i) == pane then return i end
    end
end

ns.BlockFactories.equipset = function(blockCfg, slot, content, barCtx)
    local inst = { cfg = blockCfg, slot = slot, content = content, ctx = barCtx }
    inst.key = K.InstKey(barCtx, blockCfg)
    -- K.RegisterInstEvents skips an event the client does not know.
    inst.events = { "PLAYER_ENTERING_WORLD", "EQUIPMENT_SETS_CHANGED",
        "EQUIPMENT_SWAP_FINISHED", "PLAYER_EQUIPMENT_CHANGED",
        "PLAYER_AVG_ITEM_LEVEL_UPDATE" }

    local sets = {}
    local current
    local lastSetID
    local pendingSetID
    local dirty, hovered = true, false

    local icon = content:CreateTexture(nil, "OVERLAY")
    local text = content:CreateFontString(nil, "OVERLAY")
    K.AttachTextOffset(inst, text)
    local button, EnsureButton
    local deferKey = "equipset:" .. inst.key
    local function RefreshIfAlive()
        if not inst._dead then inst:Refresh() end
    end

    local function Sample()
        dirty = false
        wipe(sets)
        current = nil
        for _, setID in ipairs(CES.GetEquipmentSetIDs() or {}) do
            local name, iconID, _, isEquipped = CES.GetEquipmentSetInfo(setID)
            if name then
                local e = { setID = setID, name = name, icon = iconID, equipped = isEquipped == true }
                sets[#sets + 1] = e
                -- Sets with the same gear: the last one put on wins.
                if e.equipped and (not current or setID == lastSetID) then current = e end
            end
        end
    end

    local function EquipNow(setID)
        pendingSetID = nil
        if not inst._dead then EquipSet(setID) end
    end

    local function RequestSet(setID)
        if InCombatLockdown() then
            pendingSetID = setID
            ns.DeferUntilOOC(deferKey .. ":swap", function()
                if pendingSetID then EquipNow(pendingSetID) end
            end)
        else
            EquipNow(setID)
        end
    end

    local rowClick = {}
    local function RowClick(setID)
        local fn = rowClick[setID]
        if not fn then
            fn = function(mouseButton)
                if mouseButton ~= "LeftButton" then return end
                RequestSet(setID)
                if button and ns.Tip_IsOwned(button) then inst:ShowTooltip() end
            end
            rowClick[setID] = fn
        end
        return fn
    end

    local function IconMarkup(fileID)
        if not fileID then return "" end
        return "|T" .. fileID .. ":14:14:0:0:64:64:5:59:5:59|t "
    end

    function inst:ShowTooltip()
        if not button then return end
        if dirty then Sample() end
        local ar, ag, ab = ns.GetAccent()
        local s = blockCfg.settings or {}
        local showIlvl = s.showIlvl ~= false
        ns.Tip_Begin(button)
        ns.Tip_MarkInteractive()
        ns.Tip_AddLine(EllesmereUI.L("Equipment Sets"), 1, 1, 1)
        ns.Tip_AddLine(" ")
        local anyPartial = false
        if #sets == 0 then
            ns.Tip_AddLine(EllesmereUI.L("No equipment sets yet. Make one in the Equipment Manager."), 0.6, 0.6, 0.6)
        end
        for _, e in ipairs(sets) do
            local right = ""
            if showIlvl then
                local avg, partial = SetItemLevel(e.setID)
                if avg then
                    right = (partial and "~" or "") .. format("%d", floor(avg + 0.5))
                    if partial then anyPartial = true end
                end
            end
            local left = IconMarkup(e.icon) .. e.name
            if e.setID == pendingSetID then
                ns.Tip_AddClickable(left .. " " .. EllesmereUI.L("(After Combat)"), right,
                    RowClick(e.setID), ar, ag, ab, 1, 1, 1)
            elseif current and e.setID == current.setID then
                ns.Tip_AddClickable(left .. " " .. EllesmereUI.L("(Equipped)"), right,
                    RowClick(e.setID), ar, ag, ab, 1, 1, 1)
            else
                ns.Tip_AddClickable(left, right, RowClick(e.setID), 1, 1, 1, 1, 1, 1)
            end
        end
        if anyPartial then
            ns.Tip_AddLine(" ")
            ns.Tip_AddLine(EllesmereUI.L("~ Counts items in the bank or missing at their base item level."), 0.6, 0.6, 0.6)
        end
        ns.Tip_AddLine(" ")
        if #sets > 0 then
            ns.Tip_AddDouble("|cffFFFFFF" .. EllesmereUI.L("Click a Set:") .. "|r",
                InCombatLockdown() and EllesmereUI.L("Equip After Combat") or EllesmereUI.L("Equip"),
                1, 1, 1, ar, ag, ab)
        end
        if InCombatLockdown() then
            ns.Tip_AddLine(L["CANNOT_USE_COMBAT"], 0.65, 0.65, 0.65)
        else
            ns.Tip_AddDouble(L["LEFT_CLICK"], EllesmereUI.L("Open Equipment Manager"), 1, 1, 1, ar, ag, ab)
        end
        ns.Tip_Show()
    end

    local function Recolor()
        if hovered then
            text:SetTextColor(ns.GetAccent())
        else
            local r, g, b = K.BlockColorOf(blockCfg)
            text:SetTextColor(r, g, b, 1)
        end
    end

    function inst:Refresh()
        if dirty then Sample() end
        local s = blockCfg.settings or {}
        local fontSize = max(9, floor(K.CONTENT_BASE * 0.4333 + 0.5))
        local vertical = barCtx.IsVertical()
        local barH = barCtx.GetThickness()
        -- Set icons are full-bleed: 65% matches the padded block icons.
        local iconSz = max(8, floor(barH * (s.iconSize or 65) / 100 + 0.5))

        ns.SetFont(text, fontSize, barCtx.cfg)
        local label = current and current.name or EllesmereUI.L("No Set")
        if current and s.barIlvl == true then
            local avg = SetItemLevel(current.setID)
            if avg then label = label .. " (" .. format("%d", floor(avg + 0.5)) .. ")" end
        end
        text:SetText(label)

        local showIcon = s.showIcon ~= false and current ~= nil and current.icon ~= nil
        if showIcon then
            icon:SetTexture(current.icon)
            icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        end

        Recolor()

        -- The secure button makes layout protected in combat.
        if InCombatLockdown() then
            ns.DeferUntilOOC(deferKey, RefreshIfAlive)
            if button and ns.Tip_IsOwned(button) then self:ShowTooltip() end
            return
        end
        EnsureButton()

        icon:ClearAllPoints()
        text:ClearAllPoints()
        if vertical then
            local width = K.VSlotW(inst)
            local y = 4
            if showIcon then
                icon:SetSize(iconSz, iconSz)
                icon:SetPoint("TOP", content, "TOP", 0, -y)
                icon:Show()
                y = y + iconSz + 2
            else
                icon:Hide()
            end
            ns.SetWrappedText(text, max(24, width - 8), "CENTER")
            text:SetPoint("TOP", content, "TOP", 0, -y)
            y = y + ns.SnapToPixelGrid(text:GetStringHeight()) + 4
            content:SetSize(width, max(barH, y))
        else
            ns.ResetInlineText(text, "LEFT")
            local x = 0
            if showIcon then
                icon:SetSize(iconSz, iconSz)
                icon:SetPoint("LEFT", content, "LEFT", 0, 0)
                icon:Show()
                x = iconSz + K.ICON_GAP
            else
                icon:Hide()
            end
            text:SetPoint("LEFT", content, "LEFT", x, 0)
            content:SetSize(max(10, x + ns.SnapToPixelGrid(text:GetStringWidth()) + 4), barH)
        end
        K.MaybeRelayout(inst)
        if button and ns.Tip_IsOwned(button) then self:ShowTooltip() end
    end

    local function OpenMacro()
        local tab = EquipmentTabIndex()
        local charFrame, doll = _G.CharacterFrame, _G.PaperDollFrame
        local toTab = tab and ("/click PaperDollSidebarTab" .. tab) or nil
        local open = charFrame and charFrame:IsShown()
        if not toTab then return "/click CharacterMicroButton" end
        if open and doll and doll:IsShown() then
            local pane = doll.EquipmentManagerPane
            if pane and pane:IsShown() then return "/click CharacterMicroButton" end
            return toTab
        end
        if open then return "/click CharacterFrameTab1\n" .. toTab end
        return "/click CharacterMicroButton\n/click CharacterFrameTab1\n" .. toTab
    end

    EnsureButton = function()
        if button or not _G.CharacterMicroButton then return end
        button = CreateFrame("Button", "EWB_EQUIPSET_" .. inst.key, content,
            "SecureActionButtonTemplate,SecureHandlerStateTemplate")
        button:SetAllPoints(content)
        -- Else ActionButtonUseKeyDown drops the AnyUp clicks.
        button:SetAttribute("useOnKeyDown", false)
        button:SetAttribute("type1", "macro")
        button:SetAttribute("macrotext", "/click CharacterMicroButton")
        button:EnableMouse(true)
        button:RegisterForClicks("AnyUp")
        RegisterStateDriver(button, "combatlock", "[combat] combat; nocombat")
        button:SetAttribute("_onstate-combatlock", [[
            if newstate == 'combat' then
                self:SetAttribute('type1', nil)
            else
                self:SetAttribute('type1', 'macro')
            end
        ]])
        button:SetScript("PreClick", function(self, mouseButton)
            if mouseButton ~= "LeftButton" or InCombatLockdown() then return end
            self:SetAttribute("macrotext", OpenMacro())
        end)
        button:SetScript("PostClick", function(self, mouseButton)
            if mouseButton == "LeftButton" and not InCombatLockdown() then ns.Tip_Hide(self) end
        end)
        button:SetScript("OnEnter", function() hovered = true; Recolor(); inst:ShowTooltip() end)
        button:SetScript("OnLeave", function(self)
            hovered = false
            Recolor()
            ns.Tip_HideUnlessInteractive(self)
        end)
    end

    local queued = false
    local function QueuedRefresh()
        queued = false
        RefreshIfAlive()
    end
    inst.eventFrame = K.MakeEventFrame(inst, function(_, event, result, setID)
        if event == "EQUIPMENT_SWAP_FINISHED" and result and setID then lastSetID = setID end
        dirty = true
        if queued then return end
        queued = true
        C_Timer.After(0, QueuedRefresh)
    end)

    function inst:Enable()
        dirty = true
        if not (button and InCombatLockdown()) then content:Show() end
        K.RegisterInstEvents(self)
    end
    function inst:Disable()
        K.UnregisterInstEvents(self)
        hovered = false
        pendingSetID = nil
        if button then ns.Tip_Hide(button) end
        if not (button and InCombatLockdown()) then content:Hide() end
    end
    function inst:GetAutoLength()
        if barCtx.IsVertical() then return max(content:GetHeight(), 30) end
        return max(content:GetWidth(), 24)
    end
    function inst:Destroy()
        self._dead = true
        self:Disable()
        if button then
            local parked = button
            ns.DeferUntilOOC(deferKey .. ":lock", function()
                UnregisterStateDriver(parked, "combatlock")
            end)
            K.ParkSecureFrame(button, self.key .. "_equipset")
            button = nil
        end
    end
    return inst
end
