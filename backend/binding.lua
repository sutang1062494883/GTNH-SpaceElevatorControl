local cfg = require("config")
local Mining = require("mining")
local Match = require("ore_match")
local M = {}

local function validQuantity(n)
    return type(n) == "number" and n >= 0 and n <= 1e15 and n % 1 == 0
end

function M.check(item, oreKey, explicit)
    local id = Mining.index(oreKey)
    if not id then return false, "未绑定有效的开采产物" end
    local ids = Match.match({name = item.name, damage = item.damage, label = item.sampleLabel or item.label,
        oreNames = item.oreNames})
    if #ids > 0 and not Match.has(ids, id) then
        local hint = #ids == 1 and ("，应为" .. Mining.items[ids[1]][1]) or "，请选择候选矿石"
        return false, "样品与开采产物不符" .. hint
    end
    if #ids ~= 1 and not explicit then
        return false, #ids > 1 and "多个候选，请确认开采产物" or "无法自动匹配，请明确选矿"
    end
    return true
end

function M.review(t)
    if t.kind ~= "item" then return end
    local valid, why = M.check(t, t.oreKey, t.explicit)
    if valid and t.strategy and not Mining.modes[t.strategy] then valid, why = false, "采矿策略无效" end
    if valid then
        -- 迁移只检查配方本身；临时缺少无人机或算力不会把正确的旧目标永久停用。
        valid, why = Mining.validate(t.oreKey, t.batch, cfg.DEFAULTS)
    end
    if not valid or t.review then
        t.enabled, t.review = false, true
        t.reviewReason = not valid and why or "请重新核对矿石与参数"
    end
end

function M.options(item, oreKey, strategy, goal, limit, batch, explicit, settings, drones, list)
    if type(item.name) ~= "string" or #item.name > 160 or not item.name:match("^[%w_%.%-]+:[%w_%.%-/]+$") then
        return nil, "请检查物品 ID：模组名:物品名"
    end
    local damage = tonumber(item.damage or 0)
    if not validQuantity(damage) or damage > 2147483647 then return nil, "Damage 无效" end
    if not validQuantity(goal) or goal < 1 then return nil, "目标量必须是正整数" end
    if not validQuantity(limit) then return nil, "原矿上限必须是非负整数" end
    if strategy and not Mining.modes[strategy] then return nil, "请选择采矿策略" end
    local valid, why = M.check(item, oreKey, explicit)
    if not valid then return nil, why end
    if strategy then
        local plan, err = Mining.best(Mining.index(oreKey), strategy, settings, drones, list)
        if not plan then return nil, err end
        if plan.batch ~= batch then return nil, "推荐参数已改变，请刷新后重新确认" end
    end
    local ok, err = Mining.validate(oreKey, batch, settings)
    if not ok then return nil, err end
    return {batch = batch, damage = math.floor(damage), label = item.label or item.name, goal = goal,
        oreKey = oreKey, strategy = strategy, rawLimit = limit, sampleLabel = item.sampleLabel or item.label,
        oreNames = item.oreNames, explicit = explicit == true}
end

return M
