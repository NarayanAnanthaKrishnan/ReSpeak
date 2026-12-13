[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('Status', 'Ssh', 'Diagnostics', 'Start', 'Stop', 'Package', 'Deploy', 'SetDigest', 'StartGateway', 'Tunnel', 'Verify', 'QwenBaseline', 'QwenCheck', 'MuseTalkPreview')]
    [string]$Action,
    [string]$OutputPath,
    [ValidateRange(1, 65535)]
    [int]$LocalPort,
    [switch]$DryRun,
    [switch]$Resume,
    [string]$MuseTalkAudioPath,
    [Alias('PreparedJob')]
    [string]$MuseTalkPreparedJob,
    [switch]$ApproveMuseTalkPreview,
    [switch]$MuseTalkQualityRetry
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'musetalk-local.ps1')
$settings = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'inference-settings.json') -Raw | ConvertFrom-Json
if ($PSBoundParameters.ContainsKey('LocalPort')) {
    if ($Action -notin 'Tunnel', 'Verify') { throw 'LocalPort applies to Tunnel and Verify.' }
} else {
    $LocalPort = $settings.localPort
}
$scope = @("--project=$($settings.project)", "--zone=$($settings.zone)")
$iap = @('--tunnel-through-iap', '--strict-host-key-checking=yes')
$ssh = @('compute', 'ssh', $settings.instance) + $scope + $iap
$repository = Split-Path -Parent $PSScriptRoot
$releaseFiles = 'gateway.py', 'requirements.lock', 'Dockerfile'

function Invoke-Cloud {
    param([string[]]$Arguments)

    $localToken = $env:RESPEAK_INFERENCE_TOKEN
    try {
        $env:RESPEAK_INFERENCE_TOKEN = $null
        & gcloud @Arguments
        $exitCode = $LASTEXITCODE
    } finally {
        $env:RESPEAK_INFERENCE_TOKEN = $localToken
    }
    if ($exitCode -ne 0) {
        throw "gcloud $($Arguments[1]) failed with exit code $exitCode. Check the VM state and owner IAP session."
    }
}

function Invoke-HostTool {
    param([string]$Operation, [string[]]$Extra = @(), [string[]]$SshFlags = @())

    # Compress the checked-in source so SSH can run it without writing a diagnostic file to the VM.
    $source = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot 'inference-host.py'))
    $buffer = [IO.MemoryStream]::new()
    $gzip = [IO.Compression.GZipStream]::new($buffer, [IO.Compression.CompressionMode]::Compress, $true)
    try {
        $gzip.Write($source, 0, $source.Length)
        $gzip.Dispose()
        $encoded = [Convert]::ToBase64String($buffer.ToArray())
    } finally {
        $gzip.Dispose()
        $buffer.Dispose()
    }
    $remoteArguments = @($Operation, $settings.serverPath, $settings.cachePath, $settings.privatePath, $settings.gatewayPort) + $Extra
    foreach ($argument in $remoteArguments) {
        if ($argument -notmatch '\A[a-zA-Z0-9_-]+(?:/[a-zA-Z0-9_-]+)*\z') {
            throw 'Invalid shell argument in the inference settings or release ID.'
        }
    }
    $command = "bash -c 'set -o pipefail; python3 -B -u <(printf %s $encoded | base64 -d | gzip -d) $($remoteArguments -join ' ')'"
    Invoke-Cloud -Arguments ($ssh + $SshFlags + "--command=$command")
}

function Send-HostUpload {
    param([string]$Path, [string]$Name)

    Invoke-HostTool -Operation prepare
    $target = "$($settings.instance):$($settings.serverPath)/incoming/$Name"
    Invoke-Cloud -Arguments (@('compute', 'scp', $Path, $target) + $scope + $iap)
}

function New-ReleaseArchive {
    param([string]$Path)

    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if ([IO.Path]::GetExtension($fullPath) -ine '.zip') {
        throw 'The release archive output path must end in .zip.'
    }
    $files = foreach ($name in $releaseFiles) {
        $source = Get-Item -LiteralPath (Join-Path $repository "inference/$name")
        if ($source.PSIsContainer -or ($source.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a regular release file for $name."
        }
        $source.FullName
    }
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($fullPath)) | Out-Null
    Compress-Archive -LiteralPath $files -DestinationPath $fullPath
    Get-Item -LiteralPath $fullPath
}

