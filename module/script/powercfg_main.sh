#!/system/bin/sh
#
# Copyright (C) 2021-2022 Matt Yang
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#

BASEDIR="$(dirname $(readlink -f "$0"))"
. $BASEDIR/pathinfo.sh

action="$1"
RUNTIME=/data/adb/nanhe_ovo
AUTO_FILE=$RUNTIME/auto_tune
MANUAL_FILE=$RUNTIME/manual_mode

# 手动档位：写 manual_mode 并关闭自动调频，game_watch 才会一直保持这个档位。
lock_manual() {
    mkdir -p "$RUNTIME" 2>/dev/null
    printf '%s\n' "$1" >"$MANUAL_FILE" 2>/dev/null || :
    printf 'off\n' >"$AUTO_FILE" 2>/dev/null || :
}

case "$1" in
"powersave" | "balance" | "performance" | "fast" | "crazy")
    echo "$1" >"$USER_PATH/cur_powermode.txt"
    lock_manual "$1" ;;
"auto")
    # 自动调频：开启开关，基线档位写 performance（由 game_watch 按负载/温度动态调整）。
    mkdir -p "$RUNTIME" 2>/dev/null
    printf 'on\n' >"$AUTO_FILE" 2>/dev/null || :
    rm -f "$MANUAL_FILE" 2>/dev/null || :
    echo "performance" >"$USER_PATH/cur_powermode.txt" ;;
"pedestal") echo "performance" >"$USER_PATH/cur_powermode.txt"; lock_manual performance ;;
"init") echo "performance" >"$USER_PATH/cur_powermode.txt" ;;
*) echo "Failed to apply unknown action '$1'." ;;
esac

case "$1" in
    powersave|balance|performance|fast|crazy)
        sh "$BASEDIR/cpu_policy.sh" apply "$1" >/dev/null 2>&1 || :;;
    auto|init) sh "$BASEDIR/cpu_policy.sh" apply performance >/dev/null 2>&1 || :;;
esac

case "$1" in
    powersave|balance|performance|fast|crazy)
        sh "$BASEDIR/gpu_profile.sh" "$1" >/dev/null 2>&1 || :;;
    auto|init) sh "$BASEDIR/gpu_profile.sh" performance >/dev/null 2>&1 || :;;
esac
