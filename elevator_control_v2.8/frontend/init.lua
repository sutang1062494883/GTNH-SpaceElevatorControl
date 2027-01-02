local Render = require("render")
local Layout = require("layout")
local Theme = require("theme")
local W = require("widgets")
local Input = require("input")
local C = Theme.C
local pages = {}
for _, tab in ipairs(Layout.TABS) do pages[tab.id] = require("pages/" .. tab.id) end

local Frontend = {}

local function chrome(dc, ctx)
    local L, snap, st = ctx.L, ctx.snap, ctx.state
    local w, compact, tiny = L.W, L.compact, L.tiny
    local y = L.full and 2 or 1
    dc:fill(1, 1, w, L.title.h, " ", C.TEXT, C.PANEL)
    if L.full then
        dc:fill(1, 1, 3, 3, " ", C.CYAN, C.SEL)
        dc:text(2, 1, "▲", C.CYAN, C.SEL)
        dc:text(2, 2, "┃", C.CYAN, C.SEL)
        dc:text(2, 3, "╨", C.CYAN, C.SEL)
    end
    local left = compact and 2 or 6
    W.text(dc, left, y, 22, "太空电梯总控", C.BRIGHT, C.PANEL)
    if not tiny then
        W.text(dc, left + 15, y, 18, "v" .. (snap.version or "-"), C.DIM, C.PANEL)
        W.text(dc, L.estop.x - 16, y, 13, Theme.fmtTime(snap.time), C.TEXT, C.PANEL, "right")
    end
    local status = snap.running and "调度运行中" or "调度已停止"
    W.text(dc, L.estop.x - (tiny and 16 or 33), y, 13, status, snap.running and C.GREEN or C.YELLOW, C.PANEL, "right")
    ctx.button(L.estop, tiny and "急停 E" or "紧急停机  E", "estop.open", nil, {danger = true, kind = "estop", id = "estop"})

    local alerts = snap.alerts or {}
    local n = 0
    for _, a in ipairs(alerts.list or {}) do if not a.acked then n = n + 1 end end
    for i, t in ipairs(L.tabs) do
        local label = i .. "  " .. t.name
        if t.id == "alerts" and n > 0 and not tiny then label = label .. " " .. n end
        ctx.button(t, label, "tab.switch", t.id, {kind = "tab", id = t.id, selected = st.tab == t.id,
            bg = C.BG, fg = t.id == "alerts" and n > 0 and C.YELLOW or C.DIM})
        if L.full and st.tab == t.id then dc:fill(t.x, t.y + t.h - 1, t.w, 1, "▄", C.CYAN, C.SEL) end
    end
    local b, logs = alerts.banner, snap.logs or {}
    local fy = L.footer.y
    y = fy + (L.full and 1 or 0)
    local bg = b and (b.sev == "warn" and C.WARN_BG or C.DANGER) or C.PANEL
    dc:fill(1, fy, w, L.footer.h, " ", C.TEXT, bg)
    if b then
        local _, label = Theme.sevCode(b.sev)
        W.text(dc, 3, y, w - 19, label .. "   " .. b.msg, C.WHITE, bg)
        W.text(dc, w - 15, y, 14, "待确认  " .. n, C.WHITE, bg, "right")
        ctx.addHit(L.footer, "tab.switch", "alerts")
    elseif L.full then
        W.text(dc, 4, y, 10, "运行记录", C.CYAN, bg)
        W.text(dc, 16, y, w - 36, logs[#logs] or "等待运行记录", C.TEXT, bg)
        ctx.button(W.rect(w - 17, fy, 17, 3), "P  性能诊断", "diagnostics", nil, {fg = C.DIM, bg = bg})
    else
        W.text(dc, 2, y, w - 2, logs[#logs] or "等待运行记录", C.TEXT, bg)
    end
end

local function diagnostics(dc, layout, state)
    local cache, stats, last = dc.cache, dc.stats, state.lastSwitch
    cache:memory()
    local r = Layout.modalRect(layout, 70, 15)
    local x, y = r.x + 2, r.y + 1
    dc:box(r.x, r.y, r.w, r.h, C.CYAN, C.BG)
    local function line(s, color)
        W.text(dc, x, y, r.w - 4, s, color or C.TEXT, C.BG)
        y = y + 1
    end
    local function elapsed(s)
        if not s or not s.ms then return "--" end
        return s.ms == 0 and "<1 tick" or (s.ms .. " ms")
    end
    local count = cache.hits + cache.misses
    local names = {}
    for i, slot in ipairs(cache.slots) do names[i] = slot.id .. ":" .. (slot.key or "-") end
    line("v" .. (state.lastSnapshot.version or "-") .. "  渲染诊断     F3 / P / Esc  关闭", C.CYAN)
    line(string.format("%dx%d   %d bit   %s   写入页 %s", dc.w, dc.h, dc.depth,
        #cache.slots > 0 and "VRAM" or "直写", stats.buffer or "-"))
    line(string.format("显存  %s / %s 格    已分配 %d 页", cache.total and cache.free and cache.total - cache.free or "-", cache.total or "-", #cache.slots))
    line(table.concat(names, "  "), C.DIM)
    line(string.format("换页命中  %d/%d  %.0f%%    预绘制 %d", cache.hits, count, 100 * cache.hits / math.max(1, count), cache.warmed))
    line("上帧耗时  " .. elapsed(stats) .. "    上屏 " .. stats.bitblts .. " 次")
    line(string.format("写入 %d    换色 %d    上屏 %d 格", stats.writes or 0, stats.colors or 0, stats.blitArea))
    if last then
        line("最近切页  " .. last.tab .. "  " .. elapsed(last) .. (last.hit and "  命中" or "  重绘"), C.GREEN)
        line(string.format("写入 %d    换色 %d    上屏 %d 次", last.writes, last.colors, last.bitblts))
    end
    line("缓冲异常  " .. cache.faults .. "    " .. (cache.warning or ""), cache.warning and C.YELLOW or C.TEXT)
    line("最近错误  " .. (cache.lastError or "无"), cache.lastError and C.RED or C.DIM)
    local me = (state.lastSnapshot or {}).itemNetwork or {}
    line("ME 物品  " .. (me.err or me.source or "等待读取"), me.err and C.RED or C.GREEN)
    if r.h >= 15 then line("键盘事件  " .. (state.keyEvents or 0) .. "   粘贴  " .. (state.pasteEvents or 0), C.DIM) end
end

local function threshold(dc, ctx, t)
    local r = W.modalBox(dc, ctx, 64, 16, "重启阈值  /  " .. t.label)
    local x, y, w = r.x + 2, r.y + 2, r.w - 4
    local cfg, pct = ctx.snap.tunables, t.restartPercent
    local default = t.kind == "fluid" and cfg.FLUID_RESTART_PERCENT or cfg.ITEM_RESTART_PERCENT
    local amount = math.floor(t.goal * (pct + 0.0) / 100)
    local detail = "降至 " .. Theme.shortNum(amount) .. " 或更少时补充"
    if pct == 100 then detail = "低于目标量即补充" end
    if t.goal <= 0 then detail = "请先设置目标量" end
    if cfg.AUTO_STANDBY == 0 then detail = "达标停机已关闭" end
    W.text(dc, x, y, w, (t.customRestart and "独立设置" or "跟随全局") .. "   " .. pct .. "%", C.CYAN)
    W.text(dc, x, y + 2, w, "目标量  " .. Theme.shortNum(t.goal) .. "    " .. detail, C.BRIGHT)
    W.text(dc, x, y + 4, w, "选择独立百分比，或使用全局设置", C.DIM)
    local step = math.floor((w + 1) / 4)
    for i, n in ipairs({80, 90, 95, 100}) do
        ctx.button(W.rect(x + (i - 1) * step, y + 5, i == 4 and w - 3 * step or step - 1, 3),
            n .. "%", "threshold.set", n, {selected = t.customRestart == n})
    end
    local half = math.floor((w - 1) / 2)
    ctx.button(W.rect(x, y + 9, half, 3), "跟随全局  " .. default .. "%", "threshold.set", "default", {selected = not t.customRestart})
    ctx.button(W.rect(x + half + 1, y + 9, w - half - 1, 3), "自定义  1~100%", "threshold.set", "edit", {primary = true})
end

local function address(dc, ctx, m)
    local r = W.modalBox(dc, ctx, 62, 16, "OC 地址  /  " .. m.device.label)
    local x, y, w = r.x + 2, r.y + 1, r.w - 4
    for _, pair in ipairs({{"所选组件  /  " .. (m.device.ctype or m.device.kind), m.device.address},
        {"OC 主机", m.host}, {"当前绑定的屏幕", m.screen}}) do
        W.text(dc, x, y, w, pair[1], C.DIM)
        W.text(dc, x, y + 1, w, pair[2], C.BRIGHT, C.PANEL)
        y = y + 3
    end
    W.text(dc, x, y, w, "OpenOS 命令行：components", C.CYAN)
    ctx.button(W.rect(x, y + 2, w, 2), "关闭  Enter", "modal.close")
end

local function modal(dc, ctx, m)
    if m.type == "threshold" then threshold(dc, ctx, m.target)
    elseif m.type == "address" then address(dc, ctx, m)
    elseif m.type == "confirm" then
        W.confirmBody(dc, ctx, W.modalBox(dc, ctx, 64, 10, m.title, m), m)
    elseif m.type == "numpad" then
        W.numpadBody(dc, ctx, W.modalBox(dc, ctx, 46, 20, m.title), m)
    elseif m.type == "params" then pages.targets.renderParams(dc, ctx, m)
    elseif m.type == "alert_detail" then pages.alerts.renderDetail(dc, ctx, m)
    elseif m.type == "ore" then require("ore_picker").render(dc, ctx, m)
    elseif m.type == "monitor" then require("frontend/monitor").render(dc, ctx, m)
    elseif m.type == "droneInspect" then require("drone_inspect").render(dc, ctx, m)
    elseif m.type == "samples" then require("frontend/samples").render(dc, ctx, m)
    elseif m.type == "importer" then require("frontend/importer").render(dc, ctx, m)
    elseif m.type == "textpad" then require("textpad").render(dc, ctx, m)
    elseif m.type == "item_add" then pages.targets.renderItemAdd(dc, ctx, m) end
end

local messages = {
    start = "自动调度已启动", stop = "自动调度已停止", emergency_stop = "已执行紧急停机",
    ["supply.configure"] = "库存网络已保存", ["supply.refresh"] = "已查询全部耗材",
    rescan = "设备扫描完成", ["target.set"] = "目标已更新", ["target.remove"] = "目标已删除",
    ["alert.ackAll"] = "已确认全部告警", ["config.set"] = "运行参数已更新",
    ["devices.forget"] = "已清理离线记录", ["plasma.refresh"] = "等离子读数已刷新",
    ["param.map"] = "参数映射已更新", ["ports.scan"] = "已扫描六面容器", ["ports.configure"] = "转运器配置已保存",
}

function Frontend.new(gpu, backend, env)
    local f = {gpu = gpu, backend = backend, env = env, engine = Render.new(gpu), L = Layout.compute(160, 50)}
    local state = {
        tab = "overview", pages = {}, chartView = "overview", chartDim = "recent",
        alertsUnackedOnly = false, calibKind = "pump", calibSemantic = "planet", devicesCompactMode = "list",
        modals = {}, hits = {}, rendered = false, renderErrors = 0, pageErrors = 0,
    }
    f.state = state

    function f:_toast(text, sev)
        state.toast = {text = tostring(text), sev = sev, born = (state.lastSnapshot or {}).time or 0, frames = 0}
    end
    function f:_pushModal(m) table.insert(state.modals, m) end
    function f:_popModal() table.remove(state.modals) end
    function f:_cmd(cmd, args, quiet)
        local ok, ret, err = pcall(function() return backend.command(cmd, args or {}) end)
        if not ok or not ret then
            local msg = tostring(ok and (err or "操作失败") or ret)
            f:_toast(msg, "error")
            return false, msg
        end
        if not quiet then f:_toast(messages[cmd] or "操作成功", "ok") end
        return true
    end

    function f.init()
        local ok, err = f.engine:init()
        if not ok then return false, err end
        f.L = Layout.compute(f.engine.w, f.engine.h)
        f.inited, state.headless = true, f.engine.headless
        return true, f.L
    end

    local function compose(snap, state, warm)
        local dc = f.engine
        if not warm and state.toast then
            local toast = state.toast
            toast.frames = toast.frames + 1
            if (snap.time or 0) - toast.born > 4 or toast.frames > 80 then state.toast = nil end
        end
        dc:beginFrame()
        local hits = {}
        local ctx = {snap = snap, state = state, L = f.L, W = dc.w, H = dc.h, layer = 0}
        function ctx.addHit(r, action, data, opts)
            opts = opts or {}
            local x, y = math.max(1, r.x), math.max(1, r.y)
            local w, h = math.min(dc.w + 1, r.x + r.w) - x, math.min(dc.h + 1, r.y + r.h) - y
            if w < 1 or h < 1 then return end
            hits[#hits + 1] = {x = x, y = y, w = w, h = h, action = action, data = data, layer = ctx.layer,
                kind = opts.kind or "button", id = opts.id, label = opts.label}
        end
        function ctx.button(r, label, action, data, opts)
            opts = opts or {}
            W.button(dc, r, label, opts)
            if action and not opts.disabled then
                ctx.addHit(r, action, data, {label = label, kind = opts.kind, id = opts.id})
            end
        end
        chrome(dc, ctx)
        local r = f.L.content
        dc:setClip(1, r.y, dc.w, r.y + r.h - 1)
        local before = #hits
        local ok, err = pcall(pages[state.tab].render, dc, ctx)
        dc:clearClip()
        if not ok then
            state.pageErrors = state.pageErrors + 1
            state.lastError = tostring(err)
            for i = #hits, before + 1, -1 do hits[i] = nil end
            dc:fill(1, r.y, dc.w, r.h, " ", C.TEXT, C.BG)
            W.text(dc, 3, r.y + 1, dc.w - 4, "页面加载失败  " .. state.lastError, C.RED)
        end
        local top = #state.modals
        if top > 0 then
            ctx.layer = top
            dc:dim()
            local drawn, why = pcall(modal, dc, ctx, state.modals[top])
            if not drawn then
                state.pageErrors = state.pageErrors + 1
                state.lastError = tostring(why)
                f:_popModal()
                f:_toast(state.lastError, "error")
            end
        end
        W.toast(dc, f.L, state.toast)
        return hits, ok
    end

    local function draw(snap)
        local dc = f.engine
        dc.now = snap.time or 0
        dc:probe()
        if f.L.W ~= dc.w or f.L.H ~= dc.h then f.L = Layout.compute(dc.w, dc.h) end
        state.headless, state.lastSnapshot = dc.headless, snap
        if state.tab ~= "overview" or #state.modals > 0 or state.diagnostics then
            state.nextRotate = dc.now + 60
        end
        local hits = compose(snap, state)
        local tab = state.tab
        local key = #state.modals > 0 and "modal" or tab
        if state.diagnostics then diagnostics(dc, f.L, state); key = "diagnostics" end
        local shown = dc:present(key, tab)
        if shown then state.hits, state.rendered = hits, true end
        state.blockTouch = not shown or dc.headless
    end

    function f.sampling()
        local m = state.modals[#state.modals]
        return m and (m.type == "samples" or m.type == "importer") and not state.diagnostics and not state.headless and not state.blockTouch
    end

    function f.sampleStep()
        local m = state.modals[#state.modals]
        if m.type == "importer" then return require("frontend/importer").idle(f, m) end
        return require("frontend/samples").idle(f, m)
    end

    function f.warming()
        return f.engine.cache.job ~= nil and not state.diagnostics and #state.modals == 0 and not state.headless
    end

    function f.idle()
        local dc, snap = f.engine, state.lastSnapshot
        local cache = dc.cache
        if not snap or dc.headless or state.blockTouch or #state.modals > 0 or state.diagnostics then return end
        if cache.job then cache:advance(dc); return end
        for _, tab in ipairs({"overview", "targets", "charts"}) do
            if tab ~= state.tab and cache:pending(tab) then
                local preview = {tab = tab, pages = {}, modals = {}, pageErrors = 0, chartView = "overview"}
                local _, ok = compose(snap, preview, true)
                if ok then cache:stage(dc, tab) end
                return
            end
        end
    end

    local function uptime()
        return env and env.computer and env.computer.uptime and env.computer.uptime() or 0
    end

    function f.render(a, b)
        if not f.inited then f.init() end
        local snap = a == f and b or a
        local start = uptime()
        local ok, err = pcall(draw, type(snap) == "table" and snap or {})
        local stats = f.engine.stats
        stats.ms = math.floor((uptime() - start) * 1000 + 0.5)
        state.lastRenderOk = ok and not stats.error
        if state.lastRenderOk and stats.switch and #state.modals == 0 and not state.diagnostics and state.previousTab ~= state.tab then
            stats.tab = state.tab
            state.lastSwitch, state.previousTab = stats, state.tab
        end
        if not ok then
            state.blockTouch = true
            state.renderErrors = state.renderErrors + 1
            state.lastError = tostring(err)
            pcall(f.engine.safeScreen, f.engine, state.lastError)
            return false, state.lastError
        end
        return true, f.engine.stats
    end
    function f._refresh()
        return f.render(state.lastSnapshot or backend.snapshot())
    end
    local function route(fn, a, b, c)
        if a == f then a, b = b, c end
        state.nextRotate = ((state.lastSnapshot or {}).time or 0) + 60
        local ok, result = pcall(fn, f, a, b)
        if not ok then f:_toast("操作失败  " .. tostring(result), "error") end
        return ok and result or false
    end
    function f.touch(...) return route(Input.touch, ...) end
    function f.key(...) state.keyEvents = (state.keyEvents or 0) + 1; return route(Input.key, ...) end
    function f.paste(...) state.pasteEvents = (state.pasteEvents or 0) + 1; return route(Input.paste, ...) end
    function f.shutdown()
        state.modals, state.rendered = {}, false
        return f.engine:shutdown()
    end
    return f
end

return Frontend
