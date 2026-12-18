-- Axis 1 — Universal OS Shell for CC:DirectGPU & Pocket Computer
-- Модульная версия: axis/design.lua (дизайн), axis/graphics.lua (графика),
-- axis/tactility.lua (ввод), axis/functionality.lua (функционал), axis/communication.lua (связь)

-- Загрузка модулей из папки axis/ (loadfile работает и в CraftOS, и в тестовом эмуляторе).
-- Важно: в CraftOS top-level глобалы startup.lua живут в окружении программы, а не в _G,
-- поэтому дочернему чанку нужно явно передать то же окружение (_ENV), иначе Tactility,
-- Design, Modules и др. внутри модулей окажутся nil.
function loadAxisModule(name)
    local path = "axis/" .. name .. ".lua"
    local env = _ENV or _G
    local okLoad, fn = pcall(loadfile, path, "t", env)
    if (not okLoad or not fn) and setfenv then
        okLoad, fn = pcall(loadfile, path)
        if okLoad and fn then pcall(setfenv, fn, env) end
    end
    if not okLoad or not fn then return nil end
    local ok, mod = pcall(fn)
    if ok and type(mod) == "table" then return mod end
    return nil
end

-- 0. Базовая конфигурация /axis/config.cfg читается в самом начале (до boot screen)
Config = assert(loadAxisModule("config"), "Missing axis/config.lua")
Boot   = assert(loadAxisModule("boot"),   "Missing axis/boot.lua")
-- Redstone Persistence: загрузка и мгновенное восстановление выходов редстоуна в самом
-- начале загрузки (до тяжёлой инициализации приложений, без задержки сплеша).
RedstoneState = loadAxisModule("core/redstone_state")
redstoneBootSettings = nil
if type(RedstoneState) == "table" then
    pcall(function() RedstoneState.installHooks() end)
    local okRsRestore, rsSettings = pcall(function() return RedstoneState.restore() end)
    if okRsRestore and type(rsSettings) == "table" then redstoneBootSettings = rsSettings end
    pcall(function() RedstoneState.installPowerHooks(os) end)
end
-- Безопасный ASCII-вывод для termBackend/Pocket: кириллица -> транслит, Unicode -> ASCII.
-- GPU-режим выводит настоящую кириллицу через свой шрифт и этот хелпер не использует.
TermText = loadAxisModule("core/term_text")
function termSafe(s)
    if type(TermText) == "table" and type(TermText.safe) == "function" then
        return TermText.safe(tostring(s or ""))
    end
    return tostring(s or "")
end
TextInput = assert(loadAxisModule("ui/textinput"), "Missing axis/ui/textinput.lua")
bootCfg, bootCfgExisted = Config.load()

Tactility = assert(loadAxisModule("tactility"), "Missing axis/tactility.lua")
Graphics  = assert(loadAxisModule("graphics"), "Missing axis/graphics.lua")
Design    = assert(loadAxisModule("design"), "Missing axis/design.lua")
Font      = assert(loadAxisModule("font"), "Missing axis/font.lua")
Modules   = assert(loadAxisModule("modules"), "Missing axis/modules.lua")
KeyLayouts = assert(loadAxisModule("keylayouts"), "Missing axis/keylayouts.lua")
ExtApps   = assert(loadAxisModule("extapps"), "Missing axis/extapps.lua")
Vista     = assert(loadAxisModule("vista"), "Missing axis/vista.lua")
Minions   = assert(loadAxisModule("minions"), "Missing axis/minions.lua")
MediaPlayer = assert(loadAxisModule("mediaplayer"), "Missing axis/mediaplayer.lua")
PixelPlayer = assert(loadAxisModule("playerapp"), "Missing axis/playerapp.lua")
Backends = assert(loadAxisModule("backends"), "Missing axis/backends.lua")
Inputs = assert(loadAxisModule("input"), "Missing axis/input.lua")
Icons = assert(loadAxisModule("icons"), "Missing axis/icons.lua")
PrintService = assert(loadAxisModule("printservice"), "Missing axis/printservice.lua")
AudioApp = assert(loadAxisModule("audioapp"), "Missing axis/audioapp.lua")
Asksis = loadAxisModule("apps/asksis")
RunWin = assert(loadAxisModule("runwin"), "Missing axis/runwin.lua")
ChessCore = loadAxisModule("chess_core")
ChessEngine = loadAxisModule("chess_engine")
ChessPGN = loadAxisModule("chess_pgn")
Chess = loadAxisModule("chess")
Axion = loadAxisModule("axion")

function doPrintPhotoCraft(opts)
    if type(PrintService) ~= "table" then return false, "Print service unavailable" end
    local pr = PrintService.findPrinter()
    if not pr then
        local msg = (type(Design) == "table" and type(Design.t) == "function" and Design.t("print_no_printer")) or "No printer found"
        return false, msg
    end
    local ok, res = PrintService.printPhotoCraft(opts or {})
    if ok then
        local msg = (type(Design) == "table" and type(Design.t) == "function" and Design.t("print_sent")) or "Sent to printer"
        return true, msg
    end
    return false, tostring(res or "Print failed")
end

utf8Chars, utf8Len, utf8Sub, utf8Backspace =
    Tactility.utf8Chars, Tactility.utf8Len, Tactility.utf8Sub, Tactility.utf8Backspace

-- Регистронезависимая свёртка текста (Cyrillic-совместимая, через транслит)
function foldText(s)
    return Tactility.translit(tostring(s or "")):lower()
end

-- Язык интерфейса: из axis/config.cfg, axis/locale.json, настроек CraftOS или системной локали
Design.setLanguage(Design.detectLanguage())
if bootCfgExisted and type(bootCfg) == "table" then
    local bl = string.lower(tostring(bootCfg.language or "EN"))
    if bl == "en" or bl == "ru" then Design.setLanguage(bl) end
end

-- Инициализация backend-слоя: GPU / Term (native term + внешние monitor)
rawGpu = nil
if type(peripheral) == "table" and type(peripheral.find) == "function" then
    pcall(function() rawGpu = peripheral.find("directgpu") end)
end
gpu = nil
isTermBridge = false
backendMode = "term"
disp = nil
blocksW, blocksH, W, H = 3, 2, 492, 328

function isGpuPeripheralType(typ)
    if type(typ) ~= "string" then return false end
    local low = typ:lower()
    if low:find("monitor", 1, true) then return false end
    if low == "gpu" or low == "directgpu" or low == "display" then return true end
    if low:find("directgpu", 1, true) or low:find("gpu", 1, true) then return true end
    if low:find("display", 1, true) then return true end
    return false
end

function gpuHardwarePresent()
    local canProbe = false
    if type(peripheral) == "table" then
        if type(peripheral.find) == "function" then
            canProbe = true
            for _, kind in ipairs({ "directgpu", "gpu", "display" }) do
                local ok, obj = pcall(peripheral.find, kind)
                if ok and obj ~= nil then return true end
            end
        end
        if type(peripheral.getNames) == "function" then
            canProbe = true
            local okN, names = pcall(peripheral.getNames)
            if okN and type(names) == "table" then
                for _, name in ipairs(names) do
                    local typ, has = nil, false
                    pcall(function()
                        if type(peripheral.getType) == "function" then typ = peripheral.getType(name) end
                        if type(peripheral.hasType) == "function" then
                            for _, kind in ipairs({ "directgpu", "gpu", "display" }) do
                                local okH, h = pcall(peripheral.hasType, name, kind)
                                if okH and h == true then has = true; break end
                            end
                        end
                    end)
                    if has or isGpuPeripheralType(typ) then return true end
                end
            end
        end
    end
    if canProbe then return false end
    return rawGpu ~= nil
end

function readBootGpuPreference()
    local pref = nil
    local okE, exists = pcall(function() return fs.exists("axis/config.json") end)
    if okE and exists then
        local okF, f = pcall(fs.open, "axis/config.json", "r")
        if okF and f then
            local okR, raw = pcall(f.readAll)
            pcall(function() f.close() end)
            if okR and type(raw) == "string" and raw ~= "" then
                local okJ, data = pcall(function() return textutils.unserialiseJSON(raw) end)
                if okJ and type(data) == "table" and type(data.gpuEnabled) == "boolean" then pref = data.gpuEnabled end
            end
        end
    end
    if bootCfgExisted and type(bootCfg) == "table" and type(bootCfg.gpuEnabled) == "boolean" then
        pref = bootCfg.gpuEnabled
    end
    if pref == nil then pref = true end
    return pref
end

function createTermGpuBridge()
    isTermBridge = true
    local tsafe = (type(termSafe) == "function") and termSafe or function(s) return tostring(s or "") end
    local CELL_W, CELL_H = 6, 9
    local tw, thTerm = term.getSize()
    blocksW = math.max(1, math.floor(tw / 17))
    blocksH = math.max(1, math.floor(thTerm / 11))
    W = tw * CELL_W
    H = thTerm * CELL_H

    local palSlots = {
        { id = colors.black,     hex = "f", rgb = {11, 10, 12} },
        { id = colors.gray,      hex = "7", rgb = {25, 20, 22} },
        { id = colors.lightGray, hex = "8", rgb = {33, 25, 26} },
        { id = colors.brown,     hex = "c", rgb = {67, 50, 46} },
        { id = colors.cyan,      hex = "9", rgb = {180, 166, 162} },
        { id = colors.white,     hex = "0", rgb = {246, 241, 238} },
        { id = colors.orange,    hex = "1", rgb = {255, 107, 50} },
        { id = colors.purple,    hex = "a", rgb = {188, 156, 255} },
        { id = colors.lime,      hex = "5", rgb = {101, 225, 186} },
        { id = colors.red,       hex = "e", rgb = {239, 68, 68} },
        { id = colors.blue,      hex = "b", rgb = {59, 130, 246} },
        { id = colors.yellow,    hex = "4", rgb = {245, 158, 11} },
        { id = colors.green,     hex = "d", rgb = {16, 185, 129} },
        { id = colors.magenta,   hex = "2", rgb = {168, 85, 247} },
        { id = colors.lightBlue, hex = "3", rgb = {211, 216, 221} },
        { id = colors.pink,      hex = "6", rgb = {245, 238, 230} },
    }

    local function syncPalette()
        if term.isColor and term.isColor() and term.setPaletteColor then
            for _, p in ipairs(palSlots) do
                pcall(term.setPaletteColor, p.id, p.rgb[1] / 255, p.rgb[2] / 255, p.rgb[3] / 255)
            end
        end
    end
    syncPalette()

    local function nearestHex(r, g, b)
        local bestHex, bestDist = "0", math.huge
        for _, p in ipairs(palSlots) do
            local dr = r - p.rgb[1]
            local dg = g - p.rgb[2]
            local db = b - p.rgb[3]
            local d = dr * dr + dg * dg + db * db
            if d < bestDist then
                bestDist = d
                bestHex = p.hex
            end
        end
        return bestHex
    end

    local bufCh, bufFg, bufBg = {}, {}, {}
    local function resetBuf(bgHex)
        tw, thTerm = term.getSize()
        W = tw * CELL_W
        H = thTerm * CELL_H
        for y = 1, thTerm do
            bufCh[y] = {}
            bufFg[y] = {}
            bufBg[y] = {}
            for x = 1, tw do
                bufCh[y][x] = " "
                bufFg[y][x] = "0"
                bufBg[y][x] = bgHex or "f"
            end
        end
    end
    resetBuf("f")

    local evQueue = {}
    local bridge = {}

    -- Терминальный мост выводит UTF-8 (включая кириллицу) без транслитерации:
    -- CraftOS 1.9 умеет отображать кириллицу, а сообщения чата должны приходить
    -- на Pocket Computer в том же виде, что и на основном мониторе.
    local function termChar(ch)
        if ch == nil or ch == "" then return " " end
        local b = ch:byte(1)
        if b and b < 32 then return " " end
        return ch
    end

    function bridge.setThemePalette(th)
        palSlots[1].rgb = th.bg
        palSlots[2].rgb = th.panel
        palSlots[3].rgb = th.card
        palSlots[4].rgb = th.line
        palSlots[5].rgb = th.muted
        palSlots[6].rgb = th.fg
        palSlots[7].rgb = th.accent
        syncPalette()
    end

    function bridge.pushTermEvent(ev, p1, p2, p3)
        if ev == "mouse_click" or ev == "mouse_up" or ev == "mouse_drag" or ev == "monitor_touch" then
            -- mouse_click/mouse_up/mouse_drag: (button, x, y); monitor_touch: (side, x, y)
            local tx, ty = p2, p3
            local mapped = (ev == "monitor_touch") and "mouse_click" or ev
            local button = 1
            if ev == "mouse_click" or ev == "mouse_drag" or ev == "mouse_up" then
                button = (type(p1) == "number") and p1 or 1
            end
            local vx = math.floor((tx - 0.5) * CELL_W)
            local vy = math.floor((ty - 0.5) * CELL_H)
            evQueue[#evQueue + 1] = { mapped, vx, vy, button }
            if ev == "monitor_touch" then
                evQueue[#evQueue + 1] = { "mouse_up", vx, vy, 1 }
            end
        elseif ev == "mouse_scroll" then
            local vx = math.floor(((p2 or 1) - 0.5) * CELL_W)
            local vy = math.floor(((p3 or 1) - 0.5) * CELL_H)
            evQueue[#evQueue + 1] = { "mouse_scroll", p1, vx, vy }
        end
    end

    function bridge.clearAllDisplays() end
    function bridge.autoDetectAndCreateDisplay() return "term_display" end
    function bridge.getDisplayInfo()
        tw, thTerm = term.getSize()
        W = tw * CELL_W
        H = thTerm * CELL_H
        return { width = blocksW, height = blocksH, pixelWidth = W, pixelHeight = H }
    end
    function bridge.getAvailableFonts() return { "TermFont" } end
    function bridge.enableMouseEvents() end
    function bridge.enableDeltaMode() end

    function bridge.clear(_, r, g, b)
        resetBuf(nearestHex(r, g, b))
    end

    function bridge.fillRect(_, x, y, w, h, r, g, b)
        local hex = nearestHex(r, g, b)
        local x1 = math.max(1, math.floor(x / CELL_W) + 1)
        local y1 = math.max(1, math.floor(y / CELL_H) + 1)
        local x2 = math.min(tw, math.floor((x + w - 1) / CELL_W) + 1)
        local y2 = math.min(thTerm, math.floor((y + h - 1) / CELL_H) + 1)
        for ty = y1, y2 do
            for tx = x1, x2 do
                bufCh[ty][tx] = " "
                bufBg[ty][tx] = hex
            end
        end
    end

    function bridge.drawRoundedRect(_, x, y, w, h, _, r, g, b, filled)
        if filled then
            bridge.fillRect(nil, x, y, w, h, r, g, b)
            return
        end
        local hex = nearestHex(r, g, b)
        local x1 = math.max(1, math.floor(x / CELL_W) + 1)
        local y1 = math.max(1, math.floor(y / CELL_H) + 1)
        local x2 = math.min(tw, math.floor((x + w - 1) / CELL_W) + 1)
        local y2 = math.min(thTerm, math.floor((y + h - 1) / CELL_H) + 1)
        for tx = x1, x2 do
            if bufCh[y1][tx] == " " then bufCh[y1][tx] = "-"; bufFg[y1][tx] = hex end
            if bufCh[y2][tx] == " " then bufCh[y2][tx] = "-"; bufFg[y2][tx] = hex end
        end
        for ty = y1, y2 do
            if bufCh[ty][x1] == " " then bufCh[ty][x1] = "|"; bufFg[ty][x1] = hex end
            if bufCh[ty][x2] == " " then bufCh[ty][x2] = "|"; bufFg[ty][x2] = hex end
        end
    end

    function bridge.drawLine(_, x1, y1, x2, y2, r, g, b)
        local hex = nearestHex(r, g, b)
        local steps = math.max(1, math.max(math.abs(x2 - x1), math.abs(y2 - y1)) / 3)
        local ch = math.abs(x2 - x1) >= math.abs(y2 - y1) and "-" or "|"
        for i = 0, steps do
            local t = i / steps
            local vx = x1 + (x2 - x1) * t
            local vy = y1 + (y2 - y1) * t
            local tx = math.floor(vx / CELL_W) + 1
            local ty = math.floor(vy / CELL_H) + 1
            if tx >= 1 and tx <= tw and ty >= 1 and ty <= thTerm and bufCh[ty][tx] == " " then
                bufCh[ty][tx] = ch
                bufFg[ty][tx] = hex
            end
        end
    end

    function bridge.drawCircle(_, cx, cy, rad, r, g, b, filled)
        local hex = nearestHex(r, g, b)
        local tx = math.floor(cx / CELL_W) + 1
        local ty = math.floor(cy / CELL_H) + 1
        if tx >= 1 and tx <= tw and ty >= 1 and ty <= thTerm then
            if filled then
                bufBg[ty][tx] = hex
            elseif bufCh[ty][tx] == " " then
                bufCh[ty][tx] = "o"
                bufFg[ty][tx] = hex
            end
        end
    end

    function bridge.drawText(_, txt, x, y, r, g, b)
        local hex = nearestHex(r, g, b)
        local tx = math.floor(x / CELL_W + 0.5) + 1
        local ty = math.floor(y / CELL_H + 0.5) + 1
        if ty < 1 or ty > thTerm then return end
        local chars = utf8Chars(tsafe(txt))
        for idx, ch in ipairs(chars) do
            local col = tx + idx - 1
            if col >= 1 and col <= tw then
                bufCh[ty][col] = termChar(ch)
                bufFg[ty][col] = hex
            end
        end
    end

    function bridge.measureText(_, txt)
        return utf8Len(txt) * CELL_W
    end

    -- Прямой доступ к ячейкам терминала для аккуратного текстового UI
    function bridge.termReset()
        resetBuf("f")
    end

    function bridge.termSize()
        tw, thTerm = term.getSize()
        return tw, thTerm
    end

    function bridge.termFill(x, y, w, h, bg)
        for ty = math.max(1, y), math.min(thTerm, y + h - 1) do
            for tx = math.max(1, x), math.min(tw, x + w - 1) do
                bufCh[ty][tx] = " "
                bufFg[ty][tx] = "0"
                bufBg[ty][tx] = bg or "f"
            end
        end
    end

    function bridge.termSet(x, y, ch, fg, bg)
        if x >= 1 and x <= tw and y >= 1 and y <= thTerm then
            local safe = tsafe(ch)
            local c = safe:sub(1, 1)
            if c == "" then c = " " end
            bufCh[y][x] = termChar(c)
            if fg then bufFg[y][x] = fg end
            if bg then bufBg[y][x] = bg end
        end
    end

    function bridge.termWrite(x, y, text, fg, bg)
        if y < 1 or y > thTerm then return end
        local chars = utf8Chars(tsafe(text))
        for i, ch in ipairs(chars) do
            local tx = x + i - 1
            if tx >= 1 and tx <= tw then
                bufCh[y][tx] = termChar(ch)
                if fg then bufFg[y][tx] = fg end
                if bg then bufBg[y][tx] = bg end
            end
        end
    end

    function bridge.updateDisplay()
        for y = 1, thTerm do
            term.setCursorPos(1, y)
            local rowText = tsafe(table.concat(bufCh[y]))
            if term.blit then
                pcall(term.blit, rowText, table.concat(bufFg[y]), table.concat(bufBg[y]))
            else
                term.write(rowText)
            end
        end
    end

    function bridge.hasEvents()
        return #evQueue > 0
    end

    function bridge.pollEvent()
        if #evQueue == 0 then return nil end
        local e = table.remove(evQueue, 1)
        return e[1], e[2], e[3], e[4]
    end

    function bridge.getWeather() return "Clear" end
    function bridge.getBiomeAt() return "Overworld" end

    return bridge
end

-- ===== GPU-прокси: перевод глобальных координат в локальные и viewport-клиппинг =====
-- Все примитивы идут через gpu.*, поэтому подменяем gpu на прокси и на время
-- рендера конкретного экрана задаём смещение (origin) и границы кадрового буфера.
GPUView = {
    raw = nil,
    active = false,
    ox = 0, oy = 0,
    clipX1 = 0, clipY1 = 0, clipX2 = 0, clipY2 = 0,
}
GpuProxy = {}
GpuRaw = nil

local function gpuClipSegment(x1, y1, x2, y2, minX, minY, maxX, maxY)
    local dx, dy = x2 - x1, y2 - y1
    local t0, t1 = 0, 1
    local function edge(p, q)
        if p == 0 then return q >= 0 end
        local r = q / p
        if p < 0 then
            if r > t1 then return false end
            if r > t0 then t0 = r end
        else
            if r < t0 then return false end
            if r < t1 then t1 = r end
        end
        return true
    end
    if not edge(-dx, x1 - minX) then return nil end
    if not edge(dx, maxX - x1) then return nil end
    if not edge(-dy, y1 - minY) then return nil end
    if not edge(dy, maxY - y1) then return nil end
    return x1 + t0 * dx, y1 + t0 * dy, x1 + t1 * dx, y1 + t1 * dy
end

local function gpuLocalLine(raw, side, lx1, ly1, lx2, ly2, r, g, b)
    if not raw or type(raw.drawLine) ~= "function" then return end
    local a, b2, c, d = gpuClipSegment(lx1, ly1, lx2, ly2,
        GPUView.clipX1, GPUView.clipY1, GPUView.clipX2, GPUView.clipY2)
    if not a then return end
    return raw.drawLine(side, a, b2, c, d, r, g, b)
end

function GpuProxy.clear(...)
    local raw = GPUView.raw
    if raw and type(raw.clear) == "function" then return raw.clear(...) end
end
function GpuProxy.updateDisplay(...)
    local raw = GPUView.raw
    if raw and type(raw.updateDisplay) == "function" then return raw.updateDisplay(...) end
end
function GpuProxy.fillRect(side, x, y, w, h, r, g, b)
    local raw = GPUView.raw
    if not raw or type(raw.fillRect) ~= "function" then return end
    if not GPUView.active then return raw.fillRect(side, x, y, w, h, r, g, b) end
    local lx, ly = x - GPUView.ox, y - GPUView.oy
    local x1 = math.max(lx, GPUView.clipX1)
    local y1 = math.max(ly, GPUView.clipY1)
    local x2 = math.min(lx + w, GPUView.clipX2)
    local y2 = math.min(ly + h, GPUView.clipY2)
    if x2 <= x1 or y2 <= y1 then return end
    if x1 == lx and y1 == ly and x2 == lx + w and y2 == ly + h then
        return raw.fillRect(side, lx, ly, w, h, r, g, b)
    end
    return raw.fillRect(side, x1, y1, x2 - x1, y2 - y1, r, g, b)
end
function GpuProxy.drawRoundedRect(side, x, y, w, h, rad, r, g, b, filled)
    local raw = GPUView.raw
    if not raw or type(raw.drawRoundedRect) ~= "function" then return end
    if not GPUView.active then return raw.drawRoundedRect(side, x, y, w, h, rad, r, g, b, filled) end
    local lx, ly = x - GPUView.ox, y - GPUView.oy
    local x1 = math.max(lx, GPUView.clipX1)
    local y1 = math.max(ly, GPUView.clipY1)
    local x2 = math.min(lx + w, GPUView.clipX2)
    local y2 = math.min(ly + h, GPUView.clipY2)
    if x2 <= x1 or y2 <= y1 then return end
    if x1 == lx and y1 == ly and x2 == lx + w and y2 == ly + h then
        return raw.drawRoundedRect(side, lx, ly, w, h, rad, r, g, b, filled)
    end
    if filled then
        local nw, nh = x2 - x1, y2 - y1
        local nrad = math.min(tonumber(rad) or 0, math.floor(math.min(nw, nh) / 2))
        return raw.drawRoundedRect(side, x1, y1, nw, nh, nrad, r, g, b, true)
    end
    gpuLocalLine(raw, side, lx, ly, lx + w, ly, r, g, b)
    gpuLocalLine(raw, side, lx, ly + h, lx + w, ly + h, r, g, b)
    gpuLocalLine(raw, side, lx, ly, lx, ly + h, r, g, b)
    gpuLocalLine(raw, side, lx + w, ly, lx + w, ly + h, r, g, b)
end
function GpuProxy.drawLine(side, x1, y1, x2, y2, r, g, b)
    local raw = GPUView.raw
    if not raw or type(raw.drawLine) ~= "function" then return end
    if not GPUView.active then return raw.drawLine(side, x1, y1, x2, y2, r, g, b) end
    return gpuLocalLine(raw, side, x1 - GPUView.ox, y1 - GPUView.oy, x2 - GPUView.ox, y2 - GPUView.oy, r, g, b)
end
function GpuProxy.drawText(side, txt, x, y, r, g, b, font, size, style)
    local raw = GPUView.raw
    if not raw or type(raw.drawText) ~= "function" then return end
    if not GPUView.active then return raw.drawText(side, txt, x, y, r, g, b, font, size, style) end
    local lx, ly = x - GPUView.ox, y - GPUView.oy
    if lx >= GPUView.clipX2 or ly >= GPUView.clipY2 then return true end
    local fh = tonumber(size) or 10
    if ly + fh < GPUView.clipY1 then return true end
    if lx < GPUView.clipX1 and type(raw.measureText) == "function" then
        local okM, measured = pcall(raw.measureText, txt, font, size, style)
        local mw = nil
        if okM then
            if type(measured) == "number" then mw = measured
            elseif type(measured) == "table" then mw = tonumber(measured.width) end
        end
        if mw and lx + mw <= GPUView.clipX1 then return true end
    end
    return raw.drawText(side, txt, lx, ly, r, g, b, font, size, style)
end
local function gpuCircleAllowed(lx, ly, rx, ry)
    local x1, y1 = lx - rx, ly - ry
    local x2, y2 = lx + rx, ly + ry
    return x2 > GPUView.clipX1 and x1 < GPUView.clipX2 and y2 > GPUView.clipY1 and y1 < GPUView.clipY2
end
function GpuProxy.drawCircle(side, cx, cy, rad, r, g, b, filled)
    local raw = GPUView.raw
    if not raw or type(raw.drawCircle) ~= "function" then return end
    if not GPUView.active then return raw.drawCircle(side, cx, cy, rad, r, g, b, filled) end
    local lx, ly = cx - GPUView.ox, cy - GPUView.oy
    local rr = math.max(0, tonumber(rad) or 0) + 1
    if not gpuCircleAllowed(lx, ly, rr, rr) then return end
    return raw.drawCircle(side, lx, ly, rad, r, g, b, filled)
end
function GpuProxy.fillEllipse(side, cx, cy, rx, ry, r, g, b)
    local raw = GPUView.raw
    if not raw or type(raw.fillEllipse) ~= "function" then return end
    if not GPUView.active then return raw.fillEllipse(side, cx, cy, rx, ry, r, g, b) end
    local lx, ly = cx - GPUView.ox, cy - GPUView.oy
    local rx1, ry1 = math.abs(tonumber(rx) or 0) + 1, math.abs(tonumber(ry) or 0) + 1
    if not gpuCircleAllowed(lx, ly, rx1, ry1) then return end
    return raw.fillEllipse(side, lx, ly, rx, ry, r, g, b)
end
function GpuProxy.drawEllipse(side, cx, cy, rx, ry, r, g, b, filled)
    local raw = GPUView.raw
    if not raw or type(raw.drawEllipse) ~= "function" then return end
    if not GPUView.active then return raw.drawEllipse(side, cx, cy, rx, ry, r, g, b, filled) end
    local lx, ly = cx - GPUView.ox, cy - GPUView.oy
    local rx1, ry1 = math.abs(tonumber(rx) or 0) + 1, math.abs(tonumber(ry) or 0) + 1
    if not gpuCircleAllowed(lx, ly, rx1, ry1) then return end
    return raw.drawEllipse(side, lx, ly, rx, ry, r, g, b, filled)
end
function GpuProxy.drawPolygon(side, pts, r, g, b)
    local raw = GPUView.raw
    if not raw or type(raw.drawPolygon) ~= "function" then return end
    if not GPUView.active then return raw.drawPolygon(side, pts, r, g, b) end
    if type(pts) ~= "table" or #pts == 0 then return end
    local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
    local shifted = {}
    for i, p in ipairs(pts) do
        if type(p) == "table" then
            local lx, ly = (tonumber(p[1]) or 0) - GPUView.ox, (tonumber(p[2]) or 0) - GPUView.oy
            shifted[i] = { lx, ly }
            if lx < minX then minX = lx end
            if ly < minY then minY = ly end
            if lx > maxX then maxX = lx end
            if ly > maxY then maxY = ly end
        else shifted[i] = p end
    end
    if maxX <= GPUView.clipX1 or minX >= GPUView.clipX2 or maxY <= GPUView.clipY1 or minY >= GPUView.clipY2 then return end
    return raw.drawPolygon(side, shifted, r, g, b)
end
function GpuProxy.measureText(...)
    local raw = GPUView.raw
    if raw and type(raw.measureText) == "function" then return raw.measureText(...) end
end
function GpuProxy.loadJPEGRegionBytes(side, data, x, y, w, h)
    local raw = GPUView.raw
    if not raw or type(raw.loadJPEGRegionBytes) ~= "function" then return end
    if not GPUView.active then return raw.loadJPEGRegionBytes(side, data, x, y, w, h) end
    local lx, ly = (tonumber(x) or 0) - GPUView.ox, (tonumber(y) or 0) - GPUView.oy
    local rw, rh = tonumber(w) or 0, tonumber(h) or 0
    if lx >= GPUView.clipX2 or ly >= GPUView.clipY2 or lx + rw <= GPUView.clipX1 or ly + rh <= GPUView.clipY1 then return false end
    return raw.loadJPEGRegionBytes(side, data, lx, ly, w, h)
end
function GpuProxy.loadJPEGFullscreen(...)
    local raw = GPUView.raw
    if raw and type(raw.loadJPEGFullscreen) == "function" then return raw.loadJPEGFullscreen(...) end
end
function GpuProxy.loadPNGFullscreen(...)
    local raw = GPUView.raw
    if raw and type(raw.loadPNGFullscreen) == "function" then return raw.loadPNGFullscreen(...) end
end

do
    local counted = { "fillRect", "drawRoundedRect", "drawLine", "drawText", "drawCircle", "fillEllipse", "drawEllipse", "drawPolygon" }
    for _, name in ipairs(counted) do
        local orig = GpuProxy[name]
        if type(orig) == "function" then
            GpuProxy[name] = function(...)
                _frameDrawCalls = (_frameDrawCalls or 0) + 1
                return orig(...)
            end
        end
    end
end

displayMode = "term"

TermBackend = Backends.newTerm()
InputAdapter = Inputs.new()
TermBackend:refreshTargets()
function onPointerEvent(eventType, screenId, x, y, button)
    return InputAdapter:onPointerEvent(eventType, screenId, x, y, button)
end
GpuRaw = nil
GPUView.raw = nil
GPUView.active = false
DisabledGpu = setmetatable({}, {
    __index = function()
        return function() error("GPU backend is disabled", 2) end
    end,
})

function activateGpuBackendHardware()
    if rawGpu == nil then return false end
    local ok = pcall(function()
        rawGpu.clearAllDisplays()
        local candidate = rawGpu.autoDetectAndCreateDisplay()
        if candidate == nil then error("no display") end
        local info = rawGpu.getDisplayInfo(candidate)
        if type(info) ~= "table" then error("no display info") end
        local bw = info.width or info.w or 3
        local bh = info.height or info.h or 2
        local w = info.pixelWidth or info.resX or info.pxWidth or (bw * 164)
        local h = info.pixelHeight or info.resY or info.pxHeight or (bh * 164)
        if type(w) ~= "number" or type(h) ~= "number" or w < 32 or h < 32 then error("bad display size") end
        blocksW, blocksH, W, H = bw, bh, w, h
        gpu = rawGpu
        disp = candidate
        displayMode = "gpu"
    end)
    if not ok then gpu = nil; disp = nil; return false end
    GpuRaw = rawGpu
    GPUView.raw = GpuRaw
    GPUView.active = false
    GpuProxy.__raw = GpuRaw
    gpu = setmetatable({}, {
        __index = function(_, k)
            local fn = GpuProxy[k]
            if fn ~= nil then return fn end
            local r = GPUView.raw or GpuRaw
            if r then return r[k] end
            return nil
        end,
        __newindex = function(_, k, v)
            local r = GPUView.raw or GpuRaw
            if r then r[k] = v end
        end,
    })
    pcall(gpu.enableMouseEvents, disp, true)
    pcall(gpu.enableDeltaMode, disp, true)
    return true
end

function initTermGeometry()
    local surfaces = TermBackend:refreshTargets()
    local s = TermBackend.active or surfaces[1]
    if not s then return end
    TermBackend:setActive(s)
    blocksW = math.max(1, math.floor(s.tw / 17))
    blocksH = math.max(1, math.floor(s.th / 11))
    W, H = s.tw * 6, s.th * 9
end

-- Выбор backend при старте: Pocket всегда term; иначе GPU только если найден и включён в конфиге
local initialGpuPref = readBootGpuPreference()
local initialGpuHw = gpuHardwarePresent()
local gpuInitOk = false
if initialGpuHw and initialGpuPref and pocket == nil then
    gpuInitOk = activateGpuBackendHardware()
end
if gpuInitOk then
    isTermBridge = false
    backendMode = "gpu"
    displayMode = "gpu"
else
    isTermBridge = true
    backendMode = "term"
    displayMode = "term"
    gpu = DisabledGpu
    disp = nil
    GpuRaw = nil
    GPUView.raw = nil
    GPUView.active = false
    initTermGeometry()
end

isPocket = (pocket ~= nil) or isTermBridge or (W <= 280) or (H <= 220)

-- Точное определение Pocket Computer: глобал pocket, маленький терминал (<35 колонок)
-- или маленький экран DirectGPU. На Pocket экранная клавиатура не нужна (ввод с ПК).
pocketDevice = (pocket ~= nil)
if not pocketDevice and isTermBridge then
    local okPS, twP = pcall(term.getSize)
    if okPS and tonumber(twP) and tonumber(twP) < 35 then pocketDevice = true end
end
if not pocketDevice and not isTermBridge then
    pocketDevice = (W <= 280) or (H <= 220)
end

function canUseScreenKeyboard()
    return not pocketDevice
end

function setKbOpen(open)
    if not canUseScreenKeyboard() then
        state.kbOpen = false
        return false
    end
    state.kbOpen = open == true
    return state.kbOpen
end

function toggleKb()
    if not canUseScreenKeyboard() then
        state.kbOpen = false
        return false
    end
    state.kbOpen = not state.kbOpen
    return state.kbOpen
end

-- 1. Загрузка конфигурации axis/axis-release.json и моста чата (безопасно: ошибки не роняют ОС)
releaseInfo = { name = "Axis", version = 1, release = "Первое обновление" }
do
    local f = fs.exists("axis/axis-release.json") and fs.open("axis/axis-release.json", "r") or nil
    if f then
        local ok, parsed = pcall(function()
            local raw = f.readAll()
            f.close()
            return textutils.unserialiseJSON(raw)
        end)
        if ok and type(parsed) == "table" then releaseInfo = parsed end
    end
end

bridgeConfig = {
    worldUrl = "",
    gameUrl  = "",
    room     = "axis-main"
}
do
    local f = fs.exists("axis/chat_bridge.json") and fs.open("axis/chat_bridge.json", "r") or nil
    if f then
        local ok, parsed = pcall(function()
            local raw = f.readAll()
            f.close()
            return textutils.unserialiseJSON(raw)
        end)
        if ok and type(parsed) == "table" then
            bridgeConfig.worldUrl = parsed.worldUrl or bridgeConfig.worldUrl
            bridgeConfig.gameUrl  = parsed.gameUrl or bridgeConfig.gameUrl
            bridgeConfig.room     = parsed.room or bridgeConfig.room
        end
    end
end

-- 2. Настройка шрифтов и масштаба
-- Выбираем шрифт с поддержкой кириллицы (Arial/Segoe UI/...), иначе DirectGPU
-- молча пропускает русские буквы. Если подходящего шрифта нет — включим транслитерацию.
fonts = {}
pcall(function() fonts = gpu.getAvailableFonts() or {} end)
activeFont, fontHasCyrillic = Graphics.pickFont(fonts)

pcall(gpu.enableMouseEvents, disp, true)
pcall(gpu.enableDeltaMode, disp, true)

-- 2.1 Boot Screen: толстый шестиугольный загрузчик (гексагон) в цвете темы из /axis/config.cfg.
-- Фон, тусклый шестиугольный трек и логотип </> рисуются один раз; на каждом кадре
-- обновляется только контур. Движение — по os.epoch("utc") от bootStartMs:
-- pStart = ((now - bootStartMs) / HEX_PERIOD_MS) % 1 (обход 6 граней ~1.4 с по часовой
-- стрелке, яркая полоса 0.28 периметра). В ожидании — таймеры 0.05с (без sleep());
-- между шагами инициализации вызывается tickBootSpinner(); после выхода из сплеша
-- оставшийся таймер спиннера отменяется.
bootThemeRGB = { 255, 80, 0 }
local BOOT_SPLASH = { active = false, deferred = {}, timerId = nil }
do
    local br, bg, bb = Config.hexToRgb(bootCfg and bootCfg.theme or "#FF5000")
    if type(br) == "number" and type(bg) == "number" and type(bb) == "number" then
        bootThemeRGB = { br, bg, bb }
    end
end
function bootEpochMs()
    local ok, v = pcall(function() return os.epoch("utc") end)
    if ok and type(v) == "number" then return v end
    return math.floor((type(os.clock) == "function" and os.clock() or 0) * 1000)
end
BOOT_SPLASH.startMs = bootEpochMs()
BOOT_SPLASH.minShowMs = (type(Boot) == "table" and tonumber(Boot.MIN_SHOW_MS)) or 1250
BOOT_SPLASH.harness = (type(TEST) == "table")
BOOT_SPLASH.opts = {
    isTermBridge = isTermBridge,
    gpu = gpu, disp = disp, W = W, H = H,
    themeRGB = bootThemeRGB,
    logo = Graphics.LOGO,
    font = activeFont,
    bootStartMs = BOOT_SPLASH.startMs,
}
BOOT_SPLASH.active = true
function tickBootSpinner()
    if not BOOT_SPLASH.active then return false end
    if type(Boot) ~= "table" or type(Boot.tick) ~= "function" then return false end
    return Boot.tick(bootEpochMs())
end
function bootFlushDeferred()
    local d = BOOT_SPLASH.deferred
    BOOT_SPLASH.deferred = {}
    for i = 1, #d do
        local ev = d[i]
        pcall(os.queueEvent, ev[1], ev[2], ev[3], ev[4], ev[5], ev[6])
    end
end
function stopBootTimer()
    if BOOT_SPLASH.timerId ~= nil then
        pcall(os.cancelTimer, BOOT_SPLASH.timerId)
        BOOT_SPLASH.timerId = nil
    end
end
-- Неблокирующее ожидание конца сплеша (таймеры по 0.05с, без sleep()): шестиугольник
-- движется, введённые события откладываются и возвращаются в очередь после загрузки.
function bootFinishWait()
    if not BOOT_SPLASH.active then return end
    local animate = not (BOOT_SPLASH.harness and TEST.bootAnimate ~= true)
    if animate and type(Boot) == "table" and type(Boot.isActive) == "function" and Boot.isActive() then
        local deadline = BOOT_SPLASH.startMs + BOOT_SPLASH.minShowMs
        local guard, aborted = 0, false
        while not aborted and bootEpochMs() < deadline do
            if BOOT_SPLASH.harness and guard >= 40 then break end
            guard = guard + 1
            local tid = os.startTimer(0.05)
            BOOT_SPLASH.timerId = tid
            local got = false
            while not got and not aborted do
                local r = { pcall(os.pullEvent) }
                if not r[1] then
                    aborted = true
                    stopBootTimer()
                    break
                end
                local evName = r[2]
                if evName == "timer" and r[3] == tid then
                    BOOT_SPLASH.timerId = nil
                    got = true
                elseif evName == "terminate" or evName == "shutdown" then
                    BOOT_SPLASH.deferred[#BOOT_SPLASH.deferred + 1] = { evName, r[3], r[4], r[5], r[6] }
                    aborted = true
                    stopBootTimer()
                    break
                elseif evName == "timer" then
                    BOOT_SPLASH.deferred[#BOOT_SPLASH.deferred + 1] = { "timer", r[3] }
                else
                    BOOT_SPLASH.deferred[#BOOT_SPLASH.deferred + 1] = { evName, r[3], r[4], r[5], r[6] }
                end
            end
            pcall(tickBootSpinner)
        end
    end
    stopBootTimer()
    BOOT_SPLASH.active = false
    if type(Boot) == "table" and type(Boot.finish) == "function" then pcall(Boot.finish) end
    bootFlushDeferred()
end
pcall(function() Boot.begin(BOOT_SPLASH.opts) end)


scale = isPocket
    and math.max(0.32, math.min(W / 492, H / 328))
    or  math.max(0.60, math.min(W / 492, H / 328))

function sp(px)
    if isTermBridge then
        return math.max(1, math.floor(px * 0.34 + 0.5))
    end
    return math.max(1, math.floor(px * scale))
end
function clamp(val, mn, mx) return math.max(mn, math.min(mx, val)) end

-- Масштаб глобального рабочего стола (единый для всех GPU-экранов, чтобы окна и
-- иконки, пересекающие границу мониторов, имели одинаковую геометрию на обоих).
function globalUiScale()
    if type(Screens) == "table" and tonumber(Screens.uiScale) and Screens.uiScale > 0 then
        return Screens.uiScale
    end
    return tonumber(scale) or 1
end
function gsp(px)
    return math.max(1, math.floor(px * globalUiScale()))
end

pcall(tickBootSpinner)
-- 3. Палитры и звуковые пресеты (палитры берём из модуля дизайна)
accents = Design.accents
bgPresets = Design.bgPresets

synthPresets = {
    { name = "Emerald (Bit)", kind = "note",  id = "bit" },
    { name = "Emerald XP",    kind = "sound", id = "entity.experience_orb.pickup" },
    { name = "Amethyst",      kind = "sound", id = "block.amethyst_block.chime" },
    { name = "Bell",          kind = "note",  id = "bell" },
    { name = "Chime",         kind = "note",  id = "chime" },
    { name = "Pling",         kind = "note",  id = "pling" },
    { name = "Harp",          kind = "note",  id = "harp" },
}

rsSides = { "front", "back", "left", "right", "top", "bottom" }

PC_W, PC_H = 32, 20
function createEmptyGrid()
    local g = {}
    for y = 1, PC_H do
        g[y] = {}
        for x = 1, PC_W do g[y][x] = 0 end
    end
    return g
end

-- Устройство-ID: кастомное имя (метка компьютера), иначе Axis-Pocket-<id> на Pocket
-- и Axis-<id> на обычном компьютере.
function getDeviceId()
    local label = nil
    if type(os.getComputerLabel) == "function" then
        local ok, v = pcall(os.getComputerLabel)
        if ok then label = v end
    end
    if label ~= nil and tostring(label) ~= "" then return tostring(label) end
    local cid = tostring(os.getComputerID())
    if pocket ~= nil then return "Axis-Pocket-" .. cid end
    return "Axis-" .. cid
end

deviceName = getDeviceId()

state = {
    light = false,
    accentIdx = 1,
    bgIdx = 1,
    grid = not isTermBridge,
    showDate = true,
    use24h = true,
    showBatteryPct = true,
    showTrash = false,
    snapToGrid = true,
    gpuEnabled = true,         -- визуальный GPU-режим (пользовательский переключатель)
    gpuAvailable = nil,        -- есть ли подключённый GPU (определяется при старте/событиях)
    gpuForcedOff = false,
    renderIdleSec = 0,         -- таймер бездействия: 0=Никогда, 120, 300
    lastUserActivity = 0,
    renderSleepDetector = false,
    renderSleepIdle = false,
    renderSleepRemote = false,
    playerDetectorCheckAt = 0,
    playerDetectorPresent = false,
    playersNearby = false,
    playerVolume = 80,
    playerLoop = false,
    playerApp = nil,
    audioVolume = 80,
    audioLoop = false,
    audioApp = nil,
    monitorTab = "telemetry",
    monitorProcSel = 1,
    moveArm = nil,
    snapPreview = nil,
    layoutMenu = nil,
    pocketWinLayout = "full",
    winSnapped = nil,
    runOpen = false,
    runMessage = "",
    runError = "",
    renderStats = { lastDrawCalls = 0 },
    soundOn = true,
    soundVolume = 100,
    volumeOpen = false,
    volumeDrag = nil,
    batteryPct = 100,
    helpOpen = false,
    mods = { ctrl = false, shift = false, alt = false },
    ctrlDown = false, shiftDown = false,
    ctrlLeftDown = false, ctrlRightDown = false,
    shiftLeftDown = false, shiftRightDown = false,
    clipboard = "",
    suppressPasteUntil = 0,
    allowHostPasteUntil = 0,
    suppressVChar = false,
    suppressVCharUntil = 0,
    inputLayout = "EN",

    -- Экранная клавиатура (раскладки из axis/keylayouts.lua; включаются в Настройках)
    kbOpen = false,
    kbLang = "",
    kbLangs = { "en", "ru" },
    kbShift = false,
    ext = {},

    notifications = {}, -- системные toast-уведомления (Chess: приглашения, ничья и т.п.)
    startOpen = false,
    launcherRowOffset = 0,
    launcherSel = 0, -- 0 = без подсветки, пока нет наведения/клавиатуры
    launcherScrollDrag = nil,
    launcherListRect = nil,
    launcherMenuRect = nil,
    launcherScroll = nil,
    launcherScrollY = 0,
    launcherRecent = false,
    launcherSearch = "",

    activeWin = nil,
    winMaximized = isPocket,
    maximizedRestore = nil, -- id окна, развёрнутого до сворачивания
    openWins = {},
    winRects = {},
    drag = nil,
    -- Мультидисплей (до 5 GPU-экранов): сетка 3x3, глобальные viewport'ы и координаты
    secondarySlot = { dx = 1, dy = 0 },
    screens = { primary = nil, secondary = nil },
    screenSlots = {},
    screenSelected = nil,
    trashPos = nil,
    clockText = nil,
    gameClockText = nil,
    screenIdentifyUntil = 0,
    screenIdentifyStart = 0,
    screenDirty = { primary = true, secondary = true },
    winDirty = {},
    screenGridDrag = nil,

    -- Состояние приложений
    vista = {},
    minions = {},
    media = { sel = 1, source = "", title = "", msg = "" },
    settingsTab = "appearance",
    settingsScroll = 0,
    folderTab = "all",
    folderPath = "",
    selectedFile = nil,
    fileSel = 1,
    fileItems = {},

    -- Управление приложениями (перенос на дискету / удаление)
    appsScroll = 0,
    appsSel = 1,
    appsConfirm = nil,
    appsStatus = "",
    appsDiskIdx = 1,
    appsDiskApps = {},
    appsRefresh = true,

    -- Консоль
    consoleLog = {
        "Axis 1 Shell ready. Type Lua or 'help'.",
    },
    consoleInput = "",
    consoleHistory = {},
    consoleHistIdx = 0,
    modemStats = { tx = 0, rx = 0, lastDist = nil },
    store = { input = "", inputFocus = false, scroll = 0, status = "", statusErr = false },
    scriptPrompt = nil,

    -- Калькулятор
    calc = { display = "0", stored = 0, op = nil, fresh = false },

    -- Заметки
    noteText = (Design.getLanguage() == "en")
        and "Axis 1 — Universal OS\nTap the keyboard icon or type on your keyboard."
        or "Axis 1 — Universal OS\nНажми иконку клавиатуры или пиши с клавиатуры.",

    -- Таймер
    timerDur = 300,
    timerRem = 300,
    timerEnd = nil,

    -- PhotoCraft
    pcLayers = {{name="Background", visible=true, pixels=createEmptyGrid()}},
    pcActive = 1,
    pcTool = "brush",
    pcColorIdx = 1,
    pcPalette = {
        { 255, 80,  0   }, -- 1: Signature Orange (#FF5000)
        { 246, 241, 238 }, -- 2: White
        { 18,  16,  20  }, -- 3: Black
        { 239, 68,  68  }, -- 4: Red
        { 16,  185, 129 }, -- 5: Emerald
        { 59,  130, 246 }, -- 6: Blue
        { 245, 158, 11  }, -- 7: Yellow
        { 168, 85,  247 }, -- 8: Purple
    },
    pcBrushSize = 1,
    pcUndo = {},
    pcRedo = {},
    pcLayersOpen = false,
    pcStatus = "Ready",
    pcPickerOpen = false,
    pcPickerField = nil,
    pcPickerDraft = "",
    pcPickerReplace = true,
    pcPickerError = "",
    pcPickerColor = { 255, 80, 0 },
    pcTermText = false,
    pcTermTextMode = false,
    pcTermViewX = 1,
    pcTermViewY = 1,

    -- Чат (1=Radio, 2=Global, 3=World, 4=Game)
    chatMode = 1,
    chatRadioCh = 101,
    chatInput = {"","","",""},
    chatStatus = {},
    chatScroll = {0,0,0,0},
    chatShowApi = false,
    chatUnread = 0,
    chatUnreadByMode = {0,0,0,0},
    chatSeen = {},
    chatSent = {},
    chatSeq = 0,
    deviceId = os.getComputerID(),
    chatLogs = {
        [1] = { { tag = "[CH 101]", sender = "System", text = "Radio channel 101 active." } },
        [2] = { { tag = "[GLOBAL]", sender = "System", text = "Global device chat ready." } },
        [3] = { { tag = "[WORLD]",  sender = "Bridge", text = "Server <-> Local HTTP bridge." } },
        [4] = { { tag = "[GODOT]",  sender = "AxisLink", text = "Cross-game JSON v1 ready." } },
    },

    -- Редстоун-компаратор
    rsGatePass = false,
    rsInSide = "back",
    rsOutSide = "front",
    rsLastIn = 0,
    rsLastOut = 0,

    -- Синтезатор
    synthIdx = 1,
    lastNotePlayed = "Ready",

    -- Оформление, рабочий стол, окна (новый дизайн)
    bgColor = nil,            -- пользовательский цвет фона "#rrggbb"
    accentColor = nil,        -- пользовательский цвет акцента "#rrggbb" (перекрывает пресет)
    wallpaperImage = nil,     -- путь к картинке-обоям (images/...)
    shortcuts = {},           -- ярлыки рабочего стола: {kind="app", id=..., x,y,w,h} в глобальных пикселях
    pinned = {},              -- закреплённые в доке приложения
    folders = {},             -- папки лаунчера: {id=..., name=..., apps={...}}
    launcherFolder = nil,     -- открытая папка лаунчера (id)
    launcherFolderMode = nil, -- "add" / "remove"
    context = nil,            -- открытое контекстное меню
    minimized = {},           -- свёрнутые окна: [id] = true
    settingsColorField = nil, -- активное поле HEX/R/G/B
    settingsColorDraft = "",
    settingsColorReplace = false,
    settingsError = "",
    accentPickerOpen = false, -- модальная форма ручного ввода цвета акцента
    accentPickerField = nil,
    accentPickerDraft = "",
    accentPickerReplace = false,
    accentPickerError = "",
    imagePickerOpen = false,
    imagePickerSel = 1,
    fileSearch = "",
    fileCategory = "all",
    fileInput = nil,          -- {kind="newfolder", value=..., replace=...}
    video = {
        quality = "medium",
        fullscreen = false,
        tab = "stream",
        libScroll = 0,
        lib = { status = "off", error = "", hint = "", url = "", videos = {} },
    },
    lastShortcutDrag = nil,
}

-- Redstone Persistence: применяем сохранённые настройки редстоуна к state и привязываем
-- провайдер пользовательских настроек (сохраняются вместе с выходами).
if type(redstoneBootSettings) == "table" then
    if type(redstoneBootSettings.inSide) == "string" and redstoneBootSettings.inSide ~= "" then
        state.rsInSide = redstoneBootSettings.inSide
    end
    if type(redstoneBootSettings.outSide) == "string" and redstoneBootSettings.outSide ~= "" then
        state.rsOutSide = redstoneBootSettings.outSide
    end
end
if type(RedstoneState) == "table" and type(RedstoneState.bindUserSettings) == "function" then
    pcall(function()
        RedstoneState.bindUserSettings(function()
            return { inSide = state.rsInSide, outSide = state.rsOutSide }
        end)
    end)
end
function notifyRedstoneSettingsChanged()
    if type(RedstoneState) == "table" and type(RedstoneState.noteChange) == "function" then
        pcall(RedstoneState.noteChange)
    end
end

-- Глобальный флаг рендера: при false UI/видео не отправляют команды на GPU,
-- но логика (таймеры, звук, Minions, прогресс Player) продолжает работать.
renderEnabled = true
state.renderEnabled = true
state.lastUserActivity = os.clock()
state.playerDetectorCheckAt = os.clock()

-- Разбор HEX-цвета "#rrggbb" (или "rrggbb") -> {r,g,b} или nil
function parseHexColor(hex)
    if type(hex) ~= "string" then return nil end
    local h = hex:gsub("#", "")
    if #h ~= 6 or not h:match("^[0-9a-fA-F]+$") then return nil end
    return {
        tonumber(h:sub(1, 2), 16),
        tonumber(h:sub(3, 4), 16),
        tonumber(h:sub(5, 6), 16),
    }
end

function toHexColor(r, g, b)
    r = clamp(math.floor(tonumber(r) or 0), 0, 255)
    g = clamp(math.floor(tonumber(g) or 0), 0, 255)
    b = clamp(math.floor(tonumber(b) or 0), 0, 255)
    return string.format("#%02x%02x%02x", r, g, b)
end

-- Стандартная 16-цветная палитра CC:Tweaked (для терминального режима)
CC_PALETTE_RGB = {
    { name = "white",     r = 240, g = 240, b = 240 },
    { name = "orange",    r = 249, g = 128, b = 29  },
    { name = "magenta",   r = 199, g = 78,  b = 189 },
    { name = "lightBlue", r = 58,  g = 179, b = 239 },
    { name = "yellow",    r = 254, g = 216, b = 61  },
    { name = "lime",      r = 128, g = 199, b = 65  },
    { name = "pink",      r = 243, g = 139, b = 170 },
    { name = "gray",      r = 87,  g = 87,  b = 87  },
    { name = "lightGray", r = 160, g = 160, b = 160 },
    { name = "cyan",      r = 34,  g = 140, b = 140 },
    { name = "purple",    r = 123, g = 83,  b = 178 },
    { name = "blue",      r = 56,  g = 103, b = 178 },
    { name = "brown",     r = 128, g = 74,  b = 43  },
    { name = "green",     r = 84,  g = 109, b = 27  },
    { name = "red",       r = 204, g = 76,  b = 76  },
    { name = "black",     r = 0,   g = 0,   b = 0   },
}

function nearestCcPaletteColor(r, g, b)
    r, g, b = tonumber(r) or 0, tonumber(g) or 0, tonumber(b) or 0
    local best, bestDist = nil, math.huge
    for _, e in ipairs(CC_PALETTE_RGB) do
        local dr, dg, db = r - e.r, g - e.g, b - e.b
        local d = dr * dr + dg * dg + db * db
        if d < bestDist then bestDist, best = d, e end
    end
    return best and best.name or "white", best
end

-- Переопределяем слоты палитры терминала под актуальные акцент/фон.
-- В терминальном мосте палитру ведёт bridge.setThemePalette, поэтому там не вмешиваемся.
function applyCustomPaletteColors()
    if isTermBridge then return end
    if type(term) ~= "table" or type(term.setPaletteColor) ~= "function"
        or type(colors) ~= "table" then return end
    local acc = state.accentColor and parseHexColor(state.accentColor) or nil
    if not acc then
        local preset = accents[state.accentIdx] or accents[1]
        acc = state.light and preset.light or preset.dark
    end
    local bg = state.bgColor and parseHexColor(state.bgColor) or nil
    if not bg then
        if state.light then
            bg = (Design.bgPresetsLight and Design.bgPresetsLight[state.bgIdx]) or { 245, 238, 230 }
        else
            bg = bgPresets[state.bgIdx] or { 11, 10, 12 }
        end
    end
    if acc and colors.brown ~= nil then
        pcall(term.setPaletteColor, colors.brown, acc[1] / 255, acc[2] / 255, acc[3] / 255)
    end
    if bg and colors.black ~= nil then
        pcall(term.setPaletteColor, colors.black, bg[1] / 255, bg[2] / 255, bg[3] / 255)
    end
end

-- Живой цвет из черновика поля HEX/R/G/B (невалидный ввод не меняет базу)
function liveColorFromDraft(baseCol, field, draft)
    local col = { baseCol[1], baseCol[2], baseCol[3] }
    local d = tostring(draft or "")
    if field == "hex" then
        local h = d:gsub("%s", "")
        if h:sub(1, 1) == "#" then h = h:sub(2) end
        if #h == 6 and h:match("^[0-9a-fA-F]+$") then
            local c = parseHexColor("#" .. h)
            if c then return c end
        end
    elseif field == "r" or field == "g" or field == "b" then
        local v = tonumber((d:gsub("%s", "")))
        if v and v == math.floor(v) and v >= 0 and v <= 255 then
            if field == "r" then col[1] = v elseif field == "g" then col[2] = v else col[3] = v end
        end
    end
    return col
end

function getTheme()
    local acc = accents[state.accentIdx] or accents[1]
    local customAcc = state.accentColor and parseHexColor(state.accentColor) or nil
    local customBg = state.bgColor and parseHexColor(state.bgColor) or nil
    local th
    if state.light then
        local bg = customBg
            or (Design.bgPresetsLight and Design.bgPresetsLight[state.bgIdx])
            or {245, 238, 230}
        th = {
            bg     = bg,
            fg     = {36, 24, 22},
            muted  = {102, 83, 78},
            line   = {208, 189, 177},
            panel  = {255, 248, 240},
            card   = {246, 236, 226},
            accent = customAcc or acc.light,
        }
    else
        local bg = customBg or bgPresets[state.bgIdx] or {11, 10, 12}
        th = {
            bg     = bg,
            fg     = {246, 241, 238},
            muted  = {180, 166, 162},
            line   = {67, 50, 46},
            panel  = {25, 20, 22},
            card   = {33, 25, 26},
            accent = customAcc or acc.dark,
        }
    end
    if isTermBridge and TermBackend and TermBackend.setThemePalette then
        TermBackend:setThemePalette(th)
    end
    return th
end

-- ===== Мультидисплей: до 5 независимых GPU/DirectGPU экранов, сетка 3x3, Identify, перенос окон =====
-- В графическом режиме используются ТОЛЬКО периферии типа gpu / display / directgpu.
-- Обычные текстовые monitor не получают пиксельный буфер и в графическом рендере игнорируются.
MAX_DISPLAYS = 5

Screens = {
    initialized = false,
    displays = {},          -- динамический массив подключённых GPU-экранов (до MAX_DISPLAYS)
    primary = nil,          -- объект экрана с логической ролью primary (номер 1)
    secondary = nil,        -- объект экрана с логической ролью secondary (номер 2)
    main = nil,             -- физический основной дисплей (DirectGPU / term)
    alt = nil,              -- первый дополнительный физический экран
    secondaryPhysical = nil,
    byRole = {},
    byName = {},
    list = {},
    physical = {},
    renderedRoles = {},
    gpuDetect = {},         -- кэш autoDetectAndCreateDisplay по источникам GPU
    periphCache = {},       -- кэш обёрток периферии
    signature = nil,
    identifyUntil = 0,
    GRID_DRAG = nil,
}
displays = Screens.displays
screenZones = {}
currentRenderRole = "primary"
currentRenderDisplay = nil

local GRID_CELL_ORDER = {
    { 1, 0 }, { -1, 0 }, { 0, -1 }, { 0, 1 },
    { 1, -1 }, { -1, -1 }, { 1, 1 }, { -1, 1 }, { 0, 0 },
}
local GRID_CENTER_FIRST = {
    { 0, 0 }, { 1, 0 }, { -1, 0 }, { 0, -1 }, { 0, 1 },
    { 1, -1 }, { -1, -1 }, { 1, 1 }, { -1, 1 },
}

local function gridCellKey(dx, dy)
    return tostring(dx) .. "," .. tostring(dy)
end

local function clampGridCoord(v, default)
    v = tonumber(v)
    if not v then return default or 0 end
    return clamp(math.floor(v), -1, 1)
end

local function roleForDisplayNumber(n)
    if n == 1 then return "primary" end
    if n == 2 then return "secondary" end
    return "screen_" .. tostring(n)
end


local function peripheralNameList()
    local seen, out = {}, {}
    local function add(n)
        if type(n) == "string" and n ~= "" and not seen[n] then
            seen[n] = true
            out[#out + 1] = n
        end
    end
    for _, side in ipairs({ "back", "left", "right", "top", "bottom", "front" }) do add(side) end
    if type(peripheral) == "table" and type(peripheral.getNames) == "function" then
        local ok, list = pcall(peripheral.getNames)
        if ok and type(list) == "table" then
            for _, n in ipairs(list) do add(tostring(n)) end
        end
    end
    table.sort(out)
    return out
end

local function makePeripheralAdapter(name)
    local methods = {}
    local okM, list = pcall(function()
        if type(peripheral) == "table" and type(peripheral.getMethods) == "function" then
            return peripheral.getMethods(name)
        end
    end)
    if okM and type(list) == "table" then
        for _, m in ipairs(list) do
            local mn = tostring(m)
            methods[mn] = function(...)
                return peripheral.call(name, mn, ...)
            end
        end
    end
    return methods
end

local function resolveGpuPeripheralObject(name)
    Screens.periphCache = Screens.periphCache or {}
    if Screens.periphCache[name] then return Screens.periphCache[name] end
    local obj = nil
    if type(peripheral) == "table" and type(peripheral.wrap) == "function" then
        local ok, wrapped = pcall(peripheral.wrap, name)
        if ok and type(wrapped) == "table" then obj = wrapped end
    end
    if not obj then obj = makePeripheralAdapter(name) end
    Screens.periphCache[name] = obj
    return obj
end

-- Сброс кэша при подключении/отключении периферии
function invalidateDisplayCache()
    if not Screens then return end
    Screens.periphCache = {}
    Screens.gpuDetect = {}
    Screens.renderedRoles = {}
end

local function discoverGpuSources()
    local sources = {}
    local usedNames = {}
    if rawGpu ~= nil and not isTermBridge then
        sources[#sources + 1] = {
            name = "__main_directgpu",
            raw = true,
            gpu = rawGpu,
            peripheralName = nil,
        }
        usedNames["__main_directgpu"] = true
    end
    local skippedRawDirect = false
    for _, name in ipairs(peripheralNameList()) do
        local typ = nil
        pcall(function()
            if type(peripheral) == "table" and type(peripheral.getType) == "function" then
                typ = peripheral.getType(name)
            end
        end)
        local isGpu = isGpuPeripheralType(typ)
        if not isGpu and type(peripheral) == "table" and type(peripheral.hasType) == "function" then
            for _, kind in ipairs({ "gpu", "display", "directgpu" }) do
                local okH, has = pcall(peripheral.hasType, name, kind)
                if okH and has == true then isGpu = true; break end
            end
        end
        if isGpu then
            local low = tostring(typ or ""):lower()
            local skip = false
            -- В реальном CC DirectGPU, найденный peripheral.find("directgpu") — это первый
            -- directgpu-периферий. Не добавляем его второй раз по имени стороны/сети.
            if rawGpu ~= nil and not isTermBridge and (low == "directgpu" or low:find("directgpu", 1, true)) then
                if not skippedRawDirect then
                    skippedRawDirect = true
                    skip = true
                end
            end
            if not skip then
                local obj = resolveGpuPeripheralObject(name)
                if obj == rawGpu then skip = true end
                if not skip and not usedNames[name] then
                    usedNames[name] = true
                    sources[#sources + 1] = {
                        name = name,
                        raw = false,
                        gpu = obj,
                        peripheralName = name,
                        type = typ,
                    }
                end
            end
        end
    end
    return sources
end

local function parseDisplayInfo(info, fbW, fbH)
    local bw, bh, pw, ph
    if type(info) == "table" then
        pw = tonumber(info.pixelWidth or info.resX or info.pxWidth or info.pixelW or info.widthPx)
        ph = tonumber(info.pixelHeight or info.resY or info.pxHeight or info.pixelH or info.heightPx)
        bw = tonumber(info.width or info.w or info.blocksW or info.cols)
        bh = tonumber(info.height or info.h or info.blocksH or info.rows)
    end
    if not pw or not ph then
        if bw and bh and (bw > 20 or bh > 20) then
            pw, ph = bw, bh
            bw = math.max(1, math.floor(pw / 164))
            bh = math.max(1, math.floor(ph / 164))
        else
            pw = (bw or 3) * 164
            ph = (bh or 2) * 164
        end
    end
    pw = tonumber(pw) or fbW or 492
    ph = tonumber(ph) or fbH or 328
    if pw < 32 then pw = fbW or 492 end
    if ph < 32 then ph = fbH or 328 end
    if not bw or bw < 1 then bw = math.max(1, math.floor(pw / 164)) end
    if not bh or bh < 1 then bh = math.max(1, math.floor(ph / 164)) end
    return math.floor(pw), math.floor(ph), math.floor(bw), math.floor(bh)
end

local function displayHandleLabel(handle, index)
    if type(handle) == "table" then
        return tostring(handle.name or handle.id or handle.handle or handle[1] or index or 1)
    end
    if handle == nil then return tostring(index or 1) end
    return tostring(handle)
end

local function enumerateGpuHandles(source)
    local gpuObj = source.gpu
    if type(gpuObj) ~= "table" then return {} end
    Screens.gpuDetect = Screens.gpuDetect or {}
    local cache = Screens.gpuDetect[source.name]
    if not cache or cache.gpu ~= gpuObj then
        cache = { gpu = gpuObj, autoDone = false, auto = nil }
        if source.raw and disp ~= nil then
            cache.auto = disp
            cache.autoDone = true
        end
        Screens.gpuDetect[source.name] = cache
    end
    local handles, seen = {}, {}
    local function add(h)
        if h == nil then return end
        local key
        if type(h) == "table" then
            key = tostring(h.id or h.handle or h.name or h[1] or #handles + 1)
        else
            key = type(h) .. ":" .. tostring(h)
        end
        if not seen[key] then
            seen[key] = true
            handles[#handles + 1] = h
        end
    end
    if not cache.autoDone then
        cache.autoDone = true
        if type(gpuObj.autoDetectAndCreateDisplay) == "function" then
            local ok, h = pcall(gpuObj.autoDetectAndCreateDisplay)
            if ok then cache.auto = h end
        end
    end
    if cache.auto ~= nil then add(cache.auto) end
    local enumFound = false
    for _, fn in ipairs({ "getDisplays", "listDisplays", "getAllDisplays", "getDisplayIds" }) do
        if type(gpuObj[fn]) == "function" then
            local ok, res = pcall(gpuObj[fn])
            if ok and type(res) == "table" and #res > 0 then
                enumFound = true
                for _, h in ipairs(res) do add(h) end
                break
            end
        end
    end
    if #handles == 0 and enumFound == false then
        -- Некоторые display-периферии сами являются дисплеем: используем handle=1
        if type(gpuObj.getDisplayInfo) == "function" or type(gpuObj.clear) == "function" then
            add(1)
        end
    end
    return handles
end

local function getDisplayInfoSafe(gpuObj, handle)
    local info = nil
    if type(gpuObj) == "table" then
        if type(gpuObj.getDisplayInfo) == "function" then
            local ok, res = pcall(gpuObj.getDisplayInfo, handle)
            if ok and type(res) == "table" then info = res end
        end
        if not info and type(gpuObj.getResolution) == "function" then
            local ok, w, h = pcall(gpuObj.getResolution, handle)
            if ok and tonumber(w) and tonumber(h) then
                info = { pixelWidth = tonumber(w), pixelHeight = tonumber(h) }
            end
        end
    end
    return info
end

local function buildGpuDisplays()
    local entries = {}
    local usedNames = {}
    local sources = discoverGpuSources()
    for si, source in ipairs(sources) do
        local handles = enumerateGpuHandles(source)
        for hi, handle in ipairs(handles) do
            if #entries >= MAX_DISPLAYS then break end
            local name
            if source.raw then
                name = "display_" .. displayHandleLabel(handle, hi)
            elseif source.peripheralName then
                if #handles == 1 then
                    name = tostring(source.peripheralName)
                else
                    name = tostring(source.peripheralName) .. "_" .. displayHandleLabel(handle, hi)
                end
            else
                name = "gpu_" .. tostring(si) .. "_" .. tostring(hi)
            end
            if usedNames[name] then
                local n = 2
                while usedNames[name .. "_" .. tostring(n)] do n = n + 1 end
                name = name .. "_" .. tostring(n)
            end
            usedNames[name] = true
            local info = getDisplayInfoSafe(source.gpu, handle)
            local Wd, Hd, bw, bh = parseDisplayInfo(info, W, H)
            local prev = Screens.byName and Screens.byName[name] or nil
            local obj = prev or { name = name, kind = "gpu" }
            obj.name = name
            obj.kind = "gpu"
            obj.gpu = source.gpu
            obj.disp = handle
            obj.peripheral = source.peripheralName
            obj.rawGpu = source.raw == true
            obj.W, obj.H = Wd, Hd
            obj.blocksW, obj.blocksH = bw, bh
            obj.isPocket = (Wd <= 280) or (Hd <= 220)
            obj.scale = obj.isPocket
                and math.max(0.32, math.min(Wd / 492, Hd / 328))
                or math.max(0.60, math.min(Wd / 492, Hd / 328))
            -- Собственный рендер-буфер/контекст для каждого GPU-экрана
            obj.buffer = {
                name = name,
                width = Wd,
                height = Hd,
                blocksW = bw,
                blocksH = bh,
                gpu = source.gpu,
                disp = handle,
            }
            entries[#entries + 1] = obj
        end
        if #entries >= MAX_DISPLAYS then break end
    end
    return entries
end

local function ensureDisplayCoords(entries, primaryObj, secondaryObj)
    local oldSlots = (state and type(state.screenSlots) == "table") and state.screenSlots or {}
    local newSlots = {}
    local occupied = {}
    local ordered = {}
    if primaryObj then ordered[#ordered + 1] = primaryObj end
    if secondaryObj then ordered[#ordered + 1] = secondaryObj end
    for _, e in ipairs(entries) do
        if e ~= primaryObj and e ~= secondaryObj then ordered[#ordered + 1] = e end
    end
    local function place(e, allowCenterFirst)
        local saved = oldSlots[e.name]
        local dx, dy
        if type(saved) == "table" and saved.dx ~= nil and saved.dy ~= nil then
            local sx, sy = clampGridCoord(saved.dx), clampGridCoord(saved.dy)
            if not occupied[gridCellKey(sx, sy)] then dx, dy = sx, sy end
        end
        if not dx and e == secondaryObj and type(state.secondarySlot) == "table" then
            local sx = clampGridCoord(state.secondarySlot.dx, 1)
            local sy = clampGridCoord(state.secondarySlot.dy, 0)
            if not occupied[gridCellKey(sx, sy)] then dx, dy = sx, sy end
        end
        if not dx then
            local order = allowCenterFirst and GRID_CENTER_FIRST or GRID_CELL_ORDER
            for _, cell in ipairs(order) do
                if not occupied[gridCellKey(cell[1], cell[2])] then
                    dx, dy = cell[1], cell[2]
                    break
                end
            end
        end
        if not dx then
            dx, dy = 0, 0
        end
        occupied[gridCellKey(dx, dy)] = true
        e.dx, e.dy = dx, dy
        newSlots[e.name] = { dx = dx, dy = dy }
    end
    for idx, e in ipairs(ordered) do
        place(e, idx == 1)
    end
    local slotsChanged = false
    for name, slot in pairs(newSlots) do
        local old = oldSlots[name]
        if type(old) ~= "table" or old.dx ~= slot.dx or old.dy ~= slot.dy then
            slotsChanged = true
            break
        end
    end
    if not slotsChanged then
        for name in pairs(oldSlots) do
            if newSlots[name] == nil then slotsChanged = true; break end
        end
    end
    if state then
        state.screenSlots = newSlots
        if secondaryObj then
            state.secondarySlot = { dx = secondaryObj.dx or 0, dy = secondaryObj.dy or 0 }
        end
    end
    return newSlots, slotsChanged
end

local function resolveScreenRoleRef(ref)
    if not ref or not Screens then return nil end
    if type(ref) == "table" then
        if ref.role and Screens.byRole and Screens.byRole[ref.role] == ref then return ref.role end
        if ref.name and Screens.byName and Screens.byName[ref.name] then return Screens.byName[ref.name].role end
        return ref.role
    end
    if type(ref) == "number" then
        for _, e in ipairs(Screens.displays or {}) do
            if e.num == ref then return e.role end
        end
    end
    local key = tostring(ref)
    if Screens.byRole and Screens.byRole[key] then return Screens.byRole[key].role end
    if Screens.byName and Screens.byName[key] then return Screens.byName[key].role end
    if key:match("^%d+$") then
        local n = tonumber(key)
        for _, e in ipairs(Screens.displays or {}) do
            if e.num == n then return e.role end
        end
    end
    return nil
end

-- Единое глобальное пространство экранов: viewport каждого GPU-экрана строится
-- по сетке 3x3 из Settings -> Display. Соседние ячейки стыкуются по общим рёбрам.
local function computeVirtualViewports(entries, primaryObj)
    local map, gpus = {}, {}
    for _, e in ipairs(entries or {}) do
        if e.kind == "gpu" or e.kind == "term" then
            e.vw = tonumber(e.W) or W
            e.vh = tonumber(e.H) or H
            e.vx, e.vy = 0, 0
            map[gridCellKey(e.dx or 0, e.dy or 0)] = e
            gpus[#gpus + 1] = e
        end
    end
    local function placeComponent(root, bx, by)
        if not root then return end
        local queue = { root }
        root.vx, root.vy = bx or 0, by or 0
        local head = 1
        while head <= #queue do
            local cur = queue[head]; head = head + 1
            local cdx, cdy = cur.dx or 0, cur.dy or 0
            local nbList = {
                { cdx + 1, cdy, "R" },
                { cdx - 1, cdy, "L" },
                { cdx, cdy + 1, "D" },
                { cdx, cdy - 1, "U" },
            }
            for _, nb in ipairs(nbList) do
                local n = map[gridCellKey(nb[1], nb[2])]
                if n and not n._vpVisited then
                    n._vpVisited = true
                    if nb[3] == "R" then n.vx, n.vy = cur.vx + cur.vw, cur.vy
                    elseif nb[3] == "L" then n.vx, n.vy = cur.vx - n.vw, cur.vy
                    elseif nb[3] == "D" then n.vx, n.vy = cur.vx, cur.vy + cur.vh
                    else n.vx, n.vy = cur.vx, cur.vy - n.vh end
                    queue[#queue + 1] = n
                end
            end
        end
    end
    local root = map[gridCellKey(0, 0)]
    if not root then
        local bestD = math.huge
        for _, e in ipairs(gpus) do
            local d = math.abs(e.dx or 0) + math.abs(e.dy or 0)
            if d < bestD then bestD, root = d, e end
        end
    end
    if root then
        root._vpVisited = true
        placeComponent(root, 0, 0)
    end
    local bw = root and root.vw or 492
    local bh = root and root.vh or 328
    for _, e in ipairs(gpus) do
        if not e._vpVisited then
            e._vpVisited = true
            placeComponent(e, (e.dx or 0) * bw, (e.dy or 0) * bh)
        end
    end
    local maxScale = 0
    local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
    for _, e in ipairs(gpus) do
        e._vpVisited = nil
        local sc = tonumber(e.scale) or 1
        if sc > maxScale then maxScale = sc end
        minX = math.min(minX, e.vx); minY = math.min(minY, e.vy)
        maxX = math.max(maxX, e.vx + e.vw); maxY = math.max(maxY, e.vy + e.vh)
        if e.buffer then
            e.buffer.vx, e.buffer.vy = e.vx, e.vy
            e.buffer.vw, e.buffer.vh = e.vw, e.vh
        end
    end
    Screens.uiScale = (root and tonumber(root.scale)) or (primaryObj and tonumber(primaryObj.scale)) or ((maxScale > 0) and maxScale) or 1
    Screens.uiPocket = (root and root.isPocket == true) or (primaryObj and primaryObj.isPocket == true) or false
    if minX < maxX and minY < maxY then
        Screens.bounds = { x1 = minX, y1 = minY, x2 = maxX, y2 = maxY }
    else
        Screens.bounds = { x1 = 0, y1 = 0, x2 = W, y2 = H }
    end
end

function rectsIntersect(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    local aw, ah = tonumber(a.w) or tonumber(a.vw) or 0, tonumber(a.h) or tonumber(a.vh) or 0
    local bw, bh = tonumber(b.w) or tonumber(b.vw) or 0, tonumber(b.h) or tonumber(b.vh) or 0
    local ax, ay = tonumber(a.x) or tonumber(a.vx) or 0, tonumber(a.y) or tonumber(a.vy) or 0
    local bx, by = tonumber(b.x) or tonumber(b.vx) or 0, tonumber(b.y) or tonumber(b.vy) or 0
    if aw <= 0 or ah <= 0 or bw <= 0 or bh <= 0 then return false end
    return ax < bx + bw and ax + aw > bx and ay < by + bh and ay + ah > by
end

function screenViewportRect(obj)
    if not obj then return { x = 0, y = 0, w = W, h = H } end
    return {
        x = tonumber(obj.vx) or 0,
        y = tonumber(obj.vy) or 0,
        w = tonumber(obj.vw) or tonumber(obj.W) or W,
        h = tonumber(obj.vh) or tonumber(obj.H) or H,
    }
end

function getVirtualBounds()
    if Screens and type(Screens.bounds) == "table" then return Screens.bounds end
    local p = (Screens and Screens.primary) or nil
    if p then
        return { x1 = p.vx or 0, y1 = p.vy or 0, x2 = (p.vx or 0) + (p.vw or p.W or W), y2 = (p.vy or 0) + (p.vh or p.H or H) }
    end
    return { x1 = 0, y1 = 0, x2 = W, y2 = H }
end

function markRectDirty(rect, margin)
    if type(state) ~= "table" or type(rect) ~= "table" then return false end
    margin = tonumber(margin) or 0
    local r = {
        x = (tonumber(rect.x) or 0) - margin,
        y = (tonumber(rect.y) or 0) - margin,
        w = (tonumber(rect.w) or 0) + margin * 2,
        h = (tonumber(rect.h) or 0) + margin * 2,
    }
    if r.w <= 0 or r.h <= 0 then return false end
    if type(state.screenDirty) ~= "table" then state.screenDirty = {} end
    local any = false
    for _, e in ipairs((Screens and Screens.displays) or {}) do
        local v = screenViewportRect(e)
        if rectsIntersect(r, v) then
            if e.role then state.screenDirty[e.role] = true; any = true end
        end
    end
    if any then state.dirty = true end
    return any
end

local function iconLayoutSizes()
    local sc = (Screens and tonumber(Screens.uiScale)) or tonumber(scale) or 1
    local function gs(px) return math.max(1, math.floor(px * sc)) end
    local tile, labelH, stepX, stepY = gs(24), gs(12), gs(52), gs(50)
    local w = math.max(tile, gs(50))
    local h = tile + gs(3) + labelH
    return tile, labelH, stepX, stepY, w, h, gs
end

local function migrateLegacyLayout()
    if type(state) ~= "table" then return false end
    local changed = false
    local p = Screens.primary or (Screens.displays and Screens.displays[1])
    if not p then return false end
    local pvx, pvy = p.vx or 0, p.vy or 0
    local pvw, pvh = p.vw or p.W or W, p.vh or p.H or H
    local tile, labelH, stepX, stepY, iconW, iconH = iconLayoutSizes()
    for _, s in ipairs(state.shortcuts or {}) do
        if type(s) == "table" then
            if s._norm then
                s.x = pvx + (tonumber(s.x) or 0) * pvw
                s.y = pvy + (tonumber(s.y) or 0) * pvh
                s._norm = nil
                changed = true
            end
            if tonumber(s.w) ~= iconW or tonumber(s.h) ~= iconH then
                s.w, s.h = iconW, iconH
                changed = true
            end
        end
    end
    for _, r in pairs(state.winRects or {}) do
        if type(r) == "table" and r._legacyLocal then
            local role = r._legacyScreen
            local sobj = role and Screens.byRole and Screens.byRole[role] or p
            r.x = (tonumber(r.x) or 0) + (sobj.vx or 0)
            r.y = (tonumber(r.y) or 0) + (sobj.vy or 0)
            r._legacyLocal = nil
            r._legacyScreen = nil
            changed = true
        end
    end
    if state.trashPos and type(state.trashPos) == "table" then
        local tr = state.trashPos
        if tonumber(tr.w) ~= iconW or tonumber(tr.h) ~= iconH then
            tr.w, tr.h = iconW, iconH
            changed = true
        end
    end
    return changed
end

-- При переходе на единственный экран возвращаем все окна и иконки в видимые границы primary
local function clampObjectsToPrimary(obj, onlyIfOutside)
    if type(state) ~= "table" or not obj then return false end
    local changed = false
    local pvx, pvy = tonumber(obj.vx) or 0, tonumber(obj.vy) or 0
    local pw, ph = tonumber(obj.vw) or tonumber(obj.W) or W, tonumber(obj.vh) or tonumber(obj.H) or H
    local tile, labelH, stepX, stepY, iconW, iconH, gs = iconLayoutSizes()
    for _, r in pairs(state.winRects or {}) do
        if type(r) == "table" and tonumber(r.x) and tonumber(r.y) then
            local w, h = tonumber(r.w) or 0, tonumber(r.h) or 0
            if w > 0 and h > 0 then
                local inside = (r.x >= pvx and r.y >= pvy and r.x + w <= pvx + pw and r.y + h <= pvy + ph)
                if not inside then
                    local maxW = math.max(gs(60), pw - gs(4))
                    local maxH = math.max(gs(50), ph - gs(8))
                    local nw = math.min(w, maxW)
                    local nh = math.min(h, maxH)
                    local nx = clamp(r.x, pvx + gs(2), math.max(pvx + gs(2), pvx + pw - nw - gs(2)))
                    local ny = clamp(r.y, pvy + gs(2), math.max(pvy + gs(2), pvy + ph - nh - gs(2)))
                    if nx ~= r.x or ny ~= r.y or nw ~= w or nh ~= h then
                        r.x, r.y, r.w, r.h = nx, ny, nw, nh
                        changed = true
                    end
                end
            end
        end
    end
    local function clampIcon(ic, name)
        if type(ic) ~= "table" or not tonumber(ic.x) or not tonumber(ic.y) then return end
        local w, h = tonumber(ic.w) or iconW, tonumber(ic.h) or iconH
        local inside = (ic.x >= pvx and ic.y >= pvy and ic.x + w <= pvx + pw and ic.y + h <= pvy + ph)
        if not inside then
            local nx = clamp(tonumber(ic.x) or pvx, pvx + gs(4), math.max(pvx + gs(4), pvx + pw - w - gs(4)))
            local ny = clamp(tonumber(ic.y) or pvy, pvy + gs(30), math.max(pvy + gs(30), pvy + ph - h - gs(4)))
            if nx ~= ic.x or ny ~= ic.y or ic.w ~= w or ic.h ~= h then
                ic.x, ic.y, ic.w, ic.h = nx, ny, w, h
                changed = true
            end
        end
    end
    for _, s in ipairs(state.shortcuts or {}) do clampIcon(s, "shortcut") end
    if state.trashPos then clampIcon(state.trashPos, "trash") end
    return changed
end

local function rebuildScreenMaps(entries, primaryObj, secondaryObj)
    Screens.displays = entries
    displays = entries
    Screens.byRole = {}
    Screens.byName = {}
    for _, e in ipairs(entries) do
        Screens.byName[e.name] = e
        if e.role then Screens.byRole[e.role] = e end
    end
    Screens.primary = primaryObj
    Screens.secondary = secondaryObj
    Screens.list = entries
    Screens.physical = entries
    Screens.main = entries[1]
    Screens.alt = entries[2]
    Screens.secondaryPhysical = entries[2]
    if InputAdapter then InputAdapter:setScreens(entries) end
    computeVirtualViewports(entries, primaryObj)
    if state then
        state.screens = {
            primary = primaryObj and primaryObj.name or nil,
            secondary = secondaryObj and secondaryObj.name or nil,
        }
        if type(state.screenDirty) ~= "table" then state.screenDirty = {} end
        for _, e in ipairs(entries) do
            if state.screenDirty[e.role] == nil then state.screenDirty[e.role] = true end
        end
    end
end

local function displaySignature(entries, primaryObj, secondaryObj)
    local parts = {}
    for _, e in ipairs(entries) do
        parts[#parts + 1] = table.concat({
            tostring(e.name), tostring(e.role), tostring(e.num),
            tostring(e.W), tostring(e.H), tostring(e.dx), tostring(e.dy),
            tostring(e.peripheral or ""),
        }, ":")
    end
    return tostring(primaryObj and primaryObj.name or "") .. "|"
        .. tostring(secondaryObj and secondaryObj.name or "") .. "|"
        .. table.concat(parts, ";")
end

local function makeTermScreenObject()
    local tw, thTerm = 1, 1
    pcall(function() tw, thTerm = term.getSize() end)
    local obj = {
        name = "term",
        kind = "term",
        role = "primary",
        num = 1,
        disp = disp,
        gpu = GpuRaw or GPUView.raw or rawGpu,
        W = W, H = H,
        tw = tw, th = thTerm,
        dx = 0, dy = 0,
        vx = 0, vy = 0, vw = W, vh = H,
        scale = scale,
        isPocket = true,
        buffer = { name = "term", width = W, height = H, gpu = GpuRaw or GPUView.raw or rawGpu, disp = disp, vx = 0, vy = 0, vw = W, vh = H },
    }
    return obj
end

local function clearTextMonitorsBlack()
    local black = (type(colors) == "table" and colors.black) or 32768
    for _, name in ipairs(peripheralNameList()) do
        local typ = nil
        pcall(function()
            if type(peripheral) == "table" and type(peripheral.getType) == "function" then
                typ = peripheral.getType(name)
            end
        end)
        local low = tostring(typ or ""):lower()
        if low:find("monitor", 1, true) then
            local did = false
            local okW, wrapped = pcall(function()
                if type(peripheral) == "table" and type(peripheral.wrap) == "function" then
                    return peripheral.wrap(name)
                end
            end)
            if okW and type(wrapped) == "table" then
                if type(wrapped.setBackgroundColor) == "function" then
                    pcall(wrapped.setBackgroundColor, black); did = true
                end
                if type(wrapped.setCursorPos) == "function" then pcall(wrapped.setCursorPos, 1, 1) end
                if type(wrapped.clear) == "function" then pcall(wrapped.clear); did = true end
            end
            if not did and type(peripheral) == "table" and type(peripheral.call) == "function" then
                pcall(peripheral.call, name, "setBackgroundColor", black)
                pcall(peripheral.call, name, "setCursorPos", 1, 1)
                pcall(peripheral.call, name, "clear")
            end
        end
    end
end

local function buildTermScreenEntries()
    local surfaces = TermBackend:refreshTargets()
    local entries = {}
    for _, surf in ipairs(surfaces or {}) do
        local w, h = surf.tw * 6, surf.th * 9
        local isPk = (pocket ~= nil) or (surf.tw < 35)
        local sc = isPk and math.max(0.32, math.min(w / 492, h / 328))
            or math.max(0.60, math.min(w / 492, h / 328))
        local obj = {
            name = surf.id, kind = "term", surf = surf,
            tw = surf.tw, th = surf.th, W = w, H = h,
            blocksW = math.max(1, math.floor(surf.tw / 17)),
            blocksH = math.max(1, math.floor(surf.th / 11)),
            isPocket = isPk, scale = sc, dx = 0, dy = 0,
            buffer = { name = surf.id, width = w, height = h, kind = "term", vx = 0, vy = 0, vw = w, vh = h },
        }
        obj.vx, obj.vy, obj.vw, obj.vh = 0, 0, w, h
        entries[#entries + 1] = obj
    end
    return entries
end

local function configureTermScreens(entries)
    local wasInitialized = Screens.initialized == true
    local oldSig = Screens.signature
    if not entries or #entries == 0 then
        -- аварийный fallback: один экран term
        local tw, th = 51, 19
        local surf = { id = "term", name = "term", kind = "term", tw = tw, th = th }
        entries = { { name = "term", kind = "term", surf = surf, tw = tw, th = th,
            W = tw * 6, H = th * 9, blocksW = 3, blocksH = 1, isPocket = true, scale = 0.52,
            dx = 0, dy = 0, vx = 0, vy = 0, vw = tw * 6, vh = th * 9 } }
    end
    local byName = {}
    for _, e in ipairs(entries) do byName[e.name] = e end
    local savedPrimary = state and state.screens and state.screens.primary or nil
    local savedSecondary = state and state.screens and state.screens.secondary or nil
    local primaryObj = savedPrimary and byName[savedPrimary] or nil
    if not primaryObj then primaryObj = entries[1] end
    local secondaryObj = savedSecondary and byName[savedSecondary] or nil
    if secondaryObj == primaryObj then secondaryObj = nil end
    if not secondaryObj then
        for _, e in ipairs(entries) do if e ~= primaryObj then secondaryObj = e; break end end
    end
    for _, e in ipairs(entries) do e.role, e.num = nil, nil end
    primaryObj.role, primaryObj.num = "primary", 1
    if secondaryObj then secondaryObj.role, secondaryObj.num = "secondary", 2 end
    local nextNum = 3
    for _, e in ipairs(entries) do
        if not e.role then
            e.role = roleForDisplayNumber(nextNum); e.num = nextNum; nextNum = nextNum + 1
        end
    end
    local _, slotsChanged = ensureDisplayCoords(entries, primaryObj, secondaryObj)
    rebuildScreenMaps(entries, primaryObj, secondaryObj)
    computeVirtualViewports(entries, primaryObj)
    TermBackend:setActive(primaryObj.surf)
    if primaryObj then
        W, H = primaryObj.W, primaryObj.H
        blocksW, blocksH = primaryObj.blocksW or blocksW, primaryObj.blocksH or blocksH
        scale = primaryObj.scale or scale
        isPocket = primaryObj.isPocket == true
    end
    Screens.uiScale = (primaryObj and primaryObj.scale) or scale
    Screens.uiPocket = (primaryObj and primaryObj.isPocket == true) or false
    Screens.initialized = true
    local layoutChanged = false
    if type(state) == "table" and not state._switchingBackend then
        layoutChanged = migrateLegacyLayout() or layoutChanged
        if #entries <= 1 and clampObjectsToPrimary(primaryObj) then layoutChanged = true end
    end
    local sigParts = { "term" }
    for _, e in ipairs(entries) do
        sigParts[#sigParts + 1] = tostring(e.name) .. ":" .. tostring(e.tw) .. "x" .. tostring(e.th)
            .. ":" .. tostring(e.role) .. ":" .. tostring(e.dx) .. "," .. tostring(e.dy)
    end
    local sig = table.concat(sigParts, ";")
    Screens.signature = sig
    local changed = (not wasInitialized) or oldSig ~= sig or layoutChanged or slotsChanged
    if type(state) == "table" then
        if type(state.screenDirty) ~= "table" then state.screenDirty = {} end
        if changed or not wasInitialized then
            for _, e in ipairs(entries) do state.screenDirty[e.role] = true end
        end
        state.screens = {
            primary = primaryObj and primaryObj.name or nil,
            secondary = secondaryObj and secondaryObj.name or nil,
        }
    end
    if (slotsChanged or layoutChanged) and type(saveUiConfig) == "function" then pcall(saveUiConfig) end
    return Screens, changed
end

local refreshScreenRoles
refreshScreenRoles = function()
    -- Терминальный backend: native term / все внешние monitor, без обращений к GPU
    if isTermBridge or backendMode == "term" or rawGpu == nil then
        return configureTermScreens(buildTermScreenEntries())
    end

    local entries = buildGpuDisplays()
    if #entries == 0 then
        return configureTermScreens(buildTermScreenEntries())
    end
    local byName = {}
    for _, e in ipairs(entries) do byName[e.name] = e end
    local savedPrimary = state and state.screens and state.screens.primary or nil
    local savedSecondary = state and state.screens and state.screens.secondary or nil
    local primaryObj = savedPrimary and byName[savedPrimary] or nil
    if not primaryObj then primaryObj = entries[1] end
    local secondaryObj = savedSecondary and byName[savedSecondary] or nil
    if secondaryObj == primaryObj then secondaryObj = nil end
    if not secondaryObj then
        for _, e in ipairs(entries) do
            if e ~= primaryObj then secondaryObj = e; break end
        end
    end

    -- Назначаем номера экранов: 1 = primary, 2 = secondary, 3..5 = остальные
    for _, e in ipairs(entries) do e.role = nil; e.num = nil end
    primaryObj.role, primaryObj.num = "primary", 1
    if secondaryObj then secondaryObj.role, secondaryObj.num = "secondary", 2 end
    local nextNum = 3
    for _, e in ipairs(entries) do
        if not e.role then
            e.role = roleForDisplayNumber(nextNum)
            e.num = nextNum
            nextNum = nextNum + 1
        end
    end
    local _, slotsChanged = ensureDisplayCoords(entries, primaryObj, secondaryObj)
    rebuildScreenMaps(entries, primaryObj, secondaryObj)
    local layoutChanged = migrateLegacyLayout()
    local singleDisplay = (#entries <= 1)
    if singleDisplay and clampObjectsToPrimary(primaryObj) then
        layoutChanged = true
    end

    local oldSig = Screens.signature
    local sig = displaySignature(entries, primaryObj, secondaryObj)
    Screens.signature = sig
    local wasInitialized = Screens.initialized == true
    Screens.initialized = true
    local changed = (not wasInitialized) or oldSig ~= sig or layoutChanged
    if changed or not wasInitialized then
        for _, e in ipairs(entries) do
            if type(state) == "table" and type(state.screenDirty) == "table" then
                state.screenDirty[e.role] = true
            end
        end
        clearTextMonitorsBlack()
    end
    if (slotsChanged or layoutChanged) and type(state) == "table" and type(saveUiConfig) == "function" then
        pcall(saveUiConfig)
    end
    return Screens, changed
end

function refreshScreens()
    if type(peripheral) ~= "table" then return Screens end
    if type(state) ~= "table" then return Screens end
    return (refreshScreenRoles())
end

function markScreenDirty(role)
    if type(state) ~= "table" then return end
    if type(state.screenDirty) ~= "table" then state.screenDirty = {} end
    if not role or role == "all" then
        local any = false
        if Screens and type(Screens.displays) == "table" then
            for _, e in ipairs(Screens.displays) do
                if e.role then state.screenDirty[e.role] = true; any = true end
            end
        end
        if not any then
            state.screenDirty.primary = true
            state.screenDirty.secondary = true
        end
    else
        local resolved = resolveScreenRoleRef(role) or role
        state.screenDirty[resolved] = true
    end
    state.dirty = true
end

function markWindowDirty(id)
    if type(state) ~= "table" then return end
    if type(state.winDirty) ~= "table" then state.winDirty = {} end
    if id then
        state.winDirty[id] = true
        local r = state.winRects and state.winRects[id]
        if type(r) == "table" then
            markRectDirty(r, 2)
        else
            markScreenDirty("all")
        end
    else
        markScreenDirty("all")
    end
end

-- Общая перерисовка после обычного ввода: primary + экраны с видимыми окнами
function markInteractionDirty()
    if type(state) ~= "table" then return end
    markScreenDirty("primary")
    if type(Screens) ~= "table" or type(Screens.displays) ~= "table" then return end
    if state.video and state.video.fullscreen then
        markScreenDirty("all")
        return
    end
    if state.activeWin and state.winRects and state.winRects[state.activeWin] then
        markRectDirty(state.winRects[state.activeWin], 2)
    end
    for _, id in ipairs(state.openWins or {}) do
        if not (state.minimized and state.minimized[id]) and state.winRects and state.winRects[id] then
            markRectDirty(state.winRects[id], 2)
        end
    end
end

function saveScreenConfig()
    pcall(saveBaseConfig)
    pcall(saveUiConfig)
end
saveDisplayConfig = saveScreenConfig

function getDisplayByRef(ref)
    if not Screens then return nil end
    if type(ref) == "table" then
        if ref.name and ref.kind then return ref end
        if ref.role and Screens.byRole then return Screens.byRole[ref.role] end
        return nil
    end
    local role = resolveScreenRoleRef(ref)
    if role and Screens.byRole then return Screens.byRole[role] end
    return nil
end

function displayAtCell(dx, dy)
    for _, e in ipairs(Screens.displays or {}) do
        if e.kind == "gpu" and e.dx == dx and e.dy == dy then return e end
    end
    return nil
end

function selectedDisplay()
    if not Screens then return nil end
    local sel = state and state.screenSelected or nil
    local dispObj = sel and getDisplayByRef(sel) or nil
    if dispObj then return dispObj end
    return Screens.secondary or Screens.primary
end

function selectScreen(ref)
    local obj = getDisplayByRef(ref)
    if not obj then return false end
    if state then state.screenSelected = obj.num end
    markScreenDirty("all")
    return obj
end

function setDisplaySlot(displayRef, dx, dy, silent)
    local obj = (type(displayRef) == "table") and displayRef or getDisplayByRef(displayRef)
    if not obj or obj.kind ~= "gpu" then return false end
    dx = clampGridCoord(dx, obj.dx or 0)
    dy = clampGridCoord(dy, obj.dy or 0)
    if dx == obj.dx and dy == obj.dy then return false end
    local other = displayAtCell(dx, dy)
    if other and other ~= obj then
        local ox, oy = obj.dx or 0, obj.dy or 0
        other.dx, other.dy = ox, oy
        if state and type(state.screenSlots) == "table" then
            state.screenSlots[other.name] = { dx = ox, dy = oy }
        end
    end
    obj.dx, obj.dy = dx, dy
    if state and type(state.screenSlots) == "table" then
        state.screenSlots[obj.name] = { dx = dx, dy = dy }
    end
    if state then
        if Screens.secondary then
            state.secondarySlot = { dx = Screens.secondary.dx or 0, dy = Screens.secondary.dy or 0 }
        elseif Screens.secondary == obj or obj.num == 2 then
            state.secondarySlot = { dx = dx, dy = dy }
        end
        state.screenSelected = obj.num
    end
    -- Слоты изменились — сразу пересчитываем глобальные viewport'ы экранов
    if Screens and type(Screens.displays) == "table" then
        computeVirtualViewports(Screens.displays, Screens.primary)
    end
    markScreenDirty("all")
    if not silent then saveScreenConfig() end
    return true
end

function moveDisplayToCell(displayRef, dx, dy)
    return setDisplaySlot(displayRef, dx, dy, false)
end

function setSecondarySlot(dx, dy)
    local sec = Screens and (Screens.secondary or (Screens.byRole and Screens.byRole["secondary"])) or nil
    if sec and sec.kind == "gpu" then
        return setDisplaySlot(sec, dx, dy, false)
    end
    -- Терминальный/Pocket режим без GPU: сохраняем слот для совместимости
    dx = clampGridCoord(dx, 0)
    dy = clampGridCoord(dy, 0)
    if type(state) ~= "table" then return false end
    local cur = state.secondarySlot or {}
    if cur.dx == dx and cur.dy == dy then return false end
    state.secondarySlot = { dx = dx, dy = dy }
    markScreenDirty("all")
    saveScreenConfig()
    return true
end

function swapPrimarySecondary(targetRef)
    if not Screens or not Screens.displays or #Screens.displays < 2 then return false end
    local p = Screens.primary
    local s = targetRef and getDisplayByRef(targetRef) or selectedDisplay()
    if not p or not s or p == s then
        s = Screens.secondary
    end
    if not p or not s or p == s then return false end
    local oldP = { role = p.role, num = p.num }
    local oldS = { role = s.role, num = s.num }
    p.role, p.num = oldS.role, oldS.num
    s.role, s.num = oldP.role, oldP.num
    Screens.byRole = {}
    for _, e in ipairs(Screens.displays) do
        if e.role then Screens.byRole[e.role] = e end
    end
    Screens.primary = Screens.byRole["primary"] or p
    Screens.secondary = Screens.byRole["secondary"] or nil
    Screens.uiPocket = Screens.primary and Screens.primary.isPocket == true or false
    if type(state) == "table" then
        state.screens = {
            primary = Screens.primary and Screens.primary.name or nil,
            secondary = Screens.secondary and Screens.secondary.name or nil,
        }
        if Screens.secondary then
            state.secondarySlot = { dx = Screens.secondary.dx or 0, dy = Screens.secondary.dy or 0 }
        end
    end
    markScreenDirty("all")
    saveScreenConfig()
    return true
end

function makeSelectedPrimary()
    local sel = selectedDisplay()
    if not sel or not Screens.primary or sel == Screens.primary then return false end
    return swapPrimarySecondary(sel)
end

function startScreenIdentify()
    local now = os.clock()
    state.screenIdentifyStart = now
    state.screenIdentifyUntil = now + 3.0
    state.identifyUntil = state.screenIdentifyUntil
    Screens.identifyUntil = state.screenIdentifyUntil
    markScreenDirty("all")
    return true
end

function screenIdentifyActive()
    local untilT = tonumber(state.screenIdentifyUntil) or 0
    return untilT > 0 and os.clock() < untilT - 0.02
end

function screenNumberForRole(role)
    local resolved = resolveScreenRoleRef(role) or role
    local obj = Screens and Screens.byRole and Screens.byRole[resolved]
    if obj and obj.num then return obj.num end
    if role == "secondary" then return 2 end
    return 1
end

function drawIdentifyCard(th, role)
    local num = tostring(screenNumberForRole(role))
    local size = sp(54)
    local x = W - size - sp(10)
    local y = H - size - sp(12)
    if y < 0 then y = 0 end
    drawBox(x, y, size, size, sp(7), { 22, 18, 16 }, true)
    drawBox(x, y, size, size, sp(7), { 255, 80, 0 }, false)
    drawBox(x + sp(4), y + sp(4), size - sp(8), size - sp(8), sp(5), { 255, 80, 0 }, true)
    drawCenteredLabel(num, x + size / 2, y + math.floor(size * 0.18), { 22, 18, 16 }, 24, "bold")
end

function screenNameForRole(role)
    local resolved = resolveScreenRoleRef(role) or role
    local obj = Screens and Screens.byRole and Screens.byRole[resolved]
    if obj then return obj.name end
    if role == "secondary" then
        return state.screens and state.screens.secondary or (Screens.secondary and Screens.secondary.name) or "secondary"
    end
    return state.screens and state.screens.primary or (Screens.primary and Screens.primary.name) or "primary"
end

-- Перенос окна между экранами больше не нужен: окна живут в едином глобальном
-- пространстве и рисуются на всех пересекаемых экранах (viewport clipping).
function tryTransferWindowDrag(d, cx, cy, r)
    return false
end

-- Касание текстового монитора больше не используется для графического рендера
function handleMonitorTouch(side, x, y)
    return false
end

-- Завершение drag для ячейки сетки экранов
function updateScreenGridDrag(d, cx, cy)
    if not d or d.mode ~= "screen_slot" then return false end
    local g = d.grid
    if not g then return false end
    local col = clamp(math.floor((cx - g.x) / math.max(1, g.cell + g.gap)), 0, 2) - 1
    local row = clamp(math.floor((cy - g.y) / math.max(1, g.cell + g.gap)), 0, 2) - 1
    local obj = d.displayName and getDisplayByRef(d.displayName) or selectedDisplay()
    if not obj then return false end
    if col == obj.dx and row == obj.dy then return false end
    if col == 0 and row == 0 and displayAtCell(0, 0) and displayAtCell(0, 0) ~= obj then return false end
    return setDisplaySlot(obj, col, row, true)
end

-- Полная очистка всех GPU-экранов и текстовых мониторов при выключении/terminate
function cleanupAllDisplays()
    local cleared = {}
    local function clearGpuContext(gpuObj, handle)
        if type(gpuObj) ~= "table" then return end
        pcall(function()
            if type(gpuObj.clear) == "function" then gpuObj.clear(handle, 0, 0, 0) end
        end)
        pcall(function()
            if type(gpuObj.updateDisplay) == "function" then gpuObj.updateDisplay(handle) end
        end)
    end
    -- Все известные дисплеи из текущего реестра
    for _, obj in ipairs(Screens and Screens.displays or {}) do
        if obj.kind == "gpu" and obj.gpu then
            clearGpuContext(obj.gpu, obj.disp)
            if obj.buffer then obj.buffer.frames = 0 end
            cleared[obj.gpu] = true
        end
    end
    -- Все найденные GPU-периферии (включая те, что не попали в лимит 5)
    local function clearWholeGpu(gpuObj)
        if type(gpuObj) ~= "table" then return end
        pcall(function()
            if type(gpuObj.clearAllDisplays) == "function" then gpuObj.clearAllDisplays() end
        end)
        cleared[gpuObj] = true
    end
    if rawGpu ~= nil and not isTermBridge then
        pcall(function()
            if type(rawGpu.clearAllDisplays) == "function" then rawGpu.clearAllDisplays() end
        end)
    end
    local okS, sources = pcall(discoverGpuSources)
    if okS and type(sources) == "table" then
        for _, src in ipairs(sources) do
            local gpuObj = src.gpu
            if type(gpuObj) == "table" then
                pcall(function()
                    if type(gpuObj.clearAllDisplays) == "function" then gpuObj.clearAllDisplays() end
                end)
                local okH, handles = pcall(enumerateGpuHandles, src)
                if okH and type(handles) == "table" then
                    for _, h in ipairs(handles) do clearGpuContext(gpuObj, h) end
                end
            end
        end
    end
    -- Очищаем ВСЕ подключённые текстовые мониторы в чёрный цвет
    local black = (type(colors) == "table" and colors.black) or 32768
    for _, name in ipairs(peripheralNameList()) do
        local typ = nil
        pcall(function()
            if type(peripheral) == "table" and type(peripheral.getType) == "function" then
                typ = peripheral.getType(name)
            end
        end)
        local low = tostring(typ or ""):lower()
        if low:find("monitor", 1, true) then
            local did = false
            local okW, wrapped = pcall(function()
                if type(peripheral) == "table" and type(peripheral.wrap) == "function" then
                    return peripheral.wrap(name)
                end
            end)
            if okW and type(wrapped) == "table" then
                if type(wrapped.setBackgroundColor) == "function" then
                    pcall(wrapped.setBackgroundColor, black); did = true
                end
                if type(wrapped.setCursorPos) == "function" then pcall(wrapped.setCursorPos, 1, 1) end
                if type(wrapped.clear) == "function" then pcall(wrapped.clear); did = true end
            end
            if not did and type(peripheral) == "table" and type(peripheral.call) == "function" then
                pcall(peripheral.call, name, "setBackgroundColor", black)
                pcall(peripheral.call, name, "setCursorPos", 1, 1)
                pcall(peripheral.call, name, "clear")
            end
        end
    end
    if isTermBridge or rawGpu == nil then
        pcall(function()
            if type(term) == "table" then
                if term.setBackgroundColor then term.setBackgroundColor(black) end
                if term.clear then term.clear() end
                if term.setCursorPos then term.setCursorPos(1, 1) end
            end
        end)
    end
    return true
end

-- Штатное завершение / reboot: сначала мгновенно сохраняем редстоун, затем очищаем экраны.
-- Защита от рекурсии — флаг RedstoneState._inPower в модуле redstone_state.
if type(os) == "table" then
    local _axisOrigReboot = os.reboot
    local _axisOrigShutdown = os.shutdown
    local _axisInPowerWrapper = false
    if type(_axisOrigReboot) == "function" then
        os.reboot = function(...)
            if not _axisInPowerWrapper then
                _axisInPowerWrapper = true
                if type(RedstoneState) == "table" and type(RedstoneState.saveNow) == "function" then
                    pcall(RedstoneState.saveNow, false)
                end
                pcall(cleanupAllDisplays)
                _axisInPowerWrapper = false
            end
            return _axisOrigReboot(...)
        end
    end
    if type(_axisOrigShutdown) == "function" then
        os.shutdown = function(...)
            if not _axisInPowerWrapper then
                _axisInPowerWrapper = true
                if type(RedstoneState) == "table" and type(RedstoneState.saveNow) == "function" then
                    pcall(RedstoneState.saveNow, false)
                end
                pcall(cleanupAllDisplays)
                _axisInPowerWrapper = false
            end
            return _axisOrigShutdown(...)
        end
    end
end

-- ===== GPU-режим (наличие GPU и переключатель) + renderEnabled / Display Sleep =====
function detectGpuAvailable()
    return gpuHardwarePresent() == true
end

function refreshGpuAvailability()
    if type(state) ~= "table" then return false end
    local prev = state.gpuAvailable
    local avail = detectGpuAvailable() == true
    state.gpuAvailable = avail
    if not avail then
        if not state.gpuForcedOff then
            state._gpuSavedBeforeForced = (state.gpuEnabled ~= false)
        end
        state.gpuEnabled = false
        state.gpuForcedOff = true
    else
        if prev == false and state.gpuForcedOff then
            if type(state._gpuSavedBeforeForced) == "boolean" then
                state.gpuEnabled = state._gpuSavedBeforeForced
            else
                state.gpuEnabled = true
            end
            state._gpuSavedBeforeForced = nil
        end
        if state.gpuEnabled == nil then state.gpuEnabled = true end
        state.gpuForcedOff = false
    end
    return prev ~= avail
end

-- Пользовательская настройка GPU для сохранения в конфиг (не принудительный false без GPU)
function gpuEnabledPreference()
    if type(state) ~= "table" then return true end
    if state.gpuAvailable ~= true and type(state._gpuSavedBeforeForced) == "boolean" then
        return state._gpuSavedBeforeForced
    end
    return state.gpuEnabled ~= false
end

function gpuModeEnabled()
    if type(state) ~= "table" then return false end
    if state.gpuAvailable == nil then refreshGpuAvailability() end
    return (not isTermBridge) and backendMode == "gpu"
        and state.gpuAvailable == true and state.gpuEnabled ~= false and pocket == nil
end

function currentBackendName()
    return (isTermBridge or backendMode == "term") and "term" or "gpu"
end

function desiredBackendName()
    if pocket ~= nil then return "term" end
    if type(state) == "table" and state.gpuAvailable == true and state.gpuEnabled ~= false then return "gpu" end
    return "term"
end

function refreshRawGpuRef()
    if type(peripheral) ~= "table" or type(peripheral.find) ~= "function" then return rawGpu end
    for _, kind in ipairs({ "directgpu", "gpu", "display" }) do
        local ok, obj = pcall(peripheral.find, kind)
        if ok and obj ~= nil then rawGpu = obj; return rawGpu end
    end
    return rawGpu
end

function clearGpuBuffersOnce()
    local done = {}
    for _, obj in ipairs((Screens and Screens.displays) or {}) do
        if obj.kind == "gpu" and obj.gpu then
            local key = tostring(obj.disp) .. ":" .. tostring(obj.name)
            if not done[key] then
                done[key] = true
                pcall(function() obj.gpu.clear(obj.disp, 0, 0, 0) end)
                pcall(function() obj.gpu.updateDisplay(obj.disp) end)
            end
        end
    end
    if type(state) == "table" then state._gpuClearedOnLeave = os.clock() end
end

function switchToTermBackend()
    if currentBackendName() == "term" then return false end
    -- Один раз очищаем старый буфер/слой GPU и больше не трогаем gpu.*
    pcall(clearGpuBuffersOnce)
    GPUView.raw = nil
    GPUView.active = false
    GpuRaw = nil
    gpu = DisabledGpu
    disp = nil
    isTermBridge = true
    backendMode = "term"
    displayMode = "term"
    if InputAdapter then InputAdapter:clear() end
    if type(state) == "table" then state._switchingBackend = true end
    pcall(refreshScreens)
    if type(state) == "table" then state._switchingBackend = nil end
    if TermBackend then TermBackend:refreshTargets(); local p = Screens.primary; if p and p.surf then TermBackend:setActive(p.surf) end end
    return true
end

function switchToGpuBackend()
    if currentBackendName() == "gpu" then return false end
    refreshRawGpuRef()
    if rawGpu == nil or not activateGpuBackendHardware() then return false end
    isTermBridge = false
    backendMode = "gpu"
    displayMode = "gpu"
    if InputAdapter then InputAdapter:clear() end
    if type(state) == "table" then state._switchingBackend = true end
    pcall(refreshScreens)
    if type(state) == "table" then state._switchingBackend = nil end
    for _, d in ipairs((Screens and Screens.displays) or {}) do
        if d.kind == "gpu" and d.gpu then
            pcall(function()
                if type(d.gpu.enableMouseEvents) == "function" then d.gpu.enableMouseEvents(d.disp, true) end
                if type(d.gpu.enableDeltaMode) == "function" then d.gpu.enableDeltaMode(d.disp, true) end
            end)
        end
    end
    return true
end

function syncBackendToConfig()
    local want = desiredBackendName()
    local cur = currentBackendName()
    if want == cur then return false end
    local switched = false
    if want == "term" then
        switched = switchToTermBackend()
    else
        switched = switchToGpuBackend()
    end
    if switched and type(state) == "table" then state.dirty = true end
    return switched
end

Backend = {}
function Backend.mode() return currentBackendName() end
function Backend.isGpu() return currentBackendName() == "gpu" end
function Backend.getMonitors()
    if currentBackendName() == "term" then return TermBackend:getMonitors() end
    return (Screens and Screens.displays) or {}
end
function Backend.getSize(surface)
    if currentBackendName() == "term" then
        local s = TermBackend:getSurface(surface and surface.surf or surface)
        if not s then return 0, 0, 0, 0 end
        return s.tw * 6, s.th * 9, s.tw, s.th
    end
    local d = surface or (Screens and Screens.primary)
    if d then return tonumber(d.W) or W, tonumber(d.H) or H, tonumber(d.tw) or blocksW, tonumber(d.th) or blocksH end
    return W, H, blocksW, blocksH
end
function Backend.activate(surface)
    if currentBackendName() == "term" then
        TermBackend:setActive(surface and (surface.surf or surface) or nil)
    end
end
function Backend.clear(surface, r, g, b)
    if currentBackendName() == "term" then
        TermBackend:setActive(surface and (surface.surf or surface) or TermBackend.active)
        return TermBackend:clear(r, g, b)
    end
    local rawDisp = surface and surface.disp or disp
    pcall(gpu.clear, rawDisp, r, g, b)
    return true
end
function Backend.rect(surface, x, y, w, h, r, g, b)
    if currentBackendName() == "term" then
        if surface then TermBackend:setActive(surface.surf or surface) end
        return TermBackend:rect(x, y, w, h, r, g, b)
    end
    local rawDisp = surface and surface.disp or disp
    pcall(gpu.fillRect, rawDisp, x, y, w, h, r, g, b)
    return true
end
function Backend.text(surface, txt, x, y, r, g, b, font, size, style)
    if currentBackendName() == "term" then
        if surface then TermBackend:setActive(surface.surf or surface) end
        return TermBackend:text(txt, x, y, r, g, b)
    end
    local rawDisp = surface and surface.disp or disp
    pcall(gpu.drawText, rawDisp, txt, x, y, r, g, b, font or activeFont, size or 9, style or "regular")
    return true
end
function Backend.blit(surface, text, fg, bg, x, y)
    if currentBackendName() == "term" then
        if surface then TermBackend:setActive(surface.surf or surface) end
        return TermBackend:blit(text, fg, bg, x, y)
    end
    return false
end
function Backend.icon(surface, name, cx, cy, size, r, g, b, bg)
    if currentBackendName() == "term" then
        if surface then TermBackend:setActive(surface.surf or surface) end
        local col = { r or 255, g or 80, b or 0 }
        return TermBackend:icon(name, cx, cy, size, col[1], col[2], col[3])
    end
    if type(Icons) == "table" and type(Icons.drawGpu) == "function" then
        return Icons.drawGpu(name, cx, cy, size, { r or 255, g or 80, b or 0 }, bg)
    end
    return false
end
function Backend.present(surface)
    if currentBackendName() == "term" then
        local s = surface and (surface.surf or surface) or nil
        return TermBackend:present(s)
    end
    local d = surface and surface.disp or disp
    pcall(gpu.updateDisplay, d)
    return true
end

function applyGpuModeVisualChange()
    pcall(syncBackendToConfig)
    terrainCaches = {}
    terrainCache = nil
    cachedW, cachedH = 0, 0
    if type(invalidateWallpaperCache) == "function" then pcall(invalidateWallpaperCache) end
    if type(PixelPlayer) == "table" and type(PixelPlayer.invalidateRenderCache) == "function" then
        pcall(PixelPlayer.invalidateRenderCache)
    end
    if type(markScreenDirty) == "function" then pcall(markScreenDirty, "all") end
    if type(state) == "table" then state.dirty = true end
end

function toggleGpuMode()
    refreshGpuAvailability()
    if not state.gpuAvailable then
        state.gpuEnabled = false
        return false
    end
    state.gpuEnabled = not (state.gpuEnabled ~= false)
    state.gpuForcedOff = false
    state._gpuSavedBeforeForced = nil
    state.lastUserActivity = os.clock()
    applyGpuModeVisualChange()
    if type(saveUiConfig) == "function" then pcall(saveUiConfig, true) end
    return state.gpuEnabled == true
end

function computeRenderEnabled()
    if type(state) ~= "table" then return true end
    return not (state.renderSleepDetector or state.renderSleepIdle or state.renderSleepRemote)
end

function wakeFullRenderNow()
    if type(state) ~= "table" then return end
    state.renderWakePending = true
    state.dirty = true
    if type(markScreenDirty) == "function" then pcall(markScreenDirty, "all") end
    if type(PixelPlayer) == "table" and type(PixelPlayer.invalidateRenderCache) == "function" then
        pcall(PixelPlayer.invalidateRenderCache)
    end
end

function setRenderEnabled(should)
    should = should == true
    local was = renderEnabled == true
    if type(state) == "table" then state.renderEnabled = should end
    renderEnabled = should
    if should and not was then
        wakeFullRenderNow()
    elseif not should and was then
        if type(state) == "table" then state.dirty = true end
    end
    return should ~= was
end

function updateRenderSleepFlags()
    return setRenderEnabled(computeRenderEnabled())
end

function noteUserActivity(now)
    if type(state) ~= "table" then return false end
    now = tonumber(now) or os.clock()
    state.lastUserActivity = now
    local changed = false
    if state.renderSleepIdle then state.renderSleepIdle = false; changed = true end
    if state.renderSleepRemote then state.renderSleepRemote = false; changed = true end
    if changed then
        updateRenderSleepFlags()
        return true
    end
    return false
end

function peripheralTypeOfName(name)
    local typ = nil
    pcall(function()
        if type(peripheral) == "table" and type(peripheral.getType) == "function" then
            typ = peripheral.getType(name)
        end
    end)
    return tostring(typ or ""):lower()
end

function detectorHasApi(name)
    local low = peripheralTypeOfName(name)
    local typeMatch = (low:find("player", 1, true) and (low:find("detector", 1, true) or low:find("sensor", 1, true)))
        or low == "playerdetector" or low == "player_detector"
    if not typeMatch then return false end
    if type(peripheral) == "table" and type(peripheral.getMethods) == "function" then
        local ok, list = pcall(peripheral.getMethods, name)
        if ok and type(list) == "table" and #list > 0 then
            for _, m in ipairs(list) do
                local mn = tostring(m):lower()
                if mn == "getplayersinrange" or mn == "isplayersinrange" or mn == "getplayers" or mn == "getonlineplayers" then
                    return true
                end
            end
            return false
        end
    end
    return true
end

function callDetectorApi(name, method, ...)
    if type(peripheral) == "table" and type(peripheral.call) == "function" then
        local ok, res = pcall(peripheral.call, name, method, ...)
        if ok then return true, res end
    end
    if type(peripheral) == "table" and type(peripheral.wrap) == "function" then
        local okW, obj = pcall(peripheral.wrap, name)
        if okW and type(obj) == "table" and type(obj[method]) == "function" then
            local ok, res = pcall(obj[method], ...)
            if ok then return true, res end
        end
    end
    return false, nil
end

function checkPlayerDetector()
    for _, name in ipairs(peripheralNameList()) do
        if detectorHasApi(name) then
            local known, any = false, false
            local ok1, res1 = callDetectorApi(name, "isPlayersInRange", 15)
            if ok1 and type(res1) == "boolean" then known, any = true, res1 end
            if not known then
                local ok2, res2 = callDetectorApi(name, "getPlayersInRange", 15)
                if ok2 then
                    known = true
                    if type(res2) == "table" then
                        any = (#res2 > 0) or (next(res2) ~= nil)
                    elseif type(res2) == "number" then any = res2 > 0
                    elseif type(res2) == "boolean" then any = res2
                    elseif type(res2) == "string" then any = res2 ~= "" end
                end
            end
            if not known then
                local ok3, res3 = callDetectorApi(name, "getOnlinePlayers")
                if ok3 and type(res3) == "table" then known, any = true, ((#res3 > 0) or (next(res3) ~= nil)) end
            end
            return true, known and any or false, name
        end
    end
    return false, false, nil
end

function tickRenderSleep(now)
    if type(state) ~= "table" then return false end
    now = tonumber(now) or os.clock()
    local changed = false
    if state.playerDetectorCheckAt == nil or now >= state.playerDetectorCheckAt then
        state.playerDetectorCheckAt = now + 2.0
        local present, any, name = checkPlayerDetector()
        state.playerDetectorPresent = present
        state.playersNearby = any
        state.playerDetectorName = name
        local sleep = present and not any
        if state.renderSleepDetector ~= sleep then
            state.renderSleepDetector = sleep
            changed = true
        end
    end
    local idleSec = tonumber(state.renderIdleSec) or 0
    local sleepIdle = idleSec > 0 and (now - (tonumber(state.lastUserActivity) or now)) >= idleSec
    if state.renderSleepIdle ~= sleepIdle then
        state.renderSleepIdle = sleepIdle
        changed = true
    end
    if changed then
        updateRenderSleepFlags()
        return true
    end
    return false
end

function syncExternalRenderEnabled()
    if type(state) ~= "table" then return false end
    if renderEnabled ~= state.renderEnabled then
        if renderEnabled == true then
            if computeRenderEnabled() then
                state.renderEnabled = true
                wakeFullRenderNow()
            else
                renderEnabled = false
                state.renderEnabled = false
            end
        else
            state.renderEnabled = false
        end
        return true
    end
    return false
end

function handleRenderRemoteMessage(sender, message, protocol)
    local cmd = nil
    if type(message) == "string" then
        cmd = (message:gsub("^%s+", ""):gsub("%s+$", ""))
    elseif type(message) == "table" then
        cmd = message.command or message.cmd or message.type or message.action or message[1]
    end
    if cmd == nil then return false end
    local low = tostring(cmd):lower()
    if low == "render_sleep" or low == "/render_sleep" then
        state.renderSleepRemote = true
        state.renderSleepRemoteBy = sender
        updateRenderSleepFlags()
        return true
    elseif low == "render_wake" or low == "/render_wake" or low == "render_enable" or low == "render_on" then
        state.renderSleepRemote = false
        state.renderSleepIdle = false
        state.lastUserActivity = os.clock()
        updateRenderSleepFlags()
        return true
    elseif low == "render_status" or low == "/render_status" then
        if type(rednet) == "table" and type(rednet.send) == "function" and sender ~= nil then
            pcall(rednet.send, sender, "render:" .. (renderEnabled and "on" or "off"), "axis_render")
        end
        return true
    end
    return false
end

-- ===== PhotoCraft: палитра, RGB/HEX Color Picker (оба режима) =====
PC_BASE_PALETTE = {
    { 255, 80,  0   }, -- 1: Signature Orange (#FF5000)
    { 246, 241, 238 }, -- 2: White
    { 18,  16,  20  }, -- 3: Black
    { 239, 68,  68  }, -- 4: Red
    { 16,  185, 129 }, -- 5: Emerald
    { 59,  130, 246 }, -- 6: Blue
    { 245, 158, 11  }, -- 7: Yellow
    { 168, 85,  247 }, -- 8: Purple
}

-- Имена стандартных цветов CC в порядке hex-кодов term.blit 0..f
PC_TERM_COLOR_NAMES = {
    "white", "orange", "magenta", "lightBlue", "yellow", "lime", "pink", "gray",
    "lightGray", "cyan", "purple", "blue", "brown", "green", "red", "black",
}

function pcHexColor(r, g, b)
    return string.format("#%02X%02X%02X",
        clamp(math.floor(tonumber(r) or 0), 0, 255),
        clamp(math.floor(tonumber(g) or 0), 0, 255),
        clamp(math.floor(tonumber(b) or 0), 0, 255))
end

function pcTermHexCode(index)
    return string.format("%x", (math.max(1, math.floor(tonumber(index) or 1)) - 1) % 16)
end

function pcTermColorSlot(index)
    local pos = ((math.max(1, math.floor(tonumber(index) or 1)) - 1) % 16) + 1
    local name = PC_TERM_COLOR_NAMES[pos]
    if type(colors) == "table" and colors[name] ~= nil then return colors[name] end
    return pos - 1
end

function getPcPalette()
    if type(state.pcPalette) ~= "table" then state.pcPalette = {} end
    for i = 1, #PC_BASE_PALETTE do
        local c = state.pcPalette[i]
        if type(c) ~= "table" or type(c[1]) ~= "number" or type(c[2]) ~= "number" or type(c[3]) ~= "number" then
            local b = PC_BASE_PALETTE[i]
            state.pcPalette[i] = { b[1], b[2], b[3] }
        end
    end
    return state.pcPalette
end

-- Применение палитры PhotoCraft к слотам терминала CC:Tweaked
function applyPcTermPalette(extraPreview)
    if type(term) ~= "table" then return false end
    local setColour = term.setPaletteColour or term.setPaletteColor
    if type(setColour) ~= "function" then return false end
    local pal = getPcPalette()
    for i = 1, #pal do
        local col = pal[i]
        local slot = pcTermColorSlot(i)
        pcall(setColour, slot,
            clamp(tonumber(col[1]) or 0, 0, 255) / 255,
            clamp(tonumber(col[2]) or 0, 0, 255) / 255,
            clamp(tonumber(col[3]) or 0, 0, 255) / 255)
    end
    if extraPreview and type(extraPreview) == "table" then
        -- Отдельный слот для превью в Color Picker (не пересекается с палитрой, если она < 16)
        if #pal < 13 then
            local slot = pcTermColorSlot(13)
            pcall(setColour, slot,
                clamp(tonumber(extraPreview[1]) or 0, 0, 255) / 255,
                clamp(tonumber(extraPreview[2]) or 0, 0, 255) / 255,
                clamp(tonumber(extraPreview[3]) or 0, 0, 255) / 255)
        end
    else
        -- Явно применяем выбранный цвет к слоту текущей палитры последним
        local cur = clamp(tonumber(state.pcColorIdx) or 1, 1, #pal)
        local col = pal[cur]
        if col then
            pcall(setColour, pcTermColorSlot(cur),
                clamp(tonumber(col[1]) or 0, 0, 255) / 255,
                clamp(tonumber(col[2]) or 0, 0, 255) / 255,
                clamp(tonumber(col[3]) or 0, 0, 255) / 255)
        end
    end
    return true
end

function mixColor(c1, c2, t)
    return {
        math.floor(c1[1] + (c2[1] - c1[1]) * t),
        math.floor(c1[2] + (c2[2] - c1[2]) * t),
        math.floor(c1[3] + (c2[3] - c1[3]) * t)
    }
end

-- ===== Батарея статус-бара: единая отрисовка во всех состояниях =====
function getBatteryPct()
    local p = tonumber(state.batteryPct)
    if not p then p = 100 end
    return clamp(p, 0, 100)
end

function batteryColor(th, pct)
    if pct <= 20 then
        if state.light then return { 190, 40, 40 } end
        return { 239, 68, 68 }
    end
    return th.accent
end

-- Единая иконка батареи: контур + носик + заливка пропорционально заряду.
-- Используется на экране блокировки, рабочем столе, в меню «Пуск» и в окнах.
function drawBatteryIcon(x, y, w, h, pct, th)
    pct = clamp(tonumber(pct) or 100, 0, 100)
    local ix, iy = math.floor(x), math.floor(y)
    local iw, ih = math.max(8, math.floor(w)), math.max(6, math.floor(h))
    local rad = math.max(2, math.floor(ih * 0.28))
    drawBox(ix, iy, iw, ih, rad, th.fg, false)
    local nw = math.max(2, math.floor(iw * 0.13))
    local nh = math.max(3, math.floor(ih * 0.44))
    drawBox(ix + iw + 1, iy + math.floor((ih - nh) / 2), nw, nh, math.max(1, math.floor(nw / 2)), th.fg, true)
    local pad = math.max(2, math.floor(ih * 0.18))
    local inW, inH = iw - pad * 2, ih - pad * 2
    if inW <= 0 or inH <= 0 or pct <= 0 then return end
    local fillW = math.floor(inW * pct / 100 + 0.5)
    if fillW < 1 then fillW = 1 end
    if fillW > inW then fillW = inW end
    drawBox(ix + pad, iy + pad, fillW, inH, math.max(1, math.floor(inH * 0.25)), batteryColor(th, pct), true)
end

function formatClock()
    local raw = os.time()
    local hours = math.floor(raw) % 24
    local mins = math.floor((raw - math.floor(raw)) * 60) % 60
    if state.use24h then
        return string.format("%02d:%02d", hours, mins)
    else
        local suffix = (hours >= 12) and "PM" or "AM"
        local h12 = hours % 12
        if h12 == 0 then h12 = 12 end
        return string.format("%d:%02d %s", h12, mins, suffix)
    end
end

function getRealDateParts()
    if not os.epoch then return nil end
    local ok, ms = pcall(os.epoch, "utc")
    if not ok or type(ms) ~= "number" then return nil end
    local secs = math.floor(ms / 1000)
    local days = math.floor(secs / 86400)
    local wday = ((days % 7) + 4) % 7 + 1 -- 1 января 1970 — четверг
    -- civil_from_days (Howard Hinnant)
    local z = days + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local y = yoe + era * 400
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local d = doy - math.floor((153 * mp + 2) / 5) + 1
    local m = mp + (mp < 10 and 3 or -9)
    if m <= 2 then y = y + 1 end
    return { wday = wday, day = d, month = m, year = y }
end

-- Номер игрового дня как в отладке Minecraft (F3): os.day() в CC 1-based, F3 0-based
function gameDayNumber()
    local d = tonumber(os.day())
    if not d then return 0 end
    return math.max(0, math.floor(d) - 1)
end

-- Дата на языке интерфейса (модуль design)
function formatDateRu()
    local p = getRealDateParts()
    if p then return Design.dateRu(p) end
    return "День " .. tostring(gameDayNumber())
end

function formatDateEn()
    local p = getRealDateParts()
    if p then return Design.dateEn(p) end
    return "Day " .. tostring(gameDayNumber())
end

-- Локализованная дата: русская или английская в зависимости от языка ОС
function formatDateLocalized()
    local p = getRealDateParts()
    if p then
        return Design.formatDate(p, Design.getLanguage())
    end
    return (Design.getLanguage() == "en" and "Day " or "День ") .. tostring(gameDayNumber())
end

function getCleanWeather()
    local ok, w = pcall(gpu.getWeather)
    if not ok or w == nil then return "Clear" end
    if type(w) == "string" then return w end
    if type(w) == "table" then
        if w.isThundering or w.thundering then return "Thunder" end
        if w.isRaining or w.raining then return "Rain" end
        if type(w.weather) == "string" then return w.weather end
        if type(w.state) == "string" then return w.state end
        if type(w.type) == "string" then return w.type end
    end
    return "Clear"
end

function formatBiomeName(raw)
    if type(raw) == "table" then
        raw = raw.biome or raw.name or raw.id or raw[1]
    end
    if type(raw) ~= "string" or raw == "" or raw == "Unknown" then return nil end
    local short = raw:gsub("^minecraft:", ""):gsub("_", " ")
    return short:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b:lower() end)
end

function getCleanBiome()
    local candidates = {}
    local ok1, b1 = pcall(gpu.getBiomeAt)
    if ok1 then candidates[#candidates + 1] = formatBiomeName(b1) end
    local ok2, b2 = pcall(gpu.getBiomeAt, disp)
    if ok2 then candidates[#candidates + 1] = formatBiomeName(b2) end
    if gps and gps.locate then
        local gx, gy, gz = gps.locate(0.05)
        if gx and gy and gz then
            local ok3, b3 = pcall(gpu.getBiomeAt, math.floor(gx), math.floor(gy), math.floor(gz))
            if ok3 then candidates[#candidates + 1] = formatBiomeName(b3) end
        end
    end
    for _, name in ipairs(candidates) do
        if name then return name end
    end
    return "Overworld"
end

-- Редстоун-компаратор
function readAnalogSide(side)
    if redstone.getAnalogInput then
        local ok, val = pcall(redstone.getAnalogInput, side)
        if ok and type(val) == "number" then return val end
    end
    return redstone.getInput(side) and 15 or 0
end

function writeAnalogSide(side, val)
    val = clamp(math.floor(val or 0), 0, 15)
    if redstone.setAnalogOutput then
        local ok = pcall(redstone.setAnalogOutput, side, val)
        if ok then return end
    end
    redstone.setOutput(side, val > 0)
end

function syncRedstoneGate()
    local inVal = readAnalogSide(state.rsInSide)
    state.rsLastIn = inVal
    if state.rsGatePass then
        state.rsLastOut = inVal
        writeAnalogSide(state.rsOutSide, inVal)
    else
        state.rsLastOut = readAnalogSide(state.rsOutSide)
    end
end

-- Communication module: modems, radio/global chat, HTTP World/Game bridge
Communication = assert(loadAxisModule("communication"), "Missing axis/communication.lua")

attachedModems = {}
knownModemSides = {}
hasWirelessModem = false
-- (global) local comm

function refreshModems()
    local attached, known, wireless = comm.detectModems()
    attachedModems = attached or {}
    knownModemSides = known or {}
    hasWirelessModem = wireless == true
end

-- Игровое время и игровой день для экрана блокировки (24-часовой формат)
function gameTimeStr()
    if textutils and textutils.formatTime then
        local ok, s = pcall(textutils.formatTime, os.time(), true)
        if ok and type(s) == "string" and s ~= "" then return s end
    end
    local raw = os.time()
    local hours = math.floor(raw) % 24
    local mins = math.floor((raw - math.floor(raw)) * 60) % 60
    return string.format("%02d:%02d", hours, mins)
end

-- Единые часы для всех экранов: значение вычисляется один раз за тик главного
-- цикла и одновременно используется при рендере primary и всех secondary.
function sharedClockText()
    if type(state) == "table" and type(state.clockText) == "string" then return state.clockText end
    return formatClock()
end

function sharedGameClockText()
    if type(state) == "table" and type(state.gameClockText) == "string" then return state.gameClockText end
    return gameTimeStr()
end

function updateSharedClock()
    local c = formatClock()
    local g = gameTimeStr()
    if type(state) ~= "table" then return false end
    if state.clockText == nil or state.gameClockText == nil then
        state.clockText = c
        state.gameClockText = g
        return false
    end
    if state.clockText ~= c or state.gameClockText ~= g then
        state.clockText = c
        state.gameClockText = g
        return true
    end
    return false
end

function gameDayText()
    return Design.format("day_label", gameDayNumber())
end

function hasOnlineModemNow()
    if Modules and Modules.hasOnlineModem then
        local ok, online = pcall(Modules.hasOnlineModem)
        if ok and online == true then return true end
    end
    return hasWirelessModem == true
end

-- Громкость звука из Настроек (0..100) применяется ко всем динамикам
function soundVolumeScale(v)
    local vol = tonumber(v)
    if vol == nil then vol = 1.0 end
    local pct = clamp(tonumber(state.soundVolume) or 100, 0, 100)
    return vol * pct / 100
end

-- Лучший динамик: HQ Speakers (если подключён) -> обычный speaker (fallback).
-- Возвращает объект с методами playAudio/playSound/playNote/stop; учитывает
-- state.soundOn и state.soundVolume из настроек.
function getBestSpeaker()
    local raw = nil
    local name = Modules and Modules.speakerName and Modules.speakerName() or nil
    if name then
        if type(peripheral) == "table" and type(peripheral.wrap) == "function" then
            local ok, obj = pcall(peripheral.wrap, name)
            if ok and obj ~= nil then raw = obj end
        end
        if not raw then
            local function call(method, ...)
                local ok, res = Modules.callPeriph(name, method, ...)
                return ok and res ~= false
            end
            raw = {
                playAudio = function(samples, volume) return call("playAudio", samples, volume) end,
                playSound = function(id, volume, pitch) return call("playSound", id, volume, pitch) end,
                playNote = function(inst, volume, pitch) return call("playNote", inst, volume, pitch) end,
                stop = function() return call("stop") end,
            }
        end
    else
        local ok, spk = pcall(peripheral.find, "speaker")
        if ok and spk ~= nil then raw = spk end
    end
    if not raw then return nil end
    if state.soundOn == false then
        return {
            playAudio = function() return true end,
            playSound = function() return true end,
            playNote = function() return true end,
            playRaw = function() return true end,
            stop = function() pcall(raw.stop) return true end,
        }
    end
    local wrap = {
        playAudio = function(samples, volume)
            if raw.playAudio then return raw.playAudio(samples, soundVolumeScale(volume or 1)) end
        end,
        playSound = function(id, volume, pitch)
            if raw.playSound then return raw.playSound(id, soundVolumeScale(volume), pitch) end
        end,
        playNote = function(inst, volume, pitch)
            if raw.playNote then return raw.playNote(inst, soundVolumeScale(volume), pitch) end
        end,
        stop = function()
            if raw.stop then return raw.stop() end
        end,
        raw = raw,
    }
    setmetatable(wrap, { __index = function(_, k) return raw[k] end })
    return wrap
end

comm = Communication.create({
    state = state,
    getDeviceName = function() return deviceName end,
    bridgeConfig = bridgeConfig,
    clamp = clamp,
    utf8Sub = utf8Sub,
    utf8Len = utf8Len,
    utf8Backspace = utf8Backspace,
    getModems = function() return attachedModems, hasWirelessModem end,
    refreshModems = function() refreshModems() end,
    modules = Modules,
    chatBoxName = function() return Modules.chatBoxName() end,
    chatBoxSend = function(text) return Modules.chatBoxSend(text) end,
    chatBoxSendTo = function(text, player) return Modules.chatBoxSendTo(text, player) end,
})
axisChat = comm.axisChat
refreshModems()

pcall(tickBootSpinner)
-- 4. Графические примитивы
MAX_FONT_SIZE = 64

function calcFontSize(sz)
    return math.max(8, math.floor((sz or 11) * scale))
end

function cleanFontStyle(style)
    local st = tostring(style or "regular"):lower()
    if st == "bold" or st == "italic" or st == "bolditalic" or st == "plain" then return st end
    return "plain"
end

-- DirectGPU 1.0.25 (CraftOS 1.9) рисует только ASCII-глифы из своего атласа:
-- кириллица и типографские символы пропадают. Поэтому всегда переводим текст
-- в ASCII (транслит + замена символов), чтобы в игре ничего не исчезало.
function fontSafeText(text)
    local txt = tostring(text or "")
    txt = txt:gsub("—", "-"):gsub("–", "-"):gsub("−", "-")
        :gsub("…", "..."):gsub("«", "\""):gsub("»", "\"")
        :gsub("←", "<-"):gsub("→", "->"):gsub("↑", "^"):gsub("↓", "v")
        :gsub("‹", "<"):gsub("›", ">")
        :gsub("±", "+/-"):gsub("×", "x"):gsub("•", "*"):gsub("’", "'"):gsub("‘", "'")
        :gsub("“", "\""):gsub("”", "\"")
    if txt:find("[\128-\255]") then
        txt = Tactility.translit(txt)
    end
    txt = txt:gsub("[^\32-\126]", "?")
    return txt
end

-- Кириллицу и спецсимволы DirectGPU шрифтом не рисует (атлас только ASCII 32..126),
-- поэтому строки с не-ASCII символами рисует векторный шрифт axis/font.lua.
function drawLabel(text, x, y, col, sz, style)
    local txt = tostring(text or "")
    local size = math.min(MAX_FONT_SIZE, calcFontSize(sz))
    local st = cleanFontStyle(style)
    if not gpuModeEnabled() then
        -- Classic/lightweight режим: один плоский ASCII-проход без векторного шрифта
        local classic = fontSafeText(txt)
        if classic == "" then return false end
        local ix, iy = math.floor(x), math.floor(y)
        local styleList = { st }
        if styleList[1] ~= "plain" then styleList[#styleList + 1] = "plain" end
        for _, sty in ipairs(styleList) do
            local ok, res = pcall(gpu.drawText, disp, classic, ix, iy, col[1], col[2], col[3], activeFont, size, sty)
            if ok and res ~= false then return true end
        end
        return false
    end
    if txt:find("[\128-\255]") then
        local clean = Font.sanitize(txt)
        Font.trace(clean)
        return Font.draw(clean, x, y, col, size, st)
    end
    txt = fontSafeText(txt)
    local styleList = { st }
    if styleList[1] ~= "plain" then styleList[#styleList + 1] = "plain" end
    if styleList[1] ~= "regular" then styleList[#styleList + 1] = "regular" end
    local ix, iy = math.floor(x), math.floor(y)
    for _ = 1, 5 do
        for _, sty in ipairs(styleList) do
            local ok, res = pcall(gpu.drawText, disp, txt, ix, iy, col[1], col[2], col[3], activeFont, size, sty)
            if ok and res ~= false then return true end
        end
        if size <= 8 then break end
        size = math.max(8, math.floor(size * 0.8))
    end
    return false
end

function measureLabelWidth(txt, sz, style)
    txt = tostring(txt or "")
    local size = math.min(MAX_FONT_SIZE, calcFontSize(sz))
    local st = cleanFontStyle(style)
    if txt:find("[\128-\255]") then
        return Font.measure(Font.sanitize(txt), size, st)
    end
    txt = fontSafeText(txt)
    if gpu.measureText and not isTermBridge then
        -- Новый DirectGPU: measureText(text, font, size, style) -> {width=...}
        local ok, measured = pcall(gpu.measureText, txt, activeFont, size, st)
        if ok then
            if type(measured) == "table" and type(measured.width) == "number" and measured.width > 0 then
                return measured.width
            elseif type(measured) == "number" and measured > 0 then
                return measured
            end
        end
        -- Старый вариант вызова с displayId
        local ok2, measured2 = pcall(gpu.measureText, disp, txt, activeFont, size)
        if ok2 then
            if type(measured2) == "number" and measured2 > 0 then
                return measured2
            elseif type(measured2) == "table" and type(measured2.width) == "number" and measured2.width > 0 then
                return measured2.width
            end
        end
    end
    return utf8Len(txt) * size * 0.52
end

function drawCenteredLabel(text, cx, y, col, sz, style)
    local txt = tostring(text)
    local width = measureLabelWidth(txt, sz, style)
    drawLabel(txt, cx - width / 2, y, col, sz, style)
end

-- ===== Отрисовка текстовых полей (UTF-8 курсор _/|, спокойное мигание, выделение) =====
function drawSingleLineTextField(th, f, x, y, maxW, sz, opts)
    opts = opts or {}
    sz = sz or 8
    maxW = math.max(1, tonumber(maxW) or 1)
    local text = f.text or ""
    local chars = TextInput.chars(text)
    local n = #chars
    local cursor = clamp(tonumber(f.cursor) or (n + 1), 1, n + 1)
    local focused = opts.focused
    if focused == nil then focused = true end
    local showCursor = focused and opts.cursor ~= false and cursorBlinkVisible()
    local lineH = tonumber(opts.lineH) or sp(12)
    drawBox(x, y - 2, maxW, lineH + sp(1), sp(2), th.bg, true)
    if n == 0 then
        if opts.placeholder and opts.placeholder ~= "" then
            local ph = tostring(opts.placeholder) .. (showCursor and "_" or "")
            drawLabel(clipTextToWidth(ph, maxW, sz), x, y, th.muted, sz)
        elseif showCursor then
            drawLabel("_", x, y, th.accent, sz)
        end
        return
    end
    local selS, selE = TextInput.selectionRange(f)
    -- display chars: в конце текста "_" (подчёркивание), внутри строки "|" в месте вставки
    local dispChars, dispOrig = {}, {}
    local cursorDispIdx = nil
    if showCursor then
        if cursor >= n + 1 then
            for i = 1, n do dispChars[#dispChars + 1] = chars[i]; dispOrig[#dispOrig + 1] = i end
            dispChars[#dispChars + 1] = "_"
            dispOrig[#dispOrig + 1] = 0
            cursorDispIdx = #dispChars
        else
            for i = 1, cursor - 1 do dispChars[#dispChars + 1] = chars[i]; dispOrig[#dispOrig + 1] = i end
            dispChars[#dispChars + 1] = "|"
            dispOrig[#dispOrig + 1] = 0
            cursorDispIdx = #dispChars
            for i = cursor, n do dispChars[#dispChars + 1] = chars[i]; dispOrig[#dispOrig + 1] = i end
        end
    else
        for i = 1, n do dispChars[#dispChars + 1] = chars[i]; dispOrig[#dispOrig + 1] = i end
    end
    local dn = #dispChars
    local ws, pos = {}, {}
    pos[1] = 0
    for i = 1, dn do
        ws[i] = measureLabelWidth(dispChars[i], sz)
        pos[i + 1] = pos[i] + ws[i]
    end
    local total = pos[dn + 1] or 0
    local cursorPos, cursorW
    if cursorDispIdx then
        cursorPos = pos[cursorDispIdx] or 0
        cursorW = ws[cursorDispIdx] or 0
    elseif cursor >= n + 1 then
        cursorPos, cursorW = total, sp(2)
    else
        cursorPos, cursorW = pos[cursor] or total, sp(2)
    end
    local scroll = tonumber(f.scrollPx) or 0
    if showCursor then
        if cursorPos + cursorW - scroll > maxW then scroll = cursorPos + cursorW - maxW end
        if cursorPos - scroll < 0 then scroll = cursorPos end
    end
    -- Запас под глиф курсора сохраняем и в скрытой фазе, чтобы текст не дёргался при мигании
    local cursorReserve = math.max(measureLabelWidth("_", sz), measureLabelWidth("|", sz))
    local fullTotal = showCursor and total or (total + cursorReserve)
    local maxScroll = math.max(0, fullTotal - maxW)
    scroll = clamp(scroll, 0, maxScroll)
    f.scrollPx = scroll
    local startDisp = 1
    while startDisp <= dn and pos[startDisp + 1] <= scroll do startDisp = startDisp + 1 end
    local endDisp = startDisp
    while endDisp <= dn and (pos[endDisp + 1] - scroll) <= maxW do endDisp = endDisp + 1 end
    local lastDisp = math.min(dn, math.max(startDisp, endDisp - 1))
    if selS then
        local runStart = nil
        for di = startDisp, lastDisp + 1 do
            local orig = (di <= lastDisp) and dispOrig[di] or nil
            local isSel = orig and orig > 0 and orig >= selS and orig < selE
            if isSel and not runStart then runStart = di end
            if (not isSel) and runStart then
                local rx = x + (pos[runStart] - scroll)
                local rw = math.max(1, pos[di] - pos[runStart])
                drawBox(rx, y - 1, rw, lineH, sp(2), mixColor(th.bg, th.accent, 0.35), true)
                runStart = nil
            end
        end
    end
    local dispStr = table.concat(dispChars, "", startDisp, lastDisp)
    if dispStr ~= "" then
        drawLabel(dispStr, x + (pos[startDisp] - scroll), y, opts.color or th.fg, sz)
    end
end

function getMultilineVisualLines(f, maxW, sz)
    local lines = TextInput.lines(f)
    local out = {}
    local wcache = {}
    local function cw(ch)
        local w = wcache[ch]
        if w == nil then w = measureLabelWidth(ch, sz); wcache[ch] = w end
        return w
    end
    for _, ln in ipairs(lines) do
        local chars = TextInput.chars(ln.text)
        if #chars == 0 then
            out[#out + 1] = { startSlot = ln.start, stopSlot = ln.stop, text = "" }
        else
            local segChars, segW, segStart = {}, 0, ln.start
            for i, ch in ipairs(chars) do
                local w = cw(ch)
                if #segChars > 0 and segW + w > maxW then
                    out[#out + 1] = { startSlot = segStart, stopSlot = ln.start + i - 1, text = table.concat(segChars) }
                    segChars, segW, segStart = {}, 0, ln.start + i - 1
                end
                segChars[#segChars + 1] = ch
                segW = segW + w
            end
            out[#out + 1] = { startSlot = segStart, stopSlot = ln.stop, text = table.concat(segChars) }
        end
    end
    return out
end

function drawMultilineTextField(th, f, x, y, w, maxLines, lineH, sz, opts)
    opts = opts or {}
    sz = sz or 9
    lineH = lineH or sp(14)
    maxLines = math.max(1, math.floor(maxLines or 1))
    local totalLen = TextInput.len(f.text or "")
    local visual = getMultilineVisualLines(f, w, sz)
    local cursor = clamp(tonumber(f.cursor) or 1, 1, totalLen + 1)
    local curLine = 1
    for i, vl in ipairs(visual) do
        if cursor >= vl.startSlot and cursor <= vl.stopSlot then curLine = i break end
    end
    if cursor == totalLen + 1 then
        for i = #visual, 1, -1 do
            local vl = visual[i]
            if cursor >= vl.startSlot and cursor <= vl.stopSlot then curLine = i break end
        end
    end
    local focused = opts.focused ~= false
    local showCursor = focused and opts.cursor ~= false and cursorBlinkVisible()
    local viewTop = tonumber(f.viewTop) or 1
    if curLine < viewTop then viewTop = curLine end
    if curLine > viewTop + maxLines - 1 then viewTop = curLine - maxLines + 1 end
    viewTop = clamp(viewTop, 1, math.max(1, #visual - maxLines + 1))
    f.viewTop = viewTop
    local selS, selE = TextInput.selectionRange(f)
    for slot = 1, math.min(maxLines, #visual - viewTop + 1) do
        local idx = viewTop + slot - 1
        local vl = visual[idx]
        local ly = y + (slot - 1) * lineH
        if selS then
            local a = math.max(selS, vl.startSlot)
            local b = math.min(selE, vl.stopSlot)
            if b > a then
                local pre = TextInput.sub(vl.text, 1, a - vl.startSlot)
                local selTxt = TextInput.sub(vl.text, a - vl.startSlot + 1, b - vl.startSlot)
                local hx = x + (pre ~= "" and measureLabelWidth(pre, sz) or 0)
                local hw = selTxt ~= "" and measureLabelWidth(selTxt, sz) or sp(3)
                drawBox(hx, ly - 2, math.max(2, hw), lineH, sp(2), mixColor(th.bg, th.accent, 0.35), true)
            end
        end
        local dispText = vl.text
        local cursorHere = showCursor and idx == curLine and cursor >= vl.startSlot and cursor <= vl.stopSlot
        if cursorHere then
            if cursor == totalLen + 1 then
                dispText = vl.text .. "_"
            else
                local chars = TextInput.chars(vl.text)
                local off = cursor - vl.startSlot
                if off < 0 then off = 0 end
                if off > #chars then off = #chars end
                local out = {}
                for i = 1, off do out[#out + 1] = chars[i] end
                out[#out + 1] = "|"
                for i = off + 1, #chars do out[#out + 1] = chars[i] end
                dispText = table.concat(out)
            end
        end
        if dispText ~= "" then
            drawLabel(dispText, x, ly, opts.color or th.fg, sz)
        end
    end
    return #visual, viewTop
end

-- Кнопка-индикатор раскладки EN/RU (общая для Notes / Console / Chat)
function drawLayoutButtonGpu(th, winId, layout, x, y, w, h)
    local cur = getInputLayout()
    local accent = (cur == "RU")
    drawBox(x, y, w, h, sp(4), accent and th.accent or th.card, true)
    drawBox(x, y, w, h, sp(4), accent and th.accent or th.line, false)
    drawCenteredLabel(tostring(cur), x + w / 2, y + sp(4), accent and th.bg or th.fg, 8, "bold")
    addZone(x, y, w, h, function()
        toggleInputLayout()
        resetCursorBlink()
    end)
end

-- Крупные часы рабочего стола как в макете: векторные цифры (axis/font.lua).
-- Шрифт DirectGPU ограничен атласом 512x512 (≈64px), поэтому часы рисуем сами.
function drawClockDigits(timeStr, centerX, topY, col)
    local text = tostring(timeStr or "")
    if not gpuModeEnabled() then
        -- Classic: простой плоский текст вместо векторных цифр
        drawCenteredLabel(text, centerX, topY + sp(8), col, 28, "bold")
        return
    end
    local timePart, suffix = text:match("^(%S+)%s*(.*)$")
    if not timePart then timePart, suffix = text, "" end
    local capH = sp(56)
    local w = Font.clock(timePart, centerX, topY, col, capH, "regular")
    if suffix and suffix ~= "" then
        drawLabel(suffix, centerX + w / 2 + sp(6), topY + capH - sp(12), col, 9, "bold")
    end
end

function drawBox(x, y, w, h, rad, col, filled)
    local ix, iy, iw, ih, ir = math.floor(x), math.floor(y), math.floor(w), math.floor(h), math.floor(rad)
    if iw <= 0 or ih <= 0 then return end
    if not gpuModeEnabled() then
        -- Classic: плоские прямоугольники/линии без скруглений и дорогих вызовов
        local r, g, b = col[1], col[2], col[3]
        if filled then
            pcall(gpu.fillRect, disp, ix, iy, iw, ih, r, g, b)
        else
            pcall(gpu.drawLine, disp, ix, iy, ix + iw - 1, iy, r, g, b)
            pcall(gpu.drawLine, disp, ix, iy + ih - 1, ix + iw - 1, iy + ih - 1, r, g, b)
            pcall(gpu.drawLine, disp, ix, iy, ix, iy + ih - 1, r, g, b)
            pcall(gpu.drawLine, disp, ix + iw - 1, iy, ix + iw - 1, iy + ih - 1, r, g, b)
        end
        return
    end
    local ok = pcall(gpu.drawRoundedRect, disp, ix, iy, iw, ih, ir, col[1], col[2], col[3], filled)
    if not ok then
        if filled then
            gpu.fillRect(disp, ix, iy, iw, ih, col[1], col[2], col[3])
        else
            gpu.drawLine(disp, ix, iy, ix + iw, iy, col[1], col[2], col[3])
            gpu.drawLine(disp, ix, iy + ih, ix + iw, iy + ih, col[1], col[2], col[3])
            gpu.drawLine(disp, ix, iy, ix, iy + ih, col[1], col[2], col[3])
            gpu.drawLine(disp, ix + iw, iy, ix + iw, iy + ih, col[1], col[2], col[3])
        end
    end
end

-- Заливка полигона сканлайнами через fillRect (надёжный fallback, если drawPolygon недоступен)
function scanlineFillPolygon(pts, col)
    local r, g, b = col[1], col[2], col[3]
    local minY, maxY = math.huge, -math.huge
    for _, p in ipairs(pts) do
        minY = math.min(minY, p[2])
        maxY = math.max(maxY, p[2])
    end
    minY, maxY = math.floor(minY), math.ceil(maxY)
    local n = #pts
    for y = minY, maxY do
        local sy = y + 0.5
        local xs = {}
        for i = 1, n do
            local a, c = pts[i], pts[(i % n) + 1]
            local y1, y2 = a[2], c[2]
            if (y1 <= sy and y2 > sy) or (y2 <= sy and y1 > sy) then
                local t = (sy - y1) / (y2 - y1)
                xs[#xs + 1] = a[1] + t * (c[1] - a[1])
            end
        end
        table.sort(xs)
        for i = 1, #xs - 1, 2 do
            local x1, x2 = math.floor(xs[i] + 0.5), math.floor(xs[i + 1] + 0.5)
            if x2 >= x1 then
                pcall(gpu.fillRect, disp, x1, y, x2 - x1 + 1, 1, r, g, b)
            end
        end
    end
end

function fillPolygonSafe(pts, col)
    -- DirectGPU 1.0.25 drawPolygon рисует только контур (не заливку),
    -- поэтому заливаем полигон сканлайнами через fillRect.
    scanlineFillPolygon(pts, col)
end

function drawToggle(x, y, isOn, th)
    local tw, thH = sp(28), sp(15)
    local trackCol = isOn and th.accent or th.card
    drawBox(x, y, tw, thH, math.floor(thH / 2), trackCol, true)
    if not isOn then
        drawBox(x, y, tw, thH, math.floor(thH / 2), th.line, false)
    end
    local knobD = math.max(2, thH - sp(4))
    local knobX = isOn and (x + tw - knobD - sp(2)) or (x + sp(2))
    local knobCol = isOn and {255, 255, 255} or th.muted
    drawBox(knobX, y + sp(2), knobD, knobD, math.floor(knobD / 2), knobCol, true)
end

-- Отрезок с регулируемой толщиной (DirectGPU drawLine рисует 1px, поэтому
-- для крупных мониторов дублируем линию со смещением).
function drawSegment(x1, y1, x2, y2, col, thick)
    local r, g, b = col[1], col[2], col[3]
    thick = math.max(1, math.floor(thick or 1))
    if thick <= 1 or not gpuModeEnabled() then
        pcall(gpu.drawLine, disp, math.floor(x1 + 0.5), math.floor(y1 + 0.5), math.floor(x2 + 0.5), math.floor(y2 + 0.5), r, g, b)
        return
    end
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.001 then return end
    local nx, ny = -dy / len, dx / len
    local off0 = -(thick - 1) / 2
    for i = 0, thick - 1 do
        local o = off0 + i
        pcall(gpu.drawLine, disp,
            math.floor(x1 + nx * o + 0.5), math.floor(y1 + ny * o + 0.5),
            math.floor(x2 + nx * o + 0.5), math.floor(y2 + ny * o + 0.5), r, g, b)
    end
end

-- Фирменный логотип Axis из smartwork-01.png: < + перо (с воротничком и росчерком) + / + >
-- Контуры сняты с оригинала и лежат в axis/graphics.lua (Graphics.LOGO).
-- Параметр size — полная ширина логотипа (высота ~0.72*size).
function drawAxisMark(cx, cy, size, col)
    if isTermBridge then
        drawCenteredLabel("</>", cx, cy - 4, col, 9, "bold")
        return
    end
    if not gpuModeEnabled() then
        drawCenteredLabel("</>", cx, cy - 5, col, 9, "bold")
        return
    end
    local s = size
    for _, poly in ipairs(Graphics.LOGO) do
        local pts = {}
        for i = 1, #poly do
            local p = poly[i]
            pts[i] = {
                math.floor(cx + p[1] * s + 0.5),
                math.floor(cy + p[2] * s + 0.5),
            }
        end
        fillPolygonSafe(pts, col)
    end
end

function drawVectorIcon(name, cx, cy, size, col, bgCol)
    if not gpuModeEnabled() then
        -- Classic: простая плоская пиктограмма (рамка + акцентная точка) без полигонов
        local r, g, b = col[1], col[2], col[3]
        local s = math.max(3, math.floor(size))
        local x, y = math.floor(cx - s / 2), math.floor(cy - s / 2)
        if bgCol then
            pcall(gpu.fillRect, disp, x, y, s, s, bgCol[1], bgCol[2], bgCol[3])
        end
        pcall(gpu.drawLine, disp, x, y, x + s, y, r, g, b)
        pcall(gpu.drawLine, disp, x, y, x, y + s, r, g, b)
        pcall(gpu.drawLine, disp, x + s, y, x + s, y + s, r, g, b)
        pcall(gpu.drawLine, disp, x, y + s, x + s, y + s, r, g, b)
        local d = math.max(1, math.floor(s * 0.34))
        pcall(gpu.fillRect, disp, math.floor(cx - d / 2), math.floor(cy - d / 2), d, d, r, g, b)
        return
    end
    if type(Icons) == "table" and Icons.hasSprite and Icons.hasSprite(name) then
        return Icons.drawGpu(name, cx, cy, size, col, bgCol)
    end
    -- Новый набор иконок из макета (App.tsx): заполненные полигоны + отверстия фоном
    local set = Graphics.ICONS and Graphics.ICONS[name]
    if set and not isTermBridge then
        local fills = set.fills or set
        local holes = set.holes
        local s = size / 24
        local ox, oy = cx - size / 2, cy - size / 2
        local function drawPolys(polys, color)
            for _, poly in ipairs(polys) do
                if #poly >= 3 then
                    local pts = {}
                    for i = 1, #poly do
                        local p = poly[i]
                        pts[i] = { math.floor(ox + p[1] * s + 0.5), math.floor(oy + p[2] * s + 0.5) }
                    end
                    fillPolygonSafe(pts, color)
                end
            end
        end
        if #fills > 0 then
            drawPolys(fills, col)
            if holes and #holes > 0 and bgCol then drawPolys(holes, bgCol) end
            return
        end
    end
    local r, g, b = col[1], col[2], col[3]
    local s = size / 24
    local ox, oy = cx - size / 2, cy - size / 2
    local thick = math.max(1, math.floor(s * 1.55 + 0.4))
    local function px(x) return math.floor(ox + x * s + 0.5) end
    local function py(y) return math.floor(oy + y * s + 0.5) end
    local function seg(x1, y1, x2, y2)
        drawSegment(px(x1), py(y1), px(x2), py(y2), col, thick)
    end
    local function circ(x, y, rad, fill)
        local cx0, cy0, rr = px(x), py(y), math.max(1, math.floor(rad * s + 0.5))
        if fill or thick <= 1 then
            pcall(gpu.drawCircle, disp, cx0, cy0, rr, r, g, b, fill or false)
        else
            for k = 0, thick - 1 do
                pcall(gpu.drawCircle, disp, cx0, cy0, rr + k, r, g, b, false)
            end
        end
    end
    local function rect(x, y, w, h, rad)
        drawBox(px(x), py(y), math.max(2, w * s), math.max(2, h * s), math.max(0, (rad or 0) * s), col, false)
        if thick > 1 then
            -- утолщаем контур тонких иконок на больших экранах
            drawBox(px(x) - 1, py(y) - 1, math.max(2, w * s) + 2, math.max(2, h * s) + 2, math.max(0, (rad or 0) * s), col, false)
        end
    end

    if name == "folder" then
        seg(3, 6, 9, 6); seg(9, 6, 11, 8); seg(11, 8, 21, 8)
        seg(21, 8, 21, 19); seg(21, 19, 3, 19); seg(3, 19, 3, 6)
    elseif name == "terminal" then
        rect(3, 4, 18, 16, 3)
        seg(7, 9, 10, 12); seg(10, 12, 7, 15)
        seg(12, 15, 17, 15)
    elseif name == "calculator" then
        rect(5, 3, 14, 18, 2)
        seg(8, 7, 16, 7)
        seg(8, 11, 10, 11); seg(12, 11, 13, 11); seg(15, 11, 16, 11)
        seg(8, 14, 10, 14); seg(12, 14, 13, 14); seg(15, 14, 16, 14)
        seg(8, 17, 10, 17); seg(12, 17, 13, 17); seg(15, 17, 16, 17)
    elseif name == "notes" then
        rect(5, 3, 14, 18, 2)
        seg(8, 3, 8, 21)
        seg(11, 8, 16, 8); seg(11, 12, 16, 12); seg(11, 16, 14, 16)
    elseif name == "camera" then
        rect(3, 6, 18, 13, 2)
        seg(8, 6, 10, 4); seg(10, 4, 14, 4); seg(14, 4, 16, 6)
        circ(12, 12.5, 3.5, false)
    elseif name == "timer" then
        circ(12, 13, 7.5, false)
        seg(10, 3, 14, 3); seg(12, 3, 12, 5)
        seg(12, 9, 12, 13); seg(12, 13, 15, 15)
    elseif name == "monitor" then
        rect(3, 4, 18, 13, 2)
        seg(6, 12, 9, 9); seg(9, 9, 12, 13); seg(12, 13, 16, 7); seg(16, 7, 18, 10)
        seg(8, 20, 16, 20); seg(12, 17, 12, 20)
    elseif name == "photocraft" then
        -- Очищенная иконка лисы PhotoCraft (без лишней рамки)
        seg(4, 9, 5, 4); seg(5, 4, 8, 7); seg(8, 7, 11, 4); seg(11, 4, 12, 9)
        seg(4, 9, 8, 14); seg(12, 9, 8, 14)
        seg(8, 14, 8, 20); seg(8, 20, 15, 20)
        seg(11, 17, 19, 6); seg(12, 18, 20, 11); seg(14, 19, 20, 16)
    elseif name == "snake" then
        seg(4,17,4,12); seg(4,12,12,12); seg(12,12,12,6); seg(12,6,19,6)
        circ(20,6,2,true); circ(19,16,2,false)
    elseif name == "dino" then
        seg(3,14,7,16); seg(7,16,11,15); seg(11,15,12,6); seg(12,6,21,6)
        seg(21,6,21,10); seg(21,10,16,10); seg(16,10,16,16); seg(16,16,18,19)
        seg(11,15,10,20); seg(10,20,7,20); circ(18,8,1,true)
    elseif name == "chat" then
        rect(3, 4, 18, 13, 3)
        seg(7, 17, 6, 21); seg(6, 21, 11, 17)
        seg(7, 9, 17, 9); seg(7, 13, 13, 13)
    elseif name == "redstone" then
        circ(12, 12, 6, false)
        seg(12, 2, 12, 6); seg(12, 18, 12, 22)
        seg(2, 12, 6, 12); seg(18, 12, 22, 12)
        circ(12, 12, 2, true)
    elseif name == "music" then
        circ(8, 17, 2.5, false); circ(16, 15, 2.5, false)
        seg(10.5, 17, 10.5, 6); seg(18.5, 15, 18.5, 4)
        seg(10.5, 6, 18.5, 4)
    elseif name == "trash" then
        seg(4, 7, 20, 7); seg(9, 4, 15, 4); seg(9, 4, 9, 7); seg(15, 4, 15, 7)
        seg(6, 7, 7, 20); seg(18, 7, 17, 20); seg(7, 20, 17, 20)
        seg(10, 10, 10, 17); seg(14, 10, 14, 17)
    elseif name == "settings" then
        circ(12, 12, 6.5, false)
        circ(12, 12, 2.5, false)
        seg(12, 2, 12, 5); seg(12, 19, 12, 22)
        seg(2, 12, 5, 12); seg(19, 12, 22, 12)
        seg(5, 5, 7, 7); seg(17, 17, 19, 19)
        seg(19, 5, 17, 7); seg(7, 17, 5, 19)
    elseif name == "power" then
        circ(12, 13, 7, false)
        seg(12, 3, 12, 11)
    elseif name == "search" then
        circ(10.5, 10.5, 5.5, false)
        seg(15, 15, 20, 20)
    elseif name == "wifi" then
        seg(3, 9, 12, 6); seg(12, 6, 21, 9)
        seg(6, 13, 12, 11); seg(12, 11, 18, 13)
        seg(9, 16, 12, 15); seg(12, 15, 15, 16)
        circ(12, 19.5, 1, true)
    elseif name == "moon" then
        circ(12, 12, 6, false)
    elseif name == "sun" then
        circ(12, 12, 4, false)
        seg(12, 3, 12, 5); seg(12, 19, 12, 21)
        seg(3, 12, 5, 12); seg(19, 12, 21, 12)
    elseif name == "keyboard" then
        -- компактная геометрическая иконка клавиатуры: рамка + сетка клавиш
        rect(2, 5, 20, 14, 3)
        local kx = 5
        while kx <= 19 do
            seg(kx, 9, kx, 10); seg(kx, 13, kx, 14)
            kx = kx + 2.6
        end
        seg(7, 16, 17, 16)
    elseif name == "avionics" then
        -- авиагоризонт/компас: круг, горизонт и стрелка
        circ(12, 12, 9, false)
        seg(5, 12, 19, 12)
        seg(12, 4, 9, 11); seg(12, 4, 15, 11); seg(9, 11, 15, 11)
    elseif name == "plane" then
        -- самолёт (Aeroworks): фюзеляж, крылья, хвост
        seg(3, 12, 21, 12)
        seg(11, 6, 13, 12); seg(11, 18, 13, 12)
        seg(5, 8, 7, 12); seg(5, 16, 7, 12)
    elseif name == "redlink" then
        -- Redstone Link: молния/сигнал в рамке
        rect(4, 3, 16, 18, 3)
        seg(12, 6, 9, 12); seg(9, 12, 13, 12); seg(13, 12, 11, 18)
    elseif name == "logistics" then
        -- коробка/посылка логистики
        rect(4, 7, 16, 13, 2)
        seg(4, 11, 20, 11)
        seg(12, 11, 12, 20)
        seg(8, 7, 8, 4); seg(16, 7, 16, 4); seg(8, 4, 16, 4)
    elseif name == "shield" then
        -- щит охраны с галочкой
        seg(12, 2.5, 5, 5.5); seg(12, 2.5, 19, 5.5)
        seg(5, 5.5, 5, 11.5); seg(19, 5.5, 19, 11.5)
        seg(5, 11.5, 7.6, 16.6); seg(19, 11.5, 16.4, 16.6)
        seg(7.6, 16.6, 12, 21.2); seg(16.4, 16.6, 12, 21.2)
        seg(8.4, 11.4, 11, 14); seg(11, 14, 15.8, 8.6)
    elseif name == "lock" then
        -- навесной замок
        rect(5, 11, 14, 10, 2)
        seg(8, 11, 8, 7.5); seg(8, 7.5, 10, 5); seg(10, 5, 14, 5)
        seg(14, 5, 16, 7.5); seg(16, 7.5, 16, 11)
        circ(12, 15.4, 1.5, true)
        seg(12, 16, 12, 18.4)
    elseif name == "door" then
        -- дверь
        rect(6, 3, 12, 18, 2)
        seg(12, 3, 12, 21)
        circ(14.6, 12, 1.1, true)
    elseif name == "bulb" then
        -- лампа
        circ(12, 9.5, 5, false)
        seg(9.5, 15.5, 14.5, 15.5); seg(10, 18.2, 14, 18.2)
        seg(12, 14.5, 12, 18.2)
        seg(12, 1.8, 12, 3.6); seg(5.2, 4.2, 6.8, 5.8); seg(18.8, 4.2, 17.2, 5.8)
    elseif name == "bolt" then
        -- молния (энергия)
        seg(13.4, 3, 6.6, 13); seg(6.6, 13, 11.4, 13); seg(11.4, 13, 10, 21)
        seg(10, 21, 17.4, 11); seg(17.4, 11, 12.6, 11); seg(12.6, 11, 13.4, 3)
    elseif name == "alert" then
        -- предупреждение (тревога)
        seg(12, 3, 20.4, 20); seg(20.4, 20, 3.6, 20); seg(3.6, 20, 12, 3)
        seg(12, 9, 12, 14.2); circ(12, 17.2, 1, true)
    elseif name == "globe" then
        -- глобус (вкладка «Язык»): круг, меридианы и параллели
        circ(12, 12, 8.5, false)
        seg(12, 3.5, 12, 20.5)
        seg(4.5, 8, 19.5, 8)
        seg(4.5, 16, 19.5, 16)
        seg(8, 4.6, 7, 12); seg(7, 12, 8, 19.4)
        seg(16, 4.6, 17, 12); seg(17, 12, 16, 19.4)
    elseif name == "minions" then
        -- Миньон-робот: голова, антенна и глаза
        rect(4, 8, 16, 12, 3)
        seg(12, 8, 12, 4)
        circ(12, 3, 1.3, true)
        circ(8.5, 13, 1.3, true)
        circ(15.5, 13, 1.3, true)
        seg(8, 17, 16, 17)
    elseif name == "store" then
        -- магазин: сумка с ручкой
        seg(4, 9, 20, 9); seg(4, 9, 5, 20); seg(20, 9, 19, 20); seg(5, 20, 19, 20)
        seg(8, 9, 8, 6); seg(8, 6, 12, 4); seg(12, 4, 16, 6); seg(16, 6, 16, 9)
        seg(9, 14, 15, 14)
    end
end

pcall(tickBootSpinner)
-- 5. Предрасчёт рельефной 3D-сетки обоев (кэш на каждое разрешение экрана)
terrainCache = nil
terrainCaches = {}
cachedW, cachedH = 0, 0

function buildTerrainCache()
    local key = tostring(W) .. "x" .. tostring(H)
    local cached = terrainCaches[key]
    if cached and terrainCache == cached and cachedW == W and cachedH == H then return end
    if cached then
        terrainCache = cached
        cachedW, cachedH = W, H
        return
    end
    cachedW, cachedH = W, H
    local cache = { rows = {}, cols = {} }
    terrainCaches[key] = cache
    terrainCache = cache

    local function terrainPoint(u, v)
        local xNorm = u * (1230 + v * 430)
        local left = 124 * math.exp(-(((u - 0.12 - v * 0.10) / 0.20) ^ 2)) * (0.72 + 0.42 * math.sin(v * 3.8))
        local right = 350 * math.exp(-(((u - 0.87 + v * 0.12) / 0.17) ^ 2)) * (1 - 0.54 * v)
        local ripple = 27 * math.sin(u * 17 + v * 7) + 18 * math.cos(u * 9 - v * 12)
        local px = (xNorm - 103 + (1 - v) * 150) / 1440 * W
        local py = (640 + v * 330 - left - right + ripple) / 900 * H
        return math.floor(px), math.floor(py)
    end

    local rowSteps, colSteps = 24, 36
    for i = 0, rowSteps do
        local v = (i / rowSteps) ^ 1.14
        local line = {}
        for j = 0, colSteps do
            local x, y = terrainPoint(j / colSteps, v)
            line[#line + 1] = { x, y }
        end
        cache.rows[#cache.rows + 1] = { pts = line, major = (i % 4 == 0), fade = math.sin((i / rowSteps) * math.pi) }
    end

    for j = 0, colSteps, 2 do
        local u = j / colSteps
        local line = {}
        for i = 0, rowSteps do
            local v = (i / rowSteps) ^ 1.14
            local x, y = terrainPoint(u, v)
            line[#line + 1] = { x, y }
        end
        cache.cols[#cache.cols + 1] = { pts = line, major = (j % 4 == 0) }
    end
end

-- Мягкое радиальное свечение (как ambient-градиенты в макете): слои эллипсов
function drawAmbientGlow(th, cx, cy, rx, ry, strength)
    if type(gpu.fillEllipse) ~= "function" then return end
    -- радиальный градиент из макета (accent с opacity 0.22 в центре -> 0 на краю):
    -- много слоёв с линейным затуханием, чтобы не было видно границ колец
    local layers = 44
    for k = layers, 1, -1 do
        local f = k / layers
        local inner = 1 - f
        local alpha = clamp(strength * inner, 0, 0.5)
        if alpha > 0.002 then
            local c = mixColor(th.bg, th.accent, alpha)
            pcall(gpu.fillEllipse, disp, math.floor(cx), math.floor(cy),
                math.max(1, math.floor(rx * f)), math.max(1, math.floor(ry * f)),
                c[1], c[2], c[3])
        end
    end
end

function drawWallpaper(th)
    if not state.grid then return end
    if not gpuModeEnabled() then return end
    buildTerrainCache()

    -- Ambient-подсветка как в Figma-макете (два размытых пятна акцента)
    drawAmbientGlow(th, W * 0.82, H * 0.63, W * 0.37, H * 0.39, 0.21)
    drawAmbientGlow(th, W * 0.12, H * 0.76, W * 0.27, H * 0.27, 0.13)

    -- Горизонтальный градиент яркости линий (стопы из макета)
    local function wireH(xn)
        if xn < 0.17 then return 0.34 + (0.85 - 0.34) * (xn / 0.17)
        elseif xn < 0.43 then return 0.85 + (0.13 - 0.85) * ((xn - 0.17) / 0.26)
        elseif xn < 0.58 then return 0.13 + (0.21 - 0.13) * ((xn - 0.43) / 0.15)
        elseif xn < 0.82 then return 0.21 + (0.96 - 0.21) * ((xn - 0.58) / 0.24)
        else return 0.96 + (0.62 - 0.96) * ((xn - 0.82) / 0.18) end
    end
    -- Вертикальная маска: линии гаснут к низу экрана
    local function wireFade(yn)
        if yn <= 0.45 then return 1
        elseif yn <= 0.775 then return 1 - ((yn - 0.45) / 0.325) * 0.31
        else return math.max(0, 0.69 * (1 - (yn - 0.775) / 0.225)) end
    end
    local function segColor(baseAlpha, p1, p2)
        local mx, my = (p1[1] + p2[1]) * 0.5, (p1[2] + p2[2]) * 0.5
        local f = wireFade(clamp(my / H, 0, 1)) * wireH(clamp(mx / W, 0, 1))
        local alpha = clamp(baseAlpha * f, 0, 0.95)
        return mixColor(th.bg, th.accent, alpha), alpha
    end

    local rowThick = math.max(1, math.floor(scale * 1.15))
    local colThick = math.max(1, math.floor(scale * 0.9))
    for _, row in ipairs(terrainCache.rows) do
        local baseAlpha = row.major and 0.91 or 0.60
        local thick = row.major and rowThick or 1
        for k = 1, #row.pts - 1 do
            local p1, p2 = row.pts[k], row.pts[k + 1]
            if (p1[1] >= -40 and p1[1] <= W + 40) or (p2[1] >= -40 and p2[1] <= W + 40) then
                local c, alpha = segColor(baseAlpha, p1, p2)
                if alpha > 0.02 then drawSegment(p1[1], p1[2], p2[1], p2[2], c, thick) end
            end
        end
    end
    for _, col in ipairs(terrainCache.cols) do
        local baseAlpha = col.major and 0.74 or 0.41
        local thick = col.major and colThick or 1
        for k = 1, #col.pts - 1 do
            local p1, p2 = col.pts[k], col.pts[k + 1]
            if (p1[1] >= -40 and p1[1] <= W + 40) or (p2[1] >= -40 and p2[1] <= W + 40) then
                local c, alpha = segColor(baseAlpha, p1, p2)
                if alpha > 0.02 then drawSegment(p1[1], p1[2], p2[1], p2[2], c, thick) end
            end
        end
    end
end

pcall(tickBootSpinner)
-- 6. Реестр приложений
appDefs = {
    { id = "system",     title = "Files",      label = "Папка",        icon = "folder",     termIcon = "(/)" },
    { id = "terminal",   title = "Console",    label = "Консоль",      icon = "terminal",   termIcon = "(>)" },
    { id = "calculator", title = "Calculator", label = "Калькулятор",  icon = "calculator", termIcon = "(+)" },
    { id = "notes",      title = "Notes",      label = "Заметки",      icon = "notes",      termIcon = "(=)" },
    { id = "camera",     title = "Camera",     label = "Камера",       icon = "camera",     termIcon = "(o)" },
    { id = "timer",      title = "Timer",      label = "Таймер",       icon = "timer",      termIcon = "(t)" },
    { id = "photocraft", title = "PhotoCraft", label = "PhotoCraft",   icon = "photocraft", termIcon = "(*)" },
    { id = "chat",       title = "Chat",       label = "Чат",          icon = "chat",       termIcon = "(c)" },
    { id = "video",      title = "Video",      label = "Видео",        icon = "video",      termIcon = "(v)" },
    { id = "player",     title = "Player",     label = "Плеер",        icon = "play",       termIcon = "(P)", aliases = { "AXV", "Пиксельный плеер", "Pixel Player", "Видеоплеер" } },
    { id = "asksis",     title = "Asksis",     label = "Asksis",       icon = "asksis",     termIcon = "(A)", aliases = { "Браузер", "Browser", "Интернет", "Навигатор", "Asksis" } },
    { id = "redstone",   title = "Redstone",   label = "Redstone",     icon = "redstone",   termIcon = "(r)" },
    { id = "music",      title = "Music",      label = "Музыка",       icon = "music",      termIcon = "(n)" },
    { id = "audio",      title = "Audio",      label = "Аудио",        icon = "audio",      termIcon = "MUS", aliases = { "Аудио", "Фоновая музыка", "Music Box" } },
    { id = "monitor",    title = "Monitor",    label = "Монитор",      icon = "monitor",    termIcon = "(m)" },
    { id = "snake",      title = "Snake",      label = "Змейка",       icon = "snake",      termIcon = "(s)", optional = true },
    { id = "dino",       title = "Dino Run",   label = "Dino Run",     icon = "dino",       termIcon = "(d)", optional = true },
    -- Опциональные модульные приложения (видны, только если найден соответствующий модуль/периферия)
    { id = "avioscan",   title = "AvioScan",   label = "AvioScan",     icon = "avionics",   termIcon = "(A)", module = "avionics" },
    { id = "aeroworks",  title = "Aeroworks",  label = "Aeroworks",    icon = "plane",      termIcon = "(K)", module = "aeroworks" },
    { id = "redlink",    title = "Redstone Link", label = "Redstone Link", icon = "redlink", termIcon = "(L)", module = "redlink" },
    { id = "logistics",  title = "Logistics",  label = "Логистика",    icon = "logistics",  termIcon = "(G)", module = "logistics" },
    { id = "watermedia", title = "WATERMeDIA", label = "WATERMeDIA",   icon = "video",      termIcon = "(W)", module = "watermedia" },
    { id = "vista",      title = "Vista",      label = "Vista",        icon = "camera",     termIcon = "(V)", module = "vista", aliases = { "Cameras", "Камеры" } },
    { id = "minions",    title = "Minions",    label = "Миньоны",      icon = "minions",    termIcon = "(M)", aliases = { "Turtles", "Черепашки", "Миньоны" } },
    { id = "store",      title = "Store",      label = "Магазин",      icon = "store",      termIcon = "($)" },
    { id = "chess",      title = "Chess",      label = "Шахматы",      icon = "chess",      termIcon = "(K)", aliases = { "Шахматы", "AxisFish", "Chess" } },
    { id = "axion",      title = "Axion",      label = "Аксион",       icon = "axion",      termIcon = "(X)", aliases = { "Axion", "Аксион", "Блоки", "Blocks" } },
    { id = "settings",   title = "Settings",   label = "Настройки",    icon = "settings",   termIcon = "(*)", hiddenInGrid = true, protected = true },
}

-- 6.1 App store (module axis/functionality.lua): hidden / moved / removed apps on disks
Functionality = assert(loadAxisModule("functionality"), "Missing axis/functionality.lua")

function dropWindow(id)
    for i = #state.openWins, 1, -1 do
        if state.openWins[i] == id then table.remove(state.openWins, i) end
    end
    state.winRects[id] = nil
    if state.minimized then state.minimized[id] = nil end
    if state.activeWin == id then
        state.activeWin = nil
        for i = #state.openWins, 1, -1 do
            local wid = state.openWins[i]
            if not (state.minimized and state.minimized[wid]) then
                state.activeWin = wid
                break
            end
        end
    end
end

appStore = Functionality.createAppStore({
    getState = function() return state end,
    getAppDefs = function() return appDefs end,
    closeWindow = function(id) dropWindow(id) end,
    t = function(key, ...)
        -- Возвращаем nil для отсутствующих ключей, чтобы модуль взял свой fallback
        local texts = Design.texts or {}
        local lang = Design.getLanguage and Design.getLanguage() or "en"
        local raw = (texts[lang] and texts[lang][key]) or (texts.en and texts.en[key])
        if raw == nil then return nil end
        if select("#", ...) > 0 then return string.format(raw, ...) end
        return raw
    end,
    clamp = clamp,
    isAvailable = function(id) return Modules.isAvailable(id) end,
})

-- 6.1.1 Store: каталог приложений и пользовательские .lua в /apps/
Store = assert(loadAxisModule("store"), "Missing axis/store.lua")
pcall(Store.refreshApps)

-- 6.2 Сохранение настроек интерфейса, ярлыков, папок и закреплённых приложений
UI_CONFIG_FILE = "axis/config.json"

pcall(tickBootSpinner)
-- ===== Виртуальная клавиатура: раскладки и переключение только включённых языков =====
function kbEnabledIds()
    state.kbLangs = KeyLayouts.normalize(state.kbLangs)
    return state.kbLangs
end

function kbNormalizeLang(prefer)
    local ids = kbEnabledIds()
    local id = tostring(prefer or state.kbLang or ""):lower()
    local function has(x)
        for _, v in ipairs(ids) do if v == x then return true end end
        return false
    end
    if id ~= "" and has(id) then
        state.kbLang = KeyLayouts.get(id).code
        return state.kbLang
    end
    local ui = (Design.getLanguage() == "ru") and "ru" or "en"
    if has(ui) then state.kbLang = KeyLayouts.get(ui).code
    else state.kbLang = KeyLayouts.get(ids[1]).code end
    return state.kbLang
end

function kbCurrentId()
    local cur = tostring(state.kbLang or ""):lower()
    for _, id in ipairs(kbEnabledIds()) do if id == cur then return id end end
    return state.kbLangs[1] or "en"
end

function kbCurrent()
    return KeyLayouts.get(kbCurrentId()) or KeyLayouts.get("en")
end

function kbCycle(dir)
    local ids = kbEnabledIds()
    local cur = kbCurrentId()
    local idx = 1
    for i, id in ipairs(ids) do if id == cur then idx = i break end end
    idx = ((idx - 1 + (dir or 1)) % #ids) + 1
    state.kbLang = KeyLayouts.get(ids[idx]).code
    state.kbShift = false
    return state.kbLang
end

function kbToggleLayout(id)
    id = tostring(id or ""):lower()
    if not KeyLayouts.get(id) then return false end
    local list, present, count = {}, false, 0
    for _, v in ipairs(kbEnabledIds()) do
        if v == id then present = true else list[#list + 1] = v; count = count + 1 end
    end
    if present and count == 0 then
        state.settingsError = Design.t("kb_keep_one")
        return false
    end
    if not present then list[#list + 1] = id end
    state.kbLangs = KeyLayouts.normalize(list)
    kbNormalizeLang(state.kbLang)
    state.settingsError = ""
    saveUiConfig()
    return true
end

function currentThemeHex()
    local acc = state.accentColor and parseHexColor(state.accentColor) or nil
    if not acc then
        local preset = accents[state.accentIdx] or accents[1]
        acc = state.light and preset.light or preset.dark
    end
    if not acc then return "#FF5000" end
    return Config.rgbToHex(acc[1], acc[2], acc[3])
end

-- Синхронизация базовых настроек в /axis/config.cfg (мгновенное сохранение)
function saveBaseConfig()
    if not Config or type(Config.save) ~= "function" then return false end
    local vistaSnapshot = nil
    if type(Vista) == "table" and type(Vista.exportConfig) == "function" then
        local okV, cfgV = pcall(Vista.exportConfig)
        if okV and type(cfgV) == "table" then vistaSnapshot = cfgV end
    end
    if not vistaSnapshot then vistaSnapshot = state.vista end
    local ok, res = pcall(function()
        return Config.save({
            theme = currentThemeHex(),
            language = (Design.getLanguage() == "ru") and "RU" or "EN",
            volume = math.floor(clamp(tonumber(state.soundVolume) or 100, 0, 100) + 0.5),
            muted = (state.soundOn == false),
            secondarySlot = state.secondarySlot or { dx = 1, dy = 0 },
            screens = state.screens or {},
            screenSlots = state.screenSlots or {},
            gpuEnabled = gpuEnabledPreference(),
            renderIdleSec = tonumber(state.renderIdleSec) or 0,
            playerVolume = clamp(tonumber(state.playerVolume) or 80, 0, 100),
            playerLoop = state.playerLoop == true,
            vista = vistaSnapshot,
        })
    end)
    return ok and res == true
end

function saveConfig()
    return saveBaseConfig()
end

-- Сериализация глобальных координат окон/иконок (без привязки к экрану)
function serializeShortcuts()
    local out = {}
    for _, s in ipairs(state.shortcuts or {}) do
        if type(s) == "table" and type(s.kind) == "string" then
            out[#out + 1] = {
                kind = s.kind,
                id = s.id,
                x = tonumber(s.x) or 0,
                y = tonumber(s.y) or 0,
                w = tonumber(s.w) or 0,
                h = tonumber(s.h) or 0,
            }
        end
    end
    return out
end

function serializeWinRects()
    local out = {}
    for id, r in pairs(state.winRects or {}) do
        if type(id) == "string" and type(r) == "table" then
            local x, y, w, h = tonumber(r.x), tonumber(r.y), tonumber(r.w), tonumber(r.h)
            if x and y and w and h and w > 0 and h > 0 then
                out[id] = { x = x, y = y, w = w, h = h }
            end
        end
    end
    return out
end

function serializeTrashPos()
    local t = state.trashPos
    if type(t) ~= "table" then return nil end
    local x, y = tonumber(t.x), tonumber(t.y)
    if not x or not y then return nil end
    return {
        x = x, y = y,
        w = tonumber(t.w) or 0,
        h = tonumber(t.h) or 0,
    }
end

function saveUiConfig(noFullDirty)
    if not Functionality or not Functionality.writeJSON then return false end
    local mediaState = (type(state.media) == "table") and state.media or {}
    local vistaSnapshot = nil
    if type(Vista) == "table" and type(Vista.exportConfig) == "function" then
        local okV, cfgV = pcall(Vista.exportConfig)
        if okV and type(cfgV) == "table" then vistaSnapshot = cfgV end
    end
    if not vistaSnapshot then
        vistaSnapshot = (type(state.vista) == "table") and state.vista or { channels = {}, selected = 1 }
    end
    local vid = (type(state.video) == "table") and state.video or {}
    local okW, res = pcall(Functionality.writeJSON, UI_CONFIG_FILE, {
        light = state.light,
        accentIdx = state.accentIdx,
        accentColor = state.accentColor,
        bgIdx = state.bgIdx,
        bgColor = state.bgColor,
        grid = state.grid,
        showDate = state.showDate,
        use24h = state.use24h,
        showBatteryPct = state.showBatteryPct,
        showTrash = state.showTrash,
        snapToGrid = state.snapToGrid,
        wallpaperImage = state.wallpaperImage,
        pinned = state.pinned,
        globalCoords = true,
        shortcuts = serializeShortcuts(),
        trashPos = serializeTrashPos(),
        folders = state.folders,
        winRects = serializeWinRects(),
        kbLangs = KeyLayouts.normalize(state.kbLangs),
        lang = Design.getLanguage(),
        batteryPct = clamp(tonumber(state.batteryPct) or 100, 0, 100),
        sound = {
            enabled = state.soundOn ~= false,
            volume = clamp(tonumber(state.soundVolume) or 100, 0, 100),
        },
        vista = vistaSnapshot,
        media = { volume = tonumber(mediaState.volume) or 50 },
        video = {
            volume = clamp(tonumber(vid.volume) or 0.8, 0, 1),
            quality = tostring(vid.quality or "medium"),
        },
        secondarySlot = {
            dx = clamp(math.floor(tonumber((state.secondarySlot or {}).dx) or 1), -1, 1),
            dy = clamp(math.floor(tonumber((state.secondarySlot or {}).dy) or 0), -1, 1),
        },
        screens = {
            primary = state.screens and state.screens.primary or nil,
            secondary = state.screens and state.screens.secondary or nil,
        },
        screenSlots = state.screenSlots or {},
        gpuEnabled = gpuEnabledPreference(),
        renderIdleSec = tonumber(state.renderIdleSec) or 0,
        playerVolume = clamp(tonumber(state.playerVolume) or 80, 0, 100),
        playerLoop = state.playerLoop == true,
    })
    pcall(saveBaseConfig)
    if not okW then return false end
    if noFullDirty ~= true and type(markScreenDirty) == "function" then markScreenDirty("all") end
    return res ~= false
end

function loadUiConfig()
    local data = nil
    if Functionality and Functionality.readJSON then
        local okR, res = pcall(Functionality.readJSON, UI_CONFIG_FILE)
        if okR then data = res end
    end
    if type(data) ~= "table" then
        -- Файл отсутствует или повреждён: создаём дефолтный конфиг без падения ОС
        saveUiConfig()
        return
    end
    if type(data.light) == "boolean" then state.light = data.light end
    if type(data.accentIdx) == "number" then state.accentIdx = clamp(math.floor(data.accentIdx), 1, #accents) end
    if type(data.accentColor) == "string" and parseHexColor(data.accentColor) then
        state.accentColor = data.accentColor:lower()
    end
    if type(data.bgIdx) == "number" then state.bgIdx = clamp(math.floor(data.bgIdx), 1, #bgPresets) end
    if type(data.bgColor) == "string" and parseHexColor(data.bgColor) then state.bgColor = data.bgColor:lower() end
    if type(data.grid) == "boolean" then state.grid = data.grid end
    if type(data.showDate) == "boolean" then state.showDate = data.showDate end
    if type(data.use24h) == "boolean" then state.use24h = data.use24h end
    if type(data.showBatteryPct) == "boolean" then state.showBatteryPct = data.showBatteryPct end
    if type(data.showTrash) == "boolean" then state.showTrash = data.showTrash end
    if type(data.snapToGrid) == "boolean" then state.snapToGrid = data.snapToGrid end
    if type(data.gpuEnabled) == "boolean" then state.gpuEnabled = data.gpuEnabled end
    if type(data.playerVolume) == "number" then state.playerVolume = clamp(data.playerVolume, 0, 100) end
    if type(data.playerLoop) == "boolean" then state.playerLoop = data.playerLoop end
    if type(data.renderIdleSec) == "number" then
        local v = math.floor(data.renderIdleSec)
        if v == 0 or v == 120 or v == 300 then state.renderIdleSec = v end
    end
    if type(data.wallpaperImage) == "string" and data.wallpaperImage ~= "" then state.wallpaperImage = data.wallpaperImage end
    if type(data.pinned) == "table" then
        state.pinned = {}
        for _, id in ipairs(data.pinned) do
            if type(id) == "string" and appStore.find(id) then state.pinned[#state.pinned + 1] = id end
        end
    end
    local globalCoords = data.globalCoords == true
    if type(data.shortcuts) == "table" then
        state.shortcuts = {}
        for _, s in ipairs(data.shortcuts) do
            if type(s) == "table" and type(s.kind) == "string" then
                local kind = s.kind
                local valid = (kind == "app" and type(s.id) == "string" and appStore.find(s.id)) or kind == "trash"
                if valid then
                    local item = {
                        kind = kind,
                        id = s.id,
                        x = tonumber(s.x) or 0,
                        y = tonumber(s.y) or 0,
                        w = tonumber(s.w),
                        h = tonumber(s.h),
                    }
                    if not globalCoords then item._norm = true end
                    state.shortcuts[#state.shortcuts + 1] = item
                end
            end
        end
    end
    if type(data.trashPos) == "table" then
        local tx, ty = tonumber(data.trashPos.x), tonumber(data.trashPos.y)
        if tx and ty then
            state.trashPos = {
                x = tx, y = ty,
                w = tonumber(data.trashPos.w) or 0,
                h = tonumber(data.trashPos.h) or 0,
            }
        else
            state.trashPos = nil
        end
    else
        state.trashPos = nil
    end
    if type(data.folders) == "table" then
        state.folders = {}
        for i, f in ipairs(data.folders) do
            if type(f) == "table" and type(f.id) == "string" then
                local apps = {}
                if type(f.apps) == "table" then
                    for _, id in ipairs(f.apps) do
                        if type(id) == "string" and appStore.find(id) then apps[#apps + 1] = id end
                    end
                end
                state.folders[#state.folders + 1] = {
                    id = f.id,
                    name = tostring(f.name or Design.t("folder_default_name")),
                    apps = apps,
                }
            end
        end
    end
    if type(data.winRects) == "table" then
        for id, r in pairs(data.winRects) do
            if type(id) == "string" and appStore.find(id) and type(r) == "table" then
                local x, y = tonumber(r.x), tonumber(r.y)
                local w, h = tonumber(r.w), tonumber(r.h)
                if x and y and w and h and w > 0 and h > 0 then
                    local rect = { x = x, y = y, w = w, h = h }
                    if not globalCoords then
                        rect._legacyLocal = true
                        rect._legacyScreen = (r.screen == "secondary") and "secondary" or "primary"
                    end
                    state.winRects[id] = rect
                end
            end
        end
    end
    if type(data.kbLangs) == "table" then
        state.kbLangs = KeyLayouts.normalize(data.kbLangs)
    end
    -- Язык интерфейса EN/RU (общий конфиг; locale.json синхронизируется)
    if data.lang == "en" or data.lang == "ru" then
        Design.setLanguage(data.lang)
        pcall(Design.saveLanguage, data.lang)
        state.lang = data.lang
    end
    -- Звук: вкл/выкл и громкость
    if type(data.sound) == "table" then
        if type(data.sound.enabled) == "boolean" then state.soundOn = data.sound.enabled end
        local v = tonumber(data.sound.volume)
        if v then state.soundVolume = clamp(v, 0, 100) end
    end
    if type(data.batteryPct) == "number" then state.batteryPct = clamp(data.batteryPct, 0, 100) end
    -- Vista: список каналов, выходы и уровни сигнала
    if type(data.vista) == "table" then
        state.vista = Vista.normalizeConfig(data.vista)
    end
    if type(data.media) == "table" and type(state.media) == "table" then
        local v = tonumber(data.media.volume)
        if v then state.media.volume = clamp(v, 0, 100) end
    end
    if type(data.video) == "table" then
        if type(state.video) ~= "table" then state.video = {} end
        local v = tonumber(data.video.volume)
        if v then state.video.volume = clamp(v, 0, 1) end
        if type(data.video.quality) == "string" then state.video.quality = data.video.quality end
    end
    if type(data.secondarySlot) == "table" then
        local dx = clamp(math.floor(tonumber(data.secondarySlot.dx) or 1), -1, 1)
        local dy = clamp(math.floor(tonumber(data.secondarySlot.dy) or 0), -1, 1)
        state.secondarySlot = { dx = dx, dy = dy }
    end
    if type(data.screens) == "table" then
        state.screens = {
            primary = (type(data.screens.primary) == "string" and data.screens.primary ~= "") and data.screens.primary or nil,
            secondary = (type(data.screens.secondary) == "string" and data.screens.secondary ~= "") and data.screens.secondary or nil,
        }
    end
    if type(data.screenSlots) == "table" then
        state.screenSlots = {}
        for name, sl in pairs(data.screenSlots) do
            if type(name) == "string" and type(sl) == "table" then
                local dx = clamp(math.floor(tonumber(sl.dx) or 0), -1, 1)
                local dy = clamp(math.floor(tonumber(sl.dy) or 0), -1, 1)
                state.screenSlots[name] = { dx = dx, dy = dy }
            end
        end
    end
    pcall(applyCustomPaletteColors)
end

loadUiConfig()
if bootCfgExisted and type(bootCfg) == "table" then
    local bl = string.lower(tostring(bootCfg.language or "EN"))
    if bl == "en" or bl == "ru" then
        if Design.getLanguage() ~= bl then Design.setLanguage(bl); pcall(Design.saveLanguage, bl) end
        state.lang = Design.getLanguage()
    end
    state.soundVolume = clamp(tonumber(bootCfg.volume) or state.soundVolume or 100, 0, 100)
    state.soundOn = not (bootCfg.muted == true)
    local curHex = currentThemeHex()
    if bootCfg.theme and string.upper(curHex) ~= string.upper(bootCfg.theme) then
        state.accentColor = string.lower(bootCfg.theme)
    end
    -- GPU-режим, сон экрана и настройки Player из config.cfg (если config.json отсутствовал)
    if type(bootCfg.gpuEnabled) == "boolean" then state.gpuEnabled = bootCfg.gpuEnabled end
    local bootIdle = tonumber(bootCfg.renderIdleSec)
    if bootIdle == 0 or bootIdle == 120 or bootIdle == 300 then state.renderIdleSec = math.floor(bootIdle) end
    local bootPVol = tonumber(bootCfg.playerVolume)
    if bootPVol then state.playerVolume = clamp(bootPVol, 0, 100) end
    if type(bootCfg.playerLoop) == "boolean" then state.playerLoop = bootCfg.playerLoop end
    pcall(applyCustomPaletteColors)
    pcall(saveUiConfig)
else
    pcall(saveBaseConfig)
end
if bootCfgExisted and type(bootCfg) == "table" then
    if type(bootCfg.secondarySlot) == "table" then
        local dx = clamp(math.floor(tonumber(bootCfg.secondarySlot.dx) or 1), -1, 1)
        local dy = clamp(math.floor(tonumber(bootCfg.secondarySlot.dy) or 0), -1, 1)
        state.secondarySlot = { dx = dx, dy = dy }
    end
    if type(bootCfg.screens) == "table" then
        state.screens = {
            primary = (type(bootCfg.screens.primary) == "string" and bootCfg.screens.primary ~= "") and bootCfg.screens.primary or state.screens.primary,
            secondary = (type(bootCfg.screens.secondary) == "string" and bootCfg.screens.secondary ~= "") and bootCfg.screens.secondary or state.screens.secondary,
        }
    end
    if type(bootCfg.screenSlots) == "table" then
        if type(state.screenSlots) ~= "table" then state.screenSlots = {} end
        for name, sl in pairs(bootCfg.screenSlots) do
            if type(name) == "string" and type(sl) == "table" then
                local dx = clamp(math.floor(tonumber(sl.dx) or 0), -1, 1)
                local dy = clamp(math.floor(tonumber(sl.dy) or 0), -1, 1)
                state.screenSlots[name] = { dx = dx, dy = dy }
            end
        end
    end
    if type(bootCfg.vista) == "table" then
        state.vista = Vista.normalizeConfig(bootCfg.vista)
        pcall(saveUiConfig)
    end
end
if type(refreshScreens) == "function" then pcall(refreshScreens) end
refreshGpuAvailability()
pcall(syncBackendToConfig)
if type(refreshScreens) == "function" then pcall(refreshScreens) end
state.lastUserActivity = os.clock()
state.playerDetectorCheckAt = os.clock()
if state.gpuForcedOff and state._gpuSavedBeforeForced ~= false then
    pcall(saveUiConfig, true)
end
kbNormalizeLang()
Modules.refresh()
pcall(Store.refreshApps)

-- Медиаплеер (необязательный модуль axis/player.lua)
Player = loadAxisModule("player")
mediaConfig = {}
if Functionality and Functionality.readJSON then
    local okM, mc = pcall(Functionality.readJSON, "axis/media.json")
    if okM and type(mc) == "table" then mediaConfig = mc end
end
player = nil
if Player then
    local okP, p = pcall(Player.create, {
        url = type(mediaConfig.wsUrl) == "string" and mediaConfig.wsUrl or "",
        getSpeaker = function() return getBestSpeaker() end,
    })
    if okP and type(p) == "table" then
        player = p
        if player.state then
            player.state.quality = state.video.quality or "medium"
        end
    end
end
function getPlayer()
    return player
end

function getAppInfo(id)
    for _, a in ipairs(appDefs) do
        if a.id == id then return a end
    end
    return { id = id, title = id, icon = "folder" }
end

-- Приложения, отображаемые в меню «Пуск» с учётом поиска (RU/EN/транслит)
function filteredLauncherApps()
    local q = tostring(state.launcherSearch or ""):lower()
    local list = {}
    for _, app in ipairs(appStore.visible()) do
        if not app.hiddenInGrid then
            local ru = tostring(Design.appLabel(app.id, "ru"))
            local en = tostring(Design.appLabel(app.id, "en")):lower()
            local tr = Tactility.translit(ru):lower()
            local qTr = Tactility.translit(q):lower()
            local aliases = ""
            if type(app.aliases) == "table" then aliases = table.concat(app.aliases, " "):lower() end
            local title = tostring(app.title or ""):lower()
            local label = tostring(app.label or ""):lower()
            if q == "" or ru:lower():find(q, 1, true) or en:find(q, 1, true)
                or title:find(q, 1, true) or label:find(q, 1, true)
                or aliases:find(q, 1, true)
                or app.id:lower():find(q, 1, true)
                or tr:find(qTr, 1, true) or tr:find(q, 1, true) then
                list[#list + 1] = app
            end
        end
    end
    return list
end

function getWinRect(id)
    if not state.winRects[id] then
        local p = (type(Screens) == "table" and Screens.primary) or nil
        local pvx = p and (tonumber(p.vx) or 0) or 0
        local pvy = p and (tonumber(p.vy) or 0) or 0
        local pw = p and (tonumber(p.vw) or tonumber(p.W)) or W
        local ph = p and (tonumber(p.vh) or tonumber(p.H)) or H
        local pocket = p and (p.isPocket == true) or isPocket
        local function ws(px)
            if isTermBridge then return sp(px) end
            return gsp(px)
        end
        local dw = pocket and (pw - ws(8)) or math.floor(pw * 0.78)
        local dh = pocket and (ph - ws(56)) or math.floor(ph * 0.72)
        if id == "video" and not pocket then
            dw = math.floor(pw * 0.84)
            dh = math.floor(ph * 0.80)
        elseif id == "player" and not pocket then
            dw = math.floor(pw * 0.86)
            dh = math.floor(ph * 0.82)
        elseif id == "chess" and not pocket then
            dw = math.floor(pw * 0.88)
            dh = math.floor(ph * 0.84)
        elseif id == "axion" and not pocket then
            dw = math.floor(pw * 0.86)
            dh = math.floor(ph * 0.88)
        elseif id == "asksis" and not pocket then
            dw = math.floor(pw * 0.90)
            dh = math.floor(ph * 0.86)
        elseif id == "settings" and not pocket then
            dw = math.floor(pw * 0.80)
            dh = math.floor(ph * 0.78)
        end
        state.winRects[id] = {
            x = pvx + math.floor((pw - dw) / 2),
            y = pvy + (pocket and ws(22) or ws(28)),
            w = dw,
            h = dh,
        }
    end
    local rect = state.winRects[id]
    return rect
end

hitZones = {}
ZoneOffsetX, ZoneOffsetY = 0, 0
function addZone(x, y, w, h, action, altAction, hoverFn)
    local zx = ZoneOffsetX or 0
    local zy = ZoneOffsetY or 0
    local z = {
        x1 = math.floor(x + zx), y1 = math.floor(y + zy),
        x2 = math.floor(x + w + zx), y2 = math.floor(y + h + zy),
        spaceX = zx, spaceY = zy,
        action = action,
        alt = altAction,
        hover = hoverFn,
    }
    hitZones[#hitZones + 1] = z
    return z
end

function openApp(id)
    local prevActive = state.activeWin
    if state.startOpen then
        resetLauncherScroll()
        state.launcherSel = 0
    end
    state.startOpen = false
    state.context = nil
    state.imagePickerOpen = false
    state.volumeOpen = false
    state.volumeDrag = nil
    if id ~= "video" then state.video.fullscreen = false end
    state.activeWin = id
    if (id == "notes" or id == "terminal" or id == "chat") and type(resetCursorBlink) == "function" then
        resetCursorBlink()
    end
    state.minimized[id] = nil
    if id == "vista" and type(Vista) == "table" and type(Vista.onOpen) == "function" then
        pcall(Vista.onOpen)
    elseif id == "minions" and type(Minions) == "table" and type(Minions.onOpen) == "function" then
        pcall(Minions.onOpen)
    elseif id == "player" and type(PixelPlayer) == "table" and type(PixelPlayer.onOpen) == "function" then
        pcall(PixelPlayer.onOpen)
    elseif id == "audio" and type(AudioApp) == "table" then
        pcall(AudioApp.scanFiles)
    elseif id == "chess" and type(Chess) == "table" and type(Chess.onOpen) == "function" then
        pcall(Chess.onOpen)
    elseif id == "asksis" and type(Asksis) == "table" and type(Asksis.onOpen) == "function" then
        pcall(Asksis.onOpen)
    elseif id == "axion" and type(Axion) == "table" and type(Axion.onOpen) == "function" then
        pcall(Axion.onOpen)
    end
    if Store and type(Store.onOpenApp) == "function" then pcall(Store.onOpenApp, id) end
    local restoreMax = (state.maximizedRestore == id)
    state.maximizedRestore = nil
    if isPocket then
        state.winMaximized = true
    elseif restoreMax then
        state.winMaximized = true
    elseif prevActive ~= id then
        state.winMaximized = false
    end
    if id == "chat" then
        state.chatUnread = math.max(0, (state.chatUnread or 0) - (state.chatUnreadByMode[state.chatMode] or 0))
        state.chatUnreadByMode[state.chatMode] = 0
        refreshModems()
        if axisChat.requestSync then pcall(axisChat.requestSync) end
    elseif id == "video" then
        if player then
            local mc = {}
            if Functionality and Functionality.readJSON then
                local okM, mres = pcall(Functionality.readJSON, "axis/media.json")
                if okM and type(mres) == "table" then mc = mres end
            end
            local url = type(mc.wsUrl) == "string" and mc.wsUrl or (player.state.url or "")
            pcall(function() player.configure(url) end)
            pcall(function() player.refresh() end)
        end
        if MediaPlayer and MediaPlayer.onOpen then pcall(MediaPlayer.onOpen) end
    end
    getWinRect(id)
    local exists = false
    for _, w in ipairs(state.openWins) do
        if w == id then exists = true break end
    end
    if not exists then
        state.openWins[#state.openWins + 1] = id
    end
    if type(markWindowDirty) == "function" then
        if prevActive then markWindowDirty(prevActive) end
        markWindowDirty(id)
    end
end

-- Asksis: запуск браузера с URL из консоли/скриптов: asksis.open("axis://wiki")
asksis = asksis or {}
function asksis.open(url, opts)
    if type(Asksis) ~= "table" or type(Asksis.open) ~= "function" then return false end
    local o = {}
    if type(opts) == "table" then for k, v in pairs(opts) do o[k] = v end end
    o._fromUI = true
    if o.newTab == nil then o.newTab = false end
    local route = Asksis.open(url, o)
    openApp("asksis")
    if type(markScreenDirty) == "function" then pcall(markScreenDirty, "all") end
    if type(redrawAfterEvent) == "function" then pcall(redrawAfterEvent) end
    return route or true
end

function closeApp(id)
    for i = #state.openWins, 1, -1 do
        if state.openWins[i] == id then
            table.remove(state.openWins, i)
        end
    end
    -- геометрия окна сохраняется в state.winRects и axis/config.json
    state.minimized[id] = nil
    if state.maximizedRestore == id then state.maximizedRestore = nil end
    if id == "settings" then
        state.appsConfirm = nil
        state.settingsColorField = nil
        state.settingsColorReplace = false
        state.settingsError = ""
        state.accentPickerOpen = false
        state.accentPickerField = nil
    end
    if id == "player" and type(PixelPlayer) == "table" and type(PixelPlayer.onClose) == "function" then
        pcall(PixelPlayer.onClose)
    elseif id == "chess" and type(Chess) == "table" and type(Chess.onClose) == "function" then
        pcall(Chess.onClose)
    elseif id == "video" then
        state.video.fullscreen = false
        if player then
            pcall(function() player.stop() end)
            pcall(function() player.disconnect() end)
        end
        if MediaPlayer and MediaPlayer.onClose then pcall(MediaPlayer.onClose) end
    elseif id == "asksis" and type(Asksis) == "table" and type(Asksis.onClose) == "function" then
        pcall(Asksis.onClose)
    elseif id == "axion" and type(Axion) == "table" and type(Axion.onClose) == "function" then
        pcall(Axion.onClose)
    end
    if Store and type(Store.onCloseApp) == "function" then pcall(Store.onCloseApp, id) end
    if state.activeWin == id then
        state.activeWin = nil
        for i = #state.openWins, 1, -1 do
            local wid = state.openWins[i]
            if not state.minimized[wid] then
                state.activeWin = wid
                break
            end
        end
        state.winMaximized = isPocket
    end
    if type(markWindowDirty) == "function" then markWindowDirty(id) end
end

function minimizeApp(id)
    state.minimized[id] = true
    if state.activeWin == id then
        if state.winMaximized and not isPocket then
            state.maximizedRestore = id
        end
        if id == "video" and state.video.fullscreen then
            state.video.fullscreen = false
        end
        state.activeWin = nil
        for i = #state.openWins, 1, -1 do
            local wid = state.openWins[i]
            if wid ~= id and not state.minimized[wid] then
                state.activeWin = wid
                break
            end
        end
        state.winMaximized = isPocket
    end
    if type(markWindowDirty) == "function" then markWindowDirty(id) end
end

pcall(tickBootSpinner)
-- ===== Системные всплывающие уведомления (toast) для фоновых сервисов (Chess и др.) =====
-- Уведомление: { id, title, lines = {..}, buttons = { {label=, action=fn}, ... }, ttl (сек), onExpire }
function pushNotification(n)
    if type(state) ~= "table" or type(n) ~= "table" then return nil end
    if type(state.notifications) ~= "table" then state.notifications = {} end
    local nowC = os.clock()
    local id = tostring(n.id or ("n" .. tostring(#state.notifications + 1) .. "_" .. tostring(math.floor(nowC * 1000) % 1000000)))
    n.id = id
    n.created = nowC
    if n.ttl == nil then n.ttl = 15 end
    if type(n.lines) ~= "table" then n.lines = {} end
    for i = #state.notifications, 1, -1 do
        if state.notifications[i].id == id then table.remove(state.notifications, i) end
    end
    state.notifications[#state.notifications + 1] = n
    while #state.notifications > 4 do table.remove(state.notifications, 1) end
    if type(markScreenDirty) == "function" then pcall(markScreenDirty, "all") end
    return id
end

function removeNotification(id)
    if type(state) ~= "table" or type(state.notifications) ~= "table" then return false end
    for i = #state.notifications, 1, -1 do
        if state.notifications[i].id == id then table.remove(state.notifications, i); return true end
    end
    return false
end

function getNotifications()
    if type(state) ~= "table" then return {} end
    if type(state.notifications) ~= "table" then state.notifications = {} end
    return state.notifications
end

function tickNotifications(nowC)
    local list = getNotifications()
    if #list == 0 then return false end
    local changed = false
    for i = #list, 1, -1 do
        local n = list[i]
        if type(n) == "table" and n.ttl and n.ttl > 0 and (nowC - (n.created or nowC)) >= n.ttl then
            table.remove(list, i)
            if type(n.onExpire) == "function" then pcall(n.onExpire) end
            changed = true
        end
    end
    return changed
end

-- GPU-отрисовка уведомлений (поверх окон, в правом верхнем углу под Top Bar)
function renderNotificationsGpu(th)
    local list = getNotifications()
    if #list == 0 then return end
    local shown = math.min(#list, 2)
    local nw = math.min(sp(200), math.max(sp(120), W - sp(16)))
    local x = W - nw - sp(10)
    local y = sp(34)
    for k = 0, shown - 1 do
        local n = list[#list - k]
        if type(n) == "table" and y < H - sp(30) then
            local lines = n.lines or {}
            local hasButtons = type(n.buttons) == "table" and #n.buttons > 0
            local lineH = sp(12)
            local pad = sp(8)
            local h = pad + sp(14) + #lines * lineH + (hasButtons and sp(24) or 0) + sp(2)
            drawBox(x, y, nw, h, sp(6), th.panel, true)
            drawBox(x, y, nw, h, sp(6), th.accent, false)
            drawBox(x + sp(1), y + sp(5), sp(3), h - sp(10), sp(1), th.accent, true)
            drawLabel(clipTextToWidth(tostring(n.title or "Notification"), nw - pad * 2 - sp(6), 8, "bold"), x + pad + sp(3), y + pad - sp(2), th.accent, 8, "bold")
            local ly = y + pad + sp(12)
            for i, line in ipairs(lines) do
                drawLabel(clipTextToWidth(tostring(line), nw - pad * 2 - sp(6), 7), x + pad + sp(3), ly, th.fg, 7)
                ly = ly + lineH
            end
            if hasButtons then
                local bx = x + pad + sp(3)
                local bh = sp(19)
                local by = y + h - pad - bh + sp(3)
                for _, btn in ipairs(n.buttons) do
                    local lbl = tostring(btn.label or "OK")
                    local bw = math.max(sp(40), measureLabelWidth(lbl, 7, "bold") + sp(18))
                    if bx + bw <= x + nw - pad then
                        local primary = (lbl == "Accept")
                        drawBox(bx, by, bw, bh, sp(4), primary and th.accent or th.card, true)
                        drawBox(bx, by, bw, bh, sp(4), primary and th.accent or th.line, false)
                        drawCenteredLabel(clipTextToWidth(lbl, bw - sp(6), 7, "bold"), bx + bw / 2, by + math.floor((bh - calcFontSize(7)) / 2), primary and th.bg or th.fg, 7, "bold")
                        local nid, action = n.id, btn.action
                        addZone(bx, by, bw, bh, function()
                            removeNotification(nid)
                            if type(action) == "function" then pcall(action) end
                            if type(markScreenDirty) == "function" then pcall(markScreenDirty, "all") end
                            redrawAfterEvent()
                        end)
                        bx = bx + bw + sp(5)
                    end
                end
            else
                local nid = n.id
                addZone(x, y + h - sp(16), nw, sp(16), function()
                    removeNotification(nid)
                    redrawAfterEvent()
                end)
            end
            y = y + h + sp(6)
        end
    end
end

-- Терминальная отрисовка уведомлений (termBackend / Pocket, без gpu.*)
function renderTermNotifications(tw, th, put, zone, clip, C)
    local list = getNotifications()
    if #list == 0 then return end
    local nw = math.min(tw, 30)
    local x0 = math.max(1, tw - nw + 1)
    local y = 3
    local shown = 0
    for k = 0, #list - 1 do
        if shown >= 2 then break end
        local n = list[#list - k]
        if type(n) == "table" and y <= th - 3 then
            local lines = n.lines or {}
            local hasButtons = type(n.buttons) == "table" and #n.buttons > 0
            local rowCount = 1 + #lines + (hasButtons and 1 or 0)
            if y + rowCount - 1 <= th - 1 then
                for yy = y, y + rowCount - 1 do
                    put(x0, yy, string.rep(" ", nw), C.fg, C.panel)
                end
                for xx = x0, x0 + nw - 1 do
                    TermBackend:termSet(xx, y, "-", C.accent, C.panel)
                end
                put(x0 + 1, y, clip(" " .. tostring(n.title or "Notification") .. " ", nw - 2), C.accent, C.panel)
                for i, line in ipairs(lines) do
                    put(x0 + 1, y + i, clip(tostring(line), nw - 2), C.fg, C.panel)
                end
                if hasButtons then
                    local bx = x0 + 1
                    local by = y + rowCount - 1
                    for _, btn in ipairs(n.buttons) do
                        local lbl = tostring(btn.label or "OK")
                        local tok = "[" .. lbl .. "]"
                        if bx + #tok - 1 <= x0 + nw - 1 then
                            put(bx, by, tok, C.accent, C.card)
                            local nid, action = n.id, btn.action
                            zone(bx, by, #tok, 1, function()
                                removeNotification(nid)
                                if type(action) == "function" then pcall(action) end
                            end)
                            bx = bx + #tok + 1
                        end
                    end
                else
                    local nid = n.id
                    zone(x0, y + rowCount - 1, nw, 1, function() removeNotification(nid) end)
                end
                y = y + rowCount + 1
                shown = shown + 1
            end
        end
    end
end

pcall(tickBootSpinner)
-- ===== Единый текстовый ввод (axis/ui/textinput.lua) для Notes / Console / Chat =====
function getInputLayout()
    if state.inputLayout ~= "EN" and state.inputLayout ~= "RU" then state.inputLayout = "EN" end
    return state.inputLayout
end

function applyInputLayout(layout)
    local l = tostring(layout or ""):upper()
    if l ~= "RU" then l = "EN" end
    state.inputLayout = l
    local F = getTextInputFields()
    if type(F.notes) == "table" then TextInput.setLayout(F.notes, l) end
    if type(F.console) == "table" then TextInput.setLayout(F.console, l) end
    if type(F.chat) == "table" then
        for _, cf in pairs(F.chat) do
            if type(cf) == "table" then TextInput.setLayout(cf, l) end
        end
    end
    return l
end

function toggleInputLayout()
    return applyInputLayout(getInputLayout() == "RU" and "EN" or "RU")
end

function getTextInputFields()
    if type(state.textFields) ~= "table" then state.textFields = {} end
    local F = state.textFields
    local layout = getInputLayout()
    if type(F.notes) ~= "table" then
        F.notes = TextInput.new({ id = "notes", multiline = true, maxLen = 4000, text = state.noteText or "", layout = layout })
    end
    if type(F.console) ~= "table" then
        F.console = TextInput.new({ id = "console", multiline = false, maxLen = 1024, text = state.consoleInput or "", layout = layout })
    end
    if type(F.chat) ~= "table" then F.chat = {} end
    return F
end

function getNotesField()
    local f = getTextInputFields().notes
    local cur = state.noteText or ""
    if f.text ~= cur then TextInput.setText(f, cur, true) end
    if f.layout ~= getInputLayout() then TextInput.setLayout(f, getInputLayout()) end
    return f
end

function getConsoleField()
    local f = getTextInputFields().console
    local cur = state.consoleInput or ""
    if f.text ~= cur then TextInput.setText(f, cur, true) end
    if f.layout ~= getInputLayout() then TextInput.setLayout(f, getInputLayout()) end
    return f
end

function getChatField(mode)
    mode = tonumber(mode) or tonumber(state.chatMode) or 1
    local F = getTextInputFields()
    local f = F.chat[mode]
    local cur = (state.chatInput and state.chatInput[mode]) or ""
    if type(f) ~= "table" then
        f = TextInput.new({ id = "chat" .. tostring(mode), multiline = false, maxLen = 1024, text = cur, layout = getInputLayout() })
        F.chat[mode] = f
    elseif f.text ~= cur then
        TextInput.setText(f, cur, true)
    end
    if f.layout ~= getInputLayout() then TextInput.setLayout(f, getInputLayout()) end
    return f
end

-- Спокойное мигание курсора: фаза 0.55 с видим, 0.55 с скрыт
CURSOR_BLINK_INTERVAL = 0.55

function resetCursorBlink()
    if type(state) == "table" then state.cursorBlinkAt = os.clock() end
end

function getCursorBlinkPhase(now)
    now = tonumber(now) or os.clock()
    if type(state) ~= "table" then return 0 end
    local t0 = tonumber(state.cursorBlinkAt)
    if not t0 then
        state.cursorBlinkAt = now
        t0 = now
    end
    local dt = now - t0
    if dt < 0 then dt = 0 end
    return math.floor(dt / CURSOR_BLINK_INTERVAL)
end

function cursorBlinkVisible(now)
    return (getCursorBlinkPhase(now) % 2) == 0
end

function focusedTextFieldWindow()
    if type(state) ~= "table" then return nil end
    if state.startOpen or state.helpOpen or state.scriptPrompt or state.context or state.imagePickerOpen then return nil end
    local w = state.activeWin
    if w == "notes" or w == "terminal" or w == "chat" then return w end
    if w == "asksis" and type(Asksis) == "table" and type(Asksis.omniboxFocused) == "function" and Asksis.omniboxFocused() then return w end
    return nil
end

function textWindowFocused(winId)
    return focusedTextFieldWindow() == winId
end

function inputCursorVisible(winId, now)
    return textWindowFocused(winId) and cursorBlinkVisible(now)
end

function checkLayoutCombo()
    if state.mods and state.mods.alt and state.mods.shift and not state.mods.layoutComboLatch then
        state.mods.layoutComboLatch = true
        if activeTextField() then
            toggleInputLayout()
            resetCursorBlink()
            return true
        end
    end
    return false
end

function activeTextField()
    if type(state) ~= "table" then return nil end
    if state.startOpen or state.helpOpen or state.scriptPrompt or state.context or state.imagePickerOpen then return nil end
    local w = state.activeWin
    if w == "notes" then
        return { id = "notes", field = getNotesField() }
    elseif w == "terminal" then
        return { id = "terminal", field = getConsoleField() }
    elseif w == "chat" then
        local mode = tonumber(state.chatMode) or 1
        return { id = "chat", mode = mode, field = getChatField(mode) }
    end
    return nil
end

function syncTextField(ctx)
    if not ctx or not ctx.field then return end
    if ctx.id == "notes" then
        state.noteText = ctx.field.text or ""
    elseif ctx.id == "terminal" then
        state.consoleInput = ctx.field.text or ""
    elseif ctx.id == "chat" then
        local mode = tonumber(ctx.mode) or tonumber(state.chatMode) or 1
        if type(state.chatInput) ~= "table" then state.chatInput = {} end
        state.chatInput[mode] = ctx.field.text or ""
    end
end

function pushAxisClipboard(text)
    state.clipboard = tostring(text or "")
    if type(clipboard) == "table" and type(clipboard.set) == "function" then
        pcall(clipboard.set, state.clipboard)
    end
    return true
end

function readAxisClipboard()
    -- Внутренний буфер обмена Axis OS: только то, что скопировано внутри ОС.
    -- Реальный системный буфер приходит отдельным событием "paste" (Ctrl+Shift+V).
    return tostring(state.clipboard or "")
end

function axisPasteNowMs()
    if type(os) == "table" and type(os.epoch) == "function" then
        local ok, v = pcall(os.epoch, "utc")
        if ok and type(v) == "number" then return v end
    end
    return 0
end

local function axisPasteChars(s)
    if type(TextInput) == "table" and type(TextInput.chars) == "function" then
        local ok, chars = pcall(TextInput.chars, s)
        if ok and type(chars) == "table" then return chars end
    end
    local chars = {}
    for ch in tostring(s or ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do chars[#chars + 1] = ch end
    return chars
end

function axisSanitizePaste(text, singleLine, limit)
    local s = tostring(text or "")
    s = s:gsub("\r", ""):gsub("%z", "")
    if singleLine then s = s:gsub("\n", " ") end
    limit = tonumber(limit) or 1024
    if limit > 0 then
        local chars = axisPasteChars(s)
        if #chars > limit then
            local out = {}
            for i = 1, limit do out[i] = chars[i] end
            s = table.concat(out)
        end
    end
    return s
end

function axisPasteTargetMultiline()
    if state.runOpen then return false end
    if state.activeWin and type(Asksis) == "table" and Asksis.isApp(state.activeWin) and not state.startOpen then
        return false
    end
    local ctx = activeTextField()
    if ctx and type(ctx.field) == "table" then return ctx.field.multiline == true end
    return false
end

function textInputSelectAll()
    local ctx = activeTextField()
    if not ctx then return false end
    resetCursorBlink()
    TextInput.selectAll(ctx.field)
    return true
end

function textInputCopy()
    local ctx = activeTextField()
    if not ctx then return false end
    resetCursorBlink()
    local txt = TextInput.copyText(ctx.field) or ""
    pushAxisClipboard(txt)
    return true
end

function textInputCut()
    local ctx = activeTextField()
    if not ctx then return false end
    resetCursorBlink()
    local txt = TextInput.cutText(ctx.field) or ""
    pushAxisClipboard(txt)
    syncTextField(ctx)
    return true
end

function textInputPaste(payload)
    local ctx = activeTextField()
    if not ctx then return false end
    resetCursorBlink()
    local text = payload
    if text == nil then text = readAxisClipboard() end
    local clean = axisSanitizePaste(text, ctx.field.multiline ~= true, 1024)
    if clean == "" then return false end
    local changed = TextInput.paste(ctx.field, clean)
    if changed then syncTextField(ctx) end
    return changed
end

function pasteIntoActive(text, opts)
    local multiline = axisPasteTargetMultiline()
    local clean = axisSanitizePaste(text, not multiline, 1024)
    if clean == "" then return false end
    if state.runOpen and type(RunWin) == "table" and RunWin.paste then
        return RunWin.paste(clean)
    end
    if state.helpOpen or state.scriptPrompt then return false end
    if state.activeWin and type(Asksis) == "table" and Asksis.isApp(state.activeWin) and not state.startOpen then
        return Asksis.paste(clean)
    end
    resetCursorBlink()
    local ctx = activeTextField()
    if ctx then
        local changed = TextInput.paste(ctx.field, clean)
        if changed then syncTextField(ctx) end
        return changed
    end
    return typeTextIntoActive(clean, true)
end

-- Ctrl+V = внутренний буфер Axis OS; Ctrl+Shift+V = реальный системный paste.
function axisHandlePasteKey(k, held)
    if k ~= keys.v then return false end
    local ctrl = (state.ctrlDown == true) or (state.mods and state.mods.ctrl == true)
    if not ctrl then return false end
    if state.mods and state.mods.alt then return false end
    state.suppressVChar = true
    state.suppressVCharUntil = axisPasteNowMs() + 300
    if held then return true end
    local shift = (state.shiftDown == true) or (state.mods and state.mods.shift == true)
    local now = axisPasteNowMs()
    if shift then
        state.allowHostPasteUntil = now + 300
        state.suppressPasteUntil = 0
        return true
    end
    state.suppressPasteUntil = now + 150
    state.allowHostPasteUntil = 0
    local txt = readAxisClipboard()
    if txt ~= "" then
        pasteIntoActive(txt, { source = "internal" })
    end
    return true
end

function axisHandlePasteEvent(text)
    local now = axisPasteNowMs()
    local allowHost = (tonumber(state.allowHostPasteUntil) or 0) > now
    local suppress = (tonumber(state.suppressPasteUntil) or 0) > now
    if suppress and not allowHost then
        return false
    end
    if allowHost then state.allowHostPasteUntil = 0 end
    return pasteIntoActive(text or "", { source = "host" })
end

function textInputToggleLayout()
    local ctx = activeTextField()
    if not ctx then return false end
    toggleInputLayout()
    resetCursorBlink()
    return true
end

function textInputInsertChar(ch)
    local ctx = activeTextField()
    if not ctx then return false end
    resetCursorBlink()
    if TextInput.typeChar(ctx.field, ch) then
        syncTextField(ctx)
        return true
    end
    return false
end

function textInputBackspace()
    local ctx = activeTextField()
    if not ctx then return false end
    resetCursorBlink()
    TextInput.backspace(ctx.field)
    syncTextField(ctx)
    return true
end

function textInputDelete()
    local ctx = activeTextField()
    if not ctx then return false end
    resetCursorBlink()
    TextInput.delete(ctx.field)
    syncTextField(ctx)
    return true
end

function textInputHotkey(k, held)
    if held then return false end
    local ctrl = state.mods and state.mods.ctrl
    local shift = state.mods and state.mods.shift
    if ctrl then
        if k == keys.v then return axisHandlePasteKey(k, held) end
        if k == keys.a or k == keys.c or k == keys.x then
            local ctx = activeTextField()
            if not ctx then return false end
            if k == keys.a then TextInput.selectAll(ctx.field); return true end
            if k == keys.c then return textInputCopy() end
            if k == keys.x then return textInputCut() end
        end
        return false
    end
    if shift and k == keys.space then
        if activeTextField() then
            textInputToggleLayout()
            state.suppressSpaceChar = true
            return true
        end
    end
    return false
end

function handleTextInputKey(k, held)
    local ctx = activeTextField()
    if not ctx then return false end
    resetCursorBlink()
    local f = ctx.field
    local changed = false
    if k == keys.backspace then
        if not held then TextInput.backspace(f); changed = true end
    elseif k == keys.delete then
        if not held then TextInput.delete(f); changed = true end
    elseif k == keys.left then
        if not held then TextInput.move(f, "left", state.mods and state.mods.shift) end
    elseif k == keys.right then
        if not held then TextInput.move(f, "right", state.mods and state.mods.shift) end
    elseif k == keys.home then
        if not held then TextInput.move(f, "home", state.mods and state.mods.shift) end
    elseif k == keys["end"] then
        if not held then TextInput.move(f, "end", state.mods and state.mods.shift) end
    elseif ctx.id == "notes" and (k == keys.up or k == keys.down) then
        if not held then
            TextInput.move(f, (k == keys.up) and "up" or "down", state.mods and state.mods.shift)
        end
    elseif k == keys.enter or k == keys.numPadEnter then
        if ctx.id == "notes" then
            if not held then changed = TextInput.insertNewline(f) == true end
        else
            return false
        end
    else
        return false
    end
    if changed then syncTextField(ctx) end
    return true
end

-- Ввод символов с виртуальной или физической клавиатуры
-- (global) local calcPress

function typeTextIntoActive(ch, bypassMods)
    if state.runOpen and type(RunWin) == "table" and RunWin.typeChar then
        return RunWin.typeChar(ch)
    end
    if state.helpOpen then return false end
    if state.scriptPrompt then return false end
    if type(ch) ~= "string" or ch == "" then return false end
    if state.suppressVChar and (ch == "v" or ch == "V") then
        local untilMs = tonumber(state.suppressVCharUntil) or 0
        local nowMs = axisPasteNowMs()
        state.suppressVChar = false
        if nowMs <= untilMs or untilMs == 0 then return true end
    elseif state.suppressVChar then
        state.suppressVChar = false
    end
    resetCursorBlink()
    if not bypassMods and state.mods and (state.mods.ctrl or state.mods.alt) then return false end
    if state.suppressSpaceChar then
        state.suppressSpaceChar = false
        if ch == " " then return true end
    end
    ch = ch:gsub("[%c]", "")
    if ch == "" then return false end
    if state.activeWin and type(Axion) == "table" and type(Axion.isApp) == "function" and Axion.isApp(state.activeWin) and not state.startOpen then
        if type(Axion.typeText) == "function" then Axion.typeText(ch) end
        return true
    end
    if state.activeWin and type(Asksis) == "table" and Asksis.isApp(state.activeWin) and not state.startOpen then
        return Asksis.typeText(ch)
    end
    if state.startOpen then
        state.launcherSearch = utf8Sub(state.launcherSearch .. ch, 1, 40)
        state.launcherRowOffset = 0
        state.launcherSel = 1
        return true
    elseif state.activeWin and Store and Store.isUserApp and Store.isUserApp(state.activeWin) then
        if Store.postEvent then Store.postEvent(state.activeWin, "char", ch) end
        return true
    elseif state.activeWin and Store and state.activeWin == Store.appId then
        if Store.typeText(state.activeWin, ch) then return true end
        return false
    elseif state.activeWin == "settings" and state.accentPickerOpen then
        local field = state.accentPickerField
        if not field then return false end
        if state.accentPickerReplace then
            state.accentPickerDraft = ""
            state.accentPickerReplace = false
        end
        if field == "hex" then
            ch = ch:gsub("[^#0-9a-fA-F]", "")
            if ch == "" then return false end
            state.accentPickerDraft = utf8Sub(state.accentPickerDraft .. ch, 1, 7)
        else
            ch = ch:gsub("[^0-9]", "")
            if ch == "" then return false end
            state.accentPickerDraft = utf8Sub(state.accentPickerDraft .. ch, 1, 3)
        end
        state.accentPickerError = ""
        return true
    elseif state.activeWin == "settings" and state.settingsTab == "appearance" and state.settingsColorField then
        local field = state.settingsColorField
        if state.settingsColorReplace then
            state.settingsColorDraft = ""
            state.settingsColorReplace = false
        end
        if field == "hex" then
            ch = ch:gsub("[^#0-9a-fA-F]", "")
            if ch == "" then return false end
            state.settingsColorDraft = utf8Sub(state.settingsColorDraft .. ch, 1, 7)
        else
            ch = ch:gsub("[^0-9]", "")
            if ch == "" then return false end
            state.settingsColorDraft = utf8Sub(state.settingsColorDraft .. ch, 1, 3)
        end
        state.settingsError = ""
        return true
    elseif state.activeWin == "system" and state.fileInput then
        local input = state.fileInput
        if input.replace then input.value = "" end
        input.replace = false
        input.value = utf8Sub(input.value .. ch, 1, 40)
        return true
    elseif state.activeWin == "system" then
        state.fileSearch = utf8Sub(state.fileSearch .. ch, 1, 32)
        return true
    elseif state.activeWin == "photocraft" and state.pcPickerOpen then
        if pc.pickerChar(ch) then return true end
        return false
    elseif state.activeWin == "photocraft" and state.pcInput then
        local input = state.pcInput
        if input.replace then input.value = "" end
        input.replace, input.confirmed = false, false
        local len = input.kind == "rename" and 24 or 110
        input.value = utf8Sub(input.value .. ch, 1, len)
        return true
    elseif state.activeWin == "calculator" then
        local handled = false
        for byte in ch:gmatch(".") do
            if byte:match("[0-9%.%+%-%*/%%=]") then
                calcPress(byte)
                handled = true
            elseif byte == "c" or byte == "C" then
                calcPress("C")
                handled = true
            end
        end
        return handled
    elseif state.activeWin == "terminal" then
        if textInputInsertChar(ch) then return true end
        return false
    elseif state.activeWin == "chat" then
        if textInputInsertChar(ch) then return true end
        return false
    elseif state.activeWin == "notes" then
        if textInputInsertChar(ch) then return true end
        return false
    elseif state.activeWin and Vista.isApp(state.activeWin) then
        return Vista.typeText(ch)
    elseif state.activeWin and Minions.isApp(state.activeWin) then
        return Minions.typeText(ch)
    elseif state.activeWin and ExtApps.isApp(state.activeWin) then
        return ExtApps.typeText(state.activeWin, ch)
    end
    return false
end

function backspaceActive()
    if state.scriptPrompt then return false end
    resetCursorBlink()
    if state.activeWin and type(Asksis) == "table" and Asksis.isApp(state.activeWin) and not state.startOpen then
        return Asksis.backspace()
    end
    if state.activeWin and Store and state.activeWin == Store.appId then
        return Store.backspace()
    end
    if state.activeWin == "settings" and state.accentPickerOpen then
        if state.accentPickerField then
            if state.accentPickerReplace then
                state.accentPickerDraft = ""
                state.accentPickerReplace = false
            else
                state.accentPickerDraft = utf8Backspace(state.accentPickerDraft)
            end
        end
        return true
    elseif state.activeWin == "settings" and state.settingsTab == "appearance" and state.settingsColorField then
        if state.settingsColorReplace then
            state.settingsColorDraft = ""
            state.settingsColorReplace = false
        else
            state.settingsColorDraft = utf8Backspace(state.settingsColorDraft)
        end
        return true
    elseif state.activeWin == "system" and state.fileInput then
        local input = state.fileInput
        input.value = input.replace and "" or utf8Backspace(input.value)
        input.replace = false
        return true
    elseif state.activeWin == "system" then
        state.fileSearch = utf8Backspace(state.fileSearch)
        return true
    elseif state.activeWin == "calculator" then
        calcPress("<")
        return true
    elseif state.activeWin == "photocraft" and state.pcPickerOpen then
        return pc.pickerBackspace()
    elseif state.activeWin == "photocraft" and not state.startOpen and state.pcInput then
        local input = state.pcInput
        input.value = input.replace and "" or utf8Backspace(input.value)
        input.replace, input.confirmed = false, false
        return true
    elseif state.startOpen then
        state.launcherSearch = utf8Backspace(state.launcherSearch)
        state.launcherSel = 1
        return true
    elseif state.activeWin == "terminal" then
        return textInputBackspace()
    elseif state.activeWin == "chat" then
        return textInputBackspace()
    elseif state.activeWin == "notes" then
        return textInputBackspace()
    elseif state.activeWin and Store and Store.isUserApp and Store.isUserApp(state.activeWin) then
        if Store.postEvent then Store.postEvent(state.activeWin, "key", keys.backspace) end
        return true
    elseif state.activeWin and Vista.isApp(state.activeWin) then
        return Vista.backspace()
    elseif state.activeWin and Minions.isApp(state.activeWin) then
        return Minions.backspace()
    elseif state.activeWin and ExtApps.isApp(state.activeWin) then
        return ExtApps.backspace(state.activeWin)
    end
    return false
end

-- Иконки инструментов PhotoCraft (минималистичные, в стиле Axis; линии/скругления)
function drawPhotoToolIcon(id, cx, cy, size, col)
    local s = size / 24
    local function px(x) return cx + (x - 12) * s end
    local function py(y) return cy + (y - 12) * s end
    local thick = math.max(1, math.floor(s * 1.7 + 0.5))
    local function seg(x1, y1, x2, y2, th)
        drawSegment(px(x1), py(y1), px(x2), py(y2), col, th or thick)
    end
    local function box(x, y, w, h, rad, filled)
        drawBox(math.floor(px(x) + 0.5), math.floor(py(y) + 0.5),
            math.max(1, math.floor(w * s + 0.5)), math.max(1, math.floor(h * s + 0.5)),
            math.max(0, math.floor((rad or 0) * s + 0.5)), col, filled ~= false)
    end
    if id == "brush" then
        -- кисть: диагональная ручка + утолщённая кисть и капля краски
        seg(20, 4, 11, 13, math.max(2, math.floor(s * 2.2)))
        seg(11, 13, 7, 17, math.max(2, math.floor(s * 2.2)))
        seg(7, 17, 4, 20, thick)
        box(2, 17, 5, 5, 2, true)
    elseif id == "erase" then
        -- ластик: повёрнутый прямоугольник + линия стирания
        seg(5, 13, 13, 5, 2); seg(13, 5, 19, 11, 2)
        seg(19, 11, 11, 19, 2); seg(11, 19, 5, 13, 2)
        seg(9, 9, 15, 15, 2)
        seg(3, 21, 21, 21, 1)
    elseif id == "line" then
        -- линия с конечными точками
        seg(5, 19, 19, 5, math.max(2, math.floor(s * 2)))
        box(2, 17, 5, 5, 1, true)
        box(17, 2, 5, 5, 1, true)
    elseif id == "rect" then
        -- прямоугольник
        seg(5, 6, 19, 6, 2); seg(19, 6, 19, 18, 2)
        seg(19, 18, 5, 18, 2); seg(5, 18, 5, 6, 2)
    elseif id == "ellipse" then
        -- овал
        local bw, bh = 16 * s, 11 * s
        drawBox(math.floor(cx - bw / 2 + 0.5), math.floor(cy - bh / 2 + 0.5),
            math.max(2, math.floor(bw + 0.5)), math.max(2, math.floor(bh + 0.5)),
            math.max(1, math.floor(bh / 2)), col, false)
    elseif id == "fill" then
        -- ведёрко с ручкой + капля
        seg(5, 8, 19, 8, 2)
        seg(5, 8, 8, 18, 2); seg(19, 8, 16, 18, 2); seg(8, 18, 16, 18, 2)
        seg(8, 8, 10, 4, 1); seg(10, 4, 14, 4, 1); seg(14, 4, 16, 8, 1)
        box(18, 15, 4, 6, 2, true)
    elseif id == "pick" then
        -- пипетка: трубка, носик и колпачок
        seg(19, 5, 7, 17, math.max(2, math.floor(s * 2)))
        seg(7, 17, 4, 20, 2)
        seg(15, 4, 20, 9, 2)
        box(2, 18, 4, 4, 1, true)
    end
end

-- PhotoCraft
pc = {}
do
    local maxLayers, historyLimit, maxBrush = 12, 24, 8
    local defaultPath = "images/art.pcimg"

    local function layer(name)
        return { name = name, visible = true, pixels = createEmptyGrid() }
    end

    local function copy(o)
        if type(o) ~= "table" then return o end
        local c = {}
        for k, v in pairs(o) do c[k] = copy(v) end
        return c
    end

    local function equal(a, b)
        if a == b then return true end
        if type(a) ~= "table" or type(b) ~= "table" then return false end
        for k, v in pairs(a) do if not equal(v, b[k]) then return false end end
        for k in pairs(b) do if a[k] == nil then return false end end
        return true
    end

    local function snapshot()
        return { layers = copy(state.pcLayers), active = state.pcActive, path = state.pcPath,
            palette = copy(getPcPalette()) }
    end

    local function remember(stack, value)
        stack[#stack + 1] = value
        if #stack > historyLimit then table.remove(stack, 1) end
    end

    local function restore(doc)
        state.pcLayers, state.pcActive = doc.layers, doc.active
        if type(doc.palette) == "table" and #doc.palette >= 1 then
            state.pcPalette = copy(doc.palette)
            getPcPalette()
        end
        if doc.swapPath then state.pcPath = doc.path end
    end

    local function cancelPreview()
        state.pcAnchor, state.pcPreview = nil, nil
    end

    local function flushStroke()
        local before = state.pcBefore
        state.pcBefore = nil
        if before and (not equal(before.layers, state.pcLayers) or (before.swapPath and before.path~=state.pcPath)) then
            remember(state.pcUndo, before)
            state.pcRedo = {}
        end
    end

    function pc.finish()
        flushStroke()
        local d = state.drag
        if d and d.mode and d.mode:sub(1, 3) == "pc_" then
            -- конец штриха: сбрасываем предыдущую точку, чтобы новый штрих не соединялся со старым
            d.lastX, d.lastY = nil, nil
            state.drag = nil
        end
    end

    local function change(op, message, swapPath)
        pc.finish()
        cancelPreview()
        state.pcBefore = snapshot()
        state.pcBefore.swapPath = swapPath
        op()
        flushStroke()
        state.pcStatus = message
    end

    function pc.history(redo)
        pc.finish()
        cancelPreview()
        local src = redo and state.pcRedo or state.pcUndo
        local dst = redo and state.pcUndo or state.pcRedo
        local doc = table.remove(src)
        if not doc then state.pcStatus = redo and "Nothing to redo" or "Nothing to undo"; return end
        local current = snapshot()
        current.swapPath = doc.swapPath
        remember(dst, current)
        restore(doc)
        state.pcStatus = redo and "Redone" or "Undone"
    end

    function pc.selectTool(id)
        pc.finish()
        cancelPreview()
        state.pcTool = id
        state.pcStatus = (id == "line" or id == "rect" or id == "ellipse") and "Click two points or drag" or "Ready"
    end

    function pc.brush(delta)
        pc.finish()
        state.pcBrushSize = clamp(state.pcBrushSize + delta, 1, maxBrush)
    end

    function pc.active()
        return state.pcLayers[state.pcActive]
    end

    function pc.sample(x, y)
        for i = #state.pcLayers, 1, -1 do
            local l = state.pcLayers[i]
            if l.visible and l.pixels[y][x] ~= 0 then return l.pixels[y][x] end
        end
        return 0
    end

    -- ===== Цвет: палитра, RGB/HEX Color Picker (DirectGPU и терминал) =====
    function pc.colorRGB(index)
        local pal = getPcPalette()
        local c = pal[clamp(tonumber(index) or state.pcColorIdx or 1, 1, #pal)] or pal[1]
        return c[1], c[2], c[3]
    end

    function pc.currentHex()
        local r, g, b = pc.colorRGB(state.pcColorIdx)
        return pcHexColor(r, g, b)
    end

    function pc.setColorRGB(r, g, b)
        r = clamp(math.floor(tonumber(r) or 0), 0, 255)
        g = clamp(math.floor(tonumber(g) or 0), 0, 255)
        b = clamp(math.floor(tonumber(b) or 0), 0, 255)
        local pal = getPcPalette()
        for i = 1, #pal do
            local c = pal[i]
            if c[1] == r and c[2] == g and c[3] == b then
                state.pcColorIdx = i
                state.pcColorHex = pcHexColor(r, g, b)
                return i
            end
        end
        local idx = #pal + 1
        pal[idx] = { r, g, b }
        state.pcColorIdx = idx
        state.pcColorHex = pcHexColor(r, g, b)
        return idx
    end

    function pc.setColorIndex(i)
        local pal = getPcPalette()
        local idx = clamp(math.floor(tonumber(i) or 1), 1, #pal)
        local c = pal[idx]
        state.pcColorIdx = idx
        state.pcColorHex = pcHexColor(c[1], c[2], c[3])
        return idx
    end

    function pc.selectColorHex(hex)
        local rgb = parseHexColor(hex)
        if not rgb then return nil end
        local idx = pc.setColorRGB(rgb[1], rgb[2], rgb[3])
        state.pcStatus = "Color " .. pcHexColor(rgb[1], rgb[2], rgb[3])
        return idx
    end

    function pc.pickerLiveColor()
        local c = state.pcPickerColor
        if type(c) ~= "table" then
            local r, g, b = pc.colorRGB(state.pcColorIdx)
            c = { r, g, b }
            state.pcPickerColor = c
        end
        return c
    end

    function pc.pickerRefreshLive()
        local f = state.pcPickerField or "hex"
        local draft = tostring(state.pcPickerDraft or "")
        local c = state.pcPickerColor
        if type(c) ~= "table" then c = { 255, 80, 0 } end
        if f == "hex" then
            local h = draft:gsub("[#%s]", "")
            if #h == 6 and h:match("^[0-9a-fA-F]+$") then
                local r, g, b = tonumber(h:sub(1, 2), 16), tonumber(h:sub(3, 4), 16), tonumber(h:sub(5, 6), 16)
                if r and g and b then c = { r, g, b } end
            end
        else
            local raw = draft:gsub("%s", "")
            local v = tonumber(raw)
            if raw:match("^%d+$") and v then
                v = clamp(math.floor(v), 0, 255)
                local idx = (f == "r") and 1 or ((f == "g") and 2 or 3)
                c = { c[1], c[2], c[3] }
                c[idx] = v
            end
        end
        state.pcPickerColor = c
    end

    function pc.openPicker()
        pc.finish()
        cancelPreview()
        state.pcInput = nil
        local r, g, b = pc.colorRGB(state.pcColorIdx)
        state.pcPickerOpen = true
        state.pcPickerField = "hex"
        state.pcPickerReplace = true
        state.pcPickerDraft = pcHexColor(r, g, b)
        state.pcPickerColor = { r, g, b }
        state.pcPickerError = ""
        state.pcStatus = "Color picker"
    end
    function pc.openColorPicker() pc.openPicker() end
    function pc.applyTermPalette(extra) return applyPcTermPalette(extra) end

    function pc.pickerCancel()
        state.pcPickerOpen = false
        state.pcPickerField = nil
        state.pcPickerDraft = ""
        state.pcPickerError = ""
        state.pcPickerReplace = false
        state.pcStatus = "Canceled"
        return true
    end

    function pc.pickerSetField(field)
        if not state.pcPickerOpen then return false end
        if field ~= "hex" and field ~= "r" and field ~= "g" and field ~= "b" then field = "hex" end
        pc.pickerRefreshLive()
        local c = pc.pickerLiveColor()
        state.pcPickerField = field
        state.pcPickerReplace = true
        state.pcPickerError = ""
        if field == "hex" then
            state.pcPickerDraft = pcHexColor(c[1], c[2], c[3])
        else
            local idx = (field == "r") and 1 or ((field == "g") and 2 or 3)
            state.pcPickerDraft = tostring(math.floor(c[idx]))
        end
        return true
    end

    function pc.pickerCycleField(delta)
        local order = { "hex", "r", "g", "b" }
        local cur = 1
        for i, f in ipairs(order) do if f == state.pcPickerField then cur = i break end end
        local nxt = ((cur - 1 + (delta or 1)) % #order) + 1
        return pc.pickerSetField(order[nxt])
    end

    function pc.pickerValueText(field)
        if state.pcPickerField == field then
            local d = tostring(state.pcPickerDraft or "")
            return d .. "_"
        end
        local c = pc.pickerLiveColor()
        if field == "hex" then return pcHexColor(c[1], c[2], c[3]) end
        local idx = (field == "r") and 1 or ((field == "g") and 2 or 3)
        return tostring(math.floor(c[idx]))
    end

    function pc.pickerChar(ch)
        if not state.pcPickerOpen then return false end
        if type(ch) ~= "string" or ch == "" then return false end
        local f = state.pcPickerField or "hex"
        if state.pcPickerReplace then
            state.pcPickerDraft = ""
            state.pcPickerReplace = false
        end
        local draft = tostring(state.pcPickerDraft or "")
        ch = ch:gsub("[%c]", "")
        if ch == "" then return false end
        if f == "hex" then
            ch = ch:gsub("[^#0-9a-fA-F]", "")
            if ch == "" then return false end
            if #draft >= 7 then
                if #draft == 7 and draft:sub(1, 1) == "#" then
                    draft = draft:sub(2)
                else
                    draft = draft:sub(1, 6)
                end
                if #draft >= 7 then draft = draft:sub(1, 7) end
            end
            draft = draft .. ch
            if #draft > 7 then draft = draft:sub(1, 7) end
        else
            ch = ch:gsub("[^0-9]", "")
            if ch == "" then return false end
            if #draft >= 3 then draft = "" end
            draft = draft .. ch
            if #draft > 3 then draft = draft:sub(1, 3) end
        end
        state.pcPickerDraft = draft
        state.pcPickerError = ""
        pc.pickerRefreshLive()
        return true
    end

    function pc.pickerBackspace()
        if not state.pcPickerOpen then return false end
        if state.pcPickerReplace then
            state.pcPickerDraft = ""
            state.pcPickerReplace = false
        else
            state.pcPickerDraft = utf8Backspace(tostring(state.pcPickerDraft or ""))
        end
        state.pcPickerError = ""
        pc.pickerRefreshLive()
        return true
    end

    function pc.pickerApply()
        if not state.pcPickerOpen then return false end
        local f = state.pcPickerField or "hex"
        local draft = tostring(state.pcPickerDraft or "")
        local r, g, b
        if f == "hex" then
            local h = draft:gsub("[%s#]", "")
            if #h ~= 6 or not h:match("^[0-9a-fA-F]+$") then
                state.pcPickerError = Design.t("invalid_hex")
                return false
            end
            r, g, b = tonumber(h:sub(1, 2), 16), tonumber(h:sub(3, 4), 16), tonumber(h:sub(5, 6), 16)
        else
            local raw = draft:gsub("%s", "")
            local v = tonumber(raw)
            if not raw:match("^%d+$") or not v or v < 0 or v > 255 or v ~= math.floor(v) then
                state.pcPickerError = Design.t("invalid_rgb")
                return false
            end
            local c = pc.pickerLiveColor()
            r, g, b = c[1], c[2], c[3]
            if f == "r" then r = v elseif f == "g" then g = v else b = v end
        end
        local idx = pc.setColorRGB(r, g, b)
        state.pcPickerOpen = false
        state.pcPickerField = nil
        state.pcPickerDraft = ""
        state.pcPickerError = ""
        state.pcPickerReplace = false
        state.pcStatus = "Color " .. pcHexColor(r, g, b)
        if isTermBridge then pcall(applyPcTermPalette) end
        return true, idx
    end

    function pc.choose(i)
        pc.finish()
        cancelPreview()
        state.pcActive = clamp(i, 1, #state.pcLayers)
        state.pcStatus = "Layer " .. state.pcActive
    end

    function pc.layer(action)
        local i, ls, l = state.pcActive, state.pcLayers, pc.active()
        if action == "add" or action == "duplicate" then
            if #ls >= maxLayers then state.pcStatus = "12 layers max"; return end
            change(function()
                local new = action == "add" and layer("Layer " .. (#ls + 1)) or copy(l)
                if action == "duplicate" then new.name = utf8Sub(l.name, 1, 19) .. " copy" end
                table.insert(ls, i + 1, new)
                state.pcActive = i + 1
            end, action == "add" and "Layer added" or "Layer copied")
        elseif action == "delete" then
            if #ls == 1 then state.pcStatus = "Keep one layer; use Clear"; return end
            change(function() table.remove(ls, i); state.pcActive = math.min(i, #ls) end, "Layer removed")
        elseif action == "visibility" then
            change(function() l.visible = not l.visible end, l.visible and "Layer hidden" or "Layer visible")
        elseif action == "up" or action == "down" then
            local to = i + (action == "up" and 1 or -1)
            if to < 1 or to > #ls then return end
            change(function() ls[i], ls[to] = ls[to], ls[i]; state.pcActive = to end, "Layer reordered")
        elseif action == "rename" then
            pc.finish()
            state.pcInput = { kind = "rename", value = l.name, replace = true }
        end
    end

    function pc.effect(id)
        local g = pc.active().pixels
        change(function()
            if id == "clear" then
                pc.active().pixels = createEmptyGrid()
            else
                for y = 1, PC_H do
                    for x = 1, (id == "flip" and math.floor(PC_W / 2) or PC_W) do
                        if id == "flip" then
                            local other = PC_W + 1 - x
                            g[y][x], g[y][other] = g[y][other], g[y][x]
                        elseif g[y][x] > 0 then
                            local inverse = {3, 3, 2, 5, 4, 7, 6, 5}
                            local inv = inverse[g[y][x]]
                            if inv then g[y][x] = inv end
                        end
                    end
                end
            end
        end, ({ clear = "Layer cleared", flip = "Layer mirrored", invert = "Layer colors inverted" })[id])
    end

    local function plot(g, x, y, v, size)
        local a = math.floor((size - 1) / 2)
        for py = math.max(1, y - a), math.min(PC_H, y - a + size - 1) do
            for px = math.max(1, x - a), math.min(PC_W, x - a + size - 1) do
                g[py][px] = v
            end
        end
    end

    local function line(x1, y1, x2, y2, stamp)
        local dx, dy = math.abs(x2 - x1), -math.abs(y2 - y1)
        local sx, sy = x1 < x2 and 1 or -1, y1 < y2 and 1 or -1
        local err = dx + dy
        while true do
            stamp(x1, y1)
            if x1 == x2 and y1 == y2 then return end
            local e2 = 2 * err
            if e2 >= dy then err = err + dy; x1 = x1 + sx end
            if e2 <= dx then err = err + dx; y1 = y1 + sy end
        end
    end

    local function shape(id, x1, y1, x2, y2, stamp)
        if id == "line" or x1 == x2 or y1 == y2 then
            line(x1, y1, x2, y2, stamp)
        elseif id == "rect" then
            line(x1,y1,x2,y1,stamp); line(x2,y1,x2,y2,stamp)
            line(x2,y2,x1,y2,stamp); line(x1,y2,x1,y1,stamp)
        else
            local rx, ry = math.abs(x2 - x1) / 2, math.abs(y2 - y1) / 2
            local cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
            local steps = math.ceil(8 * math.max(rx, ry))
            local px, py
            for i = 0, steps do
                local a = 2 * math.pi * i / steps
                local x, y = math.floor(cx + rx * math.cos(a) + 0.5), math.floor(cy + ry * math.sin(a) + 0.5)
                if px then line(px, py, x, y, stamp) else stamp(x, y) end
                px, py = x, y
            end
        end
    end

    function pc.overlay()
        if not state.pcAnchor then return nil end
        local a, b = state.pcAnchor, state.pcPreview or state.pcAnchor
        local g = createEmptyGrid()
        shape(a.tool, a.x, a.y, b.x, b.y, function(x,y) plot(g,x,y,a.color,a.size) end)
        return g
    end

    local function fill(g, x, y, v)
        local target = g[y][x]
        if target == v then return end
        local q = {{x,y}}
        g[y][x] = v
        local function visit(nx, ny)
            if nx >= 1 and nx <= PC_W and ny >= 1 and ny <= PC_H and g[ny][nx] == target then
                g[ny][nx] = v
                q[#q+1] = {nx,ny}
            end
        end
        local i = 1
        while i <= #q do
            local a, b = q[i][1], q[i][2]
            visit(a+1,b); visit(a-1,b); visit(a,b+1); visit(a,b-1)
            i = i + 1
        end
    end

    local function coord(d, cx, cy)
        local cw = tonumber(d.cellW or d.cell) or 1
        local ch = tonumber(d.cellH or d.cell) or 1
        local vx = tonumber(d.viewX) or 1
        local vy = tonumber(d.viewY) or 1
        local px = math.floor((cx - d.x) / cw) + 1 + vx - 1
        local py = math.floor((cy - d.y) / ch) + 1 + vy - 1
        return clamp(px, 1, PC_W), clamp(py, 1, PC_H)
    end

    local function commitShape(x, y)
        local a = state.pcAnchor
        local g = pc.active().pixels
        change(function()
            shape(a.tool,a.x,a.y,x,y,function(px,py) plot(g,px,py,a.color,a.size) end)
        end, "Shape drawn")
    end

    function pc.press(d,cx,cy)
        local x,y = coord(d,cx,cy)
        local tool = d.forceErase and "erase" or state.pcTool
        local color, size = pc.setColorIndex(state.pcColorIdx), state.pcBrushSize
        local l = pc.active()
        d.screenX, d.screenY = cx, cy
        d.lastT = os.clock()
        if d.forceErase then
            -- ПКМ — ластик без смены выбранного инструмента
            if not l.visible then state.pcStatus = "Show active layer to draw"; return end
            pc.finish()
            state.pcBefore = snapshot()
            d.mode, d.lastX, d.lastY, d.grid, d.color, d.size = "pc_draw", x, y, l.pixels, 0, size
            state.drag = d
            plot(d.grid, x, y, 0, size)
            return
        end
        if tool == "pick" then
            local colorPicked = pc.sample(x,y)
            if colorPicked == 0 then state.pcStatus = "Transparent pixel"; return end
            pc.selectTool("brush")
            pc.setColorIndex(colorPicked)
            state.pcStatus = "Color picked " .. pc.currentHex()
            return
        end
        if not l.visible then state.pcStatus = "Show active layer to draw"; return end
        if tool == "fill" then change(function() fill(l.pixels,x,y,color) end,"Layer filled"); return end
        if tool == "brush" or tool == "erase" then
            pc.finish()
            state.pcBefore = snapshot()
            d.mode, d.lastX, d.lastY, d.grid, d.color, d.size = "pc_draw",x,y,l.pixels,tool == "erase" and 0 or color,size
            state.drag = d
            plot(d.grid,x,y,d.color,size)
        elseif state.pcAnchor then
            commitShape(x,y)
        else
            state.pcAnchor = { x=x, y=y, tool=tool, color=color, size=size }
            state.pcPreview = {x=x, y=y}
            d.mode = "pc_shape"
            d.lastX, d.lastY = nil, nil
            d.screenX, d.screenY = cx, cy
            state.drag = d
        end
    end

    function pc.drag(cx,cy,moved)
        local d = state.drag
        if not d or d.mode:sub(1,3) ~= "pc_" then return false end
        if d.mode == "pc_slider" then
            local size=clamp(math.floor((cx-d.left)*7/math.max(1,d.width-1)+0.5)+1,1,8)
            if size==state.pcBrushSize then return false end
            state.pcBrushSize=size
            return true
        end
        local x,y = coord(d,cx,cy)
        if d.mode == "pc_draw" and moved then
            if d.lastX == nil or d.lastY == nil then
                d.lastX, d.lastY = x, y
                plot(d.grid, x, y, d.color, d.size)
                return true
            end
            if d.lastX == x and d.lastY == y then return false end
            line(d.lastX,d.lastY,x,y,function(px,py) plot(d.grid,px,py,d.color,d.size) end)
            d.lastX,d.lastY = x,y
        elseif d.mode == "pc_shape" then
            state.pcPreview = {x=x,y=y}
        else
            return false
        end
        return true
    end

    function pc.release(cx,cy)
        local d = state.drag
        if not d or d.mode:sub(1,3) ~= "pc_" then return false end
        if cx and cy then
            if d.mode == "pc_slider" then
                pc.drag(cx,cy,true)
            elseif d.mode == "pc_draw" then
                pc.drag(cx,cy,true)
            elseif state.pcAnchor then
                local x,y = coord(d,cx,cy)
                if x ~= state.pcAnchor.x or y ~= state.pcAnchor.y then commitShape(x,y) end
            end
        end
        pc.finish()
        return true
    end

    function pc.pathPrompt(kind)
        pc.finish()
        cancelPreview()
        state.pcInput = {kind=kind,value=state.pcPath or defaultPath,replace=true}
    end

    local function cleanGrid(g, maxColor)
        if type(g) ~= "table" or #g ~= PC_H then return nil end
        local out = createEmptyGrid()
        local cap = tonumber(maxColor) or 8
        for y = 1, PC_H do
            if type(g[y]) ~= "table" or #g[y] > PC_W then return nil end
            for x = 1, PC_W do
                local n = g[y][x]
                if n == nil then n = 0 end -- прозрачная клетка (JSON null / nil) -> 0
                if type(n) ~= "number" or n % 1 ~= 0 or n < 0 or n > cap then return nil end
                out[y][x] = n
            end
        end
        return out
    end

    local function cleanPalette(raw)
        local pal = {}
        for i = 1, #PC_BASE_PALETTE do
            local b = PC_BASE_PALETTE[i]
            pal[i] = { b[1], b[2], b[3] }
        end
        if type(raw) == "table" then
            for i = 1, #raw do
                local e = raw[i]
                local r, g, b
                if type(e) == "table" then
                    r, g, b = tonumber(e[1] or e.r), tonumber(e[2] or e.g), tonumber(e[3] or e.b)
                elseif type(e) == "string" then
                    local h = e:match("^%s*#?(%x%x%x%x%x%x)%s*$")
                    if h then r, g, b = tonumber(h:sub(1, 2), 16), tonumber(h:sub(3, 4), 16), tonumber(h:sub(5, 6), 16) end
                end
                if r and g and b then
                    pal[i] = {
                        clamp(math.floor(r), 0, 255),
                        clamp(math.floor(g), 0, 255),
                        clamp(math.floor(b), 0, 255),
                    }
                end
            end
        end
        return pal
    end

    local function decode(raw)
        local value = textutils.unserialiseJSON(raw)
        if type(value) ~= "table" then return nil end
        if value.format == "PhotoCraft" and (value.version == 2 or value.version == 3) then
            if value.width ~= PC_W or value.height ~= PC_H or type(value.layers) ~= "table"
                or #value.layers < 1 or #value.layers > maxLayers then return nil end
            local pal = cleanPalette(value.palette)
            local maxColor = (value.version == 3) and math.max(8, #pal) or 8
            local layers = {}
            for i, l in ipairs(value.layers) do
                if type(l) ~= "table" or type(l.visible) ~= "boolean" or type(l.name) ~= "string" then return nil end
                local g = cleanGrid(l.pixels, maxColor)
                if not g then return nil end
                layers[i] = {name=utf8Sub(l.name:gsub("[%c]", ""),1,24), visible=l.visible, pixels=g}
            end
            local active = tonumber(value.active) or #layers
            return layers, clamp(math.floor(active),1,#layers), pal
        end
        local legacy = cleanGrid(value, 8)
        if legacy then return {{name="Background",visible=true,pixels=legacy}}, 1, nil end
    end

    -- ===== PhotoCraft: пути, безопасная сериализация, сохранение/загрузка =====

    -- Нормализация пути: пробелы по краям, ведущие/двойные слэши, запрещённые <>:"|?* и
    -- управляющие символы; ".." отклоняется; добавляется расширение .pcimg.
    local function normalizePcPath(raw)
        local s = tostring(raw or ""):gsub("\\", "/")
        s = s:match("^%s*(.-)%s*$") or ""
        if s == "" then return nil end
        local parts = {}
        for rawSeg in (s .. "/"):gmatch("([^/]*)/") do
            local seg = rawSeg:gsub('[<>:"|%?%*%c]', "")
            seg = seg:match("^%s*(.-)%s*$") or ""
            if seg == ".." then return nil end
            seg = seg:gsub("[%s%.]+$", "")
            if seg ~= "" and seg ~= "." then parts[#parts + 1] = seg end
        end
        local path = table.concat(parts, "/")
        if path == "" then return nil end
        if not path:lower():match("%.pcimg$") then path = path .. ".pcimg" end
        if (path:match("([^/]+)$") or path) == ".pcimg" then return nil end
        return path
    end
    pc.normalizePath = normalizePcPath

    local function pcOutOfSpace(free)
        local kb = math.max(0, math.floor((tonumber(free) or 0) / 1024))
        return string.format("Out of space (%d KB free)", kb)
    end

    local function pcFreeSpace(dir)
        if type(fs) ~= "table" or type(fs.getFreeSpace) ~= "function" then return nil end
        local ok, v = pcall(fs.getFreeSpace, dir)
        if ok and type(v) == "number" then return v end
        return nil
    end

    local function pcPathExists(p)
        local ok, e = pcall(fs.exists, p)
        return ok and e == true
    end

    local function pcCleanErr(e)
        e = tostring(e or ""):gsub("^.-:%d+:%s*", "")
        return (e:gsub("%s+", " "):sub(1, 60))
    end

    -- Пиксель -> индекс палитры: число (индекс, 0 = прозрачный), "#RRGGBB", {r,g,b}; nil/мусор -> 0.
    local function pcResolvePixel(v, pal, lookup)
        if type(v) == "number" and v == v and v >= 0 and v < 1e9 then
            local n = math.floor(v)
            if n == v then
                if n > #pal then n = #pal end
                return n
            end
            return 0
        end
        local r, g, b
        if type(v) == "string" then
            local h = v:match("^%s*#?(%x%x%x%x%x%x)%s*$")
            if h then r, g, b = tonumber(h:sub(1, 2), 16), tonumber(h:sub(3, 4), 16), tonumber(h:sub(5, 6), 16) end
        elseif type(v) == "table" then
            r, g, b = tonumber(v[1] or v.r), tonumber(v[2] or v.g), tonumber(v[3] or v.b)
        end
        if not (r and g and b and r == r and g == g and b == b) then return 0 end
        r, g, b = clamp(math.floor(r), 0, 255), clamp(math.floor(g), 0, 255), clamp(math.floor(b), 0, 255)
        local key = r .. "," .. g .. "," .. b
        local idx = lookup[key]
        if not idx then
            idx = #pal + 1
            if idx > 256 then idx = 256 else pal[idx] = { r, g, b } end
            lookup[key] = idx
        end
        return idx
    end

    -- Снимок холста для файла: только простые сериализуемые данные (числа/строки/boolean/таблицы),
    -- без функций/userdata/ссылок на state; все клетки — валидные индексы палитры (nil -> 0).
    local function buildSavePayload()
        local src = getPcPalette()
        local pal, lookup = {}, {}
        for i = 1, math.max(1, #src) do
            local c = src[i]
            local r = clamp(math.floor(tonumber(type(c) == "table" and (c[1] or c.r) or 0) or 0), 0, 255)
            local g = clamp(math.floor(tonumber(type(c) == "table" and (c[2] or c.g) or 0) or 0), 0, 255)
            local b = clamp(math.floor(tonumber(type(c) == "table" and (c[3] or c.b) or 0) or 0), 0, 255)
            pal[i] = { r, g, b }
            local key = r .. "," .. g .. "," .. b
            lookup[key] = lookup[key] or i
        end
        if #pal < 1 then pal = cleanPalette(nil) end
        local layersOut = {}
        local ls = state.pcLayers
        local n = type(ls) == "table" and math.min(#ls, maxLayers) or 0
        for i = 1, n do
            local l = ls[i]
            if type(l) == "table" then
                local px = type(l.pixels) == "table" and l.pixels or nil
                local grid = {}
                for y = 1, PC_H do
                    local row = px and px[y] or nil
                    local out = {}
                    for x = 1, PC_W do
                        out[x] = pcResolvePixel(type(row) == "table" and row[x] or nil, pal, lookup)
                    end
                    grid[y] = out
                end
                local nm = tostring(l.name or ("Layer " .. i)):gsub("[%c]", "")
                layersOut[#layersOut + 1] = { name = utf8Sub(nm, 1, 24), visible = (l.visible ~= false), pixels = grid }
            end
        end
        if #layersOut == 0 then
            local l = layer("Background")
            layersOut[1] = { name = l.name, visible = true, pixels = l.pixels }
        end
        return {
            format = "PhotoCraft", version = 3, width = PC_W, height = PC_H,
            active = clamp(math.floor(tonumber(state.pcActive) or 1), 1, #layersOut),
            layers = layersOut, palette = pal,
        }
    end

    local function pcOpenWrite(path)
        local ok, fh, err = pcall(fs.open, path, "w")
        if not ok then return nil, tostring(fh) end
        if not fh then return nil, tostring(err or "cannot open file") end
        return fh
    end

    -- Запись файла целиком с pcall; при ошибке удаляет недописанный файл и возвращает
    -- (false, короткий статус). freeDir — папка для оценки свободного места в сообщении.
    local function pcWriteFile(path, data, freeDir)
        local function mapErr(e)
            local low = tostring(e or ""):lower()
            if low:find("space", 1, true) then return pcOutOfSpace(pcFreeSpace(freeDir) or 0) end
            if low:find("read%-only") or low:find("read only") or low:find("access denied") then return "Read-only" end
            if low:find("invalid path") or low:find("bad path") then return "Bad path" end
            if low:find("too many files") then return "Too many files open" end
            return "Write err: " .. pcCleanErr(e)
        end
        local fh, oerr = pcOpenWrite(path)
        if not fh then return false, mapErr(oerr) end
        local okW, wErr = pcall(function()
            local w, werr = fh.write(data)
            if w == false then error(tostring(werr or "write failed"), 0) end
        end)
        local okC, cErr = pcall(function() fh.close() end)
        if not okW then
            pcall(fs.delete, path)
            return false, mapErr(wErr)
        end
        if not okC then
            pcall(fs.delete, path)
            return false, mapErr(cErr)
        end
        return true
    end

    function pc.load(rawPath)
        local path = normalizePcPath(rawPath or state.pcPath or defaultPath)
        if not path then state.pcStatus = "Bad path"; return false end
        local exists, isDir, sz = false, false, 0
        pcall(function()
            exists = fs.exists(path) == true
            isDir = fs.isDir(path) == true
            if exists and not isDir then sz = tonumber(fs.getSize(path)) or 0 end
        end)
        if not exists or isDir then state.pcStatus = "File not found"; return false end
        if sz > 160000 then state.pcStatus = "File too large"; return false end
        local ok, layers, active, pal = pcall(function()
            local f = assert(fs.open(path, "r"))
            local readOK, raw = pcall(f.readAll)
            f.close()
            if not readOK then error(raw) end
            return decode(raw)
        end)
        if not ok or not layers then state.pcStatus = "Invalid PhotoCraft file"; return false end
        change(function()
            state.pcLayers, state.pcActive, state.pcPath = layers, active, path
            if type(pal) == "table" then state.pcPalette = cleanPalette(pal) end
            getPcPalette()
            state.pcColorIdx = clamp(tonumber(state.pcColorIdx) or 1, 1, #getPcPalette())
        end, "Opened " .. fs.getName(path), true)
        return true
    end

    function pc.new()
        change(function()
            state.pcLayers, state.pcActive, state.pcPath = {layer("Background")}, 1, nil
            state.pcPalette = cleanPalette(nil)
            state.pcColorIdx = 1
        end, "New project", true)
    end

    -- Сохранение: (true) | (false, короткая причина). Статус всегда короткий и понятный.
    function pc.save(rawPath)
        pc.finish()
        state.pcSaveError = nil
        local path = normalizePcPath(rawPath)
        if not path then state.pcStatus = "Bad path"; return false, "Bad path" end
        local function fail(msg, full)
            state.pcStatus = msg
            state.pcSaveError = full ~= nil and tostring(full) or msg
            return false, msg
        end
        -- 1) Снимок холста и сериализация (ошибки не роняют ОС)
        local okB, payload = pcall(buildSavePayload)
        if not okB or type(payload) ~= "table" then return fail("Serialize err", payload) end
        local okS, data = pcall(textutils.serialiseJSON, payload)
        if not okS or type(data) ~= "string" then return fail("Serialize err", data) end
        if #data > 150000 then return fail("Too large") end
        -- 2) Проверки пути
        local isDir = false
        pcall(function() isDir = fs.isDir(path) == true end)
        if isDir then return fail("Bad path", "target is a directory") end
        if type(fs.isReadOnly) == "function" then
            local okRO, ro = pcall(fs.isReadOnly, path)
            if okRO and ro == true then return fail("Read-only") end
        end
        local dir = fs.getDir(path)
        local targetDir = (dir ~= "" and dir or "/")
        if dir ~= "" then
            local dex, ddir = false, false
            pcall(function() dex = fs.exists(dir) == true; ddir = fs.isDir(dir) == true end)
            if dex and not ddir then return fail("Bad path", "parent is not a directory") end
            if not dex then
                local missing, cur = 0, dir
                while cur ~= "" do
                    local e = false
                    pcall(function() e = fs.exists(cur) == true end)
                    if e then break end
                    missing = missing + 1
                    cur = cur:match("^(.*)/[^/]+$") or ""
                end
                local f0 = pcFreeSpace(targetDir)
                if f0 ~= nil and f0 < missing * 500 then return fail(pcOutOfSpace(f0)) end
                local okM, mErr = pcall(fs.makeDir, dir)
                if not okM then
                    local e = tostring(mErr or "")
                    if e:lower():find("space", 1, true) then return fail(pcOutOfSpace(pcFreeSpace(targetDir) or 0), mErr) end
                    return fail("Bad path", mErr)
                end
            end
        end
        -- 3) Свободное место. В CC файл/папка стоят минимум 500 байт (MINIMUM_FILE_SIZE);
        -- при перезаписи старый файл освобождает max(500, oldSize).
        local oldExists = pcPathExists(path)
        local oldSize = 0
        if oldExists then pcall(function() oldSize = tonumber(fs.getSize(path)) or 0 end) end
        local size = #data
        local cost = math.max(500, size)
        local tmp = path .. ".tmp"
        local tmpExists, tmpIsDir, tmpSize = false, false, 0
        pcall(function()
            tmpExists = fs.exists(tmp) == true
            tmpIsDir = tmpExists and fs.isDir(tmp) == true
            if tmpExists and not tmpIsDir then tmpSize = tonumber(fs.getSize(tmp)) or 0 end
        end)
        local free = pcFreeSpace(targetDir)
        local canAtomic = not tmpIsDir and (free == nil or (free + (tmpExists and math.max(500, tmpSize) or 0) >= cost))
        local canDirect = oldExists and (free == nil or (free + math.max(500, oldSize) >= cost))
        if not canAtomic and not canDirect then
            return fail(pcOutOfSpace(free or 0))
        end
        if canAtomic then
            -- 4a) Атомарно: <path>.tmp -> close -> delete(path) -> move(tmp, path)
            local okW, wMsg = pcWriteFile(tmp, data, targetDir)
            if not okW then
                if tmpExists and not tmpIsDir then pcall(fs.delete, tmp) end
                return fail(wMsg or "Write err")
            end
            local sz = nil
            pcall(function() sz = tonumber(fs.getSize(tmp)) end)
            if sz ~= nil and sz ~= size then
                pcall(fs.delete, tmp)
                return fail("Write err: size mismatch")
            end
            if pcPathExists(path) then
                local okD, dErr = pcall(fs.delete, path)
                if not okD then
                    pcall(fs.delete, tmp)
                    return fail("Replace err: " .. pcCleanErr(dErr), dErr)
                end
            end
            local okM, mErr = pcall(fs.move, tmp, path)
            if not okM then
                pcall(fs.delete, tmp)
                return fail("Replace err: " .. pcCleanErr(mErr), mErr)
            end
        else
            -- 4b) Места на .tmp+старый файл не хватает, но перезапись поверх старого помещается:
            -- пишем напрямую с уже выполненной проверкой размера данных.
            local okW, wMsg = pcWriteFile(path, data, targetDir)
            if not okW then return fail(wMsg or "Write err") end
        end
        state.pcPath = path
        state.pcStatus = "Saved " .. fs.getName(path)
        return true
    end

    -- Отмена диалога ввода (Cancel/Esc/пустое имя): для сохранения — "Save cancelled".
    function pc.cancelInput()
        local input = state.pcInput
        state.pcInput = nil
        local kind = type(input) == "table" and input.kind or nil
        if kind == "save" then state.pcStatus = "Save cancelled"
        elseif kind == "load" then state.pcStatus = "Open cancelled"
        else state.pcStatus = "Canceled" end
        return true
    end

    -- Короткая строка статуса: статус важнее префикса и не обрезается на Pocket.
    function pc.statusLine(prefix, suffix, maxChars)
        prefix, suffix = tostring(prefix or ""), tostring(suffix or "")
        maxChars = math.max(1, math.floor(tonumber(maxChars) or 1))
        local full = prefix .. suffix
        if #full <= maxChars then return full end
        local tail = " | " .. suffix
        if #tail <= maxChars then
            local room = maxChars - #tail
            if room > 3 then return utf8Sub(prefix, 1, room - 3) .. "..." .. tail end
            return tail
        end
        if #suffix <= maxChars then return suffix end
        return utf8Sub(suffix, 1, math.max(1, maxChars - 1)) .. "~"
    end

    function pc.confirm()
        local input = state.pcInput
        if not input then return end
        local value = tostring(input.value or ""):match("^%s*(.-)%s*$")
        if value == "" then
            if input.kind == "rename" then state.pcStatus = "Enter a value"; return end
            state.pcInput = nil
            state.pcStatus = input.kind == "save" and "Save cancelled" or "Open cancelled"
            return
        end
        state.pcInput = nil
        if input.kind == "rename" then
            change(function() pc.active().name = utf8Sub(value:gsub("[%c]", ""), 1, 24) end, "Layer renamed")
            return
        end
        local path = normalizePcPath(value)
        if not path then state.pcStatus = "Bad path"; return end
        if input.kind == "load" then
            pc.load(path)
        elseif pcPathExists(path) and not input.confirmed then
            local isDirP = false
            pcall(function() isDirP = fs.isDir(path) == true end)
            if isDirP then state.pcStatus = "Bad path"; return end
            state.pcInput = { kind = "save", value = path, confirmed = true, replace = false }
            state.pcStatus = "Enter to overwrite; Esc cancels"
        else
            pc.save(path)
        end
    end

    function pc.key(k)
        if state.pcInput then
            local input = state.pcInput
            if k == keys.escape then pc.cancelInput()
            elseif k == keys.enter or k == keys.numPadEnter then pc.confirm()
            elseif k == keys.backspace then backspaceActive()
            else return false end
            return true
        end
        if state.pcPickerOpen then
            if k == keys.escape then pc.pickerCancel(); return true end
            if k == keys.enter or k == keys.numPadEnter then pc.pickerApply(); return true end
            if k == keys.tab then pc.pickerCycleField(1); return true end
            if k == keys.backspace then pc.pickerBackspace(); return true end
            return true
        end
        if k == keys.escape then pc.finish(); cancelPreview(); return true end
        if k == keys.c then pc.openPicker(); return true end
        if k == keys.t then
            state.pcTermText = not state.pcTermText
            state.pcTermTextMode = state.pcTermText
            state.pcStatus = state.pcTermText and "Text mode (■)" or "Color background mode"
            return true
        end
        if k == keys.left or k == keys.right or k == keys.up or k == keys.down then
            local step = 1
            if k == keys.left then state.pcTermViewX = math.max(1, (tonumber(state.pcTermViewX) or 1) - step)
            elseif k == keys.right then state.pcTermViewX = (tonumber(state.pcTermViewX) or 1) + step
            elseif k == keys.up then state.pcTermViewY = math.max(1, (tonumber(state.pcTermViewY) or 1) - step)
            elseif k == keys.down then state.pcTermViewY = (tonumber(state.pcTermViewY) or 1) + step end
            return true
        end
        if k == keys.leftBracket or k == keys.minus then pc.brush(-1); return true end
        if k == keys.rightBracket or k == keys.equals then pc.brush(1); return true end
        if k == keys.z then pc.history(false); return true end
        if k == keys.y then pc.history(true); return true end
        for key, tool in pairs({b="brush",e="erase",l="line",r="rect",o="ellipse",f="fill",p="pick"}) do
            if k == keys[key] then pc.selectTool(tool); return true end
        end
        return false
    end
end

function pushConsole(txt)
    state.consoleLog[#state.consoleLog + 1] = tostring(txt)
    if #state.consoleLog > 40 then
        table.remove(state.consoleLog, 1)
    end
end

function resolveAppQuery(token)
    local tokenFold = foldText(token)
    if tokenFold == "" then return nil end
    for _, def in ipairs(appDefs) do
        local candidates = {
            def.id, def.title, def.label or "",
            Design.appLabel(def.id, "ru"), Design.appLabel(def.id, "en"),
        }
        if type(def.aliases) == "table" then
            for _, alias in ipairs(def.aliases) do candidates[#candidates + 1] = alias end
        end
        for _, c in ipairs(candidates) do
            local cf = foldText(c)
            if cf == tokenFold or cf:find(tokenFold, 1, true) then
                return def.id
            end
        end
    end
    return nil
end

function pkgCommand(rest)
    local args = {}
    for word in tostring(rest or ""):gmatch("%S+") do args[#args + 1] = word end
    local sub = (args[1] or "list"):lower()
    if sub == "list" or sub == "help" then
        local builtin, optional = {}, {}
        for _, def in ipairs(appDefs) do
            if not def.hiddenInGrid then
                if def.optional then
                    local status = appStore.isHidden(def.id) and Design.t("pkg_available") or Design.t("pkg_installed")
                    optional[#optional + 1] = def.id .. " [" .. status .. "]"
                else
                    builtin[#builtin + 1] = def.title
                end
            end
        end
        pushConsole(Design.t("pkg_list_header") .. ":")
        pushConsole("  " .. Design.t("pkg_builtin") .. ": " .. table.concat(builtin, ", "))
        pushConsole("  " .. Design.t("pkg_available") .. ": " .. table.concat(optional, ", "))
        local diskApps = appStore.scanDisks()
        if #diskApps > 0 then
            local names = {}
            for _, e in ipairs(diskApps) do names[#names + 1] = e.id end
            pushConsole("  " .. Design.t("sys_floppy") .. ": " .. table.concat(names, ", "))
        end
        pushConsole(Design.t("pkg_usage"))
        return true
    elseif sub == "install" and args[2] then
        local id = resolveAppQuery(args[2]) or args[2]:lower()
        local def = appStore.find(id)
        if not def then
            local okD, msgD = appStore.pkgInstallFromDisk(id)
            if okD then
                pushConsole(msgD)
            else
                pushConsole(Design.format("pkg_not_found", args[2]))
            end
            return true
        end
        local ok, msg = appStore.pkgInstall(id)
        pushConsole(msg or (ok and Design.format("pkg_installed_ok", def.title) or Design.format("pkg_not_found", args[2])))
        return true
    elseif sub == "remove" or sub == "uninstall" then
        if not args[2] then pushConsole(Design.t("pkg_usage")); return true end
        local id = resolveAppQuery(args[2]) or args[2]:lower()
        local ok, msg = appStore.pkgRemove(id)
        pushConsole(msg or Design.format("pkg_not_found", args[2]))
        return true
    elseif sub == "export" then
        if not args[2] then pushConsole(Design.t("pkg_usage")); return true end
        local id = resolveAppQuery(args[2]) or args[2]:lower()
        local disk = appStore.disk()
        if not disk then pushConsole(Design.t("pkg_no_disk")); return true end
        local ok, msg = appStore.exportToDisk(id, disk)
        pushConsole(msg or Design.format("pkg_not_found", args[2]))
        return true
    elseif sub == "install-disk" or sub == "from-disk" then
        if not args[2] then pushConsole(Design.t("pkg_usage")); return true end
        local id = resolveAppQuery(args[2]) or args[2]:lower()
        local ok, msg = appStore.pkgInstallFromDisk(id)
        if not ok then
            pushConsole(Design.format("pkg_disk_not_found", args[2]))
        else
            pushConsole(msg)
        end
        return true
    end
    pushConsole(Design.t("pkg_usage"))
    return true
end

-- Команда запуска внешнего .lua через Консоль (run file.lua / file.lua)
function resolveConsoleScriptPath(cmd)
    local target = tostring(cmd or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local first, rest = target:match("^(%S+)%s+(.+)$")
    if first and rest then
        local p = first:lower()
        if p == "run" or p == "lua" or p == "exec" or p == "runlua" then
            target = rest:gsub("^%s+", ""):gsub("%s+$", "")
        end
    end
    target = target:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1"):gsub("^/+", "")
    if not target:lower():match("%.lua$") then return nil end
    local candidates = { target, "apps/" .. target }
    for _, p in ipairs(candidates) do
        local okE, exists = pcall(fs.exists, p)
        if okE and exists then
            local isDir = false
            pcall(function() isDir = fs.isDir(p) end)
            if not isDir then return p end
        end
    end
    return nil
end

function requestConsoleScript(path)
    local p = tostring(path or ""):gsub("^/+", "")
    if p:sub(1, 5) == "apps/" then
        -- Уже в /apps/: запускаем один раз без вопроса о сохранении
        local ok, err = pcall(Store.runOnceConsole, p)
        if not ok then pushConsole(Design.format("console_script_error", tostring(err))) end
        return
    end
    state.scriptPrompt = { path = p, name = fs.getName(p) }
end

function resolveScriptPrompt(yes)
    local pr = state.scriptPrompt
    state.scriptPrompt = nil
    if not pr then return end
    if yes then
        local ok, appId, target, title = Store.installLocalCopy(pr.path, nil)
        if ok then
            pushConsole(Design.format("console_saved_app", tostring(title or pr.name or appId)))
            if type(openApp) == "function" then pcall(openApp, appId) end
        else
            pushConsole(Design.format("console_script_error", tostring(target or appId or "error")))
        end
    else
        local okRun, errRun = pcall(Store.runOnceConsole, pr.path)
        if not okRun then pushConsole(Design.format("console_script_error", tostring(errRun))) end
    end
end

function runConsoleCommand(raw)
    if type(resetCursorBlink) == "function" then resetCursorBlink() end
    local cmd = tostring(raw or ""):match("^%s*(.-)%s*$")
    if cmd == "" then return end
    pushConsole("> " .. cmd)
    state.consoleHistory[#state.consoleHistory + 1] = cmd
    state.consoleHistIdx = #state.consoleHistory + 1

    local low = cmd:lower()
    if low == "clear" or low == "cls" then
        state.consoleLog = {}
        return
    elseif low == "help" then
        pushConsole("Commands: help, info, ls, time, pkg, reboot, clear, print <file|text>, print_test, rsreset, rsstate")
        pushConsole("Packages: pkg list | pkg install snake | pkg remove snake")
        pushConsole("Transfer: pkg export snake | pkg install-disk snake")
        pushConsole("Or type any Lua expression (e.g. 2+2)")
        return
    elseif low == "pkg" or low:match("^pkg%s") then
        pkgCommand(cmd:match("^%S+%s*(.-)$"))
        return
    elseif low == "rsreset" or low == "rsreset off" then
        if type(RedstoneState) == "table" and type(RedstoneState.resetAll) == "function" then
            if low == "rsreset off" then
                local okR, resR = RedstoneState.resetAll({ autoRestore = false })
                if okR then pushConsole("Redstone outputs reset; autoRestore disabled")
                else pushConsole("Redstone outputs reset; autoRestore disabled (save: " .. tostring(resR) .. ")") end
            else
                local okR, resR = RedstoneState.resetAll()
                if okR then pushConsole("Redstone outputs reset (all sides 0); saved state updated")
                else pushConsole("Redstone outputs reset (all sides 0); save failed: " .. tostring(resR)) end
            end
        else
            pushConsole("RedstoneState module not loaded")
        end
        return
    elseif low == "rsstate" or low == "rsstatus" then
        if type(RedstoneState) == "table" and type(RedstoneState.getSettings) == "function" then
            local st = RedstoneState.getSettings() or {}
            pushConsole(string.format("Redstone state: autoRestore=%s restoreBundled=%s IN=%s OUT=%s file=%s",
                tostring(st.autoRestore ~= false), tostring(st.restoreBundled ~= false),
                tostring(st.inSide or "back"), tostring(st.outSide or "front"), tostring(RedstoneState.FILE)))
            if type(RedstoneState.getWarning) == "function" and RedstoneState.getWarning() then
                pushConsole("Warning: " .. tostring(RedstoneState.getWarning()))
            end
        else
            pushConsole("RedstoneState module not loaded")
        end
        return
    elseif low == "reboot" then
        os.reboot()
        return
    elseif low == "print_test" or low == "printtest" or low == "font_test" or low == "fonttest" then
        local okT, resT = PrintService.printFontTest()
        if okT then
            pushConsole("Font test sheet sent to printer")
        else
            pushConsole(tostring(resT or "Print failed"))
        end
        return
    elseif low == "print" or low:match("^print%s") then
        local arg = cmd:match("^%S+%s*(.-)$")
        if arg == nil or arg == "" then
            pushConsole("Usage: print <file|text>")
            return
        end
        local okP, resP = PrintService.printFile(arg)
        if okP then
            pushConsole(Design.t("print_sent"))
        else
            pushConsole(tostring(resP or Design.t("print_no_printer")))
        end
        return
    elseif low == "info" then
        pushConsole(string.format("Axis %s | %dx%d px (%s)", tostring(releaseInfo.version), W, H, isPocket and "Pocket" or "Desktop"))
        return
    elseif low == "time" then
        pushConsole("World time: " .. formatClock() .. " (Day " .. gameDayNumber() .. ")")
        return
    elseif low == "ls" or low == "dir" then
        local list = fs.list("")
        pushConsole("/ : " .. table.concat(list, ", "))
        return
    end

    local scriptPath = resolveConsoleScriptPath(cmd)
    if scriptPath then
        requestConsoleScript(scriptPath)
        return
    end

    local loader = loadstring or load
    local fn, err = loader("return " .. cmd)
    if not fn then
        fn, err = loader(cmd)
    end
    if not fn then
        pushConsole("Syntax error: " .. tostring(err):gsub("^%[string \".-\"%]:%d+: ", ""))
        return
    end
    local ok, res = pcall(fn)
    if not ok then
        pushConsole("Runtime error: " .. tostring(res))
    elseif res ~= nil then
        pushConsole(tostring(res))
    else
        pushConsole("OK")
    end
end

-- Калькулятор
calcPress = function(key)
    Functionality.calcPress(state.calc, key)
end

axisGames = {}
do
    local boardW, boardH = 24, 12
    local game = {}

    local function occupy(p,x,y) return p.x==x and p.y==y end

    local function food(g)
        local empty = {}
        for y=1,boardH do
            for x=1,boardW do
                local used=false
                for _,p in ipairs(g.body) do if occupy(p,x,y) then used=true;break end end
                if not used then empty[#empty+1]={x=x,y=y} end
            end
        end
        return #empty>0 and empty[math.random(#empty)] or nil
    end

    function axisGames.isApp(id) return id=="snake" or id=="dino" end

    function axisGames.start(id, active)
        local best=game[id] and game[id].best or 0
        if id=="snake" then
            local g={body={{x=8,y=6},{x=7,y=6},{x=6,y=6}},
                dx=1,dy=0,status=active and "play" or "ready",score=0,best=best,nextTick=os.clock()+0.16}
            g.food=food(g)
            game[id]=g
        else
            game[id]={y=0,v=0,objects={{x=22,h=2}},status=active and "play" or "ready",
                score=0,best=best,nextTick=os.clock()+0.065,spawn=20}
        end
        return game[id]
    end

    local function get(id) return game[id] or axisGames.start(id,false) end

    local function score(g,n)
        g.score=g.score+n
        g.best=math.max(g.best,g.score)
    end

    function axisGames.direction(x,y)
        local g=get("snake")
        if g.status=="ready" then g=axisGames.start("snake",true) end
        if g.status~="play" or g.turn or (x==-g.dx and y==-g.dy) then return end
        g.turn={x,y}
    end

    function axisGames.jump()
        local g=get("dino")
        if g.status~="play" then g=axisGames.start("dino",true) end
        if g.y<=0 then g.v=1.48 end
    end

    function axisGames.key(id,k,held)
        if k==keys.escape then closeApp(id); return true end
        if held then return false end
        if k==keys.r or k==keys.enter or k==keys.numPadEnter then
            axisGames.start(id,true); return true
        end
        if id=="snake" then
            if k==keys.up or k==keys.w then axisGames.direction(0,-1)
            elseif k==keys.down or k==keys.s then axisGames.direction(0,1)
            elseif k==keys.left or k==keys.a then axisGames.direction(-1,0)
            elseif k==keys.right or k==keys.d then axisGames.direction(1,0)
            else return false end
        elseif k==keys.space or k==keys.up or k==keys.w then axisGames.jump()
        else return false end
        return true
    end

    function axisGames.step(id, now)
        if not axisGames.isApp(id) then return false end
        local g=get(id)
        if g.status~="play" or now<g.nextTick then return false end
        if now-g.nextTick>0.45 then
            g.nextTick=now+(id=="snake" and 0.16 or 0.065)
            return false
        end
        if id=="snake" then
            g.nextTick=now+math.max(0.075,0.16-g.score*0.003)
            if g.turn then g.dx,g.dy=g.turn[1],g.turn[2];g.turn=nil end
            local head=g.body[1]
            local x,y=head.x+g.dx,head.y+g.dy
            local eat=g.food and occupy(g.food,x,y)
            if x<1 or x>boardW or y<1 or y>boardH then g.status="dead";return true end
            for i=1,#g.body-(eat and 0 or 1) do
                if occupy(g.body[i],x,y) then g.status="dead";return true end
            end
            table.insert(g.body,1,{x=x,y=y})
            if eat then
                score(g,1)
                g.food=food(g)
                if not g.food then g.status="won" end
            else table.remove(g.body) end
        else
            g.nextTick=now+0.065
            g.y=math.max(0,g.y+g.v)
            g.v=g.y>0 and (g.v-0.22) or 0
            local speed=math.min(1.0,0.54+g.score*0.002)
            for i=#g.objects,1,-1 do
                local o=g.objects[i]
                o.x=o.x-speed
                if o.x<0 then table.remove(g.objects,i)
                elseif o.x<5.7 and o.x+1.15>4 and g.y<o.h-0.12 then
                    g.status="dead"
                    return true
                end
            end
            g.spawn=g.spawn-speed
            if g.spawn<=0 then
                g.objects[#g.objects+1]={x=boardW,h=math.random(2,3)}
                g.spawn=math.random(11,17)
            end
            score(g,1)
        end
        return true
    end

    function axisGames.draw(id,th,x,y,w,h)
        local g=get(id)
        local bh=sp(17)
        local gap=sp(3)
        local bodyH=h-bh*2-gap*2
        local cell=math.floor(math.min((w-2*gap)/boardW,(bodyH-2*gap)/boardH))
        local dark={26,27,32}; local c={51,58,66}; local green={112,227,151}; local red={238,119,99}
        local function button(label,bx,by,bw,fn)
            drawBox(bx,by,bw,bh,sp(4),c,true)
            drawBox(bx,by,bw,bh,sp(4),th.accent,false)
            drawCenteredLabel(label,bx+bw/2,by+sp(3),{243,244,249},8)
            addZone(bx,by,bw-1,bh-1,fn)
        end
        drawBox(x,y,w,h,sp(5),dark,true)
        drawLabel("Score "..g.score.."  Best "..g.best,x+gap,y+sp(4),{229,231,236},8,"bold")
        button("Exit",x+w-sp(31),y,sp(31),function() closeApp(id) end)
        if cell<1 then
            drawLabel("Screen too small.",x+gap,y+bh+gap,{229,231,236},8)
            return
        end
        local bx=x+math.floor((w-cell*boardW)/2)
        local by=y+bh+gap+math.floor((bodyH-cell*boardH)/2)
        local actualW,actualH=cell*boardW,cell*boardH
        drawBox(bx,by,actualW,actualH,0,{17,19,23},true)
        drawBox(bx,by,actualW,actualH,0,c,false)
        local function rect(rx,ry,rw,rh,col)
            gpu.fillRect(disp,math.floor(bx+rx*cell),math.floor(by+ry*cell),
                math.max(1,math.floor(rw*cell)),math.max(1,math.floor(rh*cell)),col[1],col[2],col[3])
        end
        if id=="snake" then
            if g.food then rect(g.food.x-1,g.food.y-1,0.84,0.84,red) end
            for i=#g.body,1,-1 do
                local p=g.body[i]
                rect(p.x-1,p.y-1,0.92,0.92,i==1 and {208,255,194} or green)
            end
        else
            rect(0,boardH-1,boardW,0.18,c)
            local ground=boardH-1
            rect(4.15,ground-g.y-1.6,1.35,1.15,green)
            rect(4.7,ground-g.y-2.2,0.9,0.75,green)
            rect(3.75,ground-g.y-1.25,0.5,0.55,green)
            rect(4.3,ground-g.y-0.6,0.4,0.6,green)
            rect(5.1,ground-g.y-0.6,0.4,0.6,green)
            for _,o in ipairs(g.objects) do rect(o.x,ground-o.h,0.85,o.h,red) end
        end
        if g.status~="play" then
            local label=({ready=id=="snake" and "SNAKE" or "DINO RUN",dead="GAME OVER",won="BOARD CLEAR"})[g.status]
            local w2=math.min(actualW-sp(4),sp(123))
            local y2=by+math.floor(actualH/2)-bh
            drawBox(bx+(actualW-w2)/2,y2,w2,bh,sp(4),c,true)
            drawCenteredLabel(label,bx+actualW/2,y2+sp(4),{243,244,249},9,"bold")
            button(g.status=="ready" and "Play" or "Retry",bx+(actualW-w2)/2,y2+bh+gap,w2,
                function() axisGames.start(id,true) end)
        elseif id=="dino" then
            addZone(bx,by,actualW-1,actualH-1,axisGames.jump)
        end
        local footer=y+h-bh
        if id=="dino" then
            drawLabel("Space / Tap",x+gap,footer+sp(4),{201,207,218},8)
            button("Jump",x+w-sp(37),footer,sp(37),axisGames.jump)
        else
            drawLabel("WASD / Arrows",x+gap,footer+sp(4),{201,207,218},8)
            button("Restart",x+w-sp(44),footer,sp(44),function() axisGames.start(id,true) end)
        end
    end

    -- Компактный текстовый рендер игр для терминального режима (Pocket / без DirectGPU)
    function axisGames.drawTerm(id, T)
        local g = get(id)
        local tw, th = T.tw, T.th
        local C = T.C
        local boardX = math.max(1, math.floor((tw - boardW) / 2) + 1)
        local boardY = 5
        T.fill(1, 3, tw, 1, C.panel)
        local scoreTxt = "Score " .. g.score .. " Best " .. g.best
        T.put(2, 3, scoreTxt, C.fg, C.panel)
        T.put(tw - 8, 3, "[Restart]", C.muted, C.panel)
        T.zone(tw - 8, 3, 9, 1, function() axisGames.start(id, true) end)

        for y = 1, boardH do
            T.fill(boardX, boardY + y - 1, boardW, 1, C.bg)
        end
        if id == "snake" then
            if g.food then T.put(boardX + g.food.x - 1, boardY + g.food.y - 1, "*", C.err, C.bg) end
            for i = #g.body, 1, -1 do
                local p = g.body[i]
                local ch = (i == 1) and "@" or "o"
                T.put(boardX + p.x - 1, boardY + p.y - 1, ch, i == 1 and C.fg or C.ok, C.bg)
            end
        else
            local ground = boardH - 1
            for x = 1, boardW do T.put(boardX + x - 1, boardY + ground, "_", C.ok, C.bg) end
            local dx = 4
            local gy = ground - math.floor(g.y + 0.5)
            local function dc(offx, yoff, ch)
                local yy = gy + yoff
                if yy >= 1 and yy < ground then
                    T.put(boardX + dx + offx, boardY + yy - 1, ch, C.ok, C.bg)
                end
            end
            dc(0, -2, "D"); dc(0, -1, "D"); dc(0, 0, "d")
            for _, o in ipairs(g.objects) do
                local ox = math.floor(o.x) + 1
                for h = 1, o.h do
                    local oy = ground - h + 1
                    if ox >= 1 and ox <= boardW and oy >= 1 then
                        T.put(boardX + ox - 1, boardY + oy - 1, "#", C.err, C.bg)
                    end
                end
            end
        end
        if g.status ~= "play" then
            local label = ({ ready = id == "snake" and "SNAKE" or "DINO RUN", dead = "GAME OVER", won = "BOARD CLEAR" })[g.status] or ""
            local msg = " " .. label .. " "
            local mx = boardX + math.floor((boardW - #msg) / 2)
            local my = boardY + math.floor(boardH / 2)
            T.put(mx, my, msg, C.accent, C.card)
            local hint = g.status == "ready" and " [Enter] Play " or " [Enter] Retry "
            T.put(boardX + math.floor((boardW - #hint) / 2), my + 1, hint, C.fg, C.card)
        end
        local hint = (id == "snake") and "WASD move | Esc exit" or "Space jump | Esc exit"
        T.put(2, th - 1, T.clip(hint, tw - 2), C.muted)
    end
end

-- Управление таймером и синтезатором (общее для мыши и клавиатуры)
function timerToggle()
    if state.timerEnd then
        state.timerRem = math.max(0, math.ceil(state.timerEnd - os.clock()))
        state.timerEnd = nil
    else
        local sec = (state.timerRem > 0) and state.timerRem or state.timerDur
        state.timerEnd = os.clock() + sec
    end
end

function timerReset()
    state.timerEnd = nil
    state.timerRem = state.timerDur
end

synthNotes = {
    { lbl = "C", pitch = 6,  key = "a" },
    { lbl = "D", pitch = 8,  key = "s" },
    { lbl = "E", pitch = 10, key = "d" },
    { lbl = "F", pitch = 11, key = "f" },
    { lbl = "G", pitch = 13, key = "g" },
    { lbl = "A", pitch = 15, key = "h" },
    { lbl = "B", pitch = 17, key = "j" },
}

function playSynthNote(idx)
    local n = synthNotes[idx]
    if not n then return false end
    local spk = getBestSpeaker()
    local curPreset = synthPresets[state.synthIdx]
    state.lastNotePlayed = n.lbl
    if spk and curPreset then
        if curPreset.kind == "note" and spk.playNote then
            pcall(spk.playNote, curPreset.id, 1.0, n.pitch)
        elseif curPreset.kind == "sound" and spk.playSound then
            local speed = 0.55 + (n.pitch / 24) * 1.1
            pcall(spk.playSound, curPreset.id, 1.0, speed)
        end
    end
    return true
end

function synthCyclePreset(delta)
    local n = #synthPresets
    state.synthIdx = ((state.synthIdx - 1 + delta) % n) + 1
end

function clipTextToWidth(txt, maxW, sz, style)
    txt = tostring(txt or "")
    if measureLabelWidth(txt, sz, style) <= maxW then return txt end
    local n = utf8Len(txt)
    while n > 1 and measureLabelWidth(utf8Sub(txt, 1, n) .. "..", sz, style) > maxW do
        n = n - 1
    end
    return utf8Sub(txt, 1, n) .. ".."
end

pcall(tickBootSpinner)
-- 7. Содержимое активного окна
function uniqueFilePath(path)
    local i, p = 0, path
    while fs.exists(p) do
        i = i + 1
        p = path .. "." .. i
    end
    return p
end

-- Рекурсивное удаление файла/папки (для очистки корзины)
function deletePath(path)
    if not path or path == "" then return false end
    local isDirPath = false
    pcall(function() isDirPath = fs.isDir(path) end)
    if isDirPath then
        local okL, list = pcall(fs.list, path)
        if okL and type(list) == "table" then
            for _, name in ipairs(list) do
                deletePath(path .. "/" .. name)
            end
        end
    end
    local okD, res = pcall(fs.delete, path)
    return okD and res ~= false
end

function moveToTrash(full)
    if not full or full == "" then return false end
    if not fs.exists(".trash") then pcall(fs.makeDir, ".trash") end
    local target = uniqueFilePath(".trash/" .. fs.getName(full))
    local pok, res = pcall(fs.move, full, target)
    return pok and res ~= false
end

-- Краткая сводка о сети: Wireless OK / только проводной / нет модема
function getNetworkInfo()
    if hasWirelessModem then
        return Design.t("net_wireless"), "ok"
    elseif #attachedModems > 0 then
        return Design.t("net_wired"), "warn"
    end
    return Design.t("net_none"), "none"
end

function getDiskSummary()
    -- Реальные байты через API CC:Tweaked: capacity("/") и freeSpace("/")
    local capSpace, freeSpace = 0, 0
    local okC, c = pcall(fs.getCapacity, "/")
    if not okC or type(c) ~= "number" then
        local ok2, c2 = pcall(fs.getCapacity, "")
        if ok2 and type(c2) == "number" then c = c2 end
    end
    if type(c) == "number" then capSpace = math.max(0, c) end
    local okF, f = pcall(fs.getFreeSpace, "/")
    if not okF or type(f) ~= "number" then
        local ok2, f2 = pcall(fs.getFreeSpace, "")
        if ok2 and type(f2) == "number" then f = f2 end
    end
    if type(f) == "number" then freeSpace = math.max(0, f) end
    if capSpace > 0 then freeSpace = math.min(freeSpace, capSpace) end
    local used = math.max(0, capSpace - freeSpace)
    local usedKB = math.floor(used / 1024)
    local totalKB = math.floor(capSpace / 1024)
    local freeKB = math.floor(freeSpace / 1024)
    return usedKB, totalKB, freeKB, used, capSpace, freeSpace
end

-- Форматирование объёма: KB для обычных лимитов, MB если лимит увеличен (>=10 MB)
function formatStorageAmount(bytes, totalBytes)
    bytes = math.max(0, tonumber(bytes) or 0)
    totalBytes = tonumber(totalBytes) or bytes
    if totalBytes >= 10 * 1024 * 1024 then
        return string.format("%.1f MB", bytes / 1048576)
    end
    return string.format("%d KB", math.floor(bytes / 1024))
end

function formatUptime(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    local h = math.floor(seconds / 3600)
    local m = math.floor((seconds % 3600) / 60)
    local s = seconds % 60
    if h > 0 then return string.format("%dh %02dm %02ds", h, m, s) end
    if m > 0 then return string.format("%dm %02ds", m, s) end
    return string.format("%ds", s)
end

-- Реальные данные для приложения Monitor (диск, аптайм, модули, модемы и периферия)

MONITOR_TABS = {
    { id = "telemetry", key = "mon_tab_telemetry" },
    { id = "render",    key = "mon_tab_render" },
    { id = "processes", key = "mon_tab_processes" },
    { id = "periph",    key = "mon_tab_periph" },
}

function monitorTabIndex()
    local cur = state and state.monitorTab or "telemetry"
    for i, t in ipairs(MONITOR_TABS) do if t.id == cur then return i end end
    return 1
end

function monitorSetTab(tab)
    if type(state) ~= "table" then return false end
    if type(tab) == "number" then
        local t = MONITOR_TABS[((tab - 1) % #MONITOR_TABS) + 1]
        tab = t and t.id or "telemetry"
    end
    if state.monitorTab ~= tab then state.monitorTab = tab; return true end
    return false
end

function monitorCycleTab(dir)
    local idx = monitorTabIndex()
    local n = #MONITOR_TABS
    local nxt = ((idx - 1 + (tonumber(dir) or 1)) % n) + 1
    return monitorSetTab(nxt)
end

function monitorTabLabel(t, compact)
    local lbl = Design.t(t.key)
    if compact and #lbl > 3 then lbl = lbl:sub(1, 3) end
    return lbl
end

function monitorRenderInfo()
    local backend = (currentBackendName and currentBackendName() == "gpu") and "GPU" or "Terminal / Classic"
    local enabled = renderEnabled ~= false and not (type(state) == "table" and state.renderEnabled == false)
    local triggers = {}
    if type(state) == "table" then
        if state.renderSleepDetector then triggers[#triggers + 1] = "Player Detector" end
        if state.renderSleepIdle then triggers[#triggers + 1] = "Idle Timer" end
        if state.renderSleepRemote then triggers[#triggers + 1] = "Remote/Manual" end
    end
    local playerInfo = "Player: idle"
    if type(state) == "table" and type(state.playerApp) == "table" and state.playerApp.fps then
        local pa = state.playerApp
        playerInfo = string.format("Player: %s  %d FPS  frame %d/%d",
            tostring(pa.status or "idle"), math.floor(tonumber(pa.fps) or 0),
            math.floor(tonumber(pa.frameIndex) or 0) + 1, math.max(1, math.floor(tonumber(pa.totalFrames) or 1)))
    end
    return {
        backend = backend,
        renderEnabled = enabled,
        trigger = #triggers > 0 and table.concat(triggers, ", ") or "Active",
        displaySleep = enabled and "Active" or "Sleeping",
        drawCalls = type(state) == "table" and state.renderStats and tonumber(state.renderStats.lastDrawCalls) or 0,
        playerInfo = playerInfo,
        idleSec = type(state) == "table" and tonumber(state.renderIdleSec) or 0,
        gpuAvailable = type(state) == "table" and state.gpuAvailable == true,
        gpuEnabled = type(state) == "table" and state.gpuEnabled ~= false,
    }
end

function monitorGetProcesses()
    local list, seen = {}, {}
    if type(state) ~= "table" then return list end
    local function add(id, label, status, closeFn)
        list[#list + 1] = { id = id, label = label, status = status, close = closeFn }
    end
    for _, id in ipairs(state.openWins or {}) do
        if not seen[id] then
            seen[id] = true
            local info = (type(getAppInfo) == "function" and getAppInfo(id)) or {}
            local label = info.title or (type(Design.appLabel) == "function" and Design.appLabel(id)) or tostring(id)
            local active = (state.activeWin == id) and not (state.minimized and state.minimized[id])
            add(id, label, active and "active" or "background", function()
                if type(closeApp) == "function" then closeApp(id) end
            end)
        end
    end
    local aa = state.audioApp
    if type(aa) == "table" and (aa.status == "playing" or aa.status == "paused") and not seen["audio"] then
        add("audio_service", tostring(Design.t("audio_title")) .. (aa.name and (": " .. tostring(aa.name)) or ""), "background", function()
            if type(AudioApp) == "table" and AudioApp.stop then pcall(AudioApp.stop) end
            if type(PixelPlayer) == "table" and PixelPlayer.stop then end
        end)
    end
    local pa = state.playerApp
    if type(pa) == "table" and (pa.status == "playing" or pa.status == "paused") and not seen["player"] then
        add("player_service", tostring(Design.t("player_title")) .. (pa.name and (": " .. tostring(pa.name)) or ""), "background", function()
            if type(PixelPlayer) == "table" and PixelPlayer.stop then pcall(PixelPlayer.stop) end
        end)
    end
    if state.timerEnd then
        add("timer_service", Design.t("timer_title"), "background", function()
            state.timerEnd = nil
            if type(timerReset) == "function" then pcall(timerReset) end
        end)
    end
    add("rednet_service", "Rednet / Modems", hasOnlineModemNow() and "active" or "background", function() end)
    return list
end

function monitorPeriphInfo()
    local md = collectMonitorData()
    local info = {
        gpu = (state and state.gpuAvailable) and 1 or 0,
        monitors = md.monitors, displays = md.displays, speakers = md.speakers,
        modems = md.modems, wireless = md.wirelessCount, wired = md.wiredCount,
        detectors = md.detectors, printers = 0, total = #(md.periphNames or {}),
        list = md.periphList or {},
    }
    for _, name in ipairs(md.periphNames or {}) do
        local ty = ""
        pcall(function()
            local t = peripheral.getType(name)
            ty = type(t) == "string" and t or ""
        end)
        if ty:lower():find("printer", 1, true) then info.printers = info.printers + 1 end
    end
    return info
end

function collectMonitorData()
    local data = {
        usedBytes = 0, totalBytes = 0, freeBytes = 0,
        usedKB = 0, totalKB = 0, freeKB = 0,
        uptime = tonumber(os.clock()) or 0,
        modsLoaded = 0, modsTotal = 0,
        periphNames = {}, periphList = {},
        speakers = 0, displays = 0, monitors = 0, detectors = 0,
        modemList = {}, modems = 0, wirelessCount = 0, wiredCount = 0,
        hasEnder = false, channels = {},
        tx = 0, rx = 0, lastDist = nil,
        netText = "", netLevel = "none",
        computerId = 0,
    }
    local okU, usedKB, totalKB, freeKB, used, total, free = pcall(getDiskSummary)
    if okU then
        data.usedKB, data.totalKB, data.freeKB = usedKB or 0, totalKB or 0, freeKB or 0
        data.usedBytes, data.totalBytes, data.freeBytes = used or 0, total or 0, free or 0
    end

    if type(Modules) == "table" and type(Modules.list) == "function" then
        local okL, mods = pcall(Modules.list)
        if okL and type(mods) == "table" then
            data.modsTotal = #mods
            local okA, avail = pcall(Modules.availableCount)
            if okA and type(avail) == "number" then data.modsLoaded = avail end
        end
    end

    local names = {}
    local okN, ns = pcall(function() return peripheral.getNames() end)
    if okN and type(ns) == "table" then names = ns end
    data.periphNames = names
    for _, name in ipairs(names) do
        local ty = ""
        local okT, tt = pcall(peripheral.getType, name)
        if okT then
            if type(tt) == "string" then ty = tt
            elseif type(tt) == "table" then
                local parts = {}
                for _, x in ipairs(tt) do parts[#parts + 1] = tostring(x) end
                ty = table.concat(parts, ",")
            end
        end
        data.periphList[#data.periphList + 1] = tostring(name) .. " [" .. ty .. "]"
        local low = ty:lower()
        local isModem = low:find("modem", 1, true) ~= nil
        if isModem then
            data.modems = data.modems + 1
            local okW, w = pcall(peripheral.call, name, "isWireless")
            local wireless = okW and w == true
            local isEnder = low:find("ender", 1, true) ~= nil or tostring(name):lower():find("ender", 1, true) ~= nil
            if not isEnder then
                local okE, e = pcall(peripheral.call, name, "isEnder")
                if okE and e == true then isEnder = true end
            end
            if wireless then
                data.wirelessCount = data.wirelessCount + 1
                if isEnder then data.hasEnder = true end
            else
                data.wiredCount = data.wiredCount + 1
            end
            data.modemList[#data.modemList + 1] = { name = name, type = ty, wireless = wireless, ender = isEnder }
            local wanted = { tonumber(state.chatRadioCh) or 101, 65535 }
            for _, ch in ipairs(wanted) do
                local okO, isOpen = pcall(peripheral.call, name, "isOpen", ch)
                if okO and isOpen == true then
                    local cs = tostring(ch)
                    local dup = false
                    for _, e in ipairs(data.channels) do if e == cs then dup = true break end end
                    if not dup then data.channels[#data.channels + 1] = cs end
                end
            end
        elseif low:find("speaker", 1, true) then
            data.speakers = data.speakers + 1
        elseif low:find("waterframes", 1, true) or low:find("watermedia", 1, true)
            or low:find("mediadisplay", 1, true) or low:find("display", 1, true) then
            data.displays = data.displays + 1
        elseif low:find("monitor", 1, true) then
            data.monitors = data.monitors + 1
        elseif low:find("detector", 1, true) then
            data.detectors = data.detectors + 1
        end
    end

    local netTxt, netLevel = getNetworkInfo()
    data.netText, data.netLevel = netTxt, netLevel
    local st = state.modemStats or {}
    data.tx = tonumber(st.tx) or 0
    data.rx = tonumber(st.rx) or 0
    data.lastDist = tonumber(st.lastDist)
    local okId, cid = pcall(os.getComputerID)
    data.computerId = okId and (tonumber(cid) or 0) or (tonumber(state.deviceId) or 0)
    return data
end

-- Monitor Telemetry helpers: ellipsis clipping and device-list wrapping/shortening
function monitorEllipsisGpu(text, maxW, sz, style)
    local s = tostring(text or "")
    maxW = tonumber(maxW) or 0
    if maxW <= 0 then return "" end
    if measureLabelWidth(s, sz, style) <= maxW then return s end
    local ell = "..."
    if measureLabelWidth(ell, sz, style) > maxW then
        return utf8Sub(ell, 1, math.max(0, math.floor(maxW / 3)))
    end
    local n = utf8Len(s)
    while n > 0 and measureLabelWidth(utf8Sub(s, 1, n) .. ell, sz, style) > maxW do
        n = n - 1
    end
    return utf8Sub(s, 1, n) .. ell
end

function monitorDeviceLines(prefix, items, maxW, measure, ellFn)
    prefix = tostring(prefix or "")
    local lines, counts = {}, {}
    if type(items) ~= "table" or #items == 0 then
        lines[1] = ellFn(prefix .. tostring(Design.t("monitor_no_data") or "-"), maxW)
        counts[1] = 0
        return lines, counts
    end
    local cur = prefix
    local cnt = 0
    for _, raw in ipairs(items) do
        local piece = ellFn(tostring(raw), maxW)
        local sep = (cnt > 0) and ", " or ""
        local cand = cur .. sep .. piece
        if cnt > 0 and measure(cand) > maxW then
            lines[#lines + 1] = cur
            counts[#counts + 1] = cnt
            cur = piece
            cnt = 1
        else
            if measure(cand) > maxW then
                if cnt == 0 and cur ~= "" and measure(cur) <= maxW then
                    lines[#lines + 1] = cur
                    counts[#counts + 1] = 0
                    cur = piece
                    cnt = 1
                else
                    cand = ellFn(cand, maxW)
                    cur = cand
                    cnt = cnt + 1
                end
            else
                cur = cand
                cnt = cnt + 1
            end
        end
    end
    if cnt > 0 then
        lines[#lines + 1] = cur
        counts[#counts + 1] = cnt
    end
    return lines, counts
end

function monitorFitDeviceLines(prefix, items, maxW, maxLines, measure, ellFn)
    maxLines = math.max(0, math.floor(tonumber(maxLines) or 0))
    if maxLines <= 0 then return {} end
    local lines, counts = monitorDeviceLines(prefix, items, maxW, measure, ellFn)
    if #lines <= maxLines then return lines end
    local out = {}
    local keep = math.max(0, maxLines - 1)
    local shownItems = 0
    for i = 1, keep do
        out[#out + 1] = lines[i]
        shownItems = shownItems + (counts[i] or 0)
    end
    local remaining = math.max(0, #(items or {}) - shownItems)
    if remaining == 0 then remaining = #lines - keep end
    out[#out + 1] = ellFn(string.format("... +%d more", remaining), maxW)
    return out
end

function renderMonitorTelemetryGpu(th, cx, cy, cw, ch)
    local md = collectMonitorData()
    local lav = state.light and { 98, 53, 172 } or { 188, 156, 255 }
    local cardX = cx
    local cardW = math.max(1, cw - sp(2))
    local innerW = math.max(8, cardW - sp(12))
    local bottomLimit = cy + ch - sp(1)
    local mcy = cy + sp(20)
    if mcy > bottomLimit then return end
    drawLabel(monitorEllipsisGpu(Design.t("monitor_title"), cardW, 9, "bold"), cx, mcy, th.accent, 9, "bold")
    local c1Y = mcy + sp(14)
    local gap = sp(6)
    local c1NomH = sp(58)
    local avail = bottomLimit - c1Y
    local c1H, c2H = 0, 0
    if avail >= c1NomH + gap + sp(24) then
        c1H = c1NomH
        c2H = bottomLimit - (c1Y + c1H + gap)
    elseif avail > gap + sp(6) then
        c1H = math.floor((avail - gap) * 0.45)
        c2H = avail - gap - c1H
    elseif avail > 0 then
        c1H = math.min(c1NomH, math.max(0, avail - gap - 1))
        c2H = math.max(0, avail - gap - c1H)
    end
    -- Card 1: system telemetry
    if c1H > sp(4) then
        drawBox(cardX, c1Y, cardW, c1H, sp(6), th.card, true)
        drawBox(cardX, c1Y, cardW, c1H, sp(6), th.line, false)
        local c1Bottom = c1Y + c1H
        local ix = cardX + sp(6)
        local function fits1(off, h) return c1Y + off + h <= c1Bottom - sp(1) end
        local usedTxt = formatStorageAmount(md.usedBytes, md.totalBytes)
        local totalTxt = formatStorageAmount(md.totalBytes, md.totalBytes)
        local diskLine = Design.format("monitor_disk_used", usedTxt, totalTxt)
            .. "  |  " .. Design.t("monitor_up") .. ": " .. formatUptime(md.uptime)
        if fits1(sp(5), sp(8)) then
            drawLabel(monitorEllipsisGpu(diskLine, innerW, 8), ix, c1Y + sp(5), th.fg, 8)
        end
        if fits1(sp(19), sp(7)) then
            local barX, barY = ix, c1Y + sp(19)
            local barW = innerW
            local barH = math.min(sp(7), (c1Bottom - sp(1)) - barY)
            if barH >= sp(3) then
                drawBox(barX, barY, barW, barH, sp(3), th.bg, true)
                drawBox(barX, barY, barW, barH, sp(3), th.line, false)
                local ratio = 0
                if md.totalBytes > 0 then ratio = clamp(md.usedBytes / md.totalBytes, 0, 1) end
                local fillW = math.min(barW, math.floor(barW * ratio + 0.5))
                if fillW > 0 then drawBox(barX, barY, math.max(1, fillW), barH, sp(3), th.accent, true) end
            end
        end
        local freeTxt = formatStorageAmount(md.freeBytes, md.totalBytes)
        local line2 = Design.t("monitor_free") .. ": " .. freeTxt
            .. "  |  " .. Design.format("monitor_modules", md.modsLoaded, md.modsTotal)
        if fits1(sp(32), sp(7)) then
            drawLabel(monitorEllipsisGpu(line2, innerW, 7), ix, c1Y + sp(32), th.muted, 7)
        end
        local netLine = Design.t("sys_net") .. ": " .. md.netText
            .. "  |  " .. Design.t("sys_lang") .. ": " .. (Design.getLanguage() == "en" and "EN" or "RU")
        local netCol = (md.netLevel == "warn") and th.accent or ((md.netLevel == "none") and th.muted or th.fg)
        if fits1(sp(45), sp(7)) then
            drawLabel(monitorEllipsisGpu(netLine, innerW, 7), ix, c1Y + sp(45), netCol, 7)
        end
    end
    -- Card 2: modem & peripherals (strictly inside window content bounds)
    if c2H > sp(2) then
        local c2Y = c1Y + c1H + gap
        c2H = math.min(c2H, bottomLimit - c2Y)
        if c2H > 0 then
            drawBox(cardX, c2Y, cardW, c2H, sp(6), th.card, true)
            drawBox(cardX, c2Y, cardW, c2H, sp(6), lav, false)
            local ix = cardX + sp(6)
            local c2Bottom = c2Y + c2H
            local y = c2Y + sp(4)
            local lineStep = sp(11)
            local textH = sp(9)
            local function fits() return y + textH <= c2Bottom - sp(2) end
            local function row(txt, col, sz, style)
                if not fits() then return false end
                drawLabel(monitorEllipsisGpu(txt, innerW, sz or 7, style), ix, y, col, sz or 7, style)
                y = y + lineStep
                return true
            end
            row(Design.t("monitor_modem_title"), lav, 8, "bold")
            local wifiTxt
            if md.wirelessCount > 0 then
                local kind = md.hasEnder and Design.t("monitor_modem_ender") or Design.t("monitor_modem_normal")
                wifiTxt = Design.t("monitor_on") .. " (" .. kind .. ")"
            else
                wifiTxt = Design.t("monitor_off")
            end
            local lineA = Design.t("monitor_id") .. ": " .. tostring(md.computerId)
                .. "  |  " .. Design.t("monitor_wireless") .. ": " .. wifiTxt
                .. "  |  " .. Design.t("monitor_wired") .. ": " .. tostring(md.wiredCount)
            row(lineA, th.fg, 7)
            local distTxt = md.lastDist and string.format("%.1f", md.lastDist) or Design.t("monitor_no_data")
            local lineB = "TX: " .. tostring(md.tx) .. "  |  RX: " .. tostring(md.rx)
                .. "  |  " .. Design.t("monitor_last_dist") .. ": " .. distTxt
            row(lineB, th.fg, 7)
            local groupLine = Design.format("monitor_groups", #md.periphNames, md.speakers, md.displays, md.monitors, md.detectors)
            row(groupLine, th.muted, 7)
            local chTxt = (#md.channels > 0) and table.concat(md.channels, ", ") or Design.t("monitor_no_data")
            row(Design.format("monitor_channels", chTxt), th.muted, 7)
            -- Devices: wrap/clip within innerW; limit to available lines with "... +N more"
            local availRows = 0
            local yy = y
            while yy + textH <= c2Bottom - sp(2) do
                availRows = availRows + 1
                yy = yy + lineStep
            end
            if availRows > 0 then
                local prefix = (tostring(Design.t("monitor_periph_list") or "Devices: %s"):gsub("%%s", ""))
                local measure = function(s) return measureLabelWidth(s, 7) end
                local ell = function(s, w) return monitorEllipsisGpu(s, w, 7) end
                local devLines = monitorFitDeviceLines(prefix, md.periphList, innerW, availRows, measure, ell)
                for _, ln in ipairs(devLines) do
                    if not row(ln, th.muted, 7) then break end
                end
            end
        end
    end
end

function getFloppySummary()
    local disk = appStore.disk()
    if not disk then return Design.t("sys_none") end
    local n = #(state.appsDiskApps or {})
    if n > 0 then
        return disk .. " (" .. tostring(n) .. ")"
    end
    return disk
end


invalidateWallpaperCache = function() end

function isVideoFileName(name)
    local low = tostring(name or ""):lower()
    local m = low:match("%.mp4$") or low:match("%.mkv$") or low:match("%.webm$")
        or low:match("%.avi$") or low:match("%.mov$") or low:match("%.m4v$")
        or low:match("%.ts$") or low:match("%.gif$")
        or low:match("%.dfpwm$") or low:match("%.nfp$") or low:match("%.axv$")
    return m ~= nil
end

function isVideoLinkName(name)
    local low = tostring(name or ""):lower()
    return low:match("%.url$") ~= nil or low:match("%.vid$") ~= nil
end

function isVideoEntryName(name)
    return isVideoFileName(name) == true or isVideoLinkName(name) == true
end

function renderFilesBranch(th, wx, wy, ww, wh, pad, cx, cy, cw, ch, winId, winRect, winIsMaximized)
    local id = winId
        -- Новый Files: категории слева, поиск, таблица, корзина
        local sideW = math.min(sp(94), math.floor(cw * 0.30))
        gpu.drawLine(disp, cx + sideW, wy, cx + sideW, wy + wh, th.line[1], th.line[2], th.line[3])
        drawLabel(Design.appLabel("system"), cx + sp(4), cy, th.muted, 8, "bold")

        local cats = {
            { id = "all",    key = "file_cat_all",    icon = "folder" },
            { id = "images", key = "file_cat_images", icon = "image" },
            { id = "docs",   key = "file_cat_docs",   icon = "document" },
            { id = "system", key = "file_cat_system", icon = "terminal" },
            { id = "trash",  key = "file_cat_trash",  icon = "trash" },
            { id = "videos", key = "file_cat_video",  icon = "video" },
        }
        if not state.fileCategory then state.fileCategory = "all" end
        for i, cat in ipairs(cats) do
            local ny = cy + sp(15) + (i - 1) * sp(21)
            local act = (state.fileCategory == cat.id)
            if act then
                drawBox(cx, ny, sideW - sp(6), sp(18), sp(5), th.card, true)
                drawBox(cx, ny, sideW - sp(6), sp(18), sp(5), mixColor(th.line, th.accent, 0.4), false)
            end
            if not isTermBridge then
                drawVectorIcon(cat.icon, cx + sp(9), ny + sp(9), sp(10), act and th.accent or th.muted, act and th.card or th.panel)
            end
            drawLabel(clipTextToWidth(Design.t(cat.key), sideW - sp(26), 8), cx + sp(17), ny + sp(5),
                act and th.accent or th.fg, 8, act and "bold" or nil)
            addZone(cx, ny, sideW - sp(6), sp(18), function()
                state.fileCategory = cat.id
                state.folderTab = cat.id
                state.folderPath = ""
                state.fileSearch = ""
                state.selectedFile = nil
                state.fileSel = 1
                state.fileItems = {}
                state.filesStatus = nil
            end)
        end

        local cat = state.fileCategory
        local function categoryBase(c)
            if c == "images" then return fs.exists("images") and "images" or "" end
            if c == "system" then return fs.exists("axis") and "axis" or "" end
            if c == "trash" then return ".trash" end
            if c == "videos" then return fs.exists("videos") and "videos" or "" end
            return ""
        end
        local basePath = categoryBase(cat)
        local listPath = state.folderPath
        if not listPath or listPath == "" then listPath = basePath end
        if not fs.exists(listPath) then listPath = basePath; state.folderPath = "" end
        if cat == "docs" then listPath = "" end

        local rx = cx + sideW + sp(8)
        local rw = cw - sideW - sp(10)
        if rw < sp(80) then rw = sp(80) end

        local function isImageName(name)
            local low = tostring(name):lower()
            return low:match("%.png$") or low:match("%.jpe?g$") or low:match("%.bmp$")
        end
        local function isDocName(name)
            local low = tostring(name):lower()
            return low:match("%.txt$") or low:match("%.md$") or low:match("%.json$")
                or low:match("%.nfp$") or low:match("%.lua$") or low:match("%.cfg$")
                or low:match("%.log$") or low:match("%.csv$") or low:match("%.ini$")
                or low:match("%.pgn$")
        end
        local function isVideoName(name)
            return isVideoEntryName(name)
        end

        -- Верхняя строка: путь + Up
        local topY = cy
        local pathLabel = "/" .. tostring(listPath or "")
        if cat == "docs" then pathLabel = Design.t("file_cat_docs") .. " /" end
        local upW = sp(34)
        local canUp = (listPath ~= basePath) or (cat == "docs" and false)
        if canUp then
            drawBox(rx + rw - upW, topY - sp(2), upW, sp(17), sp(4), th.card, true)
            drawBox(rx + rw - upW, topY - sp(2), upW, sp(17), sp(4), th.line, false)
            drawCenteredLabel("..", rx + rw - upW / 2, topY + sp(1), th.accent, 8)
            addZone(rx + rw - upW, topY - sp(2), upW, sp(17), function()
                local parent = fs.getDir(listPath)
                if parent == "." or parent == "/" then parent = "" end
                if parent == basePath then parent = "" end
                state.folderPath = parent
                state.selectedFile = nil
                state.fileSel = 1
            end)
        end
        drawLabel(clipTextToWidth(pathLabel, rw - (canUp and upW + sp(6) or 0), 9, "bold"), rx, topY + sp(1),
            th.fg, 9, "bold")

        -- Поиск
        local searchY = cy + sp(21)
        local searchH = sp(19)
        drawBox(rx, searchY, rw, searchH, math.floor(searchH / 2), th.bg, true)
        drawBox(rx, searchY, rw, searchH, math.floor(searchH / 2), th.line, false)
        drawVectorIcon("search", rx + sp(11), searchY + searchH / 2, sp(10), th.muted, th.bg)
        local q = tostring(state.fileSearch or "")
        local searchTxt = (q == "") and Design.t("file_search_ph") or (q .. "_")
        drawLabel(clipTextToWidth(searchTxt, rw - sp(44), 8), rx + sp(21), searchY + sp(5),
            q == "" and th.muted or th.fg, 8)
        if q ~= "" then
            drawCenteredLabel("x", rx + rw - sp(11), searchY + sp(5), th.muted, 8)
            addZone(rx + rw - sp(20), searchY, sp(20), searchH, function()
                state.fileSearch = ""
                state.fileSel = 1
            end)
        else
            addZone(rx + sp(18), searchY, rw - sp(22), searchH, function() setKbOpen(true) end)
        end

        -- Список файлов категории
        local items = {}
        local okList, rawList = pcall(fs.list, listPath)
        if okList and type(rawList) == "table" then
            local needle = q ~= "" and foldText(q) or nil
            for _, name in ipairs(rawList) do
                local full = (listPath == "" and name) or (listPath .. "/" .. name)
                local isDir = fs.isDir(full)
                local include = true
                if cat == "docs" then
                    include = (not isDir) and isDocName(name)
                elseif cat == "images" and basePath == "" then
                    include = (not isDir) and isImageName(name)
                elseif cat == "videos" then
                    include = (not isDir) and isVideoName(name)
                elseif cat == "trash" then
                    include = true
                end
                if include and needle and not foldText(name):find(needle, 1, true) then include = false end
                if include then
                    local size = isDir and 0 or (tonumber(fs.getSize(full)) or 0)
                    items[#items + 1] = { name = name, full = full, isDir = isDir, size = size }
                end
            end
            table.sort(items, function(a, b)
                if a.isDir ~= b.isDir then return a.isDir end
                return foldText(a.name) < foldText(b.name)
            end)
        end
        state.fileItems = items
        if #items == 0 then
            state.fileSel = 0
            state.selectedFile = nil
        else
            state.fileSel = clamp(state.fileSel or 1, 1, #items)
            state.selectedFile = items[state.fileSel].full
        end

        -- Шапка таблицы
        local tblY = cy + sp(44)
        local sizeX = rx + rw - sp(62)
        local typeX = rx + rw - sp(30)
        drawLabel(Design.t("file_name"), rx + sp(4), tblY, th.muted, 7)
        drawLabel(Design.t("file_size"), sizeX, tblY, th.muted, 7)
        drawLabel(Design.t("file_type"), typeX, tblY, th.muted, 7)
        gpu.drawLine(disp, rx, tblY + sp(11), rx + rw, tblY + sp(11), th.line[1], th.line[2], th.line[3])

        local listY = tblY + sp(14)
        local rowH = sp(19)
        local bottomBarY = cy + ch - sp(21)
        local listH = math.max(rowH, bottomBarY - sp(5) - listY)
        local maxRows = math.max(1, math.floor(listH / rowH))
        local top = 0
        if state.fileSel > maxRows then top = state.fileSel - maxRows end
        if state.fileSel > 0 and state.fileSel <= maxRows then top = 0 end

        local function activateItem(item)
            if not item then return end
            if item.isDir then
                state.folderPath = item.full
                state.selectedFile = nil
                state.fileSel = 1
                return
            end
            local low = item.name:lower()
            if cat == "trash" then
                local target = uniqueFilePath(fs.getName(item.full))
                if fs.move(item.full, target) then
                    state.filesStatus = Design.t("file_restored_ok")
                    state.selectedFile = nil
                end
            elseif isVideoEntryName(item.name) then
                MediaPlayer.openPath(item.full, item.name)
            elseif low:match("%.pcimg$") then
                pc.load(item.full)
                openApp("photocraft")
            elseif isImageName(item.name) then
                state.wallpaperImage = item.full
                invalidateWallpaperCache()
                saveUiConfig()
                state.filesStatus = Design.format("bg_file", item.name)
            elseif isDocName(item.name) then
                local okR, data = pcall(fs.open, item.full, "r")
                if okR and data then
                    local txt = data.readAll() or ""
                    data.close()
                    state.noteText = txt
                    openApp("notes")
                end
            end
        end

        for slot = 1, math.min(#items - top, maxRows) do
            local i = top + slot
            local item = items[i]
            local ry = listY + (slot - 1) * rowH
            local sel = (i == state.fileSel)
            if sel then
                drawBox(rx, ry, rw, rowH - sp(2), sp(4), th.card, true)
                drawBox(rx, ry, rw, rowH - sp(2), sp(4), mixColor(th.line, th.accent, 0.5), false)
            end
            local iconName = item.isDir and "folder"
                or (isVideoEntryName(item.name) and "video"
                    or (isImageName(item.name) and "image"
                        or (item.name:lower():match("%.pcimg$") and "photocraft" or "document")))
            drawVectorIcon(iconName, rx + sp(9), ry + sp(9), sp(10), sel and th.accent or th.muted, sel and th.card or th.panel)
            drawLabel(clipTextToWidth(item.name, rw - sp(110), 8), rx + sp(18), ry + sp(5),
                item.isDir and th.accent or th.fg, 8)
            local sizeTxt = item.isDir and "-" or (tostring(item.size) .. "B")
            drawLabel(sizeTxt, sizeX, ry + sp(5), th.muted, 7)
            local typeTxt = item.isDir and Design.t("file_folder") or Design.t("file_file")
            drawLabel(typeTxt, typeX, ry + sp(5), th.muted, 7)
            addZone(rx, ry, rw, rowH - sp(1), function()
                local wasSel = (state.fileSel == i)
                state.fileSel = i
                state.selectedFile = item.full
                if item.isDir then
                    activateItem(item)
                elseif wasSel then
                    activateItem(item)
                end
            end)
        end

        if #items == 0 then
            drawLabel(Design.t("file_empty"), rx + sp(4), listY + sp(4), th.muted, 8)
        end

        -- Нижняя панель действий
        local selected = state.fileSel > 0 and items[state.fileSel] or nil
        local function actionBtn(label, x, w, accent, fn)
            if w <= 0 then return end
            drawBox(x, bottomBarY, w, sp(18), sp(5), accent and th.accent or th.card, true)
            drawBox(x, bottomBarY, w, sp(18), sp(5), accent and th.accent or th.line, false)
            drawCenteredLabel(clipTextToWidth(label, w - sp(8), 8), x + w / 2, bottomBarY + sp(4),
                accent and th.bg or th.fg, 8, accent and "bold" or nil)
            addZone(x, bottomBarY, w, sp(18), fn)
        end
        local statusMaxW = cat == "trash" and (rw - sp(186)) or (rw - sp(150))
        local statusTxt = state.filesStatus or ""
        if statusMaxW > sp(24) then
            if statusTxt ~= "" then
                drawLabel(clipTextToWidth(statusTxt, statusMaxW, 7), rx, bottomBarY + sp(5), th.accent, 7)
            elseif selected then
                drawLabel(clipTextToWidth("Enter - " .. Design.t("file_open"), statusMaxW, 7), rx, bottomBarY + sp(5), th.muted, 7)
            end
        end
        local bx = rx + rw
        if cat == "trash" then
            local emptyW = sp(78)
            bx = bx - emptyW
            actionBtn(Design.t("file_empty_trash"), bx, emptyW, false, function()
                local okT, trashList = pcall(fs.list, ".trash")
                if okT and type(trashList) == "table" then
                    for _, n in ipairs(trashList) do deletePath(".trash/" .. n) end
                end
                state.filesStatus = Design.t("file_trash_emptied")
                state.selectedFile = nil
                state.fileSel = 1
            end)
            local delW = sp(36)
            bx = bx - sp(4) - delW
            if selected then
                actionBtn("Del", bx, delW, false, function()
                    if selected then
                        deletePath(selected.full)
                        state.selectedFile = nil
                        state.fileSel = 1
                    end
                end)
            end
            local resW = sp(56)
            bx = bx - sp(4) - resW
            if selected then
                actionBtn(Design.t("file_restore"), bx, resW, true, function() activateItem(selected) end)
            end
        else
            local delW = sp(74)
            bx = bx - delW
            if selected then
                actionBtn(Design.t("file_move_trash"), bx, delW, false, function()
                    if selected then
                        if moveToTrash(selected.full) then
                            state.selectedFile = nil
                            state.fileSel = 1
                        else
                            state.filesStatus = Design.t("file_move_failed")
                        end
                    end
                end)
            end
            local openW = sp(46)
            bx = bx - sp(4) - openW
            if selected then
                actionBtn(selected.isDir and Design.t("file_open") or Design.t("file_open"), bx, openW, true, function()
                    activateItem(selected)
                    state.fileSel = 1
                end)
            end
        end
end

-- Локальный плеер Axis: .dfpwm аудио и .nfp/.axv/папки кадров внутри окна Video.
-- Рисует строго внутри preview-области (не выходит за Top Bar/док).
function renderLocalVideoBranch(th, cx, bodyY, cw, bodyH)
    local L = MediaPlayer.localState()
    local danger = state.light and { 190, 40, 40 } or { 239, 68, 68 }
    local pvX, pvY, pvW = cx, bodyY, cw
    local pvH = math.max(sp(56), math.floor(bodyH * 0.34))
    drawBox(pvX, pvY, pvW, pvH, sp(7), { 0, 0, 0 }, true)
    drawBox(pvX, pvY, pvW, pvH, sp(7), th.line, false)
    local innerX, innerY = pvX + sp(4), pvY + sp(4)
    local innerW, innerH = math.max(1, pvW - sp(8)), math.max(1, pvH - sp(8))
    local drew = false
    if L.kind == "frames" or L.kind == "animation" then
        local img = MediaPlayer.localFrameImage()
        if type(img) == "table" and #img > 0 then
            local rows, cols = #img, 0
            for i = 1, #img do
                if type(img[i]) == "table" and #img[i] > cols then cols = #img[i] end
            end
            if rows > 0 and cols > 0 then
                local cellW = math.max(1, math.floor(innerW / cols))
                local cellH = math.max(1, math.floor(innerH / rows))
                local dw, dh = cellW * cols, cellH * rows
                local ox = innerX + math.floor((innerW - dw) / 2)
                local oy = innerY + math.floor((innerH - dh) / 2)
                for y = 1, rows do
                    local row = img[y]
                    if type(row) == "table" then
                        for x = 1, #row do
                            local col = MediaPlayer.imageColor(row[x])
                            if col then
                                local px = ox + (x - 1) * cellW
                                local py = oy + (y - 1) * cellH
                                -- Жёсткая отсечка по границам preview-области
                                if px >= innerX and py >= innerY
                                    and px + cellW <= innerX + innerW
                                    and py + cellH <= innerY + innerH then
                                    pcall(gpu.fillRect, disp, math.floor(px), math.floor(py),
                                        math.floor(cellW), math.floor(cellH), col[1], col[2], col[3])
                                end
                            end
                        end
                    end
                end
                drew = true
            end
        end
        if not drew then
            local msg = (L.error ~= "" and L.error) or Design.t("video_local_bad_frame")
            drawCenteredLabel(clipTextToWidth(msg, pvW - sp(20), 9), pvX + pvW / 2, pvY + pvH / 2 - sp(6), danger, 9)
        end
    elseif L.kind == "audio" then
        drawVectorIcon("music", pvX + pvW / 2, pvY + math.floor(pvH / 2) - sp(10), sp(34), th.accent, { 0, 0, 0 })
        drawCenteredLabel(Design.t("video_local_audio"), pvX + pvW / 2, pvY + sp(8), th.accent, 9, "bold")
        local total = tonumber(L.totalBytes) or 0
        local read = tonumber(L.bytesRead) or 0
        local pct = 0
        if L.status == "ended" then pct = 1
        elseif total > 0 then pct = clamp(read / total, 0, 1) end
        local barX, barY = pvX + sp(10), pvY + pvH - sp(16)
        local barW = math.max(sp(20), pvW - sp(20))
        drawBox(barX, barY, barW, sp(5), sp(2), th.panel, true)
        if pct > 0 then
            drawBox(barX, barY, math.max(sp(2), math.floor(barW * pct)), sp(5), sp(2), th.accent, true)
        end
        drawCenteredLabel(Design.format("video_local_audio_info", math.floor(pct * 100 + 0.5)),
            pvX + pvW / 2, barY - sp(12), th.muted, 8)
    else
        drawCenteredLabel(clipTextToWidth(L.error ~= "" and L.error or Design.t("video_local_hint"), pvW - sp(20), 9),
            pvX + pvW / 2, pvY + pvH / 2 - sp(6), th.muted, 9)
    end

    local stTxt, stCol
    if L.status == "playing" then stTxt, stCol = Design.t("video_local_playing"), th.accent
    elseif L.status == "paused" then stTxt, stCol = Design.t("video_local_paused"), th.accent
    elseif L.status == "stopped" then stTxt, stCol = Design.t("video_local_stopped"), th.muted
    elseif L.status == "ended" then stTxt, stCol = Design.t("video_local_ended"), th.muted
    elseif L.status == "error" then stTxt, stCol = (L.error ~= "" and L.error or Design.t("video_local_bad_file")), danger
    else stTxt, stCol = Design.t("video_local_hint"), th.muted end
    local badgeW = math.min(pvW - sp(10), math.max(sp(44), measureLabelWidth(stTxt, 7) + sp(12)))
    drawBox(pvX + sp(5), pvY + sp(5), badgeW, sp(14), sp(4), th.panel, true)
    drawLabel(clipTextToWidth(stTxt, badgeW - sp(10), 7), pvX + sp(11), pvY + sp(8), stCol, 7, "bold")

    -- Кнопки управления локальным плеером
    local ctrlY = pvY + pvH + sp(5)
    local ctrlH = sp(19)
    local function lbtn(label, x, w, accent, fn)
        if w <= 0 then return 0 end
        drawBox(x, ctrlY, w, ctrlH, sp(4), accent and th.accent or th.card, true)
        drawBox(x, ctrlY, w, ctrlH, sp(4), accent and th.accent or th.line, false)
        drawCenteredLabel(clipTextToWidth(tostring(label or ""), w - sp(6), 8), x + w / 2, ctrlY + sp(4),
            accent and th.bg or th.fg, 8, accent and "bold" or nil)
        if fn then addZone(x, ctrlY, w, ctrlH, fn) end
        return w
    end
    local bx = cx
    local playLbl = (L.status == "playing" and Design.t("video_pause"))
        or (L.status == "paused" and Design.t("video_resume"))
        or Design.t("video_play")
    bx = bx + lbtn(playLbl, bx, sp(56), true, function() MediaPlayer.localToggle() end) + sp(3)
    bx = bx + lbtn(Design.t("video_stop"), bx, sp(40), false, function() MediaPlayer.localStop() end) + sp(3)
    bx = bx + lbtn("<<", bx, sp(22), false, function() MediaPlayer.localStepFrame(-1) end) + sp(3)
    bx = bx + lbtn(">>", bx, sp(22), false, function() MediaPlayer.localStepFrame(1) end) + sp(3)
    bx = bx + lbtn("-V", bx, sp(20), false, function()
        state.soundVolume = clamp(math.floor((tonumber(state.soundVolume) or 100) - 10), 0, 100)
        pcall(saveUiConfig)
    end) + sp(2)
    bx = bx + lbtn("+V", bx, sp(20), false, function()
        state.soundVolume = clamp(math.floor((tonumber(state.soundVolume) or 100) + 10), 0, 100)
        pcall(saveUiConfig)
    end) + sp(3)
    lbtn(state.soundOn == false and Design.t("media_unmuted") or Design.t("media_mute"), bx, sp(50), false, function()
        state.soundOn = (state.soundOn == false)
        pcall(saveUiConfig)
    end)
    local fsW = sp(52)
    local fsX = cx + cw - fsW
    lbtn(state.video.fullscreen and Design.t("video_btn_window") or Design.t("video_btn_full"), fsX, fsW, false, function()
        state.video.fullscreen = not state.video.fullscreen
        if state.video.fullscreen then
            state.startOpen = false
            state.context = nil
            state.imagePickerOpen = false
            state.volumeOpen = false
        end
    end)

    -- Строка информации: источник, кадр/аудио, громкость и Mute из Top Bar
    local qY = ctrlY + ctrlH + sp(4)
    local qH = sp(16)
    local vol = math.floor(clamp(tonumber(state.soundVolume) or 100, 0, 100) + 0.5)
    local volTxt = Design.format("video_local_volume", vol, state.soundOn == false and Design.t("video_local_muted") or "")
    local infoW = math.max(sp(40), cw - measureLabelWidth(volTxt, 7) - sp(10))
    local srcTxt = Design.t("video_local_source") .. ": " .. tostring(L.title ~= "" and L.title or L.source)
    if L.kind == "audio" then
        local total = tonumber(L.totalBytes) or 0
        local read = tonumber(L.bytesRead) or 0
        local pct = total > 0 and clamp(math.floor(read / total * 100 + 0.5), 0, 100) or 0
        srcTxt = srcTxt .. "  |  " .. Design.format("video_local_audio_info", pct)
    elseif (L.kind == "frames" or L.kind == "animation") and (tonumber(L.frameCount) or 0) > 0 then
        srcTxt = srcTxt .. "  |  " .. Design.format("video_local_frame_info",
            math.floor(tonumber(L.frameIndex) or 1), L.frameCount, math.floor(tonumber(L.fps) or 8))
    end
    drawLabel(clipTextToWidth(srcTxt, infoW, 7), cx, qY + sp(4), th.fg, 7)
    drawLabel(volTxt, cx + cw - measureLabelWidth(volTxt, 7), qY + sp(4), th.muted, 7)

    local libraryItems = (MediaPlayer and MediaPlayer.library) and MediaPlayer.library() or {}
    local libY = qY + qH + sp(6)
    local listH = (bodyY + bodyH) - libY
    if listH > sp(16) then
        gpu.drawLine(disp, cx, libY - sp(3), cx + cw, libY - sp(3), th.line[1], th.line[2], th.line[3])
        local rowH = sp(19)
        local maxRows = math.max(1, math.floor(listH / rowH))
        local maxOff = math.max(0, #libraryItems - maxRows)
        state.video.libScrollMax = maxOff
        state.video.libScroll = clamp(state.video.libScroll or 0, 0, maxOff)
        local top = state.video.libScroll
        for slot = 1, math.min(maxRows, #libraryItems - top) do
            local it = libraryItems[top + slot]
            local ry = libY + (slot - 1) * rowH
            local isCurLocal = (it.kind == "local") and (L.source == it.path)
            local rowBg = isCurLocal and mixColor(th.card, th.accent, 0.15) or th.card
            drawBox(cx, ry, cw, rowH - sp(2), sp(4), rowBg, true)
            drawBox(cx, ry, cw, rowH - sp(2), sp(4), isCurLocal and th.accent or th.line, false)
            local ic, meta = "video", "STREAM"
            if it.kind == "local" then
                if it.localKind == "audio" then ic, meta = "music", Design.t("video_local_tag_audio")
                elseif it.localKind == "animation" then ic, meta = "play", Design.t("video_local_tag_anim")
                else ic, meta = "image", Design.t("video_local_tag_frames") end
            elseif it.kind == "http" then ic, meta = "play", "HTTP"
            elseif it.kind == "file" then
                ic, meta = (it.isLink and "document" or "video"), "FILE"
                if tonumber(it.duration) and tonumber(it.duration) > 0 then meta = tostring(math.floor(it.duration)) .. "s  " .. meta end
            end
            drawVectorIcon(ic, cx + sp(11), ry + sp(8), sp(10), isCurLocal and th.accent or th.fg, rowBg)
            drawLabel(clipTextToWidth(tostring(it.title or it.id or ""), cw - sp(116), 8), cx + sp(21), ry + sp(5),
                th.fg, 8, isCurLocal and "bold" or nil)
            drawLabel(meta, cx + cw - measureLabelWidth(meta, 7) - sp(6), ry + sp(5), th.muted, 7)
            local item = it
            addZone(cx, ry, cw, rowH - sp(2), function()
                if item.kind == "local" then
                    MediaPlayer.playLocalItem(item)
                elseif item.kind == "stream" then
                    MediaPlayer.clearLocal()
                    pcall(player.play, item.id, state.video.quality)
                elseif item.kind == "http" then
                    MediaPlayer.openSourceInDisplays(item.url, item.title)
                else
                    local src = item.path or ("videos/" .. tostring(item.id))
                    if item.isLink then src = MediaPlayer.readLink(src) end
                    MediaPlayer.openSourceInDisplays(src, item.title)
                end
            end)
        end
    end
end

function renderVideoBranch(th, wx, wy, ww, wh, pad, cx, cy, cw, ch, winId, winRect, winIsMaximized)
    local id = winId
    if type(state.video) ~= "table" then
        state.video = { quality = "medium", fullscreen = false, tab = "stream", libScroll = 0 }
    end
    if state.video.tab ~= "displays" and state.video.tab ~= "stream" then state.video.tab = "stream" end
    if type(state.video.libScroll) ~= "number" then state.video.libScroll = 0 end
    local lib = (MediaPlayer and MediaPlayer.lib) and MediaPlayer.lib()
        or { status = "off", error = "", hint = "", videos = {} }
    local hasBanner = (lib.status == "error")
        and (((lib.error or "") ~= "") or ((lib.hint or "") ~= ""))
    local danger = state.light and { 190, 40, 40 } or { 239, 68, 68 }

    -- Вкладки единого приложения: Stream (WS/HTTP) и Displays (WATERFrAMES)
    local tabH = sp(20)
    local tabW = math.min(sp(96), math.floor((cw - sp(4)) / 2))
    local tabs = {
        { id = "stream", key = "video_tab_stream" },
        { id = "displays", key = "video_tab_displays" },
    }
    for i, tb in ipairs(tabs) do
        local tx = cx + (i - 1) * (tabW + sp(4))
        local act = (state.video.tab == tb.id)
        drawBox(tx, cy, tabW, tabH, sp(5), act and th.card or th.panel, true)
        drawBox(tx, cy, tabW, tabH, sp(5), act and th.accent or th.line, false)
        drawCenteredLabel(Design.t(tb.key), tx + tabW / 2, cy + sp(5),
            act and th.accent or th.muted, 8, act and "bold" or nil)
        local tid = tb.id
        addZone(tx, cy, tabW, tabH, function()
            state.video.tab = tid
            state.video.libScroll = 0
        end)
    end
    local bodyY = cy + tabH + sp(4)
    local bodyH = math.max(sp(40), ch - tabH - sp(4))

    -- ===== Режим 2: экраны WATERFrAMES / CC: WATERMeDIA =====
    if state.video.tab == "displays" then
        MediaPlayer.render(id, th, cx, bodyY, cw, bodyH)
        return
    end

    -- ===== Локальное воспроизведение (dfpwm / nfp / axv / папки кадров) =====
    if MediaPlayer and MediaPlayer.localIsActive and MediaPlayer.localIsActive() then
        renderLocalVideoBranch(th, cx, bodyY, cw, bodyH)
        return
    end

    -- ===== Режим 1: поток и библиотека (WS/HTTP + videos/) =====
    if not player then
        drawCenteredLabel(Design.t("video_offline"), cx + cw / 2, bodyY + sp(16), th.muted, 10, "bold")
        drawCenteredLabel(Design.t("video_no_server"), cx + cw / 2, bodyY + sp(32), th.muted, 8)
        if hasBanner then
            drawLabel(clipTextToWidth(tostring(lib.error or ""), cw - sp(8), 8, "bold"),
                cx, bodyY + sp(50), danger, 8, "bold")
            if (lib.hint or "") ~= "" then
                drawLabel(clipTextToWidth(tostring(lib.hint), cw - sp(8), 7),
                    cx, bodyY + sp(60), th.muted, 7)
            end
        end
        return
    end
    local ps = player.state
    local via = (Player and Player.formatTime) or ps.formatTime or function(t)
        t = math.max(0, math.floor(tonumber(t) or 0))
        local h = math.floor(t / 3600)
        local m = math.floor((t % 3600) / 60)
        local s = t % 60
        if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
        return string.format("%d:%02d", m, s)
    end
    local function doReconnect()
        pcall(function() player.configure(player.state.url or "") end)
        pcall(function() player.refresh() end)
        if MediaPlayer and MediaPlayer.loadServerList then pcall(MediaPlayer.loadServerList, true) end
        if MediaPlayer and MediaPlayer.scanPeripherals then pcall(MediaPlayer.scanPeripherals) end
    end

    local pvX, pvY, pvW = cx, bodyY, cw
    local pvH = hasBanner and math.max(sp(50), math.floor(bodyH * 0.34))
        or math.max(sp(56), math.floor(bodyH * 0.44))
    drawBox(pvX, pvY, pvW, pvH, sp(7), { 0, 0, 0 }, true)
    drawBox(pvX, pvY, pvW, pvH, sp(7), th.line, false)
    local drewFrame = false
    if ps.frameData and not isTermBridge then
        local fw, fh = tonumber(ps.frameW) or 0, tonumber(ps.frameH) or 0
        if fw > 0 and fh > 0 then
            local sc = math.min((pvW - sp(4)) / fw, (pvH - sp(4)) / fh)
            local dw = math.max(2, math.floor(fw * sc))
            local dh = math.max(2, math.floor(fh * sc))
            local dx = pvX + math.floor((pvW - dw) / 2)
            local dy = pvY + math.floor((pvH - dh) / 2)
            local okD, resD = pcall(player.draw, gpu, disp, dx, dy, dw, dh)
            drewFrame = okD and resD == true
        end
    end
    if not drewFrame then
        local msg, sub
        if ps.status == "connecting" then
            msg, sub = Design.t("video_connecting"), ps.url or ""
        elseif ps.status == "buffering" then
            msg, sub = Design.t("video_buffering"), ps.current and ps.current.title or ""
        elseif ps.status == "offline" or ps.status == "error" then
            msg, sub = Design.t("video_offline"), (ps.url == "" and Design.t("video_no_server") or (ps.error or ps.url or ""))
        elseif ps.status == "paused" then
            msg, sub = Design.t("video_paused"), ps.current and ps.current.title or ""
        elseif ps.status == "playing" then
            msg, sub = Design.t("video_buffering"), ps.current and ps.current.title or ""
        else
            msg, sub = Design.t("video_no_signal"), ps.current and ps.current.title or ""
        end
        drawCenteredLabel(msg, pvX + pvW / 2, pvY + pvH / 2 - sp(10), th.muted, 10, "bold")
        if sub and sub ~= "" then
            drawCenteredLabel(clipTextToWidth(sub, pvW - sp(20), 8), pvX + pvW / 2, pvY + pvH / 2 + sp(6), th.accent, 8)
        end
    end
    local stTxt = (ps.status == "playing" and Design.t("video_playing"))
        or (ps.status == "paused" and Design.t("video_paused"))
        or (ps.status == "buffering" and Design.t("video_buffering"))
        or (ps.connected and Design.t("video_online") or Design.t("video_offline"))
    drawBox(pvX + sp(5), pvY + sp(5), math.max(sp(40), measureLabelWidth(stTxt, 7) + sp(12)), sp(14), sp(4), th.panel, true)
    drawLabel(stTxt, pvX + sp(11), pvY + sp(8), ps.status == "playing" and th.accent or th.muted, 7)

    -- Кнопки управления потоком
    local ctrlY = pvY + pvH + sp(5)
    local ctrlH = sp(19)
    local function vbtn(label, x, w, accent, fn)
        if w <= 0 then return 0 end
        drawBox(x, ctrlY, w, ctrlH, sp(4), accent and th.accent or th.card, true)
        drawBox(x, ctrlY, w, ctrlH, sp(4), accent and th.accent or th.line, false)
        drawCenteredLabel(clipTextToWidth(label, w - sp(6), 8), x + w / 2, ctrlY + sp(4),
            accent and th.bg or th.fg, 8, accent and "bold" or nil)
        if fn then addZone(x, ctrlY, w, ctrlH, fn) end
        return w
    end
    local bx = cx
    local playLbl = (ps.status == "playing" and Design.t("video_pause"))
        or (ps.status == "paused" and Design.t("video_resume"))
        or Design.t("video_play")
    bx = bx + vbtn(playLbl, bx, sp(56), true, function()
        if ps.status == "playing" then
            pcall(player.pause)
        elseif ps.status == "paused" then
            pcall(player.resume)
        elseif ps.current then
            pcall(player.play, ps.current.id, state.video.quality)
        elseif ps.videos and ps.videos[1] then
            pcall(player.play, ps.videos[1].id, state.video.quality)
        end
    end) + sp(3)
    bx = bx + vbtn(Design.t("video_stop"), bx, sp(40), false, function() pcall(player.stop) end) + sp(3)
    local curVol = tonumber(state.video.volume or 0.8) or 0.8
    bx = bx + vbtn("<<", bx, sp(22), false, function()
        pcall(player.seek, clamp((ps.time or 0) - 10, 0, ps.duration or 0))
    end) + sp(3)
    bx = bx + vbtn(">>", bx, sp(22), false, function()
        pcall(player.seek, clamp((ps.time or 0) + 10, 0, ps.duration or 0))
    end) + sp(3)
    bx = bx + vbtn("-V", bx, sp(20), false, function()
        state.video.volume = clamp(curVol - 0.1, 0, 1)
        if player.state then player.state.volume = state.video.volume end
    end) + sp(2)
    bx = bx + vbtn("+V", bx, sp(20), false, function()
        state.video.volume = clamp(curVol + 0.1, 0, 1)
        if player.state then player.state.volume = state.video.volume end
    end) + sp(4)

    local fsW = sp(52)
    local fsX = cx + cw - fsW
    local timeTxt = via(ps.time or 0) .. " / " .. via(ps.duration or 0)
    local timeW = measureLabelWidth(timeTxt, 8)
    drawLabel(timeTxt, bx, ctrlY + sp(5), th.muted, 8)
    bx = bx + timeW + sp(5)
    local seekW = fsX - sp(5) - bx
    if seekW > sp(16) then
        local trackY = ctrlY + sp(8)
        drawBox(bx, trackY, seekW, sp(4), sp(2), th.bg, true)
        local dur = tonumber(ps.duration) or 0
        local ratio = dur > 0 and clamp((ps.time or 0) / dur, 0, 1) or 0
        if ratio > 0 then
            drawBox(bx, trackY, math.max(sp(2), math.floor(seekW * ratio)), sp(4), sp(2), th.accent, true)
        end
        local seekX, seekWidth = bx, seekW
        addZone(seekX, ctrlY, seekWidth, ctrlH, function(clickX)
            if dur > 0 and clickX then
                pcall(player.seek, clamp((clickX - seekX) / math.max(1, seekWidth), 0, 1) * dur)
            end
        end)
    end
    vbtn(state.video.fullscreen and Design.t("video_btn_window") or Design.t("video_btn_full"), fsX, fsW, false, function()
        state.video.fullscreen = not state.video.fullscreen
        if state.video.fullscreen then
            state.startOpen = false
            state.context = nil
            state.imagePickerOpen = false
            state.volumeOpen = false
        end
    end)

    -- Качество + обновление/переподключение (WS + HTTP-список)
    local qY = ctrlY + ctrlH + sp(4)
    local qH = sp(16)
    drawLabel(clipTextToWidth(Design.t("video_quality") .. ":", sp(50), 7), cx, qY + sp(4), th.muted, 7)
    local qx = cx + sp(54)
    local qualities = { { "low", "video_quality_low" }, { "medium", "video_quality_medium" }, { "high", "video_quality_high" } }
    for _, qopt in ipairs(qualities) do
        local qw = sp(48)
        local act = (state.video.quality == qopt[1])
        drawBox(qx, qY, qw, qH, sp(4), act and th.accent or th.card, true)
        drawBox(qx, qY, qw, qH, sp(4), act and th.accent or th.line, false)
        drawCenteredLabel(Design.t(qopt[2]), qx + qw / 2, qY + sp(3), act and th.bg or th.fg, 7)
        local qid = qopt[1]
        addZone(qx, qY, qw, qH, function()
            state.video.quality = qid
            if player.state then player.state.quality = qid end
            pcall(player.setQuality, qid)
        end)
        qx = qx + qw + sp(3)
    end
    local rcW = sp(58)
    local rcX = cx + cw - rcW
    drawBox(rcX, qY, rcW, qH, sp(4), th.card, true)
    drawBox(rcX, qY, rcW, qH, sp(4), th.line, false)
    drawCenteredLabel(ps.connected and Design.t("video_refresh") or Design.t("video_reconnect_btn"),
        rcX + rcW / 2, qY + sp(3), th.accent, 7)
    addZone(rcX, qY, rcW, qH, doReconnect)
    local libraryItems = (MediaPlayer and MediaPlayer.library) and MediaPlayer.library() or {}
    if qx < rcX - sp(8) then
        local infoTxt = string.format("%d %s", #libraryItems, Design.t("video_library"))
        drawLabel(clipTextToWidth(infoTxt, rcX - sp(5) - qx, 7), qx + sp(2), qY + sp(4), th.muted, 7)
    end

    -- Баннер ошибки HTTP (например, Domain not permitted -> computercraft-server.toml -> http.rules)
    if hasBanner then
        local bY = qY + qH + sp(3)
        local bH = sp(22)
        drawBox(cx, bY, cw, bH, sp(4), mixColor(th.card, danger, 0.12), true)
        drawBox(cx, bY, cw, bH, sp(4), danger, false)
        local errLine = tostring(lib.error or "")
        if errLine ~= "" then
            drawLabel(clipTextToWidth(errLine, cw - sp(12), 8, "bold"), cx + sp(6), bY + sp(3), danger, 8, "bold")
        end
        local hintLine = tostring(lib.hint or "")
        if hintLine ~= "" then
            drawLabel(clipTextToWidth(hintLine, cw - sp(12), 7), cx + sp(6), bY + sp(12), th.fg, 7)
        end
    end

    -- Объединённая библиотека: WS-поток + HTTP-сервер + локальные файлы videos/
    local libY = hasBanner and (qY + qH + sp(3) + sp(22) + sp(3)) or (qY + qH + sp(6))
    local listH = cy + ch - libY
    if listH > sp(16) then
        gpu.drawLine(disp, cx, libY - sp(3), cx + cw, libY - sp(3), th.line[1], th.line[2], th.line[3])
        local items = libraryItems
        local rowH = sp(19)
        local maxRows = math.max(1, math.floor(listH / rowH))
        local maxOff = math.max(0, #items - maxRows)
        state.video.libScrollMax = maxOff
        state.video.libScroll = clamp(state.video.libScroll or 0, 0, maxOff)
        if #items == 0 then
            local msg
            if lib.status == "loading" then msg = Design.t("video_http_loading")
            elseif ps.url == "" then msg = Design.t("video_no_server")
            else msg = Design.t("video_empty") end
            drawLabel(clipTextToWidth(msg, cw - sp(4), 8), cx + sp(2), libY + sp(3), th.muted, 8)
        else
            local top = state.video.libScroll
            for slot = 1, math.min(maxRows, #items - top) do
                local it = items[top + slot]
                local ry = libY + (slot - 1) * rowH
                local isCur = (it.kind == "stream") and it.cur == true
                local rowBg = isCur and mixColor(th.card, th.accent, 0.15) or th.card
                drawBox(cx, ry, cw, rowH - sp(2), sp(4), rowBg, true)
                drawBox(cx, ry, cw, rowH - sp(2), sp(4), isCur and th.accent or th.line, false)
                local ic = (it.kind == "stream") and "play" or ((it.kind == "http") and "play" or "video")
                local meta = (it.kind == "http") and "HTTP" or ((it.kind == "file") and "FILE" or "STREAM")
                if it.kind == "local" then
                    if it.localKind == "audio" then ic, meta = "music", Design.t("video_local_tag_audio")
                    elseif it.localKind == "animation" then ic, meta = "play", Design.t("video_local_tag_anim")
                    else ic, meta = "image", Design.t("video_local_tag_frames") end
                end
                if it.isLink then ic = "document" end
                drawVectorIcon(ic, cx + sp(11), ry + sp(8), sp(10), isCur and th.accent or th.fg, rowBg)
                local titleTxt = tostring(it.title or it.id or "")
                drawLabel(clipTextToWidth(titleTxt, cw - sp(116), 8), cx + sp(21), ry + sp(5),
                    th.fg, 8, isCur and "bold" or nil)
                if it.kind ~= "local" and tonumber(it.duration) and tonumber(it.duration) > 0 then
                    meta = via(it.duration) .. "  " .. meta
                end
                drawLabel(meta, cx + cw - measureLabelWidth(meta, 7) - sp(6), ry + sp(5), th.muted, 7)
                local item = it
                addZone(cx, ry, cw, rowH - sp(2), function()
                    if item.kind == "local" then
                        MediaPlayer.playLocalItem(item)
                    elseif item.kind == "stream" then
                        MediaPlayer.clearLocal()
                        pcall(player.play, item.id, state.video.quality)
                    elseif item.kind == "http" then
                        MediaPlayer.openSourceInDisplays(item.url, item.title)
                    else
                        local src = item.path or ("videos/" .. tostring(item.id))
                        if item.isLink then src = MediaPlayer.readLink(src) end
                        MediaPlayer.openSourceInDisplays(src, item.title)
                    end
                end)
            end
        end
    end
end
function renderSettingsBranch(th, wx, wy, ww, wh, pad, cx, cy, cw, ch, winId, winRect, winIsMaximized)
    local id = winId
        -- Редизайн настроек: Оформление / Экран / Приложения / О системе
        local navW = math.min(sp(88), math.floor(cw * 0.26))
        gpu.drawLine(disp, cx + navW, wy, cx + navW, wy + wh, th.line[1], th.line[2], th.line[3])
        local navItems = {
            { id = "appearance", key = "tab_style", icon = "sun" },
            { id = "desktop",    key = "tab_screen", icon = "desktop" },
            { id = "apps",       key = "tab_apps", icon = "layers" },
            { id = "keyboard",   key = "tab_keyboard", icon = "keyboard" },
            { id = "about",      key = "tab_about", icon = "info" },
            { id = "language",   key = "tab_language", icon = "globe" },
        }
        for i, item in ipairs(navItems) do
            local ny = cy + (i - 1) * sp(24)
            local act = (state.settingsTab == item.id)
            if act then
                drawBox(cx, ny, navW - sp(6), sp(20), sp(5), th.card, true)
                drawBox(cx, ny, navW - sp(6), sp(20), sp(5), mixColor(th.line, th.accent, 0.4), false)
            end
            drawVectorIcon(item.icon, cx + sp(11), ny + sp(10), sp(11), act and th.accent or th.muted,
                act and th.card or th.panel)
            drawLabel(clipTextToWidth(Design.t(item.key), navW - sp(26), 8), cx + sp(19), ny + sp(6),
                act and th.accent or th.muted, 8, act and "bold" or nil)
            addZone(cx, ny, navW - sp(6), sp(20), function()
                state.settingsTab = item.id
                state.settingsScroll = 0
                state.settingsError = ""
                state.settingsColorField = nil
                state.settingsColorReplace = false
                state.appsConfirm = nil
                if item.id == "apps" then state.appsRefresh = true end
            end)
        end

        local rx = cx + navW + sp(8)
        local rw = cw - navW - sp(10)
        if rw < sp(80) then rw = sp(80) end

        local function drawScrollBar(maxScroll)
            if maxScroll <= 0 then return end
            local sbX = rx + rw - sp(3)
            local sbW = sp(4)
            drawBox(sbX, cy, sbW, ch, math.floor(sbW / 2), th.bg, true)
            local contentH = ch + maxScroll
            local thumbH = math.max(sp(18), math.floor(ch * (ch / contentH)))
            local maxThumbY = ch - thumbH
            local thumbY = cy + math.floor(maxThumbY * clamp((state.settingsScroll or 0) / maxScroll, 0, 1))
            drawBox(sbX, thumbY, sbW, thumbH, math.floor(sbW / 2), th.accent, true)
        end

        if state.settingsTab == "appearance" then
            local scroll = state.settingsScroll or 0
            local contentW = rw - sp(10)
            local y = cy - scroll
            local totalH = 0
            local function vis(top, h)
                return top >= cy - 1 and top + h <= cy + ch + 1
            end

            -- Заголовок
            if vis(y, sp(20)) then
                drawLabel(Design.t("appearance_title"), rx, y + sp(1), th.fg, 10, "bold")
                drawLabel(clipTextToWidth(Design.t("appearance_desc"), contentW, 7), rx, y + sp(13), th.muted, 7)
            end
            y = y + sp(24)

            -- Карточки темы
            local themeW = math.floor((contentW - sp(6)) / 2)
            local themeH = sp(48)
            local themes = {
                { key = "dark", light = false,
                  cols = { bg = {11,10,12}, panel = {25,20,22}, card = {33,25,26}, fg = {246,241,238} } },
                { key = "light", light = true,
                  cols = { bg = {245,238,230}, panel = {255,248,240}, card = {246,236,226}, fg = {36,24,22} } },
            }
            for i, opt in ipairs(themes) do
                local bx = rx + (i - 1) * (themeW + sp(6))
                if vis(y, themeH) then
                    local act = (state.light == opt.light)
                    drawBox(bx, y, themeW, themeH, sp(7), act and mixColor(th.card, th.accent, 0.08) or th.card, true)
                    drawBox(bx, y, themeW, themeH, sp(7), act and th.accent or th.line, false)
                    -- Мини-превью темы
                    local pvX, pvY = bx + sp(6), y + sp(5)
                    local pvW, pvH = themeW - sp(12), sp(27)
                    gpu.fillRect(disp, pvX, pvY, pvW, pvH, opt.cols.bg[1], opt.cols.bg[2], opt.cols.bg[3])
                    gpu.fillRect(disp, pvX + sp(3), pvY + sp(3), pvW - sp(6), sp(6), opt.cols.panel[1], opt.cols.panel[2], opt.cols.panel[3])
                    gpu.fillRect(disp, pvX + sp(3), pvY + sp(11), math.floor((pvW - sp(9)) / 2), sp(13),
                        opt.cols.card[1], opt.cols.card[2], opt.cols.card[3])
                    local accCol = accents[state.accentIdx or 1]
                    local aC = opt.light and accCol.light or accCol.dark
                    gpu.fillRect(disp, pvX + sp(5), pvY + sp(13), sp(8), sp(2), aC[1], aC[2], aC[3])
                    gpu.fillRect(disp, pvX + math.floor(pvW / 2) + sp(1), pvY + sp(11), math.floor((pvW - sp(9)) / 2), sp(9),
                        opt.cols.panel[1], opt.cols.panel[2], opt.cols.panel[3])
                    drawBox(pvX, pvY, pvW, pvH, sp(3), opt.cols.fg, false)
                    drawLabel(Design.t(opt.key), bx + sp(8), y + themeH - sp(12), act and th.accent or th.fg, 9, "bold")
                    if act then
                        drawVectorIcon("check", bx + themeW - sp(12), y + themeH - sp(8), sp(11), th.accent, th.card)
                    end
                    addZone(bx, y, themeW, themeH, function()
                        state.light = opt.light
                        saveUiConfig()
                    end)
                end
            end
            y = y + themeH + sp(6)

            -- Акцент: 5 пресетов + кнопка своего цвета (HEX/RGB в компактной форме)
            local accH = sp(32)
            if vis(y, accH) then
                drawBox(rx, y, contentW, accH, sp(7), th.card, true)
                drawBox(rx, y, contentW, accH, sp(7), th.line, false)
                drawLabel(Design.t("accent"), rx + sp(8), y + sp(11), th.fg, 9, "bold")
                local swD = sp(18)
                local step = sp(26)
                local slots = #accents + 1
                local startX = rx + contentW - sp(8) - slots * step + sp(4)
                local customAccCol = state.accentColor and parseHexColor(state.accentColor) or nil
                local customActive = customAccCol ~= nil
                for i, acc in ipairs(accents) do
                    local sx = startX + (i - 1) * step
                    local sy = y + math.floor((accH - swD) / 2)
                    local act = (state.accentIdx == i) and not customActive
                    local col = state.light and acc.light or acc.dark
                    drawBox(sx, sy, swD, swD, math.floor(swD / 2), col, true)
                    if act then
                        drawBox(sx - sp(2), sy - sp(2), swD + sp(4), swD + sp(4), math.floor((swD + sp(4)) / 2), th.fg, false)
                    end
                    local idx = i
                    addZone(sx - sp(3), y, step, accH, function()
                        state.accentIdx = idx
                        state.accentColor = nil
                        pcall(applyCustomPaletteColors)
                        saveUiConfig()
                    end)
                end
                -- Свой цвет (открывает компактную форму HEX/RGB)
                local csx = startX + #accents * step
                local csy = y + math.floor((accH - swD) / 2)
                local swCol = customAccCol or th.bg
                drawBox(csx, csy, swD, swD, math.floor(swD / 2), swCol, true)
                drawBox(csx, csy, swD, swD, math.floor(swD / 2), customActive and th.accent or th.line, false)
                drawVectorIcon("plus", csx + swD / 2, csy + swD / 2, sp(9),
                    customActive and mixColor(swCol, th.fg, 0.7) or th.fg, swCol)
                addZone(csx - sp(3), y, step, accH, function()
                    state.accentPickerOpen = true
                    state.accentPickerField = nil
                    state.accentPickerDraft = state.accentColor or toHexColor(
                        (state.light and (accents[state.accentIdx] or accents[1]).light)
                        or (accents[state.accentIdx] or accents[1]).dark)
                    state.accentPickerReplace = false
                    state.accentPickerError = ""
                end)
            end
            y = y + accH + sp(6)

            -- Фон рабочего стола: базовый + 5 цветовых пресетов, HEX/RGB с живой синхронизацией
            local bgList = state.light and (Design.bgPresetsLight or bgPresets) or bgPresets
            local customBg = state.bgColor and parseHexColor(state.bgColor) or nil
            local curBg = customBg or bgList[state.bgIdx] or bgPresets[state.bgIdx]
                or (state.light and {245, 238, 230} or {11, 10, 12})
            local bgH = sp(84)
            if vis(y, bgH) then
                drawBox(rx, y, contentW, bgH, sp(7), th.card, true)
                drawBox(rx, y, contentW, bgH, sp(7), th.line, false)
                drawLabel(Design.t("desktop_bg"), rx + sp(8), y + sp(6), th.fg, 9, "bold")
                drawLabel(clipTextToWidth(Design.t("desktop_bg_desc"), contentW - sp(16), 7), rx + sp(8), y + sp(17), th.muted, 7)
                -- Пресеты
                local swW = sp(22)
                local swY = y + sp(28)
                for i, preset in ipairs(bgList) do
                    local sx = rx + sp(8) + (i - 1) * (swW + sp(5))
                    local act = (not state.bgColor) and (state.bgIdx == i)
                    drawBox(sx, swY, swW, sp(16), sp(4), preset, true)
                    drawBox(sx, swY, swW, sp(16), sp(4), act and th.accent or th.line, false)
                    if act then drawBox(sx - sp(1), swY - sp(1), swW + sp(2), sp(18), sp(5), th.accent, false) end
                    local idx = i
                    addZone(sx, swY, swW, sp(16), function()
                        state.bgIdx = idx
                        state.bgColor = nil
                        state.settingsError = ""
                        state.settingsColorField = nil
                        state.settingsColorDraft = ""
                        pcall(applyCustomPaletteColors)
                        saveUiConfig()
                    end)
                end
                -- Текущий цвет + live-синхронизация HEX <-> R/G/B + квадрат-превью
                local fieldY = y + sp(49)
                local fieldH = sp(18)
                local activeField = state.settingsColorField
                local liveCol = liveColorFromDraft(curBg, activeField, state.settingsColorDraft)
                local liveHex = toHexColor(liveCol[1], liveCol[2], liveCol[3]):lower()
                local chipX = rx + sp(8)
                drawBox(chipX, fieldY, sp(16), fieldH, sp(4), liveCol, true)
                drawBox(chipX, fieldY, sp(16), fieldH, sp(4), th.fg, false)
                local function drawField(field, label, x, w, value)
                    local active = (activeField == field)
                    local txt = active and (state.settingsColorDraft .. "_") or value
                    drawBox(x, fieldY, w, fieldH, sp(4), th.bg, true)
                    drawBox(x, fieldY, w, fieldH, sp(4), active and th.accent or th.line, false)
                    drawLabel(label, x + sp(4), fieldY + sp(5), th.muted, 7)
                    drawLabel(clipTextToWidth(txt, w - measureLabelWidth(label, 7) - sp(12), 8),
                        x + sp(4) + measureLabelWidth(label, 7) + sp(5), fieldY + sp(4), active and th.accent or th.fg, 8)
                    addZone(x, fieldY, w, fieldH, function()
                        state.settingsColorField = field
                        state.settingsColorReplace = true
                        state.settingsError = ""
                        if field == "hex" then
                            state.settingsColorDraft = liveHex
                        elseif field == "r" then
                            state.settingsColorDraft = tostring(liveCol[1])
                        elseif field == "g" then
                            state.settingsColorDraft = tostring(liveCol[2])
                        else
                            state.settingsColorDraft = tostring(liveCol[3])
                        end
                    end)
                end
                local hexX = chipX + sp(20)
                local hexW = sp(64)
                drawField("hex", "HEX", hexX, hexW, liveHex)
                local rgbX = hexX + hexW + sp(4)
                local rgbW = sp(30)
                drawField("r", "R", rgbX, rgbW, tostring(liveCol[1]))
                drawField("g", "G", rgbX + rgbW + sp(2), rgbW, tostring(liveCol[2]))
                drawField("b", "B", rgbX + (rgbW + sp(2)) * 2, rgbW, tostring(liveCol[3]))
                local applyW = sp(46)
                local applyX = rx + contentW - sp(8) - applyW
                drawBox(applyX, fieldY, applyW, fieldH, sp(4), th.accent, true)
                drawCenteredLabel(Design.t("menu_apply"), applyX + applyW / 2, fieldY + sp(5), th.bg, 7, "bold")
                addZone(applyX, fieldY, applyW, fieldH, function()
                    local field = activeField
                    if not field then
                        state.settingsError = ""
                        return
                    end
                    local draft = tostring(state.settingsColorDraft or "")
                    if field == "hex" then
                        local h = draft:gsub("%s", "")
                        if h:sub(1, 1) ~= "#" then h = "#" .. h end
                        local col = parseHexColor(h)
                        if col then
                            state.bgColor = toHexColor(col[1], col[2], col[3]):lower()
                            state.settingsError = ""
                            state.settingsColorField = nil
                            state.settingsColorReplace = false
                            state.settingsColorDraft = ""
                            pcall(applyCustomPaletteColors)
                            saveUiConfig()
                        else
                            state.settingsError = Design.t("invalid_hex")
                        end
                    else
                        local v = tonumber((draft:gsub("%s", "")))
                        if v and v == math.floor(v) and v >= 0 and v <= 255 then
                            local col = { curBg[1], curBg[2], curBg[3] }
                            if field == "r" then col[1] = v elseif field == "g" then col[2] = v else col[3] = v end
                            state.bgColor = toHexColor(col[1], col[2], col[3]):lower()
                            state.settingsError = ""
                            state.settingsColorField = nil
                            state.settingsColorReplace = false
                            state.settingsColorDraft = ""
                            pcall(applyCustomPaletteColors)
                            saveUiConfig()
                        else
                            state.settingsError = Design.t("invalid_rgb")
                        end
                    end
                end)
                if state.settingsError and state.settingsError ~= "" then
                    drawLabel(clipTextToWidth(state.settingsError, contentW - sp(16), 7), rx + sp(8), y + sp(71), th.accent, 7)
                end
            end
            y = y + bgH + sp(6)

            -- Обои из файла
            local imgName = state.wallpaperImage and fs.getName(state.wallpaperImage) or nil
            local wpH = sp(30)
            if vis(y, wpH) then
                drawBox(rx, y, contentW, wpH, sp(7), th.card, true)
                drawBox(rx, y, contentW, wpH, sp(7), th.line, false)
                drawLabel(Design.t("desktop_bg"), rx + sp(8), y + sp(5), th.fg, 8, "bold")
                local wpTxt = imgName and Design.format("bg_file", imgName) or Design.t("image_default")
                drawLabel(clipTextToWidth(wpTxt, contentW - sp(104), 7), rx + sp(8), y + sp(17), imgName and th.accent or th.muted, 7)
                local pickW = sp(86)
                local pickX = rx + contentW - sp(8) - pickW
                drawBox(pickX, y + sp(6), pickW, sp(17), sp(4), th.bg, true)
                drawBox(pickX, y + sp(6), pickW, sp(17), sp(4), th.accent, false)
                drawCenteredLabel(Design.t("bg_pick"), pickX + pickW / 2, y + sp(11), th.accent, 7, "bold")
                addZone(pickX, y + sp(6), pickW, sp(17), function()
                    state.imagePickerOpen = true
                    state.imagePickerSel = 1
                end)
            end
            y = y + wpH + sp(6)

            -- Рельеф на обоях
            local relH = sp(32)
            if vis(y, relH) then
                drawBox(rx, y, contentW, relH, sp(7), th.card, true)
                drawBox(rx, y, contentW, relH, sp(7), th.line, false)
                drawLabel(Design.t("relief_title"), rx + sp(8), y + sp(6), th.fg, 8, "bold")
                drawLabel(clipTextToWidth(Design.t("relief_desc"), contentW - sp(48), 7), rx + sp(8), y + sp(17), th.muted, 7)
                drawToggle(rx + contentW - sp(36), y + sp(8), state.grid, th)
                addZone(rx, y, contentW, relH, function()
                    state.grid = not state.grid
                    saveUiConfig()
                end)
            end
            y = y + relH + sp(6)

            -- Язык
            local langH = sp(28)
            if vis(y, langH) then
                drawBox(rx, y, contentW, langH, sp(7), th.card, true)
                drawBox(rx, y, contentW, langH, sp(7), th.line, false)
                drawLabel(Design.t("language"), rx + sp(8), y + sp(9), th.fg, 8, "bold")
                local bw = sp(30)
                local enX = rx + contentW - sp(6) - bw
                local ruX = enX - sp(3) - bw
                for _, opt in ipairs({ { "ru", "RU", ruX }, { "en", "EN", enX } }) do
                    local act = (Design.getLanguage() == opt[1])
                    drawBox(opt[3], y + sp(5), bw, sp(17), sp(4), act and th.accent or th.bg, true)
                    drawBox(opt[3], y + sp(5), bw, sp(17), sp(4), act and th.accent or th.line, false)
                    drawCenteredLabel(opt[2], opt[3] + bw / 2, y + sp(10), act and th.bg or th.fg, 8, "bold")
                    addZone(opt[3], y + sp(5), bw, sp(17), function()
                        applyUiLanguage(opt[1])
                    end)
                end
            end
            y = y + langH + sp(6)

            -- Звук: вкл/выкл и громкость (сохраняется в config.json)
            local sndH = sp(48)
            if vis(y, sndH) then
                drawBox(rx, y, contentW, sndH, sp(7), th.card, true)
                drawBox(rx, y, contentW, sndH, sp(7), th.line, false)
                drawLabel(Design.t("sound_title"), rx + sp(8), y + sp(6), th.fg, 8, "bold")
                drawLabel(clipTextToWidth(Design.t("sound_desc"), contentW - sp(56), 7), rx + sp(8), y + sp(17), th.muted, 7)
                drawToggle(rx + contentW - sp(36), y + sp(8), state.soundOn, th)
                addZone(rx, y, contentW - sp(46), sp(24), function()
                    state.soundOn = not state.soundOn
                    saveUiConfig()
                end)
                local vol = math.floor(tonumber(state.soundVolume) or 100)
                local volLbl = Design.t("sound_volume") .. ": " .. tostring(vol) .. "%"
                drawLabel(clipTextToWidth(volLbl, contentW - sp(78), 7), rx + sp(8), y + sp(33), th.fg, 7)
                local vBtnW = sp(20)
                local vValW = sp(34)
                local plusX = rx + contentW - sp(8) - vBtnW
                local valX = plusX - sp(4) - vValW
                local minusX = valX - sp(4) - vBtnW
                local function volBtn(x, label, delta)
                    drawBox(x, y + sp(27), vBtnW, sp(15), sp(3), th.bg, true)
                    drawBox(x, y + sp(27), vBtnW, sp(15), sp(3), th.line, false)
                    drawCenteredLabel(label, x + vBtnW / 2, y + sp(30), th.accent, 8, "bold")
                    addZone(x, y + sp(27), vBtnW, sp(15), function()
                        state.soundVolume = clamp(math.floor((tonumber(state.soundVolume) or 100) + delta), 0, 100)
                        saveUiConfig()
                    end)
                end
                volBtn(minusX, "-", -10)
                drawCenteredLabel(tostring(vol) .. "%", valX + vValW / 2, y + sp(30), th.fg, 7, "bold")
                volBtn(plusX, "+", 10)
            end
            y = y + sndH + sp(8)
            totalH = y + scroll - cy
            state.settingsViewH = ch
            state.settingsContentH = totalH
            local maxScroll = math.max(0, totalH - ch)
            state.settingsScrollMax = maxScroll
            state.settingsScroll = clamp(scroll, 0, maxScroll)
            drawScrollBar(maxScroll)

        elseif state.settingsTab == "desktop" then
            local scroll = state.settingsScroll or 0
            local contentW = rw - sp(10)
            local y = cy - scroll
            local function vis(top, h)
                return top >= cy - 1 and top + h <= cy + ch + 1
            end
            if vis(y, sp(20)) then
                drawLabel(Design.t("screen_title"), rx, y + sp(1), th.fg, 10, "bold")
                drawLabel(clipTextToWidth(Design.t("screen_desc"), contentW, 7), rx, y + sp(13), th.muted, 7)
            end
            y = y + sp(24)

            -- Правая колонка: блок расположения экранов (3x3) и кнопки Identify / Make primary.
            -- Переключатели слева занимают только leftW, поэтому текст и кнопки не перекрываются.
            local gridCell = sp(24)
            local gridGap = sp(2)
            local gridTotal = gridCell * 3 + gridGap * 2
            local gridX = rx + contentW - gridTotal - sp(4)
            local gridY = cy - scroll + sp(28)
            local leftW = math.max(sp(120), gridX - sp(4) - rx)

            local rows = {
                { title = "toggle_date",    desc = "toggle_date_desc",    get = function() return state.showDate end,       set = function(v) state.showDate = v end },
                { title = "toggle_24h",     desc = "toggle_24h_desc",     get = function() return state.use24h end,         set = function(v) state.use24h = v end },
                { title = "toggle_battery", desc = "toggle_battery_desc", get = function() return state.showBatteryPct end, set = function(v) state.showBatteryPct = v end },
                { title = "toggle_trash",   desc = "toggle_trash_desc",   get = function() return state.showTrash end,      set = function(v) state.showTrash = v end },
                { title = "toggle_snap",    desc = "toggle_snap_desc",    get = function() return state.snapToGrid end,     set = function(v) state.snapToGrid = v end },
            }
            local rowH = sp(38)
            for _, item in ipairs(rows) do
                if vis(y, rowH) then
                    local val = item.get()
                    drawBox(rx, y, leftW, rowH - sp(4), sp(7), th.card, true)
                    drawBox(rx, y, leftW, rowH - sp(4), sp(7), th.line, false)
                    drawLabel(clipTextToWidth(Design.t(item.title), leftW - sp(44), 9, "bold"),
                        rx + sp(8), y + sp(5), th.fg, 9, "bold")
                    drawLabel(clipTextToWidth(Design.t(item.desc), leftW - sp(2), 6),
                        rx + sp(2), y + sp(20), th.muted, 6)
                    drawToggle(rx + leftW - sp(32), y + sp(3), val, th)
                    addZone(rx, y, leftW, rowH - sp(4), function()
                        item.set(not val)
                        saveUiConfig()
                    end)
                end
                y = y + rowH
            end

            -- ===== Блок экранов: сетка 3x3, до 5 GPU-экранов =====
            local idBtnH = sp(19)
            local blockH = gridTotal + sp(62)
            drawBox(gridX - sp(4), gridY - sp(4), gridTotal + sp(8), blockH, sp(4), th.panel, true)
            drawBox(gridX - sp(4), gridY - sp(4), gridTotal + sp(8), blockH, sp(4), th.line, false)
            local selectedObj = selectedDisplay()
            for gy = -1, 1 do
                for gx = -1, 1 do
                    local px = gridX + (gx + 1) * (gridCell + gridGap)
                    local py = gridY + (gy + 1) * (gridCell + gridGap)
                    local dispObj = displayAtCell(gx, gy)
                    if dispObj then
                        local isPrimary = (dispObj.num == 1)
                        local isSelected = selectedObj and selectedObj == dispObj
                        local bg = isPrimary and { 32, 24, 22 }
                            or (isSelected and mixColor(th.card, { 255, 80, 0 }, 0.25) or th.card)
                        local border = (isPrimary or isSelected) and { 255, 80, 0 } or th.line
                        drawBox(px, py, gridCell, gridCell, sp(3), bg, true)
                        drawBox(px, py, gridCell, gridCell, sp(3), border, false)
                        drawCenteredLabel(tostring(dispObj.num), px + gridCell / 2, py + sp(6),
                            (isPrimary or isSelected) and { 255, 80, 0 } or th.fg, 10, "bold")
                        local objRef = dispObj
                        addZone(px, py, gridCell, gridCell, function()
                            selectScreen(objRef)
                        end)
                    else
                        drawBox(px, py, gridCell, gridCell, sp(3), th.card, true)
                        drawBox(px, py, gridCell, gridCell, sp(3), th.line, false)
                        local cellDx, cellDy = gx, gy
                        addZone(px, py, gridCell, gridCell, function(clickX, clickY)
                            local sel = selectedDisplay()
                            if not sel then return end
                            if setDisplaySlot(sel, cellDx, cellDy, false) then
                                state.drag = {
                                    mode = "screen_slot",
                                    displayName = sel.name,
                                    grid = { x = gridX, y = gridY, cell = gridCell, gap = gridGap },
                                    lastT = os.clock(), lastX = clickX, lastY = clickY,
                                }
                            end
                        end)
                    end
                end
            end
            -- Имена экранов (для 1-2 экранов — полный список, для 3-5 — выбранный/все кратко)
            local nameParts = {}
            local gpuCount = 0
            for num = 1, MAX_DISPLAYS do
                for _, e in ipairs(Screens.displays or {}) do
                    if e.kind == "gpu" and e.num == num then
                        gpuCount = gpuCount + 1
                        nameParts[#nameParts + 1] = tostring(num) .. ":" .. e.name
                        break
                    end
                end
            end
            local nameTxt
            if gpuCount <= 2 then
                nameTxt = table.concat(nameParts, " ")
            elseif selectedObj then
                nameTxt = tostring(selectedObj.num) .. ":" .. selectedObj.name .. " (" .. tostring(gpuCount) .. "/" .. tostring(MAX_DISPLAYS) .. ")"
            else
                nameTxt = table.concat(nameParts, " ")
            end
            drawLabel(clipTextToWidth(nameTxt, gridTotal + sp(8), 6),
                gridX - sp(4), gridY + gridTotal + sp(5), th.muted, 6)
            -- Кнопка Identify («Показать экран») — номер появится на каждом GPU-экране
            local identifyY = gridY + gridTotal + sp(14)
            local btnW = gridTotal + sp(8)
            local btnX = gridX - sp(4)
            drawBox(btnX, identifyY, btnW, idBtnH, sp(4), th.card, true)
            drawBox(btnX, identifyY, btnW, idBtnH, sp(4), th.accent, false)
            drawCenteredLabel(Design.t("screen_identify"), btnX + btnW / 2, identifyY + sp(5), th.accent, 7, "bold")
            addZone(btnX, identifyY, btnW, idBtnH, function() startScreenIdentify() end)
            -- Кнопка «Сделать главным» — делает главным выбранный экран (1..5)
            local primaryY = identifyY + sp(23)
            drawBox(btnX, primaryY, btnW, idBtnH, sp(4), th.card, true)
            drawBox(btnX, primaryY, btnW, idBtnH, sp(4), th.line, false)
            drawCenteredLabel(Design.t("screen_make_primary"), btnX + btnW / 2, primaryY + sp(5), th.fg, 7, "bold")
            addZone(btnX, primaryY, btnW, idBtnH, function()
                makeSelectedPrimary()
            end)

            -- ===== GPU-режим и таймер бездействия экрана =====
            local controlsY = primaryY + idBtnH + sp(3)
            local cardX, cardW = gridX - sp(4), gridTotal + sp(8)
            local gpuH = sp(24)
            local gpuAvail = state.gpuAvailable == true
            local gpuOn = state.gpuEnabled ~= false and gpuAvail
            local gpuCardBg = gpuAvail and th.card or mixColor(th.bg, th.card, 0.35)
            if vis(controlsY, gpuH) then
                drawBox(cardX, controlsY, cardW, gpuH, sp(4), gpuCardBg, true)
                drawBox(cardX, controlsY, cardW, gpuH, sp(4),
                    (not gpuAvail) and th.line or (gpuOn and th.accent or th.line), false)
                drawLabel(Design.t("gpu_mode"), cardX + sp(4), controlsY + sp(3),
                    gpuAvail and (gpuOn and th.accent or th.fg) or th.muted, 8, "bold")
                if not gpuAvail then
                    -- Короткая подпись, переключатель затемнён и заблокирован
                    drawLabel(clipTextToWidth(Design.t("gpu_none"), cardW - sp(8), 6),
                        cardX + sp(4), controlsY + sp(13), th.muted, 6)
                    drawBox(cardX + cardW - sp(17), controlsY + sp(6), sp(12), sp(6), sp(3),
                        mixColor(th.bg, th.muted, 0.35), true)
                    drawBox(cardX + cardW - sp(17), controlsY + sp(6), sp(4), sp(6), sp(2),
                        th.muted, true)
                else
                    drawToggle(cardX + cardW - sp(30), controlsY + sp(4), gpuOn, th)
                    if not gpuOn then
                        drawLabel(clipTextToWidth(Design.t("gpu_classic"), cardW - sp(32), 6),
                            cardX + sp(4), controlsY + sp(14), th.muted, 6)
                    end
                    addZone(cardX, controlsY, cardW, gpuH, function()
                        if state.gpuAvailable then toggleGpuMode() end
                    end)
                end
            end

            local idleY = controlsY + gpuH + sp(2)
            local idleH = sp(24)
            if vis(idleY, idleH) then
                drawBox(cardX, idleY, cardW, idleH, sp(4), th.card, true)
                drawBox(cardX, idleY, cardW, idleH, sp(4), th.line, false)
                drawLabel(clipTextToWidth(Design.t("idle_title"), cardW - sp(8), 7),
                    cardX + sp(4), idleY + sp(2), th.fg, 7, "bold")
                local idleOpts = {
                    { value = 120, label = Design.t("idle_2m") },
                    { value = 300, label = Design.t("idle_5m") },
                    { value = 0,   label = Design.t("idle_never") },
                }
                local gap = sp(2)
                local padX = sp(3)
                local innerW = cardW - padX * 2 - gap * (#idleOpts - 1)
                local totalW = 0
                local widths = {}
                for i, opt in ipairs(idleOpts) do
                    local mw = math.max(sp(10), measureLabelWidth(opt.label, 6) + sp(2))
                    widths[i] = mw
                    totalW = totalW + mw
                end
                local bx = cardX + padX
                local by = idleY + sp(11)
                local bh = sp(11)
                local cumW = 0
                local prevBoundary = 0
                for i, opt in ipairs(idleOpts) do
                    cumW = cumW + widths[i]
                    local boundary = (i == #idleOpts) and innerW or math.floor(innerW * cumW / math.max(1, totalW) + 0.5)
                    local bw = math.max(sp(6), boundary - prevBoundary)
                    prevBoundary = boundary
                    local active = (tonumber(state.renderIdleSec) or 0) == opt.value
                    drawBox(bx, by, bw, bh, sp(2), active and th.accent or th.bg, true)
                    drawBox(bx, by, bw, bh, sp(2), active and th.accent or th.line, false)
                    drawCenteredLabel(clipTextToWidth(opt.label, bw - sp(2), 6), bx + bw / 2,
                        by + sp(2), active and th.bg or th.fg, 6, active and "bold" or nil)
                    local val = opt.value
                    addZone(bx, by, bw, bh, function()
                        state.renderIdleSec = val
                        state.lastUserActivity = os.clock()
                        state.renderSleepIdle = false
                        updateRenderSleepFlags()
                        saveUiConfig()
                    end)
                    bx = bx + bw + gap
                end
            end
            local rightBottom = idleY + idleH
            y = y + sp(2)
            totalH = math.max(y + scroll - cy, rightBottom - cy + scroll)
            state.settingsViewH = ch
            state.settingsContentH = totalH
            local maxScroll = math.max(0, totalH - ch)
            state.settingsScrollMax = maxScroll
            state.settingsScroll = clamp(scroll, 0, maxScroll)
            drawScrollBar(maxScroll)

        elseif state.settingsTab == "apps" then
            if state.appsRefresh then
                appStore.scanDisks()
                state.appsRefresh = false
            end
            local disk = appStore.disk()

            drawLabel(Design.t("apps_title"), rx, cy, th.fg, 10, "bold")
            local restoreW = sp(86)
            drawBox(rx + rw - restoreW, cy - sp(2), restoreW, sp(16), sp(4), th.card, true)
            drawBox(rx + rw - restoreW, cy - sp(2), restoreW, sp(16), sp(4), th.line, false)
            drawCenteredLabel(Design.t("restore_all"), rx + rw - restoreW / 2, cy + sp(1), th.muted, 7)
            addZone(rx + rw - restoreW, cy - sp(2), restoreW, sp(16), function()
                appStore.restoreAll()
                state.appsSel = 1
                state.appsScroll = 0
            end)

            local diskLabel = disk and (Design.t("disk_prefix") .. disk) or Design.t("no_floppy")
            drawLabel(diskLabel, rx, cy + sp(19), disk and th.accent or th.muted, 8)

            local all = appStore.all()
            state.appsSel = clamp(state.appsSel or 1, 1, math.max(1, #all))
            local rowH = sp(21)
            local listY = cy + sp(33)
            local floppyH = sp(58)
            local maxRows = math.max(1, math.floor((ch - sp(33) - floppyH - sp(13)) / rowH))
            local maxOffset = math.max(0, #all - maxRows)
            state.appsScroll = clamp(state.appsScroll or 0, 0, maxOffset)
            if state.appsSel - 1 < state.appsScroll then state.appsScroll = state.appsSel - 1 end
            if state.appsSel - 1 >= state.appsScroll + maxRows then state.appsScroll = state.appsSel - maxRows end
            local top = state.appsScroll

            for slot = 1, math.min(maxRows, #all - top) do
                local app = all[top + slot]
                local ry = listY + (slot - 1) * rowH
                local hidden = appStore.isHidden(app.id)
                local optional = app.optional == true
                local sel = (top + slot) == state.appsSel
                if sel then
                    drawBox(rx, ry, rw, rowH - sp(2), sp(4), th.card, true)
                    drawBox(rx, ry, rw, rowH - sp(2), sp(4), mixColor(th.line, th.accent, 0.5), false)
                end
                drawBox(rx + sp(2), ry + sp(3), sp(14), sp(14), sp(3), th.bg, true)
                drawVectorIcon(app.icon, rx + sp(9), ry + sp(10), sp(10),
                    hidden and th.muted or th.accent, th.bg)
                local titleX = rx + sp(20)
                local appTitle = Design.appLabel(app.id)
                local titleStyle = sel and "bold" or nil
                drawLabel(appTitle, titleX, ry + sp(5), hidden and th.muted or th.fg, 8, titleStyle)
                local titleW = measureLabelWidth(appTitle, 8, titleStyle)
                if optional then
                    local stTxt = hidden and Design.t("pkg_available") or Design.t("pkg_installed")
                    drawLabel(stTxt, titleX + titleW + sp(6), ry + sp(5), hidden and th.muted or th.accent, 7)
                elseif hidden then
                    drawLabel(Design.t("removed"), titleX + titleW + sp(6), ry + sp(5), th.muted, 7)
                end
                if app.protected then
                    drawLabel(Design.t("system_tag"), rx + rw - sp(40), ry + sp(5), th.muted, 7)
                elseif optional and hidden then
                    local instW = sp(68)
                    local instX = rx + rw - instW
                    drawBox(instX, ry + sp(2), instW, rowH - sp(6), sp(3), th.accent, true)
                    drawCenteredLabel(Design.t("btn_install"), instX + instW / 2, ry + sp(4), th.bg, 7, "bold")
                    addZone(instX, ry, instW, rowH, function()
                        state.appsSel = top + slot
                        local ok, msg = appStore.pkgInstall(app.id)
                        state.appsStatus = msg
                        state.appsRefresh = true
                    end)
                else
                    local dW, mW = sp(26), sp(38)
                    local dX = rx + rw - dW
                    local mX = dX - mW - sp(3)
                    drawBox(mX, ry + sp(2), mW, rowH - sp(6), sp(3), th.card, true)
                    drawBox(mX, ry + sp(2), mW, rowH - sp(6), sp(3), optional and th.accent or th.line, false)
                    drawCenteredLabel(Design.t("btn_move"), mX + mW / 2, ry + sp(4), disk and th.accent or th.muted, 7)
                    addZone(mX, ry, mW, rowH, function()
                        state.appsSel = top + slot
                        if optional then
                            local ok, msg = appStore.exportToDisk(app.id, disk)
                            state.appsStatus = msg
                            if not ok and not disk then state.appsStatus = Design.t("pkg_no_disk") end
                        else
                            local ok, msg = appStore.moveToDisk(app.id, disk)
                            state.appsStatus = msg
                        end
                        state.appsRefresh = true
                        if not optional then
                            state.appsSel = math.min(state.appsSel, math.max(1, #appStore.all()))
                        end
                    end)

                    drawBox(dX, ry + sp(2), dW, rowH - sp(6), sp(3), th.card, true)
                    drawBox(dX, ry + sp(2), dW, rowH - sp(6), sp(3), th.line, false)
                    drawCenteredLabel(Design.t("btn_del"), dX + dW / 2, ry + sp(4), th.accent, 7)
                    addZone(dX, ry, dW, rowH, function()
                        state.appsSel = top + slot
                        state.appsConfirm = app.id
                    end)
                end
                addZone(rx, ry, rw - sp(70), rowH, function() state.appsSel = top + slot end)
            end

            local statusTxt = state.appsStatus ~= "" and state.appsStatus or Design.t("apps_hint")
            drawLabel(clipTextToWidth(statusTxt, rw, 7), rx, cy + ch - sp(9),
                state.appsStatus ~= "" and th.accent or th.muted, 7)

            local fy = cy + ch - floppyH
            gpu.drawLine(disp, rx, fy - sp(3), rx + rw, fy - sp(3), th.line[1], th.line[2], th.line[3])
            drawLabel(Design.t("on_floppy"), rx, fy, th.fg, 8, "bold")
            local diskApps = state.appsDiskApps or {}
            if #diskApps > 2 then
                drawLabel(Design.format("more_fmt", #diskApps - 2), rx + sp(88), fy, th.muted, 7)
            end
            if #diskApps == 0 then
                drawLabel(disk and Design.t("no_disk_apps") or Design.t("insert_floppy"),
                    rx, fy + sp(13), th.muted, 7)
            else
                local shown = 0
                for _, entry in ipairs(diskApps) do
                    if shown < 2 then
                        local ey = fy + sp(13) + shown * sp(18)
                        drawLabel(entry.title, rx, ey, th.fg, 7)
                        drawLabel("[" .. entry.mount .. "]", rx + sp(52), ey, th.muted, 7)
                        local dW2, iW = sp(24), sp(42)
                        local dX2 = rx + rw - dW2
                        local iX = dX2 - iW - sp(2)
                        drawBox(iX, ey - sp(2), iW, sp(14), sp(3), th.card, true)
                        drawBox(iX, ey - sp(2), iW, sp(14), sp(3), th.accent, false)
                        drawCenteredLabel(Design.t("pkg_installed"), iX + iW / 2, ey, th.accent, 7)
                        addZone(iX, ey - sp(2), iW, sp(14), function()
                            local ok, msg = appStore.install(entry)
                            state.appsStatus = msg
                            state.appsRefresh = true
                        end)
                        drawBox(dX2, ey - sp(2), dW2, sp(14), sp(3), th.card, true)
                        drawCenteredLabel(Design.t("btn_del"), dX2 + dW2 / 2, ey, th.muted, 7)
                        addZone(dX2, ey - sp(2), dW2, sp(14), function()
                            local ok, msg = appStore.deleteDiskApp(entry)
                            state.appsStatus = msg
                            state.appsRefresh = true
                        end)
                        shown = shown + 1
                    end
                end
            end
            if state.appsConfirm then
                local app = appStore.find(state.appsConfirm)
                local appTitle = app and Design.appLabel(app.id) or "app"
                local bw = math.min(rw, sp(170))
                local bh = sp(56)
                local bx = rx + math.floor((rw - bw) / 2)
                local by = cy + math.floor((ch - bh) / 2)
                drawBox(bx, by, bw, bh, sp(8), th.panel, true)
                drawBox(bx, by, bw, bh, sp(8), th.accent, false)
                drawCenteredLabel(Design.format("modal_remove_fmt", appTitle),
                    bx + bw / 2, by + sp(8), th.fg, 9, "bold")
                -- Блокируем клики по всему окну, пока открыт диалог подтверждения
                addZone(wx, wy, ww, wh, function() end)
                addZone(bx, by, bw, bh, function() end)
                local bW = math.floor((bw - sp(18)) / 2)
                drawBox(bx + sp(6), by + bh - sp(22), bW, sp(16), sp(4), th.accent, true)
                drawCenteredLabel(Design.t("btn_remove"), bx + sp(6) + bW / 2, by + bh - sp(19), th.bg, 8, "bold")
                addZone(bx + sp(6), by + bh - sp(22), bW, sp(16), function()
                    local idC = state.appsConfirm
                    local appC = appStore.find(idC)
                    local ok, msg
                    if appC and appC.optional then
                        ok, msg = appStore.pkgRemove(idC)
                    else
                        ok, msg = appStore.remove(idC)
                    end
                    state.appsStatus = msg
                    state.appsConfirm = nil
                    state.appsRefresh = true
                end)
                local noX = bx + sp(12) + bW
                drawBox(noX, by + bh - sp(22), bW, sp(16), sp(4), th.card, true)
                drawCenteredLabel(Design.t("btn_cancel"), noX + bW / 2, by + bh - sp(19), th.fg, 8)
                addZone(noX, by + bh - sp(22), bW, sp(16), function() state.appsConfirm = nil end)
            end

        elseif state.settingsTab == "keyboard" then
            local scroll = state.settingsScroll or 0
            local contentW = rw - sp(10)
            local y = cy - scroll
            local function vis(top, h)
                return top >= cy - 1 and top + h <= cy + ch + 1
            end
            if vis(y, sp(20)) then
                drawLabel(Design.t("kb_settings_title"), rx, y + sp(1), th.fg, 10, "bold")
                drawLabel(clipTextToWidth(Design.t("kb_settings_desc"), contentW, 7), rx, y + sp(13), th.muted, 7)
            end
            y = y + sp(24)
            local curLayout = kbCurrent()
            if vis(y, sp(24)) then
                drawLabel(Design.format("kb_current", curLayout.title), rx, y, th.accent, 9, "bold")
                drawLabel(clipTextToWidth(Design.t("kb_switch_hint"), contentW, 7), rx, y + sp(12), th.muted, 7)
            end
            y = y + sp(26)
            local ids = kbEnabledIds()
            for _, id in ipairs(KeyLayouts.order) do
                local lay = KeyLayouts.get(id)
                if lay then
                    local on = false
                    for _, v in ipairs(ids) do if v == id then on = true end end
                    local rowH = sp(40)
                    if vis(y, rowH) then
                        drawBox(rx, y, contentW, rowH - sp(4), sp(7), th.card, true)
                        drawBox(rx, y, contentW, rowH - sp(4), sp(7),
                            on and mixColor(th.line, th.accent, 0.45) or th.line, false)
                        drawLabel(Design.t(lay.titleKey or "kb_layout_en"), rx + sp(8), y + sp(4), th.fg, 9, "bold")
                        drawLabel(tostring(lay.code) .. " - " .. Design.t(on and "kb_enabled" or "kb_disabled"),
                            rx + sp(8), y + sp(15), on and th.accent or th.muted, 7)
                        local preview = table.concat(lay.rows[2] or {}, " ")
                        drawLabel(clipTextToWidth(preview, contentW - sp(52), 7), rx + sp(8), y + sp(24), th.muted, 7)
                        drawToggle(rx + contentW - sp(36), y + sp(9), on, th)
                        addZone(rx, y, contentW, rowH - sp(4), function() kbToggleLayout(id) end)
                    end
                    y = y + rowH
                end
            end
            if state.settingsError and state.settingsError ~= "" and vis(y, sp(14)) then
                drawLabel(clipTextToWidth(state.settingsError, contentW, 7), rx, y + sp(2), th.accent, 7)
                y = y + sp(16)
            end
            local totalH = y + scroll - cy
            state.settingsViewH = ch
            state.settingsContentH = totalH
            local maxScroll = math.max(0, totalH - ch)
            state.settingsScrollMax = maxScroll
            state.settingsScroll = clamp(scroll, 0, maxScroll)
            drawScrollBar(maxScroll)

        elseif state.settingsTab == "about" then
            local scroll = state.settingsScroll or 0
            local contentW = rw - sp(10)
            local y = cy - scroll
            local function vis(top, h)
                return top >= cy - 1 and top + h <= cy + ch + 1
            end
            if vis(y, sp(20)) then
                drawLabel(Design.t("tab_about"), rx, y + sp(1), th.fg, 10, "bold")
                drawLabel(Design.t("about_device"), rx, y + sp(13), th.muted, 7)
            end
            y = y + sp(24)

            -- Карточка логотипа
            local logoH = sp(40)
            if vis(y, logoH) then
                drawBox(rx, y, contentW, logoH, sp(7), th.card, true)
                drawBox(rx, y, contentW, logoH, sp(7), th.line, false)
                drawAxisMark(rx + sp(20), y + sp(20), sp(26), th.accent)
                drawLabel(tostring(releaseInfo.name) .. " " .. tostring(releaseInfo.version), rx + sp(42), y + sp(8), th.fg, 10, "bold")
                drawLabel(tostring(releaseInfo.release or "Smartwork Edition"), rx + sp(42), y + sp(22), th.muted, 8)
            end
            y = y + logoH + sp(6)

            -- Характеристики устройства
            local periphs = {}
            pcall(function() periphs = peripheral.getNames() or {} end)
            local usedKB, totalKB, freeKB = getDiskSummary()
            local memKB = 0
            pcall(function() memKB = math.floor(collectgarbage("count")) end)
            local netTxt, netLevel = getNetworkInfo()
            local specs = {
                { Design.t("spec_screen"), tostring(W) .. "x" .. tostring(H) .. " px  |  " .. Design.t("sys_mode") .. ": " .. (isTermBridge and Design.t("mode_terminal") or Design.t("mode_direct")) .. " (" .. (isPocket and "Pocket" or "Desktop") .. ")", th.fg },
                { Design.t("spec_ram"), Design.format("mem_format", memKB) .. " Lua", th.fg },
                { Design.t("spec_disk"), string.format("%d/%d KB (%d %s)", usedKB, totalKB, freeKB, Design.t("spec_free")), th.muted },
                { Design.t("spec_periph"), tostring(#periphs) .. (periphs[1] and (": " .. table.concat(periphs, ", ", 1, math.min(#periphs, 3))) or ""), th.muted },
                { Design.t("spec_id"), tostring(deviceId), th.fg },
                { Design.t("sys_net"), netTxt, (netLevel == "warn" and th.accent or ((netLevel == "none") and th.muted or th.fg)) },
                { Design.t("sys_lang"), Design.t(Design.getLanguage() == "ru" and "lang_ru" or "lang_en") .. "  |  " .. Design.t("sys_loaded"), th.fg },
                { Design.t("sys_floppy"), getFloppySummary(), th.muted },
            }
            local specRowH = sp(14)
            local specH = sp(22) + #specs * specRowH
            if vis(y, specH) then
                drawBox(rx, y, contentW, specH, sp(7), th.card, true)
                drawBox(rx, y, contentW, specH, sp(7), th.line, false)
                drawLabel(Design.t("about_device"), rx + sp(8), y + sp(6), th.fg, 9, "bold")
                for i, row in ipairs(specs) do
                    local ry = y + sp(20) + (i - 1) * specRowH
                    drawLabel(row[1], rx + sp(8), ry, th.muted, 7)
                    drawLabel(clipTextToWidth(row[2], contentW - sp(88), 7), rx + sp(78), ry, row[3], 7)
                end
                gpu.drawLine(disp, rx + sp(8), y + sp(17), rx + contentW - sp(8), y + sp(17), th.line[1], th.line[2], th.line[3])
            end
            y = y + specH + sp(6)

            -- Модули (modules.lua): статусы доступности и безопасности
            local mods = Modules.list()
            local modCardH = sp(22) + #mods * sp(11)
            if vis(y, modCardH) then
                drawBox(rx, y, contentW, modCardH, sp(7), th.card, true)
                drawBox(rx, y, contentW, modCardH, sp(7), th.line, false)
                drawLabel(Design.t("about_modules"), rx + sp(8), y + sp(5), th.fg, 9, "bold")
                local sumTxt = Design.format("modules_summary", Modules.availableCount(), #mods)
                drawLabel(sumTxt, rx + contentW - sp(8) - measureLabelWidth(sumTxt, 7), y + sp(6), th.muted, 7)
                for i, def in ipairs(mods) do
                    local ry = y + sp(18) + (i - 1) * sp(11)
                    local avail = def.available == true
                    local st = Modules.statusText(def)
                    local stCol = th.muted
                    if avail and (def.status == "ok" or def.status == "hq" or def.status == "chatbox"
                        or def.status == "enrolled" or def.status == "directgpu") then
                        stCol = th.accent
                    end
                    drawLabel(clipTextToWidth(Design.t(def.titleKey), sp(96), 7), rx + sp(8), ry,
                        avail and th.fg or th.muted, 7, avail and "bold" or nil)
                    drawLabel(clipTextToWidth(st, contentW - sp(112), 7), rx + sp(104), ry, stCol, 7)
                end
            end
            y = y + modCardH + sp(8)

            -- Кнопки сброса и перезагрузки
            local btnH = sp(20)
            if vis(y, btnH) then
                local rstW = sp(104)
                drawBox(rx, y, rstW, btnH, sp(5), th.card, true)
                drawBox(rx, y, rstW, btnH, sp(5), th.accent, false)
                drawCenteredLabel(Design.t("about_reset"), rx + rstW / 2, y + sp(5), th.accent, 8, "bold")
                addZone(rx, y, rstW, btnH, function()
                    state.light = false
                    state.accentIdx = 1
                    state.accentColor = nil
                    state.bgIdx = 1
                    state.bgColor = nil
                    state.grid = not isTermBridge
                    state.showDate = true
                    state.use24h = true
                    state.showBatteryPct = true
                    state.showTrash = false
                    state.snapToGrid = true
                    state.wallpaperImage = nil
                    state.settingsError = ""
                    state.settingsColorField = nil
                    state.accentPickerOpen = false
                    state.accentPickerField = nil
                    pcall(applyCustomPaletteColors)
                    invalidateWallpaperCache()
                    saveUiConfig()
                    state.aboutStatus = Design.t("about_reset_done")
                end)
                local rbW = sp(88)
                local rbX = rx + contentW - rbW
                drawBox(rbX, y, rbW, btnH, sp(5), th.card, true)
                drawBox(rbX, y, rbW, btnH, sp(5), th.line, false)
                drawCenteredLabel(Design.t("btn_reboot"), rbX + rbW / 2, y + sp(5), th.fg, 8)
                addZone(rbX, y, rbW, btnH, function() os.reboot() end)
                if state.aboutStatus and state.aboutStatus ~= "" then
                    drawLabel(clipTextToWidth(state.aboutStatus, contentW - rstW - rbW - sp(20), 7), rx + rstW + sp(6), y + sp(6), th.accent, 7)
                end
            end
            y = y + btnH + sp(8)

            -- Горячие клавиши
            local keysList = {
                Design.t("key_help"), Design.t("key_win"), Design.t("key_kb"),
                Design.t("key_tabs"), Design.t("key_nav"),
            }
            local keysH = sp(18) + #keysList * sp(11)
            if vis(y, keysH) then
                drawBox(rx, y, contentW, keysH, sp(7), th.card, true)
                drawBox(rx, y, contentW, keysH, sp(7), th.line, false)
                drawLabel(Design.t("help_title"), rx + sp(8), y + sp(6), th.fg, 8, "bold")
                for i, line in ipairs(keysList) do
                    drawLabel(clipTextToWidth(line, contentW - sp(16), 7), rx + sp(8), y + sp(17) + (i - 1) * sp(11), th.muted, 7)
                end
            end
            y = y + keysH + sp(8)

            local totalH = y + scroll - cy
            state.settingsViewH = ch
            state.settingsContentH = totalH
            local maxScroll = math.max(0, totalH - ch)
            state.settingsScrollMax = maxScroll
            state.settingsScroll = clamp(scroll, 0, maxScroll)
            drawScrollBar(maxScroll)

        elseif state.settingsTab == "language" then
            local scroll = state.settingsScroll or 0
            local contentW = rw - sp(10)
            local y = cy - scroll
            local function vis(top, h)
                return top >= cy - 1 and top + h <= cy + ch + 1
            end
            if vis(y, sp(20)) then
                drawLabel(Design.t("lang_title"), rx, y + sp(1), th.fg, 10, "bold")
                drawLabel(clipTextToWidth(Design.t("lang_desc"), contentW, 7), rx, y + sp(13), th.muted, 7)
            end
            y = y + sp(24)
            local langOpts = {
                { id = "en", key = "lang_en", code = "EN" },
                { id = "ru", key = "lang_ru", code = "RU" },
            }
            local cardH = sp(40)
            for _, opt in ipairs(langOpts) do
                local act = (Design.getLanguage() == opt.id)
                if vis(y, cardH) then
                    local cardBg = act and mixColor(th.card, th.accent, 0.08) or th.card
                    drawBox(rx, y, contentW, cardH, sp(7), cardBg, true)
                    drawBox(rx, y, contentW, cardH, sp(7), act and th.accent or th.line, false)
                    drawLabel(Design.t(opt.key), rx + sp(10), y + sp(6), th.fg, 9, "bold")
                    local subTxt = opt.code .. (act and (" · " .. Design.t("lang_selected")) or "")
                    drawLabel(subTxt, rx + sp(10), y + sp(18), act and th.accent or th.muted, 7, act and "bold" or nil)
                    if act then
                        drawVectorIcon("check", rx + contentW - sp(14), y + sp(20), sp(12), th.accent, cardBg)
                    end
                    local oid = opt.id
                    addZone(rx, y, contentW, cardH, function()
                        applyUiLanguage(oid)
                    end)
                end
                y = y + cardH + sp(5)
            end
            local hintH = sp(30)
            if vis(y, hintH) then
                drawBox(rx, y, contentW, hintH, sp(7), th.card, true)
                drawBox(rx, y, contentW, hintH, sp(7), th.line, false)
                drawLabel(clipTextToWidth(Design.t("lang_kb_hint"), contentW - sp(16), 7),
                    rx + sp(8), y + sp(9), th.muted, 7)
            end
            y = y + hintH + sp(8)
            local totalH = y + scroll - cy
            state.settingsViewH = ch
            state.settingsContentH = totalH
            local maxScroll = math.max(0, totalH - ch)
            state.settingsScrollMax = maxScroll
            state.settingsScroll = clamp(scroll, 0, maxScroll)
            drawScrollBar(maxScroll)
        end
end


pcall(tickBootSpinner)
-- ===== Фоновый аудиоплеер Audio (GPU UI) =====
function renderAudio(th, cx, cy, cw, ch)
    local a = AudioApp and AudioApp.ensureInit and AudioApp.ensureInit() or nil
    if not a then return end
    local hasSpk = false
    pcall(function() hasSpk = AudioApp.hasSpeaker() end)
    local sideW = clamp(math.floor(cw * 0.30), math.min(sp(78), cw), sp(132))
    local gap = sp(8)
    local mainX = cx + sideW + gap
    local mainW = math.max(sp(60), cw - sideW - gap)
    -- Плейлист /media
    drawLabel(clipTextToWidth(Design.t("audio_title") .. " /media", sideW, 8, "bold"), cx, cy, th.accent, 8, "bold")
    local listY = cy + sp(16)
    local rowH = sp(19)
    local maxRows = math.max(1, math.floor((ch - sp(16)) / rowH))
    local sel = clamp(math.floor(tonumber(a.sel) or 1), 1, math.max(1, #(a.files or {})))
    local scroll = clamp(math.floor(tonumber(a.scroll) or 0), 0, math.max(0, #(a.files or {}) - maxRows))
    if sel <= scroll then scroll = sel - 1 end
    if sel > scroll + maxRows then scroll = sel - maxRows end
    scroll = clamp(scroll, 0, math.max(0, #(a.files or {}) - maxRows))
    a.scroll = scroll
    if #(a.files or {}) == 0 then
        drawLabel(clipTextToWidth(Design.t("audio_no_files"), sideW, 7), cx, listY + sp(4), th.muted, 7)
    else
        for slot = 1, math.min(maxRows, #a.files - scroll) do
            local idx = scroll + slot
            local f = a.files[idx]
            local ry = listY + (slot - 1) * rowH
            local active = (idx == sel)
            drawBox(cx, ry, sideW, rowH - sp(3), sp(3), active and th.card or th.bg, true)
            drawBox(cx, ry, sideW, rowH - sp(3), sp(3), active and th.accent or th.line, false)
            drawLabel(clipTextToWidth(tostring(f.name), sideW - sp(8), 7), cx + sp(4), ry + sp(4),
                active and th.fg or th.muted, 7, active and "bold" or nil)
            local idxRef = idx
            addZone(cx, ry, sideW, rowH - sp(3), function() AudioApp.selectIndex(idxRef) end)
        end
    end
    -- Карточка плеера
    drawBox(mainX, cy, mainW, ch, sp(6), th.panel, true)
    drawBox(mainX, cy, mainW, ch, sp(6), th.line, false)
    local pad = sp(9)
    local px, py = mainX + pad, cy + pad
    local innerW = math.max(sp(30), mainW - pad * 2)
    -- Иконка + трек + статус
    local iconD = sp(26)
    drawBox(px, py, iconD, iconD, sp(6), th.card, true)
    if Icons and Icons.draw then Icons.draw("audio", px + iconD / 2, py + iconD / 2, sp(16), th.accent, th.card) end
    local title = a.name and tostring(a.name) or Design.t("audio_empty")
    drawLabel(clipTextToWidth(title, innerW - iconD - sp(8), 10, "bold"), px + iconD + sp(8), py + sp(1), th.fg, 10, "bold")
    local stTxt, stCol = Design.t("audio_stopped"), th.muted
    if a.error and a.error ~= "" then stTxt, stCol = Design.t("audio_no_speaker") == a.error and Design.t("audio_no_speaker") or a.error, th.accent
    elseif not hasSpk then stTxt, stCol = Design.t("audio_no_speaker"), th.accent
    elseif a.status == "playing" then stTxt, stCol = Design.t("audio_playing"), th.accent
    elseif a.status == "paused" then stTxt, stCol = Design.t("audio_paused"), th.muted end
    if a.error == "No Speaker" then stTxt = Design.t("audio_no_speaker") end
    drawLabel(clipTextToWidth(stTxt, innerW - iconD - sp(8), 8), px + iconD + sp(8), py + sp(17), stCol, 8)
    local volIcon = "volume_mute"
    if hasSpk and state.soundOn ~= false then
        local v = tonumber(state.audioVolume) or 80
        volIcon = v <= 0 and "volume_mute" or (v < 34 and "volume_low" or (v < 67 and "volume_med" or "volume_high"))
    end
    if Icons and Icons.draw then Icons.draw(volIcon, px + innerW - sp(10), py + sp(12), sp(16), hasSpk and th.muted or th.accent, th.panel) end
    -- Прогресс
    local progY = py + sp(34)
    local total = tonumber(a.totalBytes) or 0
    local read = tonumber(a.bytesRead) or 0
    local ratio = total > 0 and clamp(read / total, 0, 1) or 0
    local barH = sp(7)
    drawBox(px, progY, innerW, barH, math.floor(barH / 2), th.bg, true)
    drawBox(px, progY, innerW, barH, math.floor(barH / 2), th.line, false)
    if ratio > 0 then
        drawBox(px, progY, math.max(barH, math.floor(innerW * ratio)), barH, math.floor(barH / 2), th.accent, true)
    end
    local pctTxt = string.format("%d%%", math.floor(ratio * 100 + 0.5))
    local filesTxt = tostring(#(a.files or {})) .. " /media"
    drawLabel(pctTxt, px, progY + sp(11), th.muted, 7)
    drawLabel(filesTxt, px + innerW - measureLabelWidth(filesTxt, 7), progY + sp(11), th.muted, 7)
    -- Кнопки управления
    local ctrlY = progY + sp(28)
    local btnH = sp(22)
    local function actionBtn(label, x, y, w, active, fn)
        drawBox(x, y, w, btnH, sp(4), active and th.accent or th.card, true)
        drawBox(x, y, w, btnH, sp(4), active and th.accent or th.line, false)
        drawCenteredLabel(label, x + w / 2, y + sp(5), active and th.bg or th.fg, 8, active and "bold" or nil)
        if fn then addZone(x, y, w, btnH, fn) end
    end
    local labels = {
        { icon = "prev", label = Design.t("audio_prev"), fn = function() AudioApp.selectRelative(-1) end },
        { icon = "playpause", label = (a.status == "playing") and Design.t("audio_pause") or Design.t("audio_play"),
          active = (a.status == "playing"), fn = function() AudioApp.toggle() end },
        { icon = "stop", label = Design.t("audio_stop"), fn = function() AudioApp.stop() end },
        { icon = "next", label = Design.t("audio_next"), fn = function() AudioApp.selectRelative(1) end },
        { icon = "loop", label = Design.t("audio_loop"), active = state.audioLoop == true, fn = function() AudioApp.toggleLoop() end },
    }
    local gapB = sp(5)
    local bw = math.floor((innerW - gapB * (#labels - 1)) / #labels)
    local bx = px
    for _, item in ipairs(labels) do
        actionBtn(item.label, bx, ctrlY, bw, item.active, item.fn)
        bx = bx + bw + gapB
    end
    -- Громкость
    local volY = ctrlY + btnH + sp(12)
    local v = clamp(math.floor(tonumber(state.audioVolume) or 80), 0, 100)
    local vIdx = hasSpk and state.soundOn ~= false
    local vx = px
    local smW, smH = sp(24), sp(18)
    drawBox(vx, volY, smW, smH, sp(3), th.card, true)
    drawBox(vx, volY, smW, smH, sp(3), th.line, false)
    drawCenteredLabel("-", vx + smW / 2, volY + sp(4), th.fg, 9, "bold")
    addZone(vx, volY, smW, smH, function() AudioApp.adjustVolume(-10) end)
    vx = vx + smW + sp(5)
    local volTxt = tostring(v) .. "%"
    drawLabel(volTxt, vx, volY + sp(4), th.fg, 8, "bold")
    vx = vx + sp(34)
    drawBox(vx, volY, smW, smH, sp(3), th.card, true)
    drawBox(vx, volY, smW, smH, sp(3), th.line, false)
    drawCenteredLabel("+", vx + smW / 2, volY + sp(4), th.fg, 9, "bold")
    addZone(vx, volY, smW, smH, function() AudioApp.adjustVolume(10) end)
    vx = vx + smW + sp(7)
    local volW = math.max(sp(30), px + innerW - vx)
    local volBarY = volY + sp(6)
    drawBox(vx, volBarY, volW, sp(6), sp(3), th.bg, true)
    drawBox(vx, volBarY, volW, sp(6), sp(3), th.line, false)
    if vIdx and v > 0 then
        drawBox(vx, volBarY, math.max(sp(6), math.floor(volW * v / 100)), sp(6), sp(3), th.accent, true)
    end
    addZone(vx, volY, volW, smH, function(clickX)
        local r = clamp(((tonumber(clickX) or vx) - vx) / math.max(1, volW), 0, 1)
        AudioApp.setVolume(math.floor(r * 100 + 0.5))
    end)
end


function renderTermAudio(tw, th, put, zone, clip, C)
    local a = AudioApp and AudioApp.ensureInit and AudioApp.ensureInit() or nil
    if not a then return end
    local hasSpk = false
    pcall(function() hasSpk = AudioApp.hasSpeaker() end)
    local top = 4
    local bottom = math.max(top, th - 1)
    local icon = (Icons and Icons.term and Icons.term("audio")) or "MUS"
    local title = a.name and tostring(a.name) or Design.t("audio_empty")
    put(1, top, icon, C.accent, C.bg)
    put(math.min(tw, #icon + 2), top, clip(title, math.max(1, tw - #icon - 1)), C.fg, C.bg)
    if top + 1 > bottom then return end
    local total = tonumber(a.totalBytes) or 0
    local read = tonumber(a.bytesRead) or 0
    local ratio = total > 0 and clamp(read / total, 0, 1) or 0
    local barW = math.max(4, math.min(12, tw - 9))
    local filled = math.floor(barW * ratio + 0.5)
    if filled > barW then filled = barW end
    local bar = "[" .. string.rep("#", filled) .. string.rep("-", barW - filled) .. "]"
    put(1, top + 1, bar, C.accent, C.bg)
    local pctTxt = string.format("%d%%", math.floor(ratio * 100 + 0.5))
    put(math.min(tw, #bar + 2), top + 1, clip(pctTxt, math.max(1, tw - #bar - 1)), C.muted, C.bg)
    if top + 2 > bottom then return end
    local function btn(col, row, tok, active, fn)
        if col < 1 or col + #tok - 1 > tw then return col end
        put(col, row, tok, active and C.accent or C.fg, active and C.card or C.panel)
        zone(col, row, #tok, 1, fn)
        return col + #tok + 1
    end
    local rowC = top + 2
    local bx = 1
    bx = btn(bx, rowC, "[<]", false, function() AudioApp.selectRelative(-1) end)
    local playTok = (a.status == "playing") and ("[" .. Design.t("audio_pause") .. "]") or ("[" .. Design.t("audio_play") .. "]")
    bx = btn(bx, rowC, playTok, a.status == "playing", function() AudioApp.toggle() end)
    bx = btn(bx, rowC, "[" .. Design.t("audio_stop") .. "]", false, function() AudioApp.stop() end)
    bx = btn(bx, rowC, "[>]", false, function() AudioApp.selectRelative(1) end)
    if top + 3 > bottom then return end
    local rowL = top + 3
    local loopTok = (state.audioLoop == true) and ("[" .. Design.t("audio_loop") .. "*]") or ("[" .. Design.t("audio_loop") .. "]")
    put(1, rowL, clip(loopTok, math.max(1, tw)), state.audioLoop and C.accent or C.muted, C.panel)
    zone(1, rowL, math.min(#loopTok, tw), 1, function() AudioApp.toggleLoop() end)
    local v = clamp(math.floor(tonumber(state.audioVolume) or 80), 0, 100)
    local volLabel = "-"
    local vx = math.min(tw, #loopTok + 2)
    if vx <= tw then
        put(vx, rowL, "-", C.fg, C.panel); zone(vx, rowL, 1, 1, function() AudioApp.adjustVolume(-10) end)
        vx = vx + 1
    end
    local volTxt = tostring(v) .. "%"
    if vx + #volTxt - 1 <= tw then put(vx, rowL, volTxt, C.fg, C.panel) end
    vx = vx + #volTxt + 1
    if vx <= tw then
        put(vx, rowL, "+", C.accent, C.panel); zone(vx, rowL, 1, 1, function() AudioApp.adjustVolume(10) end)
        vx = vx + 2
    end
    local volTok = (Icons and Icons.volumeTerm and Icons.volumeTerm(v, state.soundOn == false, hasSpk)) or "VOL"
    if vx + #volTok - 1 <= tw then put(vx, rowL, volTok, hasSpk and C.muted or C.accent, C.panel) end
    if top + 4 <= bottom then
        local stTxt, stCol = Design.t("audio_stopped"), C.muted
        if a.error and a.error ~= "" then stTxt, stCol = tostring(a.error), C.accent
        elseif not hasSpk then stTxt, stCol = Design.t("audio_no_speaker"), C.accent
        elseif a.status == "playing" then stTxt, stCol = Design.t("audio_playing"), C.accent
        elseif a.status == "paused" then stTxt, stCol = Design.t("audio_paused"), C.muted end
        if a.error == "No .dfpwm in /media" then stTxt = Design.t("audio_no_files") end
        put(1, top + 4, clip(stTxt, tw), stCol, C.bg)
    end
    local listTop = top + 6
    local maxRows = math.max(0, bottom - listTop + 1)
    local files = a.files or {}
    if maxRows > 0 and #files > 0 then
        local sel = clamp(math.floor(tonumber(a.sel) or 1), 1, #files)
        local scroll = clamp(sel - 1, 0, math.max(0, #files - maxRows))
        for slot = 1, math.min(maxRows, #files - scroll) do
            local idx = scroll + slot
            local f = files[idx]
            local ry = listTop + slot - 1
            local active = (idx == sel)
            put(1, ry, active and ">" or " ", active and C.accent or C.muted, active and C.card or C.bg)
            put(2, ry, clip(tostring(f.name), math.max(1, tw - 2)), active and C.fg or C.muted, active and C.card or C.bg)
            zone(1, ry, tw, 1, function() AudioApp.selectIndex(idx) end)
        end
    end
end

pcall(tickBootSpinner)
-- ===== Окно быстрого запуска Run =====
function renderRunOverlay(th)
    if not state.runOpen then return end
    addZone(0, 0, W, H, function() if RunWin and RunWin.close then RunWin.close() end end)
    local pw = math.min(W - sp(20), sp(300))
    local ph = sp(58)
    local px = math.floor((W - pw) / 2)
    local py = math.max(sp(46), math.floor(H * 0.20))
    addZone(px, py, pw, ph, function() end)
    drawBox(px, py, pw, ph, sp(8), th.panel, true)
    drawBox(px, py, pw, ph, sp(8), th.accent, false)
    drawBox(px + sp(8), py + sp(8), sp(22), sp(22), sp(5), th.card, true)
    drawLabel(">_", px + sp(12), py + sp(12), th.accent, 8, "bold")
    drawLabel(Design.t("run_title"), px + sp(36), py + sp(10), th.fg, 10, "bold")
    local ix, iy = px + sp(10), py + sp(30)
    local iw = pw - sp(20)
    drawBox(ix, iy, iw, sp(17), sp(4), th.bg, true)
    drawBox(ix, iy, iw, sp(17), sp(4), th.line, false)
    if type(RunWin) == "table" and type(RunWin.ensureInput) == "function" then pcall(RunWin.ensureInput) end
    local txt = (state.runInput and state.runInput.text) or ""
    local defaultLabel = (Design.t("run_hint") .. "_")
    local label = txt == "" and defaultLabel or (txt .. ((cursorBlinkVisible and cursorBlinkVisible()) and "_" or " "))
    local shown = clipTextToWidth(label, iw - sp(8), 8)
    drawLabel(shown, ix + sp(4), iy + sp(4), txt ~= "" and th.fg or th.muted, 8)
    local msg, mcol = state.runError ~= "" and state.runError or state.runMessage, state.runError ~= "" and th.accent or th.muted
    if msg == "" or msg == nil then msg = Design.t("run_hint2") end
    drawLabel(clipTextToWidth(msg, iw, 7), ix, py + sp(48), mcol, 7)
end

function renderTermRun(tw, th, put, zone, clip, C)
    if not state.runOpen then return end
    local pock = (pocket ~= nil) or pocketDevice
    local pw = pock and math.max(8, tw - 2) or math.min(tw - 2, 34)
    local ph = 5
    local x0 = math.max(1, math.floor((tw - pw) / 2) + 1)
    local y0 = pock and 3 or math.max(3, math.floor((th - ph) / 2) + 1)
    -- клик вне окна закрывает Run
    zone(1, 1, tw, th, function() if RunWin and RunWin.close then RunWin.close() end end)
    zone(x0, y0, pw, ph, function() end)
    for y = y0, y0 + ph - 1 do
        local rowBg = (y == y0) and C.panel or C.bg
        local line = {}
        for i = 1, pw do line[i] = " " end
        put(x0, y, table.concat(line), C.fg, rowBg)
    end
    put(x0 + 1, y0, ">_ " .. clip(Design.t("run_title"), pw - 5), C.accent, C.panel)
    local txt = (state.runInput and state.runInput.text) or ""
    local prompt = "> " .. txt
    if #prompt >= pw - 2 then prompt = prompt:sub(1, math.max(1, pw - 3)) end
    local cursor = (cursorBlinkVisible and cursorBlinkVisible()) and "_" or "|"
    local shown = clip(prompt, pw - 2)
    put(x0 + 1, y0 + 1, shown, txt == "" and C.muted or C.fg, C.bg)
    put(x0 + 1 + #shown, y0 + 1, cursor, C.accent, C.bg)
    local msg = state.runError ~= "" and state.runError or state.runMessage
    if msg == "" or msg == nil then msg = Design.t("run_hint") end
    put(x0 + 1, y0 + 2, clip(msg, pw - 2), state.runError ~= "" and C.accent or C.muted, C.bg)
    put(x0 + 1, y0 + 3, clip(Design.t("run_hint2"), pw - 2), C.muted, C.bg)
end
function renderWindowContent(th, wx, wy, ww, wh, winId, winRect, winIsMaximized)
    local id = winId or state.activeWin
    local pad = isTermBridge and 3 or sp(9)
    local cx, cy = wx + pad, wy + pad
    local cw, ch = ww - pad * 2, wh - pad * 2

    if Store and (id == Store.appId or (Store.isUserApp and Store.isUserApp(id))) then
        if id == Store.appId then
            Store.renderStore(th, id, cx, cy, cw, ch)
        else
            Store.renderApp(th, id, cx, cy, cw, ch)
        end
    elseif id == "audio" then
        renderAudio(th, cx, cy, cw, ch)
    elseif id == "system" then
        renderFilesBranch(th, wx, wy, ww, wh, pad, cx, cy, cw, ch, winId, winRect, winIsMaximized)
    elseif id == "terminal" then
        local subBarH = sp(18)
        local cf = getConsoleField()
        drawBox(cx, cy, cw, subBarH, sp(5), th.card, true)
        drawLabel("AXIS SHELL", cx + sp(6), cy + sp(3), th.fg, 9, "bold")
        local termKbAllowed = canUseScreenKeyboard()
        if termKbAllowed then
            drawBox(cx + cw - sp(28), cy + sp(2), sp(26), subBarH - sp(4), sp(3), th.bg, true)
            drawVectorIcon("keyboard", cx + cw - sp(15), cy + subBarH / 2, sp(12), th.accent, th.bg)
            addZone(cx + cw - sp(28), cy, sp(28), subBarH, function() toggleKb() end)
        end
        local layW = sp(28)
        local layX = cx + cw - (termKbAllowed and sp(30) or 0) - layW
        drawLayoutButtonGpu(th, "terminal", cf.layout, layX, cy + sp(2), layW, subBarH - sp(4))

        local termY = cy + subBarH + sp(4)
        local termH = ch - subBarH - sp(26)
        drawBox(cx, termY, cw, termH, sp(6), th.bg, true)
        drawBox(cx, termY, cw, termH, sp(6), th.line, false)

        local lineH = sp(13)
        local maxLines = math.max(1, math.floor((termH - sp(22)) / lineH))
        local startIdx = math.max(1, #state.consoleLog - maxLines + 1)
        local ly = termY + sp(5)
        for i = startIdx, #state.consoleLog do
            local line = state.consoleLog[i]
            local isCmd = line:sub(1, 2) == "> "
            drawLabel(clipTextToWidth(line, cw - sp(14), 9), cx + sp(7), ly, isCmd and th.accent or th.fg, 9)
            ly = ly + lineH
        end

        drawLabel(">", cx + sp(7), ly, th.accent, 9, "bold")
        drawSingleLineTextField(th, cf, cx + sp(17), ly, math.max(sp(10), cw - sp(25)), 9,
            { cursor = true, focused = textWindowFocused("terminal"), lineH = sp(14) })
        addZone(cx, termY, cw, termH, function()
            resetCursorBlink()
            setKbOpen(true)
        end)

        local cmds = {
            { label = "HELP",  cmd = "help" },
            { label = "INFO",  cmd = "info" },
            { label = "LS",    cmd = "ls" },
            { label = "CLEAR", cmd = "clear" },
        }
        local btnY = wy + wh - pad - sp(18)
        local btnW = math.floor((cw - sp(12)) / #cmds)
        for i, item in ipairs(cmds) do
            local bx = cx + (i - 1) * (btnW + sp(4))
            drawBox(bx, btnY, btnW, sp(18), sp(4), th.card, true)
            drawBox(bx, btnY, btnW, sp(18), sp(4), th.line, false)
            drawCenteredLabel(item.label, bx + btnW / 2, btnY + sp(3), th.accent, 8)
            addZone(bx, btnY, btnW, sp(18), function() runConsoleCommand(item.cmd) end)
        end

    elseif id == "calculator" then
        local dispH = sp(32)
        drawBox(cx, cy, cw, dispH, sp(6), th.bg, true)
        drawBox(cx, cy, cw, dispH, sp(6), th.line, false)
        if state.calc.op then
            drawLabel(tostring(state.calc.stored) .. " " .. state.calc.op, cx + sp(8), cy + sp(3), th.muted, 8)
        end
        drawLabel(state.calc.display, cx + sp(8), cy + sp(14), th.fg, 13, "bold")

        local keysList = {
            { k = "sqrt", lbl = "V",   sci = true }, { k = "C",  lbl = "C" }, { k = "+-", lbl = "+-" }, { k = "%", lbl = "%" }, { k = "/", lbl = "/" },
            { k = "x2",   lbl = "x2",  sci = true }, { k = "7",  lbl = "7" }, { k = "8",  lbl = "8"  }, { k = "9", lbl = "9" }, { k = "*", lbl = "*" },
            { k = "1/x",  lbl = "1/x", sci = true }, { k = "4",  lbl = "4" }, { k = "5",  lbl = "5"  }, { k = "6", lbl = "6" }, { k = "-", lbl = "-" },
            { k = "|x|",  lbl = "|x|", sci = true }, { k = "1",  lbl = "1" }, { k = "2",  lbl = "2"  }, { k = "3", lbl = "3" }, { k = "+", lbl = "+" },
            { k = "pi",   lbl = "pi",  sci = true }, { k = "0",  lbl = "0" }, { k = ".",  lbl = ","  }, { k = "<", lbl = "<" }, { k = "=", lbl = "=", eq = true },
        }
        local gridY = cy + dispH + sp(5)
        local gridH = ch - dispH - sp(5)
        local cols, rows = 5, 5
        local gap = sp(3)
        local bw = math.floor((cw - gap * (cols - 1)) / cols)
        local bh = math.floor((gridH - gap * (rows - 1)) / rows)

        for idx, item in ipairs(keysList) do
            local r = math.floor((idx - 1) / cols)
            local c = (idx - 1) % cols
            local bx = cx + c * (bw + gap)
            local by = gridY + r * (bh + gap)
            drawBox(bx, by, bw, bh, sp(5), th.card, true)
            drawBox(bx, by, bw, bh, sp(5), item.eq and th.accent or th.line, false)
            local txtCol = (item.sci or item.eq) and th.accent or th.fg
            drawCenteredLabel(item.lbl, bx + bw / 2, by + bh / 2 - sp(4), txtCol, 9)
            addZone(bx, by, bw, bh, function() calcPress(item.k) end)
        end

    elseif id == "notes" then
        local noteH = ch - sp(23)
        local nf = getNotesField()
        drawBox(cx, cy, cw, noteH, sp(6), th.bg, true)
        drawBox(cx, cy, cw, noteH, sp(6), th.line, false)
        addZone(cx, cy, cw, noteH, function()
            resetCursorBlink()
            setKbOpen(true)
        end)

        local textX, textY = cx + sp(8), cy + sp(7)
        local textW = math.max(sp(40), cw - sp(16))
        local noteLines = math.max(1, math.floor((noteH - sp(14)) / sp(14)))
        drawMultilineTextField(th, nf, textX, textY, textW, noteLines, sp(14), 9,
            { focused = textWindowFocused("notes") })

        local btnY = wy + wh - pad - sp(19)
        local b1W = sp(68)
        drawBox(cx, btnY, b1W, sp(19), sp(5), th.card, true)
        drawBox(cx, btnY, b1W, sp(19), sp(5), th.accent, false)
        drawCenteredLabel("+ Time", cx + b1W / 2, btnY + sp(4), th.accent, 8)
        addZone(cx, btnY, b1W, sp(19), function()
            local f = getNotesField()
            TextInput.insert(f, "\n[" .. formatClock() .. "] ", { raw = true })
            state.noteText = f.text
            resetCursorBlink()
        end)

        local b2X = cx + b1W + sp(4)
        local b2W = sp(48)
        drawBox(b2X, btnY, b2W, sp(19), sp(5), th.card, true)
        drawBox(b2X, btnY, b2W, sp(19), sp(5), th.line, false)
        drawCenteredLabel("Clear", b2X + b2W / 2, btnY + sp(4), th.muted, 8)
        addZone(b2X, btnY, b2W, sp(19), function()
            state.noteText = ""
            TextInput.clear(getNotesField())
            resetCursorBlink()
        end)

        local notesKbAllowed = canUseScreenKeyboard()
        local kbBtnW = notesKbAllowed and sp(32) or 0
        local layW = sp(28)
        local layX = cx + cw - kbBtnW - (notesKbAllowed and sp(4) or 0) - layW
        drawLayoutButtonGpu(th, "notes", nf.layout, layX, btnY, layW, sp(19))
        if notesKbAllowed then
            drawBox(cx + cw - kbBtnW, btnY, kbBtnW, sp(19), sp(5), state.kbOpen and th.accent or th.card, true)
            drawVectorIcon("keyboard", cx + cw - kbBtnW / 2, btnY + sp(9), sp(13),
                state.kbOpen and th.bg or th.accent, state.kbOpen and th.accent or th.card)
            addZone(cx + cw - kbBtnW, btnY, kbBtnW, sp(19), function() toggleKb() end)
        end

    elseif id == "camera" then
        drawBox(cx, cy, cw, ch, sp(6), th.bg, true)
        drawBox(cx, cy, cw, ch, sp(6), th.line, false)
        local biome = getCleanBiome()
        local weather = getCleanWeather()
        drawLabel("AXIS WORLD SENSOR", cx + sp(8), cy + sp(8), th.accent, 10, "bold")
        drawLabel("Biome: " .. biome, cx + sp(8), cy + sp(25), th.fg, 9)
        drawLabel("Weather: " .. weather, cx + sp(8), cy + sp(40), th.fg, 9)
        drawLabel("Time: " .. formatClock() .. " (Day " .. gameDayNumber() .. ")", cx + sp(8), cy + sp(55), th.muted, 9)
        drawLabel(string.format("Mode: %s (%dx%d)", isPocket and "Pocket" or "Desktop", W, H), cx + sp(8), cy + sp(70), th.muted, 9)

    elseif id == "timer" then
        local presets = { { "1m", 60 }, { "5m", 300 }, { "15m", 900 } }
        local pw = math.floor((cw - sp(8)) / 3)
        for i, p in ipairs(presets) do
            local bx = cx + (i - 1) * (pw + sp(4))
            local activeP = (state.timerDur == p[2])
            drawBox(bx, cy, pw, sp(19), sp(5), th.card, true)
            drawBox(bx, cy, pw, sp(19), sp(5), activeP and th.accent or th.line, false)
            drawCenteredLabel(p[1], bx + pw / 2, cy + sp(4), activeP and th.accent or th.fg, 9)
            addZone(bx, cy, pw, sp(19), function()
                state.timerEnd = nil
                state.timerDur = p[2]
                state.timerRem = p[2]
            end)
        end

        local rem = state.timerRem
        if state.timerEnd then
            rem = math.max(0, math.ceil(state.timerEnd - os.clock()))
            state.timerRem = rem
            if rem == 0 then state.timerEnd = nil end
        end
        local clockBoxY = cy + sp(24)
        local clockBoxH = math.max(sp(30), ch - sp(52))
        drawBox(cx, clockBoxY, cw, clockBoxH, sp(8), th.bg, true)
        drawCenteredLabel(string.format("%02d:%02d", math.floor(rem / 60), rem % 60), cx + cw / 2, clockBoxY + clockBoxH / 2 - sp(8), th.fg, 18, "bold")

        local ctrlY = wy + wh - pad - sp(20)
        local halfW = math.floor((cw - sp(6)) / 2)
        drawBox(cx, ctrlY, halfW, sp(20), sp(5), th.card, true)
        drawBox(cx, ctrlY, halfW, sp(20), sp(5), th.accent, false)
        drawCenteredLabel(state.timerEnd and Design.t("timer_pause") or Design.t("timer_start"), cx + halfW / 2, ctrlY + sp(4), th.accent, 9)
        addZone(cx, ctrlY, halfW, sp(20), timerToggle)

        drawBox(cx + halfW + sp(6), ctrlY, halfW, sp(20), sp(5), th.card, true)
        drawBox(cx + halfW + sp(6), ctrlY, halfW, sp(20), sp(5), th.line, false)
        drawCenteredLabel(Design.t("timer_reset"), cx + halfW + sp(6) + halfW / 2, ctrlY + sp(4), th.fg, 9)
        addZone(cx + halfW + sp(6), ctrlY, halfW, sp(20), timerReset)

    elseif id == "photocraft" then
        local pal = getPcPalette()
        local gap = sp(3)
        local dark, panel, card = {25,26,30}, {36,37,42}, {49,51,57}
        local lineColor, textColor, muted = {69,73,82}, {237,239,244}, {174,182,193}
        local wide = cw >= sp(286) and ch >= sp(136)
        local railW = wide and sp(28) or sp(22)
        local rightW = wide and sp(112) or 0
        local bh = sp(17)
        local fg = textColor
        local function button(label,x,y,w,h,fn,selected,toolIcon,altFn)
            if w < 1 or h < 1 then return end
            drawBox(x,y,w,h,sp(3),selected and mixColor(card,th.accent,0.28) or card,true)
            drawBox(x,y,w,h,sp(3),selected and th.accent or lineColor,false)
            if toolIcon then
                drawPhotoToolIcon(toolIcon, x + w / 2, y + h / 2, math.min(w, h) * 0.88,
                    selected and th.accent or fg)
            elseif label == "KB" then
                drawVectorIcon("keyboard", x + w / 2, y + h / 2, math.max(sp(11), h - sp(4)),
                    selected and th.accent or fg, selected and mixColor(card, th.accent, 0.28) or card)
            else
                drawCenteredLabel(label,x+w/2,y+math.max(0,math.floor((h-sp(9))/2)),fg,8,selected and "bold" or nil)
            end
            if fn then addZone(x,y,w-1,h-1,fn,altFn) end
        end
        local function row(items,x,y,w,h)
            for i,a in ipairs(items) do
                local x1 = x + math.floor((i-1)*(w+gap)/#items)
                local x2 = x + math.floor(i*(w+gap)/#items) - gap
                button(a[1],x1,y,x2-x1,h,a[2],a[3],nil,a[4])
            end
        end
        local function layerButton(label,action)
            return {label,function() pc.layer(action) end}
        end
        local selectPrev = function() pc.choose(state.pcActive-1) end
        local selectNext = function() pc.choose(state.pcActive+1) end
        local layerHeader = string.format("%d/%d",state.pcActive,#state.pcLayers)
        local function shorten(s,w)
            local n=math.max(1,math.floor(w/math.max(5,sp(5))))
            return utf8Len(s) > n and (n>3 and (utf8Sub(s,1,n-3).."...") or utf8Sub(s,1,n)) or s
        end
        local function swatches(x,y,w)
            local presets = math.min(8, #pal)
            local extraIdx = (state.pcColorIdx > 8 and pal[state.pcColorIdx]) and state.pcColorIdx or nil
            local count = presets + (extraIdx and 1 or 0)
            for i = 1, count do
                local col = (i <= presets) and pal[i] or pal[extraIdx]
                local x1=x+math.floor((i-1)*w/count)
                local x2=x+math.floor(i*w/count)-sp(1)
                drawBox(x1,y,x2-x1,bh,sp(2),col,true)
                if state.pcColorIdx == (i <= presets and i or extraIdx) then drawBox(x1,y,x2-x1,bh,sp(2),{255,255,255},false) end
                local idx = (i <= presets) and i or extraIdx
                addZone(x1,y,x2-x1-1,bh-1,function() pc.setColorIndex(idx) end)
            end
        end
        drawBox(cx,cy,cw,ch,sp(5),dark,true)
        -- Печать текущего активного холста (ЛКМ и ПКМ по кнопке Print)
        local function printNow()
            local okP, msgP = doPrintPhotoCraft()
            state.pcStatus = tostring(msgP or (okP and "Printed" or "Print failed"))
        end
        local menus = {
            {"New",pc.new},
            {wide and "Save..." or "Save",function() pc.pathPrompt("save") end},
            {wide and "Open..." or "Open",function() pc.pathPrompt("load") end},
            {wide and "Undo" or "Z",function() pc.history(false) end},
            {wide and "Redo" or "Y",function() pc.history(true) end},
            {"-",function() pc.brush(-1) end},
            {tostring(state.pcBrushSize).."px",nil,true},
            {"+",function() pc.brush(1) end},
            {"RGB",function() pc.openPicker() end},
            {wide and "Print" or "Prt",printNow,nil,printNow},
        }
        if not wide then menus[#menus+1]={"Lyr",function() pc.finish(); state.pcLayersOpen=not state.pcLayersOpen end,state.pcLayersOpen} end
        row(menus,cx,cy,cw,bh)
        local workY = cy + bh + gap
        local statusH=bh
        local workH = ch-bh-statusH-gap*2
        if workH < sp(30) then
            drawLabel("Open on larger view.",cx+sp(4),workY+sp(3),muted,8)
            return
        end
        local tools={
            {"brush","pc_tool_brush"},{"erase","pc_tool_erase"},{"line","pc_tool_line"},
            {"rect","pc_tool_rect"},{"ellipse","pc_tool_ellipse"},{"fill","pc_tool_fill"},
            {"pick","pc_tool_pick"}
        }
        local step=math.floor(workH/#tools)
        local toolName = Design.t("pc_tool_" .. tostring(state.pcTool))
        for i,t in ipairs(tools) do
            local yy=workY+(i-1)*step
            local height=step-gap
            local active=t[1]==state.pcTool
            if active then toolName=Design.t(t[2]) end
            button(t[2],cx,yy,railW,height,function() pc.selectTool(t[1]) end,active,t[1])
        end
        local midX=cx+railW+gap
        local midW=cw-railW-gap-(wide and rightW+gap or 0)
        local canvasY,canvasH=workY,workH
        if not wide then
            swatches(midX,workY,midW)
            canvasY=workY+bh+gap
            canvasH=workH-bh-gap
        end
        drawBox(midX,canvasY,midW,canvasH,sp(3),panel,true)
        local function layerPanel(x,y,w,h,visuallyWide)
            drawBox(x,y,w,h,sp(3),panel,true)
            local function actions(items,offset,height)
                row(items,x+gap,y+offset,w-2*gap,height or bh)
            end
            local hy=gap
            local actionH=sp(14)
            local actionStep=actionH+gap
            local footerH=3*actionStep+bh+gap
            if visuallyWide then
                drawLabel("COLORS",x+gap,y+gap,muted,7,"bold")
                swatches(x+gap,y+bh,w-2*gap)
                hy=bh*2+gap*2
                drawLabel("LAYERS",x+gap,y+hy+sp(3),muted,7,"bold")
                local navW=math.floor(w*0.55)
                row({{"<",selectPrev},{layerHeader,nil},{">",selectNext}},x+w-navW-gap,y+hy,navW,bh)
            else
                actions({{"<",selectPrev},{layerHeader,nil},{">",selectNext}},hy)
            end
            local bottom=h-gap-footerH
            if bottom < hy+bh then return end
            actions({layerButton("+Add","add"),layerButton("Copy","duplicate"),layerButton("Del","delete")},bottom,actionH)
            actions({layerButton("Up","up"),layerButton("Dn","down"),layerButton(pc.active().visible and "Hide" or "Show","visibility")},bottom+actionStep,actionH)
            actions({layerButton("Name","rename"),{"Clr",function() pc.effect("clear") end},
                     {"Inv",function() pc.effect("invert") end},{"Flip",function() pc.effect("flip") end}},bottom+2*actionStep,actionH)
        end
        if wide then
            layerPanel(midX+midW+gap,workY,rightW,workH,true)
        elseif state.pcLayersOpen then
            layerPanel(midX,canvasY,midW,canvasH,false)
        end
        if wide or not state.pcLayersOpen then
            local cell=math.floor(math.min((midW-gap*2)/PC_W,(canvasH-gap*2)/PC_H))
            if cell >= 1 then
                local innerX=midX+math.floor((midW-cell*PC_W)/2)
                local innerY=canvasY+math.floor((canvasH-cell*PC_H)/2)
                local transparentA,transparentB = {239,240,243},{211,216,221}
                local overlay=pc.overlay()
                for y=1,PC_H do
                    local x=1
                    local function pixel(px)
                        local v=(overlay and overlay[y][px]~=0 and overlay[y][px]) or pc.sample(px,y)
                        return pal[v] or ((math.floor((px-1)/2)+math.floor((y-1)/2))%2==0 and transparentA or transparentB)
                    end
                    while x<=PC_W do
                        local color=pixel(x)
                        local endX=x+1
                        while endX<=PC_W and pixel(endX)==color do endX=endX+1 end
                        gpu.fillRect(disp,innerX+(x-1)*cell,innerY+(y-1)*cell,(endX-x)*cell,cell,
                            color[1],color[2],color[3])
                        x=endX
                    end
                end
                addZone(innerX,innerY,cell*PC_W-1,cell*PC_H-1,
                    function(px,py)
                        if not state.pcInput and not state.pcPickerOpen then
                            pc.press({x=innerX,y=innerY,cell=cell},px,py)
                        end
                    end,
                    function(px,py)
                        if not state.pcInput and not state.pcPickerOpen then
                            pc.press({x=innerX,y=innerY,cell=cell,forceErase=true},px,py)
                        end
                    end)
            end
        end
        local statusW = cw - gap * 2
        local statusMax = math.max(8, math.floor(statusW / math.max(5, sp(5))))
        local statusPre = toolName.." "..state.pcBrushSize.."px | "..pc.active().name.." | "..pc.currentHex().." "
        local status = pc.statusLine(statusPre, tostring(state.pcStatus or ""), statusMax)
        drawLabel(status,cx+gap,cy+ch-statusH+sp(4),muted,8)
        if state.pcPickerOpen then
            addZone(cx,cy,cw,ch,function() end)
            local live = pc.pickerLiveColor()
            local liveHex = pcHexColor(live[1], live[2], live[3])
            local mw = math.min(math.max(sp(200), cw - sp(16)), cw - sp(4))
            local mh = sp(144)
            local mx = cx + math.floor((cw - mw) / 2)
            local my = cy + math.floor((ch - mh) / 2)
            drawBox(mx,my,mw,mh,sp(6),dark,true)
            drawBox(mx,my,mw,mh,sp(6),th.accent,false)
            drawLabel("Color Picker",mx+sp(10),my+sp(8),fg,10,"bold")
            -- Превью выбранного цвета
            local pvS = sp(50)
            local pvX,pvY = mx+sp(10), my+sp(26)
            drawBox(pvX,pvY,pvS,pvS,sp(4),live,true)
            drawBox(pvX,pvY,pvS,pvS,sp(4),{255,255,255},false)
            drawLabel(liveHex,pvX,my+sp(82),muted,8,"bold")
            -- Поля HEX / R / G / B
            local fx = mx + sp(72)
            local fw = math.max(sp(60), mw - sp(84))
            local fh = sp(20)
            local function pickerField(field,label,x,y,w)
                local active = state.pcPickerField == field
                drawBox(x,y,w,fh,sp(4),th.bg,true)
                drawBox(x,y,w,fh,sp(4),active and th.accent or lineColor,false)
                local lblW = math.max(sp(8), measureLabelWidth(label,7))
                drawLabel(label,x+sp(5),y+sp(6),active and th.accent or muted,7,"bold")
                local val = pc.pickerValueText(field)
                drawLabel(clipTextToWidth(val, math.max(sp(10), w - lblW - sp(14)), 8),
                    x + sp(5) + lblW + sp(5), y + sp(5), active and th.accent or fg, 8)
                addZone(x,y,w,fh,function() pc.pickerSetField(field) end)
            end
            pickerField("hex","HEX",fx,my+sp(26),fw)
            local gsp = sp(4)
            local rw = math.floor((fw - gsp*2) / 3)
            pickerField("r","R",fx,my+sp(50),rw)
            pickerField("g","G",fx+rw+gsp,my+sp(50),rw)
            pickerField("b","B",fx+(rw+gsp)*2,my+sp(50),fw-(rw+gsp)*2)
            local btnY = my + mh - sp(28)
            local btnW = sp(52)
            local cancelX = mx + mw - sp(10) - btnW
            local applyX = cancelX - sp(6) - btnW
            drawBox(applyX,btnY,btnW,fh,sp(4),th.accent,true)
            drawCenteredLabel(Design.t("menu_apply") or "Apply",applyX+btnW/2,btnY+sp(5),th.bg,8,"bold")
            addZone(applyX,btnY,btnW,fh,function() pc.pickerApply() end)
            drawBox(cancelX,btnY,btnW,fh,sp(4),card,true)
            drawBox(cancelX,btnY,btnW,fh,sp(4),lineColor,false)
            drawCenteredLabel("Cancel",cancelX+btnW/2,btnY+sp(5),fg,8)
            addZone(cancelX,btnY,btnW,fh,function() pc.pickerCancel() end)
            if state.pcPickerError and state.pcPickerError ~= "" then
                drawLabel(clipTextToWidth(state.pcPickerError, math.max(sp(40), applyX - mx - sp(14)), 7),
                    mx+sp(10), btnY+sp(6), {239,68,68}, 7, "bold")
            end
        end
        if state.pcInput then
            local input=state.pcInput
            local label=({save="Save project",load="Open project",rename="Rename layer"})[input.kind]
            local mx,my,mw,mh=cx+gap,cy+bh+gap,cw-2*gap,sp(63)
            drawBox(mx,my,mw,mh,sp(4),dark,true)
            drawBox(mx,my,mw,mh,sp(4),lineColor,false)
            addZone(cx,cy,cw,ch,function() end)
            drawLabel(label,mx+gap,my+gap,fg,9,"bold")
            drawLabel(input.value,mx+gap,my+sp(19),input.replace and th.accent or fg,9)
            row({{"OK",pc.confirm},{"KB",function() toggleKb() end},{"Cancel",function() pc.cancelInput() end}},mx+gap,my+sp(38),mw-2*gap,bh)
        end

    elseif id == "chat" then
        local gap = isTermBridge and 1 or sp(3)
        local rowH = isTermBridge and 9 or sp(17)
        local chatBg = state.light and {247,246,243} or {23,24,28}
        local chatPanel = state.light and {238,234,228} or {35,38,44}

        local function control(label,x,y,w,h,fn,selected)
            if w<=0 or h<=0 then return end
            drawBox(x,y,w,h,sp(4),chatPanel,true)
            drawBox(x,y,w,h,sp(4),selected and th.accent or th.line,false)
            if label == "KB" then
                drawVectorIcon("keyboard", x + w / 2, y + h / 2, math.max(sp(11), h - sp(4)),
                    selected and th.accent or th.fg, chatPanel)
            else
                local shown = clipTextToWidth(tostring(label or ""), math.max(2, w - sp(4)), 8)
                drawCenteredLabel(shown, x+w/2, y+math.max(0,math.floor((h-sp(9))/2)),
                    selected and th.accent or th.fg, 8, selected and "bold" or nil)
            end
            if fn then addZone(x,y,w-1,h-1,fn) end
        end

        local function clip(text,pixels,fromEnd)
            local charW = isTermBridge and 6 or math.max(5,sp(5))
            local limit = math.max(1,math.floor(pixels/charW))
            local n = utf8Len(text)
            if n <= limit then return text end
            if limit < 4 then return utf8Sub(text, 1, limit) end
            if fromEnd then
                return ".." .. utf8Sub(text, n - limit + 3, n)
            end
            return utf8Sub(text, 1, limit - 2) .. ".."
        end

        local mode = state.chatMode
        local tabW = math.floor((cw - gap * 3) / 4)
        for i, label in ipairs({"Radio", "Global", "World", "Game"}) do
            control(label, cx + (i - 1) * (tabW + gap), cy, tabW, rowH, function() axisChat.select(i) end, mode == i)
            if i ~= mode and (state.chatUnreadByMode[i] or 0) > 0 then
                local dot = isTermBridge and 2 or sp(5)
                gpu.fillRect(disp, cx + (i - 1) * (tabW + gap) + tabW - dot - sp(4),
                    cy + math.max(1, math.floor((rowH - dot) / 2)), dot, dot,
                    th.accent[1], th.accent[2], th.accent[3])
            end
        end

        local subY = cy + rowH + gap
        drawBox(cx, subY, cw, rowH, sp(4), chatPanel, true)
        local subLabel, subRight, subCol
        if mode == 1 then
            if #attachedModems == 0 then
                subLabel = isPocket and "No modem: equip Wireless Modem" or "No modem: add Wireless Modem"
                subCol = th.accent
            elseif hasWirelessModem then
                subLabel = "Wireless OK"
                subCol = th.muted
            else
                subLabel = "Wired only (no wireless link!)"
                subCol = th.accent
            end
            subRight = sp(78)
            control("-", cx + cw - subRight, subY, sp(16), rowH, function() axisChat.radio(-1) end)
            control("+", cx + cw - sp(16), subY, sp(16), rowH, function() axisChat.radio(1) end)
            drawCenteredLabel("CH " .. state.chatRadioCh, cx + cw - subRight / 2, subY + sp(4), th.accent, 8, "bold")
        elseif mode == 2 then
            local cbName = Modules.chatBoxName()
            if cbName and #attachedModems == 0 then
                subLabel = Design.t("chatbox_ready") .. " (" .. tostring(cbName) .. ")"
                subCol = th.muted
            elseif #attachedModems == 0 then
                subLabel = (isPocket and "No modem: equip Wireless Modem" or "No modem: add Wireless Modem")
                subCol = th.accent
            elseif hasWirelessModem then
                subLabel = "Global (" .. deviceName .. ") [wireless]" .. (cbName and (" + ChatBox") or "")
                subCol = th.muted
            else
                subLabel = "Wired only (no wireless link!)" .. (cbName and (" + ChatBox") or "")
                subCol = th.accent
            end
        elseif mode == 3 then
            subLabel = bridgeConfig.worldUrl == "" and "No World URL" or ("Room: " .. bridgeConfig.room)
            subCol = th.muted
        else
            subLabel = bridgeConfig.gameUrl == "" and "No Game URL" or "AxisLink JSON"
            subCol = th.muted
            subRight = sp(28)
            control("API", cx + cw - subRight, subY, subRight, rowH, function() state.chatShowApi = not state.chatShowApi end, state.chatShowApi)
        end
        drawLabel(clip(subLabel, cw - (subRight or 0) - gap * 2), cx + gap, subY + sp(4), subCol or th.muted, 8)

        local inputY = cy + ch - rowH
        local statusY = inputY - rowH
        local logY = subY + rowH + gap
        local logH = statusY - gap - logY

        if logH >= sp(10) then
            drawBox(cx, logY, cw, logH, sp(4), chatBg, true)
            drawBox(cx, logY, cw, logH, sp(4), th.line, false)
            local lines = {}
            local charWidth = isTermBridge and 6 or math.max(5, sp(5))
            local limit = math.max(6, math.floor((cw - gap * 4) / charWidth))
            local function wrap(raw, col)
                while utf8Len(raw) > limit do
                    lines[#lines + 1] = { text = utf8Sub(raw, 1, limit), color = col }
                    raw = utf8Sub(raw, limit + 1)
                end
                lines[#lines + 1] = { text = raw, color = col }
            end
            if mode == 4 and state.chatShowApi then
                wrap("POST JSON to gameUrl:", th.accent)
                wrap('{"proto":"axis-link-v1","text":"Hi"}', th.fg)
            else
                for _, m in ipairs(state.chatLogs[mode]) do
                    local parts = {}
                    if m.tag ~= nil and tostring(m.tag) ~= "" then parts[#parts + 1] = tostring(m.tag) end
                    if m.sender ~= nil and tostring(m.sender) ~= "" then parts[#parts + 1] = tostring(m.sender) .. ":" end
                    if m.text ~= nil and tostring(m.text) ~= "" then parts[#parts + 1] = tostring(m.text) end
                    wrap(table.concat(parts, " "), m.own and th.accent or th.fg)
                end
            end
            local lineH = isTermBridge and 9 or sp(13)
            local maxLines = math.max(1, math.floor((logH - gap * 2) / lineH))
            state.chatScrollMax = math.max(0, #lines - maxLines)
            local scroll = clamp(state.chatScroll[mode] or 0, 0, state.chatScrollMax)
            state.chatScroll[mode] = scroll
            local last = #lines - scroll
            local start = math.max(1, last - maxLines + 1)
            for i = start, last do
                local item = lines[i]
                drawLabel(item.text, cx + gap * 2, logY + gap + (i - start) * lineH, item.color, 8)
            end
        end

        local status = state.chatStatus[mode] or "Type & press Enter"
        local btnH = rowH - gap
        local function chatBtnW(lbl)
            return math.max(sp(22), math.floor(measureLabelWidth(lbl, 8) + sp(12)))
        end
        local rightX = cx + cw
        local function placeRight(label, fn, accent)
            local w = chatBtnW(label)
            rightX = rightX - w
            control(label, rightX, statusY, w, btnH, fn, accent)
            rightX = rightX - gap
        end
        placeRight("Dn", function() axisChat.scroll(-2) end)
        placeRight("Up", function() axisChat.scroll(2) end)
        if cw >= sp(250) then
            local syncLabel = Design.t("chat_sync")
            placeRight(syncLabel, function()
                if axisChat.requestSync then
                    local sent = axisChat.requestSync()
                    if sent then
                        state.chatStatus[state.chatMode] = Design.t("chat_sync_sent")
                    end
                end
            end)
            placeRight("Ping", axisChat.ping)
        end
        local statusMax = rightX - cx - gap * 2
        drawLabel(clip(status, math.max(1, statusMax)), cx + gap, statusY + sp(4), th.muted, 7)

        -- Строка ввода: > Message... [EN/RU] [KB] [Send]
        local sendW = sp(34)
        local layW = sp(28)
        local kbAllowed = canUseScreenKeyboard()
        local kbW = kbAllowed and sp(24) or 0
        local sendX = cx + cw - sendW
        local layX = sendX - gap - layW
        local kbX = kbAllowed and (layX - gap - kbW) or nil
        local fieldRight = kbAllowed and kbX or layX
        local fieldW = math.max(sp(30), fieldRight - gap - cx)
        drawBox(cx, inputY, fieldW, rowH, sp(5), chatBg, true)
        drawBox(cx, inputY, fieldW, rowH, sp(5), th.accent, false)
        local cf = getChatField(mode)
        drawSingleLineTextField(th, cf, cx + gap + sp(2), inputY + sp(4), math.max(sp(10), fieldW - gap * 2 - sp(2)), 8,
            { placeholder = "Message...", cursor = true, focused = textWindowFocused("chat"), lineH = sp(12) })
        addZone(cx, inputY, fieldW, rowH, function()
            resetCursorBlink()
            setKbOpen(true)
        end)
        drawLayoutButtonGpu(th, "chat", cf.layout, layX, inputY, layW, rowH)
        if kbAllowed then
            control("KB", kbX, inputY, kbW, rowH, function()
                toggleKb()
            end, state.kbOpen)
        end
        control("Send", sendX, inputY, sendW, rowH, axisChat.submit, true)

    elseif id == "video" then
        renderVideoBranch(th, wx, wy, ww, wh, pad, cx, cy, cw, ch, winId, winRect, winIsMaximized)
    elseif type(PixelPlayer) == "table" and PixelPlayer.isApp(id) then
        PixelPlayer.render(th, cx, cy, cw, ch)
    elseif type(Asksis) == "table" and type(Asksis.isApp) == "function" and Asksis.isApp(id) then
        Asksis.render(th, cx, cy, cw, ch)
    elseif Vista.isApp(id) then
        Vista.render(id, th, cx, cy, cw, ch)
    elseif Minions.isApp(id) then
        Minions.render(id, th, cx, cy, cw, ch)
    elseif ExtApps.isApp(id) then
        ExtApps.render(id, th, cx, cy, cw, ch)

    elseif type(Chess) == "table" and type(Chess.isApp) == "function" and Chess.isApp(id) then
        Chess.render(th, cx, cy, cw, ch)

    elseif type(Axion) == "table" and type(Axion.isApp) == "function" and Axion.isApp(id) then
        Axion.render(th, cx, cy, cw, ch)

    elseif axisGames.isApp(id) then
        axisGames.draw(id, th, cx, cy, cw, ch)

    elseif id == "redstone" then
        syncRedstoneGate()
        local gateH = sp(34)
        drawBox(cx, cy, cw, gateH, sp(6), th.card, true)
        drawBox(cx, cy, cw, gateH, sp(6), state.rsGatePass and th.accent or th.line, false)

        drawLabel("COMPARATOR", cx + sp(6), cy + sp(4), th.accent, 8, "bold")
        drawLabel(string.format("%d->%d", state.rsLastIn, state.rsLastOut), cx + sp(88), cy + sp(4), th.muted, 8)

        local inBtnX = cx + sp(6)
        local selY = cy + sp(16)
        local selW = sp(50)
        drawBox(inBtnX, selY, selW, sp(14), sp(3), th.bg, true)
        drawCenteredLabel("IN:" .. state.rsInSide:upper(), inBtnX + selW / 2, selY + sp(2), th.fg, 7)
        addZone(inBtnX, selY, selW, sp(14), function()
            for idx, s in ipairs(rsSides) do
                if s == state.rsInSide then
                    state.rsInSide = rsSides[(idx % #rsSides) + 1]
                    break
                end
            end
            notifyRedstoneSettingsChanged()
            syncRedstoneGate()
        end)

        local outBtnX = inBtnX + selW + sp(8)
        drawBox(outBtnX, selY, selW, sp(14), sp(3), th.bg, true)
        drawCenteredLabel("OUT:" .. state.rsOutSide:upper(), outBtnX + selW / 2, selY + sp(2), th.fg, 7)
        addZone(outBtnX, selY, selW, sp(14), function()
            for idx, s in ipairs(rsSides) do
                if s == state.rsOutSide then
                    state.rsOutSide = rsSides[(idx % #rsSides) + 1]
                    break
                end
            end
            notifyRedstoneSettingsChanged()
            syncRedstoneGate()
        end)

        drawToggle(cx + cw - sp(32), cy + sp(9), state.rsGatePass, th)
        addZone(cx + cw - sp(40), cy + sp(3), sp(38), sp(28), function()
            state.rsGatePass = not state.rsGatePass
            if not state.rsGatePass then
                writeAnalogSide(state.rsOutSide, 0)
            end
            syncRedstoneGate()
        end)

        local gridTop = cy + gateH + sp(5)
        local colW = math.floor((cw - sp(6)) / 2)
        local rowH = math.max(sp(18), math.floor((ch - gateH - sp(13)) / 3))
        for i, side in ipairs(rsSides) do
            local col = (i - 1) % 2
            local row = math.floor((i - 1) / 2)
            local bx = cx + col * (colW + sp(6))
            local by = gridTop + row * (rowH + sp(4))
            local isOn = redstone.getOutput(side)
            drawBox(bx, by, colW, rowH, sp(6), th.card, true)
            drawBox(bx, by, colW, rowH, sp(6), isOn and th.accent or th.line, false)
            drawLabel(side:upper(), bx + sp(6), by + math.floor(rowH / 2) - sp(4), th.fg, 8)
            drawToggle(bx + colW - sp(31), by + math.floor((rowH - sp(15)) / 2), isOn, th)
            addZone(bx, by, colW, rowH, function()
                if side == state.rsOutSide and state.rsGatePass then
                    state.rsGatePass = false
                end
                redstone.setOutput(side, not isOn)
                syncRedstoneGate()
            end)
        end

    elseif id == "music" then
        local spk = getBestSpeaker()
        local curPreset = synthPresets[state.synthIdx]

        drawBox(cx, cy, cw, sp(22), sp(5), th.card, true)
        drawBox(cx, cy, cw, sp(22), sp(5), th.line, false)
        drawLabel(curPreset.name, cx + sp(6), cy + sp(5), th.accent, 9, "bold")

        local prevX = cx + cw - sp(44)
        drawBox(prevX, cy + sp(3), sp(18), sp(16), sp(4), th.bg, true)
        drawCenteredLabel("<", prevX + sp(9), cy + sp(4), th.fg, 8)
        addZone(prevX, cy + sp(3), sp(18), sp(16), function() synthCyclePreset(-1) end)

        drawBox(prevX + sp(21), cy + sp(3), sp(18), sp(16), sp(4), th.bg, true)
        drawCenteredLabel(">", prevX + sp(30), cy + sp(4), th.fg, 8)
        addZone(prevX + sp(21), cy + sp(3), sp(18), sp(16), function() synthCyclePreset(1) end)

        drawLabel((spk and "SPEAKER OK" or "NO SPEAKER") .. " | " .. state.lastNotePlayed, cx, cy + sp(26), th.muted, 8)

        local notes = synthNotes
        local keyW = math.floor((cw - sp(4) * (#notes - 1)) / #notes)
        local keyY = cy + sp(40)
        local keyH = ch - sp(42)
        for i, n in ipairs(notes) do
            local kx = cx + (i - 1) * (keyW + sp(4))
            drawBox(kx, keyY, keyW, keyH, sp(6), th.card, true)
            drawBox(kx, keyY, keyW, keyH, sp(6), th.line, false)
            drawCenteredLabel(n.lbl, kx + keyW / 2, keyY + keyH - sp(18), th.accent, 10, "bold")
            if not isTermBridge then
                drawCenteredLabel(n.key:upper(), kx + keyW / 2, keyY + sp(6), th.muted, 8)
            end
            addZone(kx, keyY, keyW, keyH, function() playSynthNote(i) end)
        end

    elseif id == "monitor" then
        -- Вкладки Monitor: Telemetry / Render / Processes / Peripherals
        local tabIdx = monitorTabIndex()
        local tabGap = sp(3)
        local tabW = math.max(sp(30), math.floor((cw - tabGap * (#MONITOR_TABS - 1)) / #MONITOR_TABS))
        local tabBarY = cy + sp(1)
        for i, tdef in ipairs(MONITOR_TABS) do
            local tx = cx + (i - 1) * (tabW + tabGap)
            local active = (i == tabIdx)
            drawBox(tx, tabBarY, tabW, sp(16), sp(4), active and th.accent or th.card, true)
            drawBox(tx, tabBarY, tabW, sp(16), sp(4), active and th.accent or th.line, false)
            local lbl = clipTextToWidth(monitorTabLabel(tdef, cw < 320), tabW - sp(4), 7)
            drawCenteredLabel(lbl, tx + tabW / 2, tabBarY + sp(4), active and th.bg or th.fg, 7, active and "bold" or nil)
            addZone(tx, tabBarY, tabW, sp(16), function() monitorSetTab(tdef.id) end)
        end
        local mcy = cy + sp(20)
        local mtab = (MONITOR_TABS[tabIdx] and MONITOR_TABS[tabIdx].id) or "telemetry"
        if mtab == "telemetry" then
        local md = collectMonitorData()
        local lav = state.light and {98, 53, 172} or {188, 156, 255}
        drawLabel(Design.t("monitor_title"), cx, mcy, th.accent, 9, "bold")

        -- Карточка 1: реальный диск, аптайм, модули и сеть
        local c1Y = mcy + sp(14)
        local c1H = sp(58)
        drawBox(cx, c1Y, cw, c1H, sp(6), th.card, true)
        drawBox(cx, c1Y, cw, c1H, sp(6), th.line, false)
        local usedTxt = formatStorageAmount(md.usedBytes, md.totalBytes)
        local totalTxt = formatStorageAmount(md.totalBytes, md.totalBytes)
        local diskLine = Design.format("monitor_disk_used", usedTxt, totalTxt)
            .. "  |  " .. Design.t("monitor_up") .. ": " .. formatUptime(md.uptime)
        drawLabel(clipTextToWidth(diskLine, cw - sp(12), 8), cx + sp(6), c1Y + sp(5), th.fg, 8)
        local barX, barY, barW, barH = cx + sp(6), c1Y + sp(19), cw - sp(12), sp(7)
        drawBox(barX, barY, barW, barH, sp(3), th.bg, true)
        drawBox(barX, barY, barW, barH, sp(3), th.line, false)
        local ratio = 0
        if md.totalBytes > 0 then ratio = clamp(md.usedBytes / md.totalBytes, 0, 1) end
        local fillW = math.floor(barW * ratio + 0.5)
        if fillW > 0 then drawBox(barX, barY, math.max(1, fillW), barH, sp(3), th.accent, true) end
        local freeTxt = formatStorageAmount(md.freeBytes, md.totalBytes)
        local line2 = Design.t("monitor_free") .. ": " .. freeTxt
            .. "  |  " .. Design.format("monitor_modules", md.modsLoaded, md.modsTotal)
        drawLabel(clipTextToWidth(line2, cw - sp(12), 7), cx + sp(6), c1Y + sp(32), th.muted, 7)
        local netLine = Design.t("sys_net") .. ": " .. md.netText
            .. "  |  " .. Design.t("sys_lang") .. ": " .. (Design.getLanguage() == "en" and "EN" or "RU")
        local netCol = (md.netLevel == "warn") and th.accent or ((md.netLevel == "none") and th.muted or th.fg)
        drawLabel(clipTextToWidth(netLine, cw - sp(12), 7), cx + sp(6), c1Y + sp(45), netCol, 7)

        -- Карточка 2: модемы и периферия (фиолетово-лавандовый акцент)
        local c2Y = c1Y + c1H + sp(6)
        local c2H = math.max(sp(54), ch - (c2Y - mcy) - sp(1))
        drawBox(cx, c2Y, cw, c2H, sp(6), th.card, true)
        drawBox(cx, c2Y, cw, c2H, sp(6), lav, false)
        drawLabel(Design.t("monitor_modem_title"), cx + sp(6), c2Y + sp(5), lav, 8, "bold")
        local wifiTxt
        if md.wirelessCount > 0 then
            local kind = md.hasEnder and Design.t("monitor_modem_ender") or Design.t("monitor_modem_normal")
            wifiTxt = Design.t("monitor_on") .. " (" .. kind .. ")"
        else
            wifiTxt = Design.t("monitor_off")
        end
        local lineA = Design.t("monitor_id") .. ": " .. tostring(md.computerId)
            .. "  |  " .. Design.t("monitor_wireless") .. ": " .. wifiTxt
            .. "  |  " .. Design.t("monitor_wired") .. ": " .. tostring(md.wiredCount)
        drawLabel(clipTextToWidth(lineA, cw - sp(12), 7), cx + sp(6), c2Y + sp(17), th.fg, 7)
        local distTxt = md.lastDist and string.format("%.1f", md.lastDist) or Design.t("monitor_no_data")
        local lineB = "TX: " .. tostring(md.tx) .. "  |  RX: " .. tostring(md.rx)
            .. "  |  " .. Design.t("monitor_last_dist") .. ": " .. distTxt
        drawLabel(clipTextToWidth(lineB, cw - sp(12), 7), cx + sp(6), c2Y + sp(29), th.fg, 7)
        local groupLine = Design.format("monitor_groups", #md.periphNames, md.speakers, md.displays, md.monitors, md.detectors)
        drawLabel(clipTextToWidth(groupLine, cw - sp(12), 7), cx + sp(6), c2Y + sp(41), th.muted, 7)
        if c2H > sp(49) then
            local chTxt = (#md.channels > 0) and table.concat(md.channels, ", ") or Design.t("monitor_no_data")
            local lineC = Design.format("monitor_channels", chTxt)
            drawLabel(clipTextToWidth(lineC, cw - sp(12), 7), cx + sp(6), c2Y + sp(53), th.muted, 7)
        end
        if c2H > sp(61) then
            local shownNames = {}
            for i, pName in ipairs(md.periphList) do
                if i > 5 then shownNames[#shownNames + 1] = "…" break end
                shownNames[#shownNames + 1] = pName
            end
            local listTxt = (#shownNames > 0) and table.concat(shownNames, ", ") or Design.t("monitor_no_data")
            local lineD = Design.format("monitor_periph_list", listTxt)
            drawLabel(clipTextToWidth(lineD, cw - sp(12), 7), cx + sp(6), c2Y + sp(65), th.muted, 7)
        end

        elseif mtab == "render" then
            local ri = monitorRenderInfo()
            drawLabel(Design.t("mon_tab_render"), cx, mcy, th.accent, 9, "bold")
            local y = mcy + sp(14)
            local cardH = sp(56)
            drawBox(cx, y, cw, cardH, sp(6), th.card, true)
            drawBox(cx, y, cw, cardH, sp(6), th.line, false)
            drawLabel(clipTextToWidth("Backend: " .. tostring(ri.backend), cw - sp(12), 8), cx + sp(6), y + sp(5), th.fg, 8, "bold")
            drawLabel(clipTextToWidth("Display Sleep: " .. tostring(ri.displaySleep) .. "  |  Trigger: " .. tostring(ri.trigger), cw - sp(12), 7), cx + sp(6), y + sp(17),
                ri.renderEnabled and th.muted or th.accent, 7)
            drawLabel(clipTextToWidth("GPU: " .. (ri.gpuAvailable and (ri.gpuEnabled and "available, ON" or "available, OFF") or "No GPU detected")
                .. "  |  Resolution: " .. tostring(W) .. "x" .. tostring(H), cw - sp(12), 7), cx + sp(6), y + sp(28), th.muted, 7)
            drawLabel(clipTextToWidth("Idle timer: " .. (ri.idleSec > 0 and (tostring(ri.idleSec) .. " s") or "Never")
                .. "  |  drawCalls: " .. tostring(ri.drawCalls), cw - sp(12), 7), cx + sp(6), y + sp(39), th.muted, 7)
            local y2 = y + cardH + sp(6)
            local h2 = math.max(sp(30), mcy + (ch - sp(20)) - y2)
            drawBox(cx, y2, cw, h2, sp(6), th.card, true)
            drawBox(cx, y2, cw, h2, sp(6), th.accent, false)
            drawLabel(clipTextToWidth(tostring(ri.playerInfo), cw - sp(12), 8), cx + sp(6), y2 + sp(6), th.fg, 8)
            if h2 > sp(28) then
                drawLabel(clipTextToWidth("Audio: " .. (type(state.audioApp) == "table" and tostring(state.audioApp.status or "stopped") or "stopped")
                    .. "  |  renderEnabled=" .. tostring(ri.renderEnabled), cw - sp(12), 7), cx + sp(6), y2 + sp(19), th.muted, 7)
            end
        elseif mtab == "processes" then
            local procs = monitorGetProcesses()
            state.monitorProcSel = clamp(math.floor(tonumber(state.monitorProcSel) or 1), 1, math.max(1, #procs))
            drawLabel(Design.t("mon_tab_processes"), cx, mcy, th.accent, 9, "bold")
            local rowH = sp(20)
            local listY = mcy + sp(14)
            local maxRows = math.max(1, math.floor((ch - sp(36)) / rowH))
            local sel = state.monitorProcSel
            local scroll = clamp(sel - 1, 0, math.max(0, #procs - maxRows))
            for slot = 1, math.min(maxRows, #procs - scroll) do
                local idx = scroll + slot
                local pr = procs[idx]
                local ry = listY + (slot - 1) * rowH
                local isSel = (idx == sel)
                drawBox(cx, ry, cw, rowH - sp(3), sp(3), isSel and th.card or th.bg, true)
                drawBox(cx, ry, cw, rowH - sp(3), sp(3), isSel and th.accent or th.line, false)
                drawLabel(clipTextToWidth("● " .. tostring(pr.label), cw - sp(84), 7), cx + sp(5), ry + sp(4),
                    pr.status == "active" and th.fg or th.muted, 7, isSel and "bold" or nil)
                drawLabel(pr.status == "active" and "active" or "background", cx + cw - sp(72), ry + sp(4),
                    pr.status == "active" and th.accent or th.muted, 7)
                local kw, kh = sp(42), sp(15)
                local kx, ky = cx + cw - kw - sp(4), ry + sp(1)
                drawBox(kx, ky, kw, kh, sp(3), th.card, true)
                drawBox(kx, ky, kw, kh, sp(3), th.line, false)
                drawCenteredLabel(Design.t("mon_kill"), kx + kw / 2, ky + sp(3), th.accent, 6, "bold")
                local pIdx = idx
                addZone(cx, ry, cw - kw - sp(6), rowH - sp(3), function() state.monitorProcSel = pIdx end)
                local closeFn = pr.close
                addZone(kx, ky, kw, kh, function()
                    if type(closeFn) == "function" then closeFn() end
                end)
            end
        elseif mtab == "periph" then
            local pi = monitorPeriphInfo()
            drawLabel(Design.t("mon_tab_periph"), cx, mcy, th.accent, 9, "bold")
            local y = mcy + sp(14)
            local lines = {
                string.format("GPU: %d  |  Monitors: %d  |  Displays: %d", pi.gpu, pi.monitors, pi.displays),
                string.format("Speakers: %d  |  Printers: %d  |  Modems: %d (WiFi %d / Wired %d)", pi.speakers, pi.printers, pi.modems, pi.wireless, pi.wired),
                string.format("Player Detectors: %d  |  Total peripherals: %d", pi.detectors, pi.total),
            }
            drawBox(cx, y, cw, sp(54), sp(6), th.card, true)
            drawBox(cx, y, cw, sp(54), sp(6), th.line, false)
            for i, ln in ipairs(lines) do
                drawLabel(clipTextToWidth(ln, cw - sp(12), 7), cx + sp(6), y + sp(5) + (i - 1) * sp(13), i == 1 and th.fg or th.muted, 7)
            end
            local ly = y + sp(62)
            local rowH = sp(15)
            local maxRows = math.max(1, math.floor((mcy + (ch - sp(20)) - ly) / rowH))
            for i = 1, math.min(maxRows, #pi.list) do
                drawLabel(clipTextToWidth(tostring(pi.list[i]), cw - sp(12), 7), cx + sp(6), ly + (i - 1) * rowH, th.muted, 7)
            end
        else
        local md = collectMonitorData()
        local lav = state.light and {98, 53, 172} or {188, 156, 255}
        drawLabel(Design.t("monitor_title"), cx, mcy, th.accent, 9, "bold")

        -- Карточка 1: реальный диск, аптайм, модули и сеть
        local c1Y = mcy + sp(14)
        local c1H = sp(58)
        drawBox(cx, c1Y, cw, c1H, sp(6), th.card, true)
        drawBox(cx, c1Y, cw, c1H, sp(6), th.line, false)
        local usedTxt = formatStorageAmount(md.usedBytes, md.totalBytes)
        local totalTxt = formatStorageAmount(md.totalBytes, md.totalBytes)
        local diskLine = Design.format("monitor_disk_used", usedTxt, totalTxt)
            .. "  |  " .. Design.t("monitor_up") .. ": " .. formatUptime(md.uptime)
        drawLabel(clipTextToWidth(diskLine, cw - sp(12), 8), cx + sp(6), c1Y + sp(5), th.fg, 8)
        local barX, barY, barW, barH = cx + sp(6), c1Y + sp(19), cw - sp(12), sp(7)
        drawBox(barX, barY, barW, barH, sp(3), th.bg, true)
        drawBox(barX, barY, barW, barH, sp(3), th.line, false)
        local ratio = 0
        if md.totalBytes > 0 then ratio = clamp(md.usedBytes / md.totalBytes, 0, 1) end
        local fillW = math.floor(barW * ratio + 0.5)
        if fillW > 0 then drawBox(barX, barY, math.max(1, fillW), barH, sp(3), th.accent, true) end
        local freeTxt = formatStorageAmount(md.freeBytes, md.totalBytes)
        local line2 = Design.t("monitor_free") .. ": " .. freeTxt
            .. "  |  " .. Design.format("monitor_modules", md.modsLoaded, md.modsTotal)
        drawLabel(clipTextToWidth(line2, cw - sp(12), 7), cx + sp(6), c1Y + sp(32), th.muted, 7)
        local netLine = Design.t("sys_net") .. ": " .. md.netText
            .. "  |  " .. Design.t("sys_lang") .. ": " .. (Design.getLanguage() == "en" and "EN" or "RU")
        local netCol = (md.netLevel == "warn") and th.accent or ((md.netLevel == "none") and th.muted or th.fg)
        drawLabel(clipTextToWidth(netLine, cw - sp(12), 7), cx + sp(6), c1Y + sp(45), netCol, 7)

        -- Карточка 2: модемы и периферия (фиолетово-лавандовый акцент)
        local c2Y = c1Y + c1H + sp(6)
        local c2H = math.max(sp(54), ch - (c2Y - mcy) - sp(1))
        drawBox(cx, c2Y, cw, c2H, sp(6), th.card, true)
        drawBox(cx, c2Y, cw, c2H, sp(6), lav, false)
        drawLabel(Design.t("monitor_modem_title"), cx + sp(6), c2Y + sp(5), lav, 8, "bold")
        local wifiTxt
        if md.wirelessCount > 0 then
            local kind = md.hasEnder and Design.t("monitor_modem_ender") or Design.t("monitor_modem_normal")
            wifiTxt = Design.t("monitor_on") .. " (" .. kind .. ")"
        else
            wifiTxt = Design.t("monitor_off")
        end
        local lineA = Design.t("monitor_id") .. ": " .. tostring(md.computerId)
            .. "  |  " .. Design.t("monitor_wireless") .. ": " .. wifiTxt
            .. "  |  " .. Design.t("monitor_wired") .. ": " .. tostring(md.wiredCount)
        drawLabel(clipTextToWidth(lineA, cw - sp(12), 7), cx + sp(6), c2Y + sp(17), th.fg, 7)
        local distTxt = md.lastDist and string.format("%.1f", md.lastDist) or Design.t("monitor_no_data")
        local lineB = "TX: " .. tostring(md.tx) .. "  |  RX: " .. tostring(md.rx)
            .. "  |  " .. Design.t("monitor_last_dist") .. ": " .. distTxt
        drawLabel(clipTextToWidth(lineB, cw - sp(12), 7), cx + sp(6), c2Y + sp(29), th.fg, 7)
        local groupLine = Design.format("monitor_groups", #md.periphNames, md.speakers, md.displays, md.monitors, md.detectors)
        drawLabel(clipTextToWidth(groupLine, cw - sp(12), 7), cx + sp(6), c2Y + sp(41), th.muted, 7)
        if c2H > sp(49) then
            local chTxt = (#md.channels > 0) and table.concat(md.channels, ", ") or Design.t("monitor_no_data")
            local lineC = Design.format("monitor_channels", chTxt)
            drawLabel(clipTextToWidth(lineC, cw - sp(12), 7), cx + sp(6), c2Y + sp(53), th.muted, 7)
        end
        if c2H > sp(61) then
            local shownNames = {}
            for i, pName in ipairs(md.periphList) do
                if i > 5 then shownNames[#shownNames + 1] = "…" break end
                shownNames[#shownNames + 1] = pName
            end
            local listTxt = (#shownNames > 0) and table.concat(shownNames, ", ") or Design.t("monitor_no_data")
            local lineD = Design.format("monitor_periph_list", listTxt)
            drawLabel(clipTextToWidth(lineD, cw - sp(12), 7), cx + sp(6), c2Y + sp(65), th.muted, 7)
        end

        end
    elseif id == "settings" then
        renderSettingsBranch(th, wx, wy, ww, wh, pad, cx, cy, cw, ch, winId, winRect, winIsMaximized)

    end
end

-- (global) local buildLauncherItems, activateLauncherItem
-- (global) local listImageFiles

-- Экранная клавиатура (RU / EN) для ввода по клику на мониторе и покете
function renderVirtualKeyboard(th, kbY, kbH)
    drawBox(sp(4), kbY, W - sp(8), kbH, sp(8), th.panel, true)
    drawBox(sp(4), kbY, W - sp(8), kbH, sp(8), th.accent, false)

    local layout = kbCurrent()
    local rows = layout.rows
    local pad = sp(4)
    local gap = isTermBridge and 1 or sp(2)
    local totalRows = 5
    local keyH = math.max(isTermBridge and 9 or sp(14), math.floor((kbH - pad * 2 - gap * (totalRows - 1)) / totalRows))

    for rIdx, rKeys in ipairs(rows) do
        local y = kbY + pad + (rIdx - 1) * (keyH + gap)
        local count = #rKeys
        local keyW = math.floor((W - sp(8) - pad * 2 - gap * (count - 1)) / count)
        for cIdx, k in ipairs(rKeys) do
            local x = sp(4) + pad + (cIdx - 1) * (keyW + gap)
            local dispLbl = k
            if k == "SHIFT" then
                dispLbl = state.kbShift and "AA" or "aa"
            elseif k == "BS" then
                dispLbl = "<-"
            elseif state.kbShift then
                dispLbl = KeyLayouts.upper(layout, k)
            end
            local isSpec = (k == "SHIFT" or k == "BS")
            drawBox(x, y, keyW, keyH, sp(3), isSpec and th.bg or th.card, true)
            drawBox(x, y, keyW, keyH, sp(3), (k == "SHIFT" and state.kbShift) and th.accent or th.line, false)
            drawCenteredLabel(dispLbl, x + keyW / 2, y + math.max(0, math.floor((keyH - sp(8)) / 2)),
                isSpec and th.accent or th.fg, 8)

            addZone(x, y, keyW, keyH, function()
                if k == "SHIFT" then
                    state.kbShift = not state.kbShift
                elseif k == "BS" then
                    backspaceActive()
                else
                    typeTextIntoActive(dispLbl)
                    if state.kbShift then state.kbShift = false end
                end
            end)
        end
    end

    -- Нижний ряд: [язык] [,] [ПРОБЕЛ] [.] [OK] [X]; язык листает только включённые раскладки
    local y5 = kbY + pad + 4 * (keyH + gap)
    local innerW = W - sp(8) - pad * 2
    local langW = math.floor(innerW * 0.16)
    local commaW = math.floor(innerW * 0.10)
    local dotW = math.floor(innerW * 0.10)
    local okW = math.floor(innerW * 0.18)
    local closeW = math.floor(innerW * 0.10)
    local spaceW = innerW - langW - commaW - dotW - okW - closeW - gap * 5

    local xCur = sp(4) + pad
    local bottomBtns = {
        { lbl = layout.code, w = langW, accent = true, fn = function() kbCycle(1) end },
        { lbl = ",",          w = commaW, fn = function() typeTextIntoActive(",") end },
        { lbl = "SPACE",      w = spaceW, fn = function() typeTextIntoActive(" ") end },
        { lbl = ".",          w = dotW,   fn = function() typeTextIntoActive(".") end },
        { lbl = "OK",         w = okW,    accent = true, fn = function()
            if state.startOpen then
                local items, folder = buildLauncherItems()
                if #items > 0 then
                    activateLauncherItem(items[clamp(state.launcherSel or 1, 1, #items)], folder)
                end
            elseif state.activeWin == "chat" then axisChat.submit()
            elseif state.activeWin == "terminal" then
                local cmd = state.consoleInput
                state.consoleInput = ""
                runConsoleCommand(cmd)
            elseif state.activeWin == "notes" then
                local f = getNotesField()
                TextInput.insertNewline(f)
                state.noteText = f.text
            elseif state.activeWin == "photocraft" and state.pcInput then
                pc.confirm()
            elseif state.activeWin and Vista.isApp(state.activeWin) then
                Vista.submit()
            elseif state.activeWin and Minions.isApp(state.activeWin) then
                Minions.submit()
            elseif state.activeWin and ExtApps.isApp(state.activeWin) then
                ExtApps.submit(state.activeWin)
            elseif state.activeWin and Store and Store.isUserApp and Store.isUserApp(state.activeWin) then
                if Store.postEvent then Store.postEvent(state.activeWin, "key", keys.enter) end
            end
        end },
        { lbl = "X",          w = closeW, fn = function() state.kbOpen = false end },
    }

    for _, b in ipairs(bottomBtns) do
        drawBox(xCur, y5, b.w, keyH, sp(3), b.accent and th.accent or th.card, true)
        drawCenteredLabel(b.lbl, xCur + b.w / 2, y5 + math.max(0, math.floor((keyH - sp(8)) / 2)),
            b.accent and th.bg or th.fg, 8, b.accent and "bold" or nil)
        addZone(xCur, y5, b.w, keyH, b.fn)
        xCur = xCur + b.w + gap
    end
end

pcall(tickBootSpinner)
-- 8. Главный рендер рабочего стола Axis 1
function renderHelpOverlay(th)
    local lines = {
        { "F1",          Design.t("help_f1") },
        { "F3",          Design.t("help_f3") },
        { "F4",          Design.t("help_f4") },
        { "Esc",         Design.t("help_esc") },
        { "Tab",         Design.t("help_tab") },
        { "Ctrl+Space",  isTermBridge and Design.t("help_kb_term") or Design.t("help_kb") },
        { "Ctrl+L",      Design.t("help_ctrl_l") },
        { "Ctrl+1..4",   Design.t("help_tabs") },
        { "Arrows",      Design.t("help_arrows") },
        { "Enter",       Design.t("help_enter") },
        { "Delete",      Design.t("help_delete") },
        { "F2",          Design.t("help_max") },
    }
    local pw = math.min(W - sp(20), sp(286))
    local lineH = isTermBridge and 9 or sp(15)
    local ph = math.min(H - sp(20), sp(40) + #lines * lineH)
    local px = math.floor((W - pw) / 2)
    local py = math.floor((H - ph) / 2)
    drawBox(px, py, pw, ph, sp(12), th.panel, true)
    drawBox(px, py, pw, ph, sp(12), th.accent, false)
    drawCenteredLabel(Design.t("help_title"), W / 2, py + sp(8), th.fg, 11, "bold")
    for i, item in ipairs(lines) do
        local y = py + sp(24) + (i - 1) * lineH
        drawLabel(item[1], px + sp(12), y, th.accent, 8, "bold")
        drawLabel(item[2], px + sp(12) + sp(64), y, th.fg, 8)
    end
    drawCenteredLabel(Design.t("help_close"), W / 2, py + ph - sp(15), th.muted, 7)
    addZone(0, 0, W, H, function() state.helpOpen = false end)
end

-- 8.0 Обработка физической клавиатуры (Windows/Linux/Mac + CraftOS терминал)
keyDigits = Tactility.buildKeyDigits(keys)

settingsTabs = { "appearance", "desktop", "apps", "keyboard", "about", "language" }

-- Переключение языка интерфейса EN/RU: сразу обновляет все окна и сохраняется
-- в axis/config.json + axis/locale.json. Раскладки экранной клавиатуры (Keyboard)
-- при этом не меняются — они настраиваются отдельно.
function applyUiLanguage(lang)
    if lang ~= "en" and lang ~= "ru" then return false end
    pcall(Design.saveLanguage, lang)
    state.lang = Design.getLanguage()
    saveUiConfig()
    return true
end

function cycleSettingsTab(dir)
    local idx = 1
    for i, id in ipairs(settingsTabs) do
        if id == state.settingsTab then idx = i break end
    end
    idx = ((idx - 1 + dir) % #settingsTabs) + 1
    state.settingsTab = settingsTabs[idx]
    state.settingsScroll = 0
    state.appsConfirm = nil
    state.settingsColorField = nil
    state.settingsColorReplace = false
    state.settingsError = ""
    if state.settingsTab == "apps" then state.appsRefresh = true end
end

function moveFileSel(delta)
    local items = state.fileItems or {}
    if #items == 0 then
        state.fileSel = 0
        state.selectedFile = nil
        return false
    end
    state.fileSel = clamp((state.fileSel or 1) + delta, 1, #items)
    state.selectedFile = items[state.fileSel].full
    return true
end

function fileUpDir()
    if state.folderPath == "" then return false end
    local parent = fs.getDir(state.folderPath)
    state.folderPath = (parent == "." or parent == "/") and "" or parent
    state.selectedFile = nil
    state.fileSel = 1
    return true
end

function activateSelectedFile()
    local items = state.fileItems or {}
    local idx = state.fileSel or 0
    local item = items[idx]
    if not item then return false end
    if item.isDir then
        state.folderPath = item.full
        state.selectedFile = nil
        state.fileSel = 1
        return true
    end
    local low = tostring(item.name):lower()
    if isVideoEntryName(item.name) then
        MediaPlayer.openPath(item.full, item.name)
    elseif low:match("%.pcimg$") then
        pc.load(item.full)
        openApp("photocraft")
    elseif low:match("%.png$") or low:match("%.jpe?g$") or low:match("%.bmp$") then
        state.wallpaperImage = item.full
        invalidateWallpaperCache()
        saveUiConfig()
        state.filesStatus = Design.format("bg_file", item.name)
    elseif low:match("%.txt$") or low:match("%.md$") or low:match("%.nfp$") or low:match("%.json$")
        or low:match("%.lua$") or low:match("%.cfg$") or low:match("%.log$")
        or low:match("%.csv$") or low:match("%.ini$") or low:match("%.pgn$") then
        local okR, fh = pcall(fs.open, item.full, "r")
        if okR and fh then
            local txt = fh.readAll() or ""
            fh.close()
            state.noteText = txt
            openApp("notes")
        end
    end
    return true
end

function handleKey(k, held)
    if k == nil then return false end
    if state.suppressSpaceChar and k ~= keys.space then state.suppressSpaceChar = false end
    if state.suppressVChar then
        local ctrlNow = (state.ctrlDown == true) or (state.mods and state.mods.ctrl == true)
        if k ~= keys.v or not ctrlNow then state.suppressVChar = false end
    end

    -- Minions: левый Shift в ручном режиме дрона — команда "down"
    if not held and k == keys.leftShift and state.activeWin and Minions.isApp(state.activeWin) then
        if Minions.key(state.activeWin, k, held) then return true end
    end

    -- Модификаторы (ctrlDown / shiftDown для разделения Ctrl+V и Ctrl+Shift+V)
    if k == keys.leftShift or k == keys.rightShift then
        if k == keys.leftShift then state.shiftLeftDown = true else state.shiftRightDown = true end
        state.shiftDown = true
        state.mods.shift = true
        if checkLayoutCombo() then return true end
        return false
    elseif k == keys.leftCtrl or k == keys.rightCtrl then
        if k == keys.leftCtrl then state.ctrlLeftDown = true else state.ctrlRightDown = true end
        state.ctrlDown = true
        state.mods.ctrl = true
        return false
    elseif k == keys.leftAlt or k == keys.rightAlt then
        state.mods.alt = true
        if checkLayoutCombo() then return true end
        return false
    end

    -- Разделение вставки: Ctrl+V — внутренний буфер Axis OS, Ctrl+Shift+V — системный paste.
    -- Обрабатывается до оверлеев (RunWin/лаунчер/поля), чтобы работать во всех полях ввода.
    if not (state.mods and state.mods.alt) and k == keys.v and axisHandlePasteKey(k, held) then return true end

    if state.runOpen then
        if type(RunWin) == "table" and RunWin.handleKey and RunWin.handleKey(k, held) then return true end
        return true
    end
    if state.layoutMenu then
        if k == keys.escape then
            state.layoutMenu = nil; return true
        elseif k == keys.enter or k == keys.numPadEnter then
            if not held then
                local wid = state.layoutMenu.id or state.activeWin
                local opts = { "left", "right", "tl", "tr", "bl", "br", "full" }
                local idx = clamp(math.floor(tonumber(state.layoutMenuSel) or 1), 1, #opts)
                snapWindowToZone(wid, opts[idx])
                state.layoutMenu = nil
            end
            return true
        elseif k == keys.left or k == keys.right then
            local n = 7
            state.layoutMenuSel = ((clamp(math.floor(tonumber(state.layoutMenuSel) or 1), 1, n) - 1 + (k == keys.left and -1 or 1)) % n) + 1
            return true
        end
        return true
    end
    if state.helpOpen then
        state.helpOpen = false
        return true
    end

    -- Диалог Консоли «Сохранить как приложение?»
    if state.scriptPrompt then
        if k == keys.enter or k == keys.numPadEnter or k == keys.y then
            if not held then resolveScriptPrompt(true) end
        elseif k == keys.escape or k == keys.n then
            if not held then resolveScriptPrompt(false) end
        end
        return true
    end

    -- Контекстное меню и выбор обоев закрываются первыми
    if state.context then
        state.context = nil
        return true
    end
    if state.imagePickerOpen then
        local files = listImageFiles()
        local total = math.max(1, #files + 1)
        state.imagePickerSel = clamp(state.imagePickerSel or 1, 1, total)
        if k == keys.escape then
            state.imagePickerOpen = false
        elseif k == keys.up then
            state.imagePickerSel = clamp(state.imagePickerSel - 1, 1, total)
        elseif k == keys.down then
            state.imagePickerSel = clamp(state.imagePickerSel + 1, 1, total)
        elseif k == keys.pageUp then
            state.imagePickerSel = clamp(state.imagePickerSel - 5, 1, total)
        elseif k == keys.pageDown then
            state.imagePickerSel = clamp(state.imagePickerSel + 5, 1, total)
        elseif k == keys.enter or k == keys.numPadEnter then
            local idx = state.imagePickerSel
            if idx <= 1 then
                state.wallpaperImage = nil
            else
                local f = files[idx - 1]
                state.wallpaperImage = f and f.path or nil
            end
            invalidateWallpaperCache()
            state.imagePickerOpen = false
            saveUiConfig()
        end
        return true
    end

    -- Закрытие popup громкости клавишей Esc
    if state.volumeOpen then
        state.volumeOpen = false
        if state.volumeDrag then
            state.volumeDrag = nil
            saveUiConfig()
        end
        return true
    end

    local ctrl = state.mods.ctrl
    local alt = state.mods.alt

    -- Текстовый ввод: Ctrl+A/C/X и Shift+Space (EN/RU) в Notes / Chat / Console
    if not alt and textInputHotkey(k, held) then return true end

    -- Глобальные горячие клавиши (повторы удержания игнорируются)
    if k == keys.f1 then
        if not held then state.helpOpen = true end
        return true
    end
    if k == keys.f3 then
        if not held then
            if state.video.fullscreen then
                state.video.fullscreen = false
                state.startOpen = false
            else
                state.startOpen = not state.startOpen
            end
            state.launcherSearch = ""
            state.launcherFolder = nil
            state.launcherFolderMode = nil
            resetLauncherScroll()
            state.launcherSel = 0
            state.context = nil
            state.imagePickerOpen = false
        end
        return true
    end
    if k == keys.f4 then
        if not held then
            state.startOpen = false
            openApp("settings")
        end
        return true
    end
    if state.activeWin and type(Asksis) == "table" and Asksis.isApp(state.activeWin) and not state.startOpen and type(Asksis.key) == "function" then
        if Asksis.key(k, held) then return true end
    end
    if state.activeWin and type(Axion) == "table" and type(Axion.isApp) == "function" and Axion.isApp(state.activeWin) and not state.startOpen and type(Axion.key) == "function" then
        if Axion.key(k, held) then return true end
    end
    if ctrl and not alt and k == keys.r then
        if not held then if type(RunWin) == "table" and RunWin.open then RunWin.open() end end
        return true
    end
    if ctrl and k == keys.space then
        if not held then
            local textApp = (state.activeWin == "chat" or state.activeWin == "notes" or state.activeWin == "terminal") and not state.startOpen
            if canUseScreenKeyboard() and textApp then
                toggleKb()
            elseif type(RunWin) == "table" and RunWin.open then
                RunWin.open()
            end
        end
        return true
    end
    if ctrl and k == keys.l then
        -- Чат не очищается (история радио сохраняется); чистим только консоль
        if not held and state.activeWin == "terminal" then
            state.consoleLog = {}
        end
        return true
    end
    if ctrl then
        local digit = keyDigits[k]
        if not held and digit and digit >= 1 and digit <= 4 and state.activeWin == "chat" and not state.startOpen then
            axisChat.select(digit)
            return true
        end
        return true
    end
    if alt then return true end

    if k == keys.f2 then
        if held then return true end
        if state.activeWin == "system" and not state.video.fullscreen then
            local sel = state.fileSel > 0 and state.fileItems and state.fileItems[state.fileSel] or nil
            if sel and not sel.isDir then
                local low = tostring(sel.name):lower()
                if low:match("%.png$") or low:match("%.jpe?g$") or low:match("%.bmp$") then
                    state.wallpaperImage = sel.full
                    invalidateWallpaperCache()
                    saveUiConfig()
                    state.filesStatus = Design.format("bg_file", sel.name)
                    return true
                end
            end
        end
        if state.activeWin and not isPocket and not state.startOpen then
            state.winMaximized = not state.winMaximized
            state.maximizedRestore = state.winMaximized and state.activeWin or nil
            state.drag = nil
            return true
        end
        return true
    end

    -- Меню «Пуск» / лаунчер (папки, мини-иконки, поиск)
    if state.startOpen then
        local items, folder = buildLauncherItems()
        local count = #items
        if k == keys.escape then
            if state.launcherFolder then
                state.launcherFolder = nil
                state.launcherFolderMode = nil
                state.launcherRowOffset = 0
                state.launcherSel = 1
            else
                state.startOpen = false
                resetLauncherScroll()
                state.launcherSel = 0
            end
            return true
        elseif k == keys.left then
            if count > 0 then state.launcherSel = clamp((state.launcherSel or 1) - 1, 1, count) end
            return true
        elseif k == keys.right then
            if count > 0 then state.launcherSel = clamp((state.launcherSel or 1) + 1, 1, count) end
            return true
        elseif k == keys.up then
            if count > 0 then state.launcherSel = clamp((state.launcherSel or 1) - 3, 1, count) end
            return true
        elseif k == keys.down then
            if count > 0 then state.launcherSel = clamp((state.launcherSel or 1) + 3, 1, count) end
            return true
        elseif k == keys.pageUp then
            launcherSetOffset((state.launcherRowOffset or 0) - 1, count, true)
            return true
        elseif k == keys.pageDown then
            launcherSetOffset((state.launcherRowOffset or 0) + 1, count, true)
            return true
        elseif k == keys.enter or k == keys.numPadEnter then
            if not held and count > 0 then
                local item = items[clamp(state.launcherSel or 1, 1, count)]
                activateLauncherItem(item, folder)
            end
            return true
        elseif k == keys.backspace then
            if (state.launcherSearch or "") == "" and state.launcherFolder then
                state.launcherFolder = nil
                state.launcherFolderMode = nil
                state.launcherRowOffset = 0
                state.launcherSel = 1
            else
                backspaceActive()
            end
            return true
        end
        return false
    end

    -- Навигация/редактирование в активном текстовом поле (Notes / Chat / Console)
    if handleTextInputKey(k, held) then return true end

    -- Закрытие окна / отмена активного режима
    if k == keys.escape then
        if held then return true end
        if state.layoutMenu then state.layoutMenu = nil; return true end
        if state.moveArm then state.moveArm = nil; state.snapPreview = nil; state.drag = nil; return true end
        if state.activeWin and Vista.isApp(state.activeWin) and Vista.isEditing() then
            Vista.cancelEdit()
            return true
        end
        if state.activeWin and Minions.isApp(state.activeWin) and Minions.hasModal() then
            Minions.cancelModal()
            return true
        end
        if state.video.fullscreen and state.activeWin == "video" then
            state.video.fullscreen = false
            return true
        end
        if state.activeWin == "settings" and state.accentPickerOpen then
            state.accentPickerOpen = false
            return true
        end
        if state.activeWin == "settings" and state.settingsColorField then
            state.settingsColorField = nil
            state.settingsError = ""
            return true
        end
        if state.activeWin == "system" and (state.fileSearch or "") ~= "" then
            state.fileSearch = ""
            state.fileSel = 1
            return true
        end
        if state.kbOpen then
            state.kbOpen = false
            return true
        end
        if state.activeWin == "photocraft" then
            if state.pcInput or state.pcAnchor or state.pcPickerOpen then
                pc.key(k)
                return true
            elseif state.pcLayersOpen then
                state.pcLayersOpen = false
                return true
            end
        end
        if state.activeWin == "settings" and state.appsConfirm then
            state.appsConfirm = nil
            return true
        end
        if state.activeWin then
            if state.activeWin == "video" then state.video.fullscreen = false end
            closeApp(state.activeWin)
            state.drag = nil
            state.kbOpen = false
            return true
        end
        return false
    end

    -- PhotoCraft: собственные горячие клавиши
    if state.activeWin == "photocraft" and pc.key(k) then
        return true
    end

    if state.activeWin then
        local winId = state.activeWin

        -- Переключение окон по Tab
        if k == keys.tab and not held and #state.openWins > 1 then
            local idx = 1
            for i, id in ipairs(state.openWins) do
                if id == winId then idx = i break end
            end
            local nextId = state.openWins[(idx % #state.openWins) + 1]
            state.activeWin = nextId
            if (nextId == "notes" or nextId == "terminal" or nextId == "chat") and type(resetCursorBlink) == "function" then
                resetCursorBlink()
            end
            state.winMaximized = isPocket
            state.maximizedRestore = nil
            state.drag = nil
            if nextId ~= "video" then state.video.fullscreen = false end
            return true
        end

        if winId == "store" then
            if Store and Store.key and Store.key(winId, k, held) then return true end
        elseif Store and Store.isUserApp and Store.isUserApp(winId) then
            -- Пользовательское приложение получает клавиши как события (Esc/глобальные обработаны выше)
            if Store.postEvent then Store.postEvent(winId, "key", k) end
            return true
        elseif winId == "system" then
            local fp = tostring(state.folderPath or "")
            local trashMode = (state.fileCategory == "trash") or fp == ".trash" or fp:sub(1, 7) == ".trash/"
            if k == keys.up then return moveFileSel(-1)
            elseif k == keys.down then return moveFileSel(1)
            elseif k == keys.pageUp then return moveFileSel(-5)
            elseif k == keys.pageDown then return moveFileSel(5)
            elseif k == keys.enter or k == keys.numPadEnter then
                if not held then
                    if trashMode then
                        if state.selectedFile then
                            local target = uniqueFilePath(fs.getName(state.selectedFile))
                            if fs.move(state.selectedFile, target) then
                                state.filesStatus = Design.t("file_restored_ok")
                                state.selectedFile = nil
                                state.fileSel = 1
                            end
                            return true
                        end
                        return false
                    end
                    return activateSelectedFile()
                end
                return true
            elseif k == keys.delete then
                if not held and state.selectedFile then
                    if trashMode then
                        deletePath(state.selectedFile)
                    else
                        if not moveToTrash(state.selectedFile) then
                            state.filesStatus = Design.t("file_move_failed")
                        end
                    end
                    state.selectedFile = nil
                    state.fileSel = 1
                    return true
                end
            elseif k == keys.backspace then
                if (state.fileSearch or "") ~= "" then
                    state.fileSearch = ""
                    state.fileSel = 1
                    return true
                end
                return fileUpDir()
            end

        elseif winId == "calculator" then
            if k == keys.enter or k == keys.numPadEnter then
                calcPress("=")
                return true
            elseif k == keys.backspace then
                calcPress("<")
                return true
            end

        elseif winId == "terminal" then
            if k == keys.enter or k == keys.numPadEnter then
                if not held then
                    local toRun = state.consoleInput
                    state.consoleInput = ""
                    runConsoleCommand(toRun)
                    resetCursorBlink()
                end
                return true
            elseif k == keys.up and #state.consoleHistory > 0 then
                state.consoleHistIdx = math.max(1, state.consoleHistIdx - 1)
                state.consoleInput = state.consoleHistory[state.consoleHistIdx] or ""
                resetCursorBlink()
                return true
            elseif k == keys.down and #state.consoleHistory > 0 then
                state.consoleHistIdx = math.min(#state.consoleHistory + 1, state.consoleHistIdx + 1)
                state.consoleInput = state.consoleHistory[state.consoleHistIdx] or ""
                resetCursorBlink()
                return true
            end

        elseif winId == "chat" then
            if k == keys.enter or k == keys.numPadEnter then
                if not held then
                    axisChat.submit()
                    resetCursorBlink()
                end
                return true
            elseif k == keys.up then
                axisChat.scroll(2)
                resetCursorBlink()
                return true
            elseif k == keys.down then
                axisChat.scroll(-2)
                resetCursorBlink()
                return true
            elseif k == keys.pageUp then
                axisChat.scroll(8)
                resetCursorBlink()
                return true
            elseif k == keys.pageDown then
                axisChat.scroll(-8)
                resetCursorBlink()
                return true
            end

        elseif winId == "notes" then
            if k == keys.enter or k == keys.numPadEnter then
                if not held then
                    local f = getNotesField()
                    TextInput.insertNewline(f)
                    state.noteText = f.text
                    resetCursorBlink()
                    return true
                end
                return false
            end
            if k == keys.backspace then
                return backspaceActive()
            end

        elseif winId == "timer" then
            if k == keys.space or k == keys.enter or k == keys.numPadEnter then
                if not held then timerToggle() end
                return true
            elseif k == keys.r then
                if not held then timerReset() end
                return true
            end

        elseif winId == "audio" then
            if k == keys.space then
                if not held then AudioApp.toggle() end
                return true
            elseif k == keys.s then
                if not held then AudioApp.stop() end
                return true
            elseif k == keys.left or k == keys.leftBracket then
                if not held then AudioApp.selectRelative(-1) end
                return true
            elseif k == keys.right or k == keys.rightBracket then
                if not held then AudioApp.selectRelative(1) end
                return true
            elseif k == keys.l then
                if not held then AudioApp.toggleLoop() end
                return true
            elseif k == keys.minus then
                if not held then AudioApp.adjustVolume(-10) end
                return true
            elseif k == keys.equals then
                if not held then AudioApp.adjustVolume(10) end
                return true
            end

        elseif winId == "monitor" then
            if k == keys.left then
                if not held then monitorCycleTab(-1) end
                return true
            elseif k == keys.right then
                if not held then monitorCycleTab(1) end
                return true
            elseif k == keys.up or k == keys.down then
                if not held and monitorTabIndex() == 3 then
                    local procs = monitorGetProcesses()
                    state.monitorProcSel = clamp((tonumber(state.monitorProcSel) or 1) + (k == keys.up and -1 or 1), 1, math.max(1, #procs))
                end
                return true
            elseif k == keys.delete or k == keys.backspace then
                if not held and monitorTabIndex() == 3 then
                    local procs = monitorGetProcesses()
                    local pr = procs[clamp(tonumber(state.monitorProcSel) or 1, 1, math.max(1, #procs))]
                    if pr and type(pr.close) == "function" then pcall(pr.close) end
                end
                return true
            end

        elseif winId == "music" then
            for i, n in ipairs(synthNotes) do
                if k == keys[n.key] then
                    if not held then playSynthNote(i) end
                    return true
                end
            end
            if k == keys.left then synthCyclePreset(-1) return true
            elseif k == keys.right then synthCyclePreset(1) return true
            end

        elseif winId == "redstone" then
            if k == keys.space then
                if not held then
                    state.rsGatePass = not state.rsGatePass
                    if not state.rsGatePass then writeAnalogSide(state.rsOutSide, 0) end
                    syncRedstoneGate()
                end
                return true
            end

        elseif winId == "settings" then
            if k == keys.backspace and not held then return backspaceActive() end
            if state.accentPickerOpen then
                if (k == keys.enter or k == keys.numPadEnter) and not held then
                    applyAccentColorDraft(currentBaseAccentColor())
                elseif k == keys.escape then
                    state.accentPickerOpen = false
                end
                return true
            end
            if k == keys.left then cycleSettingsTab(-1) return true
            elseif k == keys.right then cycleSettingsTab(1) return true end
            if state.settingsTab == "apps" then
                local all = appStore.all()
                if state.appsConfirm then
                    if (k == keys.enter or k == keys.numPadEnter) and not held then
                        local idC = state.appsConfirm
                        local appC = appStore.find(idC)
                        local ok, msg
                        if appC and appC.optional then
                            ok, msg = appStore.pkgRemove(idC)
                        else
                            ok, msg = appStore.remove(idC)
                        end
                        state.appsStatus = msg
                        state.appsConfirm = nil
                        state.appsRefresh = true
                        return true
                    end
                    return false
                end
                if k == keys.up then
                    state.appsSel = clamp((state.appsSel or 1) - 1, 1, #all)
                    return true
                elseif k == keys.down then
                    state.appsSel = clamp((state.appsSel or 1) + 1, 1, #all)
                    return true
                elseif k == keys.pageUp then
                    state.appsSel = clamp((state.appsSel or 1) - 5, 1, #all)
                    return true
                elseif k == keys.pageDown then
                    state.appsSel = clamp((state.appsSel or 1) + 5, 1, #all)
                    return true
                elseif k == keys.delete then
                    local app = all[state.appsSel]
                    if app and not app.protected and not (app.optional and appStore.isHidden(app.id)) then
                        state.appsConfirm = app.id
                    end
                    return true
                elseif k == keys.enter or k == keys.numPadEnter then
                    if not held then
                        local app = all[state.appsSel]
                        if app and not app.protected then
                            if app.optional then
                                if appStore.isHidden(app.id) then
                                    local ok, msg = appStore.pkgInstall(app.id)
                                    state.appsStatus = msg
                                else
                                    local ok, msg = appStore.exportToDisk(app.id, appStore.disk())
                                    state.appsStatus = msg
                                end
                            else
                                local disk = appStore.disk()
                                local ok, msg = appStore.moveToDisk(app.id, disk)
                                state.appsStatus = msg
                            end
                            state.appsRefresh = true
                        end
                    end
                    return true
                end
            else
                local maxS = state.settingsScrollMax or 0
                if k == keys.down then
                    state.settingsScroll = clamp((state.settingsScroll or 0) + sp(20), 0, maxS)
                    return true
                elseif k == keys.up then
                    state.settingsScroll = clamp((state.settingsScroll or 0) - sp(20), 0, maxS)
                    return true
                elseif k == keys.pageDown then
                    state.settingsScroll = clamp((state.settingsScroll or 0) + sp(90), 0, maxS)
                    return true
                elseif k == keys.pageUp then
                    state.settingsScroll = clamp((state.settingsScroll or 0) - sp(90), 0, maxS)
                    return true
                end
            end

        elseif winId == "video" then
            if k == keys.one and not held then
                state.video.tab = "stream"
                state.video.libScroll = 0
                return true
            elseif k == keys.two and not held then
                state.video.tab = "displays"
                return true
            end
            if state.video.tab == "stream" and MediaPlayer and MediaPlayer.localIsActive and MediaPlayer.localIsActive() then
                if k == keys.space and not held then
                    MediaPlayer.localToggle()
                    return true
                elseif k == keys.p and not held then
                    MediaPlayer.localPause()
                    return true
                elseif k == keys.s and not held then
                    MediaPlayer.localStop()
                    return true
                elseif k == keys.left and not held then
                    MediaPlayer.localStepFrame(-1)
                    return true
                elseif k == keys.right and not held then
                    MediaPlayer.localStepFrame(1)
                    return true
                elseif k == keys.m and not held then
                    state.soundOn = (state.soundOn == false)
                    pcall(saveUiConfig)
                    return true
                elseif k == keys.minus and not held then
                    state.soundVolume = clamp(math.floor((tonumber(state.soundVolume) or 100) - 10), 0, 100)
                    pcall(saveUiConfig)
                    return true
                elseif k == keys.equals and not held then
                    state.soundVolume = clamp(math.floor((tonumber(state.soundVolume) or 100) + 10), 0, 100)
                    pcall(saveUiConfig)
                    return true
                elseif k == keys.f and not held then
                    state.video.fullscreen = not state.video.fullscreen
                    if state.video.fullscreen then
                        state.startOpen = false
                        state.context = nil
                        state.imagePickerOpen = false
                        state.volumeOpen = false
                    end
                    return true
                end
            end
            if state.video.tab == "displays" then
                if k == keys.space and not held then
                    MediaPlayer.action("play")
                    return true
                elseif k == keys.p and not held then
                    MediaPlayer.action("pause")
                    return true
                elseif k == keys.s and not held then
                    MediaPlayer.action("stop")
                    return true
                elseif k == keys.m and not held then
                    MediaPlayer.action("mute")
                    return true
                elseif k == keys.minus and not held then
                    MediaPlayer.action("vol-")
                    return true
                elseif k == keys.equals and not held then
                    MediaPlayer.action("vol+")
                    return true
                elseif k == keys.left and not held then
                    MediaPlayer.action("prev")
                    return true
                elseif k == keys.right and not held then
                    MediaPlayer.action("next")
                    return true
                elseif k == keys.f and not held then
                    state.video.fullscreen = not state.video.fullscreen
                    if state.video.fullscreen then
                        state.startOpen = false
                        state.context = nil
                        state.imagePickerOpen = false
                        state.volumeOpen = false
                    end
                    return true
                end
                return false
            end
            if k == keys.space then
                if not held and player then
                    local ps = player.state
                    if ps.status == "playing" then pcall(player.pause)
                    elseif ps.status == "paused" then pcall(player.resume)
                    elseif ps.current then pcall(player.play, ps.current.id, state.video.quality)
                    elseif ps.videos and ps.videos[1] then pcall(player.play, ps.videos[1].id, state.video.quality)
                    end
                end
                return true
            elseif k == keys.left then
                if player then pcall(player.seek, clamp((player.state.time or 0) - 10, 0, player.state.duration or 0)) end
                return true
            elseif k == keys.right then
                if player then pcall(player.seek, clamp((player.state.time or 0) + 10, 0, player.state.duration or 0)) end
                return true
            elseif k == keys.f then
                state.video.fullscreen = not state.video.fullscreen
                if state.video.fullscreen then
                    state.startOpen = false
                    state.context = nil
                    state.imagePickerOpen = false
                    state.volumeOpen = false
                end
                return true
            end

        elseif Vista.isApp(winId) then
            if Vista.key(winId, k, held) then return true end

        elseif Minions.isApp(winId) then
            if Minions.key(winId, k, held) then return true end

        elseif type(PixelPlayer) == "table" and PixelPlayer.isApp(winId) then
            if PixelPlayer.key(k, held) then return true end

        elseif axisGames.isApp(winId) then
            if axisGames.key(winId, k, held) then return true end

        elseif ExtApps.isApp(winId) then
            if ExtApps.key(winId, k, held) then return true end
        end
    end

    return false
end

function handleKeyUp(k)
    if type(Axion) == "table" and type(Axion.keyUp) == "function" then pcall(Axion.keyUp, k) end
    if k == keys.leftShift or k == keys.rightShift then
        if k == keys.leftShift then state.shiftLeftDown = false else state.shiftRightDown = false end
        state.shiftDown = (state.shiftLeftDown == true) or (state.shiftRightDown == true)
        state.mods.shift = state.shiftDown
        state.mods.layoutComboLatch = false
    elseif k == keys.leftCtrl or k == keys.rightCtrl then
        if k == keys.leftCtrl then state.ctrlLeftDown = false else state.ctrlRightDown = false end
        state.ctrlDown = (state.ctrlLeftDown == true) or (state.ctrlRightDown == true)
        state.mods.ctrl = state.ctrlDown
    elseif k == keys.leftAlt or k == keys.rightAlt then
        state.mods.alt = false
        state.mods.layoutComboLatch = false
    end
end

pcall(tickBootSpinner)
-- ===== Новый рабочий стол: ярлыки, папки лаунчера, контекстные меню, ресайз окон, док =====

function B64Chunk(data)
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local out = {}
    local i, len = 1, #data
    while i <= len do
        local a = data:byte(i) or 0
        local b = data:byte(i + 1)
        local c = data:byte(i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local c1 = math.floor(n / 262144) % 64
        local c2 = math.floor(n / 4096) % 64
        local c3 = math.floor(n / 64) % 64
        local c4 = n % 64
        local s = alphabet:sub(c1 + 1, c1 + 1) .. alphabet:sub(c2 + 1, c2 + 1)
        if b and c then
            s = s .. alphabet:sub(c3 + 1, c3 + 1) .. alphabet:sub(c4 + 1, c4 + 1)
        elseif b then
            s = s .. alphabet:sub(c3 + 1, c3 + 1) .. "="
        else
            s = s .. "=="
        end
        out[#out + 1] = s
        i = i + 3
    end
    return table.concat(out)
end

wallpaperCache = {}
invalidateWallpaperCache = function()
    wallpaperCache = {}
end

-- Рисует выбранную картинку-обои (PNG/JPEG) через DirectGPU; возвращает true при успехе
function drawWallpaperImage()
    if isTermBridge or not state.wallpaperImage or state.wallpaperImage == "" then return false end
    local path = state.wallpaperImage
    local cached = wallpaperCache[path]
    if cached == nil then
        local data
        local ok = pcall(function()
            local f = fs.open(path, "rb")
            if not f then return nil end
            data = f.readAll()
            f.close()
        end)
        if ok and type(data) == "string" and #data > 0 then
            cached = B64Chunk(data)
        else
            cached = false
        end
        wallpaperCache[path] = cached
    end
    if not cached then return false end
    local low = tostring(path):lower()
    local function try(method)
        if type(gpu[method]) ~= "function" then return false end
        local pok, res = pcall(gpu[method], disp, cached)
        return pok and res ~= false
    end
    if low:match("%.png$") then
        return try("loadPNGFullscreen") or try("loadImageFullscreen")
    elseif low:match("%.jpe?g$") then
        return try("loadJPEGFullscreen") or try("loadImageFullscreen")
    elseif low:match("%.gif$") then
        return try("loadGIF") or try("loadImageFullscreen")
    end
    return try("loadImageFullscreen")
end

function isPinned(id)
    for _, v in ipairs(state.pinned or {}) do
        if v == id then return true end
    end
    return false
end

function togglePinned(id)
    state.pinned = state.pinned or {}
    for i, v in ipairs(state.pinned) do
        if v == id then
            table.remove(state.pinned, i)
            saveUiConfig()
            return
        end
    end
    state.pinned[#state.pinned + 1] = id
    saveUiConfig()
end

function findShortcutKind(kind, id)
    for i, s in ipairs(state.shortcuts or {}) do
        if s.kind == kind and s.id == id then return i end
    end
    return nil
end

function hasDesktopShortcut(id)
    return findShortcutKind("app", id) ~= nil
end

function shortcutMetrics()
    return gsp(24), gsp(12), gsp(52), gsp(50)
end

function primaryViewportInfo()
    local p = (type(Screens) == "table" and Screens.primary) or nil
    if p then
        return p, tonumber(p.vx) or 0, tonumber(p.vy) or 0,
            tonumber(p.vw) or tonumber(p.W) or W,
            tonumber(p.vh) or tonumber(p.H) or H
    end
    return nil, 0, 0, W, H
end

-- Глобальные координаты (в пикселях) на главном экране
function defaultShortcutPos(index)
    local tile, labelH, stepX, stepY = shortcutMetrics()
    local p, pvx, pvy, pw, ph = primaryViewportInfo()
    local headH = gsp(28)
    local top = pvy + headH + gsp(10)
    local bottom = pvy + ph - gsp(44)
    local rows = math.max(1, math.floor((bottom - top - tile - labelH) / stepY) + 1)
    local col = math.floor((tonumber(index) or 0) / rows)
    local row = (tonumber(index) or 0) % rows
    local px = pvx + gsp(10) + col * stepX
    local py = top + row * stepY
    local iconW = math.max(tile, gsp(50))
    local iconH = tile + gsp(3) + labelH
    px = clamp(px, pvx + gsp(4), math.max(pvx + gsp(4), pvx + pw - iconW - gsp(4)))
    py = clamp(py, pvy + gsp(30), math.max(pvy + gsp(30), pvy + ph - iconH - gsp(4)))
    return math.floor(px), math.floor(py)
end

function ensureTrashPos()
    local tile, labelH = shortcutMetrics()
    local iconW, iconH = math.max(tile, gsp(50)), tile + gsp(3) + labelH
    local tr = state.trashPos
    if type(tr) ~= "table" or not tonumber(tr.x) or not tonumber(tr.y) then
        local x, y = defaultShortcutPos(#(state.shortcuts or {}))
        tr = { x = x, y = y, w = iconW, h = iconH }
        state.trashPos = tr
    else
        tr.w, tr.h = iconW, iconH
    end
    return tr
end

function screenForPoint(px, py)
    local best, bestDist = nil, math.huge
    for _, e in ipairs((Screens and Screens.displays) or {}) do
        local v = screenViewportRect(e)
        if px >= v.x and px < v.x + v.w and py >= v.y and py < v.y + v.h then return e end
        local nx = clamp(px, v.x, v.x + v.w)
        local ny = clamp(py, v.y, v.y + v.h)
        local dx, dy = px - nx, py - ny
        local d = dx * dx + dy * dy
        if d < bestDist then bestDist, best = d, e end
    end
    return best or (Screens and Screens.primary)
end

-- Привязка иконки к сетке того экрана, на котором находится её центр
function snapIconRectToScreen(ic)
    if type(ic) ~= "table" then return false end
    local tile, labelH, stepX, stepY = shortcutMetrics()
    local iconW, iconH = math.max(tile, gsp(50)), tile + gsp(3) + labelH
    local scr = screenForPoint(ic.x + tile / 2, ic.y + tile / 2)
    local v = screenViewportRect(scr)
    local lx, ly = ic.x - v.x, ic.y - v.y
    local headH = gsp(28)
    local top = headH + gsp(10)
    local left = gsp(10)
    if state.snapToGrid then
        local bottom = v.h - gsp(44)
        local maxRows = math.max(1, math.floor((bottom - top - tile - labelH) / stepY) + 1)
        local col = math.max(0, math.floor((lx - left) / stepX + 0.5))
        local row = clamp(math.floor((ly - top) / stepY + 0.5), 0, maxRows - 1)
        lx = left + col * stepX
        ly = top + row * stepY
    end
    lx = clamp(lx, gsp(4), math.max(gsp(4), v.w - iconW - gsp(4)))
    ly = clamp(ly, headH + gsp(2), math.max(headH + gsp(2), v.h - iconH - gsp(4)))
    local nx, ny = math.floor(v.x + lx), math.floor(v.y + ly)
    local changed = nx ~= ic.x or ny ~= ic.y or ic.w ~= iconW or ic.h ~= iconH
    ic.x, ic.y, ic.w, ic.h = nx, ny, iconW, iconH
    return changed
end

function toggleDesktopShortcut(id)
    local idx = findShortcutKind("app", id)
    if idx then
        local old = state.shortcuts[idx]
        if type(old) == "table" then markRectDirty(old, gsp(8)) end
        table.remove(state.shortcuts, idx)
    else
        local x, y = defaultShortcutPos(#state.shortcuts)
        local tile, labelH = shortcutMetrics()
        local item = {
            kind = "app", id = id, x = x, y = y,
            w = math.max(tile, gsp(50)), h = tile + gsp(3) + labelH,
        }
        state.shortcuts[#state.shortcuts + 1] = item
        markRectDirty(item, gsp(8))
    end
    saveUiConfig(true)
end

function snapShortcutPosition(s)
    snapIconRectToScreen(s)
end

function snapTrashPosition()
    local tr = ensureTrashPos()
    snapIconRectToScreen(tr)
end

function startResize(winId, edge, cx, cy)
    if state.winMaximized then return end
    local r = getWinRect(winId)
    state.activeWin = winId
    state.minimized[winId] = nil
    state.drag = {
        mode = "resize", id = winId, edge = edge,
        sx = cx, sy = cy, w0 = r.w, h0 = r.h, ox = r.x, oy = r.y,
        lastT = os.clock(), lastX = cx, lastY = cy,
    }
end

function raiseWindow(id)
    for i = #state.openWins, 1, -1 do
        if state.openWins[i] == id then table.remove(state.openWins, i) break end
    end
    state.openWins[#state.openWins + 1] = id
end

function openCtxMenu(title, x, y, items)
    state.context = { title = title, x = x, y = y, items = items }
end

-- (global) local getFolderById, createFolder

function buildLauncherContext(appId, cx, cy)
    local title = Design.appLabel(appId)
    local items = {}
    items[#items + 1] = { label = Design.t("ctx_open"), action = function()
        state.launcherSearch = ""
        state.launcherFolder = nil
        state.launcherFolderMode = nil
        openApp(appId)
    end }
    items[#items + 1] = { label = Design.t("ctx_open_with"), action = function()
        local sub = {}
        for _, app in ipairs(appStore.visible()) do
            if not app.hiddenInGrid and app.id ~= appId then
                sub[#sub + 1] = { label = Design.appLabel(app.id), action = function()
                    state.launcherSearch = ""
                    state.startOpen = false
                    openApp(app.id)
                end }
            end
        end
        openCtxMenu(Design.t("ctx_open_with"), cx, cy, sub)
    end }
    local pinnedDesktop = hasDesktopShortcut(appId)
    items[#items + 1] = { label = pinnedDesktop and Design.t("ctx_unpin_desktop") or Design.t("ctx_pin_desktop"), action = function()
        toggleDesktopShortcut(appId)
    end }
    local pinnedStart = isPinned(appId)
    items[#items + 1] = { label = pinnedStart and Design.t("ctx_unpin_start") or Design.t("ctx_pin_start"), action = function()
        togglePinned(appId)
    end }
    local folder = state.launcherFolder and getFolderById(state.launcherFolder)
    if folder then
        items[#items + 1] = { label = Design.t("ctx_remove_folder"), action = function()
            for i, id in ipairs(folder.apps) do
                if id == appId then table.remove(folder.apps, i) break end
            end
            saveUiConfig()
        end }
    else
        items[#items + 1] = { label = Design.t("ctx_add_folder"), action = function()
            local f = createFolder()
            f.apps[#f.apps + 1] = appId
            saveUiConfig()
        end }
    end
    openCtxMenu(title, cx, cy, items)
end

function buildShortcutContext(entry, cx, cy)
    local items = {}
    if entry.kind == "trash" then
        items[#items + 1] = { label = Design.t("ctx_trash_open"), action = function()
            state.fileCategory = "trash"
            state.folderPath = ".trash"
            state.selectedFile = nil
            state.fileSel = 1
            openApp("system")
        end }
        items[#items + 1] = { label = Design.t("ctx_delete_shortcut"), action = function()
            state.showTrash = false
            saveUiConfig()
        end }
    else
        items[#items + 1] = { label = Design.t("ctx_open"), action = function()
            openApp(entry.id)
        end }
        local pinnedStart = isPinned(entry.id)
        items[#items + 1] = { label = pinnedStart and Design.t("ctx_unpin_start") or Design.t("ctx_pin_start_short"), action = function()
            togglePinned(entry.id)
        end }
        items[#items + 1] = { label = Design.t("ctx_delete_shortcut"), action = function()
            local idx = findShortcutKind("app", entry.id)
            if idx then table.remove(state.shortcuts, idx) end
            saveUiConfig()
        end }
    end
    openCtxMenu(entry.label, cx, cy, items)
end

function buildDockContext(entry, cx, cy)
    local appId = entry.id
    local items = {}
    items[#items + 1] = { label = Design.t("ctx_open"), action = function()
        openApp(appId)
    end }
    local open = false
    for _, w in ipairs(state.openWins) do if w == appId then open = true break end end
    if open then
        items[#items + 1] = { label = Design.t("ctx_close"), action = function()
            closeApp(appId)
        end }
    end
    local pinned = isPinned(appId)
    items[#items + 1] = { label = pinned and Design.t("ctx_unpin_start") or Design.t("ctx_pin_start"), action = function()
        togglePinned(appId)
    end }
    openCtxMenu(Design.appLabel(appId), cx, cy, items)
end

function renderContextMenu(th)
    local ctx = state.context
    if not ctx then return end
    local headH = ctx.title and sp(18) or sp(4)
    local itemH = sp(22)
    local maxTotalH = H - sp(42)
    if headH + #ctx.items * itemH + sp(8) > maxTotalH then
        -- Длинные меню (например, «Открыть с помощью…») ужимаем по высоте экрана
        itemH = math.max(sp(13), math.floor((maxTotalH - headH - sp(8)) / math.max(1, #ctx.items)))
    end
    local w = sp(148)
    for _, it in ipairs(ctx.items) do
        w = math.max(w, measureLabelWidth(it.label, 9) + sp(24))
    end
    w = math.min(w, W - sp(12))
    local h = headH + #ctx.items * itemH + sp(8)
    local x = clamp(ctx.x or sp(20), sp(6), math.max(sp(6), W - w - sp(6)))
    local y = clamp(ctx.y or sp(40), sp(30), math.max(sp(30), H - h - sp(8)))
    addZone(0, 0, W, H, function() state.context = nil end)
    drawBox(x, y, w, h, sp(10), th.panel, true)
    drawBox(x, y, w, h, sp(10), th.line, false)
    local cy = y + sp(4)
    if ctx.title then
        drawLabel(clipTextToWidth(ctx.title, w - sp(20), 8), x + sp(10), cy + sp(2), th.muted, 8)
        cy = cy + sp(16)
    end
    for _, it in ipairs(ctx.items) do
        drawLabel(clipTextToWidth(it.label, w - sp(20), 9), x + sp(10), cy + sp(5), th.fg, 9)
        local fn = it.action
        addZone(x + sp(3), cy, w - sp(6), itemH, function()
            state.context = nil
            if fn then fn() end
        end)
        cy = cy + itemH
    end
end

-- --- Папки лаунчера ---
getFolderById = function(id)
    for _, f in ipairs(state.folders or {}) do
        if f.id == id then return f end
    end
    return nil
end

createFolder = function()
    local n = 1
    for _, f in ipairs(state.folders or {}) do
        local num = tonumber(tostring(f.name):match("(%d+)$"))
        if num and num >= n then n = num + 1 end
    end
    local id = "folder-" .. tostring(n)
    local suffix = 0
    while getFolderById(id) do
        suffix = suffix + 1
        id = "folder-" .. tostring(n) .. "-" .. tostring(suffix)
    end
    local f = { id = id, name = Design.t("folder_default_name") .. " " .. tostring(n), apps = {} }
    state.folders[#state.folders + 1] = f
    saveUiConfig()
    return f
end

function removeFolder(id)
    for i, f in ipairs(state.folders) do
        if f.id == id then
            table.remove(state.folders, i)
            break
        end
    end
    state.launcherFolder = nil
    state.launcherFolderMode = nil
    saveUiConfig()
end

function appInAnyFolder(id)
    for _, f in ipairs(state.folders or {}) do
        for _, aid in ipairs(f.apps) do
            if aid == id then return f end
        end
    end
    return nil
end

function launcherMatches(app, query)
    if query == "" then return true end
    -- Транслитерируем ДО lower(): в Lua 5.5 lower() может портить кириллицу,
    -- а в CraftOS lower() не трогает кириллицу — транслит работает в обоих случаях.
    local ru = tostring(Design.appLabel(app.id, "ru"))
    local en = tostring(Design.appLabel(app.id, "en")):lower()
    local tr = Tactility.translit(ru):lower()
    local title = tostring(app.title or ""):lower()
    local label = tostring(app.label or ""):lower()
    local qTr = Tactility.translit(query):lower()
    if type(app.aliases) == "table" then
        for _, a in ipairs(app.aliases) do
            local al = tostring(a):lower()
            if al:find(query, 1, true) or Tactility.translit(tostring(a)):lower():find(qTr, 1, true) then return true end
        end
    end
    return tr:find(qTr, 1, true) or en:find(query, 1, true) or title:find(query, 1, true)
        or label:find(query, 1, true) or app.id:lower():find(query, 1, true) or tr:find(query, 1, true)
end

buildLauncherItems = function()
    -- Транслитерируем запрос до lower(): string.lower() в Lua 5.5 портит кириллицу
    local query = foldText(state.launcherSearch or "")
    local items = {}
    local folder = state.launcherFolder and getFolderById(state.launcherFolder)
    if state.launcherFolder and not folder then
        state.launcherFolder = nil
        state.launcherFolderMode = nil
    end
    if folder then
        if state.launcherFolderMode == "add" then
            for _, app in ipairs(appStore.visible()) do
                if not app.hiddenInGrid then
                    local inside = false
                    for _, id in ipairs(folder.apps) do if id == app.id then inside = true break end end
                    if not inside and launcherMatches(app, query) then
                        items[#items + 1] = { kind = "app", id = app.id, app = app, mode = "add" }
                    end
                end
            end
        elseif state.launcherFolderMode == "remove" then
            for _, id in ipairs(folder.apps) do
                local app = appStore.find(id)
                if app and launcherMatches(app, query) then
                    items[#items + 1] = { kind = "app", id = id, app = app, mode = "remove" }
                end
            end
        else
            for _, id in ipairs(folder.apps) do
                local app = appStore.find(id)
                if app and not appStore.isHidden(id) and launcherMatches(app, query) then
                    items[#items + 1] = { kind = "app", id = id, app = app, mode = "open" }
                end
            end
        end
        return items, folder
    end
    if query == "" then
        for _, f in ipairs(state.folders or {}) do
            items[#items + 1] = { kind = "folder", id = f.id, folder = f }
        end
        for _, app in ipairs(appStore.visible()) do
            if not app.hiddenInGrid and not appInAnyFolder(app.id) then
                items[#items + 1] = { kind = "app", id = app.id, app = app, mode = "open" }
            end
        end
    else
        for _, app in ipairs(appStore.visible()) do
            if not app.hiddenInGrid and launcherMatches(app, query) then
                items[#items + 1] = { kind = "app", id = app.id, app = app, mode = "open" }
            end
        end
    end
    return items, nil
end

activateLauncherItem = function(item, folder)
    if not item then return end
    if item.kind == "folder" then
        state.launcherFolder = item.folder.id
        state.launcherFolderMode = nil
        state.launcherSearch = ""
        state.launcherRowOffset = 0
        state.launcherSel = 1
        return
    end
    if item.mode == "add" and folder then
        local exists = false
        for _, aid in ipairs(folder.apps) do if aid == item.id then exists = true break end end
        if not exists then folder.apps[#folder.apps + 1] = item.id end
        saveUiConfig()
        state.launcherRowOffset = 0
        state.launcherSel = 1
        return
    end
    if item.mode == "remove" and folder then
        for i, aid in ipairs(folder.apps) do
            if aid == item.id then table.remove(folder.apps, i) break end
        end
        saveUiConfig()
        state.launcherRowOffset = 0
        state.launcherSel = 1
        return
    end
    state.launcherSearch = ""
    state.launcherFolder = nil
    state.launcherFolderMode = nil
    state.kbOpen = false
    openApp(item.id)
end

function renderLauncher(th, headH, dockBottom)
    local menuW = math.min(W - sp(20), sp(238))
    local menuH = math.min(H - headH - sp(6), sp(216))
    local menuX = math.floor((W - menuW) / 2)
    local menuY = dockBottom - menuH
    state.launcherMenuRect = {
        x1 = menuX, y1 = menuY,
        x2 = menuX + menuW, y2 = menuY + menuH,
    }

    addZone(0, 0, W, H, function()
        state.startOpen = false
        resetLauncherScroll()
        state.context = nil
        if state.launcherFolder then
            state.launcherFolder = nil
            state.launcherFolderMode = nil
        end
    end, nil, function()
        -- курсор ушёл с плиток (заголовок, поиск, пустое место) — снимаем подсветку
        if (state.launcherSel or 0) ~= 0 then
            state.launcherSel = 0
            return true
        end
        return false
    end)

    drawBox(menuX, menuY, menuW, menuH, sp(22), th.panel, true)
    drawBox(menuX, menuY, menuW, menuH, sp(22), mixColor(th.line, th.accent, 0.55), false)

    -- Поиск
    local searchX = menuX + sp(10)
    local searchY = menuY + sp(10)
    local searchW = menuW - sp(20)
    local searchH = sp(22)
    drawBox(searchX, searchY, searchW, searchH, math.floor(searchH / 2), th.bg, true)
    drawBox(searchX, searchY, searchW, searchH, math.floor(searchH / 2), th.line, false)
    drawVectorIcon("search", searchX + sp(12), searchY + searchH / 2, sp(11), th.muted, th.bg)
    local searchText = (state.launcherSearch == "") and Design.t("search_gpu") or (state.launcherSearch .. "_")
    drawLabel(clipTextToWidth(searchText, searchW - sp(30), 9), searchX + sp(23),
        searchY + sp(5), (state.launcherSearch == "") and th.muted or th.fg, 9)
    addZone(searchX, searchY, searchW, searchH, function() setKbOpen(true) end)

    local items, folder = buildLauncherItems()
    if #items == 0 then
        state.launcherSel = 0
    else
        state.launcherSel = clamp(state.launcherSel or 0, 0, #items)
    end

    -- Заголовок секции
    local headerY = searchY + searchH + sp(9)
    local listTopOffset = sp(11)
    if folder then
        local backTxt = "‹ " .. clipTextToWidth(folder.name, sp(70), 9)
        drawLabel(backTxt, menuX + sp(14), headerY, th.fg, 9, "bold")
        addZone(menuX + sp(10), headerY - sp(4), sp(86), sp(17), function()
            state.launcherFolder = nil
            state.launcherFolderMode = nil
            state.launcherRowOffset = 0
            state.launcherSel = 1
        end)
        local addLabel = state.launcherFolderMode == "add" and Design.t("close") or Design.t("folder_add")
        local remLabel = Design.t("folder_remove")
        local remW = measureLabelWidth(remLabel, 8)
        local remX = menuX + menuW - sp(12) - remW
        drawLabel(remLabel, remX, headerY + sp(2), th.muted, 8)
        addZone(remX - sp(4), headerY - sp(2), remW + sp(8), sp(15), function()
            removeFolder(folder.id)
            state.launcherRowOffset = 0
            state.launcherSel = 1
        end)
        local addW = measureLabelWidth(addLabel, 8)
        local addX = remX - sp(10) - addW
        drawLabel(addLabel, addX, headerY + sp(2), th.accent, 8)
        addZone(addX - sp(4), headerY - sp(2), addW + sp(8), sp(15), function()
            if state.launcherFolderMode == "add" then
                state.launcherFolderMode = nil
            else
                state.launcherFolderMode = "add"
            end
            state.launcherRowOffset = 0
            state.launcherSel = 1
        end)
        if state.launcherFolderMode then
            local hint = state.launcherFolderMode == "add" and Design.t("folder_add_hint") or Design.t("folder_remove_hint")
            drawLabel(clipTextToWidth(hint, menuW - sp(28), 7), menuX + sp(14), headerY + sp(11), th.muted, 7)
            listTopOffset = sp(21)
        end
    else
        drawLabel(Design.t("recent"), menuX + sp(16), headerY, th.muted, 9)
        local plusTxt = Design.t("plus_folder")
        local plusW = measureLabelWidth(plusTxt, 9)
        local plusX = menuX + menuW - sp(16) - plusW
        drawLabel(plusTxt, plusX, headerY, th.muted, 9)
        addZone(plusX - sp(4), headerY - sp(4), plusW + sp(10), sp(17), function()
            local f = createFolder()
            state.launcherFolder = f.id
            state.launcherFolderMode = "add"
            state.launcherSearch = ""
            state.launcherRowOffset = 0
            state.launcherSel = 1
        end)
    end

    local totalRows = math.max(1, math.ceil(#items / 3))
    local maxRowOffset = math.max(0, totalRows - 2)
    local selVal = state.launcherSel or 0
    local selRow = selVal > 0 and math.floor((selVal - 1) / 3) or 0
    if selRow < state.launcherRowOffset then state.launcherRowOffset = selRow end
    if selRow > state.launcherRowOffset + 1 then state.launcherRowOffset = selRow - 1 end
    state.launcherRowOffset = clamp(tonumber(state.launcherRowOffset) or 0, 0, maxRowOffset)
    state.launcherScrollY = state.launcherRowOffset

    local gridY = headerY + sp(13) + listTopOffset
    local first = state.launcherRowOffset * 3 + 1
    local last = math.min(#items, first + 5)
    local gridX = menuX + sp(12)
    local gridW = menuW - sp(12) - sp(18)
    local cellW = math.floor(gridW / 3)
    local cellH = sp(46)
    local iconD = sp(30)
    state.launcherListRect = {
        x1 = gridX - sp(2), y1 = gridY - sp(2),
        x2 = menuX + menuW - sp(4), y2 = gridY + cellH * 2 + sp(2),
    }

    for idx = first, last do
        local slot = idx - first
        local item = items[idx]
        local r = math.floor(slot / 3)
        local c = slot % 3
        local ax = gridX + c * cellW
        local ay = gridY + r * cellH
        local iconX = ax + math.floor((cellW - iconD) / 2)
        local selected = (state.launcherSel or 0) > 0 and idx == state.launcherSel
        local icx, icy = iconX + iconD / 2, ay + sp(2) + iconD / 2
        local bg = selected and mixColor(th.card, th.accent, 0.14) or th.card

        drawBox(iconX, ay + sp(2), iconD, iconD, math.floor(iconD / 2), bg, true)
        drawBox(iconX, ay + sp(2), iconD, iconD, math.floor(iconD / 2),
            selected and th.accent or mixColor(th.line, th.card, 0.35), false)
        if selected then
            drawBox(iconX - sp(3), ay + sp(2) - sp(3), iconD + sp(6), iconD + sp(6),
                math.floor((iconD + sp(6)) / 2), th.accent, false)
        end

        if item.kind == "folder" then
            local apps = item.folder.apps or {}
            if #apps >= 2 then
                local a1 = appStore.find(apps[1])
                local a2 = appStore.find(apps[2])
                local small = sp(11)
                if a1 then drawVectorIcon(a1.icon, icx - sp(5), icy, small, th.accent, bg) end
                if a2 then drawVectorIcon(a2.icon, icx + sp(5), icy, small, th.accent, bg) end
            elseif #apps == 1 then
                local a1 = appStore.find(apps[1])
                drawVectorIcon(a1 and a1.icon or "folder", icx, icy, sp(15), th.accent, bg)
            else
                drawVectorIcon("folder", icx, icy, sp(13), th.accent, bg)
            end
        else
            drawVectorIcon(item.app.icon, icx, icy, sp(15), th.accent, bg)
            if item.mode == "add" then
                drawCenteredLabel("+", iconX + iconD - sp(3), ay + sp(1), th.accent, 10, "bold")
            elseif item.mode == "remove" then
                drawCenteredLabel("-", iconX + iconD - sp(3), ay + sp(1), th.accent, 10, "bold")
            end
        end

        local label = item.kind == "folder" and item.folder.name or Design.appLabel(item.app.id)
        drawCenteredLabel(clipTextToWidth(label, cellW - sp(2), 8), ax + cellW / 2,
            ay + sp(2) + iconD + sp(4), selected and th.fg or th.fg, 8, selected and "bold" or nil)

        local clickFn, altFn
        if item.kind == "folder" then
            clickFn = function()
                state.launcherFolder = item.folder.id
                state.launcherFolderMode = nil
                state.launcherSearch = ""
                state.launcherRowOffset = 0
                state.launcherSel = 1
            end
            altFn = function(cx, cy)
                openCtxMenu(item.folder.name, cx, cy, {
                    { label = Design.t("ctx_open"), action = function()
                        state.launcherFolder = item.folder.id
                        state.launcherFolderMode = nil
                        state.launcherRowOffset = 0
                        state.launcherSel = 1
                    end },
                    { label = Design.t("folder_remove"), action = function() removeFolder(item.folder.id) end },
                })
            end
        elseif item.mode == "add" then
            clickFn = function()
                if not folder then return end
                local exists = false
                for _, aid in ipairs(folder.apps) do if aid == item.id then exists = true break end end
                if not exists then folder.apps[#folder.apps + 1] = item.id end
                saveUiConfig()
                state.launcherSel = 1
                state.launcherRowOffset = 0
            end
        elseif item.mode == "remove" then
            clickFn = function()
                if not folder then return end
                for i, aid in ipairs(folder.apps) do
                    if aid == item.id then table.remove(folder.apps, i) break end
                end
                saveUiConfig()
                state.launcherSel = 1
                state.launcherRowOffset = 0
            end
        else
            clickFn = function()
                state.launcherSearch = ""
                state.launcherFolder = nil
                state.launcherFolderMode = nil
                state.kbOpen = false
                openApp(item.id)
            end
            altFn = function(cx, cy) buildLauncherContext(item.id, cx, cy) end
        end
        local tileIdx = idx
        addZone(ax, ay, cellW, cellH, clickFn, altFn, function()
            if (state.launcherSel or 0) ~= tileIdx then
                state.launcherSel = tileIdx
                return true
            end
            return false
        end)
    end

    if #items == 0 then
        drawCenteredLabel(Design.t(folder and (state.launcherFolderMode and (state.launcherFolderMode == "add" and "folder_add_hint" or "folder_remove_hint") or "folder_empty") or "no_results"),
            menuX + menuW / 2, gridY + sp(24), th.muted, 9)
    end

    -- Скроллбар
    if maxRowOffset > 0 then
        local trackX = menuX + menuW - sp(14)
        local trackW = sp(4)
        local trackY = gridY + sp(3)
        local trackH = sp(84)
        local arrowH = sp(8)
        local barY = trackY + arrowH + sp(2)
        local barH = trackH - arrowH * 2 - sp(4)
        drawBox(trackX, barY, trackW, barH, math.floor(trackW / 2), th.bg, true)
        local thumbH = math.max(sp(20), math.floor(barH * (2 / totalRows)))
        local thumbY = barY + math.floor((barH - thumbH) * (state.launcherRowOffset / maxRowOffset))
        drawBox(trackX, thumbY, trackW, thumbH, math.floor(trackW / 2), th.accent, true)
        local acx = trackX + trackW / 2
        fillPolygonSafe({
            { math.floor(acx), trackY },
            { math.floor(acx) + sp(4), trackY + sp(6) },
            { math.floor(acx) - sp(4), trackY + sp(6) },
        }, th.accent)
        local by = trackY + trackH - sp(6)
        fillPolygonSafe({
            { math.floor(acx), trackY + trackH },
            { math.floor(acx) + sp(4), by },
            { math.floor(acx) - sp(4), by },
        }, th.accent)
        state.launcherScroll = {
            barY = barY, barH = barH, thumbH = thumbH,
            maxOff = maxRowOffset, count = #items,
        }
        addZone(trackX - sp(7), trackY, trackW + sp(14), trackH, function(_, clickY)
            if type(clickY) ~= "number" then return end
            local off = state.launcherRowOffset or 0
            if clickY <= trackY + arrowH then
                launcherSetOffset(off - 1, #items, true)
            elseif clickY >= trackY + trackH - arrowH then
                launcherSetOffset(off + 1, #items, true)
            else
                local norm = clamp((clickY - barY - thumbH / 2) / math.max(1, barH - thumbH), 0, 1)
                launcherSetOffset(math.floor(norm * maxRowOffset + 0.5), #items, true)
                state.launcherScrollDrag = {
                    barY = barY, barH = barH, thumbH = thumbH,
                    maxOff = maxRowOffset, count = #items, lastT = os.clock(),
                }
            end
        end)
    else
        state.launcherScroll = nil
        state.launcherScrollDrag = nil
    end

    -- Нижняя панель: настройки, логотип, питание
    local footLineY = menuY + menuH - sp(44)
    gpu.drawLine(disp, menuX + sp(14), footLineY, menuX + menuW - sp(14), footLineY, th.line[1], th.line[2], th.line[3])
    local btnCy = menuY + menuH - sp(22)
    local btnD = sp(30)
    local logoD = sp(40)
    local setCx = menuX + sp(42)
    local logoCx = W / 2
    local pwrCx = menuX + menuW - sp(42)

    drawBox(setCx - btnD / 2, btnCy - btnD / 2, btnD, btnD, btnD / 2, th.card, true)
    drawBox(setCx - btnD / 2, btnCy - btnD / 2, btnD, btnD, btnD / 2, th.line, false)
    drawVectorIcon("settings", setCx, btnCy, sp(14), th.muted, th.card)
    addZone(setCx - btnD / 2 - sp(2), btnCy - btnD / 2 - sp(2), btnD + sp(4), btnD + sp(4), function()
        state.startOpen = false
        state.launcherFolder = nil
        state.launcherFolderMode = nil
        openApp("settings")
    end)

    drawBox(logoCx - logoD / 2, btnCy - logoD / 2, logoD, logoD, logoD / 2, th.card, true)
    drawBox(logoCx - logoD / 2, btnCy - logoD / 2, logoD, logoD, logoD / 2, th.accent, false)
    drawAxisMark(logoCx, btnCy, logoD * 0.72, th.accent)
    addZone(logoCx - logoD / 2 - sp(2), btnCy - logoD / 2 - sp(2), logoD + sp(4), logoD + sp(4), function()
        state.startOpen = false
        state.launcherFolder = nil
        state.launcherFolderMode = nil
    end)

    drawBox(pwrCx - btnD / 2, btnCy - btnD / 2, btnD, btnD, btnD / 2, th.card, true)
    drawBox(pwrCx - btnD / 2, btnCy - btnD / 2, btnD, btnD, btnD / 2, th.line, false)
    drawVectorIcon("power", pwrCx, btnCy, sp(14), th.muted, th.card)
    addZone(pwrCx - btnD / 2 - sp(2), btnCy - btnD / 2 - sp(2), btnD + sp(4), btnD + sp(4), function()
        os.reboot()
    end)
end

function getDockEntries()
    local list, seen = {}, {}
    for _, id in ipairs(state.pinned or {}) do
        if not seen[id] and appStore.find(id) and not appStore.isHidden(id) then
            seen[id] = true
            list[#list + 1] = { id = id, pinned = true }
        end
    end
    for _, id in ipairs(state.openWins) do
        if not seen[id] and appStore.find(id) then
            seen[id] = true
            list[#list + 1] = { id = id, pinned = false }
        end
    end
    return list
end

function renderDock(th, dockBottom)
    local entries = getDockEntries()

    -- Единые фиксированные метрики дока (не зависят от количества иконок)
    local iconSize = sp(28)          -- диаметр кнопки/иконки (Пуск и приложения)
    local padding = sp(4)            -- одинаковый отступ со всех сторон
    local gap = sp(6)                -- фиксированный зазор между соседними иконками
    local dockHeight = iconSize + padding * 2
    local iconGlyph = math.max(sp(11), math.floor(iconSize * 0.5))

    -- Сколько иконок помещается: всегда Start + приложения
    local maxWidth = math.max(dockHeight, W - sp(12))
    local maxIcons = math.max(1, math.floor((maxWidth - padding * 2 + gap) / (iconSize + gap)))
    local shown = math.min(#entries, math.max(0, maxIcons - 1))
    local count = 1 + shown

    -- count == 1: компактная круглая подложка диаметром dockHeight;
    -- count >= 2: плотная капсула строго по ширине контента
    local dockW
    if count == 1 then
        dockW = dockHeight
    else
        dockW = count * iconSize + (count - 1) * gap + padding * 2
    end
    local dockX = math.floor((W - dockW) / 2)
    local dockY = dockBottom - dockHeight
    local corner = math.floor(dockHeight / 2)

    drawBox(dockX, dockY, dockW, dockHeight, corner, th.panel, true)
    drawBox(dockX, dockY, dockW, dockHeight, corner, th.line, false)

    local function iconX(index)
        return dockX + padding + (index - 1) * (iconSize + gap)
    end
    local iy = dockY + padding

    -- 1) Кнопка «Пуск» — всегда первая, размер iconSize
    local sx = iconX(1)
    drawBox(sx, iy, iconSize, iconSize, math.floor(iconSize / 2), th.card, true)
    drawBox(sx, iy, iconSize, iconSize, math.floor(iconSize / 2), state.startOpen and th.accent or th.line, false)
    drawAxisMark(sx + iconSize / 2, iy + iconSize / 2, iconSize * 0.76, th.accent)
    addZone(sx, iy, iconSize, iconSize, function()
        state.startOpen = not state.startOpen
        state.launcherFolder = nil
        state.launcherFolderMode = nil
        state.launcherSearch = ""
        resetLauncherScroll()
        state.launcherSel = 0
        state.context = nil
    end)

    -- 2) Иконки приложений — тот же iconSize, padding и gap
    for i = 1, shown do
        local entry = entries[i]
        local appId = entry.id
        local ix = iconX(i + 1)
        local isAct = (state.activeWin == appId) and not state.minimized[appId]
        local appInfo = getAppInfo(appId)
        drawBox(ix, iy, iconSize, iconSize, math.floor(iconSize / 2), th.card, true)
        drawBox(ix, iy, iconSize, iconSize, math.floor(iconSize / 2), isAct and th.accent or th.line, false)
        drawVectorIcon(appInfo.icon, ix + iconSize / 2, iy + iconSize / 2, iconGlyph,
            isAct and th.accent or th.fg, th.card)
        if isAct then
            gpu.fillRect(disp, math.floor(ix + iconSize / 2 - sp(6)), dockY + dockHeight - sp(3), sp(12), sp(2),
                th.accent[1], th.accent[2], th.accent[3])
        end
        if appId == "chat" and (state.chatUnread or 0) > 0 then
            local dotD = sp(6)
            drawBox(ix + iconSize - sp(4), iy - sp(1), dotD, dotD, dotD / 2, th.accent, true)
        end
        addZone(ix, iy, iconSize, iconSize, function()
            if isAct and not state.minimized[appId] then
                minimizeApp(appId)
            else
                state.context = nil
                openApp(appId)
            end
        end, function(cx, cy)
            buildDockContext(entry, cx, cy)
        end)
    end
end
-- Ярлыки рабочего стола: единый глобальный список, один экземпляр каждой иконки.
-- Рисуем только на экранах, пересекающих прямоугольник иконки (viewport clipping).
function renderDesktopShortcuts(th, headH)
    local tile, labelH, stepX, stepY = shortcutMetrics()
    local scr = currentRenderDisplay or (Screens and Screens.primary)
    local view = screenViewportRect(scr)
    local list = {}
    local hasTrashEntry = false
    for i, s in ipairs(state.shortcuts or {}) do
        if type(s) == "table" then
            if s.kind == "app" then
                local def = appStore.find(s.id)
                if def and not appStore.isHidden(s.id) then
                    local iconW = math.max(tile, gsp(50))
                    local iconH = tile + gsp(3) + labelH
                    if tonumber(s.w) ~= iconW or tonumber(s.h) ~= iconH then
                        s.w, s.h = iconW, iconH
                    end
                    list[#list + 1] = {
                        kind = "app", id = s.id, index = i,
                        x = tonumber(s.x) or 0, y = tonumber(s.y) or 0,
                        w = iconW, h = iconH,
                        label = Design.appLabel(s.id), icon = def.icon,
                    }
                end
            elseif s.kind == "trash" and state.showTrash then
                hasTrashEntry = true
                local iconW = math.max(tile, gsp(50))
                local iconH = tile + gsp(3) + labelH
                list[#list + 1] = {
                    kind = "trash", id = "trash", index = i,
                    x = tonumber(s.x) or 0, y = tonumber(s.y) or 0,
                    w = iconW, h = iconH,
                    label = Design.t("trash_label"), icon = "trash",
                }
            end
        end
    end
    if state.showTrash and not hasTrashEntry then
        local tr = ensureTrashPos()
        list[#list + 1] = {
            kind = "trash", id = "trash", index = nil,
            x = tr.x, y = tr.y, w = tr.w or math.max(tile, gsp(50)), h = tr.h or (tile + gsp(3) + labelH),
            label = Design.t("trash_label"), icon = "trash",
        }
    end

    for _, entry in ipairs(list) do
        local px = math.floor(tonumber(entry.x) or 0)
        local py = math.floor(tonumber(entry.y) or 0)
        local iconW = math.max(tile, tonumber(entry.w) or gsp(50))
        local iconH = math.max(tile, tonumber(entry.h) or (tile + labelH + gsp(3)))
        local drawRect = { x = px - gsp(3), y = py - gsp(3), w = iconW + gsp(6), h = iconH + gsp(6) }
        if rectsIntersect(drawRect, view) then
            local dragging = state.drag and state.drag.mode == "shortcut"
                and state.drag.kind == entry.kind and state.drag.id == entry.id
            -- Плитка ярлыка как в макете: иконка на панели без рамки, подпись-пилюля
            drawBox(px, py, tile, tile, sp(7), th.panel, true)
            if dragging then drawBox(px, py, tile, tile, sp(7), th.accent, false) end
            drawVectorIcon(entry.icon, px + tile / 2, py + tile / 2, sp(15), th.accent, th.panel)
            local label = entry.label
            local lblW = math.min(sp(50), measureLabelWidth(label, 8) + sp(8))
            local lx = px + math.floor((tile - lblW) / 2)
            local ly = py + tile + sp(3)
            drawBox(lx, ly, lblW, labelH, sp(3), th.panel, true)
            drawCenteredLabel(clipTextToWidth(label, lblW - sp(6), 8), lx + lblW / 2, ly + sp(2), th.fg, 8)
            local zoneX = math.min(px, lx)
            local zoneW = math.max(tile, lblW)
            local function startDrag(cx, cy)
                local ix, iy = px, py
                if entry.kind == "trash" then
                    local tr = ensureTrashPos()
                    ix, iy = tr.x, tr.y
                end
                state.drag = {
                    mode = "shortcut", index = entry.index, kind = entry.kind, id = entry.id,
                    ox = cx - ix, oy = cy - iy, moved = false,
                    startX = cx, startY = cy, startGX = cx, startGY = cy,
                    lastT = os.clock(), lastX = cx, lastY = cy,
                }
            end
            local function openMenu(cx, cy)
                buildShortcutContext(entry, cx, cy)
            end
            addZone(zoneX - sp(2), py - sp(2), zoneW + sp(4), tile + labelH + sp(7), startDrag, openMenu)
        end
    end
end

-- Экран, на котором окно занимает наибольшую площадь (для maximize и приоритетов)
function screenForWindow(id)
    local r = state and state.winRects and state.winRects[id]
    if type(r) ~= "table" then return Screens and Screens.primary end
    local best, bestArea = nil, 0
    for _, e in ipairs((Screens and Screens.displays) or {}) do
        local v = screenViewportRect(e)
        local ix1 = math.max(r.x, v.x)
        local iy1 = math.max(r.y, v.y)
        local ix2 = math.min(r.x + r.w, v.x + v.w)
        local iy2 = math.min(r.y + r.h, v.y + v.h)
        if ix2 > ix1 and iy2 > iy1 then
            local area = (ix2 - ix1) * (iy2 - iy1)
            if area > bestArea then bestArea, best = area, e end
        end
    end
    return best or (Screens and Screens.primary) or (Screens and Screens.displays and Screens.displays[1])
end


-- ===== Window Snapping и перенос окон (GPU / term / monitor_touch two-click) =====
function rectCopy(r)
    if type(r) ~= "table" then return { x = 0, y = 0, w = 0, h = 0 } end
    return { x = tonumber(r.x) or 0, y = tonumber(r.y) or 0, w = tonumber(r.w) or 0, h = tonumber(r.h) or 0 }
end

function windowMonitorAt(gx, gy)
    if type(Screens) ~= "table" or type(Screens.displays) ~= "table" then return nil end
    local best, bestD = nil, math.huge
    for _, e in ipairs(Screens.displays) do
        local v = screenViewportRect(e)
        if gx >= v.x and gx <= v.x + v.w and gy >= v.y and gy <= v.y + v.h then return e end
        local dx = math.max(v.x - gx, 0, gx - (v.x + v.w))
        local dy = math.max(v.y - gy, 0, gy - (v.y + v.h))
        local d = dx * dx + dy * dy
        if d < bestD then bestD, best = d, e end
    end
    return best or Screens.primary or (Screens.displays and Screens.displays[1])
end

function computeSnapTarget(gx, gy, forcePocket)
    local scr = windowMonitorAt(gx, gy)
    if not scr then return nil end
    local v = screenViewportRect(scr)
    local x, y, w, h = v.x, v.y, v.w, v.h
    if forcePocket or (pocket ~= nil) or pocketDevice then
        local layout = (type(state) == "table" and state.pocketWinLayout) or "full"
        if layout == "top" then
            return "top", { x = x, y = y, w = w, h = math.floor(h / 2) }, scr
        elseif layout == "bottom" then
            local half = math.floor(h / 2)
            return "bottom", { x = x, y = y + half, w = w, h = h - half }, scr
        end
        return "full", { x = x, y = y, w = w, h = h }, scr
    end
    -- GPU desktop snap works in the usable workspace below the top bar and above the dock
    if not isTermBridge then
        local topPad = sp(28) + sp(2)
        local bottomPad = sp(44) + sp(2)
        if h - topPad - bottomPad >= sp(60) then
            x, y, w, h = x, y + topPad, w, h - topPad - bottomPad
        end
    end
    local minD = math.min(w, h)
    local sideT = math.max(4, math.min(10, math.floor(minD * 0.025)))
    local topT = sideT
    local cornerX = sideT * 2
    local cornerY = sideT * 2
    local nearL, nearR = gx <= x + sideT, gx >= x + w - sideT
    local nearT = gy <= y + topT
    local corL, corR = gx <= x + cornerX, gx >= x + w - cornerX
    local corT, corB = gy <= y + cornerY, gy >= y + h - cornerY
    local hw, hh = math.floor(w / 2), math.floor(h / 2)
    if corT and corL then return "tl", { x = x, y = y, w = hw, h = hh }, scr
    elseif corT and corR then return "tr", { x = x + hw, y = y, w = w - hw, h = hh }, scr
    elseif corB and corL then return "bl", { x = x, y = y + hh, w = hw, h = h - hh }, scr
    elseif corB and corR then return "br", { x = x + hw, y = y + hh, w = w - hw, h = h - hh }, scr
    elseif nearL then return "left", { x = x, y = y, w = hw, h = h }, scr
    elseif nearR then return "right", { x = x + hw, y = y, w = w - hw, h = h }, scr
    elseif nearT then return "full", { x = x, y = y, w = w, h = h }, scr
    end
    return nil
end

function applyWindowRect(winId, rect, zone)
    if type(state) ~= "table" or not winId or type(rect) ~= "table" then return false end
    local r = getWinRect(winId)
    local old = rectCopy(r)
    r.x = math.floor(tonumber(rect.x) or r.x)
    r.y = math.floor(tonumber(rect.y) or r.y)
    r.w = math.max(sp(20), math.floor(tonumber(rect.w) or r.w))
    r.h = math.max(sp(20), math.floor(tonumber(rect.h) or r.h))
    if state.winMaximized then state.winMaximized = false end
    state.maximizedRestore = nil
    state.winSnapped = zone
    state.snapPreview = nil
    markRectDirty(old, 4)
    markWindowDirty(winId)
    markRectDirty(r, 4)
    markScreenDirty("all")
    return true
end

function snapWindowToZone(winId, zone, monitor)
    if type(state) ~= "table" then return false end
    local r = getWinRect(winId)
    local scr = monitor or windowMonitorAt(r.x + r.w / 2, r.y + r.h / 2) or (Screens and Screens.primary)
    if not scr then return false end
    local v = screenViewportRect(scr)
    local x, y, w, h = v.x, v.y, v.w, v.h
    if not isTermBridge and not ((pocket ~= nil) or pocketDevice) then
        local topPad = sp(28) + sp(2)
        local bottomPad = sp(44) + sp(2)
        if h - topPad - bottomPad >= sp(60) then
            y, h = y + topPad, h - topPad - bottomPad
        end
    end
    local hw, hh = math.floor(w / 2), math.floor(h / 2)
    local rect
    if zone == "left" then rect = { x = x, y = y, w = hw, h = h }
    elseif zone == "right" then rect = { x = x + hw, y = y, w = w - hw, h = h }
    elseif zone == "tl" then rect = { x = x, y = y, w = hw, h = hh }
    elseif zone == "tr" then rect = { x = x + hw, y = y, w = w - hw, h = hh }
    elseif zone == "bl" then rect = { x = x, y = y + hh, w = hw, h = h - hh }
    elseif zone == "br" then rect = { x = x + hw, y = y + hh, w = w - hw, h = h - hh }
    elseif zone == "top" then rect = { x = x, y = y, w = w, h = hh }
    elseif zone == "bottom" then rect = { x = x, y = y + hh, w = w, h = h - hh }
    else rect = { x = x, y = y, w = w, h = h }; zone = "full" end
    local ok = applyWindowRect(winId, rect, zone)
    if ok and type(saveUiConfig) == "function" then pcall(saveUiConfig, true) end
    return ok
end

function openWindowLayoutMenu(winId, gx, gy)
    if type(openCtxMenu) ~= "function" or type(state) ~= "table" then return false end
    local ru = Design.getLanguage() == "ru"
    local function item(lbl, zone)
        return { label = lbl, action = function() snapWindowToZone(winId, zone) end }
    end
    local items = {
        item(ru and "Левая половина" or "Left half", "left"),
        item(ru and "Правая половина" or "Right half", "right"),
        item(ru and "Левый верх" or "Top-left", "tl"),
        item(ru and "Правый верх" or "Top-right", "tr"),
        item(ru and "Левый низ" or "Bottom-left", "bl"),
        item(ru and "Правый низ" or "Bottom-right", "br"),
        item(ru and "Во весь экран" or "Fullscreen", "full"),
        { label = ru and "Развернуть / восстановить" or "Maximize / restore", action = function()
            state.activeWin = winId
            state.winMaximized = not state.winMaximized
            state.drag = nil
        end },
    }
    openCtxMenu((ru and "Раскладка окна" or "Window layout"), gx, gy, items)
    return true
end

function startWindowDragFromButton(winId, gx, gy)
    if type(state) ~= "table" then return false end
    if state.moveArm and state.moveArm.id == winId then
        state.moveArm = nil; state.drag = nil; state.snapPreview = nil
        return true
    end
    local r = getWinRect(winId)
    state.activeWin = winId
    state.winMaximized = false
    state.maximizedRestore = nil
    state.moveArm = { id = winId }
    local now = os.clock()
    state.drag = {
        mode = "move", id = winId, fromButton = true, moved = false,
        ox = (tonumber(gx) or r.x) - r.x, oy = (tonumber(gy) or r.y) - r.y,
        lastT = now, lastX = tonumber(gx) or r.x, lastY = tonumber(gy) or r.y,
        startGX = tonumber(gx) or r.x, startGY = tonumber(gy) or r.y,
    }
    return true
end

function handleMoveButtonClick(winId, ax, ay, localScreen)
    local vx = localScreen and (tonumber(localScreen.vx) or 0) or 0
    local vy = localScreen and (tonumber(localScreen.vy) or 0) or 0
    local gx, gy = (tonumber(ax) or 0) + vx, (tonumber(ay) or 0) + vy
    if (pocket ~= nil) or pocketDevice then return false end
    return startWindowDragFromButton(winId, gx, gy)
end

function cyclePocketWindowLayout(winId)
    if type(state) ~= "table" then return false end
    local order = { "full", "top", "bottom" }
    local cur = state.pocketWinLayout or "full"
    local idx = 1
    for i, v in ipairs(order) do if v == cur then idx = i break end end
    state.pocketWinLayout = order[(idx % #order) + 1]
    local scr = (Screens and Screens.primary) or nil
    if scr then
        local zone, rect = computeSnapTarget(scr.vx or 0, scr.vy or 0, true)
        applyWindowRect(winId or state.activeWin, rect, zone or "full")
        if type(saveUiConfig) == "function" then pcall(saveUiConfig, true) end
        return true
    end
    return false
end

function finishTwoClickMove(winId, gx, gy, targetScreen)
    if type(state) ~= "table" or not winId then return false end
    local r = getWinRect(winId)
    local zone, rect, scr = nil, nil, nil
    if (pocket ~= nil) or pocketDevice then
        scr = Screens and Screens.primary
        zone, rect = computeSnapTarget(gx, gy, true)
    else
        zone, rect, scr = computeSnapTarget(gx, gy, false)
    end
    if zone and rect then
        applyWindowRect(winId, rect, zone)
    else
        local mon = windowMonitorAt(gx, gy) or targetScreen or (Screens and Screens.primary)
        if mon then
            local v = screenViewportRect(mon)
            local newR = {
                x = clamp(math.floor(gx - r.w / 2), v.x, math.max(v.x, v.x + v.w - r.w)),
                y = clamp(math.floor(gy - r.h / 2), v.y, math.max(v.y, v.y + v.h - r.h)),
                w = math.min(r.w, v.w), h = math.min(r.h, v.h),
            }
            applyWindowRect(winId, newR, nil)
        end
    end
    state.moveArm = nil
    state.snapPreview = nil
    if type(saveUiConfig) == "function" then pcall(saveUiConfig, true) end
    return true
end

-- --- Окно приложения (chrome + ресайз + контент) ---
-- Окно рисуется в глобальных координатах; GPU-прокси сам сдвигает их в локальные
-- координаты текущего экрана и обрезает по границам его viewport.
function drawLayoutGlyph(kind, cx, cy, size, col)
    local h = math.max(5, math.floor(size / 2))
    local x0, y0 = math.floor(cx - h / 2), math.floor(cy - h / 2)
    drawBox(x0, y0, h, h, 1, col, false)
    if kind == "full" then return end
    local r, g, b = col[1], col[2], col[3]
    local inner = h - 2
    local half = math.max(1, math.floor(inner / 2))
    if kind == "left" then
        gpu.fillRect(disp, x0 + 1, y0 + 1, half, inner, r, g, b)
    elseif kind == "right" then
        gpu.fillRect(disp, x0 + 1 + half, y0 + 1, math.max(1, inner - half), inner, r, g, b)
    elseif kind == "tl" then
        gpu.fillRect(disp, x0 + 1, y0 + 1, half, half, r, g, b)
    elseif kind == "tr" then
        gpu.fillRect(disp, x0 + 1 + half, y0 + 1, math.max(1, inner - half), half, r, g, b)
    elseif kind == "bl" then
        gpu.fillRect(disp, x0 + 1, y0 + 1 + half, half, math.max(1, inner - half), r, g, b)
    elseif kind == "br" then
        gpu.fillRect(disp, x0 + 1 + half, y0 + 1 + half, math.max(1, inner - half), math.max(1, inner - half), r, g, b)
    end
end

function drawWindowFrame(th, winId, isActive, headH, dockMarginBottom, kbH)
    local r = getWinRect(winId)
    local maximized = isActive and state.winMaximized
    local wx, wy, ww, wh
    if maximized then
        local target = screenForWindow(winId)
        local tv = screenViewportRect(target)
        local gHead = sp(28)
        wx = tv.x + sp(6)
        wy = tv.y + gHead + sp(3)
        ww = tv.w - sp(12)
        local maxAvailH = tv.h - (gHead + sp(3)) - dockMarginBottom
            - (state.kbOpen and (kbH + sp(4)) or sp(4))
        wh = math.max(sp(50), maxAvailH)
    else
        wx, wy, ww, wh = r.x, r.y, r.w, r.h
    end
    local winHeadH = sp(24)

    drawBox(wx, wy, ww, wh, sp(11), th.panel, true)
    drawBox(wx, wy, ww, wh, sp(11), isActive and mixColor(th.line, th.accent, 0.45) or th.line, false)
    gpu.drawLine(disp, wx + 1, wy + winHeadH, wx + ww - 1, wy + winHeadH, th.line[1], th.line[2], th.line[3])

    local appInfo = getAppInfo(winId)
    local appTitle = Design.appLabel(winId)
    drawVectorIcon(appInfo.icon, wx + sp(14), wy + winHeadH / 2, sp(13),
        isActive and th.accent or th.muted, th.panel)
    local layoutKinds = { "left", "right", "tl", "tr", "full" }
    local lBtn = math.max(sp(12), math.min(sp(16), sp(18)))
    local lGap = 1
    local lTotal = #layoutKinds * (lBtn + lGap)
    drawLabel(clipTextToWidth(appTitle, math.max(sp(24), ww - sp(92) - lTotal - sp(6)), 10, "bold"), wx + sp(26), wy + sp(6),
        isActive and th.fg or th.muted, 10, "bold")

    -- Кнопки окна: тонкие иконки (— □ ×)
    local btnSize = sp(18)
    local btnY = wy + math.floor((winHeadH - btnSize) / 2)
    local closeX = wx + ww - sp(6) - btnSize
    local maxX = closeX - btnSize - sp(1)
    local minX = maxX - btnSize - sp(1)
    local moveX = minX - btnSize - sp(1)
    local iconCol = isActive and th.muted or mixColor(th.muted, th.line, 0.4)

    -- Кнопка перемещения ↔ в заголовке
    local armed = state.moveArm and state.moveArm.id == winId
    local mvCx, mvCy = moveX + btnSize / 2, btnY + btnSize / 2
    if armed then
        drawBox(moveX, btnY, btnSize, btnSize, sp(4), th.accent, true)
        iconCol = th.bg
    end
    drawSegment(mvCx - sp(4), mvCy, mvCx + sp(4), mvCy, armed and th.bg or (isActive and th.accent or th.muted), math.max(1, sp(1)))
    drawSegment(mvCx - sp(4), mvCy, mvCx - sp(2), mvCy - sp(2), armed and th.bg or (isActive and th.accent or th.muted), 1)
    drawSegment(mvCx - sp(4), mvCy, mvCx - sp(2), mvCy + sp(2), armed and th.bg or (isActive and th.accent or th.muted), 1)
    drawSegment(mvCx + sp(4), mvCy, mvCx + sp(2), mvCy - sp(2), armed and th.bg or (isActive and th.accent or th.muted), 1)
    drawSegment(mvCx + sp(4), mvCy, mvCx + sp(2), mvCy + sp(2), armed and th.bg or (isActive and th.accent or th.muted), 1)
    local mvZone = addZone(moveX, btnY, btnSize, btnSize, function(ax, ay)
        handleMoveButtonClick(winId, ax, ay, nil)
    end)
    if mvZone then mvZone.moveArmId = winId end
    -- Быстрые кнопки раскладки: ◧ ◨ ◰ ◳ □ (левая/правая половина, четверти, fullscreen)
    local layoutStartX = moveX - lTotal - sp(2)
    if layoutStartX > wx + sp(20) then
        local lY = btnY + math.floor((btnSize - lBtn) / 2)
        for li, kind in ipairs(layoutKinds) do
            local lx = layoutStartX + (li - 1) * (lBtn + lGap)
            local lActive = (state.winSnapped == kind)
            local lCol = lActive and th.accent or iconCol
            if lActive then drawBox(lx, lY, lBtn, lBtn, sp(3), th.card, true) end
            drawLayoutGlyph(kind, lx + lBtn / 2 + 0.5, lY + lBtn / 2 + 0.5, lBtn, lCol)
            local kindRef = kind
            addZone(lx, lY, lBtn, lBtn, function()
                snapWindowToZone(winId, kindRef)
                state.layoutMenu = nil
                state.drag = nil
                state.snapPreview = nil
            end)
        end
    end
    if armed then
        drawBox(wx + sp(2), wy + sp(2), ww - sp(4), winHeadH - sp(3), sp(4), th.accent, false)
    end

    local mcx, mcy = minX + btnSize / 2, btnY + btnSize / 2
    drawSegment(mcx - sp(4), mcy, mcx + sp(4), mcy, iconCol, 1)
    local xcx, xcy = maxX + btnSize / 2, btnY + btnSize / 2
    drawBox(xcx - sp(4), xcy - sp(4), sp(8), sp(8), sp(1), iconCol, false)
    local ccx, ccy = closeX + btnSize / 2, btnY + btnSize / 2
    drawSegment(ccx - sp(4), ccy - sp(4), ccx + sp(4), ccy + sp(4), iconCol, 1)
    drawSegment(ccx + sp(4), ccy - sp(4), ccx - sp(4), ccy + sp(4), iconCol, 1)

    renderWindowContent(th, wx, wy + winHeadH, ww, wh - winHeadH, winId, r, maximized)

    -- Ресайз-ручка и зоны (добавляются после контента, чтобы перехватывать край)
    if not maximized then
        local gripCol = mixColor(th.line, th.accent, 0.55)
        local gx, gy = wx + ww - sp(4), wy + wh - sp(4)
        for k = 0, 2 do
            drawSegment(gx - sp(3) - k * sp(3), gy - sp(2), gx - sp(1), gy - sp(4) - k * sp(3), gripCol, 1)
        end
        local corner = sp(15)
        addZone(wx + ww - corner, wy + wh - corner, corner, corner, function(cx, cy)
            startResize(winId, "corner", cx, cy)
        end)
        addZone(wx + ww - sp(5), wy + winHeadH, sp(5), wh - winHeadH - corner, function(cx, cy)
            startResize(winId, "right", cx, cy)
        end)
        addZone(wx + sp(2), wy + wh - sp(5), ww - corner - sp(2), sp(5), function(cx, cy)
            startResize(winId, "bottom", cx, cy)
        end)
    end

    if not isActive then
        -- Клик по фону окна поднимает его наверх; кнопки/ручка добавлены после и остаются доступны
        addZone(wx, wy, ww, wh, function()
            state.activeWin = winId
            state.minimized[winId] = nil
            raiseWindow(winId)
            state.helpOpen = false
        end)
    end
    -- Зоны кнопок окна (после raise-зоны, чтобы работали и у фонового окна)
    addZone(minX, btnY, btnSize, btnSize, function()
        state.activeWin = winId
        minimizeApp(winId)
        state.drag = nil
    end)
    addZone(maxX, btnY, btnSize, btnSize, function()
        state.activeWin = winId
        state.minimized[winId] = nil
        state.winMaximized = not state.winMaximized
        state.drag = nil
    end, function(ax, ay)
        openWindowLayoutMenu(winId, ax, ay)
    end)
    addZone(closeX, btnY, btnSize, btnSize, function()
        state.drag = nil
        if state.activeWin == winId then state.winMaximized = false end
        closeApp(winId)
    end)
end

-- --- Выбор обоев из папки images ---
listImageFiles = function()
    local files = {}
    local ok, list = pcall(fs.list, "images")
    if ok and type(list) == "table" then
        for _, name in ipairs(list) do
            local full = "images/" .. name
            if not fs.isDir(full) then
                local low = name:lower()
                if low:match("%.png$") or low:match("%.jpe?g$") or low:match("%.gif$") then
                    files[#files + 1] = { name = name, path = full }
                end
            end
        end
        table.sort(files, function(a, b) return foldText(a.name) < foldText(b.name) end)
    end
    return files
end

function renderImagePicker(th)
    if not state.imagePickerOpen then return end
    addZone(0, 0, W, H, function() state.imagePickerOpen = false end)
    local files = listImageFiles()
    local pw = math.min(W - sp(24), sp(220))
    local rows = math.min(#files + 1, 6)
    local ph = sp(38) + rows * sp(20) + sp(12)
    local px = math.floor((W - pw) / 2)
    local py = math.floor((H - ph) / 2)
    state.imagePickerSel = clamp(state.imagePickerSel or 1, 1, math.max(1, #files + 1))
    addZone(px, py, pw, ph, function() end)
    drawBox(px, py, pw, ph, sp(12), th.panel, true)
    drawBox(px, py, pw, ph, sp(12), th.accent, false)
    drawCenteredLabel(Design.t("pick_image"), px + pw / 2, py + sp(8), th.fg, 10, "bold")
    local entries = { { name = Design.t("image_default"), path = nil } }
    for _, f in ipairs(files) do entries[#entries + 1] = f end
    local top = math.max(1, state.imagePickerSel - rows + 1)
    for slot = 1, math.min(rows, #entries - top + 1) do
        local i = top + slot - 1
        local e = entries[i]
        local ry = py + sp(28) + (slot - 1) * sp(20)
        local sel = (i == state.imagePickerSel)
        drawBox(px + sp(8), ry, pw - sp(16), sp(18), sp(4), sel and th.card or th.panel, true)
        drawBox(px + sp(8), ry, pw - sp(16), sp(18), sp(4), sel and th.accent or th.line, false)
        drawLabel(clipTextToWidth(e.name, pw - sp(28), 9), px + sp(14), ry + sp(4), sel and th.accent or th.fg, 9)
        addZone(px + sp(8), ry, pw - sp(16), sp(18), function()
            state.wallpaperImage = e.path
            invalidateWallpaperCache()
            state.imagePickerOpen = false
            saveUiConfig()
        end)
    end
end

-- --- Пользовательский цвет акцента: компактная модальная форма HEX/RGB ---
function currentBaseAccentColor()
    local custom = state.accentColor and parseHexColor(state.accentColor)
    if custom then return custom end
    local acc = accents[state.accentIdx] or accents[1]
    return state.light and acc.light or acc.dark
end

function applyAccentColorDraft(baseCol)
    local field = state.accentPickerField
    if not field then
        state.accentPickerError = Design.t("invalid_hex")
        return false
    end
    baseCol = baseCol or currentBaseAccentColor()
    local draft = tostring(state.accentPickerDraft or "")
    if field == "hex" then
        local h = draft:gsub("%s", "")
        if h:sub(1, 1) ~= "#" then h = "#" .. h end
        local col = parseHexColor(h)
        if not col then
            state.accentPickerError = Design.t("invalid_hex")
            return false
        end
        state.accentColor = toHexColor(col[1], col[2], col[3]):lower()
    else
        local v = tonumber((draft:gsub("%s", "")))
        if not v or v ~= math.floor(v) or v < 0 or v > 255 then
            state.accentPickerError = Design.t("invalid_rgb")
            return false
        end
        local col = { baseCol[1], baseCol[2], baseCol[3] }
        if field == "r" then col[1] = v elseif field == "g" then col[2] = v else col[3] = v end
        state.accentColor = toHexColor(col[1], col[2], col[3]):lower()
    end
    state.accentPickerError = ""
    state.accentPickerOpen = false
    state.accentPickerField = nil
    state.accentPickerDraft = ""
    pcall(applyCustomPaletteColors)
    saveUiConfig()
    return true
end

function renderAccentColorPicker(th)
    if not state.accentPickerOpen then return end
    addZone(0, 0, W, H, function() state.accentPickerOpen = false end)
    local baseCol = currentBaseAccentColor()
    local field = state.accentPickerField
    local liveCol = liveColorFromDraft(baseCol, field, state.accentPickerDraft)
    local liveHex = toHexColor(liveCol[1], liveCol[2], liveCol[3]):lower()
    local pw = math.min(W - sp(24), sp(300))
    local ph = sp(142)
    local px = math.floor((W - pw) / 2)
    local py = math.floor((H - ph) / 2)
    addZone(px, py, pw, ph, function() end)
    drawBox(px, py, pw, ph, sp(8), th.panel, true)
    drawBox(px, py, pw, ph, sp(8), th.accent, false)
    drawLabel(Design.t("accent_custom_title"), px + sp(10), py + sp(8), th.accent, 9, "bold")
    drawLabel(clipTextToWidth(Design.t("accent_custom_hint"), pw - sp(20), 7),
        px + sp(10), py + sp(20), th.muted, 7)

    -- Квадрат-превью выбранного цвета
    local prevX, prevY = px + sp(10), py + sp(34)
    drawBox(prevX, prevY, sp(24), sp(24), sp(5), liveCol, true)
    drawBox(prevX, prevY, sp(24), sp(24), sp(5), th.fg, false)
    drawLabel(Design.t("color_preview"), prevX + sp(30), prevY + sp(8), th.muted, 7)

    local fieldY, fieldH = py + sp(68), sp(20)
    local function drawPickerField(id, label, x, w, val)
        local active = (state.accentPickerField == id)
        local txt = active and (state.accentPickerDraft .. "_") or val
        drawBox(x, fieldY, w, fieldH, sp(4), th.bg, true)
        drawBox(x, fieldY, w, fieldH, sp(4), active and th.accent or th.line, false)
        drawLabel(label, x + sp(4), fieldY + sp(6), th.muted, 7)
        drawLabel(clipTextToWidth(txt, w - measureLabelWidth(label, 7) - sp(12), 8),
            x + sp(4) + measureLabelWidth(label, 7) + sp(5), fieldY + sp(5),
            active and th.accent or th.fg, 8)
        addZone(x, fieldY, w, fieldH, function()
            state.accentPickerField = id
            state.accentPickerReplace = true
            state.accentPickerError = ""
            if id == "hex" then state.accentPickerDraft = liveHex
            elseif id == "r" then state.accentPickerDraft = tostring(liveCol[1])
            elseif id == "g" then state.accentPickerDraft = tostring(liveCol[2])
            else state.accentPickerDraft = tostring(liveCol[3]) end
        end)
    end
    local fx = px + sp(10)
    local hexW, rgbW = sp(70), sp(32)
    drawPickerField("hex", "HEX", fx, hexW, liveHex)
    local rx0 = fx + hexW + sp(4)
    drawPickerField("r", "R", rx0, rgbW, tostring(liveCol[1]))
    drawPickerField("g", "G", rx0 + (rgbW + sp(3)), rgbW, tostring(liveCol[2]))
    drawPickerField("b", "B", rx0 + (rgbW + sp(3)) * 2, rgbW, tostring(liveCol[3]))

    local btnH = sp(20)
    local applyW, cancelW = sp(58), sp(56)
    local btnY = py + ph - sp(29)
    local applyX = px + pw - sp(10) - applyW
    local cancelX = applyX - sp(4) - cancelW
    drawBox(cancelX, btnY, cancelW, btnH, sp(4), th.card, true)
    drawBox(cancelX, btnY, cancelW, btnH, sp(4), th.line, false)
    drawCenteredLabel(Design.t("color_cancel"), cancelX + cancelW / 2, btnY + sp(5), th.fg, 7)
    addZone(cancelX, btnY, cancelW, btnH, function() state.accentPickerOpen = false end)
    drawBox(applyX, btnY, applyW, btnH, sp(4), th.accent, true)
    drawBox(applyX, btnY, applyW, btnH, sp(4), th.accent, false)
    drawCenteredLabel(Design.t("menu_apply"), applyX + applyW / 2, btnY + sp(5), th.bg, 7, "bold")
    addZone(applyX, btnY, applyW, btnH, function() applyAccentColorDraft(baseCol) end)
    if state.accentPickerError ~= "" then
        drawLabel(clipTextToWidth(state.accentPickerError, pw - sp(20), 7),
            px + sp(10), fieldY + sp(25), th.accent, 7)
    end
end

-- --- Диалог Консоли: «Сохранить как приложение (ярлык)?» ---
function renderScriptPrompt(th)
    local pr = state.scriptPrompt
    if not pr then return end
    addZone(0, 0, W, H, function() end)
    local pw = math.min(W - sp(24), sp(300))
    local ph = sp(118)
    local px = math.floor((W - pw) / 2)
    local py = math.floor((H - ph) / 2)
    addZone(px, py, pw, ph, function() end)
    drawBox(px, py, pw, ph, sp(8), th.panel, true)
    drawBox(px, py, pw, ph, sp(8), th.accent, false)
    drawLabel(clipTextToWidth(Design.t("save_as_app_q"), pw - sp(20), 10, "bold"),
        px + sp(10), py + sp(8), th.accent, 10, "bold")
    drawLabel(clipTextToWidth(Design.format("save_as_app_desc", tostring(pr.name or pr.path or "")), pw - sp(20), 7),
        px + sp(10), py + sp(25), th.fg, 7)
    drawLabel(clipTextToWidth(tostring(pr.path or ""), pw - sp(20), 7),
        px + sp(10), py + sp(37), th.muted, 7)
    drawLabel(clipTextToWidth(Design.t("save_as_app_run_once"), pw - sp(20), 7),
        px + sp(10), py + sp(52), th.muted, 7)
    local btnH, btnW = sp(22), sp(74)
    local by = py + ph - sp(32)
    local noX = px + pw - sp(10) - btnW
    local yesX = noX - sp(6) - btnW
    drawBox(yesX, by, btnW, btnH, sp(5), th.accent, true)
    drawBox(yesX, by, btnW, btnH, sp(5), th.accent, false)
    drawCenteredLabel(Design.t("btn_yes"), yesX + btnW / 2, by + sp(6), th.bg, 9, "bold")
    addZone(yesX, by, btnW, btnH, function() resolveScriptPrompt(true) end)
    drawBox(noX, by, btnW, btnH, sp(5), th.card, true)
    drawBox(noX, by, btnW, btnH, sp(5), th.line, false)
    drawCenteredLabel(Design.t("btn_no"), noX + btnW / 2, by + sp(6), th.fg, 9)
    addZone(noX, by, btnW, btnH, function() resolveScriptPrompt(false) end)
end

-- --- Полноэкранный видеоплеер ---
function renderVideoFullscreen(th)
    if not state.video.fullscreen then return false end
    local localActive = MediaPlayer and MediaPlayer.localIsActive and MediaPlayer.localIsActive()
    if state.activeWin ~= "video" or (not player and not localActive) then
        state.video.fullscreen = false
        return false
    end
    if localActive then
        local L = MediaPlayer.localState()
        gpu.fillRect(disp, 0, 0, W, H, 0, 0, 0)
        local barH = sp(24)
        local areaH = H - barH
        if L.kind == "frames" or L.kind == "animation" then
            local img = MediaPlayer.localFrameImage()
            if type(img) == "table" and #img > 0 then
                local rows, cols = #img, 0
                for i = 1, #img do
                    if type(img[i]) == "table" and #img[i] > cols then cols = #img[i] end
                end
                if rows > 0 and cols > 0 then
                    local cell = math.max(1, math.floor(math.min(W / cols, areaH / rows)))
                    local dw, dh = cell * cols, cell * rows
                    local ox, oy = math.floor((W - dw) / 2), math.floor((areaH - dh) / 2)
                    for y = 1, rows do
                        local row = img[y]
                        if type(row) == "table" then
                            for x = 1, #row do
                                local col = MediaPlayer.imageColor(row[x])
                                if col then
                                    local px, py = ox + (x - 1) * cell, oy + (y - 1) * cell
                                    if px >= 0 and py >= 0 and px + cell <= W and py + cell <= areaH then
                                        pcall(gpu.fillRect, disp, px, py, cell, cell, col[1], col[2], col[3])
                                    end
                                end
                            end
                        end
                    end
                end
            end
        elseif L.kind == "audio" then
            drawCenteredLabel(Design.t("video_local_audio"), W / 2, areaH / 2 - sp(8), th.muted, 12, "bold")
        end
        local by = H - barH
        gpu.fillRect(disp, 0, by, W, barH, th.panel[1], th.panel[2], th.panel[3])
        local lbl = (L.status == "playing") and Design.t("video_pause") or Design.t("video_play")
        drawLabel(lbl, sp(8), by + sp(7), th.accent, 9, "bold")
        addZone(sp(4), by, sp(58), barH, function() MediaPlayer.localToggle() end)
        drawLabel(Design.t("video_stop"), sp(68), by + sp(7), th.fg, 9, "bold")
        addZone(sp(62), by, sp(46), barH, function() MediaPlayer.localStop() end)
        local info = tostring(L.title or "") .. "  [" .. tostring(L.status or "") .. "]"
        drawLabel(clipTextToWidth(info, math.max(sp(40), W - sp(160)), 8), sp(118), by + sp(8), th.muted, 8)
        drawLabel(Design.t("video_fullscreen_hint"), sp(8), by - sp(14), th.muted, 7)
        return true
    end
    local ps = player.state
    gpu.fillRect(disp, 0, 0, W, H, 0, 0, 0)
    if ps.frameData then
        pcall(player.draw, gpu, disp, 0, 0, W, H)
    else
        drawCenteredLabel(Design.t("video_buffering"), W / 2, H / 2 - sp(8), th.muted, 12)
    end
    -- Нижняя панель управления
    local barH = sp(24)
    local by = H - barH
    gpu.fillRect(disp, 0, by, W, barH, th.panel[1], th.panel[2], th.panel[3])
    local btn = ps.status == "playing" and Design.t("video_pause") or Design.t("video_play")
    drawLabel(btn, sp(8), by + sp(7), th.accent, 9, "bold")
    addZone(sp(4), by, sp(50), barH, function() pcall(player.toggle) end)
    local via = (Player and Player.formatTime) or (player.formatTime) or function(t) return string.format("%d:%02d", math.floor(t/60), math.floor(t%60)) end
    local tTxt = via(ps.time or 0) .. " / " .. via(ps.duration or 0)
    local tw = measureLabelWidth(tTxt, 8)
    drawLabel(tTxt, W - tw - sp(8), by + sp(8), th.muted, 8)
    local trackX, trackW = sp(64), W - sp(64) - tw - sp(18)
    drawBox(trackX, by + sp(11), trackW, sp(4), sp(2), th.bg, true)
    local dur = ps.duration or 0
    local ratio = dur > 0 and clamp((ps.time or 0) / dur, 0, 1) or 0
    drawBox(trackX, by + sp(11), math.max(sp(2), math.floor(trackW * ratio)), sp(4), sp(2), th.accent, true)
    addZone(trackX, by, trackW, barH, function(cx)
        if dur > 0 then pcall(player.seek, clamp((cx - trackX) / math.max(1, trackW), 0, 1) * dur) end
    end)
    drawLabel(Design.t("video_fullscreen_hint"), sp(8), by - sp(14), th.muted, 7)
    return true
end

-- ===== Единый Top Bar и popup громкости =====

-- Есть ли подключённый динамик (HQ Speakers / speaker) — все вызовы в pcall
function hasAnySpeaker()
    if type(Modules) == "table" and type(Modules.speakerInfo) == "function" then
        local ok, name = pcall(Modules.speakerInfo)
        if ok and name then return true end
    end
    if type(peripheral) == "table" and type(peripheral.find) == "function" then
        local ok, found = pcall(peripheral.find, "speaker")
        if ok and found ~= nil then return true end
    end
    return false
end

-- Иконка динамика (обычная или перечёркнутая); bgCol нужен для «дырки» иконки volume
function drawSpeakerGlyph(cx, cy, size, th, muted, bgCol, slashCol)
    local col = muted and th.muted or th.fg
    drawVectorIcon("volume", cx, cy, size, col, bgCol or th.bg)
    if muted then
        local r = size * 0.52
        drawSegment(cx - r * 0.72, cy - r * 0.72, cx + r * 0.72, cy + r * 0.72,
            slashCol or th.muted, math.max(1, math.floor(sp(2))))
    end
end

function volumePctFromX(x, trackX, trackW)
    local vx = tonumber(x) or trackX
    local ratio = clamp((vx - trackX) / math.max(1, trackW), 0, 1)
    return math.floor(ratio * 100 + 0.5)
end

-- Универсальная верхняя панель: рисуется в lockscreen, на рабочем столе,
-- поверх окон и в меню «Пуск». opts.idle = true на экране блокировки.
function drawTopBar(th, opts)
    opts = opts or {}
    local online = hasOnlineModemNow()
    local batPct = getBatteryPct()
    local pctTxt = string.format("%d%%", math.floor(batPct + 0.5))
    local pctW = measureLabelWidth(pctTxt, 10)
    local pctX = W - sp(12) - pctW
    if state.showBatteryPct then
        drawLabel(pctTxt, pctX, sp(8), th.fg, 10)
    else
        pctX = W - sp(12)
    end
    local batW, batH = sp(19), sp(11)
    local batX = pctX - sp(7) - batW
    local batY = sp(9)
    drawBatteryIcon(batX, batY, batW, batH, batPct, th)

    local stTxt = Design.t(online and "status_online" or "status_offline")
    local stW = measureLabelWidth(stTxt, 9)
    local wifiD = sp(15)
    local stX = batX - sp(9) - stW
    local wifiX = stX - sp(4) - wifiD
    local wifiCol = online and th.accent or th.muted
    drawVectorIcon(online and "wifi" or "wifiOff", wifiX + wifiD / 2, sp(14), sp(15), wifiCol, th.bg)
    drawLabel(stTxt, stX, sp(8), online and th.fg or th.muted, 9)

    -- Мини-виджет фонового аудиоплеера (иконка + Play/Pause по клику)
    local volD = sp(15)
    local volX = wifiX - sp(6) - volD
    do
        local aa = type(state) == "table" and state.audioApp or nil
        if type(aa) == "table" and aa.name and (aa.status == "playing" or aa.status == "paused") then
            local wW = sp(62)
            local wH = sp(18)
            local wX = volX - sp(7) - wW
            local wY = sp(5)
            if wX > sp(170) then
                drawBox(wX, wY, wW, wH, sp(5), th.panel, true)
                drawBox(wX, wY, wW, wH, sp(5), aa.status == "playing" and th.accent or th.line, false)
                if Icons and Icons.draw then Icons.draw("audio", wX + sp(9), wY + wH / 2, sp(11), th.accent, th.panel) end
                local stToken = (aa.status == "playing") and "||" or ">"
                drawLabel(clipTextToWidth(stToken .. " " .. tostring(aa.name), wW - sp(20), 6), wX + sp(17), wY + sp(6), th.fg, 6)
                addZone(wX, wY, wW, wH, function() AudioApp.toggle() end)
            end
        end
    end
    local volCx, volCy = volX + volD / 2, sp(14)
    local hasSpk = hasAnySpeaker()
    local muted = (not hasSpk) or (state.soundOn == false)
    local dangerCol = state.light and { 190, 40, 40 } or { 239, 68, 68 }
    if Icons and Icons.volumeTerm then
        local sv = clamp(math.floor(tonumber(state.soundVolume) or 100), 0, 100)
        local ico = Icons.volumeTerm(sv, muted, hasSpk)
        if Icons.drawGpu and Icons.hasSprite(ico) then
            Icons.drawGpu(ico, volCx, volCy, volD, (not hasSpk) and dangerCol or th.muted, th.bg)
        else
            drawSpeakerGlyph(volCx, volCy, volD, th, muted, th.bg, (not hasSpk) and dangerCol or th.muted)
        end
    else
        drawSpeakerGlyph(volCx, volCy, volD, th, muted, th.bg, (not hasSpk) and dangerCol or th.muted)
    end
    addZone(volX - sp(2), sp(3), volD + sp(4), sp(22), function()
        state.volumeOpen = not state.volumeOpen
        state.volumeDrag = nil
    end, function()
        if hasAnySpeaker() then
            state.soundOn = (state.soundOn == false)
            saveUiConfig()
        end
    end)

    if not state.volumeOpen then return end

    -- Компактный popup с горизонтальным ползунком громкости 0..100%
    local popW = sp(146)
    local popX = clamp(volX - sp(36), sp(8), math.max(sp(8), W - popW - sp(8)))
    local popY = sp(30)
    local popH = hasSpk and sp(32) or sp(46)
    if popY + popH > H - sp(2) then popH = math.max(sp(24), H - popY - sp(2)) end
    drawBox(popX, popY, popW, popH, sp(6), th.panel, true)
    drawBox(popX, popY, popW, popH, sp(6), hasSpk and th.accent or th.line, false)

    -- Кнопка Mute (иконка динамика внутри popup)
    local sIconD = sp(13)
    local sIconCx, sIconCy = popX + sp(14), popY + sp(14)
    local spkMuted = (not hasSpk) or (state.soundOn == false)
    drawSpeakerGlyph(sIconCx, sIconCy, sIconD, th, spkMuted, th.panel,
        (not hasSpk) and dangerCol or th.muted)
    addZone(popX + sp(2), popY + sp(2), sp(22), sp(24), function()
        if hasSpk then
            state.soundOn = (state.soundOn == false)
            saveUiConfig()
        end
    end)

    local vol = clamp(math.floor((tonumber(state.soundVolume) or 100) + 0.5), 0, 100)
    local trackX = popX + sp(30)
    local trackW = math.max(sp(30), popW - sp(42))
    local trackY = popY + sp(12)
    local trackH = sp(4)
    local ratio = vol / 100
    local trackCol = hasSpk and mixColor(th.line, th.muted, 0.5) or mixColor(th.bg, th.muted, 0.35)
    local fillCol = hasSpk and th.accent or trackCol
    drawBox(trackX, trackY, trackW, trackH, math.floor(trackH / 2), trackCol, true)
    local fillW = math.floor(trackW * ratio + 0.5)
    if fillW > 0 then
        drawBox(trackX, trackY, math.max(trackH, fillW), trackH, math.floor(trackH / 2), fillCol, true)
    end
    local thumbD = sp(10)
    local trackCy = trackY + trackH / 2
    local tx = clamp(trackX + math.floor(trackW * ratio + 0.5), trackX, trackX + trackW)
    local ringCol = hasSpk and { 32, 26, 24 } or mixColor(th.line, th.bg, 0.3)
    drawBox(tx - thumbD / 2, trackCy - thumbD / 2, thumbD, thumbD, math.floor(thumbD / 2), ringCol, true)
    local innerD = math.max(sp(4), thumbD - sp(3))
    drawBox(tx - innerD / 2, trackCy - innerD / 2, innerD, innerD, math.floor(innerD / 2), fillCol, true)

    if hasSpk then
        local pctTxt = tostring(vol) .. "%"
        drawLabel(pctTxt, popX + popW - sp(10) - measureLabelWidth(pctTxt, 7), popY + sp(20),
            th.accent, 7, "bold")
        addZone(trackX - sp(5), popY + sp(4), trackW + sp(10), sp(18), function(clickX)
            state.soundVolume = volumePctFromX(clickX, trackX, trackW)
            saveUiConfig()
            state.volumeDrag = { trackX = trackX, trackW = trackW, lastT = os.clock() }
        end)
    else
        addZone(trackX - sp(5), popY + sp(4), trackW + sp(10), sp(18), function() end)
        local hintTxt = Design.t("sound_no_speaker")
        drawLabel(clipTextToWidth(hintTxt, popW - sp(14), 7), popX + sp(8), popY + sp(31),
            dangerCol, 7, "bold")
    end
end

-- Переключение режима отрисовки: локальный экран (обои/статус-бар/док) или
-- глобальное пространство (окна/иконки) с трансляцией и клиппингом по viewport.
function applyLocalScreenMode(screenObj)
    local sw = tonumber(W) or 492
    local sh = tonumber(H) or 328
    GPUView.active = true
    GPUView.ox, GPUView.oy = 0, 0
    GPUView.clipX1, GPUView.clipY1 = 0, 0
    GPUView.clipX2, GPUView.clipY2 = sw, sh
    ZoneOffsetX = screenObj and (tonumber(screenObj.vx) or 0) or 0
    ZoneOffsetY = screenObj and (tonumber(screenObj.vy) or 0) or 0
    if screenObj then
        scale = tonumber(screenObj.scale) or scale
        isPocket = screenObj.isPocket == true
    end
end

function applyGlobalVirtualMode(screenObj)
    local sw = tonumber(W) or 492
    local sh = tonumber(H) or 328
    GPUView.active = true
    GPUView.ox = screenObj and (tonumber(screenObj.vx) or 0) or 0
    GPUView.oy = screenObj and (tonumber(screenObj.vy) or 0) or 0
    GPUView.clipX1, GPUView.clipY1 = 0, 0
    GPUView.clipX2, GPUView.clipY2 = sw, sh
    ZoneOffsetX, ZoneOffsetY = 0, 0
    scale = (type(Screens) == "table" and tonumber(Screens.uiScale)) or scale
    isPocket = (type(Screens) == "table" and Screens.uiPocket == true) or false
end

local function secondaryClockLeftSide(screenObj)
    local primary = type(Screens) == "table" and Screens.primary or nil
    if not primary or not screenObj or screenObj == primary then return false end
    local sdx, pdx = tonumber(screenObj.dx), tonumber(primary.dx)
    if sdx and pdx then return sdx < pdx end
    local sv = screenViewportRect(screenObj)
    local pv = screenViewportRect(primary)
    return (sv.x + sv.w) <= pv.x
end

-- Компактные часы второстепенного экрана: без логотипа/сети/звука/батареи,
-- в верхнем углу с ориентацией от центра (левый экран -> слева, остальные -> справа).
function drawSecondaryClock(th, screenObj, timeStr)
    timeStr = tostring(timeStr or sharedClockText())
    local sz = 10
    local txtW = measureLabelWidth(timeStr, sz, "bold")
    local padX = sp(8)
    local dot = math.max(2, sp(4))
    local dotGap = sp(5)
    local boxH = sp(20)
    local boxW = padX * 2 + dot + dotGap + txtW
    local margin = sp(8)
    local x = secondaryClockLeftSide(screenObj) and margin or math.max(margin, W - margin - boxW)
    local y = sp(8)
    drawBox(x, y, boxW, boxH, math.floor(boxH / 2), th.panel, true)
    drawBox(x, y, boxW, boxH, math.floor(boxH / 2), th.line, false)
    local dotX = x + padX
    drawBox(dotX, y + math.floor((boxH - dot) / 2), dot, dot, math.floor(dot / 2), th.accent, true)
    drawLabel(timeStr, dotX + dot + dotGap, y + sp(4), th.fg, sz, "bold")
end

function renderDesktopFrame()
    hitZones = {}
    textTrace = {}
    local renderRole = currentRenderRole or "primary"
    local screenObj = currentRenderDisplay
    if not screenObj and type(Screens) == "table" and type(Screens.byRole) == "table" then
        screenObj = Screens.byRole[renderRole]
    end
    if not screenObj and type(Screens) == "table" then screenObj = Screens.primary end
    local isPrimary = (type(Screens) == "table" and screenObj ~= nil and screenObj == Screens.primary) or (not screenObj and renderRole == "primary")
    local th = getTheme()
    -- Инвариант: полноэкранный режим бывает только у активного окна «Видео»
    if state.video.fullscreen and state.activeWin ~= "video" then
        state.video.fullscreen = false
    end

    applyLocalScreenMode(screenObj)
    gpu.clear(disp, th.bg[1], th.bg[2], th.bg[3])
    local bgDone = false
    if state.wallpaperImage and not isTermBridge and gpuModeEnabled() then
        bgDone = drawWallpaperImage()
    end
    if not bgDone then
        drawWallpaper(th)
    end

    -- 8.1 Экран блокировки / статус-бар: полный статус-бар только на primary,
    -- на secondary — компактные часы в верхнем углу.
    local headH = sp(28)
    local idle = (state.activeWin == nil) and not state.startOpen
    local timeStr = sharedClockText()
    local clockRaised = (state.activeWin ~= nil) or state.startOpen
    if isPrimary then
        if idle then
            -- Экран блокировки: крупные игровые часы и день; статус рисует единый drawTopBar ниже.
            local lockTime = sharedGameClockText()
            local clockY = math.floor(H * 0.30)
            drawClockDigits(lockTime, W / 2, clockY, th.fg)
            if state.showDate then
                drawCenteredLabel(gameDayText(), W / 2, clockY + sp(72), th.muted, 12)
            end
        else
            local badgeS = sp(24)
            local badgeX, badgeY = sp(11), sp(3)
            drawBox(badgeX, badgeY, badgeS, badgeS, sp(6), th.card, true)
            drawBox(badgeX, badgeY, badgeS, badgeS, sp(6), mixColor(th.line, th.card, 0.35), false)
            drawAxisMark(badgeX + badgeS / 2, badgeY + badgeS / 2, badgeS * 0.88, th.accent)
            local brandX = badgeX + badgeS + sp(8)
            drawLabel("Axis", brandX, sp(8), th.fg, 11, "bold")
            local brandW = measureLabelWidth("Axis", 11, "bold")
            drawLabel(tostring(releaseInfo.version), brandX + brandW + sp(4), sp(8), th.accent, 11, "bold")

            if clockRaised and not isPocket then
                local pillW = state.use24h and sp(56) or sp(72)
                local pillH = sp(20)
                local pillX = math.floor((W - pillW) / 2)
                local pillY = sp(5)
                drawBox(pillX, pillY, pillW, pillH, math.floor(pillH / 2), th.panel, true)
                drawBox(pillX, pillY, pillW, pillH, math.floor(pillH / 2), th.line, false)
                drawCenteredLabel(timeStr, W / 2, pillY + sp(4), th.fg, 10)
            elseif clockRaised and isPocket then
                drawCenteredLabel(timeStr, W * 0.56, sp(8), th.fg, 9)
            end
        end
    end

    -- 8.2/8.4 Иконки и окна: единое глобальное виртуальное пространство,
    -- рисуем только пересекающиеся с viewport текущего экрана части.
    if not state.video.fullscreen then
        applyGlobalVirtualMode(screenObj)
        renderDesktopShortcuts(th, headH)
        local active = state.activeWin
        local order = {}
        for _, id in ipairs(state.openWins) do
            if not state.minimized[id] then order[#order + 1] = id end
        end
        local maxActive = active and state.winMaximized and not state.minimized[active]
        local maxTarget = maxActive and screenForWindow(active) or nil
        if maxActive then order = { active } end
        local filtered = {}
        local view = screenViewportRect(screenObj)
        for _, id in ipairs(order) do
            local include = false
            if maxActive and id == active then
                include = (maxTarget == screenObj)
            else
                local r = state.winRects and state.winRects[id]
                include = type(r) == "table" and rectsIntersect(r, view)
            end
            if include then filtered[#filtered + 1] = id end
        end
        local gDockMargin = sp(44)
        local gKbH = (state.kbOpen and canUseScreenKeyboard()) and math.floor(H * 0.36) or 0
        for _, id in ipairs(filtered) do
            if id ~= active then drawWindowFrame(th, id, false, headH, gDockMargin, gKbH) end
        end
        if active and not state.minimized[active] then
            local includeActive = false
            if maxActive then
                includeActive = (maxTarget == screenObj)
            else
                local r = state.winRects and state.winRects[active]
                includeActive = type(r) == "table" and rectsIntersect(r, view)
            end
            if includeActive then drawWindowFrame(th, active, true, headH, gDockMargin, gKbH) end
        end
    end

    -- 8.5/8.6 Полноэкранное видео, док, меню «Пуск», клавиатура и модалки — локально
    applyLocalScreenMode(screenObj)
    if not isPrimary and not state.video.fullscreen then
        -- Компактные часы secondary поверх рабочего стола/окон (как статус-бар primary)
        drawSecondaryClock(th, screenObj, timeStr)
    end
    local dockMarginBottom = sp(44)
    local kbH = (state.kbOpen and canUseScreenKeyboard()) and math.floor(H * 0.36) or 0
    local kbY = H - dockMarginBottom - kbH - sp(2)
    if state.video.fullscreen and state.activeWin == "video" and player then
        renderVideoFullscreen(th)
    end

    if isPrimary then
        -- 8.5 Док и меню «Пуск» (в полноэкранном видео скрыты)
        if not state.video.fullscreen then
            local dockBottom = H - sp(6)
            if state.startOpen then
                renderLauncher(th, headH, dockBottom)
            else
                renderDock(th, dockBottom)
            end

            -- Экранная клавиатура рисуется ПОВЕРХ лаунчера и окон
            if state.kbOpen and canUseScreenKeyboard() then
                renderVirtualKeyboard(th, kbY, kbH)
            end

            -- 8.7 Контекстное меню, выбор обоев
            if state.context then
                renderContextMenu(th)
            end
            if state.imagePickerOpen then
                renderImagePicker(th)
            end
        end

        -- Единый Top Bar поверх всех состояний (lockscreen/рабочий стол/окна/меню «Пуск»).
        -- Клик вне открытого popup громкости закрывает его (зона добавляется после окон/лаунчера).
        if state.volumeOpen then
            addZone(0, 0, W, H, function()
                state.volumeOpen = false
                if state.volumeDrag then
                    state.volumeDrag = nil
                    saveUiConfig()
                end
            end)
        end
        drawTopBar(th, { idle = idle })

        -- Кнопка помощи «?» (на экране блокировки не показывается)
        if (not isPocket or W > 300) and not state.video.fullscreen and not idle then
            local hBtnD = sp(20)
            local hBtnX = W - sp(10) - hBtnD
            local hBtnY = H - sp(10) - hBtnD
            drawBox(hBtnX, hBtnY, hBtnD, hBtnD, math.floor(hBtnD / 2), state.helpOpen and th.accent or th.panel, true)
            drawBox(hBtnX, hBtnY, hBtnD, hBtnD, math.floor(hBtnD / 2), state.helpOpen and th.accent or th.line, false)
            drawCenteredLabel("?", hBtnX + hBtnD / 2, hBtnY + sp(4), state.helpOpen and th.bg or th.muted, 10, "bold")
            addZone(hBtnX, hBtnY, hBtnD, hBtnD, function() state.helpOpen = not state.helpOpen end)
        end

        if state.helpOpen then
            renderHelpOverlay(th)
        end

        if state.accentPickerOpen then
            renderAccentColorPicker(th)
        end
        if state.scriptPrompt then
            renderScriptPrompt(th)
        end
        if state.runOpen then
            renderRunOverlay(th)
        end
        -- Системные toast-уведомления (приглашения Chess приходят даже при закрытом окне)
        if #getNotifications() > 0 then
            renderNotificationsGpu(th)
        end
    end

    -- Подсветка зоны привязки при перетаскивании/переносе окна
    if state.snapPreview and state.snapPreview.rect then
        local pr = state.snapPreview.rect
        drawBox(pr.x, pr.y, pr.w, pr.h, sp(6), { 255, 80, 0 }, false)
        drawBox(pr.x + sp(2), pr.y + sp(2), math.max(1, pr.w - sp(4)), math.max(1, pr.h - sp(4)), sp(4), { 255, 80, 0 }, false)
    end
    -- Identify: карточка с номером экрана поверх всех окон (3 секунды)
    if screenIdentifyActive then
        if screenIdentifyActive() then drawIdentifyCard(th, renderRole) end
    end

    gpu.updateDisplay(disp)
end

-- Независимый рендер одного GPU-экрана: свой gpu-объект, display handle, разрешение и масштаб.
local function renderDisplayTarget(obj)
    if not obj or obj.kind ~= "gpu" then return end
    local savedDisp = disp
    local savedW, savedH, savedBlocksW, savedBlocksH = W, H, blocksW, blocksH
    local savedScale, savedTermBridge, savedPocket = scale, isTermBridge, isPocket
    local savedRole = currentRenderRole
    local savedScreen = currentRenderDisplay
    local savedZones, savedTrace = hitZones, textTrace
    local savedZoneX, savedZoneY = ZoneOffsetX, ZoneOffsetY
    local savedView = {
        raw = GPUView.raw, active = GPUView.active,
        ox = GPUView.ox, oy = GPUView.oy,
        clipX1 = GPUView.clipX1, clipY1 = GPUView.clipY1,
        clipX2 = GPUView.clipX2, clipY2 = GPUView.clipY2,
    }
    local ok, err = pcall(function()
        disp = obj.disp
        W, H = tonumber(obj.W) or W, tonumber(obj.H) or H
        blocksW = tonumber(obj.blocksW) or math.max(1, math.floor(W / 164))
        blocksH = tonumber(obj.blocksH) or math.max(1, math.floor(H / 164))
        scale = obj.scale or (obj.isPocket
            and math.max(0.32, math.min(W / 492, H / 328))
            or math.max(0.60, math.min(W / 492, H / 328)))
        isTermBridge = false
        isPocket = obj.isPocket ~= nil and obj.isPocket == true or ((W <= 280) or (H <= 220))
        currentRenderRole = obj.role or "primary"
        currentRenderDisplay = obj
        GPUView.raw = obj.gpu or rawGpu or GPUView.raw
        hitZones = {}
        textTrace = {}
        renderDesktopFrame()
        screenZones[obj.role] = hitZones
        -- Собственный буфер-метаданные экрана (не общий с другими GPU)
        obj.buffer = obj.buffer or {}
        obj.buffer.width, obj.buffer.height = W, H
        obj.buffer.gpu, obj.buffer.disp = GPUView.raw, disp
        obj.buffer.vx, obj.buffer.vy = obj.vx or 0, obj.vy or 0
        obj.buffer.vw, obj.buffer.vh = obj.vw or W, obj.vh or H
        obj.buffer.frames = (tonumber(obj.buffer.frames) or 0) + 1
        obj.buffer.lastError = nil
    end)
    disp = savedDisp
    W, H, blocksW, blocksH = savedW, savedH, savedBlocksW, savedBlocksH
    scale, isTermBridge, isPocket = savedScale, savedTermBridge, savedPocket
    currentRenderRole = savedRole
    currentRenderDisplay = savedScreen
    hitZones, textTrace = savedZones, savedTrace
    ZoneOffsetX, ZoneOffsetY = savedZoneX, savedZoneY
    GPUView.raw = savedView.raw
    GPUView.active = savedView.active
    GPUView.ox, GPUView.oy = savedView.ox, savedView.oy
    GPUView.clipX1, GPUView.clipY1 = savedView.clipX1, savedView.clipY1
    GPUView.clipX2, GPUView.clipY2 = savedView.clipX2, savedView.clipY2
    if ok then
        state.screenLastError = nil
    else
        state.screenLastError = tostring(err)
        if obj.buffer then obj.buffer.lastError = tostring(err) end
    end
end

-- Выполнить fn в контексте конкретного GPU-экрана в глобальном режиме (для diff-видео)
function withScreenRenderContext(obj, fn)
    if not obj or obj.kind ~= "gpu" or type(fn) ~= "function" then return false, "bad context" end
    local savedDisp = disp
    local savedW, savedH, savedBlocksW, savedBlocksH = W, H, blocksW, blocksH
    local savedScale, savedTermBridge, savedPocket = scale, isTermBridge, isPocket
    local savedRole, savedScreen = currentRenderRole, currentRenderDisplay
    local savedZones, savedTrace = hitZones, textTrace
    local savedZoneX, savedZoneY = ZoneOffsetX, ZoneOffsetY
    local savedView = {
        raw = GPUView.raw, active = GPUView.active,
        ox = GPUView.ox, oy = GPUView.oy,
        clipX1 = GPUView.clipX1, clipY1 = GPUView.clipY1,
        clipX2 = GPUView.clipX2, clipY2 = GPUView.clipY2,
    }
    disp = obj.disp
    W, H = tonumber(obj.W) or W, tonumber(obj.H) or H
    blocksW = tonumber(obj.blocksW) or math.max(1, math.floor(W / 164))
    blocksH = tonumber(obj.blocksH) or math.max(1, math.floor(H / 164))
    scale = obj.scale or scale
    isTermBridge = false
    isPocket = obj.isPocket == true
    currentRenderRole = obj.role or "primary"
    currentRenderDisplay = obj
    GPUView.raw = obj.gpu or rawGpu or GPUView.raw
    hitZones = {}
    textTrace = {}
    applyGlobalVirtualMode(obj)
    local ok, res = pcall(fn)
    disp = savedDisp
    W, H, blocksW, blocksH = savedW, savedH, savedBlocksW, savedBlocksH
    scale, isTermBridge, isPocket = savedScale, savedTermBridge, savedPocket
    currentRenderRole, currentRenderDisplay = savedRole, savedScreen
    hitZones, textTrace = savedZones, savedTrace
    ZoneOffsetX, ZoneOffsetY = savedZoneX, savedZoneY
    GPUView.raw = savedView.raw
    GPUView.active = savedView.active
    GPUView.ox, GPUView.oy = savedView.ox, savedView.oy
    GPUView.clipX1, GPUView.clipY1 = savedView.clipX1, savedView.clipY1
    GPUView.clipX2, GPUView.clipY2 = savedView.clipX2, savedView.clipY2
    if not ok then state.screenLastError = tostring(res) end
    return ok, res
end

function renderAllScreens()
    if not Screens.initialized then
        pcall(refreshScreens)
    end
    _frameDrawCalls = 0
    local mainObj = Screens.main
    local _frameStartTerm = (TermBackend and TermBackend.drawCalls) or 0
    if not mainObj then
        state.currentRenderSerial = (tonumber(state.currentRenderSerial) or 0) + 1
        if isTermBridge then renderTermFrame() else renderDesktopFrame() end
        return
    end
    -- Терминальный backend: native term и/или несколько внешних monitor (без вызовов gpu.*)
    if isTermBridge or mainObj.kind == "term" then
        state.currentRenderSerial = (tonumber(state.currentRenderSerial) or 0) + 1
        if type(state.screenDirty) ~= "table" then state.screenDirty = {} end
        if not Screens.renderedRoles then Screens.renderedRoles = {} end
        for _, obj in ipairs(Screens.displays or {}) do
            if obj.kind == "term" then
                Screens.renderedRoles[obj.role] = true
                currentRenderRole = obj.role or "primary"
                currentRenderDisplay = obj
                W, H = tonumber(obj.W) or W, tonumber(obj.H) or H
                blocksW = tonumber(obj.blocksW) or blocksW
                blocksH = tonumber(obj.blocksH) or blocksH
                scale = obj.scale or scale
                isPocket = obj.isPocket == true
                GPUView.raw = nil
                GPUView.active = false
                ZoneOffsetX, ZoneOffsetY = tonumber(obj.vx) or 0, tonumber(obj.vy) or 0
                hitZones, textTrace = {}, {}
                if obj.surf and TermBackend then TermBackend:setActive(obj.surf) end
                renderTermFrame()
                screenZones[obj.role] = hitZones
                state.screenDirty[obj.role] = false
            end
        end
        local prim = Screens.primary or mainObj
        if prim then
            local mainRole = prim.role or "primary"
            currentRenderRole, currentRenderDisplay = mainRole, prim
            W, H = tonumber(prim.W) or W, tonumber(prim.H) or H
            blocksW = tonumber(prim.blocksW) or blocksW
            blocksH = tonumber(prim.blocksH) or blocksH
            scale = prim.scale or scale
            isPocket = prim.isPocket == true
            ZoneOffsetX, ZoneOffsetY = 0, 0
            if prim.surf and TermBackend then TermBackend:setActive(prim.surf) end
            if state.startOpen then state.launcherMenuRect = { x1 = 0, y1 = 0, x2 = W, y2 = H } end
            hitZones = screenZones[mainRole] or {}
        end
        _frameDrawCalls = _frameDrawCalls + ((TermBackend and TermBackend.drawCalls or 0) - _frameStartTerm or 0)
        state.renderStats = { lastDrawCalls = _frameDrawCalls, updatedAt = os.clock(), backend = "term" }
        state.dirty = false
        return
    end

    local primaryObj = Screens.primary
    local primaryRole = primaryObj and primaryObj.role or "primary"
    if type(state.screenDirty) ~= "table" then state.screenDirty = {} end
    if not Screens.renderedRoles then Screens.renderedRoles = {} end
    -- Серийный номер растёт только при реальной отрисовке хотя бы одного экрана,
    -- чтобы кэш инкрементального видео не сбрасывался впустую.
    local anyNeed = false
    for _, obj in ipairs(Screens.displays or {}) do
        if obj.kind == "gpu" then
            local role = obj.role
            if (not Screens.renderedRoles[role]) or state.screenDirty[role] == true then
                anyNeed = true
                break
            end
        end
    end
    if anyNeed then
        state.currentRenderSerial = (tonumber(state.currentRenderSerial) or 0) + 1
    end
    for _, obj in ipairs(Screens.displays or {}) do
        if obj.kind == "gpu" then
            local role = obj.role
            local need = (not Screens.renderedRoles[role]) or state.screenDirty[role] == true
            if need then
                Screens.renderedRoles[role] = true
                renderDisplayTarget(obj)
                state.screenDirty[role] = false
            end
        end
    end

    -- Возвращаем глобальный контекст на главный (primary) экран для обработки ввода
    if primaryObj and primaryObj.kind == "gpu" then
        disp = primaryObj.disp
        W, H = tonumber(primaryObj.W) or W, tonumber(primaryObj.H) or H
        blocksW = tonumber(primaryObj.blocksW) or math.max(1, math.floor(W / 164))
        blocksH = tonumber(primaryObj.blocksH) or math.max(1, math.floor(H / 164))
        scale = primaryObj.scale or scale
        isTermBridge = false
        isPocket = primaryObj.isPocket == true
        currentRenderRole = primaryRole
        currentRenderDisplay = primaryObj
        GPUView.raw = primaryObj.gpu or rawGpu or GPUView.raw
        GPUView.active = true
        GPUView.ox, GPUView.oy = 0, 0
        GPUView.clipX1, GPUView.clipY1 = 0, 0
        GPUView.clipX2, GPUView.clipY2 = W, H
        ZoneOffsetX, ZoneOffsetY = 0, 0
    end
    hitZones = screenZones[primaryRole] or hitZones or {}
    local anyDirty = false
    for _, obj in ipairs(Screens.displays or {}) do
        if obj.role and state.screenDirty[obj.role] == true then anyDirty = true; break end
    end
    state.renderStats = { lastDrawCalls = _frameDrawCalls or 0, updatedAt = os.clock(), backend = "gpu" }
    state.dirty = anyDirty
end

function renderFrame()
    if renderEnabled == false or (type(state) == "table" and state.renderEnabled == false) then
        return
    end
    if type(state) == "table" then state.renderWakePending = false end
    if Screens and Screens.initialized then
        renderAllScreens()
        return
    end
    if isTermBridge then
        renderTermFrame()
        return
    end
    renderDesktopFrame()
end

function redrawAfterEvent()
    if renderEnabled == false or (type(state) == "table" and state.renderEnabled == false) then
        if type(state) == "table" then state._wakeRenderAfterInput = nil end
        return
    end
    if type(state) == "table" then
        state.renderWakePending = false
        state._wakeRenderAfterInput = nil
        if type(markInteractionDirty) == "function" then markInteractionDirty() end
    end
    renderFrame()
end

pcall(tickBootSpinner)
-- 8.7 Текстовый UI для терминального режима (Pocket Computer / компьютер без DirectGPU)
-- Отрисовка по ячейкам терминала: аккуратные панели, цвета, компактные окна приложений.
renderTermFrame = function()
    hitZones = {}
    textTrace = {}
    getTheme() -- синхронизируем палитру терминала с темой
    TermBackend:termReset()
    local tw, th = TermBackend:termSize()
    local thFull = th
    -- На карманном компьютере (в руке) нижние строки перекрывает хотбар Minecraft.
    -- Оставляем 4 нижние строки пустыми, чтобы чат, кнопка Send и док были видны.
    if pocket ~= nil then
        th = math.max(10, thFull - 4)
    end

    local C = {
        bg = "f", panel = "7", card = "8", line = "c",
        muted = "9", fg = "0", accent = "1", ok = "d", warn = "4", err = "e",
    }

    local function fill(x, y, w, h, bg)
        TermBackend:termFill(x, y, w, h, bg)
    end

    local function put(x, y, text, fg, bg)
        TermBackend:termWrite(x, y, termSafe(tostring(text or "")), fg or C.fg, bg)
    end

    local function utf8Slice(s, i, j)
        return utf8Sub(s, i, j)
    end

    -- В termBackend/Pocket весь текст сначала проходит termSafe (ASCII-транслит),
    -- поэтому ширина/обрезка считаются уже по безопасной строке (1 байт = 1 клетка).
    local function clip(s, w)
        s = termSafe(s)
        w = math.max(0, math.floor(tonumber(w) or 0))
        if #s <= w then return s end
        if w <= 1 then return s:sub(1, w) end
        return s:sub(1, w - 1) .. "~"
    end
    local function tlen(s) return #termSafe(s) end

    -- Терминальное однострочное поле с UTF-8 курсором (_ в конце / | в месте вставки),
    -- спокойным миганием 0.55 с, выделением и горизонтальной прокруткой.
    local function drawTermField(f, x, row, width, C, opts)
        opts = opts or {}
        width = math.max(1, math.floor(width))
        local chars = TextInput.chars(f.text or "")
        local n = #chars
        local cursor = clamp(tonumber(f.cursor) or (n + 1), 1, n + 1)
        local focused = opts.focused
        if focused == nil then focused = true end
        local showCursor = focused and opts.cursor ~= false and cursorBlinkVisible()
        local bg = opts.bg
        if n == 0 then
            local ph = tostring(opts.placeholder or "")
            if showCursor then
                local clipped = ph ~= "" and clip(ph, math.max(0, width - 1)) or ""
                if clipped ~= "" then put(x, row, clipped, C.muted, bg) end
                local cx = x + math.min(width - 1, tlen(clipped))
                if cx >= x and cx <= x + width - 1 then put(cx, row, "_", C.accent, bg) end
            elseif ph ~= "" then
                put(x, row, clip(ph, width), C.muted, bg)
            end
            return
        end
        local scroll = clamp(tonumber(f.termScroll) or 1, 1, n + 1)
        -- Держим курсор в пределах окна; scroll — индекс первого видимого символа
        if showCursor then
            if scroll > cursor then scroll = cursor end
            if cursor - scroll >= width then scroll = cursor - width + 1 end
            scroll = clamp(scroll, 1, n + 1)
        elseif scroll > n then
            scroll = math.max(1, n)
        end
        f.termScroll = scroll
        local selS, selE = TextInput.selectionRange(f)
        local col = 0
        local function putCell(origIdx, ch, isCursor)
            if col >= width then return false end
            local fg, cbg = opts.color or C.fg, bg
            if isCursor then
                fg, cbg = C.accent, bg
            elseif selS and origIdx and origIdx >= selS and origIdx < selE then
                fg, cbg = C.bg, C.accent
            end
            local txt = termSafe(ch)
            if txt == "" then txt = " " end
            local avail = width - col
            local truncated = false
            if #txt > avail then txt = txt:sub(1, avail); truncated = true end
            put(x + col, row, txt, fg, cbg)
            col = col + #txt
            return not truncated
        end
        for i = scroll, n do
            if showCursor and cursor == i then
                if not putCell(nil, "|", true) then break end
            end
            if not putCell(i, chars[i], false) then break end
        end
        if showCursor and cursor == n + 1 and col < width then
            putCell(nil, "_", true)
        end
    end

    local function centerPut(y, text, fg, bg)
        local s = termSafe(text)
        local x = math.max(1, math.floor((tw - #s) / 2) + 1)
        put(x, y, s, fg, bg)
        return x
    end

    local termZoneSink = nil
    local function zone(x, y, w, h, fn, alt)
        local z = addZone((x - 1) * 6, (y - 1) * 9, w * 6, h * 9, fn, alt)
        if termZoneSink and z then termZoneSink[#termZoneSink + 1] = z end
        return z
    end

    local function termLabel(id)
        return Design.appShort(id)
    end

    -- Большие цифры 3x5 для часов (общие с графическим модулем)
    local GLYPHS = Graphics.GLYPHS

    local function drawBigClock(y, timeStr, fg)
        local parts = {}
        for _, ch in ipairs(utf8Chars(timeStr)) do
            local g = GLYPHS[ch]
            if g then parts[#parts + 1] = g end
        end
        if #parts == 0 then return false end
        local totalW = #parts * 3 + (#parts - 1)
        if totalW > tw - 2 or y + 4 > th then return false end
        local x0 = math.max(1, math.floor((tw - totalW) / 2) + 1)
        for row = 1, 5 do
            local line = {}
            for i, g in ipairs(parts) do
                line[#line + 1] = g[row]
                if i < #parts then line[#line + 1] = " " end
            end
            put(x0, y + row - 1, table.concat(line), fg)
        end
        return true
    end

    local function drawTopBar()
        -- Бейдж "</>"
        put(1, 1, "</>", C.accent, C.card)
        put(5, 1, "Axis", C.fg)
        put(10, 1, tostring(releaseInfo.version), C.accent)

        local online = hasOnlineModemNow()
        local sig = online and "wifi" or "----"
        local sigCol = online and C.fg or C.accent
        local pct = string.format("%d%%", math.floor(getBatteryPct() + 0.5))
        local rx = tw - #pct + 1
        if state.showBatteryPct then
            put(rx, 1, pct, C.fg)
        else
            rx = tw + 1
        end
        rx = rx - #sig - 1
        put(rx, 1, sig, sigCol)
        local stTxt = termSafe(Design.t(online and "status_online" or "status_offline"))
        local stX = rx - #stTxt - 1
        if stX > 14 then
            put(stX, 1, stTxt, online and C.fg or C.muted)
            rx = stX
        end

        local aa = type(state) == "table" and state.audioApp or nil
        if type(aa) == "table" and aa.name and (aa.status == "playing" or aa.status == "paused") then
            local tok = "MUS" .. ((aa.status == "playing") and ">" or "||")
            local ax = 12
            if ax + #tok - 1 < rx - 1 then
                put(ax, 1, tok, aa.status == "playing" and C.accent or C.muted, C.panel)
                zone(ax, 1, #tok, 1, function() if AudioApp then AudioApp.toggle() end end)
            end
        end
        local clock = formatClock()
        local cx = math.floor((tw - tlen(clock)) / 2) + 1
        if cx + tlen(clock) - 1 < rx - 1 and cx > 12 then
            put(cx, 1, clock, C.fg)
        end
    end

    local function drawTermDock()
        local row = th
        if #state.openWins == 0 then
            local label = "(</>)"
            local x = math.max(1, math.floor((tw - #label) / 2) + 1)
            fill(x - 1, row, #label + 2, 1, C.panel)
            put(x, row, label, C.accent, C.panel)
            zone(x - 1, row, #label + 2, 1, function() state.startOpen = true end)
            return
        end
        local tokens = {}
        tokens[#tokens + 1] = { t = "(</>)", col = C.accent, bg = C.panel, fn = function() state.startOpen = true end }
        for _, appId in ipairs(state.openWins) do
            local info = getAppInfo(appId)
            local act = (state.activeWin == appId)
            tokens[#tokens + 1] = {
                t = info.termIcon or "(?)",
                col = act and C.accent or C.fg,
                bg = act and C.card or C.panel,
                fn = function()
                    if state.activeWin == appId then state.activeWin = nil else openApp(appId) end
                end,
            }
        end
        local totalW = 0
        for i, tk in ipairs(tokens) do totalW = totalW + #tk.t + (i > 1 and 1 or 0) end
        local x = math.max(2, math.floor((tw - totalW) / 2) + 1)
        local barStart = x - 1
        local barW = math.min(tw - barStart, totalW + 2)
        fill(barStart, row, barW, 1, C.panel)
        for _, tk in ipairs(tokens) do
            if x + #tk.t - 1 <= tw then
                put(x, row, tk.t, tk.col, tk.bg)
                zone(x, row, #tk.t, 1, tk.fn)
            end
            x = x + #tk.t + 1
        end
    end

    local function drawTermLauncher()
        state.launcherMenuRect = { x1 = 0, y1 = 0, x2 = W, y2 = H }
        local visible = filteredLauncherApps()
        if #visible == 0 then
            state.launcherSel = 0
        else
            state.launcherSel = clamp(state.launcherSel or 1, 1, #visible)
        end
        local totalRows = math.max(1, math.ceil(#visible / 3))
        local maxRowOffset = math.max(0, totalRows - 2)
        local selRow = math.max(0, math.floor(((state.launcherSel or 1) - 1) / 3))
        if selRow < state.launcherRowOffset then state.launcherRowOffset = selRow end
        if selRow > state.launcherRowOffset + 1 then state.launcherRowOffset = selRow - 1 end
        state.launcherRowOffset = clamp(state.launcherRowOffset, 0, maxRowOffset)
        state.launcherScrollY = state.launcherRowOffset

        local cardH = math.min(th - 1, 11)
        local top = th - cardH + 1

        -- клик выше карточки закрывает меню
        if top > 1 then
            addZone(0, 0, tw * 6, (top - 1) * 9, function() state.startOpen = false end)
        end

        fill(1, top, tw, cardH, C.panel)
        for x = 1, tw do
            TermBackend:termSet(x, top, "-", C.line, C.panel)
            TermBackend:termSet(x, top + cardH - 1, "-", C.line, C.panel)
        end
        for y = top + 1, top + cardH - 2 do
            TermBackend:termSet(1, y, "|", C.line, C.panel)
            TermBackend:termSet(tw, y, "|", C.line, C.panel)
        end

        local innerX, innerW = 2, tw - 2

        -- Поиск
        local ySearch = top + 1
        fill(innerX, ySearch, innerW, 1, C.bg)
        local q = state.launcherSearch or ""
        local stxt = (q == "") and (" > " .. Design.t("search_term") .. "...") or (" > " .. q .. "_")
        put(innerX, ySearch, clip(stxt, innerW), q == "" and C.muted or C.fg, C.bg)

        -- Заголовок секции
        local yHead = top + 2
        put(innerX + 1, yHead, Design.t("recent"), C.muted, C.panel)
        local plus = Design.t("plus_folder")
        local px = tw - tlen(plus)
        put(px, yHead, plus, C.accent, C.panel)
        zone(px - 1, yHead, tlen(plus) + 2, 1, function()
            state.startOpen = false
            state.launcherSearch = ""
            openApp("system")
        end)

        -- Сетка 3x2
        local first = state.launcherRowOffset * 3 + 1
        local last = math.min(#visible, first + 5)
        local sbW = (maxRowOffset > 0) and 1 or 0
        local gridW = innerW - 1 - sbW
        local cellW = math.max(6, math.floor(gridW / 3))
        local cellStartX = innerX + 1 + math.floor((gridW - cellW * 3) / 2)

        for idx = first, last do
            local slot = idx - first
            local app = visible[idx]
            local r = math.floor(slot / 3)
            local c = slot % 3
            local cx0 = cellStartX + c * cellW
            local iy = top + 3 + r * 2
            local ly = iy + 1
            local selected = (idx == state.launcherSel)
            local token = app.termIcon or "(?)"
            local tx = cx0 + math.max(0, math.floor((cellW - #token) / 2))
            local bg = selected and C.card or C.panel
            if selected then fill(cx0, iy, cellW, 2, C.card) end
            put(tx, iy, token, C.accent, bg)
            local lbl = clip(termLabel(app.id), math.max(1, cellW - 1))
            local lx = cx0 + math.max(0, math.floor((cellW - tlen(lbl)) / 2))
            put(lx, ly, lbl, selected and C.accent or C.fg, bg)
            zone(cx0, iy, cellW, 2, function()
                state.launcherSearch = ""
                openApp(app.id)
            end)
        end

        if #visible == 0 then
            centerPut(top + 4, Design.t("no_results"), C.muted, C.panel)
        end

        -- Подсказка/страница
        local hintY = top + 7
        if totalRows > 1 then
            centerPut(hintY, Design.t("hint_nav"), C.muted, C.panel)
        end

        -- Скроллбар
        if maxRowOffset > 0 then
            local sbX = tw - 1
            local upA = top + 3
            local dnA = top + 6
            put(sbX, upA, "^", state.launcherRowOffset > 0 and C.accent or C.line, C.panel)
            put(sbX, dnA, "v", state.launcherRowOffset < maxRowOffset and C.accent or C.line, C.panel)
            for y = upA + 1, dnA - 1 do put(sbX, y, "|", C.line, C.panel) end
            local span = math.max(1, (dnA - 1) - (upA + 1))
            local thumbY = upA + 1 + math.floor((state.launcherRowOffset / maxRowOffset) * span + 0.5)
            put(sbX, thumbY, "#", C.accent, C.panel)
            zone(sbX, upA, 1, 1, function()
                local newOff = clamp(state.launcherRowOffset - 1, 0, maxRowOffset)
                state.launcherRowOffset = newOff
                if #visible > 0 then state.launcherSel = clamp(newOff * 3 + 1, 1, #visible) end
            end)
            zone(sbX, dnA, 1, 1, function()
                local newOff = clamp(state.launcherRowOffset + 1, 0, maxRowOffset)
                state.launcherRowOffset = newOff
                if #visible > 0 then state.launcherSel = clamp(newOff * 3 + 1, 1, #visible) end
            end)
        end

        -- Разделитель
        local divY = top + 8
        for x = innerX, tw - 1 do TermBackend:termSet(x, divY, "-", C.line, C.panel) end

        -- Футер: настройки, логотип, питание
        local fy = top + 9
        local setTok, logo, pwrTok = "(*)", "(</>)", "(I)"
        local lx = innerX + 2
        put(lx, fy, setTok, C.muted, C.panel)
        zone(lx - 1, fy, #setTok + 2, 1, function()
            state.startOpen = false
            openApp("settings")
        end)
        local cx = math.max(1, math.floor((tw - #logo) / 2) + 1)
        put(cx, fy, logo, C.accent, C.card)
        zone(cx - 1, fy, #logo + 2, 1, function() state.startOpen = false end)
        local rx = math.max(1, tw - innerX - #pwrTok)
        put(rx, fy, pwrTok, C.muted, C.panel)
        zone(rx - 1, fy, #pwrTok + 2, 1, function() os.reboot() end)
    end

    -- -= Терминальные окна приложений =-

    local function termChat()
        local mode = state.chatMode
        local tabs = { "Radio", "Global", "World", "Game" }
        -- Вкладки с небольшими промежутками, чтобы названия не слипались на 26 колонках
        local tabX = 1
        local tabSpans = {}
        local tabTotal = 0
        for i, label in ipairs(tabs) do
            tabTotal = tabTotal + #label + (i > 1 and 1 or 0)
        end
        tabX = math.max(1, math.floor((tw - tabTotal) / 2) + 1)
        for i, label in ipairs(tabs) do
            local active = (mode == i)
            local unread = (not active) and ((state.chatUnreadByMode[i] or 0) > 0)
            local col = active and C.accent or (unread and C.warn or C.muted)
            local bg = active and C.card or C.panel
            if active then fill(tabX - 1, 3, #label + 2, 1, C.card) end
            put(tabX, 3, label, col, bg)
            tabSpans[i] = { x = tabX - 1, w = #label + 2 }
            tabX = tabX + #label + 1
        end
        for i = 1, 4 do
            local sp = tabSpans[i]
            zone(sp.x, 3, sp.w, 1, function() axisChat.select(i) end)
        end

        local subY = 4
        fill(1, subY, tw, 1, C.panel)
        local leftTxt, leftCol = "", C.muted
        local rightGroup = nil
        if mode == 1 then
            if #attachedModems == 0 then
                leftTxt, leftCol = "No modem!", C.accent
            elseif hasWirelessModem then
                leftTxt, leftCol = "WiFi OK", C.muted
            else
                leftTxt, leftCol = "Wired only!", C.warn
            end
            local chStr = tostring(state.chatRadioCh)
            rightGroup = "[-]" .. chStr .. "[+]"
        elseif mode == 2 then
            if #attachedModems == 0 then
                leftTxt, leftCol = "No modem!", C.accent
            elseif hasWirelessModem then
                leftTxt, leftCol = "Global " .. deviceName, C.muted
            else
                leftTxt, leftCol = "Wired only!", C.warn
            end
        elseif mode == 3 then
            leftTxt = bridgeConfig.worldUrl == "" and "No World URL" or ("Room: " .. bridgeConfig.room)
        else
            leftTxt = bridgeConfig.gameUrl == "" and "No Game URL" or "AxisLink JSON"
            rightGroup = "[API]"
        end
        local rightStart = tw - (rightGroup and #rightGroup or 0) + 1
        if rightGroup then
            if mode == 1 then
                local chStr = tostring(state.chatRadioCh)
                local sx = rightStart
                put(sx, subY, "[-]", C.muted, C.panel)
                zone(sx, subY, 3, 1, function() axisChat.radio(-1) end)
                put(sx + 3, subY, chStr, C.accent, C.panel)
                put(sx + 3 + #chStr, subY, "[+]", C.muted, C.panel)
                zone(sx + 3 + #chStr, subY, 3, 1, function() axisChat.radio(1) end)
            elseif mode == 4 then
                put(rightStart, subY, "[API]", state.chatShowApi and C.accent or C.muted, C.panel)
                zone(rightStart, subY, 5, 1, function() state.chatShowApi = not state.chatShowApi end)
            end
        end
        local leftW = rightStart - 3
        if leftW > 0 then
            put(2, subY, clip(leftTxt, leftW), leftCol, C.panel)
        end

        local logTop = 5
        local kbAllowed = canUseScreenKeyboard()
        local kbReserve = (state.kbOpen and kbAllowed) and 5 or 0
        local logBot, statusRow, inputRow, btnRow, hintRow
        if kbReserve > 0 then
            logBot, statusRow, inputRow, btnRow, hintRow = th - 9, th - 8, th - 7, th - 6, nil
        elseif pocketDevice then
            -- На Pocket экранная клавиатура скрыта: нижние строки отдаём истории и вводу
            logBot, statusRow, inputRow, btnRow, hintRow = th - 4, th - 3, th - 2, th - 1, nil
        else
            logBot, statusRow, inputRow, btnRow, hintRow = th - 5, th - 4, th - 3, th - 2, th - 1
        end
        logBot = math.max(logTop, logBot)
        fill(1, logTop, tw, logBot - logTop + 1, C.bg)
        local lines = {}
        local limit = math.max(6, tw - 2)
        local function wrap(raw, col)
            raw = termSafe(raw)
            while #raw > limit do
                lines[#lines + 1] = { text = raw:sub(1, limit), color = col }
                raw = raw:sub(limit + 1)
            end
            lines[#lines + 1] = { text = raw, color = col }
        end
        if mode == 4 and state.chatShowApi then
            wrap("POST JSON to gameUrl:", C.accent)
            wrap('{"proto":"axis-link-v1","text":"Hi"}', C.fg)
        else
            for _, m in ipairs(state.chatLogs[mode]) do
                local parts = {}
                if m.tag ~= nil and tostring(m.tag) ~= "" then parts[#parts + 1] = tostring(m.tag) end
                if m.sender ~= nil and tostring(m.sender) ~= "" then parts[#parts + 1] = tostring(m.sender) .. ":" end
                if m.text ~= nil and tostring(m.text) ~= "" then parts[#parts + 1] = tostring(m.text) end
                wrap(table.concat(parts, " "), m.own and C.accent or C.fg)
            end
        end
        local maxLines = math.max(1, logBot - logTop + 1)
        state.chatScrollMax = math.max(0, #lines - maxLines)
        local scroll = clamp(state.chatScroll[mode] or 0, 0, state.chatScrollMax)
        state.chatScroll[mode] = scroll
        local last = #lines - scroll
        local start = math.max(1, last - maxLines + 1)
        for i = start, last do
            local item = lines[i]
            put(2, logTop + (i - start), item.text, item.color, C.bg)
        end

        local status = state.chatStatus[mode] or "Enter=send | Ctrl+1-4"
        local cf = getChatField(mode)
        local layTok = "[" .. tostring(cf.layout or "EN") .. "]"
        local layX = math.max(1, tw - #layTok + 1)
        if statusRow <= th - 1 then
            put(2, statusRow, clip(status, math.max(1, layX - 3)), C.muted)
            put(layX, statusRow, layTok, C.accent)
            zone(layX, statusRow, #layTok, 1, function()
                toggleInputLayout()
                resetCursorBlink()
            end)
        end

        if inputRow <= th - 1 then
            local sendTok = "[Send]"
            local sendX = math.max(1, tw - #sendTok + 1)
            fill(1, inputRow, tw, 1, C.bg)
            put(1, inputRow, ">", C.accent, C.bg)
            drawTermField(cf, 3, inputRow, math.max(1, sendX - 4), C,
                { placeholder = "Message...", bg = C.bg, focused = textWindowFocused("chat") })
            put(sendX, inputRow, sendTok, C.accent, C.bg)
            zone(sendX, inputRow, #sendTok, 1, axisChat.submit)
            zone(1, inputRow, math.max(1, sendX - 1), 1, function()
                resetCursorBlink()
                setKbOpen(true)
            end)
        end

        if btnRow <= th - 1 then
            local bx = 1
            local function btn(label, col, fn)
                if bx + #label - 1 <= tw then
                    put(bx, btnRow, label, col or C.muted)
                    zone(bx, btnRow, #label, 1, fn)
                    bx = bx + #label + 1
                end
            end
            btn("[Ping]", C.muted, axisChat.ping)
            btn("[Sync]", C.muted, function()
                if axisChat.requestSync then
                    local sent = axisChat.requestSync()
                    if sent then state.chatStatus[mode] = Design.t("chat_sync_sent") end
                end
            end)
            btn("[Up]", C.muted, function() axisChat.scroll(2) end)
            btn("[Dn]", C.muted, function() axisChat.scroll(-2) end)
        end

        if hintRow and hintRow <= th - 1 and kbReserve == 0 then
            put(2, hintRow, clip("F1 help | Esc close", tw - 2), C.muted)
        end
    end

    local function termFiles()
        local row = 3
        fill(1, row, tw, 1, C.panel)
        put(2, row, clip("/" .. (state.folderPath or ""), tw - (state.folderPath ~= "" and 8 or 2)), C.fg, C.panel)
        if state.folderPath ~= "" then
            put(tw - 4, row, "[Up]", C.accent, C.panel)
            zone(tw - 4, row, 5, 1, function() fileUpDir() end)
        end

        local items = {}
        local ok, rawList = pcall(fs.list, state.folderPath)
        if ok and type(rawList) == "table" then
            for _, name in ipairs(rawList) do
                local full = (state.folderPath == "") and name or (state.folderPath .. "/" .. name)
                local isDir = fs.isDir(full)
                local size = isDir and 0 or (tonumber(fs.getSize(full)) or 0)
                items[#items + 1] = { name = name, full = full, isDir = isDir, size = size }
            end
            table.sort(items, function(a, b)
                if a.isDir ~= b.isDir then return a.isDir end
                return foldText(a.name) < foldText(b.name)
            end)
        end
        state.fileItems = items
        if #items == 0 then
            state.fileSel = 0
            state.selectedFile = nil
        else
            state.fileSel = clamp(state.fileSel or 1, 1, #items)
            state.selectedFile = items[state.fileSel].full
        end

        local listTop = 4
        local btnRow = th - 2
        local hintRow = th - 1
        local maxRows = math.max(1, btnRow - listTop)
        local topIdx = 0
        if state.fileSel and state.fileSel > maxRows then topIdx = state.fileSel - maxRows end
        for slot = 1, math.min(#items - topIdx, maxRows) do
            local i = topIdx + slot
            local item = items[i]
            local y = listTop + slot - 1
            local sel = (i == state.fileSel)
            local bg = sel and C.card or C.bg
            fill(1, y, tw, 1, bg)
            local icon = item.isDir and "/" or "-"
            local name = clip(item.name, tw - 12)
            put(2, y, icon .. " " .. name, item.isDir and C.accent or C.fg, bg)
            local sizeTxt = item.isDir and "DIR" or (tostring(item.size) .. "B")
            put(tw - #sizeTxt, y, sizeTxt, C.muted, bg)
            zone(1, y, tw, 1, function()
                state.fileSel = i
                state.selectedFile = item.full
                if item.isDir then
                    state.folderPath = item.full
                    state.selectedFile = nil
                    state.fileSel = 1
                elseif item.name:lower():match("%.pcimg$") then
                    pc.load(item.full)
                    openApp("photocraft")
                elseif item.name:lower():match("%.pgn$") or item.name:lower():match("%.txt$") or item.name:lower():match("%.md$") then
                    local okR, data = pcall(fs.open, item.full, "r")
                    if okR and data then
                        local txt = data.readAll() or ""
                        data.close()
                        state.noteText = txt
                        openApp("notes")
                    end
                end
            end)
        end
        if #items == 0 then
            put(3, listTop, Design.t("file_empty"), C.muted)
        end

        local fp = tostring(state.folderPath or "")
        local trashMode = (fp == ".trash") or (fp:sub(1, 7) == ".trash/")
        if trashMode then
            local tokE = "[Empty]"
            put(2, btnRow, tokE, C.muted)
            zone(2, btnRow, #tokE, 1, function()
                local okT, trashList = pcall(fs.list, ".trash")
                if okT and type(trashList) == "table" then
                    for _, n in ipairs(trashList) do deletePath(".trash/" .. n) end
                end
                state.selectedFile = nil
                state.fileSel = 1
            end)
            if state.selectedFile then
                local tokR = "[Restore]"
                put(tw - #tokR + 1, btnRow, tokR, C.accent)
                zone(tw - #tokR + 1, btnRow, #tokR, 1, function()
                    local sel = state.selectedFile
                    if sel then
                        local target = uniqueFilePath(fs.getName(sel))
                        if fs.move(sel, target) then
                            state.selectedFile = nil
                            state.fileSel = 1
                        end
                    end
                end)
            end
            put(2, hintRow, clip("Enter restore | Del delete | Bksp up", tw - 2), C.muted)
        else
            if state.selectedFile then
                local tok = "[To Trash]"
                put(tw - #tok + 1, btnRow, tok, C.accent)
                zone(tw - #tok + 1, btnRow, #tok, 1, function()
                    if moveToTrash(state.selectedFile) then
                        state.selectedFile = nil
                        state.fileSel = 1
                    end
                end)
            end
            put(2, hintRow, clip("Enter open | Del trash | Bksp up", tw - 2), C.muted)
        end
    end

    local function termConsole()
        fill(1, 3, tw, 1, C.panel)
        local cf = getConsoleField()
        put(2, 3, "AXIS SHELL", C.accent, C.panel)
        local layTok = "[" .. tostring(cf.layout or "EN") .. "]"
        local layX = math.max(1, tw - #layTok + 1)
        if layX > 13 then
            put(layX, 3, layTok, C.accent, C.panel)
            zone(layX, 3, #layTok, 1, function()
                toggleInputLayout()
                resetCursorBlink()
            end)
        end

        local outTop = 4
        local inputRow, btnRow, hintRow
        local kbAllowed = canUseScreenKeyboard()
        local kbOpenNow = state.kbOpen and kbAllowed
        if kbOpenNow then
            inputRow = th - 7
            btnRow = inputRow + 1
            hintRow = nil
        elseif pocketDevice then
            inputRow = th - 2
            btnRow = th - 1
            hintRow = nil
        else
            inputRow = th - 5
            btnRow = th - 3
            hintRow = th - 1
        end
        fill(1, outTop, tw, inputRow - outTop, C.bg)

        local lines = {}
        local limit = math.max(6, tw - 2)
        local function wrap(raw, col)
            raw = tostring(raw or "")
            while tlen(raw) > limit do
                lines[#lines + 1] = { text = utf8Sub(raw, 1, limit), color = col }
                raw = utf8Sub(raw, limit + 1)
            end
            lines[#lines + 1] = { text = raw, color = col }
        end
        for _, line in ipairs(state.consoleLog) do
            wrap(line, line:sub(1, 2) == "> " and C.accent or C.fg)
        end
        local maxLines = math.max(1, inputRow - outTop)
        local start = math.max(1, #lines - maxLines + 1)
        for i = start, #lines do
            put(2, outTop + (i - start), lines[i].text, lines[i].color, C.bg)
        end

        fill(1, inputRow, tw, 1, C.bg)
        put(1, inputRow, " >", C.accent, C.bg)
        drawTermField(cf, 4, inputRow, math.max(1, tw - 4), C,
            { bg = C.bg, color = C.fg, focused = textWindowFocused("terminal") })
        zone(1, inputRow, tw, 1, function()
            resetCursorBlink()
            setKbOpen(true)
        end)

        local cmds = { { "[HELP]", "help" }, { "[INFO]", "info" }, { "[LS]", "ls" }, { "[CLR]", "clear" } }
        local bx = 1
        for _, c in ipairs(cmds) do
            if bx + #c[1] - 1 <= tw then
                put(bx, btnRow, c[1], C.muted)
                zone(bx, btnRow, #c[1], 1, function() runConsoleCommand(c[2]) end)
                bx = bx + #c[1] + 1
            end
        end
        if hintRow then
            put(2, hintRow, clip("Enter run | Up/Down history", tw - 2), C.muted)
        end
    end

    local function termCalc()
        local c = state.calc
        fill(1, 3, tw, 4, C.bg)
        if c.op then
            put(3, 3, tostring(c.stored) .. " " .. c.op, C.muted, C.bg)
        end
        local disp = tostring(c.display)
        put(math.max(2, tw - #disp - 1), 5, disp, C.fg, C.bg)

        local keysList = {
            { k = "sqrt", lbl = "V" }, { k = "C", lbl = "C" }, { k = "+-", lbl = "+-" }, { k = "%", lbl = "%" }, { k = "/", lbl = "/" },
            { k = "x2", lbl = "x2" }, { k = "7", lbl = "7" }, { k = "8", lbl = "8" }, { k = "9", lbl = "9" }, { k = "*", lbl = "*" },
            { k = "1/x", lbl = "1/x" }, { k = "4", lbl = "4" }, { k = "5", lbl = "5" }, { k = "6", lbl = "6" }, { k = "-", lbl = "-" },
            { k = "|x|", lbl = "|x|" }, { k = "1", lbl = "1" }, { k = "2", lbl = "2" }, { k = "3", lbl = "3" }, { k = "+", lbl = "+" },
            { k = "pi", lbl = "pi" }, { k = "0", lbl = "0" }, { k = ".", lbl = "," }, { k = "<", lbl = "<" }, { k = "=", lbl = "=" },
        }
        local cols = 5
        local colW = math.floor(tw / cols)
        local startY = 7
        for idx, item in ipairs(keysList) do
            local r = math.floor((idx - 1) / cols)
            local cc = (idx - 1) % cols
            local bx = 1 + cc * colW
            local by = startY + r * 2
            if by <= th - 3 then
                fill(bx + 1, by, colW - 2, 1, C.card)
                local lbl = item.lbl
                local lx = bx + 1 + math.max(0, math.floor((colW - 2 - #lbl) / 2))
                local col = (item.k == "=" or item.k == "C") and C.accent or C.fg
                put(lx, by, lbl, col, C.card)
                zone(bx + 1, by, colW - 2, 1, function() calcPress(item.k) end)
            end
        end
        put(2, th - 1, clip("Type digits & ops | Enter = | Esc", tw - 2), C.muted)
    end

    local function termNotes()
        local topRow = 3
        local nf = getNotesField()
        local kbAllowed = canUseScreenKeyboard()
        local kbOpenNow = state.kbOpen and kbAllowed
        local btnRow, hintRow
        if kbOpenNow then
            btnRow, hintRow = th - 6, nil
        elseif pocketDevice then
            btnRow, hintRow = th - 1, nil
        else
            btnRow, hintRow = th - 2, th - 1
        end
        local boxH = math.max(1, btnRow - topRow)
        fill(1, topRow, tw, boxH, C.bg)

        local wrapW = math.max(6, tw - 3)
        local visual = {}
        local baseLines = TextInput.lines(nf)
        for _, ln in ipairs(baseLines) do
            local chars = TextInput.chars(ln.text)
            if #chars == 0 then
                visual[#visual + 1] = { startSlot = ln.start, stopSlot = ln.stop, text = "" }
            else
                local segStart = ln.start
                local i = 1
                while i <= #chars do
                    local j = math.min(#chars, i + wrapW - 1)
                    local seg = table.concat(chars, "", i, j)
                    visual[#visual + 1] = {
                        startSlot = segStart,
                        stopSlot = ln.start + j,
                        text = seg,
                    }
                    segStart = ln.start + j
                    i = j + 1
                end
            end
        end
        local cursor = clamp(tonumber(nf.cursor) or 1, 1, TextInput.len(nf.text or "") + 1)
        local curLine = 1
        for i, vl in ipairs(visual) do
            if cursor >= vl.startSlot and cursor <= vl.stopSlot then curLine = i break end
        end
        local maxLines = math.max(1, boxH)
        local viewTop = tonumber(nf.termViewTop) or 1
        if curLine < viewTop then viewTop = curLine end
        if curLine > viewTop + maxLines - 1 then viewTop = curLine - maxLines + 1 end
        viewTop = clamp(viewTop, 1, math.max(1, #visual - maxLines + 1))
        nf.termViewTop = viewTop
        local focused = textWindowFocused("notes")
        local showCursor = focused and cursorBlinkVisible()
        local totalLen = TextInput.len(nf.text or "")
        local selS, selE = TextInput.selectionRange(nf)
        for slot = 1, math.min(maxLines, #visual - viewTop + 1) do
            local idx = viewTop + slot - 1
            local vl = visual[idx]
            local y = topRow + (slot - 1)
            local chars = TextInput.chars(vl.text)
            local cursorHere = showCursor and idx == curLine and cursor >= vl.startSlot and cursor <= vl.stopSlot
            local col = 0
            local function putNoteCell(slotIdx, ch, isCursor)
                if col > wrapW then return false end
                local fg, bg = C.fg, C.bg
                if isCursor then
                    fg, bg = C.accent, C.bg
                elseif selS and slotIdx and slotIdx >= selS and slotIdx < selE then
                    fg, bg = C.bg, C.accent
                end
                local cx = 2 + col
                if cx <= tw then put(cx, y, ch, fg, bg) end
                col = col + 1
                return true
            end
            for ci = 1, #chars do
                local slotIdx = vl.startSlot + ci - 1
                if cursorHere and cursor == slotIdx then
                    if not putNoteCell(nil, "|", true) then break end
                end
                if not putNoteCell(slotIdx, chars[ci], false) then break end
            end
            if cursorHere and cursor == vl.stopSlot then
                local eolGlyph = (cursor == totalLen + 1) and "_" or "|"
                putNoteCell(nil, eolGlyph, true)
            end
        end

        put(1, btnRow, "[+ Time]", C.accent)
        zone(1, btnRow, 8, 1, function()
            local f = getNotesField()
            TextInput.insert(f, "\n[" .. formatClock() .. "] ", { raw = true })
            state.noteText = f.text
            resetCursorBlink()
        end)
        put(10, btnRow, "[Clear]", C.muted)
        zone(10, btnRow, 7, 1, function()
            state.noteText = ""
            TextInput.clear(getNotesField())
            resetCursorBlink()
        end)

        local layTok = "[" .. tostring(nf.layout or "EN") .. "]"
        local layX = math.max(1, tw - #layTok + 1)
        put(layX, btnRow, layTok, C.accent)
        zone(layX, btnRow, #layTok, 1, function()
            toggleInputLayout()
            resetCursorBlink()
        end)
        if kbAllowed then
            local kbTok = "[KB]"
            local kbX = layX - #kbTok - 1
            if kbX > 17 then
                put(kbX, btnRow, kbTok, state.kbOpen and C.accent or C.muted)
                zone(kbX, btnRow, #kbTok, 1, function() toggleKb() end)
            end
        end
        if hintRow then
            put(2, hintRow, clip("Type to edit | Enter newline | Esc", tw - 2), C.muted)
        end
    end

    local function termTimer()
        local presets = { { "1m", 60 }, { "5m", 300 }, { "15m", 900 } }
        local x = 2
        for _, p in ipairs(presets) do
            local active = state.timerDur == p[2]
            local tok = "[" .. p[1] .. "]"
            put(x, 3, tok, active and C.accent or C.muted, active and C.card or C.panel)
            zone(x, 3, #tok, 1, function()
                state.timerEnd = nil
                state.timerDur = p[2]
                state.timerRem = p[2]
            end)
            x = x + #tok + 1
        end

        local rem = state.timerRem
        if state.timerEnd then
            rem = math.max(0, math.ceil(state.timerEnd - os.clock()))
            state.timerRem = rem
            if rem == 0 then state.timerEnd = nil end
        end
        local clockTxt = string.format("%02d:%02d", math.floor(rem / 60), rem % 60)
        local bigY = 7
        if not drawBigClock(bigY, clockTxt, C.fg) then
            centerPut(bigY + 2, clockTxt, C.fg)
        end
        centerPut(bigY + 6, state.timerEnd and "Running" or "Paused", state.timerEnd and C.accent or C.muted)

        local btnY = th - 3
        local startTok = state.timerEnd and "[Pause]" or "[Start]"
        put(2, btnY, startTok, C.accent)
        zone(2, btnY, #startTok, 1, timerToggle)
        put(2 + #startTok + 2, btnY, "[Reset]", C.muted)
        zone(2 + #startTok + 2, btnY, 7, 1, timerReset)
        put(2, th - 1, clip("Space start | R reset | Esc", tw - 2), C.muted)
    end

    local function termSettings()
        local function wlen(s) return #termSafe(s) end
        local tabDefs = {
            { id = "appearance", label = Design.t("tab_style_term") },
            { id = "desktop",    label = Design.t("tab_screen_term") },
            { id = "apps",       label = Design.t("tab_apps_term") },
            { id = "keyboard",   label = Design.t("tab_keyboard") },
            { id = "about",      label = Design.t("tab_about_term") },
        }
        local tabShort = (Design.getLanguage() == "ru")
            and { appearance = "Stil", desktop = "Ekr", apps = "Pril", keyboard = "Keys", about = "Info" }
            or  { appearance = "Styl", desktop = "Scrn", apps = "Apps", keyboard = "Keys", about = "About" }
        local tabW = math.floor(tw / 5)
        for i, tdef in ipairs(tabDefs) do
            local tx = 1 + (i - 1) * tabW
            local act = state.settingsTab == tdef.id
            local bg = act and C.card or C.panel
            fill(tx, 3, tabW, 1, bg)
            local maxLbl = tabW
            if tabW <= 5 and tdef.id ~= "about" then maxLbl = math.max(1, tabW - 1) end
            local lbl = termSafe(tdef.label)
            if #lbl > maxLbl then lbl = termSafe(tabShort[tdef.id] or lbl) end
            if #lbl > maxLbl then lbl = lbl:sub(1, maxLbl) end
            local lx = tx + math.max(0, math.floor((tabW - #lbl) / 2))
            put(lx, 3, lbl, act and C.accent or C.muted, bg)
            zone(tx, 3, tabW, 1, function()
                state.settingsTab = tdef.id
                state.settingsScroll = 0
                state.appsConfirm = nil
                if tdef.id == "apps" then state.appsRefresh = true end
            end)
        end

        local y0 = 5
        local function toggleRow(y, label, getFn, setFn)
            local on = getFn()
            put(2, y, on and "[x]" or "[ ]", on and C.accent or C.muted)
            put(6, y, label, C.fg)
            zone(1, y, tw, 1, function()
                setFn(not on)
                saveUiConfig()
            end)
        end

        if state.settingsTab == "appearance" then
            local y = y0
            local themeLbl = Design.t("theme") .. ":"
            put(2, y, themeLbl, C.muted)
            local bx = 2 + wlen(themeLbl) + 2
            local themeOpts = {
                { Design.t("term_dark_short"), false },
                { Design.t("term_light_short"), true },
            }
            for _, opt in ipairs(themeOpts) do
                local act = (state.light == opt[2])
                local tok = "[" .. opt[1] .. "]"
                put(bx, y, tok, act and C.accent or C.fg, act and C.card or nil)
                zone(bx, y, wlen(tok), 1, function()
                    state.light = opt[2]
                    saveUiConfig()
                end)
                bx = bx + wlen(tok) + 1
            end
            y = y0 + 2
            local accLbl = Design.t("accent") .. ":"
            put(2, y, accLbl, C.muted)
            bx = 2 + wlen(accLbl) + 2
            for i, acc in ipairs(accents) do
                local act = (state.accentIdx == i)
                local tok = "[" .. tostring(i) .. "]"
                put(bx, y, tok, act and C.accent or C.fg, act and C.card or nil)
                zone(bx, y, #tok, 1, function()
                    state.accentIdx = i
                    saveUiConfig()
                end)
                bx = bx + #tok + 1
            end
            y = y0 + 4
            local accNames = { "accent_orange", "accent_purple", "accent_mint" }
            put(2, y, Design.t(accNames[state.accentIdx] or "accent_orange"), C.muted)
            toggleRow(y0 + 6, Design.t("grid"), function() return state.grid end, function(v) state.grid = v end)

            -- Язык RU / EN
            y = y0 + 8
            local langLbl = Design.t("language") .. ":"
            put(2, y, langLbl, C.muted)
            bx = 2 + wlen(langLbl) + 2
            for _, opt in ipairs({ { "ru", "RU" }, { "en", "EN" } }) do
                local act = (Design.getLanguage() == opt[1])
                local tok = "[" .. opt[2] .. "]"
                put(bx, y, tok, act and C.accent or C.fg, act and C.card or nil)
                zone(bx, y, 4, 1, function()
                    applyUiLanguage(opt[1])
                end)
                bx = bx + 5
            end
            if y0 + 10 < th - 1 then
                put(2, y0 + 10, clip(Design.t("lang_kb_hint"), tw - 2), C.muted)
            end

        elseif state.settingsTab == "desktop" then
            -- Display: сетка 3x3 (до 5 GPU-экранов), GPU-тумблер, Identify / Сделать главным, сон экрана
            local gpuAvailTerm = state.gpuAvailable == true
            local gpuTxt
            if not gpuAvailTerm then
                gpuTxt = Design.t("gpu_none")
            else
                gpuTxt = Design.t("gpu_mode") .. ":" .. ((state.gpuEnabled ~= false) and "ON" or "OFF")
            end
            local titleTxt = Design.t("screen_title")
            local titleW = math.max(1, tw - 3)
            put(2, 4, clip(titleTxt, titleW), C.accent, C.panel)
            local gpuLen = tlen(gpuTxt)
            local gpuX = math.max(2 + math.min(tlen(titleTxt), titleW) + 1, tw - gpuLen + 1)
            if gpuLen > 0 and gpuX + gpuLen - 1 <= tw then
                put(gpuX, 4, gpuTxt, gpuAvailTerm and C.fg or C.muted, C.panel)
                if gpuAvailTerm then
                    zone(gpuX, 4, gpuLen, 1, function() toggleGpuMode() end)
                end
            end
            local cellW, cellH, gapX, gapY = 3, 2, 1, 0
            local gridX, gridY = 2, 5
            local selObj = selectedDisplay()
            for gy = -1, 1 do
                for gx = -1, 1 do
                    local x = gridX + (gx + 1) * (cellW + gapX)
                    local y = gridY + (gy + 1) * (cellH + gapY)
                    local dispObj = displayAtCell(gx, gy)
                    if dispObj then
                        local isPrimary = (dispObj.num == 1)
                        local isSelected = selObj and selObj == dispObj
                        local borderCol = (isPrimary or isSelected) and C.accent or C.line
                        local label = tostring(dispObj.num)
                        local labelCol = (isPrimary or isSelected) and C.accent or C.fg
                        put(x, y, "+-+", borderCol, C.panel)
                        put(x, y + 1, "|" .. label .. "|", labelCol, isSelected and C.card or C.panel)
                        local objRef = dispObj
                        zone(x, y, cellW, cellH, function()
                            selectScreen(objRef)
                        end)
                    else
                        put(x, y, "+-+", C.line, C.panel)
                        put(x, y + 1, "| |", C.muted, C.panel)
                        local cdx, cdy = gx, gy
                        zone(x, y, cellW, cellH, function()
                            local sel = selectedDisplay()
                            if sel and sel.kind == "gpu" then
                                setDisplaySlot(sel, cdx, cdy, false)
                            else
                                setSecondarySlot(cdx, cdy)
                            end
                        end)
                    end
                end
            end
            for num = 1, MAX_DISPLAYS do
                local obj = nil
                for _, e in ipairs(Screens.displays or {}) do
                    if e.kind == "gpu" and e.num == num then obj = e; break end
                end
                local line = obj and (tostring(num) .. ":" .. tostring(obj.name)) or (tostring(num) .. ":-")
                put(15, 4 + num, clip(line, tw - 14), obj and (num == 1 and C.accent or C.fg) or C.muted, C.bg)
            end
            put(2, 11, clip("1.." .. tostring(MAX_DISPLAYS) .. " = screens", tw - 2), C.muted, C.bg)
            local idTok = "[" .. Design.t("screen_identify") .. "]"
            put(2, 12, clip(idTok, tw - 2), C.accent, C.bg)
            zone(2, 12, math.min(tlen(idTok), tw - 2), 1, function() startScreenIdentify() end)
            local mpTok = "[" .. Design.t("screen_make_primary") .. "]"
            put(2, 13, clip(mpTok, tw - 2), C.fg, C.bg)
            zone(2, 13, math.min(tlen(mpTok), tw - 2), 1, function()
                makeSelectedPrimary()
            end)
            local idleVal = tonumber(state.renderIdleSec) or 0
            local idleLabel = idleVal == 120 and Design.t("idle_2m")
                or idleVal == 300 and Design.t("idle_5m") or Design.t("idle_never")
            local idleTxt = Design.t("idle_title") .. ": " .. idleLabel
            put(2, 14, clip(idleTxt, tw - 2), C.fg, C.bg)
            zone(2, 14, math.min(tlen(idleTxt), tw - 2), 1, function()
                local cur = tonumber(state.renderIdleSec) or 0
                local nxt = (cur == 0) and 120 or (cur == 120 and 300 or 0)
                state.renderIdleSec = nxt
                state.lastUserActivity = os.clock()
                state.renderSleepIdle = false
                updateRenderSleepFlags()
                saveUiConfig()
            end)

        elseif state.settingsTab == "apps" then
            if state.appsRefresh then
                appStore.scanDisks()
                state.appsRefresh = false
            end
            local disk = appStore.disk()
            put(2, 4, disk and (Design.t("disk_prefix") .. disk) or Design.t("no_floppy"), disk and C.accent or C.muted)

            local all = appStore.all()
            state.appsSel = clamp(state.appsSel or 1, 1, math.max(1, #all))
            local listTop = 5
            local btnRow = th - 3
            local statusRow = th - 2
            local hintRow = th - 1
            local maxRows = math.max(1, btnRow - listTop)
            local top = 0
            if state.appsSel > maxRows then top = state.appsSel - maxRows end
            state.appsScroll = top
            for slot = 1, math.min(maxRows, #all - top) do
                local app = all[top + slot]
                local y = listTop + slot - 1
                local sel = (top + slot) == state.appsSel
                local hidden = appStore.isHidden(app.id)
                local bg = sel and C.card or C.bg
                fill(1, y, tw, 1, bg)
                put(2, y, (app.termIcon or "-") .. " " .. clip(termLabel(app.id), tw - 13), hidden and C.muted or (sel and C.accent or C.fg), bg)
                local tag, tagCol = "", C.muted
                if app.protected then
                    tag = Design.t("system_tag")
                elseif app.optional then
                    if hidden then tag, tagCol = "Enter", C.accent else tag = "OK" end
                elseif hidden then
                    tag = Design.t("removed")
                elseif sel then
                    tag = "Enter"
                end
                if tag ~= "" then put(tw - wlen(tag) + 1, y, tag, tagCol, bg) end
                zone(1, y, tw, 1, function() state.appsSel = top + slot end)
            end

            local restoreTok = "[" .. Design.t("restore_all") .. "]"
            put(2, btnRow, restoreTok, C.muted)
            zone(2, btnRow, wlen(restoreTok), 1, function()
                appStore.restoreAll()
                state.appsSel = 1
                state.appsRefresh = true
            end)
            local diskTxt = ""
            if disk and #(state.appsDiskApps or {}) > 0 then
                local prefix = Design.getLanguage() == "ru" and "Дискеты:" or "Floppy:"
                diskTxt = prefix .. #state.appsDiskApps
            end
            if diskTxt ~= "" then
                put(tw - wlen(diskTxt) + 1, btnRow, diskTxt, C.muted)
            end
            local statusTxt = state.appsStatus ~= "" and state.appsStatus or Design.t("apps_hint_term")
            put(2, statusRow, clip(statusTxt, tw - 2), state.appsStatus ~= "" and C.accent or C.muted)
            put(2, hintRow, clip(Design.t("term_updown"), tw - 2), C.muted)

            if state.appsConfirm then
                local app = appStore.find(state.appsConfirm)
                local title = termLabel(state.appsConfirm)
                if not title or title == "" then title = (app and app.title) or "app" end
                local boxW = math.min(tw, 24)
                local boxH = 5
                local bx = math.floor((tw - boxW) / 2) + 1
                local by = math.floor((th - boxH) / 2) + 1
                addZone(0, 0, tw * 6, th * 9, function() end)
                fill(bx, by, boxW, boxH, C.panel)
                for x = bx, bx + boxW - 1 do
                    TermBackend:termSet(x, by, "-", C.accent, C.panel)
                    TermBackend:termSet(x, by + boxH - 1, "-", C.accent, C.panel)
                end
                for yy = by + 1, by + boxH - 2 do
                    TermBackend:termSet(bx, yy, "|", C.accent, C.panel)
                    TermBackend:termSet(bx + boxW - 1, yy, "|", C.accent, C.panel)
                end
                local q = Design.format("modal_remove_fmt", title)
                put(bx + math.max(1, math.floor((boxW - wlen(q)) / 2)), by + 1, clip(q, boxW - 2), C.fg, C.panel)
                local rmTok = "[" .. Design.t("btn_remove") .. "]"
                local noTok = "[" .. Design.t("btn_cancel") .. "]"
                local tot = wlen(rmTok) + 1 + wlen(noTok)
                local sx = bx + math.max(1, math.floor((boxW - tot) / 2))
                put(sx, by + 3, rmTok, C.accent, C.panel)
                zone(sx, by + 3, wlen(rmTok), 1, function()
                    local idC = state.appsConfirm
                    local appC = appStore.find(idC)
                    local _, msg
                    if appC and appC.optional then
                        _, msg = appStore.pkgRemove(idC)
                    else
                        _, msg = appStore.remove(idC)
                    end
                    state.appsStatus = msg
                    state.appsConfirm = nil
                    state.appsRefresh = true
                end)
                put(sx + wlen(rmTok) + 1, by + 3, noTok, C.muted, C.panel)
                zone(sx + wlen(rmTok) + 1, by + 3, wlen(noTok), 1, function() state.appsConfirm = nil end)
            end

        elseif state.settingsTab == "keyboard" then
            put(2, y0, clip(Design.t("kb_settings_title"), tw - 2), C.fg)
            local function termLayoutName(lay, kid)
                local id = tostring(kid or (lay and lay.id) or ""):lower()
                if id == "ru" then return "Russian" end
                if id == "en" then return "English" end
                return termSafe(Design.t((lay and lay.titleKey) or "kb_layout_en"))
            end
            local ids = kbEnabledIds()
            local ky = y0 + 2
            for _, kid in ipairs(KeyLayouts.order) do
                local lay = KeyLayouts.get(kid)
                if lay and ky <= th - 3 then
                    local on = false
                    for _, v in ipairs(ids) do if v == kid then on = true end end
                    local tok = "[" .. lay.code .. "]"
                    put(2, ky, tok, on and C.accent or C.muted, on and C.card or nil)
                    put(2 + #tok + 1, ky, clip(termLayoutName(lay, kid), math.max(4, tw - 16)), C.fg)
                    put(tw - 4, ky, on and "[on]" or "[--]", on and C.accent or C.muted)
                    zone(1, ky, tw, 1, function() kbToggleLayout(kid) end)
                    ky = ky + 2
                end
            end
            local curLay = kbCurrent()
            if ky <= th - 2 then
                put(2, ky, clip(Design.format("kb_current", termLayoutName(curLay, kbCurrentId())), tw - 2), C.muted)
            end
            if state.settingsError and state.settingsError ~= "" and ky + 1 <= th - 1 then
                put(2, ky + 1, clip(state.settingsError, tw - 2), C.accent)
            end

        elseif state.settingsTab == "about" then
            put(2, y0, tostring(releaseInfo.name) .. " " .. tostring(releaseInfo.version), C.fg)
            put(2, y0 + 1, clip(tostring(releaseInfo.release or "Smartwork Edition"), tw - 2), C.muted)
            local modeLine = Design.t("sys_mode") .. ": " .. Design.t("sys_term") .. " (" .. (pocket and "Pocket" or "Desktop") .. ")"
            put(2, y0 + 3, clip(modeLine, tw - 2), C.muted)
            local screenLine = Design.t("sys_screen") .. ": " .. tw .. "x" .. (thFull or th) .. " | "
                .. (Design.getLanguage() == "en" and "EN" or "RU")
            put(2, y0 + 4, clip(screenLine, tw - 2), C.muted)
            local modLine = Design.t("sys_modules") .. ": " .. Design.t("sys_loaded")
            put(2, y0 + 5, clip(modLine, tw - 2), C.muted)
            local netTxt, netLevel = getNetworkInfo()
            put(2, y0 + 6, clip(Design.t("sys_net") .. ": " .. netTxt, tw - 2),
                netLevel == "warn" and C.accent or (netLevel == "none" and C.muted or C.fg))
            local usedKB, totalKB = getDiskSummary()
            put(2, y0 + 7, clip(Design.t("sys_disk") .. ": " .. usedKB .. "/" .. totalKB .. " KB", tw - 2), C.muted)
            put(2, y0 + 8, clip(Design.t("sys_floppy") .. ": " .. getFloppySummary(), tw - 2), C.muted)
            local rstY = math.min(th - 1, y0 + 10)
            local rstTok = "[" .. Design.t("about_reset") .. "]"
            put(2, rstY, rstTok, C.accent)
            zone(2, rstY, wlen(rstTok), 1, function()
                state.light = false
                state.accentIdx = 1
                state.accentColor = nil
                state.bgIdx = 1
                state.bgColor = nil
                state.grid = true
                state.showDate = true
                state.use24h = true
                state.showBatteryPct = true
                state.showTrash = false
                state.snapToGrid = true
                state.wallpaperImage = nil
                state.settingsColorField = nil
                state.settingsColorReplace = false
                state.settingsError = ""
                invalidateWallpaperCache()
                saveUiConfig()
            end)
        end
    end

    local function termCamera()
        put(2, 3, "AXIS WORLD SENSOR", C.accent)
        put(2, 5, clip("Biome: " .. getCleanBiome(), tw - 2), C.fg)
        put(2, 7, clip("Weather: " .. getCleanWeather(), tw - 2), C.fg)
        put(2, 9, clip("Time: " .. formatClock() .. "  Day " .. tostring(gameDayNumber()), tw - 2), C.muted)
        put(2, 11, clip("Mode: " .. (pocket and "Pocket" or "Terminal"), tw - 2), C.muted)
        put(2, th - 1, clip("F1 help | Esc close", tw - 2), C.muted)
    end

    local function termMonitor()
        local tabIdx = monitorTabIndex()
        local mtab = (MONITOR_TABS[tabIdx] and MONITOR_TABS[tabIdx].id) or "telemetry"
        local compactTabs = tw < 44
        -- Вкладки: [<] Tel Ren Prc Per [>]
        put(1, 3, "[<]", C.muted, C.panel)
        zone(1, 3, 3, 1, function() monitorCycleTab(-1) end)
        put(tw - 2, 3, "[>]", C.muted, C.panel)
        zone(tw - 2, 3, 3, 1, function() monitorCycleTab(1) end)
        local availX, availW = 5, math.max(4, tw - 8)
        local tabSpan = math.max(1, math.floor(availW / #MONITOR_TABS))
        for i, tdef in ipairs(MONITOR_TABS) do
            local lbl = monitorTabLabel(tdef, compactTabs)
            local tx = availX + (i - 1) * tabSpan
            local w = math.min(tabSpan, tw - 2 - tx + 1)
            if w >= 1 then
                local active = (i == tabIdx)
                local lt = clip(lbl, w)
                put(tx, 3, lt, active and C.accent or C.muted, active and C.card or C.panel)
                zone(tx, 3, math.max(1, #lt), 1, function() monitorSetTab(tdef.id) end)
            end
        end
        local y = 4
        if mtab == "telemetry" then
            local md = collectMonitorData()
            local usedTxt = formatStorageAmount(md.usedBytes, md.totalBytes)
            local totalTxt = formatStorageAmount(md.totalBytes, md.totalBytes)
            put(2, y, clip(Design.t("monitor_title"), tw - 2), C.accent); y = y + 1
            put(2, y, clip(Design.format("monitor_disk_used", usedTxt, totalTxt), tw - 2), C.fg); y = y + 1
            local ratio = 0
            if md.totalBytes > 0 then ratio = math.max(0, math.min(1, md.usedBytes / md.totalBytes)) end
            local barW = math.max(4, tw - 4)
            local fill = math.floor(barW * ratio + 0.5)
            put(2, y, clip(string.rep("#", fill) .. string.rep("-", math.max(0, barW - fill)), tw - 2), C.accent)
            local freeTxt = formatStorageAmount(md.freeBytes, md.totalBytes)
            y = y + 2
            put(2, y, clip("Free: " .. freeTxt, tw - 2), C.muted)
            y = y + 1
            if y <= th - 1 then put(2, y, clip(Design.t("monitor_up") .. ": " .. formatUptime(md.uptime)
                .. " | " .. Design.format("monitor_modules", md.modsLoaded, md.modsTotal), tw - 2), C.muted) end
            y = y + 2
            if y <= th - 1 then put(2, y, clip(Design.t("monitor_modem_title"), tw - 2), C.fg) end
            y = y + 1
            local wifiTxt
            if md.wirelessCount > 0 then
                wifiTxt = Design.t("monitor_on") .. " " .. (md.hasEnder and Design.t("monitor_modem_ender") or Design.t("monitor_modem_normal"))
            else
                wifiTxt = Design.t("monitor_off")
            end
            if y <= th - 1 then put(2, y, clip("ID:" .. tostring(md.computerId) .. " | " .. Design.t("monitor_wireless") .. ":" .. wifiTxt
                .. " | " .. Design.t("monitor_wired") .. ":" .. tostring(md.wiredCount), tw - 2), C.fg) end
            y = y + 1
            local distTxt = md.lastDist and string.format("%.1f", md.lastDist) or Design.t("monitor_no_data")
            if y <= th - 1 then put(2, y, clip("TX:" .. tostring(md.tx) .. " RX:" .. tostring(md.rx) .. " " .. Design.t("monitor_last_dist") .. ":" .. distTxt, tw - 2), C.fg) end
            y = y + 1
            if y <= th - 1 then put(2, y, clip(Design.format("monitor_groups", #md.periphNames, md.speakers, md.displays, md.monitors, md.detectors), tw - 2), C.muted) end
            y = y + 1
            if y <= th - 1 and th > 15 then
                local chTxt = (#md.channels > 0) and table.concat(md.channels, ",") or Design.t("monitor_no_data")
                put(2, y, clip(Design.format("monitor_channels", chTxt), tw - 2), C.muted)
            end
            if th > 17 and y + 2 <= th - 1 then
                local listTxt = (#md.periphList > 0) and table.concat(md.periphList, ", ") or Design.t("monitor_no_data")
                put(2, y + 2, clip(Design.format("monitor_periph_list", listTxt), tw - 2), C.muted)
            end
        elseif mtab == "render" then
            local ri = monitorRenderInfo()
            put(2, y, clip(Design.t("mon_tab_render"), tw - 2), C.accent); y = y + 1
            put(2, y, clip("Backend: " .. tostring(ri.backend), tw - 2), C.fg); y = y + 1
            if y <= th - 1 then put(2, y, clip("Sleep: " .. tostring(ri.displaySleep) .. " (" .. tostring(ri.trigger) .. ")", tw - 2), ri.renderEnabled and C.muted or C.accent) end
            y = y + 1
            if y <= th - 1 then put(2, y, clip("GPU: " .. (ri.gpuAvailable and (ri.gpuEnabled and "ON" or "OFF") or "No GPU") .. " " .. tostring(W) .. "x" .. tostring(H), tw - 2), C.muted) end
            y = y + 1
            if y <= th - 1 then put(2, y, clip("drawCalls: " .. tostring(ri.drawCalls) .. " idle:" .. (ri.idleSec > 0 and (tostring(ri.idleSec) .. "s") or "Never"), tw - 2), C.muted) end
            y = y + 1
            if y <= th - 1 then put(2, y, clip(tostring(ri.playerInfo), tw - 2), C.fg) end
            y = y + 1
            if y <= th - 1 then
                local aa = type(state) == "table" and state.audioApp or nil
                if type(aa) == "table" then put(2, y, clip("Audio: " .. tostring(aa.status or "stopped") .. " " .. tostring(aa.name or ""), tw - 2), C.muted) end
            end
        elseif mtab == "processes" then
            local procs = monitorGetProcesses()
            state.monitorProcSel = clamp(math.floor(tonumber(state.monitorProcSel) or 1), 1, math.max(1, #procs))
            put(2, y, clip(Design.t("mon_tab_processes") .. " (" .. tostring(#procs) .. ")", tw - 2), C.accent); y = y + 1
            local maxRows = math.max(1, th - 1 - y + 1)
            local sel = state.monitorProcSel
            local scroll = clamp(sel - 1, 0, math.max(0, #procs - maxRows))
            for slot = 1, math.min(maxRows, #procs - scroll) do
                local idx = scroll + slot
                local pr = procs[idx]
                local ry = y + slot - 1
                if ry > th - 1 then break end
                local isSel = (idx == sel)
                local killTok = "[X]"
                local labelW = math.max(1, tw - 2 - #killTok - 1)
                local lbl = clip((pr.status == "active" and "*" or " ") .. tostring(pr.label), labelW)
                put(1, ry, isSel and ">" or " ", isSel and C.accent or C.muted, isSel and C.card or C.bg)
                put(2, ry, lbl, isSel and C.fg or C.muted, isSel and C.card or C.bg)
                put(tw - #killTok + 1, ry, killTok, pr.status == "active" and C.accent or C.muted, isSel and C.card or C.bg)
                local pIdx = idx
                zone(1, ry, math.max(1, tw - #killTok - 1), 1, function() state.monitorProcSel = pIdx end)
                local closeFn = pr.close
                zone(tw - #killTok + 1, ry, #killTok, 1, function()
                    if type(closeFn) == "function" then closeFn() end
                end)
            end
        elseif mtab == "periph" then
            local pi = monitorPeriphInfo()
            put(2, y, clip(Design.t("mon_tab_periph") .. " (" .. tostring(pi.total) .. ")", tw - 2), C.accent); y = y + 1
            put(2, y, clip("GPU:" .. pi.gpu .. " Mon:" .. pi.monitors .. " Disp:" .. pi.displays, tw - 2), C.fg); y = y + 1
            if y <= th - 1 then put(2, y, clip("Spk:" .. pi.speakers .. " Prn:" .. pi.printers .. " Det:" .. pi.detectors, tw - 2), C.fg) end
            y = y + 1
            if y <= th - 1 then put(2, y, clip("Modems:" .. pi.modems .. " WiFi:" .. pi.wireless .. " Wire:" .. pi.wired, tw - 2), C.muted) end
            y = y + 1
            for i = 1, #pi.list do
                if y > th - 1 then break end
                put(2, y, clip(tostring(pi.list[i]), tw - 2), C.muted)
                y = y + 1
            end
        end
        put(2, th - 1, clip("F1 help | Esc close", tw - 2), C.muted)
    end

    local function termRedstone()
        syncRedstoneGate()
        local function cycleSide(cur)
            for idx, s in ipairs(rsSides) do
                if s == cur then return rsSides[(idx % #rsSides) + 1] end
            end
            return rsSides[1]
        end
        put(2, 3, "COMPARATOR", C.accent)
        put(2, 4, clip(string.format("IN:%s  OUT:%s", state.rsInSide, state.rsOutSide), tw - 2), C.fg)
        local gateTxt = "Gate: " .. (state.rsGatePass and "ON" or "OFF") .. " [Space]"
        put(2, 5, gateTxt, state.rsGatePass and C.accent or C.muted)
        zone(2, 5, #gateTxt, 1, function()
            state.rsGatePass = not state.rsGatePass
            if not state.rsGatePass then writeAnalogSide(state.rsOutSide, 0) end
            syncRedstoneGate()
        end)
        put(2, 6, "[Cycle IN]", C.muted)
        zone(2, 6, 10, 1, function()
            state.rsInSide = cycleSide(state.rsInSide)
            notifyRedstoneSettingsChanged()
            syncRedstoneGate()
        end)
        put(14, 6, "[Cycle OUT]", C.muted)
        zone(14, 6, 11, 1, function()
            state.rsOutSide = cycleSide(state.rsOutSide)
            notifyRedstoneSettingsChanged()
            syncRedstoneGate()
        end)
        local y = 8
        for _, side in ipairs(rsSides) do
            if y > th - 2 then break end
            local isOn = redstone.getOutput(side)
            put(2, y, side:upper(), C.fg)
            put(tw - 5, y, isOn and "[ON] " or "[OFF]", isOn and C.accent or C.muted)
            zone(1, y, tw, 1, function()
                if side == state.rsOutSide and state.rsGatePass then state.rsGatePass = false end
                redstone.setOutput(side, not isOn)
                syncRedstoneGate()
            end)
            y = y + 1
        end
    end

    local function termMusic()
        local spk = getBestSpeaker()
        local cur = synthPresets[state.synthIdx]
        fill(1, 3, tw, 1, C.panel)
        put(2, 3, clip(cur and cur.name or "Synth", tw - 12), C.accent, C.panel)
        put(tw - 6, 3, "[<]", C.muted, C.panel)
        zone(tw - 6, 3, 3, 1, function() synthCyclePreset(-1) end)
        put(tw - 2, 3, "[>]", C.muted, C.panel)
        zone(tw - 2, 3, 3, 1, function() synthCyclePreset(1) end)
        put(2, 4, clip((spk and "SPEAKER OK" or "NO SPEAKER") .. " | " .. state.lastNotePlayed, tw - 2), C.muted)

        local y = 7
        local x = 2
        for i, n in ipairs(synthNotes) do
            if x + 2 <= tw then
                local tok = "[" .. n.lbl .. "]"
                put(x, y, tok, C.accent)
                put(x + 1, y + 1, n.key, C.muted)
                zone(x, y, 3, 2, function() playSynthNote(i) end)
            end
            x = x + 3
        end
        put(2, th - 1, clip("A S D F G H J - play notes | Esc", tw - 2), C.muted)
    end

    local function termPhoto()
        pc.applyTermPalette(state.pcPickerOpen and pc.pickerLiveColor() or nil)
        local pal = getPcPalette()
        local textMode = state.pcTermText == true or state.pcTermTextMode == true
        local hudRow, toolRow, colorRow = 3, 4, 5
        local btnRow = math.max(8, th - 1)
        local canvasRow = 6
        local canvasX = 2
        local viewCols = math.max(1, math.min(PC_W, tw - canvasX - 1))
        local viewRows = math.max(1, math.min(PC_H, btnRow - canvasRow))
        local maxVX = math.max(1, PC_W - viewCols + 1)
        local maxVY = math.max(1, PC_H - viewRows + 1)
        state.pcTermViewX = clamp(tonumber(state.pcTermViewX) or 1, 1, maxVX)
        state.pcTermViewY = clamp(tonumber(state.pcTermViewY) or 1, 1, maxVY)
        local vx, vy = state.pcTermViewX, state.pcTermViewY

        -- Статус-строка
        local toolName = Design.t("pc_tool_" .. tostring(state.pcTool))
        local statPre = toolName .. " " .. tostring(state.pcBrushSize) .. "px " .. pc.currentHex() .. " "
        local stat = pc.statusLine(statPre, tostring(state.pcStatus or ""), tw)
        fill(1, hudRow, tw, 1, C.panel)
        put(1, hudRow, stat, C.fg, C.panel)

        -- Панель инструментов [B][E][L][R][O][F][P]
        local toolDefs = {
            { "B", "brush" }, { "E", "erase" }, { "L", "line" }, { "R", "rect" },
            { "O", "ellipse" }, { "F", "fill" }, { "P", "pick" },
        }
        local tx = 1
        fill(1, toolRow, tw, 1, C.bg)
        for _, td in ipairs(toolDefs) do
            local tok = "[" .. td[1] .. "]"
            if tx + #tok - 1 <= tw then
                local act = state.pcTool == td[2]
                put(tx, toolRow, tok, act and C.accent or C.muted, act and C.card or C.bg)
                local tool = td[2]
                zone(tx, toolRow, #tok, 1, function() pc.selectTool(tool) end)
                tx = tx + #tok
            end
        end

        -- Пресеты цветов + [Color] + [TXT]/[BG]
        fill(1, colorRow, tw, 1, C.bg)
        local cx = 1
        for i = 1, math.min(8, #pal) do
            if cx > tw then break end
            local col = pal[i]
            local hex = pcTermHexCode(i)
            local fg = (state.pcColorIdx == i) and C.accent or C.bg
            if state.pcColorIdx == i then
                put(cx, colorRow, tostring(i), C.fg, hex)
                -- маркер выбранного цвета
                if cx == 1 and tw >= 2 then
                    -- оставляем цифру видимой, выделяем фон выбранного пресета
                end
            else
                put(cx, colorRow, tostring(i), C.fg, hex)
            end
            local idx = i
            zone(cx, colorRow, 1, 1, function() pc.setColorIndex(idx) end)
            cx = cx + 1
        end
        if cx < tw then cx = cx + 1 end
        local colorTok = "[Color]"
        if cx + #colorTok - 1 <= tw then
            local actPicker = state.pcPickerOpen == true
            put(cx, colorRow, colorTok, actPicker and C.accent or C.fg, actPicker and C.card or C.panel)
            zone(cx, colorRow, #colorTok, 1, function() pc.openPicker() end)
            cx = cx + #colorTok
        end
        if cx < tw then cx = cx + 1 end
        local modeTok = textMode and "[BG]" or "[TXT]"
        if cx + #modeTok - 1 <= tw then
            put(cx, colorRow, modeTok, C.muted, C.panel)
            zone(cx, colorRow, #modeTok, 1, function()
                state.pcTermText = not state.pcTermText
                state.pcTermTextMode = state.pcTermText
                state.pcStatus = state.pcTermText and "Text mode" or "Color background mode"
            end)
        end

        -- Холст (видимая область 32x20; прокрутка стрелками)
        local overlay = pc.overlay()
        for r = 0, viewRows - 1 do
            local row = canvasRow + r
            local py = vy + r
            for c = 0, viewCols - 1 do
                local x = canvasX + c
                local px = vx + c
                local v = 0
                if overlay and overlay[py] and overlay[py][px] and overlay[py][px] ~= 0 then
                    v = overlay[py][px]
                else
                    v = pc.sample(px, py)
                end
                if v > 0 and pal[v] then
                    local hex = pcTermHexCode(v)
                    if textMode then
                        put(x, row, "#", hex, C.bg)
                    else
                        put(x, row, " ", hex, hex)
                    end
                else
                    if textMode then
                        put(x, row, ".", C.line, C.bg)
                    else
                        put(x, row, " ", C.fg, C.bg)
                    end
                end
            end
        end
        state.pcTermCanvasRect = {
            x = canvasX, y = canvasRow, w = viewCols, h = viewRows,
            cellW = 6, cellH = 9, viewX = vx, viewY = vy, screenW = tw, screenH = th,
        }
        local function termCanvasPress(px, py, forceErase)
            if state.pcInput or state.pcPickerOpen then return end
            local d = {
                x = (canvasX - 1) * 6, y = (canvasRow - 1) * 9,
                cellW = 6, cellH = 9, viewX = vx, viewY = vy,
                forceErase = forceErase == true,
            }
            pc.press(d, px, py)
        end
        zone(canvasX, canvasRow, viewCols, viewRows,
            function(px, py) termCanvasPress(px, py, false) end,
            function(px, py) termCanvasPress(px, py, true) end)

        -- Нижняя панель действий
        fill(1, btnRow, tw, 1, C.panel)
        local bx = 1
        local function actBtn(tok, fn, col, altFn)
            if bx + #tok - 1 > tw then return end
            put(bx, btnRow, tok, col or C.accent, C.panel)
            zone(bx, btnRow, #tok, 1, fn, altFn)
            bx = bx + #tok
        end
        actBtn("[Clr]", function()
            pc.finish()
            pc.effect("clear")
            state.pcStatus = "Layer cleared"
        end)
        actBtn("[Save]", function() pc.pathPrompt("save") end)
        actBtn("[Open]", function() pc.pathPrompt("load") end)
        local function termPrintNow()
            local okP, msgP = doPrintPhotoCraft()
            state.pcStatus = tostring(msgP or (okP and "Printed" or "Print failed"))
        end
        actBtn("[Prn]", termPrintNow, nil, termPrintNow)
        if bx + 5 <= tw then
            put(bx, btnRow, clip("Arrows:pan", tw - bx + 1), C.muted, C.panel)
        end

        -- Модальный ввод пути/имени
        if state.pcInput then
            local input = state.pcInput
            local label = ({ save = "Save project", load = "Open project", rename = "Rename layer" })[input.kind] or "Input"
            local mw = math.min(tw, 24)
            local mh = 6
            local mx = math.max(1, math.floor((tw - mw) / 2) + 1)
            local my = math.max(4, math.floor((th - mh) / 2) + 1)
            zone(1, 1, tw, th, function() end)
            fill(mx, my, mw, mh, C.panel)
            for x = mx, mx + mw - 1 do
                TermBackend:termSet(x, my, "-", C.accent, C.panel)
                TermBackend:termSet(x, my + mh - 1, "-", C.accent, C.panel)
            end
            for yy = my + 1, my + mh - 2 do
                TermBackend:termSet(mx, yy, "|", C.accent, C.panel)
                TermBackend:termSet(mx + mw - 1, yy, "|", C.accent, C.panel)
            end
            put(mx + 2, my, clip(label, mw - 4), C.accent, C.panel)
            put(mx + 2, my + 2, clip(tostring(input.value or "") .. "_", mw - 4), C.fg, C.panel)
            local okTok, cancelTok = "[OK]", "[Cancel]"
            local okX = mx + 2
            put(okX, my + 4, okTok, C.accent, C.panel)
            zone(okX, my + 4, #okTok, 1, function() pc.confirm() end)
            local cancelX = okX + #okTok + 1
            put(cancelX, my + 4, cancelTok, C.muted, C.panel)
            zone(cancelX, my + 4, #cancelTok, 1, function() pc.cancelInput() end)
        end

        -- Модальный Color Picker (RGB + HEX + превью)
        if state.pcPickerOpen then
            local live = pc.pickerLiveColor()
            local liveHex = pcHexColor(live[1], live[2], live[3])
            local mw = math.min(tw, 24)
            local mh = 10
            local mx = math.max(1, math.floor((tw - mw) / 2) + 1)
            local my = math.max(3, math.floor((th - mh) / 2) + 1)
            zone(1, 1, tw, th, function() end)
            fill(mx, my, mw, mh, C.panel)
            for x = mx, mx + mw - 1 do
                TermBackend:termSet(x, my, "-", C.accent, C.panel)
                TermBackend:termSet(x, my + mh - 1, "-", C.accent, C.panel)
            end
            for yy = my + 1, my + mh - 2 do
                TermBackend:termSet(mx, yy, "|", C.accent, C.panel)
                TermBackend:termSet(mx + mw - 1, yy, "|", C.accent, C.panel)
            end
            put(mx + 2, my, clip("Color Picker", mw - 4), C.accent, C.panel)
            -- Превью
            put(mx + 1, my + 1, "Preview", C.muted, C.panel)
            local pvX = mx + 9
            if pvX + 1 <= mx + mw - 2 then
                put(pvX, my + 1, "  ", C.fg, pcTermHexCode(13))
                put(pvX + 2, my + 1, liveHex, C.fg, C.panel)
            end
            local fields = {
                { id = "hex", label = "HEX", row = my + 2 },
                { id = "r",   label = "R",   row = my + 3 },
                { id = "g",   label = "G",   row = my + 4 },
                { id = "b",   label = "B",   row = my + 5 },
            }
            for _, fld in ipairs(fields) do
                local active = state.pcPickerField == fld.id
                local val = pc.pickerValueText(fld.id)
                if active then
                    fill(mx + 1, fld.row, mw - 2, 1, C.card)
                end
                put(mx + 2, fld.row, fld.label, active and C.accent or C.muted, active and C.card or C.panel)
                put(mx + 6, fld.row, clip(val, math.max(1, mw - 8)), active and C.accent or C.fg, active and C.card or C.panel)
                local fieldId = fld.id
                zone(mx + 1, fld.row, mw - 2, 1, function() pc.pickerSetField(fieldId) end)
            end
            if state.pcPickerError and state.pcPickerError ~= "" then
                put(mx + 2, my + 6, clip(state.pcPickerError, mw - 4), C.err, C.panel)
            end
            local applyTok, cancelTok = "[" .. Design.t("menu_apply") .. "]", "[" .. Design.t("btn_cancel") .. "]"
            local apX = mx + 2
            put(apX, my + 7, applyTok, C.accent, C.panel)
            zone(apX, my + 7, tlen(applyTok), 1, function() pc.pickerApply() end)
            local caX = apX + tlen(applyTok) + 1
            put(caX, my + 7, cancelTok, C.muted, C.panel)
            zone(caX, my + 7, tlen(cancelTok), 1, function() pc.pickerCancel() end)
            put(mx + 2, my + 8, clip("Tab:field Enter:OK Esc", mw - 4), C.muted, C.panel)
        end
    end

    local function termVideo()
        -- Объединённый «Видео» (Stream + Displays): строки из MediaPlayer.termLines
        local yy = 4
        local L = (MediaPlayer and MediaPlayer.localState) and MediaPlayer.localState() or nil
        if L and L.source ~= "" and (L.kind == "frames" or L.kind == "animation") then
            local img = MediaPlayer.localFrameImage()
            if type(img) == "table" and #img > 0 then
                local rows, cols = #img, 0
                for i = 1, #img do
                    if type(img[i]) == "table" and #img[i] > cols then cols = #img[i] end
                end
                local maxW = math.max(4, tw - 4)
                local maxH = math.max(2, math.floor((th - 5) * 0.45))
                if rows > 0 and cols > 0 then
                    local cw = math.max(1, math.floor(maxW / cols))
                    local ch = math.max(1, math.floor(maxH / rows))
                    local dw, dh = cw * cols, ch * rows
                    local ox, oy = math.floor((tw - dw) / 2) + 1, 4
                    for y = 1, math.min(rows, maxH) do
                        for x = 1, math.min(cols, maxW) do
                            local hx = MediaPlayer.imageHex(img[y][x])
                            if hx then fill(ox + (x - 1) * cw, oy + (y - 1) * ch, cw, ch, hx) end
                        end
                    end
                    yy = oy + dh + 1
                end
            end
        end
        local lines = (MediaPlayer and MediaPlayer.termLines) and MediaPlayer.termLines("video") or { Design.t("video_title") }
        for _, line in ipairs(lines) do
            if yy < th - 1 then
                put(2, yy, clip(tostring(line), tw - 2), C.fg)
                yy = yy + 1
            end
        end
        local ps = player and player.state or nil
        if ps and yy < th - 1 then
            local wsTxt = (ps.url ~= "" and ps.url or Design.t("video_no_server"))
                .. " [" .. tostring(ps.status or "idle") .. "]"
            put(2, yy, clip(wsTxt, tw - 2), C.muted)
        end
        put(2, th - 1, clip("Esc close", tw - 2), C.muted)
    end

    local function drawTermWindow()
        local winId = state.activeWin
        local info = getAppInfo(winId)
        local pock = (pocket ~= nil) or pocketDevice
        local armed = state.moveArm and state.moveArm.id == winId
        local headBg = armed and C.card or C.panel
        fill(1, 2, tw, 1, headBg)
        put(2, 2, info.termIcon or (Icons and Icons.term and Icons.term(info.icon or winId)) or "(*)", C.accent, headBg)
        local showQuick = (not pock) and tw >= 50
        local titleW = math.max(2, pock and (tw - 16) or (tw - 20 - (showQuick and 15 or 0)))
        put(math.min(6, math.max(2, tw - titleW - 1)), 2, clip(info.title, titleW), C.fg, headBg)

        local bx = tw - 2
        put(bx, 2, "[x]", C.accent, headBg)
        zone(bx, 2, 3, 1, function()
            state.drag = nil
            closeApp(winId)
        end)
        if pock then
            local lay = state.pocketWinLayout or "full"
            local tok = "[" .. (lay == "top" and "T" or (lay == "bottom" and "B" or "F")) .. "]"
            put(bx - 4, 2, tok, C.accent, headBg)
            zone(bx - 4, 2, 3, 1, function() cyclePocketWindowLayout(winId) end)
            put(bx - 8, 2, "[-]", C.muted, headBg)
            zone(bx - 8, 2, 3, 1, function()
                state.activeWin = nil
                state.drag = nil
            end)
        else
            put(bx - 4, 2, "[+]", armed and C.accent or C.muted, headBg)
            zone(bx - 4, 2, 3, 1, function()
                state.layoutMenu = { id = winId }
                state.drag = nil
            end)
            put(bx - 8, 2, "[-]", C.muted, headBg)
            zone(bx - 8, 2, 3, 1, function()
                state.activeWin = nil
                state.drag = nil
            end)
            local mvTok = "<>"
            local mvX = math.max(6, bx - 12)
            put(mvX, 2, mvTok, armed and C.accent or (C.fg), headBg)
            local scrRef = currentRenderDisplay
            local z = zone(mvX, 2, #mvTok, 1, function(ax, ay)
                handleMoveButtonClick(winId, ax, ay, scrRef)
            end)
            if z then z.moveArmId = winId end
            if showQuick then
                local qx = bx - 12 - 15
                local quick = { {"[L]", "left"}, {"[R]", "right"}, {"[1]", "tl"}, {"[2]", "tr"}, {"[F]", "full"} }
                for qi, q in ipairs(quick) do
                    local txq = qx + (qi - 1) * 3
                    local qActive = (state.winSnapped == q[2])
                    if txq >= 1 and txq + 2 <= tw then
                        put(txq, 2, q[1], qActive and C.bg or C.fg, qActive and C.accent or headBg)
                        local zoneName = q[2]
                        zone(txq, 2, 3, 1, function()
                            snapWindowToZone(winId, zoneName)
                            state.layoutMenu = nil
                            state.drag = nil
                        end)
                    end
                end
            end
        end
        if armed then
            for x = 1, tw do
                if x == 1 or x == tw then TermBackend:termSet(x, 2, "|", C.accent, headBg) end
            end
        end

        if Store and winId == Store.appId then
            Store.termRender(tw, 4, th, put, zone, clip, C)
        elseif Store and Store.isUserApp and Store.isUserApp(winId) then
            local lines = Store.termLines(winId)
            local yy = 4
            for _, line in ipairs(lines) do
                if yy < th - 1 then
                    put(2, yy, clip(tostring(line), tw - 2), C.fg)
                    yy = yy + 1
                end
            end
            if #lines == 0 then put(2, 4, clip(Design.t("mod_status_none"), tw - 2), C.muted) end
        elseif winId == "chat" then termChat()
        elseif winId == "system" then termFiles()
        elseif winId == "terminal" then termConsole()
        elseif winId == "calculator" then termCalc()
        elseif winId == "notes" then termNotes()
        elseif winId == "timer" then termTimer()
        elseif winId == "settings" then termSettings()
        elseif winId == "camera" then termCamera()
        elseif winId == "monitor" then termMonitor()
        elseif winId == "redstone" then termRedstone()
        elseif winId == "music" then termMusic()
        elseif winId == "audio" then renderTermAudio(tw, th, put, zone, clip, C)
        elseif winId == "photocraft" then termPhoto()
        elseif winId == "video" then termVideo()
        elseif type(Asksis) == "table" and type(Asksis.isApp) == "function" and Asksis.isApp(winId) then
            Asksis.renderTerm(tw, th, put, zone, clip, C)
        elseif type(PixelPlayer) == "table" and PixelPlayer.isApp(winId) then
            PixelPlayer.renderTerm(tw, th, put, zone, clip, C)
        elseif type(Chess) == "table" and type(Chess.isApp) == "function" and Chess.isApp(winId) then
            Chess.renderTerm(tw, th, put, zone, clip, C)
        elseif type(Axion) == "table" and type(Axion.isApp) == "function" and Axion.isApp(winId) then
            -- Axion обычно рисуется в полноэкранном режиме; здесь — краткая карточка,
            -- когда поверх открыт лаунчер/справка.
            put(2, 4, "AXION", C.accent)
            put(2, 6, clip("Falling blocks - close overlay to play", tw - 4), C.muted)
        elseif ExtApps.isApp(winId) then
            local lines = ExtApps.termLines(winId)
            local yy = 4
            for _, line in ipairs(lines) do
                if yy < th - 1 then
                    put(2, yy, clip(line, tw - 2), C.fg)
                    yy = yy + 1
                end
            end
            if #lines == 0 then put(2, 4, clip(Design.t("mod_status_none"), tw - 2), C.muted) end
        elseif Vista.isApp(winId) then
            local lines = Vista.termLines(winId)
            local yy = 4
            for _, line in ipairs(lines) do
                if yy < th - 1 then
                    put(2, yy, clip(tostring(line), tw - 2), C.fg)
                    yy = yy + 1
                end
            end
            if #lines == 0 then put(2, 4, clip(Design.t("mod_status_none"), tw - 2), C.muted) end
        elseif Minions.isApp(winId) then
            local lines = Minions.termLines(winId)
            local yy = 4
            for _, line in ipairs(lines) do
                if yy < th - 1 then
                    put(2, yy, clip(tostring(line), tw - 2), C.fg)
                    yy = yy + 1
                end
            end
            if #lines == 0 then put(2, 4, clip(Design.t("mod_status_none"), tw - 2), C.muted) end
        elseif axisGames.isApp(winId) then
            axisGames.drawTerm(winId, { tw = tw, th = th, C = C, fill = fill, put = put, zone = zone, clip = clip })
        end
    end

    local function drawTermHelp()
        local lines = {
            Design.t("help_t_term1"),
            Design.t("help_t_term2"),
            Design.t("help_t_term3"),
            Design.t("help_t_term4"),
            Design.t("help_t_term5"),
            Design.t("help_t_term6"),
            Design.t("help_t_term7"),
            Design.t("help_t_term8"),
            Design.t("help_t_term9"),
            Design.t("help_t_term10"),
        }
        local w = math.min(tw, 30)
        local h = math.min(th, #lines + 4)
        local x0 = math.floor((tw - w) / 2) + 1
        local y0 = math.floor((th - h) / 2) + 1
        fill(x0, y0, w, h, C.panel)
        for x = x0, x0 + w - 1 do
            TermBackend:termSet(x, y0, "-", C.accent, C.panel)
            TermBackend:termSet(x, y0 + h - 1, "-", C.accent, C.panel)
        end
        for y = y0 + 1, y0 + h - 2 do
            TermBackend:termSet(x0, y, "|", C.accent, C.panel)
            TermBackend:termSet(x0 + w - 1, y, "|", C.accent, C.panel)
        end
        put(x0 + 2, y0 + 1, "Keyboard", C.fg, C.panel)
        for i, line in ipairs(lines) do
            local yy = y0 + 2 + i - 1
            if yy <= y0 + h - 2 then
                put(x0 + 2, yy, clip(line, w - 4), C.muted, C.panel)
            end
        end
        addZone(0, 0, tw * 6, th * 9, function() state.helpOpen = false end)
    end

    -- Терминальная экранная клавиатура (для покета и терминального режима)
    local function drawTermKeyboard()
        local layout = kbCurrent()
        local rows = {}
        for ri, r in ipairs(layout.rows) do
            local out = {}
            for _, k in ipairs(r) do
                if k ~= "SHIFT" then out[#out + 1] = k end
            end
            if ri == 1 then out[#out + 1] = "BS" end
            rows[#rows + 1] = out
        end
        rows[#rows + 1] = { layout.code, "SPACE", "OK", "X" }
        local top = math.max(2, th - #rows + 1)
        fill(1, top - 1, tw, #rows + 1, C.panel)
        for x = 1, tw do TermBackend:termSet(x, top - 1, "-", C.line, C.panel) end
        for rIdx, rKeys in ipairs(rows) do
            local y = top + rIdx - 1
            local widths, total = {}, 0
            local lastRow = (rIdx == #rows)
            for i, k in ipairs(rKeys) do
                local w
                if lastRow then
                    if i == 1 then w = 4
                    elseif i == 3 then w = 4
                    elseif i == 4 then w = 2
                    else w = math.max(4, tw - 12) end
                elseif k == "BS" then w = 3
                else w = 2 end
                widths[i] = w
                total = total + w
            end
            local x = math.max(1, math.floor((tw - total) / 2) + 1)
            for i, k in ipairs(rKeys) do
                local w = widths[i]
                local keyTxt = termSafe(k)
                if #keyTxt > w then keyTxt = keyTxt:sub(1, w) end
                if k == "SPACE" then
                    put(x, y, clip("[  ]", w), C.muted, C.card)
                elseif lastRow then
                    put(x, y, clip(keyTxt, w), (k == "OK" or k == "X") and C.accent or C.fg, C.card)
                else
                    put(x, y, clip(keyTxt, w), k == "BS" and C.accent or C.fg, C.panel)
                end
                local key = k
                zone(x, y, w, 1, function()
                    if key == "BS" then
                        backspaceActive()
                    elseif key == layout.code then
                        kbCycle(1)
                    elseif key == "SPACE" then
                        typeTextIntoActive(" ")
                    elseif key == "X" then
                        state.kbOpen = false
                    elseif key == "OK" then
                        if state.activeWin == "chat" then axisChat.submit()
                        elseif state.activeWin == "terminal" then
                            local cmd = state.consoleInput
                            state.consoleInput = ""
                            runConsoleCommand(cmd)
                        elseif state.activeWin == "notes" then
                            local nf = getNotesField()
                            TextInput.insertNewline(nf)
                            state.noteText = nf.text
                        elseif state.activeWin and Vista.isApp(state.activeWin) then
                            Vista.submit()
                        elseif state.activeWin and Minions.isApp(state.activeWin) then
                            Minions.submit()
                        elseif state.activeWin and ExtApps.isApp(state.activeWin) then
                            ExtApps.submit(state.activeWin)
                        elseif state.activeWin and Store and Store.isUserApp and Store.isUserApp(state.activeWin) then
                            if Store.postEvent then Store.postEvent(state.activeWin, "key", keys.enter) end
                        elseif state.activeWin and type(Asksis) == "table" and Asksis.isApp(state.activeWin) then
                            Asksis.submit()
                        else
                            state.kbOpen = false
                        end
                    else
                        typeTextIntoActive(key)
                    end
                end)
                x = x + w
            end
        end
    end

    -- -= Сборка кадра =-
    local function termWindowOnThisScreen()
        local winId = state.activeWin
        if not winId then return false end
        if #(Screens and Screens.displays or {}) <= 1 then return true end
        local r = state.winRects and state.winRects[winId]
        local scr = currentRenderDisplay or (Screens and Screens.primary)
        if not r or not scr then return true end
        local v = screenViewportRect(scr)
        local cxw, cyw = r.x + r.w / 2, r.y + r.h / 2
        return cxw >= v.x and cxw <= v.x + v.w and cyw >= v.y and cyw <= v.y + v.h
    end
    -- Axion: полноэкранный term-режим (стакан 10x18 + панель), строго без gpu.*
    if state.activeWin == "axion" and type(Axion) == "table" and type(Axion.isApp) == "function" and Axion.isApp("axion")
        and not state.startOpen and not state.helpOpen and not state.layoutMenu and not state.volumeOpen and not state.context then
        if type(Axion.renderTerm) == "function" then pcall(Axion.renderTerm, tw, thFull, put, zone, clip, C) end
        if type(renderTermNotifications) == "function" then pcall(renderTermNotifications, tw, thFull, put, zone, clip, C) end
        TermBackend:present()
        return
    end
    local showWin = termWindowOnThisScreen()
    drawTopBar()
    if showWin then
        local winIdNow = state.activeWin
        local pockNow = (pocket ~= nil) or pocketDevice
        local layNow = state.pocketWinLayout or "full"
        if pockNow and layNow ~= "full" then
            local winZoneStart = #hitZones + 1
            termZoneSink = {}
            drawTermWindow()
            local sink = termZoneSink
            termZoneSink = nil
            local halfH = math.max(4, math.floor((th - 2) / 2))
            local srcY, srcH, dstY, clearFrom, clearTo, dyRows
            if layNow == "top" then
                srcY, srcH, dstY = 2, halfH, 2
                clearFrom, clearTo, dyRows = 2 + halfH, th - 1, 0
            else
                srcY, srcH = 2, halfH
                dstY = th - halfH
                clearFrom, clearTo, dyRows = 2, dstY - 1, dstY - 2
            end
            TermBackend:termMoveRows(srcY, srcH, dstY, clearFrom, clearTo, C.bg)
            -- Обрезка/сдвиг хитбоксов окна под видимую область
            local vyOff = ZoneOffsetY or 0
            local srcTop = (srcY - 1) * 9
            local srcBottom = (srcY + srcH) * 9
            local shiftPx = dyRows * 9
            local function clipZone(z)
                if type(z) ~= "table" then return end
                local top = (tonumber(z.y1) or 0) - vyOff
                local bot = (tonumber(z.y2) or 0) - vyOff
                local nTop = math.max(top, srcTop)
                local nBot = math.min(bot, srcBottom)
                if nBot <= nTop then
                    z.y1, z.y2 = -100000, -100000
                    z.action, z.alt = nil, nil
                    return
                end
                z.y1, z.y2 = nTop + shiftPx + vyOff, nBot + shiftPx + vyOff
                if shiftPx ~= 0 then
                    local origAction, origAlt = z.action, z.alt
                    if type(origAction) == "function" then
                        z.action = function(ax, ay) return origAction(ax, (tonumber(ay) or 0) - shiftPx) end
                    end
                    if type(origAlt) == "function" then
                        z.alt = function(ax, ay) return origAlt(ax, (tonumber(ay) or 0) - shiftPx) end
                    end
                end
            end
            local nHZ = #hitZones
            for zi = winZoneStart, nHZ do
                local z = hitZones[zi]
                if z and (not sink or (function() for _, sz in ipairs(sink) do if sz == z then return true end end return false end)()) then
                    clipZone(z)
                end
            end
        else
            drawTermWindow()
        end
    end
    if state.startOpen then
        drawTermLauncher()
    else
        if not showWin then
            local bigY = math.max(4, math.floor(th * 0.30))
            local timeStr = gameTimeStr()
            local drawn = drawBigClock(bigY, timeStr, C.fg)
            if not drawn then
                centerPut(bigY + 1, timeStr, C.fg)
            end
            if state.showDate then
                centerPut(math.min(th - 3, bigY + 7), clip(gameDayText(), tw - 2), C.muted)
            end
        end
        drawTermDock()
    end
    -- Подсветка зоны привязки (символьная рамка ┌─┐) при перетаскивании
    if state.snapPreview and state.snapPreview.rect then
        local pr = state.snapPreview.rect
        local vx, vy = ZoneOffsetX or 0, ZoneOffsetY or 0
        local x1 = clamp(math.floor((pr.x - vx) / 6) + 1, 1, tw)
        local y1 = clamp(math.floor((pr.y - vy) / 9) + 1, 2, math.max(2, th - 1))
        local x2 = clamp(math.floor((pr.x + pr.w - 1 - vx) / 6) + 1, 1, tw)
        local y2 = clamp(math.floor((pr.y + pr.h - 1 - vy) / 9) + 1, 2, math.max(2, th - 1))
        if x2 > x1 and y2 > y1 then
            for x = x1 + 1, x2 - 1 do
                TermBackend:termSet(x, y1, "-", C.accent, C.panel)
                TermBackend:termSet(x, y2, "-", C.accent, C.panel)
            end
            for y = y1 + 1, y2 - 1 do
                TermBackend:termSet(x1, y, "|", C.accent, C.panel)
                TermBackend:termSet(x2, y, "|", C.accent, C.panel)
            end
            TermBackend:termSet(x1, y1, "+", C.accent, C.panel)
            TermBackend:termSet(x2, y1, "+", C.accent, C.panel)
            TermBackend:termSet(x1, y2, "+", C.accent, C.panel)
            TermBackend:termSet(x2, y2, "+", C.accent, C.panel)
        end
    end
    -- Меню быстрой раскладки окна в termBackend
    if state.layoutMenu then
        local wid = state.layoutMenu.id or state.activeWin
        local menuW = math.min(tw, 25)
        local mx = math.max(1, math.floor((tw - menuW) / 2) + 1)
        local my = math.max(3, math.min(th - 5, 6))
        zone(1, 1, tw, th, function() state.layoutMenu = nil end)
        zone(mx, my, menuW, 4, function() end)
        fill(mx, my, menuW, 4, C.panel)
        for x = mx, mx + menuW - 1 do
            TermBackend:termSet(x, my, "-", C.accent, C.panel)
            TermBackend:termSet(x, my + 3, "-", C.accent, C.panel)
        end
        put(mx + 2, my + 1, clip(Design.getLanguage() == "ru" and "Раскладка окна" or "Window layout", menuW - 4), C.accent, C.panel)
        local opts = { { "L", "left" }, { "R", "right" }, { "1", "tl" }, { "2", "tr" }, { "3", "bl" }, { "4", "br" }, { "F", "full" } }
        local bxm = mx + 1
        for _, op in ipairs(opts) do
            local tok = "[" .. op[1] .. "]"
            if bxm + #tok - 1 <= mx + menuW - 1 then
                put(bxm, my + 2, tok, C.fg, C.panel)
                local zoneName = op[2]
                zone(bxm, my + 2, #tok, 1, function()
                    snapWindowToZone(wid, zoneName)
                    state.layoutMenu = nil
                end)
                bxm = bxm + #tok + 1
            end
        end
    end
    if state.kbOpen and canUseScreenKeyboard() and (state.activeWin == "chat" or state.activeWin == "notes" or state.activeWin == "terminal") then
        drawTermKeyboard()
    end
    if state.helpOpen then
        drawTermHelp()
    end
    if state.scriptPrompt then
        local pr = state.scriptPrompt
        local w = math.min(math.max(10, tw - 2), 30)
        local h = math.min(math.max(6, th - 2), 8)
        local x0 = math.floor((tw - w) / 2) + 1
        local y0 = math.floor((th - h) / 2) + 1
        fill(x0, y0, w, h, C.panel)
        for x = x0, x0 + w - 1 do
            TermBackend:termSet(x, y0, "-", C.accent, C.panel)
            TermBackend:termSet(x, y0 + h - 1, "-", C.accent, C.panel)
        end
        for y = y0 + 1, y0 + h - 2 do
            TermBackend:termSet(x0, y, "|", C.accent, C.panel)
            TermBackend:termSet(x0 + w - 1, y, "|", C.accent, C.panel)
        end
        put(x0 + 2, y0 + 1, clip(Design.t("save_as_app_q"), w - 4), C.accent, C.panel)
        put(x0 + 2, y0 + 3, clip(tostring(pr.name or pr.path or ""), w - 4), C.muted, C.panel)
        local yesLabel = "[ " .. Design.t("btn_yes") .. " ]"
        local noLabel = "[ " .. Design.t("btn_no") .. " ]"
        local yesX = x0 + math.max(2, math.floor((w - #yesLabel - #noLabel - 2) / 2))
        put(yesX, y0 + h - 2, yesLabel, C.accent, C.panel)
        zone(yesX, y0 + h - 2, #yesLabel, 1, function() resolveScriptPrompt(true) end)
        local noX = yesX + #yesLabel + 2
        put(noX, y0 + h - 2, noLabel, C.fg, C.panel)
        zone(noX, y0 + h - 2, #noLabel, 1, function() resolveScriptPrompt(false) end)
    end
    if screenIdentifyActive and screenIdentifyActive() then
        local role = currentRenderRole or "primary"
        local num = (role == "secondary") and "2" or "1"
        local cw, ch = 7, 6
        local x0 = math.max(1, tw - cw + 1)
        local y0 = math.max(1, th - ch + 1)
        fill(x0, y0, cw, ch, C.card)
        for x = x0, x0 + cw - 1 do
            TermBackend:termSet(x, y0, "-", C.accent, C.card)
            TermBackend:termSet(x, y0 + ch - 1, "-", C.accent, C.card)
        end
        for yy = y0 + 1, y0 + ch - 2 do
            TermBackend:termSet(x0, yy, "|", C.accent, C.card)
            TermBackend:termSet(x0 + cw - 1, yy, "|", C.accent, C.card)
        end
        local glyph = GLYPHS and GLYPHS[num]
        if type(glyph) == "table" then
            local gx = x0 + math.floor((cw - 3) / 2)
            for row = 1, #glyph do
                put(gx, y0 + row, glyph[row], C.accent, C.card)
            end
        end
        put(x0 + 1, y0 + 2, num, C.fg, C.card)
    end
    if state.runOpen and (currentRenderRole or "primary") == "primary" then
        renderTermRun(tw, th, put, zone, clip, C)
    end
    -- Системные toast-уведомления (Chess и др.) — поверх всего, кликабельны в termBackend/Pocket
    if #getNotifications() > 0 then
        renderTermNotifications(tw, th, put, zone, clip, C)
    end
    TermBackend:present()
end


pcall(tickBootSpinner)
pcall(bootFinishWait)
-- 9. Главный цикл событий
if not isTermBridge then
    term.clear()
    term.setCursorPos(1, 1)
    print(string.format("[AXIS 1] Shell Active (%dx%d px | %s).", W, H, isPocket and "Pocket" or "Desktop"))
    print("Modems detected: " .. tostring(#attachedModems))
end
Modules.refresh()
if type(Chess) == "table" and type(Chess.ensure) == "function" then pcall(Chess.ensure) end
syncRedstoneGate()
state.lastUserActivity = os.clock()
tickRenderSleep(os.clock())
updateSharedClock()
renderFrame()

lastPressTime = 0
lastTimeKey = gameTimeStr() .. "|" .. tostring(gameDayNumber()) .. "|" .. Design.getLanguage()
lastModemCheck = 0

-- Нормализация направления прокрутки: 1 — вниз, -1 — вверх
function getScrollDir(ev, p1)
    if type(ev) == "table" then
        -- Поле direction трактуем в каноническом виде: 1/down — вниз, -1/up — вверх
        local d0 = ev.direction
        if type(d0) == "number" and d0 ~= 0 then return d0 > 0 and 1 or -1 end
        if type(d0) == "string" then
            local s0 = d0:lower():gsub("^%s+", ""):gsub("%s+$", "")
            if s0 == "down" or s0 == "scroll_down" or s0 == "wheel_down" or s0 == "+" then return 1 end
            if s0 == "up" or s0 == "scroll_up" or s0 == "wheel_up" or s0 == "-" then return -1 end
            local n0 = tonumber(s0)
            if n0 and n0 ~= 0 then return n0 > 0 and 1 or -1 end
        end
        local cand = ev.delta
        if cand == nil then cand = ev.scroll end
        if cand == nil then cand = ev.dir end
        if cand == nil then cand = ev.value end
        if cand ~= nil then
            local d = Tactility.normalizeScrollDir(cand)
            if d ~= nil then return d end
        end
        -- DirectGPU 1.0.x: mouse_scroll = { type, x, y, button=±1 } (-1 — вниз, +1 — вверх)
        local btn = ev.button
        if type(btn) == "number" and btn ~= 0 then
            local d = Tactility.normalizeScrollDir(btn)
            if d ~= nil then return d end
        end
        if ev[2] ~= nil then
            local d = Tactility.normalizeScrollDir(ev[2])
            if d ~= nil then return d end
        end
        return nil
    end
    return Tactility.normalizeScrollDir(p1)
end

-- ===== Прокрутка меню «Пуск»: общий clamp и синхронизация с ползунком/стрелками =====
function resetLauncherScroll()
    state.launcherRowOffset = 0
    state.launcherScrollY = 0
end

function launcherMaxOffset(count)
    return math.max(0, math.ceil((tonumber(count) or 0) / 3) - 2)
end

function launcherSetOffset(newOff, count, syncSel)
    local maxOff = launcherMaxOffset(count)
    local off = clamp(math.floor(tonumber(newOff) or 0), 0, maxOff)
    if maxOff <= 0 then off = 0 end
    local changed = off ~= (tonumber(state.launcherRowOffset) or 0)
    state.launcherRowOffset = off
    state.launcherScrollY = off
    if syncSel and count and count > 0 then
        state.launcherSel = clamp(off * 3 + 1, 1, count)
    end
    return changed
end

function launcherMenuContains(cx, cy)
    local r = state.launcherMenuRect
    if not r then return true end
    if type(cx) ~= "number" or type(cy) ~= "number" then return true end
    return cx >= r.x1 and cx <= r.x2 and cy >= r.y1 and cy <= r.y2
end

function launcherListContains(cx, cy)
    local r = state.launcherListRect
    if not r then return true end
    if type(cx) ~= "number" or type(cy) ~= "number" then return true end
    return cx >= r.x1 and cx <= r.x2 and cy >= r.y1 and cy <= r.y2
end

-- Прокрутка колесом мыши: меню «Пуск» имеет приоритет над окнами/фоном
function handleMouseWheel(dir, cx, cy)
    dir = tonumber(dir) or Tactility.normalizeScrollDir(dir)
    if not dir or dir == 0 then return false end
    if state.startOpen then
        -- Меню открыто: всегда перехватываем колесо, чтобы событие не уходило на фон
        if not launcherMenuContains(cx, cy) then return true end
        local items = buildLauncherItems()
        local count = #items
        local maxOff = launcherMaxOffset(count)
        if maxOff <= 0 then
            state.launcherRowOffset = 0
            state.launcherScrollY = 0
            return true
        end
        local cur = clamp(math.floor(tonumber(state.launcherRowOffset) or 0), 0, maxOff)
        local nextOff = math.max(0, math.min(cur + dir, maxOff))
        local changed = launcherSetOffset(nextOff, count, false)
        if changed or (state.launcherSel or 0) == 0 then
            if count > 0 then state.launcherSel = clamp(nextOff * 3 + 1, 1, count) end
        end
        return true
    end
    if state.helpOpen then return false end
    if state.context then return false end
    if state.imagePickerOpen then
        local files = listImageFiles()
        local total = #files + 1
        local newSel = clamp((state.imagePickerSel or 1) + dir, 1, math.max(1, total))
        if newSel ~= state.imagePickerSel then
            state.imagePickerSel = newSel
            return true
        end
        return false
    end
    local winId = state.activeWin
    if winId == "store" then
        return (Store and Store.onWheel and Store.onWheel(winId, dir)) or false
    elseif winId == "chat" then
        axisChat.scroll(dir > 0 and -2 or 2)
        return true
    elseif winId == "settings" then
        if state.settingsTab == "apps" then
            if state.appsConfirm then return false end
            local n = #appStore.all()
            local newSel = clamp((state.appsSel or 1) + dir, 1, math.max(1, n))
            if newSel ~= state.appsSel then
                state.appsSel = newSel
                return true
            end
            return false
        end
        local maxS = state.settingsScrollMax or 0
        local newS = clamp((state.settingsScroll or 0) + dir * sp(26), 0, maxS)
        if newS ~= (state.settingsScroll or 0) then
            state.settingsScroll = newS
            return true
        end
        return false
    elseif winId == "system" then
        return moveFileSel(dir)
    elseif winId == "video" then
        if not state.video then return false end
        if state.video.tab == "displays" then
            local list = (MediaPlayer and MediaPlayer.frames) and MediaPlayer.frames() or {}
            if #list > 1 then
                MediaPlayer.action(dir > 0 and "next" or "prev")
                return true
            end
            return false
        end
        local maxOff = state.video.libScrollMax or 0
        local newOff = clamp((state.video.libScroll or 0) + dir, 0, maxOff)
        if newOff ~= (state.video.libScroll or 0) then
            state.video.libScroll = newOff
            return true
        end
        return false
    elseif winId == "player" and type(PixelPlayer) == "table" and PixelPlayer.isApp(winId) then
        PixelPlayer.onWheel(dir)
        return true
    elseif winId == "asksis" and type(Asksis) == "table" and type(Asksis.onWheel) == "function" then
        if Asksis.onWheel(dir) then return true end
    end
    return false
end

function openShortcutDrag(d)
    if not d or d.mode ~= "shortcut" or d.moved then return false end
    if d.kind == "trash" then
        state.fileCategory = "trash"
        state.folderPath = ".trash"
        state.selectedFile = nil
        state.fileSel = 1
        markScreenDirty("primary")
        openApp("system")
        return true
    elseif d.kind == "app" and d.id then
        markScreenDirty("primary")
        openApp(d.id)
        return true
    end
    return false
end

function finishDrag()
    local d = state.drag
    if not d then return false end
    if d.mode == "shortcut" and d.moved then
        if d.kind == "app" then
            local s = state.shortcuts and state.shortcuts[d.index]
            if s then
                snapShortcutPosition(s)
                markRectDirty(s, gsp(8))
                saveUiConfig(true)
            end
        elseif d.kind == "trash" then
            snapTrashPosition()
            if state.trashPos then markRectDirty(state.trashPos, gsp(8)) end
            saveUiConfig(true)
        end
    elseif d.mode == "screen_slot" then
        saveScreenConfig()
    elseif d.mode == "move" then
        if d.id and d.moved then
            local px, py = state.lastPointerX, state.lastPointerY
            if px and py then
                local zone, rect = computeSnapTarget(px, py, false)
                if zone and rect then
                    applyWindowRect(d.id, rect, zone)
                end
            end
            state.moveArm = nil
        elseif d.id and d.fromButton then
            -- клик по кнопке переноса без движения: включаем режим переноса в два клика
            state.moveArm = { id = d.id }
            state.snapPreview = nil
        end
        state.snapPreview = nil
        saveUiConfig(true)
    elseif d.mode == "resize" then
        saveUiConfig(true)
    end
    if (d.mode == "move" or d.mode == "resize") and d.id then markWindowDirty(d.id) end
    state.drag = nil
    return true
end

-- Неблокирующий опрос событий всех GPU-экранов (мышь/касания на каждом GPU)
local function pollAnyGpuEvent()
    if not isTermBridge then
        local polledGpu = false
        for _, d in ipairs((Screens and Screens.displays) or {}) do
            if d.kind == "gpu" and d.gpu and type(d.gpu.hasEvents) == "function" then
                polledGpu = true
                local okHas, has = pcall(d.gpu.hasEvents, d.disp)
                if okHas and has then
                    local okPoll, ev, p1, p2, p3 = pcall(d.gpu.pollEvent, d.disp)
                    if okPoll and ev ~= nil then return ev, p1, p2, p3, d end
                end
            end
        end
        if not polledGpu and gpu and type(gpu.hasEvents) == "function" then
            local okHas, has = pcall(gpu.hasEvents, disp)
            if okHas and has then
                local okPoll, ev, p1, p2, p3 = pcall(gpu.pollEvent, disp)
                if okPoll and ev ~= nil then return ev, p1, p2, p3, nil end
            end
        end
    end
    if InputAdapter and InputAdapter:hasEvents() then
        local ev, p1, p2, p3, evDisplay = InputAdapter:poll()
        return ev, p1, p2, p3, evDisplay
    end
    return nil
end

while true do
    local needRedraw = false
    local scopedRedraw = false

    syncExternalRenderEnabled()
    tickRenderSleep(os.clock())
    if state.renderWakePending then
        state.renderWakePending = false
        markScreenDirty("all")
        if renderEnabled then needRedraw = true end
    end

    while true do
        local ev, p1, p2, p3, eventDisplay = pollAnyGpuEvent()
        if not ev then break end
        local wokeByInput = noteUserActivity()
        if wokeByInput then
            scopedRedraw = false
            needRedraw = true
        end
        local evObj = eventDisplay or (Screens and (Screens.primary or Screens.main)) or nil
        local vx = evObj and tonumber(evObj.vx) or 0
        local vy = evObj and tonumber(evObj.vy) or 0
        local zonesForEvent = (evObj and evObj.role and screenZones[evObj.role]) or hitZones or {}
        local primaryObj = Screens and (Screens.primary or Screens.main) or nil
        local pvx = primaryObj and tonumber(primaryObj.vx) or 0
        local pvy = primaryObj and tonumber(primaryObj.vy) or 0

        local evType = type(ev) == "table" and tostring(ev.type or ev[1] or "") or tostring(ev)
        local ex = type(ev) == "table" and (ev.x or ev[2]) or p1
        local ey = type(ev) == "table" and (ev.y or ev[3]) or p2

        local cx = type(ex) == "number" and math.floor(ex) or nil
        local cy = type(ey) == "number" and math.floor(ey) or nil
        local gx = cx and (cx + vx) or nil
        local gy = cy and (cy + vy) or nil
        local plx = gx and (gx - pvx) or nil
        local ply = gy and (gy - pvy) or nil
        if gx and gy then state.lastPointerX, state.lastPointerY = gx, gy end

        if evType == "mouse_scroll" then
            local dir, rawSx, rawSy
            if type(ev) == "table" then
                dir = getScrollDir(ev, nil)
                rawSx, rawSy = cx, cy
            else
                -- терминальный мост: (direction, x, y) в p1, p2, p3
                dir = getScrollDir(nil, p1)
                rawSx = type(p2) == "number" and math.floor(p2) or nil
                rawSy = type(p3) == "number" and math.floor(p3) or nil
            end
            local wsx = rawSx and (rawSx + vx - pvx) or nil
            local wsy = rawSy and (rawSy + vy - pvy) or nil
            if handleMouseWheel(dir, wsx, wsy) then needRedraw = true end
        elseif evType == "mouse_up" or evType == "mouse_release" then
            if state.activeWin and type(Asksis) == "table" and Asksis.isApp(state.activeWin) and type(Asksis.onPointerDrag) == "function" then
                pcall(Asksis.onPointerDrag, "up", gx, gy)
            end
            local wasDrag = state.drag ~= nil
            if state.launcherScrollDrag then
                state.launcherScrollDrag = nil
                needRedraw = true
            end
            if state.volumeDrag then
                local vdUp = state.volumeDrag
                if plx and vdUp.trackW then
                    state.soundVolume = volumePctFromX(plx, vdUp.trackX, vdUp.trackW)
                end
                state.volumeDrag = nil
                saveUiConfig(true)
                needRedraw = true
            end
            if state.drag then
                local dUp = state.drag
                if state.activeWin == "photocraft" and dUp.mode and dUp.mode:sub(1, 3) == "pc_" then
                    local ux = gx or dUp.gx or dUp.screenX
                    local uy = gy or dUp.gy or dUp.screenY
                    if ux and uy then pc.release(ux, uy) else pc.finish() end
                    markRectDirty(getWinRect(state.activeWin), 2)
                end
                -- Клик по ярлыку без перемещения открывает приложение
                openShortcutDrag(dUp)
                finishDrag()
                needRedraw = true
            end
            if wasDrag then scopedRedraw = true end
        elseif gx and gy then
            if evType == "mouse_drag" then
                if state.activeWin and type(Asksis) == "table" and Asksis.isApp(state.activeWin) and type(Asksis.onPointerDrag) == "function" then
                    if Asksis.onPointerDrag("drag", gx, gy) then needRedraw = true; scopedRedraw = true end
                end
                -- DirectGPU 1.0.25 шлёт mouse_drag каждый тик, пока кнопка зажата,
                -- а mouse_up для экранов не присылает вовсе — окончание перетаскивания
                -- определяем по паузе в событиях drag (см. авто-завершение ниже).
                local sd = state.launcherScrollDrag
                if sd then
                    sd.lastT = os.clock()
                    local norm = clamp(((ply or cy) - sd.barY - sd.thumbH / 2) / math.max(1, sd.barH - sd.thumbH), 0, 1)
                    if launcherSetOffset(math.floor(norm * sd.maxOff + 0.5), sd.count, true) then
                        markScreenDirty("primary")
                        needRedraw = true
                        scopedRedraw = true
                    end
                end
                local vd = state.volumeDrag
                if vd then
                    vd.lastT = os.clock()
                    if plx and vd.trackW then
                        state.soundVolume = volumePctFromX(plx, vd.trackX, vd.trackW)
                    end
                    markScreenDirty("primary")
                    needRedraw = true
                    scopedRedraw = true
                end
                local d = state.drag
                if d then
                    d.lastT = os.clock()
                    d.screenX, d.screenY = gx, gy
                    d.gx, d.gy = gx, gy
                    local isPcDrag = d.mode and d.mode:sub(1, 3) == "pc_"
                    -- Для pc_-перетаскивания d.lastX/d.lastY — координаты пикселя холста
                    -- (их ведёт pc.drag), поэтому экранные координаты храним отдельно.
                    if not isPcDrag then d.lastX, d.lastY = gx, gy end
                    if d.mode == "screen_slot" then
                        if updateScreenGridDrag(d, plx or 0, ply or 0) then
                            markScreenDirty("primary")
                            needRedraw = true
                            scopedRedraw = true
                        end
                    elseif isPcDrag and state.activeWin == "photocraft" then
                        if pc.drag(gx, gy, true) then
                            markRectDirty(getWinRect(state.activeWin), 2)
                            needRedraw = true
                            scopedRedraw = true
                        end
                    elseif d.mode == "move" and state.activeWin == d.id and not state.winMaximized then
                        local r = getWinRect(d.id)
                        local old = { x = r.x, y = r.y, w = r.w, h = r.h }
                        local b = getVirtualBounds()
                        local nx, ny = gx - d.ox, gy - d.oy
                        if #(Screens.displays or {}) <= 1 then
                            local minX = b.x1 + gsp(2)
                            local maxX = math.max(minX, b.x2 - r.w - gsp(2))
                            local minY = b.y1 + gsp(28) + gsp(2)
                            local maxY = math.max(minY, b.y2 - r.h - gsp(2))
                            r.x = clamp(nx, minX, maxX)
                            r.y = clamp(ny, minY, maxY)
                        else
                            -- В мультиэкране окно может пересекать границы и быть
                            -- больше отдельного монитора; оставляем видимой часть окна.
                            local visX = math.min(r.w, gsp(48))
                            local visY = math.min(r.h, gsp(28) + gsp(4))
                            local minX = b.x1 - r.w + visX
                            local maxX = math.max(minX, b.x2 - visX)
                            local minY = b.y1 - r.h + visY
                            local maxY = math.max(minY, b.y2 - visY)
                            r.x = clamp(nx, minX, maxX)
                            r.y = clamp(ny, minY, maxY)
                        end
                        if r.x ~= old.x or r.y ~= old.y then
                            d.moved = true
                            markRectDirty(old, 2)
                            markRectDirty(r, 2)
                            needRedraw = true
                            scopedRedraw = true
                        end
                        if math.abs(gx - (d.startGX or gx)) + math.abs(gy - (d.startGY or gy)) >= 2 then
                            d.moved = true
                        end
                        local sz, srect, sscr = computeSnapTarget(gx, gy, false)
                        local prevPreview = state.snapPreview
                        local prevZone = state.snapPreview and state.snapPreview.zone or nil
                        if sz and srect then
                            state.snapPreview = { zone = sz, rect = srect, screen = sscr and sscr.name or nil }
                            d.snapPreview = state.snapPreview
                        else
                            state.snapPreview = nil
                            d.snapPreview = nil
                        end
                        if prevZone ~= (state.snapPreview and state.snapPreview.zone) then
                            if prevPreview and prevPreview.rect then markRectDirty(prevPreview.rect, 6) end
                            if state.snapPreview and state.snapPreview.rect then markRectDirty(state.snapPreview.rect, 6) end
                            markScreenDirty("primary")
                            needRedraw = true
                            scopedRedraw = true
                        end
                    elseif d.mode == "resize" and state.activeWin == d.id and not state.winMaximized then
                        local r = getWinRect(d.id)
                        local old = { x = r.x, y = r.y, w = r.w, h = r.h }
                        local b = getVirtualBounds()
                        local minW, minH = gsp(150), gsp(96)
                        local maxW = math.max(gsp(10), b.x2 - r.x - gsp(4))
                        local maxH = math.max(gsp(10), b.y2 - r.y - ((#(Screens.displays or {}) <= 1) and gsp(4) or gsp(50)))
                        if d.edge == "corner" or d.edge == "right" then
                            r.w = clamp(gx - r.x, math.min(minW, maxW), maxW)
                        end
                        if d.edge == "corner" or d.edge == "bottom" then
                            r.h = clamp(gy - r.y, math.min(minH, maxH), maxH)
                        end
                        if r.w ~= old.w or r.h ~= old.h then
                            markRectDirty(old, 2)
                            markRectDirty(r, 2)
                            needRedraw = true
                            scopedRedraw = true
                        end
                    elseif d.mode == "shortcut" and (d.kind == "app" or d.kind == "trash") then
                        local movedDist = math.abs(gx - (d.startGX or d.startX or gx)) + math.abs(gy - (d.startGY or d.startY or gy))
                        if d.moved or movedDist >= gsp(4) then
                            local target = nil
                            if d.kind == "app" then
                                target = state.shortcuts and state.shortcuts[d.index]
                            else
                                target = ensureTrashPos()
                            end
                            if target then
                                d.moved = true
                                local oldX, oldY = target.x, target.y
                                local oldW, oldH = target.w, target.h
                                local tile, labelH = shortcutMetrics()
                                local iconW = math.max(tile, gsp(50))
                                local iconH = tile + gsp(3) + labelH
                                local b = getVirtualBounds()
                                local nx = gx - d.ox
                                local ny = gy - d.oy
                                nx = clamp(nx, b.x1 + gsp(2), math.max(b.x1 + gsp(2), b.x2 - iconW - gsp(2)))
                                ny = clamp(ny, b.y1 + gsp(2), math.max(b.y1 + gsp(2), b.y2 - iconH - gsp(2)))
                                target.x, target.y, target.w, target.h = nx, ny, iconW, iconH
                                markRectDirty({ x = oldX, y = oldY, w = oldW or iconW, h = oldH or iconH }, gsp(8))
                                markRectDirty(target, gsp(8))
                                needRedraw = true
                                scopedRedraw = true
                            end
                        end
                    end
                end
            elseif evType == "mouse_hover" or evType == "mouse_move" then
                local d = state.drag
                if d then
                    -- перо PhotoCraft следует за курсором и без события drag
                    if d.mode and d.mode:sub(1, 3) == "pc_" and state.activeWin == "photocraft" then
                        d.screenX, d.screenY = gx, gy
                        d.gx, d.gy = gx, gy
                        d.lastT = os.clock()
                        if pc.drag(gx, gy, false) then
                            markRectDirty(getWinRect(state.activeWin), 2)
                            needRedraw = true
                            scopedRedraw = true
                        end
                    end
                else
                    -- Наведение мыши: подсветка плиток лаунчера следует за курсором.
                    for i = #zonesForEvent, 1, -1 do
                        local z = zonesForEvent[i]
                        if gx >= z.x1 and gx <= z.x2 and gy >= z.y1 and gy <= z.y2 and z.hover then
                            if z.hover(gx - (z.spaceX or 0), gy - (z.spaceY or 0)) then needRedraw = true end
                            break
                        end
                    end
                    if ((plx or 0) < 0 or (ply or 0) < 0) and state.startOpen and (state.launcherSel or 0) ~= 0 then
                        state.launcherSel = 0
                        needRedraw = true
                    end
                end
            else
                -- mouse_click / touch / иные клики
                local now = os.clock()
                if (state.activeWin == "photocraft" and evType == "mouse_click") or (now - lastPressTime) >= 0.10 then
                    lastPressTime = now
                    local button = 1
                    if type(ev) == "table" then
                        button = tonumber(ev.button or ev.btn or ev[4]) or 1
                    elseif evType == "mouse_click" then
                        button = tonumber(p3) or 1
                    end
                    if state.drag then
                        -- незавершённое перетаскивание (не пришёл mouse_up): завершаем
                        local wasPc = state.drag.mode and state.drag.mode:sub(1, 3) == "pc_"
                        if wasPc then pc.finish() end
                        finishDrag()
                        needRedraw = true
                    end
                    if button == 2 and (state.context or state.imagePickerOpen) then
                        state.context = nil
                        state.imagePickerOpen = false
                        needRedraw = true
                    else
                        local handled = false
                        if state.moveArm and button == 1 then
                            local armId = state.moveArm.id
                            for i = #zonesForEvent, 1, -1 do
                                local z = zonesForEvent[i]
                                if z.moveArmId == armId and gx >= z.x1 and gx <= z.x2 and gy >= z.y1 and gy <= z.y2 then
                                    local ax = gx - (z.spaceX or 0)
                                    local ay = gy - (z.spaceY or 0)
                                    if z.action then z.action(ax, ay) end
                                    handled = true; needRedraw = true
                                    break
                                end
                            end
                            if not handled then
                                finishTwoClickMove(armId, gx, gy, evObj)
                                state.drag = nil
                                handled = true; needRedraw = true
                            end
                        end
                        if not handled then
                            for i = #zonesForEvent, 1, -1 do
                                local z = zonesForEvent[i]
                                if gx >= z.x1 and gx <= z.x2 and gy >= z.y1 and gy <= z.y2 then
                                    local ax = gx - (z.spaceX or 0)
                                    local ay = gy - (z.spaceY or 0)
                                    if button == 2 then
                                        if z.alt then z.alt(ax, ay) end
                                    elseif z.action then
                                        z.action(ax, ay)
                                    end
                                    needRedraw = true
                                    handled = true
                                    break
                                end
                            end
                        end
                        if button == 2 and not handled then
                            local openedLayout = false
                            if state.activeWin then
                                local wr = getWinRect(state.activeWin)
                                if gx >= wr.x and gx <= wr.x + wr.w and gy >= wr.y and gy <= wr.y + gsp(24) then
                                    openWindowLayoutMenu(state.activeWin, gx, gy)
                                    openedLayout = true
                                    handled = true
                                end
                            end
                            if not openedLayout then
                                state.context = nil
                                needRedraw = true
                            end
                        end

                        if not handled and button == 1 and state.activeWin and not state.winMaximized and not state.moveArm
                            and not ((pocket ~= nil) or pocketDevice) then
                            local canDrag = (not isTermBridge) or (evObj and evObj.surf and evObj.surf.isNative == true)
                            local r = getWinRect(state.activeWin)
                            local winHeadH = gsp(24)
                            if canDrag and gx >= r.x and gx <= r.x + r.w and gy >= r.y and gy <= r.y + winHeadH then
                                state.moveArm = nil
                                state.snapPreview = nil
                                state.drag = {
                                    mode = "move",
                                    id = state.activeWin,
                                    ox = gx - r.x,
                                    oy = gy - r.y,
                                    moved = false,
                                    startGX = gx, startGY = gy,
                                    lastT = now, lastX = gx, lastY = gy,
                                }
                            end
                        end
                    end
                end
            end
        end
    end
    -- Авто-завершение перетаскивания: экраны DirectGPU не присылают mouse_up,
    -- но шлют mouse_drag каждый тик, пока кнопка зажата. Поток drag-событий стих —
    -- значит кнопку отпустили: завершаем перетаскивание (и клик по ярлыку).
    if state.drag then
        local dAuto = state.drag
        local nowAuto = os.clock()
        if not dAuto.lastT then
            dAuto.lastT = nowAuto
        elseif nowAuto - dAuto.lastT > 0.14 then
            if dAuto.mode == "shortcut" then
                openShortcutDrag(dAuto)
            elseif dAuto.mode and dAuto.mode:sub(1, 3) == "pc_" and state.activeWin == "photocraft" then
                pcall(pc.release, dAuto.gx or dAuto.screenX or 0, dAuto.gy or dAuto.screenY or 0)
                markRectDirty(getWinRect(state.activeWin), 2)
            end
            finishDrag()
            needRedraw = true
            scopedRedraw = true
        end
    end

    if state.launcherScrollDrag and (os.clock() - (state.launcherScrollDrag.lastT or 0) > 0.14) then
        state.launcherScrollDrag = nil
        markScreenDirty("primary")
        needRedraw = true
    end
    if state.volumeDrag and (os.clock() - (state.volumeDrag.lastT or 0) > 0.14) then
        state.volumeDrag = nil
        saveUiConfig(true)
        markScreenDirty("primary")
        needRedraw = true
    end

    if not state.startOpen and axisGames.step(state.activeWin, os.clock()) then
        needRedraw = true
    end
    local nowClock = os.clock()
    -- Identify-карточка автоматически исчезает через 3 секунды
    if (tonumber(state.screenIdentifyUntil) or 0) > 0 and nowClock >= (tonumber(state.screenIdentifyUntil) or 0) - 0.02 then
        state.screenIdentifyUntil = 0
        state.identifyUntil = 0
        Screens.identifyUntil = 0
        markScreenDirty("all")
        needRedraw = true
    end
    -- Мигание курсора текстовых полей (Console/Chat/Notes): спокойная фаза 0.55 с.
    -- При смене фокуса/вводе таймер сбрасывается; вне фокуса курсор скрыт.
    local focusWin = focusedTextFieldWindow()
    if focusWin ~= state.cursorBlinkFocusWin then
        state.cursorBlinkFocusWin = focusWin
        if focusWin then
            resetCursorBlink()
            needRedraw = true
        end
    end
    if focusWin then
        local blinkPhase = getCursorBlinkPhase(nowClock)
        if state.cursorBlinkLastPhase ~= blinkPhase then
            state.cursorBlinkLastPhase = blinkPhase
            needRedraw = true
        end
    elseif state.cursorBlinkLastPhase ~= nil then
        state.cursorBlinkLastPhase = nil
    end
    if player then
        local okTick, changed = pcall(player.tick, nowClock)
        if okTick and changed then
            if state.activeWin == "video" then needRedraw = true end
        end
    end
    if MediaPlayer and MediaPlayer.tick then
        local okMT, mtChanged = pcall(MediaPlayer.tick, nowClock)
        if okMT and mtChanged and state.activeWin == "video" then needRedraw = true end
    end
    if Store and Store.tick then
        local okStoreTick, storeChanged = pcall(Store.tick, nowClock)
        if okStoreTick and storeChanged then needRedraw = true end
    end
    -- Периодически проверяем модемы (например, если Wireless Modem надели/подключили позже)
    if nowClock - lastModemCheck >= 1.0 then
        lastModemCheck = nowClock
        local prevCount, prevWireless = #attachedModems, hasWirelessModem
        refreshModems()
        if prevCount ~= #attachedModems or prevWireless ~= hasWirelessModem then
            needRedraw = true
        end
        if type(refreshScreens) == "function" then
            local okScr, _, scrChanged = pcall(refreshScreens)
            if okScr and scrChanged then needRedraw = true end
        end
        -- Автозагрузка Axis-App: подхватываем новые/удалённые манифесты на HDD и дискетах
        if Store and type(Store.refreshApps) == "function" then
            local oldSig = Store.signature
            local okApps = pcall(Store.refreshApps)
            if okApps and Store.signature ~= oldSig then
                markScreenDirty("all")
                needRedraw = true
            end
        end
    end
    local curTimeKey = gameTimeStr() .. "|" .. tostring(gameDayNumber()) .. "|" .. Design.getLanguage()
    if curTimeKey ~= lastTimeKey then
        lastTimeKey = curTimeKey
        needRedraw = true
    end
    -- Единый общий таймер часов: при смене минуты/формата помечаем все экраны,
    -- чтобы primary и secondary обновились синхронно в одном кадре.
    if updateSharedClock() then
        markScreenDirty("all")
        needRedraw = true
    end
    if state.activeWin == "timer" and state.timerEnd then
        needRedraw = true
    end
    -- Vista: обновляем окно только при реальном изменении состояния (dirty-флаг)
    local okVista, vistaChanged = pcall(Vista.tick)
    if okVista and vistaChanged then needRedraw = true end
    -- Minions: dirty-флаг окна (ответы rednet приходят событиями)
    local okMinions, minionsChanged = pcall(Minions.tick)
    if okMinions and minionsChanged then needRedraw = true end
    -- Player: фоновое аудио/DFPWM-поток (прогресс кадров идёт строго по таймеру Player)
    if type(PixelPlayer) == "table" and type(PixelPlayer.tick) == "function" then
        pcall(PixelPlayer.tick, os.clock())
    end
    -- Asksis: браузер, сеть/кэш, фоновое аудио/видео, Dino (время строго os.epoch("utc"))
    if type(Asksis) == "table" and type(Asksis.tick) == "function" then
        local okAs, asChanged = pcall(Asksis.tick, os.epoch("utc"))
        if okAs and asChanged then needRedraw = true end
    end
    -- Фоновый аудиоплеер Audio: неблокирующий стрим .dfpwm на все Speaker
    if type(AudioApp) == "table" and type(AudioApp.tick) == "function" then
        local okAT, audChanged = pcall(AudioApp.tick, os.clock())
        if okAT and audChanged then needRedraw = true end
    end
    -- Chess: фоновый сервис лобби (rednet), часы партий (os.epoch), AxisFish (корутина), ретрансмиссия
    if type(Chess) == "table" and type(Chess.tick) == "function" then
        local okCh, chChanged = pcall(Chess.tick)
        if okCh and chChanged then needRedraw = true end
    end
    -- Axion: падение блоков и таймеры строго по os.epoch("utc")
    if type(Axion) == "table" and type(Axion.tick) == "function" then
        local okAx, axChanged = pcall(Axion.tick, os.epoch("utc"))
        if okAx and axChanged then needRedraw = true end
    end
    if tickNotifications(nowClock) then needRedraw = true end

    if needRedraw and renderEnabled ~= false then
        if not scopedRedraw then
            markInteractionDirty()
        end
        renderFrame()
    end

    -- Пока AxisFish думает в корутине — будим главный цикл чаще (20 мс), чтобы UI и часы не замирали
    local tickDelay = 0.05
    if type(Chess) == "table" and type(Chess.needsFastTick) == "function" then
        local okFT, fastTick = pcall(Chess.needsFastTick)
        if okFT and fastTick == true then tickDelay = 0.02 end
    end
    local tick = os.startTimer(tickDelay)
    while true do
        local event, p1, p2, p3, p4, p5 = os.pullEvent()
        if event ~= "timer" and event ~= "speaker_audio_empty" and event ~= "peripheral" and event ~= "peripheral_detach"
            and event ~= "rednet_message" and event ~= "modem_message" and event ~= "http_success" and event ~= "http_failure"
            and event ~= "http_check" and event ~= "websocket_message" and event ~= "websocket_closed" and event ~= "websocket_success" and event ~= "websocket_failure" and event ~= "disk" and event ~= "disk_eject"
            and event ~= "redstone" and event ~= "chat" and event ~= "terminate" and event ~= "shutdown" and event ~= "timer" then
            if noteUserActivity() then
                state._wakeRenderAfterInput = true
            end
        end
        local handledRedstoneTimer = false
        if event == "timer" and type(RedstoneState) == "table" and type(RedstoneState.onTimer) == "function" then
            local okRST, isRST = pcall(RedstoneState.onTimer, p1)
            handledRedstoneTimer = okRST and isRST == true
        end
        if handledRedstoneTimer then
            -- Debounce-сохранение Redstone Persistence выполнено; продолжаем ждать основной тик.
        elseif event == "timer" and type(Axion) == "table" and type(Axion.onTimer) == "function" and Axion.onTimer(p1) then
            if state.activeWin == "axion" then redrawAfterEvent() end
        elseif event == "timer" and type(state.playerApp) == "table" and state.playerApp.timerId == p1
            and type(PixelPlayer) == "table" and type(PixelPlayer.onTimerEvent) == "function" then
            pcall(PixelPlayer.onTimerEvent, p1)
        elseif event == "timer" and p1 == tick then
            break
        elseif event == "terminate" or event == "shutdown" then
            if type(RedstoneState) == "table" and type(RedstoneState.saveNow) == "function" then
                pcall(RedstoneState.saveNow, false)
            end
            if type(Axion) == "table" and type(Axion.onClose) == "function" then pcall(Axion.onClose) end
            pcall(cleanupAllDisplays)
            state._terminate = true
            break
        elseif event == "monitor_touch" and not isTermBridge and type(handleMonitorTouch) == "function" and handleMonitorTouch(p1, p2, p3) then
            redrawAfterEvent()
        elseif isTermBridge and (event == "mouse_click" or event == "mouse_up" or event == "mouse_drag" or event == "mouse_scroll" or event == "monitor_touch") then
            InputAdapter:pushTermEvent(event, p1, p2, p3)
            break
        elseif event == "websocket_message" or event == "websocket_closed" or event == "websocket_success" or event == "websocket_failure" then
            if player then
                local okEv, changed = pcall(player.handleEvent, event, p1, p2)
                if okEv and changed and state.activeWin == "video" then redrawAfterEvent() end
            end
            if type(Asksis) == "table" and type(Asksis.onWebsocket) == "function" then
                local okAsW, asW = pcall(Asksis.onWebsocket, event, p1, p2)
                if okAsW and asW and state.activeWin == "asksis" then redrawAfterEvent() end
            end
        elseif event == "speaker_audio_empty" then
            if MediaPlayer and MediaPlayer.onEvent then
                local okSp, spChanged = pcall(MediaPlayer.onEvent, event, p1, p2)
                if okSp and spChanged then needRedraw = true end
            end
            if type(AudioApp) == "table" and type(AudioApp.onEvent) == "function" then
                pcall(AudioApp.onEvent, event)
                local okAud, chA = pcall(AudioApp.tick, os.clock())
                if okAud and chA then needRedraw = true end
            end
        elseif event == "peripheral" or event == "peripheral_detach" then
            refreshModems()
            Modules.refresh()
            if type(Minions) == "table" and type(Minions.openModems) == "function" then pcall(Minions.openModems) end
            if type(Chess) == "table" and type(Chess.onPeripheral) == "function" then pcall(Chess.onPeripheral) end
            if MediaPlayer and MediaPlayer.scanPeripherals then pcall(MediaPlayer.scanPeripherals) end
            if type(invalidateDisplayCache) == "function" then pcall(invalidateDisplayCache) end
            if type(refreshScreens) == "function" then pcall(refreshScreens) end
            local oldGpuAvail, oldGpuEnabled = state.gpuAvailable, state.gpuEnabled
            refreshGpuAvailability()
            if oldGpuAvail ~= state.gpuAvailable or oldGpuEnabled ~= state.gpuEnabled then
                applyGpuModeVisualChange()
            end
            if type(refreshScreens) == "function" then pcall(refreshScreens) end
            markScreenDirty("all")
            redrawAfterEvent()
        elseif event == "disk" or event == "disk_eject" then
            if Store and type(Store.refreshApps) == "function" then pcall(Store.refreshApps) end
            markScreenDirty("all")
            redrawAfterEvent()
        elseif event == "redstone" then
            syncRedstoneGate()
            if state.activeWin == "redstone" then redrawAfterEvent() end
        elseif event == "modem_message" then
            if type(state.modemStats) ~= "table" then state.modemStats = { tx = 0, rx = 0 } end
            state.modemStats.rx = (tonumber(state.modemStats.rx) or 0) + 1
            state.modemStats.lastDist = tonumber(p5)
            local changed = axisChat.modem(p1, p2, p3, p4)
            local minChanged = false
            if type(Minions) == "table" and type(Minions.onModemMessage) == "function" then
                local okMM, chMM = pcall(Minions.onModemMessage, p1, p2, p3, p4, p5)
                minChanged = okMM and chMM == true
            end
            local renderCmd = handleRenderRemoteMessage(p1, p4, "modem")
            if renderCmd then
                if state.renderWakePending then
                    state.renderWakePending = false
                    markScreenDirty("all")
                    redrawAfterEvent()
                elseif renderEnabled then
                    if state.activeWin == "player" or state.activeWin == "settings" then redrawAfterEvent() end
                end
            end
            if changed or minChanged or state.activeWin == "monitor" or (minChanged and state.activeWin == "minions") then
                redrawAfterEvent()
            end
        elseif event == "rednet_message" then
            local minChanged = false
            if type(Minions) == "table" and type(Minions.onMessage) == "function" then
                local okRM, chRM = pcall(Minions.onMessage, p1, p2, p3)
                minChanged = okRM and chRM == true
            end
            local chessChanged = false
            if type(Chess) == "table" and type(Chess.onRednet) == "function" then
                local okChessMsg, chChessMsg = pcall(Chess.onRednet, p1, p2, p3)
                chessChanged = okChessMsg and chChessMsg == true
            end
            local asksisRednet = false
            if type(Asksis) == "table" and type(Asksis.onRednet) == "function" then
                local okAR, chAR = pcall(Asksis.onRednet, p1, p2, p3)
                asksisRednet = okAR and chAR == true
            end
            local renderCmd = handleRenderRemoteMessage(p1, p2, p3)
            if renderCmd then
                if state.renderWakePending then
                    state.renderWakePending = false
                    markScreenDirty("all")
                    redrawAfterEvent()
                elseif renderEnabled and (state.activeWin == "player" or state.activeWin == "settings") then
                    redrawAfterEvent()
                end
            end
            if minChanged and state.activeWin == "minions" then redrawAfterEvent() end
            if asksisRednet and state.activeWin == "asksis" then redrawAfterEvent() end
            if chessChanged then
                markScreenDirty("all")
                redrawAfterEvent()
            end
        elseif event == "chat" then
            -- Входящие сообщения Minecraft от chatBox (Advanced Peripherals)
            if axisChat.fromChatBox and axisChat.fromChatBox(p1, p2, p3, p4, p5) then
                if state.activeWin == "chat" then redrawAfterEvent() end
            end
        elseif event == "http_success" or event == "http_failure" or event == "http_check" then
            local handledHttp = false
            if Store and Store.onHttpEvent then
                local okS, hS = pcall(Store.onHttpEvent, event, p1, p2, p3)
                if okS and hS == true then
                    handledHttp = true
                    if state.activeWin == "store" then redrawAfterEvent() end
                end
            end
            if not handledHttp and MediaPlayer and MediaPlayer.onHttpEvent then
                local okH, hres = pcall(MediaPlayer.onHttpEvent, event, p1, p2, p3)
                if okH and hres == true then
                    handledHttp = true
                    if state.activeWin == "video" then redrawAfterEvent() end
                end
            end
            if not handledHttp and type(Chess) == "table" and type(Chess.onHttp) == "function" then
                local okChH, chH = pcall(Chess.onHttp, event, p1, p2, p3)
                if okChH and chH == true then
                    handledHttp = true
                    markScreenDirty("all")
                    redrawAfterEvent()
                end
            end
            if not handledHttp and type(Asksis) == "table" and type(Asksis.onHttp) == "function" then
                local okAH, chAH = pcall(Asksis.onHttp, event, p1, p2, p3)
                if okAH and chAH == true then
                    handledHttp = true
                    if state.activeWin == "asksis" then redrawAfterEvent() end
                end
            end
            if not handledHttp and (event == "http_success" or event == "http_failure") then
                local failed = (event == "http_failure")
                local handle = failed and p3 or p2
                if axisChat.response(p1, handle, failed) and state.activeWin == "chat" then redrawAfterEvent() end
            end
        elseif event == "paste" then
            if axisHandlePasteEvent(tostring(p1)) then redrawAfterEvent() end
        elseif event == "char" then
            if typeTextIntoActive(tostring(p1)) then redrawAfterEvent() end
        elseif event == "key" then
            if handleKey(p1, p2) then redrawAfterEvent() end
        elseif event == "key_up" then
            handleKeyUp(p1)
        elseif event == "monitor_resize" or event == "term_resize" then
            if state.activeWin == "photocraft" then pc.finish() end
            if isTermBridge then
                if type(refreshScreens) == "function" then pcall(refreshScreens) end
                terrainCache = nil
                markScreenDirty("all")
                redrawAfterEvent()
            else
                if type(invalidateDisplayCache) == "function" then pcall(invalidateDisplayCache) end
                if type(refreshScreens) == "function" then pcall(refreshScreens) end
                terrainCache = nil
                for _, d in ipairs(Screens.displays or {}) do
                    if d.kind == "gpu" and d.gpu then
                        pcall(function()
                            if type(d.gpu.enableMouseEvents) == "function" then d.gpu.enableMouseEvents(d.disp, true) end
                            if type(d.gpu.enableDeltaMode) == "function" then d.gpu.enableDeltaMode(d.disp, true) end
                        end)
                    end
                end
                markScreenDirty("all")
                redrawAfterEvent()
            end
        end
        if state._wakeRenderAfterInput then
            state._wakeRenderAfterInput = nil
            redrawAfterEvent()
        end
    end
    if state._terminate then break end
end

-- Штатный выход в shell / завершение главного цикла ОС: сохраняем состояние редстоуна и Axion.
if type(RedstoneState) == "table" and type(RedstoneState.saveNow) == "function" then
    pcall(RedstoneState.saveNow, false)
end
if type(Axion) == "table" and type(Axion.onClose) == "function" then pcall(Axion.onClose) end
