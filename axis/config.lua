-- axis/config.lua — лёгкая система сохранения базовых настроек Axis 1
-- Файл /axis/config.cfg хранит сериализованную Lua-таблицу (textutils.serialise).
-- Запись атомарная: сначала /axis/config.tmp, затем замена /axis/config.cfg.
-- Все операции с ФС и сериализацией обёрнуты в pcall; при отсутствии/повреждении
-- файла создаётся новый с DEFAULT_CONFIG.

local Config = {}

Config.FILE = "axis/config.cfg"
Config.TMP = "axis/config.tmp"
Config.DEFAULTS = {
    theme = "#FF5000",
    language = "EN",
    volume = 100,
    muted = false,
    -- Расположение второго экрана в сетке 3x3 относительно главного (dx,dy ∈ {-1,0,1})
    secondarySlot = { dx = 1, dy = 0 },
    -- Имена периферии/экранов: главный (1) и второстепенный (2)
    screens = { primary = nil, secondary = nil },
    -- Координаты каждого GPU-экрана в сетке 3x3: [screenName] = { dx, dy }
    screenSlots = {},
    -- Визуальный GPU-режим и таймер сна экрана (сек, 0 = никогда)
    gpuEnabled = true,
    renderIdleSec = 0,
    playerVolume = 80,
    playerLoop = false,
}
Config.DEFAULT_CONFIG = Config.DEFAULTS

local function clampNum(v, mn, mx)
    v = tonumber(v)
    if not v then return nil end
    if v < mn then v = mn end
    if v > mx then v = mx end
    return v
end

local function copyTable(t)
    local out = {}
    for k, v in pairs(t or {}) do out[k] = v end
    return out
end

local VISTA_SIDES = {
    back = true, left = true, right = true, top = true, bottom = true, front = true,
}

