-- ui_draw.lua
-- UI 绘制 + 脏区域重绘：总览 / 目标设置 / 详细报表 三页
local unicode = require("unicode")
local computer = require("computer")
local cfgModule = require("config")
local CONFIG = cfgModule.CONFIG
local utils = require("utils")
local UI = require("ui_config")
local targets = require("targets")
local hardware = require("hardware")
local scheduler = require("scheduler")

local ui_draw = {}

local _ui_chart = nil
local function getChart()
    if not _ui_chart then _ui_chart = require("ui_chart") end
    return _ui_chart
end

local ROWS_PER_PAGE = 10      -- 总览目标行每页
local SETTINGS_ROWS = 17      -- 设置页列表每页
local PICKER_ROWS = 16        -- 流体选择器每页

-- ========= 基础绘制 =========
function ui_draw.drawBorder(x, y, w, h, color, bgColor)
    color = color or UI.COLORS.BORDER
    bgColor = bgColor or UI.COLORS.BG
    UI.gpu.setForeground(color)
    UI.gpu.setBackground(bgColor)
    UI.gpu.set(x, y, "┌" .. string.rep("─", w - 2) .. "┐")
    for i = y + 1, y + h - 2 do
        UI.gpu.set(x, i, "│")
        UI.gpu.set(x + w - 1, i, "│")
    end
    UI.gpu.set(x, y + h - 1, "└" .. string.rep("─", w - 2) .. "┘")
end

function ui_draw.drawText(x, y, text, color, bgColor)
    UI.gpu.setForeground(color or UI.COLORS.TEXT)
    UI.gpu.setBackground(bgColor or UI.COLORS.BG)
    UI.gpu.set(x, y, text)
end

function ui_draw.drawButton(x, y, w, text, color, bgColor)
    bgColor = bgColor or UI.COLORS.BTN_BG
    UI.gpu.setBackground(bgColor)
    UI.gpu.setForeground(color or UI.COLORS.TEXT)
    local textW = unicode.wlen(text)
    local padding = math.max(0, math.floor((w - textW) / 2))
    UI.gpu.set(x, y, string.rep(" ", padding) .. text .. string.rep(" ", math.max(0, w - padding - textW)))
    UI.gpu.setBackground(UI.COLORS.BG)
end

local function fit(text, w)
    text = tostring(text or "")
    if w <= 0 then return "" end
    if unicode.wlen(text) <= w then return text end
    if w == 1 then return unicode.sub(text, 1, 1) end
    return unicode.sub(text, 1, w - 1) .. "~"
end

local function clearArea(area)
    UI.gpu.setBackground(UI.COLORS.BG)
    UI.gpu.fill(area.x, area.y, area.w, area.h, " ")
end

-- ========= 布局 =========
function ui_draw.calculateLayout()
    UI.W, UI.H = UI.gpu.getResolution()
    UI.areas.title = { x = 1, y = 1, w = UI.W, h = 2 }
    UI.areas.tabBar = { x = 2, y = 3, w = UI.W - 2, h = 1 }
    local contentY = 4
    local totalH = UI.H - contentY + 1
    local upperH = math.floor(totalH * 0.55)
    local lowerH = totalH - upperH - 1
    local ctrlW = math.max(30, math.floor(UI.W * 0.28))

    UI.areas.control = { x = 2, y = contentY, w = ctrlW, h = upperH }
    UI.areas.status = { x = ctrlW + 3, y = contentY, w = UI.W - ctrlW - 4, h = upperH }
    local lowerY = contentY + upperH + 1
    UI.areas.chart = { x = 2, y = lowerY, w = ctrlW, h = lowerH }
    local slotsW = math.floor((UI.W - 2 * ctrlW - 4) * 0.55)
    UI.areas.slots = { x = ctrlW + 3, y = lowerY, w = slotsW, h = lowerH }
    UI.areas.log = { x = ctrlW + 4 + slotsW, y = lowerY, w = UI.W - ctrlW - slotsW - 5, h = lowerH }

    UI.areas.settingsList = { x = 2, y = contentY, w = math.max(36, math.floor(UI.W * 0.32)), h = totalH }
    local listW = UI.areas.settingsList.w
    UI.areas.editor = { x = listW + 3, y = contentY, w = UI.W - listW - 4, h = totalH }
    UI.areas.report = { x = 2, y = contentY, w = UI.W - 4, h = totalH }

    UI.maxLogLines = lowerH - 3
    UI.render.forceAll = true
