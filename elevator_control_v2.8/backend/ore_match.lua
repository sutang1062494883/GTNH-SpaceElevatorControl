local Mining = require("mining")
local M = {}

function M.key(id)
    local row = Mining.items[id]
    if row then return "I:" .. row[2] .. ":" .. row[3] end
end

function M.has(ids, id)
    if type(ids) ~= "table" then return false end
    for _, n in ipairs(ids) do if n == id then return true end end
    return false
end

local function clean(s)
    return (s:lower():gsub("§[0-9a-fk-or]", ""):gsub("　", ""):gsub("（", ""):gsub("）", "")
        :gsub("[%s_%.%-%(%)]", ""))
end

-- 同材质的多维度矿石和直接产出的粉分开登记；只剥一层维度，保留下界石英、下界之星。
local material, other, dust, dimension, special = {}, {}, {}, {}, {}
for id, row in ipairs(Mining.items) do
    local s = clean(row[1])
    local dim = s:match("^末地") or s:match("^下界")
    if dim then s, dimension[id] = s:sub(#dim + 1), dim end
    local ore = s:match("^(.+)矿石$")
    local powder = s:match("^(.+)粉$")
    local key = ore or powder or s
    local first = material[key] or id
    material[key] = first
    if powder then dust[first] = id
    elseif first ~= id then other[first] = id
    elseif not ore and not dim then special[id] = true end
end

local aliases = [[
三元金属 Trinium
下界石英 NetherQuartz
火石 Firestone
石英岩 Quartzite
硫 Sulfur Sulphur
赛特斯石英 CertusQuartz 赛特斯石英水晶 塞特斯石英
双锂 Dilithium
合成玉 Orundum
妖金 Koboldite
方钍石 Thorianite
下界之星 NetherStar
中子 Neutronium 中子态素 中子素
云母 Mica
地之蕴魔石 InfusedEarth EarthInfusedStone
基岩 Bedrockium
太阳能级硅多晶硅 SiliconSG SolarGradeSilicon PolycrystallineSilicon 太阳能级硅 多晶硅
奥利哈钢 Oriharukon
奶酪 Cheese
孔雀石 Malachite
宇宙中子态素 CosmicNeutronium 宇宙中子素
山铜 Orikalkum Orichalcum
岩盐 RockSalt
幽冥剧毒结晶 Vyroxeres
戴斯 Desh
方解石 Calcite
方钠石 Sodalite
无尽催化剂 InfinityCatalyst InfiniteCatalyst
暗影秘银 Ceruclase
暗影金属 Shadow ShadowMetal
暗影铁 ShadowIron
木卫四冰 CallistoIce
氟碳镧铈矿 Bastnasite
水之蕴魔石 InfusedWater WaterInfusedStone
注魔金 InfusedGold
深渊铁 DeepIron
深空秘银 Mytryl
深铅 Ledox
混沌蕴魔石 InfusedEntropy EntropyInfusedStone
温特姆 Vinteum
火之蕴魔石 InfusedFire FireInfusedStone
灵宝 Ichorium
煤 Coal 煤炭
独居石 Monazite
玄武岩矿砂 BasalticMineralSand
生硅 Silicon RawSilicon 硅
盐 Salt
石墨 Graphite
石棉 Asbestos
砷 Arsenic
硅镁镍矿 Garnierite
硝石 Saltpeter Saltpetre
硼砂 Borax
碲 Tellurium
磁铁矿 Magnetite
磷灰石 Apatite
磷酸三钙 TricalciumPhosphate
磷酸盐 Phosphate
神秘水晶 MysteriousCrystal
神秘蓝金 Alduorite
秩序蕴魔石 InfusedOrder OrderInfusedStone
精金 Adamantium Adamantite
紫水晶 Amethyst
红宝石 Ruby
红石 Redstone
终末 Endium
绿宝石 Emerald
绿色蓝宝石 GreenSapphire
胶木 Vulcanite
花岗岩矿砂 GraniticMineralSand
蓝宝石 Sapphire
蓝金石 Lazurite
蓝黄玉 BlueTopaz
蛋白石 Opal
褐煤 Lignite
褐铜 Rubracium
觉醒龙 DraconiumAwakened AwakenedDraconium
通流琥珀金 ElectrumFlux FluxedElectrum
量子 Quantium
金 Gold 黄金
金红石 Rutile
钇 Yttrium
钒 Vanadium
钕 Neodymium
钛 Titanium
钡 Barium
钨 Tungsten Wolfram
钨酸锂 Tungstate LithiumTungstate
钯 Palladium
钻石 Diamond 金刚石
钼 Molybdenum
钽 Tantalum
铁 Iron
铂 Platinum 白金
铅 Lead
铋 Bismuth
铌 Niobium
铕 Europium
铜 Copper
铝土矿 Bauxite
铝 Aluminium Aluminum
铟 Indium
铥 Thulium
铬 Chrome Chromium
铬铁矿 Chromite
铱 Iridium
锂云母 Lepidolite
锂 Lithium
锇 Osmium
锌 Zinc
锑 Antimony
锡石 Cassiterite
锡石矿砂 CassiteriteSand
锡 Tin
镅 Americium
镉 Cadmium
镍 Nickel
镍黄铁矿 Pentlandite
镓 Gallium
镥 Lutetium
镱 Ytterbium
闪锌矿 Sphalerite
陨铁 MeteoricIron MeteoriteIron
青金石 Lapis LapisLazuli
风之蕴魔石 InfusedAir AirInfusedStone
黄玉 Topaz
黄铁矿 Pyrite
黄铜矿 Chalcopyrite
黑钚 BlackPlutonium
龙 Draconium
末影粉末 EndPowder
氟石 Fluorspar Fluorite 萤石
氧化富集硅岩混合物 EnrichedNaquadahOxideMixture NaquadahEnrichedOxideMixture
氧化硅岩混合物 NaquadahOxideMixture
氧化超能硅岩混合物 NaquadriaOxideMixture
泰伯利亚 Tiberium
玛玉灵 Manyullyn
生镃 TengamRaw RawTengam
硅铍钇矿y GadoliniteY
硫碲金锗矿 Alburnite
碘钙石 Lautarite
碲化金铊 Honeaite
神秘 Thaumium 神秘金属
稀土iii RareEarthIII 稀土Ⅲ
稀土ii RareEarthII 稀土Ⅱ
稀土i RareEarthI 稀土Ⅰ
莱普生石 Lepersonnite
虚空金属 Void VoidMetal
赤铅矿 Crocoite
钌 Ruthenium
钐 Samarium
钚239 Plutonium239 Pu239 239Pu 239钚
钚241 Plutonium241 Pu241 241Pu 241钚
钬 Holmium
钴 Cobalt
铀235 Uranium235 U235 235U 235铀
铀238 Uranium238 U238 238U 238铀
铑 Rhodium
银 Silver
锆石 Zircon
锰 Manganese
锶 Strontium
镁 Magnesium
镧 Lanthanum
阿迪特 Ardite
零点模块 ZeroPointModule ZPM
黏土块 ClayBlock BlockOfClay BlockClay 粘土块
龙之核心图纸 DraconicCoreSchematic SchematicDraconicCore
龙芯 DraconicCore
]]
for base, names in aliases:gmatch("(%S+) ([^\n]+)") do
    for name in names:gmatch("%S+") do material[name:lower()] = material[base] end
end

local prefixes = {
    "crushedcentrifuged", "crushedpurified", "crushed", "dustimpure", "dustpure", "dusttiny", "dustsmall",
    "dust", "ingothot", "ingot", "nugget", "gemexquisite", "gemflawless", "gemflawed", "gemchipped", "gem",
    "crystal", "rawore", "oresmall", "ore", "blockof", "block",
}
local suffixes = {"的粉末", "的粉", "粉末", "粉", "锭", "粒", "块", "矿石", "dust", "powder", "ingot", "nugget", "gem", "crystal", "ore", "block"}
local dimensions = {["末地"] = "末地", ["下界"] = "下界", endstone = "末地", ["end"] = "末地", netherrack = "下界", nether = "下界"}

local function resolve(s)
    if material[s] then return material[s] end
    if s == "uranium" or s == "铀" then return material["铀238"], material["铀235"] end
    if s == "plutonium" or s == "钚" then return material["钚239"], material["钚241"] end
    for prefix, dim in pairs(dimensions) do
        if s:sub(1, #prefix) == prefix then
            local id = material[s:sub(#prefix + 1)]
            if id and dimension[id] == dim then return id, nil, true end
            if id and dimension[other[id]] == dim then return other[id], nil, true end
        end
    end
end

local function parse(s)
    local id, isotope, exact = resolve(s)
    if id then return id, isotope, exact end
    if s:match("粉$") or s:match("dust$") then
        s = s:gsub("^tinypileof", ""):gsub("^smallpileof", ""):gsub("^小撮", ""):gsub("^小堆", "")
    end
    for _, form in ipairs(prefixes) do
        if s:sub(1, #form) == form then
            id, isotope, exact = resolve(s:sub(#form + 1))
            if id and not special[id] then return id, isotope, exact, form end
        end
    end
    for _, form in ipairs(suffixes) do
        if s:sub(-#form) == form then
            id, isotope, exact = resolve(s:sub(1, -#form - 1))
            if id and not special[id] then return id, isotope, exact, form end
        end
    end
end

local uranium, u235 = material["铀238"], material["铀235"]
local plutonium, pu241 = material["钚239"], material["钚241"]

function M.match(item)
    if type(item) ~= "table" then return {}, "无效样品" end
    local name = type(item.name) == "string" and item.name or ""
    local damage = tonumber(item.damage or 0)
    if name == "minecraft:bedrock" or (name == "minecraft:coal" and damage == 1) then
        return {}, "未匹配采矿产物"
    end
    if damage and damage >= 0 and damage % 1 == 0 then
        local id = Mining.index("I:" .. name .. ":" .. math.floor(damage))
        if id then return {id}, "物品 ID 和 Damage 一致" end
    end

    local ids, scores, best, reason = {}, {}, 0, "未匹配采矿产物"
    -- 每种来源只计一次，低三位依次为物品名、显示名、矿辞；高位区分默认同位素和明确变体。
    local function add(id, source, why, rank)
        local prev = scores[id] or 0
        if not scores[id] then ids[#ids + 1] = id end
        local strength = (rank or 0) * 8 + source
        if strength > best then best, reason = strength, why end
        local bits = prev % 8
        if bits % (2 * source) < source then bits = bits + source end
        scores[id] = math.max(prev - prev % 8, strength - source) + bits
    end
    local function check(value, source, why)
        if type(value) ~= "string" or value == "" then return end
        local id, isotope, exact, form = parse(clean(value))
        if not id then return end
        if isotope then
            -- GT 矿辞中 Uranium 和 Plutonium 默认分别是 238 和 239；仅有通用显示名时保留两种。
            if source == 4 then add(id, source, why, 1)
            else add(id, source, why); add(isotope, source, why) end
        elseif exact or special[id] or id == uranium or id == u235 or id == plutonium or id == pu241 then
            add(id, source, why, 2)
        elseif dust[id] and (form == "dust" or form == "powder" or (form and form:find("粉", 1, true))) then
            add(dust[id], source, why, 2)
        else
            add(id, source, why)
            if other[id] then add(other[id], source, why) end
        end
    end
    if type(item.oreNames) == "table" then
        for k, v in pairs(item.oreNames) do check(v == true and k or v, 4, "矿辞匹配") end
    else
        check(item.oreNames, 4, "矿辞匹配")
    end
    check(item.label, 2, "材料名匹配")
    if name == "minecraft:quartz" then check("NetherQuartz", 1, "物品名匹配")
    elseif name == "minecraft:dye" and damage == 4 then check("Lapis", 1, "物品名匹配")
    elseif name ~= "minecraft:coal" or damage == 0 then
        local token = name:match("^[^:]+:(.+)$") or name
        check(token:gsub("^item[._]?", ""), 1, "物品名匹配")
    end
    if #ids > 1 then
        local function narrow(a, b)
            if not scores[a] or not scores[b] then return end
            local left, right = math.floor(scores[a] / 8), math.floor(scores[b] / 8)
            if left > right then scores[b] = nil
            elseif right > left then scores[a] = nil end
        end
        narrow(uranium, u235)
        narrow(plutonium, pu241)
        for a, b in pairs(other) do narrow(a, b) end
        for a, b in pairs(dust) do narrow(a, b) end
        for i = #ids, 1, -1 do if not scores[ids[i]] then table.remove(ids, i) end end
        table.sort(ids, function(a, b)
            if scores[a] ~= scores[b] then return scores[a] > scores[b] end
            local x, y = item.label == Mining.items[a][1], item.label == Mining.items[b][1]
            if x ~= y then return x end
            if a == uranium or b == uranium then return a == uranium and a ~= b end
            return a < b
        end)
        if #ids > 1 then reason = reason .. "，请选产物" end
    end
    return ids, reason
end

-- 加工候选与物品精确匹配分开。GT5-Unofficial 5.09.54.279
-- SpaceMiningRecipes / PlatinumSludgeOutputs / WerkstoffLoader。
local oreForDust, powderForOre, residues = {}, {}, {}
for _, entry in ipairs({{83,69}, {84,70}, {85,47}, {52,53}}) do
    local meta = entry[1] + 2000
    local ore = Mining.index("I:gregtech:gt.blockores2:" .. meta)
    local powder = Mining.index("I:gregtech:gt.metaitem.01:" .. meta)
    oreForDust[powder], powderForOre[ore], residues[entry[2]] = ore, powder, ore
end

function M.direct(item, id)
    local ore = Mining.items[id]
    return ore and item.name == ore[2] and tonumber(item.damage or 0) == ore[3]
end

function M.candidates(item)
    local meta = tonumber(item.damage)
    if item.name == "bartworks:gt.bwMetaGenerateddust" and residues[meta] then
        return {residues[meta]}, "铂系中间产物，需确认加工线"
    end
    local ids, reason = M.match({name=item.name, damage=item.damage,
        label=item.sampleLabel or item.label, oreNames=item.oreNames})
    if #ids == 1 then
        local id = ids[1]
        if oreForDust[id] then
            return {id, oreForDust[id]}, "可直接采粉，选矿石需铂系处理"
        elseif powderForOre[id] and not M.direct(item,id) then
            return {powderForOre[id], id}, "请确认铂系加工原料"
        end
    elseif #ids == 0 then
        local name = clean(item.sampleLabel or item.label or "")
        if name:find("稀有金属渣",1,true) or name:find("稀有金属残渣",1,true)
            or name:find("rarestmetalresidue",1,true) then
            return {residues[69]}, "锇矿处理候选，需确认加工线"
        end
    end
    return ids, reason
end

function M.route(item, id)
    if M.direct(item, id) then return "电梯直出" end
    local name = Mining.items[id] and Mining.items[id][1] or ""
    if powderForOre[id] then
        return id == residues[69] and "铂系处理（经稀有金属渣）" or "铂系矿处理"
    end
    if name:find("硅岩",1,true) then return "硅岩处理" end
    if name:find("稀土",1,true) then return "稀土分离" end
    if name:find("矿石",1,true) then return "矿石加工" end
    return "后续加工"
end

return M
