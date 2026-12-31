-- main.lua
-- 太空电梯总控：输入和后端调度优先，空闲时分批预绘制。
-- 每个事件 handler 独立 xpcall；异常计数 + 告警后循环继续；interrupted 时保存并退出。
local autorun = not _G.ELEVATOR_NO_AUTORUN
local traceback = debug and debug.traceback or tostring
local prefix = "[Elevator] "
local function progress(stage)
    if autorun then pcall(print, prefix .. stage) end
end

local info = debug and debug.getinfo and debug.getinfo(1, "S")
local source = (info and info.source or ""):gsub("^@", "")
local appDir = source:match("^(.*)[/\\][^/\\]*$")
local launch = ...
if type(launch) == "table" and launch.appDir then
    appDir = launch.appDir
elseif not appDir and autorun then
    local ok, shell = pcall(require, "shell")
    if ok then
        local path = shell.getRunningProgram and shell.getRunningProgram() or ""
        appDir = path:match("^(.*)/main%.lua$") or shell.getWorkingDirectory()
    end
end
local originalPath = package.path
appDir = appDir or "."
local paths = appDir .. "/?.lua;" .. appDir .. "/?/init.lua;"
    .. appDir .. "/backend/?.lua;" .. appDir .. "/frontend/?.lua;"
