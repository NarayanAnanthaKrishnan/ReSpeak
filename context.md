# ReSpeak — project context and engineering execution plan

**Version:** 0.3 application and inference planes | **Date:** 2026-12-11 | **Status:** See [implementation status](docs/STATUS.md). VM readiness and model execution are unverified.

This file is the source of truth for a coding agent taking over ReSpeak. Treat estimates as hypotheses, not measured results. The owner is a software/ML engineer familiar with Python, FastAPI, Next.js, TypeScript, Docker, Git, AWS and GCP. Prior work includes Swaylytics, a self-hosted LLM inference and agentic analytics project. ReSpeak is an independent open-source portfolio project; no employer or interview context is needed to implement it.

## 1. Mission and scope

Build a self-hostable video dialogue editor for a person's own or explicitly consented footage. The user uploads a short talking-head video, supplies new dialogue, previews generated speech, approves a render, and receives a visibly labeled AI-edited MP4 with synchronized lip movements. Prefer pretrained open-weight models; no paid generation API or model training is required for v0.1. Our application code should use Apache-2.0 (owner approval before publishing); upstream models retain their own terms.

The technical contribution is a reproducible multimodal inference engine, provider isolation, reliable job handling, observable GPU economics and benchmark-driven quality/cost choices. Do not claim that the general concept is novel or that we trained the upstream models.

Develop and run the frontend, business logic, orchestration, user authentication, consent records, and database on Windows. The local backend alone holds the inference credential and calls the GCP inference gateway through SSH over IAP. The VM hosts the gateway, isolated model workers, weights, dependencies, and temporary inference artifacts. See [architecture](docs/ARCHITECTURE.md) for the boundary and planned interfaces.

### MVP acceptance boundaries

- One adult, explicitly consenting speaker; English; 5–15 s source footage; clear front-facing face and speech; no background music; 480p/720p output target; normalized FPS appropriate to provider (MuseTalk: 25 fps).
- Use existing footage, not unconstrained video generation. Source footage must cover target audio duration. Reject longer dialogue and request shortening or longer footage; do not silently loop, stretch or truncate speech. Trim the source to matching output duration if the user approves.
- Audio preview and explicit render approval; output original versus edited video; persistent generation status and downloadable MP4; metrics and visible AI-generated label.
- Local/private demo only for live uploads. Public portfolio demo uses consented, disclosed prerecorded samples. Do not deploy anonymous arbitrary-likeness or voice-generation endpoints.
- No custom training, multi-speaker, arbitrary-length avatars, public billing, Kubernetes, Terraform, LLM agents or complex routing in first vertical slice. Add features only after real output works.

## 2. Agent operating contract (copy a concise version into root AGENTS.md)

1. Read this entire file, inspect repository and git state, then read official model documentation before changing code. Do not invent model APIs, flags, pricing, benchmark numbers, licensing or completed work.
2. Work one phase at a time; start with Phase 0, then Phase 1. Make a short implementation plan and define tests/acceptance criteria. Maintain `docs/STATUS.md` (completed, pending, blockers, next steps) and `docs/DECISIONS.md` (date, alternatives, rationale).
3. Never create, start, resize, delete or expose billable infrastructure, purchase credits, enable paid APIs, download gated weights under someone's credentials, install privileged system packages, or transfer private media without explicit owner approval. Read-only diagnostics and local code edits are allowed within the workspace. Ask before large downloads or GPU runs; state expected runtime, spend and destination. Never bypass sandbox/approval controls.
4. Use official upstream repos and pinned revisions, validate licenses including checkpoints and dependencies, and isolate model environments. Inspect installation scripts before running. Avoid executing arbitrary downloaded code. Do not modify upstream source in place; keep patches separate and documented.
5. No cloud owner credentials, service-account keys, private SSH keys, tokens, reference media, cached voice embeddings, or generated private media in Git, prompts, logs or shared artifacts. No unapproved public exposure. Use least privilege and owner-mediated SSH authentication. Do not install an agent on a production worker or run as root.
6. Maintain small commits, review diffs, do not overwrite unrelated user changes or force push. Owner approves public release. Add unit tests and opt-in real GPU smoke tests. Report actual commands run, outcomes, failures and untested assumptions.
7. Preserve explicit consent, AI labeling, private storage, deletion, input restrictions and authorization. Never add an option to disable disclosure or bypass consent. A checkbox alone is insufficient for a public service; public live generation is out of scope until identity/consent verification and abuse controls are designed.
8. Stop work at each phase gate and report deliverables, metrics, costs and the next proposed action. No fake sample results. A fixture/demo mode must be visibly labeled.

