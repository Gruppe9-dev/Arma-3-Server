#Requires -Version 5.1
<# .SYNOPSIS
Replace the Workshop mod list of one stopped Reforger instance using a JSON array
exported by Reforger's Mod Manager.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Profile,
    [Parameter(Mandatory)][string]$ModFile
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\Common.ps1')
$config = Get-FrameworkConfig
$export = Read-ReforgerJson -Path $ModFile -ModList
if ($export.PSObject.Properties.Name -cnotcontains 'mods' -or @($export.PSObject.Properties).Count -ne 1) {
    throw 'Expected a JSON array from Reforger Mod Manager.'
}
Assert-ReforgerMods -Mods $export.mods
if (-not $PSCmdlet.ShouldProcess($Profile, 'Replace the Reforger Workshop mod list')) { return }
$lock = Enter-FrameworkMaintenanceLock $config "import-reforger-mods:$Profile"
if (-not $lock) { throw 'Another framework operation is running.' }
try {
    $instance = Get-Profile $Profile
    if ($instance.Game -ne 'reforger') { throw 'Choose a Reforger profile.' }
    if (@(Get-InstanceProcesses $instance).Count) { throw 'Stop this instance before replacing its mod list.' }
    $server = Read-ReforgerServerConfig $instance
    $server.game.mods = $export.mods
    Write-ReforgerServerConfig (Join-Path $instance.ProfileDir 'server.json') $server
    Write-Log "Imported $($export.mods.Count) Reforger Workshop entries. Downloads are handled by Reforger on next start." 'Success'
} finally { Exit-FrameworkMaintenanceLock -Lock $lock -Config $config }
