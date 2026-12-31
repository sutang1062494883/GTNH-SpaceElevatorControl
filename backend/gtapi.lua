-- backend/gtapi.lua
-- gt_machine 新参数 API 适配：getParameters() 发现键 → 语义映射 → setParameter 写后读回校验。
local cfg = require("config")
local CONST = cfg.CONST
local SEMANTICS = CONST.SEMANTICS
local KIND = {planet = "pump", gas = "pump", batch = "pump", distance = "miner", parallels = "miner"}
local EXACT = {
    planet = {planet = true, planettype = true, planetindex = true},
    gas = {gas = true, gastype = true, gasindex = true, fluid = true, fluidtype = true},
    batch = {batch = true, batchsize = true},
    distance = {distance = true, miningdistance = true, targetdistance = true, setdistance = true},
    parallels = {parallels = true, parallel = true, parallelcount = true, miningparallels = true,
        miningparallel = true, parallelism = true, parallellimit = true, setparallels = true},
}
local PARALLEL_LIMITS = {2, 4, 8}
local CYCLE = {cycle = true, cyclemode = true, cycleenabled = true, enablecycle = true,
    distancecycle = true, distancecycling = true, cycledistanceenabled = true,
    distancecycleenabled = true, enabledistancecycle = true, cycledistancemode = true,
    distancecyclemode = true, cycling = true, iscycling = true, iscycleenabled = true}

local function normKey(k)
    return (tostring(k):lower():gsub("[^%w]", ""))
end

local function reserved(k)
    local s = normKey(k)
    local leaf = tostring(k):lower():match("([%w]+)$")
    return s:find("current", 1, true) or s:find("cycl", 1, true) or leaf == "range" or leaf == "step"
end

local function matches(k, names)
    if names[normKey(k)] then return true end
    local key = tostring(k)
    for pos in key:gmatch("%W()") do
        if names[normKey(key:sub(pos))] then return true end
    end
    return false
end

local function validMapping(kind, semantic, key)
    return CONST.SEMANTIC_SET[semantic] and KIND[semantic] == kind
        and type(key) == "string" and key ~= "" and (kind ~= "miner" or not reserved(key))
end

local function tierOf(name)
    local s = normKey(name):gsub("name$", "")
    local suffix = s:match("projectmoduleminer(.*)$") or s
    local mark = suffix:match("mk([i123]+)$") or suffix:match("tier([123])$")
        or suffix:match("t([123])$") or suffix:match("^([i123]+)$")
    return ({i = 1, ii = 2, iii = 3, ["1"] = 1, ["2"] = 2, ["3"] = 3})[mark]
end

