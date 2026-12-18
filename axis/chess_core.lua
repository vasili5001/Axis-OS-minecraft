-- axis/chess_core.lua — полные правила шахмат для Axis 1 (чистый Lua, без битовых операций).
-- Доска 8x8 (0..63, a1=0), makeMove/unmakeMove без копирования таблиц, FEN, рокировка,
-- взятие на проходе, превращение, шах/мат/пат, 50 ходов, недостаток материала.
local C = {}

C.START_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
C.MATE = 100000
C.INF = 1000000
C.MOD = 2147483647
C.WHITE, C.BLACK = 1, -1
-- Типы фигур: 1=P 2=N 3=B 4=R 5=Q 6=K; белые 1..6, чёрные 7..12
local P, N, B, R, Q, K = 1, 2, 3, 4, 5, 6
C.P, C.N, C.B, C.R, C.Q, C.K = 1, 2, 3, 4, 5, 6
C.CHARS = { "P", "N", "B", "R", "Q", "K", "p", "n", "b", "r", "q", "k" }
local CHAR_TO_PIECE = { P = 1, N = 2, B = 3, R = 4, Q = 5, K = 6, p = 7, n = 8, b = 9, r = 10, q = 11, k = 12 }

local function fileOf(s) return s % 8 end
local function rankOf(s) return math.floor(s / 8) end
function C.fileOf(s) return s % 8 end
function C.rankOf(s) return math.floor(s / 8) end
function C.sq(file, rank) return rank * 8 + file end
function C.mirror(s) return (7 - math.floor(s / 8)) * 8 + s % 8 end
function C.typeOf(p) return (p - 1) % 6 + 1 end
function C.isWhitePiece(p) return p >= 1 and p <= 6 end
function C.sqName(s) return string.char(97 + s % 8) .. tostring(math.floor(s / 8) + 1) end
function C.parseSq(t)
    if type(t) ~= "string" or #t < 2 then return nil end
    local f = t:byte(1) - 97
    local r = tonumber(t:sub(2, 2))
    if not r or f < 0 or f > 7 or r < 1 or r > 8 then return nil end
    return (r - 1) * 8 + f
end

-- Кодирование хода в целое число
-- m = from + to*64 + promo*4096 + flag*32768
-- flag: 0 обычный, 1 двойной ход пешки, 2 взятие на проходе, 3 рокировка 0-0, 4 рокировка 0-0-0
function C.encode(from, to, promo, flag)
    return from + to * 64 + (promo or 0) * 4096 + (flag or 0) * 32768
end
function C.decode(m)
    return m % 64, math.floor(m / 64) % 64, math.floor(m / 4096) % 8, math.floor(m / 32768)
end

