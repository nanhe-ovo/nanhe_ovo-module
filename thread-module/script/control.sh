#!/system/bin/sh
# 南何ovo · 线程（nanhe_ovo_thread）WebUI 后端。
# 独立线程模块：只管理 AppOptR 线程引擎（开关、档位跟随、单应用线程预设）。
# 所有路径固定，从不读取可写目录里的脚本。
#
# 命令：
#   status                          读取状态（线程引擎 / 开关 / 档位 / 主模块）
#   apps                            已安装应用（三列：包名<TAB>名称<TAB>game|custom|app）
#   threadrules                     当前单应用线程规则原文
#   thread on|off                   开关线程引擎
#   threadrule PACKAGE PRESET       写入/删除单应用线程预设（ui|game|bg|full|delete）

PATH=/system/bin:/system/xbin
export PATH
LC_ALL=C
export LC_ALL
unset ENV BASH_ENV CDPATH
umask 077
set -f
MODULE=/data/adb/modules/nanhe_ovo_thread
. "$MODULE/script/libthread.sh"
MAIN_MODULE=/data/adb/modules/nanhe_ovo
MAIN_GAME_LIST=/data/adb/modules/nanhe_ovo/game.list
CUSTOM_LIST=/sdcard/Android/yc/uperf/custom_games.list
LOCKED=0
CT_TMP=
WORK=

err() { printf '%s\n' "control: $*" >&2; thread_log "ERROR $*"; }
fail() { err "$*"; exit 1; }

is_uint() {
    case "$1" in ''|*[!0-9]*|??????????????*) return 1;; esac
    case "$1" in 0|[1-9]*) ;; *) return 1;; esac
    [ "$1" = 0 ] || [ "${1#0}" = "$1" ]
}
valid_mode() {
    case "$1" in ''|*[!a-z0-9_]*) return 1;; esac
    case "$1" in [a-z]*) ;; *) return 1;; esac
    [ "${#1}" -le 24 ] || return 1
}
valid_package() {
    case "$1" in '*'|'-') return 0;; esac
    [ "${#1}" -le 255 ] || return 1
    printf '%s\n' "$1" | awk 'BEGIN{ok=0} /^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)+$/ {ok=1} END{exit !ok}'
}
valid_thread_preset() {
    case "$1" in ui|game|bg|full|delete) return 0;; *) return 1;; esac
}

cleanup() {
    if [ -n "$CT_TMP" ]; then rm -f "$CT_TMP" 2>/dev/null; fi
    if [ -n "$WORK" ] && [ -d "$WORK" ]; then rm -rf "$WORK" 2>/dev/null; fi
    if [ "$LOCKED" = 1 ]; then rm -rf "$LOCK" 2>/dev/null; fi
}
trap 'cleanup' 0
trap 'err "interrupted"; exit 1' 1 2 15

init() {
    [ "$(id -u)" = 0 ] || fail 'root required'
    BOOT=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || fail 'cannot read boot id'
    case "$BOOT" in ''|*[!a-fA-F0-9-]*) fail 'invalid boot id';; esac
    [ "${#BOOT}" = 36 ] || fail 'invalid boot id length'
    for P in "$THREAD_RUNTIME" "$THREAD_ROOT"; do
        [ ! -L "$P" ] || fail 'runtime must not be a symlink'
        if [ ! -d "$P" ]; then mkdir "$P" || fail 'cannot create runtime'; fi
        [ "$(stat -c %u "$P" 2>/dev/null)" = 0 ] || fail 'runtime must belong to root'
        chmod 700 "$P" || fail 'cannot secure runtime directory'
    done
    LOCK="$THREAD_RUNTIME/lock.$BOOT"
    if [ -d "$LOCK" ]; then
        OLD_PID=$(cat "$LOCK/pid" 2>/dev/null)
        if [ -z "$OLD_PID" ] || ! kill -0 "$OLD_PID" 2>/dev/null; then
            rm -rf "$LOCK" 2>/dev/null || fail 'cannot clear stale lock'
        fi
    fi
    mkdir "$LOCK" 2>/dev/null || { sleep 0.12; mkdir "$LOCK" 2>/dev/null; } || { sleep 0.2; mkdir "$LOCK" 2>/dev/null; } || fail 'backend busy: 另一个操作正在执行，请稍后重试'
    LOCKED=1
    printf '%s' "$$" > "$LOCK/pid" 2>/dev/null || :
    WORK="$THREAD_RUNTIME/work.$$"
    rm -rf "$WORK" 2>/dev/null
    if ! mkdir "$WORK" 2>"$THREAD_RUNTIME/work.err"; then
        WERR=$(head -n 1 "$THREAD_RUNTIME/work.err" 2>/dev/null)
        [ -n "$WERR" ] || WERR='未知原因'
        fail "cannot create private work directory: $WERR"
    fi
}

