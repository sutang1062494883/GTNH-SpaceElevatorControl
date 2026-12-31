-- backend/report.lua
-- 历史采样/聚合：近 1 小时明细（MAX_HISTORY_POINTS 点）、10 分钟粒度小时报表、
-- 6 小时粒度天报表；按目标 key 索引，目标增减不影响旧数据。
local unpack = table.unpack or unpack
local cfg = require("config")
local CONST = cfg.CONST

local function new(env, ctx, targets, stock, alerts, log)
    local CONFIG = cfg.CONFIG
    local self = {}
    local samples = {}
    local hour = {}
    local day = {}
    local lastSampleTime = 0
    local lastHourAggTime = 0
    local lastDayAggTime = 0
    local dim = "hour"
    local selectedKey = nil

    local function now() return tonumber(ctx.now) or 0 end

    local function trim(arr, maxPoints)
        while #arr > maxPoints do table.remove(arr, 1) end
    end

    function self.initTimeBase(t)
        t = tonumber(t) or now()
        lastSampleTime = t
        lastHourAggTime = t
        lastDayAggTime = t
    end

    local function currentValues()
        local values = {}
        for _, t in ipairs(targets.list()) do
            if t.enabled and not t.stockError then
                local v = t.cur
                if v == nil then v = stock.get(t) end
                values[t.key] = tonumber(v) or 0
            end
        end
        return values
    end

    function self.sample(t, force)
        t = tonumber(t) or now()
        if not force and (t - lastSampleTime) < CONFIG.SAMPLE_INTERVAL then return false end
        lastSampleTime = t
        samples[#samples + 1] = {t = t, values = currentValues()}
        trim(samples, CONFIG.MAX_HISTORY_POINTS)
        return true
    end

    local function validSnapshot(s)
        if type(s) ~= "table" or type(s.values) ~= "table" then return nil end
        return {t = s.t, values = cfg.clone(s.values)}
    end

    function self.aggregate(t)
        t = tonumber(t) or now()
        if (t - lastHourAggTime) >= CONST.REPORT_CONST.HOUR_INTERVAL then
            lastHourAggTime = t
            local snap = validSnapshot(samples[#samples]) or {t = t, values = currentValues()}
            snap.t = t
            hour[#hour + 1] = snap
            trim(hour, CONST.REPORT_CONST.MAX_HOUR_POINTS)
        end
        if (t - lastDayAggTime) >= CONST.REPORT_CONST.DAY_INTERVAL then
            lastDayAggTime = t
            local snap = validSnapshot(hour[#hour]) or validSnapshot(samples[#samples]) or {t = t, values = currentValues()}
            snap.t = t
            day[#day + 1] = snap
            trim(day, CONST.REPORT_CONST.MAX_DAY_POINTS)
        end
    end

    -- 近 1 小时库存变化（最早一条 1 小时内采样 vs 当前值）；无基准返回 nil
    function self.delta1h(key, t)
        t = tonumber(t) or now()
        local windowStart = t - 3600
        local ref, refT = nil, nil
        for i = 1, #samples do
            local s = samples[i]
            local v = s.values and s.values[key]
            if v ~= nil and s.t >= windowStart then
                if not refT or s.t < refT then
                    ref = tonumber(v)
                    refT = s.t
                end
            end
        end
        if ref == nil then return nil end
        local target = targets.get(key)
        local cur
        if target then
            if target.stockError then return nil end
            cur = tonumber(target.cur)
            if cur == nil then cur = tonumber(samples[#samples] and samples[#samples].values and samples[#samples].values[key]) end
        else
            cur = tonumber(samples[#samples] and samples[#samples].values and samples[#samples].values[key])
        end
        if cur == nil then return nil end
        return cur - ref
    end

    function self.overview()
        local out = {}
        for _, t in ipairs(targets.list()) do
            out[#out + 1] = {
                key = t.key,
                label = t.label,
                cur = not t.stockError and (tonumber(t.cur) or 0) or nil,
                goal = targets.displayGoal(t),
                delta1h = self.delta1h(t.key),
            }
        end
        return out
    end

    function self.detail()
        local key = selectedKey
        local points = {}
        if key then
            for _, s in ipairs(samples) do
                local v = s.values and s.values[key]
                if v ~= nil then points[#points + 1] = {t = s.t, v = tonumber(v) or 0} end
            end
        end
        return {key = key, points = points}
    end

    local function series(agg)
        local labels = {}
        local order = {}
        for _, t in ipairs(targets.list()) do
            if labels[t.key] == nil then
                labels[t.key] = t.label or t.key
                order[#order + 1] = t.key
            end
        end
        for _, snap in ipairs(agg) do
            local values = snap.values or {}
            local ks = {}
            for k in pairs(values) do ks[#ks + 1] = k end
            table.sort(ks, function(a, b) return tostring(a) < tostring(b) end)
            for _, k in ipairs(ks) do
                if labels[k] == nil then
                    labels[k] = k
                    order[#order + 1] = k
                end
            end
        end
        local out = {}
        for _, k in ipairs(order) do
            local points = {}
            for _, snap in ipairs(agg) do
                local v = snap.values and snap.values[k]
                if v ~= nil then points[#points + 1] = {t = snap.t, v = tonumber(v) or 0} end
            end
            if #points > 0 or targets.get(k) then
                out[#out + 1] = {key = k, label = labels[k], points = points}
            end
        end
        return out
    end

    function self.report(period, key)
        if key and (period == "hour" or period == "day") then
            local points = {}
            for _, snap in ipairs(period == "hour" and hour or day) do
                local v = snap.values and snap.values[key]
                if v ~= nil then points[#points + 1] = {t = snap.t, v = tonumber(v) or 0} end
            end
            return {dim = period, [period] = {{key = key, points = points}}}
        end
        return {dim = dim, hour = series(hour), day = series(day)}
    end

    function self.setDim(d)
        if d == "hour" or d == "day" then
            dim = d
            return true
        end
        return false, "dim 必须是 hour 或 day"
    end

    function self.getDim() return dim end

    function self.setSelected(key)
        if key ~= nil and type(key) ~= "string" then return false, "key 必须是字符串或 nil" end
        selectedKey = key
        return true
    end

    function self.getSelected() return selectedKey end

    function self.collectSaveData()
        return {
            samples = samples,
            hour = hour,
            day = day,
            dim = dim,
            selectedKey = selectedKey,
            lastSampleTime = lastSampleTime,
            lastHourAggTime = lastHourAggTime,
            lastDayAggTime = lastDayAggTime,
        }
    end

    function self.applyLoadData(data, t)
        t = tonumber(t) or now()
        if type(data) ~= "table" then
            self.initTimeBase(t)
            return
        end
        samples = type(data.samples) == "table" and data.samples or {}
        hour = type(data.hour) == "table" and data.hour or {}
        day = type(data.day) == "table" and data.day or {}
        dim = data.dim == "day" and "day" or "hour"
        selectedKey = type(data.selectedKey) == "string" and data.selectedKey or nil
        lastSampleTime = tonumber(data.lastSampleTime) or t
        lastHourAggTime = tonumber(data.lastHourAggTime) or t
        lastDayAggTime = tonumber(data.lastDayAggTime) or t
        trim(samples, CONFIG.MAX_HISTORY_POINTS)
        trim(hour, CONST.REPORT_CONST.MAX_HOUR_POINTS)
        trim(day, CONST.REPORT_CONST.MAX_DAY_POINTS)
    end

    function self.pointCounts()
        return {samples = #samples, hour = #hour, day = #day}
    end

    return self
end

return {new = new}
