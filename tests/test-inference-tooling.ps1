$ErrorActionPreference = 'Stop'
$tool = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/inference.ps1'
$calls = [Collections.Generic.List[object]]::new()
$writtenArchives = [Collections.Generic.List[string]]::new()
$writtenDigests = [Collections.Generic.List[string]]::new()
$failScp = $false

function Assert-True($Condition, $Message) {
    if (-not $Condition) { throw $Message }
}

function gcloud {
    $calls.Add(@{ Arguments = $args.Clone(); TokenInEnvironment = [bool]$env:RESPEAK_INFERENCE_TOKEN })
    $global:LASTEXITCODE = 0
    if ($args[1] -eq 'scp') {
        if ($args[3].EndsWith('.sha256')) {
            $writtenDigests.Add($args[2])
            $payload = [IO.File]::ReadAllText($args[2])
            Assert-True ($payload -ceq 'ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb') 'Expected the SHA-256 digest in the temporary upload'
        } else {
            $writtenArchives.Add($args[2])
            $zip = [IO.Compression.ZipFile]::OpenRead($args[2])
            try {
                $names = ($zip.Entries.FullName | Sort-Object) -join ','
                Assert-True ($names -ceq 'Dockerfile,gateway.py,requirements.lock') "Unexpected archive files: $names"
            } finally {
                $zip.Dispose()
            }
        }
        if ($failScp) { $global:LASTEXITCODE = 19 }
    }
}

Add-Type -AssemblyName System.IO.Compression.FileSystem

& $tool Tunnel -DryRun
$arguments = $calls[0].Arguments
foreach ($expected in 'ssh', 'respeak-gpu-dev', '--zone=us-east4-c', '--tunnel-through-iap',
    '--strict-host-key-checking=yes', '--dry-run', '--ssh-flag=-N',
    '--ssh-flag=-L 127.0.0.1:8080:127.0.0.1:8000') {
    Assert-True ($arguments -ccontains $expected) "Missing distinct tunnel argument $expected"
}

& $tool Tunnel -LocalPort 18080 -DryRun
Assert-True ($calls[1].Arguments -ccontains '--ssh-flag=-L 127.0.0.1:18080:127.0.0.1:8000') 'Local port override changed or omitted the forwarding addresses'

$calls.Clear()
& $tool Deploy
$operations = ($calls | ForEach-Object { $_.Arguments[1] }) -join ','
Assert-True ($operations -ceq 'ssh,scp,ssh') "Unexpected deployment order: $operations"
Assert-True ($calls[1].Arguments[3] -match '^respeak-gpu-dev:respeak-inference/server/incoming/[0-9a-f]{32}\.zip$') 'Unexpected upload path'
Assert-True ($calls[2].Arguments[-1] -match ' deploy respeak-inference/server respeak-inference/model-cache respeak-inference/private 8000 [a-f0-9]{32} [a-f0-9]{64}''$') 'Missing release ID or checksum'
Assert-True (-not (Test-Path -LiteralPath $writtenArchives[0])) 'Temporary release archive was retained'

$calls.Clear()
$failScp = $true
try {
    & $tool Deploy
    throw 'Deployment did not raise an error'
} catch {
    Assert-True ($_.Exception.Message -like 'gcloud scp failed with exit code 19.*') 'Unexpected deployment error'
}
Assert-True ($calls.Count -eq 2) 'Deployment continued after a failed upload'
Assert-True (-not (Test-Path -LiteralPath $writtenArchives[1])) 'Temporary archive was retained after a failed upload'

$calls.Clear()
$failScp = $false
$previousToken = $env:RESPEAK_INFERENCE_TOKEN
try {
    $env:RESPEAK_INFERENCE_TOKEN = 'a' * 64 # Synthetic credential.
    & $tool SetDigest
    $operations = ($calls | ForEach-Object { $_.Arguments[1] }) -join ','
    Assert-True ($operations -ceq 'ssh,scp,ssh') 'Expected SSH to prepare, SCP to upload, then SSH to install the digest'
    Assert-True (-not ($calls.TokenInEnvironment -contains $true)) 'Raw token appeared in the gcloud environment'
    Assert-True ($env:RESPEAK_INFERENCE_TOKEN -ceq ('a' * 64)) 'Expected the local token to be restored'
    foreach ($call in $calls) {
        $command = $call.Arguments -join ' '
        Assert-True ($command -notlike "*$env:RESPEAK_INFERENCE_TOKEN*") 'Raw token appeared in gcloud arguments'
        Assert-True ($command -notlike '*ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb*') 'Digest appeared in gcloud arguments'
    }
    Assert-True ($calls[1].Arguments[3] -match '^respeak-gpu-dev:respeak-inference/server/incoming/([0-9a-f]{32})\.sha256$') 'Unexpected digest upload path'
    $uploadId = $Matches[1]
    Assert-True ($calls[2].Arguments[-1].EndsWith(" 8000 $uploadId'")) 'Digest install did not use the uploaded file ID'
    Assert-True (-not (Test-Path -LiteralPath $writtenDigests[0])) 'Temporary digest was retained'

    $calls.Clear()
    $failScp = $true
    try {
        & $tool SetDigest
        throw 'Digest transfer did not raise an error'
    } catch {
        Assert-True ($_.Exception.Message -like 'gcloud scp failed with exit code 19.*') 'Unexpected digest transfer error'
    }
    Assert-True ($calls.Count -eq 2) 'Digest installation continued after a failed upload'
    Assert-True (-not (Test-Path -LiteralPath $writtenDigests[1])) 'Temporary digest was retained after a failed upload'
} finally {
    $env:RESPEAK_INFERENCE_TOKEN = $previousToken
}

'PowerShell tunnel, deploy, archive, and digest checks passed.'
