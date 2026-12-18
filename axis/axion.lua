-- axis/axion.lua — Axion: оригинальная игра с падающими блоками для Axis OS.
-- Три режима отрисовки: GPU (gpuBackend), termBackend и Pocket (полноэкранный term).
-- Время и падение — строго по os.epoch("utc") и таймерам os.startTimer; без блокирующих пауз.
-- Рекорд и цветовой режим: /axis/data/axion.cfg (<= 200 байт, атомарная запись через .tmp).

local A = {}
local W, H = 10, 18
local CFG_PATH = "axis/data/axion.cfg"
local CFG_TMP = CFG_PATH .. ".tmp"
local MODES = { "accent", "white", "palette" }
local MODE_LABEL = { accent = "Accent", white = "White", palette = "Palette" }
local QUICK_TERM = { "1", "a", "5", "b", "e" }
local QUICK_RGB = { { 255, 80, 0 }, { 188, 156, 255 }, { 101, 225, 186 }, { 96, 165, 250 }, { 251, 113, 133 } }
local LINE_SCORE = { 100, 300, 500, 800 }
local CHAR_ACTION = { a = "left", d = "right", w = "rotate", s = "down", p = "pause", c = "cycle_mode", r = "restart" }

A.W, A.H, A.MODES = W, H, MODES

local function clamp(v, a, b) if v < a then return a elseif v > b then return b end return v end

local function nowEpoch()
    if type(os) == "table" and type(os.epoch) == "function" then
        local ok, v = pcall(os.epoch, "utc")
        if ok and type(v) == "number" then return v end
    end
    return 0
end

-- ===================== Фигуры (7 тетромино, 4 поворота) =====================
local BASE = {
    { n = 4, cells = { { 0, 0 }, { 1, 0 }, { 2, 0 }, { 3, 0 } } }, -- 1: I
    { n = 2, cells = { { 0, 0 }, { 1, 0 }, { 0, 1 }, { 1, 1 } } }, -- 2: O
    { n = 3, cells = { { 1, 0 }, { 0, 1 }, { 1, 1 }, { 2, 1 } } }, -- 3: T
    { n = 3, cells = { { 1, 0 }, { 2, 0 }, { 0, 1 }, { 1, 1 } } }, -- 4: S
    { n = 3, cells = { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 2, 1 } } }, -- 5: Z
    { n = 3, cells = { { 0, 0 }, { 0, 1 }, { 1, 1 }, { 2, 1 } } }, -- 6: J
    { n = 3, cells = { { 2, 0 }, { 0, 1 }, { 1, 1 }, { 2, 1 } } }, -- 7: L
}

local function normalizeCells(cells)
    local minx, miny = 99, 99
    for _, c in ipairs(cells) do
        if c[1] < minx then minx = c[1] end
        if c[2] < miny then miny = c[2] end
    end
    local out = {}
    for i, c in ipairs(cells) do out[i] = { c[1] - minx, c[2] - miny } end
    return out
end

local function rotateRaw(cells, n)
    local out = {}
    for i, c in ipairs(cells) do out[i] = { n - 1 - c[2], c[1] } end
    return normalizeCells(out)
end

local PIECES = {}
for id = 1, #BASE do
    local def = BASE[id]
    local rots = {}
    local cur = normalizeCells(def.cells)
    for r = 1, 4 do
        local copy = {}
        for i, c in ipairs(cur) do copy[i] = { c[1], c[2] } end
        rots[r] = copy
        cur = rotateRaw(cur, def.n)
    end
    PIECES[id] = { n = def.n, rots = rots }
end

local function cellsBounds(cells)
    local minx, maxx, miny, maxy = 99, -99, 99, -99
    for _, c in ipairs(cells) do
        if c[1] < minx then minx = c[1] end
        if c[1] > maxx then maxx = c[1] end
        if c[2] < miny then miny = c[2] end
        if c[2] > maxy then maxy = c[2] end
    end
    return minx, maxx, miny, maxy
end

-- ===================== Состояние =====================
local S = {
    active = false, status = "playing", paused = false,
    board = {}, piece = nil, nextId = 1,
    score = 0, lines = 0, level = 1, best = 0, mode = "accent",
    dropAccumMs = 0, dropIntervalMs = 800, lastMs = nil,
    timerId = nil, cfgLoaded = false, lastSaved = nil,
    lastKeyAt = -1e9, lastKeyCh = nil,
}

local function makeEmptyBoard()
    local b = {}
    for y = 1, H do
        local row = {}
        for x = 1, W do row[x] = 0 end
        b[y] = row
    end
    return b
end

