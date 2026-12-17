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
local scrollFrame
local scrollChild
local scanQueued = false

local debugMode = false
local DEBUG_PRIMARY_PROFESSIONS = {
    { professionType = "alchemy", name = "Alchemy" },
    { professionType = "blacksmithing", name = "Blacksmithing" },
    { professionType = "enchanting", name = "Enchanting" },
    { professionType = "engineering", name = "Engineering" },
    { professionType = "herbalism", name = "Herbalism" },
    { professionType = "leatherworking", name = "Leatherworking" },
    { professionType = "mining", name = "Mining" },
    { professionType = "skinning", name = "Skinning" },
    { professionType = "tailoring", name = "Tailoring" },
}
local DEBUG_SECONDARY_CARDS = {
    { name = "Cooking", atlas = "Profession-overview-card-generic-cooking", icon = "Interface\\Icons\\INV_Misc_Food_15" },
    { name = "Fishing", atlas = "Profession-overview-card-generic-fishing", icon = "Interface\\Icons\\Trade_Fishing" },
    { name = "First Aid", atlas = "Profession-overview-card-generic-firstaid", icon = "Interface\\Icons\\Spell_Holy_SealOfSacrifice" },
}

-- Copy native rank-label styling so custom bars match Blizzard.
local function CopyFontStringStyle(source, target)
    if not (source and target) then return end
    local function CopyValue(getter, setter)
        if source[getter] and target[setter] then
            local ok, a, b, c, d = pcall(source[getter], source)
            if ok and a ~= nil then pcall(target[setter], target, a, b, c, d) end
        end
    end
    CopyValue("GetFontObject", "SetFontObject")
    CopyValue("GetFont", "SetFont")
    CopyValue("GetTextColor", "SetTextColor")
    CopyValue("GetAlpha", "SetAlpha")
    CopyValue("GetShadowColor", "SetShadowColor")
    CopyValue("GetShadowOffset", "SetShadowOffset")
    CopyValue("GetSpacing", "SetSpacing")
    CopyValue("GetJustifyH", "SetJustifyH")
    CopyValue("GetJustifyV", "SetJustifyV")
    CopyValue("GetMaxLines", "SetMaxLines")
    CopyValue("GetWordWrap", "SetWordWrap")
    CopyValue("GetNonSpaceWrap", "SetNonSpaceWrap")
    CopyValue("GetIndentedWordWrap", "SetIndentedWordWrap")
    if source.GetDrawLayer and target.SetDrawLayer then
        local ok, layer, sublevel = pcall(source.GetDrawLayer, source)
        if ok and layer then pcall(target.SetDrawLayer, target, layer, sublevel) end
    end
end

local function FindStatusBarRankText(statusBar, rank, maxRank)
    if not statusBar then return nil end

    local rankOnly = rank ~= nil and maxRank ~= nil and string.format("%d/%d", rank, maxRank)
    local firstFontString
    local lastRankMatch
    if statusBar.GetRegions then
        for _, region in ipairs({ statusBar:GetRegions() }) do
            if region and region.GetObjectType and region:GetObjectType() == "FontString" then
                firstFontString = firstFontString or region
                local text = region.GetText and region:GetText()
                if rankOnly and text and text:find(rankOnly, 1, true) then
                    -- Choose the lower duplicate label used by the native bar.
                    lastRankMatch = region
                end
            end
        end
    end
    return lastRankMatch or statusBar.rankText or firstFontString
end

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
                local ok, returnedName, _, _, _, _, _, returnedSkillLine = pcall(getLegacyProfessionInfo, professionIndex)
                if ok and (returnedSkillLine == skillLineID or (wantedName ~= "" and Normalize(returnedName) == wantedName)) then
                    return professionIndex
                end
            end
        end
    end

    -- Check additional indexes exposed by extended clients.
    local count = C_SkillInfo and C_SkillInfo.GetNumSkillLines and C_SkillInfo.GetNumSkillLines() or 0
    for index = 1, count do
        local ok, returnedName, _, _, _, _, _, returnedSkillLine = pcall(getLegacyProfessionInfo, index)
        if ok and (returnedSkillLine == skillLineID or (wantedName ~= "" and Normalize(returnedName) == wantedName)) then
            return index
        end
    end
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

local function BuildDebugProfessions()
    local found = {}
    for _, entry in ipairs(DEBUG_PRIMARY_PROFESSIONS) do
        found[#found + 1] = {
            professionType = entry.professionType,
            skillLineID = nil,
            professionIndex = nil,
            name = entry.name,
            rank = 250,
            maxRank = 500,
            debug = true,
        }
    end
    return found
end

