-- 在项目目录下用独立的 Lua 5.2 / 5.3 运行。所有设备、文件和时钟均为内存模拟。
package.path = "./?.lua;./?/init.lua;./backend/?.lua;./frontend/?.lua;" .. package.path
local cfg = require("config")
local D, Mining, Match = require("devices"), require("mining"), require("ore_match")
local Binding = require("binding")
local oreKey, dustKey = Match.key(112), Match.key(168)
local dust = {name="gregtech:gt.metaitem.01",damage=2083,label="锇粉"}
assert(oreKey == "I:gregtech:gt.blockores2:2083" and dustKey == "I:gregtech:gt.metaitem.01:2083")
for tier, name in ipairs({"ProjectModuleMinerT1", "gt.projectmoduleminer.mkII.name","projectmoduleminer.tier_3"}) do
    local kind, n = D.identify(name)
    assert(kind == "miner" and n == tier)
end
assert(select(2,D.identify("projectmoduleminert11")) == nil)
assert(not cfg.isValidTunable("MINER_TIER"))
local function miner(t, gone) return {kind="miner",tier=t,gone=gone} end
local s = Mining.settings(cfg.CONFIG, {miner(3),miner(2),miner(1,true)}, {level=3})
assert(s.MINER_TIER == 2 and s.MINER_PARALLELS == 4 and s.PLASMA_LEVEL == 3)
assert(Mining.settings(cfg.CONFIG,{miner(nil)}).MINER_TIER == 1)
assert(not Mining.best(168,"speed",Mining.settings(cfg.CONFIG,{miner(1)})))
assert(Mining.validate(dustKey,7025,s) and not Mining.validate(dustKey,7024,s))
assert(Binding.check(dust,dustKey,false))
assert(not Binding.check(dust,oreKey,true))
assert(not Binding.check(dust,Match.key(96),true))
assert(Match.candidates({label="锇锭"})[1] == 168)
local P=require("backend/products")
assert(P.default(96).label=="铁粉" and P.default(96).damage==2032)
assert(P.default(102).label=="铜粉" and P.suggest(P.default(102))==102)
assert(P.default(93).name=="minecraft:diamond" and P.default(69).name=="minecraft:emerald")
assert(P.default(66).damage==8502 and P.default(43).name=="minecraft:coal")
for _,id in ipairs({15,34,39,41,63,92,97,109,112,128,136,137,138,147,148,149}) do assert(not P.default(id)) end
for _,id in ipairs({163,168,175,177,178}) do assert(Match.direct(P.default(id),id)) end
local plasma=require("backend/plasma")
assert(plasma.identify("helium")==nil and plasma.identify("plasma.helium")==1)
assert(plasma.identify("gregtech:plasma.bismuth")==2 and plasma.identify("氡等离子体")==3)
assert(plasma.identify("plasma.technetium")==4 and plasma.identify("钚-241等离子体")==5)
local ingot={name="example:ingot",damage=1,oreNames={"ingotOsmium"}}
assert(not Binding.check(ingot,oreKey,true))
ingot.processConfirmed=true
assert(Binding.check(ingot,oreKey,true))
assert(Binding.check(ingot,Match.key(96),true))
assert(Match.candidates({name="bartworks:gt.bwMetaGenerateddust",damage=69})[1] == 112)
for id=1,#Mining.items do
    local row=Mining.items[id]
    assert(Binding.check({name=row[2],damage=row[3]},Match.key(id),false))
