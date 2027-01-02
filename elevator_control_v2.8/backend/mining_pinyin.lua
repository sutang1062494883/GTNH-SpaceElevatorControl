-- 采矿目录和样品名共用读音；大写字母标记音节起点。
local readings = [[
A阿 An暗 Ao奥 Ba钯 Bai白 Bao宝 Bei钡 Bi铋 Bing冰 Bo伯铂 Bu钚
Chao超 Cheng成 Chi赤 Ci磁 Cui催 Dai戴 Dan蛋 Di地碲迪 Dian碘点 Diu铥
Du独毒 Dun沌 Duo多 E锇 Fan钒 Fang方 Fen粉 Feng风 Fu氟富
Gai钙 Gang钢岗 Gao锆 Ge铬镉 Gu钴 Gui硅 Ha哈 He合褐核 Hei黑 Hong红
Hu琥 Hua化花 Huang黄 Hui灰 Hun混 Huo火钬 Ji基级剂集 Jia镓 Jiao胶
Jie界解结 Jin金尽 Jing晶精 Ju居剧 Jue觉 Kong孔空 Kuai块 Kuang矿
Lai莱 Lan蓝镧 Lao酪铑 Li利锂 Liang量 Liao钌 Lin磷 Ling灵零 Liu硫流
Long龙 Lu镥 Lv绿铝 Ma玛 Mei煤镁镅 Meng锰 Mi秘 Mian棉 Ming冥 Mo末墨魔模
Mu母木姆钼 Na钠 Nai奶 Neng能 Ni铌 Nian黏 Nie镍 Nv钕 Peng硼 Pi铍 Po珀 Pu普
Qian铅 Qing青 Que雀 Sai赛 San三 Se色 Sha砂 Shan山闪钐 Shen深砷神 Sheng生
Shi石铈 Shu属 Shuang双 Shui水 Si四斯锶 Su素 Suan酸 Ta铊 Tai太态泰钛
Tan碳钽 Te特 Ti锑 Tie铁 Tong通铜 Tu土图钍 Wei卫 Wen温 Wu无武钨物
Xi稀锡 Xia下 Xiao硝 Xin心芯锌 Xing星醒 Xu序虚 Xuan玄 Ya亚 Yan岩盐
Yang阳氧 Yao妖 Yi钇铱镱 Yin银铟 Ying影英 You幽铀铕 Yu宇玉 Yuan元渊
Yun云蕴陨 Zhe锗 Zhi之秩纸 Zhong中终 Zhou宙 Zhu注 Zi子紫镃 Zuan钻

A锕 Ai砹锿 An氨铵 Bei锫 Chuan氚 Dan氮 Dao氘 De锝 Di镝 Dong氡 Er铒 Fang钫 Fei镄
Ga钆 Gong汞 Ha铪 Hai氦 Jia钾 Ju锔 Kai锎 Kang钪 Ke氪 Lai铼 Lao铹 Lei镭 Lv氯
Men钔 Na镎 Nai氖 Nuo锘 Po钷钋 Pu镨镤 Qing氢 Ru铷 Se铯 Te铽 Xi硒 Xian氙 Xiu溴 Ya氩

Ban板半 Bang棒 Bao包 Bei倍 Beng泵 Bian扁变 Biao标 Bo玻箔 Bu布部 Cai材彩 Cao槽糙
Ceng层 Chang长常 Che车 Chi齿池 Chong充 Chu初储 Chuan传 Chun纯 Ci瓷次 Cu粗
Da大打 Dai带 Dao导刀 De的 Deng等灯 Di低底 Dian电垫 Ding锭钉顶 Dong动冻 Du度镀
Duan短端锻 Fa阀发 Fan反繁 Fei废非 Feng封缝 Fu复覆负浮副 Gan杆干感 Gang刚缸
Gao高 Ge格隔 Gong工功 Guan管罐 Guang光 Gui轨规 Gun滚 Gu固 Han焊含 He盒 Hu护
Hua滑华 Huan环换 Hui回 Huo活 Ji机极计积激技 Jia加架夹 Jian件坚尖简 Jiang浆
Jiao焦角 Jie阶接节洁 Jing净镜 Ju聚锯矩 Jue绝 Ke颗壳可科克 Kong控 Ku库 Kuai快
Lan缆 Leng冷 Li粒力离璃理立 Lian炼链连 Liang两亮 Lie裂 Lu路炉 Lv滤 Lun轮 Luo螺络
Mai脉 Mei媒酶 Mi密米 Mian面 Ming明 Mo磨膜 Na纳 Nai耐 Nei内 Nong浓 Pei配 Pen喷
Pi皮批 Pian片 Pin品 Ping瓶平屏 Po破 Qi气器汽漆 Qiang强 Qie切 Qing清轻 Quan全
Ran燃染然 Re热 Rong熔溶容 Ruan软 San散 Sha沙 Shai筛 Shang上 Sheng升剩 Shi式室湿实饰
Shu束输数树术 Si丝 Su塑速 Sui碎髓 Suo缩锁 Tai台 Tan炭 Tao套陶 Tian天填 Tong桶筒统同
Tou头透 Wai外 Wang网 Wei微围维 Wan完弯丸 Wen稳 Xi细洗系吸息西 Xian线限显现纤
Xiang箱橡向 Xiao小效消 Xie械 Xin新信 Xing型形性 Xiu锈修 Xu蓄 Xun循 Ya压 Yan焰研
Yang样养 Ye液叶 Yi一移仪异 Yin引印 Ying硬应荧 Yong用永 You油有优 Yu余预狱
Yuan原圆源 Zai载再 Zao造 Zha渣闸 Zhen真振针 Zheng整蒸正 Zhi质制脂直织置
Zhuan转砖 Zhuang装状 Zhong重 Zong综棕 Zu组阻 Zuo座作
Bu不 Can残 Ci疵 Dan单 Fu腐 Jin浸 Mei美 Qi奇 Que缺 Ruo弱 Wu污 Xia瑕暇 Yan眼
Zang脏 Zhan粘 Zhen珍 Zhi致 Zhu铸珠
]]
local char = "[\194-\244][\128-\191]*"
local dict = {["（"] = "", ["）"] = ""}
for sound, group in readings:gmatch("(%a+)([^%a%s]+)") do
    for c in group:gmatch(char) do dict[c] = sound end
