-- config.lua
-- 共享常量、40 流体映射、可调参数与纯函数工具（后端与前端共享）
local unpack = table.unpack or unpack

-- 可调参数默认值（config.reset() 会写回 CONFIG）
local DEFAULTS = {
    CHECK_INTERVAL = 10,          -- 调度检查间隔（秒）
    SWITCH_MARGIN = 0.8,          -- 防抖：当前未达标时新目标 ratio 须 < 当前*此值
    STOP_TIMEOUT = 30,            -- 停机等待上限（秒），超时恢复原生产
    RESCAN_INTERVAL = 300,        -- 设备周期重扫间隔（秒）
    PERSIST_SAVE_INTERVAL = 30,   -- 历史存档最小间隔（秒）
    SAMPLE_INTERVAL = 120,        -- 图表采样间隔（秒）
    MAX_HISTORY_POINTS = 30,      -- 内存曲线点数上限
    STOCK_TTL = 15.0,             -- 库存缓存有效期（秒）
    STOCK_QUERY_INTERVAL = 10.0,  -- 批量预取库存间隔（秒）
    ME_SCAN_INTERVAL = 10.0,      -- ME 维护器对账间隔（秒）
    PARAM_REFRESH_INTERVAL = 30.0,-- gt_machine 参数刷新/键变化检测间隔（秒）
    STATUS_REFRESH_INTERVAL = 5.0,-- 机器运行状态刷新间隔（秒）
    DRONE_REFRESH_INTERVAL = 10.0,-- 末影箱无人机库存刷新间隔（秒）
    PUMP_BATCH = 64,              -- 泵模块批处理，nil 关闭自动设置
    PLASMA_LEVEL = 5,             -- 矿机等离子等级（氦=1，钚=5），nil 关闭自动超频
    SIDE_DRONE = 0,               -- 无人机末影箱方向（sides.down）
    SIDE_INPUT = 1,               -- 矿机输入总线方向（sides.up）
    LOGS_MAX = 30,                -- 快照日志行数上限
    ALERT_MAX = 100,              -- 告警列表上限
    MINER_OC_BASE = 2.12,         -- 矿机超频系数基础值
    MINER_OC_STEP = 0.194,        -- 矿机超频系数每级递减
}

-- 允许 config.set 修改的参数（含取值范围）
local TUNABLES = {
    CHECK_INTERVAL = {min = 1, max = 3600, nullable = false, integer = true},
    SWITCH_MARGIN = {min = 0.001, max = 1, nullable = false, integer = false},
    STOP_TIMEOUT = {min = 1, max = 3600, nullable = false, integer = false},
    PUMP_BATCH = {min = 0, max = 1000000, nullable = true, integer = true},
    PLASMA_LEVEL = {min = 0, max = 10, nullable = true, integer = false},
    SAMPLE_INTERVAL = {min = 1, max = 86400, nullable = false, integer = true},
}

local TUNABLE_ORDER = {"CHECK_INTERVAL", "SWITCH_MARGIN", "STOP_TIMEOUT", "PUMP_BATCH", "PLASMA_LEVEL", "SAMPLE_INTERVAL"}

local CONFIG = {}
local function reset()
    for k in pairs(CONFIG) do CONFIG[k] = nil end
    for k, v in pairs(DEFAULTS) do CONFIG[k] = v end
    return CONFIG
end
reset()

