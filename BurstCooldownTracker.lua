local ADDON_NAME = ...

-- ===========================================================================
-- BurstCooldownTracker — VISUAL LAYER ONLY
-- ---------------------------------------------------------------------------
-- All domain logic (spell tables, spec/known filtering, trinket detection,
-- buff scanning, cooldown reading) has been removed on purpose. What remains is
-- a reusable icon-row widget with three visual states, ready to be driven by
-- real logic in a future iteration.
--
-- How future logic plugs in:
--   BCT:SetData({
--       { texture = <fileID/path>, state = "ready"|"active"|"cooldown",
--         remaining = <sec>, cdStart = <GetTime>, cdDuration = <sec> },
--       ...
--   })
--   BCT:Render()   -- re-apply per-icon visuals from BCT.data (cheap, no relayout)
--
-- States:
--   "ready"    — bright icon, no timer, no glow
--   "active"   — bright icon + animated glow + timer (a buff is up)
--   "cooldown" — desaturated icon + cooldown swipe + timer
-- ===========================================================================

local BCT = {}
_G.BurstCooldownTracker = BCT
BCT.data = {}     -- current entries being displayed (see SetData)

-- ===========================================================================
-- KNOWN ITEMS DATABASE
-- ---------------------------------------------------------------------------
-- Auto-fill values for recognised burst sources. Anything NOT listed here still
-- works — the player just types the Buff Spell ID (and Hidden CD for procs) in
-- /bct config, and it's remembered per character.
--
-- Trinkets — matched by a substring of the item NAME. PvP trinkets are named
-- "<season> Gladiator's Badge/Insignia of <type>"; the buff spellID is the same
-- across ALL seasons for a given type, so we match on the "Badge of <type>" /
-- "Insignia of <type>" part and ignore the season prefix. Fields:
--   pat      = substring to match in the item name
--   buff     = spellID of the buff the item grants (shown while active)
--   apiCd    = true if it has a real on-use cooldown (read from the trinket slot);
--              omit for proc trinkets (they use the manual hidden ICD instead)
--   cooldown = hidden internal cooldown in seconds (proc items only)
--   group    = items sharing a group share ONE bar slot
--   prio     = within a group, lower = primary (shown by default / when all on CD)
--
-- Enchants (embroideries / tinkers) — matched by a substring of a tooltip line.
--   Fields: pat (match text), name (display), buff, cooldown.
-- ===========================================================================
local KNOWN_ITEMS = {
    -- on-use "Badge of <type>" (groups with Synapse); buff same across seasons
    { pat = "Badge of Conquest",     buff = 126690, group = "onuse", prio = 1, apiCd = true },  -- Strength
    { pat = "Badge of Dominance",    buff = 126683, group = "onuse", prio = 1, apiCd = true },  -- Intellect
    { pat = "Badge of Victory",      buff = 126679, group = "onuse", prio = 1, apiCd = true },  -- Agility
    -- proc "Insignia of <type>" (own slot, hidden ICD)
    { pat = "Insignia of Conquest",  buff = 126707, cooldown = 55 },  -- Strength
    { pat = "Insignia of Dominance", buff = 126705, cooldown = 55 },  -- Intellect
    { pat = "Insignia of Victory",   buff = 126700, cooldown = 55 },  -- Agility
}

local KNOWN_ENCHANTS = {
    { pat = "Swordguard Embroidery", name = "Swordguard Embroidery", buff = 125489, cooldown = 55 },
    { pat = "Darkglow Embroidery",   name = "Darkglow Embroidery",   buff = 125488, cooldown = 55 },
    { pat = "Lightweave Embroidery", name = "Lightweave Embroidery", cooldown = 55 },
    { pat = "Synapse Springs",       name = "Synapse Springs" },   -- on-use tinker (API cd)
    { pat = "Phase Fingers",         name = "Phase Fingers" },     -- on-use tinker (API cd)
}

-- Trinkets to NEVER track (not burst — CC-break / defensive PvP trinkets).
-- Matched by a substring of the item name.
local IGNORED_ITEMS = {
    "Gladiator's Emblem",
    "Gladiator's Medallion",
}


-- ---------------------------------------------------------------------------
-- SavedVariables defaults (visual/layout only)
-- ---------------------------------------------------------------------------
-- Everything is stored PER CHARACTER: a different toon can have different
-- trinkets equipped, a different Synapse Springs stat variant, and its own bar
-- size / position. anchor: LEFT = grow right, CENTER = both ways, RIGHT = left.
local DEFAULTS = {
    iconSize = 40,
    spacing  = 4,
    locked   = false,
    shown    = true,
    anchor   = "LEFT",
    x = 0, y = 150,
}

-- Bump when the saved-settings layout changes; drives migration in InitDB.
local DB_VERSION = 2

