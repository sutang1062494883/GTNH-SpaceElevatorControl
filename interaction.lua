-- interaction.lua
-- 点击与键盘事件处理
local computer = require("computer")
local unicode = require("unicode")
local cfgModule = require("config")
local CONFIG = cfgModule.CONFIG
local utils = require("utils")
local UI = require("ui_config")
local targets = require("targets")
local hardware = require("hardware")
local stock = require("stock")
local scheduler = require("scheduler")
local report = require("report")
local persistence = require("persistence")
local ui_draw = require("ui_draw")

local interaction = {}

local function hit(rect, x, y)
    return rect and x >= rect.x and x < rect.x + rect.w and y >= rect.y and y < rect.y + rect.h
end

local function saveConfig()
    local ok, err = persistence.saveConfig(targets.serialize())
    if not ok then UI.appendLog("[错误] 配置保存失败: " .. tostring(err)) end
end

local function redraw() ui_draw.invalidateAll() end

-- ===== 总览页 =====
local function handleOverview(x, y)
    for _, btn in pairs(UI.buttons) do
        if hit(btn, x, y) then
            if btn.action == "start" then
                CONFIG.SYSTEM_RUNNING = not CONFIG.SYSTEM_RUNNING
                if not CONFIG.SYSTEM_RUNNING then scheduler.stop() end
                UI.appendLog(CONFIG.SYSTEM_RUNNING and "[系统] 自动控制已启动" or "[系统] 自动控制已停止")
            elseif btn.action == "refresh" then
                hardware.scan()
                stock.invalidate()
                local logs = targets.reconcile(targets.scanME(hardware.getMaintainers()))
                for _, m in ipairs(logs) do UI.appendLog(m) end
                hardware.setPumpBatch(CONFIG.PUMP_BATCH)
                hardware.setMinerOC(CONFIG.minerOC())
                scheduler.updateRatios()
                report.sampleFluidHistory(true)
                saveConfig()
                UI.appendLog("[系统] 全量刷新完成")
            elseif btn.action == "estop" then
                scheduler.emergencyStop()
            end
            redraw()
            return true
        end
    end
    if UI.pageBtns then
        if hit(UI.pageBtns.prev, x, y) then UI.page = math.max(1, UI.page - 1) redraw() return true end
        if hit(UI.pageBtns.next, x, y) then UI.page = UI.page + 1 redraw() return true end
    end
    for key, row in pairs(UI.targetRows) do
        if hit(row, x, y) then
            UI.chartMode = "detail"
            UI.currentDetailKey = key
            UI.detailSwitchTime = computer.uptime()
            redraw()
            return true
        end
    end
    local chartArea = UI.areas.chart
    if hit(chartArea, x, y) and UI.chartMode == "detail" then
        UI.chartMode = "overview"
        UI.currentDetailKey = nil
        redraw()
        return true
    end
    return false
end

