-- axis/font.lua — векторный шрифт Axis для кириллицы и спецсимволов.
-- DirectGPU 1.0.25 рисует шрифтом только ASCII 32..126 (атлас 512x512 в моде),
-- поэтому русский текст рисуем сами: «капсулы» из drawRoundedRect и отрезки
-- drawLine. Метрики согласованы с Arial из DirectGPU: базовая линия
-- y + 0.905*size, высота заглавных 7/9.8*size, строчных 5.1/9.8*size.
-- ASCII-фрагменты смешанных строк по-прежнему рисует gpu.drawText.

local F = {}
local G = {}
local CD = {}
local add

do
    local function H(y, x1, x2) return { x1, y, x2, y } end
    local function V(x, y1, y2) return { x, y1, x, y2 } end
    local function D(x1, y1, x2, y2) return { x1, y1, x2, y2 } end
    local function Pt(x, y, k) return { x, y, x, y, k } end

    -- ch, advance (в единицах сетки), штрихи. Сетка: базовая линия y=0,
    -- верх строчных y=-5.1, верх заглавных y=-7, нижний выносной y=+2.2.
    add = function(ch, adv, ...)
        G[ch] = { adv = adv, strokes = { ... } }
    end

    -- ===== строчные =====
    add("а", 6.0, H(-5.1,1.0,3.2), H(0,1.0,3.2), V(0,-4.1,-1.0), V(4.2,-5.1,0))
    add("б", 6.0, H(-7,0,4.2), V(0,-7,-0.9), H(-4.6,0.2,3.2), H(0,1.0,3.2), V(4.2,-3.6,-0.9))
    add("в", 6.15, V(0,-7,0), H(-7,0,3.2), H(-3.7,0,2.9), H(0,0,3.2), V(3.2,-6.0,-4.4), V(4.2,-2.9,-0.9))
    add("г", 5.3, H(-5.1,0,3.5), V(0,-5.1,0))
    add("д", 6.5, H(-5.2,1.0,4.0), V(1.0,-4.1,-0.9), V(4.0,-5.2,0), H(0,0,4.6), V(0.3,0,2.1), V(4.3,0,2.1))
    add("е", 6.0, H(-5.1,0,4.2), H(-2.55,0,4.2), H(0,0,4.2), V(0,-4.1,-1.0), V(4.2,-4.0,-3.4))
    add("ё", 6.0, H(-5.1,0,4.2), H(-2.55,0,4.2), H(0,0,4.2), V(0,-4.1,-1.0), V(4.2,-4.0,-3.4), Pt(1.2,-6.5), Pt(3.0,-6.5))
    add("ж", 7.65, V(2.9,-5.1,0), D(2.9,-2.9,0.2,-5.0), D(2.9,-2.1,0.2,-0.1), D(2.9,-2.9,5.6,-5.0), D(2.9,-2.1,5.6,-0.1))
    add("з", 5.8, H(-5.1,0.7,3.3), H(-2.55,1.4,3.1), H(0,0.7,3.3), V(3.6,-4.1,-0.9))
    add("и", 6.1, V(0,-5.1,0), V(4.3,-5.1,0), D(4.1,-4.6,0.2,-0.4))
    add("й", 6.1, V(0,-5.1,0), V(4.3,-5.1,0), D(4.1,-4.6,0.2,-0.4), D(1.0,-6.6,2.1,-6.1), D(2.1,-6.1,3.3,-6.6))
    add("к", 6.0, V(0,-5.1,0), D(4.0,-5.0,0.2,-2.7), D(1.3,-2.9,4.2,-0.1))
    add("л", 6.2, H(-5.1,1.0,4.4), V(4.4,-5.1,0), D(1.2,-4.7,0.1,-0.1))
    add("м", 7.1, V(0,-5.1,0), V(5.2,-5.1,0), D(0.1,-4.8,2.6,-1.5), D(5.1,-4.8,2.6,-1.5))
    add("н", 6.1, V(0,-5.1,0), V(4.3,-5.1,0), H(-2.55,0,4.3))
    add("о", 6.0, H(-5.1,1.0,3.2), H(0,1.0,3.2), V(0,-4.1,-1.0), V(4.2,-4.1,-1.0))
    add("п", 6.1, H(-5.1,0,4.3), V(0,-5.1,0), V(4.3,-5.1,0))
    add("р", 5.95, V(0,-5.1,2.3), H(-5.1,1.0,3.2), H(-1.5,1.0,3.2), V(4.2,-4.1,-2.5))
    add("с", 5.8, H(-5.1,1.0,3.6), H(0,1.0,3.6), V(0,-4.1,-1.0))
    add("т", 6.0, H(-5.1,0,4.2), V(2.1,-5.1,0))
    add("у", 6.0, D(0.2,-5.1,2.6,-1.3), D(4.0,-5.1,1.1,2.2))
    add("ф", 6.9, V(2.5,-6.4,2.3), H(-4.2,0.2,4.8), H(-0.8,0.2,4.8), V(0.2,-3.4,-1.6), V(4.8,-3.4,-1.6))
    add("х", 5.9, D(0.2,-5.1,3.8,-0.1), D(3.8,-5.1,0.2,-0.1))
    add("ц", 6.4, V(0.4,-5.1,0), V(4.0,-5.1,0), H(0,0.2,4.2), V(4.0,-1.6,2.2))
    add("ч", 5.8, V(0,-5.1,-2.9), H(-2.9,0,4.0), V(4.0,-2.9,0))
    add("ш", 7.4, V(0,-5.1,0), V(2.8,-5.1,0), V(5.6,-5.1,0), H(0,0,5.6))
    add("щ", 7.8, V(0,-5.1,0), V(3.0,-5.1,0), V(6.0,-5.1,0), H(0,0,6.0), V(6.0,-1.6,2.2))
    add("ъ", 6.45, V(0.2,-7,0), H(-7,0.2,4.4), H(-3.9,0.2,4.4), H(0,0.2,4.4), V(4.4,-3.0,-0.9))
    add("ы", 7.5, V(0,-7,0), H(-3.9,0,3.6), H(0,0,3.6), V(3.6,-3.0,-0.9), V(5.2,-5.1,0))
    add("ь", 5.85, V(0,-5.1,0), H(-2.6,0,3.2), H(0,0,3.2), V(3.2,-1.9,-0.8))
    add("э", 6.0, H(-5.1,0.8,4.2), H(-2.55,0,4.2), H(0,0.8,4.2), V(4.2,-4.1,-1.0))
    add("ю", 8.1, V(0,-5.1,0), H(-2.55,0,2.6), V(2.4,-4.1,-1.0), H(-5.1,3.4,5.4), H(0,3.4,5.4), V(6.4,-4.1,-1.0))
    add("я", 6.0, V(4.2,-5.1,0), H(-5.1,0.9,4.2), H(-2.5,0.9,4.2), V(0.9,-4.0,-3.3), D(1.4,-2.6,0.1,-0.1))

    -- ===== заглавные =====
    add("А", 7.0, D(0.2,0,2.6,-6.9), D(5.0,0,2.6,-6.9), H(-2.5,1.2,4.0))
    add("Б", 6.2, V(0,-7,0), H(-7,0,4.0), H(-3.5,0,3.6), H(0,0,4.0), V(4.0,-2.8,-0.9))
    add("В", 6.2, V(0,-7,0), H(-7,0,3.2), H(-3.6,0,3.0), H(0,0,3.3), V(3.3,-6.0,-4.3), V(4.0,-2.9,-0.9))
    add("Г", 5.8, H(-7,0,4.0), V(0,-7,0))
    add("Д", 7.0, H(-7,1.1,4.1), D(1.1,-6.7,0.3,-0.1), D(4.1,-6.8,4.9,-0.1), H(0,0.1,5.2), V(0.4,0,2.3), V(4.9,0,2.3))
    add("Е", 6.0, V(0,-7,0), H(-7,0,4.2), H(-3.5,0,3.4), H(0,0,4.2))
    add("Ё", 6.0, V(0,-7,0), H(-7,0,4.2), H(-3.5,0,3.4), H(0,0,4.2), Pt(1.2,-8.6), Pt(3.0,-8.6))
    add("Ж", 8.0, V(3.1,-7,0), D(3.1,-3.4,0.2,-6.9), D(3.1,-2.4,0.2,-0.1), D(3.1,-3.4,6.0,-6.9), D(3.1,-2.4,6.0,-0.1))
    add("З", 6.0, H(-7,0.8,3.4), H(-3.5,1.4,3.2), H(0,0.8,3.4), V(3.6,-5.8,-0.9))
    add("И", 6.2, V(0,-7,0), V(4.4,-7,0), D(4.2,-6.4,0.2,-0.5))
    add("Й", 6.2, V(0,-7,0), V(4.4,-7,0), D(4.2,-6.4,0.2,-0.5), D(1.0,-8.5,2.2,-8.0), D(2.2,-8.0,3.4,-8.5))
    add("К", 6.2, V(0,-7,0), D(4.2,-6.9,0.2,-3.5), D(1.2,-3.8,4.4,-0.1))
    add("Л", 6.4, H(-7,1.1,4.6), V(4.6,-7,0), D(1.2,-6.5,0.1,-0.1))
    add("М", 7.4, V(0,-7,0), V(5.6,-7,0), D(0.1,-6.4,2.8,-1.6), D(5.5,-6.4,2.8,-1.6))
    add("Н", 6.2, V(0,-7,0), V(4.4,-7,0), H(-3.5,0,4.4))
    add("О", 6.4, H(-7,1.1,3.5), H(0,1.1,3.5), V(0,-5.8,-1.2), V(4.6,-5.8,-1.2))
    add("П", 6.2, H(-7,0,4.4), V(0,-7,0), V(4.4,-7,0))
    add("Р", 6.2, V(0,-7,0), H(-7,0,3.3), H(-3.3,0,3.3), V(4.2,-6.0,-2.0))
    add("С", 6.0, H(-7,1.1,3.6), H(0,1.1,3.6), V(0,-5.8,-1.2))
    add("Т", 6.4, H(-7,0,4.6), V(2.3,-7,0))
    add("У", 6.2, D(0.2,-7,2.8,-2.3), D(4.2,-7,1.2,2.2))
    add("Ф", 7.0, V(2.6,-7,2.2), H(-4.7,0.2,5.0), H(-1.2,0.2,5.0), V(0.2,-3.6,-2.0), V(5.0,-3.6,-2.0))
    add("Х", 6.2, D(0.2,-7,4.2,-0.1), D(4.2,-7,0.2,-0.1))
    add("Ц", 6.6, V(0.4,-7,0), V(4.2,-7,0), H(0,0.2,4.4), V(4.2,-1.8,2.2))
    add("Ч", 6.2, V(0,-7,-3.4), H(-3.4,0,4.4), V(4.4,-3.4,0))
    add("Ш", 7.8, V(0,-7,0), V(3.0,-7,0), V(6.0,-7,0), H(0,0,6.0))
    add("Щ", 8.2, V(0,-7,0), V(3.2,-7,0), V(6.4,-7,0), H(0,0,6.4), V(6.4,-1.8,2.2))
    add("Ъ", 6.6, V(0.2,-7,0), H(-7,0.2,4.6), H(-3.5,0.2,4.6), H(0,0.2,4.6), V(4.6,-3.0,-0.9))
    add("Ы", 7.8, V(0,-7,0), H(-3.5,0,3.8), H(0,0,3.8), V(3.8,-3.0,-0.9), V(5.4,-7,0))
    add("Ь", 6.0, V(0,-7,0), H(-3.5,0,3.4), H(0,0,3.4), V(3.4,-3.0,-0.9))
    add("Э", 6.2, H(-7,0.8,4.4), H(-3.5,0,4.4), H(0,0.8,4.4), V(4.4,-5.8,-1.2))
    add("Ю", 8.4, V(0,-7,0), H(-3.5,0,2.6), V(2.5,-5.8,-1.2), H(-7,3.5,5.6), H(0,3.5,5.6), V(6.6,-5.8,-1.2))
    add("Я", 6.2, V(4.4,-7,0), H(-7,0.9,4.4), H(-3.3,0.9,4.4), V(0.9,-5.9,-3.8), D(1.5,-3.4,0.1,-0.1))

    -- ===== цифры и двоеточие (для часов) =====
    add("0", 5.9, H(-7,1.0,3.4), H(0,1.0,3.4), V(0,-5.8,-1.2), V(4.4,-5.8,-1.2))
    add("1", 4.4, V(1.9,-7,0), D(0.4,-5.1,1.9,-6.9))
    add("2", 5.9, H(-7,0.8,3.6), V(4.2,-5.9,-4.3), D(4.0,-3.9,0.5,-0.7), H(0,0.2,4.4))
    add("3", 5.9, H(-7,0.8,3.4), H(-3.5,1.4,3.2), H(0,0.8,3.4), V(3.6,-5.8,-0.9))
    add("4", 5.9, V(3.4,-7,0), D(3.2,-6.6,0.3,-2.6), H(-2.7,0,4.4))
    add("5", 5.9, H(-7,0.4,3.6), V(0.4,-7,-3.9), H(-3.7,0.4,3.2), V(3.8,-2.9,-0.9), H(0,0.6,3.4))
    add("6", 5.9, H(-7,1.0,3.4), V(0,-5.8,-1.0), H(-3.5,0,3.2), H(0,0,3.2), V(4.2,-2.5,-1.0))
    add("7", 5.9, H(-7,0,4.2), D(4.0,-6.7,1.4,-0.1))
    add("8", 5.9, H(-7,1.0,3.2), H(-3.5,1.0,3.2), H(0,1.0,3.2), V(0,-5.8,-1.0), V(4.2,-5.8,-1.0))
    add("9", 5.9, H(-7,1.0,3.2), V(4.2,-5.8,-1.0), H(-3.5,0,3.2), H(0,0.9,3.2), V(0,-5.8,-4.2))
    add(":", 2.8, Pt(0.9,-4.0), Pt(0.9,-1.0))

    -- ===== пунктуация и символы =====
    add("«", 4.6, D(2.8,-4.4,0.4,-2.6), D(0.4,-2.6,2.8,-0.8))
    add("»", 4.6, D(0.4,-4.4,2.8,-2.6), D(2.8,-2.6,0.4,-0.8))
    add("—", 6.4, H(-2.6,0,4.6))
    add("–", 5.2, H(-2.6,0,3.4))
    add("−", 5.2, H(-2.6,0,3.4))
    add("…", 6.6, Pt(0.4,-0.6), Pt(2.5,-0.6), Pt(4.6,-0.6))
    add("№", 7.6, V(0.2,-6.5,-0.1), V(3.6,-6.5,-0.1), D(0.3,-6.3,3.5,-0.3), H(-6.6,4.6,5.8), H(-4.6,4.6,5.8), V(4.4,-6.4,-4.8), V(6.0,-6.4,-4.8))
    add("±", 6.2, H(-3.6,0.4,4.0), V(2.2,-5.6,-1.6), H(-1.1,0.4,4.0))
    add("×", 5.6, D(0.3,-4.8,3.5,-1.2), D(3.5,-4.8,0.3,-1.2))
    add("•", 3.4, Pt(0.9,-2.7,1.9))
    add("·", 2.6, Pt(0.9,-2.7,1.35))
    add("←", 7.0, H(-2.6,0.3,5.0), D(2.4,-5.0,0.3,-2.6), D(2.4,-0.2,0.3,-2.6))
    add("→", 7.0, H(-2.6,0.2,4.9), D(2.8,-5.0,4.9,-2.6), D(2.8,-0.2,4.9,-2.6))
    add("↑", 6.2, V(2.4,-7.2,0), D(0.2,-5.0,2.4,-7.2), D(4.6,-5.0,2.4,-7.2))
    add("↓", 6.2, V(2.4,-7.2,0), D(0.2,-2.2,2.4,0), D(4.6,-2.2,2.4,0))
    add("‹", 4.2, D(2.4,-4.6,0.3,-2.6), D(0.3,-2.6,2.4,-0.6))
    add("›", 4.2, D(0.3,-4.6,2.4,-2.6), D(2.4,-2.6,0.3,-0.6))
    add("’", 2.4, D(0.9,-6.9,0.4,-5.6), Pt(0.7,-5.3))
    add("‘", 2.4, D(0.9,-6.9,0.4,-5.6), Pt(0.7,-5.3))
    add("“", 4.0, D(1.0,-6.9,0.5,-5.6), Pt(0.8,-5.3), D(2.6,-6.9,2.1,-5.6), Pt(2.4,-5.3))
    add("”", 4.0, D(1.0,-6.9,0.5,-5.6), Pt(0.8,-5.3), D(2.6,-6.9,2.1,-5.6), Pt(2.4,-5.3))
    add("□", 5.4, H(-6.2,0.9,2.7), H(-0.8,0.9,2.7), V(0,-5.3,-1.7), V(3.6,-5.3,-1.7))
    add("≈", 6.4, D(0.2,-4.5,1.5,-5.0), D(1.5,-5.0,2.5,-4.5), D(2.5,-4.5,4.0,-5.0), D(0.2,-1.9,1.5,-2.4), D(1.5,-2.4,2.5,-1.9), D(2.5,-1.9,4.0,-2.4))
