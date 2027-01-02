local Theme = require("theme")
local Text = require("textpad")
local W = require("widgets")
local Mining = require("mining")
local Match = require("ore_match")
local C, rect = Theme.C, W.rect
local M = {}
local modes = {"speed", "energy", "supply"}

local function key(item)
    return "I:" .. item.name .. ":" .. math.floor(item.damage or 0)
end

local function restart(m, snap)
    m.settings, m.stock = Mining.context(snap)
    m.targets, m.seen, m.plans = snap.targets, {}, {}
    for _, t in ipairs(m.targets) do m.seen[t.key] = true end
    m.rows, m.valid, m.count = {}, 0, 0
end

function M.open(app, list, pushNumpad)
    local m = {type = "importer", list = list, pushNumpad = pushNumpad, page = 1,
        mode = "speed", goal = 10000, excluded = {}}
    restart(m, app.state.lastSnapshot)
    app:_pushModal(m)
end

local function preview(m, item)
    local k = key(item)
    local seen = m.seen[k]
    if seen == true then return {status = "已有", note = "已监控，跳过"} end
    if seen then return {status = "重复", note = "与 #" .. seen .. " 重复"} end
    m.seen[k] = item.slot
    local ids = Match.match(item)
    if not ids or #ids == 0 then return {status = "无匹配", note = "需指定，请单独选矿"} end
    if #ids > 1 then return {status = "多候选", note = #ids .. " 种，需指定开采物"} end
    local id = ids[1]
    if not Match.direct(item, id) then
        return {status = "需核对", note = "加工收率未知，请单独选矿"}
    end
    if not m.plans[id] then
        local plan, err = Mining.best(id, m.mode, m.settings, m.stock, m.targets)
        m.plans[id] = {plan = plan, ore = Mining.items[id][1], oreKey = Match.key(id),
            status = plan and "可新增" or "无方案", note = err}
    end
    return m.plans[id]
end

