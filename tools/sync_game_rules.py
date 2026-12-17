#!/usr/bin/env python3
"""按 game.list 同步线程规则与分应用模式。

用法：python3 tools/sync_game_rules.py [--check]

做的事（幂等）：
1. module/config/perapp_powermode.txt：名单内没有显式规则的游戏补 `包名 fast`
   （规则行必须排在 `- powersave` / `* balance` 之前）。
2. thread-module/appopt/appopt_<mode>.conf：名单内、且不在 thread_skip.list 的游戏，
   按各档线程落点模板补包级块（已存在的包不动）。v1.14.0 起线程规则已迁至独立线程模块。

--check 只报告缺口，不写文件；返回码 1 表示有缺口。
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MODULE = ROOT / "module"
THREAD = ROOT / "thread-module"

# 各档线程落点：main / gfx / render / rhi
LAYOUT = {
    "powersave": dict(main="hp-core", gfx="p-core", render="p-core", rhi="p-core"),
    "balance": dict(main="hp2-core", gfx="p-core,hp-core", render="p-core", rhi="p-core,hp-core"),
    "performance": dict(main="hp2-core", gfx="p-core,hp-core", render="p-core,hp-core", rhi="p-core,hp-core"),
    "fast": dict(main="hp2-core", gfx="hp2-core", render="hp2-core", rhi="hp2-core"),
    "crazy": dict(main="hp-core", gfx="hp-core", render="hp-core", rhi="hp-core"),
}
MODES = list(LAYOUT)


def read_games():
    games = []
    for line in (MODULE / "game.list").read_text(encoding="utf-8").splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        parts = line.split("\t")
        games.append((parts[0].strip(), parts[1].strip() if len(parts) > 1 else parts[0].strip()))
    return games


def read_skip():
    skip = set()
    for line in (THREAD / "thread_skip.list").read_text(encoding="utf-8").splitlines():
        item = line.split("#")[0].strip()
        if item:
            skip.add(item)
    return skip


def block(pkg, name, mode):
    lay = LAYOUT[mode]
    body = [
        f"\tUnityMain={lay['main']}",
        f"\tGameThread={lay['main']}",
        f"\tUnityGfxDeviceW={lay['gfx']}",
        f"\tRenderThread*={lay['render']}",
        f"\tRHIThread={lay['rhi']}",
        "\tThread-*=e-core,p-core",
        "\tJob.worker*=e-core,p-core",
        "\tTaskGraphNP*=e-core,p-core",
        "\tFAsyncLoading=e-core",
        "\tAudioTrack=e-core",
        "\tbinder*=e-core",
    ]
    return "\n".join([f"# {name}", f"{pkg}=e-core,p-core {{", *body, "}"])


def sync_perapp(games, check):
    path = MODULE / "config" / "perapp_powermode.txt"
    lines = path.read_text(encoding="utf-8").splitlines()
    have = set()
    for line in lines:
        s = line.strip()
        if not s or s.startswith("#") or s.startswith("-") or s.startswith("*"):
            continue
        have.add(s.split()[0])
    missing = [(p, n) for p, n in games if p not in have]
    if not missing:
        return []
    if check:
        return [f"perapp_powermode.txt 缺少 {p}" for p, _ in missing]
    # 插到第一条默认规则（- / *）之前
    insert_at = len(lines)
    for i, line in enumerate(lines):
        s = line.strip()
        if s.startswith("-") or s.startswith("*"):
            insert_at = i
            break
    add = []
    for pkg, _ in missing:
        add.append(f"{pkg} fast")
    add.append("")
    lines[insert_at:insert_at] = add
    path.write_text("\n".join(lines) + ("\n" if not lines[-1] == "" else ""), encoding="utf-8")
    return [f"perapp_powermode.txt 补 {len(missing)} 条"]


def sync_appopt(games, skip, check):
    reports = []
    for mode in MODES:
        path = THREAD / "appopt" / f"appopt_{mode}.conf"
        text = path.read_text(encoding="utf-8")
        present = set(re.findall(r"^([A-Za-z0-9_.]+)=e-core,p-core \{", text, flags=re.M))
        missing = [(p, n) for p, n in games if p not in present and p not in skip]
        if not missing:
            continue
        if check:
            reports += [f"appopt_{mode}.conf 缺少 {p}" for p, _ in missing]
            continue
        chunks = [text.rstrip("\n"), ""]
        for pkg, name in missing:
            chunks.append(block(pkg, name, mode))
            chunks.append("")
        path.write_text("\n".join(chunks).rstrip("\n") + "\n", encoding="utf-8")
        reports.append(f"appopt_{mode}.conf 补 {len(missing)} 个包级块")
    return reports


def main():
    check = "--check" in sys.argv[1:]
    games = read_games()
    skip = read_skip()
    reports = []
    reports += sync_perapp(games, check)
    reports += sync_appopt(games, skip, check)
    if not reports:
        print(f"已是最新：{len(games)} 个游戏，跳过名单 {len(skip)} 个")
        return 0
    for line in reports:
        print(line)
    return 1 if check else 0


if __name__ == "__main__":
    sys.exit(main())
