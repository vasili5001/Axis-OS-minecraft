-- axis/chess_engine.lua — AxisFish: встроенный шахматный движок Axis 1 (чистый Lua).
-- Negamax + alpha-beta, iterative deepening по os.epoch("utc"), quiescence, MVV-LVA/killers/TT,
-- компактная PeSTO-оценка (материал + PST мг/эндшпиль, фаза, слоны, пешки), книга дебютов.
-- Поиск исполняется в корутине (yield каждые 192 узла), чтобы не блокировать UI.

local E = {}

local Core = ChessCore
if type(Core) ~= "table" and type(loadAxisModule) == "function" then
    local ok, m = pcall(loadAxisModule, "chess_core")
    if ok and type(m) == "table" then Core = m end
end
assert(type(Core) == "table", "chess_engine: chess_core is required")
E.Core = Core

local INF = 1000000
local MATE = 100000
local MOD = 2147483647

function E.nowMs()
    if type(os.epoch) == "function" then
        local ok, t = pcall(os.epoch, "utc")
        if ok and type(t) == "number" then return t end
    end
    return math.floor(os.clock() * 1000)
end
local nowMs = E.nowMs

-- ===== Уровни сложности =====
-- depth: целевая глубина; budget: бюджет времени на ход (мс); noise: случайный разброс (Lv.1);
-- quiesce: доигрывание взятий; book: книга дебютов; id: итеративное углубление
E.LEVELS = {
    { id = 1, name = "Lv.1 Easy",   short = "Lv.1", depth = 1, budget = 120,  noise = 70, quiesce = false, book = false },
    { id = 2, name = "Lv.2 Normal", short = "Lv.2", depth = 2, budget = 250,  noise = 0,  quiesce = false, book = false },
    { id = 3, name = "Lv.3 Hard",   short = "Lv.3", depth = 3, budget = 700,  noise = 0,  quiesce = true,  book = true },
    { id = 4, name = "Lv.4 Master", short = "Lv.4", depth = 5, budget = 2000, noise = 0,  quiesce = true,  book = true },
}

