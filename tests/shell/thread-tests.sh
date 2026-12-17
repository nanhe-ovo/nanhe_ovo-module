#!/usr/bin/env bash
# 南何ovo · 线程（nanhe_ovo_thread）独立模块的 POSIX 验证。
# 与主模块 tests/shell/run-tests.sh 同套做法：把 thread-module/ 的脚本复制到临时根目录，
# 只替换固定绝对路径前缀，用 PATH 兜底桩替换 Android 专有命令（getprop / id / stat / pidof / pm）。
set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
TM="$ROOT/thread-module"
MAIN="$ROOT/module"
WORK=$(mktemp -d)
SH=$(command -v dash 2>/dev/null || command -v sh)
REAL_STAT=$(command -v stat)
REAL_SLEEP=$(command -v sleep)
HOST_PATH="$PATH"
F=0

ok()   { printf 'PASS %s\n' "$1"; }
bad()  { printf 'FAIL %s\n' "$1"; F=1; }
skip() { printf 'SKIP %s\n' "$1"; }
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1（期望 [$2]，实际 [$3]）"; fi; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1（输出未包含 [$3]，实际 [$2]）" ;; esac; }
hasnt(){ case "$2" in *"$3"*) bad "$1（输出意外包含 [$3]）" ;; *) ok "$1" ;; esac; }

cleanup_all() { rm -rf "$WORK"; }
WATCH_PID=
cleanup_watch() { [ -n "$WATCH_PID" ] && kill "$WATCH_PID" 2>/dev/null; WATCH_PID=; }
# KEEP_WORK=1 保留临时目录便于排查
if [ "${KEEP_WORK:-0}" = 1 ]; then trap 'cleanup_watch' 0; else trap 'cleanup_watch; cleanup_all' 0; fi

########################################
# 1. 语法与静态门禁
########################################
printf '\n== 语法检查（%s）==\n' "$SH"
SYNTAX_FAIL=0
while IFS= read -r f; do
    if ! "$SH" -n "$f" 2>"$WORK/syntax.err"; then
        bad "语法 ${f#$ROOT/}：$(cat "$WORK/syntax.err")"; SYNTAX_FAIL=1
    fi
done < <(find "$TM" \( -name '*.sh' -o -name 'customize.sh' -o -name 'service.sh' -o -name 'post-fs-data.sh' -o -name 'uninstall.sh' \) | sort)
[ "$SYNTAX_FAIL" = 0 ] && ok "线程模块全部 shell 脚本语法通过"

CSS_BAL=$(python3 - "$TM/webroot/style.css" <<'PY'
import re, sys
s = open(sys.argv[1], encoding='utf-8').read()
s = re.sub(r'/\*.*?\*/', '', s, flags=re.S)
s = re.sub(r'"(?:[^"\\]|\\.)*"', '""', s)
s = re.sub(r"'(?:[^'\\]|\\.)*'", "''", s)
left, right = s.count('{'), s.count('}')
print('balanced' if left == right else f'{left}/{right}')
PY
)
eq "线程 WebUI style.css 花括号闭合" balanced "$CSS_BAL"

for f in customize.sh service.sh post-fs-data.sh uninstall.sh script/control.sh script/libthread.sh script/thread_svc.sh script/libtopo.sh; do
    [ -x "$TM/$f" ] || bad "缺少可执行位：$f"
done
ok "线程模块脚本具备可执行位"

printf '\n== 静态门禁（AppOptR GPL-3.0 与模块结构）==\n'
[ -s "$TM/bin/appopt/AppOpt" ] && ok "AppOpt 二进制已随线程模块分发" || bad "缺少 AppOpt 二进制"
[ -s "$TM/bin/appopt/AppOpt-ebpf" ] && ok "AppOpt-ebpf 已随线程模块分发" || bad "缺少 AppOpt-ebpf"
[ -s "$TM/appopt/LICENSE-GPL3.txt" ] && ok "GPL-3.0 许可证随包分发" || bad "缺少 GPL-3.0 许可证"
for p in powersave balance performance fast crazy; do
    [ -s "$TM/appopt/appopt_$p.conf" ] && ok "五档规则 $p 存在" || bad "缺少 appopt_$p.conf"
