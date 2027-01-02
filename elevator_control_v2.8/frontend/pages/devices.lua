local Theme = require("theme")
local W = require("widgets")
local Ports = require("frontend/ports")
local C = Theme.C
local rect = W.rect
local M = {}

local SEMANTICS = { pump = { "planet", "gas", "batch" }, miner = { "distance", "parallels" } }
local SEM_LABEL = { planet = "星球", gas = "气体", batch = "批处理量", distance = "采矿距离", parallels = "并行上限" }
local DRONE_TIERS = 13
local DEFAULT_RETRIES = 3
local Mining = require("mining")
local plasmaTypes = require("backend/plasma").types
local KIND_LABEL = {
    pump = "轨道泵", miner = "轨道矿机", transposer = "转运器",
    me = "ME 接口", fluid_if = "流体接口", screen = "显示屏",
}

M.CONFIG_NAMES = {
    { name = "CHECK_INTERVAL", label = "调度检查间隔", def = 10, range = "1 至 3600 秒", unit = " 秒",
        help = "每隔 %s 秒重新比较各目标库存比例。", edit = "修改间隔" },
    { name = "SWITCH_MARGIN", label = "目标切换系数", def = 0.8, range = "0.001 至 1",
        help = "未达标时，新库存比低于当前的 %s 倍才切换。", edit = "修改系数" },
    { name = "STOP_TIMEOUT", label = "停机超时", def = 30, range = "1 至 3600 秒", unit = " 秒",
        help = "超时 %s 秒；许可已关且仍在收尾时，超时下限为 75 秒。", edit = "修改超时" },
    { name = "SAMPLE_INTERVAL", label = "库存采样间隔", def = 120, range = "1 至 86400 秒", unit = " 秒",
        help = "每隔 %s 秒记录一次库存，用于绘制趋势图。", edit = "修改间隔" },
    { name = "ROTATE_SECONDS", label = "自动轮播", def = 10, range = "关闭 / 10 秒",
        help = "开启后，总览每隔 10 秒自动翻页。" },
    { name = "PUMP_BATCH", label = "泵批处理量", def = 64, range = "0 至 1000000", production = true,
        help = "设置轨道泵每批处理的数量。", edit = "修改批处理量" },
    { name = "AUTO_TIER", label = "矿机等级", range = "自动识别", production = true,
        help = "按在线机组最低等级推荐，未识别按 Mk-I 限制。点击查看各机等级。" },
    { name = "MINER_PARALLELS", label = "并行上限", def = 8, range = "1 至 8", production = true,
        help = "每台自动限制为 2、4、8。保留 8 使用各自上限，调低可限流。", edit = "修改并行上限" },
    { name = "PLASMA_LEVEL", label = "等离子", def = 1, range = "1 氦 / 2 铋 / 3 氡 / 4 锝 / 5 钚241", production = true,
        help = "优先使用机器反馈或储罐推断。未确认时按第 %s 级估算。", edit = "修改备用估值" },
    { name = "MINER_COMPUTE", label = "单机算力", def = 0, range = "0 至 10000000", production = true,
        help = "优先读取可用算力。读不到时按 %s 估算，0 表示充足。", edit = "修改备用算力" },
    { name = "START_TIMEOUT", label = "启动等待", def = 30, range = "5 至 3600 秒", unit = " 秒", recovery = true,
        help = "启动后等待 %s 秒，仍未运行则判定启动超时。", edit = "修改等待时间" },
    { name = "RETRY_LIMIT", label = "自动重试次数", def = DEFAULT_RETRIES, range = "0 至 10 次", unit = " 次", recovery = true,
        help = "故障后最多重试 %s 次，设为 0 关闭自动重试。", edit = "修改重试次数" },
    { name = "SUSPEND_SECONDS", label = "目标挂起", def = 300, range = "5 至 86400 秒", unit = " 秒", recovery = true,
        help = "重试用尽后，将故障目标挂起 %s 秒。", edit = "修改挂起时间" },
    { name = "AUTO_STANDBY", label = "达标停机", def = 1, range = "开启 / 关闭", inventory = true,
        help = "开启后，流体和物品达标停产，按重启线补货。" },
    { name = "FLUID_RESTART_PERCENT", label = "流体重启线", def = 90, range = "1% 至 100%（整数）", unit = "%", inventory = true,
        help = "流体重启线为目标量的 %s%%，可按目标独立设置。", edit = "修改流体重启线" },
    { name = "ITEM_RESTART_PERCENT", label = "物品重启线", def = 90, range = "1% 至 100%（整数）", unit = "%", inventory = true,
        help = "物品重启线为目标量的 %s%%，可按目标独立设置。", edit = "修改物品重启线" },
}

local function tableOrEmpty(t)
    return type(t) == "table" and t or {}
end

