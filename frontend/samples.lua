local Theme = require("theme")
local Text = require("textpad")
local W = require("widgets")
local C, rect = Theme.C, W.rect
local M = {}

local function key(item)
    return item.name .. ":" .. math.floor(item.damage or 0)
end

local function label(item)
    return Text.clean(item.label or item.name)
end

function M.filter(app, m, text)
    m.query = Text.clean(text)
    m.page, m.pages, m.first, m.last = 1, 1, nil, nil
    local q = m.query:lower():gsub("^%s+", ""):gsub("%s+$", "")
    if q == "" then m.list = m.all; return end
    m.list = {}
    local bySlot = q:sub(1, 1) == "#"
    local slot = tonumber(q:match("^#(%d+)$"))
    local damage = tonumber(q:match("^%d+$"))
    local match = q:find("[a-z\195-\199]") and require("mining_pinyin")(q)
    for _, item in ipairs(m.all) do
        local found
        if bySlot then found = item.slot == slot
        elseif damage then found = (item.damage or 0) == damage
        else
            local name = label(item)
            found = name:lower():find(q, 1, true) or key(item):lower() == q
                or item.name:lower():find(q, 1, true) or (match and match(name))
        end
        if found then m.list[#m.list + 1] = item end
    end
end

local function setList(app, m, list, err)
    m.all, m.err = list or {}, err
    if m.info.invalid and not m.pending and not err then
        if #m.all == 0 then m.err = m.info.error or "样品数据无效"
        else app:_toast("已跳过 " .. m.info.invalid .. " 格无效样品", "warn") end
    end
    table.sort(m.all, function(a, b) return a.slot < b.slot end)
    M.filter(app, m, m.query)
end

local function refresh(app, m)
    local list, err, info = app.backend.samples()
    m.info, m.cache = info or {}, {}
    m.pending = m.info.advance and list
    if m.pending then setList(app, m, {})
    elseif list then setList(app, m, list)
    else setList(app, m, nil, err or "无法读取样品箱") end
end

function M.open(app, callback, entry)
    local m = {type = "samples", query = "", callback = callback, entry = entry}
    refresh(app, m)
    app:_pushModal(m)
end

function M.idle(app, m)
    local st = app.state
    if not m or st.modals[#st.modals] ~= m or st.diagnostics then return false end
    if m.pending then
        local done, err = m.info.advance()
        if done or err then
            local list = m.pending
            m.pending, m.info.advance = nil, nil
            setList(app, m, done and list or nil, err)
        end
        return true
    end
    if not m.first then return false end
    for i = m.first, m.last do
        local item = m.list[i]
        local id = key(item)
        if m.cache[id] == nil then
            local result = app.backend.previewItem(item)
            m.cache[id] = result and not result.error and result.count or false
            return true
        end
    end
    return false
end

function M.handle(app, action, data)
    local m = app.state.modals[#app.state.modals]
    if not m or m.type ~= "samples" then return false end
    if action == "samples.search" then
        Text.open(app, "搜索样品  /  拼音、中文、ID、#槽号", m.query, 160, function(q) M.filter(app, m, q) end)
    elseif action == "samples.clear" then M.filter(app, m, "")
    elseif action == "samples.refresh" then refresh(app, m)
    elseif action == "samples.cancel" then app:_popModal()
    elseif action == "samples.prev" or action == "samples.next" then
        m.page = math.max(1, math.min(m.pages, m.page + (action == "samples.prev" and -1 or 1)))
        m.first, m.last = nil, nil
    elseif action == "samples.select" then
        if not m.first or data < m.first or data > m.last then return false end
        local result, err = app.backend.selectSample(m.list[data])
        if not result then app:_toast(err or "样品已变化，请刷新", "warn"); return true end
        app:_popModal()
        m.callback(result)
    else return false end
    return true
end

local function stock(count, width)
    if count == nil then return "...", C.DIM end
    if count == false then return "读取失败", C.RED end
    local s = Theme.comma(count)
    return #s <= width and s or Theme.shortNum(count), C.GREEN
end

local function footer(dc, ctx, m, x, y, w, bh)
    local bw = math.min(16, math.floor(w / 5))
    ctx.button(rect(x, y, bw, bh), "< 上页", "samples.prev", nil, {disabled = m.page == 1})
    W.text(dc, x + bw, y + math.floor((bh - 1) / 2), w - 4 * bw - 2, m.page .. " / " .. m.pages, C.DIM, C.BG, "center")
    ctx.button(rect(x + w - 3 * bw - 2, y, bw, bh), "下页 >", "samples.next", nil, {disabled = m.page == m.pages, fg = C.CYAN})
    ctx.button(rect(x + w - 2 * bw - 1, y, bw, bh), "刷新", "samples.refresh", nil, {fg = C.CYAN})
    ctx.button(rect(x + w - bw, y, bw, bh), "取消", "samples.cancel")
end

function M.render(dc, ctx, m)
    local title = (m.entry and "选择监控样品  " or "样品箱  ") .. #m.all .. "/" .. (m.info.size or "?") .. " 格  " .. (m.info.method or "")
    if m.query ~= "" then title = title .. "  匹配 " .. #m.list end
    local r = W.modalBox(dc, ctx, 144, 44, title)
    local x, y, w = r.x + 2, r.y + 1, r.w - 4
    local tiny, large = w < 70, r.h >= 32
    local bh = large and 3 or r.h >= 21 and 2 or 1
    local bottom = r.y + r.h - bh - 1
    local searchW = w - (tiny and 7 or 11)
    dc:fill(x, y, searchW, bh, " ", C.TEXT, C.PANEL)
    ctx.addHit(rect(x, y, searchW, bh), "samples.search")
    local query = m.query ~= "" and Text.tail(m.query, searchW - 3) .. "_" or "中文/拼音/首字母/ID/Damage/#槽号"
    W.text(dc, x + 1, y + math.floor((bh - 1) / 2), searchW - 2, query, m.query ~= "" and C.BRIGHT or C.DIM, C.PANEL)
    ctx.button(rect(x + searchW + 1, y, w - searchW - 1, bh), "清空", "samples.clear")
    y = y + bh + (large and 1 or 0)
    if m.entry then
        local bw = math.floor((w + 1) / 3)
        ctx.button(rect(x, y, bw - 1, bh), "批量导入", "samples.batch", nil,
            {primary = true, disabled = m.pending or #m.all == 0})
        ctx.button(rect(x + bw, y, bw - 1, bh), "原矿目录", "samples.catalog", nil, {fg = C.CYAN})
        ctx.button(rect(x + 2*bw, y, w - 2*bw, bh), "手动输入", "samples.manual")
        y = y + bh + (large and 1 or 0)
    end
    local rowH = (tiny or large) and 2 or 1
    m.page, m.pages, m.first, m.last = W.paginate(#m.list, m.page, math.floor((bottom - y - 1) / rowH))
    footer(dc, ctx, m, x, bottom, w, bh)
    if #m.list == 0 then
        local msg = m.err or (#m.all == 0 and "样品箱为空，放入样品后点刷新" or "无匹配样品，请修改搜索条件")
        if m.pending then msg = "正在读取样品箱  " .. m.info.progress .. " / " .. m.info.size end
        y = math.floor((y + bottom) / 2) - 1
        W.text(dc, x, y, w, msg, m.err and C.RED or C.YELLOW, C.BG, "center")
        if m.err then W.text(dc, x, y + 2, w, "检查转运器和样品箱方向后点刷新", C.DIM, C.BG, "center") end
        return
    end
    local countW = large and 22 or 12
    local nameW = tiny and (w - countW - 6) or math.floor(w * 0.30)
    local idX = tiny and x + 5 or x + 6 + nameW
    local idW = tiny and w - 5 or x + w - countW - 1 - idX
    W.text(dc, x, y, 4, "槽位", C.DIM)
    W.text(dc, x + 5, y, nameW, tiny and "样品 / ID:Damage" or "样品名称（点击选择）", C.DIM)
    if not tiny then W.text(dc, idX, y, idW, "ID:Damage", C.DIM) end
    W.text(dc, x + w - countW, y, countW, "ME 库存", C.DIM, C.BG, "right")
    for i = m.first, m.last do
        local item = m.list[i]
        local yy = y + 1 + (i - m.first) * rowH
        local bg = i % 2 == 0 and C.PANEL or C.ROW
        dc:fill(x, yy, w, rowH, " ", C.TEXT, bg)
        W.text(dc, x, yy, 4, "#" .. item.slot, C.CYAN, bg)
        W.text(dc, x + 5, yy, nameW, label(item), C.BRIGHT, bg)
        local suffix = ":" .. math.floor(item.damage or 0)
        W.text(dc, idX, yy + (tiny and 1 or 0), idW, Theme.fit(item.name, idW - #suffix) .. suffix, C.DIM, bg)
        local amount, color = stock(m.cache[key(item)], countW)
        W.text(dc, x + w - countW, yy, countW, amount, color, bg, "right")
        ctx.addHit(rect(x, yy, w, rowH), "samples.select", i, {kind = "row", id = item.slot})
    end
end

return M
