local Theme = require("theme")
local W = require("widgets")
local C, rect = Theme.C, W.rect
local M = {}

local VIEWS = {{"network", "选网络"}, {"stock", "耗材表"}, {"wait", "限时等待"}}
local ROLES = {"item", "fluid", "supply"}
local LABEL = {item = "物品主网", fluid = "流体主网", supply = "耗材子网"}
local TIMES = {
    {key = "wait", name = "SUPPLY_WAIT", label = "缺料等待", hint = "矿机全空闲，到时尝试切换"},
    {key = "warn", name = "SUPPLY_WARN", label = "预警时间", hint = "持续缺料多久后预警"},
    {key = "critical", name = "SUPPLY_CRITICAL", label = "严重告警", hint = "持续缺料多久后升级告警"},
    {key = "grace", name = "SUPPLY_GRACE", label = "启动宽限", hint = "补料后等待矿机恢复运行"},
}

local function lookup(s, address)
    for _, dev in ipairs(s.interfaces or {}) do
        if dev.address == address then return dev end
    end
end

local function supported(dev, role)
    if role == "fluid" then return dev.fluid end
    return dev.item
end

local function conflict(d, role, addr)
    if role == "supply" then return addr == d.item or addr == d.fluid end
    return addr == d.supply
end

local function check(s, d)
    if d.supply and (not d.item or not d.fluid) then return "启用子网须先绑定两项主网" end
    if d.supply and conflict(d, "supply", d.supply) then return "子网不能与主网同址" end
    for _, role in ipairs(ROLES) do
        local addr = d[role]
        if addr then
            local dev = lookup(s, addr)
            if not dev or not dev.online then return LABEL[role] .. "已离线" end
            if not supported(dev, role) then return LABEL[role] .. "接口不兼容" end
        end
    end
end