local CONST = {
    DRONE_ITEM = "gtnhintergalactic:item.MiningDrone",
    SEMANTICS = {"planet", "gas", "batch", "program", "oc"},
    SEMANTIC_SET = {planet = true, gas = true, batch = true, program = true, oc = true},
    PERSIST_VERSION = 2,
    CONFIG_FILE = "/elevator_config.dat",
    HISTORY_FILE = "/elevator_history.dat",
    KINDS = {"pump", "miner", "transposer", "maintainer", "me", "fluid_if", "screen"},
    REPORT_CONST = {
        HOUR_INTERVAL = 600,      -- 10 分钟一个采样点
        MAX_HOUR_POINTS = 144,    -- 共覆盖近 24 小时
        DAY_INTERVAL = 21600,     -- 6 小时一个采样点
        MAX_DAY_POINTS = 28,      -- 共覆盖近 7 天
    },
    -- 太空电梯泵流体映射表：key=流体名, label=显示名, planet=星球类型, gas=气体类型
    FLUID_DEFS = {
        {key = "liquidair",              label = "液态空气", planet = 8, gas = 2},
        {key = "helium",                 label = "氦",       planet = 5, gas = 4},
        {key = "fluorine",               label = "氟",       planet = 7, gas = 2},
        {key = "unknowwater",            label = "不明液体", planet = 8, gas = 4},
        {key = "hydrofluoricacid_gt5u",  label = "氢氟酸",   planet = 7, gas = 1},
        {key = "sulfuricacid",           label = "硫酸",     planet = 4, gas = 1},
        {key = "oil",                    label = "石油",     planet = 4, gas = 3},
        {key = "ic2distilledwater",      label = "蒸馏水",   planet = 8, gas = 5},
        {key = "chlorobenzene",          label = "氯苯",     planet = 2, gas = 1},
        {key = "helium-3",               label = "氦-3",     planet = 5, gas = 2},
        {key = "deuterium",              label = "氘",       planet = 6, gas = 1},
        {key = "tritium",                label = "氚",       planet = 6, gas = 2},
        {key = "lava",                   label = "岩浆",     planet = 3, gas = 3},
        {key = "methane",                label = "甲烷",     planet = 5, gas = 9},
        {key = "ethylene",               label = "乙烯",     planet = 6, gas = 5},
        {key = "molten.iron",            label = "熔融铁",   planet = 4, gas = 2},
        {key = "molten.copper",          label = "熔融铜",   planet = 8, gas = 3},
        {key = "molten.tin",             label = "熔融锡",   planet = 8, gas = 7},
        {key = "molten.lead",            label = "熔融铅",   planet = 4, gas = 5},
        {key = "argon",                  label = "氩",       planet = 5, gas = 7},
        {key = "radon",                  label = "氡",       planet = 8, gas = 6},
        {key = "krypton",                label = "氪",       planet = 5, gas = 8},
        {key = "xenon",                  label = "氙",       planet = 6, gas = 4},
        {key = "endergoo",               label = "末影黏浆", planet = 3, gas = 1},
        {key = "liquid_extra_heavy_oil", label = "极重油",   planet = 3, gas = 2},
        {key = "gas_natural_gas",        label = "天然气",   planet = 3, gas = 4},
        {key = "liquid_heavy_oil",       label = "重油",     planet = 4, gas = 4},
        {key = "liquid_medium_oil",      label = "原油",     planet = 4, gas = 6},
        {key = "liquid_light_oil",       label = "轻油",     planet = 4, gas = 7},
        {key = "carbondioxide",          label = "二氧化碳", planet = 4, gas = 8},
        {key = "carbonmonoxide",         label = "一氧化碳", planet = 5, gas = 1},
        {key = "saltwater",              label = "盐水",     planet = 5, gas = 3},
        {key = "liquidoxygen",           label = "液氧",     planet = 5, gas = 5},
        {key = "neon",                   label = "氖",       planet = 5, gas = 6},
        {key = "liquid_hydricsulfur",    label = "硫化氢",   planet = 5, gas = 10},
        {key = "ethane",                 label = "乙烷",     planet = 5, gas = 11},
        {key = "ammonia",                label = "氨",       planet = 6, gas = 3},
        {key = "nitrogen",               label = "氮",       planet = 7, gas = 3},
        {key = "oxygen",                 label = "氧",       planet = 7, gas = 4},
        {key = "hydrogen",               label = "氢",       planet = 8, gas = 1},
    },
}

-- ===== 纯函数工具 =====

local function pack(...)
    return {n = select("#", ...), ...}
end

-- 生产参数编码：星球/无人机等级*1000 + 气体/程序号
local function encodePara(level, code)
    return (tonumber(level) or 0) * 1000 + (tonumber(code) or 0)
