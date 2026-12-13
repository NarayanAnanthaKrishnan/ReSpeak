# First serving experiment — Qwen3-TTS on one L4

**Status: proposed.** VM access, Docker GPU passthrough, package compatibility, and inference results are pending. The purpose is to select a speech runtime for the private inference gateway.

## Approval and inputs

- Target `respeak-gpu-dev`, the supplied Spot `g2-standard-4` in `respeak-517419/us-east4-c`. Confirm host diagnostics and the session allowance. Verify CUDA in the native environment and later in the serving candidate. For a later container run, verify Docker GPU passthrough against an approved pinned local image with image pulls disabled for that check. [Host diagnostics](OPERATIONS.md#preflight-the-existing-vm)
- Use one owner-recorded, consented English reference WAV with its exact transcript and two short target lines. Reuse the same reference bytes and target lines in both runtimes. Keep the transcript and audio in the private experiment directory. Approve any private transfer separately. Test each output's duration against the same clip if using footage.
- Both arms use `Qwen/Qwen3-TTS-12Hz-0.6B-Base` at revision `5d83992436eae1d760afd27aff78a71d676296fc`, including its tokenizer assets. Cache one verified snapshot on the approved VM disk and load it by path in both arms. Hugging Face lists about **2.52 GB** for the snapshot, before any runtime images, wheels, or additional dependencies. Resolve the exact dependency locks and Docker image digests, review their licenses, and estimate the remaining download size and time before requesting approval. [Checkpoint revision](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-Base/commit/5d83992436eae1d760afd27aff78a71d676296fc) · [Artifact listing](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-Base/tree/main)
- For the approval request, provide the GCP destination, total download estimate, expected allocated VM time, and compute estimate using the confirmed regional rate plus disk and network. The initial session proposal is a four-hour ceiling including setup, with a stop and review at that limit. The limit and allowance are pending approval. [Spend ledger](BUDGET.md)

## Native Qwen approval proposal

Proposed for the observed Ubuntu 22.04 x86-64 host with Python 3.10.12, glibc 2.35, NVIDIA driver 580.196.07, and 91 GiB free on the persistent boot filesystem. No model cache directory or installed model packages were observed. Use the matched `torch==2.8.0+cu126` and `torchaudio==2.8.0+cu126` wheels from PyTorch's CUDA 12.6 index. Use `qwen-tts==0.1.1` from PyPI, which pins `transformers==4.57.3` and `accelerate==1.12.0`. Use PyTorch SDPA for the first baseline. SoX was absent. Confirm whether the WAV input path needs the binary, and review final wheel licenses and hashes before staging the lock. [PyTorch release instructions](https://pytorch.org/get-started/previous-versions/) · [CUDA compatibility](https://docs.nvidia.com/deploy/cuda-compatibility/latest/minor-version-compatibility.html) · [Qwen package metadata](https://pypi.org/project/qwen-tts/0.1.1/)

The install and snapshot commands assume the reviewed Python 3.10 `native.lock` and matching wheels are staged into the private runtime wheelhouse after approval. The lock must include the full native dependency set with hashes, including the three direct requirements above. Include the independently pinned pip bootstrap wheel in the wheelhouse because the host has no `ensurepip`. The wheelhouse and lock remain pending. The serving comparison and MuseTalk have separate gates.

```bash
set -eu
umask 077
base="$HOME/respeak-inference"
runtime="$base/qwen-native"
wheelhouse="$runtime/wheelhouse"
export HF_HUB_CACHE="$base/model-cache/huggingface/hub"
python3.10 -m venv --without-pip "$runtime/.venv"
python="$runtime/.venv/bin/python"
pip_wheel="$wheelhouse/pip-26.3.1-py3-none-any.whl"
printf '%s  %s\n' 5a08f47025d7d2502ca1434017098ba9ad26ab253cbfde8065aa4accc0d22afb "$pip_wheel" | sha256sum -c -
run_pip='import runpy, sys; sys.path.insert(0, sys.argv.pop(1)); runpy.run_module("pip", run_name="__main__")'
"$python" -I -c "$run_pip" "$pip_wheel" --isolated --disable-pip-version-check --no-input install \
  --no-index --find-links "$wheelhouse" --only-binary=:all: --require-hashes \
  -r "$wheelhouse/native.lock"
"$python" -I -c "$run_pip" "$pip_wheel" check
"$python" - <<'PY'
from huggingface_hub import snapshot_download

print(snapshot_download(
    repo_id="Qwen/Qwen3-TTS-12Hz-0.6B-Base",
    revision="5d83992436eae1d760afd27aff78a71d676296fc",
))
PY
```

For a cold cache, budget roughly **3.6–4.2 GB** for the Python/CUDA wheels and **2.52 GB** for the checkpoint, or **6.1–6.7 GB** in total. The verified PyTorch 3.12 wheel header and CUDA dependency listings account for about 3.37 GB of that estimate. The final Python 3.10 lock will refine the total. Reserve additional disk space for unpacked wheels and the installed environment. Preliminary allocated VM time for the native setup and first WAV is **30–90 minutes**, roughly **$0.21–$0.63** for compute at the public `us-east4` Spot rate of `$0.423016/hour`, with a proposed four-hour ceiling of **$1.69 compute**. Disk and network are separate. Bandwidth, wall time, and billed rate remain unmeasured. [CUDA 12.6 wheel index](https://download.pytorch.org/whl/cu126/torch/) · [Pinned checkpoint](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-Base/commit/5d83992436eae1d760afd27aff78a71d676296fc) · [Regional Spot pricing](https://cloud.google.com/spot-vms/pricing?hl=en)

For the separately approved input transfer, use the existing IAP connection to `respeak-gpu-dev` and store the consented reference WAV and transcript in `~/respeak-inference/private/qwen-native/<run-id>/`. Use the same owner-only directory for target text and output WAVs. Keep the checkpoint under the model cache. Record WAV validation, latency, sampled peak VRAM, playback quality, and memory release before wiring speech serving.

## Run sequence after approval

| Arm | Procedure |
|---|---|
| Native PyTorch | Start from the published `qwen-tts==0.1.1` candidate in its own Python 3.10/CUDA PyTorch environment. Verify the CUDA driver and locked wheel set on that host. Invoke the upstream `Qwen3TTSModel.generate_voice_clone` interface. Measure process start to model ready, then inference from request start through WAV creation. [Upstream example](https://github.com/QwenLM/Qwen3-TTS#voice-clone) · [Package release](https://pypi.org/project/qwen-tts/0.1.1/) |
| vLLM-Omni | After the native process exits and VRAM returns to its idle baseline, start from the published vLLM and vLLM-Omni `0.32.0` CUDA 13 candidate. Wait for serving readiness and send non-streaming `POST /v1/audio/speech` requests from Windows over the IAP tunnel. Use `input`, the served Base model ID, `ref_audio` as a WAV data URL, `ref_text`, and `response_format` set to `wav`. Put a temporary loopback request verifier in front of the private upstream listener. Keep the raw test credential in the local client and its verification digest on the VM. [Release and wheel pairing](https://github.com/vllm-project/vllm-omni/releases/tag/v0.32.0) · [Speech request format](https://docs.vllm.ai/projects/vllm-omni/en/stable/serving/speech_api/) |

For each arm, start from a cached model and exited process. Run one first request after startup, then three warm repetitions of each line, sequentially in the same runtime. Record effective precision, generation parameters, and seed where exposed. Record differences in controls and distinguish VM-local generation timing from Windows round-trip timing. Stop the runtime after the final request and verify GPU memory release before ending the session.

## Acceptance and decision

- Record runtime and driver versions, revisions, download and setup time, cold process startup, first-request and warm latencies, sampled peak VRAM and host RAM, recovery to idle, and actual allocated VM time. Report sample count and individual timings or the warm median. Keep setup failures and projected cost separate from successful-run measurements.
- For each WAV, verify decode, expected format, measured duration, and complete intelligible dialogue in manual playback. Record truncation flags where emitted and verify speech completeness independently. Evaluate voice consistency and obvious glitches on the same target lines. Keep artifacts, request bodies, and logs with private data off Git.
- Require usable audio, stable memory use on the L4, and memory release on shutdown for either runtime to qualify. vLLM-Omni must also return a usable WAV through the authenticated tunnel. Prefer it if the API benefit is worth the measured startup and resource overhead. If it fails the serving or resource checks and native qualifies, use native behind the same gateway speech contract. If neither qualifies, document the blockers and leave the default open.
