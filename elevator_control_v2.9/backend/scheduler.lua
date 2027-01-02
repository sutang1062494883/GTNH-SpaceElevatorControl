-- backend/scheduler.lua
local cfg = require("config")
local CONST = cfg.CONST
local Inventory = require("backend/inventory")
local Mining = require("mining")
local Binding = require("binding")
local Watchdog = require("watchdog")

local function new(env, ctx, devices, gtapi, targets, stock, alerts, log)
    local CONFIG = cfg.CONFIG
    local self = {}
    local fluid = {kind = "pump", label = "流体侧", machineActive = false, workAllowed = false}
    local item = {kind = "miner", label = "物品侧", machineActive = false, workAllowed = false, droneStock = {}}
    local sides = {fluid = fluid, item = item}
    local running = false
    local lastStep = -math.huge
    local forceStep = false
    local topology, stateDirty
    local monitor = Watchdog.new(devices, alerts, log)
    local supply = require("backend/consumables").new(ctx, stock, devices, alerts, log)
    self.supply = supply
    function self.supplySnapshot() return supply.snapshot(item.active or item.switching) end

    local function writeLog(msg) if log then log(msg) end end

    local function liveDevices(kind)
        local out = {}
        for _, rec in ipairs(devices.kindList(kind)) do
            if not rec.gone then out[#out + 1] = rec end
        end
        return out
    end

    local function setWork(side, allowed, guard)
        if not allowed then monitor.stop(side, ctx.now) end
        local failure, failedDevice
        local live = liveDevices(side.kind)
        if guard and #live == 0 then return false, "启动前矿机已离线" end
        for _, rec in ipairs(live) do
            if guard then
                local valid, reason = guard()
                if not valid then return false, reason end
            end
            local ok, result, err = devices.safe(rec, "setWorkAllowed", allowed)
            if not allowed and not ok and rec.proxy then
                -- 读参异常触发退避时，禁用指令仍须立即尝试。
                ok, result, err = devices.safe(rec.proxy, "setWorkAllowed", false)
            end
            if not ok or result == false or err then
                failedDevice = failedDevice or rec
                failure = failure or (rec.label .. " 切换工作许可失败: " .. tostring(err or result))
                if allowed and side == item then break end
            end
        end
        side.workAllowed = allowed and not failure
        return not failure, failure, failedDevice
    end

    local function effective(t)
        if t and t.kind == "item" and (t.review or type(t.batch) ~= "number" or type(t.goal) ~= "number") then return end
        return targets.effective(t)
    end

    function self.updateRatios()
        local replan = false
        for _, t in ipairs(targets.list()) do
            if monitor.expire(t, ctx.now) then sides[t.kind].wake, stateDirty = true, true end
            local amount, reason = stock.get(t)
            t.cur, t.stockError = amount or 0, reason
            t.rawCur, t.limitError, t.capped = nil, nil, false
            if t.kind == "item" then
                local ore = Mining.items[Mining.index(t.oreKey)]
                local limited = (t.rawLimit or 0) > 0
                if ore then
                    local raw, err = stock.getItem(ore[2], ore[3])
                    t.rawCur = raw
                    if limited then
                        t.limitError = err
                        t.capped = raw ~= nil and raw >= t.rawLimit
                    end
                elseif limited then
                    t.limitError = "请先绑定采矿产物"
                end
            end
            if targets.updateDemand(t) then
                if not t.suspendedUntil then monitor.reset(t) end
                sides[t.kind].wake, stateDirty = true, true
                if t.kind == "item" then
                    replan = true
                    if t.holding then t.planError = nil end
                end
                if running then
                    writeLog("[库存] " .. t.label .. (t.holding and " 达标，暂停补充" or " 恢复参与调度"))
                end
            end
            t.ratio = t.enabled and t.goal > 0 and not t.stockError and t.cur / t.goal or nil
        end
        return replan
    end

    local function prefer(t, best)
        if not best then return true end
        if t.retryDue or best.retryDue then return (t.retryDue or math.huge) < (best.retryDue or math.huge) end
        return t.ratio < best.ratio
    end

    local function lowestOf(kind)
        local best
        for _, t in ipairs(targets.list()) do
            if t.kind == kind and t.ratio and effective(t) and prefer(t, best) then best = t end
        end
        return best
    end

    local function retry(side, target, reason, rec, code, since)
        if side == item then supply.forget() end
        monitor.failed(side, target, ctx.now, reason, rec, code, since)
        if target.suspendedUntil then stateDirty = true end
        local ok, err = setWork(side, false)
        if not ok then alerts.raise("STOP_FAILED", "critical", err, "stop:" .. side.kind) end
        side.retryStop, side.active, side.switching = not ok, nil, nil
    end

    local function stopped(group, sw)
        local pending
        if sw then sw.deadline = sw.start + CONFIG.STOP_TIMEOUT end
        for _, rec in ipairs(group) do
            local ok, allowed = devices.safe(rec, "isWorkAllowed")
            if not ok or allowed ~= false then return false, rec.label .. " 未确认禁用", rec end
            local read, active = devices.safe(rec, "isMachineActive")
            if not read or type(active) ~= "boolean" then return false, rec.label .. " 无法确认停机", rec end
            if active then pending = rec end
        end
        if pending and sw then sw.deadline = sw.start + Watchdog.stopTimeout(true, false) end
        return not pending, nil, pending
    end

    local function tickFluid(t)
        local pumps = liveDevices("pump")
        if #pumps == 0 then
            if fluid.active or fluid.switching then
                fluid.active, fluid.switching, fluid.watch = nil, nil, nil
                writeLog("[警告] 流体侧无可用设备，已清除运行状态")
            end
            return
        end
        if fluid.retryStop then
            fluid.retryStop = not setWork(fluid, false)
            if fluid.retryStop then return end
        end
        local sw = fluid.switching
        if sw then
            local target = targets.get(sw.targetKey)
            local goal, para = targets.effective(target)
            if not goal or para ~= sw.para then
                fluid.retryStop = not setWork(fluid, false)
                fluid.switching, fluid.active = nil, nil
                writeLog("[调度] 目标已变更，取消切换：" .. sw.label)
                if fluid.retryStop then return end
            else
                local ready, reason, rec = stopped(pumps, sw)
                if not ready then
                    if t >= sw.deadline then
                        retry(fluid, target, reason or "切换前停机超时", rec, "STOP_TIMEOUT", sw.start)
                    end
                    return
                end
                local ok, err = gtapi.setForKind("pump", "planet", sw.level)
                if ok then ok, err = gtapi.setForKind("pump", "gas", sw.code) end
                if not ok then return retry(fluid, target, "泵参数写入失败：" .. tostring(err), nil, "PARAM_WRITE", sw.start) end
                local failedDevice
                ok, err, failedDevice = setWork(fluid, true)
                if not ok then return retry(fluid, target, tostring(err), failedDevice, "START_FAILED", sw.start) end
                monitor.start(fluid, target, t)
                fluid.switching = nil
                fluid.active = {key = target.key, label = target.label, para = para, planet = sw.level, gas = sw.code}
                writeLog("[调度] 泵阵列切换至：" .. tostring(target.label)
                    .. "（星球" .. tostring(sw.level) .. " 气体" .. tostring(sw.code) .. "）")
                return
            end
        end
        local lowest = lowestOf("fluid")
        local active = fluid.active
        if not lowest then
            if active or fluid.workAllowed or fluid.checkStop then
                local ok, err = setWork(fluid, false)
                fluid.retryStop, fluid.active = not ok, nil
                if not ok then alerts.raise("STOP_FAILED", "critical", err, "stop:pump") end
            end
            return
        end
        local _, para = targets.effective(lowest)
        if active then
            if active.key == lowest.key then
                if active.para == para then return end
            else
                local current = targets.get(active.key)
                local ratio = effective(current) and current.ratio
                if not lowest.retryDue and ratio and ratio < 1 and lowest.ratio >= ratio * CONFIG.SWITCH_MARGIN then return end
            end
        end
        local level, code = cfg.decodePara(para)
        fluid.switching = {start = t, key = lowest.key, targetKey = lowest.key, label = lowest.label, para = para,
            level = level, code = code, phase = "stopping", deadline = t + CONFIG.STOP_TIMEOUT}
        fluid.retryStop = not setWork(fluid, false)
        writeLog("[调度] 流体侧开始切换 → " .. tostring(lowest.label))
    end

    local function droneLevel(stack)
        if type(stack) ~= "table" or stack.name ~= CONST.DRONE_ITEM then return nil end
        local damage, count = tonumber(stack.damage), tonumber(stack.size)
        if damage and damage % 1 == 0 and damage >= 0 and damage < 13
            and count and count % 1 == 0 and count > 0 then return damage + 1, count end
    end

    local function scan(rec, side)
        local slots, err, info = Inventory.read(devices, rec, side)
        if not slots then return nil, err end
        local inv = {counts = {}, drones = {}, total = 0, method = info.method, reason = info.reason, size = info.size}
        for slot = 1, info.size do
            local s = slots[slot]
            if s and s.name == CONST.DRONE_ITEM then
                local level, size = droneLevel(s)
                if not level then return nil, "第 " .. slot .. " 格无人机等级或数量无效" end
                inv.counts[level] = (inv.counts[level] or 0) + size
                inv.total = inv.total + size
                inv.drones[#inv.drones + 1] = {level = level, size = size, slot = slot, label = s.label or s.name}
            end
        end
        return inv
    end

    function self.refreshDrones()
        local stockMap, usable, details = {}, {}, {}
        for level = 1, 13 do usable[level] = 1 end
        local transposers = liveDevices("transposer")
        local chestCount, busCount = 0, 0
        for _, rec in ipairs(transposers) do
            local chest, chestErr = scan(rec, CONFIG.SIDE_DRONE)
            local bus, busErr = scan(rec, CONFIG.SIDE_INPUT)
            details[rec.address] = {chest = chest, bus = bus, chestError = chestErr, busError = busErr}
            if bus then busCount = busCount + 1 end
            if chest then
                chestCount = chestCount + 1
                for level, count in pairs(chest.counts) do
                    stockMap[level] = (stockMap[level] or 0) + count
                end
            end
            for level = 1, 13 do
                if not (chest and chest.counts[level]) and not (bus and bus.counts[level]) then usable[level] = nil end
            end
        end
        item.droneStock, item.usableDrones = stockMap, usable
        item.droneKnown = chestCount > 0 and chestCount == #transposers
        item.droneReads = {chests = chestCount, buses = busCount, total = #transposers, details = details}
    end

    local function sourceMatches(rec, side, drone)
        if rec.proxy and rec.proxy.getStackInSlot then
            local ok, s = devices.safe(rec, "getStackInSlot", side, drone.slot)
            local level, size = droneLevel(s)
            return ok and level == drone.level and size == drone.size
        end
        local source = scan(rec, side)
        if not source then return false end
        for _, d in ipairs(source.drones) do
            if d.slot == drone.slot then return d.level == drone.level and d.size == drone.size end
        end
        return false
    end

    local function transfer(rec, from, to, drone, count, source, dest, guard)
        if not sourceMatches(rec, from, drone) then return nil, "无人机源槽已变化" end
        local valid, reason = guard()
        if not valid then return nil, reason end
        item.dronesChanged = true
        local ok, moved, err = devices.safe(rec, "transferItem", from, to, count, drone.slot)
        if not ok or tonumber(moved) ~= count then return nil, "转运数量异常: " .. tostring(err or moved) end
        local src, srcErr = scan(rec, from)
        local dst, dstErr = scan(rec, to)
        if not src or not dst then return nil, srcErr or dstErr end
        local level = drone.level
        if (src.counts[level] or 0) ~= source.counts[level] - count
            or (dst.counts[level] or 0) ~= (dest.counts[level] or 0) + count then
            return nil, "T" .. level .. " 转运后库存校验失败"
        end
        return src, dst
    end

    local function onlyLevel(bus, level)
        return next(bus.counts) == level and next(bus.counts, level) == nil
    end

    local function prepareBus(rec, level, guard)
        local up, down = CONFIG.SIDE_INPUT, CONFIG.SIDE_DRONE
        local bus, err = scan(rec, up)
        if not bus then return false, "输入总线: " .. err end
        if onlyLevel(bus, level) then return true end
        local chest, chestErr = scan(rec, down)
        if not chest then return false, "末影箱: " .. chestErr end
        if not bus.counts[level] and not chest.counts[level] then
            return false, "末影箱缺少 T" .. level .. " 采矿无人机", "DRONE_SHORTAGE"
        end
        -- 总线可能会压缩槽位；每次都从转运后重扫的表重新选源槽。
        for _ = 1, #bus.drones do
            local old
            for _, d in ipairs(bus.drones) do
                if d.level ~= level then old = d; break end
            end
            if not old then break end
            bus, chest = transfer(rec, up, down, old, old.size, bus, chest, guard)
            if not bus then return false, chest end
        end
        if not next(bus.counts) then
            local wanted
            for _, d in ipairs(chest.drones) do
                if d.level == level then wanted = d; break end
            end
            if not wanted then return false, "末影箱 T" .. level .. " 已用尽", "DRONE_SHORTAGE" end
            chest, bus = transfer(rec, down, up, wanted, 1, chest, bus, guard)
            if not chest then return false, bus end
        end
        if not onlyLevel(bus, level) then return false, "输入总线无人机等级不符" end
        return true
    end

    local function stopMiners()
        supply.forget()
        local ok, err = setWork(item, false)
        item.active, item.switching = nil, nil
        item.retryStop = not ok
        if not ok then alerts.raise("MINER_STOP", "critical", err, "sched:item:stop") end
        return ok
    end

    local function failMiners(code, reason, rec)
        local task = item.switching or item.active
        local target = task and targets.get(task.key)
        if target and effective(target) and code ~= "DRONE_TOPOLOGY" and code ~= "MINER_TARGET" and code ~= "MINER_ERROR" then
            return retry(item, target, reason, rec, code, task.start or ctx.now)
        end
        stopMiners()
        writeLog("[警告] 物品侧保持停机，等待重试：" .. reason)
        alerts.raise(code, code == "DRONE_SHORTAGE" and "warn" or "error",
            "物品侧：" .. reason, "sched:item:" .. code)
    end

    local function verify(miners, transposers, target, enabled)
        if not enabled then
            local ready, reason = stopped(miners)
            if not ready then return false, reason or "准备期间矿机意外启动" end
        end
        for _, rec in ipairs(miners) do
            local valid, err = gtapi.minerParams(rec, target.distance, false)
            if not valid then return false, rec.label .. " " .. tostring(err) end
        end
        for _, rec in ipairs(transposers) do
            local bus, err = scan(rec, CONFIG.SIDE_INPUT)
            if not bus or not onlyLevel(bus, target.droneLevel) then
                return false, rec.label .. " " .. (err or "输入总线无人机等级不符")
            end
        end
        return true
    end

    local function miningSettings(miners)
        return Mining.settings(CONFIG, miners, item.plasma)
    end

    function self.setPlasma(value) item.plasma = value end

    local function matchingParams(target, level, distance)
        return (target.droneLevel == nil or target.droneLevel == level)
            and (target.distance == nil or target.distance == distance)
    end

    local function miningPlan(target, settings)
        if target.review then return false, "请先确认无人机与采矿距离" end
        local valid, why = Binding.check(target, target.oreKey, target.explicit)
        if not valid then return false, why end
        local ok, plan = Mining.validate(target.oreKey, target.batch, settings)
        if not ok then return false, plan end
        if not matchingParams(target, plan.drone, plan.distance) then return false, "无人机等级或距离与参数编码不符" end
        return true, plan
    end

    local rejected = setmetatable({}, {__mode = "k"})
    local function lowestItem(settings, miners)
        local best, plan, original, originalPlan
        local tracked = item.active or item.switching
        if tracked and not effective(targets.get(tracked.key)) then
            supply.forget()
            tracked = nil
        end
        for _, target in ipairs(targets.list()) do
            if target.kind == "item" and target.enabled and type(target.goal) == "number" and target.goal > 0
                and effective(target) then
                local ok, result = miningPlan(target, settings)
                if ok then
                    rejected[target] = nil
                    if supply.waiting(target.key) then
                        original, originalPlan = target, result
                    elseif target.ratio and prefer(target, best) and supply.allow(target, tracked) then
                        local available = item.droneKnown and (item.usableDrones[result.drone] or 0) > 0
                        if available or not supply.due() then
                            best, plan = target, result
                        end
                    end
                elseif rejected[target] ~= result then
                    rejected[target] = result
                    local msg = "跳过采矿目标 " .. tostring(target.label) .. "：" .. result
                    alerts.raise("MINER_TARGET", "error", msg, "sched:item:target:" .. target.key)
                    writeLog("[警告] " .. msg)
                end
            end
        end
        return supply.choose(best, plan, original, originalPlan, miners)
    end

    local function unchanged(tracked, target)
        if not target or target.kind ~= "item" or target.key ~= tracked.key or target.oreKey ~= tracked.oreKey then return false end
        local _, para = effective(target)
        return para == tracked.para and matchingParams(target, tracked.droneLevel, tracked.distance)
    end

    local function minerSignature(miners, transposers)
        local signature = {CONFIG.MINER_PARALLELS, CONFIG.MINER_COMPUTE}
        for _, rec in ipairs(miners) do signature[#signature + 1] = rec.address .. "@" .. tostring(rec.tier) end
        signature[#signature + 1] = "/"
        for _, rec in ipairs(transposers) do signature[#signature + 1] = rec.address end
        return table.concat(signature, ":")
    end

    local function tickMiners(t, miners, transposers, changed, topologyChanged)
        if #miners == 0 then
            supply.forget()
            item.switching, item.active, item.workAllowed, item.watch = nil, nil, false, nil
            return
        end
        local target, plan = lowestItem(miningSettings(miners), miners)
        if not target then
            if changed or item.active or item.switching or item.workAllowed or item.retryStop then stopMiners() end
            return
        end
        if #transposers ~= #miners then
            return failMiners("DRONE_TOPOLOGY", "矿机 " .. #miners .. " 台，转运器 " .. #transposers .. " 台，需要一机一台")
        end
        local para, level, distance = plan.batch, plan.drone, plan.distance
        local sw = item.switching
        local current = sw or item.active
        -- 同一矿物、同一组物理参数可直接接续另一个库存目标，不动无人机和许可。
        if not topologyChanged and not item.retryStop and current and current.key ~= target.key
            and current.oreKey == target.oreKey and current.para == para
            and matchingParams(target, current.droneLevel, current.distance) then
            local old = current.key
            current.key, current.label, current.sample = target.key, target.label, nil
            if item.watch then item.watch.key = target.key end
            supply.retarget(old, target)
            writeLog("[调度] 沿用当前采矿参数，监控 " .. target.label)
            changed = false
        end
        if changed or not current or not unchanged(current, target) then
            if not stopMiners() then return end
            item.switching = {start = t, key = target.key, label = target.label, oreKey = target.oreKey, para = para,
                droneLevel = level, distance = distance, phase = "stopping", deadline = t + CONFIG.STOP_TIMEOUT}
            writeLog("[调度] 物品侧开始切换 → " .. tostring(target.label) .. "（T" .. level .. " 距离" .. distance .. "）")
            return
        end
        current.label = target.label
        if item.active then
            local ok, err = verify(miners, transposers, item.active, true)
            if not ok then failMiners("MINER_VERIFY", err) end
            return
        end
        local ready, reason, pending = stopped(miners, sw)
        if not ready then
            if t >= sw.deadline then failMiners("SWITCH_TIMEOUT", reason or "停机等待超时", pending) end
            return
        end
        local function guard()
            local actual = targets.get(sw.key)
            if not running or item.switching ~= sw or not unchanged(sw, actual) then
                return false, tostring(sw.label) .. " 的目标、绑定或参数已变更，取消切换"
            end
            local live = liveDevices("miner")
            if topology ~= minerSignature(live, liveDevices("transposer")) then
                return false, "设备或采矿配置已变更，取消切换"
            end
            return miningPlan(actual, miningSettings(live))
        end
        -- OC 无法从地址推断物理配对；所有总线及矿机均通过复检才允许整组启动。
        for _, rec in ipairs(transposers) do
            local ok, err, code = prepareBus(rec, level, guard)
            if not ok then return failMiners(code or "DRONE_TRANSFER", rec.label .. " " .. tostring(err), rec) end
        end
        for _, rec in ipairs(miners) do
            local valid, reason = guard()
            if not valid then return failMiners("MINER_TARGET", reason) end
            local ok, err = gtapi.minerParams(rec, distance, true)
            if not ok then return failMiners("PARAM_WRITE", rec.label .. " " .. tostring(err), rec) end
        end
        local valid, err = verify(miners, transposers, sw, false)
        if not valid then return failMiners("MINER_VERIFY", err) end
        local ok, startErr, failedDevice = setWork(item, true, guard)
        if not ok then return failMiners("MINER_START", startErr, failedDevice) end
        monitor.start(item, target, t)
        item.active = {start = t, key = sw.key, label = sw.label, oreKey = sw.oreKey, para = para, droneLevel = level, distance = distance}
        item.switching = nil
        writeLog("[调度] 矿机切换至：" .. tostring(target.label) .. "（T" .. level .. " 距离" .. distance .. "）")
    end

    local function restartOne(side, target, rec, allowed)
        if allowed then
            if not running or side.switching or not side.active or side.active.key ~= target.key then return false, "目标已切换" end
            local _, para = effective(target)
            if para ~= side.active.para then return false, "目标参数已改变" end
            local ok, why
            if side == fluid then
                ok, why = gtapi.setValue(rec, "planet", side.active.planet)
                if ok then ok, why = gtapi.setValue(rec, "gas", side.active.gas) end
            else
                local miners, transposers = liveDevices("miner"), liveDevices("transposer")
                if topology ~= minerSignature(miners, transposers) or not unchanged(side.active, target) then return false, "矿机配置已变更" end
                ok, why = miningPlan(target, miningSettings(miners))
                if ok then ok, why = gtapi.minerParams(rec, side.active.distance, true) end
                if ok then ok, why = verify(miners, transposers, side.active, true) end
            end
            if not ok then return false, tostring(why or "参数复检失败") end
        end
        local ok, result, why = devices.safe(rec, "setWorkAllowed", allowed)
        if not ok or result == false or why then return false, tostring(why or result or "工作许可写入失败") end
        return true
    end

    function self.statusDue(now)
        for _, side in pairs(sides) do
            local watch = side.watch
            if watch and not watch.checked and now - watch.start >= CONFIG.START_TIMEOUT then return true end
        end
        return false
    end

    -- 净库存不涨也可能是正在消耗。只告警，不打断生产或更改目标。
    local function checkOutput(task, target, now)
        if not task then return end
        if not target or not item.machineActive or not item.workAllowed or target.stockError
            or target.cur >= target.goal or task.oreKey ~= target.oreKey then
            task.sample = nil
            return
        end
        local sample = task.sample
        if not sample or sample.count < target.cur or now - sample.time > CONFIG.STATUS_REFRESH_INTERVAL * 3 then
            task.sample = {count=target.cur, since=now, time=now}
            return
        end
        sample.time, sample.count = now, target.cur
        if not sample.warned and now - sample.since >= 600 then
            sample.warned = true
            local ore = Mining.items[Mining.index(target.oreKey)]
            local msg = target.label .. " 库存连续 10 分钟未增长，正在开采 " .. ore[1]
                .. "，请检查加工路线、输出与消耗"
            alerts.raise("MINING_NO_GROWTH", "warn", msg, "growth:" .. target.key)
            writeLog("[警告] " .. msg)
        end
    end

    function self.refreshStatus()
        for _, side in pairs(sides) do
            local watch = side.watch
            if watch and ctx.now - watch.start >= CONFIG.START_TIMEOUT then watch.checked = true end
            local target = running and not side.switching and side.active and targets.get(side.active.key)
            if target then
                local _, para = effective(target)
                if para ~= side.active.para then target = nil end
            end
            local fault, since = monitor.poll(side, liveDevices(side.kind), target, ctx.now, function(rec, allowed)
                return restartOne(side, target, rec, allowed)
            end, side == item and supply or nil)
            if fault then retry(side, target, fault.reason, fault.rec, fault.code, since) end
            if side == item then checkOutput(item.active, target, ctx.now) end
        end
    end

    function self.tick(t, planMining)
        t = tonumber(t) or tonumber(ctx.now) or 0
        local replan = self.updateRatios()
        if planMining then planMining(t, replan) end
        if not running then
            if fluid.retryStop then fluid.retryStop = not setWork(fluid, false) end
            if item.retryStop then stopMiners() end
            return
        end
        monitor.probe(fluid, t)
        monitor.probe(item, t)
        local miners, transposers = liveDevices("miner"), liveDevices("transposer")
        local current = minerSignature(miners, transposers)
        local topologyChanged = topology ~= current
        local changed = topologyChanged
        topology = current
        local due = forceStep or (t - lastStep) >= CONFIG.CHECK_INTERVAL
        if due then forceStep, lastStep = false, t end
        local fluidTask = fluid.switching or fluid.active
        local fluidTarget = fluidTask and targets.get(fluidTask.key)
        local _, fluidPara = effective(fluidTarget)
        local function pending(side)
            local sw = side.switching
            return sw and t >= math.min(sw.deadline, sw.start + CONFIG.STATUS_REFRESH_INTERVAL)
        end
        if due or fluid.wake or fluid.retryStop or pending(fluid) or (fluidTask and fluidTask.para ~= fluidPara) then
            fluid.wake = false
            tickFluid(t)
            fluid.checkStop = false
        end
        if supply.update(targets) or supply.due() then item.wake = true end
        local tracked = item.active or item.switching
        if tracked then
            local target = targets.get(tracked.key)
            if not unchanged(tracked, target) then changed = true end
            if target and target.oreKey ~= tracked.oreKey then
                alerts.raise("MINER_TARGET", "warn", tostring(tracked.label) .. " 的采矿绑定已变更，取消原任务",
                    "sched:item:target:" .. tracked.key)
            end
        end
        if due or changed or item.retryStop or item.wake or pending(item) then
            item.wake = false
            local ok, err = pcall(tickMiners, t, miners, transposers, changed, topologyChanged)
            if not ok then failMiners("MINER_ERROR", tostring(err)) end
            if item.dronesChanged then
                item.dronesChanged = false
                self.refreshDrones()
            end
        end
    end

    function self.probing()
        for _, side in pairs(sides) do
            if side.watch then
                for _, node in pairs(side.watch.nodes) do if node.probeAt then return true end end
            end
        end
        return false
    end

    function self.stateChanged()
        local changed = stateDirty
        stateDirty = false
        return changed
    end

    function self.request(kind) sides[kind].wake = true end

    function self.setRunning(b)
        running = b and true or false
        if running then forceStep, fluid.checkStop, topology = true, true, nil end
    end

    function self.isRunning() return running end

    function self.stop()
        running = false
        supply.reset()
        fluid.retryStop = not setWork(fluid, false)
        fluid.active, fluid.switching = nil, nil
        stopMiners()
        for _, target in ipairs(targets.list()) do
            if not target.suspendedUntil then monitor.reset(target) end
        end
        fluid.wake, item.wake = false, false
        writeLog("[系统] 已请求全部泵/矿机停机")
    end

    function self.emergencyStop()
        self.stop()
        alerts.raise("EMERGENCY", "critical", "紧急停机：已请求全部泵/矿机停止", "emergency")
        writeLog("[紧急] 已请求全部泵与矿机强制停机")
    end

    function self.snapshot()
        local function sideCopy(side)
            local sw = side.switching
            return {
                active = cfg.clone(side.active), plasma = cfg.clone(side.plasma),
                activeCount = side.activeCount or 0, total = side.total or 0, faults = side.faults or 0,
                switching = sw and {label = sw.label, phase = sw.phase, deadline = sw.deadline},
                machineActive = side.machineActive and true or false,
                workAllowed = side.workAllowed and true or false,
            }
        end
        local itemSnap = sideCopy(item)
        itemSnap.droneStock = cfg.clone(item.droneStock)
        itemSnap.usableDrones = cfg.clone(item.usableDrones)
        itemSnap.droneKnown = item.droneKnown == true
        itemSnap.droneReads = item.droneReads
        return {fluid = sideCopy(fluid), item = itemSnap}
    end

    return self
end

return {new = new}
