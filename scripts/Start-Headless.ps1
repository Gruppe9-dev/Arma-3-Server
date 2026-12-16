#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Profile,
    [ValidateRange(1,16)][int]$HCIndex = 1,
    [ValidateSet('127.0.0.1','localhost')][string]$ServerHost = '127.0.0.1',
    [switch]$PassThru
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
$config = Get-FrameworkConfig
$lock = Enter-FrameworkMaintenanceLock -Config $config -Purpose "headless:$Profile"
if (-not $lock) { throw 'Another start, stop, or maintenance operation is running.' }
try {
    $prof = Get-Profile $Profile
    if ($prof.Game -ne 'arma3') { throw 'This headless-client command supports Arma 3 profiles.' }
    $processes = @(Get-InstanceProcesses $prof)
    $main = @($processes | Where-Object { -not $_.Headless })
    if ($main.Count -ne 1) { throw 'Exactly one server process must be running for this instance.' }
    $headless = @($processes | Where-Object { $_.Headless })
    if ($headless.Count -ge $prof.HeadlessClientCount -or $HCIndex -gt $prof.HeadlessClientCount) { throw 'The approved headless client count would be exceeded.' }
    foreach ($process in $headless) {
        if ($process.Unit -ceq (Get-GameServiceName $Profile $HCIndex)) { throw 'This headless client is already running.' }
    }
    $total = @(Get-FrameworkGameProcesses | Where-Object Headless).Count
    if ($total -ge (Get-ConfiguredLimit $config 'MaxTotalHeadlessClients' 4)) { throw 'Headless client capacity exceeded.' }
    $processId = Start-InstanceHeadless $prof $HCIndex
    Write-Log "HC $HCIndex started for '$Profile' (PID: $processId)." 'Success'
    if ($PassThru) { $processId }
} finally { Exit-FrameworkMaintenanceLock -Lock $lock -Config $config }