end
local files, values = {}, {}
local ser = {}
function ser.serialize(value)
    values[#values+1] = cfg.clone(value)
    return tostring(#values)
end
function ser.unserialize(value) return cfg.clone(values[tonumber(value)]) end
package.loaded.serialization = ser
local fs = {}
function fs.exists(path) return files[path] ~= nil end
function fs.remove(path) files[path]=nil; return true end
function fs.rename(a,b) files[b],files[a]=files[a],nil; return true end
function fs.open(path) return {path=path} end
function fs.read(h)
    if not h.read then h.read=true; return files[h.path] end
end
function fs.write(h,str) files[h.path]=str; return true end
function fs.close() end
local legacy = "/elevator_config_v28.dat"
files[legacy] = ser.serialize({version=2,kind="config",data={tunables={MINER_TIER=1},
    targets={{kind="item",name=dust.name,damage=2083,label=dust.label,oreKey=oreKey,
        distance=10,droneLevel=7,batch=7010,goal=500,enabled=true,explicit=true}}}})
local clock, allowed, product, raw = 0,false,0,0
local stops,box,me=0,{},{}
local info, fluid, tank, amount = {},true,"plasma.radon",5000
local params={distance=5,parallels=1,cycle=false}
local types={A="gt_machine",B="transposer",C="me_interface",X="screen",Y="screen"}
local proxies={
    A={getName=function() return "ProjectModuleMinerT2" end,
       getParameters=function() return params end,
       setParameter=function(k,v) assert(not allowed); params[k]=v; return true end,
       isMachineActive=function() return allowed end, isWorkAllowed=function() return allowed end,
       setWorkAllowed=function(b) if not b then stops=stops+1 end; allowed=b; return true end,
       getSensorInformation=function() return info end},
    B={getInventorySize=function(side) return side==2 and math.max(1,#box) or 1 end,
       getStackInSlot=function(side,slot)
           if side==2 then return box[slot] end
           if side==1 then return {name=cfg.CONST.DRONE_ITEM,damage=6,size=1} end
       end,
       getFluidInTank=function(side)
           if side==4 then return {{name=tank,amount=amount,capacity=64000}} end
           if side==3 and types.Z then return {{name="plasma.helium",amount=850}} end
           error("no tank")
       end},
    C={getFluidsInNetwork=function()
           if not fluid then error("no energy") end
           return {{name="gregtech:plasma.plutonium-241",amount=2000},{name="plasma.radon",amount=3500}}
       end,
       getItemsInNetwork=function(q)
           return {{name=q.name,damage=q.damage,size=me[q.name] or (q.name==dust.name and product or raw)}}
       end}, X={},Y={},Z={}
}
local env = {filesystem=fs,computer={uptime=function() return clock end},component={
    list=function(t)
        local out={}
        for k,v in pairs(types) do if v==t then out[k]=v end end
        return out
    end,
    proxy=function(addr) if types[addr] then return proxies[addr] end end}}
local Backend=require("backend")
local b=Backend.new(env)
b.boot()
local snap=b.snapshot()
assert(files[legacy]=="1" and files[cfg.CONST.CONFIG_FILE] and snap.version=="2.9")
assert(snap.targets[1].review and not snap.targets[1].enabled)
assert(Mining.context(snap).MINER_TIER==2)
local function refresh()
    assert(b.command("plasma.refresh"))
    return b.snapshot().sides.item.plasma
end
local feed=refresh()
assert(feed.level==3 and feed.rows[5].me==2000 and feed.rows[3].tank==5000)
assert(not b.command("config.set",{name="MINER_TIER",value=1}))
types.Z="screen"
assert(not refresh().level)
assert(b.command("config.set",{name="PLASMA_SIDE",value=4}))
assert(refresh().level==3)
info={"Plasma Tier: 2","可用算力：720 CWU/t"}
feed=refresh()
assert(feed.level==2 and feed.compute==720)
info={}
amount=0
assert(not refresh().level)
local function alert(code)
    for _,a in ipairs(b.snapshot().alerts.list) do if a.code==code then return a end end
end
assert(alert("PLASMA_LOW"))
amount=5000
types.Z=nil
assert(refresh().level==3)
assert(not b.command("devices.forget",{addresses={"A"}}))
types.X,types.Y=nil,nil
assert(b.command("rescan"))
assert(b.snapshot().devices.summary.screens==0)
types.X="screen"
assert(not b.command("devices.forget",{addresses={"Y","X"}}))
assert(b.command("rescan"))
assert(b.command("devices.forget",{addresses={"Y"}}))
assert(#b.snapshot().devices.list==4)
types.Y="screen"
assert(b.command("rescan"))
assert(#b.snapshot().devices.list==5)
assert(b.command("ports.configure",{address="B",drone=0,input=1,sample=2}))
types.B=nil
b.onEvent("component_removed","B")
assert(not b.command("devices.forget",{addresses={"B"}}))
types.B="transposer"
b.onEvent("component_added","B")
local function tick(now)
    clock=now
    assert(b.tick(now))
    assert(b.snapshot().stats.tickErrors==0)
end
tick(1)
local f=require("frontend").new(nil,b,env)
f.init()
local st=f.state
local function render()
    assert(f.render(b.snapshot()))
    assert(st.pageErrors==0,st.lastError)
end
st.tab="devices"
for _,size in ipairs({{160,50},{120,40},{80,25},{60,20}}) do
    f.engine.w,f.engine.h=size[1],size[2]
    for _,mode in ipairs({"list","detail","config","plasma","calib","supply","ports"}) do
        st.devicesCompactMode,st.configName=mode,"AUTO_TIER"
        render()
    end
end
local importer=require("frontend/importer")
importer.open(f,{{name="example:ingot",damage=1,slot=1,oreNames={"ingotOsmium"}},dust,
    {slot=3,name="gregtech:gt.metaitem.01",damage=2085,label="铂粉"}})
local preview=st.modals[#st.modals]
assert(importer.idle(f,preview))
assert(preview.count==1 and preview.rows[1].status=="多候选" and preview.rows[2].status=="已有" and preview.rows[3].oreKey==Match.key(163))
f:_popModal()
local Input=require("input")
local function act(key,data)
    assert(Input.runAction(f,key,data),st.toast and st.toast.text)
    render()
end
types.Y=nil
b.onEvent("component_removed","Y")
render()
act("devices.forget","all")
act("confirm.ok")
assert(#b.snapshot().devices.list==4)
act("devices.filter")
assert(st.onlineOnly)
st.tab="targets"
f.engine.w,f.engine.h=80,25
local function top() return st.modals[#st.modals] end
local function number(n)
    assert(top().type=="numpad")
    top().text=tostring(n)
    act("numpad.ok")
end
local function selectOre(id)
    assert(top().type=="ore")
    assert(Input.paste(f,"#"..id))
    render()
    assert(#top().list==1 and top().list[1]==id)
    act("ore.select",id)
end
act("picker.itemOpen")
selectOre(96)
assert(top().item.label=="铁粉" and top().raw.damage==2032)
act("monitor.ore")
selectOre(112)
assert(not top().item)
act("monitor.save")
assert(top().type=="monitor")
act("monitor.manual")
assert(Input.paste(f,"gregtech:gt.metaitem.01:2032"))
act("text.key","ok")
assert(top().id==112 and top().item.damage==2032)
act("monitor.ore")
selectOre(97)
assert(top().id==97 and top().item.damage==2032)
box={dust}
act("monitor.sample")
assert(f.sampleStep())
render()
act("samples.select",1)
assert(top().id==97 and top().item.damage==2083)
box={}
act("monitor.direct")
assert(Match.direct(top().item,97))
act("monitor.exit")
act("picker.itemOpen",b.snapshot().targets[1])
act("monitor.ore")
act("ore.select",112)
act("monitor.save")
assert(#st.modals==0,st.toast and st.toast.text)
local t=b.snapshot().targets[1]
assert(not t.review and t.oreKey==oreKey and t.processConfirmed and not t.enabled)
assert(b.command("target.set",{key=t.key,enabled=true}))
b.shutdown()
b=Backend.new(env)
b.boot()
t=b.snapshot().targets[1]
assert(t.processConfirmed and not t.review and t.enabled)
assert(b.command("start"))
for i=5,640,5 do tick(i) end
assert(allowed and params.parallels==4 and params.distance==t.distance)
assert(alert("MINING_NO_GROWTH") and alert("MINING_NO_GROWTH").count==1)
product=501
for i=645,675,5 do tick(i) end
assert(not allowed and b.snapshot().targets[1].holding)
assert(b.command("stop"))
-- 同一开采物的多个监控目标可独立补货。手动修改逐行参数不会破坏其他行。
local t1={name="example:residue",damage=0,label="稀有金属渣",size=1}
local t2={name="example:widget",damage=15,label="自定义物品",size=1}
local t3=P.default(96)
t3.size=1
box={t1,t2,t3,dust,t3}
f=require("frontend").new(nil,b,env)
f.init()
st=f.state
st.tab="targets"
f.engine.w,f.engine.h=80,25
render()
act("picker.batch")
local function finish()
    for _=1,20 do
        if not f.sampleStep() then break end
        render()
    end
    assert(top().type=="importer" and top().done==#box)
end
finish()
local preview=top()
assert(preview.rows[1].id==112 and not preview.rows[1].selected)
assert(preview.rows[2].status=="未匹配")
assert(preview.rows[3].id==96 and preview.rows[3].selected)
assert(preview.rows[4].status=="已有" and preview.rows[5].status=="重复")
act("import.none")
act("import.all")
assert(preview.count==1)
act("import.none")
act("import.toggle",1)
act("import.ore",2)
selectOre(112)
assert(top()==preview and preview.count==2)
act("import.default","goal"); number(300)
act("import.default","rawLimit"); number(9999)
act("import.default","restart"); number(75)
act("import.goal",1); number(400)
act("import.edit",2)
assert(top().item.name==t2.name)
act("monitor.number","restart"); number(65)
act("monitor.number","rawLimit"); number(0)
act("monitor.params")
top().values={7,10}
act("params.save")
act("monitor.save")
assert(top()==preview and preview.rows[2].manual==7010)
act("import.default","goal"); number(350)
act("import.mode","energy")
finish()
assert(preview.rows[1].mode=="energy" and preview.rows[2].manual==7010)
act("import.mode","speed")
finish()
act("import.refresh")
finish()
f.engine.w,f.engine.h=60,20
render()
assert(preview.pages>1)
act("import.next")
act("import.prev")
assert(preview.page==1)
assert(preview.rows[1].goal==400 and preview.rows[2].goal==350 and preview.rows[2].restart==65)
assert(preview.rows[2].rawLimit==0 and preview.rows[2].id==112)
for _,size in ipairs({{160,50},{120,40},{80,25},{60,20}}) do
    f.engine.w,f.engine.h=size[1],size[2]; render()
    act("import.edit",1)
    act("monitor.ore")
    act("modal.close")
    act("monitor.exit")
    assert(top()==preview)
end
local function get(name)
    for _,target in ipairs(b.snapshot().targets) do if target.name==name then return target end end
end
act("import.submit")
box[2]=t1
act("confirm.ok")
assert(top()==preview and not get(t1.name))
box[2]=t2
act("import.submit")
act("confirm.ok")
assert(not top(),st.toast and st.toast.text)
local a,c=get(t1.name),get(t2.name)
assert(a and c and a.goal==400 and c.goal==350)
assert(a.customRestart==75 and c.customRestart==65 and a.rawLimit==9999 and c.rawLimit==0)
assert(a.oreKey==oreKey and c.oreKey==oreKey and not c.strategy and c.batch==7010)
b.shutdown()
b=Backend.new(env)
b.boot()
assert(get(t2.name).customRestart==65 and not get(t2.name).review)
assert(b.command("start"))
for i=680,705,5 do tick(i) end
assert(allowed and b.snapshot().sides.item.active.key==a.key)
local before=stops
me[t1.name]=405
for i=710,735,5 do tick(i) end
assert(allowed and stops==before and b.snapshot().sides.item.active.key==c.key)
me[t2.name]=351
for i=740,765,5 do tick(i) end
assert(not allowed and get(t2.name).holding)
me[t1.name]=310
for i=770,795,5 do tick(i) end
assert(not allowed)
me[t1.name]=299
for i=800,830,5 do tick(i) end
assert(allowed)
fluid=false
assert(not refresh().rows[5].me)
assert(files[legacy]=="1")
types.B=nil
b.onEvent("component_removed","B")
assert(not b.command("devices.forget",{addresses={"B"},unbind=true}))
assert(b.command("stop"))
b.shutdown()
b=Backend.new(env)
b.boot()
assert(b.snapshot().ports.address=="B")
local saveOpen=fs.open
fs.open=function() return nil, "full" end
assert(not b.command("devices.forget",{addresses={"B"},unbind=true}))
fs.open=saveOpen
assert(b.snapshot().ports.address=="B")
assert(b.command("devices.forget",{addresses={"B"},unbind=true}))
assert(not b.snapshot().ports.address and #b.snapshot().ports.list==0)
b.shutdown()
b=Backend.new(env)
b.boot()
assert(not b.snapshot().ports.address and #b.snapshot().ports.list==0)
print("OK: migration, devices, plasma, catalog, samples, custom binding, batch edits, rollback, handoff, restart, alerts, stop")
