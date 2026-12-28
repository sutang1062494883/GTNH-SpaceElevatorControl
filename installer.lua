-- installer.lua
-- OpenComputers 安装器：从 BASE_URL 拉取 v2 运行时文件（22 个）到 elevator_control/，
-- 逐个校验文件存在/非空并做 Lua 语法自检，生成 start.lua 启动器。
-- 用法：installer [base_url]   （默认 BASE_URL 见下）
local unpack = table.unpack or unpack

local M = {}

local DEFAULT_BASE_URL = "https://raw.githubusercontent.com/sutang1062494883/GTNH-SpaceElevatorControl/master/"
M.DEFAULT_BASE_URL = DEFAULT_BASE_URL

-- v2 运行时文件清单（22 个；不含 tests/mock/tools/contract）
M.RUNTIME_FILES = {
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

M.REQUIRED_DIRS = {"backend", "frontend", "frontend/pages"}

local function normalizeBaseUrl(url)
    url = tostring(url or DEFAULT_BASE_URL)
    if url == "" then url = DEFAULT_BASE_URL end
    if url:sub(-1) ~= "/" then url = url .. "/" end
    return url
end
M.normalizeBaseUrl = normalizeBaseUrl

-- 从命令行参数（shell 传入的 varargs 或全局 arg）取第一个非选项参数作为 base_url
function M.parseBaseUrl(args)
    if type(args) ~= "table" then return nil end
    for i = 1, #args do
        local a = tostring(args[i] or "")
        if a ~= "" and a:sub(1, 1) ~= "-" then
            return a
        end
    end
    return nil
end

local function buildLauncher(appDir)
    local lines = {
        "-- start.lua: 由 installer.lua 生成（太空电梯总控 v2 启动器）",
        "local appDir = " .. string.format("%q", appDir),
        "package.path = appDir .. \"/?.lua;\" .. appDir .. \"/?/init.lua;\"",
        "    .. appDir .. \"/backend/?.lua;\" .. appDir .. \"/frontend/?.lua;\"",
        "    .. package.path",
        "local fn, err = loadfile(appDir .. \"/main.lua\")",
        "if not fn then error(err) end",
        "fn()",
        "",
    }
    return table.concat(lines, "\n")
end

local function runInternal(opts, ctx)
    local component = ctx.component
    local fs = ctx.filesystem
    local shell = ctx.shell
    local loadfileFn = ctx.loadfile
    local out = ctx.out
    local baseUrl = normalizeBaseUrl(opts.baseUrl or ctx.baseUrl or DEFAULT_BASE_URL)

    local function say(text) out(tostring(text)) end

    if not component or type(component.isAvailable) ~= "function" then
        say("[错误] 缺少 component 库，无法检测因特网卡。")
        return false, "缺少 component 库", nil
    end
    local okAvail, hasNet = pcall(component.isAvailable, "internet")
    if not okAvail or not hasNet then
        say("[错误] 未检测到因特网卡(Internet Card)，请先安装后再运行安装器。")
        return false, "未检测到因特网卡(Internet Card)，请先安装。", nil
    end
    if not fs or not shell then
        say("[错误] 缺少 filesystem/shell 库，无法安装。")
        return false, "缺少 filesystem/shell 库", nil
    end

    -- 递归创建目录（逐级 ensure）
    local function ensureDir(dir)
        dir = tostring(dir):gsub("//+", "/")
        if dir == "" or dir == "/" then return true, nil end
        local cur = (dir:sub(1, 1) == "/") and "/" or ""
        for part in dir:gmatch("[^/]+") do
            if cur == "" or cur == "/" then
                cur = cur .. part
            else
                cur = cur .. "/" .. part
            end
            local okE, ex = pcall(fs.exists, cur)
            if not (okE and ex) then
                local okM, mres, merr = pcall(fs.makeDirectory, cur)
                if not okM then
                    local okE2, ex2 = pcall(fs.exists, cur)
                    if not (okE2 and ex2) then
                        return false, "无法创建目录 " .. cur .. ": " .. tostring(mres)
                    end
                else
                    local okE2, ex2 = pcall(fs.exists, cur)
                    if not (okE2 and ex2) then
                        return false, "无法创建目录 " .. cur .. ": " .. tostring(merr or mres)
                    end
                end
            end
        end
        return true, nil
    end

    -- wget 并校验：文件存在且 size > 0
    local function wget(url, dest)
        local okEx, ex = pcall(fs.exists, dest)
        if okEx and ex then pcall(fs.remove, dest) end
        local okExec, rc = pcall(shell.execute, "wget " .. url .. " " .. dest)
        local okE, exists = pcall(fs.exists, dest)
        if not okE or not exists then
            return false, "wget 未生成文件（shell.execute 返回 " .. tostring(rc) .. "）"
        end
        local okS, size = pcall(fs.size, dest)
        size = tonumber(size) or 0
        if not okExec or size <= 0 then
            return false, "文件为空或命令失败（size=" .. tostring(size) .. "，rc=" .. tostring(rc) .. "）"
        end
        return true, size
    end

    -- Lua 语法自检（捕获截断/损坏）
    local function checkLuaSyntax(path)
        local okC, fn, err = pcall(loadfileFn, path)
        if not okC then return false, "语法自检异常: " .. tostring(fn) end
        if not fn then return false, "语法自检失败: " .. tostring(err) end
        return true, nil
    end

    local function writeText(path, text)
        local okO, handle, oerr = pcall(fs.open, path, "w")
        if not okO or not handle then
            return false, "无法打开 " .. path .. ": " .. tostring(oerr)
        end
        local okW, werr = false, nil
        if type(fs.write) == "function" then
            local okCall, res, reason = pcall(fs.write, handle, text)
            pcall(fs.close, handle)
            if not okCall then
                werr = res
            elseif res == nil or res == false then
                werr = reason or res or "write failed"
            else
                okW = true
            end
        elseif type(handle) == "table" and type(handle.write) == "function" then
            local okCall, res, reason = pcall(handle.write, handle, text)
            if type(handle.close) == "function" then pcall(handle.close, handle) end
            if not okCall then
                werr = res
            elseif res == nil or res == false then
                werr = reason or res or "write failed"
            else
                okW = true
            end
        else
            pcall(fs.close, handle)
            werr = "无写入方法"
        end
        if not okW then return false, "写入失败: " .. tostring(werr) end
        return true, nil
    end

    local okCwd, cwdRes = pcall(shell.getWorkingDirectory)
    local cwd = (okCwd and type(cwdRes) == "string" and cwdRes ~= "") and cwdRes or "/"
    local appDir = (cwd .. "/elevator_control"):gsub("//+", "/")
    local total = #M.RUNTIME_FILES

    say("== 太空电梯总控 v2 安装器 ==")
    say("源地址: " .. baseUrl)
    say("提示: 需先把 v2 目录树 push 到该地址，或传入自定义 base_url（用法: installer [base_url]）。")
    say("目标目录: " .. appDir)
    say("文件数: " .. tostring(total) .. "（另生成 start.lua 启动器）")
    say("")

    local okDir, dirErr = ensureDir(appDir)
    if not okDir then
        say("[错误] " .. tostring(dirErr))
        return false, dirErr, nil
    end
    for _, rel in ipairs(M.REQUIRED_DIRS) do
        local okD, derr = ensureDir(appDir .. "/" .. rel)
        if not okD then
            say("[错误] " .. tostring(derr))
            return false, derr, nil
        end
    end

    local okCount, fail = 0, {}
    for i, name in ipairs(M.RUNTIME_FILES) do
        local url = baseUrl .. name
        local dest = appDir .. "/" .. name
        local okW, info = wget(url, dest)
        local status, detail
        if okW then
            local okSyn, synErr = true, nil
            if name:sub(-4) == ".lua" then
                okSyn, synErr = checkLuaSyntax(dest)
            end
            if okSyn then
                okCount = okCount + 1
                status, detail = "OK", string.format("(%d bytes)", tonumber(info) or 0)
            else
                status, detail = "FAIL", tostring(synErr)
            end
        else
            status, detail = "FAIL", tostring(info)
        end
        say(string.format("[%2d/%2d] %-28s %s  %s", i, total, name, status, detail))
        if status == "FAIL" then
            fail[#fail + 1] = name .. " -> " .. tostring(detail)
        end
    end

    -- 生成 start.lua 启动器并校验
    local launcherPath = appDir .. "/start.lua"
    local okLaunch, lerr = writeText(launcherPath, buildLauncher(appDir))
    if okLaunch then
        local okSyn, synErr = checkLuaSyntax(launcherPath)
        if not okSyn then
            okLaunch = false
            lerr = synErr
        end
    end
    if okLaunch then
        say("[启动器] start.lua 已生成并校验通过")
    else
        fail[#fail + 1] = "start.lua -> " .. tostring(lerr)
        say("[启动器] start.lua 失败: " .. tostring(lerr))
    end

    local summary = {ok = okCount, fail = fail, appDir = appDir, launcher = launcherPath, baseUrl = baseUrl}
    say("")
    say(string.format("完成: 成功 %d/%d，失败 %d", okCount, total, #fail))
    if #fail > 0 then
        say("以下文件失败:")
        for _, m in ipairs(fail) do say("  - " .. m) end
        return false, string.format("安装未完全成功（%d 项失败）。请确认 v2 目录树已 push 到源地址，或传入正确的 base_url。", #fail), summary
    end

    say("")
    say("启动:  elevator_control/start")
    say("自启:  把  loadfile(\"" .. appDir .. "/main.lua\")()  写入 /autorun.lua")
    return true, nil, summary
end

-- 运行安装器；返回 ok, err, summary
-- opts: {baseUrl=string}；opts.env 可注入 {component, filesystem, shell, loadfile, out, baseUrl}（便于 headless 测试）
function M.run(opts)
    opts = opts or {}
    local env = opts.env or {}
    local ctx = {
        component = env.component,
        filesystem = env.filesystem,
        shell = env.shell,
        loadfile = env.loadfile,
        out = env.out,
        baseUrl = env.baseUrl,
    }
    if ctx.component == nil then
        local ok, m = pcall(require, "component")
        if ok then ctx.component = m end
    end
    if ctx.filesystem == nil then
        local ok, m = pcall(require, "filesystem")
        if ok then ctx.filesystem = m end
    end
    if ctx.shell == nil then
        local ok, m = pcall(require, "shell")
        if ok then ctx.shell = m end
    end
    if ctx.loadfile == nil then ctx.loadfile = loadfile end
    if ctx.out == nil then ctx.out = print end

    local okWrap, res1, res2, res3 = xpcall(function()
        return runInternal(opts, ctx)
    end, debug.traceback)
    if not okWrap then
        local msg = tostring(res1)
        pcall(ctx.out, "\n[安装出错]\n" .. msg)
        return false, msg, nil
    end
    return res1, res2, res3
end

local function collectCliArgs(...)
    local args = {}
    local n = select("#", ...)
    for i = 1, n do args[#args + 1] = select(i, ...) end
    if #args == 0 and type(arg) == "table" then
        -- 部分环境通过全局 arg 传参（arg[0] 为脚本名）
        local startI = (arg[0] ~= nil) and 1 or 0
        for i = startI, #arg do args[#args + 1] = arg[i] end
    end
    return args
end

local cliArgs = collectCliArgs(...)

if not _G.ELEVATOR_NO_AUTORUN then
    local ok, err = xpcall(function()
        local baseUrl = M.parseBaseUrl(cliArgs) or DEFAULT_BASE_URL
        M.run({baseUrl = baseUrl})
    end, debug.traceback)
    if not ok then
        print("\n[安装出错]\n" .. tostring(err))
    end
end

return M
