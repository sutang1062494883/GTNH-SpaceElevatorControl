-- targets.lua
-- 双通道目标管理：GUI 设定 / ME 级别维护器，每目标独立来源
-- 规则：
--   来源=ME：每轮跟随 ME 缓冲量与 batch 参数；ME 槽位消失则挂起（不用过期参数生产）
--   来源=GUI：完全忽略 ME；ME→GUI 切换时复制当前 ME 值为初值
--   ME 新目标自动加入（来源=ME）；停用或目标量<=0 不参与调度
local cfgModule = require("config")
local CONST = cfgModule.CONST
local utils = require("utils")

local targets = {}

local list = {}       -- 有序数组
local byKey = {}      -- key -> target

local defByKey = {}
for _, d in ipairs(CONST.FLUID_DEFS) do defByKey[d.key] = d end

local function fluidKey(name) return "F:" .. utils.normFluid(name) end
local function itemKey(name, damage) return "I:" .. name .. ":" .. (damage or 0) end

function targets.keyOf(t)
    if t.kind == "fluid" then return fluidKey(t.name) end
    return itemKey(t.name, t.damage)
end

function targets.list() return list end
function targets.get(key) return byKey[key] end
function targets.defByKey(k) return defByKey[k] end
function targets.defs() return CONST.FLUID_DEFS end

local function insert(t)
    t.key = targets.keyOf(t)
    t.mePresent = false
    t.suspended = false
    t.suspendReason = nil
    t.cur = 0
    t.ratio = 0
    table.insert(list, t)
    byKey[t.key] = t
    return t
end

-- 扫描 ME 级别维护器，返回 key -> {buffer, para, label, kind, name, damage}
function targets.scanME(maintainers)
    local meMap = {}
    for _, maintainer in ipairs(maintainers) do
        for slot = 1, 5 do
            local ok, slotData = pcall(maintainer.getSlot, slot)
            if ok and slotData and slotData.isEnable then
                local entry
                if slotData.isFluid then
                    local fname = slotData.fluid and slotData.fluid.name or slotData.name
                    if fname then
                        local clean = utils.normFluid(fname)
                        local def = defByKey[clean]
                        entry = {
                            kind = "fluid", name = fname, damage = 0,
                            label = slotData.label or (def and def.label) or clean,
                            key = "F:" .. clean,
                        }
                    end
                else
                    local id = slotData.name
                    if id then
                        local name, dmg = id:match("^(.+):(%d+)$")
                        local damage = tonumber(dmg) or slotData.damage or 0
                        name = name or id
                        entry = {
                            kind = "item", name = name, damage = damage,
                            label = slotData.label or name,
                            key = "I:" .. name .. ":" .. damage,
                        }
                    end
                end
                if entry and not meMap[entry.key] then
                    entry.buffer = slotData.quantity or 0
                    entry.para = slotData.batch or 0
                    meMap[entry.key] = entry
                end
            end
        end
    end
    return meMap
end

-- 合并 ME 扫描结果：自动发现新目标、更新 ME 值、挂起缺失目标
-- 返回日志消息数组
function targets.reconcile(meMap)
    local logs = {}
    for key, e in pairs(meMap) do
        local t = byKey[key]
        if not t then
            local planet, gas = utils.decodePara(e.para)
            t = insert({
                kind = e.kind, name = e.name, damage = e.damage, label = e.label,
                source = "ME", enabled = true, goal = e.buffer,
                planet = planet, gas = gas,
                droneLevel = planet, program = gas,
            })
            table.insert(logs, "[目标] 从ME发现新目标：" .. t.label)
        end
        t.mePresent = true
        t.meBuffer = e.buffer
        t.mePara = e.para
    end
    for _, t in ipairs(list) do
        if t.source == "ME" then
            if not meMap[t.key] then
                if not t.suspended then
                    table.insert(logs, "[警告] " .. t.label .. " 的ME槽位缺失，目标已挂起")
                end
                t.mePresent = false
                t.suspended = true
                t.suspendReason = "ME槽位缺失"
            else
                t.suspended = false
                t.suspendReason = nil
            end
        else
            t.suspended = false
            t.suspendReason = nil
        end
    end
    return logs
end

