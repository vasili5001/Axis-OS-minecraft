-- axis/playerapp.lua — независимый пиксельный видеоплеер Player (формат .axv).
-- 16-цветная палитра CC:Tweaked (0..f), RLE-токены <цвет><длина> через пробел,
-- потоковое чтение readLine(), zero-gap масштабирование, diff-обновление GPU,
-- DFPWM-звук, Pocket-масштаб.

local PP = {}

PP.appId = "player"
PP.DIR = "media"
PP.PHOTO_PATH = "images/player_frame.pcimg"

-- Палитра CC:Tweaked 0..f (индекс 1..16): 0=white, 1=orange, ... f=black
PP.COLORS = {
    { 240, 240, 240 }, -- 0 white
    { 249, 128, 29  }, -- 1 orange
    { 199, 78,  189 }, -- 2 magenta
    { 58,  179, 239 }, -- 3 lightBlue
    { 254, 216, 61  }, -- 4 yellow
    { 128, 199, 65  }, -- 5 lime
    { 243, 139, 170 }, -- 6 pink
    { 87,  87,  87  }, -- 7 gray
    { 160, 160, 160 }, -- 8 lightGray
    { 34,  140, 140 }, -- 9 cyan
    { 123, 83,  178 }, -- a purple
    { 56,  103, 178 }, -- b blue
    { 128, 74,  43  }, -- c brown
    { 84,  109, 27  }, -- d green
    { 204, 76,  76  }, -- e red
    { 0,   0,   0   }, -- f black
}

local function clamp(v, mn, mx)
    if v < mn then return mn end
    if v > mx then return mx end
    return v
end

local function clampInt(v, mn, mx)
    v = tonumber(v)
    if not v then return mn end
    v = math.floor(v)
    if v < mn then v = mn end
    if v > mx then v = mx end
    return v
end

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Сырые форматы, которые конвертирует внешний tools/auto_decoder (показываются с пометкой [RAW])
PP.RAW_EXTS = {
    mp4 = true, mov = true, mkv = true, avi = true, webm = true, gif = true,
    mp3 = true, wav = true, ogg = true, flac = true, m4a = true,
}

local function fileExt(name)
    return tostring(name or ""):lower():match("%.([%w]+)$")
end

-- Служебные файлы (.git, .gitignore, *.tmp и т.п.) в списке /media не показываем
local function isServiceFile(name)
    name = tostring(name or "")
    if name == "" or name:sub(1, 1) == "." then return true end
    local low = name:lower()
    if low:match("%.tmp$") or low:match("%.part$") then return true end
    if low == "thumbs.db" or low == "desktop.ini" then return true end
    return false
end

