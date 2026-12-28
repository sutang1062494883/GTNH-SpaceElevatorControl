-- mock/oc.lua
-- OpenComputers 环境的无头模拟：component/event/computer/filesystem/sides/unicode/serialization
-- 以及可注入故障的设备代理（gt_machine / AE 接口 / 等级维护器 / 转运器 / 屏幕 / GPU）。
local unpack = table.unpack or unpack

local M = {}

-- 可变状态表：业务模块 require("component") 等拿到的是引用此表的 stub，reset 就地清空字段
local S = {
    components = {},
    removedStore = {},
    order = {},
    events = {},
    uptime = 0,
    energy = 1e9,
    maxEnergy = 1e9,
    files = {},
    dirs = {},
    gpu = nil,
    emitEvents = false,
    log = {},
}
M.state = S

-- ===== 小工具 =====

local function deepCopy(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, val in pairs(v) do out[k] = deepCopy(val) end
    return out
end

local function sortedKeys(t)
    local ks = {}
    for k in pairs(t) do ks[#ks + 1] = k end
    table.sort(ks, function(a, b) return tostring(a) < tostring(b) end)
    return ks
end

local function utf8Chars(s)
    local chars = {}
    local i = 1
    local len = #s
    while i <= len do
        local b = string.byte(s, i)
        local cl = 1
        if b >= 0xF0 then cl = 4
        elseif b >= 0xE0 then cl = 3
        elseif b >= 0xC0 then cl = 2 end
        chars[#chars + 1] = string.sub(s, i, i + cl - 1)
        i = i + cl
    end
    return chars
end

local function utf8Code(s, i)
    local b = string.byte(s, i)
    if not b then return 0 end
    if b < 0x80 then return b end
    if b < 0xE0 then
        local b2 = string.byte(s, i + 1) or 0
        return (b - 0xC0) * 64 + (b2 - 0x80)
    end
    if b < 0xF0 then
        local b2 = string.byte(s, i + 1) or 0
        local b3 = string.byte(s, i + 2) or 0
        return (b - 0xE0) * 4096 + (b2 - 0x80) * 64 + (b3 - 0x80)
    end
    local b2 = string.byte(s, i + 1) or 0
    local b3 = string.byte(s, i + 2) or 0
    local b4 = string.byte(s, i + 3) or 0
    return (b - 0xF0) * 262144 + (b2 - 0x80) * 4096 + (b3 - 0x80) * 64 + (b4 - 0x80)
end

local function charIsWide(ch)
    local cp = utf8Code(ch, 1)
    if cp >= 0x1100 and cp <= 0x115F then return true end
    if cp >= 0x2E80 and cp <= 0xA4CF then return true end
    if cp >= 0xAC00 and cp <= 0xD7A3 then return true end
    if cp >= 0xF900 and cp <= 0xFAFF then return true end
    if cp >= 0xFE30 and cp <= 0xFE6F then return true end
    if cp >= 0xFF00 and cp <= 0xFF60 then return true end
    if cp >= 0xFFE0 and cp <= 0xFFE6 then return true end
    if cp >= 0x20000 and cp <= 0x3FFFD then return true end
    return false
end

-- ===== unicode stub =====

local unicode = {}
function unicode.len(s) return #utf8Chars(tostring(s or "")) end
function unicode.wlen(s)
    local total = 0
    for _, ch in ipairs(utf8Chars(tostring(s or ""))) do
        total = total + (charIsWide(ch) and 2 or 1)
    end
    return total
end
function unicode.isWide(ch) return charIsWide(tostring(ch or "")) end
function unicode.charWidth(ch) return charIsWide(tostring(ch or "")) and 2 or 1 end
function unicode.sub(s, i, j)
    local chars = utf8Chars(tostring(s or ""))
    local n = #chars
    i = tonumber(i) or 1
    j = tonumber(j) or n
    if i < 0 then i = n + i + 1 end
    if j < 0 then j = n + j + 1 end
    if i < 1 then i = 1 end
    if j > n then j = n end
    if i > j then return "" end
    local out = {}
    for k = i, j do out[#out + 1] = chars[k] end
    return table.concat(out)
end
function unicode.lower(s) return string.lower(tostring(s or "")) end
function unicode.upper(s) return string.upper(tostring(s or "")) end
function unicode.char(cp)
    cp = tonumber(cp) or 0
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
    end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
    end
    return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64,
        0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

-- ===== serialization stub =====

local serialization = {}

local function serValue(v, out, seen)
    local tv = type(v)
    if tv == "nil" then
        out[#out + 1] = "nil"
    elseif tv == "boolean" then
        out[#out + 1] = v and "true" or "false"
    elseif tv == "number" then
        out[#out + 1] = string.format("%.17g", v)
    elseif tv == "string" then
        out[#out + 1] = string.format("%q", v)
    elseif tv == "table" then
        if seen[v] then error("serialization: cycle detected") end
        seen[v] = true
        out[#out + 1] = "{"
        local keys = sortedKeys(v)
        for _, k in ipairs(keys) do
            out[#out + 1] = "["
            serValue(k, out, seen)
            out[#out + 1] = "]="
            serValue(v[k], out, seen)
            out[#out + 1] = ","
        end
        out[#out + 1] = "}"
        seen[v] = nil
    else
        error("serialization: unsupported type " .. tv)
    end
end

function serialization.serialize(v)
    local out = {}
    serValue(v, out, {})
    return table.concat(out)
end

function serialization.unserialize(str)
    if type(str) ~= "string" or #str == 0 then return nil, "empty input" end
    local fn
    if loadstring then
        fn = loadstring("return " .. str)
        if fn and setfenv then setfenv(fn, {}) end
    else
        fn = load("return " .. str, "=mock_unserialize", "t", {})
    end
    if not fn then return nil, "syntax error" end
    local ok, res = pcall(fn)
    if not ok then return nil, tostring(res) end
    return res
end

-- ===== GPU stub =====

local DEFAULT_PALETTE = {
    [0] = 0x000000, [1] = 0x1D2B53, [2] = 0x7E2553, [3] = 0x008751,
    [4] = 0xAB5236, [5] = 0x5F574F, [6] = 0xC2C3C7, [7] = 0xFFF1E8,
    [8] = 0xFF004D, [9] = 0xFFA300, [10] = 0xFFEC27, [11] = 0x00E436,
    [12] = 0x29ADFF, [13] = 0x83769C, [14] = 0xFF77A8, [15] = 0xFFCCAA,
}

local function newGrid(w, h, fg, bg)
    local grid = {}
    for y = 1, h do
        local row = {}
        for x = 1, w do
            row[x] = {c = " ", fg = fg or 0xFFFFFF, fgPal = nil, bg = bg or 0x000000, bgPal = nil}
        end
        grid[y] = row
    end
    return grid
end

local function resizeGrid(old, oldW, oldH, w, h)
    local grid = newGrid(w, h)
    if old then
        for y = 1, math.min(h, oldH or 0) do
            for x = 1, math.min(w, oldW or 0) do
                if old[y] and old[y][x] then
                    local c = old[y][x]
                    local d = grid[y][x]
                    d.c = c.c; d.fg = c.fg; d.fgPal = c.fgPal; d.bg = c.bg; d.bgPal = c.bgPal
                end
            end
        end
    end
    return grid
end

local function newGpuState(opts)
    opts = opts or {}
    return {
        totalMemory = opts.totalMemory or 24000,
        maxW = opts.gpuW or 160,
        maxH = opts.gpuH or 50,
        maxDepth = opts.gpuDepth or 8,
        depth = opts.gpuDepth or 8,
        w = 0, h = 0,
        viewportW = 0, viewportH = 0,
        bound = nil,
        buffers = {},
        active = 0,
        palette = deepCopy(DEFAULT_PALETTE),
        fg = 0xFFFFFF, fgPal = nil,
        bg = 0x000000, bgPal = nil,
        screenCells = nil,
        screenDepth = opts.screenDepth or 4,
        callLog = {},
        callCount = 0,
        blits = {},
        energySpent = 0,
        energyPerCell = opts.energyPerCell or 0.01,
        budget = opts.budget or 60000,
        budgetWindowStart = 0,
        budgetUsed = 0,
        budgetExceeded = 0,
    }
end

local function gpuImpl(g)
    local impl = {}

    local function resolveIndex(idx)
        if idx == 0 then
            if not g.bound then return nil, nil, nil, true, "no screen" end
            return g.screenCells, g.w, g.h, true
        end
        local b = g.buffers[idx]
        if not b then return nil, nil, nil, false, "invalid buffer index" end
        return b.cells, b.w, b.h, false
    end

    local function activeTarget()
        return resolveIndex(g.active)
    end

    local function chargeScreen(cells)
        if cells <= 0 then return true end
        local cost = cells * g.energyPerCell
        if S.energy < cost then return nil, "not enough energy" end
        local t = S.uptime
        if t - g.budgetWindowStart >= 1 then
            g.budgetWindowStart = t
            g.budgetUsed = 0
        end
        if g.budgetUsed + cells > g.budget then
            g.budgetExceeded = g.budgetExceeded + 1
            return nil, "not enough budget"
        end
        g.budgetUsed = g.budgetUsed + cells
        S.energy = S.energy - cost
        g.energySpent = g.energySpent + cost
        return true
    end

    local function touchTarget()
        if g.active == 0 and not g.bound then return "no screen" end
        if g.active ~= 0 and not g.buffers[g.active] then return "invalid buffer index" end
        return nil
    end

    function impl.allocateBuffer(self, width, height)
        width = width and math.floor(tonumber(width) or 0) or g.maxW
        height = height and math.floor(tonumber(height) or 0) or g.maxH
        if width <= 0 or height <= 0 then
            return nil, "invalid page dimensions: must be greater than zero"
        end
        local used = 0
        for _, b in pairs(g.buffers) do used = used + b.w * b.h end
        if used + width * height > g.totalMemory then
            return nil, "not enough video memory"
        end
        local idx = 1
        while g.buffers[idx] do idx = idx + 1 end
        local depth = g.maxDepth
        if g.active ~= 0 and g.buffers[g.active] then depth = g.buffers[g.active].depth or depth end
        g.buffers[idx] = {w = width, h = height, depth = depth, cells = newGrid(width, height, g.fg, g.bg)}
        return idx
    end

    function impl.freeBuffer(self, index)
        if index == nil then index = g.active end
        if index == 0 or not g.buffers[index] then return nil, "no buffer at index" end
        g.buffers[index] = nil
        if g.active == index then g.active = 0 end
        return true
    end

    function impl.freeAllBuffers(self)
        local n = 0
        for k in pairs(g.buffers) do
            g.buffers[k] = nil
            n = n + 1
        end
        g.active = 0
        return n
    end

    function impl.buffers(self)
        local out = {}
        for k in pairs(g.buffers) do out[#out + 1] = k end
        table.sort(out)
        return out
    end

    function impl.freeMemory(self)
        local used = 0
        for _, b in pairs(g.buffers) do used = used + b.w * b.h end
        return g.totalMemory - used
    end

    function impl.totalMemory(self) return g.totalMemory end

    function impl.setActiveBuffer(self, index)
        if index ~= 0 and not g.buffers[index] then return nil, "invalid buffer index" end
        local prev = g.active
        g.active = index
        return prev
    end

    function impl.getActiveBuffer(self) return g.active end

    function impl.getBufferSize(self, index)
        local idx = index or g.active
        if idx == 0 then
            if not g.bound then return nil, "no screen" end
            return g.w, g.h
        end
        local b = g.buffers[idx]
        if not b then return nil, "invalid buffer index" end
        return b.w, b.h
    end

    function impl.getResolution(self)
        local _, w, h, _, err = activeTarget()
        if not w then return nil, err end
        return w, h
    end

    function impl.getViewport(self)
        local isScreen, w, h, _, err = activeTarget()
        if not w then return nil, err end
        if isScreen then return g.viewportW or w, g.viewportH or h end
        return h, w
    end

    function impl.getDepth(self)
        local _, _, _, isScreen, err = activeTarget()
        if err then return nil, err end
        if isScreen then return g.depth end
        local b = g.buffers[g.active]
        return b and b.depth or g.depth
    end

    -- 屏幕物理上限（显卡上限与所绑屏幕上限取较小值；未绑屏返回 nil）
    local function screenMaxRes()
        local rec = g.bound and S.components[g.bound]
        local info = rec and rec.screen
        if not info then return g.maxW, g.maxH end
        return math.min(g.maxW, info.maxW or g.maxW), math.min(g.maxH, info.maxH or g.maxH)
    end

    local function screenMaxDepth()
        local rec = g.bound and S.components[g.bound]
        local info = rec and rec.screen
        if not info then return g.maxDepth end
        return math.min(g.maxDepth, info.maxDepth or g.maxDepth)
    end

    function impl.maxResolution(self)
        if g.active == 0 then
            if not g.bound then return nil, "no screen" end
            return screenMaxRes()
        end
        local b = g.buffers[g.active]
        if not b then return nil, "invalid buffer index" end
        return math.min(g.maxW, b.w), math.min(g.maxH, b.h)
    end

    function impl.maxDepth(self)
        if g.active == 0 then
            if not g.bound then return nil, "no screen" end
            return screenMaxDepth()
        end
        local b = g.buffers[g.active]
        if not b then return nil, "invalid buffer index" end
        return math.min(g.maxDepth, b.depth or g.maxDepth)
    end

    function impl.setResolution(self, width, height)
        width, height = tonumber(width), tonumber(height)
        if not width or not height or width <= 0 or height <= 0 then
            return nil, "unsupported resolution"
        end
        if g.active == 0 then
            if not g.bound then return nil, "no screen" end
            local capW, capH = screenMaxRes()
            if width > capW or height > capH then return nil, "unsupported resolution" end
            local changed = (g.w ~= width or g.h ~= height)
            g.screenCells = resizeGrid(g.screenCells, g.w, g.h, width, height)
            g.w, g.h = width, height
            g.viewportW, g.viewportH = width, height
            return changed
        end
        if width > g.maxW or height > g.maxH then return nil, "unsupported resolution" end
        return false
    end

    function impl.setViewport(self, width, height)
        width, height = tonumber(width), tonumber(height)
        if not width or not height or width <= 0 or height <= 0 then
            return nil, "unsupported viewport size"
        end
        if g.active == 0 then
            if not g.bound then return nil, "no screen" end
            local capW, capH = screenMaxRes()
            if width > capW or height > capH then return nil, "unsupported viewport size" end
            if width > g.w or height > g.h then return nil, "unsupported viewport size" end
            local changed = (g.viewportW ~= width or g.viewportH ~= height)
            g.viewportW, g.viewportH = width, height
            return changed
        end
        if width > g.maxW or height > g.maxH then return nil, "unsupported viewport size" end
        return false
    end

    function impl.setDepth(self, depth)
        if depth ~= 1 and depth ~= 4 and depth ~= 8 then return nil, "unsupported depth" end
        local names = {[1] = "OneBit", [4] = "FourBit", [8] = "EightBit"}
        if g.active == 0 then
            if not g.bound then return nil, "no screen" end
            if depth > screenMaxDepth() then return nil, "unsupported depth" end
            local old = g.depth
            g.depth = depth
            return names[old]
        end
        if depth > g.maxDepth then return nil, "unsupported depth" end
        local b = g.buffers[g.active]
        if not b then return nil, "invalid buffer index" end
        local old = b.depth or g.depth
        b.depth = depth
        return names[old]
    end

    function impl.bind(self, address, reset)
        local rec = S.components[address]
        if not rec then return nil, "invalid address" end
        if rec.type ~= "screen" then return nil, "not a screen" end
        if reset ~= false then
            local sm = rec.screen or {}
            g.bound = address
            g.w = math.min(g.maxW, sm.maxW or g.maxW)
            g.h = math.min(g.maxH, sm.maxH or g.maxH)
            g.depth = math.min(g.maxDepth, sm.maxDepth or g.maxDepth)
            g.fg = 0xFFFFFF; g.fgPal = nil
            g.bg = 0x000000; g.bgPal = nil
            g.viewportW, g.viewportH = g.w, g.h
            g.screenCells = newGrid(g.w, g.h)
        else
            g.bound = address
            g.screenCells = g.screenCells or newGrid(g.w, g.h)
        end
        return true
    end

    function impl.getScreen(self)
        if g.bound then return g.bound end
        return nil, "no screen"
    end

    function impl.getForeground(self)
        local e = touchTarget()
        if e then return nil, e end
        return g.fg, g.fgPal
    end

    function impl.getBackground(self)
        local e = touchTarget()
        if e then return nil, e end
        return g.bg, g.bgPal
    end

    function impl.setForeground(self, value, palette)
        local e = touchTarget()
        if e then return nil, e end
        local oldV, oldP = g.fg, g.fgPal
        if palette then
            local d = impl.getDepth(self)
            if d == 1 then return nil, "color palette not supported" end
            if type(value) ~= "number" or value < 0 or value > 15 then error("invalid palette index") end
            g.fg = value
            g.fgPal = value
        else
            g.fg = value
            g.fgPal = nil
        end
        return oldV, oldP
    end

    function impl.setBackground(self, value, palette)
        local e = touchTarget()
        if e then return nil, e end
        local oldV, oldP = g.bg, g.bgPal
        if palette then
            local d = impl.getDepth(self)
            if d == 1 then return nil, "color palette not supported" end
            if type(value) ~= "number" or value < 0 or value > 15 then error("invalid palette index") end
            g.bg = value
            g.bgPal = value
        else
            g.bg = value
            g.bgPal = nil
        end
        return oldV, oldP
    end

    function impl.getPaletteColor(self, index)
        local e = touchTarget()
        if e then return nil, e end
        local d = impl.getDepth(self)
        if d == 1 then return nil, "palette not available" end
        index = tonumber(index)
        if not index or index < 0 or index > 15 then error("invalid palette index") end
        return g.palette[index]
    end

    function impl.setPaletteColor(self, index, color)
        local e = touchTarget()
        if e then return nil, e end
        local d = impl.getDepth(self)
        if d == 1 then return nil, "palette not available" end
        index = tonumber(index)
        if not index or index < 0 or index > 15 then error("invalid palette index") end
        local old = g.palette[index]
        g.palette[index] = color
        return old
    end

    function impl.set(self, x, y, value, vertical)
        x = math.floor(tonumber(x) or 0)
        y = math.floor(tonumber(y) or 0)
        value = tostring(value or "")
        local grid, w, h, isScreen, err = activeTarget()
        if not grid then return nil, err end
        local chars = utf8Chars(value)
        if isScreen then
            local okc, cerr = chargeScreen(#chars)
            if not okc then return nil, cerr end
        end
        for i, ch in ipairs(chars) do
            local cx, cy = x + i - 1, y
            if vertical then cx, cy = x, y + i - 1 end
            if cx >= 1 and cy >= 1 and cx <= w and cy <= h then
                local cell = grid[cy][cx]
                cell.c = ch
                cell.fg = g.fg; cell.fgPal = g.fgPal
                cell.bg = g.bg; cell.bgPal = g.bgPal
            end
        end
        return true
    end

    function impl.get(self, x, y)
        local grid, w, h, _, err = activeTarget()
        if not grid then return nil, err end
        if x < 1 or y < 1 or x > w or y > h then error("index out of bounds") end
        local c = grid[y][x]
        return c.c, c.fg, c.bg, c.fgPal, c.bgPal
    end

    function impl.fill(self, x, y, width, height, char)
        local grid, tw, th, isScreen, err = activeTarget()
        if not grid then return nil, err end
        char = tostring(char or " ")
        if #utf8Chars(char) ~= 1 then return nil, "invalid fill value" end
        x = math.floor(tonumber(x) or 1)
        y = math.floor(tonumber(y) or 1)
        width = math.floor(tonumber(width) or 0)
        height = math.floor(tonumber(height) or 0)
        if width <= 0 or height <= 0 then return true end
        local x1, y1 = math.max(1, x), math.max(1, y)
        local x2, y2 = math.min(tw, x + width - 1), math.min(th, y + height - 1)
        local area = 0
        if x2 >= x1 and y2 >= y1 then area = (x2 - x1 + 1) * (y2 - y1 + 1) end
        if isScreen then
            local okc, cerr = chargeScreen(area)
            if not okc then return nil, cerr end
        end
        for yy = y1, y2 do
            local row = grid[yy]
            for xx = x1, x2 do
                local cell = row[xx]
                cell.c = char
                cell.fg = g.fg; cell.fgPal = g.fgPal
                cell.bg = g.bg; cell.bgPal = g.bgPal
            end
        end
        return true
    end

    function impl.copy(self, x, y, width, height, tx, ty)
        local grid, tw, th, isScreen, err = activeTarget()
        if not grid then return nil, err end
        x = math.floor(tonumber(x) or 1)
        y = math.floor(tonumber(y) or 1)
        width = math.floor(tonumber(width) or 0)
        height = math.floor(tonumber(height) or 0)
        tx = math.floor(tonumber(tx) or 0)
        ty = math.floor(tonumber(ty) or 0)
        if width <= 0 or height <= 0 or (tx == 0 and ty == 0) then return true end
        local temp = {}
        for j = 0, height - 1 do
            for i = 0, width - 1 do
                local sx, sy = x + i, y + j
                local dx, dy = sx + tx, sy + ty
                if sx >= 1 and sy >= 1 and sx <= tw and sy <= th and dx >= 1 and dy >= 1 and dx <= tw and dy <= th then
                    temp[#temp + 1] = {dx = dx, dy = dy, cell = deepCopy(grid[sy][sx])}
                end
            end
        end
        if isScreen then
            local okc, cerr = chargeScreen(#temp)
            if not okc then return nil, cerr end
        end
        for _, it in ipairs(temp) do
            local d = grid[it.dy][it.dx]
            local c = it.cell
            d.c = c.c; d.fg = c.fg; d.fgPal = c.fgPal; d.bg = c.bg; d.bgPal = c.bgPal
        end
        return true
    end

    function impl.bitblt(self, dst, col, row, width, height, src, fromCol, fromRow)
        dst = dst or 0
        src = src or g.active
        local srcGrid, sw, sh, _, serr = resolveIndex(src)
        if not srcGrid then return nil, serr end
        local dstGrid, dw, dh, dstIsScreen, derr = resolveIndex(dst)
        if not dstGrid then return nil, derr end
        col = math.floor(tonumber(col) or 1)
        row = math.floor(tonumber(row) or 1)
        fromCol = math.floor(tonumber(fromCol) or 1)
        fromRow = math.floor(tonumber(fromRow) or 1)
        width = math.floor(tonumber(width) or dw)
        height = math.floor(tonumber(height) or dh)
        width = math.max(0, width)
        height = math.max(0, height)
        local temp = {}
        for j = 0, height - 1 do
            for i = 0, width - 1 do
                local sx, sy = fromCol + i, fromRow + j
                local dx, dy = col + i, row + j
                if sx >= 1 and sy >= 1 and sx <= sw and sy <= sh and dx >= 1 and dy >= 1 and dx <= dw and dy <= dh then
                    temp[#temp + 1] = {dx = dx, dy = dy, cell = deepCopy(srcGrid[sy][sx])}
                end
            end
        end
        if dstIsScreen then
            local okc, cerr = chargeScreen(#temp)
            if not okc then
                if dst == 0 then
                    g.blits[#g.blits + 1] = {
                        col = col, row = row, w = width, h = height,
                        src = src, fromCol = fromCol, fromRow = fromRow,
                        t = S.uptime, ok = false, err = cerr,
                    }
                end
                return nil, cerr
            end
        end
        for _, it in ipairs(temp) do
            local d = dstGrid[it.dy][it.dx]
            local c = it.cell
            d.c = c.c; d.fg = c.fg; d.fgPal = c.fgPal; d.bg = c.bg; d.bgPal = c.bgPal
        end
        if dst == 0 then
            g.blits[#g.blits + 1] = {
                col = col, row = row, w = width, h = height,
                src = src, fromCol = fromCol, fromRow = fromRow,
                t = S.uptime, ok = true,
            }
        end
        return true
    end

    return impl
end

-- 代理方法包装：同时支持 dot 调用 proxy.m(args)（OC 真实调用方式）与 colon 调用 proxy:m(args)
local function wrapMethod(rec, proxy, name, fn, onCall)
    return function(a, ...)
        if rec.removed then error("component not connected: " .. rec.address) end
        if rec.fault then error(rec.fault) end
        rec.callCount = (rec.callCount or 0) + 1
        if onCall then onCall(name) end
        if a == proxy then return fn(proxy, ...) end
        return fn(proxy, a, ...)
    end
end

local function installGpuComponent(g)
    local impl = gpuImpl(g)
    local proxy, rec = M.addComponent("gpu0", "gpu", impl)
    rec.gpu = g
    -- 记录方法调用日志（不改变行为）
    local function onCall(name)
        g.callCount = g.callCount + 1
        if #g.callLog < 4000 then
            g.callLog[#g.callLog + 1] = {m = name, t = S.uptime}
        end
    end
    for name, fn in pairs(impl) do
        proxy[name] = wrapMethod(rec, proxy, name, fn, onCall)
    end
    return proxy, rec
end

-- ===== 通用组件代理包装 =====

local function makeProxy(rec)
    local proxy = {address = rec.address, type = rec.type}
    return proxy
end

local function bindImpl(rec, impl)
    local proxy = rec.proxy
    for k, v in pairs(impl) do
        if type(v) == "function" then
            proxy[k] = wrapMethod(rec, proxy, k, v, nil)
        else
            proxy[k] = v
        end
    end
end

function M.addComponent(address, ctype, impl, extra)
    local rec = {address = address, type = ctype, removed = false, fault = nil, callCount = 0}
    rec.proxy = makeProxy(rec)
    bindImpl(rec, impl or {})
    if extra then
        for k, v in pairs(extra) do rec[k] = v end
    end
    S.components[address] = rec
    local exists = false
    for _, a in ipairs(S.order) do if a == address then exists = true break end end
    if not exists then S.order[#S.order + 1] = address end
    if S.emitEvents then M.pushEvent("component_added", address, ctype) end
    return rec.proxy, rec
end

function M.removeComponent(address)
    local rec = S.components[address]
    if not rec then return false end
    rec.removed = true
    S.components[address] = nil
    S.removedStore[address] = rec
    for i, a in ipairs(S.order) do
        if a == address then table.remove(S.order, i) break end
    end
    if S.emitEvents then M.pushEvent("component_removed", address, rec.type) end
    return true
end

function M.restoreComponent(address)
    local rec = S.removedStore[address]
    if not rec then return nil end
    rec.removed = false
    S.components[address] = rec
    S.removedStore[address] = nil
    local exists = false
    for _, a in ipairs(S.order) do if a == address then exists = true break end end
    if not exists then S.order[#S.order + 1] = address end
    if S.emitEvents then M.pushEvent("component_added", address, rec.type) end
    return rec.proxy, rec
end

function M.findRec(address) return S.components[address] end

function M.faultComponent(address, errMsg)
    local rec = S.components[address]
    if rec then rec.fault = errMsg or "component disconnected" end
    return rec ~= nil
end

function M.clearFault(address)
    local rec = S.components[address]
    if rec then rec.fault = nil end
    return rec ~= nil
end

-- ===== 专用设备工厂 =====

-- gt_machine：新参数 API（getParameters / setParameter）
function M.addGtMachine(address, name, params, opts)
    opts = opts or {}
    local machine = {
        name = name,
        params = deepCopy(params or {}),
        workAllowed = opts.workAllowed ~= false,
        active = opts.active ~= false,
        stuck = opts.stuck and true or false,
        ignoreWrites = opts.ignoreWrites and true or false,
        readBackOverride = opts.readBackOverride,
        writeCount = 0,
        setWorkCount = 0,
        setCalls = {},
    }
    local impl = {}
    function impl.getName(self) return machine.name end
    function impl.getParameters(self) return deepCopy(machine.params) end
    function impl.setParameter(self, key, val)
        machine.setCalls[#machine.setCalls + 1] = {key = key, val = val}
        local keys = sortedKeys(machine.params)
        if machine.params[key] == nil then
            error("unknown parameter key: " .. tostring(key) .. "; available: " .. table.concat(keys, ", "))
        end
        local curType = type(machine.params[key])
        if type(val) ~= curType then
            error("invalid value for parameter " .. tostring(key) .. ": expected " .. curType .. ", got " .. type(val))
        end
        machine.writeCount = machine.writeCount + 1
        if not machine.ignoreWrites then
            machine.params[key] = val
        end
        if machine.readBackOverride and machine.readBackOverride[key] ~= nil then
            machine.params[key] = machine.readBackOverride[key]
        end
    end
    function impl.setWorkAllowed(self, allowed)
        if type(allowed) ~= "boolean" then return end
        machine.setWorkCount = machine.setWorkCount + 1
        machine.workAllowed = allowed
        if allowed then
            machine.active = true
        elseif not machine.stuck then
            machine.active = false
        end
    end
    function impl.isMachineActive(self) return machine.active end
    function impl.isWorkAllowed(self) return machine.workAllowed end
    function impl.hasWork(self) return machine.active end
    function impl.getWorkProgress(self) return 0 end
    function impl.getWorkMaxProgress(self) return 100 end
    local proxy, rec = M.addComponent(address, "gt_machine", impl)
    rec.machine = machine
    return proxy, rec
end

local function ensureSlot(slots, slot)
    if type(slot) ~= "number" or slot < 1 or slot > 5 or math.floor(slot) ~= slot then
        error("Invalid slot")
    end
    return slots
end

-- level_maintainer：5 槽位请求器
function M.addMaintainer(address, slots)
    local st = {slots = slots or {}, active = true}
    local impl = {}
    function impl.active(self) return st.active end
    function impl.getSlot(self, slot)
        ensureSlot(st.slots, slot)
        local s = st.slots[slot]
        if not s then return nil end
        return deepCopy(s)
    end
    function impl.isEnable(self, slot)
        ensureSlot(st.slots, slot)
        local s = st.slots[slot]
        if not s then return nil, "unknown error" end
        return s.isEnable and true or false
    end
    function impl.setEnable(self, slot, value)
        ensureSlot(st.slots, slot)
        if type(value) ~= "boolean" then error("bad argument: expected boolean") end
        local s = st.slots[slot]
        if s then s.isEnable = value end
        return true
    end
    function impl.isDone(self, slot)
        ensureSlot(st.slots, slot)
        local s = st.slots[slot]
        if not s then return true end
        return s.isDone and true or false
    end
    local proxy, rec = M.addComponent(address, "level_maintainer", impl)
    rec.slots = st.slots
    return proxy, rec
end

-- AE 接口（me_interface / fluid_interface 共用实现）
function M.addAEInterface(address, ctype, data)
    data = data or {}
    local st = {items = data.items or {}, fluids = data.fluids or {}}
    local impl = {}
    function impl.getItemsInNetwork(self, filter)
        local out = {}
        for _, s in ipairs(st.items) do
            local ok = true
            if type(filter) == "table" then
                for k, v in pairs(filter) do
                    if s[k] ~= v then ok = false break end
                end
            end
            if ok then out[#out + 1] = deepCopy(s) end
        end
        return out
    end
    function impl.getItemInNetwork(self, name, damage)
        damage = damage or 0
        for _, s in ipairs(st.items) do
            if s.name == name and (s.damage or 0) == damage then
                local c = deepCopy(s); c.isCraftable = false
                return c
            end
        end
        return nil
    end
    function impl.getFluidsInNetwork(self)
        local out = {}
        for _, f in ipairs(st.fluids) do
            local c = deepCopy(f)
            if c.size == nil then c.size = c.amount or 0 end
            c.isCraftable = false
            out[#out + 1] = c
        end
        return out
    end
    function impl.getFluidInNetwork(self, name)
        local query = type(name) == "table" and name.name or name
        for _, f in ipairs(st.fluids) do
            if f.name == query then
                local c = deepCopy(f)
                if c.size == nil then c.size = c.amount or 0 end
                c.isCraftable = false
                return c
            end
        end
        return nil
    end
    local proxy, rec = M.addComponent(address, ctype, impl)
    rec.items = st.items
    rec.fluids = st.fluids
    return proxy, rec
end

-- 转运器：容器按方向编号存储，槽位数组 1 起
function M.addTransposer(address, containers)
    local st = {containers = containers or {}}
    local impl = {}
    local function copyStack(s)
        if not s then return nil end
        if next(s) == nil then return {} end
        return deepCopy(s)
    end
    function impl.getAllStacks(self, side)
        local c = st.containers[side]
        if not c then return nil, "no inventory" end
        local obj = {}
        function obj.count(self2) return #c end
        function obj.reset(self2) end
        function obj.getAll(self2)
            local out = {}
            for i = 1, #c do
                out[i - 1] = copyStack(c[i])
            end
            return out
        end
        return obj
    end
    function impl.getStackInSlot(self, side, slot)
        local c = st.containers[side]
        if not c then return nil, "no inventory" end
        if slot < 1 or slot > #c then
            if slot < 1 then error("invalid slot") end
            return nil
        end
        local s = c[slot]
        if not s or next(s) == nil then return nil end
        return deepCopy(s)
    end
    function impl.getInventorySize(self, side)
        local c = st.containers[side]
        if not c then return nil, "no inventory" end
        return #c
    end
    local function takeFrom(src, count, srcSlot)
        local moved = {}
        local remain = count
        local function takeSlot(idx)
            local stack = src[idx]
            if not stack or next(stack) == nil or remain <= 0 then return end
            local n = math.min(remain, stack.size or 0)
            if n <= 0 then return end
            moved[#moved + 1] = {name = stack.name, damage = stack.damage or 0, size = n}
            stack.size = (stack.size or 0) - n
            remain = remain - n
            if stack.size <= 0 then table.remove(src, idx) end
        end
        if srcSlot then
            if srcSlot < 1 then error("invalid slot") end
            takeSlot(srcSlot)
        else
            local idx = 1
            while idx <= #src and remain > 0 do
                local before = #src
                takeSlot(idx)
                if #src == before then idx = idx + 1 end
            end
        end
        return moved
    end
    local function putInto(dst, moved)
        local added = 0
        for _, m in ipairs(moved) do
            local placed = false
            for _, stack in ipairs(dst) do
                if stack.name == m.name and (stack.damage or 0) == m.damage then
                    stack.size = (stack.size or 0) + m.size
                    placed = true
                    break
                end
            end
            if not placed then dst[#dst + 1] = {name = m.name, damage = m.damage, size = m.size} end
            added = added + m.size
        end
        return added
    end
    function impl.transferItem(self, sourceSide, sinkSide, count, sourceSlot)
        local src = st.containers[sourceSide]
        local dst = st.containers[sinkSide]
        if not src or not dst then
            if sourceSlot then error("no inventory") end
            return nil, "no inventory"
        end
        count = math.min(64, math.max(0, tonumber(count) or 64))
        if count <= 0 then return 0 end
        local moved = takeFrom(src, count, sourceSlot)
        return putInto(dst, moved)
    end
    local proxy, rec = M.addComponent(address, "transposer", impl)
    rec.containers = st.containers
    return proxy, rec
end

function M.addScreen(address, maxW, maxH, maxDepth)
    local info = {maxW = maxW or 160, maxH = maxH or 50, maxDepth = maxDepth or 4, on = true}
    local impl = {}
    function impl.isOn(self) return info.on end
    function impl.turnOn(self) info.on = true; return false, true end
    function impl.turnOff(self) info.on = false; return false, false end
    function impl.getAspectRatio(self) return 1, 1 end
    function impl.getKeyboards(self) return {} end
    function impl.isPrecise(self) return false end
    function impl.setPrecise(self, v) return false end
    function impl.isTouchModeInverted(self) return false end
    function impl.setTouchModeInverted(self, v) return false end
    local proxy, rec = M.addComponent(address, "screen", impl)
    rec.screen = info
    return proxy, rec
end

-- ===== computer / event / component / filesystem / sides =====

local computer = {}
function computer.uptime() return S.uptime end
function computer.energy() return S.energy end
function computer.maxEnergy() return S.maxEnergy end
function computer.beep() end
function computer.freeMemory() return 1000000 end
function computer.totalMemory() return 2000000 end
function computer.isRunning() return true end
function computer.pushSignal(name, ...) M.pushEvent(name, ...) end

local event = {}
function event.pull(timeout)
    if #S.events == 0 then
        if timeout then S.uptime = S.uptime + (tonumber(timeout) or 0) end
        return nil
    end
    local e = table.remove(S.events, 1)
    return unpack(e, 1, e.n)
end
function event.push(name, ...)
    M.pushEvent(name, ...)
end

local component = {}
function component.list(ctype)
    local addrs = {}
    for _, addr in ipairs(S.order) do
        local rec = S.components[addr]
        if rec then
            if ctype == nil or rec.type == ctype then
                addrs[#addrs + 1] = addr
            end
        end
    end
    local i = 0
    return function()
        i = i + 1
        local a = addrs[i]
        if not a then return nil end
        local rec = S.components[a]
        if not rec then return nil end
        return a, rec.type
    end
end
function component.proxy(address)
    local rec = S.components[address]
    if not rec then error("no such component: " .. tostring(address)) end
    return rec.proxy
end
function component.isAvailable(ctype)
    for _, addr in ipairs(S.order) do
        local rec = S.components[addr]
        if rec and rec.type == ctype then return rec.proxy end
    end
    return nil
end
setmetatable(component, {
    __index = function(_, k)
        if type(k) ~= "string" then return nil end
        for _, addr in ipairs(S.order) do
            local rec = S.components[addr]
            if rec and rec.type == k then return rec.proxy end
        end
        return nil
    end,
})

local filesystem = {}

local function checkHandle(handle, mode)
    if type(handle) ~= "table" or handle.closed then return nil, "bad file descriptor" end
    if mode and handle.mode ~= mode then
        if mode == "write" and (handle.mode == "w" or handle.mode == "a") then return true end
        return nil, "bad file descriptor"
    end
    return true
end

local function normPath(path)
    path = tostring(path or ""):gsub("//+", "/")
    if #path > 1 and path:sub(-1) == "/" then path = path:sub(1, -2) end
    return path
end
function filesystem.exists(path)
    path = normPath(path)
    return S.files[path] ~= nil or S.dirs[path] == true
end
function filesystem.isDirectory(path)
    path = normPath(path)
    return path == "/" or path == "" or S.dirs[path] == true
end
function filesystem.size(path)
    local c = S.files[normPath(path)]
    if c == nil then return 0 end
    return #c
end
function filesystem.lastModified(path) return S.uptime end
function filesystem.makeDirectory(path)
    path = normPath(path)
    if path == "" or path == "/" then return false end
    if S.dirs[path] then return false end
    if S.files[path] ~= nil then return nil, "file exists at path" end
    local cur = (path:sub(1, 1) == "/") and "/" or ""
    for part in path:gmatch("[^/]+") do
        if cur == "" or cur == "/" then cur = cur .. part else cur = cur .. "/" .. part end
        if S.files[cur] ~= nil then return nil, "file exists at path" end
        S.dirs[cur] = true
    end
    return true
end
function filesystem.remove(path)
    path = normPath(path)
    if S.files[path] ~= nil then
        S.files[path] = nil
        return true
    end
    if S.dirs[path] then
        local prefix = path .. "/"
        local toDelFiles, toDelDirs = {}, {}
        for k in pairs(S.files) do
            if k:sub(1, #prefix) == prefix then toDelFiles[#toDelFiles + 1] = k end
        end
        for k in pairs(S.dirs) do
            if k == path or k:sub(1, #prefix) == prefix then toDelDirs[#toDelDirs + 1] = k end
        end
        for _, k in ipairs(toDelFiles) do S.files[k] = nil end
        for _, k in ipairs(toDelDirs) do S.dirs[k] = nil end
        return true
    end
    return false
end
function filesystem.rename(from, to)
    from, to = normPath(from), normPath(to)
    if S.files[from] == nil then return nil, from end
    S.files[to] = S.files[from]
    S.files[from] = nil
    return true
end
function filesystem.open(path, mode)
    path = normPath(path)
    mode = mode or "r"
    local m = tostring(mode):sub(1, 1)
    if m == "r" then
        if S.dirs[path] then return nil, "is a directory" end
        if S.files[path] == nil then return nil, "no such file" end
        return {path = path, mode = "r", pos = 1, closed = false}
    elseif m == "w" then
        if S.dirs[path] then return nil, "is a directory" end
        S.files[path] = ""
        return {path = path, mode = "w", closed = false}
    elseif m == "a" then
        if S.dirs[path] then return nil, "is a directory" end
        S.files[path] = S.files[path] or ""
        return {path = path, mode = "a", closed = false}
    end
    return nil, "unsupported mode"
end
-- 按 GTNH OC 文档：读写/关闭/定位为 filesystem 库函数（句柄为不透明对象）
function filesystem.read(handle, count)
    local ok = checkHandle(handle, "r")
    if not ok then return nil, "bad file descriptor" end
    count = tonumber(count) or 0
    if count < 0 then count = 0 end
    if count > 2048 then count = 2048 end
    local content = S.files[handle.path] or ""
    if handle.pos > #content then return nil end
    if count == 0 then return "" end
    local chunk = string.sub(content, handle.pos, handle.pos + count - 1)
    handle.pos = handle.pos + #chunk
    return chunk
end
function filesystem.write(handle, value)
    local ok = checkHandle(handle, "write")
    if not ok then return nil, "bad file descriptor" end
    S.files[handle.path] = (S.files[handle.path] or "") .. tostring(value)
    return true
end
function filesystem.close(handle)
    if type(handle) ~= "table" or handle.closed then return nil, "bad file descriptor" end
    handle.closed = true
    return true
end
function filesystem.seek(handle, whence, offset)
    local ok = checkHandle(handle)
    if not ok then return nil, "bad file descriptor" end
    local len = #(S.files[handle.path] or "")
    offset = tonumber(offset) or 0
    if whence == "set" then
        handle.pos = 1 + offset
    elseif whence == "cur" then
        handle.pos = handle.pos + offset
    elseif whence == "end" then
        handle.pos = len + 1 + offset
    else
        error("invalid mode")
    end
    if handle.pos < 1 then handle.pos = 1 end
    return handle.pos - 1
end

local sides = {
    bottom = 0, top = 1, back = 2, front = 3, right = 4, left = 5,
    down = 0, up = 1, north = 2, south = 3, west = 4, east = 5,
}

-- ===== 事件与状态辅助 =====

function M.pushEvent(name, ...)
    local e = {name, ...}
    e.n = select("#", ...) + 1
    S.events[#S.events + 1] = e
    return e
end

function M.clearEvents() S.events = {} end

function M.setUptime(t) S.uptime = tonumber(t) or 0 end

function M.advance(dt) S.uptime = S.uptime + (tonumber(dt) or 0) end

function M.gpuState() return S.gpu end

local function copyCells(grid)
    if not grid then return nil end
    local out = {}
    for y = 1, #grid do
        local row = {}
        for x = 1, #grid[y] do
            local c = grid[y][x]
            row[x] = {c = c.c, fg = c.fg, bg = c.bg, fgPal = c.fgPal, bgPal = c.bgPal}
        end
        out[y] = row
    end
    return out
end

-- 网格快照：index 为 nil 或 0 时取屏幕页，否则取显存页
function M.gpuCells(index)
    local g = S.gpu
    if not g then return nil end
    local idx = index or 0
    if idx == 0 then return copyCells(g.screenCells) end
    local b = g.buffers[idx]
    return b and copyCells(b.cells) or nil
end

function M.gpuText(index)
    local cells = M.gpuCells(index)
    if not cells then return nil end
    local lines = {}
    for y = 1, #cells do
        local parts = {}
        for x = 1, #cells[y] do parts[x] = cells[y][x].c end
        lines[y] = table.concat(parts)
    end
    return lines
end

function M.gpuBlits() return S.gpu and S.gpu.blits or {} end

function M.screenReconnect(address, maxW, maxH, maxDepth)
    local addr = address or "screen0"
    local proxy = M.addScreen(addr, maxW or 160, maxH or 50, maxDepth or 4)
    local g = S.gpu
    if g then
        local info = M.findRec(addr).screen
        g.bound = addr
        if not g.screenCells or g.w == 0 or g.h == 0 then
            g.w = math.min(g.maxW, info.maxW)
            g.h = math.min(g.maxH, info.maxH)
            g.depth = math.min(g.maxDepth, info.maxDepth)
            g.viewportW, g.viewportH = g.w, g.h
            g.screenCells = newGrid(g.w, g.h)
        end
    end
    return proxy
end

function M.screenDisconnect(address)
    local addr = address or "screen0"
    local ok = M.removeComponent(addr)
    local g = S.gpu
    if g and g.bound == addr then
        g.bound = nil
    end
    return ok
end

-- ===== 初始化与包注入 =====

local installed = false
local function ensureInstalled()
    if installed then return end
    installed = true
    package.preload["component"] = function() return component end
    package.preload["event"] = function() return event end
    package.preload["computer"] = function() return computer end
    package.preload["filesystem"] = function() return filesystem end
    package.preload["sides"] = function() return sides end
    package.preload["unicode"] = function() return unicode end
    package.preload["serialization"] = function() return serialization end
end

function M.reset(opts)
    opts = opts or {}
    S.components = {}
    S.removedStore = {}
    S.order = {}
    S.events = {}
    S.uptime = tonumber(opts.uptime) or 0
    S.energy = tonumber(opts.energy) or 1e9
    S.maxEnergy = tonumber(opts.maxEnergy) or 1e9
    S.files = {}
    S.dirs = {}
    S.emitEvents = opts.emitEvents and true or false
    S.log = {}
    S.gpu = newGpuState(opts)
    if opts.gpu ~= false then
        installGpuComponent(S.gpu)
        if opts.screen ~= false then
            local addr = opts.screenAddress or "screen0"
            M.addScreen(addr, opts.screenW or 160, opts.screenH or 50, opts.screenDepth or 4)
            local g = S.gpu
            local info = S.components[addr].screen
            g.bound = addr
            g.w = math.min(g.maxW, info.maxW)
            g.h = math.min(g.maxH, info.maxH)
            g.depth = math.min(g.maxDepth, info.maxDepth)
            g.viewportW, g.viewportH = g.w, g.h
            g.screenCells = newGrid(g.w, g.h)
        end
    end
    return M
end

function M.install(opts)
    ensureInstalled()
    M.reset(opts)
    return M
end

return M
