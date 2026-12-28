# SpaceElevatorControl v2 — 接口契约与任务书

> 监理制定。前后端两个子代理**只依赖本契约**并行开发，互不读对方源码。
> 集成、联调、验收由监理负责。改契约必须经监理同意。

## 0. 目标与硬约束

- GTNH 星际模组太空电梯的 OpenComputers 总控 **v2**。泵模块(流体)+矿机模块(物品)+采矿无人机物流，APU 图形触屏 GUI。
- **Lua 版本**：OC 内置 Lua 5.2。代码须落在 **Lua 5.1/5.2 公共子集**，以便本机 mock 测试：
  - 不用 `goto`、不用整除 `//`、不用 `utf8` 库、不用位运算符。
  - 文件顶部统一 `local unpack = table.unpack or unpack`。
  - 中文宽度用 OC 的 `unicode` 库（`unicode.wlen/sub/len`）；测试里由 mock 提供 stub。
- **图形（APU 方式）**：`component.gpu` 即 APU 内置显卡。**双缓冲**：`allocateBuffer` 离屏页 → 全部绘制在离屏（零能量/零预算）→ 脏矩形 `bitblt` 上屏。色深≥4 时用 `setPaletteColor` 定义 16 色调色板；1 位屏自动降级为纯字符。
- **目标分辨率 160×50（T3 触屏）**。启动用 `maxResolution()/maxDepth()` 探测；小于 160×50 时紧凑降级（至少总览+告警可用），不崩。
- **容错铁律**：
  1. 任何组件调用不得让主循环退出。
  2. 错误必须可见：告警中心 + 设备健康 + 顶部横幅。
  3. 屏幕断开 → 无头运行（业务照常），接回自动重绑恢复画面。
  4. 每个子系统独立 `xpcall`，失败只停用该子系统并告警，其余照常。
- **机器参数新 API（关键）**：只用 `getParameters()`（返回命名键表）+ `setParameter(key, val)`。
  **禁止**旧索引式 `setParameters(slot, i, v)`。参考 `OpenComputers-API-Docs/gtnh-wiki-2.9.3/components/gregtech/gt_machine.md`。
- **项目根**：`D:/kimi工作区/GTNH/SpaceElevatorControl-v2`。
- **旧版参考（只读，勿改）**：`D:/kimi工作区/GTNH/SpaceElevatorControl`。
- **API 文档根**：`D:/kimi工作区/GTNH/OpenComputers-API-Docs/gtnh-wiki-2.9.3/`
  （`components/opencomputers/gpu.md`、`screen.md`、`computer.md`、`transposer.md`；
  `components/gregtech/gt_machine.md`；`components/applied-energistics-2/level_maintainer.md`、`me_interface.md`、`fluid_interface.md`）。

## 1. 目录与所有权

```
SpaceElevatorControl-v2/
  contract.md            监理（只读）
  config.lua             后端  共享常量 + 40 流体映射 + 可调参数
  main.lua               后端  入口 + 事件循环 + 装配
  backend/               后端  纯逻辑，不碰 gpu
    init.lua             门面 Backend.new / boot / tick / snapshot / command / onEvent / shutdown
    devices.lua          设备注册表 + 安全调用 + 健康/退避 + 热插拔
    gtapi.lua            新参数 API 适配：键发现/语义映射/写后读回
    targets.lua          双通道目标 + ME 对账
    scheduler.lua        调度状态机
    stock.lua            ME 库存缓存
    report.lua           历史采样/聚合
    persistence.lua      原子存档/读档/版本/备份
    alerts.lua           告警总线
  frontend/              前端  只读快照 + 发命令，不直接碰 component(除 gpu)
    init.lua             门面 Frontend.new / init / render / touch / key / shutdown
    render.lua           双缓冲引擎 + 脏矩形 + bitblt + 调色板
    layout.lua           160×50 布局 + 小屏降级
    theme.lua            16 色调色板 + 状态三重编码
    widgets.lua          按钮/列表/进度条/对话框/数字键盘/流体选择器/确认框/横幅
    input.lua            触摸/键盘路由 + 命中检测
    pages/
      overview.lua  targets.lua  charts.lua  devices.lua  alerts.lua
  mock/                  后端  OC 模拟环境 + 故障场景
    oc.lua               component/event/computer/gpu/filesystem/sides/unicode stub
    scenarios.lua        可注入故障场景
  tests/
    run.lua              后端  无头回归入口（backend 单测 + 场景 + main 冒烟）
    test_backend.lua     后端
    test_frontend.lua    前端  自包含，`python tools/lua52.py tests/test_frontend.lua`
    stub_gpu.lua         前端  最小 gpu stub（记录网格/调用）
    fake_backend.lua     前端  按契约返回固定快照/记录命令的假后端
  tools/lua52.py         监理  已就绪的 Lua 5.2 运行器
```

