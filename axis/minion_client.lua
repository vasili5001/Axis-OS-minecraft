-- minion_client.lua — клиент для черепашек (CC:Tweaked Turtle) для приложения Minions в Axis 1.
-- Загрузите этот файл на черепашку (например, /minion_client.lua) и запустите: minion_client
-- Связь: rednet (протокол "minions"), автоматически открывает беспроводной/проводной модем.
-- Роль: "miner" при наличии кирки, "camera" при наличии камеры/Viewfinder (или ROLE_OVERRIDE).

local CONFIG = {
    -- Можно принудительно задать роль: "camera" (ручной дрон) или "miner" (шахтёр-программист).
    ROLE_OVERRIDE = nil,
    -- Имя миньона (по умолчанию метка компьютера или "Minion-<id>").
    NAME = nil,
    PROTOCOL = "minions",
    -- true — автоматически запускать цикл при загрузке файла (обычный режим для черепашки).
    AUTOSTART = true,
}

local CLIENT = {
    config = CONFIG,
    running = false,
    stopRequested = false,
    currentProgram = nil,
}

local G = _G or {}
G.MINION_CLIENT = CLIENT
G.minionClient = CLIENT

local function toStr(v)
    return tostring(v or "")
end

local function safeCall(fn, ...)
    if type(fn) ~= "function" then return false, nil end
    local res = { pcall(fn, ...) }
    return res[1] == true, res[2], res[3], res[4]
end

local function getFuel()
    if type(turtle) ~= "table" or type(turtle.getFuelLevel) ~= "function" then return 0 end
    local ok, fuel = pcall(turtle.getFuelLevel)
    if not ok then return 0 end
    if fuel == "unlimited" then return "unlimited" end
    return tonumber(fuel) or 0
end

local function getFuelLimit()
    if type(turtle) ~= "table" or type(turtle.getFuelLimit) ~= "function" then return nil end
    local ok, lim = pcall(turtle.getFuelLimit)
    if not ok then return nil end
    if lim == "unlimited" then return "unlimited" end
    return tonumber(lim)
end

local function fuelAvailable()
    local f = getFuel()
    if f == "unlimited" then return true end
    return (tonumber(f) or 0) > 0
end

local function inspectItemForRole(item, stateFlags)
    if type(item) ~= "table" then return end
    local name = tostring(item.name or item.id or ""):lower()
    if name == "" then return end
    if name:find("pickaxe", 1, true) or name:find("pick", 1, true) and name:find("axe", 1, true) then
        stateFlags.miner = true
    end
    if name:find("camera", 1, true) or name:find("viewfinder", 1, true)
        or name:find("vista", 1, true) or name:find("cctv", 1, true) then
        stateFlags.camera = true
    end
end

local function detectRole()
    if CONFIG.ROLE_OVERRIDE == "camera" or CONFIG.ROLE_OVERRIDE == "miner" then
        return CONFIG.ROLE_OVERRIDE
    end
    local flags = { miner = false, camera = false }
    if type(turtle) == "table" then
        if type(turtle.getEquippedLeft) == "function" then
            local ok, item = pcall(turtle.getEquippedLeft)
            if ok then inspectItemForRole(item, flags) end
        end
        if type(turtle.getEquippedRight) == "function" then
            local ok, item = pcall(turtle.getEquippedRight)
            if ok then inspectItemForRole(item, flags) end
        end
        if type(turtle.getItemDetail) == "function" then
            for slot = 1, 16 do
                local ok, item = pcall(turtle.getItemDetail, slot)
                if ok then inspectItemForRole(item, flags) end
            end
        end
        if type(turtle.getInventory) == "function" then
            local ok, inv = pcall(turtle.getInventory)
            if ok and type(inv) == "table" then
                for _, item in pairs(inv) do inspectItemForRole(item, flags) end
            end
        end
    end
    if flags.miner then return "miner" end
    if flags.camera then return "camera" end
    return "camera"
end

CLIENT.detectRole = detectRole
CLIENT.getFuel = getFuel