-- Scan learned lines and keep one entry per primary profession type.
local function ScanExtraProfessions()
    if debugMode then
        extraProfessions = BuildDebugProfessions()
        return
    end

    BuildProfessionSkillLineSets()
    local foundByType = {}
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
                foundByType[professionType] = true
                found[#found + 1] = {
                    professionType = professionType,
                    skillLineID = GetCanonicalSkillLineID(skillLineID, info),
                    professionIndex = GetLegacyProfessionIndexBySkillLine(skillLineID, professionName),
                    name = professionName,
                    rank = rank,
                    maxRank = maxRank,
                }
            end
        end
    end

    table.sort(found, function(left, right)
        return left.name:lower() < right.name:lower()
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
    if profession and profession.debug then
        SetCustomSelection(self)
        print("|cff55ff55Extra Profession Tabs:|r Debug Tab for " .. (profession.name or "profession") .. ".")
        return
    end
    if not profession or not C_TradeSkillUI or not C_TradeSkillUI.OpenTradeSkill then
        print("|cffff5555Extra Profession Tabs:|r This Client does not Expose \"C_TradeSkillUI.OpenTradeSkill\".")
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
        print("|cffff5555Extra Profession Tabs:|r Could not Open " .. profession.name .. " (Skill ID: " .. profession.skillLineID .. ").")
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
    if InCombatLockdown() then return end
    EnsureRail(professionsFrame)
    PositionRailAfterNativeTabs()
    if (not debugMode and #extraProfessions <= 2) or not nativeTabTemplate then return end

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
-- Profession book: lay out extra primary cards and native secondary cards.
local bookProfessionFrames = {}
local maxBookProfessionCardIndex = 2
local hookedBookFrames = setmetatable({}, { __mode = "k" })
local hookedBookPages = setmetatable({}, { __mode = "k" })

local function HasProfessionCards(frame)
    return frame and frame.PrimaryProfession1 and frame.PrimaryProfession2
end

local function FindProfessionBookContent(root, depth, seen)
    if not root or depth < 0 or seen[root] then return nil end
    seen[root] = true

    local content = root.ProfessionsContentFrame
    if HasProfessionCards(content) then
        return root, content
    end
    if HasProfessionCards(root) then
        return (root.GetParent and root:GetParent()) or root, root
    end

    if root.GetChildren then
        for _, child in ipairs({ root:GetChildren() }) do
            local book, childContent = FindProfessionBookContent(child, depth - 1, seen)
            if book and childContent then return book, childContent end
        end
    end
end

local function ResolveProfessionBookContent()
    local roots = { professionsFrame, _G.ProfessionsBookFrame, _G.ProfessionsFrame }
    local seen = {}
    for _, root in ipairs(roots) do
        local book, content = FindProfessionBookContent(root, 5, seen)
        if book and content then return book, content end
    end
end

-- Our own bookkeeping. Nothing below ever writes into Blizzard's tables or frames
-- (book, content, native cards): Blizzard's Update() reads content.PrimaryProfessionN
-- directly, so a value planted there taints that code path and later trips
-- "attempt to compare ... secret number ... tainted by ExtraProfessionTabs".
local bookScrollStates = setmetatable({}, { __mode = "k" })
local secondaryCards = {}
local pendingRefresh = false
local reportedMessages = {}

-- Same order and artwork as Blizzard's SecondaryProfession1..3 (cooking, fishing, first aid).
local SECONDARY_CARDS = {
    { atlas = "Profession-overview-card-generic-cooking", header = "PROFESSIONS_COOKING", missing = "PROFESSIONS_COOKING_MISSING" },
    { atlas = "Profession-overview-card-generic-fishing", header = "PROFESSIONS_FISHING", missing = "PROFESSIONS_FISHING_MISSING" },
    { atlas = "Profession-overview-card-generic-firstaid", header = "PROFESSIONS_FIRST_AID", missing = "PROFESSIONS_FIRST_AID_MISSING" },
}

local function ReportOnce(message)
    if reportedMessages[message] then return end
    reportedMessages[message] = true
    print("|cffff5555Extra Profession Tabs:|r " .. message)
end

-- We draw our own scrollbar and hide Blizzard's: it is driven only by the range we
-- compute, so the thumb always agrees with the mouse wheel and the real content height.
local function PushScrollBar(state)
    local frame = state.frame
    if not frame then return end
    local maximum = math.max(0, state.maxScroll or 0)
    local current = math.min(frame:GetVerticalScroll() or 0, maximum)
    local viewport = math.max(1, frame:GetHeight() or 1)
    state.updatingBar = true
    if state.helper then
        -- The helper's range is exactly the content range, so Blizzard's own scrollbar
        -- (look, hover, drag, thumb size) is right without any special handling.
        state.helperChild:SetSize(1, viewport + maximum)
        state.helper:UpdateScrollChildRect()
        state.helper:SetVerticalScroll(current)
    elseif state.customBar then
        local bar = state.customBar
        bar:SetMinMaxValues(0, maximum)
        bar:SetValue(current)
        local trackHeight = math.max(1, bar:GetHeight() or 1)
        local thumbHeight = math.max(24, math.min(trackHeight, trackHeight * viewport / (viewport + maximum)))
        state.thumb:SetHeight(thumbHeight)
        bar:SetShown(maximum > 0.5)
    end
    state.updatingBar = false
end

local function CreateCustomScrollBar(state, parent)
    local bar = CreateFrame("Slider", nil, parent)
    bar:SetOrientation("VERTICAL")
    bar:SetWidth(8)
    bar:SetPoint("TOPLEFT", state.frame, "TOPRIGHT", 3, -5)
    bar:SetPoint("BOTTOMLEFT", state.frame, "BOTTOMRIGHT", 3, 5)
    bar:SetFrameLevel(state.frame:GetFrameLevel() + 3)

    local track = bar:CreateTexture(nil, "BACKGROUND")
    track:SetAllPoints(bar)
    track:SetColorTexture(0, 0, 0, 0.35)

    local thumb = bar:CreateTexture(nil, "OVERLAY")
    thumb:SetColorTexture(0.8, 0.8, 0.8, 0.55)
    thumb:SetSize(8, 40)
    bar:SetThumbTexture(thumb)
    bar:SetValueStep(1)
    bar:EnableMouse(true)
    bar:SetMinMaxValues(0, 0)
    bar:SetValue(0)

    state.customBar = bar
    state.thumb = thumb
    bar:SetScript("OnValueChanged", function(_, value)
        if state.updatingBar then return end
        state.frame:SetVerticalScroll(math.min(value, state.maxScroll or value))
    end)
end

local function EnsureBookScroll(book, content)
    local state = bookScrollStates[book]
    if state then return state end

    -- A secure holder lets Blizzard's own state driver hide our cards in combat (an addon
    -- may not hide/move frames that contain secure spell buttons once combat has started).
    local holderOk, holder = pcall(CreateFrame, "Frame", nil, book, "SecureHandlerStateTemplate")
    if not holderOk then holder = nil end
    if holder then
        holder:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
        holder:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, 0)
        holder:SetFrameLevel(content:GetFrameLevel() + 1)
    end

    local scrollFrame = CreateFrame("ScrollFrame", nil, holder or book, "ScrollFrameTemplate")
    scrollFrame:ClearAllPoints()
    -- Keep the book header outside the scroll viewport.
    scrollFrame:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -30)
    -- Leave room for the Forever scrollbar inside the content frame.
    scrollFrame:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", -20, 11)
    scrollFrame:SetFrameLevel(content:GetFrameLevel() + 2)

    local scrollBar = scrollFrame.ScrollBar
    if scrollBar then
        scrollBar:ClearAllPoints()
        -- Align the Forever scrollbar top-to-bottom with the scrollframe.
        scrollBar:SetPoint("TOPLEFT", scrollFrame, "TOPRIGHT", -2.5, -5)
        scrollBar:SetPoint("BOTTOMLEFT", scrollFrame, "BOTTOMRIGHT", -2.5, 5)
    end

    local scrollChild = CreateFrame("Frame", nil, scrollFrame)
    scrollChild:SetPoint("TOPLEFT", scrollFrame, "TOPLEFT", 0, 0)
    scrollChild:SetWidth(math.max(1, scrollFrame:GetWidth()))
    scrollFrame:SetScrollChild(scrollChild)

    state = { holder = holder, frame = scrollFrame, child = scrollChild, content = content, scrollBar = scrollBar, maxScroll = 0 }
    bookScrollStates[book] = state

    if scrollBar then
        scrollBar:SetAlpha(0)
        scrollBar:EnableMouse(false)
        scrollBar:Hide()
        scrollBar:HookScript("OnShow", function(self) self:Hide() end)
    end

    -- Helper: a second, empty Blizzard scroll frame whose range we set to exactly the
    -- content range. Its stock scrollbar is the one the player sees and drags.
    local helperOk, helper = pcall(CreateFrame, "ScrollFrame", nil, holder or book, "ScrollFrameTemplate")
    if helperOk and helper and helper.ScrollBar then
        helper:ClearAllPoints()
        helper:SetPoint("TOPRIGHT", scrollFrame, "TOPRIGHT", 0, 0)
        helper:SetPoint("BOTTOMRIGHT", scrollFrame, "BOTTOMRIGHT", 0, 0)
        helper:SetWidth(1)
        helper:SetFrameLevel(scrollFrame:GetFrameLevel() + 3)
        helper:EnableMouse(false)
        local helperChild = CreateFrame("Frame", nil, helper)
        helperChild:SetPoint("TOPLEFT", helper, "TOPLEFT", 0, 0)
        helperChild:SetSize(1, 1)
        helper:SetScrollChild(helperChild)
        helper.ScrollBar:ClearAllPoints()
        helper.ScrollBar:SetPoint("TOPLEFT", scrollFrame, "TOPRIGHT", -2.5, -5)
        helper.ScrollBar:SetPoint("BOTTOMLEFT", scrollFrame, "BOTTOMRIGHT", -2.5, 5)
        state.helper, state.helperChild = helper, helperChild
        -- Dragging Blizzard's bar scrolls the real frame.
        helper:HookScript("OnVerticalScroll", function(_, offset)
            if state.updatingBar then return end
            state.updatingBar = true
            scrollFrame:SetVerticalScroll(math.max(0, math.min(offset or 0, state.maxScroll or 0)))
            state.updatingBar = false
        end)
    else
        CreateCustomScrollBar(state, holder or book)
    end

    scrollFrame:EnableMouseWheel(true)
    if scrollFrame.SetPropagateMouseWheel then scrollFrame:SetPropagateMouseWheel(true) end
    scrollFrame:SetScript("OnMouseWheel", function(self, delta)
        local current = self:GetVerticalScroll() or 0
        local maximum = state.maxScroll or self:GetVerticalScrollRange() or 0
        self:SetVerticalScroll(math.max(0, math.min(maximum, current - (delta * 48))))
    end)
    -- The scrollbar can report a taller range than the content; never scroll past the cards.
    scrollFrame:HookScript("OnVerticalScroll", function(self, offset)
        local maximum = state.maxScroll
        if maximum and (offset or 0) > maximum + 0.5 then
            self:SetVerticalScroll(maximum)
        end
        if state.helper then
            if not state.updatingBar then
                state.updatingBar = true
                state.helper:SetVerticalScroll(math.min(self:GetVerticalScroll() or 0, state.maxScroll or 0))
                state.updatingBar = false
            end
        elseif not state.updatingBar then
            PushScrollBar(state)
        end
    end)
    -- Blizzard's scroll code resets the bar's range whenever the frame's range changes;
    -- put ours back right after it.
    scrollFrame:HookScript("OnScrollRangeChanged", function()
        PushScrollBar(state)
    end)
    scrollFrame:Show()
    return state