end

local aliases = {
    ["末地钯矿石"] = "MoDiPaKuangShi", ["钯粉"] = "PaFen",
    ["末地觉醒龙矿石"] = "MoDiJiaoXingLongKuangShi", ["黏土块"] = "ZhanTuKuai",
    ["末地太阳能级硅（多晶硅）矿石"] = "MoDiTaiYangNengJiGuiKuangShi",
    ["硅铍钇矿（Y）矿石"] = "GuiPiYiKuangKuangShi",
    ["钚-239矿石"] = "Pu239KuangShi", ["钚-241矿石"] = "Pu241KuangShi",
    ["铀-235矿石"] = "U235KuangShi", ["铀-238矿石"] = "U238KuangShi",
}
local function keys(label)
    local key = label:gsub("[%s_%-'()]", ""):gsub(char, dict)
    return key, key:gsub("[a-z]", ""), aliases[label]
end

local full, short, alias = {}, {}, {}
for i, item in ipairs(require("mining_data").items) do
    full[i], short[i], alias[i] = keys(item[1])
end

local tones = {}
for vowel, group in ([[aāáǎàĀÁǍÀ eēéěèĒÉĚÈ iīíǐìĪÍǏÌ oōóǒòŌÓǑÒ uūúǔùŪÚǓÙ vüǖǘǚǜÜǕǗǙǛ]]):gmatch("(%a)([^%a%s]+)") do
    for c in group:gmatch(char) do tones[c] = vowel end
end

local function normalize(q)
    q = q:gsub(char, tones):gsub("u\204\136", "v"):gsub("\204[\128\129\132\140]", "")
    q = q:gsub("u:", "v"):gsub("[%s%_%-'()]", ""):gsub("’", ""):gsub("（", ""):gsub("）", "")
    if not q:match("^[a-z][a-z0-9]*$") then return end
    q = q:gsub("^(xitu)([123])", function(s, n) return s .. ("i"):rep(tonumber(n)) end)
    return (q:gsub("([a-z])[1-5]%f[%D]", "%1"))
end

-- 首字母须大写，末尾也必须落在音节边界；其余字母可跨越完整音节。
local function pattern(q)
    return q:sub(1, 1):upper() .. q:sub(2):gsub("[a-z]", function(c) return "[" .. c .. c:upper() .. "]" end)
end

local function rank(key, query)
    local pos, best = 1
    while true do
        local first, last = key:find(query, pos)
        if not first then return best end
        if not key:find("^[a-z]", last + 1) then
            local left, right = key:sub(1, first - 1), key:sub(last + 1)
            if left == "" or left == "MoDi" or left == "XiaJie" or left == "MD" or left == "XJ" then
                if right == "" or right == "KuangShi" or right == "KuangKuangShi" or right == "Fen"
                    or right == "KS" or right == "KKS" or right == "F" then return 1 end
                best = 2
            else
                best = best or 3
            end
        end
        pos = first + 1
    end
end

return function(query)
    local q = normalize(query)
    if not q then return end
    local alt = q:gsub("([ln])u", "%1v")
    local spelling, initials = pattern(q), q:upper()
    local variant = alt ~= q and pattern(alt)
    return function(i)
        local key, brief, other
        if type(i) == "string" then key, brief, other = keys(i)
        else key, brief, other = full[i], short[i], alias[i] end
        local score = rank(key, spelling)
        if score then return score end
        score = (variant and rank(key, variant)) or (other and rank(other, spelling))
        if score then return score + 3 end
        score = rank(brief, initials)
        if score then return score + 6 end
    end
end
