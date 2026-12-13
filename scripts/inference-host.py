"""Owner-operated Linux preflight and gateway release management."""

import argparse
import fcntl
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path
from urllib.request import urlopen


RELEASE_FILES = {"gateway.py", "requirements.lock", "Dockerfile"}
GATEWAY_PYTHONS = ("python3.12", "python3.11", "python3.10", "python3")
PIP_WHEEL_URL = (
    "https://files.pythonhosted.org/packages/81/58/267b69da183283de67d6f1567dca30b7725f556a5a96451a096e426097e4/"
    "pip-26.3.1-py3-none-any.whl"
)
PIP_WHEEL_SHA256 = "5a08f47025d7d2502ca1434017098ba9ad26ab253cbfde8065aa4accc0d22afb"
PACKAGE_REPORT = """
from importlib.metadata import distributions
prefixes = ('nvidia-', 'torch')
names = {'accelerate', 'fastapi', 'flash-attn', 'huggingface-hub', 'librosa',
         'numpy', 'onnxruntime', 'pip', 'qwen-tts', 'soundfile', 'transformers', 'uvicorn'}
packages = []
for package in distributions():
    name = package.metadata['Name']
    if name and (name.lower().replace('_', '-') in names or name.lower().startswith(prefixes)):
        packages.append(f'{name}=={package.version}')
print(', '.join(sorted(set(packages))) or 'No matching package metadata')
"""
QWEN_WHEEL_REPORT = """
from email.parser import Parser
from importlib.metadata import PackageNotFoundError, distribution
import platform
import sys

sys.path.insert(0, sys.argv[1])
from pip._internal.utils.compatibility_tags import get_supported
from pip._vendor.packaging.tags import parse_tag

supported = set(get_supported())
print(f'Python {platform.python_version()}, machine {platform.machine()}, libc {platform.libc_ver()}')
for name in ('qwen-tts', 'sox', 'tqdm', 'transformers', 'triton'):
    try:
        installed = distribution(name)
        wheel = installed.read_text('WHEEL')
    except PackageNotFoundError:
        print(f'{name}: missing')
        continue
    tags = Parser().parsestr(wheel or '').get_all('Tag', [])
    compatible = any(not parse_tag(tag).isdisjoint(supported) for tag in tags)
    print(f'{name} {installed.version}: compatible={compatible}, WHEEL={repr(wheel)[:500]}')
"""
QWEN_IMPORT_REPORT = """
import contextlib
import io
import hashlib
from importlib.metadata import distribution
from pathlib import Path
import shutil
import sys

sink = io.StringIO()
try:
    with contextlib.redirect_stdout(sink), contextlib.redirect_stderr(sink):
        import soundfile
        import torch
        from qwen_tts import Qwen3TTSModel
    print('Qwen import check: passed')
except Exception as error:
    message = str(error).replace(str(Path.home()), '~')
    print(f'Qwen import check: {type(error).__name__}: {message[:300]}')
    if 'libcusparseLt.so' in message:
        library = distribution('nvidia-cusparselt-cu12').locate_file(
            'nvidia/cusparselt/lib/libcusparseLt.so.0'
        )
        try:
            stat = library.stat()
            digest = hashlib.sha256()
            with library.open('rb') as source:
                for chunk in iter(lambda: source.read(8 * 1024 * 1024), b''):
                    digest.update(chunk)
            print(f'cuSPARSELt file: exists=True, bytes={stat.st_size}, sha256={digest.hexdigest()}')
        except OSError as file_error:
            print(f'cuSPARSELt file read: {type(file_error).__name__}, errno={file_error.errno}')
        usage = shutil.disk_usage(Path.home())
        print(f'VM disk free: {usage.free // (1024 ** 3)} GiB of {usage.total // (1024 ** 3)} GiB')
    sys.exit(1)
"""


def listener(port):
    return subprocess.check_output(
        ["ss", "-Hltnp", f"sport = :{port}"], text=True, timeout=10
    ).strip()


def probe(*command):
    label = f"{command[0]} package metadata" if command[-1] == PACKAGE_REPORT else " ".join(map(str, command))
    print(f"$ {label}")
    try:
        subprocess.run(command, check=True, timeout=15)
    except (OSError, subprocess.SubprocessError) as exc:
        print(f"Probe failed: {exc}")