local function row(dc, r, selected, alternate)
    local bg = selected and C.SEL or (alternate and C.PANEL or C.ROW)
    dc:fill(r.x, r.y, r.w, r.h, " ", C.TEXT, bg)
    return bg, r.y + math.floor((r.h - 1) / 2)
end

local function divider(dc, r, y)
    dc:fill(r.x + 1, y, r.w - 2, 1, "─", C.LINE, C.PANEL)
    dc:text(r.x, y, "├", C.LINE, C.PANEL)
    dc:text(r.x + r.w - 1, y, "┤", C.LINE, C.PANEL)
end

local function rows(dc, ctx, r, items, key, empty, gap, draw, rowHeight)
    local pagerH = ctx.L.compact and 1 or 3
    local h = rowHeight or pagerH
    local per = math.floor(r.h / h)
    if #items > per then per = math.floor((r.h - pagerH) / h) end
    local page, pages, first, last = W.paginate(#items, ctx.state.pages[key], per)
    ctx.state.pages[key] = page
    local space = r.h - (pages > 1 and pagerH or 0)
    if #items == 0 then
        W.text(dc, r.x, r.y + math.floor(space / 2), r.w, empty, C.DIM, C.PANEL, "center")
    end
    local step = math.min(h + gap, math.floor((space - h) / math.max(1, last - first)))
    for i = first, last do
        draw(items[i], i, rect(r.x, r.y + (i - first) * step, r.w, h))
    end
    W.pager(dc, ctx, rect(r.x, r.y + r.h - pagerH, r.w, pagerH), key, page, pages)
end

local function deviceLabel(dev)
    if dev.kind == "miner" then return "矿机 Mk-" .. (({"I","II","III"})[dev.tier] or "?") end
    return KIND_LABEL[dev.kind] or dev.label or dev.kind or "未知设备"
end

local function status(dc, dev, x, y, bg)
    local tag, text, fg = Theme.stateCode(dev.state)
    W.text(dc, x, y, 9, (dc.depth == 1 and tag or "●") .. " " .. text, fg, bg, "right")
end

local function health(dc, list, x, y, w, bg)
    local counts = { online = 0, degraded = 0, offline = 0 }
    for _, dev in ipairs(list) do
        if counts[dev.state] then counts[dev.state] = counts[dev.state] + 1 end
    end
    local step = math.floor(w / 3)
    W.text(dc, x, y, step, "在线 " .. counts.online, C.GREEN, bg)
    W.text(dc, x + step, y, step, "降级 " .. counts.degraded, C.YELLOW, bg)
    W.text(dc, x + step * 2, y, step, "离线 " .. counts.offline, counts.offline > 0 and C.RED or C.DIM, bg)
end

local function feedback(ctx, dev)
    if dev.gone or (dev.kind ~= "pump" and dev.kind ~= "miner") then return end
    local f = tableOrEmpty(dev.feedback)
    local state = f.status or (f.active and "运行中" or (f.active == false and "未运行" or "未知"))
    local progress = Theme.shortNum(f.progress)
    local detail = progress
    if f.maxProgress then
        detail = progress .. "/" .. Theme.shortNum(f.maxProgress)
        if f.progress and f.maxProgress > 0 then
            local percent = math.floor(100.0 * f.progress / f.maxProgress)
            progress = math.max(0, math.min(100, percent)) .. "%"
            detail = progress .. "  " .. detail
        end
    end
    local limit = tableOrEmpty(ctx.snap.tunables).RETRY_LIMIT or DEFAULT_RETRIES
    return {
        state = (f.problem and "!" or "") .. state,
        fg = f.problem and C.RED or (f.active and C.GREEN or C.DIM),
        active = f.active and "是" or (f.active == false and "否" or "未知"),
        allowed = f.allowed and "开启" or (f.allowed == false and "关闭" or "未知"),
        permitFg = f.allowed and C.GREEN or (f.allowed == false and C.YELLOW or C.DIM),
        progress = progress, detail = detail,
        retries = f.retries and string.format("%.0f/%.0f", f.retries, limit) or "-",
        label = f.label,
    }
end

local function drawList(dc, ctx, r, list, selected)
    local small = ctx.L.compact
    local x, y, w = r.x + 1, r.y, r.w - 2
    if not small then
        W.frame(dc, r, "设备管理")
        health(dc, list, x + 3, y + 3, math.floor(w * 0.6), C.PANEL)
        ctx.button(rect(x + w - 21, y + 2, 18, 3), "重新扫描", "devices.rescan", nil, { fg = C.CYAN })
        divider(dc, r, y + 6)
        y = y + 8
    end
    local pad = w >= 80 and 4 or 2
    local spacing = math.floor(w * 0.17)
    local addr = small and math.floor(w * 0.42) or pad + spacing
    local healthX = x + w - pad - 9
    local runX = x + addr + spacing
    local room = healthX - runX
    local permitX = runX + math.floor(room * 0.33)
    local progressX = runX + math.floor(room * 0.62)
    local retryX = runX + math.floor(room * 0.84)
    local bg = small and C.BG or C.PANEL
    W.text(dc, x + pad, y, addr - pad, "设备", C.DIM, bg)
    W.text(dc, x + addr, y, 8, "组件地址", C.DIM, bg)
    if not small then
        W.text(dc, runX, y, 9, "运行状态", C.DIM, bg)
        W.text(dc, permitX, y, 8, "工作许可", C.DIM, bg, "center")
        W.text(dc, progressX, y, 6, "进度", C.DIM, bg, "center")
        W.text(dc, retryX, y, 5, "重试", C.DIM, bg, "center")
    end
    W.text(dc, healthX, y, 9, "健康", C.DIM, bg, "right")
    y = y + (small and 1 or 2)
    local area = rect(x, y, w, r.y + r.h - y - (small and 0 or 2))
    rows(dc, ctx, area, list, "devices", "未发现设备，请重新扫描", 1, function(dev, i, box)
        local sel = dev == selected
        local color, ry = row(dc, box, sel, i % 2 == 1)
        if sel then W.text(dc, x + pad - 2, ry, 1, ">", C.CYAN, color) end
        W.text(dc, x + pad, ry, addr - pad - 1, deviceLabel(dev), C.BRIGHT, color)
        W.text(dc, x + addr, ry, 8, Theme.usub(dev.address or dev.id or "-", 1, 8), C.DIM, color)
        status(dc, dev, healthX, ry, color)
        local f = feedback(ctx, dev)
        if f and small then
            W.text(dc, x + 1, ry + 1, 9, f.state, f.fg, color)
            W.text(dc, x + math.floor(w * 0.30), ry + 1, 8, "许可" .. f.allowed, f.permitFg, color)
            W.text(dc, x + math.floor(w * 0.54), ry + 1, 8, "进度" .. f.progress, C.CYAN, color)
            W.text(dc, x + w - 9, ry + 1, 9, "重试" .. f.retries, C.TEXT, color)
        elseif f then
            W.text(dc, runX, ry, 9, f.state, f.fg, color)
            W.text(dc, permitX, ry, 8, f.allowed, f.permitFg, color, "center")
            W.text(dc, progressX, ry, 6, f.progress, C.CYAN, color, "center")
            W.text(dc, retryX, ry, 5, f.retries, C.TEXT, color, "center")
        end
        local id = dev.id or dev.address
        ctx.addHit(box, "devices.select", id, { kind = "row", id = id })
    end, small and 2 or 3)
end

local function drawParams(dc, ctx, r, dev)
    local params = tableOrEmpty(dev and dev.params)
    local kind = dev and dev.kind
    local map = tableOrEmpty(tableOrEmpty(tableOrEmpty(ctx.snap.paramKeys)[kind]).map)
    local keys, labels, extra = {}, {}, {}
    for _, sem in ipairs(SEMANTICS[kind] or {}) do
        local key = map[sem] or sem
        if params[key] ~= nil and not labels[key] then
            keys[#keys + 1], labels[key] = key, SEM_LABEL[sem]
        end
    end
    for key in pairs(params) do
        if not labels[key] then extra[#extra + 1] = key end
    end
    table.sort(extra, function(a, b) return tostring(a) < tostring(b) end)
    for _, key in ipairs(extra) do keys[#keys + 1] = key end
    local pad = ctx.L.compact and 1 or 3
    rows(dc, ctx, r, keys, "deviceParams", "暂无参数读数", 2, function(key, i, box)
        local bg, y = row(dc, box, false, i % 2 == 0)
        local value = tostring(params[key])
        local vw = math.min(math.floor(r.w / 2), math.max(8, Theme.wlen(value)))
        W.text(dc, r.x + pad, y, r.w - vw - 2 * pad - 1, labels[key] or tostring(key), C.TEXT, bg)
        W.text(dc, r.x + r.w - vw - pad, y, vw, value, C.CYAN, bg, "right")
    end)
end

local function drawDetail(dc, ctx, r, dev)
    local small = ctx.L.compact
    local pad = small and 1 or 4
    local x, y, w = r.x + pad, r.y, r.w - pad * 2
    if small then
        dc:fill(r.x, y, r.w, r.h, " ", C.TEXT, C.PANEL)
        W.text(dc, x, y, w, "设备详情", C.CYAN, C.PANEL)
    else
        W.frame(dc, r, "设备详情")
    end
    if not dev then
        W.text(dc, x, y + 1, w, "暂无设备", C.DIM, C.PANEL)
        return
    end
    local f = feedback(ctx, dev)
    local gap = not small and r.h >= 12 and 1 or 0
    local step = (small or f or dev.gone) and 1 or math.max(1, math.floor((r.h - 3) / 3))
    y = y + step + (f and gap or 0)
    local title = deviceLabel(dev)
    if f and f.label then title = title .. "  目标 " .. f.label end
    W.text(dc, x, y, w - 10, title, C.BRIGHT, C.PANEL)
    status(dc, dev, x + w - 9, y, C.PANEL)
    local address = dev.address or dev.id or "-"
    local room = w - Theme.wlen(address)
    W.text(dc, x, y + step, w, address, C.CYAN, C.PANEL)
    if room > 0 then W.text(dc, x + w - room, y + step, room, room >= 9 and "点击查看" or ">", C.CYAN, C.PANEL, "right") end
    ctx.addHit(rect(x, y + step, w, 1), "devices.address", dev)
    y = y + 2 * step
    if f then
        y = y + gap
        W.text(dc, x, y, 9, f.state, f.fg, C.PANEL)
        W.text(dc, x + 11, y, 9, "活动 " .. f.active, C.TEXT, C.PANEL)
        W.text(dc, x + w - 13, y, 13, "工作许可 " .. f.allowed, f.permitFg, C.PANEL, "right")
        W.text(dc, x, y + 1, w - 11, "进度 " .. f.detail, C.CYAN, C.PANEL)
        W.text(dc, x + w - 10, y + 1, 10, "重试 " .. f.retries, C.TEXT, C.PANEL, "right")
        y = y + 2 + gap
    end
    local err = dev.lastError
    W.text(dc, x, y, 8, "通信故障", C.DIM, C.PANEL)
    local info = "无"
    if err then
        info = tostring(err.code or "未知") .. " x" .. tostring(err.count or 1)
        if err.time then info = info .. "  " .. Theme.fmtTime(err.time) end
    end
    W.text(dc, x + 9, y, w - 9, info, err and C.RED or C.TEXT, C.PANEL, "right")
    if err then
        y = y + 1
        W.text(dc, x, y, w, tostring(err.msg or "无错误描述"):gsub("%s+", " "), C.YELLOW, C.PANEL)
    end
    if small then
        W.text(dc, x, y + 1, w, "当前参数", C.CYAN, C.PANEL)
        drawParams(dc, ctx, rect(x, y + 2, w, r.y + r.h - y - 2), dev)
    end
end

local function stockGrid(w)
    local cols = math.max(1, math.min(7, math.floor((w - 2) / 11)))
    return cols, math.ceil(DRONE_TIERS / cols)
end

local function drawStock(dc, ctx, r)
    local item = tableOrEmpty(tableOrEmpty(ctx.snap.sides).item)
    local small = ctx.L.compact
    if small then
        dc:fill(r.x, r.y, r.w, r.h, " ", C.TEXT, C.PANEL)
        W.text(dc, r.x + 1, r.y, 10, "无人机库存", C.PURPLE, C.PANEL)
    else
        W.frame(dc, r, "无人机库存", C.PURPLE)
    end
    local reads = item.droneReads or {}
    local h = reads.total or 0
    local warning = h == 0 or reads.buses ~= h or reads.chests ~= h
    local summary = h == 0 and "未连接" or ("箱 " .. reads.chests .. "/" .. h .. "  总线 " .. reads.buses .. "/" .. h)
    W.text(dc, r.x + 14, r.y, r.w - 17, " " .. summary .. "  诊断 > ", warning and C.YELLOW or C.DIM, C.PANEL, "right")
    if h > 0 then ctx.addHit(r, "ports.inspect") end
    if not reads.chests or reads.chests == 0 then
        local message = "未连接转运器"
        for _, pair in pairs(reads.details or {}) do
            if pair.chestError then message = "无人机箱：" .. pair.chestError; break end
        end
        W.text(dc, r.x + 1, r.y + math.floor(r.h / 2), r.w - 2, message, C.YELLOW, C.PANEL, "center")
        return
    end
    local stock = tableOrEmpty(item.droneStock)
    local cols, lines = stockGrid(r.w)
    local width = math.floor((r.w - 2) / cols)
    local height = r.h - (small and 1 or 2)
    for level = 1, DRONE_TIERS do
        local n = math.floor(tonumber(stock[level] or stock[tostring(level)]) or 0)
        local fg = n <= 0 and C.RED or (n < 5 and C.YELLOW or C.GREEN)
        local x = r.x + 1 + (level - 1) % cols * width
        local line = math.floor((level - 1) / cols)
        local y = r.y + 1 + math.floor((line + 0.5) * height / lines)
        local text = "T" .. level .. " " .. Theme.shortNum(n)
        if n <= 0 and width >= 12 then text = text .. " 缺货" end
        W.text(dc, x, y, width, text, fg, C.PANEL, "center")
    end
end

local function deviceList(ctx)
    local list = tableOrEmpty(tableOrEmpty(ctx.snap.devices).list)
    if ctx.state.onlineOnly then
        local visible = {}
        for _, dev in ipairs(list) do
            if dev.state ~= "offline" then visible[#visible + 1] = dev end
        end
        list = visible
    end
    for _, dev in ipairs(list) do
        if (dev.id or dev.address) == ctx.state.selectedDevice then return list, dev end
    end
    return list, list[1]
end

local function drawDevices(dc, ctx, r, mode, list, selected)
    local bh = ctx.L.compact and 1 or 2
    local bw = math.floor((r.w + 1) / 4)
    local function tool(i, text, action, data, opts)
        ctx.button(rect(r.x + i * bw, r.y, bw - 1, bh), text, action, data, opts)
    end
    tool(0, ctx.state.onlineOnly and "显示全部" or "仅在线", "devices.filter")
    tool(1, "移除所选", "devices.forget", selected, {disabled = not (selected and selected.gone), fg = C.YELLOW})
    tool(2, "清理离线", "devices.forget", "all", {fg = C.YELLOW})
    local feed = ctx.snap.sides.item.plasma or {}
    tool(3, "等离子" .. (feed.level and " T" .. feed.level or " ?"), "devices.compactMode", "plasma", {fg = C.CYAN})
    r = rect(r.x, r.y + bh, r.w, r.h - bh)
    if ctx.L.compact then
        if mode == "detail" then return drawDetail(dc, ctx, r, selected) end
        local split = r.w >= 78
        local left = split and math.floor(r.w / 2) or r.w
        local _, lines = stockGrid(r.w)
        local listH = r.h - lines - 1
        drawList(dc, ctx, rect(r.x, r.y, left, listH), list, selected)
        if split then drawDetail(dc, ctx, rect(r.x + left + 1, r.y, r.w - left - 1, listH), selected) end
        drawStock(dc, ctx, rect(r.x, r.y + listH, r.w, lines + 1))
        return
    end
    local left = math.floor(r.w * 0.57 + 0.5)
    local x, w = r.x + left + 2, r.w - left - 2
    local infoH = math.min(12, math.max(9, math.floor(r.h * 0.35)))
    local stockH = math.max(5, math.min(8, r.h - infoH - 10))
    local params = rect(x, r.y + infoH + 1, w, r.h - infoH - stockH - 2)
    drawList(dc, ctx, rect(r.x, r.y, left, r.h), list, selected)
    drawDetail(dc, ctx, rect(x, r.y, w, infoH), selected)
    W.frame(dc, params, "当前参数")
    drawParams(dc, ctx, rect(x + 3, params.y + 1, w - 6, params.h - 2), selected)
    drawStock(dc, ctx, rect(x, r.y + r.h - stockH, w, stockH))
end

local function configValue(ctx, item)
    local v = tableOrEmpty(ctx.snap.tunables)[item.name]
    if v == nil then return item.def end
    return v
end

local function configButton(ctx, box, item, edit, settings)
    local v = configValue(ctx, item)
    local opts = { primary = edit, fg = v == false and C.YELLOW or C.CYAN }
    if item.name == "AUTO_TIER" then
        local label = settings.preview and "未连接" or settings.unknown and "未知" or "Mk-" .. ({"I","II","III"})[settings.MINER_TIER]
        ctx.button(box, edit and "查看设备" or label, "devices.compactMode", "list", opts)
    elseif item.name == "PLASMA_LEVEL" and not edit then
        local label = plasmaTypes[settings.PLASMA_LEVEL][1] .. (settings.plasmaSource and "" or " 估")
        ctx.button(box, label, "devices.compactMode", "plasma", opts)
    elseif item.name == "MINER_COMPUTE" and not edit then
        local source = (ctx.snap.sides.item.plasma or {}).compute
        local label = source or (v > 0 and (v .. " 估") or "估充足")
        ctx.button(box, tostring(label), "devices.configSelect", item.name, opts)
    elseif item.name == "ROTATE_SECONDS" then
        local on = (tonumber(v) or 0) > 0
        local label = on and ("开启 " .. v .. " 秒") or "关闭"
        if edit then label = on and "关闭轮播" or "开启轮播" end
        ctx.button(box, label, "devices.rotate", nil, opts)
    elseif item.name == "AUTO_STANDBY" then
        local on = tonumber(v) == 1
        local label = on and "开启" or "关闭"
        if edit then label = on and "关闭达标停机" or "开启达标停机" end
        opts.fg = on and C.GREEN or C.YELLOW
        ctx.button(box, label, "devices.standby", nil, opts)
    else
        local label = v == false and "关闭" or tostring(v) .. (item.unit or "")
        local choice = item.choices and item.choices[tonumber(v)]
        if choice then label = label .. " " .. choice end
        if item.name == "MINER_PARALLELS" then
            if settings.MINER_PARALLELS < v then label = label .. " (限" .. settings.MINER_PARALLELS .. ")" end
        end
        ctx.button(box, edit and item.edit or label, "devices.configOpen",
            { name = item.name, value = v, label = item.label }, opts)
    end
end

local function drawConfig(dc, ctx, r)
    local settings = Mining.context(ctx.snap)
    local small = ctx.L.compact
    local groups = {
        { title = "调度与采样", accent = C.CYAN },
        { title = "生产模块", accent = C.PURPLE },
        { title = "故障恢复", accent = C.YELLOW },
        { title = "库存控制", accent = C.GREEN },
    }
    local current, active, count = M.CONFIG_NAMES[1], groups[1], 0
    for _, item in ipairs(M.CONFIG_NAMES) do
        local group = groups[item.inventory and 4 or item.recovery and 3 or item.production and 2 or 1]
        if item.name == ctx.state.configName then current, active = item, group end
        group[#group + 1] = item
        count = math.max(count, #group)
    end
    local bh = small and (r.h >= count * 2 + 8 and 2 or 1) or 3
    local topH = small and (bh * (count + 1)) or r.h - math.max(8, math.floor(r.h * 0.28))
    local pad = small and 1 or (r.w >= 140 and 3 or r.w >= 128 and 2 or 1)
    local function drawGroup(group, x, w)
        local bw = math.floor(w * 0.44)
        for i, item in ipairs(group) do
            local y = r.y + (small and i * bh or math.floor((i - 0.5) * (topH - 2) / #group))
            local label = rect(x, y, w - bw, bh)
            local bg, ry = row(dc, label, item == current, small and i % 2 == 0)
            if dc.depth == 1 and item == current then W.text(dc, x, ry, 1, ">", C.CYAN, bg) end
            W.text(dc, x + pad, ry, label.w - pad, item.label, C.BRIGHT, bg)
            ctx.addHit(label, "devices.configSelect", item.name, { kind = "row" })
            configButton(ctx, rect(x + label.w, y, bw, bh), item, false, settings)
        end
    end
    local gap = small and 1 or 2
    for col, group in ipairs(groups) do
        local left = r.x + math.floor((col - 1) * (r.w + gap) / #groups)
        local width = r.x + math.floor(col * (r.w + gap) / #groups) - gap - left
        if small then
            ctx.button(rect(left, r.y, width, bh), group.title, "devices.configSelect", group[1].name,
                { selected = group == active, fg = group.accent })
        else
            W.frame(dc, rect(left, r.y, width, topH), group.title, group.accent)
            drawGroup(group, left + pad, width - 2 * pad)
        end
    end
    if small then drawGroup(active, r.x + 1, r.w - 2) end
    local help = rect(r.x, r.y + topH + 1, r.w, r.h - topH - 1)
    local description = string.format(current.help, tostring(configValue(ctx, current)))
    if small then
        local x, w = help.x + 1, help.w - 2
        dc:fill(x, help.y, w, help.h, " ", C.TEXT, C.PANEL)
        W.text(dc, x, help.y, w, current.label, C.YELLOW, C.PANEL)
        W.text(dc, x, help.y + 1, w, description, C.TEXT, C.PANEL)
        W.text(dc, x, help.y + 2, w, "可设置范围  " .. current.range, C.DIM, C.PANEL)
        configButton(ctx, rect(x, help.y + help.h - bh, w, bh), current, true, settings)
    else
        W.frame(dc, help, current.label, C.YELLOW)
        local y = help.y + math.floor(help.h / 2)
        local bw = math.floor(help.w * 0.28)
        W.text(dc, help.x + 4, y - 1, help.w - bw - 10, description, C.TEXT, C.PANEL)
        W.text(dc, help.x + 4, y + 1, help.w - bw - 10, "可设置范围  " .. current.range, C.DIM, C.PANEL)
        configButton(ctx, rect(help.x + help.w - bw - 4, y - 1, bw, 3), current, true, settings)
    end
end

local function calibration(ctx)
    local st = ctx.state
    local kind = st.calibKind == "miner" and "miner" or "pump"
    local pk = tableOrEmpty(tableOrEmpty(ctx.snap.paramKeys)[kind])
    local names, map = SEMANTICS[kind], tableOrEmpty(pk.map)
    local sem, count = names[1], 0
    for _, name in ipairs(names) do
        if name == st.calibSemantic then sem = name end
        if map[name] then count = count + 1 end
    end
    local keys, candidate = {}, nil
    for _, key in ipairs(tableOrEmpty(pk.keys)) do
        if type(key) == "string" and key ~= "" then
            keys[#keys + 1] = key
            if st.candidate == key then candidate = key end
        end
    end
    return { kind = kind, names = names, sem = sem, count = count, map = map,
        overrides = tableOrEmpty(pk.overrides), keys = keys, candidate = candidate }
end

local function mappings(dc, ctx, r, a)
    local small = ctx.L.compact
    local offset = small and 11 or math.floor(r.w * 0.36)
    local pad = small and 1 or 3
    local x, w = r.x, r.w
    W.text(dc, x + 1, r.y, 8, "参数", C.DIM, C.PANEL)
    W.text(dc, x + offset, r.y, 8, "当前映射", C.DIM, C.PANEL)
    W.text(dc, x + w - 5, r.y, 4, "来源", C.DIM, C.PANEL)
    local step = small and math.min(3, math.floor((r.h - 1) / 3)) or 5
    local h = small and math.min(step, 2) or 3
    for i, name in ipairs(a.names) do
        local y = r.y + (small and 1 or 2) + (i - 1) * step
        local box = rect(x, y, w, h)
        local sel = a.sem == name
        local bg, ry = row(dc, box, sel, small and i % 2 == 0)
        local key = a.map[name]
        local manual = key and key == a.overrides[name]
        if sel and dc.depth == 1 then W.text(dc, x, ry, 1, ">", C.CYAN, bg) end
        W.text(dc, x + pad, ry, offset - pad, SEM_LABEL[name], C.BRIGHT, bg)
        W.text(dc, x + offset, ry, w - offset - pad - 5, key or "未映射", key and C.CYAN or C.DIM, bg)
        W.text(dc, x + w - pad - 4, ry, 4, key and (manual and "手动" or "自动") or "-", manual and C.PURPLE or C.DIM, bg, "right")
        ctx.addHit(box, "devices.cycleSem", name, { kind = "row" })
    end
end

local function candidates(dc, ctx, r, a)
    local small = ctx.L.compact
    local current = a.map[a.sem]
    local pad = small and 1 or 3
    rows(dc, ctx, r, a.keys, "deviceKeys_" .. a.kind, "等待设备上报参数键", small and 0 or 2, function(key, i, box)
        local sel = (a.candidate or current) == key
        local bg, y = row(dc, box, sel, small and i % 2 == 0)
        local mark = key == current and "● 当前" or "选择"
        if key == a.candidate then mark = "已选" end
        W.text(dc, box.x + pad, y, box.w - 2 * pad - 7, key, C.BRIGHT, bg)
        W.text(dc, box.x + box.w - pad - 6, y, 6, mark,
            key == a.candidate and C.CYAN or (key == current and C.GREEN or C.DIM), bg, "right")
        ctx.addHit(box, "devices.candidate", key, { kind = "row" })
    end)
end

local function drawCalib(dc, ctx, r)
    local a = calibration(ctx)
    local small, narrow = ctx.L.compact, r.w < 78
    local x, y, w = r.x, r.y, r.w
    local bh = small and (r.h >= 15 and 2 or 1) or 3
    local bw = small and 11 or math.floor((w - 8) / 4)
    for i, kind in ipairs({ "pump", "miner" }) do
        ctx.button(rect(x + (i - 1) * (bw + 2), y, bw, bh), KIND_LABEL[kind],
            "devices.calibKind", kind, { selected = kind == a.kind })
    end
    local info = (narrow and "" or KIND_LABEL[a.kind] .. "   /   ") .. "已映射 " .. a.count .. " 项"
    W.text(dc, x + 2 * bw + 3, y + math.floor((bh - 1) / 2), w - 2 * bw - 6, info, C.GREEN, C.BG, "right")
    y = y + bh + (small and 0 or 1)
    local bottom = r.y + r.h
    local by = bottom - (small and bh or math.min(7, r.h - 20))
    if narrow then
        local step = math.floor(w / #a.names)
        for i, name in ipairs(a.names) do
            ctx.button(rect(x + (i - 1) * step, y, step - 1, 1), SEM_LABEL[name],
                "devices.cycleSem", name, { selected = name == a.sem })
        end
        x, y, w = x + 1, y + 1, w - 2
        W.text(dc, x, y, w, "当前映射  " .. SEM_LABEL[a.sem] .. "  >  " .. (a.map[a.sem] or "未映射"), C.DIM, C.BG)
        y = y + 1
    else
        local left = math.floor((w - 4) / 2)
        local mapBox = rect(x, y, left, bottom - y)
        local keyBox = rect(x + left + 2, y, w - left - 2, bottom - y)
        if small then
            dc:fill(x, y, w, bottom - y, " ", C.TEXT, C.PANEL)
        else
            W.frame(dc, mapBox, "参数映射")
            W.frame(dc, keyBox, "候选参数键")
            divider(dc, keyBox, by - 3)
        end
        local pad = small and 1 or 3
        y = y + (small and 0 or 3)
        mappings(dc, ctx, rect(x + pad, y, left - pad * 2, bottom - y), a)
        x, w = keyBox.x + pad, keyBox.w - pad * 2
        W.text(dc, x + 1, y, w - 2, "选择" .. SEM_LABEL[a.sem] .. "对应的参数键", C.DIM, C.PANEL)
        y = y + (small and 1 or 2)
    end
    candidates(dc, ctx, rect(x, y, w, by - y - (small and 0 or 4)), a)
    local preview = SEM_LABEL[a.sem] .. "   >   " .. (a.candidate or a.map[a.sem] or "未映射")
    local confirmW = small and 10 or 23
    local pad = small and 0 or 1
    W.text(dc, x + pad, by + math.floor((bh - 1) / 2), w - 2 * pad - confirmW - 1,
        preview, C.TEXT, narrow and C.BG or C.PANEL)
    local confirm = rect(x + w - pad - confirmW, by, confirmW, bh)
    if a.candidate then
        ctx.button(confirm, "确认绑定", "devices.paramMap",
            { kind = a.kind, semantic = a.sem, key = a.candidate }, { primary = true })
    else
        W.button(dc, confirm, "确认绑定", { fg = C.DIM, disabled = dc.depth == 1 })
    end
end

local function drawPlasma(dc, ctx, r)
    local f = ctx.snap.sides.item.plasma or {}
    local s = Mining.context(ctx.snap)
    local x, y, w = r.x + 1, r.y, r.w - 2
    local h = r.h >= 24 and 2 or 1
    local function line(text, color)
        W.text(dc, x, y, w, text, color or C.TEXT, C.BG)
        y = y + h
    end
    line("等离子   " .. plasmaTypes[s.PLASMA_LEVEL][1] .. "  /  " .. (f.source or "备用估算")
        .. "    " .. (f.note or "等待读取"), f.level and C.CYAN or C.YELLOW)
    line("主网与转运器分开计数。单位 L，-- 表示没有读数。", C.DIM)
    local function columns(a,b,c,d,fg)
        local width = math.floor(w / 4)
        for i,v in ipairs({a,b,c,d}) do W.text(dc, x + (i-1)*width, y, width, v, fg, C.BG) end
        y = y + h
    end
    columns("种类","基础/并行","储罐合计","ME 储备",C.DIM)
    for i,t in ipairs(plasmaTypes) do
        local row = (f.rows or {})[i] or {}
        columns(t[1],tostring(t[3]),row.tank and Theme.shortNum(row.tank) or "--",
            row.me and Theme.shortNum(row.me) or "--", i == f.level and C.GREEN or C.TEXT)
    end
    line("转运器流体面（所有转运器共用）", C.CYAN)
    for i, label in ipairs({"自动","下","上","北","南","西","东"}) do
        local value = i == 1 and 6 or i - 2
        local bw = math.floor((w+1) / 7)
        ctx.button(rect(x + (i-1)*bw, y, bw-1, h), label, "devices.plasmaSide", value,
            {selected=ctx.snap.tunables.PLASMA_SIDE == value})
    end
    y = y + h
    if y + 2*h <= r.y + r.h then
        line("单机算力  " .. (f.compute and (f.compute .. "  反馈") or s.MINER_COMPUTE == 0 and "按充足估算" or (s.MINER_COMPUTE .. "  备用")), C.DIM)
    end
    local bw = math.floor((w+1)/2)
    ctx.button(rect(x,y,bw-1,h),"刷新读数","devices.plasmaRefresh")
    ctx.button(rect(x+bw,y,bw-1,h),"返回设备","devices.compactMode","list")
end

function M.render(dc, ctx)
    local c = ctx.L.content
    local small, narrow = ctx.L.compact, c.w < 78
    local mode = ctx.state.devicesCompactMode or "list"
    if mode == "detail" and not narrow then mode = "list" end
    local h = small and (c.h >= 17 and 2 or 1) or 3
    local x = c.x + (small and 0 or 2)
    local w = small and math.min(10, math.floor((c.w - 5) / 6)) or math.floor((c.w - 16) / 5)
    if narrow then w = math.floor((c.w - 12) / 7) end
    local function tab(key, label, extra)
        local width = w + (narrow and extra or 0)
        ctx.button(rect(x, c.y, width, h), label, "devices.compactMode", key, { selected = mode == key })
        x = x + width + (small and 1 or 3)
    end
    tab("list", narrow and "设备" or "设备管理")
    tab("config", narrow and "设置" or "运行设置")
    tab("calib", narrow and "校准" or "参数校准")
    tab("ports", "转运器", 2)
    tab("supply", "耗材管理", 4)
    if narrow then tab("detail", "详情") end
    local body = rect(c.x + 2, c.y + h + 1, c.w - 4, c.h - h - 1)
    local list, selected = deviceList(ctx)
    if small then
        local bx = c.x + c.w - w
        if bx - x > 24 then health(dc, list, x + 1, c.y, bx - x - 1, C.BG) end
        ctx.button(rect(bx, c.y, w, h), narrow and "重扫" or "重新扫描", "devices.rescan", nil, { primary = true })
        body = rect(c.x, c.y + h, c.w, c.h - h)
    end
    if mode == "plasma" then drawPlasma(dc, ctx, body)
    elseif mode == "config" then drawConfig(dc, ctx, body)
    elseif mode == "calib" then drawCalib(dc, ctx, body)
    elseif mode == "ports" then Ports.render(dc, ctx, body)
    elseif mode == "supply" then require("frontend/supply").render(dc, ctx, body)
    else drawDevices(dc, ctx, body, mode, list, selected) end
end

return M
