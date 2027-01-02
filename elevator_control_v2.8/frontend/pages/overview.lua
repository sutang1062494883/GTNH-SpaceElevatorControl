local Theme = require("theme")
local W = require("widgets")
local C, rect = Theme.C, W.rect
local M = {}

local function channel(dc, ctx, r, kind, current)
    local side = (ctx.snap.sides or {})[kind] or {}
    local a, sw = side.active, side.switching
    local item = kind == "item"
    local color = item and C.PURPLE or C.CYAN
    local total, count = side.total or 0, side.activeCount or 0
    local partial = count > 0 and count < total
    local status = sw and "切换中" or partial and (count .. "/" .. total .. "运行") or
        (side.faults or 0) > 0 and "异常" or side.machineActive and "运行中" or a and "启动中" or "停机"
    local fg = (sw or partial or (side.faults or 0) > 0) and C.YELLOW or side.machineActive and C.GREEN or C.DIM
    local name = (sw or a or {}).label or "暂无任务"
    local standby
    if ctx.snap.running and total > 0 and not (a or sw or side.machineActive or side.workAllowed) then
        for _, t in pairs(current) do
            if t.kind == kind then
                if not t.holding or t.stockError or t.limitError or t.suspendedUntil then standby = nil; break end
                if not standby or t.ratio - t.restartPercent / 100 < standby.ratio - standby.restartPercent / 100 then standby = t end
            end
        end
        if standby then name, status, fg = standby.label, "待机", C.CYAN end
    end
    local feeding = item and a and current[a.key] and current[a.key].supplyState
    if feeding and not sw and not side.machineActive then status, fg = feeding, C.YELLOW end
    local label = item and "轨道矿机" or "轨道泵"
    if ctx.L.compact then
        dc:fill(r.x, r.y, r.w, r.h, " ", C.TEXT, C.PANEL)
        W.text(dc, r.x + 1, r.y, r.w - 10, label, color, C.PANEL)
        W.text(dc, r.x + r.w - 9, r.y, 8, status, fg, C.PANEL, "right")
        W.text(dc, r.x + 1, r.y + 1, r.w - 2, name, C.BRIGHT, C.PANEL)
        return
    end
    W.frame(dc, r, label, color)
    local x, y, w = r.x + 4, r.y + 2, r.w - 8
    local nameW = math.max(17, math.min(w - 35, Theme.wlen(name) + 1))
    W.text(dc, x, y, nameW, name, C.BRIGHT, C.PANEL)
    local info = "等待调度"
    if standby then
        info = standby.restartPercent == 100 and "低于目标即补充" or ("降至 " .. standby.restartPercent .. "% 自动补充")
    end
    if sw then
        info = (sw.phase == "drone" and "更换无人机" or "等待停机") .. "  " .. math.max(0, math.ceil(sw.deadline - ctx.snap.time)) .. " 秒"
    elseif feeding then
        info = (ctx.snap.supply.status or feeding) .. " " .. Theme.fmtTime(current[a.key].supplyElapsed)
    elseif a then
        info = item and ("无人机 T" .. a.droneLevel .. "   /   距离 " .. a.distance) or ("星球 " .. a.planet .. "   /   气体 " .. a.gas)
    end
    W.text(dc, x + nameW + 1, y, w - nameW - 12, info, C.DIM, C.PANEL)
    W.text(dc, x + w - 10, y, 10, "● " .. status, fg, C.PANEL, "right")
    local t = standby or a and current[a.key]
    if t and not sw then
        W.progress(dc, x, y + 3, w - 26, t.ratio, {fg = color, bg = C.PANEL})
        W.text(dc, x + w - 25, y + 3, 7, Theme.progressPercent(t.ratio or 0), color, C.PANEL, "right")
        W.text(dc, x + w - 17, y + 3, 17, Theme.shortNum(t.cur) .. " / " .. Theme.shortNum(t.goal), C.TEXT, C.PANEL, "right")
        ctx.addHit(r, "overview.target", t.key)
    end
end