done
eq "module.prop id 为 nanhe_ovo_thread" "nanhe_ovo_thread" "$(awk -F '=' '$1=="id"{print $2;exit}' "$TM/module.prop")"
eq "module.prop version 为 v1.0.0" "v1.0.0" "$(awk -F '=' '$1=="version"{print $2;exit}' "$TM/module.prop")"
hasnt "module.prop 不带 updateJson（独立包不走主模块更新清单）" "$(cat "$TM/module.prop")" 'updateJson'
has "service.sh 拉起线程服务" "$(cat "$TM/service.sh")" "thread_svc.sh"
has "thread_svc 兜底性能档" "$(cat "$TM/script/thread_svc.sh")" 'printf performance'
has "thread_svc 跟随主模块模式文件" "$(cat "$TM/script/thread_svc.sh")" 'cur_powermode.txt'
has "libthread 兜底性能档" "$(cat "$TM/script/libthread.sh")" 'TG_MODE=performance'
has "uninstall.sh 清理线程引擎" "$(cat "$TM/uninstall.sh")" "/dev/cpuset/nanhe_opt"
has "uninstall.sh 只清理线程模块运行时" "$(cat "$TM/uninstall.sh")" "rm -rf /data/adb/nanhe_ovo_thread"
hasnt "uninstall.sh 不触碰主模块运行时" "$(cat "$TM/uninstall.sh")" "rm -rf /data/adb/nanhe_ovo/"
has "NOTICE 标注 AppOptR 出处" "$(cat "$TM/NOTICE")" "gitee.com/sutoliu/AppOptR"
has "customize.sh 校验 AppOpt 可执行" "$(cat "$TM/customize.sh")" '"$MODPATH/bin/appopt/AppOpt" -v'
has "customize.sh 校验五档规则" "$(cat "$TM/customize.sh")" 'appopt/appopt_$p.conf'
has "customize.sh 校验 libtopo" "$(cat "$TM/customize.sh")" 'script/libtopo.sh'
has "customize.sh 沿用旧版 user.conf" "$(cat "$TM/customize.sh")" '/data/adb/nanhe_ovo/thread/user.conf'
has "customize.sh 提示主模块未装" "$(cat "$TM/customize.sh")" '未检测到主模块'
[ -f "$TM/META-INF/com/google/android/update-binary" ] && [ -f "$TM/META-INF/com/google/android/updater-script" ] && ok "META-INF 安装器齐备" || bad "缺少 META-INF 安装器"
[ -s "$TM/README.md" ] && ok "线程模块 README 存在" || bad "缺少 thread-module/README.md"
eq "线程模块 game.list 与主模块同步" "same" "$(cmp -s "$TM/game.list" "$MAIN/game.list" && echo same || echo diff)"
has "ACE 跳过名单随线程模块分发" "$(cat "$TM/thread_skip.list")" "com.tencent.tmgp.dfm"

# 五档线程规则覆盖全部内置游戏且不含 ACE 名单（v1.13.0 起）
GAME_COV=$(python3 - "$TM" "$MAIN" <<'PY'
import re, sys, pathlib
tm = pathlib.Path(sys.argv[1]); main = pathlib.Path(sys.argv[2])
games = [l.split('\t')[0].strip() for l in open(main / 'game.list', encoding='utf-8')
         if l.strip() and not l.lstrip().startswith('#')]
skip = {l.split('#')[0].strip() for l in open(tm / 'thread_skip.list', encoding='utf-8')
        if l.split('#')[0].strip()}
bad = []
for mode in ['powersave', 'balance', 'performance', 'fast', 'crazy']:
    text = (tm / 'appopt' / f'appopt_{mode}.conf').read_text(encoding='utf-8')
    pkgs = set(re.findall(r'^([A-Za-z0-9_.]+)=e-core,p-core \{', text, flags=re.M))
    miss = [g for g in games if g not in pkgs and g not in skip]
    leak = [g for g in skip if g in pkgs]
    if miss or leak:
        bad.append((mode, miss, leak))
print('ok' if not bad else bad)
PY
)
eq "五档线程规则覆盖全部内置游戏且不含 ACE 名单" "ok" "$GAME_COV"
has "补充块含 binder 隔离" "$(cat "$TM/appopt/appopt_fast.conf")" 'binder*=e-core'
has "补充块含 UE 渲染线程" "$(cat "$TM/appopt/appopt_fast.conf")" 'RHIThread='

printf '\n== WebUI 静态门禁 ==\n'
WEB="$TM/webroot"
for f in index.html style.css core.js app.js; do
    [ -s "$WEB/$f" ] && ok "线程 WebUI 含 $f" || bad "缺少线程 WebUI $f"
done
has "WebUI CSP 禁止外链脚本" "$(cat "$WEB/index.html")" "script-src 'self'"
has "WebUI 引入 core.js→app.js" "$(awk '/core.js/{a=NR} /app.js/{b=NR} END{print (a && b && a < b) ? "ok" : "bad"}' "$WEB/index.html")" "ok"
has "WebUI 含线程总开关" "$(cat "$WEB/index.html")" 'id="thread-switch"'
has "WebUI 含应用列表容器" "$(cat "$WEB/index.html")" 'id="app-list"'
has "core.js 指向线程模块 control.sh" "$(cat "$WEB/core.js")" '/data/adb/modules/nanhe_ovo_thread/script/control.sh'
for cmd in 'thread on' 'thread off' threadrule threadrules; do :; done
has "core.js 构造 thread on/off" "$(cat "$WEB/core.js")" "if (action === 'thread' && args.length === 1)"
has "core.js 构造 threadrule" "$(cat "$WEB/core.js")" "if (action === 'threadrule' && args.length === 2)"
has "app.js 调用 thread 开关" "$(cat "$WEB/app.js")" "'thread', [next ? 'on' : 'off']"
has "app.js 调用 threadrule 保存" "$(cat "$WEB/app.js")" "'threadrule', [pkg, select.value]"
has "app.js 展示 ACE 跳过提示" "$(cat "$WEB/app.js")" "ACE 反作弊"
has "WebUI 展示 GPL-3.0 声明" "$(cat "$WEB/index.html")" "GPL-3.0"
hasnt "线程 WebUI 不含主模块调频命令" "$(cat "$WEB/core.js")" "action === 'mode'"
if command -v node >/dev/null 2>&1; then
    if node --check "$WEB/core.js" 2>"$WORK/core.err"; then ok "线程 core.js 语法通过"; else bad "线程 core.js 语法错误：$(cat "$WORK/core.err")"; fi
    if node --check "$WEB/app.js" 2>"$WORK/app.err"; then ok "线程 app.js 语法通过"; else bad "线程 app.js 语法错误：$(cat "$WORK/app.err")"; fi