function Get-VMStatus {
    $fields = 'name,status,zone,machineType,scheduling.provisioningModel,scheduling.instanceTerminationAction,scheduling.automaticRestart,guestAccelerators,disks[].deviceName,disks[].type,disks[].boot,disks[].autoDelete,disks[].diskSizeGb'
    Invoke-Cloud -Arguments (@('compute', 'instances', 'describe', $settings.instance) + $scope + "--format=json($fields)")
}

function Receive-QwenPreviews($Remote, $Destination) {
    foreach ($fileName in 'short.wav', 'long.wav') {
        Invoke-Cloud -Arguments (@('compute', 'scp', "$Remote/preview/$fileName", $Destination) + $scope + $iap)
        $wav = Get-Item -LiteralPath (Join-Path $Destination $fileName)
        if ($wav.PSIsContainer -or $wav.Length -le 44) { throw 'An expected preview WAV is missing or incomplete.' }
    }
    Write-Output "Private previews saved to $Destination"
}

function Invoke-QwenBaseline {
    $prepared = Join-Path $repository 'private/phase1-prepared'
    if ($Resume) {
        $previous = Get-ChildItem -LiteralPath $prepared -Directory | Where-Object Name -Match '\A[a-f0-9]{32}\z' |
            Sort-Object CreationTimeUtc -Descending | Select-Object -First 1
        if ($previous) {
            $previousRun = "respeak-inference/private/qwen-native/$($previous.Name)"
            $verify = "if test -s $previousRun/preview/short.wav && test -s $previousRun/preview/long.wav; then echo QWEN_PREVIEWS_READY; cat $previousRun/metrics.json; else echo QWEN_PREVIEWS_PENDING; fi"
            $result = @(Invoke-Cloud -Arguments ($ssh + "--command=$verify"))
            if ($result -ccontains 'QWEN_PREVIEWS_READY') {
                Write-Output "Recovering native Qwen run $($previous.Name)"
                $result | Where-Object { $_ -cne 'QWEN_PREVIEWS_READY' }
                Receive-QwenPreviews -Remote "$($settings.instance):$previousRun" -Destination $previous.FullName
                return
            }
            if ($result -cnotcontains 'QWEN_PREVIEWS_PENDING') { throw 'Could not determine the previous Qwen run state.' }
            Write-Output 'The previous run had no complete preview pair. Starting a new run using the existing VM cache.'
        }
    }

    $reference = Join-Path $prepared 'reference.wav'
    $transcript = Join-Path $prepared 'reference.txt'
    foreach ($inputPath in $reference, $transcript) {
        $file = Get-Item -LiteralPath $inputPath
        if ($file.PSIsContainer -or $file.Length -eq 0 -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'The approved speech reference and transcript must be regular nonempty files.'
        }
    }

    $runId = [guid]::NewGuid().ToString('N')
    $remoteRun = "respeak-inference/private/qwen-native/$runId"
    $remote = "$($settings.instance):$remoteRun"
    $preview = Join-Path $prepared $runId
    $shellPath = Join-Path $preview 'run-baseline.sh'
    $environment = Join-Path $repository 'environments/qwen-native'
    $lock = Join-Path $environment 'native.lock'
    $runner = Join-Path $PSScriptRoot 'qwen-phase1-baseline.py'
    $scp = @('compute', 'scp')

    Write-Output "Native Qwen run ID $runId"
    New-Item -ItemType Directory -Path $preview | Out-Null
    try {
        $source = [IO.File]::ReadAllText((Join-Path $environment 'run-baseline.sh')).Replace("`r`n", "`n")
        [IO.File]::WriteAllText($shellPath, $source, [Text.UTF8Encoding]::new($false))
        Invoke-Cloud -Arguments ($ssh + "--command=umask 077 && mkdir -p -m 700 respeak-inference/qwen-native $remoteRun && chmod 700 respeak-inference/qwen-native $remoteRun")
        Invoke-Cloud -Arguments ($scp + @($lock, $runner, $shellPath, "${remote}/") + $scope + $iap)
        Invoke-Cloud -Arguments ($scp + @($reference, $transcript, "${remote}/") + $scope + $iap)
        Invoke-Cloud -Arguments ($ssh + "--command=timeout --kill-after=15s 110m bash $remoteRun/run-baseline.sh $runId")
        Receive-QwenPreviews -Remote $remote -Destination $preview
    } finally {
        if (Test-Path -LiteralPath $shellPath) { Remove-Item -LiteralPath $shellPath }
    }
}

