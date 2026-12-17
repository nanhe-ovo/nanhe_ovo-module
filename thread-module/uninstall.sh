#!/system/bin/sh
# 南何ovo · 线程（nanhe_ovo_thread）卸载脚本：
# 卸载时停止 AppOptR 线程引擎、清理 cpuset 分组与运行时数据；不触碰主模块 nanhe_ovo 的任何文件。
MODDIR=${0%/*}

wait_until_login() {
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do
        sleep 2
    done
    while [ ! -d "/sdcard/Android" ]; do
        sleep 1
    done
}

on_remove() {
    wait_until_login
    # 停止线程引擎（AppOptR，GPL-3.0）并清理 cpuset 分组
    APPOpt_PID=$(pidof AppOpt 2>/dev/null)
    case "$APPOpt_PID" in ''|*[!0-9' ']*) ;; *) kill $APPOpt_PID 2>/dev/null;; esac
    if [ -d /dev/cpuset/nanhe_opt ]; then
        rmdir /dev/cpuset/nanhe_opt/* 2>/dev/null
        rmdir /dev/cpuset/nanhe_opt 2>/dev/null
    fi
    # 停止档位跟随循环（thread_svc.sh watch）
    WP=$(cat /data/adb/nanhe_ovo_thread/thread_watch.pid 2>/dev/null)
    case "$WP" in ''|*[!0-9]*) ;; *) kill "$WP" 2>/dev/null;; esac
    rm -rf /data/adb/nanhe_ovo_thread
}
on_remove &
exit 0
