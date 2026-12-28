-- tests/integration.lua
-- 监理联调验收：真实 backend + 真实 frontend，经 mock 驱动。
-- 运行：python tools/lua52.py tests/integration.lua
local unpack = table.unpack or unpack
local mock = require("mock.oc")
local Scenarios = require("mock.scenarios")

local passed, failed = 0, 0
local function test(name, fn)
    local ok, err = xpcall(fn, debug.traceback)
    if ok then
        passed = passed + 1
        print("  [PASS] " .. name)
    else
        failed = failed + 1
        print("  [FAIL] " .. name .. "\n      " .. tostring(err):gsub("\n", "\n      "))
    end
end
local function assertTrue(v, msg) if not v then error(msg or "assertTrue 失败", 2) end end
local function assertEq(a, b, msg)
    if a ~= b then error((msg or "assertEq") .. ": " .. tostring(a) .. " ~= " .. tostring(b), 2) end
end

local function makeEnv()
    return {
        component = require("component"), event = require("event"),
        computer = require("computer"), filesystem = require("filesystem"),
        sides = require("sides"), unicode = require("unicode"),
    }
end

-- 构建真实后端 + 真实前端（boot/init 完成）
local function build(opts)
    mock.install(opts or {})
    Scenarios.standardWorld()
    local env = makeEnv()
    local b = require("backend").new(env)
    assertTrue(b.boot(), "boot 失败")
    local f = require("frontend").new(env.component.gpu, b, env)
    f.init()
    f.render(b.snapshot())
    return { b = b, f = f, env = env, gpu = env.component.gpu }
end

local function findHit(f, action, data)
    for _, h in ipairs(f.state.hits or {}) do
        if h.action == action and (data == nil or h.data == data) then return h end
    end
    return nil
end
local function touchHit(f, h)
    assertTrue(h ~= nil, "找不到触摸热区")
    return f.touch(h.x + math.floor(h.w / 2), h.y + math.floor(h.h / 2))
end
local function rerender(x) x.f.render(x.b.snapshot()) end

-- 递归校验快照为纯数据（无 function/userdata）
local function checkPure(t, seen)
    if type(t) ~= "table" then
        assertTrue(type(t) ~= "function" and type(t) ~= "userdata", "快照含非纯数据: " .. type(t))
        return
    end
    seen = seen or {}
    if seen[t] then return end
    seen[t] = true
    for k, v in pairs(t) do
        assertTrue(type(k) ~= "function" and type(k) ~= "userdata", "快照键非纯数据")
        checkPure(v, seen)
    end
end

