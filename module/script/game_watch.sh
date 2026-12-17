#!/system/bin/sh
# 前台感知 + 自动调频（v1.13.0）。
#
# v1.12.0 及以前的问题：只要前台不是游戏就回 balance、灭屏立刻 powersave，
# 亮度节点瞬时读 0 或切到桌面/微信都会把用户手动选的档位顶掉，表现为
# 「玩着玩着自动掉回省电/均衡」。v1.13.0 改成：
#   1. 灭屏要连续 3 次采样（12 秒）才切省电，避免瞬时误判；
#   2. 每一拍都重新计算目标档位，目标与当前不一致就应用，不再只在
#      前台/亮灭屏变化时动作，模式不会被卡在省电；
#   3. 自动调频（默认开启）：亮屏非游戏默认性能档，CPU 负载连续两拍 ≥70%
#      升 fast，≥88℃ 封顶 performance，≥95℃ 降 balance；只有确认灭屏才省电；
#   4. 手动档位写进 manual_mode，自动调频关闭时非游戏前台保持手动档，
#      不再被 balance 覆盖。

MODDIR=$(cd "$(dirname "$0")/.." && pwd)
RUNTIME=/data/adb/nanhe_ovo
USER_PATH=/sdcard/Android/yc/uperf
RULES=$USER_PATH/perapp_powermode.txt
GAME_LIST=$MODDIR/game.list
CUSTOM_LIST=$USER_PATH/custom_games.list
PIDFILE=$RUNTIME/game_watch.pid
LOGFILE=$RUNTIME/game_watch.log
MODE_FILE=$USER_PATH/cur_powermode.txt
AUTO_FILE=$RUNTIME/auto_tune
MANUAL_FILE=$RUNTIME/manual_mode
AUTO_LEVEL_FILE=$RUNTIME/auto_level
CPU_TIMES=$RUNTIME/.cpu_times
CPU_POLICY=$MODDIR/script/cpu_policy.sh

gw_log() {
    [ -d "$RUNTIME" ] || return 0
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$*" >> "$LOGFILE" 2>/dev/null || :
    if [ "$(wc -l < "$LOGFILE" 2>/dev/null | tr -d ' ')" -gt 240 ] 2>/dev/null; then
        tail -n 200 "$LOGFILE" > "$LOGFILE.tmp" 2>/dev/null && cat "$LOGFILE.tmp" > "$LOGFILE" 2>/dev/null
        rm -f "$LOGFILE.tmp"
    fi
}

valid_mode() {
    case "$1" in powersave|balance|performance|fast|crazy) return 0;; *) return 1;; esac
}

read_mode() {
    MODE=$(cat "$MODE_FILE" 2>/dev/null)
    valid_mode "$MODE" || MODE=performance
    printf '%s' "$MODE"
}

# 手动档位：WebUI / powercfg 选中某个模式时写入；自动调频关闭时以它为准。
read_manual() {
    MM=$(cat "$MANUAL_FILE" 2>/dev/null)
    valid_mode "$MM" || MM=$(read_mode)
    printf '%s' "$MM"
}

# 自动调频开关：默认开启（文件缺失视为 on），只有显式 off 才关闭。
auto_enabled() {
    AF=$(cat "$AUTO_FILE" 2>/dev/null)
    case "$AF" in off) return 1;; *) return 0;; esac
}

# 游戏判定：内置 game.list ∪ 手动添加的 custom_games.list（WebUI 应用页写入）。
is_game() {
    if [ -f "$GAME_LIST" ]; then
        awk -F'\t' -v p="$1" '!/^#/ && $1 == p { found = 1; exit } END { exit(found ? 0 : 1) }' "$GAME_LIST" 2>/dev/null && return 0
    fi
    if [ -f "$CUSTOM_LIST" ] && [ ! -L "$CUSTOM_LIST" ]; then
        awk -F'\t' -v p="$1" '!/^#/ && $1 == p { found = 1; exit } END { exit(found ? 0 : 1) }' "$CUSTOM_LIST" 2>/dev/null && return 0
    fi
    return 1
}

# top-app 的线程列表：cgroup v1 / cgroup v2 两种路径，取到一个就返回。
top_app_pids() {
    for F in /dev/cpuset/top-app/tasks /dev/cpuset/top-app/cgroup.procs \
             /sys/fs/cgroup/top-app/cgroup.procs /sys/fs/cgroup/top-app/tasks; do
        [ -r "$F" ] || continue
        awk '$1 ~ /^[0-9]+$/ { print $1 }' "$F" 2>/dev/null | sort -u
        return 0
    done
    return 1
}

