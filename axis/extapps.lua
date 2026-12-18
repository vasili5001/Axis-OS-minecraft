-- axis/extapps.lua — опциональные приложения Axis OS для модулей из modules.lua:
-- AvioScan (Create: Avionics), Aeroworks, Redstone Link Bridge, Logistics, WATERMeDIA.
-- Все обращения к чужим перифериям идут через pcall (Modules.callPeriph).

local E = {}

E.appIds = { avioscan = true, aeroworks = true, redlink = true, logistics = true, watermedia = true }
E.appModule = { avioscan = "avionics", aeroworks = "aeroworks", redlink = "redlink", logistics = "logistics", watermedia = "watermedia" }

function E.isApp(id)
    return id ~= nil and E.appIds[id] == true
end

function E.extState()
    state.ext = state.ext or {}
    return state.ext
end

function E.fmtNum(v, unit, digits)
    if type(v) ~= "number" then return "--" end
    local s = string.format("%." .. tostring(digits or 1) .. "f", v)
    if unit and unit ~= "" then return s .. " " .. unit end
    return s
end

function E.mapText(t)
    if type(t) ~= "table" then return tostring(t) end
    local parts = {}
    for k, v in pairs(t) do
        if type(v) ~= "table" then parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
    end
    table.sort(parts)
    return table.concat(parts, " ")
end

function E.button(th, label, x, y, w, h, fn, accent)
    drawBox(x, y, w, h, sp(4), accent and th.accent or th.card, true)
    drawBox(x, y, w, h, sp(4), accent and th.accent or th.line, false)
    drawCenteredLabel(clipTextToWidth(tostring(label), w - sp(4), 7), x + w / 2,
        y + math.max(sp(2), math.floor((h - sp(9)) / 2)), accent and th.bg or th.fg, 7, accent and "bold" or nil)
    if fn then addZone(x, y, w, h, fn) end
end

function E.section(th, title, x, y, w)
    drawLabel(clipTextToWidth(title, w - sp(4), 8), x, y, th.accent, 8, "bold")
end

