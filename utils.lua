-- utils.lua
-- 通用工具：数字格式化、流体名归一化、参数编码
local utils = {}

function utils.formatNumber(num)
    if not num or num == 0 then return "0" end
    local str = tostring(math.floor(num))
    local reversed = string.reverse(str)
    local formatted = string.gsub(reversed, "(%d%d%d)", "%1,")
    return string.reverse(formatted):gsub("^,", "")
end

function utils.formatShortNumber(num)
    if not num or num == 0 then return "0" end
    local absNum = math.abs(num)
    if absNum >= 1e12 then return string.format("%.2fT", num / 1e12)
    elseif absNum >= 1e9 then return string.format("%.2fG", num / 1e9)
    elseif absNum >= 1e6 then return string.format("%.2fM", num / 1e6)
    elseif absNum >= 1e3 then return string.format("%.2fK", num / 1e3)
    else return tostring(math.floor(num))
    end
end

-- 解析带 k/m/g/t 后缀的数量输入
function utils.parseAmount(v)
    local n, u = tostring(v):match("^([%d%.]+)([kKmMgGtT]?)$")
    n = tonumber(n) or 0
    u = (u or ""):lower()
    return n * (u == "k" and 1e3 or u == "m" and 1e6 or u == "g" and 1e9 or u == "t" and 1e12 or 1)
end

function utils.validAmount(v)
    return tostring(v):match("^%d+%.?%d*[kKmMgGtT]?$") ~= nil
end

-- 流体名归一化：返回 cleanName（无modid小写）, rawName（带modid）
function utils.normFluid(name)
    local raw = name
    if not raw:find(":") then raw = "gregtech:" .. raw end
    local clean = raw:lower():match(":(.+)$") or raw:lower()
    return clean, raw
end

-- 生产参数编码：等级*1000+编号（沿用旧 ME batch 编码）
function utils.encodePara(level, code)
    return (level or 0) * 1000 + (code or 0)
end

function utils.decodePara(para)
    para = tonumber(para) or 0
    return math.floor(para / 1000) % 100, para % 1000
end

return utils
