-- main.lua
-- 太空电梯总控入口
local srcPath = (debug.getinfo(1, "S").source or ""):gsub("^@", "")
local appDir = srcPath:match("^(.*)[/\\][^/\\]*$") or ""
if appDir ~= "" then
    package.path = appDir .. "/?.lua;" .. appDir .. "/?/init.lua;" .. package.path
end

local computer = require("computer")
local event = require("event")
local cfgModule = require("config")
local CONFIG = cfgModule.CONFIG
local UI = require("ui_config")
local stock = require("stock")
local hardware = require("hardware")
local targets = require("targets")
local scheduler = require("scheduler")
local report = require("report")
local persistence = require("persistence")
local ui_draw = require("ui_draw")
local interaction = require("interaction")

local function saveConfig()
    local ok, err = persistence.saveConfig(targets.serialize())
    if not ok then UI.appendLog("[错误] 配置保存失败: " .. tostring(err)) end
end

local function saveHistory()
    local ok, err = persistence.saveHistory(report.collectSaveData())
    if not ok then UI.appendLog("[错误] 历史保存失败: " .. tostring(err)) end
end

local function mainLoop()
    UI.lastTick = computer.uptime()
    UI._lastPersistSave = 0
    UI._lastStockQuery = 0
    while true do
        local eventName, _, arg1, arg2 = event.pull(1)
        if eventName == "touch" then
            interaction.handleClick(arg1, arg2)
        elseif eventName == "key_down" then
            interaction.onKey(arg1, arg2)
        elseif eventName == "interrupted" then
            scheduler.stop()
            saveConfig()
            saveHistory()
            UI.gpu.setBackground(0x000000)
            UI.gpu.setForeground(0xffffff)
            UI.gpu.fill(1, 1, UI.W, UI.H, " ")
            UI.gpu.set(1, 1, "系统已退出，配置与历史数据已保存")
            return
        end

        -- 图表详情 20 秒自动返回总览
        if UI.currentTab == "overview" and UI.chartMode == "detail"
            and computer.uptime() - UI.detailSwitchTime >= 20 then
            UI.chartMode = "overview"
            UI.currentDetailKey = nil
        end

        local now = computer.uptime()
        if now - UI.lastTick >= CONFIG.CHECK_INTERVAL then
            UI.lastTick = now
            local ok, err = pcall(function()
                if now - UI._lastStockQuery >= CONFIG.STOCK_QUERY_INTERVAL then
                    UI._lastStockQuery = now
                    stock.prefetchFluids()
                end
                hardware.rescanIfDue()
                local logs = targets.reconcile(targets.scanME(hardware.getMaintainers()))
                if #logs > 0 then
                    for _, m in ipairs(logs) do UI.appendLog(m) end
                    saveConfig()
                end
                scheduler.tick()
                report.sampleFluidHistory()
                report.aggregateReportData()
                if now - UI._lastPersistSave >= CONFIG.PERSIST_SAVE_INTERVAL then
                    UI._lastPersistSave = now
                    saveHistory()
                end
            end)
            if not ok then UI.appendLog("[错误] 运行异常: " .. tostring(err)) end
        end
        ui_draw.renderAll()
    end
end

local function main()
    local maxW, maxH = UI.gpu.maxResolution()
    UI.gpu.setResolution(math.min(maxW, 160), math.min(maxH, 50))
    ui_draw.calculateLayout()
    if UI.W < 100 or UI.H < 30 then
        UI.appendLog("[警告] 分辨率过低（建议T3显卡+屏幕 160x50），布局可能显示不全")
    end

    local stockOk, stockMsg = stock.initialize()
    UI.appendLog(stockMsg)
    local scan = hardware.scan()
    UI.appendLog(string.format("[扫描] 泵%d 矿机%d 转运器%d 维护器%d",
        scan.pumps, scan.miners, scan.transposers, scan.maintainers))
    if scan.pumps == 0 and scan.miners == 0 then
        UI.appendLog("[警告] 未检测到泵/矿机模块，请检查适配器连接")
    end
    hardware.setPumpBatch(CONFIG.PUMP_BATCH)
    hardware.setMinerOC(CONFIG.minerOC())

    -- 加载持久化目标配置，再与 ME 对账
    local saved = persistence.loadConfig()
    if saved then
        targets.load(saved)
        UI.appendLog("[系统] 已加载目标配置 " .. #targets.list() .. " 个")
    end
    local logs = targets.reconcile(targets.scanME(hardware.getMaintainers()))
    for _, m in ipairs(logs) do UI.appendLog(m) end
    saveConfig()

    -- 加载历史数据
    local history = persistence.loadHistory()
    if history then
        report.applyLoadData(history)
        UI.appendLog("[系统] 历史数据已恢复")
    else
        report.initTimeBase()
    end
    stock.prefetchFluids()
    scheduler.updateRatios()
    report.sampleFluidHistory(true)

    UI.appendLog("[系统] 太空电梯总控加载完成")
    UI.appendLog("[提示] 点击【启动系统】开始自动调度")
    UI.appendLog("[提示] 【目标设置】页可添加/编辑目标，ME目标自动发现")
    ui_draw.renderAll(true)
    mainLoop()
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
    UI.gpu.setBackground(0x000000)
    UI.gpu.setForeground(0xff0000)
    UI.gpu.fill(1, 1, UI.W, UI.H, " ")
    UI.gpu.set(1, 1, "程序崩溃: " .. tostring(err))
end
