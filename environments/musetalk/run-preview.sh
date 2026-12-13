#!/usr/bin/env bash
set -euo pipefail
umask 077

operation=${1:?Expected setup or run}
run_id=${2:?Run ID is required}
[[ $run_id =~ ^[0-9a-f]{32}$ && $(id -u) -ne 0 ]]
base="$HOME/respeak-inference"
run="$base/private/musetalk/$run_id"
cd "$run"
exec 8> .active
flock -n 8
exec 9>> "$base/private/gpu.lock"
flock -n 9 || { echo 'Another Phase One workload holds the GPU lock.' >&2; exit 1; }

memory() { nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits; }
check_idle() {
    local processes
    processes=$(nvidia-smi --query-compute-apps=pid --format=csv,noheader,nounits) || return 1
    [[ -z $processes && $(memory) == 0 ]]
}

test "$(nvidia-smi --query-gpu=name --format=csv,noheader)" = 'NVIDIA L4'
check_idle || { echo 'The L4 must be idle before MuseTalk can start.' >&2; exit 1; }

runtime_id=$(sha256sum runtime.lock build-sources.lock assets.lock | sha256sum | cut -d ' ' -f 1)
runtime="$base/model-cache/musetalk/$runtime_id"
assets="$runtime/assets"
unset PYTHONPATH PYTHONHOME
export PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1

verify_asset() {
    local path=$1 hash=$2 bytes=$3
    [[ -f $path && ! -L $path && $(stat -c %s "$path") == "$bytes" ]] &&
        printf '%s  %s\n' "$hash" "$path" | sha256sum --status -c -
}

