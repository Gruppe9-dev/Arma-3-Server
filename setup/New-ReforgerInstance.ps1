#Requires -Version 7.4
<# .SYNOPSIS
Create a Reforger profile using the stable server installation and private runtime data.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Profile,
    [ValidateRange(1024,65535)][int]$Port = 2001,
    [ValidateRange(1024,65535)][int]$QueryPort = 17777
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'scripts/Common.ps1')
if ($Profile -cnotmatch '^[a-z0-9][a-z0-9_-]{0,63}$') { throw 'Invalid profile ID.' }
$config = Get-FrameworkConfig
$control = Join-Path $root "profiles/$Profile"
$definition = [PSCustomObject]@{ Game = 'reforger'; Port = $Port; QueryPort = $QueryPort; FPSLimit = 60 }
$instance = $definition.PSObject.Copy()
Set-ObjectValue $instance 'ProfileId' $Profile
Initialize-ReforgerProfile $instance $config
if (-not $PSCmdlet.ShouldProcess($Profile, 'Create a Reforger profile')) { return }
$lock = Enter-FrameworkMaintenanceLock $config "provision-reforger:$Profile"
if (-not $lock) { throw 'Another framework operation is running.' }
try {
    Assert-PathHasNoLinks $control
    Assert-PathHasNoLinks $instance.InstanceDir
    if ((Test-Path -LiteralPath $control) -or (Test-Path -LiteralPath $instance.InstanceDir)) {
        throw 'Profile or instance data already exists. Choose another profile ID.'
    }
    Assert-ProfilePortsAvailable $Profile (Get-InstanceUdpPorts $instance)
    # Publish profile.json last so catalog readers see only complete profiles.
    New-Item -ItemType Directory -Path $control -ErrorAction Stop | Out-Null
    try {
        Copy-Item -LiteralPath (Join-Path $root 'profiles/_reforger/server.json') -Destination $control
        Write-ReforgerServerConfig (Join-Path $control 'profile.json') $definition
    } catch {
        Remove-Item -LiteralPath (Join-Path $control 'server.json') -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $control -ErrorAction SilentlyContinue
        throw
    }
    Write-Log "Created Reforger profile '$Profile' (UDP game $Port, query $QueryPort)." 'Success'
} finally { Exit-FrameworkMaintenanceLock -Lock $lock -Config $config }
