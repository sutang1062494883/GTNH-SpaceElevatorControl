# 太空电梯总控 v2.8

## 安装和升级

1. 先停止旧版调度并退出。将整个 elevator_control_v2.8 目录复制到 OpenOS，保留 backend 和 frontend 的相对位置。
2. 进入该目录运行 `start.lua`。如果本次开机已经运行过旧版，先重启 OC 电脑，避免复用旧 Lua 模块。
3. 首次启动会尝试从 v2.7 使用的 `/elevator_config_v26.dat` 和 `/elevator_history_v26.dat` 及备份导入。后续只写 `/elevator_config_v28.dat`、`/elevator_history_v28.dat` 和相应备份。用旧版启动可回到原存档。
4. 先看「目标 → 待核对」，重新选择加工原料、确认路线并启用相应目标。旧版里开采物与监控物品不同的目标会暂停，直接产物仍按原有规则校验。

## 设备管理

- 矿机等级取自 gt_machine.getName()。Mk-I、II、III 分别最多并行 2、4、8。运行设置中的并行上限用于额外限流。旧版手填等级不再限制机器。
- 不同等级的矿机共用一组无人机和距离时，推荐与校验按最低等级计算。每台机器按自身等级限制写入并行数。未知型号按 Mk-I 限制，无矿机时按 Mk-III 预览。
- 「设备 → 设备管理」提供仅在线、移除所选、清理离线。清理只处理已断开的地址，暂时通信异常的设备会保留。批量操作跳过已绑定设备。停止调度后可单独移除并确认解除绑定。解除主网绑定可能关闭耗材子网监测，解除转运器绑定会恢复自动选择。重新接入的设备会重新登记。
- 设备重新接入后请确认网络和方向。长期未用的设备如果仍在 OC 网络上，需要先断开它。

## 等离子

打开「设备 → 设备管理 → 等离子」。默认每 10 秒刷新，也可手动刷新。单并行基础用量按 GTNH 2.9.3 计算。

| 等级 | 等离子 | L / 并行 |
|---|---|---:|
| 1 | 氦 | 825 |
| 2 | 铋 | 550 |
| 3 | 氡 | 375 |
| 4 | 锝 | 250 |
| 5 | 钚-241 | 150 |

- 机器若提供明确的等离子等级或名称，优先使用。机组反馈不同取最低等级。标准模块的参数接口不保证提供这项读数。
- 可让现有每台转运器的空闲面接触对应的等离子输入仓或专用供给罐，须支持 getFluidInTank。自动模式检查六面。建议专用罐都接相同方向，在等离子页选定该面，避免读到无关储罐。不要额外接入只测流体的转运器，调度仍要求矿机和转运器数量一致。
- 每台转运器均读到可用储罐且只有一种可用等离子时，显示「储罐推断」。储罐液体不等同于机器当轮实际消耗。主网 ME 储备单独显示，不能决定等级。没有读数时显示 --。
- 确认过的储罐不足一次基础用量、已识别供给对应的 ME 储备不足时发出提醒。基础值不包含项目折扣。供给无法判断时使用明确标记的备用估值。全新配置默认按氦估算，旧配置保留原等级作为备用。
- 算力优先采用全组明确上报的正可用算力中的最低值。没有完整读数时使用备用值，0 表示按充足估算。不会把配方需求当作可用算力。

## 开采物与加工

只有物品 ID 和 Damage 一致才按直接产物处理。批量导入跳过需加工的样品。单项绑定可指定开采物，保存时需确认实际加工线。

以锇粉为例，2.9.3 的铂系纯粉矿池直接产出锇粉，要求 Mk-II 及以上、T7～T10 无人机、距离 25～200。末地锇矿石来自另一个矿池，要求 Mk-I 及以上、T3～T7、距离 10～50。两者的 Damage 都是 2083，但物品 ID 不同。

放入锇粉样品默认选择直出。若已接通铂系处理线，可点「返回选矿」并选择末地锇矿石。常规锇矿处理可产生 Rarest Metal Residue（稀有金属渣），仍需后续分离。程序不控制外部化工线。不同整合包和自定义配方需以游戏内 NEI 为准。

单机开采速度按采矿配方、无人机、机组等级、并行、算力与等离子估算，按默认超频设置计算，不含后续加工收率、物流等待、服务器卡顿或项目折扣。补货看监控物品库存，开采物上限看直接掉落物库存。持续运行 10 分钟无监控库存增长会告警。因同步消耗也会出现此现象，告警不会自动停机。

## 核对资料与测试

- [GTNH 2.9.3 版本清单](https://github.com/GTNewHorizons/DreamAssemblerXXL/blob/master/releases/manifests/2.9.3.json)
- [GT5 5.09.54.279 采矿配方](https://github.com/GTNewHorizons/GT5-Unofficial/blob/5.09.54.279/src/main/java/gtnhintergalactic/recipe/SpaceMiningRecipes.java)
- [矿机参数、并行和等离子](https://github.com/GTNewHorizons/GT5-Unofficial/blob/5.09.54.279/src/main/java/gtnhintergalactic/tile/multi/elevatormodules/TileEntityModuleMiner.java)
- [铂系产物替换](https://github.com/GTNewHorizons/GT5-Unofficial/blob/5.09.54.279/src/main/java/bartworks/system/material/gtenhancement/PlatinumSludgeOutputs.java) 和 [后续加工](https://github.com/GTNewHorizons/GT5-Unofficial/blob/5.09.54.279/src/main/java/bartworks/system/material/gtenhancement/PlatinumSludgeRecipes.java)
- 采矿数据沿用 v2.7 的 GTNH 中文维基 2.9.3 数据，修订 1331162，CC BY-NC-SA 3.0。出处见 backend/mining_data.lua。
- 在独立 Lua 5.2 或 5.3 环境进入项目目录执行 `lua tests/regression.lua`。测试用内存模拟设备和存档，无需接入真实机器。
