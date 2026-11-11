-- MindVisionWarning
-- Original author: Nerino1
-- WotLK 3.3.5a maintained fork
-- v1.00.000: first maintained fork build; adds full standalone GUI + Interface Options launcher for current settings.
-- v1.00.001: GUI editbox visual hotfix.
-- v1.00.002: ButtonForge-style GUI editboxes with visible dark holder frames.
-- v1.00.003: release metadata/versioning convention update; no functional code changes.
-- v1.00.004: full bugfix pass for WotLK combat detection, warning state, GUI refresh, and runtime cleanup.
-- v1.01.000: redesigned standalone GUI and expanded remote-vision monitoring to Hunter and Shaman.

local ADDON_NAME = ...;
local FORK_VERSION = "1.01.001";
local MVW = CreateFrame("Frame");

MindVisionWarningDB = MindVisionWarningDB or {};

local VISION_ORDER = { "mindVision", "eyesBeast", "farSight" };
local VISION_DEFS = {
    mindVision = {
        key = "mindVision",
        class = "PRIEST",
        className = "Priest",
        spellID = 2096,
        fallbackName = "Mind Vision",
        setting = "visionMindVision",
        description = "Warn while your viewpoint is bound to another unit.",
    },
    eyesBeast = {
        key = "eyesBeast",
        class = "HUNTER",
        className = "Hunter",
        spellID = 1002,
        fallbackName = "Eyes of the Beast",
        setting = "visionEyesBeast",
        description = "Warn while directly controlling and seeing through your pet.",
    },
    farSight = {
        key = "farSight",
        class = "SHAMAN",
        className = "Shaman",
        spellID = 6196,
        fallbackName = "Far Sight",
        setting = "visionFarSight",
        description = "Warn while your viewpoint is moved to a distant location.",
    },
};

for _, key in ipairs(VISION_ORDER) do
    local def = VISION_DEFS[key];
    local name, rank, icon = GetSpellInfo(def.spellID);
    def.name = name or def.fallbackName;
    def.icon = icon;
end

local defaults = {
    enabled = true,
    center = true,
    raidWarning = true,
    flash = true,
    sound = true,
    showAttacker = true,
    debug = false,
    cooldown = 1.25,
    grace = 5.0,
    text = "{vision}: UNDER ATTACK!",
    visionMindVision = true,
    visionEyesBeast = true,
    visionFarSight = true,
};

local LEGACY_DEFAULT_TEXT = "MIND VISION: UNDER ATTACK!";

local recentVisionUntil = 0;
local warnedUntil = 0;
local lastAttacker = nil;
local lastReason = nil;
local lastVisionKey = nil;
local activeVisionKey = nil;
local playerClass = nil;
local CreateInterfaceOptionsPanel;

local DAMAGE_EVENTS = {
    SWING_DAMAGE = true,
    RANGE_DAMAGE = true,
    SPELL_DAMAGE = true,
    SPELL_PERIODIC_DAMAGE = true,
    DAMAGE_SHIELD = true,
    DAMAGE_SPLIT = true,
    ENVIRONMENTAL_DAMAGE = true,
};

local MISS_EVENTS = {
    SWING_MISSED = true,
    RANGE_MISSED = true,
    SPELL_MISSED = true,
    SPELL_PERIODIC_MISSED = true,
};

local function DB()
    MindVisionWarningDB = MindVisionWarningDB or {};
    for k, v in pairs(defaults) do
        if MindVisionWarningDB[k] == nil then
            MindVisionWarningDB[k] = v;
        end
    end
    if MindVisionWarningDB.text == LEGACY_DEFAULT_TEXT then
        MindVisionWarningDB.text = defaults.text;
    end
    return MindVisionWarningDB;
end

local function ResetDB()
    local db = DB();
    for k, v in pairs(defaults) do
        db[k] = v;
    end
end

local function Now()
    return GetTime and GetTime() or 0;
end

local function Print(msg, r, g, b)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("MindVisionWarning: "..tostring(msg), r or 0.6, g or 0.8, b or 1.0);
    end
end

local function Debug(msg)
    if DB().debug then
        Print("debug: "..tostring(msg), 0.8, 0.8, 0.8);
    end
end

local function BoolText(v)
    return v and "on" or "off";
end

local function ParseBool(value)
    value = string.lower(tostring(value or ""));
    if value == "on" or value == "1" or value == "true" or value == "yes" then return true; end
    if value == "off" or value == "0" or value == "false" or value == "no" then return false; end
    return nil;
end

local function GetPlayerClass()
    if playerClass then return playerClass; end
    local _, class = UnitClass("player");
    playerClass = class;
    return playerClass;
end

local function IsSupportedClass(class)
    class = class or GetPlayerClass();
    return class == "PRIEST" or class == "HUNTER" or class == "SHAMAN";
end

local function IsVisionEnabled(def)
    if not def then return false; end
    return DB()[def.setting] ~= false;
end

local function GetClassVisionDef(ignoreSetting)
    local class = GetPlayerClass();
    for _, key in ipairs(VISION_ORDER) do
        local def = VISION_DEFS[key];
        if def.class == class and (ignoreSetting or IsVisionEnabled(def)) then
            return def;
        end
    end
    return nil;
end

local function MatchVisionSpell(spellName, spellID)
    local class = GetPlayerClass();
    for _, key in ipairs(VISION_ORDER) do
        local def = VISION_DEFS[key];
        if def.class == class and IsVisionEnabled(def) then
            if spellID == def.spellID or spellName == def.name or spellName == def.fallbackName then
                return def;
            end
        end
    end
    return nil;
end

local function HasVisionAura(def)
    if not def or not UnitBuff then return false; end
    for i = 1, 40 do
        local name, rank, icon, count, debuffType, duration, expirationTime, caster, isStealable, shouldConsolidate, spellID = UnitBuff("player", i);
        if not name then break; end
        if spellID == def.spellID or name == def.name or name == def.fallbackName then
            return true;
        end
    end
    return false;
end

local function FindActiveVision()
    local def = GetClassVisionDef(false);
    if not def then return nil; end

    local channelName = UnitChannelInfo and UnitChannelInfo("player");
    if channelName and (channelName == def.name or channelName == def.fallbackName) then
        return def;
    end

    if HasVisionAura(def) then
        return def;
    end

    return nil;
end