if package.path:sub(1, #paths) ~= paths then package.path = paths .. package.path end

local M = {}

local function makeEnv()
    local env = {}
    local function safeRequire(name)
        local ok, mod = pcall(require, name)
        if ok then return mod end
        return nil
    end
    env.component = safeRequire("component")
    env.event = safeRequire("event")
    env.computer = safeRequire("computer")
    env.filesystem = safeRequire("filesystem")
    env.sides = safeRequire("sides")
    env.unicode = safeRequire("unicode")
    return env
end
M.makeEnv = makeEnv

local function loadFrontend(opts)
    if opts and opts.headless then return nil end
    if opts and opts.frontend then return opts.frontend end
    local fe = require("frontend")
    assert(type(fe) == "table" and type(fe.new) == "function", "frontend/init.lua 无效")
    return fe
end

local function showExitMessage(gpu)
    if not gpu then return end
    pcall(function()
        gpu.setActiveBuffer(0)
        gpu.setBackground(0x000000)
        gpu.setForeground(0xFFFFFF)
        local w, h = gpu.getResolution()
        w = tonumber(w) or 80
        h = tonumber(h) or 25
        gpu.fill(1, 1, w, h, " ")
        gpu.set(1, 1, "系统已退出：配置与历史数据已保存")
    end)
end

-- 运行主循环；返回 {backend, frontend, reason, loops}
function M.run(env, opts)
    local cfg = require("config")
    prefix = "[Elevator v" .. cfg.CONST.APP_VERSION .. "] "
    progress("main.lua")
    env = env or makeEnv()
    opts = opts or {}
    local computer = env.computer
    local event = env.event
    assert(event and event.pull, "OpenOS event.pull 不可用")
    assert(computer and computer.uptime, "OpenOS computer.uptime 不可用")
    progress("backend")
    local Backend = require("backend")
    progress("frontend")
    local frontend = loadFrontend(opts)
    local b = Backend.new(env)
    local bootOk, bootErr = b.boot(progress)
    assert(bootOk, bootErr or "后端启动失败")

    local gpu = nil
    do
        local okG, g = pcall(function() return env.component and env.component.gpu end)
        if okG then gpu = g end
    end

    local f
    if frontend then
        progress("gpu.init")
        if gpu then
            pcall(function()
                if not gpu.getScreen() then
                    local screen = env.component.screen
                    if screen then gpu.bind(screen.address) end
                end
            end)
        end
        f = frontend.new(gpu, b, env)
        local ready, reason = f.init()
        if ready == false then error(reason or "前端初始化失败") end
        if f.state and f.state.headless then progress("等待显卡或屏幕连接") end
    end

    local PULL_TIMEOUT = tonumber(opts.pullTimeout) or 0.5
    local RENDER_INTERVAL = tonumber(opts.renderInterval) or 1
    local lastInput = 0
    local maxLoops = tonumber(opts.maxLoops)
    local loops = 0
    local stopReason = nil

    local function currentTime()
        if computer and type(computer.uptime) == "function" then
            local ok, t = pcall(computer.uptime)
            if ok and tonumber(t) then return tonumber(t) end
        end
        return 0
    end

    local function handlerErr(err)
        return tostring(err)
    end

    local function tryRender()
        if not f or not f.render then return end
        local ok, result, detail = pcall(function()
            return f.render(b.snapshot(f.state))
        end)
        local err
        if not ok then err = result
        elseif result == false then err = detail or "render failed"
        elseif type(detail) == "table" then err = detail.error end
        if err then
            b.noteRenderError(tostring(err))
            if loops == 0 then
                pcall(function() gpu.setActiveBuffer(0) end)
                progress("首屏失败: " .. tostring(err))
            end
        end
    end

    local function safeCall(fn)
        local ok, err = xpcall(fn, handlerErr)
        if not ok then b.noteRenderError(tostring(err)) end
    end

    -- 首帧
    local dirty = true
    if f then
        tryRender()
        dirty = false
    end
    local lastRender = currentTime()

    while true do
        loops = loops + 1
        if maxLoops and loops > maxLoops then
            stopReason = "maxLoops"
            break
        end

        local gotName, a1, a2, a3 = nil, nil, nil, nil
        if event and type(event.pull) == "function" then
            local timeout = b.probing() and math.min(PULL_TIMEOUT, 0.15) or PULL_TIMEOUT
            if f and ((f.warming and f.warming()) or (f.sampling and f.sampling())) then timeout = math.min(timeout, 0.1) end
            local r = cfg.pack(pcall(event.pull, timeout))
            if r[1] then
                gotName, a1, a2, a3 = r[2], r[3], r[4], r[5]
            else
                b.noteTickError("event.pull 异常: " .. tostring(r[2]))
            end
        end

        if gotName == "touch" then
            if f and f.touch then safeCall(function() f.touch(a2, a3) end) end
            dirty = true
        elseif gotName == "key_down" then
            if f and f.key then safeCall(function() f.key(a2, a3) end) end
            dirty = true
        elseif gotName == "clipboard" and type(a2) == "string" then
            if f and f.paste then safeCall(function() f.paste(a2) end) end
            dirty = true
        elseif gotName == "component_added" or gotName == "component_removed" then
            local okE, errE = pcall(b.onEvent, gotName, a1, a2)
            if not okE then b.noteTickError("onEvent 异常: " .. tostring(errE)) end
            dirty = true
        elseif gotName == "interrupted" then
            stopReason = "interrupted"
            break
        end

        local now = currentTime()

        local okTick, errTick = pcall(b.tick, now)
        if not okTick then b.noteTickError("tick 异常: " .. tostring(errTick)) end

        if dirty then lastInput = now end
        if not gotName and f and f.sampling and f.sampling() then
            safeCall(function() dirty = f.sampleStep() or dirty end)
        end
        if f and (dirty or (now - lastRender) >= RENDER_INTERVAL) then
            tryRender()
            lastRender = currentTime()
            dirty = false
        elseif not gotName and f and f.idle and now - lastInput >= 1 then
            safeCall(f.idle)
        end
    end

    pcall(b.shutdown)
    if f and f.shutdown then pcall(f.shutdown, f) end
    showExitMessage(gpu)

    return {backend = b, frontend = f, reason = stopReason or "unknown", loops = loops}
end

if autorun then
    local ok, err = xpcall(function() M.run() end, traceback)
    package.path = originalPath
    if not ok then
        pcall(function() require("component").gpu.setActiveBuffer(0) end)
        error(prefix .. tostring(err), 0)
    end
end

return M
