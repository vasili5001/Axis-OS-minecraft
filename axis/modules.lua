-- axis/modules.lua — единый реестр/менеджер модулей и периферий Axis OS.
-- Безопасно определяет моды/периферии через peripheral.getNames/getType/getMethods,
-- pcall(require/...), глобальные API и файлы ROM. Все вызовы чужих методов — через pcall.
-- Инфраструктурные моды сборки (CCCCC, Create: CC Better Recipes, Geckolib,
-- Kotlin for Forge, Sable, Epic Fight) отдельного кода не требуют; CCCCC учтён
-- как infra-модуль (периферии внутри контрапций видны через стандартный peripheral.find).

local M = {}

M.periphs = {}
M.signature = ""

-- ===== низкоуровневое сканирование периферии =====

function M.scan()
    local list = {}
    local ok, names = pcall(peripheral.getNames)
    if ok and type(names) == "table" then
        for _, name in ipairs(names) do
            local item = { name = tostring(name), types = {}, type = "?", methods = {}, methodList = {} }
            local r = { pcall(peripheral.getType, name) }
            if r[1] then
                for i = 2, #r do
                    local tv = r[i]
                    if type(tv) == "string" then
                        item.types[#item.types + 1] = tv
                        if item.type == "?" then item.type = tv end
                    elseif type(tv) == "table" then
                        for _, x in ipairs(tv) do
                            if type(x) == "string" then
                                item.types[#item.types + 1] = x
                                if item.type == "?" then item.type = x end
                            end
                        end
                    end
                end
            end
            local typeSet = {}
            for _, t in ipairs(item.types) do typeSet[t] = true end
            item.typeSet = typeSet
            local rm = { pcall(peripheral.getMethods, name) }
            if rm[1] and type(rm[2]) == "table" then
                for _, mn in ipairs(rm[2]) do
                    if type(mn) == "string" then
                        item.methods[mn] = true
                        item.methodList[#item.methodList + 1] = mn
                    end
                end
            end
            list[#list + 1] = item
        end
    end
    M.periphs = list
    return list
end

function M.hasType(p, t)
    return p.typeSet ~= nil and p.typeSet[t] == true
end

function M.hasTypePart(p, part)
    local needle = tostring(part):lower()
    if p.typeSet and p.typeSet[part] then return true end
    for _, t in ipairs(p.types or {}) do
        if tostring(t):lower():find(needle, 1, true) then return true end
    end
    return false
end

function M.matchItem(p, typeParts, methods)
    for _, part in ipairs(typeParts or {}) do
        if M.hasTypePart(p, part) then return true end
    end
    for _, m in ipairs(methods or {}) do
        if p.methods and p.methods[m] then return true end
    end
    return false
end

function M.item(name)
    for _, p in ipairs(M.periphs or {}) do
        if p.name == name then return p end
    end
    return nil
end

-- Безопасный вызов метода периферии: возвращает ok, result1, result2
function M.callPeriph(name, method, ...)
    local r = { pcall(peripheral.call, name, method, ...) }
    return r[1], r[2], r[3]
end

function M.fileExists(path)
    if type(fs) ~= "table" or type(fs.exists) ~= "function" then return false end
    local ok, res = pcall(fs.exists, path)
    return ok and res == true
end

function M.computerId()
    local id = 0
    if type(os) == "table" then
        if os.getComputerID then pcall(function() id = os.getComputerID() end)
        elseif os.computerID then pcall(function() id = os.computerID() end) end
    end
    return tonumber(id) or 0
end

-- ===== наборы признаков для детекта =====

M.AV_TYPES = {
    "propeller", "gyroscopic", "hot_air", "steam_vent", "gasprovider", "gas_provider",
    "altitude", "gimbal", "velocity", "nav_table", "navigation_table", "avionic", "throttle", "steering_wheel",
    "swivel_bearing", "wheel_mount", "analog_transmission", "directional_gearshift",
    "physics_assembler", "portable_engine", "rope_winch", "laser_sensor", "laser_pointer",
    "create_creativemotor", "create_rotationspeedcontroller", "create_speedometer",
    "create_stressometer", "mounted_potato_cannon",
}
M.AV_METHODS = {
    "getThrust", "getThrustVector", "getGasOutput", "getHeight", "getTiltAngle",
    "getThrustHandedness", "setTargetSpeed", "setGeneratedSpeed", "setManualTarget",
    "getGimbalAngle", "getAltitude", "getRotationSpeed", "getHeading", "getAngles",
    "getVelocity", "getVerticalSpeed",
}

M.LOG_TYPES = {
    "clipboard", "stockchecking", "stock_ticker", "packageport", "package_port",
    "redstonerequester", "redstone_requester", "factory_gauge", "chain_conveyor",
    "frogport", "postbox", "logistics",
}
M.LOG_METHODS = {
    "getCountOf", "inventorySize", "requestCraft", "getAcceptsPackages", "getNumPages",
    "isClipboardAttached", "countConnectedStockLinks", "setAddressFilter", "getItemLimit",
}

M.WM_TYPES = { "waterframes", "watermedia", "mediadisplay" }

M.AP_TYPES = {
    "chat_box", "block_reader", "geo_scanner", "inventory_manager",
    "energy_detector", "environment_detector", "nbt_storage", "colony_integrator",
    "me_bridge", "rs_bridge", "chunky", "ar_goggles", "world_bridge",
}

M.HQ_METHODS = {
    "getSpeakerCount", "speakerIsPlaying", "getStreamUrl", "isStreaming", "speakerProgress",
    "speakerQueueSize", "speakerSampleRate", "speakerPlay",
}

-- ===== реестр модулей =====

M.defs = {
    {
        id = "avionics", kind = "app", appId = "avioscan", titleKey = "mod_avionics", icon = "avionics",
        detect = function(items)
            local n = 0
            for _, p in ipairs(items) do
                if M.matchItem(p, M.AV_TYPES, M.AV_METHODS) then n = n + 1 end
            end
            if n > 0 then return true, "ok", tostring(n) .. " " .. Design.t("mod_nodes") end
            return false, "none", ""
        end,
    },
    {
        id = "aeroworks", kind = "app", appId = "aeroworks", titleKey = "mod_aeroworks", icon = "plane",
        detect = function(items)
            local n = 0
            for _, p in ipairs(items) do
                if M.matchItem(p, { "control_desk", "contraption_control", "aeroworks" }, { "getSocketCount" }) then
                    n = n + 1
                end
            end
            if n > 0 then return true, "ok", tostring(n) .. " " .. Design.t("mod_nodes") end
            return false, "none", ""
        end,
    },
    {
        id = "redlink", kind = "app", appId = "redlink", titleKey = "mod_redlink", icon = "redlink",
        detect = function(items)
            local n = 0
            for _, p in ipairs(items) do
                if M.hasTypePart(p, "redstone_link_bridge")
                    or (p.methods.getLinkSignal and (p.methods.sendLinkSignal or p.methods.getActive)) then
                    n = n + 1
                end
            end
            if n > 0 then return true, "ok", tostring(n) .. " " .. Design.t("mod_nodes") end
            return false, "none", ""
        end,
    },
    {
        id = "logistics", kind = "app", appId = "logistics", titleKey = "mod_logistics", icon = "logistics",
        detect = function(items)
            local n = 0
            for _, p in ipairs(items) do
                if M.matchItem(p, M.LOG_TYPES, M.LOG_METHODS) then n = n + 1 end
            end
            if n > 0 then return true, "ok", tostring(n) .. " " .. Design.t("mod_nodes") end
            return false, "none", ""
        end,
    },
    {
        id = "watermedia", kind = "app", appId = "watermedia", titleKey = "mod_watermedia", icon = "video",
        detect = function(items)
            local n = 0
            for _, p in ipairs(items) do
                if M.matchItem(p, M.WM_TYPES, {})
                    or (p.methods.getUrl and p.methods.setUrl
                        and (p.methods.setActive or p.methods.setPause or p.methods.play)) then
                    n = n + 1
                end
            end
            if n > 0 then return true, "ok", tostring(n) .. " " .. Design.t("mod_nodes") end
            return false, "none", ""
        end,
    },
    {
        id = "hqspeaker", kind = "module", titleKey = "mod_hqspeaker", icon = "music",
        detect = function(items)
            local hq, total = 0, 0
            for _, p in ipairs(items) do
                local isSpeaker = M.hasType(p, "speaker") or p.methods.playAudio or p.methods.playSound or p.methods.playNote
                if isSpeaker then
                    total = total + 1
                    if M.matchItem(p, {}, M.HQ_METHODS) then hq = hq + 1 end
                end
            end
            if hq > 0 then return true, "hq", tostring(hq) .. " HQ" end
            if total > 0 then return true, "fallback", tostring(total) .. " speaker" end
            return false, "none", ""
        end,
    },
    {
        id = "directgpu", kind = "module", titleKey = "mod_directgpu", icon = "desktop",
        detect = function(items)
            local found = false
            for _, p in ipairs(items) do
                if M.hasTypePart(p, "directgpu") then found = true break end
            end
            if found or rawGpu ~= nil or M.fileExists("/rom/apis/directgpu.lua") then
                return true, "directgpu", ""
            end
            return false, "terminal", ""
        end,
    },
    {
        id = "secureboot", kind = "module", titleKey = "mod_secureboot", icon = "info",
        detect = function(items)
            local hasMod = M.fileExists("/rom/pxboot/pxboot.lua") or M.fileExists("/rom/modules/main/codesign.lua")
            if not hasMod then return false, "none", "" end
            local enrolled = M.fileExists("/rom/pxboot/certs/enrolled/" .. tostring(M.computerId()))
            if enrolled then return true, "enrolled", "" end
            return true, "not_enrolled", ""
        end,
    },
    {
        id = "advancedperipherals", kind = "module", titleKey = "mod_advancedperipherals", icon = "terminal",
        detect = function(items)
            local apGlobal = rawget and rawget(_G, "advancedperipherals") or nil
            local chatBox = M.chatBoxName()
            local apPeriph = false
            for _, p in ipairs(items) do
                if M.matchItem(p, M.AP_TYPES, { "sendMessageToPlayer" }) then apPeriph = true break end
            end
            local ver = ""
            if type(apGlobal) == "table" and apGlobal.getAPVersion then
                local ok, v = pcall(apGlobal.getAPVersion)
                if ok and v ~= nil then ver = tostring(v) end
            end
            if chatBox then
                return true, "chatbox", ver ~= "" and ("AP " .. ver) or tostring(chatBox)
            end
            if apGlobal ~= nil or apPeriph then
                return true, "no_chatbox", ver ~= "" and ("AP " .. ver) or ""
            end
            return false, "none", ""
        end,
    },
    {
        id = "universalkeyboard", kind = "module", titleKey = "mod_universalkeyboard", icon = "keyboard",
        detect = function(items)
            for _, p in ipairs(items) do
                if M.hasTypePart(p, "universal_keyboard")
                    or (p.methods.isLinked and p.methods.getRange and p.methods.getState) then
                    local state = ""
                    if p.methods.getState then
                        local ok, st = M.callPeriph(p.name, "getState")
                        if ok and type(st) == "table" then
                            state = (st.linked and Design.t("kb_linked") or Design.t("kb_not_linked"))
                        end
                    end
                    return true, "ok", state
                end
            end
            return false, "none", ""
        end,
    },
    {
        id = "vista", kind = "app", appId = "vista", titleKey = "mod_vista", icon = "camera",
        detect = function(items)
            local ints = M.redstoneIntegratorItems()
            local hasRs = M.hasRedstoneApi()
            if not hasRs and #ints == 0 then return false, "none", "" end
            local out = {}
            if hasRs then out[#out + 1] = "redstone" end
            for _, p in ipairs(ints) do out[#out + 1] = tostring(p.name) end
            return true, "ok", table.concat(out, " · ")
        end,
    },
    {
        id = "ccccc", kind = "infra", titleKey = "mod_ccccc", icon = "layers",
        detect = function(items)
            return true, "ok", Design.t("mod_status_integrated")
        end,
    },
}

function M.refresh()
    local old = M.signature or ""
    local items = M.scan()
    local sig = {}
    for i, def in ipairs(M.defs) do
        local ok, avail, status, detail = pcall(def.detect, items)
        if not ok then avail, status, detail = false, "none", "" end
        def.available = avail == true
        def.status = status or (def.available and "ok" or "none")
        def.detail = detail or ""
        sig[i] = def.id .. (def.available and "+" or "-") .. tostring(def.status)
    end
    M.signature = table.concat(sig, ";")
    return M.signature ~= old
end

function M.get(id)
    for _, def in ipairs(M.defs) do
        if def.id == id then return def end
    end
    return nil
end

function M.list()
    return M.defs
end

function M.isAvailable(id)
    local def = M.get(id)
    return def ~= nil and def.available == true
end

function M.availableCount()
    local n = 0
    for _, def in ipairs(M.defs) do
        if def.available then n = n + 1 end
    end
    return n
end

function M.statusText(def)
    local map = {
        ok = "mod_status_ok", none = "mod_status_none", fallback = "mod_status_fallback",
        enrolled = "mod_status_enrolled", not_enrolled = "mod_status_not_enrolled",
        hq = "mod_status_hq", chatbox = "mod_status_chatbox", no_chatbox = "mod_status_no_chatbox",
        directgpu = "mod_status_directgpu", terminal = "mod_status_terminal",
        warn = "mod_status_warn",
    }
    local key = map[def and def.status or "none"] or "mod_status_none"
    local txt = Design.t(key)
    if def and def.detail and def.detail ~= "" then
        if def.status == "ok" or def.status == "hq" or def.status == "fallback" or def.status == "chatbox" then
            txt = txt .. " (" .. def.detail .. ")"
        end
    end
    return txt
end

-- Строки для команды !mods и панели модулей
function M.modsLines()
    local lines = {}
    for _, def in ipairs(M.defs) do
        lines[#lines + 1] = Design.t(def.titleKey) .. " - " .. M.statusText(def)
    end
    return lines
end

-- ===== Avionics =====

function M.avionicsItems()
    local out = {}
    for _, p in ipairs(M.periphs or {}) do
        if M.matchItem(p, M.AV_TYPES, M.AV_METHODS) then out[#out + 1] = p end
    end
    return out
end

function M.numberFrom(p, methods)
    for _, m in ipairs(methods) do
        if p.methods and p.methods[m] then
            local ok, v = M.callPeriph(p.name, m)
            if ok then
                if type(v) == "number" then return v, m end
                if type(v) == "table" then
                    local x, y, z = tonumber(v.x or v[1]), tonumber(v.y or v[2]), tonumber(v.z or v[3])
                    if x and y and z then return math.sqrt(x * x + y * y + z * z), m end
                    local n = tonumber(v.value or v.thrust or v.speed or v.height or v.altitude or v.angle)
                    if n then return n, m end
                end
            end
        end
    end
    return nil
end

function M.avioTelemetry()
    local t = { nodes = 0 }
    for _, p in ipairs(M.avionicsItems()) do
        t.nodes = t.nodes + 1
        if not t.altitude then t.altitude = M.numberFrom(p, { "getAltitude", "getHeight", "getY" }) end
        if not t.speed then t.speed = M.numberFrom(p, { "getVelocity", "getSpeed" }) end
        if not t.heading then t.heading = M.numberFrom(p, { "getHeading", "getYaw" }) end
        -- gimbal_sensor.getAngles() -> { pitch, roll } в градусах
        if p.methods.getAngles and not (t.pitch and t.roll) then
            local okA, ang = M.callPeriph(p.name, "getAngles")
            if okA and type(ang) == "table" then
                local pt = tonumber(ang[1] or ang.pitch or ang.x)
                local rl = tonumber(ang[2] or ang.roll or ang.z)
                if pt and not t.pitch then t.pitch = pt end
                if rl and not t.roll then t.roll = rl end
            end
        end
        if not t.pitch then t.pitch = M.numberFrom(p, { "getPitch", "getGimbalPitch" }) end
        if not t.roll then t.roll = M.numberFrom(p, { "getRoll", "getGimbalRoll" }) end
        if not t.gas then t.gas = M.numberFrom(p, { "getGasOutput", "getBalloonFilledVolume" }) end
        local th = M.numberFrom(p, { "getThrust" })
        if th then t.thrust = (t.thrust or 0) + th end
    end
    return t
end

function M.avioAdjustSpeed(delta)
    for _, p in ipairs(M.avionicsItems()) do
        local setter, getter
        if p.methods.setTargetSpeed then setter, getter = "setTargetSpeed", "getTargetSpeed"
        elseif p.methods.setGeneratedSpeed then setter, getter = "setGeneratedSpeed", "getGeneratedSpeed" end
        if setter then
            local cur = M.numberFrom(p, { getter }) or 0
            local nv = math.floor(cur + delta)
            if nv > 256 then nv = 256 elseif nv < -256 then nv = -256 end
            local ok, res = M.callPeriph(p.name, setter, nv)
            return ok and res ~= false, nv, p.name
        end
    end
    return false, nil
end

function M.avioToggleHold(heldNow)
    for _, p in ipairs(M.avionicsItems()) do
        if p.methods.clearManualTarget and p.methods.setManualTarget then
            if heldNow then
                local ok = M.callPeriph(p.name, "clearManualTarget")
                return ok, false
            end
            -- setManualTarget принимает список {x, y, z} (world-frame, ненулевой).
            -- {0, 1, 0} = мировой «верх»: удержание тяги вверх (altitude hold).
            local ok, res = M.callPeriph(p.name, "setManualTarget", { 0, 1, 0 })
            return ok and res ~= false, true
        end
    end
    return false, heldNow
end

-- ===== Aeroworks =====

function M.aeroworksItems()
    local out = {}
    for _, p in ipairs(M.periphs or {}) do
        if M.matchItem(p, { "control_desk", "contraption_control", "aeroworks" }, { "getSocketCount" }) then
            out[#out + 1] = p
        end
    end
    return out
end

-- ===== Redstone Link Bridge =====

function M.redlinkItems()
    local out = {}
    for _, p in ipairs(M.periphs or {}) do
        if M.hasTypePart(p, "redstone_link_bridge")
            or (p.methods.getLinkSignal and (p.methods.sendLinkSignal or p.methods.getActive)) then
            out[#out + 1] = p
        end
    end
    return out
end

-- ===== Logistics =====

function M.logisticsItems()
    local out = {}
    for _, p in ipairs(M.periphs or {}) do
        if M.matchItem(p, M.LOG_TYPES, M.LOG_METHODS) then out[#out + 1] = p end
    end
    return out
end

-- ===== WATERMeDIA =====

function M.watermediaItems()
    local out = {}
    for _, p in ipairs(M.periphs or {}) do
        if M.matchItem(p, M.WM_TYPES, {})
            or (p.methods.getUrl and p.methods.setUrl
                and (p.methods.setActive or p.methods.setPause or p.methods.play)) then
            out[#out + 1] = p
        end
    end
    return out
end

-- ===== ChatBox (Advanced Peripherals) =====

function M.chatBoxName()
    for _, p in ipairs(M.periphs or {}) do
        if (M.hasType(p, "chat_box") or M.hasTypePart(p, "chat_box"))
            and (p.methods.sendMessage or p.methods.sendMessageToPlayer) then
            return p.name
        end
    end
    for _, p in ipairs(M.periphs or {}) do
        if p.methods.sendMessage and p.methods.sendMessageToPlayer then return p.name end
    end
    return nil
end

function M.chatBoxSend(text)
    local name = M.chatBoxName()
    if not name then return false, "no_chatbox" end
    local ok, res = pcall(peripheral.call, name, "sendMessage", tostring(text or ""))
    if not ok then return false, tostring(res) end
    return res ~= false, res
end

function M.chatBoxSendTo(text, player)
    local name = M.chatBoxName()
    if not name then return false, "no_chatbox" end
    local ok, res = pcall(peripheral.call, name, "sendMessageToPlayer", tostring(text or ""), tostring(player or ""))
    if not ok then return false, tostring(res) end
    return res ~= false, res
end

-- ===== Модемы (Online/Offline) =====

function M.hasOnlineModem()
    for _, p in ipairs(M.periphs or {}) do
        local isModem = M.hasType(p, "modem") or M.hasTypePart(p, "modem")
        if isModem then
            local ok, w = M.callPeriph(p.name, "isWireless")
            if ok and w == true then return true, p.name end
            if M.hasTypePart(p, "ender") or M.hasTypePart(p, "wireless") then return true, p.name end
        end
    end
    return false, nil
end

-- ===== Динамики (HQ Speakers -> fallback standard speaker) =====

function M.speakerInfo()
    local bestName, bestHq, anyName = nil, false, nil
    for _, p in ipairs(M.periphs or {}) do
        local isSpeaker = M.hasType(p, "speaker") or p.methods.playAudio or p.methods.playSound or p.methods.playNote
        if isSpeaker then
            anyName = anyName or p.name
            if M.matchItem(p, {}, M.HQ_METHODS) and not bestHq then
                bestName, bestHq = p.name, true
            end
        end
    end
    if bestName then return bestName, true end
    return anyName, false
end

function M.speakerName()
    local name = M.speakerInfo()
    return name
end

function M.callSpeaker(method, ...)
    local name = M.speakerInfo()
    if not name then return false, "no_speaker" end
    local ok, res = pcall(peripheral.call, name, method, ...)
    return ok, res
end

-- ===== Universal Keyboard =====

function M.universalKeyboardName()
    for _, p in ipairs(M.periphs or {}) do
        if M.hasTypePart(p, "universal_keyboard")
            or (p.methods.isLinked and p.methods.getRange and p.methods.getState) then
            return p.name
        end
    end
    return nil
end

-- ===== Vista: Redstone API / Redstone Integrator =====

function M.hasRedstoneApi()
    return type(redstone) == "table"
        and (type(redstone.setAnalogOutput) == "function" or type(redstone.setOutput) == "function")
end

function M.redstoneIntegratorItems()
    local out = {}
    for _, p in ipairs(M.periphs or {}) do
        local lowType = tostring(p.type or ""):lower()
        local lowName = tostring(p.name or ""):lower()
        local isIntegrator = M.hasTypePart(p, "redstone_integrator")
            or M.hasTypePart(p, "redstoneintegrator")
            or lowType:find("redstone_integrator", 1, true) ~= nil
            or lowType:find("redstoneintegrator", 1, true) ~= nil
            or lowName:find("redstoneintegrator", 1, true) ~= nil
            or lowName:find("redstone_integrator", 1, true) ~= nil
            or (p.methods and p.methods.setAnalogOutput
                and (p.methods.getAnalogInput or p.methods.getInput or p.methods.setOutput))
        if isIntegrator then out[#out + 1] = p end
    end
    table.sort(out, function(a, b) return tostring(a.name) < tostring(b.name) end)
    return out
end

function M.universalKeyboardState()
    local name = M.universalKeyboardName()
    if not name then return nil end
    local p = M.item(name)
    if p and p.methods.getState then
        local ok, st = M.callPeriph(name, "getState")
        if ok and type(st) == "table" then
            return { name = name, linked = st.linked == true, channel = st.channel, inRange = true }
        end
    end
    return { name = name, linked = true, inRange = true }
end

-- ===== Secure Boot / DirectGPU =====

function M.graphicsText()
    local def = M.get("directgpu")
    return Design.t("mod_directgpu") .. ": " .. M.statusText(def or { status = "terminal" })
end

return M
