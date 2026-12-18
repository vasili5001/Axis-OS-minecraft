-- axis/apps/asksis_router.lua — умный омнибокс Asksis: чистый разбор ввода, калькулятор, HEX.
-- Никакого динамического исполнения кода: всё разбирается вручную (рекурсивный спуск).
local R = {}

local function trim(s)
    s = tostring(s or "")
    return (s:gsub("^[ \t\r\n]+", ""):gsub("[ \t\r\n]+$", ""))
end
R.trim = trim

local function normSpace(s)
    return (trim(s):gsub("[ \t\r\n]+", " "))
end

-- ===== UTF-8 percent-encoding (не зависит от версии textutils.urlEncode) =====
function R.urlEncodeUTF8(s)
    s = tostring(s or "")
    return (s:gsub("[^A-Za-z0-9%-_%.~]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end
R.urlEncode = R.urlEncodeUTF8

function R.urlDecode(s)
    s = tostring(s or ""):gsub("+", " ")
    return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

local function queryParams(q)
    local out = {}
    q = tostring(q or ""):gsub("^%?", "")
    for k, v in q:gmatch("([^&=]+)=?([^&]*)") do
        out[R.urlDecode(k)] = R.urlDecode(v)
    end
    return out
end
R.queryParams = queryParams

-- ===== Безопасный калькулятор (только числа, + - * / ^ % ( ), sqrt/abs/floor/ceil/sin/cos) =====
local CALC_FUNCS = {
    sqrt = function(x) if x < 0 then error("sqrt domain") end return math.sqrt(x) end,
    abs = math.abs, floor = math.floor, ceil = math.ceil,
    sin = function(x) return math.sin(x) end, cos = function(x) return math.cos(x) end,
}

local function calcEval(raw)
    local s = tostring(raw or ""):gsub("[ \t\r\n]+", "")
    if s == "" then error("Empty expression") end
    if #s > 160 then error("Expression too long") end
    if s:find("[^%d%.%+%-%*/%^%%%(%)%a]") then error("Bad character") end
    local pos = 1
    local parseExpr, parseTerm, parsePower, parseUnary, parsePrimary
    parseExpr = function()
        local v = parseTerm()
        while true do
            local c = s:sub(pos, pos)
            if c == "+" then pos = pos + 1; v = v + parseTerm()
            elseif c == "-" then pos = pos + 1; v = v - parseTerm()
            else break end
        end
        return v
    end
    parseTerm = function()
        local v = parsePower()
        while true do
            local c = s:sub(pos, pos)
            if c == "*" then pos = pos + 1; v = v * parsePower()
            elseif c == "/" then pos = pos + 1
                local d = parsePower()
                if d == 0 then error("Division by zero") end
                v = v / d
            elseif c == "%" then pos = pos + 1
                local d = parsePower()
                if d == 0 then error("Division by zero") end
                v = v % d
            else break end
        end
        return v
    end
    parsePower = function()
        local v = parseUnary()
        if s:sub(pos, pos) == "^" then
            pos = pos + 1
            local e = parsePower()
            v = v ^ e
        end
        return v
    end
    parseUnary = function()
        local c = s:sub(pos, pos)
        if c == "-" then pos = pos + 1; return -parseUnary() end
        if c == "+" then pos = pos + 1; return parseUnary() end
        return parsePrimary()
    end
    parsePrimary = function()
        local c = s:sub(pos, pos)
        if c == "(" then
            pos = pos + 1
            local v = parseExpr()
            if s:sub(pos, pos) ~= ")" then error("Missing )") end
            pos = pos + 1
            return v
        end
        local num = s:match("^%d+%.?%d*", pos) or s:match("^%.%d+", pos)
        if num then
            pos = pos + #num
            return tonumber(num)
        end
        local name = s:match("^[a-zA-Z]+", pos)
        if name then
            pos = pos + #name
            if name == "pi" then return math.pi end
            local fn = CALC_FUNCS[name]
            if not fn then error("Unknown function: " .. name) end
            if s:sub(pos, pos) ~= "(" then error("Expected ( after " .. name) end
            pos = pos + 1
            local arg = parseExpr()
            if s:sub(pos, pos) ~= ")" then error("Missing )") end
            pos = pos + 1
            return fn(arg)
        end
        error("Unexpected symbol")
    end
    local v = parseExpr()
    if pos <= #s then error("Unexpected: " .. s:sub(pos)) end
    if v ~= v or v == math.huge or v == -math.huge then error("Result is not finite") end
    return v
end

-- Возвращает число или nil, сообщение об ошибке.
function R.calc(expr)
    local ok, v = pcall(calcEval, expr)
    if not ok then return nil, tostring(v):gsub("^.-:%d+: ", "") end
    if type(v) ~= "number" then return nil, "Not a number" end
    if math.abs(v - math.floor(v + 0.5)) < 1e-9 then v = math.floor(v + 0.5) end
    if v == 0 then v = 0 end
    return v
end

function R.formatNumber(v)
    v = tonumber(v)
    if not v then return "?" end
    if math.abs(v - math.floor(v + 0.5)) < 1e-9 then return tostring(math.floor(v + 0.5)) end
    local s = string.format("%.10g", v)
    return s
end

-- ===== HEX / RGB / HSL / контраст =====
function R.hexInfo(raw)
    local s = trim(raw):gsub("^#", "")
    if #s ~= 6 or not s:match("^%x%x%x%x%x%x$") then return nil, "Bad hex (need #rrggbb)" end
    local r = tonumber(s:sub(1, 2), 16)
    local g = tonumber(s:sub(3, 4), 16)
    local b = tonumber(s:sub(5, 6), 16)
    local rf, gf, bf = r / 255, g / 255, b / 255
    local mx, mn = math.max(rf, gf, bf), math.min(rf, gf, bf)
    local l = (mx + mn) / 2
    local h, sat = 0, 0
    if mx ~= mn then
        local d = mx - mn
        sat = d / (1 - math.abs(2 * l - 1))
        if mx == rf then h = ((gf - bf) / d) % 6
        elseif mx == gf then h = (bf - rf) / d + 2
        else h = (rf - gf) / d + 4 end
        h = h * 60
        if h < 0 then h = h + 360 end
    end
    local function lin(c)
        c = c / 255
        if c <= 0.03928 then return c / 12.92 end
        return ((c + 0.055) / 1.055) ^ 2.4
    end
    local lum = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    local cw = 1.05 / (lum + 0.05)
    local cb = (lum + 0.05) / 0.05
    local textColor = (cb >= cw) and "#000000" or "#FFFFFF"
    return {
        hex = "#" .. s:upper(), r = r, g = g, b = b,
        h = math.floor(h + 0.5) % 360, s = math.floor(sat * 100 + 0.5), l = math.floor(l * 100 + 0.5),
        textColor = textColor, contrast = math.max(cw, cb), luminance = lum,
    }
end

-- ===== Разбор URL без групповых квантификаторов (Lua-паттерны их не поддерживают) =====
-- Возвращает scheme(lower), host(lower), path (с ведущим /), query (с ?)
local function splitUrl(s)
    s = tostring(s or "")
    s = s:gsub("#.*$", "")
    local scheme, rest = s:match("^([%a][%w+.-]*)://(.*)$")
    if not scheme then return nil end
    local host, tail = rest:match("^([^/?#]+)(.*)$")
    host = tostring(host or ""):lower()
    tail = tail or ""
    local qpos = tail:find("?", 1, true)
    local path, query = tail, ""
    if qpos then path = tail:sub(1, qpos - 1); query = tail:sub(qpos) end
    if path == "" then path = "/" end
    return scheme:lower(), host, path, query
end
R.splitUrl = splitUrl

-- ===== YouTube =====
local function validVideoId(id)
    return type(id) == "string" and #id == 11 and id:match("^[%w_-]+$") ~= nil
end
R.validVideoId = validVideoId

function R.parseYouTube(raw)
    local s = trim(raw)
    if s == "" then return nil end
    local low = s:lower()
    -- Голый ID (11 символов) — только для страницы YouTube / !yt (не для обычного текста)
    if validVideoId(s) then return s end
    if low:sub(1, 7) == "axis://" then s = "https://" .. s:sub(8) end
    if not s:match("^%a[%w+.-]*://") then
        if s:lower():match("^youtu%.be/") or s:lower():match("^[%w.-]*youtube%.com") then s = "https://" .. s end
    end
    local scheme, host, path, query = splitUrl(s)
    if not scheme or (scheme ~= "http" and scheme ~= "https") then return nil end
    host = host:gsub("^www%.", ""):gsub("^m%.", ""):gsub("^music%.", "")
    local id
    if host == "youtu.be" then
        id = path:match("^/([%w_-]+)")
    elseif host == "youtube.com" or host == "youtube-nocookie.com" then
        local params = queryParams(query)
        id = params.v
        if not validVideoId(id) then
            id = path:match("^/shorts/([%w_-]+)") or path:match("^/embed/([%w_-]+)")
                or path:match("^/live/([%w_-]+)") or path:match("^/v/([%w_-]+)")
        end
    end
    if validVideoId(id) then return id end
    return nil
end

local function parseRednet(raw)
    local s = trim(raw)
    local rest = s:match("^rednet://(.*)$") or s
    rest = rest:gsub("[?#].*$", "")
    local host, tail = rest:match("^([^/]+)(/.*)$")
    if not host then host = rest:match("^([^/]+)$"); tail = "/" end
    if not host or host == "" then return nil end
    local path = tail or "/"
    if path == "" then path = "/" end
    if path:sub(1, 1) ~= "/" then path = "/" .. path end
    local id = tonumber(host)
    return { kind = "rednet", host = host, id = id, path = path, url = "rednet://" .. host .. path }
end

local INTERNAL = {
    home = true, wiki = true, store = true, weather = true, tools = true, radio = true,
    rednet = true, youtube = true, history = true, bookmarks = true, settings = true,
    help = true, dino = true,
}

-- ===== Главный разбор ввода (строгий порядок приоритета) =====
function R.parseInput(raw)
    local s = trim(raw)
    if s == "" then return { kind = "axis", route = "home", url = "axis://home" } end
    local lower = s:lower()

    -- 2) Bang-команды
    if lower:sub(1, 1) == "!" then
        local bang, rest = s:match("^([^ \t\r\n]+)[ \t\r\n]*(.*)$")
        bang = tostring(bang or ""):lower()
        rest = trim(rest or "")
        if bang == "!w" or bang == "!we" then
            local lang = (bang == "!we") and "en" or "ru"
            if rest == "" then
                return { kind = "axis", route = "wiki", lang = lang, url = "axis://wiki" }
            end
            if R.parseYouTube(rest) then
                -- !w со ссылкой youtube не перехватываем: это поисковый запрос
            end
            return {
                kind = "wiki_search", lang = lang, query = rest,
                url = "axis://wiki/search?q=" .. R.urlEncodeUTF8(rest) .. "&lang=" .. lang,
            }
        elseif bang == "!yt" then
            if rest == "" then return { kind = "axis", route = "youtube", url = "axis://youtube" } end
            local id = R.parseYouTube(rest)
            if id then
                return { kind = "youtube", videoId = id, autoPlay = true, fromBang = true,
                    url = "asksis://player/" .. id, raw = rest }
            end
            if rest:match("^[%w_-]+$") and validVideoId(rest) then
                return { kind = "youtube", videoId = rest, autoPlay = true, fromBang = true,
                    url = "asksis://player/" .. rest, raw = rest }
            end
            return { kind = "youtube_search", query = rest,
                url = "axis://youtube?q=" .. R.urlEncodeUTF8(rest) }
        elseif bang == "!p" then
            return { kind = "web_search", query = rest, url = "asksis://search?q=" .. R.urlEncodeUTF8(rest) .. "&src=web" }
        elseif bang == "!c" then
            local v, err = R.calc(rest)
            return { kind = "calc", expr = rest, result = v, error = err,
                url = "asksis://calc?expr=" .. R.urlEncodeUTF8(rest) }
        elseif bang == "!hex" then
            local info, err = R.hexInfo(rest)
            if info then
                info.kind = "hex"; info.label = info.hex
                info.url = "asksis://hex/" .. info.hex:sub(2)
                return info
            end
            return { kind = "hex", error = err or "Bad hex", raw = rest, url = "asksis://hex/000000" }
        elseif bang == "!rn" then
            local r = parseRednet("rednet://" .. rest)
            if r then return r end
            return { kind = "rednet", host = "", id = nil, path = "/", error = "Bad rednet address", url = "rednet://" }
        else
            return { kind = "search", query = s, url = "asksis://search?q=" .. R.urlEncodeUTF8(s) }
        end
    end

    -- 3) Короткие коды медиа: только явный префикс code:
    local codeRest = s:match("^[cC][oO][dD][eE]:(.+)$")
    if codeRest then
        codeRest = trim(codeRest)
        if #codeRest >= 4 and #codeRest <= 8 and codeRest:match("^[A-Z0-9]+$") then
            return { kind = "code", code = codeRest, url = "asksis://code/" .. codeRest }
        end
    end

    -- 4) YouTube-ссылки (https:// и axis://)
    local yt = R.parseYouTube(s)
    if yt and (s:lower():find("youtu", 1, true)) then
        return { kind = "youtube", videoId = yt, url = "asksis://player/" .. yt, raw = s }
    end

    -- 5) Прямые .axv / .dfpwm ссылки
    local lowNoQuery = lower:gsub("[?#].*$", "")
    if (lower:sub(1, 7) == "http://" or lower:sub(1, 8) == "https://") and not s:find("[ \t\r\n]") then
        local sub = lowNoQuery:match("%.(axv)$") and "axv" or (lowNoQuery:match("%.(dfpwm)$") and "dfpwm" or nil)
        if sub then
            return { kind = "media", subtype = sub, url = s, raw = s }
        end
    end

    -- 6) rednet://
    if lower:sub(1, 9) == "rednet://" then
        local r = parseRednet(s)
        if r then return r end
    end

    -- Специальные asksis:// ссылки (плеер, код, калькулятор, hex, поиск)
    if lower:sub(1, 9) == "asksis://" then
        local rest = s:sub(10)
        local host, tail = rest:match("^([^/?#]+)(.*)$")
        host = tostring(host or ""):lower()
        tail = tail or ""
        if host == "player" then
            local arg = R.urlDecode((tail:gsub("^/", "")))
            local id = R.parseYouTube(arg) or (validVideoId(arg) and arg or nil)
            if id then return { kind = "youtube", videoId = id, url = "asksis://player/" .. id, raw = s } end
            return { kind = "youtube_search", query = arg, url = "axis://youtube?q=" .. R.urlEncodeUTF8(arg) }
        elseif host == "code" then
            local code = trim((tail:gsub("^/", ""))):upper()
            if #code >= 4 and code:match("^[A-Z0-9]+$") then
                return { kind = "code", code = code, url = "asksis://code/" .. code }
            end
            return { kind = "axis", route = "youtube", url = "axis://youtube" }
        elseif host == "calc" then
            local q = tail:match("%?(.*)$") or ""
            local expr = R.urlDecode((q:gsub("^expr=", ""):gsub("&.*$", "")))
            local v, err = R.calc(expr)
            return { kind = "calc", expr = expr, result = v, error = err, url = s }
        elseif host == "hex" then
            local h = trim((tail:gsub("^/", ""))):gsub("^#", "")
            local info, err = R.hexInfo(h)
            if info then info.kind = "hex"; info.label = info.hex; info.url = "asksis://hex/" .. info.hex:sub(2); return info end
            return { kind = "hex", error = err or "Bad hex", raw = h, url = s }
        elseif host == "search" then
            local q = queryParams(tail:match("%?(.*)$") or "")
            local query = q.q or ""
            if q.src == "web" then
                return { kind = "web_search", query = query, url = s }
            end
            return { kind = "search", query = query, url = s }
        end
        return { kind = "search", query = rest, url = s }
    end

    -- 7) axis:// внутренние/внешние
    if lower:sub(1, 7) == "axis://" then
        local scheme, host, path, query = splitUrl(s)
        host = host or ""
        path = path or "/"
        query = query or ""
        if host:find(".", 1, true) then
            -- Внешний адрес, записанный через axis://
            local url = "https://" .. host .. path .. query
            local wpLang = host:match("^([%a]+)%.wikipedia%.org$")
            if wpLang and path:match("^/wiki/") then
                local title = R.urlDecode(path:match("^/wiki/(.*)$") or ""):gsub("_", " ")
                return { kind = "wiki_article", lang = wpLang, title = title, url = url, raw = s }
            end
            return { kind = "external", url = url, raw = s }
        end
        local params = queryParams(query)
        if host == "wiki" then
            if path == "/search" or path == "/search/" or params.q then
                local q = params.q or ""
                local lang = (params.lang == "en") and "en" or (params.lang == "ru" and "ru" or nil)
                if q ~= "" then
                    return { kind = "wiki_search", lang = lang or "ru", query = q,
                        url = "axis://wiki/search?q=" .. R.urlEncodeUTF8(q) .. "&lang=" .. (lang or "ru") }
                end
            elseif path == "/article" or path == "/article/" or params.title then
                local title = trim(params.title or "")
                local lang = (params.lang == "en") and "en" or "ru"
                if title ~= "" then
                    return { kind = "wiki_article", lang = lang, title = title,
                        url = "axis://wiki/article?lang=" .. lang .. "&title=" .. R.urlEncodeUTF8(title) }
                end
            end
            local wp = (path == "/" and "") or path
            return { kind = "axis", route = "wiki", lang = params.lang, url = "axis://wiki" .. wp .. query, query = params.q, params = params }
        elseif host == "player" or host == "video" then
            local arg = R.urlDecode(path:gsub("^/", ""))
            local id = R.parseYouTube(arg) or (validVideoId(arg) and arg or nil)
            if id then return { kind = "youtube", videoId = id, url = "asksis://player/" .. id, raw = s } end
        elseif host == "weather" and params.q then
            return { kind = "axis", route = "weather", query = params.q, url = s }
        end
        local cleanPath = (path == "/" and "") or path
        return { kind = "axis", route = INTERNAL[host] and host or host, arg = path, params = params, url = "axis://" .. host .. cleanPath .. query }
    end

    -- 8) Внешний URL (http(s):// или домен с точкой без пробелов)
    local lowTrim = lower
    if lowTrim:sub(1, 7) == "http://" or lowTrim:sub(1, 8) == "https://" or (not s:find("[ \t\r\n]") and s:match("^[%w_.-]+%.[%a][%w_-]*")) then
        local url = s
        if not lowTrim:match("^%a[%w+.-]*://") then url = "https://" .. s end
        local scheme, host, path, query = splitUrl(url)
        host = tostring(host or ""):gsub("^www%.", ""):gsub("^m%.", "")
        local wpLang = host:match("^([%a]+)%.wikipedia%.org$")
        if wpLang and path and path:match("^/wiki/") then
            local title = R.urlDecode(path:match("^/wiki/(.*)$") or ""):gsub("_", " ")
            return { kind = "wiki_article", lang = wpLang, title = title, url = url, raw = s }
        end
        return { kind = "external", url = url, raw = s }
    end

    -- 9) Обычный текст — поисковый запрос
    return { kind = "search", query = s, url = "asksis://search?q=" .. R.urlEncodeUTF8(s) }
