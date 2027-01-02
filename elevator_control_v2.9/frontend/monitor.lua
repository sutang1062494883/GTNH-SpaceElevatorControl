local W = require("widgets")
local Theme = require("theme")
local Mining = require("mining")
local Match = require("ore_match")
local Products = require("backend/products")
local Ore = require("ore_picker")
local Text = require("textpad")
local plasma = require("backend/plasma").types
local C, rect = Theme.C, W.rect
local M = {}
local modes = {"speed","energy","supply"}

function M.refresh(m, snap)
    m.settings,m.stock=Mining.context(snap)
    if m.manual then
        local ok, result = Mining.validate(Match.key(m.id),m.manual,m.settings)
        if ok then m.plan, m.reason=result,nil else m.plan,m.reason=nil,result end
    else
        m.plan,m.reason=Mining.best(m.id,m.mode,m.settings,m.stock,snap.targets)
    end
    m.range=m.plan and Mining.range(m.id,m.plan.drone,m.settings)
    m.shared=0
    if m.id then
        local key=Match.key(m.id)
        for _,t in ipairs(snap.targets) do
            if t.kind=="item" and t.oreKey==key and not (m.target and t.key==m.target.key) then
                m.shared=m.shared+1
            end
        end
    end
    m.checked=snap.time
end

local function inspect(app,m)
    local raw=Products.raw(m.id)
    m.raw=raw and app.backend.previewItem(raw)
    if m.item then m.item=app.backend.previewItem(m.item) end
    M.refresh(m,app.state.lastSnapshot)
end

function M.open(app,id,item,opts)
    opts=opts or {}
    local t=opts.target
    local m={type="monitor",id=id,item=item,target=t,onApply=opts.onApply,
        auto=item==nil and not t,goal=tonumber(opts.goal) or 10000,
        rawLimit=opts.rawLimit or Mining.DEFAULT_RAW_LIMIT,restart=opts.restart or 0,
        mode=opts.mode or "speed",manual=opts.manual}
    if m.auto then m.item=Products.default(id) end
    if t then
        m.goal,m.rawLimit,m.restart=t.goal,t.rawLimit or Mining.DEFAULT_RAW_LIMIT,t.customRestart or 0
        m.mode=t.strategy or "speed"
        if not t.strategy and not t.review then m.manual=t.batch end
    end
    inspect(app,m)
    app:_pushModal(m)
    return true
end

local function changeItem(app,m,item)
    if not item then return end
    m.auto=false
    m.item=app.backend.previewItem(item)
end

local function manualItem(app,m)
    Text.open(app,"监控物品  /  模组名:物品名[:Damage]","",172,function(s)
        s=s:match("^%s*(.-)%s*$")
        local name,meta=s:match("^(.+:.+):(%d+)$")
        name=name or s
        if #name>160 or not name:match("^[%w_%.%-]+:[%w_%.%-/]+$") or (meta and tonumber(meta)>2147483647) then
            app:_toast("请输入有效物品 ID 和 Damage","warn"); return false
        end
        local item={name=name,damage=tonumber(meta) or 0}
        local id=Mining.index(Products.key(item))
        item.label=id and Mining.items[id][1] or (name .. ":" .. item.damage)
        changeItem(app,m,item)
    end)
end

function M.number(app,push,key,value,save)
    local label=({goal="目标库存",rawLimit="开采物上限  /  0 关闭",restart="重启百分比  /  0 跟随全局"})[key]
    push(app,label,value,function(n)
        local min,max=key=="goal" and 1 or 0,key=="restart" and 100 or 1e15
        if n<min or n>max or n%1~=0 then
            app:_toast("请输入 "..min.." 至 "..max.." 的整数","warn")
        else save(math.floor(n)) end
    end)
end

