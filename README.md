# 南何ovo · 性能调度

Magisk / KernelSU / APatch 通用的 Android 性能调度模块。v1.11.0 起不再内置或启动 uperf 二进制：CPU 配置继续保存在 JSON 中，构建期生成 `cpu_profiles.tsv`，运行期由自研 `cpu_policy.sh` 优先写标准 cpufreq 节点，被厂商拒绝时走 MTK PPM 兜底。v1.14.0 起线程引擎 AppOptR 拆为仓库内独立模块 `thread-module/`（id `nanhe_ovo_thread`），需要线程调度时另刷它的 zip。

- 版本：`v1.14.0`（versionCode `202612171`）；独立线程模块 `nanhe_ovo_thread` `v1.0.0`（versionCode `202612171`）
- 模块 id：`nanhe_ovo`（主模块）/ `nanhe_ovo_thread`（线程模块）
- 刷入包：`nanhe_ovo-v1.14.0-202612171.zip`、`nanhe_ovo_thread-v1.0.0-202612171.zip`（见 Release 页）
- 要求：**arm64** 设备；需要支持模块 WebUI 的管理器与 Root

## v1.14.0 手动添加包名、线程拆为独立模块、液态玻璃底栏

- **手动添加包名**：WebUI「应用」页新增输入框（包名 + 可选显示名），写入 `/sdcard/Android/yc/uperf/custom_games.list`（保持 inode + `.bak`，写后回读校验），手动添加的游戏按游戏规则参与调度并可单独绑定性能模式，列表里带「手动添加」标记与「移除」按钮；总览与列表数量同步显示。内置名单已有的包名拒绝重复添加，`*` / `-` / 非法包名一律拒绝；卸载模块时备份该名单、重装时恢复。独立线程模块的 `apps` 也会把这些手动包名标成 `custom` 并补上未安装的条目。
- **线程引擎拆为独立模块**：`bin/appopt/`（AppOptR，GPL-3.0）、五档 `appopt_*.conf`、`thread_skip.list`、`script/libthread.sh` / `libtopo.sh` / `thread_svc.sh` 全部迁到 `thread-module/`；主模块 `service.sh` / `post-fs-data.sh` / `uninstall.sh` / `customize.sh` / `control.sh` / `game_watch.sh` 不再引用或拉起任何线程代码，WebUI 移除线程开关与线程预设，总览只显示线程模块「已安装 / 已安装（未启用）/ 未安装」。线程模块自带 `control.sh` 与独立 WebUI（线程总开关、运行状态、单应用线程预设：界面 / 游戏 / 后台 / 全核 / 不绑定），档位每 3 秒跟随主模块 `cur_powermode.txt`；首次安装自动沿用旧版主模块留下的 `/data/adb/nanhe_ovo/thread/user.conf`。构建同时产出 `nanhe_ovo_thread-v1.0.0-<BUILD>.zip`。
- **底栏液态玻璃重写**：按用户提供的 `南何ovo-液态玻璃源码.zip`（Flutter `prism_ui`）逐段移植：`glass.js` 以 WebGL1 三段 pass 实现 `liquid_glass.frag`（圆角 SDF、bevel 折射、Vogel 圆盘磨砂、三通道色散、聚焦/非聚焦 rim 高光、暗线与端部阴影），几何取 `navigation_dock.dart` 的玻璃态布局（bar 362×62、四格 85 / 中心 49/134/220/305），档位参数取 `app/prism_glass.dart` 与 `liquid_dock.dart`。三档「关闭 / 标准 / 超清」（默认超清，`localStorage` 键 `nanhe-glass`），在「关于」页切换；超清档按下 / 拖动时出现抬起透镜胶囊并可滑动切页，弹簧用 Flutter `SpringDescription` 换算后子步积分；背景纹理为页面 DOM 的 SVG `foreignObject` 快照；WebGL 不可用时自动降级为 CSS `backdrop-filter` 玻璃。
- **测试与门禁**：`tests/shell/thread-tests.sh` 新增独立线程模块全量后端 / 拓扑 / ACE / 保核 / 安装器测试（198 项）；主 `run-tests.sh` 改为「主模块不得携带线程引擎」门禁 + 手动添加包名 / 线程模块状态 / 玻璃 WebUI 静态断言；`tests/core.test.cjs` 覆盖主模块与线程模块两份 `core.js`；`tools/build.py` 产出三包并校验线程拆分门禁。

