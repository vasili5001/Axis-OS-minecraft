-- axis/runwin.lua — окно быстрого запуска «Run» (Win+R): приложения, аргументы, системные команды.
local R = {}

local SYSTEM_CMDS = { "reboot", "sleep", "render_sleep on", "render_sleep off", "gpu on", "gpu off", "audio play", "audio pause", "audio stop", "audio next", "audio prev", "help" }
local APP_ALIASES = {
    files = "system", file = "system", explorer = "system", console = "terminal", shell = "terminal",
    settings = "settings", calc = "calculator", photo = "photocraft", music = "music", audio = "audio",
    mixer = "audio", monitor = "monitor", taskmgr = "monitor", player = "player", video = "video",
    camera = "camera", timer = "timer", chat = "chat", redstone = "redstone", notes = "notes", store = "store",
    chess = "chess", axis_chess = "chess", axischess = "chess",
}

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

local function ensureState()
    if type(state) ~= "table" then return nil end
    if type(state.runInput) ~= "table" then
        state.runInput = TextInput.new({ id = "run", multiline = false, maxLen = 160, layout = state.inputLayout or "EN" })
    end
    if type(state.runHistory) ~= "table" then state.runHistory = {} end
    if state.runOpen == nil then state.runOpen = false end
    if type(state.runMessage) ~= "string" then state.runMessage = "" end
    return state
end

