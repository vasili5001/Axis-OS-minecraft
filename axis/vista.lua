-- axis/vista.lua — Vista: лёгкий пульт каналов/камер через Redstone / Redstone Integrator.
-- Состояние и каналы сохраняются в конфиг Axis (axis/config.json + axis/config.cfg).
-- Все обращения к redstone/периферии обёрнуты в pcall; интерфейс не зависит от DirectGPU.

local V = {}

V.appId = "vista"

local VALID_SIDES = {
    back = true, left = true, right = true, top = true, bottom = true, front = true,
}
local UI_SIDES = { "back", "left", "right" }

local function clampInt(v, mn, mx)
    v = tonumber(v)
    if not v then return mn end
    v = math.floor(v)
    if v < mn then return mn end
    if v > mx then return mx end
    return v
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

local function copyTable(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, x in pairs(v) do out[k] = copyTable(x) end
    return out
end

local function normalizeSide(side)
    side = tostring(side or ""):lower()
    if VALID_SIDES[side] then return side end
    return "back"
end

local function normalizeChannel(ch, idx)
    ch = type(ch) == "table" and ch or {}
    local name = tostring(ch.name or ch.title or ch.label or "")
    name = trim(name)
    if name == "" then name = "Channel " .. tostring(idx or 1) end
    if strLen(name) > 24 then name = strSub(name, 1, 24) end
    local signal = ch.signal
    if signal == nil then signal = ch.strength end
    local sideRaw = ch.side
    local perRaw = ch.peripheral or ch.device or ch.periph or ""
    local targetRaw = ch.target
    if type(targetRaw) == "string" and targetRaw ~= "" then
        if VALID_SIDES[targetRaw:lower()] then
            sideRaw = targetRaw
            if perRaw == nil then perRaw = "" end
        elseif perRaw == nil or perRaw == "" then
            perRaw = targetRaw
        end
    end
    if (perRaw == nil or perRaw == "") and type(sideRaw) == "string" and sideRaw ~= ""
        and not VALID_SIDES[sideRaw:lower()] then
        -- Совместимость: сторона/периферия могут храниться одним полем side = "redstoneIntegrator_*"
        perRaw = sideRaw
        sideRaw = "back"
    end
    local side = normalizeSide(sideRaw)
    local peripheral = tostring(perRaw or "")
    return {
        id = tostring(ch.id or ("ch" .. tostring(idx or 1))),
        name = name,
        side = side,
        peripheral = peripheral,
        target = (peripheral ~= "" and peripheral or side),
        signal = clampInt(signal == nil and 15 or signal, 0, 15),
        on = (ch.on == true or ch.active == true or ch.enabled == true),
    }
end

local function defaultChannels()
    return {
        { id = "ch1", name = "Вход", side = "back", peripheral = "", signal = 15, on = false },
        { id = "ch2", name = "Улица", side = "left", peripheral = "", signal = 15, on = false },
        { id = "ch3", name = "Серверная", side = "right", peripheral = "", signal = 15, on = false },
    }
end

function V.defaultChannels()
    return copyTable(defaultChannels())
end

-- Нормализация сохранённого конфига Vista (для config.json/config.cfg)
function V.normalizeConfig(cfg)
    local out = { channels = {}, selected = 1 }
    local list = type(cfg) == "table" and cfg.channels or nil
    if type(list) == "table" and #list > 0 then
        for i, ch in ipairs(list) do
            if type(ch) == "table" then
                out.channels[#out.channels + 1] = normalizeChannel(ch, #out.channels + 1)
            end
        end
    end
    if #out.channels == 0 then out.channels = defaultChannels() end
    out.selected = clampInt(type(cfg) == "table" and cfg.selected or 1, 1, math.max(1, #out.channels))
    return out
end

function V.state()
    if type(state) ~= "table" then return { channels = defaultChannels(), selected = 1 } end
    if type(state.vista) ~= "table" then state.vista = {} end
    local s = state.vista
    if type(s.channels) ~= "table" or #s.channels == 0 then
        local def = V.normalizeConfig(nil)
        s.channels = def.channels
        s.selected = def.selected
    else
        for i = 1, #s.channels do
            s.channels[i] = normalizeChannel(s.channels[i], i)
        end
    end
    s.selected = clampInt(s.selected or 1, 1, math.max(1, #s.channels))
    if s.msg == nil then s.msg = "" end
    if type(s.editing) ~= "number" and s.editing ~= "new" then s.editing = nil end
    if type(s.draft) ~= "string" then s.draft = "" end
    s.editNew = s.editing == "new"
    return s
end

function V.config()
    return V.state()
end

function V.exportConfig()
    local s = V.state()
    local chans = {}
    for i, c in ipairs(s.channels) do
        chans[i] = {
            id = c.id,
            name = c.name,
            side = c.side,
            peripheral = c.peripheral or "",
            target = (c.peripheral and c.peripheral ~= "") and c.peripheral or c.side,
            signal = clampInt(c.signal, 0, 15),
            on = c.on == true,
        }
    end
    return {
        channels = chans,
        selected = clampInt(s.selected or 1, 1, math.max(1, #chans)),
    }
end

function V.persist()
    if type(saveUiConfig) == "function" then
        pcall(saveUiConfig)
        return true
    end
    if type(Functionality) == "table" and type(Functionality.writeJSON) == "function" then
        pcall(Functionality.writeJSON, "axis/config.json", { vista = V.exportConfig() })
        return true
    end
    return false
end

V.save = V.persist

function V.touch()
    if type(state) ~= "table" then return end
    if type(state.vista) ~= "table" then state.vista = {} end
    state.vista.dirty = true
    if type(markWindowDirty) == "function" then pcall(markWindowDirty, V.appId) end
end

function V.isApp(id)
    return id == V.appId
end

function V.channels()
    return V.state().channels
end

function V.selected()
    return V.state().selected
end

function V.ensureChannel(id, status)
    local idx = clampInt(id, 1, math.max(1, #V.state().channels))
    local ch = V.state().channels[idx]
    if ch then return ch, idx end
    return nil, idx
end

-- ===== Интеграторы и выбор выхода =====

function V.integratorNames()
    local out = {}
    if type(Modules) == "table" and type(Modules.redstoneIntegratorItems) == "function" then
        local ok, items = pcall(Modules.redstoneIntegratorItems)
        if ok and type(items) == "table" then
            for _, p in ipairs(items) do
                if p and p.name and tostring(p.name) ~= "" then out[#out + 1] = tostring(p.name) end
            end
        end
        return out
    end
    if type(peripheral) == "table" and type(peripheral.getNames) == "function" then
        local ok, names = pcall(peripheral.getNames)
        if ok and type(names) == "table" then
            for _, n in ipairs(names) do
                local low = tostring(n):lower()
                if low:find("redstoneintegrator", 1, true) or low:find("redstone_integrator", 1, true) then
                    out[#out + 1] = tostring(n)
                end
            end
        end
    end
    table.sort(out)
    return out
end

function V.targets()
    local out = {}
    for _, s in ipairs(UI_SIDES) do out[#out + 1] = s end
    for _, name in ipairs(V.integratorNames()) do out[#out + 1] = name end
    return out
end

function V.targetLabel(ch)
    if not ch then return "" end
    local per = tostring(ch.peripheral or "")
    local side = normalizeSide(ch.side or "back")
    if per ~= "" then return per .. " / " .. side end
    return side
end

function V.channelTargetLabel(ch)
    return V.targetLabel(ch)
end

-- ===== Вывод сигнала =====

function V.output(channel)
    if type(channel) ~= "table" then return false, "none" end
    local level = channel.on == true and clampInt(channel.signal == nil and 15 or channel.signal, 0, 15) or 0
    local sideRaw = channel.side
    local per = tostring(channel.peripheral or channel.device or channel.periph or "")
    if per == "" and type(sideRaw) == "string" and sideRaw ~= "" and not VALID_SIDES[sideRaw:lower()] then
        per = sideRaw
        sideRaw = "back"
    end
    local side = normalizeSide(sideRaw or "back")
    if per ~= "" then
        local p = (type(Modules) == "table" and type(Modules.item) == "function") and Modules.item(per) or nil
        local methods = (p and type(p.methods) == "table") and p.methods or nil
        local tryAnalog = (methods == nil) or (methods.setAnalogOutput ~= nil)
        local tryBool = (methods == nil) or (methods.setOutput ~= nil)
        local ok, res
        local function callMethod(method, a, b)
            if type(Modules) == "table" and type(Modules.callPeriph) == "function" then
                return Modules.callPeriph(per, method, a, b)
            elseif type(peripheral) == "table" and type(peripheral.call) == "function" then
                return pcall(peripheral.call, per, method, a, b)
            end
            return false, "no peripheral"
        end
        if tryAnalog then
            ok, res = callMethod("setAnalogOutput", side, level)
            if ok and res ~= false then return true, "integrator" end
        end
        if tryBool then
            ok, res = callMethod("setOutput", side, level > 0)
            if ok and res ~= false then return true, "integrator" end
        end
        if methods == nil then
            if not tryAnalog then
                ok, res = callMethod("setAnalogOutput", side, level)
                if ok and res ~= false then return true, "integrator" end
            end
            if not tryBool then
                ok, res = callMethod("setOutput", side, level > 0)
                if ok and res ~= false then return true, "integrator" end
            end
        end
        return false, "integrator"
    end
    if type(redstone) == "table" then
        local ok, res
        if type(redstone.setAnalogOutput) == "function" then
            ok, res = pcall(redstone.setAnalogOutput, side, level)
            if ok and res ~= false then return true, "redstone" end
        end
        if type(redstone.setOutput) == "function" then
            ok, res = pcall(redstone.setOutput, side, level > 0)
            if ok and res ~= false then return true, "redstone" end
        end
    end
    return false, "none"
end

V.send = V.output
V.apply = V.output
V.sendChannel = V.output

function V.applyAll()
    local s = V.state()
    local allOk = true
    for _, ch in ipairs(s.channels) do
        local ok = V.output(ch)
        if not ok then allOk = false end
    end
    return allOk
end

-- ===== Операции с каналами =====

function V.select(idx)
    local s = V.state()
    idx = clampInt(idx, 1, math.max(1, #s.channels))
    if s.selected ~= idx then
        s.selected = idx
        V.touch()
    end
    return s.selected
end

function V.toggleChannel(idx, on)
    local s = V.state()
    local ch, i = V.ensureChannel(idx)
    if not ch then return false end
    if on == nil then on = not ch.on end
    ch.on = on == true
    s.selected = i
    local ok, via = V.output(ch)
    if not ok then
        local msg = (type(Design) == "table" and Design.t("vista_output_none")) or "No redstone output"
        s.msg = msg
    else
        s.msg = ""
    end
    V.persist()
    V.touch()
    return ok, via
end

V.toggle = V.toggleChannel
V.setChannelOn = V.toggleChannel
V.setOn = V.toggleChannel

function V.toggleSelected()
    return V.toggleChannel(V.state().selected)
end

function V.setSignal(idx, value)
    local s = V.state()
    local ch, i = V.ensureChannel(idx)
    if not ch then return false end
    ch.signal = clampInt(value, 0, 15)
    s.selected = i
    local ok, via = true, ""
    if ch.on then ok, via = V.output(ch) end
    V.persist()
    V.touch()
    return ok, via
end

V.setChannelSignal = V.setSignal

function V.adjustSignal(idx, delta)
    local s = V.state()
    local ch, i = V.ensureChannel(idx)
    if not ch then return false end
    return V.setSignal(i, clampInt((tonumber(ch.signal) or 0) + (tonumber(delta) or 0), 0, 15))
end

function V.renameChannel(idx, name)
    local s = V.state()
    local ch, i = V.ensureChannel(idx)
    if not ch then return false end
    name = trim(name)
    if name == "" then return false end
    if strLen(name) > 24 then name = strSub(name, 1, 24) end
    ch.name = name
    s.selected = i
    V.persist()
    V.touch()
    return true
end

V.rename = V.renameChannel
V.setChannelName = V.renameChannel

function V.setChannelTarget(idx, target, side)
    local s = V.state()
    local ch, i = V.ensureChannel(idx)
    if not ch then return false end
    target = tostring(target or "")
    local low = target:lower()
    if VALID_SIDES[low] then
        ch.peripheral = ""
        ch.side = low
    else
        local per, parsedSide = target:match("^(.+)[/:]([%a]+)$")
        if per and VALID_SIDES[tostring(parsedSide):lower()] then
            ch.peripheral = per
            ch.side = tostring(parsedSide):lower()
        else
            local wasPeripheral = ch.peripheral ~= ""
            ch.peripheral = target
            if side and VALID_SIDES[tostring(side):lower()] then
                ch.side = tostring(side):lower()
            elseif not wasPeripheral then
                ch.side = "back"
            end
        end
    end
    ch.target = (ch.peripheral ~= "" and ch.peripheral or ch.side)
    s.selected = i
    local ok = true
    if ch.on then ok = V.output(ch) end
    V.persist()
    V.touch()
    return ok
end

V.setTarget = V.setChannelTarget
V.setChannelSide = function(idx, side)
    local s = V.state()
    local ch = V.ensureChannel(idx)
    if not ch then return false end
    side = tostring(side or "back")
    if VALID_SIDES[side:lower()] then
        ch.side = side:lower()
    else
        ch.peripheral = side
        ch.side = "back"
    end
    ch.target = (ch.peripheral ~= "" and ch.peripheral or ch.side)
    if ch.on then V.output(ch) end
    V.persist()
    V.touch()
    return true
end

function V.cycleTarget(idx, dir)
    local s = V.state()
    local ch, i = V.ensureChannel(idx)
    if not ch then return false end
    local list = V.targets()
    if ch.peripheral ~= "" then
        local found = false
        for _, t in ipairs(list) do if t == ch.peripheral then found = true break end end
        if not found then list[#list + 1] = ch.peripheral end
    end
    local current = (ch.peripheral ~= "") and ch.peripheral or normalizeSide(ch.side)
    local pos = 1
    for k, t in ipairs(list) do if t == current then pos = k break end end
    local nextPos = ((pos - 1 + (tonumber(dir) or 1)) % #list) + 1
    local target = list[nextPos]
    if VALID_SIDES[tostring(target):lower()] then
        ch.peripheral = ""
        ch.side = tostring(target):lower()
    else
        local wasPeripheral = ch.peripheral ~= ""
        ch.peripheral = target
        if not wasPeripheral then ch.side = "back" end
    end
    ch.target = (ch.peripheral ~= "" and ch.peripheral or ch.side)
    s.selected = i
    local ok = true
    if ch.on then ok = V.output(ch) end
    V.persist()
    V.touch()
    return target, ok
end

function V.nextId()
    local s = V.state()
    local used = {}
    for _, c in ipairs(s.channels) do used[tostring(c.id)] = true end
    local n = 1
    while used["ch" .. tostring(n)] do n = n + 1 end
    return "ch" .. tostring(n)
end

function V.addChannel(name, side, peripheral)
    local s = V.state()
    local ch = normalizeChannel({
        id = V.nextId(),
        name = trim(name) ~= "" and name or ((type(Design) == "table" and Design.t("vista_channel")) or "Channel"),
        side = side or "back",
        peripheral = peripheral or "",
        signal = 15,
        on = false,
    }, #s.channels + 1)
    s.channels[#s.channels + 1] = ch
    s.selected = #s.channels
    s.msg = ""
    V.persist()
    V.touch()
    return #s.channels
end

function V.removeChannel(idx)
    local s = V.state()
    local ch, i = V.ensureChannel(idx)
    if not ch then return false end
    if ch.on then
        local oldOn = ch.on
        ch.on = false
        V.output(ch)
        ch.on = oldOn
    end
    table.remove(s.channels, i)
    if #s.channels == 0 then
        s.channels = defaultChannels()
    end
    s.selected = clampInt(s.selected, 1, math.max(1, #s.channels))
    V.persist()
    V.touch()
    return true
end

-- ===== Переименование / добавление через текстовый ввод =====

function V.isEditing()
    local s = V.state()
    return s.editing ~= nil
end

function V.beginRename(idx)
    local s = V.state()
    local ch, i = V.ensureChannel(idx)
    if not ch then return false end
    s.selected = i
    s.editing = i
    s.editNew = false
    s.draft = tostring(ch.name or "")
    s.replaceDraft = true
    s.msg = ""
    V.touch()
    return true
end

function V.beginAdd()
    local s = V.state()
    s.editing = "new"
    s.editNew = true
    s.draft = (type(Design) == "table" and Design.t("vista_new_channel")) or "New channel"
    s.replaceDraft = true
    s.msg = ""
    V.touch()
    return true
end

function V.cancelEdit()
    local s = V.state()
    s.editing = nil
    s.editNew = false
    s.draft = ""
    s.replaceDraft = false
    s.msg = ""
    V.touch()
    return true
end

function V.commitEdit()
    local s = V.state()
    if s.editing == nil then return false end
    local draft = trim(s.draft)
    local editing = s.editing
    if editing == "new" then
        if draft == "" then draft = (type(Design) == "table" and Design.t("vista_channel")) or "Channel" end
        s.editing = nil
        s.editNew = false
        s.draft = ""
        s.replaceDraft = false
        local idx = V.addChannel(draft)
        s.selected = idx
        return true
    end
    if draft == "" then
        s.msg = (type(Design) == "table" and Design.t("vista_name_empty")) or "Name cannot be empty"
        V.touch()
        return false
    end
    s.editing = nil
    s.editNew = false
    s.draft = ""
    s.replaceDraft = false
    V.renameChannel(editing, draft)
    return true
end

V.submit = function(id)
    local s = V.state()
    if s.editing ~= nil then return V.commitEdit() end
    if #s.channels > 0 then return V.toggleSelected() end
    return false
end

function V.typeText(idOrCh, maybeCh)
    local s = V.state()
    if s.editing == nil then return false end
    local txt
    if maybeCh ~= nil then txt = maybeCh else txt = idOrCh end
    txt = tostring(txt or ""):gsub("[%c]", "")
    if txt == "" then return false end
    if s.replaceDraft then
        s.draft = ""
        s.replaceDraft = false
    end
    local room = 24 - strLen(s.draft)
    if room <= 0 then return true end
    local clean = strSub(txt, 1, room)
    s.draft = tostring(s.draft or "") .. clean
    V.touch()
    return true
end

function V.backspace(id)
    local s = V.state()
    if s.editing == nil then return false end
    local draft = tostring(s.draft or "")
    if draft == "" then return true end
    s.replaceDraft = false
    if type(utf8Backspace) == "function" then
        local ok, res = pcall(utf8Backspace, draft)
        if ok and type(res) == "string" then
            s.draft = res
            V.touch()
            return true
        end
    end
    s.draft = draft:sub(1, math.max(0, #draft - 1))
    V.touch()
    return true
end

function V.onOpen(id)
    local s = V.state()
    s.editing = nil
    s.editNew = false
    s.draft = ""
    s.replaceDraft = false
    s.msg = ""
    s.dirty = false
    -- Восстанавливаем включённые каналы на железе (выключенные не трогаем без нужды)
    for _, ch in ipairs(s.channels) do
        if ch.on then pcall(V.output, ch) end
    end
    V.touch()
    return true
end

-- ===== Клавиатура =====

function V.key(id, k, held)
    if held then return false end
    local s = V.state()
    if s.editing ~= nil then
        if k == keys.enter or k == keys.numPadEnter then
            V.commitEdit()
            return true
        elseif k == keys.backspace then
            V.backspace()
            return true
        elseif k == keys.escape then
            V.cancelEdit()
            return true
        end
        return false
    end
    local n = #s.channels
    if k == keys.up then
        V.select(math.max(1, s.selected - 1))
        return true
    elseif k == keys.down then
        V.select(math.min(math.max(1, n), s.selected + 1))
        return true
    elseif k == keys.left then
        V.adjustSignal(s.selected, -1)
        return true
    elseif k == keys.right then
        V.adjustSignal(s.selected, 1)
        return true
    elseif k == keys.minus or k == keys.numPadSubtract then
        V.adjustSignal(s.selected, -1)
        return true
    elseif k == keys.equals or k == keys.numPadAdd then
        V.adjustSignal(s.selected, 1)
        return true
    elseif k == keys.space or k == keys.enter or k == keys.numPadEnter then
        V.toggleSelected()
        return true
    elseif k == keys.t then
        V.cycleTarget(s.selected, 1)
        return true
    elseif k == keys.r then
        V.beginRename(s.selected)
        return true
    elseif k == keys.n then
        V.beginAdd()
        return true
    end
    return false
end

function V.tick()
    local s = V.state()
    if s.dirty then
        s.dirty = false
        return true
    end
    return false
end

-- ===== GPU интерфейс (Axis 1, минималистичный, акцент темы #ff5000) =====

local function drawButton(th, label, x, y, w, h, active, fn, fontSize)
    local bg = active and th.accent or th.card
    local border = active and th.accent or th.line
    drawBox(x, y, w, h, sp(4), bg, true)
    drawBox(x, y, w, h, sp(4), border, false)
    drawCenteredLabel(clipTextToWidth(tostring(label or ""), math.max(1, w - sp(4)), fontSize or 7, "bold"),
        x + w / 2, y + math.max(sp(1), math.floor((h - sp(9)) / 2)),
        active and th.bg or th.fg, fontSize or 7, "bold")
    if fn then addZone(x, y, w, h, fn) end
end

local function drawEditModal(th, s, cx, cy, cw, ch)
    local w = math.min(cw - sp(10), sp(238))
    local h = sp(68)
    if w < sp(100) then w = math.max(sp(80), cw - sp(4)) end
    local x = cx + math.floor((cw - w) / 2)
    local y = cy + math.floor((ch - h) / 2)
    -- Блокируем клики по карточкам под модальным окном
    addZone(cx, cy, cw, ch, function() end)
    drawBox(x, y, w, h, sp(6), th.panel, true)
    drawBox(x, y, w, h, sp(6), th.accent, false)
    local isNew = s.editing == "new"
    local title = Design.t(isNew and "vista_new_title" or "vista_edit_channel")
    drawLabel(clipTextToWidth(title, w - sp(16), 8, "bold"), x + sp(8), y + sp(5), th.accent, 8, "bold")
    drawLabel(clipTextToWidth(Design.t("vista_name_hint"), w - sp(16), 7), x + sp(8), y + sp(15), th.muted, 7)
    local fx, fy, fw, fh = x + sp(8), y + sp(24), w - sp(16), sp(17)
    drawBox(fx, fy, fw, fh, sp(4), th.bg, true)
    drawBox(fx, fy, fw, fh, sp(4), th.accent, false)
    local draft = tostring(s.draft or "")
    drawLabel(clipTextToWidth(draft .. "_", fw - sp(8), 8), fx + sp(5), fy + sp(4), th.fg, 8)
    addZone(fx, fy, fw, fh, function() end)
    local bw = math.floor((w - sp(16) - sp(4)) / 2)
    local by = y + h - sp(19)
    drawButton(th, Design.t("vista_cancel"), x + sp(8), by, bw, sp(15), false, function()
        V.cancelEdit()
    end)
    drawButton(th, Design.t("vista_save"), x + sp(8) + bw + sp(4), by, bw, sp(15), true, function()
        V.commitEdit()
    end)
end

function V.render(id, th, cx, cy, cw, ch)
    local s = V.state()
    local channels = s.channels
    local headerH = sp(22)
    local footerH = sp(20)

    -- Заголовок
    drawBox(cx, cy, cw, headerH, sp(5), th.card, true)
    drawBox(cx, cy, cw, headerH, sp(5), th.line, false)
    drawBox(cx + sp(5), cy + sp(6), sp(3), headerH - sp(12), sp(1), th.accent, true)
    drawLabel(clipTextToWidth(Design.t("vista_title"), cw - sp(64), 9, "bold"),
        cx + sp(12), cy + sp(5), th.fg, 9, "bold")
    local countTxt = string.format(Design.t("vista_count_fmt"), #channels)
    drawLabel(clipTextToWidth(countTxt, sp(56), 7), cx + cw - sp(7) - math.min(sp(56), measureLabelWidth(countTxt, 7)),
        cy + sp(7), th.muted, 7)

    local listY = cy + headerH + sp(3)
    local listH = math.max(sp(20), ch - headerH - footerH - sp(4))
    local gap = sp(4)
    local rowH = sp(45)
    if rowH + gap > listH then rowH = math.max(sp(28), listH - gap) end
    local rowsFit = math.max(1, math.floor((listH + gap) / (rowH + gap)))
    local top = 0
    if #channels > rowsFit then
        top = clampInt(s.selected - rowsFit, 0, #channels - rowsFit)
        if s.selected <= top then top = s.selected - 1 end
        top = clampInt(top, 0, math.max(0, #channels - rowsFit))
    end

    if #channels == 0 then
        drawBox(cx, listY, cw, rowH, sp(5), th.card, true)
        drawBox(cx, listY, cw, rowH, sp(5), th.line, false)
        drawCenteredLabel(Design.t("vista_no_channels"), cx + cw / 2, listY + sp(18), th.muted, 8)
    end

    for slot = 1, math.min(rowsFit, #channels - top) do
        local idx = top + slot
        local c = channels[idx]
        local rowY = listY + (slot - 1) * (rowH + gap)
        local selected = (idx == s.selected)
        local on = c.on == true
        local bg = th.card
        local border = on and th.accent or (selected and th.accent or th.line)
        drawBox(cx, rowY, cw, rowH, sp(5), bg, true)
        drawBox(cx, rowY, cw, rowH, sp(5), border, false)
        if on then
            drawBox(cx + sp(3), rowY + sp(6), sp(2), rowH - sp(12), sp(1), th.accent, true)
        end
        addZone(cx, rowY, cw, rowH, function() V.select(idx) end)

        -- Верхняя строка: имя, Rename, ON/OFF
        local nameX = cx + sp(9)
        local nameW = math.max(sp(30), cw - sp(9) - sp(82))
        local nameTxt = c.name
        if s.editing == idx then nameTxt = (s.draft or "") .. "_" end
        drawLabel(clipTextToWidth(nameTxt, nameW, 9, "bold"), nameX, rowY + sp(4),
            selected and th.fg or th.fg, 9, "bold")
        local renameW = sp(34)
        local onW = sp(38)
        local renameX = cx + cw - sp(6) - onW - sp(4) - renameW
        local topH = sp(15)
        drawButton(th, Design.t("vista_rename"), renameX, rowY + sp(4), renameW, topH, false, function()
            V.beginRename(idx)
        end, 7)
        drawButton(th, Design.t(on and "vista_on" or "vista_off"),
            cx + cw - sp(6) - onW, rowY + sp(4), onW, topH, on, function()
                V.toggleChannel(idx, not on)
            end, 7)

        -- Нижняя строка: выход, -, уровень, +, ползунок
        local row2Y = rowY + sp(24)
        local btnH = sp(15)
        local targetW = math.max(sp(42), math.min(sp(88), math.floor(cw * 0.25)))
        local targetX = cx + sp(9)
        local targetTxt = V.targetLabel(c)
        drawBox(targetX, row2Y, targetW, btnH, sp(3), th.bg, true)
        drawBox(targetX, row2Y, targetW, btnH, sp(3), th.line, false)
        drawLabel(clipTextToWidth("<> " .. targetTxt, targetW - sp(6), 7),
            targetX + sp(3), row2Y + sp(3), th.accent, 7, "bold")
        addZone(targetX, row2Y, targetW, btnH, function()
            V.cycleTarget(idx, 1)
        end)

        local minusX = targetX + targetW + sp(4)
        local stepW = sp(15)
        drawButton(th, "-", minusX, row2Y, stepW, btnH, false, function()
            V.adjustSignal(idx, -1)
        end, 9)
        local valX = minusX + stepW + sp(2)
        local valW = sp(38)
        local lvlTxt = string.format("%d/15", clampInt(c.signal, 0, 15))
        drawLabel(clipTextToWidth(lvlTxt, valW, 8, "bold"), valX + math.floor((valW - measureLabelWidth(lvlTxt, 8, "bold")) / 2),
            row2Y + sp(4), on and th.accent or th.fg, 8, "bold")
        local plusX = valX + valW
        drawButton(th, "+", plusX, row2Y, stepW, btnH, false, function()
            V.adjustSignal(idx, 1)
        end, 9)

        local sliderX = plusX + stepW + sp(5)
        local sliderW = math.max(sp(16), cx + cw - sp(9) - sliderX)
        local sliderY = row2Y + sp(5)
        local sliderH = sp(5)
        drawBox(sliderX, sliderY, sliderW, sliderH, math.floor(sliderH / 2), th.bg, true)
        drawBox(sliderX, sliderY, sliderW, sliderH, math.floor(sliderH / 2), th.line, false)
        local frac = clampInt(c.signal, 0, 15) / 15
        local fillW = math.floor((sliderW - sp(2)) * frac + 0.5)
        if fillW > 0 then
            drawBox(sliderX + sp(1), sliderY + sp(1), fillW, math.max(1, sliderH - sp(2)),
                math.floor(math.max(1, sliderH - sp(2)) / 2), th.accent, true)
        end
        local knobD = sp(9)
        local knobX = sliderX + math.floor((sliderW - knobD) * frac + 0.5)
        drawBox(knobX, row2Y + math.floor((btnH - knobD) / 2), knobD, knobD,
            math.floor(knobD / 2), th.fg, true)
        addZone(sliderX - sp(3), row2Y - sp(2), sliderW + sp(6), btnH + sp(4), function(clickX)
            local rel = (tonumber(clickX) or sliderX) - sliderX
            local v = clampInt(math.floor(rel / math.max(1, sliderW - 1) * 15 + 0.5), 0, 15)
            V.setSignal(idx, v)
        end)
    end

    -- Нижняя строка: добавить канал и статус выхода
    local fy = cy + ch - sp(16)
    drawButton(th, Design.t("vista_add"), cx, fy, sp(68), sp(16), false, function()
        V.beginAdd()
    end, 7)
    local outTxt
    local ints = V.integratorNames()
    if #ints > 0 then
        outTxt = Design.t("vista_output_integrator") .. ": " .. ints[1]
    elseif type(redstone) == "table" and type(redstone.setAnalogOutput) == "function" then
        outTxt = Design.t("vista_output_redstone")
    else
        outTxt = Design.t("vista_output_none")
    end
    if s.msg and s.msg ~= "" then outTxt = tostring(s.msg) end
    local outW = math.max(sp(30), cw - sp(74))
    drawLabel(clipTextToWidth(outTxt, outW, 7),
        cx + cw - math.min(outW, measureLabelWidth(outTxt, 7)), fy + sp(4), th.muted, 7)

    if s.editing ~= nil then
        drawEditModal(th, s, cx, cy, cw, ch)
    end
end

-- ===== Терминальный режим (Pocket / без DirectGPU) =====

function V.termLines(id)
    local s = V.state()
    local lines = {}
    lines[#lines + 1] = Design.t("vista_title")
    for i, c in ipairs(s.channels) do
        local mark = (i == s.selected) and ">" or " "
        lines[#lines + 1] = string.format("%s%d %s %s %d/15 %s",
            mark, i, tostring(c.name), c.on and "ON" or "OFF",
            clampInt(c.signal, 0, 15), V.targetLabel(c))
    end
    if #s.channels == 0 then lines[#lines + 1] = Design.t("vista_no_channels") end
    if s.editing ~= nil then
        local title = Design.t(s.editing == "new" and "vista_new_title" or "vista_edit_channel")
        lines[#lines + 1] = title .. ": " .. tostring(s.draft or "") .. "_"
    end
    lines[#lines + 1] = Design.t("vista_term_hint")
    return lines
end

V.saveConfig = V.persist
V.loadConfig = function(cfg)
    if type(cfg) == "table" then
        state.vista = V.normalizeConfig(cfg)
        V.touch()
    end
    return V.state()
end
V.channel = function(idx) return (V.ensureChannel(idx)) end
V.applyChannel = function(idx)
    local ch = V.ensureChannel(idx)
    if not ch then return false, "none" end
    return V.output(ch)
end
V.getChannels = V.channels
V.setName = V.renameChannel
V.setLevel = V.setSignal

return V
