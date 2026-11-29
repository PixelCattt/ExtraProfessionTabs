-- Constants and shared state.
local ADDON_NAME = ...
local FRAME_NAME = "ProfessionsFrame"
local BUTTON_SIZE = 40
local BUTTON_SPACING = 42

local PRIMARY_PROFESSION_TYPES = {
    alchemy = true,
    blacksmithing = true,
    enchanting = true,
    engineering = true,
    herbalism = true,
    leatherworking = true,
    mining = true,
    skinning = true,
    tailoring = true,
}

local SECONDARY_ENUM_NAMES = {
    firstaid = true,
    cooking = true,
    fishing = true,
}

local ICONS = {
    alchemy = "Interface\\Icons\\Trade_Alchemy",
    blacksmithing = "Interface\\Icons\\Trade_BlackSmithing",
    enchanting = "Interface\\Icons\\Trade_Engraving",
    engineering = "Interface\\Icons\\Trade_Engineering",
    herbalism = "Interface\\Icons\\Trade_Herbalism",
    leatherworking = "Interface\\Icons\\Trade_LeatherWorking",
    mining = "Interface\\Icons\\Trade_Mining",
    skinning = "Interface\\Icons\\INV_Misc_Pelt_Wolf_01",
    tailoring = "Interface\\Icons\\Trade_Tailoring",
}

local primarySkillLines = {}
local secondarySkillLines = {}
local professionNameBySkillLine = {}
local extraProfessions = {}
local buttons = {}
local selectedExtraButton
local nativeTabSelectionHooks = {}
local professionsFrame
local rail
local scanQueued = false

local function Normalize(value)
    return (value or ""):lower():gsub("[%s%p]", "")
end

-- Identify primary and secondary skill-line IDs from the client enum.
local function BuildProfessionSkillLineSets()
    wipe(primarySkillLines)
    wipe(secondarySkillLines)
    wipe(professionNameBySkillLine)

    if not (Enum and Enum.Profession and C_TradeSkillUI and C_TradeSkillUI.GetProfessionSkillLineID) then
        return
    end

    for enumName, enumValue in pairs(Enum.Profession) do
        if type(enumValue) == "number" then
            local ok, skillLineID = pcall(C_TradeSkillUI.GetProfessionSkillLineID, enumValue)
            if ok and skillLineID then
                local professionType = Normalize(enumName)
                professionNameBySkillLine[skillLineID] = professionType
                if PRIMARY_PROFESSION_TYPES[professionType] then
                    primarySkillLines[skillLineID] = true
                elseif SECONDARY_ENUM_NAMES[professionType] then
                    secondarySkillLines[skillLineID] = true
                end
            end
        end
    end
end

