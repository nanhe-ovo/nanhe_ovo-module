#!/usr/bin/env python3
"""打包 南何ovo：主模块 zip、独立线程模块 zip（nanhe_ovo_thread）与源码 zip。可复现：固定时间戳、排序、固定权限。"""
import os
import re
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MODULE = ROOT / "module"
THREAD = ROOT / "thread-module"
DIST = ROOT / "dist"
STAMP = (2026, 12, 17, 0, 0, 0)
VERSION = "v1.14.0"
BUILD = "202612171"
ZIP_NAME = f"nanhe_ovo-{VERSION}-{BUILD}.zip"
SRC_NAME = f"nanhe_ovo-src-{VERSION}.zip"

TEXT_EXT = {".sh", ".prop", ".md", ".json", ".txt", ".html", ".css", ".js", ".cjs", ".py", ".xml", ".tsv", ".list", ".conf", ".yaml", ".yml"}
MAIN_EXEC = {"bin/busybox/busybox", "META-INF/com/google/android/update-binary"}
THREAD_EXEC = {"bin/appopt/AppOpt", "bin/appopt/AppOpt-ebpf", "META-INF/com/google/android/update-binary"}

# 主模块 v1.14.0 起不得再内置的任何线程引擎文件/目录
MAIN_THREAD_FORBIDDEN = ("appopt", "bin/appopt", "script/libthread.sh", "script/libtopo.sh", "script/thread_svc.sh", "thread_skip.list")


def payload(path: Path) -> bytes:
    """文本文件统一写 LF；二进制原样写入。"""
    data = path.read_bytes()
    if path.suffix.lower() in TEXT_EXT or path.name in ("NOTICE", "LICENSE", "module.prop"):
        return data.replace(b"\r\n", b"\n")
    return data


def mode_for(rel: str, exec_files) -> int:
    if rel in exec_files:
        return 0o755
    if rel.endswith(".sh"):
        return 0o755
    return 0o644


def check_text(path: Path, rel: str) -> None:
    if path.suffix.lower() not in TEXT_EXT and path.name not in ("NOTICE", "LICENSE", "module.prop"):
        return
    data = path.read_bytes()
    if data.startswith(b"\xef\xbb\xbf"):
        raise SystemExit(f"[FAIL] {rel} 带 UTF-8 BOM")
    if b"\r\n" in data:
        raise SystemExit(f"[FAIL] {rel} 含 CRLF，必须是 LF")
    if rel.endswith(".sh") and not data.startswith(b"#!/system/bin/sh"):
        raise SystemExit(f"[FAIL] {rel} 缺少 #!/system/bin/sh")


def collect(extra_roots=None, include_module=True, include_thread=False, exec_files=MAIN_EXEC, base_dir=None):
    entries = []
    if include_module:
        for path in sorted(MODULE.rglob("*")):
            if path.is_dir():
                continue
            rel = path.relative_to(MODULE).as_posix()
            entries.append((rel, path, mode_for(rel, exec_files)))
    if include_thread:
        for path in sorted(THREAD.rglob("*")):
            if path.is_dir():
                continue
            rel = path.relative_to(THREAD).as_posix()
            entries.append((rel, path, mode_for(rel, THREAD_EXEC)))
    if extra_roots:
        for base, prefix, skip in extra_roots:
            for path in sorted(Path(base).rglob("*")):
                if path.is_dir() or any(part in skip for part in path.relative_to(base).parts):
                    continue
                rel = (Path(prefix) / path.relative_to(base)).as_posix()
                entries.append((rel, path, mode_for(path.relative_to(base).as_posix(), set())))
    return entries


def write_zip(target: Path, entries):
    target.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for rel, path, mode in entries:
            info = zipfile.ZipInfo(rel, date_time=STAMP)
            info.external_attr = (mode | 0o100000) << 16
            info.create_system = 3
            info.compress_type = zipfile.ZIP_DEFLATED
            zf.writestr(info, payload(path))
    return target