local function MarkVisionRecent(def, seconds)
    if not def then return; end
    lastVisionKey = def.key;
    recentVisionUntil = Now() + (seconds or DB().grace or 5.0);
end

local function GetRecentVision()
    local active = FindActiveVision();
    if active then
        activeVisionKey = active.key;
        lastVisionKey = active.key;
        return active, true;
    end

    if Now() <= recentVisionUntil and lastVisionKey then
        local recent = VISION_DEFS[lastVisionKey];
        if recent and recent.class == GetPlayerClass() and IsVisionEnabled(recent) then
            return recent, false;
        end
    end

    return nil, false;
end

local function WasRecentlyVisioning()
    return GetRecentVision() ~= nil;
end

local function GetTestVision()
    return GetClassVisionDef(false) or VISION_DEFS.mindVision;
end

local AlertFrame;
local AlertText;
local AlertFlash;
local alertExpires = 0;
local flashExpires = 0;

local function CreateAlertFrame()
    if AlertFrame then return; end

    AlertFrame = CreateFrame("Frame", nil, UIParent);
    AlertFrame:SetFrameStrata("FULLSCREEN_DIALOG");
    AlertFrame:SetWidth(900);
    AlertFrame:SetHeight(120);
    AlertFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 120);
    AlertFrame:Hide();

    AlertText = AlertFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge");
    AlertText:SetPoint("CENTER", AlertFrame, "CENTER", 0, 0);
    AlertText:SetWidth(860);
    AlertText:SetHeight(100);
    AlertText:SetJustifyH("CENTER");
    AlertText:SetJustifyV("MIDDLE");
    AlertText:SetTextColor(1, 0.05, 0.05, 1);
    AlertText:SetShadowColor(0, 0, 0, 1);
    AlertText:SetShadowOffset(3, -3);

    AlertFlash = CreateFrame("Frame", nil, UIParent);
    AlertFlash:SetFrameStrata("FULLSCREEN");
    AlertFlash:SetAllPoints(UIParent);
    AlertFlash:Hide();
    local tex = AlertFlash:CreateTexture(nil, "BACKGROUND");
    tex:SetAllPoints(AlertFlash);
    tex:SetTexture(1, 0, 0, 0.35);

    AlertFrame:SetScript("OnUpdate", function(self)
        local t = Now();
        if t >= alertExpires then
            self:Hide();
        else
            local remain = alertExpires - t;
            if remain < 0.45 then
                self:SetAlpha(remain / 0.45);
            else
                self:SetAlpha(1);
            end
        end
    end);

    AlertFlash:SetScript("OnUpdate", function(self)
        local t = Now();
        if t >= flashExpires then
            self:Hide();
        else
            local remain = flashExpires - t;
            self:SetAlpha(math.min(0.45, remain / 0.8));
        end
    end);
end

local function PlayWarningSound()
    if not DB().sound then return; end
    if PlaySound then
        local ok = pcall(PlaySound, "RaidWarning");
        if ok then return; end
    end
    if PlaySoundFile then
        pcall(PlaySoundFile, "Sound\\Interface\\RaidWarning.wav");
    end
end

local function BuildMessage(attacker, visionDef)
    local msg = DB().text or defaults.text;
    local visionName = visionDef and visionDef.name or "VISION";
    msg = string.gsub(msg, "{vision}", visionName);
    if DB().showAttacker and attacker and attacker ~= "" then
        msg = msg.." - "..attacker;
    end
    return msg;
end

local function ShowCenterWarning(message)
    if not DB().center then return; end
    CreateAlertFrame();
    AlertText:SetText(message);
    AlertFrame:SetAlpha(1);
    AlertFrame:Show();
    alertExpires = Now() + 2.4;
end

local function ShowFlash()
    if not DB().flash then return; end
    CreateAlertFrame();
    AlertFlash:SetAlpha(0.45);
    AlertFlash:Show();
    flashExpires = Now() + 0.85;
end

local function ShowRaidWarning(message)
    if not DB().raidWarning then return; end
    local color = ChatTypeInfo and (ChatTypeInfo["RAID_WARNING"] or ChatTypeInfo["RAID_BOSS_EMOTE"]);
    if RaidNotice_AddMessage and RaidWarningFrame then
        RaidNotice_AddMessage(RaidWarningFrame, message, color or {r = 1, g = 0, b = 0});
    elseif RaidNotice_AddMessage and RaidBossEmoteFrame then
        RaidNotice_AddMessage(RaidBossEmoteFrame, message, color or {r = 1, g = 0, b = 0});
    elseif UIErrorsFrame and UIErrorsFrame.AddMessage then
        UIErrorsFrame:AddMessage(message, 1, 0, 0, 1);
    else
        Print(message, 1, 0.1, 0.1);
    end
end

local function ShowWarning(reason, attacker, options)
    local db = DB();
    options = options or {};
    local visionDef = options.visionDef or GetRecentVision() or GetTestVision();

    if not options.noTrack then
        if attacker and attacker ~= "" then lastAttacker = attacker; end
        if reason and reason ~= "" then lastReason = reason; end
        if visionDef then lastVisionKey = visionDef.key; end
    end

    if not db.enabled and not options.bypassEnabled then return false; end

    local t = Now();
    if not options.bypassCooldown and t < warnedUntil then
        Debug("warning suppressed by cooldown"..(reason and (" because "..reason) or ""));
        return false;
    end
    if not options.bypassCooldown then
        warnedUntil = t + (tonumber(db.cooldown) or defaults.cooldown);
    end

    local message = BuildMessage(attacker, visionDef);
    ShowRaidWarning(message);
    ShowCenterWarning(message);
    ShowFlash();
    PlayWarningSound();

    Debug("warning shown"..(reason and (" because "..reason) or "")..(attacker and (" source="..attacker) or ""));
    return true;
end

local VISION_EVENTS = {
    "PLAYER_REGEN_DISABLED",
    "UNIT_SPELLCAST_CHANNEL_START",
    "UNIT_SPELLCAST_CHANNEL_STOP",
    "UNIT_SPELLCAST_INTERRUPTED",
    "UNIT_SPELLCAST_CHANNEL_UPDATE",
    "UNIT_AURA",
    "COMBAT_LOG_EVENT_UNFILTERED",
    "PLAYER_DEAD",
};

local function RegisterVisionEvents()
    for _, event in ipairs(VISION_EVENTS) do
        MVW:RegisterEvent(event);
    end
