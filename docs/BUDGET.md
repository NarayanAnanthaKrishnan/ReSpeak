# GCP spend ledger

| Item | Status |
|---|---|
| MVP ceiling | Proposed $50–75 USD, pending owner approval |
| First experiment allowance | Proposed $5–10 USD, pending owner approval |
| Native Qwen baseline | Owner approved up to four allocated hours, estimated at $1.69 compute at the documented public Spot rate, plus disk and network. The cold download estimate is about 6.14 GB. |
| MuseTalk feasibility | Owner approved 7.19 GB of VM downloads, the 2.80 MB IAP input upload, one GPU run and private result return. Estimated 30–90 allocated minutes, $0.21–$0.64 compute. Proposed ceiling is two hours, about $0.85 compute plus disk and network. [Estimate and scope](MUSETALK_EXPERIMENT.md#approval-and-expected-cost) |
| Selected project and zone | `respeak-517419`, `us-east4-c` |
| Current VM, disk, and network rates | Public Spot `g2-standard-4` rate in Northern Virginia was $0.423016/hour on 2026-12-13. Owner billing, disk, and network rates are pending. [Google Cloud Spot pricing](https://cloud.google.com/spot-vms/pricing?hl=en) |
| Phase Zero cloud usage | 0 VM hours and $0 incurred by this implementation |

This ledger tracks activity initiated for ReSpeak. Budget alerts notify the owner about spend. Track allocated VM time from start through stop, including setup, downloads, idle time, and inference. Estimate compute using allocated hours and the confirmed rate, then record actual charges when available. Record disk, network, and other charges separately.

| Date | Phase or run ID | Allocated VM hours | Compute estimate (USD) | Disk and network (USD) | Actual total (USD) | Notes |
|---|---|---:|---:|---:|---:|---|
| 2026-12-11 | Phase Zero | 0 | 0 | 0 | 0 | Local setup only |
| 2026-12-13 | Phase One gateway implementation | 0 initiated | 0 | 0 | 0 incurred by this implementation | Managed GCP describe blocked before the API call. Any owner-operated VM time is unverified. |
| 2026-12-13 | Phase One owner VM preflight and gateway smoke | Pending | Pending | Pending | Pending | Owner verified the existing running VM, deployed the CPU gateway, and passed the IAP smoke test. Wheel sizes total about 5.56 MB. No model work. |
| 2026-12-13 | Phase One local media prep and native lock | 0 initiated | 0 | 0 incurred by this work | 0 incurred by this work | Public tooling and package metadata were acquired on Windows. The owner-authenticated native GPU session and its charges are pending. |
| 2026-12-13 | First owner native Qwen attempt | Pending | Pending | Pending | Pending | The Windows session was interrupted and the owner reported the VM stopped. No previews returned locally. |
| 2026-12-13 | MuseTalk feasibility local preparation | 0 initiated | 0 | 0 incurred by this work | 0 incurred by this work | Reviewed public metadata, downloaded the approved 74,384,786-byte MMCV wheel to Windows, and tested locally. |
| 2026-12-13 | Owner MuseTalk feasibility preview | Pending | $0.055 for the measured command interval | Pending | Pending | Windows staging to metrics retrieval was 471.5 seconds (0.1310 h) at the $0.423016/h estimate. Setup and worker time on the VM totaled 402 seconds. VM start, stop, idle time and actual billing remain pending. |
| 2026-12-13 | MuseTalk local audio repair | 0 initiated | 0 | 0 incurred by this work | 0 incurred by this work | Remuxed existing owner-only audio and video locally. |
| 2026-12-13 | Owner MuseTalk warm-cache comparison | Pending | $0.0245 for the measured successful command interval | Pending | Pending | Windows staging to metrics retrieval was 208.1 seconds (0.0578 h) at the $0.423016/h estimate. Setup and worker time on the VM totaled 136 seconds. The initial SSH failure reached neither private transfer nor GPU execution. VM allocation outside the successful command interval and actual charges remain unverified. |
| 2026-12-13 | Windows user-selected media preparation | 0 initiated | $0 incurred by this work | $0 incurred by this work | $0 incurred by this work | Synthetic and local compatibility checks only. Owner reported the VM was stopped. |
