# MuseTalk 1.5 feasibility preview

The owner accepted the 3.76-second short WAV for this private test despite the timbre mismatch. It fits the 6.72-second 25 fps footage. Use the first 94 frames and retain the full WAV. The owner reviews lip alignment, face warping, flicker, and synchronization drift in the labeled output. A final edited render has its own approval.

## Prepare a different video and dialogue

In PowerShell, select an MP4 or MOV video with 5–15 seconds of footage and a WAV, MP3, or M4A with the complete dialogue. Confirm that the subject consented to the private feasibility preview.

```powershell
$job = ./scripts/prepare-musetalk.ps1 -VideoPath 'C:\Videos\new-clip.mov' -AudioPath 'C:\Audio\dialogue.wav' -ConfirmConsent
```

Preparation runs on Windows and leaves the originals intact. The owner-only folder under `private/musetalk-jobs/` contains `source-25fps.mp4`, `dialogue.wav`, and `job.json`. The video retains its orientation and aspect ratio within a 720p-size frame. The WAV is mono 24 kHz PCM and normalized with peak headroom. The command rejects corrupt files, silent or unusably quiet audio, dialogue too short to produce two model frames, and dialogue longer than the source. Open the WAV locally to review it before approving transfer.

After separate approval of the selected files, VM session, and GPU run, use owner-operated IAP to submit the prepared job. The command verifies the manifest hashes and checks the pinned warm cache before it uploads the video and WAV. It writes the labeled preview and metrics to the owner-only output folder under `private/musetalk-previews/`. Use the job path returned above even if you reopen PowerShell. [GCP SSH through IAP](https://docs.cloud.google.com/compute/docs/connect/ssh-using-iap)

```powershell
./scripts/inference.ps1 MuseTalkPreview -PreparedJob $job -ApproveMuseTalkPreview
```

For the first comparison, choose a sharper, well-lit recording and pass the same reviewed 3.76-second WAV used in the last run. The prepared-job command uses that run's warm-cache profile with crop smoothing, normalized conditioning audio, and cheek width 60. Review mouth detail, lip timing, and flicker against the last preview. Then keep the tested video fixed and prepare a job with a different audio file.

## Approval and expected cost

The owner approved the public runtime and model downloads, one independent GPU run, and transfer of the prepared 25 fps video and short WAV to `respeak-gpu-dev` in `respeak-517419/us-east4-c`. The two input files total 2,798,180 bytes. The output preview and metrics travel back over IAP to the owner-only folder `private/musetalk-previews/<run-id>/` on Windows. Cloud VM lifecycle changes require separate approval.

| Item | Estimate |
|---|---:|
| Linux runtime, including its two build sources | 2,701,705,232 bytes |
| Checkpoints, source files, configs, notices, and pip bootstrap | 4,484,914,118 bytes |
| Total cold download on the VM | **7,186,619,350 bytes (7.19 GB)** |
| Setup and one run, including cold download and transfer | 30–90 allocated minutes |
| One 3.76-second GPU inference | 10–90 seconds, with an 8-minute process deadline |
| Compute for estimated allocated time | $0.21–$0.64 at $0.423016/hour |
| Proposed session ceiling | 2 allocated hours, about $0.85 compute, plus separately billed disk and network |

The time and cost numbers are estimates. Spot pricing and capacity can change. Record the owner-confirmed allocated time, rate, storage/network charges and actual total after the session. [Google Cloud Spot pricing](https://cloud.google.com/spot-vms/pricing?hl=en)

## Owner-operated run

After approval, check the VM status in the owner PowerShell session. The command uses the existing IAP SSH identity and strict host-key checking. It performs setup and a CUDA/import check before it uploads either private input. Use the exact short WAV the owner reviewed.

```powershell
./scripts/inference.ps1 Status
./scripts/inference.ps1 MuseTalkPreview -ApproveMuseTalkPreview -MuseTalkAudioPath 'private/phase1-prepared/<qwen-run-id>/short.wav'
```

The worker uses a non-root Python 3.10 venv and the upstream batch entry point with half precision and batch size 8. The asset manifest verifies size and SHA-256 on download and before inference. The runtime and source-build locks contain one artifact and one SHA-256 per dependency. The runner holds the same GPU lock used by native Qwen and requires an idle L4 before starting. It verifies that GPU memory returns to 0 MiB and there are no CUDA processes before publishing a result. The output uses the reviewed WAV and includes a burned-in `AI-edited` label on every frame. The VM and Windows both fully decode the returned MP4 tracks. [Asset lock](../environments/musetalk/assets.lock) · [Runtime lock](../environments/musetalk/runtime.lock) · [Source-build lock](../environments/musetalk/build-sources.lock) · [Pinned batch inference](https://github.com/TMElyralab/MuseTalk/blob/0a89dec45a0192b824e3cf4daf96c239440c5ed8/scripts/inference.py)

The run removes private inputs and intermediate files from the VM when the worker exits. The Windows wrapper removes the VM job directory after retrieval or failure. If IAP disconnects or Spot interrupts cleanup, its job ID identifies the directory under `respeak-inference/private/musetalk/`. After reconnecting and confirming the job has ended, remove that specific directory from the owner SSH session. The verified model and runtime cache can be reused with the same lock files.

Review the labeled preview privately and record results for mouth alignment, warping, flicker, and drift. Record setup and inference times, peak sampled device VRAM, VRAM after the job, both track durations, and actual allocated VM time and charges in the status and spend ledger.

## Warm-cache quality comparison

The owner rejected the first preview's audio level, lip sync, and visual quality and approved one warm-cache comparison using the same media. The retry stops before private transfer if the pinned cache fails verification. It uses constant audio gain with peak headroom for conditioning and playback, smooths face-crop coordinates over three consecutive frames, and narrows MuseTalk's jaw-mode cheek blend from 90 to 60 on each side. Frame timing and the visible `AI-edited` label are preserved. Review the candidate alongside the audible remux of the first preview. [Pinned MuseTalk jaw blend](https://github.com/TMElyralab/MuseTalk/blob/0a89dec45a0192b824e3cf4daf96c239440c5ed8/musetalk/utils/face_parsing/__init__.py)

```powershell
./scripts/inference.ps1 MuseTalkPreview -ApproveMuseTalkPreview -MuseTalkQualityRetry -MuseTalkAudioPath 'private/phase1-prepared/<qwen-run-id>/short.wav'
```

If the first SSH call fails before the wrapper prints the run ID, check VM state from the owner PowerShell. For a running VM, verify a simple remote command through the same IAP route. These checks leave the comparison inputs on Windows.

```powershell
./scripts/inference.ps1 Status
gcloud compute ssh respeak-gpu-dev --project=respeak-517419 --zone=us-east4-c --tunnel-through-iap --strict-host-key-checking=yes --command=true
```

If the VM reports `TERMINATED`, a separately approved start is required. For a running VM whose SSH check still fails, use the IAP troubleshooter below and record which check fails. Any prompt to enable an API requires separate approval. Retry the comparison after SSH works and the earlier failure is confirmed to have occurred before inference. [Google Cloud SSH troubleshooting](https://docs.cloud.google.com/compute/docs/troubleshooting/troubleshooting-ssh-errors) · [Spot VM lifecycle](https://docs.cloud.google.com/compute/docs/instances/spot)

```powershell
gcloud compute ssh respeak-gpu-dev --project=respeak-517419 --zone=us-east4-c --tunnel-through-iap --strict-host-key-checking=yes --troubleshoot
```
