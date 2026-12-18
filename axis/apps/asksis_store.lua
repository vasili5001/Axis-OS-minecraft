-- axis/apps/asksis_store.lua — компактное хранилище Asksis: настройки, закладки, история, мини-кэш.
-- Жёсткий лимит: суммарно <= 48 KB в /axis/asksis; перед каждой записью проверяется
-- fs.getFreeSpace("/"); старые записи вытесняются по LRU. Страницы Reader/видео не пишутся.
local S = {}
S.CAP = 48 * 1024
S.DIR = "axis/asksis"
S.FILES = { settings = "settings.json", bookmarks = "bookmarks.json", history = "history.json", cache = "cache.json" }
local RESERVE = 1024
local MAX_BM = 32
local MAX_HIST = 40
local MAX_CACHE = 8

local function nowMs()
    if type(os) == "table" and type(os.epoch) == "function" then
        local ok, v = pcall(os.epoch, "utc")
        if ok and type(v) == "number" then return v end
    end
    return 0
end
S.nowMs = nowMs

local function trim(s) s = tostring(s or "") return (s:gsub("^[ \t\r\n]+", ""):gsub("[ \t\r\n]+$", "")) end

local function copy(v)
    if type(v) ~= "table" then return v end
    local o = {}
    for k, val in pairs(v) do o[k] = copy(val) end
    return o
end

local function defaultSettings()
    return {
        backend = "",                -- настраиваемый URL бэкенда, напр. https://vasili5000.art/asksis
        wikiLang = "ru", city = "", ytMode = "video", readerMode = "compact",
        radio = {}, dinoBest = 0,
    }
end
S.defaultSettings = defaultSettings

local function pathOf(name) return S.DIR .. "/" .. S.FILES[name] end
local function ensureDir()
    if type(fs) ~= "table" then return false end
    pcall(function()
        if not fs.exists(S.DIR) then fs.makeDir("axis"); fs.makeDir(S.DIR) end
    end)
    return true
end

local function readRaw(path)
    if type(fs) ~= "table" then return nil end
    local ok, raw = pcall(function()
        if not fs.exists(path) or fs.isDir(path) then return nil end
        local f = fs.open(path, "r")
        if not f then return nil end
        local r = f.readAll() or ""
        pcall(function() f.close() end)
        return r
    end)
    if ok and type(raw) == "string" and raw ~= "" then return raw end
    return nil
end

local function decodeJSON(raw)
    if type(raw) ~= "string" or raw == "" then return nil end
    if type(textutils) == "table" and type(textutils.unserialiseJSON) == "function" then
        local ok, v = pcall(textutils.unserialiseJSON, raw)
        if ok and type(v) == "table" then return v end
    end
    if type(textutils) == "table" and type(textutils.unserialize) == "function" then
        local ok, v = pcall(textutils.unserialize, raw)
        if ok and type(v) == "table" then return v end
    end
    return nil
end

local function encodeJSON(v)
    if type(textutils) ~= "table" then return nil end
    local ok, json
    if type(textutils.serialiseJSON) == "function" then
        ok, json = pcall(textutils.serialiseJSON, v)
    elseif type(textutils.serializeJSON) == "function" then
        ok, json = pcall(textutils.serializeJSON, v)
    end
    if ok and type(json) == "string" and json ~= "" then return json end
    return nil
end

local function fileBytes(path)
    if type(fs) ~= "table" then return 0 end
    local ok, sz = pcall(function()
        if fs.exists(path) then return fs.getSize and fs.getSize(path) or 0 end
        return 0
    end)
    return ok and tonumber(sz) or 0
end

function S.dirBytes()
    local total = 0
    for _, fn in pairs(S.FILES) do total = total + fileBytes(S.DIR .. "/" .. fn) end
    return total
end

function S.stats()
    local free = nil
    local ok, v = pcall(function() return fs.getFreeSpace("/") end)
    if ok and type(v) == "number" then free = v end
    return { used = S.dirBytes(), cap = S.CAP, free = free }
end

local function freeEnough(extra)
    local ok, free = pcall(function() return fs.getFreeSpace("/") end)
    if ok and type(free) == "number" then return free >= extra + RESERVE end
    return true
end

