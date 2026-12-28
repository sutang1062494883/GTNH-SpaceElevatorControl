local unpack = table.unpack or unpack
-- pages/targets.lua
-- 目标页 + 流体选择器（带搜索）/新增物品 模态内容。
-- 内置静态流体目录为 v1 FLUID_DEFS 的纯数据只读拷贝（40 项，不 require config），供搜索选择。

local Theme = require("theme")
local Widgets = require("widgets")

local M = {}

-- key=流体名, label=显示名, planet=星球类型, gas=气体类型（与旧版 FLUID_DEFS 对齐）
M.FLUIDS = {
    { key = "liquidair", label = "液态空气", planet = 8, gas = 2 },
    { key = "helium", label = "氦", planet = 5, gas = 4 },
    { key = "fluorine", label = "氟", planet = 7, gas = 2 },
    { key = "unknowwater", label = "不明液体", planet = 8, gas = 4 },
    { key = "hydrofluoricacid_gt5u", label = "氢氟酸", planet = 7, gas = 1 },
    { key = "sulfuricacid", label = "硫酸", planet = 4, gas = 1 },
    { key = "oil", label = "石油", planet = 4, gas = 3 },
    { key = "ic2distilledwater", label = "蒸馏水", planet = 8, gas = 5 },
    { key = "chlorobenzene", label = "氯苯", planet = 2, gas = 1 },
    { key = "helium-3", label = "氦-3", planet = 5, gas = 2 },
    { key = "deuterium", label = "氘", planet = 6, gas = 1 },
    { key = "tritium", label = "氚", planet = 6, gas = 2 },
    { key = "lava", label = "岩浆", planet = 3, gas = 3 },
    { key = "methane", label = "甲烷", planet = 5, gas = 9 },
    { key = "ethylene", label = "乙烯", planet = 6, gas = 5 },
    { key = "molten.iron", label = "熔融铁", planet = 4, gas = 2 },
    { key = "molten.copper", label = "熔融铜", planet = 8, gas = 3 },
    { key = "molten.tin", label = "熔融锡", planet = 8, gas = 7 },
    { key = "molten.lead", label = "熔融铅", planet = 4, gas = 5 },
    { key = "argon", label = "氩", planet = 5, gas = 7 },
    { key = "radon", label = "氡", planet = 8, gas = 6 },
    { key = "krypton", label = "氪", planet = 5, gas = 8 },
    { key = "xenon", label = "氙", planet = 6, gas = 4 },
    { key = "endergoo", label = "末影黏浆", planet = 3, gas = 1 },
    { key = "liquid_extra_heavy_oil", label = "极重油", planet = 3, gas = 2 },
    { key = "gas_natural_gas", label = "天然气", planet = 3, gas = 4 },
    { key = "liquid_heavy_oil", label = "重油", planet = 4, gas = 4 },
    { key = "liquid_medium_oil", label = "原油", planet = 4, gas = 6 },
    { key = "liquid_light_oil", label = "轻油", planet = 4, gas = 7 },
    { key = "carbondioxide", label = "二氧化碳", planet = 4, gas = 8 },
    { key = "carbonmonoxide", label = "一氧化碳", planet = 5, gas = 1 },
    { key = "saltwater", label = "盐水", planet = 5, gas = 3 },
    { key = "liquidoxygen", label = "液氧", planet = 5, gas = 5 },
    { key = "neon", label = "氖", planet = 5, gas = 6 },
    { key = "liquid_hydricsulfur", label = "硫化氢", planet = 5, gas = 10 },
    { key = "ethane", label = "乙烷", planet = 5, gas = 11 },
    { key = "ammonia", label = "氨", planet = 6, gas = 3 },
    { key = "nitrogen", label = "氮", planet = 7, gas = 3 },
    { key = "oxygen", label = "氧", planet = 7, gas = 4 },
    { key = "hydrogen", label = "氢", planet = 8, gas = 1 },
}

local function arr(t) return type(t) == "table" and t or {} end
local function tbl(t) return type(t) == "table" and t or nil end
local function s(v) return v ~= nil and tostring(v) or "" end

local function findTarget(list, key)
    if not key then return nil end
    for _, t in ipairs(list) do
        if type(t) == "table" and t.key == key then return t end
    end
    return nil
end

local function getSelected(snap, state)
    local list = arr(tbl(snap) and snap.targets)
    local t = findTarget(list, state.selectedTarget) or list[1]
    return t
end