local function rows(dc, ctx, r, key, list, height, draw, focus)
    local pagerH = ctx.L.compact and 1 or 2
    if #list == 0 then return end
    local per = math.min(#list, math.floor(r.h / height))
    if #list > per then per = math.max(1, math.floor((r.h - pagerH) / height)) end
    local current = ctx.state.pages[key] or math.ceil((focus or 1) / per)
    local page, pages, first, last = W.paginate(#list, current, per)
    ctx.state.pages[key] = page
    local selected = focus and focus >= first and focus <= last and focus or first
    local step = math.min(height + 1, (r.h - (pages > 1 and pagerH or 0)) / per)
    for i = first, last do
        draw(list[i], i, r.y + math.floor((i - first) * step), height, i == selected)
    end
    W.pager(dc, ctx, rect(r.x, r.y + r.h - pagerH, r.w, pagerH), key, page, pages)
    return list[selected]
end

local function network(dc, ctx, r, s)
    local small, st = ctx.L.compact, ctx.state
    local x, y, w = r.x, r.y, r.w
    local d = st.supplyDraft or s.routes
    local col = math.floor(w * 0.21)
    local left = w - 3 * col
    local bh = small and (r.h >= 15 and 2 or 1) or 3
    local by = r.y + r.h - bh
    local step = small and 1 or 2
    local summary = by - 1 - 3 * step
    local function choice(dev, index, top, h)
        local bg = index % 2 == 0 and C.ROW or C.PANEL
        local ry = top + math.floor((h - 1) / 2)
        dc:fill(x, top, left, h, " ", C.TEXT, bg)
        if dev then
            local capability = dev.item and (dev.fluid and "物+液" or "物品") or (dev.fluid and "流体" or "-")
            local addr = dev.address:sub(1, left >= 48 and 36 or 8)
            if left >= 30 then addr = addr .. "  " .. (dev.label or dev.kind or "") end
            W.text(dc, x, ry, left - 11, addr, C.BRIGHT, bg)
            W.text(dc, x + left - 11, ry, 5, capability, C.DIM, bg)
            W.text(dc, x + left - 5, ry, 4, dev.online and "在线" or "离线", dev.online and C.GREEN or C.RED, bg)
        else
            W.text(dc, x, ry, left, "默认选择", C.DIM, bg)
        end
        for i, role in ipairs(ROLES) do
            local addr = dev and dev.address
            local selected = d[role] == addr
            local occupied = dev and conflict(d, role, addr)
            local disabled = dev and (not dev.online or not supported(dev, role) or occupied)
            local label = role == "supply" and "停用监测" or "自动"
            if dev then
                label = selected and "已选" or occupied and "占用" or disabled and "-" or "选用"
            end
            ctx.button(rect(x + left + (i - 1) * col + 1, top, col - 1, h), label, "supply.pick",
                {role = role, address = addr}, {selected = selected, disabled = disabled})
        end
    end
    W.text(dc, x, y, left, "接口 / 能力 / 状态", C.DIM, C.PANEL)
    for i, role in ipairs(ROLES) do
        W.text(dc, x + left + (i - 1) * col + 1, y, col - 1, LABEL[role], C.CYAN, C.PANEL, "center")
    end
    local h = small and 1 or 2
    choice(nil, 0, y + 1, h)
    y = y + 1 + h
    local list = s.interfaces or {}
    if #list == 0 then W.text(dc, x, y, w, "未发现 ME 接口，请重新扫描", C.YELLOW, C.PANEL, "center") end
    rows(dc, ctx, rect(x, y, w, summary - y), "supplyInterfaces", list, h, choice)
    for i, role in ipairs(ROLES) do
        local top = summary + (i - 1) * step
        local addr = d[role]
        local dev = addr and lookup(s, addr)
        local online = dev and dev.online
        local changed = addr ~= s.routes[role]
        local bg = changed and C.SEL or C.ROW
        dc:fill(x, top, w, 1, " ", C.TEXT, bg)
        W.text(dc, x, top, 9, LABEL[role] .. (changed and "*" or ""), C.CYAN, bg)
        W.text(dc, x + 9, top, w - 14, addr or (role == "supply" and "停用监测" or "自动"), C.BRIGHT, bg)
        if addr then W.text(dc, x + w - 4, top, 4, online and "在线" or "离线", online and C.GREEN or C.RED, bg) end
    end
    W.text(dc, x, by - 1, w, "主网可同址；子网须独立。绑定后离线不自动切换", C.DIM, C.PANEL, "center")
    local err = ctx.snap.running and "请先停止调度" or check(s, d)
    local bw = small and 10 or 18
    ctx.button(rect(x, by, bw, bh), "撤销修改", "supply.reset", nil, {disabled = not st.supplyDraft})
    W.text(dc, x + bw, by + math.floor((bh - 1) / 2), w - 2 * bw, err or (st.supplyDraft and "* 待保存" or "当前生效"),
        err and C.YELLOW or C.TEXT, C.PANEL, "center")
    ctx.button(rect(x + w - bw, by, bw, bh), "保存网络", "supply.save", nil,
        {primary = true, disabled = err ~= nil or not st.supplyDraft})
end

local function status(dc, r, s)
    local addr = s.routes.supply
    local dev = addr and lookup(s, addr)
    local offline = addr and not (dev and dev.online)
    local message = not addr and "耗材监测已停用" or offline and "耗材子网离线" or s.status or "等待采样"
    local elapsed = s.elapsed and ("已等待 " .. Theme.fmtTime(s.elapsed)) or ""
    local ew = Theme.wlen(elapsed)
    W.text(dc, r.x, r.y, r.w - ew - 1, message, offline and C.RED or (addr and C.CYAN or C.DIM), C.PANEL)
    W.text(dc, r.x + r.w - ew, r.y, ew, elapsed, C.YELLOW, C.PANEL)
    return not addr and "停用" or offline and "离线" or nil
end

local function stock(dc, ctx, r, s)
    local x, y, w = r.x, r.y, r.w
    local list, active = s.rows or {}, nil
    for i, row in ipairs(list) do if row.active then active = i; break end end
    local unavailable = status(dc, r, s)
    local recipe = "每并行：钻头4 + 普通杆4"
    local rw = Theme.wlen(recipe)
    W.text(dc, x, y + 1, w - rw - 1, "当前使用  " .. (active and list[active].label or "-"), C.PURPLE, C.PANEL)
    W.text(dc, x + w - rw, y + 1, rw, recipe, C.TEXT, C.PANEL)
    if #list == 0 then
        W.text(dc, x, y + 4, w, "暂无耗材数据，请刷新全表", C.DIM, C.PANEL, "center")
        return
    end
    local detail = y + r.h - 3
    local height = math.min(3, math.max(1, math.floor((detail - y - 3) / #list)))
    local tier, drill, rod, state = math.floor(w * 0.30), math.floor(w * 0.46), math.floor(w * 0.63), math.floor(w * 0.80)
    local function line(ry, bg, row, selected)
        local mark = selected and ">" or " "
        local name = row and (mark .. row.label) or " 材料 / 点选"
        local text, fg = "状态", C.DIM
        if row then
            if unavailable then text, fg = unavailable, unavailable == "离线" and C.RED or C.DIM
            elseif row.error then text, fg = "异常", C.RED
            elseif row.ready == nil then text, fg = "待查", C.DIM
            elseif row.ready then text, fg = "可用", C.GREEN
            else text, fg = "缺料", C.YELLOW end
            if row.active then text = "当前 " .. text end
        end
        W.text(dc, x, ry, tier - 1, name, row and C.BRIGHT or C.DIM, bg)
        W.text(dc, x + tier, ry, drill - tier, row and row.tiers or "等级", row and C.PURPLE or C.DIM, bg)
        local function count(offset, width, n, title)
            local value = not row and title or unavailable and "-" or Theme.shortNum(n)
            W.text(dc, x + offset, ry, width, value, n and n < 4 and C.YELLOW or C.TEXT, bg, "right")
        end
        count(drill, rod - drill - 1, row and row.drill, "钻头")
        count(rod, state - rod - 1, row and row.rod, "普通杆")
        W.text(dc, x + state, ry, w - state, text, fg, bg, "right")
    end
    line(y + 2, C.PANEL)
    local row = rows(dc, ctx, rect(x, y + 3, w, detail - y - 3), "supplyStock", list, height,
        function(item, i, top, h, selected)
            local bg = W.row(dc, x, top, w, h, i, selected)
            line(top + math.floor((h - 1) / 2), bg, item, selected)
            ctx.addHit(rect(x, top, w, h), "supply.row", i, {kind = "row"})
        end, ctx.state.supplyRow or active)
    local age = row.age and ("上次读取 " .. Theme.fmtTime(row.age) .. " 前") or "尚未读取"
    W.text(dc, x, detail, w, row.label .. "   " .. age .. "   " .. (row.error or ""), row.error and C.RED or C.CYAN, C.PANEL)
    W.text(dc, x, detail + 1, w, "2.9.3 钻头    " .. (row.drillId or "-"), C.DIM, C.PANEL)
    W.text(dc, x, detail + 2, w, "只读  普通杆  " .. (row.rodId or "-"), C.DIM, C.PANEL)
end

local function wait(dc, ctx, r, s)
    status(dc, r, s)
    local step = (r.h - 2) / #TIMES
    local h = math.min(3, math.floor(step))
    local bw = math.floor(r.w * 0.25)
    local offset = math.floor(r.w * 0.23)
    for i, item in ipairs(TIMES) do
        local top = r.y + 1 + math.floor((i - 0.5) * step - h / 2)
        local ry = top + math.floor((h - 1) / 2)
        local bg = W.row(dc, r.x, top, r.w - bw, h, i)
        W.text(dc, r.x + 1, ry, offset - 1, item.label, C.BRIGHT, bg)
        W.text(dc, r.x + offset, ry, r.w - offset - bw, item.hint, C.DIM, bg)
        ctx.button(rect(r.x + r.w - bw, top, bw, h), tostring(s[item.key]) .. " 秒", "supply.edit", i, {fg = C.CYAN})
    end
    W.text(dc, r.x, r.y + r.h - 1, r.w, "点击秒数修改，调度运行中可设置", C.DIM, C.PANEL, "center")
end

function M.render(dc, ctx, body)
    local s, st = ctx.snap.supply, ctx.state
    if not s then
        W.text(dc, body.x, body.y, body.w, "等待耗材数据", C.DIM, C.BG, "center")
        return
    end
    local view = st.supplyView or (s.routes.supply and "stock" or "network")
    local small = ctx.L.compact
    local h = small and (body.h >= 17 and 2 or 1) or 3
    local step = math.floor((body.w + 1) / 4)
    for i, tab in ipairs(VIEWS) do
        ctx.button(rect(body.x + (i - 1) * step, body.y, step - 1, h), tab[2], "supply.view", tab[1], {selected = view == tab[1]})
    end
    ctx.button(rect(body.x + 3 * step, body.y, body.w - 3 * step, h), "刷新全表", "supply.refresh", nil, {fg = C.CYAN})
    local r = rect(body.x, body.y + h, body.w, body.h - h)
    if small then
        dc:fill(r.x, r.y, r.w, r.h, " ", C.TEXT, C.PANEL)
    else
        W.frame(dc, r, "耗材管理", C.PURPLE)
        r = rect(r.x + 3, r.y + 1, r.w - 6, r.h - 2)
    end
    if view == "network" then network(dc, ctx, r, s)
    elseif view == "stock" then stock(dc, ctx, r, s)
    else wait(dc, ctx, r, s) end
end

function M.action(app, action, data, pushNumpad)
    local st = app.state
    local snap = st.lastSnapshot or {}
    local s = snap.supply
    if not s then return false end
    if action == "supply.view" then st.supplyView = data
    elseif action == "supply.refresh" then app:_cmd("supply.refresh", {})
    elseif action == "supply.reset" then st.supplyDraft = nil
    elseif action == "supply.pick" then
        local role, addr = data.role, data.address
        local d = st.supplyDraft or {item = s.routes.item, fluid = s.routes.fluid, supply = s.routes.supply}
        if not LABEL[role] then return false end
        if addr then
            local dev = lookup(s, addr)
            if not dev or not dev.online or not supported(dev, role) or conflict(d, role, addr) then return false end
        end
        d[role] = addr
        st.supplyDraft = nil
        for _, key in ipairs(ROLES) do if d[key] ~= s.routes[key] then st.supplyDraft = d end end
    elseif action == "supply.save" then
        local d = st.supplyDraft
        if not d then return false end
        local err = snap.running and "请先停止调度" or check(s, d)
        if err then app:_toast(err, "warn")
        elseif app:_cmd("supply.configure", d) then st.supplyDraft = nil end
    elseif action == "supply.row" then
        st.supplyRow = data
        local row = s.rows[data]
        if row.error then app:_toast(row.error, "warn") end
    elseif action == "supply.edit" then
        local item = TIMES[data]
        local range = item.key == "grace" and "5 至 3600 秒" or "5 至 86400 秒"
        pushNumpad(app, item.label .. "  " .. range, s[item.key], function(n)
            app:_cmd("config.set", {name = item.name, value = n})
        end)
    else return false end
    return true
end

return M
