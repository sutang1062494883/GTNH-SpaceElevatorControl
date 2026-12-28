-- tests/run.lua
-- 后端无头回归入口：backend 单测 + 全场景回归 + main 循环冒烟 + 小屏 80x25 紧凑降级回归。
local unpack = table.unpack or unpack

local function assertTrue(v, msg)
    if not v then error(msg or "assertion failed", 2) end
end

local function assertEq(a, b, msg)
    if a ~= b then
        error((msg or "") .. " expected [" .. tostring(b) .. "] got [" .. tostring(a) .. "]", 2)
    end
end

-- 小屏 80x25 回归：屏幕物理上限 80x25/4 位，GPU 上限探测与真实前端紧凑降级。
local function runSmallScreenTest()
    local mock = require("mock.oc")
    local Scenarios = require("mock.scenarios")
    mock.install({screenW = 80, screenH = 25, screenDepth = 4})
    Scenarios.standardWorld()
    local env = {
        component = require("component"),
        event = require("event"),
        computer = require("computer"),
        filesystem = require("filesystem"),
        sides = require("sides"),
        unicode = require("unicode"),
    }
    local gpu = require("component").gpu

    -- maxResolution / maxDepth 取显卡上限与屏幕物理上限的较小值
    local mw, mh = gpu.maxResolution()
    assertEq(mw, 80, "小屏 maxResolution 宽")
    assertEq(mh, 25, "小屏 maxResolution 高")
    assertEq(gpu.maxDepth(), 4, "小屏 maxDepth = min(显卡 8, 屏幕 4)")
    local rw, rh = gpu.getResolution()
    assertEq(rw, 80, "已绑定屏幕分辨率宽")
    assertEq(rh, 25, "已绑定屏幕分辨率高")
    assertEq(gpu.getDepth(), 4, "已绑定屏幕色深")

    -- 超出屏幕物理上限的设置必须被拒绝
    local okRes, errRes = gpu.setResolution(160, 50)
    assertEq(okRes, nil, "超屏幕物理上限 setResolution 应失败")
    assertEq(errRes, "unsupported resolution")
    local okRes2, errRes2 = gpu.setResolution(80, 26)
    assertEq(okRes2, nil); assertEq(errRes2, "unsupported resolution")
    local okDp, errDp = gpu.setDepth(8)
    assertEq(okDp, nil, "超屏幕色深 setDepth 应失败")
    assertEq(errDp, "unsupported depth")
    assertEq(gpu.getDepth(), 4, "被拒绝后色深不变")
    assertEq(gpu.getResolution(), 80, "被拒绝后分辨率不变")

    -- 离屏缓冲页仍按缓冲尺寸/显存逻辑
    local buf = gpu.allocateBuffer(80, 25)
    assertTrue(buf ~= nil, "可分配 80x25 显存页")
    assertEq(gpu.setActiveBuffer(buf), 0)
    local bmw, bmh = gpu.maxResolution()
    assertEq(bmw, 80, "缓冲页 maxResolution 宽")
    assertEq(bmh, 25, "缓冲页 maxResolution 高")
    assertEq(gpu.setActiveBuffer(0), buf, "切回屏幕")

    -- 真实后端 + 真实前端：80x25 紧凑布局渲染
    local b = require("backend").new(env)
    assertTrue(b.boot(), "boot 失败")
    local frontend = require("frontend")
    local f = frontend.new(gpu, b, env)
    f.init()
    local rok, rerr = f.render(b.snapshot())
    assertTrue(rok, "小屏渲染不崩: " .. tostring(rerr))
    assertEq(f.L.W, 80, "布局宽适配 80")
    assertEq(f.L.H, 25, "布局高适配 25")
    assertTrue(f.L.compact, "进入紧凑布局")
    local estop = nil
    for _, h in ipairs(f.state.hits or {}) do
        if h.action == "estop.open" then estop = h break end
    end
    assertTrue(estop ~= nil, "紧凑布局仍有 estop.open 热区")
    -- 启动后再渲染一帧（运行态快照）也不崩
    assertTrue(b.command("start"), "start 命令")
    local rok2, rerr2 = f.render(b.snapshot())
    assertTrue(rok2, "小屏运行态渲染不崩: " .. tostring(rerr2))
    f.shutdown()
end

local ok, err = xpcall(function()
    local T = require("test_backend")
    T.run()
    print("== SpaceElevatorControl-v2 小屏回归 ==")
    local okSmall, errSmall = xpcall(runSmallScreenTest, debug.traceback)
    if okSmall then
        print("  [PASS] 小屏 80x25 紧凑降级（mock gpu 上限 + 真实 frontend init/render）")
    else
        print("  [FAIL] 小屏 80x25 紧凑降级\n      " .. tostring(errSmall))
        error(errSmall, 0)
    end
    -- 安装器 headless 测试
    require("test_installer").run()
end, debug.traceback)
if not ok then
    io.stderr:write(tostring(err) .. "\n")
    error(err, 0)
end
