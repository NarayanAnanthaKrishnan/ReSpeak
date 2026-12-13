# Implementation status

## Phase Zero complete

- Initialized local Git on `main`. The scaffold includes the agent contract, README, ignore rules, model-license draft, decision log, operations runbook, and spend ledger.
- Recorded Windows as the development and application host and GCP as the sole inference host. Documented the OpenAI-compatible speech route, dedicated lip-sync route, and private SSH forwarding.
- Added a standard-library Python CLI, read-only workstation diagnostics, and synthetic text fixtures.

## Local verification on 2026-12-11

| Check | Result |
|---|---|
| `py -3.12 -B -m engine.cli --help` | Passed. Lists the local `doctor` command. |
| `py -3.12 -B -m engine.cli doctor` and `py -3.12 -B -m engine.diagnostics` | Passed. Windows, Python 3.12.3, Git, and a GTX 1650 with 4,096 MiB of VRAM were detected. FFmpeg, FFprobe, and Google Cloud CLI were absent from PATH. SSH resolved to a wrapper and was not run. |
| `py -3.12 -B -m unittest discover -s tests -v` | Five CPU tests passed. |
| `git check-ignore` | Verified representative secrets, private media, generated files, weights, and caches are ignored. The synthetic fixture and `.env.example` are eligible to track. |

The workstation's Python launcher emitted `Could not find platform independent libraries <prefix>` at startup. The listed commands still completed successfully.

## Architecture update complete

- Documented the Windows application plane, single private Docker inference gateway, isolated worker lifecycle, and single-L4 scheduler. The gateway and workers are planned.
- Added `doctor --profile inference` for read-only Linux host preflight and prepared the [first Qwen comparison](QWEN_EXPERIMENT.md). The speech runtime default is open.
- `py -3.12 -B -m unittest discover -s tests -v` passed all eight CPU tests, including simulated L4, missing tools, wrong or multiple GPUs, and failed GPU probes.
- CLI help, the workstation profile, and the standalone diagnostics passed on Windows. The inference profile correctly reported that a Linux host is required. The workstation Python startup warning persists. Google Cloud CLI, FFmpeg, and FFprobe remain absent from the current PATH.

## Phase One gateway gate complete

- Implemented the CPU-only FastAPI gateway, hash-locked dependencies, and non-root Docker build definition. All three routes require a bearer token, compared against the VM's SHA-256 digest. The local client retains the token. Readiness is `503` while the registry is empty.
- Added PowerShell actions for owner status, SSH, preflight, VM start and stop, deployment, digest setup, foreground startup, IAP forwarding, and smoke checks. A deployment stages and checks an inference-only release before atomically activating it. The preflight found Python 3.10.12 without `ensurepip`; the gateway pins Python 3.10-compatible wheels and uses an independently hash-verified pip wheel in the release venv.

### Owner preflight on 2026-12-13

`./scripts/inference.ps1 Diagnostics` succeeded in the owner PowerShell session. The managed terminal's direct `gcloud compute instances describe` received `Access is denied` from the credential store. The owner output verified the following.

| Check | Observed |
|---|---|
| Target and scheduling | `respeak-gpu-dev` in `respeak-517419/us-east4-c` was `RUNNING`, Spot `g2-standard-4` with termination action `STOP` and automatic restart disabled. |
| GPU and RAM | NVIDIA L4, driver `580.196.07`, 23,034 MiB reported VRAM with 0 MiB in use, 15,990 MiB total RAM and 15,165 MiB available. |
| Disk | 100 GB persistent boot disk with `autoDelete=true`. The server path and nearest existing parents of the cache and private paths resolved to the ext4 root filesystem. `df` reported 91 GiB free. Spot `STOP` retains the disk. Owner deletion of the VM can delete the boot disk. |
| OS and packages | Non-root user, Ubuntu 22.04.5 x86-64, glibc 2.35, Python 3.10.12, FFmpeg and FFprobe 4.4.2. The report found no virtual environments in the scanned paths and no matching model packages or configured cache directory. SoX, Docker, and NVIDIA Container Toolkit CLI were absent. |
| Listener | The VM had no listener on port `8000` at preflight. A connection to Windows `127.0.0.1:8080` succeeded from the managed session, but its HTTP probe timed out before deployment. |

