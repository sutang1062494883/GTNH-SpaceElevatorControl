local W = require("widgets")
local Theme = require("theme")
local C = Theme.C
local M = {}

function M.clean(s)
    return (tostring(s or ""):gsub("[%c]", ""):gsub("§[%da-fk-orA-FK-OR]", ""):gsub("　", " "):gsub("：", ":"))
end

function M.append(app, old, text, limit)
    text = M.clean(text)
    if #old + #text > limit then
        app:_toast("输入过长，上限 " .. limit .. " 字节", "warn")
        return old
    end
    return old .. text
end

function M.tail(s, width)
    while Theme.wlen(s) > width and #s > 0 do
        s = Theme.usub(s, 2)
    end
    return s
end

function M.open(app, title, initial, limit, accept)
    app:_pushModal({type = "textpad", title = title, text = initial or "", limit = limit, accept = accept})
end

function M.key(app, m, key)
    if key == "ok" then
        if m.accept(m.text) ~= false then app:_popModal() end
    elseif key == "clear" then m.text = ""
    elseif key == "back" then m.text = Theme.usub(m.text, 1, Theme.ulen(m.text) - 1)
    elseif key == "shift" then m.shift = not m.shift
    else m.text = M.append(app, m.text, key, m.limit) end
    return true
end

function M.render(dc, ctx, m)
    local r = W.modalBox(dc, ctx, 88, 29, m.title)
    local x, y, w = r.x + 2, r.y + 1, r.w - 4
    local h = r.h >= 25 and 3 or r.h >= 18 and 2 or 1
    local gap = r.h >= 29 and 1 or 0
    dc:fill(x, y, w, h, " ", C.TEXT, C.SEL)
    W.text(dc, x + 1, y + math.floor((h - 1) / 2), w - 2, M.tail(m.text, w - 3) .. "_", C.BRIGHT, C.SEL)
    y = y + h + 1
    for i, row in ipairs({"1234567890", "qwertyuiop", "asdfghjkl:", "zxcvbnm._-", "#/"}) do
        local step = math.floor((w + 1) / 10)
        local left = x + math.floor((w - (10 * step - 1)) / 2)
        for j = 1, #row do
            local key = row:sub(j,j)
            if m.shift then key = key:upper() end
            ctx.button(W.rect(left + (j-1)*step, y, step - 1, h), key, "text.key", key, {bg = i % 2 == 0 and C.ROW or C.BTN})
        end
        if i == 5 then
            for j, k in ipairs({{"大小写","shift"},{"空格"," "},{"退格","back"},{"清空","clear"}}) do
                ctx.button(W.rect(left + j*2*step, y, 2*step - 1, h), k[1], "text.key", k[2], {fg = C.YELLOW, selected = j == 1 and m.shift})
            end
        end
        y = y + h + gap
    end
    local bottom = r.y + r.h - h - 1
    if bottom > y then W.text(dc, x, y, w, "支持键盘输入和中文粘贴", C.DIM) end
    local half = math.floor(w/2)
    ctx.button(W.rect(x, bottom, half - 1, h), "取消", "modal.close")
    ctx.button(W.rect(x + half, bottom, w - half, h), "确定", "text.key", "ok", {primary = true})
end

return M
