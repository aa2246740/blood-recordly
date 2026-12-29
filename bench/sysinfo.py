"""收集仓库版本、硬件环境、编译器与动态库元信息（仅使用 Python 3.9+ 标准库）。"""

from __future__ import annotations

import datetime
import hashlib
import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional


def _run_text(
    cmd: List[str],
    cwd: Optional[Path] = None,
    env: Optional[Dict[str, str]] = None,
    timeout: float = 10.0,
) -> Optional[str]:
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(cwd) if cwd is not None else None,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0:
        return None
    out = proc.stdout.strip()
    return out if out else None


def file_sha256(path: Path) -> Optional[str]:
    if not path.is_file():
        return None
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def _run_cmd_result(
    cmd: List[str],
    cwd: Optional[Path] = None,
    env: Optional[Dict[str, str]] = None,
    timeout: float = 10.0,
) -> Optional[str]:
    """执行命令，仅在成功（exit 0）时返回原始输出（空输出返回空字符串而非 None）。"""
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(cwd) if cwd is not None else None,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0:
        return None
    return proc.stdout


def collect_git_info(repo_root: Path) -> Dict[str, Any]:
    sha = _run_text(["git", "rev-parse", "HEAD"], cwd=repo_root) or "unknown"
    short_sha = sha[:8] if sha != "unknown" else "unknown"
    branch = _run_text(["git", "rev-parse", "--abbrev-ref", "HEAD"], cwd=repo_root) or "unknown"
    status_raw = _run_cmd_result(["git", "status", "--porcelain"], cwd=repo_root)
    dirty: Optional[bool]
    if status_raw is None:
        dirty = None
    else:
        dirty = len(status_raw.strip()) > 0
    return {
        "sha": sha,
        "short_sha": short_sha,
        "branch": branch,
        "dirty": dirty,
    }


def collect_machine_info() -> Dict[str, Any]:
    cpu_brand = _run_text(["sysctl", "-n", "machdep.cpu.brand_string"]) or platform.processor() or "unknown"
    ncpu_str = _run_text(["sysctl", "-n", "hw.ncpu"])
    mem_str = _run_text(["sysctl", "-n", "hw.memsize"])
    macos_ver = _run_text(["sw_vers", "-productVersion"]) or platform.mac_ver()[0] or "unknown"
    macos_build = _run_text(["sw_vers", "-buildVersion"]) or "unknown"
    return {
        "os": platform.system(),
        "os_release": platform.release(),
        "macos_product_version": macos_ver,
        "macos_build_version": macos_build,
        "arch": platform.machine(),
        "cpu_brand": cpu_brand,
        "cpu_count": int(ncpu_str) if ncpu_str and ncpu_str.isdigit() else (os.cpu_count() or 0),
        "memory_bytes": int(mem_str) if mem_str and mem_str.isdigit() else None,
        "python_version": platform.python_version(),
        "python_executable": sys.executable,
    }


def _first_line(text: Optional[str]) -> Optional[str]:
    if not text:
        return None
    for line in text.splitlines():
        line = line.strip()
        if line:
            return line
    return None


def collect_compiler_info(repo_root: Path) -> Dict[str, Any]:
    info: Dict[str, Any] = {}

    # Blood compiler (prefer PATH, fallback to .build/tools)
    blood_bin = shutil.which("blood")
    local_blood = repo_root / ".build" / "tools" / "blood" / "blood"
    if not blood_bin and local_blood.is_file():
        blood_bin = str(local_blood)
    blood_ver = _first_line(_run_text([blood_bin, "--version"])) if blood_bin else None
    info["blood"] = {"binary": blood_bin, "version": blood_ver}

    # Rust compiler (prefer PATH, fallback to .build/tools)
    rust_env = os.environ.copy()
    rustc_bin = shutil.which("rustc")
    cargo_bin = shutil.which("cargo")
    tools_base = repo_root / ".build" / "tools"
    local_cargo_dir = tools_base / "cargo" / "bin"
    if not rustc_bin and (local_cargo_dir / "rustc").is_file():
        rust_env["RUSTUP_HOME"] = str(tools_base / "rustup")
        rust_env["CARGO_HOME"] = str(tools_base / "cargo")
        rust_env["PATH"] = f"{local_cargo_dir}:{rust_env.get('PATH', '')}"
        rustc_bin = str(local_cargo_dir / "rustc")
        if (local_cargo_dir / "cargo").is_file():
            cargo_bin = str(local_cargo_dir / "cargo")
    rustc_ver = _first_line(_run_text([rustc_bin, "--version"], env=rust_env)) if rustc_bin else None
    cargo_ver = _first_line(_run_text([cargo_bin, "--version"], env=rust_env)) if cargo_bin else None
    info["rust"] = {
        "rustc_binary": rustc_bin,
        "rustc_version": rustc_ver,
        "cargo_binary": cargo_bin,
        "cargo_version": cargo_ver,
    }

    # ffmpeg / ffprobe on PATH
    ffmpeg_bin = shutil.which("ffmpeg")
    ffprobe_bin = shutil.which("ffprobe")
    ffmpeg_ver = _first_line(_run_text([ffmpeg_bin, "-version"])) if ffmpeg_bin else None
    ffprobe_ver = _first_line(_run_text([ffprobe_bin, "-version"])) if ffprobe_bin else None
    info["ffmpeg"] = {"binary": ffmpeg_bin, "version": ffmpeg_ver, "healthy": ffmpeg_ver is not None}
    info["ffprobe"] = {"binary": ffprobe_bin, "version": ffprobe_ver, "healthy": ffprobe_ver is not None}

    return info


def collect_artifact_info(path: Path) -> Dict[str, Any]:
    exists = path.is_file()
    return {
        "path": str(path),
        "exists": exists,
        "size_bytes": path.stat().st_size if exists else None,
        "sha256": file_sha256(path) if exists else None,
    }


def utc_timestamp_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
