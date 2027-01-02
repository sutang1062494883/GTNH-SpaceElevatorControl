-- backend/persistence.lua
-- 原子持久化（tmp + rename）、版本号、.bak 双备份、损坏自动回退。
local unpack = table.unpack or unpack
local cfg = require("config")

local function new(env, ctx, alerts)
    local CONST = cfg.CONST
    local CONFIG = cfg.CONFIG
    local fs = env and env.filesystem
    local self = {}

    local serLib = nil
    do
        local ok, mod = pcall(require, "serialization")
        if ok and type(mod) == "table" and type(mod.serialize) == "function" and type(mod.unserialize) == "function" then
            serLib = mod
        end
    end

    local function now() return tonumber(ctx.now) or 0 end

    local function available()
        if not fs then return false, "无文件系统" end
        if not serLib then return false, "无 serialization 库" end
        return true
    end

    -- OpenOS filesystem.open 返回原始流，read 接受字节数。
    local function readText(path)
        if not fs then return nil end
        local okE, exists = pcall(fs.exists, path)
        if not okE or not exists then return nil end
        local okO, handle = pcall(fs.open, path, "r")
        if not okO or not handle then return nil end
        local read = fs.read or handle.read
        local close = fs.close or handle.close
        local chunks, text = {}, nil
        for _ = 1, 4096 do
            local okR, chunk, err = pcall(read, handle, 2048)
            if not okR or err then break end
            if not chunk or #chunk == 0 then
                text = table.concat(chunks)
                break
            end
            chunks[#chunks + 1] = chunk
        end
        pcall(close, handle)
        return text
    end

    local function writeText(path, text)
        if not fs then return false, "无文件系统" end
        local okO, handle, oerr = pcall(fs.open, path, "w")
        if not okO or not handle then
            return false, "无法打开文件: " .. tostring(path) .. " (" .. tostring(oerr) .. ")"
        end
        local okW, werr = false, nil
        if type(fs.write) == "function" then
            local okCall, res, reason = pcall(fs.write, handle, text)
            if not okCall then
                werr = res
            elseif res == nil or res == false then
                werr = reason or res or "write failed"
            else
                okW = true
            end
            pcall(fs.close, handle)
        elseif type(handle) == "table" and type(handle.write) == "function" then
            local okCall, res, reason = pcall(handle.write, handle, text)
            if not okCall then
                werr = res
            elseif res == nil or res == false then
                werr = reason or res or "write failed"
            else
                okW = true
            end
            if type(handle.close) == "function" then pcall(handle.close, handle) end
        else
            pcall(fs.close, handle)
            werr = "无写入方法"
        end
        if not okW then return false, "写入失败: " .. tostring(werr) end
        return true
    end

    local function tryRename(from, to)
        local ok, res, err = pcall(fs.rename, from, to)
        if not ok then return false, tostring(res) end
        if res == true then return true end
        return false, tostring(err or "rename failed")
    end

    -- 原子写：先写 .tmp，旧文件转 .bak，再把 .tmp 改名为正式文件
    -- keepBak=true 用于从备份修复主文件：覆盖主文件但保留现有 .bak
    local function atomicWrite(path, value, keepBak)
        local okA, aerr = available()
        if not okA then return false, aerr end
        local okS, str = pcall(serLib.serialize, value)
        if not okS or type(str) ~= "string" then return false, "序列化失败: " .. tostring(str) end
        local tmp = path .. ".tmp"
        local okW, werr = writeText(tmp, str)
        if not okW then return false, werr end
        local bak = path .. ".bak"
        local pcallExists = function(p)
            local okE, ex = pcall(fs.exists, p)
            return okE and ex
        end
        if pcallExists(path) and not keepBak then
            if pcallExists(bak) then pcall(fs.remove, bak) end
            local okB = tryRename(path, bak)
            if not okB then pcall(fs.remove, path) end
        end
        local okR, rerr = tryRename(tmp, path)
        if not okR then
            -- 某些实现不能覆盖已存在文件，先删再改名重试一次
            pcall(fs.remove, path)
            okR, rerr = tryRename(tmp, path)
        end
        if not okR then
            pcall(fs.remove, tmp)
            return false, rerr
        end
        return true
    end

    local function validateEnvelope(envData, kind)
        if type(envData) ~= "table" then return false end
        local ver = tonumber(envData.version)
        if not ver or ver < 1 or ver > CONST.PERSIST_VERSION then return false end
        if envData.kind ~= kind then return false end
        if type(envData.data) ~= "table" then return false end
        return true
    end

    local function tryRead(path, kind, validator)
        local text = readText(path)
        if text == nil then return nil, "missing" end
        local ok, val = pcall(serLib.unserialize, text)
        if not ok or type(val) ~= "table" then return nil, "corrupt" end
        if not validateEnvelope(val, kind) then return nil, "corrupt" end
        if validator and not validator(val.data) then return nil, "corrupt" end
        return val.data, "ok"
    end

    local function loadWithFallback(kind, path, label, validator)
        local data, status = tryRead(path, kind, validator)
        local checked, hasBackup = pcall(function() return fs.exists(path .. ".bak") end)
        if status == "missing" and checked and not hasBackup then
            local legacy = kind == "config" and "/elevator_config.dat" or "/elevator_history.dat"
            local prev = legacy:gsub("%.dat$", "_v22.dat")
            local v23 = legacy:gsub("%.dat$", "_v23.dat")
            local v231 = legacy:gsub("%.dat$", "_v231.dat")
            local v232 = legacy:gsub("%.dat$", "_v232.dat")
            local v24 = legacy:gsub("%.dat$", "_v24.dat")
            local v25 = legacy:gsub("%.dat$", "_v25.dat")
            local v251 = legacy:gsub("%.dat$", "_v251.dat")
            local v26 = legacy:gsub("%.dat$", "_v26.dat")
            local v28 = legacy:gsub("%.dat$", "_v28.dat")
            local old = tryRead(v28, kind, validator) or tryRead(v28 .. ".bak", kind, validator)
                or tryRead(v26, kind, validator) or tryRead(v26 .. ".bak", kind, validator)
                or tryRead(v251, kind, validator) or tryRead(v251 .. ".bak", kind, validator)
                or tryRead(v25, kind, validator) or tryRead(v25 .. ".bak", kind, validator)
                or tryRead(v24, kind, validator) or tryRead(v24 .. ".bak", kind, validator)
                or tryRead(v232, kind, validator) or tryRead(v232 .. ".bak", kind, validator)
                or tryRead(v231, kind, validator) or tryRead(v231 .. ".bak", kind, validator)
                or tryRead(v23, kind, validator) or tryRead(v23 .. ".bak", kind, validator)
                or tryRead(prev, kind, validator) or tryRead(prev .. ".bak", kind, validator)
                or tryRead(legacy, kind, validator) or tryRead(legacy .. ".bak", kind, validator)
            if old then return old end
        end
        if status == "ok" then return data end
        if status == "corrupt" then
            alerts.raise("PERSIST_CORRUPT", "error", label .. " 存档损坏，尝试回退备份", "persist_corrupt:" .. path)
        end
        local bakPath = path .. ".bak"
        local bdata, bstatus = tryRead(bakPath, kind, validator)
        if bstatus == "ok" then
            alerts.raise("PERSIST_FALLBACK", "warn", label .. " 已从备份恢复", "persist_fallback:" .. path)
            atomicWrite(path, {
                version = CONST.PERSIST_VERSION,
                kind = kind,
                savedAt = now(),
                data = bdata,
            }, true)
            return bdata
        end
        if status == "corrupt" or bstatus == "corrupt" then
            alerts.raise("PERSIST_REBUILD", "warn", label .. " 无法恢复，已重建", "persist_rebuild:" .. path)
        end
        return nil
    end

    function self.saveConfig(data)
        if type(data) ~= "table" then return false, "配置数据无效" end
        local ok, err = atomicWrite(CONST.CONFIG_FILE, {
            version = CONST.PERSIST_VERSION,
            kind = "config",
            savedAt = now(),
            data = data,
        })
        return ok, err
    end

    function self.loadConfig()
        local validator = function(d)
            return d.targets == nil or type(d.targets) == "table"
        end
        return loadWithFallback("config", CONST.CONFIG_FILE, "目标配置", validator)
    end

    function self.saveHistory(data)
        if type(data) ~= "table" then return false, "历史数据无效" end
        local ok, err = atomicWrite(CONST.HISTORY_FILE, {
            version = CONST.PERSIST_VERSION,
            kind = "history",
            savedAt = now(),
            data = data,
        })
        return ok, err
    end

    -- 读档并对齐时间轴：各序列最新点平移到当前 uptime
    function self.loadHistory()
        local validator = function(d)
            return d.samples == nil or type(d.samples) == "table"
        end
        local data = loadWithFallback("history", CONST.HISTORY_FILE, "历史数据", validator)
        if not data then return nil end
        local tNow = now()
        local function shiftSeries(series, maxPoints)
            if type(series) ~= "table" or #series == 0 then return nil end
            local clean = {}
            for i = 1, #series do
                local p = series[i]
                if type(p) == "table" and tonumber(p.t) then
                    clean[#clean + 1] = p
                end
            end
            if #clean == 0 then return nil end
            while #clean > maxPoints do table.remove(clean, 1) end
            local lastT = tonumber(clean[#clean].t)
            local offset = tNow - lastT
            for i = 1, #clean do clean[i].t = clean[i].t + offset end
            return clean
        end
        data.samples = shiftSeries(data.samples, CONFIG.MAX_HISTORY_POINTS) or {}
        data.hour = shiftSeries(data.hour, CONST.REPORT_CONST.MAX_HOUR_POINTS) or {}
        data.day = shiftSeries(data.day, CONST.REPORT_CONST.MAX_DAY_POINTS) or {}
        data.lastSampleTime = tNow
        data.lastHourAggTime = tNow
        data.lastDayAggTime = tNow
        return data
    end

    function self.available()
        local ok = available()
        return ok
    end

    function self.files()
        return {config = CONST.CONFIG_FILE, history = CONST.HISTORY_FILE}
    end

    return self
end

return {new = new}
