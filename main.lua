-- main.lua
-- 太空电梯总控 v2 入口：装配后端/前端，事件循环，tick 与限频渲染。
-- 循环每轮调用 b.tick(now)（后端内部按各子系统间隔门控），渲染限频 ~4fps 或脏时。
-- 每个事件 handler 独立 xpcall；异常计数 + 告警后循环继续；interrupted 时保存并退出。
local unpack = table.unpack or unpack

local srcPath = (debug.getinfo(1, "S") and debug.getinfo(1, "S").source or ""):gsub("^@", "")
local appDir = srcPath:match("^(.*)[/\\][^/\\]*$") or ""
if appDir ~= "" then
    package.path = appDir .. "/?.lua;" .. appDir .. "/?/init.lua;"
        .. appDir .. "/backend/?.lua;" .. appDir .. "/frontend/?.lua;"
        .. package.path
end

local cfg = require("config")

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
    local ok, fe = pcall(require, "frontend")
    if ok and type(fe) == "table" and type(fe.new) == "function" then return fe end
    return nil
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
    env = env or makeEnv()
    opts = opts or {}
    local computer = env.computer
    local event = env.event
    local Backend = require("backend")

    local b = Backend.new(env)
    local bootOk, bootErr = pcall(b.boot)
    if not bootOk then
        b.noteTickError("boot 异常: " .. tostring(bootErr))
    end

    local gpu = nil
    do
        local okG, g = pcall(function() return env.component and env.component.gpu end)
        if okG then gpu = g end
    end

    local f = nil
    local frontend = loadFrontend(opts)
    if frontend then
        local okF, errF = pcall(function()
            f = frontend.new(gpu, b, env)
            if f and f.init then f.init() end
        end)
        if not okF then
            b.noteRenderError("前端初始化失败: " .. tostring(errF))
            f = nil
        end
    else
        b.log("[警告] 前端模块不可用，以无头模式运行")
    end

    local PULL_TIMEOUT = tonumber(opts.pullTimeout) or 0.5
    local RENDER_INTERVAL = tonumber(opts.renderInterval) or 0.25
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
        local ok, err = pcall(function()
            local snap = b.snapshot()
            f.render(snap)
        end)
        if not ok then
            b.noteRenderError(tostring(err))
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
            local r = cfg.pack(pcall(event.pull, PULL_TIMEOUT))
            if r[1] then
                gotName, a1, a2, a3 = r[2], r[3], r[4], r[5]
            else
                b.noteTickError("event.pull 异常: " .. tostring(r[2]))
            end
        end

        if gotName == "touch" then
            if f and f.touch then safeCall(function() f.touch(a1, a2) end) end
            dirty = true
        elseif gotName == "key_down" then
            if f and f.key then safeCall(function() f.key(a2, a3) end) end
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

        if f and (dirty or (now - lastRender) >= RENDER_INTERVAL) then
            tryRender()
            lastRender = now
            dirty = false
        end
    end

    pcall(b.shutdown)
    if f and f.shutdown then pcall(f.shutdown, f) end
    showExitMessage(gpu)

    return {backend = b, frontend = f, reason = stopReason or "unknown", loops = loops}
end

if not _G.ELEVATOR_NO_AUTORUN then
    local ok, err = xpcall(function() M.run() end, debug.traceback)
    if not ok then
        pcall(function()
            local component = require("component")
            local gpu = component.gpu
            if not gpu then return end
            gpu.setActiveBuffer(0)
            gpu.setBackground(0x000000)
            gpu.setForeground(0xFF0000)
            local w, h = gpu.getResolution()
            w = tonumber(w) or 80
            h = tonumber(h) or 25
            gpu.fill(1, 1, w, h, " ")
            gpu.set(1, 1, "程序崩溃: " .. tostring(err))
        end)
    end
end

return M