function M.action(app,action,data,push,editParams)
    local m=app.state.modals[#app.state.modals]
    if not m or m.type~="monitor" then return false end
    if action=="monitor.exit" then app:_popModal()
    elseif action=="monitor.ore" then
        Ore.open(app,function(id)
            if id~=m.id then
                m.id,m.manual=id,nil
                if m.auto then m.item=Products.default(id) end
                inspect(app,m)
            end
        end,m.id,not m.auto and m.item or nil)
    elseif action=="monitor.check" then inspect(app,m)
    elseif action=="monitor.strategy" and Mining.modes[data] then
        m.mode,m.manual=data,nil
        M.refresh(m,app.state.lastSnapshot)
    elseif action=="monitor.params" and m.id then
        editParams(app,true,m.manual or (m.plan and m.plan.batch) or 1001,function(batch)
            local ok,why=Mining.validate(Match.key(m.id),batch,Mining.context(app.state.lastSnapshot))
            if not ok then app:_toast(why,"warn"); return false end
            m.manual=batch
            M.refresh(m,app.state.lastSnapshot)
            return true
        end)
    elseif action=="monitor.number" then
        M.number(app,push,data,m[data],function(n) m[data]=n end)
    elseif m.onApply then return false
    elseif action=="monitor.sample" then
        require("frontend/samples").open(app,function(item) changeItem(app,m,item) end)
    elseif action=="monitor.manual" then manualItem(app,m)
    elseif action=="monitor.direct" then changeItem(app,m,m.raw)
    elseif action=="monitor.label" and m.item then
        Text.open(app,"监控物品显示名称",m.item.label,160,function(s)
            m.item.label=s:find("%S") and s or m.item.name
            m.auto=false
        end)
    else return false end
    return true
end

function M.save(app,m)
    if not m.item then app:_toast("请选择监控物品或输入 ID","warn"); return end
    if not m.id then app:_toast("请先选择开采物","warn"); return end
    local old=m.plan
    M.refresh(m,app.state.lastSnapshot)
    if not m.plan then app:_toast(m.reason,"warn"); return end
    if not old or old.batch~=m.plan.batch then app:_toast("采矿参数已变化，请核对后保存","warn"); return end
    if m.onApply then
        m.onApply(m)
        app:_popModal()
        return
    end
    local item=m.item
    local key=m.target and m.target.key
    local args={key=key,itemName=item.name,damage=item.damage,label=item.label,
        sampleLabel=item.sampleLabel,oreNames=item.oreNames,explicit=true,processConfirmed=not Match.direct(item,m.id),
        oreKey=Match.key(m.id),batch=m.plan.batch,rawLimit=m.rawLimit,goal=m.goal,restart=m.restart}
    if not m.manual then args.strategy=m.mode end
    if not app:_cmd("target.mine",args,true) then return end
    local newKey=Products.key(item)
    if key and app.state.chartKey==key then app.state.chartKey=newKey end
    app:_popModal()
    app:_toast("已保存 "..m.raw.label.." → "..item.label..(m.target and not m.target.enabled and "  请启用目标" or ""),"ok")
    return newKey
end

local function buttons(ctx,x,y,w,h,items)
    local step=math.floor((w+1)/#items)
    for i,b in ipairs(items) do
        local dx=(i-1)*step
        ctx.button(rect(x+dx,y,i==#items and w-dx or step-1,h),b[1],b[2],b[3],b[4])
    end
end
local function stock(item)
    if not item then return "" end
    return item.error and "ME 不可读" or "库存 "..Theme.comma(item.count)
end
local function identity(item)
    return item and Products.key(item):sub(3) or "从样品箱选择、输入 ID 或监控开采物"
end
local function header(dc,ctx,m,x,y,w,h,right)
    local item=m.raw
    if right then item=m.item end
    local color=right and C.CYAN or C.PURPLE
    W.frame(dc,rect(x,y,w,h),right and "监控物品" or "电梯开采物",color)
    local title=item and item.label or (right and "请选择监控物品" or "请选择开采物")
    W.text(dc,x+2,y+2,w-4,title,item and C.BRIGHT or C.YELLOW,C.PANEL)
    W.text(dc,x+2,y+3,w-4,(not item and not right) and "从电梯目录选择采矿产物" or identity(item),C.DIM,C.PANEL)
    W.text(dc,x+2,y+5,w-4,stock(item),color,C.PANEL)
    if not right then
        ctx.button(rect(x+2,y+h-4,w-4,3),item and "重新选矿" or "选择开采物","monitor.ore",nil,{fg=C.PURPLE})
    elseif m.onApply then
        W.text(dc,x+2,y+h-3,w-4,"批量导入使用样品箱中的监控物品",C.DIM,C.PANEL)
    else
        buttons(ctx,x+2,y+h-4,w-4,3,{{"样品箱","monitor.sample"},{"输入 ID","monitor.manual"},
            {"直接监控","monitor.direct",nil,{disabled=not m.raw}},{"改名","monitor.label",nil,{disabled=not item}}})
    end
end

function M.render(dc,ctx,m)
    if ctx.snap.time-(m.checked or 0)>=10 then M.refresh(m,ctx.snap) end
    local title=m.onApply and "编辑导入项" or m.target and "编辑采矿目标" or "新建采矿目标"
    local r=W.modalBox(dc,ctx,132,40,title,{exitAction="monitor.exit"})
    local x,y,w=r.x+2,r.y+2,r.w-4
    local large=w>=100 and r.h>=34
    local bh=large and 3 or r.h>=21 and 2 or 1
    local bottom=r.y+r.h-bh-1
    local function line(s,color)
        W.text(dc,x,y,w,s,color or C.TEXT,C.BG)
        y=y+1
    end
    if large then
        local half=math.floor((w-3)/2)
        header(dc,ctx,m,x,y,half,11,false)
        W.text(dc,x+half,y+5,3," →",C.CYAN)
        header(dc,ctx,m,x+half+3,y,w-half-3,11,true)
        y=y+12
    else
        for i=1,2 do
            local item=m.raw
            if i==2 then item=m.item end
            local color=i==1 and C.PURPLE or C.CYAN
            local label=item and item.label or "未设置"
            local buttonW=i==1 and 12 or (m.onApply and 0 or 8)
            W.text(dc,x,y,w-buttonW-1,(i==1 and "开采  " or "监控  ")..label.."   "..stock(item),item and color or C.YELLOW)
            if buttonW>0 then
                ctx.button(rect(x+w-buttonW,y,buttonW,1),i==1 and "重新选矿" or "改名",
                    i==1 and "monitor.ore" or "monitor.label",nil,{disabled=i==2 and not item})
            end
            y=y+1
            if r.h>=18 then line((not item and i==1) and "从电梯目录选择采矿产物" or identity(item),C.DIM) end
        end
        if not m.onApply then
            buttons(ctx,x,y,w,bh,{{"样品箱","monitor.sample"},{"输入 ID","monitor.manual"},
                {"直接监控","monitor.direct",nil,{disabled=not m.raw}}})
            y=y+bh
        end
    end
    if not m.raw then line("请选择电梯能够直接开采的物品",C.YELLOW)
    elseif not m.item then line("特殊加工或未知产物，请自行指定监控物品",C.YELLOW)
    elseif Match.direct(m.item,m.id) and m.rawLimit>0 and m.rawLimit<m.goal then
        line("开采上限低于库存目标，可能提前停机。",C.YELLOW)
    elseif Match.direct(m.item,m.id) then line("监控电梯直接产物",C.GREEN)
    else line("请核对加工线。单机开采速度不含成品加工收率。",C.YELLOW) end
    if large then y=y+1 end
    local restart=m.restart==0 and ("全局 "..ctx.snap.tunables.ITEM_RESTART_PERCENT) or m.restart
    local goalLabel=w>=70 and "目标库存 " or "目标 "
    local limitLabel=w>=70 and "开采上限 " or "上限 "
    buttons(ctx,x,y,w,bh,{{goalLabel..Theme.shortNum(m.goal),"monitor.number","goal",{fg=C.CYAN}},
        {limitLabel..(m.rawLimit==0 and "关闭" or Theme.shortNum(m.rawLimit)),"monitor.number","rawLimit"},
        {"重启 "..restart.."%","monitor.number","restart"}})
    y=y+bh
    if large then y=y+1; line("采矿策略",C.DIM) end
    local choices={}
    for i,k in ipairs(modes) do choices[i]={Mining.modes[k],"monitor.strategy",k,{selected=not m.manual and k==m.mode}} end
    choices[4]={"手动参数","monitor.params",nil,{selected=m.manual~=nil,disabled=not m.id}}
    buttons(ctx,x,y,w,bh,choices)
    y=y+bh+(large and 1 or 0)
    local plan,s=m.plan,m.settings
    if plan then
        line((m.manual and "手动" or "推荐").."  T"..plan.drone.."   距离 "..plan.distance.."   单机开采 "..string.format("%.4g 个/秒",plan.rate),C.GREEN)
    else line(m.reason or "暂无方案",C.YELLOW) end
    if y<bottom then
        local tier=s.preview and "预览 Mk-III" or s.unknown and "估 Mk-I" or "Mk-"..({"I","II","III"})[s.MINER_TIER]
        line(tier.."   "..plasma[s.PLASMA_LEVEL][1].."("..(s.plasmaSource or "估")..")  算力 "..(s.MINER_COMPUTE==0 and "估充足" or s.MINER_COMPUTE),C.DIM)
    end
    if plan and y<bottom then
        line(string.format("平均并行 %.2f   %s EU/t   ",plan.parallel,Theme.shortNum(plan.power))
            .. (m.stock and ((m.stock[plan.drone] or 0)>0 and "无人机可用" or "缺少该无人机") or "无人机库存未知"),C.DIM)
    end
    if plan and y<bottom then line("可采距离  "..m.range,C.DIM) end
    if y<bottom then
        if m.shared>0 then
            line("另有 "..m.shared.." 项监控使用此开采物，参数相同可连续补货。",C.CYAN)
        else line("监控库存决定补货，开采物达上限暂停。0 关闭上限。",C.DIM) end
    end
    if m.target and m.target.review and y<bottom then line("保存后需重新启用该目标。",C.YELLOW) end
    buttons(ctx,x,bottom,w,bh,{{"取消","monitor.exit"},{"刷新库存","monitor.check"},
        {m.onApply and "应用到本行" or m.target and "保存修改" or "确认添加","monitor.save",nil,
            {primary=true,disabled=not (m.item and plan)}}})
end
return M
