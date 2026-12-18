-- axis/audioapp.lua — фоновый аудиоплеер .dfpwm (/media), неблокирующий стрим на все Speaker.
local A = {}

local function clamp(v, mn, mx) if v < mn then return mn elseif v > mx then return mx else return v end end

local function getState()
    if type(state) ~= "table" then return nil end
    if type(state.audioApp) ~= "table" then
        state.audioApp = {
            files = {}, sel = 1, path = nil, name = nil, status = "stopped",
            error = "", bytesRead = 0, totalBytes = 0, chunks = 0,
            pending = nil, handle = nil, decoder = nil, busy = false, busyUntil = 0,
            speakerList = {}, closed = false, message = "",
        }
    end
    if type(state.audioVolume) ~= "number" then state.audioVolume = 80 end
    if type(state.audioLoop) ~= "boolean" then state.audioLoop = false end
    local a = state.audioApp
    if type(a.files) ~= "table" then a.files = {} end
    if type(a.speakerList) ~= "table" then a.speakerList = {} end
    if a.status == nil then a.status = "stopped" end
    if a.error == nil then a.error = "" end
    return a
end

local function wrapPeripheral(name)
    if type(peripheral) ~= "table" then return nil end
    if type(peripheral.wrap) == "function" then
        local ok, obj = pcall(peripheral.wrap, name)
        if ok and type(obj) == "table" then return obj end
    end
    local obj = {}
    obj.playAudio = function(samples, volume) return peripheral.call(name, "playAudio", samples, volume) end
    obj.stop = function() return peripheral.call(name, "stop") end
    return obj
end

