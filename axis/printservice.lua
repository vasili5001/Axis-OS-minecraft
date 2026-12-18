-- axis/printservice.lua — печать текста и PhotoCraft на printer (5 градаций плотности, 1-Y).
-- Палитра символов вынесена в PRINT_RAMP; альтернативы — для шрифтов без Unicode.
local P = {}

local PRINT_RAMP = { " ", "░", "▒", "▓", "█" } -- 0-20%, 21-40%, 41-60%, 61-80%, 81-100% ink
local PRINT_RAMP_ASCII = { " ", ".", ":", "+", "#" }
local PRINT_RAMP_CP437 = { " ", "\176", "\177", "\178", "\219" }
P.PRINT_RAMP = PRINT_RAMP
P.PRINT_RAMP_ASCII = PRINT_RAMP_ASCII
P.PRINT_RAMP_CP437 = PRINT_RAMP_CP437
P.ramp = PRINT_RAMP

local function clamp(v, mn, mx) if v < mn then return mn elseif v > mx then return mx else return v end end
local function utf8Chars(str)
    local out = {}
    for ch in tostring(str or ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do out[#out + 1] = ch end
    return out
end

function P.setRamp(ramp)
    if type(ramp) == "table" and #ramp >= 5 then P.ramp = ramp; return true end
    return false
end
function P.useAsciiRamp() P.ramp = PRINT_RAMP_ASCII end
function P.useDefaultRamp() P.ramp = PRINT_RAMP end

-- Реальная яркость цвета по палитре RGB (0..1)
function P.luminance(r, g, b)
    local R, G, B = tonumber(r) or 0, tonumber(g) or 0, tonumber(b) or 0
    return (0.299 * R + 0.587 * G + 0.114 * B) / 255
end

-- Плотность чернил для белой бумаги: инверсия яркости (белый -> 0, чёрный -> 1)
function P.inkDensity(r, g, b)
    return 1 - P.luminance(r, g, b)
end

function P.rampIndexForInk(ink)
    local v = clamp(tonumber(ink) or 0, 0, 1)
    if v <= 0.20 then return 1
    elseif v <= 0.40 then return 2
    elseif v <= 0.60 then return 3
    elseif v <= 0.80 then return 4
    else return 5 end
end

function P.rampChar(r, g, b, ramp)
    local rp = ramp or P.ramp or PRINT_RAMP
    local idx = P.rampIndexForInk(P.inkDensity(r, g, b))
    return rp[idx] or rp[5] or " "
end

local function paletteColor(palette, v)
    if type(palette) ~= "table" then return nil end
    local e = palette[v]
    if type(e) ~= "table" then return nil end
    if type(e.r) == "number" then return { e.r, e.g, e.b } end
    if tonumber(e[1]) and tonumber(e[2]) and tonumber(e[3]) then
        return { tonumber(e[1]), tonumber(e[2]), tonumber(e[3]) }
    end
    return nil
end
P.paletteColor = paletteColor

local function wrapPeripheral(name)
    if type(peripheral) ~= "table" then return nil end
    if type(peripheral.wrap) == "function" then
        local ok, obj = pcall(peripheral.wrap, name)
        if ok and type(obj) == "table" then return obj end
    end
    local obj, methods = {}, {}
    local okM, list = pcall(function() return peripheral.getMethods and peripheral.getMethods(name) or {} end)
    if okM and type(list) == "table" then
        for _, m in ipairs(list) do
            local mn = tostring(m); methods[mn] = true
            obj[mn] = function(...) return peripheral.call(name, mn, ...) end
        end
    end
    return obj
end

function P.findPrinter()
    if type(peripheral) ~= "table" then return nil end
    local found = nil
    if type(peripheral.find) == "function" then
        local ok, res = pcall(peripheral.find, "printer")
        if ok and res ~= nil then
            if type(res) == "table" then found = { name = tostring(res.name or "printer"), obj = res }
            elseif type(res) == "string" then found = { name = res, obj = wrapPeripheral(res) } end
        end
    end
    if not found and type(peripheral.getNames) == "function" then
        local ok, names = pcall(peripheral.getNames)
        if ok and type(names) == "table" then
            for _, raw in ipairs(names) do
                local name = tostring(raw)
                local typ = nil
                pcall(function() typ = peripheral.getType and peripheral.getType(name) or nil end)
                if tostring(typ or ""):lower():find("printer", 1, true) then
                    found = { name = name, obj = wrapPeripheral(name) }
                    break
                end
            end
        end
    end
    return found
end

function P.getPageSize(printer)
    local obj = printer and (printer.obj or printer) or nil
    if not obj then
        local f = P.findPrinter()
        obj = f and f.obj or nil
    end
    if obj then
        local ok, a, b = pcall(function()
            if type(obj.getPageSize) ~= "function" then error("no getPageSize") end
            return obj.getPageSize()
        end)
        if ok then
            if type(a) == "table" then
                local w = tonumber(a.width or a[1]); local h = tonumber(a.height or a[2])
                if w and h then return math.floor(w), math.floor(h) end
            elseif tonumber(a) and tonumber(b) then
                return math.floor(tonumber(a)), math.floor(tonumber(b))
            end
        end
    end
    return 25, 21
end

-- Масштабирование исходного холста под страницу (с учётом заголовка, если включён)
function P.computeLayout(sw, sh, pageW, pageH, opts)
    opts = opts or {}
    sw, sh = math.max(1, tonumber(sw) or 32), math.max(1, tonumber(sh) or 20)
    pageW = math.max(1, tonumber(pageW) or 25)
    pageH = math.max(1, tonumber(pageH) or 21)
    local headerRows = (opts.title and opts.header ~= false) and 1 or 0
    local maxW = pageW
    local maxH = math.max(1, pageH - headerRows)
    local scale = math.min(maxW / sw, maxH / sh)
    local cols = clamp(math.floor(sw * scale + 0.5), 1, maxW)
    local rows = clamp(math.floor(sh * scale + 0.5), 1, maxH)
    return cols, rows, headerRows, scale
end

-- Преобразование сетки PhotoCraft (1-based palette, 0 = прозрачный/бумага) в строки ramp
function P.gridToRamp(grid, gw, gh, cols, rows, palette, ramp)
    local rp = ramp or P.ramp or PRINT_RAMP
    cols, rows = math.max(1, cols), math.max(1, rows)
    local lines = {}
    for oy = 1, rows do
        local rowChars = {}
        local sy0 = math.floor((oy - 1) * gh / rows) + 1
        local sy1 = math.max(sy0, math.min(gh, math.floor(oy * gh / rows)))
        for ox = 1, cols do
            local sx0 = math.floor((ox - 1) * gw / cols) + 1
            local sx1 = math.max(sx0, math.min(gw, math.floor(ox * gw / cols)))
            local sr, sg, sb, cnt = 0, 0, 0, 0
            for sy = sy0, sy1 do
                local grow = grid[sy]
                for sx = sx0, sx1 do
                    local v = type(grow) == "table" and tonumber(grow[sx]) or 0
                    local col = nil
                    if v and v > 0 then col = paletteColor(palette, math.floor(v)) end
                    if col then sr, sg, sb = sr + col[1], sg + col[2], sb + col[3]
                    else sr, sg, sb = sr + 255, sg + 255, sb + 255 end
                    cnt = cnt + 1
                end
            end
            if cnt == 0 then sr, sg, sb, cnt = 255, 255, 255, 1 end
            local r, g, b = sr / cnt, sg / cnt, sb / cnt
            local idx = P.rampIndexForInk(P.inkDensity(r, g, b))
            rowChars[ox] = rp[idx] or " "
        end
        lines[oy] = table.concat(rowChars)
    end
    return lines
end

function P.canvasToLines(grid, gw, gh, palette, opts)
    opts = opts or {}
    local pageW, pageH = tonumber(opts.pageW), tonumber(opts.pageH)
    if not pageW or not pageH then pageW, pageH = P.getPageSize(opts.printer) end
    local cols, rows, headerRows = P.computeLayout(gw, gh, pageW, pageH, opts)
    local lines = {}
    if headerRows > 0 then
        local title = tostring(opts.title or "PhotoCraft")
        if #title > pageW then title = title:sub(1, math.max(1, pageW - 1)) .. "~" end
        lines[#lines + 1] = title
    end
    local img = P.gridToRamp(grid, gw, gh, cols, rows, palette, opts.ramp or P.ramp)
    for _, ln in ipairs(img) do lines[#lines + 1] = ln end
    return lines, { cols = cols, rows = rows, pageW = pageW, pageH = pageH, headerRows = headerRows }
end

local function sendPageLines(obj, lines, opts)
    if type(obj) ~= "table" then return false end
    opts = opts or {}
    pcall(function() if type(obj.newPage) == "function" then obj.newPage() end end)
    if opts.title and type(obj.setPageTitle) == "function" then pcall(obj.setPageTitle, tostring(opts.title)) end
    local wroteAny = false
    local function writeLine(line)
        if type(obj.writeLine) == "function" then
            local ok = pcall(obj.writeLine, line); if ok then return true end
        end
        if type(obj.write) == "function" then
            local ok = pcall(obj.write, tostring(line) .. "\n"); if ok then return true end
        end
        if type(obj.print) == "function" then
            local ok = pcall(obj.print, tostring(line)); if ok then return true end
        end
        if type(obj.addLine) == "function" then
            local ok = pcall(obj.addLine, line); if ok then return true end
        end
        return false
    end
    for _, ln in ipairs(lines or {}) do
        if writeLine(ln) then wroteAny = true end
    end
    if type(obj.write) == "function" then
        -- если использовался line-API без перевода строки, всё равно страница завершается endPage
    end
    if type(obj.endPage) == "function" then pcall(obj.endPage)
    elseif type(obj.finishPage) == "function" then pcall(obj.finishPage)
    elseif type(obj.printPage) == "function" then pcall(obj.printPage)
    elseif type(obj["end"]) == "function" then pcall(obj["end"]) end
    return wroteAny or #lines > 0
end

function P.printLines(lines, opts)
    opts = opts or {}
    local pr = opts.printer and ((type(opts.printer) == "table" and opts.printer.obj) or opts.printer) or nil
    if not pr then local f = P.findPrinter(); pr = f and f.obj or nil end
    if not pr then return false, "No printer" end
    local pageW, pageH = P.getPageSize(pr)
    local chunks = {}
    local cur = {}
    for _, ln in ipairs(lines or {}) do
        local chars = utf8Chars(ln)
        if #chars == 0 then chars = { "" } end
        local pos = 1
        while pos <= #chars do
            local piece = table.concat(chars, "", pos, math.min(#chars, pos + pageW - 1))
            if #cur >= pageH then chunks[#chunks + 1] = cur; cur = {} end
            cur[#cur + 1] = piece
            pos = pos + pageW
        end
    end
    if #cur > 0 or #chunks == 0 then chunks[#chunks + 1] = cur end
    local okAll = false
    for _, chunk in ipairs(chunks) do
        local ok = sendPageLines(pr, chunk, opts)
        if ok then okAll = true end
    end
    return okAll
end

function P.printText(text, opts)
    opts = opts or {}
    local pageW, pageH = P.getPageSize(opts.printer)
    local rawLines = {}
    local s = tostring(text or "")
    for line in (s .. "\n"):gmatch("(.-)\n") do rawLines[#rawLines + 1] = (line:gsub("\r$", "")) end
    if #rawLines > 0 and rawLines[#rawLines] == "" and s:sub(-1) == "\n" then table.remove(rawLines) end
    -- Для текста сохраняем переносы по ширине страницы; заголовок опционален
    local lines = {}
    if opts.title and opts.header ~= false then lines[#lines + 1] = tostring(opts.title) end
    for _, ln in ipairs(rawLines) do lines[#lines + 1] = ln end
    return P.printLines(lines, opts)
end

local function flattenPhotoCraftLayers(layers, active)
    if type(layers) ~= "table" or #layers == 0 then return nil end
    local base = nil
    for i = 1, #layers do
        local l = layers[i]
        if type(l) == "table" and l.visible ~= false and type(l.pixels) == "table" then
            if not base then
                base = {}
                for y = 1, #l.pixels do base[y] = {}; for x = 1, #(l.pixels[y] or {}) do base[y][x] = l.pixels[y][x] or 0 end end
            else
                for y = 1, #l.pixels do
                    local brow, lrow = base[y], l.pixels[y]
                    if brow and lrow then
                        for x = 1, #lrow do
                            local v = lrow[x] or 0
                            if v ~= 0 then brow[x] = v end
                        end
                    end
                end
            end
        end
    end
    return base
end

function P.printPhotoCraftData(data, opts)
    opts = opts or {}
    if type(data) ~= "table" then return false, "No PhotoCraft data" end
    local layers = data.layers
    local palette = data.palette
    if type(layers) ~= "table" and type(data.pcLayers) == "table" then layers = data.pcLayers end
    if type(palette) ~= "table" and type(data.pcPalette) == "table" then palette = data.pcPalette end
    if type(palette) ~= "table" and type(getPcPalette) == "function" then palette = getPcPalette() end
    if type(palette) ~= "table" then palette = PC_BASE_PALETTE end
    local grid = flattenPhotoCraftLayers(layers, data.active or data.pcActive)
    if not grid then return false, "No layers" end
    local gh = #grid
    local gw = 0
    for y = 1, gh do if #(grid[y] or {}) > gw then gw = #grid[y] end end
    if gw < 1 or gh < 1 then return false, "Empty canvas" end
    if opts.header == true and not opts.title then opts.title = data.name or "PhotoCraft" end
    if opts.header == false then opts.title = nil end
    local lines, meta = P.canvasToLines(grid, gw, gh, palette, opts)
    local ok = P.printLines(lines, opts)
    return ok, meta
end

function P.printPhotoCraft(opts)
    opts = opts or {}
    if opts.data then return P.printPhotoCraftData(opts.data, opts) end
    local layers = type(state) == "table" and state.pcLayers or nil
    local palette = type(getPcPalette) == "function" and getPcPalette() or (PC_BASE_PALETTE or nil)
    local data = { layers = layers, palette = palette, active = state and state.pcActive }
    if not layers then return false, "No PhotoCraft canvas" end
    return P.printPhotoCraftData(data, opts)
end

function P.printFile(pathOrText, opts)
    opts = opts or {}
    local path = tostring(pathOrText or "")
    local exists = false
    if type(fs) == "table" and type(fs.exists) == "function" then
        local ok, e = pcall(fs.exists, path); exists = ok and e == true
    end
    if not exists then return P.printText(path, opts) end
    local okF, fh = pcall(fs.open, path, "r")
    if not okF or not fh then return false, "Cannot open file" end
    local okR, raw = pcall(fh.readAll); pcall(function() fh.close() end)
    if not okR or type(raw) ~= "string" then return false, "Cannot read file" end
    local low = path:lower()
    local data = nil
    if low:match("%.pcimg$") or raw:sub(1, 1) == "{" then
        local okJ, d = pcall(function() return textutils.unserialiseJSON(raw) end)
        if okJ and type(d) == "table" and d.format == "PhotoCraft" then data = d end
    end
    if data then
        if not opts.title then opts.title = fs.getName and fs.getName(path) or nil end
        return P.printPhotoCraftData(data, opts)
    end
    if not opts.title then opts.title = nil end
    return P.printText(raw, opts)
end

return P
