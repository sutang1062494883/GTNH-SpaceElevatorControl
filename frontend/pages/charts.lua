local Theme = require("theme")
local W = require("widgets")
local C = Theme.C
local M = {}

local periods = {
    { key = "recent", title = "近期", short = "近期", hint = "等待库存采样" },
    { key = "hour", title = "24 小时", short = "24h", span = 86400, hint = "每 10 分钟汇总一次" },
    { key = "day", title = "7 天", short = "7天", span = 604800, hint = "每 6 小时汇总一次" },
}

local function tbl(t)
    return type(t) == "table" and t or {}
end

local function number(v)
    local n = tonumber(v)
    if n and n > -math.huge and n < math.huge then return n end
end

local function short(v)
    if not v then return "-" end
    local a = math.abs(v)
    local unit, suffix = 1, ""
    if a >= 1e12 then unit, suffix = 1e12, "T"
    elseif a >= 1e9 then unit, suffix = 1e9, "G"
    elseif a >= 1e6 then unit, suffix = 1e6, "M"
    elseif a >= 1e3 then unit, suffix = 1e3, "K" end
    return string.format("%.2f", v / unit):gsub("%.?0+$", "") .. suffix
end

local function change(v)
    if not v then return "待采样", C.DIM end
    if v > 0 then return "+" .. short(v), C.GREEN end
    if v < 0 then return short(v), C.RED end
    return "0", C.TEXT
end

local function center(dc, r, text)
    W.text(dc, r.x, r.y + math.floor(r.h / 2), r.w, text, C.DIM, C.PANEL, "center")
end

local function metrics(dc, r, items, wide)
    local h, gap = wide and 3 or 1, wide and 3 or 1
    local step = (r.w + gap) / #items
    for i, item in ipairs(items) do
        local x = r.x + math.floor((i - 1) * step)
        local w = r.x + math.floor(i * step) - x - gap
        dc:fill(x, r.y, w, h, " ", C.TEXT, C.ROW)
        if wide then
            dc:fill(x, r.y, 1, h, "▌", item[3], C.ROW)
            W.text(dc, x + 3, r.y + 1, 8, item[1], C.DIM, C.ROW)
            W.text(dc, x + 11, r.y + 1, w - 14, item[2], item[3], C.ROW, "right")
        else
            W.text(dc, x, r.y, w, item[1] .. " " .. item[2], item[3], C.ROW, "center")
        end
    end
end