end

-- Fill a card's rank bar from the legacy profession data (the same data Blizzard's
-- FormatProfession reads), in case C_TradeSkillUI has nothing for this profession.
-- Blizzard's rank bar picks its custom per-profession fill from the profession identity in the
-- info table it is given, so look up Blizzard's own record for this profession by name.
local function ResolveProfessionStyle(name)
    local wanted = Normalize(name or "")
    if wanted == "" then return nil, nil end
    local professionEnum
    if Enum and Enum.Profession then
        for key, value in pairs(Enum.Profession) do
            if Normalize(key) == wanted then professionEnum = value break end
        end
    end
    local skillLine
    if professionEnum and C_TradeSkillUI and C_TradeSkillUI.GetProfessionSkillLineID then
        local ok, id = pcall(C_TradeSkillUI.GetProfessionSkillLineID, professionEnum)
        if ok then skillLine = id end
    end
    return professionEnum, skillLine
end

-- Fill a card's rank bar from explicit values (merged with Blizzard's data when it has any).
-- force = true always shows the given numbers (debug mode).
local function ApplyRankBarValues(card, rank, maxRank, modifier, skillLine, name, textFormat, force)
    local bar = card.StatusBar
    if not bar then return end
    rank, maxRank = rank or 0, maxRank or 0

    local professionEnum, styleSkillLine = ResolveProfessionStyle(name)
    skillLine = skillLine or styleSkillLine

    local info
    if skillLine and C_TradeSkillUI and C_TradeSkillUI.GetProfessionInfoBySkillLineID then
        local ok, result = pcall(C_TradeSkillUI.GetProfessionInfoBySkillLineID, skillLine)
        if ok and type(result) == "table" then info = result end
    end
    info = info or {}
    if force or ((info.skillLevel or 0) == 0 and (info.maxSkillLevel or 0) == 0) then
        info.skillLevel, info.maxSkillLevel, info.skillModifier = rank, maxRank, modifier or 0
    end
    info.profession = info.profession or professionEnum
    info.professionID = info.professionID or skillLine
    info.professionName = info.professionName or name

    if bar.Update then pcall(bar.Update, bar, info) end
    if bar.SetMinMaxValues and bar.SetValue then
        pcall(function()
            bar:SetMinMaxValues(0, math.max(1, maxRank))
            bar:SetValue(rank)
        end)
    end
    bar:Show()

    local rankText = FindStatusBarRankText(bar, rank, maxRank)
    if not rankText and bar.CreateFontString then
        rankText = bar._eptRankText or bar:CreateFontString(nil, "OVERLAY", "TextStatusBarText")
    end
    if rankText then
        bar._eptRankText = rankText
        rankText:ClearAllPoints()
        rankText:SetPoint("CENTER", bar, "CENTER", 0, 0)
        if textFormat == "named" and name then
            rankText:SetText(string.format("%s %d/%d", name, rank, maxRank))
        else
            rankText:SetText(string.format("%d/%d", rank, maxRank))
        end
        rankText:Show()
    end