-- ===== PeSTO-схема: таблицы из 64 чисел (порядок a8..h1), парсятся в индексы a1=0..63 =====
local MG_SRC = {
    "0,0,0,0,0,0,0,0, 98,134,61,95,68,126,34,-11, -6,7,26,31,65,56,25,-20, -14,13,6,21,23,12,17,-23, -27,-2,-5,12,17,6,10,-25, -26,-4,-4,-10,3,3,33,-12, -35,-1,-20,-23,-15,24,38,-22, 0,0,0,0,0,0,0,0",
    "-167,-89,-34,-49,61,-97,-15,-107, -73,-41,72,36,23,62,7,-17, -47,60,37,65,84,129,73,44, -9,17,19,53,37,69,18,22, -13,4,16,13,28,19,21,-8, -23,-9,12,10,19,17,25,-16, -29,-53,-12,-3,-1,18,-14,-19, -105,-21,-58,-33,-17,-28,-19,-23",
    "-29,4,-82,-37,-25,-42,7,-8, -26,16,-18,-13,30,59,18,-47, -16,37,43,40,35,50,37,-2, -4,5,19,50,37,37,7,-2, -6,13,13,26,34,12,10,4, 0,15,15,15,14,27,18,10, 4,15,16,0,7,21,33,1, -33,-3,-14,-21,-13,-12,-39,-21",
    "32,42,32,51,63,9,31,43, 27,32,58,62,80,67,26,44, -5,19,26,36,17,45,61,16, -24,-11,7,26,24,35,-8,-20, -36,-26,-12,-1,9,-7,6,-23, -45,-25,-16,-17,3,0,-5,-33, -44,-16,-20,-9,-1,11,-6,-71, -19,-13,1,17,16,7,-37,-26",
    "-28,0,29,12,59,44,43,45, -24,-39,-5,1,-16,57,28,54, -13,-17,7,8,29,56,47,57, -27,-27,-16,-16,-1,17,-2,1, -9,-26,-9,-10,-2,-4,3,-3, -14,2,-11,-2,-5,2,14,5, -35,-8,11,2,8,15,-3,1, -1,-18,-9,10,-15,-25,-31,-50",
    "-65,23,16,-15,-56,-34,2,13, 29,-1,-20,-7,-8,-4,-38,-29, -9,24,2,-16,-20,6,22,-22, -17,-20,-12,-27,-30,-25,-14,-36, -49,-1,-27,-39,-46,-44,-33,-51, -14,-14,-22,-46,-44,-30,-15,-27, 1,7,-8,-64,-43,-16,9,8, -15,36,12,-54,8,-28,24,14",
}
local EG_SRC = {
    "0,0,0,0,0,0,0,0, 178,173,158,134,147,132,165,187, 94,100,85,67,56,53,82,84, 32,24,13,5,-2,4,17,17, 13,9,-3,-7,-7,-8,3,-1, 4,7,-6,1,0,-5,-1,-8, 13,8,8,10,13,0,2,-7,0,0,0,0,0,0,0,0",
    "-58,-38,-13,-28,-31,-27,-63,-99, -25,-8,-25,-2,-9,-25,-24,-52, -24,-20,10,9,-1,-9,-19,-41, -17,3,22,22,22,11,8,-18, -18,-6,16,25,16,17,4,-18, -23,-3,-1,15,10,-3,-20,-22, -42,-20,-10,-5,-2,-20,-23,-44, -29,-51,-23,-15,-22,-18,-50,-64",
    "-14,-21,-11,-8,-7,-9,-17,-24, -8,-4,7,-12,-3,-13,-4,-14, 2,-8,0,-1,-2,6,0,4, -3,9,12,9,14,10,3,2, -6,3,13,19,7,10,-3,-9, -12,-3,8,10,13,3,-7,-15, -14,-18,-7,-1,4,-9,-15,-27, -23,-9,-23,-5,-9,-16,-5,-17",
    "13,10,18,15,12,12,8,5, 11,13,13,11,-3,3,8,3, 7,7,7,5,4,-3,-5,-3, 4,3,13,1,2,1,-1,2, 3,5,8,4,-5,-6,-8,-11, -4,0,-5,-1,-7,-12,-8,-16, -6,-6,0,2,-9,-9,-11,-3, -9,2,3,-1,-5,-13,4,-20",
    "-9,22,22,27,27,19,10,20, -17,20,32,41,58,25,30,0, -20,6,9,49,47,35,19,9, 3,22,24,45,57,40,57,36, -18,28,19,47,31,34,39,23, -16,-27,15,6,9,17,10,5, -22,-23,-30,-16,-16,-23,-36,-32, -33,-28,-22,-43,-5,-32,-20,-41",
    "-74,-35,-18,-18,-11,15,4,-17, -12,17,14,17,17,38,23,11, 10,17,23,15,20,45,44,13, -8,22,24,27,26,33,26,3, -18,-4,21,24,27,23,9,-11, -19,-3,11,21,23,16,7,-9, -27,-11,4,13,14,4,-5,-17, -53,-34,-21,-11,-28,-14,-24,-43",
}
local MG, EG = {}, {}
do
    for t = 1, 6 do
        MG[t], EG[t] = {}, {}
        local i = 0
        for s in MG_SRC[t]:gmatch("%-?%d+") do
            i = i + 1
            local row = math.floor((i - 1) / 8)
            local col = (i - 1) % 8
            MG[t][(7 - row) * 8 + col] = tonumber(s)
        end
        i = 0
        for s in EG_SRC[t]:gmatch("%-?%d+") do
            i = i + 1
            local row = math.floor((i - 1) / 8)
            local col = (i - 1) % 8
            EG[t][(7 - row) * 8 + col] = tonumber(s)
        end
    end
end
local MAT_MG = { 82, 337, 365, 477, 1025, 0 }
local MAT_EG = { 94, 281, 297, 512, 936, 0 }
local PHASE_W = { 0, 1, 1, 2, 4, 0 }
local PASS_MG = { [1] = 5, [2] = 10, [3] = 15, [4] = 25, [5] = 45, [6] = 70 }
local PASS_EG = { [1] = 10, [2] = 15, [3] = 25, [4] = 45, [5] = 75, [6] = 110 }
-- Предрасчёт «материал + PST» одним значением на фигуру/поле (белые s, чёрные mirror(s))
local PMG, PEG, PPH, MIRROR = {}, {}, {}, {}
for p = 1, 12 do
    PMG[p], PEG[p], PPH[p] = {}, {}, {}
    local white = p <= 6
    local t = (p - 1) % 6 + 1
    for s = 0, 63 do
        local idx = white and s or ((7 - math.floor(s / 8)) * 8 + s % 8)
        local sign = white and 1 or -1
        PMG[p][s] = sign * (MAT_MG[t] + MG[t][idx])
        PEG[p][s] = sign * (MAT_EG[t] + EG[t][idx])
        PPH[p][s] = PHASE_W[t]
    end