end

local function decodePara(para)
    para = tonumber(para) or 0
    return math.floor(para / 1000) % 100, para % 1000
end

-- 流体名归一化：返回 cleanName（小写无 modid）, rawName（带 modid）
local function normFluid(name)
    local raw = tostring(name or "")
    if raw == "" then return "", "gregtech:" end
    if not raw:find(":", 1, true) then raw = "gregtech:" .. raw end
    local clean = raw:lower():match(":(.+)$") or raw:lower()
    return clean, raw
end

-- 矿机超频系数：2.12 - 0.194 * 等离子等级
local function minerOC(level)
    if level == nil then level = CONFIG.PLASMA_LEVEL end
    if level == nil then return nil end
    return CONFIG.MINER_OC_BASE - CONFIG.MINER_OC_STEP * tonumber(level)
end

local function formatUptime(t)
    t = math.max(0, math.floor(tonumber(t) or 0))
    local h = math.floor(t / 3600)
    local m = math.floor((t % 3600) / 60)
    local s = t % 60
    return string.format("%02d:%02d:%02d", h, m, s)
end

local function formatNumber(num)
    num = tonumber(num) or 0
    if num == 0 then return "0" end
    local str = tostring(math.floor(num))
    local sign = ""
    if str:sub(1, 1) == "-" then sign = "-"; str = str:sub(2) end
    local reversed = string.reverse(str)
    local formatted = string.gsub(reversed, "(%d%d%d)", "%1,")
    return sign .. string.reverse(formatted):gsub("^,", "")
end

local function formatShortNumber(num)
    num = tonumber(num) or 0
    if num == 0 then return "0" end
    local absNum = math.abs(num)
    if absNum >= 1e12 then return string.format("%.2fT", num / 1e12)
    elseif absNum >= 1e9 then return string.format("%.2fG", num / 1e9)
    elseif absNum >= 1e6 then return string.format("%.2fM", num / 1e6)
    elseif absNum >= 1e3 then return string.format("%.2fK", num / 1e3)
    else return tostring(math.floor(num)) end
end

local function clone(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, val in pairs(v) do
        out[clone(k)] = clone(val)
    end
    return out
end

-- 仅保留标量字段（number/string/boolean），用于把组件返回值变成纯数据
local function sanitize(t)
    local out = {}
    if type(t) ~= "table" then return out end
    for k, v in pairs(t) do
        local tv = type(v)
        if tv == "number" or tv == "string" or tv == "boolean" then
            out[k] = v
        end
    end
    return out
end

local function isValidTunable(name)
    return TUNABLES[name] ~= nil
end

-- 校验并转换可调参数值；返回 ok, valueOrErr
local function parseTunable(name, value)
    local spec = TUNABLES[name]
    if not spec then return false, "未知参数: " .. tostring(name) end
    if value == nil or value == false then
        if spec.nullable then return true, nil end
        return false, name .. " 不能为空"
    end
    local n = tonumber(value)
    if not n then return false, name .. " 必须是数字" end
    if spec.integer and math.floor(n) ~= n then
        return false, name .. " 必须是整数"
    end
    if n < spec.min or n > spec.max then
        return false, string.format("%s 超出范围 [%s, %s]", name, tostring(spec.min), tostring(spec.max))
    end
    return true, n
end

return {
    CONFIG = CONFIG,
    CONST = CONST,
    DEFAULTS = DEFAULTS,
    TUNABLES = TUNABLES,
    TUNABLE_ORDER = TUNABLE_ORDER,
    reset = reset,
    pack = pack,
    unpack = unpack,
    encodePara = encodePara,
    decodePara = decodePara,
    normFluid = normFluid,
    minerOC = minerOC,
    formatUptime = formatUptime,
    formatNumber = formatNumber,
    formatShortNumber = formatShortNumber,
    clone = clone,
    sanitize = sanitize,
    isValidTunable = isValidTunable,
    parseTunable = parseTunable,
}
