[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$VideoPath,
    [Parameter(Mandatory = $true)]
    [string]$AudioPath,
    [switch]$ConfirmConsent
)

$ErrorActionPreference = 'Stop'
if (-not $ConfirmConsent) {
    throw 'Use -ConfirmConsent only for footage and audio whose subject explicitly agreed to this private preview.'
}

. (Join-Path $PSScriptRoot 'musetalk-local.ps1')
$repository = Split-Path -Parent $PSScriptRoot
$mediaTool = Join-Path $repository 'environments/musetalk/preview.py'
$ffmpeg = Get-MuseTalkFfmpegBin -Repository $repository
$video = Get-Item -LiteralPath $VideoPath
$audio = Get-Item -LiteralPath $AudioPath
if ($video.PSProvider.Name -ne 'FileSystem' -or $audio.PSProvider.Name -ne 'FileSystem') {
    throw 'Use local filesystem paths for the video and dialogue.'
}

$private = Join-Path $repository 'private'
$jobs = Join-Path $private 'musetalk-jobs'
foreach ($directory in $private, $jobs) {
    if (-not (Test-Path -LiteralPath $directory)) {
        New-MuseTalkPrivateDirectory -Path $directory
    }
    $item = Get-Item -LiteralPath $directory
    if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'MuseTalk job storage must be a local directory within the repository.'
    }
}

$jobId = [guid]::NewGuid().ToString('N')
$staging = Join-Path $jobs "$jobId.partial"
$destination = Join-Path $jobs $jobId
$oldPath = $env:PATH
try {
    $env:PATH = "$ffmpeg;$oldPath"
    New-MuseTalkPrivateDirectory -Path $staging
    $report = & py -3.12 -B $mediaTool prepare-job $video.FullName $audio.FullName $staging --confirm-consent
    if ($LASTEXITCODE -ne 0) { throw 'Local MuseTalk preparation failed.' }
    $summary = $report | ConvertFrom-Json
    Move-Item -LiteralPath $staging -Destination $destination
    Write-Host ("Prepared {0}x{1} video at 25 fps and {2:N3}s of dialogue." -f $summary.width, $summary.height, $summary.audio_seconds)
    Write-Output $destination
} finally {
    $env:PATH = $oldPath
    if (Test-Path -LiteralPath $staging -PathType Container) {
        foreach ($name in 'source-25fps.mp4', 'dialogue.wav', 'job.json') {
            $path = Join-Path $staging $name
            if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
        }
        if (-not (Get-ChildItem -LiteralPath $staging -Force)) { Remove-Item -LiteralPath $staging }
    }
}