local function appShortNames()
    local out, seen = {}, {}
    local function add(n)
        n = tostring(n or ""):lower()
        if n ~= "" and not seen[n] then seen[n] = true; out[#out + 1] = n end
    end
    for _, a in ipairs(appDefs or {}) do
        add(a.id); add(a.title)
        if type(a.aliases) == "table" then for _, al in ipairs(a.aliases) do add(al) end end
    end
    for k in pairs(APP_ALIASES) do add(k) end
    table.sort(out)
    return out
end

local function allCandidates()
    local out, seen = {}, {}
    local function add(s)
        s = tostring(s or "")
        if s ~= "" and not seen[s] then seen[s] = true; out[#out + 1] = s end
    end
    for _, c in ipairs(SYSTEM_CMDS) do add(c) end
    for _, a in ipairs(appDefs or {}) do
        add(tostring(a.id):lower())
        if type(a.aliases) == "table" then
            for _, al in ipairs(a.aliases) do if tostring(al):match("^[%w_%-]+$") then add(tostring(al):lower()) end end
        end
    end
    for k in pairs(APP_ALIASES) do add(k) end
    table.sort(out)
    return out
end

local function mediaFiles()
    local out = {}
    if type(fs) == "table" then
        local ok, list = pcall(fs.list, "media")
        if ok and type(list) == "table" then
            for _, n in ipairs(list) do
                local s = tostring(n)
                if s:lower():match("%.axv$") or s:lower():match("%.dfpwm$") then
                    out[#out + 1] = "media/" .. s
                    out[#out + 1] = "/media/" .. s
                end
            end
        end
    end
    table.sort(out)
    return out
end

function R.ensureInput()
    ensureState()
    return state and state.runInput or nil
end

local function currentText() return state and state.runInput and (state.runInput.text or "") or "" end

local function setInput(text)
    ensureState()
    TextInput.setText(state.runInput, tostring(text or ""), true)
    state.runTabKey = nil
    state.runTabIdx = 0
end

function R.open(prefill)
    ensureState()
    state.runOpen = true
    state.runError = ""
    state.runMessage = ""
    state.startOpen = false
    state.context = nil
    state.imagePickerOpen = false
    state.runHistPos = #(state.runHistory or {}) + 1
    state.runDraft = ""
    setInput(prefill or "")
    if type(resetCursorBlink) == "function" then pcall(resetCursorBlink) end
    return true
end

function R.close()
    ensureState()
    state.runOpen = false
    state.runMessage = ""
    state.runError = ""
    return true
end

function R.toggle()
    ensureState()
    if state.runOpen then R.close() else R.open() end
    return state.runOpen
end

function R.typeChar(ch)
    ensureState()
    if not state.runOpen then return false end
    state.runError = ""
    TextInput.typeChar(state.runInput, ch)
    state.runTabKey = nil
    return true
end

function R.paste(text)
    ensureState()
    if not state.runOpen then return false end
    TextInput.paste(state.runInput, tostring(text or ""))
    state.runTabKey = nil
    return true
end

function R.candidatesFor(text)
    text = tostring(text or "")
    local firstSpace = text:find(" ", 1, true)
    if not firstSpace then
        local q = text:lower()
        local list = {}
        for _, c in ipairs(allCandidates()) do if c:sub(1, #q) == q then list[#list + 1] = c end end
        return list
    end
    local tok = text:sub(1, firstSpace - 1):lower()
    local arg = text:sub(firstSpace + 1):gsub("^%s+", "")
    local aq = arg:lower()
    local list = {}
    local appId = APP_ALIASES[tok] or tok
    if appId == "player" or appId == "audio" or appId == "video" then
        for _, f in ipairs(mediaFiles()) do
            if appId == "audio" and tok ~= "audio" then
                if f:lower():match("%.dfpwm$") and (f:lower():sub(1, #aq) == aq or ("/" .. f:lower()):sub(1, #aq) == aq or aq == "") then list[#list + 1] = f end
            elseif f:lower():sub(1, #aq) == aq then list[#list + 1] = f end
        end
    end
    return list
end

function R.complete()
    ensureState()
    if not state.runOpen then return false end
    local text = currentText()
    local cands = R.candidatesFor(text)
    if #cands == 0 then return false end
    local key = tostring(state.runTabKey or "") .. "|" .. text
    if state.runTabKey ~= key then state.runTabKey = key; state.runTabIdx = 0 end
    state.runTabIdx = ((tonumber(state.runTabIdx) or 0) % #cands) + 1
    local pick = cands[state.runTabIdx]
    local firstSpace = text:find(" ", 1, true)
    if firstSpace then
        setInput(text:sub(1, firstSpace) .. pick)
        state.runTabKey = nil
    else
        setInput(pick)
    end
    state.runMessage = table.concat(cands, "  ")
    return true
end

function R.historyMove(dir)
    ensureState()
    local h = state.runHistory or {}
    if #h == 0 then return false end
    local pos = tonumber(state.runHistPos) or (#h + 1)
    if dir < 0 then
        if pos == #h + 1 then state.runDraft = currentText() end
        pos = math.max(1, pos - 1)
    elseif dir > 0 then
        if pos >= #h + 1 then pos = #h + 1 else pos = math.min(#h + 1, pos + 1) end
    end
    state.runHistPos = pos
    if pos >= #h + 1 then setInput(state.runDraft or "") else setInput(h[pos]) end
    state.runError = ""
    state.runMessage = ""
    return true
end

local function findAppAlias(tok)
    tok = tostring(tok or ""):lower()
    if APP_ALIASES[tok] then return APP_ALIASES[tok] end
    for _, a in ipairs(appDefs or {}) do
        if tostring(a.id):lower() == tok or tostring(a.title):lower() == tok then return a.id end
        if type(a.aliases) == "table" then
            for _, al in ipairs(a.aliases) do if tostring(al):lower() == tok then return a.id end end
        end
    end
    if appStore and type(appStore.find) == "function" then
        local ok, found = pcall(appStore.find, tok)
        if ok and found then return found.id end
    end
    return nil
end

local function normalizeArg(arg)
    arg = trim(arg)
    if arg == "" then return nil end
    if arg:sub(1, 1) == "/" then arg = arg:sub(2) end
    return arg
end

local function addHistory(cmd)
    local h = state.runHistory
    if #h == 0 or h[#h] ~= cmd then h[#h + 1] = cmd end
    if #h > 30 then table.remove(h, 1) end
    state.runHistPos = #h + 1
end

-- Исполнение команды. Возвращает true если обработана; при ошибке оставляет окно открытым.
function R.execute(cmd)
    ensureState()
    cmd = trim(cmd)
    if cmd == "" then R.close(); return true end
    state.runOpen = true -- нужно для отладки/сообщений до явного закрытия
    addHistory(cmd)
    local sp = cmd:find("%s")
    local tok = (sp and cmd:sub(1, sp - 1) or cmd):lower()
    local rest = sp and trim(cmd:sub(sp + 1)) or ""
    local lowRest = rest:lower()

    if tok == "reboot" then
        R.close(); pcall(os.reboot); return true
    elseif tok == "sleep" then
        R.close()
        if type(setRenderEnabled) == "function" then pcall(setRenderEnabled, false) end
        return true
    elseif tok == "render_sleep" then
        if lowRest == "off" or lowRest == "wake" or lowRest == "0" then
            if type(setRenderEnabled) == "function" then
                if type(state) == "table" then state.renderSleepRemote, state.renderSleepIdle = false, false; state.lastUserActivity = os.clock() end
                pcall(setRenderEnabled, true)
            end
            R.close()
            return true
        elseif lowRest == "on" or lowRest == "1" or lowRest == "" then
            R.close()
            if type(state) == "table" then state.renderSleepRemote = true end
            if type(updateRenderSleepFlags) == "function" then pcall(updateRenderSleepFlags) elseif type(setRenderEnabled) == "function" then pcall(setRenderEnabled, false) end
            return true
        else
            state.runError = "render_sleep on/off"; return true
        end
    elseif tok == "gpu" then
        if lowRest == "on" or lowRest == "off" then
            if lowRest == "on" and not (state and state.gpuAvailable) then state.runError = "No GPU detected"; return true end
            if type(toggleGpuMode) == "function" and type(state) == "table" then
                local want = (lowRest == "on")
                if (state.gpuEnabled ~= false) ~= want then
                    toggleGpuMode()
                end
                if type(applyGpuModeVisualChange) == "function" then pcall(applyGpuModeVisualChange) end
                if type(saveUiConfig) == "function" then pcall(saveUiConfig, true) end
            end
            R.close()
            return true
        end
        state.runError = "gpu on/off"; return true
    elseif tok == "audio" then
        if type(AudioApp) == "table" then
            if lowRest == "play" then
                if type(openApp) == "function" then openApp("audio") end
                if AudioApp.scanFiles then pcall(AudioApp.scanFiles) end
                AudioApp.play()
            end
            if lowRest == "pause" then AudioApp.pause() end
            if lowRest == "stop" then AudioApp.stop() end
            if lowRest == "next" then AudioApp.scanFiles(); AudioApp.selectRelative(1) end
            if lowRest == "prev" then AudioApp.scanFiles(); AudioApp.selectRelative(-1) end
            if lowRest == "play" or lowRest == "pause" or lowRest == "stop" or lowRest == "next" or lowRest == "prev" then R.close(); return true end
        end
    elseif tok == "help" then
        state.runMessage = "apps: chess player audio files notes settings timer monitor | cmd: reboot sleep render_sleep on/off gpu on/off"
        return true
    end

    local appId = findAppAlias(tok)
    if appId then
        local arg = normalizeArg(rest)
        R.close()
        if type(openApp) == "function" then openApp(appId) end
        if arg and arg ~= "" then
            if appId == "player" and type(PixelPlayer) == "table" and PixelPlayer.openFileByPath then
                pcall(PixelPlayer.openFileByPath, arg)
            elseif appId == "audio" and type(AudioApp) == "table" then
                if AudioApp.scanFiles then AudioApp.scanFiles() end
                if AudioApp.openTrack then pcall(AudioApp.openTrack, arg, true) end
            elseif appId == "video" and type(MediaPlayer) == "table" and MediaPlayer.openLocalPath then
                pcall(MediaPlayer.openLocalPath, arg)
            end
        end
        return true
    end
    state.runError = "Unknown command/app: " .. tok
    return false
end

function R.submit()
    return R.execute(currentText())
end

-- Возвращает true если клавиша обработана окном Run
function R.handleKey(k, held)
    ensureState()
    if not state.runOpen then return false end
    if k == keys.escape then
        if not held then R.close() end
        return true
    elseif k == keys.enter or k == keys.numPadEnter then
        if not held then R.submit() end
        return true
    elseif k == keys.tab then
        if not held then R.complete() end
        return true
    elseif k == keys.up then
        if not held then R.historyMove(-1) end
        return true
    elseif k == keys.down then
        if not held then R.historyMove(1) end
        return true
    elseif k == keys.backspace then
        if not held then TextInput.backspace(state.runInput); state.runTabKey = nil end
        return true
    elseif k == keys.delete then
        if not held then TextInput.delete(state.runInput); state.runTabKey = nil end
        return true
    elseif k == keys.left then
        if not held then TextInput.move(state.runInput, -1) end
        return true
    elseif k == keys.right then
        if not held then TextInput.move(state.runInput, 1) end
        return true
    elseif k == keys.home then
        if not held then TextInput.move(state.runInput, -9999) end
        return true
    elseif k == keys["end"] then
        if not held then TextInput.move(state.runInput, 9999) end
        return true
    end
    return false
end

return R