function Invoke-MuseTalkPreview {
    if (-not $ApproveMuseTalkPreview) {
        throw 'MuseTalkPreview requires explicit approval for setup, the private transfer, and the GPU run.'
    }
    if ([bool]$MuseTalkPreparedJob -eq [bool]$MuseTalkAudioPath) {
        throw 'Supply exactly one of PreparedJob or the legacy MuseTalkAudioPath.'
    }
    $qualityRun = $MuseTalkQualityRetry -or [bool]$MuseTalkPreparedJob
    if ($MuseTalkPreparedJob) {
        $prepared = Get-Item -LiteralPath $MuseTalkPreparedJob
        $jobs = Join-Path $repository 'private\musetalk-jobs'
        if ($prepared -isnot [IO.DirectoryInfo] -or $prepared.Parent.FullName -ne $jobs -or
            $prepared.Name -cnotmatch '\A[0-9a-f]{32}\z') {
            throw 'Select the job folder returned by prepare-musetalk.ps1 under private/musetalk-jobs.'
        }
        $audio = Get-Item -LiteralPath (Join-Path $prepared.FullName 'dialogue.wav')
        $manifest = Get-Item -LiteralPath (Join-Path $prepared.FullName 'job.json')
    } else {
        $prepared = Get-Item -LiteralPath (Join-Path $repository 'private/phase1-prepared')
        $audio = Get-Item -LiteralPath $MuseTalkAudioPath
        $prefix = $prepared.FullName + [IO.Path]::DirectorySeparatorChar
        if ($audio.Name -cne 'short.wav' -or -not $audio.FullName.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'Select the approved short.wav inside private/phase1-prepared.'
        }
    }
    $video = Get-Item -LiteralPath (Join-Path $prepared.FullName 'source-25fps.mp4')
    $jobFiles = @($video, $audio)
    if ($MuseTalkPreparedJob) { $jobFiles += $manifest }
    foreach ($entry in $jobFiles) {
        if ($entry.PSIsContainer -or $entry.Length -eq 0 -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'The approved inputs must be regular nonempty files.'
        }
        for ($parent = $entry.Directory; $parent; $parent = $parent.Parent) {
            if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw 'The approved input directories must not be reparse points.'
            }
            if ($parent.FullName -eq $repository) { break }
        }
    }

    $environment = Join-Path $repository 'environments/musetalk'
    $mediaTool = Join-Path $environment 'preview.py'
    $ffmpeg = Get-MuseTalkFfmpegBin -Repository $repository
    $runId = [guid]::NewGuid().ToString('N')
    $output = Join-Path $repository "private/musetalk-previews/$runId"
    $remoteRun = "$($settings.privatePath)/musetalk/$runId"
    $remote = "$($settings.instance):$remoteRun"
    $scp = @('compute', 'scp')
    $oldPath = $env:PATH
    $staged = $false
    $complete = $false
    $readHandles = [Collections.Generic.List[IO.FileStream]]::new()
    try {
        $env:PATH = "$ffmpeg;$oldPath"
        foreach ($entry in $jobFiles) { $readHandles.Add([IO.File]::OpenRead($entry.FullName)) }
        if ($MuseTalkPreparedJob) {
            & py -3.12 -B $mediaTool 'check-job' $prepared.FullName
        } else {
            & py -3.12 -B $mediaTool 'check-inputs' $video.FullName $audio.FullName
        }
        if ($LASTEXITCODE -ne 0) { throw 'Local MuseTalk input verification failed.' }
        New-MuseTalkPrivateDirectory -Path $output

        $shell = Join-Path $output 'run-preview.sh'
        $source = [IO.File]::ReadAllText((Join-Path $environment 'run-preview.sh')).Replace("`r`n", "`n")
        [IO.File]::WriteAllText($shell, $source, [Text.UTF8Encoding]::new($false))
        $remoteParent = "$($settings.privatePath)/musetalk"
        $stage = "umask 077; test `$(id -u) -ne 0 && mkdir -p -m 700 $remoteParent && chmod 700 $remoteParent && mkdir -m 700 $remoteRun"
        Invoke-Cloud -Arguments ($ssh + "--command=$stage")
        $staged = $true
        Write-Output "MuseTalk preview run ID $runId"
        $publicFiles = $shell, $mediaTool, (Join-Path $environment 'tracked_inference.py'), (Join-Path $environment 'assets.lock'),
            (Join-Path $environment 'runtime.lock'), (Join-Path $environment 'build-sources.lock')
        Invoke-Cloud -Arguments ($scp + $publicFiles + "${remote}/" + $scope + $iap)
        $setup = '90m', 'setup'
        $operation = 'run'
        if ($qualityRun) {
            $setup = '3m', 'setup-warm'
            $operation = 'run-quality'
        }
        Invoke-Cloud -Arguments ($ssh + "--command=timeout --kill-after=15s $($setup[0]) bash $remoteRun/run-preview.sh $($setup[1]) $runId")
        Invoke-Cloud -Arguments ($scp + @($video.FullName, "${remote}/source.mp4") + $scope + $iap)
        Invoke-Cloud -Arguments ($scp + @($audio.FullName, "${remote}/short.wav") + $scope + $iap)
        Invoke-Cloud -Arguments ($ssh + "--command=timeout --kill-after=15s 12m bash $remoteRun/run-preview.sh $operation $runId")

        $preview = Join-Path $output 'preview.partial.mp4'
        $metrics = Join-Path $output 'metrics.json'
        Invoke-Cloud -Arguments ($scp + @("${remote}/preview.mp4", $preview) + $scope + $iap)
        Invoke-Cloud -Arguments ($scp + @("${remote}/metrics.json", $metrics) + $scope + $iap)
        $verified = & py -3.12 -B $mediaTool 'verify' $preview '--source-audio' $audio.FullName
        if ($LASTEXITCODE -ne 0) { throw 'The returned MuseTalk preview failed media validation on Windows.' }
        $local = $verified | ConvertFrom-Json
        $reported = Get-Content -Raw -LiteralPath $metrics | ConvertFrom-Json
        if ($local.preview_sha256 -cne $reported.preview_sha256 -or
            $reported.assets_verified -ne $true -or $reported.post_run_vram_mib -ne 0 -or
            $reported.label -cne 'AI-edited') {
            throw 'Returned preview or metrics failed verification.'
        }
        if ($qualityRun -and ($reported.crop_smoothing -ne $true -or
            $reported.inference_audio_normalized -ne $true -or $reported.cheek_width -ne 60)) {
            throw 'The returned proof of the MuseTalk quality settings failed verification.'
        }
        Move-Item -LiteralPath $preview -Destination (Join-Path $output 'preview.mp4')
        $complete = $true
        Write-Output "Private feasibility preview and metrics saved to $output"
    } finally {
        foreach ($handle in $readHandles) { $handle.Dispose() }
        $env:PATH = $oldPath
        if ($staged) {
            try {
                $cleanup = "umask 077; if test -d $remoteRun; then cd $remoteRun && exec 8>.active && flock -n 8 && cd .. && rm -rf -- $runId; fi"
                Invoke-Cloud -Arguments ($ssh + "--command=$cleanup")
            } catch { Write-Warning "Remote cleanup could not be verified for MuseTalk run $runId." }
        }
        foreach ($name in 'run-preview.sh', 'preview.partial.mp4', 'metrics.json') {
            if ($complete -and $name -eq 'metrics.json') { continue }
            $path = Join-Path $output $name
            if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
        }
    }
}

