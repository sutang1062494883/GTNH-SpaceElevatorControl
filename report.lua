-- report.lua
-- 历史采样与定时快照（近24小时：10分钟粒度；近7天：6小时粒度）
-- 数据按目标 key 索引，目标增减不影响旧数据
local computer = require("computer")
local cfgModule = require("config")
local CONFIG = cfgModule.CONFIG
local CONST = cfgModule.CONST
local targets = require("targets")
local stock = require("stock")
local UI = require("ui_config")

local report = {}

function report.sampleFluidHistory(force)
    local now = computer.uptime()
    if not force and now - UI.lastSampleTime < CONFIG.SAMPLE_INTERVAL then return end
    UI.lastSampleTime = now
    local sample = { time = now, values = {} }
    for _, t in ipairs(targets.list()) do
        sample.values[t.key] = stock.get(t)
    end
    table.insert(UI.historyData, sample)
    while #UI.historyData > CONFIG.MAX_HISTORY_POINTS do
        table.remove(UI.historyData, 1)
    end
end

function report.aggregateReportData()
    local now = computer.uptime()
    local const = CONST.REPORT_CONST
    if now - UI.lastHourAggTime >= const.HOUR_INTERVAL then
        UI.lastHourAggTime = now
        local snap = { time = now, values = {} }
        if #UI.historyData > 0 then
            local latest = UI.historyData[#UI.historyData]
            for k, v in pairs(latest.values) do snap.values[k] = v end
        end
        table.insert(UI.hourData, snap)
        while #UI.hourData > const.MAX_HOUR_POINTS do table.remove(UI.hourData, 1) end
    end
    if now - UI.lastDayAggTime >= const.DAY_INTERVAL then
        UI.lastDayAggTime = now
        local snap = { time = now, values = {} }
        if #UI.hourData > 0 then
            local latest = UI.hourData[#UI.hourData]
            for k, v in pairs(latest.values) do snap.values[k] = v end
        end
        table.insert(UI.dayData, snap)
        while #UI.dayData > const.MAX_DAY_POINTS do table.remove(UI.dayData, 1) end
    end
end

function report.initTimeBase()
    UI.lastSampleTime = computer.uptime()
    UI.lastHourAggTime = computer.uptime()
    UI.lastDayAggTime = computer.uptime()
end

-- 收集历史存档数据
function report.collectSaveData()
    return {
        historyData = UI.historyData,
        hourData = UI.hourData,
        dayData = UI.dayData,
        maxHistoryPoints = CONFIG.MAX_HISTORY_POINTS,
        maxHourPoints = CONST.REPORT_CONST.MAX_HOUR_POINTS,
        maxDayPoints = CONST.REPORT_CONST.MAX_DAY_POINTS,
    }
end

function report.applyLoadData(data)
    UI.historyData = data.historyData or {}
    UI.hourData = data.hourData or {}
    UI.dayData = data.dayData or {}
    UI.lastSampleTime = data.lastSampleTime or computer.uptime()
    UI.lastHourAggTime = data.lastHourAggTime or computer.uptime()
    UI.lastDayAggTime = data.lastDayAggTime or computer.uptime()
end

return report
