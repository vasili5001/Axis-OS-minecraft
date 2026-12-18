-- Axis: WebSocket-клиент видеоплеера (приём кадров и аудио от companion-сервера)
-- Совместимость: Lua 5.1 / 5.2 / 5.4 (CC:Tweaked), без goto и table.unpack

local P = {}

-- ============================================================================
-- Base64 decode (чистый Lua, стандартный алфавит, с поддержкой '=' padding)
-- ============================================================================
local B64 = {}
do
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    for i = 1, #alphabet do
        B64[alphabet:byte(i)] = i - 1
    end
end

local function b64decode(data)
    if type(data) ~= "string" or data == "" then return "" end
    local out = {}
    local n = 0
    local acc, bits = 0, 0
    for i = 1, #data do
        local b = data:byte(i)
        if b == 61 then break end -- '=' — конец данных
        local v = B64[b]
        if v then
            acc = acc * 64 + v
            bits = bits + 6
            if bits >= 8 then
                bits = bits - 8
                local div = 2 ^ bits
                local byteVal = math.floor(acc / div)
                acc = acc - byteVal * div
                n = n + 1
                out[n] = string.char(byteVal)
            end
        end
    end
    return table.concat(out)
end

-- ============================================================================
-- Форматирование времени: "MM:SS" или "H:MM:SS"
-- ============================================================================
local function formatTime(sec)
    sec = tonumber(sec) or 0
    if sec < 0 then sec = 0 end
    sec = math.floor(sec)
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = math.floor(sec % 60)
    if h > 0 then
        return string.format("%d:%02d:%02d", h, m, s)
    end
    return string.format("%02d:%02d", m, s)
end

