local unpack = table.unpack or unpack
-- render.lua
-- APU 双缓冲引擎：allocateBuffer 离屏页绘制 -> cur/prev 网格对比 -> 脏矩形 bitblt(0, ...) 上屏。
-- 色深 >=4 定义 16 色调色板（调色板编号 0..15）；1 位屏降级黑白纯字符（绝不传 palette=true）。
-- 无屏（no screen）进入无头模式，仅维护影子网格；getScreen() 恢复后重新 bind + 全量刷新。
-- 本模块不直接调 component，只使用注入的 gpu 表。

local Theme = require("theme")

local Render = {}
Render.__index = Render

local function gcall(gpu, name, ...)
    local fn = gpu and gpu[name]
    if type(fn) ~= "function" then return false, nil, "missing gpu." .. name end
    local res = { pcall(fn, ...) }
    if not res[1] then return false, nil, res[2] end
    table.remove(res, 1)
    return true, unpack(res)
end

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

local function cpWidth(cp)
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

function Render.new(gpu)
    local self = setmetatable({
        gpu = gpu,
        buf = nil,
        w = 0,
        h = 0,
        depth = 1,
        palette = false,
        hasScreen = false,
        headless = true,
        screenAddr = nil,
        forceFull = true,
        prevCh = {},
        prevStyle = {},
        curCh = {},
        curStyle = {},
        clip = nil,
        stats = { dirtyRects = 0, bitblts = 0, blitArea = 0, headless = true },
    }, Render)
    return self
end

function Render:applyPaletteOnActive()
    if not self.palette then return end
    for i = 1, 16 do
        gcall(self.gpu, "setPaletteColor", i - 1, Theme.PALETTE[i])
    end
end

-- 探测屏幕/色深/分辨率，分配或调整离屏缓冲；幂等，可每帧调用做热插拔检测。
function Render:probe()
    local gpu = self.gpu
    if not gpu then
        self.hasScreen = false
        self.headless = true
        if self.w == 0 then self.w, self.h = 160, 50 end
        return true
    end
    local ok, addr = gcall(gpu, "getScreen")
    local screenNow = (ok and addr ~= nil and addr ~= false)
    if not screenNow then
        self.hasScreen = false
        self.headless = true
        if self.w == 0 then self.w, self.h = 160, 50 end
        return true
    end

    local needSetup = (self.buf == nil) or (not self.hasScreen) or (self.screenAddr ~= addr)
    if not needSetup then
        -- 有屏且已绑定：确认分辨率与色深未变
        gcall(gpu, "setActiveBuffer", 0)
        local okR, cw, ch = gcall(gpu, "getResolution")
        local okD, cd = gcall(gpu, "getDepth")
        if not okR or not cw or not ch then
            self.hasScreen = false
            self.headless = true
            return true
        end
        if cw ~= self.w or ch ~= self.h or (type(cd) == "number" and cd ~= self.depth) then
            needSetup = true
        end
    end

    if needSetup then
        return self:setup(addr)
    end
    return true
end

