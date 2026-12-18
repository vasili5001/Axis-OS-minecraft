-- axis/apps/asksis_pages.lua — реестр внутренних страниц axis:// и безопасный формат Asksis Page JSON.
-- Только декларативные блоки (белый список). Никакого исполняемого кода из страниц.
local P = {}

local function trim(s) s = tostring(s or "") return (s:gsub("^[ \t\r\n]+", ""):gsub("[ \t\r\n]+$", "")) end

local function ulen(s)
    s = tostring(s or "")
    local n = 0
    for _ in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do n = n + 1 end
    return n
end

local function usub_chars(s, maxChars)
    s = tostring(s or "")
    if maxChars <= 0 then return "" end
    local out, n = {}, 0
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        n = n + 1
        if n > maxChars then break end
        out[#out + 1] = ch
    end
    return table.concat(out)
end

-- Перенос текста по ширине (в символах UTF-8), с сохранением абзацев.
function P.wrapText(text, width)
    width = math.max(1, math.floor(tonumber(width) or 20))
    local lines = {}
    text = tostring(text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    for para in (text .. "\n"):gmatch("(.-)\n") do
        if para == "" then
            lines[#lines + 1] = ""
        else
            local cur = ""
            local curLen = 0
            local function flush()
                lines[#lines + 1] = cur
                cur, curLen = "", 0
            end
            for word in para:gmatch("[^ \t\r\n]+") do
                local wl = ulen(word)
                if curLen > 0 and curLen + 1 + wl > width then flush() end
                if wl > width then
                    -- длинное слово/URL режем посимвольно
                    if curLen > 0 then flush() end
                    local chunk = ""
                    local cl = 0
                    for ch in word:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
                        chunk = chunk .. ch; cl = cl + 1
                        if cl >= width then lines[#lines + 1] = chunk; chunk, cl = "", 0 end
                    end
                    if cl > 0 then cur, curLen = chunk, cl end
                else
                    if curLen > 0 then cur = cur .. " "; curLen = curLen + 1 end
                    cur = cur .. word; curLen = curLen + wl
                end
            end
            if curLen > 0 or para == "" then lines[#lines + 1] = cur end
        end
    end
    return lines
end

-- ===== Белый список блоков и действий =====
local BLOCK_TYPES = {
    heading = true, text = true, quote = true, code = true, list = true, link = true,
    button = true, input = true, row = true, color_swatch = true, hr = true, kv = true,
}
local ACTIONS = {
    navigate = true, play_video = true, play_audio = true, save_txt = true,
    bookmark = true, copy = true, open_app = true, game_jump = true, retry = true,
}
local INPUT_ACTIONS = {
    navigate = true, weather_city = true, youtube_code = true, tools_calc = true,
    tools_hex = true, tools_note = true, tools_json = true, radio_add = true,
    rednet_go = true, settings_backend = true, settings_city = true, wiki_q = true,
    bookmarks_q = true, history_q = true,
}
P.ACTIONS = ACTIONS
P.BLOCK_TYPES = BLOCK_TYPES

local function cleanStr(s, maxLen)
    s = tostring(s or "")
    s = s:gsub("[%z\1-\8\11\12\14-\31]", " ")
    if maxLen and #s > maxLen then s = s:sub(1, maxLen) end
    return s
end

local function normButton(b)
    if type(b) ~= "table" then return nil end
    local action = tostring(b.action or "")
    if not ACTIONS[action] then return nil end
    local label = trim(cleanStr(b.label or b.text or action, 80))
    if label == "" then label = action end
    return { type = "button", label = label, action = action, arg = cleanStr(b.arg or b.url or b.value or "", 600), style = b.style }
end

local function normLink(b)
    if type(b) ~= "table" then return nil end
    local url = trim(cleanStr(b.url or b.arg or "", 600))
    if url == "" then return nil end
    return { type = "link", label = trim(cleanStr(b.label or b.title or url, 160)), url = url, desc = cleanStr(b.desc or "", 400) }
end

local function normBlock(b)
    if type(b) ~= "table" then return nil end
    local t = tostring(b.type or b.t or "")
    if not BLOCK_TYPES[t] then return nil end
    if t == "heading" then
        local level = math.floor(tonumber(b.level) or 2)
        if level < 1 then level = 1 elseif level > 3 then level = 3 end
        local text = trim(cleanStr(b.text or "", 200))
        if text == "" then return nil end
        return { type = "heading", level = level, text = text }
    elseif t == "text" then
        local text = cleanStr(b.text or "", 8000)
        if text == "" then return nil end
        return { type = "text", text = text, muted = b.muted == true, bold = b.bold == true, color = b.color and cleanStr(b.color, 16) or nil }
    elseif t == "quote" then
        local text = cleanStr(b.text or "", 4000)
        if text == "" then return nil end
        return { type = "quote", text = text }
    elseif t == "code" then
        local text = cleanStr(b.text or "", 8000)
        if text == "" then return nil end
        return { type = "code", text = text }
    elseif t == "list" then
        local items = {}
        if type(b.items) == "table" then
            for _, it in ipairs(b.items) do
                local s = trim(cleanStr(type(it) == "table" and (it.text or it.label or "") or it, 400))
                if s ~= "" and #items < 40 then items[#items + 1] = s end
            end
        end
        if #items == 0 then return nil end
        return { type = "list", items = items, ordered = b.ordered == true }
    elseif t == "link" then
        return normLink(b)
    elseif t == "button" then
        return normButton(b)
    elseif t == "input" then
        local id = cleanStr(b.id or "", 40):gsub("[^%w_%-]", "")
        if id == "" then return nil end
        local sa = tostring(b.submitAction or "navigate")
        if not INPUT_ACTIONS[sa] then sa = "navigate" end
        return {
            type = "input", id = id, placeholder = cleanStr(b.placeholder or "", 120),
            value = cleanStr(b.value or "", 500), submitAction = sa,
        }
    elseif t == "row" then
        local items = {}
        if type(b.items) == "table" then
            for _, it in ipairs(b.items) do
                if type(it) == "table" then
                    local nb = normButton(it)
                    if not nb then nb = normLink(it) end
                    if nb and #items < 12 then items[#items + 1] = nb end
                elseif type(it) == "string" and it ~= "" and #items < 12 then
                    items[#items + 1] = { type = "button", label = cleanStr(it, 60), action = "navigate", arg = it }
                end
            end
        end
        if #items == 0 then return nil end
        return { type = "row", items = items }
    elseif t == "color_swatch" then
        local hex = trim(cleanStr(b.hex or "", 16)):gsub("^#", "")
        if #hex ~= 6 or not hex:match("^%x%x%x%x%x%x$") then return nil end
        return { type = "color_swatch", hex = "#" .. hex:upper(), label = cleanStr(b.label or "", 80) }
    elseif t == "hr" then
        return { type = "hr" }
    elseif t == "kv" then
        local items = {}
        if type(b.items) == "table" then
            for _, it in ipairs(b.items) do
                if type(it) == "table" and #items < 30 then
                    local k = cleanStr(it.k or it.key or it[1] or "", 80)
                    local v = cleanStr(it.v or it.value or it[2] or "", 800)
                    if k ~= "" then items[#items + 1] = { k = k, v = v } end
                end
            end
        end
        if #items == 0 then return nil end
        return { type = "kv", items = items }
    end
    return nil
end

-- Нормализация любой страницы (внутренней, Wikipedia, Reader, rednet) к безопасному виду.
function P.normalize(page)
    if type(page) ~= "table" then return nil end
    local out = {
        title = trim(cleanStr(page.title or "Asksis", 160)),
        url = cleanStr(page.url or "", 600),
        source = cleanStr(page.source or "axis", 20),
        blocks = {},
    }
    if out.title == "" then out.title = "Asksis" end
    if type(page.blocks) == "table" then
        for _, b in ipairs(page.blocks) do
            local nb = normBlock(b)
            if nb and #out.blocks < 120 then out.blocks[#out.blocks + 1] = nb end
        end
    end
    return out
end

-- Текстовая выжимка страницы (для Сохранить .txt и копирования).
function P.toText(page)
    if type(page) ~= "table" then return "" end
    local lines = {}
    local title = trim(page.title or "")
    if title ~= "" then lines[#lines + 1] = title; lines[#lines + 1] = string.rep("=", math.min(#title, 40)) end
    if page.url and page.url ~= "" then lines[#lines + 1] = page.url end
    lines[#lines + 1] = ""
    for _, b in ipairs(page.blocks or {}) do
        local t = b.type
        if t == "heading" then
            lines[#lines + 1] = ""
            lines[#lines + 1] = (b.level == 1 and "# " or (b.level == 2 and "## " or "### ")) .. tostring(b.text or "")
        elseif t == "text" then
            lines[#lines + 1] = tostring(b.text or ""); lines[#lines + 1] = ""
        elseif t == "quote" then
            for ln in tostring(b.text or ""):gmatch("[^\n]+") do lines[#lines + 1] = "> " .. ln end
            lines[#lines + 1] = ""
        elseif t == "code" then
            lines[#lines + 1] = "```"; lines[#lines + 1] = tostring(b.text or ""); lines[#lines + 1] = "```"
        elseif t == "list" then
            for i, it in ipairs(b.items or {}) do
                lines[#lines + 1] = (b.ordered and (tostring(i) .. ". ") or "- ") .. tostring(it)
            end
        elseif t == "link" then
            lines[#lines + 1] = "- " .. tostring(b.label or "") .. " <" .. tostring(b.url or "") .. ">"
            if b.desc and b.desc ~= "" then lines[#lines + 1] = "  " .. tostring(b.desc) end
        elseif t == "kv" then
            for _, it in ipairs(b.items or {}) do lines[#lines + 1] = tostring(it.k) .. ": " .. tostring(it.v) end
        elseif t == "quote" then
            lines[#lines + 1] = tostring(b.text or "")
        elseif t == "color_swatch" then
            lines[#lines + 1] = tostring(b.hex or "") .. " " .. tostring(b.label or "")
        elseif t == "button" then
            lines[#lines + 1] = "[" .. tostring(b.label or "") .. "]"
        end
    end
    return table.concat(lines, "\n")
end

-- ===== Конструкторы блоков =====
local function B(tbl) return tbl end
local function heading(text, level) return { type = "heading", level = level or 2, text = text } end
local function text(t, opts) opts = opts or {}; return { type = "text", text = t, muted = opts.muted, bold = opts.bold } end
local function quote(t) return { type = "quote", text = t } end
local function code(t) return { type = "code", text = t } end
local function list(items, ordered) return { type = "list", items = items, ordered = ordered } end
local function link(label, url, desc) return { type = "link", label = label, url = url, desc = desc } end
local function btn(label, action, arg) return { type = "button", label = label, action = action, arg = arg or "", style = nil } end
local function row(items) return { type = "row", items = items } end
local function kv(items) return { type = "kv", items = items } end
local function input(id, placeholder, value, submitAction)
    return { type = "input", id = id, placeholder = placeholder or "", value = value or "", submitAction = submitAction or "navigate" }
end
local function swatch(hex, label) return { type = "color_swatch", hex = hex, label = label or "" } end
local function hr() return { type = "hr" } end

local TILES = {
    { "Wiki", "axis://wiki" }, { "Player / YouTube", "axis://youtube" }, { "Store", "axis://store" },
    { "Weather", "axis://weather" }, { "Rednet Web", "axis://rednet" }, { "Tools", "axis://tools" },
    { "Radio", "axis://radio" }, { "Dino", "axis://dino" },
}
P.TILES = TILES

local function fmtNum(v, digits)
    v = tonumber(v)
    if not v then return "?" end
    if math.abs(v - math.floor(v + 0.5)) < 0.05 then return tostring(math.floor(v + 0.5)) end
    return string.format("%." .. tostring(digits or 1) .. "f", v)
end

local function urlEnc(s)
    return (tostring(s or ""):gsub("[^A-Za-z0-9%-_%.~]", function(c) return string.format("%%%02X", string.byte(c)) end))
end
P.urlEnc = urlEnc

local function wikiLink(lang, title)
    return "axis://wiki/article?lang=" .. tostring(lang or "ru") .. "&title=" .. urlEnc(tostring(title or ""):gsub("[ \t\r\n]", "_"))
end
P.wikiLink = wikiLink

local function buildHome(ctx)
    local s = ctx.settings or {}
    local blocks = {}
    blocks[#blocks + 1] = heading("Asksis", 1)
    blocks[#blocks + 1] = text("Встроенный браузер и навигатор Axis OS — поиск, Wikipedia, видео и rednet.", { muted = true })
    blocks[#blocks + 1] = input("home_search", "Поиск или адрес (Google-стиль: текст, https://, !w, !yt, !hex)", "", "navigate")
    -- Живые виджеты
    blocks[#blocks + 1] = heading("Живые виджеты", 2)
    local fact = ctx.fact
    if type(fact) == "table" and fact.title and fact.title ~= "" then
        blocks[#blocks + 1] = link("Факт дня: " .. tostring(fact.title), fact.url or wikiLink("ru", fact.title), fact.extract or "")
    elseif type(fact) == "table" and fact.error then
        blocks[#blocks + 1] = text("Факт дня: " .. tostring(fact.error), { muted = true })
    else
        blocks[#blocks + 1] = text("Факт дня: загрузка из Wikipedia...", { muted = true })
    end
    if s.city and s.city ~= "" then
        local w = ctx.weatherSummary
        if type(w) == "table" and w.temp ~= nil then
            blocks[#blocks + 1] = link("Погода — " .. s.city .. ": " .. fmtNum(w.temp) .. "°C, " .. tostring(w.desc or ""), "axis://weather", w.line or "")
        else
            blocks[#blocks + 1] = text("Погода — " .. s.city .. ": офлайн / загрузка...", { muted = true })
        end
    end
    -- Быстрые плитки
    blocks[#blocks + 1] = heading("Быстрые плитки", 2)
    local tiles = {}
    for _, t in ipairs(TILES) do tiles[#tiles + 1] = { label = t[1], action = "navigate", arg = t[2] } end
    if type(ctx.bookmarks) == "table" then
        for i, bm in ipairs(ctx.bookmarks) do
            if i > 8 then break end
            tiles[#tiles + 1] = { label = "★ " .. tostring(bm.title or bm.url), action = "navigate", arg = tostring(bm.url or "axis://home") }
        end
    end
    local chunk = {}
    for i, t in ipairs(tiles) do
        chunk[#chunk + 1] = t
        if #chunk == 4 or i == #tiles then blocks[#blocks + 1] = row(chunk); chunk = {} end
    end
    if type(ctx.netStatus) == "string" and ctx.netStatus ~= "" then
        blocks[#blocks + 1] = text("Сеть: " .. ctx.netStatus, { muted = true })
    end
    return {
        title = "Asksis — Home", url = "axis://home", source = "axis", blocks = blocks,
    }
end

local function buildWikiHome(ctx, route)
    local s = ctx.settings or {}
    local lang = (route and route.lang == "en" and "en") or (route and route.lang == "ru" and "ru") or s.wikiLang or "ru"
    local blocks = {}
    blocks[#blocks + 1] = heading("Wikipedia — " .. (lang == "en" and "English" or "Русская"), 1)
    blocks[#blocks + 1] = text("Поиск статей напрямую через официальный MediaWiki API (работает без сервера).", { muted = true })
    blocks[#blocks + 1] = input("wiki_q", lang == "en" and "Search Wikipedia (EN)..." or "Поиск в Wikipedia (RU)...", "", "wiki_q")
    blocks[#blocks + 1] = row({
        btn("Случайный факт", "navigate", "axis://wiki?random=1&lang=" .. lang),
        btn(lang == "ru" and "EN" or "RU", "navigate", "axis://wiki?lang=" .. (lang == "ru" and "en" or "ru")),
        btn("Факт дня", "navigate", "axis://wiki?fact=1&lang=" .. lang),
    })
    local fact = ctx.fact
    if type(fact) == "table" and fact.title and fact.title ~= "" then
        blocks[#blocks + 1] = heading("Факт дня", 2)
        blocks[#blocks + 1] = link(fact.title, fact.url or wikiLink(lang, fact.title), fact.extract or "")
    elseif type(fact) == "table" and fact.error then
        blocks[#blocks + 1] = text("Факт дня недоступен: " .. tostring(fact.error), { muted = true })
    end
    blocks[#blocks + 1] = heading("Популярные темы", 2)
    local topics = { "Minecraft", "Lua", "Дизайн", "Космос", "История" }
    local links = {}
    for _, t in ipairs(topics) do
        links[#links + 1] = link(t, "axis://wiki/search?q=" .. t .. "&lang=" .. lang, "Статьи по теме «" .. t .. "»")
    end
    for _, l in ipairs(links) do blocks[#blocks + 1] = l end
    return { title = "Wikipedia", url = "axis://wiki", source = "wiki", blocks = blocks }
end

local function buildWikiSearch(route, ctx)
    local lang = route.lang or "ru"
    local q = tostring(route.query or "")
    local blocks = {}
    blocks[#blocks + 1] = heading("Wikipedia: " .. q, 1)
    blocks[#blocks + 1] = row({
        btn("RU", "navigate", "axis://wiki/search?q=" .. q .. "&lang=ru"),
        btn("EN", "navigate", "axis://wiki/search?q=" .. q .. "&lang=en"),
        btn("На главную Wiki", "navigate", "axis://wiki"),
    })
    local st = ctx.wikiSearch
    if type(st) ~= "table" or st.status == "loading" then
        blocks[#blocks + 1] = text("Поиск в Wikipedia (" .. lang .. ")...", { muted = true })
    elseif st.status == "error" then
        local emsg = tostring(st.error or "unknown")
        blocks[#blocks + 1] = text("Ошибка Wikipedia: " .. emsg, { muted = true })
        blocks[#blocks + 1] = row({
            btn("Повторить", "retry", "wiki:" .. lang .. ":" .. q),
            btn("Dino Run", "navigate", "axis://dino"),
            btn("Rednet", "navigate", "axis://rednet"),
            btn("Tools", "navigate", "axis://tools"),
            btn("Store", "navigate", "axis://store"),
            btn("Справка", "navigate", "axis://help"),
        })
    else
        local res = st.results or {}
        if #res == 0 then
            blocks[#blocks + 1] = text("Ничего не найдено. Попробуйте другой запрос.", { muted = true })
        else
            for _, it in ipairs(res) do
                blocks[#blocks + 1] = link(tostring(it.title or ""), wikiLink(lang, it.title or ""), it.desc or "")
            end
        end
    end
    return { title = "Wiki: " .. q, url = route.url or ("axis://wiki/search?q=" .. q), source = "wiki", blocks = blocks }
end

local function buildWikiArticle(route, ctx)
    local lang = route.lang or "ru"
    local title = tostring(route.title or "")
    local st = ctx.wikiArticle
    local blocks = {}
    if type(st) ~= "table" or st.status == "loading" then
        blocks[#blocks + 1] = heading("Wikipedia: " .. title, 1)
        blocks[#blocks + 1] = text("Загрузка статьи...", { muted = true })
        return { title = title, url = route.url or wikiLink(lang, title), source = "wiki", blocks = blocks }
    elseif st.status == "error" then
        blocks[#blocks + 1] = heading("Wikipedia: " .. title, 1)
        blocks[#blocks + 1] = text("Не удалось загрузить статью: " .. tostring(st.error or "unknown"), { muted = true })
        blocks[#blocks + 1] = row({
            btn("Повторить", "retry", "wiki:" .. lang .. ":" .. title),
            btn("Поиск в Wiki", "navigate", "axis://wiki/search?q=" .. title .. "&lang=" .. lang),
        })
        return { title = title, url = route.url or wikiLink(lang, title), source = "wiki", blocks = blocks }
    end
    blocks[#blocks + 1] = heading(st.title or title, 1)
    if st.description and st.description ~= "" then blocks[#blocks + 1] = text(st.description, { muted = true }) end
    local pages = { st }
    if type(st.sections) == "table" and #st.sections > 0 then
        for _, sec in ipairs(st.sections) do
            blocks[#blocks + 1] = heading(tostring(sec.title or ""), 2)
            blocks[#blocks + 1] = text(tostring(sec.text or ""))
        end
    else
        local extract = tostring(st.extract or "")
        local paras = {}
        for para in (extract .. "\n"):gmatch("(.-)\n") do
            local p = trim(para)
            if p ~= "" then paras[#paras + 1] = p end
        end
        if #paras == 0 then
            blocks[#blocks + 1] = text(st.description or "Нет текста статьи.", { muted = true })
        else
            for _, p in ipairs(paras) do blocks[#blocks + 1] = text(p) end
        end
    end
    local extUrl = tostring(st.url or "")
    if extUrl == "" and st.title then extUrl = "https://" .. lang .. ".wikipedia.org/wiki/" .. tostring(st.title):gsub("[ \t\r\n]", "_") end
    local buttons = {}
    buttons[#buttons + 1] = btn("★ В закладки", "bookmark", "wiki:" .. lang .. ":" .. tostring(st.title or title) .. "|" .. extUrl)
    buttons[#buttons + 1] = btn("Сохранить .txt", "save_txt", "wiki:" .. lang .. ":" .. tostring(st.title or title))
    buttons[#buttons + 1] = btn("Случайный факт", "navigate", "axis://wiki?random=1&lang=" .. lang)
    blocks[#blocks + 1] = hr()
    blocks[#blocks + 1] = row(buttons)
    if ctx.backend and ctx.backend ~= "" and extUrl ~= "" then
        blocks[#blocks + 1] = row({ btn("Полная статья (Reader)", "navigate", extUrl) })
    end
    return { title = st.title or title, url = route.url or wikiLink(lang, title), source = "wiki", blocks = blocks }
end

local function buttonRetry(label, arg)
    return btn(label or "Повторить", "retry", arg or "")
end

local function buildYoutubeHub(ctx)
    local s = ctx.settings or {}
    local mode = s.ytMode or "video"
    local blocks = {}
    blocks[#blocks + 1] = heading("YouTube / Видео", 1)
    blocks[#blocks + 1] = text("Вставь ссылку YouTube, 11-символьный ID или короткий код загруженного видео (напр. K7M2).", { muted = true })
    blocks[#blocks + 1] = input("yt_input", "https://youtu.be/... или K7M2", "", "youtube_code")
    blocks[#blocks + 1] = row({
        btn(mode == "video" and "● Видео" or "Видео", "navigate", "axis://youtube?mode=video"),
        btn(mode == "audio" and "● Только звук" or "Только звук", "navigate", "axis://youtube?mode=audio"),
        btn("Открыть Player", "open_app", "player"),
    })
    local backend = ctx.backend or ""
    if backend == "" then
        blocks[#blocks + 1] = text("Бэкенд не настроен (axis://settings → BACKEND_URL). YouTube-поток и загрузка кодов требуют tools/asksis_server.", { muted = true })
    end
    -- последние ролики из истории
    local recent = {}
    if type(ctx.history) == "table" then
        for _, h in ipairs(ctx.history) do
            if tostring(h.url or ""):find("asksis://player/", 1, true) or tostring(h.url or ""):find("axis://youtube", 1, true) then
                recent[#recent + 1] = link(tostring(h.title or h.url), tostring(h.url), "Недавно")
                if #recent >= 5 then break end
            end
        end
    end
    if #recent > 0 then
        blocks[#blocks + 1] = heading("Недавние ролики", 2)
        for _, r in ipairs(recent) do blocks[#blocks + 1] = r end
    end
    -- каталог с бэкенда
    if type(ctx.catalog) == "table" and #ctx.catalog > 0 then
        blocks[#blocks + 1] = heading("Каталог демо-роликов", 2)
        for _, it in ipairs(ctx.catalog) do
            local id = tostring(it.id or it.code or "")
            if id ~= "" then
                blocks[#blocks + 1] = link(tostring(it.title or it.name or id), "asksis://player/" .. id, tostring(it.desc or it.description or ""))
            end
        end
    end
    blocks[#blocks + 1] = heading("Как загрузить своё видео", 2)
    blocks[#blocks + 1] = text("1) Открой сайт бэкенда в браузере ПК (без .bat): перетащи .mp4/.webm/.gif.\n2) Получи 4-значный код (напр. K7M2).\n3) Введи code:K7M2 в омнибоксе или этот код в поле выше.\n4) Видео играет потоком — на диск CC ничего не сохраняется.")
    if backend ~= "" then
        blocks[#blocks + 1] = link("Открыть страницу загрузки на сервере", backend, "Внешний сайт (откроется в Reader или на ПК)")
    end
    return { title = "YouTube", url = "axis://youtube", source = "axis", blocks = blocks }
end

local function buildVideoPage(route, ctx)
    local id = tostring(route.videoId or route.code or "")
    local isCode = (route.kind == "code")
    local st = ctx.video
    local blocks = {}
    local url = isCode and ("asksis://code/" .. id) or ("asksis://player/" .. id)
    if type(st) ~= "table" or st.status == "loading" then
        blocks[#blocks + 1] = heading(isCode and ("Видео по коду " .. id) or ("Видео " .. id), 1)
        blocks[#blocks + 1] = text(ctx.backend == "" and "Бэкенд не настроен: укажите BACKEND_URL в настройках." or "Загрузка информации о видео с бэкенда...", { muted = true })
        blocks[#blocks + 1] = row({ btn("Открыть Player", "open_app", "player"), btn("Настройки", "navigate", "axis://settings") })
        return { title = "Video " .. id, url = url, source = "axis", blocks = blocks }
    elseif st.status == "error" then
        blocks[#blocks + 1] = heading(isCode and ("Код " .. id) or ("Видео " .. id), 1)
        blocks[#blocks + 1] = text(tostring(st.error or "Видео недоступно"), { bold = true })
        if st.hint and st.hint ~= "" then blocks[#blocks + 1] = text(st.hint, { muted = true }) end
        if st.code then blocks[#blocks + 1] = text("Код ответа: " .. tostring(st.code), { muted = true }) end
        blocks[#blocks + 1] = input(isCode and "yt_code_retry" or "yt_code_input", "Короткий код (K7M2) или code:K7M2", "", "youtube_code")
        blocks[#blocks + 1] = row({
            btn("Повторить", "retry", (isCode and "code:" or "video:") .. id),
            btn("Открыть /media в Player", "open_app", "player"),
            btn("Настройки", "navigate", "axis://settings"),
        })
        return { title = "Video " .. id, url = url, source = "axis", blocks = blocks }
    end
    local info = st.info or {}
    blocks[#blocks + 1] = heading(tostring(info.title or id), 1)
    if info.channel and info.channel ~= "" then blocks[#blocks + 1] = text("Канал: " .. tostring(info.channel), { muted = true }) end
    local dur = tonumber(info.duration)
    local durStr = dur and (tostring(math.floor(dur / 60)) .. ":" .. string.format("%02d", math.floor(dur % 60))) or "?"
    local modeName = ctx.mode == "pocket" and "Pocket" or (ctx.mode == "term" and "Term" or "GPU")
    blocks[#blocks + 1] = kv({
        { k = "Канал", v = tostring(info.channel or "—") },
        { k = "Длительность", v = durStr },
        { k = "Режим экрана", v = modeName .. " (" .. tostring(ctx.videoW or "?") .. "x" .. tostring(ctx.videoH or "?") .. ")" },
        { k = "ID", v = id },
    })
    local arg = isCode and ("code:" .. id) or id
    blocks[#blocks + 1] = row({
        btn("▶ Смотреть", "play_video", arg),
        btn("♪ Только звук", "play_audio", arg),
        btn("Открыть в Player", "open_app", "player"),
    })
    blocks[#blocks + 1] = row({
        btn("Копировать ссылку", "copy", isCode and ("code:" .. id) or ("https://youtu.be/" .. id)),
        btn("★ Сохранить в закладки", "bookmark", "video:" .. id .. "|" .. url),
    })
    local media = ctx.media
    if type(media) == "table" and media.status and media.status ~= "stopped" and media.status ~= "idle" then
        blocks[#blocks + 1] = text("Поток: " .. tostring(media.status) .. (media.title and (" — " .. tostring(media.title)) or ""), { muted = true })
    end
    return { title = tostring(info.title or ("Video " .. id)), url = url, source = "axis", blocks = blocks }
end

local function buildWeather(ctx, route)
    local s = ctx.settings or {}
    local city = (route and route.query) or s.city or ""
    local blocks = {}
    blocks[#blocks + 1] = heading("Погода", 1)
    blocks[#blocks + 1] = input("weather_city", "Город (например, Moscow)", city, "weather_city")
    local w = ctx.weather
    if city == "" then
        blocks[#blocks + 1] = text("Укажите город выше и нажмите Enter — прогноз загрузится с Open-Meteo (бесплатно, без ключа).", { muted = true })
    elseif type(w) ~= "table" or w.status == "loading" then
        blocks[#blocks + 1] = text("Загрузка погоды для «" .. city .. "»...", { muted = true })
    elseif w.status == "error" then
        blocks[#blocks + 1] = text("Не удалось получить погоду: " .. tostring(w.error or "ошибка сети"), { muted = true })
        blocks[#blocks + 1] = row({ btn("Повторить", "retry", "weather"), btn("Настройки", "navigate", "axis://settings") })
    else
        blocks[#blocks + 1] = heading(tostring(w.city or city), 2)
        blocks[#blocks + 1] = text(tostring(w.icon or "[*]") .. "  " .. fmtNum(w.temp) .. "°C — " .. tostring(w.desc or ""), { bold = true })
        blocks[#blocks + 1] = kv({
            { k = "Ощущается", v = fmtNum(w.feels) .. "°C" },
            { k = "Ветер", v = fmtNum(w.wind) .. " км/ч" },
            { k = "Влажность", v = fmtNum(w.humidity, 0) .. "%" },
            { k = "Источник", v = "Open-Meteo" },
        })
        if type(w.days) == "table" and #w.days > 0 then
            blocks[#blocks + 1] = heading("Прогноз на 3 дня", 2)
            local items = {}
            for i = 1, math.min(3, #w.days) do
                local d = w.days[i]
                items[#items + 1] = tostring(d.date or ("День " .. i)) .. ": " .. fmtNum(d.min) .. "…" .. fmtNum(d.max) .. "°C, " .. tostring(d.desc or "")
            end
            blocks[#blocks + 1] = list(items)
        end
        blocks[#blocks + 1] = row({ btn("Обновить", "retry", "weather"), btn("На главную", "navigate", "axis://home") })
    end
    return { title = "Погода" .. (city ~= "" and (" — " .. city) or ""), url = "axis://weather", source = "axis", blocks = blocks }
end

local function buildRadio(ctx)
    local s = ctx.settings or {}
    local media = ctx.media or {}
    local blocks = {}
    blocks[#blocks + 1] = heading("Радио и фоновое аудио", 1)
    blocks[#blocks + 1] = text("Потоки .dfpwm и локальные файлы /media играют в фоне через speaker, пока вы листаете другие страницы.", { muted = true })
    local status = tostring(media.status or "stopped")
    local cur = media.title or media.url or "—"
    blocks[#blocks + 1] = kv({
        { k = "Статус", v = status .. (media.paused and " (пауза)" or "") },
        { k = "Сейчас", v = tostring(cur) },
        { k = "Громкость", v = tostring(media.volume or 70) .. "%" },
    })
    blocks[#blocks + 1] = row({
        btn("▶ Играть", "play_audio", media.lastUrl or (s.radio and s.radio[1] and s.radio[1].url) or ""),
        btn("■ Стоп", "play_audio", ""),
        btn("Открыть Player", "open_app", "player"),
    })
    blocks[#blocks + 1] = input("radio_add", "URL .dfpwm потока", "", "radio_add")
    local items = {}
    for _, st in ipairs(s.radio or {}) do
        local u = tostring(st.url or "")
        if u ~= "" then items[#items + 1] = link("▶ " .. tostring(st.name or u), "play_audio://" .. u, "Поток .dfpwm") end
    end
    for _, f in ipairs(ctx.localAudio or {}) do
        items[#items + 1] = link("♪ " .. tostring(f), "play_audio://" .. tostring(f), "Локальный файл /media")
    end
    blocks[#blocks + 1] = heading("Станции", 2)
    if #items == 0 then
        blocks[#blocks + 1] = text("Список пуст. Добавьте .dfpwm URL выше или положите файлы в /media.", { muted = true })
    else
        for _, it in ipairs(items) do blocks[#blocks + 1] = it end
    end
    return { title = "Радио", url = "axis://radio", source = "axis", blocks = blocks }
end

local function buildStore(ctx)
    local blocks = {}
    blocks[#blocks + 1] = heading("Store", 1)
    blocks[#blocks + 1] = text("Локальный каталог store/ и демо-приложения (безопасно, без выполнения кода из сети).", { muted = true })
    local apps = ctx.storeApps or {}
    if #apps == 0 then
        blocks[#blocks + 1] = text("Каталог store/catalog.json не найден или пуст.", { muted = true })
    else
        for _, a in ipairs(apps) do
            blocks[#blocks + 1] = link("▶ " .. tostring(a.name or a.id), "open_app:" .. tostring(a.id), tostring(a.desc or ""))
        end
    end
    if type(ctx.storeCatalog) == "table" and #ctx.storeCatalog > 0 then
        blocks[#blocks + 1] = heading("Удалённый каталог (бэкенд)", 2)
        for _, a in ipairs(ctx.storeCatalog) do
            blocks[#blocks + 1] = link(tostring(a.title or a.name or a.id or "?"), tostring(a.url or "axis://store"), tostring(a.desc or ""))
        end
    end
    blocks[#blocks + 1] = row({ btn("Открыть приложение Store", "open_app", "store"), btn("На главную", "navigate", "axis://home") })
    return { title = "Store", url = "axis://store", source = "axis", blocks = blocks }
end

local function buildRednet(ctx)
    local blocks = {}
    blocks[#blocks + 1] = heading("Rednet Web — внутриигровой интернет", 1)
    blocks[#blocks + 1] = text("Протокол asksis_web: запрос { op = \"get\", path = \"/\" } → ответ Asksis Page JSON (до 16 KB, таймаут 2 с).", { muted = true })
    if not ctx.modem then
        blocks[#blocks + 1] = text("Modem not found — подключите модем (Ender/Wireless) к компьютеру, чтобы открывать rednet:// сайты.", { bold = true })
    else
        blocks[#blocks + 1] = text("Модем найден. Доступные хосты в сети:", { muted = true })
        blocks[#blocks + 1] = input("rednet_addr", "rednet://12/shop или 12", "", "rednet_go")
        blocks[#blocks + 1] = row({ btn("Сканировать хосты", "retry", "rednet_scan"), btn("Пример сайта", "copy", "tools/rednet_site_example.lua") })
        local scan = ctx.rednetScan
        if type(scan) == "table" and #scan > 0 then
            for _, h in ipairs(scan) do
                blocks[#blocks + 1] = link("#" .. tostring(h.id) .. " — " .. tostring(h.name or "rednet site"), "rednet://" .. tostring(h.id) .. "/", tostring(h.desc or ""))
            end
        elseif type(scan) == "table" then
            blocks[#blocks + 1] = text("Хосты пока не найдены. Запустите tools/rednet_site_example.lua на соседнем компьютере.", { muted = true })
        else
            blocks[#blocks + 1] = text("Сканирование ещё не выполнялось.", { muted = true })
        end
    end
    blocks[#blocks + 1] = heading("Как поднять свой сайт", 2)
    blocks[#blocks + 1] = text("Скопируйте tools/rednet_site_example.lua на компьютер с модемом и запустите его. Он отвечает на asksis_web и отдаёт страницу-визитку.")
    return { title = "Rednet Web", url = "axis://rednet", source = "axis", blocks = blocks }
end

local function buildTools(ctx)
    local blocks = {}
    blocks[#blocks + 1] = heading("Инструменты Asksis", 1)
    blocks[#blocks + 1] = text("100% офлайн: безопасный калькулятор, HEX↔RGB, заметки и просмотр JSON.", { muted = true })
    local tools = ctx.tools or {}
    blocks[#blocks + 1] = heading("Калькулятор", 2)
    blocks[#blocks + 1] = input("tools_calc", "Например: (12+8)*3 или sqrt(16)+abs(-3)", tools.calcExpr or "", "tools_calc")
    if tools.calcResult ~= nil then blocks[#blocks + 1] = kv({ { k = "Результат", v = tostring(tools.calcResult) } }) end
    if tools.calcError then blocks[#blocks + 1] = text("Ошибка: " .. tostring(tools.calcError), { muted = true }) end
    blocks[#blocks + 1] = heading("Цвет HEX ↔ RGB", 2)
    blocks[#blocks + 1] = input("tools_hex", "#ff5000", tools.hexValue or "", "tools_hex")
    if tools.hexInfo then
        local h = tools.hexInfo
        blocks[#blocks + 1] = swatch(h.hex, h.hex)
        blocks[#blocks + 1] = kv({
            { k = "RGB", v = tostring(h.r) .. ", " .. tostring(h.g) .. ", " .. tostring(h.b) },
            { k = "HSL", v = tostring(h.h) .. "°, " .. tostring(h.s) .. "%, " .. tostring(h.l) .. "%" },
            { k = "Текст", v = h.textColor .. " (контраст " .. string.format("%.1f", h.contrast) .. ":1)" },
        })
        blocks[#blocks + 1] = row({ btn("Копировать HEX", "copy", h.hex), btn("Открыть в PhotoCraft", "open_app", "photocraft") })
    elseif tools.hexError then
        blocks[#blocks + 1] = text("Ошибка: " .. tostring(tools.hexError), { muted = true })
    end
    blocks[#blocks + 1] = heading("Мини-заметки / буфер", 2)
    blocks[#blocks + 1] = input("tools_note", "Текст заметки...", tools.note or "", "tools_note")
    if tools.note and tools.note ~= "" then
        blocks[#blocks + 1] = text(tools.note)
        blocks[#blocks + 1] = row({
            btn("Копировать", "copy", tools.note),
            btn("Сохранить .txt", "save_txt", "tools_note:" .. tools.note),
        })
    end
    blocks[#blocks + 1] = heading("JSON viewer", 2)
    blocks[#blocks + 1] = input("tools_json", "Вставьте JSON для форматирования", "", "tools_json")
    if tools.jsonText then blocks[#blocks + 1] = code(tools.jsonText) end
    if tools.jsonError then blocks[#blocks + 1] = text("JSON ошибка: " .. tostring(tools.jsonError), { muted = true }) end
    return { title = "Tools", url = "axis://tools", source = "axis", blocks = blocks }
end

local function buildBookmarks(ctx, route)
    local blocks = {}
    blocks[#blocks + 1] = heading("Закладки", 1)
    local q = trim((route and route.params and route.params.q) or "")
    blocks[#blocks + 1] = input("bookmarks_q", "Поиск по закладкам...", q, "bookmarks_q")
    blocks[#blocks + 1] = row({
        btn("Добавить текущую", "bookmark", "ask"),
        btn("Очистить все", "navigate", "axis://bookmarks?clear=1"),
        btn("На главную", "navigate", "axis://home"),
    })
    local entries = ctx.bookmarks or {}
    local shown = 0
    for i, bm in ipairs(entries) do
        local title = tostring(bm.title or bm.url or "?")
        local url = tostring(bm.url or "")
        if q == "" or title:lower():find(q:lower(), 1, true) or url:lower():find(q:lower(), 1, true) then
            shown = shown + 1
            blocks[#blocks + 1] = link("★ " .. title, url, url)
            blocks[#blocks + 1] = row({
                btn("Открыть", "navigate", url),
                btn("Удалить", "navigate", "axis://bookmarks?del=" .. tostring(i)),
            })
        end
    end
    if shown == 0 then blocks[#blocks + 1] = text(q ~= "" and "Ничего не найдено." or "Закладок пока нет — нажмите ★ в панели браузера.", { muted = true }) end
    return { title = "Закладки", url = "axis://bookmarks", source = "axis", blocks = blocks }
end

local function buildHistory(ctx, route)
    local blocks = {}
    blocks[#blocks + 1] = heading("История", 1)
    local q = trim((route and route.params and route.params.q) or "")
    blocks[#blocks + 1] = input("history_q", "Поиск по истории...", q, "history_q")
    blocks[#blocks + 1] = row({
        btn("Очистить историю", "navigate", "axis://history?clear=1"),
        btn("На главную", "navigate", "axis://home"),
    })
    local entries = ctx.history or {}
    local shown = 0
    for i, h in ipairs(entries) do
        local title = tostring(h.title or h.url or "?")
        local url = tostring(h.url or "")
        if q == "" or title:lower():find(q:lower(), 1, true) or url:lower():find(q:lower(), 1, true) then
            shown = shown + 1
            blocks[#blocks + 1] = link(title, url)
            blocks[#blocks + 1] = row({
                btn("Открыть", "navigate", url),
                btn("Удалить", "navigate", "axis://history?del=" .. tostring(i)),
            })
        end
        if shown >= 30 then break end
    end
    if shown == 0 then blocks[#blocks + 1] = text(q ~= "" and "Ничего не найдено." or "История пуста.", { muted = true }) end
    return { title = "История", url = "axis://history", source = "axis", blocks = blocks }
end

local function buildSettings(ctx, route)
    local s = ctx.settings or {}
    local blocks = {}
    blocks[#blocks + 1] = heading("Настройки Asksis", 1)
    blocks[#blocks + 1] = text("BACKEND_URL — настраиваемый адрес вашего сервера tools/asksis_server (например, https://vasili5000.art/asksis). Пусто = только прямые Wiki/погода/rednet.", { muted = true })
    blocks[#blocks + 1] = input("set_backend", "BACKEND_URL (https://ваш-сервер)", s.backend or "", "settings_backend")
    blocks[#blocks + 1] = input("set_city", "Город для погоды (например, Moscow)", s.city or "", "settings_city")
    blocks[#blocks + 1] = heading("Режимы", 2)
    blocks[#blocks + 1] = kv({
        { k = "Язык Wiki", v = s.wikiLang or "ru" },
        { k = "YouTube по умолчанию", v = s.ytMode or "video" },
        { k = "Reader", v = s.readerMode or "compact" },
    })
    blocks[#blocks + 1] = row({
        btn(((s.wikiLang or "ru") == "ru" and "● RU" or "RU"), "navigate", "axis://settings?lang=ru"),
        btn(((s.wikiLang or "ru") == "en" and "● EN" or "EN"), "navigate", "axis://settings?lang=en"),
        btn(((s.ytMode or "video") == "video" and "● Video" or "Video"), "navigate", "axis://settings?ytmode=video"),
        btn(((s.ytMode or "video") == "audio" and "● Audio" or "Audio"), "navigate", "axis://settings?ytmode=audio"),
    })
    blocks[#blocks + 1] = row({
        btn((s.readerMode == "compact" and "● Compact" or "Compact"), "navigate", "axis://settings?reader=compact"),
        btn((s.readerMode == "normal" and "● Normal" or "Normal"), "navigate", "axis://settings?reader=normal"),
    })
    local st = ctx.stats or {}
    local usedKb = (tonumber(st.used) or 0) / 1024
    blocks[#blocks + 1] = heading("Память", 2)
    blocks[#blocks + 1] = kv({
        { k = "Занято Asksis", v = string.format("%.1f KB / 48 KB", usedKb) },
        { k = "Свободно на диске /", v = st.free and string.format("%.1f KB", st.free / 1024) or "?" },
    })
    blocks[#blocks + 1] = row({
        btn("Очистить кэш", "navigate", "axis://settings?clear=cache"),
        btn("Очистить историю", "navigate", "axis://settings?clear=history"),
        btn("Сбросить настройки", "navigate", "axis://settings?reset=1"),
    })
    if ctx.statusMsg and ctx.statusMsg ~= "" then blocks[#blocks + 1] = text(tostring(ctx.statusMsg), { muted = true }) end
    return { title = "Настройки Asksis", url = "axis://settings", source = "axis", blocks = blocks }
end

local function buildHelp(ctx)
    local blocks = {
        heading("Asksis — справка", 1),
        text("Омнибокс понимает адреса, поисковые запросы и быстрые команды. Всё работает без сервера, кроме Reader/YouTube-потока/веб-поиска (для них нужен BACKEND_URL)."),
        heading("Быстрые команды", 2),
        kv({
            { k = "!w запрос", v = "поиск в русской Wikipedia" },
            { k = "!we запрос", v = "поиск в английской Wikipedia" },
            { k = "!yt ссылка/ID", v = "открыть YouTube-ролик (видео/аудио)" },
            { k = "!p запрос", v = "веб-поиск через бэкенд" },
            { k = "!c выражение", v = "безопасный калькулятор: (12+8)*3 → 60" },
            { k = "!hex #ff5000", v = "карточка цвета: RGB/HSL/контраст" },
            { k = "!rn 12/shop", v = "открыть rednet://12/shop" },
            { k = "code:K7M2", v = "загруженное видео с бэкенда" },
        }),
        heading("Адреса", 2),
        list({
            "axis://home — стартовая, плитки и виджеты",
            "axis://wiki — Wikipedia (поиск, случайный факт, факт дня)",
            "axis://youtube — хаб видео и кодов",
            "axis://weather — погода (Open-Meteo)",
            "axis://radio — фоновое радио .dfpwm",
            "axis://store — локальный каталог store/",
            "axis://rednet — внутриигровой rednet-интернет",
            "axis://tools — калькулятор, HEX, заметки, JSON",
            "axis://bookmarks, axis://history, axis://settings",
            "axis://dino — офлайн-игра (Space / клик — прыжок)",
            "rednet://12/path — сайт на соседнем компьютере",
            "axis://example.com — внешний сайт (как https://example.com)",
        }),
        heading("Горячие клавиши", 2),
        list({
            "Ctrl+L — фокус в омнибокс; Ctrl+R / F5 — обновить",
            "Enter — открыть / подтвердить; Esc — отмена/закрыть меню",
            "↑/↓, PgUp/PgDn, колесо мыши — прокрутка",
            "Space / клик — прыжок в Dino Run",
        }),
        row({ btn("Wiki", "navigate", "axis://wiki"), btn("YouTube", "navigate", "axis://youtube"), btn("Dino", "navigate", "axis://dino") }),
    }
    return { title = "Справка Asksis", url = "axis://help", source = "axis", blocks = blocks }
end

local function buildDino(ctx)
    local d = ctx.dino or {}
    local blocks = {
        heading("Dino Run — офлайн-игра", 1),
        text("Space или клик по экрану — прыжок. Игра работает без интернета, физика по os.epoch(\"utc\").", { muted = true }),
        kv({
            { k = "Счёт", v = tostring(d.score or 0) },
            { k = "Рекорд", v = tostring(d.best or 0) },
            { k = "Статус", v = d.dead and "Игра окончена — нажмите «Заново»" or "Бежим!" },
        }),
        row({ btn("Прыжок", "game_jump", "jump"), btn("Заново", "navigate", "axis://dino?reset=1"), btn("На главную", "navigate", "axis://home") }),
    }
    return { title = "Dino Run", url = "axis://dino", source = "axis", blocks = blocks }
end

local function buildCalc(route, ctx)
    local blocks = {
        heading("Калькулятор", 1),
        kv({
            { k = "Выражение", v = tostring(route.expr or "") },
            { k = "Результат", v = route.result ~= nil and tostring(route.result) or ("Ошибка: " .. tostring(route.error or "?")) },
        }),
        text("Поддерживается: числа, + - * / ^ % ( ), sqrt, abs, floor, ceil, sin, cos. Без динамического кода.", { muted = true }),
        row({ btn("Открыть Tools", "navigate", "axis://tools"), btn("На главную", "navigate", "axis://home") }),
    }
    return { title = "Калькулятор: " .. tostring(route.expr or ""), url = route.url or "asksis://calc", source = "axis", blocks = blocks }
end

local function buildHex(route, ctx)
    local blocks = {}
    if route.error then
        blocks[#blocks + 1] = heading("Цвет", 1)
        blocks[#blocks + 1] = text("Ошибка: " .. tostring(route.error) .. ". Пример: !hex #ff5000", { muted = true })
        blocks[#blocks + 1] = row({ btn("Tools", "navigate", "axis://tools"), btn("На главную", "navigate", "axis://home") })
    else
        blocks[#blocks + 1] = heading("Цвет " .. tostring(route.hex), 1)
        blocks[#blocks + 1] = swatch(route.hex, route.hex)
        blocks[#blocks + 1] = kv({
            { k = "HEX", v = tostring(route.hex) },
            { k = "RGB", v = tostring(route.r) .. ", " .. tostring(route.g) .. ", " .. tostring(route.b) },
            { k = "HSL", v = tostring(route.h) .. "°, " .. tostring(route.s) .. "%, " .. tostring(route.l) .. "%" },
            { k = "Контрастный текст", v = tostring(route.textColor) .. string.format(" (%.1f:1)", tonumber(route.contrast) or 0) },
        })
        blocks[#blocks + 1] = row({
            btn("Копировать HEX", "copy", route.hex),
            btn("Открыть в PhotoCraft", "open_app", "photocraft"),
            btn("В Tools", "navigate", "axis://tools"),
        })
    end
    return { title = "Цвет " .. tostring(route.hex or "?"), url = route.url or "asksis://hex", source = "axis", blocks = blocks }
end

local function buildMediaPage(route, ctx)
    local blocks = {
        heading("Потоковое медиа", 1),
        kv({
            { k = "Ссылка", v = tostring(route.url or "") },
            { k = "Формат", v = "." .. tostring(route.subtype or "?") },
            { k = "Режим", v = ctx.mode or "gpu" },
        }),
        text("Можно проиграть потоком (без сохранения на диск CC) или открыть локально в Axis Player.", { muted = true }),
        row({
            btn("▶ Смотреть (видео)", "play_video", route.url),
            btn("♪ Только звук", "play_audio", route.url),
            btn("Открыть в Player", "open_app", "player"),
            btn("На главную", "navigate", "axis://home"),
        }),
    }
    return { title = "Медиа " .. tostring(route.subtype or ""), url = route.url or "", source = "axis", blocks = blocks }
end

local function buildSearchPage(route, ctx)
    local q = tostring(route.query or "")
    local blocks = {}
    blocks[#blocks + 1] = heading("Поиск: " .. q, 1)
    blocks[#blocks + 1] = row({
        btn("Wikipedia RU", "navigate", "axis://wiki/search?q=" .. q .. "&lang=ru"),
        btn("Wikipedia EN", "navigate", "axis://wiki/search?q=" .. q .. "&lang=en"),
        btn("Веб-поиск (бэкенд)", "retry", "web:" .. q),
    })
    -- внутренние совпадения (мгновенно)
    local internal = ctx.internalMatches or {}
    if #internal > 0 then
        blocks[#blocks + 1] = heading("Axis OS и закладки", 2)
        for _, it in ipairs(internal) do blocks[#blocks + 1] = link(tostring(it.title or it.url), tostring(it.url), tostring(it.desc or "внутренняя страница")) end
    end
    -- Wikipedia (параллельно)
    blocks[#blocks + 1] = heading("Wikipedia", 2)
    local ws = ctx.searchWiki
    if type(ws) ~= "table" or ws.status == "loading" then
        blocks[#blocks + 1] = text("Поиск в Wikipedia...", { muted = true })
    elseif ws.status == "error" then
        blocks[#blocks + 1] = text("Wikipedia недоступна: " .. tostring(ws.error or "?"), { muted = true })
    else
        local res = ws.results or {}
        if #res == 0 then blocks[#blocks + 1] = text("В Wikipedia ничего не найдено.", { muted = true })
        else
            for _, it in ipairs(res) do
                local lang = ws.lang or "ru"
                blocks[#blocks + 1] = link(tostring(it.title or ""), wikiLink(lang, it.title or ""), it.desc or "")
            end
        end
    end
    -- веб-поиск бэкенда
    blocks[#blocks + 1] = heading("Веб-поиск", 2)
    local backend = ctx.backend or ""
    local web = ctx.searchWeb
    if backend == "" then
        blocks[#blocks + 1] = text("Бэкенд не настроен — доступен поиск по Wikipedia и внутренним страницам. Укажите BACKEND_URL в настройках для !p.", { muted = true })
    elseif type(web) ~= "table" or web.status == "loading" then
        blocks[#blocks + 1] = text("Веб-поиск через бэкенд...", { muted = true })
    elseif web.status == "error" then
        blocks[#blocks + 1] = text("Бэкенд недоступен: " .. tostring(web.error or "?"), { muted = true })
        blocks[#blocks + 1] = row({ btn("Повторить веб-поиск", "retry", "web:" .. q), btn("Искать в Wiki", "navigate", "axis://wiki/search?q=" .. q .. "&lang=ru") })
    else
        local res = web.results or {}
        if #res == 0 then blocks[#blocks + 1] = text("Веб-поиск не дал результатов.", { muted = true }) end
        for _, it in ipairs(res) do
            blocks[#blocks + 1] = link(tostring(it.title or it.url or ""), tostring(it.url or "axis://home"), tostring(it.desc or it.snippet or ""))
        end
    end
    local offlineAll = type(ws) == "table" and ws.status == "error" and tostring(ws.error or ""):lower():find("disabled", 1, true) ~= nil
        and (backend == "" or (type(web) == "table" and web.status == "error"))
    if offlineAll then
        blocks[#blocks + 1] = text("HTTP недоступен — работают офлайн-разделы Asksis:", { muted = true })
        blocks[#blocks + 1] = row({
            btn("Dino Run", "navigate", "axis://dino"), btn("Rednet", "navigate", "axis://rednet"),
            btn("Tools", "navigate", "axis://tools"), btn("Store", "navigate", "axis://store"),
            btn("Справка", "navigate", "axis://help"),
        })
    end
    return { title = "Поиск: " .. q, url = route.url or ("asksis://search?q=" .. q), source = "axis", blocks = blocks }
end

-- Диагностика сети/ошибок (HTTP disabled, Domain not permitted, server offline).
function P.diagnostic(title, message, url, ctx, extraBlocks)
    local blocks = {
        heading(title or "Нет соединения", 1),
        text(tostring(message or "Сеть недоступна"), { bold = true }),
        text("Офлайн-разделы Asksis продолжают работать: Wiki (если HTTP включён), Store, Rednet, Tools, Dino.", { muted = true }),
        row({
            btn("Повторить", "retry", "url:" .. tostring(url or "")),
            { label = "Dino Run", action = "navigate", arg = "axis://dino" },
            { label = "Tools", action = "navigate", arg = "axis://tools" },
            { label = "Rednet", action = "navigate", arg = "axis://rednet" },
            { label = "Store", action = "navigate", arg = "axis://store" },
            { label = "Справка", action = "navigate", arg = "axis://help" },
            { label = "Настройки", action = "navigate", arg = "axis://settings" },
        }),
    }
    if type(extraBlocks) == "table" then for _, b in ipairs(extraBlocks) do blocks[#blocks + 1] = b end end
    return P.normalize({ title = title or "Ошибка сети", url = url or "", source = "error", blocks = blocks })
end

-- ===== Главный диспетчер встроенных страниц =====
function P.build(route, ctx)
    ctx = ctx or {}
    if type(route) ~= "table" then route = { kind = "axis", route = "home" } end
    local page
    local k = route.kind
    if k == "wiki_search" then page = buildWikiSearch(route, ctx)
    elseif k == "wiki_article" then page = buildWikiArticle(route, ctx)
    elseif k == "youtube" then page = buildVideoPage(route, ctx)
    elseif k == "code" then page = buildVideoPage(route, ctx)
    elseif k == "youtube_search" then
        page = { title = "YouTube: " .. tostring(route.query or ""), url = route.url or "axis://youtube", source = "axis", blocks = {
            heading("Поиск YouTube: " .. tostring(route.query or ""), 1),
            text("Введите ссылку YouTube или ID во вкладке YouTube. Текст ищется через бэкенд (если настроен).", { muted = true }),
            input("yt_input", "Ссылка YouTube или ID (11 символов)", tostring(route.query or ""), "youtube_code"),
            row({ btn("Открыть хаб YouTube", "navigate", "axis://youtube"), btn("Искать в Google (Reader)", "navigate", "https://www.google.com/search?q=" .. tostring(route.query or "")) }),
        } }
    elseif k == "web_search" or k == "search" then page = buildSearchPage(route, ctx)
    elseif k == "calc" then page = buildCalc(route, ctx)
    elseif k == "hex" then page = buildHex(route, ctx)
    elseif k == "media" then page = buildMediaPage(route, ctx)
    elseif k == "rednet" then
        local rs = ctx.rednetState
        if type(rs) == "table" and rs.status == "loading" and rs.page == nil then
            page = { title = "Rednet " .. tostring(route.url or ""), url = route.url or "", source = "rednet", blocks = {
                heading("Rednet: " .. tostring(route.url or ""), 1),
                text("Ожидание ответа от хоста (таймаут 2 с)...", { muted = true }),
            } }
        elseif type(rs) == "table" and rs.status == "ok" and type(rs.page) == "table" then
            page = rs.page
        elseif type(rs) == "table" and rs.status == "error" then
            page = P.diagnostic("Rednet", tostring(rs.error or "Хост не отвечает"), route.url or "", ctx)
        else
            page = { title = "Rednet " .. tostring(route.url or ""), url = route.url or "", source = "rednet", blocks = {
                heading("Rednet: " .. tostring(route.url or ""), 1),
                text("Подключение...", { muted = true }),
            } }
        end
    elseif k == "axis" then
        local r = tostring(route.route or "home")
        if r == "home" then page = buildHome(ctx)
        elseif r == "wiki" then page = buildWikiHome(ctx, route)
        elseif r == "youtube" then page = buildYoutubeHub(ctx)
        elseif r == "weather" then page = buildWeather(ctx, route)
        elseif r == "radio" then page = buildRadio(ctx)
        elseif r == "store" then page = buildStore(ctx)
        elseif r == "rednet" then page = buildRednet(ctx)
        elseif r == "tools" then page = buildTools(ctx)
        elseif r == "bookmarks" then page = buildBookmarks(ctx, route)
        elseif r == "history" then page = buildHistory(ctx, route)
        elseif r == "settings" then page = buildSettings(ctx, route)
        elseif r == "help" then page = buildHelp(ctx)
        elseif r == "dino" then page = buildDino(ctx)
        else
            page = { title = "Не найдено: " .. r, url = route.url or ("axis://" .. r), source = "axis", blocks = {
                heading("Страница не найдена", 1),
                text("Внутренняя страница axis://" .. r .. " не существует."),
                row({ btn("На главную", "navigate", "axis://home"), btn("Справка", "navigate", "axis://help") }),
            } }
        end
    else
        page = P.diagnostic("Asksis", "Не удалось открыть «" .. tostring(route.url or route.raw or "?") .. "»", route.url or "", ctx)
    end
    return P.normalize(page)
end

return P
