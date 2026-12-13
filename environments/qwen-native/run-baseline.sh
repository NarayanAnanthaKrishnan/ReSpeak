#!/usr/bin/env bash
set -euo pipefail
umask 077

run_id=${1:?Run ID is required}
[[ $run_id =~ ^[0-9a-f]{32}$ ]]
test "$(id -u)" -ne 0
base="$HOME/respeak-inference"
runtime="$base/qwen-native"
run="$base/private/qwen-native/$run_id"
export HF_HUB_CACHE="$base/model-cache/huggingface/hub"
chmod 600 "$run/reference.wav" "$run/reference.txt"
exec 9> "$base/private/gpu.lock"
flock -n 9 || { printf 'Another Phase One workload holds the GPU lock.\n' >&2; exit 1; }

memory() { nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits; }
check_idle() {
  local processes
  processes=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader,nounits)
  if [[ -n $processes || $(memory) != 0 ]]; then
    printf 'GPU memory is occupied. Check the L4 before resuming.\n' >&2
    return 1
  fi
}

test "$(nvidia-smi --query-gpu=name --format=csv,noheader)" = 'NVIDIA L4'
check_idle
cd "$runtime"
if [[ ! -x .venv/bin/python ]]; then python3.10 -m venv --without-pip .venv; fi
python="$runtime/.venv/bin/python"
pip_wheel="$runtime/pip-26.3.1-py3-none-any.whl"
sox_source="$runtime/sox-1.5.0.tar.gz"

fetch() {
  if ! printf '%s  %s\n' "$2" "$3" | sha256sum --status -c -; then
    curl --fail --silent --show-error --location --max-time 60 --output "$3.partial" "$1"
    printf '%s  %s\n' "$2" "$3.partial" | sha256sum -c -
    mv "$3.partial" "$3"
  fi
}

printf 'Installing pinned Qwen runtime for run %s\n' "$run_id"
fetch 'https://files.pythonhosted.org/packages/81/58/267b69da183283de67d6f1567dca30b7725f556a5a96451a096e426097e4/pip-26.3.1-py3-none-any.whl' \
  5a08f47025d7d2502ca1434017098ba9ad26ab253cbfde8065aa4accc0d22afb "$pip_wheel"
fetch 'https://files.pythonhosted.org/packages/3d/a2/d8e0d8fd7abf509ead4a2cb0fb24e5758b5330166bf9223d5cb9f98a7e8d/sox-1.5.0.tar.gz' \
  12c7be5bb1f548d891fe11e82c08cf5f1a1d74e225298f60082e5aeb2469ada0 "$sox_source"
run_pip='import runpy, sys; sys.path.insert(0, sys.argv.pop(1)); runpy.run_module("pip", run_name="__main__")'
pip_local() {
  "$python" -I -c "$run_pip" "$pip_wheel" --isolated --disable-pip-version-check --no-input \
    --cache-dir "$runtime/pip-cache" "$@"
}
pip_local install --no-index --no-deps --only-binary=:all: --require-hashes -r "$run/native.lock"
pip_local install --no-index --no-deps --no-build-isolation "$sox_source"
# A previously interrupted pip install can leave package directories without WHEEL metadata.
# Repair only the three packages identified by QwenCheck, using the exact locked artifacts.
if ! "$python" -I -c 'from importlib.metadata import distribution; import sys; sys.exit(0 if all(distribution(name).read_text("WHEEL") for name in ("tqdm", "transformers", "triton")) else 1)'; then
  awk '/^(tqdm|transformers|triton) @ / { print; count++ } END { if (count != 3) exit 1 }' \
    "$run/native.lock" > "$runtime/repair.lock"
  test "$(wc -l < "$runtime/repair.lock")" -eq 3
  printf 'Repairing incomplete metadata for three hash-pinned wheels\n'
  pip_local install --force-reinstall --no-index --no-deps --only-binary=:all: --require-hashes -r "$runtime/repair.lock"
  rm -f "$runtime/repair.lock"