function M.idle(app, m)
    local st = app.state
    if not m or m.type ~= "importer" or st.modals[#st.modals] ~= m or st.diagnostics or #m.rows == #m.list then return false end
    for i = #m.rows + 1, math.min(#m.list, #m.rows + 4) do
        local row = preview(m, m.list[i])
        m.rows[i] = row
        if row.plan then
            m.valid = m.valid + 1
            if not m.excluded[i] then m.count = m.count + 1 end
        end
    end
    return true
end

local function submit(app, m)
    if #m.rows < #m.list or m.count == 0 then return end
    local rows = {}
    for i, row in ipairs(m.rows) do
        if row.plan and not m.excluded[i] then
            rows[#rows + 1] = {sample = m.list[i], oreKey = row.oreKey, batch = row.plan.batch}
        end
    end
    local args = {rows = rows, goal = m.goal, strategy = m.mode}
    app:_pushModal({type = "confirm", title = "确认批量导入", accept = "确认添加",
        lines = {"新增 " .. #rows .. " 个生产目标，跳过 " .. (#m.list - #rows) .. " 格。",
            "每项目标库存  " .. Theme.comma(m.goal) .. "    开采物上限  " .. Theme.shortNum(Mining.DEFAULT_RAW_LIMIT),
            "采矿策略  " .. Mining.modes[m.mode],
            "已有目标不覆盖。请保留样品至保存完成。"},
        onOk = function()
            if not app:_cmd("target.import", args, true) then return end
            local st = app.state
            st.modals, st.tab, st.targetFilter = {}, "targets", "item"
            st.pages.targets, st.targetDetail, st.lastTargetKey = 1, false, nil
            st.selectedTarget = key(rows[1].sample)
            app:_toast("已新增 " .. #rows .. " 个生产目标", "ok")
        end})
end

function M.handle(app, action, data)
    local st = app.state
    local m = st.modals[#st.modals]
    if not m or m.type ~= "importer" then return false end
    if action == "import.cancel" then app:_popModal()
    elseif action == "import.prev" or action == "import.next" then
        m.page = math.max(1, math.min(m.pages, m.page + (action == "import.prev" and -1 or 1)))
        m.first, m.last = nil, nil
    elseif action == "import.toggle" then
        if not m.first or not m.rows[data] or not m.rows[data].plan or data < m.first or data > m.last then return false end
        m.excluded[data] = not m.excluded[data]
        m.count = m.count + (m.excluded[data] and -1 or 1)
    elseif action == "import.all" or action == "import.none" then
        local all = action == "import.all"
        for i = 1, #m.list do m.excluded[i] = not all end
        m.count = all and m.valid or 0
    elseif action == "import.goal" then
        m.pushNumpad(app, "统一库存目标  /  K M G", m.goal, function(n)
            if n < 1 or n > 1e15 or n ~= math.floor(n) then app:_toast("库存目标须为有效正整数", "warn")
            else m.goal = math.floor(n) end
        end)
    elseif action == "import.mode" and Mining.modes[data] then
        if data ~= m.mode then
            m.mode = data
            restart(m, st.lastSnapshot)
        end
    elseif action == "import.refresh" then restart(m, st.lastSnapshot)
    elseif action == "import.submit" then submit(app, m)
    else return false end
    return true
end

local function controls(dc, ctx, m, x, y, w, bh)
    local bw = math.floor(w * 0.23)
    local gw = w - 3 * bw
    local label = w < 70 and "目标 " or "库存目标 "
    local amount = Theme.comma(m.goal)
    if #amount > gw - Theme.wlen(label) then amount = Theme.shortNum(m.goal) end
    ctx.button(rect(x, y, gw, bh), label .. amount, "import.goal", nil, {fg = C.CYAN, bg = C.ROW})
    for i, mode in ipairs(modes) do
        ctx.button(rect(x + gw + 1 + (i - 1) * bw, y, bw - 1, bh), Mining.modes[mode], "import.mode", mode,
            {selected = mode == m.mode, bg = C.ROW})
    end
    y = y + bh
    local hint = w < 70 and "需指定请单独选矿" or "多候选、无匹配请单独选矿"
    bw = math.min(18, math.floor((w - Theme.wlen(hint) - 1) / 3))
    ctx.button(rect(x, y, bw - 1, bh), "全选", "import.all")
    ctx.button(rect(x + bw, y, bw - 1, bh), "全不选", "import.none")
    ctx.button(rect(x + 2 * bw, y, bw - 1, bh), "重算", "import.refresh")
    W.text(dc, x + 3 * bw, y + math.floor((bh - 1) / 2), w - 3 * bw, hint, C.YELLOW, C.BG, "right")
    return y + bh
end

local function footer(dc, ctx, m, x, y, w, bh)
    local bw = math.min(16, math.floor(w / 6))
    ctx.button(rect(x, y, bw, bh), "上页", "import.prev", nil, {disabled = m.page == 1})
    W.text(dc, x + bw, y + math.floor((bh - 1) / 2), bw, m.page .. "/" .. m.pages, C.DIM, C.BG, "center")
    ctx.button(rect(x + 2 * bw, y, bw, bh), "下页", "import.next", nil, {disabled = m.page == m.pages})
    ctx.button(rect(x + w - 3 * bw + 1, y, bw, bh), "取消", "import.cancel")
    local pending = #m.rows < #m.list
    ctx.button(rect(x + w - 2 * bw + 2, y, 2 * bw - 2, bh), pending and "计算中" or "提交 " .. m.count,
        "import.submit", nil, {primary = true, disabled = pending or m.count == 0})
end

function M.render(dc, ctx, m)
    local title = "批量导入预览  " .. #m.rows .. "/" .. #m.list .. "  已选 " .. m.count .. "/" .. m.valid
    local r = W.modalBox(dc, ctx, 144, 44, title)
    local x, y, w = r.x + 2, r.y + 1, r.w - 4
    local tiny, large = w < 70, r.h >= 32
    local bh = large and 3 or r.h >= 21 and 2 or 1
    local bottom = r.y + r.h - bh - 1
    y = controls(dc, ctx, m, x, y, w, bh)
    if large then y = y + 1 end
    local rowH = (tiny or large) and 2 or 1
    m.page, m.pages, m.first, m.last = W.paginate(#m.list, m.page, (bottom - y - 2) / rowH)
    footer(dc, ctx, m, x, bottom, w, bh)
    local hint = m.stock and "按可用无人机计算" or "无人机库存未知，按全等级估算"
    W.text(dc, x, bottom - 1, w, "点行勾选/取消  " .. hint, m.stock and C.DIM or C.YELLOW)
    local nameW = tiny and w - 18 or math.floor((w - 35) / 2)
    local arrowX = tiny and x + 5 or x + 10 + nameW
    local oreX = arrowX + 3
    local planX = x + w - (tiny and 12 or 21)
    W.text(dc, x, y, 4, "槽位", C.DIM)
    W.text(dc, x + 9, y, nameW, tiny and "监控物品 → 开采物" or "监控物品", C.DIM)
    if not tiny then
        W.text(dc, arrowX, y, nameW + 3, "→  开采物", C.DIM)
        W.text(dc, planX, y, 12, "T级 / 距离", C.DIM, C.BG, "right")
    end
    W.text(dc, x + w - 8, y, 8, "状态", C.DIM, C.BG, "right")
    for i = m.first, m.last do
        local item, row = m.list[i], m.rows[i]
        local plan = row and row.plan
        local selected = plan and not m.excluded[i]
        local yy = y + 1 + (i - m.first) * rowH
        local line = tiny and yy + 1 or yy
        local bg = selected and C.SEL or i % 2 == 0 and C.PANEL or C.ROW
        dc:fill(x, yy, w, rowH, " ", C.TEXT, bg)
        W.text(dc, x, yy, 4, "#" .. item.slot, C.CYAN, bg)
        W.text(dc, x + 9, yy, nameW, Text.clean(item.label or item.name), C.BRIGHT, bg)
        W.text(dc, x + w - 8, yy, 8, row and row.status or "待算", plan and C.GREEN or C.YELLOW, bg, "right")
        if row then
            W.text(dc, arrowX, line, 2, "→", C.DIM, bg)
            W.text(dc, oreX, line, (row.ore and planX or x + w - (tiny and 0 or 8)) - oreX - 1,
                row.ore or row.note, row.ore and C.PURPLE or C.DIM, bg)
        end
        if plan then
            W.text(dc, x + 5, yy, 3, selected and "[x]" or "[ ]", C.CYAN, bg)
            W.text(dc, planX, line, 12, "T" .. plan.drone .. " 距离 " .. plan.distance, C.CYAN, bg, "right")
            ctx.addHit(rect(x, yy, w, rowH), "import.toggle", i, {kind = "row", id = item.slot})
        end
        if large and not tiny then
            W.text(dc, x + 9, yy + 1, nameW, key(item):sub(3), C.DIM, bg)
            if row and row.ore then
                W.text(dc, oreX, yy + 1, x + w - oreX, row.note or row.oreKey:sub(3), C.DIM, bg)
            end
        end
    end
end

return M
