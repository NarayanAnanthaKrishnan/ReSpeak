"""Inspect workstation and inference-host prerequisites without network access."""

import argparse
import csv
import shutil
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class NvidiaGpu:
    name: str
    total_mib: int
    free_mib: int
    driver: str


def query_gpus() -> tuple[list[NvidiaGpu], str | None]:
    executable = shutil.which("nvidia-smi")
    if executable is None:
        return [], "nvidia-smi missing from PATH"

    if sys.platform == "win32" and Path(executable).suffix.lower() != ".exe":
        return [], "nvidia-smi resolved to a wrapper (hardware query skipped)"

    try:
        result = subprocess.run(
            [
                executable,
                "--query-gpu=name,memory.total,memory.free,driver_version",
                "--format=csv,noheader,nounits",
            ],
            capture_output=True,
            text=True,
            errors="replace",
            timeout=5,
            check=True,
        )
    except subprocess.TimeoutExpired:
        return [], "nvidia-smi hardware query timed out"
    except (OSError, subprocess.CalledProcessError):
        return [], "nvidia-smi hardware query failed"

    try:
        gpus = [
            NvidiaGpu(name.strip(), int(total), int(free), driver.strip())
            for name, total, free, driver in csv.reader(
                result.stdout.strip().splitlines(), skipinitialspace=True, strict=True
            )
        ]
    except (ValueError, csv.Error):
        return [], "nvidia-smi returned unreadable GPU details"

    if not gpus:
        return [], "nvidia-smi returned no GPU details"
    if any(
        not gpu.name
        or not gpu.driver
        or not 0 <= gpu.free_mib <= gpu.total_mib
        or gpu.total_mib == 0
        for gpu in gpus
    ):
        return [], "nvidia-smi returned unreadable GPU details"
    return gpus, None


def available_linux_ram_mib() -> int | None:
    try:
        memory_info = Path("/proc/meminfo").read_text(encoding="ascii")
        for line in memory_info.splitlines():
            if line.startswith("MemAvailable:"):
                return int(line.split()[1]) // 1024
    except (OSError, ValueError, IndexError):
        return None
    return None


def report_tool(command: str) -> bool:
    executable = shutil.which(command)
    if executable is None:
        status = "missing from PATH"
    elif Path(executable).suffix.lower() in {".bat", ".cmd"}:
        status = "wrapper found on PATH (not run)"
    else:
        status = "found on PATH (not run)"
    print(f"{command}: {status}")
    return executable is not None


def main(profile: str = "workstation") -> int:
    print(f"ReSpeak {profile} diagnostics")
    if sys.platform == "win32":
        version = sys.getwindowsversion()
        print(f"OS: Windows (build {version.build})")
    else:
        print(f"OS: {sys.platform}")
    print(f"Python: {sys.version.split()[0]}")

    if profile == "inference" and sys.platform != "linux":
        print("Inference preflight: Linux host required")
        return 1

    tools = ("git", "ffmpeg", "ffprobe")
    if profile == "workstation":
        tools += ("gcloud", "ssh")
    for command in tools:
        report_tool(command)

    gpus, gpu_error = query_gpus()
    if gpu_error:
        print(f"NVIDIA GPUs: {gpu_error}")
    else:
        print(f"NVIDIA GPU count: {len(gpus)}")
        for gpu in gpus:
            print(
                f"NVIDIA GPU: {gpu.name}, {gpu.total_mib} MiB total, "
                f"{gpu.free_mib} MiB free, driver {gpu.driver}"
            )

    if profile == "workstation":
        return 0

    available_ram = available_linux_ram_mib()
    if available_ram is None:
        print("Host RAM available: unavailable")
    else:
        print(f"Host RAM available: {available_ram} MiB")

    try:
        free_disk = shutil.disk_usage(".").free / 1024**3
        print(f"Working filesystem free: {free_disk:.1f} GiB")
    except OSError:
        print("Working filesystem free: unavailable")

    docker_found = report_tool("docker")
    toolkit_found = report_tool("nvidia-container-cli")
    matching_gpu = len(gpus) == 1 and gpus[0].name in {"NVIDIA L4", "L4"}
    if not matching_gpu:
        print("Inference preflight: expected exactly one NVIDIA L4")
    if not docker_found or not toolkit_found:
        print("Inference preflight: Docker and NVIDIA Container Toolkit CLIs are required")
    if not (matching_gpu and docker_found and toolkit_found):
        return 1

    print("Inference preflight: passed (container GPU passthrough and CUDA unverified)")
    return 0


def add_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--profile",
        choices=("workstation", "inference"),
        default="workstation",
        help="Select workstation diagnostics or Linux inference-host preflight.",
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    add_arguments(parser)
    raise SystemExit(main(parser.parse_args().profile))