def thread_version() -> str:
    prop = (THREAD / "module.prop").read_text(encoding="utf-8")
    m = re.search(r"^version=(.+)$", prop, flags=re.M)
    return m.group(1).strip() if m else "v0.0.0"


def check_profiles():
    """配置门禁：功率墙必须有限、fast 不弱于 performance；线程规则归线程模块且不能有空掩码。"""
    import json
    problems = []
    for p in sorted((MODULE / "config").glob("*.json")):
        data = json.loads(p.read_text(encoding="utf-8"))
        presets = data.get("presets") or {}
        fast = (presets.get("fast") or {}).get("*") or {}
        perf = (presets.get("performance") or {}).get("*") or {}
        for mode, block in (("fast", fast), ("performance", perf)):
            for key in ("cpu.slowLimitPower", "cpu.fastLimitPower", "cpu.fastLimitCapacity"):
                if key not in block:
                    problems.append(f"{p.name}: {mode} 缺少 {key}")
        if "cpu.fastLimitPower" not in fast or "cpu.fastLimitPower" not in perf:
            continue
        f = float(fast["cpu.fastLimitPower"])
        q = float(perf["cpu.fastLimitPower"])
        cap = float(fast.get("cpu.fastLimitCapacity") or 0)
        ddr = fast.get("sysfs.ddrMin")
        # 999 表示不限制，会让大核/DDR 先拉满再靠硬件硬夹，禁止再进包。
        if f >= 999 or q >= 999:
            problems.append(f"{p.name}: performance/fast 仍有无限制功率墙 999")
        if f <= 0 or q <= 0:
            problems.append(f"{p.name}: 功率墙必须大于 0")
        if f < q:
            problems.append(f"{p.name}: fast 功率墙 {f} 低于 performance {q}")
        if cap <= 0:
            problems.append(f"{p.name}: fast 算力容量为 0（会压制核心上线）")
        if cap > 60:
            problems.append(f"{p.name}: fast 算力容量 {cap} 过高（上限 60）")
        if ddr is not None:
            try:
                if int(str(ddr)) > 5_500_000_000:
                    problems.append(f"{p.name}: DDR 下限 {ddr} 超过 5.5GB/s")
            except ValueError:
                problems.append(f"{p.name}: DDR 下限不是整数")
    # 线程引擎已拆到 thread-module/：主模块内不得残留任何线程文件
    for rel in MAIN_THREAD_FORBIDDEN:
        if (MODULE / rel).exists():
            problems.append(f"module/{rel} 仍存在；v1.14.0 起线程引擎只允许在 thread-module/")
    for p in sorted((THREAD / "appopt").glob("appopt_*.conf")):
        for i, line in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
            text = line.strip()
            if not text or text.startswith("#") or "=" not in text:
                continue
            body = text.split("=", 1)[1].split("{")[0].strip()
            if body == "":
                problems.append(f"thread-module/{p.name}:{i} 规则 spec 为空")
    for mode in ("powersave", "balance", "performance", "fast", "crazy"):
        if not (THREAD / "appopt" / f"appopt_{mode}.conf").is_file():
            problems.append(f"thread-module 缺少 appopt/appopt_{mode}.conf")
    if not (THREAD / "thread_skip.list").is_file():
        problems.append("thread-module 缺少 thread_skip.list（ACE 跳过名单）")
    if (MODULE / "game.list").is_file() and (THREAD / "game.list").is_file():
        if (MODULE / "game.list").read_bytes() != (THREAD / "game.list").read_bytes():
            problems.append("thread-module/game.list 与 module/game.list 不一致（执行 cp module/game.list thread-module/game.list）")
    return problems