-- ID-list helpers: the Buff Spell ID / Stacks Buff ID fields accept several
-- spellIDs separated by commas, because the same ability can appear under a
-- different spellID depending on context (notably PvP/arena variants). We match
-- ANY listed id. Parsing is tolerant of spaces around commas and drops blanks,
-- zeros and duplicates.
local function ParseIDList(str)
    local out = {}
    if not str then return out end
    for tok in tostring(str):gmatch("[^,]+") do
        local n = tonumber((tok:gsub("%s", "")))
        if n and n > 0 then
            n = math.floor(n)
            local dup = false
            for _, e in ipairs(out) do if e == n then dup = true; break end end
            if not dup then out[#out + 1] = n end
        end
    end
    return out
end

local function FormatIDList(list)
    if type(list) ~= "table" then return "" end
    return table.concat(list, ", ")
end

local function InitDB()
    BurstCooldownTrackerDB = BurstCooldownTrackerDB or {}
    local root = BurstCooldownTrackerDB
    root.chars = root.chars or {}
    local key = (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
    local db = root.chars[key]
    if not db then db = {}; root.chars[key] = db end
    for k, v in pairs(DEFAULTS) do
        if db[k] == nil then db[k] = v end
    end
    -- per-item settings, keyed by item/enchant:
    --   db.items[key] = { enabled, buffSpellID, cooldown, grouped }
    db.items = db.items or {}
    -- custom user-added spells: db.spells[spellID] = { enabled, buffSpellID, stackBuffID }
    db.spells = db.spells or {}

    -- migrate single-ID buff/stack fields (number) to ID lists (table) — v2, so
    -- existing profiles keep working after the multi-ID update. Idempotent: a
    -- value that is already a table is left untouched.
    if (db.schema or 1) < DB_VERSION then
        local function toList(v)
            if type(v) == "table" then return v end
            if type(v) == "number" and v > 0 then return { v } end
            return {}
        end
        for _, s in pairs(db.items) do
            s.buffSpellID = toList(s.buffSpellID)
            s.stackBuffID = toList(s.stackBuffID)
        end
        for _, s in pairs(db.spells) do
            s.buffSpellID = toList(s.buffSpellID)
            s.stackBuffID = toList(s.stackBuffID)
        end
        db.schema = DB_VERSION
    end

    BCT.db = db
    BCT.pos = db   -- position fields (anchor/x/y) live on the per-character db
end

-- ---------------------------------------------------------------------------
-- Anchor frame + a pool of icon buttons
-- ---------------------------------------------------------------------------
local anchor
local icons = {}

local function CreateAnchor()
    anchor = CreateFrame("Frame", "BurstCooldownTrackerAnchor", UIParent)
    anchor:SetSize(DEFAULTS.iconSize, DEFAULTS.iconSize)
    anchor:SetMovable(true)
    anchor:EnableMouse(true)
    anchor:RegisterForDrag("LeftButton")
    anchor:SetScript("OnDragStart", function(self)
        if not BCT.db.locked then self:StartMoving() end
    end)
    anchor:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        -- store the anchor-point position relative to screen center, then re-anchor
        -- so the bar keeps growing in the configured direction
        local cx, cy = UIParent:GetCenter()
        local p = BCT.pos.anchor or "LEFT"
        local px
        if p == "RIGHT" then px = self:GetRight()
        elseif p == "CENTER" then px = (self:GetLeft() + self:GetRight()) / 2
        else px = self:GetLeft() end
        BCT.pos.x = px - cx
        BCT.pos.y = (self:GetTop() + self:GetBottom()) / 2 - cy
        BCT:ApplyPosition()
    end)
end

local function CreateIcon(index)
    local size = BCT.db.iconSize
    local btn = CreateFrame("Frame", "BurstCooldownTrackerIcon" .. index, anchor)
    btn:SetSize(size, size)

    btn.tex = btn:CreateTexture(nil, "ARTWORK")
    btn.tex:SetAllPoints()
    btn.tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)   -- trim default icon border

    btn.cd = CreateFrame("Cooldown", nil, btn, "CooldownFrameTemplate")
    btn.cd:SetAllPoints()
    btn.cd:SetHideCountdownNumbers(true)          -- hide Blizzard's own numbers
    btn.cd.noCooldownCount = true                 -- opt out of OmniCC (we draw our own text)

    -- overlay frame above the cooldown swipe, so the timer text stays on top of
    -- the darkened shrinking region instead of being covered by it
    btn.overlay = CreateFrame("Frame", nil, btn)
    btn.overlay:SetAllPoints()
    btn.overlay:SetFrameLevel(btn.cd:GetFrameLevel() + 5)

    btn.text = btn.overlay:CreateFontString(nil, "OVERLAY", "NumberFontNormalLarge")
    btn.text:SetPoint("CENTER")

    -- small white stack counter in the bottom-right corner
    btn.stackText = btn.overlay:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
    btn.stackText:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2, 2)
    btn.stackText:SetTextColor(1, 1, 1)
    btn.stackText:SetDrawLayer("OVERLAY", 7)

    -- thin black border
    btn.border = btn:CreateTexture(nil, "BACKGROUND")
    btn.border:SetPoint("TOPLEFT", -1, 1)
    btn.border:SetPoint("BOTTOMRIGHT", 1, -1)
    btn.border:SetColorTexture(0, 0, 0, 1)

    -- animated glow shown in the "active" state
    btn.glow = btn:CreateTexture(nil, "OVERLAY", nil, 1)
    btn.glow:SetTexture("Interface\\SpellActivationOverlay\\IconAlert")
    btn.glow:SetTexCoord(0.00781250, 0.50781250, 0.27734375, 0.52734375)
    btn.glow:SetBlendMode("ADD")
    btn.glow:SetVertexColor(1, 0.9, 0.3)
    btn.glow:Hide()

    local ag = btn.glow:CreateAnimationGroup()
    ag:SetLooping("REPEAT")
    local a1 = ag:CreateAnimation("Alpha")
    a1:SetFromAlpha(1); a1:SetToAlpha(0.3); a1:SetDuration(0.5); a1:SetOrder(1)
    local a2 = ag:CreateAnimation("Alpha")
    a2:SetFromAlpha(0.3); a2:SetToAlpha(1); a2:SetDuration(0.5); a2:SetOrder(2)
    btn.glowAnim = ag

    btn.text:SetDrawLayer("OVERLAY", 7)           -- keep number above the glow
    return btn
end

-- ---------------------------------------------------------------------------
-- Visual state machine
-- ---------------------------------------------------------------------------
local function FormatTime(remaining)
    if remaining >= 60 then
        return string.format("%dm", math.ceil(remaining / 60))
    end
    return string.format("%d", math.ceil(remaining))
end

-- Transition an icon between the three visual states (only on change).
local function SetState(btn, state)
    if btn.state == state then return end
    btn.state = state
    if state == "active" then
        btn.glow:Show()
        btn.glowAnim:Play()
        btn.tex:SetDesaturated(false)
        btn.tex:SetVertexColor(1, 1, 1)
        btn.text:SetTextColor(0.3, 1, 0.3)
    else
        btn.glowAnim:Stop()
        btn.glow:Hide()
        if state == "cooldown" then
            btn.tex:SetDesaturated(true)
            btn.tex:SetVertexColor(0.6, 0.6, 0.6)
            btn.text:SetTextColor(1, 0.85, 0.4)
        else -- ready
            btn.tex:SetDesaturated(false)
            btn.tex:SetVertexColor(1, 1, 1)
        end
    end
end

-- Integer "display key" for a remaining time: it only changes when the shown
-- text would change (whole seconds under a minute, whole minutes above). Used to
-- skip the string.format + SetText churn on the 10 Hz OnUpdate when nothing the
-- player can see has actually changed.
local function TimerKey(remaining)
    if not remaining or remaining <= 0 then return nil end
    if remaining >= 60 then return -math.ceil(remaining / 60) end   -- negative = minutes bucket
    return math.ceil(remaining)
end

-- Apply one entry's visuals to its icon button.
local function ApplyIconState(btn, e)
    if e.texture and e.texture ~= btn._tex then   -- displayed item can change (merged slots)
        btn.tex:SetTexture(e.texture)
        btn._tex = e.texture
    end
    SetState(btn, e.state or "ready")

    -- buff / cooldown timer (center) — only rebuild the string when it changes,
    -- so a running cooldown doesn't allocate a new string 10x/second
    local key = TimerKey(e.remaining)
    if key ~= btn._timerKey then
        btn._timerKey = key
        btn.text:SetText(key and FormatTime(e.remaining) or "")
    end

    -- stack count: small, white, bottom-right corner (same cache treatment)
    local stacks = (e.stacks and e.stacks > 0) and e.stacks or nil
    if stacks ~= btn._stackVal then
        btn._stackVal = stacks
        btn.stackText:SetText(stacks and tostring(stacks) or "")
    end

    if e.state == "cooldown" and e.cdStart and e.cdDuration then
        if btn.cdStart ~= e.cdStart then
            btn.cd:SetCooldown(e.cdStart, e.cdDuration)
            btn.cdStart = e.cdStart
        end
    elseif btn.cdStart then
        btn.cd:Clear()
        btn.cdStart = nil
    end
end

-- ---------------------------------------------------------------------------
-- Layout + render
-- ---------------------------------------------------------------------------
local function LayoutIcons()
    local size, spacing = BCT.db.iconSize, BCT.db.spacing
    local n = #BCT.data
    anchor:SetSize(math.max(1, n * size + math.max(0, n - 1) * spacing), size)

    for i = 1, n do
        local e = BCT.data[i]
        local btn = icons[i]
        if not btn then
            btn = CreateIcon(i)
            icons[i] = btn
        end
        btn:SetSize(size, size)
        btn:ClearAllPoints()
        btn:SetPoint("LEFT", anchor, "LEFT", (i - 1) * (size + spacing), 0)

        -- scale glow overhang + timer font to the icon size
        local inset = math.floor(size * 0.45)
        btn.glow:ClearAllPoints()
        btn.glow:SetPoint("TOPLEFT", -inset, inset)
        btn.glow:SetPoint("BOTTOMRIGHT", inset, -inset)
        btn.text:SetFont("Fonts\\FRIZQT__.TTF", math.floor(size * 0.55), "OUTLINE")
        btn.stackText:SetFont("Fonts\\FRIZQT__.TTF", math.floor(size * 0.34), "OUTLINE")

        btn.tex:SetTexture(e.texture)
        btn._tex = e.texture
        btn.cd:Clear()
        btn.cdStart = nil
        btn.state = nil          -- force SetState to re-apply on next render
        btn.text:SetText("")
        btn.stackText:SetText("")
        btn._timerKey = nil      -- reset timer/stack caches (see ApplyIconState)
        btn._stackVal = nil
        btn:Show()
    end

    for i = n + 1, #icons do     -- hide leftovers from a previous, longer set
        icons[i].glowAnim:Stop()
        icons[i].glow:Hide()
        icons[i]:Hide()
    end