-- ===================== AvioScan =====================
function E.renderAvio(th, cx, cy, cw, ch)
    local ex = E.extState()
    ex.avio = ex.avio or { sel = 1, hold = false, speed = nil, msg = "" }
    local av = ex.avio
    local nodes = Modules.avionicsItems()
    local tel = Modules.avioTelemetry()

    local gap = sp(4)
    local scanH = math.max(sp(34), math.floor(ch * 0.34))
    local ctrlH = sp(42)
    local telH = math.max(sp(30), ch - scanH - ctrlH - gap * 2)

    -- Зона 1: сканер узлов
    E.section(th, Design.t("avio_scan") .. " (" .. tostring(#nodes) .. ")", cx, cy, cw)
    local sy = cy + sp(11)
    drawBox(cx, sy, cw - sp(2), scanH, sp(6), th.card, true)
    drawBox(cx, sy, cw - sp(2), scanH, sp(6), th.line, false)
    if #nodes == 0 then
        drawCenteredLabel(Design.t("avio_no_nodes"), cx + (cw - sp(2)) / 2, sy + math.floor(scanH / 2) - sp(5), th.muted, 8)
    else
        av.sel = clamp(av.sel or 1, 1, #nodes)
        local rowH = sp(12)
        local maxRows = math.max(1, math.floor((scanH - sp(6)) / rowH))
        local first = math.max(1, math.min(av.sel - maxRows + 1, #nodes - maxRows + 1))
        for i = first, math.min(#nodes, first + maxRows - 1) do
            local p = nodes[i]
            local ry = sy + sp(3) + (i - first) * rowH
            local act = (i == av.sel)
            if act then drawBox(cx + sp(3), ry - sp(1), cw - sp(8) - sp(6), rowH, sp(3), th.panel, true) end
            drawBox(cx + sp(6), ry + sp(3), sp(5), sp(5), sp(2), act and th.accent or th.muted, true)
            drawLabel(clipTextToWidth(p.name, cw - sp(92), 8), cx + sp(14), ry + sp(1), th.fg, 8, act and "bold" or nil)
            drawLabel(clipTextToWidth(tostring(p.type), sp(60), 7), cx + cw - sp(68), ry + sp(2), th.muted, 7)
            local idx = i
            addZone(cx + sp(2), ry - sp(1), cw - sp(8), rowH, function() av.sel = idx end)
        end
    end

    -- Зона 2: телеметрия
    local ty = sy + scanH + gap
    E.section(th, Design.t("avio_telemetry"), cx, ty, cw)
    local tyy = ty + sp(11)
    drawBox(cx, tyy, cw - sp(2), telH, sp(6), th.card, true)
    drawBox(cx, tyy, cw - sp(2), telH, sp(6), th.line, false)
    local items = {
        { Design.t("avio_alt"), E.fmtNum(tel.altitude, "m") },
        { Design.t("avio_speed"), E.fmtNum(tel.speed, "m/s") },
        { Design.t("avio_heading"), E.fmtNum(tel.heading, "deg", 0) },
        { Design.t("avio_attitude"), E.fmtNum(tel.pitch, "deg", 0) .. " / " .. E.fmtNum(tel.roll, "deg", 0) },
        { Design.t("avio_thrust"), E.fmtNum(tel.thrust, "") },
        { Design.t("avio_gas"), E.fmtNum(tel.gas, "", 1) },
    }
    local cwCell = math.floor((cw - sp(12)) / 2)
    local rowsN = 3
    local rowH2 = math.max(sp(11), math.floor((telH - sp(4)) / rowsN))
    for i, it in ipairs(items) do
        local col = (i - 1) % 2
        local row = math.floor((i - 1) / 2)
        local ix = cx + sp(6) + col * cwCell
        local iy = tyy + sp(4) + row * rowH2
        if iy + sp(10) <= tyy + telH + sp(3) then
            drawLabel(it[1], ix, iy, th.muted, 7)
            drawLabel(it[2], ix + math.floor(cwCell * 0.46), iy, th.fg, 8, "bold")
        end
    end

    -- Зона 3: быстрое управление
    local ky = tyy + telH + gap
    E.section(th, Design.t("avio_controls"), cx, ky, cw)
    local by = ky + sp(11)
    local bw = math.floor((cw - sp(8)) / 3)
    local bh = math.max(sp(17), ch - (by - cy) - sp(2))
    if bh > sp(24) then bh = sp(24) end
    local canCtrl = Modules.isAvailable("avionics")
    E.button(th, Design.t("avio_thrust") .. " -", cx, by, bw, bh, function()
        if not canCtrl then av.msg = Design.t("avio_no_ctrl") return end
        local ok, nv = Modules.avioAdjustSpeed(-60)
        av.speed = nv
        av.msg = ok and (Design.t("avio_speed") .. ": " .. tostring(nv)) or Design.t("avio_no_ctrl")
    end)
    E.button(th, Design.t("avio_thrust") .. " +", cx + bw + sp(4), by, bw, bh, function()
        if not canCtrl then av.msg = Design.t("avio_no_ctrl") return end
        local ok, nv = Modules.avioAdjustSpeed(60)
        av.speed = nv
        av.msg = ok and (Design.t("avio_speed") .. ": " .. tostring(nv)) or Design.t("avio_no_ctrl")
    end)
    E.button(th, Design.t("avio_hold") .. ": " .. Design.t(av.hold and "avio_hold_on" or "avio_hold_off"),
        cx + (bw + sp(4)) * 2, by, bw, bh, function()
            local ok, st = Modules.avioToggleHold(av.hold == true)
            if ok then av.hold = st; av.msg = Design.t("avio_hold") .. ": " .. Design.t(st and "avio_hold_on" or "avio_hold_off")
            else av.msg = Design.t("avio_no_ctrl") end
        end, av.hold == true)
    local info = Design.t("avio_cruise") .. ": " .. (av.speed and tostring(av.speed) or "--")
    if av.msg and av.msg ~= "" then info = info .. " | " .. av.msg end
    if by + bh + sp(8) <= cy + ch then
        drawLabel(clipTextToWidth(info, cw - sp(4), 7), cx, by + bh + sp(2), th.muted, 7)
    end
end

-- ===================== Aeroworks =====================
function E.aeroToggle(p, ex)
    if not p then return end
    if p.methods.setEnabled then
        local ok, en = Modules.callPeriph(p.name, "isEnabled")
        local target = not (ok and en == true)
        local ok2, res = Modules.callPeriph(p.name, "setEnabled", target)
        ex.aero.msg = (ok2 and res ~= false) and (Design.t("aero_toggle") .. ": " .. tostring(target)) or "Error"
    elseif p.methods.toggle then
        local ok = Modules.callPeriph(p.name, "toggle")
        ex.aero.msg = ok and (Design.t("aero_toggle") .. " OK") or "Error"
    else
        ex.aero.msg = Design.t("aero_empty")
    end
end

function E.renderAeroworks(th, cx, cy, cw, ch)
    local ex = E.extState()
    ex.aero = ex.aero or { sel = 1, msg = "" }
    local a = ex.aero
    local items = Modules.aeroworksItems()
    E.section(th, Design.t("aero_title") .. " (" .. tostring(#items) .. ")", cx, cy, cw)
    if #items == 0 then
        drawLabel(Design.t("aero_empty"), cx, cy + sp(16), th.muted, 8)
        return
    end
    a.sel = clamp(a.sel or 1, 1, #items)
    local rowH = sp(15)
    local maxRows = math.min(#items, math.max(1, math.floor((ch - sp(74)) / rowH)))
    local listH = sp(8) + maxRows * rowH
    local ly = cy + sp(12)
    drawBox(cx, ly, cw - sp(2), listH, sp(6), th.card, true)
    drawBox(cx, ly, cw - sp(2), listH, sp(6), th.line, false)
    local first = math.max(1, math.min(a.sel - maxRows + 1, #items - maxRows + 1))
    for i = first, math.min(#items, first + maxRows - 1) do
        local p = items[i]
        local ry = ly + sp(4) + (i - first) * rowH
        local act = (i == a.sel)
        if act then drawBox(cx + sp(3), ry - sp(1), cw - sp(8) - sp(4), rowH - sp(1), sp(3), th.panel, true) end
        drawLabel(clipTextToWidth(p.name, cw - sp(96), 8), cx + sp(7), ry + sp(2), th.fg, 8, act and "bold" or nil)
        drawLabel(clipTextToWidth(tostring(p.type), sp(62), 7), cx + cw - sp(68), ry + sp(3), th.muted, 7)
        local idx = i
        addZone(cx + sp(2), ry - sp(1), cw - sp(4), rowH, function() a.sel = idx end)
    end
    local sel = items[a.sel]
    local info = {}
    if sel then
        if sel.methods.getSocketCount then
            local ok, n = Modules.callPeriph(sel.name, "getSocketCount")
            if ok and n ~= nil then info[#info + 1] = Design.t("aero_sockets") .. ": " .. tostring(n) end
        end
        if sel.methods.isEnabled then
            local ok, en = Modules.callPeriph(sel.name, "isEnabled")
            if ok then info[#info + 1] = "Enabled: " .. tostring(en == true) end
        end
    end
    local iy = ly + listH + sp(4)
    if #info > 0 then
        drawLabel(clipTextToWidth(table.concat(info, " | "), cw - sp(4), 8), cx, iy, th.muted, 8)
    end
    local by = cy + ch - sp(20)
    E.button(th, Design.t("aero_toggle"), cx, by, sp(84), sp(18), function() E.aeroToggle(sel, ex) end, true)
    if a.msg and a.msg ~= "" then
        drawLabel(clipTextToWidth(a.msg, cw - sp(92), 7), cx + sp(90), by + sp(5), th.accent, 7)
    end
end

-- ===================== Redstone Link Bridge =====================
function E.rlSend(ex)
    local r = ex.rl
    local items = Modules.redlinkItems()
    local p = items[clamp(r.dev or 1, 1, math.max(1, #items))]
    if not p then r.msg = Design.t("rl_empty") return false end
    if not r.f1 or r.f1 == "" or not r.f2 or r.f2 == "" then r.msg = Design.t("rl_bad") return false end
    if not p.methods.sendLinkSignal then r.msg = Design.t("rl_empty") return false end
    local sig = clamp(math.floor(tonumber(r.sig) or 15), 0, 15)
    local ok, res = Modules.callPeriph(p.name, "sendLinkSignal", r.f1, r.f2, sig)
    r.msg = (ok and res ~= false) and Design.t("rl_sent") or Design.t("rl_bad")
    return ok and res ~= false
end

function E.rlRead(ex)
    local r = ex.rl
    local items = Modules.redlinkItems()
    local p = items[clamp(r.dev or 1, 1, math.max(1, #items))]
    if not p or not p.methods.getLinkSignal then r.msg = Design.t("rl_empty") return end
    if not r.f1 or r.f1 == "" or not r.f2 or r.f2 == "" then r.msg = Design.t("rl_bad") return end
    local ok, v = Modules.callPeriph(p.name, "getLinkSignal", r.f1, r.f2)
    if ok then
        r.msg = Design.format("rl_read_ok", tostring(v))
    else
        r.msg = Design.t("rl_bad")
    end
end

function E.rlClear(ex)
    local r = ex.rl
    local items = Modules.redlinkItems()
    local p = items[clamp(r.dev or 1, 1, math.max(1, #items))]
    if not p or not p.methods.clearAll then r.msg = Design.t("rl_empty") return end
    local ok = Modules.callPeriph(p.name, "clearAll")
    r.msg = ok and Design.t("rl_cleared") or Design.t("rl_empty")
end

function E.renderRedlink(th, cx, cy, cw, ch)
    local ex = E.extState()
    ex.rl = ex.rl or { dev = 1, field = 1, f1 = "minecraft:redstone_block", f2 = "minecraft:lever", sig = 15, msg = "" }
    local r = ex.rl
    local items = Modules.redlinkItems()
    E.section(th, Design.t("rl_title") .. " (" .. tostring(#items) .. ")", cx, cy, cw)
    if #items == 0 then
        drawLabel(Design.t("rl_empty"), cx, cy + sp(16), th.muted, 8)
        return
    end
    r.dev = clamp(r.dev or 1, 1, #items)
    local p = items[r.dev]
    local y = cy + sp(13)

    -- выбор устройства
    if #items > 1 then
        E.button(th, "<", cx, y, sp(18), sp(14), function() r.dev = ((r.dev - 2) % #items) + 1 end)
        drawCenteredLabel(tostring(p.name) .. " [" .. tostring(p.type) .. "]", cx + cw / 2, y + sp(3), th.muted, 7)
        E.button(th, ">", cx + cw - sp(20), y, sp(18), sp(14), function() r.dev = (r.dev % #items) + 1 end)
        y = y + sp(16)
    end

    -- поля частот
    local fieldH = sp(17)
    for fi = 1, 2 do
        local val = (fi == 1) and r.f1 or r.f2
        local active = (r.field == fi)
        drawLabel(Design.t(fi == 1 and "rl_f1" or "rl_f2"), cx, y, active and th.accent or th.muted, 7, active and "bold" or nil)
        local fy = y + sp(8)
        drawBox(cx, fy, cw - sp(2), fieldH, sp(4), th.bg, true)
        drawBox(cx, fy, cw - sp(2), fieldH, sp(4), active and th.accent or th.line, false)
        drawLabel(clipTextToWidth((val or "") .. (active and "_" or ""), cw - sp(14), 8), cx + sp(6), fy + sp(4), th.fg, 8)
        local idx = fi
        addZone(cx, fy, cw - sp(2), fieldH, function() r.field = idx; state.kbOpen = true end)
        y = y + sp(8) + fieldH + sp(3)
    end

    -- сигнал + кнопки
    local bw = math.floor((cw - sp(12)) / 5)
    local bh = sp(17)
    E.button(th, "-", cx, y, sp(18), bh, function() r.sig = clamp((r.sig or 15) - 1, 0, 15) end)
    drawCenteredLabel(Design.t("rl_signal") .. ": " .. tostring(r.sig or 15), cx + sp(18) + math.floor((bw - sp(12)) / 2), y + sp(5), th.fg, 8, "bold")
    E.button(th, "+", cx + bw, y, sp(18), bh, function() r.sig = clamp((r.sig or 15) + 1, 0, 15) end)
    local bx = cx + bw + sp(22)
    local rw = math.floor((cw - (bx - cx) - sp(6)) / 3)
    E.button(th, Design.t("rl_send"), bx, y, rw, bh, function() E.rlSend(ex) end, true)
    E.button(th, Design.t("rl_read"), bx + rw + sp(3), y, rw, bh, function() E.rlRead(ex) end)
    E.button(th, Design.t("rl_clear"), bx + (rw + sp(3)) * 2, y, rw, bh, function() E.rlClear(ex) end)
    y = y + bh + sp(5)

    if r.msg and r.msg ~= "" then
        drawLabel(clipTextToWidth(r.msg, cw - sp(4), 7), cx, y, th.accent, 7)
        y = y + sp(11)
    else
        drawLabel(clipTextToWidth(Design.t("rl_edit_hint"), cw - sp(4), 7), cx, y, th.muted, 7)
        y = y + sp(11)
    end

    -- активные каналы
    if y + sp(12) <= cy + ch then
        drawLabel(Design.t("rl_active"), cx, y, th.accent, 8, "bold")
        y = y + sp(11)
        local ok, active = Modules.callPeriph(p.name, "getActive")
        if ok and type(active) == "table" and #active > 0 then
            local shown = 0
            for i = 1, #active do
                if y + sp(10) > cy + ch + sp(6) then break end
                drawLabel(clipTextToWidth("* " .. E.mapText(active[i]), cw - sp(6), 7), cx + sp(2), y, th.muted, 7)
                y = y + sp(10)
                shown = shown + 1
                if shown >= 4 then break end
            end
        else
            drawLabel("--", cx + sp(2), y, th.muted, 7)
        end
    end
end

-- ===================== Logistics =====================
function E.logSummary(p)
    local parts = {}
    if p.methods.inventorySize then
        local ok, n = Modules.callPeriph(p.name, "inventorySize")
        if ok and n ~= nil then parts[#parts + 1] = "inv=" .. tostring(n) end
    end
    if p.methods.getNumPages then
        local ok, n = Modules.callPeriph(p.name, "getNumPages")
        if ok and n ~= nil then parts[#parts + 1] = "pages=" .. tostring(n) end
    end
    if p.methods.capacity then
        local ok, n = Modules.callPeriph(p.name, "capacity")
        if ok and n ~= nil then parts[#parts + 1] = "cap=" .. tostring(n) end
    end
    if p.methods.getAcceptsPackages then
        local ok, b = Modules.callPeriph(p.name, "getAcceptsPackages")
        if ok then parts[#parts + 1] = "accept=" .. tostring(b == true) end
    end
    if p.methods.isClipboardAttached then
        local ok, b = Modules.callPeriph(p.name, "isClipboardAttached")
        if ok then parts[#parts + 1] = "attached=" .. tostring(b == true) end
    end
    return table.concat(parts, " ")
end

function E.renderLogistics(th, cx, cy, cw, ch)
    local ex = E.extState()
    ex.log = ex.log or { sel = 1 }
    local l = ex.log
    local items = Modules.logisticsItems()
    E.section(th, Design.t("log_title") .. " (" .. tostring(#items) .. ")", cx, cy, cw)
    drawLabel(clipTextToWidth(Design.t("log_hint"), cw - sp(4), 7), cx, cy + sp(12), th.muted, 7)
    if #items == 0 then
        drawLabel(Design.t("log_empty"), cx, cy + sp(28), th.muted, 8)
        return
    end
    l.sel = clamp(l.sel or 1, 1, #items)
    local ly = cy + sp(24)
    local rowH = sp(19)
    local maxRows = math.max(1, math.floor((ch - sp(30)) / rowH))
    local first = math.max(1, math.min(l.sel - maxRows + 1, #items - maxRows + 1))
    for i = first, math.min(#items, first + maxRows - 1) do
        local p = items[i]
        local ry = ly + (i - first) * rowH
        local act = (i == l.sel)
        drawBox(cx, ry, cw - sp(2), rowH - sp(2), sp(4), act and th.panel or th.card, true)
        drawBox(cx, ry, cw - sp(2), rowH - sp(2), sp(4), act and th.accent or th.line, false)
        drawLabel(clipTextToWidth(p.name, cw - sp(90), 8), cx + sp(6), ry + sp(2), th.fg, 8, act and "bold" or nil)
        drawLabel(clipTextToWidth(tostring(p.type), sp(60), 7), cx + cw - sp(66), ry + sp(3), th.accent, 7)
        local sum = E.logSummary(p)
        if sum ~= "" then
            drawLabel(clipTextToWidth(sum, cw - sp(14), 7), cx + sp(6), ry + sp(10), th.muted, 7)
        end
        local idx = i
        addZone(cx, ry, cw - sp(2), rowH - sp(2), function() l.sel = idx end)
    end
    local sel = items[l.sel]
    if sel and sel.methodList and #sel.methodList > 0 then
        local methods = table.concat(sel.methodList, ", ")
        local my = cy + ch - sp(14)
        drawLabel(clipTextToWidth("Methods: " .. methods, cw - sp(4), 7), cx, my, th.muted, 7)
    end
end

-- ===================== WATERMeDIA =====================
function E.wmCall(p, method, ...)
    if not p or not p.methods[method] then return nil end
    local ok, v = Modules.callPeriph(p.name, method, ...)
    if ok then return v end
    return nil
end

function E.renderWatermedia(th, cx, cy, cw, ch)
    local ex = E.extState()
    ex.wm = ex.wm or { sel = 1, msg = "" }
    local w = ex.wm
    local items = Modules.watermediaItems()
    E.section(th, Design.t("wm_title") .. " (" .. tostring(#items) .. ")", cx, cy, cw)
    if #items == 0 then
        drawLabel(Design.t("wm_empty"), cx, cy + sp(16), th.muted, 8)
        return
    end
    w.sel = clamp(w.sel or 1, 1, #items)
    local p = items[w.sel]
    local y = cy + sp(13)
    local rowH = sp(14)
    local maxRows = math.min(#items, math.max(1, math.floor((ch - sp(110)) / rowH)))
    local listH = sp(8) + maxRows * rowH
    drawBox(cx, y, cw - sp(2), listH, sp(5), th.card, true)
    drawBox(cx, y, cw - sp(2), listH, sp(5), th.line, false)
    local first = math.max(1, math.min(w.sel - maxRows + 1, #items - maxRows + 1))
    for i = first, math.min(#items, first + maxRows - 1) do
        local it = items[i]
        local ry = y + sp(4) + (i - first) * rowH
        local act = (i == w.sel)
        if act then drawBox(cx + sp(3), ry - sp(1), cw - sp(8) - sp(4), rowH - sp(1), sp(3), th.panel, true) end
        drawLabel(clipTextToWidth(it.name, cw - sp(86), 8), cx + sp(7), ry + sp(1), th.fg, 8, act and "bold" or nil)
        drawLabel(clipTextToWidth(tostring(it.type), sp(56), 7), cx + cw - sp(62), ry + sp(2), th.muted, 7)
        local idx = i
        addZone(cx + sp(2), ry - sp(1), cw - sp(4), rowH, function() w.sel = idx end)
    end
    y = y + listH + sp(5)

    local url = E.wmCall(p, "getUrl")
    local active = E.wmCall(p, "getActive")
    local paused = E.wmCall(p, "getPause")
    local muted = E.wmCall(p, "getMute")
    local tick = E.wmCall(p, "getTick")
    drawLabel(Design.t("wm_url") .. ":", cx, y, th.muted, 7)
    y = y + sp(9)
    drawLabel(clipTextToWidth(tostring(url or Design.t("wm_none")), cw - sp(6), 8), cx + sp(2), y, th.fg, 8)
    y = y + sp(12)
    local stTxt = Design.t("wm_active") .. ": " .. tostring(active == true) .. " | "
        .. Design.t("wm_paused") .. ": " .. tostring(paused == true) .. " | "
        .. Design.t("wm_muted") .. ": " .. tostring(muted == true)
        .. (tick ~= nil and (" | tick " .. tostring(tick)) or "")
    drawLabel(clipTextToWidth(stTxt, cw - sp(6), 7), cx, y, th.muted, 7)
    y = y + sp(14)

    local bw = math.floor((cw - sp(12)) / 3)
    local bh = sp(18)
    E.button(th, Design.t("wm_toggle"), cx, y, bw, bh, function()
        local cur = E.wmCall(p, "getActive") == true
        local ok, res = Modules.callPeriph(p.name, "setActive", not cur)
        w.msg = (ok and res ~= false) and (Design.t("wm_active") .. ": " .. tostring(not cur)) or "Error"
    end, active == true)
    E.button(th, Design.t("wm_pause"), cx + bw + sp(6), y, bw, bh, function()
        local cur = E.wmCall(p, "getPause") == true
        local ok, res = Modules.callPeriph(p.name, "setPause", not cur)
        w.msg = (ok and res ~= false) and (Design.t("wm_paused") .. ": " .. tostring(not cur)) or "Error"
    end, paused == true)
    E.button(th, Design.t("wm_mute"), cx + (bw + sp(6)) * 2, y, bw, bh, function()
        local cur = E.wmCall(p, "getMute") == true
        local ok, res = Modules.callPeriph(p.name, "setMute", not cur)
        w.msg = (ok and res ~= false) and (Design.t("wm_muted") .. ": " .. tostring(not cur)) or "Error"
    end, muted == true)
    if w.msg and w.msg ~= "" then
        drawLabel(clipTextToWidth(w.msg, cw - sp(4), 7), cx, y + bh + sp(4), th.accent, 7)
    end
end

-- ===================== диспетчер =====================
function E.render(id, th, cx, cy, cw, ch)
    local modId = E.appModule[id]
    if modId and not Modules.isAvailable(modId) then
        drawCenteredLabel(Design.t("mod_status_none") .. ": " .. Design.t("mod_" .. modId), cx + cw / 2, cy + math.floor(ch / 2) - sp(6), th.muted, 9, "bold")
        return
    end
    if id == "avioscan" then E.renderAvio(th, cx, cy, cw, ch)
    elseif id == "aeroworks" then E.renderAeroworks(th, cx, cy, cw, ch)
    elseif id == "redlink" then E.renderRedlink(th, cx, cy, cw, ch)
    elseif id == "logistics" then E.renderLogistics(th, cx, cy, cw, ch)
    elseif id == "watermedia" then E.renderWatermedia(th, cx, cy, cw, ch)
    end
end

function E.typeText(id, ch)
    if id == "redlink" then
        local r = E.extState().rl
        if not r then return false end
        local clean = tostring(ch or ""):gsub("[^%w_:%.%-]", "")
        if clean == "" then return false end
        local field = (r.field == 2) and "f2" or "f1"
        r[field] = tostring(r[field] or "") .. clean
        if #r[field] > 48 then r[field] = r[field]:sub(1, 48) end
        return true
    end
    return false
end

function E.backspace(id)
    if id == "redlink" then
        local r = E.extState().rl
        if not r then return false end
        local field = (r.field == 2) and "f2" or "f1"
        local v = tostring(r[field] or "")
        r[field] = v:sub(1, math.max(0, #v - 1))
        return true
    end
    return false
end

function E.submit(id)
    local ex = E.extState()
    if id == "redlink" then
        ex.rl = ex.rl or { dev = 1, field = 1, f1 = "minecraft:redstone_block", f2 = "minecraft:lever", sig = 15, msg = "" }
        return E.rlSend(ex)
    end
    return false
end

function E.key(id, k, held)
    if held then return false end
    local ex = E.extState()
    if id == "avioscan" then
        ex.avio = ex.avio or { sel = 1, hold = false }
        local av = ex.avio
        local nodes = Modules.avionicsItems()
        if k == keys.up then av.sel = math.max(1, (av.sel or 1) - 1) return true end
        if k == keys.down then av.sel = math.min(math.max(1, #nodes), (av.sel or 1) + 1) return true end
        if k == keys.minus then local ok, nv = Modules.avioAdjustSpeed(-60); av.speed = nv; return true end
        if k == keys.equals or k == keys.numPadAdd then local ok, nv = Modules.avioAdjustSpeed(60); av.speed = nv; return true end
        if k == keys.h then local ok, st = Modules.avioToggleHold(av.hold == true); if ok then av.hold = st end; return true end
    elseif id == "aeroworks" then
        ex.aero = ex.aero or { sel = 1, msg = "" }
        local items = Modules.aeroworksItems()
        if k == keys.up then ex.aero.sel = math.max(1, (ex.aero.sel or 1) - 1) return true end
        if k == keys.down then ex.aero.sel = math.min(math.max(1, #items), (ex.aero.sel or 1) + 1) return true end
        if k == keys.enter or k == keys.numPadEnter or k == keys.space then
            E.aeroToggle(items[clamp(ex.aero.sel or 1, 1, math.max(1, #items))], ex)
            return true
        end
    elseif id == "redlink" then
        ex.rl = ex.rl or { dev = 1, field = 1, f1 = "minecraft:redstone_block", f2 = "minecraft:lever", sig = 15, msg = "" }
        local r = ex.rl
        if k == keys.up then r.field = 1 return true end
        if k == keys.down then r.field = 2 return true end
        if k == keys.left then r.sig = clamp((r.sig or 15) - 1, 0, 15) return true end
        if k == keys.right then r.sig = clamp((r.sig or 15) + 1, 0, 15) return true end
        if k == keys.enter or k == keys.numPadEnter then E.rlSend(ex) return true end
        if k == keys.delete then E.rlClear(ex) return true end
    elseif id == "logistics" then
        ex.log = ex.log or { sel = 1 }
        local items = Modules.logisticsItems()
        if k == keys.up then ex.log.sel = math.max(1, (ex.log.sel or 1) - 1) return true end
        if k == keys.down then ex.log.sel = math.min(math.max(1, #items), (ex.log.sel or 1) + 1) return true end
    elseif id == "watermedia" then
        ex.wm = ex.wm or { sel = 1, msg = "" }
        local items = Modules.watermediaItems()
        if k == keys.up then ex.wm.sel = math.max(1, (ex.wm.sel or 1) - 1) return true end
        if k == keys.down then ex.wm.sel = math.min(math.max(1, #items), (ex.wm.sel or 1) + 1) return true end
        local p = items[clamp(ex.wm.sel or 1, 1, math.max(1, #items))]
        if p and k == keys.space then
            local cur = E.wmCall(p, "getActive") == true
            Modules.callPeriph(p.name, "setActive", not cur)
            return true
        elseif p and (k == keys.p) then
            local cur = E.wmCall(p, "getPause") == true
            Modules.callPeriph(p.name, "setPause", not cur)
            return true
        elseif p and (k == keys.m) then
            local cur = E.wmCall(p, "getMute") == true
            Modules.callPeriph(p.name, "setMute", not cur)
            return true
        end
    end
    return false
end

-- Короткие строки для терминального режима (без пиксельного UI)
function E.termLines(id)
    local lines = {}
    if id == "avioscan" then
        local tel = Modules.avioTelemetry()
        lines[#lines + 1] = Design.t("avio_scan") .. ": " .. tostring(tel.nodes or 0)
        lines[#lines + 1] = Design.t("avio_alt") .. ": " .. E.fmtNum(tel.altitude, "m")
        lines[#lines + 1] = Design.t("avio_speed") .. ": " .. E.fmtNum(tel.speed, "m/s")
        lines[#lines + 1] = Design.t("avio_thrust") .. ": " .. E.fmtNum(tel.thrust, "")
    elseif id == "aeroworks" then
        lines[#lines + 1] = Design.t("aero_title") .. ": " .. tostring(#Modules.aeroworksItems())
    elseif id == "redlink" then
        lines[#lines + 1] = Design.t("rl_title") .. ": " .. tostring(#Modules.redlinkItems())
        local ex = E.extState().rl
        if ex then
            lines[#lines + 1] = tostring(ex.f1) .. " / " .. tostring(ex.f2) .. " = " .. tostring(ex.sig)
            if ex.msg and ex.msg ~= "" then lines[#lines + 1] = tostring(ex.msg) end
        end
    elseif id == "logistics" then
        local items = Modules.logisticsItems()
        lines[#lines + 1] = Design.t("log_title") .. ": " .. tostring(#items)
        for i = 1, math.min(#items, 8) do lines[#lines + 1] = items[i].name .. " [" .. tostring(items[i].type) .. "]" end
    elseif id == "watermedia" then
        local items = Modules.watermediaItems()
        lines[#lines + 1] = Design.t("wm_title") .. ": " .. tostring(#items)
        for i = 1, math.min(#items, 8) do lines[#lines + 1] = items[i].name .. " [" .. tostring(items[i].type) .. "]" end
    end
    return lines
end

return E
