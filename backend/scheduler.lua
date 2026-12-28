-- backend/scheduler.lua
-- 单目标切换调度：每侧（泵/矿机）选最缺目标，整组切换生产。
-- 防抖：当前目标未达标时，新目标 ratio 须低于 当前*SWITCH_MARGIN 才切换。
-- 切换为非阻塞状态机 stopping/drone；停机等待超时恢复原生产；无人机缺货放弃切换。
-- 参数写入走 gtapi（新 API + 写后读回）。
local unpack = table.unpack or unpack
local cfg = require("config")
local CONST = cfg.CONST

local function new(env, ctx, devices, gtapi, targets, stock, alerts, log)
    local CONFIG = cfg.CONFIG
    local self = {}
    local sides = {
        fluid = {
            id = "fluid", kind = "pump", label = "流体侧",
            active = nil, switching = nil, machineActive = false, workAllowed = false,
        },
        item = {
            id = "item", kind = "miner", label = "物品侧",
            active = nil, switching = nil, machineActive = false, workAllowed = false,
            droneStock = {},
        },
    }
    local running = false
    local lastStep = -math.huge
    local forceStep = false

    local function writeLog(msg) if log then log(msg) end end

    local function group(side)
        return devices.kindList(side.kind)
    end

    local function liveDevices(side)
        local out = {}
        for _, rec in ipairs(group(side)) do
            if not rec.gone then out[#out + 1] = rec end
        end
        return out
    end

    local function setWork(side, allowed)
        for _, rec in ipairs(liveDevices(side)) do
            devices.safe(rec, "setWorkAllowed", allowed)
        end
        side.workAllowed = allowed and true or false
    end

    local function anyActive(side)
        for _, rec in ipairs(liveDevices(side)) do
            local ok, a = devices.safe(rec, "isMachineActive")
            if ok and a then return true end
        end
        return false
    end

    -- 将 getAllStacks 结果（userdata 或表）规范为 {slot=原始键(0 起), stack=...}
    local function stackEntries(res)
        if res == nil then return {} end
        local stacks = nil
        if type(res) == "table" then
            if type(res.getAll) == "function" then
                local ok, all = pcall(res.getAll, res)
                if not ok then ok, all = pcall(res.getAll) end
                if ok then stacks = all end
            else
                stacks = res
            end
        else
            local ok, all = pcall(function() return res:getAll() end)
            if not ok then ok, all = pcall(function() return res.getAll() end) end
            if ok then stacks = all end
        end
        if type(stacks) ~= "table" then return {} end
        local out = {}
        for k, s in pairs(stacks) do
            if type(s) == "table" and type(s.name) == "string" then
                out[#out + 1] = {slot = tonumber(k) or k, stack = s}
            end
        end
        table.sort(out, function(a, b)
            if type(a.slot) == "number" and type(b.slot) == "number" then return a.slot < b.slot end
            return tostring(a.slot) < tostring(b.slot)
        end)
        return out
    end

    function self.updateRatios()
        for _, t in ipairs(targets.list()) do
            local goal = targets.effective(t)
            t.cur = stock.get(t)
            if goal and goal > 0 then
                t.ratio = t.cur / goal
            else
                t.ratio = nil
            end
        end
    end

    local function lowestOf(kind)
        local best, bestRatio = nil, nil
        for _, t in ipairs(targets.list()) do
            if t.kind == kind and t.ratio ~= nil then
                local goal, para = targets.effective(t)
                if goal and para then
                    if not bestRatio or t.ratio < bestRatio then
                        best, bestRatio = t, t.ratio
                    end
                end
            end
        end
        return best
    end

    function self.refreshDrones()
        local stockMap = {}
        local anyOk = false
        for _, rec in ipairs(devices.kindList("transposer")) do
            if not rec.gone then
                local ok, res = devices.safe(rec, "getAllStacks", CONFIG.SIDE_DRONE)
                if ok then
                    anyOk = true
                    for _, it in ipairs(stackEntries(res)) do
                        local s = it.stack
                        if s.name == CONST.DRONE_ITEM then
                            local level = (tonumber(s.damage) or 0) + 1
                            stockMap[level] = (stockMap[level] or 0) + (tonumber(s.size) or 0)
                        end
                    end
                end
            end
        end
        if anyOk then
            sides.item.droneStock = stockMap
        elseif sides.item.droneStock == nil then
            sides.item.droneStock = {}
        end
    end

    -- 更换无人机：总线现有无人机退回末影箱，再取目标等级 1 个；找不到则失败（绝不乱填等级）
    local function moveDrone(level)
        local live = {}
        for _, rec in ipairs(devices.kindList("transposer")) do
            if not rec.gone then live[#live + 1] = rec end
        end
        if #live == 0 then return false, "无转运器" end
        local slotIdx = nil
        for _, rec in ipairs(live) do
            local ok, res = devices.safe(rec, "getAllStacks", CONFIG.SIDE_DRONE)
            if ok then
                for _, it in ipairs(stackEntries(res)) do
                    local s = it.stack
                    if slotIdx == nil and s.name == CONST.DRONE_ITEM
                        and (tonumber(s.damage) or 0) == level - 1 and (tonumber(s.size) or 0) > 0 then
                        slotIdx = it.slot
                    end
                end
            end
        end
        if slotIdx == nil then
            return false, "末影箱缺少 T" .. tostring(level) .. " 采矿无人机"
        end
        for _, rec in ipairs(live) do
            devices.safe(rec, "transferItem", CONFIG.SIDE_INPUT, CONFIG.SIDE_DRONE)
        end
        local srcSlot = (tonumber(slotIdx) or 0) + 1
        for _, rec in ipairs(live) do
            local ok, moved = devices.safe(rec, "transferItem", CONFIG.SIDE_DRONE, CONFIG.SIDE_INPUT, 1, srcSlot)
            if ok and tonumber(moved) and tonumber(moved) > 0 then
                self.refreshDrones()
                return true
            end
        end
        return false, "无人机转运失败"
    end

    function self.refreshStatus()
        for _, side in pairs(sides) do
            local active = false
            local allowedAny = false
            local anyOk = false
            for _, rec in ipairs(liveDevices(side)) do
                local ok, a = devices.safe(rec, "isMachineActive")
                if ok then
                    anyOk = true
                    if a then active = true end
                end
                local ok2, w = devices.safe(rec, "isWorkAllowed")
                if ok2 then
                    anyOk = true
                    if w then allowedAny = true end
                end
            end
            side.machineActive = active
            if anyOk then side.workAllowed = allowedAny else side.workAllowed = false end
        end
    end

    local function startSwitch(side, target, para, t)
        local level, code = cfg.decodePara(para)
        local phase = "stopping"
        if side.id == "item" and level ~= (side.active and side.active.droneLevel) then
            phase = "drone"
        end
        side.switching = {
            targetKey = target.key, label = target.label, para = para,
            level = level, code = code, phase = phase,
            deadline = t + CONFIG.STOP_TIMEOUT,
        }
        if phase == "stopping" then setWork(side, false) end
        writeLog("[调度] " .. side.label .. " 开始切换 → " .. tostring(target.label)
            .. "（" .. tostring(level) .. "/" .. tostring(code) .. "）")
    end

    local function abortSwitch(side, reason, code, t)
        writeLog("[警告] " .. side.label .. " 切换放弃：" .. tostring(reason))
        code = code or "SWITCH_ABORT"
        if code == "PARAM_WRITE" then
            -- 参数可能已部分写入：禁止工作并清空 active，下一轮重新完整写入
            setWork(side, false)
            side.active = nil
        elseif side.active then
            setWork(side, true)
        end
        local sev = (code == "PARAM_WRITE") and "error" or "warn"
        alerts.raise(code, sev, side.label .. "：" .. tostring(reason), "sched:" .. side.id .. ":" .. code)
        side.switching = nil
    end

    local function finishSwitch(side, t)
        local sw = side.switching
        local target = targets.get(sw.targetKey)
        if not target then
            abortSwitch(side, "目标已删除", "SWITCH_ABORT", t)
            return
        end
        if side.id == "fluid" then
            local okA, errA = gtapi.setForKind("pump", "planet", sw.level)
            local okB, errB = true, nil
            if okA then okB, errB = gtapi.setForKind("pump", "gas", sw.code) end
            if not (okA and okB) then
                abortSwitch(side, "泵参数写入失败: " .. tostring(errA or errB), "PARAM_WRITE", t)
                return
            end
            setWork(side, true)
            side.active = {
                key = target.key, label = target.label, para = sw.para,
                planet = sw.level, gas = sw.code,
            }
            writeLog("[调度] 泵阵列切换至：" .. tostring(target.label)
                .. "（星球" .. tostring(sw.level) .. " 气体" .. tostring(sw.code) .. "）")
        else
            if sw.code ~= (side.active and side.active.program) then
                local okP, errP = gtapi.setForKind("miner", "program", sw.code)
                if not okP then
                    abortSwitch(side, "矿机程序写入失败: " .. tostring(errP), "PARAM_WRITE", t)
                    return
                end
            end
            setWork(side, true)
            side.active = {
                key = target.key, label = target.label, para = sw.para,
                droneLevel = sw.level, program = sw.code,
            }
            writeLog("[调度] 矿机切换至：" .. tostring(target.label)
                .. "（T" .. tostring(sw.level) .. " 无人机 程序" .. tostring(sw.code) .. "）")
        end
        side.switching = nil
    end

    local function tickSide(side, kind, t)
        if #liveDevices(side) == 0 then
            if side.active or side.switching then
                side.active = nil
                side.switching = nil
                writeLog("[警告] " .. side.label .. " 无可用设备，已清除运行状态")
            end
            return
        end
        local sw = side.switching
        if sw then
            if sw.phase == "drone" then
                local ok, err = moveDrone(sw.level)
                if not ok then
                    abortSwitch(side, "无人机缺货: " .. tostring(err), "DRONE_SHORTAGE", t)
                    return
                end
                if sw.code ~= (side.active and side.active.program) then
                    sw.phase = "stopping"
                    sw.deadline = t + CONFIG.STOP_TIMEOUT
                    setWork(side, false)
                else
                    finishSwitch(side, t)
                end
                return
            end
            -- stopping 阶段
            if not anyActive(side) then
                finishSwitch(side, t)
            elseif t > sw.deadline then
                abortSwitch(side, "停机等待超时（" .. tostring(CONFIG.STOP_TIMEOUT) .. "秒），恢复原生产", "SWITCH_TIMEOUT", t)
            end
            return
        end

        local lowest = lowestOf(kind)
        if not lowest then
            if side.active then
                setWork(side, false)
                side.active = nil
                writeLog("[调度] " .. side.label .. " 无参与目标，已停机")
            end
            return
        end
        local goal, para = targets.effective(lowest)
        if not side.active then
            startSwitch(side, lowest, para, t)
            return
        end
        if lowest.key == side.active.key then
            if para ~= side.active.para then
                startSwitch(side, lowest, para, t) -- 同目标参数变更
            end
            return
        end
        local activeTarget = targets.get(side.active.key)
        local activeRatio = activeTarget and activeTarget.ratio or nil
        if activeRatio == nil or activeRatio >= 1 or lowest.ratio < activeRatio * CONFIG.SWITCH_MARGIN then
            startSwitch(side, lowest, para, t)
        end
    end

    function self.tick(t)
        t = tonumber(t) or tonumber(ctx.now) or 0
        self.updateRatios()
        if not running then return end
        if not forceStep and (t - lastStep) < CONFIG.CHECK_INTERVAL then return end
        forceStep = false
        lastStep = t
        tickSide(sides.fluid, "fluid", t)
        tickSide(sides.item, "item", t)
    end

    function self.setRunning(b)
        running = b and true or false
        if running then forceStep = true end
    end

    function self.isRunning() return running end

    function self.stop()
        running = false
        for _, side in pairs(sides) do
            setWork(side, false)
            side.active = nil
            side.switching = nil
        end
        writeLog("[系统] 全部泵/矿机已停机")
    end

    function self.emergencyStop()
        running = false
        for _, side in pairs(sides) do
            setWork(side, false)
            side.active = nil
            side.switching = nil
        end
        alerts.raise("EMERGENCY", "critical", "紧急停机：全部泵/矿机已停止", "emergency")
        writeLog("[紧急] 全部泵与矿机已强制停机")
    end

    function self.snapshot()
        local function swCopy(sw)
            if not sw then return nil end
            return {label = sw.label, phase = sw.phase, deadline = sw.deadline}
        end
        local fluidActive = nil
        if sides.fluid.active then
            local a = sides.fluid.active
            fluidActive = {key = a.key, label = a.label, para = a.para, planet = a.planet, gas = a.gas}
        end
        local itemActive = nil
        if sides.item.active then
            local a = sides.item.active
            itemActive = {key = a.key, label = a.label, para = a.para, droneLevel = a.droneLevel, program = a.program}
        end
        local ds = {}
        for level, n in pairs(sides.item.droneStock or {}) do ds[level] = n end
        return {
            fluid = {
                active = fluidActive,
                switching = swCopy(sides.fluid.switching),
                machineActive = sides.fluid.machineActive and true or false,
                workAllowed = sides.fluid.workAllowed and true or false,
            },
            item = {
                active = itemActive,
                switching = swCopy(sides.item.switching),
                machineActive = sides.item.machineActive and true or false,
                workAllowed = sides.item.workAllowed and true or false,
                droneStock = ds,
            },
        }
    end

    return self
end

return {new = new}