end
for s = 0, 63 do MIRROR[s] = (7 - math.floor(s / 8)) * 8 + s % 8 end
E.MIRROR = MIRROR

local eval, evalWhite
evalWhite = function(pos)
    local b = pos.b
    local mg, eg, phase = 0, 0, 0
    local wPawns, bPawns = {}, {}
    for f = 0, 7 do wPawns[f] = 0; bPawns[f] = 0 end
    local wMin, bMax = {}, {}
    local wList, bList = {}, {}
    local wB, bB = 0, 0
    for s = 0, 63 do
        local p = b[s]
        if p ~= 0 then
            mg = mg + PMG[p][s]
            eg = eg + PEG[p][s]
            phase = phase + PPH[p][s]
            local t = (p - 1) % 6 + 1
            if t == 1 then
                local f, r = s % 8, math.floor(s / 8)
                if p == 1 then
                    local n = #wList + 1; wList[n] = s
                    wPawns[f] = wPawns[f] + 1
                    if wMin[f] == nil or r < wMin[f] then wMin[f] = r end
                else
                    local n = #bList + 1; bList[n] = s
                    bPawns[f] = bPawns[f] + 1
                    if bMax[f] == nil or r > bMax[f] then bMax[f] = r end
                end
            elseif t == 3 then
                if p == 3 then wB = wB + 1 else bB = bB + 1 end
            end
        end
    end
    if wB >= 2 then mg = mg + 28; eg = eg + 48 end
    if bB >= 2 then mg = mg - 28; eg = eg - 48 end
    for f = 0, 7 do
        local cw, cb = wPawns[f], bPawns[f]
        if cw > 1 then mg = mg - 8 * (cw - 1); eg = eg - 18 * (cw - 1) end
        if cb > 1 then mg = mg + 8 * (cb - 1); eg = eg + 18 * (cb - 1) end
    end
    -- Проходные пешки (только по спискам пешек)
    for i = 1, #wList do
        local s = wList[i]
        local f, r = s % 8, math.floor(s / 8)
        if (bMax[f - 1] or -1) <= r and (bMax[f] or -1) <= r and (bMax[f + 1] or -1) <= r then
            mg = mg + (PASS_MG[r] or 0); eg = eg + (PASS_EG[r] or 0)
        end
    end
    for i = 1, #bList do
        local s = bList[i]
        local f, r = s % 8, math.floor(s / 8)
        local rr = 7 - r
        if (wMin[f - 1] or 9) >= r and (wMin[f] or 9) >= r and (wMin[f + 1] or 9) >= r then
            mg = mg - (PASS_MG[rr] or 0); eg = eg - (PASS_EG[rr] or 0)
        end
    end
    -- Права на рокировку и пешечный щит короля (миттельшпиль)
    local c = pos.castle
    if c % 2 == 1 then mg = mg + 6 end
    if math.floor(c / 2) % 2 == 1 then mg = mg + 6 end
    if math.floor(c / 4) % 2 == 1 then mg = mg - 6 end
    if math.floor(c / 8) % 2 == 1 then mg = mg - 6 end
    local function shield(ks, pawn, dir)
        local f = ks % 8
        local bonus = 0
        for df = -1, 1 do
            local nf = f + df
            if nf >= 0 and nf <= 7 then
                local sq = ks + dir + df
                if sq >= 0 and sq <= 63 and b[sq] == pawn then bonus = bonus + 8 end
            end
        end
        return bonus
    end
    mg = mg + shield(pos.wk, 1, 8) - shield(pos.bk, 7, -8)
    if phase > 24 then phase = 24 end
    local score = mg * phase + eg * (24 - phase)
    if score >= 0 then score = math.floor(score / 24 + 0.5) else score = -math.floor(-score / 24 + 0.5) end
    return score
