-- axis/minions.lua — Minions: дистанционное управление черепашками (Turtle) по rednet.
-- Режим 1: камера/дрон (ручное управление W/A/S/D, Space, Shift/C, R).
-- Режим 2: шахтёр (Scratch-подобный редактор программ: палитра, очередь, Repeat N, Run/Stop, Save/Load).

local M = {}

M.appId = "minions"
M.PROTOCOL = "minions"
M.PRESET_DIR = "apps/minions/scripts"

local COLORS = {
    blue   = { 59, 130, 246 },
    green  = { 16, 185, 129 },
    yellow = { 245, 158, 11 },
    orange = { 255, 80, 0 },
    purple = { 168, 85, 247 },
    red    = { 239, 68, 68 },
    mint   = { 101, 225, 186 },
    lilac  = { 188, 156, 255 },
}

M.PALETTE = {
    { type = "forward", key = "minions_cmd_forward", color = COLORS.blue },
    { type = "back",    key = "minions_cmd_back",    color = COLORS.blue },
    { type = "left",    key = "minions_cmd_left",    color = COLORS.green },
    { type = "right",   key = "minions_cmd_right",   color = COLORS.green },
    { type = "up",      key = "minions_cmd_up",      color = COLORS.yellow },
    { type = "down",    key = "minions_cmd_down",    color = COLORS.yellow },
    { type = "dig",     key = "minions_cmd_dig",     color = COLORS.orange },
    { type = "digUp",   key = "minions_cmd_dig_up",  color = COLORS.orange },
    { type = "digDown", key = "minions_cmd_dig_down",color = COLORS.orange },
    { type = "place",   key = "minions_cmd_place",   color = COLORS.purple },
    { type = "refuel",  key = "minions_cmd_refuel",  color = COLORS.red },
    { type = "repeat",  key = "minions_cmd_repeat",  color = COLORS.lilac },
}

local VALID_TYPES = {}
for _, b in ipairs(M.PALETTE) do VALID_TYPES[b.type] = b end