## 3. Model strategy and references

| Stage | Default | Alternative | Notes |
|---|---|---|---|
| Audio extraction / mux | FFmpeg / FFprobe | none | CPU; inspect input and output |
| Transcription | Manual reference transcript | Faster Whisper later | Run any transcription model on GCP |
| Speech | Qwen3-TTS-12Hz-0.6B-Base | Native PyTorch and vLLM-Omni are serving candidates; 1.7B Base later | Compare the candidates before selecting a default. Use a reference WAV and its exact transcript. |
| Lip sync | MuseTalk 1.5 first | LatentSync 1.5/1.6 behind the same gateway route after feasibility checks | Establish independent upstream baselines. LatentSync upstream reports minimums of 18 GB for 1.6 and 8 GB for 1.5. |
| Evaluation | JiWER, SyncNet if appropriate, manual review | provider-specific quality metrics | Do not equate WER with lip sync quality |
| Future | OpenVoice, Chatterbox, InfiniteTalk, Wan speech-to-video | research only | Verify current maintenance, licenses and GPU requirements before integration |

Qwen3-TTS code/checkpoint is a candidate Apache-2.0 choice; MuseTalk upstream states commercial use allowed but inspect dependencies and assets; LatentSync code vs checkpoint licenses may differ (check OpenRAIL++ terms). F5-TTS pretrained weights and Wav2Lip have noncommercial restrictions in their upstream releases; keep out of commercial-default integrations. Record exact model ID, revision, license URL, obligations and redistributability in `MODEL_LICENSES.md`. Do not redistribute upstream weights until verified. Keep third-party notices.

Official references (reviewed as planning sources, not a tested integration):
- https://github.com/QwenLM/Qwen3-TTS
- https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-Base
- https://docs.vllm.ai/projects/vllm-omni/en/stable/serving/speech_api/
- https://github.com/TMElyralab/MuseTalk
- https://github.com/bytedance/LatentSync
- https://huggingface.co/ByteDance/LatentSync-1.6
- https://github.com/SYSTRAN/faster-whisper
- https://ffmpeg.org/documentation.html
- https://github.com/jitsi/jiwer (verify current project URL and docs)

## 4. Infrastructure and budget

The supplied inference target is Spot instance `respeak-gpu-dev` in project `respeak-517419` and zone `us-east4-c`. The expected configuration is `g2-standard-4` with one NVIDIA L4 (24 GB VRAM), 4 vCPUs, 16 GiB RAM, and a 100 GB persistent disk. The inference profile targets Ubuntu/Linux. Verify the actual VM, disk space, driver, quota, current rates, and access before scheduling a paid experiment.

The planning baseline used an illustrative $0.707/h on-demand rate. At that rate, 5 h is about $3.54 and 20 h is about $14.14 for compute. Disk, network, and taxes are separate. Use the actual rate in the selected zone before approving a session.

Plan $50–75 total spend ceiling (human approval policy, not a provider-enforced cap). Initial authorization: ask owner before any provisioning; suggest $5–10 first experiment allowance, then review. 18–33 VM/GPU billable hours across the MVP, 30–53 engineering hours as a target; allow 50–70 engineering hours if dependency conflicts and quality work are significant. Keep $15–20 contingency. GPU compute cost is wall-clock allocated VM time, including downloads, debugging and idle time. Budget alerts are not a hard cap. Stop VM after each session; storage/snapshots/static IP and other resources may still bill. Track actual usage, never claim zero cost due to possible credits.

### Workstation and GPU host

Keep the working tree, Git tooling, CLI, and application stack on Windows. The owner operates Google Cloud CLI and OpenSSH from the local terminal and verifies the VM host identity. Deploy the lightweight inference gateway and non-root worker containers independently. Use OS Login with IAP SSH forwarding and publish only the gateway on VM loopback. Keep checkpoints and caches on the private persistent disk. Use an expiring private spool for inference media.

See [operations](docs/OPERATIONS.md) for the owner checklist, forwarding commands, model smoke tests, and shutdown procedure. Record the approved spending limit and actual charges in the [spend ledger](docs/BUDGET.md). If GCP access or capacity is pending, continue CPU development with synthetic fixtures and wait for approved GCP capacity to run models.

## 5. Repository and design

