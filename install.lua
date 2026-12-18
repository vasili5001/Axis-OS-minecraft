-- install.lua — быстрая установка/обновление Axis OS на компьютер CC: Tweaked.
-- Запуск:
--   wget run https://raw.githubusercontent.com/vasili5001/Axis-OS-minecraft/main/install.lua
--   wget run https://raw.githubusercontent.com/vasili5001/Axis-OS-minecraft/main/install.lua --lite
--   wget run https://raw.githubusercontent.com/vasili5001/Axis-OS-minecraft/main/install.lua --keep-data
-- Токен GitHub (для Private-репозитория) вводится при запуске через read("*"), хранится
-- только в памяти и никогда не записывается на диск.

-- ===== Настройки репозитория =====
local USER = "vasili5001"
local REPO = "Axis-OS-minecraft"
local BRANCH = "main"
-- Служебные пути, которые не скачиваются на компьютер (Lua-паттерны по нижнему регистру пути)
local SKIP = {
    "^%.git",                        -- .git, .gitignore, .gitattributes, .github/...
    "(^|/)__pycache__/", "%.pyc$", "%.pyo$",
    "^readme%.md$", "^license", "^tools/",
    "^install%.lua$",                -- сам установщик (запускается через wget run)
}
-- Что не скачивать в режиме --lite (тяжёлые видео и медиа)
local LITE_SKIP = { "^videos/", "^media/" }
-- Пользовательские настройки/файлы: при --keep-data существующие на диске не перезаписываются
local KEEP_DATA = {
    "axis/config.json", "axis/apps.json", "axis/media.json",
    "axis/config.cfg", "axis/chess.cfg", "axis/locale.json",
    "axis/chat_bridge.json", "axis/chat_history.json",
    "images/player_frame.pcimg",
    "downloads/", "apps/", "media/", ".trash/",
}
-- Минимальный запас свободного места после записи файла (байт)
local RESERVE = 1024
local UA = "Axis-OS-Installer"

-- ===== Аргументы командной строки =====
local optLite, optKeep = false, false
for _, a in ipairs({ ... }) do
    a = tostring(a):lower()
    if a == "--lite" then optLite = true
    elseif a == "--keep-data" then optKeep = true
    elseif a == "--help" or a == "-h" then
        print("Axis OS installer")
        print("  wget run <url>/install.lua [--lite] [--keep-data]")
        print("  --lite       skip videos/ and media/ (low disk space)")
        print("  --keep-data  keep existing settings, downloads and user files")
        return
    end
end

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

-- ===== Кодирование пути для URL (по сегментам; пробелы/спецсимволы/кириллица) =====
local function encSeg(seg)
    seg = tostring(seg)
    if type(textutils) == "table" and type(textutils.urlEncode) == "function" and not seg:find("[\128-\255]") then
        -- ASCII: textutils.urlEncode + исправление '+': в пути '+' — это плюс, а не пробел
        return (textutils.urlEncode(seg):gsub("%+", "%%20"))
    end
    -- Не-ASCII (кириллица и т.п.): побайтное percent-кодирование UTF-8
    return (seg:gsub("[^A-Za-z0-9%-_%.~]", function(c) return string.format("%%%02X", string.byte(c)) end))