local function sidebar(dc, ctx, r, fluids, items)
    local snap = ctx.snap
    local counts, healthy = {}, true
    for _, dev in ipairs((snap.devices or {}).list or {}) do
        local n = counts[dev.kind] or {0, 0}
        n[2] = n[2] + 1
        if dev.state == "online" then n[1] = n[1] + 1 else healthy = false end
        counts[dev.kind] = n
    end
    local h = math.min(16, r.h - 11)
    local top = rect(r.x, r.y, r.w, h)
    W.frame(dc, top, "设备状态")
    local ready = (snap.wizard or {}).hardwareOK
    local status = not ready and "设备缺失" or healthy and "全部在线" or "存在异常"
    W.text(dc, r.x + r.w - 17, r.y, 14, " " .. status .. " ", ready and healthy and C.GREEN or C.YELLOW, C.PANEL, "right")
    for i, def in ipairs({{"pump", "轨道泵"}, {"miner", "轨道矿机"}, {"transposer", "转运器"}, {"me", "ME 接口"}, {"fluid_if", "流体接口"}}) do
        local n = counts[def[1]] or {0, 0}
        local color = n[2] == 0 and C.DIM or n[1] == n[2] and C.GREEN or C.RED
        local y = r.y + 1 + math.floor((i - 0.5) * (h - 2) / 5)
        dc:text(r.x + 4, y, "●", color, C.PANEL)
        W.text(dc, r.x + 7, y, r.w - 22, def[2], C.TEXT, C.PANEL)
        W.text(dc, r.x + r.w - 14, y, 10, n[1] .. " / " .. n[2], color, C.PANEL, "right")
    end
    ctx.addHit(top, "tab.switch", "devices")
    local x, y, w = r.x + 4, r.y + h + 1, r.w - 8
    local height = r.h - h - 1
    W.frame(dc, rect(r.x, y, r.w, height), "快捷操作")
    local half = math.floor(w / 2) - 1
    local bh = height >= 11 and 3 or 1
    ctx.button(rect(x, y + 2, w, bh), snap.running and "管理目标" or "启动调度", snap.running and "tab.switch" or "start.open", "targets", {primary = true})
    ctx.button(rect(x, y + 3 + bh, half, bh), snap.running and "停止调度" or "管理目标", snap.running and "stop.open" or "tab.switch", "targets", {fg = snap.running and C.YELLOW or C.CYAN})
    ctx.button(rect(x + half + 2, y + 3 + bh, w - half - 2, bh), "重扫设备", "overview.rescan")
    W.text(dc, x, y + height - 2, w, "流体 " .. fluids .. "    /    物品 " .. items, C.DIM, C.PANEL, "center")
end

