[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('Status', 'Ssh', 'Diagnostics', 'Start', 'Stop', 'Package', 'Deploy', 'SetDigest', 'StartGateway', 'Tunnel', 'Verify')]
    [string]$Action,
    [string]$OutputPath,
    [ValidateRange(1, 65535)]
    [int]$LocalPort,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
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
}