# 进程名 → 包名：Android 的子进程通常写成 pkg:remote，只取冒号前部分。
proc_pkg() {
    [ -r "/proc/$1/cmdline" ] || return 1
    CMD=$(tr '\0' '\n' < "/proc/$1/cmdline" 2>/dev/null | sed -n '1p')
    [ -n "$CMD" ] || return 1
    printf '%s' "${CMD%%:*}"
}

# 返回当前 top-app 中的游戏包名；没有游戏返回空。
foreground_game() {
    PIDS=$(top_app_pids) || return 1
    for PID in $PIDS; do
        [ "$PID" = "$$" ] && continue
        PKG=$(proc_pkg "$PID") || continue
        if is_game "$PKG"; then
            printf '%s' "$PKG"
            return 0
        fi
    done
    printf '%s' ''
    return 0
}

# 只在 top-app 不可读时使用的低频兜底。调用频率由主循环限制。
foreground_pkg_fallback() {
    dumpsys activity activities 2>/dev/null | awk '
        /mResumedActivity|topResumedActivity|ResumedActivity:/ {
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^[A-Za-z0-9_.]+\/[A-Za-z0-9_.$]+$/) {
                    split($i, a, "/"); print a[1]; exit
                }
            }
        }'
}

screen_awake() {
    for F in /sys/class/backlight/*/brightness /sys/class/leds/lcd-backlight/brightness; do
        [ -r "$F" ] || continue
        V=$(cat "$F" 2>/dev/null)
        case "$V" in ''|*[!0-9]*) continue;; 0) printf asleep; return 0;; *) printf awake; return 0;; esac
    done
    # 少数机型没有 backlight 节点；保留低频 dumpsys power 作为兜底。
    ST=$(dumpsys power 2>/dev/null | awk -F= '/mWakefulness=/{gsub(/[ \t]/,"",$2); print $2; exit}')
    case "$ST" in Dozing|Asleep) printf asleep;; *) printf awake;; esac
}

# 取“前台游戏”和屏幕状态，每 4 秒一次。
sample_state() {
    PKG=$(foreground_game) || PKG=
    if [ -z "$PKG" ] && [ "${TOP_APP_OK:-1}" = 0 ]; then
        NOW=$(date +%s 2>/dev/null)
        case "$NOW" in ''|*[!0-9]*) NOW=0;; esac
        if [ $((NOW - LAST_DUMP)) -ge 20 ] 2>/dev/null; then
            PKG=$(foreground_pkg_fallback)
            LAST_DUMP=$NOW
        fi
    fi
    SCREEN=$(screen_awake)
    case "$SCREEN" in asleep|awake) ;; *) SCREEN=awake;; esac
}

# 整机 CPU 占用（0–100）。用 /proc/stat 两次采样的差值，避免读瞬时值抖动。
cpu_load() {
    CL_NOW=$(awk '$1=="cpu"{b=$2+$3+$4+$7+$8+$9; i=$5+$6; printf "%d %d", b, i; exit}' /proc/stat 2>/dev/null)
    case "$CL_NOW" in ''|*[!0-9' ']*) printf 0; return 0;; esac
    CL_B=${CL_NOW% *}
    CL_I=${CL_NOW#* }
    CL_PREV=$(cat "$CPU_TIMES" 2>/dev/null)
    printf '%s %s\n' "$CL_B" "$CL_I" > "$CPU_TIMES" 2>/dev/null || :
    case "$CL_PREV" in ''|*[!0-9' ']*) printf 0; return 0;; esac
    CL_PB=${CL_PREV% *}
    CL_PI=${CL_PREV#* }
    CL_DB=$((CL_B - CL_PB))
    CL_DI=$((CL_I - CL_PI))
    [ "$CL_DB" -lt 0 ] 2>/dev/null && { printf 0; return 0; }
    [ "$CL_DI" -lt 0 ] 2>/dev/null && CL_DI=0
    CL_TOT=$((CL_DB + CL_DI))
    [ "$CL_TOT" -gt 0 ] 2>/dev/null || { printf 0; return 0; }
    printf '%s' $((CL_DB * 100 / CL_TOT))
}

# 温度统一成摄氏度：内核常见 45000（毫度）、4500（0.1 度）、450（0.1 度旧节点）。
norm_temp() {
    V=$1
    case "$V" in ''|*[!0-9]*) printf 0; return;; esac
    if [ "$V" -ge 10000 ] 2>/dev/null; then printf '%s' "$((V / 1000))"
    elif [ "$V" -ge 1000 ] 2>/dev/null; then printf '%s' "$((V / 100))"
    elif [ "$V" -ge 200 ] 2>/dev/null; then printf '%s' "$((V / 10))"
    else printf '%s' "$V"; fi
}

# CPU/SoC 热区最大值；排除 GPU，与 thermal_guard 的口径保持一致。
soc_temp() {
    MAX=0 FALLBACK=0
    for Z in /sys/class/thermal/thermal_zone*; do
        [ -r "$Z/type" ] && [ -r "$Z/temp" ] || continue
        TY=$(cat "$Z/type" 2>/dev/null)
        case "$TY" in
            *cpu*|*CPU*|*soc*|*SOC*|*tsens*|*cluster*|*big*|*little*|*ap*) ;;
            *gpu*|*GPU*) continue ;;
            *) continue ;;
        esac
        C=$(norm_temp "$(cat "$Z/temp" 2>/dev/null)")
        [ "$C" -gt "$FALLBACK" ] 2>/dev/null && FALLBACK=$C
        [ "$C" -gt "$MAX" ] 2>/dev/null && MAX=$C
    done
    if [ "$MAX" -gt 0 ] 2>/dev/null; then printf '%s' "$MAX"; else printf '%s' "$FALLBACK"; fi
}

# per-app 规则优先；没有显式规则的游戏回退 fast。
rule_mode() {
    [ -f "$RULES" ] || { printf '%s' ''; return; }
    awk -v p="$1" '
        /^[ \t]*#/ || NF == 0 { next }
        $1 == p { print $2; exit }
    ' "$RULES" 2>/dev/null
}

# 自动调频档位：默认性能档，负载高升 fast，温度高逐级回落。
# 只在亮屏、非游戏前台时使用；灭屏由 choose_mode 直接给省电。
auto_level() {
    if [ "${TEMP:-0}" -ge 95 ] 2>/dev/null; then printf balance; return; fi
    if [ "${TEMP:-0}" -ge 88 ] 2>/dev/null; then printf performance; return; fi
    if [ "${HI_CNT:-0}" -ge 2 ]; then printf fast; return; fi
    printf performance
}

write_mode() {
    MODE=$1
    valid_mode "$MODE" || return 1
    [ -d "$USER_PATH" ] || return 1
    [ ! -L "$MODE_FILE" ] || return 1
    printf '%s\n' "$MODE" > "$RUNTIME/.mode.tmp" 2>/dev/null || return 1
    cat "$RUNTIME/.mode.tmp" > "$MODE_FILE" 2>/dev/null || { rm -f "$RUNTIME/.mode.tmp"; return 1; }
    rm -f "$RUNTIME/.mode.tmp"
}

apply_mode() {
    MODE=$1
    OLD=$(read_mode)
    [ "$OLD" = "$MODE" ] && return 0
    write_mode "$MODE" || { gw_log "写入模式失败：$MODE"; return 1; }
    # 自研策略优先：先限制每簇上限，再处理 GPU / DDR。
    if [ -f "$CPU_POLICY" ]; then
        sh "$CPU_POLICY" apply "$MODE" >/dev/null 2>&1 ||
            gw_log "CPU 策略应用失败：$MODE"
    else
        gw_log "缺少 cpu_policy.sh，CPU 上限未应用：$MODE"
    fi
    [ -x "$MODDIR/script/gpu_profile.sh" ] && sh "$MODDIR/script/gpu_profile.sh" "$MODE" >/dev/null 2>&1
    [ -f "$MODDIR/script/ddr_profile.sh" ] && sh "$MODDIR/script/ddr_profile.sh" "$MODE" >/dev/null 2>&1
    # 线程档位由独立模块 nanhe_ovo_thread 监听 cur_powermode.txt 自行切换，这里不再处理。
    [ -f "$MODDIR/script/thermal_guard.sh" ] && sh "$MODDIR/script/thermal_guard.sh" start >/dev/null 2>&1
    gw_log "模式 $OLD -> $MODE（${REASON:-自动}；前台 ${PKG:-none}，屏幕 ${SCREEN:-未知}，负载 ${LOAD:-0}%，温度 ${TEMP:-0}℃）"
}

choose_mode() {
    # 确认灭屏（连续 3 拍）才省电；瞬时亮度 0 不再误切。
    if [ "${ASLEEP_CNT:-0}" -ge 3 ]; then
        REASON='灭屏省电'
        printf powersave
        return
    fi
    if [ -n "$PKG" ] && is_game "$PKG"; then
        RM=$(rule_mode "$PKG")
        REASON="游戏规则 ${PKG}"
        case "$RM" in powersave|balance|performance|fast|crazy) printf '%s' "$RM"; return;; esac
        printf fast
        return
    fi
    if [ "${AUTO:-on}" = on ]; then
        REASON="自动调频（负载 ${LOAD:-0}% / 温度 ${TEMP:-0}℃）"
        auto_level
        return
    fi
    REASON='保持手动档位'
    read_manual
}

run_loop() {
    mkdir -p "$RUNTIME" 2>/dev/null
    printf '%s\n' "$$" > "$PIDFILE" 2>/dev/null
    LAST_PKG=__init__ LAST_SCREEN=__init__ LAST_DUMP=0 TOP_APP_OK=1
    ASLEEP_CNT=0 HI_CNT=0 HOLD=0
    top_app_pids >/dev/null 2>&1 || TOP_APP_OK=0
    while :; do
        sample_state
        if [ "$SCREEN" = asleep ]; then ASLEEP_CNT=$((ASLEEP_CNT + 1)); else ASLEEP_CNT=0; fi
        LOAD=$(cpu_load)
        TEMP=$(soc_temp)
        if [ "$LOAD" -ge 70 ] 2>/dev/null; then
            HI_CNT=$((HI_CNT + 1))
            [ "$HI_CNT" -gt 4 ] && HI_CNT=4
        else
            HI_CNT=0
        fi
        AUTO=off
        auto_enabled && AUTO=on
        WANT=$(choose_mode)
        CUR=$(read_mode)
        printf '%s\n' "$WANT" > "$AUTO_LEVEL_FILE" 2>/dev/null || :
        if [ "$WANT" != "$CUR" ]; then
            # 两次自动切换之间至少隔两拍，避免在阈值附近来回抖动。
            if [ "$HOLD" -gt 0 ]; then
                HOLD=$((HOLD - 1))
            else
                apply_mode "$WANT" || :
                HOLD=2
            fi
        else
            HOLD=0
        fi
        LAST_PKG=$PKG LAST_SCREEN=$SCREEN
        sleep 4
    done
}

case "$1" in
    start)
        if [ -f "$PIDFILE" ]; then
            OLD=$(cat "$PIDFILE" 2>/dev/null)
            case "$OLD" in ''|*[!0-9]*) ;; *) kill -0 "$OLD" 2>/dev/null && exit 0;; esac
        fi
        mkdir -p "$RUNTIME" 2>/dev/null
        ( cd "$RUNTIME" 2>/dev/null || cd /; nohup sh "$0" run >/dev/null 2>&1 & )
        ;;
    stop)
        if [ -f "$PIDFILE" ]; then
            OLD=$(cat "$PIDFILE" 2>/dev/null)
            case "$OLD" in ''|*[!0-9]*) ;; *) kill "$OLD" 2>/dev/null;; esac
            rm -f "$PIDFILE"
        fi
        ;;
    run) run_loop;;
    probe)
        # 打印一次决策输入与结果，便于真机排查「为什么掉档 / 为什么没自动调频」。
        mkdir -p "$RUNTIME" 2>/dev/null
        TOP_APP_OK=1 LAST_DUMP=0
        top_app_pids >/dev/null 2>&1 || TOP_APP_OK=0
        sample_state
        LOAD=$(cpu_load)
        TEMP=$(soc_temp)
        HI_CNT=0
        if [ "$SCREEN" = asleep ]; then ASLEEP_CNT=3; else ASLEEP_CNT=0; fi
        AUTO=off
        auto_enabled && AUTO=on
        WANT=$(choose_mode)
        printf 'screen=%s pkg=%s load=%s temp=%s auto=%s want=%s cur=%s\n' \
            "$SCREEN" "${PKG:-none}" "$LOAD" "$TEMP" "$AUTO" "$WANT" "$(read_mode)"
        ;;
    *) printf 'usage: %s start|stop|run|probe\n' "$0" >&2; exit 1;;
esac
