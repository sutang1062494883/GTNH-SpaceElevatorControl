-- backend/init.lua
-- 后端门面：Backend.new(env) / boot / tick / snapshot / command / onEvent / shutdown
-- 纯逻辑，不触碰 gpu；所有组件调用经 devices.safe；每子系统独立 xpcall。
local unpack = table.unpack or unpack
local cfg = require("config")
local Alerts = require("alerts")
local Devices = require("devices")
local Ports = require("backend/ports")
local Gtapi = require("gtapi")
local Stock = require("stock")
local Targets = require("targets")
local Mining = require("mining")
local Binding = require("binding")
local Report = require("report")
local Scheduler = require("scheduler")
local Persistence = require("persistence")

local Backend = {}
local traceback = debug and debug.traceback or tostring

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
    }

    local function appendLog(msg)
        local line = "[" .. cfg.formatUptime(ctx.now) .. "] " .. tostring(msg)
        state.logs[#state.logs + 1] = line
        while #state.logs > CONFIG.LOGS_MAX do table.remove(state.logs, 1) end
    end

    local alerts = Alerts.new(env, ctx)
    local devices = Devices.new(env, ctx, alerts, appendLog)
    local ports = Ports.new(devices)
    local gtapi = Gtapi.new(env, ctx, devices, alerts, appendLog)
    local stock = Stock.new(env, ctx, devices, alerts, appendLog)
    local plasma = require("backend/plasma").new(ctx, devices, stock, alerts)
    local targets = Targets.new(ctx)
    local scheduler = Scheduler.new(env, ctx, devices, gtapi, targets, stock, alerts, appendLog)
    local report = Report.new(env, ctx, targets, stock, alerts, appendLog)
    local persistence = Persistence.new(env, ctx, alerts)

    local timers = {
        rescan = ctx.now,
        stock = ctx.now,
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
                if v == false and cfg.TUNABLES[name].nullable then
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
            ports = ports.serialize(), routes = stock.routes(),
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
    end

    local nextPlan = 0
    local lastPlasma, lastCompute
    local function refreshPlasma()
        scheduler.setPlasma(nil)
        local feed = plasma.refresh()
        scheduler.setPlasma(feed)
        if lastPlasma ~= feed.level or lastCompute ~= feed.compute then
            lastPlasma, lastCompute, nextPlan = feed.level, feed.compute, 0
        end
    end
    local function planMining(now, replan)
        if not replan and now < nextPlan then return end
        nextPlan = now + CONFIG.CHECK_INTERVAL
        local settings, drones
        for _, t in ipairs(targets.list()) do
            if t.enabled and not t.holding and not t.suspendedUntil and t.strategy and t.kind == "item" then
                if not settings then
                    local sides = scheduler.snapshot()
                    if sides.item.switching then nextPlan = 0; return end
                    settings, drones = Mining.context({tunables = collectTunables(), sides = sides, devices = {list = devices.list()}})
                end
                local plan, err = Mining.best(Mining.index(t.oreKey), t.strategy, settings, drones, targets.list())
                if plan then
                    t.batch, t.droneLevel, t.distance = plan.batch, plan.drone, plan.distance
                    t.rate = plan.rate
                elseif t.planError ~= err then
                    t.rate = nil
                    alerts.raise("MINING_PLAN", "warn", t.label .. "：" .. err, "plan:" .. t.key)
                end
                t.planError = err
            end
        end
    end

    -- ===== boot =====

    function self.boot(progress)
        ctx.now = clockNow()
        state.bootTime = ctx.now
        state.lastTick = ctx.now
        local function step(name, fn)
            if type(progress) == "function" then progress(name) end
            local ok, err = xpcall(fn, traceback)
            if not ok then
                alerts.raise("BOOT_STEP", "error", "启动步骤 " .. name .. " 失败: " .. tostring(err), "boot:" .. name)
                appendLog("[错误] 启动步骤 " .. name .. " 失败: " .. tostring(err))
            end
            return ok
        end
        appendLog("[系统] 太空电梯总控 v" .. cfg.CONST.APP_VERSION .. " 启动")

        step("config.load", function()
            local saved = persistence.loadConfig()
            ports.load(saved and saved.ports)
            local ok, why = stock.configure(saved and saved.routes, true)
            if not ok then alerts.raise("ROUTES", "error", "网络绑定无效：" .. why, "routes") end
            local migrated = targets.load(saved and saved.targets)
            local review = 0
            for _, t in ipairs(targets.list()) do if t.review then review = review + 1 end end
            if review > 0 then
                alerts.raise("MINER_MIGRATION", "warn", review .. " 个采矿目标已停用，请到目标 → 待核对确认矿石和距离", "miner-migrate")
            end
            if migrated > 0 then appendLog("[迁移] 已转为手动目标 " .. migrated .. " 项") end
            if saved then
                applyTunables(saved.tunables)
                if saved.paramMap and type(saved.paramMap.miner) == "table" then
                    saved.paramMap.miner.program, saved.paramMap.miner.oc = nil, nil
                end
                gtapi.setOverrides(saved.paramMap)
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
            devices.rememberBinding(ports.serialize().address, "transposer")
            local routes = stock.routes()
            devices.rememberBinding(routes.item, "me")
            devices.rememberBinding(routes.supply, "me")
            devices.rememberBinding(routes.fluid, "fluid_if")
            local s = devices.summary()
            appendLog(string.format("[扫描] 泵%d 矿机%d 转运器%d 屏幕%d",
                s.pumps, s.miners, s.transposers, s.screens))
        end)

        step("params.discover", function()
            gtapi.discoverAll()
        end)

        step("params.apply", function()
            applyOperationalParams()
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

        step("plasma", refreshPlasma)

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
                appendLog("[提示] 首次运行：请在目标页设置并启用流体或新增物品")
                state.wizardDone = true
            end
        end)

        step("config.save", function()
            if saveConfig() then scheduler.stateChanged() end
        end)

        timers.rescan = ctx.now
        timers.stock = ctx.now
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
            local ok, err = xpcall(fn, traceback)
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
                    timers.drones, timers.stock = -math.huge, -math.huge
                    stock.invalidate()
                    scheduler.supply.invalidate()
                end
            end
        end)

        sub("params", function()
            if now - timers.param >= CONFIG.PARAM_REFRESH_INTERVAL then
                timers.param = now
                gtapi.refresh()
            end
        end)

        if now - timers.stock >= CONFIG.STOCK_QUERY_INTERVAL then
            timers.stock = now
            sub("stock", function() stock.prefetch(now) end)
            sub("plasma", refreshPlasma)
        end

        sub("scheduler", function()
            scheduler.tick(now, function(t, replan)
                sub("mining", function() planMining(t, replan) end)
            end)
        end)

        sub("status", function()
            if now - timers.status >= CONFIG.STATUS_REFRESH_INTERVAL or scheduler.statusDue(now) then
                timers.status = now
                scheduler.refreshStatus()
            end
        end)

        if scheduler.stateChanged() then saveConfig() end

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
            local planet, gas, droneLevel, distance
            if para and para > 0 then
                if t.kind == "fluid" then
                    planet, gas = cfg.decodePara(para)
                else
                    droneLevel, distance = cfg.decodePara(para)
                end
            end
            if t.kind == "fluid" then
                if t.planet then planet = t.planet end
                if t.gas then gas = t.gas end
            else
                if t.droneLevel then droneLevel = t.droneLevel end
                if t.distance then distance = t.distance end
            end
            local ratio = t.ratio
            local feed, elapsed = scheduler.supply.state(t)
            out[#out + 1] = {
                key = t.key,
                kind = t.kind,
                label = t.label,
                source = t.source,
                enabled = t.enabled and true or false,
                preset = t.preset,
                goal = targets.displayGoal(t),
                batch = para or 0,
                cur = not t.stockError and (tonumber(t.cur) or 0) or nil,
                ratio = ratio, customRestart = t.customRestart, restartPercent = targets.restartPercent(t),
                holding = t.holding, satisfied = ratio ~= nil and t.cur >= t.goal,
                waiting = t.holding and not t.stockError and t.cur < t.goal,
                para = para or 0,
                planet = planet,
                gas = gas,
                droneLevel = droneLevel,
                distance = distance, damage = t.damage, strategy = t.strategy, oreKey = t.oreKey,
                planError = t.planError, rate = t.rate, processConfirmed = t.processConfirmed, review = t.review, name = t.name,
                sampleLabel = t.sampleLabel, oreNames = t.oreNames, reviewReason = t.reviewReason,
                rawCur = t.rawCur, rawLimit = t.rawLimit, capped = t.capped,
                stockError = t.stockError, limitError = t.limitError, supplyState = feed, supplyElapsed = elapsed,
                retries = t.retries or 0, suspendedUntil = t.suspendedUntil, lastFault = t.lastFault,
                remaining = t.suspendedUntil and math.max(0, math.ceil(t.suspendedUntil - ctx.now)),
                delta1h = report.delta1h(t.key),
            }
        end
        return out
    end

    function self.snapshot(view)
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
        end, {summary = {pumps = 0, miners = 0, transposers = 0, screens = 0}, list = {}})

        local sidesSnap = collect(function()
            return scheduler.snapshot()
        end, {
            fluid = {active = nil, switching = nil, machineActive = false, workAllowed = false},
            item = {active = nil, switching = nil, machineActive = false, workAllowed = false, droneStock = {}},
        })

        local targetsSnap = collect(targetsSnapshot, {})
        local alertsSnap = collect(function() return alerts.snapshot() end, {banner = nil, list = {}})
        local chartsSnap = collect(function()
            if view and (view.tab ~= "charts" or view.chartView ~= "detail") then return {} end
            if view and view.chartDim == "recent" then return {detail = report.detail()} end
            if view then return {report = report.report(view.chartDim, view.chartKey)} end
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
            version = cfg.CONST.APP_VERSION,
            time = now,
            running = state.running and true or false,
            devices = devicesSnap, ports = ports.snapshot(), itemNetwork = stock.status(),
            supply = scheduler.supplySnapshot(),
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
            tunables = collectTunables(),
        }
    end

    -- ===== 命令 =====

    local commands = {}

    commands.start = function()
        if state.running then return true end
        nextPlan = 0
        state.running = true
        scheduler.setRunning(true)
        appendLog("[系统] 调度已启动")
        return true
    end

    commands.stop = function()
        state.running = false
        scheduler.stop()
        appendLog("[系统] 调度已停止，已请求设备停机")
        return true
    end

    commands.emergency_stop = function()
        state.running = false
        scheduler.emergencyStop()
        appendLog("[紧急] 紧急停机已执行")
        return true
    end

    commands["supply.configure"] = function(args)
        if state.running then return false, "绑定网络前请先停止调度" end
        local old = stock.routes()
        local ok, why = stock.configure(args)
        if not ok then return false, why end
        timers.stock = -math.huge
        if not saveConfig() then stock.configure(old, true); return false, "保存失败，已撤销网络修改" end
        scheduler.supply.reset()
        appendLog("[设备] 已保存网络绑定，耗材监测" .. (stock.routes().supply and "开启" or "关闭"))
        return true
    end

    commands["plasma.refresh"] = function()
        stock.prefetch(ctx.now)
        refreshPlasma()
        return true
    end

    commands["supply.refresh"] = function() return scheduler.supply.refresh() end

    commands["ports.scan"] = function(args)
        local ok, err = ports.scan(args.address)
        if ok then scheduler.refreshDrones() end
        return ok, err
    end

    commands["ports.inspect"] = function()
        scheduler.refreshDrones()
        return true
    end

    commands["ports.configure"] = function(args)
        if state.running then return false, "请先停止调度再配置转运器" end
        local previous = ports.serialize()
        local ok, err = ports.configure(args)
        if not ok then return false, err end
        if not saveConfig() then ports.load(previous); return false, "方向保存失败" end
        scheduler.refreshDrones()
        nextPlan = 0
        appendLog("[设备] 已保存转运器方向与样品箱设置")
        return true
    end

    function self.sensor(address)
        syncTime()
        for _, rec in ipairs(devices.recs()) do
            if rec.address == address and not rec.gone then
                local ok, lines, err = devices.safe(rec.proxy, "getSensorInformation")
                if not ok or type(lines) ~= "table" then return nil, tostring(err or lines or "无法读取传感器") end
                local out = {}
                for _, value in ipairs(lines) do
                    local text = tostring(value):gsub("§[%da-fk-orA-FK-OR]", ""):gsub("%c", " ")
                    if text:find("%S") then out[#out + 1] = text end
                end
                if #out == 0 then return nil, "设备未提供传感器信息" end
                return out
            end
        end
        return nil, "设备已离线"
    end

    self.probing = scheduler.probing

    function self.samples() return ports.samples() end

    function self.selectSample(entry)
        local item, err = ports.selectSample(entry)
        if not item then return nil, err end
        return self.previewItem(item)
    end

    function self.previewItem(item)
        syncTime()
        if not item then return nil, "请选择样品" end
        local count, why, source = stock.getItem(item.name, item.damage, true)
        return {name = item.name, damage = item.damage or 0, label = item.label or item.name,
            count = count, error = why, source = source, oreNames = item.oreNames, sampleLabel = item.sampleLabel or item.label}
    end

    local function miningContext()
        return Mining.context({tunables = collectTunables(), sides = scheduler.snapshot(), devices = {list = devices.list()}})
    end

    commands["target.mine"] = function(args)
        local settings, drones = miningContext()
        local item = {name = args.itemName, damage = args.damage, label = args.label,
            oreNames = args.oreNames, sampleLabel = args.sampleLabel, processConfirmed = args.processConfirmed}
        local opts, why = Binding.options(item, args.oreKey, args.strategy, tonumber(args.goal),
            tonumber(args.rawLimit or Mining.DEFAULT_RAW_LIMIT), args.batch, args.explicit, settings, drones, targets.list(), args.restart)
        if not opts then return false, why end
        local name, label, goal = item.name, opts.label, opts.goal
        local previous = targets.serialize()
        local t, err
        if args.key then t, err = targets.replaceItem(args.key, name, opts)
        else t, err = targets.addItem(name, opts) end
        if not t then return false, err end
        local chartKey = report.getSelected()
        if args.key and chartKey == args.key then report.setSelected(t.key) end
        if not saveConfig() then
            targets.load(previous)
            report.setSelected(chartKey)
            return false, "目标保存失败，已撤销"
        end
        nextPlan = 0
        appendLog("[采矿] 监控 " .. label .. "，目标量 " .. cfg.formatShortNumber(goal))
        return true
    end

    commands["target.import"] = function(args)
        local rows = args.rows
        if type(rows) ~= "table" or #rows == 0 then return false, "未选择导入项" end
        local live, err, info = ports.samples()
        if not live then return false, err end
        local indexed, staged, seen = {}, {}, {}
        for _, entry in ipairs(live) do indexed[entry.slot] = entry end
        local settings, drones = miningContext()
        for i, row in ipairs(rows) do
            local old = row.sample
            local sample = indexed[old.slot]
            if info.advance then sample = ports.selectSample(old) end
            if not sample or sample.name ~= old.name or sample.damage ~= old.damage or sample.address ~= old.address
                or sample.side ~= old.side or sample.label ~= old.label then
                return false, "样品箱第 " .. old.slot .. " 格已变化，请刷新后重试"
            end
            local key = "I:" .. sample.name .. ":" .. sample.damage
            if seen[key] or targets.get(key) then return false, "已有或重复：" .. sample.label end
            seen[key] = true
            local mode = row.strategy or args.strategy
            if row.manual == true then mode = nil
            elseif not Mining.modes[mode] then return false, "请选择采矿策略" end
            sample.processConfirmed = row.explicit == true
            local opts, reason = Binding.options(sample, row.oreKey, mode, tonumber(row.goal or args.goal),
                tonumber(row.rawLimit or args.rawLimit or Mining.DEFAULT_RAW_LIMIT),
                row.batch, row.explicit, settings, drones, targets.list(), row.restart or args.restart)
            if not opts then return false, sample.label .. "：" .. reason end
            staged[i] = {name = sample.name, opts = opts}
        end
        local previous = targets.serialize()
        for _, entry in ipairs(staged) do
            local added, why = targets.addItem(entry.name, entry.opts)
            if not added then targets.load(previous); return false, why end
        end
        if not saveConfig() then targets.load(previous); return false, "保存失败，本批已撤销" end
        nextPlan = 0
        appendLog("[采矿] 已批量导入 " .. #staged .. " 个目标")
        return true
    end

    commands["target.add"] = function(args)
        if args.kind == "item" then
            args.itemName = args.itemName or args.name
            if not args.batch and args.droneLevel and args.distance then args.batch = cfg.encodePara(args.droneLevel, args.distance) end
            return commands["target.mine"](args)
        end
        if args.kind ~= "fluid" then return false, "目标类型无效" end
        local t, err = targets.addFluid(args.fluidKey or args.name, args)
        if not t then return false, tostring(err or "添加失败") end
        appendLog("[目标] 新增：" .. tostring(t.label))
        saveConfig()
        return true
    end

    commands["target.threshold"] = function(args)
        local t = targets.get(args.key)
        if not t then return false, "目标不存在" end
        local old = t.customRestart
        local ok, err = targets.setRestart(t.key, args.value)
        if not ok then return false, err end
        if not saveConfig() then t.customRestart = old; return false, "重启阈值保存失败" end
        appendLog("[目标] " .. t.label .. (t.customRestart and " 独立重启阈值 " or " 跟随全局 ") .. targets.restartPercent(t) .. "%")
        return true
    end

    commands["target.set"] = function(args)
        local key = args.key
        if type(key) ~= "string" or key == "" then return false, "缺少 key" end
        local t = targets.get(key)
        if not t then return false, "目标不存在: " .. tostring(key) end
        local changed = false
        if args.source ~= nil then return false, "目标由控制台管理" end
        if t.kind == "item" and (args.batch ~= nil or args.strategy or args.enabled) then
            if t.review then return false, "请先在选矿与监控中核对绑定" end
            if args.oreKey or args.strategy then return false, "请通过选矿与监控更改绑定" end
            local valid, why = Binding.check(t, t.oreKey, t.explicit)
            if not valid then return false, why end
            if args.batch ~= nil or not t.strategy then
                local settings = miningContext()
                local ok, err = Mining.validate(t.oreKey, args.batch or t.batch, settings)
                if not ok then return false, err end
            end
        end
        if args.goal ~= nil then
            local ok, err = targets.setGoal(key, args.goal)
            if not ok then return false, err end
            changed = true
        end
        if args.resetBatch then
            local def = t.preset and targets.defByKey(t.name)
            if not def then return false, "该目标没有默认参数" end
            args.batch = cfg.encodePara(def.planet, def.gas)
        end
        if args.batch ~= nil then
            local ok, err = targets.setBatch(key, args.batch)
            if not ok then return false, err end
            t.rate = nil
            changed = true
        end
        if args.enabled ~= nil then
            local ok, err = targets.setEnabled(key, args.enabled and true or false)
            if not ok then return false, err end
            changed = true
        end
        if not changed then return false, "没有可修改的字段" end
        nextPlan = 0
        scheduler.request(t.kind)
        appendLog("[目标] 修改：" .. tostring(t and t.label or key))
        saveConfig()
        return true
    end

    commands["target.resume"] = function(args)
        local t = targets.get(args.key)
        if not t or not t.suspendedUntil then return false, "目标当前未挂起" end
        local untilTime, reason = t.suspendedUntil, t.lastFault
        t.suspendedUntil, t.lastFault, t.retryDue = nil, nil, ctx.now
        if not saveConfig() then
            t.suspendedUntil, t.lastFault, t.retryDue = untilTime, reason, nil
            return false, "无法保存恢复状态"
        end
        nextPlan = 0
        scheduler.request(t.kind)
        appendLog("[恢复] 已解除挂起：" .. t.label)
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

    -- 批量清理保留绑定。单台解除绑定先写入新配置，失败则保持原状。
    commands["devices.forget"] = function(args)
        local addresses = args.addresses
        if type(addresses) ~= "table" or #addresses == 0 then return false, "未选择离线设备" end
        local routes, port = stock.routes(), ports.serialize().address
        local commit
        for _, address in ipairs(addresses) do
            if address == port or address == routes.item or address == routes.fluid or address == routes.supply then
                if state.running or #addresses ~= 1 or args.unbind ~= true then
                    return false, "该设备仍有绑定，须停止调度后单独移除"
                end
                commit = function()
                    local data = collectConfig()
                    if address == port then data.ports.address = nil end
                    for _, role in ipairs({"item","fluid","supply"}) do
                        if routes[role] == address then data.routes[role] = nil end
                    end
                    if not data.routes.item or not data.routes.fluid then data.routes.supply = nil end
                    local saved, err = persistence.saveConfig(data)
                    if not saved then return false, "解除绑定保存失败：" .. tostring(err) end
                    if address == port then ports.load(data.ports) end
                    stock.configure(data.routes, true)
                    scheduler.supply.reset()
                    return true
                end
            end
        end
        local ok, err = devices.forget(addresses, commit)
        if not ok then return false, err end
        for _, address in ipairs(addresses) do ports.forget(address) end
        timers.param, timers.stock = -math.huge, -math.huge
        appendLog("[设备] 已移除 " .. #addresses .. " 条离线记录")
        return true
    end

    commands.rescan = function()
        local res = devices.scan()
        timers.drones, timers.stock = -math.huge, -math.huge
        stock.invalidate()
        scheduler.supply.invalidate()
        for _, rec in ipairs(res.added) do
            if rec.kind == "pump" or rec.kind == "miner" then gtapi.discover(rec) end
        end
        local s = devices.summary()
        appendLog(string.format("[系统] 设备重扫完成：泵%d 矿机%d 转运器%d 屏幕%d",
            s.pumps, s.miners, s.transposers, s.screens))
        return true
    end

    commands["config.set"] = function(args)
        local name = args.name
        if not cfg.isValidTunable(name) then
            return false, "不可配置的参数: " .. tostring(name)
        end
        local ok, parsed = cfg.parseTunable(name, args.value)
        if not ok then return false, tostring(parsed) end
        if (name == "SUPPLY_WARN" and parsed >= CONFIG.SUPPLY_CRITICAL) or
            (name == "SUPPLY_CRITICAL" and parsed <= CONFIG.SUPPLY_WARN) then
            return false, "严重告警时间须大于预警时间"
        end
        local previous = CONFIG[name]
        CONFIG[name] = parsed
        if not saveConfig() then CONFIG[name] = previous; return false, "参数保存失败" end
        appendLog("[配置] " .. tostring(name) .. " = " .. tostring(parsed))
        if name == "PLASMA_SIDE" then
            plasma.reset()
            timers.stock = -math.huge
            scheduler.setPlasma(nil)
        end
        local writeErr = nil
        if name == "PUMP_BATCH" then
            if parsed ~= nil and gtapi.mapped("pump", "batch") then
                local wok, werr = gtapi.setForKind("pump", "batch", parsed)
                if not wok then writeErr = werr end
            end
        end
        nextPlan = 0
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
        end, traceback)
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
                    timers.drones = -math.huge
                    timers.param = ctx.now
                    timers.stock = -math.huge
                    stock.invalidate()
                    scheduler.supply.invalidate()
                end
            elseif name == "component_removed" then
                local rec = devices.onRemoved(a)
                if rec then
                    timers.drones = -math.huge
                    timers.stock = -math.huge
                    stock.invalidate()
                    scheduler.supply.invalidate()
                else
                    devices.scan()
                    timers.drones = -math.huge
                end
            end
            return true
        end, traceback)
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