-- ===== 设置页 =====
local function handleSettings(x, y)
    local s = UI.settings
    if not s then return false end

    -- 流体选择器打开时优先响应
    if UI.addingFluid then
        if hit(s.pickerClose, x, y) then UI.addingFluid = false redraw() return true end
        if hit(s.pickerPrev, x, y) then UI.fluidPickerPage = math.max(1, UI.fluidPickerPage - 1) redraw() return true end
        if hit(s.pickerNext, x, y) then UI.fluidPickerPage = UI.fluidPickerPage + 1 redraw() return true end
        for defKey, row in pairs(s.pickerRows or {}) do
            if hit(row, x, y) then
                local t, err = targets.addFluid(defKey, 10000)
                if t then
                    UI.selectedKey = t.key
                    UI.addingFluid = false
                    UI.appendLog("[目标] 已添加流体：" .. t.label .. "（默认目标量10K，请调整）")
                    saveConfig()
                else
                    UI.appendLog("[提示] " .. tostring(err))
                end
                redraw()
                return true
            end
        end
        return true  -- 选择器打开时屏蔽其他点击
    end

    if hit(s.listPrev, x, y) then UI.settingsPage = math.max(1, UI.settingsPage - 1) redraw() return true end
    if hit(s.listNext, x, y) then UI.settingsPage = UI.settingsPage + 1 redraw() return true end
    for key, row in pairs(s.listRows or {}) do
        if hit(row, x, y) then
            UI.selectedKey = key
            UI.editing = false
            redraw()
            return true
        end
    end
    if hit(s.addFluid, x, y) then
        UI.addingFluid = true
        UI.fluidPickerPage = 1
        redraw()
        return true
    end
    if hit(s.addItem, x, y) then
        UI.editing = true
        UI.editField = "itemname"
        UI.editText = ""
        UI.editErr = ""
        redraw()
        return true
    end

    local t = UI.selectedKey and targets.get(UI.selectedKey)
    if not t then return false end

    if hit(s.srcGUI, x, y) then
        targets.setSource(t.key, "GUI")
        UI.appendLog("[目标] " .. t.label .. " 来源切换为 GUI")
        saveConfig() redraw() return true
    end
    if hit(s.srcME, x, y) then
        targets.setSource(t.key, "ME")
        UI.appendLog("[目标] " .. t.label .. " 来源切换为 ME")
        saveConfig() redraw() return true
    end
    if hit(s.enable, x, y) then
        targets.setEnabled(t.key, not t.enabled)
        saveConfig() redraw() return true
    end
    for _, btn in ipairs(s.goalPresets or {}) do
        if hit(btn, x, y) then
            targets.setGoal(t.key, btn.value)
            saveConfig() redraw() return true
        end
    end
    for _, btn in ipairs(s.goalAdd or {}) do
        if hit(btn, x, y) then
            targets.setGoal(t.key, (t.goal or 0) + btn.value)
            saveConfig() redraw() return true
        end
    end
    for _, btn in ipairs(s.goalSub or {}) do
        if hit(btn, x, y) then
            targets.setGoal(t.key, math.max(0, (t.goal or 0) - btn.value))
            saveConfig() redraw() return true
        end
    end
    if hit(s.goalEdit, x, y) then
        UI.editing = true
        UI.editField = "goal"
        UI.editText = tostring(t.goal or 0)
        UI.editErr = ""
        redraw()
        return true
    end
    if hit(s.droneMinus, x, y) then
        targets.setItemParams(t.key, (t.droneLevel or 1) - 1, nil)
        saveConfig() redraw() return true
    end
    if hit(s.dronePlus, x, y) then
        targets.setItemParams(t.key, (t.droneLevel or 1) + 1, nil)
        saveConfig() redraw() return true
    end
    if hit(s.progMinus, x, y) then
        targets.setItemParams(t.key, nil, (t.program or 0) - 1)
        saveConfig() redraw() return true
    end
    if hit(s.progPlus, x, y) then
        targets.setItemParams(t.key, nil, (t.program or 0) + 1)
        saveConfig() redraw() return true
    end
    if hit(s.delete, x, y) then
        local ok, err = targets.remove(t.key)
        if ok then
            UI.appendLog("[目标] 已删除：" .. t.label)
            UI.selectedKey = nil
            saveConfig()
        else
            UI.appendLog("[提示] " .. tostring(err))
        end
        redraw()
        return true
    end
    return false
end

-- ===== 报表页 =====
local function handleReport(x, y)
    local rp = UI.reportPanel
    if hit(rp.buttons.timeHour, x, y) then rp.timeDimension = "hour" redraw() return true end
    if hit(rp.buttons.timeDay, x, y) then rp.timeDimension = "day" redraw() return true end
    local list = targets.list()
    if #list > 0 and (hit(rp.buttons.prevTarget, x, y) or hit(rp.buttons.nextTarget, x, y)) then
        local idx = 1
        for i, t in ipairs(list) do
            if t.key == rp.viewKey then idx = i break end
        end
        local delta = hit(rp.buttons.prevTarget, x, y) and -1 or 1
        idx = (idx - 1 + delta) % #list + 1
        rp.viewKey = list[idx].key
        redraw()
        return true
    end
    return false
end

function interaction.handleClick(x, y)
    for id, btn in pairs(UI.tabButtons) do
        if hit(btn, x, y) then
            if UI.currentTab ~= id then
                UI.currentTab = id
                UI.editing = false
                redraw()
            end
            return
        end
    end
    if UI.currentTab == "overview" then handleOverview(x, y)
    elseif UI.currentTab == "settings" then handleSettings(x, y)
    elseif UI.currentTab == "report" then handleReport(x, y)
    end
end

-- ===== 键盘输入 =====
function interaction.onKey(ch, code)
    if not UI.editing then return end
    if code == 28 then  -- Enter
        if UI.editField == "goal" then
            if utils.validAmount(UI.editText) then
                local t = UI.selectedKey and targets.get(UI.selectedKey)
                if t then
                    targets.setGoal(t.key, utils.parseAmount(UI.editText))
                    saveConfig()
                end
                UI.editing = false
                UI.editErr = ""
            else
                UI.editErr = "无效数量，示例：250k 2.5m 1g 0"
            end
        elseif UI.editField == "itemname" then
            local name, dmg = UI.editText:match("^(.+):(%d+)$")
            if not name then name, dmg = UI.editText, 0 end
            local t, err = targets.addItem(name, tonumber(dmg) or 0, 1, 0, 0)
            if t then
                UI.selectedKey = t.key
                UI.editing = false
                UI.appendLog("[目标] 已添加物品：" .. name .. "，请设置目标量与无人机/程序参数")
                saveConfig()
            else
                UI.editErr = tostring(err)
            end
        end
    elseif code == 1 then  -- Esc
        UI.editing = false
        UI.editErr = ""
    elseif code == 14 then  -- Backspace
        UI.editText = unicode.sub(UI.editText, 1, -2)
        UI.editErr = ""
    elseif ch and ch >= 32 and ch < 127 then
        UI.editText = UI.editText .. string.char(ch)
        UI.editErr = ""
    end
    redraw()
end

return interaction