local function sortedKeys(t)
    local ks = {}
    for k in pairs(t) do ks[#ks + 1] = k end
    table.sort(ks, function(a, b) return tostring(a) < tostring(b) end)
    return ks
end

local function valuesEqual(a, b)
    if type(a) == "number" and type(b) == "number" then
        local scale = math.max(1, math.abs(a), math.abs(b))
        return math.abs(a - b) <= 1e-6 * scale
    end
    return a == b
end

local function new(env, ctx, devices, alerts, log)
    local self = {}
    local state = {
        pump = {keys = {}, keySet = {}, map = {}, overrides = {}, staleOverrides = {}, announced = false},
        miner = {keys = {}, keySet = {}, map = {}, overrides = {}, staleOverrides = {}, announced = false},
    }

    local function writeLog(msg) if log then log(msg) end end

    local function mapString(map)
        local parts = {}
        for _, sem in ipairs(SEMANTICS) do
            if map[sem] then parts[#parts + 1] = sem .. "=" .. map[sem] end
        end
        if #parts == 0 then return "(无)" end
        return table.concat(parts, ", ")
    end

    local function inferKey(semantic, keys, used)
        local exact, fallback = EXACT[semantic], nil
        for _, k in ipairs(keys) do
            if not used[k] then
                local nk = normKey(k)
                if exact[nk] then return k end
                if KIND[semantic] == "pump" then
                    if nk:find(semantic, 1, true) then fallback = fallback or k end
                elseif not reserved(k) and not nk:find("max", 1, true)
                    and not nk:find("mindistance", 1, true) and not nk:find("minparallel", 1, true)
                    and matches(k, exact) then
                    fallback = fallback or k
                end
            end
        end
        return fallback
    end

    local function resolve(kind, keys, params)
        local ks = state[kind]
        local map, used = {}, {}
        for _, sem in ipairs(SEMANTICS) do
            local k = ks.overrides[sem]
            if k and params[k] ~= nil and not used[k] then
                map[sem], used[k] = k, true
                ks.staleOverrides[k] = nil
            elseif k and params == ks.keySet and not ks.staleOverrides[k] then
                ks.staleOverrides[k] = true
                alerts.raise("PARAM_OVERRIDE_STALE", "warn",
                    kind .. " 校准映射 " .. sem .. " -> " .. tostring(k) .. " 不可用，已回退自动推断",
                    "paramoverride:" .. kind .. ":" .. sem)
            end
        end
        for _, sem in ipairs(SEMANTICS) do
            if KIND[sem] == kind and not map[sem] then
                local k = inferKey(sem, keys, used)
                if k then map[sem], used[k] = k, true end
            end
        end
        return map
    end

    local function rebuildMap(kind)
        local ks = state[kind]
        ks.map = resolve(kind, ks.keys, ks.keySet)
    end

    -- 重新计算某类设备发现到的键并集（多台设备键集不一致时仍能发现全部键）
    local function recomputeKeys(kind)
        local ks = state[kind]
        local set = {}
        for _, r in ipairs(devices.kindList(kind)) do
            if not r.gone then
                for _, k in ipairs(r.lastKeysList or {}) do set[k] = true end
            end
        end
        local union = sortedKeys(set)
        ks.keys = union
        ks.keySet = set
    end

    -- 对单个泵/矿机执行 getParameters 发现键集；键集变化时重建映射并告警
    function self.discover(rec)
        if not rec then return false, "无设备" end
        local ok, params = devices.safe(rec, "getParameters")
        if not ok then
            local err = tostring(params)
            if not err:find("backoff", 1, true) and not rec.gone then
                alerts.raise("PARAM_DISCOVERY", "warn",
                    rec.label .. " 无法读取参数: " .. err, "paramdisc:" .. rec.address)
            end
            return false, err
        end
        if type(params) ~= "table" then return false, "参数表无效" end
        rec.params = cfg.sanitize(params)
        local ks = state[rec.kind]
        if not ks then return true end
        local newKeys = sortedKeys(rec.params)
        local keyStr = table.concat(newKeys, ",")
        if rec.lastKeysStr ~= keyStr then
            local hadKeys = rec.lastKeysStr ~= nil
            rec.lastKeysStr = keyStr
            rec.lastKeysList = newKeys
            local oldUnion = table.concat(ks.keys or {}, ",")
            local oldMap = ks.map
            recomputeKeys(rec.kind)
            local newUnion = table.concat(ks.keys, ",")
            if oldUnion ~= newUnion then
                rebuildMap(rec.kind)
                if ks.sawKeys then
                    local diffs = {}
                    for _, sem in ipairs(SEMANTICS) do
                        if oldMap[sem] ~= ks.map[sem] then
                            diffs[#diffs + 1] = sem .. ":" .. tostring(oldMap[sem]) .. "->" .. tostring(ks.map[sem])
                        end
                    end
                    alerts.raise("PARAM_KEYS_CHANGED", "warn",
                        rec.label .. " 参数键集变化 [" .. (keyStr ~= "" and keyStr or "空") .. "]"
                            .. (#diffs > 0 and (" 映射变化: " .. table.concat(diffs, ", ")) or ""),
                        "paramkeys:" .. rec.kind)
                    writeLog("[参数] " .. rec.label .. " 参数键集变化: " .. (keyStr ~= "" and keyStr or "(空)"))
                else
                    ks.sawKeys = true
                    writeLog("[参数] " .. rec.kind .. " 参数键: " .. (newUnion ~= "" and newUnion or "(空)")
                        .. "；映射: " .. mapString(ks.map))
                end
            elseif hadKeys then
                writeLog("[参数] " .. rec.label .. " 参数键更新: " .. (keyStr ~= "" and keyStr or "(空)"))
            end
        end
        return true
    end

    function self.discoverAll()
        local okAll = true
        for _, kind in ipairs({"pump", "miner"}) do
            for _, rec in ipairs(devices.kindList(kind)) do
                if not rec.gone then
                    local ok = self.discover(rec)
                    okAll = okAll and ok
                end
            end
        end
        return okAll
    end

    -- 周期刷新参数快照 + 检测键集变化
    function self.refresh()
        for _, kind in ipairs({"pump", "miner"}) do
            for _, rec in ipairs(devices.kindList(kind)) do
                if not rec.gone then self.discover(rec) end
            end
            recomputeKeys(kind)
            rebuildMap(kind)
        end
    end

    function self.mapped(kind, semantic)
        local ks = state[kind]
        return ks and ks.map[semantic] or nil
    end

    local function writeKey(rec, key, value)
        local ok, result, err = devices.safe(rec, "setParameter", key, value)
        if not ok or result == false or err then return false, tostring(err or result) end
        local ok2, params = devices.safe(rec, "getParameters")
        if not ok2 or type(params) ~= "table" then
            alerts.raise("PARAM_READBACK", "error",
                rec.label .. " 写参后读回失败(" .. key .. "): " .. tostring(params),
                "readback:" .. rec.address .. ":" .. key)
            return false, "读回失败: " .. tostring(params)
        end
        rec.params = cfg.sanitize(params)
        local actual = params[key]
        if not valuesEqual(actual, value) then
            alerts.raise("PARAM_READBACK", "error",
                string.format("%s 参数 %s 读回不一致：期望 %s 实际 %s",
                    rec.label, key, tostring(value), tostring(actual)),
                "readback:" .. rec.address .. ":" .. key)
            return false, "readback mismatch for " .. key
        end
        return true
    end

    local function parallels(rec, value)
        local tier = rec.tier
        if not tier then
            local ok, name = devices.safe(rec, "getName")
            if ok then tier = tierOf(name) end
        end
        local configured = cfg.CONFIG.MINER_TIER or 1
        local limit = PARALLEL_LIMITS[math.min(tier or configured, configured)] or PARALLEL_LIMITS[1]
        return math.max(1, math.min(limit, math.floor(tonumber(value) or 1)))
    end

    local function setValue(rec, semantic, value)
        local params = rec.params or {}
        local key = resolve(rec.kind, sortedKeys(params), params)[semantic]
        if rec.kind == "miner" and semantic == "parallels" then
            if not key then return true end
            value = parallels(rec, value)
        end
        if not key then return false, "语义 " .. tostring(semantic) .. " 未映射到参数键" end
        return writeKey(rec, key, value)
    end
    self.setValue = setValue

    -- 每台矿机单独解析；启动前和运行中只读复核，停机后才允许写入。
    function self.minerParams(rec, distance, write)
        local ok, err = self.discover(rec)
        if not ok then return false, err end
        if type(distance) ~= "number" or distance < 0 or distance > 300 or distance % 1 ~= 0 then return false, "距离必须为 0 至 300 的整数" end
        local keys = rec.lastKeysList
        local map = resolve("miner", keys, rec.params)
        if not map.distance then return false, "缺少距离映射，请校准 distance" end
        local fields = {}
        for _, key in ipairs(keys) do
            if matches(key, CYCLE) and not normKey(key):find("current", 1, true) then
                local v = rec.params[key]
                local off = false
                if v == 0 or v == 1 then off = 0
                elseif type(v) ~= "boolean" then return false, "无法判断周期开关类型: " .. key end
                fields[#fields + 1] = {key, off}
            end
        end
        fields[#fields + 1] = {map.distance, distance}
        if map.parallels then
            fields[#fields + 1] = {map.parallels, parallels(rec, cfg.CONFIG.MINER_PARALLELS)}
        end
        if write then
            for _, f in ipairs(fields) do
                if not valuesEqual(rec.params[f[1]], f[2]) then
                    ok, err = writeKey(rec, f[1], f[2])
                    if not ok then return false, err end
                end
            end
        end
        for _, f in ipairs(fields) do
            if not valuesEqual(rec.params[f[1]], f[2]) then
                return false, f[1] .. " 期望 " .. tostring(f[2]) .. " 实际 " .. tostring(rec.params[f[1]])
            end
        end
        return true
    end

    -- 对某类设备全部写入语义值；泵沿用原有退避策略。
    function self.setForKind(kind, semantic, value)
        local ks = state[kind]
        if not ks then return false, "未知设备种类: " .. tostring(kind) end
        if not ks.map[semantic] and not (kind == "miner" and semantic == "parallels") then
            return false, "语义 " .. tostring(semantic) .. " 未映射到 " .. tostring(kind) .. " 参数键"
        end
        local recs = devices.kindList(kind)
        local attempted, okAll, firstErr = 0, true, nil
        for _, rec in ipairs(recs) do
            if not rec.gone then
                attempted = attempted + 1
                local ok, err = setValue(rec, semantic, value)
                if not ok then
                    local errStr = tostring(err)
                    if kind == "miner" or not errStr:find("backoff", 1, true) then
                        okAll = false
                        firstErr = firstErr or errStr
                    end
                end
            end
        end
        if attempted == 0 then return false, "无可用设备(" .. kind .. ")" end
        if not okAll then return false, firstErr end
        return true
    end

    -- 校准：param.map 覆盖语义映射
    function self.setMapping(kind, semantic, key)
        local ks = state[kind]
        if not ks then return false, "kind 必须是 pump 或 miner" end
        if kind == "miner" and type(key) == "string" and
            ((semantic == "distance" and matches(key, EXACT.parallels)) or (semantic == "parallels" and matches(key, EXACT.distance))) then
            return false, "采矿距离和并行上限不能互换"
        end
        if not validMapping(kind, semantic, key) then
            return false, "泵仅支持 planet/gas/batch；矿机仅支持 distance/parallels，禁止映射周期或当前值"
        end
        for sem, mapped in pairs(ks.overrides) do
            if sem ~= semantic and key == mapped then return false, "参数键已校准为 " .. sem end
        end
        if #ks.keys == 0 then return false, "尚未发现参数键（无设备或读取失败）" end
        if not ks.keySet[key] then
            return false, "参数键不存在: " .. key .. "（已发现: " .. table.concat(ks.keys, ", ") .. "）"
        end
        ks.overrides[semantic] = key
        ks.staleOverrides[key] = nil
        rebuildMap(kind)
        writeLog("[参数] 校准映射 " .. kind .. "." .. semantic .. " -> " .. key)
        return true
    end

    function self.overrides()
        local out = {pump = {}, miner = {}}
        for _, kind in ipairs({"pump", "miner"}) do
            for sem, key in pairs(state[kind].overrides) do out[kind][sem] = key end
        end
        return out
    end

    function self.setOverrides(data)
        if type(data) ~= "table" then return end
        for _, kind in ipairs({"pump", "miner"}) do
            local ks = state[kind]
            local t = data[kind]
            if type(t) == "table" then
                for sem, key in pairs(t) do
                    if validMapping(kind, sem, key) then
                        ks.overrides[sem] = key
                    end
                end
                if #ks.keys > 0 then rebuildMap(kind) end
            end
        end
    end

    function self.snapshot()
        local function kindSnap(kind)
            local ks = state[kind]
            local map = {}
            for _, sem in ipairs(SEMANTICS) do
                if ks.map[sem] then map[sem] = ks.map[sem] end
            end
            local ov = {}
            for sem, key in pairs(ks.overrides) do ov[sem] = key end
            local keys = {}
            for _, k in ipairs(ks.keys) do
                if kind ~= "miner" or not reserved(k) then keys[#keys + 1] = k end
            end
            return {keys = keys, map = map, overrides = ov}
        end
        return {pump = kindSnap("pump"), miner = kindSnap("miner")}
    end

    return self
end

return {new = new}
