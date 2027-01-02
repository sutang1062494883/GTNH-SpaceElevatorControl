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
    if Match.direct(item, id) then return true end
    -- 新设置页明确保存的组合不受材料名限制。旧版模糊匹配仍需首次核对。
    if not explicit or item.processConfirmed ~= true then
        return false, "监控物品与开采物不同，请确认加工路线"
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

function M.options(item, oreKey, strategy, goal, limit, batch, explicit, settings, drones, list, restart)
    if type(item.name) ~= "string" or #item.name > 160 or not item.name:match("^[%w_%.%-]+:[%w_%.%-/]+$") then
        return nil, "请检查物品 ID：模组名:物品名"
    end
    local damage = tonumber(item.damage or 0)
    if not validQuantity(damage) or damage > 2147483647 then return nil, "Damage 无效" end
    if not validQuantity(goal) or goal < 1 then return nil, "目标量必须是正整数" end
    if not validQuantity(limit) then return nil, "开采物上限必须是非负整数" end
    if restart ~= nil and restart ~= 0 and not (validQuantity(restart) and restart >= 1 and restart <= 100) then
        return nil, "重启百分比须为 1 至 100，0 跟随全局"
    end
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
    return {batch = batch, restart = restart, damage = math.floor(damage), label = item.label or item.name, goal = goal,
        oreKey = oreKey, strategy = strategy, rawLimit = limit, sampleLabel = item.sampleLabel or item.label,
        oreNames = item.oreNames, explicit = explicit == true,
        processConfirmed = item.processConfirmed == true and not Match.direct(item, Mining.index(oreKey))}
end

return M