-- Атомарная запись JSON с проверкой места и бюджета (<= 48 KB).
local function writeFile(name, data, maxBytes)
    if type(fs) ~= "table" then return false end
    ensureDir()
    local json = encodeJSON(data)
    if not json then return false end
    maxBytes = maxBytes or (16 * 1024)
    if #json > maxBytes then return false end
    local path = pathOf(name)
    local old = fileBytes(path)
    -- Бюджет: при превышении 48 KB освобождаем место, вытесняя кэш/историю.
    if S.dirBytes() - old + #json > S.CAP then
        if not S._evicting then
            S._evicting = true
            S.evictFor(#json - old)
            S._evicting = nil
        end
        if S.dirBytes() - old + #json > S.CAP then return false end
    end
    if not freeEnough(#json) then return false end
    local tmp = path .. ".tmp"
    local okW = pcall(function()
        local f = fs.open(tmp, "w")
        if not f then error("open") end
        f.write(json)
        pcall(function() f.close() end)
    end)
    if not okW then pcall(fs.delete, tmp); return false end
    local okM = pcall(function()
        if fs.exists(path) then fs.delete(path) end
        fs.move(tmp, path)
    end)
    if not okM then
        pcall(fs.delete, tmp)
        -- прямая перезапись, если move не сработал
        local okD = pcall(function()
            local f = fs.open(path, "w")
            if not f then error("open") end
            f.write(json)
            pcall(function() f.close() end)
        end)
        if not okD or fileBytes(path) ~= #json then return false end
    end
    return true
end

-- Вытеснение: чистим кэш (самые старые), затем историю, затем лишние закладки.
function S.evictFor(needBytes)
    local changed = false
    -- кэш
    local cache = S.read("cache")
    if type(cache.entries) == "table" and #cache.entries > 0 then
        while #cache.entries > 0 and S.dirBytes() + needBytes > S.CAP do
            table.remove(cache.entries, 1)
            S.rawWrite("cache", cache, 20 * 1024)
            changed = true
        end
    end
    local hist = S.read("history")
    if type(hist.entries) == "table" then
        while #hist.entries > 0 and S.dirBytes() + needBytes > S.CAP do
            table.remove(hist.entries, #hist.entries)
            S.rawWrite("history", hist, 16 * 1024)
            changed = true
        end
        if #hist.entries == 0 and S.dirBytes() + needBytes > S.CAP then
            pcall(fs.delete, pathOf("history")); changed = true
        end
    end
    local bm = S.read("bookmarks")
    if type(bm.entries) == "table" then
        while #bm.entries > 2 and S.dirBytes() + needBytes > S.CAP do
            table.remove(bm.entries, #bm.entries)
            S.rawWrite("bookmarks", bm, 8 * 1024)
            changed = true
        end
    end
    return changed
end

function S.rawWrite(name, data, maxBytes)
    return writeFile(name, data, maxBytes)
end

local function defaultData(name)
    if name == "settings" then return defaultSettings() end
    if name == "bookmarks" or name == "history" then return { entries = {} } end
    if name == "cache" then return { entries = {} } end
    return {}
end

function S.read(name)
    local base = copy(defaultData(name))
    local raw = readRaw(pathOf(name))
    local data = decodeJSON(raw)
    if type(data) ~= "table" then return base end
    if name == "settings" then
        for k, v in pairs(base) do
            if data[k] ~= nil and type(data[k]) == type(v) then base[k] = data[k] end
        end
        if base.wikiLang ~= "en" and base.wikiLang ~= "ru" then base.wikiLang = "ru" end
        if base.ytMode ~= "audio" and base.ytMode ~= "video" then base.ytMode = "video" end
        if base.readerMode ~= "normal" and base.readerMode ~= "compact" then base.readerMode = "compact" end
        if type(base.radio) ~= "table" then base.radio = {} end
        if type(base.backend) ~= "string" then base.backend = "" end
        if type(base.city) ~= "string" then base.city = "" end
        if type(base.dinoBest) ~= "number" then base.dinoBest = 0 end
        return base
    end
    if type(data.entries) == "table" then base.entries = data.entries end
    return base
end

function S.saveSettings(settings)
    local s = copy(settings or {})
    local def = defaultSettings()
    for k, v in pairs(def) do if s[k] == nil or type(s[k]) ~= type(v) then s[k] = v end end
    if type(s.radio) == "table" and #s.radio > 8 then
        local cut = {}
        for i = 1, 8 do cut[i] = s.radio[i] end
        s.radio = cut
    end
    return writeFile("settings", s, 6 * 1024)
end

function S.saveBookmarks(entries)
    entries = type(entries) == "table" and entries or {}
    while #entries > MAX_BM do table.remove(entries, #entries) end
    return writeFile("bookmarks", { entries = entries }, 10 * 1024)
end

function S.saveHistory(entries)
    entries = type(entries) == "table" and entries or {}
    while #entries > MAX_HIST do table.remove(entries, #entries) end
    return writeFile("history", { entries = entries }, 16 * 1024)
end

function S.saveCache(entries)
    entries = type(entries) == "table" and entries or {}
    -- при переполнении удаляем самые старые по ts
    table.sort(entries, function(a, b) return (a.ts or 0) < (b.ts or 0) end)
    while #entries > MAX_CACHE do table.remove(entries, 1) end
    return writeFile("cache", { entries = entries }, 20 * 1024)
end

S.MAX_CACHE = MAX_CACHE
S.MAX_HIST = MAX_HIST
S.MAX_BM = MAX_BM
S.trim = trim
S.freeEnough = freeEnough
S.readRaw = readRaw

-- Безопасное сохранение текста в /notes/<slug>.txt (только по явному клику).
function S.saveNote(title, text)
    if type(fs) ~= "table" then return false, "No filesystem" end
    text = tostring(text or "")
    if text == "" then return false, "Empty text" end
    local slug = tostring(title or "asksis")
    if type(Tactility) == "table" and type(Tactility.translit) == "function" then
        pcall(function() slug = Tactility.translit(slug) end)
    end
    slug = slug:lower():gsub("[\128-\255]", ""):gsub("[ \t\r\n]+", "_"):gsub("[^%w_%-]", ""):gsub("_+", "_"):gsub("^_+", ""):gsub("_+$", "")
    if slug == "" then slug = "asksis" end
    slug = slug:sub(1, 32)
    if not freeEnough(#text) then return false, "Out of space" end
    pcall(function()
        if not fs.exists("notes") then fs.makeDir("notes") end
    end)
    local path = "notes/" .. slug .. ".txt"
    local n = 2
    while n < 100 do
        local okE, ex = pcall(fs.exists, path)
        if not (okE and ex) then break end
        path = "notes/" .. slug .. "_" .. n .. ".txt"; n = n + 1
    end
    local ok = pcall(function()
        local f = fs.open(path, "w")
        if not f then error("open") end
        f.write(text)
        pcall(function() f.close() end)
    end)
    if not ok then return false, "Write error" end
    return true, path
end

function S.dayNumber()
    return math.floor(nowMs() / 86400000)
end

return S
