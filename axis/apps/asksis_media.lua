-- axis/apps/asksis_media.lua — медиа-мост Asksis: видео/аудио-поток с бэкенда, фоновое радио .dfpwm.
-- Протокол: WS (http.websocketAsync) с автоматическим fallback на порционный HTTP
-- (/api/stream/info + /api/stream/chunk?index=N). Вся синхронизация — по os.epoch("utc"),
-- входной буфер 1 c в ОЗУ; на диск CC ничего не сохраняется. Без блокирующих задержек.
local M = {}
M.BUFFER_MS = 1000
M.MAX_QUEUE_MS = 2500

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64MAP = {}
for i = 1, #B64 do B64MAP[B64:sub(i, i)] = i - 1 end

function M.b64decode(s)
    s = tostring(s or ""):gsub("[^" .. B64 .. "=]", "")
    local out, cur, bits = {}, 0, 0
    for i = 1, #s do
        local ch = s:sub(i, i)
        if ch == "=" then break end
        local d = B64MAP[ch]
        if d then
            cur = cur * 64 + d
            bits = bits + 6
            if bits >= 8 then
                bits = bits - 8
                local shift = 2 ^ bits
                out[#out + 1] = string.char(math.floor(cur / shift) % 256)
                cur = cur % shift
            end
        end
    end
    return table.concat(out)
end

local function nowMs()
    if type(os) == "table" and type(os.epoch) == "function" then
        local ok, v = pcall(os.epoch, "utc")
        if ok and type(v) == "number" then return v end
    end
    return 0
end
M.nowMs = nowMs

local function enc(s)
    return (tostring(s or ""):gsub("[^A-Za-z0-9%-_%.~]", function(c) return string.format("%%%02X", string.byte(c)) end))
end

local function jsonDecode(raw)
    if type(textutils) ~= "table" or type(textutils.unserialiseJSON) ~= "function" then return nil end
    local ok, d = pcall(textutils.unserialiseJSON, raw)
    return ok and d or nil
end

local function clamp(v, mn, mx) if v < mn then return mn elseif v > mx then return mx else return v end end

local function getSpeakers()
    if type(AudioApp) == "table" and type(AudioApp.getSpeakers) == "function" then
        local ok, list = pcall(AudioApp.getSpeakers)
        if ok and type(list) == "table" and #list > 0 then return list end
    end
    local out = {}
    if type(peripheral) == "table" and type(peripheral.find) == "function" then
        local ok, obj = pcall(peripheral.find, "speaker")
        if ok and type(obj) == "table" and type(obj.playAudio) == "function" then out[1] = { name = "find", obj = obj } end
    end
    if #out == 0 and type(speaker) == "table" and type(speaker.playAudio) == "function" then out[1] = { name = "direct", obj = speaker } end
    if #out == 0 and type(_G) == "table" and type(_G.TEST) == "table" and type(_G.TEST.speakerObj) == "table" then
        out[1] = { name = "test", obj = _G.TEST.speakerObj }
    end
    return out
end
M.getSpeakers = getSpeakers

local function createDecoder()
    local mod = nil
    if type(require) == "function" then
        local ok, m = pcall(require, "cc.audio.dfpwm")
        if ok and type(m) == "table" then mod = m end
    end
    if not mod and type(cc) == "table" and type(cc.audio) == "table" then mod = cc.audio.dfpwm end
    if type(mod) ~= "table" or type(mod.make_decoder) ~= "function" then return nil end
    local ok, dec = pcall(mod.make_decoder)
    return ok and type(dec) == "function" and dec or nil
end

local function stopSpeakers()
    for _, sp in ipairs(getSpeakers()) do
        pcall(function() if type(sp.obj.stop) == "function" then sp.obj.stop() end end)
    end
end

-- ===== Состояние (один экземпляр на компьютер) =====
local S = nil
local function ensureState()
    if S then return S end
    S = {
        status = "idle", error = "", title = "", source = "stream", paused = false,
        volume = 70, videoEnabled = true, audioOnly = false,
        frames = {}, audio = {}, currentFrame = nil, frameSerial = 0,
        offsetMs = nil, maxTs = 0, ended = false, lastReq = nil, lastUrl = nil,
        wsUrl = nil, ws = nil, wsConnectDeadline = 0, pending = {}, seq = 0,
        httpStream = nil, nextChunk = 0, chunkToken = nil, chunkPending = false, chunkInfo = nil,
        radioHandle = nil, radioKind = nil, busyUntil = 0, decoder = nil,
        pauseStarted = 0, onUpdate = nil, mode = "gpu",
    }
    return S
end

function M.getState() return ensureState() end
function M.init() ensureState(); return S end

local function notify()
    local s = ensureState()
    if type(s.onUpdate) == "function" then pcall(s.onUpdate) end
end

local function closeSocket()
    local s = ensureState()
    if s.ws then
        pcall(function() if type(s.ws.close) == "function" then s.ws.close() end end)
        s.ws = nil
    end
    s.wsConnected = false
end

local function cancelPending(s)
    for _, p in ipairs(s.pending) do
        if p.handle then pcall(function() if type(p.handle.close) == "function" then p.handle.close() end end) end
    end
    s.pending = {}
    s.chunkPending = false
end

local function closeRadio(s)
    if s.radioHandle then
        pcall(function() if type(s.radioHandle.close) == "function" then s.radioHandle.close() end end)
        s.radioHandle = nil
    end
    s.radioKind = nil
end

local function resetQueues(s)
    s.frames, s.audio = {}, {}
    s.currentFrame = nil
    s.offsetMs = nil
    s.maxTs = 0
    s.ended = false
    s.chunkPending = false
    s.nextChunk = 0
    s.chunkToken = nil
    s.chunkInfo = nil
    s.busyUntil = 0
    s.pauseStarted = 0
    s.playbackStarted = false
end

-- Полная остановка: закрывает сокет/HTTP, глушит speaker, чистит ОЗУ.
function M.stop()
    local s = ensureState()
    closeSocket()
    cancelPending(s)
    closeRadio(s)
    stopSpeakers()
    resetQueues(s)
    s.status = "stopped"
    s.error = ""
    s.paused = false
    s.httpStream = nil
    s.wsUrl = nil
    s.audioOnly = false
    s.videoEnabled = true
    notify()
    return true
end

function M.setVolume(v)
    local s = ensureState()
    s.volume = clamp(math.floor(tonumber(v) or s.volume), 0, 100)
    notify()
    return s.volume
end
function M.adjustVolume(delta)
    local s = ensureState()
    return M.setVolume(s.volume + (tonumber(delta) or 0))
end

function M.pause()
    local s = ensureState()
    if s.status ~= "playing" and s.status ~= "buffering" then return false end
    if s.paused then return true end
    s.paused = true
    s.pauseStarted = nowMs()
    stopSpeakers()
    notify()
    return true
end

function M.resume()
    local s = ensureState()
    if not s.paused then return false end
    local dt = nowMs() - (s.pauseStarted or nowMs())
    if s.offsetMs then s.offsetMs = s.offsetMs + dt end
    s.paused = false
    s.pauseStarted = 0
    notify()
    return true
end

function M.togglePause()
    local s = ensureState()
    if s.paused then return M.resume() end
    return M.pause()
end

local function speakerVolume()
    local s = ensureState()
    local v = (tonumber(s.volume) or 70) / 100
    if type(state) == "table" and state.soundOn == false then v = 0 end
    return clamp(v, 0, 1)
end

local function playSamples(samples)
    if type(samples) ~= "table" or #samples == 0 then return false end
    local spks = getSpeakers()
    if #spks == 0 then return false end
    local vol = speakerVolume()
    local played = false
    for _, sp in ipairs(spks) do
        local ok, res = pcall(function() return sp.obj.playAudio(samples, vol) end)
        if ok and res ~= false then played = true end
    end
    if played then
        local s = ensureState()
        s.busyUntil = nowMs() + math.max(30, (#samples / 48000) * 920)
    end
    return played
end

-- ===== Построение URL потока =====
local function wsBase(backend)
    local b = tostring(backend or ""):gsub("/+$", "")
    if b:match("^https://") then return (b:gsub("^https://", "wss://")) end
    if b:match("^http://") then return (b:gsub("^http://", "ws://")) end
    return b
end
M.wsBase = wsBase

function M.buildStreamUrls(req, screen, audioOnly, videoEnabled)
    local backend = tostring(req.backend or ""):gsub("/+$", "")
    screen = screen or {}
    local q = "id=" .. enc(req.id or "")
        .. "&mode=" .. enc(screen.mode or "gpu")
        .. "&w=" .. tostring(math.floor(tonumber(screen.w) or 64))
        .. "&h=" .. tostring(math.floor(tonumber(screen.h) or 32))
        .. "&fps=" .. tostring(math.floor(tonumber(screen.fps) or 10))
        .. "&audio=1&video=" .. ((videoEnabled == false) and "0" or "1")
    if (not req.isCode and req.id and #tostring(req.id) == 11 and tostring(req.id):match("^[%w_-]+$")) then q = q .. "&yt=" .. enc(req.id) end
    if req.isCode then q = q .. "&code=" .. enc(req.id) end
    return {
        ws = wsBase(backend) .. "/ws/stream?" .. q,
        info = backend .. "/api/stream/info?" .. q,
        chunkBase = backend .. "/api/stream/chunk?",
        query = q,
    }
end

-- ===== Собственный HTTP для info/chunk/radio =====
local function httpGet(s, url, tag, cb, timeoutMs)
    if type(http) ~= "table" or type(http.request) ~= "function" then
        cb(false, "HTTP disabled"); return false
    end
    local ok, res, err = pcall(http.request, url, nil, { ["User-Agent"] = "AsksisBrowser-AxisOS/1.0 (CC-Tweaked)", ["Accept"] = "application/json, */*" })
    if not ok or not res then cb(false, tostring(err or res or "HTTP error")); return false end
    s.seq = s.seq + 1
    s.pending[#s.pending + 1] = {
        seq = s.seq, url = tostring(url), tag = tag, cb = cb,
        deadline = nowMs() + (tonumber(timeoutMs) or 12000),
        handle = type(res) == "table" and res or nil,
    }
    return true
end

-- Обработка http_success/http_failure, относящихся к медиа. Возвращает true, если событие наше.
function M.onHttp(event, a, b, c)
    local s = S
    if not s then return false end
    local url = tostring(a or "")
    local idx, p
    for i, e in ipairs(s.pending) do if e.url == url then idx, p = i, e break end end
    if not idx then return false end
    table.remove(s.pending, idx)
    if event == "http_success" then
        local handle = b
        if type(handle) ~= "table" and type(c) == "table" then handle = c end
        if type(handle) ~= "table" and p.handle then handle = p.handle end
        local okR, raw = pcall(function()
            if type(handle) == "table" and type(handle.readAll) == "function" then return handle.readAll() end
            return nil
        end)
        pcall(function() if type(handle) == "table" and type(handle.close) == "function" then handle.close() end end)
        if okR and type(raw) == "string" and raw ~= "" then
            pcall(p.cb, true, raw, {})
        else
            pcall(p.cb, false, "Read failed")
        end
    else
        local err = b
        if type(err) == "table" then
            pcall(function() if type(err.close) == "function" then err.close() end end)
            err = c
        end
        pcall(p.cb, false, tostring(err or "HTTP failure"))
    end
    return true
end

-- ===== Обработка сообщений потока (WS и chunked HTTP) =====
local function enqueueFrame(s, msg)
    if not s.videoEnabled then return end
    local fr = { ts = tonumber(msg.ts) or 0, fmt = tostring(msg.fmt or "palette") }
    if fr.fmt == "jpeg" then
        local data = msg.data
        if type(data) ~= "string" then return end
        fr.data = M.b64decode(data)
        fr.w = tonumber(msg.w) or 0
        fr.h = tonumber(msg.h) or 0
    elseif fr.fmt == "palette" then
        fr.rows = type(msg.rows) == "table" and msg.rows or {}
        fr.w = tonumber(msg.w) or (type(fr.rows[1]) == "string" and #fr.rows[1]) or 0
        fr.h = tonumber(msg.h) or #fr.rows
    else
        return
    end
    s.frames[#s.frames + 1] = fr
    if fr.ts > s.maxTs then s.maxTs = fr.ts end
end

local function enqueueAudio(s, msg)
    local data = msg.data
    if type(data) ~= "string" then return end
    local bytes = M.b64decode(data)
    if #bytes == 0 then return end
    local ts = tonumber(msg.ts) or 0
    s.audio[#s.audio + 1] = { ts = ts, bytes = bytes }
    if ts > s.maxTs then s.maxTs = ts end
end

local function handleStreamMsg(s, msg, fromChunk)
    if type(msg) == "string" then msg = jsonDecode(msg) end
    if type(msg) ~= "table" then return false end
    local t = tostring(msg.t or msg.type or "")
    if t == "meta" then
        s.title = tostring(msg.title or s.title or "")
        s.channel = tostring(msg.channel or s.channel or "")
        s.duration = tonumber(msg.duration) or s.duration or 0
        if msg.title then s.title = tostring(msg.title) end
        if s.status == "connecting" then s.status = "buffering" end
        return true
    elseif t == "frame" then
        enqueueFrame(s, msg); return true
    elseif t == "audio" then
        enqueueAudio(s, msg); return true
    elseif t == "chunk" then
        if type(msg.items) == "table" then
            for _, it in ipairs(msg.items) do handleStreamMsg(s, it, true) end
        end
        if msg.last == true or msg.done == true then s.ended = true end
        return true
    elseif t == "end" or t == "eof" then
        s.ended = true; return true
    elseif t == "error" then
        s.status = "error"
        s.error = tostring(msg.message or msg.error or msg.code or "Stream error")
        closeSocket(); cancelPending(s)
        return true
    end
    -- сообщение без t, но с полями frame/audio
    if msg.rows or msg.fmt then enqueueFrame(s, msg); return true end
    if msg.data and msg.codec then enqueueAudio(s, msg); return true end
    return false
end

-- ===== Запуск потока =====
local function startHttpChunked(s)
    if s.triedHttpChunk then
        s.status = "error"; s.error = s.error ~= "" and s.error or "Stream unavailable"; notify(); return false
    end
    s.triedHttpChunk = true
    s.httpStream = true
    s.status = "connecting"
    closeSocket()
    local info = s.streamInfo
    if not info then
        httpGet(s, s.streamUrls.info, "info", function(ok, raw, meta)
            if s.source ~= "stream" then return end
            if not ok then s.status = "error"; s.error = tostring(raw or "Stream info failed"); notify(); return end
            local data = jsonDecode(raw)
            if type(data) ~= "table" then s.status = "error"; s.error = "Bad stream info"; notify(); return end
            if data.ok == false or data.error then
                s.status = "error"; s.error = tostring(type(data.error) == "table" and (data.error.message or data.error.code) or data.error or data.message or "unavailable")
                s.errorCode = tostring(data.code or "")
                notify(); return
            end
            s.chunkInfo = data
            s.chunkToken = tostring(data.streamId or data.token or data.id or s.req.id)
            s.title = tostring(data.title or s.title or "")
            s.duration = tonumber(data.duration) or 0
            s.status = "buffering"
            s.nextChunk = 0
            s.lastChunkAt = nowMs()
            s.lastDataAt = nowMs()
            s.pendingStart = nil
            notify()
        end, 10000)
        return true
    end
    return true
end

local function requestNextChunk(s, now)
    if s.chunkPending or s.ended or not s.streamUrls then return end
    -- не качаем быстрее, чем нужно: ждём, пока буфер < MAX_QUEUE_MS
    local bufferedAhead
    if s.offsetMs then bufferedAhead = s.maxTs - (now - s.offsetMs) else bufferedAhead = 0 end
    if s.nextChunk > 0 and bufferedAhead > M.MAX_QUEUE_MS then return end
    s.chunkPending = true
    s.lastChunkAt = now
    local idx = s.nextChunk
    local url = s.streamUrls.chunkBase .. "id=" .. enc(s.chunkToken or "") .. "&index=" .. tostring(idx) .. "&" .. (s.streamUrls.query or "")
    httpGet(s, url, "chunk", function(ok, raw, meta)
        s.chunkPending = false
        if s.source ~= "stream" or s.streamUrls ~= s.sentUrls then return end
        if not ok then
            -- одна ошибка не фатальна, попробуем ещё раз в следующем тике
            s.chunkErrors = (s.chunkErrors or 0) + 1
            if s.chunkErrors >= 3 then s.status = "error"; s.error = tostring(raw or "Chunk error"); notify() end
            return
        end
        s.chunkErrors = 0
        local data = jsonDecode(raw)
        if type(data) ~= "table" then s.status = "error"; s.error = "Bad chunk JSON"; notify(); return end
        if data.ok == false or (data.error and not data.items) then
            s.status = "error"; s.error = tostring(type(data.error) == "table" and (data.error.message or data.error.code) or data.error); notify(); return
        end
        handleStreamMsg(s, data, true)
        s.nextChunk = idx + 1
        s.lastDataAt = nowMs()
        if data.last == true or data.done == true or data.eof == true then s.ended = true end
        if s.status == "connecting" then s.status = "buffering" end
        notify()
    end, 12000)
end

-- Запуск видео/аудио потока с бэкенда. req = {id=, isCode=, backend=, title=}; opts = {screen={mode,w,h,fps}, video=true, onUpdate=}
function M.playStream(req, opts)
    opts = opts or {}
    local s = ensureState()
    M.stop()
    s = ensureState()
    s.source = "stream"
    s.lastReq = { id = req.id, isCode = req.isCode, backend = req.backend, title = req.title }
    s.title = tostring(req.title or req.id or "")
    s.req = s.lastReq
    s.screen = opts.screen or { mode = "gpu", w = 64, h = 32, fps = 10 }
    s.videoEnabled = opts.video ~= false
    s.audioOnly = not s.videoEnabled
    s.onUpdate = opts.onUpdate
    s.triedHttpChunk = false
    s.chunkErrors = 0
    s.streamInfo = nil
    s.error = ""
    s.errorCode = ""
    s.startedAt = nowMs()
    s.lastDataAt = s.startedAt
    s.pendingStart = nil
    s.wsConnectedAt = nil
    resetQueues(s)
    local urls = M.buildStreamUrls(req, s.screen, s.audioOnly, s.videoEnabled)
    s.streamUrls = urls
    s.sentUrls = urls
    s.lastUrl = urls.info
    s.status = "connecting"
    notify()
    -- 1) пробуем WebSocket (http.websocketAsync)
    local canWs = type(http) == "table" and type(http.websocketAsync) == "function" and not opts.forceHttp
    if canWs then
        s.wsUrl = urls.ws
        s.wsConnectDeadline = nowMs() + 8000
        local ok, res = pcall(http.websocketAsync, urls.ws)
        if ok and res ~= false and res ~= nil then
            return true, "ws"
        end
        s.wsUrl = nil
    end
    -- 2) fallback на порционный HTTP
    startHttpChunked(s)
    return true, "http"
end

-- Переключение Audio <-> Video: видео-режим можно выключить на лету (аудио продолжится),
-- из аудио-режима перезапускаем поток с видео (если есть сохранённый запрос).
function M.toggleAudioVideo(opts)
    local s = ensureState()
    opts = opts or {}
    if s.source == "stream" and s.lastReq then
        local screen = opts.screen or s.screen or { mode = "gpu", w = 64, h = 32, fps = 10 }
        if s.videoEnabled then
            s.videoEnabled = false
            s.audioOnly = true
            s.frames = {}
            s.currentFrame = nil
            notify()
            return true, "audio"
        else
            local req = s.lastReq
            return M.playStream(req, { screen = screen, video = true, onUpdate = s.onUpdate }), "video"
        end
    end
    return false
end

-- ===== Фоновое радио: локальный .dfpwm или HTTP .dfpwm поток =====
function M.playLocalDfpwm(path, title)
    local s = ensureState()
    M.stop(); s = ensureState()
    s.source = "local"
    s.title = tostring(title or path or "Audio")
    s.lastUrl = tostring(path or "")
    s.status = "connecting"
    if type(fs) ~= "table" then s.status = "error"; s.error = "No filesystem"; notify(); return false end
    local ok, f = pcall(fs.open, path, "rb")
    if not ok or not f then s.status = "error"; s.error = "Cannot open " .. tostring(path); notify(); return false end
    s.radioHandle = f; s.radioKind = "local"; s.status = "playing"
    notify()
    return true
end

function M.playHttpDfpwm(url, title)
    local s = ensureState()
    M.stop(); s = ensureState()
    s.source = "radio"
    s.title = tostring(title or url or "Radio")
    s.lastUrl = tostring(url or "")
    s.lastReq = { url = url }
    if type(http) ~= "table" or type(http.request) ~= "function" then
        s.status = "error"; s.error = "HTTP disabled"; notify(); return false
    end
    local ok, res, err = pcall(http.request, url, nil, { ["User-Agent"] = "AsksisBrowser-AxisOS/1.0 (CC-Tweaked)" })
    if not ok or not res then s.status = "error"; s.error = tostring(err or "Stream failed"); notify(); return false end
    s.radioHandle = res; s.radioKind = "http"; s.status = "buffering"
    notify()
    return true
end

-- Единая точка запуска аудио/видео по кнопке страницы.
-- arg может быть: "code:K7M2", 11-символьный YouTube ID, URL .dfpwm, локальный путь media/...
function M.playByArg(arg, opts)
    opts = opts or {}
    arg = tostring(arg or "")
    local s = ensureState()
    if arg == "" or arg == "stop" then M.stop(); return true, "stopped" end
    local backend = tostring(opts.backend or "")
    -- локальный .dfpwm
    if arg:match("%.dfpwm$") and not arg:match("^https?://") then
        return M.playLocalDfpwm(arg, opts.title), "local"
    end
    -- HTTP радио .dfpwm
    if arg:match("^https?://") and arg:lower():match("%.dfpwm[?#]?[^/]*$") then
        return M.playHttpDfpwm(arg, opts.title), "radio"
    end
    local id, isCode = arg, false
    local code = arg:match("^[cC][oO][dD][eE]:(.+)$")
    if code then id, isCode = code, true end
    if backend == "" then
        s.status = "error"; s.error = "backend_missing"; notify()
        return false, "backend_missing"
    end
    return M.playStream({ id = id, isCode = isCode, backend = backend, title = opts.title }, {
        screen = opts.screen, video = opts.video ~= false, onUpdate = opts.onUpdate, forceHttp = opts.forceHttp,
    })
end

-- ===== WebSocket события =====
function M.onWebsocket(event, a, b)
    local s = S
    if not s or not s.wsUrl then return false end
    local url = tostring(a or "")
    if url ~= s.wsUrl then return false end
    if event == "websocket_success" then
        s.ws = b
        s.wsConnected = true
        s.wsConnectedAt = nowMs()
        s.lastDataAt = nowMs()
        s.status = "buffering"
        notify()
        return true
    elseif event == "websocket_failure" then
        s.wsUrl = nil
        s.error = tostring(b or "WebSocket failed")
        startHttpChunked(s)
        return true
    elseif event == "websocket_message" then
        local changed = handleStreamMsg(s, b, false)
        if changed then s.lastDataAt = nowMs(); notify() end
        return true
    elseif event == "websocket_closed" then
        s.ws = nil
        s.wsConnected = false
        if s.status ~= "error" then s.ended = true end
        notify()
        return true
    end
    return false
end

-- Периодический тик (каждый кадр главного цикла): синхронизация по os.epoch("utc").
-- Возвращает true, если изменилось состояние/кадр (нужна перерисовка).
function M.tick(now, videoWanted)
    local s = S
    if not s then return false end
    now = now or nowMs()
    if videoWanted == nil then videoWanted = true end
    local changed = false
    -- 1) Таймауты/переходы подключения (строго по os.epoch("utc"))
    if s.status == "connecting" and s.wsUrl and s.wsConnectDeadline > 0 and now >= s.wsConnectDeadline and not s.wsConnected then
        s.wsUrl = nil
        s.wsConnectDeadline = 0
        startHttpChunked(s)
        changed = true
    end
    if s.source == "stream" and (s.status == "connecting" or s.status == "buffering")
        and not s.paused and #s.frames == 0 and #s.audio == 0 and not s.ended
        and not s.wsConnectingFresh then
        local baseAt = s.lastDataAt or s.startedAt or now
        if now - baseAt > 9000 and not (s.wsUrl and s.wsConnected and s.wsConnectedAt and now - s.wsConnectedAt <= 9000) then
            s.status = "error"; s.error = "Stream timeout"; closeSocket(); cancelPending(s); changed = true
        end
    end
    -- 2) Истечение HTTP-запросов медиа
    for i = #s.pending, 1, -1 do
        local p = s.pending[i]
        if p.deadline and now >= p.deadline then
            table.remove(s.pending, i)
            if p.tag == "chunk" then s.chunkPending = false end
            if p.handle then pcall(function() if type(p.handle.close) == "function" then p.handle.close() end end) end
            pcall(p.cb, false, "Timeout")
            changed = true
        end
    end
    -- 3) Радио/локальный .dfpwm: читаем чанки и играем
    if (s.source == "local" or s.source == "radio") and s.radioHandle then
        if now >= s.busyUntil then
            local data, eof
            local okR, chunk, eofFlag = pcall(function()
                local h = s.radioHandle
                if s.radioKind == "local" then
                    local c = h.read(8192)
                    return c, c == nil or c == ""
                else
                    if type(h.read) == "function" then
                        local c = h.read(8192)
                        return c, c == nil or c == ""
                    elseif type(h.readAll) == "function" then
                        local c = h.readAll()
                        return c, true
                    end
                end
                return nil, true
            end)
            if not okR then
                s.status = "error"; s.error = "Read error"; closeRadio(s); changed = true
            elseif eofFlag or chunk == nil or chunk == "" then
                closeRadio(s)
                s.status = "ended"
                changed = true
            else
                if not s.decoder then s.decoder = createDecoder() end
                if not s.decoder then
                    s.status = "error"; s.error = "No DFPWM decoder"; closeRadio(s); changed = true
                else
                    local okD, samples = pcall(s.decoder, chunk)
                    if okD and type(samples) == "table" then
                        if playSamples(samples) then
                            s.status = "playing"
                        elseif #getSpeakers() == 0 then
                            s.status = "error"; s.error = "No speaker"; closeRadio(s); changed = true
                        end
                    else
                        s.status = "error"; s.error = "Decode error"; closeRadio(s); changed = true
                    end
                end
            end
        end
    end
    -- 4) Поток: буферизация/проигрывание по расписанию
    if s.source == "stream" and (s.status == "buffering" or s.status == "playing" or s.status == "connecting") then
        if s.httpStream and not s.ended then requestNextChunk(s, now) end
        -- первый элемент задаёт привязку к os.epoch
        local firstTs = nil
        if #s.audio > 0 then firstTs = s.audio[1].ts end
        if s.videoEnabled and #s.frames > 0 and (firstTs == nil or s.frames[1].ts < firstTs) then firstTs = s.frames[1].ts end
        if firstTs and not s.offsetMs then
            s.offsetMs = now + M.BUFFER_MS - firstTs
            changed = true
            if s.status == "connecting" or s.status == "buffering" then s.status = "buffering" end
        end
        if s.offsetMs and not s.paused then
            local wallStreamTs = now - s.offsetMs
            -- 4a) аудио
            while #s.audio > 0 do
                local a = s.audio[1]
                local due = a.ts + s.offsetMs
                if due > now then break end
                if now > due + 1500 then
                    table.remove(s.audio, 1)  -- сильно опоздавший чанк пропускаем (синхронизация)
                elseif now >= s.busyUntil then
                    if not s.decoder then s.decoder = createDecoder() end
                    if not s.decoder then s.status = "error"; s.error = "No DFPWM decoder"; break end
                    local okD, samples = pcall(s.decoder, a.bytes)
                    table.remove(s.audio, 1)
                    if okD and type(samples) == "table" and playSamples(samples) then
                        s.playbackStarted = true
                    end
                    changed = true
                else
                    break
                end
            end
            -- 4b) кадры: берём самый свежий due-кадр
            if s.videoEnabled then
                while #s.frames > 0 do
                    local f = s.frames[1]
                    if f.ts + s.offsetMs <= now then
                        table.remove(s.frames, 1)
                        if videoWanted then
                            s.currentFrame = f
                            s.frameSerial = (s.frameSerial or 0) + 1
                            s.playbackStarted = true
                            changed = true
                        end
                    else
                        break
                    end
                end
            end
            -- 4c) статус
            local hasQueued = #s.audio > 0 or (s.videoEnabled and #s.frames > 0)
            if s.ended and not hasQueued and not s.chunkPending and #s.pending == 0 then
                if s.status ~= "ended" then s.status = "ended"; changed = true end
            elseif (s.status == "buffering" or s.status == "connecting") and s.playbackStarted then
                s.status = "playing"; changed = true
            elseif s.status == "playing" and not hasQueued and not s.ended then
                s.status = "buffering"; changed = true
            end
        end
        -- защита от вечного ожидания данных
        if (s.status == "buffering" or s.status == "connecting") and s.httpStream and not s.chunkPending and #s.audio == 0 and (not s.videoEnabled or #s.frames == 0) and not s.ended then
            if now - (s.lastChunkAt or now) > 9000 then
                s.status = "error"; s.error = "Buffering timeout"; changed = true
            end
        end
    end
    return changed
end

-- Строка состояния для UI/пульта.
function M.statusLabel()
    local s = ensureState()
    if s.status == "error" then return "Error: " .. tostring(s.error or "?") end
    if s.status == "connecting" then return "Connecting..." end
    if s.status == "buffering" then return s.paused and "Paused" or "Buffering..." end
    if s.status == "playing" then return s.paused and "Paused" or "Playing" end
    if s.status == "ended" then return "Ended" end
    return "Stopped"
end

function M.isActive()
    local s = ensureState()
    return s.status == "connecting" or s.status == "buffering" or s.status == "playing"
end

return M