local function randomPiece() return math.random(1, #BASE) end

local function collides(piece, nx, ny, rot)
    if not piece then return true end
    local cells = PIECES[piece.id].rots[rot or piece.rot]
    for _, c in ipairs(cells) do
        local bx, by = nx + c[1], ny + c[2]
        if bx < 1 or bx > W or by < 1 or by > H then return true end
        if S.board[by] and S.board[by][bx] ~= 0 then return true end
    end
    return false
end

local function makePiece(id)
    id = id or randomPiece()
    local rot1 = PIECES[id].rots[1]
    local minx, maxx = cellsBounds(rot1)
    local w = maxx - minx + 1
    local x = math.floor((W - w) / 2) + 1 - minx
    return { id = id, rot = 1, x = x, y = 1, cells = rot1 }
end

local function saveCfg(force)
    local data = string.format("v=1\nbest=%d\nmode=%s\n", math.floor(tonumber(S.best) or 0), tostring(S.mode))
    if #data > 200 then data = string.format("best=%d\nmode=%s\n", math.floor(tonumber(S.best) or 0), tostring(S.mode)) end
    if not force and S.lastSaved == data then return true end
    local okAll = pcall(function()
        if type(fs) ~= "table" or type(fs.open) ~= "function" then error("fs unavailable") end
        local free = nil
        if type(fs.getFreeSpace) == "function" then
            local okF, v = pcall(fs.getFreeSpace, "/")
            if okF and type(v) == "number" then free = v end
        end
        if free ~= nil and free < #data + 16 then error("no space") end
        local function exists(p)
            if type(fs.exists) ~= "function" then return false end
            local ok, e = pcall(fs.exists, p)
            return ok and e == true
        end
        if type(fs.makeDir) == "function" then
            local cur = ""
            for seg in CFG_PATH:gmatch("([^/]+)") do
                local isFile = seg:match("%.[%w]+$") ~= nil
                if not isFile then
                    cur = (cur == "") and seg or (cur .. "/" .. seg)
                    if not exists(cur) then pcall(fs.makeDir, cur) end
                end
            end
        end
        local f = fs.open(CFG_TMP, "w")
        if not f then error("cannot open tmp") end
        local okW, wrote = pcall(function() return f.write(data) end)
        pcall(function() f.close() end)
        if not okW or wrote == false then error("write failed") end
        if type(fs.delete) == "function" then pcall(fs.delete, CFG_PATH) end
        if type(fs.move) ~= "function" then error("move unavailable") end
        local okM, resM = pcall(fs.move, CFG_TMP, CFG_PATH)
        if not okM or resM == false then error("move failed") end
    end)
    if not okAll then
        pcall(function()
            if type(fs) == "table" and type(fs.delete) == "function" then fs.delete(CFG_TMP) end
        end)
        return false
    end
    S.lastSaved = data
    return true
end
A.saveConfig = saveCfg

local function loadCfg()
    local best, mode = 0, "accent"
    pcall(function()
        if type(fs) ~= "table" or type(fs.open) ~= "function" then return end
        if type(fs.exists) == "function" then
            local okE, ex = pcall(fs.exists, CFG_PATH)
            if not okE or not ex then return end
        end
        local f = fs.open(CFG_PATH, "r")
        if not f then return end
        local okR, raw = pcall(function() return f.readAll() end)
        pcall(function() f.close() end)
        if not okR or type(raw) ~= "string" then return end
        for line in raw:gmatch("[^\r\n]+") do
            local k, v = line:match("^([%w_]+)[ \t]*=[ \t]*(.-)[ \t]*$")
            if k == "best" then
                local n = tonumber(v)
                if n and n == n and n >= 0 then best = math.min(999999999, math.floor(n)) end
            elseif k == "mode" then
                local ml = tostring(v or ""):lower()
                if ml == "accent" or ml == "white" or ml == "palette" then mode = ml end
            end
        end
    end)
    S.best, S.mode = best, mode
    S.cfgLoaded = true
    S.lastSaved = string.format("v=1\nbest=%d\nmode=%s\n", best, mode)
    return best, mode
end
A.loadConfig = loadCfg

-- ===================== Игровая логика =====================
local function updateLevel()
    S.level = 1 + math.floor((tonumber(S.lines) or 0) / 10)
    S.dropIntervalMs = math.max(70, math.floor(800 * (0.82 ^ (S.level - 1)) + 0.5))
end

local function updateBest()
    if S.score > S.best then
        S.best = math.floor(S.score)
        saveCfg()
        return true
    end
    return false
end

local function disarmTimer()
    if S.timerId ~= nil and type(os) == "table" and type(os.cancelTimer) == "function" then
        pcall(os.cancelTimer, S.timerId)
    end
    S.timerId = nil
end

local function armTimer()
    if S.timerId ~= nil then return end
    if not S.active or S.status ~= "playing" or S.paused then return end
    if type(os) == "table" and type(os.startTimer) == "function" then
        local ok, id = pcall(os.startTimer, 0.05)
        if ok and id ~= nil then S.timerId = id end
    end
end

local gameOver, newGame

local function lockPiece()
    local p = S.piece
    if not p then return end
    local cells = PIECES[p.id].rots[p.rot]
    for _, c in ipairs(cells) do
        local bx, by = p.x + c[1], p.y + c[2]
        if by >= 1 and by <= H and bx >= 1 and bx <= W then S.board[by][bx] = p.id end
    end
    S.piece = nil
    -- Очистка заполненных строк
    local kept, cleared = {}, 0
    for y = 1, H do
        local full = true
        for x = 1, W do
            if S.board[y][x] == 0 then full = false; break end
        end
        if full then cleared = cleared + 1 else kept[#kept + 1] = S.board[y] end
    end
    if cleared > 0 then
        local nb = {}
        for i = 1, cleared do
            local row = {}
            for x = 1, W do row[x] = 0 end
            nb[#nb + 1] = row
        end
        for _, row in ipairs(kept) do nb[#nb + 1] = row end
        S.board = nb
        S.lines = S.lines + cleared
        updateLevel()
        local base = LINE_SCORE[cleared] or (cleared * 100)
        S.score = S.score + base * S.level
        updateBest()
    end
    S.piece = makePiece(S.nextId)
    S.nextId = randomPiece()
    S.dropAccumMs = 0
    if collides(S.piece, S.piece.x, S.piece.y, S.piece.rot) then
        gameOver()
    end
end

local function tryMove(dx, dy)
    local p = S.piece
    if not p then return false end
    if collides(p, p.x + dx, p.y + dy, p.rot) then return false end
    p.x = p.x + dx
    p.y = p.y + dy
    p.cells = PIECES[p.id].rots[p.rot]
    return true
end

local function tryRotate(dir)
    local p = S.piece
    if not p then return false end
    local nr = ((p.rot - 1 + (dir or 1)) % 4) + 1
    local kicks = { { 0, 0 }, { -1, 0 }, { 1, 0 }, { -2, 0 }, { 2, 0 }, { 0, -1 }, { 0, 1 } }
    for _, k in ipairs(kicks) do
        local nx, ny = p.x + k[1], p.y + k[2]
        if not collides(p, nx, ny, nr) then
            p.rot, p.x, p.y = nr, nx, ny
            p.cells = PIECES[p.id].rots[nr]
            return true
        end
    end
    return false
end

local function softDrop()
    if tryMove(0, 1) then
        S.score = S.score + 1
        updateBest()
        return true
    end
    lockPiece()
    return false
end

local function hardDrop()
    local p = S.piece
    if not p then return false end
    local steps = 0
    while not collides(p, p.x, p.y + 1, p.rot) do
        p.y = p.y + 1
        steps = steps + 1
    end
    if steps > 0 then
        S.score = S.score + steps * 2
        updateBest()
    end
    lockPiece()
    return true
end

local function gravityStep()
    if not tryMove(0, 1) then lockPiece() end
end

gameOver = function()
    S.status = "gameover"
    S.paused = false
    disarmTimer()
    updateBest()
    saveCfg()
end

newGame = function()
    if not S.cfgLoaded then loadCfg() end
    S.board = makeEmptyBoard()
    S.score, S.lines, S.level = 0, 0, 1
    S.dropIntervalMs, S.dropAccumMs = 800, 0
    S.status, S.paused = "playing", false
    S.active = true
    S.nextId = randomPiece()
    S.piece = makePiece(S.nextId)
    S.nextId = randomPiece()
    S.lastMs = nowEpoch()
    S.pendingKeyChar, S.pendingKeyAt = nil, -1e9
    disarmTimer()
    if collides(S.piece, S.piece.x, S.piece.y, S.piece.rot) then gameOver() else armTimer() end
    return true
end
A.newGame = newGame

function A.getState() return S end
function A.cellAt(x, y)
    if x < 1 or x > W or y < 1 or y > H then return 0 end
    local p = S.piece
    if p then
        local cells = PIECES[p.id].rots[p.rot]
        for _, c in ipairs(cells) do
            if p.x + c[1] == x and p.y + c[2] == y then return p.id end
        end
    end
    return (S.board[y] and S.board[y][x]) or 0
end

function A.tick(now)
    if not S.active then return false end
    now = tonumber(now) or nowEpoch()
    if S.lastMs == nil then S.lastMs = now end
    if S.status ~= "playing" or S.paused then
        S.lastMs = now
        return false
    end
    local dt = now - S.lastMs
    if dt <= 0 then S.lastMs = now; return false end
    if dt > 600 then dt = 600 end
    S.lastMs = now
    S.dropAccumMs = (S.dropAccumMs or 0) + dt
    local changed = false
    local guard = 0
    while S.dropAccumMs >= S.dropIntervalMs and guard < 30 do
        S.dropAccumMs = S.dropAccumMs - S.dropIntervalMs
        guard = guard + 1
        gravityStep()
        changed = true
        if S.status ~= "playing" then break end
    end
    return changed
end

function A.onTimer(id)
    if S.timerId ~= nil and id == S.timerId then
        S.timerId = nil
        A.tick(nowEpoch())
        armTimer()
        return true
    end
    return false
end

function A.setMode(mode)
    mode = tostring(mode or ""):lower()
    if mode ~= "accent" and mode ~= "white" and mode ~= "palette" then return false end
    if S.mode ~= mode then
        S.mode = mode
        saveCfg()
    end
    return true
end

function A.cycleMode()
    local idx = 1
    for i, m in ipairs(MODES) do if m == S.mode then idx = i break end end
    return A.setMode(MODES[(idx % #MODES) + 1])
end

local function actionPause()
    if S.status ~= "playing" then return false end
    S.paused = not S.paused
    S.lastMs = nowEpoch()
    if S.paused then
        disarmTimer()
        saveCfg()
    else
        armTimer()
    end
    return true
end

function A.action(act, isRepeat)
    act = tostring(act or "")
    if act == "left" then
        if S.status == "playing" and not S.paused then tryMove(-1, 0) end
        return true
    elseif act == "right" then
        if S.status == "playing" and not S.paused then tryMove(1, 0) end
        return true
    elseif act == "rotate" then
        if S.status == "playing" and not S.paused and not isRepeat then tryRotate(1) end
        return true
    elseif act == "down" then
        if S.status == "playing" and not S.paused then softDrop() end
        return true
    elseif act == "drop" then
        if S.status == "gameover" then newGame()
        elseif S.status == "playing" and not S.paused then hardDrop() end
        return true
    elseif act == "pause" then
        return actionPause()
    elseif act == "restart" then
        return newGame()
    elseif act == "cycle_mode" then
        return A.cycleMode()
    elseif act == "exit" then
        if type(closeApp) == "function" then pcall(closeApp, "axion") else A.onClose() end
        return true
    end
    return false
end

local function actionForKey(k)
    if type(keys) ~= "table" then return nil end
    if k == keys.a or k == keys.left then return "left" end
    if k == keys.d or k == keys.right then return "right" end
    if k == keys.w or k == keys.up then return "rotate" end
    if k == keys.s or k == keys.down then return "down" end
    if k == keys.space then return "drop" end
    if keys.p and k == keys.p then return "pause" end
    if keys.c and k == keys.c then return "cycle_mode" end
    if keys.r and k == keys.r then return "restart" end
    return nil
end

local ACTION_CHAR = { left = "a", right = "d", rotate = "w", down = "s", drop = " ", pause = "p", cycle_mode = "c", restart = "r" }

function A.key(k, held)
    if k == nil then return false end
    if type(state) == "table" and state.mods and (state.mods.ctrl or state.mods.alt) then return false end
    local act = actionForKey(k)
    if not act then return false end
    if held then
        if act == "left" or act == "right" or act == "down" then A.action(act, true) end
        return true
    end
    S.pendingKeyChar = ACTION_CHAR[act]
    S.pendingKeyAt = nowEpoch()
    A.action(act, false)
    return true
end

function A.keyUp(k)
    return false
end

function A.typeText(ch)
    if not S.active then return false end
    ch = tostring(ch or "")
    if ch == "" then return true end
    if type(state) == "table" and state.mods and (state.mods.ctrl or state.mods.alt) then return false end
    local lc = ch:lower()
    local act = (lc == " ") and "drop" or CHAR_ACTION[lc]
    if act then
        local now = nowEpoch()
        local keyCh = (act == "drop") and " " or lc
        if S.pendingKeyChar == keyCh and (now - (S.pendingKeyAt or -1e9)) < 250 then
            S.pendingKeyChar = nil
            return true
        end
        A.action(act, false)
    end
    return true
end

function A.isApp(id) return id == "axion" end

function A.onOpen()
    loadCfg()
    S.active = true
    newGame()
end

function A.onClose()
    disarmTimer()
    S.active = false
    S.paused = false
    saveCfg()
end

-- ===================== Цвета =====================
local function getThemeSafe()
    if type(getTheme) == "function" then
        local ok, th = pcall(getTheme)
        if ok and type(th) == "table" then return th end
    end
    return {
        bg = { 11, 10, 12 }, panel = { 25, 20, 22 }, card = { 33, 25, 26 },
        line = { 67, 50, 46 }, muted = { 180, 166, 162 }, fg = { 246, 241, 238 }, accent = { 255, 80, 0 },
    }
end

local function quickRgb(i)
    i = ((i - 1) % 5) + 1
    local acc = (type(accents) == "table" and accents[i]) or (type(Design) == "table" and Design.accents and Design.accents[i]) or nil
    if acc then
        local light = type(state) == "table" and state.light == true
        return (light and acc.light) or acc.dark or QUICK_RGB[i]
    end
    return QUICK_RGB[i]
end

local function pieceRgb(id, th)
    if S.mode == "white" then return { 255, 255, 255 } end
    if S.mode == "palette" then return quickRgb(((id - 1) % 5) + 1) end
    return (th and th.accent) or { 255, 80, 0 }
end

local function pieceTermBg(id)
    if S.mode == "white" then return "0" end
    if S.mode == "palette" then return QUICK_TERM[((id - 1) % 5) + 1] end
    return "1"
end

local function uiRgb(th)
    if S.mode == "white" then return { 255, 255, 255 } end
    return (th and th.accent) or { 255, 80, 0 }
end

local function uiTermFg()
    if S.mode == "white" then return "0" end
    return "1"
end

-- ===================== GPU-рендер =====================
local function SX(v)
    if type(sp) == "function" then return sp(v) end
    return math.max(1, math.floor((tonumber(v) or 0) * 0.8))
end
local function gbox(...) if type(drawBox) == "function" then drawBox(...) end end
local function glabel(...) if type(drawLabel) == "function" then drawLabel(...) end end
local function gcenter(...) if type(drawCenteredLabel) == "function" then drawCenteredLabel(...) end end
local function gzone(...) if type(addZone) == "function" then addZone(...) end end
local function gclip(txt, maxW, sz, style)
    if type(clipTextToWidth) == "function" then return clipTextToWidth(tostring(txt or ""), maxW, sz, style) end
    return tostring(txt or "")
end
local function gmix(a, b, t)
    if type(mixColor) == "function" then return mixColor(a, b, t) end
    t = clamp(tonumber(t) or 0, 0, 1)
    return {
        math.floor((a[1] or 0) + ((b[1] or 0) - (a[1] or 0)) * t),
        math.floor((a[2] or 0) + ((b[2] or 0) - (a[2] or 0)) * t),
        math.floor((a[3] or 0) + ((b[3] or 0) - (a[3] or 0)) * t),
    }
end

local function gpuButton(label, x, y, w, h, th, fn, active, sz)
    if w <= 1 or h <= 1 then return end
    sz = sz or 8
    local ac = uiRgb(th)
    local bg = active and ac or th.card
    local fg = active and th.bg or th.fg
    local border = active and ac or th.line
    gbox(x, y, w, h, SX(4), bg, true)
    gbox(x, y, w, h, SX(4), border, false)
    local fs = (type(calcFontSize) == "function" and calcFontSize(sz)) or sz
    gcenter(gclip(label, math.max(2, w - SX(6)), sz, "bold"), x + w / 2, y + math.floor((h - fs) / 2), fg, sz, "bold")
    if fn then gzone(x, y, w, h, fn) end
end

local function drawGpuBlock(bx, by, cell, col, th)
    local lead = math.max(0, math.floor(cell * 0.06))
    local s = math.max(1, cell - lead * 2)
    local rad = math.max(1, math.floor(cell * 0.14))
    gbox(bx + lead, by + lead, s, s, rad, col, true)
    local white = (col[1] or 0) >= 235 and (col[2] or 0) >= 235 and (col[3] or 0) >= 235
    local border = white and th.muted or gmix(col, th.bg, 0.42)
    gbox(bx + lead, by + lead, s, s, rad, border, false)
end

function A.render(th, cx, cy, cw, ch)
    th = th or getThemeSafe()
    if cw < 60 or ch < 60 then return end
    local ac = uiRgb(th)
    local footH = SX(24)
    local top = cy + SX(4)
    local availH = math.max(20, ch - SX(10) - footH)
    local cell = math.floor(math.min((cw * 0.48) / W, availH / H))
    if cell < 3 then
        glabel("Screen too small", cx + SX(6), cy + SX(6), th.muted, 8)
        return
    end
    cell = math.min(cell, 18)
    local boardW, boardH = cell * W, cell * H
    local boardX = cx + SX(8)
    local boardY = top + math.max(0, math.floor((availH - boardH) / 2))
    -- фон окна
    gbox(cx, cy, cw, ch, SX(6), th.bg, true)

    -- стакан: стены и дно
    local wallW = math.max(2, SX(3))
    local wellPad = math.max(2, SX(3))
    gbox(boardX - wellPad, boardY - wellPad, boardW + wellPad * 2, boardH + wellPad * 2, SX(4), th.panel, true)
    gbox(boardX - wellPad - wallW, boardY - wellPad, wallW, boardH + wellPad * 2, 0, ac, true)
    gbox(boardX + boardW + wellPad, boardY - wellPad, wallW, boardH + wellPad * 2, 0, ac, true)
    gbox(boardX - wellPad - wallW, boardY + boardH + wellPad, boardW + wellPad * 2 + wallW * 2, wallW, 0, ac, true)
    -- клетчатая сетка (очень мягкая)
    local gridCol = gmix(th.panel, th.bg, 0.45)
    for x = 1, W - 1 do
        gbox(boardX + x * cell, boardY, 1, boardH, 0, gridCol, true)
    end
    for y = 1, H - 1 do
        gbox(boardX, boardY + y * cell, boardW, 1, 0, gridCol, true)
    end
    -- заполненные клетки (стакан + активная фигура)
    for y = 1, H do
        for x = 1, W do
            local id = A.cellAt(x, y)
            if id ~= 0 then
                drawGpuBlock(boardX + (x - 1) * cell, boardY + (y - 1) * cell, cell, pieceRgb(id, th), th)
            end
        end
    end

    -- правая панель
    local px = boardX + boardW + SX(18)
    local panelW = cx + cw - px - SX(6)
    if panelW < SX(70) then return end
    local y = cy + SX(4)
    local acCol = ac
    glabel("AXION", px, y, acCol, 12, "bold")
    y = y + SX(20)
    local function stat(label, val, hot)
        glabel(label, px, y, th.muted, 8)
        glabel(tostring(val), px + math.min(SX(52), panelW - SX(28)), y, hot and acCol or th.fg, 9, "bold")
        y = y + SX(14)
    end
    stat("Score", math.floor(S.score or 0), true)
    stat("Lines", math.floor(S.lines or 0), false)
    stat("Level", math.floor(S.level or 1), false)
    stat("Best", math.floor(S.best or 0), true)
    y = y + SX(4)
    -- Next
    local nextSize = SX(58)
    glabel("Next", px, y, th.muted, 8)
    gbox(px, y + SX(12), nextSize, nextSize, SX(5), th.panel, true)
    gbox(px, y + SX(12), nextSize, nextSize, SX(5), th.line, false)
    if S.nextId then
        local cells = PIECES[S.nextId].rots[1]
        local minx, maxx, miny, maxy = cellsBounds(cells)
        local pw, ph = maxx - minx + 1, maxy - miny + 1
        local mini = math.max(2, math.min(math.floor((nextSize - SX(12)) / 4), math.floor((nextSize - SX(12)) / 4)))
        if mini < 2 then mini = 2 end
        local ox = px + math.floor((nextSize - pw * mini) / 2)
        local oy = y + SX(12) + math.floor((nextSize - ph * mini) / 2)
        for _, c in ipairs(cells) do
            drawGpuBlock(ox + (c[1] - minx) * mini, oy + (c[2] - miny) * mini, mini, pieceRgb(S.nextId, th), th)
        end
    end
    y = y + SX(12) + nextSize + SX(8)
    -- Color modes
    local btnH = SX(20)
    glabel("Color: " .. (MODE_LABEL[S.mode] or "Accent"), px, y, th.muted, 8)
    y = y + SX(13)
    local segGap = SX(4)
    local segW = math.floor((panelW - segGap * 2) / 3)
    local modes = { "accent", "white", "palette" }
    for i, m in ipairs(modes) do
        local bx = px + (i - 1) * (segW + segGap)
        gpuButton(MODE_LABEL[m], bx, y, segW, btnH, th, function() A.setMode(m) end, S.mode == m, 7)
    end
    y = y + btnH + SX(10)
    -- Pause / Restart / Exit
    local bw3 = math.floor((panelW - segGap * 2) / 3)
    gpuButton(S.paused and "Resume" or "Pause", px, y, bw3, btnH, th, function() A.action("pause") end, S.paused, 8)
    gpuButton("Restart", px + bw3 + segGap, y, bw3, btnH, th, function() A.action("restart") end, false, 8)
    gpuButton("Exit", px + (bw3 + segGap) * 2, y, bw3, btnH, th, function() A.action("exit") end, false, 8)
    y = y + btnH + SX(10)
    glabel("A/D move  W rotate  S down", px, y, th.muted, 7)
    glabel("Space drop  P pause  C color", px, y + SX(10), th.muted, 7)

    -- нижние кнопки управления для мыши/монитора
    local footerY = cy + ch - footH
    local controls = {
        { "<", "left", SX(32) },
        { "ROT", "rotate", SX(44) },
        { ">", "right", SX(32) },
        { "v", "down", SX(32) },
        { "DROP", "drop", SX(54) },
    }
    local totalW = 0
    for _, it in ipairs(controls) do totalW = totalW + it[3] end
    totalW = totalW + SX(5) * (#controls - 1)
    local fx = math.max(cx + SX(6), cx + math.floor((cw - totalW) / 2))
    for _, it in ipairs(controls) do
        gpuButton(it[1], fx, footerY, it[3], math.min(footH - SX(4), SX(20)), th, function() A.action(it[2]) end, false, 8)
        fx = fx + it[3] + SX(5)
    end

    -- оверлей паузы / конца игры поверх стакана
    if S.paused or S.status == "gameover" then
        local ow = math.min(boardW + SX(20), SX(170))
        local oh = SX(54)
        local ox = boardX + math.floor((boardW - ow) / 2)
        local oy = boardY + math.floor((boardH - oh) / 2)
        gbox(ox, oy, ow, oh, SX(6), th.card, true)
        gbox(ox, oy, ow, oh, SX(6), acCol, false)
        local title = S.status == "gameover" and "GAME OVER" or "PAUSED"
        gcenter(title, ox + ow / 2, oy + SX(10), acCol, 11, "bold")
        local sub = S.status == "gameover" and "Space / Restart" or "P / Pause resume"
        gcenter(sub, ox + ow / 2, oy + SX(30), th.muted, 8)
        local bW = math.min(SX(64), ow - SX(16))
        gpuButton(S.status == "gameover" and "Restart" or "Resume", ox + math.floor((ow - bW) / 2), oy + SX(39), bW, SX(18), th,
            function() if S.status == "gameover" then A.newGame() else A.action("pause") end end, true, 8)
    end
end

-- ===================== Term/Pocket-рендер (0 вызовов gpu.*) =====================
local function termColorAvailable()
    if type(term) == "table" and type(term.isColor) == "function" then
        local ok, c = pcall(term.isColor)
        if ok then return c ~= false end
    end
    return true
end

local function drawTermPreview(put, C, px, topRow, cellW, id)
    if not id then return end
    local cells = PIECES[id].rots[1]
    local minx, maxx, miny, maxy = cellsBounds(cells)
    local colorBg = pieceTermBg(id)
    local hasColor = termColorAvailable()
    for _, c in ipairs(cells) do
        local x = px + (c[1] - minx) * cellW
        local y = topRow + (c[2] - miny)
        if hasColor then
            put(x, y, string.rep(" ", cellW), C.fg, colorBg)
        else
            put(x, y, cellW >= 2 and "[]" or "#", colorBg, C.bg)
        end
    end
end

function A.renderTerm(tw, th, put, zone, clip, C)
    if type(put) ~= "function" or type(C) ~= "table" then return end
    local compact = tw < 40
    local cellW = compact and 1 or 2
    local bx = compact and 1 or 2
    local boardW = compact and 12 or 23
    local floorRow = math.min(th, H + 1)
    local accentFg = uiTermFg()
    local hasColor = termColorAvailable()

    -- очистка фона кадра (терминал сбрасывается снаружи, но для прямых вызовов полезно)
    for y = 1, th do put(1, y, string.rep(" ", tw), C.fg, C.bg) end

    -- Стакан: 18 строк, ширина 10 клеток
    for r = 1, H do
        local y = r
        if y <= th then
            put(bx, y, "|", accentFg, C.bg)
            for x = 1, W do
                local cx = bx + 1 + (x - 1) * cellW
                local id = A.cellAt(x, r)
                if id ~= 0 then
                    if hasColor then
                        put(cx, y, string.rep(" ", cellW), C.fg, pieceTermBg(id))
                    else
                        put(cx, y, cellW >= 2 and "[]" or "#", pieceTermBg(id), C.bg)
                    end
                else
                    put(cx, y, string.rep(" ", cellW), C.fg, C.panel)
                end
            end
            if not compact then put(bx + 1 + W * cellW, y, " ", C.fg, C.bg) end
            put(bx + boardW - 1, y, "|", accentFg, C.bg)
        end
    end
    -- дно (ровно под ширину стакана)
    if floorRow <= th then
        put(bx, floorRow, string.rep("-", boardW), accentFg, C.bg)
    end

    local px = compact and 14 or (bx + boardW + 1)
    local pw = tw - px + 1
    if pw < 6 then return end
    local function pp(row, text, fg, bg)
        if row < 1 or row > th then return end
        local s = tostring(text or "")
        if type(clip) == "function" then s = clip(s, pw) else s = s:sub(1, pw) end
        put(px, row, s, fg or C.fg, bg or C.bg)
    end
    local function btn(row, colOff, label, fn, active)
        local tok = "[" .. label .. "]"
        local x = px + (colOff or 0)
        if x + #tok - 1 > px + pw - 1 then tok = tok:sub(1, math.max(0, px + pw - x)) end
        if #tok == 0 then return 0 end
        local fg = active and C.bg or C.fg
        local bg = active and accentFg or C.card
        put(x, row, tok, fg, bg)
        if type(zone) == "function" and fn then zone(x, row, #tok, 1, fn) end
        return #tok
    end

    pp(1, "AXION", accentFg, C.bg)
    pp(2, "Score: " .. math.floor(S.score or 0), C.fg, C.bg)
    pp(3, "Lines: " .. math.floor(S.lines or 0), C.fg, C.bg)
    pp(4, "Level: " .. math.floor(S.level or 1), C.fg, C.bg)
    pp(5, "Best: " .. math.floor(S.best or 0), C.fg, C.bg)
    if compact then
        pp(6, "Next:", C.muted, C.bg)
        drawTermPreview(put, C, px, 7, 1, S.nextId)
        pp(11, "Color:", C.muted, C.bg)
        btn(12, 0, "Accent", function() A.setMode("accent") end, S.mode == "accent")
        btn(13, 0, "White", function() A.setMode("white") end, S.mode == "white")
        btn(14, 0, "Palette", function() A.setMode("palette") end, S.mode == "palette")
        btn(15, 0, S.paused and "Resume" or "Pause", function() A.action("pause") end, S.paused)
        btn(16, 0, "Restart", function() A.action("restart") end, false)
        btn(17, 0, "Exit", function() A.action("exit") end, false)
        if S.status == "gameover" then pp(18, "GAME OVER", accentFg, C.bg)
        elseif S.paused then pp(18, "PAUSED", accentFg, C.bg)
        else pp(18, "P pause", C.muted, C.bg) end
        pp(19, "C:color", C.muted, C.bg)
        if th >= 20 then
            local x = 1
            local items = { { "<", "left" }, { "ROT", "rotate" }, { ">", "right" }, { "v", "down" }, { "DROP", "drop" } }
            for i, it in ipairs(items) do
                local tok = "[" .. it[1] .. "]"
                if x + #tok - 1 <= tw then
                    put(x, 20, tok, C.accent, C.card)
                    if type(zone) == "function" then zone(x, 20, #tok, 1, function() A.action(it[2]) end) end
                end
                x = x + #tok + ((i % 2 == 0) and 0 or 0)
                if i < #items and x <= tw then x = x + 1 end
            end
        end
    else
        pp(6, "", C.muted, C.bg)
        pp(7, "Next:", C.muted, C.bg)
        drawTermPreview(put, C, px, 8, 2, S.nextId)
        pp(12, "Color:", C.muted, C.bg)
        local x = px
        local function colorBtn(label, mode, active)
            local tok = "[" .. label .. "]"
            if x + #tok - 1 <= px + pw - 1 then
                put(x, 13, tok, active and C.bg or C.fg, active and accentFg or C.card)
                if type(zone) == "function" then zone(x, 13, #tok, 1, function() A.setMode(mode) end) end
                x = x + #tok + 1
            end
        end
        colorBtn("Accent", "accent", S.mode == "accent")
        colorBtn("White", "white", S.mode == "white")
        colorBtn("Palette", "palette", S.mode == "palette")
        local bx2 = px
        local function rowBtn(row, label, fn, active)
            local tok = "[" .. label .. "]"
            if bx2 + #tok - 1 <= px + pw - 1 then
                put(bx2, row, tok, active and C.bg or C.fg, active and accentFg or C.card)
                if type(zone) == "function" and fn then zone(bx2, row, #tok, 1, fn) end
                bx2 = bx2 + #tok + 1
            end
        end
        rowBtn(15, S.paused and "Resume" or "Pause", function() A.action("pause") end, S.paused)
        rowBtn(15, "Restart", function() A.action("restart") end, false)
        rowBtn(15, "Exit", function() A.action("exit") end, false)
        local cx2 = px
        local function ctl(label, act)
            local tok = "[" .. label .. "]"
            if cx2 + #tok - 1 <= px + pw - 1 then
                put(cx2, 17, tok, accentFg, C.card)
                if type(zone) == "function" then zone(cx2, 17, #tok, 1, function() A.action(act) end) end
                cx2 = cx2 + #tok + 1
            end
        end
        ctl("<", "left"); ctl("ROT", "rotate"); ctl(">", "right"); ctl("v", "down"); ctl("DROP", "drop")
        if S.status == "gameover" then pp(18, "GAME OVER", accentFg, C.bg)
        elseif S.paused then pp(18, "PAUSED", accentFg, C.bg)
        else pp(18, "P:pause  C:color", C.muted, C.bg) end
        pp(19, "Space: hard drop", C.muted, C.bg)
    end
end

return A