else
    skip "未找到 node，跳过线程 WebUI 语法检查"
fi

########################################
# 2. 运行时夹具
########################################
printf '\n== 构造线程模块夹具 ==\n'
D="$WORK/fake"
make_fixture() {
    rm -rf "$D"; mkdir -p "$D/bin"
    MODT="$D/data/adb/modules/nanhe_ovo_thread"
    MAINM="$D/data/adb/modules/nanhe_ovo"
    mkdir -p "$MODT/script" "$MODT/bin/appopt" "$MODT/appopt" "$MAINM" "$D/sdcard/Android/yc/uperf"
    cp "$TM/module.prop" "$MODT/module.prop"
    cp "$TM/thread_skip.list" "$MODT/thread_skip.list"
    cp "$TM/game.list" "$MODT/game.list"
    cp "$TM"/appopt/appopt_*.conf "$TM/appopt/LICENSE-GPL3.txt" "$MODT/appopt/"
    printf 'id=nanhe_ovo\nversion=v1.14.0\n' > "$MAINM/module.prop"
    cp "$MAIN/game.list" "$MAINM/game.list"
    printf '%s\n' balance > "$D/sdcard/Android/yc/uperf/cur_powermode.txt"
    printf '%s\n' aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee > "$D/boot_id"
    # AppOpt 桩：记录参数、把 running 标记落盘（真机二进制不能在宿主机上执行）
    printf '#!/bin/sh\necho "$@" > "%s/appopt.invoked"\n: > "%s/appopt.running"\nexit 0\n' "$D" "$D" > "$MODT/bin/appopt/AppOpt"
    cp "$MODT/bin/appopt/AppOpt" "$MODT/bin/appopt/AppOpt-ebpf"
    chmod +x "$MODT/bin/appopt/"*
    # 脚本副本：只替换固定路径前缀
    for f in libthread.sh libtopo.sh thread_svc.sh control.sh; do
        # 先用占位符替换根前缀，最后一次性还原，避免 /data/adb/nanhe_ovo 再次命中已替换出的 $D 路径
        sed -e "s#/proc/sys/kernel/random/boot_id#@D@/boot_id#g" \
            -e "s#/data/adb#@D@/data/adb#g" \
            -e "s#/sdcard#@D@/sdcard#g" \
            -e "s#/sys/#@D@/sys/#g" \
            -e "s#^PATH=/system/bin:/system/xbin#PATH=$D/bin:$HOST_PATH#" \
            -e "s#@D@#$D#g" \
            "$TM/script/$f" > "$MODT/script/$f"
        chmod +x "$MODT/script/$f"
    done
    cp "$MODT/script/control.sh" "$D/control.sh"; chmod +x "$D/control.sh"
    grep -q "PATH=$D/bin:$HOST_PATH" "$D/control.sh" || bad "control.sh PATH 行未被替换"
    grep -q "sys/kernel/random/boot_id" "$D/control.sh" && bad "boot_id 路径未被完整替换"
    # 拓扑夹具：4+4 双簇（0-3 @1.8GHz / 4-7 @2.8GHz）
    mkdir -p "$D/sys/devices/system/cpu/cpufreq/policy0" "$D/sys/devices/system/cpu/cpufreq/policy4"
    printf '%s\n' '0 1 2 3' > "$D/sys/devices/system/cpu/cpufreq/policy0/related_cpus"
    printf '%s\n' 1800000 > "$D/sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq"
    printf '%s\n' '4 5 6 7' > "$D/sys/devices/system/cpu/cpufreq/policy4/related_cpus"
    printf '%s\n' 2800000 > "$D/sys/devices/system/cpu/cpufreq/policy4/cpuinfo_max_freq"
    printf '%s\n' '0-7' > "$D/sys/devices/system/cpu/present"
    # crazy 档保核夹具
    mkdir -p "$D/sys/devices/system/cpu/cpu0/core_ctl"
    printf '%s\n' 4 > "$D/sys/devices/system/cpu/cpu0/core_ctl/min_cpus"
    printf '%s\n' 6 > "$D/sys/devices/system/cpu/cpu0/core_ctl/max_cpus"
    # 命令桩
    printf '#!/bin/sh\necho 0\n' > "$D/bin/id"
    printf '#!/bin/sh\nif [ "$1" = "-c" ] && [ "$2" = "%%u" ]; then echo 0; exit 0; fi\nexec %s "$@"\n' "$REAL_STAT" > "$D/bin/stat"
    printf '#!/bin/sh\nif [ "$1" = AppOpt ] && [ -f "%s/appopt.running" ]; then echo 7777; exit 0; fi\nexit 1\n' "$D" > "$D/bin/pidof"
    printf '#!/bin/sh\nprintf "package:com.android.settings\\npackage:com.tencent.tmgp.sgame\\npackage:com.example.game\\njunk\\npackage:\\npackage:com.example.reader\\n"\n' > "$D/bin/pm"
    printf '#!/bin/sh\ncase "$1" in\n sys.boot_completed) echo 1 ;;\n ro.product.cpu.abi) echo arm64-v8a ;;\n *) echo "" ;;\nesac\n' > "$D/bin/getprop"
    printf '#!/bin/sh\n%s 0.05\nexit 0\n' "$REAL_SLEEP" > "$D/bin/sleep"
    printf '#!/bin/sh\necho 6.6.118-android15-test\n' > "$D/bin/uname"
    chmod +x "$D/bin/"*
}
make_fixture
PATH="$D/bin:$PATH"; export PATH
MODT="$D/data/adb/modules/nanhe_ovo_thread"
MAINM="$D/data/adb/modules/nanhe_ovo"
CTL="$D/control.sh"
UP="$D/sdcard/Android/yc/uperf"
RR="$D/data/adb/nanhe_ovo_thread"
THR="$RR/thread"
run_ctl() { OUT=$("$SH" "$CTL" "$@" 2>"$D/last.err"); RC=$?; ERR=$(cat "$D/last.err"); }
field() { printf '%s\n' "$OUT" | awk -F'\t' -v k="$2" -v f="$1" '$1=="info" && $2==k {print $3}'; }