**运行测试**（一律在项目根目录）：
```
python tools/lua52.py tests/run.lua            # 后端：单测+场景+冒烟
python tools/lua52.py tests/test_frontend.lua  # 前端：自包含
```
> 运行器已把 cwd 切到项目根并用 ASCII 相对 `package.path`（绕开中文路径的 Windows fopen 问题）。
> `require` 用扁平模块名：`require("devices")`、`require("render")`、`require("mock.oc")`、`require("config")`、`require("backend")`、`require("frontend")`。

## 2. 后端接口（前端唯一依赖）

```lua
local Backend = require("backend")
local b = Backend.new(env)   -- env = {component, event, computer, filesystem, sides, unicode}
b.boot()                     -- -> ok, err  读档/扫描设备/ME 对账/初始化
b.tick(now)                  -- now=computer.uptime()；内部按间隔驱动各子系统，各自 xpcall
b.onEvent(name, ...)         -- component_added / component_removed / 其它
b.snapshot()                 -- -> 纯数据 table（无 proxy/userdata），见 2.1
b.command(cmd, args)         -- -> ok, err；永不 throw；失败同时 raise 告警
b.shutdown()                 -- 存档并释放
```

### 2.1 snapshot schema（字段必须齐全，无值给 nil/空表）

```lua
{
  version = "2.0",
  time = number,                 -- computer.uptime()
  running = boolean,             -- 系统是否运行（启动默认 false，不持久化）
  devices = {
    summary = {pumps=n, miners=n, transposers=n, maintainers=n, screens=n},
    list = {                     -- 每台设备一项
      { id=string, kind="pump"|"miner"|"transposer"|"maintainer"|"me"|"fluid_if"|"screen",
        label=string, address=string,
        state="online"|"degraded"|"offline",
        lastError={code=string, msg=string, time=number, count=n}|nil,
        params=table|nil },      -- gt_machine 的 getParameters() 原始键值（供硬件页校准）
    },
  },
  sides = {
    fluid = { active={key,label,para,planet,gas}|nil,
              switching={label,phase="stopping"|"drone",deadline}|nil,
              machineActive=boolean, workAllowed=boolean },
    item  = { active={key,label,para,droneLevel,program}|nil,
              switching={...}|nil, machineActive=boolean, workAllowed=boolean,
              droneStock={[level]=count} },   -- 末影箱各等级无人机数量
  },
  targets = {                    -- 数组
    { key=string, kind="fluid"|"item", label=string,
      source="ME"|"GUI", enabled=boolean, suspended=boolean,
      goal=number, batch=number, cur=number, ratio=number|nil,
      para=number,               -- 星球/等级*1000+气体/程序
      planet=number|nil, gas=number|nil,          -- 流体
      droneLevel=number|nil, program=number|nil,  -- 物品
      delta1h=number|nil },      -- 近 1 小时库存变化（图表用）
  },
  alerts = {
    banner={id,sev,code,msg,time,count}|nil,   -- 最严重未确认
    list={ {id,sev="info"|"warn"|"error"|"critical",code,msg,time,count,acked=boolean} },
  },
  charts = {
    overview={ {key,label,cur,goal,delta1h} },          -- 柱状图
    detail={key=key|nil, points={ {t=number, v=number} }},-- 选中目标趋势
    report={ dim="hour"|"day",
             hour={ {key,label,points={ {t,v} }} },
             day ={ {key,label,points={ {t,v} }} } },
  },
  logs = { string, ... },        -- 最近 N 行（N≤30）
  stats = { uptime=number, lastTick=number, tickErrors=n, renderErrors=n },
  wizard = { needed=boolean, hardwareOK=boolean, msg=string },  -- 首次运行引导
  paramKeys = { pump={...}, miner={...} },   -- 发现的参数键 + 当前语义映射（校准页用）
}
```