end

-- ===== Автодополнение омнибокса =====
local INTERNAL_SUGGEST = {
    { "axis://home", "Asksis Home" }, { "axis://wiki", "Wikipedia" }, { "axis://youtube", "YouTube / Видео" },
    { "axis://weather", "Погода" }, { "axis://radio", "Радио" }, { "axis://store", "Store" },
    { "axis://rednet", "Rednet Web" }, { "axis://tools", "Инструменты" }, { "axis://bookmarks", "Закладки" },
    { "axis://history", "История" }, { "axis://settings", "Настройки" }, { "axis://help", "Справка" },
    { "axis://dino", "Dino — офлайн-игра" },
}
local BANGS = {
    { "!w ", "Wikipedia RU: поиск" }, { "!we ", "Wikipedia EN: поиск" },
    { "!yt ", "YouTube: ссылка / ID / поиск" }, { "!p ", "Веб-поиск (бэкенд)" },
    { "!c ", "Калькулятор" }, { "!hex ", "Цвет HEX" }, { "!rn ", "Rednet сайт" },
}
R.INTERNAL_SUGGEST = INTERNAL_SUGGEST

function R.suggest(raw, bookmarks, history, opts)
    opts = opts or {}
    local q = trim(raw):lower()
    local out, seen = {}, {}
    local function add(text, hint, kind)
        text = tostring(text or "")
        local key = text:lower()
        if text == "" or seen[key] or #out >= (opts.limit or 6) then return end
        seen[key] = true
        out[#out + 1] = { text = text, hint = hint or "", kind = kind or "suggest" }
    end
    if q == "" then return out end
    -- быстрые команды
    for _, b in ipairs(BANGS) do
        if b[1]:sub(1, #q) == q or q:sub(1, #b[1]) == b[1] then add(b[1] .. ((q:sub(1, #b[1]) == b[1]) and trim(raw:sub(#b[1] + 1)) or ""), b[2], "bang") end
    end
    -- внутренние страницы
    for _, it in ipairs(INTERNAL_SUGGEST) do
        if it[1]:find(q, 1, true) then add(it[1], it[2], "internal") end
    end
    -- закладки
    if type(bookmarks) == "table" then
        for _, bm in ipairs(bookmarks) do
            local u = tostring(bm.url or "")
            local t = tostring(bm.title or u)
            if u:lower():find(q, 1, true) or t:lower():find(q, 1, true) then add(u, "★ " .. t, "bookmark") end
        end
    end
    -- история
    if type(history) == "table" then
        for _, h in ipairs(history) do
            local u = tostring(h.url or "")
            local t = tostring(h.title or u)
            if u:lower():find(q, 1, true) or t:lower():find(q, 1, true) then add(u, "История: " .. t, "history") end
        end
    end
    -- прямой запрос/адрес
    if #out < (opts.limit or 6) then
        add(trim(raw), "Открыть / искать", "raw")
    end
    return out
end

return R
