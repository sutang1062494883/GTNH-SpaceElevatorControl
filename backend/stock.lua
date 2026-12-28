-- backend/stock.lua
-- 库存读取：流体走 fluid_interface（无则回退 me_interface），物品走 me_interface，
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
    local itemFail = false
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
                if res[1] then return unpack(res, 1, res.n) end
                lastErr = res[2]
            end
        end
        if not tried then return false, "无可用接口(" .. table.concat(kinds, "/") .. ") (disconnected)" end
        return false, lastErr or "unknown"
    end

    function self.prefetchFluids()
        local ok, list = callAE("getFluidsInNetwork", {"fluid_if", "me"})
        if not ok then
            if not fluidFail then
                fluidFail = true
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
        if fluidSnap and t - fluidSnapTime < CONFIG.STOCK_TTL then
            return fluidSnap[clean] or 0
        end
        local cached = fluidQuery[clean]
        if cached and t - cached.t < CONFIG.STOCK_TTL then return cached.v end
        local ok, detail = callAE("getFluidInNetwork", {"fluid_if", "me"}, raw)
        -- 名称带/不带 modid 前缀的设备端匹配可能不同：未命中时用归一化名再查一次
        if ok and detail == nil and raw ~= clean then
            local ok2, detail2 = callAE("getFluidInNetwork", {"fluid_if", "me"}, clean)
            if ok2 then ok, detail = true, detail2 end
        end
        if ok then
            local v = 0
            if type(detail) == "table" then
                v = math.max(0, tonumber(detail.size or detail.amount or 0) or 0)
            end
            fluidQuery[clean] = {v = v, t = t}
            return v
        end
        if cached then return cached.v end
        if fluidSnap then return fluidSnap[clean] or 0 end
        return 0
    end

    function self.getItem(name, damage)
        damage = tonumber(damage) or 0
        local key = tostring(name) .. ":" .. tostring(damage)
        local t = now()
        local cached = itemCache[key]
        if cached and t - cached.t < CONFIG.STOCK_TTL then return cached.v end
        local filter = {name = name}
        if damage > 0 then filter.damage = damage end
        local ok, items = callAE("getItemsInNetwork", {"me", "fluid_if"}, filter)
        if ok then
            local total = 0
            if type(items) == "table" then
                for _, s in ipairs(items) do
                    if type(s) == "table" and s.name == name and (tonumber(s.damage) or 0) == damage then
                        total = total + (tonumber(s.size) or 0)
                    end
                end
            end
            itemCache[key] = {v = total, t = t}
            itemFail = false
            return total
        end
        if not itemFail then
            itemFail = true
            alerts.raise("STOCK_ITEM", "warn", "物品库存读取失败: " .. tostring(items), "stock:item")
            writeLog("[警告] 物品库存读取失败: " .. tostring(items))
        end
        if cached then return cached.v end
        return 0
    end

    -- target = {kind="fluid"|"item", name=..., damage=...}
    function self.get(target)
        if not target then return 0 end
        if target.kind == "fluid" then return self.getFluid(target.name) end
        return self.getItem(target.name, target.damage)
    end

    function self.prefetch(nowArg)
        if nowArg then ctx.now = nowArg end
        if #devices.kindList("fluid_if") + #devices.kindList("me") == 0 then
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
        fluidSnap = nil
        fluidSnapTime = nil
        fluidQuery = {}
        itemCache = {}
    end

    return self
end

return {new = new}
