local cfg = require("config")
local CONFIG = cfg.CONFIG
local Inventory = require("backend/inventory")

local function integer(n, min, max)
    return type(n) == "number" and n >= min and n <= max and n % 1 == 0
end

local function validate(args)
    if type(args) ~= "table" then return false, "缺少转运器配置" end
    if args.address ~= nil and (type(args.address) ~= "string" or not args.address:match("^[^%s%c]+$")) then
        return false, "转运器地址无效"
    end
    local d, i, s = args.drone, args.input, args.sample
    if not (integer(d, 0, 5) and integer(i, 0, 5) and integer(s, 0, 5)) then
        return false, "方向必须是 0 至 5 的整数"
    end
    if d == i or d == s or i == s then return false, "无人机箱、输入总线和样品箱须选不同方向" end
    return true
end

local function connected(rec)
    return rec.proxy and not rec.removed and not rec.gone and rec.state ~= "offline"
end

local function reason(err)
    local msg = tostring(err):gsub("%s+", " ")
    if msg:find("no inventory", 1, true) then return "无可用容器" end
    if msg:find("not enabled in config", 1, true) then return "物品检查未开启" end
    if msg:find("invalid slot", 1, true) then return "槽位越界" end
    if msg == "Unknown" then return "容器类型未知" end
    return msg
end

local function new(devices)
    local self = {}
    local address, scans = nil, {}

    local function lookup(addr)
        for _, rec in ipairs(devices.recs("transposer")) do
            if connected(rec) and (rec.address == addr or (not addr and rec.state == "online")) then
                return rec
            end
        end
        return nil, addr and ("转运器离线或不存在：" .. addr:sub(1, 8)) or "无在线转运器"
    end

    local function read(rec, method, ...)
        local ok, value, err = devices.safe(rec.proxy, method, ...)
        if not ok then return nil, reason(value or "读取失败") end
        if value == nil and err then return nil, reason(err) end
        return value
    end

    local function apply(args)
        address = args.address
        CONFIG.SIDE_DRONE, CONFIG.SIDE_INPUT, CONFIG.SIDE_SAMPLE = args.drone, args.input, args.sample
        return true
    end

    function self.load(saved)
        if saved == nil then saved = {drone = 0, input = 1, sample = 2} end
        local ok, err = validate(saved)
        if not ok then return false, err end
        scans = {}
        return apply(saved)
    end

    function self.serialize()
        return {address = address, drone = CONFIG.SIDE_DRONE, input = CONFIG.SIDE_INPUT, sample = CONFIG.SIDE_SAMPLE}
    end

    function self.snapshot()
        local snap = self.serialize()
        snap.list = {}
        local found = false
        for _, rec in ipairs(devices.recs("transposer")) do
            local state = connected(rec) and rec.state or "offline"
            if rec.address == address then found = true end
            if not snap.first and state == "online" then snap.first = rec.address end
            snap.list[#snap.list + 1] = {address = rec.address, state = state,
                faces = state ~= "offline" and cfg.clone(scans[rec.address]) or nil}
        end
        if address and not found then snap.list[#snap.list + 1] = {address = address, state = "offline"} end
        return snap
    end

    function self.scan(addr)
        if type(addr) ~= "string" then return false, "请先选择转运器" end
        local rec, err = lookup(addr)
        if not rec then return false, err end
        local faces = {}
        for side = 0, 5 do
            local size, sizeErr = read(rec, "getInventorySize", side)
            local name, nameErr = read(rec, "getInventoryName", side)
            if not integer(size, 0, 2147483647) then size, sizeErr = nil, sizeErr or "槽位数无效" end
            if type(name) ~= "string" or not name:find("%S") then name, nameErr = nil, nameErr or "容器类型未知" end
            local why = sizeErr or nameErr
            if sizeErr and nameErr and sizeErr ~= nameErr then why = sizeErr .. " / " .. nameErr end
            faces[side + 1] = {side = side, name = name, size = size, error = why}
        end
        scans[addr] = faces
        return true
    end

    function self.configure(args)
        local ok, err = validate(args)
        if not ok then return false, err end
        if not args.address then return false, "请先选择转运器" end
        local rec, why = lookup(args.address)
        if not rec then return false, why end
        return apply(args)
    end

    local function sample(stack, rec, side, index)
        if type(stack) ~= "table" or type(stack.name) ~= "string" or stack.name == "minecraft:air"
            or #stack.name > 160 or not stack.name:match("^[%w_%.%-]+:[%w_%.%-/]+$") then
            return nil, "样品物品 ID 无效"
        end
        if not integer(stack.damage, 0, 2147483647) then return nil, "样品 Damage 无效" end
        if stack.size ~= nil and not integer(stack.size, 1, 2147483647) then return nil, "样品数量无效" end
        local label = stack.label
        if label == nil or label == "" then label = stack.name end
        if type(label) ~= "string" or label:find("%c") or not label:find("%S") then return nil, "样品名称无效" end
        local ores = {}
        if type(stack.oreNames) == "table" then
            for key, value in pairs(stack.oreNames) do
                local ore = type(value) == "string" and value or value == true and key
                if type(ore) == "string" and #ore <= 100 and #ores < 48 then ores[#ores + 1] = ore end
            end
        end
        return {name = stack.name, label = label, damage = math.floor(stack.damage), size = stack.size or 1,
            oreNames = #ores > 0 and ores or nil,
            slot = index, address = rec.address, side = side}
    end

    function self.samples()
        local rec, err = lookup(address)
        if not rec then return nil, err end
        local side = CONFIG.SIDE_SAMPLE
        local slots, why, info = Inventory.read(devices, rec, side, true)
        if not slots then return nil, "样品箱：" .. reason(why) end
        local list = {}
        local function collect(stack, index)
            if not stack then return end
            local entry, problem = sample(stack, rec, side, index)
            if entry then list[#list + 1] = entry
            else info.invalid = (info.invalid or 0) + 1; info.error = "第 " .. index .. " 格：" .. problem end
        end
        if info.readSlot then
            local readOne = info.readSlot
            info.readSlot, info.progress = nil, 0
            function info.advance()
                for i = info.progress + 1, math.min(info.progress + 4, info.size) do
                    local stack, problem = readOne(i)
                    if problem then return nil, "第 " .. i .. " 格：" .. reason(problem) end
                    collect(stack, i)
                    info.progress = i
                end
                return info.progress == info.size
            end
        else
            for i = 1, info.size do collect(slots[i], i) end
        end
        return list, nil, info
    end

    function self.selectSample(entry)
        if type(entry) ~= "table" or not integer(entry.slot, 1, 2147483647) then return nil, "样品槽位无效" end
        local rec, err = lookup(entry.address)
        if not rec then return nil, err end
        if (address and address ~= rec.address) or entry.side ~= CONFIG.SIDE_SAMPLE then return nil, "样品箱已更换，请刷新" end
        local stack, why = Inventory.slot(devices, rec, entry.side, entry.slot)
        if why then return nil, reason(why) end
        if not stack or stack.name ~= entry.name or stack.damage ~= entry.damage then return nil, "样品已取走或更换，请刷新" end
        return sample(stack, rec, entry.side, entry.slot)
    end

    return self
end

return {new = new}