end

function MVW:PLAYER_LOGIN()
    DB();
    playerClass = select(2, UnitClass("player"));
    CreateInterfaceOptionsPanel();
    if IsSupportedClass(playerClass) then
        RegisterVisionEvents();
        local def = GetClassVisionDef(true);
        Print("Loaded for WotLK 3.3.5a. Monitoring "..(def and def.name or "remote vision")..". Type /mvw to open the GUI.");
    end
end

function MVW:PLAYER_REGEN_DISABLED()
    local def = GetRecentVision();
    if def then
        ShowWarning("combat while using "..def.name, nil, { visionDef = def });
    end
end

function MVW:UNIT_SPELLCAST_CHANNEL_START(unit, spellName, rank, lineID, spellID)
    if unit ~= "player" then return; end
    local def = MatchVisionSpell(spellName, spellID) or FindActiveVision();
    if def then
        activeVisionKey = def.key;
        MarkVisionRecent(def, 60.0);
        Debug(def.name.." channel started");
    end
end

function MVW:UNIT_SPELLCAST_CHANNEL_STOP(unit, spellName, rank, lineID, spellID)
    if unit ~= "player" then return; end
    local def = MatchVisionSpell(spellName, spellID);
    if not def and activeVisionKey then def = VISION_DEFS[activeVisionKey]; end
    if not def and lastVisionKey and recentVisionUntil > Now() then def = VISION_DEFS[lastVisionKey]; end
    if def and def.class == GetPlayerClass() and IsVisionEnabled(def) then
        MarkVisionRecent(def, DB().grace);
        activeVisionKey = nil;
        Debug(def.name.." channel stopped; grace active");
    end
end

function MVW:UNIT_SPELLCAST_INTERRUPTED(unit, spellName, rank, lineID, spellID)
    if unit ~= "player" then return; end
    local def = MatchVisionSpell(spellName, spellID);
    if not def and activeVisionKey then def = VISION_DEFS[activeVisionKey]; end
    if not def and lastVisionKey and recentVisionUntil > Now() then def = VISION_DEFS[lastVisionKey]; end
    if def and def.class == GetPlayerClass() and IsVisionEnabled(def) then
        MarkVisionRecent(def, DB().grace);
        activeVisionKey = nil;
        if UnitAffectingCombat and UnitAffectingCombat("player") then
            ShowWarning(def.name.." interrupted in combat", nil, { visionDef = def });
        end
        Debug(def.name.." interrupted; grace active");
    end
end

function MVW:UNIT_SPELLCAST_CHANNEL_UPDATE(unit)
    if unit ~= "player" then return; end
    local def = FindActiveVision();
    if def then
        activeVisionKey = def.key;
        MarkVisionRecent(def, 60.0);
    end
end

function MVW:UNIT_AURA(unit)
    if unit ~= "player" then return; end
    local def = FindActiveVision();
    if def then
        activeVisionKey = def.key;
        MarkVisionRecent(def, 60.0);
    elseif activeVisionKey then
        local old = VISION_DEFS[activeVisionKey];
        activeVisionKey = nil;
        if old and IsVisionEnabled(old) then
            MarkVisionRecent(old, DB().grace);
            Debug(old.name.." aura ended; grace active");
        end
    end
end

function MVW:COMBAT_LOG_EVENT_UNFILTERED(...)
    if not IsSupportedClass() then return; end
    local _, subEvent, sourceGUID, sourceName, sourceFlags, destGUID = ...;
    if destGUID ~= UnitGUID("player") then return; end
    if not (DAMAGE_EVENTS[subEvent] or MISS_EVENTS[subEvent]) then return; end

    local def = GetRecentVision();
    if not def then return; end
    ShowWarning("incoming "..tostring(subEvent), sourceName, { visionDef = def });
end

function MVW:PLAYER_DEAD()
    local def = GetRecentVision();
    if def then
        ShowWarning("death while using "..def.name, lastAttacker, { bypassCooldown = true, visionDef = def });
    end
end

MVW:SetScript("OnEvent", function(self, event, ...)
    if self[event] then
        self[event](self, ...);
    end
end);

MVW:RegisterEvent("PLAYER_LOGIN");

-- =========================================================================
-- Standalone GUI
-- Design language: dark skinned frame, tree/sidebar navigation, flat accent
-- controls, and inline option groups. It is fully standalone and has no
-- dependency on Skinner, kgPanels, ElvUI, Ace3, or external media libraries.
-- =========================================================================
local OptionsPanel;

local GUI = {
    frame = nil,
    pages = {},
    nav = {},
    toggles = {},
    edits = {},
    statusFields = {},
    activePage = "overview",
    statusElapsed = 0,
};

local C = {
    bg = {0.045, 0.050, 0.060, 0.98},
    panel = {0.075, 0.082, 0.095, 0.98},
    panel2 = {0.10, 0.108, 0.122, 0.98},
    border = {0.23, 0.25, 0.29, 1},
    accent = {1.00, 0.78, 0.16, 1},
    text = {0.93, 0.93, 0.93, 1},
    muted = {0.56, 0.59, 0.64, 1},
    green = {0.30, 0.90, 0.48, 1},
    red = {0.95, 0.30, 0.30, 1},
};

local function SetBackdrop(frame, color, border)
    frame:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true,
        tileSize = 16,
        edgeSize = 10,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    });
    color = color or C.panel;
    border = border or C.border;
    frame:SetBackdropColor(color[1], color[2], color[3], color[4]);
    frame:SetBackdropBorderColor(border[1], border[2], border[3], border[4]);
end

local function Font(parent, text, template, point, rel, relPoint, x, y, width)
    local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlight");
    fs:SetPoint(point or "TOPLEFT", rel or parent, relPoint or point or "TOPLEFT", x or 0, y or 0);
    if width then
        fs:SetWidth(width);
        fs:SetJustifyH("LEFT");
    end
    fs:SetText(text or "");
    return fs;
end

local function Section(parent, title, x, y, w, h)
    local frame = CreateFrame("Frame", nil, parent);
    frame:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y);
    frame:SetWidth(w);
    frame:SetHeight(h);
    SetBackdrop(frame, C.panel, C.border);

    local label = Font(frame, title, "GameFontNormal", "TOPLEFT", frame, "TOPLEFT", 12, -10, w - 24);
    label:SetTextColor(C.accent[1], C.accent[2], C.accent[3], 1);

    local line = frame:CreateTexture(nil, "ARTWORK");
    line:SetTexture(C.accent[1], C.accent[2], C.accent[3], 0.7);
    line:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -30);
    line:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -12, -30);
    line:SetHeight(1);
    return frame;
