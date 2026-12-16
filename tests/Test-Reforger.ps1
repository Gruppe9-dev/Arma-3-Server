#Requires -Version 7.4
# Uses a temporary executable that only sleeps and never contacts the network.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/') + '/'
$fixture = Join-Path $tempRoot ('reforger-framework-tests-' + [Guid]::NewGuid().ToString('N'))
$checkout = Join-Path $fixture 'checkout with # and % spaces'
$install = Join-Path $fixture 'reforger'
$stop = Join-Path $checkout 'scripts/Stop-Server.ps1'
$script:checks = 0

function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:checks++
}

function Assert-Rejected {
    param([scriptblock]$Operation, [string]$Pattern)
    $message = ''
    try { & $Operation } catch { $message = $_.Exception.Message }
    Assert-Test ($message -like $Pattern) "Expected rejection matching '$Pattern', received '$message'."
}

function Read-TestStatus {
    $records = @(& (Join-Path $checkout 'scripts/Get-ServerStatus.ps1') | Where-Object { $_ -like 'INSTANCE_JSON=*' })
    return ($records[0].Substring('INSTANCE_JSON='.Length) | ConvertFrom-Json)
}

try {
    New-Item -ItemType Directory -Path $checkout, $install | Out-Null
    foreach ($name in @('scripts','setup','mods')) { Copy-Item -LiteralPath (Join-Path $repo $name) -Destination $checkout -Recurse }
    $profiles = Join-Path $checkout 'profiles'
    New-Item -ItemType Directory -Path $profiles | Out-Null
    Copy-Item -LiteralPath (Join-Path $repo 'profiles/_reforger') -Destination $profiles -Recurse
    Copy-Item -LiteralPath (Join-Path $repo 'profiles/_template') -Destination (Join-Path $profiles 'arma3-fixture') -Recurse
    @("SERVER_INSTALL_PATH=$fixture/arma3", "STEAMCMD_PATH=$fixture/steamcmd",
        "WORKSHOP_STAGING_PATH=$fixture/workshop", "INSTANCE_DATA_PATH=$fixture/instance data",
        "REFORGER_INSTALL_PATH=$install", 'MAX_RUNNING_INSTANCES=64') |
        Set-Content -LiteralPath (Join-Path $checkout '.env')
    . (Join-Path $checkout 'scripts/Common.ps1')
    $provision = Join-Path $checkout 'setup/New-ReforgerInstance.ps1'
    $import = Join-Path $checkout 'mods/Import-ReforgerMods.ps1'
    $start = Join-Path $checkout 'scripts/Start-Server.ps1'
    $restart = Join-Path $checkout 'scripts/Restart-Server.ps1'

    $legacy = Get-Profile 'arma3-fixture'
    Assert-Rejected { & $provision -Profile overlap -Port 41001 -QueryPort ($legacy.Port + 4) } '*overlaps*'
    & $provision -Profile test -Port 41001 -QueryPort 41017
    & $provision -Profile other -Port 41002 -QueryPort 41018
    Assert-Rejected { & $provision -Profile overlap -Port 41017 -QueryPort 41019 } '*overlaps*'
    Assert-Rejected { & $start -Profile test } '*Update-ReforgerServer*'

    $profile = Get-Profile test
    $export = Join-Path $fixture 'export.json'
    $serverPath = Join-Path $profile.ProfileDir 'server.json'
    Set-Content -LiteralPath $export -Value '[{"modId":"591AF5BDA9F7CE8B","version":"1.0.2","required":true}]'
    & $import -Profile test -ModFile $export
    $server = Read-ReforgerServerConfig $profile
    Assert-Test ($server.game.mods.Count -eq 1 -and $server.game.mods[0].version -eq '1.0.2') 'Import lost mod metadata.'
    $original = (Get-FileHash -LiteralPath $serverPath).Hash
    Set-Content -LiteralPath $export -Value '[{"modId":"invalid"}]'
    Assert-Rejected { & $import -Profile test -ModFile $export } '*Invalid or duplicate*'
    Assert-Test ((Get-FileHash -LiteralPath $serverPath).Hash -eq $original) 'A rejected import changed the server configuration.'

    $binary = Join-Path $install 'ArmaReforgerServer'
    $source = Join-Path $fixture 'sleep.c'
    @'
#include <sys/prctl.h>
#include <unistd.h>

int main(void)
{
    prctl(PR_SET_NAME, "enfMain", 0, 0, 0);
    sleep(120);
    return 0;
}
'@ | Set-Content -LiteralPath $source
    & cc $source -o $binary
    if ($LASTEXITCODE -ne 0) { throw 'Could not build the native process fixture.' }
    $project = Join-Path $install 'addons/data'
    New-Item -ItemType Directory -Path $project -Force | Out-Null
    New-Item -ItemType File -Path (Join-Path $project 'ArmaReforger.gproj') | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $legacy.GameDir '@cba_a3') -Force | Out-Null
    Copy-Item -LiteralPath $binary -Destination (Join-Path $legacy.GameDir 'arma3server_x64')
    $armaDefinition = Join-Path $legacy.ProfileDir 'profile.json'
    $definition = Get-Content -LiteralPath $armaDefinition -Raw | ConvertFrom-Json
    $definition.HeadlessClientCount = 1
    $definition | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $armaDefinition
    & $start -Profile arma3-fixture -NoWait -HCDelay 0
    $armaBefore = (Read-TestStatus) | Where-Object Profile -eq 'arma3-fixture'
    Assert-Test ($armaBefore.Running -and $armaBefore.HeadlessClients -eq 1) 'The Arma 3 headless service was not identified.'
    & $stop -Profile arma3-fixture -HCOnly
    $armaAfter = (Read-TestStatus) | Where-Object Profile -eq 'arma3-fixture'
    Assert-Test ($armaAfter.PID -eq $armaBefore.PID -and $armaAfter.HeadlessClients -eq 0) 'HC-only stop affected the Arma 3 server.'
    & (Join-Path $checkout 'scripts/Start-Headless.ps1') -Profile arma3-fixture
    Assert-Test (((Read-TestStatus) | Where-Object Profile -eq 'arma3-fixture').HeadlessClients -eq 1) 'Standalone HC start failed.'
    & $start -Profile test
    & $start -Profile other
    $status = @((Read-TestStatus) | Where-Object Profile -eq 'test')[0]
    Assert-Test ($status.Running -and $status.QueryPort -eq 41017 -and $status.Presets.Count -eq 0) 'Reforger status used the wrong schema.'
    $runtime = Read-ReforgerJson (Join-Path $profile.RuntimeConfigDir 'server.json')
    Assert-Test ($runtime.bindPort -eq 41001 -and $runtime.publicPort -eq 41001 -and
        $runtime.a2s.port -eq 41017 -and $runtime.game.mods.Count -eq 1) 'The launched config lost ports or mods.'
    Assert-Rejected { & $start -Profile test } '*already running*'
    Set-Content -LiteralPath $export -Value '[]'
    Assert-Rejected { & $import -Profile test -ModFile $export } '*Stop this instance*'
    $otherPid = @((Read-TestStatus) | Where-Object Profile -eq 'other')[0].PID
    $armaPid = @((Read-TestStatus) | Where-Object Profile -eq 'arma3-fixture')[0].PID
    & $restart -Profile test
    Assert-Test ($LASTEXITCODE -eq 0) 'Reforger restart failed.'
    $afterRestart = Read-TestStatus
    Assert-Test (@($afterRestart | Where-Object { $_.Profile -eq 'test' -and $_.Running -and $_.PID -ne $status.PID }).Count -eq 1) 'Restart did not replace the target process.'
    Assert-Test (@($afterRestart | Where-Object { $_.Profile -eq 'other' -and $_.PID -eq $otherPid }).Count -eq 1) 'Restart affected the other instance.'
    & $stop -Profile test
    & $import -Profile test -ModFile $export
    Assert-Test ((Read-ReforgerServerConfig $profile).game.mods.Count -eq 0) 'An empty export did not clear the list.'
    $armaStatus = @((Read-TestStatus) | Where-Object Profile -eq 'arma3-fixture')[0]
    Assert-Test ($armaStatus.Running -and $armaPid -gt 0 -and $armaStatus.PID -eq $armaPid -and
        $armaStatus.Game -eq 'arma3' -and $armaStatus.QueryPort -eq $armaStatus.Port + 1) 'Reforger lifecycle commands changed the running Arma 3 instance.'

    $serverUnit = Get-GameServiceName 'arma3-fixture'
    Stop-GameService $serverUnit
    $hcOnly = (Read-TestStatus) | Where-Object Profile -eq 'arma3-fixture'
    Assert-Test (-not $hcOnly.Running -and $hcOnly.PID -eq 0 -and $hcOnly.HeadlessClients -eq 1) 'A headless-only instance was reported as online.'
    try {
        $servicePid = Start-DetachedProcess -FilePath '/usr/bin/sleep' -ArgumentList @('120') -WorkingDirectory $fixture -Unit $serverUnit
        $serviceStatus = (Read-TestStatus) | Where-Object Profile -eq 'arma3-fixture'
        Assert-Test ($serviceStatus.Running -and $serviceStatus.PID -eq $servicePid -and $serviceStatus.HeadlessClients -eq 1 -and
            $serviceStatus.Processes -eq 2) 'The status query did not use the running systemd units and their PIDs.'
    } finally { Stop-GameService $serverUnit }
    Write-Host "Passed $script:checks Reforger checks with temporary executable and data."
} finally {
    if (Test-Path -LiteralPath $stop) {
        foreach ($name in @('test','other','arma3-fixture')) {
            if (Test-Path -LiteralPath (Join-Path $checkout "profiles/$name/profile.json")) { & $stop -Profile $name }
        }
    }
    $resolved = (Resolve-Path -LiteralPath $fixture).ProviderPath
    if (-not $resolved.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -or
        (Split-Path -Leaf $resolved) -notlike 'reforger-framework-tests-*') {
        throw 'Unsafe test cleanup path.'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
