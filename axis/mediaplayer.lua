-- axis/mediaplayer.lua — объединённый Media Player / Video для Axis 1.
-- Одно приложение (id "video") с двумя режимами-вкладками:
--   * Stream / Поток — WebSocket-поток JPEG+DFPWM (axis_media_server.py) и
--     HTTP-библиотека видео с локального сервера (httpUrl в axis/media.json,
--     список из /api/videos; при Domain not permitted — подсказка про
--     computercraft-server.toml -> http.rules);
--   * Displays / Экраны — отправка URL/файла на подключённый экран WATERFrAMES
--     (CC: WATERMeDIA) и управление Play / Pause / Stop / Mute / Volume.
-- Периферия ищется через Modules.refresh() (peripheral.getNames/getMethods),
-- дополнительно вызываются peripheral.find("waterframes"/"watermedia"); все
-- обращения к периферии и HTTP обёрнуты в pcall.

local M = {}

M.appId = "video"
M.directFrames = nil

local WM_METHOD_NAMES = {
    "getUrl", "setUrl", "play", "pause", "stop", "getActive", "setActive",
    "getPause", "setPause", "getPaused", "setPaused", "isPaused", "isActive",
    "getMute", "setMute", "isMuted", "setMuted", "getVolume", "setVolume",
    "getTick", "getMaxTick",
}

local function wmCall(p, method, ...)
    if not p or type(p.methods) ~= "table" or not p.methods[method] then
        return false, nil
    end
    if type(Modules) ~= "table" or type(Modules.callPeriph) ~= "function" then
        return false, nil
    end
    local ok, innerOk, r1, r2 = pcall(Modules.callPeriph, p.name, method, ...)
    if not ok then return false, nil, nil end
    return innerOk, r1, r2
end

local function drawBtn(th, label, x, y, w, h, accent, fn)
    if w <= 0 then return end
    local bg = accent and th.accent or th.card
    drawBox(x, y, w, h, sp(4), bg, true)
    drawBox(x, y, w, h, sp(4), accent and th.accent or th.line, false)
    drawCenteredLabel(clipTextToWidth(tostring(label or ""), w - sp(4), 7, accent and "bold" or nil),
        x + w / 2, y + math.max(sp(2), math.floor((h - sp(9)) / 2)),
        accent and th.bg or th.fg, 7, accent and "bold" or nil)
    if fn then addZone(x, y, w, h, fn) end
end

function M.isApp(id)
    return id == M.appId
end

function M.isVideoFileName(name)
    local low = tostring(name or ""):lower()
    local m = low:match("%.mp4$") or low:match("%.mkv$") or low:match("%.webm$")
        or low:match("%.avi$") or low:match("%.mov$") or low:match("%.m4v$")
        or low:match("%.ts$") or low:match("%.gif$")
    return m ~= nil
end

function M.isLinkFileName(name)
    local low = tostring(name or ""):lower()
    return low:match("%.url$") ~= nil or low:match("%.vid$") ~= nil
end

function M.isVideoEntry(name)
    return M.isVideoFileName(name) == true or M.isLinkFileName(name) == true
end

function M.st()
    if type(state.media) ~= "table" then state.media = {} end
    local m = state.media
    if type(m.sel) ~= "number" then m.sel = 1 end
    if type(m.source) ~= "string" then m.source = "" end
    if type(m.title) ~= "string" then m.title = "" end
    if type(m.msg) ~= "string" then m.msg = "" end
    return m
end

-- Состояние HTTP-библиотеки видео (хранится в state.video.lib)
function M.lib()
    if type(state.video) ~= "table" then state.video = {} end
    if type(state.video.lib) ~= "table" then state.video.lib = {} end
    local lib = state.video.lib
    if type(lib.status) ~= "string" then lib.status = "off" end
    if type(lib.error) ~= "string" then lib.error = "" end
    if type(lib.hint) ~= "string" then lib.hint = "" end
    if type(lib.url) ~= "string" then lib.url = "" end
    if type(lib.videos) ~= "table" then lib.videos = {} end
    if type(lib.lastTry) ~= "number" then lib.lastTry = 0 end
    return lib
end

-- ===== Периферия WATERFrAMES / CC: WATERMeDIA =====

function M.scanPeripherals()
    local found, seen = {}, {}
    if type(Modules) == "table" and type(Modules.refresh) == "function" then
        pcall(Modules.refresh)
    end
    -- 1) Готовый реестр Modules (сканирует peripheral.getNames/getType/getMethods)
    if type(Modules) == "table" and type(Modules.watermediaItems) == "function" then
        local ok, items = pcall(Modules.watermediaItems)
        if ok and type(items) == "table" then
            for _, p in ipairs(items) do
                if type(p) == "table" and type(p.name) == "string" and not seen[p.name]
                    and type(p.methods) == "table" and p.methods.setUrl then
                    seen[p.name] = true
                    found[#found + 1] = { name = p.name, type = tostring(p.type or ""), methods = p.methods }
                end
            end
        end
    end
    -- 2) Прямой скан peripheral.getNames() (+ типы и методы в pcall)
    local names = {}
    if type(peripheral) == "table" and type(peripheral.getNames) == "function" then
        local okN, res = pcall(peripheral.getNames)
        if okN and type(res) == "table" then names = res end
    end
    for _, name in ipairs(names) do
        if not seen[name] then
            local ty = ""
            if type(peripheral.getType) == "function" then
                local okT, t = pcall(peripheral.getType, name)
                if okT and type(t) == "string" then ty = t end
            end
            local methods = {}
            if type(peripheral.getMethods) == "function" then
                local okM, ml = pcall(peripheral.getMethods, name)
                if okM and type(ml) == "table" then
                    for _, m in ipairs(ml) do
                        if type(m) == "string" then methods[m] = true end
                    end
                end
            end
            local low = ty:lower()
            local isWm = low:find("waterframes", 1, true) ~= nil or low:find("watermedia", 1, true) ~= nil
                or low:find("mediadisplay", 1, true) ~= nil
                or (methods.setUrl and methods.getUrl)
                or (methods.setUrl and (methods.setActive or methods.setPause or methods.play))
            if isWm then
                if not methods.setUrl then
                    -- если периферия не отдала список методов, считаем её WATERFrAMES-экраном
                    for _, mn in ipairs(WM_METHOD_NAMES) do methods[mn] = true end
                end
                if methods.setUrl then
                    seen[name] = true
                    found[#found + 1] = { name = name, type = ty, methods = methods }
                end
            end
        end
    end
    -- 3) Явный поиск peripheral.find (результат не обязателен — важен сам вызов в pcall)
    if type(peripheral) == "table" and type(peripheral.find) == "function" then
        pcall(peripheral.find, "waterframes")
        pcall(peripheral.find, "watermedia")
        pcall(peripheral.find, "MediaDisplay")
    end
    M.directFrames = found
    return found
end