function Render:setup(addr)
    local gpu = self.gpu
    -- 先在屏幕目标（索引 0）上设置分辨率/色深与调色板
    gcall(gpu, "setActiveBuffer", 0)
    gcall(gpu, "bind", addr)
    gcall(gpu, "setActiveBuffer", 0)

    local _, maxW, maxH = gcall(gpu, "maxResolution")
    maxW = tonumber(maxW) or 160
    maxH = tonumber(maxH) or 50
    local tw = math.max(1, math.min(160, math.floor(maxW)))
    local th = math.max(1, math.min(50, math.floor(maxH)))
    gcall(gpu, "setResolution", tw, th)
    gcall(gpu, "setActiveBuffer", 0)
    local _, cw, ch = gcall(gpu, "getResolution")
    cw = math.max(1, math.floor(tonumber(cw) or tw))
    ch = math.max(1, math.floor(tonumber(ch) or th))

    local _, maxD = gcall(gpu, "maxDepth")
    local targetDepth = (tonumber(maxD) or 1) >= 4 and 4 or 1
    if targetDepth == 1 then
        gcall(gpu, "setDepth", 1)
    else
        gcall(gpu, "setDepth", targetDepth)
    end
    gcall(gpu, "setActiveBuffer", 0)
    local _, dnum = gcall(gpu, "getDepth")
    dnum = tonumber(dnum) or targetDepth
    self.depth = dnum
    self.palette = (dnum >= 4)
    if self.palette then
        self:applyPaletteOnActive()
    end

    -- 分配离屏页（与屏幕同尺寸），旧页尺寸不符则释放重建
    if self.buf then
        local _, bw, bh = gcall(gpu, "getBufferSize", self.buf)
        if bw ~= cw or bh ~= ch then
            gcall(gpu, "freeBuffer", self.buf)
            self.buf = nil
        end
    end
    if not self.buf then
        local okA, idx = gcall(gpu, "allocateBuffer", cw, ch)
        if okA and type(idx) == "number" then self.buf = idx end
    end
    if not self.buf then
        -- 显存不足等极端情况：保持无头安全状态，不抛错
        self.hasScreen = false
        self.headless = true
        self.w, self.h = cw, ch
        return false
    end

    gcall(gpu, "setActiveBuffer", self.buf)
    gcall(gpu, "setDepth", self.palette and 4 or 1)
    local _, bd = gcall(gpu, "getDepth")
    if tonumber(bd) and tonumber(bd) < 4 then
        -- 缓冲本身为 1 位格式时也按无调色板处理
        self.palette = false
    end
    if self.palette then
        self:applyPaletteOnActive()
    end
    local _, bw, bh = gcall(gpu, "getBufferSize", self.buf)
    self.w = math.max(1, math.floor(tonumber(bw) or cw))
    self.h = math.max(1, math.floor(tonumber(bh) or ch))

    self.hasScreen = true
    self.headless = false
    self.screenAddr = addr
    self.forceFull = true
    self.prevCh = {}
    self.prevStyle = {}
    gcall(gpu, "setActiveBuffer", self.buf)
    return true
end

function Render:init()
    local ok, err = pcall(function() return self:probe() end)
    if not ok then
        self.hasScreen = false
        self.headless = true
        if self.w == 0 then self.w, self.h = 160, 50 end
        return false, err
    end
    return true
end

-- 每帧开始：重置 cur 影子网格并切到离屏活动页
function Render:beginFrame()
    local w = self.w > 0 and self.w or 160
    local h = self.h > 0 and self.h or 50
    self.w, self.h = w, h
    self.clip = nil
    for y = 1, h do
        local cr = self.curCh[y] or {}
        local sr = self.curStyle[y] or {}
        for x = 1, w do
            cr[x] = " "
            sr[x] = Theme.C.TEXT * 16 + Theme.C.BG
        end
        for x = w + 1, #cr do cr[x] = nil end
        for x = w + 1, #sr do sr[x] = nil end
        self.curCh[y] = cr
        self.curStyle[y] = sr
    end
    self.curCh[h + 1] = nil
    self.curStyle[h + 1] = nil
    if self.buf and self.gpu then
        gcall(self.gpu, "setActiveBuffer", self.buf)
    end
end

function Render:setClip(x1, y1, x2, y2)
    self.clip = { x1 = x1 or 1, y1 = y1 or 1, x2 = x2 or self.w, y2 = y2 or self.h }
end

function Render:clearClip()
    self.clip = nil
end

local function applyGpuColors(self, fg, bg)
    if not self.buf or not self.gpu then return end
    if self.palette then
        gcall(self.gpu, "setForeground", fg or Theme.C.TEXT, true)
        gcall(self.gpu, "setBackground", bg or Theme.C.BG, true)
    else
        -- 1 位屏纯字符：前景白、背景黑，绝不使用 palette 参数 true
        gcall(self.gpu, "setForeground", 0xFFFFFF, false)
        gcall(self.gpu, "setBackground", 0x000000, false)
    end
end

