-- axis/apps/asksis.lua — Asksis: встроенный браузер и навигатор Axis OS.
-- GPU (gpuBackend) / termBackend (0 вызовов gpu.*) / Pocket 26x20.
-- Все страницы — безопасные декларативные блоки Asksis Page JSON (asksis_pages.lua).
-- Время/анимации/сеть — через os.epoch("utc") и события; без блокирующих задержек.
local A = {}
A.appId = "asksis"

local function sub(name)
    if type(loadAxisModule) == "function" then
        local ok, m = pcall(loadAxisModule, "apps/" .. name)
        if ok and type(m) == "table" then return m end
    end
    return nil
end
local Router = sub("asksis_router") or {}
local StoreM = sub("asksis_store") or {}
local Pages = sub("asksis_pages") or {}
local Net = sub("asksis_net") or {}
local Media = sub("asksis_media") or {}
local Dino = sub("asksis_dino") or {}

-- ===== Утилиты =====
local function nowMs()
    if type(os) == "table" and type(os.epoch) == "function" then
        local ok, v = pcall(os.epoch, "utc")
        if ok and type(v) == "number" then return v end
    end
    return 0
end
local function clamp(v, a, b) if v < a then return a elseif v > b then return b else return v end end
local function trim(s) s = tostring(s or "") return (s:gsub("^[ \t\r\n]+", ""):gsub("[ \t\r\n]+$", "")) end
local function enc(s)
    if Router.urlEncodeUTF8 then return Router.urlEncodeUTF8(s) end
    return (tostring(s or ""):gsub("[^A-Za-z0-9%-_%.~]", function(c) return string.format("%%%02X", string.byte(c)) end))
end