end

-- ===== крупные цифры часов =====
-- Координаты в той же сетке: 0..4.4 по ширине, верх -7, база 0.
-- ring  = эллиптическое кольцо (концентрические контуры drawEllipse)
-- bar   = горизонтальная/вертикальная капсула
-- poly  = толстая ломаная (сканлайн-заливка диагоналей + капсулы)
-- dot   = круглая точка (радиус в единицах)
do
    local function R(cx, cy, rx, ry) return { t = "ring", cx = cx, cy = cy, rx = rx, ry = ry } end
    local function B(x1, y1, x2, y2) return { t = "bar", x1 = x1, y1 = y1, x2 = x2, y2 = y2 } end
    local function P(...) return { t = "poly", pts = { ... } } end
    local function Dot(x, y, r) return { t = "dot", x = x, y = y, r = r } end

    CD["0"] = { adv = 5.9, ops = { R(2.2, -3.5, 2.25, 3.55) } }
    CD["1"] = { adv = 5.9, ops = { B(2.35, -7, 2.35, 0), P({ 0.8, -5.0 }, { 2.3, -6.85 }) } }
    CD["2"] = { adv = 5.9, ops = {
        P({ 0.8, -5.3 }, { 1.5, -6.55 }, { 2.6, -6.9 }, { 3.6, -6.3 }, { 4.0, -5.0 },
          { 3.6, -3.6 }, { 2.3, -2.2 }, { 0.5, -0.5 }),
        B(0.15, 0, 4.2, 0),
    } }
    CD["3"] = { adv = 5.9, ops = {
        P({ 0.8, -5.9 }, { 1.6, -6.7 }, { 2.7, -6.9 }, { 3.6, -6.35 }, { 4.0, -5.35 },
          { 3.55, -4.3 }, { 2.5, -3.7 }, { 2.1, -3.55 },
          { 3.05, -3.3 }, { 3.85, -2.65 }, { 4.05, -1.6 }, { 3.5, -0.65 }, { 2.5, -0.1 },
          { 1.4, -0.2 }, { 0.6, -0.9 }),
    } }
    CD["4"] = { adv = 5.9, ops = { B(3.45, -7, 3.45, 0), P({ 3.3, -6.85 }, { 0.5, -2.55 }), B(0.05, -2.55, 4.35, -2.55) } }
    CD["5"] = { adv = 5.9, ops = {
        B(0.45, -7, 4.2, -7), B(0.5, -7, 0.5, -3.7),
        P({ 0.5, -3.7 }, { 1.3, -3.95 }, { 2.3, -4.0 }, { 3.3, -3.6 }, { 3.95, -2.7 }, { 4.05, -1.8 },
          { 3.6, -0.85 }, { 2.6, -0.15 }, { 1.5, -0.1 }, { 0.65, -0.75 }),
    } }
    CD["6"] = { adv = 5.9, ops = {
        R(2.25, -2.1, 2.05, 2.1),
        P({ 4.0, -6.1 }, { 3.3, -6.75 }, { 2.3, -6.9 }, { 1.35, -6.45 }, { 0.6, -5.35 }, { 0.25, -3.9 }, { 0.2, -3.0 }),
    } }
    CD["7"] = { adv = 5.9, ops = { B(0.05, -7, 4.35, -7), P({ 4.1, -6.8 }, { 1.6, -0.15 }) } }
    CD["8"] = { adv = 5.9, ops = { R(2.2, -5.0, 1.95, 1.95), R(2.2, -1.85, 2.1, 1.9) } }
    CD["9"] = { adv = 5.9, ops = {
        R(2.15, -4.9, 2.05, 2.1),
        P({ 0.4, -0.9 }, { 1.1, -0.25 }, { 2.1, -0.1 }, { 3.1, -0.55 }, { 3.85, -1.65 }, { 4.2, -3.1 }, { 4.2, -4.0 }),
    } }
    CD[":"] = { adv = 2.8, ops = { Dot(1.0, -4.55, 0.62), Dot(1.0, -1.75, 0.62) } }