-- 维护影子网格中的宽字符一致性（被覆盖的半宽残片替换为空格）
local function shadowPut(self, y, x, ch, cw, style)
    if x < 1 or x > self.w then return end
    local cr, sr = self.curCh[y], self.curStyle[y]
    if not cr then return end
    if cr[x] == "" and x > 1 then
        cr[x - 1] = " "
        sr[x - 1] = style
    end
    if cr[x] ~= "" and cr[x + 1] == "" and cw == 1 and x + 1 <= self.w then
        cr[x + 1] = " "
        sr[x + 1] = style
    end
    cr[x] = ch
    sr[x] = style
    if cw == 2 and x + 1 <= self.w then
        if cr[x + 1] ~= "" and cr[x + 2] == "" and x + 2 <= self.w then
            cr[x + 2] = " "
            sr[x + 2] = style
        end
        cr[x + 1] = ""
        sr[x + 1] = style
    end
end

-- 写文本（自动裁剪到屏幕/clip/maxW 内，不切断宽字符；离屏一次 gpu.set）
function Render:text(x, y, str, fg, bg, maxW)
    x = math.floor(tonumber(x) or 1)
    y = math.floor(tonumber(y) or 1)
    str = tostring(str or "")
    if str == "" or y < 1 or y > self.h then return end
    local minX = 1
    local rightX = self.w
    if self.clip then
        minX = math.max(minX, math.floor(self.clip.x1))
        rightX = math.min(rightX, math.floor(self.clip.x2))
        if y < self.clip.y1 or y > self.clip.y2 then return end
    end
    if maxW then rightX = math.min(rightX, x + math.floor(maxW) - 1) end
    if x > rightX or rightX < minX then return end

    fg = fg or Theme.C.TEXT
    bg = bg or Theme.C.BG
    local style = fg * 16 + bg

    local cx = x
    local i = 1
    local n = #str
    -- 左裁剪：跳过完全或部分落在 minX 左侧的字符
    while i <= n and cx < minX do
        local cp, ni = nextCp(str, i)
        local cw = cpWidth(cp)
        i = ni
        cx = cx + cw
    end
    if cx > rightX then return end
    local startX = cx
    local pieces = {}
    while i <= n do
        local cp, ni = nextCp(str, i)
        local cw = cpWidth(cp)
        if cx + cw - 1 > rightX then break end
        local piece = string.sub(str, i, ni - 1)
        pieces[#pieces + 1] = piece
        shadowPut(self, y, cx, piece, cw, style)
        cx = cx + cw
        i = ni
    end
    if #pieces == 0 or startX < 1 or startX > self.w then return end
    applyGpuColors(self, fg, bg)
    if self.buf and self.gpu then
        gcall(self.gpu, "set", startX, y, table.concat(pieces))
    end
end

-- 填充矩形（ch 须为单列宽字符）
function Render:fill(x, y, w, h, ch, fg, bg)
    ch = ch or " "
    fg = fg or Theme.C.TEXT
    bg = bg or Theme.C.BG
    local minX, maxX = 1, self.w
    local minY, maxY = 1, self.h
    if self.clip then
        minX = math.max(minX, math.floor(self.clip.x1))
        maxX = math.min(maxX, math.floor(self.clip.x2))
        minY = math.max(minY, math.floor(self.clip.y1))
        maxY = math.min(maxY, math.floor(self.clip.y2))
    end
    local x1 = math.max(minX, math.floor(tonumber(x) or 1))
    local y1 = math.max(minY, math.floor(tonumber(y) or 1))
    local x2 = math.min(maxX, math.floor((tonumber(x) or 1) + (tonumber(w) or 0) - 1))
    local y2 = math.min(maxY, math.floor((tonumber(y) or 1) + (tonumber(h) or 0) - 1))
    if x2 < x1 or y2 < y1 then return end

    local style = fg * 16 + bg
    for yy = y1, y2 do
        local cr, sr = self.curCh[yy], self.curStyle[yy]
        for xx = x1, x2 do
            shadowPut(self, yy, xx, ch, 1, style)
        end
        -- shadowPut 已更新行表引用内容
        cr = cr
    end
    applyGpuColors(self, fg, bg)
    if self.buf and self.gpu then
        gcall(self.gpu, "fill", x1, y1, x2 - x1 + 1, y2 - y1 + 1, ch)
    end
end

function Render:box(x, y, w, h, borderFg, bg, borderBg)
    w = math.floor(w or 0)
    h = math.floor(h or 0)
    if w < 1 or h < 1 then return end
    borderFg = borderFg or Theme.C.DIM
    bg = bg or Theme.C.BG
    borderBg = borderBg or bg
    self:fill(x, y, w, h, " ", borderFg, bg)
    if w < 2 or h < 2 then return end
    self:fill(x + 1, y, w - 2, 1, "─", borderFg, borderBg)
    self:fill(x + 1, y + h - 1, w - 2, 1, "─", borderFg, borderBg)
    self:fill(x, y + 1, 1, h - 2, "│", borderFg, borderBg)
    self:fill(x + w - 1, y + 1, 1, h - 2, "│", borderFg, borderBg)
    self:text(x, y, "┌", borderFg, borderBg, 1)
    self:text(x + w - 1, y, "┐", borderFg, borderBg, 1)
    self:text(x, y + h - 1, "└", borderFg, borderBg, 1)
    self:text(x + w - 1, y + h - 1, "┘", borderFg, borderBg, 1)
end

-- Bresenham 折线像素段（图表用；全部落在离屏页）
function Render:line(x0, y0, x1, y1, ch, fg, bg)
    x0, y0, x1, y1 = math.floor(x0), math.floor(y0), math.floor(x1), math.floor(y1)
    local dx = math.abs(x1 - x0)
    local sx = x0 < x1 and 1 or -1
    local dy = -math.abs(y1 - y0)
    local sy = y0 < y1 and 1 or -1
    local err = dx + dy
    local guard = 0
    while guard < 4096 do
        guard = guard + 1
        self:text(x0, y0, ch, fg, bg, 1)
        if x0 == x1 and y0 == y1 then break end
        local e2 = 2 * err
        if e2 >= dy then
            err = err + dy
            x0 = x0 + sx
        end
        if e2 <= dx then
            err = err + dx
            y0 = y0 + sy
        end
    end
end

local function copyPrevRegion(self, rx, ry, rw, rh)
    for yy = ry, math.min(self.h, ry + rh - 1) do
        local pcr = self.prevCh[yy]
        if not pcr then
            pcr = {}
            self.prevCh[yy] = pcr
        end
        local psr = self.prevStyle[yy]
        if not psr then
            psr = {}
            self.prevStyle[yy] = psr
        end
        local ccr = self.curCh[yy]
        local csr = self.curStyle[yy]
        for xx = rx, math.min(self.w, rx + rw - 1) do
            pcr[xx] = ccr[xx]
            psr[xx] = csr[xx]
        end
    end
end

-- 行内脏区间检测（宽字符边界外扩保证 bitblt 矩形不切断汉字）
local function rowIntervals(self, y)
    local ccr, csr = self.curCh[y], self.curStyle[y]
    local pcr, psr = self.prevCh[y], self.prevStyle[y]
    local intervals = {}
    local runStart = nil
    for x = 1, self.w do
        local dirty = (ccr[x] ~= (pcr and pcr[x])) or (csr[x] ~= (psr and psr[x]))
        if dirty and not runStart then runStart = x end
        if (not dirty or x == self.w) and runStart then
            local lastX = (dirty and x == self.w) and x or (x - 1)
            local x1, x2 = runStart, lastX
            -- 向左扩展到宽字符起始列
            while x1 > 1 and ((ccr and ccr[x1] == "") or (pcr and pcr[x1] == "")) do
                x1 = x1 - 1
            end
            -- 向右扩展到宽字符延续列之后
            while x2 < self.w and ((ccr and ccr[x2 + 1] == "") or (pcr and pcr[x2 + 1] == "")) do
                x2 = x2 + 1
            end
            local prev = intervals[#intervals]
            if prev and x1 <= prev[2] + 1 then
                if x2 > prev[2] then prev[2] = x2 end
            else
                intervals[#intervals + 1] = { x1, x2 }
            end
            runStart = nil
        end
    end
    return intervals
end

function Render:dirtyRects()
    if self.forceFull then
        return { { x = 1, y = 1, w = self.w, h = self.h } }, self.w * self.h
    end
    local active = {}
    local rects = {}
    local dirtyArea = 0
    for y = 1, self.h do
        local intervals = rowIntervals(self, y)
        local nextActive = {}
        local mergedThisRow = {}
        for _, iv in ipairs(intervals) do
            local key = iv[1] .. ":" .. iv[2]
            local r = active[key]
            if r and r.y + r.h == y then
                r.h = r.h + 1
            else
                r = { x = iv[1], y = y, w = iv[2] - iv[1] + 1, h = 1 }
                rects[#rects + 1] = r
            end
            nextActive[key] = r
            dirtyArea = dirtyArea + (iv[2] - iv[1] + 1)
        end
        mergedThisRow = nextActive
        active = mergedThisRow
    end
    if #rects == 0 then return {}, 0 end
    if #rects > 48 or dirtyArea * 5 > self.w * self.h * 3 then
        return { { x = 1, y = 1, w = self.w, h = self.h } }, self.w * self.h
    end
    return rects, dirtyArea
end

-- 脏矩形 bitblt 上屏；失败的矩形不更新 prev，下一帧自动重试。
function Render:present()
    local rects = self:dirtyRects()
    local stats = { dirtyRects = #rects, bitblts = 0, blitArea = 0, headless = self.headless or not self.hasScreen }
    local allOk = true
    if self.hasScreen and self.buf and self.gpu then
        for _, r in ipairs(rects) do
            local ok, ret, err = gcall(self.gpu, "bitblt", 0, r.x, r.y, r.w, r.h, self.buf, r.x, r.y)
            if ok and ret ~= nil and ret ~= false then
                copyPrevRegion(self, r.x, r.y, r.w, r.h)
                stats.bitblts = stats.bitblts + 1
                stats.blitArea = stats.blitArea + r.w * r.h
            else
                local e = tostring(err or ret or "")
                allOk = false
                if e:find("no screen") or e:find("disconnected") then
                    self.hasScreen = false
                    self.headless = true
                    stats.headless = true
                    self.forceFull = true
                    -- 屏幕断开时 prev 推进到当前影子，重连会强制全量
                    for yy = 1, self.h do copyPrevRegion(self, 1, yy, self.w, 1) end
                    break
                else
                    -- 能量/预算不足或其它瞬时错误：保留未 blit 的 prev 差异，下帧重试
                    break
                end
            end
        end
    else
        stats.headless = true
        for yy = 1, self.h do copyPrevRegion(self, 1, yy, self.w, 1) end
    end
    if allOk or self.headless or not self.hasScreen then
        self.forceFull = false
    end
    self.stats = stats
    return true, stats
end

-- 安全画面：渲染异常兜底（内部自带保护，不抛异常）
function Render:safeScreen(errMsg)
    self.forceFull = true
    if self.w == 0 then self.w, self.h = 160, 50 end
    pcall(function()
        self:beginFrame()
        self:fill(1, 1, self.w, self.h, " ", Theme.C.TEXT, Theme.C.BG)
        local bw = math.min(self.w, 76)
        local bh = math.min(self.h, 14)
        local bx = math.max(1, math.floor((self.w - bw) / 2) + 1)
        local by = math.max(1, math.floor((self.h - bh) / 2) + 1)
        self:box(bx, by, bw, bh, Theme.C.RED, Theme.C.BG)
        self:text(bx + 2, by + 1, "[!!] 前端渲染异常 - 已进入安全画面", Theme.C.RED, Theme.C.BG, bw - 4)
        local msg = tostring(errMsg or "unknown error")
        for line = 1, 4 do
            local part = Theme.usub(msg, (line - 1) * 40 + 1, line * 40)
            if part and part ~= "" then
                self:text(bx + 2, by + 2 + line, Theme.fit(part, bw - 4), Theme.C.YELLOW, Theme.C.BG, bw - 4)
            end
        end
        self:text(bx + 2, by + bh - 2, "后台业务未退出，下一帧自动重试。", Theme.C.CYAN, Theme.C.BG, bw - 4)
        self:present()
    end)
    return true
end

function Render:shutdown()
    local gpu = self.gpu
    if gpu then
        if self.buf then gcall(gpu, "freeBuffer", self.buf) end
        gcall(gpu, "setActiveBuffer", 0)
    end
    self.buf = nil
    self.hasScreen = false
    self.headless = true
    return true
end

return Render
