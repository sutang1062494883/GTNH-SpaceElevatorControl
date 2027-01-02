-- backend/devices.lua
-- 设备注册表 + 组件调用统一入口 safe（pcall/健康/指数退避）+ 热插拔。
-- 本模块是唯一直接接触 component 的地方：safe 负责所有业务调用；
-- scan 阶段的 component.list/proxy/getName 探测同样在本模块内 pcall 保护。
local unpack = table.unpack or unpack
local cfg = require("config")

-- 扫描与写参共用解析器。兼容 ProjectModuleMinerT2、mk.II 和本地化键。
local function identify(name)
    if type(name) ~= "string" then return end
    local s = name:lower():gsub("[^%w]", ""):gsub("name$", "")
    local kind = s:find("projectmoduleminer", 1, true) and "miner"
        or s:find("projectmodulepump", 1, true) and "pump"
    if not kind then return end
    local suffix = s:match("projectmodule" .. kind .. "(.*)$")
    local mark = suffix:match("^mk([i123]+)$") or suffix:match("^tier([123])$")
        or suffix:match("^t([123])$") or suffix:match("^([i123]+)$")
    return kind, ({i=1, ii=2, iii=3, ["1"]=1, ["2"]=2, ["3"]=3})[mark]
end

local TYPE_SPECS = {
    {ctype = "gt_machine"},
    {ctype = "transposer", kind = "transposer"},
    {ctype = "me_interface", kind = "me"},
    {ctype = "me_dual_interface", kind = "me"},
    {ctype = "fluid_interface", kind = "fluid_if"},
    {ctype = "screen", kind = "screen"},
}

local BASE_LABEL = {
    pump = "泵模块", miner = "矿机模块", transposer = "转运器",
    me = "ME接口", fluid_if = "流体接口", screen = "屏幕",
}

