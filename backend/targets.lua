-- backend/targets.lua
-- 双通道目标管理：GUI 设定 / ME 等级维护器，每目标独立来源。
-- 规则（沿用 v1）：
--   ME 来源：每轮跟随 ME 槽位的 quantity（goal）与 batch（编码后的生产参数）；槽位消失则挂起。
--   GUI 来源：完全忽略 ME；ME→GUI 切换时复制当前 ME 值为初值。
--   enabled=false 或目标量 <= 0 不参与调度。
local unpack = table.unpack or unpack
local cfg = require("config")
local CONST = cfg.CONST

local defByKey = {}
for _, d in ipairs(CONST.FLUID_DEFS) do defByKey[d.key] = d end

local function fluidKey(name)
    return "F:" .. cfg.normFluid(name)
end

local function itemKey(name, damage)
    return "I:" .. tostring(name) .. ":" .. tostring(damage or 0)
end

-- batch 编码校验：level*1000 + code
local function parseBatch(kind, value)
    local v = tonumber(value)
    if not v then return nil, "batch 必须是数字" end
    if v <= 0 or math.floor(v) ~= v then return nil, "batch 必须是正整数" end
    local level, code = cfg.decodePara(v)
    if level < 1 then return nil, "参数编码无效（星球/无人机等级必须 >= 1）" end
    if kind == "fluid" and code < 1 then return nil, "流体气体号必须 >= 1" end
    return v, nil, level, code
end

