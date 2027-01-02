-- backend/stock.lua
-- 主网按物品、流体分别选址并缓存；耗材仅查询显式绑定的子网。
local cfg = require("config")
local kinds = {"me", "fluid_if"}
local roles = {"item", "fluid", "supply"}
local roleName = {item = "主网物品", fluid = "主网流体", supply = "耗材子网"}

local function callable(fn)
    if type(fn) == "function" then return true end
    if type(fn) ~= "table" then return false end
    local mt = getmetatable(fn)
    return mt ~= nil and (type(mt) ~= "table" or type(mt.__call) == "function")
end

local function supports(rec, role)
    local proxy = rec.proxy
    if not proxy then return false end
    if role == "fluid" then
        return callable(proxy.getFluidsInNetwork) or callable(proxy.getFluidInNetwork)
    end
    return callable(proxy.getItemsInNetwork)
end

local function present(rec)
    return not rec.gone and not rec.removed and rec.proxy ~= nil
end

local function online(rec)
    return present(rec) and (rec.state == nil or rec.state == "online")
end

local function resolve(devices, role, address)
    local selected
    for _, kind in ipairs(kinds) do
        for _, rec in ipairs(devices.kindList(kind)) do
            if address then
                if rec.address == address then
                    if not present(rec) then return nil, roleName[role] .. "接口离线：" .. address end
                    if not supports(rec, role) then return nil, "接口不支持" .. roleName[role] .. "查询：" .. address end
                    return rec
                end
            elseif present(rec) and supports(rec, role) then
                -- 退避中的接口仍属候选，避免一次调用异常导致自动切网。
                if selected then return nil, "检测到多个可用接口，请绑定" .. roleName[role] .. "接口" end
                selected = rec
            end
        end
    end
    if address then return nil, roleName[role] .. "接口离线：" .. address end
    if selected then return selected end
    return nil, "未检测到支持" .. roleName[role] .. "查询的接口"
end

local function query(devices, rec, method, ...)
    local ok, result, err = devices.safe(rec, method, ...)
    if not ok or err then return nil, "ME 查询失败：" .. tostring(err or result or "接口无响应") end
    if type(result) == "table" then return result end
    if result == nil and method == "getFluidInNetwork" then return nil end
    return nil, "ME 查询返回异常：" .. tostring(result or "无数据")
end

local function quantity(value)
    local n = tonumber(value)
    if n and n == n and math.abs(n) < math.huge then return math.max(0, math.floor(n)) end
end

local function readItem(devices, rec, name, damage)
    local items, err = query(devices, rec, "getItemsInNetwork", {name = name, damage = damage})
    if err then return nil, err end
    local total = 0
    for key, entry in pairs(items) do
        if type(entry) ~= "table" or not entry.name then
            if not (key == "n" and type(entry) == "number") then return nil, "ME 物品列表异常" end
        elseif entry.name == name and (tonumber(entry.damage) or 0) == damage then
            local size = quantity(entry.size)
            if not size then return nil, "ME 物品数量异常" end
            total = total + size
        end
    end
    return total, nil, rec.kind == "me" and "ME 接口" or "流体接口"
end

