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
