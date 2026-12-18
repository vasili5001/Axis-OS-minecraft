-- axis/store.lua — Магазин приложений (Store) и запуск пользовательских .lua из /apps/.
-- Каталог: /store/catalog.json (fallback — встроенный список ниже).
-- Все сетевые/файловые/периферийные операции обёрнуты в pcall; пользовательские
-- приложения запускаются через term.redirect на виртуальный терминал и pcall,
-- поэтому ошибка скачанного скрипта не роняет Axis 1.

local S = {}

S.appId = "store"
S.runtime = {}
S.consoleRuntime = nil
S.pending = nil
S.userDefs = {}
S._userIds = nil
S._catalog = nil

local DEFAULT_CATALOG = {
    {
        id = "hello",
        name = "Hello Axis",
        description = "Simple greeting demo app",
        category = "utilities",
        source = "store/apps/hello.lua",
    },
    {
        id = "sysinfo",
        name = "System Info",
        description = "Shows computer ID, time and loaded modules",
        category = "system",
        source = "store/apps/sysinfo.lua",
    },
    {
        id = "guess",
        name = "Guess Number",
        description = "Small number guessing game",
        category = "games",
        source = "store/apps/guess.lua",
    },
}

local function sanitizeId(raw, fallback)
    local s = tostring(raw or ""):lower():gsub("[^%w_%-]+", "_"):gsub("^_+", ""):gsub("_+$", ""):gsub("_+", "_")
    if s == "" then s = tostring(fallback or "app") end
    if #s > 32 then s = s:sub(1, 32) end
    return s
end

local function ensureAppsDir()
    pcall(function()
        if type(fs) == "table" and type(fs.exists) == "function" and not fs.exists("apps") then
            fs.makeDir("apps")
        end
    end)
end

local function readTextFile(path)
    local ok, data = pcall(function()
        local f = assert(fs.open(path, "r"))
        local raw = f.readAll()
        f.close()
        return raw
    end)
    if ok and type(data) == "string" then return data end
    return nil
end

local function writeTextFile(path, text)
    ensureAppsDir()
    local ok = pcall(function()
        local f = assert(fs.open(path, "w"))
        f.write(tostring(text or ""))
        f.close()
    end)
    return ok
end

