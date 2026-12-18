-- axis/printservice.lua — печать текста и PhotoCraft на printer (CC: Tweaked).
-- Строгий порядок API: проверка бумаги/чернил -> newPage() -> setPageTitle() ->
-- getPageSize() -> для каждой строки setCursorPos(1, r) + write(line) без "\n" -> endPage().
-- PhotoCraft по умолчанию печатается Subpixel-рендером: сетка клеток cols x rows, каждая
-- клетка = 2x3 субпикселя (печатные блоки CC \128..\159). Маска клетки:
--   mask = (tl and 1 or 0)+(tr and 2 or 0)+(ml and 4 or 0)+(mr and 8 or 0)+(bl and 16 or 0)
--   mask == 0 -> " ", иначе string.char(128 + mask) (биты: 1=TL, 2=TR, 4=ML, 8=MR, 16=BL;
--   32=BR в печатный диапазон не входит — если закрашен только BR, включается MR).
-- В Subpixel любой непрозрачный не-белый пиксель = чернила (чёрный, синий, оранжевый...),
-- прозрачный/белый = бумага; 0x7F (127) и 0x8F (143) не используются. Halftone — отдельная опция.
local P = {}

-- ===== Рампы и режимы печати =====
-- Режим "cc" (по умолчанию): нативные 1-байтовые блоки шрифта CC: Tweaked (term_font.png).
--   0x7F (127) — сетка/полутон (~33% заливки), средний тон Halftone;
--   0x9F (159) — 5/6 блока (~83%), самая плотная 1-байтовая заливка (6/6 в \128..\159 нет).
--   0x8F (143, 4/6) убран: пустая нижняя треть давала белые прорези в сплошных линиях.
-- Режим "utf8": литеральные символы ░ ▒ ▓ █. В CC:Tweaked шрифт принтера — Latin-1
--   (1 байт = 1 символ), поэтому UTF-8 «░» (3 байта) печатается тремя знаками; режим
--   оставлен только для проверки/совместимости (print_test наглядно печатает оба варианта).
local PRINT_RAMP_CC = { " ", "\127", "\159" }
local PRINT_RAMP_UTF8 = { " ", "░", "▒", "▓", "█" }
-- Выбор режима печати: "cc" или "utf8" (также PrintService.setRampMode(mode)).
local PRINT_MODE = "cc"
-- Режим тона: "auto" (почти двухцветный рисунок -> Sharp, иначе Halftone),
-- "sharp" (жёсткий порог ink >= 0.45 -> \159, иначе пробел) или "halftone" (\127 как средний тон).
local PRINT_TONE = "auto"
local CHAR_ASPECT = 1.5          -- высота символа / ширина символа (глиф CC 6x9 px)
local SHARP_INK_THRESHOLD = 0.45 -- порог заливки для режима Sharp
local PRINT_RAMP = (PRINT_MODE == "utf8") and PRINT_RAMP_UTF8 or PRINT_RAMP_CC
P.PRINT_RAMP_CC = PRINT_RAMP_CC
P.PRINT_RAMP_UTF8 = PRINT_RAMP_UTF8
P.PRINT_RAMP = PRINT_RAMP
P.PRINT_MODE = PRINT_MODE
P.PRINT_TONE = PRINT_TONE
P.toneMode = PRINT_TONE
P.CHAR_ASPECT = CHAR_ASPECT
P.SHARP_INK_THRESHOLD = SHARP_INK_THRESHOLD
P.ramp = PRINT_RAMP
P.rampMode = PRINT_MODE

local function clamp(v, mn, mx) if v < mn then return mn elseif v > mx then return mx else return v end end

