local unpack = table.unpack or unpack
-- pages/charts.lua
-- 图表页：1h 柱状总览 / 选中目标趋势折线 / 小时与日维度报表摘要。
-- 数据全部来自 snapshot.charts 与 snapshot.targets。

local Theme = require("theme")
local Widgets = require("widgets")

local M = {}

local function arr(t) return type(t) == "table" and t or {} end
local function tbl(t) return type(t) == "table" and t or nil end
local function s(v) return v ~= nil and tostring(v) or "" end

local function drawGrid(dc, x0, y0, w, h, bg)
    if w < 4 or h < 3 then return end
    for gy = y0, y0 + h - 1, math.max(2, math.floor(h / 3)) do
        dc:fill(x0, gy, w, 1, "·", Theme.C.PANEL, bg)
    end
    dc:fill(x0, y0 + h - 1, w, 1, "─", Theme.C.DIM, bg)
    dc:fill(x0, y0, 1, h, "│", Theme.C.DIM, bg)
    dc:text(x0, y0 + h - 1, "└", Theme.C.DIM, bg, 1)
end

local function drawLineChart(dc, rect, points, color)
    points = arr(points)
    local x0, y0 = rect.x, rect.y
    local w, h = math.floor(rect.w), math.floor(rect.h)
    if w < 8 or h < 4 then return end
    drawGrid(dc, x0, y0, w, h - 1, Theme.C.BG)
    local plotW, plotH = w - 1, h - 2
    if plotH < 2 then plotH = 1 end

    local vals = {}
    local minV, maxV = math.huge, -math.huge
    for i, p in ipairs(points) do
        if type(p) == "table" and tonumber(p.v) then
            local v = tonumber(p.v)
            vals[#vals + 1] = v
            if v < minV then minV = v end
            if v > maxV then maxV = v end
        end
    end
    local n = #vals
    if n == 0 then
        dc:text(x0 + 3, y0 + math.floor(plotH / 2), "数据采集中...", Theme.C.YELLOW, Theme.C.BG, math.max(1, w - 4))
        return
    end
    if minV == maxV then maxV = minV + 1 end
    dc:text(1, y0, Theme.fit(Theme.shortNum(maxV), math.max(1, x0 - 2)), Theme.C.YELLOW, Theme.C.BG, math.max(1, x0 - 2))
    dc:text(1, y0 + plotH - 1, Theme.fit(Theme.shortNum(minV), math.max(1, x0 - 2)), Theme.C.YELLOW, Theme.C.BG, math.max(1, x0 - 2))

    local prevX, prevY = nil, nil
    for i = 1, n do
        local px = x0 + (n == 1 and math.floor(plotW / 2) or math.floor((i - 1) / (n - 1) * (plotW - 1)))
        local py = y0 + plotH - 1 - math.floor((vals[i] - minV) / (maxV - minV) * (plotH - 1))
        if prevX and prevY then
            dc:line(prevX, prevY, px, py, "█", color or Theme.C.GREEN, Theme.C.BG)
        else
            dc:text(px, py, "█", color or Theme.C.GREEN, Theme.C.BG, 1)
        end
        prevX, prevY = px, py
    end
    dc:text(x0 + 1, y0 + plotH, string.format("n=%d  min=%s  max=%s", n, Theme.shortNum(minV), Theme.shortNum(maxV)),
        Theme.C.DIM, Theme.C.BG, math.max(1, w - 1))
end

local function drawBarChart(dc, ctx, rect, items, mode)
    local x0, y0 = rect.x, rect.y
    local w, h = math.floor(rect.w), math.floor(rect.h)
    if w < 12 or h < 6 then return end
    local n = #items
    if n == 0 then
        dc:text(x0 + 3, y0 + 2, "暂无统计数据", Theme.C.DIM, Theme.C.BG, w - 4)
        return
    end
    -- 限制柱数以适配宽度（每根柱至少占 5 列含间距）
    local maxBars = math.max(1, math.floor(w / 5))
    local shown = math.min(n, maxBars)
    local plotH = h - 3
    local xStart = x0 + 7
    local plotW = w - 8
    local minV, maxV = 0, 0
    for i = 1, shown do
        local v = tonumber(items[i].val) or 0
        if v < minV then minV = v end
        if v > maxV then maxV = v end
    end
    if maxV == minV then maxV = minV + 1 end
    drawGrid(dc, xStart, y0, plotW, plotH, Theme.C.BG)
    local zeroY = y0 + math.floor(maxV / (maxV - minV) * (plotH - 1))
    dc:fill(xStart, zeroY, plotW, 1, "─", Theme.C.CYAN, Theme.C.BG)
    dc:text(1, y0, Theme.fit(Theme.shortNum(maxV), xStart - 2), Theme.C.YELLOW, Theme.C.BG, xStart - 2)
    dc:text(1, y0 + plotH - 1, Theme.fit(Theme.shortNum(minV), xStart - 2), Theme.C.YELLOW, Theme.C.BG, xStart - 2)

    local slotW = math.max(2, math.floor(plotW / shown))
    local barW = math.max(1, math.min(4, slotW - 2))
    for i = 1, shown do
        local it = items[i]
        local v = tonumber(it.val) or 0
        local frac = math.abs(v) / (maxV - minV)
        local bh = math.max(v ~= 0 and 1 or 0, math.floor(frac * (plotH - 1) + 0.5))
        local sx = xStart + (i - 1) * slotW + 1
        local topY = v >= 0 and (zeroY - bh) or zeroY
        if v >= 0 and topY < y0 then topY = y0 end
        if topY + bh - 1 > y0 + plotH - 1 then bh = math.max(1, y0 + plotH - topY) end
        local col = mode == "ratio" and Theme.C.CYAN or (v >= 0 and Theme.C.GREEN or Theme.C.RED)
        if bh > 0 then dc:fill(sx, topY, barW, bh, "█", col, Theme.C.BG) end
        local lab = Theme.usub(s(it.label or it.key), 1, math.max(1, slotW - 1))
        dc:text(sx, y0 + plotH + 1, lab, Theme.C.TEXT, Theme.C.BG, math.max(1, slotW - 1))
        if slotW >= 6 then
            dc:text(sx, y0 + plotH + 2, Theme.fit(Theme.shortNum(v), slotW - 1), col, Theme.C.BG, slotW - 1)
        end
        if it.key and bh >= 0 then
            ctx.addHit({ x = sx - 1, y = y0, w = math.max(1, slotW - 1), h = math.max(2, plotH) },
                "chart.selectKey", it.key, { kind = "bar", id = it.key })
        end
    end
end

local function currentDim(snap, state)
    if state.chartDim == "hour" or state.chartDim == "day" then return state.chartDim end
    local r = tbl(snap.charts) and snap.charts.report
    return (tbl(r) and r.dim == "day") and "day" or "hour"
end

local function renderToolbar(dc, ctx, L, dim)
    local y = L.content.y + 1
    local st = ctx.state
    local compact = L.compact
    local w1 = compact and 10 or 15
    ctx.button({ x = 2, y = y, w = w1, h = 2 }, compact and "总览柱" or "总览柱状",
        "chart.overview", nil, { selected = st.chartView ~= "detail" })
    local x = 2 + w1 + 1
    ctx.button({ x = x, y = y, w = 5, h = 2 }, "<", "chart.step", -1)
    x = x + 6
    ctx.button({ x = x, y = y, w = 5, h = 2 }, ">", "chart.step", 1)
    x = x + 7

    local wH = compact and 7 or 13
    local wD = compact and 7 or 12
    if x + wH + wD + 2 <= L.W then
        ctx.button({ x = x, y = y, w = wH, h = 2 }, compact and "24h" or "近24小时",
            "chart.dim", "hour", { selected = dim == "hour" })
        ctx.button({ x = x + wH + 1, y = y, w = wD, h = 2 }, compact and "7d" or "近7天",
            "chart.dim", "day", { selected = dim == "day" })
        x = x + wH + wD + 3
    end
    return x
end

local function renderFull(dc, ctx, L)
    local snap = ctx.snap
    local st = ctx.state
    local dim = currentDim(snap, st)
    local rightX = renderToolbar(dc, ctx, L, dim)

    local targets = arr(snap.targets)
    local detail = tbl(tbl(snap.charts) and snap.charts.detail) or {}
    local selKey = st.chartKey or detail.key

    if L.H >= 34 and L.W >= 100 then
        local cx = rightX + 1
        dc:text(cx, L.content.y + 1, "选中:", Theme.C.DIM, Theme.C.BG, 5)
        cx = cx + 6
        local shown = 0
        for _, t in ipairs(targets) do
            if type(t) == "table" and shown < 4 and cx + 16 <= L.W - 1 then
                ctx.button({ x = cx, y = L.content.y + 1, w = 16, h = 2 },
                    Theme.fit(s(t.label or t.key), 14), "chart.selectKey", t.key,
                    { selected = st.chartView == "detail" and selKey == t.key })
                cx = cx + 18
                shown = shown + 1
            end
        end
    end

    local boxY = (L.H >= 34 and L.W >= 100) and (L.content.y + 3) or (L.content.y + 3)
    local boxH = math.max(4, L.footer.y - boxY)
    local charts = tbl(snap.charts) or {}

    if st.chartView == "detail" and selKey then
        local label = s(selKey)
        for _, t in ipairs(targets) do
            if type(t) == "table" and t.key == selKey then label = s(t.label or selKey) break end
        end
        Widgets.panel(dc, { x = 1, y = boxY, w = L.W, h = boxH },
            "趋势: " .. label .. "  (点击上方目标或柱切换)")
        local pts = detail.points
        drawLineChart(dc, { x = 10, y = boxY + 3, w = L.W - 13, h = math.max(5, boxH - 9) }, pts, Theme.C.CYAN)
        local dimArr = arr(tbl(charts.report) and (dim == "day" and charts.report.day or charts.report.hour))
        local infoY = boxY + boxH - 4
        dc:text(3, infoY, string.format("报表维度: %s   报表序列数: %d", dim, #dimArr), Theme.C.DIM, Theme.C.BG, L.W - 6)
        if infoY + 2 < L.footer.y then
            local parts = {}
            for i = 1, math.min(5, #dimArr) do
                local sr = dimArr[i]
                if type(sr) == "table" then
                    local pcount = arr(sr.points)
                    parts[#parts + 1] = s(sr.label or sr.key) .. "(" .. #pcount .. "点)"
                end
            end
            dc:text(3, infoY + 2, Theme.fit("序列: " .. table.concat(parts, "  "), L.W - 6), Theme.C.CYAN, Theme.C.BG, L.W - 6)
        end
    else
        local ov = arr(charts.overview)
        local items = {}
        local hasDelta = false
        for _, o in ipairs(ov) do
            if type(o) == "table" then
                if o.delta1h ~= nil then hasDelta = true end
            end
        end
        local mode = hasDelta and "delta" or "ratio"
        for _, o in ipairs(ov) do
            if type(o) == "table" then
                local val = mode == "delta" and (tonumber(o.delta1h) or 0)
                    or (tonumber(o.goal) and tonumber(o.goal) > 0 and (tonumber(o.cur) or 0) / o.goal or 0)
                items[#items + 1] = { key = o.key, label = o.label or o.key, val = val }
            end
        end
        Widgets.panel(dc, { x = 1, y = boxY, w = L.W, h = boxH },
            mode == "delta" and "1h 库存变化柱状图 (点柱查看趋势)" or "目标完成率柱状图 (点柱查看趋势)")
        drawBarChart(dc, ctx, { x = 2, y = boxY + 2, w = L.W - 4, h = math.max(6, boxH - 5) }, items, mode)
    end
end

local function renderCompact(dc, ctx, L)
    local snap = ctx.snap
    local st = ctx.state
    local dim = currentDim(snap, st)
    renderToolbar(dc, ctx, L, dim)
    local boxY = L.content.y + 3
    local boxH = math.max(3, (L.footer.y - 1) - boxY + 1)
    dc:box(1, boxY, L.W, boxH, Theme.C.DIM, Theme.C.BG)
    local charts = tbl(snap.charts) or {}
    if st.chartView == "detail" and (st.chartKey or (tbl(charts.detail) and charts.detail.key)) then
        local detail = tbl(charts.detail) or {}
        drawLineChart(dc, { x = 7, y = boxY + 2, w = L.W - 9, h = math.max(4, boxH - 4) },
            detail.points, Theme.C.CYAN)
    else
        local ov = arr(charts.overview)
        local items = {}
        for _, o in ipairs(ov) do
            if type(o) == "table" then
                items[#items + 1] = { key = o.key, label = o.label or o.key, val = tonumber(o.delta1h) or tonumber(o.cur) or 0 }
            end
        end
        if #items > 0 then
            drawBarChart(dc, ctx, { x = 1, y = boxY + 1, w = L.W - 2, h = math.max(5, boxH - 2) }, items, "delta")
        else
            dc:text(3, boxY + 1, "暂无图表数据", Theme.C.DIM, Theme.C.BG, L.W - 4)
        end
    end
end

function M.render(dc, ctx)
    if ctx.L.compact then renderCompact(dc, ctx, ctx.L) else renderFull(dc, ctx, ctx.L) end
end

return M