end

-- ========= 标题与标签 =========
function ui_draw.drawTitle()
    local area = UI.areas.title
    clearArea(area)
    ui_draw.drawBorder(area.x, area.y, area.w, area.h)
    local title = "太空电梯总控系统 v1.0"
    ui_draw.drawText(math.floor((area.w - unicode.wlen(title)) / 2), area.y + 1, title, UI.COLORS.TEXT_CYAN)
end

function ui_draw.drawTabBar()
    local area = UI.areas.tabBar
    clearArea(area)
    local tabW = 14
    local x = area.x
    UI.tabButtons = {}
    for _, tab in ipairs(UI.tabs) do
        local isActive = UI.currentTab == tab.id
        ui_draw.drawButton(x, area.y, tabW, tab.name,
            isActive and UI.COLORS.TEXT_CYAN or UI.COLORS.TEXT,
            isActive and UI.COLORS.BTN_BG_HOVER or UI.COLORS.BTN_BG)
        UI.tabButtons[tab.id] = { x = x, y = area.y, w = tabW, h = 1 }
        x = x + tabW + 1
    end
end

-- ========= 总览：控制面板 =========
function ui_draw.drawControlPanel()
    local area = UI.areas.control
    clearArea(area)
    ui_draw.drawBorder(area.x, area.y, area.w, area.h)
    ui_draw.drawText(area.x + 2, area.y + 1, "控制面板", UI.COLORS.TEXT_CYAN)
    local y = area.y + 3
    local scan = hardware.getScanResult()
    local active = scheduler.getActive()

    local function line(label, value, color)
        ui_draw.drawText(area.x + 2, y, label, UI.COLORS.TEXT)
        ui_draw.drawText(area.x + 12, y, fit(value, area.w - 14), color or UI.COLORS.TEXT_CYAN)
        y = y + 1
    end
    line("系统状态：", CONFIG.SYSTEM_RUNNING and "运行中" or "已停止",
        CONFIG.SYSTEM_RUNNING and UI.COLORS.TEXT_GREEN or UI.COLORS.TEXT_YELLOW)
    line("泵模块：", scan.pumps .. " 台")
    line("矿机模块：", scan.miners .. " 台")
    line("转运器：", scan.transposers .. " 台")
    line("维护器：", scan.maintainers .. " 台")
    local fluidT = active.fluid and targets.get(active.fluid.key)
    line("泵当前：", fluidT and fluidT.label or "无", UI.COLORS.TEXT_GREEN)
    local itemT = active.item and targets.get(active.item.key)
    line("矿机当前：", itemT and itemT.label or "无", UI.COLORS.TEXT_GREEN)
    if active.fluidSwitching or active.itemSwitching then
        line("切换中：", (active.fluidSwitching and "泵 " or "") .. (active.itemSwitching and "矿机" or ""), UI.COLORS.TEXT_YELLOW)
    end
    line("检查间隔：", CONFIG.CHECK_INTERVAL .. " 秒")

    y = y + 1
    local btnW = area.w - 8
    UI.buttons.start = { x = area.x + 3, y = y, w = btnW, h = 1, action = "start" }
    ui_draw.drawButton(area.x + 3, y, btnW, CONFIG.SYSTEM_RUNNING and "停止系统" or "启动系统",
        UI.COLORS.TEXT, CONFIG.SYSTEM_RUNNING and UI.COLORS.BTN_BG_HOVER or UI.COLORS.BTN_BG)
    y = y + 2
    UI.buttons.refresh = { x = area.x + 3, y = y, w = btnW, h = 1, action = "refresh" }
    ui_draw.drawButton(area.x + 3, y, btnW, "刷新扫描")
    y = y + 2
    UI.buttons.estop = { x = area.x + 3, y = y, w = btnW, h = 1, action = "estop" }
    ui_draw.drawButton(area.x + 3, y, btnW, "紧急停机", UI.COLORS.TEXT, UI.COLORS.BTN_DANGER)
end

