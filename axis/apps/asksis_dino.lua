-- axis/apps/asksis_dino.lua — офлайн-игра Dino Run для Asksis.
-- Физика строго по os.epoch("utc"), без блокирующих задержек; рекорд хранится одним числом.
local D = {}
local S = {
    x = 12, y = 0, vy = 0, speed = 58, gravity = 210, jumpV = -78,
    alive = true, score = 0, best = 0, lastMs = nil, spawnIn = 0.8, obstacles = {},
    started = false,
}

local function clamp(v, a, b) if v < a then return a elseif v > b then return b else return v end end

local function nowMs()
    if type(os) == "table" and type(os.epoch) == "function" then
        local ok, v = pcall(os.epoch, "utc")
        if ok and type(v) == "number" then return v end
    end
    return 0
end

function D.getState() return S end

function D.reset(best)
    if best ~= nil then S.best = tonumber(best) or S.best end
    S.x, S.y, S.vy = 12, 0, 0
    S.speed, S.gravity, S.jumpV = 58, 210, -78
    S.alive, S.score = true, 0
    S.lastMs = nowMs()
    S.spawnIn = 0.9
    S.obstacles = {}
    S.started = true
    S.jumped = false
    return true
end

function D.setBest(best)
    S.best = math.floor(tonumber(best) or 0)
end

function D.jump()
    local t = nowMs()
    if not S.started then D.reset() end
    if not S.alive then
        D.reset()
        return true
    end
    -- разрешаем прыжок только с земли (или чуть раньше касания)
    if S.y >= -0.01 then
        S.vy = S.jumpV
        S.y = -0.5
        S.jumped = true
        S.lastMs = t
        return true
    end
    return false
end

-- Шаг физики/логики. Возвращает true, если нужна перерисовка/сохранение рекорда.
function D.step(now)
    now = tonumber(now) or nowMs()
    if not S.started then
        S.lastMs = now
        return false
    end
    if not S.alive then return false end
    local last = S.lastMs or now
    S.lastMs = now
    local dt = clamp((now - last) / 1000, 0, 0.1)
    if dt <= 0 then return false end
    -- прыжок/гравитация
    if S.y < 0 or S.vy < 0 then
        S.y = S.y + S.vy * dt
        S.vy = S.vy + S.gravity * dt
        if S.y >= 0 then S.y, S.vy = 0, 0 end
    end
    local speed = S.speed + math.min(40, S.score * 0.012)
    S.x = 12
    S.score = S.score + speed * dt * 0.18
    -- препятствия
    S.spawnIn = S.spawnIn - dt
    if S.spawnIn <= 0 then
        local h = 9 + (math.floor(S.score * 7) % 5) * 1.8
        S.obstacles[#S.obstacles + 1] = { x = 102, w = 4.5, h = h }
        S.spawnIn = math.max(0.55, 1.15 - S.score * 0.0012) + ((math.floor(S.score * 3) % 3) * 0.08)
    end
    local dead = false
    for i = #S.obstacles, 1, -1 do
        local o = S.obstacles[i]
        o.x = o.x - speed * dt
        if o.x + o.w < -4 then table.remove(S.obstacles, i)
        elseif o.x < S.x + 7 and o.x + o.w > S.x - 1 then
            local dinoBottom = S.y  -- 0 = на земле; отрицательное = высота прыжка (в условных единицах)
            if dinoBottom > -o.h then dead = true end
        end
    end
    if dead then
        S.alive = false
        if S.score > S.best then S.best = math.floor(S.score) end
        return "dead"
    end
    return true
end

-- ===== GPU отрисовка (через глобальные drawBox/drawLabel startup) =====
function D.renderGpu(th, x, y, w, h)
    if type(drawBox) ~= "function" or type(drawLabel) ~= "function" then return end
    local bg = { 14, 12, 14 }
    local groundY = y + h - math.floor(h * 0.22)
    drawBox(x, y, w, h, 4, bg, true)
    -- земля
    drawBox(x + 2, groundY, w - 4, 1, 0, th.line, true)
    local function ux(px) return x + math.floor(2 + (clamp(px, 0, 100) / 100) * (w - 4)) end
    local function uh(hy) return math.max(1, math.floor((hy / 30) * (groundY - y - 6))) end
    -- динозаврик
    local dx, dy = ux(S.x), groundY - math.floor(-S.y * 0.5)
    local unit = math.max(2, math.floor(h * 0.045))
    local col = S.alive and th.accent or th.muted
    drawBox(dx, dy - unit * 5, unit * 4, unit * 3, 1, col, true)       -- тело
    drawBox(dx + unit * 3, dy - unit * 6, unit * 2, unit * 2, 1, col, true) -- голова
    drawBox(dx, dy - unit * 2, unit, unit * 2, 0, col, true)           -- ноги
    drawBox(dx + unit * 3, dy - unit * 2, unit, unit * 2, 0, col, true)
    drawBox(dx - unit, dy - unit * 4, unit, unit, 0, col, true)        -- хвост
    -- препятствия (кактусы)
    for _, o in ipairs(S.obstacles) do
        local ox = ux(o.x)
        local oh = uh(o.h)
        drawBox(ox, groundY - oh, math.max(2, math.floor(w / 55)), oh, 1, { 120, 180, 90 }, true)
        drawBox(ox - 2, groundY - math.floor(oh * 0.6), 2, math.max(1, math.floor(oh * 0.25)), 0, { 120, 180, 90 }, true)
    end
    local scoreTxt = "SCORE " .. string.format("%04d", math.floor(S.score)) .. "   BEST " .. string.format("%04d", math.floor(S.best or 0))
    drawLabel(scoreTxt, x + 6, y + 4, th.fg, 8, "bold")
    if not S.alive then
        drawLabel("GAME OVER — Space / клик = заново", x + 6, y + math.floor(h / 2) - 6, th.accent, 9, "bold")
    elseif S.y < -0.01 then
        drawLabel("JUMP!", x + w - 44, y + 4, th.accent, 7, "bold")
    end
end

-- ===== Term/Pocket отрисовка =====
function D.renderTerm(put, clip, x, y, w, h, C, zone)
    if w < 8 or h < 3 then return end
    local ground = y + h - 1
    local function colOf(px) return x + 1 + math.floor((clamp(px, 0, 100) / 100) * (w - 2)) end
    -- очистка области
    for row = y, y + h - 1 do put(x, row, string.rep(" ", w), C.fg, C.bg) end
    -- земля
    put(x, ground, string.rep("-", w), C.line, C.bg)
    local dx = colOf(S.x)
    local jumpRows = math.floor(clamp(-S.y * 0.12, 0, h - 3))
    local dy = ground - 1 - jumpRows
    put(clamp(dx, x, x + w - 1), dy, S.alive and "D" or "x", S.alive and C.accent or C.err, C.bg)
    for _, o in ipairs(S.obstacles) do
        local ox = colOf(o.x)
        if ox >= x and ox < x + w then
            local oh = clamp(math.floor(o.h * 0.35) + 1, 1, h - 2)
            for r = 1, oh do
                if ground - r >= y then put(ox, ground - r, "#", C.ok, C.bg) end
            end
        end
    end
    local info = "SCORE " .. math.floor(S.score) .. "  BEST " .. math.floor(S.best or 0)
    if not S.alive then info = "GAME OVER — Space/клик" else info = info .. "  SPACE=JUMP" end
    put(x, y, clip(info, w), S.alive and C.fg or C.accent, C.bg)
    if type(zone) == "function" then
        zone(x, y, w, h, function() D.jump() end)
    end
end

return D
