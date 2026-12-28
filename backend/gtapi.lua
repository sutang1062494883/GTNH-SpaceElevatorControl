-- backend/gtapi.lua
-- gt_machine 新参数 API 适配：getParameters() 发现键 → 语义映射 → setParameter 写后读回校验。
local unpack = table.unpack or unpack
local cfg = require("config")
local CONST = cfg.CONST
local SEMANTICS = CONST.SEMANTICS

-- 键名启发式：先规范化键名（小写、去非字母数字）精确匹配，再子串匹配
local EXACT = {
    planet = {planet = true, planettype = true, planetindex = true},
    gas = {gas = true, gastype = true, gasindex = true, fluid = true, fluidtype = true},
    batch = {batch = true, batchsize = true},
    program = {program = true, programtype = true, programid = true, prog = true},
    oc = {oc = true, overclock = true, overclocking = true, oclevel = true, overclocklevel = true},
}
local SUBSTR = {
    planet = {"planet"},
    gas = {"gas"},
    batch = {"batch"},
    program = {"program", "prog"},
    oc = {"overclock"},
}

local function normKey(k)
    return tostring(k):lower():gsub("[^%w]", "")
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
        local exact = EXACT[semantic]
        for _, k in ipairs(keys) do
            if not used[k] and exact[normKey(k)] then return k end
        end
        for _, sub in ipairs(SUBSTR[semantic] or {}) do
            for _, k in ipairs(keys) do
                if not used[k] and normKey(k):find(sub, 1, true) then return k end
            end
        end
        if semantic == "oc" then
            for _, k in ipairs(keys) do
                local nk = normKey(k)
                if not used[k] and #nk >= 2 and nk:sub(-2) == "oc" then return k end
            end
        end
        return nil
    end

    local function rebuildMap(kind)
        local ks = state[kind]
        local keys = ks.keys or {}
        local map, used = {}, {}
        for _, sem in ipairs(SEMANTICS) do
            local k = ks.overrides[sem]
            if k then
                if ks.keySet[k] then
                    map[sem] = k
                    used[k] = true
                    ks.staleOverrides[k] = nil
                elseif not ks.staleOverrides[k] then
                    ks.staleOverrides[k] = true
                    alerts.raise("PARAM_OVERRIDE_STALE", "warn",
                        kind .. " 校准映射 " .. sem .. " -> " .. tostring(k) .. " 的键不存在，已回退自动推断",
                        "paramoverride:" .. kind .. ":" .. sem)
                end
            end
        end
        for _, sem in ipairs(SEMANTICS) do
            if not map[sem] then
                local k = inferKey(sem, keys, used)
                if k then
                    map[sem] = k
                    used[k] = true
                end
            end
        end
        ks.map = map
    end

    -- 重新计算某类设备发现到的键并集（多台设备键集不一致时仍能发现全部键）
    local function recomputeKeys(kind)
        local ks = state[kind]
        local set = {}
        for _, r in ipairs(devices.kindList(kind)) do
            for _, k in ipairs(r.lastKeysList or {}) do set[k] = true end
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
        end
    end

    function self.mapped(kind, semantic)
        local ks = state[kind]
        return ks and ks.map[semantic] or nil
    end

    -- 该设备实际应写的键：优先语义映射键；若该设备没有此键，则在设备自身键上回退推断
    local function keyForRec(rec, semantic)
        local ks = state[rec.kind]
        local key = ks and ks.map[semantic]
        if key and rec.params and rec.params[key] ~= nil then return key end
        if rec.params then
            local alt = inferKey(semantic, sortedKeys(rec.params), {})
            if alt then return alt end
        end
        return key
    end

    local function setValue(rec, semantic, value)
        local key = keyForRec(rec, semantic)
        if not key then return false, "语义 " .. tostring(semantic) .. " 未映射到参数键" end
        local ok, err = devices.safe(rec, "setParameter", key, value)
        if not ok then return false, tostring(err) end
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
    self.setValue = setValue

    -- 对某类设备全部写入语义值；退避中的设备跳过，真实失败计入失败
    function self.setForKind(kind, semantic, value)
        local ks = state[kind]
        if not ks then return false, "未知设备种类: " .. tostring(kind) end
        if not ks.map[semantic] then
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
                    if not errStr:find("backoff", 1, true) then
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
        if not CONST.SEMANTIC_SET[semantic] then
            return false, "semantic 必须是 planet/gas/batch/program/oc 之一"
        end
        if type(key) ~= "string" or key == "" then return false, "key 必须是非空字符串" end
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
                    if CONST.SEMANTIC_SET[sem] and type(key) == "string" and key ~= "" then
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
            for i, k in ipairs(ks.keys) do keys[i] = k end
            return {keys = keys, map = map, overrides = ov}
        end
        return {pump = kindSnap("pump"), miner = kindSnap("miner")}
    end

    return self
end

return {new = new}