assets_from_lock() {
    local method=$1 hash bytes relative url path
    while read -r hash bytes relative url; do
        [[ -z $hash || $hash == \#* ]] && continue
        [[ $hash =~ ^[0-9a-f]{64}$ && $bytes =~ ^[0-9]+$ &&
           $relative =~ ^[A-Za-z0-9_-]+(/[A-Za-z0-9_.-]+)+$ &&
           $relative != *../* && $url == https://* ]] || return 1
        path="$assets/$relative"
        if verify_asset "$path" "$hash" "$bytes"; then continue; fi
        [[ $method == fetch ]] || return 1
        mkdir -p -- "$(dirname "$path")"
        curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
            --connect-timeout 20 --max-time 2400 --max-filesize "$bytes" --output "$path.partial" "$url"
        verify_asset "$path.partial" "$hash" "$bytes" || return 1
        mv -- "$path.partial" "$path"
    done < "$run/assets.lock"
}

setup() {
    local started=$SECONDS
    if [[ $operation == setup-warm ]]; then
        if [[ ! -f $runtime/ready ]] || ! assets_from_lock verify; then
            echo 'The pinned warm cache is incomplete. Setup stopped before the media upload.' >&2
            return 1
        fi
        printf '{"setup_seconds":%d,"assets_verified":true}\n' "$((SECONDS - started))" > "$run/setup.json"
        return
    fi
    mkdir -p -- "$runtime"
    chmod 700 "$base/model-cache/musetalk" "$runtime"
    assets_from_lock fetch
    if [[ ! -f $runtime/ready ]]; then
        # Keep the venv at its final path so installed console entry points resolve correctly.
        rm -rf -- "$runtime/venv"
        python3.10 -m venv --without-pip "$runtime/venv"
        local python="$runtime/venv/bin/python"
        local bootstrap="$assets/tools/pip-26.3.1-py3-none-any.whl"
        local pip_entry='import runpy, sys; sys.path.insert(0, sys.argv.pop(1)); runpy.run_module("pip", run_name="__main__")'
        "$python" -I -c "$pip_entry" "$bootstrap" --isolated --disable-pip-version-check \
            install --no-index --no-deps "$bootstrap"
        "$python" -I -m pip --isolated --disable-pip-version-check --no-input \
            install --cache-dir "$runtime/pip-cache" --no-index --no-deps --require-hashes \
            --only-binary=:all: -r "$run/runtime.lock"
        "$python" -I -m pip --isolated --disable-pip-version-check --no-input \
            install --cache-dir "$runtime/pip-cache" --no-index --no-deps --require-hashes \
            --no-build-isolation -r "$run/build-sources.lock"
        "$python" -I -m pip --isolated --disable-pip-version-check check
        "$python" -I -B -c 'import cv2, librosa, torch; from mmcv.ops import nms; from mmpose.apis import init_model; assert torch.cuda.is_available(), "CUDA required"'
        ffmpeg -nostdin -v error -f lavfi -i color=s=320x240:d=0.04 \
            -vf 'drawtext=font=DejaVu Sans:text=AI-edited' -frames:v 1 -c:v libx264 -f null -
        check_idle || { echo 'The L4 did not return to idle after import checks.' >&2; return 1; }
        touch "$runtime/ready"
    fi
    printf '{"setup_seconds":%d,"assets_verified":true}\n' "$((SECONDS - started))" > "$run/setup.json"
}

cleanup_work() {
    rm -rf -- "$run/work"
    rm -f -- "$run/source.mp4" "$run/short.wav" "$run/preview.partial.mp4" "$run/device-vram.csv"
}

run_preview() {
    local started=$SECONDS status=0 sampler peak idle gpu driver python
    local cheek_width=90 crop_smoothing=false
    local -a launch=()
    trap 'if [[ -n ${sampler:-} ]]; then kill "$sampler" 2>/dev/null || true; wait "$sampler" 2>/dev/null || true; fi; cleanup_work' EXIT
    test -f "$runtime/ready"
    assets_from_lock verify || { echo 'A pinned MuseTalk asset failed verification.' >&2; return 1; }
    test "$(stat -c %a "$run")" = 700
    test -f source.mp4 && test ! -L source.mp4 && test -f short.wav && test ! -L short.wav
    chmod 600 source.mp4 short.wav
    mkdir work
    cd work
    ln -s "$assets/models" models
    ln -s "$assets/src/musetalk" musetalk
    export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 HF_HUB_DISABLE_TELEMETRY=1
    export XDG_CACHE_HOME="$PWD/cache" TMPDIR="$PWD"
    export CUDA_VISIBLE_DEVICES=0 PYTHONPATH="$assets/src"
    python="$runtime/venv/bin/python"
    local -a conditioning_options=()
    if [[ $operation == run-quality ]]; then
        cheek_width=60
        crop_smoothing=true
        conditioning_options=(--normalize)
        launch=(-B "$run/tracked_inference.py")
    else
        launch=(-Bc 'import runpy, torch; assert torch.cuda.is_available(), "CUDA required"; runpy.run_path(__import__("sys").argv.pop(1), run_name="__main__")')
    fi
    python3.10 -I "$run/preview.py" trim "$run/source.mp4" "$run/short.wav" video.mp4
    python3.10 -I "$run/preview.py" conditioning-audio "$run/short.wav" short.wav "${conditioning_options[@]}"
    printf 'preview:\n  video_path: video.mp4\n  audio_path: short.wav\n' > inputs.yaml
    local inference_start=$SECONDS
    nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits -lms 250 > "$run/device-vram.csv" &
    sampler=$!
    timeout --kill-after=15s 8m "$python" "${launch[@]}" \
        "$assets/src/scripts/inference.py" --inference_config inputs.yaml --result_dir results \
        --unet_model_path models/musetalkV15/unet.pth --unet_config models/musetalkV15/musetalk.json \
        --whisper_dir models/whisper --version v15 --fps 25 --batch_size 8 --use_float16 \
        --parsing_mode jaw --left_cheek_width "$cheek_width" --right_cheek_width "$cheek_width" \
        > model-output.log 2>&1 || status=$?
    local inference_seconds=$((SECONDS - inference_start))
    kill "$sampler" 2>/dev/null || true
    wait "$sampler" 2>/dev/null || true
    unset sampler
    idle=false
    for attempt in {1..15}; do
        if check_idle; then idle=true; break; fi
        sleep 1
    done
    if [[ $idle != true ]]; then echo 'The L4 did not return to 0 MiB.' >&2; return 1; fi
    if [[ $status -ne 0 || ! -s results/v15/video_short.mp4 ]]; then
        echo "MuseTalk did not produce a preview (process status $status); GPU returned to idle." >&2
        return 1
    fi
    peak=$(awk 'NF == 1 && $1 ~ /^[0-9]+$/ {if ($1 > max) max=$1} END {if (max > 0) print max; else exit 1}' "$run/device-vram.csv")
    gpu=$(nvidia-smi --query-gpu=name --format=csv,noheader)
    driver=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader)
    python3.10 -I "$run/preview.py" publish results/v15/video_short.mp4 "$run/short.wav" \
        "$run/preview.partial.mp4" > media.json
    python3.10 -I - "$inference_seconds" "$((SECONDS - started))" "$peak" "$gpu" "$driver" "$cheek_width" "$crop_smoothing" <<'PY' > "$run/metrics.json"
import json
import sys

with open("media.json") as media, open("../setup.json") as setup:
    result = {**json.load(media), **json.load(setup)}
inference, total, peak, gpu, driver, cheek_width, crop_smoothing = sys.argv[1:]
result.update(inference_seconds=int(inference), worker_seconds=int(total),
              peak_device_vram_mib=int(peak), post_run_vram_mib=0, gpu=gpu, driver=driver,
              model="MuseTalk 1.5", batch_size=8, float16=True, cheek_width=int(cheek_width),
              crop_smoothing=crop_smoothing == "true",
              inference_audio_normalized=crop_smoothing == "true", label="AI-edited")
print(json.dumps(result))
PY
    mv -- "$run/preview.partial.mp4" "$run/preview.mp4"
}

case "$operation" in
    setup|setup-warm) setup ;;
    run|run-quality) run_preview ;;
    *) exit 2 ;;
esac