-- ========= 总览：目标状态行 =========
local function targetStatus(t)
    local active = scheduler.getActive()
    if not t.enabled then return "停用", UI.COLORS.TEXT_DIM end
    if t.suspended then return "挂起", UI.COLORS.TEXT_RED end
    if t.ratio == nil then return "无目标", UI.COLORS.TEXT_YELLOW end
    local isActive = (t.kind == "fluid" and active.fluid and active.fluid.key == t.key)
        or (t.kind == "item" and active.item and active.item.key == t.key)
    if isActive then return "生产中", UI.COLORS.TEXT_GREEN end
    if t.ratio >= 1 then return "充足", UI.COLORS.TEXT_CYAN end
    return "缺货", UI.COLORS.TEXT_YELLOW
end

function ui_draw.drawStatusPanel()
    local area = UI.areas.status
    clearArea(area)
    ui_draw.drawBorder(area.x, area.y, area.w, area.h)
    local list = targets.list()
    local pages = math.max(1, math.ceil(#list / ROWS_PER_PAGE))
    UI.page = math.min(UI.page, pages)
    ui_draw.drawText(area.x + 2, area.y + 1,
        string.format("监控目标（%d/%d页，共%d个）", UI.page, pages, #list), UI.COLORS.TEXT_CYAN)
    UI.pageBtns = {}
    if pages > 1 then
        UI.pageBtns.prev = { x = area.x + area.w - 12, y = area.y + 1, w = 5, h = 1, action = "page_prev" }
        UI.pageBtns.next = { x = area.x + area.w - 6, y = area.y + 1, w = 5, h = 1, action = "page_next" }
        ui_draw.drawButton(UI.pageBtns.prev.x, UI.pageBtns.prev.y, 5, "◀")
        ui_draw.drawButton(UI.pageBtns.next.x, UI.pageBtns.next.y, 5, "▶")
    end

    UI.targetRows = {}
    local y = area.y + 3
    local startIdx = (UI.page - 1) * ROWS_PER_PAGE + 1
    for i = startIdx, math.min(#list, startIdx + ROWS_PER_PAGE - 1) do
        local t = list[i]
        local goal = targets.displayGoal(t)
        local statusText, statusColor = targetStatus(t)
        local srcTag = t.source == "ME" and "[ME]" or "[GUI]"
        local leftText = string.format("%s %s %s %s/%s",
            t.kind == "fluid" and "液" or "物", fit(t.label, 10), srcTag,
            utils.formatShortNumber(t.cur or 0), utils.formatShortNumber(goal))
        ui_draw.drawText(area.x + 2, y, fit(leftText, area.w - 12), UI.COLORS.TEXT)
        local stW = unicode.wlen(statusText)
        ui_draw.drawText(area.x + area.w - 3 - stW, y, statusText, statusColor)
        -- 进度条
        local barX, barW = area.x + 2, area.w - 4
        local percent = goal > 0 and math.min(1, (t.cur or 0) / goal) or 0
        local barColor = t.suspended and UI.COLORS.BAR_BG_NONE
            or (t.ratio ~= nil and t.ratio >= 1) and UI.COLORS.BAR_BG_RUNNING
            or UI.COLORS.BAR_BG_IDLE
        UI.gpu.setBackground(barColor)
        UI.gpu.fill(barX, y + 1, barW, 1, " ")
        local fillW = math.floor(barW * percent)
        if fillW > 0 then
            UI.gpu.setBackground(UI.COLORS.BAR_FILL)
            UI.gpu.fill(barX, y + 1, fillW, 1, " ")
        end
        UI.gpu.setBackground(UI.COLORS.BG)
        UI.targetRows[t.key] = { x = area.x + 2, y = y, w = area.w - 4, h = 2 }
        y = y + 2
    end
end

-- ========= 总览：槽位/参数面板 =========
function ui_draw.drawSlotsPanel()
    local area = UI.areas.slots
    clearArea(area)
    ui_draw.drawBorder(area.x, area.y, area.w, area.h)
    ui_draw.drawText(area.x + 2, area.y + 1, "生产参数", UI.COLORS.TEXT_CYAN)
    local active = scheduler.getActive()
    local y = area.y + 3
    local function line(text, color)
        ui_draw.drawText(area.x + 2, y, fit(text, area.w - 4), color or UI.COLORS.TEXT)
        y = y + 1
    end
    if active.fluid then
        local t = targets.get(active.fluid.key)
        local a, b = utils.decodePara(active.fluid.para)
        line("泵：" .. (t and t.label or "?"), UI.COLORS.TEXT_GREEN)
        line("  星球类型 " .. a .. "  气体类型 " .. b)
    else
        line("泵：未生产", UI.COLORS.TEXT_DIM)
    end
    y = y + 1
    if active.item then
        local t = targets.get(active.item.key)
        line("矿机：" .. (t and t.label or "?"), UI.COLORS.TEXT_GREEN)
        line("  T" .. active.item.droneLevel .. " 无人机  程序号 " .. active.item.program)
    else
        line("矿机：未生产", UI.COLORS.TEXT_DIM)
    end
    y = y + 1
    line("批处理：" .. (CONFIG.PUMP_BATCH or "关") .. "  超频：" ..
        (CONFIG.minerOC() and string.format("%.2f", CONFIG.minerOC()) or "关"))
    line("防抖阈值：" .. CONFIG.SWITCH_MARGIN .. "  停机上限：" .. CONFIG.STOP_TIMEOUT .. "秒")
end

-- ========= 总览：日志 =========
local function wrapText(text, maxWidth)
    local lines, cur = {}, ""
    for i = 1, unicode.len(text) do
        local ch = unicode.sub(text, i, i)
        if unicode.wlen(cur .. ch) > maxWidth then
            table.insert(lines, cur)
            cur = ch
        else
            cur = cur .. ch
        end
    end
    if #cur > 0 then table.insert(lines, cur) end
    return lines
end

function ui_draw.drawLogPanel()
    local area = UI.areas.log
    clearArea(area)
    ui_draw.drawBorder(area.x, area.y, area.w, area.h)
    ui_draw.drawText(area.x + 2, area.y + 1, "系统日志", UI.COLORS.TEXT_CYAN)
    local y = area.y + 3
    local maxLines = area.h - 3
    local rendered = {}
    for _, line in ipairs(UI.logLines) do
        for _, l in ipairs(wrapText(line, area.w - 4)) do table.insert(rendered, l) end
    end
    for i = math.max(1, #rendered - maxLines + 1), #rendered do
        if y > area.y + area.h - 2 then break end
        ui_draw.drawText(area.x + 2, y, rendered[i], UI.COLORS.TEXT)
        y = y + 1
    end
end

-- ========= 设置页：目标列表 =========
function ui_draw.drawSettingsList()
    local area = UI.areas.settingsList
    clearArea(area)
    ui_draw.drawBorder(area.x, area.y, area.w, area.h)
    local list = targets.list()
    local pages = math.max(1, math.ceil(#list / SETTINGS_ROWS))
    UI.settingsPage = math.min(UI.settingsPage, pages)
    ui_draw.drawText(area.x + 2, area.y + 1, string.format("目标列表（%d/%d）", UI.settingsPage, pages), UI.COLORS.TEXT_CYAN)
    UI.settings = UI.settings or {}
    UI.settings.listRows = {}
    UI.settings.listPrev = { x = area.x + area.w - 12, y = area.y + 1, w = 5, h = 1, action = "slist_prev" }
    UI.settings.listNext = { x = area.x + area.w - 6, y = area.y + 1, w = 5, h = 1, action = "slist_next" }
    if pages > 1 then
        ui_draw.drawButton(UI.settings.listPrev.x, UI.settings.listPrev.y, 5, "◀")
        ui_draw.drawButton(UI.settings.listNext.x, UI.settings.listNext.y, 5, "▶")
    end
    local y = area.y + 3
    local startIdx = (UI.settingsPage - 1) * SETTINGS_ROWS + 1
    for i = startIdx, math.min(#list, startIdx + SETTINGS_ROWS - 1) do
        local t = list[i]
        local sel = t.key == UI.selectedKey
        local bg = sel and UI.COLORS.BTN_BG_HOVER or UI.COLORS.BG
        local mark = t.enabled and "●" or "○"
        local text = string.format("%s %s %s", mark, t.source == "ME" and "[ME]" or "[GUI]", fit(t.label, area.w - 12))
        ui_draw.drawText(area.x + 2, y, fit(text, area.w - 4),
            sel and UI.COLORS.TEXT_CYAN or UI.COLORS.TEXT, bg)
        UI.settings.listRows[t.key] = { x = area.x + 1, y = y, w = area.w - 2, h = 1 }
        y = y + 2
    end
    -- 底部添加按钮
    local by = area.y + area.h - 2
    UI.settings.addFluid = { x = area.x + 2, y = by, w = 14, h = 1, action = "add_fluid" }
    UI.settings.addItem = { x = area.x + 18, y = by, w = 14, h = 1, action = "add_item" }
    ui_draw.drawButton(area.x + 2, by, 14, "添加流体", UI.COLORS.TEXT_GREEN)
    ui_draw.drawButton(area.x + 18, by, 14, "添加物品", UI.COLORS.TEXT_GREEN)
end

-- ========= 设置页：编辑器 =========
local GOAL_PRESETS = { {1e4, "=10K"}, {1e5, "=100K"}, {1e6, "=1M"}, {1e7, "=10M"}, {1e8, "=100M"}, {1e9, "=1G"} }
local GOAL_STEPS = { {1e3, "1K"}, {1e4, "10K"}, {1e5, "100K"}, {1e6, "1M"} }

function ui_draw.drawSettingsEditor()
    local area = UI.areas.editor
    clearArea(area)
    ui_draw.drawBorder(area.x, area.y, area.w, area.h)
    UI.settings = UI.settings or {}
    -- 重置编辑器按钮注册表，避免上一个目标的残留点击区
    UI.settings.srcGUI, UI.settings.srcME, UI.settings.enable = nil, nil, nil
    UI.settings.goalPresets, UI.settings.goalAdd, UI.settings.goalSub = {}, {}, {}
    UI.settings.goalEdit = nil
    UI.settings.droneMinus, UI.settings.dronePlus = nil, nil
    UI.settings.progMinus, UI.settings.progPlus = nil, nil
    UI.settings.delete = nil
    local t = UI.selectedKey and targets.get(UI.selectedKey)
    if not t then
        ui_draw.drawText(area.x + 2, area.y + 1, "目标编辑", UI.COLORS.TEXT_CYAN)
        ui_draw.drawText(area.x + 2, area.y + 3, "← 点击左侧列表选择目标，或添加新目标", UI.COLORS.TEXT_DIM)
        return
    end
    local y = area.y + 1
    ui_draw.drawText(area.x + 2, y, fit("目标编辑：" .. t.label, area.w - 4), UI.COLORS.TEXT_CYAN)
    y = y + 2
    ui_draw.drawText(area.x + 2, y, fit("标识：" .. t.key, area.w - 4), UI.COLORS.TEXT_DIM)
    y = y + 2

    -- 来源切换
    ui_draw.drawText(area.x + 2, y, "来源：", UI.COLORS.TEXT)
    UI.settings.srcGUI = { x = area.x + 10, y = y, w = 8, h = 1, action = "src_gui" }
    UI.settings.srcME = { x = area.x + 19, y = y, w = 8, h = 1, action = "src_me" }
    ui_draw.drawButton(area.x + 10, y, 8, "GUI", t.source == "GUI" and UI.COLORS.TEXT_CYAN or UI.COLORS.TEXT,
        t.source == "GUI" and UI.COLORS.BTN_BG_HOVER or UI.COLORS.BTN_BG)
    ui_draw.drawButton(area.x + 19, y, 8, "ME", t.source == "ME" and UI.COLORS.TEXT_CYAN or UI.COLORS.TEXT,
        t.source == "ME" and UI.COLORS.BTN_BG_HOVER or UI.COLORS.BTN_BG)
    -- 启用开关
    UI.settings.enable = { x = area.x + 30, y = y, w = 12, h = 1, action = "toggle_enable" }
    ui_draw.drawButton(area.x + 30, y, 12, t.enabled and "已启用" or "已停用",
        t.enabled and UI.COLORS.TEXT_GREEN or UI.COLORS.TEXT_DIM)
    y = y + 2

    -- 目标量
    local goal = targets.displayGoal(t)
    local editable = t.source == "GUI"
    ui_draw.drawText(area.x + 2, y, "目标量：" .. utils.formatNumber(goal) ..
        (editable and "" or "（ME只读）"), editable and UI.COLORS.TEXT or UI.COLORS.TEXT_DIM)
    y = y + 1
    UI.settings.goalPresets = {}
    UI.settings.goalAdd = {}
    UI.settings.goalSub = {}
    if editable then
        local x = area.x + 2
        for _, p in ipairs(GOAL_PRESETS) do
            local w = unicode.wlen(p[2]) + 2
            UI.settings.goalPresets[#UI.settings.goalPresets + 1] = { x = x, y = y, w = w, h = 1, value = p[1] }
            ui_draw.drawButton(x, y, w, p[2])
            x = x + w + 1
        end
        UI.settings.goalEdit = { x = x + 1, y = y, w = 10, h = 1, action = "goal_edit" }
        ui_draw.drawButton(x + 1, y, 10, "输入...", UI.COLORS.TEXT_YELLOW)
        y = y + 2
        x = area.x + 2
        ui_draw.drawText(x, y, "+", UI.COLORS.TEXT_GREEN)
        x = x + 2
        for _, s in ipairs(GOAL_STEPS) do
            local w = unicode.wlen(s[2]) + 2
            UI.settings.goalAdd[#UI.settings.goalAdd + 1] = { x = x, y = y, w = w, h = 1, value = s[1] }
            ui_draw.drawButton(x, y, w, s[2], UI.COLORS.TEXT_GREEN)
            x = x + w + 1
        end
        y = y + 1
        x = area.x + 2
        ui_draw.drawText(x, y, "-", UI.COLORS.TEXT_RED)
        x = x + 2
        for _, s in ipairs(GOAL_STEPS) do
            local w = unicode.wlen(s[2]) + 2
            UI.settings.goalSub[#UI.settings.goalSub + 1] = { x = x, y = y, w = w, h = 1, value = s[1] }
            ui_draw.drawButton(x, y, w, s[2], UI.COLORS.TEXT_RED)
            x = x + w + 1
        end
        y = y + 2
    else
        y = y + 1
    end

    -- 生产参数
    if t.kind == "fluid" then
        local planet, gas
        if t.source == "ME" and t.mePresent then
            planet, gas = utils.decodePara(t.mePara or 0)
        else
            planet, gas = t.planet, t.gas
        end
        ui_draw.drawText(area.x + 2, y, string.format("星球类型：%s  气体类型：%s（流体参数自动映射）",
            tostring(planet or "?"), tostring(gas or "?")), UI.COLORS.TEXT_DIM)
        y = y + 2
    else
        local dl, prog = t.droneLevel, t.program
        if t.source == "ME" and t.mePresent then
            dl, prog = utils.decodePara(t.mePara or 0)
        end
        ui_draw.drawText(area.x + 2, y, string.format("无人机等级：T%s  程序号：%s", tostring(dl or "?"), tostring(prog or "?")),
            UI.COLORS.TEXT)
        y = y + 1
        if editable then
            UI.settings.droneMinus = { x = area.x + 2, y = y, w = 6, h = 1, action = "drone_minus" }
            UI.settings.dronePlus = { x = area.x + 9, y = y, w = 6, h = 1, action = "drone_plus" }
            UI.settings.progMinus = { x = area.x + 18, y = y, w = 6, h = 1, action = "prog_minus" }
            UI.settings.progPlus = { x = area.x + 25, y = y, w = 6, h = 1, action = "prog_plus" }
            ui_draw.drawButton(area.x + 2, y, 6, "等级-")
            ui_draw.drawButton(area.x + 9, y, 6, "等级+")
            ui_draw.drawButton(area.x + 18, y, 6, "程序-")
            ui_draw.drawButton(area.x + 25, y, 6, "程序+")
            y = y + 2
        end
    end

    -- 状态提示
    if t.suspended then
        ui_draw.drawText(area.x + 2, y, "已挂起：" .. (t.suspendReason or ""), UI.COLORS.TEXT_RED)
        y = y + 1
    end

    -- 删除（仅 GUI 来源）
    if t.source == "GUI" then
        UI.settings.delete = { x = area.x + 2, y = area.y + area.h - 2, w = 14, h = 1, action = "delete" }
        ui_draw.drawButton(area.x + 2, area.y + area.h - 2, 14, "删除目标", UI.COLORS.TEXT_RED, UI.COLORS.BTN_DANGER)
    end

    -- 键盘输入区
    if UI.editing then
        local iy = area.y + area.h - 4
        ui_draw.drawText(area.x + 2, iy, UI.editField == "goal" and "输入目标量：" or "输入物品名(name:damage)：", UI.COLORS.TEXT_CYAN)
        UI.gpu.setBackground(0x05070d)
        UI.gpu.fill(area.x + 2, iy + 1, area.w - 4, 1, " ")
        local cursor = math.floor(computer.uptime()) % 2 == 0 and "_" or " "
        ui_draw.drawText(area.x + 3, iy + 1, fit(UI.editText .. cursor, area.w - 6),
            UI.editErr ~= "" and UI.COLORS.TEXT_RED or UI.COLORS.TEXT, 0x05070d)
        ui_draw.drawText(area.x + 2, iy + 2,
            UI.editErr ~= "" and UI.editErr or "Enter=确认  Esc=取消  支持 10k/1m/1g 后缀",
            UI.editErr ~= "" and UI.COLORS.TEXT_RED or UI.COLORS.TEXT_DIM)
    end
end

-- ========= 设置页：流体选择器 =========
function ui_draw.drawFluidPicker()
    if not UI.addingFluid then return end
    local area = UI.areas.editor
    clearArea(area)
    ui_draw.drawBorder(area.x, area.y, area.w, area.h, UI.COLORS.TEXT_GREEN)
    local defs = targets.defs()
    local pages = math.max(1, math.ceil(#defs / PICKER_ROWS))
    UI.fluidPickerPage = math.min(UI.fluidPickerPage, pages)
    ui_draw.drawText(area.x + 2, area.y + 1,
        string.format("选择流体（%d/%d页）点击添加", UI.fluidPickerPage, pages), UI.COLORS.TEXT_GREEN)
    UI.settings = UI.settings or {}
    UI.settings.pickerRows = {}
    UI.settings.pickerPrev = { x = area.x + area.w - 18, y = area.y + 1, w = 5, h = 1, action = "picker_prev" }
    UI.settings.pickerNext = { x = area.x + area.w - 12, y = area.y + 1, w = 5, h = 1, action = "picker_next" }
    UI.settings.pickerClose = { x = area.x + area.w - 6, y = area.y + 1, w = 5, h = 1, action = "picker_close" }
    ui_draw.drawButton(UI.settings.pickerPrev.x, area.y + 1, 5, "◀")
    ui_draw.drawButton(UI.settings.pickerNext.x, area.y + 1, 5, "▶")
    ui_draw.drawButton(UI.settings.pickerClose.x, area.y + 1, 5, "✕", UI.COLORS.TEXT_RED)
    local y = area.y + 3
    local startIdx = (UI.fluidPickerPage - 1) * PICKER_ROWS + 1
    for i = startIdx, math.min(#defs, startIdx + PICKER_ROWS - 1) do
        local d = defs[i]
        local exists = targets.get("F:" .. d.key) ~= nil
        local text = string.format("%s（星球%d 气体%d）%s", d.label, d.planet, d.gas, exists and " [已存在]" or "")
        ui_draw.drawText(area.x + 2, y, fit(text, area.w - 4),
            exists and UI.COLORS.TEXT_DIM or UI.COLORS.TEXT)
        if not exists then
            UI.settings.pickerRows[d.key] = { x = area.x + 1, y = y, w = area.w - 2, h = 1 }
        end
        y = y + 2
    end
end

-- ========= 脏区域重绘 =========
local SEP = "\x1f"
local function fp_title() return "v1.0" end
local function fp_tabBar() return UI.currentTab or "" end

local function fp_control()
    local scan = hardware.getScanResult()
    local active = scheduler.getActive()
    return table.concat({
        CONFIG.SYSTEM_RUNNING and 1 or 0,
        scan.pumps, scan.miners, scan.transposers, scan.maintainers,
        active.fluid and active.fluid.key or "", active.item and active.item.key or "",
        active.fluidSwitching and 1 or 0, active.itemSwitching and 1 or 0,
    }, SEP)
end

local function fp_status()
    local parts = { tostring(UI.page) }
    local active = scheduler.getActive()
    for _, t in ipairs(targets.list()) do
        parts[#parts + 1] = table.concat({
            t.key, t.cur or 0, targets.displayGoal(t), t.source,
            t.enabled and 1 or 0, t.suspended and 1 or 0,
            (active.fluid and active.fluid.key == t.key or active.item and active.item.key == t.key) and 1 or 0,
        }, ":")
    end
    return table.concat(parts, SEP)
end

local function fp_slots()
    local active = scheduler.getActive()
    return table.concat({
        active.fluid and active.fluid.para or 0,
        active.item and active.item.para or 0,
        active.fluidSwitching and 1 or 0, active.itemSwitching and 1 or 0,
    }, SEP)
end

local function fp_log()
    local n = #UI.logLines
    return table.concat({ n, n > 0 and UI.logLines[1] or "", n > 0 and UI.logLines[n] or "" }, SEP)
end

local function fp_settings()
    local t = UI.selectedKey and targets.get(UI.selectedKey)
    local parts = {
        UI.selectedKey or "", tostring(UI.settingsPage),
        UI.editing and 1 or 0, UI.editText, UI.editErr,
        UI.addingFluid and 1 or 0, tostring(UI.fluidPickerPage),
    }
    for _, x in ipairs(targets.list()) do
        parts[#parts + 1] = table.concat({ x.key, x.source, x.enabled and 1 or 0, targets.displayGoal(x),
            x.droneLevel or 0, x.program or 0, x.suspended and 1 or 0 }, ":")
    end
    if t then parts[#parts + 1] = t.mePara or 0 end
    return table.concat(parts, SEP)
end

local function fp_chart()
    local n = #UI.historyData
    local sum = 0
    if n > 0 then
        local a, b = UI.historyData[1].values, UI.historyData[n].values
        for _, t in ipairs(targets.list()) do
            sum = sum + ((b[t.key] or 0) - (a[t.key] or 0))
        end
    end
    return table.concat({
        UI.chartMode, UI.currentDetailKey or "", n,
        n > 0 and UI.historyData[1].time or 0, n > 0 and UI.historyData[n].time or 0, sum,
    }, SEP)
end

local function fp_report()
    local rp = UI.reportPanel
    local src = rp.timeDimension == "hour" and UI.hourData or UI.dayData
    local n = #src
    local lastVal = 0
    if n > 0 and rp.viewKey then lastVal = src[n].values[rp.viewKey] or 0 end
    return table.concat({ rp.timeDimension, rp.viewKey or "", n, lastVal,
        n > 0 and src[1].time or 0, n > 0 and src[n].time or 0 }, SEP)
end

local PANELS = {
    title    = { draw = function() ui_draw.drawTitle() end, fp = fp_title },
    tabBar   = { draw = function() ui_draw.drawTabBar() end, fp = fp_tabBar },
    control  = { draw = function() ui_draw.drawControlPanel() end, fp = fp_control },
    status   = { draw = function() ui_draw.drawStatusPanel() end, fp = fp_status },
    slots    = { draw = function() ui_draw.drawSlotsPanel() end, fp = fp_slots },
    chart    = { draw = function() getChart().drawChartPanel() end, fp = fp_chart },
    log      = { draw = function() ui_draw.drawLogPanel() end, fp = fp_log },
    settings = { draw = function()
        ui_draw.drawSettingsList()
        if UI.addingFluid then ui_draw.drawFluidPicker() else ui_draw.drawSettingsEditor() end
    end, fp = fp_settings },
    report   = { draw = function() getChart().drawReportPanel() end, fp = fp_report },
}

local TAB_PANELS = {
    overview = { "title", "tabBar", "control", "status", "slots", "chart", "log" },
    settings = { "title", "tabBar", "settings" },
    report   = { "title", "tabBar", "report" },
}

function ui_draw.invalidateAll() UI.render.forceAll = true end

function ui_draw.renderAll(forceAll)
    forceAll = forceAll or UI.render.forceAll
    local fps = UI.render.fingerprints
    if not forceAll then
        local tabFp = PANELS.tabBar.fp()
        if fps.tabBar ~= nil and fps.tabBar ~= tabFp then forceAll = true end
    end
    if forceAll then
        UI.gpu.setBackground(UI.COLORS.BG)
        UI.gpu.fill(1, 1, UI.W, UI.H, " ")
        for name in pairs(fps) do fps[name] = nil end
    end
    local list = TAB_PANELS[UI.currentTab] or TAB_PANELS.overview
    for _, name in ipairs(list) do
        local p = PANELS[name]
        local newFp = p.fp()
        if forceAll or fps[name] ~= newFp then
            p.draw()
            fps[name] = newFp
        end
    end
    UI.render.forceAll = false
end

return ui_draw
