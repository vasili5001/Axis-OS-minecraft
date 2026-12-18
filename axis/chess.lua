-- axis/chess.lua — приложение Chess (шахматы) для Axis 1 (CC: Tweaked).
-- Три режима рендера (gpuBackend / termBackend / Pocket 26x20), игра против AxisFish,
-- игра по модему (rednet, протокол "axis_chess") с фоновыми приглашениями,
-- таймеры строго по os.epoch("utc"), единый хелпер имени устройства и formatPeerLabel.
local Chess = {}

local Core = ChessCore
if type(Core) ~= "table" and type(loadAxisModule) == "function" then
    local ok, m = pcall(loadAxisModule, "chess_core")
    if ok and type(m) == "table" then Core = m end
end
local Engine = ChessEngine
if type(Engine) ~= "table" and type(loadAxisModule) == "function" then
    local ok, m = pcall(loadAxisModule, "chess_engine")
    if ok and type(m) == "table" then Engine = m end
end
assert(type(Core) == "table" and type(Engine) == "table", "chess: chess_core and chess_engine are required")
local PGN = ChessPGN
if type(PGN) ~= "table" and type(loadAxisModule) == "function" then
    local ok, m = pcall(loadAxisModule, "chess_pgn")
    if ok and type(m) == "table" then PGN = m end
end

local PROTO = "axis_chess"
local CFG_PATH = "axis/chess.cfg"
local fallbackState = {}

-- Предварительные объявления локальных функций (используются в публичных методах ниже)
local ensure, refreshNet, sendPacket, broadcastPacket, presenceStatus, sendPresence, touchPeer, peerList

-- ===== Мелкие утилиты =====
local function clamp(v, mn, mx)
    if v < mn then return mn end
    if v > mx then return mx end
    return v
end
local function tr(en, ru)
    if type(Design) == "table" and type(Design.getLanguage) == "function" and Design.getLanguage() == "ru" then return ru end
    return en
end
-- Безопасный текст termBackend/Pocket: кириллица -> транслит, Unicode -> ASCII.
local _TermText = nil
if type(loadAxisModule) == "function" then
    local ok, m = pcall(loadAxisModule, "core/term_text")
    if ok and type(m) == "table" then _TermText = m end
end
local function tsafe(s)
    if type(termSafe) == "function" then return termSafe(s) end
    if _TermText and type(_TermText.safe) == "function" then return _TermText.safe(s) end
    return tostring(s or "")
end
local function hasSafeText()
    return type(termSafe) == "function" or (_TermText ~= nil and type(_TermText.safe) == "function")