## v1.13.1 切档不再依赖策略配置、185Hz 与游戏名单扩充

针对「WebUI 点档全部被后端拒绝」：v1.13.0 的 `control.sh` 用 `uperf.json` 的 `presets` 作为切档门禁，配置缺失或被其它模块改坏（非严格 JSON、无 root 级 `presets`、带 BOM）时，`info modes` 为空、前端回退硬编码五档，后端却把每一次切档都拒掉，表现为「点不动」。

- **门禁改为内置五档 ∪ 本地 presets**：真正驱动调度的是 `cpu_profiles.tsv` 与各 profile 脚本，配置只是数据；内置五档始终放行，非法模式名仍被拒绝。
- **状态与提示**：`status` 新增 `info config_state`（`ok` / `missing` / `invalid`），WebUI 首页在配置异常时给出提示，运行状态显示策略配置路径与状态，不再静默回退。
- **开机自愈**：安装时在 `/data/adb/nanhe_ovo/uperf.json` 留一份已知良好的副本；开机登录就绪后 `initsvc.sh` 校验 `/sdcard/Android/yc/uperf/uperf.json`，缺失或不可解析就用副本重建。
- **185Hz 修复**：刷新率候选与受支持档位不再用硬编码白名单求交集，改为「设备声明即受支持」（UI 档位为兜底候选 ∪ 设备声明）；整数写入回读不符时补写一次浮点（`185.0`），写成功后若 SurfaceFlinger 仍报旧值则记告警。
- **游戏名单扩充**：`game.list` 从 48 款扩到 94 款，新增腾讯（无畏契约：源能行动、元梦之星、DNF 手游、逆战：未来、星之破晓、合金弹头：觉醒、宝可梦大集结、天涯明月刀）、网易（荒野行动、决战平安京、燕云十六声、率土之滨、梦幻西游手游、萤火突击、暗黑不朽）、叠纸/鹰角（无限暖暖、恋与深空、终末地）、米哈游/库洛国际服、悠星/Nexon/B站、巨人/莉莉丝/心动/灵犀及暴雪/EA/Krafton 系等；包名均按应用商店与官网联网核对，未核实的一律不写。五档线程规则与分应用规则同步补齐（ACE 游戏仍整包跳过）。
- **可复现**：`python3 tools/sync_game_rules.py` 按 `game.list` 幂等同步五档 `appopt_*.conf` 与 `perapp_powermode.txt`，`--check` 只报告缺口。

## v1.13.0 自动调频、防掉档与线程覆盖

针对「玩着玩着自动掉回省电/均衡」：旧版只要前台不是游戏就回 `balance`、灭屏立刻 `powersave`，亮度节点瞬时读 0 或切到桌面就会把手动档位顶掉。本版把档位决策改成每一拍重算，并新增默认开启的自动调频。

- **自动调频（默认开启，基线性能档）**：亮屏非游戏默认 `performance`；CPU 负载连续两拍 ≥70% 升 `fast`；≥88℃ 封顶 `performance`，≥95℃ 降 `balance`；确认灭屏 12 秒后才 `powersave`。
- **不再被顶档**：每一拍都重算目标档位并与当前档位比对，不一致就应用；两次自动切换之间至少隔两拍，避免阈值附近抖动。
- **灭屏防误判**：灭屏需连续 3 次采样（12 秒）才切省电，亮度节点瞬时为 0 不再误判。
- **手动选档即锁定**：WebUI 点选模式会写 `manual_mode` 并关闭自动调频，非游戏前台保持手动档；开关可在首页重新打开。
- **兜底统一为性能档**：`cpu_policy` / `thermal_guard` / `initsvc` / `thread_svc` / `libthread` 在模式文件缺失或写坏时回退 `performance`，不再回退 `balance`。
- **线程覆盖补全**：`game.list` 全部游戏在五档线程规则里都有落位（Unity/UE 通用线程名 + binder 隔离），ACE 反作弊游戏仍整包跳过。
- **诊断**：`sh /data/adb/modules/nanhe_ovo/script/game_watch.sh probe` 打印一次决策输入与目标档位。

