local unpack = table.unpack or unpack
-- input.lua
-- 触摸/键盘路由、命中检测与动作分发。所有业务动作只经 app:_cmd -> backend.command。
-- 模态栈：state.modals 非空时只响应栈顶 modal 层（hit.layer == #modals）的命中与键盘。

local Theme = require("theme")
local TargetsPage = require("pages.targets")

local Input = {}

local TAB_ORDER = { "overview", "targets", "charts", "devices", "alerts" }

function Input.hit(rect, x, y)
    if type(rect) ~= "table" then return false end
    local rx, ry = tonumber(rect.x), tonumber(rect.y)
    local rw, rh = tonumber(rect.w), tonumber(rect.h)
    if not rx or not ry or not rw or not rh then return false end
    return x >= rx and x < rx + rw and y >= ry and y < ry + rh
end

local function findTarget(snap, key)
    if type(snap) ~= "table" or type(snap.targets) ~= "table" then return nil end
    for _, t in ipairs(snap.targets) do
        if type(t) == "table" and t.key == key then return t end
    end
    return nil
end

local function topModal(state)
    return state.modals[#state.modals]
end

local function pushNumpad(app, title, initialValue, onOk)
    app:_pushModal({
        type = "numpad",
        title = title,
        text = "",
        hint = tostring(initialValue ~= nil and initialValue or ""),
        onOk = onOk,
    })
end

local function openEstopConfirm(app)
    app:_pushModal({
        type = "confirm",
        title = "紧急停机确认",
        danger = true,
        lines = {
            "确认立即紧急停止全部泵与矿机？",
            "将执行 emergency_stop：全部通道立即停止。",
            "系统运行标志将被置为停止 (running=false)。",
        },
        onOk = function() app:_cmd("emergency_stop", {}) end,
    })
end

local function openGoalEditor(app, key, goal)
    pushNumpad(app, "设置目标量 (K/M/G 后缀)", goal, function(num)
        app:_cmd("target.set", { key = key, goal = num })
    end)
end

local actions = {}

actions["modal.block"] = function(app) return true end
actions["modal.close"] = function(app) app:_popModal() return true end
actions["numpad.cancel"] = function(app) app:_popModal() return true end
actions["confirm.cancel"] = function(app) app:_popModal() return true end

actions["confirm.ok"] = function(app)
    local m = topModal(app.state)
    if not m then return false end
    app:_popModal()
    if type(m.onOk) == "function" then
        local ok, err = pcall(m.onOk)
        if not ok then app:_toast("确认操作异常: " .. tostring(err), "error") end
    end
    return true
end

actions["tab.switch"] = function(app, data)
    if type(data) ~= "string" then return false end
    for _, id in ipairs(TAB_ORDER) do
        if id == data then
            app.state.tab = data
            return true
        end
    end
    return false
end

actions["estop.open"] = function(app) openEstopConfirm(app) return true end

actions["start.open"] = function(app)
    app:_pushModal({
        type = "confirm",
        title = "启动调度确认",
        lines = { "确认启动太空电梯自动调度？", "启动后调度器将按目标 ratio 自动分配生产。" },
        onOk = function() app:_cmd("start", {}) end,
    })
    return true
end

actions["stop.open"] = function(app)
    app:_pushModal({
        type = "confirm",
        title = "停止调度确认",
        danger = true,
        lines = { "确认停止当前生产调度？", "如需紧急立即停机请使用紧急停机按钮。" },
        onOk = function() app:_cmd("stop", {}) end,
    })
    return true
end

actions["page.prev"] = function(app, data)
    local key = (type(data) == "table" and data.key) or "overview"
    local delta = (type(data) == "table" and data.delta) or -1
    local cur = tonumber(app.state.pages[key]) or 1
    app.state.pages[key] = math.max(1, cur + delta)
    return true
end

actions["page.next"] = function(app, data)
    local key = (type(data) == "table" and data.key) or "overview"
    local delta = (type(data) == "table" and data.delta) or 1
    local cur = tonumber(app.state.pages[key]) or 1
    app.state.pages[key] = math.max(1, cur + delta)
    return true
end

actions["overview.rescan"] = function(app) app:_cmd("rescan", {}) return true end
actions["devices.rescan"] = function(app) app:_cmd("rescan", {}) return true end
actions["overview.ackAll"] = function(app) app:_cmd("alert.ackAll", {}) return true end
actions["alerts.ackAll"] = function(app) app:_cmd("alert.ackAll", {}) return true end
actions["wizard.done"] = function(app) app:_cmd("wizard.done", {}) return true end

actions["overview.target"] = function(app, data)
    if data == nil then return false end
    app.state.selectedTarget = data
    app.state.chartKey = data
    app.state.chartView = "detail"
    app.state.tab = "charts"
    app:_cmd("chart.select", { key = data }, true)
    return true
end

actions["targets.select"] = function(app, data)
    app.state.selectedTarget = data
    return true
end

actions["targets.compactRow"] = function(app, data)
    app.state.selectedTarget = data
    local t = findTarget(app.state.lastSnapshot, data)
    openGoalEditor(app, data, t and t.goal or 0)
    return true
end

actions["target.toggleSource"] = function(app, data)
    if type(data) ~= "table" or not data.key then return false end
    local nextSrc = data.source == "ME" and "GUI" or "ME"
    app:_cmd("target.set", { key = data.key, source = nextSrc })
    return true
end

actions["target.toggleEnabled"] = function(app, data)
    if type(data) ~= "table" or not data.key then return false end
    app:_cmd("target.set", { key = data.key, enabled = not data.enabled })
    return true
end

actions["target.editGoal"] = function(app, data)
    if type(data) ~= "table" or not data.key then return false end
    openGoalEditor(app, data.key, data.goal or 0)
    return true
end

actions["target.editBatch"] = function(app, data)
    if type(data) ~= "table" or not data.key then return false end
    pushNumpad(app, "设置目标批量 batch", data.batch or 0, function(num)
        app:_cmd("target.set", { key = data.key, batch = num })
    end)
    return true
end

actions["target.preset"] = function(app, data)
    if type(data) ~= "table" or not data.key then return false end
    app:_cmd("target.set", { key = data.key, goal = math.max(0, tonumber(data.goal) or 0) })
    return true
end

actions["target.removeOpen"] = function(app, data)
    if type(data) ~= "table" or not data.key then return false end
    local label = tostring(data.label or data.key)
    local lines = { "目标: " .. label, "此操作属于危险操作，是否继续？" }
    if data.source == "ME" then
        lines[#lines + 1] = "注意: ME 来源目标将由后端停用（不物理删除）。"
    else
        lines[#lines + 1] = "GUI 目标将被移除（target.remove）。"
    end
    local key = data.key
    app:_pushModal({
        type = "confirm",
        title = "危险操作二次确认",
        danger = true,
        lines = lines,
        onOk = function() app:_cmd("target.remove", { key = key }) end,
    })
    return true
end

actions["picker.fluidOpen"] = function(app)
    app.state.pages.fluidPicker = 1
    app:_pushModal({ type = "fluid_picker", search = "", selectedKey = nil, goal = "10000", batch = "64" })
    return true
end

actions["picker.itemOpen"] = function(app)
    app:_pushModal({ type = "item_add", itemName = "", label = "", goal = "10000", batch = "1", focus = "itemName" })
    return true
end

actions["fluid.clearSearch"] = function(app)
    local m = topModal(app.state)
    if m and m.type == "fluid_picker" then
        m.search = ""
        m.selectedKey = nil
        app.state.pages.fluidPicker = 1
    end
    return true
end

actions["fluid.searchSet"] = function(app, data)
    local m = topModal(app.state)
    if m and m.type == "fluid_picker" then
        m.search = tostring(data or "")
        m.selectedKey = nil
        app.state.pages.fluidPicker = 1
    end
    return true
end

actions["fluid.select"] = function(app, data)
    local m = topModal(app.state)
    if m and m.type == "fluid_picker" and type(data) == "table" then
        m.selectedKey = data.key
        m.selectedLabel = data.label
    end
    return true
end

actions["fluid.editGoal"] = function(app)
    local m = topModal(app.state)
    if m and m.type == "fluid_picker" then
        local picker = m
        pushNumpad(app, "设置新流体目标量", picker.goal, function(num)
            picker.goal = tostring(math.floor(num + 0.5))
        end)
    end
    return true
end

actions["fluid.editBatch"] = function(app)
    local m = topModal(app.state)
    if m and m.type == "fluid_picker" then
        local picker = m
        pushNumpad(app, "设置新流体批量", picker.batch, function(num)
            picker.batch = tostring(math.floor(num + 0.5))
        end)
    end
    return true
end

local function addFluidFromModal(app, m)
    if not m.selectedKey then
        app:_toast("请先选择一个流体", "warn")
        return false
    end
    local goal, gerr = Theme.parseAmount(m.goal)
    local batch, berr = Theme.parseAmount(m.batch)
    if not goal then app:_toast(tostring(gerr), "error") return false end
    if not batch then app:_toast(tostring(berr), "error") return false end
    local ok = app:_cmd("target.add", {
        kind = "fluid",
        fluidKey = m.selectedKey,
        label = m.selectedLabel or m.selectedKey,
        goal = goal,
        batch = batch,
        source = "GUI",
    }, true)
    if ok then
        app:_popModal()
        app:_toast("已添加流体目标: " .. tostring(m.selectedLabel or m.selectedKey), "ok")
    end
    return true
end

actions["fluid.add"] = function(app)
    local m = topModal(app.state)
    if m and m.type == "fluid_picker" then return addFluidFromModal(app, m) end
    return false
end

actions["item.focus"] = function(app, data)
    local m = topModal(app.state)
    if m and m.type == "item_add" then
        m.focus = (data == "label") and "label" or "itemName"
    end
    return true
end

actions["item.preset"] = function(app, data)
    local m = topModal(app.state)
    if m and m.type == "item_add" and type(data) == "table" then
        m.itemName = tostring(data.name or "")
        m.label = tostring(data.label or "")
    end
    return true
end

actions["item.editGoal"] = function(app)
    local m = topModal(app.state)
    if m and m.type == "item_add" then
        local item = m
        pushNumpad(app, "设置新物品目标量", item.goal, function(num)
            item.goal = tostring(math.floor(num + 0.5))
        end)
    end
    return true
end

actions["item.editBatch"] = function(app)
    local m = topModal(app.state)
    if m and m.type == "item_add" then
        local item = m
        pushNumpad(app, "设置新物品批量", item.batch, function(num)
            item.batch = tostring(math.floor(num + 0.5))
        end)
    end
    return true
end

local function addItemFromModal(app, m)
    local name = tostring(m.itemName or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then
        app:_toast("请先用键盘输入物品 ID 或点击预设物品", "warn")
        return false
    end
    local goal, gerr = Theme.parseAmount(m.goal)
    local batch, berr = Theme.parseAmount(m.batch)
    if not goal then app:_toast(tostring(gerr), "error") return false end
    if not batch then app:_toast(tostring(berr), "error") return false end
    local label = tostring(m.label or "")
    if label == "" then label = name end
    local ok = app:_cmd("target.add", {
        kind = "item",
        itemName = name,
        label = label,
        goal = goal,
        batch = batch,
        source = "GUI",
    }, true)
    if ok then
        app:_popModal()
        app:_toast("已添加物品目标: " .. label, "ok")
    end
    return true
end

actions["item.add"] = function(app)
    local m = topModal(app.state)
    if m and m.type == "item_add" then return addItemFromModal(app, m) end
    return false
end

actions["chart.overview"] = function(app)
    app.state.chartView = "overview"
    app.state.chartKey = nil
    app:_cmd("chart.select", {}, true)
    return true
end

actions["chart.selectKey"] = function(app, data)
    if data == nil then return false end
    app.state.chartView = "detail"
    app.state.chartKey = data
    app:_cmd("chart.select", { key = data }, true)
    return true
end

actions["chart.step"] = function(app, data)
    local snap = app.state.lastSnapshot
    local list = (type(snap) == "table" and type(snap.targets) == "table") and snap.targets or {}
    if #list == 0 then return false end
    local curKey = app.state.chartKey or (type(snap.charts) == "table" and type(snap.charts.detail) == "table" and snap.charts.detail.key)
    local idx = 1
    for i, t in ipairs(list) do
        if type(t) == "table" and t.key == curKey then idx = i break end
    end
    local step = tonumber(data) or 1
    idx = (idx - 1 + step) % #list + 1
    local nt = list[idx]
    if type(nt) == "table" then
        app.state.chartView = "detail"
        app.state.chartKey = nt.key
        app:_cmd("chart.select", { key = nt.key }, true)
        return true
    end
    return false
end

actions["chart.dim"] = function(app, data)
    local dim = (data == "day") and "day" or "hour"
    app.state.chartDim = dim
    app:_cmd("chart.dim", { dim = dim }, true)
    return true
end

actions["devices.select"] = function(app, data)
    app.state.selectedDevice = data
    return true
end

actions["devices.calibKind"] = function(app, data)
    if data == "miner" or data == "pump" then app.state.calibKind = data return true end
    return false
end

actions["devices.cycleSem"] = function(app, data)
    if type(data) == "string" then app.state.calibSemantic = data return true end
    return false
end

actions["devices.paramMap"] = function(app, data)
    if type(data) ~= "table" then return false end
    app:_cmd("param.map", { kind = data.kind, semantic = data.semantic, key = data.key })
    return true
end

actions["devices.configOpen"] = function(app, data)
    if type(data) ~= "table" then return false end
    local name = tostring(data.name or "")
    pushNumpad(app, "可调参数 " .. name, data.value, function(num)
        app.state.configLocal[name] = num
        app:_cmd("config.set", { name = name, value = num })
    end)
    return true
end

actions["devices.compactMode"] = function(app, data)
    app.state.devicesCompactMode = (data == "calib") and "calib" or "list"
    return true
end

actions["alerts.ack"] = function(app, data)
    if data == nil then return false end
    app:_cmd("alert.ack", { id = data }, true)
    return true
end

actions["banner.ack"] = function(app, data)
    if data ~= nil then
        app:_cmd("alert.ack", { id = data }, true)
        return true
    end
    app:_cmd("alert.ackAll", {}, true)
    return true
end

actions["alerts.noop"] = function(app) return true end
actions["alerts.filter"] = function(app)
    app.state.alertsUnackedOnly = not app.state.alertsUnackedOnly
    app.state.pages.alerts = 1
    return true
end

actions["numpad.key"] = function(app, k)
    local m = topModal(app.state)
    if not m or m.type ~= "numpad" then return false end
    k = tostring(k or "")
    m.text = tostring(m.text or "")
    if k == "back" then
        m.text = string.sub(m.text, 1, math.max(0, #m.text - 1))
        m.err = nil
        return true
    elseif k == "clear" then
        m.text = ""
        m.err = nil
        return true
    end
    if #m.text >= 20 then
        m.err = "输入过长"
        return true
    end
    if k == "." then
        if not m.text:find("%.", 1) and not m.text:find("[kKmMgGtT]") then
            m.text = (m.text == "" and "0." or (m.text .. "."))
            m.err = nil
        end
    elseif k == "K" or k == "M" or k == "G" then
        if m.text ~= "" and m.text:sub(-1):match("%d") then
            m.text = m.text .. k
            m.err = nil
        end
    elseif k:match("^%d$") then
        m.text = m.text .. k
        m.err = nil
    end
    return true
end

actions["numpad.ok"] = function(app)
    local m = topModal(app.state)
    if not m or m.type ~= "numpad" then return false end
    local num, err = Theme.parseAmount(m.text)
    if not num then
        m.err = err or "无效数字"
        app:_toast(tostring(m.err), "warn")
        return true
    end
    app:_popModal()
    if type(m.onOk) == "function" then
        local ok, cerr = pcall(m.onOk, num)
        if not ok then app:_toast("写入参数异常: " .. tostring(cerr), "error") end
    end
    return true
end

function Input.runAction(app, action, data, hit)
    local fn = actions[action]
    if type(fn) ~= "function" then return false end
    local ok, res = pcall(fn, app, data, hit)
    if not ok then
        app:_toast("操作失败: " .. tostring(res), "error")
        return false
    end
    return res ~= false
end

function Input.touch(app, x, y)
    x = math.floor(tonumber(x) or 0)
    y = math.floor(tonumber(y) or 0)
    if x < 1 or y < 1 then return false end
    local st = app.state
    if not st.rendered or type(st.hits) ~= "table" then
        app:_refresh()
    end
    local hits = st.hits or {}
    local topLayer = #(st.modals or {})
    for i = #hits, 1, -1 do
        local h = hits[i]
        if type(h) == "table" and (h.layer or 0) == topLayer and Input.hit(h, x, y) then
            local handled = Input.runAction(app, h.action, h.data, h)
            app:_refresh()
            return handled or true
        end
    end
    -- 模态打开时点空白处也拦截，不透传到背景
    if topLayer > 0 then return true end
    return false
end

local function backspaceText(s)
    s = tostring(s or "")
    local n = Theme.ulen(s)
    if n <= 0 then return "" end
    return Theme.usub(s, 1, n - 1)
end

local function normalizeChar(ch, code)
    local s = nil
    local c = tonumber(code) or 0
    if type(ch) == "string" then
        if ch ~= "" then s = ch end
        if s == "\r" or s == "\n" then
            c = (c ~= 0) and c or 28
            s = nil
        end
        if s == "\b" then
            c = (c ~= 0) and c or 14
            s = nil
        end
        if s == "\t" then
            c = (c ~= 0) and c or 15
            s = nil
        end
    elseif type(ch) == "number" then
        if ch == 13 or ch == 10 then c = c ~= 0 and c or 28
        elseif ch == 8 then c = c ~= 0 and c or 14
        elseif ch == 9 then c = c ~= 0 and c or 15
        elseif ch >= 32 and ch < 127 then s = string.char(ch) end
    end
    return s, c
end

local function handleModalKey(app, m, s, code)
    if m.type == "numpad" then
        if code == 28 then return Input.runAction(app, "numpad.ok") end
        if code == 1 then return Input.runAction(app, "numpad.cancel") end
        if code == 14 then return Input.runAction(app, "numpad.key", "back") end
        if s and s:match("^[%d%.kKmMgG]$") then
            return Input.runAction(app, "numpad.key", s:upper())
        end
        return true
    elseif m.type == "confirm" then
        if code == 28 or s == "y" or s == "Y" then return Input.runAction(app, "confirm.ok") end
        if code == 1 or s == "n" or s == "N" then return Input.runAction(app, "confirm.cancel") end
        return true
    elseif m.type == "fluid_picker" then
        if code == 1 then Input.runAction(app, "modal.close")
        elseif code == 14 then
            m.search = backspaceText(m.search)
            m.selectedKey = nil
            app.state.pages.fluidPicker = 1
        elseif code == 28 then
            if m.selectedKey then
                addFluidFromModal(app, m)
            else
                local first = TargetsPage.filteredFluids(m.search)[1]
                if first then m.selectedKey, m.selectedLabel = first.key, first.label end
            end
        elseif code == 200 or code == 208 then
            local list = TargetsPage.filteredFluids(m.search)
            if #list > 0 then
                local idx = 0
                for i, f in ipairs(list) do if f.key == m.selectedKey then idx = i break end end
                local step = code == 208 and 1 or -1
                idx = (idx - 1 + step) % #list + 1
                m.selectedKey, m.selectedLabel = list[idx].key, list[idx].label
            end
        elseif s and #s == 1 and s:byte(1) >= 32 and s:byte(1) < 127 then
            m.search = tostring(m.search or "") .. s
            m.selectedKey = nil
            app.state.pages.fluidPicker = 1
        end
        return true
    elseif m.type == "item_add" then
        if code == 1 then Input.runAction(app, "modal.close")
        elseif code == 28 then addItemFromModal(app, m)
        elseif code == 14 then
            local f = m.focus == "label" and "label" or "itemName"
            m[f] = backspaceText(m[f])
        elseif s and #s == 1 and s:byte(1) >= 32 and s:byte(1) < 127 then
            local f = m.focus == "label" and "label" or "itemName"
            m[f] = tostring(m[f] or "") .. s
        end
        return true
    end
    return false
end

function Input.key(app, ch, code)
    local s, c = normalizeChar(ch, code)
    local st = app.state
    local m = topModal(st)
    local handled = false
    if m then
        handled = handleModalKey(app, m, s, c)
        app:_refresh()
        return handled
    end

    if c == 15 then
        local idx = 1
        for i, id in ipairs(TAB_ORDER) do if id == st.tab then idx = i break end end
        st.tab = TAB_ORDER[idx % #TAB_ORDER + 1]
        handled = true
    elseif c == 1 then
        if st.tab ~= "overview" then st.tab = "overview" handled = true end
    elseif s and #s == 1 and s:byte(1) then
        local b = s:byte(1)
        if s >= "1" and s <= "5" then
            st.tab = TAB_ORDER[tonumber(s)]
            handled = true
        elseif b >= 32 and b < 127 then
            local k = s:lower()
            if k == "e" then handled = Input.runAction(app, "estop.open")
            elseif k == "s" then
                local running = st.lastSnapshot and st.lastSnapshot.running == true
                handled = Input.runAction(app, running and "stop.open" or "start.open")
            elseif k == "r" then
                app:_cmd("rescan", {})
                handled = true
            elseif k == "a" then
                app:_cmd("alert.ackAll", {})
                handled = true
            elseif st.tab == "targets" then
                if k == "n" then handled = Input.runAction(app, "picker.fluidOpen")
                elseif k == "g" then
                    local t = findTarget(st.lastSnapshot, st.selectedTarget)
                    if not t and type(st.lastSnapshot) == "table" and type(st.lastSnapshot.targets) == "table" then
                        t = st.lastSnapshot.targets[1]
                    end
                    if t then
                        st.selectedTarget = t.key
                        handled = Input.runAction(app, "target.editGoal", { key = t.key, goal = t.goal })
                    end
                elseif k == "d" then
                    local t = findTarget(st.lastSnapshot, st.selectedTarget)
                    if t then
                        handled = Input.runAction(app, "target.removeOpen",
                            { key = t.key, label = t.label, source = t.source })
                    end
                end
            elseif st.tab == "charts" then
                if k == "h" then handled = Input.runAction(app, "chart.dim", "hour")
                elseif k == "d" then handled = Input.runAction(app, "chart.dim", "day") end
            end
        end
    end

    if not handled and st.tab == "charts" then
        if c == 203 then handled = Input.runAction(app, "chart.step", -1)
        elseif c == 205 then handled = Input.runAction(app, "chart.step", 1) end
    elseif not handled and st.tab == "targets" and (c == 200 or c == 208) then
        local list = (type(st.lastSnapshot) == "table" and type(st.lastSnapshot.targets) == "table") and st.lastSnapshot.targets or {}
        if #list > 0 then
            local idx = 1
            for i, t in ipairs(list) do if type(t) == "table" and t.key == st.selectedTarget then idx = i break end end
            idx = (idx - 1 + (c == 208 and 1 or -1)) % #list + 1
            st.selectedTarget = list[idx] and list[idx].key or nil
            handled = true
        end
    end

    if handled then app:_refresh() end
    return handled
end

return Input