### 2.2 命令清单（`b.command(cmd, args)`）

| cmd | args | 说明 |
|---|---|---|
| `start` | — | 启动调度（running=true） |
| `stop` | — | 停止调度并停机 |
| `emergency_stop` | — | 紧急停机：全部泵/矿机立即停，running=false |
| `target.add` | `{kind, fluidKey|itemName, label, goal, batch, source}` | 新增 GUI 目标 |
| `target.set` | `{key, goal?, batch?, enabled?, source?}` | 编辑目标；source 切 GUI 时复制当前 ME 值为初值 |
| `target.remove` | `{key}` | 删除 GUI 目标（ME 目标只停用不删） |
| `alert.ack` | `{id}` | 确认单条告警 |
| `alert.ackAll` | — | 确认全部 |
| `chart.select` | `{key|nil}` | 选中趋势目标，nil 回总览 |
| `chart.dim` | `{dim="hour"|"day"}` | 报表时间维度 |
| `rescan` | — | 立即重扫设备 |
| `config.set` | `{name, value}` | 可调参数（CHECK_INTERVAL/SWITCH_MARGIN/STOP_TIMEOUT/PUMP_BATCH/PLASMA_LEVEL/SAMPLE_INTERVAL） |
| `param.map` | `{kind="pump"|"miner", semantic, key}` | 校准参数语义映射 |
| `wizard.done` | — | 关闭首次引导 |

规则：命令失败返回 `false, err` 并 raise 告警；成功返回 `true`。所有命令经设备安全层，绝不 throw。

### 2.3 告警总线（alerts.lua）
- `alerts.raise(code, sev, msg, dedupKey)`：同 `dedupKey` 合并 `count`、刷新 `time`，不重复刷屏。
- `sev`：`info`/`warn`/`error`/`critical`。`banner` 取最严重未确认。
- `alerts.ack(id)` / `ackAll()`；列表上限 100，超出淘汰最旧已确认。

### 2.4 设备层（devices.lua）
- `devices.safe(dev, "method", ...)` -> `ok, result...`：唯一组件调用入口，内部 `pcall`。
- 错误分类：`disconnected` / `no_energy` / `bad_args` / `unknown`。
- 每设备健康：`online`/`degraded`/`offline` + 指数退避（1,2,4,…上限 60s）；退避期内跳过调用。
- 热插拔：`component_added/removed` 更新注册表；恢复后自动回到 online。
- 设备注册表按 `kind` 分组；`gt_machine` 用 `getName()` 匹配 `projectmodulepump`/`projectmoduleminer`（沿用 v1）。

### 2.5 参数适配（gtapi.lua）
- 启动对每台泵/矿机 `getParameters()` 发现键集，存入 `devices.list[].params` 与 `snapshot.paramKeys`。
- 语义映射 `{planet, gas, batch, program, oc}` → 实际键；默认启发式推断 + `param.map` 覆盖。
- 写参数：`setParameter(key, val)` 后**读回校验**（再 `getParameters()` 比对）；失败 raise 告警。
- 映射与键集变化要能在硬件/校准页看到。

### 2.6 调度（scheduler.lua，沿用 v1 规则）
- 每侧选 `ratio` 最低目标；防抖：当前未达标时新目标须 `< 当前×SWITCH_MARGIN(0.8)` 才切换。
- 非阻塞状态机 `stopping`/`drone`；`STOP_TIMEOUT(30s)` 超时恢复原生产并告警。
- 无人机缺货 → 放弃切换并告警，绝不随机填错等级。
- batch 编码：`星球/无人机等级*1000 + 气体/程序号`（port v1 `utils.decodePara`）。
- 流体映射表 port v1 `config.lua` 的 `FLUID_DEFS`（40 项，含 planet/gas）。
- 紧急停机：全部 `setWorkAllowed(false)`，清 active/switching。

### 2.7 持久化（persistence.lua）
- `elevator_config.dat` / `elevator_history.dat`；**原子写**（tmp+rename）；带版本号；`.bak` 双备份。
- 损坏自动回退备份/重建并告警。重启恢复配置与历史并对齐时间轴。

## 3. 前端接口（后端无关，仅依赖契约 schema）

