-- config.lua
-- 全局配置与常量定义
local sides = require("sides")

local CONFIG = {
    CHECK_INTERVAL = 10,          -- 调度检查间隔（秒）
    SWITCH_MARGIN = 0.8,          -- 防抖：当前目标未达标时，新目标 ratio 低于当前*此值才切换
    STOP_TIMEOUT = 30,            -- 停机等待上限（秒），超时恢复原运行状态
    RESCAN_INTERVAL = 300,        -- 设备重扫间隔（秒）
    PERSIST_SAVE_INTERVAL = 30,   -- 历史存档最小间隔（秒）
    SAMPLE_INTERVAL = 120,        -- 图表采样间隔（秒）
    MAX_HISTORY_POINTS = 30,
    STOCK_TTL = 15.0,             -- 库存缓存有效期（秒）
    STOCK_QUERY_INTERVAL = 10.0,  -- 真正查询组件的间隔（秒）
    PUMP_BATCH = 64,              -- 钻机批处理，nil 关闭自动设置
    PLASMA_LEVEL = 5,             -- 矿机等离子等级（氦等1，钚等5），nil 关闭自动超频
    SIDE_DRONE = sides.down,      -- 无人机末影箱方向
    SIDE_INPUT = sides.up,        -- 矿机输入总线方向
    SYSTEM_RUNNING = false,       -- 运行时状态（不持久化，启动默认停止）
}

local CONST = {
    DRONE_ITEM = "gtnhintergalactic:item.MiningDrone",
    PUMP_SLOTS = {0, 2, 4, 6},    -- 泵模块配方槽位（setParameters 索引）
    REPORT_CONST = {
        HOUR_INTERVAL = 600,      -- 10分钟一个采样点
        MAX_HOUR_POINTS = 144,    -- 共覆盖近24小时
        DAY_INTERVAL = 21600,     -- 6小时一个采样点
        MAX_DAY_POINTS = 28       -- 共覆盖近7天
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

-- 矿机超频系数（与旧脚本一致）
function CONFIG.minerOC()
    if not CONFIG.PLASMA_LEVEL then return nil end
    return 2.12 - 0.194 * CONFIG.PLASMA_LEVEL
end

return { CONFIG = CONFIG, CONST = CONST }
