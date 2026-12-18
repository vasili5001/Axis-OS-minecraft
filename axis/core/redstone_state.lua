-- axis/core/redstone_state.lua — Redstone Persistence для Axis OS 1.
-- Сохраняет выходы всех 6 сторон (analog 0..15 + bundled 0..65535) в компактный
-- файл /axis/data/redstone_state.tbl (~0.5 KB) и мгновенно восстанавливает их при старте.
-- Тройная защита: хуки на redstone.set* (debounce 0.2с через os.startTimer, без пауз),
-- обёртка os.reboot/os.shutdown + saveNow() при завершении главного цикла, атомарная
-- запись через .tmp -> delete -> move с проверкой fs.getFreeSpace("/"). Время — только
-- os.epoch("utc"). Все вызовы fs/redstone/textutils обёрнуты в pcall.

local R = {}
R.VERSION = 1
R.FILE = "axis/data/redstone_state.tbl"
R.TMP = R.FILE .. ".tmp"
R.DEBOUNCE_SEC = 0.2
R.HOOK_GLOBAL_REDSTONE = true
R.MAX_BUNDLED = 65535
R.SIDES = { "top", "bottom", "left", "right", "front", "back" }

local SIDE_SET = {}
for _, s in ipairs(R.SIDES) do SIDE_SET[s] = true end

local restoring = false
local pendingTimer = nil
local lastSavedKey = nil
local lastWarning = nil
local userSettingsProvider = nil
local hooksInstalled = false
local originals = {}
local powerHookedOs = setmetatable({}, { __mode = "k" })
local settings = { autoRestore = true, restoreBundled = true, inSide = "back", outSide = "front" }

local function clampInt(v, mn, mx)
    v = tonumber(v) or 0
    if v ~= v then v = 0 end
    v = math.floor(v + 0.5)
    if v < mn then v = mn end
    if v > mx then v = mx end
    return v
end

local function epochMs()
    if type(os) == "table" and type(os.epoch) == "function" then
        local ok, v = pcall(os.epoch, "utc")
        if ok and type(v) == "number" then return math.floor(v) end
    end
    return 0
end

local function warn(msg)
    lastWarning = tostring(msg)
    pcall(function() R.lastWarning = lastWarning end)
    if type(print) == "function" then pcall(print, "[Axis] redstone_state: " .. lastWarning) end
end

