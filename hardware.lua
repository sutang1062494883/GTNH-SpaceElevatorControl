-- hardware.lua
-- 设备扫描与硬件操作：泵模块、矿机模块、转运器、级别维护器
local component = require("component")
local computer = require("computer")
local cfgModule = require("config")
local CONFIG = cfgModule.CONFIG
local CONST = cfgModule.CONST

local hardware = {}

local pumps, miners, transposers, maintainers = {}, {}, {}, {}
local lastScan = 0
local scanResult = { pumps = 0, miners = 0, transposers = 0, maintainers = 0 }

local function listProxies(compType)
    local out = {}
    local ok, iter = pcall(component.list, compType)
    if ok and iter then
        for address in iter do
            local okP, proxy = pcall(component.proxy, address)
            if okP and proxy then table.insert(out, proxy) end
        end
    end
    return out
end

function hardware.scan()
    pumps, miners = {}, {}
    for _, proxy in ipairs(listProxies("gt_machine")) do
        local ok, name = pcall(proxy.getName)
        if ok and type(name) == "string" then
            if name:find("projectmodulepump") then
                table.insert(pumps, proxy)
            elseif name:find("projectmoduleminer") then
                table.insert(miners, proxy)
            end
        end
    end
    transposers = listProxies("transposer")
    maintainers = listProxies("level_maintainer")
    scanResult = {
        pumps = #pumps, miners = #miners,
        transposers = #transposers, maintainers = #maintainers,
    }
    lastScan = computer.uptime()
    return scanResult
end

function hardware.rescanIfDue()
    if computer.uptime() - lastScan >= CONFIG.RESCAN_INTERVAL then
        return hardware.scan()
    end
    return nil
end

function hardware.getPumps() return pumps end
function hardware.getMiners() return miners end
function hardware.getTransposers() return transposers end
function hardware.getMaintainers() return maintainers end
function hardware.getScanResult() return scanResult end

function hardware.setWork(machines, allowed)
    for _, m in ipairs(machines) do pcall(m.setWorkAllowed, allowed) end
end

function hardware.anyActive(machines)
    for _, m in ipairs(machines) do
        local ok, active = pcall(m.isMachineActive)
        if ok and active then return true end
    end
    return false
end

-- 泵参数：全部配方槽写入 星球/气体（沿用 setParameters 索引式接口）
function hardware.setPumpParams(planet, gas)
    local okAll = true
    for _, pump in ipairs(pumps) do
        for _, slot in ipairs(CONST.PUMP_SLOTS) do
            local ok1 = pcall(pump.setParameters, slot, 0, planet)
            local ok2 = pcall(pump.setParameters, slot, 1, gas)
            okAll = okAll and ok1 and ok2
        end
    end
    return okAll
end

function hardware.setPumpBatch(batch)
    if not batch then return true end
    for _, pump in ipairs(pumps) do pcall(pump.setParameters, 9, 1, batch) end
    return true
end

function hardware.setMinerProgram(program)
    for _, m in ipairs(miners) do pcall(m.setParameters, 0, 0, program) end
    return true
end

function hardware.setMinerOC(oc)
    if not oc then return true end
    for _, m in ipairs(miners) do pcall(m.setParameters, 1, 0, oc) end
    return true
end

-- 在末影箱中查找指定等级无人机（damage = 等级-1）
function hardware.findDrone(level)
    if #transposers == 0 then return nil end
    local ok, stacks = pcall(function()
        return transposers[1].getAllStacks(CONFIG.SIDE_DRONE).getAll()
    end)
    if not ok or type(stacks) ~= "table" then return nil end
    for slotIdx, s in pairs(stacks) do
        if s.name == CONST.DRONE_ITEM and s.damage == level - 1 then
            return slotIdx, s.size
        end
    end
    return nil
end

-- 更换无人机：输入总线现有无人机退回末影箱，再取目标等级 1 个
-- 找不到目标等级时返回 false（不随机填充，避免矿机带错无人机）
function hardware.moveDrone(level)
    if #transposers == 0 then return false, "无转运器" end
    local slotIdx, count = hardware.findDrone(level)
    if not slotIdx then return false, "末影箱缺少 T" .. level .. " 采矿无人机" end
    for _, t in ipairs(transposers) do
        pcall(t.transferItem, CONFIG.SIDE_INPUT, CONFIG.SIDE_DRONE)
    end
    for _, t in ipairs(transposers) do
        local ok, moved = pcall(t.transferItem, CONFIG.SIDE_DRONE, CONFIG.SIDE_INPUT, 1, slotIdx + 1)
        if ok and moved and moved > 0 then return true end
    end
    return false, "无人机转运失败"
end

return hardware
