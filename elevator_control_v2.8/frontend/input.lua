local Theme = require("theme")
local TargetsPage = require("pages/targets")
local Ore = require("ore_picker")
local Samples = require("frontend/samples")
local Text = require("textpad")
local Monitor = require("frontend/monitor")
local Input = {}
local TAB_ORDER = {}
for i, tab in ipairs(require("layout").TABS) do TAB_ORDER[i] = tab.id end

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
        accept = "紧急停机",
        lines = {"立即停止全部泵与矿机？", "当前切换任务将取消，自动调度将关闭。"},
        onOk = function() app:_cmd("emergency_stop", {}) end,
    })
end

local function openGoalEditor(app, key, goal)
    pushNumpad(app, "设置目标量 (K/M/G 后缀)", goal, function(num)
        app:_cmd("target.set", { key = key, goal = num })
    end)
end

local actions = {}

actions["diagnostics"] = function(app) app.state.diagnostics = true return true end

actions["targets.filter"] = function(app, filter)
    local st = app.state
    st.targetFilter, st.selectedTarget, st.lastTargetKey = filter, nil, nil
    st.pages.targets, st.targetDetail, st.tab = 1, false, "targets"
    return true
end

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
            if data == "devices" then app.state.devicesCompactMode = "list" end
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
        accept = "启动调度",
        lines = { "启动太空电梯自动调度？", "泵和矿机会优先补充库存比例最低的目标。" },
        onOk = function() app:_cmd("start", {}) end,
    })
    return true
end

