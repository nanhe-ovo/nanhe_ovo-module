#!/system/bin/sh
# 线程模块开机服务 + 档位跟随（独立模块 nanhe_ovo_thread，引擎 AppOptR，SutoLiu，GPL-3.0）
# 不带参数：等待开机完成 → 按当前性能模式生成 active.conf → 拉起 AppOpt → 后台启动 watch 跟随循环。
# watch：每 3 秒读取一次主模块写入的 cur_powermode.txt，模式变化就重建 active.conf（AppOptR
#        的 inotify 立即热载），守护进程不在时重新拉起；crazy 档按开关做 core_ctl 保核。

MODDIR=$(cd "$(dirname "$0")/.." && pwd)
. "$MODDIR/script/libthread.sh"

read_mode() {
    RM=$(cat "$MODE_FILE" 2>/dev/null)
    case "$RM" in powersave|balance|performance|fast|crazy) printf '%s' "$RM";;
        *) printf performance;;
    esac
}

case "$1" in
    watch)
        BOOT=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
        case "$BOOT" in ''|*[!a-fA-F0-9-]*) BOOT=;; esac
        LAST=
        while :; do
            if [ -f "$THREAD_DISABLED" ]; then
                LAST=
                sleep 5
                continue
            fi
            MODE=$(read_mode)
            if [ "$MODE" != "$LAST" ]; then
                if thread_gen_conf "$MODE"; then
                    thread_log "线程档位跟随性能模式：$MODE"
                    if [ "$MODE" = crazy ] && [ -n "$BOOT" ]; then
                        if [ -f /data/adb/nanhe_ovo/corectl_pin_enabled ]; then
                            thread_corectl_pin "$BOOT" && thread_log '超频档：core_ctl 保核已开启'
                        fi
                    elif [ "$LAST" = crazy ] && [ -n "$BOOT" ]; then
                        thread_corectl_unpin "$BOOT" >/dev/null 2>&1 || :
                    fi
                    LAST=$MODE
                fi
            fi
            [ -n "$(thread_pid)" ] || thread_start
            sleep 3
        done
        ;;
    *)
        [ ! -f "$THREAD_DISABLED" ] || exit 0
        # 部分管理器解包会丢可执行位，运行前统一修复
        chmod 0755 "$APPOpt_BIN" "$MODDIR/bin/appopt/AppOpt-ebpf" 2>/dev/null
        # service.sh 里 initsvc 已等过 sys.boot_completed 与解锁，这里只做兜底等待
        i=0
        while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$i" -lt 10 ]; do
            i=$((i + 1))
            sleep 3
        done
        MODE=$(read_mode)
        thread_gen_conf "$MODE"
        thread_start
        thread_log "线程服务启动：档位 $MODE"
        ( sh "$MODDIR/script/thread_svc.sh" watch >/dev/null 2>&1 & echo $! > "$THREAD_WATCH_PID" )
        ;;
esac
