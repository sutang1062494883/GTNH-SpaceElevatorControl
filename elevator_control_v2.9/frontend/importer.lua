local Theme = require("theme")
local Text = require("textpad")
local W = require("widgets")
local Mining = require("mining")
local Match = require("ore_match")
local Products = require("backend/products")
local Monitor = require("frontend/monitor")
local Ore = require("ore_picker")
local C,rect = Theme.C,W.rect
local M = {}
local modes={"speed","energy","supply"}
local fields={"goal","rawLimit","restart","mode"}

local function recount(m)
    m.valid,m.count,m.pending,m.skipped=0,0,0,0
    for _,row in ipairs(m.rows) do
        if row.locked then m.skipped=m.skipped+1
        elseif row.plan then
            m.valid=m.valid+1
            if row.selected then m.count=m.count+1
            elseif not row.auto then m.pending=m.pending+1 end
        else m.pending=m.pending+1 end
    end
end

local function restart(m,snap)
    m.settings,m.stock=Mining.context(snap)
    m.targets,m.plans,m.done=snap.targets,{},0
    for _,row in ipairs(m.rows) do row.plan=nil end
    recount(m)
end

function M.open(app,list,pushNumpad)
    local m={type="importer",list=list,pushNumpad=pushNumpad,page=1,
        mode="speed",goal=10000,rawLimit=Mining.DEFAULT_RAW_LIMIT,restart=0,rows={}}
    local seen={}
    for _,t in ipairs(app.state.lastSnapshot.targets) do seen[t.key]="已有" end
    for i,item in ipairs(list) do
        local key=Products.key(item)
        m.rows[i]={item=item,locked=seen[key],override={}}
        seen[key]=seen[key] or "重复"
    end
    restart(m,app.state.lastSnapshot)
    app:_pushModal(m)
end

local function update(m,row)
    if row.locked then row.status=row.locked; return end
    if not row.initialized then
        row.id,row.auto,row.source=Products.suggest(row.item)
        row.initialized=true
    end
    for _,key in ipairs(fields) do row[key]=row.override[key] or m[key] end
    row.oreKey=Match.key(row.id)
    row.plan,row.reason=nil,nil
    if row.manual then
        local valid,result=Mining.validate(row.oreKey,row.manual,m.settings)
        if valid then row.plan=result else row.reason=result end
    elseif row.id then
        local k=row.id..":"..row.mode
        local p=m.plans[k]
        if not p then
            local plan,reason=Mining.best(row.id,row.mode,m.settings,m.stock,m.targets)
            p={plan=plan,reason=reason}
            m.plans[k]=p
        end
        row.plan,row.reason=p.plan,p.reason
    end
    if row.plan and row.selected==nil then row.selected=row.auto end
    row.status=not row.id and "未匹配" or not row.plan and "无方案"
        or row.selected and not row.auto and "已确认" or row.source
end

