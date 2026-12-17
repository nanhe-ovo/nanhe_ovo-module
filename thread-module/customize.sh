#!/system/bin/sh
# 南何ovo · 线程（nanhe_ovo_thread）安装脚本（Magisk / KernelSU / APatch 通用）
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# 线程引擎 AppOptR（Author: SutoLiu，GPL-3.0，https://gitee.com/sutoliu/AppOptR）。

SKIPUNZIP=0
MODPATH="${MODPATH:-$MODDIR}"

# 安装器（Magisk/KernelSU）自带 ui_print 与 abort；仅在没有时提供本地回退。
type ui_print >/dev/null 2>&1 || ui_print() { echo "$1"; }
type abort >/dev/null 2>&1 || abort() { ui_print "$1"; exit 1; }

VERSION="$(awk -F '=' '$1 == "version" { print $2; exit }' "$MODPATH/module.prop" 2>/dev/null)"

note() { ui_print "- $1"; }

# --- 权限标准化 ---
# KernelSU / APatch 解包模块时不会还原 zip 里记录的可执行位，文件可能以 0644 落盘；
# 因此「校验」必须排在「授权」之后，否则会把权限缺失误判成文件缺失。
fix_perms() {
    for f in "$MODPATH"/bin/appopt/*; do
        [ -f "$f" ] || continue
        chown 0:0 "$f" 2>/dev/null
        chmod 0755 "$f" 2>/dev/null
    done
    for f in "$MODPATH"/customize.sh "$MODPATH"/*.sh "$MODPATH"/script/*.sh; do
        [ -f "$f" ] || continue
        chown 0:0 "$f" 2>/dev/null
        chmod 0755 "$f" 2>/dev/null
    done
    [ -f "$MODPATH/module.prop" ] && chmod 0644 "$MODPATH/module.prop" 2>/dev/null
    for f in "$MODPATH"/webroot/*; do
        [ -f "$f" ] && chmod 0644 "$f" 2>/dev/null
    done
    return 0
}

ui_print "* 南何ovo · 线程 ${VERSION} · AppOptR 线程调度（独立模块）"
ui_print "* 线程引擎：AppOptR（SutoLiu，GPL-3.0，gitee.com/sutoliu/AppOptR）"
ui_print "* 线程档位跟随主模块「南何ovo」的当前性能模式自动切换"
ui_print ""

# --- 架构检查：AppOptR 二进制为 aarch64 ---
ABI="$(getprop ro.product.cpu.abi 2>/dev/null)"
case "$ABI" in
    arm64*) note "架构 ${ABI}，符合要求" ;;
    *) abort "! 需要 arm64-v8a 设备，当前为 [${ABI}]" ;;
esac

fix_perms

# --- 线程引擎（AppOptR，GPL-3.0）---
[ -s "$MODPATH/bin/appopt/AppOpt" ] || abort "! 模块内缺少线程引擎 bin/appopt/AppOpt，安装包不完整（请用完整 zip 重刷）"
chmod 0755 "$MODPATH/bin/appopt/AppOpt" "$MODPATH/bin/appopt/AppOpt-ebpf" 2>/dev/null
"$MODPATH/bin/appopt/AppOpt" -v >/dev/null 2>&1 || abort "! 线程引擎 AppOpt 无法执行（二进制损坏或与本机不兼容）"

for p in powersave balance performance fast crazy; do
    [ -s "$MODPATH/appopt/appopt_$p.conf" ] || abort "! 模块内缺少 appopt/appopt_$p.conf，安装包不完整"
done
[ -s "$MODPATH/script/control.sh" ] || abort "! 模块内缺少 WebUI 后端 script/control.sh"
[ -f "$MODPATH/webroot/index.html" ] || abort "! 模块内缺少 WebUI 页面，安装包不完整"
[ -s "$MODPATH/script/libtopo.sh" ] || abort "! 模块内缺少 script/libtopo.sh，安装包不完整"

# --- 运行时目录（保留既有单应用线程规则）---
mkdir -p /data/adb/nanhe_ovo_thread || abort "! 无法创建 /data/adb/nanhe_ovo_thread"
chmod 0700 /data/adb/nanhe_ovo_thread 2>/dev/null

# 旧版内置线程引擎留下的单应用线程规则（/data/adb/nanhe_ovo/thread/user.conf）在这里沿用：
# 规则格式相同，首次安装本模块时复制过来，之后两处互不影响。
if [ -f /data/adb/nanhe_ovo/thread/user.conf ] && [ ! -L /data/adb/nanhe_ovo/thread/user.conf ] &&
   [ ! -f /data/adb/nanhe_ovo_thread/thread/user.conf ]; then
    mkdir -p /data/adb/nanhe_ovo_thread/thread 2>/dev/null
    if cp -f /data/adb/nanhe_ovo/thread/user.conf /data/adb/nanhe_ovo_thread/thread/user.conf 2>/dev/null; then
        chmod 0600 /data/adb/nanhe_ovo_thread/thread/user.conf 2>/dev/null
        note "已沿用旧版主模块的单应用线程规则 user.conf"
    fi
fi

# --- 主模块检查（只提示，不阻断）---
if [ -f /data/adb/modules/nanhe_ovo/module.prop ]; then
    note "检测到主模块「南何ovo」，线程档位将跟随它的当前性能模式切换"
else
    ui_print "! 未检测到主模块「南何ovo」（nanhe_ovo）：本模块仍可独立运行，线程档位固定为 performance"
fi

# --- SELinux 上下文 ---
if type chcon >/dev/null 2>&1; then
    find "$MODPATH/bin" "$MODPATH/script" -type f 2>/dev/null | while read -r f; do
        chcon u:object_r:system_file:s0 "$f" 2>/dev/null
    done
fi

ui_print ""
ui_print "* 安装完成，重启后线程引擎自动启动"
ui_print "* 打开 WebUI：KernelSU / APatch 管理器 → 模块 → 南何ovo · 线程 → 打开 WebUI"
ui_print "* WebUI 可开关线程调度、为单个应用绑定线程预设（界面 / 游戏 / 后台 / 全核）"
ui_print "* 三角洲行动等 ACE 反作弊游戏会自动跳过线程绑定，避免启动闪退"
ui_print "* 需要主模块「南何ovo」v1.14.0 或更新版本配合（主模块不再内置线程引擎）"
