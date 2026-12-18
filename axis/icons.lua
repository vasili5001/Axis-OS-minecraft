-- axis/icons.lua — единая галерея иконок Axis 1: GPU-спрайты и безопасный term-маппинг.
local I = {}

-- Только гарантированно читаемые ASCII/короткие теги (без цветных эмодзи и '?')
I.TERM = {
    home = "[H]", start = "[H]", settings = "[*]", menu = "[=]", run = ">_",
    volume_mute = "MUTE", volume_low = "VOL-", volume_med = "VOL", volume_high = "VOL+",
    mixer = "EQ", audio = "MUS", music = "(n)", headphones = "MUS",
    pc = "[PC]", monitor = "[M]", pocket = "[PK]", timer = "[T]", clock = "[T]",
    move = "<>", min = "-", max = "[]", close = "X",
    files = "[F]", folder = "/", trash = "X", player = "(P)", search = "?",
    net = "wifi", battery = "BAT", printer = "PRN", play = ">", pause = "||", stop = "[]",
    prev = "<<", next = ">>", loop = "L", playpause = ">/||", speaker = "SPK",
    volume = "VOL", check = "OK", keyboard = "KB", plus = "+", power = "PWR",
    layout_left = "[L]", layout_right = "[R]", layout_tl = "[1]", layout_tr = "[2]",
    layout_bl = "[3]", layout_br = "[4]", layout_full = "[F]", layout_half_l = "L", layout_half_r = "R",
    chess = "(K)", asksis = "(A)", axion = "(X)",
    fallback = "[?]",
}

local function termName(name)
    return I.TERM[tostring(name)] or I.TERM.fallback
end
function I.term(name) return termName(name) end
function I.safe(name) return termName(name) end
function I.volumeTerm(volume, muted, hasSpeaker)
    local v = tonumber(volume) or 0
    if muted or (hasSpeaker == false) or v <= 0 then return I.TERM.volume_mute end
    if v < 34 then return I.TERM.volume_low end
    if v < 67 then return I.TERM.volume_med end
    return I.TERM.volume_high
end

-- 8x8 пиксельные спрайты (X — основной цвет, O — акцент/дырка, иначе пусто)
local SPRITES = {
    home = { "   XX   ", "  XXXX  ", " XXXXXX ", "XXXXXXXX", "X XXXXX X", "X XXXX X", "X XXXXX X", "X XXXXX X" },
    settings = { "  X  X  ", " XXXXXX ", " XXXXXX ", "XXX  XXX", "XXX  XXX", " XXXXXX ", " XXXXXX ", "  X  X  " },
    audio = { "   XXX  ", "   XXXX ", " XXXXXXX", " XXXXXXX", " XXXXXXX", "   XXXX ", "   XXX  ", "        " },
    music = { "    XXXX", "    X  X", "    X  X", "    XXXX", "  XXX   ", " XXXXX  ", " XXXXX  ", "  XXX   " },
    volume_low = { "   X    ", "   XX   ", "  XXX   ", "  XXX X ", "  XXX X ", "  XXX   ", "   XX   ", "   X    " },
    volume_med = { "   X    ", "   XX  X", "  XXX  X", "  XXX X ", "  XXX X ", "  XXX  X", "   XX  X", "   X    " },
    volume_high = { "   X    ", "X  XX  X", "X XXX XX", "X XXX XXX", "X XXX XXX", "X XXX XX", "X  XX  X", "   X    " },
    volume_mute = { "   X    ", "   XX   ", "  XXX   ", "  XXX X ", "  XXXX  ", "  XXX X ", "   XX   ", "   X    " },
    pc = { "XXXXXXXX", "X      X", "X XXXX X", "X X  X X", "X XXXX X", "X      X", "XXXXXXXX", "  XXXX  " },
    pocket = { " XXXXXX ", "X      X", "X XXXX X", "X X  X X", "X XXXX X", "X      X", " XXXXXX ", "        " },
    timer = { "  XXXX  ", " X    X ", "X  XX  X", "X X    X", "X X  X X", "X  XX  X", " X    X ", "  XXXX  " },
    move = { "   XX   ", "  XXXX  ", " XXXXXX ", "XXXXXXXX", "XXXXXXXX", " XXXXXX ", "  XXXX  ", "   XX   " },
    files = { "XXX     ", "XXXXXX  ", "X    XX ", "X      X", "X      X", "X      X", "XXXXXXXX", "XXXXXXXX" },
    folder = { "XXXX    ", "XXXXXXX ", "XXXXXXX ", "XXXXXXXX", "XXXXXXXX", "XXXXXXXX", "XXXXXXXX", "        " },
    trash = { "  XXXX  ", "XXXXXXXX", " XXXXXX ", " X    X ", " X XX X ", " X XX X ", " X    X ", "  XXXX  " },
    player = { " XXXXXX ", "X      X", "X  XX  X", "X  XX  X", "X  XX  X", "X      X", " XXXXXX ", "        " },
    search = { "  XXXX  ", " X    X ", "X  XX  X", "X  XX  X", " X    X ", "  XXXX  ", "     XX ", "      XX" },
    net = { "   X    ", "  XXX   ", " XXXXX  ", "X  X  X ", " XXXXX  ", "  XXX   ", "   X    ", "        " },
    battery = { " XXXXXX ", "X      X", "X XXXX X", "X XXXX X", "X      X", " XXXXXX ", "   XX   ", "        " },
    printer = { "  XXXX  ", " X    X ", "XXXXXXXX", "X      X", "X XXXX X", "X      X", "XXXXXXXX", "        " },
    mixer = { " X  X  X", " X  X  X", "XXX X  X", " X  X  X", " X XXX X", " X  X  X", " X  X  X", "        " },
    headphones = { "  XXXX  ", " X    X ", "X      X", "X      X", "X X  X X", "X X  X X", "XXX  XXX", "        " },
    volume = { "   X    ", "  XX    ", " XXX  X ", "XXXX X  ", "XXXX X  ", " XXX  X ", "  XX    ", "   X    " },
    speaker = { "   X    ", "  XXX   ", " XXXXX  ", "XXXXXXX ", "XXXXXXX ", " XXXXX  ", "  XXX   ", "   X    " },
    play = { " XX     ", " XXXX   ", " XXXXXX ", " XXXXXXX", " XXXXXXX", " XXXXXX ", " XXXX   ", " XX     " },
    pause = { "        ", " XXX XXX", " XXX XXX", " XXX XXX", " XXX XXX", " XXX XXX", " XXX XXX", "        " },
    stop = { "        ", " XXXXXX ", " XXXXXX ", " XXXXXX ", " XXXXXX ", " XXXXXX ", " XXXXXX ", "        " },
    prev = { "    X   ", "   XX   ", "  XXX X ", " XXXX X ", " XXXX X ", "  XXX X ", "   XX   ", "    X   " },
    next = { "   X    ", "   XX   ", " X XXX  ", " X XXXX ", " X XXXX ", " X XXX  ", "   XX   ", "   X    " },
    loop = { "  XXXX  ", " XX  XX ", "XX    XX", "X X  X X", "X X  X X", "XX    XX", " XX  XX ", "  XXXX  " },
    layout_left = { "XXXX    ", "XXXX    ", "XXXX    ", "XXXX    ", "XXXX    ", "XXXX    ", "XXXX    ", "XXXX    " },
    layout_right = { "    XXXX", "    XXXX", "    XXXX", "    XXXX", "    XXXX", "    XXXX", "    XXXX", "    XXXX" },
    layout_tl = { "XXXX    ", "XXXX    ", "XXXX    ", "XXXX    ", "        ", "        ", "        ", "        " },
    layout_tr = { "    XXXX", "    XXXX", "    XXXX", "    XXXX", "        ", "        ", "        ", "        " },
    layout_bl = { "        ", "        ", "        ", "        ", "XXXX    ", "XXXX    ", "XXXX    ", "XXXX    " },
    layout_br = { "        ", "        ", "        ", "        ", "    XXXX", "    XXXX", "    XXXX", "    XXXX" },
    layout_full = { "XXXXXXXX", "X      X", "X      X", "X      X", "X      X", "X      X", "X      X", "XXXXXXXX" },
    -- Asksis: компас/глобус (кольцо + стрелка-компас в фирменном оранжевом)
    asksis = { "  XXXX  ", " XX  XX ", "XX  X XX", "X   XXX ", "X  X X X", "XX  X  X", " XX  XX ", "  XXXX  " },
    -- Chess: силуэт коня (единый пиксельный стиль 8x8 для меню «Пуск», дока и ярлыков)
    chess = { "  XXXX  ", " XXXXXX ", " XXX  XX", " XX  XXX", " X  XXX ", " XXXXXX ", "XXXXXXXX", "XXXXXXXX" },
    -- Axion: падающие квадратные блоки (8x8 пиксельный стиль)
    axion = { "        ", " XXX    ", " XXX    ", "     XX ", "     XX ", "  XX    ", "  XXXX  ", "  XXXX  " },
}

