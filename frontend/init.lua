local unpack = table.unpack or unpack
-- frontend/init.lua
-- 门面：Frontend.new(gpu, backend, env) -> f
-- f.init() / f.render(snapshot) / f.touch(x, y) / f.key(char, code) / f.shutdown()
-- 前端自包含：除 gpu 外不直接调用任何 component；不 require backend/config；
-- 一切展示数据来自 snapshot，一切业务动作经 backend.command(cmd, args)。

local Render = require("render")
local Layout = require("layout")
local Theme = require("theme")
local Widgets = require("widgets")
local Input = require("input")

local function loadPage(name)
    local ok, m = pcall(require, "pages." .. name)
    if ok and type(m) == "table" then return m end
    return require(name)
end

local PAGES = {
    overview = loadPage("overview"),
    targets = loadPage("targets"),
    charts = loadPage("charts"),
    devices = loadPage("devices"),
    alerts = loadPage("alerts"),
}

local Frontend = {}

local function arr(t) return type(t) == "table" and t or {} end
local function tbl(t) return type(t) == "table" and t or nil end
local function s(v) return v ~= nil and tostring(v) or "" end

-- 标题/Tab/告警横幅/底部日志与状态栏
local function renderChrome(dc, ctx, L)
    local snap = ctx.snap
    local st = ctx.state

    -- 标题栏 2 行
    dc:fill(1, 1, L.W, 2, " ", Theme.C.TEXT, Theme.C.PANEL)
    local ver = (type(snap.version) == "string" and snap.version ~= "") and (" v" .. snap.version) or " v2.0"
    dc:text(2, 1, Theme.fit("GTNH 太空电梯总控" .. ver, math.max(1, L.W - 40)), Theme.C.BRIGHT, Theme.C.PANEL, math.max(1, L.W - 40))
    local rtag, rtext, rfg = Theme.runCode(snap.running == true)
    local badge = string.format("%s %s  t=%s", rtag, rtext, Theme.fmtTime(snap.time))
    local bw = Theme.wlen(badge)
    dc:text(math.max(2, L.W - bw), 1, badge, rfg, Theme.C.PANEL, bw)

    local sides = tbl(snap.sides) or {}
    local fa = tbl(sides.fluid) and tbl(sides.fluid.active)
    local ia = tbl(sides.item) and tbl(sides.item.active)
    local sum = tbl(tbl(snap.devices) and snap.devices.summary) or {}
    local sub = string.format("液:%s  物:%s  泵%d 矿%d 转运%d 维护%d",
        fa and s(fa.label or fa.key) or "无", ia and s(ia.label or ia.key) or "无",
        tonumber(sum.pumps) or 0, tonumber(sum.miners) or 0,
        tonumber(sum.transposers) or 0, tonumber(sum.maintainers) or 0)
    dc:text(2, 2, Theme.fit(sub, L.W - 4), Theme.C.TEXT, Theme.C.PANEL, L.W - 4)

    -- Tab 栏（视觉 1 行，触屏热区 h>=2 落在第 2-3 行）+ 独立紧急停机大按钮
    dc:fill(1, L.tabBar.y, L.W, 1, " ", Theme.C.TEXT, Theme.C.BG)
    for _, tb in ipairs(L.tabs) do
        local label = tb.name
        if not L.compact then
            if tb.id == "alerts" then
                local al = tbl(snap.alerts)
                local unack = 0
                for _, a in ipairs(arr(al and al.list)) do
                    if type(a) == "table" and not a.acked then unack = unack + 1 end
                end
                if unack > 0 then label = tb.name .. "(" .. tostring(unack) .. ")" end
            end
        end
        Widgets.button(dc, { x = tb.x, y = tb.y, w = tb.w, h = 1 }, label, {
            selected = (st.tab == tb.id),
            bg = Theme.C.PANEL,
            fg = Theme.C.TEXT,
        })
        ctx.addHit(tb.hit, "tab.switch", tb.id, { kind = "tab", label = label, id = tb.id })
    end
    local est = L.estop
    local elabel = L.compact and "[!]急停" or "[!]紧急停机"
    Widgets.button(dc, { x = est.x, y = est.y, w = est.w, h = 1 }, elabel, { danger = true })
    ctx.addHit(est.hit, "estop.open", nil, { kind = "estop", label = "紧急停机", id = "estop" })

    -- 告警横幅 1 行（右侧确认按钮触屏热区 h=2 覆盖第 4-5 行，内容页第 5 行不放交互控件）
    local banner = tbl(tbl(snap.alerts) and snap.alerts.banner)
    if banner then
        local tag, stext, fg, bg = Theme.sevCode(banner.sev)
        dc:fill(1, L.banner.y, L.W, 1, " ", fg, bg)
        local txt = string.format("%s%s [%s] %s%s", tag, stext, s(banner.code or "-"), s(banner.msg),
            (tonumber(banner.count) or 1) > 1 and (" x" .. s(banner.count)) or "")
        dc:text(2, L.banner.y, Theme.fit(txt, math.max(1, L.W - 16)), fg, bg, math.max(1, L.W - 16))
        if banner.id ~= nil then
            Widgets.button(dc, { x = L.W - 12, y = L.banner.y, w = 11, h = 1 }, "确认告警", { fg = Theme.C.WHITE, bg = Theme.C.DANGER })
            ctx.addHit({ x = L.W - 12, y = L.banner.y, w = 11, h = 2 }, "banner.ack", banner.id,
                { kind = "button", label = "确认告警" })
        end
    else
        dc:fill(1, L.banner.y, L.W, 1, " ", Theme.C.GREEN, Theme.C.BG)
        local tip = L.compact and "[+] 正常 · 1-5切页 E急停"
            or "[+] 无未确认横幅告警  ·  快捷键: 1-5切页  E紧急停机  S启动/停止  R重扫  A确认全部告警  Esc返回"
        dc:text(2, L.banner.y, Theme.fit(tip, math.max(1, L.W - 4)), Theme.C.GREEN, Theme.C.BG, math.max(1, L.W - 4))
    end

    -- 底部 3 行：状态统计行 + 最近 2 条日志
    local fy = L.footer.y
    dc:fill(1, fy, L.W, L.footer.h, " ", Theme.C.DIM, Theme.C.PANEL)
    local stats = tbl(snap.stats) or {}
    local estat = ctx.engineStats or {}
    -- 注意：footer 只画稳定信息，不画上一帧 dirtyRects 等自引用易变量，保证同输入帧输出严格幂等。
    local info = string.format("分辨率%dx%d%s%s  tick=%s/%s 错误:%s/%s 缓冲=%s",
        L.W, L.H, L.compact and "(紧凑)" or "(标准)", st.headless and "[无头]" or "",
        s(stats.uptime or "-"), s(stats.lastTick or "-"), s(stats.tickErrors or 0),
        s(tonumber(stats.renderErrors) or 0), s(estat.buf or "-"))
    dc:text(2, fy, Theme.fit(info, math.max(1, L.W - 4)), Theme.C.TEXT, Theme.C.PANEL, math.max(1, L.W - 4))

    local logs = arr(snap.logs)
    local n = #logs
    for row = 1, 2 do
        local item = logs[n - row + 1]
        local y = fy + row
        if y < fy + L.footer.h then
            local txt = item ~= nil and tostring(item) or ""
            local fg = Theme.C.DIM
            if string.find(txt, "错误", 1, true) or string.find(txt, "error", 1, true) then fg = Theme.C.RED
            elseif string.find(txt, "警告", 1, true) or string.find(txt, "warn", 1, true) then fg = Theme.C.YELLOW end
            dc:text(2, y, Theme.fit("日志> " .. txt, math.max(1, L.W - 4)), fg, Theme.C.PANEL, math.max(1, L.W - 4))
        end
    end