local function localLabel()
    if CONFIG.NAME and tostring(CONFIG.NAME) ~= "" then return tostring(CONFIG.NAME) end
    if type(os) == "table" and type(os.getComputerLabel) == "function" then
        local ok, lbl = pcall(os.getComputerLabel)
        if ok and lbl and tostring(lbl) ~= "" then return tostring(lbl) end
    end
    local id = 0
    if type(os) == "table" and type(os.getComputerID) == "function" then
        local ok, v = pcall(os.getComputerID); if ok then id = tonumber(v) or 0 end
    end
    return "Minion-" .. tostring(id)
end

local function currentInfo()
    local id = 0
    if type(os) == "table" and type(os.getComputerID) == "function" then
        local ok, v = pcall(os.getComputerID); if ok then id = tonumber(v) or 0 end
    end
    return {
        type = "minion_info",
        id = id,
        name = localLabel(),
        role = detectRole(),
        fuel = getFuel(),
        fuelMax = getFuelLimit(),
        status = CLIENT.running and "running" or "idle",
        busy = CLIENT.running == true,
    }
end

-- ===== Модем / rednet =====

local function candidateNames()
    local seen, out = {}, {}
    local function add(n)
        if type(n) == "string" and n ~= "" and not seen[n] then
            seen[n] = true
            out[#out + 1] = n
        end
    end
    for _, side in ipairs({ "left", "right", "back", "top", "bottom", "front" }) do add(side) end
    if type(peripheral) == "table" and type(peripheral.getNames) == "function" then
        local ok, list = pcall(peripheral.getNames)
        if ok and type(list) == "table" then
            for _, n in ipairs(list) do add(tostr(n)) end
        end
    end
    if #out <= 6 and type(peripheral) == "table" and type(peripheral.find) == "function" then
        for _, kind in ipairs({ "modem", "wireless_modem" }) do
            local ok, nm = pcall(peripheral.find, kind)
            if ok and nm ~= nil then add(tostr(nm)) end
        end
    end
    return out
end

function CLIENT.openModems()
    local opened = 0
    for _, name in ipairs(candidateNames()) do
        local isModem = false
        local typ = nil
        if type(peripheral) == "table" and type(peripheral.getType) == "function" then
            local ok, t = pcall(peripheral.getType, name)
            if ok and type(t) == "string" and t:lower():find("modem", 1, true) then typ = t; isModem = true end
        end
        if not isModem and type(peripheral) == "table" and type(peripheral.hasType) == "function" then
            local ok, has = pcall(peripheral.hasType, name, "modem")
            if ok and has then isModem = true end
        end
        if isModem and type(rednet) == "table" and type(rednet.open) == "function" then
            local ok, res = pcall(rednet.open, name)
            if ok and res ~= false then opened = opened + 1 end
        end
    end
    return opened > 0, opened
end

local function sendReply(sender, payload)
    if sender == nil then return false end
    if type(rednet) ~= "table" or type(rednet.send) ~= "function" then return false end
    local ok, res = pcall(rednet.send, sender, payload, CONFIG.PROTOCOL)
    return ok and res ~= false
end

-- ===== Одиночные команды =====

local function isKnownCommand(cmd)
    cmd = toStr(cmd):lower()
    return cmd == "forward" or cmd == "back" or cmd == "backward" or cmd == "left" or cmd == "right"
        or cmd == "turnleft" or cmd == "turnright" or cmd == "turn_left" or cmd == "turn_right"
        or cmd == "up" or cmd == "down" or cmd == "dig" or cmd == "digup" or cmd == "digdown"
        or cmd == "dig_up" or cmd == "dig_down" or cmd == "place" or cmd == "placeblock"
        or cmd == "refuel" or cmd == "stop" or cmd == "minion_stop"
end

function CLIENT.executeCommand(cmd)
    cmd = toStr(cmd):lower()
    if cmd == "forward" or cmd == "fwd" then
        if not fuelAvailable() then return "No fuel" end
        local ok, res = pcall(function() return turtle.forward() end)
        if ok and res then return "OK" end
        if not fuelAvailable() then return "No fuel" end
        return "Blocked"
    elseif cmd == "back" or cmd == "backward" then
        if not fuelAvailable() then return "No fuel" end
        local ok, res = pcall(function() return turtle.back() end)
        if ok and res then return "OK" end
        if not fuelAvailable() then return "No fuel" end
        return "Blocked"
    elseif cmd == "left" or cmd == "turnleft" or cmd == "turn_left" then
        if not fuelAvailable() then return "No fuel" end
        local ok, res = pcall(function() return turtle.turnLeft() end)
        if ok and res then return "OK" end
        if not fuelAvailable() then return "No fuel" end
        return "Blocked"
    elseif cmd == "right" or cmd == "turnright" or cmd == "turn_right" then
        if not fuelAvailable() then return "No fuel" end
        local ok, res = pcall(function() return turtle.turnRight() end)
        if ok and res then return "OK" end
        if not fuelAvailable() then return "No fuel" end
        return "Blocked"
    elseif cmd == "up" then
        if not fuelAvailable() then return "No fuel" end
        local ok, res = pcall(function() return turtle.up() end)
        if ok and res then return "OK" end
        if not fuelAvailable() then return "No fuel" end
        return "Blocked"
    elseif cmd == "down" then
        if not fuelAvailable() then return "No fuel" end
        local ok, res = pcall(function() return turtle.down() end)
        if ok and res then return "OK" end
        if not fuelAvailable() then return "No fuel" end
        return "Blocked"
    elseif cmd == "dig" then
        if not fuelAvailable() then return "No fuel" end
        local ok, res = pcall(function() return turtle.dig() end)
        if ok and res then return "OK" end
        if not fuelAvailable() then return "No fuel" end
        return "Blocked"
    elseif cmd == "digup" or cmd == "dig_up" then
        if not fuelAvailable() then return "No fuel" end
        local ok, res = pcall(function() return turtle.digUp() end)
        if ok and res then return "OK" end
        if not fuelAvailable() then return "No fuel" end
        return "Blocked"
    elseif cmd == "digdown" or cmd == "dig_down" then
        if not fuelAvailable() then return "No fuel" end
        local ok, res = pcall(function() return turtle.digDown() end)
        if ok and res then return "OK" end
        if not fuelAvailable() then return "No fuel" end
        return "Blocked"
    elseif cmd == "place" or cmd == "placeblock" or cmd == "place_block" then
        if not fuelAvailable() then return "No fuel" end
        local ok, res = pcall(function() return turtle.place() end)
        if ok and res then return "OK" end
        if not fuelAvailable() then return "No fuel" end
        return "Blocked"
    elseif cmd == "refuel" then
        if type(turtle) ~= "table" or type(turtle.refuel) ~= "function" then return "No fuel" end
        local ok, res = pcall(turtle.refuel, 1)
        if ok and res then return "OK" end
        return "No fuel"
    elseif cmd == "stop" or cmd == "minion_stop" then
        CLIENT.stopRequested = true
        return "Stopped"
    end
    return "Unknown"
end

CLIENT.manual = CLIENT.executeCommand

-- ===== Разбор и выполнение программ =====

local function isPingMessage(msg)
    if msg == "minion_ping" then return true end
    if type(msg) == "table" then
        local t = toStr(msg.type or msg.cmd or msg.command):lower()
        if t == "minion_ping" or msg.ping == true then return true end
    end
    return false
end

local function isStopMessage(msg)
    if msg == "minion_stop" or msg == "stop" then return true end
    if type(msg) == "table" then
        local t = toStr(msg.type or msg.cmd or msg.command):lower()
        if t == "minion_stop" or t == "stop" or msg.stop == true then return true end
    end
    return false
end

local function normalizeBlock(raw)
    if type(raw) == "string" then
        return { type = raw:lower() }
    end
    if type(raw) ~= "table" then return nil end
    local t = raw.type or raw.cmd or raw.command or raw.action or raw.op or raw.name
    if type(t) == "table" then t = t.type or t.cmd or t.command end
    t = toStr(t):lower()
    local count = raw.count or raw.n or raw.times or raw["repeat"] or raw.repeats or raw.value
    local body = raw.body or raw.children or raw.commands or raw.cmds or raw.program or raw.blocks or raw.steps
    if t == "" and (raw["repeat"] ~= nil or raw.count ~= nil) and body ~= nil then
        t = "repeat"
    end
    if t == "loop" or t == "repeat_n" or t == "repeatn" or t == "for" then t = "repeat" end
    if t == "turn_left" or t == "turnleft" then t = "left" end
    if t == "turn_right" or t == "turnright" then t = "right" end
    if t == "dig_up" then t = "digup" end
    if t == "dig_down" then t = "digdown" end
    if t == "placeblock" or t == "place_block" then t = "place" end
    return { type = t, count = count, body = body, raw = raw }
end

local function decodeProgram(program)
    if type(program) == "string" then
        local data = nil
        if type(textutils) == "table" and type(textutils.unserialise) == "function" then
            local ok, res = pcall(textutils.unserialise, program)
            if ok and type(res) == "table" then data = res end
        end
        if not data and type(textutils) == "table" and type(textutils.unserialiseJSON) == "function" then
            local ok, res = pcall(textutils.unserialiseJSON, program)
            if ok and type(res) == "table" then data = res end
        end
        program = data or {}
    end
    if type(program) ~= "table" then return {} end
    if type(program.program) == "table" then program = program.program
    elseif type(program.commands) == "table" then program = program.commands
    elseif type(program.blocks) == "table" then program = program.blocks
    elseif type(program.script) == "table" then program = program.script
    end
    if program[1] == nil and (program.type ~= nil or program.cmd ~= nil or program.command ~= nil) then
        return { program }
    end
    return program
end

local function pollForStop(sender)
    if type(rednet) ~= "table" or type(rednet.receive) ~= "function" then return end
    for _ = 1, 8 do
        local ok, s, msg = pcall(rednet.receive, CONFIG.PROTOCOL, 0)
        if not ok or s == nil then break end
        if isStopMessage(msg) then
            CLIENT.stopRequested = true
            return
        elseif isPingMessage(msg) then
            sendReply(s, currentInfo())
        end
    end
end

local function executeSequence(seq, sender, depth, log)
    if depth > 32 then
        log[#log + 1] = "Blocked"
        return "Blocked"
    end
    local i = 1
    local n = #seq
    while i <= n do
        if CLIENT.stopRequested then return "Stopped" end
        pollForStop(sender)
        if CLIENT.stopRequested then return "Stopped" end
        local block = normalizeBlock(seq[i])
        if block and block.type ~= "" then
            if block.type == "repeat" then
                local count = tonumber(block.count) or 1
                count = math.max(1, math.min(10000, math.floor(count)))
                local body = nil
                local consumesRest = false
                if type(block.body) == "table" and #block.body > 0 then
                    body = block.body
                else
                    body = {}
                    for j = i + 1, n do body[#body + 1] = seq[j] end
                    consumesRest = true
                end
                for _ = 1, count do
                    if CLIENT.stopRequested then return "Stopped" end
                    local err = executeSequence(body, sender, depth + 1, log)
                    if err then return err end
                end
                if consumesRest then break end
            else
                local result = CLIENT.executeCommand(block.type)
                log[#log + 1] = block.type .. ": " .. tostring(result)
                if result == "OK" then
                    -- продолжаем
                elseif result == "Stopped" then
                    CLIENT.stopRequested = true
                    return "Stopped"
                else
                    log[#log + 1] = result
                    return result
                end
            end
        end
        i = i + 1
    end
    return nil
end

function CLIENT.executeProgram(program, sender)
    local list = decodeProgram(program)
    CLIENT.running = true
    CLIENT.stopRequested = false
    CLIENT.currentProgram = list
    local log = {}
    local err = executeSequence(list, sender, 1, log)
    CLIENT.running = false
    local status
    if CLIENT.stopRequested then status = "Stopped"
    elseif err then status = err
    else status = "Done" end
    log[#log + 1] = status
    local result = {
        type = "minion_result",
        id = (currentInfo()).id,
        status = status,
        ok = status == "Done",
        log = log,
        fuel = getFuel(),
    }
    CLIENT.stopRequested = false
    if sender ~= nil then
        sendReply(sender, result)
    end
    return status, log, result
end

CLIENT.runProgram = CLIENT.executeProgram

local function handleProgramMessage(sender, payload)
    return CLIENT.executeProgram(payload, sender)
end

-- ===== Обработка входящего сообщения =====

function CLIENT.handleMessage(sender, msg, protocol)
    if msg == nil then return false end
    -- распаковка сериализованной Lua-таблицы
    if type(msg) == "string" then
        local trimmed = msg:gsub("^%s+", "")
        if trimmed:sub(1, 1) == "{" then
            if type(textutils) == "table" and type(textutils.unserialise) == "function" then
                local ok, data = pcall(textutils.unserialise, msg)
                if ok and type(data) == "table" then
                    return CLIENT.handleMessage(sender, data, protocol)
                end
            end
        end
    end
    if isPingMessage(msg) then
        sendReply(sender, currentInfo())
        return "ping"
    end
    if isStopMessage(msg) then
        CLIENT.stopRequested = true
        sendReply(sender, "Stopped")
        return "stop"
    end
    if type(msg) == "table" then
        local mtype = toStr(msg.type or msg.kind):lower()
        if mtype == "minion_program" or msg.program ~= nil or msg.blocks ~= nil or msg.script ~= nil then
            local program = msg.program or msg.commands or msg.blocks or msg.script or msg
            handleProgramMessage(sender, program)
            return "program"
        end
        if mtype == "minion_cmd" or msg.cmd ~= nil or msg.command ~= nil or msg.action ~= nil or msg.op ~= nil then
            local cmd = msg.cmd or msg.command or msg.action or msg.op or msg.message
            if type(cmd) == "string" then
                local low = cmd:lower()
                if low == "minion_program" or low == "program" or low == "run" then
                    local program = msg.program or msg.commands or msg.blocks or msg.args or msg.message
                    handleProgramMessage(sender, program)
                    return "program"
                elseif low == "minion_ping" then
                    sendReply(sender, currentInfo())
                    return "ping"
                elseif low == "minion_stop" or low == "stop" then
                    CLIENT.stopRequested = true
                    sendReply(sender, "Stopped")
                    return "stop"
                elseif isKnownCommand(low) then
                    if CLIENT.running then
                        sendReply(sender, "Blocked")
                        return "Blocked"
                    end
                    local res = CLIENT.executeCommand(low)
                    sendReply(sender, res)
                    return res
                end
            end
        end
        -- голая таблица-массив блоков (например, { {type="forward"}, {type="repeat",count=2} })
        if msg[1] ~= nil then
            handleProgramMessage(sender, msg)
            return "program"
        end
        -- таблица с одной командой: { forward = true } / { dig = ... } etc.
        for k, v in pairs(msg) do
            local low = toStr(k):lower()
            if isKnownCommand(low) and (v == true or type(v) == "number" or type(v) == "string") then
                local res = CLIENT.executeCommand(low)
                sendReply(sender, res)
                return res
            end
        end
        -- запасной вариант: сообщение с полем message
        if msg.message ~= nil then
            return CLIENT.handleMessage(sender, msg.message, protocol)
        end
        return "unknown"
    elseif type(msg) == "string" then
        local low = msg:lower()
        if isKnownCommand(low) then
            if CLIENT.running then
                sendReply(sender, "Blocked")
                return "Blocked"
            end
            local res = CLIENT.executeCommand(low)
            sendReply(sender, res)
            return res
        end
        sendReply(sender, "Unknown")
        return "Unknown"
    end
    return "unknown"
end

CLIENT.processMessage = CLIENT.handleMessage
CLIENT.onMessage = CLIENT.handleMessage

-- ===== Главный цикл =====

function CLIENT.main()
    CLIENT.openModems()
    if type(rednet) ~= "table" or type(rednet.receive) ~= "function" then
        return false
    end
    while true do
        local ok, sender, msg, protocol = pcall(rednet.receive, CONFIG.PROTOCOL)
        if not ok then
            -- нет модема / временная ошибка: пробуем открыть модем снова
            CLIENT.openModems()
            if type(os) == "table" and type(os.sleep) == "function" then
                pcall(os.sleep, 1)
            else
                break
            end
        elseif sender ~= nil then
            CLIENT.handleMessage(sender, msg, protocol)
        else
            break
        end
    end
    return true
end

CLIENT.start = CLIENT.main

if CONFIG.AUTOSTART
    and rawget(_G or {}, "MINION_CLIENT_NO_AUTOSTART") ~= true
    and type(turtle) == "table"
    and type(rednet) == "table"
    and type(rednet.receive) == "function" then
    CLIENT.main()
end

return CLIENT
