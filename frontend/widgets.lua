local unpack = table.unpack or unpack
-- widgets.lua
-- 无状态控件绘制：按钮、进度条、分页列表、模态框、确认框、数字键盘、流体选择器、横幅 toast。
-- 命中区域注册由调用方（ctx.button / ctx.addHit）完成，保证绘制与路由一致。

local Theme = require("theme")
local Layout = require("layout")

local Widgets = {}

local function arr(t)
    return type(t) == "table" and t or {}
end

function Widgets.paginate(total, page, perPage)
    total = math.max(0, math.floor(tonumber(total) or 0))
    perPage = math.max(1, math.floor(tonumber(perPage) or 1))
    local pages = math.max(1, math.ceil(total / perPage))
    local p = math.floor(tonumber(page) or 1)
    if p < 1 then p = 1 end
    if p > pages then p = pages end
    local first = (p - 1) * perPage + 1
    if first > total then first = total end
    local last = math.min(total, first + perPage - 1)
    if total == 0 then first, last = 0, 0 end
    return p, pages, first, last
end

-- 按钮：深色填充块（通常 h>=2），文本居中；disabled 时灰显
function Widgets.button(dc, rect, label, opts)
    opts = opts or {}
    local w = math.floor(rect.w or 1)
    local h = math.max(1, math.floor(rect.h or 2))
    local x, y = math.floor(rect.x or 1), math.floor(rect.y or 1)
    if w < 1 then return end
    local bg = opts.bg or Theme.C.BTN
    local fg = opts.fg or Theme.C.TEXT
    if opts.selected then
        bg = opts.selBg or Theme.C.SEL
        fg = opts.selFg or Theme.C.BRIGHT
    end
    if opts.danger then
        bg = opts.dangerBg or Theme.C.DANGER
        fg = opts.dangerFg or Theme.C.WHITE
    end
    if opts.disabled then
        bg = Theme.C.PANEL
        fg = Theme.C.DIM
    end
    dc:fill(x, y, w, h, " ", fg, bg)
    local text = Theme.fit(tostring(label or ""), math.max(1, w - 2))
    local tw = Theme.wlen(text)
    local tx = x + math.max(1, math.floor((w - tw) / 2))
    local ty = y + math.floor((h - 1) / 2)
    dc:text(tx, ty, text, fg, bg, math.max(1, x + w - 1 - tx + 1))
    -- 底部加一道亮/暗分隔线，增强 2 行按钮立体感
    if h >= 2 and not opts.disabled then
        local lineFg = opts.selected and Theme.C.CYAN or Theme.C.DIM
        dc:fill(x, y + h - 1, w, 1, "─", lineFg, bg)
    end
end