```lua
local Frontend = require("frontend")
local f = Frontend.new(gpu, backend, env)  -- gpu=component.gpu；backend 提供 snapshot/command
f.init()                 -- 探测分辨率/色深，设调色板，分配缓冲，布局
f.render(snapshot)       -- 离屏绘制 + 脏矩形 bitblt；内部 xpcall，失败画安全画面
f.touch(x, y)            -- 命中检测 → 控件动作 → backend.command
f.key(char, code)        -- 键盘等价
f.shutdown()
```

- **页面**：`总览 / 目标 / 图表 / 设备 / 告警`（tab 切换）。
- **布局 160×50 基准**：标题栏(2 行) + tab 栏(1 行，含紧急停机大按钮) + 告警横幅(1 行) + 内容区 + 底部日志/状态(3 行)。触屏命中目标 ≥2 行高。
- **控件**：按钮、翻页列表、进度条、模态对话框、**屏幕数字键盘**（输目标量）、**流体选择器(带搜索)**、确认框、横幅 toast。
- **交互**：紧急停机独立大按钮 + 二次确认；启动需确认；目标编辑用数字键盘；危险操作二次确认；键盘快捷键与触摸等价。
- **主题**：16 色调色板深色背景；状态用 **颜色+符号+文字** 三重编码（照顾色盲/1 位屏）。
- **容错**：`render` 失败 → 安全画面（错误摘要）不退出；gpu `no screen` → 无头，`getScreen()` 恢复后重绑。
- 前端**不直接调 component**（除 gpu）；一切业务经 `backend.command`，一切数据经 `snapshot`。
- 前端单测用 `tests/stub_gpu.lua`（记录网格/调用）+ `tests/fake_backend.lua`（按 2.1 返回固定快照、记录收到的命令），**不依赖真实 backend**。

## 4. main.lua（后端所有）

1. 注入 env → `Backend.new/boot` → `Frontend.new(gpu, b, env)/init` → 首帧。
2. 事件循环 `event.pull(0.5)`：分发 `touch`/`key_down`/`component_added`/`component_removed`/`interrupted`；每 handler `xpcall`。
3. 按 `CHECK_INTERVAL` 调 `b.tick(now)`；每帧 `f.render(b.snapshot())`（限频 ~4fps 或脏时）。
4. `interrupted`：`b.shutdown()` + `f.shutdown()` + 清屏退出信息。
5. 渲染/逻辑异常：计数 + 告警，循环继续。

## 5. mock 与测试

### mock/oc.lua（后端）
模拟 `component`(list/proxy，可注入设备行为与故障)、`event`(队列 pull/push)、`computer`(uptime 可控/energy)、
`gpu`(完整缓冲 API + 调用日志 + 能量/预算模拟 + 网格快照)、`filesystem`(内存)、`sides`、`unicode` stub(wlen/sub/len，CJK 宽 2)。
`mock.install()` 把上述注入 `package.preload`，随后即可 `require` 业务模块。

### mock/scenarios.lua（后端）
可注入：设备断开/恢复、ME 槽位增删改、无人机缺货、能量不足、屏幕断开、存档损坏、参数键变化。

### tests/run.lua（后端）
无头跑：backend 单测 + 全场景回归 + main 循环冒烟（mock gpu 驱动真实 frontend）。
**断言**：主循环不退出、告警可见、快照正确、写后读回、双缓冲脏矩形、持久化损坏回退。

### tests/test_frontend.lua（前端，自包含）
用 stub_gpu + fake_backend 验证：布局 fit 160×50、控件命中、数字键盘/确认/紧急停机、渲染不崩、脏矩形正确、小屏降级。

## 6. 验收清单（监理联调）

1. mock 全场景主循环无崩溃，错误可见。
2. 新 API 键发现 + 写后读回校验。
3. 双缓冲渲染脏矩形正确、无闪烁。
4. 触屏数字键盘 / 二次确认 / 紧急停机。
5. 双通道目标 / 挂起恢复 / 防抖 / 超时恢复 / 无人机缺货放弃。
6. 持久化损坏回退、重启恢复。
7. 屏幕断开无头运行 + 自动重绑。
8. 160×50 布局完整，小屏降级可用。

## 7. 完成定义与汇报

- 各自文件写完、各自测试命令**全绿**、无 `print` 调试残留、注释与行为一致。
- 汇报：改动文件清单、测试命令与结果、契约符合性自查、遗留/需监理裁决的问题。
- **不要**改对方目录、不要改 `contract.md`、不要改旧版 `SpaceElevatorControl`。