module_version() {
    MV=$(awk -F '=' '$1=="version"{print $2;exit}' "$MODULE/module.prop" 2>/dev/null)
    printf '%s' "$MV" | sed 's/[^0-9A-Za-z._+-]/ /g' | tr -d ' \n'
}

# 当前跟随的性能模式（主模块写入 /sdcard/Android/yc/uperf/cur_powermode.txt）
follow_mode() {
    FM=$(cat "$MODE_FILE" 2>/dev/null)
    valid_mode "$FM" || FM=performance
    printf '%s' "$FM"
}

# ---------------------------------------------------------------- 应用清单
filter_pkgs() {
    awk '/^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)+$/ && !seen[$0]++'
}
# 名单索引：`来源<TAB>包名<TAB>显示名`。内置名单优先用主模块的 game.list（保持同步），
# 没有主模块时用自己的副本；手动添加的 custom_games.list 来自主模块 WebUI。
game_names_index() {
    GNI="$WORK/game_names.tsv"
    GLIST=$MAIN_GAME_LIST
    [ -f "$GLIST" ] && [ -r "$GLIST" ] || GLIST=$MODULE/game.list
    : > "$GNI" || return 0
    if [ -f "$GLIST" ] && [ -r "$GLIST" ]; then
        awk -F '\t' '
            {
                line = $0
                sub(/#.*/, "", line)
                gsub(/^[ \t]+|[ \t]+$/, "", line)
                if (line == "") next
                n = split(line, f, "\t")
                p = f[1]; gsub(/^[ \t]+|[ \t]+$/, "", p)
                if (p == "") next
                nm = (n >= 2 ? f[2] : "")
                gsub(/^[ \t]+|[ \t]+$/, "", nm)
                if (nm == "") nm = p
                if (p in seen) next
                seen[p] = 1
                print "builtin\t" p "\t" nm
            }' "$GLIST" >> "$GNI" 2>/dev/null
    fi
    if [ -f "$CUSTOM_LIST" ] && [ ! -L "$CUSTOM_LIST" ] && [ -r "$CUSTOM_LIST" ]; then
        awk -F '\t' '
            {
                line = $0
                sub(/#.*/, "", line)
                gsub(/^[ \t]+|[ \t]+$/, "", line)
                if (line == "") next
                n = split(line, f, "\t")
                p = f[1]; gsub(/^[ \t]+|[ \t]+$/, "", p)
                if (p == "") next
                nm = (n >= 2 ? f[2] : "")
                gsub(/^[ \t]+|[ \t]+$/, "", nm)
                if (nm == "") nm = p
                print "custom\t" p "\t" nm
            }' "$CUSTOM_LIST" >> "$GNI" 2>/dev/null
    fi
    return 0
}
game_tag() {
    game_names_index
    awk -F '\t' -v names="$WORK/game_names.tsv" '
        BEGIN {
            while ((getline l < names) > 0) {
                n = split(l, f, "\t")
                if (n < 2 || f[2] == "") continue
                tag[f[2]] = f[1]
                nm[f[2]] = (n >= 3 && f[3] != "") ? f[3] : f[2]
            }
            close(names)
        }
        {
            p = $1
            if (p == "") next
            seen[p] = 1
            if (p in tag) print p "\t" nm[p] "\t" (tag[p] == "custom" ? "custom" : "game")
            else print p "\t" p "\tapp"
        }
        END {
            for (p in tag) if (tag[p] == "custom" && !(p in seen)) print p "\t" nm[p] "\tcustom"
        }
    ' -
}
list_packages() {
    LP_OUT="$WORK/packages"
    for LP_TRY in 'pm list packages -3' 'pm list packages' 'cmd package list packages -3' 'cmd package list packages'; do
        # 有意让 $LP_TRY 按空格拆成命令与参数
        if $LP_TRY > "$LP_OUT" 2>/dev/null && [ -s "$LP_OUT" ]; then
            sed -n 's/^package://p' "$LP_OUT" | filter_pkgs | game_tag
            return 0
        fi
    done
    if [ -f /data/system/packages.list ] && [ -s /data/system/packages.list ]; then
        awk 'index($0, "/system/")==0 && index($0, "/product/")==0 && index($0, "/vendor/")==0 && index($0, "/apex/")==0 {print $1}' /data/system/packages.list 2>/dev/null | filter_pkgs | game_tag
        return 0
    fi
    if command -v dumpsys >/dev/null 2>&1 && dumpsys package > "$LP_OUT" 2>/dev/null && [ -s "$LP_OUT" ]; then
        sed -n 's/^ *Package \[\([^]]*\)\].*/\1/p' "$LP_OUT" | filter_pkgs | game_tag
        return 0
    fi
    err 'package enumeration unavailable; app list left empty'
    game_tag < /dev/null
    return 0
}

# ---------------------------------------------------------------- 线程预设
# 预设 → AppOptR 规则块。语义核按本机拓扑先展开成数字掩码：
# 引擎在 2 簇（4+4 / 2+6）与单簇平台上会把 p-core、hp-core 判成空集，
# 空集会连带清空基础 cpuset 的 cpus，导致线程被塞进无 CPU 的 cgroup（启动闪退）。
threadrule_block() { # $1: package  $2: preset
    TRB_PKG=$1 TRB_P=$2
    thread_topo
    # 三角洲行动（ACE 反作弊）：对线程名枚举、sched_setaffinity 和 cpuset 改写敏感，
    # 只下发包级 cpuset（排除超大核）即可，不改线程亲和性；可写
    # /data/adb/nanhe_ovo/ace_compat_off 关闭此兼容，恢复完整 game 规则。
    case "$TRB_PKG" in
        com.tencent.tmgp.dfm|com.tencent.tmgp.dfm.ce)
            if [ ! -f /data/adb/nanhe_ovo/ace_compat_off ]; then
                printf '# nanhe_threadrule pkg=%s preset=%s compat=ace\n' "$TRB_PKG" "$TRB_P"
                printf '%s=%s\n' "$TRB_PKG" "${TOPO_GAME:-$TOPO_ALL}"
                return 0
            fi
            ;;
    esac
    printf '# nanhe_threadrule pkg=%s preset=%s\n' "$TRB_PKG" "$TRB_P"
    case "$TRB_P" in
        ui)
            printf '%s=%s,%s {\n\tRenderThread=%s\n}\n' "$TRB_PKG" "$TOPO_REND" "$TOPO_MAIN" "$TOPO_REND"
            ;;
        game)
            # 包级 cpuset 排除最高频簇（超大核）：避免所有游戏线程都能被调度到超大核，
            # 这是「模块工作功耗偏高」的主要来源；主线程另给双核（TOPO_MAIN2）。
            printf '%s=%s {\n' "$TRB_PKG" "${TOPO_GAME:-$TOPO_ALL}"
            printf '\tUnityMain=%s\n' "${TOPO_MAIN2:-$TOPO_MAIN}"
            printf '\tGameThread=%s\n' "${TOPO_MAIN2:-$TOPO_MAIN}"
            printf '\tUnityGfxDeviceW=%s\n' "$TOPO_REND"
            printf '\tRenderThread*=%s\n' "$TOPO_REND"
            printf '\tRHIThread=%s\n' "$TOPO_REND"
            printf '\tThread-*=%s,%s\n' "$TOPO_BG" "$TOPO_REND"
            printf '\tJob.worker*=%s,%s\n' "$TOPO_BG" "$TOPO_REND"
            printf '\tTaskGraphNP*=%s,%s\n' "$TOPO_BG" "$TOPO_REND"
            printf '\tFAsyncLoading=%s\n' "$TOPO_BG"
            printf '\tAudioTrack=%s\n' "$TOPO_BG"
            printf '\tAudioOut_*=%s\n' "$TOPO_BG"
            printf '\tbinder*=%s\n' "$TOPO_BG"
            printf '}\n'
            ;;
        bg) printf '%s=%s\n' "$TRB_PKG" "$TOPO_BG" ;;
        full) printf '%s=%s\n' "$TRB_PKG" "$TOPO_ALL" ;;
    esac
}