local function inventory(dc, ctx, r, list, done, producing)
    local st, snap, full = ctx.state, ctx.snap, ctx.L.full
    local x, y, w = r.x, r.y, r.w
    if full then
        W.frame(dc, r, "库存监控")
        W.text(dc, x + w - 26, y, 23, " " .. done .. " / " .. #list .. " 达标 ", C.GREEN, C.PANEL, "right")
    else
        dc:fill(x, y, w, r.h, " ", C.TEXT, C.PANEL)
    end
    if #list == 0 then
        local cy = y + math.floor(r.h / 2)
        W.text(dc, x + 1, cy - 2, w - 2, "暂无启用目标", C.DIM, C.PANEL, "center")
        ctx.button(rect(x + math.floor(w / 2) - 10, cy, 20, full and 3 or 1), "设置生产目标", "tab.switch", "targets", {primary = true})
        return
    end
    local bh, rowH = full and 3 or 1, full and 3 or (r.h > 12 and 2 or 1)
    local firstY = y + (full and 2 or 1)
    local nav = y + r.h - bh - (full and 1 or 0)
    local per = math.max(1, math.min(8, math.floor((nav - firstY) / rowH)))
    local interval = (snap.tunables or {}).ROTATE_SECONDS or 0
    local now = snap.time or 0
    if interval > 0 and #st.modals == 0 and not st.diagnostics then
        st.nextRotate = st.nextRotate or now + interval
        if now >= st.nextRotate then
            st.pages.overview = (st.pages.overview or 1) % math.ceil(#list / per) + 1
            st.nextRotate = now + interval
        end
    end
    local p, count, first, last = W.paginate(#list, st.pages.overview, per)
    st.pages.overview = p
    local function cells(yy, t, bg)
        local accent = t and (t.kind == "item" and C.PURPLE or C.CYAN) or C.DIM
        local color = t and C.BRIGHT or C.DIM
        local ratio = t and (t.ratio or (t.cur and t.cur / t.goal) or 0) or 0
        local status, fg = "状态", C.DIM
        if t then
            if t.suspendedUntil then status, fg = "挂起", C.YELLOW
            elseif t.supplyState and not producing[t.key] then
                status, fg = t.supplyState == "等待补料" and "等补料" or t.supplyState == "耗材未知" and "未知" or "补料中", C.YELLOW
            elseif (t.retries or 0) > 0 then status, fg = "重试中", C.YELLOW
            elseif t.stockError or t.limitError then status, fg = "ME异常", C.RED
            elseif t.waiting then status, fg = "待机", C.CYAN
            elseif t.holding and t.satisfied then status, fg = "达标", C.GREEN
            elseif t.capped then status, fg = "已限采", C.YELLOW
            elseif t.planError then status, fg = "无方案", C.YELLOW
            elseif producing[t.key] == "partial" then status, fg = "部分", C.YELLOW
            elseif producing[t.key] then status, fg = "生产中", C.GREEN
            elseif ratio >= 1 then status, fg = "达标", C.GREEN
            else status = "待补充" end
            dc:text(x + 1, yy, "▌", accent, bg)
        end
        local progress = full and w >= 88
        local tail = progress and 39 or 10
        local nameW = w - tail - (w < 58 and 27 or 37)
        W.text(dc, x + 3, yy, nameW, t and t.label or "目标", color, bg)
        if w >= 58 then W.text(dc, x + nameW + 4, yy, 7, status, fg, bg) end
        W.text(dc, x + w - tail - 24, yy, 10, t and Theme.shortNum(t.cur) or "库存", color, bg, "right")
        W.text(dc, x + w - tail - 12, yy, 10, t and Theme.shortNum(t.goal) or "目标量", C.DIM, bg, "right")
        if progress and t then W.progress(dc, x + w - 35, yy, 22, ratio, {fg = accent, bg = bg}) end
        if progress and not t then W.text(dc, x + w - 34, yy, 12, "完成比例", C.DIM, bg) end
        local value = progress and "" or "进度"
        if t then
            value = t.stockError and "--" or Theme.progressPercent(ratio)
            if t.suspendedUntil then value, accent = Theme.fmtTime(t.remaining), C.YELLOW end
        end
        W.text(dc, x + w - 10, yy, 8, value, accent, bg, "right")
    end
    cells(firstY - 1, nil, C.PANEL)
    for i = first, last do
        local t, yy = list[i], firstY + (i - first) * rowH
        local bg = i % 2 == 1 and C.ROW or C.PANEL
        dc:fill(x + 1, yy, w - 2, rowH, " ", C.TEXT, bg)
        cells(yy + math.floor((rowH - 1) / 2), t, bg)
        ctx.addHit(rect(x + 1, yy, w - 2, rowH), "overview.target", t.key, {kind = "row", id = t.key})
    end
    W.pager(dc, ctx, rect(x + 3, nav, w - 6, bh), "overview", p, count)
end

function M.render(dc, ctx)
    local snap, r, full = ctx.snap, ctx.L.content, ctx.L.full
    local list, current, producing = {}, {}, {}
    local done, fluids = 0, 0
    for _, t in ipairs(snap.targets or {}) do
        if t.enabled and t.goal > 0 then
            current[t.key] = t
            list[#list + 1] = t
            if t.kind == "fluid" then fluids = fluids + 1 end
            if t.ratio and t.ratio >= 1 then done = done + 1 end
        end
    end
    for _, side in pairs(snap.sides or {}) do
        if side.machineActive and side.active and not side.switching then
            producing[side.active.key] = (side.activeCount or 0) < (side.total or 0) and "partial" or true
        end
    end
    table.sort(list, function(a, b)
        local ra, rb = a.ratio or math.huge, b.ratio or math.huge
        if ra == rb then return a.key < b.key end
        return ra < rb
    end)
    local x, w, y = full and 3 or 1, r.w - (full and 4 or 0), r.y
    local half, h = math.floor((w - 2) / 2), full and 8 or 2
    channel(dc, ctx, rect(x, y, half, h), "fluid", current)
    channel(dc, ctx, rect(x + half + 2, y, w - half - 2, h), "item", current)
    y = y + h
    if not full then
        ctx.button(rect(x, y, half, 1), snap.running and "停止调度" or "启动调度", snap.running and "stop.open" or "start.open", nil, {primary = not snap.running})
        ctx.button(rect(x + half + 2, y, half, 1), "管理目标", "tab.switch", "targets")
    end
    y = y + 1
    local left = full and math.floor(w * 2 / 3) or w
    local height = r.y + r.h - y
    inventory(dc, ctx, rect(x, y, left, height), list, done, producing)
    if full then sidebar(dc, ctx, rect(x + left + 2, y, w - left - 2, height), fluids, #list - fluids) end
end

return M
