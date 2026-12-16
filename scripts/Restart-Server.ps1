#Requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Profile)
$ErrorActionPreference = 'Stop'
& pwsh -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot 'Stop-Server.ps1') -Profile $Profile
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& pwsh -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot 'Start-Server.ps1') -Profile $Profile
exit $LASTEXITCODE