end

-- Re-apply per-icon visuals from BCT.data (cheap; no relayout).
function BCT:Render()
    for i = 1, #self.data do
        if icons[i] then ApplyIconState(icons[i], self.data[i]) end
    end
end

-- Replace the whole displayed set and render it.
--   entries: array of { texture, state, remaining, cdStart, cdDuration }
function BCT:SetData(entries)
    self.data = entries or {}
    LayoutIcons()
    self:Render()
end

function BCT:SetIconSize(n)
    self.db.iconSize = math.max(16, math.min(128, math.floor(n)))
    LayoutIcons()
    self:Render()
end

function BCT:ApplyVisibility()
    if self.db.shown then anchor:Show() else anchor:Hide() end
end

function BCT:ApplyPosition()
    anchor:ClearAllPoints()
    -- the row grows away from its anchor edge: LEFT->right, RIGHT->left, CENTER->both
    local p = self.pos.anchor or "LEFT"
    anchor:SetPoint(p, UIParent, "CENTER", self.pos.x, self.pos.y)
end

-- ---------------------------------------------------------------------------
-- Slash commands
-- ---------------------------------------------------------------------------
local function Print(msg)
    print("|cff00ff00BurstCooldownTracker|r: " .. msg)
end

-- ---------------------------------------------------------------------------
-- Iteration 1: read equipped trinkets + cloak (tailoring) and glove
-- (engineering) enchants, and print them to chat.
-- ---------------------------------------------------------------------------
local SLOT_GLOVES, SLOT_BACK, SLOT_TRINKET1, SLOT_TRINKET2 = 10, 15, 13, 14

-- hidden tooltip used to read enchant text off equipped items
local scanTip
local function GetScanTip()
    if not scanTip then
        scanTip = CreateFrame("GameTooltip", "BCTScanTooltip", nil, "GameTooltipTemplate")
        scanTip:SetOwner(WorldFrame, "ANCHOR_NONE")
    end
    return scanTip
end

-- enchantID currently on an equipped item (nil if none), parsed from its link:
--   |...|Hitem:itemID:ENCHANTID:...|h[name]|h|r
local function GetSlotEnchantID(slot)
    local link = GetInventoryItemLink("player", slot)
    if not link then return nil end
    local id = tonumber(link:match("item:%d+:(%d+)"))
    if id and id > 0 then return id end
    return nil
end

-- best-effort readable enchant name: the first green (enchant-coloured) line of
-- the item's tooltip
local function GetSlotEnchantText(slot)
    local tip = GetScanTip()
    tip:ClearLines()
    if not tip:SetInventoryItem("player", slot) then return nil end
    for i = 2, tip:NumLines() do
        local fs = _G["BCTScanTooltipTextLeft" .. i]
        local text = fs and fs:GetText()
        if text and text ~= "" then
            local r, g, b = fs:GetTextColor()
            if g and g > 0.7 and r < 0.5 and b < 0.5 then
                return text
            end
        end
    end
    return nil
end

local function ReportEnchant(label, slot)
    local id = GetSlotEnchantID(slot)
    if id then
        Print(string.format("%s: %s |cff888888(enchantID %d)|r",
            label, GetSlotEnchantText(slot) or "enchanted", id))
    else
        Print(label .. ": |cff888888no enchant|r")
    end
end

function BCT:ReportEquipment()
    Print("=== equipment ===")
    Print("Trinket 1: " .. (GetInventoryItemLink("player", SLOT_TRINKET1) or "|cff888888none|r"))
    Print("Trinket 2: " .. (GetInventoryItemLink("player", SLOT_TRINKET2) or "|cff888888none|r"))
    ReportEnchant("Cloak (tailoring)", SLOT_BACK)
    ReportEnchant("Gloves (engineering)", SLOT_GLOVES)

    -- current buffs — proc a trinket/enchant, then read its Buff Spell ID here
    Print("=== current buffs (id / name) ===")
    if UnitBuff then
        local i = 1
        while true do
            local nm, _, _, _, _, _, _, _, _, sid = UnitBuff("player", i)
            if not nm then break end
            print(string.format("  |cffffff00%s|r / %s", tostring(sid), nm))
            i = i + 1
        end
    end
end

-- ---------------------------------------------------------------------------
-- Iteration 2: detect the player's burst items and expose a settings panel to
-- toggle tracking and correct each item's buff spellID / duration / cooldown.
-- ---------------------------------------------------------------------------

local function KnownItem(name)
    if not name then return nil end
    for _, k in ipairs(KNOWN_ITEMS) do
        if name:find(k.pat, 1, true) then return k end
    end
end

local function IsIgnoredItem(name)
    if not name then return false end
    for _, pat in ipairs(IGNORED_ITEMS) do
        if name:find(pat, 1, true) then return true end
    end
    return false
end

-- Scan an item's tooltip for a known enchant name -> displayName, buffSpellID.
local function MatchKnownEnchant(slot)
    local tip = GetScanTip()
    tip:ClearLines()
    if not tip:SetInventoryItem("player", slot) then return nil end
    for i = 2, tip:NumLines() do
        local fs = _G["BCTScanTooltipTextLeft" .. i]
        local text = fs and fs:GetText()
        if text then
            for _, k in ipairs(KNOWN_ENCHANTS) do
                if text:find(k.pat, 1, true) then return k.name, k.buff, k.cooldown end
            end
        end
    end
    return nil
end

-- True if the equipped item has an on-use effect (its own OR from an enchant such
-- as an engineering tinker). Detected by the localized "Use:" tooltip prefix
-- (ITEM_SPELL_TRIGGER_ONUSE), so it works regardless of client language and even
-- when GetItemSpell doesn't report an enchant-granted use.
local function SlotHasUseEffect(slot)
    local useStr = ITEM_SPELL_TRIGGER_ONUSE   -- localized "Use:"
    if not useStr or useStr == "" then return false end
    local tip = GetScanTip()
    tip:ClearLines()
    if not tip:SetInventoryItem("player", slot) then return false end
    for i = 2, tip:NumLines() do
        local fs = _G["BCTScanTooltipTextLeft" .. i]
        local text = fs and fs:GetText()
        if text and text:find(useStr, 1, true) then return true end
    end
    return false
end

local function SpellName(id)
    if not id then return nil end
    if GetSpellInfo then return (GetSpellInfo(id)) end
    if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(id) end
end

local function SpellIcon(id)
    if not id then return nil end
    if GetSpellTexture then local t = GetSpellTexture(id); if t then return t end end
    if GetSpellInfo then return (select(3, GetSpellInfo(id))) end
end

-- Profession skillLine IDs (language-independent, unlike localized names).
local SKILL_ENGINEERING, SKILL_TAILORING = 202, 197
local function HasSkillLine(skillLineID)
    local p1, p2 = GetProfessions()
    local function is(idx)
        if not idx then return false end
        local _, _, _, _, _, _, skillLine = GetProfessionInfo(idx)
        return skillLine == skillLineID
    end
    return is(p1) or is(p2)
end

