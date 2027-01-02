local cfg = require("config")
local data = require("mining_data")
local Mining = {items = data.items, modes = {speed = "最高产量", energy = "最高能效", supply = "综合补货"}}
Mining.DEFAULT_RAW_LIMIT = 1000000
local voltage = {524288, 2097152, 8388608}
local totals, indices, byOre = {}, {}, {}
for i, item in ipairs(data.items) do
    indices["I:" .. item[2] .. ":" .. item[3]] = i
    byOre[i] = {}
end
for i, pool in ipairs(data.pools) do
    local sum = 0
    for k = 2, #pool, 3 do sum = sum + pool[k + 1] end
    totals[i] = sum
    for k = 2, #pool, 3 do
        local yields = byOre[pool[k]]
        yields[i] = (yields[i] or 0) + pool[k + 1] * pool[k + 2] / sum
    end
end

function Mining.index(key) return indices[key] end

local pinyin
function Mining.search(query)
    local q = tostring(query or ""):lower():gsub("　", " "):gsub("^%s+", ""):gsub("%s+$", "")
    local ids = {}
    if q == "" then
        for i = 1, #data.items do ids[i] = i end
        return ids
    end
    if q:sub(1, 1) == "#" then
        local i = tonumber(q:match("^#(%d%d?%d?)$"))
        if data.items[i] then ids[1] = i end
        return ids
    end
    local match
    if q:find("[a-z\195-\199]") then
        pinyin = pinyin or require("mining_pinyin")
        match = pinyin(q)
    end
    local groups, byId, last = {}, {}, 0
    local hasDamage = q:find(":", 1, true)
    for i, item in ipairs(data.items) do
        local id, score = item[2]:lower()
        if item[1]:lower():find(q, 1, true) or tostring(item[3]) == q or (hasDamage and id .. ":" .. item[3] == q) then
            ids[#ids + 1] = i
        else
            score = match and match(i)
            if score then
                local group = groups[score] or {}
                group[#group + 1], groups[score] = i, group
                last = math.max(last, score)
            elseif id:find(q, 1, true) then
                byId[#byId + 1] = i
            end
        end
    end
    for score = 1, last do
        local group = groups[score]
        if group then for _, i in ipairs(group) do ids[#ids + 1] = i end end
    end
    for _, i in ipairs(byId) do ids[#ids + 1] = i end
    return ids
end

local function priority(mode, targets)
    local need = {}
    if mode == "supply" then
        for _, t in ipairs(targets or {}) do
            local id = indices[t.oreKey or t.key]
            if id and t.enabled and not t.holding and not t.stockError and t.goal > 0 then need[id] = math.max(need[id] or 0, 1 - (t.cur or 0) / t.goal) end
        end
    end
    return need
end

-- 同一无人机等级下，只有配方的起点和终点后一格会改变抽取池。
local function intervals(rows, settings, yields, extra, distance)
    local module, compute, plasma = settings.MINER_TIER, settings.MINER_COMPUTE, settings.PLASMA_LEVEL
    local power, limit = voltage[module], math.min(2 ^ module, settings.MINER_PARALLELS)
    local points, changes, relevant = {}, {}, false
    local function event(d, time, energy, output, secondary, blocked, weight, parallel)
        local a = changes[d]
        if not a then
            points[#points + 1] = d
            a = {0, 0, 0, 0, 0, 0, 0}
            changes[d] = a
        end
        a[1], a[2], a[3] = a[1] + time, a[2] + energy, a[3] + output
        a[4], a[5], a[6], a[7] = a[4] + secondary, a[5] + blocked, a[6] + weight, a[7] + parallel
    end
    local x = plasma / 6
    local bonus = math.min(7500, math.floor(x * x * x * 10000)) / 10000
    for _, row in ipairs(rows) do
        if row[2] <= module and row[9] <= power and yields[row[1]]
            and (not distance or row[3] <= distance and distance <= row[4]) then
            relevant = true
            break
        end
    end
    if not relevant then return function() end end
    for _, r in ipairs(rows) do
        if r[2] <= module and r[9] <= power then
            local parallel = math.min(limit, math.floor(power / r[9]))
            if compute > 0 then parallel = math.min(parallel, math.floor(compute / r[8])) end
            local weight = r[7]
            local time = weight * math.max(1, math.floor(r[10] * (1 - 0.1 * (plasma - 1))))
            local energy = time * r[9] * parallel
            local draws = weight * parallel * (r[5] + (r[6] - r[5]) * bonus)
            local out, secondary = draws * (yields[r[1]] or 0), draws * (extra[r[1]] or 0)
            local blocked = parallel == 0 and 1 or 0
            event(r[3], time, energy, out, secondary, blocked, weight, weight * parallel)
            event(r[4] + 1, -time, -energy, -out, -secondary, -blocked, -weight, -weight * parallel)
        end
    end
    table.sort(points)
    local sum, i = {0, 0, 0, 0, 0, 0, 0}, 0
    return function()
        i = i + 1
        if i >= #points then return end
        local lo, hi = points[i], points[i + 1] - 1
        local change = changes[lo]
        for j = 1, 7 do sum[j] = sum[j] + change[j] end
        local valid = sum[5] == 0 and sum[3] > 1e-7 and sum[1] > 0 and sum[2] > 0
        return lo, hi, sum, valid
    end
end

function Mining.best(id, mode, settings, stock, targets, fixedDrone, fixedDistance)
    if not data.items[id] or not Mining.modes[mode] then return nil, "请选择产物和策略" end
    settings = settings or cfg.CONFIG
    local yields, extra = byOre[id], {}
    if mode == "supply" then
        local need = priority(mode, targets)
        for i, pool in ipairs(data.pools) do
            for k = 2, #pool, 3 do
                local key = pool[k]
                if key ~= id and need[key] then
                    local amount = pool[k + 1] * pool[k + 2] / totals[i]
                    extra[i] = (extra[i] or 0) + amount * need[key]
                end
            end
        end
    end
    local best, blocked, available = nil, false, false
    for drone, rows in ipairs(data.drones) do
        if (not fixedDrone or drone == fixedDrone) and (not stock or (stock[drone] or 0) > 0) then
            available = true
            for lo, hi, sum, valid in intervals(rows, settings, yields, extra, fixedDistance) do
                if not fixedDistance or (lo <= fixedDistance and hi >= fixedDistance) then
                    if sum[5] > 0 then blocked = true end
                    if valid then
                        local rate = sum[3] * 20 / sum[1]
                        local score = mode == "energy" and sum[3] / sum[2] or (sum[3] + sum[4]) * 20 / sum[1]
                        if not best or score > best.score * (1 + 1e-10) then
                            best = {score = score, rate = rate, power = sum[2] / sum[1], parallel = sum[7] / sum[6],
                                drone = drone, distance = fixedDistance or lo, from = lo, to = hi, mode = mode,
                                batch = cfg.encodePara(drone, fixedDistance or lo)}
                        end
                    end
                    if fixedDistance then break end
                end
            end
        end
    end
    if best then return best end
    if not available then return nil, "未找到可用无人机" end
    if blocked then return nil, "算力不足，无法稳定生产" end
    return nil, "无匹配配方，请检查模块或无人机等级"
end

local miningKeys = {"MINER_TIER", "MINER_PARALLELS", "MINER_COMPUTE", "PLASMA_LEVEL"}
local function checkedSettings(settings)
    settings = settings or cfg.CONFIG
    if type(settings) ~= "table" then return nil, "采矿配置无效" end
    local out = {}
    for _, key in ipairs(miningKeys) do
        local value = settings[key]
        if value == nil then value = cfg.CONFIG[key] end
        local ok, n
        if key == "MINER_TIER" then
            ok, n = voltage[value] ~= nil, voltage[value] and value or "矿机等级无效"
        else
            ok, n = cfg.parseTunable(key, value)
        end
        if not ok then return nil, n end
        out[key] = n
    end
    return out
end

function Mining.validate(oreKey, batch, settings)
    local id = indices[oreKey]
    if not id then return false, "请先绑定有效的采矿产物" end
    if type(batch) ~= "number" or batch % 1 ~= 0 or batch < 1000 or batch > 13300 or batch % 1000 > 300 then
        return false, "采矿参数无效：无人机 T1~T13，距离 0~300（整数）"
    end
    local s, reason = checkedSettings(settings)
    if not s then return false, reason end
    local level, distance = cfg.decodePara(batch)
    local plan, err = Mining.best(id, "speed", s, nil, nil, level, distance)
    if not plan or not (plan.rate > 0) then
        return false, data.items[id][1] .. " T" .. level .. " 距离" .. distance .. "：" .. (err or "产速无效")
    end
    return true, plan
end

function Mining.range(id, level, settings)
    if not byOre[id] then return "请选择产物" end
    local rows = data.drones[level]
    if not rows then return "请选择无人机等级" end
    local s, reason = checkedSettings(settings)
    if not s then return reason end
    local parts, first, last = {}
    local function flush()
        if first then parts[#parts + 1] = first == last and tostring(first) or first .. "~" .. last end
    end
    for lo, hi, _, valid in intervals(rows, s, byOre[id], {}) do
        if valid then
            if not last or lo > last + 1 then
                flush()
                first = lo
            end
            last = hi
        end
    end
    flush()
    return #parts > 0 and table.concat(parts, "、") or "无可采距离"
end

-- 混合机组共用无人机与距离。未知型号按 Mk-I 限制，无设备时允许预览。
function Mining.settings(base, list, feed)
    local tier, unknown
    for _, d in ipairs(list) do
        if d.kind == "miner" and not d.gone and d.state ~= "offline" then
            if not d.tier then unknown = true end
            tier = math.min(tier or 3, d.tier or 1)
        end
    end
    feed = feed or {}
    return {MINER_TIER = tier or 3, preview = not tier, unknown = unknown,
        MINER_PARALLELS = math.min(base.MINER_PARALLELS, 2 ^ (tier or 3)),
        MINER_COMPUTE = feed.compute or base.MINER_COMPUTE,
        PLASMA_LEVEL = feed.level or base.PLASMA_LEVEL, plasmaSource = feed.source}
end

function Mining.context(snap)
    local stock
    local side = snap.sides.item
    if side.droneKnown then
        stock = side.usableDrones or side.droneStock
    end
    return Mining.settings(snap.tunables, snap.devices.list, side.plasma), stock
end

return Mining