-- 只分批重算推荐方案。矿物选择、勾选和单行覆盖保留在原行。
function M.idle(app,m)
    local st=app.state
    if not m or m.type~="importer" or st.modals[#st.modals]~=m or st.diagnostics or m.done==#m.rows then return false end
    for i=m.done+1,math.min(#m.rows,m.done+4) do
        update(m,m.rows[i])
        m.done=i
    end
    recount(m)
    return true
end

local function submit(app,m)
    if m.done<#m.rows or m.count==0 then return end
    local rows={}
    for _,row in ipairs(m.rows) do
        if row.plan and row.selected then
            rows[#rows+1]={sample=row.item,oreKey=row.oreKey,batch=row.plan.batch,manual=row.manual~=nil,
                explicit=true,goal=row.goal,rawLimit=row.rawLimit,restart=row.restart,strategy=row.mode}
        end
    end
    app:_pushModal({type="confirm",title="确认批量导入",accept="导入",
        lines={"新增 "..#rows.." 项，跳过 "..(#m.rows-#rows).." 格。","保留每行的开采物与库存设置。",
            "请确认加工线已接通，并保留样品至保存完成。"},
        onOk=function()
            if not app:_cmd("target.import",{rows=rows},true) then return end
            local st=app.state
            st.modals,st.tab,st.targetFilter={},"targets","item"
            st.pages.targets,st.targetDetail,st.lastTargetKey=1,false,nil
            st.selectedTarget=Products.key(rows[1].sample)
            app:_toast("已新增 "..#rows.." 个目标","ok")
        end})
end

local function choose(m,row,id)
    if row.id~=id then row.manual=nil end
    row.id,row.auto,row.source,row.selected=id,true,"自选",true
    update(m,row)
    recount(m)
end

local function edit(app,m,row)
    Monitor.open(app,row.id,row.item,{goal=row.goal,rawLimit=row.rawLimit,restart=row.restart,
        mode=row.mode,manual=row.manual,onApply=function(draft)
            for _,key in ipairs(fields) do
                if draft[key]~=row[key] then row.override[key]=draft[key] end
            end
            row.id,row.manual=draft.id,draft.manual
            choose(m,row,draft.id)
        end})
end

local function defaults(app,m,key)
    Monitor.number(app,m.pushNumpad,key,m[key],function(value)
        m[key]=value
        for _,row in ipairs(m.rows) do
            if not row.override[key] then row[key]=value end
        end
    end)
end

function M.handle(app,action,data)
    local st=app.state
    local m=st.modals[#st.modals]
    if not m or m.type~="importer" then return false end
    if action=="import.cancel" then app:_popModal()
    elseif action=="import.prev" or action=="import.next" then
        m.page=math.max(1,math.min(m.pages,m.page+(action=="import.prev" and -1 or 1)))
    elseif action=="import.all" or action=="import.none" then
        for _,row in ipairs(m.rows) do
            if row.plan and (action=="import.none" or row.auto) then
                row.selected=action=="import.all"
                update(m,row)
            end
        end
        recount(m)
    elseif action=="import.default" then defaults(app,m,data)
    elseif action=="import.mode" and Mining.modes[data] then
        if data~=m.mode then m.mode=data; restart(m,st.lastSnapshot) end
    elseif action=="import.refresh" then restart(m,st.lastSnapshot)
    elseif action=="import.submit" then submit(app,m)
    else
        local row=m.rows[data]
        if not row or row.locked or data>m.done then return true end
        if action=="import.toggle" and row.plan then
            row.selected=not row.selected
            update(m,row)
            recount(m)
        elseif action=="import.ore" then
            Ore.open(app,function(id) choose(m,row,id) end,row.id,row.item)
        elseif action=="import.edit" then edit(app,m,row)
        elseif action=="import.goal" then
            Monitor.number(app,m.pushNumpad,"goal",row.goal,function(n)
                row.override.goal,row.goal=n,n
            end)
        elseif action=="import.reset" then
            row.override,row.manual={},nil
            update(m,row)
            recount(m)
        end
    end
    return true
end

local function strip(ctx,x,y,w,h,items)
    local bw=math.floor((w+1)/#items)
    for i,b in ipairs(items) do
        local dx=(i-1)*bw
        ctx.button(rect(x+dx,y,i==#items and w-dx or bw-1,h),b[1],b[2],b[3],b[4])
    end
end

function M.render(dc,ctx,m)
    local ready=m.done==#m.rows
    local r=W.modalBox(dc,ctx,148,45,"批量导入  "..m.done.."/"..#m.rows.."    已选 "..m.count.."    待处理 "..m.pending.."    跳过 "..m.skipped)
    local x,y,w=r.x+2,r.y+1,r.w-4
    local large=w>=96 and r.h>=32
    local bh=large and 2 or 1
    local bottom=r.y+r.h-bh-1
    local restart=m.restart==0 and ("全局 "..ctx.snap.tunables.ITEM_RESTART_PERCENT) or m.restart
    local goalLabel=w>=70 and "统一目标 " or "目标 "
    local limitLabel=w>=70 and "开采上限 " or "上限 "
    strip(ctx,x,y,w,bh,{{goalLabel..Theme.shortNum(m.goal),"import.default","goal"},
        {limitLabel..(m.rawLimit==0 and "关闭" or Theme.shortNum(m.rawLimit)),"import.default","rawLimit"},
        {"重启 "..restart.."%","import.default","restart"}})
    y=y+bh
    local options={}
    for i,k in ipairs(modes) do options[i]={Mining.modes[k],"import.mode",k,{selected=m.mode==k}} end
    strip(ctx,x,y,w,bh,options)
    y=y+bh
    strip(ctx,x,y,w,bh,{{"全选匹配","import.all",nil,{disabled=not ready}},
        {"全不选","import.none",nil,{disabled=not ready}},{"重算","import.refresh"}})
    y=y+bh+1
    local rowH=large and 3 or 2
    local room=bottom-y-3
    m.page,m.pages,m.first,m.last=W.paginate(#m.rows,m.page,math.max(1,math.floor(room/rowH)))
    local nameX=x+5
    local tail=large and 45 or 20
    local oreX=nameX+math.floor((w-5-tail)/2)
    local goalX=x+w-tail
    local statusX=x+w-8
    local function cell(xx,yy,width,text,fg,bg)
        W.text(dc,xx,yy,width-1,text,fg,bg)
    end
    cell(nameX,y,oreX-nameX,"监控物品",C.DIM)
    cell(oreX,y,goalX-oreX,"开采物",C.DIM)
    cell(goalX,y,12,"目标量",C.DIM)
    if large then
        cell(goalX+12,y,13,"开采上限",C.DIM)
        cell(goalX+25,y,12,"重启",C.DIM)
    end
    W.text(dc,statusX,y,8,"状态",C.DIM)
    for i=m.first,m.last do
        local row=m.rows[i]
        local yy=y+1+(i-m.first)*rowH
        local checked=row.plan and row.selected
        local bg=checked and C.SEL or i%2==0 and C.ROW or C.PANEL
        local fg=row.locked and C.DIM or C.TEXT
        local plan=row.plan
        dc:fill(x,yy,w,rowH," ",fg,bg)
        local ore=Mining.items[row.id]
        local status=i>m.done and "待算" or row.status
        cell(x,yy,5,plan and (checked and "[x]" or "[ ]") or "-",C.CYAN,bg)
        cell(nameX,yy,oreX-nameX,Text.clean(row.item.label or row.item.name),fg,bg)
        cell(oreX,yy,goalX-oreX,ore and ore[1] or row.locked and "-" or "选择 >",C.PURPLE,bg)
        cell(goalX,yy,12,row.goal and Theme.shortNum(row.goal) or "-",C.CYAN,bg)
        if large then
            cell(goalX+12,yy,13,row.rawLimit and (row.rawLimit==0 and "关闭" or Theme.shortNum(row.rawLimit)) or "-",fg,bg)
            cell(goalX+25,yy,12,row.restart and (row.restart==0 and "全局" or row.restart.."%") or "-",fg,bg)
        end
        W.text(dc,statusX,yy,8,status,checked and C.GREEN or C.YELLOW,bg)
        local text="#"..(row.item.slot or i).."  "..(large and (Products.key(row.item):sub(3).."    ") or "")
        if plan then
            text=text..(row.manual and "手动" or Mining.modes[row.mode]).."   T"..plan.drone.." / "..plan.distance
            if not large and w>=70 then
                text=text.."  上限 "..(row.rawLimit==0 and "关" or Theme.shortNum(row.rawLimit))
                    .."  重启 "..(row.restart==0 and "全局" or row.restart.."%")
            end
        else text=text..(row.reason or "") end
        cell(nameX,yy+1,w-16,text,C.DIM,bg)
        if not row.locked and i<=m.done then
            if plan then ctx.addHit(rect(x,yy,5,rowH),"import.toggle",i) end
            ctx.addHit(rect(nameX,yy,oreX-nameX,1),"import.edit",i)
            ctx.addHit(rect(oreX,yy,goalX-oreX,1),"import.ore",i)
            ctx.addHit(rect(goalX,yy,12,1),"import.goal",i)
            ctx.addHit(rect(goalX+12,yy,x+w-goalX-12,1),"import.edit",i)
            ctx.addHit(rect(nameX,yy+1,w-16,1),"import.edit",i)
            if next(row.override) or row.manual then
                ctx.button(rect(x+w-11,yy+1,11,1),"恢复默认","import.reset",i)
            end
        end
    end
    W.text(dc,x,bottom-2,w,"点监控物编辑，点开采物换矿，点目标量修改。",C.DIM)
    W.text(dc,x,bottom-1,w,large and "顶部统一设置保留单行修改。待确认和多候选需自行勾选，未匹配可直接换矿。" or "单行设置优先，待确认须单独勾选。",C.YELLOW)
    strip(ctx,x,bottom,w,bh,{{"上页","import.prev",nil,{disabled=m.page==1}},
        {m.page.."/"..m.pages,nil,nil,{disabled=true}},{"下页","import.next",nil,{disabled=m.page==m.pages}},
        {"返回","import.cancel"},{ready and ("导入 "..m.count) or "计算中","import.submit",nil,{primary=true,disabled=not ready or m.count==0}}})
end
return M