local function overview(dc, ctx, r, rows, wide, small)
    if #rows == 0 then
        center(dc, r, "暂无启用的监控目标")
        return
    end
    local up, down, flat, peak = 0, 0, 0, 0
    for _, row in ipairs(rows) do
        local v = number(row.delta1h)
        if v then
            peak = math.max(peak, math.abs(v))
            if v > 0 then up = up + 1
            elseif v < 0 then down = down + 1
            else flat = flat + 1 end
        end
    end
    metrics(dc, r, {
        { "增加", up, C.GREEN }, { "减少", down, C.RED },
        { "持平", flat, C.CYAN }, { "待采样", #rows - up - down - flat, C.DIM },
    }, wide)

    local gap = wide and 2 or 1
    local nameW = wide and 30 or math.floor(r.w * 0.26)
    local numW = wide and 15 or (small and 9 or 11)
    local curX = r.x + nameW + gap
    local goalX = curX + numW + gap
    local barX = small and goalX or goalX + numW + gap
    local deltaX = r.x + r.w - 1 - gap - numW
    local half = math.floor((deltaX - gap - barX - 1) / 2)
    local zero = barX + half
    local header = r.y + (wide and 4 or (small and 1 or 2))
    local firstY = header + (wide and 2 or 1)
    local rowH = wide and 3 or 1
    local navY = r.y + r.h - rowH
    local capacity = math.max(1, math.floor((navY - firstY) / rowH))
    local p, pages, first, last = W.paginate(#rows, ctx.state.pages.charts, capacity)
    ctx.state.pages.charts = p

    W.text(dc, r.x + 1, header, nameW - 1, "监控目标", C.DIM, C.PANEL)
    W.text(dc, curX, header, numW, "当前库存", C.DIM, C.PANEL, "right")
    if not small then W.text(dc, goalX, header, numW, "目标库存", C.DIM, C.PANEL, "right") end
    W.text(dc, deltaX, header, numW, "净变化", C.DIM, C.PANEL, "right")
    local limit = short(peak)
    local showLimit = peak > 0 and half >= #limit + 2
    W.text(dc, barX, header, half, showLimit and ("-" .. limit) or "-", C.RED, C.PANEL)
    W.text(dc, zero, header, 1, "0", C.DIM, C.PANEL)
    W.text(dc, zero + 1, header, half, showLimit and ("+" .. limit) or "+", C.GREEN, C.PANEL, "right")

    for i = first, last do
        local row = rows[i]
        local top = firstY + (i - first) * rowH
        local y = top + math.floor(rowH / 2)
        local bg = i % 2 == 1 and C.ROW or C.PANEL
        dc:fill(r.x, top, r.w, rowH, " ", C.TEXT, bg)
        local v = number(row.delta1h)
        local delta, color = change(v)
        local nameX = wide and 5 or 1
        if wide then W.text(dc, r.x + 1, y, 3, string.format("%02d", i), C.DIM, bg) end
        W.text(dc, r.x + nameX, y, nameW - nameX, row.label or row.key, C.BRIGHT, bg)
        W.text(dc, curX, y, numW, short(number(row.cur)), C.TEXT, bg, "right")
        if not small then W.text(dc, goalX, y, numW, short(number(row.goal)), C.PURPLE, bg, "right") end
        dc:fill(zero, top, 1, rowH, "│", C.LINE, bg)
        if v and v ~= 0 then
            local len = math.max(1, math.floor(math.abs(v) / peak * half + 0.5))
            dc:fill(v < 0 and zero - len or zero + 1, y, len, 1, "█", color, bg)
        end
        W.text(dc, deltaX, y, numW, delta, color, bg, "right")
        W.text(dc, r.x + r.w - 1, y, 1, ">", C.CYAN, bg)
        ctx.addHit(W.rect(r.x, top, r.w, rowH), "chart.selectKey", row.key, {kind = "bar", id = row.key})
    end
    W.pager(dc, ctx, W.rect(r.x, navY, r.w, rowH), "charts", p, pages)
end

local function toolbar(dc, ctx, r, period, wide, small, target, count, goal)
    local h = wide and 3 or 1
    local backW = wide and 14 or 6
    local stepW = wide and 10 or (small and 3 or 5)
    local tabW = wide and math.min(19, math.floor(r.w / 7)) or (small and 5 or 7)
    local tabsX = r.x + r.w - 3 * tabW - 2
    local stepsX = tabsX - 2 * stepW - (wide and 4 or 2)
    ctx.button(W.rect(r.x, r.y, backW, h), wide and "< 返回" or "返回", "chart.overview")
    local x = r.x + backW + (wide and 4 or 1)
    local infoW = stepsX - x - 1
    if goal and not small then
        local label = "目标 " .. short(goal)
        local w = Theme.wlen(label)
        if infoW >= w + 8 then
            W.text(dc, stepsX - w - 2, r.y + math.floor(h / 2), w, label, C.PURPLE, C.PANEL)
            infoW = infoW - w - 3
        end
    end
    W.text(dc, x, r.y + math.floor(h / 2), infoW, target.label or target.key, C.BRIGHT, C.PANEL)
    for i, step in ipairs({-1, 1}) do
        local label = step == -1 and "<" or ">"
        if wide then label = step == -1 and "上一项" or "下一项" end
        ctx.button(W.rect(stepsX + (i - 1) * (stepW + 1), r.y, stepW, h), label,
            "chart.step", step, {disabled = count < 2})
    end
    for i, option in ipairs(periods) do
        local left = tabsX + (i - 1) * (tabW + 1)
        ctx.button(W.rect(left, r.y, tabW, h), wide and option.title or option.short,
            "chart.dim", option.key, {selected = period == option})
    end
end

local function series(charts, key, period)
    if period.key == "recent" then
        local detail = tbl(charts.detail)
        if detail.key == key then return tbl(detail.points) end
    else
        for _, item in ipairs(tbl(tbl(charts.report)[period.key])) do
            if type(item) == "table" and item.key == key then return tbl(item.points) end
        end
    end
    return {}
end

local function samples(raw, now, span)
    local points, timed = {}, true
    local low, high = math.huge, -math.huge
    local previous
    local cutoff = span and now and now - span
    for i, sample in ipairs(raw) do
        local v = number(tbl(sample).v)
        local t = number(tbl(sample).t)
        if v and (not cutoff or not t or t >= cutoff) then
            if not t or (previous and t < previous) then timed = false end
            points[#points + 1] = { v = v, t = t, index = i }
            previous = t
            low, high = math.min(low, v), math.max(high, v)
        end
    end
    local first, last = points[1], points[#points]
    if timed and first and (#points == 1 or last.t - first.t >= 1) then
        now = math.max(now or last.t, last.t)
    else
        now = nil
    end
    return points, low, high, now
end

local function age(seconds)
    local s = math.floor(seconds + 0.5)
    if s == 0 then return "现在" end
    if s % 86400 == 0 and s > 86400 then return math.floor(s / 86400) .. "d" end
    if s >= 3600 then
        local m = math.floor(s / 60) % 60
        return math.floor(s / 3600) .. "h" .. (m > 0 and (m .. "m") or "")
    end
    if s >= 60 then return math.floor(s / 60) .. "m" .. (s % 60 > 0 and (s % 60 .. "s") or "") end
    return s .. "s"
end

local function curve(dc, x, y, points, timed, xAt, yAt)
    local first, last = points[1], points[#points]
    local cells = {}
    local function pixel(xx, yy)
        local row = math.floor(yy / 2)
        local line = cells[row]
        if not line then line = {}; cells[row] = line end
        local ch = yy % 2 == 0 and "▀" or "▄"
        line[xx] = line[xx] and line[xx] ~= ch and "█" or ch
    end
    local px, py
    for i, point in ipairs(points) do
        local f = #points == 1 and 0.5 or (i - 1) / (#points - 1)
        if timed and #points > 1 then f = (point.t - first.t) / (last.t - first.t) end
        local xx, yy = xAt(f), yAt(point.v)
        if i == 1 or point.index > points[i - 1].index + 1 then
            pixel(xx, yy)
        else
            local dx, dy = xx - px, yy - py
            local steps = math.max(dx, math.abs(dy))
            for k = 1, steps do
                pixel(px + math.floor(dx * k / steps + 0.5), py + math.floor(dy * k / steps + 0.5))
            end
        end
        px, py = xx, yy
    end
    for row, line in pairs(cells) do
        for col, ch in pairs(line) do dc:text(x + col, y + row, ch, C.CYAN, C.PANEL, 1) end
    end
    dc:text(x + px, y + math.floor(py / 2), "●", C.YELLOW, C.PANEL, 1)
end

local function plot(dc, r, points, low, high, now, goal, wide)
    local first, last = points[1], points[#points]
    if goal then low, high = math.min(low, goal), math.max(high, goal) end
    local span = high - low
    local pad = math.max(1, span > 0 and span / 4 or math.abs(high) / 10)
    local unit = 10 ^ math.max(0, math.floor(math.log(pad, 10)))
    local bottom = math.floor((low - pad) / unit) * unit
    if low >= 0 then bottom = math.max(0, bottom) end
    local top = math.ceil((high + pad) / unit) * unit
    local labelW = math.max(wide and 8 or 5, #short(bottom), #short(top), #short(goal))
    local x = r.x + labelW + (wide and 2 or 1)
    local w, h = r.x + r.w - x, r.h - (wide and 2 or 1)
    local function yAt(v)
        return math.floor((top - v) / (top - bottom) * (2 * h - 1) + 0.5)
    end
    local function xAt(f)
        return math.floor(f * (w - 1) + 0.5)
    end
    local goalY = goal and r.y + math.floor(yAt(goal) / 2)
    local divisions = math.max(1, math.min(4, math.floor((h - 1) / 3)))
    for i = 0, divisions do
        local y = r.y + math.floor((h - 1) * i / divisions + 0.5)
        if not goalY or math.abs(y - goalY) >= 2 then
            local label = short(top - (top - bottom) * i / divisions)
            W.text(dc, r.x, y, labelW, label, C.DIM, C.PANEL, "right")
            dc:fill(x, y, w, 1, "─", C.LINE, C.PANEL)
        end
    end
    if goalY then
        W.text(dc, r.x, goalY, labelW, short(goal), C.PURPLE, C.PANEL, "right")
        dc:text(x, goalY, string.rep("── ", math.ceil(w / 3)), C.PURPLE, C.PANEL, w)
    end
    local ticks = math.min(6, math.max(1, math.floor(w / 12)))
    ticks = math.min(ticks, now and math.floor(last.t - first.t) or #points - 1)
    local axisY = r.y + r.h - 1
    if not now then W.text(dc, r.x, axisY, labelW, "序号", C.DIM, C.PANEL, "right") end
    for i = 0, ticks do
        local f = ticks == 0 and 0.5 or i / ticks
        local label
        if now then
            label = age(now - first.t - (last.t - first.t) * f)
        else
            local index = math.floor(f * (#points - 1) + 0.5)
            if #points > 1 then f = index / (#points - 1) end
            label = tostring(index + 1)
        end
        local len = Theme.wlen(label)
        local left = math.max(0, math.min(xAt(f) - math.floor(len / 2), w - len))
        W.text(dc, x + left, axisY, len, label, C.DIM, C.PANEL)
    end
    curve(dc, x, r.y, points, now, xAt, yAt)
end

local function detail(dc, ctx, r, charts, target, count, wide, small)
    local dim = ctx.state.chartDim
    local period = dim == "day" and periods[3] or (dim == "hour" and periods[2] or periods[1])
    local goal = number(target.goal)
    if goal and goal <= 0 then goal = nil end
    toolbar(dc, ctx, r, period, wide, small, target, count, goal)
    local top = r.y + (wide and 4 or (small and 1 or 2))
    local content = W.rect(r.x, top, r.w, r.y + r.h - top)
    local raw = series(charts, target.key, period)
    local points, low, high, now = samples(raw, number(ctx.snap.time), period.span)
    local n = #points
    if n == 0 then
        center(dc, content, period.title .. "暂无数据  /  " .. period.hint)
        return
    end
    local delta, color = change(points[n].v - points[1].v)
    local items = {
        { "最新", short(points[n].v), C.CYAN },
        { wide and "净变化" or "净变", n > 1 and delta or "--", color },
    }
    if small then
        items[3] = { "目标", short(goal), C.PURPLE }
    else
        items[3] = { "最低", short(low), C.PURPLE }
        items[4] = { "最高", short(high), C.YELLOW }
    end
    metrics(dc, content, items, wide)
    local plotY = top + (wide and 5 or (small and 1 or 2))
    plot(dc, W.rect(r.x, plotY, r.w, r.y + r.h - plotY), points, low, high, now, goal, wide)
end

function M.render(dc, ctx)
    local rect = ctx.L.content
    if rect.w < 46 or rect.h < 8 then
        center(dc, rect, "显示区域过小")
        return
    end
    local charts = tbl(ctx.snap.charts)
    local key = ctx.state.chartKey or tbl(charts.detail).key
    local rows, selected = {}, nil
    for _, row in ipairs(tbl(ctx.snap.targets)) do
        if type(row) == "table" and row.enabled and row.key then
            rows[#rows + 1] = row
            if row.key == key and ctx.state.chartView == "detail" then selected = row end
        end
    end
    local wide = not ctx.L.compact and rect.w >= 120 and rect.h >= 28
    local small = ctx.L.tiny or rect.w < 74 or rect.h < 16
    local frame = W.rect(rect.x + 2, rect.y, rect.w - 4, rect.h)
    local pad = wide and 3 or (small and 1 or 2)
    local top = frame.y + (wide and 2 or 1)
    local r = W.rect(frame.x + pad, top, frame.w - 2 * pad - (wide and 1 or 0), frame.y + frame.h - top - 1)
    local title = selected and "库存趋势" or (small and "库存趋势  /  近 1 小时" or "库存趋势  /  近 1 小时  ·  点击目标查看明细")
    W.frame(dc, frame, title, C.CYAN)
    if selected then
        detail(dc, ctx, r, charts, selected, #rows, wide, small)
    else
        overview(dc, ctx, r, rows, wide, small)
    end
end

return M