### Local checks on 2026-12-13

| Command or check | Outcome |
|---|---|
| `py -3.12 -B -m unittest discover -s tests -v` | 8 tests passed. |
| `./.venv-gateway/Scripts/python.exe -B -m unittest discover -s inference/tests -v` | 5 tests passed, covering startup and authenticated and rejected requests. |
| `./.venv-gateway/Scripts/python.exe -m pip check` and Python 3.10 Linux cross-download with `--require-hashes` | Package compatibility passed on Windows. Linux `cp310` wheel and the conditional exception backport were checked against published hashes. |
| `./tests/test-inference-tooling.ps1` | Passed against a stub gcloud command. Checked tunnel argument boundaries, release contents, failed upload behavior, and digest-only transfer. |
| `./scripts/inference.ps1 Package` and `tar -tf` | The 2,650-byte release ZIP contained exactly `gateway.py`, `requirements.lock`, and `Dockerfile`. |
| Live local Uvicorn and `./scripts/inference.ps1 Verify` | A synthetic credential yielded `200`, `401`, `503`, and `200` with an empty registry over Windows loopback. A missing digest caused Uvicorn startup to exit. |
| Docker engine check | The local Docker CLI was present and its Linux engine pipe was unavailable. The Docker build is unverified. |

### Live verification on 2026-12-13

Owner-operated `./scripts/inference.ps1 Deploy` succeeded on the VM and activated release `93c985aa7c3040a1ab1adc91e16b2080`. The pinned Python 3.10 gateway wheels and bootstrap wheel total 5,555,314 bytes by artifact size. VM `pip check` reported no broken requirements.

The owner's initial `SetDigest` reached the VM through gcloud's bundled Plink, where the SSH stdin upload failed digest validation. The revised action stages only the digest over IAP SCP and installs it without redeploying the gateway. The owner retried `SetDigest` and the VM confirmed installation. The PowerShell checks passed for successful and failed uploads. A local host-helper check passed for valid and invalid uploads, retaining the current digest on invalid input.

The first owner-side `Verify` on Windows port `8080` timed out. Windows `netstat` showed `AgentService` listening on wildcard IPv4 and IPv6 port `8080`. `Tunnel` and `Verify` now accept the same loopback port override. The configured default remains `8080`.

| Owner check | Observed result |
|---|---|
| `./scripts/inference.ps1 StartGateway` | The gateway started. A second startup's `ss` output showed a single Python listener bound to `127.0.0.1:8000` and the script left it running. |
| `./scripts/inference.ps1 Verify -LocalPort 18080` through the owner IAP tunnel | Authenticated `/health/live` returned `200`, anonymous `/health/live` returned `401`, authenticated `/health/ready` returned `503`, and authenticated `/v1/models` returned `200` with an empty registry. |
| Independent unauthenticated HTTP probe over the same forward | Returned `401` with `WWW-Authenticate: Bearer`. |

