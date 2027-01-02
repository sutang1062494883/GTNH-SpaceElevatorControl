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
local plasma=require("backend/plasma")
assert(plasma.identify("helium")==nil and plasma.identify("plasma.helium")==1)
assert(plasma.identify("gregtech:plasma.bismuth")==2 and plasma.identify("氡等离子体")==3)
assert(plasma.identify("plasma.technetium")==4 and plasma.identify("钚-241等离子体")==5)
local ingot={name="example:ingot",damage=1,oreNames={"ingotOsmium"}}
assert(not Binding.check(ingot,oreKey,true))
ingot.processConfirmed=true
assert(Binding.check(ingot,oreKey,true))
assert(not Binding.check(ingot,Match.key(96),true))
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
local legacy = "/elevator_config_v26.dat"
files[legacy] = ser.serialize({version=2,kind="config",data={tunables={MINER_TIER=1},
    targets={{kind="item",name=dust.name,damage=2083,label=dust.label,oreKey=oreKey,
        distance=10,droneLevel=7,batch=7010,goal=500,enabled=true,explicit=true}}}})
local clock, allowed, product, raw = 0,false,0,0
local info, fluid, tank, amount = {},true,"plasma.radon",5000
local params={distance=5,parallels=1,cycle=false}
local types={A="gt_machine",B="transposer",C="me_interface",X="screen",Y="screen"}
local proxies={
    A={getName=function() return "ProjectModuleMinerT2" end,
       getParameters=function() return params end,
       setParameter=function(k,v) assert(not allowed); params[k]=v; return true end,
       isMachineActive=function() return allowed end, isWorkAllowed=function() return allowed end,
       setWorkAllowed=function(b) allowed=b; return true end,
       getSensorInformation=function() return info end},
    B={getInventorySize=function() return 1 end,
       getStackInSlot=function(side)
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
           return {{name=q.name,damage=q.damage,size=q.name==dust.name and product or raw}}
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
assert(files[legacy]=="1" and files[cfg.CONST.CONFIG_FILE] and snap.version=="2.8")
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
assert(preview.count==1 and preview.rows[1].status=="需核对" and preview.rows[2].status=="已有" and preview.rows[3].oreKey==Match.key(163))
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
act("picker.itemOpen",b.snapshot().targets[1])
act("monitor.back")
act("ore.select",112)
act("ore.apply")
act("monitor.save")
assert(st.modals[#st.modals].type=="confirm")
act("confirm.ok")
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
print("OK: migration, devices, tier, plasma, bindings, UI, scheduling, alerts, stop")