## v1.12.0 性能优先温控修复

REDMI K Pad / 天玑 9400 的 35m36s《三角洲行动》记录里，游戏内约 94% 的时间被 `thermal_guard` 压在 2/3 档；per-app 规则又把三角洲固定成 `fast`，用户选择的 `crazy` 实际没有进游戏；CPU7 上限还出现偶发写入失败。本版按性能优先重做温控与 CPU 上限链路。

- **温控阈值延后**：`fast/performance` 从 74/79/84/88℃ 改为 84/88/92/95℃，档位上限从 85/70/55/40% 改为 90/80/70/55%；`crazy` 单独使用 84/88/92/95℃ 与 95/88/78/60%，给超频模式更宽的稳态区间。
- **温控上限只降不升**：每档目标取 `min(硬件峰值×百分比, 当前模式基线)`；`fast` 基线低于 90% 时，1/2 档不会把已压好的上限反向抬回。
- **模式切换基线**：切换模式时丢弃旧 `thermal_base`，留一个 tick 给 `cpu_policy` 写完新上限；启动时不再恢复上次遗留基线，避免覆盖当前模式。
- **CPU7 写入兜底**：标准 `scaling_max_freq` 被拒绝后自动尝试 MTK PPM / `cpufreq_limits`，用 `boost_ppm` 记录并在下一次模式应用前释放；写节点前 `chmod 0666`，模式应用加 mkdir 并发锁。
- **三角洲默认 Crazy**：`com.tencent.tmgp.dfm` 与 `.ce` 从 `fast` 改为 `crazy`；升级时旧 DFM fast 规则自动迁移，自定义包保留。

## 这一版做了什么

- **去除内嵌 Uperf**：删除 `bin/uperf` 与 `libuperf.sh`；`uperf.json` / `perapp_powermode.txt` 只作为配置数据保留，不再依赖 uperf 进程。
- **自研表驱动 CPU 策略**：`tools/gen_cpu_profiles.py` 从 111 份 SoC 配置的 `powerModel` 与模式功率墙生成每簇上限表；`cpu_policy.sh` 选择不超过目标值的最高真实 OPP，优先写 `scaling_max_freq`，失败走 MTK PPM。`crazy` 的 0 表示运行期取 `cpuinfo_max_freq`。
- **轻量前台调度**：`game_watch.sh` 每 4 秒扫 top-app cpuset 的 `/proc/<pid>/cmdline`，游戏进前台按 per-app 规则切模式（三角洲 `crazy`，其余默认 `fast`）；非游戏前台由自动调频接管（默认 `performance`），确认灭屏才 `powersave`；不再每 2 秒跑两次 `dumpsys`。
- **分应用规则迁移**：覆盖升级时把旧版 `* performance` 模板合并为新模板（94 款游戏 `fast`、三角洲与 CE `crazy`、`- powersave`、`* balance`），保留自定义包名。
- **温控基线重置**：模式切换时丢弃上一模式的旧上限，启动时重新应用当前模式，避免 `fast` 被旧基线夹住。
- **WebUI**：底栏改为离底边 16px 的实色 Miuix 悬浮胶囊，当前页浅蓝高亮；移除液态玻璃、背景模糊、折射/色散/镜片滑动。页面纯本地，不联网。