def check_cpu_policy():
    """CPU 策略门禁：表必须由生成器产生、覆盖全部有功耗模型的配置，且不再带 uperf 二进制。"""
    problems = []
    table = MODULE / "cpu_profiles.tsv"
    if not table.is_file():
        return ["缺少 module/cpu_profiles.tsv（运行 tools/gen_cpu_profiles.py）"]
    lines = [l for l in table.read_text(encoding="utf-8").splitlines() if l and not l.startswith("#")]
    if not lines:
        problems.append("cpu_profiles.tsv 为空")
    socs = set()
    modes = set()
    for line in lines:
        cells = line.split("\t")
        if len(cells) < 5:
            problems.append("cpu_profiles.tsv 存在列数不足的行")
            break
        socs.add(cells[0])
        modes.add(cells[1])
    expected_modes = {"powersave", "balance", "performance", "fast", "crazy"}
    if modes != expected_modes:
        problems.append(f"cpu_profiles.tsv 模式不全：{sorted(modes)}")
    import json
    for p in sorted((MODULE / "config").glob("*.json")):
        data = json.loads(p.read_text(encoding="utf-8"))
        models = ((data.get("modules") or {}).get("cpu") or {}).get("powerModel") or []
        if models and p.stem not in socs:
            problems.append(f"cpu_profiles.tsv 缺少 {p.stem}（配置有 powerModel）")
    if (MODULE / "bin/uperf").exists():
        problems.append("module/bin/uperf 仍存在；v1.11.0 起不得内置 uperf")
    if (MODULE / "script/libuperf.sh").exists():
        problems.append("module/script/libuperf.sh 仍存在；v1.11.0 起不得依赖 uperf")
    if not (MODULE / "script/cpu_policy.sh").is_file():
        problems.append("缺少 script/cpu_policy.sh")
    return problems


def verify_zip(zip_path: Path, *, kind: str):
    """校验 zip 结构、权限与 module.prop。kind = main / thread。"""
    problems = []
    with zipfile.ZipFile(zip_path) as zf:
        names = zf.namelist()
        if "module.prop" not in names:
            problems.append(f"{zip_path.name}: 缺少 module.prop")
        if "customize.sh" not in names:
            problems.append(f"{zip_path.name}: 缺少 customize.sh")
        if not any(n.startswith("META-INF/com/google/android/") for n in names):
            problems.append(f"{zip_path.name}: 缺少 META-INF 刷入入口")
        if kind == "main":
            for need in ("cpu_profiles.tsv", "script/cpu_policy.sh", "script/control.sh", "webroot/index.html", "webroot/glass.js"):
                if need not in names:
                    problems.append(f"{zip_path.name}: 缺少 {need}")
            if "bin/uperf" in names:
                problems.append(f"{zip_path.name}: 安装包内仍有 bin/uperf")
            for bad in MAIN_THREAD_FORBIDDEN:
                if any(n == bad or n.startswith(bad + "/") for n in names):
                    problems.append(f"{zip_path.name}: 主模块包含线程引擎文件 {bad}（应只在 nanhe_ovo_thread 包）")
        else:
            for need in ("bin/appopt/AppOpt", "bin/appopt/AppOpt-ebpf", "appopt/LICENSE-GPL3.txt", "thread_skip.list",
                         "script/control.sh", "script/libthread.sh", "script/thread_svc.sh", "script/libtopo.sh",
                         "webroot/index.html", "NOTICE"):
                if need not in names:
                    problems.append(f"{zip_path.name}: 缺少 {need}")
            for mode in ("powersave", "balance", "performance", "fast", "crazy"):
                if f"appopt/appopt_{mode}.conf" not in names:
                    problems.append(f"{zip_path.name}: 缺少 appopt/appopt_{mode}.conf")
            for bad in ("bin/busybox/busybox", "script/cpu_policy.sh", "script/game_watch.sh", "config"):
                if any(n == bad or n.startswith(bad + "/") for n in names):
                    problems.append(f"{zip_path.name}: 线程模块不应包含 {bad}")
        for n in names:
            info = zf.getinfo(n)
            mode = (info.external_attr >> 16) & 0o777
            if info.is_dir():
                continue
            if mode not in (0o644, 0o755):
                problems.append(f"{n} 权限异常 {oct(mode)}")
            if n.endswith(".sh") and mode != 0o755:
                problems.append(f"{n} 脚本不是 755")
            if n in ("bin/appopt/AppOpt", "bin/appopt/AppOpt-ebpf") and mode != 0o755:
                problems.append(f"{n} 不是 755")
        props = zf.read("module.prop").decode("utf-8")
        for key in ("id=", "name=", "version=", "versionCode=", "author=", "description="):
            if key not in props:
                problems.append(f"module.prop 缺少 {key}")
        want_id = "id=nanhe_ovo\n" if kind == "main" else "id=nanhe_ovo_thread\n"
        if want_id not in props:
            problems.append(f"{zip_path.name}: module.prop 的 id 不是 {want_id.strip()}")
        if kind == "main" and f"version={VERSION}\n" not in props:
            problems.append(f"{zip_path.name}: module.prop version 不是 {VERSION}")
    return problems