```text
respeak/
  AGENTS.md                   # short persistent agent contract, points to context.md
  context.md                  # this file
  README.md
  LICENSE
  MODEL_LICENSES.md
  SECURITY.md
  CONTRIBUTING.md
  .gitignore
  .env.example
  docs/{STATUS,DECISIONS,ARCHITECTURE,OPERATIONS,BUDGET,BENCHMARKS}.md
  apps/web/                   # Next.js, later
  apps/api/                   # FastAPI, later
  engine/
    contracts.py              # typed requests, artifacts and metrics
    pipeline.py               # deterministic orchestrator
    cli.py                    # local command-line entry point
    diagnostics.py            # read-only workstation and inference host checks
    media.py
    transcription/
    evaluation/
  inference/                  # GCP gateway, worker adapters, and Docker deployment, planned
  scripts/                    # explicit bootstrap, diagnostic, smoke scripts
  environments/               # isolated provider env manifests, pinned revisions
  benchmarks/                 # manifests with synthetic/consented IDs, sanitized results
  tests/                      # unit, integration, opt-in gpu
  .github/workflows/          # CPU checks only initially
```

Do not build empty scaffolding for future features beyond minimal interfaces. Ignore `.env*` except `.env.example`, `.venv*`, model weights, `private/`, generated media, caches, logs containing private data and local benchmark inputs. Use a private repository until publication review. No actual voice/face data in Git. Use random job IDs, not names, in paths/logs.

### Data flow

On Windows, validate and normalize the source with FFprobe and FFmpeg. Extract the reference WAV and use the manually prepared exact transcript. The local backend submits the consented speech request to the gateway, checks the resulting WAV duration against the source, and presents it for preview. After explicit approval of that WAV, the backend submits it with the source video for lip sync, polls the inference job, and retrieves the verified, visibly labeled MP4. Store the result privately with the local job record and sanitized metrics.

### Private model HTTP interfaces

