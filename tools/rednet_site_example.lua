-- tools/rednet_site_example.lua — пример внутриигрового сайта для Asksis (rednet://ID/).
-- Скопируйте на компьютер с модемом и запустите:  rednet_site_example
-- Сайт отвечает на протокол "asksis_web": ping -> pong (каталог хостов), get -> Asksis Page JSON.
-- Никакого динамического исполнения кода: только декларативные таблицы блоков.

local NAME = "Мой магазин"
local DESC = "Визитка-пример для Asksis Rednet Web"

-- Открываем все модемы
local opened = false
if peripheral and peripheral.getNames then
    for _, side in ipairs(peripheral.getNames()) do
        local ok, typ = pcall(peripheral.getType, side)
        if ok and (tostring(typ) == "modem" or (type(typ) == "table" and table.concat(typ, " "):find("modem"))) then
            pcall(rednet.open, side)
            opened = true
        end
    end
end

local function page(path)
    local me = os.getComputerID()
    if path == "/shop" then
        return {
            title = NAME .. " — товары", url = "rednet://" .. me .. "/shop", source = "rednet",
            blocks = {
                { type = "heading", level = 1, text = "Товары" },
                { type = "kv", items = {
                    { k = "Алмаз", v = "3 шт. — 1 изумруд" },
                    { k = "Редстоун", v = "16 шт. — 1 железо" },
                    { k = "Печенье", v = "8 шт. — бесплатно" },
                } },
                { type = "text", text = "Для заказа напишите владельцу магазина в игре.", muted = true },
                { type = "row", items = {
                    { label = "На главную", action = "navigate", arg = "rednet://" .. me .. "/" },
                    { label = "Обновить", action = "navigate", arg = "rednet://" .. me .. "/shop" },
                } },
            },
        }
    end
    return {
        title = NAME, url = "rednet://" .. me .. "/", source = "rednet",
        blocks = {
            { type = "heading", level = 1, text = NAME },
            { type = "text", text = "Привет из rednet-интернета Minecraft! Это безопасная страница-визитка." },
            { type = "quote", text = "Asksis открывает rednet://" .. me .. "/ на любом компьютере с модемом." },
            { type = "kv", items = {
                { k = "Компьютер", v = "#" .. tostring(me) },
                { k = "Протокол", v = "asksis_web" },
            } },
            { type = "row", items = {
                { label = "Товары", action = "navigate", arg = "rednet://" .. me .. "/shop" },
                { label = "Asksis Home", action = "navigate", arg = "axis://home" },
            } },
            { type = "hr" },
            { type = "text", text = "Пример: tools/rednet_site_example.lua", muted = true },
        },
    }
end

if opened then
    print("Rednet site '" .. NAME .. "' #" .. os.getComputerID() .. " ready (asksis_web). Ctrl+T to stop.")
    print("Open in Asksis: rednet://" .. os.getComputerID() .. "/")
else
    print("Modem not found — attach a modem and restart.")
end

while true do
    local sender, message, protocol = rednet.receive("asksis_web")
    if type(message) == "table" then
        if message.op == "ping" then
            rednet.send(sender, { op = "pong", id = os.getComputerID(), name = NAME, desc = DESC }, "asksis_web")
        elseif message.op == "get" then
            local path = tostring(message.path or "/")
            if path == "" then path = "/" end
            rednet.send(sender, { op = "page", page = page(path) }, "asksis_web")
        end
    end
end
