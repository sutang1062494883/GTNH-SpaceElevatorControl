local M = {}

local function valid(stack)
    return type(stack) == "table" and (next(stack) == nil or type(stack.name) == "string")
end

local function bulk(devices, rec, side)
    local ok, proxy, reason = devices.safe(rec.proxy, "getAllStacks", side)
    if not ok or not proxy then return nil, tostring(reason or proxy or "无容器") end
    -- OpenOS 可把 getAll 暴露成带 __call 的表。用点号调用，避免把代理当成第一个实参。
    local success, stacks, err = pcall(function() return proxy.getAll() end)
    if not success or type(stacks) ~= "table" then
        if type(proxy) == "table" and rawget(proxy, 0) ~= nil then return proxy end
        local retry, data = pcall(function() return proxy:getAll() end)
        if retry and type(data) == "table" then return data end
        return nil, tostring(err or stacks or "getAll 无返回值")
    end
    return stacks
end

function M.slot(devices, rec, side, index)
    local ok, stack, reason = devices.safe(rec.proxy, "getStackInSlot", side, index)
    if not ok then return nil, tostring(stack) end
    if stack == nil then return nil, reason end
    if not valid(stack) then return nil, "无效物品数据" end
    if stack.name and stack.name ~= "minecraft:air" then return stack end
end

function M.read(devices, rec, side, deferred)
    local stacks, problem = bulk(devices, rec, side)
    local ok, size, err = devices.safe(rec.proxy, "getInventorySize", side)
    if not ok or type(size) ~= "number" or size < 1 or size % 1 ~= 0 then
        return nil, tostring(err or (not ok and size) or problem or "容器大小不可读")
    end
    local slots = {}
    if stacks then
        -- getAll 为零基，逐槽 API 和物品转移均为一基。非数字元数据不参与扫描。
        for index = 1, size do
            local s = stacks[index - 1]
            if not valid(s) then problem = "批量数据缺少有效槽位 " .. index; break end
            if s.name and s.name ~= "minecraft:air" then slots[index] = s end
        end
        if not problem then return slots, nil, {size = size, method = "批量"} end
    end
    slots = {}
    local info = {size = size, method = "逐槽", reason = problem}
    local function readSlot(index)
        local s, why = M.slot(devices, rec, side, index)
        if why then return nil, "第 " .. index .. " 格：" .. tostring(why) end
        return s
    end
    if deferred then
        info.readSlot = readSlot
        return slots, nil, info
    end
    for index = 1, size do
        local s, why = readSlot(index)
        if why then return nil, why .. "；批量：" .. tostring(problem) end
        slots[index] = s
    end
    return slots, nil, info
end

return M
