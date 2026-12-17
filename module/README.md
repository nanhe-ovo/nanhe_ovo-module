# 南何ovo

Magisk / KernelSU / APatch 通用的性能调度模块：**自研表驱动 CPU 策略 + Miuix 观感液态玻璃 WebUI**。v1.11.0 起不再内置或启动 uperf 二进制，CPU 配置继续保留在 JSON 中，构建时生成每簇频率上限表，运行期由 `cpu_policy.sh` 优先写标准 cpufreq 节点，失败时走 MTK PPM 用户上限。v1.14.0 起线程引擎 AppOptR 拆为独立模块「南何ovo · 线程」（`nanhe_ovo_thread`，见仓库 `thread-module/`），主模块不再包含任何线程代码与线程开关。

- 模块 ID：`nanhe_ovo`
- 版本：`v1.14.0`（versionCode `202612171`）
- CPU 策略：`script/cpu_policy.sh` + `cpu_profiles.tsv`
- 线程引擎：独立模块 `nanhe_ovo_thread`（AppOptR，GPL-3.0，SutoLiu），需另刷
- 配置数据：Uperf-Game-Turbo 功耗模型（Apache-2.0，仅作 JSON 数据源）
- WebUI：纯本地 HTML/CSS/JS，无远程资源，不联网

> v1.12.0 按性能优先重做温控：`fast/performance` 84/88/92/95℃、上限 90/80/70/55%，`crazy` 84/88/92/95℃、上限 95/88/78/60%；三角洲默认 crazy；CPU7 标准节点失败时自动走 MTK PPM。
> v1.13.0 新增自动调频（默认开启、基线性能档）与防掉档：灭屏需连续 12 秒才省电，手动选档会锁定档位，模式文件异常时统一回退性能档。
> v1.13.1 切档不再依赖策略配置：内置五档始终放行，`status` 上报 `config_state`，开机用 `/data/adb/nanhe_ovo/uperf.json` 副本自愈；刷新率档位以设备声明为准（含 185Hz）；内置游戏名单扩到 94 款。
> v1.14.0 四项改造：①「应用」页新增「手动添加包名」（写入 `/sdcard/Android/yc/uperf/custom_games.list`，按游戏规则调度、可单独移除，总览与线程模块的 `apps` 都会列出）；② 线程引擎、五档线程规则、线程守护进程与 WebUI 线程入口全部移出主模块，改为单独刷入的 `nanhe_ovo_thread`；③ 底栏重写为三档液态玻璃（关闭 / 标准 / 超清，默认超清），着色器与参数逐段移植自 prism_ui 的 `liquid_glass.frag`（WebGL1 三段 pass：磨砂 / 折射 / 色散 / 边缘高光 / 暗线，超清档按下或拖动时出现抬起透镜胶囊；`localStorage` 键 `nanhe-glass`，WebGL 不可用时自动降级为 CSS `backdrop-filter` 玻璃）；④ WebUI 前端新增 `glass.js`（外部脚本，符合严格 CSP）。

## 工作方式

1. 安装器按 `ro.board.platform` / `ro.product.board` / `ro.soc.model` 匹配 SoC 配置，并用真实核数、簇频率复核；伪装机型时会按拓扑指纹改选正确配置。
2. `tools/gen_cpu_profiles.py` 读取 `module/config/*.json` 的 `powerModel` 和模式功率墙，按 \(P \propto f^2\) 折算成每簇上限，写入 `module/cpu_profiles.tsv`。`template.json` 没有功耗模型，不生成表，运行期用硬件峰值的温和比例兜底。
3. 开机 `initsvc.sh` 先让 `control.sh status` 记录本次开机原始频率边界，再调用 `cpu_policy.sh apply <mode>`；后者按 `scaling_available_frequencies` 选不超过目标值的最高真实 OPP，优先写 `scaling_max_freq`；标准节点被拒绝时走 MTK PPM / `cpufreq_limits`，并把 `scaling_min_freq` 限制在目标以下。
4. `game_watch.sh` 每 4 秒读一次 top-app cpuset 的 `/proc/<pid>/cmdline`，识别到 `game.list` 中的游戏后按 `perapp_powermode.txt` 切模式（三角洲 `crazy`，其余默认 `fast`）；非游戏前台交给自动调频（默认 `performance`，负载连续两拍 ≥70% 升 `fast`，≥88℃ 封顶 `performance`，≥95℃ 降 `balance`），连续 3 次采样确认灭屏才切 `powersave`。手动选档会写 `manual_mode` 并关闭自动调频。只有 top-app 节点不可读时才降级为最多 20 秒一次的 `dumpsys`。
5. 模式切换同时更新 GPU 窗口与 DDR 上限；温控闸门检测到模式变化会丢弃上一模式的旧基线，启动时重新应用当前模式，避免把 `fast` 夹在旧上限上。若已刷入独立线程模块，它每 3 秒读取 `cur_powermode.txt` 跟随切换线程档位（主模块不参与）。

