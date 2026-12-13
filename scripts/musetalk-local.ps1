function Get-MuseTalkFfmpegBin {
    param([string]$Repository)

    $ffmpeg = Join-Path $Repository 'private/tools/ffmpeg-9.1-essentials_build/bin'
    foreach ($name in 'ffmpeg.exe', 'ffprobe.exe') {
        if (-not (Test-Path -LiteralPath (Join-Path $ffmpeg $name) -PathType Leaf)) {
            throw 'The workstation is missing the approved FFmpeg and FFprobe binaries.'
        }
    }
    $ffmpeg
}

function New-MuseTalkPrivateDirectory {
    param([string]$Path)

    $null = New-Item -ItemType Directory -Path $Path
    $acl = Get-Acl -LiteralPath $Path
    $acl.SetAccessRuleProtection($true, $false)
    $principal = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $rule = [Security.AccessControl.FileSystemAccessRule]::new(
        $principal, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'
    )
    $acl.SetAccessRule($rule)
    Set-Acl -LiteralPath $Path -AclObject $acl
}
