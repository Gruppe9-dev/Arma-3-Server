#Requires -Version 7.4
<# .SYNOPSIS
Install Linux SteamCMD and optionally install the shared Arma 3 server.
#>
[CmdletBinding()]
param(
    [ValidateSet('public','profiling')][string]$Branch,
    [switch]$SkipSteamCMD,
    [switch]$SkipServer
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../scripts/Common.ps1')
if (-not $IsLinux) { throw 'Run this installer on the Ubuntu host.' }
$config = Get-FrameworkConfig
$steamCmd = Join-Path $config.SteamCMDPath 'steamcmd.sh'

if (-not $SkipSteamCMD -and -not (Test-Path -LiteralPath $steamCmd -PathType Leaf)) {
    $lock = Enter-FrameworkMaintenanceLock $config 'install-steamcmd'
    if (-not $lock) { throw 'Another framework operation is running.' }
    try {
        Assert-PathHasNoLinks $config.SteamCMDPath
        if (-not (Test-Path -LiteralPath $steamCmd -PathType Leaf)) {
            $temp = [IO.Directory]::CreateTempSubdirectory('arma-steamcmd-')
            try {
                $archive = Join-Path $temp.FullName 'steamcmd_linux.tar.gz'
                Invoke-WebRequest -Uri 'https://steamcdn-a.akamaihd.net/client/installer/steamcmd_linux.tar.gz' -TimeoutSec 120 -OutFile $archive
                & tar -xzf $archive -C $temp.FullName
                if ($LASTEXITCODE -ne 0) { throw 'Could not extract Linux SteamCMD.' }
                New-Item -ItemType Directory -Path $config.SteamCMDPath -Force | Out-Null
                # The wrapper is copied last so a partial extraction remains retryable.
                Get-ChildItem -LiteralPath $temp.FullName -Exclude 'steamcmd_linux.tar.gz','steamcmd.sh' |
                    Copy-Item -Destination $config.SteamCMDPath -Recurse -Force
                Copy-Item -LiteralPath (Join-Path $temp.FullName 'steamcmd.sh') -Destination $steamCmd
            } finally { $temp.Delete($true) }
        }
    } finally { Exit-FrameworkMaintenanceLock $lock $config }
}
if (-not (Test-Path -LiteralPath $steamCmd -PathType Leaf)) { throw 'Linux SteamCMD is missing from STEAMCMD_PATH.' }

if (-not $SkipServer) {
    $parameters = @{ Validate = $true }
    if ($Branch) { $parameters.Branch = $Branch }
    & (Join-Path $PSScriptRoot 'Update-Server.ps1') @parameters
    if (-not $?) { exit 1 }
}