printf '\n== status 基础字段 ==\n'
run_ctl status
eq "status 退出码 0" "$RC" 0
eq "版本来自 module.prop" "v1.0.0" "$(field info version)"
eq "线程默认未运行" "未运行" "$(field info thread)"
eq "线程开关默认 on" "on" "$(field info thread_manage)"
eq "未生成档位前 thread_profile 为 none" "none" "$(field info thread_profile)"
eq "跟随主模块当前模式" "balance" "$(field info mode)"
eq "主模块已安装" "已安装" "$(field info main_module)"
eq "主模块版本来自主模块 module.prop" "v1.14.0" "$(field info main_module_version)"
eq "引擎为 AppOptR" "AppOptR" "$(field info engine)"
has "结尾 ok status" "$OUT" "$(printf 'ok\tstatus')"
has "运行目录为 0700" "$(stat -c %a "$RR")" "700"

printf '\n== 线程开关与档位跟随 ==\n'
rm -f "$D/appopt.invoked"
run_ctl thread on
eq "开启线程引擎退出 0" "$RC" 0
eq "开启返回 ok" "ok	thread	on" "$OUT"
eq "开启后无禁用标记" "no" "$([ -f "$RR/thread_disabled" ] && echo yes || echo no)"
eq "active.conf 已生成" "yes" "$([ -f "$THR/active.conf" ] && echo yes || echo no)"
eq "档位记录为当前模式" "balance" "$(cat "$THR/profile.txt")"
has "档位规则并入 active.conf" "$(cat "$THR/active.conf")" "surfaceflinger=0-3,4-7"
hasnt "active.conf 不残留语义核名 hp-core" "$(cat "$THR/active.conf")" "=hp-core"
hasnt "active.conf 不残留 e-core" "$(cat "$THR/active.conf")" "=e-core"
hasnt "active.conf 不残留 hp2-core" "$(cat "$THR/active.conf")" "=hp2-core"
has "AppOpt 已被拉起" "$(cat "$D/appopt.invoked" 2>/dev/null)" "-b nanhe_opt"
has "AppOpt 参数指向 active.conf" "$(cat "$D/appopt.invoked" 2>/dev/null)" "-c $THR/active.conf"
has "AppOpt 带 -s 2 参数" "$(cat "$D/appopt.invoked" 2>/dev/null)" "-s 2"
run_ctl status
eq "AppOpt 在跑时状态为运行中" "运行中" "$(field info thread)"
eq "档位随当前模式 balance" "balance" "$(field info thread_profile)"
printf '%s\n' fast > "$UP/cur_powermode.txt"
rm -f "$D/appopt.running"
run_ctl thread on
eq "切到 fast 后重新开启退出 0" "$RC" 0
has "fast 主线程展开为双大核" "$(cat "$THR/active.conf")" "UnityMain=6-7"
has "fast 渲染线程展开为双大核" "$(cat "$THR/active.conf")" "RenderThread*=6-7"
eq "档位记录跟随 fast" "fast" "$(cat "$THR/profile.txt")"
run_ctl status
eq "status 上报 fast" "fast" "$(field info thread_profile)"
printf '%s\n' crazy > "$UP/cur_powermode.txt"
run_ctl thread on
has "crazy 档渲染线程固定大核" "$(cat "$THR/active.conf")" "RenderThread*=7"
run_ctl status
eq "status 上报 crazy" "crazy" "$(field info thread_profile)"
printf '%s\n' garbage > "$UP/cur_powermode.txt"
run_ctl thread on
eq "异常模式文件回退 performance" "performance" "$(cat "$THR/profile.txt")"
printf '%s\n' balance > "$UP/cur_powermode.txt"
run_ctl thread on
eq "切回 balance" "balance" "$(cat "$THR/profile.txt")"
run_ctl thread maybe
[ "$RC" != 0 ] && ok "非法线程开关参数被拒绝" || bad "非法参数被接受"
run_ctl thread
[ "$RC" != 0 ] && ok "缺少线程开关参数被拒绝" || bad "缺参数被接受"

