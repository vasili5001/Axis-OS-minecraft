-- axis/boot.lua — экран загрузки Axis 1 с вращающимся кольцом в цвете темы.
-- Работает и на DirectGPU (точные RGB), и в терминальном режиме (палитра CC
-- переопределяется через term.setPaletteColor).

local B = {}
B.STEPS = 12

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

local function fillPolygon(gpu, disp, poly, cx, cy, s, r, g, b)
    local pts = {}
    for i = 1, #poly do
        local p = poly[i]
        pts[i] = { cx + p[1] * s, cy + p[2] * s }
    end
    local minY, maxY = math.huge, -math.huge
    for _, p in ipairs(pts) do
        if p[2] < minY then minY = p[2] end
        if p[2] > maxY then maxY = p[2] end
    end
    local n = #pts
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
                pcall(gpu.fillRect, disp, x1, y, x2 - x1 + 1, 1, r, g, b)
            end
        end
    end
end

local function drawThickLine(gpu, disp, x1, y1, x2, y2, col, thick)
    thick = math.max(1, math.floor(tonumber(thick) or 1))
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.001 then return end
    local nx, ny = -dy / len, dx / len
    local half = (thick - 1) / 2
    for i = 0, thick - 1 do
        local o = -half + i
        pcall(gpu.drawLine, disp,
            math.floor(x1 + nx * o + 0.5), math.floor(y1 + ny * o + 0.5),
            math.floor(x2 + nx * o + 0.5), math.floor(y2 + ny * o + 0.5),
            col[1], col[2], col[3])
    end
end

local function drawArc(gpu, disp, cx, cy, radius, a0, a1, steps, thick, col)
    local prevX, prevY = nil, nil
    for i = 0, steps do
        local a = a0 + (a1 - a0) * (i / math.max(1, steps))
        local x = cx + math.cos(a) * radius
        local y = cy + math.sin(a) * radius
        if prevX then
            drawThickLine(gpu, disp, prevX, prevY, x, y, col, thick)
        end
        prevX, prevY = x, y
    end
end

local function drawGpu(opts, phase)
    local gpu, disp, W, H = opts.gpu, opts.disp, opts.W, opts.H
    local th = opts.themeRGB or { 255, 80, 0 }
    local bg = { 11, 10, 12 }
    local dim = mix(bg, th, 0.20)

    pcall(gpu.fillRect, disp, 0, 0, W, H, bg[1], bg[2], bg[3])
    local cx, cy = math.floor(W / 2), math.floor(H / 2)
    local base = math.min(W, H)
    local radius = math.max(24, math.floor(base * 0.31))
    local logoSize = math.max(28, math.floor(base * 0.25))
    local thickRing = math.max(2, math.floor(base * 0.010))

    -- Полное тусклое кольцо-направляющая
    drawArc(gpu, disp, cx, cy, radius, 0, math.pi * 2, 64, 1, dim)
    -- Вращающаяся яркая дуга (около 110 градусов)
    local a0 = (tonumber(phase) or 0) * math.pi * 2 - math.pi / 2
    drawArc(gpu, disp, cx, cy, radius, a0, a0 + math.pi * 0.62, 30, thickRing, th)
    -- Голова дуги
    local ax = cx + math.cos(a0) * radius
    local ay = cy + math.sin(a0) * radius
    local dot = math.max(2, thickRing)
    pcall(gpu.fillRect, disp, math.floor(ax - dot / 2), math.floor(ay - dot / 2), dot, dot, th[1], th[2], th[3])

    -- Логотип Axis (</> с пером) из Graphics.LOGO
    if opts.logo then
        for _, poly in ipairs(opts.logo) do
            fillPolygon(gpu, disp, poly, cx, cy, logoSize, th[1], th[2], th[3])
        end
    else
        pcall(gpu.drawText, disp, "</>", cx - 20, cy - 10, th[1], th[2], th[3], opts.font, math.max(10, math.floor(logoSize * 0.35)), "bold")
    end

    if type(gpu.drawText) == "function" then
        local title = "AXIS 1"
        local fs = math.max(9, math.floor(base * 0.040))
        local ty = math.min(H - fs - 4, cy + radius + math.floor(base * 0.055))
        local tx = cx - math.floor(#title * fs * 0.30)
        pcall(gpu.drawText, disp, title, tx, ty, th[1], th[2], th[3], opts.font, fs, "bold")
    end

    -- Помечаем кадр загрузки для тестового эмулятора (реальному DirectGPU безразлично)
    if type(_G) == "table" then _G.AXIS_BOOT_ACTIVE = true end
    pcall(gpu.updateDisplay, disp)
    if type(_G) == "table" then _G.AXIS_BOOT_ACTIVE = nil end
end

local function drawTerm(opts, phase)
    local th = opts.themeRGB or { 255, 80, 0 }
    local tw, thh = 26, 20
    if type(term) == "table" and type(term.getSize) == "function" then
        local ok, w, h = pcall(term.getSize)
        if ok and tonumber(w) and tonumber(h) then tw, thh = tonumber(w), tonumber(h) end
    end
    local orange = (type(colors) == "table" and colors.orange) or 2
    local black = (type(colors) == "table" and colors.black) or 16
    local gray = (type(colors) == "table" and colors.gray) or 8

    if type(term) == "table" then
        if type(term.setPaletteColor) == "function" then
            pcall(term.setPaletteColor, orange, th[1] / 255, th[2] / 255, th[3] / 255)
        end
        pcall(term.setBackgroundColor, black)
        pcall(term.clear)
        local cx = math.floor((tw + 1) / 2)
        local cy = math.floor((thh + 1) / 2)
        local rx = math.max(4, math.floor(tw * 0.30))
        local ry = math.max(2, math.floor(thh * 0.22))

        -- Тусклое кольцо точками
        pcall(term.setTextColor, gray)
        for i = 0, 23 do
            local a = (i / 24) * math.pi * 2
            local x = math.floor(cx + 0.5 + math.cos(a) * rx)
            local y = math.floor(cy + 0.5 + math.sin(a) * ry)
            if x >= 1 and x <= tw and y >= 1 and y <= thh then
                pcall(term.setCursorPos, x, y)
                pcall(term.write, ".")
            end
        end
        -- Вращающаяся яркая дуга
        pcall(term.setTextColor, orange)
        local startA = (tonumber(phase) or 0) * math.pi * 2 - math.pi / 2
        for i = 0, 7 do
            local a = startA + i * (math.pi * 0.62 / 7)
            local x = math.floor(cx + 0.5 + math.cos(a) * rx)
            local y = math.floor(cy + 0.5 + math.sin(a) * ry)
            if x >= 1 and x <= tw and y >= 1 and y <= thh then
                pcall(term.setCursorPos, x, y)
                pcall(term.write, i == 0 and "@" or "o")
            end
        end
        -- Логотип по центру
        local logo = "</>"
        local lx = math.max(1, math.floor((tw - #logo) / 2) + 1)
        local ly = clamp(cy, 2, math.max(2, thh - 2))
        pcall(term.setCursorPos, lx, ly)
        pcall(term.write, logo)
        -- Название
        local title = "AXIS 1"
        if thh >= 8 then
            local tx = math.max(1, math.floor((tw - #title) / 2) + 1)
            pcall(term.setTextColor, orange)
            pcall(term.setCursorPos, tx, math.min(thh, ly + 2))
            pcall(term.write, title)
        end
    end
end

function B.draw(opts)
    opts = opts or {}
    local phase = tonumber(opts.phase) or 0
    if opts.isTermBridge then
        drawTerm(opts, phase)
    else
        drawGpu(opts, phase)
    end
end

return B
