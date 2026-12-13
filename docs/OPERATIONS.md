# Operations

## Preflight the existing VM

Run these from the repository root in the owner's authenticated PowerShell. The target, ports, and VM home-relative paths are in [inference settings](../scripts/inference-settings.json). Confirm the VM is running in an approved session. Use `Status` first if its state is unknown. Start and stop are separate owner actions.

```powershell
./scripts/inference.ps1 Status
./scripts/inference.ps1 Ssh -DryRun
./scripts/inference.ps1 Diagnostics
```

If the host key has yet to be recorded, establish it with `./scripts/inference.ps1 Ssh` after verifying the key through a trusted channel. Keep OS Login and IAP authentication in the owner terminal. The remaining SSH and SCP actions require a known host key. [GCP SSH through IAP](https://docs.cloud.google.com/compute/docs/connect/ssh-using-iap)

Review Spot termination action and disk `autoDelete` values. Match the server and model-cache mount sources to retained persistent disks before deployment. The report uses the closest existing parent for paths that have yet to be created. If Spot is configured to delete the instance, verify that the backing disks survive deletion and that the owner has a recovery path. Verify a non-root runtime user, one L4, the Linux distribution and driver, RAM, free disk, Python versions, `ensurepip`, existing virtual environments, installed package metadata, FFmpeg, FFprobe, SoX, and Docker. The environment inventory covers common project paths and the configured releases directory. Package metadata probes avoid importing model packages or initializing CUDA. Docker GPU access, egress, quota, and the billing terms require separate confirmation. [Spot lifecycle and disk retention](https://docs.cloud.google.com/compute/docs/instances/spot)

Share sanitized preflight results. The managed terminal received `Access is denied` from gcloud's credential store before it could describe the instance. The owner preflight confirmed the target VM and found no VM listener on TCP `8000` before startup. The gateway smoke test subsequently passed on Windows `127.0.0.1:18080` because another service occupied `8080`. [Implementation status](STATUS.md)

## Verify the gateway locally

```powershell
py -3.12 -B -m engine.cli doctor
py -3.12 -B -m unittest discover -s tests -v
py -3.12 -m venv .venv-gateway
./.venv-gateway/Scripts/python.exe -m pip --isolated install --only-binary=:all: --require-hashes -r inference/requirements.lock
./.venv-gateway/Scripts/python.exe -m pip check
./.venv-gateway/Scripts/python.exe -B -m unittest discover -s inference/tests -v
./tests/test-inference-tooling.ps1
./scripts/inference.ps1 Package -OutputPath ./outputs/gateway.zip
tar -tf ./outputs/gateway.zip
```

The archive contains `gateway.py`, `requirements.lock`, and `Dockerfile`. The first live smoke test uses the virtual environment. The Docker image can be built separately from the `inference` context using `docker build -t respeak-gateway:phase-one ./inference`. The image runs without root, and its Uvicorn entry point defaults to container loopback. A future bridged deployment must explicitly set container bind and port and publish the gateway port on VM `127.0.0.1` only. Mount an owner-managed digest file readable by the container user and set `RESPEAK_TOKEN_DIGEST_FILE` to its container path. See the [Docker publishing reference](https://docs.docker.com/engine/network/port-publishing/) and [Uvicorn socket settings](https://uvicorn.dev/settings/).

## Deploy and verify through IAP

1. From the owner terminal, run `./scripts/inference.ps1 Deploy` after preflight. Deployment needs Linux x86-64, Python 3.10–3.12 with the standard-library `venv` module, and about 5.6 MB of public PyPI egress. The observed VM has Python 3.10.12. The script creates a venv with `--without-pip` and runs a hash-verified pip wheel inside it. It uploads an allowlisted archive over IAP, checks SHA-256 and the file list, sets owner-only permissions on the deployment directories, verifies package hashes, runs `pip check`, and imports the gateway before atomically replacing `current`. A failed staging leaves the previous `current` intact. Server releases and pending uploads are separate from the persistent model cache. Interrupted uploads or staging can leave incomplete files outside `current`. Retry in an approved session. [Google Cloud CLI SCP reference](https://docs.cloud.google.com/sdk/gcloud/reference/compute/scp) · [Python virtual environments](https://docs.python.org/3.10/library/venv.html)
2. In the owner PowerShell that will run `Verify`, create a 32-byte random credential for the gateway. For the smoke test it stays in this local process environment. A future local backend loads its credential from private local configuration. `SetDigest` writes only the SHA-256 digest to a temporary file and uploads it over IAP with SCP. The VM validates the upload and atomically installs the owner-only `server/token.sha256` file. The script removes the Windows temporary file and the VM removes the upload after it processes it. You can retry `SetDigest` with the same local token and active release.

   ```powershell
   $random = [Security.Cryptography.RandomNumberGenerator]::Create()
   try {
       $bytes = New-Object byte[] 32
       $random.GetBytes($bytes)
       $env:RESPEAK_INFERENCE_TOKEN = [BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
       [Array]::Clear($bytes, 0, $bytes.Length)
   } finally {
       $random.Dispose()
   }
   ./scripts/inference.ps1 SetDigest
   ```

3. If diagnostics reports an existing listener on VM port `8000`, identify it from the `ss` output. Have the owner release the connectivity-test process in its original session before proceeding. The gateway startup output also reports any occupied listener. In a separate PowerShell terminal run `./scripts/inference.ps1 StartGateway`. This foreground SSH session runs the active release as the non-root SSH user and binds `127.0.0.1:8000`. Keep it open during verification. Restart this foreground process after changing the digest or activating another release.
4. Reuse the existing IAP tunnel if it forwards Windows `127.0.0.1:8080` to VM `127.0.0.1:8000`. Otherwise check `./scripts/inference.ps1 Tunnel -DryRun` and open `./scripts/inference.ps1 Tunnel` in another terminal after the local port is free. It uses `--ssh-flag` with `-N` and `-L`, which both OpenSSH and Plink support, and waits in the foreground. [Google Cloud CLI SSH reference](https://docs.cloud.google.com/sdk/gcloud/reference/compute/ssh) · [Plink options](https://the.earth.li/~sgtatham/putty/latest/htmldoc/Chapter7.html)
5. Run `./scripts/inference.ps1 Verify` in the Windows terminal holding the raw token. Expect authenticated `200` liveness, anonymous `401`, authenticated `503` readiness, and authenticated `200` with an empty registry. In the owner SSH session check `ss -Hltnp 'sport = :8000'` and confirm the only listener for that port is `127.0.0.1:8000`. Record the statuses, local address, release ID, and allocated VM time in the status and spend ledger. Clear the Windows session variable with `Remove-Item Env:RESPEAK_INFERENCE_TOKEN` when finished with the smoke credential.

If `Verify` times out, keep the gateway running. `netstat -ano -p TCP` in PowerShell shows Windows listener addresses and PIDs. If another service owns port `8080`, use an available loopback port for both `./scripts/inference.ps1 Tunnel -LocalPort 18080` and `./scripts/inference.ps1 Verify -LocalPort 18080`. The VM target remains `127.0.0.1:8000`. To check the gateway independently of forwarding, use `curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8000/health/live` from the VM. It should return `401` without credentials.

The gateway gate closes after these live checks. Review the [native Qwen proposal](QWEN_EXPERIMENT.md#native-qwen-approval-proposal) separately before any model installation, checkpoint download, private transfer, or GPU run.

## End a GPU session

Wait for active work to finish, close the foreground gateway and tunnel sessions, and record usage. Explicitly stop the approved VM from the owner terminal or console and confirm its state.

```powershell
./scripts/inference.ps1 Stop
./scripts/inference.ps1 Status
```

The expected state is `TERMINATED`. VM billing continues if you close only the tunnel. Review disk, snapshot, and network charges separately. [Instance stop and start](https://docs.cloud.google.com/compute/docs/instances/stop-start-instance)
