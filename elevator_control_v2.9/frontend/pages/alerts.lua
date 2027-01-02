local Theme = require("theme")
local W = require("widgets")
local C = Theme.C
local M = {}

local function severity(alert)
    local _, text, fg = Theme.sevCode(alert.sev)
    if alert.sev == "critical" then fg = C.RED end
    return text, alert.acked and C.DIM or fg
end

local function toolbar(dc, ctx, frame, x, width, total, pending, wide, small)
    local filter = ctx.state.alertsUnackedOnly
    local y = frame.y + (wide and 2 or 1)
    local h = wide and 3 or 1
    local w = wide and 20 or (small and 12 or 16)
    local gap = wide and 2 or 1
    ctx.button(W.rect(x, y, w, h), "全部 " .. total, filter and "alerts.filter" or "alerts.noop", nil,
        {selected = not filter})
    ctx.button(W.rect(x + w + gap, y, w, h), "未确认 " .. pending, filter and "alerts.noop" or "alerts.filter", nil,
        {selected = filter})
    ctx.button(W.rect(x + width - w - (wide and 1 or 0), y, w, h), "确认全部", "alerts.ackAll", nil,
        {disabled = pending == 0, fg = C.CYAN})
    local line = y + h + (wide and 1 or 0)
    dc:fill(frame.x + 1, line, frame.w - 2, 1, "─", C.LINE, C.PANEL)
    dc:text(frame.x, line, "├", C.LINE, C.PANEL, 1)
    dc:text(frame.x + frame.w - 1, line, "┤", C.LINE, C.PANEL, 1)
    return line + (wide and 3 or 1)
end

local function drawRow(dc, ctx, r, alert, wide, small)
    local text, fg = severity(alert)
    local y = r.y + math.floor(r.h / 2)
    local levelX = r.x + (wide and 4 or 1)
    local timeX = r.x + (wide and 17 or 7)
    local msgX = r.x + (wide and 33 or (small and 6 or 18))
    local buttonH = wide and 3 or 1
    local buttonY = y - math.floor(buttonH / 2)
    local buttonW = wide and 20 or (small and 7 or 10)
    local detailW = wide and 18 or (small and 6 or 10)
    local ackX = r.x + r.w - buttonW - (wide and 3 or 0)
    local detailX = ackX - detailW - (wide and 3 or 1)
    dc:fill(r.x, r.y, r.w, r.h, " ", C.TEXT, C.ROW)
    dc:fill(r.x, r.y, 1, r.h, "▌", fg, C.ROW)
    W.text(dc, levelX, y, 4, text, fg, C.ROW)
    if not small then W.text(dc, timeX, y, msgX - timeX - 1, Theme.fmtTime(alert.time), C.DIM, C.ROW) end
    W.text(dc, msgX, y, detailX - msgX - 1, alert.msg, alert.acked and C.DIM or C.BRIGHT, C.ROW)
    ctx.button(W.rect(detailX, buttonY, detailW, buttonH), small and "详情" or "查看详情", "alerts.detail", alert)
    if alert.acked then
        W.text(dc, ackX, y, buttonW, "已确认", C.DIM, C.ROW, "center")
    else
        ctx.button(W.rect(ackX, buttonY, buttonW, buttonH), "确认", "alerts.ack", alert.id, {bg = C.SEL, fg = C.CYAN})
    end
end

