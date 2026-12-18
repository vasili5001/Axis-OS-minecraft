-- axis/input.lua — единый адаптер указателя: term / monitor_touch / GPU -> onPointerEvent.
local I = {}

local function cellToPx(cx, cy, cw, ch)
    return math.floor(((tonumber(cx) or 1) - 0.5) * (cw or 6)),
           math.floor(((tonumber(cy) or 1) - 0.5) * (ch or 9))
end

function I.new()
    local A = { queue = {}, screens = {}, byId = {}, cellW = 6, cellH = 9 }

    function A:setScreens(list)
        self.screens, self.byId = {}, {}
        for _, obj in ipairs(list or {}) do
            if obj and obj.name then
                self.screens[#self.screens + 1] = obj
                self.byId[obj.name] = obj
            end
        end
    end

    function A:screenById(id)
        if type(id) == "table" then return id end
        return self.byId[tostring(id or "")]
    end

    function A:findScreen(pred)
        for _, obj in ipairs(self.screens) do
            if pred(obj) then return obj end
        end
        return nil
    end

    function A:getNativeScreen()
        return self:findScreen(function(o) return o.kind == "term" and o.surf and o.surf.isNative end)
            or self:findScreen(function(o) return o.kind == "term" end)
    end

    -- Единый внутренний формат: onPointerEvent(eventType, screenId, x, y, button)
    -- eventType: "down" | "up" | "drag" | "scroll" | "hover" (допускаются legacy-имена)
    function A:onPointerEvent(eventType, screenId, x, y, button)
        local obj = self:screenById(screenId)
        local sid = obj and obj.name or screenId
        local et = tostring(eventType or "")
        local x0, y0 = tonumber(x) or 0, tonumber(y) or 0
        local btn = tonumber(button) or 1
        if et == "scroll" or et == "mouse_scroll" then
            -- для scroll: button несёт направление (+1 вниз / -1 вверх)
            self.queue[#self.queue + 1] = { "mouse_scroll", btn, x0, y0, obj }
            return true
        end
        local legacy = et
        if et == "down" or et == "click" or et == "mouse_click" then legacy = "mouse_click"
        elseif et == "up" or et == "mouse_up" then legacy = "mouse_up"
        elseif et == "drag" or et == "mouse_drag" then legacy = "mouse_drag"
        elseif et == "hover" or et == "move" or et == "mouse_hover" or et == "mouse_move" then legacy = "mouse_hover"
        end
        self.queue[#self.queue + 1] = { legacy, x0, y0, btn, obj }
        return true
    end

    -- Сырые события term/monitor -> onPointerEvent
    function A:pushTermEvent(event, p1, p2, p3)
        local ev = tostring(event or "")
        if ev == "monitor_touch" then
            local side = tostring(p1 or "")
            local obj = self:findScreen(function(o)
                return o.kind == "term" and o.surf and (o.surf.peripheral == side or tostring(o.name) == side)
            end)
            if not obj then return false end
            local px, py = cellToPx(p2, p3, self.cellW, self.cellH)
            self:onPointerEvent("down", obj.name, px, py, 1)
            self:onPointerEvent("up", obj.name, px, py, 1)
            return true
        end
        if ev == "mouse_click" or ev == "mouse_up" or ev == "mouse_drag" then
            local obj = self:getNativeScreen()
            if not obj then return false end
            local px, py = cellToPx(p2, p3, self.cellW, self.cellH)
            local kind = (ev == "mouse_click") and "down" or (ev == "mouse_up" and "up" or "drag")
            local btn = (type(p1) == "number") and p1 or 1
            self:onPointerEvent(kind, obj.name, px, py, btn)
            return true
        end
        if ev == "mouse_scroll" then
            local obj = self:getNativeScreen()
            if not obj then return false end
            local px, py = cellToPx(p2, p3, self.cellW, self.cellH)
            self:onPointerEvent("scroll", obj.name, px, py, p1)
            return true
        end
        return false
    end

    function A:hasEvents() return #self.queue > 0 end

    function A:poll()
        if #self.queue == 0 then return nil end
        local e = table.remove(self.queue, 1)
        return e[1], e[2], e[3], e[4], e[5]
    end

    function A:clear() self.queue = {} end

    return A
end

return I