def main():
    # JSON 是唯一配置源：每次打包前重生成 CPU 表，避免表和配置漂移。
    subprocess.run([sys.executable, str(ROOT / "tools/gen_cpu_profiles.py")], check=True)
    DIST.mkdir(parents=True, exist_ok=True)
    tv = thread_version()
    thread_zip_name = f"nanhe_ovo_thread-{tv}-{BUILD}.zip"
    problems = []

    main_entries = collect()
    for rel, path, _ in main_entries:
        check_text(path, rel)
    thread_entries = collect(include_module=False, include_thread=True)
    for rel, path, _ in thread_entries:
        check_text(path, "thread-module/" + rel)
    problems += check_cpu_policy()
    for rel in ("tests/shell/run-tests.sh", "tests/shell/thread-tests.sh"):
        path = ROOT / rel
        data = path.read_bytes()
        if data.startswith(b"\xef\xbb\xbf") or b"\r\n" in data:
            raise SystemExit(f"[FAIL] {rel} 必须是 UTF-8 无 BOM 且 LF 换行")
        if not data.startswith(b"#!/usr/bin/env bash"):
            raise SystemExit(f"[FAIL] {rel} 缺少 shebang")
    problems += check_profiles()
    sizes = sum(p.stat().st_size for _, p, _ in main_entries)
    print(f"主模块文件 {len(main_entries)} 个，未压缩 {sizes // 1024} KB")
    tsizes = sum(p.stat().st_size for _, p, _ in thread_entries)
    print(f"线程模块文件 {len(thread_entries)} 个，未压缩 {tsizes // 1024} KB")

    module_zip = write_zip(DIST / ZIP_NAME, main_entries)
    problems += verify_zip(module_zip, kind="main")
    thread_zip = write_zip(DIST / thread_zip_name, thread_entries)
    problems += verify_zip(thread_zip, kind="thread")

    src_entries = collect([(MODULE, "nanhe_ovo/module", ()), (THREAD, "nanhe_ovo/thread-module", ()),
                           (ROOT / "tests", "nanhe_ovo/tests", ("__pycache__", "shell/tmp")),
                           (ROOT / "tools", "nanhe_ovo/tools", ("__pycache__",))], include_module=False)
    src_entries += [(f"nanhe_ovo/{n}", ROOT / n, 0o644) for n in ("README.md", "package.json", "update.json", "module.yaml", "docs/CHANGELOG.md") if (ROOT / n).exists()]
    src_zip = write_zip(DIST / SRC_NAME, src_entries)

    cfg_count = len(list((MODULE / "config").glob("*.json")))
    print(f"平台配置 {cfg_count} 个")
    for p in (module_zip, thread_zip, src_zip):
        print(f"输出 {p.name}  {p.stat().st_size // 1024} KB")
    if problems:
        for p in problems:
            print("[FAIL]", p)
        sys.exit(1)
    print("PASS 打包校验：入口、module.prop、权限、线程拆分门禁全部正常")


if __name__ == "__main__":
    main()