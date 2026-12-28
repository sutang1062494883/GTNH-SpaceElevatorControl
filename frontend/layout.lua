local unpack = table.unpack or unpack
-- layout.lua
-- 160x50 基准布局 + 小屏紧凑降级。
-- 分区：标题栏(2行) + tab栏(1行,含紧急停机大按钮) + 告警横幅(1行) + 内容区 + 底部日志/状态(3行)。
-- 所有触屏交互热区高度 >= 2 行（tab 视觉在 1 行栏内，热区向上扩展 1 行避开告警横幅）。

local Layout = {}

Layout.TABS = {
    { id = "overview", name = "总览" },
    { id = "targets", name = "目标" },
    { id = "charts", name = "图表" },
    { id = "devices", name = "设备" },
    { id = "alerts", name = "告警" },
}

function Layout.isCompact(w, h)
    return (tonumber(w) or 0) < 160 or (tonumber(h) or 0) < 50
end

-- 计算页面分区（所有区域均落在 1..W, 1..H 内）
function Layout.compute(w, h)
    w = math.max(1, math.floor(tonumber(w) or 160))
    h = math.max(1, math.floor(tonumber(h) or 50))
    local compact = Layout.isCompact(w, h)
    local footerH = math.min(3, math.max(1, h - 6))
    local L = {
        W = w,
        H = h,
        compact = compact,
        full = not compact,
    }
    L.title = { x = 1, y = 1, w = w, h = math.min(2, h) }
    L.tabBar = { x = 1, y = math.min(3, h), w = w, h = 1 }
    L.banner = { x = 1, y = math.min(4, h), w = w, h = 1 }
    L.footer = { x = 1, y = math.max(1, h - footerH + 1), w = w, h = footerH }
    local cy = 5
    local ch = L.footer.y - cy
    if ch < 1 then
        -- 极小高度兜底：允许与 footer 交叠但绝不越界
        cy = math.max(1, math.min(cy, h))
        ch = math.max(1, L.footer.y - cy)
    end
    L.content = { x = 1, y = cy, w = w, h = ch }
    L.tabs = Layout.tabs(w, compact)
    L.estop = Layout.estop(w, compact)
    return L
end

-- tab 栏按钮：视觉 rect 在 tabBar 行（h=1），hit 热区 h>=2
function Layout.tabs(w, compact)
    w = math.max(1, math.floor(w or 160))
    local est = Layout.estop(w, compact)
    local avail = math.max(5, est.x - 2)
    local tabW = math.max(4, math.floor((avail - 4) / 5))
    local out = {}
    local x = 1
    for i, t in ipairs(Layout.TABS) do
        local rectW = math.min(tabW, math.max(1, est.x - x - 1))
        if rectW < 1 then break end
        out[i] = {
            id = t.id,
            name = t.name,
            x = x,
            y = 3,
            w = rectW,
            h = 1,
            hit = { x = x, y = 2, w = rectW, h = 2 },
        }
        x = x + rectW + 1
        if x >= est.x - 2 then break end
    end
    return out
end

-- 紧急停机独立大按钮（tab 栏右侧常驻）
function Layout.estop(w, compact)
    w = math.max(1, math.floor(w or 160))
    local ew = compact and math.min(12, math.max(6, math.floor(w * 0.22))) or 22
    if w < 40 then ew = math.min(ew, math.max(4, math.floor(w / 3))) end
    local x = math.max(1, w - ew + 1)
    return {
        x = x, y = 3, w = math.min(ew, w), h = 1,
        hit = { x = x, y = 2, w = math.min(ew, w), h = 2 },
    }
end

-- 居中模态框矩形（保证完全落在屏幕内）
function Layout.modalRect(L, wantW, wantH)
    local w = math.min(L.W - (L.W >= 20 and 2 or 0), wantW)
    local h = math.min(L.H - (L.H >= 20 and 2 or 0), wantH)
    w = math.max(1, w)
    h = math.max(1, h)
    local x = math.max(1, math.floor((L.W - w) / 2) + 1)
    local y = math.max(1, math.floor((L.H - h) / 2) + 1)
    return { x = x, y = y, w = w, h = h }
end

-- 自检：区域是否都在屏幕内（测试与调试用）
function Layout.validate(L)
    if not L or not L.W or not L.H then return false, "nil layout" end
    for _, name in ipairs({ "title", "tabBar", "banner", "footer", "content" }) do
        local r = L[name]
        if not r or r.w < 1 or r.h < 1 or r.x < 1 or r.y < 1
            or r.x + r.w - 1 > L.W or r.y + r.h - 1 > L.H then
            return false, name .. " out of bounds"
        end
    end
    if L.title.h ~= 2 and L.H >= 8 then return false, "title height != 2" end
    if L.tabBar.h ~= 1 or L.banner.h ~= 1 then return false, "bar height != 1" end
    if L.H >= 8 and L.footer.h ~= 3 then return false, "footer height != 3" end
    if L.content.y ~= L.banner.y + 1 then return false, "content does not follow banner" end
    if L.content.y + L.content.h - 1 ~= L.footer.y - 1 then return false, "content does not meet footer" end
    return true, nil
end

return Layout