function M.filteredFluids(search)
    local q = tostring(search or ""):lower()
    q = q:gsub("^%s+", ""):gsub("%s+$", "")
    local out = {}
    for _, f in ipairs(M.FLUIDS) do
        if q == "" then
            out[#out + 1] = f
        else
            local fk = tostring(f.key):lower()
            local fl = tostring(f.label):lower()
            if string.find(fk, q, 1, true) or string.find(fl, q, 1, true) then
                out[#out + 1] = f
            end
        end
    end
    return out
end

local function drawEditor(dc, ctx, rect, t)
    Widgets.panel(dc, rect, "目标编辑")
    local x, y, w = rect.x + 2, rect.y + 1, rect.w - 4
    if not t then
        dc:text(x, y + 1, "暂无选中目标。请新增流体或物品目标。", Theme.C.YELLOW, Theme.C.BG, w)
        return
    end
    local tag, stext, sfg = Theme.targetCode(t)
    dc:text(x, y, Theme.fit("名称: " .. s(t.label), w - 20), Theme.C.BRIGHT, Theme.C.BG, math.max(1, w - 20))
    dc:text(x, y + 1, tag .. stext, sfg, Theme.C.BG, 12)
    dc:text(x + 12, y + 1, "来源: " .. s(t.source or "GUI"), Theme.C.CYAN, Theme.C.BG, 14)
    dc:text(x + 26, y + 1, "key: " .. s(t.key), Theme.C.DIM, Theme.C.BG, math.max(1, w - 26))

    local goal = tonumber(t.goal) or 0
    local cur = tonumber(t.cur) or 0
    local ratio = tonumber(t.ratio) or (goal > 0 and cur / goal or 0)
    Widgets.progress(dc, x, y + 3, math.max(8, math.min(48, w - 22)), ratio)
    dc:text(x + math.min(50, w - 20), y + 3, Theme.fit("cur=" .. Theme.shortNum(cur), 20), Theme.C.TEXT, Theme.C.BG, 20)

    local info = t.kind == "item"
        and string.format("kind=item  无人机等级=%s 程序=%s para=%s", s(t.droneLevel), s(t.program), s(t.para))
        or string.format("kind=fluid 星球=%s 气体=%s para=%s", s(t.planet), s(t.gas), s(t.para))
    dc:text(x, y + 4, Theme.fit(info, w), Theme.C.DIM, Theme.C.BG, w)

    local by = y + 6
    local bottom = rect.y + rect.h - 2
    local function rowBtn(rel, dx, bw, label, action, data, opts)
        local ry = by + rel * 3
        if ry + 1 <= bottom then
            ctx.button({ x = x + dx, y = ry, w = bw, h = 2 }, label, action, data, opts)
        end
    end
    rowBtn(0, 0, 22, "数字键盘改目标量", "target.editGoal", { key = t.key, goal = goal }, { fg = Theme.C.CYAN })
    rowBtn(0, 24, 16, "改批量", "target.editBatch", { key = t.key, batch = tonumber(t.batch) or 0 })
    rowBtn(0, 42, 10, "10K", "target.preset", { key = t.key, goal = 10000 })
    rowBtn(0, 53, 10, "100K", "target.preset", { key = t.key, goal = 100000 })
    rowBtn(0, 64, 10, "1M", "target.preset", { key = t.key, goal = 1000000 })

    rowBtn(1, 0, 24, "切换来源(ME/GUI)", "target.toggleSource", { key = t.key, source = t.source })
    rowBtn(1, 26, 22, t.enabled and "停用目标" or "启用目标", "target.toggleEnabled", { key = t.key, enabled = t.enabled })

    rowBtn(2, 0, 11, "+10K", "target.preset", { key = t.key, goal = goal + 10000 })
    rowBtn(2, 12, 11, "-10K", "target.preset", { key = t.key, goal = math.max(0, goal - 10000) })
    rowBtn(2, 25, 11, "+100K", "target.preset", { key = t.key, goal = goal + 100000 })
    rowBtn(2, 37, 11, "-100K", "target.preset", { key = t.key, goal = math.max(0, goal - 100000) })

    rowBtn(3, 0, 26, t.source == "ME" and "停用此ME目标 (危险)" or "删除此目标 (危险)",
        "target.removeOpen", { key = t.key, label = t.label, source = t.source }, { danger = true })

    local tipY = by + 12
    if tipY < bottom then
        local tips = {
            "提示: 来源切到 GUI 时后端会以当前 ME 值为初值。",
            "快捷键: g 编辑目标量, n 新增流体, d 删除/停用。",
            "批量/参数异常请查看告警页与设备页校准区。",
        }
        for i, line in ipairs(tips) do
            if tipY + i - 1 <= bottom then
                dc:text(x, tipY + i - 1, Theme.fit(line, w), Theme.C.DIM, Theme.C.BG, w)
            end
        end
    end
end

local function renderFull(dc, ctx, L)
    local snap = ctx.snap
    local y = L.content.y + 1
    ctx.button({ x = 2, y = y, w = 17, h = 2 }, "+ 新增流体", "picker.fluidOpen", nil, { fg = Theme.C.CYAN })
    ctx.button({ x = 21, y = y, w = 17, h = 2 }, "+ 新增物品", "picker.itemOpen", nil, { fg = Theme.C.PURPLE })
    local targets = arr(snap.targets)
    dc:text(40, y, Theme.fit(string.format("共 %d 个目标（ME/GUI 双通道）", #targets), L.W - 42), Theme.C.DIM, Theme.C.BG, L.W - 42)

    local topY = y + 3
    local footerY = L.footer.y
    local lw = math.min(58, math.max(36, math.floor(L.W * 0.36)))
    Widgets.panel(dc, { x = 1, y = topY, w = lw, h = footerY - topY }, "目标列表")
    local listRect = { x = 2, y = topY + 1, w = lw - 2, h = (footerY - 2) - (topY + 1) + 1 }
    Widgets.list(dc, ctx, listRect, targets, {
        pageKey = "targets",
        rowH = 2,
        maxBottom = footerY - 2,
        emptyText = "暂无目标，点上方新增",
        drawRow = function(d, idx, t, x, ry, w)
            if type(t) ~= "table" then return end
            local sel = t.key == ctx.state.selectedTarget or (not ctx.state.selectedTarget and idx == 1)
            local rowBg = sel and Theme.C.SEL or Theme.C.BG
            d:fill(x, ry, w, 2, " ", Theme.C.TEXT, rowBg)
            local tag, stext, sfg = Theme.targetCode(t)
            d:text(x + 1, ry, (sel and ">" or " ") .. tag, sfg, rowBg, 5)
            d:text(x + 6, ry, Theme.fit(s(t.label or t.key), w - 20), Theme.C.TEXT, rowBg, math.max(1, w - 20))
            local src = (t.source == "ME" and "ME" or "GUI")
            d:text(x + w - 11, ry, src, t.source == "ME" and Theme.C.CYAN or Theme.C.PURPLE, rowBg, 5)
            d:text(x + 6, ry + 1, Theme.fit("goal=" .. Theme.shortNum(tonumber(t.goal) or 0) .. " " .. stext, w - 8),
                Theme.C.DIM, rowBg, math.max(1, w - 8))
            ctx.addHit({ x = x, y = ry, w = w, h = 2 }, "targets.select", t.key, { kind = "row", id = t.key })
        end,
    })

    local t = getSelected(snap, ctx.state)
    if t then ctx.state.selectedTarget = t.key end
    drawEditor(dc, ctx, { x = lw + 2, y = topY, w = L.W - lw - 1, h = footerY - topY }, t)
end

local function renderCompact(dc, ctx, L)
    local snap = ctx.snap
    local y = L.content.y + 1
    ctx.button({ x = 2, y = y, w = 11, h = 2 }, "+流体", "picker.fluidOpen", nil, { fg = Theme.C.CYAN })
    ctx.button({ x = 14, y = y, w = 11, h = 2 }, "+物品", "picker.itemOpen", nil, {})
    ctx.button({ x = math.max(1, L.W - 22), y = y, w = 9, h = 2 }, "< 上", "page.prev", { key = "targets" }, {})
    ctx.button({ x = math.max(1, L.W - 12), y = y, w = 10, h = 2 }, "下 >", "page.next", { key = "targets" }, {})

    local listTop = y + 3
    local bottomY = L.footer.y - 1
    if listTop > bottomY then return end
    Widgets.list(dc, ctx, { x = 1, y = listTop, w = L.W, h = bottomY - listTop + 1 },
        arr(snap.targets), {
            pageKey = "targets",
            rowH = 2,
            noPager = true,
            maxBottom = bottomY,
            emptyText = "暂无目标",
            drawRow = function(d, idx, t, x, ry, w)
                if type(t) ~= "table" then return end
                d:fill(x, ry, w, 2, " ", Theme.C.TEXT, Theme.C.BG)
                local tag, stext, sfg = Theme.targetCode(t)
                d:text(x + 1, ry, Theme.fit(tag .. " " .. s(t.label or t.key), math.max(1, w - 2)), sfg, Theme.C.BG, math.max(1, w - 2))
                d:text(x + 2, ry + 1, Theme.fit("goal=" .. Theme.shortNum(tonumber(t.goal) or 0) .. " 点按改量", w - 3),
                    Theme.C.DIM, Theme.C.BG, math.max(1, w - 3))
                ctx.addHit({ x = x, y = ry, w = w, h = 2 }, "targets.compactRow", t.key, { kind = "row", id = t.key })
            end,
        })
end

function M.render(dc, ctx)
    if ctx.L.compact then renderCompact(dc, ctx, ctx.L) else renderFull(dc, ctx, ctx.L) end
end

-- ===== 模态：流体选择器（带搜索、筛选标签、分页、目标量/批量设定） =====
function M.renderFluidPicker(dc, ctx, m)
    local R = Widgets.modalBox(dc, ctx, 98, 38, "新增流体目标 - 搜索选择", {})
    local x, w = R.x + 2, R.w - 4

    -- 搜索框（2行高）
    dc:fill(x, R.y + 1, w - 16, 2, " ", Theme.C.TEXT, Theme.C.PANEL)
    dc:text(x + 1, R.y + 1, "搜索", Theme.C.CYAN, Theme.C.PANEL, 5)
    local st = tostring(m.search or "") .. "_"
    dc:text(x + 7, R.y + 1, Theme.fit(st, w - 25), Theme.C.BRIGHT, Theme.C.PANEL, math.max(1, w - 25))
    ctx.button({ x = R.x + R.w - 16, y = R.y + 1, w = 14, h = 2 }, "清空搜索", "fluid.clearSearch", nil, {})

    local listY = R.y + 3
    if R.h >= 24 then
        local chips = { { "", "全部" }, { "氦", "氦" }, { "油", "油" }, { "酸", "酸" }, { "molten", "熔融" } }
        local cx = x
        for _, c in ipairs(chips) do
            if cx + 9 < R.x + R.w - 2 then
                ctx.button({ x = cx, y = R.y + 3, w = 9, h = 2 }, c[2], "fluid.searchSet", c[1],
                    { selected = (tostring(m.search or "") == c[1]) })
                cx = cx + 10
            end
        end
        listY = R.y + 5
    end

    local editY = R.y + R.h - 6
    local actY = R.y + R.h - 3
    local infoY = editY - 2
    local listBottom = (R.h >= 22 and infoY - 1 or editY - 1)

    local list = M.filteredFluids(m.search)
    Widgets.list(dc, ctx, { x = x, y = listY, w = w, h = math.max(1, listBottom - listY + 1) }, list, {
        pageKey = "fluidPicker",
        rowH = 2,
        maxBottom = listBottom,
        emptyText = "无匹配流体，试试清空搜索",
        drawRow = function(d, idx, f, rx, ry, rw)
            if type(f) ~= "table" then return end
            local sel = (m.selectedKey == f.key)
            local bg = sel and Theme.C.SEL or Theme.C.BG
            d:fill(rx, ry, rw, 2, " ", Theme.C.TEXT, bg)
            d:text(rx + 1, ry, (sel and ">" or " ") .. Theme.fit(f.label, 10), Theme.C.BRIGHT, bg, 11)
            d:text(rx + 13, ry, Theme.fit(f.key, 26), Theme.C.CYAN, bg, math.min(26, math.max(4, rw - 32)))
            local pg = string.format("星球%s/气%s", s(f.planet), s(f.gas))
            if rw >= 50 then d:text(rx + 40, ry, pg, Theme.C.DIM, bg, rw - 41) end
            d:text(rx + 1, ry + 1, sel and "已选中（可点下方确认添加）" or "点按选择此流体",
                sel and Theme.C.GREEN or Theme.C.DIM, bg, math.max(1, rw - 3))
            ctx.addHit({ x = rx, y = ry, w = rw, h = 2 }, "fluid.select", { key = f.key, label = f.label }, { kind = "row" })
        end,
    })

    local selDef = nil
    for _, f in ipairs(M.FLUIDS) do
        if f.key == m.selectedKey then selDef = f break end
    end
    if selDef and R.h >= 22 then
        dc:text(x, infoY, Theme.fit(string.format("已选: %s (%s) 星球%s 气体%s",
            s(selDef.label), s(selDef.key), s(selDef.planet), s(selDef.gas)), w - 2),
            Theme.C.GREEN, Theme.C.BG, math.max(1, w - 2))
    end

    ctx.button({ x = x, y = editY, w = math.min(32, math.floor(w * 0.45)), h = 2 },
        "目标量: " .. tostring(m.goal or "10000"), "fluid.editGoal", nil, { fg = Theme.C.CYAN })
    local gx = x + math.min(32, math.floor(w * 0.45)) + 2
    ctx.button({ x = gx, y = editY, w = math.max(8, R.x + R.w - 2 - gx), h = 2 },
        "批量: " .. tostring(m.batch or "64"), "fluid.editBatch", nil)

    local half = math.max(6, math.floor((w - 4) / 2))
    ctx.button({ x = x, y = actY, w = half, h = 2 }, "取消 (Esc)", "modal.close", nil, {})
    ctx.button({ x = x + half + 2, y = actY, w = w - half - 2, h = 2 }, "确认添加 (Enter)", "fluid.add", nil,
        { fg = Theme.C.GREEN, disabled = not m.selectedKey })
end

-- ===== 模态：新增物品目标（ID/显示名键盘输入 + 目标量/批量数字键盘 + 预设） =====
local ITEM_PRESETS = {
    { name = "minecraft:iron_ingot", label = "铁锭" },
    { name = "minecraft:gold_ingot", label = "金锭" },
}

function M.renderItemAdd(dc, ctx, m)
    local R = Widgets.modalBox(dc, ctx, 92, 34, "新增物品目标 (键盘输入 ID / 触屏选预设)", {})
    local x, w = R.x + 2, R.w - 4

    dc:text(x, R.y + 1, "物品 ID (itemName):", Theme.C.CYAN, Theme.C.BG, w)
    dc:fill(x, R.y + 2, w, 1, " ", Theme.C.TEXT, m.focus == "itemName" and Theme.C.SEL or Theme.C.PANEL)
    dc:text(x + 1, R.y + 2, Theme.fit(s(m.itemName) .. (m.focus == "itemName" and "_" or ""), w - 2),
        Theme.C.TEXT, m.focus == "itemName" and Theme.C.SEL or Theme.C.PANEL, w - 2)
    ctx.button({ x = x, y = R.y + 3, w = math.min(20, math.floor(w / 3)), h = 2 }, "输入物品ID", "item.focus", "itemName",
        { selected = m.focus == "itemName" })

    dc:text(x, R.y + 5, "显示名称 (可留空默认取 ID):", Theme.C.CYAN, Theme.C.BG, w)
    dc:fill(x, R.y + 6, w, 1, " ", Theme.C.TEXT, m.focus == "label" and Theme.C.SEL or Theme.C.PANEL)
    dc:text(x + 1, R.y + 6, Theme.fit(s(m.label) .. (m.focus == "label" and "_" or ""), w - 2),
        Theme.C.TEXT, m.focus == "label" and Theme.C.SEL or Theme.C.PANEL, w - 2)
    ctx.button({ x = x, y = R.y + 7, w = math.min(20, math.floor(w / 3)), h = 2 }, "输入显示名", "item.focus", "label",
        { selected = m.focus == "label" })

    local bottom = R.y + R.h - 3
    local editY = R.y + R.h - 10
    local presetsY = editY - 3
    if presetsY + 1 > bottom then presetsY = editY - 3 end

    -- 常用物品预设（便于无键盘触屏演示；排除占位项）
    local px = x + 22
    for i = 1, 2 do
        local p = ITEM_PRESETS[i]
        local pw = math.min(24, math.floor((R.x + R.w - 3 - px - 2) / (3 - i)))
        if px + pw <= R.x + R.w - 2 then
            ctx.button({ x = px, y = R.y + 3, w = pw, h = 2 }, "预设:" .. p.label, "item.preset", p, {})
        end
        px = px + pw + 2
    end

    if editY >= R.y + 9 then
        ctx.button({ x = x, y = editY, w = math.min(32, math.floor(w * 0.45)), h = 2 },
            "目标量: " .. tostring(m.goal or "10000"), "item.editGoal", nil, { fg = Theme.C.CYAN })
        local gx = x + math.min(32, math.floor(w * 0.45)) + 2
        ctx.button({ x = gx, y = editY, w = math.max(8, R.x + R.w - 2 - gx), h = 2 },
            "批量: " .. tostring(m.batch or "1"), "item.editBatch", nil)
        local hintY = editY - 2
        if hintY > presetsY then
            dc:text(x, hintY, Theme.fit("聚焦字段后直接用键盘打字；Enter 提交，Esc 取消", w), Theme.C.DIM, Theme.C.BG, w)
        end
    end

    local half = math.max(6, math.floor((w - 4) / 2))
    ctx.button({ x = x, y = bottom, w = half, h = 2 }, "取消 (Esc)", "modal.close", nil, {})
    ctx.button({ x = x + half + 2, y = bottom, w = w - half - 2, h = 2 }, "确认添加 (Enter)", "item.add", nil, { fg = Theme.C.GREEN })
end

return M