printf '\n== 线程规则（单应用绑定）==\n'
run_ctl threadrule com.example.game game
eq "绑定游戏预设退出 0" "$RC" 0
eq "绑定返回 ok" "ok	threadrule	com.example.game	game" "$OUT"
has "块头标记已写入" "$(cat "$THR/user.conf")" "# nanhe_threadrule pkg=com.example.game preset=game"
has "游戏主线程落在最高频核" "$(cat "$THR/user.conf")" "UnityMain=6-7"
has "渲染线程落在大簇" "$(cat "$THR/user.conf")" "RenderThread*=4-7"
has "worker 线程跨低簇与大簇" "$(cat "$THR/user.conf")" "Thread-*=0-3,4-7"
hasnt "user.conf 不残留语义核名" "$(cat "$THR/user.conf")" "hp-core"
eq "游戏预设无空掩码" "no" "$(grep -q '={\|= *{\|=$' "$THR/user.conf" && echo yes || echo no)"
has "规则已并入 active.conf" "$(cat "$THR/active.conf")" "nanhe_threadrule pkg=com.example.game"
run_ctl threadrules
eq "threadrules 退出 0" "$RC" 0
has "threadrules 返回块头" "$OUT" "# nanhe_threadrule pkg=com.example.game preset=game"
# 多游戏共存：绑定第二个游戏不能把第一个覆盖掉（v1.9.3 回归）
run_ctl threadrule com.example.reader ui
eq "第二个包绑定 ui 退出 0" "$RC" 0
has "第一个包规则保留" "$(cat "$THR/user.conf")" "nanhe_threadrule pkg=com.example.game preset=game"
has "第二个包规则写入" "$(cat "$THR/user.conf")" "nanhe_threadrule pkg=com.example.reader preset=ui"
has "ui 预设渲染线程上大核" "$(cat "$THR/user.conf")" "RenderThread=4-7"
eq "两个包各有一个块头" "2" "$(grep -c '^# nanhe_threadrule pkg=' "$THR/user.conf")"
run_ctl threadrule com.example.game ui
eq "同一包更新预设" "1" "$(grep -c 'nanhe_threadrule pkg=com.example.game' "$THR/user.conf")"
has "预设已更新为 ui" "$(cat "$THR/user.conf")" "preset=ui"
run_ctl threadrule com.example.game bg
has "bg 预设整包压小核" "$(cat "$THR/user.conf")" "com.example.game=0-3"
run_ctl threadrule com.example.game full
has "full 预设放开全部核心" "$(cat "$THR/user.conf")" "com.example.game=0-7"
run_ctl threadrule com.example.game delete
eq "解除绑定退出 0" "$RC" 0
hasnt "块头已删除" "$(cat "$THR/user.conf")" "com.example.game"
hasnt "active.conf 同步删除" "$(cat "$THR/active.conf")" "nanhe_threadrule pkg=com.example.game"
has "其它包规则不受影响" "$(cat "$THR/user.conf")" "com.example.reader"
run_ctl threadrule 'bad pkg' game
[ "$RC" != 0 ] && ok "非法包名被拒绝" || bad "非法包名被接受"
run_ctl threadrule com.example.game turbo
[ "$RC" != 0 ] && ok "非法预设被拒绝" || bad "非法预设被接受"
run_ctl threadrule '*' game
[ "$RC" != 0 ] && ok "拒绝 * 选择器" || bad "接受了 * 选择器"
run_ctl threadrule '-' delete
[ "$RC" != 0 ] && ok "拒绝 - 选择器" || bad "接受了 - 选择器"
run_ctl threadrule '*$(id)' game
[ "$RC" != 0 ] && ok "拒绝注入式包名" || bad "接受了注入式包名"
run_ctl threadrule com.example.game
[ "$RC" != 0 ] && ok "缺少预设参数被拒绝" || bad "缺参数被接受"
rm -f "$THR/user.conf"
ln -s /tmp/not-here "$THR/user.conf"
run_ctl threadrule com.example.game bg
[ "$RC" != 0 ] && ok "user.conf 为符号链接时拒绝" || bad "符号链接未被拒绝"
rm -f "$THR/user.conf"
run_ctl threadrules
eq "线程规则文件不存在时退出 0" "$RC" 0
eq "空线程规则输出为空" "" "$OUT"

printf '\n== ACE 游戏跳过线程绑定 ==\n'
run_ctl threadrule com.tencent.tmgp.dfm game
eq "三角洲绑定返回成功" "$RC" 0
has "三角洲返回 skipped" "$OUT" "ok	threadrule	com.tencent.tmgp.dfm	game	skipped"
has "三角洲提示 ACE 原因" "$ERR" "ACE 反作弊"
hasnt "三角洲未写入 user.conf" "$(cat "$THR/user.conf" 2>/dev/null)" "com.tencent.tmgp.dfm"
hasnt "三角洲未写入 active.conf" "$(cat "$THR/active.conf" 2>/dev/null)" "com.tencent.tmgp.dfm"
run_ctl threadrule com.tencent.tmgp.dfm delete
eq "三角洲删除规则成功" "$RC" 0
has "删除返回 ok" "ok	threadrule	com.tencent.tmgp.dfm	delete" "$OUT"
run_ctl threadrule com.tencent.tmgp.dfm.ce game
has "三角洲渠道包同样 skipped" "$OUT" "com.tencent.tmgp.dfm.ce	game	skipped"