The planned FastAPI gateway offers a model registry, health checks, OpenAI-compatible audio speech with reference extensions, and asynchronous lip sync for MuseTalk and LatentSync. Both inference routes submit work to one bounded GPU scheduler. Track execution transiently on the gateway and persist job history in the local application database. The gateway authenticates the backend, validates consent and render approval assertions and decoded inputs, and expires private temporary media. Isolate runtimes, use bounded timeouts, and verify that GPU memory is released before starting the next job. See the [gateway contract](docs/ARCHITECTURE.md#inference-gateway) for details.

### Local application job state and API (Phase 3)

`QUEUED -> VALIDATING -> AUDIO_READY -> AWAITING_APPROVAL -> RENDERING -> VERIFYING -> COMPLETED`; terminal `FAILED`/`CANCELLED`. Separate audio preview and render submission so approval is meaningful. SQLite metadata + local private files initially; one worker process, concurrency 1; state transitions persisted and restart reconciles stale jobs, no silent auto-retry. Future queue/object storage only after need.

- POST `/v1/assets` upload with consent declaration, limits and media validation
- POST `/v1/jobs` create audio preview job (source asset, script, provider)
- GET `/v1/jobs/{id}` status/metrics
- POST `/v1/jobs/{id}/render` explicit approval of current audio artifact/duration/config; idempotency key
- GET `/v1/jobs/{id}/events` SSE or polling initially
- GET `/v1/jobs/{id}/output` authorized download
- POST `/v1/jobs/{id}/cancel` cancel pending work; running process cancellation if implemented and tested
- DELETE `/v1/assets/{id}` delete source and derived artifacts, with documented retention behavior
- GET `/v1/models` list implemented providers, not speculative catalog

Use authenticated private access for live inputs; local loopback initial. Never trust user paths, MIME headers, cost or ownership claims. Enforce max body size before writing; FFmpeg time/resource bounds; allowlisted input formats, no URL inputs or remote fetches from arbitrary user URLs; validate actual decoded media. No secrets or scripts/reference text in logs by default. Clean temporary data after failures; configurable retention (e.g. 24 hours demo, delete on request). Remove artifacts including speaker representations and backups according to documented retention. Explicit consent and visible label on all final outputs. No arbitrary third-party target clips, nonconsensual content or deceptive impersonation.

## 6. Phased implementation plan and gates

### Phase 0 — Scope, workstation and infrastructure readiness (2–3 engineering h; no GPU until approved)
- Initialize Git and add root AGENTS.md, docs, ignore rules, the draft model-license inventory, spend ledger, local CLI skeleton, read-only diagnostics, and synthetic fixtures.
- Record the Windows/GCP split, private endpoint contracts, and Phase One owner checklist. Keep consented sample capture and transfer at the handoff.
- **Exit:** Git initialized, architecture and decisions documented, private data excluded by ignore rules, and local CLI and CPU checks passing. GCP access, approved spend, and live endpoint verification may remain pending. Continue local CPU work with synthetic fixtures while waiting for approved GCP capacity.

### Phase 1 — Independent model feasibility (4–8 engineering h; 3–6 billable GPU/VM h)
- Confirm VM access, quota, rates, and spend limit for the supplied GCP target. Obtain approval for large downloads, private media transfer, and GPU runs.
- Run the inference-host diagnostics, then verify Docker GPU passthrough and CUDA in each isolated runtime during an approved session. Pin artifacts and review exact licenses.
- Follow the [Qwen comparison proposal](docs/QWEN_EXPERIMENT.md). Measure native PyTorch and vLLM-Omni on the same checkpoint and choose a default after reviewing the results. Run MuseTalk independently with known-good audio after the speech runtime exits. Verify real outputs, record failures and costs, and keep media private.
- **Exit:** One real generated speech WAV and one independently working lip-sync MP4; both reproducible from documented commands. Actual quality and licensing constraints documented. If either fails, debug before UI. Fallback: smaller model or provider-specific environment, not fabricated demo outputs.

### Phase 2 — Vertical slice, CLI and reproducibility (4–6 engineering h; 2–4 GPU h)
- Implement the independently deployable Docker inference gateway, bounded scheduler, registry, selected speech adapter, and MuseTalk worker. Connect the local client, media validation, job workspace, errors and timeouts, output label, metrics, and CLI. Make audio preview and approved render two explicit CLI steps. Reject long audio and require approval for a source trim. Test invalid files, failed requests or subprocesses, missing artifacts, cleanup boundaries, and output validation.
- **Exit:** one command for preview and another for approved render; same consented source + new script yields a valid MP4; reproducible setup and sanitized manifest; tests passing. Capture before/after demo.

### Phase 3 — Private full-stack MVP (6–10 engineering h; 2–4 GPU h)
- FastAPI + Pydantic, SQLite, private file storage, separate worker, bounded queue, upload limits, idempotent render, status polling/SSE. Next.js UI: original video, script editor, generated audio preview, approval, stage progress, result/download, clear AI label and errors. Start with polling; SSE if straightforward.
- **Exit:** The browser connects to the app on Windows and the local backend reaches the GCP gateway through the SSH tunnel. Repeated submission does not double render. Verify invalid inputs, failure cleanup, owner access checks, and deletion.

### Phase 4 — Multiple providers and benchmarking (6–10 engineering h; 6–10 GPU h)
- Add Qwen 1.7B and the isolated LatentSync worker to the gateway registry after checking checkpoint terms, dependencies, and VRAM. Benchmark independent stages and end-to-end runs on the same inputs. Profile cold and warm runtime, peak memory, per-stage durations, and failures. Add rule-based routing based on measured quality, cost, and memory.
- **Exit:** at least two working configs, reproducible benchmark CSV/JSON, real measured results and sample count; no quality/cost claims unsupported by measurement. If 1.6 fails on L4, keep it experimental, do not silently move to expensive GPU.

### Phase 5 — Optimize and harden (4–8 engineering h; 3–5 GPU h)
- Choose measured bottleneck: cached preprocessing, model warm loading, precision, batching (where provider supports), or process overhead. Benchmark before/after under identical conditions; cache private artifacts keyed by input + model revision + settings and tenant/job, enforce expiry. Add bounded retries only for classified transient failures, recovery of completed stages, tests and cost limits. Avoid excessive automatic retries.
- **Exit:** at least one demonstrated improvement or documented negative result; reliable cleanup, timeout, duplicate requests, crash recovery and access checks; limitations listed.

### Phase 6 — Release and deployment (4–8 engineering h; 2–4 GPU h)
- Reproducible setup or containers, CI CPU tests, release checklist, license review, docs, architecture diagram, demo video, sanitized benchmarks. Deploy a public static demo using only the owner's consented and labeled examples. Keep model inference private on GCP.
- **Exit:** another developer can reproduce the private CLI demo with documented GPU; build/test verification; owner reviews all artifacts, Git history, permissions and licenses before publication; version tag only after approval. Resume bullets reflect shipped features and measured numbers only.

### Phase 7 — Advanced research backlog (not required for MVP)
Selective sentence replacement with alignment and boundary blending; multilingual speech; SDK/CLI packaging; deployment queue with persistent object storage; per-model cost/quality profiles; long-form audio-driven generation with InfiniteTalk/Wan on larger GPU only after separate budget and license approval. Public live product requires verified consent, abuse prevention, user management, privacy/retention and security review.

Phases overlap in calendar days. Rough scheduling: Day 1 setup/independent inference; Days 2–3 CLI/first demo; Days 4–6 web MVP; Days 7–10 benchmarks; Days 11–14 optimization/docs/release. Real schedule depends on dependency, quota and quality blockers. Detailed phases sum to 30–53 engineering h for phases 0–6, excluding learning, interruptions and optional work; GPU estimates sum to 18–33 h. The earlier 30–46 engineering h / 18–30 GPU h baseline was more optimistic. Track actual time rather than pretending fixed schedule.

## 7. Evaluation data and protocol

Start with 1 self-recorded clip, expand to 3 easy clips and then 10 distinct conditions (lighting, glasses, facial expression, moderate head movement, etc.). Record 1080p source, normalize for each provider; clear single voice and unobstructed mouth; accurate reference transcript. Prepare short target scripts with varied syllables and duration. Do not include third-party personal footage without explicit permission. Use synthetic fixtures for tests; keep actual media private; publish only separately consented samples. Consent record must be distinct from arbitrary upload metadata and deletion must include cached representations.

- Baseline: 3 clips × 2 scripts × 2 configs = 12 runs; then 10 clips × 2 audio models × 3 video models = 60 runs (one chosen target script per clip, or increase count explicitly). At 4 min/run, 60 runs ~4 GPU h, +50% overhead ~6 h, ~$4.24 at $0.707/h. Actual wall time may vary greatly.
- Metrics: input/output duration, ASR WER versus target dialogue (not a lip-sync measure), SyncNet LSE-D/LSE-C if validated for data/domain, human review of identity preservation/visual artifacts and synchronization, per-stage and end-to-end latency, warm/cold state, GPU peak allocated/reserved memory, failure reason, real-time factor, billed cost estimate. Avoid collecting biometric embeddings unless needed, consented, private and deleted; human review sufficient initially.
- Include GPU type, driver/CUDA/PyTorch versions, model/checkpoint revisions, inference parameters, resolution/FPS, seed where applicable, sample count, run IDs, start/end, quality labels, failures. Compare like-for-like, report median and p95 only with sample count, include all failures and actual overhead. Cost estimate = billable allocated hours × hourly rate plus separately recorded storage/network. No fabricated improvements.
- Baseline timing hypothesis for 10s clip on 24 GB GPU: TTS 3–30 s, preprocessing 5–30 s, MuseTalk 10–90 s, LatentSync 1.5 1–4 min, 1.6 2–8 min; E2E 0.5–3 min fast / 1.5–6 min balanced / 3–10 min quality. Not measured; update after Phase 1. Cold starts can exceed these ranges.

## 8. Daily operations checklist

Before session: confirm budget remaining and current rate; start only with approval; confirm SSH/host/GPU/disk; use correct env and working tree; plan experiment with max duration. During: record command, config, start/end, watch VRAM/host RAM/disk; abort repeated OOM or unexpected downloads; use `tmux` and bounded jobs only when approved. After: save artifacts privately, update metrics/status/cost ledger, commit code, review git diff, stop GPU VM from local console/CLI, verify TERMINATED, review storage/IP and actual billing. An agent cannot guarantee spending cap; keep owner control.

## 9. Resume/portfolio outcome

Future title: **ReSpeak | Open-source multimodal video editing and GPU inference platform**. Potential bullets (only after actually implemented):
- Built a self-hostable speech synthesis and video lip-sync pipeline using pretrained models, FastAPI and Next.js.
- Implemented interchangeable GPU inference providers with asynchronous jobs, memory-aware execution and reproducible evaluation of latency, VRAM and cost.
- Optimized [measured bottleneck] by [measured result] against a documented baseline.
- Shipped reproducible deployment, private media processing and consent/disclosure safeguards.

README: problem, 30-second disclosed demo, quickstart, GPU matrix, architecture, actual benchmarks, model licenses, known limitations, privacy/safety, contribution guide. No claim of model training or user adoption unless true.

## 10. Current handoff

The local Phase Zero gate is complete. Phase One has a CPU-only gateway and owner-operated diagnostics and deployment tooling. See [status](docs/STATUS.md), [decisions](docs/DECISIONS.md), and [operations](docs/OPERATIONS.md) for the live gateway gate and model approval steps.

## 11. Open decisions / blockers

- The owner supplied the GCP project and zone. Confirm the VM identity, quota, pricing, billing, spending limit, and SSH access through IAP before the first paid session.
- Actual GPU speed, memory, checkpoint downloads, environment compatibility, voice/video quality and license obligations are not tested; verify official upstream revisions before implementation.
- No public live service until consent/auth/abuse/privacy review; private proof of concept is the target.
- ReSpeak is a working name; verify name conflicts before release. Application license and $75 cap are proposed decisions subject to owner approval.