No model downloads, private transfers, GPU jobs, or VM lifecycle changes were initiated by the implementation. Owner-operated elapsed VM time and actual charges are pending. The Docker build is unverified. Native Qwen remains at its separate approval gate. [Operations](OPERATIONS.md#deploy-and-verify-through-iap) · [Budget](BUDGET.md) · [Native Qwen proposal](QWEN_EXPERIMENT.md#native-qwen-approval-proposal)

## Phase One audio and video pilot on 2026-12-13

The Windows source passed the 5–15 second pilot limit and full decoding of its selected tracks. The 25 fps copy has **6.72 seconds** of footage available for an approved render. The owner confirmed playback review and consent, and the exact transcript is present as an owner-supplied UTF-8 file in the ignored private directory.

| Check | Observed result |
|---|---|
| FFmpeg and FFprobe | The approved Gyan 9.1 Essentials ZIP was 119,467,219 bytes. `Get-FileHash -Algorithm SHA256` matched the publisher's digest before extraction and execution. |
| `py -3.12 -B scripts/prepare-phase1-media.py --ffmpeg-bin private/tools/ffmpeg-9.1-essentials_build/bin` | Passed in 3.89 seconds. The input digest matched before and after. FFprobe reported 6.779230 seconds, 1280×720, 16:9, 0° display rotation, `252500/16763` average fps, H.264 video and two-channel AAC. |
| Reference WAV | Decoded mono signed PCM 16-bit at 24 kHz, 6.528 seconds. FFmpeg `astats` on the source reported a sample peak of −26.21 dBFS. |
| MuseTalk input video | Decoded H.264 at 25 fps, 1280×720, with the same display aspect ratio and no rotation metadata. Video duration 6.72 seconds. The normalized input has its own file. The reference audio is separate. |
| Local regression suite | `py -3.12 -B -m unittest discover -s tests -v` passed 10 tests with `RESPEAK_TEST_FFMPEG_BIN` set. The two FFmpeg cases used synthetic fixtures for rotation and missing audio. The five gateway tests and `./tests/test-inference-tooling.ps1` passed. |
| Gateway probe | `curl.exe --max-time 5` to Windows `127.0.0.1:18080/health/live` returned curl error 56 and no HTTP response. The previous successful owner-operated smoke remains recorded above. |
| Native dependency review | uv 0.11.27 resolved 107 runtime packages for CPython 3.10 on the target Linux platform. Exact official release metadata selected 106 wheels, one SoX source archive, and one independent pip bootstrap wheel. The locked runtime payload totals 3,620,787,726 bytes. The checkpoint listing adds about 2.52 GB. |
| Native runbook checks | pip parsed 106 unique HTTPS wheel references with one SHA-256 each. The VM Bash script passed syntax checks. The pinned pip and Setuptools built the reviewed SoX 1.5.0 source offline into a platform-independent wheel on Windows. The Qwen runner's help and Windows host rejection passed. The PowerShell stub verified owner-only staging, retrieval paths and failure handling. |
| Current media preparation | Re-running the final script against a private staging directory produced byte-identical WAV and MP4 files. The prepared copy and transcript remained in place. |

The owner approved native Qwen downloads, the baseline GPU run, and the reference WAV/text transfer and preview return. The owner's `./scripts/inference.ps1 Status` confirmed that the expected Spot VM and L4 were running. The [QwenBaseline action](QWEN_EXPERIMENT.md#stage-the-approved-files-over-owner-operated-iap) uses the owner's session, separate from the gateway's forward. Runtime installation and CUDA results are pending. Phase One remains open. [Spend ledger](BUDGET.md)

The first owner-run Qwen command was interrupted around a Windows restart. The owner reported that the VM was stopped after the restart. The prepared inputs survived and neither preview had returned locally. `QwenBaseline -Resume` checks the previous VM run for a complete pair before starting any replacement workload. A synthetic owner-tooling check verified that completed previews are retrieved without rerunning inference. The first attempt's remote completion state, allocated time, and charges are pending.

After restart, the owner installed a new gateway digest. Windows port `18080` initially accepted a TCP connection through PuTTY and reset before returning HTTP. A later anonymous probe to `/health/live` returned `401`. The owner then ran `./scripts/inference.ps1 Verify -LocalPort 18080` and confirmed authenticated liveness `200`, anonymous liveness `401`, authenticated readiness `503`, and authenticated model registry `200`. The gateway smoke test passed after the restart.

The owner reran the native baseline. It repaired the three hash-pinned wheels, `pip check` reported no broken requirements, and both checkpoint files passed SHA-256 verification. PyTorch import then failed loading `libcusparseLt.so.0` with “cannot read file data.” Disk has 79 GiB free. The installed library was readable but only 58,720,256 bytes; the official pinned wheel lists 451,980,513 uncompressed bytes for that file. Its expected CRC32 is `ba7eebdb`. The runner now verifies the extracted library's exact size and CRC and force-reinstalls only the pinned cuSPARSELt wheel if validation fails. The Bash syntax check passed.

The subsequent native Qwen run passed imports and generated both WAVs. Reported cold startup was 7.887 seconds. Generation took 9.697 seconds for the 3.76-second short line and 22.1 seconds for the 9.68-second long line. PyTorch peak allocated/reserved VRAM was 2448.8/2808.0 MiB. gcloud SCP with bundled PuTTY initially rejected multiple remote sources. `Receive-QwenPreviews` now copies one WAV per SCP invocation; its PowerShell tooling test passes. The owner resumed and retrieved both previews. Full FFmpeg decode passed for both; each is mono 24 kHz signed PCM16. The short line fits the 6.72-second source duration, while the long line does not. The owner reports clear words and good audio, but the generated timbre differs somewhat from the original. The owner accepts the short WAV for private lip-sync feasibility and will revisit voice matching later. This does not approve a final edited render. The device VRAM sampler result, actual allocated VM time, and charges are pending.

| Remaining check in plan order | Acceptance |
|---|---|
| Native Qwen speech baseline | Both private WAVs decode and playback confirms clear words. The owner accepts the short line for lip-sync feasibility; voice matching remains deferred. Device VRAM sampler, actual allocated time, and charges remain to be recorded. |
| Independent MuseTalk 1.5 | The first preview failed owner playback review. The audible remux and warm-cache comparison passed local media verification. Owner playback review of the comparison is pending. |
| First edited video | Obtain approval of the exact preview WAV and any trim. Render within the 6.72 seconds of available footage, visibly label the entire output `AI-edited`, and verify the approved dialogue in the decoded MP4. |
| Native and vLLM-Omni comparison | Reuse the pinned checkpoint and identical reference inputs and test lines. Measure cold startup, warm latency, and peak device VRAM and compare playback quality before choosing a CLI runtime. |

## MuseTalk feasibility preparation on 2026-12-13

| Check | Outcome |
|---|---|
| `git check-ignore` and `git ls-files -ci --exclude-standard` | The source and normalized videos, transcript, reference WAV, short and long previews, weights, credentials and standalone secret examples are ignored. Zero tracked paths matched the ignore rules. `.env.example` remains eligible for Git. |
| Runtime and assets | Resolved 84 exact Linux wheels, two reviewed source distributions, and 39 source, model, config, notice and pip bootstrap artifacts. The complete cold payload is 7,186,619,350 bytes. Hashes and checkpoint terms are recorded in the locks and [model inventory](../MODEL_LICENSES.md#musetalk-15-private-feasibility-review). |
| OpenMMLab verification | With owner approval, downloaded the 74,384,786-byte MMCV wheel locally and verified its published MD5 before computing SHA-256. No installation was needed to calculate the hash. |
| Windows media | The selected 25 fps video and 3.76-second WAV passed exact-format validation and full decode. The synthetic CPU test trimmed 94 frames, muxed and decoded both tracks, and checked the visible label area at the start and near the end. It also rejected the 9.68-second WAV and excess output frames. |
| Local tooling | `py -3.12 -B -m unittest discover -s tests -v` passed 12 tests in 9.49 seconds with the portable FFmpeg configured. Five CPU gateway tests, Bash syntax, and offline Chumpy/ANTLR wheel builds passed. `./tests/test-inference-tooling.ps1` passed with stubbed IAP operations and real owner-only ACL application outside the managed sandbox. |
| Owner handoff | Owner approved 7.19 GB of cold VM downloads, the 2.80 MB private transfer, one GPU job, and return of the labeled preview and sanitized metrics. The [runbook](MUSETALK_EXPERIMENT.md) records the owner command and approval scope. |

### Owner-operated run on 2026-12-13

`./scripts/inference.ps1 MuseTalkPreview -ApproveMuseTalkPreview -MuseTalkAudioPath <reviewed-short.wav>` completed through IAP. The Linux install built both pinned source packages and `pip check` reported no broken requirements. The runner verified the pinned asset payloads before inference and returned the private labeled preview and metrics.

| Measurement | Result |
|---|---|
| Host setup, including cold download, installation and checks | 269 seconds |
| Inference / worker total | 98 seconds / 133 seconds |
| Windows staging through metrics retrieval | 471.5 seconds, measured from local file creation times |
| L4 memory, sampled every 250 ms | 7,419 MiB device peak and 0 MiB after the job, NVIDIA driver 580.196.07 |
| Returned MP4 | 1,551,511 bytes, 1280×720 H.264 at 25 fps, 94 frames, AAC audio. Both tracks are 3.76 seconds. |
| Independent verification on Windows | `preview.py verify` fully decoded both tracks and matched the worker-reported SHA-256 and size. |

The owner found the preview effectively silent and reported poor lip sync and visibly generated-looking face edits. Decoded audio started at zero alongside the video and matched the input WAV level of −45.47 dBFS RMS and −27.00 dBFS peak. Full decode alone missed this playback failure. The local remux of the approved WAV reached −22.48 dBFS RMS and −3.99 dBFS peak. Both tracks decode, and the encoded video stream SHA-256 matches the original preview. The audible copy remains in the owner-only run directory.

The owner approved one warm-cache comparison with the same footage and WAV. The candidate normalizes the conditioning audio, uses a three-frame median for detected crop coordinates, and narrows both cheek blend widths from 90 to 60. Improved lip alignment and visual quality require playback verification. Full allocated VM time and actual charges remain pending. [Spend ledger](BUDGET.md)

### Warm-cache comparison on 2026-12-13

The first attempt stopped at the initial staging SSH call before private transfer or GPU work. The owner reran `./scripts/inference.ps1 MuseTalkPreview -ApproveMuseTalkPreview -MuseTalkQualityRetry -MuseTalkAudioPath <reviewed-short.wav>` successfully through IAP. The cause of the earlier disconnect is unverified. [Warm-cache recovery steps](MUSETALK_EXPERIMENT.md#warm-cache-quality-comparison)

| Measurement | Result |
|---|---|
| Cache verification / inference / worker total | 27 seconds / 74 seconds / 109 seconds |
| Windows staging through metrics retrieval | 208.1 seconds, measured from local file creation times |
| L4 memory, sampled every 250 ms | 7,431 MiB device peak and 0 MiB after the job |
| Returned MP4 | 1,584,888 bytes, 94 frames at 25 fps, both tracks 3.76 seconds. Windows full decode matched the worker-reported SHA-256 and size. |
| Decoded audio | −22.49 dBFS RMS, −4.00 dBFS peak |
| Confirmed run settings | Pinned cache verified, cheek width 60 per side, crop smoothing and inference audio normalization enabled, `AI-edited` label applied |

The technical checks passed. Owner playback review of audibility, lip alignment, warping, and flicker remains pending. The gate stays open for that review. [Spend ledger](BUDGET.md)

## User-selected media preparation

The owner reported that the VM is stopped and approved Windows implementation and local testing. `./scripts/prepare-musetalk.ps1` accepts a video and dialogue pair with explicit consent. It creates an owner-only job with normalized media and a hash manifest. `./scripts/inference.ps1 MuseTalkPreview -PreparedJob … -ApproveMuseTalkPreview` validates the job before owner-operated IAP and reuses the warm-cache quality settings. [Usage](MUSETALK_EXPERIMENT.md#prepare-a-different-video-and-dialogue)

The real Windows preparation command passed with a synthetic MOV and MP3. It produced a 320×180, 25 fps video and 2.517 seconds of normalized dialogue at −22.0 dBFS RMS. FFmpeg decoded the inputs and prepared tracks, and the resulting ACL allowed only the current owner. `py -3.12 -B -m unittest discover -s tests -v` passed all 15 tests with FFmpeg configured, and five gateway tests passed. Bash syntax and `./tests/test-inference-tooling.ps1` passed. The PowerShell check used stubbed gcloud operations and verified that the prepared pair reaches the warm-cache route and the returned file is checked against its WAV. Legacy preview input and output were also checked locally.

The VM stayed stopped. The next result requires a new owner-approved session and transfer of the selected pair. Use sharper consented footage with the same reviewed 3.76-second WAV for the first comparison. Live results for variable-length dialogue and the quality comparison are unverified.