-- Detect the burst items currently equipped. Returns a fresh descriptor list.
local function DetectItems()
    local list = {}

    local function addTrinket(slot)
        local itemID = GetInventoryItemID and GetInventoryItemID("player", slot)
        if not itemID then return end
        local name, _, _, _, _, _, _, _, _, icon = GetItemInfo(itemID)
        if IsIgnoredItem(name) then return end   -- CC-break / defensive PvP trinket, not burst
        local ki = KnownItem(name)
        local guessBuff = ki and ki.buff
        local hasUse = false
        if GetItemSpell then
            local useName, sid = GetItemSpell(itemID)   -- on-use effect (nil for a pure proc trinket)
            hasUse = useName ~= nil
            if not guessBuff then guessBuff = sid end
        end
        list[#list + 1] = {
            key = "item:" .. itemID, source = "trinket", slot = slot, itemID = itemID,
            name = name or ("Item " .. itemID),
            icon = icon or GetInventoryItemTexture("player", slot),
            guessBuff = guessBuff,
            apiCdSlot = (hasUse or (ki and ki.apiCd)) and slot or nil,   -- on-use trinket -> real API cooldown
            group = ki and ki.group, prio = ki and ki.prio,
            defaultCooldown = ki and ki.cooldown,   -- proc trinket hidden ICD default
        }
    end

    -- Profession-locked proc enchant (tailoring embroidery / engineering tinker).
    -- Only tracked when the player has that profession AND the item is enchanted;
    -- the buff itself need not be active at scan time. apiCdSlot is set for on-use
    -- enchants (engineering tinker) whose cooldown the API exposes.
    local function addEnchant(slot, source, skillLine, label, defaultBuff, apiCdSlot, group, prio, requireUse)
        if not HasSkillLine(skillLine) then return end
        local enchID = GetSlotEnchantID(slot)
        if not enchID then return end   -- no enchant in the slot at all
        local knownName, knownBuff, knownCd = MatchKnownEnchant(slot)

        local useBuff
        if requireUse then
            -- an engineering tinker is ON-USE; a plain glove enchant (or an empty
            -- socket / no enhancement) is not a burst source, so require a use effect.
            -- Accept if ANY of: the item reports an on-use (GetItemSpell), a known
            -- tinker name matched, or the tooltip has a localized "Use:" line (the
            -- reliable, language-independent signal for an enchant-granted use).
            local link = GetInventoryItemLink("player", slot)
            local useName, useID
            if link and GetItemSpell then useName, useID = GetItemSpell(link) end
            if not useName and not knownName and not SlotHasUseEffect(slot) then return end
            useBuff = useID
        end

        list[#list + 1] = {
            key = "ench:" .. enchID, source = source, slot = slot, enchantID = enchID,
            name = knownName,                -- may be nil; resolved from the buff at display time
            label = label,
            icon = GetInventoryItemTexture("player", slot),   -- the gear piece's own icon
            guessBuff = knownBuff or useBuff or defaultBuff,
            defaultCooldown = knownCd,       -- proc enchant hidden ICD default (e.g. embroidery 55s)
            apiCdSlot = apiCdSlot,
            group = group, prio = prio,
        }
    end

    addTrinket(SLOT_TRINKET1)
    addTrinket(SLOT_TRINKET2)
    addEnchant(SLOT_BACK,   "cloak",  SKILL_TAILORING,   "Tailoring embroidery", nil,   nil,        nil,     nil)       -- proc embroidery
    addEnchant(SLOT_GLOVES, "gloves", SKILL_ENGINEERING, "Engineering tinker",   96228, SLOT_GLOVES, "onuse", 2, true)  -- on-use tinker only

    -- custom user-added spells (cooldown read from GetSpellCooldown)
    for spellID, s in pairs(BCT.db.spells) do
        list[#list + 1] = {
            key = "spell:" .. spellID, source = "spell", spellID = spellID,
            name = SpellName(spellID) or ("Spell " .. spellID),
            icon = SpellIcon(spellID),
            guessBuff = type(s.buffSpellID) == "table" and s.buffSpellID[1] or s.buffSpellID,
            spellCd = spellID,
        }
    end

    return list
end

-- Fetch (or lazily create) the saved settings for a detected item.
local function GetItemSettings(entry)
    if entry.source == "spell" then
        local s = BCT.db.spells[entry.spellID]
        if not s then
            s = { enabled = true, buffSpellID = entry.guessBuff and { entry.guessBuff } or {}, stackBuffID = {} }
            BCT.db.spells[entry.spellID] = s
        end
        s.buffSpellID = s.buffSpellID or {}
        s.stackBuffID = s.stackBuffID or {}
        return s
    end
    local s = BCT.db.items[entry.key]
    if not s then
        s = { enabled = true, buffSpellID = entry.guessBuff and { entry.guessBuff } or {},
              stackBuffID = {}, cooldown = entry.defaultCooldown or 0 }
        BCT.db.items[entry.key] = s
    else
        s.buffSpellID = s.buffSpellID or {}
        s.stackBuffID = s.stackBuffID or {}
        -- backfill newly-known defaults without clobbering user edits
        if #s.buffSpellID == 0 and entry.guessBuff then s.buffSpellID = { entry.guessBuff } end
        if (s.cooldown == nil or s.cooldown == 0) and entry.defaultCooldown then s.cooldown = entry.defaultCooldown end
    end
    return s
end

-- ---------------------------------------------------------------------------
-- Settings panel (Settings canvas API, with legacy fallback)
-- ---------------------------------------------------------------------------
local configPanel, configCards, configEmptyText, configSizeSlider = nil, {}, nil, nil
local configAnchorRadios = nil
local configScroll, configContent = nil, nil

local function UpdateBuffIcon(card)
    local list = card.settings and card.settings.buffSpellID
    local id = type(list) == "table" and list[1] or nil   -- icon from the first listed id
    local tex = id and GetSpellTexture and GetSpellTexture(id)
    card.buffIcon:SetTexture(tex or "Interface\\Icons\\INV_Misc_QuestionMark")
end

local function CreateLabeledEdit(card, labelText, x, width, allowList)
    local label = card:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    label:SetPoint("TOPLEFT", x, -44)
    label:SetText(labelText)
    local eb = CreateFrame("EditBox", nil, card, "InputBoxTemplate")
    eb:SetSize(width, 20)
    eb:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 4, -2)
    eb:SetAutoFocus(false)
    if allowList then
        eb:SetMaxLetters(64)          -- comma-separated list of spellIDs (no SetNumeric: commas/spaces allowed)
    else
        eb:SetNumeric(true)
        eb:SetMaxLetters(9)
    end
    eb:SetScript("OnEscapePressed", eb.ClearFocus)
    eb:SetScript("OnEnterPressed", eb.ClearFocus)
    eb.label = label
    return eb
end

