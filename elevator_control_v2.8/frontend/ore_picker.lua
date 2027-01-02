local Mining = require("mining")
local Match = require("ore_match")
local Theme = require("theme")
local W = require("widgets")
local C, rect = Theme.C, W.rect
local M = {}
local modes = {"speed", "energy", "supply"}
local plasma = require("backend/plasma").types

function M.refresh(m, snap)
    m.settings, m.stock = Mining.context(snap)
    m.plan, m.reason = Mining.best(m.id, m.mode, m.settings, m.stock, snap.targets)
    m.checked = snap.time
end

function M.bind(app, m, item)
    local ids, reason = {}, nil
    if item then ids, reason = Match.candidates(item) end
    m.monitor, m.matchReason, m.query, m.page = item, reason, "", nil
    m.candidates = #ids > 0 and ids or nil
    m.list, m.id, m.explicit = m.candidates or Mining.search(""), nil, false
    if ids[1] and Match.direct(item, ids[1]) then m.id = ids[1] end
    m.details = m.id ~= nil
    app.state.pages.ores = 1
    M.refresh(m, app.state.lastSnapshot)
end

function M.open(app, target, sample, goal)
    local m = {type = "ore", target = target, mode = target and target.strategy or "speed",
        goal = tostring(goal or (target and target.goal) or 10000), rawLimit = target and target.rawLimit or Mining.DEFAULT_RAW_LIMIT}
    M.bind(app, m, sample or (target and {name=target.name, damage=target.damage, label=target.label,
        oreNames=target.oreNames, sampleLabel=target.sampleLabel or target.label}))
    if target and not target.review and target.oreKey then
        local id = Mining.index(target.oreKey)
        if id and (not m.candidates or Match.has(m.candidates, id)) then
            m.id, m.details, m.explicit = id, true, true
            M.refresh(m, app.state.lastSnapshot)
        end
    end
    app:_pushModal(m)
    return m
end

