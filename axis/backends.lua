-- axis/backends.lua — TermBackend (native term + external monitors) без вызовов GPU.
-- Единый слой операций: clear/rect/text/blit/icon/present/getSize/getMonitors.
local B = {}

-- Безопасный ASCII-фильтр для termBackend/Pocket (ISO-8859-1): кириллица -> транслит,
-- Unicode-символы -> ASCII. GPU-режим этот слой не использует.
local TermText = nil
if type(loadAxisModule) == "function" then
    local ok, m = pcall(loadAxisModule, "core/term_text")
    if ok and type(m) == "table" then TermText = m end
end
if (not TermText or type(TermText.safe) ~= "function") and type(termSafe) == "function" then
    TermText = { safe = termSafe }
end
local function safeText(s)
    if TermText and type(TermText.safe) == "function" then return TermText.safe(s) end
    return tostring(s or "")
end

local function clamp(v, mn, mx) if v < mn then return mn elseif v > mx then return mx else return v end end
local function utf8Chars(s)
    local out = {}
    for ch in tostring(s or ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do out[#out + 1] = ch end
    return out
end

local function makeAdapter(peripheral, name)
    local obj, methods = {}, {}
    local ok, list = pcall(function()
        if type(peripheral) == "table" and type(peripheral.getMethods) == "function" then return peripheral.getMethods(name) end
    end)
    if ok and type(list) == "table" then
        for _, m in ipairs(list) do
            methods[m] = true
            local mn = tostring(m)
            obj[mn] = function(...) return peripheral.call(name, mn, ...) end
        end
    end
    if not methods.getSize then
        obj.getSize = function() return nil end
    end
    return obj
end

local function wrapPeripheral(name)
    if type(peripheral) ~= "table" then return nil end
    if type(peripheral.wrap) == "function" then
        local ok, obj = pcall(peripheral.wrap, name)
        if ok and type(obj) == "table" then return obj end
    end
    return makeAdapter(peripheral, name)
end

function B.newTerm()
    local T = {
        mode = "term", surfaces = {}, byName = {}, active = nil,
        cellW = 6, cellH = 9, drawCalls = 0, presentCalls = 0,
        palette = {
            { hex = "f", rgb = { 11, 10, 12 } }, { hex = "7", rgb = { 25, 20, 22 } },
            { hex = "8", rgb = { 33, 25, 26 } }, { hex = "c", rgb = { 67, 50, 46 } },
            { hex = "9", rgb = { 180, 166, 162 } }, { hex = "0", rgb = { 246, 241, 238 } },
            { hex = "1", rgb = { 255, 107, 50 } }, { hex = "a", rgb = { 188, 156, 255 } },
            { hex = "5", rgb = { 101, 225, 186 } }, { hex = "e", rgb = { 239, 68, 68 } },
            { hex = "b", rgb = { 59, 130, 246 } }, { hex = "4", rgb = { 245, 158, 11 } },
            { hex = "d", rgb = { 16, 185, 129 } }, { hex = "2", rgb = { 168, 85, 247 } },
            { hex = "3", rgb = { 211, 216, 221 } }, { hex = "6", rgb = { 245, 238, 230 } },
        },
    }

    function T:nearestHex(r, g, b)
        r, g, b = tonumber(r) or 0, tonumber(g) or 0, tonumber(b) or 0
        local bestHex, best = "0", math.huge
        for _, p in ipairs(self.palette) do
            local dr, dg, db = r - p.rgb[1], g - p.rgb[2], b - p.rgb[3]
            local d = dr * dr + dg * dg + db * db
            if d < best then best, bestHex = d, p.hex end
        end
        return bestHex
    end

    function T:setThemePalette(th)
        if type(th) ~= "table" then return end
        local vals = { th.bg, th.panel, th.card, th.line, th.muted, th.fg, th.accent }
        for i = 1, 7 do
            if type(vals[i]) == "table" then self.palette[i].rgb = vals[i] end
        end
        if type(term) == "table" and type(term.setPaletteColor) == "function" and type(colors) == "table" then
            local ids = { colors.black, colors.gray, colors.lightGray, colors.brown, colors.cyan, colors.white, colors.orange }
            for i = 1, 7 do
                local p = self.palette[i]
                if ids[i] and p.rgb then pcall(term.setPaletteColor, ids[i], p.rgb[1] / 255, p.rgb[2] / 255, p.rgb[3] / 255) end
            end
        end
    end

    function T:newSurface(name, kind, target, peripheralName)
        local s = {
            id = name, name = name, kind = kind, target = target,
            peripheral = peripheralName, isNative = (kind == "term"),
            tw = 0, th = 0, bufCh = {}, bufFg = {}, bufBg = {},
        }
        return s
    end

    function T:measureSurface(s)
        local w, h = nil, nil
        pcall(function()
            if s.kind == "monitor" and type(s.target.setTextScale) == "function" then pcall(s.target.setTextScale, 0.5) end
            local ok, a, b = pcall(s.target.getSize)
            if ok and tonumber(a) and tonumber(b) then w, h = tonumber(a), tonumber(b) end
        end)
        if not w or not h then
            if type(term) == "table" and type(term.getSize) == "function" then
                local ok, a, b = pcall(term.getSize)
                if ok then w, h = tonumber(a), tonumber(b) end
            end
        end
        s.tw, s.th = math.max(1, math.floor(w or 51)), math.max(1, math.floor(h or 19))
        return s.tw, s.th
    end

    -- Поиск всех внешних monitor + term.native (если нет внешних / Pocket)
    function T:refreshTargets()
        local old = self.byName or {}
        local list, byName = {}, {}
        local pocketMode = (pocket ~= nil)
        if not pocketMode and type(peripheral) == "table" and type(peripheral.getNames) == "function" then
            local seen = {}
            local ok, names = pcall(peripheral.getNames)
            if ok and type(names) == "table" then
                for _, rawName in ipairs(names) do
                    local name = tostring(rawName)
                    if not seen[name] then
                        seen[name] = true
                        local typ = nil
                        pcall(function()
                            if type(peripheral.getType) == "function" then typ = peripheral.getType(name) end
                        end)
                        local low = tostring(typ or ""):lower()
                        if low:find("monitor", 1, true) then
                            local target = wrapPeripheral(name)
                            if target then
                                local s = old[name] or self:newSurface(name, "monitor", target, name)
                                s.target = target
                                local w, h = self:measureSurface(s)
                                if w and h then
                                    list[#list + 1] = s
                                    byName[name] = s
                                end
                            end
                        end
                    end
                end
            end
        end
        if #list == 0 or pocketMode then
            local nativeTarget = nil
            if type(term) == "table" then
                if type(term.native) == "function" then
                    local ok, t = pcall(term.native)
                    if ok and type(t) == "table" then nativeTarget = t end
                end
                if not nativeTarget then nativeTarget = term end
            end
            if nativeTarget then
                local key = "term"
                local s = old[key] or self:newSurface(key, "term", nativeTarget, nil)
                s.target = nativeTarget
                local w, h = self:measureSurface(s)
                if w and h then
                    list[#list + 1] = s
                    byName[key] = s
                end
            end
        end
        self.surfaces = list
        self.byName = byName
        if not self.active or not byName[self.active.id] then self.active = list[1] end
        return list
    end

    function T:ensureBuffer(s)
        if not s then return end
        local tw, th = s.tw or 0, s.th or 0
        if tw < 1 or th < 1 then self:measureSurface(s); tw, th = s.tw, s.th end
        if s._bw == tw and s._bh == th and s.bufCh and s.bufCh[th] then return end
        s._bw, s._bh = tw, th
        s.bufCh, s.bufFg, s.bufBg = {}, {}, {}
        for y = 1, th do
            local ch, fg, bg = {}, {}, {}
            for x = 1, tw do ch[x] = " "; fg[x] = "0"; bg[x] = "f" end
            s.bufCh[y], s.bufFg[y], s.bufBg[y] = ch, fg, bg
        end
    end

    function T:setActive(s)
        if type(s) == "string" then s = self.byName[s] end
        if s then self.active = s; self:ensureBuffer(s) end
        return s
    end

    function T:getSurface(id)
        if type(id) == "table" then return id end
        if id ~= nil then return self.byName[tostring(id)] or self.active end
        return self.active
    end

    function T:resetBuffer(s, bgHex)
        s = s or self.active
        if not s then return end
        self:ensureBuffer(s)
        local tw, th, bg = s.tw, s.th, bgHex or "f"
        for y = 1, th do
            local ch, fg, b = s.bufCh[y], s.bufFg[y], s.bufBg[y]
            for x = 1, tw do ch[x] = " "; fg[x] = "0"; b[x] = bg end
        end
    end

    function T:setCell(s, x, y, ch, fg, bg)
        s = s or self.active
        if not s then return end
        x, y = math.floor(tonumber(x) or 0), math.floor(tonumber(y) or 0)
        if x < 1 or x > s.tw or y < 1 or y > s.th then return end
        local safe = safeText(ch)
        local c = safe:sub(1, 1)
        if c == "" or c:byte(1) < 32 then c = " " end
        s.bufCh[y][x] = c
        if fg ~= nil then s.bufFg[y][x] = tostring(fg) end
        if bg ~= nil then s.bufBg[y][x] = tostring(bg) end
        self.drawCalls = self.drawCalls + 1
    end

    function T:writeCells(s, x, y, text, fg, bg)
        s = s or self.active
        if not s or y < 1 or y > s.th then return end
        text = safeText(text)
        local chars = utf8Chars(text)
        for i, ch in ipairs(chars) do
            local tx = math.floor(tonumber(x) or 1) + i - 1
            if tx >= 1 and tx <= s.tw then
                local b = ch:byte(1) or 32
                s.bufCh[y][tx] = (b >= 32) and ch or " "
                if fg ~= nil then s.bufFg[y][tx] = tostring(fg) end
                if bg ~= nil then s.bufBg[y][tx] = tostring(bg) end
            end
        end
        self.drawCalls = self.drawCalls + 1
    end

    function T:fillCells(s, x, y, w, h, bg, fg)
        s = s or self.active
        if not s then return end
        x, y, w, h = math.floor(tonumber(x) or 1), math.floor(tonumber(y) or 1), math.floor(tonumber(w) or 0), math.floor(tonumber(h) or 0)
        local x1, y1 = math.max(1, x), math.max(1, y)
        local x2, y2 = math.min(s.tw, x + w - 1), math.min(s.th, y + h - 1)
        for ty = y1, y2 do
            for tx = x1, x2 do
                s.bufCh[ty][tx] = " "
                s.bufFg[ty][tx] = fg or "0"
                s.bufBg[ty][tx] = bg or "f"
            end
        end
        self.drawCalls = self.drawCalls + 1
    end

    -- Совместимость с рендером терминального UI
    function T:termReset() self:resetBuffer(self.active, "f") end
    function T:termSize() local s = self.active; return s and s.tw or 1, s and s.th or 1 end
    function T:termFill(x, y, w, h, bg) self:fillCells(self.active, x, y, w, h, bg) end
    function T:termSet(x, y, ch, fg, bg) self:setCell(self.active, x, y, ch, fg, bg) end
    function T:termWrite(x, y, text, fg, bg) self:writeCells(self.active, x, y, text, fg, bg) end

    -- Логические операции backend-слоя (координаты — условные пиксели 6x9 на ячейку)
    function T:clear(r, g, b)
        local s = self.active
        if not s then return false end
        self:resetBuffer(s, self:nearestHex(r, g, b))
        return true
    end

    function T:rect(x, y, w, h, r, g, b)
        local s = self.active
        if not s then return false end
        local hex = self:nearestHex(r, g, b)
        local cw, ch = self.cellW, self.cellH
        local x1 = math.max(1, math.floor((tonumber(x) or 0) / cw) + 1)
        local y1 = math.max(1, math.floor((tonumber(y) or 0) / ch) + 1)
        local x2 = math.min(s.tw, math.floor(((tonumber(x) or 0) + (tonumber(w) or 0) - 1) / cw) + 1)
        local y2 = math.min(s.th, math.floor(((tonumber(y) or 0) + (tonumber(h) or 0) - 1) / ch) + 1)
        for ty = y1, y2 do
            local row = s.bufBg[ty]
            local chr = s.bufCh[ty]
            for tx = x1, x2 do row[tx] = hex; chr[tx] = " " end
        end
        self.drawCalls = self.drawCalls + 1
        return true
    end

    function T:text(txt, x, y, r, g, b)
        local s = self.active
        if not s then return false end
        local hex = self:nearestHex(r, g, b)
        local tx = math.floor((tonumber(x) or 0) / self.cellW + 0.5) + 1
        local ty = math.floor((tonumber(y) or 0) / self.cellH + 0.5) + 1
        self:writeCells(s, tx, ty, txt, hex, nil)
        return true
    end

    function T:icon(name, x, y, size, r, g, b)
        local glyph = "*"
        if type(Icons) == "table" and type(Icons.term) == "function" then glyph = tostring(Icons.term(name)) end
        local s = self.active
        if not s then return false end
        local tx = math.floor((tonumber(x) or 0) / self.cellW + 0.5) + 1
        local ty = math.floor((tonumber(y) or 0) / self.cellH + 0.5) + 1
        self:writeCells(s, tx, ty, glyph, self:nearestHex(r, g, b), nil)
        return true
    end

    function T:blit(text, fg, bg, x, y)
        local s = self.active
        if not s then return false end
        self:writeCells(s, x or 1, y or 1, text, fg, bg)
        return true
    end

    function T:getSize(surface)
        local s = self:getSurface(surface)
        return s and s.tw or 0, s and s.th or 0
    end

    function T:getMonitors()
        local out = {}
        for _, s in ipairs(self.surfaces or {}) do out[#out + 1] = s end
        return out
    end

    -- Сдвиг/обрезка прямоугольной области строк (для Pocket-раскладок Top/Bottom)
    function T:termMoveRows(srcY, srcH, dstY, clearFrom, clearTo, bgHex)
        local s = self.active
        if not s then return false end
        self:ensureBuffer(s)
        srcY, srcH, dstY = math.floor(tonumber(srcY) or 1), math.max(0, math.floor(tonumber(srcH) or 0)), math.floor(tonumber(dstY) or 1)
        local snap = { ch = {}, fg = {}, bg = {} }
        for r = 1, srcH do
            local sy = srcY + r - 1
            if sy >= 1 and sy <= s.th and s.bufCh[sy] then
                local ch, fg, b = {}, {}, {}
                for x = 1, s.tw do ch[x], fg[x], b[x] = s.bufCh[sy][x], s.bufFg[sy][x], s.bufBg[sy][x] end
                snap.ch[r], snap.fg[r], snap.bg[r] = ch, fg, b
            end
        end
        local cf, ct = math.floor(tonumber(clearFrom) or 1), math.floor(tonumber(clearTo) or 0)
        local bg = bgHex or "f"
        for y = cf, ct do
            if y >= 1 and y <= s.th and s.bufCh[y] then
                for x = 1, s.tw do
                    s.bufCh[y][x] = " "; s.bufFg[y][x] = "0"; s.bufBg[y][x] = bg
                end
            end
        end
        for r = 1, srcH do
            local dy = dstY + r - 1
            if snap.ch[r] and dy >= 1 and dy <= s.th then
                s.bufCh[dy], s.bufFg[dy], s.bufBg[dy] = snap.ch[r], snap.fg[r], snap.bg[r]
            end
        end
        self.drawCalls = self.drawCalls + 1
        return true
    end

    function T:present(surface)
        local s = self:getSurface(surface)
        if not s or not s.target then return false end
        self:ensureBuffer(s)
        local target = s.target
        local any = false
        local canBlit = type(target.blit) == "function"
        local canWrite = type(target.write) == "function"
        local canPos = type(target.setCursorPos) == "function"
        for y = 1, s.th do
            local text = safeText(table.concat(s.bufCh[y]))
            local fg = table.concat(s.bufFg[y])
            local bg = table.concat(s.bufBg[y])
            pcall(canPos and target.setCursorPos or function() end, 1, y)
            local ok = false
            if canBlit then ok = pcall(target.blit, text, fg, bg) end
            if not ok and canWrite then
                ok = pcall(target.write, text)
            end
            if ok then any = true end
        end
        if any then
            self.presentCalls = self.presentCalls + 1
            self.lastPresentSurface = s.id
        end
        return any
    end

    function T:updateDisplay(surface) return self:present(surface) end

    -- Единый backend API для модулей
    function T:modeName() return "Terminal" end
    function T:isGpu() return false end

    return T
end

return B
