-- Axis: тактильные утилиты (UTF-8, транслитерация, направление прокрутки, цифровые клавиши)

local T = {}

-- Разбивает UTF-8 строку на массив символов
function T.utf8Chars(s)
    s = tostring(s or "")
    local chars = {}
    local i, len = 1, #s
    while i <= len do
        local b = s:byte(i)
        local step = 1
        if b >= 240 then step = 4
        elseif b >= 224 then step = 3
        elseif b >= 192 then step = 2 end
        chars[#chars + 1] = s:sub(i, math.min(len, i + step - 1))
        i = i + step
    end
    return chars
end

-- Количество символов UTF-8 в строке
function T.utf8Len(s)
    return #T.utf8Chars(s)
end

-- Подстрока по индексам символов (с поддержкой отрицательных индексов)
function T.utf8Sub(s, i, j)
    local chars = T.utf8Chars(s)
    local n = #chars
    i = i or 1
    j = j or n
    if i < 0 then i = n + i + 1 end
    if j < 0 then j = n + j + 1 end
    i = math.max(1, i)
    j = math.min(n, j)
    if i > j then return "" end
    return table.concat(chars, "", i, j)
end

-- Удаляет последний символ UTF-8
function T.utf8Backspace(s)
    local chars = T.utf8Chars(s)
    if #chars == 0 then return "" end
    table.remove(chars)
    return table.concat(chars)
end

-- Таблица транслитерации: русская буква -> один латинский символ
local CYR_TO_LATIN = {
    ["а"] = "a", ["б"] = "b", ["в"] = "v", ["г"] = "g", ["д"] = "d",
    ["е"] = "e", ["ё"] = "e", ["ж"] = "j", ["з"] = "z", ["и"] = "i",
    ["й"] = "y", ["к"] = "k", ["л"] = "l", ["м"] = "m", ["н"] = "n",
    ["о"] = "o", ["п"] = "p", ["р"] = "r", ["с"] = "s", ["т"] = "t",
    ["у"] = "u", ["ф"] = "f", ["х"] = "h", ["ц"] = "c", ["ч"] = "4",
    ["ш"] = "w", ["щ"] = "q", ["ъ"] = "'", ["ы"] = "y", ["ь"] = "'",
    ["э"] = "e", ["ю"] = "u", ["я"] = "z",
    ["А"] = "A", ["Б"] = "B", ["В"] = "V", ["Г"] = "G", ["Д"] = "D",
    ["Е"] = "E", ["Ё"] = "E", ["Ж"] = "J", ["З"] = "Z", ["И"] = "I",
    ["Й"] = "Y", ["К"] = "K", ["Л"] = "L", ["М"] = "M", ["Н"] = "N",
    ["О"] = "O", ["П"] = "P", ["Р"] = "R", ["С"] = "S", ["Т"] = "T",
    ["У"] = "U", ["Ф"] = "F", ["Х"] = "H", ["Ц"] = "C", ["Ч"] = "4",
    ["Ш"] = "W", ["Щ"] = "Q", ["Ъ"] = "'", ["Ы"] = "Y", ["Ь"] = "'",
    ["Э"] = "E", ["Ю"] = "U", ["Я"] = "Z",
}

-- Транслитерация одного символа (ASCII возвращается без изменений)
function T.translitChar(ch)
    ch = tostring(ch or "")
    if #ch == 1 then return ch end
    return CYR_TO_LATIN[ch] or "?"
end

-- Транслитерация строки посимвольно
function T.translit(s)
    s = tostring(s)
    local chars = T.utf8Chars(s)
    local out = {}
    for i = 1, #chars do
        out[i] = T.translitChar(chars[i])
    end
    return table.concat(out)
end

-- Поля таблицы, где может лежать направление прокрутки
local SCROLL_FIELDS = { "direction", "button", "delta", "scroll", "dir", "value" }

-- Обрезка пробелов по краям строки
local function trimStr(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Нормализация скалярного значения: 1 — вниз, -1 — вверх, nil — неизвестно
-- (сырые числовые значения DirectGPU/CraftOS: -1 — вниз, +1 — вверх)
local function normalizeScrollScalar(v)
    local tv = type(v)
    if tv == "number" then
        if v < 0 then return 1 end
        if v > 0 then return -1 end
        return nil
    elseif tv == "boolean" then
        if v then return -1 end
        return 1
    elseif tv == "string" then
        local s = trimStr(v):lower()
        if s == "down" or s == "scroll_down" or s == "wheel_down" or s == "+" then return 1 end
        if s == "up" or s == "scroll_up" or s == "wheel_up" or s == "-" then return -1 end
        local num = tonumber(s)
        if num then
            if num < 0 then return 1 end
            if num > 0 then return -1 end
        end
        return nil
    end
    return nil
end

-- Рекурсивная нормализация с защитой от зацикливания (не более одного уровня таблиц)
local function normalizeScrollLevel(v, depth)
    if type(v) == "table" then
        if depth <= 0 then return nil end
        -- Поле direction уже каноническое: +1/down — вниз, -1/up — вверх
        local d0 = v.direction
        if type(d0) == "number" then
            if d0 > 0 then return 1 end
            if d0 < 0 then return -1 end
        elseif type(d0) == "string" then
            local s0 = trimStr(d0):lower()
            local n0 = tonumber(s0)
            if n0 then
                if n0 > 0 then return 1 end
                if n0 < 0 then return -1 end
            else
                local r0 = normalizeScrollScalar(d0)
                if r0 ~= nil then return r0 end
            end
        elseif d0 ~= nil then
            local r0 = normalizeScrollScalar(d0)
            if r0 ~= nil then return r0 end
        end
        for i = 2, #SCROLL_FIELDS do
            local r = normalizeScrollLevel(v[SCROLL_FIELDS[i]], depth - 1)
            if r ~= nil then return r end
        end
        local r = normalizeScrollLevel(v[2], depth - 1)
        if r ~= nil then return r end
        return nil
    end
    return normalizeScrollScalar(v)
end

-- Нормализует направление прокрутки из числа, строки, boolean или таблицы события
function T.normalizeScrollDir(raw)
    return normalizeScrollLevel(raw, 1)
end

-- Названия цифровых клавиш в таблице keys ComputerCraft
local DIGIT_KEY_NAMES = { "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine" }

-- Строит карту keyCode -> цифра (0..9) для обычных и numPad-клавиш
function T.buildKeyDigits(keys)
    local map = {}
    if type(keys) ~= "table" then return map end
    for d = 0, 9 do
        local code = keys[DIGIT_KEY_NAMES[d + 1]]
        if code ~= nil then map[code] = d end
        local padCode = keys["numPad" .. tostring(d)]
        if padCode ~= nil then map[padCode] = d end
    end
    return map
end

return T