printf '\n== 应用清单（内置/自定义/普通应用）==\n'
run_ctl apps
eq "apps 退出码 0" "$RC" 0
has "内置游戏带中文名与 game 标记" "$OUT" "$(printf 'com.tencent.tmgp.sgame\t王者荣耀\tgame')"
has "普通应用标记为 app" "$OUT" "$(printf 'com.android.settings\tcom.android.settings\tapp')"
eq "名单为空时没有 custom 标记" "0" "$(printf '%s\n' "$OUT" | grep -c '	custom$')"
printf 'com.example.myplay\t手动添加的游戏\ncom.example.cold\t未安装的手动游戏\n' > "$UP/custom_games.list"
run_ctl apps
has "主模块手动添加的已安装包为 custom" "$OUT" "$(printf 'com.example.myplay\t手动添加的游戏\tcustom')"
has "主模块手动添加的未安装包补在末尾" "$OUT" "$(printf 'com.example.cold\t未安装的手动游戏\tcustom')"
hasnt "自动添加包不改写主模块名单" "$(cat "$UP/custom_games.list")" "com.example.z"
run_ctl threadrule com.example.myplay game
eq "手动添加的包可绑定线程预设" "$RC" 0
has "手动添加包的规则写入 user.conf" "$(cat "$THR/user.conf")" "nanhe_threadrule pkg=com.example.myplay preset=game"
run_ctl threadrule com.example.myplay delete
eq "手动添加包可解除绑定" "$RC" 0
rm -f "$UP/custom_games.list"
# 主模块 game.list 缺失时回退自己的副本
rm -f "$MAINM/game.list"
run_ctl apps
has "主模块名单缺失时用自带 game.list" "$OUT" "$(printf 'com.tencent.tmgp.sgame\t王者荣耀\tgame')"
cp "$MAIN/game.list" "$MAINM/game.list"

printf '\n== 主模块未装 / 引擎缺失 ==\n'
rm -rf "$MAINM"
run_ctl status
eq "主模块未装时上报未安装" "未安装" "$(field info main_module)"
eq "主模块未装时版本为 none" "none" "$(field info main_module_version)"
rm -f "$UP/cur_powermode.txt"
run_ctl thread on
eq "模式文件缺失时仍可开启" "$RC" 0
eq "模式文件缺失时档位回退 performance" "performance" "$(cat "$THR/profile.txt")"
printf '%s\n' balance > "$UP/cur_powermode.txt"
run_ctl thread on
eq "主模块未装但模式文件存在时仍跟随模式" "balance" "$(cat "$THR/profile.txt")"
has "回退档位规则来自 performance.conf" "$(cat "$THR/active.conf")" "surfaceflinger=0-3,4-7"
printf 'id=nanhe_ovo\nversion=v1.14.0\n' > "$MAINM/module.prop" 2>/dev/null || { mkdir -p "$MAINM"; printf 'id=nanhe_ovo\nversion=v1.14.0\n' > "$MAINM/module.prop"; }
cp "$MAIN/game.list" "$MAINM/game.list"
chmod -x "$MODT/bin/appopt/AppOpt"
run_ctl status
eq "AppOpt 不可执行时引擎上报缺失" "缺失" "$(field info engine)"
chmod +x "$MODT/bin/appopt/AppOpt"
run_ctl status
eq "恢复可执行后引擎恢复 AppOptR" "AppOptR" "$(field info engine)"

printf '\n== 拓扑展开（空掩码回归）==\n'
topo_case() { # $1=名称 $2="freq:cpus" 列表 $3=期望 "ALL|BG|REND|MAIN|SPIRE"
    TT="$WORK/topo-$1"
    rm -rf "$TT"; mkdir -p "$TT/sys/devices/system/cpu/cpufreq"
    _n=0
    for _c in $2; do
        _p="$TT/sys/devices/system/cpu/cpufreq/policy$_n"
        mkdir -p "$_p"
        printf '%s\n' "${_c#*:}" | tr ',' ' ' > "$_p/related_cpus"
        printf '%s\n' "${_c%%:*}" > "$_p/cpuinfo_max_freq"
        _n=$((_n + 1))
    done
    printf '%s\n' '0-7' > "$TT/sys/devices/system/cpu/present"
    sed "s#/sys/#$TT/sys/#g" "$TM/script/libtopo.sh" > "$TT/libtopo.sh"
    _res=$( TOPO_FILE="$TT/topo.txt"; . "$TT/libtopo.sh"; topo_init
        printf '%s|%s|%s|%s|%s\n' "$TOPO_ALL" "$TOPO_BG" "$TOPO_REND" "$TOPO_MAIN" "$TOPO_SPIRE" )
    eq "拓扑 $1 展开结果" "$3" "$_res"
}
topo_case 4p4 '1800000:0,1,2,3 2800000:4,5,6,7' '0-7|0-3|4-7|7|0'
topo_case 2p6 '2000000:0,1 3500000:2,3,4,5,6,7' '0-7|0-1|2-7|7|0'
topo_case 1c '3000000:0,1,2,3,4,5,6,7' '0-7|0-3|0-7|0-7|0'
topo_case 1p3p4 '1800000:0 2400000:1,2,3 3200000:4,5,6,7' '0-7|0|1-3|7|0'
topo_case 2p4p2 '1800000:0,1 2400000:2,3,4,5 3200000:6,7' '0-7|0-1|2-5|7|1'