end

local function renderModal(dc, ctx, m)
    local t = m.type
    if t == "confirm" then
        local R = Widgets.modalBox(dc, ctx, 68, 14, m.title or "确认", { danger = m.danger })
        Widgets.confirmBody(dc, ctx, R, m.lines)
    elseif t == "numpad" then
        local R = Widgets.modalBox(dc, ctx, 50, 24, m.title or "数字输入", {})
        Widgets.numpadBody(dc, ctx, R, m)
    elseif t == "fluid_picker" then
        PAGES.targets.renderFluidPicker(dc, ctx, m)
    elseif t == "item_add" then
        PAGES.targets.renderItemAdd(dc, ctx, m)
    end
end

function Frontend.new(gpu, backend, env)
    local f = {}
    f.gpu = gpu
    f.backend = backend
    f.env = env
    f.engine = Render.new(gpu)
    f.L = Layout.compute(160, 50)
    f.inited = false

    local state = {
        tab = "overview",
        pages = { overview = 1, overviewChart = 1, targets = 1, devices = 1, alerts = 1, fluidPicker = 1 },
        selectedTarget = nil,
        selectedDevice = nil,
        chartKey = nil,
        chartView = "overview",
        chartDim = nil,
        alertsUnackedOnly = false,
        calibKind = "pump",
        calibSemantic = "planet",
        configLocal = {},
        devicesCompactMode = "list",
        modals = {},
        toast = nil,
        hits = {},
        lastSnapshot = nil,
        rendered = false,
        headless = false,
        renderErrors = 0,
        pageErrors = 0,
        lastError = nil,
        lastRenderOk = true,
    }
    f.state = state

    function f:_toast(text, sev)
        local t = (state.lastSnapshot and tonumber(state.lastSnapshot.time)) or 0
        state.toast = { text = tostring(text or ""), sev = sev or "info", born = t, frames = 0 }
    end

    function f:_pushModal(m)
        table.insert(state.modals, m)
    end

    function f:_popModal()
        if #state.modals > 0 then table.remove(state.modals) end
    end

    -- 命令统一出口：pcall 保护，永不 throw；失败 toast 可见。
    function f:_cmd(cmd, args, quiet)
        local b = f.backend
        if not b or type(b.command) ~= "function" then
            f:_toast("后端接口不可用，无法执行 " .. tostring(cmd), "error")
            return false, "backend.command missing"
        end
        local ok, ret, err = pcall(function()
            return b.command(cmd, args or {})
        end)
        if ok and ret ~= false and ret ~= nil then
            if not quiet then f:_toast("已执行: " .. tostring(cmd), "ok") end
            return true
        end
        local emsg = ok and tostring(err or "命令返回失败") or tostring(ret)
        f:_toast("命令失败(" .. tostring(cmd) .. "): " .. emsg, "error")
        return false, emsg
    end

    local function doRefresh()
        local snap = state.lastSnapshot
        if type(snap) ~= "table" then
            local ok, sres = pcall(function()
                return (type(f.backend) == "table" and type(f.backend.snapshot) == "function") and f.backend.snapshot() or nil
            end)
            if ok and type(sres) == "table" then snap = sres end
        end
        return f.render(snap or {})
    end
    -- 兼容 f:_refresh() / f._refresh() 两种调用方式
    f._refresh = function(...) return doRefresh() end

    local function renderBody(snapshot)
        local snap = type(snapshot) == "table" and snapshot or {}
        state.lastSnapshot = snap

        -- 屏幕热插拔/分辨率变化探测（内部 pcall 保护）
        pcall(function() f.engine:probe() end)
        local ew = f.engine.w > 0 and f.engine.w or 160
        local eh = f.engine.h > 0 and f.engine.h or 50
        if f.L.W ~= ew or f.L.H ~= eh then
            f.L = Layout.compute(ew, eh)
        end
        state.headless = (f.engine.headless or not f.engine.hasScreen) and true or false

        -- toast 生命周期（按 snapshot.time 或渲染帧数到期，无 os/computer 依赖）
        if state.toast then
            state.toast.frames = (state.toast.frames or 0) + 1
            local now = tonumber(snap.time) or 0
            if (now - (state.toast.born or 0) > 4) or state.toast.frames > 80 then
                state.toast = nil
            end
        end

        local dc = f.engine
        dc:beginFrame()

        local hits = {}
        local ctx = {
            L = f.L,
            W = f.L.W,
            H = f.L.H,
            snap = snap,
            state = state,
            theme = Theme,
            widgets = Widgets,
            layer = 0,
            engineStats = { buf = dc.buf, dirtyRects = dc.stats and dc.stats.dirtyRects },
        }
        ctx.addHit = function(rect, action, data, opts)
            if type(rect) ~= "table" then return nil end
            local rx, ry = tonumber(rect.x), tonumber(rect.y)
            local rw, rh = tonumber(rect.w), tonumber(rect.h)
            if not rx or not ry or not rw or not rh or rw <= 0 or rh <= 0 then return nil end
            local x1, y1 = math.floor(rx), math.floor(ry)
            local x2, y2 = math.floor(rx + rw - 1), math.floor(ry + rh - 1)
            if x1 < 1 then x1 = 1 end
            if y1 < 1 then y1 = 1 end
            if x2 > f.L.W then x2 = f.L.W end
            if y2 > f.L.H then y2 = f.L.H end
            if x2 < x1 or y2 < y1 then return nil end
            opts = opts or {}
            local h = {
                x = x1, y = y1, w = x2 - x1 + 1, h = y2 - y1 + 1,
                action = action, data = data, layer = ctx.layer or 0,
                kind = opts.kind or "button", label = opts.label, id = opts.id,
            }
            hits[#hits + 1] = h
            return h
        end
        ctx.button = function(rect, label, action, data, opts)
            opts = opts or {}
            local rh = math.max(2, math.floor(tonumber(rect and rect.h) or 2))
            local norm = { x = rect and rect.x or 1, y = rect and rect.y or 1, w = rect and rect.w or 4, h = rh }
            Widgets.button(dc, norm, label, opts)
            if not opts.disabled and opts.noHit ~= true and action then
                ctx.addHit(norm, action, data, { kind = opts.kind or "button", label = tostring(label or ""), id = opts.id })
            end
        end

        renderChrome(dc, ctx, f.L)

        -- 当前页子系统独立 xpcall：单页异常不波及 chrome 与紧急停机
        local pageMod = PAGES[state.tab] or PAGES.overview
        local okP, errP = xpcall(function() pageMod.render(dc, ctx) end, function(e) return tostring(e) end)
        if not okP then
            state.pageErrors = state.pageErrors + 1
            local cy = f.L.content.y + 2
            if cy + 2 < f.L.footer.y then
                dc:box(3, cy, math.max(10, f.L.W - 6), 5, Theme.C.RED, Theme.C.BG)
                dc:text(5, cy + 1, Theme.fit("[!] 当前页面渲染异常（其余功能仍可用）: " .. tostring(errP),
                    f.L.W - 12), Theme.C.YELLOW, Theme.C.BG, f.L.W - 12)
            end
        end

        -- 模态栈逐个渲染（各自独立 layer）
        for i, m in ipairs(state.modals) do
            ctx.layer = i
            local okM, errM = xpcall(function() renderModal(dc, ctx, m) end, function(e) return tostring(e) end)
            if not okM then
                state.pageErrors = state.pageErrors + 1
                f:_toast("对话框异常已关闭: " .. tostring(errM), "error")
                table.remove(state.modals, i)
                break
            end
        end
        ctx.layer = 0

        -- 横幅 toast 置顶展示
        Widgets.toast(dc, f.L, state.toast)

        state.hits = hits
        state.rendered = true
        dc:present()
    end

    function f.init(a, b)
        -- 兼容 f.init() 与 f:init()
        local ok, err = f.engine:init()
        local ew = f.engine.w > 0 and f.engine.w or 160
        local eh = f.engine.h > 0 and f.engine.h or 50
        f.L = Layout.compute(ew, eh)
        f.inited = true
        state.headless = f.engine.headless and true or false
        if ok == false and f.engine.w == 0 then return false, err end
        return true, f.L
    end

    function f.render(a, b)
        local snapshot
        if a == f then snapshot = b else snapshot = a end
        if not f.inited then
            pcall(f.init)
            f.inited = true
        end
        local ok, err = xpcall(function() renderBody(snapshot) end, function(e) return tostring(e) end)
        if not ok then
            state.renderErrors = state.renderErrors + 1
            state.lastRenderOk = false
            state.lastError = err
            state.rendered = true
            pcall(function() f.engine:safeScreen(err) end)
            return false, err
        end
        state.lastRenderOk = true
        return true, f.engine.stats
    end

    function f.touch(a, b, c)
        local x, y
        if a == f then x, y = b, c else x, y = a, b end
        local ok, handled = xpcall(function() return Input.touch(f, x, y) end, function(e) return tostring(e) end)
        if not ok then
            f:_toast("触摸处理异常: " .. tostring(handled), "error")
            return false, handled
        end
        return handled and true or false
    end

    function f.key(a, b, c)
        local ch, code
        if a == f then ch, code = b, c else ch, code = a, b end
        local ok, handled = xpcall(function() return Input.key(f, ch, code) end, function(e) return tostring(e) end)
        if not ok then
            f:_toast("按键处理异常: " .. tostring(handled), "error")
            return false, handled
        end
        return handled and true or false
    end

    function f.shutdown()
        state.modals = {}
        state.rendered = false
        pcall(function() f.engine:shutdown() end)
        return true
    end

    return f
end

return Frontend