fi
# The previous interrupted install left cuSPARSELt's shared library truncated.
# Validate against the pinned wheel's central-directory size and CRC before torch import.
cusparselt="$runtime/.venv/lib/python3.10/site-packages/nvidia/cusparselt/lib/libcusparseLt.so.0"
cusparselt_valid() {
  "$python" -I -B -c 'from pathlib import Path; import sys, zlib; path=Path(sys.argv[1]); expected_size=int(sys.argv[2]); expected_crc=int(sys.argv[3],16); crc=0; size=0; f=path.open("rb");
while True:
 chunk=f.read(8*1024*1024)
 if not chunk: break
 size += len(chunk); crc = zlib.crc32(chunk, crc)
sys.exit(0 if size == expected_size and crc == expected_crc else 1)' \
    "$cusparselt" 451980513 ba7eebdb >/dev/null 2>&1
}
if ! cusparselt_valid; then
  awk '/^nvidia-cusparselt-cu12 @ / { print; count++ } END { if (count != 1) exit 1 }' \
    "$run/native.lock" > "$runtime/cusparselt-repair.lock"
  printf 'Repairing cuSPARSELt from its hash-pinned wheel\n'
  pip_local install --force-reinstall --no-index --no-deps --only-binary=:all: --require-hashes -r "$runtime/cusparselt-repair.lock"
  rm -f "$runtime/cusparselt-repair.lock"
  cusparselt_valid || { printf 'Pinned cuSPARSELt library verification failed.\n' >&2; exit 1; }
fi
# Use the standard-library metadata reader for the installed wheels on Python 3.10.
_PIP_USE_IMPORTLIB_METADATA=1 pip_local check

"$python" -I -B -c 'import contextlib, io, sys
sink=io.StringIO()
try:
 with contextlib.redirect_stdout(sink), contextlib.redirect_stderr(sink):
  import soundfile, torch
  from qwen_tts import Qwen3TTSModel
 print("Qwen imports verified")
except Exception as error:
 sys.exit(f"Qwen import failed ({type(error).__name__}): {str(error)[:300]}")'

printf 'Staging pinned Qwen checkpoint\n'
snapshot=$("$python" -I - <<'PY'
from huggingface_hub import snapshot_download

print(snapshot_download(
    repo_id="Qwen/Qwen3-TTS-12Hz-0.6B-Base",
    revision="5d83992436eae1d760afd27aff78a71d676296fc",
))
PY
)
(
  cd "$snapshot"
  sha256sum -c - <<'EOF'
180b3b10eb1c9f1b4db7806d5475bae3071c0243c299d49926bab1da3b6946f6  model.safetensors
836b7b357f5ea43e889936a3709af68dfe3751881acefe4ecf0dbd30ba571258  speech_tokenizer/model.safetensors
EOF
)

printf 'Running native Qwen on the L4\n'
check_idle
nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits -lms 250 > "$run/device-vram.csv" &
sampler=$!
stop_sampler() {
  kill "$sampler" 2>/dev/null || true
  wait "$sampler" 2>/dev/null || true
}
trap stop_sampler EXIT
status=0
timeout --foreground --kill-after=15s 10m "$python" -I -B "$run/qwen-phase1-baseline.py" \
  "$snapshot" "$run" > "$run/metrics.json" || status=$?
for attempt in 1 2 3 4 5 6 7 8 9 10; do
  if [[ $(memory) == 0 ]]; then break; fi
  sleep 1
done
check_idle
printf 'VRAM returned to 0 MiB\n'
stop_sampler
trap - EXIT
if [[ $status != 0 ]]; then exit "$status"; fi
awk 'NF != 1 || $1 !~ /^[0-9]+$/ { exit 1 } $1 > peak { peak = $1 } END { if (NR) print "Sampled device peak MiB", peak + 0; else exit 1 }' "$run/device-vram.csv"
cat "$run/metrics.json"