end
local function encPath(p)
    local out = {}
    for seg in (tostring(p) .. "/"):gmatch("([^/]*)/") do out[#out + 1] = encSeg(seg) end
    return table.concat(out, "/")
end

-- ===== HTTP (токен только в локальной переменной и заголовке Authorization) =====
local token = ""
local function authHeaders(extra)
    local h = { ["User-Agent"] = UA }
    if type(extra) == "table" then for k, v in pairs(extra) do h[k] = v end end
    if token ~= "" then h["Authorization"] = "Bearer " .. token end
    return h
end

local function httpErrorText(err)
    err = tostring(err or "")
    local low = err:lower()
    if low:find("not enabled", 1, true) or low:find("disabled", 1, true) or low:find("http api is not available", 1, true) then
        return "HTTP is disabled: set http.enabled = true in computercraft-server.toml"
    end
    if low:find("not permitted", 1, true) then
        return err .. " (add api.github.com and raw.githubusercontent.com to http.rules)"
    end
    err = trim(err):gsub("%s+", " ")
    return err ~= "" and err or "network error"
end

-- Возвращает: body, code, err, headers. code == 0 — код ответа неизвестен.
local function fetch(url, headers, binary)
    if type(http) ~= "table" or type(http.get) ~= "function" then
        return nil, 0, "HTTP is disabled: set http.enabled = true in computercraft-server.toml"
    end
    local ok, h, err = pcall(http.get, url, headers, binary == true)
    if not ok then return nil, 0, httpErrorText(tostring(h)) end
    if not h then return nil, 0, httpErrorText(tostring(err)) end
    local code, hdrs = 0, nil
    pcall(function() code = tonumber((h.getResponseCode and h.getResponseCode())) or 0 end)
    pcall(function() hdrs = h.getResponseHeaders and h.getResponseHeaders() or nil end)
    local body = nil
    local okR, data = pcall(function() return h.readAll() end)
    if okR and type(data) == "string" then body = data end
    pcall(function() if h.close then h.close() end end)
    if body == nil then return nil, code, "connection error (empty response)", hdrs end
    return body, code, nil, hdrs
end

local function apiErrorText(code, body, hdrs)
    local msg = ""
    if type(body) == "string" and body ~= "" and type(textutils) == "table" and type(textutils.unserialiseJSON) == "function" then
        local ok, j = pcall(textutils.unserialiseJSON, body)
        if ok and type(j) == "table" and type(j.message) == "string" then msg = j.message end
    end
    msg = trim(msg):gsub("%s+", " ")
    if #msg > 110 then msg = msg:sub(1, 107) .. "..." end
    if code == 404 then
        return "404: repository or branch not found. If the repository is Private, run again and enter a GitHub token"
    elseif code == 401 then
        return "401: unauthorized (bad or expired GitHub token)"
    elseif code == 403 or code == 429 then
        local remain = nil
        if type(hdrs) == "table" then
            for k, v in pairs(hdrs) do if tostring(k):lower() == "x-ratelimit-remaining" then remain = tostring(v) end end
        end
        if code == 429 or remain == "0" or msg:lower():find("rate limit", 1, true) then
            return "GitHub API rate limit exceeded (" .. tostring(code) .. "). Wait a bit or use a token"
        end
        return tostring(code) .. ": access forbidden" .. (msg ~= "" and (" (" .. msg .. ")") or "")
    elseif code >= 400 then
        return tostring(code) .. ": " .. (msg ~= "" and msg or "HTTP error")
    end
    return nil
end

-- ===== Файловая система =====
local function fileExists(p) local ok, e = pcall(fs.exists, p); return ok and e == true end
local function fileSize(p) local ok, s = pcall(fs.getSize, p); return (ok and type(s) == "number") and s or 0 end
local function freeSpace()
    local ok, f = pcall(fs.getFreeSpace, "/")
    if ok and type(f) == "number" then return f end
    return nil
end
local function ensureDir(dir)
    local cur = ""
    for seg in tostring(dir):gmatch("[^/]+") do
        cur = (cur == "") and seg or (cur .. "/" .. seg)
        local exists, isDir = false, false
        pcall(function() exists = fs.exists(cur) == true; isDir = fs.isDir and fs.isDir(cur) == true end)
        if exists and not isDir then return false, "'" .. cur .. "' is not a directory" end
        if not exists then
            local ok, err = pcall(fs.makeDir, cur)
            if not ok then return false, tostring(err) end
        end
    end
    return true
end

local function matchesAny(path, patterns)
    for _, pat in ipairs(patterns) do if path:find(pat) then return true end end
    return false
end
local function keepDataHit(path)
    for _, k in ipairs(KEEP_DATA) do
        if path == k then return true end
        if k:sub(-1) == "/" and path:sub(1, #k) == k then return true end
    end
    return false
end
local function safePath(p)
    p = tostring(p or "")
    if p == "" or p:sub(1, 1) == "/" or p:find("\\", 1, true) or p:find("%.%.") or p:sub(-1) == "/" then return nil end
    return p
end
local function shortPath(p, w)
    p = tostring(p)
    if #p <= w then return p end
    return ".." .. p:sub(#p - w + 3)
end

-- ===== Старт =====
print("========================================")
print(" Axis OS installer")
print(" Repo: " .. USER .. "/" .. REPO .. " @ " .. BRANCH)
print(" Mode: " .. (optLite and "lite (skip videos/ + media/)" or "full") .. (optKeep and ", keep-data" or ""))
print("========================================")
print("GitHub token (Enter = skip for Public repo):")
local okRead, typed = pcall(read, "*")
token = trim((okRead and type(typed) == "string") and typed or "")
if token ~= "" then print("Token accepted (kept in memory only).") else print("No token: Public repo only.") end

print("Fetching file list from GitHub API...")
local apiUrl = ("https://api.github.com/repos/%s/%s/git/trees/%s?recursive=1"):format(USER, REPO, encPath(BRANCH))
local body, code, err, hdrs = fetch(apiUrl, authHeaders({ ["Accept"] = "application/vnd.github+json" }), false)
if not body then
    printError("Failed to get file list: " .. tostring(err))
    return
end
if code ~= 200 and code ~= 0 then
    printError("GitHub API error: " .. tostring(apiErrorText(code, body, hdrs)))
    return
end
local okJson, data = pcall(function() return textutils.unserialiseJSON(body) end)
if not okJson or type(data) ~= "table" or type(data.tree) ~= "table" then
    printError("GitHub API error: invalid JSON response")
    return
end
if data.truncated then print("[warn] GitHub returned a truncated file tree; some files may be missing.") end

local files, serviceSkipped, blobCount = {}, 0, 0
for _, e in ipairs(data.tree) do
    if type(e) == "table" and e.type == "blob" and type(e.path) == "string" then
        local p = safePath(e.path)
        if p then
            blobCount = blobCount + 1
            local low = p:lower()
            if matchesAny(low, SKIP) then
                serviceSkipped = serviceSkipped + 1
            else
                files[#files + 1] = { path = p, size = tonumber(e.size) or 0 }
            end
        end
    end
end
table.sort(files, function(a, b) return a.path < b.path end)
print(("Files in repo: %d (service skipped: %d), to process: %d"):format(blobCount, serviceSkipped, #files))

local stats = { ok = 0, skipped = 0, space = 0, errors = 0 }
local total = #files
local function line(i, path, status, reason)
    local st = status
    if reason and reason ~= "" then st = status .. " (" .. reason .. ")" end
    print(("[%d/%d] %s  %s"):format(i, total, shortPath(path, 36), st))
end
local function skipFile(i, path, reason, isSpace)
    stats.skipped = stats.skipped + 1
    if isSpace then stats.space = stats.space + 1 end
    line(i, path, "SKIP", reason)
end

for i, f in ipairs(files) do
    local path = f.path
    local low = path:lower()
    if optLite and matchesAny(low, LITE_SKIP) then
        skipFile(i, path, "lite")
    elseif optKeep and keepDataHit(path) and fileExists(path) then
        skipFile(i, path, "keep-data")
    else
        local exists, isDir = fileExists(path), false
        if exists then pcall(function() isDir = fs.isDir and fs.isDir(path) == true end) end
        if isDir then
            stats.errors = stats.errors + 1
            line(i, path, "FAIL", "target is a directory")
        else
            local oldSize = exists and fileSize(path) or 0
            local free = freeSpace()
            local avail = (free ~= nil) and (free + oldSize) or nil
            if avail ~= nil and avail < f.size + RESERVE then
                skipFile(i, path, ("no space: need %dB, free %dB"):format(f.size + RESERVE, avail), true)
            else
                local url = ("https://raw.githubusercontent.com/%s/%s/%s/%s"):format(USER, REPO, encPath(BRANCH), encPath(path))
                local rdata, rcode, rerr = fetch(url, authHeaders(), true)
                if not rdata then
                    stats.errors = stats.errors + 1
                    line(i, path, "FAIL", tostring(rerr))
                elseif rcode ~= 200 and rcode ~= 0 then
                    stats.errors = stats.errors + 1
                    line(i, path, "FAIL", "HTTP " .. tostring(rcode))
                else
                    local size = #rdata
                    local free2 = freeSpace()
                    local avail2 = (free2 ~= nil) and (free2 + oldSize) or nil
                    if avail2 ~= nil and avail2 < size + RESERVE then
                        skipFile(i, path, ("no space: need %dB, free %dB"):format(size + RESERVE, avail2), true)
                    else
                        local dir = path:match("^(.*)/[^/]+$")
                        local okDir, dirErr = true, nil
                        if dir then okDir, dirErr = ensureDir(dir) end
                        if not okDir then
                            stats.errors = stats.errors + 1
                            line(i, path, "FAIL", "mkdir: " .. tostring(dirErr))
                        else
                            local okW, wErr = pcall(function()
                                local fh = fs.open(path, "wb")
                                if not fh then error("cannot open file", 0) end
                                local okInner, ierr = pcall(function()
                                    local w = fh.write(rdata)
                                    if w == false then error("write failed", 0) end
                                end)
                                pcall(function() fh.close() end)
                                if not okInner then error(ierr, 0) end
                            end)
                            if okW then
                                stats.ok = stats.ok + 1
                                line(i, path, "OK")
                            else
                                stats.errors = stats.errors + 1
                                pcall(fs.delete, path)
                                line(i, path, "FAIL", trim(tostring(wErr)):gsub("%s+", " "))
                            end
                        end
                    end
                end
            end
        end
    end
end

-- ===== Итог =====
print("========================================")
print(("Done: %d downloaded, %d skipped, %d errors"):format(stats.ok, stats.skipped, stats.errors))
if stats.space > 0 then print(("  skipped due to low disk space: %d"):format(stats.space)) end
if optLite then print("  lite mode: videos/ and media/ were not downloaded") end
if stats.errors > 0 then
    printError(("Install finished with %d error(s). Not rebooting."):format(stats.errors))
    printError("Fix the problem above and run the installer again.")
    return
end

if stats.space > 0 then
    print("[!] Some files were skipped (low disk space) - the OS may be incomplete.")
    print("Reboot anyway? [y/N]")
    local okA, ans = pcall(read)
    ans = (okA and type(ans) == "string") and trim(ans):lower() or ""
    if ans ~= "y" and ans ~= "yes" then
        print("Not rebooting. Free some space and run the installer again.")
        return
    end
else
    print("Reboot now? [Y/n]")
    local okA, ans = pcall(read)
    ans = (okA and type(ans) == "string") and trim(ans):lower() or ""
    if ans == "n" or ans == "no" then
        print("Not rebooting. Type 'reboot' to start Axis OS.")
        return
    end
end
token = ""
sleep(1)
os.reboot()