`/sdcard/Android/yc/uperf/uperf.json` 和 `perapp_powermode.txt` 路径保留，目的是兼容已有配置与用户规则；它们现在只是配置数据，不再驱动 uperf 进程。

## 安装

1. 设备需要 **arm64**（模块内 busybox 为 aarch64）。
2. 管理器刷入主模块 `nanhe_ovo-v1.14.0-202612171.zip`；需要线程调度时再刷独立模块 `nanhe_ovo_thread-v1.0.0-202612171.zip`（先主后线程，顺序不强制）。
3. 重启后打开 WebUI：KernelSU / APatch → 模块 → 南何ovo → 打开 WebUI；Magisk 可用 KsuWebUIStandalone 打开 `/data/adb/modules/nanhe_ovo/webroot/index.html`。线程模块有自己独立的 WebUI（总开关、运行状态、单应用线程预设）。
4. 升级用户会备份旧 `uperf.json`，并迁移旧版分应用规则：新模板为 94 款游戏 `fast`、三角洲与 CE `crazy`、`- powersave`、`* balance`，旧模板的 `* performance` 与 DFM `fast` 会被替换，自定义包名保留。
5. 从 v1.13.x 升级：旧版内置线程引擎的 AppOpt 进程会随主模块新 `service.sh` 不再拉起而退出；旧单应用线程规则 `/data/adb/nanhe_ovo/thread/user.conf` 在首次安装线程模块时自动沿用。

## 面板能力

| 页面 | 能力 |
| --- | --- |
| 总览 | 当前模式、模式列表、自动调频开关、CPU/GPU 实时频率、CPU 策略接管状态、系统调优开关、线程模块安装状态（已安装 / 未启用 / 未安装） |
| 频率与显示 | CPU / GPU 节点区间、刷新率档位与管理开关、恢复本次开机原始边界 |
| 应用 | 默认规则、熄屏规则、手动添加包名（`custom_games.list`）、内置游戏名单与手动添加的游戏（带「手动添加」标记，可移除） |
| 关于 | 版本、底栏玻璃质感（关闭 / 标准 / 超清）、机型与系统信息、运行日志、来源与许可、能力边界 |

模式切换、规则写入保持目标文件 inode 不变，写前留 `.bak`，写后逐字校验回读，失败回滚。

## CPU 策略与游戏帧率

- 不再依赖 `uperf` 的 inotify 决策；模式切换由 `control.sh` / `game_watch.sh` 显式调用 `cpu_policy.sh`。
- `game.list` 游戏默认 `fast`；三角洲行动与 CE 单独使用 `crazy`，v1.10 旧模板的 `* performance` 与旧 DFM `fast` 会在升级时迁移掉。
- 前台识别从每 2 秒两次 `dumpsys` 改为 top-app cpuset 扫描，降低轮询开销与小卡顿。
- 温控仍按温度分档限频，但 `fast/performance` 的起始温度延后到 84℃，`crazy` 使用更宽的 95/88/78/60% 曲线；模式切换和启动时丢弃旧基线，不会为了提高帧率关闭温控。
- v1.12 依据 K Pad 35m36s 记录调整：原日志中 94% 游戏时间被压在温控 2/3 档；仍需 `game_watch.log`、`thermal_guard.log`、`cpu_policy.log` 复核新曲线与 CPU7 写入。