-- ===== Предрасчёт линий и прыжков =====
local KNIGHT, KING, PAWN_ATK_W, PAWN_ATK_B, RAYS = {}, {}, {}, {}, {}
do
    local function on(f, r) return f >= 0 and f <= 7 and r >= 0 and r <= 7 end
    local nd = { { 1, 2 }, { 2, 1 }, { 2, -1 }, { 1, -2 }, { -1, -2 }, { -2, -1 }, { -2, 1 }, { -1, 2 } }
    local kd = { { 0, 1 }, { 1, 1 }, { 1, 0 }, { 1, -1 }, { 0, -1 }, { -1, -1 }, { -1, 0 }, { -1, 1 } }
    for s = 0, 63 do
        local f, r = fileOf(s), rankOf(s)
        KNIGHT[s], KING[s], PAWN_ATK_W[s], PAWN_ATK_B[s] = {}, {}, {}, {}
        for _, d in ipairs(nd) do
            local nf, nr = f + d[1], r + d[2]
            if on(nf, nr) then KNIGHT[s][#KNIGHT[s] + 1] = nr * 8 + nf end
        end
        for _, d in ipairs(kd) do
            local nf, nr = f + d[1], r + d[2]
            if on(nf, nr) then KING[s][#KING[s] + 1] = nr * 8 + nf end
        end
        -- Откуда белая/чёрная пешка атакует поле s
        if on(f - 1, r - 1) then PAWN_ATK_W[s][#PAWN_ATK_W[s] + 1] = (r - 1) * 8 + (f - 1) end
        if on(f + 1, r - 1) then PAWN_ATK_W[s][#PAWN_ATK_W[s] + 1] = (r - 1) * 8 + (f + 1) end
        if on(f - 1, r + 1) then PAWN_ATK_B[s][#PAWN_ATK_B[s] + 1] = (r + 1) * 8 + (f - 1) end
        if on(f + 1, r + 1) then PAWN_ATK_B[s][#PAWN_ATK_B[s] + 1] = (r + 1) * 8 + (f + 1) end
        RAYS[s] = {}
        for dir = 1, 8 do
            local df, dr = kd[dir][1], kd[dir][2]
            local list = {}
            local nf, nr = f + df, r + dr
            while on(nf, nr) do
                list[#list + 1] = nr * 8 + nf
                nf, nr = nf + df, nr + dr
            end
            RAYS[s][dir] = list
        end
    end
end
C.RAYS = RAYS
C.KNIGHT = KNIGHT
C.KING = KING

local CASTLE_MASK = {}
for s = 0, 63 do CASTLE_MASK[s] = 15 end
-- 1=WK 2=WQ 4=BK 8=BQ
CASTLE_MASK[4], CASTLE_MASK[0], CASTLE_MASK[7] = 12, 13, 14
CASTLE_MASK[60], CASTLE_MASK[56], CASTLE_MASK[63] = 3, 7, 11
C.CASTLE_MASK = CASTLE_MASK

-- ===== Детерминированные ключи Зобриста (сложение по модулю 2^31-1) =====
local ZP, ZSIDE, ZCASTLE, ZEP = {}, nil, {}, {}
do
    local seed = 987654321
    local function rnd()
        seed = (seed * 48271) % 2147483647
        if seed <= 0 then seed = seed + 2147483646 end
        return seed
    end
    for p = 1, 12 do
        ZP[p] = {}
        for s = 0, 63 do ZP[p][s] = rnd() end
    end
    for c = 0, 15 do ZCASTLE[c] = rnd() end
    for f = 0, 7 do ZEP[f] = rnd() end
    ZSIDE = rnd()
end
C.ZP = ZP

function C.emptyPos()
    local b = {}
    for s = 0, 63 do b[s] = 0 end
    return {
        b = b, side = 1, castle = 15, ep = -1, half = 0, full = 1,
        wk = 4, bk = 60, hash = 0, stack = {}, sp = 0,
    }
end

function C.computeHash(pos)
    local h = 0
    local b = pos.b
    for s = 0, 63 do
        local p = b[s]
        if p ~= 0 then h = (h + ZP[p][s]) % C.MOD end
    end
    if pos.side == -1 then h = (h + ZSIDE) % C.MOD end
    h = (h + ZCASTLE[pos.castle]) % C.MOD
    if pos.ep >= 0 then h = (h + ZEP[pos.ep % 8]) % C.MOD end
    pos.hash = h
    return h
end

-- ===== Атака поля =====
function C.isAttacked(pos, s, byWhite)
    local b = pos.b
    local list = byWhite and PAWN_ATK_W[s] or PAWN_ATK_B[s]
    local pawn = byWhite and 1 or 7
    for i = 1, #list do if b[list[i]] == pawn then return true end end
    local kn = byWhite and 2 or 8
    list = KNIGHT[s]
    for i = 1, #list do if b[list[i]] == kn then return true end end
    local kg = byWhite and 6 or 12
    list = KING[s]
    for i = 1, #list do if b[list[i]] == kg then return true end end
    local rays = RAYS[s]
    for dir = 1, 8 do
        local ray = rays[dir]
        for i = 1, #ray do
            local p = b[ray[i]]
            if p ~= 0 then
                if (p <= 6) == byWhite then
                    local t = (p - 1) % 6 + 1
                    if t == 5 or (t == 3 and dir % 2 == 0) or (t == 4 and dir % 2 == 1) then return true end
                end
                break
            end
        end
    end
    return false
end

function C.inCheck(pos, white)
    if white == nil then white = pos.side == 1 end
    local ks = white and pos.wk or pos.bk
    return C.isAttacked(pos, ks, not white)
end

-- ===== makeMove / unmakeMove =====
function C.makeMove(pos, m)
    local b = pos.b
    local from = m % 64
    local to = math.floor(m / 64) % 64
    local promo = math.floor(m / 4096) % 8
    local flag = math.floor(m / 32768)
    local sp = pos.sp + 1
    pos.sp = sp
    local st = pos.stack
    local undo = st[sp]
    if not undo then undo = {}; st[sp] = undo end
    undo.m = m
    undo.castle = pos.castle
    undo.ep = pos.ep
    undo.half = pos.half
    undo.hash = pos.hash
    undo.wk = pos.wk
    undo.bk = pos.bk
    local piece = b[from]
    local cap = b[to]
    local isW = piece <= 6
    local h = pos.hash
    local ep = pos.ep
    if ep >= 0 then h = (h - ZEP[ep % 8]) % C.MOD end
    h = (h - ZCASTLE[pos.castle]) % C.MOD
    h = (h - ZP[piece][from]) % C.MOD
    local t = (piece - 1) % 6 + 1
    local capSq = to
    if flag == 2 then
        capSq = isW and (to - 8) or (to + 8)
        local cp = b[capSq]
        if cp ~= 0 then h = (h - ZP[cp][capSq]) % C.MOD end
        b[capSq] = 0
        cap = cp
    elseif cap ~= 0 then
        h = (h - ZP[cap][to]) % C.MOD
    end
    b[from] = 0
    local newPiece = piece
    if promo ~= 0 then newPiece = isW and promo or (promo + 6) end
    b[to] = newPiece
    h = (h + ZP[newPiece][to]) % C.MOD
    -- Рокировка: перенос ладьи
    if flag == 3 then
        local rf = isW and 7 or 63
        local rt = isW and 5 or 61
        local rook = isW and 4 or 10
        b[rf] = 0; b[rt] = rook
        h = (h - ZP[rook][rf] + ZP[rook][rt]) % C.MOD
    elseif flag == 4 then
        local rf = isW and 0 or 56
        local rt = isW and 3 or 59
        local rook = isW and 4 or 10
        b[rf] = 0; b[rt] = rook
        h = (h - ZP[rook][rf] + ZP[rook][rt]) % C.MOD
    end
    -- Права на рокировку (без битовых операций: маски 0..15 через % и /)
    local old = pos.castle
    local fm, tm = CASTLE_MASK[from], CASTLE_MASK[to]
    local nc = 0
    if old % 2 == 1 and fm % 2 == 1 and tm % 2 == 1 then nc = nc + 1 end
    if math.floor(old / 2) % 2 == 1 and math.floor(fm / 2) % 2 == 1 and math.floor(tm / 2) % 2 == 1 then nc = nc + 2 end
    if math.floor(old / 4) % 2 == 1 and math.floor(fm / 4) % 2 == 1 and math.floor(tm / 4) % 2 == 1 then nc = nc + 4 end
    if math.floor(old / 8) % 2 == 1 and math.floor(fm / 8) % 2 == 1 and math.floor(tm / 8) % 2 == 1 then nc = nc + 8 end
    pos.castle = nc
    h = (h + ZCASTLE[nc]) % C.MOD
    -- Поле для взятия на проходе
    if flag == 1 then
        local eps = (from + to) / 2
        pos.ep = eps
        h = (h + ZEP[eps % 8]) % C.MOD
    else
        pos.ep = -1
    end
    if t == 1 or cap ~= 0 then pos.half = 0 else pos.half = pos.half + 1 end
    if not isW then pos.full = pos.full + 1 end
    if t == 6 then
        if isW then pos.wk = to else pos.bk = to end
    end
    -- Смена стороны: ключ ZSIDE добавляется при ходе белых (side 1 -> -1) и вычитается при ходе чёрных
    if pos.side == 1 then h = (h + ZSIDE) % C.MOD else h = (h - ZSIDE) % C.MOD end
    pos.side = -pos.side
    pos.hash = h
    undo.cap = cap
    undo.capSq = capSq
    return undo
end

function C.unmakeMove(pos)
    local sp = pos.sp
    local undo = pos.stack[sp]
    pos.sp = sp - 1
    local m = undo.m
    local from = m % 64
    local to = math.floor(m / 64) % 64
    local promo = math.floor(m / 4096) % 8
    local flag = math.floor(m / 32768)
    local b = pos.b
    local piece = b[to]
    local isW = piece <= 6
    if promo ~= 0 then piece = isW and 1 or 7 end
    b[from] = piece
    b[to] = 0
    if flag == 2 then
        b[undo.capSq] = undo.cap
    elseif undo.cap ~= 0 then
        b[to] = undo.cap
    end
    if flag == 3 then
        local rf = isW and 7 or 63
        local rt = isW and 5 or 61
        local rook = isW and 4 or 10
        b[rt] = 0; b[rf] = rook
    elseif flag == 4 then
        local rf = isW and 0 or 56
        local rt = isW and 3 or 59
        local rook = isW and 4 or 10
        b[rt] = 0; b[rf] = rook
    end
    pos.castle = undo.castle
    pos.ep = undo.ep
    pos.half = undo.half
    pos.hash = undo.hash
    pos.wk = undo.wk
    pos.bk = undo.bk
    pos.side = -pos.side
    if pos.side == -1 then pos.full = pos.full - 1 end
    return undo
end

-- ===== Генерация ходов =====
-- mode == "captures": только взятия и превращения (для quiescence); иначе все ходы
function C.genMoves(pos, mode)
    local b, side = pos.b, pos.side
    local isW = side == 1
    local captures = (mode == "captures")
    local out, n = {}, 0
    local ep = pos.ep
    local function add(from, to, promo, flag)
        n = n + 1
        out[n] = from + to * 64 + (promo or 0) * 4096 + (flag or 0) * 32768
    end
    for from = 0, 63 do
        local p = b[from]
        if p ~= 0 and (p <= 6) == isW then
            local t = (p - 1) % 6 + 1
            if t == 1 then
                local dir = isW and 8 or -8
                local r = math.floor(from / 8)
                local f = from % 8
                local promoRank = isW and 7 or 0
                local startRank = isW and 1 or 6
                local one = from + dir
                if b[one] == 0 then
                    if math.floor(one / 8) == promoRank then
                        add(from, one, 5, 0); add(from, one, 4, 0); add(from, one, 3, 0); add(from, one, 2, 0)
                    elseif not captures then
                        add(from, one, 0, 0)
                        if r == startRank and b[from + 2 * dir] == 0 then add(from, from + 2 * dir, 0, 1) end
                    end
                end
                for _, df in ipairs({ -1, 1 }) do
                    local nf = f + df
                    if nf >= 0 and nf <= 7 then
                        local to = from + dir + df
                        local q = b[to]
                        if q ~= 0 then
                            if (q <= 6) ~= isW then
                                if math.floor(to / 8) == promoRank then
                                    add(from, to, 5, 0); add(from, to, 4, 0); add(from, to, 3, 0); add(from, to, 2, 0)
                                else
                                    add(from, to, 0, 0)
                                end
                            end
                        elseif to == ep then
                            add(from, to, 0, 2)
                        end
                    end
                end
            elseif t == 2 then
                local list = KNIGHT[from]
                for i = 1, #list do
                    local to = list[i]
                    local q = b[to]
                    if q == 0 then
                        if not captures then add(from, to, 0, 0) end
                    elseif (q <= 6) ~= isW then
                        add(from, to, 0, 0)
                    end
                end
            elseif t == 6 then
                local list = KING[from]
                for i = 1, #list do
                    local to = list[i]
                    local q = b[to]
                    if q == 0 then
                        if not captures then add(from, to, 0, 0) end
                    elseif (q <= 6) ~= isW then
                        add(from, to, 0, 0)
                    end
                end
                if not captures then
                    if isW and from == 4 then
                        if pos.castle % 2 == 1 and b[5] == 0 and b[6] == 0 and b[7] == 4
                            and not C.isAttacked(pos, 4, false) and not C.isAttacked(pos, 5, false) and not C.isAttacked(pos, 6, false) then
                            add(4, 6, 0, 3)
                        end
                        if math.floor(pos.castle / 2) % 2 == 1 and b[3] == 0 and b[2] == 0 and b[1] == 0 and b[0] == 4
                            and not C.isAttacked(pos, 4, false) and not C.isAttacked(pos, 3, false) and not C.isAttacked(pos, 2, false) then
                            add(4, 2, 0, 4)
                        end
                    elseif (not isW) and from == 60 then
                        if math.floor(pos.castle / 4) % 2 == 1 and b[61] == 0 and b[62] == 0 and b[63] == 10
                            and not C.isAttacked(pos, 60, true) and not C.isAttacked(pos, 61, true) and not C.isAttacked(pos, 62, true) then
                            add(60, 62, 0, 3)
                        end
                        if math.floor(pos.castle / 8) % 2 == 1 and b[59] == 0 and b[58] == 0 and b[57] == 0 and b[56] == 10
                            and not C.isAttacked(pos, 60, true) and not C.isAttacked(pos, 59, true) and not C.isAttacked(pos, 58, true) then
                            add(60, 58, 0, 4)
                        end
                    end
                end
            else
                local dirs = (t == 3) and { 2, 4, 6, 8 } or ((t == 4) and { 1, 3, 5, 7 } or { 1, 2, 3, 4, 5, 6, 7, 8 })
                for _, dir in ipairs(dirs) do
                    local ray = RAYS[from][dir]
                    for i = 1, #ray do
                        local to = ray[i]
                        local q = b[to]
                        if q == 0 then
                            if not captures then add(from, to, 0, 0) end
                        else
                            if (q <= 6) ~= isW then add(from, to, 0, 0) end
                            break
                        end
                    end
                end
            end
        end
    end
    return out
end

function C.genLegal(pos, mode)
    local pseudo = C.genMoves(pos, mode)
    local legal = {}
    local isW = pos.side == 1
    for i = 1, #pseudo do
        local m = pseudo[i]
        C.makeMove(pos, m)
        local ksq = isW and pos.wk or pos.bk
        if not C.isAttacked(pos, ksq, not isW) then legal[#legal + 1] = m end
        C.unmakeMove(pos)
    end
    return legal
end

function C.findMove(legal, from, to, promo)
    promo = promo or 0
    for i = 1, #legal do
        local m = legal[i]
        if m % 64 == from and math.floor(m / 64) % 64 == to and math.floor(m / 4096) % 8 == promo then return m end
    end
    return nil
end

-- ===== FEN =====
function C.fenToPos(fen)
    if type(fen) ~= "string" then return nil, "bad fen" end
    local parts = {}
    for w in fen:gmatch("%S+") do parts[#parts + 1] = w end
    if #parts < 2 then return nil, "bad fen" end
    local pos = C.emptyPos()
    local b = pos.b
    local rank = 7
    local file = 0
    for i = 1, #parts[1] do
        local ch = parts[1]:sub(i, i)
        if ch == "/" then
            if file ~= 8 then return nil, "bad rank" end
            rank = rank - 1; file = 0
        elseif ch >= "1" and ch <= "8" then
            file = file + tonumber(ch)
        else
            local pc = CHAR_TO_PIECE[ch]
            if not pc or file > 7 or rank < 0 then return nil, "bad piece" end
            local s = rank * 8 + file
            b[s] = pc
            if pc == 6 then pos.wk = s elseif pc == 12 then pos.bk = s end
            file = file + 1
        end
    end
    if rank ~= 0 or file ~= 8 then return nil, "bad board" end
    pos.side = (parts[2] == "b") and -1 or 1
    local cast = parts[3] or "-"
    local c = 0
    if cast:find("K", 1, true) then c = c + 1 end
    if cast:find("Q", 1, true) then c = c + 2 end
    if cast:find("k", 1, true) then c = c + 4 end
    if cast:find("q", 1, true) then c = c + 8 end
    pos.castle = c
    local ep = parts[4]
    pos.ep = (ep and ep ~= "-") and C.parseSq(ep) or -1
    pos.half = tonumber(parts[5]) or 0
    pos.full = tonumber(parts[6]) or 1
    C.computeHash(pos)
    return pos
end

function C.posToFen(pos)
    local b = pos.b
    local rows = {}
    for r = 7, 0, -1 do
        local row, empty = {}, 0
        for f = 0, 7 do
            local p = b[r * 8 + f]
            if p == 0 then
                empty = empty + 1
            else
                if empty > 0 then row[#row + 1] = tostring(empty); empty = 0 end
                row[#row + 1] = C.CHARS[p]
            end
        end
        if empty > 0 then row[#row + 1] = tostring(empty) end
        rows[#rows + 1] = table.concat(row)
    end
    local cast = ""
    local c = pos.castle
    if c % 2 == 1 then cast = cast .. "K" end
    if math.floor(c / 2) % 2 == 1 then cast = cast .. "Q" end
    if math.floor(c / 4) % 2 == 1 then cast = cast .. "k" end
    if math.floor(c / 8) % 2 == 1 then cast = cast .. "q" end
    if cast == "" then cast = "-" end
    local ep = (pos.ep >= 0) and C.sqName(pos.ep) or "-"
    return table.concat(rows, "/") .. " " .. (pos.side == 1 and "w" or "b") .. " " .. cast .. " " .. ep .. " " .. tostring(pos.half) .. " " .. tostring(pos.full)
end

-- DEFICIENCY: материал
function C.insufficientMaterial(pos)
    local b = pos.b
    local minors, bishopColors, onlyBishops = 0, 0, true
    for s = 0, 63 do
        local p = b[s]
        if p ~= 0 then
            local t = (p - 1) % 6 + 1
            if t == 1 or t == 4 or t == 5 then return false end
            if t == 2 or t == 3 then
                minors = minors + 1
                if t == 3 then
                    local col = (math.floor(s / 8) + s) % 2
                    if col == 0 then bishopColors = bishopColors + 1 else bishopColors = bishopColors + 2 end
                else
                    onlyBishops = false
                end
            end
        end
    end
    if minors <= 1 then return true end
    if onlyBishops and (bishopColors == 1 or bishopColors == 2) then return true end
    return false
end

-- Статус позиции: "playing" | "checkmate" | "stalemate" | "draw50" | "draw_material"
function C.getStatus(pos)
    local legal = C.genLegal(pos)
    if #legal == 0 then
        if C.inCheck(pos) then
            return "checkmate", legal
        else
            return "stalemate", legal
        end
    end
    if pos.half >= 100 then return "draw50", legal end
    if C.insufficientMaterial(pos) then return "draw_material", legal end
    return "playing", legal
end

-- ===== Нотация хода (SAN-подобная) =====
local PIECE_LETTER = { [2] = "N", [3] = "B", [4] = "R", [5] = "Q", [6] = "K" }
function C.moveText(pos, m, legal)
    local from, to, promo, flag = C.decode(m)
    if flag == 3 then
        -- проверим шах/мат для рокировки
        C.makeMove(pos, m)
        local chk = C.inCheck(pos)
        local txt = "O-O"
        if chk then txt = txt .. (#C.genLegal(pos) == 0 and "#" or "+") end
        C.unmakeMove(pos)
        return txt
    elseif flag == 4 then
        C.makeMove(pos, m)
        local chk = C.inCheck(pos)
        local txt = "O-O-O"
        if chk then txt = txt .. (#C.genLegal(pos) == 0 and "#" or "+") end
        C.unmakeMove(pos)
        return txt
    end
    local piece = pos.b[from]
    local t = (piece - 1) % 6 + 1
    local isCap = pos.b[to] ~= 0 or flag == 2
    local dest = C.sqName(to)
    local txt
    if t == 1 then
        txt = isCap and (string.char(97 + from % 8) .. "x" .. dest) or dest
        if promo ~= 0 then txt = txt .. "=" .. (PIECE_LETTER[promo] or "Q") end
    else
        local dis = ""
        if legal then
            local sameFile, sameRank, amb = false, false, false
            for i = 1, #legal do
                local m2 = legal[i]
                local f2 = m2 % 64
                local t2 = math.floor(m2 / 64) % 64
                if m2 ~= m and t2 == to and C.typeOf(pos.b[f2]) == t then
                    amb = true
                    if f2 % 8 == from % 8 then sameFile = true end
                    if math.floor(f2 / 8) == math.floor(from / 8) then sameRank = true end
                end
            end
            if amb then
                if not sameFile then dis = string.char(97 + from % 8)
                elseif not sameRank then dis = tostring(math.floor(from / 8) + 1)
                else dis = C.sqName(from) end
            end
        end
        txt = (PIECE_LETTER[t] or "?") .. dis .. (isCap and "x" or "") .. dest
    end
    C.makeMove(pos, m)
    if C.inCheck(pos) then
        txt = txt .. (#C.genLegal(pos) == 0 and "#" or "+")
    end
    C.unmakeMove(pos)
    return txt
end

-- ===== Утилиты для движка/сети =====
function C.uci(m)
    local from, to, promo = C.decode(m)
    local s = C.sqName(from) .. C.sqName(to)
    if promo ~= 0 then s = s .. (PIECE_LETTER[promo] or "q"):lower() end
    return s
end

function C.findUci(pos, uci)
    local from = C.parseSq(uci:sub(1, 2))
    local to = C.parseSq(uci:sub(3, 4))
    if not from or not to then return nil end
    local promo = 0
    local pc = uci:sub(5, 5):upper()
    if pc == "N" then promo = 2 elseif pc == "B" then promo = 3 elseif pc == "R" then promo = 4 elseif pc == "Q" then promo = 5 end
    local legal = C.genLegal(pos)
    local m = C.findMove(legal, from, to, promo)
    if not m and promo == 0 then
        -- превращение по умолчанию в ферзя
        m = C.findMove(legal, from, to, 5)
    end
    return m
end

function C.perft(pos, depth)
    if depth <= 0 then return 1 end
    local moves = C.genLegal(pos)
    if depth == 1 then return #moves end
    local nodes = 0
    for i = 1, #moves do
        C.makeMove(pos, moves[i])
        nodes = nodes + C.perft(pos, depth - 1)
        C.unmakeMove(pos)
    end
    return nodes
end

-- Быстрая копия позиции (для UI/сети, не для поиска)
function C.clonePos(pos)
    local p = C.emptyPos()
    for s = 0, 63 do p.b[s] = pos.b[s] end
    p.side, p.castle, p.ep, p.half, p.full = pos.side, pos.castle, pos.ep, pos.half, pos.full
    p.wk, p.bk = pos.wk, pos.bk
    C.computeHash(p)
    return p
end

return C