function M.render(dc, ctx)
    local rect, st = ctx.L.content, ctx.state
    if rect.w < 46 or rect.h < 8 then
        W.text(dc, rect.x, rect.y, rect.w, "显示区域过小", C.DIM, C.BG, "center")
        return
    end
    local list = (ctx.snap.alerts or {}).list or {}
    local rows, pending = {}, 0
    for _, alert in ipairs(list) do
        if not alert.acked then pending = pending + 1 end
        if not st.alertsUnackedOnly or not alert.acked then rows[#rows + 1] = alert end
    end
    local wide = not ctx.L.compact and rect.w >= 120 and rect.h >= 28
    local small = ctx.L.tiny or rect.w < 74 or rect.h < 16
    local frame = W.rect(rect.x + 2, rect.y, rect.w - 4, rect.h)
    local pad = wide and 3 or (small and 1 or 2)
    local x, width = frame.x + pad, frame.w - 2 * pad
    W.frame(dc, frame, "告警记录", C.YELLOW)
    local top = toolbar(dc, ctx, frame, x, width, #list, pending, wide, small)
    local rowH = wide and 5 or (small and 1 or 3)
    local gap = wide and 2 or 1
    local navH = wide and 3 or 1
    local navY = frame.y + frame.h - 1 - navH
    local capacity = math.floor((navY - top + gap) / (rowH + gap))
    local page, pages, first, last = W.paginate(#rows, st.pages.alerts, capacity)
    st.pages.alerts = page
    if #rows == 0 then
        local empty = st.alertsUnackedOnly and "全部告警已确认" or "暂无告警记录"
        W.text(dc, x, math.floor((top + navY) / 2), width, empty, C.DIM, C.PANEL, "center")
    end
    for i = first, last do
        local y = top + (i - first) * (rowH + gap)
        drawRow(dc, ctx, W.rect(x, y, width, rowH), rows[i], wide, small)
    end
    W.pager(dc, ctx, W.rect(x, navY, width, navH), "alerts", page, pages)
end

local function wrap(lines, value, w, limit)
    local msg = tostring(value or ""):gsub("%s+", " ")
    while w > 2 and (not limit or #lines + 1 < limit) and Theme.wlen(msg) > w do
        local part = Theme.fit(msg, w):sub(1, -2)
        lines[#lines + 1] = part
        msg = msg:sub(#part + 1)
    end
    lines[#lines + 1] = msg
end

local function sensorReadings(dc, ctx, m, x, y, w, bottom)
    local lines = {}
    if m.sensorError then
        wrap(lines, "读取失败：" .. m.sensorError, w)
    else
        for _, value in ipairs(m.sensor) do wrap(lines, value, w) end
        if #lines == 0 then lines[1] = "设备未返回传感器数据" end
    end
    local st = ctx.state
    local page, pages, first, last = W.paginate(#lines, st.pages.sensor, bottom - y - 1)
    st.pages.sensor = page
    W.text(dc, x, y, 14, "当前传感器", C.CYAN, C.PANEL)
    W.pager(dc, ctx, W.rect(x + 14, y, w - 14, 1), "sensor", page, pages)
    for i = first, last do
        W.text(dc, x, y + 1 + i - first, w, lines[i], m.sensorError and C.RED or C.TEXT, C.PANEL)
    end
end

local function flag(value)
    if value == nil then return "未知" end
    return value and "是" or "否"
end

local deviceNames = {miner = "轨道矿机", pump = "轨道泵", item = "轨道矿机组", fluid = "轨道泵组"}
local suggestions = {
    WORK_DENIED = "建议检查工作许可、红石控制和外部开关",
    STOP_TIMEOUT = "建议核对工作许可，检查当前配方是否结束",
    PARAM_WRITE = "建议核对设备参数映射及组件连接",
}

local function diagnosis(dc, ctx, alert, x, y, w, gap)
    local d = alert.detail
    local device = d.device or deviceNames[d.kind]
    local addr = Theme.usub(d.address or "-", 1, w < 70 and 8 or 36)
    local addrW = Theme.wlen(addr)
    W.text(dc, x, y, w - addrW - 2, "设备  " .. device, C.BRIGHT, C.PANEL)
    W.text(dc, x + w - addrW, y, addrW, addr, C.DIM, C.PANEL)
    local target = d.label or d.key or "-"
    if d.key and d.key ~= target then target = target .. "  [" .. d.key .. "]" end
    W.text(dc, x, y + 1, w, "目标  " .. target, C.TEXT, C.PANEL)
    W.text(dc, x, y + 2, w, "运行 " .. flag(d.active) .. "  允许 " .. flag(d.allowed)
        .. "  进度 " .. (d.progress or "-") .. "/" .. (d.maxProgress or "-"), C.TEXT, C.PANEL)
    W.text(dc, x, y + 3, w, "持续 " .. Theme.fmtTime(d.elapsed) .. "  重试 " .. (d.retries or 0)
        .. "/" .. (d.limit or "-") .. "  编码 " .. (d.para or "-"), C.TEXT, C.PANEL)
    y = y + 4
    if d.suspendedUntil then
        local now = tonumber(ctx.snap.time)
        local remaining = now and math.ceil(d.suspendedUntil - now)
        local status = remaining and (remaining > 0 and "剩余 " .. Theme.fmtTime(remaining) or "已到期") or ""
        W.text(dc, x, y, w, "挂起截止 " .. Theme.fmtTime(d.suspendedUntil) .. "  " .. status, C.YELLOW, C.PANEL)
        y = y + 1
    end
    local miner = d.kind == "miner" or d.kind == "item"
    local advice = miner and "建议检查无人机、钻头与杆、等离子体、算力和输出空间"
        or "建议核对星球和气体参数，检查供电和储罐"
    W.text(dc, x, y + gap, w, suggestions[alert.code] or advice, C.YELLOW, C.PANEL)
    return y + gap + 1
end

function M.renderDetail(dc, ctx, m)
    local alert = m.alert
    local d = alert.detail
    local monitor = type(d) == "table" and deviceNames[d.kind] ~= nil
    local loaded = m.sensor or m.sensorError
    local text, fg = severity(alert)
    local title = monitor and "告警详情  |  运行诊断（告警时）" or "告警详情"
    local height = monitor and (loaded and 30 or 21) or 19
    local r = W.modalBox(dc, ctx, monitor and 92 or 80, height, title, {danger = fg == C.RED})
    local x, w = r.x + 2, r.w - 4
    local gap = monitor and r.h < 21 and 0 or 1
    local y = r.y + 1 + gap
    local buttonH = ctx.L.compact and 1 or 3
    local buttonY = r.y + r.h - buttonH - 1 - gap
    local info = "编号 " .. tostring(alert.id or "-")
    local stats = "时间  " .. Theme.fmtTime(alert.time) .. "    次数  " .. (alert.count or 1)
    if monitor then
        info = ctx.L.tiny and (info .. "  " .. Theme.fmtTime(alert.time) .. "  " .. (alert.count or 1) .. "次")
            or (info .. "    " .. stats)
    end
    dc:fill(r.x + 1, r.y + 1, r.w - 2, r.h - 2, " ", C.TEXT, C.PANEL)
    dc:fill(x, y, w, 1, " ", C.TEXT, C.ROW)
    W.text(dc, x + 1, y, 5, text, fg, C.ROW)
    W.text(dc, x + 7, y, w - 16, info, C.DIM, C.ROW)
    W.text(dc, x + w - 8, y, 7, alert.acked and "已确认" or "未确认", alert.acked and C.DIM or C.YELLOW, C.ROW)
    local code = "代码  " .. tostring(alert.code or "-")
    if monitor then
        y = y + 1 + gap
        W.text(dc, x, y, w, code .. "  " .. (d.reason or ""), C.CYAN, C.PANEL)
        y = y + 1
    else
        W.text(dc, x, y + 2, w, stats, C.TEXT, C.PANEL)
        W.text(dc, x, y + 3, w, code, C.CYAN, C.PANEL)
        y = y + 5
    end
    local lines = {}
    local limit = buttonY - y - 1
    if monitor then limit = gap == 1 and 2 or (loaded and 1 or 4) end
    wrap(lines, alert.msg, w, limit)
    for i, line in ipairs(lines) do W.text(dc, x, y + i - 1, w, line, C.BRIGHT, C.PANEL) end
    if monitor then
        y = diagnosis(dc, ctx, alert, x, y + #lines + gap, w, gap)
        if loaded then sensorReadings(dc, ctx, m, x, y + gap, w, buttonY) end
        if d.address and d.address ~= "" then
            ctx.button(W.rect(x, buttonY, 16, buttonH), loaded and "刷新传感器" or "读取传感器",
                "alerts.sensor", d.address, {fg = C.CYAN})
        end
    end
    ctx.button(W.rect(x + w - 14, buttonY, 14, buttonH), "关闭", "modal.close", nil, {fg = C.CYAN})
end

return M
