#!/usr/bin/env python3
"""打包 南何ovo：模块 zip（可刷入）与源码 zip。可复现：固定时间戳、排序、固定权限。"""
import os
import re
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MODULE = ROOT / "module"
DIST = ROOT / "dist"
STAMP = (2026, 12, 10, 0, 0, 0)
VERSION = "v1.13.1"
BUILD = "202612101"
ZIP_NAME = f"nanhe_ovo-{VERSION}-{BUILD}.zip"
SRC_NAME = f"nanhe_ovo-src-{VERSION}.zip"

TEXT_EXT = {".sh", ".prop", ".md", ".json", ".txt", ".html", ".css", ".js", ".cjs", ".py", ".xml"}
EXEC_FILES = {"bin/busybox/busybox", "bin/appopt/AppOpt", "bin/appopt/AppOpt-ebpf", "META-INF/com/google/android/update-binary"}


def payload(path: Path) -> bytes:
    """文本文件统一写 LF；二进制原样写入。"""
    data = path.read_bytes()
    if path.suffix.lower() in TEXT_EXT:
        return data.replace(b"\r\n", b"\n")
    return data


def mode_for(rel: str) -> int:
    if rel in EXEC_FILES:
        return 0o755
    if rel.endswith(".sh"):
        return 0o755
    return 0o644


def check_text(rel: str) -> None:
    path = MODULE / rel
    if path.suffix.lower() not in TEXT_EXT:
        return
    data = path.read_bytes()
    if data.startswith(b"\xef\xbb\xbf"):
        raise SystemExit(f"[FAIL] {rel} 带 UTF-8 BOM")
    if b"\r\n" in data:
        raise SystemExit(f"[FAIL] {rel} 含 CRLF，必须是 LF")
    if rel.endswith(".sh") and not data.startswith(b"#!/system/bin/sh"):
        raise SystemExit(f"[FAIL] {rel} 缺少 #!/system/bin/sh")


def collect(extra_roots=None, include_module=True):
    entries = []
    if include_module:
        for path in sorted(MODULE.rglob("*")):
            if path.is_dir():
                continue
            rel = path.relative_to(MODULE).as_posix()
            entries.append((rel, path, mode_for(rel)))
    if extra_roots:
        for base, prefix, skip in extra_roots:
            for path in sorted(Path(base).rglob("*")):
                if path.is_dir() or any(part in skip for part in path.relative_to(base).parts):
                    continue
                rel = (Path(prefix) / path.relative_to(base)).as_posix()
                entries.append((rel, path, mode_for(path.relative_to(base).as_posix())))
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


def check_profiles():
    """配置门禁：功率墙必须有限、fast 不弱于 performance、线程规则不能以空掩码收尾。"""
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
    for p in sorted((MODULE / "appopt").glob("appopt_*.conf")):
        for i, line in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
            text = line.strip()
            if not text or text.startswith("#") or "=" not in text:
                continue
            body = text.split("=", 1)[1].split("{")[0].strip()
            if body == "":
                problems.append(f"{p.name}:{i} 规则 spec 为空")
    if not (MODULE / "thread_skip.list").is_file():
        problems.append("缺少 thread_skip.list（ACE 跳过名单）")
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


def verify(zip_path: Path):
    problems = []
    with zipfile.ZipFile(zip_path) as zf:
        names = zf.namelist()
        if "module.prop" not in names:
            problems.append("缺少 module.prop")
        if "customize.sh" not in names:
            problems.append("缺少 customize.sh")
        if "cpu_profiles.tsv" not in names:
            problems.append("缺少 cpu_profiles.tsv")
        if "script/cpu_policy.sh" not in names:
            problems.append("缺少 script/cpu_policy.sh")
        if "bin/uperf" in names:
            problems.append("安装包内仍有 bin/uperf")
        if not any(n.startswith("META-INF/com/google/android/") for n in names):
            problems.append("缺少 META-INF 刷入入口")
        for n in names:
            info = zf.getinfo(n)
            mode = (info.external_attr >> 16) & 0o777
            if info.is_dir():
                continue
            if mode not in (0o644, 0o755):
                problems.append(f"{n} 权限异常 {oct(mode)}")
            if n.endswith(".sh") and mode != 0o755:
                problems.append(f"{n} 脚本不是 755")
        props = zf.read("module.prop").decode("utf-8")
        for key in ("id=", "name=", "version=", "versionCode=", "author=", "description="):
            if key not in props:
                problems.append(f"module.prop 缺少 {key}")
        if "id=nanhe_ovo" not in props:
            problems.append("module.prop 的 id 不是 nanhe_ovo")
    return problems


def main():
    # JSON 是唯一配置源：每次打包前重生成 CPU 表，避免表和配置漂移。
    subprocess.run([sys.executable, str(ROOT / "tools/gen_cpu_profiles.py")], check=True)
    DIST.mkdir(parents=True, exist_ok=True)
    entries = collect()
    problems = []
    for rel, _, _ in entries:
        check_text(rel)
    problems += check_cpu_policy()
    for rel in ("tests/shell/run-tests.sh",):
        path = ROOT / rel
        data = path.read_bytes()
        if data.startswith(b"\xef\xbb\xbf") or b"\r\n" in data:
            raise SystemExit(f"[FAIL] {rel} 必须是 UTF-8 无 BOM 且 LF 换行")
        if not data.startswith(b"#!/usr/bin/env bash"):
            raise SystemExit(f"[FAIL] {rel} 缺少 shebang")
    problems += check_profiles()
    sizes = sum(p.stat().st_size for _, p, _ in entries)
    print(f"模块文件 {len(entries)} 个，未压缩 {sizes // 1024} KB")

    module_zip = write_zip(DIST / ZIP_NAME, entries)
    problems += verify(module_zip)

    src_entries = collect([(MODULE, "nanhe_ovo/module", ()), (ROOT / "tests", "nanhe_ovo/tests", ("__pycache__", "shell/tmp")),
                           (ROOT / "tools", "nanhe_ovo/tools", ("__pycache__",))], include_module=False)
    src_entries += [(f"nanhe_ovo/{n}", ROOT / n, 0o644) for n in ("README.md", "package.json", "update.json", "module.yaml", "docs/CHANGELOG.md") if (ROOT / n).exists()]
    src_zip = write_zip(DIST / SRC_NAME, src_entries)

    cfg_count = len(list((MODULE / "config").glob("*.json")))
    print(f"平台配置 {cfg_count} 个")
    for p in (module_zip, src_zip):
        print(f"输出 {p.name}  {p.stat().st_size // 1024} KB")
    if problems:
        for p in problems:
            print("[FAIL]", p)
        sys.exit(1)
    print("PASS 打包校验：入口、module.prop、权限全部正常")


if __name__ == "__main__":
    main()