local function new(env, ctx, devices)
    local self = {}
    local list = {}
    local byKey = {}

    function self.keyOf(t)
        if t.kind == "fluid" then return fluidKey(t.name) end
        return itemKey(t.name, t.damage or 0)
    end

    function self.list() return list end
    function self.get(key) return byKey[key] end
    function self.defByKey(k) return defByKey[k] end
    function self.defs() return CONST.FLUID_DEFS end

    local function insert(t)
        t.key = self.keyOf(t)
        if t.mePresent == nil then t.mePresent = false end
        if t.suspended == nil then t.suspended = false end
        if t.suspendReason == nil then t.suspendReason = nil end
        if t.cur == nil then t.cur = 0 end
        if t.ratio == nil then t.ratio = nil end
        t.enabled = t.enabled ~= false
        t.goal = tonumber(t.goal) or 0
        list[#list + 1] = t
        byKey[t.key] = t
        return t
    end

    -- 扫描 ME 等级维护器，返回 key -> {buffer, para, label, kind, name, damage}
    function self.scanME(maintainers)
        local meMap = {}
        for _, rec in ipairs(maintainers or {}) do
            if not rec.gone then
                for slot = 1, 5 do
                    local ok, slotData = devices.safe(rec, "getSlot", slot)
                    if ok and type(slotData) == "table" and slotData.isEnable then
                        local entry
                        if slotData.isFluid then
                            local fname = (type(slotData.fluid) == "table" and slotData.fluid.name) or slotData.name
                            if type(fname) == "string" then
                                local clean = cfg.normFluid(fname)
                                local def = defByKey[clean]
                                entry = {
                                    kind = "fluid", name = clean, damage = 0,
                                    label = slotData.label or (def and def.label) or clean,
                                    key = "F:" .. clean,
                                }
                            end
                        else
                            local id = slotData.name
                            if type(id) == "string" then
                                local name, dmg = id:match("^(.+):(%d+)$")
                                local damage = tonumber(slotData.damage) or tonumber(dmg) or 0
                                name = name or id
                                entry = {
                                    kind = "item", name = name, damage = damage,
                                    label = slotData.label or name,
                                    key = "I:" .. name .. ":" .. tostring(damage),
                                }
                            end
                        end
                        if entry and not meMap[entry.key] then
                            entry.buffer = tonumber(slotData.quantity) or 0
                            entry.para = tonumber(slotData.batch) or 0
                            meMap[entry.key] = entry
                        end
                    end
                end
            end
        end
        return meMap
    end

    -- 合并 ME 扫描结果：自动发现新目标、更新 ME 值、挂起缺失目标；返回变化日志
    function self.reconcile(meMap)
        local logs = {}
        local keys = {}
        for k in pairs(meMap) do keys[#keys + 1] = k end
        table.sort(keys)
        for _, key in ipairs(keys) do
            local e = meMap[key]
            local t = byKey[key]
            if not t then
                local level, code = cfg.decodePara(e.para)
                local nt = {
                    kind = e.kind, name = e.name, damage = e.damage or 0, label = e.label,
                    source = "ME", enabled = true, goal = e.buffer or 0,
                    batch = e.para or 0,
                }
                if e.kind == "fluid" then
                    nt.planet, nt.gas = level, code
                else
                    nt.droneLevel, nt.program = level, code
                end
                t = insert(nt)
                logs[#logs + 1] = "[目标] 从ME发现新目标：" .. t.label
            end
            t.mePresent = true
            t.meBuffer = e.buffer
            t.mePara = e.para
        end
        for _, t in ipairs(list) do
            if t.source == "ME" then
                if not meMap[t.key] then
                    if not t.suspended then
                        logs[#logs + 1] = "[警告] " .. t.label .. " 的ME槽位缺失，目标已挂起"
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

    -- 当前生效目标：goal, para；不参与调度返回 nil
    function self.effective(t)
        if not t or not t.enabled then return nil end
        local goal, para
        if t.source == "ME" then
            if not t.mePresent then return nil end
            goal = t.meBuffer or 0
            para = t.mePara or 0
        else
            goal = t.goal or 0
            para = t.batch or 0
            if t.kind == "fluid" then
                if not t.planet or not t.gas then return nil end
            else
                if not t.droneLevel or not t.program then return nil end
            end
        end
        if goal <= 0 or para <= 0 then return nil end
        return goal, para
    end

    function self.displayGoal(t)
        if t.source == "ME" and t.mePresent then return t.meBuffer or 0 end
        return t.goal or 0
    end

    function self.effectivePara(t)
        if not t then return 0 end
        if t.source == "ME" then return t.mePara or 0 end
        return t.batch or 0
    end

    -- ===== 变更接口（调用方负责持久化） =====

    function self.setGoal(key, v)
        local t = byKey[key]
        if not t then return false, "目标不存在" end
        if t.source ~= "GUI" then return false, "ME来源目标量由ME控制，请先切换来源为GUI" end
        local n = tonumber(v)
        if not n or n < 0 then return false, "目标量无效" end
        t.goal = math.floor(n)
        return true
    end

    function self.setBatch(key, v)
        local t = byKey[key]
        if not t then return false, "目标不存在" end
        if t.source ~= "GUI" then return false, "ME来源生产参数由ME控制，请先切换来源为GUI" end
        local b, err, level, code = parseBatch(t.kind, v)
        if not b then return false, err end
        t.batch = b
        if t.kind == "fluid" then
            t.planet, t.gas = level, code
        else
            t.droneLevel, t.program = level, code
        end
        return true
    end

    function self.setEnabled(key, b)
        local t = byKey[key]
        if not t then return false, "目标不存在" end
        t.enabled = b and true or false
        return true
    end

    function self.setSource(key, src)
        local t = byKey[key]
        if not t then return false, "目标不存在" end
        src = tostring(src)
        if src ~= "ME" and src ~= "GUI" then return false, "来源必须是 ME 或 GUI" end
        if src == t.source then
            if src == "GUI" then t.suspended = false; t.suspendReason = nil end
            return true
        end
        if src == "GUI" and t.source == "ME" then
            -- 复制当前 ME 值为 GUI 初值
            t.goal = t.meBuffer or t.goal or 0
            local level, code = cfg.decodePara(t.mePara or t.batch or 0)
            if level < 1 then level = 1 end
            if t.kind == "fluid" then
                if code >= 1 then
                    t.planet, t.gas = level, code
                else
                    local def = defByKey[t.name]
                    if def then t.planet, t.gas = def.planet, def.gas end
                end
                if t.planet and t.gas then t.batch = cfg.encodePara(t.planet, t.gas) end
            else
                t.droneLevel, t.program = level, code
                t.batch = cfg.encodePara(t.droneLevel, t.program)
            end
        end
        t.source = src
        if src == "GUI" then
            t.suspended = false
            t.suspendReason = nil
        else
            t.mePresent = false
            t.suspended = false
            t.suspendReason = nil
        end
        return true
    end

    -- GUI 添加流体目标（从流体映射表选；batch 可选，缺省取映射表的星球/气体）
    function self.addFluid(defKey, opts)
        opts = opts or {}
        local def = type(defKey) == "string" and defByKey[defKey] or nil
        if not def and type(defKey) == "string" then
            local clean = cfg.normFluid(defKey)
            def = defByKey[clean]
        end
        if not def then return nil, "未知流体: " .. tostring(defKey) end
        local key = "F:" .. def.key
        if byKey[key] then return nil, "目标已存在" end
        local planet, gas = def.planet, def.gas
        if opts.batch ~= nil then
            local b, err, level, code = parseBatch("fluid", opts.batch)
            if not b then return nil, err end
            planet, gas = level, code
        end
        local goal = tonumber(opts.goal) or 0
        if goal < 0 then goal = 0 end
        return insert({
            kind = "fluid", name = def.key, damage = 0, label = opts.label or def.label,
            source = opts.source == "ME" and "ME" or "GUI",
            enabled = opts.enabled ~= false, goal = math.floor(goal),
            batch = cfg.encodePara(planet, gas), planet = planet, gas = gas,
        })
    end

    -- GUI 添加物品目标
    function self.addItem(name, opts)
        opts = opts or {}
        if type(name) ~= "string" or name == "" then return nil, "物品名称为空" end
        local damage = tonumber(opts.damage) or 0
        local key = itemKey(name, damage)
        if byKey[key] then return nil, "目标已存在" end
        local level, code
        if opts.batch ~= nil then
            local b, err, l, c = parseBatch("item", opts.batch)
            if not b then return nil, err end
            level, code = l, c
        else
            level = tonumber(opts.droneLevel) or 1
            code = tonumber(opts.program) or 0
            if level < 1 or math.floor(level) ~= level then return nil, "无人机等级必须 >= 1" end
            if code < 0 or math.floor(code) ~= code then return nil, "程序号必须 >= 0" end
        end
        local goal = tonumber(opts.goal) or 0
        if goal < 0 then goal = 0 end
        return insert({
            kind = "item", name = name, damage = damage, label = opts.label or name,
            source = opts.source == "ME" and "ME" or "GUI",
            enabled = opts.enabled ~= false, goal = math.floor(goal),
            batch = cfg.encodePara(level, code), droneLevel = level, program = code,
        })
    end

    -- 删除：仅 GUI 来源可删（ME 来源删除后会被自动发现重新加入，故只允许停用）
    function self.remove(key)
        local t = byKey[key]
        if not t then return false, "目标不存在" end
        if t.source ~= "GUI" then return false, "ME来源目标请停用，删除后会重新发现" end
        for i, x in ipairs(list) do
            if x == t then table.remove(list, i) break end
        end
        byKey[key] = nil
        return true
    end

    -- ===== 持久化 =====

    function self.serialize()
        local out = {}
        for _, t in ipairs(list) do
            out[#out + 1] = {
                kind = t.kind, name = t.name, damage = t.damage or 0, label = t.label,
                source = t.source, enabled = t.enabled ~= false, goal = t.goal or 0,
                batch = t.batch, planet = t.planet, gas = t.gas,
                droneLevel = t.droneLevel, program = t.program,
            }
        end
        return out
    end

    function self.load(data)
        list = {}
        byKey = {}
        if type(data) ~= "table" then return end
        for _, d in ipairs(data) do
            if type(d) == "table" and (d.kind == "fluid" or d.kind == "item") and type(d.name) == "string" then
                local t = {
                    kind = d.kind, name = d.name, damage = tonumber(d.damage) or 0,
                    label = d.label or d.name,
                    source = d.source == "ME" and "ME" or "GUI",
                    enabled = d.enabled ~= false, goal = tonumber(d.goal) or 0,
                    batch = tonumber(d.batch),
                    planet = tonumber(d.planet), gas = tonumber(d.gas),
                    droneLevel = tonumber(d.droneLevel), program = tonumber(d.program),
                }
                if t.kind == "fluid" then
                    if not t.planet or not t.gas then
                        local def = defByKey[cfg.normFluid(t.name)]
                        if def then t.planet, t.gas = def.planet, def.gas end
                    end
                    if (not t.batch or t.batch <= 0) and t.planet and t.gas then
                        t.batch = cfg.encodePara(t.planet, t.gas)
                    end
                    t.droneLevel, t.program = nil, nil
                else
                    if not t.droneLevel then t.droneLevel = 1 end
                    if not t.program then t.program = 0 end
                    if not t.batch or t.batch <= 0 then
                        t.batch = cfg.encodePara(t.droneLevel, t.program)
                    end
                    t.planet, t.gas = nil, nil
                end
                if type(t.batch) ~= "number" then t.batch = nil end
                if t.key == nil then insert(t) else byKey[t.key] = t; list[#list + 1] = t end
            end
        end
    end

    function self.count()
        local n = 0
        for _ in ipairs(list) do n = n + 1 end
        return n
    end

    function self.clear()
        list = {}
        byKey = {}
    end

    return self
end

return {new = new, parseBatch = parseBatch}
