-- axis/core/term_text.lua — безопасный ASCII-вывод для termBackend/Pocket (ISO-8859-1).
-- termSafe(str): быстрый путь для ASCII 32..126; кириллица -> читаемый транслит;
-- типографика/стрелки/рамки/шахматные символы -> ASCII. GPU-режим не затрагивает.
local T = {}

local MAP = {}
local SRC = "а:a;б:b;в:v;г:g;д:d;е:e;ё:e;ж:zh;з:z;и:i;й:y;к:k;л:l;м:m;н:n;о:o;п:p;р:r;с:s;т:t;у:u;ф:f;х:h;ц:ts;ч:ch;ш:sh;щ:sch;ъ:;ы:y;ь:;э:e;ю:yu;я:ya;"
    .. "А:A;Б:B;В:V;Г:G;Д:D;Е:E;Ё:E;Ж:Zh;З:Z;И:I;Й:Y;К:K;Л:L;М:M;Н:N;О:O;П:P;Р:R;С:S;Т:T;У:U;Ф:F;Х:H;Ц:Ts;Ч:Ch;Ш:Sh;Щ:Sch;Ъ:;Ы:Y;Ь:;Э:E;Ю:Yu;Я:Ya;"
    .. "і:i;ї:yi;є:ye;ґ:g;І:I;Ї:Yi;Є:Ye;Ґ:G;"
    .. "—:-;–:-;―:-;«:\";»:\";„:\";“:\";”:\";‘:';’:';…:...;•:*;·:*;✓:*;✔:*;★:*;☆:*;●:*;○:*;■:*;□:*;▪:*;▫:*;►:*;▶:*;"
    .. "←:<;→:>;↑:^;↓:v;↔:<->;⇒:=>;⇐:<=;"
    .. "─:-;━:-;═:=;│:|;┃:|;║:|;┌:+;┐:+;└:+;┘:+;├:+;┤:+;┬:+;┴:+;┼:+;"
    .. "°:deg;µ:u;×:x;÷:/;±:+/-;№:No;"
    .. "♔:K;♕:Q;♖:R;♗:B;♘:N;♙:P;♚:k;♛:q;♜:r;♝:b;♞:n;♟:p"
for k, v in SRC:gmatch("([^:;]+):([^;]*)") do MAP[k] = v end

function T.safe(str)
    if str == nil then return "" end
    if type(str) ~= "string" then str = tostring(str) end
    if not str:find("[^\32-\126]") then return str end
    local out, i, n = {}, 1, #str
    while i <= n do
        local b = str:byte(i)
        if b < 128 then
            out[#out + 1] = (b >= 32 and b <= 126) and string.char(b) or " "
            i = i + 1
        elseif b >= 192 and b <= 247 then
            local len = 2
            if b >= 240 then len = 4 elseif b >= 224 then len = 3 end
            local ch = str:sub(i, i + len - 1)
            out[#out + 1] = MAP[ch] or "?"
            i = i + len
        else
            out[#out + 1] = "?"
            i = i + 1
        end
    end
    return table.concat(out)
end

function T.len(str) return #T.safe(str) end
T.termSafe = T.safe
T.translit = T.safe

return T