-- Все подключённые Speaker (проводные и по сети) + fallback peripheral.find
function A.getSpeakers()
    local out, seen = {}, {}
    local function add(name, obj)
        if type(obj) ~= "table" then return end
        local key = tostring(name or obj)
        if seen[key] then return end
        if type(obj.playAudio) ~= "function" then return end
        seen[key] = true
        out[#out + 1] = { name = key, obj = obj }
    end
    if type(Modules) == "table" and type(Modules.scan) == "function" then
        local ok, items = pcall(Modules.scan)
        if ok and type(items) == "table" then
            for _, p in ipairs(items) do
                local isSpk = (type(Modules.hasType) == "function" and Modules.hasType(p, "speaker"))
                    or (type(Modules.hasTypePart) == "function" and Modules.hasTypePart(p, "speaker"))
                    or (p.methods and (p.methods.playAudio or p.methods.playSound or p.methods.playNote))
                local hasPlayAudio = (type(Modules.hasType) == "function" and Modules.hasType(p, "speaker"))
                    or (p.methods and p.methods.playAudio)
                if isSpk and hasPlayAudio and p.name then
                    local obj = wrapPeripheral(p.name)
                    if obj and type(obj.playAudio) == "function" then add(p.name, obj) end
                end
            end
        end
    end
    if #out == 0 and type(peripheral) == "table" and type(peripheral.find) == "function" then
        local ok, obj = pcall(peripheral.find, "speaker")
        if ok and type(obj) == "table" then add("__find_speaker", obj) end
    end
    if #out == 0 and type(speaker) == "table" and type(speaker.playAudio) == "function" then
        add("__direct_speaker", speaker)
    end
    if #out == 0 and type(_G) == "table" and type(_G.TEST) == "table" and type(_G.TEST.speakerObj) == "table" then
        add("__test_speaker", _G.TEST.speakerObj)
    end
    local a = type(state) == "table" and state.audioApp or nil
    if a then a.speakerList = out end
    return out
end

function A.hasSpeaker()
    return #A.getSpeakers() > 0
end

local function createDecoder()
    local mod = nil
    if type(require) == "function" then
        local ok, m = pcall(require, "cc.audio.dfpwm")
        if ok and type(m) == "table" then mod = m end
    end
    if not mod and type(cc) == "table" and type(cc.audio) == "table" then mod = cc.audio.dfpwm end
    if type(mod) ~= "table" or type(mod.make_decoder) ~= "function" then return nil end
    local ok, dec = pcall(mod.make_decoder)
    if ok and type(dec) == "function" then return dec end
    return nil
end

local function stopSpeakers()
    local spks = A.getSpeakers()
    for _, sp in ipairs(spks) do
        pcall(function() if type(sp.obj.stop) == "function" then sp.obj.stop() end end)
    end
end

local function closeStream(a, stopSound)
    if not a then return end
    if stopSound ~= false then stopSpeakers() end
    if a.handle then pcall(function() a.handle.close() end) end
    a.handle, a.decoder, a.pending = nil, nil, nil
    a.busy, a.busyUntil = false, 0
end

function A.scanFiles()
    local a = getState()
    if not a or type(fs) ~= "table" then return 0 end
    local okE, exists = pcall(fs.exists, "media")
    if not okE or not exists then pcall(fs.makeDir, "media") end
    local ok, list = pcall(fs.list, "media")
    local files = {}
    if ok and type(list) == "table" then
        for _, raw in ipairs(list) do
            local name = tostring(raw)
            if name:lower():match("%.dfpwm$") then
                local path = "media/" .. name
                local isdir = false
                if type(fs.isDir) == "function" then
                    local okD, d = pcall(fs.isDir, path); isdir = okD and d == true
                end
                if not isdir then
                    local size = 0
                    if type(fs.getSize) == "function" then local okS, s = pcall(fs.getSize, path); if okS then size = tonumber(s) or 0 end end
                    files[#files + 1] = { name = name, path = path, size = size }
                end
            end
        end
    end
    table.sort(files, function(x, y) return tostring(x.name):lower() < tostring(y.name):lower() end)
    a.files = files
    a.sel = clamp(math.floor(tonumber(a.sel) or 1), 1, math.max(1, #files))
    if a.path then
        for i, f in ipairs(files) do if f.path == a.path then a.sel = i; break end end
    end
    return #files
end

function A.stop()
    local a = getState()
    if not a then return false end
    closeStream(a, true)
    a.status = "stopped"
    a.pending = nil
    a.bytesRead = 0
    a.chunks = 0
    a.message = ""
    return true
end

function A.pause()
    local a = getState()
    if not a or a.status ~= "playing" then return false end
    a.status = "paused"
    stopSpeakers()
    a.pending, a.accepted = nil, nil
    a.busy, a.busyUntil = false, 0
    return true
end

function A.openTrack(path, autoplay)
    local a = getState()
    if not a then return false end
    if type(path) ~= "string" or path == "" then
        if #a.files == 0 then A.scanFiles() end
        if #a.files == 0 then a.error = "No .dfpwm in /media"; return false end
        path = a.files[clamp(a.sel or 1, 1, #a.files)].path
    end
    if not path:match("^/") and not path:match("^media/") then path = "media/" .. path end
    local okE, exists = pcall(function() return fs.exists(path) end)
    if not okE or not exists then
        a.error = "File not found: " .. tostring(path)
        return false
    end
    closeStream(a, true)
    a.path = path
    a.name = (type(fs.getName) == "function" and select(2, pcall(fs.getName, path))) or path:match("([^/]+)$") or path
    a.status = "stopped"
    a.error = ""
    a.bytesRead = 0
    a.chunks = 0
    local okS, sz = pcall(fs.getSize, path); a.totalBytes = okS and tonumber(sz) or 0
    for i, f in ipairs(a.files or {}) do if f.path == path then a.sel = i; break end end
    if autoplay then return A.play({ keepPath = true }) end
    return true
end

function A.play(opts)
    opts = opts or {}
    local a = getState()
    if not a then return false end
    if a.status == "playing" then return true end
    local spks = A.getSpeakers()
    if #spks == 0 then
        a.error = "No Speaker"
        a.status = "stopped"
        return false
    end
    if not a.path then
        if #a.files == 0 then A.scanFiles() end
        if #a.files == 0 then a.error = "No .dfpwm in /media"; return false end
        a.path = a.files[clamp(a.sel or 1, 1, #a.files)].path
        a.name = tostring(a.path):match("([^/]+)$") or a.path
    end
    if a.status == "paused" and a.handle and a.decoder then
        a.status = "playing"
        a.error = ""
        return true
    end
    closeStream(a, false)
    local okF, fh = pcall(fs.open, a.path, "rb")
    if not okF or not fh then pcall(function() fh.close() end); a.error = "Cannot open " .. tostring(a.name or a.path); a.status = "stopped"; return false end
    local dec = createDecoder()
    if not dec then pcall(function() fh.close() end); a.error = "No cc.audio.dfpwm"; a.status = "stopped"; return false end
    local okS, sz = pcall(fs.getSize, a.path)
    a.totalBytes = okS and tonumber(sz) or 0
    a.handle, a.decoder = fh, dec
    a.status = "playing"
    a.error = ""
    a.bytesRead, a.chunks = 0, 0
    a.pending, a.accepted, a.busy, a.busyUntil = nil, nil, false, 0
    return true
end

function A.toggle()
    local a = getState()
    if not a then return false end
    if a.status == "playing" then return A.pause() end
    return A.play()
end

function A.selectRelative(delta)
    local a = getState()
    if not a then return false end
    if #a.files == 0 then A.scanFiles() end
    if #a.files == 0 then return false end
    local idx = ((clamp(math.floor(a.sel or 1), 1, #a.files) - 1 + (tonumber(delta) or 1)) % #a.files) + 1
    a.sel = idx
    local wasPlaying = (a.status == "playing")
    A.openTrack(a.files[idx].path, wasPlaying)
    return true
end

function A.selectIndex(idx)
    local a = getState()
    if not a or #a.files == 0 then return false end
    idx = clamp(math.floor(tonumber(idx) or 1), 1, #a.files)
    a.sel = idx
    local wasPlaying = (a.status == "playing")
    return A.openTrack(a.files[idx].path, wasPlaying)
end

function A.toggleLoop()
    local a = getState()
    if not a then return false end
    state.audioLoop = not (state.audioLoop == true)
    if type(saveUiConfig) == "function" then pcall(saveUiConfig, true) end
    return true
end

function A.setVolume(v)
    if type(state) ~= "table" then return false end
    state.audioVolume = clamp(math.floor(tonumber(v) or 0), 0, 100)
    if type(saveUiConfig) == "function" then pcall(saveUiConfig, true) end
    return true
end

function A.adjustVolume(delta)
    return A.setVolume((tonumber(state and state.audioVolume) or 80) + (tonumber(delta) or 0))
end

local function tryPlayPending(a, spks, now)
    if not a.pending then return false end
    local vol = clamp(tonumber(state.audioVolume) or 80, 0, 100) / 100
    if state.soundOn == false then vol = 0 end
    local allOk = true
    a.accepted = a.accepted or {}
    for _, sp in ipairs(spks) do
        if not a.accepted[sp.name] then
            local ok, res = pcall(sp.obj.playAudio, a.pending, vol)
            if ok and res ~= false then
                a.accepted[sp.name] = true
            else
                allOk = false
            end
        end
    end
    if allOk then
        a.accepted = nil
        a.pending = nil
        a.chunks = (a.chunks or 0) + 1
        a.busy = true
        local dur = math.max(0.03, (#(a.lastSamples or { 0 }) / 48000) * 0.95)
        a.busyUntil = now + dur
        return true
    end
    return false
end

-- Неблокирующий шаг: читает/декодирует ровно один чанк, очередь Speaker — через playAudio/speaker_audio_empty
function A.tick(now)
    local a = getState()
    if not a then return false end
    now = tonumber(now) or os.clock()
    if a.status ~= "playing" then return false end
    local spks = A.getSpeakers()
    if #spks == 0 then
        a.status = "stopped"
        a.error = "No Speaker"
        closeStream(a, false)
        return true
    end
    if a.pending then
        local okP = tryPlayPending(a, spks, now)
        if not okP then return true end
        return true
    end
    if a.busy then
        if now < a.busyUntil then return false end
        a.busy = false
    end
    if not a.handle then return false end
    local okR, chunk = pcall(function() return a.handle.read(8192) end)
    if not okR then
        a.error = "Read error"; A.stop(); return true
    end
    if chunk == nil or chunk == "" then
        if state.audioLoop == true then
            local okRe, fh = pcall(fs.open, a.path, "rb")
            local dec = okRe and createDecoder() or nil
            if fh and dec then
                pcall(function() a.handle.close() end)
                a.handle, a.decoder = fh, dec
                a.bytesRead = 0
                return true
            end
        end
        closeStream(a, true)
        a.status = "stopped"
        a.bytesRead = a.totalBytes
        return true
    end
    a.bytesRead = (a.bytesRead or 0) + #chunk
    local okD, samples = pcall(a.decoder, chunk)
    if not okD or type(samples) ~= "table" then
        a.error = "Decode error"; closeStream(a, true); a.status = "stopped"; return true
    end
    a.lastSamples = samples
    a.pending = samples
    a.accepted = nil
    tryPlayPending(a, spks, now)
    return true
end

function A.onEvent(event)
    local a = getState()
    if not a then return false end
    if event == "speaker_audio_empty" then
        a.busy = false
        a.busyUntil = 0
        return false
    end
    return false
end

function A.ensureInit()
    local a = getState()
    if a and not a._inited then a._inited = true; A.scanFiles() end
    return a
end

function A.getProcessInfo()
    local a = getState()
    if not a then return nil end
    return a
end

return A