function M.frames()
    if M.directFrames == nil then
        pcall(M.scanPeripherals)
    end
    local out = {}
    for _, p in ipairs(M.directFrames or {}) do
        if type(p) == "table" and p.methods and p.methods.setUrl then
            out[#out + 1] = p
        end
    end
    return out
end

function M.refreshDisplays()
    local ok, err = pcall(M.scanPeripherals)
    if not ok then
        M.directFrames = {}
    end
    local list = M.frames()
    local m = M.st()
    if #list == 0 then
        m.msg = Design.t("media_no_frame")
        return 0
    end
    m.sel = clamp(math.floor(tonumber(m.sel) or 1), 1, #list)
    m.msg = ""
    return #list
end

function M.selected()
    local list = M.frames()
    if #list == 0 then return nil, 0, 0 end
    local m = M.st()
    m.sel = math.max(1, math.min(#list, math.floor(m.sel or 1)))
    return list[m.sel], m.sel, #list
end

-- ===== HTTP-библиотека видео (локальный видеосервер) =====

function M.readMediaConfig()
    local cfg = {}
    if type(Functionality) == "table" and type(Functionality.readJSON) == "function" then
        local ok, data = pcall(Functionality.readJSON, "axis/media.json")
        if ok and type(data) == "table" then cfg = data end
    end
    return cfg
end

function M.listUrl(base)
    local u = tostring(base or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if u == "" then return "" end
    if u:match("%.json$") or u:match("/api/videos$") then return u end
    u = u:gsub("/+$", "")
    return u .. "/api/videos"
end

-- Кодирование пути/имени файла для URL (пробелы -> %20, '+' -> %2B и т.п.), '/' сохраняется
function M.urlEncodePath(path)
    local s = tostring(path or ""):gsub("\\", "/"):gsub("^/+", "")
    local out = {}
    for i = 1, #s do
        local b = s:byte(i)
        local c = string.char(b)
        if (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122)
            or c == "-" or c == "_" or c == "." or c == "~" or c == "/" then
            out[#out + 1] = c
        else
            out[#out + 1] = string.format("%%%02X", b)
        end
    end
    return table.concat(out)
end

-- Базовый адрес локального видеосервера из axis/media.json (по умолчанию http://127.0.0.1:8080/)
function M.baseUrl()
    local cfg = M.readMediaConfig()
    local keys = { "baseUrl", "videoBaseUrl", "httpBaseUrl", "httpUrl", "apiUrl" }
    for _, k in ipairs(keys) do
        local v = cfg[k]
        if type(v) == "string" then
            local u = v:gsub("^%s+", ""):gsub("%s+$", "")
            if u ~= "" then
                u = u:gsub("/api/videos/?$", ""):gsub("/+$", "")
                if u:match("%.json$") then
                    local dir = u:match("^(.*)/[^/]+$")
                    if dir and dir:match("^https?://") then return dir .. "/" end
                elseif u:match("^https?://") then
                    return u .. "/"
                end
            end
        end
    end
    return "http://127.0.0.1:8080/"
end

-- Итоговый URL для WATERFrAMES: абсолютный http(s) остаётся как есть,
-- локальный путь получает базовый адрес сервера и URL-кодирование.
function M.resolveUrl(source)
    local s = tostring(source or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" then return "" end
    if s:lower():match("^https?://") then return s end
    local rel = s:gsub("\\", "/"):gsub("^/+", "")
    return M.baseUrl() .. M.urlEncodePath(rel)
end

function M.classifyHttpErr(err)
    local low = tostring(err or ""):lower()
    if low:find("domain not permitted", 1, true)
        or (low:find("domain", 1, true) and (low:find("not permitted", 1, true)
            or low:find("not allowed", 1, true) or low:find("blocked", 1, true))) then
        return "video_http_domain_err", "video_http_domain_hint", "domain"
    end
    if low:find("not permitted", 1, true) or low:find("not allowed", 1, true) then
        return "video_http_domain_err", "video_http_domain_hint", "domain"
    end
    if low:find("disabled", 1, true) then
        return "video_http_disabled_err", "video_http_disabled_hint", "disabled"
    end
    if low:find("refused", 1, true) or low:find("timeout", 1, true) or low:find("timed out", 1, true)
        or low:find("connect", 1, true) or low:find("unreach", 1, true)
        or low:find("no route", 1, true) or low:find("failed", 1, true)
        or low:find("closed", 1, true) or low:find("reset", 1, true) then
        return nil, "video_http_unreach", "unreach"
    end
    return nil, nil, "other"
end

function M.failServer(raw)
    local lib = M.lib()
    local ek, hk = M.classifyHttpErr(raw)
    lib.status = "error"
    lib.pending = nil
    lib.videos = {}
    lib.lastTry = os.clock()
    lib.errKey, lib.hintKey = ek, hk
    if ek then
        lib.error = Design.t(ek)
        lib.hint = hk and Design.t(hk) or ""
    else
        local msg = tostring(raw or "HTTP error")
        if msg == "" then msg = "HTTP error" end
        lib.error = msg
        lib.hint = hk and Design.t(hk) or ""
    end
end

function M.handleServerBody(raw)
    local lib = M.lib()
    local data = nil
    if type(raw) == "string" and raw ~= "" and type(textutils) == "table"
        and type(textutils.unserialiseJSON) == "function" then
        local ok, res = pcall(textutils.unserialiseJSON, raw)
        if ok and type(res) == "table" then data = res end
    end
    if type(data) ~= "table" then
        lib.status = "error"
        lib.pending = nil
        lib.videos = {}
        lib.errKey = "video_http_bad_json"
        lib.hintKey = nil
        lib.error = Design.t("video_http_bad_json")
        lib.hint = ""
        lib.lastTry = os.clock()
        return false
    end
    local entries = nil
    if type(data.videos) == "table" then
        entries = data.videos
    else
        local n = 0
        for _ in pairs(data) do n = n + 1 end
        if n > 0 and data[1] ~= nil then entries = data end
    end
    if type(entries) ~= "table" then entries = {} end
    local base = tostring(lib.url or ""):gsub("/+$", "")
    local out = {}
    for _, v in ipairs(entries) do
        if type(v) == "table" then
            local id = v.id or v.name or v.title
            if type(id) == "string" and id ~= "" then
                local url = v.url or v.src
                if (type(url) ~= "string" or url == "") and base:match("^https?://")
                    and not base:match("%.json$") and not base:match("/api/videos$") then
                    url = base .. "/videos/" .. M.urlEncodePath(id)
                end
                out[#out + 1] = {
                    id = id,
                    title = tostring(v.title or id),
                    duration = tonumber(v.duration) or 0,
                    size = tonumber(v.size) or 0,
                    url = (type(url) == "string") and url or "",
                }
            end
        end
    end
    lib.videos = out
    lib.status = "ok"
    lib.pending = nil
    lib.error = ""
    lib.hint = ""
    lib.errKey, lib.hintKey = nil, nil
    lib.lastTry = os.clock()
    return true
end

function M.loadServerList(force)
    local lib = M.lib()
    local cfg = M.readMediaConfig()
    local base = ""
    if type(cfg.httpUrl) == "string" then base = cfg.httpUrl
    elseif type(cfg.apiUrl) == "string" then base = cfg.apiUrl end
    base = tostring(base or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local now = os.clock()
    if not force then
        if lib.status == "loading" then return false end
        if base == lib.url then
            if lib.status == "ok" then return false end
            if lib.status == "error" and (now - (lib.lastTry or 0) < 2.0) then return false end
        end
    end
    lib.url = base
    lib.pending = nil
    lib.errKey, lib.hintKey = nil, nil
    if base == "" then
        lib.status = "off"
        lib.error = ""
        lib.hint = ""
        lib.videos = {}
        return false
    end
    if type(http) ~= "table" or type(http.request) ~= "function" then
        lib.status = "off"
        lib.error = ""
        lib.hint = ""
        lib.videos = {}
        return false
    end
    local url = M.listUrl(base)
    -- Необязательная предпроверка домена (CC:Tweaked http.checkURL)
    if type(http.checkURL) == "function" then
        local okC, allowed, cerr = pcall(http.checkURL, url)
        if okC and allowed == false then
            M.failServer(cerr or "Domain not permitted")
            return true
        end
    end
    lib.status = "loading"
    lib.error = ""
    lib.hint = ""
    lib.videos = {}
    lib.pending = url
    lib.lastTry = now
    local ok, accepted, err = pcall(http.request, url, nil, { Accept = "application/json" })
    if not ok then
        M.failServer(err or accepted or "HTTP error")
        return true
    end
    if accepted == false or accepted == nil then
        M.failServer(err or "HTTP error")
        return true
    end
    return true
end

function M.onHttpEvent(event, a, b, c)
    local lib = M.lib()
    local url = tostring(a or "")
    local listUrl = (lib.url ~= "") and M.listUrl(lib.url) or ""
    if event == "http_success" then
        local matches = (lib.pending ~= nil and url == lib.pending)
            or (listUrl ~= "" and url == listUrl and lib.status == "loading")
        if not matches then return false end
        lib.pending = nil
        local handle = b
        local raw = ""
        if type(handle) == "table" then
            if type(handle.readAll) == "function" then
                local okR, res = pcall(handle.readAll)
                if okR and type(res) == "string" then raw = res end
            elseif type(handle.read) == "function" then
                for _ = 1, 64 do
                    local okR, res = pcall(handle.read, 4096)
                    if not okR or res == nil or res == "" then break end
                    raw = raw .. tostring(res)
                end
            end
            pcall(function()
                if type(handle.close) == "function" then handle.close() end
            end)
        elseif type(handle) == "string" then
            raw = handle
        end
        M.handleServerBody(raw)
        return true
    elseif event == "http_failure" then
        local matches = (lib.pending ~= nil and url == lib.pending)
            or (listUrl ~= "" and url == listUrl)
        if not matches then return false end
        local msg = c
        if type(msg) ~= "string" or msg == "" then msg = b end
        if type(msg) == "table" then
            msg = msg.message or msg.error or tostring(msg)
        end
        M.failServer(msg or "HTTP failure")
        return true
    elseif event == "http_check" then
        if lib.pending ~= nil and url == lib.pending then
            if b == false then
                M.failServer(c or "Domain not permitted")
            end
            return true
        end
        return false
    end
    return false
end

function M.onOpen()
    pcall(M.scanPeripherals)
    local m = M.st()
    local list = M.frames()
    if #list > 0 then
        m.sel = clamp(math.floor(tonumber(m.sel) or 1), 1, #list)
    end
    pcall(M.loadServerList, false)
end

function M.onClose()
    local lib = M.lib()
    lib.pending = nil
    lib.status = (lib.status == "loading") and "off" or lib.status
    if M.clearLocal then pcall(M.clearLocal) end
end

-- ===== Локальное воспроизведение (DFPWM-аудио и NFP-кадры) без HTTP/интернета =====

local LOCAL_AUDIO_CHUNK = 8192
local PALETTE_RGB = {
    { 240, 240, 240 }, -- white (бит 0)
    { 249, 128, 29 },  -- orange
    { 199, 78, 189 },  -- magenta
    { 58, 179, 239 },  -- lightBlue
    { 254, 216, 61 },  -- yellow
    { 128, 199, 65 },  -- lime
    { 243, 139, 170 }, -- pink
    { 87, 87, 87 },    -- gray
    { 160, 160, 160 }, -- lightGray
    { 34, 140, 140 },  -- cyan
    { 123, 83, 178 },  -- purple
    { 56, 103, 178 },  -- blue
    { 128, 74, 43 },   -- brown
    { 84, 109, 27 },   -- green
    { 204, 76, 76 },   -- red
    { 0, 0, 0 },       -- black (бит 15)
}

local engine = {
    audioHandle = nil,
    decoder = nil,
    pendingSamples = nil,
    busy = false,
    busyUntil = 0,
    eof = false,
    speakerName = nil,
    audioBytesRead = 0,
    audioChunksSent = 0,
    frameCache = {},
    frameStart = 0,
    lastItem = nil,
}

function M.localState()
    local m = M.st()
    if type(m.localMedia) ~= "table" then m.localMedia = {} end
    local L = m.localMedia
    if type(L.status) ~= "string" then L.status = "idle" end
    if type(L.kind) ~= "string" then L.kind = "none" end
    if type(L.source) ~= "string" then L.source = "" end
    if type(L.title) ~= "string" then L.title = "" end
    if type(L.msg) ~= "string" then L.msg = "" end
    if type(L.error) ~= "string" then L.error = "" end
    if type(L.frames) ~= "table" then L.frames = {} end
    if type(L.frameIndex) ~= "number" then L.frameIndex = 1 end
    if type(L.fps) ~= "number" or L.fps <= 0 then L.fps = 8 end
    if type(L.frameCount) ~= "number" then L.frameCount = #L.frames end
    if type(L.volume) ~= "number" then L.volume = 50 end
    return L
end

function M.isLocalAudioFile(name)
    return tostring(name or ""):lower():match("%.dfpwm$") ~= nil
end
function M.isLocalImageFile(name)
    return tostring(name or ""):lower():match("%.nfp$") ~= nil
end
function M.isLocalAnimFile(name)
    return tostring(name or ""):lower():match("%.axv$") ~= nil
end
function M.isLocalPlayableFile(name)
    return M.isLocalAudioFile(name) or M.isLocalImageFile(name) or M.isLocalAnimFile(name)
end

function M.ensureMediaDirs()
    for _, dir in ipairs({ "videos", "music" }) do
        pcall(function()
            if type(fs) ~= "table" or type(fs.exists) ~= "function" then return end
            if fs.exists(dir) then return end
            if type(fs.makeDir) == "function" then fs.makeDir(dir) end
        end)
    end
end

local function readTextRaw(path)
    local raw = nil
    pcall(function()
        if type(fs) ~= "table" or type(fs.open) ~= "function" then return end
        local f = fs.open(path, "r")
        if not f then return end
        raw = f.readAll() or ""
        f.close()
    end)
    return raw
end

local function parseNfpText(raw)
    local image = {}
    for seg in (tostring(raw or "") .. "\n"):gmatch("([^\n]*)\n") do
        local line = seg:gsub("\r$", "")
        if line ~= "" then
            local row = {}
            for x = 1, #line do
                local c = line:sub(x, x)
                local n = tonumber(c, 16)
                if n then row[x] = 2 ^ n else row[x] = 0 end
            end
            image[#image + 1] = row
        end
    end
    if #image == 0 then return nil end
    return image
end

local function loadNfpImage(path)
    if type(paintutils) == "table" and type(paintutils.loadImage) == "function" then
        local ok, img = pcall(paintutils.loadImage, path)
        if ok and type(img) == "table" and #img > 0 then return img end
    end
    local raw = readTextRaw(path)
    if type(raw) ~= "string" or raw == "" then return nil end
    return parseNfpText(raw)
end

local function parseAnimationFile(path)
    local raw = readTextRaw(path)
    if type(raw) ~= "string" or raw == "" then
        return nil, Design.t("video_local_no_frames")
    end
    local dir = tostring(path):match("^(.*)/[^/]+$") or ""
    local frames = {}
    local fps = 8
    for seg in (raw .. "\n"):gmatch("([^\n]*)\n") do
        local line = seg:gsub("\r$", ""):gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" and not line:match("^#") and not line:match("^%-%-") then
            local k, v = line:match("^([%w_]+)%s*=%s*(.+)$")
            if k == "fps" then
                fps = tonumber(v) or fps
            elseif k == "delay" then
                local d = tonumber(v)
                if d and d > 0 then fps = 1 / d end
            else
                local p1, rest = line:match("^(%S+)%s*(.*)$")
                p1 = tostring(p1 or ""):gsub("\\", "/")
                local delay = nil
                if rest and rest ~= "" then
                    local num = tonumber(rest:match("^([%d%.]+)"))
                    if num and num > 0 then delay = (num > 10) and (num / 1000) or num end
                end
                local resolved = p1
                local existsAsIs = false
                pcall(function()
                    if type(fs) == "table" and type(fs.exists) == "function" then
                        existsAsIs = fs.exists(p1) == true
                    end
                end)
                if p1:sub(1, 1) == "/" then
                    resolved = p1:gsub("^/+", "")
                elseif existsAsIs then
                    resolved = p1
                elseif dir ~= "" then
                    resolved = dir .. "/" .. p1
                end
                frames[#frames + 1] = { path = resolved, delay = delay }
            end
        end
    end
    if #frames == 0 then return nil, Design.t("video_local_no_frames") end
    if type(fps) ~= "number" or fps <= 0 then fps = 8 end
    fps = clamp(fps, 1, 30)
    return { frames = frames, fps = fps }
end

function M.localMediaItems()
    M.ensureMediaDirs()
    local items = {}
    local function scan(dir)
        local ok, names = pcall(fs.list, dir)
        if not ok or type(names) ~= "table" then return end
        table.sort(names, function(a, b) return tostring(a):lower() < tostring(b):lower() end)
        for _, nameRaw in ipairs(names) do
            local name = tostring(nameRaw)
            local full = dir .. "/" .. name
            local isDir = false
            pcall(function() isDir = fs.isDir(full) == true end)
            if isDir then
                if dir == "videos" then
                    local ok2, sub = pcall(fs.list, full)
                    if ok2 and type(sub) == "table" then
                        local nfp = {}
                        for _, sRaw in ipairs(sub) do
                            local s = tostring(sRaw)
                            if s:lower():match("%.nfp$") then
                                local sp = full .. "/" .. s
                                local isF = false
                                pcall(function() isF = not fs.isDir(sp) end)
                                if isF then nfp[#nfp + 1] = { path = sp } end
                            end
                        end
                        if #nfp > 0 then
                            table.sort(nfp, function(a, b) return a.path:lower() < b.path:lower() end)
                            items[#items + 1] = {
                                kind = "local", localKind = "frames",
                                id = dir .. "/" .. name, title = name,
                                path = full, size = 0, frames = nfp, frameCount = #nfp, fps = 8,
                            }
                        end
                    end
                end
            else
                local low = name:lower()
                local size = 0
                pcall(function()
                    if type(fs.getSize) == "function" then size = tonumber(fs.getSize(full)) or 0 end
                end)
                if low:match("%.dfpwm$") then
                    items[#items + 1] = {
                        kind = "local", localKind = "audio",
                        id = dir .. "/" .. name, title = name:gsub("%.%w+$", ""),
                        path = full, size = size,
                    }
                elseif dir == "videos" and low:match("%.nfp$") then
                    items[#items + 1] = {
                        kind = "local", localKind = "frames",
                        id = dir .. "/" .. name, title = name:gsub("%.%w+$", ""),
                        path = full, size = size,
                        frames = { { path = full } }, frameCount = 1, fps = 8,
                    }
                elseif dir == "videos" and low:match("%.axv$") then
                    items[#items + 1] = {
                        kind = "local", localKind = "animation",
                        id = dir .. "/" .. name, title = name:gsub("%.%w+$", ""),
                        path = full, size = size,
                    }
                end
            end
        end
    end
    scan("videos")
    scan("music")
    return items
end

function M.isLocalMediaPath(path, name)
    local nm = tostring(name or (type(fs) == "table" and fs.getName and fs.getName(path or "") or path or ""))
    if M.isLocalPlayableFile(nm) then return true end
    local isDir = false
    pcall(function() isDir = type(fs) == "table" and type(fs.isDir) == "function" and fs.isDir(path) == true end)
    if isDir then
        local ok, names = pcall(fs.list, path)
        if ok and type(names) == "table" then
            for _, sRaw in ipairs(names) do
                if tostring(sRaw):lower():match("%.nfp$") then return true end
            end
        end
    end
    return false
end

function M.itemFromLocalPath(path, name)
    path = tostring(path or "")
    local nm = tostring(name or (fs and fs.getName and fs.getName(path)) or path)
    local title = nm:gsub("%.%w+$", "")
    local low = nm:lower()
    local item = { kind = "local", id = path, path = path, title = title }
    if low:match("%.dfpwm$") then
        item.localKind = "audio"
    elseif low:match("%.nfp$") then
        item.localKind = "frames"
        item.frames = { { path = path } }
        item.frameCount = 1
        item.fps = 8
    elseif low:match("%.axv$") then
        item.localKind = "animation"
    else
        item.localKind = "frames"
        local nfp = {}
        local ok, names = pcall(fs.list, path)
        if ok and type(names) == "table" then
            for _, sRaw in ipairs(names) do
                local s = tostring(sRaw)
                if s:lower():match("%.nfp$") then
                    local sp = path .. "/" .. s
                    local isF = false
                    pcall(function() isF = not fs.isDir(sp) end)
                    if isF then nfp[#nfp + 1] = { path = sp } end
                end
            end
        end
        table.sort(nfp, function(a, b) return a.path:lower() < b.path:lower() end)
        item.frames = nfp
        item.frameCount = #nfp
        item.fps = 8
    end
    return item
end

local function localSpeakerName()
    if type(Modules) == "table" and type(Modules.speakerInfo) == "function" then
        local ok, n = pcall(Modules.speakerInfo)
        if ok and n then return n end
    end
    if type(peripheral) == "table" and type(peripheral.find) == "function" then
        local ok, s = pcall(peripheral.find, "speaker")
        if ok and s ~= nil then
            if type(s) == "string" then return s end
            return "speaker"
        end
    end
    return nil
end

local function stopSpeakerSound()
    local name = engine.speakerName or localSpeakerName()
    if name and type(Modules) == "table" and type(Modules.callPeriph) == "function" then
        pcall(Modules.callPeriph, name, "stop")
    end
end

local function closeAudioHandle()
    if engine.audioHandle then
        pcall(function() engine.audioHandle.close() end)
    end
    engine.audioHandle = nil
end

local function resetEngineState(stopSound)
    if stopSound ~= false then stopSpeakerSound() end
    closeAudioHandle()
    engine.busy = false
    engine.busyUntil = 0
    engine.pendingSamples = nil
    engine.eof = false
    engine.audioBytesRead = 0
    engine.audioChunksSent = 0
    engine.frameStart = 0
end

local function getDfpwmDecoder()
    local ok, dec = pcall(function()
        local mod = nil
        if type(require) == "function" then
            local okR, m = pcall(require, "cc.audio.dfpwm")
            if okR and type(m) == "table" then mod = m end
        end
        if not mod and type(cc) == "table" and type(cc.audio) == "table" then
            mod = cc.audio.dfpwm
        end
        if type(mod) ~= "table" or type(mod.make_decoder) ~= "function" then return nil end
        return mod.make_decoder()
    end)
    if ok and type(dec) == "function" then return dec end
    return nil
end

local function feedLocalAudio(now)
    local L = M.localState()
    if L.kind ~= "audio" or L.status ~= "playing" then return false end
    now = tonumber(now) or os.clock()
    if engine.busy then
        if engine.busyUntil and now >= engine.busyUntil then
            engine.busy = false
        else
            return false
        end
    end
    local changed = false
    local name = engine.speakerName or localSpeakerName()
    if not name then
        L.status = "error"
        L.error = Design.t("video_no_speaker")
        L.msg = L.error
        return true
    end
    engine.speakerName = name
    if engine.eof and not engine.pendingSamples then
        closeAudioHandle()
        L.status = "ended"
        L.msg = Design.t("video_local_ended")
        return true
    end
    if not engine.pendingSamples then
        local handle = engine.audioHandle
        if not handle then
            local okO, fh = pcall(fs.open, L.source, "rb")
            if not okO or not fh then
                L.status = "error"
                L.error = Design.t("video_local_no_file")
                L.msg = L.error
                return true
            end
            handle = fh
            engine.audioHandle = fh
        end
        local okR, chunk = pcall(function() return handle.read(LOCAL_AUDIO_CHUNK) end)
        if not okR then
            closeAudioHandle()
            L.status = "error"
            L.error = Design.t("video_local_read_err")
            L.msg = L.error
            return true
        end
        if chunk == nil or chunk == "" then
            engine.eof = true
            closeAudioHandle()
            -- последний чанк уже доигран (busy == false), завершаем
            L.status = "ended"
            L.msg = Design.t("video_local_ended")
            return true
        end
        engine.audioBytesRead = (engine.audioBytesRead or 0) + #chunk
        L.bytesRead = engine.audioBytesRead
        if not engine.decoder then engine.decoder = getDfpwmDecoder() end
        if not engine.decoder then
            closeAudioHandle()
            L.status = "error"
            L.error = Design.t("video_local_no_decoder")
            L.msg = L.error
            return true
        end
        local okD, samples = pcall(engine.decoder, chunk)
        if not okD then
            closeAudioHandle()
            L.status = "error"
            L.error = Design.t("video_local_decode_err")
            L.msg = L.error
            return true
        end
        if type(samples) == "table" and #samples > 0 then
            engine.pendingSamples = samples
        end
        changed = true
    end
    if engine.pendingSamples then
        local spk = nil
        if type(getBestSpeaker) == "function" then
            local okS, s = pcall(getBestSpeaker)
            if okS and s then spk = s end
        end
        if not spk then
            spk = {
                playAudio = function(samples, volume)
                    local okP, res = pcall(Modules.callPeriph, name, "playAudio", samples, volume)
                    return okP and res ~= false
                end,
            }
        end
        local samples = engine.pendingSamples
        local okP, res = pcall(function() return spk.playAudio(samples, 1.0) end)
        if okP and res ~= false then
            engine.pendingSamples = nil
            engine.audioChunksSent = (engine.audioChunksSent or 0) + 1
            L.chunksSent = engine.audioChunksSent
            engine.busy = true
            local dur = math.max(0.03, (#samples / 48000) * 0.95)
            engine.busyUntil = now + dur
            changed = true
        else
            -- Колонка занята: повторим тот же чанк на следующем тике
            engine.busy = true
            engine.busyUntil = now + 0.05
        end
    end
    return changed
end

function M.onEvent(event, p1)
    if event == "speaker_audio_empty" then
        local L = M.localState()
        if engine.busy and L.kind == "audio" then
            local name = engine.speakerName or localSpeakerName()
            if p1 == nil or name == nil or tostring(p1) == tostring(name) then
                engine.busy = false
                engine.busyUntil = 0
                return true
            end
        end
    end
    return false
end

function M.localIsActive()
    local L = M.localState()
    return L.source ~= "" and L.status ~= "idle"
end

local function startLocalAudio(L, item, now)
    engine.lastItem = item
    resetEngineState(true)
    L.kind = "audio"
    L.source = tostring(item.path or "")
    L.title = tostring(item.title or L.source)
    L.frames = {}
    L.frameIndex = 1
    L.frameCount = 0
    L.bytesRead = 0
    L.chunksSent = 0
    L.error = ""
    L.msg = Design.t("video_local_playing")
    local total = 0
    pcall(function() total = tonumber(fs.getSize(L.source)) or 0 end)
    L.totalBytes = total
    local name = localSpeakerName()
    if not name then
        L.status = "error"
        L.error = Design.t("video_no_speaker")
        L.msg = L.error
        return false
    end
    engine.speakerName = name
    engine.decoder = getDfpwmDecoder()
    if not engine.decoder then
        L.status = "error"
        L.error = Design.t("video_local_no_decoder")
        L.msg = L.error
        return false
    end
    local okO, fh = pcall(fs.open, L.source, "rb")
    if not okO or not fh then
        L.status = "error"
        L.error = Design.t("video_local_no_file")
        L.msg = L.error
        return false
    end
    engine.audioHandle = fh
    engine.eof = false
    engine.pendingSamples = nil
    engine.busy = false
    engine.busyUntil = 0
    engine.audioBytesRead = 0
    engine.audioChunksSent = 0
    L.status = "playing"
    engine.lastItem = item
    local okF, feedErr = pcall(feedLocalAudio, now or os.clock())
    if not okF then
        closeAudioHandle()
        L.status = "error"
        L.error = Design.t("video_local_audio_err") .. ": " .. tostring(feedErr)
        L.msg = L.error
        return false
    end
    return L.status == "playing" or L.status == "ended"
end

local function startLocalFrames(L, item, now)
    engine.lastItem = item
    local frames = item.frames
    local fps = tonumber(item.fps) or 8
    if item.localKind == "animation" then
        local parsed, err = parseAnimationFile(item.path)
        if not parsed then
            resetEngineState(true)
            L.kind = "animation"
            L.source = tostring(item.path or "")
            L.title = tostring(item.title or L.source)
            L.frames = {}
            L.frameIndex = 1
            L.frameCount = 0
            L.status = "error"
            L.error = err or Design.t("video_local_no_frames")
            L.msg = L.error
            return false
        end
        frames = parsed.frames
        fps = parsed.fps or fps
    end
    local valid = {}
    for _, fr in ipairs(frames or {}) do
        local path = type(fr) == "table" and fr.path or fr
        local exists = false
        pcall(function()
            if type(fs) == "table" and type(fs.exists) == "function" then exists = fs.exists(path) == true end
        end)
        if exists then
            valid[#valid + 1] = { path = path, delay = type(fr) == "table" and fr.delay or nil }
        end
    end
    resetEngineState(true)
    L.kind = (item.localKind == "animation") and "animation" or "frames"
    L.source = tostring(item.path or "")
    L.title = tostring(item.title or L.source)
    L.frames = valid
    L.frameIndex = 1
    L.frameCount = #valid
    L.fps = (type(fps) == "number" and fps > 0) and clamp(fps, 1, 30) or 8
    L.error = ""
    L.totalBytes = 0
    if #valid == 0 then
        L.status = "error"
        L.error = Design.t("video_local_no_frames")
        L.msg = L.error
        engine.lastItem = item
        return false
    end
    L.status = "playing"
    L.msg = Design.t("video_local_playing")
    engine.frameCache = {}
    engine.frameStart = now or os.clock()
    engine.lastItem = item
    return true
end

function M.playLocalItem(item, opts)
    if type(item) ~= "table" then return false end
    local L = M.localState()
    if type(state.video) ~= "table" then state.video = {} end
    if opts == nil or opts.keepTab ~= true then state.video.tab = "stream" end
    local kind = item.localKind
    if kind == "audio" then
        return startLocalAudio(L, item, os.clock())
    elseif kind == "frames" or kind == "animation" then
        return startLocalFrames(L, item, os.clock())
    end
    L.source = tostring(item.path or "")
    L.title = tostring(item.title or L.source)
    L.status = "error"
    L.kind = tostring(kind or "none")
    L.error = Design.t("video_local_bad_file")
    L.msg = L.error
    return false
end

function M.localToggle()
    local L = M.localState()
    if L.status == "playing" then return M.localPause() end
    if L.status == "paused" then return M.localResume() end
    if engine.lastItem then
        return M.playLocalItem(engine.lastItem, { keepTab = true })
    end
    return false
end

function M.localPause()
    local L = M.localState()
    if L.status ~= "playing" then return false end
    L.status = "paused"
    L.msg = Design.t("video_local_paused")
    if L.kind == "audio" then
        stopSpeakerSound()
        engine.busy = false
        engine.busyUntil = 0
    end
    return true
end

function M.localResume()
    local L = M.localState()
    if L.status ~= "paused" then return false end
    L.status = "playing"
    L.msg = Design.t("video_local_playing")
    if L.kind == "audio" then
        engine.busy = false
        engine.busyUntil = 0
        pcall(feedLocalAudio, os.clock())
    else
        engine.frameStart = os.clock()
    end
    return true
end

function M.localStop()
    local L = M.localState()
    if L.status == "idle" then return false end
    resetEngineState(true)
    L.status = "stopped"
    L.frameIndex = 1
    L.bytesRead = 0
    L.chunksSent = 0
    L.msg = Design.t("video_local_stopped")
    return true
end

function M.clearLocal()
    local L = M.localState()
    if L.status ~= "idle" then
        resetEngineState(true)
    end
    L.status = "idle"
    L.kind = "none"
    L.source = ""
    L.title = ""
    L.frames = {}
    L.frameIndex = 1
    L.frameCount = 0
    L.error = ""
    L.msg = ""
    L.bytesRead = 0
    L.chunksSent = 0
    engine.lastItem = nil
    return true
end

function M.localStepFrame(dir)
    local L = M.localState()
    if (L.kind ~= "frames" and L.kind ~= "animation") or #L.frames == 0 then return false end
    local n = #L.frames
    L.frameIndex = ((math.floor(tonumber(L.frameIndex) or 1) - 1 + (dir or 1)) % n) + 1
    engine.frameStart = os.clock()
    return true
end

local function currentFrameDelay(L)
    local fr = L.frames[L.frameIndex]
    if type(fr) == "table" and tonumber(fr.delay) and fr.delay > 0 then return fr.delay end
    return 1 / math.max(1, tonumber(L.fps) or 8)
end

function M.tick(now)
    local L = M.localState()
    if L.status == "idle" then return false end
    now = tonumber(now) or os.clock()
    if L.kind == "audio" then
        if L.status == "playing" then
            return feedLocalAudio(now) == true
        end
        return false
    elseif L.kind == "frames" or L.kind == "animation" then
        if L.status == "playing" and #L.frames > 1 then
            local delay = currentFrameDelay(L)
            local start = engine.frameStart or now
            local elapsed = now - start
            if elapsed >= delay then
                local steps = math.floor(elapsed / delay)
                if steps < 1 then steps = 1 end
                L.frameIndex = ((math.floor(tonumber(L.frameIndex) or 1) - 1 + steps) % #L.frames) + 1
                engine.frameStart = now - (elapsed - steps * delay)
                if engine.frameStart > now then engine.frameStart = now end
                return true
            end
        end
    end
    return false
end

function M.localFrameImage()
    local L = M.localState()
    if L.kind ~= "frames" and L.kind ~= "animation" then return nil end
    local fr = L.frames[clamp(math.floor(tonumber(L.frameIndex) or 1), 1, math.max(1, #L.frames))]
    if type(fr) == "string" then fr = { path = fr } end
    if type(fr) ~= "table" or type(fr.path) ~= "string" then return nil end
    local cached = engine.frameCache[fr.path]
    if cached ~= nil then
        if cached == false then return nil end
        return cached
    end
    local img = loadNfpImage(fr.path)
    if type(img) ~= "table" or #img == 0 then
        engine.frameCache[fr.path] = false
        if L.error == "" then
            L.error = Design.t("video_local_bad_frame")
            L.msg = L.error
        end
        return nil
    end
    engine.frameCache[fr.path] = img
    return img
end

function M.imageColor(value)
    value = tonumber(value) or 0
    if value <= 0 then return nil end
    for i = 0, 15 do
        if value == 2 ^ i then return PALETTE_RGB[i + 1] end
    end
    return PALETTE_RGB[1]
end

function M.imageHex(value)
    value = tonumber(value) or 0
    if value <= 0 then return nil end
    for i = 0, 15 do
        if value == 2 ^ i then return ("0123456789abcdef"):sub(i + 1, i + 1) end
    end
    return "f"
end

-- Локальные файлы из папки videos/ (pcall)
function M.localVideos()
    local out = {}
    if type(fs) ~= "table" or type(fs.list) ~= "function" then return out end
    local ok, names = pcall(fs.list, "videos")
    if not ok or type(names) ~= "table" then return out end
    for _, name in ipairs(names) do
        local nm = tostring(name or "")
        if M.isVideoEntry(nm) then
            local size = 0
            if type(fs.getSize) == "function" then
                local okS, sz = pcall(fs.getSize, "videos/" .. nm)
                if okS and tonumber(sz) then size = tonumber(sz) end
            end
            out[#out + 1] = {
                name = nm,
                path = "videos/" .. nm,
                title = nm:gsub("%.%w+$", ""),
                size = size,
                isLink = M.isLinkFileName(nm),
            }
        end
    end
    return out
end

-- Объединённый список библиотеки: WS-поток (Stream) + HTTP-сервер + локальные файлы videos/
function M.library()
    local items = {}
    local lib = M.lib()
    local ps = (type(player) == "table" and type(player.state) == "table") and player.state or nil
    if ps and type(ps.videos) == "table" then
        for _, v in ipairs(ps.videos) do
            if type(v) == "table" and v.id ~= nil then
                items[#items + 1] = {
                    kind = "stream",
                    id = tostring(v.id),
                    title = tostring(v.title or v.id),
                    duration = tonumber(v.duration) or 0,
                    size = tonumber(v.size) or 0,
                    cur = (ps.current ~= nil and ps.current.id == v.id),
                }
            end
        end
    end
    local httpIds = {}
    if lib.status == "ok" then
        for _, v in ipairs(lib.videos or {}) do
            httpIds[tostring(v.id)] = true
            items[#items + 1] = {
                kind = "http",
                id = tostring(v.id),
                title = tostring(v.title or v.id),
                duration = tonumber(v.duration) or 0,
                size = tonumber(v.size) or 0,
                url = tostring(v.url or ""),
            }
        end
    end
    for _, f in ipairs(M.localVideos()) do
        if not httpIds[f.name] then
            items[#items + 1] = {
                kind = "file",
                id = f.name,
                title = f.title,
                duration = 0,
                size = f.size or 0,
                path = f.path,
                isLink = f.isLink == true,
            }
        end
    end
    for _, f in ipairs(M.localMediaItems()) do
        items[#items + 1] = f
    end
    return items
end

-- ===== Открытие файлов / ссылок / источника =====

function M.readLink(path)
    local raw = ""
    local ok, fh = pcall(fs.open, path, "r")
    if ok and fh then
        pcall(function()
            raw = fh.readAll() or ""
        end)
        pcall(function() fh.close() end)
    end
    raw = tostring(raw or "")
    if textutils and textutils.unserialiseJSON and raw:match("^%s*{") then
        local okJ, data = pcall(textutils.unserialiseJSON, raw)
        if okJ and type(data) == "table" then
            local u = data.url or data.src or data.link
            if type(u) == "string" and u ~= "" then
                return (u:gsub("^%s+", ""):gsub("%s+$", ""))
            end
        end
    end
    for line in raw:gmatch("[^\r\n]+") do
        local s = line:gsub("^%s+", ""):gsub("%s+$", "")
        if s ~= "" and s:sub(1, 1) ~= "#" then
            s = s:gsub('^"(.*)"$', "%1")
            return s
        end
    end
    return ""
end

function M.selectSource(source, title)
    local m = M.st()
    m.source = tostring(source or "")
    m.title = tostring(title or "")
    m.msg = ""
    m.sel = 1
end

function M.openSourceInDisplays(source, title)
    if M.clearLocal then pcall(M.clearLocal) end
    M.selectSource(source, title)
    if type(state.video) ~= "table" then state.video = {} end
    state.video.tab = "displays"
    local m = M.st()
    if m.source == "" then
        m.msg = Design.t("media_empty_link")
        return false
    end
    pcall(M.scanPeripherals)
    if #M.frames() > 0 then
        return M.action("play")
    end
    m.msg = Design.t("media_no_frame")
    return false
end

function M.openPath(path, name)
    path = tostring(path or "")
    local nm = tostring(name or fs.getName(path))
    local m = M.st()
    m.msg = ""
    -- Локальные .dfpwm / .nfp / .axv / папки кадров играют внутри Axis (без HTTP и WATERFrAMES)
    if M.isLocalMediaPath(path, nm) then
        if type(state.video) ~= "table" then state.video = {} end
        state.video.tab = "stream"
        openApp(M.appId)
        local item = M.itemFromLocalPath(path, nm)
        local ok = M.playLocalItem(item)
        if not ok then
            local L = M.localState()
            m.msg = (L and L.error ~= "" and L.error) or Design.t("video_local_bad_file")
        end
        return
    end
    if M.isLinkFileName(nm) or M.isLinkFileName(path) then
        local url = M.readLink(path)
        m.source = url
        m.title = nm:gsub("%.%w+$", "")
        if url == "" then m.msg = Design.t("media_empty_link") end
    else
        m.source = path
        m.title = nm
    end
    m.sel = 1
    if type(state.video) ~= "table" then state.video = {} end
    state.video.tab = "displays"
    openApp(M.appId)
    pcall(M.scanPeripherals)
    if #M.frames() > 0 and m.source ~= "" then
        M.action("play")
    elseif #M.frames() == 0 then
        m.msg = Design.t("media_no_frame")
    end
end

function M.open(source, title)
    M.selectSource(source, title)
    if type(state.video) ~= "table" then state.video = {} end
    state.video.tab = "displays"
    openApp(M.appId)
end

function M.getVal(p, method)
    local ok, v = wmCall(p, method)
    if ok then return v end
    return nil
end

local function wmSucceeded(ok, res)
    return ok == true and res ~= false
end

local function playOnFrame(p, url)
    local okU, resU, errU = wmCall(p, "setUrl", url)
    local urlFailed = okU == false or resU == false
        or (resU == nil and type(errU) == "string" and errU ~= "")
    if urlFailed then
        local why = (okU == false and type(resU) == "string" and resU) or (type(errU) == "string" and errU) or ""
        return false, "seturl", why
    end
    if p.methods and p.methods.play then
        local okP, resP, errP = wmCall(p, "play")
        local playFailed = okP == false or resP == false
            or (resP == nil and type(errP) == "string" and errP ~= "")
        if playFailed then
            local why = (okP == false and type(resP) == "string" and resP)
                or (type(errP) == "string" and errP) or ""
            return false, "play", why
        end
        if p.methods.setPause then pcall(wmCall, p, "setPause", false) end
        return true
    end
    if p.methods and p.methods.setPause then wmCall(p, "setPause", false) end
    if p.methods and p.methods.setActive then
        local okA, resA, errA = wmCall(p, "setActive", true)
        if okA == false or resA == false or (resA == nil and type(errA) == "string" and errA ~= "") then
            local why = (okA == false and type(resA) == "string" and resA)
                or (type(errA) == "string" and errA) or ""
            return false, "play", why
        end
    end
    return true
end

function M.action(cmd)
    local m = M.st()
    local p = M.selected()
    if cmd == "next" or cmd == "prev" then
        local list = M.frames()
        if #list == 0 then m.msg = Design.t("media_no_frame") return false end
        m.sel = ((math.floor(m.sel or 1) - 1 + (cmd == "next" and 1 or -1)) % #list) + 1
        m.msg = ""
        return true
    end
    if not p then
        m.msg = Design.t("media_no_frame")
        return false
    end
    if cmd == "play" then
        if m.source == "" then
            m.msg = Design.t("media_no_source_short")
            return false
        end
        local targetUrl = M.resolveUrl(m.source)
        m.lastUrl = targetUrl
        local okPlay, phase, why = playOnFrame(p, targetUrl)
        if not okPlay then
            if phase == "play" then
                local msg = Design.t("media_play_url_err")
                if why ~= "" and #why <= 64 then msg = msg .. " [" .. why .. "]" end
                m.msg = msg
            else
                m.msg = Design.t("media_url_failed")
            end
            return false
        end
        m.msg = Design.format("media_sent", p.name)
        return true
    elseif cmd == "pause" then
        local ok, res
        if p.methods and p.methods.pause then
            ok, res = wmCall(p, "pause")
        elseif p.methods and p.methods.setPause then
            ok, res = wmCall(p, "setPause", true)
        end
        local success = wmSucceeded(ok, res)
        m.msg = success and Design.t("media_paused_msg") or Design.t("media_ctrl_failed")
        return success
    elseif cmd == "stop" then
        local ok, res
        if p.methods and p.methods.stop then
            ok, res = wmCall(p, "stop")
        else
            if p.methods and p.methods.setPause then wmCall(p, "setPause", false) end
            if p.methods and p.methods.setActive then ok, res = wmCall(p, "setActive", false) else ok, res = false, false end
        end
        local success = wmSucceeded(ok, res)
        m.msg = success and Design.t("media_stopped_msg") or Design.t("media_ctrl_failed")
        return success
    elseif cmd == "mute" then
        local cur = false
        if p.methods and p.methods.getMute then
            cur = M.getVal(p, "getMute") == true
        elseif p.methods and p.methods.isMuted then
            cur = M.getVal(p, "isMuted") == true
        end
        local target = not cur
        local ok, res
        if p.methods and p.methods.setMute then
            ok, res = wmCall(p, "setMute", target)
        elseif p.methods and p.methods.setMuted then
            ok, res = wmCall(p, "setMuted", target)
        end
        local success = wmSucceeded(ok, res)
        if success then
            m.msg = target and Design.t("media_muted") or Design.t("media_unmuted")
        else
            m.msg = Design.t("media_ctrl_failed")
        end
        return success
    elseif cmd == "vol-" or cmd == "vol+" then
        local cur = tonumber(M.getVal(p, "getVolume"))
        if not cur then cur = tonumber(m.volume) or 50 end
        local nv = clamp(cur + ((cmd == "vol+") and 10 or -10), 0, 100)
        nv = math.floor(nv)
        m.volume = nv
        local ok, res = wmCall(p, "setVolume", nv)
        local success = wmSucceeded(ok, res)
        m.msg = success and Design.format("media_volume_msg", nv) or Design.t("media_ctrl_failed")
        return success
    end
    return false
end

-- ===== Отрисовка вкладки Displays / Экраны =====

function M.render(id, th, cx, cy, cw, ch)
    local m = M.st()
    local frames = M.frames()
    local p, idx, total = M.selected()
    local lib = M.lib()
    local danger = (state.light and { 190, 40, 40 } or { 239, 68, 68 })
    local y = cy

    -- Карточка источника
    local srcH = sp(28)
    drawBox(cx, y, cw, srcH, sp(5), th.card, true)
    drawBox(cx, y, cw, srcH, sp(5), th.line, false)
    drawLabel(Design.t("media_source") .. ":", cx + sp(6), y + sp(4), th.muted, 7)
    local srcTxt = m.source ~= "" and m.source or Design.t("media_no_source")
    drawLabel(clipTextToWidth(srcTxt, cw - sp(12), 8), cx + sp(6), y + sp(12), m.source ~= "" and th.fg or th.muted, 8)
    if m.title ~= "" and m.title ~= m.source and m.title ~= srcTxt then
        -- Название источника компактно дублируем в правой части строки "Source:"
        local room = cw - sp(12) - measureLabelWidth(Design.t("media_source") .. ":", 7) - sp(10)
        if room > sp(30) then
            drawLabel(clipTextToWidth(m.title, room, 7),
                cx + cw - sp(6) - math.min(room, measureLabelWidth(m.title, 7)),
                y + sp(4), th.accent, 7)
        end
    end
    y = y + srcH + sp(4)

    -- Карточка экрана WATERFrAMES / предупреждение без экрана
    local frameH = (#frames == 0) and sp(50) or sp(38)
    if #frames == 0 then
        drawBox(cx, y, cw, frameH, sp(6), th.card, true)
        drawBox(cx, y, cw, frameH, sp(6), danger, false)
        drawVectorIcon("alert", cx + sp(11), y + sp(11), sp(11), danger, th.card)
        drawLabel(clipTextToWidth(Design.t("media_no_frame"), cw - sp(28), 8, "bold"),
            cx + sp(21), y + sp(6), danger, 8, "bold")
        drawLabel(clipTextToWidth(Design.t("media_no_frame_desc"), cw - sp(14), 7),
            cx + sp(6), y + sp(18), th.muted, 7)
        local rcW, rcH = sp(74), sp(15)
        local rcX, rcY = cx + cw - rcW - sp(6), y + frameH - rcH - sp(3)
        drawBtn(th, Design.t("video_reconnect_displays"), rcX, rcY, rcW, rcH, false, function()
            M.refreshDisplays()
        end)
    else
        drawBox(cx, y, cw, frameH, sp(6), th.card, true)
        drawBox(cx, y, cw, frameH, sp(6), th.line, false)
        local navW = sp(22)
        drawBtn(th, "<", cx + sp(5), y + sp(4), navW, sp(15), false, function() M.action("prev") end)
        drawBtn(th, ">", cx + cw - sp(5) - navW, y + sp(4), navW, sp(15), false, function() M.action("next") end)
        local nameTxt = tostring(p.name) .. "  [" .. tostring(p.type) .. "]"
        drawCenteredLabel(clipTextToWidth(nameTxt, cw - sp(64), 8, "bold"), cx + cw / 2, y + sp(3), th.fg, 8, "bold")
        local selTxt = Design.format("media_frames_n", idx, total)
        local active, paused
        if p.methods and p.methods.getActive then
            active = M.getVal(p, "getActive") == true
        else
            active = tostring(M.getVal(p, "getUrl") or "") ~= ""
        end
        if p.methods and p.methods.getPause then
            paused = M.getVal(p, "getPause") == true
        elseif p.methods and p.methods.getPaused then
            paused = M.getVal(p, "getPaused") == true
        else
            paused = false
        end
        local muted = false
        if p.methods and p.methods.getMute then
            muted = M.getVal(p, "getMute") == true
        elseif p.methods and p.methods.isMuted then
            muted = M.getVal(p, "isMuted") == true
        end
        local vol = tonumber(M.getVal(p, "getVolume"))
        local stateTxt = selTxt
        if active then
            stateTxt = stateTxt .. " · " .. Design.t(paused and "media_paused" or "media_playing")
        else
            stateTxt = stateTxt .. " · " .. Design.t("media_stopped")
        end
        if muted then stateTxt = stateTxt .. " · " .. Design.t("media_muted") end
        if vol then stateTxt = stateTxt .. " · " .. Design.t("media_volume") .. " " .. tostring(math.floor(vol)) .. "%" end
        drawCenteredLabel(clipTextToWidth(stateTxt, cw - sp(16), 7), cx + cw / 2, y + sp(14), th.muted, 7)
        local curUrl = tostring(M.getVal(p, "getUrl") or "")
        local outUrl = M.resolveUrl(m.source)
        local shownUrl = (outUrl ~= "" and outUrl) or curUrl
        local urlTxt = Design.t("media_frame_now") .. ": " .. (shownUrl ~= "" and shownUrl or "-")
        drawCenteredLabel(clipTextToWidth(urlTxt, cw - sp(16), 7), cx + cw / 2, y + sp(24), th.muted, 7)
    end
    y = y + frameH + sp(4)

    -- Кнопки управления
    local btnH = sp(19)
    local labels = {
        { cmd = "play",  key = "media_play",  accent = true },
        { cmd = "pause", key = "media_pause" },
        { cmd = "stop",  key = "media_stop" },
        { cmd = "mute",  key = "media_mute" },
        { cmd = "vol-",  key = "media_vol_down" },
        { cmd = "vol+",  key = "media_vol_up" },
    }
    local gap = sp(3)
    local bw = math.floor((cw - gap * (#labels - 1)) / #labels)
    for i, it in ipairs(labels) do
        local bx = cx + (i - 1) * (bw + gap)
        drawBtn(th, Design.t(it.key), bx, y, bw, btnH, it.accent and #frames > 0, function()
            if #frames == 0 then
                M.refreshDisplays()
            else
                M.action(it.cmd)
            end
        end)
    end
    y = y + btnH + sp(4)

    -- Статус / подсказка
    local msg = m.msg
    local msgCol = th.muted
    if #frames == 0 then
        if msg == "" then msg = "" end
    elseif msg == "" then
        msg = Design.t("media_hint")
    else
        msgCol = th.accent
    end
    if lib.status == "error" and m.msg == "" then
        msg = tostring(lib.error or "")
        if lib.hint ~= "" then msg = msg .. " — " .. lib.hint end
        msgCol = danger
    end
    if msg ~= "" and y + sp(8) <= cy + ch then
        drawLabel(clipTextToWidth(msg, cw - sp(4), 7), cx, y, msgCol, 7)
    end
end

function M.termLines(id)
    local m = M.st()
    local lib = M.lib()
    local frames = M.frames()
    local p, idx, total = M.selected()
    local lines = {}
    lines[#lines + 1] = Design.t("video_title")
    lines[#lines + 1] = Design.t("video_terminal")
    lines[#lines + 1] = Design.t("media_source") .. ": "
        .. (m.source ~= "" and m.source or Design.t("media_no_source_short"))
    if p then
        lines[#lines + 1] = Design.t("media_frame") .. ": " .. tostring(p.name)
            .. " [" .. tostring(p.type) .. "] (" .. tostring(idx) .. "/" .. tostring(total) .. ")"
        lines[#lines + 1] = Design.t("media_play") .. " / " .. Design.t("media_pause")
            .. " / " .. Design.t("media_stop") .. " / " .. Design.t("media_mute")
    else
        lines[#lines + 1] = Design.t("media_no_frame")
    end
    if lib.status == "loading" then
        lines[#lines + 1] = Design.t("video_http_loading")
    elseif lib.status == "error" then
        if lib.error ~= "" then lines[#lines + 1] = lib.error end
        if lib.hint ~= "" then lines[#lines + 1] = lib.hint end
    end
    if m.msg ~= "" then lines[#lines + 1] = m.msg end
    local L = M.localState()
    if L.status ~= "idle" and L.source ~= "" then
        lines[#lines + 1] = Design.t("video_local_source") .. ": " .. tostring(L.title ~= "" and L.title or L.source)
        local st
        if L.status == "playing" then st = Design.t("video_local_playing")
        elseif L.status == "paused" then st = Design.t("video_local_paused")
        elseif L.status == "stopped" then st = Design.t("video_local_stopped")
        elseif L.status == "ended" then st = Design.t("video_local_ended")
        elseif L.status == "error" then st = (L.error ~= "" and L.error or Design.t("video_local_bad_file"))
        else st = tostring(L.status) end
        local vol = math.floor(clamp(tonumber(state.soundVolume) or 100, 0, 100) + 0.5)
        lines[#lines + 1] = st .. " | " .. Design.format("video_local_volume", vol, state.soundOn == false and Design.t("video_local_muted") or "")
        if L.kind == "frames" or L.kind == "animation" then
            lines[#lines + 1] = Design.format("video_local_frame_info", math.floor(tonumber(L.frameIndex) or 1),
                math.max(0, tonumber(L.frameCount) or 0), math.floor(tonumber(L.fps) or 8))
        elseif L.kind == "audio" then
            local total = tonumber(L.totalBytes) or 0
            local read = tonumber(L.bytesRead) or 0
            local pct = total > 0 and clamp(math.floor(read / total * 100 + 0.5), 0, 100) or 0
            lines[#lines + 1] = Design.format("video_local_audio_info", pct)
            if L.error ~= "" then lines[#lines + 1] = L.error end
        end
        lines[#lines + 1] = "Space — play/pause | S — stop | M — mute | -/+ — volume"
    end
    return lines
end

return M
