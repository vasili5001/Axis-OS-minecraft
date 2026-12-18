-- axis/boot.lua — экран загрузки Axis 1: толстый шестиугольный загрузчик (гексагон).
-- GPU (DirectGPU): чёрный фон, тусклый шестиугольный трек и логотип </> рисуются ОДИН раз;
-- на каждом кадре перерисовывается только контур (тёмный трек + яркий бегущий сегмент).
-- Движение — строго по os.epoch("utc") от bootStartMs: полный обход 6 граней за
-- HEX_PERIOD_MS (~1.4 с), по часовой стрелке, длина яркой полосы ~1.7 грани (0.28
-- периметра). Без блокирующих пауз и без gpu.* в term-режиме.
-- Term/Pocket: шестиугольник символами терминала (точки трека, "o"/"@" — бегущий сегмент).

local B = {}

-- ===== Константы шестиугольного загрузчика =====
B.HEX_POINTY_TOP = true              -- вершиной вверх (вертикальные боковые грани обрамляют </>)
B.HEX_THICKNESS = 8                  -- толщина граней по умолчанию (как толстое кольцо 5–8 px)
B.HEX_PERIOD_MS = 1400               -- период полного обхода всех 6 граней, мс (1200–1600)
B.HEX_SEGMENT_FRAC = 0.28            -- длина яркой бегущей полосы (~1.7 грани из 6)
B.HEX_COLOR_TRACK = "#411909"        -- приглушённый тёмно-оранжевый трек (mix #0b0a0c и #ff5000, 22%)
B.HEX_COLOR_ACTIVE = "#ff5000"       -- яркий активный сегмент
B.MIN_SHOW_MS = 1250                 -- минимальная длительность сплеша, мс
B.STEPS = 12                         -- (legacy) оставлено для совместимости

local function clamp(v, mn, mx)
    if v < mn then return mn end
    if v > mx then return mx end
    return v
end

local function mix(a, b, t)
    t = clamp(tonumber(t) or 0, 0, 1)
    return {
        math.floor(a[1] + (b[1] - a[1]) * t + 0.5),
        math.floor(a[2] + (b[2] - a[2]) * t + 0.5),
        math.floor(a[3] + (b[3] - a[3]) * t + 0.5),
    }
end

local function hexToRgb(hex)
    if type(hex) ~= "string" then return nil end
    local h = hex:gsub("#", "")
    if #h ~= 6 or not h:match("^[0-9a-fA-F]+$") then return nil end
    return { tonumber(h:sub(1, 2), 16), tonumber(h:sub(3, 4), 16), tonumber(h:sub(5, 6), 16) }
end

local function nowMs()
    if type(os) == "table" and type(os.epoch) == "function" then
        local ok, v = pcall(os.epoch, "utc")
        if ok and type(v) == "number" then return v end
    end
    return 0
end
B.nowMs = nowMs

-- Доля пройденного периметра [0,1) по реальному времени (os.epoch("utc")).
local function pStartAt(now, startMs)
    local period = tonumber(B.HEX_PERIOD_MS) or 1400
    if period <= 0 then period = 1400 end
    local p = ((tonumber(now) or 0) - (tonumber(startMs) or 0)) / period
    p = p - math.floor(p)
    if p < 0 then p = p + 1 end
    return p
end
B.pStartAt = pStartAt

-- ===================== GPU: растровые примитивы (только pcall(gpu.fillRect)) =====================
-- DirectGPU.drawPolygon рисует только контур, drawLine — 1 px, поэтому толстые грани
-- растрируем в горизонтальные полосы fillRect (как логотип) + круглые заглушки-диски.

local function fillPolyAbs(gpu, disp, pts, col)
    local n = #pts
    if n < 3 then return end
    local minY, maxY = math.huge, -math.huge
    for i = 1, n do
        local p = pts[i]
        if p[2] < minY then minY = p[2] end
        if p[2] > maxY then maxY = p[2] end
    end
    for y = math.floor(minY), math.ceil(maxY) do
        local sy = y + 0.5
        local xs = {}
        for i = 1, n do
            local a, c = pts[i], pts[(i % n) + 1]
            local y1, y2 = a[2], c[2]
            if (y1 <= sy and y2 > sy) or (y2 <= sy and y1 > sy) then
                xs[#xs + 1] = a[1] + (sy - y1) / (y2 - y1) * (c[1] - a[1])
            end
        end
        table.sort(xs)
        for i = 1, #xs - 1, 2 do
            local x1 = math.floor(xs[i] + 0.5)
            local x2 = math.floor(xs[i + 1] + 0.5)
            if x2 >= x1 then
                pcall(gpu.fillRect, disp, x1, y, x2 - x1 + 1, 1, col[1], col[2], col[3])
            end
        end
    end
end

local function fillPolygon(gpu, disp, poly, cx, cy, s, col)
    local pts = {}
    for i = 1, #poly do
        local p = poly[i]
        pts[i] = { cx + p[1] * s, cy + p[2] * s }
    end
    fillPolyAbs(gpu, disp, pts, col)
end

-- Закрашенный диск по пиксельным центрам: (x+0.5-cx)^2 + (y+0.5-cy)^2 <= rad^2
local function fillDisk(gpu, disp, cx, cy, rad, col)
    if rad <= 0 then return end
    local r2 = rad * rad
    local y0, y1 = math.floor(cy - rad), math.ceil(cy + rad) - 1
    for y = y0, y1 do
        local dy = y + 0.5 - cy
        local d2 = r2 - dy * dy
        if d2 >= 0 then
            local dx = math.sqrt(d2)
            local xa = math.ceil(cx - dx - 0.5)
            local xb = math.floor(cx + dx - 0.5)
            if xb >= xa then
                pcall(gpu.fillRect, disp, xa, y, xb - xa + 1, 1, col[1], col[2], col[3])
            end
        end
    end
end

-- Толстый отрезок: закрашенный четырёхугольник (квадратные торцы закрываются дисками).
local function thickSegment(gpu, disp, p0, p1, half, col)
    local dx, dy = p1[1] - p0[1], p1[2] - p0[2]
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 1e-6 then return end
    local nx, ny = -dy / len * half, dx / len * half
    fillPolyAbs(gpu, disp, {
        { p0[1] + nx, p0[2] + ny },
        { p1[1] + nx, p1[2] + ny },
        { p1[1] - nx, p1[2] - ny },
        { p0[1] - nx, p0[2] - ny },
    }, col)
end

-- 6 вершин правильного шестиугольника (в экранных пикселях, Y вниз).
local function hexVertices(cx, cy, radius, pointyTop)
    local verts = {}
    local offset = pointyTop and (math.pi / 2) or 0
    for i = 1, 6 do
        local angle = (i - 1) * (math.pi / 3) - offset
        verts[i] = { cx + radius * math.cos(angle), cy + radius * math.sin(angle) }
    end
    return verts
end

-- Точка на периметре для параметра t в [0,1) (по часовой стрелке: 1→2→...→6→1).
local function hexPoint(st, t)
    t = t - math.floor(t)
    if t < 0 then t = t + 1 end
    local f = t * 6
    local idx = math.floor(f)
    if idx >= 6 then idx = 5 end
    local u = f - idx
    local a, b = st.verts[idx + 1], st.verts[((idx + 1) % 6) + 1]
    return a[1] + (b[1] - a[1]) * u, a[2] + (b[2] - a[2]) * u
end

-- Полный тёмный трек: 6 толстых граней + круглые заглушки в вершинах (без щелей).
local function drawHexTrack(gpu, disp, st, col)
    local half = st.half
    for i = 1, 6 do
        thickSegment(gpu, disp, st.verts[i], st.verts[(i % 6) + 1], half, col)
    end
    for i = 1, 6 do
        fillDisk(gpu, disp, st.verts[i][1], st.verts[i][2], half, col)
    end
end

-- Часть активного сегмента в пределах [a, b] (0 <= a < b <= 1).
local function drawActiveRange(gpu, disp, st, a, b, col)
    if b <= a then return end
    local eps = 1e-9
    for i = 1, 6 do
        local e0 = (i - 1) / 6
        local e1 = i / 6
        local s = math.max(a, e0)
        local e = math.min(b, e1)
        if e > s + eps then
            local aV, bV = st.verts[i], st.verts[(i % 6) + 1]
            local ua = (s - e0) * 6
            local ub = (e - e0) * 6
            local p0 = { aV[1] + (bV[1] - aV[1]) * ua, aV[2] + (bV[2] - aV[2]) * ua }
            local p1 = { aV[1] + (bV[1] - aV[1]) * ub, aV[2] + (bV[2] - aV[2]) * ub }
            thickSegment(gpu, disp, p0, p1, st.half, col)
            fillDisk(gpu, disp, p0[1], p0[2], st.half, col)
            fillDisk(gpu, disp, p1[1], p1[2], st.half, col)
        end
    end
end

-- Яркий бегущий сегмент [pStart, pStart + HEX_SEGMENT_FRAC] с переносом через 1.0.
local function drawHexActive(gpu, disp, st, pStart, col)
    local frac = B.HEX_SEGMENT_FRAC
    local pEnd = pStart + frac
    if pEnd <= 1 then
        drawActiveRange(gpu, disp, st, pStart, pEnd, col)
    else
        drawActiveRange(gpu, disp, st, pStart, 1, col)
        drawActiveRange(gpu, disp, st, 0, pEnd - 1, col)
    end
    -- Круглые заглушки: хвост, голова и вершины, попавшие внутрь сегмента.
    local sx, sy = hexPoint(st, pStart)
    fillDisk(gpu, disp, sx, sy, st.half, col)
    local ex, ey = hexPoint(st, pEnd)
    fillDisk(gpu, disp, ex, ey, st.half, col)
    local eps = 1e-9
    for k = 0, 5 do
        local vt = k / 6
        local inside
        if pEnd <= 1 then
            inside = (vt > pStart + eps and vt < pEnd - eps)
        else
            inside = (vt > pStart + eps) or (vt < (pEnd - 1) - eps)
        end
        if inside then
            local v = st.verts[k + 1]
            fillDisk(gpu, disp, v[1], v[2], st.half, col)
        end
    end
end

local function gpuGeometry(W, H)
    local base = math.min(W, H)
    -- Радиус чуть больше старого круга (~+7%): inradius = R * cos(30°) ≈ 0.866 R,
    -- логотип </> свободно помещается внутри с комфортным отступом от граней.
    local radius = math.max(26, math.floor(base * 0.32 + 0.5))
    local thickness = math.floor(radius * 0.09 + 0.5)
    thickness = clamp(thickness, 4, B.HEX_THICKNESS)
    thickness = math.max(3, math.min(thickness, math.floor(radius / 3)))
    return radius, thickness
end

-- Статика GPU: чёрный фон, тусклый шестиугольный трек и логотип </> — один раз при старте сплеша.
local function drawGpuStatic(st)
    local gpu, disp = st.gpu, st.disp
    local bg = st.bg
    pcall(gpu.fillRect, disp, 0, 0, st.W, st.H, bg[1], bg[2], bg[3])
    drawHexTrack(gpu, disp, st, st.dim)
    if type(st.logo) == "table" and #st.logo > 0 then
        for _, poly in ipairs(st.logo) do
            fillPolygon(gpu, disp, poly, st.cx, st.cy, st.logoSize, st.bright)
        end
    elseif type(gpu.drawText) == "function" then
        local fs = math.max(10, math.floor(st.logoSize * 0.45))
        local tx = st.cx - fs * 0.75
        local ty = st.cy - fs * 0.5
        local okM, m = pcall(gpu.measureText, "</>", st.font, fs, "bold")
        if okM and type(m) == "table" and tonumber(m.width) then tx = st.cx - tonumber(m.width) / 2 end
        if okM and type(m) == "table" and tonumber(m.height) then ty = st.cy - tonumber(m.height) / 2 end
        pcall(gpu.drawText, disp, "</>", tx, ty, st.bright[1], st.bright[2], st.bright[3], st.font, fs, "bold")
    end
end

local function gpuTick(st, now)
    local p = pStartAt(now, st.bootStartMs)
    if st.prevP ~= nil and math.abs(p - st.prevP) < 1e-9 then return false end
    local gpu, disp = st.gpu, st.disp
    -- Обновляем только контур: тёмный трек + новый активный сегмент поверх.
    drawHexTrack(gpu, disp, st, st.dim)
    drawHexActive(gpu, disp, st, p, st.bright)
    st.prevP = p
    if type(_G) == "table" then _G.AXIS_BOOT_ACTIVE = true end
    pcall(gpu.updateDisplay, disp)
    if type(_G) == "table" then _G.AXIS_BOOT_ACTIVE = nil end
    return true
end

-- ===================== Term / Pocket: только term.*, без gpu.* =====================

local function termGeometry(tw, th)
    local cx = math.floor((tw + 1) / 2)
    local cy = math.floor((th + 1) / 2)
    local maxRy = math.max(2, math.min(cy - 2, th - cy - 1))
    local ry = math.min(maxRy, math.max(3, math.floor(th * 0.36 + 0.5)))
    local maxDx = math.max(3, math.min(cx - 2, tw - cx - 1))
    local dx = math.min(maxDx, math.max(3, math.floor(ry * 1.3 + 0.5)))
    return cx, cy, dx, ry
end

local function termIsLogoCell(st, x, y)
    return y == st.ly and x >= st.lx and x <= st.lx + 2
end

-- Точка на периметре в координатах ячейки (дробная).
local function termPoint(st, t)
    t = t - math.floor(t)
    if t < 0 then t = t + 1 end
    local f = t * 6
    local idx = math.floor(f)
    if idx >= 6 then idx = 5 end
    local u = f - idx
    local a, b = st.hexV[idx + 1], st.hexV[((idx + 1) % 6) + 1]
    return a[1] + (b[1] - a[1]) * u, a[2] + (b[2] - a[2]) * u
end

-- Уникальные клетки терминала на интервале периметра [a, b] (по ходу движения).
local function termCellsRange(st, a, b)
    local pts, seen = {}, {}
    if b <= a then return pts end
    local steps = math.max(2, math.ceil((b - a) * 1200))
    for i = 0, steps do
        local t = a + (b - a) * (i / steps)
        local fx, fy = termPoint(st, t)
        local x = math.floor(fx + 0.5)
        local y = math.floor(fy + 0.5)
        if x >= 1 and x <= st.tw and y >= 1 and y <= st.th and not termIsLogoCell(st, x, y) then
            local key = x * 1000 + y
            if not seen[key] then
                seen[key] = true
                pts[#pts + 1] = { x = x, y = y }
            end
        end
    end
    return pts
end

local function termActiveCells(st, pStart)
    local frac = B.HEX_SEGMENT_FRAC
    local pEnd = pStart + frac
    local out, seen = {}, {}
    local function add(list)
        for _, p in ipairs(list) do
            local key = p.x * 1000 + p.y
            if not seen[key] then
                seen[key] = true
                out[#out + 1] = p
            end
        end
    end
    if pEnd <= 1 then
        add(termCellsRange(st, pStart, pEnd))
    else
        add(termCellsRange(st, pStart, 1))
        add(termCellsRange(st, 0, pEnd - 1))
    end
    return out
end

local function termWrite(color, x, y, text)
    pcall(term.setTextColor, color)
    pcall(term.setCursorPos, x, y)
    pcall(term.write, tostring(text))
end

-- Статика term: палитра/фон, шестиугольный трек точками и логотип </> по центру — один раз.
local function termStatic(st)
    if type(term) ~= "table" then return end
    local setPal = term.setPaletteColor or term.setPaletteColour
    if type(setPal) == "function" then
        pcall(setPal, st.orange, st.bright[1] / 255, st.bright[2] / 255, st.bright[3] / 255)
    end
    pcall(term.setBackgroundColor, st.black)
    pcall(term.clear)
    local cells = termCellsRange(st, 0, 1)
    pcall(term.setTextColor, st.gray)
    for _, p in ipairs(cells) do
        pcall(term.setCursorPos, p.x, p.y)
        pcall(term.write, ".")
    end
    termWrite(st.orange, st.lx, st.ly, "</>")
    st.prevActive = nil
    st.prevP = nil
end

local function termDrawActive(st, pStart)
    local active = termActiveCells(st, pStart)
    for i = 1, #active do
        local p = active[i]
        pcall(term.setTextColor, st.orange)
        pcall(term.setCursorPos, p.x, p.y)
        pcall(term.write, i == #active and "@" or "o")
    end
    return active
end

local function termTick(st, now)
    local p = pStartAt(now, st.bootStartMs)
    if st.prevP ~= nil and math.abs(p - st.prevP) < 1e-9 then return false end
    if st.prevActive then
        -- Стираем предыдущий сегмент: возвращаем точки трека
        pcall(term.setTextColor, st.gray)
        for _, c in ipairs(st.prevActive) do
            pcall(term.setCursorPos, c.x, c.y)
            pcall(term.write, ".")
        end
    end
    st.prevActive = termDrawActive(st, p)
    st.prevP = p
    return true
end

-- ===================== Состояние и публичный API =====================

local S = nil

local function buildState(opts)
    local th = opts.themeRGB or hexToRgb(B.HEX_COLOR_ACTIVE) or { 255, 80, 0 }
    local st = {
        isTerm = opts.isTermBridge == true,
        gpu = opts.gpu, disp = opts.disp,
        W = tonumber(opts.W) or 492, H = tonumber(opts.H) or 328,
        bright = { th[1], th[2], th[3] },
        logo = opts.logo, font = opts.font,
        bootStartMs = tonumber(opts.bootStartMs) or nowMs(),
        bg = { 11, 10, 12 },
    }
    st.dim = mix(st.bg, st.bright, 0.22)
    if st.isTerm then
        local tw, thh = 26, 20
        if type(term) == "table" and type(term.getSize) == "function" then
            local ok, w, h = pcall(term.getSize)
            if ok and tonumber(w) and tonumber(h) then tw, thh = tonumber(w), tonumber(h) end
        end
        st.tw, st.th = tw, thh
        st.cx, st.cy, st.rx, st.ry = termGeometry(tw, thh)
        -- 6 вершин текстового шестиугольника (вершиной вверх, по часовой стрелке)
        local cx, cy, dx, ry = st.cx, st.cy, st.rx, st.ry
        local hh = ry / 2
        st.hexV = {
            { cx, cy - ry }, { cx + dx, cy - hh }, { cx + dx, cy + hh },
            { cx, cy + ry }, { cx - dx, cy + hh }, { cx - dx, cy - hh },
        }
        st.orange = (type(colors) == "table" and colors.orange) or 2
        st.black = (type(colors) == "table" and colors.black) or 16
        st.gray = (type(colors) == "table" and colors.gray) or 8
        st.lx = math.max(1, math.floor((tw - 3) / 2) + 1)
        st.ly = clamp(math.floor((thh + 1) / 2), 1, math.max(1, thh))
    else
        local base = math.min(st.W, st.H)
        st.radius, st.thickness = gpuGeometry(st.W, st.H)
        st.half = st.thickness / 2
        st.cx, st.cy = st.W / 2, st.H / 2
        st.verts = hexVertices(st.cx, st.cy, st.radius, B.HEX_POINTY_TOP)
        st.logoSize = math.max(28, math.floor(base * 0.25))
    end
    return st
end

-- Начать сплеш: нарисовать статику (фон, трек, логотип) и первый кадр шестиугольника.
function B.begin(opts)
    opts = opts or {}
    local st = buildState(opts)
    S = st
    if st.isTerm then
        termStatic(st)
    else
        drawGpuStatic(st)
    end
    B.tick(st.bootStartMs)
    return true
end

-- Обновить только контур по текущему времени (os.epoch("utc")); без блокирующих пауз.
function B.tick(now)
    if not S then return false end
    local st = S
    local ok, changed = pcall(function()
        if st.isTerm then return termTick(st, now) else return gpuTick(st, now) end
    end)
    return ok and changed == true
end

-- Завершить сплеш: сбросить состояние (дальше главный цикл ОС сам управляет экраном).
function B.finish()
    local st = S
    S = nil
    if st and st.isTerm and type(term) == "table" and type(colors) == "table" and colors.white then
        pcall(term.setTextColor, colors.white)
    end
    return true
end

function B.isActive() return S ~= nil end
function B.getState() return S end

-- Совместимый stateless-рендер одного полного кадра (для тестов/внешних вызовов).
function B.draw(opts)
    opts = opts or {}
    local st = buildState(opts)
    local p
    if type(opts.phase) == "number" and type(opts.bootStartMs) ~= "number" and type(opts.nowMs) ~= "number" then
        p = opts.phase - math.floor(opts.phase)
    else
        p = pStartAt(tonumber(opts.nowMs) or nowMs(), st.bootStartMs)
    end
    if st.isTerm then
        termStatic(st)
        termDrawActive(st, p)
    else
        drawGpuStatic(st)
        drawHexActive(st.gpu, st.disp, st, p, st.bright)
        if type(_G) == "table" then _G.AXIS_BOOT_ACTIVE = true end
        pcall(st.gpu.updateDisplay, st.disp)
        if type(_G) == "table" then _G.AXIS_BOOT_ACTIVE = nil end
    end
    return true
end

return B
