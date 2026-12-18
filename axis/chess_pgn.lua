-- axis/chess_pgn.lua — генератор и хранилище PGN для Axis 1 Chess.
-- Строго валидный PGN (Seven Tag Roster + UTCDate/UTCTime/TimeControl/Termination),
-- SAN берётся из истории партии (chess_core.moveText в момент хода),
-- даты — строго из os.epoch("utc") (не os.time/os.day), файлы — /downloads/chess/.
local P = {}

P.DIR = "downloads/chess"
P.MAX_FILES = 15
P.MIN_FREE = 8192
P.START_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
P.PASTEBIN_URL = "https://pastebin.com/api/api_post.php"

-- ===== Вспомогательное =====
local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

function P.escape(s)
    s = tostring(s or ""):gsub("[%z\1-\31\127]", " ")
    s = s:gsub("\\", "\\\\"):gsub('"', '\\"')
    return s
end

-- Безопасное имя для файла: транслит (если есть Tactility), только [%w%-_], без пробелов и спецсимволов
function P.sanitizeName(s, maxLen)
    s = tostring(s or "")
    if type(Tactility) == "table" and type(Tactility.translit) == "function" then
        local ok, t = pcall(Tactility.translit, s)
        if ok and type(t) == "string" then s = t end
    end
    s = s:gsub("[^%w%-_]", "")
    maxLen = tonumber(maxLen) or 22
    if #s > maxLen then s = s:sub(1, maxLen) end
    if s == "" then s = "Player" end
    return s
end

-- UTC-дата из epoch-миллисекунд (os.date("!*t") с запасным гражданским алгоритмом)
function P.utcParts(ms)
    local sec = math.floor((tonumber(ms) or 0) / 1000)
    if sec < 0 then sec = 0 end
    local ok, t = pcall(function()
        if type(os.date) == "function" then return os.date("!*t", sec) end
    end)
    if ok and type(t) == "table" and tonumber(t.year) and tonumber(t.month) and tonumber(t.day) then
        return { y = tonumber(t.year), mo = tonumber(t.month), d = tonumber(t.day), h = tonumber(t.hour) or 0, mi = tonumber(t.min) or 0, s = tonumber(t.sec) or 0 }
    end
    -- Запасной вариант (Howard Hinnant): дни от 1970-01-01 без os.time/os.day
    local days = math.floor(sec / 86400)
    local rem = sec - days * 86400
    local h = math.floor(rem / 3600); rem = rem - h * 3600
    local mi = math.floor(rem / 60); local s = rem - mi * 60
    local z = days + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local y = yoe + era * 400
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local d = doy - math.floor((153 * mp + 2) / 5) + 1
    local m = mp + ((mp < 10) and 3 or -9)
    if m <= 2 then y = y + 1 end
    return { y = y, mo = m, d = d, h = h, mi = mi, s = s }
end

function P.resultToken(result)
    if result == "white" then return "1-0" end
    if result == "black" then return "0-1" end
    return "1/2-1/2"
end
function P.fileResult(result)
    if result == "white" then return "1-0" end
    if result == "black" then return "0-1" end
    return "draw"
end

function P.termination(status)
    if status == "timeout" then return "Time forfeit" end
    if status == "aborted" then return "Abandoned" end
    return "Normal"
end

function P.comment(g)
    local stt, res = g.status, g.result
    if stt == "resigned" then return (res == "white") and "{Black resigns}" or "{White resigns}"
    elseif stt == "timeout" then return (res == "white") and "{Black forfeits on time}" or "{White forfeits on time}"
    elseif stt == "checkmate" then return "{Checkmate}"
    elseif stt == "stalemate" then return "{Stalemate}"
    elseif stt == "draw50" then return "{Draw - 50-move rule}"
    elseif stt == "draw_material" then return "{Draw - insufficient material}"
    elseif stt == "threefold" then return "{Draw - threefold repetition}"
    elseif stt == "draw_agreed" then return "{Draw by agreement}"
    elseif stt == "aborted" then return "{Abandoned}"
    end
    return nil
end

function P.timeControl(tc)
    if type(tc) ~= "table" then return "-" end
    local base = tonumber(tc.base) or 0
    if tc.unlimited or base <= 0 then return "-" end
    local inc = tonumber(tc.inc) or 0
    return tostring(math.floor(base / 1000)) .. "+" .. tostring(math.floor(inc / 1000))
end