end

local function ApplySecondaryRankBar(card, professionIndex)
    if not (professionIndex and _G.GetProfessionInfo) then return end
    local name, _, rank, maxRank, _, _, skillLine, modifier = _G.GetProfessionInfo(professionIndex)
    ApplyRankBarValues(card, rank, maxRank, modifier, skillLine, name)
end

-- Debug cards: run Blizzard's own FormatProfession on one of the character's REAL profession
-- slots (this sets up the card art, spell buttons, name, rank bar and hides the "missing
-- profession" text exactly like a real card), then re-skin it as the fake profession.
local function GetRealProfessionIndexes()
    local list = {}
    if _G.GetProfessions then
        local values = { _G.GetProfessions() }
        for slot = 1, 5 do
            if values[slot] then list[#list + 1] = values[slot] end
        end
    end
    return list
end

local function FormatDebugBase(book, formatter, card, slot)
    local real = GetRealProfessionIndexes()
    if formatter and #real > 0 then
        local ok = pcall(formatter, book, card, real[((slot - 1) % #real) + 1])
        if ok then return true end
    end
    -- No real profession to borrow: at least hide the "missing profession" placeholder text.
    if card.missingHeader then card.missingHeader:Hide() end
    if card.missingText then card.missingText:Hide() end
    return false
end

local function SetDebugIcon(card, icon)
    local button = card.SpellButton1
    if not button then return end
    local texture = button.IconTexture or button.iconTexture or button.Icon
    if texture and texture.SetTexture and icon then texture:SetTexture(icon) end
    if button.Show then button:Show() end
end

local function ApplyDebugPrimaryCard(book, formatter, card, profession, slot)
    FormatDebugBase(book, formatter, card, slot)
    if card.ProfessionName and card.ProfessionName.SetText then
        card.ProfessionName:SetText(profession.name or "")
    end
    if card.Background and card.Background.SetAtlas then
        local atlas = "Profession-overview-Card-" .. (profession.name or "")
        if not (C_Texture and C_Texture.GetAtlasInfo) or C_Texture.GetAtlasInfo(atlas) then
            pcall(card.Background.SetAtlas, card.Background, atlas)
        end
    end
    SetDebugIcon(card, ICONS[profession.professionType])
    ApplyRankBarValues(card, profession.rank or 250, profession.maxRank or 500, 0, nil, profession.name, "named", true)
end

local function ApplyDebugSecondaryCard(book, formatter, card, definition, slot)
    FormatDebugBase(book, formatter, card, slot)
    if card.ProfessionName and card.ProfessionName.SetText then
        card.ProfessionName:SetText(definition.name or "")
    end
    -- Background keeps the per-slot generic atlas set when the card was created.
    SetDebugIcon(card, definition.icon)
    ApplyRankBarValues(card, 250, 500, 0, nil, definition.name, nil, true)
end

local function CreatePrimaryCard(parent)
    return CreateFrame("Frame", nil, parent, "PrimaryProfessionTemplate")
end

local function CreateSecondaryCard(parent, definition)
    local card = CreateFrame("Frame", nil, parent, "SecondaryProfessionTemplate")
    if card.Background and card.Background.SetAtlas then
        pcall(card.Background.SetAtlas, card.Background, definition.atlas, true)
    end
    if card.missingHeader then card.missingHeader:SetText(_G[definition.header] or "") end
    if card.missingText then card.missingText:SetText(_G[definition.missing] or "") end
    return card
end

local function NativeCards(content)
    local cards = {}
    for index = 1, 2 do cards[#cards + 1] = content["PrimaryProfession" .. index] end
    for index = 1, 3 do cards[#cards + 1] = content["SecondaryProfession" .. index] end
    return cards
end

-- In combat Blizzard's default cards are shown and ours hidden; afterwards it flips back.
-- This is done by Blizzard's secure state-driver code, so combat lockdown does not block it.
local function EnableCombatSwap(state, content)
    if state.swapActive or not (state.holder and _G.RegisterStateDriver) then return end
    state.swapActive = true
    RegisterStateDriver(state.holder, "visibility", "[combat] hide; show")
    for _, native in pairs(NativeCards(content)) do
        RegisterStateDriver(native, "visibility", "[combat] show; hide")
    end
end

local function DisableCombatSwap(state, content)
    if not state.swapActive then return end
    state.swapActive = false
    UnregisterStateDriver(state.holder, "visibility")
    state.holder:Hide()
    for _, native in pairs(NativeCards(content)) do
        UnregisterStateDriver(native, "visibility")
        native:Show()
    end
end

-- Make the scrollbar's own range match the content so the thumb reaches the bottom exactly
-- where the cards end. Layout settles a moment later, so correct it in a few small steps.
local function SyncScrollRange(state, target)
    state.targetRange = target
    if state.syncing or not (C_Timer and C_Timer.After) then return end
    state.syncing = true
    local function step(remaining)
        C_Timer.After(0.1, function()
            if InCombatLockdown() then state.syncing = false return end
            local frame, child = state.frame, state.child
            frame:UpdateScrollChildRect()
            local diff = (frame:GetVerticalScrollRange() or 0) - state.targetRange
            if math.abs(diff) >= 1 and remaining > 0 then
                child:SetHeight(math.max(1, child:GetHeight() - diff))
                step(remaining - 1)
                return
            end
            state.syncing = false
            state.maxScroll = state.targetRange
            if (frame:GetVerticalScroll() or 0) > state.maxScroll then
                frame:SetVerticalScroll(state.maxScroll)
            end
            PushScrollBar(state)
        end)
    end
    step(3)
end

local function RefreshBookProfessionPanelsUnsafe()
    if not professionsFrame then return end
    -- Leave Blizzard's UI completely alone in combat; refresh once combat ends.
    if InCombatLockdown() then
        pendingRefresh = true
        return
    end
    local book, content = ResolveProfessionBookContent()
    if not (book and content and content.PrimaryProfession1 and content.PrimaryProfession2) then return end
    local formatter = book and (book.FormatProfession or (ProfessionsBookFrameMixin and ProfessionsBookFrameMixin.FormatProfession))
    if not debugMode and not formatter then return end

    if not debugMode and #extraProfessions <= 2 then
        local existing = bookScrollStates[book]
        if existing then
            DisableCombatSwap(existing, content)
            if existing.frame then existing.frame:Hide() end
        end
        for index = 1, maxBookProfessionCardIndex do
            local card = bookProfessionFrames[index]
            if card then card:Hide() end
        end
        for _, card in ipairs(secondaryCards) do
            if card then card:Hide() end
        end
        return
    end

    local state = EnsureBookScroll(book, content)
    EnableCombatSwap(state, content)
    local scrollFrame = state.frame
    local scrollChild = state.child
    scrollFrame:Show()
    local viewportWidth = math.max(1, scrollFrame:GetWidth())
    scrollChild:SetWidth(viewportWidth)
    local primaryCardWidth = viewportWidth * 0.975
    local primaryCardInset = (viewportWidth - primaryCardWidth) / 2
    local primaryCardGap = 5
    local previous
    local primaryStyleText
    local primaryCards = {}

    -- Native cards are only hidden: never reparented, replaced or written to.
    for index = 1, 2 do
        local nativeCard = content["PrimaryProfession" .. index]
        if nativeCard then nativeCard:Hide() end
    end
    for index = 1, 3 do
        local nativeCard = content["SecondaryProfession" .. index]
        if nativeCard then nativeCard:Hide() end
    end

    for index, profession in ipairs(extraProfessions) do
        local card = bookProfessionFrames[index]
        if not card then
            card = CreatePrimaryCard(scrollChild)
            bookProfessionFrames[index] = card
        end
        maxBookProfessionCardIndex = math.max(maxBookProfessionCardIndex, index)
        primaryCards[index] = card

        card:SetWidth(primaryCardWidth)
        card:ClearAllPoints()
        if previous then
            card:SetPoint("TOPLEFT", previous, "BOTTOMLEFT", 0, primaryCardGap)
        else
            card:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", primaryCardInset, 0)
        end
        card:Show()
        previous = card

        if profession.debug then
            ApplyDebugPrimaryCard(book, formatter, card, profession, index)
        else
            local ok, err = pcall(formatter, book, card, profession.professionIndex)
            if not ok then
                card:Hide()
                ReportOnce("Could not format " .. profession.name .. " in the professions book: " .. tostring(err))
            end
            if book.UpdateStatusBar then
                pcall(book.UpdateStatusBar, book, card, profession.rank or 0, profession.maxRank or 0, 0)
            end
        end

        local statusBar = card.StatusBar
        if statusBar then
            local rankText = FindStatusBarRankText(statusBar, profession.rank or 0, profession.maxRank or 0)
            if not rankText and statusBar.CreateFontString then
                rankText = statusBar:CreateFontString(nil, "OVERLAY", "TextStatusBarText")
            end
            if rankText then
                if primaryStyleText and rankText ~= primaryStyleText then
                    CopyFontStringStyle(primaryStyleText, rankText)
                else
                    primaryStyleText = rankText
                end
                statusBar._eptRankText = rankText
                rankText:ClearAllPoints()
                rankText:SetPoint("CENTER", statusBar, "CENTER", 0, 0)
                rankText:SetText(string.format("%s %d/%d", profession.name, profession.rank or 0, profession.maxRank or 0))
                rankText:Show()
            end
            statusBar:Show()
        end
    end

    for index = #extraProfessions + 1, maxBookProfessionCardIndex do
        local card = bookProfessionFrames[index]
        if card then card:Hide() end
    end

    -- Secondary cards: our own copies of Blizzard's three, filled the way Blizzard's
    -- Update() does it (GetProfessions() returns prof1, prof2, firstaid, fishing, cooking).
    local secondaryIndexes = {}
    if _G.GetProfessions then
        local _, _, firstAidIndex, fishingIndex, cookingIndex = _G.GetProfessions()
        secondaryIndexes[1], secondaryIndexes[2], secondaryIndexes[3] = cookingIndex, fishingIndex, firstAidIndex
    end

    local secondaryTotalWidth = viewportWidth * 0.975
    local secondaryWidth = secondaryTotalWidth / #SECONDARY_CARDS
    local secondaryInset = (viewportWidth - secondaryTotalWidth) / 2
    local lastPrimary = primaryCards[#primaryCards]
    local secondaryHeight = 0
    local previousSecondary
    for slot, definition in ipairs(SECONDARY_CARDS) do
        local card = secondaryCards[slot]
        if not card then
            card = CreateSecondaryCard(scrollChild, definition)
            secondaryCards[slot] = card
        end
        card:SetWidth(secondaryWidth)
        card:ClearAllPoints()
        if previousSecondary then
            card:SetPoint("TOPLEFT", previousSecondary, "TOPRIGHT", 0, 0)
        else
            card:SetPoint("TOPLEFT", lastPrimary, "BOTTOMLEFT", secondaryInset - primaryCardInset, -5)
        end
        card:Show()
        previousSecondary = card

        if debugMode then
            ApplyDebugSecondaryCard(book, formatter, card, DEBUG_SECONDARY_CARDS[slot], slot)
        else
            -- A nil index makes Blizzard show its own "not learned" text for that slot.
            local ok, err = pcall(formatter, book, card, secondaryIndexes[slot])
            if not ok then
                ReportOnce("Could not format secondary profession slot " .. slot .. ": " .. tostring(err))
            end
            if ok then pcall(ApplySecondaryRankBar, card, secondaryIndexes[slot]) end
        end
        secondaryHeight = math.max(secondaryHeight, card:GetHeight() or 0)
    end

    local primaryStackHeight = 0
    for _, card in ipairs(primaryCards) do
        primaryStackHeight = primaryStackHeight + (card:GetHeight() or 142)
    end
    primaryStackHeight = primaryStackHeight - ((#primaryCards - 1) * primaryCardGap)
    local contentHeight = primaryStackHeight + 5 + secondaryHeight
    scrollChild:SetHeight(math.max(1, contentHeight))
    scrollFrame:SetScrollChild(scrollChild)
    scrollFrame:UpdateScrollChildRect()
    local viewportHeight = math.max(1, scrollFrame:GetHeight())
    local nativeRange = math.max(0, scrollChild:GetHeight() - viewportHeight)
    local actualRange = math.max(0, scrollFrame:GetVerticalScrollRange() or 0)
    state.maxScroll = math.min(nativeRange, actualRange)
    scrollFrame:SetVerticalScroll(math.min(scrollFrame:GetVerticalScroll() or 0, state.maxScroll))
    PushScrollBar(state)
    SyncScrollRange(state, nativeRange)
end

-- Never let a layout error break the profession window; say what failed (once) instead.
local function RefreshBookProfessionPanels()
    local ok, err = pcall(RefreshBookProfessionPanelsUnsafe)
    if not ok then
        ReportOnce("Layout failed: " .. tostring(err))
    end
end
-- Reapply layout when the book or its content changes size or appears.
local function HookBookPanels()
    local book, content = ResolveProfessionBookContent()
    if book and not hookedBookFrames[book] then
        hookedBookFrames[book] = true
        if book.HookScript then
            book:HookScript("OnShow", function()
                if professionsFrame and professionsFrame:IsShown() then
                    RefreshBookProfessionPanels()
                end
            end)
            book:HookScript("OnSizeChanged", function()
                if professionsFrame and professionsFrame:IsShown() then
                    RefreshBookProfessionPanels()
                end
            end)
        end
    end
    if content and not hookedBookPages[content] then
        hookedBookPages[content] = true
        if content.HookScript then
            content:HookScript("OnSizeChanged", function()
                if professionsFrame and professionsFrame:IsShown() then
                    RefreshBookProfessionPanels()
                end
            end)
        end
    end
end

local function UpdateRailVisibility()
    if not professionsFrame then return end
    if not debugMode and #extraProfessions <= 2 then
        if rail then rail:Hide() end
        return
    end
    if professionsFrame:IsShown() then
        if InCombatLockdown() then
            -- Do nothing to the UI in combat; PLAYER_REGEN_ENABLED picks this up.
            pendingRefresh = true
        else
            RefreshButtons()
            HookBookPanels()
            RefreshBookProfessionPanels()
        end
        if rail then rail:Show() end
    elseif rail then
        rail:Hide()
    end
end
local function AttachToProfessionsFrame()
    local frame = _G[FRAME_NAME]
    if not frame or frame == professionsFrame then
        return
    end
    if InCombatLockdown() then
        pendingRefresh = true
        return
    end

    professionsFrame = frame
    EnsureRail(professionsFrame)
    rail:SetFrameLevel((professionsFrame:GetFrameLevel() or 1) + 20)
    PositionRailAfterNativeTabs()
    HookBookPanels()
    professionsFrame:HookScript("OnShow", UpdateRailVisibility)
    professionsFrame:HookScript("OnHide", function()
        rail:Hide()
    end)

    if professionsFrame:IsShown() then
        UpdateRailVisibility()
    end
end

local function RefreshNow()
    ScanExtraProfessions()
    -- Leave Blizzard's UI untouched until a third primary profession is learned.
    if not debugMode and #extraProfessions <= 2 then return end
    if InCombatLockdown() then
        pendingRefresh = true
        return
    end
    AttachToProfessionsFrame()
    if professionsFrame then UpdateRailVisibility() end
end

-- Debounce scans triggered by skill changes and profession-window events.
local function QueueRefresh()
    if scanQueued then return end
    scanQueued = true
    local delay = C_Timer and C_Timer.After or function(_, callback) callback() end
    delay(0.25, function()
        scanQueued = false
        RefreshNow()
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
watcher:RegisterEvent("PLAYER_REGEN_DISABLED")
watcher:SetScript("OnEvent", function(_, event, loadedAddon)
    WatchProfessionWindow()
    if event == "ADDON_LOADED" and loadedAddon ~= ADDON_NAME then return end
    if event == "PLAYER_REGEN_DISABLED" then
        -- Blizzard's UI takes over for the fight; rebuild ours when it ends.
        pendingRefresh = true
        return
    end
    if event == "PLAYER_REGEN_ENABLED" then
        if not pendingRefresh then return end
        pendingRefresh = false
    end
    QueueRefresh()
end)

SLASH_EXTRAPROFESSIONTABS1 = "/ept"
SLASH_EXTRAPROFESSIONTABS2 = "/extraprofessiontabs"
SlashCmdList.EXTRAPROFESSIONTABS = function(msg)
    local command = Normalize(msg or "")
    if command == "debug" then
        debugMode = not debugMode
        ScanExtraProfessions()
        if not professionsFrame then
            print("|cff55ff55Extra Profession Tabs:|r Debug Mode " .. (debugMode and "ENABLED" or "DISABLED") .. ".")
            return
        end
        if debugMode then
            pendingRefresh = false
            AttachToProfessionsFrame()
            if professionsFrame then
                UpdateRailVisibility()
                if rail then rail:Show() end
            end
            print("|cff55ff55Extra Profession Tabs:|r Debug Mode is ENABLED. Showing all Primary and Secondary Professions at Rank 250/500.")
        else
            pendingRefresh = false
            ScanExtraProfessions()
            AttachToProfessionsFrame()
            if professionsFrame then UpdateRailVisibility() end
            print("|cff55ff55Extra Profession Tabs:|r Debug Mode is DISABLED. Restored real Profession Data.")
        end
        return
    end

    print("|cff55ff55Extra Profession Tabs:|r /ept debug - Toggle fake Cards/Tabs for all Primary and Secondary Professions at Rank 250/500.")
end