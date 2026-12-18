-- Axis: модуль функциональности (хранилище приложений и калькулятор)
-- Совместимость: Lua 5.1 / 5.2 / 5.4 (CC:Tweaked), без goto и table.unpack

local F = {}

-- Создание каталогов по пути (аналог mkdir -p)
local function ensureDirs(path)
    local parts = {}
    for part in tostring(path):gmatch("[^/]+") do parts[#parts + 1] = part end
    local cur = ""
    for _, part in ipairs(parts) do
        cur = (cur == "") and part or (cur .. "/" .. part)
        if not fs.exists(cur) then pcall(fs.makeDir, cur) end
    end
end

-- Чтение JSON-файла (nil при отсутствии/ошибке/пустом или повреждённом файле)
local function readJSONFile(path)
    if not fs.exists(path) or fs.isDir(path) then return nil end
    local ok, data = pcall(function()
        local f = fs.open(path, "r")
        if not f then return nil end
        local raw = f.readAll()
        pcall(f.close)
        if type(raw) ~= "string" or raw:match("^%s*$") then return nil end
        if type(textutils) ~= "table" or type(textutils.unserialiseJSON) ~= "function" then return nil end
        return textutils.unserialiseJSON(raw)
    end)
    if ok and type(data) == "table" then return data end
    return nil
end

-- Очистка таблицы для JSON: убирает функции/рекурсии/нечисловые значения
local function sanitizeJSON(v, seen)
    local tv = type(v)
    if tv == "string" or tv == "boolean" then return v end
    if tv == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return 0 end
        return v
    end
    if tv ~= "table" then return nil end
    if seen[v] then return nil end
    seen[v] = true
    local out = {}
    for k, val in pairs(v) do
        local tk = type(k)
        if tk == "string" or tk == "number" then
            local sv = sanitizeJSON(val, seen)
            if sv ~= nil then out[k] = sv end
        end
    end
    seen[v] = nil
    return out
end

-- Запись JSON-файла: сначала сериализуем, затем пишем через временный файл
-- (чтобы ошибка не оставляла пустой/обрезанный config.json). Возвращает true при успехе.
local function writeJSONFile(path, data)
    local ok = pcall(function()
        if type(textutils) ~= "table" or type(textutils.serialiseJSON) ~= "function" then
            error("json unavailable")
        end
        local okS, json = pcall(textutils.serialiseJSON, data)
        if not okS or type(json) ~= "string" or json == "" then
            local okC, clean = pcall(sanitizeJSON, data, {})
            if not okC or clean == nil then error("serialize failed") end
            okS, json = pcall(textutils.serialiseJSON, clean)
        end
        if not okS or type(json) ~= "string" or json == "" then error("serialize failed") end
        local dir = fs.getDir(path)
        if dir ~= "" then ensureDirs(dir) end
        local tmp = path .. ".tmp"
        local function writeTo(target)
            local f = fs.open(target, "w")
            if not f then return false end
            local okW, wrote = pcall(f.write, json)
            pcall(f.close)
            return okW and wrote ~= false
        end
        if writeTo(tmp) then
            local okM, moved = pcall(fs.move, tmp, path)
            if okM and moved ~= false then return true end
            pcall(fs.delete, tmp)
        end
        if not writeTo(path) then error("write failed") end
    end)
    return ok
end

-- Рекурсивное удаление файла или каталога
local function deleteTree(path)
    if not fs.exists(path) then return end
    if fs.isDir(path) then
        local ok, items = pcall(fs.list, path)
        if ok then
            for _, name in ipairs(items) do deleteTree(path .. "/" .. name) end
        end
        pcall(fs.delete, path)
    else
        pcall(fs.delete, path)
    end
end

-- Рекурсивное копирование каталога
local function copyTree(src, dst)
    if not fs.exists(src) then return false end
    ensureDirs(dst)
    local ok, items = pcall(fs.list, src)
    if not ok then return false end
    for _, name in ipairs(items) do
        local from, to = src .. "/" .. name, dst .. "/" .. name
        if fs.isDir(from) then
            copyTree(from, to)
        else
            pcall(fs.copy, from, to)
        end
    end
    return true
end

-- Список подключённых дискет (точки монтирования disk / diskN)
local function listDisks()
    local disks = {}
    local mounts = nil
    if fs.getMounts then pcall(function() mounts = fs.getMounts() end) end
    if type(mounts) == "table" then
        for _, m in ipairs(mounts) do
            local name = tostring(m)
            if name == "disk" or name:match("^disk%d+$") then disks[#disks + 1] = name end
        end
    end
    if #disks == 0 then
        for i = 0, 5 do
            local name = (i == 0) and "disk" or ("disk" .. i)
            if fs.exists(name) and fs.isDir(name) then disks[#disks + 1] = name end
        end
    end
    table.sort(disks)
    return disks
end

-- Закрытие окна приложения (запасной вариант, если opts.closeWindow не передан)
local function dropWindow(state, id)
    if type(state) ~= "table" then return end
    if type(state.openWins) == "table" then
        for i = #state.openWins, 1, -1 do
            if state.openWins[i] == id then table.remove(state.openWins, i) end
        end
    end
    if type(state.winRects) == "table" then state.winRects[id] = nil end
    if state.activeWin == id then
        state.activeWin = (type(state.openWins) == "table" and state.openWins[#state.openWins]) or nil
    end
end

local function clampValue(val, mn, mx)
    if val < mn then return mn end
    if val > mx then return mx end
    return val
end

-- Фабрика хранилища приложений (скрытые/перенесённые/удалённые приложения)
-- opts: getState(), getAppDefs(), closeWindow(id), t(key), clamp(a,b,c)
function F.createAppStore(opts)
    opts = opts or {}

    local appStore = {
        hidden = {},
        installed = {},
        file = "axis/apps.json",
    }

    -- Актуальная ссылка на состояние ОС
    local function st()
        if opts.getState then
            local s = opts.getState()
            if type(s) == "table" then return s end
        end
        if type(opts.state) == "table" then return opts.state end
        return {}
    end

    -- Список определений приложений из ОС
    local function appDefs()
        if not opts.getAppDefs then return {} end
        return opts.getAppDefs() or {}
    end

    -- Локализация сообщений с запасным английским вариантом
    local function msg(key, default)
        if opts.t then
            local ok, res = pcall(opts.t, key)
            if ok and res ~= nil then return tostring(res) end
        end
        return default
    end

    local function clampVal(val, mn, mx)
        if opts.clamp then return opts.clamp(val, mn, mx) end
        return clampValue(val, mn, mx)
    end

    -- Закрытие окна приложения: через колбэк ОС или запасной dropWindow
    local function closeApp(id)
        if opts.closeWindow then
            pcall(opts.closeWindow, id)
        else
            dropWindow(st(), id)
        end
    end

    -- Пересчёт таблицы установленных необязательных приложений
    local function refreshInstalled()
        local installed = {}
        for _, a in ipairs(appDefs()) do
            if a.optional == true then
                installed[a.id] = (appStore.hidden[a.id] ~= true)
            end
        end
        appStore.installed = installed
    end

    -- Подстановка названия приложения в локализованное сообщение
    local function formatTitle(text, title)
        text = tostring(text or "")
        title = tostring(title or "")
        if text:find("%%s") then
            local ok, res = pcall(string.format, text, title)
            if ok then return res end
        end
        return text .. ": " .. title
    end

    function appStore.load()
        local data = readJSONFile(appStore.file)
        appStore.hidden = {}
        local savedInstalled = {}
        if type(data) == "table" then
            if type(data.hidden) == "table" then
                for _, id in ipairs(data.hidden) do
                    if type(id) == "string" then appStore.hidden[id] = true end
                end
            end
            if type(data.installed) == "table" then savedInstalled = data.installed end
        end
        -- Необязательные приложения по умолчанию скрыты (в т.ч. в старых файлах v1)
        for _, a in ipairs(appDefs()) do
            if a.optional == true then
                if savedInstalled[a.id] == true then
                    appStore.hidden[a.id] = nil
                else
                    appStore.hidden[a.id] = true
                end
            end
        end
        refreshInstalled()
    end

    function appStore.save()
        local hidden = {}
        for id in pairs(appStore.hidden) do
            if not appStore.isOptional(id) then hidden[#hidden + 1] = id end
        end
        table.sort(hidden)
        local installed = {}
        for _, a in ipairs(appDefs()) do
            if a.optional == true then
                installed[a.id] = (appStore.hidden[a.id] ~= true)
            end
        end
        appStore.installed = installed
        return writeJSONFile(appStore.file, {
            format = "AxisApps", version = 2,
            hidden = hidden, installed = installed,
        })
    end

    function appStore.isHidden(id) return appStore.hidden[id] == true end

    function appStore.isInstalled(id) return appStore.find(id) ~= nil and not appStore.hidden[id] end

    function appStore.find(id)
        for _, a in ipairs(appDefs()) do
            if a.id == id then return a end
        end
        return nil
    end

    function appStore.isOptional(id)
        local def = appStore.find(id)
        return def ~= nil and def.optional == true
    end

    -- Приложения, доступные в лаунчере (без скрытых; опциональные модульные — только при наличии модуля)
    function appStore.visible()
        local list = {}
        for _, a in ipairs(appDefs()) do
            if not appStore.hidden[a.id] then
                local blocked = false
                if a.module and opts.isAvailable then
                    local ok, avail = pcall(opts.isAvailable, a.module)
                    blocked = not (ok and avail == true)
                end
                if not blocked then list[#list + 1] = a end
            end
        end
        return list
    end

    -- Все установленные/встроенные приложения (без модульных: они управляются modules.lua)
    function appStore.all()
        local list = {}
        for _, a in ipairs(appDefs()) do
            if not a.module then list[#list + 1] = a end
        end
        return list
    end

    function appStore.restoreAll()
        local s = st()
        local kept = {}
        -- Восстанавливаем только встроенные; состояние необязательных не меняем
        for _, a in ipairs(appDefs()) do
            if a.optional == true and appStore.hidden[a.id] == true then
                kept[a.id] = true
            end
        end
        appStore.hidden = kept
        appStore.save()
        s.appsStatus = msg("st_restored", "All applications restored")
    end

    function appStore.disk()
        local s = st()
        local disks = listDisks()
        if #disks == 0 then return nil, disks end
        s.appsDiskIdx = clampVal(s.appsDiskIdx or 1, 1, #disks)
        return disks[s.appsDiskIdx], disks
    end

    function appStore.scanDisks()
        local s = st()
        local found = {}
        for _, mount in ipairs(listDisks()) do
            local dir = mount .. "/axis-apps"
            local ok, items = pcall(fs.list, dir)
            if ok and type(items) == "table" then
                for _, name in ipairs(items) do
                    if name:lower():match("%.json$") then
                        local data = readJSONFile(dir .. "/" .. name)
                        if type(data) == "table" and type(data.id) == "string" then
                            found[#found + 1] = {
                                mount = mount,
                                id = data.id,
                                title = tostring(data.title or data.id),
                                icon = tostring(data.icon or "folder"),
                                file = dir .. "/" .. name,
                            }
                        end
                    end
                end
            end
        end
        table.sort(found, function(a, b)
            if a.mount == b.mount then return a.title:lower() < b.title:lower() end
            return a.mount < b.mount
        end)
        s.appsDiskApps = found
        return found
    end

    function appStore.moveToDisk(id, mount)
        local def = appStore.find(id)
        if not def then return false, msg("st_unknown", "Unknown application") end
        if def.protected then return false, msg("st_protected", "System application is protected") end
        if not mount then return false, msg("st_no_disk", "Insert a floppy disk first") end
        local dir = mount .. "/axis-apps"
        ensureDirs(dir)
        local ok = writeJSONFile(dir .. "/" .. id .. ".json", {
            format = "AxisApp", version = 1,
            id = def.id, title = def.title, icon = def.icon,
        })
        if not ok then return false, msg("st_write_err", "Could not write to disk") end
        -- Копируем файлы приложения, если они есть
        local src = "axis/apps/" .. id
        if fs.exists(src) then copyTree(src, dir .. "/" .. id) end
        appStore.hidden[id] = true
        appStore.save()
        closeApp(id)
        return true, string.format(msg("st_moved", "%s moved to disk"), def.title)
    end

    function appStore.remove(id)
        local def = appStore.find(id)
        if not def then return false, msg("st_unknown", "Unknown application") end
        if def.protected then return false, msg("st_protected", "System application is protected") end
        appStore.hidden[id] = true
        appStore.save()
        deleteTree("axis/apps/" .. id .. ".json")
        deleteTree("axis/apps/" .. id)
        closeApp(id)
        return true, string.format(msg("st_removed", "%s removed"), def.title)
    end

    function appStore.install(entry)
        if not entry or not entry.id then return false, msg("st_bad_manifest", "Bad manifest") end
        local def = appStore.find(entry.id)
        if not def then return false, msg("st_unsupported", "Unsupported application") end
        -- Если манифест с дискеты — копируем файлы приложения (при наличии)
        if entry.mount then
            local src = entry.mount .. "/axis-apps/" .. entry.id
            if fs.exists(src) then copyTree(src, "axis/apps/" .. entry.id) end
        end
        appStore.hidden[entry.id] = nil
        appStore.save()
        return true, string.format(msg("st_installed", "%s installed"), def.title)
    end

    -- Установка необязательного приложения из встроенного каталога
    function appStore.pkgInstall(id)
        local def = appStore.find(id)
        if not def then return false, msg("st_unknown", "Unknown application") end
        if def.optional ~= true then
            return false, formatTitle(msg("st_builtin", "%s is a built-in app"), def.title)
        end
        appStore.hidden[id] = nil
        appStore.save()
        return true, string.format(msg("st_installed", "%s installed"), def.title)
    end

    -- Удаление (скрытие) необязательного приложения
    function appStore.pkgRemove(id)
        local def = appStore.find(id)
        if not def then return false, msg("st_unknown", "Unknown application") end
        if def.optional ~= true then
            return false, formatTitle(msg("st_builtin", "%s is a built-in app"), def.title)
        end
        appStore.hidden[id] = true
        appStore.save()
        dropWindow(st(), id)
        return true, string.format(msg("st_removed", "%s removed"), def.title)
    end

    -- Экспорт приложения на дискету без скрытия и закрытия окна
    function appStore.exportToDisk(id, mount)
        local def = appStore.find(id)
        if not def then return false, msg("st_unknown", "Unknown application") end
        if def.protected then return false, msg("st_protected", "System application is protected") end
        if not mount then return false, msg("st_no_disk", "Insert a floppy disk first") end
        local dir = mount .. "/axis-apps"
        ensureDirs(dir)
        local ok = writeJSONFile(dir .. "/" .. id .. ".json", {
            format = "AxisApp", version = 1,
            id = def.id, title = def.title, icon = def.icon,
        })
        if not ok then return false, msg("st_write_err", "Could not write to disk") end
        local src = "axis/apps/" .. id
        if fs.exists(src) then copyTree(src, dir .. "/" .. id) end
        return true, string.format(msg("st_exported", "%s exported to disk"), def.title)
    end

    -- Установка приложения с дискеты по id или названию
    function appStore.pkgInstallFromDisk(id)
        local found = appStore.scanDisks()
        local entry = nil
        if type(id) == "string" then
            local target = id:lower()
            for _, e in ipairs(found) do
                if e.id == id or (type(e.title) == "string" and e.title:lower() == target) then
                    entry = e
                    break
                end
            end
        end
        if not entry then return false, msg("st_no_disk_pkg", "Package not found on disk") end
        return appStore.install(entry)
    end

    function appStore.deleteDiskApp(entry)
        if not entry or not entry.file then return false, msg("st_bad_manifest", "Bad manifest") end
        pcall(fs.delete, entry.file)
        local dir = fs.getDir(entry.file)
        local name = fs.getName(entry.file):gsub("%.json$", "")
        deleteTree(dir .. "/" .. name)
        appStore.scanDisks()
        return true, msg("st_disk_removed", "Removed from disk")
    end

    -- Начальная загрузка сохранённого списка скрытых приложений
    appStore.load()

    return appStore
end

-- Публичные помощники для JSON и каталогов (конфиги запуска/медиа)
function F.readJSON(path) return readJSONFile(path) end
function F.writeJSON(path, data) return writeJSONFile(path, data) end
function F.ensureDirs(path) ensureDirs(path) end

-- Калькулятор: обработка нажатия клавиши; изменяет таблицу calc на месте
-- calc = { display = "0", stored = 0, op = nil, fresh = false }
function F.calcPress(calc, key)
    local c = calc
    if type(c) ~= "table" or type(key) ~= "string" then return end

    if key == "C" then
        c.display = "0"
        c.stored = 0
        c.op = nil
        c.fresh = false
        return
    end

    if c.display == nil then c.display = "0" end
    if c.stored == nil then c.stored = 0 end
    if c.fresh == nil then c.fresh = false end

    if key:match("^[0-9]$") then
        local v = c.fresh and "0" or c.display
        if not c.fresh and #v >= 12 then return end
        c.fresh = false
        c.display = (v == "0") and key or (v .. key)
        return
    end
    if key == "." then
        local v = c.fresh and "0" or c.display
        if not v:find("%.") then
            c.fresh = false
            c.display = v .. "."
        end
        return
    end
    if key == "<" then
        if c.fresh then return end
        local s = c.display:sub(1, -2)
        c.display = (s == "" or s == "-") and "0" or s
        return
    end
    local num = tonumber(c.display) or 0
    if key == "+-" then c.display = tostring(-num); return end
    if key == "%" then c.display = tostring(num / 100); return end
    if key == "sqrt" then c.display = tostring(num >= 0 and math.sqrt(num) or 0); c.fresh = true; return end
    if key == "x2" then c.display = tostring(num * num); c.fresh = true; return end
    if key == "1/x" then c.display = tostring(num ~= 0 and (1 / num) or 0); c.fresh = true; return end
    if key == "|x|" then c.display = tostring(math.abs(num)); c.fresh = true; return end
    if key == "pi" then c.display = string.format("%.6f", math.pi); c.fresh = true; return end

    if key == "+" or key == "-" or key == "*" or key == "/" or key == "=" then
        local res = num
        if c.op and not c.fresh then
            if c.op == "+" then res = c.stored + num
            elseif c.op == "-" then res = c.stored - num
            elseif c.op == "*" then res = c.stored * num
            elseif c.op == "/" then res = (num ~= 0) and (c.stored / num) or 0 end
        end
        c.display = tostring(res)
        c.stored = res
        if key == "=" then c.op = nil else c.op = key end
        c.fresh = true
    end
end

return F
