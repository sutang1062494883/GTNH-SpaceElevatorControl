local Mining = require("mining")
local Match = require("ore_match")
local Products = require("backend/products")
local Theme = require("theme")
local W = require("widgets")
local C, rect = Theme.C, W.rect
local M = {}

-- 目录只负责选择开采物。替换已有开采物时不接触库存样品。
function M.open(app, choose, current, sample)
    local list = Mining.search("")
    local suggested = {}
    if sample then
        local first = Products.suggest(sample)
        local extra = Match.candidates(sample)
        local order = {}
        local function add(id)
            if id and not suggested[id] then
                order[#order+1], suggested[id] = id,true
            end
        end
        add(first)
        for _,id in ipairs(extra) do add(id) end
        for _,id in ipairs(list) do if not suggested[id] then order[#order+1]=id end end
        list = order
    end
    app.state.pages.ores = 1
    app:_pushModal({type="ore", list=list, all=list, query="", choose=choose,
        current=current, sample=sample, suggested=suggested})
    return true
end

function M.filter(app, m, q)
    local list = q == "" and m.all or Mining.search(q)
    if #list == 0 and q ~= "" then list = Match.match({label=q}) end
    m.list, m.query, app.state.pages.ores = list, q, 1
end

function M.render(dc, ctx, m)
    local title = m.sample and ("选择开采物  /  监控 " .. m.sample.label) or ("目录选矿  /  " .. #m.list .. " 种直接产物")
    local r = W.modalBox(dc,ctx,138,43,title,{exitAction="modal.close"})
    local x,y,w = r.x+2,r.y+2,r.w-4
    local large = w>=100 and r.h>=32
    local bh = large and 3 or 1
    local cw = large and math.floor((w-2)/2) or w
    local cols = large and 2 or 1
    local rowH = large and 2 or 1
    local search = w-10
    dc:fill(x,y,search,bh," ",C.TEXT,C.PANEL)
    local query = m.query ~= "" and require("textpad").tail(m.query,search-3) .. "_" or "拼音 / 中文 / ID / Damage / #编号"
    W.text(dc,x+1,y+math.floor(bh/2),search-2,query,C.CYAN,C.PANEL)
    ctx.addHit(rect(x,y,search,bh),"ore.search")
    ctx.button(rect(x+search+1,y,9,bh),"清空","ore.clear")
    y=y+bh+1
    for col=0,cols-1 do
        local xx=x+col*(cw+2)
        W.text(dc,xx+1,y,cw-2,"编号  电梯开采物",C.DIM)
        W.text(dc,xx+math.floor(cw*0.55),y,math.floor(cw*0.45),m.sample and "选择提示" or "默认监控",C.DIM)
    end
    y=y+1
    local footer=r.y+r.h-bh-1
    local capacity=math.max(1,math.floor((footer-y-1)/rowH))*cols
    local page,count,first,last=W.paginate(#m.list,ctx.state.pages.ores,capacity)
    ctx.state.pages.ores=page
    if #m.list==0 then W.text(dc,x,y,w,"无匹配产物",C.YELLOW) end
    for i=first,last do
        local id=m.list[i]
        local row=math.floor((i-first)/cols)
        local xx,yy=x+(i-first)%cols*(cw+2),y+row*rowH
        local bg=id==m.current and C.SEL or row%2==0 and C.PANEL or C.ROW
        local mid=math.floor(cw*0.55)
        dc:fill(xx,yy,cw,rowH," ",C.TEXT,bg)
        W.text(dc,xx+1,yy,4,string.format("%03d",id),C.DIM,bg)
        W.text(dc,xx+7,yy,mid-8,Mining.items[id][1],C.BRIGHT,bg)
        local product=Products.default(id)
        local label=product and product.label or "自行指定"
        local fg=product and C.CYAN or C.YELLOW
        if m.sample then
            label=id==m.current and "当前开采" or Match.direct(m.sample,id) and "直接产出"
                or m.suggested[id] and "加工候选" or "自选"
            fg=m.suggested[id] and C.CYAN or C.DIM
        end
        W.text(dc,xx+mid,yy,cw-mid-1,label,fg,bg)
        ctx.addHit(rect(xx,yy,cw,rowH),"ore.select",id,{kind="row",id=id})
    end
    W.pager(dc,ctx,rect(x,footer,w-12,bh),"ores",page,count)
    ctx.button(rect(x+w-11,footer,11,bh),"取消","modal.close")
end
return M
