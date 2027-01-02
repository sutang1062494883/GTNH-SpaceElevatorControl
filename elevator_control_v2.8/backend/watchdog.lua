local cfg = require("config")
local CONFIG = cfg.CONFIG
local M = {}

function M.stopTimeout(active, allowed)
    if active == true and allowed == false then
        -- 关许可只阻止下一轮，当前 64 秒配方还需收尾和状态轮询时间。
        return math.max(CONFIG.STOP_TIMEOUT, 75)
    end
    return CONFIG.STOP_TIMEOUT
end

local function detail(rec, target, reason, elapsed, retries, untilTime)
    local f = rec and rec.feedback or {}
    return {
        device = rec and rec.label, address = rec and rec.address, kind = rec and rec.kind or target.kind,
        key = target.key, label = target.label, para = target.batch or target.para,
        active = f.active, allowed = f.allowed, progress = f.progress, maxProgress = f.maxProgress,
        reason = reason, elapsed = math.max(0, math.floor(elapsed)), retries = retries or 0,
        limit = CONFIG.RETRY_LIMIT, suspendedUntil = untilTime,
    }
end

local function new(devices, alerts, log)
    local self = {}
    local function raise(rec, target, code, sev, reason, elapsed, retries, action, untilTime)
        local d = detail(rec, target, reason, elapsed, retries, untilTime)
        local msg = (d.device or "设备组") .. " / " .. target.label .. "：" .. reason .. "，" .. action
        alerts.raise(code, sev, msg, code .. ":" .. target.key .. ":" .. (d.address or "group"), d)
        if log then log("[反馈] " .. msg) end
    end

    function self.start(side, target, now)
        side.watch = {start = now, key = target.key, nodes = {}}
        side.stopWatch, side.faults = nil, 0
        side.activeCount, side.machineActive = 0, false
        side.watch.probation = target.retryingStall
    end

    function self.stop(side, now)
        if not side.stopWatch then
            side.stopWatch = {start = now, warned = {}, target = side.active or side.switching or
                {key = side.kind, label = side.label, kind = side.kind}}
        end
        side.watch, side.faults = nil, 0
        side.machineActive, side.activeCount = false, 0
    end

    function self.reset(t)
        t.retries, t.failedSince, t.retryDue, t.lastFault = nil, nil, nil, nil
        t.retryingStall, t.escalated = nil, nil
    end

    function self.expire(t, now)
        if t.suspendedUntil and now >= t.suspendedUntil then
            t.suspendedUntil, t.lastFault = nil, nil
            t.retryDue = now
            if log then log("[恢复] " .. t.label .. " 挂起结束，重新参与调度") end
            return true
        end
    end

    function self.failed(side, target, now, reason, rec, code, since)
        local attempts = target.retries or 0
        target.failedSince = target.failedSince or since or now
        target.lastFault = reason
        if code == "PROGRESS_STALLED" then target.retryingStall = true end
        local elapsed = now - target.failedSince
        if attempts >= CONFIG.RETRY_LIMIT then
            target.suspendedUntil = now + CONFIG.SUSPEND_SECONDS
            local action = "重试 " .. attempts .. " 次，挂起 " .. CONFIG.SUSPEND_SECONDS .. " 秒"
            raise(rec, target, "TARGET_SUSPENDED", "error", reason, elapsed, attempts, action, target.suspendedUntil)
            target.retries, target.failedSince, target.retryDue = nil, nil, nil
            target.retryingStall, target.escalated = nil, nil
        else
            target.retries = attempts + 1
            if rec and rec.feedback then rec.feedback.retries = target.retries end
            local sev = (elapsed >= 60 or code == "UNEXPECTED_STOP" or code == "WORK_DENIED") and "error" or "warn"
            raise(rec, target, code, sev, reason, elapsed, attempts + 1,
                "重试 " .. (attempts + 1) .. "/" .. CONFIG.RETRY_LIMIT)
        end
        side.wake = true
    end

    local function read(rec, method, kind)
        if not rec.proxy or not rec.proxy[method] then return nil end
        local optional = kind == "number"
        local ok, value = devices.safe(optional and rec.proxy or rec, method)
        if ok and type(value) == kind then return value end
    end

    local function observe(rec, now)
        local f = {active = read(rec, "isMachineActive", "boolean"), allowed = read(rec, "isWorkAllowed", "boolean"),
            status = "空闲", problem = false, retries = 0, time = now}
        if f.active then
            f.progress = read(rec, "getWorkProgress", "number")
            f.maxProgress = read(rec, "getWorkMaxProgress", "number")
            f.status = "运行中"
        end
        if f.active == nil or f.allowed == nil then f.status = "未知" end
        rec.feedback = f
        return f
    end

    local function stopping(side, rec, f, now)
        local stop = side.stopWatch
        if not stop then return end
        if f.active == false and f.allowed == false then return end
        if f.active == nil or f.allowed == nil then return true end
        f.status = f.allowed and "停机中" or "收尾中"
        if now - stop.start >= M.stopTimeout(f.active, f.allowed) then
            f.status, f.problem = "停机超时", true
            if not stop.warned[rec.address] then
                stop.warned[rec.address] = true
                local reason = f.allowed and "工作许可未关闭" or "本轮工作收尾超时"
                local action = f.allowed and "请检查工作许可" or "请检查配方进度"
                raise(rec, stop.target, "STOP_TIMEOUT", "error", reason, now - stop.start, 0, action)
            end
        end
        return true
    end

    local function check(node, f, now)
        if f.active == nil or f.allowed == nil then
            node.idleSince, node.progressAt, node.probeAt, node.stalled = nil, nil, nil, nil
            return
        end
        if not f.allowed then
            node.deniedAt = node.deniedAt or now
            f.status = "许可关闭"
            if now - node.start >= CONFIG.STATUS_REFRESH_INTERVAL then return "WORK_DENIED", "工作许可被关闭" end
            return
        end
        node.deniedAt = nil
        if not f.active then
            f.status = node.seen and "停转" or "启动中"
            node.progressAt, node.probeAt, node.stalled = nil, nil, nil
            node.idleSince = node.idleSince or (node.seen and now or node.start)
            if node.seen and now - node.idleSince >= 15 then return "UNEXPECTED_STOP", "运行中停转 ≥15 秒" end
            if not node.seen and now - node.idleSince >= CONFIG.START_TIMEOUT then
                f.status = "未启动"
                return "START_TIMEOUT", "启动超时 " .. CONFIG.START_TIMEOUT .. " 秒"
            end
            return
        end
        node.idleSince, node.seen = nil, true
        if f.progress and f.maxProgress and f.maxProgress > 0 then
            if not node.progressAt or node.progress ~= f.progress or node.maximum ~= f.maxProgress then
                if node.progressAt then node.moved = true end
                node.progressAt, node.progress, node.maximum = now, f.progress, f.maxProgress
                node.probeAt, node.stalled = nil, nil
            elseif now - node.progressAt >= math.max(15, CONFIG.START_TIMEOUT) then
                if node.stalled then return "PROGRESS_STALLED", "工作进度持续不变" end
                -- 只在采样相位与配方周期错开时相信停滞读数。
                node.probeAt = node.probeAt or now + 0.1
            end
        else
            node.progressAt, node.probeAt, node.stalled = nil, nil, nil
        end
    end

    function self.probe(side, now)
        local watch = side.watch
        if not watch then return end
        for _, node in pairs(watch.nodes) do
            if node.probeAt and now >= node.probeAt and not node.rec.gone then
                local p = read(node.rec, "getWorkProgress", "number")
                local max = read(node.rec, "getWorkMaxProgress", "number")
                node.probeAt = nil
                if p and p == node.progress and max == node.maximum then
                    local ticks = math.floor((now - node.progressAt) * 20 + 0.5)
                    node.stalled = ticks % max ~= 0
                    if not node.stalled then node.progressAt = now end
                else node.progressAt, node.stalled, node.moved = nil, nil, p ~= nil end
            end
        end
    end

    local function failureTime(node, code)
        if code == "UNEXPECTED_STOP" then return node.idleSince end
        if code == "WORK_DENIED" then return node.deniedAt end
        if code == "PROGRESS_STALLED" then return node.progressAt end
        return node.start
    end

    local function partial(target, rec, node, now, code, reason, restart)
        local f = rec.feedback
        f.problem = true
        if node.paused then
            if now < node.paused then f.status = "暂缓重试"; return end
            node.retries, node.paused, node.failedSince = 0, nil, nil
        end
        node.failedSince = node.failedSince or failureTime(node, code) or now
        local duration = now - node.failedSince
        if node.retries >= CONFIG.RETRY_LIMIT then
            node.paused = now + CONFIG.SUSPEND_SECONDS
            raise(rec, target, "PARTIAL_FAILURE", "error", reason, duration, node.retries,
                "其余设备继续，单机暂缓重试", node.paused)
            return
        end
        node.retries = node.retries + 1
        if code == "PROGRESS_STALLED" then node.probation = true end
        f.retries = node.retries
        raise(rec, target, code, code == "START_TIMEOUT" and duration < 60 and "warn" or "error", reason, duration,
            node.retries, "单机重试 " .. node.retries .. "/" .. CONFIG.RETRY_LIMIT)
        local ok, err = restart(rec, false)
        if not ok then
            raise(rec, target, "RETRY_BLOCKED", "error", err, now - node.start, node.retries, "等待重新检查")
        end
        node.stopping, node.start = true, now
    end

    function self.poll(side, list, target, now, restart, supply)
        local watch = side.watch
        local faults, active, healthy, allowed, pendingStop = {}, 0, 0, false, false
        local proven = false
        for _, rec in ipairs(list) do observe(rec, now) end
        local feeding = supply and supply.observe(target, list, watch)
        for _, rec in ipairs(list) do
            local f = rec.feedback
            if f.active then active = active + 1 end
            if f.allowed then allowed = true end
            if side.stopWatch then
                if stopping(side, rec, f, now) then pendingStop = true end
            elseif watch and target and watch.key == target.key then
                local node = watch.nodes[rec.address] or {start = watch.start, retries = 0, rec = rec}
                watch.nodes[rec.address] = node
                f.label, f.retries = target.label, math.max(node.retries, target.retries or 0)
                if node.stopping then
                    f.status, f.problem = "重试中", true
                    if f.active == false and f.allowed == false then
                        local ok, err = restart(rec, true)
                        if not ok then raise(rec, target, "RETRY_BLOCKED", "error", err, now - node.start, node.retries, "单机复检失败") end
                        watch.nodes[rec.address] = {start = now, retries = node.retries, rec = rec, probation = node.probation, failedSince = node.failedSince}
                    elseif now - node.start >= M.stopTimeout(f.active, f.allowed) then
                        node.stopping = nil
                        faults[#faults+1] = {rec=rec, node=node, code="STOP_TIMEOUT", reason="重试前停机超时"}
                    end
                elseif feeding and f.allowed == true and f.active == false then
                    f.status = feeding
                    node.idleSince = node.idleSince or now
                    node.progressAt, node.probeAt, node.stalled = nil, nil, nil
                else
                    local code, reason = check(node, f, now)
                    if code then
                        f.problem = true
                        if code == "PROGRESS_STALLED" then f.status = "停滞" end
                        faults[#faults+1] = {rec=rec, node=node, code=code, reason=reason}
                    elseif f.active and f.allowed then
                        healthy = healthy + 1
                        if node.moved or not node.progressAt then proven = true end
                        if not node.probation or node.moved or not node.progressAt then
                            if node.retries > 0 and log then log("[恢复] " .. rec.label .. " 已运行") end
                            node.retries, node.paused, node.probation, node.failedSince = 0, nil, nil, nil
                        end
                    end
                end
            end
        end
        if not pendingStop then side.stopWatch = nil end
        side.total, side.activeCount, side.faults = #list, active, #faults
        side.machineActive, side.workAllowed = active > 0, allowed
        if not watch or not target or #list == 0 then return end
        for _, rec in ipairs(list) do
            local node = watch.nodes[rec.address]
            if node and rec.feedback.status == "未知" then
                node.unknownSince = node.unknownSince or now
                if not node.readAlert and now - node.unknownSince >= CONFIG.START_TIMEOUT then
                    node.readAlert = true
                    raise(rec, target, "FEEDBACK_UNKNOWN", "warn", "设备运行状态不可读", now - node.unknownSince,
                        node.retries, "请检查连接")
                end
            elseif node then node.unknownSince, node.readAlert = nil, nil end
        end
        if healthy > 0 then
            if not watch.probation or proven then
                if target.retries and log then log("[恢复] " .. target.label .. " 已运行") end
                self.reset(target)
                watch.probation = nil
            end
            for _, fault in ipairs(faults) do
                partial(target, fault.rec, fault.node, now, fault.code, fault.reason, restart)
            end
        elseif #faults == #list then
            local f = faults[1]
            for i = 2, #faults do
                local other = faults[i]
                raise(other.rec, target, other.code, "warn", other.reason, now - other.node.start,
                    target.retries or 0, "整组未运行")
            end
            return f, failureTime(f.node, f.code) or watch.start
        elseif #faults > 0 then
            for _, fault in ipairs(faults) do
                if not fault.node.reported then
                    fault.node.reported = true
                    raise(fault.rec, target, fault.code, "warn", fault.reason, now - fault.node.start,
                        fault.node.retries, "等待其他设备反馈")
                end
            end
        elseif not feeding and target.failedSince and not target.escalated and now - target.failedSince >= 60 and active == 0 then
            for _, rec in ipairs(list) do
                if rec.feedback.active == false then
                    raise(rec, target, "START_TIMEOUT", "error", "持续未运行", now - target.failedSince,
                        target.retries, "正在恢复")
                    target.escalated = true
                    break
                end
            end
        end
    end
    return self
end

M.new = new
return M
