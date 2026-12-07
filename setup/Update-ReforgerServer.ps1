#Requires -Version 5.1
<# .SYNOPSIS
Install or update the stable Reforger Dedicated Server via anonymous SteamCMD.
#>
[CmdletBinding(SupportsShouldProcess)]
param([switch]$Validate)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\Common.ps1')
$config = Get-FrameworkConfig
$install = Get-ReforgerInstallPath $config
$steamCmd = Join-Path $config.SteamCMDPath 'steamcmd.exe'
if (-not (Test-Path -LiteralPath $steamCmd -PathType Leaf)) { throw 'SteamCMD is missing. Set STEAMCMD_PATH to its installation directory.' }
if (-not $PSCmdlet.ShouldProcess($install, 'Install or update Reforger Dedicated Server (1874900)')) { return }
$lock = Enter-FrameworkMaintenanceLock $config 'update-reforger'
if (-not $lock) { throw 'Another framework operation is running.' }
try {
    if (@(Get-Process -Name 'ArmaReforgerServer' -ErrorAction SilentlyContinue).Count) {
        throw 'Stop all Reforger instances before updating the Reforger installation.'
    }
    New-Item -ItemType Directory -Path $install -Force | Out-Null
    $marker = Join-Path $install '.framework-update-incomplete'
    Assert-ReforgerPath $marker
    New-Item -ItemType File -Path $marker -Force | Out-Null
    $update = if ($Validate) { 'app_update 1874900 validate' } else { 'app_update 1874900' }
    $options = @('@ShutdownOnFailedCommand 1', '@NoPromptForPassword 1', "force_install_dir `"$install`"")
    $binary = Join-Path $install 'ArmaReforgerServer.exe'
    $installed = $false
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        $code = Invoke-SteamCMD -SteamCMDExe $steamCmd -Anonymous -PreLoginCommands $options -Commands @($update)
        $installed = $code -eq 0 -and (Test-Path -LiteralPath $binary -PathType Leaf)
        if ($installed) { break }
        if ($attempt -eq 1) {
            # A freshly bootstrapped SteamCMD can fail to load the first app configuration.
            Write-Log 'SteamCMD did not complete the Reforger update. Retrying once.' 'Warning'
            Start-Sleep -Seconds 2
        }
    }
    if (-not $installed) {
        throw 'Reforger Dedicated Server installation failed. Retry Update-ReforgerServer.ps1 with -Validate.'
    }
    Remove-Item -LiteralPath $marker
    Write-Log 'Reforger Dedicated Server is ready.' 'Success'
} finally { Exit-FrameworkMaintenanceLock -Lock $lock -Config $config }
