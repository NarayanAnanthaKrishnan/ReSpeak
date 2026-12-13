# ReSpeak

ReSpeak aims to make it possible to edit dialogue in short videos of yourself or an explicitly consenting adult. The planned workflow previews synthesized speech, asks for render approval, and produces a visibly labeled, lip-synced MP4.

This repository provides a local CLI skeleton, environment diagnostics, and the first CPU-only inference gateway. The application, orchestration, authentication, and database belong on Windows. The gateway and planned model workers run on the GCP GPU VM. The local backend reaches the gateway through SSH over IAP.

## Run the local checks

From the repository root in PowerShell with Python 3.12 and Git available:

```powershell
py -3.12 -B -m engine.cli --help
py -3.12 -B -m engine.cli doctor
py -3.12 -B -m unittest discover -s tests -v
```

The diagnostics also run directly with `py -3.12 -B -m engine.diagnostics`. The Python standard library is sufficient for the local diagnostics. The [owner preflight](docs/OPERATIONS.md#preflight-the-existing-vm) runs through IAP and checks the configured Linux host without a repository checkout.

The CLI currently runs diagnostics. The tracked fixtures are synthetic text. Keep consented recordings, transcripts, weights, and generated files in ignored private storage.

The gateway has a separate CPU dependency lock and tests. See [local gateway checks and owner deployment](docs/OPERATIONS.md#verify-the-gateway-locally).

## Project references

- [Engineering context and phase gates](context.md)
- [Application and inference architecture](docs/ARCHITECTURE.md) and [first Qwen experiment](docs/QWEN_EXPERIMENT.md)
- [Implementation status](docs/STATUS.md) and [decisions](docs/DECISIONS.md)
- [GCP handoff and runbook](docs/OPERATIONS.md) and [spend ledger](docs/BUDGET.md)
- [Draft model-license inventory](MODEL_LICENSES.md)