function Get-LocalToken {
    $token = $env:RESPEAK_INFERENCE_TOKEN
    if ($token -notmatch '\A[0-9a-fA-F]{64}\z') {
        throw 'Set RESPEAK_INFERENCE_TOKEN to the generated 32-byte hex token in the owner PowerShell session.'
    }
    $token
}

function Test-Gateway {
    $token = Get-LocalToken
    Add-Type -AssemblyName System.Net.Http
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.UseProxy = $false
    $handler.AllowAutoRedirect = $false
    $client = [Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromSeconds(10)
    $checks = @(
        @{ Path = '/health/live'; Auth = $true; Status = 200 }
        @{ Path = '/health/live'; Auth = $false; Status = 401 }
        @{ Path = '/health/ready'; Auth = $true; Status = 503 }
        @{ Path = '/v1/models'; Auth = $true; Status = 200 }
    )
    try {
        foreach ($check in $checks) {
            $uri = "http://127.0.0.1:$LocalPort$($check.Path)"
            $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get, $uri)
            try {
                if ($check.Auth) {
                    $request.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $token)
                }
                try {
                    $response = $client.SendAsync($request).GetAwaiter().GetResult()
                } catch {
                    if ($_.Exception.GetBaseException() -is [OperationCanceledException]) {
                        throw "GET $uri timed out after $($client.Timeout.TotalSeconds) seconds. Check that StartGateway is running and Tunnel forwards this port."
                    }
                    throw
                }
                try {
                    $status = [int]$response.StatusCode
                    if ($status -ne $check.Status) {
                        throw "GET $($check.Path) returned $status, expected $($check.Status)."
                    }
                    if ($check.Path -eq '/v1/models') {
                        $models = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
                        if ($models.object -ne 'list' -or $models.data -isnot [array] -or $models.data.Count -ne 0) {
                            throw 'Expected an empty model registry.'
                        }
                    }
                    Write-Output "GET $($check.Path) returned $status (authenticated=$($check.Auth))."
                } finally {
                    $response.Dispose()
                }
            } finally {
                $request.Dispose()
            }
        }
    } finally {
        $client.Dispose()
    }
}

