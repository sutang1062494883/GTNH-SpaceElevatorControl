-- scheduler.lua
-- 单目标切换调度：每侧（流体泵/物品矿机）选最缺目标，整组切换生产
-- 防抖：当前目标未达标时，新目标 ratio 须低于当前*SWITCH_MARGIN 才切换
-- 停机等待为非阻塞状态机，超时恢复原运行状态；无人机缺货时放弃切换并告警
local computer = require("computer")
local cfgModule = require("config")
local CONFIG = cfgModule.CONFIG
local utils = require("utils")
local targets = require("targets")
local stock = require("stock")
local hardware = require("hardware")

local scheduler = {}

-- 每侧状态：active = {key, para, droneLevel, program}；switching = {target, para, phase, deadline}
local sides = {
    fluid = { group = hardware.getPumps, active = nil, switching = nil },
    item  = { group = hardware.getMiners, active = nil, switching = nil },
}

local function log(msg)
    local UI = require("ui_config")
    UI.appendLog(msg)
end

-- 计算所有目标的库存与缺口比例（无论系统是否运行都更新，供 GUI 显示）
function scheduler.updateRatios()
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
    local best, bestRatio
    for _, t in ipairs(targets.list()) do
        if t.kind == kind and t.ratio ~= nil then
            if not bestRatio or t.ratio < bestRatio then
                best, bestRatio = t, t.ratio
            end
        end
    end
    return best
end

local function startSwitch(side, t, para)
    local a, b = utils.decodePara(para)
    side.switching = {
        target = t, para = para,
        planetOrLevel = a, gasOrProgram = b,
        phase = (side == sides.item and a ~= (side.active and side.active.droneLevel)) and "drone" or "stopping",
        deadline = computer.uptime() + CONFIG.STOP_TIMEOUT,
    }
    if side.switching.phase == "stopping" then
        hardware.setWork(side.group(), false)
    end
end

local function finishSwitch(side)
    local sw = side.switching
    local t = sw.target
    if side == sides.fluid then
        hardware.setPumpParams(sw.planetOrLevel, sw.gasOrProgram)
        hardware.setWork(side.group(), true)
        log("[调度] 泵阵列切换至：" .. t.label .. "（星球" .. sw.planetOrLevel .. " 气体" .. sw.gasOrProgram .. "）")
    else
        if sw.gasOrProgram ~= (side.active and side.active.program) then
            hardware.setMinerProgram(sw.gasOrProgram)
        end
        hardware.setWork(side.group(), true)
        log("[调度] 矿机切换至：" .. t.label .. "（T" .. sw.planetOrLevel .. "无人机 程序" .. sw.gasOrProgram .. "）")
    end
    side.active = {
        key = t.key, para = sw.para,
        droneLevel = sw.planetOrLevel, program = sw.gasOrProgram,
    }
    side.switching = nil
end

local function abortSwitch(side, reason)
    log("[警告] 切换放弃：" .. reason)
    if side.active then
        hardware.setWork(side.group(), true)  -- 恢复原生产
    end
    side.switching = nil
end

local function tickSide(side, kind)
    -- 处理进行中的切换
    local sw = side.switching
    if sw then
        if sw.phase == "drone" then
            local ok, err = hardware.moveDrone(sw.planetOrLevel)
            if not ok then
                abortSwitch(side, err)
                return
            end
            if sw.gasOrProgram ~= (side.active and side.active.program) then
                sw.phase = "stopping"
                sw.deadline = computer.uptime() + CONFIG.STOP_TIMEOUT
                hardware.setWork(side.group(), false)
            else
                finishSwitch(side)
            end
            return
        end
        -- stopping 阶段
        if not hardware.anyActive(side.group()) then
            finishSwitch(side)
        elseif computer.uptime() > sw.deadline then
            abortSwitch(side, "停机等待超时（" .. CONFIG.STOP_TIMEOUT .. "秒），恢复原生产")
        end
        return
    end

    local lowest = lowestOf(kind)
    if not lowest then
        if side.active then
            hardware.setWork(side.group(), false)
            side.active = nil
            log("[调度] " .. (kind == "fluid" and "流体" or "物品") .. "侧无参与目标，已停机")
        end
        return
    end

    local goal, para = targets.effective(lowest)
    if not side.active then
        startSwitch(side, lowest, para)
        return
    end
    if lowest.key == side.active.key then
        if para ~= side.active.para then
            startSwitch(side, lowest, para)  -- 同目标参数变更（ME 改了 batch）
        end
        return
    end
    local activeTarget = targets.get(side.active.key)
    local activeRatio = activeTarget and activeTarget.ratio or nil
    if activeRatio == nil or activeRatio >= 1
        or lowest.ratio < activeRatio * CONFIG.SWITCH_MARGIN then
        startSwitch(side, lowest, para)
    end
end

function scheduler.tick()
    scheduler.updateRatios()
    if not CONFIG.SYSTEM_RUNNING then return end
    tickSide(sides.fluid, "fluid")
    tickSide(sides.item, "item")
end

function scheduler.stop()
    for _, side in pairs(sides) do
        hardware.setWork(side.group(), false)
        side.active = nil
        side.switching = nil
    end
end

function scheduler.emergencyStop()
    CONFIG.SYSTEM_RUNNING = false
    scheduler.stop()
    log("[紧急] 全部泵与矿机已强制停机")
end

function scheduler.getActive()
    return {
        fluid = sides.fluid.active,
        item = sides.item.active,
        fluidSwitching = sides.fluid.switching ~= nil,
        itemSwitching = sides.item.switching ~= nil,
    }
end

return scheduler
