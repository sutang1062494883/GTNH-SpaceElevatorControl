-- GT5-Unofficial 5.09.54.279 TileEntityModuleMiner，单并行基础用量（L）。
local cfg = require("config")
local M = {}
local types = {
    {"氦", "helium", 825}, {"铋", "bismuth", 550}, {"氡", "radon", 375},
    {"锝", "technetium", 250}, {"钚-241", "plutonium241", 150},
}
M.types = types

local function identify(value, explicit)
    local s = tostring(value):lower():gsub("§[%da-fk-or]", ""):gsub("[%s_.%-]", "")
    s = s:gsub("^[%w]+:", ""):gsub("^fluid", "")
    if explicit then
        local n = tonumber(s) or tonumber(s:match("^t([1-5])$"))
        if types[n] then return n end
    end
    if not explicit and not (s:find("plasma",1,true) or s:find("等离子",1,true)) then return end
    s = s:gsub("plasma", ""):gsub("等离子体", ""):gsub("等离子", "")
    for i, t in ipairs(types) do
        if s == t[2] or s == t[1]:gsub("%-", "") then return i end
    end
    if s == "pu241" then return 5 end
end
M.identify = identify

local function machine(devices, rec, now)
    local level, compute
    local function field(key, value)
        key = key:lower():gsub("[%s_.%-]", "")
        if key == "plasmatier" or key == "plasmalevel" or key == "currentplasma"
            or key == "plasma" or key == "当前等离子体" or key == "等离子" or key == "当前等离子" or key == "等离子等级" or key == "等离子体" then
            level = identify(value, true) or level
        elseif key == "availablecomputation" or key == "availabledata" or key == "可用算力" then
            local n = tonumber((tostring(value):gsub("%s*[cC][wW][uU]/?[tT]?%s*$", "")))
            if n and n > 0 and n <= 10000000 and n % 1 == 0 then compute = n end
        end
    end
    if rec.params and rec.paramsAt and rec.state == "online"
        and rec.paramsAt >= now - cfg.CONFIG.PARAM_REFRESH_INTERVAL then
        for key, value in pairs(rec.params) do field(tostring(key), value) end
    end
    if rec.proxy.getSensorInformation and not (level and compute) then
        local ok, lines = devices.safe(rec.proxy, "getSensorInformation")
        if ok and type(lines) == "table" then
            for _, line in ipairs(lines) do
                local k,v = tostring(line):gsub("§[%da-fk-orA-FK-OR]", ""):gsub("：", ":"):match("^([^:]+):%s*(.-)%s*$")
                if k then field(k,v) end
            end
        end
    end
    return level, compute
end

function M.new(ctx, devices, stock, alerts)
    local self, previous, warned = {}, {}, {}
    -- 扫描未接储罐的面会正常返回错误，使用原代理避免触发转运器退避。
    local function observeTanks(rows, side)
        local found, seen, shortage, unreadable = {}, {}, false, false
        local total, covered, usable = 0, 0, 0
        for _, rec in ipairs(devices.kindList("transposer")) do
            if not rec.gone then
                total = total + 1
                local ready = false
                for face = 0, 5 do
                    if (side == 6 or face == side) and rec.proxy.getFluidInTank then
                        local ok, list = devices.safe(rec.proxy, "getFluidInTank", face)
                        local key = rec.address .. ":" .. face
                        local tank, valid, recognized = false, false, false
                        if ok and type(list) == "table" then
                            if list.capacity or list.name then list = {list} end
                            for _, fluid in pairs(list) do
                                if type(fluid) == "table" then
                                    local n = tonumber(fluid.amount or fluid.size)
                                    local level = identify(fluid.name) or identify(fluid.label)
                                    if n and n >= 0 then
                                        tank = true
                                        if level then
                                            recognized = true
                                            local row = rows[level]
                                            row.tank = (row.tank or 0) + n
                                            if n >= row.cost then
                                                valid, ready = true, true
                                                if not found[level] then found[level], usable = true, usable + 1 end
                                            end
                                        end
                                    end
                                end
                            end
                        end
                        if recognized or previous[key] or side == face then
                            seen[key] = true
                            if not tank then unreadable = true
                            elseif not valid then shortage = true end
                        end
                    elseif side == face then unreadable = true end
                end
                if ready then covered = covered + 1 end
            end
        end
        previous = seen
        return usable == 1 and covered == total and next(found) or nil, shortage, unreadable, usable, covered
    end

    local function warn(key, active, msg)
        if active and not warned[key] then alerts.raise("PLASMA_LOW", "warn", msg, "plasma:" .. key) end
        warned[key] = active
    end

    function self.refresh()
        local feed = {time=ctx.now, rows={}, count=0}
        local measured, computed, level, compute, highest = 0, 0
        for _, rec in ipairs(devices.kindList("miner")) do
            if not rec.gone then
                feed.count = feed.count + 1
                local l,c = machine(devices, rec, ctx.now)
                if l then
                    measured, level = measured + 1, math.min(level or l, l)
                    highest = math.max(highest or l, l)
                end
                if c then computed, compute = computed + 1, math.min(compute or c, c) end
            end
        end
        if computed == feed.count then feed.compute = compute end
        local reserve = stock.fluidSnapshot()
        local single = not reserve and stock.singleFluidOnly()
        for i,t in ipairs(types) do
            local row = {label=t[1], cost=t[3], me=reserve and 0 or nil}
            feed.rows[i] = row
            if single then row.me = stock.getFluid("plasma." .. t[2]) end
        end
        for name, amount in pairs(reserve or {}) do
            local row = feed.rows[identify(name)]
            if row then row.me = row.me + amount end
        end
        local tank, low, missing, choices, covered = observeTanks(feed.rows, cfg.CONFIG.PLASMA_SIDE)
        if level and measured == feed.count then
            feed.source, feed.level = highest == level and "机器反馈" or "机组最低", level
        elseif tank and covered == feed.count and not missing and not low and (not level or (level == tank and highest == tank)) then
            feed.source, feed.level = "储罐推断", tank
        end
        feed.note = low and "储罐不足一次基础用量" or missing and "储罐读数不完整"
            or choices > 1 and "多种等离子，无法确定用量"
            or not feed.level and "供给未确认" or "按单并行基础用量检查"
        warn("tank", feed.count > 0 and low, "等离子储罐不足一次基础用量，请检查供给")
        for i, current in ipairs(feed.rows) do
            warn("me" .. i, i == feed.level and current.me and current.me < current.cost,
                current.label .. "等离子主网储备不足一次基础用量")
        end
        return feed
    end
    function self.reset() previous, warned = {}, {} end
    return self
end
return M
