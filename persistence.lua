-- persistence.lua
-- 双文件原子持久化：目标配置（GUI 改动即存）+ 历史数据（限频存）
local serialization = require("serialization")
local filesystem = require("filesystem")
local computer = require("computer")

local persistence = {}

local CONFIG_FILE = "/elevator_config.dat"
local HISTORY_FILE = "/elevator_history.dat"

-- 先写临时文件再替换正式存档，避免写入中断损坏存档
local function atomicWrite(path, data)
    local ok, err = pcall(function()
        local tmp = path .. ".tmp"
        local f = io.open(tmp, "w")
        if not f then error("无法打开临时文件 " .. tmp) end
        f:write(serialization.serialize(data))
        f:close()
        if filesystem.exists(path) then filesystem.remove(path) end
        local renamed, renameErr = filesystem.rename(tmp, path)
        if not renamed then error("存档替换失败: " .. tostring(renameErr)) end
    end)
    return ok, err
end

local function readfile(path)
    if not filesystem.exists(path) then return nil end
    local ok, data = pcall(function()
        local f = io.open(path, "r")
        if not f then return nil end
        local content = f:read("*a")
        f:close()
        return serialization.unserialize(content)
    end)
    if ok and type(data) == "table" then return data end
    return nil
end

function persistence.saveConfig(data)
    return atomicWrite(CONFIG_FILE, { version = 1, targets = data })
end

function persistence.loadConfig()
    local data = readfile(CONFIG_FILE)
    if data and type(data.targets) == "table" then return data.targets end
    return nil
end

function persistence.saveHistory(data)
    data.saveUptime = computer.uptime()
    return atomicWrite(HISTORY_FILE, data)
end

-- 加载历史并平移时间轴：各序列统一以"最新点对齐到现在"为基准
function persistence.loadHistory()
    local data = readfile(HISTORY_FILE)
    if not data then return nil end
    local now = computer.uptime()

    local function shiftSeries(series, maxPoints)
        if type(series) ~= "table" or #series == 0 then return nil end
        while #series > maxPoints do table.remove(series, 1) end
        local offset = now - series[#series].time
        for i = 1, #series do series[i].time = series[i].time + offset end
        return now
    end

    data.lastSampleTime = shiftSeries(data.historyData, data.maxHistoryPoints or 30) or now
    data.lastHourAggTime = shiftSeries(data.hourData, data.maxHourPoints or 144) or now
    data.lastDayAggTime = shiftSeries(data.dayData, data.maxDayPoints or 28) or now
    return data
end

return persistence