end

local function FlatButton(parent, text, w, h, x, y, onClick)
    local b = CreateFrame("Button", nil, parent);
    b:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y);
    b:SetWidth(w);
    b:SetHeight(h or 26);
    SetBackdrop(b, C.panel2, C.border);

    local label = Font(b, text, "GameFontHighlightSmall", "CENTER", b, "CENTER", 0, 0, w - 12);
    label:SetJustifyH("CENTER");
    b.Label = label;
    b:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(C.accent[1], C.accent[2], C.accent[3], 1);
        self.Label:SetTextColor(C.accent[1], C.accent[2], C.accent[3], 1);
    end);
    b:SetScript("OnLeave", function(self)
        self:SetBackdropBorderColor(C.border[1], C.border[2], C.border[3], 1);
        self.Label:SetTextColor(1, 1, 1, 1);
    end);
    b:SetScript("OnClick", onClick);
    return b;
end

local GUI_Update;
local GUI_UpdateStatus;
local SwitchPage;

local function Toggle(parent, key, label, desc, x, y, width)
    width = width or 300;
    local row = CreateFrame("Button", nil, parent);
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y);
    row:SetWidth(width);
    row:SetHeight(desc and 42 or 28);

    local box = CreateFrame("Frame", nil, row);
    box:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -2);
    box:SetWidth(18);
    box:SetHeight(18);
    SetBackdrop(box, C.bg, C.border);

    local check = box:CreateTexture(nil, "ARTWORK");
    check:SetTexture(C.accent[1], C.accent[2], C.accent[3], 1);
    check:SetPoint("TOPLEFT", box, "TOPLEFT", 4, -4);
    check:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -4, 4);

    local title = Font(row, label, "GameFontHighlight", "TOPLEFT", row, "TOPLEFT", 28, -2, width - 30);
    if desc then
        local d = Font(row, desc, "GameFontDisableSmall", "TOPLEFT", row, "TOPLEFT", 28, -20, width - 30);
        d:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);
    end

    row:SetScript("OnEnter", function()
        box:SetBackdropBorderColor(C.accent[1], C.accent[2], C.accent[3], 1);
        title:SetTextColor(C.accent[1], C.accent[2], C.accent[3], 1);
    end);
    row:SetScript("OnLeave", function()
        box:SetBackdropBorderColor(C.border[1], C.border[2], C.border[3], 1);
        title:SetTextColor(1, 1, 1, 1);
    end);
    row:SetScript("OnClick", function()
        local db = DB();
        db[key] = not db[key];
        if GUI_Update then GUI_Update(false); end
    end);

    GUI.toggles[key] = GUI.toggles[key] or {};
    table.insert(GUI.toggles[key], { row = row, box = box, check = check, title = title });
    return row;
end

local function Edit(parent, key, label, desc, x, y, width)
    if label and label ~= "" then
        local l = Font(parent, label, "GameFontNormalSmall", "TOPLEFT", parent, "TOPLEFT", x, y, width);
        l:SetTextColor(C.accent[1], C.accent[2], C.accent[3], 1);
    end

    local holder = CreateFrame("Frame", nil, parent);
    holder:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y - 18);
    holder:SetWidth(width);
    holder:SetHeight(24);
    SetBackdrop(holder, C.bg, C.border);

    local eb = CreateFrame("EditBox", nil, holder);
    eb:SetPoint("TOPLEFT", holder, "TOPLEFT", 7, -2);
    eb:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", -7, 2);
    eb:SetAutoFocus(false);
    eb:SetFontObject("GameFontHighlightSmall");
    eb:SetTextColor(1, 1, 1, 1);
    eb:SetJustifyH("LEFT");
    eb:SetJustifyV("MIDDLE");

    if desc then
        local d = Font(parent, desc, "GameFontDisableSmall", "TOPLEFT", holder, "BOTTOMLEFT", 0, -4, width);
        d:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);
    end

    eb:SetScript("OnEditFocusGained", function(self)
        holder:SetBackdropBorderColor(C.accent[1], C.accent[2], C.accent[3], 1);
        self:HighlightText();
    end);
    eb:SetScript("OnEditFocusLost", function(self)
        holder:SetBackdropBorderColor(C.border[1], C.border[2], C.border[3], 1);
        self:HighlightText(0, 0);
    end);
    eb:SetScript("OnEscapePressed", function(self) self:ClearFocus(); end);
    eb:SetScript("OnEnterPressed", function(self)
        local db = DB();
        if key == "text" then
            if self:GetText() ~= "" then db.text = self:GetText(); end
        elseif key == "cooldown" then
            local n = tonumber(self:GetText());
            if n and n >= 0 then db.cooldown = n; end
        elseif key == "grace" then
            local n = tonumber(self:GetText());
            if n and n >= 0 then db.grace = n; end
        end
        self:ClearFocus();
        if GUI_Update then GUI_Update(true); end
    end);

    GUI.edits[key] = eb;
    return eb;
end

local function SetEditText(box, value)
    if not box then return; end
    box:SetText(tostring(value or ""));
    box:SetCursorPosition(0);
end

local function ApplyEditFields()
    local db = DB();
    if GUI.edits.text then
        local text = GUI.edits.text:GetText();
        if text and text ~= "" then db.text = text; end
    end
    if GUI.edits.cooldown then
        local n = tonumber(GUI.edits.cooldown:GetText());
        if n and n >= 0 then db.cooldown = n; else SetEditText(GUI.edits.cooldown, db.cooldown); end
    end
    if GUI.edits.grace then
        local n = tonumber(GUI.edits.grace:GetText());
        if n and n >= 0 then db.grace = n; else SetEditText(GUI.edits.grace, db.grace); end
    end
    Print("GUI settings applied.");
    if GUI_Update then GUI_Update(true); end
end

