local W = require("widgets")
local Theme = require("theme")
local Mining = require("mining")
local Match = require("ore_match")
local Ore = require("ore_picker")
local Text = require("textpad")
local C, rect = Theme.C, W.rect
local M = {}

local function inspect(app, m, item)
    local raw = app.backend.previewItem(m.raw)
    m.rawCount, m.rawError = raw.count, raw.error
    m.item = item and app.backend.previewItem(item) or raw
end

function M.open(app, picker)
    local ore = Mining.items[picker.id]
    if not ore then return false end
    local m = {type = "monitor", picker = picker, goal = tonumber(picker.goal), rawLimit = picker.rawLimit,
        raw = {name = ore[2], damage = ore[3], label = ore[1]}, target = picker.target}
    inspect(app, m, picker.monitor)
    app:_pushModal(m)
    return true
end

local function changeItem(app, m, item)
    local p = m.picker
    p.goal, p.rawLimit = tostring(m.goal), m.rawLimit
    Ore.bind(app, p, item)
    if not p.id then
        app:_popModal()
        app:_toast(#p.list == 0 and "没有可用矿石" or "请点选要开采的矿石", "warn")
        return
    end
    local ore = Mining.items[p.id]
    m.raw = {name = ore[2], damage = ore[3], label = ore[1]}
    inspect(app, m, item)
end

local function manual(app, m)
    Text.open(app, "监控物品 ID  /  可追加 :Damage", "", 160, function(s)
        local name, meta = s:match("^(.+:.+):(%d+)$")
        name = name or s
        if not name:match("^[%w_%.%-]+:[%w_%.%-/]+$") or (meta and tonumber(meta) > 2147483647) then
            app:_toast("格式：模组名:物品名[:Damage]", "warn"); return false
        end
        app:_popModal()
        changeItem(app, m, {name=name, label=name, damage=tonumber(meta) or 0})
        return false
    end)
end

local function exit(app, m)
    app:_popModal()
    local modals = app.state.modals
    if modals[#modals] == m.picker then app:_popModal() end
end

function M.action(app, action, pushNumpad)
    local m = app.state.modals[#app.state.modals]
    if not m or m.type ~= "monitor" then return false end
    if action == "monitor.exit" then exit(app, m)
    elseif action == "monitor.back" then
        m.picker.details = false
        app:_popModal()
    elseif action == "monitor.sample" then
        require("frontend/samples").open(app, function(item) changeItem(app, m, item) end)
    elseif action == "monitor.manual" then manual(app, m)
    elseif action == "monitor.label" then
        Text.open(app, "监控名称", m.item.label, 150, function(s)
            m.item.label = s:find("%S") and s or m.item.name
            if m.picker.monitor then m.picker.monitor.label = m.item.label end
        end)
    elseif action == "monitor.check" then
        inspect(app, m, m.item)
    elseif action == "monitor.goal" or action == "monitor.limit" then
        local limit = action == "monitor.limit"
        local key = limit and "rawLimit" or "goal"
        pushNumpad(app, limit and "开采物上限  /  0 关闭" or "监控物品目标量", m[key], function(n)
            if n < (limit and 0 or 1) or n > 1e15 or n ~= math.floor(n) then
                app:_toast("数量须为有效整数", "warn")
            else
                m[key] = math.floor(n)
                m.picker.goal, m.picker.rawLimit = tostring(m.goal), m.rawLimit
            end
        end)
    end
    return true
end

function M.save(app, m, confirmed)
    local item, picker = m.item, m.picker
    local old = picker.plan
    Ore.refresh(picker, app.state.lastSnapshot)
    if not picker.plan then app:_toast(picker.reason, "warn"); return false end
    if not old or old.batch ~= picker.plan.batch then app:_toast("可用方案已变化，请重新确认", "warn"); return false end
    local processed = not Match.direct(item, picker.id)
    if processed and not confirmed then
        app:_pushModal({type="confirm", title="确认加工路线", accept="确认绑定",
            lines={"开采 " .. m.raw.label, "监控 " .. item.label,
                Match.route(item,picker.id) .. "，成品收率未知",
                "请确认已接通加工线。产速只统计电梯直接产物。"},
            onOk=function()
                local saved = M.save(app, m, true)
                if saved then
                    local st = app.state
                    st.targetFilter, st.selectedTarget, st.pages.targets = "item", saved, 1
                    st.tab, st.targetDetail, st.lastTargetKey = "targets", false, nil
                end
            end})
        return false
    end
    local key = m.target and m.target.key
    local args = {key = key, itemName = item.name, damage = item.damage, label = item.label,
        sampleLabel = item.sampleLabel, oreNames = item.oreNames, explicit = picker.explicit, processConfirmed = processed,
        oreKey = Match.key(picker.id), strategy = picker.mode,
        batch = picker.plan.batch, rawLimit = m.rawLimit, goal = m.goal}
    if not app:_cmd("target.mine", args, true) then return false end
    local newKey = "I:" .. item.name .. ":" .. math.floor(item.damage)
    if key and app.state.chartKey == key then app.state.chartKey = newKey end
    exit(app, m)
    app:_toast("已保存：" .. m.raw.label .. " → " .. item.label .. (m.target and not m.target.enabled and "  请确认后启用" or ""), "ok")
    return newKey
end

function M.render(dc, ctx, m)
    local p, item = m.picker, m.item
    local r = W.modalBox(dc, ctx, 104, 39, "采矿目标  /  确认绑定", {exitAction = "monitor.exit"})
    local large, compact = r.h >= 35, r.h < 21
    local x, y, w = r.x + 2, r.y + 1, r.w - 4
    local bh = large and 3 or compact and 1 or 2
    local function row(text, color)
        W.text(dc, x, y, w, text, color or C.TEXT, C.BG)
        y = y + 1
    end
    local function group(list)
        local dx = math.floor((w+1)/#list)
        for i, b in ipairs(list) do
            local xx = (i-1)*dx
            ctx.button(rect(x+xx, y, i == #list and w-xx or dx-1, bh), b[1], b[2], b[4], b[3])
        end
        y = y + bh + (large and 1 or 0)
    end
    if large then y = y + 1 end
    row("监控  " .. item.label, C.BRIGHT)
    if not compact then row(item.name .. ":" .. math.floor(item.damage), C.DIM) end
    row(item.error and "ME 不可读：" .. item.error or ("ME 库存  " .. Theme.comma(item.count) .. "    /    " .. item.source), item.error and C.RED or C.GREEN)
    if large then y = y + 1 end
    group({{"读取样品", "monitor.sample"}, {"手动输入", "monitor.manual"}})
    group({{"修改名称", "monitor.label"}, {"刷新 ME 库存", "monitor.check"}})
    local direct = Match.direct(item,p.id)
    row("开采  " .. m.raw.label .. "  /  " .. Match.route(item,p.id) .. (direct and "" or "，收率未知"), direct and C.PURPLE or C.YELLOW)
    if not compact then
        row((p.matchReason or "从目录选择") .. "    /    开采库存 " .. (m.rawError and "读取失败" or Theme.comma(m.rawCount)), C.DIM)
    end
    if large then y = y + 1 end
    group({{"目标量 " .. Theme.shortNum(m.goal), "monitor.goal", {fg = C.CYAN}},
        {"开采物上限 " .. (m.rawLimit > 0 and Theme.shortNum(m.rawLimit) or "关闭"), "monitor.limit", {fg = C.YELLOW}}})
    local buttons = {}
    for i, mode in ipairs({"speed", "energy", "supply"}) do
        buttons[i] = {Mining.modes[mode], "monitor.strategy", {selected = p.mode == mode}, mode}
    end
    group(buttons)
    local plan = p.plan
    if plan then
        row("无人机 T" .. plan.drone .. "    推荐 " .. plan.from .. "~" .. plan.to .. "    写入 " .. plan.distance, C.CYAN)
        if not compact then
            row("可采距离  " .. Mining.range(p.id, plan.drone, p.settings) .. "    /    单机开采 " .. string.format("%.4f", plan.rate) .. " 个/秒", C.GREEN)
        end
        if large then row(p.stock and "按可用无人机计算" or "库存未读到，按全等级估算", C.DIM) end
    else row(p.reason or "无可用方案", C.YELLOW) end
    local bottom = r.y + r.h - bh - 1
    if y < bottom then
        if m.target and m.target.review then row("保存后请点击启用目标，确认后再参与调度。", C.YELLOW)
        else row("样品可取回。开采物达上限暂停，填 0 关闭上限。", C.DIM) end
    end
    y = bottom
    group({{"退出", "monitor.exit"}, {"< 返回选矿", "monitor.back"},
        {m.target and "保存修改" or "确认添加", "monitor.save", {primary = true, disabled = not plan}}})
end

return M
