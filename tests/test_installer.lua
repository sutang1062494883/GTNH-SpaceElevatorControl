-- tests/test_installer.lua
-- headless 安装器测试：mock 环境 + shell/filesystem/loadfile stub，离线验证 installer.lua。
-- 可独立运行：python tools/lua52.py tests/test_installer.lua
-- 也被 tests/run.lua 调用（require("test_installer").run()）。
local unpack = table.unpack or unpack

_G.ELEVATOR_NO_AUTORUN = true

local mock = require("mock.oc")

local M = {}

local passed, failed = 0, 0
local failures = {}

local function assertTrue(v, msg)
    if not v then error(msg or "assertion failed", 2) end
end

local function assertEq(a, b, msg)
    if a ~= b then
        error((msg or "") .. " expected [" .. tostring(b) .. "] got [" .. tostring(a) .. "]", 2)
    end
end

local function test(name, fn)
    local ok, err = xpcall(fn, debug.traceback)
    if ok then
        passed = passed + 1
        print("  [PASS] " .. name)
    else
        failed = failed + 1
        failures[#failures + 1] = name .. ": " .. tostring(err)
        print("  [FAIL] " .. name .. "\n      " .. tostring(err):gsub("\n", "\n      "))
    end
end

-- 期望的 22 个运行时文件（独立于 installer 内部清单，防止漏文件）
local EXPECTED_FILES = {
    "config.lua",
    "main.lua",
    "backend/init.lua",
    "backend/devices.lua",
    "backend/gtapi.lua",
    "backend/targets.lua",
    "backend/scheduler.lua",
    "backend/stock.lua",
    "backend/report.lua",
    "backend/persistence.lua",
    "backend/alerts.lua",
    "frontend/init.lua",
    "frontend/render.lua",
    "frontend/layout.lua",
    "frontend/theme.lua",
    "frontend/widgets.lua",
    "frontend/input.lua",
    "frontend/pages/overview.lua",
    "frontend/pages/targets.lua",
    "frontend/pages/charts.lua",
    "frontend/pages/devices.lua",
    "frontend/pages/alerts.lua",
}

local DEFAULT_URL = "https://raw.githubusercontent.com/sutang1062494883/GTNH-SpaceElevatorControl/master/"
local CUSTOM_URL = "https://example.invalid/custom/v2/"

local function readLocalFile(rel)
    local f = io.open(rel, "rb")
    if not f then return nil end
    local content = f:read("*a")
    f:close()
    return content
end

-- 模拟 OC 的 loadfile：从 mock 内存文件系统读取并编译
local function mockLoadfile(path)
    local content = mock.state.files[path]
    if content == nil then return nil, "no such file: " .. tostring(path) end
    local fn, err = load(content, "@" .. tostring(path))
    if not fn then return nil, err or "syntax error" end
    return fn
end

-- 模拟 shell：getWorkingDirectory 返回内存 cwd；execute 模拟 wget（把本地 v2 源文件写入 mock 目标路径）
local function makeShell(opts)
    opts = opts or {}
    local base = opts.baseUrl or DEFAULT_URL
    if base:sub(-1) ~= "/" then base = base .. "/" end
    local shell = {}
    shell.getWorkingDirectory = function() return opts.cwd or "/home" end
    shell.execute = function(cmd)
        local cmdStr = tostring(cmd)
        shell.lastCommand = cmdStr
        local url, dest = cmdStr:match("^wget%s+(%S+)%s+(%S+)$")
        if not url or not dest then return false end
        if url:sub(1, #base) ~= base then return false end
        local rel = url:sub(#base + 1)
        if rel == "" or rel:find("..", 1, true) then return false end
        if opts.failOn and (rel == opts.failOn or dest == opts.failOn) then
            return false -- 模拟下载失败：不产生文件
        end
        local content = readLocalFile(rel)
        if not content then return false end
        if opts.emptyOn and (rel == opts.emptyOn or dest == opts.emptyOn) then
            content = ""
        elseif opts.truncateOn and (rel == opts.truncateOn or dest == opts.truncateOn) then
            content = content:sub(1, math.floor(#content / 2))
        end
        mock.state.files[dest] = content
        return true
    end
    return shell
end

local function addInternet()
    mock.addComponent("internet0", "internet", {
        isHttpEnabled = function() return true end,
        request = function() return nil, "mock: no real network" end,
    })
end

local function makeOut()
    local lines = {}
    local out = function(s)
        lines[#lines + 1] = tostring(s)
    end
    return out, lines
end

local function newInstaller()
    return require("installer")
end

-- ===== 用例 =====

local function testNormalInstall()
    mock.install({})
    addInternet()
    local out, lines = makeOut()
    local shell = makeShell({baseUrl = DEFAULT_URL})
    local Installer = newInstaller()
    assertEq(#Installer.RUNTIME_FILES, 22, "安装器清单共 22 个文件")
    local ok, err, summary = Installer.run({
        baseUrl = DEFAULT_URL,
        env = {shell = shell, loadfile = mockLoadfile, out = out},
    })
    assertEq(ok, true, "安装应成功: " .. tostring(err))
    assertEq(err, nil)
    assertTrue(type(summary) == "table", "返回 summary")
    assertEq(summary.ok, 22)
    assertEq(#summary.fail, 0)

    local appDir = "/home/elevator_control"
    assertEq(summary.appDir, appDir)
    assertEq(summary.launcher, appDir .. "/start.lua")
    assertEq(summary.baseUrl, DEFAULT_URL)

    -- 22 个运行时文件全部写入且非空
    for _, name in ipairs(EXPECTED_FILES) do
        local path = appDir .. "/" .. name
        local content = mock.state.files[path]
        assertTrue(content ~= nil, "已写入 " .. path)
        assertTrue(#content > 0, "非空 " .. name)
        assertEq(content, readLocalFile(name), "内容与本地 v2 源文件一致: " .. name)
    end
    -- 清单与独立清单一致（无多余/缺失）
    assertEq(#EXPECTED_FILES, 22)
    local inList = {}
    for _, n in ipairs(Installer.RUNTIME_FILES) do inList[n] = true end
    for _, n in ipairs(EXPECTED_FILES) do assertTrue(inList[n], "清单缺少 " .. n) end

    -- 目录创建（递归 ensureDir）
    local fs = require("filesystem")
    assertTrue(fs.isDirectory("/home"), "cwd /home 目录")
    assertTrue(fs.isDirectory(appDir), "APP_DIR 创建")
    assertTrue(fs.isDirectory(appDir .. "/backend"), "backend/ 创建")
    assertTrue(fs.isDirectory(appDir .. "/frontend"), "frontend/ 创建")
    assertTrue(fs.isDirectory(appDir .. "/frontend/pages"), "frontend/pages/ 创建")
    assertTrue(mock.state.dirs[appDir] == true, "mock 记录 APP_DIR")
    assertTrue(mock.state.dirs[appDir .. "/backend"] == true, "mock 记录 backend/")
    assertTrue(mock.state.dirs[appDir .. "/frontend"] == true)
    assertTrue(mock.state.dirs[appDir .. "/frontend/pages"] == true)

    -- start.lua 生成、可解析、路径设置完整
    local launcherPath = appDir .. "/start.lua"
    local launcherSrc = mock.state.files[launcherPath]
    assertTrue(launcherSrc ~= nil and #launcherSrc > 0, "start.lua 已生成")
    local fn, lerr = mockLoadfile(launcherPath)
    assertTrue(fn ~= nil, "start.lua 可 loadfile 解析: " .. tostring(lerr))
    assertTrue(launcherSrc:find('"' .. appDir .. '"', 1, true) ~= nil, "start.lua 含 APP_DIR")
    assertTrue(launcherSrc:find('appDir .. "/?.lua;"', 1, true) ~= nil, "start.lua 加入 ?.lua")
    assertTrue(launcherSrc:find('appDir .. "/?/init.lua;"', 1, true) ~= nil, "start.lua 加入 ?/init.lua")
    assertTrue(launcherSrc:find('appDir .. "/backend/?.lua;"', 1, true) ~= nil, "start.lua 加入 backend/?.lua")
    assertTrue(launcherSrc:find('appDir .. "/frontend/?.lua;"', 1, true) ~= nil, "start.lua 加入 frontend/?.lua")
    assertTrue(launcherSrc:find('loadfile(appDir .. "/main.lua")', 1, true) ~= nil, "start.lua loadfile main.lua")
    assertTrue(launcherSrc:find("fn()", 1, true) ~= nil, "start.lua 执行入口")

    -- 输出：源地址、push/base_url 提示、进度 [i/22]、完成、启动与自启提示
    local joined = table.concat(lines, "\n")
    assertTrue(joined:find(DEFAULT_URL, 1, true) ~= nil, "打印源地址")
    assertTrue(joined:find("push", 1, true) ~= nil, "提示需 push")
    assertTrue(joined:find("base_url", 1, true) ~= nil, "提示可传 base_url")
    assertTrue(joined:find("[ 1/22]", 1, true) ~= nil, "进度 [ 1/22]")
    assertTrue(joined:find("[22/22]", 1, true) ~= nil, "进度 [22/22]")
    assertTrue(joined:find("OK", 1, true) ~= nil, "逐项 OK")
    assertTrue(joined:find("完成: 成功 22/22", 1, true) ~= nil, "完成统计")
    assertTrue(joined:find("elevator_control/start", 1, true) ~= nil, "启动提示")
    assertTrue(joined:find("/autorun.lua", 1, true) ~= nil, "自启提示")
    assertTrue(shell.lastCommand:find("wget " .. DEFAULT_URL, 1, true) ~= nil, "调用 shell.execute wget")
end

local function testBaseUrlOverride()
    local Installer = newInstaller()
    -- 默认常量
    assertEq(Installer.DEFAULT_BASE_URL, DEFAULT_URL, "默认 BASE_URL")
    -- 命令行解析：installer [base_url]
    assertEq(Installer.parseBaseUrl({"https://a.example/v2/"}), "https://a.example/v2/")
    assertEq(Installer.parseBaseUrl({}), nil)
    assertEq(Installer.parseBaseUrl({"--verbose", "https://b.example/v2/"}), "https://b.example/v2/")
    -- 末尾斜杠归一化
    assertEq(Installer.normalizeBaseUrl("https://c.example/v2"), "https://c.example/v2/")
    assertEq(Installer.normalizeBaseUrl(nil), DEFAULT_URL)

    -- 自定义 base_url（不带末尾斜杠）覆盖默认源
    mock.install({})
    addInternet()
    local out, lines = makeOut()
    local shell = makeShell({baseUrl = CUSTOM_URL, cwd = "/mnt/data"})
    local ok, err, summary = Installer.run({
        baseUrl = "https://example.invalid/custom/v2", -- 故意不带斜杠
        env = {shell = shell, loadfile = mockLoadfile, out = out},
    })
    assertEq(ok, true, "自定义 base_url 安装成功: " .. tostring(err))
    assertEq(summary.baseUrl, CUSTOM_URL)
    assertEq(summary.appDir, "/mnt/data/elevator_control")
    local joined = table.concat(lines, "\n")
    assertTrue(joined:find(CUSTOM_URL, 1, true) ~= nil, "打印自定义源地址")
    assertTrue(joined:find(DEFAULT_URL, 1, true) == nil, "未使用默认源")
    assertTrue(shell.lastCommand:find(CUSTOM_URL, 1, true) ~= nil, "wget 使用自定义源")
    assertTrue(mock.state.files["/mnt/data/elevator_control/main.lua"] ~= nil, "写入自定义 cwd")
    assertTrue(mock.state.dirs["/mnt/data/elevator_control/frontend/pages"] == true, "递归创建多层目录")

    -- 不传 baseUrl 时使用默认 BASE_URL
    mock.install({})
    addInternet()
    local out2, lines2 = makeOut()
    local shell2 = makeShell({baseUrl = DEFAULT_URL})
    local ok2, err2 = Installer.run({env = {shell = shell2, loadfile = mockLoadfile, out = out2}})
    assertEq(ok2, true, "默认源安装成功: " .. tostring(err2))
    assertTrue(table.concat(lines2, "\n"):find(DEFAULT_URL, 1, true) ~= nil, "使用默认源")
end

local function testFailureReport()
    mock.install({})
    addInternet()
    local appDir = "/home/elevator_control"

    -- 截断样本必须先确认确实语法错误
    local full = readLocalFile("backend/init.lua")
    assertTrue(full ~= nil, "能读到本地 backend/init.lua")
    local half = full:sub(1, math.floor(#full / 2))
    assertTrue(load(half) == nil, "截断样本应为语法错误（测试前提）")

    local out, lines = makeOut()
    local shell = makeShell({
        baseUrl = DEFAULT_URL,
        failOn = appDir .. "/backend/devices.lua",        -- 下载失败：文件缺失
        truncateOn = "backend/init.lua",                   -- 截断：语法自检失败
        emptyOn = "backend/alerts.lua",                    -- 空文件：size=0 校验失败
    })
    local Installer = newInstaller()
    local ok, err, summary = Installer.run({
        baseUrl = DEFAULT_URL,
        env = {shell = shell, loadfile = mockLoadfile, out = out},
    })
    assertEq(ok, false, "存在失败时返回 false")
    assertTrue(type(err) == "string" and err:find("失败", 1, true) ~= nil, "错误信息: " .. tostring(err))
    assertTrue(type(summary) == "table", "失败也返回 summary")
    assertEq(summary.ok, 19, "19 个成功")
    assertEq(#summary.fail, 3, "3 项失败")
    local joined = table.concat(lines, "\n")
    assertTrue(joined:find("FAIL", 1, true) ~= nil, "输出 FAIL")
    assertTrue(joined:find("以下文件失败", 1, true) ~= nil, "输出失败汇总")
    -- 三类失败原因都被记录
    local failText = table.concat(summary.fail, "\n")
    assertTrue(failText:find("backend/devices.lua", 1, true) ~= nil, "缺失文件计入 fail")
    assertTrue(failText:find("backend/init.lua", 1, true) ~= nil, "截断文件计入 fail")
    assertTrue(failText:find("语法", 1, true) ~= nil, "截断原因含语法自检")
    assertTrue(failText:find("backend/alerts.lua", 1, true) ~= nil, "空文件计入 fail")
    assertTrue(failText:find("size=0", 1, true) ~= nil, "空文件原因")
    assertTrue(joined:find("完成: 成功 19/22，失败 3", 1, true) ~= nil, "完成统计含失败数")

    -- 未崩且其余文件正常写入，start.lua 仍生成并可解析
    assertEq(mock.state.files[appDir .. "/backend/devices.lua"], nil, "失败文件未残留")
    assertTrue(mock.state.files[appDir .. "/main.lua"] ~= nil, "其它文件仍写入")
    assertTrue(mock.state.files[appDir .. "/frontend/pages/alerts.lua"] ~= nil, "其它前端文件仍写入")
    assertTrue(mock.state.files[appDir .. "/start.lua"] ~= nil, "start.lua 仍生成")
    assertTrue(mockLoadfile(appDir .. "/start.lua") ~= nil, "start.lua 仍可解析")
    -- 截断文件确实留在磁盘（语法自检只报告不删除）
    local trunc = mock.state.files[appDir .. "/backend/init.lua"]
    assertTrue(trunc ~= nil and #trunc == #half, "截断文件被识别并计入 fail")

    -- 全部失败也不崩
    mock.install({})
    addInternet()
    local outAll, linesAll = makeOut()
    local shellAll = {}
    shellAll.getWorkingDirectory = function() return "/home" end
    shellAll.execute = function() return false end
    local okA, errA, sumA = Installer.run({
        baseUrl = DEFAULT_URL,
        env = {shell = shellAll, loadfile = mockLoadfile, out = outAll},
    })
    assertEq(okA, false)
    assertEq(sumA.ok, 0)
    assertEq(#sumA.fail, 22, "22 个文件全部失败")
    assertTrue(table.concat(linesAll, "\n"):find("完成: 成功 0/22", 1, true) ~= nil)
end

local function testNoInternet()
    mock.install({}) -- 不添加 internet 卡
    local out, lines = makeOut()
    local shell = makeShell({baseUrl = DEFAULT_URL})
    local Installer = newInstaller()
    local ok, err, summary = Installer.run({
        baseUrl = DEFAULT_URL,
        env = {shell = shell, loadfile = mockLoadfile, out = out},
    })
    assertEq(ok, false, "无因特网卡应失败")
    assertTrue(tostring(err):find("因特网", 1, true) ~= nil, "提示因特网卡: " .. tostring(err))
    assertEq(summary, nil)
    local joined = table.concat(lines, "\n")
    assertTrue(joined:find("因特网", 1, true) ~= nil, "输出因特网卡提示")
    assertEq(mock.state.files["/home/elevator_control/main.lua"], nil, "未写任何文件")
    assertTrue(shell.lastCommand == nil, "未执行 wget")
end

local function testRobustErrors()
    local Installer = newInstaller()
    -- 缺少 shell/filesystem 等注入或环境损坏时不 throw，返回 false
    mock.install({})
    addInternet()
    local out = makeOut()
    local ok, err = Installer.run({env = {shell = nil, loadfile = mockLoadfile, out = out}})
    -- mock 下 require("shell") 会失败 → 缺少 shell 库
    assertEq(ok, false, "缺少 shell 时失败不崩")
    assertTrue(type(err) == "string", "返回错误说明")

    -- shell.execute 抛错也不崩
    mock.install({})
    addInternet()
    local out2 = makeOut()
    local shell = {
        getWorkingDirectory = function() return "/home" end,
        execute = function() error("shell 执行异常") end,
    }
    local ok2, err2, sum2 = Installer.run({
        baseUrl = DEFAULT_URL,
        env = {shell = shell, loadfile = mockLoadfile, out = out2},
    })
    assertEq(ok2, false)
    assertEq(sum2.ok, 0)
    assertEq(#sum2.fail, 22)

    -- out 回调抛错也会被 xpcall 包裹，返回错误不崩
    mock.install({})
    addInternet()
    local shell3 = makeShell({baseUrl = DEFAULT_URL})
    local ok3, err3 = Installer.run({
        baseUrl = DEFAULT_URL,
        env = {shell = shell3, loadfile = mockLoadfile, out = function() error("out 异常") end},
    })
    assertEq(ok3, false)
    assertTrue(type(err3) == "string")
end

function M.run()
    print("== SpaceElevatorControl-v2 安装器测试 ==")
    test("正常安装：22 文件 + start.lua + 目录 + 语法自检 + 提示输出", testNormalInstall)
    test("base_url 覆盖与默认值（命令行/参数/归一化）", testBaseUrlOverride)
    test("下载失败/截断/空文件：报告 fail 不崩", testFailureReport)
    test("无因特网卡：友好失败不崩", testNoInternet)
    test("环境异常（缺库/execute 抛错/out 抛错）不崩", testRobustErrors)
    print(string.format("结果: %d 通过, %d 失败", passed, failed))
    if failed > 0 then
        local msg = {"安装器测试失败 " .. failed .. " 项:"}
        for _, f in ipairs(failures) do msg[#msg + 1] = f end
        error(table.concat(msg, "\n"), 0)
    end
    return true
end

-- 直接运行本文件（非 require）时自动执行
local moduleName = ...
if type(moduleName) ~= "string" then
    M.run()
end

return M