local function getSidesList()
    local list, seen = {}, {}
    local rs = redstone
    if type(rs) == "table" and type(rs.getSides) == "function" then
        local ok, sides = pcall(rs.getSides)
        if ok and type(sides) == "table" then
            for _, s in ipairs(sides) do
                if type(s) == "string" and SIDE_SET[s] and not seen[s] then
                    seen[s] = true
                    list[#list + 1] = s
                end
            end
        end
    end
    for _, s in ipairs(R.SIDES) do
        if not seen[s] then
            seen[s] = true
            list[#list + 1] = s
        end
    end
    return list
end

local function captureSides()
    local out = {}
    local rs = redstone
    local hasAnalog = type(rs) == "table" and type(rs.getAnalogOutput) == "function"
    local hasOutput = type(rs) == "table" and type(rs.getOutput) == "function"
    local hasBundled = type(rs) == "table" and type(rs.getBundledOutput) == "function"
    for _, side in ipairs(getSidesList()) do
        local analog, bundled = 0, 0
        if hasAnalog then
            local ok, v = pcall(rs.getAnalogOutput, side)
            if ok and type(v) == "number" then analog = clampInt(v, 0, 15) end
        elseif hasOutput then
            local ok, v = pcall(rs.getOutput, side)
            if ok and v then analog = 15 end
        end
        if hasBundled then
            local ok, v = pcall(rs.getBundledOutput, side)
            if ok and type(v) == "number" then bundled = clampInt(v, 0, R.MAX_BUNDLED) end
        end
        out[side] = { analog = analog, bundled = bundled }
    end
    return out
end

local function currentSettings()
    local out = {
        autoRestore = settings.autoRestore ~= false,
        restoreBundled = settings.restoreBundled ~= false,
        inSide = SIDE_SET[settings.inSide] and settings.inSide or "back",
        outSide = SIDE_SET[settings.outSide] and settings.outSide or "front",
    }
    if type(userSettingsProvider) == "function" then
        local ok, extra = pcall(userSettingsProvider)
        if ok and type(extra) == "table" then
            if type(extra.inSide) == "string" and SIDE_SET[extra.inSide] then out.inSide = extra.inSide end
            if type(extra.outSide) == "string" and SIDE_SET[extra.outSide] then out.outSide = extra.outSide end
            if type(extra.mode) == "string" then out.mode = extra.mode end
            if type(extra.preset) == "string" then out.preset = extra.preset end
            if type(extra.labels) == "table" then
                local labels = {}
                for _, side in ipairs(R.SIDES) do
                    local v = extra.labels[side]
                    if type(v) == "string" and #v <= 24 then labels[side] = v end
                end
                out.labels = labels
            end
        end
    end
    return out
end

local function makeData()
    return {
        version = R.VERSION,
        savedAtMs = epochMs(),
        settings = currentSettings(),
        sides = captureSides(),
    }
end

-- Ключ снимка без savedAtMs: по нему определяется, изменилось ли что-то реально.
local function buildKey(data)
    local s = data.settings or {}
    local parts = {
        tostring(data.version),
        s.autoRestore ~= false and "1" or "0",
        s.restoreBundled ~= false and "1" or "0",
        tostring(s.inSide or "back"),
        tostring(s.outSide or "front"),
    }
    if s.mode then parts[#parts + 1] = "m=" .. tostring(s.mode) end
    if s.preset then parts[#parts + 1] = "p=" .. tostring(s.preset) end
    if type(s.labels) == "table" then
        for _, side in ipairs(R.SIDES) do
            if s.labels[side] then parts[#parts + 1] = side .. ":" .. tostring(s.labels[side]) end
        end
    end
    for _, side in ipairs(R.SIDES) do
        local e = data.sides and data.sides[side]
        parts[#parts + 1] = side .. "=" .. tostring(e and e.analog or 0) .. "," .. tostring(e and e.bundled or 0)
    end
    return table.concat(parts, "|")
end

local function normalizeLoaded(raw)
    if type(raw) ~= "table" then return nil, "not a table" end
    if tonumber(raw.version) ~= R.VERSION then return nil, "bad version" end
    if type(raw.sides) ~= "table" then return nil, "no sides" end
    local out = { version = R.VERSION, savedAtMs = tonumber(raw.savedAtMs) or 0, settings = {}, sides = {} }
    local rs = type(raw.settings) == "table" and raw.settings or {}
    out.settings.autoRestore = rs.autoRestore ~= false
    out.settings.restoreBundled = rs.restoreBundled ~= false
    out.settings.inSide = (type(rs.inSide) == "string" and SIDE_SET[rs.inSide]) and rs.inSide or "back"
    out.settings.outSide = (type(rs.outSide) == "string" and SIDE_SET[rs.outSide]) and rs.outSide or "front"
    if type(rs.mode) == "string" then out.settings.mode = rs.mode end
    if type(rs.preset) == "string" then out.settings.preset = rs.preset end
    if type(rs.labels) == "table" then
        local labels = {}
        for _, side in ipairs(R.SIDES) do
            local v = rs.labels[side]
            if type(v) == "string" and #v <= 24 then labels[side] = v end
        end
        out.settings.labels = labels
    end
    for _, side in ipairs(R.SIDES) do
        local e = raw.sides[side]
        if type(e) == "table" then
            -- analog: кламп в 0..15; bundled: целое 0..65535
            local analog = clampInt(e.analog, 0, 15)
            local bundled = 0
            if type(e.bundled) == "number" and e.bundled == e.bundled then
                bundled = clampInt(e.bundled, 0, R.MAX_BUNDLED)
            end
            out.sides[side] = { analog = analog, bundled = bundled }
        else
            out.sides[side] = { analog = 0, bundled = 0 }
        end
    end
    return out
end

local function readText(path)
    local text = nil
    pcall(function()
        if type(fs) ~= "table" or type(fs.open) ~= "function" then return end
        local f = fs.open(path, "r")
        if not f then return end
        local okR, data = pcall(function() return f.readAll() end)
        pcall(function() f.close() end)
        if okR and type(data) == "string" then text = data end
    end)
    return text
end

local function fileExists(path)
    local ok, ex = pcall(function()
        return type(fs) == "table" and type(fs.exists) == "function" and fs.exists(path) == true
    end)
    return ok and ex == true
end

local function ensureDir(dir)
    if type(dir) ~= "string" or dir == "" then return end
    if type(fs) ~= "table" or type(fs.makeDir) ~= "function" then return end
    local cur = ""
    for seg in dir:gmatch("[^/]+") do
        cur = (cur == "") and seg or (cur .. "/" .. seg)
        if not fileExists(cur) then pcall(fs.makeDir, cur) end
    end
end

local function cancelPendingTimer()
    if pendingTimer ~= nil then
        pcall(function()
            if type(os) == "table" and type(os.cancelTimer) == "function" then os.cancelTimer(pendingTimer) end
        end)
        pendingTimer = nil
    end
end

-- Синхронное сохранение. force=true пишет даже если снимок не изменился (resetAll).
function R.saveNow(force)
    local okData, data = pcall(makeData)
    if not okData or type(data) ~= "table" then
        R.lastError = "snapshot failed"
        return false, R.lastError
    end
    local okKey, key = pcall(buildKey, data)
    if not okKey then
        R.lastError = "key failed"
        return false, R.lastError
    end
    if not force and lastSavedKey ~= nil and key == lastSavedKey then
        return false, "unchanged"
    end
    local text = nil
    pcall(function()
        if type(textutils) == "table" and type(textutils.serialise) == "function" then
            local okS, res = pcall(textutils.serialise, data, true)
            if okS and type(res) == "string" then text = res end
            if not text then
                local okS2, res2 = pcall(textutils.serialise, data)
                if okS2 and type(res2) == "string" then text = res2 end
            end
        end
    end)
    if type(text) ~= "string" or text == "" then
        R.lastError = "serialise failed"
        return false, R.lastError
    end
    -- Проверка свободного места перед записью
    local free = nil
    pcall(function()
        if type(fs) == "table" and type(fs.getFreeSpace) == "function" then
            local okF, v = pcall(fs.getFreeSpace, "/")
            if okF and type(v) == "number" then free = v end
        end
    end)
    if free ~= nil and free < (#text + 16) then
        R.lastError = "no space"
        return false, R.lastError
    end
    local okW, errW = pcall(function()
        if type(fs) ~= "table" or type(fs.open) ~= "function" then error("fs unavailable") end
        local dir = R.FILE:match("^(.*)/[^/]+$")
        ensureDir(dir)
        local f = fs.open(R.TMP, "w")
        if not f then error("cannot open tmp") end
        local okWrite, wrote = pcall(function() return f.write(text) end)
        pcall(function() f.close() end)
        if not okWrite or wrote == false then error("write failed") end
        if type(fs.delete) == "function" then pcall(fs.delete, R.FILE) end
        if type(fs.move) ~= "function" then error("fs.move unavailable") end
        local okM, resM = pcall(fs.move, R.TMP, R.FILE)
        if not okM or resM == false then error("move failed") end
    end)
    if not okW then
        pcall(function()
            if type(fs) == "table" and type(fs.delete) == "function" then fs.delete(R.TMP) end
        end)
        R.lastError = tostring(errW)
        return false, R.lastError
    end
    lastSavedKey = key
    cancelPendingTimer()
    R.lastError = nil
    R.saveCount = (R.saveCount or 0) + 1
    return true
end
R.flush = R.saveNow

-- Debounce: планирует сохранение через R.DEBOUNCE_SEC (os.startTimer), без sleep().
local function markDirty()
    if restoring then return false end
    local okData, data = pcall(makeData)
    if not okData or type(data) ~= "table" then return false end
    local key = buildKey(data)
    if lastSavedKey ~= nil and key == lastSavedKey then return false end
    if pendingTimer == nil and type(os) == "table" and type(os.startTimer) == "function" then
        local ok, tid = pcall(os.startTimer, R.DEBOUNCE_SEC)
        if ok and tid ~= nil then pendingTimer = tid end
    end
    return true
end
R.markDirty = markDirty
R.noteChange = markDirty

-- Главный цикл ОС вызывает onTimer(p1) для каждого timer-события.
function R.onTimer(timerId)
    if pendingTimer ~= nil and timerId == pendingTimer then
        pendingTimer = nil
        R.saveNow(false)
        return true
    end
    return false
end

function R.isRestoring() return restoring end
function R.getWarning() return lastWarning end
function R.getSettings() return currentSettings() end
function R.bindUserSettings(fn)
    userSettingsProvider = (type(fn) == "function") and fn or nil
end

function R.restore()
    local text = nil
    local existed = fileExists(R.FILE)
    if existed then text = readText(R.FILE) end
    local data, status = nil, "missing"
    if existed then
        if type(text) ~= "string" or text == "" then
            status = "empty"
        else
            local parsed = nil
            pcall(function()
                if type(textutils) == "table" and type(textutils.unserialise) == "function" then
                    parsed = textutils.unserialise(text)
                end
            end)
            if type(parsed) ~= "table" then
                status = "corrupt"
            else
                local err
                data, err = normalizeLoaded(parsed)
                status = data and "ok" or tostring(err or "invalid")
            end
        end
    end
    if not data then
        -- Битый/пустой/отсутствующий файл: чистое состояние, старый файл не трогаем
        -- до первого реального изменения выходов или явного resetAll().
        warn(tostring(status) .. ", starting clean")
        settings = { autoRestore = true, restoreBundled = true, inSide = "back", outSide = "front" }
    else
        local rs = data.settings or {}
        settings = {
            autoRestore = rs.autoRestore ~= false,
            restoreBundled = rs.restoreBundled ~= false,
            inSide = SIDE_SET[rs.inSide] and rs.inSide or "back",
            outSide = SIDE_SET[rs.outSide] and rs.outSide or "front",
            mode = rs.mode,
            preset = rs.preset,
            labels = rs.labels,
        }
        if settings.autoRestore then
            restoring = true
            local r = redstone
            for _, side in ipairs(R.SIDES) do
                local e = data.sides[side] or { analog = 0, bundled = 0 }
                local level = clampInt(e.analog, 0, 15)
                local mask = clampInt(e.bundled, 0, R.MAX_BUNDLED)
                if type(r) == "table" then
                    if type(r.setAnalogOutput) == "function" then
                        pcall(r.setAnalogOutput, side, level)
                    elseif type(r.setAnalogueOutput) == "function" then
                        pcall(r.setAnalogueOutput, side, level)
                    elseif type(r.setOutput) == "function" then
                        pcall(r.setOutput, side, level > 0)
                    end
                    if settings.restoreBundled and type(r.setBundledOutput) == "function" then
                        pcall(r.setBundledOutput, side, mask)
                    end
                end
            end
            restoring = false
        end
    end
    -- Текущее состояние считаем отправной точкой, чтобы saveNow() без изменений не писал на диск.
    restoring = true
    local okData, cur = pcall(makeData)
    restoring = false
    if okData and type(cur) == "table" then
        lastSavedKey = buildKey(cur)
    else
        lastSavedKey = nil
    end
    local out = currentSettings()
    out.status = status
    return out
end

-- Глобальные хуки redstone.setOutput / setAnalogOutput / setAnalogueOutput / setBundledOutput.
function R.installHooks()
    if hooksInstalled then return true end
    if type(redstone) ~= "table" then return false end
    local function wrap(name)
        local orig = redstone[name]
        if type(orig) ~= "function" then return end
        originals[name] = orig
        redstone[name] = function(...)
            local res = table.pack(pcall(orig, ...))
            if not res[1] then error(res[2], 0) end
            if not restoring then pcall(markDirty) end
            return table.unpack(res, 2, res.n)
        end
    end
    wrap("setOutput")
    wrap("setAnalogOutput")
    wrap("setAnalogueOutput")
    wrap("setBundledOutput")
    hooksInstalled = true
    return true
end

function R.uninstallHooks()
    if not hooksInstalled then return end
    if type(redstone) == "table" then
        for name, orig in pairs(originals) do redstone[name] = orig end
    end
    originals = {}
    hooksInstalled = false
end

-- Обёртка os.reboot / os.shutdown с защитой от рекурсии: перед выключением — saveNow().
function R.installPowerHooks(osLib)
    osLib = osLib or os
    if type(osLib) ~= "table" then return false end
    if powerHookedOs[osLib] then return true end
    local function make(orig)
        if type(orig) ~= "function" then return nil end
        return function(...)
            if R._inPower then return orig(...) end
            R._inPower = true
            pcall(R.saveNow, false)
            R._inPower = false
            return orig(...)
        end
    end
    if type(osLib.reboot) == "function" then osLib.reboot = make(osLib.reboot) end
    if type(osLib.shutdown) == "function" then osLib.shutdown = make(osLib.shutdown) end
    powerHookedOs[osLib] = true
    return true
end

-- Аварийный сброс: обнулить все выходы (analog + bundled) и принудительно записать состояние.
function R.resetAll(opts)
    restoring = true
    local r = redstone
    if type(r) == "table" then
        for _, side in ipairs(getSidesList()) do
            if type(r.setAnalogOutput) == "function" then
                pcall(r.setAnalogOutput, side, 0)
            elseif type(r.setAnalogueOutput) == "function" then
                pcall(r.setAnalogueOutput, side, 0)
            elseif type(r.setOutput) == "function" then
                pcall(r.setOutput, side, false)
            end
            if type(r.setBundledOutput) == "function" then pcall(r.setBundledOutput, side, 0) end
        end
    end
    restoring = false
    if type(opts) == "table" then
        if opts.autoRestore ~= nil then settings.autoRestore = opts.autoRestore ~= false end
        if opts.restoreBundled ~= nil then settings.restoreBundled = opts.restoreBundled ~= false end
    end
    return R.saveNow(true)
end

function R.setAutoRestore(v)
    settings.autoRestore = v ~= false
    return markDirty()
end

function R.setRestoreBundled(v)
    settings.restoreBundled = v ~= false
    return markDirty()
end

return R
