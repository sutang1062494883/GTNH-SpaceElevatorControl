-- ui_chart.lua
-- 图表：总览柱状（库存变化）/ 目标趋势折线 / 详细报表折线
local unicode = require("unicode")
local computer = require("computer")
local utils = require("utils")
local UI = require("ui_config")
local targets = require("targets")
local ui_draw = require("ui_draw")

local ui_chart = {}

local function blendColor(c1, c2, t)
    t = math.max(0, math.min(1, t))
    local r1, g1, b1 = math.floor(c1 / 65536) % 256, math.floor(c1 / 256) % 256, c1 % 256
    local r2, g2, b2 = math.floor(c2 / 65536) % 256, math.floor(c2 / 256) % 256, c2 % 256
    return math.floor(r1 + (r2 - r1) * t) * 65536
        + math.floor(g1 + (g2 - g1) * t) * 256
        + math.floor(b1 + (b2 - b1) * t)
end

local function drawGridArea(area)
    local x0, y0 = area.x + 2, area.y + 2
    local w, h = area.w - 4, area.h - 4
    if w < 10 or h < 4 then return end
    UI.gpu.setForeground(0x2a3a5a)
    for i = 0, 3 do
        local y = y0 + math.floor(h * i / 4)
        UI.gpu.fill(x0, y, w, 1, "·")
    end
    for i = 0, 4 do
        local x = x0 + math.floor(w * i / 4)
        for y = 0, h - 1 do UI.gpu.set(x, y0 + y, "·") end
    end
    UI.gpu.setForeground(0x64748b)
    UI.gpu.fill(x0, y0 + h - 1, w, 1, "─")
    for i = 0, h - 1 do UI.gpu.set(x0 - 1, y0 + i, "│") end
    UI.gpu.set(x0 - 1, y0 + h - 1, "└")
end

local function drawLineChart(area, values, times, lineColor, fillColor)
    local x0, y0 = area.x + 2, area.y + 2
    local w, h = area.w - 4, area.h - 4
    if w < 10 or h < 4 then return end
    UI.gpu.setBackground(UI.COLORS.BG)
    UI.gpu.fill(x0, y0, w, h, " ")
    local n = #values
    if n < 2 then
        ui_draw.drawText(x0 + math.floor((w - 8) / 2), y0 + math.floor(h / 2), "数据采集中...", UI.COLORS.TEXT_YELLOW)
        return
    end
    local minVal, maxVal = math.huge, -math.huge
    for _, v in ipairs(values) do
        if v < minVal then minVal = v end
        if v > maxVal then maxVal = v end
    end
    if minVal == maxVal then maxVal = minVal + 1 end
    drawGridArea(area)
    local points = {}
    for i = 1, n do
        local px = x0 + math.floor((i - 1) / (n - 1) * (w - 1))
        local py = y0 + h - 1 - math.floor((values[i] - minVal) / (maxVal - minVal) * (h - 1))
        points[i] = { x = px, y = py }
    end
    if fillColor then
        UI.gpu.setForeground(fillColor)
        for i = 1, n - 1 do
            local p1, p2 = points[i], points[i + 1]
            for y = math.max(p1.y, p2.y), y0 + h - 1 do
                UI.gpu.fill(p1.x, y, p2.x - p1.x + 1, 1, "░")
            end
        end
    end
    UI.gpu.setForeground(lineColor)
    for i = 1, n - 1 do
        local p1, p2 = points[i], points[i + 1]
        if p1.x == p2.x then
            for y = math.min(p1.y, p2.y), math.max(p1.y, p2.y) do UI.gpu.set(p1.x, y, "█") end
        else
            local steps = math.abs(p2.x - p1.x)
            for s = 0, steps do
                local x = p1.x + math.floor((p2.x - p1.x) * s / steps)
                local y = p1.y + math.floor((p2.y - p1.y) * s / steps)
                UI.gpu.set(x, y, "█")
            end
        end
    end
    UI.gpu.setForeground(UI.COLORS.TEXT_YELLOW)
    ui_draw.drawText(x0 - 1, y0, utils.formatShortNumber(maxVal))
    ui_draw.drawText(x0 - 1, y0 + h - 1, utils.formatShortNumber(minVal))
    local now = computer.uptime()
    for _, idx in ipairs({ 1, math.floor(n / 2) + 1, n }) do
        local timeDiff = now - times[idx]
        local label = timeDiff < 60 and ((idx == n) and "现在" or "刚刚")
            or string.format("-%dm", math.floor(timeDiff / 60))
        local labelX = points[idx].x - math.floor(unicode.wlen(label) / 2)
        labelX = math.max(x0, math.min(labelX, x0 + w - unicode.wlen(label)))
        ui_draw.drawText(labelX, y0 + h, label, UI.COLORS.TEXT)
    end