local function copyTable(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, x in pairs(v) do out[k] = copyTable(x) end
    return out
end

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function strLen(s)
    if type(utf8Len) == "function" then
        local ok, n = pcall(utf8Len, tostring(s or ""))
        if ok and type(n) == "number" then return n end
    end
    return #tostring(s or "")
end

local function strSub(s, i, j)
    if type(utf8Sub) == "function" then
        local ok, res = pcall(utf8Sub, tostring(s or ""), i, j)
        if ok and type(res) == "string" then return res end
    end
    return tostring(s or ""):sub(i, j)
end

local function clampInt(v, mn, mx)
    v = tonumber(v)
    if not v then return mn end
    v = math.floor(v)
    if v < mn then return mn end
    if v > mx then return mx end
    return v
end

local function isApp(id)
    return id == M.appId
end
M.isApp = isApp

function M.state()
    if type(state) ~= "table" then return {} end
    if type(state.minions) ~= "table" then state.minions = {} end
    local s = state.minions
    if type(s.list) ~= "table" then s.list = {} end
    if type(s.queue) ~= "table" then s.queue = {} end
    if type(s.selectedId) ~= "string" and type(s.selectedId) ~= "number" then s.selectedId = nil end
    if type(s.lastReply) ~= "string" then s.lastReply = "" end
    if type(s.status) ~= "string" then s.status = "" end
    if type(s.modal) ~= "string" then s.modal = nil end
    if type(s.saveName) ~= "string" then s.saveName = "program" end
    if type(s.repeatCount) ~= "number" then s.repeatCount = 3 end
    s.repeatCount = clampInt(s.repeatCount, 1, 99)
    if type(s.queueScroll) ~= "number" then s.queueScroll = 0 end
    if type(s.lastLog) ~= "table" then s.lastLog = {} end
    s.hasModem = s.hasModem == true
    return s
end

function M.touch()
    local s = M.state()
    s.dirty = true
    if type(markWindowDirty) == "function" then pcall(markWindowDirty, M.appId) end
end

function M.tick()
    local s = M.state()
    if s.dirty then
        s.dirty = false
        return true
    end
    return false
end

-- ===== Модемы / rednet =====

function M.findModems()
    local out, seen = {}, {}
    local function consider(name)
        if type(name) ~= "string" or name == "" or seen[name] then return end
        local typ, isModem = nil, false
        pcall(function()
            if type(peripheral) == "table" and type(peripheral.getType) == "function" then
                typ = peripheral.getType(name)
            end
        end)
        if type(typ) == "string" and typ:lower():find("modem", 1, true) then isModem = true end
        if not isModem and type(peripheral) == "table" and type(peripheral.hasType) == "function" then
            local ok, has = pcall(peripheral.hasType, name, "modem")
            if ok and has then isModem = true end
        end
        if isModem then
            seen[name] = true
            local wireless = false
            pcall(function()
                if type(peripheral) == "table" and type(peripheral.call) == "function" then
                    wireless = peripheral.call(name, "isWireless") == true
                end
            end)
            out[#out + 1] = { name = name, wireless = wireless, type = typ }
        end
    end
    for _, side in ipairs({ "left", "right", "back", "top", "bottom", "front" }) do consider(side) end
    if type(peripheral) == "table" and type(peripheral.getNames) == "function" then
        local ok, names = pcall(peripheral.getNames)
        if ok and type(names) == "table" then
            for _, n in ipairs(names) do consider(tostring(n)) end
        end
    end
    if #out == 0 and type(peripheral) == "table" and type(peripheral.find) == "function" then
        for _, kind in ipairs({ "modem", "wireless_modem" }) do
            local ok, name = pcall(peripheral.find, kind)
            if ok and name ~= nil then consider(tostring(name)) end
        end
    end
    table.sort(out, function(a, b)
        if a.wireless ~= b.wireless then return a.wireless end
        return a.name < b.name
    end)
    return out
end

function M.openModems()
    local s = M.state()
    local modems = M.findModems()
    local opened = 0
    if type(rednet) == "table" and type(rednet.open) == "function" then
        for _, m in ipairs(modems) do
            local ok, res = pcall(rednet.open, m.name)
            if ok and res ~= false then opened = opened + 1 end
        end
    end
    s.hasModem = #modems > 0
    s.modemCount = #modems
    s.openedModems = opened
    return #modems > 0, modems
end

function M.ping()
    local s = M.state()
    local hasModem = M.openModems()
    local okSend = false
    if type(rednet) == "table" and type(rednet.broadcast) == "function" then
        local ok, res = pcall(rednet.broadcast, "minion_ping", M.PROTOCOL)
        okSend = ok and res ~= false
    end
    s.lastPing = os.clock()
    if okSend then
        s.status = Design.format("minions_sent", "minion_ping")
    elseif not hasModem then
        s.status = Design.t("minions_no_modem")
    else
        s.status = Design.t("minions_send_fail")
    end
    M.touch()
    return okSend
end

M.scan = M.ping

function M.rednetSend(id, payload)
    if type(rednet) ~= "table" or type(rednet.send) ~= "function" then
        M.state().status = Design.t("minions_send_fail")
        return false
    end
    M.openModems()
    local ok, res = pcall(rednet.send, id, payload, M.PROTOCOL)
    return ok and res ~= false
end

-- ===== Приём сообщений =====

function M.normalizeRole(role)
    role = tostring(role or "camera"):lower()
    if role:find("min", 1, true) or role:find("worker", 1, true) or role:find("dig", 1, true) then
        return "miner"
    end
    return "camera"
end

function M.roleOf(m)
    if type(m) ~= "table" then return "camera" end
    return M.normalizeRole(m.role)
end

local function minionLabel(id, name)
    name = trim(name)
    if name ~= "" then return name end
    return "Minion " .. tostring(id)
end

local function upsertMinion(msg, sender)
    local s = M.state()
    local rawId = msg.id or msg.turtleId or msg.turtle or sender
    if rawId == nil then rawId = #s.list + 1 end
    local idKey = tostring(rawId)
    local existing = nil
    for _, rec in ipairs(s.list) do
        if tostring(rec.id) == idKey then existing = rec; break end
    end
    local role = M.normalizeRole(msg.role or msg.kind or msg.job or (existing and existing.role))
    local name = minionLabel(idKey, msg.name or msg.label or (existing and existing.name))
    local fuel = msg.fuel
    if fuel == nil then fuel = msg.fuelLevel end
    if fuel == nil then fuel = msg.fuel_level end
    if fuel == nil and existing then fuel = existing.fuel end
    if fuel == nil then fuel = 0 end
    local fuelMax = msg.fuelMax or msg.fuelLimit or msg.maxFuel or (existing and existing.fuelMax)
    local status = tostring(msg.status or msg.state or "online")
    local busy = msg.busy == true or status:lower() == "running" or status:lower() == "busy"
    local rec = existing
    if not rec then
        rec = { id = msg.id or sender or idKey }
        s.list[#s.list + 1] = rec
    end
    rec.id = msg.id or sender or rec.id or idKey
    rec.name = name
    rec.role = role
    rec.fuel = fuel
    rec.fuelMax = fuelMax
    rec.status = status
    local statusLow = status:lower()
    rec.online = not (msg.online == false or statusLow:find("offline", 1, true)
        or statusLow:find("disconnect", 1, true) or statusLow:find("оффлайн", 1, true))
    rec.lastSeen = os.clock()
    rec.busy = busy and rec.online
    rec.reply = rec.reply or ""
    if s.selectedId == nil or s.selectedId == "" then
        s.selectedId = rec.id
    end
    return rec
end

local function findMinionBySender(sender)
    local s = M.state()
    local key = tostring(sender)
    for _, rec in ipairs(s.list) do
        if tostring(rec.id) == key then return rec end
    end
    return nil
end

function M.onMessage(sender, msg, protocol)
    local s = M.state()
    local changed = false
    local payload = msg
    if type(payload) == "string" then
        local first = payload:sub(1, 1)
        if first == "{" or first == "[" then
            local ok, data = false, nil
            if type(textutils) == "table" and type(textutils.unserialise) == "function" then
                ok, data = pcall(textutils.unserialise, payload)
            end
            if ok and type(data) == "table" then payload = data end
        end
    end
    if type(payload) == "table" then
        local ptype = tostring(payload.type or payload.kind or "")
        local looksInfo = ptype == "minion_info" or ptype == "minion_ping_reply"
            or (payload.role ~= nil and (payload.fuel ~= nil or payload.fuelLevel ~= nil or payload.name ~= nil))
            or (payload.id ~= nil and payload.role ~= nil)
        if looksInfo then
            local rec = upsertMinion(payload, sender)
            s.status = Design.t("minions_online") .. ": " .. tostring(rec.name)
            if payload.reply then
                s.lastReply = tostring(payload.reply)
                rec.reply = s.lastReply
            end
            if payload.lastReply then
                s.lastReply = tostring(payload.lastReply)
                rec.reply = s.lastReply
            end
            changed = true
        elseif ptype == "minion_result" or ptype == "minion_log" or payload.log ~= nil
            or (payload.status ~= nil and (payload.ok ~= nil or payload.type ~= nil)) then
            local rec = findMinionBySender(sender)
            local status = payload.status or payload.result or payload.message or "Done"
            s.lastReply = tostring(status)
            if type(payload.log) == "table" then
                s.lastLog = copyTable(payload.log)
            end
            if rec then
                rec.reply = s.lastReply
                rec.busy = false
                if payload.fuel ~= nil then rec.fuel = payload.fuel end
                if payload.status ~= nil then rec.status = tostring(payload.status) end
            end
            changed = true
        elseif payload.cmd == "minion_info" or payload.cmd == "minion_ping" then
            local rec = upsertMinion(payload, sender)
            s.status = Design.t("minions_online") .. ": " .. tostring(rec.name)
            changed = true
        elseif payload.type == "minion_cmd" or payload.cmd or payload.command or payload.message then
            -- эхо-ответ в виде таблицы
            local txt = payload.result or payload.status or payload.message or payload.cmd
            if txt ~= nil then
                s.lastReply = tostring(txt)
                local rec = findMinionBySender(sender)
                if rec then rec.reply = s.lastReply; rec.busy = false end
                changed = true
            end
        end
    elseif type(payload) == "string" or type(payload) == "number" then
        local txt = tostring(payload)
        local rec = findMinionBySender(sender)
        if txt == "minion_ping" then
            -- не ответ, игнорируем
        elseif txt == "minion_info" then
            rec = upsertMinion({}, sender)
            changed = true
        else
            s.lastReply = txt
            if rec then
                rec.reply = txt
                if txt == "Done" or txt == "Blocked" or txt == "No fuel" or txt == "Stopped" or txt == "OK" then
                    rec.busy = false
                end
                if txt == "No fuel" then rec.fuel = 0 end
            end
            changed = true
        end
    end
    if type(protocol) == "string" and protocol ~= "" and protocol ~= M.PROTOCOL then
        -- Принимаем и без протокола/с другим протоколом, чтобы не терять ответы старых клиентов.
    end
    if changed then M.touch() end
    return changed
end

M.onRednetEvent = M.onMessage
M.receive = M.onMessage

function M.onModemMessage(side, ch, replyCh, msg, distance)
    if type(msg) == "table" and msg.nMessageID ~= nil and msg.message ~= nil then
        local sender = msg.nSender or side
        local payload = msg.message
        local protocol = msg.sProtocol
        return M.onMessage(sender, payload, protocol)
    end
    if type(msg) == "table" then
        -- прямой табличный ответ без rednet-обёртки
        return M.onMessage(side, msg, nil)
    end
    return false
end

-- ===== Выбор миньона и команды =====

function M.selectedMinion()
    local s = M.state()
    if #s.list == 0 then return nil end
    if s.selectedId ~= nil then
        for _, rec in ipairs(s.list) do
            if tostring(rec.id) == tostring(s.selectedId) then return rec end
        end
    end
    local first = s.list[1]
    if first then s.selectedId = first.id end
    return first
end

function M.select(ref)
    local s = M.state()
    local rec = nil
    for _, r in ipairs(s.list) do
        if tostring(r.id) == tostring(ref) then rec = r; break end
    end
    if not rec then
        local idx = tonumber(ref)
        if idx and s.list[idx] then rec = s.list[idx] end
    end
    if rec then
        s.selectedId = rec.id
        s.status = ""
        M.touch()
        return true
    end
    return false
end

function M.sendCommand(cmd)
    local s = M.state()
    local m = M.selectedMinion()
    if not m then
        s.status = Design.t("minions_no_selected")
        M.touch()
        return false
    end
    cmd = tostring(cmd or "")
    if cmd == "" then return false end
    local ok = M.rednetSend(m.id, cmd)
    if ok then
        s.status = Design.format("minions_sent", cmd)
        s.lastReply = ""
    else
        s.status = Design.t("minions_send_fail")
    end
    M.touch()
    return ok
end

M.manual = M.sendCommand
M.command = M.sendCommand

-- ===== Очередь команд (Scratch-подобный редактор) =====

function M.addBlock(blockType, count)
    local s = M.state()
    if not VALID_TYPES[blockType] then return nil end
    local block = { type = blockType }
    if blockType == "repeat" then
        local n = clampInt(count == nil and s.repeatCount or count, 1, 99)
        block.count = n
        s.repeatCount = n
    end
    s.queue[#s.queue + 1] = block
    s.autoScrollQueue = true
    M.touch()
    return #s.queue
end

M.addTask = M.addBlock

function M.removeBlock(idx)
    local s = M.state()
    idx = tonumber(idx)
    if not idx or not s.queue[idx] then return false end
    table.remove(s.queue, idx)
    M.touch()
    return true
end

M.removeTask = M.removeBlock

function M.clearQueue()
    local s = M.state()
    s.queue = {}
    s.queueScroll = 0
    s.autoScrollQueue = false
    M.touch()
    return true
end

function M.moveBlock(idx, dir)
    local s = M.state()
    idx = tonumber(idx)
    dir = tonumber(dir) or 0
    if not idx or not s.queue[idx] then return false end
    local j = idx + dir
    if j < 1 or j > #s.queue then return false end
    s.queue[idx], s.queue[j] = s.queue[j], s.queue[idx]
    M.touch()
    return true
end

function M.setRepeat(idx, count)
    local s = M.state()
    local b = s.queue[tonumber(idx) or 0]
    if not b or b.type ~= "repeat" then return false end
    b.count = clampInt(count, 1, 99)
    s.repeatCount = b.count
    M.touch()
    return true
end

function M.adjustRepeat(idx, delta)
    local s = M.state()
    local b = s.queue[tonumber(idx) or 0]
    if not b or b.type ~= "repeat" then return false end
    return M.setRepeat(idx, clampInt((tonumber(b.count) or 1) + (tonumber(delta) or 0), 1, 99))
end

function M.blockLabel(block)
    if type(block) ~= "table" then return tostring(block or "") end
    local def = VALID_TYPES[block.type]
    local base = def and Design.t(def.key) or tostring(block.type or "?")
    if block.type == "repeat" then
        return base .. " x" .. tostring(clampInt(block.count or 3, 1, 99))
    end
    return base
end

function M.getQueue()
    return M.state().queue
end

-- ===== Запуск / остановка =====

function M.runQueue()
    local s = M.state()
    local m = M.selectedMinion()
    if not m then
        s.status = Design.t("minions_no_selected")
        M.touch()
        return false, "no_minion"
    end
    if #s.queue == 0 then
        s.status = Design.t("minions_queue_empty")
        M.touch()
        return false, "empty"
    end
    local program = {}
    for i, b in ipairs(s.queue) do
        if type(b) == "table" and VALID_TYPES[b.type] then
            local item = { type = b.type }
            if b.type == "repeat" then item.count = clampInt(b.count or 3, 1, 99) end
            program[#program + 1] = item
        end
    end
    if #program == 0 then
        s.status = Design.t("minions_queue_empty")
        M.touch()
        return false, "empty"
    end
    local payload = nil
    if type(textutils) == "table" and type(textutils.serialise) == "function" then
        local ok, res = pcall(textutils.serialise, program)
        if ok and type(res) == "string" then payload = res end
    end
    if not payload then
        -- простой fallback (не должен срабатывать в CC)
        local parts = {}
        for _, b in ipairs(program) do
            if b.type == "repeat" then parts[#parts + 1] = "{type=\"repeat\",count=" .. tostring(b.count) .. "}"
            else parts[#parts + 1] = "{type=\"" .. tostring(b.type) .. "\"}" end
        end
        payload = "{" .. table.concat(parts, ",") .. "}"
    end
    local ok = M.rednetSend(m.id, payload)
    if ok then
        s.status = Design.format("minions_sent", "Run")
        m.busy = true
        s.lastReply = ""
        s.lastLog = {}
    else
        s.status = Design.t("minions_send_fail")
    end
    M.touch()
    return ok, payload
end

function M.run()
    return M.runQueue()
end

function M.stop()
    local s = M.state()
    local m = M.selectedMinion()
    local ok = false
    if m then
        ok = M.rednetSend(m.id, "minion_stop")
        m.busy = false
    elseif type(rednet) == "table" and type(rednet.broadcast) == "function" then
        local okB, res = pcall(rednet.broadcast, "minion_stop", M.PROTOCOL)
        ok = okB and res ~= false
    end
    if ok then s.status = Design.format("minions_sent", "minion_stop") else s.status = Design.t("minions_send_fail") end
    M.touch()
    return ok
end

M.stopMinion = M.stop

-- ===== Пресеты: apps/minions/scripts/ =====

local function ensureDir(path)
    local cur = ""
    for part in tostring(path or ""):gmatch("[^/]+") do
        cur = (cur == "") and part or (cur .. "/" .. part)
        if type(fs) == "table" and type(fs.exists) == "function" then
            local ok, exists = pcall(fs.exists, cur)
            if not ok or not exists then pcall(fs.makeDir, cur) end
        end
    end
end

local function sanitizePresetName(name)
    name = trim(name)
    if name == "" then name = "program" end
    name = name:gsub("[/\\:*?\"<>|]", "_")
    if #name > 48 then name = name:sub(1, 48) end
    if name == "" or name == "." or name == ".." then name = "program" end
    return name
end

local function readFile(path)
    local ok, data = pcall(function()
        local f = fs.open(path, "r")
        if not f then return nil end
        local raw = f.readAll()
        f.close()
        return raw
    end)
    if ok and type(data) == "string" then return data end
    return nil
end

local function writeFile(path, text)
    local ok = pcall(function()
        local f = fs.open(path, "w")
        if not f then error("open failed") end
        local wrote = f.write(tostring(text or ""))
        f.close()
        if wrote == false then error("write failed") end
    end)
    return ok
end

function M.listPresets()
    ensureDir(M.PRESET_DIR)
    local out = {}
    local ok, items = pcall(function() return fs.list(M.PRESET_DIR) end)
    if ok and type(items) == "table" then
        for _, item in ipairs(items) do
            local name = tostring(item)
            local low = name:lower()
            if low:match("%.json$") or low:match("%.lua$") then
                local base = name:gsub("%.[Jj][Ss][Oo][Nn]$", ""):gsub("%.[Ll][Uu][Aa]$", "")
                out[#out + 1] = { name = base, file = name, path = M.PRESET_DIR .. "/" .. name }
            end
        end
    end
    table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
    return out
end

local function normalizeProgram(raw)
    local list = raw
    if type(list) == "table" and type(list.program) == "table" then list = list.program end
    if type(list) ~= "table" then return nil end
    local out = {}
    for _, b in ipairs(list) do
        if type(b) == "string" and VALID_TYPES[b] then
            local block = { type = b }
            if b == "repeat" then block.count = 3 end
            out[#out + 1] = block
        elseif type(b) == "table" then
            local t = tostring(b.type or b.cmd or b.command or ""):lower()
            if t == "repeat_n" or t == "repeatn" or t == "loop" then t = "repeat" end
            if VALID_TYPES[t] then
                local block = { type = t }
                if t == "repeat" then block.count = clampInt(b.count or b.n or b.times or b["repeat"] or 3, 1, 99) end
                out[#out + 1] = block
            end
        end
    end
    return out
end

function M.savePreset(name, program)
    local s = M.state()
    name = sanitizePresetName(name)
    local src = program or s.queue
    local prog = normalizeProgram(src) or {}
    ensureDir(M.PRESET_DIR)
    local data = { format = "AxisMinionsProgram", version = 1, name = name, program = prog }
    local text = nil
    if type(textutils) == "table" and type(textutils.serialiseJSON) == "function" then
        local ok, res = pcall(textutils.serialiseJSON, data)
        if ok and type(res) == "string" then text = res end
    end
    if not text and type(textutils) == "table" and type(textutils.serialise) == "function" then
        local ok, res = pcall(textutils.serialise, data)
        if ok and type(res) == "string" then text = res end
    end
    local path = M.PRESET_DIR .. "/" .. name .. ".json"
    local ok = text ~= nil and writeFile(path, text)
    if ok then
        s.status = Design.format("minions_saved", name)
        s.saveName = name
    else
        s.status = Design.t("minions_send_fail")
    end
    M.touch()
    return ok, path
end

function M.loadPreset(name)
    local s = M.state()
    local presets = M.listPresets()
    local target = nil
    local key = tostring(name or ""):lower()
    for _, p in ipairs(presets) do
        if p.name:lower() == key or p.file:lower() == key or (p.name .. ".json"):lower() == key
            or (p.name .. ".lua"):lower() == key then
            target = p; break
        end
    end
    if not target then
        s.status = Design.t("minions_no_presets")
        return false
    end
    local raw = readFile(target.path)
    if not raw then return false end
    local data = nil
    if type(textutils) == "table" then
        if type(textutils.unserialiseJSON) == "function" then
            local ok, res = pcall(textutils.unserialiseJSON, raw)
            if ok and type(res) == "table" then data = res end
        end
        if not data and type(textutils.unserialise) == "function" then
            local ok, res = pcall(textutils.unserialise, raw)
            if ok and type(res) == "table" then data = res end
        end
    end
    local prog = normalizeProgram(data)
    if not prog then
        s.status = Design.t("minions_no_presets")
        return false
    end
    s.queue = prog
    s.queueScroll = 0
    s.autoScrollQueue = true
    s.saveName = target.name
    s.modal = nil
    s.status = Design.format("minions_loaded", target.name)
    M.touch()
    return true
end

function M.deletePreset(name)
    local presets = M.listPresets()
    local key = tostring(name or ""):lower()
    for _, p in ipairs(presets) do
        if p.name:lower() == key or p.file:lower() == key then
            local ok = pcall(fs.delete, p.path)
            return ok
        end
    end
    return false
end

-- ===== Модальные окна / ввод =====

function M.hasModal()
    local s = M.state()
    return s.modal ~= nil
end

function M.openSaveModal()
    local s = M.state()
    s.modal = "save"
    s.saveName = s.saveName or "program"
    s.replaceSaveName = true
    M.touch()
    return true
end

function M.openLoadModal()
    local s = M.state()
    s.modal = "load"
    s.loadSel = 1
    M.touch()
    return true
end

function M.cancelModal()
    local s = M.state()
    s.modal = nil
    M.touch()
    return true
end

M.closeModal = M.cancelModal

function M.confirmSave()
    local s = M.state()
    local name = trim(s.saveName)
    if name == "" then name = "program" end
    local ok = M.savePreset(name, s.queue)
    s.modal = nil
    M.touch()
    return ok
end

function M.loadSelectedPreset()
    local s = M.state()
    local presets = M.listPresets()
    local idx = clampInt(s.loadSel or 1, 1, math.max(1, #presets))
    local p = presets[idx]
    if not p then return false end
    return M.loadPreset(p.name)
end

function M.typeText(idOrCh, maybeCh)
    local s = M.state()
    if s.modal ~= "save" then return false end
    local txt
    if maybeCh ~= nil then txt = maybeCh else txt = idOrCh end
    txt = tostring(txt or ""):gsub("[%c]", "")
    if txt == "" then return false end
    if s.replaceSaveName then
        s.saveName = ""
        s.replaceSaveName = false
    end
    s.saveName = strSub(tostring(s.saveName or "") .. txt, 1, 28)
    M.touch()
    return true
end

function M.backspace()
    local s = M.state()
    if s.modal ~= "save" then return false end
    s.replaceSaveName = false
    if type(utf8Backspace) == "function" then
        local ok, res = pcall(utf8Backspace, tostring(s.saveName or ""))
        if ok and type(res) == "string" then s.saveName = res; M.touch(); return true end
    end
    s.saveName = tostring(s.saveName or ""):sub(1, math.max(0, #tostring(s.saveName or "") - 1))
    M.touch()
    return true
end

function M.submit()
    local s = M.state()
    if s.modal == "save" then return M.confirmSave() end
    if s.modal == "load" then return M.loadSelectedPreset() end
    if s.modal then s.modal = nil; return true end
    return false
end

function M.key(id, k, held)
    if held then return false end
    local s = M.state()
    if s.modal == "save" then
        if k == keys.enter or k == keys.numPadEnter then M.confirmSave(); return true end
        if k == keys.escape then s.modal = nil; M.touch(); return true end
        return false
    elseif s.modal == "load" then
        local presets = M.listPresets()
        local count = #presets
        if k == keys.escape then s.modal = nil; M.touch(); return true end
        if k == keys.up then s.loadSel = clampInt((s.loadSel or 1) - 1, 1, math.max(1, count)); M.touch(); return true end
        if k == keys.down then s.loadSel = clampInt((s.loadSel or 1) + 1, 1, math.max(1, count)); M.touch(); return true end
        if k == keys.enter or k == keys.numPadEnter then M.loadSelectedPreset(); return true end
        return false
    end
    local m = M.selectedMinion()
    if m and M.roleOf(m) == "camera" then
        local cmd = nil
        if k == keys.w then cmd = "forward"
        elseif k == keys.s then cmd = "back"
        elseif k == keys.a then cmd = "left"
        elseif k == keys.d then cmd = "right"
        elseif k == keys.space then cmd = "up"
        elseif k == keys.leftShift or k == keys.rightShift or k == keys.c then cmd = "down"
        elseif k == keys.r then cmd = "refuel"
        end
        if cmd then
            M.sendCommand(cmd)
            return true
        end
    end
    return false
end

function M.onOpen(id)
    local s = M.state()
    s.modal = nil
    s.replaceSaveName = false
    s.lastReply = ""
    s.status = ""
    M.openModems()
    M.ping()
    M.touch()
    return true
end

-- ===== GPU интерфейс =====

local function textColorOn(bg)
    local lum = 0.299 * (bg[1] or 0) + 0.587 * (bg[2] or 0) + 0.114 * (bg[3] or 0)
    if lum > 165 then return { 24, 18, 16 } end
    return { 248, 242, 236 }
end

local function drawBtn(th, label, x, y, w, h, active, fn, fontSize)
    if w <= 0 or h <= 0 then return end
    local bg = active and th.accent or th.card
    local border = active and th.accent or th.line
    drawBox(x, y, w, h, sp(4), bg, true)
    drawBox(x, y, w, h, sp(4), border, false)
    drawCenteredLabel(clipTextToWidth(tostring(label or ""), math.max(1, w - sp(4)), fontSize or 7, "bold"),
        x + w / 2, y + math.max(sp(1), math.floor((h - sp(9)) / 2)),
        active and th.bg or th.fg, fontSize or 7, "bold")
    if fn then addZone(x, y, w, h, fn) end
end

local function drawColorBlock(th, text, x, y, w, h, bg, fn, fontSize)
    if w <= 0 or h <= 0 then return end
    drawBox(x, y, w, h, sp(3), bg, true)
    local hi = { math.min(255, bg[1] + 30), math.min(255, bg[2] + 30), math.min(255, bg[3] + 30) }
    drawBox(x + sp(1), y + sp(1), math.max(1, w - sp(2)), sp(1), sp(1), hi, true)
    local tc = textColorOn(bg)
    drawCenteredLabel(clipTextToWidth(tostring(text or ""), math.max(1, w - sp(4)), fontSize or 7, "bold"),
        x + w / 2, y + math.max(sp(1), math.floor((h - sp(8)) / 2)), tc, fontSize or 7, "bold")
    if fn then addZone(x, y, w, h, fn) end
end

local function renderManual(th, s, m, x, y, w, h)
    drawLabel(clipTextToWidth(Design.t("minions_manual") .. " · " .. tostring(m.name), w, 8, "bold"),
        x, y, th.accent, 8, "bold")
    local areaY = y + sp(13)
    local areaH = math.max(sp(24), h - sp(13))
    local gap = sp(3)
    local leftW = math.floor(w * 0.54)
    local bs = math.min(sp(30), math.max(sp(14), math.floor((areaH - gap * 2) / 3)))
    local gridW = bs * 3 + gap * 2
    local gx = x + math.max(0, math.floor((leftW - gridW) / 2))
    local gy = areaY + math.max(0, math.floor((areaH - (bs * 3 + gap * 2)) / 2))
    local function cell(col, row, label, fn, active)
        drawBtn(th, label, gx + (col - 1) * (bs + gap), gy + (row - 1) * (bs + gap), bs, bs, active, fn, 9)
    end
    cell(2, 1, "W", function() M.sendCommand("forward") end, false)
    cell(1, 2, "A", function() M.sendCommand("left") end, false)
    -- центр: индикатор дрона
    local cx0, cy0 = gx + (bs + gap), gy + (bs + gap)
    drawBox(cx0, cy0, bs, bs, sp(5), th.card, true)
    drawBox(cx0, cy0, bs, bs, sp(5), th.line, false)
    drawCenteredLabel(m.online and "ON" or "--", cx0 + bs / 2, cy0 + math.max(sp(2), math.floor((bs - sp(9)) / 2)),
        m.online and th.accent or th.muted, 7, "bold")
    cell(3, 2, "D", function() M.sendCommand("right") end, false)
    cell(2, 3, "S", function() M.sendCommand("back") end, false)

    local rx = x + leftW + sp(4)
    local rw = math.max(sp(24), x + w - rx)
    local bh = math.min(sp(21), math.max(sp(13), math.floor((areaH - gap * 2) / 3)))
    drawBtn(th, "Up", rx, areaY, rw, bh, false, function() M.sendCommand("up") end, 8)
    drawBtn(th, "Down", rx, areaY + bh + gap, rw, bh, false, function() M.sendCommand("down") end, 8)
    drawBtn(th, Design.t("minions_cmd_refuel"), rx, areaY + (bh + gap) * 2, rw, bh, false,
        function() M.sendCommand("refuel") end, 7)
    local hintY = gy + bs * 3 + gap * 2 + sp(2)
    if hintY + sp(8) <= y + h then
        drawLabel(clipTextToWidth("W/A/S/D · Space Up · Shift/C Down · R Refuel", w, 6),
            x, hintY, th.muted, 6)
    end
end

local function renderMiner(th, s, m, x, y, w, h)
    local gap = sp(4)
    local leftW = math.max(sp(70), math.floor(w * 0.42))
    local rightX = x + leftW + gap
    local rightW = math.max(sp(60), w - leftW - gap)

    -- Палитра блоков слева
    drawLabel(clipTextToWidth(Design.t("minions_palette"), leftW, 8, "bold"), x, y, th.accent, 8, "bold")
    local palY = y + sp(11)
    local palH = math.max(sp(20), h - sp(11))
    local cols, rows = 2, 6
    local pgap = sp(2)
    local bw = math.floor((leftW - pgap) / cols)
    local bh = math.max(sp(8), math.floor((palH - pgap * (rows - 1)) / rows))
    for i, def in ipairs(M.PALETTE) do
        local col = (i - 1) % cols
        local row = math.floor((i - 1) / cols)
        local bx = x + col * (bw + pgap)
        local by = palY + row * (bh + pgap)
        if by + bh <= y + h + sp(1) then
            local label = Design.t(def.key)
            if def.type == "repeat" then label = label .. " " .. tostring(s.repeatCount) end
            drawColorBlock(th, label, bx, by, bw, bh, def.color, function()
                M.addBlock(def.type)
            end, 6)
        end
    end

    -- Очередь / программа справа
    drawLabel(clipTextToWidth(Design.t("minions_program") .. " (" .. tostring(#s.queue) .. ")", rightW, 8, "bold"),
        rightX, y, th.accent, 8, "bold")
    local labels = {
        { t = Design.t("minions_run"), fn = function() M.runQueue() end, accent = true },
        { t = Design.t("minions_stop"), fn = function() M.stop() end, accent = false },
        { t = Design.t("minions_save"), fn = function() M.openSaveModal() end, accent = false },
        { t = Design.t("minions_load"), fn = function() M.openLoadModal() end, accent = false },
        { t = Design.t("minions_clear"), fn = function() M.clearQueue() end, accent = false },
    }
    local bgap = sp(2)
    local btnH = sp(15)
    local needW = 0
    for i, item in ipairs(labels) do
        local wLab = math.max(sp(18), math.min(rightW, measureLabelWidth(item.t, 6, "bold") + sp(8)))
        needW = needW + wLab + (i > 1 and bgap or 0)
    end
    local btnRows = {}
    if needW <= rightW then
        btnRows = { labels }
    else
        btnRows = { { labels[1], labels[2], labels[3] }, { labels[4], labels[5] } }
    end
    local btnTotalH = #btnRows * btnH + (#btnRows - 1) * bgap
    local btnTopY = y + h - btnTotalH
    local listY = y + sp(11)
    local listH = math.max(sp(16), btnTopY - sp(3) - listY)
    local rowH = sp(14)
    local maxRows = math.max(1, math.floor(listH / rowH))
    local maxTop = math.max(0, #s.queue - maxRows)
    if s.autoScrollQueue then
        s.queueScroll = maxTop
        s.autoScrollQueue = false
    end
    local top = clampInt(s.queueScroll or 0, 0, maxTop)
    s.queueScroll = top
    if #s.queue == 0 then
        drawBox(rightX, listY, rightW, math.min(listH, sp(20)), sp(4), th.card, true)
        drawBox(rightX, listY, rightW, math.min(listH, sp(20)), sp(4), th.line, false)
        drawLabel(clipTextToWidth(Design.t("minions_queue_empty"), rightW - sp(8), 7),
            rightX + sp(4), listY + sp(5), th.muted, 7)
    else
        for slot = 1, math.min(maxRows, #s.queue - top) do
            local idx = top + slot
            local b = s.queue[idx]
            local ry = listY + (slot - 1) * rowH
            local def = VALID_TYPES[b.type]
            local bg = th.card
            drawBox(rightX, ry, rightW, rowH - sp(1), sp(3), bg, true)
            drawBox(rightX, ry, rightW, rowH - sp(1), sp(3), (b.type == "repeat") and COLORS.lilac or th.line, false)
            local ctrlW = sp(11)
            local controls = 3
            if b.type == "repeat" then controls = 5 end
            local ctrlTotal = controls * ctrlW + (controls - 1) * sp(1)
            local labelW = math.max(sp(20), rightW - ctrlTotal - sp(8))
            drawLabel(clipTextToWidth(tostring(idx) .. ". " .. M.blockLabel(b), labelW, 7),
                rightX + sp(4), ry + sp(3), th.fg, 7)
            local bx = rightX + rightW - sp(2) - ctrlTotal
            local function mini(label, fn, active)
                drawBox(bx, ry + sp(1), ctrlW, rowH - sp(3), sp(2), active and th.accent or th.bg, true)
                drawBox(bx, ry + sp(1), ctrlW, rowH - sp(3), sp(2), active and th.accent or th.line, false)
                drawCenteredLabel(label, bx + ctrlW / 2, ry + sp(3), active and th.bg or th.fg, 6, "bold")
                addZone(bx, ry, ctrlW, rowH, fn)
                bx = bx + ctrlW + sp(1)
            end
            if b.type == "repeat" then
                mini("-", function() M.adjustRepeat(idx, -1) end)
                mini("+", function() M.adjustRepeat(idx, 1) end)
            end
            local i = idx
            mini("^", function() M.moveBlock(i, -1) end)
            mini("v", function() M.moveBlock(i, 1) end)
            mini("X", function() M.removeBlock(i) end)
        end
        if #s.queue > maxRows then
            drawLabel(tostring(top + 1) .. "-" .. tostring(math.min(#s.queue, top + maxRows)) .. "/" .. tostring(#s.queue),
                rightX + rightW - sp(28), y + sp(1), th.muted, 6)
        end
    end

    -- Кнопки управления программой (адаптивно в 1 или 2 ряда, чтобы подписи не обрезались)
    for ri, rowItems in ipairs(btnRows) do
        local rY = btnTopY + (ri - 1) * (btnH + bgap)
        local totalW = rightW - bgap * (#rowItems - 1)
        local bx = rightX
        for i, item in ipairs(rowItems) do
            local bw2 = math.floor(totalW / #rowItems)
            if i == #rowItems then bw2 = rightX + rightW - bx end
            drawBtn(th, item.t, bx, rY, bw2, btnH, item.accent, item.fn, 6)
            bx = bx + bw2 + bgap
        end
    end
end

local function renderModal(th, s, cx, cy, cw, ch)
    -- блокируем клики под модальным окном
    addZone(cx, cy, cw, ch, function() end)
    local w = math.min(cw - sp(10), sp(220))
    local h = sp(66)
    local x = cx + math.floor((cw - w) / 2)
    local y = cy + math.floor((ch - h) / 2)
    drawBox(x, y, w, h, sp(6), th.panel, true)
    drawBox(x, y, w, h, sp(6), th.accent, false)
    local bh = sp(15)
    local by = y + h - bh - sp(4)
    if s.modal == "save" then
        drawLabel(Design.t("minions_save_title"), x + sp(8), y + sp(5), th.accent, 8, "bold")
        drawLabel(Design.t("minions_name_hint"), x + sp(8), y + sp(16), th.muted, 7)
        local fx, fy, fw, fh = x + sp(8), y + sp(24), w - sp(16), sp(17)
        drawBox(fx, fy, fw, fh, sp(4), th.bg, true)
        drawBox(fx, fy, fw, fh, sp(4), th.accent, false)
        drawLabel(clipTextToWidth(tostring(s.saveName or "") .. "_", fw - sp(8), 8), fx + sp(5), fy + sp(4), th.fg, 8)
        addZone(fx, fy, fw, fh, function() end)
    else
        drawLabel(Design.t("minions_load_title"), x + sp(8), y + sp(5), th.accent, 8, "bold")
        local presets = M.listPresets()
        if #presets == 0 then
            drawLabel(Design.t("minions_no_presets"), x + sp(8), y + sp(21), th.muted, 7)
        else
            s.loadSel = clampInt(s.loadSel or 1, 1, #presets)
            local maxShow = 3
            local first = math.max(1, math.min(s.loadSel - maxShow + 1, #presets - maxShow + 1))
            for i = first, math.min(#presets, first + maxShow - 1) do
                local p = presets[i]
                local ry = y + sp(18) + (i - first) * sp(11)
                local active = (i == s.loadSel)
                if active then drawBox(x + sp(6), ry - sp(1), w - sp(12), sp(10), sp(2), th.card, true) end
                drawLabel(clipTextToWidth(tostring(p.name), w - sp(20), 7), x + sp(10), ry, active and th.accent or th.fg, 7)
                local idx = i
                addZone(x + sp(6), ry - sp(1), w - sp(12), sp(10), function()
                    s.loadSel = idx
                    M.loadSelectedPreset()
                end)
            end
        end
    end
    local bw = math.floor((w - sp(16) - sp(4)) / 2)
    drawBtn(th, Design.t("minions_cancel"), x + sp(8), by, bw, bh, false, function()
        s.modal = nil; M.touch()
    end, 7)
    if s.modal == "save" then
        drawBtn(th, Design.t("minions_save"), x + sp(8) + bw + sp(4), by, bw, bh, true, function()
            M.confirmSave()
        end, 7)
    else
        drawBtn(th, Design.t("minions_ok"), x + sp(8) + bw + sp(4), by, bw, bh, true, function()
            M.loadSelectedPreset()
        end, 7)
    end
end

function M.render(id, th, cx, cy, cw, ch)
    local s = M.state()
    local headerH = sp(20)
    -- Заголовок и Scan
    drawBox(cx, cy, cw, headerH, sp(5), th.card, true)
    drawBox(cx, cy, cw, headerH, sp(5), th.line, false)
    drawBox(cx + sp(5), cy + sp(6), sp(3), headerH - sp(12), sp(1), th.accent, true)
    drawLabel(clipTextToWidth(Design.t("minions_title"), cw - sp(62), 9, "bold"),
        cx + sp(12), cy + sp(5), th.fg, 9, "bold")
    local scanW = sp(48)
    drawBtn(th, Design.t("minions_scan"), cx + cw - sp(6) - scanW, cy + sp(3), scanW, headerH - sp(6), true,
        function() M.ping() end, 7)

    local y = cy + headerH + sp(3)
    -- Ряд миньонов
    local chipsH = sp(18)
    if #s.list == 0 then
        drawBox(cx, y, cw, chipsH, sp(4), th.bg, true)
        drawBox(cx, y, cw, chipsH, sp(4), th.line, false)
        drawLabel(clipTextToWidth(Design.t("minions_no_minions"), cw - sp(10), 7),
            cx + sp(5), y + sp(5), th.muted, 7)
    else
        local selected = M.selectedMinion()
        local selIdx = 1
        for i, rec in ipairs(s.list) do if rec == selected then selIdx = i; break end end
        local visible = math.max(1, math.min(#s.list, math.floor(cw / sp(68))))
        local first = math.max(1, math.min(selIdx - visible + 1, #s.list - visible + 1))
        local chipGap = sp(3)
        local chipW = math.floor((cw - chipGap * (visible - 1)) / visible)
        for slot = 1, math.min(visible, #s.list - first + 1) do
            local i = first + slot - 1
            local rec = s.list[i]
            local bx = cx + (slot - 1) * (chipW + chipGap)
            local isSel = (rec == selected)
            drawBox(bx, y, chipW, chipsH, sp(4), isSel and mixColor(th.card, th.accent, 0.18) or th.card, true)
            drawBox(bx, y, chipW, chipsH, sp(4), isSel and th.accent or th.line, false)
            local roleTxt = Design.t(M.roleOf(rec) == "miner" and "minions_miner" or "minions_camera")
            drawLabel(clipTextToWidth(tostring(rec.name or rec.id), chipW - sp(8), 7, "bold"),
                bx + sp(4), y + sp(2), isSel and th.fg or th.fg, 7, "bold")
            local small = roleTxt .. " F:" .. tostring(rec.fuel)
            drawLabel(clipTextToWidth(small, chipW - sp(8), 6),
                bx + sp(4), y + sp(10), isSel and th.accent or th.muted, 6)
            local ref = rec.id
            addZone(bx, y, chipW, chipsH, function() M.select(ref) end)
        end
    end
    y = y + chipsH + sp(3)

    -- Строка выбранного миньона
    local m = M.selectedMinion()
    if m then
        local roleTxt = Design.t(M.roleOf(m) == "miner" and "minions_miner" or "minions_camera")
        local info = string.format("%s %s · %s · %s: %s",
            Design.t("minions_id"), tostring(m.id), tostring(m.name), roleTxt,
            tostring(Design.t("minions_fuel")) .. " " .. tostring(m.fuel))
        drawLabel(clipTextToWidth(info, cw - sp(58), 7), cx, y, m.online and th.fg or th.muted, 7)
        local onTxt = m.online and Design.t("minions_online") or Design.t("minions_offline")
        drawLabel(onTxt, cx + cw - sp(42), y, m.online and th.accent or th.muted, 7, m.online and "bold" or nil)
    else
        drawLabel(clipTextToWidth(Design.t("minions_hint_scan"), cw, 7), cx, y, th.muted, 7)
    end
    y = y + sp(13)

    local replyH = sp(16)
    local contentH = math.max(sp(24), cy + ch - y - replyH - sp(3))
    if m then
        local role = M.roleOf(m)
        if role == "miner" then
            renderMiner(th, s, m, cx, y, cw, contentH)
        else
            renderManual(th, s, m, cx, y, cw, contentH)
        end
    else
        drawBox(cx, y, cw, contentH, sp(5), th.card, true)
        drawBox(cx, y, cw, contentH, sp(5), th.line, false)
        drawCenteredLabel(Design.t("minions_no_minions"), cx + cw / 2, y + math.floor(contentH / 2) - sp(4),
            th.muted, 8)
    end

    -- Нижняя строка: последний ответ и статус
    local by = cy + ch - replyH
    drawBox(cx, by, cw, replyH, sp(4), th.bg, true)
    drawBox(cx, by, cw, replyH, sp(4), th.line, false)
    local replyTxt = Design.t("minions_last_reply") .. ": "
        .. (tostring(s.lastReply or "") ~= "" and tostring(s.lastReply) or Design.t("minions_wait_reply"))
    if s.status and s.status ~= "" then replyTxt = replyTxt .. "  |  " .. tostring(s.status) end
    drawLabel(clipTextToWidth(replyTxt, cw - sp(8), 7), cx + sp(4), by + sp(4),
        tostring(s.lastReply or "") ~= "" and th.accent or th.muted, 7)

    if s.modal then renderModal(th, s, cx, cy, cw, ch) end
end

-- ===== Терминальный режим =====

function M.termLines(id)
    local s = M.state()
    local lines = {}
    lines[#lines + 1] = Design.t("minions_title")
    lines[#lines + 1] = Design.t(s.hasModem and "minions_modem_ok" or "minions_no_modem")
        .. " · " .. Design.t("minions_scan")
    if #s.list == 0 then
        lines[#lines + 1] = Design.t("minions_no_minions")
    else
        local sel = M.selectedMinion()
        for _, rec in ipairs(s.list) do
            local mark = (rec == sel) and ">" or " "
            lines[#lines + 1] = string.format("%s%d %s [%s] %s:%s",
                mark, tonumber(rec.id) or 0, tostring(rec.name),
                M.roleOf(rec) == "miner" and "miner" or "camera",
                tostring(Design.t("minions_fuel")), tostring(rec.fuel))
        end
    end
    local m = M.selectedMinion()
    if m then
        local reply = tostring(s.lastReply or "")
        if reply == "" then reply = Design.t("minions_wait_reply") end
        lines[#lines + 1] = Design.t("minions_last_reply") .. ": " .. reply
        if M.roleOf(m) == "miner" then
            lines[#lines + 1] = Design.t("minions_program") .. ": " .. tostring(#s.queue)
            for i = 1, math.min(#s.queue, 4) do
                lines[#lines + 1] = " " .. tostring(i) .. ". " .. M.blockLabel(s.queue[i])
            end
        else
            lines[#lines + 1] = Design.t("minions_term_hint")
        end
    end
    if s.modal then
        lines[#lines + 1] = Design.t(s.modal == "save" and "minions_save_title" or "minions_load_title")
        if s.modal == "save" then lines[#lines + 1] = tostring(s.saveName or "") .. "_" end
    end
    return lines
end

return M