def diagnose(args):
    print(f"Runtime UID: {os.getuid()}")
    probe("cat", "/etc/os-release")
    probe("uname", "-m")
    probe("getconf", "GNU_LIBC_VERSION")
    probe("nvidia-smi", "--query-gpu=name,driver_version,memory.total,memory.used", "--format=csv")
    probe("free", "-m")
    probe("lsblk", "-o", "NAME,MODEL,SIZE,FSTYPE,MOUNTPOINT")
    for path in (args.server, args.cache, args.private):
        # Use the closest existing parent so preflight does not create directories.
        existing = next(entry for entry in (path, *path.parents) if entry.exists())
        print(f"Storage for {path} (using {existing})")
        probe("findmnt", "-n", "-o", "SOURCE,TARGET,FSTYPE", "-T", existing)
        probe("df", "-hP", existing)
    if args.cache.is_dir():
        probe("du", "-sh", args.cache)
        snapshot_cache = args.cache / "huggingface/hub/models--Qwen--Qwen3-TTS-12Hz-0.6B-Base/snapshots"
        revision = "5d83992436eae1d760afd27aff78a71d676296fc"
        print(f"Pinned Qwen snapshot directory exists: {(snapshot_cache / revision).is_dir()}")

    for name in (*GATEWAY_PYTHONS, "python3.13", "python3.9"):
        executable = shutil.which(name)
        if executable:
            probe(executable, "--version")
            probe(executable, "-I", "-c", "import importlib.util; print('ensurepip:', importlib.util.find_spec('ensurepip') is not None)")
            probe(executable, "-I", "-c", PACKAGE_REPORT)
    # Bound discovery to common project, environment, and gateway release locations.
    home = Path.home()
    environments = set(home.glob("*/pyvenv.cfg"))
    environments.update(home.glob("*/*/pyvenv.cfg"))
    environments.update(home.glob("*/*/*/pyvenv.cfg"))
    environments.update(args.server.glob("releases/*/.venv/pyvenv.cfg"))
    for config in sorted(environments):
        executable = config.parent / "bin/python"
        if executable.is_file():
            probe(executable, "--version")
            probe(executable, "-I", "-c", PACKAGE_REPORT)
    probe("ffmpeg", "-version")
    probe("ffprobe", "-version")
    probe("sox", "--version")
    probe("docker", "--version")
    probe("nvidia-container-cli", "--version")
    print(f"TCP {args.port} listeners:")
    print(listener(args.port) or "None")