# 写 user.conf：保持 inode 的整文件覆盖，失败按 .bak 回滚。
commit_user() { # $1: 待写入内容文件
    CU_SRC=$1
    mkdir -p "$THREAD_ROOT" 2>/dev/null || { err 'cannot create thread runtime'; return 1; }
    [ ! -L "$THREAD_ROOT" ] && [ ! -L "$THREAD_USER" ] || { err 'thread rules symlink refused'; return 1; }
    if [ -e "$THREAD_USER" ] && [ ! -f "$THREAD_USER" ]; then err 'thread rules is not a regular file'; return 1; fi
    CT_TMP=$(mktemp "$THREAD_ROOT/.nanhe.XXXXXX") || { err 'cannot create temp'; return 1; }
    if ! cat "$CU_SRC" > "$CT_TMP"; then rm -f "$CT_TMP"; err 'cannot stage text'; return 1; fi
    CU_EXISTED=0
    if [ -f "$THREAD_USER" ]; then
        CU_EXISTED=1
        cat "$THREAD_USER" > "$THREAD_USER.bak" 2>/dev/null || { rm -f "$CT_TMP"; err 'backup failed'; return 1; }
    fi
    if cat "$CT_TMP" > "$THREAD_USER" && cmp -s "$CT_TMP" "$THREAD_USER"; then
        rm -f "$CT_TMP"; CT_TMP=
        return 0
    fi
    if [ "$CU_EXISTED" = 1 ]; then cat "$THREAD_USER.bak" > "$THREAD_USER" 2>/dev/null; else rm -f "$THREAD_USER" 2>/dev/null; fi
    rm -f "$CT_TMP"; CT_TMP=
    err 'text commit/readback failed'
    return 1
}