local function GetSkillLines()
    local rows = {}
    if not (C_SkillInfo and C_SkillInfo.GetNumSkillLines and C_SkillInfo.GetSkillLineInfo) then
        return rows
    end

    local count = C_SkillInfo.GetNumSkillLines() or 0
    for index = 1, count do
        local ok, info = pcall(C_SkillInfo.GetSkillLineInfo, index)
        if ok and type(info) == "table" and info.skillID and not info.isHeader then
            info.skillLineIndex = index
            rows[#rows + 1] = info
        end
    end
    return rows
end

local function GetLegacyProfessionIndexBySkillLine(skillLineID, professionName)
    local getLegacyProfessionInfo = _G.GetProfessionInfo
    if not getLegacyProfessionInfo then return nil end
    local wantedName = Normalize(professionName)

    -- Find the profession index used by the book formatter.
    if GetProfessions then
        for _, professionIndex in pairs({ GetProfessions() }) do
            if professionIndex and professionIndex > 0 then
                local ok, returnedName, texture, rank, maxRank, numAbilities, spellOffset, returnedSkillLine = pcall(getLegacyProfessionInfo, professionIndex)
                if ok and (returnedSkillLine == skillLineID or (wantedName ~= "" and Normalize(returnedName) == wantedName)) then
                    return professionIndex
                end
            end
        end
    end

    -- Check additional indexes exposed by extended clients.
    local count = C_SkillInfo and C_SkillInfo.GetNumSkillLines and C_SkillInfo.GetNumSkillLines() or 0
    for index = 1, count do
        local ok, returnedName, texture, rank, maxRank, numAbilities, spellOffset, returnedSkillLine = pcall(getLegacyProfessionInfo, index)
        if ok and (returnedSkillLine == skillLineID or (wantedName ~= "" and Normalize(returnedName) == wantedName)) then
            return index
        end
    end
end

local function GetNativePrimaryProfessionOrder()
    local slotByProfessionIndex = {}
    local slotBySkillLine = {}
    if not GetProfessions then return slotByProfessionIndex, slotBySkillLine end

    local professionIndexes = { GetProfessions() }
    local getLegacyProfessionInfo = _G.GetProfessionInfo
    for slot = 1, 2 do
        local professionIndex = professionIndexes[slot]
        if professionIndex then
            slotByProfessionIndex[professionIndex] = slot
            if getLegacyProfessionInfo then
                local ok, name, texture, rank, maxRank, numAbilities, spellOffset, skillLineID = pcall(getLegacyProfessionInfo, professionIndex)
                if ok and skillLineID then slotBySkillLine[skillLineID] = slot end
            end
        end
    end

    return slotByProfessionIndex, slotBySkillLine
end

local function GetProfessionInfo(skillLineID)
    if not (C_TradeSkillUI and C_TradeSkillUI.GetProfessionInfoBySkillLineID) then
        return nil
    end
    local ok, info = pcall(C_TradeSkillUI.GetProfessionInfoBySkillLineID, skillLineID)
    if ok and type(info) == "table" then
        return info
    end
end

local function GetCanonicalSkillLineID(skillLineID, info)
    if not (C_TradeSkillUI and C_TradeSkillUI.GetProfessionSkillLineID) then
        return skillLineID
    end

    local professionEnum = info and (info.profession or info.professionID)
    if professionEnum then
        local ok, canonicalID = pcall(C_TradeSkillUI.GetProfessionSkillLineID, professionEnum)
        if ok and canonicalID then
            return canonicalID
        end
    end
    return skillLineID
end

-- Scan learned lines and keep one entry per primary profession type.
local function ScanExtraProfessions()
    BuildProfessionSkillLineSets()
    local foundByType = {}
    local nativeSlotByIndex, nativeSlotBySkillLine = GetNativePrimaryProfessionOrder()
    local found = {}

    for _, skill in ipairs(GetSkillLines()) do
        local skillLineID = skill.skillID
        local info = GetProfessionInfo(skillLineID)
        local professionName = skill.name or (info and (info.professionName or info.name)) or ("Skill " .. skillLineID)
        local professionType = professionNameBySkillLine[skillLineID]
            or Normalize((info and (info.professionName or info.name)) or professionName)
        local isPrimary = PRIMARY_PROFESSION_TYPES[professionType]

        if isPrimary and not foundByType[professionType] then
            local rank = skill.rank or (info and info.skillLevel) or 0
            local maxRank = skill.maxRank or (info and info.maxSkillLevel) or 0
            if rank > 0 or maxRank > 0 then
                local professionIndex = GetLegacyProfessionIndexBySkillLine(skillLineID, professionName)
                local canonicalSkillLineID = GetCanonicalSkillLineID(skillLineID, info)
                local nativeSlot = nativeSlotByIndex[professionIndex]
                    or nativeSlotBySkillLine[skillLineID]
                    or nativeSlotBySkillLine[canonicalSkillLineID]

                foundByType[professionType] = true
                found[#found + 1] = {
                    professionType = professionType,
                    skillLineIndex = skill.skillLineIndex,
                    nativeSlot = nativeSlot,
                    skillLineID = canonicalSkillLineID,
                    professionIndex = professionIndex,
                    name = professionName,
                    rank = rank,
                    maxRank = maxRank,
                }
            end
        end
    end

    table.sort(found, function(left, right)
        if left.nativeSlot and right.nativeSlot and left.nativeSlot ~= right.nativeSlot then
            return left.nativeSlot < right.nativeSlot
        end
        if left.nativeSlot ~= right.nativeSlot then
            return left.nativeSlot ~= nil
        end
        return (left.skillLineIndex or 0) < (right.skillLineIndex or 0)
    end)

    extraProfessions = found
end
-- Custom tab rail: reuse Blizzard templates and preserve secondary tabs.
local nativeTabTemplate
local nativeTabs = {}

local function FindNativeProfessionTabs(frame)
    local found = {}
    for index = 1, 30 do
        local tabName = "Professions" .. index .. "Tab"
        local tab = frame[tabName] or _G[tabName]
        if tab and tab.GetObjectType then found[#found + 1] = tab end
    end
    if #found == 0 and frame.GetChildren then
        for _, child in ipairs({ frame:GetChildren() }) do
            local name = child.GetName and child:GetName()
            if name and name:match("Professions(%d+)Tab$") then found[#found + 1] = child end
        end
        table.sort(found, function(left, right)
            return (tonumber(left:GetName():match("Professions(%d+)Tab$")) or 0)
                < (tonumber(right:GetName():match("Professions(%d+)Tab$")) or 0)
        end)
    end
    return found
end

local function EnsureRail(parent)
    if rail then return end
    rail = CreateFrame("Frame", "ExtraProfessionTabsRail", parent or UIParent)
    rail:SetAllPoints(parent or UIParent)
    rail:SetFrameStrata("DIALOG")
    rail:EnableMouse(false)
    rail:Hide()
end

local function ClearCustomSelection()
    selectedExtraButton = nil
    for _, button in ipairs(buttons) do
        if button.SetChecked then button:SetChecked(false) end
    end
end

local function SetCustomSelection(button)
    selectedExtraButton = button
    local overviewTab = professionsFrame and professionsFrame.ProfessionsOverviewTab
    if overviewTab and overviewTab.SetChecked then overviewTab:SetChecked(false) end
    for index = 1, math.min(2, #nativeTabs) do
        local tab = nativeTabs[index]
        if tab.SetChecked then tab:SetChecked(false) end
    end
    for _, customButton in ipairs(buttons) do
        if customButton.SetChecked then
            customButton:SetChecked(customButton == button)
        end
    end
end

local function OpenProfessionFromTab(self, mouseButton, upInside)
    if mouseButton ~= "LeftButton" or not upInside then return end
    local profession = self.profession
    if not profession or not C_TradeSkillUI or not C_TradeSkillUI.OpenTradeSkill then
        print("|cffff5555Extra Profession Tabs:|r This client does not expose C_TradeSkillUI.OpenTradeSkill.")
        return
    end

    SetCustomSelection(self)
    self.skillLine = profession.skillLineID

    if professionsFrame and professionsFrame.RightTabSelected then
        professionsFrame:RightTabSelected(self)
        SetCustomSelection(self)
    end
    -- Reopen a skill that remains active behind the overview.
    local bookPage = professionsFrame and professionsFrame.BookPage
    local effectiveSkillLineID = Professions and Professions.GetEffectiveSkillLineID
        and Professions.GetEffectiveSkillLineID()
    if bookPage and bookPage:IsShown()
        and effectiveSkillLineID == profession.skillLineID
        and C_TradeSkillUI.CloseTradeSkill then
        pcall(C_TradeSkillUI.CloseTradeSkill)
    end

    local ok, opened = pcall(C_TradeSkillUI.OpenTradeSkill, profession.skillLineID)
    if not ok or opened == false then
        print("|cffff5555Extra Profession Tabs:|r Could not open " .. profession.name .. " (skill line " .. profession.skillLineID .. ").")
    end
end

local function CreateButton(index)
    local button = CreateFrame("Frame", nil, rail, "ProfessionsFrameRightTabTemplateWrapper")
    button:EnableMouse(true)
    if button.SetFillToInterior then
        button:SetFillToInterior(true)
    end
    if button.SetCustomOnMouseUpHandler then
        button:SetCustomOnMouseUpHandler(OpenProfessionFromTab)
    else
        button:HookScript("OnMouseUp", OpenProfessionFromTab)
    end
    local lastNativeID = nativeTabs[#nativeTabs] and nativeTabs[#nativeTabs]:GetID() or 1
    button:SetID(lastNativeID + index)
    buttons[index] = button
    return button
end
local function PositionRailAfterNativeTabs()
    if not rail or not professionsFrame then return end
    nativeTabs = FindNativeProfessionTabs(professionsFrame)
    for _, tab in ipairs(nativeTabs) do
        if not nativeTabSelectionHooks[tab] and tab.HookScript then
            local hooked = pcall(tab.HookScript, tab, "OnMouseUp", ClearCustomSelection)
            nativeTabSelectionHooks[tab] = hooked
        end
    end
    local overviewTab = professionsFrame.ProfessionsOverviewTab
    if overviewTab and not nativeTabSelectionHooks[overviewTab] and overviewTab.HookScript then
        local hooked = pcall(overviewTab.HookScript, overviewTab, "OnMouseUp", ClearCustomSelection)
        nativeTabSelectionHooks[overviewTab] = hooked
    end
    nativeTabTemplate = nativeTabs[1] or nativeTabs[2]
    if not nativeTabTemplate then return end
    local tabWidth, tabHeight = nativeTabTemplate:GetWidth(), nativeTabTemplate:GetHeight()
    if tabHeight and tabHeight > 0 then BUTTON_SIZE = tabHeight end
    local pitch = BUTTON_SPACING
    if nativeTabs[1] and nativeTabs[2] then
        local top1, top2 = nativeTabs[1]:GetTop(), nativeTabs[2]:GetTop()
        if top1 and top2 then
            local measured = math.abs(top1 - top2)
            if measured > BUTTON_SIZE then pitch = measured else pitch = BUTTON_SIZE + 2 end
        end
    end
    BUTTON_SPACING = pitch
end

local function HasNativeTabIcon(tab)
    for _, key in ipairs({ "Icon", "icon", "IconTexture", "iconTexture" }) do
        local texture = tab and tab[key]
        if texture and texture.GetTexture then
            local asset = texture:GetTexture()
            return asset ~= nil and asset ~= 0 and asset ~= ""
        end
    end
    return nil
end
local function RefreshButtons()
    EnsureRail(professionsFrame)
    PositionRailAfterNativeTabs()
    if #extraProfessions <= 2 or not nativeTabTemplate then return end

    local pitch = BUTTON_SPACING
    for index, profession in ipairs(extraProfessions) do
        local button = buttons[index] or CreateButton(index)
        button.profession = profession
        button.tooltipText = profession.name
        button:ClearAllPoints()
        button:SetPoint("TOPLEFT", nativeTabTemplate, "TOPLEFT", 0, -((index - 1) * pitch))
        button.Icon:SetTexture(ICONS[profession.professionType] or ICONS[Normalize(profession.name)] or "Interface\\Icons\\INV_Misc_Gear_01")
        if button.SetChecked then button:SetChecked(selectedExtraButton == button) end
        button:Show()
    end
    for index = #extraProfessions + 1, #buttons do
        buttons[index].profession = nil
        buttons[index]:Hide()
    end
    -- Replace primary tabs and preserve secondary tabs.
    for index, tab in ipairs(nativeTabs) do
        if index <= 2 then
            tab:Hide()
        else
            local hasIcon = HasNativeTabIcon(tab)
            -- Hide empty primary slots; keep populated secondary tabs.
            if hasIcon == false or (hasIcon == nil and index > 3) then
                tab:Hide()
            else
                tab:ClearAllPoints()
                tab:SetPoint("TOPLEFT", nativeTabTemplate, "TOPLEFT", 0, -((#extraProfessions + index - 3) * pitch))
                tab:Show()
            end
        end
    end
end
-- Add-on-owned cards reuse Blizzard's visual template without invoking its
-- profession formatter or registering the cards in the native book content.
local extraCardsPanel
local extraCardsScrollFrame
local extraCardsScrollChild
local extraCardRows = {}

local function EnsureExtraCardsPanel()
    if extraCardsPanel then return end

    extraCardsPanel = CreateFrame("Frame", "ExtraProfessionTabsCardsPanel", UIParent, "PortraitFrameTemplate")
    extraCardsPanel:SetSize(278, 420)
    extraCardsPanel:SetFrameStrata("DIALOG")
    extraCardsPanel:SetClampedToScreen(true)
    extraCardsPanel:EnableMouse(true)
    extraCardsPanel:Hide()

    local panelTitle = extraCardsPanel.TitleText
        or (extraCardsPanel.TitleContainer and extraCardsPanel.TitleContainer.TitleText)
    if panelTitle then
        panelTitle:SetText("Extra Professions")
    end

    extraCardsScrollFrame = CreateFrame("ScrollFrame", nil, extraCardsPanel)
    extraCardsScrollFrame:SetPoint("TOPLEFT", extraCardsPanel, "TOPLEFT", 8, -34)
    extraCardsScrollFrame:SetPoint("BOTTOMRIGHT", extraCardsPanel, "BOTTOMRIGHT", -8, 8)
    extraCardsScrollFrame:EnableMouseWheel(true)

    extraCardsScrollChild = CreateFrame("Frame", nil, extraCardsScrollFrame)
    extraCardsScrollChild:SetPoint("TOPLEFT", extraCardsScrollFrame, "TOPLEFT", 0, 0)
    extraCardsScrollChild:SetWidth(246)
    extraCardsScrollFrame:SetScrollChild(extraCardsScrollChild)
    extraCardsScrollFrame:SetScript("OnMouseWheel", function(self, delta)
        local maximum = self:GetVerticalScrollRange() or 0
        local current = self:GetVerticalScroll() or 0
        self:SetVerticalScroll(math.max(0, math.min(maximum, current - delta * 52)))
    end)
end

local function GetPortraitTexture(frame)
    if not frame then return nil end
    if frame.portrait then return frame.portrait end
    if frame.Portrait then return frame.Portrait end
    local container = frame.PortraitContainer
    if container then
        return container.portrait or container.Portrait or container.PortraitTexture
    end
end

local function UpdateExtraCardsPanelPortrait()
    if not extraCardsPanel then return end
    local source = GetPortraitTexture(professionsFrame)
    local target = GetPortraitTexture(extraCardsPanel)
    if source and target then
        local atlas = source.GetAtlas and source:GetAtlas()
        if atlas and target.SetAtlas then
            target:SetAtlas(atlas)
        else
            local texture = source.GetTexture and source:GetTexture()
            if texture and target.SetTexture then target:SetTexture(texture) end
            if source.GetTexCoord and target.SetTexCoord then target:SetTexCoord(source:GetTexCoord()) end
        end
        return
    end
    if extraCardsPanel.SetPortraitToAsset and extraProfessions[3] then
        local profession = extraProfessions[3]
        local icon = ICONS[profession.professionType]
            or ICONS[Normalize(profession.name)]
            or "Interface\\Icons\\INV_Misc_Gear_01"
        extraCardsPanel:SetPortraitToAsset(icon)
    end
end

local function CreateExtraCardRow()
    -- Keep the Blizzard card art/layout, but suppress its profession-spell buttons.
    -- Those buttons update cooldowns from secret spellbook values during combat.
    local card = CreateFrame("Frame", nil, extraCardsScrollChild, "PrimaryProfessionTemplate")
    card:SetSize(250, 142)
    card.professionInitialized = false
    if card.SpellButton1 then
        card.SpellButton1.professionInitialized = false
        card.SpellButton1:Hide()
    end
    if card.SpellButton2 then
        card.SpellButton2.professionInitialized = false
        card.SpellButton2:Hide()
    end
    if card.missingHeader then card.missingHeader:Hide() end
    if card.missingText then card.missingText:Hide() end
    if card.StatusBar then
        if card.StatusBar.capped then card.StatusBar.capped:Hide() end
    end
    return card
end

local function SetupExtraCardUnlearnButton(card, profession)
    local button = card and card.UnlearnButton
    if not button then return end

    local name = profession and profession.name
    local skillLineID = profession and profession.skillLineID
    if not name or not skillLineID or not StaticPopup_Show then
        button:Hide()
        return
    end

    button:SetScript("OnClick", function()
        local gamepadEnabled = InputUtil and InputUtil.IsGamepadUIEnabled
            and InputUtil.IsGamepadUIEnabled()
        local popupName = gamepadEnabled and "UNLEARN_SKILL_GAMEPAD" or "UNLEARN_SKILL"
        StaticPopup_Show(popupName, name, nil, skillLineID)
    end)
    button:Show()
end

local function PrepareExtraProfessionCards()
    if #extraProfessions <= 2 then
        if extraCardsPanel then extraCardsPanel:Hide() end
        return
    end

    if InCombatLockdown and InCombatLockdown() then return end
    if not _G[FRAME_NAME] then return end

    EnsureExtraCardsPanel()
    extraCardsPanel:Hide()
    local cardCount = #extraProfessions - 2
    for index = 1, cardCount do
        if not extraCardRows[index] then
            extraCardRows[index] = CreateExtraCardRow()
        end
    end
end

local function PositionExtraCardsPanel()
    if not extraCardsPanel or not professionsFrame then return end

    extraCardsPanel:ClearAllPoints()
    local anchorTab = nativeTabTemplate or nativeTabs[1]
    if anchorTab then
        local tabRight = anchorTab:GetRight()
        local screenRight = UIParent:GetRight()
        local panelWidth = extraCardsPanel:GetWidth()
        if tabRight and screenRight and tabRight + 8 + panelWidth > screenRight then
            -- If there is not enough room on the right, place it on the other
            -- side of the profession window instead of covering the tab rail.
            extraCardsPanel:SetPoint("TOPRIGHT", professionsFrame, "TOPLEFT", -8, 0)
        else
            extraCardsPanel:SetPoint("TOPLEFT", anchorTab, "TOPRIGHT", 8, 0)
        end
    else
        extraCardsPanel:SetPoint("TOPLEFT", professionsFrame, "TOPRIGHT", BUTTON_SIZE + 8, 0)
    end
end

local function GetProfessionRankName(maxRank)
    maxRank = tonumber(maxRank)
    if not maxRank or maxRank <= 0 then return nil end
    if maxRank <= 75 then return "Apprentice" end
    if maxRank <= 150 then return "Journeyman" end
    if maxRank <= 225 then return "Expert" end
    if maxRank <= 300 then return "Artisan" end
    return nil
end
local function RefreshExtraProfessionCards()
    if #extraProfessions <= 2 then
        if extraCardsPanel then extraCardsPanel:Hide() end
        return
    end

    -- Do not create or relayout Blizzard-template frames during combat. Cards are
    -- prepared after the skill scan while out of combat and remain display-only.
    if InCombatLockdown and InCombatLockdown() then
        if extraCardsPanel then extraCardsPanel:SetShown(extraCardRows[1] ~= nil and professionsFrame:IsShown()) end
        return
    end

    PrepareExtraProfessionCards()
    PositionExtraCardsPanel()
    UpdateExtraCardsPanelPortrait()
    extraCardsPanel:SetShown(professionsFrame:IsShown())

    local cardCount = #extraProfessions - 2
    local cardHeight = 142
    local cardSpacing = 160
    extraCardsScrollChild:SetWidth(262)
    extraCardsScrollChild:SetHeight(cardCount * cardSpacing + 8)

    for rowIndex = 1, cardCount do
        local profession = extraProfessions[rowIndex + 2]
        local card = extraCardRows[rowIndex]
        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", extraCardsScrollChild, "TOPLEFT", 6, -(8 + (rowIndex - 1) * cardSpacing))
        card:SetWidth(250)
        card:SetHeight(cardHeight)
        card.professionInitialized = false

        if card.icon then
            card.icon:SetTexture(ICONS[profession.professionType]
                or ICONS[Normalize(profession.name)]
                or "Interface\\Icons\\INV_Misc_Gear_01")
        end
        if card.ProfessionName then
            card.ProfessionName:SetText(profession.name or "Profession")
            card.ProfessionName:Show()
            local professionRankName = GetProfessionRankName(profession.maxRank)
            if professionRankName then
                if not card.extraProfessionRank then
                    card.extraProfessionRank = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                    card.extraProfessionRank:SetPoint("TOPLEFT", card.ProfessionName, "BOTTOMLEFT", 0, -1)
                end
                card.extraProfessionRank:SetText(professionRankName)
                card.extraProfessionRank:Show()
            elseif card.extraProfessionRank then
                card.extraProfessionRank:Hide()
            end
            if not card.extraProfessionNameAligned then
                local cardTop = card:GetTop()
                local titleTop = card.ProfessionName:GetTop()
                if cardTop and titleTop then
                    card.ProfessionName:ClearAllPoints()
                    card.ProfessionName:SetPoint("TOPLEFT", card, "TOPLEFT", 2, titleTop - cardTop)
                    card.extraProfessionNameAligned = true
                end
            end
        end
        if card.Rank then card.Rank:SetText("") end
        if card.missingHeader then card.missingHeader:Hide() end
        if card.missingText then card.missingText:Hide() end
        if card.SpellButton1 then
            card.SpellButton1.professionInitialized = false
            card.SpellButton1:Hide()
        end
        if card.SpellButton2 then
            card.SpellButton2.professionInitialized = false
            card.SpellButton2:Hide()
        end
        SetupExtraCardUnlearnButton(card, profession)

        local rank = tonumber(profession.rank) or 0
        local maxRank = tonumber(profession.maxRank) or 0
        local statusBar = card.StatusBar
        if statusBar then
            -- Clip Blizzard's fixed-width rank-bar art to the compact row area.
            local unlearnButton = card.UnlearnButton
            local buttonShown = unlearnButton and unlearnButton:IsShown()
            local buttonWidth = buttonShown and (unlearnButton:GetWidth() or 0) or 0
            if buttonShown and buttonWidth <= 0 then buttonWidth = 24 end
            local leftMargin = 2
            local rightMargin = 2
            local buttonGap = buttonShown and 12 or 0
            local rightBleed = buttonShown and 6 or 1
            local statusBarWidth = math.max(1, card:GetWidth() - leftMargin - rightMargin - buttonWidth - buttonGap)
            statusBar.overrideWidth = statusBarWidth

            local bookFrame = _G.ProfessionsBookFrame
            local rankUpdater = bookFrame and bookFrame.UpdateRankBar
            local rankUpdaterOwner = bookFrame
            if not rankUpdater and ProfessionsBookFrameMixin then
                rankUpdater = ProfessionsBookFrameMixin.UpdateRankBar
                rankUpdaterOwner = ProfessionsBookFrameMixin
            end

            local updated = false
            if type(rankUpdater) == "function" then
                updated = pcall(rankUpdater, rankUpdaterOwner, card, profession.skillLineID, rank, maxRank, 0)
            end
            if not updated and type(statusBar.Update) == "function" then
                local professionInfo = GetProfessionInfo(profession.skillLineID)
                if professionInfo then
                    if (professionInfo.skillLevel or 0) == 0 and (professionInfo.maxSkillLevel or 0) == 0 then
                        professionInfo.skillLevel = rank
                        professionInfo.maxSkillLevel = maxRank
                        professionInfo.skillModifier = 0
                    end
                    pcall(statusBar.Update, statusBar, professionInfo)
                end
            end

            local barHeight = statusBar:GetHeight()
            if not barHeight or barHeight <= 0 then barHeight = 18 end
            local rowBottomOffset = 68
            local rowCenterOffset = rowBottomOffset + (barHeight / 2) - (card:GetHeight() / 2)
            if not card.extraStatusBarClip then
                card.extraStatusBarClip = CreateFrame("Frame", nil, card)
                card.extraStatusBarClip:SetClipsChildren(true)
            end
            local clip = card.extraStatusBarClip
            clip:ClearAllPoints()
            clip:SetPoint("LEFT", card, "LEFT", leftMargin, rowCenterOffset)
            clip:SetHeight(barHeight + 8)

            if buttonShown then
                unlearnButton:ClearAllPoints()
                unlearnButton:SetPoint("RIGHT", card, "RIGHT", -rightMargin, rowCenterOffset - 3)
                clip:SetPoint("RIGHT", unlearnButton, "LEFT", -(buttonGap - rightBleed), 0)
            else
                clip:SetPoint("RIGHT", card, "RIGHT", -(rightMargin - rightBleed), rowCenterOffset)
            end

            if statusBar:GetParent() ~= clip then
                statusBar:SetParent(clip)
            end
            statusBar:ClearAllPoints()
            statusBar:SetPoint("LEFT", clip, "LEFT", 0, 0)
            statusBar:SetSize(statusBarWidth, barHeight)
            statusBar.overrideWidth = statusBarWidth
            statusBar:Show()
        end
        card:Show()
    end

    for rowIndex = cardCount + 1, #extraCardRows do
        extraCardRows[rowIndex]:Hide()
    end
    extraCardsScrollFrame:SetVerticalScroll(math.min(
        extraCardsScrollFrame:GetVerticalScroll() or 0,
        extraCardsScrollFrame:GetVerticalScrollRange() or 0))
end
local function UpdateRailVisibility()
    if not professionsFrame then return end
    if #extraProfessions <= 2 then
        if rail then rail:Hide() end
        if extraCardsPanel then extraCardsPanel:Hide() end
        return
    end
    if professionsFrame:IsShown() then
        RefreshButtons()
        RefreshExtraProfessionCards()
        if rail then rail:Show() end
    else
        if rail then rail:Hide() end
        if extraCardsPanel then extraCardsPanel:Hide() end
    end
end
local function AttachToProfessionsFrame()
    local frame = _G[FRAME_NAME]
    if not frame or frame == professionsFrame then
        return
    end

    professionsFrame = frame
    EnsureRail(professionsFrame)
    rail:SetFrameLevel((professionsFrame:GetFrameLevel() or 1) + 20)
    PositionRailAfterNativeTabs()
    professionsFrame:HookScript("OnShow", UpdateRailVisibility)
    professionsFrame:HookScript("OnHide", function()
        rail:Hide()
        if extraCardsPanel then extraCardsPanel:Hide() end
    end)

    if professionsFrame:IsShown() then
        UpdateRailVisibility()
    end
end

-- Debounce scans triggered by skill changes and profession-window events.
local function QueueRefresh()
    if scanQueued then return end
    scanQueued = true
    local delay = C_Timer and C_Timer.After or function(_, callback) callback() end
    delay(0.25, function()
        scanQueued = false
        ScanExtraProfessions()
        PrepareExtraProfessionCards()
        -- Leave Blizzard's UI untouched until a third primary profession is learned.
        if #extraProfessions <= 2 then
            if rail then rail:Hide() end
            if extraCardsPanel then extraCardsPanel:Hide() end
            return
        end
        AttachToProfessionsFrame()
        if professionsFrame then UpdateRailVisibility() end
    end)
end

local watchedProfessionWindow
local function WatchProfessionWindow()
    local frame = _G[FRAME_NAME]
    if frame and frame ~= watchedProfessionWindow then
        watchedProfessionWindow = frame
        frame:HookScript("OnShow", QueueRefresh)
    end
end

local watcher = CreateFrame("Frame")
watcher:RegisterEvent("PLAYER_ENTERING_WORLD")
watcher:RegisterEvent("ADDON_LOADED")
watcher:RegisterEvent("SKILL_LINES_CHANGED")
watcher:RegisterEvent("TRADE_SKILL_SHOW")
watcher:RegisterEvent("PLAYER_REGEN_ENABLED")
watcher:SetScript("OnEvent", function(_, event, loadedAddon)
    WatchProfessionWindow()
    if event == "ADDON_LOADED" and loadedAddon ~= ADDON_NAME then return end
    QueueRefresh()
end)