def private_directory(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    if path.stat().st_uid != os.getuid():
        raise ValueError(f"Use an owner-only directory for {path}")
    if path.stat().st_mode & 0o077:
        if path.is_symlink():
            raise ValueError(f"Restrict permissions on the directory linked from {path} to mode 0700")
        path.chmod(0o700)
    return path


def diagnose_qwen(args):
    runtime = args.private.parent / "qwen-native"
    wheel = runtime / PIP_WHEEL_URL.rsplit("/", 1)[-1]
    if wheel.stat().st_size > 3 * 1024 * 1024 or hashlib.sha256(wheel.read_bytes()).hexdigest() != PIP_WHEEL_SHA256:
        raise ValueError("Qwen pip bootstrap wheel failed SHA-256 verification")
    subprocess.run(
        [runtime / ".venv/bin/python", "-I", "-B", "-c", QWEN_WHEEL_REPORT, wheel],
        check=True, timeout=15,
    )
    subprocess.run(
        [runtime / ".venv/bin/python", "-I", "-B", "-c", QWEN_IMPORT_REPORT],
        check=False, timeout=120,
    )


def upload_path(server, upload_id, suffix):
    if not upload_id or not re.fullmatch(r"[a-f0-9]{32}", upload_id):
        raise ValueError("Invalid upload ID")
    return server / "incoming" / f"{upload_id}.{suffix}"


def unpack_release(upload, expected_hash, release_dir):
    if upload.stat().st_size > 1024 * 1024:
        raise ValueError("Gateway archive exceeds 1 MiB")
    if hashlib.sha256(upload.read_bytes()).hexdigest() != expected_hash:
        raise ValueError("Gateway archive SHA-256 mismatch")
    with zipfile.ZipFile(upload) as archive:
        entries = archive.infolist()
        if len(entries) != len(RELEASE_FILES) or set(archive.namelist()) != RELEASE_FILES:
            raise ValueError("Gateway archive does not match the release allowlist")
        if sum(entry.file_size for entry in entries) > 1024 * 1024:
            raise ValueError("Unpacked gateway archive exceeds 1 MiB")
        for entry in entries:
            (release_dir / entry.filename).write_bytes(archive.read(entry))


def gateway_python():
    for name in GATEWAY_PYTHONS:
        executable = shutil.which(name)
        if executable and subprocess.run(
            [executable, "-I", "-c", "import sys, venv; assert sys.version_info[:2] in ((3, 10), (3, 11), (3, 12))"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=10,
        ).returncode == 0:
            return executable
    raise ValueError("Gateway deployment requires Python 3.10 through 3.12 with the venv module")


def install_gateway(release_dir):
    subprocess.run(
        [gateway_python(), "-I", "-m", "venv", "--without-pip", ".venv"],
        cwd=release_dir, check=True, timeout=120,
    )
    python = release_dir / ".venv/bin/python"
    max_wheel_bytes = 3 * 1024 * 1024
    with urlopen(PIP_WHEEL_URL, timeout=30) as response:
        wheel_bytes = response.read(max_wheel_bytes + 1)
    if len(wheel_bytes) > max_wheel_bytes or hashlib.sha256(wheel_bytes).hexdigest() != PIP_WHEEL_SHA256:
        raise ValueError("Gateway pip bootstrap wheel failed SHA-256 verification")

    wheel = release_dir / PIP_WHEEL_URL.rsplit("/", 1)[1]
    wheel.write_bytes(wheel_bytes)
    # Run the verified wheel inside the new venv without installing a system pip or running a remote script.
    run_pip = "import runpy, sys; sys.path.insert(0, sys.argv.pop(1)); runpy.run_module('pip', run_name='__main__')"
    pip = [python, "-I", "-c", run_pip, wheel, "--isolated", "--disable-pip-version-check", "--no-input"]
    subprocess.run(
        [*pip, "install", "--index-url", "https://pypi.org/simple", "--only-binary=:all:",
         "--require-hashes", "--no-cache-dir", "-r", "requirements.lock"],
        cwd=release_dir, check=True, timeout=300,
    )
    subprocess.run([*pip, "check"], cwd=release_dir, check=True, timeout=30)
    wheel.unlink()
    subprocess.run([python, "-B", "-c", "from gateway import app"], cwd=release_dir, check=True, timeout=30)


def deploy(args):
    upload = upload_path(args.server, args.upload_id, "zip")
    release_dir = private_directory(args.server / "releases") / args.upload_id
    release_dir.mkdir(mode=0o700)
    pending = args.server / f".current-{args.upload_id}"
    try:
        unpack_release(upload, args.sha256, release_dir)
        install_gateway(release_dir)
        pending.symlink_to(release_dir.relative_to(args.server), target_is_directory=True)
        pending.replace(args.server / "current")
    finally:
        # Check the pointer before cleanup, including an interrupt just after replace.
        current = args.server / "current"
        if not current.is_symlink() or os.readlink(current) != str(release_dir.relative_to(args.server)):
            shutil.rmtree(release_dir)
        upload.unlink(missing_ok=True)
        pending.unlink(missing_ok=True)
    print(f"Activated gateway release {args.upload_id}")


def set_digest(server, upload_id):
    upload = upload_path(server, upload_id, "sha256")
    try:
        if upload.is_symlink() or not upload.is_file():
            raise ValueError("Expected an uploaded SHA-256 digest file")
        with upload.open("rb") as source:
            value = source.read(66)
        if not re.fullmatch(rb"[0-9a-fA-F]{64}\n?", value):
            raise ValueError("Expected a single SHA-256 digest in the uploaded file")
        with tempfile.NamedTemporaryFile(dir=server, delete=False) as temporary:
            path = Path(temporary.name)
            try:
                temporary.write(value.rstrip(b"\n") + b"\n")
                temporary.close()
                path.replace(server / "token.sha256")
            finally:
                path.unlink(missing_ok=True)
    finally:
        upload.unlink(missing_ok=True)
    print("Gateway digest installed. Restart the gateway to load it.")


def start_gateway(args):
    occupied = listener(args.port)
    if occupied:
        print(occupied, file=sys.stderr)
        raise ValueError(f"TCP {args.port} is in use. Have the owner release the listener before retrying")
    digest = args.server / "token.sha256"
    if digest.is_symlink() or not digest.is_file() or digest.stat().st_uid != os.getuid() or digest.stat().st_mode & 0o077:
        raise ValueError("Install the owner-only token digest with SetDigest")
    current = (args.server / "current").resolve(strict=True)
    if current.parent != (args.server / "releases").resolve():
        raise ValueError("Current gateway release is outside the releases directory")
    python = current / ".venv/bin/python"
    os.chdir(current)
    os.environ["RESPEAK_TOKEN_DIGEST_FILE"] = str(digest)
    os.execv(python, [str(python), "-B", "-m", "uvicorn", "gateway:app", "--host", "127.0.0.1",
                      "--port", str(args.port), "--lifespan", "on", "--no-access-log",
                      "--no-proxy-headers"])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["diagnose", "qwen-check", "prepare", "deploy", "set-digest", "start"])
    parser.add_argument("server", type=Path)
    parser.add_argument("cache", type=Path)
    parser.add_argument("private", type=Path)
    parser.add_argument("port", type=int)
    parser.add_argument("upload_id", nargs="?")
    parser.add_argument("sha256", nargs="?")
    args = parser.parse_args()
    os.umask(0o077)
    for name in ("server", "cache", "private"):
        setattr(args, name, Path.home() / getattr(args, name))
    if os.getuid() == 0:
        raise ValueError("Run gateway operations as the non-root runtime user")
    if args.action == "diagnose":
        diagnose(args)
        return
    if args.action == "qwen-check":
        diagnose_qwen(args)
        return
    private_directory(args.server)
    if args.action == "prepare":
        private_directory(args.server / "incoming")
    elif args.action == "deploy":
        with (args.server / ".deploy.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            deploy(args)
    elif args.action == "set-digest":
        set_digest(args.server, args.upload_id)
    else:
        start_gateway(args)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile) as exc:
        sys.exit(f"Inference host operation failed: {exc}")