-- ===== Загрузка приложений: /apps/*.lua и /Axis-App/<Name>/ =====

local function listDiskMounts()
    local disks = {}
    local okM, mounts = pcall(function()
        if type(fs) == "table" and type(fs.getMounts) == "function" then return fs.getMounts() end
    end)
    if okM and type(mounts) == "table" then
        for _, m in ipairs(mounts) do
            local name = tostring(m)
            if name:match("^disk%d*$") then disks[name] = true end
        end
    end
    for i = 0, 5 do
        local name = (i == 0) and "disk" or ("disk" .. tostring(i))
        local okE, exists = pcall(fs.exists, name)
        local okD, isDir = pcall(fs.isDir, name)
        if okE and exists and okD and isDir then disks[name] = true end
    end
    local out = {}
    for name in pairs(disks) do out[#out + 1] = name end
    table.sort(out)
    return out
end

local function readJSONPath(path)
    if type(Functionality) == "table" and type(Functionality.readJSON) == "function" then
        local ok, data = pcall(Functionality.readJSON, path)
        if ok and type(data) == "table" then return data end
    end
    local raw = readTextFile(path)
    if type(raw) == "string" and raw ~= "" and type(textutils) == "table"
        and type(textutils.unserialiseJSON) == "function" then
        local ok, data = pcall(textutils.unserialiseJSON, raw)
        if ok and type(data) == "table" then return data end
    end
    return nil
end

local function harnessFs()
    if type(TEST) == "table" and type(TEST.fsState) == "table" then return TEST.fsState end
    return nil
end

local function normVPath(path)
    return tostring(path or ""):gsub("\\", "/"):gsub("/+", "/"):gsub("^/", ""):gsub("/$", "")
end

local function isDirPath(path)
    local ok, isDir = pcall(fs.isDir, path)
    if ok and isDir then return true end
    local h = harnessFs()
    if h then
        local p = normVPath(path)
        if h.dirs and h.dirs[p] == true then return true end
        local prefix = p .. "/"
        if type(h.files) == "table" then
            for fp in pairs(h.files) do
                if tostring(fp):sub(1, #prefix) == prefix then return true end
            end
        end
    end
    return false
end

local function dirItems(path)
    local ok, list = pcall(fs.list, path)
    if ok and type(list) == "table" and #list > 0 then return list end
    local h = harnessFs()
    if h then
        local p = normVPath(path)
        local prefix = (p == "") and "" or (p .. "/")
        local out, seen = {}, {}
        if type(h.files) == "table" then
            for fp in pairs(h.files) do
                local fpStr = tostring(fp)
                if fpStr:sub(1, #prefix) == prefix then
                    local rest = fpStr:sub(#prefix + 1)
                    local name = rest:match("^([^/]+)")
                    if name and not seen[name] then seen[name] = true; out[#out + 1] = name end
                end
            end
        end
        if type(h.dirs) == "table" then
            for dp in pairs(h.dirs) do
                local dpStr = tostring(dp)
                if dpStr ~= p and dpStr:sub(1, #prefix) == prefix then
                    local rest = dpStr:sub(#prefix + 1)
                    local name = rest:match("^([^/]+)")
                    if name and not seen[name] then seen[name] = true; out[#out + 1] = name end
                end
            end
        end
        table.sort(out)
        if #out > 0 then return out end
    end
    if ok and type(list) == "table" then return list end
    return {}
end

local function sanitizeAxisId(raw, fallback)
    local s = tostring(raw or "")
    if type(Tactility) == "table" and type(Tactility.translit) == "function" then
        local ok, tr = pcall(Tactility.translit, s)
        if ok and type(tr) == "string" and tr ~= "" then s = tr end
    end
    s = s:lower():gsub("[^%w_%-]+", "_"):gsub("^_+", ""):gsub("_+$", ""):gsub("_+", "_")
    if s == "" then s = sanitizeId(fallback or "app", "app") end
    if #s > 40 then s = s:sub(1, 40) end
    return s
end

local function shortTitle(s)
    s = tostring(s or "")
    if type(utf8Sub) == "function" then
        local ok, res = pcall(utf8Sub, s, 1, 12)
        if ok and type(res) == "string" then return res end
    end
    if #s > 12 then return s:sub(1, 12) end
    return s
end

local function pickManifestTitle(m, folderName)
    local en, ru
    local function takeString(v)
        if type(v) == "string" and v ~= "" then return v end
        return nil
    end
    local function takeTable(v)
        if type(v) ~= "table" then return nil, nil end
        local e = takeString(v.en) or takeString(v.default) or takeString(v.name)
        local r = takeString(v.ru) or takeString(v.default) or e
        return e, r
    end
    for _, key in ipairs({ "title", "name", "label" }) do
        local v = m[key]
        if type(v) == "table" then
            local e, r = takeTable(v)
            en = en or e; ru = ru or r
        else
            local s = takeString(v)
            if s then en = en or s; ru = ru or s end
        end
    end
    for _, key in ipairs({ "title_en", "name_en", "label_en" }) do
        local s = takeString(m[key]); if s then en = en or s end
    end
    for _, key in ipairs({ "title_ru", "name_ru", "label_ru" }) do
        local s = takeString(m[key]); if s then ru = ru or s end
    end
    en = en or ru or tostring(folderName or "App")
    ru = ru or en
    return en, ru
end

local function chooseManifestFile(dir, folderName)
    local candidates = {}
    local wanted = ("+" .. tostring(folderName) .. ".json"):lower()
    for _, name in ipairs(dirItems(dir)) do
        local low = tostring(name):lower()
        if low:sub(1, 1) == "+" and low:match("%.json$") then
            candidates[#candidates + 1] = { name = tostring(name), score = (low == wanted) and 0 or 1 }
        end
    end
    for _, name in ipairs(dirItems(dir)) do
        local low = tostring(name):lower()
        if low == "app.json" then
            candidates[#candidates + 1] = { name = tostring(name), score = 2 }
        elseif low == "manifest.json" then
            candidates[#candidates + 1] = { name = tostring(name), score = 3 }
        end
    end
    table.sort(candidates, function(a, b)
        if a.score == b.score then return a.name:lower() < b.name:lower() end
        return a.score < b.score
    end)
    if candidates[1] then return dir .. "/" .. candidates[1].name end
    return nil
end

local function hasParentPath(rel)
    for part in tostring(rel or ""):gmatch("[^/]+") do
        if part == ".." then return true end
    end
    return false
end

local function resolveManifestEntry(dir, manifest, folderName, id)
    local raw = manifest.entry or manifest.main or manifest.script or manifest.file
        or manifest.entryFile or manifest.entry_file or manifest.entrypoint
    if type(raw) == "table" then raw = raw.path or raw.file or raw[1] end
    if type(raw) == "string" and raw ~= "" then
        local rawTrim = raw:gsub("^%s+", ""):gsub("%s+$", ""):gsub("\\", "/")
        if rawTrim:sub(1, 1) == "/" then
            local rootPath = rawTrim:gsub("^/+", "")
            if not rootPath:lower():match("%.lua$") then rootPath = rootPath .. ".lua" end
            local okR, existsR = pcall(fs.exists, rootPath)
            local okRD, isDirR = pcall(fs.isDir, rootPath)
            if okR and existsR and not (okRD and isDirR) and not hasParentPath(rootPath) then
                return rootPath, rootPath
            end
        end
        local rel = rawTrim:gsub("^/+", ""):gsub("^%./+", "")
        if rel ~= "" and not hasParentPath(rel) then
            if not rel:lower():match("%.lua$") then rel = rel .. ".lua" end
            local full = dir .. "/" .. rel
            local okE, exists = pcall(fs.exists, full)
            local okD, isDir = pcall(fs.isDir, full)
            if okE and exists and not (okD and isDir) then return full, rel end
        end
        return nil
    end
    local defaults = { "main.lua", "app.lua", "init.lua", tostring(folderName) .. ".lua", tostring(id) .. ".lua" }
    for _, rel in ipairs(defaults) do
        local full = dir .. "/" .. rel
        local okE, exists = pcall(fs.exists, full)
        local okD, isDir = pcall(fs.isDir, full)
        if okE and exists and not (okD and isDir) then return full, rel end
    end
    local files = dirItems(dir)
    local luaFiles = {}
    for _, name in ipairs(files) do
        local low = tostring(name):lower()
        if low:match("%.lua$") then
            local full = dir .. "/" .. tostring(name)
            local okD, isDir = pcall(fs.isDir, full)
            if not (okD and isDir) then luaFiles[#luaFiles + 1] = tostring(name) end
        end
    end
    table.sort(luaFiles, function(a, b) return a:lower() < b:lower() end)
    if luaFiles[1] then return dir .. "/" .. luaFiles[1], luaFiles[1] end
    return nil
end

local function collectAxisManifests(used)
    local roots = { { path = "Axis-App", mount = nil } }
    for _, mount in ipairs(listDiskMounts()) do
        roots[#roots + 1] = { path = mount .. "/Axis-App", mount = mount }
    end
    local found = {}
    for _, root in ipairs(roots) do
        if isDirPath(root.path) then
            local folders = {}
            for _, name in ipairs(dirItems(root.path)) do
                local full = root.path .. "/" .. tostring(name)
                if isDirPath(full) then folders[#folders + 1] = tostring(name) end
            end
            table.sort(folders, function(a, b) return a:lower() < b:lower() end)
            for _, folderName in ipairs(folders) do
                local dir = root.path .. "/" .. folderName
                local manifestPath = chooseManifestFile(dir, folderName)
                if manifestPath then
                    local manifest = readJSONPath(manifestPath)
                    if type(manifest) == "table" then
                        local id = sanitizeAxisId(manifest.id or manifest.appId or folderName, folderName)
                        if id ~= "" and not used[id] then
                            local entryPath, entryRel = resolveManifestEntry(dir, manifest, folderName, id)
                            if entryPath then
                                local titleEn, titleRu = pickManifestTitle(manifest, folderName)
                                local icon = manifest.icon
                                if type(icon) ~= "string" or icon == "" then icon = "terminal" end
                                local termIcon = manifest.termIcon
                                if type(termIcon) ~= "string" or termIcon == "" then
                                    termIcon = "(*)"
                                end
                                local description = manifest.description or manifest.desc or ""
                                used[id] = true
                                local def = {
                                    id = id,
                                    title = titleEn,
                                    label = titleRu,
                                    icon = icon,
                                    termIcon = termIcon,
                                    description = tostring(description),
                                    axisApp = true,
                                    external = true,
                                    manifest = true,
                                    dir = dir,
                                    appDir = dir,
                                    userPath = entryPath,
                                    entry = entryRel,
                                    manifestPath = manifestPath,
                                    mount = root.mount,
                                    manifestData = manifest,
                                }
                                found[#found + 1] = {
                                    def = def,
                                    titleEn = titleEn, titleRu = titleRu,
                                    manifest = manifest,
                                }
                            end
                        end
                    end
                end
            end
        end
    end
    return found
end

local function registerExternalNames(id, titleEn, titleRu)
    if type(Design) ~= "table" then return end
    local en = tostring(titleEn or titleRu or id)
    local ru = tostring(titleRu or titleEn or id)
    if type(Design.appNames) == "table" then
        Design.appNames[id] = { ru = ru, en = en }
    end
    if type(Design.appShortNames) == "table" then
        Design.appShortNames[id] = { ru = shortTitle(ru), en = shortTitle(en) }
    end
end

function S.appIdForFile(fileName)
    local base = tostring(fileName or ""):gsub("%.lua$", "")
    return "user_" .. sanitizeId(base, "app")
end

function S.isUserApp(id)
    if not S._userIds then pcall(S.refreshApps) end
    return S.userDefs[tostring(id or "")] ~= nil
end

function S.isAxisApp(id)
    if not S._userIds then pcall(S.refreshApps) end
    return S.manifestDefs[tostring(id or "")] ~= nil
end

S.isManifestApp = S.isAxisApp

function S.refreshApps()
    if type(appDefs) ~= "table" then return 0 end
    local oldIds = S._userIds or {}
    local oldSet = {}
    for _, id in ipairs(oldIds) do oldSet[id] = true end
    for i = #appDefs, 1, -1 do
        local def = appDefs[i]
        if type(def) == "table" and (def.userApp or def.axisApp or def.external) then
            table.remove(appDefs, i)
        end
    end
    if type(Design) == "table" then
        for _, id in ipairs(oldIds) do
            if type(Design.appNames) == "table" then Design.appNames[id] = nil end
            if type(Design.appShortNames) == "table" then Design.appShortNames[id] = nil end
        end
    end
    S.userDefs = {}
    S.manifestDefs = {}
    S.axisAppList = {}
    S._userIds = {}
    S._manifestIds = {}
    local used = {}
    for _, def in ipairs(appDefs) do
        if type(def) == "table" and type(def.id) == "string" then used[def.id] = true end
    end

    -- 1) Пользовательские /apps/*.lua (как и раньше: id user_<имя>)
    local files = {}
    for _, name in ipairs(dirItems("apps")) do
        if tostring(name):lower():match("%.lua$") then
            local full = "apps/" .. tostring(name)
            local isDir = false
            pcall(function() isDir = fs.isDir(full) end)
            if not isDir then files[#files + 1] = tostring(name) end
        end
    end
    table.sort(files, function(a, b) return a:lower() < b:lower() end)
    local legacyCount = 0
    for _, name in ipairs(files) do
        local id = S.appIdForFile(name)
        local n = 2
        while used[id] do
            id = S.appIdForFile(name) .. "_" .. tostring(n)
            n = n + 1
        end
        used[id] = true
        legacyCount = legacyCount + 1
        local title = name:gsub("%.lua$", "")
        local def = {
            id = id, title = title, label = title,
            icon = "terminal", termIcon = "(*)",
            userApp = true, userPath = "apps/" .. name,
        }
        appDefs[#appDefs + 1] = def
        S._userIds[#S._userIds + 1] = id
        S.userDefs[id] = def
        registerExternalNames(id, title, title)
    end

    -- 2) Манифесты Axis-App из /Axis-App/<Name>/ и /disk/Axis-App/<Name>/
    local manifests = collectAxisManifests(used)
    for _, item in ipairs(manifests) do
        local def = item.def
        appDefs[#appDefs + 1] = def
        S._userIds[#S._userIds + 1] = def.id
        S._manifestIds[#S._manifestIds + 1] = def.id
        S.userDefs[def.id] = def
        S.manifestDefs[def.id] = def
        S.axisAppList[#S.axisAppList + 1] = def
        registerExternalNames(def.id, item.titleEn, item.titleRu)
    end

    -- Закрыть окна внешних приложений, файлы которых были удалены
    if type(state) == "table" and type(state.openWins) == "table" and type(closeApp) == "function" then
        local keep = {}
        for _, id in ipairs(S._userIds) do keep[id] = true end
        for i = #state.openWins, 1, -1 do
            local id = state.openWins[i]
            if type(id) == "string" and oldSet[id] and not keep[id] then
                pcall(closeApp, id)
            end
        end
    end
    local sigParts = {}
    for _, id in ipairs(S._userIds) do
        local d = S.userDefs[id]
        if d then
            sigParts[#sigParts + 1] = table.concat({
                tostring(id), tostring(d.userPath or ""), tostring(d.title or ""),
                tostring(d.dir or ""), tostring(d.manifestPath or ""),
            }, ":")
        end
    end
    S.signature = table.concat(sigParts, "|")
    return legacyCount + #manifests
end

function S.scanAxisApps()
    pcall(S.refreshApps)
    return S.axisAppList or {}
end

S.refreshManifests = S.scanAxisApps

function S.axisApps()
    if not S._userIds then pcall(S.refreshApps) end
    return S.axisAppList or {}
end

-- ===== Каталог =====

local function normalizeEntry(raw, idx)
    if type(raw) ~= "table" then return nil end
    local name = tostring(raw.name or raw.title or raw.id or ("App " .. tostring(idx or 1)))
    local idRaw = raw.id or raw.name or raw.title or ("app" .. tostring(idx or 1))
    local source = raw.source or raw.path or raw.url or raw.link or ""
    source = tostring(source)
    local isUrl = source:lower():match("^https?://") ~= nil
    return {
        id = sanitizeId(idRaw, "app"),
        name = name,
        description = tostring(raw.description or raw.desc or ""),
        category = tostring(raw.category or "other"):lower(),
        source = source,
        kind = isUrl and "url" or "local",
    }
end

function S.reloadCatalog()
    S._catalog = nil
end

function S.catalog()
    if S._catalog then return S._catalog end
    local data = nil
    if type(Functionality) == "table" and type(Functionality.readJSON) == "function" then
        local ok, res = pcall(Functionality.readJSON, "store/catalog.json")
        if ok and type(res) == "table" then data = res end
    end
    if not data then
        local raw = readTextFile("store/catalog.json")
        if type(raw) == "string" and raw ~= "" and type(textutils) == "table"
            and type(textutils.unserialiseJSON) == "function" then
            local ok, res = pcall(textutils.unserialiseJSON, raw)
            if ok and type(res) == "table" then data = res end
        end
    end
    local listRaw = nil
    if type(data) == "table" then
        if type(data.apps) == "table" then listRaw = data.apps
        elseif data[1] ~= nil then listRaw = data end
    end
    if not listRaw or #listRaw == 0 then listRaw = DEFAULT_CATALOG end
    local out = {}
    for i, v in ipairs(listRaw) do
        local e = normalizeEntry(v, i)
        if e then out[#out + 1] = e end
    end
    S._catalog = out
    return out
end

function S.entry(id)
    id = sanitizeId(id, "app")
    for _, e in ipairs(S.catalog()) do
        if e.id == id then return e end
    end
    return nil
end

function S.entryFile(entryOrId)
    local id = type(entryOrId) == "table" and entryOrId.id or entryOrId
    return "apps/" .. sanitizeId(id, "app") .. ".lua"
end

function S.isInstalled(entryOrId)
    local path = S.entryFile(entryOrId)
    local ok, exists = pcall(fs.exists, path)
    return ok and exists == true
end

function S.installedAppId(entryOrId)
    local path = S.entryFile(entryOrId)
    return S.appIdForFile(fs.getName(path))
end

function S.st()
    if type(state) ~= "table" then return { input = "", inputFocus = false, scroll = 0, status = "", statusErr = false } end
    if type(state.store) ~= "table" then
        state.store = { input = "", inputFocus = false, scroll = 0, status = "", statusErr = false }
    end
    local st = state.store
    if type(st.input) ~= "string" then st.input = "" end
    if type(st.scroll) ~= "number" then st.scroll = 0 end
    if type(st.status) ~= "string" then st.status = "" end
    st.inputFocus = st.inputFocus == true
    st.statusErr = st.statusErr == true
    return st
end

function S.setStatus(msg, isErr)
    local st = S.st()
    st.status = tostring(msg or "")
    st.statusErr = isErr == true
end

-- ===== Установка / удаление / запуск =====

function S.installLocalCopy(sourcePath, targetId)
    sourcePath = tostring(sourcePath or ""):gsub("^/+", "")
    local okE, exists = pcall(fs.exists, sourcePath)
    if not okE or not exists then
        return false, nil, Design.format("store_err_local_missing", sourcePath)
    end
    local raw = readTextFile(sourcePath)
    if type(raw) ~= "string" then
        return false, nil, Design.format("store_err_local_missing", sourcePath)
    end
    local base = fs.getName(sourcePath):gsub("%.lua$", "")
    local id = sanitizeId(targetId or base, "app")
    local target = "apps/" .. id .. ".lua"
    if not writeTextFile(target, raw) then
        return false, nil, Design.t("store_err_write")
    end
    S.refreshApps()
    return true, S.appIdForFile(id .. ".lua"), target, base
end

function S.httpErrorText(raw)
    local low = tostring(raw or ""):lower()
    if low:find("domain not permitted", 1, true) or low:find("not permitted", 1, true)
        or (low:find("domain", 1, true) and low:find("not allowed", 1, true)) then
        return Design.t("store_err_domain")
    end
    if low:find("disabled", 1, true) then return Design.t("store_err_disabled") end
    if low:find("refused", 1, true) or low:find("timeout", 1, true) or low:find("timed out", 1, true)
        or low:find("connect", 1, true) or low:find("unreach", 1, true)
        or low:find("no route", 1, true) or low:find("failed", 1, true) then
        return Design.t("store_err_unreach")
    end
    return Design.format("store_err_http", tostring(raw or "HTTP error"))
end

function S.fetchUrl(url, targetId)
    if type(http) ~= "table" or type(http.request) ~= "function" then
        S.setStatus(Design.t("store_err_no_http"), true)
        return false
    end
    if type(http.checkURL) == "function" then
        local okC, allowed, cerr = pcall(http.checkURL, url)
        if okC and allowed == false then
            S.setStatus(S.httpErrorText(cerr or "Domain not permitted"), true)
            return false
        end
    end
    local ok, accepted, err = pcall(http.request, url, nil, { Accept = "text/plain" })
    if not ok or accepted == false or accepted == nil then
        S.setStatus(S.httpErrorText(err or accepted), true)
        return false
    end
    S.pending = { url = tostring(url), id = sanitizeId(targetId or "download", "download") }
    S.setStatus(Design.t("store_downloading") .. " " .. tostring(S.pending.id), false)
    return true
end

function S.installEntry(entry)
    if type(entry) ~= "table" then return false end
    if S.pending then
        S.setStatus(Design.t("store_downloading") .. " " .. tostring(S.pending.id), false)
        return false
    end
    if entry.kind == "url" then
        return S.fetchUrl(entry.source, entry.id)
    end
    local ok, appId, errMsg, title = S.installLocalCopy(entry.source, entry.id)
    if ok then
        S.setStatus(Design.format("store_installed_ok", entry.name or title or entry.id), false)
        return true
    end
    S.setStatus(tostring(errMsg or appId or Design.t("store_err_write")), true)
    return false
end

function S.uninstallEntry(entry)
    if type(entry) ~= "table" then return false end
    local path = S.entryFile(entry)
    local ok, exists = pcall(fs.exists, path)
    if ok and exists then pcall(fs.delete, path) end
    local appId = S.installedAppId(entry)
    S.refreshApps()
    if type(closeApp) == "function" then pcall(closeApp, appId) end
    S.setStatus(Design.format("store_removed_ok", entry.name or entry.id), false)
    return true
end

function S.openEntry(entry)
    if type(entry) ~= "table" then return false end
    local appId = S.installedAppId(entry)
    if not S.userDefs[appId] then pcall(S.refreshApps) end
    if S.userDefs[appId] and type(openApp) == "function" then
        openApp(appId)
        return true
    end
    S.setStatus(Design.t("store_err_local_missing"), true)
    return false
end

-- ===== Ручной ввод: URL / Pastebin-код =====

local function normalizeUrl(input)
    local u = tostring(input or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local low = u:lower()
    if low:match("^https?://") then
        -- Pastebin page URL -> raw URL
        local code = u:match("pastebin%.com/([%w_%-]+)$")
        if code and not low:find("/raw/", 1, true) then
            u = "https://pastebin.com/raw/" .. code
        end
        return u, nil
    end
    if u:match("^[%w_%-]+$") and #u >= 3 and #u <= 64 and not u:lower():match("%.lua$") then
        return "https://pastebin.com/raw/" .. u, "pb_" .. sanitizeId(u, "pastebin")
    end
    return nil, nil
end

local function idFromUrl(url)
    local clean = tostring(url or ""):gsub("[?#].*$", "")
    local pb = clean:match("pastebin%.com/raw/([%w_%-]+)")
    if pb then return "pb_" .. sanitizeId(pb, "pastebin") end
    local last = clean:match("([^/]+)$") or "download"
    last = last:gsub("%.[%w]+$", "")
    return sanitizeId(last, "download")
end

function S.installInput(text)
    if S.pending then
        S.setStatus(Design.t("store_downloading") .. " " .. tostring(S.pending.id), false)
        return false
    end
    local input = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if input == "" then
        S.setStatus(Design.t("store_err_bad_input"), true)
        return false
    end
    local low = input:lower()
    if low:match("^https?://") or (input:match("^[%w_%-]+$") and #input >= 3 and #input <= 64 and not low:match("%.lua$")) then
        local url, fixedId = normalizeUrl(input)
        if not url then
            S.setStatus(Design.t("store_err_bad_input"), true)
            return false
        end
        return S.fetchUrl(url, fixedId or idFromUrl(url))
    end
    -- Локальный файл (например store/apps/foo.lua или apps/foo.lua)
    local ok, exists = pcall(fs.exists, input)
    if ok and exists then
        local okI, appId, errMsg, title = S.installLocalCopy(input, nil)
        if okI then
            S.setStatus(Design.format("store_installed_ok", title or appId), false)
            return true
        end
        S.setStatus(tostring(errMsg or appId or Design.t("store_err_write")), true)
        return false
    end
    S.setStatus(Design.t("store_err_bad_input"), true)
    return false
end

function S.onHttpEvent(event, a, b, c)
    local p = S.pending
    if not p then return false end
    local url = tostring(a or "")
    if event == "http_success" then
        if url ~= p.url then return false end
        S.pending = nil
        local handle = b
        local raw = ""
        if type(handle) == "table" then
            if type(handle.readAll) == "function" then
                local okR, res = pcall(handle.readAll)
                if okR and type(res) == "string" then raw = res end
            elseif type(handle.read) == "function" then
                for _ = 1, 512 do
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
        if raw == "" then
            S.setStatus(Design.t("store_err_empty"), true)
            return true
        end
        if not writeTextFile("apps/" .. p.id .. ".lua", raw) then
            S.setStatus(Design.t("store_err_write"), true)
            return true
        end
        S.refreshApps()
        S.setStatus(Design.format("store_installed_ok", p.id), false)
        return true
    elseif event == "http_failure" then
        if url ~= p.url then return false end
        S.pending = nil
        local msg = c
        if type(msg) ~= "string" or msg == "" then msg = b end
        if type(msg) == "table" then msg = msg.message or msg.error or tostring(msg) end
        S.setStatus(S.httpErrorText(msg or "HTTP failure"), true)
        return true
    elseif event == "http_check" then
        if url == p.url then
            if b == false then
                S.pending = nil
                S.setStatus(S.httpErrorText(c or "Domain not permitted"), true)
            end
            return true
        end
    end
    return false
end

-- ===== Виртуальный терминал и запуск пользовательских скриптов =====

local function newVT(cols, rows)
    local vt = { cols = cols or 44, rows = rows or 12, lines = { "" }, cx = 1, cy = 1, fg = 0, bg = 15, version = 0 }
    local function trimLines()
        while #vt.lines > 600 do table.remove(vt.lines, 1) end
    end
    vt.write = function(text)
        text = tostring(text or "")
        vt.version = vt.version + 1
        local i, n = 1, #text
        while i <= n do
            local b = text:byte(i)
            if b == 10 then
                vt.lines[#vt.lines + 1] = ""
                vt.cx = 1
                trimLines()
            elseif b == 13 then
                vt.cx = 1
            elseif b == 9 then
                vt.write("    ")
            elseif b >= 32 or b >= 128 then
                local ln = vt.lines[#vt.lines] or ""
                vt.lines[#vt.lines] = ln .. text:sub(i, i)
                vt.cx = vt.cx + 1
                if vt.cx > vt.cols then
                    vt.lines[#vt.lines + 1] = ""
                    vt.cx = 1
                    trimLines()
                end
            end
            i = i + 1
        end
    end
    vt.blit = function(text, fg, bg) vt.write(text) end
    vt.clear = function() vt.version = vt.version + 1; vt.lines = { "" }; vt.cx, vt.cy = 1, 1 end
    vt.clearLine = function() vt.version = vt.version + 1; vt.lines[vt.cy] = ""; vt.cx = 1 end
    vt.getCursorPos = function() return vt.cx, vt.cy end
    vt.setCursorPos = function(x, y) vt.version = vt.version + 1; vt.cx, vt.cy = tonumber(x) or 1, tonumber(y) or 1 end
    vt.getSize = function() return vt.cols, vt.rows end
    vt.scroll = function(n)
        n = tonumber(n) or 1
        vt.version = vt.version + 1
        for _ = 1, math.abs(n) do
            if n > 0 then vt.lines[#vt.lines + 1] = ""; trimLines() else table.remove(vt.lines, 1) end
        end
    end
    vt.setTextColor = function(c) vt.fg = c end
    vt.getTextColor = function() return vt.fg end
    vt.setBackgroundColor = function(c) vt.bg = c end
    vt.getBackgroundColor = function() return vt.bg end
    vt.isColor = function() return true end
    vt.setCursorBlink = function() end
    vt.getCursorBlink = function() return false end
    vt.read = function() return nil end
    return vt
end

local function loadUserFile(path, env)
    env = env or setmetatable({}, { __index = _G })
    local ok, fn, err = pcall(loadfile, path, "t", env)
    if ok and type(fn) == "function" then
        -- В Lua 5.1 / старых сборках loadfile может игнорировать env — задаём окружение явно
        if setfenv then pcall(setfenv, fn, env) end
        return fn
    end
    if setfenv then
        local ok2, f2 = pcall(loadfile, path)
        if ok2 and type(f2) == "function" then
            pcall(setfenv, f2, env)
            return f2
        end
        return nil, tostring(f2 or "load error")
    end
    return nil, tostring((not ok and fn) or err or "load error")
end

local unpackFn = (type(table) == "table" and type(table.unpack) == "function")
    and table.unpack or unpack

local function packArgs(...)
    return { n = select("#", ...), ... }
end

local function resumeRuntime(rt, ...)
    if not rt or not rt.co or rt.status ~= "running" then return false end
    if coroutine.status(rt.co) == "dead" then rt.status = "done"; return false end
    local r = packArgs(coroutine.resume(rt.co, ...))
    local ok = r[1]
    if not ok then
        rt.status = "error"
        rt.error = tostring(r[2] or "runtime error")
        return true
    end
    if coroutine.status(rt.co) == "dead" then
        if r[2] == false then
            rt.status = "error"
            rt.error = tostring(r[3] or "runtime error")
        else
            rt.status = "done"
        end
    else
        rt.status = "running"
    end
    return true
end

local function acquireRuntimeTerm(rt)
    if not rt or rt.termActive or not rt.vt then return end
    if type(term) ~= "table" or type(term.redirect) ~= "function" then return end
    local ok, prev = pcall(term.redirect, rt.vt)
    if ok then
        rt.termOld = prev
        rt.termActive = true
    end
end

local function releaseRuntimeTerm(rt)
    if not rt or not rt.termActive then return end
    rt.termActive = false
    local old = rt.termOld
    rt.termOld = nil
    if type(term) ~= "table" then return end
    if old ~= nil and type(term.redirect) == "function" then
        pcall(term.redirect, old)
    elseif type(term.restore) == "function" then
        pcall(term.restore)
    end
end

local function newUserOS(rt)
    local o = {}
    setmetatable(o, { __index = os })
    local function coPull(filter)
        while true do
            releaseRuntimeTerm(rt)
            local ev = packArgs(coroutine.yield())
            acquireRuntimeTerm(rt)
            local name = ev[1]
            if name == "terminate" or filter == nil or name == filter then
                return unpackFn(ev, 1, ev.n)
            end
        end
    end
    o.pullEvent = coPull
    o.pullEventRaw = coPull
    o.sleep = function(t)
        local target = (tonumber(os.clock()) or 0) + math.max(0, tonumber(t) or 0)
        while (tonumber(os.clock()) or 0) < target do
            releaseRuntimeTerm(rt)
            coroutine.yield("axis_sleep", target)
            acquireRuntimeTerm(rt)
        end
    end
    return o
end

-- Прокси ФС для Axis-App: относительные пути к ассетам ищутся в папке приложения,
-- если такого файла нет в корне (при этом обычные пути /axis/... и /apps/... работают).
local function makeAxisAppFs(appDir)
    local realFs = fs
    if type(realFs) ~= "table" then return realFs end
    local function resolveRead(path)
        local p = tostring(path or "")
        if p == "" then return p end
        local okE, exists = pcall(realFs.exists, p)
        if okE and exists then return p end
        if p:sub(1, 1) == "/" then
            local rel = p:gsub("^/+", "")
            local ok2, e2 = pcall(realFs.exists, rel)
            if ok2 and e2 then return rel end
        end
        if appDir ~= "" then
            local rel = p:gsub("^/+", "")
            local cand = appDir .. "/" .. rel
            local ok3, e3 = pcall(realFs.exists, cand)
            if ok3 and e3 then return cand end
        end
        return p
    end
    return setmetatable({}, {
        __index = function(_, k)
            local v = realFs[k]
            if type(v) ~= "function" then return v end
            if k == "open" then
                return function(path, mode, ...)
                    local modeStr = tostring(mode or "r"):lower()
                    local p = (modeStr == "r" or modeStr == "rb") and resolveRead(path) or path
                    return realFs.open(p, mode, ...)
                end
            elseif k == "exists" or k == "isDir" or k == "list" or k == "getSize"
                or k == "getDrive" or k == "getCapacity" or k == "getFreeSpace" then
                return function(path, ...)
                    local p = resolveRead(path)
                    return realFs[k](p, ...)
                end
            end
            return v
        end,
    })
end

local function makeRuntime(path, id, cols, rows, def)
    local vt = newVT(cols or 42, rows or 12)
    local rt = { id = id, path = path, vt = vt, status = "running", error = "", lastResume = 0, events = {} }
    local env = setmetatable({ arg = { [0] = path }, os = newUserOS(rt) }, { __index = _G })
    if type(def) == "table" and def.axisApp then
        local appDir = tostring(def.dir or "")
        local function assetPath(rel)
            rel = tostring(rel or ""):gsub("^/+", "")
            if rel == "" then return appDir end
            return appDir .. "/" .. rel
        end
        env.fs = makeAxisAppFs(appDir)
        env.APP_DIR = appDir
        env.appDir = appDir
        env.AXIS_APP_DIR = appDir
        env.AXIS_APP_ID = tostring(id)
        env.assetPath = assetPath
        env.axisApp = {
            id = id, dir = appDir, asset = assetPath,
            manifest = def.manifestData,
        }
    end
    rt.env = env
    local fn, lerr = loadUserFile(path, env)
    if not fn then
        rt.status = "error"
        rt.error = tostring(lerr or "load error")
        return rt
    end
    rt.co = coroutine.create(function()
        acquireRuntimeTerm(rt)
        local okRun, runErr = pcall(function() return fn() end)
        releaseRuntimeTerm(rt)
        if okRun then return true, nil else return false, runErr end
    end)
    resumeRuntime(rt)
    return rt
end

local function stepRuntime(rt, now)
    if not rt or rt.status ~= "running" or not rt.co or coroutine.status(rt.co) ~= "suspended" then
        return false
    end
    local beforeVer = rt.vt and rt.vt.version or 0
    local beforeStatus = rt.status
    local did = false
    local events = rt.events
    if events and #events > 0 then
        local ev = table.remove(events, 1)
        rt.lastResume = now
        did = resumeRuntime(rt, unpackFn(ev, 1, ev.n))
    elseif now - (rt.lastResume or 0) >= 0.05 then
        rt.lastResume = now
        did = resumeRuntime(rt, "timer", -1)
    end
    if not did then return false end
    return rt.status ~= beforeStatus or ((rt.vt and rt.vt.version or 0) ~= beforeVer)
end

function S.postEvent(id, ...)
    local rt = S.runtime[id]
    if not rt or rt.status ~= "running" or not rt.co then return false end
    rt.events = rt.events or {}
    if #rt.events >= 64 then table.remove(rt.events, 1) end
    rt.events[#rt.events + 1] = packArgs(...)
    return true
end

function S.startUserApp(id)
    local def = S.userDefs[id]
    if not def or not def.userPath then return nil end
    if S.runtime[id] then return S.runtime[id] end
    local rt = makeRuntime(def.userPath, id, 44, 14, def)
    S.runtime[id] = rt
    return rt
end

function S.runOnceConsole(path)
    if S.consoleRuntime and S.consoleRuntime.rt then
        releaseRuntimeTerm(S.consoleRuntime.rt)
        S.consoleRuntime = nil
    end
    local raw = readTextFile(path)
    if type(raw) ~= "string" then
        if type(pushConsole) == "function" then pushConsole(Design.format("console_script_not_found", tostring(path))) end
        return false
    end
    local rt = makeRuntime(path, "__console", 60, 10)
    local function appendNew(from)
        local appended = 0
        local lines = rt.vt and rt.vt.lines or {}
        for i = from + 1, #lines do
            local line = tostring(lines[i] or "")
            if line ~= "" or i < #lines then
                if type(pushConsole) == "function" then pushConsole(line) end
                appended = appended + 1
            end
        end
        return appended
    end
    local appended = appendNew(0)
    if rt.status == "error" then
        if type(pushConsole) == "function" then pushConsole(Design.format("console_script_error", tostring(rt.error or "error"))) end
    elseif rt.status == "done" then
        if type(pushConsole) == "function" then pushConsole(Design.t("console_script_done")) end
    else
        if type(pushConsole) == "function" then pushConsole(Design.format("console_running", fs.getName(path))) end
        S.consoleRuntime = { rt = rt, appended = #(rt.vt and rt.vt.lines or {}) }
    end
    return rt.status == "done"
end

function S.tick(now)
    local changed = false
    now = tonumber(now) or os.clock()
    for _, rt in pairs(S.runtime or {}) do
        if stepRuntime(rt, now) then changed = true end
    end
    local cr = S.consoleRuntime
    if cr and cr.rt then
        local beforeLines = #(cr.rt.vt and cr.rt.vt.lines or {})
        stepRuntime(cr.rt, now)
        if #(cr.rt.vt and cr.rt.vt.lines or {}) > beforeLines or cr.rt.status ~= "running" then
            local lines = cr.rt.vt and cr.rt.vt.lines or {}
            for i = (cr.appended or 0) + 1, #lines do
                local line = tostring(lines[i] or "")
                if line ~= "" or i < #lines then
                    if type(pushConsole) == "function" then pushConsole(line) end
                    changed = true
                end
            end
            cr.appended = #lines
            if cr.rt.status == "error" then
                if type(pushConsole) == "function" then pushConsole(Design.format("console_script_error", tostring(cr.rt.error))) end
                S.consoleRuntime = nil
                changed = true
            elseif cr.rt.status == "done" then
                if type(pushConsole) == "function" then pushConsole(Design.t("console_script_done")) end
                S.consoleRuntime = nil
                changed = true
            end
        end
    end
    return changed
end

function S.onOpenApp(id)
    if id == S.appId then
        local st = S.st()
        st.inputFocus = false
        S.reloadCatalog()
        S.refreshApps()
        if st.status == "" then st.status = "" end
    elseif S.isUserApp(id) then
        S.startUserApp(id)
    end
end

function S.onCloseApp(id)
    if id == S.appId then
        S.st().inputFocus = false
    elseif S.isUserApp(id) or S.runtime[id] ~= nil then
        local rt = S.runtime[id]
        if rt then
            releaseRuntimeTerm(rt)
            if rt.co and coroutine.status(rt.co) ~= "dead" and rt.status == "running" then
                rt.status = "closed"
            end
        end
        S.runtime[id] = nil
    end
end

-- ===== Ввод =====

function S.typeText(winId, ch)
    if winId ~= S.appId then return false end
    local st = S.st()
    if not st.inputFocus then return false end
    local c = tostring(ch or ""):gsub("[%c%s]", "")
    if c == "" then return false end
    st.input = (st.input or "") .. c
    if #st.input > 180 then st.input = st.input:sub(1, 180) end
    return true
end

function S.backspace()
    local st = S.st()
    if not st.inputFocus then return false end
    if type(utf8Backspace) == "function" then
        st.input = utf8Backspace(st.input or "")
    else
        st.input = (st.input or ""):sub(1, -2)
    end
    return true
end

function S.key(winId, k, held)
    if winId == S.appId then
        local keysT = keys
        if keysT and (k == keysT.enter or k == keysT.numPadEnter) and not held then
            S.installInput(S.st().input)
            return true
        elseif keysT and k == keysT.backspace then
            S.backspace()
            return true
        elseif keysT and (k == keysT.up or k == keysT.pageUp) and not held then
            local st = S.st()
            st.scroll = math.max(0, (st.scroll or 0) - 1)
            return true
        elseif keysT and (k == keysT.down or k == keysT.pageDown) and not held then
            local st = S.st()
            local maxOff = tonumber(st.maxScroll) or math.max(0, #S.catalog() - 3)
            st.scroll = math.min(maxOff, (st.scroll or 0) + 1)
            return true
        end
    end
    return false
end

function S.onWheel(winId, dir)
    if winId ~= S.appId or not dir or dir == 0 then return false end
    local st = S.st()
    -- dir: 1 — вниз, -1 — вверх; scrollOffset прибавляется и НЕ сбрасывается при перерисовке
    local maxOff = tonumber(st.maxScroll) or math.max(0, #S.catalog() - 3)
    local newScroll = clamp and clamp((st.scroll or 0) + dir, 0, maxOff)
        or math.max(0, math.min(maxOff, (st.scroll or 0) + dir))
    if newScroll ~= st.scroll then
        st.scroll = newScroll
        return true
    end
    return false
end

-- ===== Отрисовка Store =====

local function categoryLabel(cat)
    local key = "store_cat_" .. tostring(cat or "other")
    local txt = Design.t(key)
    if txt == key then return tostring(cat or "other") end
    return txt
end

function S.renderStore(th, id, cx, cy, cw, ch)
    local st = S.st()
    local catalog = S.catalog()
    local danger = state.light and { 190, 40, 40 } or { 239, 68, 68 }
    local function btn(label, x, y, w, h, accent, fn)
        if w <= 0 or h <= 0 then return end
        drawBox(x, y, w, h, sp(4), accent and th.accent or th.card, true)
        drawBox(x, y, w, h, sp(4), accent and th.accent or th.line, false)
        drawCenteredLabel(clipTextToWidth(tostring(label or ""), w - sp(4), 7),
            x + w / 2, y + math.max(sp(2), math.floor((h - sp(9)) / 2)),
            accent and th.bg or th.fg, 7, accent and "bold" or nil)
        if fn then addZone(x, y, w, h, fn) end
    end

    -- Поле ручного ввода URL / Pastebin-кода + кнопка установки
    local fieldH = sp(18)
    local btnW = sp(58)
    local fieldW = math.max(sp(40), cw - btnW - sp(4))
    drawBox(cx, cy, fieldW, fieldH, sp(4), th.bg, true)
    drawBox(cx, cy, fieldW, fieldH, sp(4), st.inputFocus and th.accent or th.line, false)
    local inputTxt = (st.input ~= "") and (st.input .. (st.inputFocus and "_" or "")) or Design.t("store_url_placeholder")
    drawLabel(clipTextToWidth(inputTxt, fieldW - sp(10), 8), cx + sp(5), cy + sp(5),
        st.input == "" and th.muted or th.fg, 8)
    addZone(cx, cy, fieldW, fieldH, function() st.inputFocus = true end)
    btn(Design.t("store_install_btn"), cx + fieldW + sp(4), cy, btnW, fieldH, true, function()
        st.inputFocus = false
        S.installInput(st.input)
    end)

    -- Статус / ошибка
    local statusTxt = st.status
    if S.pending then statusTxt = Design.t("store_downloading") .. " " .. tostring(S.pending.id) end
    if statusTxt == "" then
        statusTxt = Design.t("store_catalog_title") .. " (" .. tostring(#catalog) .. ")"
    end
    drawLabel(clipTextToWidth(statusTxt, cw - sp(4), 7), cx, cy + sp(21),
        st.statusErr and danger or (S.pending and th.accent or th.muted), 7)

    -- Список каталога (прокрутка колесом / стрелками)
    local listY = cy + sp(32)
    local rowH = sp(46)
    local rowBoxH = rowH - sp(4)
    local listH = math.max(sp(30), ch - (listY - cy))
    local maxRows = math.max(1, math.floor(listH / rowH))
    local maxOff = math.max(0, #catalog - maxRows)
    st.maxScroll = maxOff
    st.scroll = math.max(0, math.min(maxOff, math.floor(tonumber(st.scroll) or 0)))
    if #catalog == 0 then
        drawLabel(Design.t("store_no_catalog"), cx, listY + sp(4), th.muted, 8)
        return
    end
    local textW = cw - btnW - sp(16)
    for slot = 1, math.min(maxRows, #catalog - st.scroll) do
        local e = catalog[st.scroll + slot]
        local rowY = listY + (slot - 1) * rowH
        local installed = S.isInstalled(e)
        local pendingRow = S.pending and S.pending.id == e.id
        drawBox(cx, rowY, cw, rowBoxH, sp(5), th.card, true)
        drawBox(cx, rowY, cw, rowBoxH, sp(5), th.line, false)
        local nameLine = e.name .. "  [" .. categoryLabel(e.category) .. "]"
        drawLabel(clipTextToWidth(nameLine, textW, 8, "bold"), cx + sp(6), rowY + sp(4), th.fg, 8, "bold")
        if e.description ~= "" then
            drawLabel(clipTextToWidth(e.description, textW, 7), cx + sp(6), rowY + sp(15), th.muted, 7)
        end
        local srcLine = (e.kind == "url" and Design.t("store_source_url") or Design.t("store_source_local"))
            .. ": " .. tostring(e.source)
        drawLabel(clipTextToWidth(srcLine, textW, 7), cx + sp(6), rowY + sp(25), th.muted, 7)

        local bx = cx + cw - sp(6) - btnW
        if installed then
            local appId = S.installedAppId(e)
            btn(Design.t("store_open_btn"), bx, rowY + sp(4), btnW, sp(15), true, function()
                if S.userDefs[appId] and type(openApp) == "function" then openApp(appId) end
            end)
            btn(Design.t("store_uninstall_btn"), bx, rowY + sp(22), btnW, sp(15), false, function()
                S.uninstallEntry(e)
            end)
        else
            btn(pendingRow and Design.t("store_downloading") or Design.t("store_install_btn"),
                bx, rowY + sp(11), btnW, sp(18), not pendingRow, function()
                    if not pendingRow then S.installEntry(e) end
                end)
        end
    end
    -- Полоса прокрутки
    if maxOff > 0 then
        local sbX = cx + cw - sp(3)
        local sbW = sp(3)
        drawBox(sbX, listY, sbW, listH, 1, th.bg, true)
        local thumbH = math.max(sp(10), math.floor(listH * maxRows / math.max(1, #catalog)))
        local thumbY = listY + math.floor((listH - thumbH) * st.scroll / maxOff)
        drawBox(sbX, thumbY, sbW, thumbH, 1, th.accent, true)
    end
end

function S.renderApp(th, id, cx, cy, cw, ch)
    local rt = S.runtime[id]
    if not rt then
        if not S.userDefs[id] then pcall(S.refreshApps) end
        if S.userDefs[id] then rt = S.startUserApp(id) end
    end
    local danger = state.light and { 190, 40, 40 } or { 239, 68, 68 }
    drawBox(cx, cy, cw, ch, sp(5), th.bg, true)
    drawBox(cx, cy, cw, ch, sp(5), th.line, false)
    if not rt then
        drawCenteredLabel(Design.t("store_userapp_missing"), cx + cw / 2, cy + sp(10), danger, 8)
        return
    end
    local headH = sp(14)
    local statusKey = (rt.status == "error" and "store_userapp_error")
        or ((rt.status == "done" and "store_userapp_done") or "store_userapp_running")
    local statusTxt
    if rt.status == "error" then statusTxt = Design.format("store_userapp_error", "") else statusTxt = Design.t(statusKey) end
    drawLabel(clipTextToWidth(tostring(rt.path or ""), cw - sp(100), 7), cx + sp(5), cy + sp(3), th.muted, 7)
    drawLabel(clipTextToWidth(statusTxt, sp(88), 7),
        cx + cw - sp(5) - math.min(sp(88), measureLabelWidth(statusTxt, 7)), cy + sp(3),
        rt.status == "error" and danger or (rt.status == "done" and th.accent or th.muted), 7)
    local lineH = sp(11)
    local top = cy + headH + sp(3)
    local maxLines = math.max(1, math.floor((ch - headH - sp(8)) / lineH))
    local lines = (rt.vt and rt.vt.lines) or {}
    local total = #lines + ((rt.status == "error" and rt.error ~= "") and 1 or 0)
    local first = math.max(1, total - maxLines + 1)
    local ly = top
    for i = first, math.min(total, first + maxLines - 1) do
        local txt, col
        if i <= #lines then txt, col = tostring(lines[i] or ""), th.fg
        else txt, col = tostring(rt.error or ""), danger end
        drawLabel(clipTextToWidth(txt, cw - sp(10), 8), cx + sp(5), ly, col, 8)
        ly = ly + lineH
    end
    if total == 0 then
        drawLabel(Design.t("store_userapp_empty"), cx + sp(5), top, th.muted, 8)
    end
    if rt.status == "running" and total == 0 then
        drawLabel(Design.t("store_userapp_running"), cx + sp(5), top + lineH, th.muted, 8)
    end
    drawLabel(clipTextToWidth(Design.t("esc_close"), cw - sp(10), 7), cx + sp(5), cy + ch - sp(9), th.muted, 7)
end

-- Терминальный режим (Pocket / без DirectGPU): компактный интерактивный Store
function S.termRender(tw, y0, th, put, zone, clip, C)
    local st = S.st()
    local catalog = S.catalog()
    local function textLen(s)
        if type(utf8Len) == "function" then return utf8Len(tostring(s or "")) end
        return #tostring(s or "")
    end
    local inputTxt = (st.input ~= "" and st.input or Design.t("store_url_placeholder"))
        .. (st.inputFocus and "_" or "")
    local btnTxt = "[" .. Design.t("store_install_btn") .. "]"
    local btnW = textLen(btnTxt)
    local inputW = math.max(6, tw - btnW - 4)
    put(2, y0, clip(inputTxt, inputW), st.inputFocus and C.accent or C.muted, st.inputFocus and C.card or nil)
    zone(2, y0, inputW, 1, function() st.inputFocus = not st.inputFocus end)
    local btnX = math.max(2, tw - btnW - 1)
    put(btnX, y0, btnTxt, C.accent)
    zone(btnX, y0, btnW, 1, function()
        st.inputFocus = false
        S.installInput(st.input)
    end)
    local status = st.status
    if S.pending then status = Design.t("store_downloading") .. " " .. tostring(S.pending.id) end
    if status == "" then status = Design.t("store_catalog_title") .. " (" .. tostring(#catalog) .. ")" end
    put(2, y0 + 1, clip(status, math.max(4, tw - 9)), st.statusErr and C.err or C.muted)
    local listY = y0 + 3
    local rowCount = math.max(1, (th - 1) - listY + 1)
    local maxOff = math.max(0, #catalog - rowCount)
    st.maxScroll = maxOff
    st.scroll = math.max(0, math.min(maxOff, math.floor(tonumber(st.scroll) or 0)))
    if maxOff > 0 then
        local mark = tostring(st.scroll + 1) .. "/" .. tostring(#catalog)
        put(math.max(2, tw - textLen(mark)), y0 + 1, mark, C.muted)
    end
    if #catalog == 0 then
        put(2, listY, clip(Design.t("store_no_catalog"), tw - 2), C.muted)
        return
    end
    for slot = 1, math.min(rowCount, #catalog - st.scroll) do
        local e = catalog[st.scroll + slot]
        local ry = listY + slot - 1
        local installed = S.isInstalled(e)
        local pendingRow = S.pending and S.pending.id == e.id
        local actTxt, actFn
        if installed then
            actTxt = "[x]"
            actFn = function() S.uninstallEntry(e) end
        elseif pendingRow then
            actTxt = "[..]"
        else
            actTxt = "[+]"
            actFn = function() S.installEntry(e) end
        end
        local actW = textLen(actTxt)
        local actX = math.max(2, tw - actW - 1)
        local labelW = math.max(1, actX - 3)
        local label = (installed and "* " or "- ") .. tostring(e.name) .. " [" .. categoryLabel(e.category) .. "]"
        put(2, ry, clip(label, labelW), installed and C.fg or C.muted)
        put(actX, ry, actTxt, installed and C.muted or C.accent)
        if actFn then zone(actX, ry, actW, 1, actFn) end
        zone(2, ry, labelW, 1, function()
            if S.isInstalled(e) then
                S.openEntry(e)
            else
                S.installEntry(e)
            end
        end)
    end
end

function S.termLines(id)
    local lines = {}
    if id == S.appId then
        local st = S.st()
        lines[#lines + 1] = Design.appLabel(S.appId)
        lines[#lines + 1] = (#S.catalog()) .. " " .. Design.t("store_catalog_title")
        if st.status ~= "" then lines[#lines + 1] = st.status end
        for _, e in ipairs(S.catalog()) do
            local inst = S.isInstalled(e) and Design.t("store_open_btn") or Design.t("store_install_btn")
            lines[#lines + 1] = "- " .. e.name .. " [" .. categoryLabel(e.category) .. "] — " .. inst
        end
    elseif S.isUserApp(id) then
        local rt = S.runtime[id]
        if not rt then rt = S.startUserApp(id) end
        lines[#lines + 1] = (rt and rt.path) or id
        if rt then
            if rt.status == "error" then lines[#lines + 1] = Design.format("store_userapp_error", tostring(rt.error or "")) end
            for _, l in ipairs((rt.vt and rt.vt.lines) or {}) do lines[#lines + 1] = tostring(l or "") end
        end
    end
    return lines
end

return S