local function CreateNavButton(parent, key, label, y)
    local b = CreateFrame("Button", nil, parent);
    b:SetPoint("TOPLEFT", parent, "TOPLEFT", 10, y);
    b:SetWidth(150);
    b:SetHeight(34);

    local bg = b:CreateTexture(nil, "BACKGROUND");
    bg:SetAllPoints(b);
    bg:SetTexture(C.panel2[1], C.panel2[2], C.panel2[3], 0.0);

    local accent = b:CreateTexture(nil, "ARTWORK");
    accent:SetTexture(C.accent[1], C.accent[2], C.accent[3], 1);
    accent:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0);
    accent:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 0, 0);
    accent:SetWidth(3);
    accent:Hide();

    local text = Font(b, label, "GameFontHighlight", "LEFT", b, "LEFT", 12, 0, 130);
    b.BG = bg;
    b.Accent = accent;
    b.Text = text;
    b:SetScript("OnEnter", function(self)
        if GUI.activePage ~= key then
            self.BG:SetTexture(C.panel2[1], C.panel2[2], C.panel2[3], 0.75);
        end
    end);
    b:SetScript("OnLeave", function(self)
        if GUI.activePage ~= key then
            self.BG:SetTexture(C.panel2[1], C.panel2[2], C.panel2[3], 0.0);
        end
    end);
    b:SetScript("OnClick", function() SwitchPage(key); end);
    GUI.nav[key] = b;
    return b;
end

local function CreatePage(parent, key, title, subtitle)
    local p = CreateFrame("Frame", nil, parent);
    p:SetPoint("TOPLEFT", parent, "TOPLEFT", 178, -54);
    p:SetWidth(572);
    p:SetHeight(492);
    p:Hide();

    local titleFS = Font(p, title, "GameFontNormalLarge", "TOPLEFT", p, "TOPLEFT", 8, -4, 550);
    titleFS:SetTextColor(C.accent[1], C.accent[2], C.accent[3], 1);
    local sub = Font(p, subtitle, "GameFontDisableSmall", "TOPLEFT", p, "TOPLEFT", 8, -28, 550);
    sub:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);

    GUI.pages[key] = p;
    return p;
end

local function CreateSpellCard(parent, def, x, y, w)
    local card = CreateFrame("Frame", nil, parent);
    card:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y);
    card:SetWidth(w);
    card:SetHeight(112);
    SetBackdrop(card, C.panel2, C.border);

    local iconHolder = CreateFrame("Frame", nil, card);
    iconHolder:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -12);
    iconHolder:SetWidth(44);
    iconHolder:SetHeight(44);
    SetBackdrop(iconHolder, C.bg, C.border);

    local icon = iconHolder:CreateTexture(nil, "ARTWORK");
    icon:SetPoint("TOPLEFT", iconHolder, "TOPLEFT", 3, -3);
    icon:SetPoint("BOTTOMRIGHT", iconHolder, "BOTTOMRIGHT", -3, 3);
    icon:SetTexture(def.icon or "Interface\\Icons\\INV_Misc_QuestionMark");
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92);

    local name = Font(card, def.name, "GameFontNormal", "TOPLEFT", card, "TOPLEFT", 68, -12, w - 80);
    name:SetTextColor(1, 1, 1, 1);
    local meta = Font(card, def.className.." - Spell ID "..def.spellID, "GameFontDisableSmall", "TOPLEFT", card, "TOPLEFT", 68, -32, w - 80);
    meta:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);
    local desc = Font(card, def.description, "GameFontHighlightSmall", "TOPLEFT", card, "TOPLEFT", 68, -51, w - 80);
    desc:SetTextColor(0.78, 0.80, 0.84, 1);

    Toggle(card, def.setting, "Monitor this vision skill", nil, 12, -78, w - 24);
    return card;
end

GUI_UpdateStatus = function()
    if not GUI.frame then return; end
    local def, active = GetRecentVision();
    local currentDef = GetClassVisionDef(true);
    local left = math.max(0, recentVisionUntil - Now());
    local combat = UnitAffectingCombat and UnitAffectingCombat("player") and "Yes" or "No";

    if GUI.statusFields.class then
        GUI.statusFields.class:SetText((currentDef and currentDef.className or (GetPlayerClass() or "Unknown")));
    end
    if GUI.statusFields.skill then
        GUI.statusFields.skill:SetText(currentDef and currentDef.name or "None for this class");
    end
    if GUI.statusFields.active then
        GUI.statusFields.active:SetText(def and (active and "ACTIVE" or "Grace period") or "Inactive");
        if def and active then
            GUI.statusFields.active:SetTextColor(C.green[1], C.green[2], C.green[3], 1);
        elseif def then
            GUI.statusFields.active:SetTextColor(C.accent[1], C.accent[2], C.accent[3], 1);
        else
            GUI.statusFields.active:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);
        end
    end
    if GUI.statusFields.remaining then GUI.statusFields.remaining:SetText(string.format("%.1f sec", left)); end
    if GUI.statusFields.combat then GUI.statusFields.combat:SetText(combat); end
    if GUI.statusFields.reason then GUI.statusFields.reason:SetText(tostring(lastReason or "None")); end
    if GUI.statusFields.attacker then GUI.statusFields.attacker:SetText(tostring(lastAttacker or "None")); end
    if GUI.statusFields.lastVision then
        local last = lastVisionKey and VISION_DEFS[lastVisionKey];
        GUI.statusFields.lastVision:SetText(last and last.name or "None");
    end
end

GUI_Update = function(syncEdits)
    local db = DB();
    for key, widgets in pairs(GUI.toggles) do
        for _, widget in ipairs(widgets) do
            if widget and widget.check then
                if db[key] then widget.check:Show(); else widget.check:Hide(); end
            end
        end
    end
    if syncEdits ~= false then
        SetEditText(GUI.edits.cooldown, db.cooldown);
        SetEditText(GUI.edits.grace, db.grace);
        SetEditText(GUI.edits.text, db.text);
    end
    GUI_UpdateStatus();
end

SwitchPage = function(key)
    if not GUI.pages[key] then return; end
    GUI.activePage = key;
    for pageKey, page in pairs(GUI.pages) do
        if pageKey == key then page:Show(); else page:Hide(); end
    end
    for navKey, button in pairs(GUI.nav) do
        if navKey == key then
            button.Accent:Show();
            button.BG:SetTexture(C.panel2[1], C.panel2[2], C.panel2[3], 0.95);
            button.Text:SetTextColor(C.accent[1], C.accent[2], C.accent[3], 1);
        else
            button.Accent:Hide();
            button.BG:SetTexture(C.panel2[1], C.panel2[2], C.panel2[3], 0.0);
            button.Text:SetTextColor(1, 1, 1, 1);
        end
    end
    GUI_Update(false);