actions["stop.open"] = function(app)
    app:_pushModal({
        type = "confirm",
        title = "停止调度确认",
        danger = true,
        accept = "停止调度",
        lines = { "停止当前生产调度？", "泵和矿机将停止工作，保留已有目标设置。" },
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
    app.state.targetDetail = true
    return true
end

actions["targets.back"] = function(app)
    app.state.targetDetail = false
    return true
end

actions["target.resume"] = function(app, data)
    app:_pushModal({type = "confirm", title = "解除挂起", accept = "重新尝试",
        lines = {"解除挂起：" .. data.label .. "？", "调度运行时将重新检查库存与生产条件。"},
        onOk = function() app:_cmd("target.resume", {key = data.key}) end})
    return true
end

actions["target.toggleEnabled"] = function(app, data)
    if type(data) ~= "table" or not data.key then return false end
    if data.review then return actions["picker.itemOpen"](app, data) end
    if not data.enabled and (data.goal <= 0 or data.batch <= 0) then
        app:_toast("请先设置有效的目标量与生产参数", "warn")
        return true
    end
    app:_cmd("target.set", { key = data.key, enabled = not data.enabled })
    return true
end

actions["target.editGoal"] = function(app, data)
    if type(data) ~= "table" or not data.key then return false end
    openGoalEditor(app, data.key, data.goal or 0)
    return true
end

local function editParams(app, item, batch, save)
    batch = math.floor(tonumber(batch) or 0)
    app:_pushModal({type = "params", item = item, values = {
        math.max(1, math.floor(batch / 1000)), math.max(item and 0 or 1, batch % 1000)}, save = save})
    return true
end

actions["target.editBatch"] = function(app, t)
    if t.review then return actions["picker.itemOpen"](app, t) end
    return editParams(app, t.kind == "item", t.batch, function(n)
        return app:_cmd("target.set", {key = t.key, batch = n})
    end)
end

actions["target.resetBatch"] = function(app, t)
    app:_pushModal({type = "confirm", title = "恢复默认参数", accept = "恢复",
        lines = {"恢复 " .. t.label .. " 的默认星球和气体？"},
        onOk = function() app:_cmd("target.set", {key = t.key, resetBatch = true}) end})
    return true
end

local function setPart(app, m, i, n)
    local min = (i == 2 and m.item) and 0 or 1
    local max = m.item and (i == 1 and 13 or 300) or (i == 1 and 99 or 999)
    if n < min or n > max or n ~= math.floor(n) then
        app:_toast("请输入 " .. min .. " 至 " .. max .. " 的整数", "warn")
    else
        m.values[i] = math.floor(n)
    end
    return true
end

actions["params.step"] = function(app, data)
    local m = topModal(app.state)
    return setPart(app, m, data[1], m.values[data[1]] + data[2])
end

actions["params.edit"] = function(app, i)
    local m = topModal(app.state)
    pushNumpad(app, i == 1 and (m.item and "无人机等级" or "星球") or (m.item and "采矿距离" or "气体"),
        m.values[i], function(n) setPart(app, m, i, n) end)
    return true
end

actions["params.save"] = function(app)
    local m = topModal(app.state)
    if m.save(m.values[1] * 1000 + m.values[2]) then app:_popModal() end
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
    if data.preset then app:_toast("预置流体可以停用", "warn"); return true end
    app:_pushModal({type = "confirm", danger = true, title = "删除目标", accept = "删除",
        lines = {"删除目标：" .. label .. "？", "删除后需重新添加目标。"},
        onOk = function()
            if app:_cmd("target.remove", {key = data.key}) then
                app.state.targetDetail = false
                if app.state.chartKey == data.key then actions["chart.overview"](app) end
            end
        end})
    return true
end

local function pickSample(app, item, target, goal)
    local picker = Ore.open(app, target, item, goal)
    if picker.id then Monitor.open(app, picker) end
    return true
end

actions["picker.itemOpen"] = function(app, target)
    if target then return pickSample(app, nil, target) end
    Samples.open(app, function(item) pickSample(app, item) end, true)
    return true
end

actions["samples.catalog"] = function(app)
    app:_popModal()
    Ore.open(app)
    return true
end

actions["samples.batch"] = function(app)
    local m = topModal(app.state)
    if m.pending or #m.all == 0 then return false end
    require("frontend/importer").open(app, m.all, pushNumpad)
    return true
end

actions["samples.manual"] = function(app)
    app:_popModal()
    app:_pushModal({type = "item_add", itemName = "", label = "", goal = "10000", focus = "itemName"})
    return true
end

actions["ore.sample"] = function(app)
    local m = topModal(app.state)
    Samples.open(app, function(item)
        Ore.bind(app, m, item)
        if m.id then Monitor.open(app, m) end
    end)
    return true
end

actions["ore.back"] = function(app) topModal(app.state).details = false; return true end

actions["ore.clear"] = function(app)
    Ore.filter(app, topModal(app.state), "")
    return true
end

actions["ore.select"] = function(app, id)
    local m = topModal(app.state)
    m.id, m.details, m.explicit = id, true, true
    Ore.refresh(m, app.state.lastSnapshot)
    return true
end

actions["ore.mode"] = function(app, mode)
    local m = topModal(app.state)
    m.mode = mode
    Ore.refresh(m, app.state.lastSnapshot)
    return true
end

actions["ore.goal"] = function(app)
    local m = topModal(app.state)
    pushNumpad(app, "采矿库存目标", m.goal, function(n) m.goal = tostring(math.floor(n)) end)
    return true
end

actions["ore.search"] = function(app)
    local m = topModal(app.state)
    Text.open(app, "搜索  /  拼音、中文、ID、编号", m.query, 160, function(q) Ore.filter(app, m, q) end)
    return true
end

actions["ore.apply"] = function(app)
    local m = topModal(app.state)
    if not m.id then app:_toast("请点选开采产物", "warn"); return true end
    return Monitor.open(app, m)
end

actions["monitor.save"] = function(app)
    local key = Monitor.save(app, topModal(app.state))
    if key then
        actions["targets.filter"](app, "item")
        app.state.selectedTarget = key
    end
    return true
end

actions["text.key"] = function(app, key)
    return Text.key(app, topModal(app.state), key)
end

actions["item.focus"] = function(app, data)
    local m = topModal(app.state)
    if m and m.type == "item_add" then
        m.focus = (data == "label") and "label" or "itemName"
    end
    return true
end

actions["item.keyboard"] = function(app)
    local m = topModal(app.state)
    local field = m.focus
    Text.open(app, field == "label" and "显示名称" or "库存物品 ID", m[field], 160, function(value) m[field] = value end)
    return true
end

actions["item.sample"] = function(app)
    local m = topModal(app.state)
    require("frontend/samples").open(app, function(item)
        m.sample = item
        m.itemName = item.name .. ":" .. math.floor(item.damage)
        m.label = item.label
        app:_toast(item.error and "样品已识别，ME 暂不可读" or "ME 库存：" .. Theme.comma(item.count), item.error and "warn" or "ok")
    end)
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

local function addItemFromModal(app, m)
    local name = tostring(m.itemName or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local raw, meta = name:match("^(.+:.+):(%d+)$")
    name = raw or name
    if not name:match("^[%w_%.%-]+:[%w_%.%/-]+$") or (meta and tonumber(meta) > 2147483647) then
        app:_toast("请填写物品 ID：模组名:物品名[:Damage]", "warn")
        return true
    end
    local item = {name = name, label = m.label ~= "" and m.label or name, damage = tonumber(meta) or 0}
    if m.sample and item.name == m.sample.name and item.damage == m.sample.damage then
        item.oreNames, item.sampleLabel = m.sample.oreNames, m.sample.label
    end
    app:_popModal()
    return pickSample(app, item, nil, m.goal)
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
    local list = TargetsPage.filtered(snap, {targetFilter = "enabled"})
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
    if data ~= "recent" and data ~= "hour" and data ~= "day" then return false end
    app.state.chartDim = data
    if data ~= "recent" then app:_cmd("chart.dim", {dim = data}, true) end
    return true
end

actions["devices.plasmaSide"] = function(app, side)
    return app:_cmd("config.set", {name="PLASMA_SIDE", value=side})
end
actions["devices.plasmaRefresh"] = function(app) return app:_cmd("plasma.refresh", {}) end

actions["devices.filter"] = function(app)
    local st = app.state
    st.onlineOnly, st.pages.devices, st.selectedDevice = not st.onlineOnly, 1, nil
    st.devicesCompactMode = "list"
    return true
end

actions["devices.forget"] = function(app, dev)
    local st = app.state
    local snap = st.lastSnapshot
    local routes = snap.supply.routes or {}
    local ids, bound = {}, 0
    for _, d in ipairs(snap.devices.list) do
        local addr = d.address
        if d.gone and (dev == "all" or (dev and addr == dev.address)) then
            if addr == snap.ports.address or addr == routes.item or addr == routes.fluid or addr == routes.supply then
                bound = bound + 1
            else
                ids[#ids + 1] = addr
            end
        end
    end
    local unbind = bound > 0 and dev ~= "all"
    if unbind then
        if snap.running then app:_toast("请先停止调度再解除设备绑定", "warn"); return true end
        ids[1] = dev.address
    end
    if #ids == 0 then
        app:_toast(bound > 0 and "保留已绑定设备，可单独移除" or "没有可移除的离线设备", "warn")
        return true
    end
    app:_pushModal({type="confirm", title="清理离线设备", danger=true, accept="移除",
        lines=unbind and {"移除 " .. dev.label .. " 并解除其绑定？",
            dev.address == snap.ports.address and "转运器将恢复自动选择，保留各面方向。"
                or "解除主网绑定也会关闭耗材子网监测。",
            "重新接入后可发现设备，原绑定不会自动恢复。"}
            or {dev == "all" and ("移除 " .. #ids .. " 条离线记录") or dev.label,
            "保留已绑定设备 " .. bound .. " 台。重新接入可再次发现。"},
        onOk=function()
            if app:_cmd("devices.forget", {addresses=ids, unbind=unbind}) then
                if unbind then st.portsAddress, st.supplyDraft, st.portsDraft = nil, nil, nil end
                st.selectedDevice, st.pages.devices, st.devicesCompactMode = nil, 1, "list"
            end
        end})
    return true
end

actions["devices.select"] = function(app, data)
    app.state.selectedDevice = data
    app.state.pages.deviceParams = 1
    if app.L.W < 78 then app.state.devicesCompactMode = "detail" end
    return true
end

actions["target.threshold"] = function(app, t)
    app:_pushModal({type = "threshold", target = t})
    return true
end

actions["threshold.set"] = function(app, value)
    local t = topModal(app.state).target
    local function save(n)
        if app:_cmd("target.threshold", {key = t.key, value = n}) then app:_popModal() end
    end
    if value == "edit" then
        pushNumpad(app, "重启百分比  1 至 100", t.restartPercent, save)
    elseif value == "default" then save(false)
    else save(value) end
    return true
end

actions["devices.address"] = function(app, dev)
    local function read(obj, method)
        local ok, value = pcall(function() return obj[method]() end)
        return ok and value or "暂不可读"
    end
    app:_pushModal({type = "address", device = dev, host = read(app.env.computer, "address"),
        screen = read(app.gpu, "getScreen")})
    return true
end

actions["devices.standby"] = function(app)
    local value = app.state.lastSnapshot.tunables.AUTO_STANDBY == 1 and 0 or 1
    app:_cmd("config.set", {name = "AUTO_STANDBY", value = value})
    return true
end

actions["devices.configSelect"] = function(app, name) app.state.configName = name return true end
actions["devices.candidate"] = function(app, key) app.state.candidate = key return true end
actions["devices.rotate"] = function(app)
    local interval = app.state.lastSnapshot.tunables.ROTATE_SECONDS or 0
    app:_cmd("config.set", {name = "ROTATE_SECONDS", value = interval > 0 and 0 or 10})
    return true
end

actions["devices.calibKind"] = function(app, data)
    app.state.candidate = nil
    app.state.calibSemantic = data == "miner" and "distance" or "planet"
    if data == "miner" or data == "pump" then app.state.calibKind = data return true end
    return false
end

actions["devices.cycleSem"] = function(app, data)
    app.state.candidate = nil
    if type(data) == "string" then app.state.calibSemantic = data return true end
    return false
end

actions["devices.paramMap"] = function(app, data)
    if type(data) ~= "table" then return false end
    if app:_cmd("param.map", data) then app.state.candidate = nil end
    return true
end

actions["devices.configOpen"] = function(app, data)
    if type(data) ~= "table" then return false end
    local name = tostring(data.name or "")
    pushNumpad(app, data.label or name, data.value == false and "关闭" or data.value, function(num)
        app:_cmd("config.set", { name = name, value = num })
    end)
    return true
end

actions["devices.compactMode"] = function(app, data)
    app.state.devicesCompactMode = data
    return true
end

actions["alerts.sensor"] = function(app, address)
    local m = topModal(app.state)
    if not m or m.type ~= "alert_detail" then return false end
    m.sensor, m.sensorError = app.backend.sensor(address)
    app.state.pages.sensor = 1
    return true
end

actions["alerts.detail"] = function(app, data)
    app.state.pages.sensor = 1
    app:_pushModal({type = "alert_detail", alert = data})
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
    if action == "drone.refresh" then return app:_cmd("ports.inspect", {}, true) end
    if action:sub(1, 7) == "import." then return require("frontend/importer").handle(app, action, data) end
    if action:sub(1, 8) == "samples." and not actions[action] then return Samples.handle(app, action, data) end
    if action:sub(1, 7) == "supply." then return require("frontend/supply").action(app, action, data, pushNumpad) end
    if action:sub(1, 6) == "ports." then return require("frontend/ports").handle(app, action, data) end
    if action == "monitor.strategy" then
        local picker = topModal(app.state).picker
        picker.mode = data
        Ore.refresh(picker, app.state.lastSnapshot)
        return true
    end
    if action:sub(1, 8) == "monitor." and action ~= "monitor.save" then return Monitor.action(app, action, pushNumpad) end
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
    if st.diagnostics then
        st.diagnostics = false
        if not Input.hit(app.L.estop, x, y) then return true end
    end
    if st.blockTouch then return false end
    if not st.rendered or type(st.hits) ~= "table" then
        app:_refresh()
    end
    local hits = st.hits or {}
    local topLayer = #(st.modals or {})
    for i = #hits, 1, -1 do
        local h = hits[i]
        if type(h) == "table" and (h.layer or 0) == topLayer and Input.hit(h, x, y) then
            Input.runAction(app, h.action, h.data, h)
            return true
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

local function normalizeChar(ch, code, unicode)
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
        elseif ch >= 32 and ch < 127 then s = string.char(ch)
        elseif ch >= 128 and unicode and unicode.char then s = unicode.char(ch) end
    end
    return s, c
end

function Input.paste(app, text)
    local m = topModal(app.state)
    if not m or app.state.diagnostics or type(text) ~= "string" then return false end
    text = Text.clean(text)
    if text == "" then return false end
    if m.type == "samples" then
        require("frontend/samples").filter(app, m, Text.append(app, m.query, text, 160))
    elseif m.type == "ore" then
        Ore.filter(app, m, Text.append(app, m.query, text, 160))
    elseif m.type == "item_add" then
        m[m.focus] = Text.append(app, m[m.focus], text, 160)
    elseif m.type == "textpad" then
        m.text = Text.append(app, m.text, text, m.limit)
    elseif m.type == "numpad" then
        local nextText = m.text .. text:upper():gsub("[,， ]", "")
        if #nextText > 20 or not Theme.parseAmount(nextText) then app:_toast("请粘贴有效数值", "warn"); return true end
        m.text, m.err = nextText, nil
    else return false end
    return true
end

local function handleModalKey(app, m, s, code)
    if m.type == "address" or m.type == "threshold" then
        if code == 1 or (code == 28 and m.type == "address") then app:_popModal()
        elseif code == 28 then actions["threshold.set"](app, "edit") end
        return true
    elseif m.type == "importer" then
        if code == 1 then app:_popModal() end
        return true
    elseif m.type == "samples" then
        if code == 1 then app:_popModal()
        elseif code == 14 then require("frontend/samples").filter(app, m, backspaceText(m.query))
        elseif s then Input.paste(app, s) end
        return true
    elseif m.type == "droneInspect" then
        if code == 1 then app:_popModal()
        elseif code == 28 then app:_cmd("ports.inspect", {}, true) end
        return true
    elseif m.type == "monitor" then
        if code == 28 then actions["monitor.save"](app) end
        return true
    elseif m.type == "textpad" then
        if code == 1 then app:_popModal()
        elseif code == 28 then Text.key(app, m, "ok")
        elseif code == 14 then Text.key(app, m, "back")
        elseif s then Input.paste(app, s) end
        return true
    elseif m.type == "numpad" then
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
    elseif m.type == "params" or m.type == "alert_detail" then
        if code == 1 then app:_popModal()
        elseif code == 28 and m.type == "params" then actions["params.save"](app) end
        return true
    elseif m.type == "ore" then
        if code == 28 and m.id then
            if m.details or not app.L.compact then actions["ore.apply"](app) else actions["ore.select"](app, m.id) end
        elseif code == 14 then Ore.filter(app, m, backspaceText(m.query))
        elseif s then Input.paste(app, s) end
        return true
    elseif m.type == "item_add" then
        if code == 1 then Input.runAction(app, "modal.close")
        elseif code == 15 then m.focus = m.focus == "label" and "itemName" or "label"
        elseif code == 28 then addItemFromModal(app, m)
        elseif code == 14 then
            local f = m.focus == "label" and "label" or "itemName"
            m[f] = backspaceText(m[f])
        elseif s and s:byte(1) >= 32 and s:byte(1) ~= 127 then
            local f = m.focus == "label" and "label" or "itemName"
            Input.paste(app, s)
        end
        return true
    end
    return false
end

function Input.key(app, ch, code)
    local s, c = normalizeChar(ch, code, app.env and app.env.unicode)
    local st = app.state
    local m = topModal(st)
    if c == 61 or (not m and (s == "p" or s == "P")) then
        st.diagnostics = not st.diagnostics
        return true
    end
    if st.diagnostics then
        st.diagnostics = false
        if m or c == 1 or c == 28 then return true end
    end
    local handled = false
    if m then
        return handleModalKey(app, m, s, c)
    end

    if c == 15 then
        local idx = 1
        for i, id in ipairs(TAB_ORDER) do if id == st.tab then idx = i break end end
        st.tab = TAB_ORDER[idx % #TAB_ORDER + 1]
        handled = true
    elseif c == 1 then
        if st.tab == "targets" and st.targetDetail then st.targetDetail = false
        elseif st.tab == "charts" and st.chartView == "detail" then Input.runAction(app, "chart.overview")
        elseif st.tab == "devices" and st.devicesCompactMode ~= "list" then st.devicesCompactMode = "list"
        else st.tab = "overview" end
        handled = true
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
                if k == "n" then handled = Input.runAction(app, "picker.itemOpen")
                elseif k == "g" then
                    local t = findTarget(st.lastSnapshot, st.selectedTarget)
                    if t then
                        st.selectedTarget = t.key
                        handled = Input.runAction(app, "target.editGoal", { key = t.key, goal = t.goal })
                    end
                elseif k == "d" then
                    local t = findTarget(st.lastSnapshot, st.selectedTarget)
                    if t then
                        handled = Input.runAction(app, "target.removeOpen",
                            t)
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
        local list = TargetsPage.filtered(st.lastSnapshot or {}, st)
        if #list > 0 then
            local idx = 1
            for i, t in ipairs(list) do if type(t) == "table" and t.key == st.selectedTarget then idx = i break end end
            idx = (idx - 1 + (c == 208 and 1 or -1)) % #list + 1
            st.selectedTarget = list[idx] and list[idx].key or nil
            handled = true
        end
    end

    return handled
end

return Input