printf '\n== 线程总开关 ==\n'
run_ctl thread off
eq "关闭线程引擎退出 0" "$RC" 0
eq "关闭返回 ok" "ok	thread	off" "$OUT"
eq "禁用标记已写入" "yes" "$([ -f "$RR/thread_disabled" ] && echo yes || echo no)"
run_ctl status
eq "关闭后状态为已关闭" "已关闭" "$(field info thread)"
eq "关闭后开关为 off" "off" "$(field info thread_manage)"
# 关闭状态下开机服务不应生成配置
rm -f "$THR/active.conf" "$THR/profile.txt"
sh "$MODT/script/thread_svc.sh"
eq "禁用标记存在时开机服务直接退出" "no" "$([ -f "$THR/active.conf" ] && echo yes || echo no)"
run_ctl thread on
eq "重新开启退出 0" "$RC" 0
eq "重新开启后无禁用标记" "no" "$([ -f "$RR/thread_disabled" ] && echo yes || echo no)"
eq "重新开启后状态恢复运行中" "运行中" "$(run_ctl status; field info thread)"

printf '\n== 开机服务与 watch 跟随循环 ==\n'
rm -f "$THR/active.conf" "$THR/profile.txt" "$D/appopt.running" "$D/appopt.invoked" "$RR/thread_watch.pid"
printf '%s\n' balance > "$UP/cur_powermode.txt"
sh "$MODT/script/thread_svc.sh"
eq "开机服务启动退出 0" "$RC" 0
eq "开机服务生成 active.conf" "yes" "$([ -f "$THR/active.conf" ] && echo yes || echo no)"
eq "开机服务按当前模式生成档位" "balance" "$(cat "$THR/profile.txt")"
has "开机服务拉起 AppOpt" "$(cat "$D/appopt.invoked" 2>/dev/null)" "-c $THR/active.conf"
eq "开机服务记录 watch pid" "yes" "$([ -s "$RR/thread_watch.pid" ] && echo yes || echo no)"
WATCH_PID=$(cat "$RR/thread_watch.pid" 2>/dev/null)
printf '%s\n' fast > "$UP/cur_powermode.txt"
_i=0
while [ "$(cat "$THR/profile.txt" 2>/dev/null)" != fast ] && [ "$_i" -lt 60 ]; do _i=$((_i + 1)); "$REAL_SLEEP" 0.05; done
eq "watch 循环跟随模式切到 fast" "fast" "$(cat "$THR/profile.txt")"
has "watch 重建 active.conf（fast 双大核）" "$(cat "$THR/active.conf")" "RenderThread*=6-7"
# 空闲重启：守护进程不在时 watch 重新拉起
rm -f "$D/appopt.running" "$D/appopt.invoked"
_i=0
while [ ! -s "$D/appopt.invoked" ] && [ "$_i" -lt 60 ]; do _i=$((_i + 1)); "$REAL_SLEEP" 0.05; done
eq "watch 发现守护进程退出后重新拉起" "yes" "$([ -s "$D/appopt.invoked" ] && echo yes || echo no)"
# crazy 档 core_ctl 保核：默认关闭；有开关文件时抬起 min_cpus，退出后恢复
printf '%s\n' crazy > "$UP/cur_powermode.txt"
_i=0
while [ "$(cat "$THR/profile.txt" 2>/dev/null)" != crazy ] && [ "$_i" -lt 60 ]; do _i=$((_i + 1)); "$REAL_SLEEP" 0.05; done
eq "未开保核开关时 crazy 不动 min_cpus" "4" "$(cat "$D/sys/devices/system/cpu/cpu0/core_ctl/min_cpus")"
eq "未开保核时无基线文件" "no" "$([ -f "$RR/corectl.aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee.tsv" ] && echo yes || echo no)"
printf '%s\n' balance > "$UP/cur_powermode.txt"
_i=0
while [ "$(cat "$THR/profile.txt" 2>/dev/null)" != balance ] && [ "$_i" -lt 60 ]; do _i=$((_i + 1)); "$REAL_SLEEP" 0.05; done
# 先落开关文件再切 crazy，避免 watch 在开关文件出现前就读到 crazy（一次性迁移不重试）
mkdir -p "$D/data/adb/nanhe_ovo"
: > "$D/data/adb/nanhe_ovo/corectl_pin_enabled"
printf '%s\n' crazy > "$UP/cur_powermode.txt"
_i=0
while [ "$(cat "$D/sys/devices/system/cpu/cpu0/core_ctl/min_cpus")" != 6 ] && [ "$_i" -lt 80 ]; do _i=$((_i + 1)); "$REAL_SLEEP" 0.05; done
eq "开启保核开关后 crazy 档抬起 min_cpus" "6" "$(cat "$D/sys/devices/system/cpu/cpu0/core_ctl/min_cpus")"
eq "保核基线已记录" "yes" "$([ -f "$RR/corectl.aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee.tsv" ] && echo yes || echo no)"
eq "保核基线内容含原 min" "4" "$(awk -F'\t' '{print $2}' "$RR/corectl.aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee.tsv" | head -n 1)"
printf '%s\n' balance > "$UP/cur_powermode.txt"
_i=0
while [ "$(cat "$D/sys/devices/system/cpu/cpu0/core_ctl/min_cpus")" != 4 ] && [ "$_i" -lt 80 ]; do _i=$((_i + 1)); "$REAL_SLEEP" 0.05; done
eq "退出 crazy 后恢复 min_cpus 基线" "4" "$(cat "$D/sys/devices/system/cpu/cpu0/core_ctl/min_cpus")"
rm -f "$D/data/adb/nanhe_ovo/corectl_pin_enabled"
kill "$WATCH_PID" 2>/dev/null; WATCH_PID=
rm -f "$RR/thread_watch.pid"
# 极端拓扑下 watch 不会写出空掩码
eq "watch 生成的 active.conf 无空掩码" "no" "$(grep -q '={\|=$' "$THR/active.conf" && echo yes || echo no)"

