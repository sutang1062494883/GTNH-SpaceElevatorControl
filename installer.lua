-- installer.lua  (OpenComputers) —— 太空电梯总控安装器
local component  = require("component")
local filesystem = require("filesystem")
local shell      = require("shell")

local BASE_URL = "https://raw.githubusercontent.com/sutang1062494883/GTNH-SpaceElevatorControl/master/"

local FILE_LIST = {
    "config.lua", "utils.lua", "stock.lua", "hardware.lua",
    "targets.lua", "persistence.lua", "scheduler.lua", "report.lua",
    "ui_config.lua", "ui_draw.lua", "ui_chart.lua", "interaction.lua",
    "main.lua",
}

local APP_DIR = (shell.getWorkingDirectory() .. "/elevator_control"):gsub("//+", "/")

local function ensureDir(dir)
    if not filesystem.exists(dir) then
        local ok, err = filesystem.makeDirectory(dir)
        if not ok then error("无法创建目录 " .. dir .. ": " .. tostring(err)) end
    end
end

local function wget(url, dest)
    if filesystem.exists(dest) then filesystem.remove(dest) end
    local rc = shell.execute("wget " .. url .. " " .. dest)
    if filesystem.exists(dest) and filesystem.size(dest) > 0 then
        return true, filesystem.size(dest)
    end
    return false, "wget 返回 " .. tostring(rc) .. " 且文件为空/不存在"
end

local function main()
    if not component.isAvailable("internet") then
        error("未检测到因特网卡(Internet Card)，请先安装。")
    end
    ensureDir(APP_DIR)

    print("== 太空电梯总控 安装器 ==")
    print("源:  " .. BASE_URL)
    print("目标目录: " .. APP_DIR)
    print("文件数:   " .. #FILE_LIST)
    print()

    local ok_count, fail = 0, {}
    for i, name in ipairs(FILE_LIST) do
        io.write(string.format("[%2d/%2d] %-18s ", i, #FILE_LIST, name))
        local ok, info = wget(BASE_URL .. name, APP_DIR .. "/" .. name)
        if ok then
            print("OK  (" .. info .. " bytes)")
            ok_count = ok_count + 1
        else
            print("FAIL")
            fail[#fail + 1] = name .. " -> " .. tostring(info)
        end
    end

    local launcher = APP_DIR .. "/start.lua"
    local f = filesystem.open(launcher, "wb")
    f:write([[
-- start.lua：把应用目录加入 require 搜索路径后加载入口
local appDir = "]] .. APP_DIR .. [["
package.path = appDir .. "/?.lua;" .. appDir .. "/?/init.lua;" .. package.path
local fn, err = loadfile(appDir .. "/main.lua")
if not fn then error(err) end
fn()
]])
    f:close()

    print()
    print("完成: 成功 " .. ok_count .. "/" .. #FILE_LIST)
    if #fail > 0 then
        print("以下文件失败:")
        for _, m in ipairs(fail) do print("  - " .. m) end
        error("安装未完全成功。请确认文件已 push 到仓库 master 分支。")
    end

    print()
    print("启动:  elevator_control/start")
    print("自启:  把  loadfile(\"" .. APP_DIR .. "/main.lua\")()  写入 /autorun.lua")
end

local ok, err = xpcall(main, debug.traceback)
if not ok then print("\n[安装出错]\n" .. tostring(err)) end
