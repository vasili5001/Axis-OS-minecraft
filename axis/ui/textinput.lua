-- axis/ui/textinput.lua — единый UTF-8-безопасный текстовый ввод Axis 1.
-- Используется в Notes (многострочный), Chat и Console (однострочные).
-- Курсор и выделение хранятся в индексах UTF-8 символов (слоты 1..len+1),
-- поэтому русские буквы не разрезаются. Поддерживаются EN/RU раскладка (ЙЦУКЕН),
-- выделение Shift+стрелки, Ctrl+A, копирование/вставка (Ctrl+C/V/X).

local TI = {}

local RU_MAP = {
    q = "й", w = "ц", e = "у", r = "к", t = "е", y = "н", u = "г", i = "ш", o = "щ", p = "з",
    ["["] = "х", ["]"] = "ъ",
    a = "ф", s = "ы", d = "в", f = "а", g = "п", h = "р", j = "о", k = "л", l = "д",
    [";"] = "ж", ["'"] = "э",
    z = "я", x = "ч", c = "с", v = "м", b = "и", n = "т", m = "ь", [","] = "б", ["."] = "ю", ["/"] = ".",
    ["`"] = "ё",
    Q = "Й", W = "Ц", E = "У", R = "К", T = "Е", Y = "Н", U = "Г", I = "Ш", O = "Щ", P = "З",
    ["{"] = "Х", ["}"] = "Ъ",
    A = "Ф", S = "Ы", D = "В", F = "А", G = "П", H = "Р", J = "О", K = "Л", L = "Д",
    [":"] = "Ж", ['"'] = "Э",
    Z = "Я", X = "Ч", C = "С", V = "М", B = "И", N = "Т", M = "Ь", ["<"] = "Б", [">"] = "Ю", ["?"] = ",",
    ["~"] = "Ё",
}