function Widgets.progress(dc, x, y, w, ratio, opts)
    opts = opts or {}
    w = math.floor(w or 0)
    if w < 1 then return end
    ratio = tonumber(ratio) or 0
    local clamped = math.max(0, math.min(1, ratio))
    local bg = opts.bg or Theme.C.BTN
    local fg = opts.fg or Theme.C.CYAN
    if ratio >= 1 then fg = opts.fullFg or Theme.C.GREEN end
    local fw = math.floor(w * clamped + 0.5)
    if fw > 0 then dc:fill(x, y, fw, 1, "█", fg, bg) end
    if fw < w then dc:fill(x + fw, y, w - fw, 1, "░", Theme.C.DIM, bg) end
    local pct = tostring(math.floor(ratio * 100 + 0.5)) .. "%"
    if w >= 6 then
        local px = x + math.max(0, math.floor((w - #pct) / 2))
        dc:text(px, y, pct, Theme.C.WHITE, bg, w - (px - x))
    end
end

-- 带标题的分组面板框
function Widgets.panel(dc, rect, title, opts)
    opts = opts or {}
    local bg = opts.bg or Theme.C.BG
    dc:box(rect.x, rect.y, rect.w, rect.h, opts.borderFg or Theme.C.DIM, bg)
    if title and rect.w >= 8 then
        local t = Theme.fit(" " .. title .. " ", rect.w - 4)
        dc:text(rect.x + 2, rect.y, t, opts.titleFg or Theme.C.BRIGHT, bg, rect.w - 4)
    end
end

-- 通用分页列表：rows 为数组；回调 drawRow(index, item, x, y, w) 自行绘制并注册命中。
-- 返回 {page, pages, first, last, perPage}
function Widgets.list(dc, ctx, rect, rows, opts)
    opts = opts or {}
    rows = arr(rows)
    local headerH = opts.header and 1 or 0
    local hasPager = not opts.noPager
    local widgetTop = rect.y
    local widgetBottom = rect.y + math.max(1, rect.h) - 1
    if opts.maxBottom then widgetBottom = math.min(widgetBottom, math.floor(opts.maxBottom)) end
    local rowTop = widgetTop + headerH
    local rowBottom = hasPager and (widgetBottom - 2) or widgetBottom
    local rowH = math.max(2, opts.rowH or 2)
    local availH = math.max(0, rowBottom - rowTop + 1)
    local perPage = math.max(1, math.floor(availH / rowH))
    local pageKey = opts.pageKey or "list"
    local pagesMap = ctx.state.pages
    local curPage = pagesMap[pageKey] or opts.page or 1
    local p, pages, first, last = Widgets.paginate(#rows, curPage, perPage)
    pagesMap[pageKey] = p
    if opts.header and widgetTop <= widgetBottom then
        dc:text(rect.x + 1, widgetTop, opts.header, Theme.C.BRIGHT, Theme.C.BG, rect.w - 2)
    end
    if #rows == 0 and rowTop <= rowBottom then
        dc:text(rect.x + 2, rowTop, opts.emptyText or "(暂无数据)", Theme.C.DIM, Theme.C.BG, rect.w - 4)
    end
    for i = first, last do
        local ry = rowTop + (i - first) * rowH
        if ry + rowH - 1 <= rowBottom and type(opts.drawRow) == "function" then
            opts.drawRow(dc, i, rows[i], rect.x, ry, rect.w, rowH)
        end
    end
    if hasPager then
        local py = widgetBottom - 1
        local prevRect = { x = rect.x, y = py, w = math.min(10, math.max(4, math.floor(rect.w / 4))), h = 2 }
        local nextW = math.min(10, math.max(4, math.floor(rect.w / 4)))
        local nextRect = { x = rect.x + rect.w - nextW, y = py, w = nextW, h = 2 }
        ctx.button(prevRect, "< 上页", opts.prevAction or "page.prev", { key = pageKey, delta = -1 }, { disabled = p <= 1 })
        ctx.button(nextRect, "下页 >", opts.nextAction or "page.next", { key = pageKey, delta = 1 }, { disabled = p >= pages })
        local info = string.format("%d/%d页 (%d)", p, pages, #rows)
        local midX = rect.x + prevRect.w + 1
        local midW = math.max(0, nextRect.x - midX - 1)
        if midW >= 4 then
            dc:text(midX, py, Theme.fit(info, midW), Theme.C.TEXT, Theme.C.BG, midW)
        end
    end
    return { page = p, pages = pages, first = first, last = last, perPage = perPage }
end

-- 模态框外框 + 全屏 blocker 命中（屏蔽背景点击），返回内部区域
function Widgets.modalBox(dc, ctx, wantW, wantH, title, opts)
    opts = opts or {}
    local R = Layout.modalRect(ctx.L, wantW, wantH)
    -- 模态内所有命中归属当前 layer（init 在渲染模态前设置 ctx.layer）
    ctx.addHit({ x = 1, y = 1, w = ctx.L.W, h = ctx.L.H }, "modal.block", nil, { kind = "blocker" })
    local bg = opts.bg or Theme.C.BG
    local borderFg = opts.danger and Theme.C.RED or Theme.C.CYAN
    dc:fill(R.x, R.y, R.w, R.h, " ", Theme.C.TEXT, bg)
    dc:box(R.x, R.y, R.w, R.h, borderFg, bg)
    if R.w >= 10 then
        local t = Theme.fit(" " .. tostring(title or "提示") .. " ", R.w - 4)
        dc:text(R.x + 2, R.y, t, opts.danger and Theme.C.YELLOW or Theme.C.BRIGHT, bg, R.w - 4)
    end
    return R
end

-- 确认对话框内容（不含外框）
function Widgets.confirmBody(dc, ctx, R, lines)
    lines = arr(lines)
    for i = 1, math.min(#lines, math.max(1, R.h - 6)) do
        dc:text(R.x + 2, R.y + 1 + i, Theme.fit(lines[i], R.w - 4), Theme.C.TEXT, Theme.C.BG, R.w - 4)
    end
    local by = R.y + R.h - 3
    local okW = math.min(16, math.max(8, math.floor((R.w - 8) / 2)))
    ctx.button({ x = R.x + 2, y = by, w = okW, h = 2 }, "确定 (Enter)", "confirm.ok", nil, { danger = true })
    ctx.button({ x = R.x + R.w - okW - 3, y = by, w = okW, h = 2 }, "取消 (Esc)", "confirm.cancel", nil, {})
end

-- 屏幕数字键盘：支持 0-9 . K M G 退格 清空 取消 确定；所有键命中高度 >=2
function Widgets.numpadBody(dc, ctx, R, m)
    local dispY = R.y + 1
    local hasText = tostring(m.text or "") ~= ""
    local shown = hasText and tostring(m.text)
        or ((m.hint and m.hint ~= "") and ("当前 " .. tostring(m.hint) .. " -> ") or "")
    dc:box(R.x + 2, dispY, R.w - 4, 2, Theme.C.DIM, Theme.C.PANEL)
    dc:text(R.x + 4, dispY + 1, Theme.fit(shown .. "_", R.w - 10),
        hasText and Theme.C.BRIGHT or Theme.C.DIM, Theme.C.PANEL, R.w - 8)

    local by = R.y + R.h - 3
    local gridY = dispY + 2
    local gridH = by - gridY
    local keyH = math.max(2, math.floor(gridH / 4))
    local keys = {
        { "7", "8", "9", "back" },
        { "4", "5", "6", "clear" },
        { "1", "2", "3", "K" },
        { "0", ".", "M", "G" },
    }
    local labels = { back = "退格", clear = "清空" }
    local gap = 1
    local totalW = R.w - 6
    local colW = math.max(3, math.floor((totalW - gap * 3) / 4))
    for r = 1, 4 do
        for c = 1, 4 do
            local k = keys[r][c]
            local kx = R.x + 3 + (c - 1) * (colW + gap)
            local ky = gridY + (r - 1) * keyH
            if ky + keyH - 1 <= R.y + R.h - 2 and ky + keyH - 1 < by then
                local kw = (c == 4) and math.max(3, R.x + R.w - 3 - kx) or colW
                ctx.button({ x = kx, y = ky, w = kw, h = keyH },
                    labels[k] or k, "numpad.key", k,
                    { bg = (k == "back" or k == "clear") and Theme.C.WARN_BG or Theme.C.BTN })
            end
        end
    end

    local btnY = R.y + R.h - 3
    local half = math.max(4, math.floor((R.w - 7) / 2))
    ctx.button({ x = R.x + 2, y = btnY, w = half, h = 2 }, "取消 Esc", "numpad.cancel", nil, {})
    ctx.button({ x = R.x + 4 + half, y = btnY, w = math.max(4, R.x + R.w - (R.x + 4 + half) - 2), h = 2 },
        "确定 Enter", "numpad.ok", nil, { fg = Theme.C.GREEN })

    local lastGridBottom = gridY + 4 * keyH - 1
    if m.err and by - lastGridBottom >= 2 then
        dc:text(R.x + 2, by - 1, Theme.fit("! " .. m.err, R.w - 4), Theme.C.RED, Theme.C.BG, R.w - 4)
    elseif m.err then
        dc:text(R.x + 2, R.y, Theme.fit("! " .. m.err .. " ", R.w - 4), Theme.C.RED, Theme.C.BG, R.w - 4)
    end
end

-- 横幅 toast：底部状态栏上方 2 行提示（纯展示，不占交互热区）
function Widgets.toast(dc, L, toast)
    if not toast or not toast.text then return end
    local msg = tostring(toast.text)
    local w = math.min(L.W - 2, math.max(24, Theme.wlen(msg) + 10))
    local h = 2
    local x = math.max(1, math.floor((L.W - w) / 2) + 1)
    local y = math.max(1, L.footer.y - h)
    local fg, bg, tag = Theme.C.BRIGHT, Theme.C.SEL, "[i]"
    if toast.sev == "warn" then fg, bg, tag = Theme.C.YELLOW, Theme.C.WARN_BG, "[!]"
    elseif toast.sev == "error" or toast.sev == "critical" then fg, bg, tag = Theme.C.WHITE, Theme.C.DANGER, "[X]"
    elseif toast.sev == "ok" then fg, bg, tag = Theme.C.GREEN, Theme.C.OK_BG, "[+]" end
    dc:fill(x, y, w, h, " ", fg, bg)
    dc:box(x, y, w, h, fg, bg)
    dc:text(x + 2, y + 1, Theme.fit(tag .. " " .. msg, w - 4), fg, bg, w - 4)
end

return Widgets