local function new(env, ctx, devices, alerts, log)
    local CONFIG = cfg.CONFIG
    local self = {}
    local routes = {}
    local itemAddress, fluidAddress
    local fluidSnap, fluidSnapTime
    local fluidQuery = {}
    local itemCache = {}
    local fluidFail, fluidFailTime
    local itemStatus = {known = false}
    local warnedNoIf = false

    local function now() return tonumber(ctx.now) or 0 end
    local function writeLog(msg) if log then log(msg) end end

    function self.interfaces()
        local out = {}
        for _, kind in ipairs(kinds) do
            for _, rec in ipairs(devices.kindList(kind)) do
                out[#out + 1] = {
                    address = rec.address, kind = kind,
                    label = rec.label or (kind == "me" and "ME 接口" or "流体接口"),
                    online = online(rec), item = supports(rec, "item"), fluid = supports(rec, "fluid"),
                }
            end
        end
        table.sort(out, function(a, b) return a.address < b.address end)
        return out
    end

    function self.routes() return cfg.clone(routes) end

    function self.configure(values, loading)
        if values == nil and loading == true then values = {} end
        if type(values) ~= "table" then return false, "库存路由必须为表" end
        local nextRoutes = {}
        for role, value in pairs(values) do
            if not roleName[role] then return false, "未知库存路由：" .. tostring(role) end
            if value ~= false then
                if type(value) ~= "string" then return false, roleName[role] .. "接口地址无效" end
                local address = value:match("^%s*(.-)%s*$")
                if address ~= "" then nextRoutes[role] = address end
            end
        end
        if nextRoutes.supply then
            if not nextRoutes.item or not nextRoutes.fluid then
                return false, "启用耗材子网前请明确绑定主网物品和流体接口"
            end
            if nextRoutes.supply == nextRoutes.item or nextRoutes.supply == nextRoutes.fluid then
                return false, "耗材子网接口不能与主网物品或流体接口同址"
            end
        end
        if loading ~= true then
            for _, role in ipairs(roles) do
                local address = nextRoutes[role]
                if address then
                    local rec, err = resolve(devices, role, address)
                    if not rec then return false, err end
                    if not online(rec) then return false, roleName[role] .. "接口离线：" .. address end
                end
            end
        end
        routes = nextRoutes
        self.invalidate()
        return true
    end

    function self.getSupply(name, damage)
        if not routes.supply then return nil, "耗材子网未启用" end
        if type(name) ~= "string" or name == "" then return nil, "耗材名称无效" end
        local rec, err = resolve(devices, "supply", routes.supply)
        if not rec then return nil, err end
        local count, reason = readItem(devices, rec, name, math.floor(tonumber(damage) or 0))
        return count, reason
    end

    local function clearFluids()
        fluidSnap, fluidSnapTime, fluidQuery = nil, nil, {}
    end

    local function fluidInterface()
        local rec, err = resolve(devices, "fluid", routes.fluid)
        local address = rec and rec.address
        if fluidAddress ~= address then
            clearFluids()
            fluidAddress, fluidFail = address, false
        end
        return rec, err
    end

    local function failFluids(reason)
        clearFluids()
        if not fluidFail then
            alerts.raise("STOCK_FLUID", "warn", "流体库存读取失败: " .. reason, "stock:fluid")
            writeLog("[警告] 流体库存读取失败: " .. reason)
        end
        fluidFail, fluidFailTime = reason, now()
        return false, reason
    end

    local function prefetchFluids(rec)
        if not callable(rec.proxy.getFluidsInNetwork) then
            fluidSnap, fluidFail = nil, false
            return true
        end
        local list, err = query(devices, rec, "getFluidsInNetwork")
        if err then return failFluids(err) end
        local map = {}
        for key, f in pairs(list) do
            if type(f) ~= "table" or not f.name then
                if not (key == "n" and type(f) == "number") then return failFluids("ME 流体列表异常") end
            else
                local amount = quantity(f.size or f.amount)
                if not amount then return failFluids("ME 流体数量异常") end
                map[cfg.normFluid(f.name)] = amount
            end
        end
        fluidSnap, fluidSnapTime, fluidQuery = map, now(), {}
        fluidFail = false
        return true
    end

    function self.prefetchFluids()
        local rec, err = fluidInterface()
        if not rec then return failFluids(err) end
        return prefetchFluids(rec)
    end

    -- 只读复用本轮的主网流体快照；失败时不得将上轮数据当作零库存。
    function self.fluidSnapshot()
        if not fluidFail and fluidSnap and now() - fluidSnapTime < CONFIG.STOCK_TTL then return fluidSnap end
    end

    function self.singleFluidOnly()
        local rec = fluidInterface()
        return rec and not callable(rec.proxy.getFluidsInNetwork) and callable(rec.proxy.getFluidInNetwork)
    end

    function self.getFluid(name)
        local rec, err = fluidInterface()
        if not rec then return nil, err end
        local clean, raw = cfg.normFluid(name)
        local t = now()
        if fluidFail then
            if fluidFailTime == t then return nil, fluidFail end
            local ok, reason = prefetchFluids(rec)
            if not ok then return nil, reason end
        end
        if online(rec) then
            if fluidSnap and t - fluidSnapTime < CONFIG.STOCK_TTL then return fluidSnap[clean] or 0 end
            local cached = fluidQuery[clean]
            if cached and t - cached.t < CONFIG.STOCK_TTL then return cached.v end
        end
        if not callable(rec.proxy.getFluidInNetwork) then
            local ok, reason = prefetchFluids(rec)
            if not ok then return nil, reason end
            return fluidSnap[clean] or 0
        end
        local detail, reason = query(devices, rec, "getFluidInNetwork", raw)
        if not detail and not reason and raw ~= clean then
            detail, reason = query(devices, rec, "getFluidInNetwork", clean)
        end
        if reason then return nil, reason end
        local v = 0
        if detail then
            v = quantity(detail.size or detail.amount)
            if not v then return nil, "ME 流体数量异常" end
        end
        fluidQuery[clean] = {v = v, t = t}
        return v
    end

    function self.getItem(name, damage, refresh)
        local rec, err = resolve(devices, "item", routes.item)
        local address = rec and rec.address
        if itemAddress ~= address then
            itemAddress, itemCache = address, {}
        end
        damage = math.floor(tonumber(damage) or 0)
        local key = name .. ":" .. damage
        local t, cached = now(), itemCache[key]
        if rec and online(rec) and not refresh and cached and t - cached.t < (cached.err and 5 or CONFIG.STOCK_TTL) then
            return cached.v, cached.err, cached.source
        end
        local v, source
        if rec then v, err, source = readItem(devices, rec, name, damage) end
        if err and not itemStatus.err then
            alerts.raise("STOCK_ITEM", "warn", "物品库存读取失败: " .. err, "stock:item")
            writeLog("[警告] ME 物品库存不可读：" .. err)
        end
        itemStatus = {known = true, err = err, source = source, time = t}
        if rec then itemCache[key] = {t = t, v = v, err = err, source = source} end
        return v, err, source
    end

    function self.status() return cfg.clone(itemStatus) end

    -- target = {kind="fluid"|"item", name=..., damage=...}
    function self.get(target)
        if not target then return 0 end
        if target.kind == "fluid" then return self.getFluid(target.name) end
        return self.getItem(target.name, target.damage)
    end

    function self.prefetch(nowArg)
        if nowArg then ctx.now = nowArg end
        if #devices.kindList("fluid_if") + #devices.kindList("me") == 0 then
            clearFluids()
            fluidAddress = nil
            fluidFail, fluidFailTime = "无可用库存接口", now()
            if not warnedNoIf then
                warnedNoIf = true
                alerts.raise("STOCK_NO_IF", "warn", "未检测到 ME/流体接口，库存不可读", "stock:noif")
                writeLog("[警告] 未检测到 ME/流体接口，库存不可读")
            end
            return false, fluidFail
        end
        warnedNoIf = false
        return self.prefetchFluids()
    end

    function self.invalidate()
        itemAddress, fluidAddress = nil, nil
        fluidFail = false
        clearFluids()
        itemCache = {}
        itemStatus = {known = false}
    end

    return self
end

return {new = new}