end

local function CreateGUI()
    if GUI.frame then return; end

    local f = CreateFrame("Frame", "MindVisionWarningGUIFrame", UIParent);
    GUI.frame = f;
    f:SetWidth(760);
    f:SetHeight(560);
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 0);
    f:SetFrameStrata("DIALOG");
    f:SetToplevel(true);
    f:SetClampedToScreen(true);
    f:EnableMouse(true);
    f:SetMovable(true);
    f:RegisterForDrag("LeftButton");
    f:SetScript("OnDragStart", function(self) self:StartMoving(); end);
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); end);
    SetBackdrop(f, C.bg, C.border);

    local titleBar = CreateFrame("Frame", nil, f);
    titleBar:SetPoint("TOPLEFT", f, "TOPLEFT", 4, -4);
    titleBar:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4);
    titleBar:SetHeight(44);
    titleBar:SetBackdrop({ bgFile = "Interface\\ChatFrame\\ChatFrameBackground" });
    titleBar:SetBackdropColor(C.panel2[1], C.panel2[2], C.panel2[3], 1);

    local title = Font(titleBar, "MindVisionWarning", "GameFontNormalLarge", "LEFT", titleBar, "LEFT", 12, 5, 360);
    title:SetTextColor(C.accent[1], C.accent[2], C.accent[3], 1);
    local sub = Font(titleBar, "REMOTE VISION SAFETY", "GameFontDisableSmall", "LEFT", titleBar, "LEFT", 13, -13, 300);
    sub:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);
    local ver = Font(titleBar, "v"..FORK_VERSION, "GameFontDisableSmall", "RIGHT", titleBar, "RIGHT", -42, 0, 90);
    ver:SetJustifyH("RIGHT");
    ver:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);

    local close = CreateFrame("Button", nil, titleBar);
    close:SetPoint("RIGHT", titleBar, "RIGHT", -8, 0);
    close:SetWidth(24);
    close:SetHeight(24);
    local closeText = Font(close, "X", "GameFontNormalLarge", "CENTER", close, "CENTER", 0, 1, 24);
    closeText:SetJustifyH("CENTER");
    close:SetScript("OnEnter", function() closeText:SetTextColor(C.red[1], C.red[2], C.red[3], 1); end);
    close:SetScript("OnLeave", function() closeText:SetTextColor(1, 1, 1, 1); end);
    close:SetScript("OnClick", function() f:Hide(); end);

    local side = CreateFrame("Frame", nil, f);
    side:SetPoint("TOPLEFT", f, "TOPLEFT", 5, -49);
    side:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 5, 5);
    side:SetWidth(168);
    side:SetBackdrop({ bgFile = "Interface\\ChatFrame\\ChatFrameBackground" });
    side:SetBackdropColor(0.025, 0.030, 0.038, 0.95);

    CreateNavButton(side, "overview", "Overview", -14);
    CreateNavButton(side, "alerts", "Alerts", -52);
    CreateNavButton(side, "skills", "Vision Skills", -90);
    CreateNavButton(side, "status", "Live Status", -128);
    CreateNavButton(side, "about", "About", -166);

    local hint = Font(side, "/mvw", "GameFontDisableSmall", "BOTTOMLEFT", side, "BOTTOMLEFT", 12, 14, 140);
    hint:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);

    -- Overview
    local p = CreatePage(f, "overview", "Overview", "A compact command center for remote-vision protection.");
    local hero = Section(p, "Protection", 8, -52, 556, 156);
    Toggle(hero, "enabled", "Enable MindVisionWarning", "Master switch for automatic attack warnings.", 14, -46, 320);
    local cdef = GetClassVisionDef(true);
    local icon = hero:CreateTexture(nil, "ARTWORK");
    icon:SetWidth(54); icon:SetHeight(54);
    icon:SetPoint("TOPRIGHT", hero, "TOPRIGHT", -18, -52);
    icon:SetTexture((cdef and cdef.icon) or "Interface\\Icons\\INV_Misc_QuestionMark");
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92);
    local classText = Font(hero, "Current class skill", "GameFontDisableSmall", "TOPRIGHT", hero, "TOPRIGHT", -82, -52, 190);
    classText:SetJustifyH("RIGHT");
    classText:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);
    local skillText = Font(hero, cdef and cdef.name or "No supported vision skill", "GameFontNormal", "TOPRIGHT", hero, "TOPRIGHT", -82, -72, 240);
    skillText:SetJustifyH("RIGHT");

    FlatButton(hero, "Test Warning", 118, 26, 14, -108, function()
        ApplyEditFields();
        ShowWarning("manual GUI test", "Test Attacker", { bypassCooldown = true, bypassEnabled = true, noTrack = true, visionDef = GetTestVision() });
    end);
    FlatButton(hero, "Live Status", 108, 26, 140, -108, function() SwitchPage("status"); end);
    FlatButton(hero, "Vision Skills", 116, 26, 256, -108, function() SwitchPage("skills"); end);

    local quick = Section(p, "Quick Outputs", 8, -220, 556, 164);
    Toggle(quick, "center", "Center warning", "Large center-screen alert.", 14, -46, 250);
    Toggle(quick, "sound", "Raid-warning sound", "Play Blizzard's raid-warning sound.", 286, -46, 250);
    Toggle(quick, "flash", "Screen flash", "Brief red full-screen flash.", 14, -96, 250);
    Toggle(quick, "raidWarning", "Raid-warning text", "Use Blizzard's raid-warning frame.", 286, -96, 250);

    local foot = Section(p, "Tip", 8, -396, 556, 76);
    local ft = Font(foot, "Use the Vision Skills page to enable Priest Mind Vision, Hunter Eyes of the Beast, or Shaman Far Sight. The addon only registers combat monitoring on those supported classes.", "GameFontHighlightSmall", "TOPLEFT", foot, "TOPLEFT", 14, -42, 526);
    ft:SetTextColor(0.80, 0.82, 0.86, 1);

    -- Alerts
    p = CreatePage(f, "alerts", "Alerts", "Control how warnings look, sound, and behave.");
    local outputs = Section(p, "Outputs", 8, -52, 556, 166);
    Toggle(outputs, "center", "Center-screen warning", nil, 14, -46, 250);
    Toggle(outputs, "raidWarning", "Raid-warning text", nil, 286, -46, 250);
    Toggle(outputs, "flash", "Red screen flash", nil, 14, -82, 250);
    Toggle(outputs, "sound", "Raid-warning sound", nil, 286, -82, 250);
    Toggle(outputs, "showAttacker", "Show attacker name", nil, 14, -118, 250);

    local timing = Section(p, "Timing", 8, -230, 556, 116);
    Edit(timing, "cooldown", "Warning cooldown (seconds)", "Prevents repeated alerts from every hit.", 14, -46, 180);
    Edit(timing, "grace", "Grace after vision ends (seconds)", "Keeps protection active briefly after leaving the remote view.", 218, -46, 220);

    local message = Section(p, "Warning Text", 8, -358, 556, 112);
    Edit(message, "text", "Message template", "Use {vision} to insert the active spell name.", 14, -46, 526);
    FlatButton(message, "Apply", 82, 24, 458, -82, ApplyEditFields);

    -- Vision Skills
    p = CreatePage(f, "skills", "Vision Skills", "Choose which remote-view abilities MindVisionWarning should protect.");
    CreateSpellCard(p, VISION_DEFS.mindVision, 8, -52, 556);
    CreateSpellCard(p, VISION_DEFS.eyesBeast, 8, -176, 556);
    CreateSpellCard(p, VISION_DEFS.farSight, 8, -300, 556);
    local skillNote = Font(p, "Spell names are localized with GetSpellInfo; detection also uses the 3.3.5a channel/aura APIs as a fallback.", "GameFontDisableSmall", "TOPLEFT", p, "TOPLEFT", 12, -430, 540);
    skillNote:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);

    -- Status
    p = CreatePage(f, "status", "Live Status", "Runtime state updates while this window is open.");
    local live = Section(p, "Current State", 8, -52, 556, 280);
    local rows = {
        {"Class", "class"}, {"Configured skill", "skill"}, {"Vision state", "active"}, {"Grace remaining", "remaining"},
        {"In combat", "combat"}, {"Last vision", "lastVision"}, {"Last reason", "reason"}, {"Last attacker", "attacker"},
    };
    for i, row in ipairs(rows) do
        local yy = -46 - (i - 1) * 28;
        local l = Font(live, row[1], "GameFontDisableSmall", "TOPLEFT", live, "TOPLEFT", 14, yy, 160);
        l:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);
        local v = Font(live, "", "GameFontHighlight", "TOPLEFT", live, "TOPLEFT", 184, yy, 350);
        GUI.statusFields[row[2]] = v;
    end

    local tools = Section(p, "Diagnostics", 8, -344, 556, 128);
    Toggle(tools, "debug", "Debug messages", "Print runtime detection details to chat.", 14, -46, 280);
    FlatButton(tools, "Print Status", 106, 26, 320, -48, function()
        local def, active = GetRecentVision();
        Print("enabled="..BoolText(DB().enabled).." active="..tostring(active).." recent="..tostring(def ~= nil));
        Print("vision="..tostring(def and def.name or "none").." last="..tostring(lastVisionKey and VISION_DEFS[lastVisionKey] and VISION_DEFS[lastVisionKey].name or "none"));
        Print("last reason="..tostring(lastReason).." last attacker="..tostring(lastAttacker));
    end);
    FlatButton(tools, "Test Warning", 106, 26, 434, -48, function()
        ShowWarning("manual GUI test", "Test Attacker", { bypassCooldown = true, bypassEnabled = true, noTrack = true, visionDef = GetTestVision() });
    end);

    -- About
    p = CreatePage(f, "about", "About", "Fork information, compatibility, and maintenance tools.");
    local info = Section(p, "MindVisionWarning", 8, -52, 556, 220);
    local body = Font(info,
        "Standalone WotLK 3.3.5a remote-vision safety addon.\n\n"..
        "Supported abilities:\n"..
        "  - Priest - "..VISION_DEFS.mindVision.name.." ("..VISION_DEFS.mindVision.spellID..")\n"..
        "  - Hunter - "..VISION_DEFS.eyesBeast.name.." ("..VISION_DEFS.eyesBeast.spellID..")\n"..
        "  - Shaman - "..VISION_DEFS.farSight.name.." ("..VISION_DEFS.farSight.spellID..")\n\n"..
        "Original addon: Nerino1, version 3.0\n"..
        "Maintained fork: Sinus_Iridum, version "..FORK_VERSION,
        "GameFontHighlightSmall", "TOPLEFT", info, "TOPLEFT", 14, -44, 526);
    body:SetTextColor(0.82, 0.84, 0.88, 1);

    local maintenance = Section(p, "Maintenance", 8, -284, 556, 130);
    FlatButton(maintenance, "Reset Settings", 126, 26, 14, -48, function()
        ResetDB();
        recentVisionUntil = 0;
        warnedUntil = 0;
        lastAttacker = nil;
        lastReason = nil;
        lastVisionKey = nil;
        activeVisionKey = nil;
        GUI_Update(true);
        Print("settings reset");
    end);
    FlatButton(maintenance, "Interface Options", 126, 26, 150, -48, function()
        if InterfaceOptionsFrame_OpenToCategory and OptionsPanel then
            InterfaceOptionsFrame_OpenToCategory(OptionsPanel);
        end
    end);
    local maintText = Font(maintenance, "The Blizzard Interface panel remains as a compact launcher; the full configuration lives here.", "GameFontDisableSmall", "TOPLEFT", maintenance, "TOPLEFT", 14, -88, 520);
    maintText:SetTextColor(C.muted[1], C.muted[2], C.muted[3], 1);

    f:SetScript("OnShow", function()
        GUI.statusElapsed = 0;
        GUI_Update(true);
        SwitchPage(GUI.activePage or "overview");
    end);
    f:SetScript("OnUpdate", function(self, elapsed)
        if not self:IsShown() then return; end
        GUI.statusElapsed = GUI.statusElapsed + elapsed;
        if GUI.statusElapsed >= 0.25 then
            GUI.statusElapsed = 0;
            GUI_UpdateStatus();
        end
    end);

    SwitchPage("overview");
    f:Hide();
