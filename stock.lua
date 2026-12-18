-- stock.lua
-- 库存读取：流体走 fluid_interface，物品走 me_interface，TTL 缓存 + 批量预取
local component = require("component")
local computer = require("computer")
local cfgModule = require("config")
local CONFIG = cfgModule.CONFIG
local utils = require("utils")

local stock = {}

local fluidInterface = nil
local meInterface = nil
local fluidCache = {}   -- [cleanName] = {value, time}
local itemCache = {}    -- [name:damage] = {value, time}

function stock.initialize()
    local msgs = {}
    local okF, addrF = pcall(component.list, "fluid_interface")
    if okF and addrF then addrF = addrF() end
    if addrF then
        fluidInterface = component.proxy(addrF)
        table.insert(msgs, "[系统] 流体接口已连接")
    else
        table.insert(msgs, "[警告] 未找到流体接口，流体库存不可读")
    end
    local okM, addrM = pcall(component.list, "me_interface")
    if okM and addrM then addrM = addrM() end
    if addrM then
        meInterface = component.proxy(addrM)
        table.insert(msgs, "[系统] ME接口已连接")
    else
        table.insert(msgs, "[警告] 未找到ME接口，物品库存不可读")
    end
    return fluidInterface ~= nil or meInterface ~= nil, table.concat(msgs, "；")
end

function stock.fluidReady() return fluidInterface ~= nil end
function stock.itemReady() return meInterface ~= nil end

-- 批量预取流体（一次组件调用覆盖全部流体目标）
function stock.prefetchFluids()
    if not fluidInterface then return end
    local ok, all = pcall(fluidInterface.getFluidsInNetwork)
    if not ok or type(all) ~= "table" then return end
    local now = computer.uptime()
    for _, f in ipairs(all) do
        if f.name then
            local clean = utils.normFluid(f.name)
            fluidCache[clean] = { value = math.max(0, tonumber(f.size or f.amount or 0) or 0), time = now }
        end
    end
end

function stock.getFluid(name)
    local clean, raw = utils.normFluid(name)
    local now = computer.uptime()
    local c = fluidCache[clean]
    if c and now - c.time < CONFIG.STOCK_TTL then return c.value end
    if not fluidInterface then return c and c.value or 0 end
    local ok, detail = pcall(fluidInterface.getFluidInNetwork, raw)
    if ok and type(detail) == "table" then
        local val = math.max(0, tonumber(detail.size or detail.amount or 0) or 0)
        fluidCache[clean] = { value = val, time = now }
        return val
    end
    return c and c.value or 0
end

function stock.getItem(name, damage)
    damage = damage or 0
    local key = name .. ":" .. damage
    local now = computer.uptime()
    local c = itemCache[key]
    if c and now - c.time < CONFIG.STOCK_TTL then return c.value end
    if not meInterface then return c and c.value or 0 end
    local filter = { name = name }
    if damage > 0 then filter.damage = damage end
    local ok, items = pcall(meInterface.getItemsInNetwork, filter)
    if ok and type(items) == "table" then
        local total = 0
        for _, s in ipairs(items) do
            if s and s.name == name and (s.damage or 0) == damage then
                total = total + (s.size or 0)
            end
        end
        itemCache[key] = { value = total, time = now }
        return total
    end
    return c and c.value or 0
end

-- 统一入口：target = {kind="fluid"/"item", name=..., damage=...}
function stock.get(t)
    if t.kind == "fluid" then return stock.getFluid(t.name) end
    return stock.getItem(t.name, t.damage)
end

function stock.invalidate()
    fluidCache = {}
    itemCache = {}
end

return stock
