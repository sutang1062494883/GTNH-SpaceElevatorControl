local unpack = table.unpack or unpack
-- pages/alerts.lua
-- 告警中心：严重度三重编码列表、单条确认、全部确认、未确认过滤与分页。

local Theme = require("theme")
local Widgets = require("widgets")

local M = {}

local function arr(t) return type(t) == "table" and t or {} end
local function tbl(t) return type(t) == "table" and t or nil end
local function s(v) return v ~= nil and tostring(v) or "" end

local function renderList(dc, ctx, rect, rows, bottomLimit)
    Widgets.list(dc, ctx, rect, rows, {
        pageKey = "alerts",
        rowH = 2,
        noPager = true,
        maxBottom = bottomLimit,
        emptyText = "当前没有符合条件的告警（一切正常）",
        drawRow = function(d, idx, a, x, ry, w)
            if type(a) ~= "table" then return end
            local tag, stext, fg, sbg = Theme.sevCode(a.sev)
            local bg = (a.acked == true) and Theme.C.BG or sbg
            local rowFg = (a.acked == true) and Theme.C.DIM or fg
            d:fill(x, ry, w, 2, " ", rowFg, bg)
            d:text(x + 1, ry, tag .. stext, rowFg, bg, 11)
            d:text(x + 12, ry, Theme.fit("[" .. s(a.code or "-") .. "] " .. s(a.msg), math.max(1, w - 26)),
                a.acked and Theme.C.DIM or Theme.C.TEXT, bg, math.max(1, w - 26))
            local meta = string.format("uptime=%s  次数=x%d  %s", Theme.fmtTime(a.time),
                tonumber(a.count) or 1, a.acked and "已确认" or "未确认")
            d:text(x + 1, ry + 1, Theme.fit(meta, math.max(1, w - 14)), Theme.C.DIM, bg, math.max(1, w - 14))

            ctx.addHit({ x = x, y = ry, w = w - 11, h = 2 },
                a.acked and "alerts.noop" or "alerts.ack", a.id, { kind = "row", id = a.id })
            if not a.acked then
                ctx.button({ x = x + w - 10, y = ry, w = 10, h = 2 }, "确认", "alerts.ack", a.id,
                    { bg = Theme.C.BTN, fg = Theme.C.BRIGHT })
            else
                dc:text(x + w - 10, ry, "[ok]", Theme.C.GREEN, bg, 9)
            end
        end,
    })
end

local function counts(list)
    local c = { info = 0, warn = 0, error = 0, critical = 0, unacked = 0 }
    for _, a in ipairs(list) do
        if type(a) == "table" then
            local sev = a.sev
            if c[sev] then c[sev] = c[sev] + 1 end
            if not a.acked then c.unacked = c.unacked + 1 end
        end
    end
    return c
end

function M.render(dc, ctx)
    local L = ctx.L
    local alerts = tbl(ctx.snap.alerts) or {}
    local list = arr(alerts.list)
    local c = counts(list)

    local y = L.content.y + 1
    local compact = L.compact
    local bw1 = compact and 11 or 15
    local bw2 = compact and 11 or 15
    ctx.button({ x = 2, y = y, w = bw1, h = 2 }, compact and "全部确认" or "确认全部告警",
        "alerts.ackAll", nil, { fg = Theme.C.GREEN })
    ctx.button({ x = 2 + bw1 + 1, y = y, w = bw2, h = 2 },
        compact and (ctx.state.alertsUnackedOnly and "看全部" or "仅未确认")
            or (ctx.state.alertsUnackedOnly and "显示全部" or "仅看未确认"),
        "alerts.filter", nil, { selected = ctx.state.alertsUnackedOnly == true })
    ctx.button({ x = math.max(1, L.W - 22), y = y, w = 9, h = 2 }, "< 上", "page.prev", { key = "alerts" }, {})
    ctx.button({ x = math.max(1, L.W - 12), y = y, w = 10, h = 2 }, "下 >", "page.next", { key = "alerts" }, {})

    local lineY = L.content.y
    dc:text(2, lineY, Theme.fit(string.format("告警: 严重%d 错误%d 警告%d 提示%d  未确认%d",
        c.critical, c.error, c.warn, c.info, c.unacked), L.W - 4),
        c.critical > 0 and Theme.C.RED or Theme.C.CYAN, Theme.C.BG, L.W - 4)

    local filtered = {}
    for _, a in ipairs(list) do
        if not ctx.state.alertsUnackedOnly or (type(a) == "table" and not a.acked) then
            filtered[#filtered + 1] = a
        end
    end

    local topY = y + 3
    local bottomY = L.footer.y - 1
    renderList(dc, ctx, { x = 1, y = topY, w = L.W, h = math.max(1, bottomY - topY + 1) }, filtered, bottomY)
end

return M