function M.filter(app, m, q)
    local list = Mining.search(q)
    if #list == 0 and q ~= "" then list = Match.match({label = q}) end
    if m.candidates then
        local matches = {}
        for _, id in ipairs(list) do
            if Match.has(m.candidates, id) then matches[#matches + 1] = id end
        end
        list = matches
    end
    m.list, m.query, m.id, m.details, m.explicit = list, q, nil, false, false
    app.state.pages.ores, m.page = 1, nil
    M.refresh(m, app.state.lastSnapshot)
end

local function listing(dc, ctx, m, x, y, w, h, large)
    local bh = large and 3 or 1
    local cols = w >= 66 and 2 or 1
    local cw = math.floor((w - 1) / cols)
    local rowH = large and 2 or 1
    local rows = math.max(1, math.floor((h - bh * 2 - 2) / rowH))
    local page, count, first, last = W.paginate(#m.list, ctx.state.pages.ores, rows * cols)
    if m.page ~= page and m.page then
        m.id, m.explicit = nil, false
        M.refresh(m, ctx.snap)
    end
    m.page = page
    ctx.state.pages.ores = page
    dc:fill(x, y, w - 11, bh, " ", C.TEXT, C.PANEL)
    ctx.addHit(rect(x, y, w - 11, bh), "ore.search")
    local query = m.query ~= "" and require("textpad").tail(m.query, w - 14) .. "_" or (large and "拼音 / 首字母 / 中文粘贴 / ID / Damage / #编号" or "拼音 / 中文 / 编号")
    W.text(dc, x + 1, y + math.floor(bh / 2), w - 13, query, m.query ~= "" and C.BRIGHT or C.DIM, C.PANEL)
    ctx.button(rect(x + w - 10, y, 10, bh), "清空", "ore.clear")
    local top = y + bh + 1
    if #m.list == 0 then W.text(dc, x, top, w, "无匹配产物", C.DIM) end
    for i = first, last do
        local id = m.list[i]
        local row = math.floor((i - first) / cols)
        local xx, yy = x + (i - first) % cols * (cw + 1), top + row * rowH
        local bg = id == m.id and C.SEL or row % 2 == 0 and C.ROW or C.PANEL
        dc:fill(xx, yy, cw, rowH, " ", C.TEXT, bg)
        W.text(dc, xx + 1, yy, 4, string.format("%03d", id), C.DIM, bg)
        W.text(dc, xx + 6, yy, cw - 7, Mining.items[id][1], id == m.id and C.CYAN or C.TEXT, bg)
        ctx.addHit(rect(xx, yy, cw, rowH), "ore.select", id, {id = id, kind = "row"})
    end
    W.pager(dc, ctx, rect(x, y + h - bh, w, bh), "ores", page, count)
end

local function details(dc, ctx, m, x, y, w, h, large)
    local plan, item = m.plan, Mining.items[m.id]
    local bh = large and 3 or 1
    local stride = large and h >= 36 and 2 or 1
    local function line(s, color)
        W.text(dc, x, y, w, s, color or C.TEXT, C.BG)
        y = y + stride
    end
    local bottom = y + h - bh
    line(item and item[1] or "请选择产物", C.BRIGHT)
    if item then line(item[2] .. ":" .. item[3], C.DIM) else line(" ") end
    if m.monitor then line("监控：" .. m.monitor.label, C.PURPLE) end
    local bw = math.floor((w + 1) / 3)
    for i, mode in ipairs(modes) do
        ctx.button(rect(x + (i - 1) * bw, y, bw - 1, bh), Mining.modes[mode], "ore.mode", mode, {selected = m.mode == mode})
    end
    y = y + bh + (large and 2 or 0)
    local s = m.settings
    local tier = s.preview and "预览 Mk-III" or s.unknown and "估 Mk-I" or "Mk-" .. ({"I", "II", "III"})[s.MINER_TIER]
    line(tier .. "  " .. plasma[s.PLASMA_LEVEL][1] .. "(" .. (s.plasmaSource or "估") .. ")  算力 " .. (s.MINER_COMPUTE == 0 and "按充足估算" or s.MINER_COMPUTE), C.DIM)
    if plan then
        line("无人机 T" .. plan.drone .. "    距离 " .. plan.distance .. " ~ " .. plan.to, C.CYAN)
        line(string.format("单机开采  %.4g 个/秒", plan.rate), C.GREEN)
        if m.monitor and not Match.direct(m.monitor,m.id) then
            line(Match.route(m.monitor,m.id) .. "，收率未知", C.YELLOW)
        end
        if large or h >= 16 then
            line(string.format("平均并行  %.2f    %s EU/t", plan.parallel, Theme.shortNum(plan.power)))
            line(m.stock and "按可用无人机推荐" or "未读到库存，按全等级估算", m.stock and C.DIM or C.YELLOW)
        end
    else
        line(m.reason or "无可用方案", C.YELLOW)
    end
    if large then
        if plan then line("可开采距离  " .. Mining.range(m.id, plan.drone, s), C.DIM) end
        line(({speed = "优先单机开采速度", energy = "优先单位电量的开采量", supply = "兼顾其他缺货目标的副产物"})[m.mode], C.DIM)
    end
    local action = "监控设置 >"
    local half = math.floor((w - 1) / 2)
    if large then
        W.text(dc, x, bottom - 6, w, m.matchReason or "请点选矿物后进入监控设置", C.DIM)
    end
    if not m.target then ctx.button(rect(x, bottom - bh - 1, w, bh), "库存目标  " .. m.goal, "ore.goal") end
    ctx.button(rect(x, bottom, half, bh), large and "重选样品" or "< 目录", large and "ore.sample" or "ore.back")
    ctx.button(rect(x + half + 1, bottom, w - half - 1, bh), action, "ore.apply", nil, {primary = true, disabled = not item})
end

function M.render(dc, ctx, m)
    if (ctx.snap.time or 0) - (m.checked or 0) >= 10 then M.refresh(m, ctx.snap) end
    local title = "采矿目录  /  " .. #m.list .. " 种产物"
    if m.monitor then title = (m.candidates and "选择开采物" or "手动指定矿石") .. "  /  " .. m.monitor.label end
    local r = W.modalBox(dc, ctx, 140, 42, title, {exitAction = "modal.close"})
    local x, y, w, h = r.x + 2, r.y + 2, r.w - 4, r.h - 3
    if w >= 110 and h >= 33 then
        local split = math.floor(w * 0.6)
        dc:fill(x + split + 1, y, 1, h - 1, "│", C.LINE, C.BG)
        listing(dc, ctx, m, x, y, split, h - 1, true)
        details(dc, ctx, m, x + split + 4, y, w - split - 4, h - 1, true)
    elseif m.details then
        details(dc, ctx, m, x, y, w, h, false)
    else
        listing(dc, ctx, m, x, y, w, h - 1, false)
        ctx.button(rect(x, y + h - 1, w, 1), "重选样品", "ore.sample")
    end
end

return M
