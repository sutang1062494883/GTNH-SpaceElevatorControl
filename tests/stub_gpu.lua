-- tests/stub_gpu.lua
-- 最小 OpenComputers GPU stub：实现双缓冲/调色板/位深/bitblt 语义子集，
-- 记录每次调用、活动缓冲归属、bitblt 矩形，并维护屏幕与各显存页网格供断言。
-- 仅使用 Lua 5.1/5.2 语法，不依赖真实 component。

local StubGPU = {}

-- UTF-8 码点解码与列宽（与 test_frontend 的 unicode stub 共用同一宽度规则）
local function nextCp(s, i)
    local b = string.byte(s, i)
    if not b then return nil, i end
    if b < 0x80 then return b, i + 1 end
    if b >= 0xC0 and b < 0xE0 then
        local b2 = string.byte(s, i + 1) or 0x80
        return (b - 0xC0) * 64 + (b2 - 0x80), i + 2
    elseif b >= 0xE0 and b < 0xF0 then
        local b2 = string.byte(s, i + 1) or 0x80
        local b3 = string.byte(s, i + 2) or 0x80
        return (b - 0xE0) * 4096 + (b2 - 0x80) * 64 + (b3 - 0x80), i + 3
    elseif b >= 0xF0 then
        local b2 = string.byte(s, i + 1) or 0x80
        local b3 = string.byte(s, i + 2) or 0x80
        local b4 = string.byte(s, i + 3) or 0x80
        return (b - 0xF0) * 262144 + (b2 - 0x80) * 4096 + (b3 - 0x80) * 64 + (b4 - 0x80), i + 4
    end
    return b, i + 1
end

local function charWidth(cp)
    if cp and cp >= 0x1100 and (cp <= 0x115F
        or (cp >= 0x2E80 and cp <= 0xA4CF)
        or (cp >= 0xAC00 and cp <= 0xD7A3)
        or (cp >= 0xF900 and cp <= 0xFAFF)
        or (cp >= 0xFE30 and cp <= 0xFE6F)
        or (cp >= 0xFF00 and cp <= 0xFF60)
        or (cp >= 0xFFE0 and cp <= 0xFFE6)) then
        return 2
    end
    return 1
end

StubGPU.charWidth = charWidth
StubGPU.nextCp = nextCp

