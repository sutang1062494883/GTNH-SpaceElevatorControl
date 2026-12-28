-- tests/test_frontend.lua
-- 前端自包含回归测试（契约 §3 / §5 / §7）：
-- 在 require 前端之前安装最小 unicode stub（wlen/sub/len，CJK 宽 2）到 package.preload。
-- 运行：在项目根执行 python tools/lua52.py tests/test_frontend.lua

-- ===== 1. unicode stub 先行安装 =====
local StubGPU = require("stub_gpu")

local unicodeStub = {}
local function nextCp(s, i)
    return StubGPU.nextCp(s, i)
end

function unicodeStub.len(s)
    s = tostring(s or "")
    local n, i = 0, 1
    while i <= #s do
        local _, ni = nextCp(s, i)
        n = n + 1
        i = ni
    end
    return n
end

function unicodeStub.wlen(s)
    s = tostring(s or "")
    local w, i = 0, 1
    while i <= #s do
        local cp, ni = nextCp(s, i)
        w = w + StubGPU.charWidth(cp)
        i = ni
    end
    return w
end

function unicodeStub.sub(s, i, j)
    s = tostring(s or "")
    local chars = {}
    local pos = 1
    while pos <= #s do
        local _, ni = nextCp(s, pos)
        chars[#chars + 1] = string.sub(s, pos, ni - 1)
        pos = ni
    end
    local n = #chars
    local a = tonumber(i) or 1
    local b = tonumber(j) or -1
    if a < 0 then a = n + a + 1 end
    if b < 0 then b = n + b + 1 end
    if a < 1 then a = 1 end
    if b > n then b = n end
    if a > b then return "" end
    return table.concat(chars, "", a, b)
end

function unicodeStub.char(cp)
    cp = tonumber(cp) or 63
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
    end
    return string.char(0xE0 + math.floor(cp / 4096), 0x80 + (math.floor(cp / 64) % 64), 0x80 + (cp % 64))
end

package.preload["unicode"] = function() return unicodeStub end
package.loaded["unicode"] = unicodeStub
_G.unicode = unicodeStub

-- ===== 2. 加载被测前端（不加载真实 backend/config） =====
local Frontend = require("frontend")
local Layout = require("layout")
local Theme = require("theme")
local FakeBackend = require("fake_backend")

-- ===== 测试断言与小工具 =====
local function eq(got, expected, msg)
    if got ~= expected then
        error((msg or "值不相等") .. " (期望=" .. tostring(expected) .. ", 实际=" .. tostring(got) .. ")", 2)
    end
end

local function ok(v, msg)
    if not v then error(msg or "断言失败（期望为真）", 2) end
end

local function approx(got, expected, eps, msg)
    eps = eps or 1e-6
    ok(type(got) == "number" and math.abs(got - expected) <= eps,
        (msg or "数值近似不等") .. " (期望≈" .. tostring(expected) .. ", 实际=" .. tostring(got) .. ")")
end

local function findHit(f, pred, matchData)
    local hits = f.state.hits or {}
    for i = #hits, 1, -1 do
        local h = hits[i]
        local p = false
        if type(pred) == "string" then
            p = (h.action == pred)
        elseif type(pred) == "function" then
            p = pred(h)
        end
        if p and matchData ~= nil then
            if type(matchData) == "function" then
                p = matchData(h.data)
            else
                p = (h.data == matchData)
            end
        end
        if p then return h end
    end
    return nil
end

local function clickHit(f, h, desc)
    ok(h ~= nil, "未找到预期命中热区: " .. tostring(desc))
    local cx = h.x + math.floor(h.w / 2)
    local cy = h.y + math.floor(h.h / 2)
    ok(cx >= h.x and cx < h.x + h.w and cy >= h.y and cy < h.y + h.h, "中心点落在热区外")
    local r = f.touch(cx, cy)
    return r
end

local function tap(f, action, matchData, desc)
    local h = findHit(f, action, matchData)
    clickHit(f, h, desc or action)
end

local function keyChar(c)
    if type(c) == "number" then return c, c end
    return string.byte(c), string.byte(c)
end

local function typeText(f, text)
    for i = 1, #text do
        local ch = string.sub(text, i, i)
        f.key(string.byte(ch), string.byte(ch))
    end
end

local function checkButtonHits(f, minH)
    minH = minH or 2
    local L = f.L
    local checked = 0
    for _, h in ipairs(f.state.hits) do
        if h.kind ~= "blocker" then
            ok(h.x >= 1 and h.y >= 1 and h.x + h.w - 1 <= L.W and h.y + h.h - 1 <= L.H,
                string.format("命中越界 action=%s x=%d y=%d w=%d h=%d 屏幕=%dx%d",
                    tostring(h.action), h.x, h.y, h.w, h.h, L.W, L.H))
            if h.kind == "button" or h.kind == "tab" or h.kind == "estop" then
                ok(h.h >= minH, "交互按钮触屏高度不足 2 行: " .. tostring(h.action) .. " h=" .. tostring(h.h))
                checked = checked + 1
            end
        end
    end
    return checked
end

local function newApp(opts, backendOpts)
    local gpu = StubGPU.new(opts)
    local b = FakeBackend.new(backendOpts)
    local f = Frontend.new(gpu, b, {})
    local inited = f.init()
    ok(inited, "f.init 应成功")
    return f, gpu, b
end

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end

-- ===== 3. 测试用例 =====

test("unicode stub 与文本宽度/格式化工具", function()
    eq(unicodeStub.wlen("中文A"), 5, "CJK 宽度应为 2")
    eq(unicodeStub.sub("中文测试", 2, 3), "文测", "unicode.sub 按字符索引")
    eq(Theme.wlen("氦-3"), 4)
    eq(Theme.wlen(Theme.fit("这是一个非常非常长的中文目标名称用来测试截断", 20)) <= 20, true, "fit 不超宽")
    local n = Theme.parseAmount("2.5K")
    approx(n, 2500, 0.001)
    approx(Theme.parseAmount("1.5m"), 1500000, 0.01)
    local bad = Theme.parseAmount("abc")
    eq(bad, nil, "非法数量应拒绝")
end)

test("init 160x50 布局分区与调色板与按钮热区高度", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    local L = f.L
    eq(L.W, 160); eq(L.H, 50)
    eq(L.compact, false)
    eq(L.title.h, 2); eq(L.tabBar.h, 1); eq(L.banner.h, 1); eq(L.footer.h, 3)
    eq(L.content.y, 5)
    eq(L.content.y + L.content.h - 1, L.footer.y - 1, "内容区紧接 footer 上方")
    ok(Layout.validate(L), "Layout.validate 通过")
    ok(type(f.engine.buf) == "number" and f.engine.buf >= 1, "已分配离屏缓冲页")
    eq(f.engine.palette, true, "4 位色深启用调色板")
    eq(gpu.bufs[f.engine.buf].pal[Theme.C.BG], Theme.PALETTE[1], "离屏页调色板 BG 已写入")
    eq(gpu.bufs[0].pal[Theme.C.CYAN], Theme.PALETTE[Theme.C.CYAN + 1], "屏幕调色板 CYAN 已写入")

    ok(f.render(b.snapshot()))
    checkButtonHits(f, 2)
    ok(gpu:hasText("太空电梯"), "标题栏已上屏")
    ok(gpu:hasText("紧急停机"), "紧急停机按钮在 tab 栏上屏")
    ok(gpu:hasText("氦"), "目标标签已上屏")
end)

test("双缓冲：绘制全在离屏，未变化零 bitblt，脏矩形只搬变化块", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    local snap = b.snapshot()
    ok(f.render(snap))
    ok(#gpu.bitblts > 0, "首帧有 bitblt 上屏")

    -- 完全相同的快照再渲染：零脏矩形、零 bitblt
    gpu:resetCalls()
    ok(f.render(snap))
    eq(#gpu.bitblts, 0, "无变化时不应调用 bitblt")
    eq(gpu:screenDirectDraws(), 0, "不得直接向屏幕目标 set/fill 绘制")

    -- 只改 footer 状态行的 lastTick 字段：只产生 footer 区域的小面积脏矩形
    local snap2 = b.snapshot()
    snap2.stats.lastTick = 4321.75
    gpu:resetCalls()
    ok(f.render(snap2))
    ok(#gpu.bitblts >= 1, "局部变化触发 bitblt")
    local area = 0
    for _, bl in ipairs(gpu.bitblts) do
        eq(bl.dst, 0, "bitblt 目标是屏幕 0")
        eq(bl.src, f.engine.buf, "bitblt 源是离屏缓冲页")
        eq(bl.col, bl.fromCol, "bitblt 源列与目标列一致")
        eq(bl.row, bl.fromRow, "bitblt 源行与目标行一致")
        ok(bl.col >= 1 and bl.row >= 1 and bl.col + bl.w - 1 <= 160 and bl.row + bl.h - 1 <= 50, "bitblt 不越界")
        -- 仅 footer 状态行变化 -> 所有 blit 矩形都应落在 footer 第 48 行
        ok(bl.row >= 48 and bl.row + bl.h - 1 <= 48, "bitblt 矩形超出脏区域行")
        area = area + bl.w * bl.h
    end
    ok(area < 160 * 10, "脏矩形总搬运面积远小于全屏: " .. tostring(area))
    eq(gpu:screenDirectDraws(), 0, "刷新仍全部在离屏绘制")
    ok(gpu:hasText("4321.75"), "屏幕 footer 已更新为新数值")

    -- 宽字符部分变化不破坏相邻汉字：改目标 1 的标签（首行目标可见）
    local snap3 = b.snapshot()
    snap3.targets[1].label = "氦" -- 原来也是氦 -> 改为不同字验证变化
    snap3.targets[1].label = "氘"
    gpu:resetCalls()
    ok(f.render(snap3))
    ok(#gpu.bitblts >= 1, "CJK 单字变化产生脏块")
    local foundRow = gpu:hasText("氘")
    ok(foundRow, "新汉字已正确上屏且未错位")
end)

test("页面切换：触屏 tab 与键盘 1-5/Tab/Esc 等价", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    local expectText = {
        overview = "目标状态",
        targets = "目标编辑",
        charts = "库存变化",
        devices = "设备健康",
        alerts = "确认全部告警",
    }
    for _, id in ipairs({ "targets", "charts", "devices", "alerts", "overview" }) do
        local h = findHit(f, function(x) return x.kind == "tab" and x.data == id end)
        clickHit(f, h, "tab " .. id)
        eq(f.state.tab, id, "点击 tab 切换状态")
        f.render(b.snapshot())
        ok(gpu:hasText(expectText[id]), "切到 " .. id .. " 后屏幕包含特征文字")
        ok(f.state.lastRenderOk and f.state.pageErrors == 0, "页面无内部错误")
    end

    local c, code = keyChar("3")
    f.key(c, code)
    eq(f.state.tab, "charts", "键盘 3 切到图表页")
    f.key(9, 15) -- Tab
    eq(f.state.tab, "devices", "Tab 键循环切到下一页")
    f.key(0, 1) -- Esc
    eq(f.state.tab, "overview", "Esc 无模态时返回总览")
    f.render(b.snapshot())
end)

test("紧急停机：独立按钮 + 二次确认（触屏/键盘），背景被模态屏蔽", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    b:clearCommands()

    local est = findHit(f, function(x) return x.kind == "estop" end)
    clickHit(f, est, "紧急停机按钮")
    eq(b:commandCount("emergency_stop"), 0, "首次点击紧急停机只弹确认不直接执行")
    eq(f.state.modals[#f.state.modals].type, "confirm", "弹出确认对话框")

    -- 点击模态框外的背景区域，不得穿透触发任何按钮或命令
    local beforeCount = #b.commands
    f.touch(3, 25)
    eq(#b.commands, beforeCount, "模态外点击不透传背景命令")
    eq(f.state.modals[#f.state.modals].type, "confirm", "模态仍然打开")

    clickHit(f, findHit(f, "confirm.ok"), "确认按钮")
    eq(b:commandCount("emergency_stop"), 1, "确认后发送 emergency_stop")
    eq(#f.state.modals, 0, "确认后模态关闭")

    -- 键盘 e 打开紧急停机确认 + Enter 确认
    local c, code = keyChar("e")
    f.key(c, code)
    eq(f.state.modals[#f.state.modals].type, "confirm")
    f.key(13, 28)
    eq(b:commandCount("emergency_stop"), 2, "键盘确认发送 emergency_stop")

    -- 再打开按 Esc 取消不发送
    f.key(string.byte("e"), 18)
    f.key(0, 1)
    eq(b:commandCount("emergency_stop"), 2, "Esc 取消不发送紧急停机")
    eq(#f.state.modals, 0)
end)

test("启动需确认、停止需确认（含取消路径）", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    b:clearCommands()

    tap(f, "start.open")
    eq(b:commandCount("start"), 0, "点启动先确认")
    f.key(13, 28)
    eq(b:commandCount("start"), 1, "确认后发送 start")
    eq(b.data.running, true, "fake 后端同步运行标志")

    -- 重新拉取快照后停止按钮替换启动按钮
    f.render(b.snapshot())
    ok(findHit(f, "stop.open") ~= nil, "运行中显示停止按钮")
    tap(f, "stop.open")
    f.key(string.byte("n"), 78) -- n 取消
    eq(b:commandCount("stop"), 0, "取消停止不发送命令")
    tap(f, "stop.open")
    clickHit(f, findHit(f, "confirm.cancel"))
    eq(b:commandCount("stop"), 0)
    tap(f, "stop.open")
    clickHit(f, findHit(f, "confirm.ok"))
    eq(b:commandCount("stop"), 1, "确认停止发送 stop")
end)

test("屏幕数字键盘：触屏按键与键盘输入目标量/批量 target.set", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    f.key(string.byte("2"), 50) -- 目标页
    eq(f.state.tab, "targets")

    -- 选中列表第 2 行目标（挑选 GUI 目标 key）
    local guiKey = nil
    for _, t in ipairs(b.data.targets) do
        if t.source == "GUI" then guiKey = t.key break end
    end
    ok(guiKey ~= nil)
    tap(f, "targets.select", guiKey)
    eq(f.state.selectedTarget, guiKey)

    tap(f, "target.editGoal")
    eq(f.state.modals[#f.state.modals].type, "numpad", "打开数字键盘模态")
    for _, k in ipairs({ "1", "2", "5", "K" }) do
        tap(f, "numpad.key", k, "numpad key " .. k)
        ok(checkButtonHits(f, 2) >= 18, "数字键盘所有按钮热区 >=2 行且在屏幕内")
    end
    eq(f.state.modals[#f.state.modals].text, "125K")
    b:clearCommands()
    tap(f, "numpad.ok")
    local cmd = b:lastCommand("target.set")
    ok(cmd ~= nil, "已发送 target.set")
    eq(cmd.args.key, guiKey)
    approx(cmd.args.goal, 125000, 0.01)
    eq(#f.state.modals, 0, "确定后键盘关闭")

    -- 键盘数字 + 退格 + Enter 修改批量
    tap(f, "target.editBatch")
    f.key(string.byte("2"), 2)
    f.key(string.byte("4"), 4)
    f.key(0, 14) -- Backspace
    f.key(string.byte("8"), 8)
    eq(f.state.modals[#f.state.modals].text, "28")
    b:clearCommands()
    f.key(13, 28)
    local c2 = b:lastCommand("target.set")
    ok(c2 and c2.args.batch == 28, "键盘输入批量正确写入")

    -- 非法输入（清空后按确定）留在键盘内并报错提示，不发送命令
    tap(f, "target.editGoal")
    tap(f, "numpad.key", "clear")
    b:clearCommands()
    tap(f, "numpad.ok")
    eq(b:commandCount("target.set"), 0, "空输入不发送 target.set")
    ok(f.state.modals[#f.state.modals] ~= nil and f.state.modals[#f.state.modals].type == "numpad", "非法输入键盘不关闭")
    f.key(0, 1) -- Esc 关闭
    eq(#f.state.modals, 0)
end)

test("危险操作删除目标二次确认；ME 目标提示停用", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    f.key(string.byte("2"), 50)
    local guiKey
    for _, t in ipairs(b.data.targets) do if t.source == "GUI" then guiKey = t.key break end end
    tap(f, "targets.select", guiKey)
    f.render(b.snapshot())
    tap(f, "target.removeOpen")
    ok(findHit(f, "confirm.ok") ~= nil, "删除弹确认框")
    eq(b:commandCount("target.remove"), 0)
    clickHit(f, findHit(f, "confirm.ok"))
    local c = b:lastCommand("target.remove")
    ok(c and c.args.key == guiKey, "确认后 target.remove 携带正确 key")

    -- 快捷键盘 d 打开删除确认后 Esc 取消
    f.key(string.byte("d"), 100)
    eq(f.state.modals[#f.state.modals].type, "confirm")
    f.key(0, 1)
    eq(b:commandCount("target.remove"), 1)
end)

test("流体选择器：搜索过滤 + 触屏选择 + 嵌套数字键盘 + target.add", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    f.key(string.byte("2"), 50)
    tap(f, "picker.fluidOpen")
    eq(f.state.modals[#f.state.modals].type, "fluid_picker")

    -- 键盘输入搜索 "heli"（先点流体选择器打开按钮后键盘直达搜索框）
    typeText(f, "heli")
    local m = f.state.modals[#f.state.modals]
    eq(m.search, "heli")
    local fl = require("pages.targets").filteredFluids(m.search)
    ok(#fl >= 2, "heli 匹配 helium 与 helium-3: " .. #fl)
    eq(fl[1].key, "helium")

    -- 点清空搜索按钮 + 搜索标签 chip 触屏搜索
    tap(f, "fluid.clearSearch")
    eq(f.state.modals[#f.state.modals].search, "")
    tap(f, "fluid.searchSet", "氦")
    eq(f.state.modals[#f.state.modals].search, "氦")
    tap(f, "fluid.searchSet", "")
    eq(f.state.modals[#f.state.modals].search, "")
    typeText(f, "heli")
    eq(f.state.modals[#f.state.modals].search, "heli")

    -- 触屏选中 helium 行（第 1 行）
    tap(f, "fluid.select", function(d) return type(d) == "table" and d.key == "helium" end)
    eq(f.state.modals[#f.state.modals].selectedKey, "helium")

    -- 嵌套修改目标量 50K：流体选择器上叠一层数字键盘
    tap(f, "fluid.editGoal")
    eq(#f.state.modals, 2, "数字键盘叠在流体选择器之上")
    tap(f, "numpad.key", "5")
    tap(f, "numpad.key", "0")
    tap(f, "numpad.key", "K")
    tap(f, "numpad.ok")
    eq(#f.state.modals, 1, "数字键盘关闭后回到流体选择器")
    eq(f.state.modals[1].goal, "50000")

    b:clearCommands()
    tap(f, "fluid.add")
    eq(#f.state.modals, 0, "添加成功后关闭选择器")
    local c = b:lastCommand("target.add")
    ok(c ~= nil, "发送 target.add")
    eq(c.args.kind, "fluid")
    eq(c.args.fluidKey, "helium")
    eq(c.args.label, "氦")
    approx(c.args.goal, 50000)
    eq(c.args.source, "GUI")
    eq(type(c.args.batch), "number")

    -- 纯键盘路径：打开选择器 -> 输入 helium-3 -> Enter 选中 -> Enter 添加
    tap(f, "picker.fluidOpen")
    typeText(f, "helium-3")
    f.key(13, 28)
    eq(f.state.modals[#f.state.modals].selectedKey, "helium-3")
    f.key(13, 28)
    local c2 = b:lastCommand("target.add")
    eq(c2.args.fluidKey, "helium-3", "键盘 Enter 两步添加流体")
end)

test("新增物品目标：键盘输入 ID / 触屏预设 / Enter 提交", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    f.key(string.byte("2"), 50) -- 切到目标页
    tap(f, "picker.itemOpen")
    typeText(f, "minecraft:diamond")
    eq(f.state.modals[#f.state.modals].itemName, "minecraft:diamond")
    -- 切换 label 焦点并键盘输入
    tap(f, "item.focus", "label")
    typeText(f, "diamond")
    eq(f.state.modals[#f.state.modals].label, "diamond")
    b:clearCommands()
    f.key(13, 28)
    local c = b:lastCommand("target.add")
    ok(c ~= nil, "物品添加发送 target.add")
    eq(c.args.kind, "item")
    eq(c.args.itemName, "minecraft:diamond")
    eq(c.args.label, "diamond")
    eq(c.args.source, "GUI")
    eq(#f.state.modals, 0)

    -- 触屏预设物品
    tap(f, "picker.itemOpen")
    tap(f, "item.preset", function(d) return type(d) == "table" and d.name == "minecraft:iron_ingot" end)
    tap(f, "item.add")
    local c2 = b:lastCommand("target.add")
    eq(c2.args.itemName, "minecraft:iron_ingot", "预设物品可直接添加")
end)

test("告警页三重编码、单条确认、全部确认、过滤与顶部横幅确认", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    ok(gpu:hasText("严重"), "顶部横幅显示严重度文字")
    ok(gpu:hasText("[!!]"), "顶部横幅显示严重度符号")

    f.key(string.byte("5"), 53)
    eq(f.state.tab, "alerts")
    f.render(b.snapshot())
    ok(gpu:hasText("未确认"), "告警页含状态文字")
    ok(gpu:hasText("错误") or gpu:hasText("警告"), "告警页三重编码文字")

    b:clearCommands()
    local targetId = 102
    tap(f, "alerts.ack", targetId)
    local c = b:lastCommand("alert.ack")
    ok(c and c.args.id == targetId, "单条确认命令携带 id")

    tap(f, "alerts.filter")
    eq(f.state.alertsUnackedOnly, true, "切换仅未确认过滤")
    f.render(b.snapshot())
    ok(f.state.pageErrors == 0)

    tap(f, "alerts.ackAll")
    eq(b:commandCount("alert.ackAll"), 1, "确认全部告警命令已发送")

    -- 新实例测顶部横幅右侧确认按钮（热区 h=2）
    local f2, g2, b2 = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f2.render(b2.snapshot())
    local bannerId = b2.data.alerts.banner.id
    tap(f2, "banner.ack")
    local c2 = b2:lastCommand("alert.ack")
    ok(c2 ~= nil and c2.args.id == bannerId, "横幅确认发出 alert.ack 且 id 匹配")
end)

test("图表与设备页命令：chart.select / chart.dim / rescan / param.map / config.set", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    b:clearCommands()

    f.key(string.byte("3"), 51) -- 图表页
    tap(f, "chart.step", 1)
    local cs = b:lastCommand("chart.select")
    ok(cs and cs.args.key ~= nil, "切换趋势目标发送 chart.select")
    tap(f, "chart.dim", "day")
    local cd = b:lastCommand("chart.dim")
    ok(cd and cd.args.dim == "day", "chart.dim day 参数正确")
    tap(f, "chart.overview")
    local co = b:lastCommand("chart.select")
    ok(co and co.args.key == nil, "回总览发送 key=nil 的 chart.select")

    -- 柱点击选中趋势
    local barHit = findHit(f, "chart.selectKey", function(d) return type(d) == "string" end)
    ok(barHit ~= nil, "总览柱存在可点命中")

    f.key(string.byte("4"), 52) -- 设备页
    b:clearCommands()
    tap(f, "devices.rescan")
    eq(b:commandCount("rescan"), 1)

    local pm = findHit(f, "devices.paramMap", function(d) return type(d) == "table" end)
    clickHit(f, pm)
    local pmc = b:lastCommand("param.map")
    ok(pmc and type(pmc.args.kind) == "string" and type(pmc.args.semantic) == "string" and type(pmc.args.key) == "string",
        "param.map 参数 kind/semantic/key 齐全")

    -- 打开 SWITCH_MARGIN 可调参数键盘输入 0.5
    local cfgHit = findHit(f, "devices.configOpen", function(d) return type(d) == "table" and d.name == "SWITCH_MARGIN" end)
    clickHit(f, cfgHit)
    tap(f, "numpad.key", "0")
    tap(f, "numpad.key", ".")
    tap(f, "numpad.key", "5")
    tap(f, "numpad.ok")
    local cfg = b:lastCommand("config.set")
    ok(cfg and cfg.args.name == "SWITCH_MARGIN", "config.set 名称正确")
    approx(cfg.args.value, 0.5, 1e-9)

    -- 设备选中查看 params
    local firstDevId = b.data.devices.list[2].id
    tap(f, "devices.select", firstDevId)
    eq(f.state.selectedDevice, firstDevId)
end)

test("首次引导 wizard.done 与列表分页边界钳制", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 }, { wizardNeeded = true })
    f.render(b.snapshot())
    ok(gpu:hasText("首次引导"), "总览显示首次引导横幅")
    tap(f, "wizard.done")
    eq(b:commandCount("wizard.done"), 1)

    -- 目标列表翻到超大页码 -> 自动钳到最后一页不崩
    f.key(string.byte("2"), 50)
    f.state.pages.targets = 999
    f.render(b.snapshot())
    ok(f.state.pages.targets < 100, "页码被钳制在合理范围")
    ok(f.state.lastRenderOk and f.state.pageErrors == 0)
end)

test("render 容错：空快照/异常快照不退出，渲染异常画安全画面后恢复", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    -- 空表与部分字段类型不符（防御兜底或页面级隔离，不崩溃退出）
    local okEmpty = f.render({})
    ok(okEmpty ~= false or f.state.lastRenderOk == false, "空表 render 安全返回")
    f.render({ targets = 5, alerts = "bad", devices = 7, time = "x", stats = 3 })
    ok(gpu:hasText("太空电梯"), "异常快照下标题栏仍可见")

    -- 人为注入一次离屏绘制异常：render 内部 xpcall 捕获 -> safeScreen 画安全画面
    f.render(b.snapshot())
    local origText = f.engine.text
    f.engine.text = function(...)
        f.engine.text = origText -- 仅第一次抛错，safeScreen 内部可正常使用
        error("模拟渲染绘制故障")
    end
    local beforeErrs = f.state.renderErrors
    local okRender = f.render(b.snapshot())
    eq(okRender, false, "注入绘制异常时 render 返回 false 而不抛出")
    ok(f.state.renderErrors > beforeErrs, "renderErrors 计数增加")
    ok(gpu:hasText("安全画面"), "屏幕显示安全画面")
    ok(gpu:hasText("模拟渲染绘制故障") or gpu:hasText("模拟渲染"), "安全画面包含错误摘要")

    -- 下一帧正常快照自动恢复
    ok(f.render(b.snapshot()))
    eq(f.state.lastRenderOk, true)
    ok(gpu:hasText("目标状态"), "恢复正常后画面恢复")
end)

test("bitblt 能量不足失败时保留脏差异，下一帧自动补传", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    local s1 = b.snapshot()
    s1.stats.lastTick = 8888.125
    gpu.nextBitbltError = "not enough energy"
    gpu:resetCalls()
    f.render(s1)
    ok(not gpu:hasText("8888.125"), "bitblt 失败时屏幕未更新")

    gpu:resetCalls()
    f.render(s1)
    ok(#gpu.bitblts >= 1, "下一帧重试 bitblt")
    ok(gpu:hasText("8888.125"), "重试后新数据成功上屏")
end)

test("屏幕断开进入无头运行，接回自动重绑并全量恢复画面", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    eq(f.state.headless, false)

    gpu:setScreen(nil)
    ok(f.render(b.snapshot()), "无屏 render 返回正常")
    eq(f.state.headless, true, "进入无头模式")
    ok(f.render(b.snapshot()), "持续无头运行不崩")

    -- 无头状态下交互仍然发送业务命令（屏幕断开业务照常）
    b:clearCommands()
    f.key(string.byte("e"), 101)
    f.key(13, 28)
    eq(b:commandCount("emergency_stop"), 1, "无头下键盘业务照常")

    -- 插回新地址屏幕：getScreen 返回地址后自动重绑
    gpu:setScreen("screen-new-addr")
    ok(f.render(b.snapshot()))
    eq(f.state.headless, false, "恢复非无头状态")
    local foundBind = false
    for _, c in ipairs(gpu.calls) do
        if c.fn == "bind" and c.address == "screen-new-addr" then foundBind = true end
    end
    ok(foundBind, "对恢复后的屏幕地址执行了 bind 重绑")
    ok(gpu:hasText("太空电梯"), "重绑后全量画面已上屏")

    -- 启动即无屏幕的设备：init/render/touch 均正常，后插屏自动出画面
    local gpu2 = StubGPU.new({ maxW = 160, maxH = 50, depth = 4, hasScreen = false })
    local b2 = FakeBackend.new()
    local f2 = Frontend.new(gpu2, b2, {})
    ok(f2.init())
    ok(f2.render(b2.snapshot()))
    eq(f2.state.headless, true)
    gpu2:setScreen("late-screen")
    ok(f2.render(b2.snapshot()))
    eq(f2.state.headless, false)
    ok(gpu2:hasText("太空电梯"))
end)

test("1 位屏降级：不调用调色板、绝不 palette=true，纯字符三重编码可交互", function()
    local gpu = StubGPU.new({ maxW = 160, maxH = 50, depth = 1, cardDepth = 1, screenDepth = 1 })
    local b = FakeBackend.new()
    local f = Frontend.new(gpu, b, {})
    ok(f.init())
    eq(f.engine.palette, false)
    eq(f.engine.depth, 1)

    f.render(b.snapshot())
    eq(#gpu.paletteLog, 0, "1 位屏不调用 setPaletteColor")
    for _, c in ipairs(gpu.calls) do
        if c.fn == "setForeground" or c.fn == "setBackground" then
            ok(c.palette ~= true, "1 位屏调用 setForeground/setBackground 不得传 palette=true")
        end
    end
    ok(gpu:hasText("[!]") or gpu:hasText("[+]") or gpu:hasText("[~]"), "1 位屏用符号+文字编码状态")

    for i = 1, 5 do
        f.key(string.byte(tostring(i)), 48 + i)
        ok(f.state.lastRenderOk, "1 位屏切换第 " .. i .. " 页渲染正常")
    end
    -- 1 位屏紧急停机流程仍可用
    local est = findHit(f, function(x) return x.kind == "estop" end)
    clickHit(f, est)
    tap(f, "confirm.ok")
    eq(b:commandCount("emergency_stop"), 1)
end)

test("小屏紧凑降级：100x30 / 80x25 / 50x16 与 T2 屏 80x25 均不崩且总览告警可用", function()
    local sizes = { { 120, 40 }, { 100, 30 }, { 80, 25 }, { 50, 16 } }
    for _, sz in ipairs(sizes) do
        local w, h = sz[1], sz[2]
        local gpu = StubGPU.new({ maxW = w, maxH = h, depth = 4 })
        local b = FakeBackend.new()
        local f = Frontend.new(gpu, b, {})
        ok(f.init())
        ok(f.L.compact, w .. "x" .. h .. " 应为紧凑模式")
        eq(f.L.W, w); eq(f.L.H, h)
        ok(Layout.validate(f.L), "小屏布局 validate 通过: " .. w .. "x" .. h)

        -- 至少总览与告警可用：检查特征交互与渲染零内部页错误
        for _, tabKey in ipairs({ "1", "2", "3", "4", "5" }) do
            f.key(string.byte(tabKey), string.byte(tabKey))
            ok(f.render(b.snapshot()))
            ok(f.state.pageErrors == 0, string.format("紧凑屏 %dx%d 页面错误 tabKey=%s", w, h, tabKey))
        end

        -- 总览：存在启动/确认按钮与紧急停机热区
        f.key(string.byte("1"), 49)
        f.render(b.snapshot())
        ok(findHit(f, "overview.ackAll") ~= nil, "小屏总览有确认告警按钮")
        local est = findHit(f, function(x) return x.kind == "estop" end)
        ok(est and est.h >= 2, "小屏紧急停机热区 >=2 行")
        checkButtonHits(f, 2)

        -- 告警页可用：小屏上能确认全部
        f.key(string.byte("5"), 53)
        f.render(b.snapshot())
        ok(findHit(f, "alerts.ackAll") ~= nil, "小屏告警页有全部确认按钮")
        tap(f, "alerts.ackAll")
        ok(b:commandCount("alert.ackAll") >= 1)

        -- 小屏紧急停机全流程 + 目标页数字键盘不越界
        clickHit(f, findHit(f, function(x) return x.kind == "estop" end))
        local okHit = findHit(f, "confirm.ok")
        ok(okHit ~= nil and okHit.h >= 2, "小屏确认按钮热区合规")
        clickHit(f, okHit)
        ok(b:commandCount("emergency_stop") >= 1, "小屏紧急停机确认执行成功")

        f.key(string.byte("2"), 50)
        f.render(b.snapshot())
        local rowHit = findHit(f, "targets.compactRow")
        if rowHit then clickHit(f, rowHit) end
        checkButtonHits(f, 2)
        ok(f.state.pageErrors == 0, "小屏交互后无页面内部异常")
        f.shutdown()
    end

    -- GPU 支持 160x50 但绑定的是 T2 屏幕（上限 80x25）-> 紧凑降级
    local gpu = StubGPU.new({ maxW = 160, maxH = 50, screenMaxW = 80, screenMaxH = 25, depth = 4 })
    local b = FakeBackend.new()
    local f = Frontend.new(gpu, b, {})
    ok(f.init())
    f.render(b.snapshot())
    ok(f.L.compact and f.L.W <= 80 and f.L.H <= 25, "T2 小屏上限被正确探测并紧凑降级")
end)

test("命令失败与后端抛错均不抛出，toast 可见且后续恢复", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    b.failCommands["rescan"] = "模拟命令拒绝"
    ok(pcall(function()
        tap(f, "overview.rescan")
    end), "命令失败不应抛出")
    ok(f.state.toast ~= nil, "失败产生横幅 toast")
    f.render(b.snapshot())
    ok(gpu:hasText("命令失败"), "toast 已绘制上屏")

    b.throwOnCommand = true
    ok(pcall(function() tap(f, "overview.rescan") end), "后端 throw 也被 pcall 拦截")
    b.throwOnCommand = false
    b.failCommands["rescan"] = nil
    tap(f, "overview.rescan")
    eq(b:commandCount("rescan"), 3, "故障清除后命令恢复正常执行")
end)

test("源码静态约束：5.1/5.2 公共子集、自包含 require、无 print 调试残留", function()
    local files = {
        "frontend/init.lua", "frontend/render.lua", "frontend/layout.lua", "frontend/theme.lua",
        "frontend/widgets.lua", "frontend/input.lua",
        "frontend/pages/overview.lua", "frontend/pages/targets.lua", "frontend/pages/charts.lua",
        "frontend/pages/devices.lua", "frontend/pages/alerts.lua",
    }
    for _, path in ipairs(files) do
        local fp, err = io.open(path, "r")
        ok(fp ~= nil, "可打开前端文件 " .. path .. " " .. tostring(err))
        local content = fp:read("*a")
        fp:close()
        local firstLine = content:match("^[^\n]*") or ""
        ok(string.find(firstLine, "local unpack = table.unpack or unpack", 1, true) == 1,
            path .. " 首行缺少 local unpack 声明: " .. firstLine)
        -- 去掉单行注释与长注释后做简单静态检查
        local stripped = content:gsub("%-%-%[%[.-%]%]", ""):gsub("%-%-[^\n]*", "")
        ok(string.find(stripped, 'require%s*[%(%s]*["\']config["\']') == nil, path .. " 不得 require config")
        ok(string.find(stripped, 'require%s*[%(%s]*["\']component["\']') == nil, path .. " 不得 require component")
        ok(string.find(stripped, 'require%s*[%(%s]*["\']backend') == nil, path .. " 不得 require backend")
        ok(string.find(stripped, "print%s*%(") == nil, path .. " 存在 print 调试残留")
        ok(string.find(stripped, "utf8%.") == nil, path .. " 不得使用 utf8 库")
        ok(string.find(stripped, "%f[%w_]goto%f[%W]") == nil, path .. " 不得使用 goto")
        ok(string.find(stripped, "//", 1, true) == nil, path .. " 不得使用整除 //")
    end
end)

test("趋势详情折线与空历史数据降级渲染", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    f.key(string.byte("3"), 51)
    local firstKey = b.data.targets[1].key
    tap(f, "chart.selectKey", firstKey)
    f.render(b.snapshot())
    ok(f.state.chartView == "detail")
    ok(gpu:hasText("趋势:"), "详情视图标题上屏")
    ok(f.state.pageErrors == 0)

    local snap = b.snapshot()
    snap.charts.detail.points = {} -- 空历史点
    ok(f.render(snap))
    ok(gpu:hasText("数据采集中"), "空点集显示数据采集中提示而不崩")
    ok(f.state.pageErrors == 0)
end)

test("未先 init 直接 touch 自动初始化命中；重复 shutdown 安全", function()
    local gpu = StubGPU.new({ maxW = 160, maxH = 50, depth = 4 })
    local b = FakeBackend.new()
    local f = Frontend.new(gpu, b, {})
    -- tab 栏紧急停机位于右侧 x=139..160, y=3
    local handled = f.touch(150, 3)
    ok(handled, "未渲染先触摸触发自初始化并命中紧急停机")
    eq(f.state.modals[#f.state.modals].type, "confirm")
    f.touch(150, 3) -- 再点背景不透传
    eq(b:commandCount("emergency_stop"), 0)
    ok(f.shutdown())
    ok(f.shutdown(), "重复 shutdown 幂等安全")
end)

test("shutdown 释放离屏页并复位活动页", function()
    local f, gpu, b = newApp({ maxW = 160, maxH = 50, depth = 4 })
    f.render(b.snapshot())
    local oldBuf = f.engine.buf
    ok(f.shutdown())
    eq(f.engine.buf, nil)
    eq(gpu.bufs[oldBuf], nil, "离屏缓冲已释放")
    eq(gpu.active, 0, "活动页复位为屏幕 0")
end)

-- ===== 运行器 =====
local passed, failed = 0, 0
for _, tc in ipairs(tests) do
    local okRun, err = xpcall(tc.fn, function(e)
        local tb = (debug and debug.traceback) and debug.traceback("", 2) or ""
        return tostring(e) .. "\n" .. tb
    end)
    if okRun then
        passed = passed + 1
        print(string.format("[PASS] %s", tc.name))
    else
        failed = failed + 1
        print(string.format("[FAIL] %s\n%s", tc.name, tostring(err)))
    end
end

print(string.format("==================================================\n前端测试汇总: %d 通过, %d 失败, 共 %d 项", passed, failed, #tests))
if failed > 0 then
    error(string.format("frontend tests failed: %d/%d", failed, #tests), 0)
end
print("ALL FRONTEND TESTS PASSED")