-- Нормализация конфигурации Vista (каналы/выходы/уровни) для config.cfg
local function normalizeVista(v)
    if type(v) ~= "table" then return nil end
    local out = { channels = {}, selected = 1 }
    if type(v.channels) == "table" then
        for _, ch in ipairs(v.channels) do
            if type(ch) == "table" then
                local sideRaw = ch.side
                local peripheral = tostring(ch.peripheral or ch.device or ch.periph or "")
                if peripheral == "" and type(ch.target) == "string" and ch.target ~= "" then
                    if VISTA_SIDES[ch.target:lower()] then
                        if sideRaw == nil or sideRaw == "" then sideRaw = ch.target end
                    else
                        peripheral = ch.target
                    end
                end
                if peripheral == "" and type(sideRaw) == "string" and sideRaw ~= ""
                    and not VISTA_SIDES[sideRaw:lower()] then
                    peripheral = sideRaw
                    sideRaw = "back"
                end
                local side = tostring(sideRaw or "back"):lower()
                if not VISTA_SIDES[side] then side = "back" end
                local signal = clampNum(ch.signal, 0, 15)
                if signal == nil then signal = clampNum(ch.strength, 0, 15) end
                if signal == nil then signal = 15 else signal = math.floor(signal + 0.5) end
                out.channels[#out.channels + 1] = {
                    id = tostring(ch.id or ("ch" .. tostring(#out.channels + 1))),
                    name = tostring(ch.name or ("Channel " .. tostring(#out.channels + 1))),
                    side = side,
                    peripheral = peripheral,
                    target = (peripheral ~= "" and peripheral or side),
                    signal = signal,
                    on = ch.on == true,
                }
            end
        end
    end
    local sel = clampNum(v.selected, 1, math.max(1, #out.channels))
    out.selected = sel and math.floor(sel + 0.5) or 1
    if #out.channels == 0 then
        -- Пустой список не затирает дефолтные каналы Vista
        return nil
    end
    return out
end

-- Нормализация HEX-цвета вида "#FF5000" / "ff5000" -> "#RRGGBB" (верхний регистр)
function Config.normalizeHex(hex)
    if type(hex) ~= "string" then return nil end
    local h = hex:gsub("^%s+", ""):gsub("%s+$", ""):gsub("#", "")
    if #h ~= 6 or not h:match("^[0-9a-fA-F]+$") then return nil end
    return "#" .. h:upper()
end

function Config.hexToRgb(hex)
    local h = Config.normalizeHex(hex)
    if not h then return nil end
    return tonumber(h:sub(2, 3), 16) or 0, tonumber(h:sub(4, 5), 16) or 0, tonumber(h:sub(6, 7), 16) or 0
end

function Config.rgbToHex(r, g, b)
    local function c(v)
        v = math.floor(tonumber(v) or 0)
        if v < 0 then v = 0 end
        if v > 255 then v = 255 end
        return v
    end
    return string.format("#%02X%02X%02X", c(r), c(g), c(b))
end

function Config.defaults()
    local out = copyTable(Config.DEFAULTS)
    out.secondarySlot = { dx = Config.DEFAULTS.secondarySlot.dx, dy = Config.DEFAULTS.secondarySlot.dy }
    out.screens = {}
    out.screenSlots = {}
    return out
end

function Config.normalize(cfg)
    local out = Config.defaults()
    if type(cfg) ~= "table" then return out end
    local theme = Config.normalizeHex(cfg.theme)
    if theme then out.theme = theme end
    if type(cfg.language) == "string" then
        local l = cfg.language:upper()
        if l == "RU" or l == "EN" then out.language = l end
    end
    local vol = clampNum(cfg.volume, 0, 100)
    if vol then out.volume = math.floor(vol + 0.5) end
    if type(cfg.muted) == "boolean" then out.muted = cfg.muted end
    -- Расположение двух экранов
    local slot = cfg.secondarySlot
    if type(slot) == "table" then
        local dx = clampNum(slot.dx, -1, 1)
        local dy = clampNum(slot.dy, -1, 1)
        dx = dx and math.floor(dx + 0.5) or out.secondarySlot.dx
        dy = dy and math.floor(dy + 0.5) or out.secondarySlot.dy
        out.secondarySlot = { dx = dx, dy = dy }
    end
    if type(cfg.screens) == "table" then
        local p = cfg.screens.primary
        local s = cfg.screens.secondary
        out.screens = {
            primary = (type(p) == "string" and p ~= "") and p or nil,
            secondary = (type(s) == "string" and s ~= "") and s or nil,
        }
    end
    if type(cfg.gpuEnabled) == "boolean" then out.gpuEnabled = cfg.gpuEnabled end
    local idle = tonumber(cfg.renderIdleSec)
    if idle == 120 or idle == 300 or idle == 0 then out.renderIdleSec = math.floor(idle) end
    local pvol = clampNum(cfg.playerVolume, 0, 100)
    if pvol then out.playerVolume = math.floor(pvol + 0.5) end
    if type(cfg.playerLoop) == "boolean" then out.playerLoop = cfg.playerLoop end
    if type(cfg.screenSlots) == "table" then
        out.screenSlots = {}
        for id, slot in pairs(cfg.screenSlots) do
            if type(id) == "string" and type(slot) == "table" then
                local dx = clampNum(slot.dx, -1, 1)
                local dy = clampNum(slot.dy, -1, 1)
                if dx and dy then
                    out.screenSlots[id] = { dx = math.floor(dx + 0.5), dy = math.floor(dy + 0.5) }
                end
            end
        end
    end
    local vista = normalizeVista(cfg.vista)
    if vista then out.vista = vista end
    return out
end

local function readText(path)
    local text = nil
    pcall(function()
        if type(fs) ~= "table" or type(fs.open) ~= "function" then return end
        local f = fs.open(path, "r")
        if not f then return end
        local ok, raw = pcall(function() return f.readAll() end)
        pcall(function() f.close() end)
        if ok and type(raw) == "string" then text = raw end
    end)
    return text
end

function Config.serialize(cfg)
    local norm = Config.normalize(cfg)
    local ok, text = pcall(function()
        if type(textutils) == "table" and type(textutils.serialise) == "function" then
            return textutils.serialise(norm)
        end
        return nil
    end)
    if ok and type(text) == "string" and text ~= "" then return text end
    return string.format('{ theme = "%s", language = "%s", volume = %d, muted = %s }',
        norm.theme, norm.language, norm.volume, norm.muted and "true" or "false")
end

function Config.deserialize(raw)
    if type(raw) ~= "string" or raw == "" then return nil end
    local data = nil
    pcall(function()
        if type(textutils) == "table" and type(textutils.unserialise) == "function" then
            local res = textutils.unserialise(raw)
            if type(res) == "table" then data = res end
        end
    end)
    if type(data) ~= "table" then
        pcall(function()
            if type(textutils) == "table" and type(textutils.unserialiseJSON) == "function" then
                local res = textutils.unserialiseJSON(raw)
                if type(res) == "table" then data = res end
            end
        end)
    end
    if type(data) ~= "table" then return nil end
    return Config.normalize(data)
end

function Config.save(cfg)
    local norm = Config.normalize(cfg)
    local text = Config.serialize(norm)
    if type(text) ~= "string" then return false end
    local ok = pcall(function()
        if type(fs) ~= "table" or type(fs.open) ~= "function" then error("fs unavailable") end
        if type(fs.exists) == "function" and not fs.exists("axis") then
            if type(fs.makeDir) == "function" then pcall(fs.makeDir, "axis") end
        end
        local f = fs.open(Config.TMP, "w")
        if not f then error("cannot open temp config") end
        local okW, wrote = pcall(function() return f.write(text) end)
        pcall(function() f.close() end)
        if not okW or wrote == false then error("cannot write temp config") end
        local moved = false
        if type(fs.move) == "function" then
            local okM, resM = pcall(fs.move, Config.TMP, Config.FILE)
            moved = okM and resM ~= false
        end
        if not moved then
            -- Запасной путь для ФС, не перезаписывающих файл при move
            if type(fs.delete) == "function" then pcall(fs.delete, Config.FILE) end
            if type(fs.move) == "function" then
                local okM2, resM2 = pcall(fs.move, Config.TMP, Config.FILE)
                moved = okM2 and resM2 ~= false
            end
        end
        if not moved then
            local f2 = fs.open(Config.FILE, "w")
            if not f2 then error("cannot write config") end
            local okW2, wrote2 = pcall(function() return f2.write(text) end)
            pcall(function() f2.close() end)
            pcall(fs.delete, Config.TMP)
            if not okW2 or wrote2 == false then error("cannot write config") end
        end
        if type(textutils) == "table" and type(textutils.serialise) == "function" then
            -- Проверка целостности записанного файла (только чтение, без побочных эффектов)
            local check = readText(Config.FILE)
            if check and Config.deserialize(check) == nil then error("verify failed") end
        end
    end)
    return ok
end

-- Чтение конфигурации. Возвращает cfg, existed, stateText.
-- existed=false, если файла не было или он был повреждён (тогда создаётся DEFAULT_CONFIG).
function Config.load()
    local existed = false
    pcall(function()
        if type(fs) == "table" and type(fs.exists) == "function" then
            existed = fs.exists(Config.FILE) == true
        end
    end)
    local raw = existed and readText(Config.FILE) or nil
    local cfg = Config.deserialize(raw)
    if type(cfg) ~= "table" then
        local fresh = Config.defaults()
        Config.save(fresh)
        return fresh, false, existed and "recovered" or "missing"
    end
    return cfg, true, "ok"
end

Config.saveConfig = Config.save

return Config
