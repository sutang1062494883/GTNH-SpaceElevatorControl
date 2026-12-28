-- mock/scenarios.lua
-- 可注入的故障/变化场景，构建在 mock/oc.lua 之上，供测试与冒烟使用。
local unpack = table.unpack or unpack

local cfg = require("config")
local CONST = cfg.CONST
local mock = require("mock.oc")

local M = {}

local SIDE_DRONE = 0   -- sides.down
local SIDE_INPUT = 1   -- sides.up

-- 标准世界：2 泵 + 2 矿机 + 转运器（末影箱含 T1/T2 无人机）+ 等级维护器（2 槽位）
--           + ME 接口（金锭）+ 流体接口（液态空气/氢）。屏幕与 GPU 由 mock.reset 创建。
function M.standardWorld(opts)
    opts = opts or {}
    local w = {addresses = {}}
    local function reg(addr) w.addresses[#w.addresses + 1] = addr end

    w.pump1, w.pump2 = "pump1", "pump2"
    mock.addGtMachine(w.pump1, "gregtech:projectmodulepump", {planetType = 8, gasType = 2, batch = 64})
    mock.addGtMachine(w.pump2, "gregtech:projectmodulepump", {planetType = 8, gasType = 2, batch = 64})
    reg(w.pump1); reg(w.pump2)

    w.miner1, w.miner2 = "miner1", "miner2"
    mock.addGtMachine(w.miner1, "gregtech:projectmoduleminer", {program = 0, overclock = 1.0})
    mock.addGtMachine(w.miner2, "gregtech:projectmoduleminer", {program = 0, overclock = 1.0})
    reg(w.miner1); reg(w.miner2)

    w.transposer = "trans1"
    local chest = {}
    if (opts.drone1 or 3) > 0 then
        chest[#chest + 1] = {name = CONST.DRONE_ITEM, damage = 0, size = opts.drone1 or 3}
    end
    if (opts.drone2 or 2) > 0 then
        chest[#chest + 1] = {name = CONST.DRONE_ITEM, damage = 1, size = opts.drone2 or 2}
    end
    w.bus = {}
    mock.addTransposer(w.transposer, {[SIDE_DRONE] = chest, [SIDE_INPUT] = w.bus})
    reg(w.transposer)

    w.maintainer = "maint1"
    w.maintSlots = {
        [1] = {
            isEnable = true, isFluid = true,
            fluid = {name = "liquidair", label = "液态空气", amount = 1000},
            label = "液态空气", quantity = opts.fluidGoal or 5000,
            batch = cfg.encodePara(8, 2), isDone = false,
        },
        [2] = {
            isEnable = true, isFluid = false,
            name = "minecraft:gold_ingot", damage = 0, label = "金锭",
            quantity = opts.itemGoal or 1000,
            batch = cfg.encodePara(1, 0), isDone = false,
        },
    }
    mock.addMaintainer(w.maintainer, w.maintSlots)
    reg(w.maintainer)

    w.me = "me1"
    mock.addAEInterface(w.me, "me_interface", {
        items = {
            {name = "minecraft:gold_ingot", damage = 0, size = opts.gold or 300},
        },
    })
    reg(w.me)

    w.fluid_if = "fluid1"
    mock.addAEInterface(w.fluid_if, "fluid_interface", {
        fluids = {
            {name = "liquidair", label = "液态空气", size = opts.air or 1200},
            {name = "hydrogen", label = "氢", size = 200000},
        },
    })
    reg(w.fluid_if)

    w.screen = "screen0"
    w.gpu = "gpu0"
    reg(w.screen)
    return w
end

-- ===== 设备断开 / 恢复 =====

function M.disconnectDevice(address, pushEvent)
    local ok = mock.removeComponent(address)
    if pushEvent ~= false then mock.pushEvent("component_removed", address) end
    return ok
end

function M.reconnectDevice(address, pushEvent)
    local proxy = mock.restoreComponent(address)
    if not proxy then return false end
    if pushEvent ~= false then mock.pushEvent("component_added", address, mock.findRec(address).type) end
    return true
end

function M.faultDevice(address, errMsg)
    return mock.faultComponent(address, errMsg or "not enough energy")
end

function M.clearDeviceFault(address)
    return mock.clearFault(address)
end

-- ===== ME 槽位增删改 =====

function M.meSetSlot(maintainerAddr, slot, data)
    local rec = mock.findRec(maintainerAddr)
    if not rec then return false end
    rec.slots[slot] = data
    return true
end

function M.meClearSlot(maintainerAddr, slot)
    local rec = mock.findRec(maintainerAddr)
    if not rec then return false end
    rec.slots[slot] = nil
    return true
end

function M.meModifySlot(maintainerAddr, slot, changes)
    local rec = mock.findRec(maintainerAddr)
    if not rec or not rec.slots[slot] then return false end
    for k, v in pairs(changes) do rec.slots[slot][k] = v end
    return true
end

-- ===== 无人机库存 =====

-- stacks: {{level=1, count=3}, ...}
function M.setDrones(stacks, transposerAddr)
    local addr = transposerAddr or "trans1"
    local rec = mock.findRec(addr)
    if not rec then return false end
    local chest = {}
    for _, s in ipairs(stacks or {}) do
        if (s.count or 0) > 0 then
            chest[#chest + 1] = {name = CONST.DRONE_ITEM, damage = (s.level or 1) - 1, size = s.count}
        end
    end
    rec.containers[SIDE_DRONE] = chest
    return true
end

-- 清空末影箱中的指定等级（或全部）无人机，制造缺货
function M.droneShortage(level, transposerAddr)
    local addr = transposerAddr or "trans1"
    local rec = mock.findRec(addr)
    if not rec then return false end
    local chest = rec.containers[SIDE_DRONE] or {}
    local out = {}
    for _, s in ipairs(chest) do
        if level ~= nil then
            if (s.damage or 0) ~= level - 1 then out[#out + 1] = s end
        end
    end
    rec.containers[SIDE_DRONE] = out
    return true
end

function M.getChestStacks(transposerAddr)
    local rec = mock.findRec(transposerAddr or "trans1")
    return rec and rec.containers[SIDE_DRONE] or {}
end

function M.getBusStacks(transposerAddr)
    local rec = mock.findRec(transposerAddr or "trans1")
    return rec and rec.containers[SIDE_INPUT] or {}
end

-- ===== 能量 / 屏幕 =====

function M.energyLow(amount)
    mock.state.energy = tonumber(amount) or 0
    return mock.state.energy
end

function M.energyNormal()
    mock.state.energy = 1e9
    return mock.state.energy
end

function M.screenDisconnect(pushEvent)
    local ok = mock.screenDisconnect("screen0")
    if pushEvent ~= false then mock.pushEvent("component_removed", "screen0") end
    return ok
end

function M.screenReconnect(pushEvent)
    mock.screenReconnect("screen0", 160, 50, 4)
    if pushEvent ~= false then mock.pushEvent("component_added", "screen0", "screen") end
    return true
end

-- ===== 存档损坏 =====

function M.corruptSave(path)
    mock.state.files[path] = "{{{ not a valid serialized table ]["
    return true
end

function M.corruptBackup(path)
    mock.state.files[path .. ".bak"] = "garbage backup ##"
    return true
end

function M.deleteFiles(...)
    for _, p in ipairs({...}) do mock.state.files[p] = nil end
end

-- ===== 参数键变化 / 故障注入 =====

function M.changeParamKeys(machineAddr, newParams, opts)
    local rec = mock.findRec(machineAddr)
    if not rec or not rec.machine then return false end
    rec.machine.params = {}
    for k, v in pairs(newParams or {}) do rec.machine.params[k] = v end
    rec.machine.ignoreWrites = opts and opts.ignoreWrites or false
    rec.machine.readBackOverride = opts and opts.readBackOverride or nil
    return true
end

function M.setMachineBehavior(machineAddr, behavior)
    local rec = mock.findRec(machineAddr)
    if not rec or not rec.machine then return false end
    for k, v in pairs(behavior or {}) do rec.machine[k] = v end
    return true
end

return M
