local Theme = require("theme")
local W = require("widgets")
local C, rect = Theme.C, W.rect
local Mining = require("mining")
local M = {}

local function buttons(ctx, x, y, w, h, items)
    local step = math.floor((w + 1) / #items)
    for i, b in ipairs(items) do
        local dx = (i - 1) * step
        ctx.button(rect(x + dx, y, i == #items and w - dx or step - 1, h), b[1], b[2], b[3], b[4])
    end
end

function M.filtered(snap, st)
    local list, counts = {}, {all = 0, fluid = 0, item = 0, enabled = 0, review = 0}
    for _, t in ipairs(snap.targets or {}) do
        counts.all = counts.all + 1
        counts[t.kind] = counts[t.kind] + 1
        if t.enabled then counts.enabled = counts.enabled + 1 end
        if t.review then counts.review = counts.review + 1 end
        local filter = st.targetFilter or "all"
        if filter == "all" or filter == t.kind or (filter == "enabled" and t.enabled) or (filter == "review" and t.review) then list[#list + 1] = t end
    end
    return list, counts
end

local percent = Theme.progressPercent

local function threshold(ctx, box, t)
    local label = string.format("重启 %d%% %s", t.restartPercent or 90, t.customRestart and "独立" or "全局")
    ctx.button(box, label, "target.threshold", t, {fg = t.customRestart and C.PURPLE or C.CYAN})
end

local function stockLine(label, amount, limit, width)
    local function format(number)
        return label .. "  " .. number(amount) .. " / " .. (limit and number(limit) or "上限关闭")
    end
    local line = format(Theme.comma)
    return Theme.wlen(line) <= width and line or format(Theme.shortNum)
end

local function detail(dc, ctx, r, t)
    local compact = ctx.L.compact
    local x, y, w = r.x + 3, r.y, r.w - 6
    if not t then
        W.frame(dc, r, "目标详情")
        W.text(dc, x, y + 3, w, "请选择目标", C.DIM, C.PANEL, "center")
        buttons(ctx,x,y+6,w,3,{{"目录选矿","picker.itemOpen"},{"批量导入","picker.batch"}})
        return
    end
    local item = t.kind == "item"
    local accent = item and C.PURPLE or C.CYAN
    local ratio = t.goal > 0 and (t.cur or 0) / t.goal or 0
    local _, status, fg = Theme.targetCode(t)
    local side = (ctx.snap.sides or {})[t.kind] or {}
    local retrying = not t.supplyState and not t.holding and (t.retries or 0) > 0
    if not (t.holding or t.suspendedUntil or t.stockError or t.limitError or t.capped or side.switching) and side.machineActive and side.active and side.active.key == t.key then
        local partial = (side.activeCount or 0) < (side.total or 0)
        status, fg = partial and "部分运行" or "生产中", partial and C.YELLOW or C.GREEN
    elseif retrying then status, fg = "重试中", C.YELLOW end
    local params = item and ("无人机 T" .. (t.droneLevel or "-") .. "   距离 " .. (t.distance or "-")) or ("星球 " .. (t.planet or "-") .. "   气体 " .. (t.gas or "-"))
    local ore = item and Mining.items[Mining.index(t.oreKey or t.key)]
    local mode = Mining.modes[t.strategy] or "手动"
    if t.processConfirmed then
        mode = "收率未知"
        params = params .. "  开采 " .. (ore and ore[1] or "?") .. "，成品收率未知"
    end
    local toggle = {t.review and "核对绑定" or t.enabled and "停用目标" or "启用目标", "target.toggleEnabled", t, {fg = t.enabled and C.YELLOW or C.GREEN}}
    local secondary = t.preset and {"恢复默认参数", "target.resetBatch", t} or {"删除目标", "target.removeOpen", t, {fg = C.RED}}
    if t.suspendedUntil then secondary = {"解除挂起", "target.resume", t, {fg = C.CYAN}} end
    local presets = {}
    for _, n in ipairs({100000, 1000000, 5000000, 10000000}) do
        presets[#presets + 1] = {n == 100000 and "100K" or math.floor(n / 1000000) .. "M", "target.preset", {key = t.key, goal = n}}
    end
    local pause = t.suspendedUntil and ("挂起剩余 " .. Theme.fmtTime(t.remaining) .. "   " .. (t.lastFault or ""))
    local function inventory(yy)
        W.text(dc, x, yy, w - 9, stockLine("产物库存", t.cur, t.goal, w - 9), C.TEXT, C.PANEL)
        W.text(dc, x + w - 9, yy, 9, t.stockError and "--" or percent(ratio), accent, C.PANEL, "right")
        local limit = (t.rawLimit or 0) > 0 and t.rawLimit
        W.text(dc, x, yy + 1, w, stockLine("开采库存", t.rawCur, limit, w), t.capped and C.YELLOW or C.CYAN, C.PANEL)
    end
    if compact then
        W.frame(dc, r, "目标详情", accent)
        ctx.button(rect(x, y + 1, 9, 1), "< 列表", "targets.back")
        W.text(dc, x + 10, y + 1, w - 19, t.label, C.BRIGHT, C.PANEL)
        W.text(dc, x + w - 8, y + 1, 8, status, fg, C.PANEL, "right")
        if item then
            inventory(y + 2)
            W.text(dc, x, y + 4, w, pause or params, pause and C.YELLOW or C.DIM, C.PANEL)
        else
            W.text(dc, x, y + 2, w, pause or Theme.shortNum(t.cur) .. " / " .. Theme.shortNum(t.goal) .. "    " .. params, C.TEXT, C.PANEL)
            W.progress(dc, x, y + 3, w - 9, ratio, {fg = accent, bg = C.PANEL})
            W.text(dc, x + w - 8, y + 3, 8, t.stockError and "--" or percent(ratio), accent, C.PANEL, "right")
        end
        local h = r.h >= 20 and 3 or r.h >= 16 and 2 or 1
        local edit = {{"目标量", "target.editGoal", t, {primary = true}}, {item and "手动参数" or "修改参数", "target.editBatch", t}}
        if item then edit[#edit + 1] = {"编辑目标", "picker.itemOpen", t, {fg = C.CYAN}} end
        local editY = y + (item and 5 or 4)
        buttons(ctx, x, editY, w, h, edit)
        buttons(ctx, x, editY + 1 + h, w, h, presets)
        threshold(ctx, rect(x, editY + 2 + 2 * h, w, h), t)
        buttons(ctx, x, y + r.h - h - 1, w, h, {toggle, secondary})
        return
    end
    local dense = r.h < 38
    local h, top = dense and 2 or 3, dense and 8 or 11
    local ops = dense and 8 or 10
    W.frame(dc, rect(r.x, y, r.w, top), "目标详情", accent)
    W.text(dc, x, y + 2, w - 11, t.label, C.BRIGHT, C.PANEL)
    W.text(dc, x + w - 10, y + 2, 10, "● " .. status, fg, C.PANEL, "right")
    if item then
        inventory(y + (dense and 3 or 4))
    else
        local yy = y + math.floor((top - 1) / 2)
        W.text(dc, x, yy, w - 9, Theme.comma(t.cur) .. "   /   " .. Theme.comma(t.goal), C.TEXT, C.PANEL)
        W.text(dc, x + w - 9, yy, 9, t.stockError and "--" or percent(ratio), accent, C.PANEL, "right")
    end
    local hintY = y + (dense and 5 or 7)
    if pause or retrying then
        local msg = pause or ("重试 " .. t.retries .. "/" .. ctx.snap.tunables.RETRY_LIMIT .. "   " .. (t.lastFault or ""))
        W.text(dc, x, hintY, w, msg, C.YELLOW, C.PANEL)
    elseif item then
        local hint = t.review and (t.reviewReason or "请重新选矿或核对采矿距离") or t.stockError or t.limitError or t.planError or
            (mode .. (ore and "  /  " .. ore[1] or "") .. (t.rate and string.format("  采 %.4g 个/秒", t.rate) or ""))
        W.text(dc, x, hintY, w, hint, (t.review or t.stockError or t.limitError or t.planError) and C.YELLOW or C.PURPLE, C.PANEL)
    end
    W.progress(dc, x, y + top - 2, w, ratio, {fg = accent, bg = C.PANEL})
    local b = y + top + 1
    local bottom = y + r.h - ops
    W.frame(dc, rect(r.x, b, r.w, bottom - b - 1), "生产设置")
    W.text(dc, x, b + (dense and 1 or 2), 12, "目标量", C.TEXT, C.PANEL)
    ctx.button(rect(x + 14, b + 1, w - 14, h), Theme.comma(t.goal), "target.editGoal", t, {selected = true})
    local presetY = b + h + (dense and 1 or 2)
    buttons(ctx, x, presetY, w, h, presets)
    local restartY = presetY + h + 1
    local py = bottom - h - 2
    threshold(ctx, rect(x, restartY, w, math.min(h, py - restartY - 1)), t)
    W.text(dc, x, py + math.floor((h - 1) / 2), w - 17, params, C.TEXT, C.PANEL)
    ctx.button(rect(x + w - 16, py, 16, h), item and "手动参数" or "修改参数", "target.editBatch", t)
    W.frame(dc, rect(r.x, bottom, r.w, ops), "目标操作")
    buttons(ctx, x, bottom + 2, w, h, {toggle, secondary})
    buttons(ctx,x,bottom+h+3,w,h,{
        item and {"编辑目标","picker.itemOpen",t,{fg=C.CYAN}} or {"流体目录","targets.filter","fluid",{fg=C.CYAN}},
        {"目录选矿","picker.itemOpen",nil,{fg=C.PURPLE}},{"批量导入","picker.batch",nil,{fg=C.CYAN}}})
end

function M.render(dc, ctx)
    local st, L, r = ctx.state, ctx.L, ctx.L.content
    local list, counts = M.filtered(ctx.snap, st)
    local compact = L.compact
    local x, y = compact and 1 or 3, r.y
    local w = compact and r.w or math.floor((r.w - 4) * 0.57) + 1
    local bh = compact and 1 or 3
    local rowH = L.tiny and 1 or 2
    local start = y + (compact and 3 or 8)
    local nav = y + r.h - bh - (compact and 0 or 2)
    local per = math.min(12, math.max(1, math.floor((nav - start) / rowH)))
    local idx
    for i, t in ipairs(list) do if st.selectedTarget == t.key then idx = i end end
    if idx and st.lastTargetKey ~= st.selectedTarget then st.pages.targets = math.ceil(idx / per) end
    local page, count, first, last = W.paginate(#list, st.pages.targets, per)
    st.pages.targets = page
    if not idx or idx < first or idx > last then idx = first end
    local t = list[idx]
    st.selectedTarget = t and t.key
    st.lastTargetKey = st.selectedTarget
    if compact and st.targetDetail and t then return detail(dc, ctx, r, t) end
    st.targetDetail = false
    if compact then
        dc:fill(x, y, w, r.h, " ", C.TEXT, C.PANEL)
        buttons(ctx,x+1,y+1,w-2,1,{{"目录选矿","picker.itemOpen",nil,{fg=C.PURPLE}},{"批量导入","picker.batch",nil,{fg=C.CYAN}}})
    else
        W.frame(dc, rect(x, y, w, r.h), "生产目标")
        W.text(dc, x + w - 16, y, 13, " " .. counts.all .. " 项 ", C.DIM, C.PANEL, "right")
    end
    local filters = {}
    for _, def in ipairs({{"all", "全部"}, {"fluid", "流体"}, {"item", "物品"}, {"enabled", "已启用"}}) do
        filters[#filters + 1] = {def[2] .. " " .. counts[def[1]], "targets.filter", def[1], {selected = (st.targetFilter or "all") == def[1]}}
    end
    if counts.review > 0 or st.targetFilter == "review" then
        filters[#filters + 1] = {"待核对 " .. counts.review, "targets.filter", "review", {fg = C.YELLOW, selected = st.targetFilter == "review"}}
    end
    buttons(ctx, x + 1, y + (compact and 0 or 2), w - 2, bh, filters)
    local dual = false
    for _, row in ipairs(list) do
        if row.kind == "item" then dual = true; break end
    end
    local barSpace = w - (dual and 68 or 57)
    local barW = barSpace >= 8 and math.min(17, barSpace) or 0
    local colW = w < 60 and 8 or 10
    local statusW = w < 60 and 6 or 8
    local statusX = x + w - statusW - (w < 60 and 1 or 2)
    local goalX = statusX - 1 - colW - (barW > 0 and barW + 4 or 0)
    local stockX = goalX - colW - 1
    local rawX = stockX - colW - 1
    local function cells(yy, row, bg)
        local fg = row and (row.enabled and C.BRIGHT or C.DIM) or C.DIM
        W.text(dc, x + 3, yy, (dual and rawX or stockX) - x - 4, row and row.label or "名称", fg, bg)
        if dual then
            local raw = row and Theme.shortNum(row.rawCur) or "开采库存"
            local color = row and row.kind == "item" and row.enabled and (row.capped and C.YELLOW or C.CYAN) or C.DIM
            W.text(dc, rawX, yy, colW, raw, color, bg, "right")
        end
        W.text(dc, stockX, yy, colW, row and Theme.shortNum(row.cur) or (dual and "监控库存" or "库存"), fg, bg, "right")
        W.text(dc, goalX, yy, colW, row and Theme.shortNum(row.goal) or "目标量", C.DIM, bg, "right")
        local ratio = row and row.goal > 0 and (row.cur or 0) / row.goal or 0
        local accent = row and row.enabled and (ratio >= 1 and C.GREEN or row.kind == "item" and C.PURPLE or C.CYAN) or C.DIM
        if barW > 0 and row then W.progress(dc, goalX + colW + 2, yy, barW, ratio, {fg = accent, fullFg = accent, bg = bg}) end
        local value = "进度"
        if row then
            value = percent(ratio)
            if row.supplyState or row.holding or row.suspendedUntil or row.review or not row.enabled or row.stockError or row.limitError or row.capped or row.planError then
                local _, status, color = Theme.targetCode(row)
                value, accent = status, color
            end
        end
        W.text(dc, statusX, yy, statusW, value, accent, bg, "right")
    end
    cells(start - (compact and 1 or 2), nil, C.PANEL)
    if not compact then dc:fill(x + 1, start - 1, w - 2, 1, "─", C.LINE, C.PANEL) end
    if not t then W.text(dc, x, start + 1, w, "暂无匹配目标", C.DIM, C.PANEL, "center") end
    for i = first, last do
        local yy = start + (i - first) * rowH
        local bg = i == idx and C.SEL or i % 2 == 0 and C.PANEL or C.ROW
        dc:fill(x + 1, yy, w - 2, rowH, " ", C.TEXT, bg)
        if i == idx then dc:text(x + 1, yy, ">", C.CYAN, bg) end
        cells(yy, list[i], bg)
        ctx.addHit(rect(x + 1, yy, w - 2, rowH), compact and "targets.compactRow" or "targets.select", list[i].key, {kind = "row", id = list[i].key})
    end
    W.pager(dc, ctx, rect(x + 3, nav, w - 6, bh), "targets", page, count)
    if not compact then detail(dc, ctx, rect(x + w + 2, y, r.w - w - 6, r.h), t) end
end

function M.renderParams(dc, ctx, m)
    local r = W.modalBox(dc, ctx, 56, 16, m.item and "手动采矿  /  保存后关闭自动选矿" or "修改生产参数")
    local x, y, w = r.x + 2, r.y + 2, r.w - 4
    local h = r.h < 16 and 2 or 3
    for i, name in ipairs(m.item and {"无人机等级", "采矿距离"} or {"星球", "气体"}) do
        W.text(dc, x, y + math.floor((h - 1) / 2), 13, name, C.BRIGHT, C.BG)
        buttons(ctx, x + 14, y, w - 14, h, {{"-", "params.step", {i, -1}}, {tostring(m.values[i]), "params.edit", i, {fg = C.CYAN}}, {"+", "params.step", {i, 1}}})
        y = y + h + 1
    end
    W.text(dc, x, y, w, "参数码  " .. (m.values[1] * 1000 + m.values[2]), C.DIM, C.BG)
    buttons(ctx, x, r.y + r.h - h - 1, w, h, {{"取消", "modal.close"}, {"保存", "params.save", nil, {primary = true}}})
end

function M.renderItemAdd(dc, ctx, m)
    local r = W.modalBox(dc, ctx, 84, 27, "手动输入监控物品")
    local x, y, w = r.x + 2, r.y + 1, r.w - 4
    local h = r.h >= 24 and 3 or r.h >= 19 and 2 or 1
    local function field(key, label, placeholder)
        local focused = m.focus == key
        local value = m[key] or ""
        local bg = focused and C.SEL or C.PANEL
        W.text(dc, x, y, w, label, focused and C.BRIGHT or C.DIM)
        y = y + 1
        dc:fill(x, y, w, h, " ", C.TEXT, bg)
        if focused and Theme.wlen(value) > w - 3 then value = Theme.usub(value, -(w - 4)) end
        W.text(dc, x + 1, y + math.floor((h - 1) / 2), w - 2, (value == "" and placeholder or value) .. (focused and "_" or ""), value == "" and C.DIM or C.TEXT, bg)
        ctx.addHit(rect(x, y, w, h), "item.focus", key)
        y = y + h + 1
    end
    field("itemName", "库存 ID  /  可追加 :Damage", "例如 gregtech:gt.blockores2:2032")
    field("label", "显示名称", "留空使用物品 ID")
    buttons(ctx, x, y, w, h, {{"读取样品", "item.sample", nil, {fg = C.CYAN}}, {"屏幕键盘", "item.keyboard"}})
    y = r.y + r.h - h - 1
    buttons(ctx, x, y, w, h, {{"取消", "modal.close"}, {"设置目标 >", "item.add", nil, {primary = true, disabled = not m.itemName:find("%S")}}})
    ctx.button(rect(x, y - h - 1, w, h), "目标量 " .. m.goal, "item.editGoal")
end

return M
