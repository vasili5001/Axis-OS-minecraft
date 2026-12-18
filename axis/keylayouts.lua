-- axis/keylayouts.lua — раскладки виртуальной клавиатуры.
-- Новый язык добавляется одной записью в K.list и K.order; включение/выключение
-- языков хранится в axis/config.json (kbLangs) и меняется в Настройках -> Клавиатура.

local K = {}

K.order = { "en", "ru" }

K.list = {
    en = {
        id = "en",
        code = "EN",
        title = "English",
        titleKey = "kb_layout_en",
        rows = {
            { "1", "2", "3", "4", "5", "6", "7", "8", "9", "0" },
            { "q", "w", "e", "r", "t", "y", "u", "i", "o", "p" },
            { "a", "s", "d", "f", "g", "h", "j", "k", "l", "-" },
            { "SHIFT", "z", "x", "c", "v", "b", "n", "m", "BS" },
        },
    },
    ru = {
        id = "ru",
        code = "RU",
        title = "Русский",
        titleKey = "kb_layout_ru",
        rows = {
            { "1", "2", "3", "4", "5", "6", "7", "8", "9", "0" },
            { "й", "ц", "у", "к", "е", "н", "г", "ш", "щ", "з", "х" },
            { "ф", "ы", "в", "а", "п", "р", "о", "л", "д", "ж", "э" },
            { "SHIFT", "я", "ч", "с", "м", "и", "т", "ь", "б", "ю", "BS" },
        },
        upper = {
            ["й"] = "Й", ["ц"] = "Ц", ["у"] = "У", ["к"] = "К", ["е"] = "Е", ["н"] = "Н",
            ["г"] = "Г", ["ш"] = "Ш", ["щ"] = "Щ", ["з"] = "З", ["х"] = "Х", ["ф"] = "Ф",
            ["ы"] = "Ы", ["в"] = "В", ["а"] = "А", ["п"] = "П", ["р"] = "Р", ["о"] = "О",
            ["л"] = "Л", ["д"] = "Д", ["ж"] = "Ж", ["э"] = "Э", ["я"] = "Я", ["ч"] = "Ч",
            ["с"] = "С", ["м"] = "М", ["и"] = "И", ["т"] = "Т", ["ь"] = "Ь", ["б"] = "Б",
            ["ю"] = "Ю",
        },
    },
}

function K.get(id)
    return K.list[tostring(id or ""):lower()]
end

function K.ids()
    return K.order
end

function K.upper(layout, ch)
    if layout and layout.upper and layout.upper[ch] then return layout.upper[ch] end
    if type(ch) == "string" and ch.upper then return ch:upper() end
    return ch
end

-- Нормализует список включённых языков (массив id) в непустой упорядоченный список
function K.normalize(list)
    local enabled = {}
    if type(list) == "table" then
        for _, v in ipairs(list) do
            local id = tostring(v or ""):lower()
            if K.list[id] and not enabled[id] then enabled[id] = true end
        end
    end
    local out = {}
    for _, id in ipairs(K.order) do
        if enabled[id] then out[#out + 1] = id end
    end
    if #out == 0 then
        -- по умолчанию оба доступных языка
        for _, id in ipairs(K.order) do out[#out + 1] = id end
    end
    return out
end

return K
