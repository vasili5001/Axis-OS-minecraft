-- Axis: модуль коммуникации (модемы, радио/глобальный чат, мост World/Game)
-- Совместимость: Lua 5.1 / 5.2 / 5.4 (CC:Tweaked), без goto и table.unpack

local C = {}

-- Разбиение UTF-8 строки на символы
local function utf8Chars(s)
    s = tostring(s or "")
    local chars = {}
    local i, len = 1, #s
    while i <= len do
        local b = s:byte(i)
        local step = 1
        if b >= 240 then step = 4
        elseif b >= 224 then step = 3
        elseif b >= 192 then step = 2 end
        chars[#chars + 1] = s:sub(i, math.min(len, i + step - 1))
        i = i + step
    end
    return chars
end

local function utf8Len(s)
    return #utf8Chars(s)
end

local function utf8Sub(s, i, j)
    local chars = utf8Chars(s)
    local n = #chars
    i = i or 1
    j = j or n
    if i < 0 then i = n + i + 1 end
    if j < 0 then j = n + j + 1 end
    i = math.max(1, i)
    j = math.min(n, j)
    if i > j then return "" end
    return table.concat(chars, "", i, j)
end

local function utf8Backspace(s)
    local chars = utf8Chars(s)
    if #chars == 0 then return "" end
    table.remove(chars)
    return table.concat(chars)
end

-- Создание объекта коммуникации.
-- opts.state            — таблица состояния ОС
-- opts.getDeviceName()  — имя устройства (отправитель)
-- opts.bridgeConfig     — { worldUrl, gameUrl, room }
-- opts.clamp(a,b,c), opts.utf8Sub(s,i,j), opts.utf8Len(s) — вспомогательные функции ОС
-- opts.getModems()      — возвращает attachedModems, hasWirelessModem
-- opts.refreshModems()  — пересканировать модемы и обновить локальные переменные ОС
function C.create(opts)
    opts = opts or {}
    local state = opts.state
    if not state and opts.getState then state = opts.getState() end
    state = state or {}

    -- Структуры чата (подстраховка на случай неполного state)
    state.chatLogs = state.chatLogs or { [1] = {}, [2] = {}, [3] = {}, [4] = {} }
    for m = 1, 4 do
        if type(state.chatLogs[m]) ~= "table" then state.chatLogs[m] = {} end
    end
    state.chatSeen = state.chatSeen or {}
    state.chatSent = state.chatSent or {}
    state.chatKnown = state.chatKnown or {}
    state.chatUnreadByMode = state.chatUnreadByMode or { 0, 0, 0, 0 }

    local comm = {}
    local axisChat = {}
    comm.axisChat = axisChat

    -- Обёртки над переданными извне вспомогательными функциями
    local function clampVal(val, mn, mx)
        if opts.clamp then return opts.clamp(val, mn, mx) end
        return math.max(mn, math.min(mx, val))
    end

    local function sub(s, i, j)
        if opts.utf8Sub then return opts.utf8Sub(s, i, j) end
        return utf8Sub(s, i, j)
    end

    local function backspaceStr(s)
        if opts.utf8Backspace then return opts.utf8Backspace(s) end
        return utf8Backspace(s)
    end

    local function deviceName()
        if opts.getDeviceName then
            local ok, name = pcall(opts.getDeviceName)
            if ok and name ~= nil then return tostring(name) end
        end
        return "Axis"
    end

    local function refresh()
        if opts.refreshModems then opts.refreshModems() end
    end

    -- Текущий список модемов из локальных переменных ОС: attached, hasWirelessModem
    local function getModems()
        if opts.getModems then
            local attached, wireless = opts.getModems()
            return attached or {}, wireless == true
        end
        return {}, false
    end

    -- Реальная телеметрия трафика модемов (в памяти ОС, без симуляции)
    local function modemStats()
        if type(state.modemStats) ~= "table" then
            state.modemStats = { tx = 0, rx = 0, lastDist = nil }
        end
        return state.modemStats
    end

    local function txBump()
        local st = modemStats()
        st.tx = (tonumber(st.tx) or 0) + 1
    end
    comm.modemStats = modemStats
    comm.noteModemRx = function(distance)
        local st = modemStats()
        st.rx = (tonumber(st.rx) or 0) + 1
        st.lastDist = tonumber(distance)
    end

    -- Поиск и инициализация ВСЕХ модемов (включая встроенный модем Pocket Computer).
    -- Не использует внешнее состояние: каждый вызов возвращает свежие attached, known, wireless.
    function comm.detectModems()
        local attached, known, wireless = {}, {}, false

        local candidates, seen = {}, {}
        local okNames, names = pcall(peripheral.getNames)
        if okNames and type(names) == "table" then
            for _, name in ipairs(names) do candidates[#candidates + 1] = name end
        end
        -- Pocket Computer: встроенный модем считается установленным на стороне "back".
        -- Проверяем стороны явно — на случай, если getNames() их не вернул.
        for _, side in ipairs({ "back", "left", "right", "top", "bottom", "front" }) do
            local okType, ty = pcall(peripheral.getType, side)
            if okType and ty == "modem" then candidates[#candidates + 1] = side end
        end

        local wirelessList, wiredList = {}, {}
        for _, name in ipairs(candidates) do
            if not seen[name] then
                seen[name] = true
                local okType, ty = pcall(peripheral.getType, name)
                if okType and ty == "modem" then
                    local isW = false
                    local okW, resW = pcall(peripheral.call, name, "isWireless")
                    if okW and resW == true then isW = true end
                    if isW then
                        wirelessList[#wirelessList + 1] = name
                        wireless = true
                    else
                        wiredList[#wiredList + 1] = name
                    end
                end
            end
        end

        -- Сначала беспроводные, затем проводные (как в исходном startup.lua)
        for _, s in ipairs(wirelessList) do
            attached[#attached + 1] = s
            known[s] = true
        end
        for _, s in ipairs(wiredList) do
            attached[#attached + 1] = s
            known[s] = true
        end

        -- Открываем радио-канал и глобальный канал 65535 на каждом модеме
        local radioCh = state.chatRadioCh or 101
        for _, side in ipairs(attached) do
            pcall(peripheral.call, side, "open", radioCh)
            pcall(peripheral.call, side, "open", 65535)
            if rednet and rednet.isOpen and rednet.open then
                local okOpen, isOpen = pcall(rednet.isOpen, side)
                if okOpen and not isOpen then pcall(rednet.open, side) end
            end
        end
        return attached, known, wireless
    end

    local maxMessage = 768
    local pending = {}

    -- Очистка текста от управляющих символов и обрезка по числу UTF-8 символов
    local function clean(v, cap)
        local s = tostring(v or ""):gsub("[%z\1-\31\127]", " ")
        return sub(s, 1, cap)
    end

    local function now()
        if os.epoch then
            local ok, t = pcall(os.epoch, "utc")
            if ok and type(t) == "number" then return t end
        end
        return math.floor(os.clock() * 1000)
    end

    -- Постоянная история чата: axis/chat_history.json (последние 60 записей на режим)
    local chatHistoryPath = "axis/chat_history.json"
    local chatHistoryLimit = 60

    local function saveChatHistory()
        pcall(function()
            if type(fs) ~= "table" or type(textutils) ~= "table" or not textutils.serialiseJSON then return end
            local logs = {}
            for m = 1, 4 do
                local src = state.chatLogs[m] or {}
                local out = {}
                local first = #src - chatHistoryLimit + 1
                if first < 1 then first = 1 end
                for i = first, #src do
                    local e = src[i]
                    if type(e) == "table" then
                        local item = {}
                        if e.tag ~= nil then item.tag = e.tag end
                        if e.sender ~= nil then item.sender = e.sender end
                        if e.text ~= nil then item.text = e.text end
                        if e.own ~= nil then item.own = e.own == true end
                        if e.mid ~= nil then item.mid = e.mid end
                        out[#out + 1] = item
                    end
                end
                logs[m] = out
            end
            local data = textutils.serialiseJSON({ format = "AxisChat", version = 1, logs = logs })
            if type(data) ~= "string" then return end
            if fs.exists and not fs.exists("axis") then pcall(fs.makeDir, "axis") end
            local f = fs.open(chatHistoryPath, "w")
            if not f then return end
            f.write(data)
            f.close()
        end)
    end

    local function loadChatHistory()
        pcall(function()
            if type(fs) ~= "table" or type(textutils) ~= "table" or not textutils.unserialiseJSON then return end
            if not fs.exists or not fs.exists(chatHistoryPath) then return end
            local f = fs.open(chatHistoryPath, "r")
            if not f then return end
            local data = f.readAll()
            f.close()
            if type(data) ~= "string" or data == "" then return end
            local decoded = textutils.unserialiseJSON(data)
            if type(decoded) ~= "table" or decoded.format ~= "AxisChat" or type(decoded.logs) ~= "table" then return end
            if decoded.version ~= nil and tonumber(decoded.version) ~= 1 then return end
            for m = 1, 4 do
                local saved = decoded.logs[m]
                if saved == nil then saved = decoded.logs[tostring(m)] end
                if type(saved) == "table" then
                    local list = {}
                    for _, e in ipairs(saved) do
                        if type(e) == "table" and e.text ~= nil then
                            local item = {
                                tag = tostring(e.tag or ""),
                                sender = tostring(e.sender or "Node"),
                                text = tostring(e.text),
                                own = e.own == true,
                            }
                            if e.mid ~= nil and tostring(e.mid) ~= "" then
                                item.mid = tostring(e.mid)
                            end
                            list[#list + 1] = item
                        end
                    end
                    if #list > 0 then
                        while #list > chatHistoryLimit do table.remove(list, 1) end
                        state.chatLogs[m] = list
                    end
                end
            end
            -- Все mid из загруженной истории — навсегда известные (защита от дублей при sync)
            for m = 1, 4 do
                for _, e in ipairs(state.chatLogs[m] or {}) do
                    if type(e) == "table" and e.mid ~= nil then
                        state.chatKnown[tostring(e.mid)] = true
                    end
                end
            end
        end)
    end

    loadChatHistory()

    -- Добавление сообщения в лог режима; возвращает true, если сообщение принято
    local function push(mode, tag, sender, raw, own, mid)
        local txt = clean(raw, maxMessage)
        if not txt:find("%S") then return false end
        if mid ~= nil and tostring(mid) ~= "" then
            mid = tostring(mid)
        else
            mid = "h:" .. tostring(now()) .. ":" .. tostring(math.random(100000, 999999))
        end
        local log = state.chatLogs[mode]
        if type(log) ~= "table" then
            log = {}
            state.chatLogs[mode] = log
        end
        log[#log + 1] = {
            tag = clean(tag, 28),
            sender = clean(sender, 28),
            text = txt,
            own = own == true,
            mid = mid
        }
        if #log > chatHistoryLimit then table.remove(log, 1) end
        state.chatKnown[mid] = true
        saveChatHistory()
        if not own then
            state.chatUnreadByMode[mode] = (state.chatUnreadByMode[mode] or 0) + 1
            if state.activeWin ~= "chat" or state.chatMode ~= mode then
                state.chatUnread = (state.chatUnread or 0) + 1
            end
        end
        return true
    end

    -- Защита от дублей: одно и то же сообщение может прийти и «сырым» пакетом,
    -- и в обёртке rednet (старые версии Axis рассылали оба варианта).
    local function alreadySeen(key, lifetime)
        if not key or key == "" then return false end
        local t = now()
        for k, stamp in pairs(state.chatSeen) do
            if t - stamp > (lifetime or 20000) then state.chatSeen[k] = nil end
        end
        if state.chatSeen[key] then return true end
        state.chatSeen[key] = t
        return false
    end

    local function contentKey(proto, sender, text)
        return tostring(proto) .. "\0" .. tostring(sender) .. "\0" .. tostring(text)
    end

    function axisChat.status(msg, mode)
        state.chatStatus[mode or state.chatMode] = msg
    end

    function axisChat.select(mode)
        mode = clampVal(math.floor(mode or 1), 1, 4)
        local old = state.chatMode
        if old ~= mode then
            local pendingUnread = state.chatUnreadByMode[mode] or 0
            state.chatUnread = math.max(0, (state.chatUnread or 0) - pendingUnread)
            state.chatUnreadByMode[mode] = 0
            if state.activeWin == "chat" then state.chatUnreadByMode[old] = 0 end
        end
        state.chatMode = mode
        state.chatUnreadByMode[mode] = 0
        state.chatShowApi = false
        refresh()
    end

    function axisChat.radio(delta)
        local old = state.chatRadioCh
        state.chatRadioCh = clampVal(old + (delta or 0), 1, 65530)
        if old ~= state.chatRadioCh then
            -- Закрываем старый канал на всех известных модемах
            local attached = getModems()
            for _, side in ipairs(attached) do
                pcall(peripheral.call, side, "close", old)
            end
            refresh()
            push(1, "[CH " .. state.chatRadioCh .. "]", "System",
                "Radio channel " .. state.chatRadioCh .. " active.", false)
            axisChat.status("Tuned to CH " .. state.chatRadioCh, 1)
        end
        state.chatScroll[1] = 0
    end

    -- Открытие радио-канала и глобального канала 65535 на всех модемах
    local function openAllChannels(attached)
        for _, side in ipairs(attached or getModems()) do
            pcall(peripheral.call, side, "open", state.chatRadioCh)
            pcall(peripheral.call, side, "open", 65535)
        end
    end

    -- Отправка пакета по модемам; возвращает true, если отправлено хотя бы одному
    local function transmit(proto, ch, msg, mode, forcedMid)
        refresh()
        local devName = deviceName()
        local pkt = {
            proto = proto,
            ch = ch,
            sender = devName,
            device = devName,
            id = state.deviceId,
            text = msg,
        }
        if forcedMid ~= nil and tostring(forcedMid) ~= "" then
            pkt.mid = tostring(forcedMid)
        else
            state.chatSeq = (state.chatSeq or 0) + 1
            pkt.mid = tostring(state.deviceId) .. "-" .. tostring(now()) .. "-" .. tostring(state.chatSeq)
        end
        state.chatSent[pkt.mid] = now()
        state.chatKnown[pkt.mid] = true
        alreadySeen(contentKey(proto, devName, msg), 1500)

        -- Берём актуальный список модемов после refreshModems()
        local attached = getModems()
        openAllChannels(attached)
        local sentTo = 0
        for _, side in ipairs(attached) do
            pcall(peripheral.call, side, "open", ch)
            local ok, err = pcall(peripheral.call, side, "transmit", ch, ch, pkt)
            if ok and err ~= false then sentTo = sentTo + 1; txBump() end
        end
        if sentTo > 0 then
            if mode == 1 then
                axisChat.status("Sent on CH " .. ch, mode)
            else
                axisChat.status("Sent to Global", mode)
            end
        else
            axisChat.status("Modem send failed", mode)
        end
        return sentTo > 0
    end

    -- Пара mid для собственного сообщения: base — для пакета, own-... — для лога
    local function nextSendIds()
        state.chatSeq = (state.chatSeq or 0) + 1
        local base = tostring(state.deviceId) .. "-" .. tostring(now()) .. "-" .. tostring(state.chatSeq)
        return base, "own-" .. base
    end

    -- «Сырая» отправка служебного пакета (sync) на канал ch по всем модемам
    local function transmitRawPacket(ch, pkt)
        local attached = getModems()
        openAllChannels(attached)
        local sentTo = 0
        for _, side in ipairs(attached) do
            pcall(peripheral.call, side, "open", ch)
            local ok, res = pcall(peripheral.call, side, "transmit", ch, ch, pkt)
            if ok and res ~= false then sentTo = sentTo + 1; txBump() end
        end
        return sentTo > 0
    end

    local lastSyncRequest = nil
    local lastHistoryReply = nil

    -- Запрос истории чата у других устройств (не чаще раза в 4 секунды)
    local function requestSync()
        refresh()
        local attached = getModems()
        if #attached == 0 then return false end
        local t = now()
        if lastSyncRequest ~= nil and (t - lastSyncRequest) < 4000 then return false end
        local pkt = {
            proto = "axis-sync-req",
            sender = deviceName(),
            id = state.deviceId,
            mid = tostring(state.deviceId) .. "-" .. tostring(t) .. "-sync",
        }
        openAllChannels(attached)
        local sent = false
        for _, side in ipairs(attached) do
            pcall(peripheral.call, side, "open", state.chatRadioCh)
            pcall(peripheral.call, side, "open", 65535)
            local ok, res = pcall(peripheral.call, side, "transmit", state.chatRadioCh, state.chatRadioCh, pkt)
            if ok and res ~= false then sent = true; txBump() end
        end
        if sent then lastSyncRequest = t end
        return sent
    end
    axisChat.requestSync = requestSync

    local cbName, cbSend, cbSendTo, localSay, runLocalCommand

    function axisChat.send(raw)
        local msg = clean(raw, maxMessage):match("^%s*(.-)%s*$")
        if msg == "" then return false end
        refresh()

        -- Локальные команды ОС (!ping/!status/!help/!mods/!say) — в окно чата
        if msg:sub(1, 1) == "!" then
            return runLocalCommand(msg, state.chatMode)
        end
        -- Личное сообщение Minecraft через chatBox: /msg <ник> <текст>
        if msg:sub(1, 5):lower() == "/msg " then
            local nick, body = msg:match("^%S+%s+(%S+)%s+(.+)$")
            if not nick or not body or body == "" then
                localSay(state.chatMode, Design.t("chat_pm_usage"))
                return true
            end
            if not cbName() then
                localSay(state.chatMode, Design.t("chat_cmd_need_chatbox"))
                return true
            end
            local tagged = "[" .. deviceName() .. " -> " .. nick .. "] " .. body
            local okPm, errPm = cbSendTo(tagged, nick)
            if okPm then
                push(state.chatMode, "", "", tagged, true)
                state.chatScroll[state.chatMode] = 0
                axisChat.status(Design.format("chat_pm_sent", nick), state.chatMode)
            else
                localSay(state.chatMode, Design.t("chat_say_failed") .. (errPm and (" (" .. tostring(errPm) .. ")") or ""))
            end
            return true
        end

        local mode = state.chatMode
        local function echo(mid)
            -- Чистый формат в окне Chat: [Axis-0] текст (без [MC]/[GLOBAL] и двоеточий)
            push(mode, "", "", "[" .. deviceName() .. "] " .. msg, true, mid)
            state.chatScroll[mode] = 0
        end

        -- Global без модемов, но с chatBox: обычное сообщение уходит в чат Minecraft
        if mode == 2 and #getModems() == 0 and cbName() then
            local tagged = "[" .. deviceName() .. "] " .. msg
            local okCb = cbSend(tagged)
            local _, ownMidCb = nextSendIds()
            echo(ownMidCb)
            axisChat.status(Design.t(okCb and "chat_say_sent" or "chat_say_failed"), mode)
            return true
        end

        if mode <= 2 then
            local pktMid, ownMid = nextSendIds()
            echo(ownMid)
            local attached = getModems()
            if #attached == 0 then
                axisChat.status("Add Wireless Modem!", mode)
                return true
            end
            local ch = (mode == 1) and state.chatRadioCh or 65535
            transmit((mode == 1) and "axis-radio" or "axis-global", ch, msg, mode, pktMid)
            return true
        end

        local cfg = opts.bridgeConfig or {}
        local url = (mode == 3) and cfg.worldUrl or cfg.gameUrl
        if not http or not http.request or type(url) ~= "string" or url == "" then
            local _, ownMid = nextSendIds()
            echo(ownMid)
            axisChat.status("Local copy (set Bridge URL)", mode)
            return true
        end
        if pending[url] then
            axisChat.status("Bridge busy; draft kept", mode)
            return false
        end
        local packet
        if mode == 3 then
            packet = { proto = "axis-world-v1", room = cfg.room, sender = deviceName(), text = msg }
        else
            packet = { proto = "axis-link-v1", game = "Minecraft", device = deviceName(), text = msg }
        end
        local ok, accepted = pcall(function()
            return http.request(url, textutils.serialiseJSON(packet), { ["Content-Type"] = "application/json" })
        end)
        if not ok or not accepted then
            axisChat.status("Bridge refused; draft kept", mode)
            return false
        end
        pending[url] = { mode = mode, text = msg }
        local _, ownMid = nextSendIds()
        echo(ownMid)
        axisChat.status("Waiting for bridge...", mode)
        return true
    end

    function axisChat.add(text)
        local m = state.chatMode
        state.chatInput[m] = clean((state.chatInput[m] or "") .. text, maxMessage)
    end

    function axisChat.backspace()
        local m = state.chatMode
        state.chatInput[m] = backspaceStr(state.chatInput[m] or "")
    end

    function axisChat.submit()
        local m = state.chatMode
        if type(resetCursorBlink) == "function" then resetCursorBlink() end
        if axisChat.send(state.chatInput[m] or "") then
            state.chatInput[m] = ""
        end
    end

    -- Поддержка chatBox (Advanced Peripherals): необязательные провайдеры из ОС
    function cbName()
        if opts.chatBoxName then
            local ok, n = pcall(opts.chatBoxName)
            if ok and n then return tostring(n) end
        end
        return nil
    end

    function cbSend(text)
        if opts.chatBoxSend then
            local ok, sent, err = pcall(opts.chatBoxSend, text)
            return ok and sent == true, err
        end
        return false, "no_chatbox"
    end

    function cbSendTo(text, player)
        if opts.chatBoxSendTo then
            local ok, sent, err = pcall(opts.chatBoxSendTo, text, player)
            return ok and sent == true, err
        end
        return false, "no_chatbox"
    end

    -- Локальный ответ ОС в окно чата (не отправляется в Minecraft)
    function localSay(mode, text)
        push(mode, "[SYS]", "Axis", tostring(text or ""), true)
        state.chatScroll[mode] = 0
        axisChat.status(tostring(text or ""), mode)
    end

    -- Локальные команды !ping / !status / !help / !mods / !say
    function runLocalCommand(msg, mode)
        local word, rest = msg:match("^!(%S+)%s*(.-)$")
        if not word then return false end
        local cmd = word:lower()
        if cmd == "ping" then
            local n = 0
            if opts.modules and opts.modules.availableCount then
                pcall(function() n = opts.modules.availableCount() end)
            end
            localSay(mode, Design.format("chat_local_pong", deviceName(), tonumber(n) or 0))
            return true
        elseif cmd == "help" then
            localSay(mode, Design.t("chat_local_help1"))
            localSay(mode, Design.t("chat_local_help2"))
            return true
        elseif cmd == "status" then
            local attached = getModems()
            local cb = cbName()
            local modsTxt = ""
            if opts.modules then
                local okM, s = pcall(function()
                    return Design.format("modules_summary", opts.modules.availableCount(), #opts.modules.list())
                end)
                if okM and s then modsTxt = tostring(s) end
            end
            local online = #attached > 0
            local dayNo = (type(gameDayNumber) == "function") and gameDayNumber() or math.max(0, math.floor(tonumber(os.day()) or 1) - 1)
            localSay(mode, Design.t("chat_status_title") .. ": " .. deviceName() .. " | "
                .. Design.format("day_label", dayNo) .. " | "
                .. Design.t(online and "chat_line_online" or "chat_line_offline"))
            localSay(mode, Design.t("chat_line_chatbox") .. ": "
                .. (cb and cb or Design.t("mod_status_none")) .. (modsTxt ~= "" and (" | " .. modsTxt) or ""))
            return true
        elseif cmd == "mods" then
            local lines = {}
            if opts.modules and opts.modules.modsLines then
                pcall(function() lines = opts.modules.modsLines() or {} end)
            end
            if #lines == 0 then
                localSay(mode, Design.t("no_results"))
            else
                for i = 1, #lines do localSay(mode, tostring(lines[i])) end
            end
            return true
        elseif cmd == "say" then
            if rest == "" then
                localSay(mode, Design.t("chat_local_help2"))
                return true
            end
            if not cbName() then
                localSay(mode, Design.t("chat_cmd_need_chatbox"))
                return true
            end
            local tagged = "[" .. deviceName() .. "] " .. rest
            local okS, errS = cbSend(tagged)
            if okS then
                push(mode, "", "", tagged, true)
                state.chatScroll[mode] = 0
                axisChat.status(Design.t("chat_say_sent"), mode)
            else
                localSay(mode, Design.t("chat_say_failed") .. (errS and (" (" .. tostring(errS) .. ")") or ""))
            end
            return true
        end
        localSay(mode, Design.t("chat_local_unknown"))
        return true
    end

    -- Входящие события "chat" от chatBox (username, message, uuid, hidden, byteString)
    function axisChat.fromChatBox(username, message, uuid, hidden, byteString)
        if hidden == true then return false end
        local text = tostring(message or "")
        if text == "" then return false end
        local sender = tostring(username or "Player")
        local mid = "mc:" .. tostring(uuid ~= nil and uuid or (sender .. ":" .. text))
        if state.chatKnown[mid] then return false end
        local ok = push(2, "[MC]", sender, text, false, mid)
        if ok then state.chatScroll[2] = 0 end
        return ok
    end

    -- Системное уведомление в окно чата (4at, вкладка Global), без отправки в сеть/Minecraft
    function axisChat.notify(text, tag)
        local ok = push(2, tostring(tag or "[SYS]"), "Axis", tostring(text or ""), false)
        if ok then state.chatScroll[2] = 0 end
        return ok
    end

    function axisChat.hasChatBox()
        return cbName() ~= nil
    end

    function axisChat.clear()
        state.chatLogs[state.chatMode] = {}
        state.chatScroll[state.chatMode] = 0
        saveChatHistory()
        axisChat.status("Chat cleared", state.chatMode)
    end

    function axisChat.ping()
        local mode = state.chatMode
        if mode > 2 then
            axisChat.status("Ping is available in Radio/Global", mode)
            return false
        end
        refresh()
        local msg = "Ping from " .. deviceName()
        local pktMid, ownMid = nextSendIds()
        push(mode, "", "", "[" .. deviceName() .. "] " .. msg, true, ownMid)
        local attached = getModems()
        if #attached == 0 then
            axisChat.status("Ping saved (no modem!)", mode)
            return false
        end
        transmit((mode == 1) and "axis-radio" or "axis-global",
            (mode == 1) and state.chatRadioCh or 65535, msg, mode, pktMid)
        return true
    end

    function axisChat.modem(side, ch, replyCh, msg)
        -- Если сторона неизвестна — пересканируем модемы
        local attached = getModems()
        local known = false
        for _, s in ipairs(attached) do
            if s == side then known = true; break end
        end
        if not known then
            refresh()
        end
        -- Распаковка rednet-пакета при необходимости
        if type(msg) == "table" and msg.nMessageID ~= nil and msg.message ~= nil then
            msg = msg.message
        end
        -- Служебные пакеты синхронизации истории (не являются сообщениями чата)
        if type(msg) == "table" and msg.proto == "axis-sync-req" then
            if msg.id ~= nil and tostring(msg.id) == tostring(state.deviceId) then return false end
            local t = now()
            if lastHistoryReply ~= nil and (t - lastHistoryReply) < 1500 then return false end
            lastHistoryReply = t
            local entries = {}
            local function collectHistory(mode, limit)
                local log = state.chatLogs[mode] or {}
                local first = #log - limit + 1
                if first < 1 then first = 1 end
                for i = first, #log do
                    local e = log[i]
                    if type(e) == "table" and e.text ~= nil and not e.own then
                        local sender = tostring(e.sender or "")
                        if sender == "" then sender = "Node" end
                        local text = tostring(e.text)
                        local mid = contentKey("hist", sender, text)
                        if e.mid ~= nil and tostring(e.mid) ~= "" then mid = tostring(e.mid) end
                        entries[#entries + 1] = {
                            tag = tostring(e.tag or ""),
                            sender = sender,
                            text = text,
                            own = false,
                            mid = mid,
                            mode = mode,
                        }
                    end
                end
            end
            collectHistory(1, 15)
            collectHistory(2, 15)
            local pkt = {
                proto = "axis-history",
                sender = deviceName(),
                id = state.deviceId,
                mid = "hist-" .. tostring(t),
                entries = entries,
            }
            transmitRawPacket(state.chatRadioCh, pkt)
            return true
        end
        if type(msg) == "table" and msg.proto == "axis-history" then
            if msg.id ~= nil and tostring(msg.id) == tostring(state.deviceId) then return false end
            if type(msg.entries) ~= "table" then return false end
            local me = deviceName()
            local added = false
            for _, entry in ipairs(msg.entries) do
                if type(entry) == "table" and entry.text ~= nil and entry.sender ~= nil then
                    local sender = tostring(entry.sender)
                    local text = tostring(entry.text)
                    -- Свои сообщения из чужой истории не добавляем (эхо)
                    if sender ~= me then
                        local mid
                        if entry.mid ~= nil and tostring(entry.mid) ~= "" then
                            mid = tostring(entry.mid)
                        else
                            mid = contentKey("hist", sender, text)
                        end
                        if not state.chatKnown[mid] and not alreadySeen(mid, 60000) then
                            local mode = (tonumber(entry.mode) == 2) and 2 or 1
                            local tag = entry.tag
                            if tag == nil or tostring(tag) == "" then
                                tag = (mode == 2) and "[GLOBAL]" or ("[CH " .. tostring(state.chatRadioCh) .. "]")
                            else
                                tag = tostring(tag)
                            end
                            if push(mode, tag, sender, text, false, mid) then
                                added = true
                            end
                        end
                    end
                end
            end
            return added
        end
        if type(msg) == "table" and type(msg.text) == "string" then
            if msg.id ~= nil and tostring(msg.id) == tostring(state.deviceId) then return false end
            if msg.mid ~= nil and state.chatSent[tostring(msg.mid)] then return false end
            if msg.mid ~= nil and state.chatKnown[tostring(msg.mid)] then return false end
            local sender = msg.sender or msg.device or "Node"
            if msg.proto == "axis-radio" then
                local targetCh = tonumber(msg.ch) or ch
                if targetCh ~= state.chatRadioCh and ch ~= state.chatRadioCh then return false end
                local key = msg.mid and ("m:" .. tostring(msg.mid)) or contentKey(msg.proto, sender, msg.text)
                if alreadySeen(key) then return false end
                return push(1, "[CH " .. tostring(targetCh) .. "]", sender, msg.text, false, msg.mid)
            elseif msg.proto == "axis-global" then
                local key = msg.mid and ("m:" .. tostring(msg.mid)) or contentKey(msg.proto, sender, msg.text)
                if alreadySeen(key) then return false end
                return push(2, "[GLOBAL]", sender, msg.text, false, msg.mid)
            elseif msg.proto == nil then
                local key = msg.mid and ("m:" .. tostring(msg.mid)) or contentKey("generic", sender, msg.text)
                if alreadySeen(key) then return false end
                if ch == 65535 then
                    return push(2, "[GLOBAL]", sender, msg.text, false, msg.mid)
                elseif ch == state.chatRadioCh then
                    return push(1, "[CH " .. ch .. "]", sender, msg.text, false, msg.mid)
                end
            end
        elseif type(msg) == "string" or type(msg) == "number" then
            local text = tostring(msg)
            local key = contentKey("raw", ch, text)
            if alreadySeen(key) then return false end
            if ch == 65535 then
                return push(2, "[GLOBAL]", "Node", text, false)
            elseif ch == state.chatRadioCh then
                return push(1, "[CH " .. ch .. "]", "Radio", text, false)
            end
        end
        return false
    end

    function axisChat.response(url, handle, failed)
        local request = pending[url]
        if not request then return false end
        pending[url] = nil
        local mode = request.mode
        local success, body
        if handle then
            if not failed then
                success, body = pcall(function()
                    if handle.read then return handle.read(8193) end
                    return handle.readAll()
                end)
            end
            pcall(handle.close)
        end
        if failed or not success or type(body) ~= "string" or #body > 8192 then
            if (state.chatInput[mode] or "") == "" then state.chatInput[mode] = request.text end
            axisChat.status("Bridge failed; check draft", mode)
            return true
        end
        local ok, msg = pcall(textutils.unserialiseJSON, body)
        if not ok or type(msg) ~= "table" or type(msg.text) ~= "string" then
            axisChat.status("Bridge answered (no message)", mode)
            return true
        end
        local cfg = opts.bridgeConfig or {}
        if mode == 3 then
            if (msg.proto == nil or msg.proto == "axis-world-v1") and (msg.room == nil or msg.room == cfg.room) then
                push(3, "[WORLD]", msg.sender or "Remote", msg.text, false)
            else
                axisChat.status("Unexpected World reply", mode)
                return true
            end
        elseif msg.proto == "axis-link-v1" then
            push(4, "[" .. clean(msg.game or "EXT", 20):upper() .. "]", msg.device or "Remote", msg.text, false)
        else
            axisChat.status("Unexpected Game reply", mode)
            return true
        end
        axisChat.status("Bridge replied", mode)
        return true
    end

    function axisChat.scroll(delta)
        local mode = state.chatMode
        state.chatScroll[mode] = clampVal((state.chatScroll[mode] or 0) + delta, 0, state.chatScrollMax or 0)
    end

    function axisChat.currentInput()
        return state.chatInput[state.chatMode] or ""
    end

    return comm
end

return C
