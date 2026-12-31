local W = require("widgets")
local Theme = require("theme")
local C = Theme.C

local function render(dc, ctx, m)
    local r = W.modalBox(dc, ctx, 98, 34, "无人机读取诊断  /  " .. m.address:sub(1,8))
    local reads = ctx.snap.sides.item.droneReads or {}
    local pair = (reads.details or {})[m.address] or {}
    local x, y, w = r.x + 2, r.y + 1, r.w - 4
    local large = r.h >= 28
    local h = large and 3 or 1
    local lines = {}
    local function source(title, inv, err)
        local status = inv and string.format("%s  %d 格  %d 台", inv.method, inv.size, inv.total) or tostring(err or "设备离线")
        W.text(dc, x, y, w, title .. "   " .. status, inv and C.GREEN or C.RED)
        y = y + (large and 2 or 1)
        if inv then
            if inv.reason then lines[#lines + 1] = {note = title .. "  逐槽回退：" .. inv.reason} end
            for _, d in ipairs(inv.drones) do lines[#lines + 1] = {name = title, drone = d} end
        elseif err then
            local msg = tostring(err):gsub("%s+", " ")
            while msg ~= "" do
                local part = Theme.fit(msg, w - 2):gsub("~$", "")
                if part == "" then break end
                lines[#lines + 1] = {note = part}
                msg = Theme.usub(msg, Theme.ulen(part) + 1)
            end
        end
    end
    source("末影箱", pair.chest, pair.chestError)
    source("输入总线", pair.bus, pair.busError)
    local bottom = r.y + r.h - h - 1
    local rowH = large and 2 or 1
    local page, count, first, last = W.paginate(#lines, ctx.state.pages.droneInspect, math.floor((bottom - y - h - 2) / rowH))
    ctx.state.pages.droneInspect = page
    W.text(dc, x, y, w, "来源      槽位   等级   数量   物品名称", C.DIM)
    y = y + 1
    if #lines == 0 then W.text(dc, x, y, w, "未发现采矿无人机", C.DIM) end
    for i = first, last do
        local row, bg = lines[i], i % 2 == 0 and C.PANEL or C.ROW
        dc:fill(x, y, w, rowH, " ", C.TEXT, bg)
        if row.note then W.text(dc, x, y, w, row.note, C.YELLOW, bg)
        else
            local d = row.drone
            W.text(dc, x, y, 9, row.name, C.TEXT, bg)
            W.text(dc, x + 10, y, 6, d.slot, C.BRIGHT, bg)
            W.text(dc, x + 17, y, 6, "T" .. d.level, C.CYAN, bg)
            W.text(dc, x + 24, y, 5, d.size, C.GREEN, bg)
            W.text(dc, x + 31, y, w - 31, d.label, C.TEXT, bg)
        end
        y = y + rowH
    end
    W.pager(dc, ctx, W.rect(x, bottom - h - 1, w, h), "droneInspect", page, count)
    local half = math.floor(w/2)
    ctx.button(W.rect(x, bottom, half - 1, h), "重新读取", "drone.refresh", nil, {fg = C.CYAN})
    ctx.button(W.rect(x + half, bottom, w - half, h), "关闭", "modal.close")
end

return {render = render}
