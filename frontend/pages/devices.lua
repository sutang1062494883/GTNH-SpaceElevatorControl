local unpack = table.unpack or unpack
-- pages/devices.lua
-- 设备页：设备健康列表（颜色+符号+文字三重编码）、lastError/params 查看、
-- param.map 参数语义校准与 config.set 可调参数入口（数字键盘输入）。

local Theme = require("theme")
local Widgets = require("widgets")

local M = {}

local SEMANTICS = { "planet", "gas", "batch", "program", "oc" }

M.CONFIG_NAMES = {
    { name = "CHECK_INTERVAL", def = 10 },
    { name = "SWITCH_MARGIN", def = 0.8 },
    { name = "STOP_TIMEOUT", def = 30 },
    { name = "PUMP_BATCH", def = 64 },
    { name = "PLASMA_LEVEL", def = 5 },
    { name = "SAMPLE_INTERVAL", def = 120 },
}

local function arr(t) return type(t) == "table" and t or {} end
local function tbl(t) return type(t) == "table" and t or nil end
local function s(v) return v ~= nil and tostring(v) or "" end

local function shortAddr(a)
    a = s(a)
    if #a > 13 then return string.sub(a, 1, 8) .. ".." .. string.sub(a, -4) end
    return a
end

local function collectParamKeys(pk)
    local cands, maps = {}, {}
    local seen = {}
    if type(pk) ~= "table" then return cands, maps end
    local function addCand(k)
        if type(k) == "string" and k ~= "" and not seen[k] then
            seen[k] = true
            cands[#cands + 1] = k
        end
    end
    if type(pk.keys) == "table" then for _, k in ipairs(pk.keys) do addCand(k) end end
    for _, v in ipairs(pk) do addCand(v) end
    for k, v in pairs(pk) do
        if type(k) == "string" and k ~= "keys" then
            if type(v) == "string" then
                maps[#maps + 1] = { semantic = k, key = v }
                addCand(v)
            elseif type(v) == "table" and type(v.key) == "string" then
                maps[#maps + 1] = { semantic = k, key = v.key }
                addCand(v.key)
            end
        end
    end
    table.sort(cands)
    table.sort(maps, function(a, b) return a.semantic < b.semantic end)
    return cands, maps
end

local function drawCalib(dc, ctx, rect, compact)
    local st = ctx.state
    local kind = st.calibKind == "miner" and "miner" or "pump"
    local sem = st.calibSemantic or "planet"
    local nextSem = SEMANTICS[1]
    for i, v in ipairs(SEMANTICS) do
        if v == sem then nextSem = SEMANTICS[i % #SEMANTICS + 1] break end
    end

    local x, w = rect.x, rect.w
    local y = rect.y
    local bottom = rect.y + rect.h - 1
    dc:text(x, y, compact and "参数映射校准" or "── 参数语义校准 (param.map) ──", Theme.C.CYAN, Theme.C.BG, w)
    y = y + 1
    if y + 1 <= bottom then
        if compact or w < 46 then
            ctx.button({ x = x, y = y, w = 9, h = 2 }, "泵", "devices.calibKind", "pump", { selected = kind == "pump" })
            ctx.button({ x = x + 10, y = y, w = 11, h = 2 }, "矿机", "devices.calibKind", "miner", { selected = kind == "miner" })
            if x + 22 <= x + w - 6 then
                ctx.button({ x = x + 22, y = y, w = math.min(20, w - 23), h = 2 }, "语义:" .. sem, "devices.cycleSem", nextSem)
            end
        else
            ctx.button({ x = x, y = y, w = 11, h = 2 }, "泵 pump", "devices.calibKind", "pump", { selected = kind == "pump" })
            ctx.button({ x = x + 12, y = y, w = 13, h = 2 }, "矿机 miner", "devices.calibKind", "miner", { selected = kind == "miner" })
            ctx.button({ x = x + 26, y = y, w = math.min(24, w - 27), h = 2 }, "语义: " .. sem, "devices.cycleSem", nextSem)
        end
        y = y + 3
    end

    local pk = tbl(tbl(ctx.snap.paramKeys) and ctx.snap.paramKeys[kind])
    local cands, maps = collectParamKeys(pk)
    if y + 1 <= bottom then
        local bx = x
        local shown = 0
        for i = 1, math.min(#cands, 3) do
            local key = cands[i]
            local bw = compact and math.max(8, math.floor((w - 4) / 3)) or math.min(22, math.max(12, math.floor((w - 6) / 3)))
            if bx + bw <= x + w then
                ctx.button({ x = bx, y = y, w = bw, h = 2 }, "设为 " .. Theme.fit(key, bw - 5),
                    "devices.paramMap", { kind = kind, semantic = sem, key = key }, { fg = Theme.C.YELLOW })
                bx = bx + bw + 2
                shown = shown + 1
            end
        end
        if shown == 0 then
            dc:text(x, y, "未发现候选键（设备上线后自动发现）", Theme.C.DIM, Theme.C.BG, w)
        end
        y = y + 3
    end
    if not compact and y <= bottom then
        local parts = {}
        for i = 1, math.min(4, #maps) do
            parts[#parts + 1] = s(maps[i].semantic) .. "->" .. s(maps[i].key)
        end
        dc:text(x, y, Theme.fit("已映射: " .. (#parts > 0 and table.concat(parts, " ") or "无"), w),
            Theme.C.DIM, Theme.C.BG, w)
        y = y + 2
    end
    return y
end

local function drawConfigSet(dc, ctx, rect, startY, compact)
    local bottom = rect.y + rect.h - 1
    dc:text(rect.x, startY, compact and "可调参数" or "── 可调参数 (config.set，点击用键盘输入) ──",
        Theme.C.CYAN, Theme.C.BG, rect.w)
    local cols = (not compact and rect.w >= 56) and 2 or 1
    local cw = math.floor((rect.w - (cols - 1) * 2) / cols)
    local col, rowIdx = 0, 0
    for i, item in ipairs(M.CONFIG_NAMES) do
        local localVal = ctx.state.configLocal[item.name]
        local val = localVal ~= nil and localVal or item.def
        local by = startY + 1 + rowIdx * 3
        if by + 1 <= bottom then
            local label = item.name .. "=" .. tostring(val)
            ctx.button({ x = rect.x + col * (cw + 2), y = by, w = cw, h = 2 }, Theme.fit(label, cw - 2),
                "devices.configOpen", { name = item.name, value = val }, {})
        end
        col = col + 1
        if col >= cols then col = 0 rowIdx = rowIdx + 1 end
    end
end

local function renderFull(dc, ctx, L)
    local snap = ctx.snap
    local st = ctx.state
    local y = L.content.y + 1
    ctx.button({ x = 2, y = y, w = 15, h = 2 }, "重扫设备", "devices.rescan", nil, { fg = Theme.C.CYAN })
    local sum = tbl(tbl(snap.devices) and snap.devices.summary) or {}
    dc:text(19, y, Theme.fit(string.format("汇总: 泵%d 矿机%d 转运%d 维护%d 屏%d",
        tonumber(sum.pumps) or 0, tonumber(sum.miners) or 0, tonumber(sum.transposers) or 0,
        tonumber(sum.maintainers) or 0, tonumber(sum.screens) or 0), L.W - 21),
        Theme.C.DIM, Theme.C.BG, L.W - 21)

    local topY = y + 3
    local footerY = L.footer.y
    local boxH = footerY - topY
    local lw = math.min(88, math.max(42, math.floor(L.W * 0.54)))
    Widgets.panel(dc, { x = 1, y = topY, w = lw, h = boxH }, "设备健康列表 (点选查看参数)")

    local list = arr(tbl(snap.devices) and snap.devices.list)
    Widgets.list(dc, ctx, { x = 2, y = topY + 1, w = lw - 2, h = (footerY - 2) - (topY + 1) + 1 }, list, {
        pageKey = "devices",
        rowH = 2,
        maxBottom = footerY - 2,
        emptyText = "未扫描到设备（可点重扫设备）",
        drawRow = function(d, idx, dev, x, ry, w)
            if type(dev) ~= "table" then return end
            local did = dev.id or dev.address
            local sel = (st.selectedDevice == did)
            local bg = sel and Theme.C.SEL or Theme.C.BG
            d:fill(x, ry, w, 2, " ", Theme.C.TEXT, bg)
            local tag, stext, sfg = Theme.stateCode(dev.state)
            d:text(x + 1, ry, tag .. stext, sfg, bg, 10)
            d:text(x + 11, ry, s(dev.kind), Theme.C.PURPLE, bg, 11)
            d:text(x + 22, ry, Theme.fit(s(dev.label), w - 38), Theme.C.TEXT, bg, math.max(1, w - 38))
            d:text(x + 1, ry + 1, Theme.fit("addr=" .. shortAddr(dev.address), math.min(28, w - 2)), Theme.C.DIM, bg, 28)
            if tbl(dev.lastError) then
                local errTxt = s(dev.lastError.code) .. " x" .. s(dev.lastError.count or 1)
                d:text(x + 31, ry + 1, Theme.fit(errTxt, math.max(1, w - 33)), Theme.C.RED, bg, math.max(1, w - 33))
            end
            ctx.addHit({ x = x, y = ry, w = w, h = 2 }, "devices.select", did, { kind = "row", id = did })
        end,
    })

    local rx = lw + 2
    local rw = L.W - lw - 1
    Widgets.panel(dc, { x = rx, y = topY, w = rw, h = boxH }, "设备详情 / 参数校准")
    local px, pw = rx + 2, rw - 4
    local py = topY + 1

    -- 找选中设备详情
    local selDev = nil
    for _, d in ipairs(list) do
        if type(d) == "table" and (d.id or d.address) == st.selectedDevice then selDev = d break end
    end
    if not selDev and type(list[1]) == "table" then selDev = list[1] end
    if selDev then
        local tag, stext, sfg = Theme.stateCode(selDev.state)
        dc:text(px, py, Theme.fit(s(selDev.label) .. " (" .. s(selDev.kind) .. ")", pw), Theme.C.BRIGHT, Theme.C.BG, pw)
        dc:text(px, py + 1, tag .. stext, sfg, Theme.C.BG, 10)
        dc:text(px + 11, py + 1, Theme.fit(shortAddr(selDev.address), math.max(1, pw - 12)), Theme.C.DIM, Theme.C.BG, math.max(1, pw - 12))
        local pk = tbl(selDev.params)
        if pk then
            local keys = {}
            for k in pairs(pk) do keys[#keys + 1] = tostring(k) end
            table.sort(keys)
            local line = {}
            for i = 1, math.min(4, #keys) do
                local pv = pk[keys[i]]
                if pv == nil and tonumber(keys[i]) then pv = pk[tonumber(keys[i])] end
                line[#line + 1] = keys[i] .. "=" .. s(pv)
            end
            if #line > 0 then dc:text(px, py + 2, Theme.fit(table.concat(line, " "), pw), Theme.C.DIM, Theme.C.BG, pw) end
        end
    else
        dc:text(px, py, "未选择设备", Theme.C.DIM, Theme.C.BG, pw)
    end

    local sepY = py + 4
    local afterCalib = drawCalib(dc, ctx, { x = px, y = sepY, w = pw, h = math.max(1, (footerY - 2) - sepY + 1) }, false)
    drawConfigSet(dc, ctx, { x = px, y = sepY, w = pw, h = math.max(1, (footerY - 2) - sepY + 1) }, afterCalib + 1, false)
end

local function renderCompact(dc, ctx, L)
    local snap = ctx.snap
    local st = ctx.state
    local mode = st.devicesCompactMode or "list"
    local y = L.content.y + 1
    ctx.button({ x = 2, y = y, w = 10, h = 2 }, "重扫", "devices.rescan", nil, { fg = Theme.C.CYAN })
    ctx.button({ x = 13, y = y, w = 14, h = 2 }, mode == "list" and "看校准" or "看设备",
        "devices.compactMode", mode == "list" and "calib" or "list", {})
    ctx.button({ x = math.max(1, L.W - 12), y = y, w = 10, h = 2 }, "下页>", "page.next", { key = "devices" }, {})

    local topY = y + 3
    local bottomY = L.footer.y - 1
    local rect = { x = 2, y = topY, w = math.max(1, L.W - 4), h = math.max(1, bottomY - topY + 1) }
    if mode == "calib" then
        local after = drawCalib(dc, ctx, rect, true)
        if after + 3 <= bottomY then
            drawConfigSet(dc, ctx, rect, after, true)
        end
        return
    end

    Widgets.list(dc, ctx, rect, arr(tbl(snap.devices) and snap.devices.list), {
        pageKey = "devices",
        rowH = 2,
        noPager = true,
        maxBottom = bottomY,
        emptyText = "无设备",
        drawRow = function(d, idx, dev, x, ry, w)
            if type(dev) ~= "table" then return end
            local tag, stext, sfg = Theme.stateCode(dev.state)
            d:fill(x, ry, w, 2, " ", Theme.C.TEXT, Theme.C.BG)
            d:text(x, ry, tag .. stext, sfg, Theme.C.BG, 10)
            d:text(x + 10, ry, Theme.fit(s(dev.label or dev.kind), math.max(1, w - 11)), Theme.C.TEXT, Theme.C.BG, math.max(1, w - 11))
            ctx.addHit({ x = x, y = ry, w = w, h = 2 }, "devices.select", dev.id or dev.address, { kind = "row" })
        end,
    })
end

function M.render(dc, ctx)
    if ctx.L.compact then renderCompact(dc, ctx, ctx.L) else renderFull(dc, ctx, ctx.L) end
end

return M