end

local function drawBarChart(area, changes, labels)
    local x0, y0 = area.x + 2, area.y + 3
    local w, h = area.w - 4, area.h - 4
    if h < 5 or w < 20 or #changes == 0 then return end
    UI.gpu.setBackground(UI.COLORS.BG)
    UI.gpu.fill(x0, y0, w, h, " ")
    local maxAbs = 1
    for _, d in ipairs(changes) do maxAbs = math.max(maxAbs, math.abs(d)) end
    drawGridArea(area)
    local zeroY = y0 + math.floor(h / 2)
    UI.gpu.setForeground(UI.COLORS.TEXT_CYAN)
    UI.gpu.fill(x0, zeroY, w, 1, "─")
    local slotW = math.floor(w / #changes)
    local barW = math.max(1, math.min(slotW - 2, 3))
    for i, delta in ipairs(changes) do
        local centerX = x0 + math.floor((i - 0.5) * slotW)
        local barX = centerX - math.floor(barW / 2)
        local barH = math.floor(math.abs(delta) / maxAbs * (h / 2 - 1))
        local topColor = delta >= 0 and UI.COLORS.TEXT_GREEN or UI.COLORS.TEXT_RED
        local bottomColor = delta >= 0 and 0x064e3b or 0x450a0a
        for step = 0, barH - 1 do
            local color = blendColor(topColor, bottomColor, step / math.max(1, barH - 1))
            UI.gpu.setBackground(color)
            local yPos = delta >= 0 and (zeroY - barH + step) or (zeroY + barH - step)
            UI.gpu.fill(barX, yPos, barW, 1, " ")
        end
        UI.gpu.setBackground(UI.COLORS.BG)
        local label = delta > 0 and "+" .. utils.formatShortNumber(delta) or utils.formatShortNumber(delta)
        local labelY = delta >= 0 and (zeroY - barH - 1) or (zeroY + barH + 1)
        if labelY >= y0 and labelY < y0 + h then
            ui_draw.drawText(centerX - math.floor(unicode.wlen(label) / 2), labelY, label, topColor)
        end
        ui_draw.drawText(centerX - math.floor(unicode.wlen(labels[i]) / 2), y0 + h, labels[i], UI.COLORS.TEXT)
    end
end

-- 总览柱状图：当前页目标的库存变化
function ui_chart.drawChartPanel()
    local area = UI.areas.chart
    UI.gpu.setBackground(UI.COLORS.BG)
    UI.gpu.fill(area.x, area.y, area.w, area.h, " ")
    ui_draw.drawBorder(area.x, area.y, area.w, area.h)
    if UI.chartMode == "overview" then
        ui_draw.drawText(area.x + 2, area.y + 1, "库存变化(1h)", UI.COLORS.TEXT_CYAN)
        if #UI.historyData < 2 then
            ui_draw.drawText(area.x + 4, area.y + math.floor(area.h / 2), "数据采集中...", UI.COLORS.TEXT_YELLOW)
            return
        end
        local first, last = UI.historyData[1], UI.historyData[#UI.historyData]
        local changes, labels = {}, {}
        local list = targets.list()
        local startIdx = (UI.page - 1) * 10 + 1
        for i = startIdx, math.min(#list, startIdx + 7) do
            local t = list[i]
            changes[#changes + 1] = (last.values[t.key] or 0) - (first.values[t.key] or 0)
            local short = unicode.sub(t.label, 1, 3)
            labels[#labels + 1] = short
        end
        drawBarChart(area, changes, labels)
    else
        local t = UI.currentDetailKey and targets.get(UI.currentDetailKey)
        ui_draw.drawText(area.x + 2, area.y + 1,
            t and ("趋势：" .. t.label) or "趋势", UI.COLORS.TEXT_CYAN)
        if not t then return end
        local data, times = {}, {}
        for _, s in ipairs(UI.historyData) do
            data[#data + 1] = s.values[t.key] or 0
            times[#times + 1] = s.time
        end
        drawLineChart(area, data, times, UI.COLORS.TEXT_CYAN, nil)
    end
end

-- 详细报表页
function ui_chart.drawReportPanel()
    local area = UI.areas.report
    UI.gpu.setBackground(UI.COLORS.BG)
    UI.gpu.fill(area.x, area.y, area.w, area.h, " ")
    ui_draw.drawBorder(area.x, area.y, area.w, area.h)
    ui_draw.drawText(area.x + 2, area.y + 1, "详细报表", UI.COLORS.TEXT_CYAN)

    local rp = UI.reportPanel
    local toolY = area.y + 3
    rp.buttons = {}
    rp.buttons.timeHour = { x = area.x + 3, y = toolY, w = 12, h = 1, action = "time_hour" }
    rp.buttons.timeDay = { x = area.x + 16, y = toolY, w = 10, h = 1, action = "time_day" }
    ui_draw.drawButton(area.x + 3, toolY, 12, "近24小时",
        rp.timeDimension == "hour" and UI.COLORS.TEXT_CYAN or UI.COLORS.TEXT,
        rp.timeDimension == "hour" and UI.COLORS.BTN_BG_HOVER or UI.COLORS.BTN_BG)
    ui_draw.drawButton(area.x + 16, toolY, 10, "近7天",
        rp.timeDimension == "day" and UI.COLORS.TEXT_CYAN or UI.COLORS.TEXT,
        rp.timeDimension == "day" and UI.COLORS.BTN_BG_HOVER or UI.COLORS.BTN_BG)

    -- 目标切换
    local list = targets.list()
    if #list > 0 then
        if not rp.viewKey or not targets.get(rp.viewKey) then rp.viewKey = list[1].key end
        local t = targets.get(rp.viewKey)
        rp.buttons.prevTarget = { x = area.x + 30, y = toolY, w = 5, h = 1, action = "rt_prev" }
        rp.buttons.nextTarget = { x = area.x + 56, y = toolY, w = 5, h = 1, action = "rt_next" }
        ui_draw.drawButton(area.x + 30, toolY, 5, "◀")
        local name = t and t.label or "?"
        if unicode.wlen(name) > 19 then name = unicode.sub(name, 1, 18) .. "~" end
        ui_draw.drawText(area.x + 36, toolY, name, UI.COLORS.TEXT_CYAN)
        ui_draw.drawButton(area.x + 56, toolY, 5, "▶")
    end

    local chartY = toolY + 2
    local chartH = area.y + area.h - chartY - 2
    local chartX, chartW = area.x + 3, area.w - 6
    if chartH < 4 or chartW < 20 then return end
    local src = rp.timeDimension == "hour" and UI.hourData or UI.dayData
    if not rp.viewKey then
        ui_draw.drawText(chartX + 4, chartY + math.floor(chartH / 2), "暂无监控目标", UI.COLORS.TEXT_YELLOW)
        return
    end
    local data, times = {}, {}
    for _, s in ipairs(src) do
        data[#data + 1] = s.values[rp.viewKey] or 0
        times[#times + 1] = s.time
    end
    if #data < 2 then
        local tip = rp.timeDimension == "hour"
            and "近24小时数据采集中，请运行满20分钟后查看"
            or "近7天数据采集中，请运行满12小时后查看"
        ui_draw.drawText(chartX + math.floor((chartW - unicode.wlen(tip)) / 2),
            chartY + math.floor(chartH / 2), tip, UI.COLORS.TEXT_YELLOW)
        return
    end
    drawLineChart({ x = chartX, y = chartY, w = chartW, h = chartH }, data, times,
        UI.COLORS.TEXT_GREEN, blendColor(0x22c55e, UI.COLORS.BG, 0.7))
end

return ui_chart
