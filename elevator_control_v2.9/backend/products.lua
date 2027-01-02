-- 这里只给出建议，不决定两种物品能否绑定。GT5-Unofficial 5.09.54.279
-- MetaGeneratedItem01 中粉、宝石的前缀序号分别为 2 和 8。
local Mining = require("mining")
local Match = require("ore_match")
local M = {}
local metaItem = "gregtech:gt.metaitem.01"
local vanilla = {
    [500]={"minecraft:diamond","钻石"}, [501]={"minecraft:emerald","绿宝石"},
    [535]={"minecraft:coal","煤"}, [810]={"minecraft:redstone","红石"},
    [522]={"minecraft:quartz","下界石英"}, [526]={"minecraft:dye","青金石",4},
    [506]={"minecraft:nether_star","下界之星"},
}
local gems = {[502]=true,[503]=true,[504]=true,[507]=true,[509]=true,[510]=true,[513]=true}
-- 不自动推测铂系、独居石等特殊加工链的最终物品。
local special = {[52]=true,[83]=true,[84]=true,[85]=true,[520]=true,[905]=true,
    [542]=true,[543]=true,[544]=true,[545]=true,[540]=true,[541]=true,[347]=true,
    [516]=true,[394]=true,[978]=true,[856]=true,[110]=true}
local function stack(name,damage,label)
    return {name=name,damage=damage,label=label}
end
function M.raw(id)
    local r=Mining.items[id]
    if r then return stack(r[2],r[3],r[1]) end
end
function M.default(id)
    local r=Mining.items[id]
    if not r then return end
    -- 蕴魔石也使用 GT 矿石方块，显示名未必以“矿石”结尾。
    if r[2] ~= "gregtech:gt.blockores2" then
        if not r[1]:match("矿石$") then return M.raw(id) end
        return nil
    end
    local meta = r[3] % 1000
    if special[meta] then return end
    local v = vanilla[meta]
    if v then return stack(v[1], v[3] or 0, v[2]) end
    local name = r[1]:gsub("^末地",""):gsub("^下界",""):gsub("矿石$","")
    if gems[meta] then return stack(metaItem,8000+meta,name) end
    return stack(metaItem,2000+meta,name.."粉")
end

function M.key(item)
    return "I:"..item.name..":"..math.floor(item.damage or 0)
end

local reverse = {}
for id in ipairs(Mining.items) do
    local item=M.default(id)
    if item and not Match.direct(item,id) then
        local key=M.key(item)
        reverse[key]=reverse[key] or {}
        table.insert(reverse[key],id)
    end
end

-- 返回首选、是否可以默认勾选、来源说明。精确直出优先于加工。
function M.suggest(item)
    local key=M.key(item)
    local direct=Mining.index(key)
    if direct then return direct,true,"直出" end
    local ids=reverse[key]
    if ids and #ids==1 then return ids[1],true,"已匹配" end
    if not ids then ids=Match.candidates(item) end
    if #ids==0 then return nil,false,"未匹配" end
    return ids[1],false,#ids>1 and "多候选" or "待确认"
end
return M