local function uchars(s)
    s = tostring(s or "")
    local out = {}
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do out[#out + 1] = ch end
    return out
end
local function ulen(s) return #uchars(s) end
local function usub(s, i, j)
    local c = uchars(s); i = math.max(1, tonumber(i) or 1); j = math.min(#c, tonumber(j) or #c)
    if i > j then return "" end
    return table.concat(c, "", i, j)
end
local function uclip(s, w)
    s = tostring(s or "")
    if ulen(s) <= w then return s end
    if w <= 1 then return usub(s, 1, math.max(0, w)) end
    return usub(s, 1, w - 1) .. "~"
end

-- Замена символов, которых нет в векторном шрифте GPU
local GPU_SYM = { ["★"] = "*", ["☆"] = "*", ["♪"] = "~", ["▶"] = ">", ["■"] = "#", ["●"] = "*", ["○"] = "o",
    ["↻"] = "R", ["✕"] = "X", ["⌂"] = "H", ["⋮"] = ":", ["°"] = "deg", ["✓"] = "v", ["…"] = "...", ["×"] = "x" }
local function gtxt(s)
    s = tostring(s or "")
    for k, v in pairs(GPU_SYM) do s = s:gsub(k, v) end
    return s
end

local SPIN = { "|", "/", "-", "\\" }
local function spinChar(now)
    now = tonumber(now) or nowMs()
    local i = (math.floor(now / 130) % 4) + 1
    return SPIN[i]
end

-- ===== Состояние =====
local S = nil

local function defaultMode()
    if isTermBridge then
        if pocket ~= nil or pocketDevice then return "pocket" end
        return "term"
    end
    return "gpu"
end

local function ensureState()
    if S then return S end
    local settings = StoreM.read and StoreM.read("settings") or {}
    local bm = StoreM.read and StoreM.read("bookmarks") or { entries = {} }
    local hist = StoreM.read and StoreM.read("history") or { entries = {} }
    local cache = StoreM.read and StoreM.read("cache") or { entries = {} }
    local field = TextInput.new({ id = "asksis_field", multiline = false, maxLen = 1024, layout = "EN" })
    S = {
        tabs = {}, active = 1, nextTabId = 1, tabMap = {},
        settings = settings, bookmarks = bm.entries or {}, history = hist.entries or {},
        cache = cache.entries or {}, memArticles = {}, memOrder = {},
        fact = nil, factPending = false, factDay = nil,
        weather = nil, weatherPending = false, weatherTs = 0, weatherSummary = nil,
        catalog = nil, catalogPending = false, catalogBackend = nil,
        storeApps = nil, localAudio = nil,
        tools = { calcExpr = "", calcResult = nil, calcError = nil, hexValue = "", hexInfo = nil, hexError = nil, note = "", jsonText = nil, jsonError = nil },
        rednetScan = nil, rednetScanning = false,
        net = Net.new and Net.new() or { pending = {}, rednetPending = {} },
        field = field, focused = false, focusMode = nil, inputId = nil, sugIndex = 0, suggestions = {},
        menuOpen = false, tabsMenuOpen = false, audioPanelOpen = false,
        hover = nil, scrollDrag = nil, lastNow = 0, dirty = true,
        toast = "", toastUntil = 0, netStatus = "Ready",
        lastView = { mode = defaultMode(), tw = 51, th = 19, cw = 492, ch = 328 },
    }
    S.lru = {}
    S.maxTabs = 5
    if type(Media.init) == "function" then pcall(Media.init) end
    -- факт дня из дискового кэша
    if StoreM.dayNumber then
        S.factDay = StoreM.dayNumber()
        for _, e in ipairs(S.cache) do
            if e.key == "factday" and e.day == S.factDay and type(e.data) == "table" then S.fact = e.data end
        end
    end
    return S
end

function A.getState() return ensureState() end
function A.getSettings() return ensureState().settings end
function A.getMediaState() if type(Media.getState) == "function" then return Media.getState() end return {} end
function A.isApp(id) return id == "asksis" end
function A.omniboxFocused() local s = ensureState(); return s.focused == true end

local function backendNow()
    local s = ensureState()
    if Net.backendUrl then return Net.backendUrl(s.settings) end
    return tostring(s.settings.backend or ""):gsub("/+$", "")
end

local function setToast(msg, ms)
    local s = ensureState()
    s.toast = tostring(msg or "")
    s.toastUntil = nowMs() + (tonumber(ms) or 2600)
    s.dirty = true
end

local function markDirty() local s = ensureState(); s.dirty = true end

local function currentTab()
    local s = ensureState()
    return s.tabs[s.active]
end

local function newTab(url, opts)
    local s = ensureState()
    local route = Router.parseInput(url or "")
    local tab = {
        id = s.nextTabId, route = route, url = route.url or "axis://home", title = "New Tab",
        page = nil, loading = false, statusText = "Ready", elapsedMs = 0, bytes = 0,
        back = {}, fwd = {}, scrollPx = 0, scrollRow = 0, maxScrollPx = 0, maxScrollRow = 0,
        visibleRows = 1, visiblePx = 1, inputVals = {}, seq = 0, pendingCount = 0, loadStart = nowMs(),
        pageH = 0, autoPlay = route.autoPlay == true, routeKind = route.kind,
    }
    s.nextTabId = s.nextTabId + 1
    s.tabs[#s.tabs + 1] = tab
    s.tabMap[tab.id] = tab
    return tab
end

local function closeTabAtIndex(idx)
    local s = ensureState()
    if #s.tabs <= 1 then
        -- закрыта последняя — открываем axis://home (ровно одна вкладка)
        s.tabs = {}
        s.tabMap = {}
        local t = newTab("axis://home")
        s.active = 1
        s.tabsMenuOpen = false
        A.navigateRoute(t, Router.parseInput("axis://home"), { skipStack = true, keepPage = false })
        return true
    end
    local removed = table.remove(s.tabs, idx)
    if removed then s.tabMap[removed.id] = nil end
    if s.active > #s.tabs then s.active = #s.tabs end
    if s.active < 1 then s.active = 1 end
    s.tabsMenuOpen = false
    s.dirty = true
    return true
end

local function maxTabsForMode(mode)
    if mode == "gpu" then return 5 end
    return 3
end

local function addNewTab()
    local s = ensureState()
    local mode = S.lastView and S.lastView.mode or defaultMode()
    local maxT = maxTabsForMode(mode)
    if #s.tabs >= maxT then
        setToast("Максимум вкладок: " .. maxT)
        return false
    end
    local tab = newTab("axis://home")
    s.active = #s.tabs
    s.tabsMenuOpen = false
    A.navigateRoute(tab, Router.parseInput("axis://home"), { skipStack = true })
    return true
end

local function syncOmniFromTab()
    local s = ensureState()
    if s.focused and s.focusMode == "omni" then return end
    local tab = currentTab()
    TextInput.setText(s.field, tab and (tab.url or "") or "", true)
end

local function blurField()
    local s = ensureState()
    s.focused = false; s.focusMode = nil; s.inputId = nil; s.sugIndex = 0
    s.suggestions = {}
    syncOmniFromTab()
    return true
end

function A.focusOmnibox()
    local s = ensureState()
    local tab = currentTab()
    s.focused = true; s.focusMode = "omni"; s.inputId = nil; s.sugIndex = 0
    if type(getInputLayout) == "function" then
        local okL, l = pcall(getInputLayout); if okL then TextInput.setLayout(s.field, l) end
    end
    TextInput.setText(s.field, tab and (tab.url or "") or "", true)
    TextInput.selectAll(s.field)
    if type(resetCursorBlink) == "function" then pcall(resetCursorBlink) end
    s.dirty = true
    return true
end

local function focusInput(block)
    local s = ensureState()
    local tab = currentTab()
    if not tab or not block then return false end
    local id = block.id or ""
    if s.focused and s.focusMode == "input" and s.inputId == id then
        if type(resetCursorBlink) == "function" then pcall(resetCursorBlink) end
        return true
    end
    local val = tab.inputVals[id]
    if val == nil then val = block.value or "" end
    s.focused = true; s.focusMode = "input"; s.inputId = id; s.sugIndex = 0; s.suggestions = {}
    if type(getInputLayout) == "function" then
        local okL, l = pcall(getInputLayout); if okL then TextInput.setLayout(s.field, l) end
    end
    TextInput.setText(s.field, val, true)
    if type(resetCursorBlink) == "function" then pcall(resetCursorBlink) end
    s.dirty = true
    return true
end

local function focusedInputValue()
    local s = ensureState()
    return TextInput.getText(s.field)
end

local function updateSuggestions()
    local s = ensureState()
    if s.focused and s.focusMode == "omni" and Router.suggest then
        s.suggestions = Router.suggest(TextInput.getText(s.field), s.bookmarks, s.history, { limit = 5 }) or {}
        if s.sugIndex > #s.suggestions then s.sugIndex = 0 end
    else
        s.suggestions = {}
        s.sugIndex = 0
    end
end

-- ===== Хранилище: история, закладки, кэш =====
local function saveSettings()
    local s = ensureState()
    if StoreM.saveSettings then pcall(StoreM.saveSettings, s.settings) end
end

local function saveBookmarks()
    local s = ensureState()
    if StoreM.saveBookmarks then pcall(StoreM.saveBookmarks, s.bookmarks) end
end

local function saveHistory()
    local s = ensureState()
    if StoreM.saveHistory then pcall(StoreM.saveHistory, s.history) end
end

local function saveCache()
    local s = ensureState()
    if StoreM.saveCache then pcall(StoreM.saveCache, s.cache) end
end

local function addHistory(tab)
    local s = ensureState()
    if not tab or not tab.url or tab.url == "" then return end
    for i = #s.history, 1, -1 do
        if s.history[i].url == tab.url then table.remove(s.history, i) end
    end
    table.insert(s.history, 1, { url = tab.url, title = tab.title or tab.url, ts = nowMs() })
    while #s.history > (StoreM.MAX_HIST or 40) do table.remove(s.history) end
    saveHistory()
end

local function updateHistoryTitle(url, title)
    local s = ensureState()
    for i, h in ipairs(s.history) do
        if h.url == url then h.title = title; break end
    end
end

local function isBookmarked(url)
    local s = ensureState()
    for _, b in ipairs(s.bookmarks) do if b.url == url then return true end end
    return false
end

local function toggleBookmark(url, title)
    local s = ensureState()
    url = trim(url or "")
    if url == "" then return false end
    for i, b in ipairs(s.bookmarks) do
        if b.url == url then
            table.remove(s.bookmarks, i)
            saveBookmarks()
            setToast("Удалено из закладок")
            return false
        end
    end
    table.insert(s.bookmarks, 1, { url = url, title = title or url, ts = nowMs() })
    while #s.bookmarks > (StoreM.MAX_BM or 32) do table.remove(s.bookmarks) end
    saveBookmarks()
    setToast("Добавлено в закладки")
    return true
end

local function cacheGet(key, ttlMs)
    local s = ensureState()
    local now = nowMs()
    for i, e in ipairs(s.cache) do
        if e.key == key and (not ttlMs or now - (e.ts or 0) <= ttlMs) then return e.data end
    end
    return nil
end

local function cacheSet(key, data, day)
    local s = ensureState()
    for i = #s.cache, 1, -1 do if s.cache[i].key == key then table.remove(s.cache, i) end end
    table.insert(s.cache, { key = key, ts = nowMs(), day = day, data = data })
    while #s.cache > (StoreM.MAX_CACHE or 8) do table.remove(s.cache, 1) end
    saveCache()
end

local function clearCache()
    local s = ensureState()
    s.cache = {}; s.memArticles = {}; s.memOrder = {}
    s.catalog = nil
    if StoreM.saveCache then pcall(StoreM.saveCache, {}) end
    setToast("Кэш очищен")
end

local function clearHistory()
    local s = ensureState()
    s.history = {}
    if StoreM.saveHistory then pcall(StoreM.saveHistory, {}) end
    setToast("История очищена")
end

local function clearBookmarks()
    local s = ensureState()
    s.bookmarks = {}
    saveBookmarks()
    setToast("Закладки очищены")
end

-- ===== Кэш статей в ОЗУ (5-8) =====
local function memGetArticle(lang, title)
    local s = ensureState()
    local key = tostring(lang or "ru") .. ":" .. tostring(title or ""):lower()
    return s.memArticles[key]
end
local function memSetArticle(lang, title, data)
    local s = ensureState()
    local key = tostring(lang or "ru") .. ":" .. tostring(title or ""):lower()
    if not s.memArticles[key] then s.memOrder[#s.memOrder + 1] = key end
    s.memArticles[key] = data
    while #s.memOrder > 8 do
        local old = table.remove(s.memOrder, 1)
        s.memArticles[old] = nil
    end
end

-- ===== Контекст страниц и обновление =====
local function mediaSummary()
    if type(Media.getState) ~= "function" then return {} end
    local ms = Media.getState() or {}
    local st = type(Media.statusLabel) == "function" and Media.statusLabel() or (ms.status or "stopped")
    return {
        status = st, title = ms.title or "", paused = ms.paused == true, volume = ms.volume or 70,
        lastUrl = ms.lastUrl or "", state = ms.status or "stopped",
    }
end

local function currentMode()
    local s = ensureState()
    local m = defaultMode()
    if s.lastView then s.lastView.mode = m end
    return m
end

local function streamScreen()
    local s = ensureState()
    local lv = s.lastView or { mode = defaultMode(), tw = 51, th = 19, cw = 492, ch = 328 }
    local mode = lv.mode or defaultMode()
    if mode == "gpu" then
        return { mode = "gpu", w = 72, h = 40, fps = 10 }
    elseif mode == "pocket" then
        return { mode = "pocket", w = math.max(16, (tonumber(lv.tw) or 26) - 2), h = 7, fps = 5 }
    end
    return { mode = "term", w = math.max(16, (tonumber(lv.tw) or 51) - 2), h = 11, fps = 6 }
end

local function loadStoreApps()
    local s = ensureState()
    if s.storeApps then return s.storeApps end
    local apps = {}
    local ok, raw = pcall(function()
        if type(fs) ~= "table" or not pcall(fs.exists, "store/catalog.json") then return nil end
        local okE, ex = pcall(fs.exists, "store/catalog.json"); if not okE or not ex then return nil end
        local f = fs.open("store/catalog.json", "r"); if not f then return nil end
        local r = f.readAll(); pcall(function() f.close() end); return r
    end)
    if ok and type(raw) == "string" and raw ~= "" and type(textutils) == "table" and textutils.unserialiseJSON then
        local okJ, data = pcall(textutils.unserialiseJSON, raw)
        if okJ and type(data) == "table" and type(data.apps) == "table" then
            for _, a in ipairs(data.apps) do
                if type(a) == "table" and a.id then
                    apps[#apps + 1] = { id = tostring(a.id), name = tostring(a.name or a.id), desc = tostring(a.description or "") }
                end
            end
        end
    end
    local okA, appsExists = false, false
    if type(fs) == "table" and type(fs.exists) == "function" then okA, appsExists = pcall(fs.exists, "store/apps") end
    if #apps == 0 and okA and appsExists then
        local okL, list = pcall(fs.list, "store/apps")
        if okL and type(list) == "table" then
            for _, fn in ipairs(list) do
                local id = tostring(fn):gsub("%.lua$", "")
                apps[#apps + 1] = { id = id, name = id, desc = "store/apps/" .. tostring(fn) }
            end
        end
    end
    s.storeApps = apps
    return apps
end

local function loadLocalAudio()
    local s = ensureState()
    if s.localAudio then return s.localAudio end
    local files = {}
    local okM, mediaExists = false, false
    if type(fs) == "table" and type(fs.exists) == "function" then okM, mediaExists = pcall(fs.exists, "media") end
    if okM and mediaExists then
        local ok, list = pcall(fs.list, "media")
        if ok and type(list) == "table" then
            for _, fn in ipairs(list) do
                if tostring(fn):lower():match("%.dfpwm$") then files[#files + 1] = "media/" .. tostring(fn) end
            end
            table.sort(files)
        end
    end
    s.localAudio = files
    return files
end

local function buildCtx(tab)
    local s = ensureState()
    local mode = currentMode()
    local screen = streamScreen()
    local vw, vh = screen.w, screen.h
    if mode == "gpu" then vw, vh = 72, 40 end
    local netState = "Ready"
    if Net.httpEnabled and not Net.httpEnabled() then netState = "Offline — HTTP disabled" end
    local factData = s.fact
    return {
        settings = s.settings, bookmarks = s.bookmarks, history = s.history,
        fact = factData, weatherSummary = s.weatherSummary, weather = s.weather,
        backend = backendNow(), netStatus = netState, mode = mode,
        videoW = vw, videoH = vh,
        video = tab and tab.video or nil,
        wikiSearch = tab and tab.wikiSearch or nil,
        wikiArticle = tab and tab.wikiArticle or nil,
        searchWiki = tab and tab.searchWiki or nil,
        searchWeb = tab and tab.searchWeb or nil,
        internalMatches = tab and tab.internalMatches or nil,
        ytSearch = tab and tab.ytSearch or nil,
        rednetState = tab and tab.rednetState or nil,
        rednetScan = s.rednetScan,
        modem = (Net.hasModem and Net.hasModem()) and true or false,
        media = mediaSummary(),
        dino = Dino.getState and (function()
            local d = Dino.getState()
            return { score = math.floor(tonumber(d.score) or 0), best = math.max(math.floor(tonumber(d.best) or 0), math.floor(tonumber(s.settings.dinoBest) or 0)), dead = d.alive == false }
        end)() or {},
        tools = s.tools,
        stats = StoreM.stats and StoreM.stats() or {},
        localAudio = s.localAudio or {},
        storeApps = s.storeApps or {},
        catalog = s.catalog,
        storeCatalog = nil,
    }
end

local function refreshTab(tab)
    local s = ensureState()
    if not tab or not Pages.build then return end
    local ctx = buildCtx(tab)
    local page = Pages.build(tab.route or { kind = "axis", route = "home", url = "axis://home" }, ctx)
    if tab.remotePage then page = Pages.normalize(tab.remotePage) end
    if tab.readerPage then page = Pages.normalize(tab.readerPage) end
    tab.page = page
    if page and page.title and page.title ~= "" then
        tab.title = page.title
        updateHistoryTitle(tab.url, tab.title)
    end
    s.dirty = true
end

local function refreshAmbientTabs()
    local s = ensureState()
    for _, tab in ipairs(s.tabs) do
        local r = tab.route or {}
        if r.kind == "axis" and (r.route == "home" or r.route == "wiki" or r.route == "weather") then
            if not (r.route == "wiki" and (r.params and (r.params.random == "1" or r.params.fact == "1"))) then
                refreshTab(tab)
            end
        end
    end
end

local function refreshYoutubeTabs()
    local s = ensureState()
    for _, tab in ipairs(s.tabs) do
        local r = tab.route or {}
        if r.kind == "axis" and r.route == "youtube" then refreshTab(tab) end
    end
end

local function refreshSettingsTabs()
    local s = ensureState()
    for _, tab in ipairs(s.tabs) do
        local r = tab.route or {}
        if r.kind == "axis" and (r.route == "settings" or r.route == "weather" or r.route == "home") then refreshTab(tab) end
    end
end

-- ===== Асинхронные загрузчики =====
local function tabAlive(tab, seq)
    local s = ensureState()
    return s.tabMap[tab.id] == tab and tab.seq == seq
end

local function finishLoad(tab, statusText, elapsedMs, bytes)
    tab.loading = (tab.pendingCount or 0) > 0
    tab.statusText = statusText or tab.statusText or "Ready"
    if elapsedMs then tab.elapsedMs = math.floor(elapsedMs + 0.5) end
    if bytes then tab.bytes = bytes end
    if not tab.loading then tab.loadStart = nowMs() end
    tab.statusKind = statusText
    markDirty()
end

local function mapHttpStatus(err)
    local e = tostring(err or "")
    local low = e:lower()
    if low:find("http disabled", 1, true) then return "Offline — HTTP disabled" end
    if low:find("domain not permitted", 1, true) then return "Domain not permitted" end
    if low:find("timeout", 1, true) then return "Server offline (timeout)" end
    if e == "backend_missing" then return "Backend not configured" end
    return e ~= "" and e or "Network error"
end

local function ensureFact(tab)
    local s = ensureState()
    if StoreM.dayNumber then s.factDay = StoreM.dayNumber() end
    if s.fact and s.fact.day == s.factDay then return end
    if s.factPending then return end
    s.factPending = true
    Net.wikiRandom(s.net, "ru", function(ok, data, err)
        s.factPending = false
        if ok and type(data) == "table" then
            local fact = {
                title = tostring(data.title or ""), extract = ulen(data.extract or "") > 700 and (usub(data.extract, 1, 700) .. "...") or tostring(data.extract or ""),
                url = tostring(data.url or ""), day = s.factDay,
            }
            if #fact.extract > 3000 then fact.extract = fact.extract:sub(1, 3000) end
            s.fact = fact
            cacheSet("factday", fact, s.factDay)
        else
            local msg = mapHttpStatus(err)
            s.fact = { error = msg, day = s.factDay }
        end
        refreshAmbientTabs()
    end)
end

local function ensureWeather(force)
    local s = ensureState()
    local city = trim(s.settings.city or "")
    if city == "" then s.weather = nil; s.weatherSummary = nil; return end
    local now = nowMs()
    if s.weatherPending then return end
    if not force and s.weather and s.weather.cityKey == city and s.weather.status == "ok" and now - (s.weatherTs or 0) < 600000 then return end
    s.weatherPending = true
    if not s.weather or s.weather.cityKey ~= city then s.weather = { status = "loading", cityKey = city } end
    s.weather = { status = "loading", cityKey = city }
    refreshAmbientTabs()
    Net.weather(s.net, city, function(ok, data, err)
        s.weatherPending = false
        s.weatherTs = nowMs()
        if ok and type(data) == "table" then
            data.cityKey = city
            data.status = "ok"
            s.weather = data
            s.weatherSummary = { temp = data.temp, desc = data.desc, line = data.desc or "" }
        else
            s.weather = { status = "error", error = mapHttpStatus(err), cityKey = city }
            s.weatherSummary = nil
        end
        refreshAmbientTabs()
        refreshSettingsTabs()
    end)
end

local function ensureCatalog(force)
    local s = ensureState()
    local backend = backendNow()
    if backend == "" then return end
    if s.catalogPending then return end
    if not force and s.catalog and s.catalogBackend == backend then return end
    s.catalogPending = true
    s.catalogBackend = backend
    Net.catalog(s.net, backend, function(ok, data)
        s.catalogPending = false
        if ok and type(data) == "table" then s.catalog = data else s.catalog = nil end
        refreshYoutubeTabs()
    end)
end

local function startWikiSearch(tab, seq, query, lang)
    if tab.pendingCount == nil then tab.pendingCount = 0 end
    tab.pendingCount = tab.pendingCount + 1
    Net.wikiSearch(ensureState().net, query, lang, function(ok, data, err, meta)
        if not tabAlive(tab, seq) then return end
        tab.pendingCount = math.max(0, tab.pendingCount - 1)
        if ok then
            tab.wikiSearch = { status = "ok", results = data or {} }
            finishLoad(tab, "Wiki API", meta and meta.ms or 0, meta and meta.bytes or 0)
        else
            tab.wikiSearch = { status = "error", error = mapHttpStatus(err) }
            finishLoad(tab, mapHttpStatus(err), meta and meta.ms or 0, 0)
        end
        refreshTab(tab)
    end)
end

local function startWikiArticle(tab, seq, title, lang)
    tab.pendingCount = 1
    local cached = memGetArticle(lang, title)
    if cached then
        tab.wikiArticle = cached
        finishLoad(tab, "Wiki API (cache)", 0, 0)
        refreshTab(tab)
        return
    end
    Net.wikiSummary(ensureState().net, title, lang, function(ok, data, err, meta)
        if not tabAlive(tab, seq) then return end
        tab.pendingCount = 0
        if ok then
            tab.wikiArticle = data
            memSetArticle(lang, title, data)
            finishLoad(tab, "Wiki API", meta and meta.ms or 0, meta and meta.bytes or 0)
        else
            tab.wikiArticle = { status = "error", error = mapHttpStatus(err) }
            finishLoad(tab, mapHttpStatus(err), meta and meta.ms or 0, 0)
        end
        refreshTab(tab)
    end)
end

local function startVideoInfo(tab, seq)
    local r = tab.route or {}
    local isCode = r.kind == "code"
    local id = tostring(r.videoId or r.code or "")
    local backend = backendNow()
    tab.video = { status = "loading", id = id, isCode = isCode }
    refreshTab(tab)
    if backend == "" then
        tab.video = { status = "error", id = id, isCode = isCode, error = "Бэкенд не настроен (BACKEND_URL пуст).", hint = "Укажите адрес tools/asksis_server в axis://settings или загрузите демо-ролик локально в /media (Axis Player).", code = "backend_missing" }
        finishLoad(tab, "Backend not configured", 0, 0)
        refreshTab(tab)
        return
    end
    local scr = streamScreen()
    local sp = "mode=" .. enc(scr.mode) .. "&w=" .. scr.w .. "&h=" .. scr.h .. "&fps=" .. scr.fps
    tab.pendingCount = 1
    Net.videoInfo(ensureState().net, id, backend, isCode, sp, function(ok, data, err, code, meta)
        if not tabAlive(tab, seq) then return end
        tab.pendingCount = 0
        if ok then
            tab.video = { status = "ok", id = id, isCode = isCode, info = data }
            if tab.autoPlay then
                tab.autoPlay = false
                local arg = isCode and ("code:" .. id) or id
                local audioOnly = (ensureState().settings.ytMode == "audio")
                A.play(arg, { video = not audioOnly, tab = tab })
            end
            finishLoad(tab, "Backend", meta and meta.ms or 0, meta and meta.bytes or 0)
        else
            local statusTxt = "YouTube blocked — use code/upload"
            if code ~= "blocked" then statusTxt = code == "backend_missing" and "Backend not configured" or "Backend error" end
            tab.video = { status = "error", id = id, isCode = isCode, error = tostring(err or "Недоступно"), hint = nil, code = code or "error" }
            finishLoad(tab, statusTxt, meta and meta.ms or 0, 0)
        end
        refreshTab(tab)
    end)
end

local function startSearch(tab, seq, query)
    local s = ensureState()
    -- внутренние совпадения мгновенно
    local matches = {}
    local ql = query:lower()
    if Router.INTERNAL_SUGGEST then
        for _, it in ipairs(Router.INTERNAL_SUGGEST) do
            if it[1]:lower():find(ql, 1, true) or it[2]:lower():find(ql, 1, true) then
                matches[#matches + 1] = { title = it[2], url = it[1], desc = "axis://" }
            end
        end
    end
    for _, bm in ipairs(s.bookmarks) do
        if tostring(bm.title or ""):lower():find(ql, 1, true) or tostring(bm.url or ""):lower():find(ql, 1, true) then
            matches[#matches + 1] = { title = bm.title or bm.url, url = bm.url, desc = "закладка" }
        end
    end
    for _, h in ipairs(s.history) do
        if tostring(h.title or ""):lower():find(ql, 1, true) or tostring(h.url or ""):lower():find(ql, 1, true) then
            matches[#matches + 1] = { title = h.title or h.url, url = h.url, desc = "история" }
        end
    end
    tab.internalMatches = matches
    local lang = s.settings.wikiLang or "ru"
    local backend = backendNow()
    local pending = 0
    tab.searchWiki = { status = "loading", lang = lang }
    tab.searchWeb = backend ~= "" and { status = "loading" } or { status = "none" }
    tab.pendingCount = 0
    if query ~= "" then
        pending = pending + 1; tab.pendingCount = tab.pendingCount + 1
        Net.wikiSearch(s.net, query, lang, function(ok, data, err, meta)
            if not tabAlive(tab, seq) then return end
            tab.pendingCount = math.max(0, tab.pendingCount - 1)
            if ok then tab.searchWiki = { status = "ok", results = data or {}, lang = lang }
            else tab.searchWiki = { status = "error", error = mapHttpStatus(err), lang = lang } end
            finishLoad(tab, ok and "Wiki API" or mapHttpStatus(err), meta and meta.ms or 0, meta and meta.bytes or 0)
            refreshTab(tab)
        end)
        if backend ~= "" then
            pending = pending + 1; tab.pendingCount = tab.pendingCount + 1
            Net.webSearch(s.net, query, lang, backend, function(ok, data, err, meta)
                if not tabAlive(tab, seq) then return end
                tab.pendingCount = math.max(0, tab.pendingCount - 1)
                if ok then tab.searchWeb = { status = "ok", results = data or {} }
                else tab.searchWeb = { status = "error", error = mapHttpStatus(err) } end
                finishLoad(tab, ok and "Backend" or mapHttpStatus(err), meta and meta.ms or 0, meta and meta.bytes or 0)
                refreshTab(tab)
            end)
        end
    end
    tab.loading = false
    finishLoad(tab, pending > 0 and "Loading..." or "Ready", 0, 0)
    refreshTab(tab)
end

local function startReader(tab, seq, url)
    local s = ensureState()
    tab.pendingCount = 1
    tab.loading = true
    tab.statusText = "Loading..."
    tab.pageOverride = nil
    if Net.httpEnabled and not Net.httpEnabled() then
        tab.pendingCount = 0
        tab.readerPage = Pages.diagnostic("Offline — HTTP disabled", "HTTP выключен в CC: Tweaked (http.enabled = false в computercraft-server.toml). Внешние сайты недоступны; офлайн-разделы Asksis работают.", url, buildCtx(tab))
        finishLoad(tab, "Offline — HTTP disabled", 0, 0)
        refreshTab(tab)
        return
    end
    local backend = backendNow()
    if backend == "" then
        tab.pendingCount = 0
        tab.readerPage = Pages.diagnostic("Reader недоступен", "Бэкенд не настроен (axis://settings → BACKEND_URL). Внешние сайты открываются через Reader-режим tools/asksis_server.", url, buildCtx(tab))
        finishLoad(tab, "Backend not configured", 0, 0)
        refreshTab(tab)
        return
    end
    Net.reader(s.net, url, backend, function(ok, data, err, meta)
        if not tabAlive(tab, seq) then return end
        tab.pendingCount = 0
        if ok and type(data) == "table" then
            data.source = "reader"; data.url = data.url or url
            tab.readerPage = data
            finishLoad(tab, "Backend", meta and meta.ms or 0, meta and meta.bytes or 0)
        else
            local msg = tostring(err or "Reader error")
            local title = "Не удалось открыть сайт"
            if msg:lower():find("http disabled", 1, true) then
                title = "Offline — HTTP disabled"; msg = "HTTP выключен в CC: Tweaked (http.enabled = false в computercraft-server.toml)."
            elseif msg:lower():find("domain not permitted", 1, true) then
                title = "Domain not permitted"; msg = "Домен не разрешён в http.rules (computercraft-server.toml)."
            elseif msg == "backend_missing" then
                title = "Backend not configured"; msg = "Укажите BACKEND_URL в настройках."
            elseif msg:lower():find("timeout", 1, true) or msg == "Server offline" or msg:lower():find("server", 1, true) then
                title = "Server offline"; msg = "Бэкенд не отвечает: " .. msg
            end
            tab.readerPage = Pages.diagnostic(title, msg, url, buildCtx(tab))
            finishLoad(tab, mapHttpStatus(err), meta and meta.ms or 0, meta and meta.bytes or 0)
        end
        refreshTab(tab)
    end)
end

local function startRednet(tab, seq)
    local s = ensureState()
    local r = tab.route or {}
    tab.rednetState = { status = "loading" }
    tab.pendingCount = 1
    tab.loading = true
    refreshTab(tab)
    if not (Net.hasModem and Net.hasModem()) then
        tab.pendingCount = 0
        tab.rednetState = { status = "error", error = "Modem not found" }
        finishLoad(tab, "Offline — no modem", 0, 0)
        refreshTab(tab)
        return
    end
    Net.rednetRequest(s.net, r.id, r.path, function(ok, data, err)
        if not tabAlive(tab, seq) then return end
        tab.pendingCount = 0
        if ok and type(data) == "table" then
            tab.remotePage = data
            tab.rednetState = { status = "ok", page = data }
            finishLoad(tab, "Rednet #" .. tostring(r.id or "?"), 0, 0)
        else
            tab.rednetState = { status = "error", error = tostring(err or "Rednet error") }
            finishLoad(tab, "Rednet #" .. tostring(r.id or "?") .. " error", 0, 0)
        end
        refreshTab(tab)
    end)
end

local function startRednetScan(tab)
    local s = ensureState()
    if s.rednetScanning then return end
    s.rednetScanning = true
    Net.rednetDiscover(s.net, function(hosts, done)
        s.rednetScan = hosts
        if done then s.rednetScanning = false end
        refreshTab(tab or currentTab())
    end, function(ok, hostsOrErr)
        s.rednetScanning = false
        if ok and type(hostsOrErr) == "table" then s.rednetScan = hostsOrErr
        else setToast(type(hostsOrErr) == "string" and hostsOrErr or "Rednet scan failed") end
        refreshTab(tab or currentTab())
    end)
end

-- ===== Действия страниц =====
local function titleForRoute(route)
    if not route then return "New Tab" end
    if route.kind == "axis" then return ({ home = "Asksis", wiki = "Wikipedia", youtube = "YouTube", weather = "Погода", radio = "Радио", store = "Store", rednet = "Rednet", tools = "Tools", bookmarks = "Закладки", history = "История", settings = "Настройки", help = "Справка", dino = "Dino Run" })[route.route] or "Asksis" end
    if route.kind == "wiki_search" then return "Wiki: " .. tostring(route.query or "") end
    if route.kind == "wiki_article" then return "Wikipedia: " .. tostring(route.title or "") end
    if route.kind == "youtube" then return "Video " .. tostring(route.videoId or "") end
    if route.kind == "code" then return "Code " .. tostring(route.code or "") end
    if route.kind == "youtube_search" then return "YouTube: " .. tostring(route.query or "") end
    if route.kind == "web_search" or route.kind == "search" then return "Поиск: " .. tostring(route.query or "") end
    if route.kind == "calc" then return "Калькулятор" end
    if route.kind == "hex" then return "Цвет " .. tostring(route.hex or "") end
    if route.kind == "media" then return "Медиа ." .. tostring(route.subtype or "") end
    if route.kind == "rednet" then return "Rednet " .. tostring(route.url or "") end
    if route.kind == "external" then return tostring(route.url or "Сайт") end
    return "Asksis"
end

-- Перенаправление/побочные эффекты внутренних маршрутов. Возвращает, нужно ли продолжать обычную сборку.
local function handleRouteEffects(tab, route)
    local s = ensureState()
    local p = route.params or {}
    if route.kind == "axis" then
        local r = tostring(route.route or "home")
        if r == "settings" then
            local changed = false
            if p.lang == "ru" or p.lang == "en" then s.settings.wikiLang = p.lang; changed = true end
            if p.ytmode == "video" or p.ytmode == "audio" then s.settings.ytMode = p.ytmode; changed = true end
            if p.reader == "compact" or p.reader == "normal" then s.settings.readerMode = p.reader; changed = true end
            if changed then saveSettings(); setToast("Настройки сохранены") end
            if p.clear == "cache" then clearCache(); refreshSettingsTabs() end
            if p.clear == "history" then clearHistory(); refreshSettingsTabs() end
            if p.reset == "1" then
                s.settings = StoreM.defaultSettings and StoreM.defaultSettings() or {}; saveSettings(); setToast("Настройки сброшены"); refreshSettingsTabs()
            end
            if changed or p.clear or p.reset then
                tab.route = { kind = "axis", route = "settings", url = "axis://settings" }
                tab.url = "axis://settings"
            end
        elseif r == "wiki" then
            if p.lang == "en" or p.lang == "ru" then s.settings.wikiLang = p.lang; saveSettings() end
            if p.random == "1" then
                -- случайный факт
                local seq = tab.seq
                Net.wikiRandom(s.net, s.settings.wikiLang or "ru", function(ok, data, err, meta)
                    if not tabAlive(tab, seq) then return end
                    if ok and type(data) == "table" then
                        tab.route = { kind = "wiki_article", lang = s.settings.wikiLang or "ru", title = data.title, url = "axis://wiki/article?lang=" .. (s.settings.wikiLang or "ru") .. "&title=" .. enc(data.title or "") }
                        tab.url = tab.route.url
                        tab.wikiArticle = data
                        memSetArticle(tab.route.lang, data.title, data)
                        finishLoad(tab, "Wiki API", meta and meta.ms or 0, meta and meta.bytes or 0)
                        refreshTab(tab)
                        addHistory(tab)
                    else
                        tab.loading = false
                        tab.statusText = mapHttpStatus(err)
                        finishLoad(tab, mapHttpStatus(err), meta and meta.ms or 0, meta and meta.bytes or 0)
                        refreshTab(tab)
                        setToast("Wikipedia: " .. mapHttpStatus(err))
                    end
                end)
            end
        elseif r == "youtube" then
            if p.mode == "video" or p.mode == "audio" then s.settings.ytMode = p.mode; saveSettings() end
            if p.q and p.q ~= "" then tab.inputVals["yt_input"] = p.q end
            tab.inputVals["yt_input"] = tab.inputVals["yt_input"] or ""
            ensureCatalog(false)
        elseif r == "weather" then
            if route.query and trim(route.query) ~= "" then
                local c = trim(route.query)
                if c ~= s.settings.city then s.settings.city = c; saveSettings() end
            end
            ensureWeather(false)
        elseif r == "home" then
            ensureFact(tab)
            if trim(s.settings.city or "") ~= "" then ensureWeather(false) end
        elseif r == "bookmarks" then
            if p.del then
                local i = tonumber(p.del)
                if i and s.bookmarks[i] then table.remove(s.bookmarks, i); saveBookmarks(); setToast("Закладка удалена") end
                tab.route = { kind = "axis", route = "bookmarks", url = "axis://bookmarks" }; tab.url = "axis://bookmarks"
            elseif p.clear == "1" then clearBookmarks()
                tab.route = { kind = "axis", route = "bookmarks", url = "axis://bookmarks" }; tab.url = "axis://bookmarks"
            end
        elseif r == "history" then
            if p.del then
                local i = tonumber(p.del)
                if i and s.history[i] then table.remove(s.history, i); saveHistory(); setToast("Запись удалена") end
                tab.route = { kind = "axis", route = "history", url = "axis://history" }; tab.url = "axis://history"
            elseif p.clear == "1" then clearHistory()
                tab.route = { kind = "axis", route = "history", url = "axis://history" }; tab.url = "axis://history"
            end
        elseif r == "dino" then
            Dino.setBest(s.settings.dinoBest or 0)
            if p.reset == "1" then
                Dino.reset(s.settings.dinoBest or 0)
                tab.route = { kind = "axis", route = "dino", url = "axis://dino" }; tab.url = "axis://dino"
            elseif not Dino.getState().started then Dino.reset(s.settings.dinoBest or 0) end
        elseif r == "store" then
            loadStoreApps()
        elseif r == "radio" then
            loadLocalAudio()
        end
    elseif route.kind == "rednet" then
        if route.error or not route.id then
            tab.rednetState = { status = "error", error = route.error or "Bad rednet address" }
        end
    end
    return true
end

-- ===== Навигация =====
function A.navigateRoute(tab, route, opts)
    opts = opts or {}
    local s = ensureState()
    if not tab then return false end
    if type(route) ~= "table" then route = Router.parseInput("") end
    local canonical = route.url or "axis://home"
    if canonical == "" then canonical = "axis://home" end
    local prevUrl = tab.url
    if not opts.skipStack and prevUrl and prevUrl ~= "" and prevUrl ~= canonical then
        tab.back[#tab.back + 1] = { url = prevUrl, route = tab.route, page = tab.page, title = tab.title, remotePage = tab.remotePage, readerPage = tab.readerPage, wikiArticle = tab.wikiArticle, scrollPx = tab.scrollPx, scrollRow = tab.scrollRow }
        tab.fwd = {}
    end
    tab.seq = (tab.seq or 0) + 1
    local seq = tab.seq
    tab.route = route
    tab.url = canonical
    tab.title = titleForRoute(route)
    tab.loading = false; tab.pendingCount = 0; tab.elapsedMs = 0; tab.bytes = 0
    tab.scrollPx = 0; tab.scrollRow = 0; tab.maxScrollPx = 0; tab.maxScrollRow = 0
    tab.remotePage = nil; tab.readerPage = nil
    tab.wikiSearch = nil; tab.wikiArticle = nil; tab.searchWiki = nil; tab.searchWeb = nil
    tab.internalMatches = nil; tab.video = nil; tab.rednetState = nil; tab.ytSearch = nil
    tab.autoPlay = route.autoPlay == true
    if opts.keepInputs ~= true then tab.inputVals = {} end
    tab.loadStart = nowMs()
    tab.statusText = "Ready"
    local kind = route.kind or "search"

    handleRouteEffects(tab, route)
    -- Для wiki random запрос уже запущен — временную страницу не строим
    if kind == "axis" and route.route == "wiki" and route.params and route.params.random == "1" then
        tab.loading = true; tab.statusText = "Loading..."; refreshTab(tab)
        tab.title = "Wikipedia"
    elseif kind == "axis" then
        refreshTab(tab)
        local r = route.route
        if r == "wiki" and not (route.params and route.params.fact == "1") then ensureFact(tab) end
    elseif kind == "wiki_search" then
        tab.wikiSearch = { status = "loading" }
        tab.loading = true; tab.pendingCount = 0; tab.statusText = "Loading..."
        refreshTab(tab)
        startWikiSearch(tab, seq, route.query or "", route.lang or "ru")
    elseif kind == "wiki_article" then
        local lang = route.lang or "ru"
        tab.wikiArticle = { status = "loading", title = route.title, lang = lang }
        tab.loading = true; tab.statusText = "Loading..."
        refreshTab(tab)
        startWikiArticle(tab, seq, route.title or "", lang)
    elseif kind == "youtube" or kind == "code" then
        tab.loading = true; tab.statusText = "Loading..."
        refreshTab(tab)
        startVideoInfo(tab, seq)
    elseif kind == "youtube_search" then
        ensureCatalog(false)
        refreshTab(tab)
    elseif kind == "web_search" or kind == "search" then
        startSearch(tab, seq, route.query or "")
    elseif kind == "external" then
        tab.loading = true; tab.statusText = "Loading..."
        tab.readerPage = nil
        refreshTab(tab)
        startReader(tab, seq, route.url or "")
    elseif kind == "rednet" then
        refreshTab(tab)
        if not route.error and route.id then
            startRednet(tab, seq)
        else
            finishLoad(tab, "Rednet error", 0, 0)
        end
    elseif kind == "calc" or kind == "hex" or kind == "media" then
        refreshTab(tab)
    else
        refreshTab(tab)
    end
    if not tab.loading then finishLoad(tab, tab.statusText or "Ready", tab.elapsedMs or 0, tab.bytes or 0) end
    if opts.noHistory ~= true then addHistory(tab) else updateHistoryTitle(tab.url, tab.title) end
    if opts.keepFocus ~= true then blurField() end
    syncOmniFromTab()
    markDirty()
    return true
end

function A.navigateInput(raw, opts)
    opts = opts or {}
    local s = ensureState()
    local tab = opts.tab or currentTab()
    if not tab then tab = newTab("axis://home"); s.tabs[#s.tabs + 1] = tab; s.active = #s.tabs end
    local route = Router.parseInput(raw or "")
    return A.navigateRoute(tab, route, opts)
end

function A.reload(tab)
    local s = ensureState()
    tab = tab or currentTab()
    if not tab then return false end
    if tab.loading then
        -- Стоп: отменяем запросы и помечаем вкладку остановленной
        tab.seq = (tab.seq or 0) + 1
        tab.pendingCount = 0
        if Net.cancel then pcall(Net.cancel, s.net, "reader"); pcall(Net.cancel, s.net, "wiki_search"); pcall(Net.cancel, s.net, "wiki_article"); pcall(Net.cancel, s.net, "video_info"); pcall(Net.cancel, s.net, "web_search") end
        tab.loading = false
        tab.statusText = "Stopped"
        setToast("Загрузка остановлена")
        markDirty()
        return true
    end
    local r = tab.route or {}
    -- перезапуск текущего URL без добавления в историю
    if r.kind == "external" then tab.readerPage = nil end
    A.navigateRoute(tab, Router.parseInput(tab.url or "axis://home"), { skipStack = true, keepInputs = true })
    return true
end

function A.goBack()
    local s = ensureState()
    local tab = currentTab(); if not tab then return false end
    local prev = table.remove(tab.back)
    if not prev then return false end
    tab.fwd[#tab.fwd + 1] = { url = tab.url, route = tab.route, page = tab.page, title = tab.title, remotePage = tab.remotePage, readerPage = tab.readerPage, wikiArticle = tab.wikiArticle }
    tab.route = prev.route; tab.url = prev.url; tab.title = prev.title or titleForRoute(prev.route)
    tab.page = prev.page; tab.remotePage = prev.remotePage; tab.readerPage = prev.readerPage
    tab.wikiArticle = prev.wikiArticle
    tab.scrollPx = prev.scrollPx or 0; tab.scrollRow = prev.scrollRow or 0
    tab.seq = (tab.seq or 0) + 1
    if not tab.page then refreshTab(tab) end
    if prev.remotePage then tab.page = Pages.normalize(prev.remotePage) end
    blurField(); syncOmniFromTab(); markDirty()
    return true
end

function A.goForward()
    local s = ensureState()
    local tab = currentTab(); if not tab then return false end
    local nxt = table.remove(tab.fwd, #tab.fwd)
    if not nxt then return false end
    tab.back[#tab.back + 1] = { url = tab.url, route = tab.route, page = tab.page, title = tab.title, remotePage = tab.remotePage, readerPage = tab.readerPage, wikiArticle = tab.wikiArticle }
    tab.route = nxt.route; tab.url = nxt.url; tab.title = nxt.title or titleForRoute(nxt.route)
    tab.page = nxt.page; tab.remotePage = nxt.remotePage; tab.readerPage = nxt.readerPage
    tab.wikiArticle = nxt.wikiArticle
    tab.seq = (tab.seq or 0) + 1
    if not tab.page then refreshTab(tab) end
    if nxt.remotePage then tab.page = Pages.normalize(nxt.remotePage) end
    blurField(); syncOmniFromTab(); markDirty()
    return true
end

function A.home()
    local tab = currentTab()
    if not tab then return false end
    return A.navigateRoute(tab, Router.parseInput("axis://home"))
end

function A.closeTab(idx)
    local s = ensureState()
    idx = tonumber(idx) or s.active
    return closeTabAtIndex(idx)
end

function A.newTab()
    return addNewTab()
end

function A.switchTab(idx)
    local s = ensureState()
    idx = tonumber(idx)
    if idx and s.tabs[idx] then
        s.active = idx
        blurField(); syncOmniFromTab(); markDirty()
        return true
    end
    return false
end

-- ===== Воспроизведение медиа =====
local function mediaScreenOpts()
    return streamScreen()
end

function A.play(arg, opts)
    opts = opts or {}
    local s = ensureState()
    local tab = opts.tab or currentTab()
    local backend = backendNow()
    local screen = opts.screen or mediaScreenOpts()
    local res, how = "stopped", nil
    if type(Media.playByArg) == "function" then
        res, how = Media.playByArg(arg, {
            backend = backend, video = opts.video ~= false, title = opts.title or (tab and tab.title) or "",
            screen = screen, forceHttp = opts.forceHttp, onUpdate = function() markDirty() end,
        })
    end
    if res == false and how == "backend_missing" then
        setToast("Backend не настроен — укажите BACKEND_URL в настройках")
        tab.statusText = "Backend not configured"
    elseif res then
        tab.statusText = how == "local" and "Audio: local" or (how == "radio" and "Audio: stream" or "Media: " .. tostring(how or "stream"))
        if opts.video ~= false then s.audioPanelOpen = true end
        setToast(opts.video ~= false and "Запуск видео..." or "Запуск аудио...")
    end
    markDirty()
    return res
end

local function stopAllMedia(msg)
    if type(Media.stop) == "function" then pcall(Media.stop) end
    setToast(msg or "Остановлено")
    markDirty()
end

-- ===== Действия (кнопки/ссылки страниц) =====
function A.doAction(action, arg, tab)
    local s = ensureState()
    tab = tab or currentTab()
    if not tab then return false end
    arg = tostring(arg or "")
    if action == "navigate" then
        if arg:sub(1, 11) == "open_app:" then
            local appId = arg:sub(10)
            if type(openApp) == "function" then pcall(openApp, appId) end
            return true
        end
        if arg:sub(1, 13) == "play_audio://" then
            local target = arg:sub(14)
            A.play(target, { video = false, tab = tab })
            return true
        end
        blurField()
        A.navigateInput(arg, { tab = tab })
        return true
    elseif action == "play_video" then
        A.play(arg, { video = true, tab = tab })
        return true
    elseif action == "play_audio" then
        if arg == "" or arg == "stop" then stopAllMedia("Аудио остановлено")
        elseif arg == "pause" then
            if Media.togglePause then Media.togglePause() end; markDirty()
        else
            A.play(arg, { video = false, tab = tab })
        end
        return true
    elseif action == "save_txt" then
        local title, text = tab.title or "asksis", ""
        if arg:sub(1, 9) == "tools_note:" then text = arg:sub(11); title = "asksis_note"
        else
            if tab.page and Pages.toText then text = Pages.toText(tab.page) end
            if arg:sub(1, 5) == "wiki:" then
                local lang, t = arg:match("^wiki:([^:]+):(.+)$")
                if tab.wikiArticle and tab.wikiArticle.status == "ok" then
                    local lines = { tostring(tab.wikiArticle.title or t), "", tostring(tab.wikiArticle.description or ""), "", tostring(tab.wikiArticle.extract or "") }
                    text = table.concat(lines, "\n")
                end
                if t then title = t end
            end
        end
        local ok, pathOrErr = StoreM.saveNote(title, text)
        if ok then setToast("Сохранено: " .. tostring(pathOrErr)) else setToast("Ошибка сохранения: " .. tostring(pathOrErr)) end
        return true
    elseif action == "bookmark" then
        if arg == "" or arg == "ask" then
            toggleBookmark(tab.url, tab.title or tab.url)
        else
            local key, url = arg:match("^([^|]+)|(.+)$")
            if not url then url = arg end
            if key and key:sub(1, 6) == "video:" then
                local id = key:sub(7)
                toggleBookmark("asksis://player/" .. id, tab.title or ("Video " .. id))
            elseif key and key:sub(1, 5) == "wiki:" then
                local _, t = key:match("^wiki:([^:]+):(.+)$")
                toggleBookmark(url, t or tab.title or url)
            else
                toggleBookmark(url, tab.title or url)
            end
        end
        return true
    elseif action == "copy" then
        if type(pushAxisClipboard) == "function" then pcall(pushAxisClipboard, arg) end
        setToast(arg ~= "" and ("Скопировано: " .. uclip(arg, 32)) or "Скопировано")
        return true
    elseif action == "open_app" then
        local appId = arg
        if appId == "player" then s.audioPanelOpen = false end
        if type(openApp) == "function" then pcall(openApp, appId) end
        return true
    elseif action == "game_jump" then
        if Dino.jump then Dino.jump() end
        markDirty()
        return true
    elseif action == "retry" then
        if arg == "weather" then ensureWeather(true); return true
        elseif arg == "rednet_scan" then startRednetScan(tab); return true
        elseif arg:sub(1, 4) == "url:" then A.navigateInput(arg:sub(5), { tab = tab }); return true
        elseif arg:sub(1, 4) == "web:" then A.navigateRoute(tab, Router.parseInput("!p " .. arg:sub(5)), { skipStack = true }); return true
        elseif arg:sub(1, 5) == "wiki:" then
            local lang, q = arg:match("^wiki:([^:]+):(.+)$")
            if tab.route.kind == "wiki_article" then A.navigateRoute(tab, { kind = "wiki_search", lang = lang, query = q, url = "axis://wiki/search?q=" .. enc(q) .. "&lang=" .. tostring(lang) }, { skipStack = true })
            else A.navigateRoute(tab, { kind = "wiki_search", lang = lang or "ru", query = q or "", url = "axis://wiki/search?q=" .. enc(q or "") .. "&lang=" .. tostring(lang or "ru") }, { skipStack = true }) end
            return true
        elseif arg:sub(1, 6) == "video:" then
            local id = arg:sub(7); A.navigateRoute(tab, Router.parseInput("asksis://player/" .. id), { skipStack = true }); return true
        elseif arg:sub(1, 5) == "code:" then
            A.navigateRoute(tab, Router.parseInput(arg), { skipStack = true }); return true
        else
            return A.reload(tab)
        end
    end
    return false
end

-- ===== Отправка полей ввода =====
function A.submitField()
    local s = ensureState()
    local tab = currentTab()
    if not tab then return false end
    if not s.focused then
        -- Enter без фокуса: если dino — прыжок
        if tab.route and tab.route.route == "dino" then return A.doAction("game_jump", "", tab) end
        return false
    end
    local val = trim(TextInput.getText(s.field))
    if s.focusMode == "omni" then
        blurField()
        if val == "" then val = "axis://home" end
        A.navigateInput(val, { tab = tab })
        return true
    end
    local id = s.inputId or ""
    tab.inputVals[id] = val
    blurField()
    local ok = A.submitInput(tab, id, val)
    return ok
end

function A.submit() return A.submitField() end

function A.submitInput(tab, id, val)
    local s = ensureState()
    if id == "home_search" then
        A.navigateInput(val ~= "" and val or "axis://home", { tab = tab })
    elseif id == "wiki_q" then
        local lang = s.settings.wikiLang or "ru"
        if val == "" then A.navigateInput("axis://wiki", { tab = tab })
        else A.navigateInput((lang == "en" and "!we " or "!w ") .. val, { tab = tab }) end
    elseif id == "yt_input" or id == "yt_code_input" or id == "yt_code_retry" then
        local v = trim(val)
        if v == "" then return false end
        if v:match("^[cC][oO][dD][eE]:") then A.navigateInput(v, { tab = tab })
        elseif #v >= 4 and #v <= 8 and v:match("^[A-Z0-9]+$") then A.navigateInput("code:" .. v, { tab = tab })
        elseif #v == 11 and v:match("^[%w_-]+$") then A.navigateInput("asksis://player/" .. v, { tab = tab })
        else A.navigateInput(v, { tab = tab }) end
    elseif id == "weather_city" then
        s.settings.city = trim(val); saveSettings(); setToast("Город сохранён: " .. (s.settings.city ~= "" and s.settings.city or "—"))
        ensureWeather(true); refreshSettingsTabs()
        A.navigateRoute(tab, Router.parseInput("axis://weather"), { skipStack = true })
    elseif id == "tools_calc" then
        local v, err = Router.calc(val)
        s.tools.calcExpr = val; s.tools.calcResult = v; s.tools.calcError = err
        refreshTab(tab)
    elseif id == "tools_hex" then
        local info, err = Router.hexInfo(val)
        s.tools.hexValue = val; s.tools.hexInfo = info; s.tools.hexError = err
        refreshTab(tab)
    elseif id == "tools_note" then
        s.tools.note = val; refreshTab(tab)
    elseif id == "tools_json" then
        local ok, data = pcall(function()
            if type(textutils) == "table" and textutils.unserialiseJSON then return textutils.unserialiseJSON(val) end
            error("no json")
        end)
        if ok and type(data) == "table" then
            local okS, pretty = pcall(function()
                if textutils.serialiseJSON then return textutils.serialiseJSON(data) end
                return textutils.serialize(data)
            end)
            s.tools.jsonText = okS and tostring(pretty) or val; s.tools.jsonError = nil
        else
            s.tools.jsonText = nil; s.tools.jsonError = "Некорректный JSON"
        end
        refreshTab(tab)
    elseif id == "radio_add" then
        local url = trim(val)
        if url ~= "" then
            table.insert(s.settings.radio, { name = url, url = url })
            while #s.settings.radio > 8 do table.remove(s.settings.radio, 1) end
            saveSettings(); setToast("Станция добавлена"); refreshTab(tab)
        end
    elseif id == "rednet_go" then
        local v = trim(val)
        if v == "" then return false end
        if v:sub(1, 9) ~= "rednet://" then v = "rednet://" .. v end
        A.navigateInput(v, { tab = tab })
    elseif id == "settings_backend" then
        local v = trim(val)
        if v ~= "" and not v:match("^%a[%w+.-]*://") then v = "https://" .. v end
        s.settings.backend = v:gsub("/+$", ""); saveSettings(); setToast(v ~= "" and "BACKEND_URL сохранён" or "BACKEND_URL очищен")
        refreshSettingsTabs(); refreshTab(tab)
    elseif id == "settings_city" then
        s.settings.city = trim(val); saveSettings(); setToast("Город сохранён"); ensureWeather(true); refreshSettingsTabs(); refreshTab(tab)
    elseif id == "bookmarks_q" then
        A.navigateRoute(tab, Router.parseInput(val ~= "" and ("axis://bookmarks?q=" .. enc(val)) or "axis://bookmarks"), { skipStack = true, noHistory = true })
    elseif id == "history_q" then
        A.navigateRoute(tab, Router.parseInput(val ~= "" and ("axis://history?q=" .. enc(val)) or "axis://history"), { skipStack = true, noHistory = true })
    else
        A.navigateInput(val, { tab = tab })
    end
    return true
end

-- ===== Ввод с клавиатуры / события =====
local KEY = type(keys) == "table" and keys or {}

function A.typeText(ch)
    local s = ensureState()
    if type(ch) ~= "string" or ch == "" then return false end
    ch = ch:gsub("[%c]", "")
    if ch == "" then return false end
    if not s.focused then
        -- Набор с клавиатуры на странице фокусирует омнибокс
        if s.activeWin and s.activeWin ~= "asksis" then return false end
        s.focused = true; s.focusMode = "omni"; s.inputId = nil
        if type(getInputLayout) == "function" then local okL, l = pcall(getInputLayout); if okL then TextInput.setLayout(s.field, l) end end
        TextInput.clear(s.field)
        if type(resetCursorBlink) == "function" then pcall(resetCursorBlink) end
    end
    local changed
    if #ch > 1 or ch:byte(1) >= 128 then
        changed = TextInput.paste(s.field, ch, { raw = true })
    else
        if s.focused and s.focusMode == "omni" and type(getInputLayout) == "function" then
            local okL, l = pcall(getInputLayout); if okL then TextInput.setLayout(s.field, l) end
        end
        changed = TextInput.typeChar(s.field, ch)
    end
    if changed then
        if s.focusMode == "omni" then updateSuggestions() end
        if type(resetCursorBlink) == "function" then pcall(resetCursorBlink) end
        s.dirty = true
    end
    return changed and true or false
end

function A.paste(text)
    local s = ensureState()
    if type(text) ~= "string" or text == "" then return false end
    if not s.focused then
        s.focused = true; s.focusMode = "omni"; s.inputId = nil
        TextInput.clear(s.field)
        if type(resetCursorBlink) == "function" then pcall(resetCursorBlink) end
    end
    local changed = TextInput.paste(s.field, text, { raw = true })
    if changed then
        if s.focusMode == "omni" then updateSuggestions() end
        s.dirty = true
    end
    return changed and true or false
end

function A.backspace()
    local s = ensureState()
    if not s.focused then return false end
    local changed = TextInput.backspace(s.field)
    if changed then
        if s.focusMode == "omni" then updateSuggestions() end
        s.dirty = true
    end
    return true
end

function A.key(k, held)
    local s = ensureState()
    if k == nil then return false end
    local tab = currentTab()
    local ctrl = state and state.mods and state.mods.ctrl
    local shift = state and state.mods and state.mods.shift
    if ctrl then
        if k == KEY.l and not held then A.focusOmnibox(); return true end
        if k == KEY.r and not held then A.reload(); return true end
        if k == KEY.v then
            if type(axisHandlePasteKey) == "function" then
                if axisHandlePasteKey(k, held) then return true end
            else
                -- Фолбэк, если омнибокс используется вне startup: только внутренний буфер.
                state.suppressVChar = true
                state.suppressVCharUntil = ((type(axisPasteNowMs) == "function" and axisPasteNowMs()) or 0) + 300
                if held then return true end
                local shift = (state and state.shiftDown == true) or (state and state.mods and state.mods.shift == true)
                local now = (type(axisPasteNowMs) == "function" and axisPasteNowMs()) or 0
                if shift then
                    state.allowHostPasteUntil = now + 300
                    state.suppressPasteUntil = 0
                else
                    state.suppressPasteUntil = now + 150
                    state.allowHostPasteUntil = 0
                    local txt = type(readAxisClipboard) == "function" and readAxisClipboard() or ""
                    if txt ~= "" then
                        if type(axisSanitizePaste) == "function" then txt = axisSanitizePaste(txt, true, 1024) end
                        if txt ~= "" then A.paste(txt) end
                    end
                end
                return true
            end
        end
        if s.focused and (k == KEY.a or k == KEY.c or k == KEY.x) then
            if k == KEY.a then TextInput.selectAll(s.field); return true end
            if k == KEY.c then
                if type(pushAxisClipboard) == "function" then pcall(pushAxisClipboard, TextInput.copyText(s.field) or "") end
                return true
            end
            if k == KEY.x then
                local txt = TextInput.cutText(s.field) or ""
                if type(pushAxisClipboard) == "function" then pcall(pushAxisClipboard, txt) end
                if s.focusMode == "omni" then updateSuggestions() end
                return true
            end
        end
        return false
    end
    if k == KEY.f5 then
        if not held then A.reload() end
        return true
    end
    -- Меню/панели/фокус
    if k == KEY.escape then
        if held then return true end
        if s.menuOpen then s.menuOpen = false; return true end
        if s.popupMenu then s.popupMenu = nil; return true end
        if s.audioPanelOpen then s.audioPanelOpen = false; return true end
        if s.tabsMenuOpen then s.tabsMenuOpen = false; return true end
        if s.focused then blurField(); s.dirty = true; return true end
        return false
    end
    if s.focused then
        local f = s.field
        if k == KEY.backspace then if not held then A.backspace() end; return true end
        if k == KEY.delete then if not held then TextInput.delete(f); if s.focusMode == "omni" then updateSuggestions() end; s.dirty = true end; return true end
        if k == KEY.left then if not held then TextInput.move(f, "left", shift); s.dirty = true end; return true end
        if k == KEY.right then if not held then TextInput.move(f, "right", shift); s.dirty = true end; return true end
        if k == KEY.home then if not held then TextInput.move(f, "home", shift); s.dirty = true end; return true end
        if k == KEY["end"] then if not held then TextInput.move(f, "end", shift); s.dirty = true end; return true end
        if k == KEY.enter or k == KEY.numPadEnter then if not held then A.submitField() end; return true end
        if (k == KEY.up or k == KEY.down) and s.focusMode == "omni" then
            if not held then
                updateSuggestions()
                local n = #s.suggestions
                if n > 0 then
                    if k == KEY.down then s.sugIndex = (s.sugIndex % n) + 1 else s.sugIndex = ((s.sugIndex - 2) % n) + 1 end
                    s.dirty = true
                end
            end
            return true
        end
        if k == KEY.tab and s.focusMode == "omni" and not held then
            updateSuggestions()
            local pick = s.suggestions[s.sugIndex > 0 and s.sugIndex or 1]
            if pick then TextInput.setText(f, pick.text, true); updateSuggestions(); s.dirty = true end
            return true
        end
        if s.focusMode == "input" and (k == KEY.up or k == KEY.down) then return true end
        return false
    end
    -- Прокрутка стрелками/PgUp/PgDn (без фокуса поля)
    if tab then
        if tab.route and tab.route.route == "dino" and k == KEY.space and not held then
            return A.doAction("game_jump", "", tab)
        end
        local pageStepPx, rowStep = sp(120), 6
        if k == KEY.up then tab.scrollRow = math.max(0, tab.scrollRow - 1); tab.scrollPx = math.max(0, tab.scrollPx - sp(24)); s.dirty = true; return true end
        if k == KEY.down then tab.scrollRow = tab.scrollRow + 1; tab.scrollPx = tab.scrollPx + sp(24); s.dirty = true; return true end
        if k == KEY.pageUp then tab.scrollRow = math.max(0, tab.scrollRow - rowStep); tab.scrollPx = math.max(0, tab.scrollPx - pageStepPx); s.dirty = true; return true end
        if k == KEY.pageDown then tab.scrollRow = tab.scrollRow + rowStep; tab.scrollPx = tab.scrollPx + pageStepPx; s.dirty = true; return true end
    end
    return false
end

function A.onWheel(dir)
    local s = ensureState()
    local tab = currentTab(); if not tab then return false end
    dir = tonumber(dir) or 0
    if dir == 0 then return false end
    if (s.lastView.mode or "gpu") == "gpu" then
        local old = tab.scrollPx
        tab.scrollPx = clamp(tab.scrollPx + dir * sp(52), 0, tab.maxScrollPx or 0)
        s.dirty = true
        return tab.scrollPx ~= old
    else
        local old = tab.scrollRow
        tab.scrollRow = clamp(tab.scrollRow + dir * 3, 0, tab.maxScrollRow or 0)
        s.dirty = true
        return tab.scrollRow ~= old
    end
end

-- Перетаскивание скроллбара GPU (хук из главного цикла)
function A.startScrollDrag(relY)
    local s = ensureState()
    local tab = currentTab()
    local sb = s.sbRect
    if not tab or not sb or sb.trackH <= sb.thumbH then return end
    local thumbOff = sb.thumbOff or 0
    local grab = relY - thumbOff
    if relY < thumbOff or relY > thumbOff + sb.thumbH then
        grab = math.floor(sb.thumbH / 2)
    end
    s.scrollDrag = { tabId = tab.id, trackY = sb.trackY, trackH = sb.trackH, thumbH = sb.thumbH, grab = grab, csx = sb.csx or 0, csy = sb.csy or 0 }
    local frac = clamp((relY - grab - sb.trackY) / math.max(1, sb.trackH - sb.thumbH), 0, 1)
    tab.scrollPx = math.floor(frac * (tab.maxScrollPx or 0))
    s.dirty = true
end

function A.onPointerDrag(evType, gx, gy)
    local s = ensureState()
    local sd = s.scrollDrag
    if not sd then return false end
    if evType == "up" or evType == "mouse_up" then s.scrollDrag = nil; return false end
    local tab = s.tabMap[sd.tabId]
    if not tab then s.scrollDrag = nil; return false end
    local px = (tonumber(gx) or 0) - sd.csx
    local py = (tonumber(gy) or 0) - sd.csy
    if px < 0 then px = tonumber(gx) or 0 end
    if py < 0 then py = tonumber(gy) or 0 end
    local rel = py - sd.trackY - sd.grab
    local frac = clamp(rel / math.max(1, sd.trackH - sd.thumbH), 0, 1)
    local old = tab.scrollPx
    tab.scrollPx = math.floor(frac * (tab.maxScrollPx or 0))
    s.dirty = true
    return tab.scrollPx ~= old
end

-- ===== События сети/websocket/rednet =====
function A.onHttp(event, a, b, c)
    local s = ensureState()
    local handled = false
    if Net.onHttp and Net.onHttp(s.net, event, a, b, c) then handled = true end
    if not handled and Media.onHttp and Media.onHttp(event, a, b, c) then handled = true end
    if handled then s.dirty = true end
    return handled
end

function A.onWebsocket(event, a, b)
    local s = ensureState()
    local handled = false
    if Media.onWebsocket and Media.onWebsocket(event, a, b) then handled = true end
    if handled then s.dirty = true end
    return handled
end

function A.onRednet(senderId, message, protocol)
    local s = ensureState()
    local handled = false
    if Net.onRednet and Net.onRednet(s.net, senderId, message, protocol) then handled = true end
    if handled then
        s.dirty = true
        if s.rednetScan then
            local tab = currentTab()
            if tab and tab.route and tab.route.kind == "axis" and tab.route.route == "rednet" then refreshTab(tab) end
        end
    end
    return handled
end

-- ===== Жизненный цикл =====
function A.onOpen()
    local s = ensureState()
    if #s.tabs == 0 then
        local tab = newTab("axis://home")
        s.active = 1
        A.navigateRoute(tab, Router.parseInput("axis://home"), { skipStack = true })
    else
        local tab = currentTab()
        if tab and not tab.page then refreshTab(tab) end
    end
    s.lastView.mode = defaultMode()
    syncOmniFromTab()
    s.dirty = true
end

function A.onClose()
    local s = ensureState()
    -- Закрытие окна останавливает поток/радио и отменяет сетевые запросы (фоновый звук — пока окно открыто)
    if Media.stop then pcall(Media.stop) end
    if Net.cancel then pcall(Net.cancel, s.net, "") end
    if s.net and Net.cancel then
        for _, tag in ipairs({ "wiki_search", "wiki_article", "reader", "video_info", "web_search", "catalog", "weather", "wiki_random" }) do pcall(Net.cancel, s.net, tag) end
    end
    blurField()
    s.audioPanelOpen = false; s.menuOpen = false; s.tabsMenuOpen = false; s.popupMenu = nil; s.scrollDrag = nil
    s.dirty = true
end

-- Открытие URL извне (asksis.open(url)): создаёт вкладку и фокусирует окно Asksis.
function A.open(url, opts)
    opts = opts or {}
    local s = ensureState()
    if #s.tabs == 0 then newTab("axis://home"); s.active = 1 end
    local tab
    if opts.newTab or #s.tabs == 0 then
        tab = newTab("axis://home")
        s.active = #s.tabs
    else
        tab = opts.newTab == false and currentTab() or currentTab()
    end
    local route = Router.parseInput(url or "")
    A.navigateRoute(tab, route, { skipStack = opts.newTab ~= true })
    s.lastView.mode = defaultMode()
    if type(openApp) == "function" and opts.focus ~= false and not opts._fromUI then pcall(openApp, "asksis") end
    return route
end

-- ===== Tick =====
function A.tick(nowUtc)
    local s = ensureState()
    local now = tonumber(nowUtc) or nowMs()
    s.lastNow = now
    local changed = false
    if s.dirty then s.dirty = false; changed = true end
    if s.toast ~= "" and now >= (s.toastUntil or 0) then s.toast = ""; changed = true end
    -- сеть/таймауты
    if Net.tick and Net.tick(s.net, now) then changed = true end
    if s.dirty then s.dirty = false; changed = true end
    -- медиа
    local tab = currentTab()
    local mode = s.lastView.mode or defaultMode()
    local onDino = tab and tab.route and tab.route.route == "dino"
    local onVideo = tab and tab.page and (tostring(tab.page.url or ""):find("asksis://player/", 1, true) or tostring(tab.page.url or ""):find("asksis://code/", 1, true))
    local videoWanted = (state and state.activeWin == "asksis") and (onVideo or (tab and tab.route and tab.route.kind == "media")) or false
    if Media.tick and Media.tick(now, videoWanted) then changed = true end
    if s.dirty then s.dirty = false; changed = true end
    -- Dino физика по os.epoch
    if onDino and Dino.step then
        local res = Dino.step(now)
        if res == "dead" then
            local best = math.floor(tonumber(Dino.getState().best) or 0)
            if best > (tonumber(s.settings.dinoBest) or 0) then s.settings.dinoBest = best; saveSettings() end
            refreshTab(tab)
            changed = true
        elseif res == true then
            local sc = math.floor(tonumber(Dino.getState().score) or 0)
            if tab._dinoScoreShown ~= sc then tab._dinoScoreShown = sc; refreshTab(tab) end
            if state and state.activeWin == "asksis" then changed = true end
        end
    end
    -- Анимации (спиннер загрузки/буферизации)
    local anyLoading = false
    for _, t in ipairs(s.tabs) do if t.loading then anyLoading = true; break end end
    if anyLoading then changed = true end
    if Media.getState then
        local ms = Media.getState()
        if ms.status == "connecting" or ms.status == "buffering" then changed = true end
    end
    if not (state and state.activeWin == "asksis") then
        -- не будим перерисовку чужих приложений, но состояние/звук обновляются
        s.dirty = false
        return false
    end
    if changed then markDirty() end
    return changed
end

-- =====================================================================
-- ============================ ОТРИСОВКА ==============================
-- =====================================================================

local function statusLine(tab, compact)
    local s = ensureState()
    if s.toast ~= "" then return s.toast end
    if not tab then return "Ready" end
    local spin = tab.loading and (spinChar(s.lastNow) .. " ") or ""
    local st = tab.statusText or "Ready"
    if tab.loading then
        local ms = math.max(0, (tonumber(s.lastNow) or 0) - (tab.loadStart or 0))
        local bytes = tonumber(tab.bytes) or 0
        local txt = spin .. "Loading..."
        if tab.statusText and tab.statusText ~= "Loading..." and tab.statusText ~= "Ready" then txt = spin .. tab.statusText end
        if not compact then
            txt = txt .. " " .. tostring(math.floor(ms)) .. "ms"
            if bytes > 0 then txt = txt .. " " .. string.format("%.1fKB", bytes / 1024) end
        end
        return txt
    end
    if compact then return st end
    local txt = st
    if (tab.elapsedMs or 0) > 0 then txt = txt .. "  " .. tostring(tab.elapsedMs) .. "ms" end
    if (tab.bytes or 0) > 0 then txt = txt .. "  " .. string.format("%.1fKB", tab.bytes / 1024) end
    return txt
end

local function audioActive()
    if type(Media.getState) ~= "function" then return false end
    local ms = Media.getState()
    return ms.status == "connecting" or ms.status == "buffering" or ms.status == "playing" or ms.paused
end

local function accentColor(th) return th.accent end
local function okColor() return { 92, 200, 120 } end
local function errColor() return { 230, 100, 90 } end
local function warnColor() return { 235, 180, 80 } end

-- ===== GPU layout =====
local function wrapGpu(text, maxW, sz, style)
    maxW = math.max(8, maxW)
    local lines = {}
    text = tostring(text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    local measure = measureLabelWidth or function(t, s) return ulen(t) * (s or 8) * 0.52 end
    for para in (text .. "\n"):gmatch("(.-)\n") do
        if para == "" then lines[#lines + 1] = ""
        else
            local cur = ""
            local function flush() if cur ~= "" then lines[#lines + 1] = cur; cur = "" end end
            for word in para:gmatch("[^ \t\r\n]+") do
                local test = cur == "" and word or (cur .. " " .. word)
                if measure(test, sz, style) <= maxW then cur = test
                else
                    flush()
                    if measure(word, sz, style) > maxW then
                        local cw = ""
                        for _, ch in ipairs(uchars(word)) do
                            if cw ~= "" and measure(cw .. ch, sz, style) > maxW then lines[#lines + 1] = cw; cw = "" end
                            cw = cw .. ch
                        end
                        cur = cw
                    else cur = word end
                end
            end
            flush()
        end
    end
    return lines
end

local function gpuButtonWidth(label, sz)
    local measure = measureLabelWidth or function(t, s) return ulen(t) * (s or 8) * 0.52 end
    return math.floor(measure(gtxt(label), sz or 8, "bold") + sp(20))
end

local function gpuClipC(txt, maxW, sz)
    if type(clipTextToWidth) == "function" then return clipTextToWidth(gtxt(txt), maxW, sz or 8) end
    return gtxt(txt)
end

local function layoutGpuNodes(page, tab, maxW, th)
    local nodes = {}
    local y = 0
    local szText = 8
    local lineH = sp(12)
    local function addNode(n)
        n.y = y; y = y + (n.h or 0); nodes[#nodes + 1] = n
        return n
    end
    local function linesNode(lines, sz, color, indent, bg, gap)
        local lh = math.max(sp(9), math.floor((sz or 8) * 1.35))
        addNode({ kind = "lines", lines = lines, sz = sz or 8, color = color or "fg", indent = indent or 0, bg = bg, h = #lines * lh + (gap or sp(3)), lineH = lh })
    end
    for _, b in ipairs(page.blocks or {}) do
        local t = b.type
        if t == "heading" then
            local sz = b.level == 1 and 15 or (b.level == 2 and 11 or 9)
            local lines = wrapGpu(gtxt(b.text or ""), maxW - sp(4), sz, "bold")
            linesNode(lines, sz, b.level == 1 and "accent" or "fg", 0, nil, sp(4))
        elseif t == "text" then
            local lines = wrapGpu(gtxt(b.text or ""), maxW - sp(4), szText, b.bold and "bold" or nil)
            linesNode(lines, szText, b.muted and "muted" or "fg", 0, nil, sp(3))
        elseif t == "quote" then
            local lines = wrapGpu(gtxt(b.text or ""), maxW - sp(16), szText, nil)
            addNode({ kind = "quote", lines = lines, sz = szText, h = #lines * lineH + sp(6), lineH = lineH })
        elseif t == "code" then
            local lines = wrapGpu(gtxt(b.text or ""), maxW - sp(20), 7, nil)
            local lh = sp(10)
            addNode({ kind = "code", lines = lines, sz = 7, h = #lines * lh + sp(10), lineH = lh })
        elseif t == "list" then
            for i, it in ipairs(b.items or {}) do
                local prefix = b.ordered and (tostring(i) .. ". ") or "- "
                local pw = gpuButtonWidth(prefix, szText) - sp(20)
                local lines = wrapGpu(gtxt(it), maxW - sp(14) - pw, szText, nil)
                for j = 1, #lines do
                    if j == 1 then lines[j] = prefix .. lines[j] else lines[j] = string.rep(" ", math.max(2, math.floor(pw / 4))) .. lines[j] end
                end
                linesNode(lines, szText, "fg", sp(6), nil, sp(2))
            end
            nodes[#nodes].h = nodes[#nodes].h + sp(3)
        elseif t == "link" then
            local lbl = wrapGpu(gtxt(b.label or b.url or ""), maxW - sp(8), szText, "bold")
            local desc = (b.desc and b.desc ~= "") and wrapGpu(gtxt(b.desc), maxW - sp(8), 7, nil) or {}
            local h = #lbl * lineH + #desc * sp(10) + sp(7)
            addNode({ kind = "link", label = lbl, desc = desc, sz = szText, url = b.url, h = h, lineH = lineH })
        elseif t == "button" then
            addNode({ kind = "rowbtns", lines = { { { label = b.label, action = b.action, arg = b.arg, isLink = false, w = math.min(maxW, gpuButtonWidth(b.label, szText)) } } }, h = sp(22) + sp(5) })
        elseif t == "row" then
            local items = {}
            local curLine, curW = {}, 0
            local lines = {}
            local gap = sp(4)
            for _, it in ipairs(b.items or {}) do
                local isLink = it.type == "link"
                local lbl = gtxt(it.label or it.url or "?")
                local w
                if isLink then
                    w = math.min(maxW, math.floor((measureLabelWidth or function(t, s) return ulen(t) * s * 0.52 end)(lbl, szText, "bold") + sp(4)))
                else
                    w = math.min(maxW, gpuButtonWidth(it.label or "?", szText))
                end
                if curW > 0 and curW + gap + w > maxW then lines[#lines + 1] = curLine; curLine = {}; curW = 0 end
                curLine[#curLine + 1] = { label = lbl, action = it.action or "navigate", arg = it.arg or it.url or "", isLink = isLink, w = w }
                curW = curW + gap + w
            end
            if #curLine > 0 then lines[#lines + 1] = curLine end
            local lh = sp(19)
            addNode({ kind = "rowbtns", lines = lines, h = #lines * (lh + sp(2)) + sp(3), lineH = lh })
        elseif t == "input" then
            local isHome = b.id == "home_search"
            addNode({ kind = "input", block = b, h = (isHome and sp(26) or sp(21)) + sp(4), big = isHome })
        elseif t == "kv" then
            local keyW = math.min(math.floor(maxW * 0.32), sp(92))
            local rows = {}
            local h = 0
            for _, it in ipairs(b.items or {}) do
                local klines = wrapGpu(gtxt(it.k or ""), keyW - sp(4), 7, "bold")
                local vlines = wrapGpu(gtxt(it.v or ""), maxW - keyW - sp(6), szText, nil)
                local n = math.max(#klines, #vlines, 1)
                rows[#rows + 1] = { klines = klines, vlines = vlines, n = n }
                h = h + n * lineH + sp(3)
            end
            addNode({ kind = "kv", rows = rows, keyW = keyW, sz = szText, h = h + sp(4), lineH = lineH })
        elseif t == "color_swatch" then
            addNode({ kind = "swatch", hex = b.hex or "#FF5000", label = b.label or "", h = sp(30) + sp(6) })
        elseif t == "hr" then
            addNode({ kind = "hr", h = sp(1) + sp(10) })
        end
    end
    return nodes, y
end

local function drawGpuNode(node, nx, ny, maxW, th, tab, s)
    local drawBoxF, drawLabelF = drawBox, drawLabel
    local function colOf(role)
        if role == "accent" then return th.accent end
        if role == "muted" then return th.muted end
        return th.fg
    end
    if node.kind == "lines" then
        local yy = ny
        local col = colOf(node.color)
        for _, ln in ipairs(node.lines) do
            if node.bg == "bg" then drawBoxF(nx, yy - 1, maxW, node.lineH, 0, th.bg or th.panel, true) end
            drawLabelF(gtxt(ln), nx + (node.indent or 0), yy, col, node.sz or 8, node.color == "accent" and "bold" or nil)
            yy = yy + node.lineH
        end
    elseif node.kind == "quote" then
        local yy = ny
        drawBoxF(nx + sp(2), ny, math.max(2, sp(2)), #node.lines * node.lineH, 0, th.accent, true)
        for _, ln in ipairs(node.lines) do drawLabelF(gtxt(ln), nx + sp(10), yy, th.muted, node.sz or 8); yy = yy + node.lineH end
    elseif node.kind == "code" then
        drawBoxF(nx, ny, maxW, node.h - sp(4), sp(4), th.bg or th.panel, true)
        drawBoxF(nx, ny, maxW, node.h - sp(4), sp(4), th.line, false)
        local yy = ny + sp(5)
        for _, ln in ipairs(node.lines) do drawLabelF(gtxt(ln), nx + sp(8), yy, th.fg, 7); yy = yy + node.lineH end
    elseif node.kind == "link" then
        local key = "link:" .. tostring(node.url or "")
        local hovered = s.hover == key
        local yy = ny
        for _, ln in ipairs(node.label) do
            drawLabelF(gtxt(ln), nx + sp(6), yy, hovered and th.fg or th.accent, node.sz or 8, "bold")
            yy = yy + node.lineH
        end
        for _, ln in ipairs(node.desc) do drawLabelF(gtxt(ln), nx + sp(6), yy, th.muted, 7); yy = yy + sp(10) end
        local url = node.url or ""
        addZone(nx + sp(2), ny, maxW - sp(4), node.h - sp(2), function() A.doAction("navigate", url, tab) end, nil, function()
            if s.hover ~= key then s.hover = key; return true end
            return false
        end)
    elseif node.kind == "rowbtns" then
        local yy = ny
        for _, line in ipairs(node.lines) do
            local xx = nx + sp(2)
            for _, it in ipairs(line) do
                if it.isLink then
                    local key = "btn:" .. tostring(it.arg or "") .. tostring(it.label)
                    local hovered = s.hover == key
                    drawLabelF(gtxt(it.label), xx + sp(4), yy + sp(5), hovered and th.fg or th.accent, 8, "bold")
                    addZone(xx, yy, it.w, node.lineH, function() A.doAction("navigate", it.arg, tab) end, nil, function()
                        if s.hover ~= key then s.hover = key; return true end
                        return false
                    end)
                else
                    local key = "btn:" .. tostring(it.action) .. ":" .. tostring(it.arg) .. tostring(it.label)
                    local hovered = s.hover == key
                    drawBoxF(xx, yy, it.w, node.lineH - sp(2), sp(4), hovered and th.card or (th.panel or th.bg), true)
                    drawBoxF(xx, yy, it.w, node.lineH - sp(2), sp(4), hovered and th.accent or th.line, false)
                    drawLabelF(gpuClipC(it.label, it.w - sp(8), 8), xx + sp(4), yy + sp(4), th.accent, 8, "bold")
                    local act, arg = it.action, it.arg
                    addZone(xx, yy, it.w, node.lineH, function() A.doAction(act, arg, tab) end, nil, function()
                        if s.hover ~= key then s.hover = key; return true end
                        return false
                    end)
                end
                xx = xx + it.w + sp(4)
            end
            yy = yy + (node.lineH or sp(21)) + sp(3)
        end
    elseif node.kind == "input" then
        local b = node.block
        local h = node.h - sp(6)
        local editing = s.focused and s.focusMode == "input" and s.inputId == b.id
        local isHome = b.id == "home_search"
        local boxX, boxW = nx + sp(2), maxW - sp(4)
        if isHome then boxX = nx + math.floor((maxW - sp(4)) * 0.08); boxW = maxW - sp(4) - (boxX - nx) * 2 end
        drawBoxF(boxX, ny, boxW, h, sp(6), th.bg or th.panel, true)
        drawBoxF(boxX, ny, boxW, h, sp(6), (editing or (isHome and s.focused and s.focusMode == "omni")) and th.accent or th.line, false)
        if editing then
            if type(drawSingleLineTextField) == "function" then
                drawSingleLineTextField(th, s.field, boxX + sp(6), ny + sp(5), boxW - sp(12), 8, { cursor = true, focused = true, placeholder = gtxt(b.placeholder or ""), lineH = sp(13) })
            end
        else
            local tab0 = tab
            local val = tab0 and tab0.inputVals and tab0.inputVals[b.id]
            if val == nil then val = b.value or "" end
            if b.id == "home_search" and s.focused and s.focusMode == "omni" then val = TextInput.getText(s.field) end
            if val == nil or val == "" then val = "" end
            if val == "" then drawLabelF(gpuClipC(gtxt(b.placeholder or ""), boxW - sp(16), isHome and 9 or 8), boxX + sp(8), ny + (isHome and sp(9) or sp(6)), th.muted, isHome and 9 or 8)
            else drawLabelF(gpuClipC(gtxt(val), boxW - sp(16), isHome and 9 or 8), boxX + sp(8), ny + (isHome and sp(9) or sp(6)), th.fg, isHome and 9 or 8) end
        end
        local blockRef = b
        addZone(boxX, ny, boxW, h, function()
            if isHome then A.focusOmnibox() else focusInput(blockRef) end
        end)
        if isHome and s.focused and s.focusMode == "omni" then
            -- Enter в омнибоксе и так работает; клик по большой строке фокусирует омнибокс
        end
    elseif node.kind == "kv" then
        local yy = ny
        for _, row in ipairs(node.rows) do
            for i = 1, row.n do
                if row.klines[i] then drawLabelF(gtxt(row.klines[i]), nx + sp(4), yy, th.muted, 7, "bold") end
                if row.vlines[i] then drawLabelF(gtxt(row.vlines[i]), nx + node.keyW + sp(4), yy, th.fg, node.sz or 8) end
                yy = yy + node.lineH
            end
            yy = yy + sp(3)
        end
    elseif node.kind == "swatch" then
        local hx = node.hex or "#FF5000"
        local info = Router.hexInfo and Router.hexInfo(hx)
        local r, g, b = info and info.r or 255, info and info.g or 80, info and info.b or 0
        local txtCol = info and info.textColor == "#000000" and { 0, 0, 0 } or { 255, 255, 255 }
        local sw = math.min(maxW - sp(4), sp(180))
        drawBoxF(nx + sp(2), ny, sw, sp(26), sp(4), { r, g, b }, true)
        drawBoxF(nx + sp(2), ny, sw, sp(26), sp(4), th.line, false)
        drawLabelF(gtxt((node.label ~= "" and (node.label .. "  ") or "") .. hx), nx + sp(10), ny + sp(7), txtCol, 9, "bold")
    elseif node.kind == "hr" then
        drawBoxF(nx + sp(2), ny + sp(4), maxW - sp(4), 1, 0, th.line, true)
    end
end

local function defaultColors16()
    if type(PixelPlayer) == "table" and type(PixelPlayer.COLORS) == "table" then return PixelPlayer.COLORS end
    return {
        { 240, 240, 240 }, { 242, 178, 51 }, { 229, 127, 216 }, { 153, 178, 242 },
        { 222, 237, 106 }, { 127, 204, 25 }, { 242, 178, 204 }, { 76, 76, 76 },
        { 153, 153, 153 }, { 76, 153, 178 }, { 178, 102, 229 }, { 51, 102, 204 },
        { 127, 102, 76 }, { 87, 166, 78 }, { 204, 76, 76 }, { 25, 25, 25 },
    }
end

local function drawGpuFrame(frame, x, y, w, h)
    if type(frame) ~= "table" then return false end
    if frame.fmt == "jpeg" and type(frame.data) == "string" then
        if type(gpu) == "table" and type(gpu.loadJPEGRegionBytes) == "function" then
            local ok = pcall(gpu.loadJPEGRegionBytes, disp, frame.data, x, y, w, h)
            if ok then return true end
        end
        return false
    elseif frame.fmt == "palette" and type(frame.rows) == "table" then
        local fw = math.max(1, tonumber(frame.w) or #(frame.rows[1] or ""))
        local fh = math.max(1, tonumber(frame.h) or #frame.rows)
        local pal = defaultColors16()
        local sx, sy = w / fw, h / fh
        local hexv = { a = 10, b = 11, c = 12, d = 13, e = 14, f = 15 }
        for ry = 1, math.min(fh, #frame.rows) do
            local row = tostring(frame.rows[ry] or "")
            local y1 = y + math.floor((ry - 1) * sy); local y2 = y + math.floor(ry * sy)
            local ph = math.max(1, y2 - y1)
            local xoff = 0
            while xoff < fw and xoff < #row do
                local ch = row:sub(xoff + 1, xoff + 1)
                local code = tonumber(ch, 16) or hexv[ch] or 15
                local run = 1
                while xoff + run < fw and xoff + run < #row and row:sub(xoff + run + 1, xoff + run + 1) == ch do run = run + 1 end
                local x1 = x + math.floor(xoff * sx); local x2 = x + math.floor((xoff + run) * sx)
                local pw = math.max(1, x2 - x1)
                local c = pal[code + 1] or pal[1]
                pcall(gpu.fillRect, disp, x1, y1, pw, ph, c[1], c[2], c[3])
                xoff = xoff + run
            end
        end
        return true
    end
    return false
end

-- ===== GPU UI: вкладки, навигация, контент, статус =====
local function drawGpuTabBar(th, x, y, w, h, s, now)
    local tab = currentTab()
    pcall(drawBox, x, y, w, h, sp(4), th.panel, true)
    pcall(drawBox, x, y + h - 1, w, 1, 0, th.line, true)
    local audioW = audioActive() and sp(30) or 0
    local plusW = sp(22)
    local gap = sp(3)
    local areaX, areaW = x + sp(4), w - sp(8) - plusW - audioW
    local tabs = s.tabs
    local maxT = 5
    local vis = math.min(#tabs, maxT)
    local startIdx = 1
    if #tabs > maxT then startIdx = clamp(s.active - 2, 1, #tabs - maxT + 1); vis = maxT end
    local tabW = math.floor((areaW - gap * (vis - 1)) / math.max(1, vis))
    for i = 0, vis - 1 do
        local idx = startIdx + i
        local t = tabs[idx]
        local tx = areaX + i * (tabW + gap)
        if t then
            local active = (idx == s.active)
            drawBox(tx, y + sp(3), tabW, h - sp(5), sp(4), active and th.card or (th.bg or th.panel), true)
            if active then drawBox(tx, y + sp(3), tabW, math.max(2, sp(2)), 0, th.accent, true)
            else drawBox(tx, y + sp(3), tabW, h - sp(5), sp(4), th.line, false) end
            local closeW = sp(16)
            local spin = t.loading and (spinChar(now) .. " ") or ""
            local title = spin .. gtxt(t.title or "New Tab")
            drawLabel(clipTextToWidth(title, tabW - closeW - sp(10), 7, active and "bold" or nil), tx + sp(6), y + sp(8), active and th.fg or th.muted, 7, active and "bold" or nil)
            pcall(drawLabel, "×", tx + tabW - sp(13), y + sp(7), th.muted, 9)
            addZone(tx, y + sp(3), tabW - closeW, h - sp(5), function()
                if s.active ~= idx then s.active = idx; blurField(); syncOmniFromTab(); markDirty() end
            end)
            addZone(tx + tabW - closeW, y + sp(3), closeW, h - sp(5), function() closeTabAtIndex(idx) end)
        end
    end
    local plusX = areaX + vis * (tabW + gap) + sp(2)
    if plusX + plusW > x + w - audioW then plusX = x + w - audioW - plusW - sp(2) end
    drawBox(plusX, y + sp(5), plusW, h - sp(10), sp(4), th.bg or th.panel, true)
    drawLabel("+", plusX + sp(7), y + sp(5), th.accent, 10, "bold")
    addZone(plusX, y + sp(3), plusW, h - sp(6), function() addNewTab() end)
    if audioActive() then
        local ax = x + w - sp(28)
        drawBox(ax, y + sp(5), sp(24), h - sp(10), sp(4), th.card, true)
        local ms = Media.getState and Media.getState() or {}
        local lbl = (ms.paused and "||" or "~")
        drawLabel(lbl, ax + sp(6), y + sp(7), th.accent, 8, "bold")
        addZone(ax, y + sp(3), sp(26), h - sp(6), function() s.audioPanelOpen = not s.audioPanelOpen; s.menuOpen = false; markDirty() end)
    end
end

local function drawGpuOmnibox(th, x, y, w, h, s, tab)
    local btnW = math.max(sp(18), math.floor(h * 0.82))
    local gap = sp(2)
    local bx = x
    local function navBtn(label, enabled, fn, active)
        drawBox(bx, y + sp(3), btnW, h - sp(6), sp(4), (active and th.accent or th.card), true)
        drawBox(bx, y + sp(3), btnW, h - sp(6), sp(4), th.line, false)
        local col = enabled and ((active and th.bg) or th.accent or th.fg) or th.muted
        if not enabled then col = th.muted end
        if label == "←" or label == "→" then drawLabel(label, bx + btnW / 2 - sp(4), y + sp(6), col, 9, "bold")
        else drawCenteredLabel(label, bx + btnW / 2, y + sp(6), col, 8, "bold") end
        addZone(bx, y + sp(2), btnW, h - sp(4), fn)
        bx = bx + btnW + gap
    end
    navBtn("←", tab and #tab.back > 0, function() A.goBack() end)
    navBtn("→", tab and #tab.fwd > 0, function() A.goForward() end)
    if tab and tab.loading then navBtn("×", true, function() A.reload(tab) end, true)
    else navBtn("R", true, function() A.reload(tab) end) end
    navBtn("H", true, function() A.home() end)
    -- правые кнопки: звезда и меню
    local starW, menuW = sp(20), sp(20)
    local menuX = x + w - menuW
    local starX = menuX - starW - sp(2)
    local omniX = bx + sp(2)
    local omniW = math.max(sp(40), starX - omniX - sp(4))
    local omniH = h - sp(8)
    local focusedOmni = s.focused and s.focusMode == "omni"
    drawBox(omniX, y + sp(4), omniW, omniH, sp(5), th.bg or th.panel, true)
    drawBox(omniX, y + sp(4), omniW, omniH, sp(5), focusedOmni and th.accent or th.line, false)
    if focusedOmni then
        if type(drawSingleLineTextField) == "function" then
            drawSingleLineTextField(th, s.field, omniX + sp(6), y + sp(7), omniW - sp(12), 8, { cursor = true, focused = true, placeholder = "Поиск или адрес...", lineH = sp(12) })
        end
    else
        local url = (tab and tab.url) or ""
        drawLabel(clipTextToWidth(gtxt(url ~= "" and url or "Поиск или адрес..."), omniW - sp(12), 8), omniX + sp(6), y + sp(7), url ~= "" and th.fg or th.muted, 8)
    end
    addZone(omniX, y + sp(4), omniW, omniH, function() A.focusOmnibox() end)
    -- звезда
    local bookmarked = isBookmarked(tab and tab.url or "")
    drawBox(starX, y + sp(3), starW, h - sp(6), sp(4), th.card, true)
    drawBox(starX, y + sp(3), starW, h - sp(6), sp(4), th.line, false)
    if bookmarked then
        -- закрашенная звезда (полигон) или *
        if type(fillPolygonSafe) == "function" then
            local cx0, cy0, r1, r2 = starX + starW / 2, y + h / 2, sp(7), sp(3)
            local pts = {}
            for i = 0, 9 do
                local ang = -math.pi / 2 + i * math.pi / 5
                local rr = (i % 2 == 0) and r1 or r2
                pts[#pts + 1] = { math.floor(cx0 + math.cos(ang) * rr + 0.5), math.floor(cy0 + math.sin(ang) * rr + 0.5) }
            end
            fillPolygonSafe(pts, th.accent)
        else drawCenteredLabel("*", starX + starW / 2, y + sp(6), th.accent, 9, "bold") end
    else
        drawCenteredLabel("*", starX + starW / 2, y + sp(6), th.muted, 9, "bold")
    end
    addZone(starX, y + sp(3), starW, h - sp(6), function() toggleBookmark(tab and tab.url or "", tab and tab.title or ""); markDirty() end)
    -- меню (три точки)
    drawBox(menuX, y + sp(3), menuW, h - sp(6), sp(4), th.card, true)
    drawBox(menuX, y + sp(3), menuW, h - sp(6), sp(4), th.line, false)
    local mcx = menuX + menuW / 2
    for i = -1, 1 do drawBox(mcx - sp(1), y + h / 2 + i * sp(4) - sp(1), sp(2), sp(2), 0, th.accent, true) end
    addZone(menuX, y + sp(3), menuW, h - sp(6), function() s.menuOpen = not s.menuOpen; s.audioPanelOpen = false; markDirty() end)
    return omniX, omniW
end

local function drawGpuSuggestions(th, x, y, w, s)
    if not (s.focused and s.focusMode == "omni") then return 0 end
    updateSuggestions()
    local sug = s.suggestions
    if #sug == 0 then return 0 end
    local rowH = sp(15)
    local n = math.min(#sug, 5)
    local ph = n * rowH + sp(2)
    drawBox(x, y, w, ph, sp(4), th.panel, true)
    drawBox(x, y, w, ph, sp(4), th.line, false)
    for i = 1, n do
        local it = sug[i]
        local ry = y + sp(1) + (i - 1) * rowH
        if i == s.sugIndex then drawBox(x + sp(1), ry, w - sp(2), rowH, sp(3), th.card, true) end
        drawLabel(clipTextToWidth(gtxt(it.text or ""), math.floor(w * 0.55), 7, "bold"), x + sp(6), ry + sp(3), (i == s.sugIndex) and th.accent or th.fg, 7, "bold")
        drawLabel(clipTextToWidth(gtxt(it.hint or ""), math.floor(w * 0.4), 7), x + math.floor(w * 0.57), ry + sp(3), th.muted, 7)
        local pick = it.text
        addZone(x + sp(1), ry, w - sp(2), rowH, function()
            TextInput.setText(s.field, pick, true)
            A.submitField()
        end)
    end
    return ph
end

local function isVideoSurface(tab)
    if not tab or not tab.page then return false end
    local u = tostring(tab.page.url or "")
    return u:find("asksis://player/", 1, true) ~= nil or u:find("asksis://code/", 1, true) ~= nil or (tab.route and tab.route.kind == "media")
end

local function drawVideoFrameGpu(th, x, y, w, h, s)
    drawBox(x, y, w, h, sp(4), { 8, 7, 9 }, true)
    drawBox(x, y, w, h, sp(4), th.line, false)
    local ms = Media.getState and Media.getState() or {}
    local frame = ms.currentFrame
    local drew = false
    if ms.videoEnabled ~= false and frame then drew = drawGpuFrame(frame, x + sp(2), y + sp(2), w - sp(4), h - sp(4)) end
    if not drew then
        local txt
        if ms.status == "connecting" then txt = spinChar(s.lastNow) .. " Connecting..."
        elseif ms.status == "buffering" then txt = spinChar(s.lastNow) .. " Buffering..."
        elseif ms.status == "error" then txt = "Ошибка: " .. tostring(ms.error or "?")
        elseif ms.status == "playing" or ms.status == "ended" then txt = ms.videoEnabled == false and "Режим только звук (Audio)" or "Ожидание кадров..."
        else txt = "▶ Нажмите «Смотреть» или «Только звук»" end
        drawCenteredLabel(gtxt(clipTextToWidth(txt, w - sp(12), 9, "bold")), x + w / 2, y + h / 2 - sp(5), th.accent, 9, "bold")
    end
    -- мини-подсказка статуса
    if ms.status and ms.status ~= "idle" and ms.status ~= "stopped" then
        local lbl = gtxt((Media.statusLabel and Media.statusLabel() or ms.status) .. (ms.title and (" — " .. tostring(ms.title)) or ""))
        drawLabel(clipTextToWidth(lbl, w - sp(12), 7), x + sp(6), y + h - sp(12), th.muted, 7)
    end
    addZone(x, y, w, h, function()
        if ms.source == "stream" then
            if Media.togglePause then pcall(Media.togglePause) end
            markDirty()
        else
            A.doAction("game_jump", "", currentTab())
        end
    end)
end

local function drawGpuPopups(th, x, y, w, h, s, tab)
    if s.menuOpen then
        local mw, rowH = sp(170), sp(19)
        local items = {
            { "История", function() s.menuOpen = false; A.navigateInput("axis://history") end },
            { "Закладки", function() s.menuOpen = false; A.navigateInput("axis://bookmarks") end },
            { "YouTube: " .. ((s.settings.ytMode == "audio") and "Аудио" or "Видео"), function()
                s.settings.ytMode = (s.settings.ytMode == "audio") and "video" or "audio"; saveSettings(); s.menuOpen = false; setToast("YouTube режим: " .. s.settings.ytMode)
            end },
            { "Скачать .txt", function() s.menuOpen = false; A.doAction("save_txt", "", tab) end },
            { "Настройки", function() s.menuOpen = false; A.navigateInput("axis://settings") end },
            { "Очистить кэш", function() s.menuOpen = false; clearCache() end },
            { "Справка", function() s.menuOpen = false; A.navigateInput("axis://help") end },
        }
        local mh = #items * rowH + sp(8)
        local mx = x + w - mw - sp(6)
        local my = y + sp(4)
        addZone(x, y, w, h, function() s.menuOpen = false; markDirty() end)
        drawBox(mx, my, mw, mh, sp(5), th.panel, true)
        drawBox(mx, my, mw, mh, sp(5), th.accent, false)
        for i, it in ipairs(items) do
            local ry = my + sp(4) + (i - 1) * rowH
            drawLabel(it[1], mx + sp(8), ry + sp(4), th.fg, 8)
            local fn = it[2]
            addZone(mx, ry, mw, rowH, function() fn() end)
        end
    end
    if s.audioPanelOpen then
        local pw, ph = sp(190), sp(86)
        local px = x + w - pw - sp(6)
        local py = y + sp(26)
        local ms = Media.getState and Media.getState() or {}
        addZone(x, y, w, h, function() s.audioPanelOpen = false; markDirty() end)
        drawBox(px, py, pw, ph, sp(5), th.panel, true)
        drawBox(px, py, pw, ph, sp(5), th.accent, false)
        drawLabel("♪ Аудио", px + sp(8), py + sp(5), th.accent, 8, "bold")
        drawLabel(clipTextToWidth(gtxt((Media.statusLabel and Media.statusLabel() or ms.status or "Stopped") .. " — " .. tostring(ms.title or "")), pw - sp(16), 7), px + sp(8), py + sp(16), th.fg, 7)
        drawLabel("Vol " .. tostring(ms.volume or 70) .. "%", px + sp(8), py + sp(28), th.muted, 7)
        local bw, bh, gap = sp(34), sp(17), sp(4)
        local bx = px + sp(8)
        local by1 = py + sp(40)
        local function pbtn(label, fn)
            drawBox(bx, by1, bw, bh, sp(3), th.card, true)
            drawBox(bx, by1, bw, bh, sp(3), th.line, false)
            drawCenteredLabel((label == "pause" and ms.paused) and "Play" or label, bx + bw / 2, by1 + sp(4), th.accent, 7, "bold")
            addZone(bx, by1, bw, bh, function() fn() end)
            bx = bx + bw + gap
        end
        pbtn("Pause", function() if Media.togglePause then Media.togglePause() end; markDirty() end)
        pbtn("Stop", function() stopAllMedia("Остановлено") end)
        pbtn("Vol-", function() if Media.adjustVolume then Media.adjustVolume(-10) end; markDirty() end)
        pbtn("Vol+", function() if Media.adjustVolume then Media.adjustVolume(10) end; markDirty() end)
        bx = px + sp(8)
        local by2 = by1 + bh + sp(4)
        pbtn("Audio/Video", function()
            if Media.toggleAudioVideo then pcall(Media.toggleAudioVideo, { screen = streamScreen() }) end
            setToast("Режим переключён"); markDirty()
        end)
    end
end

function A.render(th, cx, cy, cw, ch)
    local s = ensureState()
    local now = nowMs()
    s.lastNow = now
    s.lastView.mode = "gpu"; s.lastView.cw = cw; s.lastView.ch = ch
    local tab = currentTab()
    if not tab then A.onOpen(); tab = currentTab() end
    local tabH = sp(22)
    local navH = sp(25)
    local progH = math.max(2, sp(2))
    local statusH = sp(14)
    local contX, contW = cx + sp(5), cw - sp(12)
    local contY = cy + tabH + navH + progH + sp(2)
    local contH = ch - tabH - navH - progH - statusH - sp(4)
    if contH < sp(20) then contH = sp(20) end
    -- фон окна
    drawBox(cx, cy, cw, ch, sp(5), th.bg, true)
    -- вкладки
    drawGpuTabBar(th, cx, cy, cw, tabH, s, now)
    -- навигация
    local navY = cy + tabH
    drawBox(cx, navY, cw, navH, 0, th.panel, true)
    local omniX, omniW = drawGpuOmnibox(th, cx + sp(4), navY, cw - sp(8), navH, s, tab)
    -- прогресс-бар
    local progY = navY + navH
    drawBox(cx, progY, cw, progH, 0, th.panel or th.bg, true)
    if tab and tab.loading then
        local elapsed = now - (tab.loadStart or now)
        local frac = clamp(0.15 + elapsed / 2800 * 0.75, 0.12, 0.92)
        drawBox(cx, progY, math.max(2, math.floor(cw * frac)), progH, 0, th.accent, true)
    end
    -- кликабельная область контента (для сброса hover)
    -- Dino / видео резервируют нижнюю часть области
    local page = tab and tab.page
    local isDino = tab and tab.route and tab.route.route == "dino"
    local videoActive = isVideoSurface(tab) and type(Media.getState) == "function" and (function()
        local ms = Media.getState()
        return ms.source == "stream" and (ms.status == "connecting" or ms.status == "buffering" or ms.status == "playing" or ms.currentFrame ~= nil)
    end)()
    local gameH, videoH = 0, 0
    if isDino then gameH = clamp(math.floor(contH * 0.46), sp(64), sp(150)) end
    if videoActive then videoH = clamp(math.floor(contH * 0.5), sp(72), sp(180)) end
    local flowH = contH - gameH - videoH - ((gameH > 0 or videoH > 0) and sp(5) or 0)
    if flowH < sp(16) then flowH = math.max(sp(16), contH) end
    if page then
        local nodes, totalH = layoutGpuNodes(page, tab, contW, th)
        local maxScroll = math.max(0, totalH - flowH)
        tab.maxScrollPx = maxScroll; tab.visiblePx = flowH
        tab.scrollPx = clamp(tonumber(tab.scrollPx) or 0, 0, maxScroll)
        local scrollY = tab.scrollPx
        local drawn = 0
        for _, node in ipairs(nodes) do
            if node.y + node.h > scrollY and node.y < scrollY + flowH then
                local ny = contY + node.y - scrollY
                -- рисуем только если помещается в области контента (без выхода за границы)
                if ny >= contY - 1 and ny + node.h <= contY + flowH + sp(2) then
                    drawGpuNode(node, contX, ny, contW, th, tab, s)
                    drawn = drawn + 1
                end
            end
        end
        -- если всё ещё loading и страница-заглушка: спиннер вкладки уже есть; если контента нет — надпись
        if drawn == 0 and tab.loading then
            drawCenteredLabel(gtxt(spinChar(now) .. " Loading..."), cx + cw / 2, contY + flowH / 2 - sp(5), th.accent, 10, "bold")
        end
        -- скроллбар GPU
        s.sbRect = nil
        if maxScroll > 0 then
            local sbW = sp(4)
            local trackX = cx + cw - sp(8)
            local trackY = contY + sp(2)
            local trackH = math.max(sp(20), flowH - sp(4))
            local thumbH = math.max(sp(14), math.floor(trackH * flowH / (flowH + maxScroll)))
            local thumbY = trackY + math.floor((trackH - thumbH) * (scrollY / maxScroll))
            drawBox(trackX, trackY, sbW, trackH, math.floor(sbW / 2), th.line, true)
            drawBox(trackX, thumbY, sbW, thumbH, math.floor(sbW / 2), th.accent, true)
            local zx, zy = trackX - sp(3), trackY
            addZone(zx, zy, sbW + sp(6), trackH, function(ax, ay)
                -- координаты action: ay в той же системе, что и y зоны
                A.startScrollDrag((tonumber(ay) or 0) - (zy - (ZoneOffsetY or 0)))
            end)
            s.sbRect = { trackY = trackY, trackH = trackH, thumbH = thumbH, thumbY = thumbY, thumbOff = thumbY - trackY }
        end
    end
    -- видео-область
    if videoH > 0 then
        drawVideoFrameGpu(th, contX, contY + contH - videoH, contW, videoH, s)
    end
    -- Dino-область
    if gameH > 0 then
        local dx, dy = contX, contY + contH - gameH
        if Dino.renderGpu then Dino.renderGpu(th, dx + sp(2), dy, contW - sp(4), gameH) end
        addZone(dx, dy, contW, gameH, function() A.doAction("game_jump", "", tab) end)
    end
    -- строка состояния
    local statusY = cy + ch - statusH
    drawBox(cx, statusY, cw, statusH, 0, th.panel, true)
    drawBox(cx, statusY, cw, 1, 0, th.line, true)
    local stTxt = gtxt(statusLine(tab, false))
    drawLabel(clipTextToWidth(stTxt, cw - sp(120), 7), cx + sp(6), statusY + sp(3), (tab and tab.loading) and th.accent or th.muted, 7)
    local right = ""
    if tab then
        local r = tab.route or {}
        if r.kind == "rednet" then right = "Rednet #" .. tostring(r.id or "?")
        elseif r.kind == "wiki_search" or r.kind == "wiki_article" then right = "Wiki API"
        elseif tab.statusText == "Backend" or tab.statusText == "Reader" then right = "Backend" end
    end
    if audioActive() then right = (right ~= "" and (right .. "  ") or "") .. "♪ " .. statusLine(tab, true) end
    if right == "" then
        if Net.httpEnabled and not Net.httpEnabled() then right = "Offline — HTTP disabled" else right = s.settings.backend ~= "" and "Backend" or "Ready" end
    end
    drawLabel(clipTextToWidth(gtxt(right), sp(150), 7), cx + cw - measureLabelWidth(clipTextToWidth(gtxt(right), sp(150), 7), 7) - sp(6), statusY + sp(3), th.muted, 7)
    -- подсказки омнибокса поверх контента
    drawGpuSuggestions(th, contX, contY, contW, s)
    -- попапы
    drawGpuPopups(th, cx, contY, cw, ch - (contY - cy) - statusH, s, tab)
    -- клик по пустому месту? ничего
end

-- ===== Term rendering =====
local function termClip(s, w)
    s = tostring(s or "")
    if w <= 0 then return "" end
    if ulen(s) <= w then return s end
    if w == 1 then return usub(s, 1, 1) end
    return usub(s, 1, w - 1) .. "~"
end

local function termPad(s, w)
    s = termClip(s, w)
    local n = ulen(s)
    if n < w then s = s .. string.rep(" ", w - n) end
    return s
end

local function termFieldText(field, width, focused, placeholder, C)
    width = math.max(1, width)
    local chars = TextInput.chars(TextInput.getText(field))
    local n = #chars
    local text = TextInput.getText(field)
    if n == 0 then
        local txt = placeholder or ""
        if focused then
            local vis = cursorBlinkVisible and cursorBlinkVisible() or true
            txt = txt .. (vis and "_" or " ")
        end
        return termClip(txt, width), C.muted
    end
    local cursor = clamp(tonumber(field.cursor) or (n + 1), 1, n + 1)
    local start = math.max(1, cursor - width + 2)
    local out, col = {}, 0
    local vis = focused and (cursorBlinkVisible and cursorBlinkVisible() or true)
    for i = start, n do
        if col >= width then break end
        if focused and cursor == i and vis then out[#out + 1] = "|"; col = col + 1; if col >= width then break end end
        out[#out + 1] = chars[i]; col = col + 1
    end
    if focused and cursor == n + 1 and col < width and vis then out[#out + 1] = "_" end
    return termClip(table.concat(out), width), C.fg
end

local function buildTermRows(page, tab, width, C, drawIcons)
    local rows = {}
    local s = ensureState()
    local linkNo = 0
    local plainW = math.max(4, width)
    local function add(text, fg, bg, action, arg, desc, zoneX, zoneW)
        rows[#rows + 1] = { text = text, fg = fg or C.fg, bg = bg or C.bg, action = action, arg = arg, desc = desc, zoneX = zoneX, zoneW = zoneW }
    end
    local function addWrapped(text, w, fg, bg, prefix, contPrefix, action, arg)
        local pre = tostring(prefix or "")
        local cpre = tostring(contPrefix or "")
        local lines = Pages.wrapText(text or "", math.max(4, w - ulen(pre)))
        if #lines == 0 then lines = { "" } end
        for i, ln in ipairs(lines) do
            local p = (i == 1) and pre or cpre
            local avail = w - ulen(p)
            local first = (i == 1) and lines[1] or ""
            local txt
            if i == 1 then txt = p .. ln
            else
                -- переразбиваем остаток под ширину с учётом отступа
                local rest = table.concat(lines, " ", i)
                local sub = Pages.wrapText(rest, math.max(4, w - ulen(cpre)))
                txt = cpre .. (sub[1] or "")
                for j = 2, #sub do rows[#rows + 1] = { text = termPad(cpre .. sub[j], w), fg = fg or C.fg, bg = bg or C.bg } end
                break
            end
            add(termPad(txt, w), fg, bg, (i == 1) and action or action, arg)
        end
    end
    -- упрощённый перенос для term: по строкам без сложных отступов
    local function addTextBlock(text, fg, bg, prefix, contPrefix, action, arg, widthOverride)
        local w = widthOverride or plainW
        local pre, cpre = tostring(prefix or ""), tostring(contPrefix or "")
        local avail1 = math.max(4, w - ulen(pre))
        local availN = math.max(4, w - ulen(cpre))
        local lines = Pages.wrapText(text or "", avail1)
        if #lines == 0 then lines = { "" } end
        for i, ln in ipairs(lines) do
            if i == 1 then add(termPad(pre .. ln, w), fg, bg, action, arg)
            else
                local more = Pages.wrapText(ln, availN)
                for _, m in ipairs(more) do add(termPad(cpre .. m, w), fg, bg, action, arg) end
            end
        end
    end
    for _, b in ipairs((page and page.blocks) or {}) do
        local t = b.type
        if t == "heading" then
            if b.level <= 2 then add(termPad("", plainW), C.fg, C.bg) end
            addTextBlock(tostring(b.text or ""), b.level == 1 and C.accent or C.fg, C.bg, b.level == 1 and "" or "", "", nil, nil)
        elseif t == "text" then
            addTextBlock(tostring(b.text or ""), b.muted and C.muted or C.fg, C.bg, "", "", nil, nil)
        elseif t == "quote" then
            addTextBlock(tostring(b.text or ""), C.muted, C.bg, "> ", "> ", nil, nil)
        elseif t == "code" then
            local lines = Pages.wrapText(tostring(b.text or ""), math.max(4, plainW - 4))
            for _, ln in ipairs(lines) do add(termPad("  " .. ln, plainW), C.fg, C.card) end
        elseif t == "list" then
            for i, it in ipairs(b.items or {}) do
                local pre = b.ordered and (tostring(i) .. ". ") or "- "
                addTextBlock(tostring(it), C.fg, C.bg, pre, "  ", nil, nil)
            end
        elseif t == "link" then
            linkNo = linkNo + 1
            local label = tostring(linkNo) .. ". " .. tostring(b.label or b.url or "")
            add(termPad(label, plainW), C.accent, C.card, "navigate", b.url, nil)
            if b.desc and b.desc ~= "" then
                addTextBlock(tostring(b.desc), C.muted, C.bg, "   ", "   ", "navigate", b.url)
            end
        elseif t == "button" then
            local label = "[ " .. tostring(b.label or "?") .. " ]"
            add(termPad(label, plainW), C.accent, C.card, b.action, b.arg)
        elseif t == "row" then
            for _, it in ipairs(b.items or {}) do
                if it.type == "link" then
                    linkNo = linkNo + 1
                    add(termPad(tostring(linkNo) .. ". " .. tostring(it.label or it.url), plainW), C.accent, C.card, "navigate", it.url)
                else
                    add(termPad("[ " .. tostring(it.label or "?") .. " ]", plainW), C.accent, C.card, it.action or "navigate", it.arg or "")
                end
            end
        elseif t == "input" then
            local id = b.id or ""
            local editing = s.focused and s.focusMode == "input" and s.inputId == id
            local val = tab and tab.inputVals and tab.inputVals[id]
            if val == nil then val = b.value or "" end
            if editing then
                local txt, fg = termFieldText(s.field, plainW - 2, true, b.placeholder or "", C)
                add(termPad("[" .. txt .. "]", plainW), fg, C.card, "input", id, b)
            else
                local show = (val ~= nil and val ~= "") and tostring(val) or tostring(b.placeholder or "")
                local fg = (val ~= nil and val ~= "") and C.fg or C.muted
                add(termPad("[" .. termClip(show, plainW - 2) .. "]", plainW), fg, C.card, "input", id, b)
            end
        elseif t == "kv" then
            for _, it in ipairs(b.items or {}) do
                addTextBlock(tostring(it.k or "") .. ": " .. tostring(it.v or ""), C.fg, C.bg, "- ", "  ", nil, nil)
            end
        elseif t == "color_swatch" then
            local hx = tostring(b.hex or "#FF5000")
            add(termPad("  " .. hx .. (b.label and ("  " .. tostring(b.label)) or ""), plainW), C.bg, C.accent)
        elseif t == "hr" then
            add(termPad(string.rep("-", plainW), plainW), C.line, C.bg)
        end
    end
    if #rows == 0 then add(termPad("(empty)", plainW), C.muted, C.bg) end
    return rows
end

local function drawTermVideo(put, x, y, w, h, C, s)
    local ms = Media.getState and Media.getState() or {}
    local frame = ms.currentFrame
    for r = 1, h do put(x, y + r - 1, string.rep(" ", w), C.fg, C.bg) end
    if ms.videoEnabled ~= false and type(frame) == "table" and frame.fmt == "palette" and type(frame.rows) == "table" then
        local fh = math.max(1, #frame.rows)
        for r = 1, h do
            local srcRow = frame.rows[clamp(math.floor((r - 1) * fh / h) + 1, 1, fh)]
            if type(srcRow) == "string" then
                local fw = #srcRow
                for c = 1, w do
                    local ci = clamp(math.floor((c - 1) * fw / w) + 1, 1, fw)
                    local ch = srcRow:sub(ci, ci):lower()
                    if ch:match("^[0-9a-f]$") then put(x + c - 1, y + r - 1, " ", ch, ch) end
                end
            end
        end
    else
        local txt
        if ms.status == "connecting" then txt = spinChar(s.lastNow) .. " Connecting..."
        elseif ms.status == "buffering" then txt = spinChar(s.lastNow) .. " Buffering..."
        elseif ms.status == "error" then txt = "Error: " .. tostring(ms.error or "?")
        else txt = ms.videoEnabled == false and "Audio only" or "Press Watch/Audio" end
        local yy = y + math.floor(h / 2)
        put(x + math.max(0, math.floor((w - ulen(txt)) / 2)), yy, termClip(txt, w), C.accent, C.bg)
    end
end

function A.renderTerm(tw, th, put, zone, clip, C)
    local s = ensureState()
    local now = nowMs()
    s.lastNow = now
    local compact = (tw <= 34) or (th <= 17)
    s.lastView.mode = compact and "pocket" or "term"
    s.lastView.tw = tw; s.lastView.th = th
    local top = 4
    if th - top < 6 then return end
    -- очистка области приложения
    for y = top, th - 1 do put(1, y, string.rep(" ", tw), C.fg, C.bg) end
    local tab = currentTab()
    if not tab then return end
    local mode = s.lastView.mode
    local tabRow, navRow, progRow, contentTop, contentBottom, statusRow
    local maxTabs = compact and 1 or 3
    -- ===== Вкладки =====
    if compact then
        tabRow = top; navRow = top + 1
        contentTop = top + 2; statusRow = th - 1; contentBottom = statusRow - 1; progRow = nil
        local n = #s.tabs
        local cur = clamp(s.active, 1, math.max(1, n))
        local counter = tostring(cur) .. "/" .. tostring(math.max(1, n))
        put(1, tabRow, termClip(counter, 3), C.accent, C.card)
        zone(1, tabRow, math.min(3, #counter), 1, function()
            if #s.tabs > 1 then s.tabsMenuOpen = not s.tabsMenuOpen; s.menuOpen = false; markDirty() else s.tabsMenuOpen = not s.tabsMenuOpen; markDirty() end
        end)
        local mediaOn = audioActive()
        local audioW = mediaOn and 3 or 0
        local plusX = tw - 2
        local closeX = tw
        local audioX = plusX - audioW - 1
        local titleX = 5
        local titleW = math.max(3, audioX - titleX)
        local spin = tab.loading and (spinChar(now) .. " ") or ""
        put(titleX, tabRow, termPad(termClip(spin .. tostring(tab.title or "New Tab"), titleW), titleW), C.fg, C.bg)
        zone(titleX, tabRow, titleW, 1, function()
            if #s.tabs > 1 then s.tabsMenuOpen = not s.tabsMenuOpen; markDirty() end
        end)
        if mediaOn then
            put(audioX, tabRow, "[~]", C.accent, C.card)
            zone(audioX, tabRow, 3, 1, function() s.audioPanelOpen = not s.audioPanelOpen; markDirty() end)
        end
        put(tw - 3, tabRow, "+", C.accent, C.card)
        zone(tw - 3, tabRow, 1, 1, function() addNewTab() end)
        put(closeX, tabRow, "x", C.muted, C.card)
        zone(closeX, tabRow, 1, 1, function() closeTabAtIndex(s.active) end)
    else
        tabRow = top; navRow = top + 1; progRow = top + 2
        contentTop = top + 3; statusRow = th - 1; contentBottom = statusRow - 1
        local audioW = audioActive() and 3 or 0
        local plusW = 3
        local tabs = s.tabs
        local maxT = 3
        local vis = math.min(#tabs, maxT)
        local startIdx = 1
        if #tabs > maxT then startIdx = clamp(s.active - 1, 1, #tabs - maxT + 1); vis = maxT end
        local areaW = tw - plusW - audioW
        local tabW = math.floor(areaW / math.max(1, vis))
        for i = 0, vis - 1 do
            local idx = startIdx + i
            local t = tabs[idx]
            if t then
                local tx = i * tabW + 1
                local active = (idx == s.active)
                local closeW = 2
                local spin = t.loading and (spinChar(now) .. " ") or ""
                local txt = termClip(spin .. tostring(t.title or "New Tab"), tabW - closeW - 1)
                put(tx, tabRow, termPad(txt, tabW - closeW), active and C.bg or C.muted, active and C.accent or C.card)
                put(tx + tabW - closeW, tabRow, " x", active and C.bg or C.muted, active and C.accent or C.card)
                local idxRef = idx
                zone(tx, tabRow, tabW - closeW, 1, function() if s.active ~= idxRef then s.active = idxRef; blurField(); syncOmniFromTab(); markDirty() end end)
                zone(tx + tabW - closeW, tabRow, closeW, 1, function() closeTabAtIndex(idxRef) end)
            end
        end
        local plusX = areaW + 1
        put(plusX, tabRow, "[+]", C.accent, C.card)
        zone(plusX, tabRow, 3, 1, function() addNewTab() end)
        if audioActive() then
            put(tw - 2, tabRow, "[~]", C.accent, C.card)
            zone(tw - 2, tabRow, 3, 1, function() s.audioPanelOpen = not s.audioPanelOpen; markDirty() end)
        end
    end
    -- ===== Навигация + омнибокс =====
    local bw = compact and 1 or 2
    local bx = 1
    local function tbtn(label, enabled, fn, active)
        put(bx, navRow, termPad(label, bw), enabled and (active and C.bg or C.accent) or C.muted, active and C.accent or C.card)
        zone(bx, navRow, bw, 1, fn)
        bx = bx + bw
    end
    tbtn("<", tab and #tab.back > 0, function() A.goBack() end)
    tbtn(">", tab and #tab.fwd > 0, function() A.goForward() end)
    if tab.loading then tbtn("X", true, function() A.reload(tab) end, true)
    else tbtn("R", true, function() A.reload(tab) end) end
    tbtn("H", true, function() A.home() end)
    -- правые кнопки
    local menuW = compact and 1 or 2
    local starW = 1
    local menuX = tw - menuW + 1
    local starX = menuX - starW
    local omniX = bx + 1
    local omniW = math.max(4, starX - omniX)
    if compact then omniW = math.max(4, starX - omniX - 1) end
    local focusedOmni = s.focused and s.focusMode == "omni"
    if focusedOmni then
        local txt, fg = termFieldText(s.field, omniW - 1, true, "Поиск/адрес", C)
        put(omniX, navRow, termPad(txt, omniW), fg, C.bg)
    else
        local url = tab.url or ""
        local show = url ~= "" and url or "Поиск или адрес..."
        put(omniX, navRow, termPad(termClip(show, omniW), omniW), url ~= "" and C.fg or C.muted, C.bg)
    end
    zone(omniX, navRow, omniW, 1, function() A.focusOmnibox() end)
    local bmed = isBookmarked(tab.url or "")
    put(starX, navRow, "*", bmed and C.accent or C.muted, C.card)
    zone(starX, navRow, starW, 1, function() toggleBookmark(tab.url or "", tab.title or ""); markDirty() end)
    put(menuX, navRow, compact and "M" or " :", C.accent, C.card)
    zone(menuX, navRow, menuW, 1, function() s.menuOpen = not s.menuOpen; s.audioPanelOpen = false; markDirty() end)
    -- ===== Контент =====
    local availRows = contentBottom - contentTop + 1
    local availW = compact and tw or (tw - 1)
    local rows = buildTermRows(tab.page, tab, availW, C)
    local isDino = tab.route and tab.route.route == "dino"
    local videoActive = isVideoSurface(tab) and type(Media.getState) == "function" and (function()
        local ms = Media.getState(); return ms.source == "stream" and (ms.status == "connecting" or ms.status == "buffering" or ms.status == "playing" or ms.currentFrame ~= nil)
    end)()
    local gameRows = 0
    if isDino and availRows >= 8 then gameRows = clamp(math.floor(availRows * 0.42), 3, 6) end
    local videoRows = 0
    if videoActive and availRows >= 8 then videoRows = clamp(math.floor(availRows * 0.45), 3, 7) end
    local pageRows = math.max(1, availRows - gameRows - videoRows)
    local maxScroll = math.max(0, #rows - pageRows)
    tab.maxScrollRow = maxScroll; tab.visibleRows = pageRows
    tab.scrollRow = clamp(tonumber(tab.scrollRow) or 0, 0, maxScroll)
    local scroll = tab.scrollRow
    for i = 1, pageRows do
        local row = rows[scroll + i]
        local ry = contentTop + i - 1
        if row then
            put(1, ry, termPad(row.text, availW), row.fg, row.bg)
            if row.action then
                local act, arg, ref = row.action, row.arg, row.desc
                zone(1, ry, availW, 1, function()
                    if act == "input" then focusInput(ref)
                    else A.doAction(act, arg, tab) end
                end)
            end
        else
            put(1, ry, string.rep(" ", availW), C.fg, C.bg)
        end
    end
    -- видео/дино в нижней части
    local bottomY = contentTop + pageRows
    if videoRows > 0 then
        drawTermVideo(put, compact and 1 or 2, bottomY, availW, videoRows, C, s)
        zone(1, bottomY, availW, videoRows, function() s.audioPanelOpen = not s.audioPanelOpen; markDirty() end)
    end
    if gameRows > 0 then
        if Dino.renderTerm then Dino.renderTerm(put, termClip, compact and 1 or 2, bottomY, availW, gameRows, C, zone) end
    end
    -- ===== Прогресс/подсказки/меню (wide) =====
    if progRow then
        if focusedOmni then
            updateSuggestions()
            local sug = s.suggestions
            if #sug > 0 then
                local n = math.min(#sug, 5)
                for i = 1, n do
                    local ry = progRow + i - 1
                    if ry <= contentBottom then
                        local it = sug[i]
                        local txt = termPad(termClip(it.text .. "  " .. (it.hint or ""), tw), tw)
                        put(1, ry, txt, (i == s.sugIndex) and C.bg or C.fg, (i == s.sugIndex) and C.accent or C.card)
                        local pick = it.text
                        zone(1, ry, tw, 1, function()
                            TextInput.setText(s.field, pick, true); A.submitField()
                        end)
                    end
                end
            else
                put(1, progRow, tab.loading and termPad(string.rep("=", math.min(tw, 12)), tw) or string.rep("-", tw), tab.loading and C.accent or C.line, C.bg)
            end
        elseif tab.loading then
            local elapsed = now - (tab.loadStart or now)
            local frac = clamp(0.15 + elapsed / 2800 * 0.75, 0.12, 0.92)
            local filled = math.max(1, math.floor(tw * frac))
            put(1, progRow, string.rep("=", filled) .. string.rep("-", tw - filled), C.accent, C.bg)
        else
            put(1, progRow, string.rep("-", tw), C.line, C.bg)
        end
    end
    -- ===== Всплывающие меню/панели (перекрывают контент) =====
    if s.menuOpen then
        local items = {
            { "История", function() s.menuOpen = false; A.navigateInput("axis://history") end },
            { "Закладки", function() s.menuOpen = false; A.navigateInput("axis://bookmarks") end },
            { "YouTube: " .. ((s.settings.ytMode == "audio") and "Audio" or "Video"), function() s.settings.ytMode = (s.settings.ytMode == "audio") and "video" or "audio"; saveSettings(); s.menuOpen = false; setToast("YouTube: " .. s.settings.ytMode) end },
            { "Скачать .txt", function() s.menuOpen = false; A.doAction("save_txt", "", tab) end },
            { "Настройки", function() s.menuOpen = false; A.navigateInput("axis://settings") end },
            { "Очистить кэш", function() s.menuOpen = false; clearCache() end },
            { "Справка", function() s.menuOpen = false; A.navigateInput("axis://help") end },
        }
        local mw = math.min(tw, compact and 20 or 26)
        local mx = math.max(1, tw - mw + 1)
        local my = contentTop
        local mh = math.min(#items + 1, contentBottom - contentTop + 1)
        zone(1, contentTop - 1, tw, contentBottom - contentTop + 2, function() s.menuOpen = false; markDirty() end)
        for i = 1, mh do
            local ry = my + i - 1
            if i <= #items then
                local it = items[i]
                put(mx, ry, termPad(termClip(it[1], mw - 2), mw), C.accent, C.panel)
                local fn = it[2]
                zone(mx, ry, mw, 1, function() fn() end)
            else
                put(mx, ry, termPad("", mw), C.muted, C.panel)
            end
        end
    end
    if s.tabsMenuOpen then
        local my = contentTop + 1
        zone(1, contentTop, tw, contentBottom - contentTop + 1, function() s.tabsMenuOpen = false; markDirty() end)
        for i, t in ipairs(s.tabs) do
            local ry = my + i - 1
            if ry > contentBottom then break end
            local mark = (i == s.active) and ">" or " "
            local txt = termPad(termClip(mark .. tostring(i) .. ". " .. tostring(t.title or "New Tab"), tw - 3) .. " x", tw)
            put(1, ry, txt, (i == s.active) and C.bg or C.fg, (i == s.active) and C.accent or C.panel)
            local idxRef = i
            zone(1, ry, tw - 2, 1, function() s.active = idxRef; s.tabsMenuOpen = false; blurField(); syncOmniFromTab(); markDirty() end)
            zone(tw - 1, ry, 2, 1, function() closeTabAtIndex(idxRef); s.tabsMenuOpen = (#s.tabs > 1) end)
        end
    end
    if s.audioPanelOpen then
        local ms = Media.getState and Media.getState() or {}
        local py = contentBottom - 2
        if py < contentTop then py = contentTop end
        zone(1, contentTop, tw, contentBottom - contentTop + 1, function() s.audioPanelOpen = false; markDirty() end)
        local line1 = "[~] " .. termClip((Media.statusLabel and Media.statusLabel() or tostring(ms.status or "Stopped")) .. " " .. tostring(ms.title or ""), tw - 2)
        put(1, py, termPad(line1, tw), C.accent, C.panel)
        zone(1, py, tw, 1, function() end)
        local by = math.min(contentBottom, py + 1)
        local controls = { {"Pause", function() if Media.togglePause then Media.togglePause() end; markDirty() end},
            {"Stop", function() stopAllMedia("Остановлено") end},
            {"Vol-", function() if Media.adjustVolume then Media.adjustVolume(-10) end; markDirty() end},
            {"Vol+", function() if Media.adjustVolume then Media.adjustVolume(10) end; markDirty() end},
            {"A/V", function() if Media.toggleAudioVideo then pcall(Media.toggleAudioVideo, { screen = streamScreen() }) end; markDirty() end} }
        local cx = 1
        for _, c in ipairs(controls) do
            local w = math.min(#c[1] + 2, math.max(1, tw - cx + 1 - (#controls * 2)))
            if cx + w - 1 <= tw then
                put(cx, by, termPad(" " .. c[1], w + 1), C.accent, C.card)
                local fn = c[2]
                zone(cx, by, w + 1, 1, function() fn() end)
                cx = cx + w + 2
            end
        end
        if py + 2 <= contentBottom then
            put(1, py + 2, termPad("Vol " .. tostring(ms.volume or 70) .. "%  " .. termClip(tostring(ms.error or ""), tw - 12), tw), C.muted, C.panel)
        end
    end
    -- ===== Компактные подсказки омнибокса поверх контента (Pocket) =====
    if compact and focusedOmni then
        updateSuggestions()
        local sug = s.suggestions
        if #sug > 0 then
            zone(1, contentTop, tw, contentBottom - contentTop + 1, function() end)
            local rowsVis = math.min(#sug, 5, contentBottom - contentTop + 1)
            for i = 1, rowsVis do
                local ry = contentTop + i - 1
                local it = sug[i]
                local txt = termPad(termClip(it.text .. "  " .. (it.hint or ""), tw), tw)
                put(1, ry, txt, (i == s.sugIndex) and C.bg or C.fg, (i == s.sugIndex) and C.accent or C.card)
                local pick = it.text
                zone(1, ry, tw, 1, function()
                    TextInput.setText(s.field, pick, true); A.submitField()
                end)
            end
        end
    end
    -- ===== Строка состояния =====
    local st = statusLine(tab, compact or mode == "pocket")
    if audioActive() and not compact then st = st .. "  [~ " .. (Media.statusLabel and Media.statusLabel() or "") .. "]" end
    put(1, statusRow, termPad(st, tw), (tab and tab.loading) and C.accent or C.muted, C.panel or C.bg)
end

return A
