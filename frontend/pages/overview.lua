local unpack = table.unpack or unpack
-- pages/overview.lua
-- 总览页：运行状态、双通道摘要、目标状态分页列表、1h 变化条形图、首次引导入口。
-- 只读 snapshot，交互全部通过 action 注册命中，不碰 component。

local Theme = require("theme")
local Widgets = require("widgets")

local M = {}

local function arr(t) return type(t) == "table" and t or {} end
local function tbl(t) return type(t) == "table" and t or nil end
local function s(v) return v ~= nil and tostring(v) or "" end

local function channelText(name, ch, now)
    ch = tbl(ch) or {}
    local parts = {}
    local fg = Theme.C.TEXT
    if tbl(ch.switching) then
        local sw = ch.switching
        local left = sw.deadline and math.max(0, math.floor(tonumber(sw.deadline) - (tonumber(now) or 0))) or nil
        parts[#parts + 1] = string.format("[!]切换中:%s/%s%s", s(sw.label), s(sw.phase),
            left and string.format("(%ds)", left) or "")
        fg = Theme.C.YELLOW
    elseif tbl(ch.active) then
        parts[#parts + 1] = "[*]" .. s(ch.active.label or ch.active.key)
    else
        parts[#parts + 1] = "[ ]无激活目标"
    end
    parts[#parts + 1] = ch.machineActive and "机:转" or "机:停"
    if ch.workAllowed == false then
        parts[#parts + 1] = "禁工作"
        if not tbl(ch.switching) then fg = Theme.C.DIM end
    end
    return name .. ": " .. table.concat(parts, " "), fg
end

local function deltaText(d)
    d = tonumber(d)
    if not d then return "-", Theme.C.DIM end
    if d > 0 then return "+" .. Theme.shortNum(d), Theme.C.GREEN end
    if d < 0 then return Theme.shortNum(d), Theme.C.RED end
    return "0", Theme.C.DIM
end

local function drawToolbar(dc, ctx, L, running)
    local y = L.content.y + 1
    local compact = L.compact
    local startW = compact and 11 or 16
    local runningLabel = running and "停止调度" or "启动调度"
    ctx.button({ x = 2, y = y, w = startW, h = 2 }, runningLabel,
        running and "stop.open" or "start.open", nil,
        { fg = running and Theme.C.YELLOW or Theme.C.GREEN, selected = running })

    local x = 2 + startW + 1
    if not compact then
        ctx.button({ x = x, y = y, w = 13, h = 2 }, "重扫设备", "overview.rescan", nil, {})
        x = x + 14
    end
    local ackW = compact and 11 or 15
    ctx.button({ x = x, y = y, w = ackW, h = 2 }, compact and "确认告警" or "确认全部告警",
        "overview.ackAll", nil, {})
    x = x + ackW + 1
    if not compact and x + 14 <= L.W - 24 then
        ctx.button({ x = x, y = y, w = 13, h = 2 }, "管理目标", "tab.switch", "targets", {})
        x = x + 14
    end
    local snap = ctx.snap
    local wiz = tbl(snap.wizard)
    if wiz and wiz.needed then
        local ww = compact and 12 or 16
        if x + ww < L.W - 20 then
            ctx.button({ x = x, y = y, w = ww, h = 2 }, compact and "完成引导" or "完成首次引导",
                "wizard.done", nil, { fg = Theme.C.GREEN })
        end
    end
    if compact then
        -- 紧凑模式翻页按钮放在工具行右侧，节省纵向空间
        ctx.button({ x = math.max(1, L.W - 22), y = y, w = 9, h = 2 }, "< 上", "page.prev", { key = "overview" }, {})
        ctx.button({ x = math.max(1, L.W - 12), y = y, w = 10, h = 2 }, "下 >", "page.next", { key = "overview" }, {})
    end
    return y + 3
end

local function drawWizardBanner(dc, ctx, L, afterY)
    local wiz = tbl(ctx.snap.wizard)
    if not wiz or not wiz.needed then return afterY end
    if afterY >= L.footer.y then return afterY end
    dc:text(2, afterY, Theme.fit("[i] 首次引导: " .. s(wiz.msg or "请确认硬件并点击完成首次引导"), L.W - 4),
        Theme.C.YELLOW, Theme.C.BG, L.W - 4)
    return afterY + 1
end

local function renderFull(dc, ctx, L)
    local snap = ctx.snap
    local yNext = drawToolbar(dc, ctx, L, snap.running == true)
    local sides = tbl(snap.sides) or {}
    local now = snap.time or 0
    -- 第 5 行（content.y）放通道摘要，避免与工具按钮重叠
    local lineY = L.content.y
    local fTxt, fFg = channelText("流体", sides.fluid, now)
    local iTxt, iFg = channelText("物品", sides.item, now)
    local leftW = math.max(20, math.floor(L.W * 0.49))
    dc:text(2, lineY, Theme.fit(fTxt, leftW - 2), fFg, Theme.C.BG, leftW - 2)
    dc:text(leftW + 1, lineY, Theme.fit(iTxt, L.W - leftW - 2), iFg, Theme.C.BG, L.W - leftW - 2)

    local listY = math.max(yNext, lineY + 2)
    local footerY = L.footer.y
    if listY >= footerY then return end

    local lw = math.max(40, math.floor(L.W * 0.66))
    local rw = L.W - lw - 1
    Widgets.panel(dc, { x = 1, y = listY, w = lw, h = footerY - listY }, "目标状态 (点击行查看趋势)")
    local sum = tbl(tbl(snap.devices) and snap.devices.summary) or {}
    local devTxt = string.format("泵%s 矿%s 运%s 护%s 屏%s",
        s(sum.pumps or 0), s(sum.miners or 0), s(sum.transposers or 0),
        s(sum.maintainers or 0), s(sum.screens or 0))
    local dw = Theme.wlen(devTxt)
    if lw - dw - 18 > 4 then
        dc:text(lw - dw, listY, devTxt, Theme.C.DIM, Theme.C.BG, dw)
    end

    local targets = arr(snap.targets)
    local headerRow = listY + 1
    if headerRow < footerY - 1 then
        local px = 2
        dc:text(px, headerRow, "状态", Theme.C.DIM, Theme.C.BG, 11)
        dc:text(px + 11, headerRow, "名称", Theme.C.DIM, Theme.C.BG, 17)
        dc:text(px + 28, headerRow, "类", Theme.C.DIM, Theme.C.BG, 3)
        dc:text(px + 31, headerRow, "当前/目标", Theme.C.DIM, Theme.C.BG, 17)
        dc:text(px + 49, headerRow, "完成比例", Theme.C.DIM, Theme.C.BG, 14)
        dc:text(px + 64, headerRow, "源", Theme.C.DIM, Theme.C.BG, 6)
        dc:text(px + 70, headerRow, "1h变化", Theme.C.DIM, Theme.C.BG, 11)
    end

    local innerY = headerRow + 1
    local listRect = { x = 2, y = innerY, w = math.max(1, lw - 2), h = math.max(2, (footerY - 2) - innerY + 1) }
    Widgets.list(dc, ctx, listRect, targets, {
        pageKey = "overview",
        rowH = 2,
        noPager = false,
        emptyText = "暂无监控目标（可在目标页新增流体/物品目标）",
        drawRow = function(d, idx, t, x, ry, w)
            if type(t) ~= "table" then return end
            local rowBg = (ctx.state.selectedTarget == t.key) and Theme.C.SEL or Theme.C.BG
            d:fill(x, ry, w, 2, " ", Theme.C.TEXT, rowBg)
            local tag, stext, sfg = Theme.targetCode(t)
            local px = x + 1
            d:text(px, ry, tag .. stext, sfg, rowBg, 11)
            d:text(px + 11, ry, Theme.fit(s(t.label or t.key), 16), Theme.C.TEXT, rowBg, 16)
            d:text(px + 28, ry, t.kind == "item" and "物" or "液", Theme.C.PURPLE, rowBg, 3)
            local cg = Theme.shortNum(tonumber(t.cur) or 0) .. "/" .. Theme.shortNum(tonumber(t.goal) or 0)
            d:text(px + 31, ry, Theme.fit(cg, 17), Theme.C.TEXT, rowBg, 17)
            local ratio = tonumber(t.ratio)
            if not ratio and (tonumber(t.goal) or 0) > 0 then ratio = (tonumber(t.cur) or 0) / t.goal end
            Widgets.progress(d, px + 49, ry, 14, ratio or 0, { bg = rowBg })
            local src = t.source == "ME" and "ME" or "GUI"
            d:text(px + 64, ry, src, t.source == "ME" and Theme.C.CYAN or Theme.C.PURPLE, rowBg, 6)
            local dt, dfg = deltaText(t.delta1h)
            d:text(px + 70, ry, dt, dfg, rowBg, 11)
            -- 第 2 行：编码/参数辅助信息
            local extra = ""
            if t.kind == "item" then
                extra = string.format("等级=%s 程序=%s key=%s", s(t.droneLevel), s(t.program), s(t.key))
            else
                extra = string.format("星球=%s 气体=%s para=%s", s(t.planet), s(t.gas), s(t.para))
            end
            d:text(px, ry + 1, Theme.fit("  " .. extra, math.max(1, w - 3)), Theme.C.DIM, rowBg, math.max(1, w - 3))
            ctx.addHit({ x = x, y = ry, w = w, h = 2 }, "overview.target", t.key, { kind = "row", id = t.key })
        end,
    })

    if rw >= 24 then
        local rx = lw + 2
        Widgets.panel(dc, { x = rx, y = listY, w = rw, h = footerY - listY }, "近1h库存变化")
        local ov = arr(tbl(snap.charts) and snap.charts.overview)
        local maxAbs = 1
        for _, o in ipairs(ov) do
            if type(o) == "table" then
                maxAbs = math.max(maxAbs, math.abs(tonumber(o.delta1h) or 0))
            end
        end
        local chartArea = { x = rx + 2, y = listY + 2, w = math.max(1, rw - 4), h = math.max(1, (footerY - 1) - (listY + 2) + 1) }
        local perPage = math.max(1, math.floor(chartArea.h / 2))
        local p, _, first, last = Widgets.paginate(#ov, ctx.state.pages.overviewChart or 1, perPage)
        ctx.state.pages.overviewChart = p
        if #ov == 0 then
            dc:text(chartArea.x + 2, chartArea.y + 1, "暂无变化数据", Theme.C.DIM, Theme.C.BG, chartArea.w - 4)
        end
        for i = first, last do
            local o = ov[i]
            if type(o) == "table" then
                local ry = chartArea.y + (i - first) * 2
                local barW = math.max(4, chartArea.w - 18)
                local dt, dfg = deltaText(o.delta1h)
                dc:text(chartArea.x, ry, Theme.fit(s(o.label or o.key), barW), Theme.C.TEXT, Theme.C.BG, barW)
                dc:text(chartArea.x + barW + 1, ry, dt, dfg, Theme.C.BG, math.max(1, chartArea.w - barW - 1))
                local v = math.abs(tonumber(o.delta1h) or 0)
                local len = math.floor((v / maxAbs) * barW + 0.5)
                dc:fill(chartArea.x, ry + 1, barW, 1, "░", Theme.C.PANEL, Theme.C.BG)
                if len > 0 then dc:fill(chartArea.x, ry + 1, len, 1, "█", dfg, Theme.C.BG) end
                ctx.addHit({ x = chartArea.x, y = ry, w = chartArea.w, h = 2 },
                    "chart.selectKey", o.key, { kind = "bar", id = o.key })
            end
        end
    end
end

local function renderCompact(dc, ctx, L)
    local snap = ctx.snap
    drawToolbar(dc, ctx, L, snap.running == true)
    local topY = L.content.y + 3
    if L.H >= 22 then
        local sides = tbl(snap.sides) or {}
        local fTxt, fFg = channelText("液", sides.fluid, snap.time)
        dc:text(2, L.content.y + 2, Theme.fit(fTxt, L.W - 4), fFg, Theme.C.BG, L.W - 4)
        topY = L.content.y + 4
    end
    local bottomY = L.footer.y - 1
    if topY > bottomY then return end
    local listRect = { x = 1, y = topY, w = L.W, h = bottomY - topY + 1 }
    Widgets.list(dc, ctx, listRect, arr(snap.targets), {
        pageKey = "overview",
        rowH = 2,
        noPager = true,
        emptyText = "暂无目标",
        drawRow = function(d, idx, t, x, ry, w)
            if type(t) ~= "table" then return end
            local rowBg = (ctx.state.selectedTarget == t.key) and Theme.C.SEL or Theme.C.BG
            d:fill(x, ry, w, 2, " ", Theme.C.TEXT, rowBg)
            local tag, stext, sfg = Theme.targetCode(t)
            local txt = string.format("%s%s %s", tag, stext, s(t.label or t.key))
            d:text(x + 1, ry, Theme.fit(txt, math.max(1, w - 2)), sfg, rowBg, math.max(1, w - 2))
            local goal = tonumber(t.goal) or 0
            local ratio = tonumber(t.ratio) or (goal > 0 and (tonumber(t.cur) or 0) / goal or 0)
            local barW = math.max(4, math.min(16, math.floor(w * 0.35)))
            Widgets.progress(d, x + w - barW - 1, ry + 1, barW, ratio, { bg = rowBg })
            ctx.addHit({ x = x, y = ry, w = w, h = 2 }, "overview.target", t.key, { kind = "row", id = t.key })
        end,
    })
end

function M.render(dc, ctx)
    local L = ctx.L
    if L.compact then renderCompact(dc, ctx, L) else renderFull(dc, ctx, L) end
end

return M