local function ulen(s)
    if type(utf8Len) == "function" then return utf8Len(tostring(s or "")) end
    local n = 0
    for _ in tostring(s or ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do n = n + 1 end
    return n
end

local function uclip(s, w)
    s = tostring(s or "")
    w = math.max(0, math.floor(tonumber(w) or 0))
    if ulen(s) <= w then return s end
    if type(utf8Sub) == "function" then
        if w <= 1 then return utf8Sub(s, 1, w) end
        return utf8Sub(s, 1, w - 1) .. "~"
    end
    return s:sub(1, math.max(0, w - 1)) .. "~"
end

local function colorRGB(idx)
    local c = PP.COLORS[clampInt(idx, 0, 15) + 1] or PP.COLORS[1]
    return c[1], c[2], c[3]
end

local function fpsOf(pa)
    local fps = tonumber(pa and pa.fps) or 10
    if fps <= 0 then fps = 10 end
    if fps > 60 then fps = 60 end
    if fps < 1 then fps = 1 end
    return fps
end

function PP.ensureState()
    if type(state) ~= "table" then return nil end
    if type(state.playerApp) ~= "table" then
        state.playerApp = {
            files = {},
            sel = 1,
            fileScroll = 0,
            path = nil,
            name = nil,
            sourceW = 0,
            sourceH = 0,
            fps = 10,
            frameIndex = 0,
            totalFrames = 0,
            frame = nil,
            status = "idle", -- idle | stopped | playing | paused | error
            error = "",
            message = "",
            reader = nil,
            timerId = nil,
            hasAudioFile = false,
            audioPath = nil,
            kind = "none", -- none | axv | dfpwm (аудио без пары) | raw (ждёт auto_decoder)
            rawExt = nil,
            audio = {},
            cache = {},
            forceFull = true,
            stats = { fullRuns = 0, diffUpdates = 0, fullRects = 0, diffRects = 0, runs = 0, framesDecoded = 0, lastMode = "" },
        }
    end
    local pa = state.playerApp
    if type(pa.audio) ~= "table" then pa.audio = {} end
    if type(pa.cache) ~= "table" then pa.cache = {} end
    if type(pa.stats) ~= "table" then pa.stats = { fullRuns = 0, diffUpdates = 0, fullRects = 0, diffRects = 0, runs = 0, framesDecoded = 0 } end
    if type(pa.files) ~= "table" then pa.files = {} end
    if type(state.playerVolume) ~= "number" then state.playerVolume = 80 end
    if type(state.playerLoop) ~= "boolean" then state.playerLoop = false end
    return pa
end

function PP.parseHeader(line)
    line = tostring(line or ""):gsub("\r", "")
    local w, h, fps = line:match("^AXV1%s+(%d+)%s+(%d+)%s+([%d%.]+)")
    if not w then return nil, "invalid header" end
    w, h, fps = tonumber(w), tonumber(h), tonumber(fps) or 10
    if not w or not h or w < 1 or h < 1 or w > 512 or h > 512 then
        return nil, "bad dimensions"
    end
    if fps <= 0 then fps = 10 end
    return { w = math.floor(w), h = math.floor(h), fps = clamp(fps, 1, 60) }
end

-- Декодирование RLE-строки кадра: токены <hex-цвет><десятичная длина>,
-- разделённые пробелом/запятой/точкой с запятой (плоский порядок row-major).
-- Разделитель обязателен, иначе цвета 0..9 сливаются с длиной соседнего run.
function PP.decodeRLE(line, w, h)
    if type(line) ~= "string" then return nil, "empty frame" end
    w, h = tonumber(w), tonumber(h)
    if not w or not h or w < 1 or h < 1 then return nil, "bad size" end
    local total = w * h
    local lineLen = #line
    local pix = {}
    local pos = 0
    local i = 1
    while i <= lineLen and pos < total do
        -- Пропускаем разделители между токенами
        while i <= lineLen and line:sub(i, i):match("[%s,;]") do i = i + 1 end
        if i > lineLen then break end
        local j = i
        while j <= lineLen and not line:sub(j, j):match("[%s,;]") do j = j + 1 end
        local token = line:sub(i, j - 1)
        i = j
        local code = tonumber(token:sub(1, 1), 16)
        if not code then return nil, "bad color" end
        local rest = token:sub(2)
        if rest:sub(1, 1) == ":" or rest:sub(1, 1) == "*" or rest:sub(1, 1) == "x" then
            rest = rest:sub(2)
        end
        local cnt
        if rest == "" then
            cnt = 1
        else
            cnt = tonumber(rest)
        end
        if not cnt or cnt < 1 then return nil, "bad length" end
        cnt = math.floor(cnt)
        local upto = math.min(total, pos + cnt)
        for p = pos + 1, upto do pix[p] = code end
        pos = upto
    end
    if pos < total then return nil, "short frame" end
    local grid = {}
    for y = 1, h do
        local row = {}
        local base = (y - 1) * w
        for x = 1, w do row[x] = pix[base + x] or 0 end
        grid[y] = row
    end
    return grid
end

-- Кодирование кадра в RLE (для тестов и экспорта); токены разделены пробелом
function PP.encodeRLE(grid, w, h)
    local out = {}
    local prevCode, run = nil, 0
    local function flush()
        if prevCode ~= nil then
            out[#out + 1] = string.format("%x", prevCode) .. tostring(run)
        end
    end
    for y = 1, h do
        local row = grid[y] or {}
        for x = 1, w do
            local code = clampInt(row[x], 0, 15)
            if code == prevCode then
                run = run + 1
            else
                flush()
                prevCode, run = code, 1
            end
        end
    end
    flush()
    return table.concat(out, " ")
end

local function readLineClean(f)
    if not f or type(f.readLine) ~= "function" then return nil end
    local ok, line = pcall(f.readLine)
    if not ok then return nil end
    if line == nil then return nil end
    line = tostring(line):gsub("\r$", "")
    return line
end

local function readNextFrameLine(f)
    if not f then return nil end
    -- В тестовом/некоторых файловых API readLine на EOF может вернуть "".
    -- Пустые строки между кадрами не используются, поэтому "" = конец файла.
    local line = readLineClean(f)
    if line == nil or line == "" then return nil end
    if not line:match("%S") then return nil end
    return line
end

function PP.countFrames(path)
    local ok, f = pcall(fs.open, path, "r")
    if not ok or not f then return 0 end
    readLineClean(f) -- заголовок
    local count = 0
    while true do
        local line = readNextFrameLine(f)
        if line == nil then break end
        count = count + 1
    end
    pcall(function() f.close() end)
    return count
end

local function openReaderAtStart(path)
    local ok, f = pcall(fs.open, path, "r")
    if not ok or not f then return nil, "cannot open file" end
    local hline = readLineClean(f)
    local meta, err = PP.parseHeader(hline)
    if not meta then
        pcall(function() f.close() end)
        return nil, err
    end
    return f, meta
end

-- Автоподключение аудио: <имя>.axv -> <имя>.dfpwm в той же папке (/media)
local function findAudioPath(path)
    if type(path) ~= "string" or path == "" then return nil end
    local base = path:gsub("%.[Aa][Xx][Vv]$", "")
    local cand = base .. ".dfpwm"
    local ok, exists = pcall(fs.exists, cand)
    if ok and exists then return cand end
    -- Регистронезависимый запасной поиск (например, Clip.DFPWM)
    local dir, fname = base:match("^(.*)/([^/]+)$")
    if not dir then dir, fname = "", base end
    local listDir = (dir ~= "") and dir or "."
    local okL, list = pcall(fs.list, listDir)
    if okL and type(list) == "table" then
        local want = (fname .. ".dfpwm"):lower()
        for _, n in ipairs(list) do
            if tostring(n):lower() == want then
                local p = (dir ~= "") and (dir .. "/" .. tostring(n)) or tostring(n)
                local okE, e = pcall(fs.exists, p)
                if okE and e then return p end
            end
        end
    end
    return nil
end

local function hasSpeakerNow()
    if type(getBestSpeaker) == "function" then
        local ok, spk = pcall(getBestSpeaker)
        if ok and spk ~= nil then return true end
    end
    if type(peripheral) == "table" and type(peripheral.find) == "function" then
        local ok, sp = pcall(peripheral.find, "speaker")
        if ok and sp ~= nil then return true end
    end
    return false
end

function PP.invalidateRenderCache()
    if type(state) ~= "table" or type(state.playerApp) ~= "table" then return end
    local pa = state.playerApp
    pa.cache = {}
    pa.forceFull = true
end

local function closeAudioState(pa, stopSpeaker)
    local a = pa and pa.audio or {}
    if stopSpeaker then
        local name = a.speakerName
        if not name and type(Modules) == "table" and type(Modules.speakerName) == "function" then
            local ok, n = pcall(Modules.speakerName)
            if ok then name = n end
        end
        if name and type(Modules) == "table" and type(Modules.callPeriph) == "function" then
            pcall(Modules.callPeriph, name, "stop")
        else
            if type(getBestSpeaker) == "function" then
                local ok, spk = pcall(getBestSpeaker)
                if ok and spk and type(spk.stop) == "function" then pcall(spk.stop) end
            end
        end
    end
    if a.handle then pcall(function() a.handle.close() end) end
    a.handle = nil
    a.decoder = nil
    a.pending = nil
    a.busy = false
    a.busyUntil = 0
    a.eof = false
    a.bytesRead = 0
    a.chunks = 0
    a.skipped = 0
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

local function startAudioForPosition(pa)
    closeAudioState(pa, true)
    if not pa.hasAudioFile or not pa.audioPath then return false end
    if not hasSpeakerNow() then return false end
    local dec = getDfpwmDecoder()
    if not dec then return false end
    local ok, fh = pcall(fs.open, pa.audioPath, "rb")
    if not ok or not fh then return false end
    local a = pa.audio
    a.handle = fh
    a.decoder = dec
    a.eof = false
    a.busy = false
    a.busyUntil = 0
    a.pending = nil
    a.bytesRead = 0
    a.chunks = 0
    -- Приблизительная синхронизация с текущей позицией кадра
    local totalBytes = 0
    pcall(function() totalBytes = tonumber(fs.getSize(pa.audioPath)) or 0 end)
    local progress = 0
    if (pa.totalFrames or 0) > 1 then
        progress = clamp((tonumber(pa.frameIndex) or 0) / (pa.totalFrames - 1), 0, 1)
    end
    local skip = math.floor(totalBytes * progress)
    a.skipped = 0
    while skip > 0 do
        local chunk = nil
        local okR, r = pcall(function() return fh.read(math.min(8192, skip)) end)
        if okR then chunk = r end
        if not chunk or chunk == "" then break end
        skip = skip - #chunk
        a.skipped = a.skipped + #chunk
    end
    return true
end

local function stopTimer(pa)
    if pa and pa.timerId then
        pcall(os.cancelTimer, pa.timerId)
        pa.timerId = nil
    end
end

function PP.scheduleTimer(pa)
    if not pa then return end
    stopTimer(pa)
    if pa.status == "playing" then
        pa.timerId = os.startTimer(1 / fpsOf(pa))
    end
end

function PP.scanFiles()
    local pa = PP.ensureState()
    if not pa or type(fs) ~= "table" then return 0 end
    local oldPath = pa.path
    if type(fs.exists) == "function" then
        local okE, exists = pcall(fs.exists, PP.DIR)
        if not okE or not exists then pcall(fs.makeDir, PP.DIR) end
    end
    local ok, list = pcall(fs.list, PP.DIR)
    if not ok or type(list) ~= "table" then
        pcall(fs.makeDir, PP.DIR)
        ok, list = pcall(fs.list, PP.DIR)
    end
    local files, axvBases, dfpwmItems, rawItems = {}, {}, {}, {}
    if ok and type(list) == "table" then
        for _, rawName in ipairs(list) do
            local name = tostring(rawName)
            if not isServiceFile(name) then
                local path = PP.DIR .. "/" .. name
                local isdir = false
                if type(fs.isDir) == "function" then
                    local okD, d = pcall(fs.isDir, path)
                    isdir = okD and d == true
                end
                if not isdir then
                    local low = name:lower()
                    local size = 0
                    if type(fs.getSize) == "function" then
                        local okS, s = pcall(fs.getSize, path)
                        if okS then size = tonumber(s) or 0 end
                    end
                    if low:match("%.axv$") then
                        axvBases[low:gsub("%.axv$", "")] = true
                        files[#files + 1] = { name = name, path = path, size = size, kind = "axv" }
                    elseif low:match("%.dfpwm$") then
                        dfpwmItems[#dfpwmItems + 1] = { name = name, path = path, size = size, kind = "dfpwm", base = low:gsub("%.dfpwm$", "") }
                    else
                        local ext = low:match("%.([%w]+)$")
                        if ext and PP.RAW_EXTS[ext] then
                            rawItems[#rawItems + 1] = { name = name, path = path, size = size, kind = "raw", ext = ext }
                        end
                    end
                end
            end
        end
    end
    -- Парный .dfpwm (к существующему .axv) не дублируем в списке: он подключается автоматически
    for _, it in ipairs(dfpwmItems) do
        if not axvBases[it.base] then files[#files + 1] = it end
    end
    -- Сырые форматы не скрываем: [RAW] + подсказка Run auto_decoder
    for _, it in ipairs(rawItems) do files[#files + 1] = it end
    local kindOrder = { axv = 1, dfpwm = 2, raw = 3 }
    table.sort(files, function(a, b)
        local ka, kb = kindOrder[a.kind] or 9, kindOrder[b.kind] or 9
        if ka ~= kb then return ka < kb end
        return tostring(a.name):lower() < tostring(b.name):lower()
    end)
    pa.files = files
    pa.sel = clampInt(pa.sel or 1, 1, math.max(1, #files))
    if oldPath then
        for i, f in ipairs(files) do
            if f.path == oldPath then pa.sel = i break end
        end
    end
    pa.fileScroll = clampInt(pa.fileScroll or 0, 0, math.max(0, #files - 1))
    return #files
end

function PP.openFileByPath(path)
    local pa = PP.ensureState()
    if not pa or type(path) ~= "string" then return false end
    stopTimer(pa)
    closeAudioState(pa, true)
    if pa.reader then pcall(function() pa.reader.close() end); pa.reader = nil end
    pa.frame = nil
    pa.frameIndex = 0
    pa.totalFrames = 0
    pa.error = ""
    pa.message = ""
    pa.forceFull = true
    pa.audioPath = nil
    pa.hasAudioFile = false
    pa.audio = {}
    local lowPath = tostring(path):lower()
    local ext = fileExt(path)
    pa.kind = "axv"
    pa.rawExt = nil
    if lowPath:match("%.dfpwm$") then
        -- Аудио без пары .axv: воспроизводится через приложение Audio
        pa.kind = "dfpwm"
        pa.path = path
        pa.name = (type(fs.getName) == "function" and select(2, pcall(fs.getName, path))) or path:match("([^/]+)$") or path
        pa.status = "stopped"
        pa.message = Design.t("player_audio_open")
        pa.sourceW, pa.sourceH, pa.fps = 0, 0, 10
        pa.cache = {}
        return true
    elseif ext and PP.RAW_EXTS[ext] then
        -- Сырой формат (ещё не сконвертирован auto_decoder): не роняем плеер, показываем [RAW]
        pa.kind = "raw"
        pa.rawExt = ext
        pa.path = path
        pa.name = (type(fs.getName) == "function" and select(2, pcall(fs.getName, path))) or path:match("([^/]+)$") or path
        pa.status = "stopped"
        pa.message = Design.t("player_raw_hint")
        pa.sourceW, pa.sourceH, pa.fps = 0, 0, 10
        pa.cache = {}
        return true
    end
    local f, metaOrErr = openReaderAtStart(path)
    if not f then
        pa.status = "error"
        pa.error = tostring(metaOrErr)
        pa.path = path
        pa.name = fs.getName and fs.getName(path) or path
        pa.sourceW, pa.sourceH, pa.fps = 0, 0, 10
        pa.cache = {}
        return false
    end
    local meta = metaOrErr
    local line = readNextFrameLine(f)
    if line == nil then
        pcall(function() f.close() end)
        pa.status = "error"
        pa.error = "empty clip"
        pa.path = path
        pa.name = fs.getName and fs.getName(path) or path
        return false
    end
    local grid, err = PP.decodeRLE(line, meta.w, meta.h)
    if not grid then
        pcall(function() f.close() end)
        pa.status = "error"
        pa.error = tostring(err or "decode error")
        pa.path = path
        pa.name = fs.getName and fs.getName(path) or path
        return false
    end
    pa.path = path
    pa.name = fs.getName and fs.getName(path) or path
    pa.sourceW, pa.sourceH, pa.fps = meta.w, meta.h, meta.fps
    pa.reader = f
    pa.frame = grid
    pa.frameIndex = 0
    pa.totalFrames = PP.countFrames(path)
    if pa.totalFrames < 1 then pa.totalFrames = 1 end
    pa.status = "stopped"
    pa.audioPath = findAudioPath(path)
    pa.hasAudioFile = pa.audioPath ~= nil
    pa.audio = {}
    pa.cache = {}
    pa.stats.framesDecoded = (pa.stats.framesDecoded or 0) + 1
    for i, item in ipairs(pa.files or {}) do
        if item.path == path then pa.sel = i break end
    end
    return true
end

function PP.selectIndex(idx)
    local pa = PP.ensureState()
    if not pa or #pa.files == 0 then return false end
    idx = clampInt(idx, 1, #pa.files)
    pa.sel = idx
    local item = pa.files[idx]
    if item then
        -- Выбор файла состоялся даже если файл битый (UI покажет ошибку и должен перерисоваться)
        PP.openFileByPath(item.path)
        return true
    end
    return false
end

function PP.selectRelative(delta)
    local pa = PP.ensureState()
    if not pa or #pa.files == 0 then return false end
    local idx = ((clampInt(pa.sel, 1, #pa.files) - 1 + (tonumber(delta) or 1)) % #pa.files) + 1
    return PP.selectIndex(idx)
end

function PP.seekToFrame(idx)
    local pa = PP.ensureState()
    if not pa or not pa.path then return false end
    local total = math.max(1, tonumber(pa.totalFrames) or 1)
    idx = clampInt(idx, 0, total - 1)
    local f, metaOrErr = openReaderAtStart(pa.path)
    if not f then
        pa.status = "error"
        pa.error = tostring(metaOrErr)
        pa.forceFull = true
        return false
    end
    local meta = metaOrErr
    local line = nil
    local okSeek = true
    for i = 0, idx do
        line = readNextFrameLine(f)
        if line == nil then okSeek = false break end
    end
    if not okSeek or line == nil then
        pcall(function() f.close() end)
        return false
    end
    local grid, err = PP.decodeRLE(line, meta.w, meta.h)
    if not grid then
        pcall(function() f.close() end)
        pa.error = tostring(err or "decode error")
        pa.status = "error"
        pa.forceFull = true
        return false
    end
    if pa.reader then pcall(function() pa.reader.close() end) end
    pa.reader = f
    pa.frame = grid
    pa.frameIndex = idx
    pa.sourceW, pa.sourceH, pa.fps = meta.w, meta.h, meta.fps
    pa.forceFull = true
    pa.stats.framesDecoded = (pa.stats.framesDecoded or 0) + 1
    if pa.status == "playing" then
        startAudioForPosition(pa)
    end
    return true
end

function PP.seekFraction(frac)
    local pa = PP.ensureState()
    if not pa or not pa.path then return false end
    frac = clamp(tonumber(frac) or 0, 0, 1)
    local total = math.max(1, tonumber(pa.totalFrames) or 1)
    local idx = math.floor(frac * (total - 1) + 0.5)
    return PP.seekToFrame(idx)
end

-- .dfpwm без пары .axv: открыть дорожку в приложении Audio и запустить воспроизведение
function PP.openInAudioApp(path)
    if type(path) ~= "string" or path == "" then return false end
    local pa = PP.ensureState()
    if pa then
        pa.message = Design.t("player_audio_open")
        pa.error = ""
    end
    if type(openApp) == "function" then pcall(openApp, "audio") end
    if type(AudioApp) == "table" then
        if type(AudioApp.scanFiles) == "function" then pcall(AudioApp.scanFiles) end
        if type(AudioApp.openTrack) == "function" then pcall(AudioApp.openTrack, path, true) end
    end
    return true
end

function PP.play()
    local pa = PP.ensureState()
    if not pa then return false end
    if pa.status == "playing" then return true end
    if #pa.files == 0 then PP.scanFiles() end
    if pa.kind == "dfpwm" and pa.path then
        return PP.openInAudioApp(pa.path)
    end
    if pa.kind == "raw" then
        pa.error = ""
        pa.message = Design.t("player_raw_hint")
        return false
    end
    if not pa.path or (not pa.frame and pa.status ~= "error") then
        if #pa.files == 0 then return false end
        if not PP.openFileByPath(pa.files[clampInt(pa.sel or 1, 1, #pa.files)].path) then return false end
        if pa.kind == "dfpwm" and pa.path then return PP.openInAudioApp(pa.path) end
        if pa.kind == "raw" then
            pa.error = ""
            pa.message = Design.t("player_raw_hint")
            return false
        end
    end
    if pa.status == "error" and not pa.frame then
        if pa.path and not PP.openFileByPath(pa.path) then return false end
    end
    if not pa.frame then return false end
    if not pa.reader then
        if not PP.seekToFrame(pa.frameIndex or 0) then
            pa.status = "error"
            pa.error = pa.error ~= "" and pa.error or "cannot read frame"
            return false
        end
    end
    local total = math.max(1, tonumber(pa.totalFrames) or 1)
    if pa.status == "stopped" and pa.frameIndex >= total - 1 and pa.frameIndex > 0 then
        PP.seekToFrame(0)
    end
    if pa.status == "stopped" and pa.frameIndex == 0 and pa.totalFrames <= 1 and pa.reader and type(pa.reader.seek) ~= "function" then
        -- one-frame clip: keep reader; timer will stop at EOF
    end
    pa.status = "playing"
    pa.error = ""
    pa.forceFull = true
    PP.scheduleTimer(pa)
    startAudioForPosition(pa)
    return true
end

function PP.pause()
    local pa = PP.ensureState()
    if not pa then return false end
    if pa.status ~= "playing" then return false end
    pa.status = "paused"
    stopTimer(pa)
    closeAudioState(pa, true)
    pa.forceFull = true
    return true
end

function PP.stop()
    local pa = PP.ensureState()
    if not pa then return false end
    stopTimer(pa)
    closeAudioState(pa, true)
    pa.status = "stopped"
    pa.message = ""
    pa.error = ""
    if pa.path and pa.frame then
        PP.seekToFrame(0)
        pa.status = "stopped"
    else
        pa.frameIndex = 0
    end
    pa.forceFull = true
    return true
end

function PP.togglePlay()
    local pa = PP.ensureState()
    if not pa then return false end
    if pa.status == "playing" then return PP.pause() end
    return PP.play()
end

function PP.toggleLoop()
    local pa = PP.ensureState()
    if not pa then return false end
    state.playerLoop = not (state.playerLoop == true)
    pa.forceFull = true
    if type(saveUiConfig) == "function" then pcall(saveUiConfig, true) end
    return true
end

function PP.adjustVolume(delta)
    if type(state) ~= "table" then return false end
    state.playerVolume = clampInt((tonumber(state.playerVolume) or 80) + (tonumber(delta) or 0), 0, 100)
    if type(saveUiConfig) == "function" then pcall(saveUiConfig, true) end
    return true
end

function PP.onOpen()
    local pa = PP.ensureState()
    if not pa then return end
    PP.scanFiles()
    if #pa.files == 0 then
        stopTimer(pa)
        closeAudioState(pa, true)
        if pa.reader then pcall(function() pa.reader.close() end) end
        pa.reader = nil
        pa.path, pa.name = nil, nil
        pa.frame = nil
        pa.frameIndex, pa.totalFrames = 0, 0
        pa.sourceW, pa.sourceH, pa.fps = 0, 0, 10
        pa.status, pa.error, pa.message = "idle", "", ""
        pa.audioPath, pa.hasAudioFile, pa.audio = nil, false, {}
        pa.kind, pa.rawExt = "none", nil
        pa.cache = {}
        pa.forceFull = true
        return
    end
    if #pa.files > 0 then
        local exists = false
        if pa.path and type(fs.exists) == "function" then
            local ok, e = pcall(fs.exists, pa.path)
            exists = ok and e == true
        end
        if not exists or not pa.path then
            PP.openFileByPath(pa.files[clampInt(pa.sel or 1, 1, #pa.files)].path)
        elseif pa.kind == "axv" and not pa.frame then
            PP.openFileByPath(pa.path)
        elseif pa.kind == "axv" and not pa.reader then
            PP.seekToFrame(pa.frameIndex or 0)
        end
    end
end

function PP.onClose()
    local pa = PP.ensureState()
    if not pa then return end
    stopTimer(pa)
    closeAudioState(pa, true)
    if pa.reader then pcall(function() pa.reader.close() end); pa.reader = nil end
    pa.status = "stopped"
    PP.invalidateRenderCache()
end

function PP.stepPlayback(pa)
    if not pa or not pa.path then return false, false end
    if not pa.reader then
        pa.status = "error"
        pa.error = "reader closed"
        return true, true
    end
    local line = readNextFrameLine(pa.reader)
    if line == nil then
        pcall(function() pa.reader.close() end)
        pa.reader = nil
        if state.playerLoop == true then
            local f, meta = openReaderAtStart(pa.path)
            if not f then
                pa.status = "error"
                pa.error = tostring(meta or "open failed")
                return true, true
            end
            local line0 = readNextFrameLine(f)
            if line0 == nil then
                pcall(function() f.close() end)
                pa.status = "error"
                pa.error = "empty clip"
                return true, true
            end
            local grid, err = PP.decodeRLE(line0, meta.w, meta.h)
            if not grid then
                pcall(function() f.close() end)
                pa.status = "error"
                pa.error = tostring(err or "decode error")
                return true, true
            end
            pa.reader = f
            pa.frame = grid
            pa.frameIndex = 0
            pa.sourceW, pa.sourceH, pa.fps = meta.w, meta.h, meta.fps
            pa.stats.framesDecoded = (pa.stats.framesDecoded or 0) + 1
            startAudioForPosition(pa)
            return true, false
        end
        pa.status = "stopped"
        stopTimer(pa)
        closeAudioState(pa, true)
        pa.forceFull = true
        return true, true
    end
    local grid, err = PP.decodeRLE(line, pa.sourceW, pa.sourceH)
    if not grid then
        pcall(function() pa.reader.close() end)
        pa.reader = nil
        pa.status = "error"
        pa.error = tostring(err or "decode error")
        stopTimer(pa)
        closeAudioState(pa, true)
        return true, true
    end
    local total = math.max(1, tonumber(pa.totalFrames) or 1)
    pa.frame = grid
    pa.frameIndex = clampInt((tonumber(pa.frameIndex) or 0) + 1, 0, total - 1)
    pa.stats.framesDecoded = (pa.stats.framesDecoded or 0) + 1
    return true, false
end

-- Zero-gap отрисовка полного кадра: RLE по строкам, координаты от общих границ
function PP.drawFrameFull(frame, fw, fh, drawX, drawY, drawW, drawH)
    if type(frame) ~= "table" or fw < 1 or fh < 1 or drawW < 1 or drawH < 1 then return 0 end
    local sx, sy = drawW / fw, drawH / fh
    local rects = 0
    for y = 1, fh do
        local row = frame[y]
        if type(row) == "table" then
            local y1 = drawY + math.floor((y - 1) * sy)
            local y2 = drawY + math.floor(y * sy)
            local h = y2 - y1
            if h > 0 then
                local x = 1
                while x <= fw do
                    local code = clampInt(row[x], 0, 15)
                    local xNext = x + 1
                    while xNext <= fw and clampInt(row[xNext], 0, 15) == code do xNext = xNext + 1 end
                    local x1 = drawX + math.floor((x - 1) * sx)
                    local x2 = drawX + math.floor((xNext - 1) * sx)
                    local w = x2 - x1
                    if w > 0 then
                        local r, g, b = PP.COLORS[code + 1][1], PP.COLORS[code + 1][2], PP.COLORS[code + 1][3]
                        pcall(gpu.fillRect, disp, x1, y1, w, h, r, g, b)
                        rects = rects + 1
                    end
                    x = xNext
                end
            end
        end
    end
    return rects
end

-- Diff-отрисовка: только изменившиеся участки строк относительно прошлого кадра
function PP.drawFrameDiff(entry, newFrame, fw, fh)
    if not entry or type(entry.frame) ~= "table" or type(newFrame) ~= "table" then return nil end
    if entry.fw ~= fw or entry.fh ~= fh then return nil end
    local oldFrame = entry.frame
    local drawX, drawY = entry.drawX, entry.drawY
    local sx, sy = entry.sx, entry.sy
    if not drawX or not drawY or not sx or not sy then return nil end
    local rects = 0
    for y = 1, fh do
        local rowNew, rowOld = newFrame[y], oldFrame[y]
        if type(rowNew) == "table" and type(rowOld) == "table" then
            local y1 = drawY + math.floor((y - 1) * sy)
            local y2 = drawY + math.floor(y * sy)
            local h = y2 - y1
            if h > 0 then
                local x = 1
                while x <= fw do
                    local changed = clampInt(rowNew[x], 0, 15) ~= clampInt(rowOld[x], 0, 15)
                    if changed then
                        local spanStart = x
                        x = x + 1
                        while x <= fw and clampInt(rowNew[x], 0, 15) ~= clampInt(rowOld[x], 0, 15) do x = x + 1 end
                        local spanEnd = x - 1
                        local i = spanStart
                        while i <= spanEnd do
                            local code = clampInt(rowNew[i], 0, 15)
                            local j = i
                            while j < spanEnd and clampInt(rowNew[j + 1], 0, 15) == code do j = j + 1 end
                            local x1 = drawX + math.floor((i - 1) * sx)
                            local x2 = drawX + math.floor(j * sx)
                            local w = x2 - x1
                            if w > 0 then
                                local c = PP.COLORS[code + 1]
                                pcall(gpu.fillRect, disp, x1, y1, w, h, c[1], c[2], c[3])
                                rects = rects + 1
                            end
                            i = j + 1
                        end
                    else
                        x = x + 1
                    end
                end
            end
        end
    end
    entry.frame = newFrame
    return rects
end

-- Обновление только прогресс-бара и счётчика кадров при diff-шаге видео
local function drawProgressIncremental(prog, pa)
    if type(prog) ~= "table" or type(pa) ~= "table" then return 0 end
    local totalFrames = math.max(1, tonumber(pa.totalFrames) or 1)
    local curFrame = clampInt(pa.frameIndex or 0, 0, math.max(0, totalFrames - 1))
    local ops = 0
    drawBox(prog.mainX, prog.barY, prog.barW, prog.barH, prog.rad, prog.colBg, true)
    ops = ops + 1
    drawBox(prog.mainX, prog.barY, prog.barW, prog.barH, prog.rad, prog.colLine, false)
    ops = ops + 1
    local ratio = (totalFrames > 1) and (curFrame / (totalFrames - 1)) or 0
    ratio = clamp(ratio, 0, 1)
    if ratio > 0 then
        drawBox(prog.mainX, prog.barY, math.max(sp(2), math.floor(prog.barW * ratio)), prog.barH,
            prog.rad, prog.colAccent, true)
        ops = ops + 1
    end
    local infoTxt = Design.format("player_frame", curFrame + 1, totalFrames) .. "  "
        .. tostring(math.floor(fpsOf(pa))) .. " FPS"
    local infoW = measureLabelWidth(infoTxt, 7)
    drawLabel(infoTxt, prog.mainX + prog.mainW - infoW, prog.rowY, prog.colMuted, 7)
    ops = ops + 1
    return ops
end

local function currentScreenKey()
    if type(Screens) == "table" then
        local obj = currentRenderDisplay or Screens.primary
        if obj then return tostring(obj.name or obj.role or "primary") end
    end
    return "default"
end

function PP.render(th, cx, cy, cw, ch)
    local pa = PP.ensureState()
    if not pa or type(th) ~= "table" then return end
    local pad = sp(4)
    local gap = sp(6)
    local sideW = clamp(math.floor(cw * 0.30), math.min(sp(76), cw), sp(112))
    local sideX, sideY = cx, cy
    local mainX, mainY = cx + sideW + gap, cy
    local mainW = math.max(sp(40), cw - sideW - gap)

    -- ===== Список файлов /media =====
    drawLabel(clipTextToWidth(Design.t("player_files"), sideW, 8, "bold"), sideX, sideY, th.accent, 8, "bold")
    local listY = sideY + sp(13)
    local rowH = sp(17)
    local listH = math.max(sp(20), ch - sp(15))
    local maxRows = math.max(1, math.floor(listH / rowH))
    if #pa.files == 0 then
        drawLabel(clipTextToWidth(Design.t("player_no_files"), sideW, 7), sideX, listY + sp(2), th.muted, 7)
    else
        local sel = clampInt(pa.sel or 1, 1, #pa.files)
        local scroll = clampInt(pa.fileScroll or 0, 0, math.max(0, #pa.files - maxRows))
        if sel <= scroll then scroll = sel - 1 end
        if sel > scroll + maxRows then scroll = sel - maxRows end
        scroll = clampInt(scroll, 0, math.max(0, #pa.files - maxRows))
        pa.fileScroll = scroll
        for slot = 1, math.min(maxRows, #pa.files - scroll) do
            local idx = scroll + slot
            local item = pa.files[idx]
            local ry = listY + (slot - 1) * rowH
            local active = (idx == sel)
            drawBox(sideX, ry, sideW, rowH - sp(2), sp(3), active and th.card or th.bg, true)
            drawBox(sideX, ry, sideW, rowH - sp(2), sp(3), active and th.accent or th.line, false)
            local tag = (item.kind == "raw" and "[RAW] ") or ((item.kind == "dfpwm") and "[AUD] ") or ""
            local nameCol = active and th.fg or ((item.kind == "raw") and th.accent or th.muted)
            drawLabel(clipTextToWidth(tag .. tostring(item.name), sideW - sp(6), 7), sideX + sp(3), ry + sp(3),
                nameCol, 7, active and "bold" or nil)
            local idxRef = idx
            addZone(sideX, ry, sideW, rowH - sp(2), function() PP.selectIndex(idxRef) end)
        end
    end

    -- ===== Превью видео =====
    local controlsH = sp(58)
    local previewX, previewY = mainX, mainY
    local previewW, previewH = mainW, math.max(sp(30), ch - controlsH - sp(2))
    drawBox(previewX, previewY, previewW, previewH, sp(4), { 0, 0, 0 }, true)
    drawBox(previewX, previewY, previewW, previewH, sp(4), th.line, false)
    local fw, fh = tonumber(pa.sourceW) or 0, tonumber(pa.sourceH) or 0
    local currentEntry = nil
    if pa.frame and fw > 0 and fh > 0 then
        local availW, availH = math.max(1, previewW - sp(2)), math.max(1, previewH - sp(2))
        local sc = math.min(availW / fw, availH / fh)
        local drawW = math.max(1, math.floor(fw * sc))
        local drawH = math.max(1, math.floor(fh * sc))
        local drawX = previewX + math.floor((previewW - drawW) / 2)
        local drawY = previewY + math.floor((previewH - drawH) / 2)
        local sx, sy = drawW / fw, drawH / fh
        pa.stats.fullRuns = (pa.stats.fullRuns or 0) + 1
        local rects = PP.drawFrameFull(pa.frame, fw, fh, drawX, drawY, drawW, drawH)
        pa.stats.fullRects = (pa.stats.fullRects or 0) + rects
        pa.stats.lastMode = "full"
        local key = currentScreenKey()
        pa.cache = pa.cache or {}
        currentEntry = {
            frame = pa.frame, fw = fw, fh = fh,
            drawX = drawX, drawY = drawY, drawW = drawW, drawH = drawH,
            sx = sx, sy = sy,
            serial = tonumber(state.currentRenderSerial) or 0,
        }
        pa.cache[key] = currentEntry
        pa.forceFull = false
    elseif pa.kind == "raw" then
        local cx = previewX + previewW / 2
        local midY = previewY + math.floor(previewH / 2)
        drawCenteredLabel(clipTextToWidth(Design.t("player_raw_tag") .. " " .. tostring(pa.name or ""), previewW - sp(16), 11, "bold"),
            cx, midY - sp(16), th.accent, 11, "bold")
        drawCenteredLabel(clipTextToWidth(Design.t("player_raw_hint"), previewW - sp(16), 9), cx, midY - sp(2), th.fg, 9, "bold")
        drawCenteredLabel(clipTextToWidth(Design.t("player_raw_desc"), previewW - sp(16), 7), cx, midY + sp(12), th.muted, 7)
    elseif pa.kind == "dfpwm" then
        local cx = previewX + previewW / 2
        local midY = previewY + math.floor(previewH / 2)
        drawCenteredLabel(clipTextToWidth(Design.t("player_audio_only"), previewW - sp(16), 11, "bold"),
            cx, midY - sp(14), th.accent, 11, "bold")
        drawCenteredLabel(clipTextToWidth(tostring(pa.name or ""), previewW - sp(16), 8), cx, midY, th.fg, 8)
        drawCenteredLabel(clipTextToWidth(Design.t("player_audio_open"), previewW - sp(16), 7), cx, midY + sp(14), th.muted, 7)
    else
        local msg = pa.error ~= "" and Design.format("player_error", pa.error) or Design.t("player_empty")
        drawCenteredLabel(clipTextToWidth(msg, previewW - sp(8), 8), previewX + previewW / 2,
            previewY + math.floor(previewH / 2) - sp(4), pa.error ~= "" and th.accent or th.muted, 8)
    end

    -- ===== Кнопки управления =====
    local ctrlY = previewY + previewH + sp(4)
    local btnH = sp(18)
    local btnGap = sp(4)
    local playLabel = (pa.status == "playing") and Design.t("player_pause") or Design.t("player_play")
    local stopLabel = Design.t("player_stop")
    local loopLabel = Design.t("player_loop")
    local photoLabel = Design.t("player_photocraft")
    local function btnWidth(label, sz)
        return math.max(sp(24), measureLabelWidth(label, sz or 8) + sp(10))
    end
    local wPlay, wStop, wLoop, wPhoto = btnWidth(playLabel), btnWidth(stopLabel), btnWidth(loopLabel), btnWidth(photoLabel, 7)
    local total = wPlay + wStop + wLoop + wPhoto + btnGap * 3
    if total > mainW and total > 0 then
        local avail = math.max(sp(40), mainW - btnGap * 3)
        local scaleW = avail / total
        wPlay = math.max(sp(20), math.floor(wPlay * scaleW))
        wStop = math.max(sp(18), math.floor(wStop * scaleW))
        wLoop = math.max(sp(20), math.floor(wLoop * scaleW))
        wPhoto = math.max(sp(24), avail - wPlay - wStop - wLoop)
    end
    local function ctrlButton(label, x, y, w, h, active, fn, sz)
        if w <= 0 then return end
        drawBox(x, y, w, h, sp(4), active and th.accent or th.card, true)
        drawBox(x, y, w, h, sp(4), active and th.accent or th.line, false)
        drawCenteredLabel(clipTextToWidth(label, math.max(2, w - sp(6)), sz or 8), x + w / 2,
            y + math.floor((h - sp(10)) / 2) + sp(1), active and th.bg or th.fg, sz or 8, active and "bold" or nil)
        if fn then addZone(x, y, w, h, fn) end
    end
    local bx = mainX
    ctrlButton(playLabel, bx, ctrlY, wPlay, btnH, pa.status == "playing", function() PP.togglePlay() end, 8)
    bx = bx + wPlay + btnGap
    ctrlButton(stopLabel, bx, ctrlY, wStop, btnH, false, function() PP.stop() end, 8)
    bx = bx + wStop + btnGap
    ctrlButton(loopLabel, bx, ctrlY, wLoop, btnH, state.playerLoop == true, function() PP.toggleLoop() end, 8)
    bx = bx + wLoop + btnGap
    local photoX = mainX + mainW - wPhoto
    if photoX < bx then photoX = bx end
    ctrlButton(photoLabel, photoX, ctrlY, math.max(sp(16), mainX + mainW - photoX), btnH, false,
        function() PP.exportFrameToPhotoCraft() end, 7)

    -- ===== Прогресс =====
    local progY = ctrlY + btnH + sp(6)
    local totalFrames = math.max(1, tonumber(pa.totalFrames) or 1)
    local curFrame = clampInt(pa.frameIndex or 0, 0, math.max(0, totalFrames - 1))
    local infoTxt = Design.format("player_frame", curFrame + 1, totalFrames) .. "  " .. tostring(math.floor(fpsOf(pa))) .. " FPS"
    local infoW = measureLabelWidth(infoTxt, 7)
    local progW = math.max(sp(30), mainW - infoW - sp(6))
    local barH = sp(6)
    local barY = progY + sp(1)
    if currentEntry then
        currentEntry.progress = {
            mainX = mainX, mainW = mainW, rowY = progY,
            barY = barY, barW = progW, barH = barH, rad = math.floor(barH / 2),
            colBg = th.bg, colLine = th.line, colAccent = th.accent, colMuted = th.muted,
        }
    end
    drawBox(mainX, barY, progW, barH, math.floor(barH / 2), th.bg, true)
    drawBox(mainX, barY, progW, barH, math.floor(barH / 2), th.line, false)
    local ratio = (totalFrames > 1) and (curFrame / (totalFrames - 1)) or 0
    ratio = clamp(ratio, 0, 1)
    if ratio > 0 then
        drawBox(mainX, barY, math.max(sp(2), math.floor(progW * ratio)), barH, math.floor(barH / 2), th.accent, true)
    end
    drawLabel(infoTxt, mainX + mainW - infoW, progY, th.muted, 7)
    addZone(mainX, progY - sp(3), progW, barH + sp(8), function(clickX)
        if progW > 0 then
            PP.seekFraction(clamp((tonumber(clickX) or mainX) - mainX, 0, progW) / progW)
        end
    end)

    -- ===== Громкость / статус / звук =====
    local volY = progY + sp(13)
    local volBtnW, volBtnH = sp(16), sp(13)
    local function smallBtn(label, x, fn)
        drawBox(x, volY, volBtnW, volBtnH, sp(3), th.card, true)
        drawBox(x, volY, volBtnW, volBtnH, sp(3), th.line, false)
        drawCenteredLabel(label, x + volBtnW / 2, volY + sp(3), th.fg, 8, "bold")
        addZone(x, volY, volBtnW, volBtnH, fn)
    end
    local vx = mainX
    smallBtn("-", vx, function() PP.adjustVolume(-10) end)
    vx = vx + volBtnW + sp(3)
    local volPct = clampInt(state.playerVolume or 80, 0, 100)
    local volTxt = tostring(volPct) .. "%"
    drawLabel(volTxt, vx, volY + sp(3), th.fg, 7)
    vx = vx + measureLabelWidth(volTxt, 7) + sp(3)
    smallBtn("+", vx, function() PP.adjustVolume(10) end)
    vx = vx + volBtnW + sp(6)
    local hasAudio = pa.hasAudioFile == true
    local audioVal = Design.t("player_audio_off")
    if hasAudio then
        audioVal = Design.t("player_audio_on")
        if not hasSpeakerNow() then audioVal = audioVal .. " (" .. Design.t("player_no_speaker") .. ")" end
    end
    local audioTxt = Design.format("player_audio", audioVal)
    local statusTxt = pa.error ~= "" and Design.format("player_error", pa.error)
        or ((pa.kind == "raw" or pa.kind == "dfpwm") and pa.message ~= "" and pa.message)
        or (pa.message ~= "" and pa.message)
        or audioTxt
    local remainW = mainX + mainW - vx
    if remainW > sp(16) then
        drawLabel(clipTextToWidth(statusTxt, remainW, 7), vx, volY + sp(3),
            pa.error ~= "" and th.accent or th.muted, 7)
    end
    -- Подсказка внизу (если есть место)
    local hintY = volY + sp(14)
    if hintY + sp(8) <= cy + ch then
        drawLabel(clipTextToWidth(Design.t("player_hint"), mainW, 6), mainX, hintY, th.muted, 6)
    end
end

-- ===== Term / Pocket Computer рендер (масштаб под сетку терминала) =====
function PP.renderTerm(tw, th, put, zone, clip, C)
    local pa = PP.ensureState()
    if not pa then return end
    local contentTop, contentBottom = 4, math.max(4, th - 1)
    local usable = math.max(1, contentBottom - contentTop + 1)
    local reserve = math.min(4, math.max(0, usable - 1))
    local maxPreviewH = math.max(1, usable - reserve)
    local maxPreviewW = math.max(1, tw - 2)
    local srcW = math.max(1, tonumber(pa.sourceW) or 64)
    local srcH = math.max(1, tonumber(pa.sourceH) or 32)
    local cellH = maxPreviewH
    local cellW = math.floor(cellH * srcW / srcH + 0.5)
    if cellW > maxPreviewW then
        cellW = maxPreviewW
        cellH = math.max(1, math.floor(cellW * srcH / srcW + 0.5))
    end
    if cellW > maxPreviewW then cellW = maxPreviewW end
    if cellH > maxPreviewH then cellH = maxPreviewH end
    local previewX = math.floor((tw - cellW) / 2) + 1
    local previewY = contentTop
    if pa.frame and pa.sourceW > 0 and pa.sourceH > 0 then
        for py = 1, cellH do
            local sy = clampInt(math.floor((py - 0.5) * srcH / cellH) + 1, 1, srcH)
            local row = pa.frame[sy]
            if type(row) == "table" then
                for px = 1, cellW do
                    local sx = clampInt(math.floor((px - 0.5) * srcW / cellW) + 1, 1, srcW)
                    local code = clampInt(row[sx], 0, 15)
                    local function setCell(cx, cy, ch, fg, bg)
                        if type(TermBackend) == "table" and TermBackend.termSet then
                            TermBackend:termSet(cx, cy, ch, fg, bg)
                        elseif type(Backend) == "table" and Backend.setCell then
                            Backend:setCell(nil, cx, cy, ch, fg, bg)
                        end
                    end
                    setCell(previewX + px - 1, previewY + py - 1, " ", "0", string.format("%x", code))
                end
            end
        end
    else
        -- Сообщение центрируем по всей ширине окна (tw-2), а не по ширине превью:
        -- иначе на узком превью "Select a video" обрезалось до "Select a v~".
        local mw = math.max(1, tw - 2)
        local my = previewY + math.floor((cellH - 1) / 2)
        local function centerLine(row, text, col)
            if row < previewY or row >= previewY + cellH or row > contentBottom then return end
            local txt = uclip(text, mw)
            local mx = math.max(1, math.floor((tw - ulen(txt)) / 2) + 1)
            put(mx, row, txt, col, C.bg)
        end
        if pa.kind == "raw" then
            -- [RAW] + короткая подсказка всегда целиком, даже на Pocket 26x20
            centerLine(my - 1, "[RAW] " .. tostring(pa.rawExt or "") .. " " .. tostring(pa.name or ""), C.accent)
            centerLine(my + 1, Design.t("player_raw_hint"), C.fg)
            centerLine(my + 2, "tools/auto_decoder", C.muted)
        elseif pa.kind == "dfpwm" then
            centerLine(my - 1, "[AUD] " .. tostring(pa.name or ""), C.accent)
            centerLine(my + 1, "Play -> Audio", C.fg)
        elseif pa.error ~= "" then
            centerLine(my, Design.format("player_error", pa.error), C.accent)
        else
            centerLine(my, Design.t("player_empty"), C.muted)
        end
    end
    local ctrlY = previewY + cellH
    if ctrlY > contentBottom then return end
    -- Строка выбора файла
    local fname = pa.name or Design.t("player_no_files")
    if pa.kind == "raw" then fname = "[RAW] " .. fname elseif pa.kind == "dfpwm" then fname = "[AUD] " .. fname end
    local leftTok, rightTok = "[<]", "[>]"
    put(1, ctrlY, leftTok, C.accent, C.panel)
    zone(1, ctrlY, #leftTok, 1, function() PP.selectRelative(-1) end)
    local nameW = math.max(4, tw - #leftTok - #rightTok - 2)
    put(#leftTok + 2, ctrlY, uclip(fname, nameW), C.fg, C.panel)
    put(tw - #rightTok + 1, ctrlY, rightTok, C.accent, C.panel)
    zone(tw - #rightTok + 1, ctrlY, #rightTok, 1, function() PP.selectRelative(1) end)
    if ctrlY + 1 > contentBottom then return end
    -- Кнопки Play/Pause Stop Loop
    local row2 = ctrlY + 1
    local playTok = (pa.kind == "dfpwm" and "[Audio]") or ((pa.status == "playing") and "[Pause]" or "[Play]")
    local stopTok = "[Stop]"
    local loopTok = (state.playerLoop == true) and "[Loop*]" or "[Loop]"
    put(1, row2, playTok, pa.status == "playing" and C.accent or C.fg, C.card)
    zone(1, row2, #playTok, 1, function() PP.togglePlay() end)
    local stopX = 1 + #playTok + 1
    put(stopX, row2, stopTok, C.fg, C.card)
    zone(stopX, row2, #stopTok, 1, function() PP.stop() end)
    local loopX = stopX + #stopTok + 1
    put(loopX, row2, loopTok, state.playerLoop and C.accent or C.muted, C.card)
    zone(loopX, row2, #loopTok, 1, function() PP.toggleLoop() end)
    if ctrlY + 2 > contentBottom then return end
    -- Прогресс-бар
    local row3 = ctrlY + 2
    local barW = math.max(4, math.min(12, tw - 12))
    local ratio = 0
    local total = math.max(1, tonumber(pa.totalFrames) or 1)
    local cur = clampInt(pa.frameIndex or 0, 0, math.max(0, total - 1))
    if total > 1 then ratio = clamp(cur / (total - 1), 0, 1) end
    local filled = math.floor(barW * ratio + 0.5)
    if filled > barW then filled = barW end
    local bar = "[" .. string.rep("#", filled) .. string.rep("-", barW - filled) .. "]"
    put(1, row3, bar, C.accent, C.panel)
    local frameTxt = tostring(cur + 1) .. "/" .. tostring(total) .. " " .. tostring(math.floor(fpsOf(pa))) .. "fps"
    put(1 + #bar + 1, row3, clip(frameTxt, math.max(1, tw - #bar - 1)), C.muted, C.panel)
    zone(1, row3, barW + 2, 1, function(clickX, clickY)
        local cell = ((tonumber(clickX) or 6) / 6) / math.max(1, barW)
        PP.seekFraction(clamp(cell, 0, 1))
    end)
    if ctrlY + 3 > contentBottom then return end
    -- Громкость и PhotoCraft
    local row4 = ctrlY + 3
    local vx = 1
    put(vx, row4, "Vol-", C.muted, C.panel)
    zone(vx, row4, 4, 1, function() PP.adjustVolume(-10) end)
    vx = vx + 5
    local volTxt = tostring(clampInt(state.playerVolume or 80, 0, 100)) .. "%"
    put(vx, row4, volTxt, C.fg, C.panel)
    vx = vx + #volTxt + 1
    put(vx, row4, "+", C.accent, C.panel)
    zone(vx, row4, 1, 1, function() PP.adjustVolume(10) end)
    vx = vx + 2
    local photo = "[PhotoCraft]"
    local photoX = math.max(vx, tw - #photo + 1)
    if photoX <= tw then
        put(photoX, row4, clip(photo, tw - photoX + 1), C.accent, C.panel)
        zone(photoX, row4, math.min(#photo, tw - photoX + 1), 1, function() PP.exportFrameToPhotoCraft() end)
    end
end

-- ===== Экспорт стоп-кадра в PhotoCraft (.pcimg 32x20, v3, 16 цветов) =====
function PP.exportFrameToPhotoCraft(path)
    local pa = PP.ensureState()
    local outPath = path or PP.PHOTO_PATH
    if not pa or not pa.frame or not pa.sourceW or not pa.sourceH then
        if pa then pa.message = Design.t("player_no_frame") end
        return false
    end
    if pa.status == "playing" then pcall(PP.pause) end
    local sw, sh = pa.sourceW, pa.sourceH
    local grid = {}
    for py = 1, PC_H do
        local row = {}
        local sy = clampInt(math.floor((py - 0.5) * sh / PC_H) + 1, 1, sh)
        local srcRow = pa.frame[sy]
        for px = 1, PC_W do
            local sx = clampInt(math.floor((px - 0.5) * sw / PC_W) + 1, 1, sw)
            row[px] = clampInt(srcRow and srcRow[sx] or 0, 0, 15)
        end
        grid[py] = row
    end
    local palette = {}
    for i = 1, 16 do
        local c = PP.COLORS[i]
        palette[i] = { c[1], c[2], c[3] }
    end
    local payload = {
        format = "PhotoCraft",
        version = 3,
        width = PC_W,
        height = PC_H,
        active = 1,
        layers = { { name = "Player frame", visible = true, pixels = grid } },
        palette = palette,
    }
    local ok = pcall(function()
        local dir = outPath:match("^(.*)/[^/]+$")
        if dir and dir ~= "" and not fs.exists(dir) then pcall(fs.makeDir, dir) end
        local raw = textutils.serialiseJSON(payload)
        local f = assert(fs.open(outPath, "w"))
        f.write(raw)
        f.close()
    end)
    if not ok then
        pa.message = "Save failed"
        return false
    end
    pa.message = Design.format("player_saved_frame", outPath)
    -- Открываем кадр в PhotoCraft
    if type(pc) == "table" and type(pc.load) == "function" then
        pcall(pc.load, outPath)
    end
    if type(openApp) == "function" then
        pcall(openApp, "photocraft")
    end
    return true
end

function PP.onWheel(dir)
    local pa = PP.ensureState()
    if not pa then return false end
    local total = #pa.files
    if total <= 1 then return false end
    dir = tonumber(dir) or 0
    if dir == 0 then return false end
    return PP.selectRelative(dir)
end

function PP.onWheelVisible(dir, maxRows)
    local pa = PP.ensureState()
    if not pa or #pa.files == 0 then return false end
    local before = pa.fileScroll or 0
    pa.fileScroll = clampInt(before + (tonumber(dir) or 0), 0, math.max(0, #pa.files - math.max(1, tonumber(maxRows) or 1)))
    return pa.fileScroll ~= before
end

function PP.tick(now)
    local pa = PP.ensureState()
    if not pa then return false end
    now = tonumber(now) or os.clock()
    if pa.status ~= "playing" then return false end
    if not pa.hasAudioFile or not pa.audioPath then return false end
    local a = pa.audio
    if not a.handle then return false end
    if a.busy then
        if a.busyUntil and now >= a.busyUntil then
            a.busy = false
        else
            return false
        end
    end
    local changed = false
    if a.eof and not a.pending then
        closeAudioState(pa, false)
        return false
    end
    if not a.pending then
        local okR, chunk = pcall(function() return a.handle and a.handle.read(8192) end)
        if not okR then
            closeAudioState(pa, false)
            return false
        end
        if chunk == nil or chunk == "" then
            a.eof = true
            return false
        end
        a.bytesRead = (a.bytesRead or 0) + #chunk
        if not a.decoder then a.decoder = getDfpwmDecoder() end
        if not a.decoder then closeAudioState(pa, false); return false end
        local okD, samples = pcall(a.decoder, chunk)
        if not okD then closeAudioState(pa, false); return false end
        a.pending = samples
        changed = true
    end
    if a.pending then
        local spk = nil
        if type(getBestSpeaker) == "function" then
            local okS, s = pcall(getBestSpeaker)
            if okS and s then spk = s end
        end
        if not spk then return changed end
        local samples = a.pending
        local vol = clampInt(state.playerVolume or 80, 0, 100) / 100
        local okP, res = pcall(function() return spk.playAudio(samples, vol) end)
        if okP and res ~= false then
            a.pending = nil
            a.chunks = (a.chunks or 0) + 1
            a.busy = true
            local dur = math.max(0.03, (#samples / 48000) * 0.95)
            a.busyUntil = now + dur
            changed = true
        else
            a.busy = true
            a.busyUntil = now + 0.05
        end
    end
    return changed
end

-- Diff-обновление только видео-области на GPU-экранах, пересекающих окно Player
function PP.renderIncremental()
    local pa = PP.ensureState()
    if not pa or type(pa.frame) ~= "table" then return false end
    if renderEnabled == false then return false end
    if state.activeWin ~= "player" or (state.minimized and state.minimized["player"]) then return false end
    if isTermBridge or type(Screens) ~= "table" or type(Screens.displays) ~= "table" then return false end
    local wr = state.winRects and state.winRects["player"] or nil
    if type(wr) ~= "table" then return false end
    local fw, fh = tonumber(pa.sourceW) or 0, tonumber(pa.sourceH) or 0
    if fw < 1 or fh < 1 then return false end
    if type(withScreenRenderContext) ~= "function" then return false end
    local targets = {}
    for _, obj in ipairs(Screens.displays) do
        if obj.kind == "gpu" then
            local v = screenViewportRect(obj)
            if rectsIntersect(wr, v) then
                local key = tostring(obj.name or obj.role or "primary")
                local entry = pa.cache and pa.cache[key]
                local serial = tonumber(state.currentRenderSerial) or 0
                if not entry or entry.serial ~= serial or entry.fw ~= fw or entry.fh ~= fh then
                    return false
                end
                targets[#targets + 1] = { obj = obj, key = key }
            end
        end
    end
    if #targets == 0 then return false end
    local totalRects, totalUiOps = 0, 0
    for _, t in ipairs(targets) do
        local entry = pa.cache[t.key]
        local ok, res = withScreenRenderContext(t.obj, function()
            local rects = PP.drawFrameDiff(entry, pa.frame, fw, fh)
            if rects == nil then error("diff geometry mismatch") end
            local uiOps = drawProgressIncremental(entry.progress, pa)
            pcall(gpu.updateDisplay, disp)
            return { rects = rects, uiOps = uiOps }
        end)
        if not ok then return false end
        totalRects = totalRects + (tonumber(res and res.rects) or 0)
        totalUiOps = totalUiOps + (tonumber(res and res.uiOps) or 0)
    end
    pa.stats.diffUpdates = (pa.stats.diffUpdates or 0) + 1
    pa.stats.diffRects = (pa.stats.diffRects or 0) + totalRects
    pa.stats.lastDiffRects = totalRects
    pa.stats.lastDiffUiOps = totalUiOps
    pa.stats.lastMode = "diff"
    pa.lastDiffRects = totalRects
    return true
end

-- Колбэк таймера кадров (строго os.startTimer(1 / fps))
function PP.onTimerEvent(timerId)
    local pa = PP.ensureState()
    if not pa then return false end
    if pa.timerId ~= timerId or pa.status ~= "playing" then return false end
    pa.timerId = nil
    local changed, uiChanged = PP.stepPlayback(pa)
    if pa.status == "playing" then
        pa.timerId = os.startTimer(1 / fpsOf(pa))
    end
    if changed then
        if renderEnabled == false or state.renderEnabled == false then
            pa.needFullWake = true
        elseif state.activeWin ~= "player" or (state.minimized and state.minimized["player"]) then
            pa.needFullWake = true
        elseif uiChanged then
            if type(markWindowDirty) == "function" then pcall(markWindowDirty, "player") end
            if type(renderFrame) == "function" then pcall(renderFrame) end
        else
            local okInc = PP.renderIncremental()
            if not okInc then
                if type(markWindowDirty) == "function" then pcall(markWindowDirty, "player") end
                if type(renderFrame) == "function" then pcall(renderFrame) end
            end
        end
    end
    return changed
end

function PP.key(k, held)
    if not k then return false end
    if held then
        -- Разрешаем удержание только для громкости
        if k == keys.minus then return PP.adjustVolume(-5) end
        if k == keys.equals or k == keys.rightBracket then return PP.adjustVolume(5) end
        return k == keys.space or k == keys.left or k == keys.right or k == keys.up or k == keys.down
    end
    if k == keys.space then
        return PP.togglePlay()
    elseif k == keys.s then
        return PP.stop()
    elseif k == keys.l then
        return PP.toggleLoop()
    elseif k == keys.minus then
        return PP.adjustVolume(-10)
    elseif k == keys.equals or k == keys.rightBracket then
        return PP.adjustVolume(10)
    elseif k == keys.left then
        local pa = PP.ensureState()
        local total = math.max(1, tonumber(pa.totalFrames) or 1)
        return PP.seekToFrame(clampInt((pa.frameIndex or 0) - 1, 0, total - 1))
    elseif k == keys.right then
        local pa = PP.ensureState()
        local total = math.max(1, tonumber(pa.totalFrames) or 1)
        return PP.seekToFrame(clampInt((pa.frameIndex or 0) + 1, 0, total - 1))
    elseif k == keys.up then
        return PP.selectRelative(-1)
    elseif k == keys.down then
        return PP.selectRelative(1)
    elseif k == keys.p or k == keys.f6 then
        return PP.exportFrameToPhotoCraft()
    end
    return false
end

function PP.isApp(id)
    return id == PP.appId
end

return PP
