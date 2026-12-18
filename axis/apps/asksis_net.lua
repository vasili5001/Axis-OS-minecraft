-- axis/apps/asksis_net.lua — асинхронная сеть Asksis: HTTP, Wikipedia API, Open-Meteo, Reader, Rednet.
-- Все запросы только через события http_success/http_failure/rednet_message + таймауты по os.epoch("utc").
local N = {}

N.CONFIG = {
    -- Настраиваемый адрес вашего tools/asksis_server (пусто = только прямые API без сервера)
    BACKEND_DEFAULT = "",
    WIKI_API = { ru = "https://ru.wikipedia.org/w/api.php", en = "https://en.wikipedia.org/w/api.php" },
    WIKI_SUMMARY = { ru = "https://ru.wikipedia.org/api/rest_v1/page/summary/", en = "https://en.wikipedia.org/api/rest_v1/page/summary/" },
    WIKI_RANDOM = { ru = "https://ru.wikipedia.org/api/rest_v1/page/random/summary", en = "https://en.wikipedia.org/api/rest_v1/page/random/summary" },
    WIKI_UA = "AsksisBrowser-AxisOS/1.0 (CC-Tweaked)",
    GEO_URL = "https://geocoding-api.open-meteo.com/v1/search",
    FORECAST_URL = "https://api.open-meteo.com/v1/forecast",
    TIMEOUT_MS = 12000,
    REDNET_TIMEOUT_MS = 2000,
    REDNET_MAX_BYTES = 16 * 1024,
    HTTP_MAX_BYTES = 384 * 1024,
}

local function nowMs()
    if type(os) == "table" and type(os.epoch) == "function" then
        local ok, v = pcall(os.epoch, "utc")
        if ok and type(v) == "number" then return v end
    end
    return 0
end
N.nowMs = nowMs

local function enc(s)
    return (tostring(s or ""):gsub("[^A-Za-z0-9%-_%.~]", function(c) return string.format("%%%02X", string.byte(c)) end))
end
N.urlEncode = enc

local function trim(s) return (tostring(s or ""):gsub("^[ \t\r\n]+", ""):gsub("[ \t\r\n]+$", "")) end
local function stripTags(s)
    s = tostring(s or "")
    s = s:gsub("<[^>]->", " "):gsub("[ \t\r\n]+", " ")
    s = s:gsub("&quot;", '"'):gsub("&amp;", "&"):gsub("&#39;", "'"):gsub("&lt;", "<"):gsub("&gt;", ">")
    return trim(s)
end
N.stripTags = stripTags

local function jsonDecode(raw)
    if type(raw) ~= "string" or raw == "" then return nil end
    if type(textutils) ~= "table" or type(textutils.unserialiseJSON) ~= "function" then return nil end
    local ok, data = pcall(textutils.unserialiseJSON, raw)
    if ok and type(data) == "table" then return data end
    return nil
end

local function isTable(v) return type(v) == "table" end

function N.httpEnabled()
    return type(http) == "table" and type(http.request) == "function"
end

function N.checkUrl(url)
    if not N.httpEnabled() then return false, "HTTP disabled" end
    if type(http.checkURL) == "function" then
        local ok, allowed, reason = pcall(http.checkURL, url)
        if ok and allowed == false then return false, tostring(reason or "Domain not permitted") end
    end
    return true
end

-- Менеджер запросов (создаётся в asksis.lua)
function N.new()
    return { pending = {}, rednetPending = {}, rednetScan = nil, seq = 0 }
end

local function callCb(cb, ...)
    if type(cb) == "function" then pcall(cb, ...) end
end