## 命令行

```sh
sh /data/powercfg.sh balance
sh /data/adb/modules/nanhe_ovo/script/control.sh status
sh /data/adb/modules/nanhe_ovo/script/control.sh mode performance
sh /data/adb/modules/nanhe_ovo/script/control.sh rule com.example.game fast
sh /data/adb/modules/nanhe_ovo/script/control.sh rule com.example.game delete
sh /data/adb/modules/nanhe_ovo/script/control.sh freq cpu-policy0 300000 1800000
sh /data/adb/modules/nanhe_ovo/script/control.sh restore
sh /data/adb/modules/nanhe_ovo/script/control.sh auto on
sh /data/adb/modules/nanhe_ovo/script/control.sh auto off
sh /data/adb/modules/nanhe_ovo/script/control.sh tune off
sh /data/adb/modules/nanhe_ovo/script/control.sh thread on
sh /data/adb/modules/nanhe_ovo/script/control.sh thread off
sh /data/adb/modules/nanhe_ovo/script/control.sh threadrule com.example.game game
sh /data/adb/modules/nanhe_ovo/script/control.sh threadrule com.example.game delete
sh /data/adb/modules/nanhe_ovo/script/control.sh refresh 120 on
sh /data/adb/modules/nanhe_ovo/script/control.sh refresh_manage off
```

CPU 策略也可单独调用：

```sh
sh /data/adb/modules/nanhe_ovo/script/cpu_policy.sh apply fast
sh /data/adb/modules/nanhe_ovo/script/cpu_policy.sh status
```

自动调频决策探针（打印一次输入与目标档位）：

```sh
sh /data/adb/modules/nanhe_ovo/script/game_watch.sh probe
```

## 系统调优开关

默认开启，开机执行 `powercfg_once.sh` / `platform_special.sh` / `miui_migt.sh`（压平厂商调度、处理温控进程等）。关闭后仍会应用自研 CPU 策略，但不再改动厂商进程；改动下次开机生效。开关状态存于 `/data/adb/nanhe_ovo/tune_disabled`。

## 界面：Miuix 观感 + 液态玻璃底栏

- 浅灰底、纯白 28px 圆角卡片、绿色状态卡；其它卡片保持实色 Miuix 白卡，不铺玻璃；
- 底部导航栏为悬浮胶囊（离底边 16px，高 62px，宽 `min(430px, 100% - 28px)`），内置三档「玻璃质感」，在「关于」页切换并记在 `localStorage`（键 `nanhe-glass`），默认 **超清**：
  - **关闭**：实色 Miuix 胶囊，当前页浅蓝高亮；
  - **标准**：磨砂玻璃（暗色 `#3A3A42` 46% / 浅色 `#F7F7FA` 62%，模糊 14，对比 -0.4/+0.4，饱和度 1.8/1.9，边缘高光 0.32），选中项为实色胶囊滑块；
  - **超清**：全通透玻璃 + 色散（暗色 `#4A4A55` 14% / 浅色 `#FFFFFF` 8%，色散 2.4，亮度 1.12/1.05，饱和度 2.15/2.25，聚焦式边缘高光 0.5），静止时无滑块、选中项只换文字颜色；按下或横向拖动时出现抬起透镜胶囊（折射 -4.3、边缘色散 6.5、阴影 0.045、模糊 1.5），松手后跟随弹簧归位并可切换到对应页；