end
local function ulen(s)
    if hasSafeText() then return #tsafe(s) end
    if type(utf8Len) == "function" then return utf8Len(tostring(s or "")) end
    local n = 0
    for _ in tostring(s or ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do n = n + 1 end
    return n
end
local function uclip(s, w)
    w = math.max(0, math.floor(tonumber(w) or 0))
    if hasSafeText() then
        s = tsafe(s)
        if #s <= w then return s end
        if w <= 1 then return s:sub(1, w) end
        return s:sub(1, w - 1) .. "~"
    end
    s = tostring(s or "")
    if ulen(s) <= w then return s end
    if w <= 1 then
        if type(utf8Sub) == "function" then return utf8Sub(s, 1, w) end
        return s:sub(1, w)
    end
    if type(utf8Sub) == "function" then return utf8Sub(s, 1, w - 1) .. "~" end
    return s:sub(1, w - 1) .. "~"
end
-- Единые преобразования координат доски (только UI-слой; канонический square = rank*8 + file не меняется).
-- row/col — индексы 0..7: row 0 = горизонталь 1, col 0 = вертикаль a.
-- flipped == false: rank 8 сверху, a слева; flipped == true: rank 1 сверху, h слева (обе оси инвертируются).
local function boardToScreen(row, col, flipped)
    if flipped then return row, 7 - col end
    return 7 - row, col
end
local function screenToBoard(sr, sc, flipped)
    if flipped then return sr, 7 - sc end
    return 7 - sr, sc
end
-- Ориентация конкретной партии: низ всегда у цвета игрока (g.flipped), по умолчанию — белые снизу
local function flipOf(g)
    return type(g) == "table" and g.flipped == true
end

local function nowMs()
    if type(os.epoch) == "function" then
        local ok, t = pcall(os.epoch, "utc")
        if ok and type(t) == "number" then return t end
    end
    return math.floor(os.clock() * 1000)
end
local function fmtClock(ms)
    if ms == nil then return "--:--" end
    ms = tonumber(ms) or 0
    if ms < 0 then ms = 0 end
    if ms < 20000 then
        local s = ms / 1000
        return string.format("%d:%04.1f", math.floor(s / 60), s % 60)
    end
    local s = math.floor(ms / 1000)
    local m = math.floor(s / 60)
    s = s % 60
    if m >= 60 then return string.format("%d:%02d:%02d", math.floor(m / 60), m % 60, s) end
    return string.format("%d:%02d", m, s)
end

-- ===== Режимы времени =====
local TC_LIST = {
    { id = "unlimited",   label = "No timer",     base = 0,      inc = 0,     unlimited = true },
    { id = "bullet_1_0",  label = "Bullet 1+0",   base = 60000,  inc = 0 },
    { id = "bullet_2_1",  label = "Bullet 2+1",   base = 120000, inc = 1000 },
    { id = "blitz_3_0",   label = "Blitz 3+0",    base = 180000, inc = 0 },
    { id = "blitz_3_2",   label = "Blitz 3+2",    base = 180000, inc = 2000 },
    { id = "blitz_5_0",   label = "Blitz 5+0",    base = 300000, inc = 0 },
    { id = "rapid_10_0",  label = "Rapid 10+0",   base = 600000, inc = 0 },
    { id = "rapid_15_10", label = "Rapid 15+10",  base = 900000, inc = 10000 },
    { id = "custom",      label = "Custom",       base = 0,      inc = 0 },
}
Chess.TC_LIST = TC_LIST

local function normalizeTc(t)
    if type(t) ~= "table" then return { id = "unlimited", label = "No timer", base = 0, inc = 0, unlimited = true } end
    local base = tonumber(t.base) or 0
    local inc = tonumber(t.inc) or 0
    if base < 0 then base = 0 end
    if inc < 0 then inc = 0 end
    local unlim = (t.unlimited == true) or (t.id == "unlimited") or base <= 0
    if unlim then base, inc = 0, 0 end
    return { id = tostring(t.id or (unlim and "unlimited" or "custom")), label = tostring(t.label or (unlim and "No timer" or "Custom")), base = base, inc = inc, unlimited = unlim }
end

local function tcResolve(st)
    local e = TC_LIST[clamp(st.tcIdx or 1, 1, #TC_LIST)] or TC_LIST[1]
    if e.id == "custom" then
        local mins = clamp(math.floor(tonumber(st.customMin) or 5), 0, 90)
        local incs = clamp(math.floor(tonumber(st.customInc) or 0), 0, 60)
        local base = mins * 60000
        local inc = incs * 1000
        if base <= 0 then return { id = "unlimited", label = "No timer", base = 0, inc = 0, unlimited = true } end
        return { id = "custom", label = string.format("Custom %d+%d", mins, incs), base = base, inc = inc, unlimited = false }
    end
    return { id = e.id, label = e.label, base = e.base, inc = e.inc, unlimited = e.unlimited == true }
end
local function tcShort(tc)
    if type(tc) ~= "table" then return "No timer" end
    if tc.unlimited or (tonumber(tc.base) or 0) <= 0 then return tr("No timer", "Без таймера") end
    return tostring(tc.label or tc.id or "Custom")
end
Chess.tcResolve = function() return tcResolve(ensure()) end

-- ===== Идентификация устройств (Axis 1 + задел под Axis OS 3) =====
function Chess.getDeviceName()
    if type(getDeviceName) == "function" then
        local ok, n = pcall(getDeviceName)
        if ok and n ~= nil and tostring(n) ~= "" then return tostring(n) end
    end
    if type(deviceName) == "string" and deviceName ~= "" then return deviceName end
    return Chess.computeDeviceName()
end
function Chess.computeDeviceName()
    local label = nil
    pcall(function()
        if type(os.getComputerLabel) == "function" then label = os.getComputerLabel() end
    end)
    if label ~= nil and tostring(label) ~= "" then return tostring(label) end
    local cid = tostring(os.getComputerID())
    if pocket ~= nil then return "Axis-Pocket-" .. cid end
    return "Axis-" .. cid
end
function Chess.deviceInfo()
    local label = nil
    pcall(function()
        if type(os.getComputerLabel) == "function" then label = os.getComputerLabel() end
    end)
    return {
        deviceId = os.getComputerID(),
        deviceName = Chess.getDeviceName(),
        deviceType = (pocket ~= nil) and "pocket" or "pc",
        userName = nil,
        customName = (label ~= nil and tostring(label) ~= "") and tostring(label) or nil,
    }
end
-- Единая подпись устройства: Axis 1 -> Axis-0 / Axis-Pocket-10; OS 3 -> userName/customName
function Chess.formatPeerLabel(peer)
    if type(peer) ~= "table" then return tostring(peer or "?") end
    local src = peer
    if type(peer.from) == "table" then src = peer.from end
    if type(peer.device) == "table" then src = peer.device end
    if type(peer.info) == "table" then src = peer.info end
    local dn = tostring(src.deviceName or ("Axis-" .. tostring(src.deviceId or "?")))
    local un = src.userName
    local cn = src.customName
    local hasUn = type(un) == "string" and un ~= ""
    local hasCn = type(cn) == "string" and cn ~= "" and cn ~= dn
    if hasUn and hasCn then return un .. " (" .. cn .. ")" end
    if hasCn and not hasUn then return cn end
    if hasUn and not hasCn then return dn .. " [" .. un .. "]" end
    return dn
end
function Chess.peerType(peer)
    local src = peer
    if type(peer) == "table" and type(peer.from) == "table" then src = peer.from end
    if type(src) == "table" and src.deviceType == "pocket" then return "Pocket" end
    return "PC"
end

-- ===== Состояние и конфиг =====
local function stRef()
    if type(state) == "table" then
        if type(state.chess) ~= "table" then state.chess = {} end
        return state.chess
    end
    return fallbackState
end

local function loadCfg(st)
    pcall(function()
        if type(fs) ~= "table" or type(fs.exists) ~= "function" or not fs.exists(CFG_PATH) then return end
        local f = fs.open(CFG_PATH, "r")
        if not f then return end
        local raw = f.readAll()
        pcall(function() f.close() end)
        if type(raw) ~= "string" or raw == "" or type(textutils) ~= "table" or not textutils.unserialiseJSON then return end
        local t = textutils.unserialiseJSON(raw)
        if type(t) ~= "table" then return end
        if t.glyphs == "ascii" or t.glyphs == "unicode" then st.glyphs = t.glyphs end
        if type(t.level) == "number" then st.level = clamp(math.floor(t.level), 1, 4) end
        if type(t.tcIdx) == "number" then st.tcIdx = clamp(math.floor(t.tcIdx), 1, #TC_LIST) end
        if type(t.customMin) == "number" then st.customMin = clamp(math.floor(t.customMin), 0, 90) end
        if type(t.customInc) == "number" then st.customInc = clamp(math.floor(t.customInc), 0, 60) end
        if type(t.flip) == "boolean" then st.flip = t.flip end
        if type(t.autoPgn) == "boolean" then st.autoPgn = t.autoPgn end
        if type(t.pastebinKey) == "string" then st.pastebinKey = t.pastebinKey end
        if type(t.pasteUrl) == "string" then st.pasteUrl = t.pasteUrl end
    end)
end
local function saveCfg(st)
    pcall(function()
        if type(fs) ~= "table" or type(textutils) ~= "table" or not textutils.serialiseJSON then return end
        local raw = textutils.serialiseJSON({
            glyphs = st.glyphs, level = st.level, tcIdx = st.tcIdx,
            customMin = st.customMin, customInc = st.customInc, flip = st.flip,
            autoPgn = (st.autoPgn ~= false), pastebinKey = st.pastebinKey or "", pasteUrl = st.pasteUrl or "",
        })
        local f = fs.open(CFG_PATH, "w")
        if not f then return end
        f.write(raw)
        pcall(function() f.close() end)
    end)
end

function ensure()
    local st = stRef()
    if st.inited then return st end
    st.inited = true
    st.screen = st.screen or "menu"
    st.prevScreen = "menu"
    st.glyphs = st.glyphs or "unicode"
    st.flip = st.flip or false
    st.level = st.level or 2
    st.tcIdx = st.tcIdx or 4
    st.customMin = st.customMin or 5
    st.customInc = st.customInc or 3
    st.autoPgn = (st.autoPgn ~= false)
    st.pastebinKey = st.pastebinKey or ""
    st.pasteUrl = st.pasteUrl or ""
    st.saved = nil
    st.savedSel = tonumber(st.savedSel) or 1
    st.savedMsg = st.savedMsg or ""
    st.linkPending = nil
    st.colorChoice = st.colorChoice or "white"
    st.peers = st.peers or {}
    st.peerSel = st.peerSel or 1
    st.invites = st.invites or {}
    st.outgoing = st.outgoing or nil
    st.pendingStart = st.pendingStart or nil
    st.hasModem = false
    st.lobbyMsg = st.lobbyMsg or ""
    st.lobbyMsgErr = st.lobbyMsgErr or false
    st.seq = st.seq or 0
    st.lastPresence = 0
    st.lastNetCheck = 0
    st.peersDirty = true
    loadCfg(st)
    refreshNet(st)
    return st
end
Chess.ensure = ensure

-- ===== Уведомления ОС (toast) =====
local function notifAdd(n)
    if type(pushNotification) == "function" then
        local ok, id = pcall(pushNotification, n)
        if ok and id then return id end
    end
    return n.id
end
local function notifRemove(id)
    if id and type(removeNotification) == "function" then pcall(removeNotification, id) end
end

-- ===== Часы и результат =====
local function winnerName(w)
    if w == "white" then return tr("White", "Белые") end
    if w == "black" then return tr("Black", "Чёрные") end
    return tr("Draw", "Ничья")
end
local function resultText(g)
    local stt, res = g.status, g.result
    if stt == "checkmate" then
        return string.format(tr("Checkmate! %s wins", "Мат! Победа: %s"), winnerName(res))
    elseif stt == "stalemate" then return tr("Stalemate - draw", "Пат - ничья")
    elseif stt == "draw50" then return tr("Draw - 50-move rule", "Ничья - правило 50 ходов")
    elseif stt == "draw_material" then return tr("Draw - insufficient material", "Ничья - недостаток материала")
    elseif stt == "threefold" then return tr("Draw - threefold repetition", "Ничья - троекратное повторение")
    elseif stt == "resigned" then return string.format(tr("%s wins by resignation", "Победа %s (сдача)"), winnerName(res))
    elseif stt == "timeout" then return string.format(tr("%s wins on time", "Победа %s по времени"), winnerName(res))
    elseif stt == "draw_agreed" then return tr("Draw by agreement", "Ничья по согласию")
    elseif stt == "aborted" then return tr("Game aborted (connection lost)", "Партия прервана (связь потеряна)")
    end
    return g.statusMsg or ""
end
Chess.resultText = resultText

-- ===== PGN: формирование и автосохранение в конце партии =====
local function pgnAvailable() return type(PGN) == "table" end

-- Имя файла PGN в 1..maxLines строк (ASCII, ширина width) с префиксом Saved:/PGN:
local function pgnFileLines(g, width, maxLines)
    local name = (g and g.pgnMeta and g.pgnMeta.filename) or "game.pgn"
    local prefix = (g and g.pgnPath) and "Saved: " or "PGN: "
    local s = prefix .. tostring(name)
    width = math.max(8, math.floor(tonumber(width) or 24))
    maxLines = math.max(1, math.floor(tonumber(maxLines) or 2))
    local lines = {}
    while #s > 0 and #lines < maxLines do
        if #s <= width then
            lines[#lines + 1] = s
            s = ""
        elseif #lines == maxLines - 1 then
            lines[#lines + 1] = s:sub(1, width - 1) .. "~"
            s = ""
        else
            lines[#lines + 1] = s:sub(1, width)
            s = s:sub(width + 1)
        end
    end
    if #lines == 0 then lines[1] = prefix .. tostring(name) end
    return lines
end

local function pgnIsErrMsg(msg)
    return msg == "Low disk space" or msg == "No Disk" or msg == "HTTP offline" or msg == "Save failed"
        or msg == "Disk error" or msg == "Pastebin key needed" or msg == "PGN error" or msg == "Read failed"
end

-- Короткая строка статуса PGN для term/Pocket: текст, признак акцента
local function pgnStatusLine(g)
    if g.pgnLink then return "Link: " .. tostring(g.pgnLink), true end
    if g.pgnMsg and g.pgnMsg ~= "" then return tostring(g.pgnMsg), pgnIsErrMsg(g.pgnMsg) end
    if g.pgnPath then return "Saved OK", false end
    if g.pgnMeta then return "Auto-save OFF", false end
    return "", false
end

-- Строка статуса для GPU: полный путь или сообщение
local function pgnGpuStatus(g)
    if g.pgnLink then return "Link: " .. tostring(g.pgnLink), true end
    if g.pgnMsg and g.pgnMsg ~= "" then return tostring(g.pgnMsg), pgnIsErrMsg(g.pgnMsg) end
    if g.pgnPath then return tr("Saved: ", "Сохранено: ") .. tostring(g.pgnPath), false end
    if g.pgnMeta then return tr("Auto-save OFF - press Save", "Автосохранение ВЫКЛ - нажмите Save"), false end
    return "", false
end

-- Разбор имени файла PGN для списка Saved PGN: { строка1 (дата/время/результат), строка2 (игроки) }
local function pgnDisplayInfo(name, size)
    name = tostring(name or "")
    local d, hh, mm, rest = name:match("^(%d%d%d%d%-%d%d%-%d%d)_(%d%d)(%d%d)_(.+)%.pgn$")
    if d and rest then
        -- Lua-паттерны без альтернации: пробуем результаты по очереди
        local w, b, res = rest:match("^(.-)_vs_(.+)_(1%-0)$")
        if not w then w, b, res = rest:match("^(.-)_vs_(.+)_(0%-1)$") end
        if not w then w, b, res = rest:match("^(.-)_vs_(.+)_(draw)$") end
        if w then
            return { d:sub(6) .. " " .. hh .. ":" .. mm .. "  " .. res, w .. " vs " .. b }
        end
    end
    return { name, tostring(tonumber(size) or 0) .. " B" }
end

local function finalizePgn(st, g)
    if not g or g.pgnDone then return end
    g.pgnDone = true
    local prevMeta = g.pgnMeta
    g.pgnText, g.pgnPath, g.pgnLink, g.pgnMsg = nil, nil, nil, nil
    if not pgnAvailable() then g.pgnMeta = nil; return end
    if type(prevMeta) == "table" then g.pgnMeta = prevMeta end
    local ok, text, meta = pcall(PGN.build, g)
    if not ok or type(text) ~= "string" or type(meta) ~= "table" then
        g.pgnMsg = "PGN error"
        return
    end
    g.pgnText, g.pgnMeta = text, meta
    st.saved = nil -- список /downloads/chess обновится при следующем открытии
    if st.autoPgn ~= false then
        local okS, res, code = pcall(PGN.save, text, meta.filename)
        if okS and res == true then
            g.pgnPath = code
        elseif okS and res == false and code == "low_space" then
            g.pgnMsg = "Low disk space"
        else
            g.pgnMsg = "Save failed"
        end
    end
end

local function finishGame(st, g, status, result, forcedText)
    if not g or g.status ~= "playing" and status == nil then return end
    g.status = status
    g.result = result
    g.selected, g.selSq, g.targetMap, g.promoPick = nil, nil, nil, nil
    g.statusMsg = forcedText or nil
    if g.drawNotifId then notifRemove(g.drawNotifId); g.drawNotifId = nil end
    g.drawOfferedBy = nil
    if st.ai and st.ai.game == g then Engine.cancel(st.ai.job); st.ai = nil end
    g.engineStatus = ""
    g.aiDelayUntil = nil
    g.endedAt = nowMs()
    pcall(finalizePgn, st, g)
    st.lastPresence = 0 -- сразу транслируем статус Free
    st.peersDirty = true
    if st.hasModem then pcall(sendPresence, st, false) end
end

local function clockSync(st, g, now)
    if not g then return false end
    if g.unlimited or g.status ~= "playing" then
        g.lastTs = now
        return false
    end
    local elapsed = now - (g.lastTs or now)
    if elapsed < 0 then elapsed = 0 end
    g.lastTs = now
    if elapsed <= 0 then return false end
    if g.turn == 1 then g.whiteMs = g.whiteMs - elapsed else g.blackMs = g.blackMs - elapsed end
    if (g.turn == 1 and g.whiteMs <= 0) or (g.turn == -1 and g.blackMs <= 0) then
        if g.whiteMs < 0 then g.whiteMs = 0 end
        if g.blackMs < 0 then g.blackMs = 0 end
        local winner = (g.turn == 1) and "black" or "white"
        finishGame(st, g, "timeout", winner)
        g.statusMsg = string.format(tr("Time out: %s wins on flag", "Время вышло: победа %s по флагу"), winnerName(winner))
        return true
    end
    return false
end

local function updateGameStatus(st, g)
    if g.status ~= "playing" then return end
    local stt, legal = Core.getStatus(g.pos)
    g.legal = legal or g.legal
    if stt ~= "playing" then
        if stt == "checkmate" then
            finishGame(st, g, "checkmate", (g.pos.side == 1) and "black" or "white")
        else
            finishGame(st, g, stt, "draw")
        end
        return
    end
    if (g.hashCount[g.pos.hash] or 0) >= 3 then
        finishGame(st, g, "threefold", "draw")
    end
end

local function canMoveNow(g)
    if not g or g.status ~= "playing" then return false end
    if g.mode == "net" then return g.net ~= nil and g.turn == g.net.myColor end
    return g.turn == g.humanColor
end

local function applyMove(st, g, m, now, clocksSynced)
    if not clocksSynced then
        clockSync(st, g, now)
        if g.status ~= "playing" then return nil end
    end
    local legal = g.legal
    local text = Core.moveText(g.pos, m, legal)
    local from, to = Core.decode(m)
    local mover = g.turn
    if not g.unlimited then
        if mover == 1 then g.whiteMs = g.whiteMs + g.inc else g.blackMs = g.blackMs + g.inc end
        g.lastTs = now
    end
    Core.makeMove(g.pos, m)
    g.lastMove = { from = from, to = to }
    g.selected, g.selSq, g.targetMap, g.promoPick = nil, nil, nil, nil
    -- SAN сохраняем в историю прямо в момент хода (доска ещё в актуальном состоянии)
    g.history[#g.history + 1] = { text = text, san = text, side = mover, from = from, to = to }
    g.turn = g.pos.side
    g.legal = Core.genLegal(g.pos)
    local h = g.pos.hash
    g.hashCount[h] = (g.hashCount[h] or 0) + 1
    if g.drawOfferedBy then
        g.drawOfferedBy = nil
        if g.drawNotifId then notifRemove(g.drawNotifId); g.drawNotifId = nil end
    end
    updateGameStatus(st, g)
    g.evalWhite = Engine.evalWhite(g.pos)
    g.evalDepth = 0
    return text
end

-- ===== AxisFish (фоновый поиск в корутине) =====
local function startAI(st, g)
    if not g or g.mode ~= "bot" or g.status ~= "playing" or g.turn ~= g.botColor then return end
    if st.ai then Engine.cancel(st.ai.job); st.ai = nil end
    local lv = Engine.LEVELS[st.level] or Engine.LEVELS[2]
    local budget = lv.budget
    -- В пуле/блице урезаем бюджет под контроль времени и остаток часов
    if not g.unlimited then
        local baseCap = budget
        if g.base and g.base > 0 and g.base <= 120000 then baseCap = math.min(baseCap, 700)        -- Bullet 1+0 / 2+1
        elseif g.base and g.base > 0 and g.base <= 300000 then baseCap = math.min(baseCap, 1400) end -- Blitz 3+0..5+0
        budget = math.min(budget, baseCap)
        local rem = (g.botColor == 1) and g.whiteMs or g.blackMs
        local cap = math.floor(rem / 25 + g.inc * 0.7)
        if cap < budget then budget = cap end
        local safe = math.max(15, rem - 90)
        if budget > safe then budget = safe end
    end
    if budget < 20 then budget = 20 end
    g.engineStatus = "AxisFish thinking..."
    local okJ, job = pcall(Engine.newSearch, Core.clonePos(g.pos), st.level, { budget = budget, useBook = true, rng = function() return math.random() end })
    if not okJ or type(job) ~= "table" then
        g.engineStatus = ""
        return
    end
    if job.done then
        g.engineStatus = ""
        st.ai = { job = job, game = g, instant = true }
        return
    end
    st.ai = { job = job, game = g, level = st.level }
    st.ai.lastShownDepth = -1
    st.ai.lastShownNodes = -1
end

local function applyAIMove(st, g, job)
    if not g or g.status ~= "playing" then return end
    local now = nowMs()
    if clockSync(st, g, now) then return end
    local m = Core.findMove(g.legal, job.bestMove % 64, math.floor(job.bestMove / 64) % 64, math.floor(job.bestMove / 4096) % 8)
    if not m then m = g.legal[1] end
    if not m then return end
    applyMove(st, g, m, now, true)
    local scoreWhite = (g.botColor == 1) and (job.score or 0) or -(job.score or 0)
    g.evalWhite = scoreWhite
    g.evalDepth = job.depth or 0
    local lbl, _ = Engine.formatScore(scoreWhite, false)
    g.engineStatus = "AxisFish " .. lbl .. (job.fromBook and tr(" (book)", " (книга)") or (" d" .. tostring(job.fromBook and 0 or (job.depth or 0))))
end

-- ===== Сеть (rednet / modem) =====
local function findModems()
    local out, seen = {}, {}
    local function add(n)
        n = tostring(n or "")
        if n ~= "" and not seen[n] then seen[n] = true; out[#out + 1] = n end
    end
    if type(peripheral) == "table" then
        if type(peripheral.getNames) == "function" then
            local ok, names = pcall(peripheral.getNames)
            if ok and type(names) == "table" then
                for _, n in ipairs(names) do
                    local okT, t = pcall(peripheral.getType, n)
                    if okT and t == "modem" then add(n) end
                end
            end
        end
        for _, side in ipairs({ "back", "left", "right", "top", "bottom", "front" }) do
            local okT, t = pcall(peripheral.getType, side)
            if okT and t == "modem" then add(side) end
        end
    end
    return out
end

function refreshNet(st)
    st = st or ensure()
    local modems = findModems()
    local canRednet = (type(rednet) == "table" and type(rednet.open) == "function")
    if canRednet then
        for _, side in ipairs(modems) do pcall(rednet.open, side) end
    end
    local has = (#modems > 0) and canRednet
    if has and type(rednet.host) == "function" then
        local name = Chess.getDeviceName()
        if not st.hostedOk or st.hostedName ~= name then
            local okH = pcall(rednet.host, PROTO, name)
            st.hostedOk = okH and true or false
            if st.hostedOk then st.hostedName = name end
        end
    end
    local changed = (st.hasModem ~= has)
    st.hasModem = has
    st.modemCount = #modems
    return has, changed
end

function sendPacket(st, id, pkt)
    if type(rednet) ~= "table" or type(rednet.send) ~= "function" then return false end
    if not id or id == os.getComputerID() then return false end
    pkt.proto = PROTO
    pkt.device = Chess.deviceInfo()
    local ok, res = pcall(rednet.send, id, pkt, PROTO)
    return ok and res ~= false and res ~= nil
end
function broadcastPacket(st, pkt)
    if type(rednet) ~= "table" or type(rednet.broadcast) ~= "function" then return false end
    pkt.proto = PROTO
    pkt.device = Chess.deviceInfo()
    local ok, res = pcall(rednet.broadcast, pkt, PROTO)
    return ok and res ~= false
end

function presenceStatus(st)
    local g = st.game
    if g and g.status == "playing" then return "busy" end
    return "free"
end
function sendPresence(st, probe)
    if not st.hasModem then return false end
    st.lastPresence = nowMs()
    return broadcastPacket(st, { type = "HELLO", app = "chess", status = presenceStatus(st), probe = probe == true })
end

function touchPeer(st, id, pkt)
    if type(id) ~= "number" or id == os.getComputerID() then return nil end
    local info = pkt.device
    if type(info) ~= "table" then info = pkt.from end
    if type(info) ~= "table" or info.deviceName == nil then return nil end
    local cur = st.peers[id]
    local status = pkt.status or (cur and cur.status) or "free"
    st.peers[id] = { id = id, info = info, status = status, lastSeen = nowMs(), hostname = pkt.hostname or (cur and cur.hostname) }
    if not cur or cur.status ~= status or tostring(cur.info.deviceName) ~= tostring(info.deviceName) then st.peersDirty = true end
    return st.peers[id]
end

function peerList(st)
    local now = nowMs()
    local list = {}
    for _, p in pairs(st.peers) do
        if p.info and (now - (p.lastSeen or 0)) <= 12000 then list[#list + 1] = p end
    end
    table.sort(list, function(a, b)
        return tostring(Chess.formatPeerLabel(a.info)):lower() < tostring(Chess.formatPeerLabel(b.info)):lower()
    end)
    st.peerList = list
    if (st.peerSel or 1) > #list then st.peerSel = math.max(1, #list) end
    return list
end

function Chess.refreshPeers()
    local st = ensure()
    local has = refreshNet(st)
    if not has then
        st.lobbyMsg = "No Modem"
        st.lobbyMsgErr = true
        return false
    end
    local myId = os.getComputerID()
    local ids = {}
    if type(rednet) == "table" and type(rednet.lookup) == "function" then
        local ok, list = pcall(rednet.lookup, PROTO)
        if ok and type(list) == "table" then
            for _, e in ipairs(list) do
                local eid = type(e) == "table" and tonumber(e.id) or nil
                if eid and eid ~= myId then ids[eid] = true end
            end
        end
    end
    for id, p in pairs(st.peers) do
        if id ~= myId and p.info and (nowMs() - (p.lastSeen or 0)) <= 12000 then ids[id] = true end
    end
    local info = Chess.deviceInfo()
    local status = presenceStatus(st)
    for id in pairs(ids) do
        sendPacket(st, id, { type = "HELLO", app = "chess", status = status, probe = true })
    end
    sendPresence(st, true)
    st.lobbyMsg = tr("Searching for Axis devices...", "Поиск устройств Axis...")
    st.lobbyMsgErr = false
    st.peersDirty = true
    return true
end

local function removeInvite(st, inviteId, keepNotif)
    local inv = st.invites[inviteId]
    if not inv then return false end
    st.invites[inviteId] = nil
    if not keepNotif and inv.notifId then notifRemove(inv.notifId) end
    return true
end
local function clearInvites(st)
    for id, inv in pairs(st.invites) do
        if inv.notifId then notifRemove(inv.notifId) end
        st.invites[id] = nil
    end
end

local function openChessWindow()
    if type(openApp) == "function" then
        local active = nil
        pcall(function() active = state and state.activeWin end)
        if active ~= "chess" then pcall(openApp, "chess") end
    end
end

local function notifyInvite(st, inv, label)
    inv.notifId = "chess_inv_" .. inv.inviteId
    local myColor = (inv.color == "white") and "black" or "white"
    notifAdd({
        id = inv.notifId, app = "chess", tag = "Chess",
        title = tr("Chess invite", "Приглашение в шахматы"),
        lines = {
            label .. " -> " .. tcShort(inv.tc),
            tr("You play ", "Ваш цвет: ") .. winnerName(myColor),
        },
        ttl = 45,
        buttons = {
            { label = "Accept", action = function() Chess.acceptInvite(inv.inviteId) end },
            { label = "Decline", action = function() Chess.declineInvite(inv.inviteId) end },
        },
        onExpire = function()
            if st.invites[inv.inviteId] == inv then removeInvite(st, inv.inviteId, true) end
        end,
    })
end

local function notifyDrawOffer(st, g, label)
    if g.drawNotifId then notifRemove(g.drawNotifId) end
    g.drawNotifId = "chess_draw_" .. tostring((g.net and g.net.gameId) or "g")
    notifAdd({
        id = g.drawNotifId, app = "chess", tag = "Chess",
        title = tr("Draw offer", "Предложение ничьей"),
        lines = { label .. tr(" offers a draw", " предлагает ничью") },
        ttl = 25,
        buttons = {
            { label = "Accept", action = function() Chess.acceptDraw() end },
            { label = "Decline", action = function() Chess.declineDraw() end },
        },
        onExpire = function()
            if g.drawOfferedBy == "opp" then g.drawOfferedBy = nil end
            g.drawNotifId = nil
        end,
    })
end

local function startGameCore(st, opts)
    local old = st.game
    if old and old.drawNotifId then notifRemove(old.drawNotifId) end
    if st.ai then Engine.cancel(st.ai.job); st.ai = nil end
    clearInvites(st)
    st.pendingStart = nil
    local tc = normalizeTc(opts.tc)
    local pos = Core.fenToPos(opts.fen or Core.START_FEN)
    if not pos then pos = Core.fenToPos(Core.START_FEN) end
    local base = tc.unlimited and 0 or (tonumber(tc.base) or 0)
    local inc = tc.unlimited and 0 or (tonumber(tc.inc) or 0)
    local now = nowMs()
    local myId = os.getComputerID()
    local g = {
        mode = opts.mode, pos = pos, startFen = opts.fen or Core.START_FEN,
        whiteMs = base, blackMs = base, base = base, inc = inc, unlimited = tc.unlimited,
        tc = tc, turn = pos.side, lastTs = now, legal = {}, history = {}, hashCount = {},
        status = "playing", result = nil, selSq = nil, targetMap = nil, lastMove = nil, promoPick = nil,
        evalWhite = 0, evalDepth = 0, engineStatus = "", statusMsg = nil,
        level = st.level, botColor = opts.botColor, humanColor = opts.botColor and -opts.botColor or nil,
        net = (opts.mode == "net") and {
            gameId = tostring(opts.gameId), oppId = opts.oppId, oppInfo = opts.oppInfo,
            whiteId = opts.whiteId, blackId = opts.blackId,
            myColor = (myId == opts.whiteId) and 1 or -1,
            lastMoveId = 0, ackMoveId = 0, pending = nil,
        } or nil,
    }
    g.legal = Core.genLegal(pos)
    g.hashCount[pos.hash] = 1
    g.evalWhite = Engine.evalWhite(pos)
    -- Ориентация доски: низ всегда у цвета игрока (для Random/сети — после определения реального цвета)
    local myColor = (g.mode == "net" and g.net) and g.net.myColor or g.humanColor
    g.flipped = (myColor == -1)
    -- Метаданные PGN: White/Black через formatPeerLabel, дата/время — из os.epoch("utc")
    local myLabel = Chess.formatPeerLabel(Chess.deviceInfo())
    -- Для сетевой партии время старта приходит в START-пакете от инициатора — PGN/имя файла совпадают у обоих
    local startedAt = (g.mode == "net" and tonumber(opts.startedAt)) or now
    if g.mode == "bot" then
        local lvL = Engine.LEVELS[st.level] or Engine.LEVELS[2]
        local oppLabel = "AxisFish " .. tostring(lvL.short or ("Lv." .. tostring(lvL.id)))
        g.pgnMeta = {
            event = "Axis 1 vs AxisFish", site = myLabel, startedAt = startedAt,
            white = (g.botColor == 1) and oppLabel or myLabel,
            black = (g.botColor == 1) and myLabel or oppLabel,
        }
    else
        local oppLabel = (type(opts.oppInfo) == "table" and Chess.formatPeerLabel(opts.oppInfo)) or ("Axis-" .. tostring(opts.oppId or "?"))
        local meWhite = (myId == opts.whiteId)
        g.pgnMeta = {
            event = "Axis 1 Chess Match", site = myLabel, startedAt = startedAt,
            white = meWhite and myLabel or oppLabel,
            black = meWhite and oppLabel or myLabel,
        }
    end
    st.game = g
    st.screen = "game"
    st.lobbyMsg = ""
    st.lobbyMsgErr = false
    st.lastPresence = 0
    st.lastClockSec = nil
    if g.mode == "bot" and g.turn == g.botColor then
        g.aiDelayUntil = now + 250
    end
    return g
end

local function historySans(g)
    local out = {}
    local h = g.history or {}
    local lim = math.min(#h, 500)
    for i = 1, lim do out[i] = tostring(h[i].san or h[i].text or "") end
    return out
end

local function sendSync(st, g, toId)
    if not g or g.mode ~= "net" or not g.net then return end
    sendPacket(st, toId or g.net.oppId, {
        type = "SYNC", gameId = g.net.gameId, toId = toId or g.net.oppId,
        fen = Core.posToFen(g.pos), whiteMs = math.max(0, math.floor(g.whiteMs)), blackMs = math.max(0, math.floor(g.blackMs)),
        lastMoveId = g.net.lastMoveId, lastFrom = g.lastMove and g.lastMove.from or nil, lastTo = g.lastMove and g.lastMove.to or nil,
        hist = historySans(g),
    })
end

local function sendStart(st, out)
    local g = st.game
    if not g or g.mode ~= "net" or not g.net then return end
    sendPacket(st, out.toId, {
        type = "START", inviteId = out.inviteId, toId = out.toId, fen = g.startFen,
        whiteId = g.net.whiteId, blackId = g.net.blackId, tc = out.tcD,
        whiteMs = g.whiteMs, blackMs = g.blackMs,
        startedAt = (g.pgnMeta and g.pgnMeta.startedAt) or nowMs(),
    })
    out.lastStartSent = nowMs()
    out.startTries = (out.startTries or 0) + 1
end

local function adoptFen(st, g, fen, from, to, now, moveId, pkt)
    local np = Core.fenToPos(fen)
    if not np then return false end
    g.pos = np
    g.legal = Core.genLegal(np)
    g.turn = np.side
    g.selSq, g.targetMap, g.promoPick = nil, nil, nil
    if from and to and from >= 0 and to >= 0 and to < 64 then g.lastMove = { from = from, to = to }
    elseif pkt and pkt.lastFrom and pkt.lastTo then g.lastMove = { from = pkt.lastFrom, to = pkt.lastTo } end
    if g.net then
        if moveId then g.net.lastMoveId = tonumber(moveId) or g.net.lastMoveId or 0 end
        g.net.pending = nil -- принятая позиция источника истины отменяет наши неподтверждённые ходы
    end
    if pkt then
        if tonumber(pkt.whiteMs) then g.whiteMs = math.max(0, tonumber(pkt.whiteMs)) end
        if tonumber(pkt.blackMs) then g.blackMs = math.max(0, tonumber(pkt.blackMs)) end
    end
    g.lastTs = now
    g.hashCount = { [np.hash] = 1 }
    if type(pkt) == "table" and type(pkt.hist) == "table" and #pkt.hist > 0 then
        -- История SAN от источника истины (белых) — чтобы PGN совпадал на обоих устройствах
        local firstSide = (g.startFen or Core.START_FEN):match(" b ") and -1 or 1
        local nh = {}
        for i = 1, #pkt.hist do
            local s = tostring(pkt.hist[i])
            nh[i] = { text = s, san = s, side = (i % 2 == 1) and firstSide or -firstSide }
        end
        g.history = nh
    else
        g.history[#g.history + 1] = { text = (from and from >= 0) and (Core.sqName(from) .. "-" .. Core.sqName(to)) or "...", side = -g.turn }
    end
    g.evalWhite = Engine.evalWhite(np)
    updateGameStatus(st, g)
    return true
end

local handlePacket -- forward

local function handleMovePacket(st, senderId, pkt, peer)
    local g = st.game
    if not g or g.mode ~= "net" or not g.net then return false end
    if g.net.oppId ~= senderId then return false end
    if tostring(pkt.gameId or "") ~= g.net.gameId then return false end
    local moveId = tonumber(pkt.moveId) or 0
    local function ack()
        sendPacket(st, senderId, { type = "ACK", ackType = "MOVE", gameId = g.net.gameId, moveId = moveId, toId = senderId })
    end
    if st.outgoing and st.outgoing.status == "starting" then st.outgoing.startAcked = true end
    if moveId <= g.net.lastMoveId then ack(); return false end -- дубль
    if g.status ~= "playing" then ack(); return false end
    if moveId > g.net.lastMoveId + 1 then
        sendPacket(st, senderId, { type = "SYNC_REQ", gameId = g.net.gameId, toId = senderId })
        return false
    end
    local now = nowMs()
    local senderColor = (g.net.myColor == 1) and -1 or 1
    if g.turn ~= senderColor then
        if g.net.myColor == 1 then sendSync(st, g, senderId)
        else sendPacket(st, senderId, { type = "SYNC_REQ", gameId = g.net.gameId, toId = senderId }) end
        return false
    end
    local from = tonumber(pkt.from) or -1
    local to = tonumber(pkt.to) or -1
    local promo = tonumber(pkt.promo) or 0
    if clockSync(st, g, now) then return true end
    local m = Core.findMove(g.legal, from, to, promo)
    if m then
        if tonumber(pkt.whiteMs) then g.whiteMs = math.max(0, tonumber(pkt.whiteMs)) end
        if tonumber(pkt.blackMs) then g.blackMs = math.max(0, tonumber(pkt.blackMs)) end
        g.lastTs = now
        g.net.lastMoveId = moveId
        applyMove(st, g, m, now, true)
        -- Белые — источник истины: если чёрные прислали FEN, разошедшийся с нашим, сразу шлём SYNC
        if senderColor == -1 and type(pkt.fen) == "string" and pkt.fen ~= Core.posToFen(g.pos) then
            sendSync(st, g, senderId)
        end
        ack()
        return true
    end
    -- Рассинхрон: белые — источник истины
    if senderColor == 1 and type(pkt.fen) == "string" then
        if adoptFen(st, g, pkt.fen, from, to, now, moveId, pkt) then
            ack()
            return true
        end
    end
    if g.net.myColor == 1 then sendSync(st, g, senderId) end
    return false
end

handlePacket = function(st, senderId, pkt)
    local myId = os.getComputerID()
    local t = pkt.type
    if type(t) ~= "string" then return false end
    local changed = false
    local peer = touchPeer(st, senderId, pkt)
    peer = peer or st.peers[senderId]
    local label = (type(pkt.device) == "table" and Chess.formatPeerLabel(pkt.device)) or ("Axis-" .. tostring(senderId))
    if t == "HELLO" then
        if pkt.probe == true and senderId ~= myId then
            sendPacket(st, senderId, { type = "HELLO", app = "chess", status = presenceStatus(st) })
        end
        return true
    elseif t == "INVITE" then
        if tonumber(pkt.toId) ~= myId or senderId == myId then return false end
        if st.game and st.game.status == "playing" then
            sendPacket(st, senderId, { type = "DECLINE", inviteId = pkt.inviteId, toId = senderId, reason = "busy" })
            return false
        end
        for id, old in pairs(st.invites) do
            if old.fromId == senderId then removeInvite(st, id, false) end
        end
        local inviteId = tostring(pkt.inviteId or (tostring(senderId) .. "-" .. tostring(nowMs())))
        local inv = {
            inviteId = inviteId, fromId = senderId, from = pkt.device,
            tc = normalizeTc(pkt.tc), color = (pkt.color == "black") and "black" or "white",
            receivedAt = nowMs(),
        }
        st.invites[inviteId] = inv
        notifyInvite(st, inv, label)
        return true
    elseif t == "CANCEL_INVITE" then
        local invId = tostring(pkt.inviteId or "")
        if st.invites[invId] then removeInvite(st, invId, false); changed = true end
        if st.outgoing and st.outgoing.inviteId == invId then st.outgoing = nil; changed = true end
        return changed
    elseif t == "ACCEPT" then
        local out = st.outgoing
        if not out or out.toId ~= senderId or tostring(pkt.inviteId) ~= out.inviteId then return false end
        local tcD = out.tcD
        local whiteId = (out.color == "white") and myId or senderId
        local blackId = (out.color == "white") and senderId or myId
        local gameId = out.inviteId
        out.status = "starting"
        out.gameId = gameId
        out.startedAt = nowMs()
        out.startTries = 0
        out.startAcked = false
        startGameCore(st, { mode = "net", gameId = gameId, tc = tcD, fen = Core.START_FEN, whiteId = whiteId, blackId = blackId, oppId = senderId, oppInfo = pkt.device })
        out.lastStartSent = 0
        sendStart(st, out)
        openChessWindow()
        return true
    elseif t == "DECLINE" then
        local out = st.outgoing
        if out and out.toId == senderId and out.status == "waiting" and (pkt.inviteId == nil or tostring(pkt.inviteId) == out.inviteId) then
            st.outgoing = nil
            if pkt.reason == "busy" then
                st.lobbyMsg = string.format(tr("%s is busy", "%s занят"), label)
            else
                st.lobbyMsg = string.format(tr("%s declined the invite", "%s отклонил приглашение"), label)
            end
            st.lobbyMsgErr = true
            return true
        end
        local invId = tostring(pkt.inviteId or "")
        if st.pendingStart and st.pendingStart.inviteId == invId and st.pendingStart.fromId == senderId then
            st.pendingStart = nil
            st.lobbyMsg = tr("Invite cancelled", "Приглашение отменено")
            st.lobbyMsgErr = true
            return true
        end
        return false
    elseif t == "START" then
        local gameId = tostring(pkt.inviteId or "")
        local g = st.game
        if g and g.mode == "net" and g.net and g.net.gameId == gameId and g.net.oppId == senderId then
            sendPacket(st, senderId, { type = "ACK", ackType = "START", inviteId = gameId, toId = senderId })
            return false
        end
        local ps = st.pendingStart
        if not ps or ps.inviteId ~= gameId or ps.fromId ~= senderId then return false end
        local whiteId = tonumber(pkt.whiteId) or ps.whiteId
        local blackId = tonumber(pkt.blackId) or ps.blackId
        if myId ~= whiteId and myId ~= blackId then return false end
        local tcD = normalizeTc(pkt.tc or ps.tc)
        local fen = type(pkt.fen) == "string" and pkt.fen or Core.START_FEN
        sendPacket(st, senderId, { type = "ACK", ackType = "START", inviteId = gameId, toId = senderId })
        startGameCore(st, { mode = "net", gameId = gameId, tc = tcD, fen = fen, whiteId = whiteId, blackId = blackId, oppId = senderId, oppInfo = pkt.device or ps.from, startedAt = tonumber(pkt.startedAt) })
        openChessWindow()
        return true
    elseif t == "ACK" then
        if pkt.ackType == "START" then
            if st.outgoing and st.outgoing.inviteId == tostring(pkt.inviteId) then st.outgoing.startAcked = true end
            return false
        end
        local g = st.game
        if g and g.mode == "net" and g.net and g.net.pending and tonumber(pkt.moveId) and tonumber(pkt.moveId) >= g.net.pending.pkt.moveId then
            g.net.pending = nil
            g.net.ackMoveId = tonumber(pkt.moveId)
            return true
        end
        return false
    elseif t == "MOVE" then
        return handleMovePacket(st, senderId, pkt, peer)
    elseif t == "SYNC" then
        local g = st.game
        if not g or g.mode ~= "net" or not g.net or g.net.oppId ~= senderId then return false end
        if tostring(pkt.gameId or "") ~= g.net.gameId then return false end
        local senderColor = (g.net.myColor == 1) and -1 or 1
        if senderColor ~= 1 then return false end -- SYNC принимаем только от белых (источник истины)
        local now = nowMs()
        if type(pkt.fen) == "string" and adoptFen(st, g, pkt.fen, tonumber(pkt.lastFrom), tonumber(pkt.lastTo), now, tonumber(pkt.lastMoveId) or g.net.lastMoveId, pkt) then
            g.statusMsg = tr("Position synced with White", "Позиция синхронизирована с белыми")
            return true
        end
        return false
    elseif t == "SYNC_REQ" then
        local g = st.game
        if not g or g.mode ~= "net" or not g.net or g.net.oppId ~= senderId then return false end
        if g.net.myColor == 1 then sendSync(st, g, senderId) end
        return false
    elseif t == "RESIGN" then
        local g = st.game
        if g and g.mode == "net" and g.net and g.net.oppId == senderId and g.net.gameId == tostring(pkt.gameId or "") then
            if g.status == "playing" then
                local myColor = g.net.myColor
                finishGame(st, g, "resigned", (myColor == 1) and "white" or "black")
                g.statusMsg = string.format(tr("%s resigned - you win!", "%s сдался - вы победили!"), label)
                openChessWindow()
                return true
            end
        end
        return false
    elseif t == "DRAW_OFFER" then
        local g = st.game
        if g and g.mode == "net" and g.net and g.net.oppId == senderId and g.net.gameId == tostring(pkt.gameId or "") and g.status == "playing" then
            g.drawOfferedBy = "opp"
            notifyDrawOffer(st, g, label)
            openChessWindow()
            return true
        end
        return false
    elseif t == "DRAW_ACCEPT" then
        local g = st.game
        if g and g.mode == "net" and g.net and g.net.oppId == senderId and g.net.gameId == tostring(pkt.gameId or "") and g.status == "playing" then
            finishGame(st, g, "draw_agreed", "draw")
            return true
        end
        return false
    elseif t == "DRAW_DECLINE" then
        local g = st.game
        if g and g.mode == "net" and g.net and g.net.oppId == senderId and g.net.gameId == tostring(pkt.gameId or "") then
            if g.drawOfferedBy == "me" then
                g.drawOfferedBy = nil
                g.statusMsg = tr("Draw offer declined", "Ничья отклонена")
                return true
            end
        end
        return false
    end
    return false
end

-- ===== Публичные действия =====
function Chess.onRednet(senderId, msg, protocol)
    if protocol ~= nil and protocol ~= PROTO then return false end
    if type(msg) ~= "table" or type(msg.type) ~= "string" then return false end
    local st = ensure()
    local ok, res = pcall(handlePacket, st, tonumber(senderId), msg)
    if not ok then
        Chess.lastError = tostring(res)
        return false
    end
    if res then
        st.needsRedraw = true
        return true
    end
    return false
end

function Chess.onPeripheral()
    local st = ensure()
    local _, changed = refreshNet(st)
    st.lastNetCheck = nowMs()
    if not st.hasModem then
        if st.game and st.game.mode == "net" and st.game.status == "playing" then
            local g = st.game
            finishGame(st, g, "aborted", nil)
            st.game = nil
            st.statusLine = tr("Connection lost", "Связь потеряна")
            st.lobbyMsg = st.statusLine
            st.lobbyMsgErr = true
            st.screen = "menu"
            changed = true
        end
        if st.outgoing then st.outgoing = nil; changed = true end
        if st.pendingStart then st.pendingStart = nil; changed = true end
    end
    return changed
end

function Chess.sendInvite(peerId)
    local st = ensure()
    if st.game and st.game.status == "playing" then
        st.lobbyMsg = tr("Finish the current game first", "Сначала завершите текущую партию")
        st.lobbyMsgErr = true
        return false
    end
    if not refreshNet(st) then
        st.lobbyMsg = "No Modem"
        st.lobbyMsgErr = true
        return false
    end
    local list = peerList(st)
    local peer = peerId and st.peers[peerId] or list[clamp(st.peerSel or 1, 1, math.max(1, #list))]
    if not peer or not peer.info then
        st.lobbyMsg = tr("No device selected", "Устройство не выбрано")
        st.lobbyMsgErr = true
        return false
    end
    if (nowMs() - (peer.lastSeen or 0)) > 12000 then
        st.lobbyMsg = tr("Device is offline", "Устройство не в сети")
        st.lobbyMsgErr = true
        return false
    end
    -- Статус Busy не блокирует отправку: получатель сам ответит DECLINE(reason="busy"),
    -- если кэш статуса устарел (например, партия только что закончилась).
    local tcD = tcResolve(st)
    local myColor = st.colorChoice
    if myColor == "random" then myColor = (math.random(1, 2) == 1) and "white" or "black" end
    st.seq = (st.seq or 0) + 1
    local inviteId = tostring(os.getComputerID()) .. "-" .. tostring(nowMs()) .. "-" .. tostring(st.seq)
    st.outgoing = { inviteId = inviteId, toId = peer.id, toInfo = peer.info, tcD = tcD, color = myColor, sentAt = nowMs(), status = "waiting" }
    sendPacket(st, peer.id, { type = "INVITE", inviteId = inviteId, toId = peer.id, tc = tcD, color = myColor })
    st.lobbyMsg = string.format(tr("Invite sent to %s", "Приглашение отправлено: %s"), Chess.formatPeerLabel(peer.info))
    st.lobbyMsgErr = false
    return true
end

function Chess.cancelInvite()
    local st = ensure()
    local out = st.outgoing
    if not out then return false end
    if out.status == "waiting" then
        sendPacket(st, out.toId, { type = "CANCEL_INVITE", inviteId = out.inviteId, toId = out.toId })
        st.outgoing = nil
        st.lobbyMsg = tr("Invite cancelled", "Приглашение отменено")
        st.lobbyMsgErr = false
        return true
    end
    return false
end

function Chess.acceptInvite(inviteId)
    local st = ensure()
    local id = tostring(inviteId or "")
    local inv = st.invites[id]
    if not inv then return false end
    removeInvite(st, id, false)
    if not refreshNet(st) then
        st.lobbyMsg = "No Modem"
        st.lobbyMsgErr = true
        return false
    end
    if st.game and st.game.status == "playing" then
        sendPacket(st, inv.fromId, { type = "DECLINE", inviteId = inv.inviteId, toId = inv.fromId, reason = "busy" })
        return false
    end
    if st.outgoing then
        if st.outgoing.status == "waiting" then
            sendPacket(st, st.outgoing.toId, { type = "CANCEL_INVITE", inviteId = st.outgoing.inviteId, toId = st.outgoing.toId })
        end
        st.outgoing = nil
    end
    local myId = os.getComputerID()
    local myColor = (inv.color == "white") and "black" or "white"
    local whiteId = (myColor == "white") and myId or inv.fromId
    local blackId = (myColor == "white") and inv.fromId or myId
    st.pendingStart = {
        inviteId = inv.inviteId, fromId = inv.fromId, from = inv.from, tc = inv.tc,
        myColor = (myColor == "white") and 1 or -1, whiteId = whiteId, blackId = blackId, at = nowMs(),
    }
    sendPacket(st, inv.fromId, { type = "ACCEPT", inviteId = inv.inviteId, toId = inv.fromId, fen = Core.START_FEN, whiteId = whiteId, blackId = blackId, tc = inv.tc })
    st.lobbyMsg = tr("Starting...", "Запуск...")
    st.lobbyMsgErr = false
    if st.screen ~= "game" then st.screen = "net" end
    openChessWindow()
    return true
end

function Chess.declineInvite(inviteId)
    local st = ensure()
    local id = tostring(inviteId or "")
    local inv = st.invites[id]
    removeInvite(st, id, false)
    if inv and refreshNet(st) then
        sendPacket(st, inv.fromId, { type = "DECLINE", inviteId = inv.inviteId, toId = inv.fromId })
    end
    return true
end

function Chess.resign()
    local st = ensure()
    local g = st.game
    if not g or g.status ~= "playing" then return false end
    if g.mode == "net" and g.net then
        sendPacket(st, g.net.oppId, { type = "RESIGN", gameId = g.net.gameId, toId = g.net.oppId })
        finishGame(st, g, "resigned", (g.net.myColor == 1) and "black" or "white")
    else
        -- в игре против AxisFish сдаётся всегда человек (его цвет = humanColor)
        finishGame(st, g, "resigned", (g.humanColor == 1) and "black" or "white")
    end
    return true
end

function Chess.offerDraw()
    local st = ensure()
    local g = st.game
    if not g or g.status ~= "playing" then return false end
    if g.drawOfferedBy == "me" or g.drawOfferedBy == "opp" then return false end
    if g.mode == "net" and g.net then
        sendPacket(st, g.net.oppId, { type = "DRAW_OFFER", gameId = g.net.gameId, toId = g.net.oppId })
        g.drawOfferedBy = "me"
        g.statusMsg = tr("Draw offered...", "Предложение ничьей отправлено...")
    else
        -- AxisFish принимает ничью, только если уступает по оценке
        local botScore = (g.botColor == 1) and g.evalWhite or -g.evalWhite
        if botScore <= -120 then
            finishGame(st, g, "draw_agreed", "draw")
        else
            g.statusMsg = tr("AxisFish declines the draw", "AxisFish отклонил ничью")
        end
    end
    return true
end

function Chess.acceptDraw()
    local st = ensure()
    local g = st.game
    if not g or g.status ~= "playing" or g.drawOfferedBy ~= "opp" then return false end
    if g.drawNotifId then notifRemove(g.drawNotifId); g.drawNotifId = nil end
    if g.mode == "net" and g.net then
        sendPacket(st, g.net.oppId, { type = "DRAW_ACCEPT", gameId = g.net.gameId, toId = g.net.oppId })
    end
    finishGame(st, g, "draw_agreed", "draw")
    return true
end

function Chess.declineDraw()
    local st = ensure()
    local g = st.game
    if not g or g.status ~= "playing" or g.drawOfferedBy ~= "opp" then return false end
    if g.drawNotifId then notifRemove(g.drawNotifId); g.drawNotifId = nil end
    g.drawOfferedBy = nil
    if g.mode == "net" and g.net then
        sendPacket(st, g.net.oppId, { type = "DRAW_DECLINE", gameId = g.net.gameId, toId = g.net.oppId })
    end
    g.statusMsg = tr("Draw offer declined", "Ничья отклонена")
    return true
end

function Chess.setGlyphs(mode)
    local st = ensure()
    st.glyphs = (mode == "ascii") and "ascii" or "unicode"
    saveCfg(st)
    return st.glyphs
end
function Chess.toggleGlyphs()
    local st = ensure()
    return Chess.setGlyphs(st.glyphs == "ascii" and "unicode" or "ascii")
end
-- Ручной переворот текущей партии (по умолчанию низ доски — всегда цвет игрока)
function Chess.toggleBoardFlip()
    local st = ensure()
    local g = st.game
    if not g then return false end
    g.flipped = not (g.flipped == true)
    return g.flipped
end
function Chess.toggleFlip() return Chess.toggleBoardFlip() end

-- ===== PGN: настройки, экспорт, дискета, Pastebin, список Saved PGN =====
function Chess.setAutoPgn(on)
    local st = ensure()
    st.autoPgn = on == true
    saveCfg(st)
    return st.autoPgn
end
function Chess.toggleAutoPgn()
    local st = ensure()
    return Chess.setAutoPgn(st.autoPgn == false)
end
-- Настройка Pastebin для [Link]: ключ api_dev_key и (опционально) свой URL
function Chess.configureLink(key, url)
    local st = ensure()
    if type(key) == "string" then st.pastebinKey = key end
    if type(url) == "string" and url ~= "" then st.pasteUrl = url end
    saveCfg(st)
    return true
end

local function openTextInNotes(text)
    if type(state) == "table" then state.noteText = tostring(text or "") end
    if type(openApp) == "function" then pcall(openApp, "notes") end
end

function Chess.pgnSave()
    local st = ensure()
    local g = st.game
    if not g or type(g.pgnText) ~= "string" or not pgnAvailable() then return false end
    local okS, res, code = pcall(PGN.save, g.pgnText, (g.pgnMeta and g.pgnMeta.filename) or "game.pgn")
    if okS and res == true then
        g.pgnPath = code
        g.pgnMsg = nil
        st.saved = nil
    elseif okS and res == false and code == "low_space" then
        g.pgnMsg = "Low disk space"
    else
        g.pgnMsg = "Save failed"
    end
    st.needsRedraw = true
    return true
end

function Chess.pgnOpen()
    local g = ensure().game
    if not g or type(g.pgnText) ~= "string" then return false end
    openTextInNotes(g.pgnText)
    return true
end

function Chess.pgnToDisk()
    local st = ensure()
    local g = st.game
    if not g or type(g.pgnText) ~= "string" or not pgnAvailable() then return false end
    local okD, res, code = pcall(PGN.toDisk, g.pgnText, (g.pgnMeta and g.pgnMeta.filename) or "game.pgn")
    if okD and res == true then
        g.pgnMsg = tr("Copied: ", "Скопировано: ") .. tostring(code)
    elseif okD and res == false and code == "no_disk" then
        g.pgnMsg = "No Disk"
    elseif okD and res == false and code == "low_space" then
        g.pgnMsg = "Low disk space"
    else
        g.pgnMsg = "Disk error"
    end
    st.needsRedraw = true
    return true
end

function Chess.pgnLink()
    local st = ensure()
    local g = st.game
    if not g or type(g.pgnText) ~= "string" or not pgnAvailable() then return false end
    if st.linkPending then g.pgnMsg = tr("Uploading...", "Отправка..."); return false end
    if type(http) ~= "table" or type(http.request) ~= "function" then
        g.pgnMsg = "HTTP offline"
        return false
    end
    local url, body, headers = PGN.pasteRequest(g.pgnText, (g.pgnMeta and g.pgnMeta.filename) or "game.pgn", st.pastebinKey, st.pasteUrl)
    local ok, res = pcall(http.request, url, body, headers)
    if not ok or res == false or res == nil then
        g.pgnMsg = "HTTP offline"
        return false
    end
    st.linkPending = { url = url, game = g, at = nowMs() }
    g.pgnMsg = tr("Uploading...", "Отправка...")
    st.needsRedraw = true
    return true
end

-- Асинхронный ответ HTTP (вызывается из главного цикла ОС на http_success/http_failure)
function Chess.onHttp(event, url, a, b)
    local st = stRef()
    local lp = st.linkPending
    if not lp or url ~= lp.url then return false end
    if event == "http_check" then return true end
    st.linkPending = nil
    local g = lp.game
    local handle = (event == "http_success") and a or b
    if event == "http_success" then
        local body = ""
        if type(handle) == "table" then
            local okR, data = pcall(function()
                if type(handle.readAll) == "function" then return handle.readAll() end
                if type(handle.read) == "function" then return handle.read(4096) end
                return nil
            end)
            pcall(function() if type(handle.close) == "function" then handle.close() end end)
            if okR and type(data) == "string" then body = data end
        elseif type(a) == "string" then
            body = a
        end
        local link, err = nil, "HTTP offline"
        if pgnAvailable() then link, err = PGN.parsePasteResponse(body) end
        if g then
            if link then
                g.pgnLink = link
                g.pgnMsg = nil
            else
                g.pgnMsg = err or "HTTP offline"
            end
        end
    else
        if type(handle) == "table" then
            pcall(function() if type(handle.close) == "function" then handle.close() end end)
        end
        if g then g.pgnMsg = "HTTP offline" end
    end
    st.needsRedraw = true
    return true
end

function Chess.refreshSaved()
    local st = ensure()
    if pgnAvailable() then
        local ok, list = pcall(PGN.listFiles)
        st.saved = (ok and type(list) == "table") and list or {}
    else
        st.saved = {}
    end
    local n = #(st.saved or {})
    st.savedSel = clamp(tonumber(st.savedSel) or 1, 1, math.max(1, n))
    return st.saved
end
function Chess.openSavedScreen()
    local st = ensure()
    local cur = st.screen or "menu"
    st.prevScreen = (cur == "saved") and (st.prevScreen or "menu") or cur
    st.screen = "saved"
    st.savedMsg = ""
    st.savedSel = 1
    st.saved = nil
    Chess.refreshSaved()
    return true
end
function Chess.savedOpen(path)
    local st = ensure()
    if not (pgnAvailable() and path) then return false end
    local txt = PGN.read(path)
    if type(txt) ~= "string" then st.savedMsg = tr("Read failed", "Ошибка чтения"); return false end
    openTextInNotes(txt)
    return true
end
function Chess.savedToDisk(path)
    local st = ensure()
    if not (pgnAvailable() and path) then return false end
    local txt = PGN.read(path)
    if type(txt) ~= "string" then st.savedMsg = tr("Read failed", "Ошибка чтения"); return false end
    local name = tostring(path):match("([^/]+)$") or "game.pgn"
    local ok, res, code = pcall(PGN.toDisk, txt, name)
    if ok and res == true then
        st.savedMsg = tr("Copied: ", "Скопировано: ") .. tostring(code)
    elseif ok and res == false and code == "no_disk" then
        st.savedMsg = "No Disk"
    elseif ok and res == false and code == "low_space" then
        st.savedMsg = "Low disk space"
    else
        st.savedMsg = "Disk error"
    end
    return true
end
function Chess.savedDelete(path)
    local st = ensure()
    if not (pgnAvailable() and path) then return false end
    if PGN.delete(path) then
        st.saved = nil
        st.savedMsg = tr("Deleted", "Удалено")
        return true
    end
    st.savedMsg = tr("Delete failed", "Не удалось удалить")
    return false
end

-- Выбор клетки на доске
local function onSquareClick(st, sq)
    local g = st.game
    if not g or g.status ~= "playing" or g.promoPick then return end
    if not canMoveNow(g) then return end
    if g.selSq ~= nil and g.targetMap then
        local moves = g.targetMap[sq]
        if moves and #moves > 0 then
            if #moves > 1 then
                g.promoPick = { sq = sq, moves = moves }
                g.statusMsg = tr("Choose promotion: Q R B N", "Выберите превращение: Ф Л С К")
            else
                Chess.playerMove(moves[1])
            end
            return
        end
    end
    local p = g.pos.b[sq]
    if p ~= 0 and ((p <= 6) == (g.turn == 1)) then
        g.selSq = sq
        g.targetMap = {}
        for i = 1, #g.legal do
            local m = g.legal[i]
            if m % 64 == sq then
                local to = math.floor(m / 64) % 64
                if to ~= sq then
                    local list = g.targetMap[to]
                    if not list then list = {}; g.targetMap[to] = list end
                    list[#list + 1] = m
                end
            end
        end
    else
        g.selSq, g.targetMap = nil, nil
    end
end

function Chess.playerMove(m)
    local st = ensure()
    local g = st.game
    if not g or g.status ~= "playing" or not canMoveNow(g) then return false end
    local now = nowMs()
    if clockSync(st, g, now) then return false end
    if g.mode == "net" and g.net then
        if g.net.pending then return false end -- ждём ACK предыдущего хода
        local from, to, promo = Core.decode(m)
        g.net.lastMoveId = (g.net.lastMoveId or 0) + 1
        local moveId = g.net.lastMoveId
        local sanText = applyMove(st, g, m, now, true)
        local pkt = {
            type = "MOVE", gameId = g.net.gameId, toId = g.net.oppId, moveId = moveId,
            from = from, to = to, promo = promo, fen = Core.posToFen(g.pos),
            whiteMs = math.max(0, math.floor(g.whiteMs)), blackMs = math.max(0, math.floor(g.blackMs)),
            san = sanText, hist = historySans(g),
        }
        sendPacket(st, g.net.oppId, pkt)
        g.net.pending = { pkt = pkt, sentAt = now, tries = 1 }
        g.statusMsg = nil
    else
        applyMove(st, g, m, now, true)
        if g.status == "playing" and g.mode == "bot" then
            g.aiDelayUntil = now + 200
        end
    end
    return true
end

function Chess.choosePromotion(promoType)
    local st = ensure()
    local g = st.game
    if not g or not g.promoPick then return false end
    local pick = g.promoPick
    g.promoPick = nil
    for i = 1, #pick.moves do
        local m = pick.moves[i]
        if math.floor(m / 4096) % 8 == promoType then
            return Chess.playerMove(m)
        end
    end
    return false
end

-- ===== Главный тик (фоновый сервис лобби + часы + AI + ретрансмиссия) =====
function Chess.needsFastTick()
    local st = stRef()
    return st.ai ~= nil
end

function Chess.tick()
    local st = ensure()
    local now = nowMs()
    local changed = st.needsRedraw == true
    st.needsRedraw = false
    local g = st.game

    -- 1) Часы и флаг
    if g and g.status == "playing" then
        if clockSync(st, g, now) then changed = true end
        if not g.unlimited then
            local sec = math.floor(math.max(0, math.min(g.whiteMs, g.blackMs)) / 1000)
            if sec ~= st.lastClockSec then st.lastClockSec = sec; changed = true end
        end
        -- Таймер хода бота (небольшая задержка после хода игрока)
        if g.mode == "bot" and g.turn == g.botColor and not st.ai and g.aiDelayUntil and now >= g.aiDelayUntil then
            g.aiDelayUntil = nil
            startAI(st, g)
            changed = true
        end
    end

    -- 2) AxisFish: продвижение корутины поиска
    if st.ai then
        local job = st.ai.job
        local game = st.ai.game
        if st.ai.instant then
            st.ai = nil
            applyAIMove(st, game, job)
            changed = true
        else
            local okStep, res = pcall(Engine.step, job, 12)
            if not okStep then res = "error" end
            if res == "error" then
                -- Сбой поиска не должен ронять ОС: делаем первый легальный ход
                st.ai = nil
                if game then game.engineStatus = "" end
                applyAIMove(st, game, job)
                changed = true
            elseif res ~= "done" then
                local ds = "AxisFish thinking..."
                local cd = job.curDepth or 0
                if cd > 0 then ds = ds .. " d" .. tostring(cd) end
                if game and game.engineStatus ~= ds then game.engineStatus = ds end
                -- Перерисовка не чаще ~4 раз/с (или при смене глубины), чтобы не тормозить поиск и UI
                if st.ai.lastShownDepth ~= cd or (now - (st.ai.lastShownAt or 0)) >= 250 then
                    st.ai.lastShownDepth = cd
                    st.ai.lastShownAt = now
                    changed = true
                end
            else
                st.ai = nil
                if game then game.engineStatus = "" end
                applyAIMove(st, game, job)
                changed = true
            end
        end
    elseif g and g.status == "playing" and g.mode == "bot" and g.turn == g.botColor and not g.aiDelayUntil then
        startAI(st, g)
        changed = true
    end

    -- 2.5) Таймаут асинхронного HTTP-запроса (Pastebin / Link)
    if st.linkPending and now - (st.linkPending.at or 0) > 15000 then
        local pg = st.linkPending.game
        st.linkPending = nil
        if pg then pg.pgnMsg = "HTTP offline" end
        changed = true
    end

    -- 3) Сетевой сервис
    if now - (st.lastNetCheck or 0) >= 1000 then
        st.lastNetCheck = now
        local had = st.hasModem
        local has, ch = refreshNet(st)
        if had ~= has then
            changed = true
            if not has then Chess.onPeripheral() end
        end
    end
    if st.hasModem then
        if now - (st.lastPresence or 0) >= 4000 then
            sendPresence(st, false)
        end
        -- чистка офлайн-устройств
        for id, p in pairs(st.peers) do
            if now - (p.lastSeen or 0) > 12000 then
                st.peers[id] = nil
                st.peersDirty = true
                changed = true
            end
        end
        -- исходящее приглашение
        local out = st.outgoing
        if out then
            if out.status == "waiting" then
                if now - out.sentAt > 35000 then
                    sendPacket(st, out.toId, { type = "CANCEL_INVITE", inviteId = out.inviteId, toId = out.toId })
                    st.outgoing = nil
                    st.lobbyMsg = tr("Invite timed out", "Приглашение истекло")
                    st.lobbyMsgErr = true
                    changed = true
                end
            elseif out.status == "starting" then
                if not st.game or st.game.mode ~= "net" then
                    st.outgoing = nil
                    changed = true
                elseif st.game.status ~= "playing" or out.startAcked or st.game.net.lastMoveId > 0 then
                    if st.game.status ~= "playing" or out.startAcked then st.outgoing = nil end
                elseif now - (out.lastStartSent or 0) >= 650 then
                    if (out.startTries or 0) >= 12 then
                        finishGame(st, st.game, "aborted", nil, tr("No response from opponent", "Соперник не отвечает"))
                        st.game = nil
                        st.outgoing = nil
                        st.lobbyMsg = tr("No response from opponent", "Соперник не отвечает")
                        st.lobbyMsgErr = true
                        st.screen = "net"
                        changed = true
                    else
                        sendStart(st, out)
                    end
                elseif now - (out.startedAt or 0) > 15000 then
                    st.outgoing = nil
                end
            end
        end
        -- ретрансляция MOVE до ACK
        if g and g.mode == "net" and g.net and g.net.pending and g.status == "playing" then
            local pend = g.net.pending
            if now - pend.sentAt >= 700 then
                if pend.tries >= 9 then
                    finishGame(st, g, "aborted", nil, tr("Connection lost", "Связь потеряна"))
                    st.statusLine = tr("Connection lost", "Связь потеряна")
                    st.lobbyMsg = st.statusLine
                    st.lobbyMsgErr = true
                    st.game = nil
                    st.screen = "menu"
                    changed = true
                else
                    pend.tries = pend.tries + 1
                    pend.sentAt = now
                    sendPacket(st, g.net.oppId, pend.pkt)
                end
            end
        end
        -- ожидание START после ACCEPT
        if st.pendingStart and now - st.pendingStart.at > 6000 then
            st.pendingStart = nil
            st.lobbyMsg = tr("Start timeout", "Превышено время ожидания старта")
            st.lobbyMsgErr = true
            changed = true
        end
        -- истечение входящих приглашений
        for id, inv in pairs(st.invites) do
            if now - inv.receivedAt > 45000 then
                removeInvite(st, id, false)
                changed = true
            end
        end
    end
    return changed
end

-- ===== Открытие/закрытие окна =====
function Chess.onOpen()
    local st = ensure()
    refreshNet(st)
    if st.screen == "net" and st.hasModem then pcall(Chess.refreshPeers) end
end
function Chess.onClose()
    local st = stRef()
    if st.ai then Engine.cancel(st.ai.job); st.ai = nil end
    if st.game then st.game.engineStatus = "" end
end
function Chess.isApp(id) return id == "chess" end

-- ============================================================================
-- ТЕРМИНАЛЬНЫЙ / POCKET РЕНДЕР (без единого вызова gpu.*)
-- ============================================================================
-- В termBackend/Pocket — строго 1-символьные ASCII-фигуры (шрифт CC ISO-8859-1):
-- белые K Q R B N P (яркий fg "0"), чёрные k q r b n p (контрастный fg "1").
-- Core.CHARS уже хранит их в нужном регистре: 1..6 = PNBRQK, 7..12 = pnbrqk.
local function termGlyph(p)
    if p == nil or p == 0 then return " " end
    return Core.CHARS[p] or "?"
end

local function historyPairsText(g, maxPairs)
    local h = g.history
    local pairs_ = {}
    local i = 1
    -- выравниваем по парам: если первый ход чёрных (не startpos), начинаем с "..."
    local moveNo = 1
    local startFen = g.startFen or Core.START_FEN
    local firstSide = (startFen:match(" b ") and -1) or 1
    local res = {}
    local n = #h
    local from = math.max(1, n - maxPairs * 2 + 1)
    -- определяем номер хода для h[from]
    local baseFull = tonumber(startFen:match("(%d+)%s*$")) or 1
    for k = from, n do
        local e = h[k]
        local num = baseFull + math.floor((k - 1 + (firstSide == -1 and 1 or 0)) / 2)
        if e.side == 1 then
            res[#res + 1] = tostring(num) .. "." .. e.text
        else
            if k == from or (k > from and h[k - 1] and h[k - 1].side == 1) then
                res[#res + 1] = tostring(num) .. "..." .. e.text
            else
                res[#res + 1] = e.text
            end
        end
    end
    return table.concat(res, " ")
end

local function renderTermBoard(st, g, put, zone, C, drawX, drawTop, cellW, cellH, onCell)
    local flip = flipOf(g)
    cellW = math.max(2, math.floor(tonumber(cellW) or 2))
    cellH = math.max(1, math.floor(tonumber(cellH) or 1))
    local blank = string.rep(" ", cellW)
    for sr = 0, 7 do
        for sc = 0, 7 do
            local rank, file = screenToBoard(sr, sc, flip)
            local sq = rank * 8 + file
            local light = ((rank + file) % 2 == 1)
            local bg = light and "9" or "c"
            local p = g.pos.b[sq] or 0
            local glyph = termGlyph(p) -- ровно 1 ASCII-символ
            local fg = (p ~= 0) and ((p <= 6) and "0" or "1") or "0"
            if g.selSq == sq then bg = "7"
            elseif g.lastMove and (g.lastMove.from == sq or g.lastMove.to == sq) then bg = "d" end
            local tgt = g.targetMap and g.targetMap[sq]
            local x, y = drawX + sc * cellW, drawTop + sr * cellH
            -- Фиксированная ширина клетки cellW (2 или 3), фигура и фон — в одной строке y.
            local txt
            if cellW == 2 then
                if tgt and p == 0 then txt = " *"
                elseif tgt then txt = glyph .. "*"
                elseif p ~= 0 then txt = glyph .. " "
                else txt = "  " end
            else
                if tgt and p == 0 then txt = " * "
                elseif tgt then txt = " " .. glyph .. "*"
                elseif p ~= 0 then txt = " " .. glyph .. " "
                else txt = "   " end
            end
            if #txt < cellW then txt = txt .. string.rep(" ", cellW - #txt) end
            if #txt > cellW then txt = txt:sub(1, cellW) end
            put(x, y, txt, fg, bg)
            -- Для высоких клеток (wide cellH=2) второй ряд — только фон той же клетки.
            for dy = 1, cellH - 1 do put(x, y + dy, blank, fg, bg) end
            zone(x, y, cellW, cellH, function() onCell(sq) end)
        end
    end
    return 8 * cellW, 8 * cellH
end

function Chess.renderTerm(tw, th, put, zone, clip, C)
    local st = ensure()
    local function putc(y, text, fg, bg)
        local s = tostring(text or "")
        local x = math.max(1, math.floor((tw - ulen(s)) / 2) + 1)
        put(x, y, uclip(s, tw), fg, bg)
        return x
    end
    local function tbtn(x, y, label, fn, active, w, maxX)
        local tok = "[" .. tsafe(label) .. "]"
        w = w or #tok
        local limit = maxX or tw
        if x + w - 1 > limit then w = limit - x + 1 end
        if w < 1 then return x end
        local txt = uclip(tok, w)
        put(x, y, txt, active and C.bg or C.accent, active and C.accent or C.card)
        if fn then zone(x, y, w, 1, fn) end
        return x + w + 1
    end
    local function tlink(x, y, label, fn, col, w, maxX)
        label = tsafe(label)
        w = w or #label
        local limit = maxX or tw
        if x + w - 1 > limit then w = limit - x + 1 end
        if w < 1 then return x end
        put(x, y, uclip(label, w), col or C.accent, C.panel)
        if fn then zone(x, y, w, 1, fn) end
        return x + w + 1
    end
    local function sidebarCycle(x, y, label, value, onPrev, onNext, w)
        w = w or (tw - 2)
        label = tsafe(label)
        value = tsafe(value)
        local lx = x
        put(lx, y, uclip(label, w), C.muted, C.panel)
        local vx = lx + #label + 1
        local vw = math.max(4, x + w - vx)
        local tok = "< " .. value .. " >"
        if #tok > vw then tok = "<" .. uclip(value, math.max(1, vw - 2)) .. ">" end
        put(vx, y, uclip(tok, vw), C.accent, C.card)
        -- зоны: левая половина "<", правая ">"
        local mid = vx + math.floor(vw / 2)
        local leftFn = function() if onPrev then onPrev() end end
        local rightFn = function() if onNext then onNext() end end
        zone(vx, y, mid - vx + 1, 1, leftFn)
        zone(mid, y, vx + vw - mid, 1, rightFn)
    end

    local screen = st.screen or "menu"
    local g = st.game
    if screen == "game" and not g then screen = "menu"; st.screen = "menu" end

    if screen == "menu" then
        putc(3, "CHESS", C.accent)
        if st.hasModem then putc(4, "Modem: OK  " .. uclip(Chess.getDeviceName(), tw - 12), C.muted)
        else putc(4, "Modem: No Modem", C.muted) end
        local y = 6
        if g and g.status == "playing" then
            tbtn(math.max(1, math.floor((tw - 18) / 2) + 1), y, "Resume game", function() st.screen = "game" end, true)
            y = y + 2
        end
        local bw = math.min(tw - 2, 20)
        local bx = math.max(1, math.floor((tw - bw) / 2) + 1)
        tbtn(bx, y, "Play AxisFish", function() st.screen = "bot" end, false, bw); y = y + 2
        tbtn(bx, y, "Play by Modem", function()
            st.screen = "net"
            if st.hasModem then pcall(Chess.refreshPeers) end
        end, false, bw); y = y + 2
        tbtn(bx, y, "Saved PGN", function() Chess.openSavedScreen() end, false, bw); y = y + 2
        tbtn(bx, y, "Settings", function() st.prevScreen = "menu"; st.screen = "settings" end, false, bw); y = y + 2
        if st.lobbyMsg and st.lobbyMsg ~= "" then
            putc(math.min(th, y + 1), st.lobbyMsg, st.lobbyMsgErr and C.accent or C.muted)
        end
        return
    end

    if screen == "settings" then
        putc(3, tr("Chess settings", "Настройки Chess"), C.accent)
        local y = 5
        local x = 2
        local w = tw - 2
        sidebarCycle(x, y, "Glyphs:", "ASCII (term)", function() Chess.setGlyphs("ascii") end, function() Chess.setGlyphs("ascii") end, w)
        y = y + 1
        sidebarCycle(x, y, "Auto-PGN:", (st.autoPgn ~= false) and "ON" or "OFF", function() Chess.setAutoPgn(false) end, function() Chess.setAutoPgn(true) end, w)
        y = y + 1
        put(x, y, uclip(tr("Your color at bottom", "Ваш цвет всегда снизу"), w), C.muted, C.panel)
        y = y + 2
        tbtn(x, y, "Back", function() st.screen = st.prevScreen or "menu" end, false)
        local hintY = th - 1
        if hintY > y + 1 then putc(hintY, "KQRBNP white / kqrbnp black", C.muted) end
        return
    end

    if screen == "saved" then
        local list = st.saved
        if type(list) ~= "table" then list = Chess.refreshSaved() end
        putc(3, "Saved PGN (" .. tostring(#list) .. ")", C.accent)
        if #list == 0 then
            putc(5, tr("No saved PGN", "Нет сохранённых PGN"), C.muted)
            putc(6, "/downloads/chess", C.muted)
            tbtn(math.max(1, math.floor((tw - 6) / 2) + 1), th - 3, "Back", function() st.screen = st.prevScreen or "menu" end, false)
            return
        end
        st.savedSel = clamp(st.savedSel or 1, 1, #list)
        local btnRow = th - 2
        local listTop = 5
        local perItem = 2
        local maxItems = math.max(1, math.floor((btnRow - listTop) / perItem))
        local scroll = 0
        if st.savedSel > maxItems then scroll = st.savedSel - maxItems end
        for slot = 1, math.min(maxItems, #list - scroll) do
            local idx = scroll + slot
            local item = list[idx]
            local y = listTop + (slot - 1) * perItem
            local sel = (idx == st.savedSel)
            local info = pgnDisplayInfo(item.name, item.size)
            local bg = sel and C.card or C.panel
            put(1, y, " " .. uclip((sel and ">" or " ") .. info[1], tw - 2), sel and C.accent or C.fg, bg)
            put(2, y + 1, uclip(info[2], tw - 3), sel and C.fg or C.muted, bg)
            local idxRef = idx
            zone(1, y, tw, 2, function() st.savedSel = idxRef end)
        end
        local selItem = list[clamp(st.savedSel or 1, 1, #list)]
        local items = {
            { "Open", function() if selItem then Chess.savedOpen(selItem.path) end end, true },
            { "Disk", function() if selItem then Chess.savedToDisk(selItem.path) end end, false },
            { "Del", function()
                if selItem then
                    local cur = st.savedSel
                    Chess.savedDelete(selItem.path)
                    st.savedSel = math.max(1, cur - 1)
                end
            end, false },
            { "Back", function() st.screen = st.prevScreen or "menu" end, false },
        }
        local total, widths = 0, {}
        for i, it in ipairs(items) do widths[i] = ulen(it[1]) + 2; total = total + widths[i] + (i > 1 and 1 or 0) end
        local bx = math.max(1, math.floor((tw - total) / 2) + 1)
        for i, it in ipairs(items) do bx = tbtn(bx, btnRow, it[1], it[2], it[3], widths[i]) end
        if st.savedMsg and st.savedMsg ~= "" and th - 1 >= btnRow + 1 then
            putc(th - 1, uclip(st.savedMsg, tw - 2), C.muted)
        end
        return
    end

    if screen == "bot" then
        putc(3, tr("Play vs AxisFish", "Игра против AxisFish"), C.accent)
        local y = 5
        local x = 2
        local w = tw - 2
        local lv = Engine.LEVELS[st.level] or Engine.LEVELS[2]
        sidebarCycle(x, y, "Level:", "Lv." .. tostring(lv.id) .. " " .. lv.name:gsub("^Lv%.%d+%s*", ""), function()
            st.level = ((st.level or 2) - 2) % 4 + 1; saveCfg(st)
        end, function()
            st.level = ((st.level or 2)) % 4 + 1; saveCfg(st)
        end, w)
        y = y + 1
        local tcD = tcResolve(st)
        sidebarCycle(x, y, "Time:", tcShort(tcD), function()
            st.tcIdx = ((st.tcIdx or 1) - 2) % #TC_LIST + 1; saveCfg(st)
        end, function()
            st.tcIdx = (st.tcIdx or 1) % #TC_LIST + 1; saveCfg(st)
        end, w)
        y = y + 1
        local entry = TC_LIST[clamp(st.tcIdx or 1, 1, #TC_LIST)]
        if entry.id == "custom" then
            local mw = math.floor(w / 2)
            sidebarCycle(x, y, "Min:", tostring(st.customMin), function() st.customMin = clamp(st.customMin - 1, 0, 90); saveCfg(st) end, function() st.customMin = clamp(st.customMin + 1, 0, 90); saveCfg(st) end, mw)
            sidebarCycle(x + mw, y, "Inc:", tostring(st.customInc), function() st.customInc = clamp(st.customInc - 1, 0, 60); saveCfg(st) end, function() st.customInc = clamp(st.customInc + 1, 0, 60); saveCfg(st) end, w - mw)
            y = y + 1
        end
        local colors = { "white", "black", "random" }
        local colLabel = ({ white = tr("White", "Белые"), black = tr("Black", "Чёрные"), random = tr("Random", "Случайно") })[st.colorChoice or "white"]
        local ci = 1
        for i, c in ipairs(colors) do if c == (st.colorChoice or "white") then ci = i end end
        sidebarCycle(x, y, "Color:", colLabel, function() st.colorChoice = colors[(ci - 2) % 3 + 1] end, function() st.colorChoice = colors[ci % 3 + 1] end, w)
        y = y + 2
        local bx = tbtn(x, y, "Start", function()
            local myColor = st.colorChoice or "white"
            if myColor == "random" then myColor = (math.random(1, 2) == 1) and "white" or "black" end
            startGameCore(st, { mode = "bot", tc = tcResolve(st), fen = Core.START_FEN, botColor = (myColor == "white") and -1 or 1 })
        end, true)
        tbtn(bx, y, "Back", function() st.screen = "menu" end, false)
        if y + 1 <= th then
            put(x, y + 1, uclip(tcD.unlimited and tr("No timer", "Без таймера") or (tcShort(tcD) .. "  " .. fmtClock(tcD.base) .. "+" .. tostring(math.floor((tcD.inc or 0) / 1000))), w), C.muted, C.panel)
        end
        return
    end

    if screen == "net" then
        local y = 3
        if not st.hasModem then
            putc(y, tr("Chess - Network", "Шахматы - Сеть"), C.accent); y = y + 2
            putc(y, "No Modem", C.accent); y = y + 1
            putc(y, tr("Connect a modem.", "Подключите модем."), C.muted); y = y + 1
            putc(y, tr("AxisFish works offline.", "AxisFish работает без модема."), C.muted); y = y + 2
            tbtn(2, y, "Back", function() st.screen = "menu" end, false)
            return
        end
        putc(y, tr("Chess - Network", "Шахматы - Сеть"), C.accent)
        y = y + 1
        local myBusy = (st.game and st.game.status == "playing") and "Busy" or "Free"
        local meTxt = Chess.getDeviceName()
        local meTag = tr(" (you)", " (вы)")
        if ulen(meTxt) + ulen(meTag) <= tw - 10 then meTxt = meTxt .. meTag end
        put(2, y, uclip(meTxt, tw - 9), C.fg, C.panel)
        put(tw - 7, y, ((Chess.peerType(Chess.deviceInfo()) == "Pocket") and "Pkt " or "PC ") .. myBusy, myBusy == "Busy" and C.muted or C.accent, C.panel)
        y = y + 1
        local list = peerList(st)
        local entry = TC_LIST[clamp(st.tcIdx or 1, 1, #TC_LIST)]
        local isCustom = entry.id == "custom"
        local bottomRows = isCustom and 6 or 5
        local maxPeers = math.max(1, math.min(5, th - y - bottomRows))
        -- заголовок списка + Refresh
        put(2, y, uclip(tr("Peers", "Устройства") .. " (" .. tostring(#list) .. "):", tw - #("[Refresh]") - 2), C.accent, C.panel)
        local refTok = "[Refresh]"
        local rx = tw - #refTok + 1
        if rx > 8 then put(rx, y, refTok, C.accent, C.card); zone(rx, y, #refTok, 1, function() Chess.refreshPeers() end) end
        y = y + 1
        if #list == 0 then
            put(3, y, uclip(tr("Searching... (Refresh)", "Поиск... (Refresh)"), tw - 4), C.muted, C.panel)
        else
            st.peerSel = clamp(st.peerSel or 1, 1, #list)
            local shown = math.min(maxPeers, #list)
            for i = 1, shown do
                local p = list[i]
                local sel = (i == st.peerSel)
                local name = Chess.formatPeerLabel(p.info)
                local typ = (Chess.peerType(p.info) == "Pocket") and "Pkt" or "PC "
                local stt = (p.status == "busy") and "Busy" or "Free"
                local badge = typ .. " " .. stt -- 8 символов, справа
                local bg = sel and C.card or C.panel
                local nameW = math.max(4, tw - 9) -- колонки 2..(tw-8), бейдж в tw-7..tw
                put(2, y, uclip((sel and ">" or " ") .. name, nameW), sel and C.accent or (p.status == "busy" and C.muted or C.fg), bg)
                put(tw - 7, y, badge, (p.status == "busy") and C.muted or C.accent, bg)
                local idx = i
                zone(2, y, tw - 2, 1, function() st.peerSel = idx end)
                y = y + 1
            end
            if #list > shown then
                put(3, y, "..." .. tostring(#list - shown) .. tr(" more", " ещё"), C.muted, C.panel)
                y = y + 1
            end
        end
        -- выбор времени/цвета/приглашение
        y = math.max(y, th - bottomRows)
        local x, w = 2, tw - 2
        local tcD = tcResolve(st)
        sidebarCycle(x, y, "Time:", tcShort(tcD), function()
            st.tcIdx = ((st.tcIdx or 1) - 2) % #TC_LIST + 1; saveCfg(st)
        end, function()
            st.tcIdx = (st.tcIdx or 1) % #TC_LIST + 1; saveCfg(st)
        end, w)
        y = y + 1
        if isCustom then
            local mw = math.floor(w / 2)
            sidebarCycle(x, y, "Min:", tostring(st.customMin), function() st.customMin = clamp(st.customMin - 1, 0, 90); saveCfg(st) end, function() st.customMin = clamp(st.customMin + 1, 0, 90); saveCfg(st) end, mw)
            sidebarCycle(x + mw, y, "Inc:", tostring(st.customInc), function() st.customInc = clamp(st.customInc - 1, 0, 60); saveCfg(st) end, function() st.customInc = clamp(st.customInc + 1, 0, 60); saveCfg(st) end, w - mw)
            y = y + 1
        end
        local colors = { "white", "black", "random" }
        local colLabel = ({ white = "White", black = "Black", random = "Random" })[st.colorChoice or "white"]
        local ci = 1
        for i, c in ipairs(colors) do if c == (st.colorChoice or "white") then ci = i end end
        sidebarCycle(x, y, "Color:", colLabel, function() st.colorChoice = colors[(ci - 2) % 3 + 1] end, function() st.colorChoice = colors[ci % 3 + 1] end, w)
        y = y + 1
        local out = st.outgoing
        if out and out.status == "waiting" then
            local bx = 2
            put(bx, y, uclip(tr("Waiting: ", "Ожидание: ") .. Chess.formatPeerLabel(out.toInfo or st.peers[out.toId] and st.peers[out.toId].info or "?"), tw - 12), C.accent, C.panel)
            local cancelX = tw - 8
            put(cancelX, y, "[Cancel]", C.accent, C.card); zone(cancelX, y, 8, 1, function() Chess.cancelInvite() end)
        elseif out and out.status == "starting" then
            put(2, y, tr("Starting game...", "Запуск партии..."), C.accent, C.panel)
        elseif st.pendingStart then
            put(2, y, tr("Starting... waiting for START", "Запуск... ожидание START"), C.accent, C.panel)
        else
            local bx = tbtn(2, y, "Invite", function() Chess.sendInvite() end, (#list > 0), 10)
            tbtn(bx, y, "Back", function() st.screen = "menu" end, false, 8)
        end
        if st.lobbyMsg and st.lobbyMsg ~= "" and y + 1 <= th then
            put(2, y + 1, uclip(st.lobbyMsg, tw - 2), st.lobbyMsgErr and C.accent or C.muted, C.panel)
        end
        return
    end

    -- ===== Экран партии =====
    if screen ~= "game" or not g then
        st.screen = "menu"
        return
    end
    local wide = (tw >= 44 and th >= 19)
    local myColor = g.mode == "net" and g.net.myColor or g.humanColor
    local function isMyTurn()
        return g.status == "playing" and g.turn == myColor
    end
    local function onCell(sq) onSquareClick(st, sq) end

    if wide then
        local bx, by, bwCell, bhCell = 2, 3, 3, 2
        renderTermBoard(st, g, put, zone, C, bx, by, bwCell, bhCell, onCell)
        -- Правая панель строго от panelX = boardX + 8 * cellW + 2; ширина — остаток окна.
        local panelX = bx + 8 * bwCell + 2
        local sx = panelX
        local sw = tw - panelX
        if sw < 8 then return end
        local panelMaxX = sx + sw - 1
        local function packRows(items, maxW)
            local rows, cur, curW = {}, {}, 0
            for _, it in ipairs(items) do
                local w = #tsafe(it[1]) + 2
                local add = (#cur > 0) and (1 + w) or w
                if #cur > 0 and curW + add > maxW then rows[#rows + 1] = cur; cur, curW = {}, 0; add = w end
                cur[#cur + 1] = { it[1], it[2], it[3], w }
                curW = curW + add
            end
            if #cur > 0 then rows[#rows + 1] = cur end
            return rows
        end
        local function drawRows(rows, maxRows)
            for rIdx = 1, math.min(#rows, maxRows) do
                local ry = th - 2 + (rIdx - 1)
                local bxr = sx
                for _, it in ipairs(rows[rIdx]) do
                    bxr = tbtn(bxr, ry, it[1], it[2], it[3], it[4], panelMaxX)
                end
            end
        end
        local y = 3
        -- соперник и игрок (короткие ASCII-подписи, без обрезки справа)
        local oppInfo = (g.mode == "net" and g.net.oppInfo) or nil
        local lvDef = Engine.LEVELS[g.level] or {}
        local lvShort = tostring(lvDef.short or ("Lv." .. tostring(lvDef.id or 2)))
        local oppFull = (g.mode == "net") and (oppInfo and Chess.formatPeerLabel(oppInfo) or "Opponent") or ("AxisFish " .. lvShort)
        local oppShort = (g.mode == "net") and oppFull or ("Fish " .. lvShort)
        local mySide = (myColor == 1) and "White" or "Black"
        local oppSide = (mySide == "White") and "Black" or "White"
        local myName = "You: " .. mySide
        local myClockMs = (myColor == 1) and g.whiteMs or g.blackMs
        local oppClockMs = (myColor == 1) and g.blackMs or g.whiteMs
        local function sideLine(yy, fullName, shortName, ms, active, tag)
            local bg = active and C.card or C.panel
            local ct = tsafe(g.unlimited and "--:--" or fmtClock(ms))
            local ctw = #ct
            local nameW = math.max(2, sw - ctw - 1)
            local nm = tsafe(fullName)
            if #nm > nameW then nm = tsafe(shortName or fullName) end
            if #nm > nameW then nm = uclip(nm, nameW) end
            put(sx, yy, nm, active and C.accent or C.fg, bg)
            put(sx + sw - ctw, yy, ct, active and C.accent or C.fg, bg)
            if tag then put(sx, yy + 1, uclip(tag, sw), C.muted, C.panel) end
        end
        sideLine(y, oppFull, oppShort, oppClockMs, g.status == "playing" and g.turn ~= myColor, oppSide); y = y + 2
        sideLine(y, myName, myName, myClockMs, isMyTurn(), mySide); y = y + 2
        put(sx, y, string.rep("-", sw), C.line, C.panel); y = y + 1
        local evTxt, _ = Engine.formatScore(g.evalWhite or 0, false)
        put(sx, y, uclip("Eval: " .. evTxt .. (g.evalDepth and g.evalDepth > 0 and ("  d" .. g.evalDepth) or ""), sw), C.fg, C.panel); y = y + 1
        if g.status ~= "playing" then
            -- ===== Широкий term: экран завершения (PGN-блок + короткие кнопки в боковой панели) =====
            local itemsW = {
                { "Save", function() Chess.pgnSave() end, g.pgnPath == nil },
                { "Open", function() Chess.pgnOpen() end, false },
                { "Disk", function() Chess.pgnToDisk() end, false },
                { "Link", function() Chess.pgnLink() end, g.pgnLink ~= nil },
                { "New", function()
                    if g.mode == "bot" then st.screen = "bot" else st.screen = "net"; st.game = nil end
                end, false },
                { "Menu", function() st.screen = "menu" end, false },
            }
            local btnRows = packRows(itemsW, sw)
            local nRows = math.min(#btnRows, 4)
            local firstBtnY = th - nRows
            local pLines = {}
            pLines[#pLines + 1] = { uclip(resultText(g), sw), C.accent }
            for _, ln in ipairs(pgnFileLines(g, sw, 3)) do pLines[#pLines + 1] = { uclip(ln, sw), C.fg } end
            local msg, msgAccent = pgnStatusLine(g)
            if msg ~= "" then
                local smsg = tsafe(msg)
                local chunkW = math.max(4, sw)
                for i = 1, #smsg, chunkW do
                    pLines[#pLines + 1] = { smsg:sub(i, i + chunkW - 1), msgAccent and C.accent or C.muted }
                end
            end
            local maxPL = math.max(0, (firstBtnY - 1) - y + 1)
            for i = 1, math.min(#pLines, maxPL) do put(sx, y + i - 1, pLines[i][1], pLines[i][2], C.panel) end
            for rIdx = 1, nRows do
                local ry = firstBtnY + rIdx - 1
                local bxr = sx
                for _, it in ipairs(btnRows[rIdx]) do
                    bxr = tbtn(bxr, ry, it[1], it[2], it[3], it[4], panelMaxX)
                end
            end
            return
        end
        -- история ходов
        local histBottom = th - 3
        local lines = {}
        local h = g.history
        local baseFull = tonumber((g.startFen or Core.START_FEN):match("(%d+)%s*$")) or 1
        local firstSide = ((g.startFen or Core.START_FEN):match(" b ") and -1) or 1
        for k = 1, #h do
            local e = h[k]
            local num = baseFull + math.floor((k - 1 + (firstSide == -1 and 1 or 0)) / 2)
            if e.side == 1 then
                lines[#lines + 1] = tostring(num) .. ". " .. e.text
            else
                if k == 1 and firstSide == 1 then lines[#lines] = (lines[#lines] or tostring(num) .. ".") .. " " .. e.text
                else lines[#lines + 1] = tostring(num) .. "... " .. e.text end
            end
        end
        local histH = math.max(0, histBottom - y + 1)
        if histH > 0 then
            local sc = math.max(0, #lines - histH)
            for i = 1, math.min(histH, #lines - sc) do
                put(sx, y + i - 1, uclip(lines[sc + i], sw), C.muted, C.panel)
            end
        end
        -- статус и кнопки внизу (короткие English-токены гарантированно влезают в sw)
        local statusText = g.status ~= "playing" and resultText(g) or g.statusMsg or g.engineStatus or ""
        if g.status == "playing" then
            if g.promoPick then statusText = "Promote:"
            elseif g.drawOfferedBy == "opp" then statusText = tr("Draw offered!", "Предложена ничья!")
            elseif Core.inCheck(g.pos) and not g.engineStatus then statusText = tr("Check!", "Шах!") end
        end
        local by2 = th - 2
        if g.promoPick then
            local names = { { 5, "Q" }, { 4, "R" }, { 3, "B" }, { 2, "N" } }
            local px = sx
            for _, it in ipairs(names) do
                if px + 2 <= panelMaxX then
                    put(px, by2, "[" .. it[2] .. "]", C.accent, C.card)
                    local pt = it[1]
                    zone(px, by2, 3, 1, function() Chess.choosePromotion(pt) end)
                end
                px = px + 4
            end
        elseif g.drawOfferedBy == "opp" then
            local items = {
                { "Accept", function() Chess.acceptDraw() end, true },
                { "Decline", function() Chess.declineDraw() end, false },
            }
            drawRows(packRows(items, sw), 2)
        else
            local items = {
                { "Draw", function() Chess.offerDraw() end, g.drawOfferedBy == "me" },
                { "Flip", function() Chess.toggleBoardFlip() end, false },
                { "Resign", function() Chess.resign() end, false },
                { "Menu", function() st.screen = "menu" end, false },
            }
            drawRows(packRows(items, sw), 2)
        end
        put(sx, th - 3, uclip(statusText, sw), (g.status ~= "playing" or g.promoPick or g.drawOfferedBy == "opp") and C.accent or C.muted, C.panel)
        return
    end

    -- ===== Компактная вёрстка (Pocket 26x20 и обычный term 26x20) =====
    if g.status ~= "playing" then
        -- ===== Экран завершения партии: результат + PGN-блок (Pocket 26x16 / term 26x20) =====
        local boardX = math.max(1, math.floor((tw - 16) / 2) + 1)
        put(1, 3, string.rep(" ", tw), "0", C.panel)
        putc(3, uclip(resultText(g), tw - 2), C.accent)
        renderTermBoard(st, g, put, zone, C, boardX, 4, 2, 1, onCell)
        -- Имя файла PGN: 1-3 строки (префикс Saved:/PGN:)
        local pLines = pgnFileLines(g, tw - 2, 3)
        local yy = 12
        for _, ln in ipairs(pLines) do
            if yy <= 14 then put(2, yy, uclip(ln, tw - 2), C.fg, C.panel); yy = yy + 1 end
        end
        -- Статус / сообщение / ссылка (строка 15)
        local msg, msgAccent = pgnStatusLine(g)
        if msg ~= "" and 15 <= th then
            putc(15, uclip(msg, tw - 2), msgAccent and C.accent or C.muted)
        end
        -- Кнопки без обрезки: [Save][Open][Disk][Menu] (24) на строке 16
        local function cbtnAt(x, y, label, fn, active)
            local tok = "[" .. tsafe(label) .. "]"
            local w = #tok
            if x + w - 1 > tw then return x end
            put(x, y, tok, active and C.bg or C.accent, active and C.accent or C.card)
            if fn then zone(x, y, w, 1, fn) end
            return x + w
        end
        local b16 = {
            { "Save", function() Chess.pgnSave() end, g.pgnPath == nil },
            { "Open", function() Chess.pgnOpen() end, false },
            { "Disk", function() Chess.pgnToDisk() end, false },
            { "Menu", function() st.screen = "menu" end, false },
        }
        local total16 = 0
        for _, it in ipairs(b16) do total16 = total16 + ulen(it[1]) + 2 end
        local bx16 = math.max(1, math.floor((tw - total16) / 2) + 1)
        for _, it in ipairs(b16) do bx16 = cbtnAt(bx16, 16, it[1], it[2], it[3]) end
        -- Доп. ряд для term 26x20 (th >= 17): [Link][New]
        if th >= 17 then
            local b17 = {
                { "Link", function() Chess.pgnLink() end, g.pgnLink ~= nil },
                { "New", function()
                    if g.mode == "bot" then st.screen = "bot" else st.screen = "net"; st.game = nil end
                end, false },
            }
            local total17 = 0
            for _, it in ipairs(b17) do total17 = total17 + ulen(it[1]) + 2 end
            local bx17 = math.max(1, math.floor((tw - total17) / 2) + 1)
            for _, it in ipairs(b17) do bx17 = cbtnAt(bx17, 17, it[1], it[2], it[3]) end
        end
        return
    end
    local row = 3
    -- Часы и индикатор хода
    local wTxt = g.unlimited and "W --:--" or ("W " .. fmtClock(g.whiteMs))
    local bTxt = g.unlimited and "B --:--" or ("B " .. fmtClock(g.blackMs))
    local wturn = (g.status == "playing" and g.turn == 1)
    local bturn = (g.status == "playing" and g.turn == -1)
    local wcol = wturn and C.accent or C.fg
    local bcol = bturn and C.accent or C.fg
    put(1, row, wTxt, wcol, wturn and C.card or C.panel)
    local bxTxt = tw - ulen(bTxt) + 1
    if bxTxt > 1 + ulen(wTxt) then put(bxTxt, row, bTxt, bcol, bturn and C.card or C.panel) end
    local midTxt = ""
    if g.mode == "net" then midTxt = isMyTurn() and "YOU" or "..." elseif g.mode == "bot" then midTxt = (g.turn == g.botColor) and "FISH" or "YOU" end
    local midW = ulen(midTxt)
    local mxc = math.floor((tw - midW) / 2) + 1
    if mxc > 1 + ulen(wTxt) + 1 and mxc + midW <= bxTxt - 1 then put(mxc, row, midTxt, (wturn or bturn) and C.accent or C.muted, C.panel) end
    row = 4
    -- Доска 16x8 (2x1 на клетку)
    local boardX = math.max(1, math.floor((tw - 16) / 2) + 1)
    renderTermBoard(st, g, put, zone, C, boardX, row, 2, 1, onCell)
    row = row + 8

    -- Статус (строка 12)
    local stTxt, stCol = "", C.muted
    if g.status ~= "playing" then
        stTxt, stCol = resultText(g), C.accent
    elseif g.promoPick then
        stTxt, stCol = tr("Promote:", "Превращение:"), C.accent
    elseif g.drawOfferedBy == "opp" then
        stTxt, stCol = tr("Draw offered!", "Предложена ничья!"), C.accent
    elseif g.engineStatus and g.engineStatus ~= "" then
        stTxt, stCol = g.engineStatus, C.accent
    elseif g.mode == "net" and g.net.pending then
        stTxt, stCol = tr("Sending move...", "Отправка хода..."), C.muted
    elseif g.statusMsg and g.statusMsg ~= "" then
        stTxt, stCol = g.statusMsg, C.muted
    elseif Core.inCheck(g.pos) and isMyTurn() then
        stTxt, stCol = tr("Check!", "Шах!"), C.accent
    elseif isMyTurn() then
        stTxt, stCol = tr("Your move", "Ваш ход"), C.muted
    elseif g.mode == "net" then
        stTxt, stCol = tr("Opponent's move", "Ход соперника"), C.muted
    end
    if row <= th - 1 then putc(row, uclip(stTxt, tw - 2), stCol) end

    -- Строка 13: история или подсказка
    if row + 1 <= th - 1 then
        if g.promoPick then
            local names = { { 5, "Q" }, { 4, "R" }, { 3, "B" }, { 2, "N" } }
            local total = #names * 4 - 1
            local px = math.max(1, math.floor((tw - total) / 2) + 1)
            for _, it in ipairs(names) do
                put(px, row + 1, "[" .. it[2] .. "]", C.accent, C.card)
                local pt = it[1]
                zone(px, row + 1, 3, 1, function() Chess.choosePromotion(pt) end)
                px = px + 4
            end
        else
            local hist = historyPairsText(g, 2)
            if hist ~= "" then putc(row + 1, uclip(hist, tw - 2), C.muted) end
        end
    end

    -- Кнопки (строка 14)
    local btnRow = math.min(th, row + 2)
    local function tbtnCentered(y, items)
        local total = 0
        for _, it in ipairs(items) do total = total + ulen(it[1]) + 2 end
        local x = math.max(1, math.floor((tw - total) / 2) + 1)
        for _, it in ipairs(items) do
            x = tbtn(x, y, it[1], it[2], it[3], ulen(it[1]) + 2)
        end
    end
    if g.status ~= "playing" then
        tbtnCentered(btnRow, {
            { "New", function()
                if g.mode == "bot" then st.screen = "bot" else st.screen = "net"; st.game = nil end
            end, true },
            { "Menu", function() st.game = nil; st.screen = "menu" end, false },
        })
    elseif g.promoPick then
        -- выбор превращения уже отрисован строкой выше
        tbtn(math.max(1, math.floor((tw - 8) / 2) + 1), btnRow, "Cancel", function() if g then g.promoPick = nil; g.statusMsg = nil end end, false)
    elseif g.drawOfferedBy == "opp" then
        tbtnCentered(btnRow, {
            { "Accept", function() Chess.acceptDraw() end, true },
            { "Decline", function() Chess.declineDraw() end, false },
        })
    else
        tbtnCentered(btnRow, {
            { "Draw", function() Chess.offerDraw() end, g.drawOfferedBy == "me" },
            { "Resign", function() Chess.resign() end, false },
            { "Menu", function() st.screen = "menu" end, false },
        })
    end
    -- Доп. информация в свободных нижних строках (term 26x20)
    if btnRow + 1 <= th then
        local canFlipBtn = (tw >= 16)
        local infoW = canFlipBtn and (tw - 9) or (tw - 4)
        local info
        if g.mode == "net" and g.net.oppInfo then
            info = tr("Vs ", "Против ") .. Chess.formatPeerLabel(g.net.oppInfo)
        else
            local lv = Engine.LEVELS[g.level] or Engine.LEVELS[2]
            if canFlipBtn then
                info = "Lv." .. tostring(lv.id) .. "  " .. string.format("%+.2f", (g.evalWhite or 0) / 100)
            else
                info = "AxFish Lv." .. tostring(lv.id) .. "  Eval " .. string.format("%+.2f", (g.evalWhite or 0) / 100)
            end
        end
        put(2, btnRow + 1, uclip(info, infoW), C.muted, C.panel)
        if canFlipBtn then
            local fx = tw - 5
            put(fx, btnRow + 1, "[Flip]", C.accent, C.card)
            zone(fx, btnRow + 1, 6, 1, function() Chess.toggleBoardFlip() end)
        end
    end
end

-- ============================================================================
-- GPU РЕНДЕР (gpuBackend: тёмная тема, оранжевый акцент, пиксельные спрайты)
-- ============================================================================
local SPRITES = {
    [1] = { "   XX   ", "  XXXX  ", "  XXXX  ", "  XXXX  ", " XXXXXX ", " XXXXXX ", "XXXXXXXX", "XXXXXXXX" }, -- pawn
    [2] = { "   XXXX ", "  XXXXXX", " XXXXXXX", " XX  XXX", " XX  XXX", "  XXXXXX", " XXXXXX ", "XXXXXXXX" }, -- knight
    [3] = { "   XX   ", "  XXXX  ", "   XX   ", "  XXXX  ", " XXXXXX ", " XXXXXX ", "  XXXX  ", "XXXXXXXX" }, -- bishop
    [4] = { "X X  X X", "XXXXXXXX", " XXXXXX ", "  XXXX  ", "  XXXX  ", " XXXXXX ", "XXXXXXXX", "XXXXXXXX" }, -- rook
    [5] = { "X X  X X", "X XXXX X", "XXXXXXXX", " XXXXXX ", " XXXXXX ", " XXXXXX ", "XXXXXXXX", "XXXXXXXX" }, -- queen
    [6] = { "   XX   ", " XXXXXX ", "   XX   ", "  XXXX  ", " XXXXXX ", " XXXXXX ", "XXXXXXXX", "XXXXXXXX" }, -- king
}

local function gbtn(th, label, x, y, w, h, fn, primary, sz)
    sz = sz or 8
    if w <= 0 or h <= 0 then return end
    drawBox(x, y, w, h, sp(4), primary and th.accent or th.card, true)
    drawBox(x, y, w, h, sp(4), primary and th.accent or th.line, false)
    drawCenteredLabel(clipTextToWidth(label, math.max(2, w - sp(6)), sz, "bold"), x + w / 2, y + math.floor((h - calcFontSize(sz)) / 2), primary and th.bg or th.fg, sz, "bold")
    if fn then addZone(x, y, w, h, fn) end
end

local function gsel(th, label, value, x, y, w, h, onPrev, onNext)
    local lw = math.min(sp(66), math.floor(w * 0.34))
    drawLabel(label, x + sp(2), y + math.floor((h - calcFontSize(8)) / 2), th.muted, 8)
    local bx = x + lw
    local bw = w - lw
    local aw = math.min(sp(22), math.floor(bw * 0.18))
    gbtn(th, "<", bx, y, aw, h, onPrev, false, 9)
    gbtn(th, ">", bx + bw - aw, y, aw, h, onNext, false, 9)
    local mx, mw = bx + aw + sp(3), bw - aw * 2 - sp(6)
    drawBox(mx, y, mw, h, sp(4), th.bg, true)
    drawBox(mx, y, mw, h, sp(4), th.line, false)
    drawCenteredLabel(clipTextToWidth(value, math.max(sp(10), mw - sp(6)), 8, "bold"), mx + mw / 2, y + math.floor((h - calcFontSize(8)) / 2), th.fg, 8, "bold")
end

local function drawPieceSprite(piece, cx, cy, sq, col)
    local t = (piece - 1) % 6 + 1
    local spr = SPRITES[t]
    local cell = math.max(1, math.floor(sq * 0.74 / 8))
    local ox = math.floor(cx - cell * 4)
    local oy = math.floor(cy - cell * 4)
    for row = 1, 8 do
        local line = spr[row]
        for x = 1, 8 do
            if line:sub(x, x) == "X" then
                pcall(gpu.fillRect, disp, ox + (x - 1) * cell, oy + (row - 1) * cell, cell, cell, col[1], col[2], col[3])
            end
        end
    end
end

local function drawBoardGpu(st, g, th, bx, by, sq)
    local flip = flipOf(g)
    local lightC, darkC = { 132, 110, 97 }, { 64, 49, 44 }
    local whiteC = { 246, 241, 238 }
    local blackC = { 255, 92, 28 }
    -- Экранные координаты клетки (col, row) из канонического square (rank*8+file)
    local function cellOf(sqIdx)
        local sr, sc = boardToScreen(math.floor(sqIdx / 8), sqIdx % 8, flip)
        return sc, sr
    end
    for sr = 0, 7 do
        for sc = 0, 7 do
            local rank, file = screenToBoard(sr, sc, flip)
            local light = ((rank + file) % 2 == 1) -- h1 (0+7) всегда светлая, в т.ч. при перевороте
            local col = light and lightC or darkC
            pcall(gpu.fillRect, disp, bx + sc * sq, by + sr * sq, sq, sq, col[1], col[2], col[3])
        end
    end
    if g.lastMove then
        for _, sqIdx in ipairs({ g.lastMove.from, g.lastMove.to }) do
            local c, r = cellOf(sqIdx)
            drawBox(bx + c * sq + 1, by + r * sq + 1, sq - 2, sq - 2, sp(2), { 255, 130, 50 }, false)
        end
    end
    if g.targetMap then
        for toSq in pairs(g.targetMap) do
            local c, r = cellOf(toSq)
            local cx0, cy0 = bx + c * sq + sq / 2, by + r * sq + sq / 2
            if g.pos.b[toSq] == 0 then
                local rad = math.max(2, math.floor(sq * 0.15))
                local ok = pcall(gpu.drawCircle, disp, math.floor(cx0), math.floor(cy0), rad, th.accent[1], th.accent[2], th.accent[3], true)
                if not ok then pcall(gpu.fillRect, disp, math.floor(cx0 - rad), math.floor(cy0 - rad), rad * 2, rad * 2, th.accent[1], th.accent[2], th.accent[3]) end
            else
                drawBox(bx + c * sq + 2, by + r * sq + 2, sq - 4, sq - 4, sp(2), th.accent, false)
            end
        end
    end
    if g.selSq then
        local c, r = cellOf(g.selSq)
        drawBox(bx + c * sq, by + r * sq, sq, sq, 0, th.accent, false)
        drawBox(bx + c * sq + 1, by + r * sq + 1, sq - 2, sq - 2, 0, th.accent, false)
    end
    for sqIdx = 0, 63 do
        local p = g.pos.b[sqIdx]
        if p ~= 0 then
            local c, r = cellOf(sqIdx)
            drawPieceSprite(p, bx + c * sq + sq / 2, by + r * sq + sq / 2, sq, (p <= 6) and whiteC or blackC)
        end
    end
end

local function renderMenuGpu(st, th, cx, cy, cw, ch)
    local g = st.game
    drawLabel("CHESS", cx + sp(4), cy + sp(2), th.accent, 18, "bold")
    drawLabel(tr("Axis 1 - built-in AxisFish engine", "Axis 1 - встроенный движок AxisFish"), cx + sp(6), cy + sp(26), th.muted, 8)
    local y = cy + sp(46)
    local bw = math.min(sp(190), math.floor(cw * 0.5))
    local gap = sp(6)
    local hasResume = (g and g.status == "playing")
    local nBtns = hasResume and 5 or 4
    local bh = math.min(sp(24), math.max(sp(15), math.floor((ch - sp(50) - gap * (nBtns - 1)) / nBtns)))
    if hasResume then
        gbtn(th, ">" .. tr(" Resume game", " Продолжить партию"), cx + sp(4), y, bw, bh, function() st.screen = "game" end, true)
        y = y + bh + gap
    end
    gbtn(th, tr("Play AxisFish", "Игра против AxisFish"), cx + sp(4), y, bw, bh, function() st.screen = "bot" end, false); y = y + bh + gap
    gbtn(th, tr("Play by Modem", "Игра по модему"), cx + sp(4), y, bw, bh, function()
        st.screen = "net"
        if st.hasModem then pcall(Chess.refreshPeers) end
    end, false); y = y + bh + gap
    gbtn(th, tr("Saved PGN", "Сохранённые PGN"), cx + sp(4), y, bw, bh, function() Chess.openSavedScreen() end, false); y = y + bh + gap
    gbtn(th, tr("Settings", "Настройки"), cx + sp(4), y, bw, bh, function() st.prevScreen = "menu"; st.screen = "settings" end, false); y = y + bh + gap
    if st.lobbyMsg and st.lobbyMsg ~= "" then
        drawLabel(clipTextToWidth(st.lobbyMsg, cw - sp(10), 7), cx + sp(5), y + sp(2), st.lobbyMsgErr and th.accent or th.muted, 7)
    end
    -- Декоративная мини-доска справа
    local rightW = cw - bw - sp(24)
    if rightW >= sp(96) then
        local bsz = math.min(rightW, ch - sp(16))
        local cell = math.floor(bsz / 8)
        local bx = cx + cw - cell * 8 - sp(4)
        local by = cy + math.floor((ch - cell * 8) / 2)
        local start = Core.fenToPos(Core.START_FEN)
        local cw1, cd1 = { 132, 110, 97 }, { 64, 49, 44 }
        for sqIdx = 0, 63 do
            local c, r = sqIdx % 8, 7 - math.floor(sqIdx / 8)
            local col = (((sqIdx % 8) + math.floor(sqIdx / 8)) % 2 == 1) and cw1 or cd1
            pcall(gpu.fillRect, disp, bx + c * cell, by + r * cell, cell, cell, col[1], col[2], col[3])
            local p = start.b[sqIdx]
            if p ~= 0 then drawPieceSprite(p, bx + c * cell + cell / 2, by + r * cell + cell / 2, cell, (p <= 6) and { 246, 241, 238 } or { 255, 92, 28 }) end
        end
        drawBox(bx - 1, by - 1, cell * 8 + 2, cell * 8 + 2, sp(3), th.accent, false)
    end
end

local function renderSettingsGpu(st, th, cx, cy, cw, ch)
    drawLabel(tr("Chess settings", "Настройки Chess"), cx + sp(4), cy + sp(2), th.accent, 12, "bold")
    local y = cy + sp(28)
    local w = math.min(cw - sp(8), sp(240))
    local h = sp(22)
    gsel(th, "Glyphs:", (st.glyphs == "ascii") and "ASCII (K Q R B N P)" or "Unicode (♔♕♖♗♘♙)", cx + sp(4), y, w, h,
        function() Chess.setGlyphs("ascii") end, function() Chess.setGlyphs("unicode") end); y = y + h + sp(8)
    gsel(th, tr("Auto-save PGN:", "Автосохранение PGN:"), (st.autoPgn ~= false) and "ON" or "OFF", cx + sp(4), y, w, h,
        function() Chess.setAutoPgn(false) end, function() Chess.setAutoPgn(true) end); y = y + h + sp(8)
    drawLabel(clipTextToWidth(tr("Board: your color at bottom (Flip in game)", "Доска: ваш цвет всегда снизу (Flip в партии)"), cw - sp(10), 7), cx + sp(5), y, th.muted, 7); y = y + sp(12)
    gbtn(th, tr("Back", "Назад"), cx + sp(4), y, sp(70), sp(22), function() st.screen = st.prevScreen or "menu" end, true)
    drawLabel(clipTextToWidth(tr("Unicode uses outline chess glyphs; ASCII uses letters. PGN: /downloads/chess", "Unicode - контурные фигуры; ASCII - буквы. PGN: /downloads/chess"), cw - sp(10), 7), cx + sp(5), y + sp(30), th.muted, 7)
end

local function renderBotGpu(st, th, cx, cy, cw, ch)
    drawLabel(tr("Play vs AxisFish", "Игра против AxisFish"), cx + sp(4), cy + sp(2), th.accent, 12, "bold")
    local y = cy + sp(28)
    local w = math.min(cw - sp(8), sp(250))
    local h = sp(22)
    local lv = Engine.LEVELS[st.level] or Engine.LEVELS[2]
    local lvNames = { "Easy", "Normal", "Hard", "Master" }
    gsel(th, "Level:", lv.name, cx + sp(4), y, w, h, function()
        st.level = ((st.level or 2) - 2) % 4 + 1; saveCfg(st)
    end, function()
        st.level = (st.level or 2) % 4 + 1; saveCfg(st)
    end); y = y + h + sp(5)
    local tcD = tcResolve(st)
    gsel(th, tr("Time:", "Время:"), tcShort(tcD) .. ((not tcD.unlimited and tcD.id ~= "custom") and ("  (" .. fmtClock(tcD.base) .. "+" .. tostring(math.floor(tcD.inc / 1000)) .. ")") or ""), cx + sp(4), y, w, h, function()
        st.tcIdx = ((st.tcIdx or 1) - 2) % #TC_LIST + 1; saveCfg(st)
    end, function()
        st.tcIdx = (st.tcIdx or 1) % #TC_LIST + 1; saveCfg(st)
    end); y = y + h + sp(5)
    local entry = TC_LIST[clamp(st.tcIdx or 1, 1, #TC_LIST)]
    if entry.id == "custom" then
        local hw = math.floor((w - sp(4)) / 2)
        gsel(th, tr("Min:", "Мин:"), tostring(st.customMin), cx + sp(4), y, hw, h, function() st.customMin = clamp(st.customMin - 1, 0, 90); saveCfg(st) end, function() st.customMin = clamp(st.customMin + 1, 0, 90); saveCfg(st) end)
        gsel(th, tr("Inc:", "Инк:"), tostring(st.customInc), cx + sp(4) + hw + sp(4), y, hw, h, function() st.customInc = clamp(st.customInc - 1, 0, 60); saveCfg(st) end, function() st.customInc = clamp(st.customInc + 1, 0, 60); saveCfg(st) end)
        y = y + h + sp(5)
    end
    local colors = { "white", "black", "random" }
    local colLabel = ({ white = tr("White", "Белые"), black = tr("Black", "Чёрные"), random = tr("Random", "Случайно") })[st.colorChoice or "white"]
    local ci = 1
    for i, c in ipairs(colors) do if c == (st.colorChoice or "white") then ci = i end end
    gsel(th, tr("Color:", "Цвет:"), colLabel, cx + sp(4), y, w, h, function() st.colorChoice = colors[(ci - 2) % 3 + 1] end, function() st.colorChoice = colors[ci % 3 + 1] end); y = y + h + sp(12)
    gbtn(th, tr("Start game", "Начать партию"), cx + sp(4), y, sp(92), sp(24), function()
        local myColor = st.colorChoice or "white"
        if myColor == "random" then myColor = (math.random(1, 2) == 1) and "white" or "black" end
        startGameCore(st, { mode = "bot", tc = tcResolve(st), fen = Core.START_FEN, botColor = (myColor == "white") and -1 or 1 })
    end, true)
    gbtn(th, tr("Back", "Назад"), cx + sp(4) + sp(98), y, sp(64), sp(24), function() st.screen = "menu" end, false)
    local desc = ({
        [1] = tr("Lv.1 Easy: depth 1 + random spread, calm play.", "Lv.1 Easy: глубина 1 + случайный разброс."),
        [2] = tr("Lv.2 Normal: depth 2, ~250 ms per move.", "Lv.2 Normal: глубина 2, ~250 мс на ход."),
        [3] = tr("Lv.3 Hard: depth 3 + quiescence, ~700 ms, opening book.", "Lv.3 Hard: глубина 3 + quiescence, ~700 мс, книга дебютов."),
        [4] = tr("Lv.4 Master: iterative deepening 4+, TT + book, up to 2 s (cut for bullet).", "Lv.4 Master: итеративное углубление 4+, TT + книга, до 2 с (урезается в пуле)."),
    })[st.level] or ""
    drawLabel(clipTextToWidth(desc, cw - sp(10), 7), cx + sp(5), y + sp(28), th.muted, 7)
end

local function renderNetGpu(st, th, cx, cy, cw, ch)
    drawLabel(tr("Play by Modem", "Игра по модему"), cx + sp(4), cy + sp(2), th.accent, 12, "bold")
    if not st.hasModem then
        drawCenteredLabel("No Modem", cx + cw / 2, cy + sp(46), th.accent, 14, "bold")
        drawCenteredLabel(clipTextToWidth(tr("Connect a wireless/wired/ender modem to play over rednet.", "Подключите модем (wireless/wired/ender) для игры по rednet."), cw - sp(20), 8), cx + cw / 2, cy + sp(70), th.muted, 8)
        drawCenteredLabel(clipTextToWidth(tr("AxisFish (Play vs AxisFish) works offline.", "AxisFish (игра против движка) доступен без модема."), cw - sp(20), 8), cx + cw / 2, cy + sp(84), th.muted, 8)
        gbtn(th, tr("Back", "Назад"), cx + sp(4), cy + sp(108), sp(70), sp(22), function() st.screen = "menu" end, true)
        return
    end
    local twoCol = cw >= sp(300)
    local leftX, leftY = cx + sp(4), cy + sp(24)
    local leftW = twoCol and math.floor((cw - sp(16)) * 0.48) or (cw - sp(8))
    local rightX = twoCol and (leftX + leftW + sp(8)) or leftX
    local rightY = twoCol and leftY or (leftY + sp(114))
    local rightW = twoCol and (cw - sp(12) - leftW) or leftW
    local list = peerList(st)
    local rowH = sp(20)
    -- Левая колонка: список устройств
    drawLabel(tr("Axis devices (", "Устройства Axis (") .. tostring(#list) .. ")", leftX, leftY, th.fg, 9, "bold")
    local refW = sp(56)
    gbtn(th, tr("Refresh", "Обновить"), leftX + leftW - refW, leftY - sp(3), refW, sp(18), function() Chess.refreshPeers() end, false, 7)
    local ly = leftY + sp(18)
    local maxRows = twoCol and math.floor((ch - sp(44)) / rowH) or 4
    if #list == 0 then
        drawLabel(clipTextToWidth(tr("Searching for online devices with Chess...", "Поиск онлайн-устройств с Chess..."), leftW, 8), leftX + sp(2), ly + sp(4), th.muted, 8)
    else
        st.peerSel = clamp(st.peerSel or 1, 1, #list)
        local shown = math.min(maxRows, #list)
        for i = 1, shown do
            local p = list[i]
            local ry = ly + (i - 1) * rowH
            local sel = (i == st.peerSel)
            drawBox(leftX, ry, leftW, rowH - sp(2), sp(3), sel and th.card or th.bg, true)
            drawBox(leftX, ry, leftW, rowH - sp(2), sp(3), sel and th.accent or th.line, false)
            local label = Chess.formatPeerLabel(p.info)
            local typ = Chess.peerType(p.info)
            local stt = (p.status == "busy") and "Busy" or "Free"
            local badge = typ .. " " .. stt
            drawLabel(clipTextToWidth(label, leftW - sp(66), 8, "bold"), leftX + sp(4), ry + sp(3), sel and th.fg or th.muted, 8, "bold")
            drawLabel(badge, leftX + leftW - sp(5) - measureLabelWidth(badge, 7), ry + sp(4), (p.status == "busy") and th.muted or th.accent, 7)
            local idx = i
            addZone(leftX, ry, leftW, rowH - sp(2), function() st.peerSel = idx end)
        end
        if #list > shown then
            drawLabel("+" .. tostring(#list - shown) .. tr(" more", " ещё"), leftX + sp(4), ly + shown * rowH, th.muted, 7)
        end
    end
    -- Правая колонка: время, цвет, кнопки
    local y = rightY
    local h = sp(20)
    local w = rightW
    local tcD = tcResolve(st)
    gsel(th, tr("Time:", "Время:"), tcShort(tcD), rightX, y, w, h, function()
        st.tcIdx = ((st.tcIdx or 1) - 2) % #TC_LIST + 1; saveCfg(st)
    end, function()
        st.tcIdx = (st.tcIdx or 1) % #TC_LIST + 1; saveCfg(st)
    end); y = y + h + sp(4)
    local entry = TC_LIST[clamp(st.tcIdx or 1, 1, #TC_LIST)]
    if entry.id == "custom" then
        local hw = math.floor((w - sp(3)) / 2)
        gsel(th, tr("Min:", "Мин:"), tostring(st.customMin), rightX, y, hw, h, function() st.customMin = clamp(st.customMin - 1, 0, 90); saveCfg(st) end, function() st.customMin = clamp(st.customMin + 1, 0, 90); saveCfg(st) end)
        gsel(th, tr("Inc:", "Инк:"), tostring(st.customInc), rightX + hw + sp(3), y, hw, h, function() st.customInc = clamp(st.customInc - 1, 0, 60); saveCfg(st) end, function() st.customInc = clamp(st.customInc + 1, 0, 60); saveCfg(st) end)
        y = y + h + sp(4)
    end
    local colors = { "white", "black", "random" }
    local colLabel = ({ white = tr("White", "Белые"), black = tr("Black", "Чёрные"), random = tr("Random", "Случайно") })[st.colorChoice or "white"]
    local ci = 1
    for i, c in ipairs(colors) do if c == (st.colorChoice or "white") then ci = i end end
    gsel(th, tr("Color:", "Цвет:"), colLabel, rightX, y, w, h, function() st.colorChoice = colors[(ci - 2) % 3 + 1] end, function() st.colorChoice = colors[ci % 3 + 1] end); y = y + h + sp(8)
    local out = st.outgoing
    if out and out.status == "waiting" then
        drawLabel(clipTextToWidth(tr("Waiting for ", "Ожидание: ") .. Chess.formatPeerLabel(out.toInfo or "?"), w - sp(62), 8), rightX + sp(2), y + sp(4), th.accent, 8)
        gbtn(th, tr("Cancel", "Отмена"), rightX + w - sp(56), y, sp(56), h, function() Chess.cancelInvite() end, false, 8); y = y + h + sp(4)
    elseif out and out.status == "starting" then
        drawLabel(clipTextToWidth(tr("Starting game...", "Запуск партии..."), w, 8), rightX + sp(2), y + sp(4), th.accent, 8); y = y + h + sp(4)
    elseif st.pendingStart then
        drawLabel(clipTextToWidth(tr("Starting... waiting for START", "Запуск... ожидание START"), w, 8), rightX + sp(2), y + sp(4), th.accent, 8); y = y + h + sp(4)
    else
        local canInvite = #list > 0 and list[clamp(st.peerSel or 1, 1, #list)] ~= nil
        gbtn(th, tr("Invite", "Пригласить"), rightX, y, sp(84), sp(22), function() Chess.sendInvite() end, canInvite, 8)
        gbtn(th, tr("Back", "Назад"), rightX + sp(90), y, sp(60), sp(22), function() st.screen = "menu" end, false, 8); y = y + sp(26)
    end
    if st.lobbyMsg and st.lobbyMsg ~= "" then
        drawLabel(clipTextToWidth(st.lobbyMsg, w, 7), rightX + sp(1), y + sp(2), st.lobbyMsgErr and th.accent or th.muted, 7)
    end
    drawLabel(clipTextToWidth(tr("You: ", "Вы: ") .. Chess.getDeviceName() .. " " .. Chess.peerType(Chess.deviceInfo()) .. " " .. ((st.game and st.game.status == "playing") and "Busy" or "Free"), leftW, 7), leftX, cy + ch - sp(10), th.muted, 7)
end

local function renderGameGpu(st, th, cx, cy, cw, ch, g)
    if not g then return end
    local sideW = clamp(math.floor(cw * 0.36), sp(100), sp(148))
    if cw < sp(300) then sideW = math.floor(cw * 0.38) end
    local boardAvail = math.min(cw - sideW - sp(8), ch)
    local sq = math.max(8, math.floor(boardAvail / 8))
    local boardW = sq * 8
    local bx = cx
    local by = cy + math.max(0, math.floor((ch - boardW) / 2))
    local sx = bx + boardW + sp(8)
    local sw = cx + cw - sx
    if sw < sp(60) then return end
    -- Доска
    drawBox(bx - sp(2), by - sp(2), boardW + sp(4), boardW + sp(4), sp(3), th.card, true)
    drawBox(bx - sp(2), by - sp(2), boardW + sp(4), boardW + sp(4), sp(3), th.line, false)
    drawBoardGpu(st, g, th, bx, by, sq)
    local flip = flipOf(g)
    local function boardClick(px, py)
        local c = math.floor((px - bx) / sq)
        local r = math.floor((py - by) / sq)
        if c < 0 or c > 7 or r < 0 or r > 7 then return end
        local rank, file = screenToBoard(r, c, flip)
        onSquareClick(st, rank * 8 + file)
    end
    addZone(bx, by, boardW, boardW, function(ax, ay) boardClick(ax, ay) end)

    -- Правая панель
    local myColor = (g.mode == "net") and g.net.myColor or g.humanColor
    local oppInfo = (g.mode == "net") and g.net.oppInfo or nil
    local oppName = (g.mode == "net") and (oppInfo and Chess.formatPeerLabel(oppInfo) or "Opponent") or ("AxisFish " .. ((Engine.LEVELS[g.level] or {}).short or "Lv.2"))
    local myName = tr("You", "Вы") .. " (" .. winnerName((myColor == 1) and "white" or "black") .. ")"
    local myMs = (myColor == 1) and g.whiteMs or g.blackMs
    local oppMs = (myColor == 1) and g.blackMs or g.whiteMs
    local y = cy
    local barH = sp(22)
    local function playerBar(name, ms, active, sub)
        drawBox(sx, y, sw, barH, sp(4), active and th.card or th.panel, true)
        drawBox(sx, y, sw, barH, sp(4), active and th.accent or th.line, false)
        drawLabel(clipTextToWidth(name, sw - sp(52), 8, "bold"), sx + sp(5), y + sp(5), active and th.fg or th.muted, 8, "bold")
        local ct = g.unlimited and "--:--" or fmtClock(ms)
        drawLabel(ct, sx + sw - sp(5) - measureLabelWidth(ct, 9, "bold"), y + sp(4), active and th.accent or th.fg, 9, "bold")
    end
    playerBar(oppName, oppMs, g.status == "playing" and g.turn ~= myColor)
    y = y + barH + sp(3)
    -- Оценка AxisFish (шкала)
    local evLabel, _ = Engine.formatScore(g.evalWhite or 0, false)
    local barW2 = sw
    local evH = sp(7)
    drawBox(sx, y, barW2, evH, math.floor(evH / 2), th.bg, true)
    local frac = clamp(0.5 + (g.evalWhite or 0) / 1000, 0, 1) -- +-5 пешек
    if frac > 0.02 then
        drawBox(sx, y, math.max(sp(3), math.floor(barW2 * frac)), evH, math.floor(evH / 2), th.accent, true)
    end
    drawBox(sx, y, barW2, evH, math.floor(evH / 2), th.line, false)
    y = y + evH + sp(2)
    local evTxt = "Eval " .. evLabel .. (g.evalDepth and g.evalDepth > 0 and ("  d" .. g.evalDepth) or "")
    drawLabel(clipTextToWidth(evTxt, sw, 7), sx + sp(1), y, th.muted, 7)
    y = y + sp(10)
    -- Статус / движок
    local statusText, statusCol = "", th.muted
    if g.status ~= "playing" then
        statusText, statusCol = resultText(g), th.accent
    elseif g.drawOfferedBy == "opp" then
        statusText, statusCol = tr("Draw offered!", "Предложена ничья!"), th.accent
    elseif g.engineStatus and g.engineStatus ~= "" then
        statusText, statusCol = g.engineStatus, th.accent
    elseif g.statusMsg and g.statusMsg ~= "" then
        statusText, statusCol = g.statusMsg, th.muted
    elseif g.mode == "net" and g.net.pending then
        statusText, statusCol = tr("Sending move...", "Отправка хода..."), th.muted
    elseif Core.inCheck(g.pos) then
        statusText, statusCol = tr("Check!", "Шах!"), th.accent
    end
    if statusText ~= "" then
        drawLabel(clipTextToWidth(statusText, sw, 8, "bold"), sx + sp(1), y, statusCol, 8, "bold")
    end
    y = y + sp(14)
    -- Кнопки снизу: мой бар внизу, над ним кнопки
    local myBarY = cy + ch - barH
    local btnY = myBarY - sp(26)
    local histY = y
    local histH = math.max(0, btnY - sp(4) - histY)
    -- История ходов
    if histH >= sp(14) then
        drawBox(sx, histY, sw, histH, sp(4), th.bg, true)
        drawBox(sx, histY, sw, histH, sp(4), th.line, false)
        local lines = {}
        local h = g.history
        local baseFull = tonumber((g.startFen or Core.START_FEN):match("(%d+)%s*$")) or 1
        local firstSide = ((g.startFen or Core.START_FEN):match(" b ") and -1) or 1
        for k = 1, #h do
            local e = h[k]
            local num = baseFull + math.floor((k - 1 + (firstSide == -1 and 1 or 0)) / 2)
            if e.side == 1 then
                lines[#lines + 1] = tostring(num) .. ". " .. e.text
            elseif k == 1 and firstSide == 1 then
                lines[#lines] = (lines[#lines] or tostring(num) .. ".") .. " " .. e.text
            else
                lines[#lines + 1] = tostring(num) .. "... " .. e.text
            end
        end
        local lineH = sp(11)
        local maxLines = math.max(1, math.floor((histH - sp(8)) / lineH))
        local sc = math.max(0, #lines - maxLines)
        for i = 1, math.min(maxLines, #lines - sc) do
            drawLabel(clipTextToWidth(lines[sc + i], sw - sp(10), 7), sx + sp(5), histY + sp(4) + (i - 1) * lineH, th.fg, 7)
        end
        if #lines == 0 then drawLabel(tr("No moves yet", "Ходов пока нет"), sx + sp(5), histY + sp(4), th.muted, 7) end
    end
    -- Кнопки
    if g.promoPick then
        drawLabel("Promote:", sx, btnY + sp(6), th.accent, 8, "bold")
        local names = { { 5, "Q" }, { 4, "R" }, { 3, "B" }, { 2, "N" } }
        local bw = math.floor((sw - sp(3) * 3) / 4)
        for i, it in ipairs(names) do
            gbtn(th, it[2], sx + (i - 1) * (bw + sp(3)), btnY, bw, sp(22), function() Chess.choosePromotion(it[1]) end, false, 9)
        end
    elseif g.status ~= "playing" then
        local bw = math.floor((sw - sp(4)) / 2)
        gbtn(th, tr("New game", "Новая"), sx, btnY, bw, sp(22), function()
            if g.mode == "bot" then st.screen = "bot" else st.screen = "net"; st.game = nil end
        end, true, 8)
        gbtn(th, tr("Menu", "Меню"), sx + bw + sp(4), btnY, sw - bw - sp(4), sp(22), function() st.game = nil; st.screen = "menu" end, false, 8)
    elseif g.drawOfferedBy == "opp" then
        local bw = math.floor((sw - sp(4)) / 2)
        gbtn(th, tr("Accept draw", "Принять"), sx, btnY, bw, sp(22), function() Chess.acceptDraw() end, true, 7)
        gbtn(th, tr("Decline", "Отклонить"), sx + bw + sp(4), btnY, sw - bw - sp(4), sp(22), function() Chess.declineDraw() end, false, 7)
    else
        local items = {
            { tr("Draw", "Ничья"), function() Chess.offerDraw() end, g.drawOfferedBy == "me" },
            { tr("Flip", "Флип"), function() Chess.toggleBoardFlip() end, false },
            { tr("Resign", "Сдаться"), function() Chess.resign() end, false },
            { tr("Menu", "Меню"), function() st.screen = "menu" end, false },
        }
        local gapB = sp(3)
        local avail = sw - gapB * (#items - 1)
        local widths, totalW = {}, 0
        for i, it in ipairs(items) do
            widths[i] = measureLabelWidth(it[1], 7, "bold") + sp(10)
            totalW = totalW + widths[i]
        end
        local scaleW = (totalW > avail) and (avail / math.max(1, totalW)) or 1
        local bxg = sx
        for i, it in ipairs(items) do
            local wi = math.max(sp(15), math.floor(widths[i] * scaleW))
            if i == #items then wi = math.max(sp(12), sx + sw - bxg) end
            gbtn(th, it[1], bxg, btnY, wi, sp(22), it[2], it[3], 7)
            bxg = bxg + wi + gapB
        end
    end
    playerBar(myName, myMs, g.status == "playing" and g.turn == myColor)
    -- Карточка результата + блок PGN поверх доски
    if g.status ~= "playing" then
        local pw = math.max(sp(150), math.min(boardW - sp(8), sp(252)))
        local pad = sp(7)
        local compactCard = (pw < sp(190))
        local gapB = sp(3)
        local bhC = sp(21)
        local rowsC
        if compactCard then
            rowsC = {
                { { "Save", function() Chess.pgnSave() end, g.pgnPath == nil }, { "Open", function() Chess.pgnOpen() end, false } },
                { { "Disk", function() Chess.pgnToDisk() end, false }, { "Link", function() Chess.pgnLink() end, g.pgnLink ~= nil } },
                { { tr("New", "Новая"), function()
                    if g.mode == "bot" then st.screen = "bot" else st.screen = "net"; st.game = nil end
                end, false }, { tr("Menu", "Меню"), function() st.screen = "menu" end, false } },
            }
        else
            rowsC = {
                { { (g.pgnPath == nil) and tr("Save", "Сохранить") or tr("Re-save", "Пересохр."), function() Chess.pgnSave() end, g.pgnPath == nil },
                  { tr("Open", "Открыть"), function() Chess.pgnOpen() end, false },
                  { tr("To Disk", "На диск"), function() Chess.pgnToDisk() end, false },
                  { "Link", function() Chess.pgnLink() end, g.pgnLink ~= nil } },
                { { tr("New game", "Новая партия"), function()
                    if g.mode == "bot" then st.screen = "bot" else st.screen = "net"; st.game = nil end
                end, false }, { tr("Menu", "Меню"), function() st.screen = "menu" end, false } },
            }
        end
        local rowsH = #rowsC * bhC + (#rowsC - 1) * gapB
        local ph = sp(46) + rowsH + sp(6)
        local px = bx + math.floor((boardW - pw) / 2)
        local py = by + math.floor((boardW - ph) / 2)
        drawBox(px, py, pw, ph, sp(7), th.panel, true)
        drawBox(px, py, pw, ph, sp(7), th.accent, false)
        local iy = py + sp(6)
        drawCenteredLabel(clipTextToWidth(resultText(g), pw - pad * 2, 10, "bold"), px + pw / 2, iy, th.accent, 10, "bold")
        iy = iy + sp(15)
        local fpref = (g.pgnPath and tr("Saved: ", "Сохранено: ")) or "PGN: "
        local fname = (g.pgnMeta and g.pgnMeta.filename) or "game.pgn"
        drawLabel(clipTextToWidth(fpref .. fname, pw - pad * 2, 8, "bold"), px + pad, iy, th.fg, 8, "bold")
        iy = iy + sp(12)
        local stTxt, stAcc = pgnGpuStatus(g)
        drawLabel(clipTextToWidth(stTxt, pw - pad * 2, 7), px + pad, iy, stAcc and th.accent or th.muted, 7)
        iy = iy + sp(10)
        local bg = iy + sp(3)
        for _, rowItems in ipairs(rowsC) do
            local n = #rowItems
            local bw = math.floor((pw - pad * 2 - gapB * (n - 1)) / n)
            for i, it in ipairs(rowItems) do
                local bxg = px + pad + (i - 1) * (bw + gapB)
                local wi = (i == n) and (px + pw - pad - bxg) or bw
                gbtn(th, it[1], bxg, bg, wi, bhC, it[2], it[3], 7)
            end
            bg = bg + bhC + gapB
        end
    end
end

local function renderSavedGpu(st, th, cx, cy, cw, ch)
    drawLabel(tr("Saved PGN", "Сохранённые PGN"), cx + sp(4), cy + sp(2), th.accent, 12, "bold")
    local list = st.saved
    if type(list) ~= "table" then list = Chess.refreshSaved() end
    if #list == 0 then
        drawLabel(clipTextToWidth(tr("No saved PGN in /downloads/chess", "Нет сохранённых PGN в /downloads/chess"), cw - sp(10), 8), cx + sp(5), cy + sp(30), th.muted, 8)
        gbtn(th, tr("Back", "Назад"), cx + sp(4), cy + sp(48), sp(70), sp(22), function() st.screen = st.prevScreen or "menu" end, true)
        return
    end
    st.savedSel = clamp(st.savedSel or 1, 1, #list)
    local rowH = sp(19)
    local listY = cy + sp(24)
    local btnY = cy + ch - sp(48)
    local maxRows = math.max(1, math.floor((btnY - sp(8) - listY) / rowH))
    local top = 0
    if st.savedSel > maxRows then top = st.savedSel - maxRows end
    local lw = cw - sp(8)
    for slot = 1, math.min(maxRows, #list - top) do
        local idx = top + slot
        local item = list[idx]
        local ry = listY + (slot - 1) * rowH
        local sel = (idx == st.savedSel)
        drawBox(cx + sp(4), ry, lw, rowH - sp(2), sp(3), sel and th.card or th.bg, true)
        drawBox(cx + sp(4), ry, lw, rowH - sp(2), sp(3), sel and th.accent or th.line, false)
        drawLabel(clipTextToWidth(tostring(item.name), lw - sp(64), 7, sel and "bold" or nil), cx + sp(9), ry + sp(4),
            sel and th.fg or th.muted, 7, sel and "bold" or nil)
        local sizeTxt = tostring(tonumber(item.size) or 0) .. " B"
        drawLabel(sizeTxt, cx + sp(4) + lw - sp(6) - measureLabelWidth(sizeTxt, 7), ry + sp(4), th.muted, 7)
        local idxRef = idx
        addZone(cx + sp(4), ry, lw, rowH - sp(2), function() st.savedSel = idxRef end)
    end
    local sel = list[st.savedSel]
    local n, gapB = 4, sp(4)
    local bw = math.min(sp(86), math.floor((cw - sp(8) - gapB * (n - 1)) / n))
    local bx = cx + sp(4)
    gbtn(th, tr("Open", "Открыть"), bx, btnY, bw, sp(22), function() if sel then Chess.savedOpen(sel.path) end end, true, 8); bx = bx + bw + gapB
    gbtn(th, tr("To Disk", "На диск"), bx, btnY, bw, sp(22), function() if sel then Chess.savedToDisk(sel.path) end end, false, 8); bx = bx + bw + gapB
    gbtn(th, tr("Delete", "Удалить"), bx, btnY, bw, sp(22), function()
        if sel then
            local cur = st.savedSel
            st.savedSel = math.max(1, cur - 1)
            Chess.savedDelete(sel.path)
        end
    end, false, 8); bx = bx + bw + gapB
    gbtn(th, tr("Back", "Назад"), bx, btnY, math.max(sp(40), math.min(bw, cx + cw - sp(4) - bx)), sp(22), function() st.screen = st.prevScreen or "menu" end, false, 8)
    if st.savedMsg and st.savedMsg ~= "" then
        drawLabel(clipTextToWidth(st.savedMsg, cw - sp(10), 7), cx + sp(5), btnY + sp(28), th.accent, 7)
    else
        drawLabel(clipTextToWidth(tr("Folder: /downloads/chess (also visible in Files)", "Папка: /downloads/chess (видна в Файлах)"), cw - sp(10), 7), cx + sp(5), btnY + sp(28), th.muted, 7)
    end
end

function Chess.render(th, cx, cy, cw, ch)
    local st = ensure()
    local screen = st.screen or "menu"
    if screen == "game" and not st.game then screen = "menu"; st.screen = "menu" end
    if screen == "bot" then return renderBotGpu(st, th, cx, cy, cw, ch) end
    if screen == "net" then return renderNetGpu(st, th, cx, cy, cw, ch) end
    if screen == "settings" then return renderSettingsGpu(st, th, cx, cy, cw, ch) end
    if screen == "saved" then return renderSavedGpu(st, th, cx, cy, cw, ch) end
    if screen == "game" then return renderGameGpu(st, th, cx, cy, cw, ch, st.game) end
    return renderMenuGpu(st, th, cx, cy, cw, ch)
end

return Chess