end

local function ShowGUI()
    CreateGUI();
    GUI.frame:Show();
    GUI_Update(true);
end

local function ToggleGUI()
    CreateGUI();
    if GUI.frame:IsShown() then GUI.frame:Hide(); else ShowGUI(); end
end

CreateInterfaceOptionsPanel = function()
    if OptionsPanel then return; end
    local p = CreateFrame("Frame", "MindVisionWarningInterfaceOptionsPanel", UIParent);
    p.name = "MindVisionWarning";
    OptionsPanel = p;

    local title = Font(p, "MindVisionWarning", "GameFontNormalLarge", "TOPLEFT", p, "TOPLEFT", 16, -16, 560);
    title:SetTextColor(C.accent[1], C.accent[2], C.accent[3], 1);
    Font(p, "Remote-vision safety for Priest Mind Vision, Hunter Eyes of the Beast, and Shaman Far Sight.", "GameFontHighlightSmall", "TOPLEFT", p, "TOPLEFT", 16, -44, 560);
    FlatButton(p, "Open Full GUI", 120, 26, 16, -82, ShowGUI);
    FlatButton(p, "Test Warning", 110, 26, 146, -82, function()
        ShowWarning("manual options test", "Test Attacker", { bypassCooldown = true, bypassEnabled = true, noTrack = true, visionDef = GetTestVision() });
    end);
    Font(p, "Slash command: /mvw", "GameFontDisableSmall", "TOPLEFT", p, "TOPLEFT", 16, -124, 560);

    if InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(p);
    end