local function CreateCard(index)
    local card = CreateFrame("Frame", nil, configContent, "BackdropTemplate")
    card:SetSize(560, 90)
    card:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1,
    })
    card:SetBackdropColor(1, 1, 1, 0.05)
    card:SetBackdropBorderColor(0.4, 0.4, 0.4, 0.8)

    -- item icon (in the list)
    card.icon = card:CreateTexture(nil, "ARTWORK")
    card.icon:SetSize(40, 40)
    card.icon:SetPoint("TOPLEFT", 10, -8)
    card.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    -- simple 2px gray border: a solid backing 2px larger than the icon
    card.iconBorder = card:CreateTexture(nil, "BACKGROUND")
    card.iconBorder:SetColorTexture(0.4, 0.4, 0.4, 1)
    card.iconBorder:SetPoint("TOPLEFT", card.icon, "TOPLEFT", -2, 2)
    card.iconBorder:SetPoint("BOTTOMRIGHT", card.icon, "BOTTOMRIGHT", 2, -2)

    card.name = card:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    card.name:SetPoint("TOPLEFT", card.icon, "TOPRIGHT", 10, -2)
    card.name:SetPoint("RIGHT", card, "RIGHT", -110, 0)
    card.name:SetJustifyH("LEFT")
    card.name:SetWordWrap(false)

    -- track toggle
    card.track = CreateFrame("CheckButton", nil, card, "UICheckButtonTemplate")
    card.track:SetSize(24, 24)
    card.track:SetPoint("TOPRIGHT", -8, -8)
    card.trackLabel = card:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    card.trackLabel:SetPoint("RIGHT", card.track, "LEFT", -2, 0)
    card.trackLabel:SetText("Track")
    card.track:SetScript("OnClick", function(btn)
        if card.settings then card.settings.enabled = btn:GetChecked() and true or false end
    end)

    -- editable fields
    card.buffID = CreateLabeledEdit(card, "Buff Spell ID", 60, 108, true)
    card.buffID:SetScript("OnTextChanged", function(box)
        if not card.settings then return end
        card.settings.buffSpellID = ParseIDList(box:GetText())
        UpdateBuffIcon(card)
    end)

    -- hidden-CD field: only shown for proc items; on-use items read the API cooldown.
    -- shares its slot with the Stacks field (mutually exclusive: proc vs spell)
    card.cd = CreateLabeledEdit(card, "Hidden CD (s)", 180, 80)
    card.cd:SetScript("OnTextChanged", function(box)
        if card.settings then card.settings.cooldown = tonumber(box:GetText()) or 0 end
    end)
    -- buff icon (in the item's settings area) — larger, vertically centered
    card.buffIcon = card:CreateTexture(nil, "ARTWORK")
    card.buffIcon:SetSize(44, 44)
    card.buffIcon:SetPoint("LEFT", card, "LEFT", 320, -16)   -- lower, aligned with the fields (clears the title)
    card.buffIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    -- simple 2px gray border: a solid backing 2px larger than the buff preview
    card.buffIconBorder = card:CreateTexture(nil, "BACKGROUND")
    card.buffIconBorder:SetColorTexture(0.4, 0.4, 0.4, 1)
    card.buffIconBorder:SetPoint("TOPLEFT", card.buffIcon, "TOPLEFT", -2, 2)
    card.buffIconBorder:SetPoint("BOTTOMRIGHT", card.buffIcon, "BOTTOMRIGHT", 2, -2)

    -- show the buff's icon on the bar instead of the item/gear icon (sits under
    -- the buff-icon preview: "use THIS icon on the bar")
    card.useBuffIcon = CreateFrame("CheckButton", nil, card, "UICheckButtonTemplate")
    card.useBuffIcon:SetSize(22, 22)
    card.useBuffIcon:SetPoint("TOPRIGHT", -8, -34)   -- right edge, under the Track toggle
    card.useBuffIconLabel = card:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    card.useBuffIconLabel:SetPoint("RIGHT", card.useBuffIcon, "LEFT", -2, 0)   -- label to the left
    card.useBuffIconLabel:SetText("Show buff icon on bar")
    card.useBuffIcon:SetScript("OnClick", function(btn)
        if card.settings then card.settings.useBuffIcon = btn:GetChecked() and true or false end
    end)

    -- "group with the primary" toggle (only shown for a secondary group member)
    card.group = CreateFrame("CheckButton", nil, card, "UICheckButtonTemplate")
    card.group:SetSize(24, 24)
    card.group:SetPoint("TOPRIGHT", -8, -60)   -- right edge, under the "Show buff icon" toggle
    card.groupLabel = card:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    card.groupLabel:SetPoint("RIGHT", card.group, "LEFT", -2, 0)   -- label to the left
    card.groupLabel:SetText("Group with Badge")
    card.group:SetScript("OnClick", function(btn)
        if card.settings then card.settings.grouped = btn:GetChecked() and true or false end
    end)

    -- optional stack-count aura (e.g. Tigereye Brew charges) — shown for spells only
    card.stackLabel = card:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    card.stackLabel:SetPoint("TOPLEFT", 180, -44)
    card.stackLabel:SetText("Stacks Buff ID")
    card.stack = CreateFrame("EditBox", nil, card, "InputBoxTemplate")
    card.stack:SetSize(110, 20)
    card.stack:SetPoint("TOPLEFT", card.stackLabel, "BOTTOMLEFT", 4, -2)
    card.stack:SetAutoFocus(false); card.stack:SetMaxLetters(64)   -- comma-separated list
    card.stack:SetScript("OnEscapePressed", card.stack.ClearFocus)
    card.stack:SetScript("OnEnterPressed", card.stack.ClearFocus)
    card.stack:SetScript("OnTextChanged", function(box)
        if card.settings then card.settings.stackBuffID = ParseIDList(box:GetText()) end
    end)

    -- remove button (only for custom user-added spells)
    card.remove = CreateFrame("Button", nil, card, "UIPanelButtonTemplate")
    card.remove:SetSize(40, 18)
    card.remove:SetPoint("BOTTOMLEFT", 12, 8)   -- under the item/spell icon
    card.remove:SetText("Del")
    card.remove:SetScript("OnClick", function()
        local e = card.entry
        if e and e.source == "spell" then
            BCT.db.spells[e.spellID] = nil
            BCT:RefreshConfig()
        end
    end)
    card.remove:Hide()

    return card
end

