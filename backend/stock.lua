-- backend/stock.lua
-- 库存读取：流体走 fluid_interface（无则回退 me_interface），物品优先 me_interface，再尝试 fluid_interface。
-- TTL 缓存 + 批量预取（getFluidsInNetwork 一次覆盖全部流体）。
local unpack = table.unpack or unpack
local cfg = require("config")

local function new(env, ctx, devices, alerts, log)
    local CONFIG = cfg.CONFIG
    local self = {}

    local fluidSnap = nil        -- cleanName -> 数量（最近一次批量预取）
    local fluidSnapTime = nil
    local fluidQuery = {}        -- cleanName -> {v, t}（单流体查询缓存）
    local itemCache = {}         -- name:damage -> {v, t}
    local fluidFail = false
    local itemStatus = {known = false}
    local warnedNoIf = false

    local function now() return tonumber(ctx.now) or 0 end
    local function writeLog(msg) if log then log(msg) end end

    -- 依次尝试多个接口种类（如 fluid_if → me）
    local function callAE(method, kinds, ...)
        local tried = false
        local lastErr = nil
        for _, kind in ipairs(kinds) do
            if #devices.kindList(kind) > 0 then
                tried = true
                local res = cfg.pack(devices.callKind(kind, method, ...))
                if res[1] and (type(res[2]) == "table" or (method == "getFluidInNetwork" and res[2] == nil and not res[3])) then
                    return unpack(res, 1, res.n)
                end
                lastErr = res[3] or res[2] or "流体查询无返回值"
            end
        end
        if not tried then return false, "无可用接口(" .. table.concat(kinds, "/") .. ") (disconnected)" end
        return false, lastErr or "unknown"
    end

    function self.prefetchFluids()
        local bulk, single = false, false
        for _, kind in ipairs({"fluid_if", "me"}) do
            for _, rec in ipairs(devices.kindList(kind)) do
                if not rec.gone and rec.proxy then
                    bulk = bulk or rec.proxy.getFluidsInNetwork
                    single = single or rec.proxy.getFluidInNetwork
                end
            end
        end
        if single and not bulk then
            fluidSnap, fluidFail = nil, false
            return true
        end
        local ok, list = callAE("getFluidsInNetwork", {"fluid_if", "me"})
        if not ok then
            if not fluidFail then
                fluidFail = tostring(list)
                alerts.raise("STOCK_FLUID", "warn", "流体库存读取失败: " .. tostring(list), "stock:fluid")
                writeLog("[警告] 流体库存读取失败: " .. tostring(list))
            end
            return false
        end
        fluidFail = false
        local map = {}
        if type(list) == "table" then
            for _, f in ipairs(list) do
                if type(f) == "table" and f.name then
                    local clean = cfg.normFluid(f.name)
                    map[clean] = math.max(0, tonumber(f.size or f.amount or 0) or 0)
                end
            end
        end
        fluidSnap = map
        fluidSnapTime = now()
        fluidQuery = {}
        return true
    end

    function self.getFluid(name)
        local clean, raw = cfg.normFluid(name)
        local t = now()
        if fluidFail then return nil, fluidFail end
        if fluidSnap and t - fluidSnapTime < CONFIG.STOCK_TTL then
            return fluidSnap[clean] or 0
        end
        local cached = fluidQuery[clean]
        if cached and t - cached.t < CONFIG.STOCK_TTL then return cached.v end
        local ok, detail = callAE("getFluidInNetwork", {"fluid_if", "me"}, raw)
        -- 名称带/不带 modid 前缀的设备端匹配可能不同：未命中时用归一化名再查一次
        if ok and detail == nil and raw ~= clean then
            ok, detail = callAE("getFluidInNetwork", {"fluid_if", "me"}, clean)
        end
        if ok then
            local v = 0
            if type(detail) == "table" then
                v = math.max(0, tonumber(detail.size or detail.amount or 0) or 0)
            end
            fluidQuery[clean] = {v = v, t = t}
            return v
        end
        return nil, tostring(detail or "流体查询失败")
    end

    local function readItem(name, damage)
        local filter = {name = name, damage = damage}
        local reason = "未连接 ME 或流体接口"
        for _, kind in ipairs({"me", "fluid_if"}) do
            for _, rec in ipairs(devices.kindList(kind)) do
                if not rec.gone then
                    local ok, items, err = devices.safe(rec, "getItemsInNetwork", filter)
                    if ok and type(items) == "table" then
                        local total = 0
                        for _, entry in pairs(items) do
                            if type(entry) == "table" and entry.name == name and (tonumber(entry.damage) or 0) == damage then
                                total = total + math.max(0, tonumber(entry.size) or 0)
                            end
                        end
                        return total, nil, kind == "me" and "ME 接口" or "流体接口"
                    end
                    reason = tostring(err or items or "物品查询无返回值")
                end
            end
        end
        return nil, reason
    end

    function self.getItem(name, damage, refresh)
        damage = math.floor(tonumber(damage) or 0)
        local key = name .. ":" .. damage
        local t, cached = now(), itemCache[key]
        if not refresh and cached and t - cached.t < (cached.err and 5 or CONFIG.STOCK_TTL) then
            return cached.v, cached.err, cached.source
        end
        local v, err, source = readItem(name, damage)
        if err and not itemStatus.err then
            alerts.raise("STOCK_ITEM", "warn", "物品库存读取失败: " .. err, "stock:item")
            writeLog("[警告] ME 物品库存不可读：" .. err)
        end
        itemStatus = {known = true, err = err, source = source, time = t}
        itemCache[key] = {t = t, v = v, err = err, source = source}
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
            fluidFail = "无可用库存接口"
            if not warnedNoIf then
                warnedNoIf = true
                alerts.raise("STOCK_NO_IF", "warn", "未检测到 ME/流体接口，库存不可读", "stock:noif")
                writeLog("[警告] 未检测到 ME/流体接口，库存不可读")
            end
            return false
        end
        warnedNoIf = false
        return self.prefetchFluids()
    end

    function self.invalidate()
        fluidFail = false
        fluidSnap = nil
        fluidSnapTime = nil
        fluidQuery = {}
        itemCache = {}
        itemStatus = {known = false}
    end

    return self
end

return {new = new}