-- 1. 真实前端主循环冒烟（经 main.lua 装配，不注入 stub）
local function testRealLoop()
    mock.install({})
    Scenarios.standardWorld()
    _G.ELEVATOR_NO_AUTORUN = true
    local Main = require("main")
    local env = makeEnv()
    mock.pushEvent("touch", 41, 3)   -- 目标 tab
    mock.pushEvent("touch", 150, 3)  -- 急停按钮（打开确认）
    local res = Main.run(env, { maxLoops = 60, pullTimeout = 0.5 })
    assertEq(res.reason, "maxLoops", "真实前端循环达上限才退出（未崩溃）")
    assertTrue(res.frontend ~= nil, "真实前端已实例化")
    local s = res.backend.snapshot()
    checkPure(s)
    assertEq(s.version, "2.0")
    local g = mock.gpuState()
    assertTrue(g.energySpent > 0, "真实前端上屏消耗能量")
    assertTrue(#(g.blits or {}) >= 1, "双缓冲 bitblt 上屏")
    local lines = mock.gpuText(0)
    assertTrue(lines[1]:find("系统已退出", 1, true) ~= nil, "循环正常结束并写退出信息")
end

-- 2. 触摸切页
local function testTabSwitch()
    local x = build()
    assertEq(x.f.state.tab, "overview")
    local h = findHit(x.f, "tab.switch", "targets")
    touchHit(x.f, h)
    rerender(x)
    assertEq(x.f.state.tab, "targets", "触摸切到目标页")
    local h2 = findHit(x.f, "tab.switch", "devices")
    touchHit(x.f, h2)
    rerender(x)
    assertEq(x.f.state.tab, "devices", "触摸切到设备页")
end

-- 3. 急停二次确认 → 全停
local function testEstop()
    local x = build()
    assertTrue(x.b.command("start", {}), "先启动")
    rerender(x)
    assertTrue(x.b.snapshot().running, "启动后 running")
    touchHit(x.f, findHit(x.f, "estop.open"))
    rerender(x)
    assertTrue(#x.f.state.modals >= 1, "急停弹出确认框")
    local ok = findHit(x.f, "confirm.ok")
    assertTrue(ok ~= nil, "确认框有确定按钮")
    touchHit(x.f, ok)
    rerender(x)
    local s = x.b.snapshot()
    assertEq(s.running, false, "急停后 running=false")
    assertEq(s.sides.fluid.workAllowed, false, "泵侧停机")
    assertEq(s.sides.item.workAllowed, false, "矿机侧停机")
end

-- 4. 启动二次确认
local function testStart()
    local x = build()
    assertEq(x.b.snapshot().running, false, "默认停止")
    touchHit(x.f, findHit(x.f, "start.open"))
    rerender(x)
    assertTrue(#x.f.state.modals >= 1, "启动弹出确认框")
    touchHit(x.f, findHit(x.f, "confirm.ok"))
    rerender(x)
    assertTrue(x.b.snapshot().running, "确认后 running=true")
end

-- 5. 数字键盘改目标量 goal（真实按键热区 → 命令 → 后端生效）
local function testNumpad()
    local x = build()
    local key = x.b.snapshot().targets[1].key
    -- ME 来源目标 GUI 只读；先切 GUI 来源再改量
    assertTrue(x.b.command("target.set", { key = key, source = "GUI" }), "切换 GUI 来源")
    rerender(x)
    local Input = require("input")
    Input.runAction(x.f, "target.editGoal", { key = key, goal = 0 })
    rerender(x)
    assertEq(x.f.state.modals[#x.f.state.modals].type, "numpad", "弹出数字键盘")
    for _, d in ipairs({ "1", "2", "0", "0" }) do
        local h = findHit(x.f, "numpad.key", d)
        assertTrue(h ~= nil, "数字键热区 " .. d)
        touchHit(x.f, h)
        rerender(x)
    end
    touchHit(x.f, findHit(x.f, "numpad.ok"))
    rerender(x)
    local t
    for _, tt in ipairs(x.b.snapshot().targets) do if tt.key == key then t = tt end end
    assertTrue(t ~= nil, "目标仍存在")
    assertEq(t.goal, 1200, "数字键盘输入 1200 生效")
end

-- 6. 小屏 80x25 紧凑降级（屏幕上限即 80x25）
local function testSmallScreen()
    local x = build({ screenW = 80, screenH = 25, screenDepth = 4 })
    local rok, rerr = x.f.render(x.b.snapshot())
    assertTrue(rok, "小屏渲染不崩: " .. tostring(rerr))
    assertEq(x.f.L.W, 80, "布局宽适配 80")
    assertEq(x.f.L.H, 25, "布局高适配 25")
    assertTrue(x.f.L.compact, "进入紧凑布局")
    assertTrue(findHit(x.f, "estop.open") ~= nil, "小屏仍有急停热区")
end

-- 7. 渲染容错：单页异常不波及 chrome/急停，循环不退出
local function testRenderFault()
    local x = build()
    local pages = require("pages.overview")
    local orig = pages.render
    pages.render = function() error("注入页面异常") end
    local ok = x.f.render(x.b.snapshot())
    pages.render = orig
    assertTrue(ok, "页面异常时 render 仍返回 true（chrome 兜底）")
    assertTrue(x.f.state.pageErrors >= 1, "页面错误计数")
    assertTrue(findHit(x.f, "estop.open") ~= nil, "页面异常后急停仍可用")
    local lines = mock.gpuText(0)
    assertTrue(lines[1]:find("太空电梯总控", 1, true) ~= nil, "页面异常后标题仍渲染")
end

-- 8. 双缓冲效率：无变化重绘几乎零能耗
local function testDoubleBuffer()
    local x = build()
    local snap = x.b.snapshot()
    x.f.render(snap)
    local g = mock.gpuState()
    local e0 = g.energySpent
    x.f.render(snap)   -- 同一快照，内容无变化
    local e1 = mock.gpuState().energySpent
    assertTrue(e1 - e0 <= 8, "无变化重绘能耗极低: " .. tostring(e1 - e0))
end

print("== SpaceElevatorControl-v2 前后端联调验收 ==")
test("真实前端主循环冒烟（main 装配/无崩溃/上屏）", testRealLoop)
test("触摸切页", testTabSwitch)
test("急停二次确认全停", testEstop)
test("启动二次确认", testStart)
test("数字键盘改目标量 goal", testNumpad)
test("小屏 80x25 紧凑降级", testSmallScreen)
test("渲染容错（单页异常兜底）", testRenderFault)
test("双缓冲无变化重绘低能耗", testDoubleBuffer)
print(string.format("结果: %d 通过, %d 失败", passed, failed))
if failed > 0 then error(string.format("%d 个联调用例失败", failed)) end