-- Асинхронный GET/POST. opts: {tag, headers, json=true, timeoutMs, binary, callback}
-- callback(ok, bodyOrData, metaOrErr, raw)
function N.request(mgr, url, opts)
    opts = opts or {}
    if type(mgr) ~= "table" then return false, "No manager" end
    if not N.httpEnabled() then
        callCb(opts.callback, false, nil, "HTTP disabled", nil)
        return false, "HTTP disabled"
    end
    local okUrl, allowed = N.checkUrl(url)
    if not okUrl then
        callCb(opts.callback, false, nil, allowed, nil)
        return false, allowed
    end
    local headers = { ["User-Agent"] = N.CONFIG.WIKI_UA, ["Accept"] = "application/json, text/plain;q=0.9, */*;q=0.5" }
    if type(opts.headers) == "table" then for k, v in pairs(opts.headers) do headers[k] = v end end
    local okReq, handle, err
    local body = opts.body
    -- http.request(url, body, headers) — для GET body = nil
    okReq, handle, err = pcall(http.request, url, body, headers)
    if not okReq then
        callCb(opts.callback, false, nil, "HTTP error: " .. tostring(handle), nil)
        return false, tostring(handle)
    end
    if handle == nil or handle == false then
        local msg = tostring(err or handle or "Request failed")
        callCb(opts.callback, false, nil, msg, nil)
        return false, msg
    end
    mgr.seq = (mgr.seq or 0) + 1
    local entry = {
        id = mgr.seq, url = tostring(url), tag = opts.tag or "",
        cb = opts.callback, deadline = nowMs() + (tonumber(opts.timeoutMs) or N.CONFIG.TIMEOUT_MS),
        started = nowMs(), json = opts.json ~= false, binary = opts.binary == true,
        limit = tonumber(opts.limit) or N.CONFIG.HTTP_MAX_BYTES, handle = type(handle) == "table" and handle or nil,
    }
    mgr.pending[#mgr.pending + 1] = entry
    return true
end

local function findPending(mgr, url)
    for i, e in ipairs(mgr.pending) do
        if e.url == url then return i, e end
    end
    for i, e in ipairs(mgr.pending) do
        if tostring(url):find(e.url, 1, true) or e.url:find(tostring(url), 1, true) then return i, e end
    end
    return nil
end

local function readHandle(handle, limit)
    if type(handle) ~= "table" then return nil, "No handle" end
    local ok, raw = pcall(function()
        if type(handle.readAll) == "function" then return handle.readAll() end
        return nil
    end)
    pcall(function() if type(handle.close) == "function" then handle.close() end end)
    if not ok then return nil, "Read failed" end
    if type(raw) ~= "string" then return nil, "Empty response" end
    if limit and #raw > limit then return nil, "Response too large" end
    return raw
end

-- Обработка http_success / http_failure (вызывается из главного цикла).
function N.onHttp(mgr, event, a, b, c)
    if type(mgr) ~= "table" then return false end
    local url = tostring(a or "")
    local idx, entry = findPending(mgr, url)
    if not idx then return false end
    table.remove(mgr.pending, idx)
    local elapsed = nowMs() - (entry.started or 0)
    if event == "http_success" then
        local handle = b
        if type(handle) ~= "table" and type(c) == "table" then handle = c end
        if type(handle) ~= "table" and entry.handle then handle = entry.handle end
        local raw, rerr = readHandle(handle, entry.limit)
        if not raw then
            callCb(entry.cb, false, nil, rerr or "Read failed", { tag = entry.tag, ms = elapsed })
            return true
        end
        local data = raw
        if entry.json then
            local j = jsonDecode(raw)
            data = j
        end
        callCb(entry.cb, true, data, nil, { tag = entry.tag, ms = elapsed, bytes = #raw, url = entry.url }, raw)
        return true
    else
        local rawerr = b
        if type(rawerr) == "table" then
            pcall(function() if type(rawerr.close) == "function" then rawerr.close() end end)
            rawerr = c
        end
        local msg = tostring(rawerr or "HTTP failure")
        if msg:lower():find("domain not permitted", 1, true) then msg = "Domain not permitted" end
        callCb(entry.cb, false, nil, msg, { tag = entry.tag, ms = elapsed })
        return true
    end
end

-- Проверка таймаутов HTTP и Rednet; возвращает true, если что-то истекло/изменилось.
function N.tick(mgr, now)
    if type(mgr) ~= "table" then return false end
    now = now or nowMs()
    local changed = false
    for i = #mgr.pending, 1, -1 do
        local e = mgr.pending[i]
        if e.deadline and now >= e.deadline then
            table.remove(mgr.pending, i)
            if e.handle then pcall(function() if type(e.handle.close) == "function" then e.handle.close() end end) end
            callCb(e.cb, false, nil, "Timeout", { tag = e.tag, ms = now - (e.started or now), timeout = true })
            changed = true
        end
    end
    for i = #mgr.rednetPending, 1, -1 do
        local r = mgr.rednetPending[i]
        if now >= r.deadline then
            table.remove(mgr.rednetPending, i)
            callCb(r.cb, false, nil, "Rednet timeout (2s)")
            changed = true
        end
    end
    if mgr.rednetScan and not mgr.rednetScan.done and now >= mgr.rednetScan.deadline then
        mgr.rednetScan.done = true
        local hosts = mgr.rednetScan.hosts
        local cb = mgr.rednetScan.onDone
        if type(mgr.rednetScan.onUpdate) == "function" then pcall(mgr.rednetScan.onUpdate, hosts, true) end
        callCb(cb, true, hosts)
        changed = true
    end
    return changed
end

function N.cancel(mgr, tag)
    if type(mgr) ~= "table" then return 0 end
    local n = 0
    for i = #mgr.pending, 1, -1 do
        local e = mgr.pending[i]
        if e.tag == tag or e.url == tag then
            table.remove(mgr.pending, i)
            if e.handle then pcall(function() if type(e.handle.close) == "function" then e.handle.close() end end) end
            n = n + 1
        end
    end
    return n
end

-- ===== Wikipedia API (работает напрямую без сервера) =====
function N.wikiSearch(mgr, query, lang, cb)
    lang = (lang == "en") and "en" or "ru"
    query = trim(query)
    if query == "" then callCb(cb, true, {}, nil, { ms = 0, bytes = 0 }); return true end
    local url = N.CONFIG.WIKI_API[lang] .. "?action=query&list=search&format=json&utf8=1&srlimit=8&srsearch=" .. enc(query)
    return N.request(mgr, url, {
        tag = "wiki_search", callback = function(ok, data, err, meta)
            if not ok then callCb(cb, false, nil, tostring(err or "Wikipedia error"), meta); return end
            local results = {}
            local arr = type(data) == "table" and data.query and data.query.search
            if type(arr) == "table" then
                for _, it in ipairs(arr) do
                    results[#results + 1] = {
                        title = tostring(it.title or ""),
                        desc = stripTags(it.snippet or ""),
                        size = tonumber(it.size) or 0,
                    }
                end
            end
            callCb(cb, true, results, nil, meta)
        end,
    })
end

local function parseSummary(data, lang)
    if type(data) ~= "table" then return nil end
    local title = tostring(data.title or "")
    if title == "" then return nil end
    local url = nil
    if type(data.content_urls) == "table" and type(data.content_urls.desktop) == "table" then
        url = data.content_urls.desktop.page
    end
    if not url then url = "https://" .. lang .. ".wikipedia.org/wiki/" .. enc(title:gsub(" ", "_")) end
    return {
        status = "ok", title = title, description = tostring(data.description or ""),
        extract = tostring(data.extract or ""), lang = lang, url = tostring(url),
        thumbnail = type(data.thumbnail) == "table" and data.thumbnail.source or nil,
    }
end

function N.wikiSummary(mgr, title, lang, cb)
    lang = (lang == "en") and "en" or "ru"
    title = trim(title)
    if title == "" then callCb(cb, false, nil, "Empty title"); return false end
    local url = N.CONFIG.WIKI_SUMMARY[lang] .. enc(title:gsub(" ", "_"))
    return N.request(mgr, url, {
        tag = "wiki_article", callback = function(ok, data, err, meta)
            if not ok then callCb(cb, false, nil, tostring(err or "Wikipedia error"), meta); return end
            local parsed = parseSummary(data, lang)
            if parsed then callCb(cb, true, parsed, nil, meta) else callCb(cb, false, nil, "Article not found", meta) end
        end,
    })
end

function N.wikiRandom(mgr, lang, cb)
    lang = (lang == "en") and "en" or "ru"
    local url = N.CONFIG.WIKI_RANDOM[lang]
    return N.request(mgr, url, {
        tag = "wiki_random", callback = function(ok, data, err, meta)
            if not ok then callCb(cb, false, nil, tostring(err or "Wikipedia error"), meta); return end
            local parsed = parseSummary(data, lang)
            if parsed then callCb(cb, true, parsed, nil, meta) else callCb(cb, false, nil, "No random article", meta) end
        end,
    })
end

-- ===== Open-Meteo погода =====
local WMO = {
    [0] = { "Ясно", "[*]" }, [1] = { "В основном ясно", "[*]" }, [2] = { "Переменная облачность", "[~]" }, [3] = { "Пасмурно", "[~]" },
    [45] = { "Туман", "[~]" }, [48] = { "Изморозь", "[~]" },
    [51] = { "Морось", "[/]" }, [53] = { "Морось", "[/]" }, [55] = { "Морось", "[/]" },
    [61] = { "Небольшой дождь", "[/]" }, [63] = { "Дождь", "[/]" }, [65] = { "Сильный дождь", "[/]" },
    [71] = { "Небольшой снег", "[*]" }, [73] = { "Снег", "[*]" }, [75] = { "Сильный снег", "[*]" }, [77] = { "Снежные зёрна", "[*]" },
    [80] = { "Ливень", "[/]" }, [81] = { "Ливень", "[/]" }, [82] = { "Сильный ливень", "[/]" },
    [85] = { "Снегопад", "[*]" }, [86] = { "Сильный снегопад", "[*]" },
    [95] = { "Гроза", "[!]" }, [96] = { "Гроза с градом", "[!]" }, [99] = { "Гроза с градом", "[!]" },
}
local function wmo(code)
    local w = WMO[math.floor(tonumber(code) or -1)]
    if w then return w[1], w[2] end
    return "Погода", "[~]"
end

function N.weather(mgr, city, cb)
    city = trim(city)
    if city == "" then callCb(cb, false, nil, "City not set"); return false end
    local geoUrl = N.CONFIG.GEO_URL .. "?name=" .. enc(city) .. "&count=1&language=ru&format=json"
    return N.request(mgr, geoUrl, {
        tag = "weather",
        callback = function(ok, data, err, meta1)
            if not ok then callCb(cb, false, nil, tostring(err or "Weather error"), meta1); return end
            local first = type(data) == "table" and type(data.results) == "table" and data.results[1] or nil
            if type(first) ~= "table" then callCb(cb, false, nil, "Город не найден", meta1); return end
            local lat, lon = tonumber(first.latitude), tonumber(first.longitude)
            if not lat or not lon then callCb(cb, false, nil, "Bad geocode", meta1); return end
            local name = tostring(first.name or city)
            if first.country then name = name .. ", " .. tostring(first.country) end
            local fUrl = N.CONFIG.FORECAST_URL .. "?latitude=" .. tostring(lat) .. "&longitude=" .. tostring(lon)
                .. "&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m"
                .. "&daily=weather_code,temperature_2m_max,temperature_2m_min&forecast_days=3&timezone=auto"
            N.request(mgr, fUrl, {
                tag = "weather",
                callback = function(ok2, fdata, err2, meta2)
                    if not ok2 then callCb(cb, false, nil, tostring(err2 or "Weather error"), meta2 or meta1); return end
                    local cur = type(fdata) == "table" and fdata.current or {}
                    local daily = type(fdata) == "table" and fdata.daily or {}
                    local desc, icon = wmo(cur.weather_code)
                    local days = {}
                    if type(daily.time) == "table" then
                        for i = 1, math.min(3, #daily.time) do
                            local dd, di = wmo(type(daily.weather_code) == "table" and daily.weather_code[i] or 0)
                            days[#days + 1] = {
                                date = tostring(daily.time[i] or ""),
                                min = tonumber(type(daily.temperature_2m_min) == "table" and daily.temperature_2m_min[i]) or 0,
                                max = tonumber(type(daily.temperature_2m_max) == "table" and daily.temperature_2m_max[i]) or 0,
                                desc = dd, icon = di,
                            }
                        end
                    end
                    callCb(cb, true, {
                        status = "ok", city = name, temp = tonumber(cur.temperature_2m) or 0,
                        feels = tonumber(cur.apparent_temperature) or 0, humidity = tonumber(cur.relative_humidity_2m) or 0,
                        wind = tonumber(cur.wind_speed_10m) or 0, desc = desc, icon = icon, days = days,
                        line = desc,
                    }, nil, meta2 or meta1)
                end,
            })
        end,
    })
end

-- ===== Reader и веб-поиск через бэкенд =====
function N.backendUrl(settings)
    local b = tostring((type(settings) == "table" and settings.backend) or "")
    if b == "" then b = N.CONFIG.BACKEND_DEFAULT or "" end
    b = b:gsub("/+$", "")
    return b
end

local function apiErrText(status, data, raw)
    if type(data) == "table" then
        local e = data.error or data.detail
        if type(e) == "table" then e = e.code or e.message or e end
        if e then return tostring(e), tostring(data.code or data.error_code or "") end
    end
    return nil
end

function N.reader(mgr, targetUrl, backend, cb)
    backend = tostring(backend or ""):gsub("/+$", "")
    if backend == "" then callCb(cb, false, nil, "backend_missing", "backend_missing"); return false end
    local url = backend .. "/api/reader?url=" .. enc(targetUrl)
    return N.request(mgr, url, {
        tag = "reader", timeoutMs = 15000,
        callback = function(ok, data, err, meta, raw)
            if not ok then
                local msg = tostring(err or "Reader error")
                if msg == "Read failed" or msg == "Empty response" then msg = "Server offline" end
                callCb(cb, false, nil, msg, meta); return
            end
            local e, code = apiErrText(0, data, raw)
            if e then callCb(cb, false, nil, e, meta); return end
            if type(data) == "table" and type(data.blocks) == "table" then
                data.source = data.source or "reader"
                data.url = data.url or targetUrl
                callCb(cb, true, data, nil, meta); return
            end
            callCb(cb, false, nil, "Bad Reader JSON", meta)
        end,
    })
end

function N.webSearch(mgr, query, lang, backend, cb)
    backend = tostring(backend or ""):gsub("/+$", "")
    if backend == "" then callCb(cb, false, nil, "backend_missing", "backend_missing"); return false end
    local url = backend .. "/api/search?q=" .. enc(query) .. "&lang=" .. enc(lang or "ru")
    return N.request(mgr, url, {
        tag = "web_search", timeoutMs = 12000,
        callback = function(ok, data, err, meta, raw)
            if not ok then callCb(cb, false, nil, tostring(err or "Search error"), meta); return end
            local e = apiErrText(0, data, raw)
            if e then callCb(cb, false, nil, e, meta); return end
            local results = {}
            if type(data) == "table" then
                local arr = data.results or (data.query and data.query.search) or nil
                if type(arr) == "table" then
                    for _, it in ipairs(arr) do
                        if type(it) == "table" then
                            results[#results + 1] = {
                                title = tostring(it.title or it.name or ""),
                                url = tostring(it.url or it.link or ""),
                                desc = tostring(it.desc or it.snippet or it.description or ""),
                            }
                        end
                    end
                elseif type(data.blocks) == "table" then
                    for _, b in ipairs(data.blocks) do
                        if type(b) == "table" and b.type == "link" then
                            results[#results + 1] = { title = tostring(b.label or b.url or ""), url = tostring(b.url or ""), desc = tostring(b.desc or "") }
                        end
                    end
                end
            end
            callCb(cb, true, results, nil, meta)
        end,
    })
end

local VIDEO_HINTS = {
    blocked = "YouTube заблокировал запрос с сервера. Загрузите MP4 на сайт бэкенда и введите 4-значный код здесь.",
    too_long = "Видео длиннее лимита сервера (MAX_VIDEO_SECONDS).",
    live = "Прямые трансляции не поддерживаются.",
    unavailable = "Видео недоступно (удалено, приватное или с возрастным ограничением).",
    rate_limited = "Слишком много запросов к серверу — попробуйте позже.",
    busy = "Сервер занят конвертацией — повторите через минуту.",
}

function N.videoInfo(mgr, id, backend, isCode, screenParams, cb)
    backend = tostring(backend or ""):gsub("/+$", "")
    if backend == "" then callCb(cb, false, nil, "backend_missing", "backend_missing"); return false end
    local url
    if isCode then
        url = backend .. "/api/stream/info?id=" .. enc(id) .. (screenParams and ("&" .. screenParams) or "")
    else
        url = backend .. "/api/youtube/info?id=" .. enc(id) .. (screenParams and ("&" .. screenParams) or "")
    end
    return N.request(mgr, url, {
        tag = "video_info", timeoutMs = 20000,
        callback = function(ok, data, err, meta, raw)
            if not ok then
                local msg = tostring(err or "Server error")
                if msg:lower():find("timeout", 1, true) then
                    callCb(cb, false, nil, "Сервер не отвечает (timeout). Проверьте BACKEND_URL и доступность.", "timeout", meta); return
                end
                callCb(cb, false, nil, "Сервер недоступен: " .. msg .. ". Проверьте BACKEND_URL в настройках.", "offline", meta); return
            end
            if type(data) ~= "table" then callCb(cb, false, nil, "Bad server response", "bad_json", meta); return end
            local code = tostring(data.code or (type(data.error) == "table" and data.error.code) or data.error_code or "")
            local errMsg = data.error
            if type(errMsg) == "table" then errMsg = errMsg.message or errMsg.code end
            if (data.ok == false or code ~= "" or errMsg) and not data.title then
                local hint = VIDEO_HINTS[code] or tostring(errMsg or data.message or "Видео недоступно")
                if code == "blocked" or tostring(errMsg):lower():find("blocked", 1, true) or tostring(errMsg):lower():find("403", 1, true) then
                    hint = VIDEO_HINTS.blocked; code = code ~= "" and code or "blocked"
                elseif tostring(errMsg):lower():find("live", 1, true) then hint = VIDEO_HINTS.live; code = "live"
                elseif tostring(errMsg):lower():find("too long", 1, true) or tostring(errMsg):lower():find("duration", 1, true) then hint = VIDEO_HINTS.too_long; code = "too_long"
                end
                callCb(cb, false, nil, hint, code ~= "" and code or "unavailable", meta or data); return
            end
            callCb(cb, true, {
                id = tostring(data.id or id), title = tostring(data.title or ("Видео " .. id)),
                channel = tostring(data.channel or data.uploader or "—"),
                duration = tonumber(data.duration) or 0,
                code = isCode and id or nil,
            }, nil, meta)
        end,
    })
end

function N.catalog(mgr, backend, cb)
    backend = tostring(backend or ""):gsub("/+$", "")
    if backend == "" then callCb(cb, false, nil, "backend_missing"); return false end
    return N.request(mgr, backend .. "/api/catalog", {
        tag = "catalog",
        callback = function(ok, data, err, meta)
            if not ok then callCb(cb, false, nil, tostring(err or "Catalog error"), meta); return end
            local out = {}
            local arr = type(data) == "table" and (data.items or data.catalog or (data.ok and data.items) or data) or nil
            if type(arr) == "table" then
                for _, it in ipairs(arr) do
                    if type(it) == "table" then
                        out[#out + 1] = { id = tostring(it.id or it.code or ""), title = tostring(it.title or it.name or it.id or ""), desc = tostring(it.desc or it.description or "") }
                    end
                end
            end
            callCb(cb, true, out, nil, meta)
        end,
    })
end

-- ===== Rednet Web (протокол asksis_web) =====
local function listModemSides()
    local sides = {}
    if type(peripheral) ~= "table" or type(peripheral.getNames) ~= "function" then return sides end
    local ok, names = pcall(peripheral.getNames)
    if not ok or type(names) ~= "table" then return sides end
    for _, name in ipairs(names) do
        local okT, typ = pcall(function() return peripheral.getType(name) end)
        if okT then
            if type(typ) == "table" then
                for _, t in ipairs(typ) do if tostring(t):lower():find("modem", 1, true) then sides[#sides + 1] = name; break end end
            elseif tostring(typ or ""):lower():find("modem", 1, true) then
                sides[#sides + 1] = name
            end
        end
    end
    return sides
end

function N.hasModem()
    if type(rednet) ~= "table" then return false end
    local okOpen, isOpen = pcall(function() return rednet.isOpen and rednet.isOpen() end)
    if okOpen and isOpen then return true end
    if type(rednet.open) == "function" then
        for _, side in ipairs(listModemSides()) do
            pcall(rednet.open, side)
        end
        okOpen, isOpen = pcall(function() return rednet.isOpen and rednet.isOpen() end)
        if okOpen and isOpen then return true end
    end
    return false
end

function N.rednetRequest(mgr, hostId, path, cb)
    if type(mgr) ~= "table" then return false, "No manager" end
    if not N.hasModem() then callCb(cb, false, nil, "Modem not found"); return false, "Modem not found" end
    hostId = tonumber(hostId)
    if not hostId then callCb(cb, false, nil, "Bad rednet ID"); return false, "Bad rednet ID" end
    path = tostring(path or "/")
    if path == "" then path = "/" end
    if path:sub(1, 1) ~= "/" then path = "/" .. path end
    if #path > 200 then path = path:sub(1, 200) end
    if type(rednet.send) ~= "function" then callCb(cb, false, nil, "Modem not found"); return false, "Modem not found" end
    local myId = 0
    pcall(function() myId = os.getComputerID() end)
    local ok, sent = pcall(rednet.send, hostId, { op = "get", path = path, from = myId }, "asksis_web")
    if not ok or sent == false then callCb(cb, false, nil, "Rednet send failed"); return false, "Rednet send failed" end
    mgr.rednetPending[#mgr.rednetPending + 1] = {
        host = hostId, path = path, cb = cb, deadline = nowMs() + N.CONFIG.REDNET_TIMEOUT_MS,
    }
    return true
end

function N.rednetDiscover(mgr, onUpdate, onDone)
    if type(mgr) ~= "table" then return false, "No manager" end
    if not N.hasModem() then callCb(onDone, false, "Modem not found"); return false, "Modem not found" end
    local myId = 0
    pcall(function() myId = os.getComputerID() end)
    local scan = { hosts = {}, deadline = nowMs() + 1500, done = false, onUpdate = onUpdate, onDone = onDone }
    mgr.rednetScan = scan
    if type(rednet.broadcast) == "function" then
        pcall(rednet.broadcast, { op = "ping", from = myId }, "asksis_web")
    end
    return true
end

local function pageFromRednetMessage(msg)
    if type(msg) == "string" then
        if #msg > N.CONFIG.REDNET_MAX_BYTES then return nil, "Response too large" end
        local data = jsonDecode(msg)
        if type(data) ~= "table" then
            if type(textutils) == "table" and type(textutils.unserialize) == "function" then
                local ok, t = pcall(textutils.unserialize, msg)
                if ok then data = t end
            end
        end
        if type(data) ~= "table" then return nil, "Bad rednet page" end
        msg = data
    end
    if type(msg) ~= "table" then return nil, "Bad rednet page" end
    local page = msg
    if msg.op == "page" then page = msg.page or msg end
    if type(page.blocks) ~= "table" then return nil, "Not an Asksis Page" end
    -- ограничение размера ответа (приблизительно через JSON)
    if type(textutils) == "table" and type(textutils.serialiseJSON) == "function" then
        local okJ, json = pcall(textutils.serialiseJSON, page)
        if okJ and type(json) == "string" and #json > N.CONFIG.REDNET_MAX_BYTES then return nil, "Response too large" end
    end
    return page
end

-- Возвращает true, если сообщение обработано (изменило состояние).
function N.onRednet(mgr, senderId, message, protocol)
    if type(mgr) ~= "table" then return false end
    if protocol ~= nil and tostring(protocol) ~= "" and tostring(protocol) ~= "asksis_web" then return false end
    if type(message) ~= "table" and type(message) ~= "string" then return false end
    local changed = false
    if type(message) == "table" and message.op == "pong" then
        local scan = mgr.rednetScan
        if scan and not scan.done then
            local hid = tonumber(message.id) or tonumber(senderId)
            if hid and hid ~= 0 then
                local found = false
                for _, h in ipairs(scan.hosts) do if h.id == hid then found = true break end end
                if not found then
                    scan.hosts[#scan.hosts + 1] = { id = hid, name = tostring(message.name or ("Rednet #" .. hid)), desc = tostring(message.desc or "") }
                    table.sort(scan.hosts, function(a, b) return a.id < b.id end)
                    if type(scan.onUpdate) == "function" then pcall(scan.onUpdate, scan.hosts, false) end
                end
            end
            changed = true
        end
    end
    local page, perr
    if type(message) == "table" and (message.blocks or message.op == "page") then
        page, perr = pageFromRednetMessage(message)
    elseif type(message) == "string" then
        page, perr = pageFromRednetMessage(message)
    end
    local idx
    for i, r in ipairs(mgr.rednetPending) do
        if r.host == tonumber(senderId) then idx = i; break end
    end
    if idx then
        local req = table.remove(mgr.rednetPending, idx)
        if page then
            page.source = page.source or "rednet"
            page.url = page.url or ("rednet://" .. tostring(senderId) .. req.path)
            callCb(req.cb, true, page, nil, { ms = 0, bytes = 0 })
        else
            callCb(req.cb, false, nil, perr or "Bad rednet page")
        end
        changed = true
    elseif page and not idx then
        -- ответ без ожидающего запроса игнорируем
    end
    return changed
end

return N
