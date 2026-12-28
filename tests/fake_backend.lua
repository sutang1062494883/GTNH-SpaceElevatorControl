-- tests/fake_backend.lua
-- 按契约 §2.1 返回完整快照纯数据、按 §2.2 记录命令的假后端。
-- 不依赖真实 backend / config / component。

local FakeBackend = {}

local function deepCopy(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, val in pairs(v) do out[deepCopy(k)] = deepCopy(val) end
    return out
end

local function buildTargets()
    local list = {}
    local fluidSamples = {
        { "helium", "氦", 5, 4 },
        { "oil", "石油", 4, 3 },
        { "molten.iron", "熔融铁", 4, 2 },
        { "sulfuricacid", "硫酸", 4, 1 },
        { "lava", "岩浆", 3, 3 },
        { "hydrogen", "氢", 8, 1 },
        { "oxygen", "氧", 7, 4 },
        { "nitrogen", "氮", 7, 3 },
    }
    for i = 1, 18 do
        local fs = fluidSamples[(i - 1) % #fluidSamples + 1]
        local goal = 10000 * i
        local ratio = (i % 7) * 0.17
        list[#list + 1] = {
            key = "fluid:" .. fs[1] .. (i > 8 and ("#" .. i) or ""),
            kind = "fluid",
            label = fs[2] .. (i > 8 and tostring(i) or ""),
            source = i % 3 == 0 and "GUI" or "ME",
            enabled = (i % 6 ~= 0),
            suspended = (i % 11 == 0),
            goal = goal,
            batch = 64 * (i % 4 + 1),
            cur = math.floor(goal * ratio),
            ratio = ratio,
            para = fs[3] * 1000 + fs[4],
            planet = fs[3],
            gas = fs[4],
            droneLevel = nil,
            program = nil,
            delta1h = (i % 2 == 0 and 1 or -1) * (120 + i * 37),
        }
    end
    for j = 1, 8 do
        local i = 18 + j
        local goal = 5000 * j
        list[#list + 1] = {
            key = "item:" .. j,
            kind = "item",
            label = "矿机产物" .. j,
            source = j % 2 == 0 and "GUI" or "ME",
            enabled = (j % 4 ~= 0),
            suspended = false,
            goal = goal,
            batch = 64,
            cur = math.floor(goal * 0.42),
            ratio = 0.42,
            para = (j % 5 + 1) * 1000 + (j % 3),
            planet = nil,
            gas = nil,
            droneLevel = (j % 5 + 1),
            program = (j % 3),
            delta1h = (j % 3 - 1) * 900,
        }
    end
    return list
end

local function buildFixture(opts)
    local targets = buildTargets()
    local alertsList = {
        { id = 101, sev = "critical", code = "PUMP_OFFLINE", msg = "主泵模块离线超过退避窗口", time = 1200, count = 4, acked = false },
        { id = 102, sev = "error", code = "SET_PARAM_VERIFY", msg = "参数写后读回不一致: planet", time = 1210, count = 2, acked = false },
        { id = 103, sev = "warn", code = "DRONE_LOW", msg = "5级无人机库存偏低", time = 1220, count = 7, acked = false },
        { id = 104, sev = "info", code = "RESCAN_OK", msg = "设备热插拔扫描完成", time = 1230, count = 1, acked = true },
    }
    for i = 105, 122 do
        local sevs = { "info", "warn", "error" }
        alertsList[#alertsList + 1] = {
            id = i, sev = sevs[i % 3 + 1], code = "CODE_" .. i,
            msg = "历史告警样本第" .. i .. "条（含中文与符号编码）",
            time = 1000 + i, count = (i % 4) + 1, acked = (i % 2 == 0),
        }
    end
    local banner = opts.noBanner and nil or {
        id = alertsList[1].id, sev = alertsList[1].sev, code = alertsList[1].code,
        msg = alertsList[1].msg, time = alertsList[1].time, count = alertsList[1].count,
    }

    local ov = {}
    local detailPts = {}
    for i = 1, 12 do
        local t = targets[i]
        ov[#ov + 1] = { key = t.key, label = t.label, cur = t.cur, goal = t.goal, delta1h = t.delta1h }
    end
    for k = 1, 30 do
        detailPts[k] = { t = 1234 - (30 - k) * 120, v = 50000 + math.floor(math.sin(k / 3) * 8000) + k * 300 }
    end

    local devicesList = {
        { id = "pump1", kind = "pump", label = "泵模块A-1", address = "aabbccdd-1111-2222-3333-444455556666",
          state = "online", lastError = nil, params = { planet = 5, gas = 4, batch = 64 } },
        { id = "pump2", kind = "pump", label = "泵模块A-2", address = "aabbccdd-aaaa-bbbb-cccc-ddddeeeeffff",
          state = "degraded", lastError = { code = "no_energy", msg = "能量不足，指数退避中", time = 1190, count = 3 },
          params = { planet = 4, gas = 3, batch = 32 } },
        { id = "pump3", kind = "pump", label = "泵模块B-1", address = "11223344-5555-6666-7777-88889999aaaa",
          state = "offline", lastError = { code = "disconnected", msg = "组件连接断开", time = 1180, count = 12 }, params = nil },
        { id = "miner1", kind = "miner", label = "矿机模块1", address = "22334455-6666-7777-8888-9999aaaabbbb",
          state = "online", lastError = nil, params = { planet = 6, program = 2, oc = 5 } },
        { id = "miner2", kind = "miner", label = "矿机模块2", address = "33445566-7777-8888-9999-aaaabbbbcccc",
          state = "online", lastError = nil, params = { planet = 7, program = 1, oc = 3 } },
        { id = "tr1", kind = "transposer", label = "物品转运器", address = "44556677-8888-9999-aaaa-bbbbccccdddd",
          state = "online", lastError = nil, params = nil },
        { id = "mt1", kind = "maintainer", label = "ME 维护器", address = "55667788-9999-aaaa-bbbb-ccccddddeeee",
          state = "online", lastError = nil, params = nil },
        { id = "me1", kind = "me", label = "ME 接口", address = "66778899-aaaa-bbbb-cccc-ddddeeeeffff",
          state = "online", lastError = nil, params = nil },
        { id = "fif1", kind = "fluid_if", label = "流体接口", address = "77889900-bbbb-cccc-dddd-eeeeffffaaaa",
          state = "online", lastError = nil, params = nil },
        { id = "scr1", kind = "screen", label = "T3 触屏", address = "88990011-cccc-dddd-eeee-ffffaaaabbbb",
          state = "online", lastError = nil, params = nil },
    }

    return {
        version = "2.0",
        time = 1234.5,
        running = false,
        devices = {
            summary = { pumps = 3, miners = 2, transposers = 1, maintainers = 1, screens = 1 },
            list = devicesList,
        },
        sides = {
            fluid = {
                active = { key = "helium", label = "氦", para = 5004, planet = 5, gas = 4 },
                switching = opts.fluidSwitching or nil,
                machineActive = true,
                workAllowed = true,
            },
            item = {
                active = { key = "item:1", label = "矿机产物1", para = 1002, droneLevel = 1, program = 2 },
                switching = { label = "精矿等级5", phase = "drone", deadline = 1249.0 },
                machineActive = true,
                workAllowed = true,
                droneStock = { [1] = 12, [2] = 8, [5] = 2 },
            },
        },
        targets = targets,
        alerts = { banner = banner, list = alertsList },
        charts = {
            overview = ov,
            detail = { key = targets[1].key, points = detailPts },
            report = {
                dim = "hour",
                hour = {
                    { key = targets[1].key, label = targets[1].label, points = deepCopy(detailPts) },
                    { key = targets[2].key, label = targets[2].label, points = deepCopy(detailPts) },
                },
                day = {
                    { key = targets[1].key, label = targets[1].label, points = deepCopy(detailPts) },
                },
            },
        },
        logs = {
            "[系统] 启动完成，扫描设备 10 台",
            "[目标] ME 对账完成：12 项目标已同步",
            "[警告] 无人机等级 5 库存仅剩 2 架",
            "[切换] 物品通道进入 drone 阶段",
            "[提示] 定期存档已原子写入 elevator_config.dat",
            "[正常] 例行 tick 完成",
        },
        stats = { uptime = 3600, lastTick = 1230.5, tickErrors = 0, renderErrors = 0 },
        wizard = { needed = opts.wizardNeeded == true, hardwareOK = true, msg = opts.wizardMsg or "检测到泵与矿机模块，确认绑定后即可开始" },
        paramKeys = {
            pump = { "pPlanet", "pGas", "pBatch", "pSpeed" },
            miner = { "mPlanet", "mProgram", "mOC", "mBatch" },
        },
    }
end

function FakeBackend.new(opts)
    opts = opts or {}
    local b = {
        commands = {},
        failCommands = opts.failCommands or {},
        data = buildFixture(opts),
        throwOnCommand = opts.throwOnCommand == true,
    }

    function b.snapshot()
        return deepCopy(b.data)
    end

    function b.command(cmd, args)
        local rec = { cmd = cmd, args = deepCopy(args or {}), seq = #b.commands + 1 }
        b.commands[#b.commands + 1] = rec
        if b.throwOnCommand then error("fake backend throw") end
        local failErr = b.failCommands[cmd]
        if failErr then
            -- 契约：失败 raise 告警
            local al = b.data.alerts.list
            al[#al + 1] = {
                id = 900 + #al, sev = "error", code = "CMD_FAIL", msg = cmd .. ": " .. tostring(failErr),
                time = b.data.time, count = 1, acked = false,
            }
            return false, failErr
        end
        args = args or {}
        if cmd == "start" then
            b.data.running = true
        elseif cmd == "stop" or cmd == "emergency_stop" then
            b.data.running = false
        elseif cmd == "alert.ack" then
            for _, a in ipairs(b.data.alerts.list) do
                if a.id == args.id then a.acked = true end
            end
            if b.data.alerts.banner and b.data.alerts.banner.id == args.id then
                b.data.alerts.banner = nil
            end
        elseif cmd == "alert.ackAll" then
            for _, a in ipairs(b.data.alerts.list) do a.acked = true end
            b.data.alerts.banner = nil
        end
        return true
    end

    -- 测试辅助
    function b:lastCommand(cmd)
        for i = #b.commands, 1, -1 do
            if b.commands[i].cmd == cmd then return b.commands[i] end
        end
        return nil
    end

    function b:commandCount(cmd)
        local n = 0
        for _, c in ipairs(b.commands) do
            if not cmd or c.cmd == cmd then n = n + 1 end
        end
        return n
    end

    function b:clearCommands()
        b.commands = {}
    end

    return b
end

FakeBackend.deepCopy = deepCopy

return FakeBackend
