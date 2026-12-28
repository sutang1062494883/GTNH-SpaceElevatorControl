-- tests/test_backend.lua
-- 后端单测 + mock 全场景回归 + main 循环冒烟（最小前端 stub）。
local unpack = table.unpack or unpack

local mock = require("mock.oc")
local Scenarios = require("mock.scenarios")
local cfg = require("config")

local M = {}

-- ===== 测试框架 =====

local passed, failed = 0, 0
local failures = {}
local currentName = nil

local function assertTrue(v, msg)
    if not v then error(msg or "assertion failed", 2) end
end

local function assertEq(a, b, msg)
    if a ~= b then
        error((msg or "") .. " expected [" .. tostring(b) .. "] got [" .. tostring(a) .. "]", 2)
    end
end

local function assertNear(a, b, msg)
    if type(a) ~= "number" or type(b) ~= "number" or math.abs(a - b) > 1e-6 then
        error((msg or "") .. " expected ~" .. tostring(b) .. " got " .. tostring(a), 2)
    end
end

local function test(name, fn)
    currentName = name
    local ok, err = xpcall(fn, debug.traceback)
    if ok then
        passed = passed + 1
        print("  [PASS] " .. name)
    else
        failed = failed + 1
        failures[#failures + 1] = name .. ": " .. tostring(err)
        print("  [FAIL] " .. name .. "\n      " .. tostring(err):gsub("\n", "\n      "))
    end
end

-- ===== 公共辅助 =====

local function makeEnv()
    return {
        component = require("component"),
        event = require("event"),
        computer = require("computer"),
        filesystem = require("filesystem"),
        sides = require("sides"),
        unicode = require("unicode"),
    }
end

-- 重置 mock 并构建标准世界 + 后端（boot 完成）
local function build(opts)
    mock.install(opts or {})
    local w = Scenarios.standardWorld()
    local env = makeEnv()
    local Backend = require("backend")
    local b = Backend.new(env)
    local ok, err = b.boot()
    assertTrue(ok, "boot 失败: " .. tostring(err))
    return {b = b, env = env, w = w}
end

-- 在已有 mock 状态上重新启动后端（模拟重启）
local function bootExisting()
    local env = makeEnv()
    local b = require("backend").new(env)
    local ok, err = b.boot()
    assertTrue(ok, "boot 失败: " .. tostring(err))
    return {b = b, env = env}
end

local function advance(ctx, seconds, stepSize)
    stepSize = stepSize or 1
    local t = mock.state.uptime
    local target = t + seconds
    while t < target - 1e-9 do
        t = math.min(target, t + stepSize)
        mock.setUptime(t)
        ctx.b.tick(t)
    end
end

local function snap(ctx) return ctx.b.snapshot() end

local function findAlert(snapshot, code)
    for _, a in ipairs(snapshot.alerts.list) do
        if a.code == code then return a end
    end
    return nil
end

local function findAlertSnap(alertsSnap, code)
    for _, a in ipairs(alertsSnap.list) do
        if a.code == code then return a end
    end
    return nil
end

local function findDevice(snapshot, address)
    for _, d in ipairs(snapshot.devices.list) do
        if d.address == address then return d end
    end
    return nil
end

local function findTarget(snapshot, key)
    for _, t in ipairs(snapshot.targets) do
        if t.key == key then return t end
    end
    return nil
end

local function checkPure(v, path, seen)
    local tv = type(v)
    if tv == "function" or tv == "userdata" or tv == "thread" then
        error("快照含非纯数据(" .. tv .. ") 于 " .. path)
    end
    if tv == "table" then
        if seen[v] then error("快照存在循环引用 于 " .. path) end
        seen[v] = true
        for k, val in pairs(v) do
            checkPure(k, path .. ".key", seen)
            checkPure(val, path .. "." .. tostring(k), seen)
        end
        seen[v] = nil
    end
end

-- 完整 schema 校验（契约 §2.1）
local function checkSchema(s)
    assertEq(s.version, "2.0", "version")
    assertEq(type(s.time), "number", "time")
    assertEq(type(s.running), "boolean", "running")

    assertEq(type(s.devices), "table", "devices")
    assertEq(type(s.devices.summary), "table", "devices.summary")
    for _, k in ipairs({"pumps", "miners", "transposers", "maintainers", "screens"}) do
        assertEq(type(s.devices.summary[k]), "number", "devices.summary." .. k)
    end
    assertEq(type(s.devices.list), "table", "devices.list")
    for _, d in ipairs(s.devices.list) do
        assertTrue(type(d.id) == "string", "device.id")
        assertTrue(type(d.kind) == "string", "device.kind")
        assertTrue(type(d.label) == "string", "device.label")
        assertTrue(type(d.address) == "string", "device.address")
        assertTrue(d.state == "online" or d.state == "degraded" or d.state == "offline", "device.state")
        if d.lastError then
            assertTrue(type(d.lastError.code) == "string", "lastError.code")
            assertTrue(type(d.lastError.msg) == "string", "lastError.msg")
            assertEq(type(d.lastError.time), "number", "lastError.time")
            assertEq(type(d.lastError.count), "number", "lastError.count")
        end
    end

    assertEq(type(s.sides), "table", "sides")
    for _, sideKey in ipairs({"fluid", "item"}) do
        local side = s.sides[sideKey]
        assertTrue(type(side) == "table", "sides." .. sideKey)
        assertEq(type(side.machineActive), "boolean", "sides." .. sideKey .. ".machineActive")
        assertEq(type(side.workAllowed), "boolean", "sides." .. sideKey .. ".workAllowed")
        if side.active then
            assertTrue(type(side.active.key) == "string")
            assertTrue(type(side.active.label) == "string")
            assertEq(type(side.active.para), "number")
            if sideKey == "fluid" then
                assertEq(type(side.active.planet), "number")
                assertEq(type(side.active.gas), "number")
            else
                assertEq(type(side.active.droneLevel), "number")
                assertEq(type(side.active.program), "number")
            end
        end
        if side.switching then
            assertTrue(type(side.switching.label) == "string")
            assertTrue(side.switching.phase == "stopping" or side.switching.phase == "drone")
            assertEq(type(side.switching.deadline), "number")
        end
    end
    assertEq(type(s.sides.item.droneStock), "table", "droneStock")

    assertEq(type(s.targets), "table", "targets")
    for _, t in ipairs(s.targets) do
        for _, f in ipairs({"key", "kind", "label", "source"}) do
            assertEq(type(t[f]), "string", "target." .. f)
        end
        for _, f in ipairs({"enabled", "suspended"}) do
            assertEq(type(t[f]), "boolean", "target." .. f)
        end
        for _, f in ipairs({"goal", "batch", "cur", "para"}) do
            assertEq(type(t[f]), "number", "target." .. f)
        end
        if t.kind == "fluid" then
            assertEq(type(t.planet), "number", "target.planet")
            assertEq(type(t.gas), "number", "target.gas")
        else
            assertEq(type(t.droneLevel), "number", "target.droneLevel")
            assertEq(type(t.program), "number", "target.program")
        end
    end

    assertEq(type(s.alerts), "table", "alerts")
    assertEq(type(s.alerts.list), "table", "alerts.list")
    for _, a in ipairs(s.alerts.list) do
        assertTrue(type(a.id) ~= "nil", "alert.id")
        assertTrue(a.sev == "info" or a.sev == "warn" or a.sev == "error" or a.sev == "critical", "alert.sev")
        assertEq(type(a.code), "string", "alert.code")
        assertEq(type(a.msg), "string", "alert.msg")
        assertEq(type(a.time), "number", "alert.time")
        assertEq(type(a.count), "number", "alert.count")
        assertEq(type(a.acked), "boolean", "alert.acked")
    end
    if s.alerts.banner then
        assertTrue(type(s.alerts.banner.id) ~= "nil")
        assertEq(type(s.alerts.banner.sev), "string")
        assertEq(type(s.alerts.banner.code), "string")
        assertEq(type(s.alerts.banner.msg), "string")
        assertEq(type(s.alerts.banner.time), "number")
        assertEq(type(s.alerts.banner.count), "number")
    end

    assertEq(type(s.charts), "table", "charts")
    assertEq(type(s.charts.overview), "table", "charts.overview")
    for _, o in ipairs(s.charts.overview) do
        assertEq(type(o.key), "string")
        assertEq(type(o.label), "string")
        assertEq(type(o.cur), "number")
        assertEq(type(o.goal), "number")
    end
    assertEq(type(s.charts.detail), "table", "charts.detail")
    assertEq(type(s.charts.detail.points), "table", "charts.detail.points")
    assertEq(type(s.charts.report), "table", "charts.report")
    assertTrue(s.charts.report.dim == "hour" or s.charts.report.dim == "day", "report.dim")
    assertEq(type(s.charts.report.hour), "table")
    assertEq(type(s.charts.report.day), "table")
    for _, series in ipairs(s.charts.report.hour) do
        assertEq(type(series.key), "string")
        assertEq(type(series.label), "string")
        assertEq(type(series.points), "table")
    end

    assertEq(type(s.logs), "table", "logs")
    assertTrue(#s.logs <= 30, "logs <= 30")
    for _, line in ipairs(s.logs) do assertEq(type(line), "string", "log line") end

    assertEq(type(s.stats), "table", "stats")
    assertEq(type(s.stats.uptime), "number")
    assertEq(type(s.stats.lastTick), "number")
    assertEq(type(s.stats.tickErrors), "number")
    assertEq(type(s.stats.renderErrors), "number")

    assertEq(type(s.wizard), "table", "wizard")
    assertEq(type(s.wizard.needed), "boolean")
    assertEq(type(s.wizard.hardwareOK), "boolean")
    assertEq(type(s.wizard.msg), "string")

    assertEq(type(s.paramKeys), "table", "paramKeys")
    for _, kind in ipairs({"pump", "miner"}) do
        local pk = s.paramKeys[kind]
        assertEq(type(pk), "table", "paramKeys." .. kind)
        assertEq(type(pk.keys), "table")
        assertEq(type(pk.map), "table")
    end

    checkPure(s, "snapshot", {})
end

-- ===== 测试用例 =====

local function testAlerts()
    mock.install({})
    local env = makeEnv()
    local ctx = {now = 100}
    local Alerts = require("alerts")
    local a = Alerts.new(env, ctx)

    local x = a.raise("E1", "info", "first", "k1")
    assertEq(x.count, 1)
    ctx.now = 110
    local y = a.raise("E1", "warn", "first again", "k1")
    assertEq(y.id, x.id, "同 dedupKey 合并")
    assertEq(y.count, 2)
    assertEq(y.sev, "warn", "严重度升级")
    assertEq(y.time, 110)
    assertEq(a.count(), 1)

    ctx.now = 120
    a.raise("E2", "error", "err", nil)
    a.raise("E3", "info", "info2", nil)
    local sn = a.snapshot()
    assertEq(#sn.list, 3)
    assertEq(sn.banner.code, "E2", "banner 取最严重未确认")
    assertEq(sn.banner.sev, "error")

    local ok = a.ack(x.id)
    assertTrue(ok, "ack 成功")
    local ok2 = a.ack(99999)
    assertEq(ok2, false, "ack 不存在的 id")
    local n = a.ackAll()
    assertEq(n, 2, "ackAll 数量")
    sn = a.snapshot()
    assertEq(sn.banner, nil, "全部确认后无 banner")
    -- 重复上报已确认告警会重新浮现
    ctx.now = 130
    a.raise("E2", "error", "err again", nil)
    assertEq(a.snapshot().banner.code, "E2")
    -- 列表上限 100：淘汰最旧已确认
    for i = 1, 130 do
        a.ackAll()
        a.raise("MANY_" .. i, "info", "m" .. i, "many" .. i)
    end
    assertTrue(#a.snapshot().list <= 100, "告警上限 100")
    assertTrue(#a.snapshot().list == 100, "满 100")
end

local function testDevices()
    mock.install({})
    Scenarios.standardWorld()
    local env = makeEnv()
    local ctx = {now = 0}
    local Alerts = require("alerts")
    local Devices = require("devices")
    local alerts = Alerts.new(env, ctx)
    local devices = Devices.new(env, ctx, alerts)
    local res = devices.scan()
    local s = devices.summary()
    assertEq(s.pumps, 2); assertEq(s.miners, 2); assertEq(s.transposers, 1)
    assertEq(s.maintainers, 1); assertEq(s.screens, 1)
    assertEq(#res.added, 9, "首扫发现 泵2+矿机2+转运器+维护器+ME+流体接口+屏幕")

    -- kind 分类
    local kinds = {}
    for _, d in ipairs(devices.list()) do kinds[d.kind] = (kinds[d.kind] or 0) + 1 end
    assertEq(kinds.pump, 2); assertEq(kinds.miner, 2); assertEq(kinds.transposer, 1)
    assertEq(kinds.maintainer, 1); assertEq(kinds.me, 1); assertEq(kinds.fluid_if, 1); assertEq(kinds.screen, 1)

    -- safe 成功
    local pumpRec = devices.kindList("pump")[1]
    local ok, name = devices.safe(pumpRec, "getName")
    assertEq(ok, true); assertEq(name, "gregtech:projectmodulepump")
    local okP, params = devices.safe(pumpRec, "getParameters")
    assertEq(okP, true); assertEq(type(params), "table"); assertEq(params.batch, 64)

    -- 错误分类
    assertEq(devices.classify("component not connected: x"), "disconnected")
    assertEq(devices.classify("not enough energy"), "no_energy")
    assertEq(devices.classify("invalid slot"), "bad_args")
    assertEq(devices.classify("something weird"), "unknown")

    -- 失败 → 健康降级 + 指数退避
    mock.faultComponent("pump1", "not enough energy")
    ctx.now = 10
    local ok1, err1 = devices.safe(pumpRec, "getParameters")
    assertEq(ok1, false); assertTrue(tostring(err1):find("energy"), "err 透传")
    assertEq(pumpRec.state, "degraded")
    assertEq(pumpRec.lastError.code, "no_energy")
    assertEq(pumpRec.backoff, 1)
    assertEq(pumpRec.lastError.count, 1)
    local before = mock.findRec("pump1").callCount
    local ok2, err2 = devices.safe(pumpRec, "getParameters") -- 退避期内跳过
    assertEq(ok2, false)
    assertTrue(tostring(err2):find("backoff", 1, true), "退避提示")
    assertEq(mock.findRec("pump1").callCount, before, "退避期内不调用组件")
    ctx.now = 11 -- 退避到期，再次失败 → 退避加倍
    devices.safe(pumpRec, "getParameters")
    assertEq(pumpRec.backoff, 2)
    assertEq(pumpRec.lastError.count, 2)
    assertTrue(alerts.snapshot().banner ~= nil, "失败必须可见告警")
    -- 退避上限 60
    ctx.now = 1000
    for i = 1, 10 do
        pumpRec.nextRetry = 0
        ctx.now = ctx.now + 100
        devices.safe(pumpRec, "getParameters")
    end
    assertEq(pumpRec.backoff, 60, "退避上限 60s")

    -- 恢复
    ctx.now = 2000
    pumpRec.nextRetry = 0
    mock.clearFault("pump1")
    local ok3 = devices.safe(pumpRec, "getParameters")
    assertEq(ok3, true)
    assertEq(pumpRec.state, "online")
    assertEq(pumpRec.lastError, nil)
    assertEq(pumpRec.backoff, 0)

    -- 热插拔：断开 / 恢复
    mock.removeComponent("pump2")
    ctx.now = 2010
    local removed = devices.onRemoved("pump2")
    assertTrue(removed and removed.state == "offline")
    assertEq(findDevice({devices = {list = devices.list()}}, "pump2").state, "offline")
    local rec2 = devices.kindList("pump")[2]
    local ok4, err4 = devices.safe(rec2, "getParameters")
    assertEq(ok4, false)
    mock.restoreComponent("pump2")
    local res2 = devices.scan()
    assertEq(#res2.added, 1, "恢复后重新登记")
    assertEq(rec2.gone, false); assertEq(rec2.state, "online")
    local ok5 = devices.safe(rec2, "getParameters")
    assertEq(ok5, true)

    -- 原始 proxy 直接调用也可经 safe
    local okRaw, rawName = devices.safe(mock.findRec("pump1").proxy, "getName")
    assertEq(okRaw, true); assertEq(rawName, "gregtech:projectmodulepump")
    assertEq(devices.classify("device backoff (unknown)"), "disconnected")
end

-- 清掉设备退避（模拟时间已过）
local function resetPumpBackoff(devices)
    for _, r in ipairs(devices.kindList("pump")) do
        r.nextRetry = 0
    end
end

local function testGtapi()
    mock.install({})
    Scenarios.standardWorld()
    local env = makeEnv()
    local ctx = {now = 0}
    local alerts = require("alerts").new(env, ctx)
    local devices = require("devices").new(env, ctx, alerts)
    local gtapi = require("gtapi").new(env, ctx, devices, alerts)
    devices.scan()
    assertTrue(gtapi.discoverAll())

    local snap = gtapi.snapshot()
    assertEq(snap.pump.map.planet, "planetType")
    assertEq(snap.pump.map.gas, "gasType")
    assertEq(snap.pump.map.batch, "batch")
    assertEq(snap.miner.map.program, "program")
    assertEq(snap.miner.map.oc, "overclock")
    assertTrue(#snap.pump.keys == 3, "泵发现 3 个键")
    assertTrue(#snap.miner.keys == 2, "矿机发现 2 个键")

    -- 写后读回成功
    local ok, err = gtapi.setForKind("pump", "batch", 32)
    assertTrue(ok, "写 pump batch: " .. tostring(err))
    assertEq(mock.findRec("pump1").machine.params.batch, 32)
    assertEq(mock.findRec("pump2").machine.params.batch, 32)
    local okOc, errOc = gtapi.setForKind("miner", "oc", 1.5)
    assertTrue(okOc, "写 miner oc: " .. tostring(errOc))
    assertNear(mock.findRec("miner1").machine.params.overclock, 1.5)

    -- 写后读回不一致 → 失败 + 告警
    Scenarios.setMachineBehavior("pump1", {ignoreWrites = true})
    local okRb, errRb = gtapi.setForKind("pump", "batch", 16)
    assertEq(okRb, false, "读回不一致应失败")
    assertTrue(tostring(errRb):find("readback", 1, true), "错误说明 readback: " .. tostring(errRb))
    assertEq(mock.findRec("pump2").machine.params.batch, 16, "另一台已写入")
    assertTrue(findAlertSnap(alerts.snapshot(), "PARAM_READBACK") ~= nil, "读回失败告警")
    Scenarios.setMachineBehavior("pump1", {ignoreWrites = false})
    resetPumpBackoff(devices)
    local okFix = gtapi.setForKind("pump", "batch", 16)
    assertTrue(okFix, "恢复后可写")

    -- 校准覆盖 param.map
    local okMap, errMap = gtapi.setMapping("pump", "gas", "batch")
    assertTrue(okMap, "合法覆盖: " .. tostring(errMap))
    assertEq(gtapi.snapshot().pump.map.gas, "batch")
    assertEq(gtapi.snapshot().pump.map.planet, "planetType")
    local okBad, errBad = gtapi.setMapping("pump", "gas", "noSuchKey")
    assertEq(okBad, false); assertTrue(tostring(errBad):find("不存在", 1, true))
    local okBad2, errBad2 = gtapi.setMapping("pump", "foo", "batch")
    assertEq(okBad2, false)
    local okBad3, errBad3 = gtapi.setMapping("other", "gas", "batch")
    assertEq(okBad3, false)
    -- 恢复自动推断
    gtapi.setMapping("pump", "gas", "gasType")
    assertEq(gtapi.snapshot().pump.map.gas, "gasType")

    -- 参数键变化：两台泵都改键名
    Scenarios.changeParamKeys("pump1", {planetType = 8, gasType = 2, batchSize = 64})
    Scenarios.changeParamKeys("pump2", {planetType = 8, gasType = 2, batchSize = 64})
    gtapi.refresh()
    local snap2 = gtapi.snapshot()
    assertEq(snap2.pump.map.batch, "batchSize", "新键名映射")
    local hasBatchSize = false
    for _, k in ipairs(snap2.pump.keys) do if k == "batchSize" then hasBatchSize = true end end
    assertTrue(hasBatchSize, "发现新键 batchSize")
    assertTrue(findAlertSnap(alerts.snapshot(), "PARAM_KEYS_CHANGED") ~= nil, "键集变化告警")
    local okNew = gtapi.setForKind("pump", "batch", 48)
    assertTrue(okNew, "按新键写入")
    assertEq(mock.findRec("pump1").machine.params.batchSize, 48)

    -- 单台设备键集不一致：各自回退本地推断，互不影响
    Scenarios.changeParamKeys("pump1", {planetType = 8, gasType = 2, batchAmount = 0})
    gtapi.refresh()
    local rec1 = devices.kindList("pump")[1]
    local okMix = gtapi.setForKind("pump", "batch", 20)
    assertTrue(okMix, "混合键集仍可写")
    assertEq(mock.findRec("pump1").machine.params.batchAmount, 20)
    assertEq(mock.findRec("pump2").machine.params.batchSize, 20)
end

local function testTargets()
    local ctx = build()
    local s = snap(ctx)
    assertEq(#s.targets, 2, "ME 维护器 2 个槽位 → 2 个目标")
    local ft = findTarget(s, "F:liquidair")
    assertTrue(ft ~= nil, "发现液态空气目标")
    assertEq(ft.kind, "fluid"); assertEq(ft.source, "ME")
    assertEq(ft.goal, 5000); assertEq(ft.para, 8002)
    assertEq(ft.planet, 8); assertEq(ft.gas, 2)
    assertEq(ft.cur, 1200); assertNear(ft.ratio, 0.24)
    local it = findTarget(s, "I:minecraft:gold_ingot:0")
    assertTrue(it ~= nil, "发现金锭目标")
    assertEq(it.kind, "item"); assertEq(it.droneLevel, 1); assertEq(it.program, 0)
    assertEq(it.goal, 1000); assertEq(it.para, 1000); assertEq(it.cur, 300)

    -- ME 槽位修改：quantity/batch 变化
    Scenarios.meModifySlot("maint1", 1, {quantity = 20000, batch = cfg.encodePara(5, 4)})
    advance(ctx, 11)
    s = snap(ctx)
    ft = findTarget(s, "F:liquidair")
    assertEq(ft.goal, 20000, "ME quantity 更新")
    assertEq(ft.para, 5004, "ME batch 更新")
    assertEq(ft.planet, 5); assertEq(ft.gas, 4)

    -- ME 槽位删除 → 挂起
    Scenarios.meClearSlot("maint1", 2)
    advance(ctx, 11)
    s = snap(ctx)
    it = findTarget(s, "I:minecraft:gold_ingot:0")
    assertTrue(it.suspended, "槽位缺失 → 挂起")
    assertTrue(findAlert(s, "TARGET_SUSPENDED") ~= nil, "挂起告警")
    local ratioBefore = it.ratio
    assertEq(ratioBefore, nil, "挂起目标不参与调度")

    -- ME 槽位恢复 → 解除挂起
    Scenarios.meSetSlot("maint1", 2, {
        isEnable = true, isFluid = false,
        name = "minecraft:gold_ingot", damage = 0, label = "金锭",
        quantity = 1000, batch = cfg.encodePara(1, 0), isDone = false,
    })
    advance(ctx, 11)
    s = snap(ctx)
    it = findTarget(s, "I:minecraft:gold_ingot:0")
    assertEq(it.suspended, false, "恢复槽位后解除挂起")
    assertTrue(it.ratio ~= nil)

    -- ME 新增槽位 → 自动发现
    Scenarios.meSetSlot("maint1", 3, {
        isEnable = true, isFluid = true,
        fluid = {name = "helium", label = "氦", amount = 1000},
        label = "氦", quantity = 3000, batch = cfg.encodePara(5, 4), isDone = false,
    })
    advance(ctx, 11)
    s = snap(ctx)
    local he = findTarget(s, "F:helium")
    assertTrue(he ~= nil, "新 ME 槽位自动发现")
    assertEq(he.source, "ME"); assertEq(he.goal, 3000); assertEq(he.planet, 5); assertEq(he.gas, 4)
    -- 禁用的槽位忽略
    Scenarios.meSetSlot("maint1", 4, {
        isEnable = false, isFluid = true,
        fluid = {name = "oxygen", label = "氧"},
        label = "氧", quantity = 100, batch = cfg.encodePara(7, 4),
    })
    advance(ctx, 11)
    assertEq(findTarget(snap(ctx), "F:oxygen"), nil, "未启用槽位不生成目标")

    -- GUI 添加流体目标（来自流体映射表）
    local ok = ctx.b.command("target.add", {kind = "fluid", fluidKey = "hydrogen", label = "氢", goal = 1000})
    assertEq(ok, true, "target.add fluid")
    s = snap(ctx)
    local g = findTarget(s, "F:hydrogen")
    assertTrue(g ~= nil); assertEq(g.source, "GUI"); assertEq(g.planet, 8); assertEq(g.gas, 1)
    assertEq(g.para, 8001); assertEq(g.goal, 1000); assertEq(g.batch, 8001)
    -- 重复添加失败
    local dup, dupErr = ctx.b.command("target.add", {kind = "fluid", fluidKey = "hydrogen", goal = 1})
    assertEq(dup, false); assertTrue(tostring(dupErr):find("已存在", 1, true))
    local badFluid, badErr = ctx.b.command("target.add", {kind = "fluid", fluidKey = "nope", goal = 1})
    assertEq(badFluid, false)
    -- 未知流体
    assertEq(badFluid, false)

    -- GUI 编辑：goal / batch / enabled
    assertEq(ctx.b.command("target.set", {key = "F:hydrogen", goal = 2500}), true)
    assertEq(ctx.b.command("target.set", {key = "F:hydrogen", batch = cfg.encodePara(8, 3)}), true)
    s = snap(ctx)
    g = findTarget(s, "F:hydrogen")
    assertEq(g.goal, 2500); assertEq(g.planet, 8); assertEq(g.gas, 3); assertEq(g.para, 8003)
    local badBatch, bbErr = ctx.b.command("target.set", {key = "F:hydrogen", batch = 5})
    assertEq(badBatch, false, "非法 batch 编码")
    assertEq(ctx.b.command("target.set", {key = "F:hydrogen", enabled = false}), true)
    assertEq(findTarget(snap(ctx), "F:hydrogen").enabled, false)
    assertEq(findTarget(snap(ctx), "F:hydrogen").ratio, nil, "禁用目标不参与调度")

    -- ME 目标不可直接改 goal/batch（需先切来源），但可禁用
    local meSet, meErr = ctx.b.command("target.set", {key = "F:liquidair", goal = 1})
    assertEq(meSet, false); assertTrue(tostring(meErr):find("GUI", 1, true))
    assertEq(ctx.b.command("target.set", {key = "F:liquidair", enabled = true}), true)

    -- ME→GUI 切换：复制当前 ME 值
    assertEq(ctx.b.command("target.set", {key = "F:liquidair", source = "GUI"}), true)
    s = snap(ctx)
    ft = findTarget(s, "F:liquidair")
    assertEq(ft.source, "GUI")
    assertEq(ft.goal, 20000, "复制 ME quantity")
    assertEq(ft.planet, 5); assertEq(ft.gas, 4)
    assertEq(ft.para, 5004, "复制 ME batch")
    -- 切换后 ME 槽位缺失也不挂起
    Scenarios.meClearSlot("maint1", 1)
    advance(ctx, 11)
    ft = findTarget(snap(ctx), "F:liquidair")
    assertEq(ft.suspended, false, "GUI 来源不受 ME 槽位影响")
    -- GUI 来源可删
    assertEq(ctx.b.command("target.remove", {key = "F:liquidair"}), true)
    assertEq(findTarget(snap(ctx), "F:liquidair"), nil)
    -- ME 来源只停用不删
    local rm, rmErr = ctx.b.command("target.remove", {key = "F:helium"})
    assertEq(rm, false); assertTrue(tostring(rmErr):find("ME", 1, true))

    -- GUI 添加物品目标
    local okItem, itemErr = ctx.b.command("target.add", {
        kind = "item", itemName = "minecraft:diamond", label = "钻石",
        droneLevel = 2, program = 3, goal = 500,
    })
    assertTrue(okItem, "target.add item: " .. tostring(itemErr))
    local d = findTarget(snap(ctx), "I:minecraft:diamond:0")
    assertTrue(d ~= nil)
    assertEq(d.source, "GUI"); assertEq(d.droneLevel, 2); assertEq(d.program, 3)
    assertEq(d.para, 2003); assertEq(d.goal, 500)
    -- batch 编码方式编辑物品目标
    assertEq(ctx.b.command("target.set", {key = "I:minecraft:diamond:0", batch = cfg.encodePara(3, 5)}), true)
    d = findTarget(snap(ctx), "I:minecraft:diamond:0")
    assertEq(d.droneLevel, 3); assertEq(d.program, 5); assertEq(d.para, 3005)
end

local function testStock()
    local ctx = build()
    local s = snap(ctx)
    assertEq(findTarget(s, "F:liquidair").cur, 1200, "流体预取")
    assertEq(findTarget(s, "I:minecraft:gold_ingot:0").cur, 300, "物品查询")

    -- 修改网络库存：TTL 内走缓存，预取后更新
    mock.findRec("fluid1").fluids[1].size = 2500
    mock.findRec("me1").items[1].size = 800
    ctx.b.tick(mock.state.uptime + 10) -- 触发预取（STOCK_QUERY_INTERVAL=10）
    mock.setUptime(mock.state.uptime + 10)
    s = snap(ctx)
    assertEq(findTarget(s, "F:liquidair").cur, 2500, "流体预取刷新")
    -- 物品缓存 TTL 15s 内仍旧值，超过后更新
    mock.state.uptime = mock.state.uptime + 20
    ctx.b.tick(mock.state.uptime)
    s = snap(ctx)
    assertEq(findTarget(s, "I:minecraft:gold_ingot:0").cur, 800, "物品缓存过期刷新")

    -- 接口全部离线时仍返回旧值/0 且不崩
    mock.removeComponent("me1")
    mock.removeComponent("fluid1")
    ctx.b.onEvent("component_removed", "me1")
    ctx.b.onEvent("component_removed", "fluid1")
    mock.state.uptime = mock.state.uptime + 30
    ctx.b.tick(mock.state.uptime)
    s = snap(ctx)
    assertTrue(findTarget(s, "F:liquidair").cur >= 0, "接口断开仍返回数值")
    assertTrue(findAlert(s, "DEVICE_OFFLINE") ~= nil, "接口断开告警")
end

local function testPersistence()
    mock.install({})
    local env = makeEnv()
    local ctx = {now = 0}
    local alerts = require("alerts").new(env, ctx)
    local persistence = require("persistence").new(env, ctx, alerts)
    local files = mock.state.files
    local CFG = "/elevator_config.dat"
    local HST = "/elevator_history.dat"

    assertTrue(persistence.saveConfig({targets = {}, x = 1}))
    assertTrue(files[CFG] ~= nil, "配置已写")
    assertEq(files[CFG .. ".tmp"], nil, "原子写后无 .tmp 残留")
    -- 第二次保存生成 .bak
    assertTrue(persistence.saveConfig({targets = {}, x = 2}))
    assertTrue(files[CFG .. ".bak"] ~= nil, ".bak 双备份")
    assertTrue(files[CFG] ~= files[CFG .. ".bak"], "主/备内容不同")
    local d = persistence.loadConfig()
    assertEq(d.x, 2)

    -- 主文件损坏 → 回退 .bak 并修复主文件
    files[CFG] = "{{{ not valid ]["
    local d1 = persistence.loadConfig()
    assertTrue(d1 ~= nil, "损坏回退")
    assertEq(d1.x, 1, "回退到备份内容")
    assertTrue(findAlertSnap(alerts.snapshot(), "PERSIST_CORRUPT") ~= nil)
    assertTrue(findAlertSnap(alerts.snapshot(), "PERSIST_FALLBACK") ~= nil)
    assertEq(persistence.loadConfig().x, 1, "主文件已用备份修复")

    -- 版本号不支持 → 视为损坏
    local serialization = require("serialization")
    files[CFG] = serialization.serialize({version = 99, kind = "config", data = {targets = {}, x = 77}})
    local d2 = persistence.loadConfig()
    assertTrue(d2 ~= nil, "版本不支持回退备份")
    assertEq(d2.x, 1)

    -- 主/备均损坏 → 返回 nil + 重建告警
    files[CFG] = "bad main"
    files[CFG .. ".bak"] = "bad bak"
    assertEq(persistence.loadConfig(), nil, "双损坏返回 nil")
    assertTrue(findAlertSnap(alerts.snapshot(), "PERSIST_REBUILD") ~= nil)

    -- 保存后主文件恢复有效
    assertTrue(persistence.saveConfig({targets = {}, x = 5}))
    assertEq(persistence.loadConfig().x, 5)
    assertTrue(persistence.saveConfig({targets = {}, x = 6}))
    assertTrue(files[CFG .. ".bak"] ~= nil, ".bak 仍存在")
    -- 半截文件（序列化中途断电）也按损坏处理
    files[CFG] = '{"targets"'
    assertEq(persistence.loadConfig().x, 5, "半截文件回退备份")

    -- 历史读档并平移时间轴
    local histData = {
        samples = {{t = 10, values = {a = 1}}, {t = 30, values = {a = 2}}},
        hour = {{t = 20, values = {a = 1}}},
        day = {},
        dim = "hour",
        lastSampleTime = 30,
    }
    ctx.now = 100
    assertTrue(persistence.saveHistory(histData))
    ctx.now = 200
    assertTrue(persistence.saveHistory(histData), "二次保存生成历史 .bak")
    assertTrue(files[HST .. ".bak"] ~= nil, "历史有备份")
    ctx.now = 1000
    local h = persistence.loadHistory()
    assertTrue(h ~= nil, "历史读档")
    assertEq(h.samples[#h.samples].t, 1000, "最新点对齐到当前 uptime")
    assertEq(h.samples[1].t, 980, "整条序列平移")
    assertEq(h.lastSampleTime, 1000)
    assertEq(h.dim, "hour")

    -- 历史损坏回退 + 双损坏
    files[HST] = "garbage"
    local h2 = persistence.loadHistory()
    assertTrue(h2 ~= nil, "历史损坏回退备份")
    assertEq(h2.samples[#h2.samples].t, 1000)
    files[HST] = "garbage"
    files[HST .. ".bak"] = "garbage2"
    assertEq(persistence.loadHistory(), nil)

    -- 无 serialization/文件系统时安全降级
    local p2 = require("persistence").new({}, ctx, alerts)
    local okP2, errP2 = p2.saveConfig({targets = {}})
    assertEq(okP2, false)
    assertTrue(type(errP2) == "string")
    assertEq(p2.loadConfig(), nil)
end

local function testReport()
    local ctx = build()
    local s = snap(ctx)
    assertEq(s.charts.detail.key, nil)
    assertEq(#s.charts.detail.points, 0)
    -- 初始采样 1 个点
    assertEq(#s.charts.overview, 2)
    -- 修改库存并采样
    mock.findRec("fluid1").fluids[1].size = 3000
    mock.findRec("me1").items[1].size = 600
    advance(ctx, 130) -- SAMPLE_INTERVAL=120
    s = snap(ctx)
    local ov = {}
    for _, o in ipairs(s.charts.overview) do ov[o.key] = o end
    assertEq(ov["F:liquidair"].cur, 3000)
    assertNear(ov["F:liquidair"].delta1h, 3000 - 1200, "delta1h 流体")
    assertNear(ov["I:minecraft:gold_ingot:0"].delta1h, 600 - 300, "delta1h 物品")

    -- 选中趋势
    assertEq(ctx.b.command("chart.select", {key = "F:liquidair"}), true)
    s = snap(ctx)
    assertEq(s.charts.detail.key, "F:liquidair")
    assertTrue(#s.charts.detail.points >= 2, "趋势点")
    assertEq(ctx.b.command("chart.select", {key = "nope"}), false)
    assertEq(ctx.b.command("chart.select", {key = nil}), true)
    assertEq(snap(ctx).charts.detail.key, nil)

    -- 小时/天聚合
    advance(ctx, 500) -- 累计 > 600s
    s = snap(ctx)
    local series = {}
    for _, ser in ipairs(s.charts.report.hour) do series[ser.key] = ser end
    assertTrue(series["F:liquidair"] ~= nil, "小时报表含目标序列")
    assertTrue(#series["F:liquidair"].points >= 1, "小时报表点")

    assertEq(ctx.b.command("chart.dim", {dim = "day"}), true)
    assertEq(snap(ctx).charts.report.dim, "day")
    assertEq(ctx.b.command("chart.dim", {dim = "week"}), false)
    assertEq(snap(ctx).charts.report.dim, "day")

    -- 天聚合（需要 21600s，快速推进）
    advance(ctx, 22000, 60)
    s = snap(ctx)
    local daySeries = {}
    for _, ser in ipairs(s.charts.report.day) do daySeries[ser.key] = ser end
    assertTrue(daySeries["F:liquidair"] ~= nil, "天报表含目标序列")
    assertTrue(#daySeries["F:liquidair"].points >= 1, "天报表点")
    -- 日志上限
    assertTrue(#s.logs <= 30)
end

local function testScheduler()
    local ctx = build()
    -- 启动前：无自动切换
    advance(ctx, 15)
    local s = snap(ctx)
    assertEq(s.sides.fluid.active, nil, "未启动不切换")
    assertEq(mock.findRec("pump1").machine.workAllowed, true, "未启动不动机器")

    -- 启动（CHECK_INTERVAL=10s：每阶段需一个步进，35s 内两侧完成首次切换）
    assertEq(ctx.b.command("start"), true)
    assertEq(snap(ctx).running, true)
    advance(ctx, 35)
    s = snap(ctx)
    assertTrue(s.sides.fluid.active ~= nil, "流体侧已激活")
    assertEq(s.sides.fluid.active.key, "F:liquidair")
    assertEq(s.sides.fluid.active.planet, 8); assertEq(s.sides.fluid.active.gas, 2)
    assertEq(s.sides.fluid.active.para, 8002)
    assertEq(s.sides.fluid.switching, nil)
    assertEq(mock.findRec("pump1").machine.params.planetType, 8)
    assertEq(mock.findRec("pump1").machine.params.gasType, 2)
    assertEq(mock.findRec("pump2").machine.params.planetType, 8)
    assertEq(mock.findRec("pump1").machine.workAllowed, true)
    assertEq(mock.findRec("pump2").machine.workAllowed, true)

    assertTrue(s.sides.item.active ~= nil, "物品侧已激活")
    assertEq(s.sides.item.active.key, "I:minecraft:gold_ingot:0")
    assertEq(s.sides.item.active.droneLevel, 1)
    assertEq(s.sides.item.active.program, 0)
    assertEq(mock.findRec("miner1").machine.params.program, 0)
    assertEq(mock.findRec("miner1").machine.workAllowed, true)
    -- 无人机已从末影箱转入输入总线（T1）
    local bus = Scenarios.getBusStacks()
    assertEq(#bus, 1, "总线中有 1 个无人机")
    assertEq(bus[1].name, cfg.CONST.DRONE_ITEM)
    assertEq(bus[1].damage, 0, "T1 无人机")
    -- 末影箱 T1 减少 1、T2 不变
    local function chestCount(level)
        local n = 0
        for _, st in ipairs(Scenarios.getChestStacks()) do
            if (st.damage or 0) == level - 1 then n = n + (st.size or 0) end
        end
        return n
    end
    assertEq(chestCount(1), 2)
    assertEq(chestCount(2), 2)
    -- droneStock
    assertEq(s.sides.item.droneStock[1], 2)
    assertEq(s.sides.item.droneStock[2], 2)
    -- 机器状态（状态刷新间隔 5s）
    assertEq(s.sides.fluid.machineActive, true)
    assertEq(s.sides.fluid.workAllowed, true)
    assertEq(s.sides.item.machineActive, true)
    assertEq(s.sides.item.workAllowed, true)

    -- 同目标参数变化（ME 改 batch）→ 自动重切
    Scenarios.meModifySlot("maint1", 1, {batch = cfg.encodePara(5, 4)})
    advance(ctx, 45)
    s = snap(ctx)
    assertEq(mock.findRec("pump1").machine.params.planetType, 5)
    assertEq(mock.findRec("pump1").machine.params.gasType, 4)
    assertEq(s.sides.fluid.active.para, 5004)
end

local function testDebounce()
    local ctx = build()
    -- 调整库存：液态空气 4500/5000=0.9，氦 4000/5000=0.8
    local fluids = mock.findRec("fluid1").fluids
    fluids[1].size = 4500
    fluids[#fluids + 1] = {name = "helium", label = "氦", size = 4000}
    advance(ctx, 11) -- 预取刷新
    assertEq(ctx.b.command("start"), true)
    advance(ctx, 35)
    local s = snap(ctx)
    assertEq(s.sides.fluid.active.key, "F:liquidair", "液态空气已激活")
    assertEq(mock.findRec("pump1").machine.params.planetType, 8)

    -- 添加氦目标 ratio 0.8；当前 0.9 未达标，0.8 不 < 0.9*0.8=0.72 → 防抖不切换
    assertEq(ctx.b.command("target.add", {kind = "fluid", fluidKey = "helium", goal = 5000}), true)
    advance(ctx, 15)
    s = snap(ctx)
    assertEq(s.sides.fluid.active.key, "F:liquidair", "防抖：不切换")
    assertEq(s.sides.fluid.switching, nil, "防抖：未开始切换")
    local he = findTarget(s, "F:helium")
    assertNear(he.ratio, 0.8)

    -- 氦降到 3500/5000=0.7 < 0.72 → 允许切换
    for _, f in ipairs(fluids) do if f.name == "helium" then f.size = 3500 end end
    advance(ctx, 30)
    s = snap(ctx)
    assertEq(s.sides.fluid.active.key, "F:helium", "缺口更大时切换")
    assertEq(mock.findRec("pump1").machine.params.planetType, 5)
    assertEq(mock.findRec("pump1").machine.params.gasType, 4)
    assertEq(mock.findRec("pump2").machine.params.planetType, 5)

    -- 当前目标达标（ratio>=1）→ 无条件切换到缺口目标
    for _, f in ipairs(fluids) do
        if f.name == "helium" then f.size = 6000 end
        if f.name == "liquidair" then f.size = 1000 end
    end
    advance(ctx, 30)
    s = snap(ctx)
    assertEq(s.sides.fluid.active.key, "F:liquidair", "当前达标则切换")
    assertEq(mock.findRec("pump1").machine.params.gasType, 2)
end

local function testTimeout()
    local ctx = build()
    assertEq(ctx.b.command("start"), true)
    advance(ctx, 35)
    assertEq(snap(ctx).sides.fluid.active.key, "F:liquidair")
    -- 泵设置 stuck：setWorkAllowed(false) 后仍保持运行（模拟停机卡住）
    Scenarios.setMachineBehavior("pump1", {stuck = true})
    Scenarios.setMachineBehavior("pump2", {stuck = true})
    -- 添加 ratio=0 的氦目标触发切换
    assertEq(ctx.b.command("target.add", {kind = "fluid", fluidKey = "helium", goal = 5000}), true)
    advance(ctx, 12) -- 开始切换（stopping），进入等待
    local s = snap(ctx)
    assertTrue(s.sides.fluid.switching ~= nil, "进入 stopping 状态")
    assertEq(s.sides.fluid.switching.phase, "stopping")
    assertEq(s.sides.fluid.switching.label, "氦")
    -- 参数尚未写入
    assertEq(mock.findRec("pump1").machine.params.planetType, 8)
    -- 等待超时（STOP_TIMEOUT=30）
    advance(ctx, 40)
    s = snap(ctx)
    local al = findAlert(s, "SWITCH_TIMEOUT")
    assertTrue(al ~= nil, "超时告警")
    assertEq(s.sides.fluid.active.key, "F:liquidair", "超时后保持原生产目标")
    assertEq(mock.findRec("pump1").machine.params.planetType, 8, "超时未改参数")
    assertEq(mock.findRec("pump1").machine.params.gasType, 2)
end

local function testDroneShortage()
    local ctx = build()
    -- 移除 T2 无人机，添加需要 T2 的低库存物品目标
    Scenarios.droneShortage(2)
    assertEq(ctx.b.command("target.add", {
        kind = "item", itemName = "minecraft:diamond", label = "钻石",
        droneLevel = 2, program = 0, goal = 10000,
    }), true)
    assertEq(ctx.b.command("start"), true)
    advance(ctx, 12)
    local s = snap(ctx)
    local al = findAlert(s, "DRONE_SHORTAGE")
    -- （步进点：t=1 开始切换，t=11 进入 drone 阶段发现缺货并放弃）
    assertTrue(al ~= nil, "无人机缺货告警")
    assertTrue(al.msg:find("缺", 1, true) or al.msg:find("T2", 1, true), "告警原因明确")
    -- 放弃切换：不激活错误目标，不乱填无人机
    assertEq(s.sides.item.active, nil, "缺货不激活")
    assertEq(s.sides.item.switching, nil, "放弃切换")
    assertEq(#Scenarios.getBusStacks(), 0, "总线未被填入错误无人机")
    local function chestCount(level)
        local n = 0
        for _, st in ipairs(Scenarios.getChestStacks()) do
            if (st.damage or 0) == level - 1 then n = n + (st.size or 0) end
        end
        return n
    end
    assertEq(chestCount(1), 3, "T1 无人机未被误用")
    -- 矿机未被允许工作（无 active 或暂停）
    assertEq(mock.findRec("miner1").machine.params.program, 0, "矿机程序未乱写")

    -- 补货后自动完成切换（t=21 开始切换、t=31 换无人机、t=41 完成）
    Scenarios.setDrones({{level = 1, count = 3}, {level = 2, count = 2}})
    advance(ctx, 30)
    s = snap(ctx)
    assertTrue(s.sides.item.active ~= nil, "补货后激活")
    assertEq(s.sides.item.active.key, "I:minecraft:diamond:0")
    assertEq(s.sides.item.active.droneLevel, 2)
    assertEq(s.sides.item.active.program, 0)
    local bus = Scenarios.getBusStacks()
    assertEq(#bus, 1)
    assertEq(bus[1].damage, 1, "装入 T2 无人机")
    assertEq(chestCount(2), 1, "末影箱 T2 减少 1")
    assertEq(chestCount(1), 3, "T1 不受影响")
end

local function testStopAndEmergency()
    local ctx = build()
    assertEq(ctx.b.command("start"), true)
    advance(ctx, 35)
    assertEq(mock.findRec("pump1").machine.workAllowed, true)
    -- 停止
    assertEq(ctx.b.command("stop"), true)
    local s = snap(ctx)
    assertEq(s.running, false)
    assertEq(s.sides.fluid.active, nil)
    assertEq(s.sides.item.active, nil)
    assertEq(mock.findRec("pump1").machine.workAllowed, false)
    assertEq(mock.findRec("miner1").machine.workAllowed, false)
    -- 再启动 + 紧急停机
    assertEq(ctx.b.command("start"), true)
    advance(ctx, 35)
    assertEq(snap(ctx).running, true)
    assertTrue(snap(ctx).sides.fluid.active ~= nil, "再次启动后激活")
    assertEq(ctx.b.command("emergency_stop"), true)
    s = snap(ctx)
    assertEq(s.running, false)
    assertEq(s.sides.fluid.active, nil)
    assertEq(s.sides.fluid.switching, nil)
    assertEq(s.sides.item.active, nil)
    assertEq(s.sides.item.switching, nil)
    for _, addr in ipairs({"pump1", "pump2", "miner1", "miner2"}) do
        assertEq(mock.findRec(addr).machine.workAllowed, false, addr .. " 已停机")
    end
    local al = findAlert(s, "EMERGENCY")
    assertTrue(al ~= nil and al.sev == "critical", "紧急停机 critical 告警")
    assertEq(s.alerts.banner.sev, "critical", "banner 显示紧急停机")
    -- 停机后不再调度
    advance(ctx, 20)
    assertEq(snap(ctx).sides.fluid.active, nil, "停机后不复启")
    assertEq(mock.findRec("pump1").machine.workAllowed, false)
end

local function testConfigAndCommands()
    local ctx = build()
    -- config.set 校验
    assertEq(ctx.b.command("config.set", {name = "CHECK_INTERVAL", value = 5}), true)
    assertEq(cfg.CONFIG.CHECK_INTERVAL, 5)
    assertEq(ctx.b.command("config.set", {name = "CHECK_INTERVAL", value = 0}), false)
    assertEq(cfg.CONFIG.CHECK_INTERVAL, 5, "非法值不生效")
    assertEq(ctx.b.command("config.set", {name = "SWITCH_MARGIN", value = 0.5}), true)
    assertEq(ctx.b.command("config.set", {name = "SWITCH_MARGIN", value = 2}), false)
    assertEq(ctx.b.command("config.set", {name = "STOP_TIMEOUT", value = 15}), true)
    assertEq(ctx.b.command("config.set", {name = "SAMPLE_INTERVAL", value = 60}), true)
    assertEq(ctx.b.command("config.set", {name = "NOPE", value = 1}), false)
    assertEq(ctx.b.command("config.set", {name = "CHECK_INTERVAL", value = "abc"}), false)
    -- PUMP_BATCH 立即写入
    local before = mock.findRec("pump1").machine.writeCount
    assertEq(ctx.b.command("config.set", {name = "PUMP_BATCH", value = 32}), true)
    assertEq(mock.findRec("pump1").machine.params.batch, 32)
    assertTrue(mock.findRec("pump1").machine.writeCount > before)
    -- PLASMA_LEVEL 立即写入超频
    assertEq(ctx.b.command("config.set", {name = "PLASMA_LEVEL", value = 3}), true)
    assertNear(mock.findRec("miner1").machine.params.overclock, 2.12 - 0.194 * 3)
    assertEq(ctx.b.command("config.set", {name = "PLASMA_LEVEL", value = 99}), false)
    -- PUMP_BATCH 关闭（nil）合法
    assertEq(ctx.b.command("config.set", {name = "PUMP_BATCH", value = false}), true)
    assertEq(cfg.CONFIG.PUMP_BATCH, nil)

    -- param.map
    assertEq(ctx.b.command("param.map", {kind = "pump", semantic = "batch", key = "planetType"}), true)
    assertEq(snap(ctx).paramKeys.pump.map.batch, "planetType")
    assertEq(ctx.b.command("param.map", {kind = "pump", semantic = "batch", key = "missing"}), false)
    assertEq(ctx.b.command("param.map", {kind = "bad", semantic = "batch", key = "batch"}), false)
    -- 恢复原映射，避免影响后续
    assertEq(ctx.b.command("param.map", {kind = "pump", semantic = "batch", key = "batch"}), true)

    -- rescan
    assertEq(ctx.b.command("rescan"), true)

    -- wizard
    assertEq(snap(ctx).wizard.hardwareOK, true)
    assertEq(snap(ctx).wizard.needed, true)
    assertEq(ctx.b.command("wizard.done"), true)
    assertEq(snap(ctx).wizard.needed, false)

    -- 告警确认命令
    local bad = ctx.b.command("target.set", {key = "nonexistent", goal = 1})
    assertEq(bad, false)
    local s = snap(ctx)
    local a = findAlert(s, "CMD_FAIL")
    assertTrue(a ~= nil, "失败命令 raise 告警")
    assertEq(ctx.b.command("alert.ack", {id = a.id}), true)
    assertEq(ctx.b.command("alert.ack", {id = tostring(a.id)}), true, "字符串 id 兼容")
    assertEq(ctx.b.command("alert.ack", {id = 987654}), false)
    assertEq(ctx.b.command("alert.ackAll"), true)
    assertEq(snap(ctx).alerts.banner, nil, "ackAll 后无 banner")

    -- 非法输入永不 throw
    assertEq(ctx.b.command("no_such_command"), false)
    assertEq(ctx.b.command(nil), false)
    assertEq(ctx.b.command("start", "bad-args"), false)
    assertEq(ctx.b.command("target.add", {kind = "fluid"}), false)
    assertEq(ctx.b.command("target.add", {kind = "item", itemName = ""}), false)
    assertEq(ctx.b.command("target.add", {kind = "x"}), false)
    assertEq(ctx.b.command("target.set", {key = "F:liquidair"}), false, "无字段可改")
    assertEq(ctx.b.command("target.remove", {}), false)
    assertEq(ctx.b.command("chart.dim", {dim = 123}), false)
    assertEq(ctx.b.command("config.set", {}), false)
    assertEq(ctx.b.command("param.map", {}), false)
end

local function testScenariosRegression()
    -- 场景：设备断开/恢复 + 错误可见 + 屏幕断开/恢复 + 能量不足 + 关键参数键变化
    local ctx = build()
    local s = snap(ctx)
    assertEq(s.devices.summary.pumps, 2)
    assertEq(findDevice(s, "pump1").state, "online")

    -- 1) 设备调用失败（运行中断连故障）→ 健康降级 + 告警 + 主循环不崩
    mock.faultComponent("pump1", "component not connected: pump1")
    local okCfg, errCfg = ctx.b.command("config.set", {name = "PUMP_BATCH", value = 40})
    -- pump1 失败（disconnected），pump2 成功 → setForKind 返回 false 并告警
    assertEq(okCfg, false, "部分设备失败需上报")
    assertTrue(tostring(errCfg):find("raw", 1, true) or tostring(errCfg):find("disconnected", 1, true)
        or tostring(errCfg):find("readback", 1, true) or tostring(errCfg):find("connected", 1, true)
        or tostring(errCfg):find("failed", 1, true), "错误信息: " .. tostring(errCfg))
    assertEq(mock.findRec("pump2").machine.params.batch, 40, "健康设备已写入")
    s = snap(ctx)
    local d1 = findDevice(s, "pump1")
    assertEq(d1.state, "offline", "故障设备离线")
    assertTrue(d1.lastError ~= nil and d1.lastError.code == "disconnected", "lastError 分类")
    assertTrue(findAlert(s, "DEVICE_DISCONNECTED") ~= nil, "设备错误告警")
    assertTrue(findAlert(s, "CMD_FAIL") ~= nil, "命令失败告警")
    -- 退避期内不重复调用组件
    local calls = mock.findRec("pump1").callCount
    ctx.b.command("config.set", {name = "PUMP_BATCH", value = 41})
    assertEq(mock.findRec("pump1").callCount, calls, "退避期跳过")
    -- 恢复
    mock.clearFault("pump1")
    advance(ctx, 70) -- 越过退避 2^n 上限 60s
    s = snap(ctx)
    assertEq(findDevice(s, "pump1").state, "online", "故障清除后退避到期恢复")
    assertEq(findDevice(s, "pump1").lastError, nil)

    -- 2) 设备热插拔断开 / 恢复（component_removed / component_added）
    assertEq(ctx.b.command("stop"), true)
    mock.removeComponent("pump2")
    ctx.b.onEvent("component_removed", "pump2")
    s = snap(ctx)
    assertEq(findDevice(s, "pump2").state, "offline", "断开后离线")
    assertTrue(findAlert(s, "DEVICE_OFFLINE") ~= nil)
    -- 运行中缺一台泵仍可调度（另一台写入成功）
    assertEq(ctx.b.command("config.set", {name = "PUMP_BATCH", value = 30}), true)
    assertEq(mock.findRec("pump1").machine.params.batch, 30)
    advance(ctx, 11)
    assertEq(ctx.b.snapshot().devices.summary.pumps, 2, "离线设备仍在统计中")
    mock.restoreComponent("pump2")
    ctx.b.onEvent("component_added", "pump2", "gt_machine")
    s = snap(ctx)
    assertEq(findDevice(s, "pump2").state, "online", "恢复在线")
    assertTrue(findAlert(s, "DEVICE_RECOVERED") ~= nil, "恢复告警(info)")
    assertEq(mock.findRec("pump2").machine.params.batch, 41, "恢复后设备内原参数仍在")

    -- 3) 参数键变化（通过后端周期刷新发现）
    Scenarios.changeParamKeys("pump1", {planetType = 8, gasType = 2, batchSize = 30})
    Scenarios.changeParamKeys("pump2", {planetType = 8, gasType = 2, batchSize = 30})
    advance(ctx, 35) -- PARAM_REFRESH_INTERVAL = 30
    s = snap(ctx)
    assertEq(s.paramKeys.pump.map.batch, "batchSize", "键变化后重新映射")
    assertTrue(findAlert(s, "PARAM_KEYS_CHANGED") ~= nil, "键变化告警")
    assertEq(ctx.b.command("config.set", {name = "PUMP_BATCH", value = 12}), true)
    assertEq(mock.findRec("pump1").machine.params.batchSize, 12)

    -- 4) 屏幕断开 / 恢复（无头运行 + 重绑）
    local gpu = require("component").gpu
    assertEq(gpu.getScreen(), "screen0")
    Scenarios.screenDisconnect(false)
    ctx.b.onEvent("component_removed", "screen0")
    s = snap(ctx)
    assertEq(findDevice(s, "screen0").state, "offline", "屏幕离线")
    local scr, scrErr = gpu.getScreen()
    assertEq(scr, nil); assertEq(scrErr, "no screen", "gpu 报告无屏幕")
    local buf = gpu.allocateBuffer(160, 50)
    assertTrue(buf ~= nil, "离线仍可分配显存页")
    gpu.setActiveBuffer(buf)
    assertEq(gpu.set(1, 1, "headless"), true, "离屏绘制不消耗屏幕")
    local blitOk, blitErr = gpu.bitblt(0, 1, 1, 8, 1, buf, 1, 1)
    assertEq(blitOk, nil); assertEq(blitErr, "no screen", "无屏幕 bitblt 失败")
    -- 后端继续工作
    advance(ctx, 11)
    assertEq(ctx.b.command("rescan"), true)
    -- 屏幕接回
    Scenarios.screenReconnect(false)
    ctx.b.onEvent("component_added", "screen0", "screen")
    s = snap(ctx)
    assertEq(findDevice(s, "screen0").state, "online", "屏幕恢复在线")
    assertEq(gpu.getScreen(), "screen0", "gpu 重新绑定")
    gpu.setActiveBuffer(0)
    assertEq(gpu.bitblt(0, 1, 1, 8, 1, buf, 1, 1), true, "恢复后可上屏")
    local lines = mock.gpuText(0)
    assertTrue(lines[1]:sub(1, 8) == "headless", "上屏内容正确")

    -- 5) 能量不足（GPU 写屏失败但不崩、恢复后正常）
    local g0 = mock.gpuState()
    local blitsBefore = #g0.blits
    Scenarios.energyLow(0)
    local okE, errE = gpu.bitblt(0, 1, 1, 8, 1, buf, 1, 1)
    assertEq(okE, nil); assertEq(errE, "not enough energy", "能量不足报错")
    assertEq(#g0.blits, blitsBefore + 1, "失败上屏有记录")
    assertEq(g0.blits[#g0.blits].ok, false)
    advance(ctx, 3)
    assertTrue(snap(ctx).time >= 0, "能量不足主循环仍运转")
    Scenarios.energyNormal()
    assertEq(gpu.bitblt(0, 1, 1, 8, 1, buf, 1, 1), true, "能量恢复后可上屏")
    -- 显存预算模拟：超大块超出预算
    g0.budgetUsed = g0.budget
    g0.budgetWindowStart = mock.state.uptime
    local okB, errB = gpu.bitblt(0, 1, 1, 100, 50, buf, 1, 1)
    assertEq(okB, nil); assertTrue(tostring(errB):find("budget", 1, true), "预算用尽提示: " .. tostring(errB))
    assertTrue(g0.budgetExceeded >= 1)
    g0.budgetUsed = 0

    -- 6) 存档损坏回退（重启）
    assertEq(ctx.b.command("target.add", {kind = "fluid", fluidKey = "oxygen", goal = 777}), true)
    ctx.b.shutdown()
    local files = mock.state.files
    assertTrue(files["/elevator_config.dat"] ~= nil)
    assertTrue(files["/elevator_history.dat"] ~= nil)
    assertTrue(files["/elevator_config.dat.tmp"] == nil, "无临时文件残留")
    assertTrue(files["/elevator_history.dat.tmp"] == nil)
    assertTrue(files["/elevator_config.dat.bak"] ~= nil, "配置有 .bak")

    -- 6a) 主存档损坏 → 回退备份
    Scenarios.corruptSave("/elevator_config.dat")
    mock.setUptime(mock.state.uptime + 100)
    local ctx2 = bootExisting()
    s = snap(ctx2)
    assertTrue(findAlert(s, "PERSIST_CORRUPT") ~= nil, "损坏告警")
    assertTrue(findAlert(s, "PERSIST_FALLBACK") ~= nil, "回退备份告警")
    assertTrue(findTarget(s, "F:oxygen") ~= nil, "备份中的 GUI 目标恢复")
    assertEq(findTarget(s, "F:oxygen").goal, 777)
    assertTrue(findTarget(s, "F:liquidair") ~= nil, "ME 目标仍在")
    -- 历史恢复（时间轴对齐到当前）
    assertTrue(findAlert(s, "PERSIST_SAVE_FAIL") == nil, "未出现保存失败")

    -- 6b) 主备均损坏 → 重建并告警
    ctx2.b.shutdown()
    Scenarios.corruptSave("/elevator_config.dat")
    Scenarios.corruptBackup("/elevator_config.dat")
    Scenarios.corruptSave("/elevator_history.dat")
    Scenarios.corruptBackup("/elevator_history.dat")
    mock.setUptime(mock.state.uptime + 100)
    local ctx3 = bootExisting()
    s = snap(ctx3)
    assertTrue(findAlert(s, "PERSIST_REBUILD") ~= nil, "重建告警")
    assertTrue(findTarget(s, "F:liquidair") ~= nil, "ME 目标重新发现")
    assertTrue(findTarget(s, "I:minecraft:gold_ingot:0") ~= nil, "ME 物品目标重新发现")
    assertEq(findTarget(s, "F:oxygen"), nil, "GUI 目标随重建丢失（符合预期）")
    -- 新存档已重建为有效文件
    local serialization = require("serialization")
    local envObj = serialization.unserialize(files["/elevator_config.dat"])
    assertTrue(type(envObj) == "table" and type(envObj.data) == "table", "重建后的配置有效")
end

local function testSnapshotAndPurity()
    local ctx = build()
    local s = snap(ctx)
    checkSchema(s)
    -- 检查含真实数据的字段值
    assertEq(findDevice(s, "pump1").params.planetType, 8)
    assertEq(findDevice(s, "pump1").kind, "pump")
    assertEq(findDevice(s, "me1").kind, "me")
    assertEq(findDevice(s, "fluid1").kind, "fluid_if")
    assertEq(findDevice(s, "trans1").kind, "transposer")
    assertEq(findDevice(s, "maint1").kind, "maintainer")
    assertEq(findDevice(s, "screen0").kind, "screen")
    assertEq(s.paramKeys.pump.map.planet, "planetType")
    assertEq(s.stats.tickErrors, 0)
    -- 启动后运行一组命令后再校验
    ctx.b.command("start")
    advance(ctx, 5)
    checkSchema(snap(ctx))
    ctx.b.command("chart.select", {key = "F:liquidair"})
    ctx.b.command("chart.dim", {dim = "day"})
    checkSchema(snap(ctx))
    -- 无设备硬件时（降级世界）快照仍完整
    mock.install({})
    local env = makeEnv()
    local b = require("backend").new(env)
    assertEq(b.boot(), true)
    local s2 = b.snapshot()
    checkSchema(s2)
    assertEq(s2.devices.summary.pumps, 0)
    assertEq(s2.wizard.hardwareOK, false)
    assertTrue(s2.wizard.msg:find("缺少", 1, true), "硬件缺失提示")
    assertTrue(findAlert(s2, "HARDWARE_INCOMPLETE") ~= nil, "硬件缺失告警")
    assertEq(b.command("start"), true)
    for i = 1, 5 do
        mock.setUptime(i * 10)
        b.tick(i * 10)
    end
    checkSchema(b.snapshot())
    assertEq(b.command("stop"), true)
end

local function testGpuMock()
    mock.install({})
    local gpu = require("component").gpu
    local g = mock.gpuState()
    assertEq(gpu.getScreen(), "screen0")
    local w, h = gpu.getResolution()
    assertEq(w, 160); assertEq(h, 50)
    assertEq(gpu.getDepth(), 4, "屏幕 4 位色深")
    local mw, mh = gpu.maxResolution()
    assertEq(mw, 160); assertEq(mh, 50)
    assertEq(gpu.maxDepth(), 4, "屏幕目标 maxDepth = min(显卡 8, 屏幕 4)")
    -- 超出屏幕物理上限的分辨率/色深被拒绝
    local okRes, errRes = gpu.setResolution(161, 50)
    assertEq(okRes, nil); assertEq(errRes, "unsupported resolution")
    local okDp, errDp = gpu.setDepth(8)
    assertEq(okDp, nil); assertEq(errDp, "unsupported depth")
    assertEq(gpu.getDepth(), 4)
    -- 调色板
    assertEq(gpu.setPaletteColor(1, 0xFF0000), 0x1D2B53)
    assertEq(gpu.getPaletteColor(1), 0xFF0000)
    -- 分配离屏页并切换（双缓冲）
    local buf = gpu.allocateBuffer(160, 50)
    assertEq(buf, 1)
    assertEq(gpu.getActiveBuffer(), 0)
    assertEq(gpu.setActiveBuffer(buf), 0)
    assertEq(gpu.getActiveBuffer(), buf)
    local bw, bh = gpu.getBufferSize(buf)
    assertEq(bw, 160); assertEq(bh, 50)
    local e0 = g.energySpent
    gpu.setBackground(2, true)
    gpu.setForeground(3, true)
    assertEq(gpu.set(1, 1, "HELLO"), true)
    assertEq(gpu.fill(1, 3, 4, 2, "#"), true)
    local cells = mock.gpuCells(buf)
    assertEq(cells[1][1].c, "H"); assertEq(cells[1][5].c, "O")
    assertEq(cells[1][1].fgPal, 3); assertEq(cells[1][1].bgPal, 2)
    assertEq(cells[3][4].c, "#"); assertEq(cells[4][1].c, "#")
    assertEq(g.energySpent, e0, "离屏绘制零能量")
    assertEq(#g.blits, 0, "离屏绘制不上屏")
    -- 脏矩形 bitblt：仅该矩形上屏
    assertEq(gpu.setActiveBuffer(0), buf)
    assertEq(gpu.bitblt(0, 10, 5, 5, 1, buf, 1, 1), true)
    assertEq(#g.blits, 1)
    local bl = g.blits[1]
    assertEq(bl.col, 10); assertEq(bl.row, 5); assertEq(bl.w, 5); assertEq(bl.h, 1)
    assertEq(bl.src, buf); assertEq(bl.ok, true)
    local scr = mock.gpuCells(0)
    assertEq(scr[5][10].c, "H"); assertEq(scr[5][14].c, "O")
    assertEq(scr[5][9].c, " ", "脏矩形外不变")
    assertEq(scr[5][15].c, " ", "脏矩形外不变")
    assertEq(scr[1][1].c, " ", "未上屏区域保持空白")
    assertTrue(g.energySpent > e0, "上屏消耗能量")
    -- 整屏上屏按面积计费
    local before = g.energySpent
    assertEq(gpu.bitblt(0, 1, 1, 160, 50, buf, 1, 1), true)
    assertNear(g.energySpent - before, 160 * 50 * g.energyPerCell, "能量按面积")
    local lines = mock.gpuText(0)
    assertEq(lines[3]:sub(1, 4), "####")
    assertEq(lines[4]:sub(1, 4), "####")
    -- 显存管理
    assertEq(gpu.freeMemory(), 24000 - 160 * 50)
    assertEq(gpu.freeBuffer(buf), true)
    assertEq(gpu.getActiveBuffer(), 0)
    assertEq(gpu.freeMemory(), 24000)
    assertEq(#gpu.buffers(), 0)
    local b1 = gpu.allocateBuffer(160, 50); assertEq(b1, 1)
    local b2 = gpu.allocateBuffer(160, 50); assertEq(b2, 2)
    local b3 = gpu.allocateBuffer(160, 50); assertEq(b3, 3)
    local b4, err4 = gpu.allocateBuffer(160, 50)
    assertEq(b4, nil); assertEq(err4, "not enough video memory")
    assertEq(gpu.freeAllBuffers(), 3)
    -- 1 位屏自动降级：调色板不可用
    mock.removeComponent("screen0")
    mock.addScreen("screen1", 160, 50, 1)
    assertEq(gpu.bind("screen1"), true)
    assertEq(gpu.getDepth(), 1)
    local okFg, errFg = gpu.setForeground(1, true)
    assertEq(okFg, nil); assertEq(errFg, "color palette not supported")
    local okPal, errPal = gpu.setPaletteColor(1, 0xFFFFFF)
    assertEq(okPal, nil); assertEq(errPal, "palette not available")
    -- 设备操作参数错误（非字符串单字符）
    local okFill, errFill = gpu.fill(1, 1, 2, 2, "ab")
    assertEq(okFill, nil); assertEq(errFill, "invalid fill value")
end

-- ===== main 循环冒烟 =====

local StubFrontend = {last = nil}

local function makeStubFrontendClass()
    local class = {}
    class.new = function(gpu, backend, env)
        local f = {
            gpu = gpu, backend = backend, env = env,
            inits = 0, renders = 0, touches = 0, keys = 0, shutdowns = 0,
            failRenderCount = 0, failTouchCount = 0, lastSnap = nil, lastTouch = nil, lastKey = nil,
        }
        function f.init()
            f.inits = f.inits + 1
            return true
        end
        function f.render(snap)
            f.renders = f.renders + 1
            f.lastSnap = snap
            if f.gpu then
                f.gpu.setActiveBuffer(0)
                f.gpu.set(1, 1, "R" .. tostring(f.renders))
                local okG, ch = pcall(f.gpu.get, 1, 1)
                if okG then f.lastDrawn = ch end
            end
            if f.failRenderCount > 0 then
                f.failRenderCount = f.failRenderCount - 1
                error("stub render failure")
            end
        end
        function f.touch(x, y)
            f.touches = f.touches + 1
            f.lastTouch = {x, y}
            if f.failTouchCount > 0 then
                f.failTouchCount = f.failTouchCount - 1
                error("stub touch failure")
            end
        end
        function f.key(char, code)
            f.keys = f.keys + 1
            f.lastKey = {char, code}
        end
        function f.shutdown()
            f.shutdowns = f.shutdowns + 1
        end
        StubFrontend.last = f
        return f
    end
    return class
end

local function testMainSmokeFaults()
    mock.install({})
    Scenarios.standardWorld()
    _G.ELEVATOR_NO_AUTORUN = true
    local Main = require("main")
    local env = makeEnv()

    -- 事件流：触摸、按键、设备断开、设备恢复、触摸；之后靠 event.pull 超时推进时间
    mock.pushEvent("touch", 5, 5)
    mock.pushEvent("key_down", "kbd", "s", 31)
    mock.pushEvent("component_removed", "pump1")
    mock.pushEvent("component_added", "pump1", "gt_machine")
    mock.pushEvent("touch", 10, 20)

    local class = makeStubFrontendClass()
    local fe = {
        new = function(gpu, backend, env2)
            local f = class.new(gpu, backend, env2)
            f.failRenderCount = 2 -- 首帧 + 第 1 次触摸渲染异常
            f.failTouchCount = 1  -- 第 1 次触摸处理异常
            return f
        end,
    }
    local res = Main.run(env, {frontend = fe, maxLoops = 90, pullTimeout = 0.5})
    local f = StubFrontend.last
    assertTrue(f ~= nil, "前端已实例化")
    assertEq(res.reason, "maxLoops", "冒烟循环达到上限才退出（未崩溃）")
    assertEq(f.inits, 1)
    assertEq(f.touches, 2, "触摸事件已分发")
    assertEq(f.keys, 1, "键盘事件已分发")
    assertTrue(f.renders >= 11, "首帧 + 循环渲染: " .. tostring(f.renders))
    assertEq(f.lastKey[1], "s")
    assertEq(f.lastTouch[1], 10)
    assertTrue(f.renders >= 10, "持续渲染: " .. tostring(f.renders))
    assertEq(f.shutdowns, 1, "退出时前端 shutdown")
    -- 渲染异常可见且不中断循环
    local b = res.backend
    local s = b.snapshot()
    assertTrue(s.stats.renderErrors >= 3, "渲染/事件处理错误计数: " .. tostring(s.stats.renderErrors))
    assertTrue(findAlert(s, "RENDER_ERROR") ~= nil, "渲染异常告警")
    assertEq(s.stats.tickErrors, 0, "逻辑 tick 无异常")
    -- 设备断开/恢复事件处理
    assertTrue(findAlert(s, "DEVICE_OFFLINE") ~= nil, "断开事件告警")
    assertTrue(findAlert(s, "DEVICE_RECOVERED") ~= nil, "恢复告警")
    -- 后端 tick 在循环中被驱动：时间推进后出现过采样/预取，且 tick 无异常
    assertEq(s.stats.tickErrors, 0, "tick 无异常")
    assertTrue(s.time > 30, "事件超时推进了时间: " .. tostring(s.time))
    -- 快照通过渲染送达前端且为纯数据
    checkSchema(f.lastSnap)
    -- 屏幕内容被 stub 写入（GPU 可正常上屏；退出时的清屏信息在 shutdown 阶段写入）
    assertEq(f.lastDrawn, "R", "stub 绘制写入屏幕")
    local g = mock.gpuState()
    assertTrue(g.energySpent > 0, "上屏消耗能量被模拟")
    local exitLines = mock.gpuText(0)
    assertTrue(exitLines[1]:find("系统已退出", 1, true) ~= nil, "退出信息清除画面并提示")
end

local function testMainSmokeInterrupted()
    mock.install({})
    Scenarios.standardWorld()
    _G.ELEVATOR_NO_AUTORUN = true
    local Main = require("main")
    local env = makeEnv()
    mock.pushEvent("touch", 1, 1)
    mock.pushEvent("interrupted")
    local class = makeStubFrontendClass()
    local res = Main.run(env, {frontend = class, maxLoops = 30})
    local f = StubFrontend.last
    assertEq(res.reason, "interrupted", "interrupted 正常退出")
    assertEq(f.shutdowns, 1)
    assertTrue(res.loops <= 3, "立即退出")
    local files = mock.state.files
    assertTrue(files["/elevator_config.dat"] ~= nil, "退出保存配置")
    assertTrue(files["/elevator_history.dat"] ~= nil, "退出保存历史")
    -- 退出信息写屏
    local lines = mock.gpuText(0)
    assertTrue(lines[1]:find("系统已退出", 1, true) ~= nil, "屏幕显示退出信息")
    -- 无前端（headless）也能运行到 interrupted 并保存
    mock.install({})
    Scenarios.standardWorld()
    mock.pushEvent("interrupted")
    local res2 = Main.run(env, {headless = true, maxLoops = 10})
    assertEq(res2.reason, "interrupted")
    assertEq(res2.frontend, nil)
    assertTrue(mock.state.files["/elevator_config.dat"] ~= nil, "无头退出也保存配置")
    local lines2 = mock.gpuText(0)
    assertTrue(lines2[1]:find("系统已退出", 1, true) ~= nil, "无头退出仍写入退出信息")
end

-- ===== 入口 =====

function M.run()
    print("== SpaceElevatorControl-v2 后端测试 ==")
    test("alerts 告警总线（合并/确认/banner/上限）", testAlerts)
    test("devices 设备层（扫描/分类/退避/热插拔）", testDevices)
    test("gtapi 新参数 API（发现/映射/写后读回/键变化）", testGtapi)
    test("targets 双通道目标（ME 对账/GUI 编辑/来源切换）", testTargets)
    test("stock 库存缓存（预取/TTL/接口断开）", testStock)
    test("persistence 持久化（原子写/.bak/损坏回退/时间轴）", testPersistence)
    test("report 历史采样与报表（delta1h/聚合/维度）", testReport)
    test("scheduler 调度（切换/同目标参数变更）", testScheduler)
    test("scheduler 防抖（SWITCH_MARGIN）", testDebounce)
    test("scheduler 停机超时恢复", testTimeout)
    test("scheduler 无人机缺货放弃与补货恢复", testDroneShortage)
    test("scheduler 停止与紧急停机", testStopAndEmergency)
    test("backend 命令与可调参数", testConfigAndCommands)
    test("场景回归（故障/热插拔/键变化/屏幕/能量/存档损坏）", testScenariosRegression)
    test("snapshot 契约 schema 与纯数据校验", testSnapshotAndPurity)
    test("mock gpu（双缓冲/脏矩形/能量/显存/1位屏）", testGpuMock)
    test("main 循环冒烟（故障注入/渲染异常/事件分发）", testMainSmokeFaults)
    test("main 循环冒烟（interrupted 退出保存）", testMainSmokeInterrupted)

    print(string.format("结果: %d 通过, %d 失败", passed, failed))
    if failed > 0 then
        local msg = {"后端测试失败 " .. failed .. " 项:"}
        for _, f in ipairs(failures) do msg[#msg + 1] = f end
        error(table.concat(msg, "\n"), 0)
    end
    return true
end

return M