end

local function ShowHelp()
    Print("Commands:");
    Print("/mvw or /mvw gui - open full GUI");
    Print("/mvw test | /mvw status | /mvw on | /mvw off");
    Print("/mvw sound on/off, /mvw flash on/off, /mvw center on/off, /mvw raidwarning on/off");
    Print("/mvw attacker on/off, /mvw cooldown <seconds>, /mvw grace <seconds>");
    Print("/mvw mindvision on/off, /mvw beast on/off, /mvw farsight on/off");
    Print("/mvw text <message>  (supports {vision})");
    Print("/mvw debug | /mvw reset");
end

SLASH_MINDVISIONWARNING1 = "/mvw";
SLASH_MINDVISIONWARNING2 = "/mindvisionwarning";
SlashCmdList["MINDVISIONWARNING"] = function(msg)
    local raw = tostring(msg or "");
    local lower = string.lower(raw);
    local cmd, rest = string.match(lower, "^(%S+)%s*(.-)$");
    cmd = cmd or "";
    rest = rest or "";
    local db = DB();

    if cmd == "" or cmd == "gui" or cmd == "config" or cmd == "options" then
        ToggleGUI();
    elseif cmd == "help" then
        ShowHelp();
    elseif cmd == "test" then
        ShowWarning("manual test", "Test Attacker", { bypassCooldown = true, bypassEnabled = true, noTrack = true, visionDef = GetTestVision() });
    elseif cmd == "status" then
        local def, active = GetRecentVision();
        Print("enabled="..BoolText(db.enabled).." active="..tostring(active).." recent="..tostring(def ~= nil).." vision="..tostring(def and def.name or "none"));
        Print("center="..BoolText(db.center).." raidwarning="..BoolText(db.raidWarning).." flash="..BoolText(db.flash).." sound="..BoolText(db.sound).." attacker="..BoolText(db.showAttacker));
        Print("mindvision="..BoolText(db.visionMindVision).." beast="..BoolText(db.visionEyesBeast).." farsight="..BoolText(db.visionFarSight));
        Print("cooldown="..tostring(db.cooldown).." grace="..tostring(db.grace).." debug="..BoolText(db.debug));
        Print("last reason="..tostring(lastReason).." last attacker="..tostring(lastAttacker));
    elseif cmd == "debug" then
        db.debug = not db.debug;
        Print("debug "..BoolText(db.debug));
    elseif cmd == "on" or cmd == "enable" then
        db.enabled = true;
        Print("enabled");
    elseif cmd == "off" or cmd == "disable" then
        db.enabled = false;
        Print("disabled");
    elseif cmd == "sound" or cmd == "flash" or cmd == "center" or cmd == "attacker" then
        local v = ParseBool(rest);
        if v == nil then Print("Usage: /mvw "..cmd.." on/off", 1, 0.3, 0.3); return; end
        if cmd == "attacker" then db.showAttacker = v; else db[cmd] = v; end
        Print(cmd.." "..BoolText(v));
    elseif cmd == "raidwarning" or cmd == "raid" then
        local v = ParseBool(rest);
        if v == nil then Print("Usage: /mvw raidwarning on/off", 1, 0.3, 0.3); return; end
        db.raidWarning = v;
        Print("raidwarning "..BoolText(v));
    elseif cmd == "mindvision" or cmd == "beast" or cmd == "eyes" or cmd == "farsight" then
        local v = ParseBool(rest);
        if v == nil then Print("Usage: /mvw "..cmd.." on/off", 1, 0.3, 0.3); return; end
        local field = cmd == "mindvision" and "visionMindVision" or ((cmd == "farsight") and "visionFarSight" or "visionEyesBeast");
        db[field] = v;
        Print(cmd.." "..BoolText(v));
    elseif cmd == "cooldown" then
        local n = tonumber(rest);
        if not n or n < 0 then Print("Usage: /mvw cooldown <seconds>", 1, 0.3, 0.3); return; end
        db.cooldown = n;
        Print("cooldown set to "..tostring(n).." seconds");
    elseif cmd == "grace" then
        local n = tonumber(rest);
        if not n or n < 0 then Print("Usage: /mvw grace <seconds>", 1, 0.3, 0.3); return; end
        db.grace = n;
        Print("grace set to "..tostring(n).." seconds");
    elseif cmd == "text" then
        local text = string.match(raw, "^%S+%s+(.+)$");
        if text and text ~= "" then
            db.text = text;
            Print("warning text set to: "..text);
        else
            Print("Usage: /mvw text <message>", 1, 0.3, 0.3);
        end
    elseif cmd == "reset" then
        ResetDB();
        recentVisionUntil = 0;
        warnedUntil = 0;
        lastAttacker = nil;
        lastReason = nil;
        lastVisionKey = nil;
        activeVisionKey = nil;
        if GUI_Update then GUI_Update(true); end
        Print("settings reset");
    else
        ShowHelp();
    end
end;