printf '\n== 安装器 ==\n'
INST="$WORK/inst"
make_install() {
    IDIR=$1; abi=$2; hasmain=$3
    rm -rf "$IDIR"; mkdir -p "$IDIR/bin" "$IDIR/mod"
    cp -a "$TM/." "$IDIR/mod/"
    printf '#!/bin/sh\nexit 0\n' > "$IDIR/mod/bin/appopt/AppOpt"
    printf '#!/bin/sh\nexit 0\n' > "$IDIR/mod/bin/appopt/AppOpt-ebpf"
    chmod +x "$IDIR/mod/bin/appopt/AppOpt" "$IDIR/mod/bin/appopt/AppOpt-ebpf"
    sed -i \
        -e "s#/data/adb#@D@/data/adb#g" \
        -e "s#@D@#$IDIR#g" \
        "$IDIR/mod/customize.sh"
    printf '#!/bin/sh\ncase "$1" in\n ro.product.cpu.abi) echo "%s" ;;\n *) echo "" ;;\nesac\n' "$abi" > "$IDIR/bin/getprop"
    chmod +x "$IDIR/bin/getprop"
    if [ "$hasmain" = yes ]; then
        mkdir -p "$IDIR/data/adb/modules/nanhe_ovo"
        printf 'id=nanhe_ovo\nversion=v1.14.0\n' > "$IDIR/data/adb/modules/nanhe_ovo/module.prop"
    fi
}
run_install() { OUT=$(PATH="$INST/bin:$HOST_PATH" MODPATH="$INST/mod" "$SH" "$INST/mod/customize.sh" 2>&1); RC=$?; }
make_install "$INST" arm64-v8a yes
run_install
eq "arm64 安装退出 0" "$RC" 0
eq "安装后 AppOpt 恢复 0755" "755" "$(stat -c %a "$INST/mod/bin/appopt/AppOpt")"
eq "安装后 AppOpt-ebpf 可执行" "yes" "$([ -x "$INST/mod/bin/appopt/AppOpt-ebpf" ] && echo yes || echo no)"
eq "安装后后端脚本可执行" "yes" "$([ -x "$INST/mod/script/control.sh" ] && echo yes || echo no)"
eq "安装后 WebUI 文件为 0644" "644" "$(stat -c %a "$INST/mod/webroot/index.html")"
eq "运行时目录已创建" "700" "$(stat -c %a "$INST/data/adb/nanhe_ovo_thread")"
has "检测到主模块时给出提示" "$OUT" "检测到主模块"
has "安装提示包含 WebUI 指引" "$OUT" "打开 WebUI"
has "安装提示包含 ACE 说明" "$OUT" "ACE 反作弊"
printf '\n'
make_install "$INST" arm64-v8a no
# 旧版主模块留下的单应用线程规则：首次安装沿用
mkdir -p "$INST/data/adb/nanhe_ovo/thread"
printf '# nanhe_threadrule pkg=com.example.game preset=game\n' > "$INST/data/adb/nanhe_ovo/thread/user.conf"
run_install
eq "主模块未装仍可安装" "$RC" 0
has "提示未检测到主模块" "$OUT" "未检测到主模块"
eq "旧版 user.conf 已沿用" "same" "$(cmp -s "$INST/data/adb/nanhe_ovo_thread/thread/user.conf" "$INST/data/adb/nanhe_ovo/thread/user.conf" && echo same || echo diff)"
eq "沿用后权限 0600" "600" "$(stat -c %a "$INST/data/adb/nanhe_ovo_thread/thread/user.conf")"
printf '\n'
make_install "$INST" armeabi-v7a yes
run_install
[ "$RC" != 0 ] && ok "非 arm64 拒绝安装" || bad "非 arm64 被接受"
has "提示需要 arm64" "$OUT" "需要 arm64"
printf '\n'
make_install "$INST" arm64-v8a yes
rm -f "$INST/mod/appopt/appopt_fast.conf"
run_install
[ "$RC" != 0 ] && ok "缺少线程规则时拒绝安装" || bad "缺规则仍安装"
has "提示安装包不完整" "$OUT" "安装包不完整"
printf '\n'
make_install "$INST" arm64-v8a yes
rm -f "$INST/mod/bin/appopt/AppOpt"
run_install
[ "$RC" != 0 ] && ok "缺少 AppOpt 时拒绝安装" || bad "缺 AppOpt 仍安装"
has "提示缺少线程引擎" "$OUT" "线程引擎"
printf '\n'
make_install "$INST" arm64-v8a yes
find "$INST/mod" -type f -exec chmod 0644 {} \;
run_install
eq "解包丢失可执行位仍安装成功" "$RC" 0
eq "恢复后 busybox 无残留（线程模块不带 busybox）" "no" "$([ -e "$INST/mod/bin/busybox" ] && echo yes || echo no)"

########################################
# 汇总
########################################
printf '\n'
if [ "$F" = 0 ]; then echo "RESULT: 全部通过"; else echo "RESULT: 存在失败项"; fi
exit "$F"