end

-- Есть ли в строке символы вне ASCII (их рисует векторный шрифт)
function F.has(text)
    return tostring(text or ""):find("[\128-\255]") ~= nil
end

-- Заменяет неподдерживаемые не-ASCII символы их ASCII-двойниками/транслитом
function F.sanitize(text)
    local txt = tostring(text or "")
    if not txt:find("[\128-\255]") then return txt end
    local chars = Tactility.utf8Chars(txt)
    local out = {}
    for i = 1, #chars do
        local ch = chars[i]
        if #ch == 1 or G[ch] then
            out[i] = ch
        else
            local t = Tactility.translitChar(ch)
            if type(t) ~= "string" or t == "" then t = "?" end
            out[i] = t
        end
    end
    return table.concat(out)
end

-- Запись в trace для тестового эмулятора (в игре просто складывает строки в таблицу)
function F.trace(txt)
    if type(textTrace) == "table" then
        textTrace[#textTrace + 1] = tostring(txt)
    end
end

-- Толщина штриха в пикселях для размера шрифта size
function F.thick(size, st)
    local bold = (st == "bold" or st == "bolditalic")
    local t = math.floor(size * (bold and 0.135 or 0.098) + 0.5)
    if t < 1 then t = 1 end
    if bold and size >= 13 and t < 2 then t = 2 end
    return t
end

-- Ширина ASCII-фрагмента по measureText DirectGPU
function F.measureRun(run, size, st)
    local ok, m = pcall(gpu.measureText, run, activeFont, size, st)
    if ok then
        if type(m) == "table" and type(m.width) == "number" and m.width > 0 then return m.width end
        if type(m) == "number" and m > 0 then return m end
    end
    return #run * size * 0.52
end

-- Ширина строки (пиксели). ASCII-фрагменты меряются как в DirectGPU.
function F.measure(text, size, st)
    local u = size / 9.8
    local total = 0
    local buf = {}
    local chars = Tactility.utf8Chars(text)
    for i = 1, #chars do
        local ch = chars[i]
        local gl = G[ch]
        if gl then
            if #buf > 0 then
                total = total + F.measureRun(table.concat(buf), size, st)
                buf = {}
            end
            total = total + gl.adv * u
        elseif #ch == 1 then
            buf[#buf + 1] = ch
        else
            if #buf > 0 then
                total = total + F.measureRun(table.concat(buf), size, st)
                buf = {}
            end
            total = total + 6.2 * u
        end
    end
    if #buf > 0 then total = total + F.measureRun(table.concat(buf), size, st) end
    return total
end

-- Ширина строки только по векторным глифам (часы)
function F.measureRaw(text, size)
    local u = size / 9.8
    local w = 0
    local chars = Tactility.utf8Chars(text)
    for i = 1, #chars do
        local gl = G[chars[i]]
        if gl then w = w + gl.adv * u end
    end
    return w
end

-- Рисует ASCII-фрагмент через DirectGPU и возвращает его ширину
function F.flushRun(run, x, y, col, size, st)
    local w = F.measureRun(run, size, st)
    pcall(gpu.drawText, disp, run, math.floor(x + 0.5), math.floor(y + 0.5),
        col[1], col[2], col[3], activeFont, size, st)
    return w
end

-- Рисует один векторный глиф
function F.glyph(ch, ox, base, u, T, col)
    local gl = G[ch]
    if not gl then return end
    local half = T / 2
    local rad = math.floor(T / 2)
    local strokes = gl.strokes
    for i = 1, #strokes do
        local s = strokes[i]
        local x1, y1 = ox + s[1] * u, base + s[2] * u
        local x2, y2 = ox + s[3] * u, base + s[4] * u
        if s[1] == s[3] and s[2] == s[4] then
            local d = math.max(2, math.floor(T * (s[5] or 1.15) + 0.5))
            drawBox(x1 - d / 2, y1 - d / 2, d, d, math.floor(d / 2), col, true)
        elseif s[2] == s[4] then
            local ax, bx = (x1 < x2) and x1 or x2, (x1 < x2) and x2 or x1
            local ix = math.floor(ax - half + 0.5)
            local iw = math.max(T, math.floor(bx + half + 0.5) - ix)
            drawBox(ix, math.floor(y1 - half + 0.5), iw, T, rad, col, true)
        elseif s[1] == s[3] then
            local ay, by = (y1 < y2) and y1 or y2, (y1 < y2) and y2 or y1
            local iy = math.floor(ay - half + 0.5)
            local ih = math.max(T, math.floor(by + half + 0.5) - iy)
            drawBox(math.floor(x1 - half + 0.5), iy, T, ih, rad, col, true)
        else
            drawSegment(x1, y1, x2, y2, col, T)
        end
    end
end

-- Рисует смешанную строку: ASCII-фрагменты шрифтом DirectGPU, остальное вектором
function F.draw(text, x, y, col, size, st)
    local u = size / 9.8
    local base = y + size * 0.905
    local T = F.thick(size, st)
    local px = x
    local buf = {}
    local chars = Tactility.utf8Chars(text)
    for i = 1, #chars do
        local ch = chars[i]
        local gl = G[ch]
        if gl then
            if #buf > 0 then
                px = px + F.flushRun(table.concat(buf), px, y, col, size, st)
                buf = {}
            end
            F.glyph(ch, px, base, u, T, col)
            px = px + gl.adv * u
        elseif #ch == 1 then
            buf[#buf + 1] = ch
        else
            buf[#buf + 1] = "?"
        end
    end
    if #buf > 0 then
        px = px + F.flushRun(table.concat(buf), px, y, col, size, st)
    end
    return true
end

-- Рисует строку только векторными глифами (цифры часов и т.п.)
function F.drawRaw(text, x, y, col, size, st)
    local u = size / 9.8
    local base = y + size * 0.905
    local T = F.thick(size, st)
    local px = x
    local chars = Tactility.utf8Chars(text)
    for i = 1, #chars do
        local gl = G[chars[i]]
        if gl then
            F.glyph(chars[i], px, base, u, T, col)
            px = px + gl.adv * u
        end
    end
end

-- ===== примитивы крупных часов =====

-- Горизонтальная/вертикальная капсула (1 вызов drawRoundedRect)
function F.barPx(x1, y1, x2, y2, T, col)
    local half = T / 2
    local rad = math.floor(T / 2)
    if math.abs(y1 - y2) <= math.abs(x1 - x2) then
        local ax, bx = (x1 < x2) and x1 or x2, (x1 < x2) and x2 or x1
        local ix = math.floor(ax - half + 0.5)
        local iw = math.max(T, math.floor(bx + half + 0.5) - ix)
        drawBox(ix, math.floor((y1 + y2) / 2 - half + 0.5), iw, T, rad, col, true)
    else
        local ay, by = (y1 < y2) and y1 or y2, (y1 < y2) and y2 or y1
        local iy = math.floor(ay - half + 0.5)
        local ih = math.max(T, math.floor(by + half + 0.5) - iy)
        drawBox(math.floor((x1 + x2) / 2 - half + 0.5), iy, T, ih, rad, col, true)
    end
end

-- Толстый диагональный штрих: сканлайн-заливка четырёхугольника (fillRect по
-- строкам, без «полосатости» drawLine) + круглые торцы.
function F.diag(x1, y1, x2, y2, T, col)
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.001 then return end
    local half = T / 2
    local nx, ny = -dy / len * half, dx / len * half
    local ax, ay, bx, by = x1 + nx, y1 + ny, x2 + nx, y2 + ny
    local cx, cy, ex, ey = x2 - nx, y2 - ny, x1 - nx, y1 - ny
    local function edgeX(px1, py1, px2, py2, sy)
        if (py1 <= sy and py2 > sy) or (py2 <= sy and py1 > sy) then
            return px1 + (sy - py1) / (py2 - py1) * (px2 - px1)
        end
        return nil
    end
    local r, g, b = col[1], col[2], col[3]
    local yMin = math.floor(math.min(ay, by, cy, ey) + 0.5)
    local yMax = math.floor(math.max(ay, by, cy, ey) + 0.5)
    for y = yMin, yMax do
        local sy = y + 0.5
        local lo, hi = 1e9, -1e9
        local xs = {
            edgeX(ax, ay, bx, by, sy), edgeX(bx, by, cx, cy, sy),
            edgeX(cx, cy, ex, ey, sy), edgeX(ex, ey, ax, ay, sy),
        }
        for i = 1, 4 do
            local xv = xs[i]
            if xv then
                if xv < lo then lo = xv end
                if xv > hi then hi = xv end
            end
        end
        if hi > lo then
            local ix = math.floor(lo + 0.5)
            local iw = math.floor(hi + 0.5) - ix
            if iw > 0 then pcall(gpu.fillRect, disp, ix, y, iw, 1, r, g, b) end
        end
    end
    drawBox(math.floor(x1 - half + 0.5), math.floor(y1 - half + 0.5), T, T, math.floor(T / 2), col, true)
    drawBox(math.floor(x2 - half + 0.5), math.floor(y2 - half + 0.5), T, T, math.floor(T / 2), col, true)
end

-- Толстая ломаная по точкам (единицы сетки)
function F.poly(pts, ox, oy, u, T, col)
    for i = 1, #pts - 1 do
        local a, b = pts[i], pts[i + 1]
        local x1, y1 = ox + a[1] * u, oy + a[2] * u
        local x2, y2 = ox + b[1] * u, oy + b[2] * u
        if math.abs(y1 - y2) < 0.8 or math.abs(x1 - x2) < 0.8 then
            F.barPx(x1, y1, x2, y2, T, col)
        else
            F.diag(x1, y1, x2, y2, T, col)
        end
    end
end

-- Толстое эллиптическое кольцо: построчная заливка (fillRect) между внешним
-- эллипсом (rx, ry) и внутренним (rx-T, ry-T) — без дыр и ступенек.
function F.ring(cx, cy, rx, ry, T, col)
    local r, g, b = col[1], col[2], col[3]
    local irx, iry = rx - T, ry - T
    local yMin = math.floor(cy - ry + 0.5)
    local yMax = math.floor(cy + ry - 0.5)
    for y = yMin, yMax do
        local dy = y + 0.5 - cy
        local q = 1 - (dy * dy) / (ry * ry)
        if q > 0 then
            local xo = rx * math.sqrt(q)
            local xi = 0
            if irx > 0 and iry > 0 then
                local q2 = 1 - (dy * dy) / (iry * iry)
                if q2 > 0 then xi = irx * math.sqrt(q2) end
            end
            local lx = math.floor(cx - xo + 0.5)
            local rx2 = math.floor(cx + xo + 0.5)
            if xi <= 0.05 then
                if rx2 > lx then pcall(gpu.fillRect, disp, lx, y, rx2 - lx, 1, r, g, b) end
            else
                local lInner = math.floor(cx - xi + 0.5)
                local rInner = math.floor(cx + xi + 0.5)
                if lInner > lx then pcall(gpu.fillRect, disp, lx, y, lInner - lx, 1, r, g, b) end
                if rx2 > rInner then pcall(gpu.fillRect, disp, rInner, y, rx2 - rInner, 1, r, g, b) end
            end
        end
    end
end

-- Рисует крупный символ часов (цифра или двоеточие) в точке ox, topY
function F.clockGlyph(ch, ox, topY, u, T, col)
    local cd = CD[ch]
    if not cd then return cd and 0 or 2.8 * u end
    local oy = topY + 7 * u
    local ops = cd.ops
    for i = 1, #ops do
        local op = ops[i]
        if op.t == "ring" then
            F.ring(ox + op.cx * u, oy + op.cy * u, op.rx * u, op.ry * u, T, col)
        elseif op.t == "bar" then
            F.barPx(ox + op.x1 * u, oy + op.y1 * u, ox + op.x2 * u, oy + op.y2 * u, T, col)
        elseif op.t == "poly" then
            F.poly(op.pts, ox, oy, u, T, col)
        elseif op.t == "dot" then
            local d = math.max(2, math.floor(op.r * 2 * u + 0.5))
            drawBox(ox + op.x * u - d / 2, oy + op.y * u - d / 2, d, d, math.floor(d / 2), col, true)
        end
    end
    return cd.adv * u
end

-- Ширина строки часов (по таблице CD)
function F.measureClock(text, size)
    local u = size / 9.8
    local w = 0
    local chars = Tactility.utf8Chars(text)
    for i = 1, #chars do
        local cd = CD[chars[i]]
        if cd then w = w + cd.adv * u else w = w + 2.8 * u end
    end
    return w
end

-- Крупные часы: capH — высота заглавных цифр в пикселях, topY — их верх
function F.clock(text, centerX, topY, col, capH, st)
    local u = capH / 7.0
    local size = u * 9.8
    local w = F.measureClock(text, size)
    local T = math.max(2, math.floor(capH * (st == "bold" and 0.155 or 0.125) + 0.5))
    F.trace(text)
    local px = centerX - w / 2
    local chars = Tactility.utf8Chars(text)
    for i = 1, #chars do
        px = px + F.clockGlyph(chars[i], px, topY, u, T, col)
    end
    return w
end

return F
