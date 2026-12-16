#Requires -Version 7.4
[CmdletBinding()]
param([string]$Profile)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
$names = if ($Profile) { @($Profile) } else { @(Get-AvailableProfiles) }
$services = @(if ($names) { Get-RunningGameServices })
$result = @()
foreach ($name in $names) {
    $prof = Get-Profile $name
    $reforger = $prof.Game -eq 'reforger'
    $owned = @($services | Where-Object { $_.ProfileId -ceq $name -and (-not $reforger -or -not $_.Headless) })
    $main = @($owned | Where-Object { -not $_.Headless })
    $ram = 0L; $cpu = 0.0; $uptime = 0
    $samples = @{}
    foreach ($item in $owned) {
        if ($item.ProcessId -le 0) { continue }
        $process = Get-Process -Id $item.ProcessId -ErrorAction SilentlyContinue
        if ($process) { $samples[[int]$process.Id] = @{ CPU = $process.CPU; Start = $process.StartTime } }
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    if ($samples.Count -gt 0) { Start-Sleep -Milliseconds 200 }
    foreach ($item in $owned) {
        if (-not $samples.ContainsKey($item.ProcessId)) { continue }
        $process = Get-Process -Id $item.ProcessId -ErrorAction SilentlyContinue
        if ($process -and $process.StartTime -eq $samples[$item.ProcessId].Start) {
            $ram += $process.WorkingSet64
            $cpu += [Math]::Max(0, $process.CPU - $samples[$item.ProcessId].CPU)
            if (-not $item.Headless) { $uptime = [int]([DateTime]::Now - $process.StartTime).TotalSeconds }
        }
    }
    $presets = Get-OptionalValue $prof 'Presets' ([PSCustomObject]@{})
    $presetNames = @()
    if (-not $reforger) { $presetNames = @('default') + @($presets.PSObject.Properties | ForEach-Object { $_.Name }) }
    $mission = ''
    if (-not $reforger -and $main.Count -gt 0) {
        $rpt = Get-ChildItem -LiteralPath $prof.RuntimeProfileDir -File -Filter 'arma3server*.rpt' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($rpt) {
            $match = @(Get-Content -LiteralPath $rpt.FullName -Tail 10000 -ErrorAction SilentlyContinue |
                Select-String -Pattern '^\d{1,2}:\d{2}:\d{2} Mission (.+?): Number of roles' | Select-Object -Last 1)
            if ($match.Count -gt 0) { $mission = $match[0].Matches[0].Groups[1].Value.Trim() }
        }
    }
    $result += [ordered]@{
        Profile = $name; Port = [int]$prof.Port; Running = $main.Count -gt 0
        Game = $prof.Game
        QueryPort = if ($reforger) { [int]$prof.QueryPort } else { [int]$prof.Port + 1 }
        PID = if ($main.Count -gt 0) { [int]$main[0].ProcessId } else { 0 }
        Processes = $owned.Count; HeadlessClients = $owned.Count - $main.Count
        UptimeSeconds = $uptime; RamMB = [Math]::Round($ram / 1MB)
        CpuPercent = [Math]::Round($cpu / [Math]::Max(0.001,$timer.Elapsed.TotalSeconds) / [Environment]::ProcessorCount * 100, 1)
        Preset = if ($reforger) { '' } elseif ($prof.SelectedPreset) { $prof.SelectedPreset } else { 'default' }
        Presets = $presetNames; Isolated = $prof.Isolated; Mission = $mission
    }
}
Write-Output ('INSTANCE_JSON=' + (ConvertTo-Json -InputObject @($result) -Depth 5 -Compress))