- 着色器与光学参数逐段移植自 `南何ovo-液态玻璃源码.zip` 的 prism_ui：`shaders/liquid_glass.frag`（圆角 SDF、bevel 折射、Vogel 圆盘磨砂 16/32/64 抽样、三通道色散、rim 高光带、暗线 `kLine=0.67`、`kLineCap=0.298`、`kEndShade=3.0` 等常量）、`navigation_dock.dart`（`_fourSpread` / `evenLayout` / `titledLayout` / `squeezeRooms` / `dockLayout` 的玻璃态几何）与 `app/prism_glass.dart` + `app/liquid_dock.dart`（三档参数与 `LiquidGlassStyle.lens`）；
- 实现方式：`webroot/glass.js` 用 WebGL1 跑三段 pass（全屏玻璃 FBO → 呈现 → 超清档抬起透镜），背景纹理为页面 DOM 经 `XMLSerializer` 序列化成 SVG `foreignObject` 快照再栅格化上传；弹簧用 Flutter `SpringDescription` 换算的刚度/阻尼做子步半隐式欧拉积分（400ms bounce 0.15）；
- 降级：WebGL 不可用、着色器编译失败或快照失败时自动回落到 CSS `backdrop-filter: blur() saturate()` 玻璃（`nav[data-glass-fallback=css]`），功能不受影响；
- 纯本地 HTML/CSS/JS，不引入外部资源；CSP `script-src 'self'`，所有脚本为外部文件。

## 线程调度（已拆为独立模块 `nanhe_ovo_thread`）

v1.14.0 起主模块不再内置 AppOptR 线程引擎：`bin/appopt/`、`appopt/appopt_*.conf`、`thread_skip.list`、`script/libthread.sh` / `libtopo.sh` / `thread_svc.sh` 以及 WebUI 的线程开关与线程预设全部迁到仓库 `thread-module/`（模块 id `nanhe_ovo_thread`，刷入包 `nanhe_ovo_thread-v1.0.0-202612171.zip`）。两边的配合只有两处：

- 线程模块的守护进程读取主模块写入的 `/sdcard/Android/yc/uperf/cur_powermode.txt`（缺失或非法时回退 `performance`），按同名五档生成并热载自己的 `active.conf`；
- 线程模块读取主模块的 `game.list` 与手动添加的 `custom_games.list` 作为应用名单（主模块缺失时用自己的副本）。

主模块「总览」只读取 `/data/adb/modules/nanhe_ovo_thread/module.prop|disable|remove` 显示「已安装 / 已安装（未启用）/ 未安装」，不做任何线程调度。线程模块的说明见 [`thread-module/README.md`](../thread-module/README.md)。

## 已知边界

- 只使用标准 `cpufreq` 节点；厂商 PPM / 私有温控仍可能覆盖，写失败会记入 `cpu_policy.log`，不会伪造成功。
- 没有功耗模型的 `template` 平台使用硬件峰值 60%–100% 的通用上限，效果不等同于专有配置。
- 手动频率写入可能被下一次模式切换覆盖；需要稳定值请结合模式选择。
- 自动调频阈值（70% 负载 / 88℃ / 95℃ / 灭屏 12 秒）为通用取值，未按机型逐份校准；不合适可在 WebUI 关闭自动调频并手动锁定档位。
- 与其它会改写 CPU 频率的模块同时安装仍可能互相覆盖；安装器只提示，不删除其它模块。
- 不关闭温控，不保证所有 GPU / DDR 节点可写。

## 目录

```
module/
├── module.prop
├── customize.sh
├── service.sh / post-fs-data.sh / uninstall.sh
├── cpu_profiles.tsv          构建期生成的每簇上限表
├── config/*.json             111 份 SoC 功耗模型与预设（安装后移除）
├── script/
│   ├── cpu_policy.sh         自研 CPU 策略层
│   ├── control.sh            WebUI 后端
│   ├── game_watch.sh         轻量前台检测 + 自动调频
│   ├── thermal_guard.sh      平滑温控闸门
│   └── gpu_profile.sh / ddr_profile.sh
├── bin/busybox/              便携 busybox
└── webroot/                  Miuix WebUI（style.css / core.js / app.js / glass.js）
```

## 许可

- 本项目代码：见 `LICENSE`（Apache-2.0）。
- Uperf-Game-Turbo 的配置数据与启动脚本骨架：Apache-2.0，声明见 `NOTICE`。
- AppOptR：GPL-3.0，随独立线程模块分发，许可证全文见 `thread-module/appopt/LICENSE-GPL3.txt`；主模块不再包含 AppOptR 二进制。
- busybox：GPL-2.0，声明见 `NOTICE`。

本项目为独立实现，与 Miuix、Xiaomi 无隶属或官方关系。