-- 目标当前生效值：goal, para（编码后）；不参与调度返回 nil
function targets.effective(t)
    if not t.enabled then return nil end
    local goal, para
    if t.source == "ME" then
        if not t.mePresent then return nil end
        goal = t.meBuffer or 0
        para = t.mePara or 0
    else
        goal = t.goal or 0
        if t.kind == "fluid" then
            if not t.planet or not t.gas then return nil end
            para = utils.encodePara(t.planet, t.gas)
        else
            if not t.droneLevel or not t.program then return nil end
            para = utils.encodePara(t.droneLevel, t.program)
        end
    end
    if goal <= 0 then return nil end
    return goal, para
end

-- 显示用目标量（含 ME 实时值）
function targets.displayGoal(t)
    if t.source == "ME" and t.mePresent then return t.meBuffer or 0 end
    return t.goal or 0
end

-- ===== GUI 变更接口（调用方负责随后持久化） =====

function targets.setGoal(key, v)
    local t = byKey[key]
    if t and t.source == "GUI" then
        t.goal = math.max(0, math.floor(v))
    end
end

function targets.setEnabled(key, b)
    local t = byKey[key]
    if t then t.enabled = b and true or false end
end

-- 来源切换：ME→GUI 时复制当前 ME 值为 GUI 初值
function targets.setSource(key, src)
    local t = byKey[key]
    if not t or src == t.source then return end
    if src == "GUI" and t.source == "ME" then
        t.goal = t.meBuffer or t.goal or 0
        local a, b = utils.decodePara(t.mePara or 0)
        if t.kind == "fluid" then t.planet, t.gas = a, b
        else t.droneLevel, t.program = a, b end
    end
    t.source = src
    if src == "GUI" then
        t.suspended = false
        t.suspendReason = nil
    end
end

function targets.setItemParams(key, droneLevel, program)
    local t = byKey[key]
    if t and t.kind == "item" and t.source == "GUI" then
        if droneLevel then t.droneLevel = math.max(1, math.floor(droneLevel)) end
        if program then t.program = math.max(0, math.floor(program)) end
    end
end

-- GUI 添加流体目标（从映射表选，自动带星球/气体参数）
function targets.addFluid(defKey, goal)
    local def = defByKey[defKey]
    if not def then return nil, "未知流体" end
    local key = "F:" .. defKey
    if byKey[key] then return nil, "目标已存在" end
    return insert({
        kind = "fluid", name = defKey, damage = 0, label = def.label,
        source = "GUI", enabled = true, goal = math.max(0, math.floor(goal or 0)),
        planet = def.planet, gas = def.gas,
    })
end

-- GUI 添加物品目标
function targets.addItem(name, damage, droneLevel, program, goal)
    if not name or name == "" then return nil, "名称为空" end
    local key = itemKey(name, damage)
    if byKey[key] then return nil, "目标已存在" end
    return insert({
        kind = "item", name = name, damage = damage or 0, label = name,
        source = "GUI", enabled = true, goal = math.max(0, math.floor(goal or 0)),
        droneLevel = droneLevel or 1, program = program or 0,
    })
end

-- 删除：仅 GUI 来源可删（ME 来源删除后会被自动发现重新加入，故只允许停用）
function targets.remove(key)
    local t = byKey[key]
    if not t then return false, "目标不存在" end
    if t.source ~= "GUI" then return false, "ME来源目标请停用，删除后会重新发现" end
    for i, x in ipairs(list) do
        if x.key == key then table.remove(list, i) break end
    end
    byKey[key] = nil
    return true
end

-- ===== 持久化 =====

function targets.serialize()
    local out = {}
    for _, t in ipairs(list) do
        table.insert(out, {
            kind = t.kind, name = t.name, damage = t.damage, label = t.label,
            source = t.source, enabled = t.enabled, goal = t.goal,
            planet = t.planet, gas = t.gas,
            droneLevel = t.droneLevel, program = t.program,
        })
    end
    return out
end

function targets.load(data)
    list, byKey = {}, {}
    if type(data) ~= "table" then return end
    for _, d in ipairs(data) do
        if d.kind and d.name then
            insert({
                kind = d.kind, name = d.name, damage = d.damage or 0,
                label = d.label or d.name,
                source = d.source == "ME" and "ME" or "GUI",
                enabled = d.enabled ~= false, goal = d.goal or 0,
                planet = d.planet, gas = d.gas,
                droneLevel = d.droneLevel, program = d.program,
            })
        end
    end
end

return targets