if ($DryRun -and $Action -notin 'Ssh', 'Tunnel') {
    throw 'DryRun applies to Ssh and Tunnel.'
}
if ($Resume -and $Action -ne 'QwenBaseline') { throw 'Resume applies only to QwenBaseline.' }
if (($MuseTalkAudioPath -or $MuseTalkPreparedJob -or $ApproveMuseTalkPreview -or $MuseTalkQualityRetry) -and $Action -ne 'MuseTalkPreview') {
    throw 'MuseTalk preview options apply only to MuseTalkPreview.'
}

switch ($Action) {
    'Status' { Get-VMStatus }
    'Ssh' {
        $call = @('compute', 'ssh', $settings.instance) + $scope + @('--tunnel-through-iap', '--strict-host-key-checking=ask')
        if ($DryRun) { $call += '--dry-run' }
        Invoke-Cloud -Arguments $call
    }
    'Diagnostics' {
        Get-VMStatus
        Invoke-HostTool -Operation diagnose
    }
    'Start' { Invoke-Cloud -Arguments (@('compute', 'instances', 'start', $settings.instance) + $scope) }
    'Stop' { Invoke-Cloud -Arguments (@('compute', 'instances', 'stop', $settings.instance) + $scope) }
    'Package' {
        if (-not $OutputPath) { $OutputPath = Join-Path $repository 'outputs/gateway.zip' }
        New-ReleaseArchive -Path $OutputPath
    }
    'Deploy' {
        $release = [guid]::NewGuid().ToString('N')
        $path = Join-Path ([IO.Path]::GetTempPath()) "respeak-$release.zip"
        try {
            $archive = New-ReleaseArchive -Path $path
            $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $archive.FullName).Hash.ToLowerInvariant()
            Send-HostUpload -Path $archive.FullName -Name "$release.zip"
            Invoke-HostTool -Operation deploy -Extra @($release, $hash)
        } finally {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path }
        }
    }
    'SetDigest' {
        $token = Get-LocalToken
        $sha256 = [Security.Cryptography.SHA256]::Create()
        $uploadId = [guid]::NewGuid().ToString('N')
        $path = $null
        try {
            $digest = [BitConverter]::ToString($sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($token))).Replace('-', '').ToLowerInvariant()
            $path = [IO.Path]::GetTempFileName()
            [IO.File]::WriteAllText($path, $digest, [Text.Encoding]::ASCII)
            Send-HostUpload -Path $path -Name "$uploadId.sha256"
            Invoke-HostTool -Operation set-digest -Extra @($uploadId)
        } finally {
            if ($path) { Remove-Item -LiteralPath $path }
            $sha256.Dispose()
        }
    }
    'StartGateway' { Invoke-HostTool -Operation start -SshFlags @('--ssh-flag=-t') }
    'Tunnel' {
        $forward = "127.0.0.1:${LocalPort}:127.0.0.1:$($settings.gatewayPort)"
        $call = $ssh + @('--ssh-flag=-N', "--ssh-flag=-L $forward")
        if ($DryRun) { $call += '--dry-run' }
        Invoke-Cloud -Arguments $call
    }
    'Verify' { Test-Gateway }
    'QwenBaseline' { Invoke-QwenBaseline }
    'QwenCheck' { Invoke-HostTool -Operation qwen-check }
    'MuseTalkPreview' { Invoke-MuseTalkPreview }
}