-- ============================================================================
-- Создание плеера
-- opts = {
--   url = "ws://127.0.0.1:8765" | "",
--   onUpdate = function(state) end,      -- необязательный колбэк при изменении состояния
--   getSpeaker = function() ... end,     -- необязательный; по умолчанию peripheral.find("speaker")
-- }
-- ============================================================================
function P.create(opts)
    opts = opts or {}

    local state = {
        url = opts.url or "",
        connected = false,
        status = "idle",
        error = nil,
        videos = {},
        current = nil,
        time = 0,
        duration = 0,
        quality = "medium",
        volume = 0.8,
        frameData = nil,
        frameW = 0,
        frameH = 0,
        frameT = 0,
        framesReceived = 0,
        audioChunks = 0,
    }

    local player = { state = state }

    local ws = nil
    local reconnectAt = 0
    local reconnectDelay = 3
    local manualDisconnect = false
    local encoder = nil
    local tickNow = nil -- "now" из tick(), чтобы планировать реконнект по переданному времени
    local audioQueue = {}
    local clearAudioQueue = function() end -- определяется ниже (после findSpeaker)

    local function notify()
        if type(opts.onUpdate) == "function" then
            pcall(opts.onUpdate, state)
        end
    end

    local function closeSocket()
        if ws ~= nil then
            local sock = ws
            ws = nil
            pcall(function()
                if sock.close then sock.close() end
            end)
        end
    end

    local function sendRaw(text)
        if not ws then return false, "not connected" end
        local ok, err = pcall(function()
            ws.send(text)
        end)
        if ok then return true end
        return false, tostring(err)
    end

    local function sendJSON(tbl)
        local okS, text = pcall(function()
            return textutils.serialiseJSON(tbl)
        end)
        if not okS or type(text) ~= "string" then
            return false, "json serialise failed"
        end
        return sendRaw(text)
    end

    -- Планирование реконнекта с экспоненциальной задержкой: 3 -> 6 -> 12 -> 15 (макс)
    local function scheduleReconnect(now)
        local base = now
        if base == nil then base = os.clock() end
        reconnectAt = base + reconnectDelay
        if reconnectDelay < 15 then
            reconnectDelay = reconnectDelay * 2
            if reconnectDelay > 15 then reconnectDelay = 15 end
        end
    end

    -- ---------- подключение ----------
    function player.connect()
        manualDisconnect = false
        closeSocket()
        if type(state.url) ~= "string" or state.url == "" then
            state.connected = false
            state.status = "offline"
            notify()
            return false
        end
        local ok, sock, err = pcall(function()
            return http.websocket(state.url)
        end)
        if not ok then
            ws = nil
            state.connected = false
            state.status = "offline"
            state.error = tostring(sock)
            scheduleReconnect(tickNow)
            notify()
            return false
        end
        if not sock then
            ws = nil
            state.connected = false
            state.status = "offline"
            state.error = tostring(err or "connection failed")
            scheduleReconnect(tickNow)
            notify()
            return false
        end
        ws = sock
        state.connected = true
        state.status = "connecting"
        state.error = nil
        reconnectAt = 0
        reconnectDelay = 3
        local sent, serr = sendJSON({ cmd = "list" })
        if not sent then
            closeSocket()
            state.connected = false
            state.status = "offline"
            state.error = tostring(serr or "send failed")
            scheduleReconnect(tickNow)
            notify()
            return false
        end
        notify()
        return true
    end

    function player.disconnect()
        manualDisconnect = true
        closeSocket()
        state.connected = false
        state.status = "idle"
        state.error = nil
        reconnectAt = 0
        reconnectDelay = 3
        clearAudioQueue(true)
        notify()
        return true
    end

    function player.configure(url)
        url = url or ""
        if url == state.url then return false end
        player.disconnect()
        state.url = url
        if url ~= "" then
            player.connect()
        end
        return true
    end

    function player.refresh()
        if state.connected and ws then
            local ok = sendJSON({ cmd = "list" })
            if ok then return true end
        end
        return player.connect()
    end

    -- ---------- управление воспроизведением ----------
    function player.play(id, quality)
        clearAudioQueue(true)
        if quality ~= nil then state.quality = quality end
        if id ~= nil then
            local found = nil
            for _, v in ipairs(state.videos or {}) do
                if v.id == id then
                    found = v
                    break
                end
            end
            if found then
                state.current = {
                    id = found.id,
                    title = found.title or tostring(found.id),
                    duration = tonumber(found.duration) or 0,
                }
            else
                state.current = { id = id, title = tostring(id), duration = 0 }
            end
        end
        if not state.connected then
            player.connect()
        end
        if state.connected then
            local playId = id
            if playId == nil and state.current ~= nil then playId = state.current.id end
            sendJSON({ cmd = "play", id = playId, quality = state.quality })
            state.status = "buffering"
            state.time = 0
            state.error = nil
            notify()
            return true
        end
        notify()
        return false
    end

    function player.pause()
        if state.connected then sendJSON({ cmd = "pause" }) end
        state.status = "paused"
        clearAudioQueue(true)
        notify()
        return true
    end

    function player.resume()
        if state.connected then sendJSON({ cmd = "resume" }) end
        state.status = "playing"
        notify()
        return true
    end

    function player.toggle()
        local st = state.status
        if st == "playing" then
            return player.pause()
        elseif st == "paused" then
            return player.resume()
        elseif state.current ~= nil then
            return player.play(state.current.id)
        end
        return false
    end

    function player.stop()
        if state.connected then
            sendJSON({ cmd = "stop" })
            state.status = "ready"
        end
        state.current = nil
        state.frameData = nil
        state.frameW = 0
        state.frameH = 0
        state.frameT = 0
        state.time = 0
        clearAudioQueue(true)
        notify()
        return true
    end

    function player.seek(t)
        t = tonumber(t) or 0
        local dur = tonumber(state.duration) or 0
        if dur < 0 then dur = 0 end
        if t < 0 then t = 0 end
        if t > dur then t = dur end
        if state.connected then
            sendJSON({ cmd = "seek", t = t })
        end
        state.time = t
        clearAudioQueue(true)
        notify()
        return t
    end

    function player.setQuality(q)
        state.quality = q
        if state.current ~= nil and state.connected then
            sendJSON({ cmd = "quality", quality = q })
        end
        notify()
        return true
    end

    -- ---------- аудио (DFPWM через speaker) ----------
    local function findSpeaker()
        if type(opts.getSpeaker) == "function" then
            local ok, sp = pcall(opts.getSpeaker)
            if ok then return sp end
            return nil
        end
        local ok, sp = pcall(function()
            if peripheral and peripheral.find then
                return peripheral.find("speaker")
            end
            return nil
        end)
        if ok then return sp end
        return nil
    end

    local function getEncoder()
        if encoder then return encoder end
        local ok, enc = pcall(function()
            if cc == nil then return nil end
            local audio = cc.audio
            if audio == nil then return nil end
            local dfpwm = audio.dfpwm
            if dfpwm == nil then return nil end
            local mk = dfpwm.make_encoder
            if type(mk) ~= "function" then return nil end
            return mk()
        end)
        if ok and type(enc) == "function" then
            encoder = enc
            return encoder
        end
        return nil
    end

    -- Динамик CC:Tweaked (1.100+) принимает таблицу амплитуд -128..127 на 48 кГц.
    -- Сервер шлёт 8-битный PCM 8 кГц — апсемплим до 48 кГц и ставим в очередь,
    -- которую выталкиваем из tick() по мере освобождения буфера динамика.
    local SPEAKER_RATE = 48000
    local AUDIO_QUEUE_MAX = 3
    local AUDIO_MAX_SAMPLES = 65536

    clearAudioQueue = function(stopPlayback)
        audioQueue = {}
        if stopPlayback then
            local sp = findSpeaker()
            if sp and type(sp) == "table" and sp.stop then
                pcall(function() sp.stop() end)
            end
        end
    end

    local function pcmToSamples(pcm, rate)
        rate = tonumber(rate) or 8000
        if rate <= 0 then rate = 8000 end
        local len = #pcm
        if len == 0 then return nil end
        local outLen
        if rate == SPEAKER_RATE then
            outLen = len
        else
            outLen = math.max(1, math.floor(len * SPEAKER_RATE / rate))
        end
        if outLen > AUDIO_MAX_SAMPLES then outLen = AUDIO_MAX_SAMPLES end
        local samples = {}
        if rate == SPEAKER_RATE then
            for i = 1, outLen do
                local b = pcm:byte(i)
                if b > 127 then b = b - 256 end
                samples[i] = b
            end
        else
            local step = rate / SPEAKER_RATE
            for i = 1, outLen do
                local src = math.floor((i - 1) * step) + 1
                if src > len then src = len end
                local b = pcm:byte(src)
                if b > 127 then b = b - 256 end
                samples[i] = b
            end
        end
        return samples
    end

    local function enqueueAudio(pcm, rate)
        if type(pcm) ~= "string" or #pcm == 0 then return end
        local samples = pcmToSamples(pcm, rate)
        if not samples then return end
        if #audioQueue >= AUDIO_QUEUE_MAX then table.remove(audioQueue, 1) end
        audioQueue[#audioQueue + 1] = samples
    end

    local function flushAudio()
        if #audioQueue == 0 then return false end
        local speaker = findSpeaker()
        if type(speaker) ~= "table" or type(speaker.playAudio) ~= "function" then
            audioQueue = {}
            return false
        end
        local samples = audioQueue[1]
        local ok, res = pcall(function()
            return speaker.playAudio(samples, state.volume)
        end)
        if not ok then
            -- Совместимость со старыми версиями, где playAudio ждал DFPWM-строку
            local enc = getEncoder()
            if enc then
                local okE, encoded = pcall(enc, samples)
                if okE and type(encoded) == "string" and #encoded > 0 then
                    local ok2, res2 = pcall(function()
                        return speaker.playAudio(encoded, state.volume)
                    end)
                    if ok2 then
                        if res2 ~= false then
                            table.remove(audioQueue, 1)
                            return true
                        end
                        return false
                    end
                end
            end
            table.remove(audioQueue, 1)
            return false
        end
        if res == false then
            -- Буфер динамика занят — попробуем на следующем тике
            return false
        end
        table.remove(audioQueue, 1)
        return true
    end

    -- ---------- события ----------
    function player.handleEvent(event, a, b)
        if event == "websocket_message" then
            if a ~= state.url then return false end
            local ok, msg = pcall(function()
                return textutils.unserialiseJSON(b)
            end)
            if not ok or type(msg) ~= "table" then return false end
            local typ = msg.type
            if typ == "library" then
                local videos = msg.videos
                if type(videos) ~= "table" then videos = {} end
                state.videos = videos
                if state.status == "connecting" then
                    state.status = "ready"
                end
                notify()
                return true
            elseif typ == "started" then
                local id = msg.id
                local dur = tonumber(msg.duration) or 0
                local title = nil
                for _, v in ipairs(state.videos or {}) do
                    if v.id == id then
                        title = v.title
                        if msg.duration == nil and v.duration ~= nil then
                            dur = tonumber(v.duration) or 0
                        end
                        break
                    end
                end
                if title == nil then title = msg.title or id end
                state.current = { id = id, title = title, duration = dur }
                state.duration = dur
                state.time = 0
                state.status = "playing"
                state.error = nil
                clearAudioQueue(true)
                notify()
                return true
            elseif typ == "frame" then
                state.frameData = msg.data
                state.frameW = tonumber(msg.w) or 0
                state.frameH = tonumber(msg.h) or 0
                local t = tonumber(msg.t) or state.time
                state.frameT = t
                state.time = t
                state.framesReceived = state.framesReceived + 1
                if state.status ~= "paused" then
                    state.status = "playing"
                end
                notify()
                return true
            elseif typ == "audio" then
                local pcm = b64decode(msg.pcm)
                local rate = tonumber(msg.rate) or 8000
                if state.status ~= "paused" then
                    enqueueAudio(pcm, rate)
                    flushAudio()
                end
                state.audioChunks = state.audioChunks + 1
                notify()
                return true
            elseif typ == "paused" then
                state.status = "paused"
                clearAudioQueue(true)
                notify()
                return true
            elseif typ == "resumed" then
                state.status = "playing"
                notify()
                return true
            elseif typ == "stopped" then
                state.status = "ready"
                state.current = nil
                state.frameData = nil
                state.frameW = 0
                state.frameH = 0
                state.frameT = 0
                state.time = 0
                clearAudioQueue(true)
                notify()
                return true
            elseif typ == "ended" then
                state.status = "ready"
                state.time = state.duration or state.time
                notify()
                return true
            elseif typ == "error" then
                state.status = "error"
                state.error = msg.message or "server error"
                clearAudioQueue(true)
                notify()
                return true
            end
            return false
        elseif event == "websocket_closed" then
            if a ~= state.url then return false end
            state.connected = false
            ws = nil
            state.status = "offline"
            clearAudioQueue(true)
            scheduleReconnect()
            notify()
            return true
        end
        return false
    end

    -- ---------- периодический вызов из главного цикла ----------
    function player.tick(now)
        if now == nil then now = os.clock() end
        local prev = state.status
        if (not state.connected)
            and type(state.url) == "string" and state.url ~= ""
            and not manualDisconnect
            and (state.status == "offline" or state.status == "error")
            and now >= (reconnectAt or 0) then
            tickNow = now
            player.connect()
            tickNow = nil
        end
        pcall(flushAudio)
        return state.status ~= prev
    end

    -- ---------- отрисовка кадра ----------
    function player.draw(gpu, disp, x, y, w, h)
        local data = state.frameData
        if not data or not gpu then return false end
        if type(w) ~= "number" or type(h) ~= "number" or w <= 0 or h <= 0 then return false end
        local drawn = false
        local ok = pcall(function()
            if type(gpu.loadJPEGRegionBytes) ~= "function" then return end
            local res = gpu.loadJPEGRegionBytes(disp, data, x, y, w, h)
            if res ~= false then drawn = true end
        end)
        if ok and drawn then return true end
        pcall(function()
            if type(gpu.fillRect) == "function" then
                gpu.fillRect(disp, x, y, w, h, 30, 20, 25)
            end
        end)
        return false
    end

    player.formatTime = formatTime

    return player
end

P.formatTime = formatTime
P.b64decode = b64decode

return P
