-- ui_config.lua
-- UI 配置、颜色、布局与运行时状态
local component = require("component")

local UI = {
    COLORS = {
        BG = 0x0d1117,
        BORDER = 0x1e3a8a,
        BORDER_ALERT = 0x991b1b,
        TEXT = 0xe2e8f0,
        TEXT_CYAN = 0x38bdf8,
        TEXT_GREEN = 0x22c55e,
        TEXT_YELLOW = 0xf59e0b,
        TEXT_RED = 0xef4444,
        TEXT_PURPLE = 0xa855f7,
        TEXT_DIM = 0x64748b,
        BTN_BG = 0x1e293b,
        BTN_BG_HOVER = 0x334155,
        BTN_DANGER = 0x7f1d1d,
        BAR_BG = 0x1e293b,
        BAR_FILL = 0x0ea5e9,
        BAR_BG_RUNNING = 0x3bd0ab,
        BAR_BG_IDLE = 0x334155,
        BAR_BG_NONE = 0x7f1d1d,
    },
    W = 0, H = 0,
    areas = {},
    buttons = {},
    targetRows = {},
    logLines = {},
    maxLogLines = 15,
    gpu = component.gpu,

    tabs = {
        {id = "overview", name = "总览"},
        {id = "settings", name = "目标设置"},
        {id = "report", name = "详细报表"},
    },
    currentTab = "overview",
    tabButtons = {},

    -- 总览页状态
    page = 1,               -- 目标状态行翻页
    chartMode = "overview", -- overview / detail
    currentDetailKey = nil,
    detailSwitchTime = 0,

    -- 设置页状态
    selectedKey = nil,
    settingsPage = 1,
    editing = false,        -- 键盘输入中（目标量 / 物品名）
    editField = nil,        -- "goal" / "itemname"
    editText = "",
    editErr = "",
    addingFluid = false,    -- 流体选择列表打开
    fluidPickerPage = 1,

    -- 报表页状态
    reportPanel = {
        timeDimension = "hour",
        viewKey = nil,
        buttons = {},
    },

    -- 历史数据
    historyData = {},
    hourData = {},
    dayData = {},
    lastSampleTime = 0,
    lastHourAggTime = 0,
    lastDayAggTime = 0,

    lastTick = 0,
    _lastPersistSave = 0,
    render = { fingerprints = {}, forceAll = true },
}

function UI.appendLog(text)
    table.insert(UI.logLines, text)
    if #UI.logLines > UI.maxLogLines then table.remove(UI.logLines, 1) end
end

return UI
