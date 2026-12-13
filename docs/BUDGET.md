# GCP spend ledger

| Item | Status |
|---|---|
| MVP ceiling | Proposed $50–75 USD, pending owner approval |
| First experiment allowance | Proposed $5–10 USD, pending owner approval |
| Selected project and zone | `respeak-517419`, `us-east4-c` |
| Current VM, disk, and network rates | Public Spot `g2-standard-4` rate in Northern Virginia was $0.423016/hour on 2026-12-13. Owner billing, disk, and network rates are pending. [Google Cloud Spot pricing](https://cloud.google.com/spot-vms/pricing?hl=en) |
| Phase Zero cloud usage | 0 VM hours and $0 incurred by this implementation |

This ledger tracks activity initiated for ReSpeak. Budget alerts notify the owner about spend. Track allocated VM time from start through stop, including setup, downloads, idle time, and inference. Estimate compute using allocated hours and the confirmed rate, then record actual charges when available. Record disk, network, and other charges separately.

| Date | Phase or run ID | Allocated VM hours | Compute estimate (USD) | Disk and network (USD) | Actual total (USD) | Notes |
|---|---|---:|---:|---:|---:|---|
| 2026-12-11 | Phase Zero | 0 | 0 | 0 | 0 | Local setup only |
| 2026-12-13 | Phase One gateway implementation | 0 initiated | 0 | 0 | 0 incurred by this implementation | Managed GCP describe blocked before the API call. Any owner-operated VM time is unverified. |
| 2026-12-13 | Phase One owner VM preflight and gateway smoke | Pending | Pending | Pending | Pending | Owner verified the existing running VM, deployed the CPU gateway, and passed the IAP smoke test. Wheel sizes total about 5.56 MB. No model work. |