end
eval = function(pos)
    local s = evalWhite(pos)
    if pos.side == 1 then return s end
    return -s
end
E.evalWhite = evalWhite
function E.eval(pos) return eval(pos) end

-- ===== Transposition Table (компактная: 2 массива, 6000 записей) =====
local TT_SIZE = 6000
local ttKey, ttData = {}, {}
for i = 1, TT_SIZE do ttKey[i] = -1; ttData[i] = 0 end
local function ttPack(score, depth, flag, move)
    return (score + 100000) + depth * 262144 + flag * 4194304 + move * 16777216
end
local function ttUnpack(d)
    local score = d % 262144 - 100000
    d = math.floor(d / 262144)
    local depth = d % 16
    d = math.floor(d / 16)
    local flag = d % 4
    local move = math.floor(d / 4)
    return score, depth, flag, move
end
function E.clearTT()
    for i = 1, TT_SIZE do ttKey[i] = -1; ttData[i] = 0 end
end

-- ===== Книга дебютов (координатные ходы UCI, 25 линий) =====
local BOOK_LINES = {
    "e2e4 e7e5 g1f3 b8c6 f1b5 a7a6 b5a4 g8f6 e1g1 f8e7",                  -- Испанская (Ruy Lopez)
    "e2e4 e7e5 g1f3 b8c6 f1b5 a7a6 b5a4 g8f6 d2d3 f8e7",                  -- Испанская закрытая
    "e2e4 e7e5 g1f3 b8c6 f1c4 f8c5 c2c3 g8f6 d2d4 e5d4",                  -- Итальянская
    "e2e4 e7e5 g1f3 b8c6 f1c4 f8c5 d2d3 g8f6 c2c3 d7d6",                  -- Итальянская (пианиссимо)
    "e2e4 e7e5 g1f3 b8c6 f1c4 g8f6 f3g5 d7d5 e4d5 c6a5",                  -- Защита двух коней
    "e2e4 e7e5 g1f3 b8c6 d2d4 e5d4 f3d4 f8c5 d4b3 c5b6",                  -- Шотландская
    "e2e4 c7c5 g1f3 d7d6 d2d4 c5d4 f3d4 g8f6 b1c3 a7a6",                  -- Сицилианская (Найдорф)
    "e2e4 c7c5 g1f3 d7d6 d2d4 c5d4 f3d4 g8f6 b1c3 g7g6",                  -- Сицилианская (Дракон)
    "e2e4 c7c5 g1f3 b8c6 d2d4 c5d4 f3d4 g8f6 b1c3 e7e5",                  -- Сицилианская (классика)
    "e2e4 c7c5 c2c3 g8f6 e4e5 f6d5 d2d4 c5d4 g1f3 b8c6",                  -- Сицилианская (Алапин)
    "e2e4 e7e6 d2d4 d7d5 b1c3 f8b4 e4e5 c7c5 a2a3 b4c3",                  -- Французская (Винавер)
    "e2e4 e7e6 d2d4 d7d5 b1c3 g8f6 e4e5 f6d7 f2f4 c7c5",                  -- Французская (классика)
    "e2e4 e7e6 d2d4 d7d5 e4e5 c7c5 c2c3 b8c6 g1f3 g8e7",                  -- Французская (атака пешками)
    "e2e4 c7c6 d2d4 d7d5 b1c3 d5e4 c3e4 c8f5 e4g3 f5g6 h2h4 h7h6",        -- Каро-Канн
    "e2e4 c7c6 d2d4 d7d5 e4e5 c8f5 g1f3 e7e6 f1e2 c6c5",                  -- Каро-Канн (продвинутый)
    "d2d4 d7d5 c2c4 e7e6 b1c3 g8f6 c1g5 f8e7 e2e3 e8g8 g1f3 h7h6",        -- Ферзевый гамбит (QGD)
    "d2d4 d7d5 c2c4 d5c4 g1f3 g8f6 e2e3 e7e6 f1c4 c7c5 e1g1 a7a6",        -- Принятый ферзевый гамбит
    "d2d4 d7d5 c2c4 c7c6 g1f3 g8f6 b1c3 d5c4 a2a4 c8f5",                  -- Славянская защита
    "d2d4 d7d5 g1f3 g8f6 c1f4 e7e6 e2e3 f8e7 f1d3 e8g8 b1d2 c7c5",        -- Лондонская система
    "d2d4 g8f6 g1f3 e7e6 c1f4 b7b6 e2e3 c8b7 f1d3 f8e7 e1g1 e8g8",        -- Лондонская против КИ
    "d2d4 g8f6 c2c4 g7g6 b1c3 f8g7 e2e4 d7d6 g1f3 e8g8 f1e2 e7e5",        -- Староиндийская защита
    "d2d4 g8f6 c2c4 e7e6 b1c3 f8b4 e2e3 e8g8 f1d3 d7d5 g1f3 c7c5",        -- Нимцо-индийская
    "c2c4 e7e5 b1c3 g8f6 g1f3 b8c6 g2g3 f8b4 f1g2 e8g8",                  -- Английское начало
    "c2c4 c7c5 g1f3 g8f6 d2d4 c5d4 f3d4 e7e6 b1c3 b8c6",                  -- Английское (симметричное)
    "d2d4 g8f6 g1f3 e7e6 g2g3 d7d5 f1g2 f8e7 e1g1 e8g8 c2c4 d5c4",        -- Каталонское начало
}
E.BOOK_LINES = BOOK_LINES
local BOOK, bookBuilt = nil, false
function E.buildBook()
    if bookBuilt then return BOOK end
    BOOK = {}
    local start = Core.fenToPos(Core.START_FEN)
    for _, line in ipairs(BOOK_LINES) do
        local pos = Core.clonePos(start)
        for uci in line:gmatch("%S+") do
            local m = Core.findUci(pos, uci)
            if not m then break end
            local key = pos.hash
            local list = BOOK[key]
            if not list then list = {}; BOOK[key] = list end
            local exists = false
            for i = 1, #list do if list[i] == m then exists = true; break end end
            if not exists then list[#list + 1] = m end
            Core.makeMove(pos, m)
        end
    end
    bookBuilt = true
    return BOOK
end

function E.bookMove(pos, rng)
    local book = E.buildBook()
    local list = book[pos.hash]
    if not list or #list == 0 then return nil end
    local legal = Core.genLegal(pos)
    local cands = {}
    for i = 1, #list do
        local m = list[i]
        for j = 1, #legal do
            if legal[j] == m then cands[#cands + 1] = m; break end
        end
    end
    if #cands == 0 then return nil end
    local r = rng and rng() or math.random()
    local idx = math.floor(r * #cands) + 1
    if idx > #cands then idx = #cands end
    if idx < 1 then idx = 1 end
    return cands[idx]
end

-- ===== Поиск =====
local function makeSearchState(pos, lv, budget, maxDepth)
    local st = {
        pos = pos, lv = lv, deadline = nowMs() + budget, stop = false, nodes = 0,
        useQ = lv.quiesce, killers = {}, history = {}, maxDepth = maxDepth,
        nextTimeCheck = 0, yieldCounter = 0,
    }
    function st.check()
        local nodes = st.nodes
        if nodes >= st.nextTimeCheck then
            st.nextTimeCheck = nodes + 48
            if st.cancelled or nowMs() >= st.deadline then st.stop = true end
        end
        st.yieldCounter = st.yieldCounter + 1
        if st.yieldCounter >= 128 then
            st.yieldCounter = 0
            coroutine.yield()
        end
    end
    return st
end

local function scoreMove(st, m, ttM, ply)
    if m == ttM then return 10000000 end
    local from = m % 64
    local to = math.floor(m / 64) % 64
    local promo = math.floor(m / 4096) % 8
    local flag = math.floor(m / 32768)
    local b = st.pos.b
    local victim = b[to]
    if flag == 2 then victim = 1 end
    local attacker = Core.typeOf(b[from])
    if victim ~= 0 then
        local s = 1000000 + Core.typeOf(victim) * 100 - attacker
        if promo ~= 0 then s = s + 800000 + promo * 100 end
        return s
    end
    if promo ~= 0 then return 800000 + promo * 100 end
    local k = st.killers[ply]
    if k then
        if k[1] == m then return 700000 end
        if k[2] == m then return 690000 end
    end
    return st.history[m] or 0
end

local PIECE_VAL = { 0, 100, 320, 330, 500, 900, 0 }

local function quiesce(st, alpha, beta, ply)
    local pos = st.pos
    st.nodes = st.nodes + 1
    st.check()
    if st.stop then return 0 end
    if ply > 18 then return eval(pos) end
    local inChk = Core.inCheck(pos)
    local stand = -INF
    if not inChk then
        stand = eval(pos)
        if stand >= beta then return stand end
        if stand > alpha then alpha = stand end
    end
    local moves
    if inChk then moves = Core.genMoves(pos, nil) else moves = Core.genMoves(pos, "captures") end
    local n = #moves
    if n == 0 then
        if inChk then return -MATE + ply end
        return alpha
    end
    local isW = pos.side == 1
    local mscores = {}
    for j = 1, n do mscores[j] = scoreMove(st, moves[j], 0, ply) end
    for i = 1, n do
        local bi, bs = i, mscores[i]
        for j = i + 1, n do if mscores[j] > bs then bs = mscores[j]; bi = j end end
        if bi ~= i then
            moves[i], moves[bi] = moves[bi], moves[i]
            mscores[i], mscores[bi] = mscores[bi], mscores[i]
        end
        local m = moves[i]
        local to = math.floor(m / 64) % 64
        local promo = math.floor(m / 4096) % 8
        local flag = math.floor(m / 32768)
        -- Delta pruning: заведомо недостаточное взятие в тихой позиции пропускаем
        if (not inChk) and flag ~= 2 and promo == 0 then
            local vt = Core.typeOf(pos.b[to])
            if vt ~= 0 and stand + PIECE_VAL[vt] + 140 < alpha then
                -- skip
            else
                Core.makeMove(pos, m)
                local ksq = isW and pos.wk or pos.bk
                if Core.isAttacked(pos, ksq, not isW) then
                    Core.unmakeMove(pos)
                else
                    local s = -quiesce(st, -beta, -alpha, ply + 1)
                    Core.unmakeMove(pos)
                    if st.stop then return 0 end
                    if s > alpha then
                        alpha = s
                        if s >= beta then return s end
                    end
                end
            end
        else
            Core.makeMove(pos, m)
            local ksq = isW and pos.wk or pos.bk
            if Core.isAttacked(pos, ksq, not isW) then
                Core.unmakeMove(pos)
            else
                local s = -quiesce(st, -beta, -alpha, ply + 1)
                Core.unmakeMove(pos)
                if st.stop then return 0 end
                if s > alpha then
                    alpha = s
                    if s >= beta then return s end
                end
            end
        end
    end
    if alpha == -INF then return eval(pos) end
    return alpha
end

local function negamax(st, depth, alpha, beta, ply)
    local pos = st.pos
    if depth <= 0 then
        if st.useQ then return quiesce(st, alpha, beta, ply) end
        return eval(pos)
    end
    st.nodes = st.nodes + 1
    st.check()
    if st.stop then return 0 end
    if ply > 0 and pos.half >= 100 then return 0 end
    local idx = (pos.hash % TT_SIZE) + 1
    local ttM = 0
    if ttKey[idx] == pos.hash then
        local ts, td, tf, tm = ttUnpack(ttData[idx])
        ttM = tm
        if td >= depth and ply > 0 then
            if tf == 1 then return ts
            elseif tf == 2 and ts >= beta then return ts
            elseif tf == 3 and ts <= alpha then return ts end
        end
    end
    local isCheck = Core.inCheck(pos)
    local isW = pos.side == 1
    local moves = Core.genMoves(pos, nil)
    local n = #moves
    local origAlpha = alpha
    local best = -INF
    local bestMove = 0
    local legalCount = 0
    local mscores = {}
    for j = 1, n do mscores[j] = scoreMove(st, moves[j], ttM, ply) end
    for i = 1, n do
        local bi, bs = i, mscores[i]
        for j = i + 1, n do if mscores[j] > bs then bs = mscores[j]; bi = j end end
        if bi ~= i then
            moves[i], moves[bi] = moves[bi], moves[i]
            mscores[i], mscores[bi] = mscores[bi], mscores[i]
        end
        local m = moves[i]
        local quiet = (m < 32768) and (pos.b[math.floor(m / 64) % 64] == 0)
        Core.makeMove(pos, m)
        local ksq = isW and pos.wk or pos.bk
        if Core.isAttacked(pos, ksq, not isW) then
            Core.unmakeMove(pos)
        else
            legalCount = legalCount + 1
            local s
            -- Late Move Reduction для тихих ходов (кроме шаха/взятий)
            if depth >= 3 and legalCount > 4 and quiet and not isCheck then
                s = -negamax(st, depth - 2, -alpha - 1, -alpha, ply + 1)
                if s > alpha and not st.stop then
                    s = -negamax(st, depth - 1, -beta, -alpha, ply + 1)
                end
            else
                s = -negamax(st, depth - 1, -beta, -alpha, ply + 1)
            end
            Core.unmakeMove(pos)
            if st.stop then return 0 end
            if s > best then
                best = s
                bestMove = m
                if s > alpha then
                    alpha = s
                    if alpha >= beta then
                        if quiet then
                            local k = st.killers[ply]
                            if not k then k = { 0, 0 }; st.killers[ply] = k end
                            if k[1] ~= m then k[2] = k[1]; k[1] = m end
                            st.history[m] = (st.history[m] or 0) + depth * depth
                        end
                        ttKey[idx] = pos.hash
                        ttData[idx] = ttPack(s, depth, 2, m)
                        return s
                    end
                end
            end
        end
    end
    if legalCount == 0 then
        if isCheck then return -MATE + ply end
        return 0
    end
    local flag = 1
    if best <= origAlpha then flag = 3 end
    ttKey[idx] = pos.hash
    ttData[idx] = ttPack(best, depth, flag, bestMove)
    return best
end

-- Поиск на корне для фиксированной глубины; возвращает лучший ход, счёт, карту счетов ходов
local function searchRoot(st, depth, rootMoves)
    local pos = st.pos
    local alpha, beta = -INF, INF
    local bestScore, bestMove = -INF, 0
    local scores = {}
    local n = #rootMoves
    for i = 1, n do
        local m = rootMoves[i]
        Core.makeMove(pos, m)
        local s
        if i == 1 then
            s = -negamax(st, depth - 1, -beta, -alpha, 1)
        else
            s = -negamax(st, depth - 1, -alpha - 1, -alpha, 1)
            if s > alpha and not st.stop then
                s = -negamax(st, depth - 1, -beta, -alpha, 1)
            end
        end
        Core.unmakeMove(pos)
        if st.stop then break end
        scores[m] = s
        if s > bestScore then bestScore = s; bestMove = m end
        if s > alpha then alpha = s end
    end
    return bestMove, bestScore, scores
end

-- Создание задания поиска (корутина). Не блокирует: продвигается через E.step().
function E.newSearch(pos, level, opts)
    opts = opts or {}
    local lv = E.LEVELS[level] or E.LEVELS[2]
    local budget = tonumber(opts.budget) or lv.budget
    if budget < 30 then budget = 30 end
    local maxDepth = tonumber(opts.maxDepth) or lv.depth
    local job = {
        level = lv.id, depth = 0, curDepth = 0, score = 0, bestMove = 0, nodes = 0,
        done = false, fromBook = false, status = "thinking", startMs = nowMs(), budget = budget,
    }
    if lv.book and opts.useBook ~= false and maxDepth >= 1 then
        local bm = E.bookMove(pos, opts.rng)
        if bm then
            job.bestMove, job.score, job.depth, job.fromBook, job.done = bm, 0, 0, true, true
            job.status = "done"
            return job
        end
    end
    local st = makeSearchState(pos, lv, budget, maxDepth)
    job._st = st
    job.co = coroutine.create(function()
        local legal = Core.genLegal(pos)
        if #legal == 0 then job.bestMove = 0; job.score = 0; return end
        if #legal == 1 then job.bestMove = legal[1]; job.score = 0; return end
        -- Lv.1 Easy: глубина 1 + случайный разброс
        if lv.noise and lv.noise > 0 then
            local bestM, bestS, bestRaw = 0, -INF, 0
            for i = 1, #legal do
                local m = legal[i]
                Core.makeMove(pos, m)
                local s = -eval(pos)
                Core.unmakeMove(pos)
                st.nodes = st.nodes + 1
                local noisy = s + math.random(-lv.noise, lv.noise)
                if noisy > bestS then bestS = noisy; bestRaw = s; bestM = m end
                if i % 6 == 0 then
                    st.check(); st.yieldCounter = 0
                    if st.stop then break end
                end
            end
            if bestM ~= 0 then job.bestMove = bestM; job.score = bestRaw; job.depth = 1 end
            return
        end
        local rootMoves = {}
        for i = 1, #legal do rootMoves[i] = legal[i] end
        local prevBest, prevScore, prevDepth = rootMoves[1], 0, 0
        local first = true
        for d = 1, maxDepth do
            job.curDepth = d
            local bm, bs, scores = searchRoot(st, d, rootMoves)
            if st.stop then
                -- неполная итерация: оставляем результат предыдущей глубины
                if first and bm ~= 0 then prevBest, prevScore, prevDepth = bm, bs, d; first = false end
                break
            end
            first = false
            prevBest, prevScore, prevDepth = bm, bs, d
            job.bestMove, job.score, job.depth = bm, bs, d
            -- сортируем корневые ходы по убыванию счёта для следующей итерации
            table.sort(rootMoves, function(a, b)
                local sa, sb = scores[a], scores[b]
                if sa == nil then sa = -INF end
                if sb == nil then sb = -INF end
                if sa ~= sb then return sa > sb end
                return a < b
            end)
            if math.abs(bs) > MATE - 1000 then break end
            if d < maxDepth and nowMs() >= st.deadline then break end
        end
        job.bestMove, job.score, job.depth = prevBest, prevScore, prevDepth
    end)
    return job
end

-- Продвижение корутины поиска на бюджет sliceMs (мс). Возвращает "thinking" | "done" | "error".
function E.step(job, sliceMs)
    if not job or job.done then return "done" end
    if not job.co then job.done = true; return "done" end
    sliceMs = tonumber(sliceMs) or 4
    local t0 = os.clock()
    while coroutine.status(job.co) ~= "dead" do
        local ok, err = coroutine.resume(job.co)
        if not ok then job.error = tostring(err); job.done = true; job.status = "error"; return "error" end
        if coroutine.status(job.co) == "dead" then break end
        if (os.clock() - t0) * 1000 >= sliceMs then break end
    end
    if coroutine.status(job.co) == "dead" then
        job.done = true
        job.status = "done"
        job.nodes = job._st and job._st.nodes or 0
        return "done"
    end
    job.nodes = job._st and job._st.nodes or 0
    return "thinking"
end

function E.cancel(job)
    if job and job._st then job._st.cancelled = true end
    if job then job.done = true end
end

-- Синхронный поиск (для тестов/отладки): гоняет корутину до завершения
function E.searchSync(pos, level, opts)
    local job = E.newSearch(pos, level, opts)
    local guard = 0
    while not job.done and guard < 100000 do
        E.step(job, 20)
        guard = guard + 1
    end
    job.nodes = (job._st and job._st.nodes) or job.nodes or 0
    return job.bestMove, job.score, job.depth, job.nodes, job
end

-- Оценка для UI: счёт в пешках с точки зрения белых + текстовый формат
function E.formatScore(scoreWhite, sideWhiteToMove)
    local s = scoreWhite
    if math.abs(s) > MATE - 1000 then
        local plies = MATE - math.abs(s)
        local moves = math.floor(plies / 2) + (plies % 2)
        if moves < 1 then moves = 1 end
        if s > 0 then return "M" .. tostring(moves), s end
        return "-M" .. tostring(moves), s
    end
    local pawns = s / 100
    if pawns >= 0 then return string.format("+%.2f", pawns), s end
    return string.format("%.2f", pawns), s
end

-- Итог поиска в перспективе белых (scoreWhite), удобно для UI
function E.scoreWhite(pos, score, moveSide)
    local s = score or 0
    -- score — с точки зрения стороны, которая думала (side to move в начале поиска)
    local thinkingWhite
    if moveSide then thinkingWhite = (moveSide == 1) else thinkingWhite = (pos.side == 1) end
    if not thinkingWhite then s = -s end
    return s
end

return E
