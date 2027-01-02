local Theme = require("theme")
local W = require("widgets")
local C, rect = Theme.C, W.rect
local M = {}

local SIDES = {[0] = "下", "上", "北", "南", "西", "东"}
local ROLES = {"drone", "input", "sample"}
local LABEL = {drone = "无人机箱", input = "输入总线", sample = "样品箱"}

local function sideName(side)
    return tostring(side) .. SIDES[side]
end

local function summary(p)
    return "无人机箱 " .. sideName(p.drone) .. "  输入总线 " .. sideName(p.input) .. "  样品箱 " .. sideName(p.sample)
end

local function distinct(d)
    return d.drone ~= d.input and d.drone ~= d.sample and d.input ~= d.sample
end

local function selection(p, st)
    local addr = st.portsAddress or p.address or p.first
    for i, dev in ipairs(p.list) do
        if dev.address == addr then return i, dev end
    end
    return 1, p.list[1]
end

local function selector(dc, ctx, box, list, index, dev)
    local x, y, w, h = box.x, box.y, box.w, box.h
    local bw = w < 70 and 4 or 8
    local scanW = ctx.L.compact and 10 or 18
    local right = x + w - 2 * scanW - bw - 2
    local function step(left, delta, label)
        local target = list[(index - 1 + delta) % #list + 1]
        ctx.button(rect(left, y, bw, h), label, "ports.edit", {address = target.address}, {disabled = #list == 1})
    end
    step(x, -1, bw == 4 and "<" or "< 上台")
    step(right, 1, bw == 4 and ">" or "下台 >")
    local _, state, fg = Theme.stateCode(dev.state)
    local title = index .. "/" .. #list .. "  " .. state .. "  " .. dev.address:sub(1, w < 70 and 8 or 36)
    W.text(dc, x + bw + 1, y + math.floor((h - 1) / 2), right - x - bw - 2, title, fg, C.PANEL, "center")
    ctx.button(rect(x + w - 2 * scanW - 1, y, scanW, h), "读取诊断", "ports.inspect", dev.address, {disabled = dev.state == "offline"})
    ctx.button(rect(x + w - scanW, y, scanW, h), "扫描六面", "ports.scan", dev.address,
        {fg = C.CYAN, disabled = dev.state == "offline"})
end

local function faces(dc, ctx, r, dev, draft, locked)
    local x, y, w = r.x, r.y, r.w
    local col = math.floor(w * 0.18)
    local diag = w - 3 * col
    local slots = w < 70 and 4 or 8
    local nameW = diag - slots - 5
    W.text(dc, x, y, 4, "方向", C.DIM, C.PANEL)
    W.text(dc, x + 5, y, nameW, "容器类型/原因", C.DIM, C.PANEL)
    W.text(dc, x + diag - slots, y, slots, "槽位", C.DIM, C.PANEL, "right")
    for i, role in ipairs(ROLES) do
        W.text(dc, x + diag + (i - 1) * col + 1, y, col - 1, LABEL[role], C.CYAN, C.PANEL, "center")
    end
    local step = (r.h - 1) / 6
    local h = math.min(3, math.floor(step))
    for side = 0, 5 do
        local top = y + 1 + math.floor((side + 0.5) * step - h / 2)
        local ry = top + math.floor((h - 1) / 2)
        local bg = side % 2 == 0 and C.ROW or C.PANEL
        dc:fill(x, top, diag, h, " ", C.TEXT, bg)
        local f = dev.faces and dev.faces[side + 1]
        local text, fg = dev.state == "offline" and "已离线" or "未扫描", C.DIM
        if f then
            text, fg = f.name or f.error, f.error and C.YELLOW or C.GREEN
            if f.name and f.error then text = f.error .. " / " .. f.name end
        end
        W.text(dc, x, ry, 4, sideName(side), C.BRIGHT, bg)
        W.text(dc, x + 5, ry, nameW, text, fg, bg)
        W.text(dc, x + diag - slots, ry, slots, f and f.size or "-", C.TEXT, bg, "right")
        if f and Theme.wlen(text) > nameW then
            ctx.addHit(rect(x, top, diag, h), "ports.edit", {detail = text}, {kind = "row"})
        end
        for i, role in ipairs(ROLES) do
            local button = rect(x + diag + (i - 1) * col + 1, top, col - 1, h)
            local selected = draft[role] == side
            ctx.button(button, selected and "已选" or sideName(side), not locked and "ports.edit" or nil,
                {role = role, side = side, address = dev.address}, {selected = selected, disabled = locked and not selected})
        end
    end
end

function M.render(dc, ctx, body)
    local p, st = ctx.snap.ports, ctx.state
    if not p or not p.list or #p.list == 0 then
        W.text(dc, body.x, body.y + math.floor(body.h / 2), body.w, "未发现转运器，请接入后重新扫描", C.DIM, C.BG, "center")
        return
    end
    local small, running = ctx.L.compact, ctx.snap.running
    local x, y, w, bottom = body.x, body.y, body.w, body.y + body.h
    if small then
        dc:fill(x, y, w, body.h, " ", C.TEXT, C.PANEL)
    else
        W.frame(dc, body, "转运器  /  六面容器诊断与方向配置")
        x, y, w, bottom = x + 3, y + 1, w - 6, bottom - 1
    end
    local index, dev = selection(p, st)
    local offline = dev.state == "offline"
    local draft = not running and st.portsDraft or p
    local locked = running or offline
    local bh = small and (body.h >= 18 and 2 or 1) or 3
    selector(dc, ctx, rect(x, y, w, bh), p.list, index, dev)
    y = y + bh + (small and 0 or 1)
    local footer = bottom - (small and 3 or 6)
    faces(dc, ctx, rect(x, y, w, footer - y), dev, draft, locked)

    local addr = p.address or p.first or "-"
    local source = (p.address and "@" or "自动@") .. addr:sub(1, w < 100 and 8 or 36)
    local active = w < 60 and ("无人机" .. sideName(p.drone) .. " 总线" .. sideName(p.input) .. " 样品" .. sideName(p.sample)) or summary(p)
    W.text(dc, x, footer, w, "生效  " .. active .. "  " .. source, C.TEXT, C.PANEL)
    if bh ~= 2 then
        W.text(dc, x, footer + 1, w, "全部转运器共用方向；样品库读取所选箱的全部槽位", C.DIM, C.PANEL)
    end
    local valid = distinct(draft)
    local changed = dev.address ~= (p.address or p.first) or p.drone ~= draft.drone or p.input ~= draft.input or p.sample ~= draft.sample
    local msg = running and "运行中，停调度后可改" or offline and "离线，请切换转运器"
        or not valid and "三个方向不能重复" or changed and "待保存" or p.address and "已保存" or "保存可锁定样品地址"
    local bw = small and 12 or 22
    local by = bottom - bh
    ctx.button(rect(x, by, bw, bh), "撤销修改", "ports.edit", {reset = true}, {disabled = running or not changed})
    W.text(dc, x + bw, by + math.floor((bh - 1) / 2), w - 2 * bw, msg,
        (locked or not valid) and C.YELLOW or C.TEXT, C.PANEL, "center")
    local data = {address = dev.address, drone = draft.drone, input = draft.input, sample = draft.sample}
    ctx.button(rect(x + w - bw, by, bw, bh), "保存设置", "ports.save", data,
        {primary = true, disabled = locked or not valid})
end

function M.handle(app, action, data)
    local st = app.state
    local snap = st.lastSnapshot or {}
    if action == "ports.inspect" then
        local p = snap.ports or {}
        local addr = data or p.address or p.first
        if addr and app:_cmd("ports.inspect", {}, true) then
            st.pages.droneInspect = 1
            app:_pushModal({type = "droneInspect", address = addr})
        end
        return true
    end
    if action == "ports.scan" then
        if app:_cmd("ports.scan", {address = data}, true) then app:_toast("六面扫描完成，方向配置保留", "ok") end
        return true
    end
    if type(data) ~= "table" then return false end
    if action == "ports.edit" and data.detail then
        app:_toast(data.detail, "info")
    elseif action == "ports.edit" and data.address and not data.role then
        st.portsAddress = data.address
    elseif snap.running then
        app:_toast("请先停止调度再修改转运器配置", "warn")
    elseif action == "ports.edit" and data.reset then
        st.portsAddress, st.portsDraft = nil, nil
    elseif action == "ports.edit" and LABEL[data.role] and SIDES[data.side] then
        local p = snap.ports
        st.portsAddress = data.address or st.portsAddress
        st.portsDraft = st.portsDraft or {drone = p.drone, input = p.input, sample = p.sample}
        st.portsDraft[data.role] = data.side
    elseif action == "ports.save" and distinct(data) then
        app:_pushModal({type = "confirm", title = "保存转运器配置", accept = "保存",
            lines = {"全部转运器共用以下方向：", summary(data), "样品库读取以下转运器的样品箱全部槽位：", data.address},
            onOk = function()
                if st.lastSnapshot.running then return app:_toast("请先停止调度", "warn") end
                if app:_cmd("ports.configure", data, true) then
                    st.portsAddress, st.portsDraft = nil, nil
                    app:_toast("方向和样品箱地址已保存", "ok")
                end
            end})
    else
        return false
    end
    return true
end

return M
