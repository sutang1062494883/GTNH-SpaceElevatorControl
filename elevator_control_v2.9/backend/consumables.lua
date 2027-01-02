local cfg = require("config")
local C = cfg.CONFIG
local M = {}

-- GTNH 中文维基 2.9.3 太空采矿配方，修订 1331162，CC BY-NC-SA 3.0。合并相同输入的等级。
-- https://gtnh.huijiwiki.com/wiki/Data:Versions/GTNH/2.9.3/Recipes/gtnhintergalactic/GTNEIDefaultHandler_spaceMining/0.json
local materials = {
    {"钢", 305, 1, 2}, {"钛", 28, 3, 4}, {"钨钢", 316, 5, 6}, {"硅岩", 324, 7, 8},
    {"硅岩合金", 325, 9}, {"中子素", 129, 10}, {"宇宙中子素", 982, 11},
    {"无尽", 397, 12}, {"超时空金属", 581, 13},
}
local drill, rod = "gregtech:gt.metaitem.02", "gregtech:gt.metaitem.01"
local groups = {}
for i, m in ipairs(materials) do
    m.label, m.tiers = m[1], "T" .. m[3] .. (m[4] and ("/" .. m[4]) or "")
    m.head, m.stick = 8000 + m[2], 23000 + m[2]
    for tier = m[3], m[4] or m[3] do groups[tier] = i end
end

