# 南何ovo · 线程（nanhe_ovo_thread）

主模块「南何ovo」（`nanhe_ovo`）的**独立线程引擎包**。v1.14.0 起主模块不再内置 AppOptR 线程引擎，
需要线程调度时请把本模块与主模块一起刷入（先刷主模块，再刷本模块；都支持 KernelSU / Magisk / APatch）。

## 包含什么

| 路径 | 内容 |
|---|---|
| `bin/appopt/AppOpt`、`AppOpt-ebpf` | AppOptR 线程引擎（SutoLiu，GPL-3.0，上游 https://gitee.com/sutoliu/AppOptR） |
| `appopt/appopt_{powersave,balance,performance,fast,crazy}.conf` | 五档线程规则（与主模块性能模式同名） |
| `appopt/LICENSE-GPL3.txt` | AppOptR 的 GPL-3.0 许可证全文 |
| `thread_skip.list` | ACE 反作弊等需要跳过线程绑定的包名 |
| `script/libthread.sh` | 线程规则生成、拓扑展开、守护进程启停、WebUI 状态函数 |
| `script/libtopo.sh` | 本机 CPU 拓扑探测（簇数、各簇可用核、语义核展开） |
| `script/thread_svc.sh` | 开机守护：每 3 秒检查主模块当前模式并热载 `active.conf` |
| `script/control.sh` | WebUI 后端（status / apps / threadrules / thread on\|off / threadrule PKG PRESET） |
| `webroot/` | 内置 WebUI：线程总开关、运行状态、单应用线程预设（界面 / 游戏 / 后台 / 全核） |
| `service.sh`、`post-fs-data.sh`、`uninstall.sh`、`customize.sh` | 模块生命周期脚本 |

## 与主模块的关系

- **档位跟随性能模式**：守护进程读取主模块写入的 `/sdcard/Android/yc/uperf/cur_powermode.txt`，
  对应生成 `/data/adb/nanhe_ovo_thread/thread/active.conf`（模块档位 + 单应用规则），AppOptR 监听文件变化立即热载。
  主模块未安装或文件缺失时回退 `performance`。
- **游戏名单同步**：内置名单优先读主模块的 `game.list`，缺失时用本模块自带的副本；
  主模块 WebUI「应用」页手动添加的包名（`/sdcard/Android/yc/uperf/custom_games.list`）同样生效。
- **单应用线程规则**：保存在 `/data/adb/nanhe_ovo_thread/thread/user.conf`，与主模块互不影响；
  首次安装时会沿用旧版主模块留在 `/data/adb/nanhe_ovo/thread/user.conf` 的规则。
- **状态回显**：主模块 WebUI 读取本模块的 `module.prop` / `disable` / `remove`，总览显示「线程模块：已安装 / 未安装」。

## WebUI 命令契约（`sh script/control.sh`）

| 命令 | 输出 |
|---|---|
| `status` | `info<TAB>键<TAB>值`（version / thread / thread_manage / thread_profile / mode / main_module / main_module_version / engine）+ `ok<TAB>status` |
| `apps` | `包名<TAB>名称<TAB>game\|custom\|app`（未安装的手动添加包也会补在末尾） |
| `threadrules` | `user.conf` 原文（块头注释 `# nanhe_threadrule pkg=<包> preset=<预设>`） |
| `thread on\|off` | `ok<TAB>thread<TAB>on\|off` |
| `threadrule PKG PRESET` | preset ∈ `ui\|game\|bg\|full\|delete`；`ok<TAB>threadrule<TAB>pkg<TAB>preset[\tskipped]` |

## 已知限制

- 三角洲行动等 ACE 反作弊游戏会自动跳过 cpuset / 线程绑定（`thread_skip.list`），
  `threadrule` 返回 `skipped` 并在 stderr 说明原因，避免启动闪退。
- 线程引擎依赖 arm64-v8a 设备与主模块写入的性能模式；两簇（4+4 / 2+6）与单簇平台的语义核会按拓扑展开为确定掩码，
  展开为空集的档位按保护规则保持原样，不会写入空 cpuset。
- 卸载本模块只会停止线程守护进程并清理 `/data/adb/nanhe_ovo_thread`；主模块与主模块的单应用配置不受影响。

## 许可

本模块脚本与 WebUI 代码以仓库根目录 `LICENSE` 为准；AppOptR 二进制与规则语义来自 SutoLiu 的
AppOptR 项目（GPL-3.0），详见 `NOTICE` 与 `appopt/LICENSE-GPL3.txt`。