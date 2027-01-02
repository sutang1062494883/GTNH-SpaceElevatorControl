-- backend/targets.lua
local cfg = require("config")
local Mining = require("mining")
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
    if kind == "item" and (v > 13300 or level > 13 or code > 300) then
        return nil, "采矿无人机 T1~T13，距离 0~300"
    end
    if kind == "fluid" and code < 1 then return nil, "流体气体号必须 >= 1" end
    return v, nil, level, code
end

local function new(ctx)
    ctx = ctx or {now = 0}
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
        t.source = "GUI"
        t.preset = t.kind == "fluid" and defByKey[t.name] ~= nil
        if t.cur == nil then t.cur = 0 end
        t.holding = t.holding == true
        t.enabled = t.enabled ~= false
        t.goal = tonumber(t.goal) or 0
        list[#list + 1] = t
        byKey[t.key] = t
        return t
    end

    local function restartKey(t)
        return t.kind == "fluid" and "FLUID_RESTART_PERCENT" or "ITEM_RESTART_PERCENT"
    end

    function self.restartPercent(t)
        return t.customRestart or cfg.CONFIG[restartKey(t)]
    end

    function self.setRestart(key, value)
        local t = byKey[key]
        if not t then return false, "目标不存在" end
        if value == false then
            t.customRestart = nil
        else
            local ok, n = cfg.parseTunable(restartKey(t), value)
            if not ok then return false, "重启阈值须为 1 至 100 的整数" end
            t.customRestart = n
        end
        return true
    end

    function self.updateDemand(t)
        local previous = t.holding
        if not t.enabled or t.goal <= 0 or cfg.CONFIG.AUTO_STANDBY == 0 then
            t.holding = false
        elseif not t.stockError then
            if t.cur >= t.goal then
                t.holding = true
            elseif previous and t.cur / t.goal <= self.restartPercent(t) / 100 then
                t.holding = false
            end
        end
        return previous ~= t.holding
    end

    function self.effective(t)
        if t and t.enabled and not t.holding and not t.suspendedUntil and not t.review and not t.planError and not t.stockError and not t.limitError and not t.capped and t.goal > 0 and t.batch and t.batch > 0 then return t.goal, t.batch end
    end

    function self.displayGoal(t) return t.goal end
    function self.effectivePara(t) return t.batch or 0 end

    -- ===== 变更接口（调用方负责持久化） =====

    function self.setGoal(key, v)
        local t = byKey[key]
        if not t then return false, "目标不存在" end
        local n = tonumber(v)
        if not n or n < 0 then return false, "目标量无效" end
        if t.goal ~= math.floor(n) then t.holding = false end
        t.goal = math.floor(n)
        return true
    end

    function self.setBatch(key, v)
        local t = byKey[key]
        if not t then return false, "目标不存在" end
        local b, err, level, code = parseBatch(t.kind, v)
        if not b then return false, err end
        t.batch = b
        t.retryingStall, t.escalated = nil, nil
        t.retries, t.failedSince, t.lastFault, t.suspendedUntil, t.retryDue = nil, nil, nil, nil, nil
        if t.kind == "fluid" then
            t.planet, t.gas = level, code
        else
            t.droneLevel, t.distance = level, code
            t.strategy, t.planError, t.review = nil, nil, nil
        end
        return true
    end

    function self.setEnabled(key, b)
        local t = byKey[key]
        if not t then return false, "目标不存在" end
        if b and t.review then return false, "请先确认无人机与采矿距离" end
        t.enabled = b and true or false
        if not t.enabled then
            t.holding = false
            t.retries, t.failedSince, t.lastFault, t.suspendedUntil, t.retryDue = nil, nil, nil, nil, nil
            t.retryingStall, t.escalated = nil, nil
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
            enabled = opts.enabled ~= false, goal = math.floor(goal),
            batch = cfg.encodePara(planet, gas), planet = planet, gas = gas,
        })
    end

    -- GUI 添加物品目标
    function self.addItem(name, opts, replacing)
        opts = opts or {}
        if type(name) ~= "string" or name == "" then return nil, "物品名称为空" end
        local damage = tonumber(opts.damage) or 0
        if damage < 0 or damage ~= math.floor(damage) then return nil, "物品 Damage 必须为非负整数" end
        damage = math.floor(damage)
        local key = itemKey(name, damage)
        if byKey[key] and key ~= replacing then return nil, "该物品已被监控，请编辑已有目标" end
        local level, code
        if opts.batch ~= nil then
            local b, err, l, c = parseBatch("item", opts.batch)
            if not b then return nil, err end
            level, code = l, c
        else
            level = tonumber(opts.droneLevel) or 1
            code = tonumber(opts.distance) or 0
            if level < 1 or math.floor(level) ~= level then return nil, "无人机等级必须 >= 1" end
            if level > 13 or code > 300 then return nil, "无人机等级或采矿距离超出范围" end
            if code < 0 or math.floor(code) ~= code then return nil, "采矿距离必须 >= 0" end
        end
        local goal = tonumber(opts.goal) or 0
        if goal < 0 then goal = 0 end
        return insert({
            kind = "item", name = name, damage = damage, label = opts.label or name,
            enabled = opts.enabled ~= false, goal = math.floor(goal),
            batch = cfg.encodePara(level, code), droneLevel = level, distance = code,
            customRestart = opts.restart ~= 0 and opts.restart or nil,
            oreKey = opts.oreKey, strategy = opts.strategy, rawLimit = opts.rawLimit or Mining.DEFAULT_RAW_LIMIT,
            sampleLabel = opts.sampleLabel, oreNames = opts.oreNames, explicit = opts.explicit, processConfirmed = opts.processConfirmed,
        })
    end

    function self.replaceItem(key, name, opts)
        local old = byKey[key]
        if not old or old.kind ~= "item" then return nil, "采矿目标已不存在" end
        local idx
        for i, t in ipairs(list) do if t == old then idx = i; break end end
        opts.enabled = old.enabled
        local updated, err = self.addItem(name, opts, key)
        if not updated then return nil, err end
        if opts.restart == nil then updated.customRestart = old.customRestart end
        if updated.key == key and updated.goal == old.goal then updated.holding = old.holding end
        if updated.key ~= key then byKey[key] = nil end
        list[#list] = nil
        list[idx] = updated
        return updated
    end

    function self.remove(key)
        local t = byKey[key]
        if not t then return false, "目标不存在" end
        if t.preset then return false, "预置流体可停用，不能删除" end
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
                droneLevel = t.droneLevel, distance = t.distance,
                oreKey = t.oreKey, strategy = t.strategy, review = t.review, rawLimit = t.rawLimit,
                sampleLabel = t.sampleLabel, oreNames = t.oreNames, explicit = t.explicit, processConfirmed = t.processConfirmed,
                customRestart = t.customRestart, holding = t.holding or nil,
                pauseLeft = t.suspendedUntil and math.max(0, math.ceil(t.suspendedUntil - ctx.now)),
                pauseReason = t.suspendedUntil and t.lastFault or nil,
            }
        end
        return out
    end

    function self.load(data)
        list, byKey = {}, {}
        local migrated = 0
        for _, d in ipairs(type(data) == "table" and data or {}) do
            if type(d) == "table" and (d.kind == "fluid" or d.kind == "item") and type(d.name) == "string" then
                local fluid = d.kind == "fluid"
                local name = fluid and cfg.normFluid(d.name) or d.name
                local def = fluid and defByKey[name]
                local level, code
                if fluid then
                    level = tonumber(d.planet) or (def and def.planet)
                    code = tonumber(d.gas) or (def and def.gas)
                else
                    level, code = tonumber(d.droneLevel) or 1, tonumber(d.distance or d.program) or 0
                end
                local batch = tonumber(d.batch) or 0
                if batch <= 0 and level and code then batch = cfg.encodePara(level, code) end
                local valid, _, a, b = parseBatch(d.kind, batch)
                local t = {kind = d.kind, name = name, label = d.label or (def and def.label) or name,
                    damage = tonumber(d.damage) or 0, enabled = d.enabled ~= false and valid ~= nil,
                    goal = tonumber(d.goal) or 0, batch = valid or 0}
                if fluid then t.planet, t.gas = a, b else t.droneLevel, t.distance = a, b end
                if not fluid then
                    t.oreKey, t.strategy = d.oreKey, d.strategy
                    t.sampleLabel, t.oreNames, t.explicit = d.sampleLabel or t.label, d.oreNames, d.explicit == true
                    t.processConfirmed = d.processConfirmed == true
                    t.rawLimit = math.max(0, math.floor(tonumber(d.rawLimit) or Mining.DEFAULT_RAW_LIMIT))
                    if not valid or d.review or d.distance == nil then
                        t.enabled = false
                        t.review = true
                    end
                end
                if not byKey[self.keyOf(t)] then
                    insert(t)
                    if not fluid then require("binding").review(t) end
                    if d.customRestart ~= nil then self.setRestart(t.key, d.customRestart) end
                    t.holding = t.enabled and d.holding == true
                    if t.enabled and tonumber(d.pauseLeft) and tonumber(d.pauseLeft) > 0 then
                        t.suspendedUntil = ctx.now + math.min(86400, tonumber(d.pauseLeft))
                        t.lastFault = d.pauseReason
                    end
                end
                if d.source == "ME" then migrated = migrated + 1 end
            end
        end
        for _, def in ipairs(CONST.FLUID_DEFS) do
            if not byKey["F:" .. def.key] then self.addFluid(def.key, {goal = 10000, enabled = false}) end
        end
        return migrated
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