cmd_thread() {
    [ ! -L "$THREAD_DISABLED" ] || { err 'thread switch symlink refused'; return 1; }
    case "$1" in
        on)
            rm -f "$THREAD_DISABLED" || { err 'cannot enable thread engine'; return 1; }
            TH_CUR=$(follow_mode)
            thread_gen_conf "$TH_CUR" || { err 'cannot generate thread config'; return 1; }
            thread_start || { thread_log 'AppOpt 启动失败（二进制缺失或无执行权限）'; }
            thread_log "线程引擎已开启（档位 $TH_CUR）"
            printf 'ok\tthread\ton\n' ;;
        off)
            : > "$THREAD_DISABLED" || { err 'cannot disable thread engine'; return 1; }
            thread_stop
            thread_log '线程引擎已关闭（守护进程已停止，cpuset 分组已尽力清理）'
            printf 'ok\tthread\toff\n' ;;
    esac
}

cmd_threadrule() {
    valid_package "$1" || { err 'invalid package selector'; return 1; }
    case "$1" in '*'|'-') err 'invalid package selector'; return 1;; esac
    valid_thread_preset "$2" || { err 'invalid thread preset'; return 1; }
    [ ! -L "$THREAD_USER" ] || { err 'thread rules symlink refused'; return 1; }
    if [ -e "$THREAD_USER" ]; then
        [ -f "$THREAD_USER" ] && [ -r "$THREAD_USER" ] || { err 'cannot read thread rules'; return 1; }
        # 移除该包已有的整块规则（块头带 nanhe_threadrule 标记，块体行跟随跳过）。
        # 注意：非目标包的块头必须原样保留，否则第二次绑定其它游戏时找不到块头，
        # 会把上一次的裸块当成普通行追加，表现为「绑定一个游戏后另一个绑不上/互相覆盖」。
        awk -v pkg="$1" '
            BEGIN { skip = 0 }
            /^# nanhe_threadrule pkg=/ {
                if (index($0, "pkg=" pkg " ") > 0) { skip = 1; next }
                skip = 0; print; next
            }
            skip && /^}$/ { skip = 0; next }
            { if (!skip) print }
        ' "$THREAD_USER" > "$WORK/text.new" || return 1
    else : > "$WORK/text.new" || return 1
    fi
    # ACE 反作弊游戏：不写 AppOptR 线程规则。先判断再决定是否生成块，
    # 避免旧 compat 分支把块写进 user.conf 后又被跳过逻辑留在文件里。
    TR_SKIPPED=no
    if [ "$2" != delete ] && [ -f "$THREAD_SKIP" ] && [ ! -L "$THREAD_SKIP" ]; then
        TR_SKIPPED=$(awk -v p="$1" '
            { sub(/#.*/, ""); gsub(/^[ \t]+|[ \t]+$/, "") }
            $0 == p { hit = 1 }
            END { print hit ? "yes" : "no" }
        ' "$THREAD_SKIP" 2>/dev/null)
    fi
    if [ "$2" != delete ] && [ "$TR_SKIPPED" != yes ]; then
        threadrule_block "$1" "$2" >> "$WORK/text.new" || return 1
    fi
    commit_user "$WORK/text.new" || return 1
    TH_CUR=$(follow_mode)
    if [ "$TR_SKIPPED" = yes ]; then
        thread_gen_conf "$TH_CUR" || { err 'thread config regenerate failed'; return 1; }
        printf '提示：%s 使用 ACE 反作弊，会校验线程亲和性；已跳过 AppOptR 的 cpuset/线程绑定，避免启动闪退。\n' "$1" >&2
        printf 'ok\tthreadrule\t%s\t%s\tskipped\n' "$1" "$2"
        return 0
    fi
    # 立即并入 active.conf（保持 inode 覆盖，inotify 热载）
    thread_gen_conf "$TH_CUR" || { err 'thread config regenerate failed'; return 1; }
    printf 'ok\tthreadrule\t%s\t%s\n' "$1" "$2"
}

cmd_status() {
    printf 'info\tversion\t%s\n' "$(module_version)"
    printf 'info\tthread\t%s\n' "$(thread_report)"
    printf 'info\tthread_manage\t%s\n' "$(thread_manage_state)"
    TP=$(thread_profile)
    printf 'info\tthread_profile\t%s\n' "${TP:-none}"
    printf 'info\tmode\t%s\n' "$(follow_mode)"
    if [ -f "$MAIN_MODULE/module.prop" ]; then
        printf 'info\tmain_module\t已安装\n'
        MV_MAIN=$(awk -F '=' '$1=="version"{print $2;exit}' "$MAIN_MODULE/module.prop" 2>/dev/null)
        printf 'info\tmain_module_version\t%s\n' "${MV_MAIN:-unknown}"
    else
        printf 'info\tmain_module\t未安装\n'
        printf 'info\tmain_module_version\tnone\n'
    fi
    printf 'info\tengine\t%s\n' "$([ -x "$APPOpt_BIN" ] && printf 'AppOptR' || printf '缺失')"
    printf 'ok\tstatus\n'
}

[ "$#" -gt 0 ] || fail 'usage: control.sh status|apps|threadrules|thread on|off|threadrule PACKAGE PRESET'
CMD=$1; shift
case "$CMD:$#" in
    status:0|apps:0|threadrules:0) ;;
    thread:1) case "$1" in on|off) ;; *) fail 'invalid thread switch';; esac;;
    threadrule:2) valid_package "$1" || fail 'invalid package selector'
        case "$1" in '*'|'-') fail 'invalid package selector';; esac
        valid_thread_preset "$2" || fail 'invalid thread preset';;
    *) fail 'invalid command or argument count';;
esac
init
case "$CMD" in
    status) cmd_status;;
    apps) list_packages;;
    threadrules) if [ -f "$THREAD_USER" ] && [ ! -L "$THREAD_USER" ]; then cat "$THREAD_USER"; fi;;
    thread) cmd_thread "$@";;
    threadrule) cmd_threadrule "$@";;
esac
RC=$?
[ "$RC" = 0 ] || err "command failed: $CMD"
exit "$RC"