function M.new(ctx, stock, devices, alerts, log)
    local self = {}
    local cache, deferred, current = {}, {}, nil
    local function enabled() return stock.routes().supply ~= nil end
    local function read(id, ttl)
        local m, row, now = materials[id], cache[id], ctx.now
        if row and now - row.time < ttl then return row end
        local heads, e1 = stock.getSupply(drill, m.head)
        local rods, e2 = stock.getSupply(rod, m.stick)
        row = {time = now, drill = heads, rod = rods, error = e1 or e2}
        if heads ~= nil and rods ~= nil then row.ready = heads >= 4 and rods >= 4 end
        cache[id] = row
        return row
    end
    local function reason(id, row)
        local what = row.drill < 4 and (row.rod < 4 and "钻头和杆" or "钻头") or "杆"
        return materials[id].label .. what .. "不足"
    end
    local function message(text) if log then log("[耗材] " .. text) end end
    local function notify(entry, row)
        local seconds = math.floor(ctx.now - entry.since)
        local severity = seconds >= C.SUPPLY_CRITICAL and "error" or seconds >= C.SUPPLY_WARN and "warn" or nil
        if severity and entry.severity ~= severity then
            entry.severity = severity
            local msg = entry.label .. "：" .. reason(entry.id, row) .. "，已等 " .. seconds .. " 秒"
            alerts.raise("SUPPLY_LOW", severity, msg, "materials:" .. entry.id)
            message(msg)
        end
    end
    function self.reset()
        cache, deferred, current = {}, {}, nil
    end
    function self.invalidate() cache = {} end
    function self.refresh()
        if not enabled() then return false, "请先绑定耗材子网" end
        local count = 0
        for i = 1, #materials do if read(i, 0).ready ~= nil then count = count + 1 end end
        if count == 0 then return false, cache[1].error or "耗材子网不可读" end
        return true
    end
    function self.forget()
        current = nil
    end

    -- 每轮使用同一份机组反馈。仅在有许可、没运行时替代空闲超时检测。
    function self.observe(target, records, watch)
        if not target or not watch or not enabled() then self.forget(); return end
        local id = groups[target.droneLevel]
        if not id then self.forget(); return end
        if current and (current.id ~= id or current.key ~= target.key) then self.forget() end
        local idle, active = 0, 0
        for _, rec in ipairs(records) do
            local f = rec.feedback
            if f.active then active = active + 1 end
            if f.allowed == true and f.active == false then idle = idle + 1 end
        end
        local row = read(id, idle > 0 and 5 or 30)
        if row.ready == nil and not watch.supplyError then
            alerts.raise("SUPPLY_READ", "warn", "耗材子网不可读：" .. tostring(row.error), "supply:read")
        end
        watch.supplyError = row.ready == nil
        if idle == 0 then
            if current and active > 0 then message(target.label .. " 恢复运行") end
            self.forget()
            return
        end
        local now = ctx.now
        if row.ready == nil then
            if current then current.unknown, current.all, current.grace = true, false, nil end
        elseif row.ready then
            if not current then return end
            current.unknown, current.all = nil, false
            if not current.grace then
                current.grace = now + C.SUPPLY_GRACE
                message(target.label .. " 耗材已到，等待启动")
            end
            if now >= current.grace then self.forget(); return end
        else
            if not current then
                current = {key = target.key, label = target.label, id = id, since = now}
                message(target.label .. "：" .. reason(id, row) .. "，保留工作许可")
            end
            current.unknown, current.grace = nil, nil
            current.all = idle == #records
            current.reason = reason(id, row)
            notify(current, row)
        end
        if current then
            return current.unknown and "耗材未知" or current.grace and "补料恢复" or "等待补料"
        end
    end

    function self.retarget(old, target)
        if current and current.key == old then
            current.key, current.label = target.key, target.label
        end
    end

    function self.waiting(key) return current and current.key == key end
    function self.due()
        return current and current.all and ctx.now - current.since >= C.SUPPLY_WAIT and
            ctx.now >= (current.nextCheck or 0)
    end
    function self.update(targets)
        local wake = false
        for id, entry in pairs(deferred) do
            local t = targets.get(entry.key)
            if not t or not targets.effective(t) or groups[t.droneLevel] ~= id then
                deferred[id] = nil
            else
                local row = read(id, 5)
                if row.ready then
                    deferred[id], wake = nil, true
                    message(materials[id].label .. "耗材已补齐，恢复候选")
                elseif row.ready == false then entry.unknown = nil; notify(entry, row)
                else entry.unknown = true end
            end
        end
        return wake
    end
    function self.deferred(t)
        local entry = deferred[groups[t.droneLevel]]
        if entry and entry.key == t.key then return entry end
    end
    function self.allow(target, tracked)
        if not enabled() or (tracked and tracked.key == target.key) then return true end
        local id = groups[target.droneLevel]
        if not id or deferred[id] then return false end
        if current then
            if not self.due() or id == current.id then return false end
            return read(id, 5).ready == true
        end
        -- 已有任务时不为明确缺料的目标换机；首次开机仍让机器尝试取料。
        return not tracked or read(id, 10).ready == true
    end
    function self.choose(best, plan, original, originalPlan, miners)
        if not current or not original then return best, plan end
        if not self.due() then return original, originalPlan end
        current.nextCheck = ctx.now + 5
        if not best or not plan then return original, originalPlan end
        local id = groups[plan.drone]
        if id == current.id or not read(id, 0).ready then return original, originalPlan end
        local row = read(current.id, 0)
        if row.ready ~= false then return original, originalPlan end
        for _, rec in ipairs(miners) do
            local ok, active = devices.safe(rec, "isMachineActive")
            local readOK, allowed = devices.safe(rec, "isWorkAllowed")
            if not ok or active ~= false or not readOK or allowed ~= true then return original, originalPlan end
        end
        deferred[current.id] = current
        message(current.label .. " 缺料，切换至 " .. best.label)
        self.forget()
        return best, plan
    end
    function self.state(t)
        if not t or t.kind ~= "item" then return end
        local entry = current and current.key == t.key and current or self.deferred(t)
        if not entry then return end
        local label = entry.unknown and "耗材未知" or entry.grace and "补料恢复" or "等待补料"
        return label, math.max(0, math.floor(ctx.now - entry.since))
    end
    function self.snapshot(active)
        local rows = {}
        local id = active and groups[active.droneLevel]
        for i,m in ipairs(materials) do
            local row = cache[i] or {}
            rows[i] = {label=m.label, tiers=m.tiers, active=i==id, drill=row.drill, rod=row.rod,
                drillId=drill .. ":" .. m.head, rodId=rod .. ":" .. m.stick, ready=row.ready, error=row.error,
                age=row.time and math.floor(ctx.now-row.time)}
        end
        local text = enabled() and "耗材监测已开启" or "未启用耗材监测"
        if current then
            text = current.unknown and "耗材子网不可读" or current.grace and "补料已到，等待启动" or current.reason
        elseif id and cache[id] and cache[id].error then text = "耗材子网不可读" end
        return {routes=stock.routes(), interfaces=stock.interfaces(), rows=rows, wait=C.SUPPLY_WAIT, warn=C.SUPPLY_WARN,
            critical=C.SUPPLY_CRITICAL, grace=C.SUPPLY_GRACE, status=text, elapsed=current and math.floor(ctx.now-current.since)}
    end
    return self
end
return M