local function utf8Chars(s)
    s = tostring(s or "")
    local chars, i, n = {}, 1, #s
    while i <= n do
        local b = s:byte(i)
        local len = 1
        if b >= 240 then len = 4
        elseif b >= 224 then len = 3
        elseif b >= 192 then len = 2 end
        if i + len - 1 > n then len = 1 end
        -- Проверяем continuation-байты, иначе считаем байт отдельным (без падений)
        if len > 1 then
            local ok = true
            for k = 1, len - 1 do
                local cb = s:byte(i + k)
                if not cb or cb < 128 or cb > 191 then ok = false break end
            end
            if not ok then len = 1 end
        end
        chars[#chars + 1] = s:sub(i, i + len - 1)
        i = i + len
    end
    return chars
end

function TI.chars(s) return utf8Chars(s) end

function TI.len(s)
    return #utf8Chars(s)
end

-- UTF-8 подстрока по номерам символов (как string.sub, но по символам)
function TI.sub(s, i, j)
    local chars = utf8Chars(s)
    local n = #chars
    i = tonumber(i) or 1
    j = tonumber(j) or n
    if i < 0 then i = n + i + 1 end
    if j < 0 then j = n + j + 1 end
    if i < 1 then i = 1 end
    if j > n then j = n end
    if i > j then return "" end
    return table.concat(chars, "", i, j)
end

function TI.backspaceStr(s)
    local chars = utf8Chars(s)
    if #chars == 0 then return "" end
    table.remove(chars)
    return table.concat(chars)
end

function TI.mapChar(ch, layout)
    if layout ~= "RU" then return ch end
    if type(ch) ~= "string" or ch == "" then return ch end
    if #ch > 1 or ch:byte(1) >= 128 then return ch end -- уже UTF-8 (кириллица и т.п.)
    return RU_MAP[ch] or ch
end

function TI.mapText(text, layout)
    local s = tostring(text or "")
    if layout ~= "RU" then return s end
    local out = {}
    for _, ch in ipairs(utf8Chars(s)) do
        out[#out + 1] = TI.mapChar(ch, layout)
    end
    return table.concat(out)
end

function TI.normalizeNewlines(text, singleLine)
    local t = tostring(text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    if singleLine then t = t:gsub("\n", " ") end
    return t
end

-- ===== Поля ввода =====

function TI.new(opts)
    opts = opts or {}
    local f = {
        id = opts.id or "input",
        multiline = opts.multiline == true,
        maxLen = math.max(1, math.floor(tonumber(opts.maxLen) or 4096)),
        layout = (tostring(opts.layout or "EN"):upper() == "RU") and "RU" or "EN",
        text = "",
        cursor = 1,
        anchor = nil,
        scroll = 0,
    }
    TI.setText(f, tostring(opts.text or ""), opts.cursorToEnd ~= false)
    return f
end

function TI.setText(f, text, cursorToEnd)
    if type(f) ~= "table" then return end
    local t = TI.normalizeNewlines(text, not f.multiline)
    local chars = utf8Chars(t)
    if #chars > (f.maxLen or 4096) then
        local cut = {}
        for i = 1, f.maxLen do cut[i] = chars[i] end
        chars = cut
    end
    f.text = table.concat(chars)
    local len = #chars
    if cursorToEnd == false then f.cursor = 1 else f.cursor = len + 1 end
    f.anchor = nil
    f.scroll = 0
end

function TI.clear(f)
    TI.setText(f, "", true)
end

function TI.getText(f)
    if type(f) ~= "table" then return "" end
    return f.text or ""
end

function TI.setLayout(f, layout)
    if type(f) ~= "table" then return false end
    local l = tostring(layout or ""):upper()
    f.layout = (l == "RU") and "RU" or "EN"
    return true
end

function TI.toggleLayout(f)
    if type(f) ~= "table" then return nil end
    TI.setLayout(f, f.layout == "RU" and "EN" or "RU")
    return f.layout
end

function TI.selectionRange(f)
    if type(f) ~= "table" then return nil end
    if f.anchor == nil or f.anchor == f.cursor then return nil end
    if f.anchor < f.cursor then return f.anchor, f.cursor end
    return f.cursor, f.anchor
end

function TI.hasSelection(f)
    return TI.selectionRange(f) ~= nil
end

function TI.clearSelection(f)
    if type(f) ~= "table" then return end
    local s, e = TI.selectionRange(f)
    if s then f.cursor = s end
    f.anchor = nil
end

function TI.selectedText(f)
    local s, e = TI.selectionRange(f)
    if not s then return "" end
    if e <= s then return "" end
    return TI.sub(f.text or "", s, e - 1)
end

function TI.selectAll(f)
    if type(f) ~= "table" then return false end
    local len = TI.len(f.text or "")
    f.anchor = 1
    f.cursor = len + 1
    if f.anchor == f.cursor then f.anchor = nil end
    return true
end

-- Замена диапазона слотов [s, e) на insert; возвращает true при изменении
function TI.replaceRange(f, s, e, insert)
    local chars = utf8Chars(f.text or "")
    local len = #chars
    s = math.max(1, math.min(len + 1, math.floor(tonumber(s) or 1)))
    e = math.max(s, math.min(len + 1, math.floor(tonumber(e) or s)))
    local newChars = utf8Chars(insert or "")
    local removed = e - s
    local remain = len - removed
    local allowed = math.max(0, (f.maxLen or 4096) - remain)
    if #newChars > allowed then
        local cut = {}
        for i = 1, allowed do cut[i] = newChars[i] end
        newChars = cut
    end
    if removed == 0 and #newChars == 0 then return false end
    local out = {}
    for i = 1, s - 1 do out[#out + 1] = chars[i] end
    for _, c in ipairs(newChars) do out[#out + 1] = c end
    for i = e, len do out[#out + 1] = chars[i] end
    f.text = table.concat(out)
    f.cursor = s + #newChars
    f.anchor = nil
    return true
end

-- opts.raw = true — не применять раскладку (вставка); mapLayout=false — тоже без раскладки
function TI.insert(f, text, opts)
    if type(f) ~= "table" then return false end
    opts = opts or {}
    local t = TI.normalizeNewlines(text, not f.multiline)
    if opts.raw ~= true and opts.mapLayout ~= false then
        t = TI.mapText(t, f.layout)
    end
    if t == "" and not TI.hasSelection(f) then return false end
    local s, e = TI.selectionRange(f)
    if not s then s, e = f.cursor, f.cursor end
    return TI.replaceRange(f, s, e, t)
end

function TI.typeChar(f, ch)
    if type(f) ~= "table" or type(ch) ~= "string" or ch == "" then return false end
    return TI.insert(f, ch, { mapLayout = true })
end

function TI.insertNewline(f)
    if type(f) ~= "table" or not f.multiline then return false end
    return TI.insert(f, "\n", { raw = true })
end

function TI.paste(f, text)
    if type(f) ~= "table" then return false end
    local t = TI.normalizeNewlines(text, not f.multiline)
    if t == "" then return false end
    return TI.insert(f, t, { raw = true })
end

function TI.backspace(f)
    if type(f) ~= "table" then return false end
    local s, e = TI.selectionRange(f)
    if s then return TI.replaceRange(f, s, e, "") end
    local c = math.floor(tonumber(f.cursor) or 1)
    if c <= 1 then return false end
    return TI.replaceRange(f, c - 1, c, "")
end

function TI.delete(f)
    if type(f) ~= "table" then return false end
    local s, e = TI.selectionRange(f)
    if s then return TI.replaceRange(f, s, e, "") end
    local c = math.floor(tonumber(f.cursor) or 1)
    local len = TI.len(f.text or "")
    if c > len then return false end
    return TI.replaceRange(f, c, c + 1, "")
end

function TI.lines(f)
    local chars = utf8Chars(f.text or "")
    local len = #chars
    local lines = {}
    local start = 1
    for i = 1, len do
        if chars[i] == "\n" then
            lines[#lines + 1] = {
                start = start,
                stop = i,
                text = table.concat(chars, "", start, i - 1),
            }
            start = i + 1
        end
    end
    lines[#lines + 1] = {
        start = start,
        stop = len + 1,
        text = table.concat(chars, "", start, len),
    }
    return lines
end

function TI.lineIndexAt(f, cursor)
    local lines = TI.lines(f)
    local slot = math.max(1, math.min(TI.len(f.text or "") + 1, math.floor(tonumber(cursor) or 1)))
    for i, ln in ipairs(lines) do
        local last = (i == #lines) and ln.stop or ln.stop
        if slot >= ln.start and (slot <= last or i == #lines) then
            if i < #lines and slot > ln.stop then
                -- курсор после новой строки — следующая строка
            else
                return i, lines
            end
        end
    end
    return #lines, lines
end

function TI.move(f, dir, selectMode)
    if type(f) ~= "table" then return false end
    local len = TI.len(f.text or "")
    local oldCursor, oldAnchor = f.cursor, f.anchor
    local function withSelect(target)
        if selectMode then
            if f.anchor == nil then f.anchor = f.cursor end
            f.cursor = target
            if f.anchor == f.cursor then f.anchor = nil end
        else
            f.anchor = nil
            f.cursor = target
        end
    end
    if dir == "left" then
        if selectMode then
            withSelect(math.max(1, f.cursor - 1))
        else
            local s, e = TI.selectionRange(f)
            if s then f.cursor = s; f.anchor = nil
            else f.cursor = math.max(1, f.cursor - 1) end
        end
    elseif dir == "right" then
        if selectMode then
            withSelect(math.min(len + 1, f.cursor + 1))
        else
            local s, e = TI.selectionRange(f)
            if s then f.cursor = e; f.anchor = nil
            else f.cursor = math.min(len + 1, f.cursor + 1) end
        end
    elseif dir == "home" or dir == "end" then
        local idx, lines = TI.lineIndexAt(f, f.cursor)
        local ln = lines[idx]
        local target = (dir == "home") and ln.start or ln.stop
        if selectMode then withSelect(target)
        else f.cursor = target; f.anchor = nil end
    elseif dir == "up" or dir == "down" then
        if not f.multiline then return false end
        local idx, lines = TI.lineIndexAt(f, f.cursor)
        local cur = lines[idx]
        local col = f.cursor - cur.start
        local targetIdx = idx + ((dir == "up") and -1 or 1)
        if targetIdx < 1 or targetIdx > #lines then
            -- У края: как Home/End
            local target = (dir == "up") and 1 or (len + 1)
            if selectMode then withSelect(target) else f.cursor = target; f.anchor = nil end
        else
            local tln = lines[targetIdx]
            local target = tln.start + math.min(col, tln.stop - tln.start)
            if selectMode then withSelect(target) else f.cursor = target; f.anchor = nil end
        end
    else
        return false
    end
    return f.cursor ~= oldCursor or f.anchor ~= oldAnchor
end

-- Копируемое содержимое: выделение, иначе текущая строка (или вся строка в однострочном)
function TI.copyText(f)
    if type(f) ~= "table" then return "" end
    local s, e = TI.selectionRange(f)
    if s then return TI.sub(f.text or "", s, e - 1) end
    if f.multiline then
        local idx, lines = TI.lineIndexAt(f, f.cursor)
        return (lines[idx] and lines[idx].text) or ""
    end
    return f.text or ""
end

function TI.cutText(f)
    if type(f) ~= "table" then return "" end
    local txt = TI.copyText(f)
    local s, e = TI.selectionRange(f)
    if s then
        TI.replaceRange(f, s, e, "")
    elseif f.multiline then
        local idx, lines = TI.lineIndexAt(f, f.cursor)
        local ln = lines[idx]
        if ln then TI.replaceRange(f, ln.start, ln.stop, "") end
    else
        TI.replaceRange(f, 1, TI.len(f.text or "") + 1, "")
    end
    return txt
end

return TI