local function new(env, ctx, alerts, log)
    local self = {}
    local reg = {}      -- address -> rec
    local order = {}    -- 注册顺序（地址）
    local comp = env and env.component

    local function now() return tonumber(ctx.now) or 0 end
    local function writeLog(msg) if log then log(msg) end end

    local function makeLabel(kind, address)
        return (BASE_LABEL[kind] or "设备") .. " " .. tostring(address):sub(1, 6)
    end

    local function listFromComponent(ctype)
        local out = {}
        if not comp or type(comp.list) ~= "function" then return out end
        local ok, iter = pcall(comp.list, ctype, true)
        if not ok or iter == nil then return out end
        if type(iter) == "function" then
            local guard = 0
            while guard < 1000 do
                guard = guard + 1
                local okN, addr, typ = pcall(iter)
                if not okN or addr == nil then break end
                out[#out + 1] = {address = tostring(addr), type = typ or ctype}
            end
        elseif type(iter) == "table" then
            for k, v in pairs(iter) do
                if type(k) == "string" and v == ctype then
                    out[#out + 1] = {address = k, type = v}
                elseif type(k) == "number" and type(v) == "string" then
                    out[#out + 1] = {address = v, type = ctype}
                elseif type(v) == "table" and v.address then
                    out[#out + 1] = {address = v.address, type = v.type or ctype}
                end
            end
            table.sort(out, function(a, b) return a.address < b.address end)
        end
        return out
    end

    local function proxyFor(address)
        if not comp or type(comp.proxy) ~= "function" then return nil end
        local ok, proxy = pcall(comp.proxy, address)
        if ok and proxy ~= nil then return proxy end
        return nil
    end

    function self.scan()
        local res = {added = {}, removed = {}}
        if not comp then return res end
        local found = {}
        local foundOrder = {}
        local proxies = {}

        for _, spec in ipairs(TYPE_SPECS) do
            local items = listFromComponent(spec.ctype)
            if spec.ctype == "gt_machine" then
                for _, it in ipairs(items) do
                    local addr = it.address
                    local proxy = proxyFor(addr)
                    if proxy then
                        local okN, name = pcall(proxy.getName)
                        local kind, tier = identify(okN and name)
                        if not okN or type(name) ~= "string" then
                            local old = reg[addr]
                            if old and old.type == "gt_machine" and not old.gone then
                                kind, tier = old.kind, old.tier
                            end
                        end
                        if kind then
                            found[addr] = {ctype = "gt_machine", kind = kind, tier = tier}
                            foundOrder[#foundOrder + 1] = addr
                            proxies[addr] = proxy
                        end
                    end
                end
            else
                for _, it in ipairs(items) do
                    local addr = it.address
                    local proxy = proxyFor(addr)
                    if proxy then
                        found[addr] = {ctype = spec.ctype, kind = spec.kind}
                        foundOrder[#foundOrder + 1] = addr
                        proxies[addr] = proxy
                    end
                end
            end
        end

        for _, addr in ipairs(foundOrder) do
            local info = found[addr]
            local rec = reg[addr]
            if rec and rec.type == info.ctype and rec.kind == info.kind then
                rec.proxy = proxies[addr]
                if rec.gone then
                    rec.gone = false
                    rec.removed = false
                    rec.state = "online"
                    rec.failCount = 0
                    rec.backoff = 0
                    rec.nextRetry = 0
                    rec.lastError = nil
                    res.added[#res.added + 1] = rec
                    alerts.raise("DEVICE_RECOVERED", "info", rec.label .. " 已重新连接", "devrec:" .. addr)
                    writeLog("[设备] 恢复: " .. rec.label)
                end
            elseif rec then
                rec.type = info.ctype
                rec.kind = info.kind
                rec.proxy = proxies[addr]
                rec.label = makeLabel(info.kind, addr)
                rec.gone = false
                rec.removed = false
                rec.state = "online"
                rec.failCount = 0
                rec.backoff = 0
                rec.nextRetry = 0
                rec.lastError = nil
                res.added[#res.added + 1] = rec
                writeLog("[设备] 类型变化重新登记: " .. rec.label)
            else
                local newRec = {
                    id = addr, address = addr, type = info.ctype, kind = info.kind,
                    label = makeLabel(info.kind, addr), proxy = proxies[addr],
                    state = "online", removed = false, gone = false,
                    failCount = 0, backoff = 0, nextRetry = 0, lastError = nil, params = nil,
                }
                reg[addr] = newRec
                order[#order + 1] = addr
                res.added[#res.added + 1] = newRec
                writeLog("[设备] 发现: " .. newRec.label)
            end
            reg[addr].tier = info.tier
        end

        for _, addr in ipairs(order) do
            local rec = reg[addr]
            if rec and not rec.gone and not found[addr] then
                rec.gone = true
                rec.removed = true
                rec.state = "offline"
                local t = now()
                rec.lastError = {
                    code = "disconnected", msg = "组件已断开", time = t,
                    count = (rec.lastError and rec.lastError.count or 0) + 1,
                }
                res.removed[#res.removed + 1] = rec
                alerts.raise("DEVICE_OFFLINE", "warn", rec.label .. " 已断开", "dev:" .. addr)
                writeLog("[警告] 设备断开: " .. rec.label)
            end
        end

        return res
    end

    function self.onRemoved(address)
        local rec = reg[address]
        if not rec or rec.gone then return rec end
        rec.gone = true
        rec.removed = true
        rec.state = "offline"
        local t = now()
        rec.lastError = {
            code = "disconnected", msg = "组件已断开", time = t,
            count = (rec.lastError and rec.lastError.count or 0) + 1,
        }
        alerts.raise("DEVICE_OFFLINE", "warn", rec.label .. " 已断开", "dev:" .. address)
        writeLog("[警告] 设备断开: " .. rec.label)
        return rec
    end

    local function classify(msg)
        local s = tostring(msg or ""):lower()
        if s:find("not connected", 1, true) or s:find("disconnected", 1, true)
            or s:find("no such component", 1, true) or s:find("backoff", 1, true)
            or s:find("no inventory", 1, true) then
            return "disconnected"
        end
        if s:find("not enough energy", 1, true) or s:find("no energy", 1, true)
            or s:find("not enough", 1, true) then
            return "no_energy"
        end
        if s:find("invalid", 1, true) or s:find("bad arg", 1, true) or s:find("expected", 1, true)
            or s:find("unsupported", 1, true) or s:find("out of bounds", 1, true)
            or s:find("unknown parameter", 1, true) or s:find("bad_args", 1, true) then
            return "bad_args"
        end
        return "unknown"
    end
    self.classify = classify

    -- 唯一组件调用入口：ok, result... ；失败 ok=false, errMsg
    function self.safe(dev, method, ...)
        if dev == nil then
            return false, "no such component (disconnected)"
        end
        if type(dev) ~= "table" or dev.kind == nil then
            -- 原始 proxy（无注册记录字段）：仅 pcall，不参与健康统计
            -- 组件代理按 OC 习惯以点号方式调用（不传 self）
            local args = cfg.pack(...)
            local results = cfg.pack(pcall(function() return dev[method](unpack(args, 1, args.n)) end))
            if results[1] then return unpack(results, 1, results.n) end
            return false, tostring(results[2])
        end
        local rec = dev
        if rec.gone or rec.removed then
            return false, "component not connected (disconnected)"
        end
        local t = now()
        if rec.state ~= "online" and rec.nextRetry and t < rec.nextRetry then
            local lastCode = (rec.lastError and rec.lastError.code) or "unknown"
            return false, "device backoff (" .. tostring(lastCode) .. ")"
        end
        local proxy = rec.proxy
        if proxy == nil then
            return false, "no such component (disconnected)"
        end
        local fn = proxy[method]
        if not fn then
            return false, "invalid method " .. tostring(method) .. " (bad_args)"
        end
        local args = cfg.pack(...)
        -- 点号调用组件代理方法（与 OC 真实代理一致，不额外传 self）
        local results = cfg.pack(pcall(function() return fn(unpack(args, 1, args.n)) end))
        if results[1] then
            if rec.state ~= "online" then
                alerts.raise("DEVICE_RECOVERED", "info", rec.label .. " 已恢复", "devrec:" .. rec.address)
                writeLog("[设备] 恢复: " .. rec.label)
            end
            rec.state = "online"
            rec.failCount = 0
            rec.backoff = 0
            rec.nextRetry = 0
            rec.lastError = nil
            return unpack(results, 1, results.n)
        end
        local err = tostring(results[2])
        local code = classify(err)
        rec.failCount = (rec.failCount or 0) + 1
        rec.backoff = math.min(60, 2 ^ math.min(rec.failCount - 1, 6))
        rec.nextRetry = t + rec.backoff
        rec.state = (code == "disconnected") and "offline" or "degraded"
        local prevCount = (rec.lastError and rec.lastError.count) or 0
        rec.lastError = {code = code, msg = err, time = t, count = prevCount + 1}
        alerts.raise("DEVICE_" .. string.upper(code), "warn",
            rec.label .. " " .. tostring(method) .. " 失败(" .. code .. "): " .. err,
            "dev:" .. rec.address)
        if rec.lastError.count == 1 then
            writeLog("[警告] " .. rec.label .. " 调用 " .. tostring(method) .. " 失败: " .. err)
        end
        return false, err
    end

    local function recs(kind)
        local out = {}
        for _, addr in ipairs(order) do
            local rec = reg[addr]
            if rec and (kind == nil or rec.kind == kind) then
                out[#out + 1] = rec
            end
        end
        return out
    end
    self.recs = recs

    function self.kindList(kind) return recs(kind) end

    function self.first(kind)
        local list = recs(kind)
        for _, rec in ipairs(list) do
            if not rec.gone then return rec end
        end
        return nil
    end

    -- 按种类依次尝试调用（多设备冗余/多接口）
    function self.callKind(kind, method, ...)
        local list = recs(kind)
        local lastErr = "no device " .. tostring(kind) .. " (disconnected)"
        for _, rec in ipairs(list) do
            if not rec.gone then
                local res = cfg.pack(self.safe(rec, method, ...))
                if res[1] then return unpack(res, 1, res.n) end
                lastErr = res[2]
            end
        end
        return false, lastErr
    end

    function self.rememberBinding(address, kind)
        if not address or reg[address] then return end
        reg[address] = {address=address, id=address, kind=kind, type="saved",
            label=makeLabel(kind, address), gone=true, removed=true, state="offline"}
        order[#order+1] = address
    end

    -- 只允许忘记真正断开的组件，通信退避时保留控制权。
    function self.forget(addresses, commit)
        local pending = {}
        for _, addr in ipairs(addresses) do
            local rec = reg[addr]
            if not rec or not rec.gone or proxyFor(addr) then
                return false, "设备已恢复或记录已变化，请重新扫描"
            end
            pending[addr] = true
        end
        if commit then
            local ok, err = commit()
            if not ok then return false, err end
        end
        for i = #order, 1, -1 do
            local addr = order[i]
            if pending[addr] then
                reg[addr] = nil
                table.remove(order, i)
            end
        end
        return true
    end

    function self.summary()
        local s = {pumps = 0, miners = 0, transposers = 0, screens = 0}
        for _, addr in ipairs(order) do
            local rec = reg[addr]
            if rec and not rec.gone and rec.state ~= "offline" then
                if rec.kind == "pump" then s.pumps = s.pumps + 1
                elseif rec.kind == "miner" then s.miners = s.miners + 1
                elseif rec.kind == "transposer" then s.transposers = s.transposers + 1
                elseif rec.kind == "screen" then s.screens = s.screens + 1 end
            end
        end
        return s
    end

    function self.list()
        local out = {}
        for _, addr in ipairs(order) do
            local rec = reg[addr]
            if rec then
                local item = {
                    id = rec.id,
                    ctype = rec.type,
                    kind = rec.kind,
                    tier = rec.tier, gone = rec.gone,
                    label = rec.label,
                    address = rec.address,
                    state = rec.state,
                    lastError = nil,
                    params = nil,
                }
                if rec.feedback and not rec.gone then item.feedback = cfg.clone(rec.feedback) end
                if rec.lastError then
                    item.lastError = {
                        code = rec.lastError.code, msg = rec.lastError.msg,
                        time = rec.lastError.time, count = rec.lastError.count,
                    }
                end
                if rec.params then item.params = cfg.clone(rec.params) end
                out[#out + 1] = item
            end
        end
        return out
    end

    return self
end

return {new = new, identify = identify}