-- Разбиение строки на символы: корректный UTF-8 + одиночные байты (128..191) не теряются
local function splitChars(s)
    s = tostring(s or "")
    local out, i, n = {}, 1, #s
    while i <= n do
        local b = s:byte(i)
        local len = 1
        if b >= 240 then len = 4
        elseif b >= 224 then len = 3
        elseif b >= 192 then len = 2 end
        if i + len - 1 > n then len = 1 end
        out[#out + 1] = s:sub(i, i + len - 1)
        i = i + len
    end
    return out
end
P.splitChars = splitChars

local function rampForMode(mode)
    mode = tostring(mode or ""):lower()
    if mode == "utf8" or mode == "utf-8" or mode == "unicode" then return PRINT_RAMP_UTF8 end
    return PRINT_RAMP_CC
end

function P.setRamp(ramp)
    if type(ramp) == "table" and #ramp >= 2 then P.ramp = ramp; return true end
    return false
end
-- Режим печати: "cc" (нативные блоки CC:Tweaked) или "utf8" (░ ▒ ▓ █). Возвращает режим.
function P.setRampMode(mode)
    mode = tostring(mode or PRINT_MODE):lower()
    if mode == "utf-8" or mode == "unicode" then mode = "utf8" end
    if mode ~= "utf8" then mode = "cc" end
    P.rampMode = mode
    P.ramp = rampForMode(mode)
    return P.rampMode
end
function P.useCCRamp() P.rampMode = "cc"; P.ramp = PRINT_RAMP_CC end
function P.useUtf8Ramp() P.rampMode = "utf8"; P.ramp = PRINT_RAMP_UTF8 end
function P.useDefaultRamp() return P.useCCRamp() end

-- Реальная яркость цвета по палитре RGB (0..1)
function P.luminance(r, g, b)
    local R, G, B = tonumber(r) or 0, tonumber(g) or 0, tonumber(b) or 0
    return (0.299 * R + 0.587 * G + 0.114 * B) / 255
end

-- Плотность чернил для белой бумаги: инверсия яркости (белый -> 0, чёрный -> 1)
function P.inkDensity(r, g, b)
    return 1 - P.luminance(r, g, b)
end

-- Индекс символа в рампе из levels элементов: ink 0 -> 1 (пробел), ink 1 -> levels (самый плотный).
-- Для levels=5 пороги совпадают с прежними: 0.20/0.40/0.60/0.80.
local function rampIndexFor(ink, levels)
    local v = clamp(tonumber(ink) or 0, 0, 1)
    levels = math.max(1, math.floor(tonumber(levels) or 5))
    local idx = math.ceil(v * levels)
    if idx < 1 then idx = 1 end
    if idx > levels then idx = levels end
    return idx
end

function P.rampIndexForInk(ink, levels)
    return rampIndexFor(ink, levels or 5)
end

function P.rampChar(r, g, b, ramp)
    local rp = ramp or P.ramp or PRINT_RAMP
    local idx = rampIndexFor(P.inkDensity(r, g, b), #rp)
    return rp[idx] or rp[#rp] or " "
end

local function parseHexColorStr(s)
    if type(s) ~= "string" then return nil end
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    if #s ~= 6 and #s ~= 7 then return nil end
    local h = s:match("^#?(%x%x%x%x%x%x)$")
    if not h then return nil end
    return { tonumber(h:sub(1, 2), 16), tonumber(h:sub(3, 4), 16), tonumber(h:sub(5, 6), 16) }
end

local function colorFromAny(e)
    if type(e) == "table" then
        local r = tonumber(e[1] or e.r)
        local g = tonumber(e[2] or e.g)
        local b = tonumber(e[3] or e.b)
        if r and g and b then return { clamp(r, 0, 255), clamp(g, 0, 255), clamp(b, 0, 255) } end
        return nil
    elseif type(e) == "string" then
        return parseHexColorStr(e)
    elseif type(e) == "number" then
        local n = math.floor(e)
        if n >= 0 and n <= 0xFFFFFF then
            return { math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256 }
        end
    end
    return nil
end

local function paletteColor(palette, v)
    if type(palette) ~= "table" then return nil end
    return colorFromAny(palette[v])
end
P.paletteColor = paletteColor

-- Цвет пикселя холста: 0/nil = прозрачный (бумага), число = индекс палитры, таблица/hex = цвет
local function pixelColor(v, palette)
    if v == nil or v == false or v == 0 or v == "" then return nil end
    if type(v) == "table" then return colorFromAny(v) end
    if type(v) == "string" then
        if v:sub(1, 1) == "#" then return parseHexColorStr(v) end
        local n = tonumber(v)
        if not n or n == 0 then return nil end
        return paletteColor(palette, math.floor(n))
    end
    local n = tonumber(v)
    if not n or n == 0 then return nil end
    return paletteColor(palette, math.floor(n))
end
P.pixelColor = pixelColor

-- ===== Режим тона: Sharp (жёсткий порог) vs Halftone (полутона) =====
-- Почти двухцветный рисунок (чёрные линии на бумаге/белом, один-два цвета):
--   * есть тёмные пиксели (ink >= 0.45), а средне-серых (0.15..0.45) <= 10% холста;
--   * значимых не-светлых цветов (доля >= 5%) не больше двух.
-- Иначе (многоцветный/градиентный рисунок) — Halftone с \127 как средним тоном.
local function isNearlyTwoColor(grid, gw, gh, palette)
    local total, midN, dark, nonLight = 0, 0, 0, 0
    local hist = {}
    for y = 1, gh do
        local row = type(grid) == "table" and grid[y] or nil
        for x = 1, gw do
            local col = type(row) == "table" and pixelColor(row[x], palette) or nil
            local ink = col and P.inkDensity(col[1], col[2], col[3]) or 0
            total = total + 1
            if ink >= 0.15 then
                nonLight = nonLight + 1
                if ink >= SHARP_INK_THRESHOLD then dark = dark + 1 else midN = midN + 1 end
                local key = math.floor(col[1] / 32) .. "," .. math.floor(col[2] / 32) .. "," .. math.floor(col[3] / 32)
                hist[key] = (hist[key] or 0) + 1
            end
        end
    end
    if total == 0 or dark == 0 or nonLight == 0 then return false end
    if midN / total > 0.10 then return false end
    local significant = 0
    for _, c in pairs(hist) do
        if c >= nonLight * 0.05 then significant = significant + 1 end
    end
    return significant >= 1 and significant <= 2
end
P.isNearlyTwoColor = isNearlyTwoColor

-- ===== Режим рендера: Subpixel (по умолчанию) или Halftone (отдельная опция) =====
-- "subpixel": 2x3 субпикселя на клетку, блоки \128..\159 (string.char(128+mask)); любой
--             непрозрачный не-белый пиксель = чернила; 0x7F не используется.
-- "halftone": растровая рампа по средней плотности (для светлых/серых полутонов допустим
--             0x7F; 0x8F исключён). Включается opts.tone="halftone", opts.render="halftone",
--             opts.halftone=true, PrintService.setRenderMode("halftone")/useHalftoneTone().
local PRINT_RENDER = "subpixel"
P.PRINT_RENDER = PRINT_RENDER
P.renderMode = PRINT_RENDER

local function normRenderMode(m)
    m = tostring(m or ""):lower()
    if m == "halftone" or m == "half" or m == "ramp" or m == "dither" then return "halftone" end
    if m == "subpixel" or m == "sub" or m == "blocks" or m == "block" or m == "pixel" then return "subpixel" end
    return nil
end

function P.setRenderMode(mode)
    P.renderMode = normRenderMode(mode) or "subpixel"
    return P.renderMode
end
function P.useSubpixelRender() P.renderMode = "subpixel"; return P.renderMode end
function P.useHalftoneRender() P.renderMode = "halftone"; return P.renderMode end
P.useSubpixel = P.useSubpixelRender
P.useHalftone = P.useHalftoneRender

-- Итоговый тон для halftone-рендера: "sharp" или "halftone".
function P.resolveTone(grid, gw, gh, palette, opts)
    local mode = tostring((type(opts) == "table" and opts.tone) or P.toneMode or PRINT_TONE or "auto"):lower()
    if mode == "sharp" or mode == "threshold" then return "sharp" end
    if mode == "halftone" or mode == "gray" or mode == "grey" then return "halftone" end
    return isNearlyTwoColor(grid or {}, gw or 0, gh or 0, palette) and "sharp" or "halftone"
end
P.setToneMode = function(mode)
    mode = tostring(mode or "auto"):lower()
    if mode == "sharp" or mode == "threshold" then P.toneMode = "sharp"; P.renderMode = "subpixel"
    elseif mode == "halftone" or mode == "gray" or mode == "grey" then P.toneMode = "halftone"; P.renderMode = "halftone"
    else P.toneMode = "auto"; P.renderMode = "subpixel" end
    return P.toneMode
end
function P.useSharpTone() P.toneMode = "sharp"; P.renderMode = "subpixel"; return P.toneMode end
function P.useHalftoneTone() P.toneMode = "halftone"; P.renderMode = "halftone"; return P.toneMode end
function P.useAutoTone() P.toneMode = "auto"; P.renderMode = "subpixel"; return P.toneMode end

-- Итоговый режим рендера для холста: "subpixel" | "halftone" + принудительный тон (или nil).
function P.resolveRender(opts)
    local mode, tone = nil, nil
    if type(opts) == "table" then
        mode = normRenderMode(opts.render or opts.renderMode or opts.mode)
        local t = tostring(opts.tone or ""):lower()
        if t == "halftone" or t == "gray" or t == "grey" then tone = "halftone"
        elseif t == "sharp" or t == "threshold" then tone = "sharp" end
        if not mode then
            if opts.halftone == true or tone == "halftone" then mode = "halftone"
            elseif opts.subpixel == true or t == "subpixel" then mode = "subpixel" end
        end
    end
    if not mode then mode = normRenderMode(P.renderMode) or "subpixel" end
    if mode == "halftone" then
        if not tone then
            local tm = tostring(P.toneMode or "auto"):lower()
            if tm == "halftone" or tm == "gray" or tm == "grey" then tone = "halftone"
            elseif tm == "sharp" or tm == "threshold" then tone = "sharp" end
        end
    else
        tone = nil
    end
    return mode, tone
end

-- ===== Subpixel-рендер: 2x3 субпикселя на клетку, блоки CC \128..\159 =====
-- Битовая раскладка глифов принтера CC:Tweaked: 1=TL, 2=TR, 4=ML, 8=MR, 16=BL, 32=BR.
-- Печатный диапазон блоков — 0x80..0x9F (маски 0..31), бит 32 (BR, код 160) недоступен:
-- если закрашен только BR — подсвечиваем MR (бит 8), чтобы пиксель не потерялся.
-- 2 субпикселя в ширину x 3 в высоту = квадратные физические пиксели (клетка шрифта
-- 6x9 px), поэтому пропорции сохраняются БЕЗ charAspect.
local SUBPIXEL_BITS = { tl = 1, tr = 2, ml = 4, mr = 8, bl = 16, br = 32 }
P.SUBPIXEL_BITS = SUBPIXEL_BITS
local WHITE_PAPER_MIN = 236

-- Бумага: прозрачный пиксель (nil) или белый/почти белый цвет (включая White #F6F1EE).
local function isPaperColor(col)
    if col == nil then return true end
    return col[1] >= WHITE_PAPER_MIN and col[2] >= WHITE_PAPER_MIN and col[3] >= WHITE_PAPER_MIN
end
P.isPaperColor = isPaperColor

-- Любой непрозрачный не-белый пиксель (чёрный, синий, оранжевый, ...) = чернила.
local function isInkPixel(v, palette)
    local col = pixelColor(v, palette)
    return col ~= nil and not isPaperColor(col)
end
P.isInkPixel = isInkPixel

-- Bounding box чернил на холсте (nil, если чернил нет).
function P.contentBounds(grid, gw, gh, palette)
    local x0, y0, x1, y1
    if type(grid) ~= "table" then return nil end
    for y = 1, gh do
        local row = grid[y]
        if type(row) == "table" then
            for x = 1, gw do
                if isInkPixel(row[x], palette) then
                    if not x0 or x < x0 then x0 = x end
                    if not x1 or x > x1 then x1 = x end
                    if not y0 or y < y0 then y0 = y end
                    if not y1 or y > y1 then y1 = y end
                end
            end
        end
    end
    if not x0 then return nil end
    return { x0 = x0, y0 = y0, x1 = x1, y1 = y1, w = x1 - x0 + 1, h = y1 - y0 + 1 }
end

-- Подбор сетки клеток cols x rows под рисунок bw x bh исходных пикселей:
--   масштаб s = min(maxSubW / bw, maxSubH / bh), maxSubW = maxCellW * 2, maxSubH = maxCellH * 3;
--   cols0 = round(bw * s / 2), rows0 = round(bh * s / 3), затем перебор (cols0±1, rows0±1)
--   с минимальной ошибкой |(cols*2)/(rows*3) - bw/bh| / (bw/bh).
-- maxCellW/maxCellH = доступная область (pageW x (pageH - headerRows)) минус отступ
-- margin (1 символ) с каждой стороны, если cropToContent включён и отступ влезает.
function P.computeSubpixelLayout(bw, bh, pageW, pageH, opts)
    opts = opts or {}
    bw = math.max(1, tonumber(bw) or 1)
    bh = math.max(1, tonumber(bh) or 1)
    pageW = math.max(1, tonumber(pageW) or 25)
    pageH = math.max(1, tonumber(pageH) or 21)
    local headerRows = (opts.title and opts.header ~= false) and 1 or 0
    local availW = pageW
    local availH = math.max(1, pageH - headerRows)
    local crop = not (opts.cropToContent == false or opts.crop == false)
    local margin = 0
    if crop then
        margin = tonumber(opts.margin)
        if margin == nil then margin = 1 end
        margin = math.max(0, math.floor(margin))
    end
    local maxCellW, maxCellH, useMargin = availW, availH, 0
    if crop and margin > 0 then
        local mw, mh = availW - 2 * margin, availH - 2 * margin
        if mw >= 2 and mh >= 1 then
            maxCellW, maxCellH, useMargin = mw, mh, margin
        end
    end
    if maxCellW < 1 then maxCellW = 1 end
    if maxCellH < 1 then maxCellH = 1 end
    local maxSubW, maxSubH = maxCellW * 2, maxCellH * 3
    local scale = math.min(maxSubW / bw, maxSubH / bh)
    local cols0 = clamp(math.floor(bw * scale / 2 + 0.5), 1, maxCellW)
    local rows0 = clamp(math.floor(bh * scale / 3 + 0.5), 1, maxCellH)
    local target = bw / bh
    local bestC, bestR, bestErr, bestArea = cols0, rows0, math.huge, -1
    for dc = -1, 1 do
        for dr = -1, 1 do
            local c, r = cols0 + dc, rows0 + dr
            if c >= 1 and c <= maxCellW and r >= 1 and r <= maxCellH then
                local sw, sh = c * 2, r * 3
                local err = math.abs(sw / sh - target) / target
                local area = sw * sh
                if err < bestErr - 1e-9 or (math.abs(err - bestErr) <= 1e-9 and area > bestArea) then
                    bestC, bestR, bestErr, bestArea = c, r, err, area
                end
            end
        end
    end
    local cols, rows = bestC, bestR
    local offX = math.max(0, math.floor((availW - cols) / 2))
    local offY = headerRows + math.max(0, math.floor((availH - rows) / 2))
    local lay = {
        cols = cols, rows = rows, offX = offX, offY = offY, headerRows = headerRows,
        subW = cols * 2, subH = rows * 3, maxSubW = maxSubW, maxSubH = maxSubH,
        pageW = pageW, pageH = pageH, availW = availW, availH = availH,
        cropToContent = crop, margin = useMargin, scale = scale, target = target,
        aspect = (cols * 2) / (rows * 3),
    }
    return cols, rows, offX, offY, headerRows, lay
end

local function subpixelMask(tl, tr, ml, mr, bl, br)
    local mask = (tl and 1 or 0) + (tr and 2 or 0) + (ml and 4 or 0) + (mr and 8 or 0) + (bl and 16 or 0)
    if mask == 0 and br then mask = 8 end
    return mask
end

local function subpixelChar(tl, tr, ml, mr, bl, br)
    local mask = subpixelMask(tl, tr, ml, mr, bl, br)
    if mask == 0 then return " " end
    return string.char(128 + mask)
end
P.subpixelMask = subpixelMask
P.subpixelChar = subpixelChar

-- Чернила в субпикселе (u, v) результата tw x th: проекция субпикселя на обрезанный
-- bbox [bx0..bx0+bw-1] x [by0..by0+bh-1].
--   * увеличение/равный масштаб (bw <= tw и bh <= th): точечная выборка по центру
--     субпикселя — чёткие края без утолщения;
--   * уменьшение хотя бы по одной оси: консервативно — чернила, если с субпикселем
--     перекрывается хоть один непустой (не бумажный) исходный пиксель, чтобы тонкие
--     линии не рвались и не пропадали.
local function subpixelInkAt(grid, palette, bx0, by0, bw, bh, u, v, tw, th)
    if bw <= tw and bh <= th then
        local sx = bx0 + math.floor((u - 0.5) * bw / tw)
        local sy = by0 + math.floor((v - 0.5) * bh / th)
        local row = grid[sy]
        return type(row) == "table" and isInkPixel(row[sx], palette) or false
    end
    local x0 = (u - 1) * bw / tw
    local x1 = u * bw / tw
    local y0 = (v - 1) * bh / th
    local y1 = v * bh / th
    local ix0 = math.floor(x0 + 1e-9) + 1
    local ix1 = math.ceil(x1 - 1e-9)
    local iy0 = math.floor(y0 + 1e-9) + 1
    local iy1 = math.ceil(y1 - 1e-9)
    if ix1 > bw then ix1 = bw end
    if iy1 > bh then iy1 = bh end
    for j = iy0, iy1 do
        local row = grid[by0 + j - 1]
        if type(row) == "table" then
            local oy = math.min(y1, j) - math.max(y0, j - 1)
            if oy > 1e-9 then
                for i = ix0, ix1 do
                    local ox = math.min(x1, i) - math.max(x0, i - 1)
                    if ox > 1e-9 and isInkPixel(row[bx0 + i - 1], palette) then return true end
                end
            end
        end
    end
    return false
end

-- Рендер блока cols x rows: каждая клетка -> 2x3 субпикселя -> блок CC \128..\159 / пробел.
function P.renderSubpixel(grid, palette, bx0, by0, bw, bh, cols, rows)
    cols, rows = math.max(1, cols), math.max(1, rows)
    local tw, th = cols * 2, rows * 3
    local ink = {}
    for v = 1, th do
        local line = {}
        for u = 1, tw do
            line[u] = subpixelInkAt(grid, palette, bx0, by0, bw, bh, u, v, tw, th)
        end
        ink[v] = line
    end
    local out = {}
    for r = 1, rows do
        local chars = {}
        local v0 = (r - 1) * 3 + 1
        for c = 1, cols do
            local u0 = (c - 1) * 2 + 1
            chars[c] = subpixelChar(
                ink[v0][u0], ink[v0][u0 + 1],
                ink[v0 + 1][u0], ink[v0 + 1][u0 + 1],
                ink[v0 + 2][u0], ink[v0 + 2][u0 + 1]
            )
        end
        out[r] = table.concat(chars)
    end
    return out
end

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
    if type(obj) == "table" and type(obj.getPageSize) == "function" then
        local ok, a, b = pcall(function() return obj.getPageSize() end)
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

-- Масштабирование исходного холста под страницу с учётом строки заголовка и
-- соотношения сторон символа (charAspect = высота/ширина; у глифа CC 9/6 = 1.5).
-- Печатная ширина = cols * 1, высота = rows * charAspect, поэтому пропорция
--   cols / (rows * charAspect) ~= sw / sh.
-- Физический масштаб (единиц ширины символа на пиксель исходника):
--   k = min(pageW / sw, (pageH - headerRows) * charAspect / sh)
--   cols0 ~= sw * k, rows0 ~= sh * k / charAspect
-- Из соседних пар (cols0±1, rows0±1) выбирается пара с минимальной ошибкой пропорций.
function P.computeLayout(sw, sh, pageW, pageH, opts)
    opts = opts or {}
    sw, sh = math.max(1, tonumber(sw) or 32), math.max(1, tonumber(sh) or 20)
    pageW = math.max(1, tonumber(pageW) or 25)
    pageH = math.max(1, tonumber(pageH) or 21)
    local aspect = tonumber(opts.charAspect) or P.CHAR_ASPECT or CHAR_ASPECT
    if not aspect or aspect <= 0 then aspect = 1.5 end
    local headerRows = (opts.title and opts.header ~= false) and 1 or 0
    local maxW = pageW
    local maxH = math.max(1, pageH - headerRows)
    local k = math.min(maxW / sw, (maxH * aspect) / sh)
    local cols0 = clamp(math.floor(sw * k + 0.5), 1, maxW)
    local rows0 = clamp(math.floor(sh * k / aspect + 0.5), 1, maxH)
    local target = sw / sh -- целевая пропорция ширины/высоты рисунка
    local bestC, bestR, bestErr, bestArea = cols0, rows0, math.huge, -1
    for dc = -1, 1 do
        for dr = -1, 1 do
            local c, r = cols0 + dc, rows0 + dr
            if c >= 1 and c <= maxW and r >= 1 and r <= maxH then
                local phys = c / (r * aspect)
                local err = math.abs(phys - target) / target
                local area = c * r
                if err < bestErr - 1e-9 or (math.abs(err - bestErr) <= 1e-9 and area > bestArea) then
                    bestC, bestR, bestErr, bestArea = c, r, err, area
                end
            end
        end
    end
    return bestC, bestR, headerRows, k, aspect
end

-- Преобразование сетки PhotoCraft (1-based палитра, 0 = прозрачный/бумага) в строки ramp.
-- tone: "sharp" — жёсткий порог без штриховки: ink клетки = максимальная плотность
--         пикселя в клетке (0..1); ink >= 0.45 -> самый плотный символ рампы (\159), иначе " ".
--         Максимум (а не среднее) не даёт тонким линиям рваться и исчезать, а внутри
--         сплошных чёрных линий не остаётся белых «зубьев»/прорезей.
--       "halftone" — средняя плотность клетки -> индекс в рампе (для CC-рампы
--         { " ", \127, \159 }: \127 — средний тон для многоцветных/градиентных работ).
--       "auto"/nil — по холсту: почти двухцветный -> sharp, иначе halftone.
function P.gridToRamp(grid, gw, gh, cols, rows, palette, ramp, tone)
    local rp = ramp or P.ramp or PRINT_RAMP
    cols, rows = math.max(1, cols), math.max(1, rows)
    tone = tostring(tone or P.toneMode or "auto"):lower()
    if tone ~= "sharp" and tone ~= "halftone" then
        tone = isNearlyTwoColor(grid, gw, gh, palette) and "sharp" or "halftone"
    end
    local densest = rp[#rp] or " "
    local sharpThreshold = P.SHARP_INK_THRESHOLD or SHARP_INK_THRESHOLD
    local lines = {}
    for oy = 1, rows do
        local rowChars = {}
        local sy0 = math.floor((oy - 1) * gh / rows) + 1
        local sy1 = math.max(sy0, math.min(gh, math.floor(oy * gh / rows)))
        for ox = 1, cols do
            local sx0 = math.floor((ox - 1) * gw / cols) + 1
            local sx1 = math.max(sx0, math.min(gw, math.floor(ox * gw / cols)))
            local sr, sg, sb, cnt, maxInk = 0, 0, 0, 0, 0
            for sy = sy0, sy1 do
                local grow = grid[sy]
                if type(grow) == "table" then
                    for sx = sx0, sx1 do
                        local col = pixelColor(grow[sx], palette)
                        if col then
                            sr, sg, sb = sr + col[1], sg + col[2], sb + col[3]
                            local pInk = P.inkDensity(col[1], col[2], col[3])
                            if pInk > maxInk then maxInk = pInk end
                        else
                            sr, sg, sb = sr + 255, sg + 255, sb + 255
                        end
                        cnt = cnt + 1
                    end
                else
                    for _ = sx0, sx1 do sr, sg, sb, cnt = sr + 255, sg + 255, sb + 255, cnt + 1 end
                end
            end
            if tone == "sharp" then
                rowChars[ox] = (maxInk >= sharpThreshold) and densest or " "
            else
                if cnt == 0 then sr, sg, sb, cnt = 255, 255, 255, 1 end
                local idx = rampIndexFor(P.inkDensity(sr / cnt, sg / cnt, sb / cnt), #rp)
                rowChars[ox] = rp[idx] or rp[#rp] or " "
            end
        end
        lines[oy] = table.concat(rowChars)
    end
    return lines
end

-- Преобразование холста PhotoCraft в строки страницы.
-- По умолчанию (renderMode = "subpixel"): автообрезка полей (cropToContent), вписывание
-- обрезанного bbox в субпиксельную сетку страницы с отступом ~1 символ и центрированием
-- (с учётом строки заголовка), 2x3 субпикселя на клетку -> блоки \128..\159.
-- Опционально (opts.tone="halftone"/opts.render="halftone"/opts.halftone=true или
-- PrintService.useHalftoneTone()): старая растровая рампа (computeLayout + gridToRamp).
function P.canvasToLines(grid, gw, gh, palette, opts)
    opts = opts or {}
    local pageW, pageH = tonumber(opts.pageW), tonumber(opts.pageH)
    if not pageW or not pageH then pageW, pageH = P.getPageSize(opts.printer) end
    local renderMode, forceTone = P.resolveRender(opts)
    if renderMode == "halftone" then
        local cols, rows, headerRows, _, aspect = P.computeLayout(gw, gh, pageW, pageH, opts)
        local tone = forceTone or P.resolveTone(grid, gw, gh, palette, opts)
        local lines = {}
        if headerRows > 0 then
            local title = tostring(opts.title or "PhotoCraft")
            local chars = splitChars(title)
            if #chars > pageW then title = table.concat(chars, "", 1, math.max(1, pageW - 1)) .. "~" end
            lines[#lines + 1] = title
        end
        local img = P.gridToRamp(grid, gw, gh, cols, rows, palette, opts.ramp or P.ramp, tone)
        for _, ln in ipairs(img) do lines[#lines + 1] = ln end
        return lines, {
            render = "halftone", tone = tone, cols = cols, rows = rows,
            pageW = pageW, pageH = pageH, headerRows = headerRows, charAspect = aspect,
        }
    end
    -- ===== Subpixel (по умолчанию) =====
    local crop = not (opts.cropToContent == false or opts.crop == false)
    local headerRows = (opts.title and opts.header ~= false) and 1 or 0
    local bounds
    if crop then
        bounds = P.contentBounds(grid, gw, gh, palette)
    else
        bounds = { x0 = 1, y0 = 1, x1 = gw, y1 = gh, w = gw, h = gh }
    end
    local lines = {}
    if headerRows > 0 then
        local title = tostring(opts.title or "PhotoCraft")
        local chars = splitChars(title)
        if #chars > pageW then title = table.concat(chars, "", 1, math.max(1, pageW - 1)) .. "~" end
        lines[1] = title
    end
    if not bounds then
        return lines, {
            render = "subpixel", tone = "subpixel", cols = 0, rows = 0, subW = 0, subH = 0,
            maxSubW = pageW * 2, maxSubH = math.max(0, pageH - headerRows) * 3,
            pageSubW = pageW * 2, pageSubH = math.max(0, pageH - headerRows) * 3,
            pageW = pageW, pageH = pageH, headerRows = headerRows,
            cropToContent = crop, empty = true,
        }
    end
    local bw, bh = bounds.w, bounds.h
    local cres = { P.computeSubpixelLayout(bw, bh, pageW, pageH, opts) }
    local cols, rows, offX, offY, lay = cres[1], cres[2], cres[3], cres[4], cres[6]
    local block = P.renderSubpixel(grid, palette, bounds.x0, bounds.y0, bw, bh, cols, rows)
    -- центрирование: пустые строки над блоком дописываются в lines (печать идёт с row=1);
    -- offY — число строк страницы над блоком (включая строку заголовка), bloc начинается с offY+1
    while #lines < offY do lines[#lines + 1] = "" end
    for r = 1, rows do lines[offY + r] = block[r] end
    return lines, {
        render = "subpixel", tone = "subpixel",
        cols = cols, rows = rows, subW = cols * 2, subH = rows * 3,
        maxSubW = lay.maxSubW, maxSubH = lay.maxSubH,
        pageSubW = pageW * 2, pageSubH = math.max(0, pageH - headerRows) * 3,
        pageW = pageW, pageH = pageH, headerRows = headerRows,
        cropToContent = crop, margin = lay.margin, scale = lay.scale,
        aspect = lay.aspect, target = lay.target,
        bbox = { x0 = bounds.x0, y0 = bounds.y0, x1 = bounds.x1, y1 = bounds.y1, w = bw, h = bh },
        x = offX + 1, y = offY + 1, offX = offX, offY = offY, empty = false,
    }
end

-- ===== Строгий протокол принтера CC: Tweaked =====
local function checkPrinterApi(pr)
    if type(pr) ~= "table" then return false, "No printer" end
    for _, m in ipairs({ "newPage", "write", "setCursorPos", "endPage" }) do
        if type(pr[m]) ~= "function" then return false, "Printer API mismatch" end
    end
    return true
end

local function checkSupplies(pr)
    if type(pr) ~= "table" then return false, "No printer" end
    local paper, ink = nil, nil
    if type(pr.getPaperLevel) == "function" then
        local ok, v = pcall(function() return pr.getPaperLevel() end)
        if ok and type(v) == "number" then paper = v end
    end
    if type(pr.getInkLevel) == "function" then
        local ok, v = pcall(function() return pr.getInkLevel() end)
        if ok and type(v) == "number" then ink = v end
    end
    if paper ~= nil and paper <= 0 then return false, "No paper" end
    if ink ~= nil and ink <= 0 then return false, "No ink" end
    return true
end
P.checkSupplies = checkSupplies

-- Печать одной страницы: newPage -> setPageTitle -> setCursorPos(1, r)+write(line) -> endPage
local function sendPage(pr, lines, opts)
    local apiOk, apiErr = checkPrinterApi(pr)
    if not apiOk then return false, apiErr end
    local supOk, supErr = checkSupplies(pr)
    if not supOk then return false, supErr end
    local okN, resN = pcall(function() return pr.newPage() end)
    if not okN or resN ~= true then return false, "No paper or ink" end
    local title = opts.pageTitle or ((opts.header ~= false) and opts.title or nil)
    if title and type(pr.setPageTitle) == "function" then
        pcall(function() pr.setPageTitle(tostring(title)) end)
    end
    local pageW, pageH = P.getPageSize({ obj = pr })
    local row = 1
    for i = 1, #(lines or {}) do
        if row > pageH then break end
        local line = tostring(lines[i] or "")
        local chars = splitChars(line)
        if #chars > pageW then line = table.concat(chars, "", 1, pageW) end
        local okC = pcall(function() pr.setCursorPos(1, row) end)
        if okC then
            pcall(function() pr.write(line) end)
        end
        row = row + 1
    end
    local okE, resE = pcall(function() return pr.endPage() end)
    if not okE or resE == false then return false, "Print failed" end
    return true
end

function P.printLines(lines, opts)
    opts = opts or {}
    local pr = opts.printer and ((type(opts.printer) == "table" and opts.printer.obj) or opts.printer) or nil
    if not pr then local f = P.findPrinter(); pr = f and f.obj or nil end
    if type(pr) ~= "table" then return false, "No printer" end
    local apiOk, apiErr = checkPrinterApi(pr)
    if not apiOk then return false, apiErr end
    local supOk, supErr = checkSupplies(pr)
    if not supOk then return false, supErr end
    local pageW, pageH = P.getPageSize({ obj = pr })
    local chunks, cur = {}, {}
    for _, raw in ipairs(lines or {}) do
        local chars = splitChars(raw)
        if #chars == 0 then chars = { "" } end
        local pos = 1
        while pos <= #chars do
            if #cur >= pageH then chunks[#chunks + 1] = cur; cur = {} end
            cur[#cur + 1] = table.concat(chars, "", pos, math.min(#chars, pos + pageW - 1))
            pos = pos + pageW
        end
    end
    if #cur > 0 or #chunks == 0 then chunks[#chunks + 1] = cur end
    for _, chunk in ipairs(chunks) do
        local ok, err = sendPage(pr, chunk, opts)
        if not ok then return false, err end
    end
    return true
end

function P.printText(text, opts)
    opts = opts or {}
    local rawLines = {}
    local s = tostring(text or "")
    for line in (s .. "\n"):gmatch("(.-)\n") do rawLines[#rawLines + 1] = (line:gsub("\r$", "")) end
    if #rawLines > 0 and rawLines[#rawLines] == "" and s:sub(-1) == "\n" then table.remove(rawLines) end
    local lines = {}
    if opts.title and opts.header ~= false then lines[#lines + 1] = tostring(opts.title) end
    for _, ln in ipairs(rawLines) do lines[#lines + 1] = ln end
    if not opts.pageTitle then opts.pageTitle = opts.title end
    return P.printLines(lines, opts)
end

local function flattenPhotoCraftLayers(layers)
    if type(layers) ~= "table" or #layers == 0 then return nil end
    local base = nil
    for i = 1, #layers do
        local l = layers[i]
        if type(l) == "table" and l.visible ~= false and type(l.pixels) == "table" then
            if not base then
                base = {}
                for y = 1, #l.pixels do
                    base[y] = {}
                    local row = l.pixels[y]
                    if type(row) == "table" then
                        for x = 1, #row do base[y][x] = row[x] or 0 end
                    end
                end
            else
                for y = 1, #l.pixels do
                    local brow, lrow = base[y], l.pixels[y]
                    if type(brow) == "table" and type(lrow) == "table" then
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

local function linesHaveInk(lines, fromRow)
    for i = math.max(1, tonumber(fromRow) or 1), #(lines or {}) do
        local ln = tostring(lines[i] or "")
        if ln:find("%S") then return true end
    end
    return false
end
P.linesHaveInk = linesHaveInk

function P.printPhotoCraftData(data, opts)
    opts = opts or {}
    if type(data) ~= "table" then return false, "No PhotoCraft data" end
    local layers = data.layers
    local palette = data.palette
    if type(layers) ~= "table" and type(data.pcLayers) == "table" then layers = data.pcLayers end
    if type(palette) ~= "table" and type(data.pcPalette) == "table" then palette = data.pcPalette end
    if type(palette) ~= "table" and type(getPcPalette) == "function" then palette = getPcPalette() end
    if type(palette) ~= "table" then palette = PC_BASE_PALETTE end
    local grid = flattenPhotoCraftLayers(layers)
    if not grid then return false, "No layers" end
    local gh = #grid
    local gw = 0
    for y = 1, gh do if type(grid[y]) == "table" and #grid[y] > gw then gw = #grid[y] end end
    if gw < 1 or gh < 1 then return false, "Empty canvas" end
    -- Есть ли на холсте вообще закрашенные пиксели (не прозрачные)
    local hasPixels = false
    for y = 1, gh do
        local row = grid[y]
        if type(row) == "table" then
            for x = 1, gw do
                if pixelColor(row[x], palette) ~= nil then hasPixels = true; break end
            end
        end
        if hasPixels then break end
    end
    if not hasPixels then return false, "Canvas is empty" end
    -- 1) Принтер, API, бумага и чернила — до генерации страницы и до newPage()
    local pr = opts.printer and ((type(opts.printer) == "table" and opts.printer.obj) or opts.printer) or nil
    if not pr then local f = P.findPrinter(); pr = f and f.obj or nil end
    if type(pr) ~= "table" then return false, "No printer" end
    local apiOk, apiErr = checkPrinterApi(pr)
    if not apiOk then return false, apiErr end
    local supOk, supErr = checkSupplies(pr)
    if not supOk then return false, supErr end
    opts.printer = pr
    opts.pageTitle = opts.pageTitle or opts.title or data.name or "PhotoCraft"
    if opts.header == true and not opts.title then opts.title = data.name or "PhotoCraft" end
    if opts.header == false then opts.title = nil end
    local function buildLines(ramp)
        local o = {}
        for k, v in pairs(opts) do o[k] = v end
        o.ramp = ramp
        return P.canvasToLines(grid, gw, gh, palette, o)
    end
    local lines, meta = buildLines(opts.ramp or P.ramp)
    local headerRows = (opts.title and opts.header ~= false) and 1 or 0
    if not linesHaveInk(lines, 1 + headerRows) then
        -- Страховка от «пустых» строк (например, кастомная рампа из пробелов): пробуем
        -- стандартную CC-рампу; если и там нет чернил — бумагу не тратим
        local asc = buildLines(PRINT_RAMP_CC)
        if linesHaveInk(asc, 1 + headerRows) then
            lines = asc
        else
            return false, "Nothing to print"
        end
    end
    local ok, info = P.printLines(lines, opts)
    if ok then return true, info or meta end
    return false, info
end

function P.printPhotoCraft(opts)
    opts = opts or {}
    if opts.data then return P.printPhotoCraftData(opts.data, opts) end
    local layers = type(state) == "table" and state.pcLayers or nil
    local palette = type(getPcPalette) == "function" and getPcPalette() or (PC_BASE_PALETTE or nil)
    if not layers then return false, "No PhotoCraft canvas" end
    local data = { layers = layers, palette = palette, active = state and state.pcActive }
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

-- ===== Тест шрифта принтера: один лист =====
-- Строка с литеральным UTF-8 "░ ▒ ▓ █" и строка с \127 + все 1-байтовые блоки
-- \128..\159 с подписями числовых кодов: на бумаге сразу видно, какие коды
-- реально рисуют блоки, а какие дают кракозябры/пустоту.
function P.fontTestLines()
    local lines = {}
    lines[#lines + 1] = "Axis 1 printer font test"
    lines[#lines + 1] = "UTF8: ░ ▒ ▓ █"
    lines[#lines + 1] = "CC: 127:\127 143:\143 159:\159"
    for base = 128, 159, 4 do
        local parts = {}
        for code = base, base + 3 do
            parts[#parts + 1] = tostring(code) .. ":" .. string.char(code)
        end
        lines[#lines + 1] = table.concat(parts, " ")
    end
    return lines
end

-- Печатает ОДИН тестовый лист (строгий порядок printer API как в printLines).
function P.printFontTest(opts)
    opts = opts or {}
    local pr = opts.printer and ((type(opts.printer) == "table" and opts.printer.obj) or opts.printer) or nil
    if not pr then local f = P.findPrinter(); pr = f and f.obj or nil end
    if type(pr) ~= "table" then return false, "No printer" end
    local apiOk, apiErr = checkPrinterApi(pr)
    if not apiOk then return false, apiErr end
    local supOk, supErr = checkSupplies(pr)
    if not supOk then return false, supErr end
    local pageW, pageH = P.getPageSize({ obj = pr })
    local lines = {}
    for _, ln in ipairs(P.fontTestLines()) do
        local chars = splitChars(ln)
        if #chars > pageW then ln = table.concat(chars, "", 1, pageW) end
        lines[#lines + 1] = ln
    end
    while #lines > pageH do table.remove(lines) end
    local o = {}
    for k, v in pairs(opts) do o[k] = v end
    o.printer = pr
    o.pageTitle = opts.pageTitle or "Font test"
    o.header = false
    return P.printLines(lines, o)
end
P.print_test = P.printFontTest
P.printTest = P.printFontTest

return P
