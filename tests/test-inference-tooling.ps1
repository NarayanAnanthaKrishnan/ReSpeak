$ErrorActionPreference = 'Stop'
$tool = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/inference.ps1'
$calls = [Collections.Generic.List[object]]::new()
$writtenArchives = [Collections.Generic.List[string]]::new()
$writtenDigests = [Collections.Generic.List[string]]::new()
$failScp = $false
$qwenFixture = $false
$museTalkFixture = $false
$failMuseTalkSetup = $false
$museTalkPreparedFixture = $false
$mediaCalls = [Collections.Generic.List[object]]::new()

function Assert-True($Condition, $Message) {
    if (-not $Condition) { throw $Message }
}

function gcloud {
    $calls.Add(@{ Arguments = $args.Clone(); TokenInEnvironment = [bool]$env:RESPEAK_INFERENCE_TOKEN })
    $global:LASTEXITCODE = 0
    if ($museTalkFixture) {
        if ($failMuseTalkSetup -and $args[1] -eq 'ssh' -and $args[-1] -match 'run-preview.sh setup(?:-warm)? ') {
            $global:LASTEXITCODE = 23
        } elseif ($args[1] -eq 'scp' -and $args[2] -match '/preview\.mp4$') {
            [IO.File]::WriteAllText($args[3], 'Synthetic result placeholder. The CPU media test checks real encode and decode.')
        } elseif ($args[1] -eq 'scp' -and $args[2] -match '/metrics\.json$') {
            $report = @{
                preview_sha256 = 'synthetic'; assets_verified = $true; post_run_vram_mib = 0; label = 'AI-edited'
                crop_smoothing = $museTalkPreparedFixture; inference_audio_normalized = $museTalkPreparedFixture; cheek_width = 60
            }
            [IO.File]::WriteAllText($args[3], ($report | ConvertTo-Json -Compress))
        }
        return
    }
    if ($qwenFixture -and $args[1] -eq 'ssh' -and $args[-1] -match 'QWEN_PREVIEWS_READY') {
        Write-Output 'QWEN_PREVIEWS_READY'
        Write-Output '{"fixture":"synthetic"}'
    }
    if ($args[1] -eq 'scp') {
        if ($qwenFixture) {
            if ($failScp -and $args[2].EndsWith('reference.wav')) {
                $global:LASTEXITCODE = 19
            } elseif ($args[2] -match '/preview/(short|long)\.wav$') {
                # Synthetic transfer stub. The preview decoder is covered independently.
                $name = [IO.Path]::GetFileName($args[2])
                [IO.File]::WriteAllBytes((Join-Path $args[3] $name), [byte[]]::new(48))
            }
        } elseif ($args[3].EndsWith('.sha256')) {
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
        if ($failScp -and -not $qwenFixture) { $global:LASTEXITCODE = 19 }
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
& $tool QwenCheck
Assert-True ($calls.Count -eq 1 -and $calls[0].Arguments[1] -eq 'ssh') 'QwenCheck must use the owner SSH connection'
Assert-True ($calls[0].Arguments[-1] -match ' qwen-check respeak-inference/server respeak-inference/model-cache respeak-inference/private 8000''$') 'QwenCheck did not invoke the read-only host operation'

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

$fixture = Join-Path ([IO.Path]::GetTempPath()) "respeak-qwen-synthetic-$([guid]::NewGuid().ToString('N'))"
$fixture = [IO.Path]::GetFullPath($fixture)
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
Assert-True ($fixture.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) 'Unexpected synthetic fixture path'
$qwenFixture = $true
try {
    $fixtureScripts = Join-Path $fixture 'scripts'
    $fixtureEnvironment = Join-Path $fixture 'environments/qwen-native'
    $fixturePrepared = Join-Path $fixture 'private/phase1-prepared'
    New-Item -ItemType Directory -Path $fixtureScripts, $fixtureEnvironment, $fixturePrepared | Out-Null
    $root = Split-Path -Parent $PSScriptRoot
    Copy-Item -LiteralPath $tool, (Join-Path $root 'scripts/inference-settings.json'),
        (Join-Path $root 'scripts/qwen-phase1-baseline.py'), (Join-Path $root 'scripts/musetalk-local.ps1') -Destination $fixtureScripts
    Copy-Item -LiteralPath (Join-Path $root 'environments/qwen-native/native.lock'), (Join-Path $root 'environments/qwen-native/run-baseline.sh') -Destination $fixtureEnvironment
    [IO.File]::WriteAllBytes((Join-Path $fixturePrepared 'reference.wav'), [byte[]]::new(48))
    Set-Content -LiteralPath (Join-Path $fixturePrepared 'reference.txt') -Value 'Synthetic transfer fixture.'
    $fixtureTool = Join-Path $fixtureScripts 'inference.ps1'

    $calls.Clear()
    $failScp = $false
    & $fixtureTool QwenBaseline | Out-Null
    Assert-True ((($calls | ForEach-Object { $_.Arguments[1] }) -join ',') -ceq 'ssh,scp,scp,ssh,scp,scp') 'Unexpected Qwen staging and run order'
    Assert-True ($calls[2].Arguments[2].EndsWith('reference.wav') -and $calls[2].Arguments[3].EndsWith('reference.txt')) 'Unexpected Qwen input files'
    Assert-True ($calls[2].Arguments[4] -match '^respeak-gpu-dev:respeak-inference/private/qwen-native/[a-f0-9]{32}/$') 'Qwen inputs must stage in a fresh private run directory'
    Assert-True ($calls[3].Arguments[-1] -match 'timeout --kill-after=15s 110m bash respeak-inference/private/qwen-native/([a-f0-9]{32})/run-baseline.sh \1$') 'Qwen did not use the staged run ID and timeout'
    Assert-True (-not (Test-Path -LiteralPath $calls[1].Arguments[4])) 'Temporary host script was retained'

    $calls.Clear()
    $failScp = $true
    try {
        & $fixtureTool QwenBaseline | Out-Null
        throw 'Qwen input transfer did not raise an error'
    } catch {
        Assert-True ($_.Exception.Message -like 'gcloud scp failed with exit code 19.*') 'Unexpected Qwen input transfer error'
    }
    Assert-True ($calls.Count -eq 3) 'Qwen ran after failed input transfer'
    Assert-True (-not (Test-Path -LiteralPath $calls[1].Arguments[4])) 'Temporary host script was retained after a failed transfer'

    $calls.Clear()
    $failScp = $false
    $resumed = & $fixtureTool QwenBaseline -Resume
    Assert-True ((($calls | ForEach-Object { $_.Arguments[1] }) -join ',') -ceq 'ssh,scp,scp') 'Resume repeated setup or inference for completed previews'
    Assert-True ($calls[1].Arguments[2].EndsWith('short.wav') -and $calls[2].Arguments[2].EndsWith('long.wav')) 'Resume did not copy each preview as a separate remote source'
    Assert-True ($resumed -ccontains '{"fixture":"synthetic"}') 'Resume omitted the available sanitized metrics'

    function py {
        # Media decoding and labeling are exercised with generated fixtures by the CPU test.
        $mediaCalls.Add($args.Clone())
        $global:LASTEXITCODE = 0
        if ($args -contains 'verify') { Write-Output '{"preview_sha256":"synthetic"}' }
    }
    $qwenFixture = $false
    $museTalkFixture = $true
    $fixtureMuseTalk = Join-Path $fixture 'environments/musetalk'
    $fixtureFfmpeg = Join-Path $fixture 'private/tools/ffmpeg-9.1-essentials_build/bin'
    New-Item -ItemType Directory -Path $fixtureMuseTalk, $fixtureFfmpeg | Out-Null
    foreach ($name in 'run-preview.sh', 'preview.py', 'tracked_inference.py', 'assets.lock', 'runtime.lock', 'build-sources.lock') {
        Copy-Item -LiteralPath (Join-Path $root "environments/musetalk/$name") -Destination $fixtureMuseTalk
    }
    New-Item -ItemType File -Path (Join-Path $fixtureFfmpeg 'ffmpeg.exe'), (Join-Path $fixtureFfmpeg 'ffprobe.exe') | Out-Null
    $short = Join-Path $fixturePrepared 'short.wav'
    Set-Content -LiteralPath $short -Value 'Synthetic WAV placeholder.'
    Set-Content -LiteralPath (Join-Path $fixturePrepared 'source-25fps.mp4') -Value 'Synthetic MP4 placeholder.'

    $calls.Clear()
    try {
        & $fixtureTool MuseTalkPreview -MuseTalkAudioPath $short
        throw 'MuseTalk ran without approval.'
    } catch {
        Assert-True ($_.Exception.Message -like '*requires explicit approval*') 'Unexpected approval failure'
    }
    Assert-True ($calls.Count -eq 0) 'MuseTalk contacted GCP without approval'

    $failMuseTalkSetup = $true
    try {
        & $fixtureTool MuseTalkPreview -ApproveMuseTalkPreview -MuseTalkQualityRetry -MuseTalkAudioPath $short | Out-Null
        throw 'MuseTalk setup failure did not raise an error.'
    } catch {
        Assert-True ($_.Exception.Message -like 'gcloud ssh failed with exit code 23.*') "Unexpected MuseTalk setup error: $($_.Exception.Message)"
    }
    Assert-True ((($calls | ForEach-Object { $_.Arguments[1] }) -join ',') -ceq 'ssh,scp,ssh,ssh') 'A failed setup reached private upload or skipped cleanup'
    Assert-True ($calls[2].Arguments[-1] -match 'run-preview.sh setup-warm ') 'Quality retry tried cold setup'

    $calls.Clear()
    $failMuseTalkSetup = $false
    & $fixtureTool MuseTalkPreview -ApproveMuseTalkPreview -MuseTalkAudioPath $short | Out-Null
    Assert-True ((($calls | ForEach-Object { $_.Arguments[1] }) -join ',') -ceq 'ssh,scp,ssh,scp,scp,ssh,scp,scp,ssh') 'Unexpected MuseTalk staging and retrieval order'
    Assert-True ($calls[3].Arguments[3] -match '^respeak-gpu-dev:respeak-inference/private/musetalk/[a-f0-9]{32}/source\.mp4$') 'Video uploaded outside the private spool'
    Assert-True ($calls[4].Arguments[2] -ceq $short) 'An unexpected WAV was uploaded'
    Assert-True (($calls | Where-Object { $_.Arguments -cnotcontains '--tunnel-through-iap' }).Count -eq 0) 'MuseTalk bypassed IAP'
    Assert-True ($calls[-1].Arguments[-1] -match 'flock -n 8 .*rm -rf -- [a-f0-9]{32}') 'MuseTalk did not attempt scoped remote cleanup'
    $result = @(Get-ChildItem -LiteralPath (Join-Path $fixture 'private/musetalk-previews') -Filter 'preview.mp4' -Recurse)
    Assert-True ($result.Count -eq 1) 'Expected one published local preview'

    $museTalkPreparedFixture = $true
    $preparedJob = Join-Path $fixture 'private/musetalk-jobs/00000000000000000000000000000001'
    $null = New-Item -ItemType Directory -Path $preparedJob
    $preparedAudio = Join-Path $preparedJob 'dialogue.wav'
    $preparedVideo = Join-Path $preparedJob 'source-25fps.mp4'
    Set-Content -LiteralPath $preparedAudio -Value 'Synthetic prepared dialogue.'
    Set-Content -LiteralPath $preparedVideo -Value 'Synthetic prepared video.'
    Set-Content -LiteralPath (Join-Path $preparedJob 'job.json') -Value '{"fixture":"synthetic"}'
    $calls.Clear()
    $mediaCalls.Clear()
    & $fixtureTool MuseTalkPreview -ApproveMuseTalkPreview -PreparedJob $preparedJob | Out-Null
    Assert-True ($mediaCalls[0] -ccontains 'check-job' -and $mediaCalls[0] -ccontains $preparedJob) 'Prepared job did not pass through the local manifest check'
    Assert-True ($calls[2].Arguments[-1] -match 'run-preview.sh setup-warm ') 'Prepared job tried cold setup'
    Assert-True ($calls[3].Arguments[2] -ceq $preparedVideo -and $calls[4].Arguments[2] -ceq $preparedAudio) 'Prepared job uploaded a different pair'
    Assert-True ($calls[5].Arguments[-1] -match 'run-preview.sh run-quality ') 'Prepared job skipped the comparison settings'
    Assert-True ($mediaCalls[-1] -ccontains '--source-audio' -and $mediaCalls[-1] -ccontains $preparedAudio) 'Returned audio was not checked against the submitted WAV'
} finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse }
}

'PowerShell tunnel, deploy, archive, digest, Qwen and MuseTalk staging checks passed.'
