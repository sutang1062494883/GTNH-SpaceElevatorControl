-- backend/alerts.lua
-- 告警总线：同 dedupKey 合并计数，banner 取最严重未确认，列表上限 100。
local unpack = table.unpack or unpack
local cfg = require("config")

local SEV_RANK = {info = 1, warn = 2, error = 3, critical = 4}

local function new(env, ctx)
    local self = {}
    local list = {}       -- 有序数组（插入顺序）
    local byId = {}
    local seq = 0
    local maxAlerts = cfg.CONST.ALERT_MAX or cfg.CONFIG.ALERT_MAX or 100

    local function now() return tonumber(ctx.now) or 0 end

    local function evictOverflow()
        while #list > maxAlerts do
            local victimIdx = nil
            for i = 1, #list do
                if list[i].acked then victimIdx = i break end
            end
            if not victimIdx then victimIdx = 1 end
            local victim = table.remove(list, victimIdx)
            byId[victim.id] = nil
        end
    end

    function self.raise(code, sev, msg, dedupKey, detail)
        if not SEV_RANK[sev] then sev = "info" end
        code = tostring(code or "UNKNOWN")
        msg = tostring(msg or "")
        dedupKey = dedupKey or code
        local existing = nil
        for i = 1, #list do
            if list[i].dedupKey == dedupKey then
                existing = list[i]
                break
            end
        end
        if existing then
            existing.count = existing.count + 1
            existing.time = now()
            existing.code = code
            existing.msg = msg
            existing.detail = detail
            if SEV_RANK[sev] > SEV_RANK[existing.sev] then existing.sev = sev end
            existing.acked = false
            return existing
        end
        seq = seq + 1
        local a = {
            id = seq, sev = sev, code = code, msg = msg,
            time = now(), count = 1, acked = false, dedupKey = dedupKey, detail = detail,
        }
        list[#list + 1] = a
        byId[a.id] = a
        evictOverflow()
        return a
    end

    local function findAlert(id)
        if id == nil then return nil end
        local direct = byId[id]
        if direct then return direct end
        local s = tostring(id)
        for i = 1, #list do
            if tostring(list[i].id) == s then return list[i] end
        end
        return nil
    end

    function self.ack(id)
        local a = findAlert(id)
        if not a then return false, "告警不存在" end
        a.acked = true
        return true
    end

    function self.ackAll()
        local n = 0
        for i = 1, #list do
            if not list[i].acked then
                list[i].acked = true
                n = n + 1
            end
        end
        return n
    end

    function self.banner()
        local best = nil
        for i = 1, #list do
            local a = list[i]
            if not a.acked then
                if not best then
                    best = a
                else
                    local ra, rb = SEV_RANK[a.sev] or 0, SEV_RANK[best.sev] or 0
                    if ra > rb or (ra == rb and (a.time > best.time or (a.time == best.time and a.id > best.id))) then
                        best = a
                    end
                end
            end
        end
        if not best then return nil end
        return {
            id = best.id, sev = best.sev, code = best.code, msg = best.msg,
            time = best.time, count = best.count,
        }
    end

    local function sortedList()
        local out = {}
        for i = 1, #list do out[i] = list[i] end
        table.sort(out, function(a, b)
            local ra, rb = SEV_RANK[a.sev] or 0, SEV_RANK[b.sev] or 0
            if ra ~= rb then return ra > rb end
            if a.time ~= b.time then return a.time > b.time end
            return a.id > b.id
        end)
        return out
    end

    function self.snapshot()
        local items = {}
        local sl = sortedList()
        for i = 1, #sl do
            local a = sl[i]
            items[i] = {
                id = a.id, sev = a.sev, code = a.code, msg = a.msg,
                time = a.time, count = a.count, acked = a.acked, detail = a.detail and cfg.clone(a.detail),
            }
        end
        return {banner = self.banner(), list = items}
    end

    function self.count() return #list end
    function self.unackedCount()
        local n = 0
        for i = 1, #list do if not list[i].acked then n = n + 1 end end
        return n
    end

    function self.clear()
        list = {}
        byId = {}
    end

    return self
end

return {new = new}