local function decodeChars(s)
    local out = {}
    local i, n = 1, #s
    while i <= n do
        local cp, ni = nextCp(s, i)
        out[#out + 1] = { str = string.sub(s, i, ni - 1), cp = cp, w = charWidth(cp) }
        i = ni
    end
    return out
end

local DEFAULT_PAL = {
    [0] = 0x000000, 0x0000AA, 0x00AA00, 0x00AAAA, 0xAA0000, 0xAA00AA, 0xAAAA00, 0xAAAAAA,
    0x555555, 0x5555FF, 0x55FF55, 0x55FFFF, 0xFF5555, 0xFF55FF, 0xFFFF55, 0xFFFFFF,
}

local function copyPal(p)
    local out = {}
    for i = 0, 15 do out[i] = (p and p[i]) or DEFAULT_PAL[i] end
    return out
end

local function blankCells(w, h)
    local cells = {}
    for y = 1, h do
        cells[y] = {}
        for x = 1, w do
            cells[y][x] = { ch = " ", fg = 0xFFFFFF, bg = 0x000000, fgi = 15, bgi = 0 }
        end
    end
    return cells
end

local function newTarget(w, h, depth, cardMaxDepth)
    return {
        w = w, h = h, depth = depth, maxDepth = cardMaxDepth,
        fg = 15, bg = 0, fgPal = true, bgPal = true,
        pal = copyPal(DEFAULT_PAL),
        cells = blankCells(w, h),
    }
end

local function putCell(B, x, y, ch, cw, fg, bg, fgi, bgi)
    if x < 1 or x > B.w or y < 1 or y > B.h then return end
    local row = B.cells[y]
    if row[x].cont and x > 1 then
        row[x - 1] = { ch = " ", fg = fg, bg = bg, fgi = fgi, bgi = bgi }
    end
    if not row[x].cont and row[x + 1] and row[x + 1].cont and cw == 1 and x + 1 <= B.w then
        row[x + 1] = { ch = " ", fg = fg, bg = bg, fgi = fgi, bgi = bgi }
    end
    row[x] = { ch = ch, fg = fg, bg = bg, fgi = fgi, bgi = bgi }
    if cw == 2 and x + 1 <= B.w then
        if row[x + 2] and row[x + 2].cont then
            row[x + 2] = { ch = " ", fg = fg, bg = bg, fgi = fgi, bgi = bgi }
        end
        row[x + 1] = { ch = "", cont = true, fg = fg, bg = bg, fgi = fgi, bgi = bgi }
    end
end

function StubGPU.new(opts)
    opts = opts or {}
    local cardMaxDepth = opts.cardDepth or opts.depth or 4
    local screenMaxDepth = opts.screenDepth or opts.depth or cardMaxDepth
    local maxW = opts.maxW or 160
    local maxH = opts.maxH or 50
    local screenMaxW = opts.screenMaxW or maxW
    local screenMaxH = opts.screenMaxH or maxH
    local depth = opts.depth or cardMaxDepth
    local w = opts.resW or math.min(maxW, screenMaxW)
    local h = opts.resH or math.min(maxH, screenMaxH)

    local bufs = {}
    local stub = {
        maxW = maxW, maxH = maxH,
        screenMaxW = screenMaxW, screenMaxH = screenMaxH,
        cardMaxDepth = cardMaxDepth, screenMaxDepth = screenMaxDepth,
        depth = depth,
        screenAddr = (opts.hasScreen == false) and nil or (opts.screenAddr or "screen0"),
        hasScreen = (opts.hasScreen ~= false),
        bound = true,
        active = 0,
        calls = {},
        bitblts = {},
        paletteLog = {},
        nextBitbltError = nil,
        totalMem = opts.totalMem or (maxW * maxH * 3),
    }
    bufs[0] = newTarget(w, h, depth, cardMaxDepth)
    stub.bufs = bufs -- 只读检查入口（测试断言网格用）

    local function logCall(name, fields)
        local entry = { fn = name, active = stub.active }
        if fields then
            for k, v in pairs(fields) do entry[k] = v end
        end
        stub.calls[#stub.calls + 1] = entry
    end

    local function curTarget()
        local B = bufs[stub.active]
        if not B then return nil end
        if stub.active == 0 and not stub.hasScreen then return nil end
        return B
    end

    local function resolved(B, val, isPal)
        if B.depth == 1 then
            return (val and val ~= 0) and 0xFFFFFF or 0x000000
        end
        if isPal then return B.pal[val or 0] or 0xFFFFFF end
        return val or 0xFFFFFF
    end

    local function curFG(B)
        return resolved(B, B.fg, B.fgPal), (B.fgPal and B.depth >= 4) and B.fg or nil
    end

    local function curBG(B)
        return resolved(B, B.bg, B.bgPal), (B.bgPal and B.depth >= 4) and B.bg or nil
    end

    function stub.getScreen()
        if stub.hasScreen and stub.screenAddr then return stub.screenAddr end
        return nil, "no screen"
    end

    function stub.bind(addr, reset)
        if not stub.hasScreen or addr ~= stub.screenAddr then return nil, "invalid address" end
        stub.bound = true
        if reset ~= false then
            local B0 = bufs[0]
            B0.w = math.min(stub.maxW, stub.screenMaxW)
            B0.h = math.min(stub.maxH, stub.screenMaxH)
            B0.depth = math.min(stub.cardMaxDepth, stub.screenMaxDepth)
            B0.fg, B0.bg, B0.fgPal, B0.bgPal = 0xFFFFFF, 0x000000, false, false
            B0.pal = copyPal(DEFAULT_PAL)
            B0.cells = blankCells(B0.w, B0.h)
        end
        logCall("bind", { address = addr })
        return true
    end

    function stub.maxResolution()
        local B = curTarget()
        if not B then return nil, "no screen" end
        if stub.active == 0 then
            return math.min(stub.maxW, stub.screenMaxW), math.min(stub.maxH, stub.screenMaxH)
        end
        return math.min(B.w, stub.maxW), math.min(B.h, stub.maxH)
    end

    function stub.getResolution()
        local B = curTarget()
        if not B then return nil, "no screen" end
        return B.w, B.h
    end

    function stub.getBufferSize(index)
        local idx = index or stub.active
        local B = bufs[idx]
        if not B then return nil, idx == 0 and "no screen" or "invalid buffer index" end
        if idx == 0 and not stub.hasScreen then return nil, "no screen" end
        return B.w, B.h
    end

    function stub.setResolution(w, h)
        local B = curTarget()
        if not B then return nil, "no screen" end
        if type(w) ~= "number" or type(h) ~= "number" or w <= 0 or h <= 0
            or w > math.min(stub.maxW, stub.screenMaxW) or h > math.min(stub.maxH, stub.screenMaxH) then
            if stub.active == 0 then error("unsupported resolution") end
            return false
        end
        if stub.active ~= 0 then return false end
        B.w, B.h = math.floor(w), math.floor(h)
        B.cells = blankCells(B.w, B.h)
        logCall("setResolution", { w = w, h = h })
        return true
    end

    function stub.maxDepth()
        if stub.active == 0 and not stub.hasScreen then return nil, "no screen" end
        if stub.active == 0 then return math.min(stub.cardMaxDepth, stub.screenMaxDepth) end
        local B = bufs[stub.active]
        return B and B.maxDepth or nil
    end

    function stub.getDepth()
        local B = curTarget()
        if not B then return nil, "no screen" end
        return B.depth
    end

    function stub.setDepth(d)
        local allowed = stub.maxDepth()
        if (d ~= 1 and d ~= 4 and d ~= 8) or (allowed and d > allowed) then
            error("unsupported depth")
        end
        local B = curTarget()
        if not B then return nil, "no screen" end
        B.depth = d
        logCall("setDepth", { depth = d, active = stub.active })
        return d == 1 and "OneBit" or (d == 4 and "FourBit" or "EightBit")
    end

    function stub.setPaletteColor(index, color)
        local B = bufs[stub.active]
        if B and B.depth == 1 then return nil, "palette not available" end
        if type(index) ~= "number" or index < 0 or index > 15 then error("invalid palette index") end
        if not B then return nil, "no screen" end
        local old = B.pal[index]
        B.pal[index] = color
        stub.paletteLog[#stub.paletteLog + 1] = { active = stub.active, index = index, color = color }
        logCall("setPaletteColor", { index = index, color = color, active = stub.active })
        return old
    end

    function stub.getPaletteColor(index)
        local B = curTarget()
        if not B then return nil, "no screen" end
        if B.depth == 1 then return nil, "palette not available" end
        return B.pal[index]
    end

    function stub.setForeground(value, palette)
        local B = bufs[stub.active]
        if palette == true and B and B.depth == 1 then
            error("color palette not supported")
        end
        if not B then return nil, "no screen" end
        local old = B.fg
        B.fg, B.fgPal = value, palette and true or false
        logCall("setForeground", { value = value, palette = palette })
        return old
    end

    function stub.setBackground(value, palette)
        local B = bufs[stub.active]
        if palette == true and B and B.depth == 1 then
            error("color palette not supported")
        end
        if not B then return nil, "no screen" end
        local old = B.bg
        B.bg, B.bgPal = value, palette and true or false
        logCall("setBackground", { value = value, palette = palette })
        return old
    end

    function stub.getForeground()
        local B = curTarget()
        if not B then return nil, "no screen" end
        return B.fg, B.fgPal
    end

    function stub.getBackground()
        local B = curTarget()
        if not B then return nil, "no screen" end
        return B.bg, B.bgPal
    end

    function stub.setActiveBuffer(index)
        if index ~= 0 and not bufs[index] then return nil, "invalid buffer index" end
        local old = stub.active
        stub.active = index
        logCall("setActiveBuffer", { index = index })
        return old
    end

    function stub.getActiveBuffer()
        return stub.active
    end

    function stub.allocateBuffer(w, h)
        w = w or maxW
        h = h or maxH
        if type(w) ~= "number" or type(h) ~= "number" or w <= 0 or h <= 0 then
            return nil, "invalid page dimensions: must be greater than zero"
        end
        w, h = math.floor(w), math.floor(h)
        local used = 0
        for i, B in pairs(bufs) do
            if i ~= 0 then used = used + B.w * B.h end
        end
        if used + w * h > stub.totalMem then return nil, "not enough video memory" end
        local idx = 1
        while bufs[idx] do idx = idx + 1 end
        bufs[idx] = newTarget(w, h, cardMaxDepth, cardMaxDepth)
        logCall("allocateBuffer", { w = w, h = h, index = idx })
        return idx
    end

    function stub.freeBuffer(index)
        local idx = index or stub.active
        if idx == 0 or not bufs[idx] then return nil, "no buffer at index" end
        bufs[idx] = nil
        if stub.active == idx then stub.active = 0 end
        logCall("freeBuffer", { index = idx })
        return true
    end

    function stub.freeAllBuffers()
        local n = 0
        for i in pairs(bufs) do
            if i ~= 0 then
                bufs[i] = nil
                n = n + 1
            end
        end
        stub.active = 0
        return n
    end

    function stub.buffers()
        local out = {}
        for i in pairs(bufs) do if i ~= 0 then out[#out + 1] = i end end
        table.sort(out)
        return out
    end

    function stub.totalMemory()
        local used = 0
        for i, B in pairs(bufs) do if i ~= 0 then used = used + B.w * B.h end end
        return stub.totalMem - used
    end

    function stub.freeMemory()
        return stub.totalMemory()
    end

    function stub.set(x, y, val, vertical)
        local B = curTarget()
        if not B then return nil, "no screen" end
        x, y = math.floor(x or 1), math.floor(y or 1)
        val = tostring(val or "")
        logCall("set", { x = x, y = y, value = val, vertical = vertical, active = stub.active })
        local fg, fgi = curFG(B)
        local bg, bgi = curBG(B)
        local cx = x
        for _, ch in ipairs(decodeChars(val)) do
            if vertical then
                putCell(B, cx, y, ch.str, 1, fg, bg, fgi, bgi)
                y = y + 1
            else
                if cx + ch.w - 1 > B.w then break end
                if cx >= 1 then putCell(B, cx, y, ch.str, ch.w, fg, bg, fgi, bgi) end
                cx = cx + ch.w
            end
        end
        return true
    end

    function stub.fill(x, y, w, h, ch)
        local B = curTarget()
        if not B then return nil, "no screen" end
        ch = tostring(ch or " ")
        logCall("fill", { x = x, y = y, w = w, h = h, ch = ch, active = stub.active })
        x, y = math.floor(x or 1), math.floor(y or 1)
        w, h = math.max(0, math.floor(w or 0)), math.max(0, math.floor(h or 0))
        local fg, fgi = curFG(B)
        local bg, bgi = curBG(B)
        local cw = charWidth(select(1, nextCp(ch, 1)))
        for yy = y, y + h - 1 do
            if yy >= 1 and yy <= B.h then
                for xx = x, x + w - 1 do
                    if xx >= 1 and xx + cw - 1 <= B.w then
                        putCell(B, xx, yy, ch, cw, fg, bg, fgi, bgi)
                    end
                end
            end
        end
        return true
    end

    function stub.get(x, y)
        local B = curTarget()
        if not B then return nil, "no screen" end
        x, y = math.floor(x or 1), math.floor(y or 1)
        if x < 1 or x > B.w or y < 1 or y > B.h then error("index out of bounds") end
        local c = B.cells[y][x]
        return c.ch, c.fg, c.bg, c.fgi, c.bgi
    end

    function stub.bitblt(dst, col, row, w, h, src, fromCol, fromRow)
        dst = dst or 0
        col = col or 1
        row = row or 1
        src = src or stub.active
        fromCol = fromCol or 1
        fromRow = fromRow or 1
        local srcB = bufs[src]
        local dstB = bufs[dst]
        if not srcB or (src == 0 and not stub.hasScreen) then
            stub.bitblts[#stub.bitblts + 1] = { dst = dst, src = src, ok = false }
            logCall("bitblt", { dst = dst, src = src, ok = false })
            return nil, src == 0 and "no screen" or "invalid buffer index"
        end
        if not dstB or (dst == 0 and not stub.hasScreen) then
            stub.bitblts[#stub.bitblts + 1] = { dst = dst, col = col, row = row, src = src, ok = false }
            logCall("bitblt", { dst = dst, src = src, ok = false })
            return nil, dst == 0 and "no screen" or "invalid buffer index"
        end
        w = w or dstB.w
        h = h or dstB.h
        w, h = math.max(0, math.floor(w)), math.max(0, math.floor(h))
        local rec = { dst = dst, col = col, row = row, w = w, h = h, src = src, fromCol = fromCol, fromRow = fromRow, ok = true }
        stub.bitblts[#stub.bitblts + 1] = rec
        logCall("bitblt", { dst = dst, col = col, row = row, w = w, h = h, src = src, fromCol = fromCol, fromRow = fromRow, ok = true })
        if stub.nextBitbltError then
            local e = stub.nextBitbltError
            stub.nextBitbltError = nil
            rec.ok = false
            stub.calls[#stub.calls].ok = false
            return nil, e
        end
        for dy = 0, h - 1 do
            local dyRow = row + dy
            local syRow = fromRow + dy
            if dyRow >= 1 and dyRow <= dstB.h and syRow >= 1 and syRow <= srcB.h then
                for dx = 0, w - 1 do
                    local dxCol = col + dx
                    local sxCol = fromCol + dx
                    if dxCol >= 1 and dxCol <= dstB.w and sxCol >= 1 and sxCol <= srcB.w then
                        local c = srcB.cells[syRow][sxCol]
                        dstB.cells[dyRow][dxCol] = { ch = c.ch, fg = c.fg, bg = c.bg, fgi = c.fgi, bgi = c.bgi, cont = c.cont }
                    end
                end
            end
        end
        return true
    end

    -- ===== 测试辅助方法（非 OC API） =====
    function stub:setScreen(addr)
        stub.screenAddr = addr
        stub.hasScreen = (addr ~= nil)
    end

    function stub:resetCalls()
        stub.calls = {}
        stub.bitblts = {}
    end

    function stub:countCalls(fnName)
        local n = 0
        for _, c in ipairs(stub.calls) do
            if c.fn == fnName then n = n + 1 end
        end
        return n
    end

    function stub:screenDirectDraws()
        local n = 0
        for _, c in ipairs(stub.calls) do
            if (c.fn == "set" or c.fn == "fill") and c.active == 0 then n = n + 1 end
        end
        return n
    end

    function stub:rowText(y, x1, x2)
        local B = bufs[0]
        if not B or not B.cells[y] then return "" end
        x1 = x1 or 1
        x2 = x2 or B.w
        local parts = {}
        for x = x1, math.min(B.w, x2) do
            local c = B.cells[y][x]
            parts[#parts + 1] = c and c.ch or " "
        end
        return table.concat(parts)
    end

    function stub:screenString()
        local out = {}
        local B = bufs[0]
        for y = 1, (B and B.h or 0) do
            out[#out + 1] = self:rowText(y)
        end
        return table.concat(out, "\n")
    end

    function stub:hasText(needle)
        local B = bufs[0]
        for y = 1, (B and B.h or 0) do
            if string.find(self:rowText(y), needle, 1, true) then return true, y end
        end
        return false, nil
    end

    return stub
end

return StubGPU
