#!/system/bin/sh
# 南何ovo · 线程（nanhe_ovo_thread）开机服务：拉起 AppOptR 线程引擎并跟随主模块模式切换
MODDIR=${0%/*}
sh "$MODDIR/script/thread_svc.sh"