-- Имя файла: YYYY-MM-DD_HHMM_<White>_vs_<Black>_<Result>.pgn (результат: 1-0 / 0-1 / draw)
function P.filename(meta)
    local t = P.utcParts(meta and meta.startedAt or 0)
    local dateDash = string.format("%04d-%02d-%02d", t.y, t.mo, t.d)
    local hhmm = string.format("%02d%02d", t.h, t.mi)
    local w = P.sanitizeName(meta and meta.white or "White", 22)
    local b = P.sanitizeName(meta and meta.black or "Black", 22)
    return string.format("%s_%s_%s_vs_%s_%s.pgn", dateDash, hhmm, w, b, P.fileResult(meta and meta.result))
end

-- ===== Сборка PGN =====
-- g: { history = {{text=..., san=..., side=...}, ...}, startFen, tc, status, result, pgnMeta = {event, site, white, black, startedAt} }
function P.build(g)
    g = g or {}
    local hist = g.history or {}
    local m = g.pgnMeta or {}
    local startFen = tostring(g.startFen or P.START_FEN)
    local isStart = (startFen == P.START_FEN)
    local startedAt = tonumber(m.startedAt) or tonumber(g.startedAt) or 0
    local t = P.utcParts(startedAt)
    local dateDot = string.format("%04d.%02d.%02d", t.y, t.mo, t.d)
    local utcTime = string.format("%02d:%02d:%02d", t.h, t.mi, t.s)
    local resToken = P.resultToken(g.result)
    local termination = P.termination(g.status)
    local tcStr = P.timeControl(g.tc)
    local white = tostring(m.white or "White")
    local black = tostring(m.black or "Black")
    local event = tostring(m.event or "Axis 1 Chess Match")
    local site = tostring(m.site or "Axis-1")
    local meta = {
        event = event, site = site, white = white, black = black,
        date = dateDot, utcDate = dateDot, utcTime = utcTime,
        result = resToken, resultFile = P.fileResult(g.result),
        termination = termination, timeControl = tcStr,
        startedAt = startedAt, moves = #hist,
    }
    meta.filename = P.filename({
        startedAt = startedAt, white = white, black = black, result = g.result,
    })

    local hdr = {}
    local function tag(k, v) hdr[#hdr + 1] = '[' .. k .. ' "' .. P.escape(v) .. '"]' end
    tag("Event", event)
    tag("Site", site)
    tag("Date", dateDot)
    tag("UTCDate", dateDot)
    tag("UTCTime", utcTime)
    tag("Round", "-")
    tag("White", white)
    tag("Black", black)
    tag("Result", resToken)
    tag("TimeControl", tcStr)
    tag("Termination", termination)
    if not isStart then
        tag("SetUp", "1")
        tag("FEN", startFen)
    end

    -- Тексты ходов (SAN) -> токены с номерами ходов
    local baseFull = tonumber(startFen:match("(%d+)%s*$")) or 1
    local firstSide = startFen:match(" b ") and -1 or 1
    local tokens = {}
    for i = 1, #hist do
        local e = hist[i]
        local san = trim(e.san or e.text or "")
        if san ~= "" then
            local side = e.side
            if side == nil then side = (i % 2 == 1) and firstSide or -firstSide end
            local num = baseFull + math.floor(((i - 1) + (firstSide == -1 and 1 or 0)) / 2)
            if side == 1 then
                tokens[#tokens + 1] = tostring(num) .. ". " .. san
            elseif i == 1 and firstSide == -1 then
                tokens[#tokens + 1] = tostring(num) .. "... " .. san
            else
                tokens[#tokens + 1] = san
            end
        end
    end
    local cmt = P.comment(g)
    if cmt then tokens[#tokens + 1] = cmt end
    tokens[#tokens + 1] = resToken

    -- Перенос строк ~80 символов
    local lines, cur = {}, ""
    for i = 1, #tokens do
        local tok = tokens[i]
        if cur == "" then
            cur = tok
        elseif #cur + 1 + #tok <= 80 then
            cur = cur .. " " .. tok
        else
            lines[#lines + 1] = cur
            cur = tok
        end
    end
    if cur ~= "" then lines[#lines + 1] = cur end

    local text = table.concat(hdr, "\n") .. "\n\n" .. table.concat(lines, "\n") .. "\n"
    return text, meta
end

-- ===== Файловые операции (/downloads/chess/) =====
function P.ensureDir()
    pcall(function()
        if type(fs) ~= "table" or type(fs.makeDir) ~= "function" then return end
        if type(fs.exists) == "function" then
            if not fs.exists(P.DIR) then pcall(fs.makeDir, P.DIR) end
        else
            pcall(fs.makeDir, P.DIR)
        end
    end)
end

function P.freeSpace(path)
    local f = nil
    local okF, v = pcall(fs.getFreeSpace, path or "/")
    if okF and type(v) == "number" then f = v end
    if f == nil then
        local ok2, v2 = pcall(fs.getFreeSpace, "")
        if ok2 and type(v2) == "number" then f = v2 end
    end
    return f
end

function P.listFiles()
    local out = {}
    pcall(function()
        if type(fs) ~= "table" or type(fs.list) ~= "function" then return end
        local ok, list = pcall(fs.list, P.DIR)
        if not ok or type(list) ~= "table" then return end
        for _, n in ipairs(list) do
            local name = tostring(n)
            if name:lower():match("%.pgn$") then
                local path = P.DIR .. "/" .. name
                local isdir = false
                pcall(function() if type(fs.isDir) == "function" then isdir = fs.isDir(path) == true end end)
                if not isdir then
                    local size = 0
                    pcall(function() size = tonumber(fs.getSize(path)) or 0 end)
                    out[#out + 1] = { name = name, path = path, size = size }
                end
            end
        end
    end)
    -- Новые (по дате в имени файла) первыми
    table.sort(out, function(a, b) return a.name > b.name end)
    return out
end

-- Оставить не больше maxFiles последних .pgn (удаляются самые старые)
function P.prune(maxFiles)
    maxFiles = tonumber(maxFiles) or P.MAX_FILES
    local files = P.listFiles()
    local removed = 0
    for i = maxFiles + 1, #files do
        local ok, res = pcall(fs.delete, files[i].path)
        if ok and res ~= false then removed = removed + 1 end
    end
    return removed
end

function P.read(path)
    local ok, text = pcall(function()
        if type(fs) ~= "table" or type(fs.open) ~= "function" then return nil end
        if type(fs.exists) == "function" and not fs.exists(path) then return nil end
        local f = fs.open(path, "r")
        if not f then return nil end
        local data = f.readAll()
        pcall(function() f.close() end)
        return data
    end)
    if ok and type(text) == "string" then return text end
    return nil
end

function P.delete(path)
    path = tostring(path or "")
    if path:sub(1, #P.DIR + 1) ~= (P.DIR .. "/") then return false end
    local ok, res = pcall(fs.delete, path)
    return ok and res ~= false
end

-- Сохранение PGN: (true, path) | (false, "low_space" | "write_failed")
function P.save(text, filename, opts)
    text = tostring(text or "")
    opts = opts or {}
    if type(fs) ~= "table" or type(fs.open) ~= "function" then return false, "write_failed" end
    P.ensureDir()
    local free = P.freeSpace("/")
    if free ~= nil and (free < P.MIN_FREE or free - #text < 1024) then return false, "low_space" end
    local name = tostring(filename or "game.pgn"):gsub("[^%w%._%-]", "_")
    if not name:lower():match("%.pgn$") then name = name .. ".pgn" end
    local path = P.DIR .. "/" .. name
    -- Коллизия имени с другим содержимым -> суффикс _2, _3, ...
    if type(fs.exists) == "function" and fs.exists(path) then
        local old = P.read(path)
        if old ~= text then
            local base = name:gsub("%.pgn$", "")
            for n = 2, 99 do
                local cand = P.DIR .. "/" .. base .. "_" .. tostring(n) .. ".pgn"
                if not fs.exists(cand) then path = cand; break end
            end
        end
    end
    local function writeTo(p)
        local ok, res = pcall(function()
            local f = fs.open(p, "w")
            if not f then return false end
            local w = f.write(text)
            pcall(function() f.close() end)
            return w ~= false and w ~= nil
        end)
        return ok and res == true
    end
    local wrote = false
    local tmp = path .. ".tmp"
    if writeTo(tmp) then
        local okM, moved = pcall(fs.move, tmp, path)
        if not okM or moved == false then
            pcall(fs.delete, path)
            okM, moved = pcall(fs.move, tmp, path)
        end
        if okM and moved ~= false then wrote = true else pcall(fs.delete, tmp) end
    end
    if not wrote then wrote = writeTo(path) end
    if not wrote then return false, "write_failed" end
    if not opts.noPrune then pcall(P.prune) end
    return true, path
end

-- ===== Дискета (To Disk) =====
-- Возвращает путь монтирования дискеты ("disk", "disk2", ...) или nil
function P.findDisk()
    local function validMount(mp)
        if type(mp) ~= "string" or mp == "" then return nil end
        mp = mp:gsub("^/+", "")
        if mp == "" then return nil end
        local okE, e = pcall(fs.exists, mp)
        if okE and e then return mp end
        return nil
    end
    if type(fs) ~= "table" then return nil end
    local sides = {}
    if type(peripheral) == "table" then
        if type(peripheral.getNames) == "function" then
            local okN, names = pcall(peripheral.getNames)
            if okN and type(names) == "table" then
                for _, n in ipairs(names) do
                    local okT, t = pcall(peripheral.getType, n)
                    if okT and t == "drive" then sides[#sides + 1] = tostring(n) end
                end
            end
        end
        for _, side in ipairs({ "left", "right", "top", "bottom", "back", "front" }) do
            local okT, t = pcall(peripheral.getType, side)
            if okT and t == "drive" then sides[#sides + 1] = side end
        end
        if #sides == 0 and type(peripheral.find) == "function" then
            local okF, obj = pcall(peripheral.find, "drive")
            if okF and obj ~= nil then
                local okH, has = pcall(function() return obj.hasData and obj.hasData() end)
                if okH and has then
                    local okM, mp = pcall(function() return obj.getMountPath and obj.getMountPath() end)
                    local m = validMount(okM and mp or nil)
                    if m then return m end
                end
            end
        end
    end
    for _, side in ipairs(sides) do
        if type(disk) == "table" and type(disk.hasData) == "function" then
            local okP, present = pcall(disk.isPresent, side)
            local okD, has = pcall(disk.hasData, side)
            if okP and present and okD and has then
                local okM, mp = pcall(disk.getMountPath, side)
                local m = validMount(okM and mp or nil)
                if m then return m end
            end
        elseif type(peripheral) == "table" and type(peripheral.call) == "function" then
            local okH, has = pcall(peripheral.call, side, "hasData")
            if okH and has then
                local okM, mp = pcall(peripheral.call, side, "getMountPath")
                local m = validMount(okM and mp or nil)
                if m then return m end
            end
        end
    end
    -- Fallback: смонтированные disk / diskN (как в functionality.lua / store.lua)
    local okM, mounts = pcall(function() return type(fs.getMounts) == "function" and fs.getMounts() or nil end)
    if okM and type(mounts) == "table" then
        for _, mm in ipairs(mounts) do
            local n = tostring(mm):gsub("^/+", "")
            if n:match("^disk%d*$") then
                local m = validMount(n)
                if m then return m end
            end
        end
    end
    for i = 0, 5 do
        local n = (i == 0) and "disk" or ("disk" .. tostring(i))
        local okE, e = pcall(fs.exists, n)
        local okD, d = pcall(fs.isDir, n)
        if okE and e and okD and d then return n end
    end
    return nil
end

-- Копирование PGN в корень дискеты: (true, path) | (false, "no_disk"|"low_space"|"write_failed")
function P.toDisk(text, filename)
    text = tostring(text or "")
    local mp = P.findDisk()
    if not mp then return false, "no_disk" end
    local free = P.freeSpace(mp)
    if free ~= nil and free < #text + 512 then return false, "low_space" end
    local name = tostring(filename or "game.pgn"):gsub("[^%w%._%-]", "_")
    if not name:lower():match("%.pgn$") then name = name .. ".pgn" end
    local target = mp .. "/" .. name
    local ok = pcall(function()
        local f = fs.open(target, "w")
        if not f then error("open") end
        local w = f.write(text)
        pcall(function() f.close() end)
        if w == false or w == nil then error("write") end
    end)
    if not ok then return false, "write_failed" end
    return true, target
end

-- ===== Pastebin / HTTP (асинхронно, через http.request в chess.lua) =====
function P.urlEncode(s)
    s = tostring(s or "")
    return (s:gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", string.byte(c)) end))
end

function P.pasteRequest(text, name, key, customUrl)
    text = tostring(text or "")
    if type(customUrl) == "string" and customUrl ~= "" and customUrl ~= P.PASTEBIN_URL then
        return customUrl, text, { ["Content-Type"] = "text/plain; charset=utf-8" }
    end
    local body = "api_dev_key=" .. P.urlEncode(key or "")
        .. "&api_option=paste"
        .. "&api_paste_code=" .. P.urlEncode(text)
        .. "&api_paste_format=text"
        .. "&api_paste_private=1"
        .. "&api_paste_name=" .. P.urlEncode(name or "axis_chess.pgn")
    return P.PASTEBIN_URL, body, { ["Content-Type"] = "application/x-www-form-urlencoded" }
end

function P.parsePasteResponse(body)
    if type(body) ~= "string" then return nil, "HTTP offline" end
    local s = trim(body)
    if s == "" then return nil, "HTTP offline" end
    local link = s:match("^(https?://[%w%.%-]+/[%w%._%-/]+)")
    if link then return link end
    local low = s:lower()
    if low:find("api_dev_key", 1, true) or low:find("bad api request", 1, true) then
        return nil, "Pastebin key needed"
    end
    return nil, "HTTP offline"
end

return P