function BCT:RefreshConfig()
    if not configPanel then return end
    if configSizeSlider then configSizeSlider:SetValue(self.db.iconSize) end   -- sync with /bct size
    if configAnchorRadios then
        for _, rb in ipairs(configAnchorRadios) do rb:SetChecked(rb.value == (self.pos.anchor or "LEFT")) end
    end
    local items = DetectItems()

    for i, entry in ipairs(items) do
        local card = configCards[i]
        if not card then card = CreateCard(i); configCards[i] = card end
        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", configContent, "TOPLEFT", 4, -4 - (i - 1) * 100)
        card:Show()

        local s = GetItemSettings(entry)
        card.entry, card.settings = entry, s

        card.icon:SetTexture(entry.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
        card.name:SetText(entry.name or SpellName(s.buffSpellID[1]) or entry.label or "?")
        card.track:SetChecked(s.enabled ~= false)

        -- hide the Buff Spell ID field when the buff is just the ability itself
        -- (a single id equal to the spell); show it (editable) once the user adds
        -- alternate ids, e.g. an arena variant of the active buff
        if entry.spellID and #s.buffSpellID == 1 and s.buffSpellID[1] == entry.spellID then
            card.buffID:Hide(); card.buffID.label:Hide()
        else
            card.buffID.label:Show(); card.buffID:Show()
            card.buffID:SetText(FormatIDList(s.buffSpellID))
        end

        if entry.apiCdSlot or entry.spellCd then
            -- on-use item / spell: cooldown comes from the API, no manual field
            card.cd:Hide(); card.cd.label:Hide()
        else
            -- proc item: manual hidden ICD
            card.cd.label:Show(); card.cd:Show()
            card.cd:SetText((s.cooldown and s.cooldown > 0) and tostring(s.cooldown) or "")
        end

        -- stack-count field only for custom spells (items don't have stacks)
        if entry.source == "spell" then
            card.stackLabel:Show(); card.stack:Show()
            card.stack:SetText(FormatIDList(s.stackBuffID))
        else
            card.stackLabel:Hide(); card.stack:Hide()
        end

        -- grouping toggle only for a secondary group member (e.g. gloves + Conquest)
        if entry.group and (entry.prio or 1) > 1 then
            card.group:Show(); card.groupLabel:Show()
            card.group:SetChecked(s.grouped ~= false)
        else
            card.group:Hide(); card.groupLabel:Hide()
        end

        -- "use buff icon on the bar" toggle — only meaningful when a buff id exists
        if #s.buffSpellID > 0 then
            card.useBuffIcon:Show(); card.useBuffIconLabel:Show()
            card.useBuffIcon:SetChecked(s.useBuffIcon and true or false)
        else
            card.useBuffIcon:Hide(); card.useBuffIconLabel:Hide()
        end

        -- remove button for custom spells only
        if entry.source == "spell" then card.remove:Show() else card.remove:Hide() end
        UpdateBuffIcon(card)
    end
    for i = #items + 1, #configCards do configCards[i]:Hide() end
    if configEmptyText then configEmptyText:SetShown(#items == 0) end

    -- size the scroll content so the list scrolls
    if configContent and configScroll then
        configContent:SetWidth(configScroll:GetWidth())
        configContent:SetHeight(math.max(1, #items * 100 + 8))
    end
end

-- The character's active (non-passive) spellbook abilities, for the picker.
local function GetPlayerSpells()
    local out = {}
    if not (GetNumSpellTabs and GetSpellTabInfo and GetSpellBookItemInfo) then return out end
    local seen = {}
    for t = 1, GetNumSpellTabs() do
        local _, _, offset, numSpells, _, offspec = GetSpellTabInfo(t)
        offset, numSpells = offset or 0, numSpells or 0
        if (offspec or 0) == 0 then   -- active spec / general only
            for i = offset + 1, offset + numSpells do
                local stype, sid = GetSpellBookItemInfo(i, "spell")
                if stype == "SPELL" and sid and not seen[sid]
                   and not (IsPassiveSpell and IsPassiveSpell(i, "spell")) then
                    seen[sid] = true
                    -- keep only abilities with a real cooldown (burst-worthy); if the
                    -- cooldown API is missing, don't filter (show everything)
                    local include = true
                    if GetSpellBaseCooldown then
                        include = (GetSpellBaseCooldown(sid) or 0) > 1500
                    end
                    if include then
                        out[#out + 1] = {
                            id = sid,
                            name = (GetSpellBookItemName and GetSpellBookItemName(i, "spell")) or ("Spell " .. sid),
                            icon = SpellIcon(sid),
                        }
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b) return (a.name or "") < (b.name or "") end)
    return out
end

local function BuildConfigPanel()
    configPanel = CreateFrame("Frame", "BurstCooldownTrackerConfig", UIParent)
    configPanel.name = "Burst Cooldown Tracker"

    local title = configPanel:CreateFontString(nil, "ARTWORK", "GameFontNormalHuge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("Burst Cooldown Tracker")

    local sub = configPanel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
    sub:SetPoint("RIGHT", configPanel, "RIGHT", -16, 0)
    sub:SetJustifyH("LEFT")
    sub:SetText("Detected burst items. Toggle tracking and correct the buff spell ID / cooldown if auto-detection was wrong.")

    -- bar icon size slider
    configSizeSlider = CreateFrame("Slider", "BurstCooldownTrackerSizeSlider", configPanel, "OptionsSliderTemplate")
    configSizeSlider:SetPoint("TOPLEFT", 24, -86)
    configSizeSlider:SetWidth(220)
    configSizeSlider:SetMinMaxValues(16, 128)
    configSizeSlider:SetValueStep(2)
    configSizeSlider:SetObeyStepOnDrag(true)
    _G[configSizeSlider:GetName() .. "Low"]:SetText("16")
    _G[configSizeSlider:GetName() .. "High"]:SetText("128")
    local sliderText = _G[configSizeSlider:GetName() .. "Text"]
    sliderText:SetText("Bar icon size: " .. BCT.db.iconSize)
    configSizeSlider:SetValue(BCT.db.iconSize)
    configSizeSlider:SetScript("OnValueChanged", function(_, value)
        value = math.floor(value)
        sliderText:SetText("Bar icon size: " .. value)
        BCT:SetIconSize(value)
    end)

    -- bar anchor / grow direction
    local anchorLabel = configPanel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    anchorLabel:SetPoint("TOPLEFT", 24, -124)
    anchorLabel:SetText("Bar anchor:")
    configAnchorRadios = {}
    local opts = { { "LEFT", "Left" }, { "CENTER", "Center" }, { "RIGHT", "Right" } }
    local prev = anchorLabel
    for i, o in ipairs(opts) do
        local rb = CreateFrame("CheckButton", nil, configPanel, "UIRadioButtonTemplate")
        rb:SetPoint("LEFT", prev, "RIGHT", (i == 1) and 12 or 44, 0)
        rb.value = o[1]
        local lbl = configPanel:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
        lbl:SetPoint("LEFT", rb, "RIGHT", 2, 0)
        lbl:SetText(o[2])
        rb:SetScript("OnClick", function(self)
            BCT.pos.anchor = self.value
            for _, other in ipairs(configAnchorRadios) do other:SetChecked(other == self) end
            BCT:ApplyPosition()
        end)
        configAnchorRadios[i] = rb
        prev = lbl
    end

    -- add a custom spell: type a Spell ID, or pick one from your spellbook
    -- (its buff is the ability itself; cooldown read from the API)
    local addLabel = configPanel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    addLabel:SetPoint("TOPLEFT", 24, -166)
    addLabel:SetText("Add spell:")

    local function addSpellByID(sid)
        if not sid then return end
        local s = BCT.db.spells[sid] or { enabled = true }
        s.buffSpellID = { sid }        -- the ability's buff is itself (list of one)
        s.stackBuffID = s.stackBuffID or {}
        BCT.db.spells[sid] = s
        BCT:RefreshConfig()
    end

    local sidL = configPanel:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    sidL:SetPoint("TOPLEFT", 96, -156); sidL:SetText("Spell ID")
    local sidBox = CreateFrame("EditBox", nil, configPanel, "InputBoxTemplate")
    sidBox:SetSize(70, 20); sidBox:SetPoint("TOPLEFT", 100, -170)
    sidBox:SetAutoFocus(false); sidBox:SetNumeric(true); sidBox:SetMaxLetters(9)
    sidBox:SetScript("OnEscapePressed", sidBox.ClearFocus)
    local function doAddTyped()
        addSpellByID(tonumber(sidBox:GetText()))
        sidBox:SetText(""); sidBox:ClearFocus()
    end
    sidBox:SetScript("OnEnterPressed", doAddTyped)

    local addBtn = CreateFrame("Button", nil, configPanel, "UIPanelButtonTemplate")
    addBtn:SetSize(50, 22); addBtn:SetPoint("TOPLEFT", 176, -169)
    addBtn:SetText("Add")
    addBtn:SetScript("OnClick", doAddTyped)

    -- or pick a cooldown ability from the character's spellbook (scrollable list)
    local pickerBtn = CreateFrame("Button", nil, configPanel, "UIPanelButtonTemplate")
    pickerBtn:SetSize(200, 22); pickerBtn:SetPoint("TOPLEFT", 250, -168)
    pickerBtn:SetText("Pick a spell…")

    local pop = CreateFrame("Frame", nil, configPanel, "BackdropTemplate")
    pop:SetSize(220, 240)
    pop:SetPoint("TOPLEFT", pickerBtn, "BOTTOMLEFT", 0, -2)
    pop:SetFrameStrata("DIALOG")
    pop:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8",
                      edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    pop:SetBackdropColor(0, 0, 0, 0.95)
    pop:SetBackdropBorderColor(0.4, 0.4, 0.4, 1)
    pop:Hide()

    local popScroll = CreateFrame("ScrollFrame", nil, pop, "UIPanelScrollFrameTemplate")
    popScroll:SetPoint("TOPLEFT", 6, -6)
    popScroll:SetPoint("BOTTOMRIGHT", -26, 6)
    local popContent = CreateFrame("Frame", nil, popScroll)
    popContent:SetSize(1, 1)
    popScroll:SetScrollChild(popContent)
    popScroll:SetScript("OnMouseWheel", function(self, delta)
        local sb = self.ScrollBar or _G[(self:GetName() or "") .. "ScrollBar"]
        if sb then sb:SetValue(sb:GetValue() - delta * 30) end
    end)

    local popRows = {}
    local function populatePicker()
        local spells = {}
        local ok, res = pcall(GetPlayerSpells)
        if ok then spells = res end
        for i, sp in ipairs(spells) do
            local row = popRows[i]
            if not row then
                row = CreateFrame("Button", nil, popContent)
                row:SetHeight(20)
                row.ic = row:CreateTexture(nil, "ARTWORK")
                row.ic:SetSize(16, 16); row.ic:SetPoint("LEFT", 2, 0)
                row.ic:SetTexCoord(0.08, 0.92, 0.08, 0.92)
                row.tx = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
                row.tx:SetPoint("LEFT", row.ic, "RIGHT", 4, 0)
                row.tx:SetPoint("RIGHT", 0, 0)
                row.tx:SetJustifyH("LEFT")
                local hl = row:CreateTexture(nil, "HIGHLIGHT")
                hl:SetAllPoints(); hl:SetColorTexture(1, 1, 1, 0.2)
                row:SetScript("OnClick", function(self)
                    addSpellByID(self.spellID); pop:Hide()
                end)
                popRows[i] = row
            end
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 0, -(i - 1) * 20)
            row:SetPoint("RIGHT", popContent, "RIGHT", 0, 0)
            row.ic:SetTexture(sp.icon)
            row.tx:SetText(sp.name)
            row.spellID = sp.id
            row:Show()
        end
        for i = #spells + 1, #popRows do popRows[i]:Hide() end
        popContent:SetWidth(popScroll:GetWidth())
        popContent:SetHeight(math.max(1, #spells * 20))
    end

    pickerBtn:SetScript("OnClick", function()
        if pop:IsShown() then pop:Hide() else populatePicker(); pop:Show() end
    end)

    -- scrollable list of item/spell cards
    configScroll = CreateFrame("ScrollFrame", "BurstCooldownTrackerScroll", configPanel, "UIPanelScrollFrameTemplate")
    configScroll:SetPoint("TOPLEFT", 16, -206)
    configScroll:SetPoint("BOTTOMRIGHT", -30, 16)
    configContent = CreateFrame("Frame", nil, configScroll)
    configContent:SetSize(1, 1)
    configScroll:SetScrollChild(configContent)
    configScroll:SetScript("OnMouseWheel", function(self, delta)
        local sb = self.ScrollBar or _G[self:GetName() .. "ScrollBar"]
        if sb then sb:SetValue(sb:GetValue() - delta * 40) end
    end)

    configEmptyText = configContent:CreateFontString(nil, "ARTWORK", "GameFontDisableLarge")
    configEmptyText:SetPoint("TOPLEFT", 8, -8)
    configEmptyText:SetText("No burst items detected (no trinkets, cloak or glove enchant).")
    configEmptyText:Hide()

    configPanel:SetScript("OnShow", function() BCT:RefreshConfig() end)
    configPanel:SetScript("OnHide", function() BCT:RebuildTracking() end)   -- apply edits

    if Settings and Settings.RegisterCanvasLayoutCategory then
        local cat = Settings.RegisterCanvasLayoutCategory(configPanel, configPanel.name)
        Settings.RegisterAddOnCategory(cat)
        BCT.configCategory = cat
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(configPanel)
    end
end

function BCT:OpenConfig()
    if BCT.configCategory and Settings and Settings.OpenToCategory then
        Settings.OpenToCategory(BCT.configCategory:GetID())
    elseif InterfaceOptionsFrame_OpenToCategory and configPanel then
        InterfaceOptionsFrame_OpenToCategory(configPanel)   -- call twice (Blizzard quirk)
        InterfaceOptionsFrame_OpenToCategory(configPanel)
    else
        Print("settings UI unavailable")
    end
end

-- ---------------------------------------------------------------------------
-- Iteration 3: drive the tracking panel from the item settings.
--   * a tracked buff appears  -> "active" state, buff timer (real aura remaining)
--   * the buff fades          -> "cooldown" state, cooldown timer
-- The cooldown starts on the buff's rising edge (activation), so it runs
-- concurrently with the buff, matching how on-use items behave.
-- ---------------------------------------------------------------------------
local tracked = {}       -- parallel to BCT.data: per-icon tracking state
local trackBuffs = {}    -- spellID -> expiration (refreshed on UNIT_AURA)
local trackStacks = {}   -- spellID -> stack count
-- Player auras only change on UNIT_AURA, so re-scanning the whole buff list on
-- every 10 Hz tick is wasted CPU. This flag is raised by UNIT_AURA and consumed
-- by the tick, so we scan at most once per tick and skip it entirely when no
-- aura changed. Remaining times are still recomputed each tick from the cached
-- expiration, so the countdown stays smooth without re-scanning.
local buffsDirty = true

local function ScanTrackedBuffs()
    wipe(trackBuffs); wipe(trackStacks)
    if not UnitBuff then return end
    local i = 1
    while true do
        local name, _, count, _, _, expiration, _, _, _, spellID = UnitBuff("player", i)
        if not name then break end
        if spellID then
            trackBuffs[spellID] = expiration or 0
            trackStacks[spellID] = count or 0
        end
        i = i + 1
    end
end

-- Rebuild the tracked set from current equipment + saved settings (enabled items
-- that have a buff spellID), and hand one icon per item to the visual layer.
-- tracked is a list of "slots"; each slot has one or more members. Members that
-- share a group live on the same slot and are shown one at a time by priority.
function BCT:RebuildTracking()
    wipe(tracked)
    local slots, byGroup = {}, {}

    for _, entry in ipairs(DetectItems()) do
        local s = GetItemSettings(entry)
        -- custom spells track by their own cooldown even without a buff
        local trackable = (s.buffSpellID and #s.buffSpellID > 0) or entry.spellCd
        if s.enabled ~= false and trackable then
            -- optionally show the buff's icon on the bar instead of the item/gear
            -- icon (first buff id); fall back to the item icon if it won't resolve
            local barIcon = entry.icon
            if s.useBuffIcon and #s.buffSpellID > 0 then
                local btex = SpellIcon(s.buffSpellID[1])
                if btex then barIcon = btex end
            end
            local m = {
                icon        = barIcon,
                buffIDs     = s.buffSpellID,     -- list of buff spellIDs (match any)
                stackIDs    = s.stackBuffID,     -- list of stack-aura spellIDs (match any)
                apiCdSlot   = entry.apiCdSlot,   -- read real cooldown from this slot, or nil
                spellCd     = entry.spellCd,     -- read real cooldown from GetSpellCooldown, or nil
                icd         = s.cooldown or 0,   -- manual hidden ICD (proc items only)
                prio        = entry.prio or 1,
            }
            -- a secondary member joins its group only if grouping is enabled;
            -- otherwise it becomes its own independent bar slot
            local joinGroup = entry.group
            if entry.group and (entry.prio or 1) > 1 and s.grouped == false then
                joinGroup = nil
            end
            if joinGroup then
                local slot = byGroup[joinGroup]
                if not slot then
                    slot = { members = {} }
                    byGroup[joinGroup] = slot
                    slots[#slots + 1] = slot
                end
                slot.members[#slot.members + 1] = m
            else
                slots[#slots + 1] = { members = { m } }
            end
        end
    end

    -- order members within a grouped slot by priority (primary first)
    for _, slot in ipairs(slots) do
        if #slot.members > 1 then
            table.sort(slot.members, function(a, b) return (a.prio or 1) < (b.prio or 1) end)
        end
    end

    -- order slots: proc (manual hidden-ICD) first, then API-cooldown (item on-use /
    -- custom spell); a slot's type is its primary member's
    local procSlots, apiSlots = {}, {}
    for _, slot in ipairs(slots) do
        local m1 = slot.members[1]
        if m1.apiCdSlot or m1.spellCd then apiSlots[#apiSlots + 1] = slot else procSlots[#procSlots + 1] = slot end
    end
    for _, slot in ipairs(procSlots) do tracked[#tracked + 1] = slot end
    for _, slot in ipairs(apiSlots)  do tracked[#tracked + 1] = slot end

    local data = {}
    for i, slot in ipairs(tracked) do
        data[i] = { texture = slot.members[1].icon, state = "ready" }
    end
    self:SetData(data)
    buffsDirty = true   -- force a buff scan on the next tick for the new set
end

-- Cooldown for a tracked item -> start, duration (or nil when ready).
--   * on-use item (apiCdSlot) : real GetInventoryItemCooldown for that slot
--   * proc item               : manual hidden ICD, started on the buff's rising edge
local function TrackedCooldown(t, now)
    if t.apiCdSlot then
        local start, duration = GetInventoryItemCooldown("player", t.apiCdSlot)
        if start and start > 0 and duration and duration > 1.5 then
            return start, duration
        end
        return nil
    end
    if t.spellCd and GetSpellCooldown then
        local start, duration = GetSpellCooldown(t.spellCd)
        if start and start > 0 and duration and duration > 1.5 then
            return start, duration
        end
        return nil
    end
    if t.icd and t.icd > 0 and t.cdEnd and now < t.cdEnd then
        return t.cdEnd - t.icd, t.icd
    end
    return nil
end

-- Update one member's live state (active / cooldown / ready) in place.
local function UpdateMember(m, now)
    -- match ANY of the member's buff ids: the same ability can surface under a
    -- different spellID by context (e.g. arena/PvP variant) — take the first present
    local exp
    for _, id in ipairs(m.buffIDs) do
        local e = trackBuffs[id]
        if e ~= nil then exp = e; break end
    end
    local buffRemain = exp and (exp - now) or 0
    local buffUp = buffRemain > 0.05

    -- stack count of an optional secondary aura (e.g. Tigereye Brew charges) —
    -- likewise match any listed stack-aura id
    m.stacks = nil
    for _, id in ipairs(m.stackIDs) do
        local c = trackStacks[id]
        if c and c > 0 then m.stacks = c; break end
    end

    -- proc items only: start the manual ICD on the buff's rising edge
    if not m.apiCdSlot and buffUp and not m.buffWasUp and m.icd > 0 then
        m.cdEnd = now + m.icd
    end
    m.buffWasUp = buffUp

    if buffUp then
        m.state, m.remaining, m.cdStart, m.cdDuration = "active", buffRemain, nil, nil
        return
    end
    local start, duration = TrackedCooldown(m, now)
    if start and duration and (start + duration - now) > 0 then
        m.state, m.remaining, m.cdStart, m.cdDuration = "cooldown", start + duration - now, start, duration
    else
        m.state, m.remaining, m.cdStart, m.cdDuration = "ready", nil, nil, nil
    end
end

local trackAcc = 0
local function TrackingUpdate(_, elapsed)
    trackAcc = trackAcc + elapsed
    if trackAcc < 0.1 then return end
    trackAcc = 0
    if #tracked == 0 then return end

    if buffsDirty then          -- only re-scan the buff list when an aura changed
        ScanTrackedBuffs()
        buffsDirty = false
    end
    local now = GetTime()
    for i, slot in ipairs(tracked) do
        local d = BCT.data[i]
        if d then
            -- update every member (keeps ICD edges live even for the hidden one)
            for _, m in ipairs(slot.members) do UpdateMember(m, now) end

            -- show the first member (by priority) that isn't on cooldown; if all
            -- are on cooldown, show the one that comes off cooldown soonest
            local chosen
            for _, m in ipairs(slot.members) do
                if m.state ~= "cooldown" then chosen = m; break end
            end
            if not chosen then
                for _, m in ipairs(slot.members) do
                    if not chosen or (m.remaining or math.huge) < (chosen.remaining or math.huge) then
                        chosen = m
                    end
                end
            end

            d.texture    = chosen.icon
            d.state      = chosen.state
            d.remaining  = chosen.remaining
            d.cdStart    = chosen.cdStart
            d.cdDuration = chosen.cdDuration
            d.stacks     = chosen.stacks
        end
    end
    BCT:Render()
end

SLASH_BURSTCOOLDOWNTRACKER1 = "/bct"
SlashCmdList["BURSTCOOLDOWNTRACKER"] = function(msg)
    msg = (msg or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local cmd, arg = msg:match("^(%S*)%s*(.*)$")
    cmd = (cmd or ""):lower()

    if cmd == "" or cmd == "toggle" then
        BCT.db.shown = not BCT.db.shown
        BCT:ApplyVisibility()
        Print(BCT.db.shown and "shown" or "hidden")

    elseif cmd == "size" then
        local n = tonumber(arg)
        if not n then Print("current size: " .. BCT.db.iconSize) return end
        BCT:SetIconSize(n)
        Print("icon size: " .. BCT.db.iconSize)

    elseif cmd == "lock" then
        BCT.db.locked = true
        Print("frame locked")

    elseif cmd == "unlock" then
        BCT.db.locked = false
        Print("frame unlocked — drag with left mouse button")

    elseif cmd == "reset" then
        local key = (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
        if BurstCooldownTrackerDB and BurstCooldownTrackerDB.chars then
            BurstCooldownTrackerDB.chars[key] = nil   -- wipe THIS character's settings
        end
        Print("settings reset for this character — reloading")
        ReloadUI()

    elseif cmd == "scan" then
        BCT:ReportEquipment()

    elseif cmd == "config" or cmd == "options" then
        BCT:OpenConfig()

    else
        Print("commands: /bct (show/hide), config, size <n>, lock, unlock, reset, scan")
    end
end

-- ---------------------------------------------------------------------------
-- Bootstrap
-- ---------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:SetScript("OnEvent", function(self, event)
    if event == "PLAYER_LOGIN" then
        InitDB()
        CreateAnchor()
        BCT:ApplyPosition()
        BCT:ApplyVisibility()
        -- wrap panel setup so a template mismatch can't break addon load
        local ok, err = pcall(BuildConfigPanel)
        if not ok then Print("config panel failed: " .. tostring(err)) end

        BCT:RebuildTracking()
        anchor:SetScript("OnUpdate", TrackingUpdate)
        self:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
        -- player auras drive the buff scan; unit-filtered so only the player's
        -- aura changes wake us (not target/party/nameplate auras)
        self:RegisterUnitEvent("UNIT_AURA", "player")
        Print("loaded. /bct for commands.")

        -- equipped item info may not be cached yet at login; rescan a moment later
        if C_Timer and C_Timer.After then
            C_Timer.After(2, function() BCT:RebuildTracking() end)
        end

    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        BCT:RebuildTracking()

    elseif event == "UNIT_AURA" then
        buffsDirty = true   -- an aura changed; the next tick will re-scan
    end
end)
