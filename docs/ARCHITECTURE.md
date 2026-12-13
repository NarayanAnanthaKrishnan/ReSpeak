# ReSpeak architecture

This is the target deployment. Implementation and verification status are tracked separately. [Status](STATUS.md)

## Deployment boundary

| Plane | Responsibilities |
|---|---|
| Windows application | Frontend, application API, business logic, user authentication and authorization, consent and render approval records, orchestration, media preparation, durable job database, and user-visible results. The backend owns the inference credential and is the gateway's application caller. |
| GCP inference | Lightweight FastAPI gateway, model registry, temporary inference job state and media spool, isolated GPU workers, weights, model dependencies, and runtime caches. |

The supplied host is Spot VM `respeak-gpu-dev` in `respeak-517419/us-east4-c`, with expected machine type `g2-standard-4`, one NVIDIA L4 with 24 GB VRAM, and a 100 GB persistent disk. [Deployment settings](../scripts/inference-settings.json) · [Verification status](STATUS.md)

The Phase One gateway deploys independently in a non-root virtual environment for the first live smoke test. A separate Docker build definition packages the same gateway. The gateway listens on VM `127.0.0.1:8000`, forwarded to Windows `127.0.0.1:8080` through owner-operated SSH over GCP IAP. The planned Docker Compose stack gives each model runtime its own image and process environment. Run workers as non-root, use separate private mounts for the temporary spool and persistent model cache, and mount weights read-only for serving. Workers have no published ports. Use private Unix sockets for worker control and keep the Docker socket outside the gateway container. [Docker port publishing](https://docs.docker.com/engine/network/port-publishing/) · [IAP forwarding](https://docs.cloud.google.com/iap/docs/using-tcp-forwarding)

## Inference gateway

| Route | Behavior |
|---|---|
| `GET /health/live` | Returns `200` when the gateway is running and the request is authenticated. |
| `GET /health/ready` | Returns `503` until a model is ready. Later readiness also depends on the scheduler and GPU cleanup. |
| `GET /v1/models` | Returns an empty registry at the gateway gate. Later lists enabled models, supported tasks, and availability. |
| `POST /v1/audio/speech` | OpenAI-compatible speech request with Qwen reference extensions. Waits for a WAV result within a bounded deadline and uses the same scheduler as video jobs. |
| `POST /v1/lip-sync` | Accepts a model ID, source video, and approved WAV as multipart data. Returns `202 Accepted` and an inference job ID. MuseTalk and LatentSync use separate adapters behind this route. |
| `GET /v1/inference/jobs/{id}` | Returns queued, running, succeeded, or failed status and a sanitized failure reason when applicable. |
| `GET /v1/inference/jobs/{id}/output` | Returns the verified, visibly labeled MP4 while the private artifact is available. |

The registry holds each supported model ID, modality, worker mapping, pinned runtime and checkpoint revisions, and availability. Select the Qwen serving runtime after the [native PyTorch and vLLM-Omni comparison](QWEN_EXPERIMENT.md). Add MuseTalk after its independent baseline and LatentSync after its license and resource checks. Keep OpenAI-compatible audio request and response shapes where the operations match. [vLLM-Omni speech API](https://docs.vllm.ai/projects/vllm-omni/en/stable/serving/speech_api/)

## Authentication, media, and scheduling

- The local backend sends a high-entropy bearer token inside the private tunnel. The gateway stores only its SHA-256 verification digest and compares the digest in constant time. Missing or invalid digest configuration fails startup. Authenticate health, model, and job routes and return `401` for rejected credentials. Keep tokens, media, transcripts, and scripts out of logs.
- Resolve user consent and render approval in the local backend. In the same authenticated request as the media, forward an explicit consent assertion and, for lip sync, approval tied to the submitted WAV. The gateway rejects missing or inconsistent assertions, oversized bodies, unsafe filenames or remote media URLs, invalid decoded media, and audio longer than the source. Enforce the 5–15-second source limit and use bounded media tools. Produce and verify the visible AI label before returning a final MP4.
- Stage media in a restricted per-job directory. Delete temporary inputs and partial outputs after completion or failure. Keep a successful output available for a bounded retrieval window, then expire it automatically. Sweep abandoned spool files on startup. The local application retains its authorized copy under its own retention rules.
- Dispatch one GPU job at a time from the bounded queue. Worker control processes stay lightweight and launch a model child only when scheduled. On completion or timeout, reap the child and its descendants and confirm GPU memory returns to the idle baseline before dispatching again. If memory remains occupied, stop dispatch and report unavailable readiness. Warm workers require a later measured decision.
- Keep gateway job state in memory. On gateway restart the local backend reconciles outstanding jobs as interrupted and owns any subsequent retry decision. Keep durable business state and application jobs in the Windows database.
