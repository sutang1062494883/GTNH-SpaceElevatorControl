-- backend/init.lua
-- 后端门面：Backend.new(env) / boot / tick / snapshot / command / onEvent / shutdown
-- 纯逻辑，不触碰 gpu；所有组件调用经 devices.safe；每子系统独立 xpcall。
local unpack = table.unpack or unpack
local cfg = require("config")
local Alerts = require("alerts")
local Devices = require("devices")
local Gtapi = require("gtapi")
local Stock = require("stock")
local Targets = require("targets")
local Report = require("report")
local Scheduler = require("scheduler")
local Persistence = require("persistence")

local Backend = {}

function Backend.new(env)
    env = env or {}
    cfg.reset()
    local CONFIG = cfg.CONFIG

    if not env.sides then
        local ok, s = pcall(require, "sides")
        if ok and type(s) == "table" then env.sides = s end
    end
    if type(env.sides) == "table" then
        local s = env.sides
        CONFIG.SIDE_DRONE = tonumber(s.down or s.bottom) or CONFIG.SIDE_DRONE
        CONFIG.SIDE_INPUT = tonumber(s.up or s.top) or CONFIG.SIDE_INPUT
    end

    local self = {}
    local ctx = {now = 0}
    local function clockNow()
        if env.computer and type(env.computer.uptime) == "function" then
            local ok, t = pcall(env.computer.uptime)
            if ok and tonumber(t) then return tonumber(t) end
        end
        return ctx.now
    end
    local function syncTime()
        local t = clockNow()
        if t > ctx.now then ctx.now = t end
        return ctx.now
    end
    ctx.now = clockNow()

    local state = {
        running = false,
        tickErrors = 0,
        renderErrors = 0,
        lastTick = ctx.now,
        bootTime = ctx.now,
        wizardDone = false,
        booted = false,
        logs = {},
        suspendedSeen = {},
    }

    local function appendLog(msg)
        local line = "[" .. cfg.formatUptime(ctx.now) .. "] " .. tostring(msg)
        state.logs[#state.logs + 1] = line
        while #state.logs > CONFIG.LOGS_MAX do table.remove(state.logs, 1) end
    end

    local alerts = Alerts.new(env, ctx)
    local devices = Devices.new(env, ctx, alerts, appendLog)
    local gtapi = Gtapi.new(env, ctx, devices, alerts, appendLog)
    local stock = Stock.new(env, ctx, devices, alerts, appendLog)
    local targets = Targets.new(env, ctx, devices)
    local scheduler = Scheduler.new(env, ctx, devices, gtapi, targets, stock, alerts, appendLog)
    local report = Report.new(env, ctx, targets, stock, alerts, appendLog)
    local persistence = Persistence.new(env, ctx, alerts)

    local timers = {
        rescan = ctx.now,
        stock = ctx.now,
        me = ctx.now,
        param = ctx.now,
        status = ctx.now,
        drones = ctx.now,
        save = ctx.now,
    }

    -- ===== 配置持久化 =====

    local function collectTunables()
        local out = {}
        for _, name in ipairs(cfg.TUNABLE_ORDER) do
            local v = CONFIG[name]
            if v == nil then v = false end
            out[name] = v
        end
        return out
    end

    local function applyTunables(saved)
        if type(saved) ~= "table" then return end
        for _, name in ipairs(cfg.TUNABLE_ORDER) do
            local v = saved[name]
            if v ~= nil then
                if v == false then
                    CONFIG[name] = nil
                else
                    local ok, parsed = cfg.parseTunable(name, v)
                    if ok then
                        CONFIG[name] = parsed
                    else
                        alerts.raise("CONFIG_INVALID", "warn",
                            "存档参数 " .. name .. " 无效，已忽略: " .. tostring(parsed), "cfg:" .. name)
                    end
                end
            end
        end
    end

    local function collectConfig()
        return {
            targets = targets.serialize(),
            paramMap = gtapi.overrides(),
            tunables = collectTunables(),
            wizardDone = state.wizardDone and true or false,
            chart = {dim = report.getDim(), selectedKey = report.getSelected()},
        }
    end

    local function saveConfig()
        local ok, err = persistence.saveConfig(collectConfig())
        if not ok then
            alerts.raise("PERSIST_SAVE_FAIL", "error", "配置保存失败: " .. tostring(err), "save:config")
            appendLog("[错误] 配置保存失败: " .. tostring(err))
        end
        return ok
    end

    local function saveHistory()
        local ok, err = persistence.saveHistory(report.collectSaveData())
        if not ok then
            alerts.raise("PERSIST_SAVE_FAIL", "error", "历史保存失败: " .. tostring(err), "save:history")
            appendLog("[错误] 历史保存失败: " .. tostring(err))
        end
        return ok
    end

    local function reconcile()
        local logs = targets.reconcile(targets.scanME(devices.kindList("maintainer")))
        if #logs > 0 then
            for _, m in ipairs(logs) do appendLog(m) end
            saveConfig()
        end
        for _, t in ipairs(targets.list()) do
            if t.suspended then
                if not state.suspendedSeen[t.key] then
                    state.suspendedSeen[t.key] = true
                    alerts.raise("TARGET_SUSPENDED", "warn",
                        tostring(t.label) .. " 的ME槽位缺失，目标已挂起", "suspend:" .. tostring(t.key))
                end
            else
                state.suspendedSeen[t.key] = nil
            end
        end
        return #logs
    end

    local function onlineCount(kind)
        local n = 0
        for _, rec in ipairs(devices.kindList(kind)) do
            if not rec.gone then n = n + 1 end
        end
        return n
    end

    local function computeWizard()
        local missing = {}
        if onlineCount("pump") + onlineCount("miner") == 0 then missing[#missing + 1] = "泵/矿机模块" end
        if onlineCount("transposer") == 0 then missing[#missing + 1] = "转运器" end
        if onlineCount("maintainer") == 0 then missing[#missing + 1] = "ME等级维护器" end
        if onlineCount("me") + onlineCount("fluid_if") == 0 then missing[#missing + 1] = "ME/流体接口" end
        local hardwareOK = #missing == 0
        local msg = hardwareOK and "硬件就绪" or ("缺少: " .. table.concat(missing, "、"))
        return {needed = not state.wizardDone, hardwareOK = hardwareOK, msg = msg}
    end

    local function applyOperationalParams()
        if CONFIG.PUMP_BATCH ~= nil and gtapi.mapped("pump", "batch") then
            local ok, err = gtapi.setForKind("pump", "batch", CONFIG.PUMP_BATCH)
            if not ok then
                alerts.raise("PARAM_WRITE", "warn", "泵批量写入失败: " .. tostring(err), "op:pumpbatch")
                appendLog("[警告] 泵批量写入失败: " .. tostring(err))
            end
        end
        local oc = cfg.minerOC()
        if oc ~= nil and gtapi.mapped("miner", "oc") then
            local ok, err = gtapi.setForKind("miner", "oc", oc)
            if not ok then
                alerts.raise("PARAM_WRITE", "warn", "矿机超频写入失败: " .. tostring(err), "op:mineroc")
                appendLog("[警告] 矿机超频写入失败: " .. tostring(err))
            end
        end
    end

    -- ===== boot =====

    function self.boot()
        ctx.now = clockNow()
        state.bootTime = ctx.now
        state.lastTick = ctx.now
        local function step(name, fn)
            local ok, err = xpcall(fn, debug.traceback)
            if not ok then
                alerts.raise("BOOT_STEP", "error", "启动步骤 " .. name .. " 失败: " .. tostring(err), "boot:" .. name)
                appendLog("[错误] 启动步骤 " .. name .. " 失败: " .. tostring(err))
            end
            return ok
        end
        appendLog("[系统] 太空电梯总控 v2 启动")

        step("config.load", function()
            local saved = persistence.loadConfig()
            if saved then
                applyTunables(saved.tunables)
                gtapi.setOverrides(saved.paramMap)
                targets.load(saved.targets or {})
                state.wizardDone = saved.wizardDone and true or false
                if type(saved.chart) == "table" then
                    if saved.chart.dim == "day" or saved.chart.dim == "hour" then report.setDim(saved.chart.dim) end
                    if type(saved.chart.selectedKey) == "string" then report.setSelected(saved.chart.selectedKey) end
                end
                appendLog("[系统] 已加载目标配置 " .. tostring(#targets.list()) .. " 个")
            end
        end)

        step("devices.scan", function()
            devices.scan()
            local s = devices.summary()
            appendLog(string.format("[扫描] 泵%d 矿机%d 转运器%d 维护器%d 屏幕%d",
                s.pumps, s.miners, s.transposers, s.maintainers, s.screens))
        end)

        step("params.discover", function()
            gtapi.discoverAll()
        end)

        step("params.apply", function()
            applyOperationalParams()
        end)

        step("me.reconcile", function()
            reconcile()
        end)

        step("history.load", function()
            local data = persistence.loadHistory()
            if data then
                report.applyLoadData(data, ctx.now)
                appendLog("[系统] 历史数据已恢复")
            else
                report.initTimeBase(ctx.now)
            end
        end)

        step("scheduler.status", function()
            scheduler.refreshDrones()
            scheduler.refreshStatus()
        end)

        step("stock.prefetch", function()
            stock.prefetch(ctx.now)
        end)

        step("report.sample", function()
            scheduler.updateRatios()
            report.sample(ctx.now, true)
            report.aggregate(ctx.now)
        end)

        step("wizard", function()
            local w = computeWizard()
            if not w.hardwareOK then
                alerts.raise("HARDWARE_INCOMPLETE", "warn", w.msg, "hardware")
                appendLog("[警告] " .. w.msg)
            end
            if w.needed then
                appendLog("[提示] 首次运行：请在引导页确认硬件校准后关闭引导")
            end
        end)

        step("config.save", function()
            saveConfig()
        end)

        timers.rescan = ctx.now
        timers.stock = ctx.now
        timers.me = ctx.now
        timers.param = ctx.now
        timers.status = ctx.now
        timers.drones = ctx.now
        timers.save = ctx.now
        state.booted = true
        appendLog("[系统] 加载完成")
        return true
    end

    -- ===== tick =====

    function self.tick(now)
        now = tonumber(now) or clockNow()
        ctx.now = now
        state.lastTick = now
        local function sub(name, fn)
            local ok, err = xpcall(fn, debug.traceback)
            if not ok then
                state.tickErrors = state.tickErrors + 1
                alerts.raise("SUBSYSTEM_" .. string.upper(name), "error",
                    "子系统 " .. name .. " 异常: " .. tostring(err), "sub:" .. name)
            end
            return ok
        end

        sub("devices", function()
            if now - timers.rescan >= CONFIG.RESCAN_INTERVAL then
                timers.rescan = now
                local res = devices.scan()
                for _, rec in ipairs(res.added) do
                    if rec.kind == "pump" or rec.kind == "miner" then gtapi.discover(rec) end
                end
                if #res.added > 0 or #res.removed > 0 then
                    timers.me = -math.huge
                end
            end
        end)

        sub("stock", function()
            if now - timers.stock >= CONFIG.STOCK_QUERY_INTERVAL then
                timers.stock = now
                stock.prefetch(now)
            end
        end)

        sub("params", function()
            if now - timers.param >= CONFIG.PARAM_REFRESH_INTERVAL then
                timers.param = now
                gtapi.refresh()
            end
        end)

        sub("me", function()
            if now - timers.me >= CONFIG.ME_SCAN_INTERVAL then
                timers.me = now
                reconcile()
            end
        end)

        sub("scheduler", function()
            scheduler.tick(now)
        end)

        sub("status", function()
            if now - timers.status >= CONFIG.STATUS_REFRESH_INTERVAL then
                timers.status = now
                scheduler.refreshStatus()
            end
        end)

        sub("drones", function()
            if now - timers.drones >= CONFIG.DRONE_REFRESH_INTERVAL then
                timers.drones = now
                scheduler.refreshDrones()
            end
        end)

        sub("report", function()
            report.sample(now)
            report.aggregate(now)
        end)

        sub("persist", function()
            if now - timers.save >= CONFIG.PERSIST_SAVE_INTERVAL then
                timers.save = now
                saveHistory()
            end
        end)

        return true
    end

    -- ===== snapshot =====

    local function targetsSnapshot()
        local out = {}
        for _, t in ipairs(targets.list()) do
            local para = targets.effectivePara(t)
            local planet, gas, droneLevel, program
            if para and para > 0 then
                if t.kind == "fluid" then
                    planet, gas = cfg.decodePara(para)
                else
                    droneLevel, program = cfg.decodePara(para)
                end
            end
            if t.kind == "fluid" then
                if t.planet then planet = t.planet end
                if t.gas then gas = t.gas end
            else
                if t.droneLevel then droneLevel = t.droneLevel end
                if t.program then program = t.program end
            end
            if t.source == "ME" and t.mePresent and para and para > 0 then
                if t.kind == "fluid" then
                    planet, gas = cfg.decodePara(para)
                else
                    droneLevel, program = cfg.decodePara(para)
                end
            end
            local ratio = t.ratio
            out[#out + 1] = {
                key = t.key,
                kind = t.kind,
                label = t.label,
                source = t.source,
                enabled = t.enabled and true or false,
                suspended = t.suspended and true or false,
                goal = targets.displayGoal(t),
                batch = para or 0,
                cur = tonumber(t.cur) or 0,
                ratio = ratio,
                para = para or 0,
                planet = planet,
                gas = gas,
                droneLevel = droneLevel,
                program = program,
                delta1h = report.delta1h(t.key),
            }
        end
        return out
    end

    function self.snapshot()
        local now = ctx.now
        local function collect(fn, fallback)
            local ok, res = pcall(fn)
            if ok and type(res) == "table" then return res end
            if not ok then
                alerts.raise("SNAPSHOT", "error", "快照生成失败: " .. tostring(res), "snapshot")
            end
            return fallback
        end

        local devicesSnap = collect(function()
            return {summary = devices.summary(), list = devices.list()}
        end, {summary = {pumps = 0, miners = 0, transposers = 0, maintainers = 0, screens = 0}, list = {}})

        local sidesSnap = collect(function()
            return scheduler.snapshot()
        end, {
            fluid = {active = nil, switching = nil, machineActive = false, workAllowed = false},
            item = {active = nil, switching = nil, machineActive = false, workAllowed = false, droneStock = {}},
        })

        local targetsSnap = collect(targetsSnapshot, {})
        local alertsSnap = collect(function() return alerts.snapshot() end, {banner = nil, list = {}})
        local chartsSnap = collect(function()
            return {overview = report.overview(), detail = report.detail(), report = report.report()}
        end, {overview = {}, detail = {key = nil, points = {}}, report = {dim = "hour", hour = {}, day = {}}})
        local wizardSnap = collect(computeWizard, {needed = false, hardwareOK = true, msg = ""})
        local paramSnap = collect(function() return gtapi.snapshot() end, {
            pump = {keys = {}, map = {}, overrides = {}},
            miner = {keys = {}, map = {}, overrides = {}},
        })

        local logsCopy = {}
        for i, line in ipairs(state.logs) do logsCopy[i] = line end

        return {
            version = "2.0",
            time = now,
            running = state.running and true or false,
            devices = devicesSnap,
            sides = sidesSnap,
            targets = targetsSnap,
            alerts = alertsSnap,
            charts = chartsSnap,
            logs = logsCopy,
            stats = {
                uptime = now,
                lastTick = state.lastTick,
                tickErrors = state.tickErrors,
                renderErrors = state.renderErrors,
            },
            wizard = wizardSnap,
            paramKeys = paramSnap,
        }
    end

    -- ===== 命令 =====

    local commands = {}

    commands.start = function()
        if state.running then return true end
        state.running = true
        scheduler.setRunning(true)
        appendLog("[系统] 调度已启动")
        return true
    end

    commands.stop = function()
        state.running = false
        scheduler.stop()
        appendLog("[系统] 调度已停止，设备已停机")
        return true
    end

    commands.emergency_stop = function()
        state.running = false
        scheduler.emergencyStop()
        appendLog("[紧急] 紧急停机已执行")
        return true
    end

    commands["target.add"] = function(args)
        local kind = args.kind
        if kind ~= "fluid" and kind ~= "item" then return false, "kind 必须是 fluid 或 item" end
        local opts = {
            goal = args.goal, batch = args.batch, source = args.source,
            label = args.label, enabled = args.enabled,
        }
        local t, err
        if kind == "fluid" then
            local fluidKey = args.fluidKey or args.name
            if type(fluidKey) ~= "string" or fluidKey == "" then return false, "缺少 fluidKey" end
            t, err = targets.addFluid(fluidKey, opts)
        else
            local itemName = args.itemName or args.name
            if type(itemName) ~= "string" or itemName == "" then return false, "缺少 itemName" end
            opts.damage = args.damage
            opts.droneLevel = args.droneLevel
            opts.program = args.program
            t, err = targets.addItem(itemName, opts)
        end
        if not t then return false, tostring(err or "添加失败") end
        appendLog("[目标] 新增：" .. tostring(t.label) .. "（" .. tostring(t.key) .. "）")
        saveConfig()
        return true
    end

    commands["target.set"] = function(args)
        local key = args.key
        if type(key) ~= "string" or key == "" then return false, "缺少 key" end
        local t = targets.get(key)
        if not t then return false, "目标不存在: " .. tostring(key) end
        local changed = false
        if args.source ~= nil then
            local ok, err = targets.setSource(key, args.source)
            if not ok then return false, err end
            changed = true
        end
        if args.goal ~= nil then
            local ok, err = targets.setGoal(key, args.goal)
            if not ok then return false, err end
            changed = true
        end
        if args.batch ~= nil then
            local ok, err = targets.setBatch(key, args.batch)
            if not ok then return false, err end
            changed = true
        end
        if args.enabled ~= nil then
            local ok, err = targets.setEnabled(key, args.enabled and true or false)
            if not ok then return false, err end
            changed = true
        end
        if not changed then return false, "没有可修改的字段" end
        t = targets.get(key)
        appendLog("[目标] 修改：" .. tostring(t and t.label or key))
        saveConfig()
        return true
    end

    commands["target.remove"] = function(args)
        if type(args.key) ~= "string" or args.key == "" then return false, "缺少 key" end
        local ok, err = targets.remove(args.key)
        if not ok then return false, tostring(err) end
        appendLog("[目标] 删除：" .. tostring(args.key))
        saveConfig()
        return true
    end

    commands["alert.ack"] = function(args)
        if args.id == nil then return false, "缺少 id" end
        local ok, err = alerts.ack(args.id)
        if not ok then return false, tostring(err) end
        return true
    end

    commands["alert.ackAll"] = function()
        local n = alerts.ackAll()
        appendLog("[告警] 全部确认（" .. tostring(n) .. " 条）")
        return true
    end

    commands["chart.select"] = function(args)
        local key = args.key
        if key ~= nil then
            if type(key) ~= "string" then return false, "key 必须是字符串或 nil" end
            if not targets.get(key) then return false, "目标不存在: " .. tostring(key) end
        end
        local ok, err = report.setSelected(key)
        if not ok then return false, tostring(err) end
        return true
    end

    commands["chart.dim"] = function(args)
        local ok, err = report.setDim(args.dim)
        if not ok then return false, tostring(err) end
        return true
    end

    commands.rescan = function()
        local res = devices.scan()
        for _, rec in ipairs(res.added) do
            if rec.kind == "pump" or rec.kind == "miner" then gtapi.discover(rec) end
        end
        reconcile()
        local s = devices.summary()
        appendLog(string.format("[系统] 设备重扫完成：泵%d 矿机%d 转运器%d 维护器%d 屏幕%d",
            s.pumps, s.miners, s.transposers, s.maintainers, s.screens))
        return true
    end

    commands["config.set"] = function(args)
        local name = args.name
        if not cfg.isValidTunable(name) then
            return false, "不可配置的参数: " .. tostring(name)
        end
        local ok, parsed = cfg.parseTunable(name, args.value)
        if not ok then return false, tostring(parsed) end
        CONFIG[name] = parsed
        appendLog("[配置] " .. tostring(name) .. " = " .. tostring(parsed))
        local writeErr = nil
        if name == "PUMP_BATCH" then
            if parsed ~= nil and gtapi.mapped("pump", "batch") then
                local wok, werr = gtapi.setForKind("pump", "batch", parsed)
                if not wok then writeErr = werr end
            end
        elseif name == "PLASMA_LEVEL" then
            local oc = cfg.minerOC()
            if oc ~= nil and gtapi.mapped("miner", "oc") then
                local wok, werr = gtapi.setForKind("miner", "oc", oc)
                if not wok then writeErr = werr end
            end
        end
        saveConfig()
        if writeErr then
            return false, "参数已保存但写入设备失败: " .. tostring(writeErr)
        end
        return true
    end

    commands["param.map"] = function(args)
        local ok, err = gtapi.setMapping(args.kind, args.semantic, args.key)
        if not ok then return false, tostring(err) end
        saveConfig()
        return true
    end

    commands["wizard.done"] = function()
        state.wizardDone = true
        saveConfig()
        appendLog("[系统] 首次运行引导已关闭")
        return true
    end

    function self.command(cmd, args)
        syncTime()
        local okWrap, ok, err = xpcall(function()
            if type(cmd) ~= "string" then return false, "命令必须是字符串" end
            local handler = commands[cmd]
            if not handler then return false, "未知命令: " .. cmd end
            if args == nil then args = {} end
            if type(args) ~= "table" then return false, "命令参数必须是表" end
            local res = cfg.pack(handler(args))
            return res[1] and true or false, res[2]
        end, debug.traceback)
        if not okWrap then
            err = tostring(ok)
            ok = false
        end
        if not ok then
            err = tostring(err or "未知错误")
            local tag = ""
            if type(args) == "table" then
                tag = tostring(args.name or args.key or args.semantic or "")
            end
            alerts.raise("CMD_FAIL", "warn", "命令 " .. tostring(cmd) .. " 失败: " .. err,
                "cmd:" .. tostring(cmd) .. ":" .. tag)
            appendLog("[警告] 命令 " .. tostring(cmd) .. " 失败: " .. err)
            return false, err
        end
        return true
    end

    -- ===== 事件 =====

    function self.onEvent(name, a, b)
        syncTime()
        local okWrap, errWrap = xpcall(function()
            if name == "component_added" then
                local res = devices.scan()
                for _, rec in ipairs(res.added) do
                    if rec.kind == "pump" or rec.kind == "miner" then gtapi.discover(rec) end
                end
                if #res.added > 0 then
                    timers.me = -math.huge
                    timers.param = ctx.now
                    stock.invalidate()
                end
            elseif name == "component_removed" then
                local rec = devices.onRemoved(a)
                if rec then
                    timers.me = -math.huge
                    stock.invalidate()
                else
                    devices.scan()
                    timers.me = -math.huge
                end
            end
            return true
        end, debug.traceback)
        if not okWrap then
            alerts.raise("EVENT_ERROR", "error",
                "事件处理失败(" .. tostring(name) .. "): " .. tostring(errWrap), "event:" .. tostring(name))
            return false
        end
        return true
    end

    -- ===== 杂项 =====

    function self.shutdown()
        syncTime()
        if state.running then
            state.running = false
            pcall(scheduler.stop)
        end
        pcall(saveConfig)
        pcall(saveHistory)
        appendLog("[系统] 配置与历史已保存，系统退出")
        return true
    end

    function self.log(msg)
        appendLog(msg)
    end

    function self.noteRenderError(msg)
        state.renderErrors = state.renderErrors + 1
        alerts.raise("RENDER_ERROR", "warn", "渲染/事件处理异常: " .. tostring(msg), "render")
        if state.renderErrors == 1 then
            appendLog("[警告] 渲染异常: " .. tostring(msg))
        end
        return true
    end

    function self.noteTickError(msg)
        state.tickErrors = state.tickErrors + 1
        alerts.raise("SUBSYSTEM_TICK", "error", "tick 异常: " .. tostring(msg), "tick")
        return true
    end

    return self
end

return Backend
