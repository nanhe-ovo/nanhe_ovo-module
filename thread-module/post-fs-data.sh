#!/system/bin/sh
# 解包时可能丢失可执行位：开机早期先补一次，保证 AppOptR 引擎与脚本能启动
MODDIR=${0%/*}
chmod 0755 "$MODDIR"/bin/appopt/AppOpt "$MODDIR"/bin/appopt/AppOpt-ebpf "$MODDIR"/script/*.sh 2>/dev/null
