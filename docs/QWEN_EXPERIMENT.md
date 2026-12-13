# First serving experiment — Qwen3-TTS on one L4

**Status: native baseline approved and awaiting the owner's IAP session.** Runtime installation, CUDA compatibility and inference results are pending. The purpose is to select a speech runtime for the private inference gateway.

## Approval and inputs

- Target `respeak-gpu-dev`, the supplied Spot `g2-standard-4` in `respeak-517419/us-east4-c`. Confirm host diagnostics and the session allowance. Verify CUDA in the native environment and later in the serving candidate. For a later container run, verify Docker GPU passthrough against an approved pinned local image with image pulls disabled for that check. [Host diagnostics](OPERATIONS.md#preflight-the-existing-vm)
- Use one owner-recorded, consented English reference WAV with its exact transcript and two short target lines. Reuse the same reference bytes and target lines in both runtimes. Keep the transcript and audio in the private experiment directory. Approve any private transfer separately. Test each output's duration against the same clip if using footage.
- Both arms use checkpoint `Qwen/Qwen3-TTS-12Hz-0.6B-Base` at revision `5d83992436eae1d760afd27aff78a71d676296fc`, including its tokenizer assets. Cache one verified snapshot on the approved VM disk and load it by path in both arms. Resolve and review the separate vLLM-Omni runtime lock and its download size before requesting approval for that arm. [Pinned artifact listing](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-Base/tree/5d83992436eae1d760afd27aff78a71d676296fc)

## Native Qwen approval proposal

The observed VM had Ubuntu 22.04 x86-64, Python 3.10.12, glibc 2.35, NVIDIA driver 580.196.07 and 91 GiB free. The [runtime lock](../environments/qwen-native/native.lock) selects one hashed Linux wheel per package. It pins the matched PyTorch and TorchAudio `2.8.0+cu126` wheels and `qwen-tts==0.1.1`. The 12 Hz model uses the bundled tokenizer and receives the reference as decoded PCM samples. In the inspected Qwen wheel, SoX processing is used by the 25 Hz tokenizer. The Python `sox` package still probes for its binary on import. Its only published 1.5.0 artifact is a BSD-3-Clause source archive. The reviewed `setup.py` reads the README and declares the package and its dependencies. Build it with the pinned Setuptools in the runtime venv. The first smoke test will verify this path with the VM's current packages. [PyTorch releases](https://pytorch.org/get-started/previous-versions/) · [Qwen package](https://pypi.org/project/qwen-tts/0.1.1/) · [SoX Python package](https://pypi.org/project/sox/1.5.0/)

The owner approved the native downloads, the two-line GPU test within a four-hour session ceiling, and the IAP transfer of the reference WAV and required text with return of the previews. Exact runtime artifact sizes total **3,620,787,726 bytes** including the SoX archive and pip bootstrap wheel. The pinned 2.52 GB checkpoint brings cold payload to about **6.14 GB**, excluding request overhead and retries. Preliminary allocated VM time is **30–90 minutes** at about **$0.21–$0.63 compute**, with a four-hour ceiling of about **$1.69 compute** at the documented public rate of `$0.423016/hour`. Disk, network and actual charges are tracked separately. [Budget](BUDGET.md) · [Pinned checkpoint](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-Base/tree/5d83992436eae1d760afd27aff78a71d676296fc)

### Stage the approved files over owner-operated IAP

In the owner's Windows PowerShell, use the existing [IAP preflight](OPERATIONS.md#preflight-the-existing-vm). After `Status` shows `RUNNING`, run the baseline from the repository root. The command assumes the owner has verified the VM host key. VM lifecycle actions and the gateway smoke test follow the [operations runbook](OPERATIONS.md).

```powershell
Set-Location D:\reSpeak
.\scripts\inference.ps1 Status
.\scripts\inference.ps1 QwenBaseline
```

`QwenBaseline` prints the run ID, stages public setup files and then transfers only the approved reference WAV and transcript. The [VM script](../environments/qwen-native/run-baseline.sh) runs as the non-root owner. It bootstraps pip from a separately verified wheel, installs the hash-pinned packages, builds the reviewed SoX wrapper, runs `pip check`, and verifies the SHA-256 of both safetensors files from the pinned model snapshot. It checks and imports CUDA dependencies before loading Qwen. The PowerShell command gives the remote operation a 110-minute timeout. The owner tracks total allocated time through shutdown.

The same script locks the GPU before setup and checks that there is a single idle L4 immediately before generation. The [native runner](../scripts/qwen-phase1-baseline.py) loads the local snapshot using BF16 and SDPA, sets PyTorch seed `0`, and allows up to 512 generated tokens per line. It saves both WAVs after they decode. The VM script prints process startup, per-line generation time and duration, PyTorch peak allocation and reservation, device VRAM sampled every 250 ms, and return to 0 MiB. Leave additional GPU work paused if the final idle check fails.

### Review and return the speech previews

The owner command returns both WAVs to `private/phase1-prepared/<run-id>/` using separate SCP transfers, including with gcloud's bundled PuTTY. Listen for complete words, intelligible pronunciation, voice similarity and natural pacing. The local normalized footage has 6.72 seconds available. Record which previews fit using their measured durations. Save playback notes and metrics without media or reference text in the report.

After an interruption, run `./scripts/inference.ps1 QwenBaseline -Resume` from Windows PowerShell. It checks the most recent local run ID over IAP and retrieves a completed pair and its available metrics. If the pair is incomplete, it stages a fresh private run and reuses the existing VM environment and cache. The first interrupted local session had no previews available when Windows restarted.

Run `./scripts/inference.ps1 QwenCheck` from Windows PowerShell to inspect the installed wheel tags and perform an import-only smoke check of `soundfile`, `torch`, and `Qwen3TTSModel` over IAP. The smoke check does not access the reference media or transcript. Its failure report includes only the exception type and a bounded message. For a cuSPARSELt load error, it also reads and hashes that installed shared library and reports VM disk space. If `tqdm`, `transformers`, or `triton` lacks `WHEEL` metadata, the baseline runner force-reinstalls only those three exact hash-pinned wheels before `pip check`. It also verifies the cuSPARSELt library against the pinned wheel's uncompressed file size and CRC32, force-reinstalling only that hash-pinned package if either check fails. These targeted repairs avoid rebuilding the rest of the runtime or downloading the model again.

To retrieve a specific completed run, use its printed run ID. This command transfers the existing files without repeating inference.

```powershell
$runId = 'REPLACE_WITH_RUN_ID'
$run = "respeak-inference/private/qwen-native/$runId"
$local = Join-Path 'private/phase1-prepared' $runId
$scope = @('--project=respeak-517419', '--zone=us-east4-c', '--tunnel-through-iap', '--strict-host-key-checking=yes')
gcloud compute scp "respeak-gpu-dev:$run/preview/short.wav" "respeak-gpu-dev:$run/preview/long.wav" $local @scope
```

Use the [owner shutdown procedure](OPERATIONS.md) when the approved session ends. After local retrieval and any approved comparisons are complete, delete the exact owner-only VM run directory and any local private outputs the owner elects to delete.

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