function I.hasSprite(name) return SPRITES[tostring(name or '')] ~= nil end

function I.drawGpu(name, cx, cy, size, col, bg)
    name = tostring(name or "")
    local sp = SPRITES[name]
    if not sp then
        if type(drawVectorIcon) == "function" then
            -- вызов без рекурсии: только встроенный набор Graphics.ICONS
            local set = Graphics and Graphics.ICONS and Graphics.ICONS[name]
            if set and type(gpu) == "table" and type(gpu.fillRect) == "function" then
                local coords, ox, oy, sc = {}, cx - size / 2, cy - size / 2, size / 24
                for _, poly in ipairs(set.fills or set) do
                    for i = 1, #poly do coords[i] = { math.floor(ox + poly[i][1] * sc + 0.5), math.floor(oy + poly[i][2] * sc + 0.5) } end
                    if type(scanlineFillPolygon) == "function" then scanlineFillPolygon(coords, col) end
                end
                return true
            end
        end
        return false
    end
    local n = #sp
    local cell = math.max(1, math.floor(size / n))
    local ox, oy = cx - cell * n / 2, cy - cell * n / 2
    local r, g, b = tonumber(col and col[1]) or 255, tonumber(col and col[2]) or 80, tonumber(col and col[3]) or 0
    for row = 1, n do
        local line = sp[row]
        for x = 1, #line do
            if line:sub(x, x) == "X" then
                pcall(gpu.fillRect, disp, math.floor(ox + (x - 1) * cell), math.floor(oy + (row - 1) * cell), cell, cell, r, g, b)
            end
        end
    end
    return true
end

function I.draw(name, cx, cy, size, col, bg)
    if type(Backend) == "table" and Backend.isGpu and not Backend.isGpu() then
        if type(TermBackend) == "table" then
            TermBackend:icon(name, cx, cy, size, tonumber(col and col[1]) or 255, tonumber(col and col[2]) or 80, tonumber(col and col[3]) or 0)
            return true
        end
        return false
    end
    return I.drawGpu(name, cx, cy, size, col, bg)
end

return I