完整说明见 [`module/README.md`](module/README.md) 与 [`thread-module/README.md`](thread-module/README.md)，版本记录见 [`docs/CHANGELOG.md`](docs/CHANGELOG.md)，短公告见 [`docs/更新公告-v1.14.0.md`](docs/更新公告-v1.14.0.md)。

## 安装

1. 在管理器里刷入 `dist/nanhe_ovo-v1.14.0-202612171.zip`；需要线程调度时再刷 `dist/nanhe_ovo_thread-v1.0.0-202612171.zip`。
2. 重启。
3. KernelSU / APatch → 模块 → 南何ovo → 打开 WebUI；Magisk 可用 KsuWebUIStandalone 打开 `/data/adb/modules/nanhe_ovo/webroot/index.html`。线程模块在「南何ovo · 线程」卡片上打开自己的 WebUI。

升级用户会备份旧 `uperf.json`，并迁移旧版分应用规则；首次进入建议查看总览页的 CPU 策略接管状态与运行日志。

## 仓库结构

```
module/                模块本体（打包内容）
├── cpu_profiles.tsv   构建期生成的每簇上限表
├── config/*.json      111 份 SoC 功耗模型与预设
├── script/            cpu_policy / control / game_watch / thermal_guard 等
├── webroot/           Miuix WebUI（core.js / app.js / glass.js / style.css）
└── README.md          模块使用与边界说明
thread-module/         独立线程模块 nanhe_ovo_thread（AppOptR、五档线程规则、独立 WebUI）
tools/                 构建、配置生成与校验脚本
tests/                 shell / core / 渲染回归
docs/                  更新日志与公告
dist/                  构建产物（本地生成，不随源码提交）
```

## 构建与测试

```sh
python3 tools/gen_cpu_profiles.py
bash tests/shell/run-tests.sh
bash tests/shell/thread-tests.sh
node tests/core.test.cjs
python3 tools/build.py
```

`tools/build.py` 会在打包前重生成 CPU 表，并校验：表存在且模式完整、每份有 `powerModel` 的配置都有对应行、模块内不再含 `bin/uperf` 或 `libuperf.sh`；主模块禁止携带线程引擎（AppOpt 二进制、`appopt/`、`libthread.sh` / `libtopo.sh` / `thread_svc.sh`、`thread_skip.list`）；`thread-module/` 必须含 AppOpt 二进制、五档非空线程配置、跳过名单且 `game.list` 与主模块字节一致；产出 `nanhe_ovo-v1.14.0-202612171.zip`、`nanhe_ovo_thread-v1.0.0-202612171.zip`、`nanhe_ovo-src-v1.14.0.zip` 三个包。

## 边界

- 只使用标准 `cpufreq` 节点；厂商 PPM / 私有温控仍可能覆盖，写失败会记录到 `cpu_policy.log`，不会伪造成功。
- `template` 无功耗模型时使用硬件峰值 60%–100% 的通用上限，效果不等同于专有配置。
- 手动频率写入可能被下一次模式切换覆盖；需要稳定值请结合模式选择。
- 不关闭温控，不保证所有 GPU / DDR 节点可写。
- v1.12 的性能优先曲线依据 K Pad 35m36s 记录调整；仍需真机 `game_watch.log` / `thermal_guard.log` / `cpu_policy.log` 复核 84℃ 以上的档位与 CPU7 写入。
- 自动调频的阈值（70% 负载 / 88℃ / 95℃）是通用取值，未按机型逐份校准；如某机型偏激进或偏保守，可在 WebUI 关闭自动调频并手动锁定档位。

## 许可

- 本项目代码：Apache-2.0，见 `LICENSE`。
- Uperf-Game-Turbo 的配置数据与启动脚本骨架：Apache-2.0，声明见 `NOTICE`；当前包不再包含 uperf 可执行文件。
- AppOptR：GPL-3.0，见 `thread-module/appopt/LICENSE-GPL3.txt`（随独立线程模块分发）。
- busybox：GPL-2.0，声明见 `NOTICE`。

本项目为独立实现，与 Miuix、Xiaomi 无隶属或官方关系。
