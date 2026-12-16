# Reforger dedicated-server support. Dot-sourced by Common.ps1.

function Assert-PathHasNoLinks {
    param([string]$Path)
    for ($cursor = $Path; $cursor; $cursor = Split-Path -Parent $cursor) {
        $item = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
        if ($item -and $item.LinkTarget) {
            throw 'Protected installation and runtime paths cannot traverse symbolic links.'
        }
    }
}

function Get-ReforgerInstallPath {
    param($Config)
    $path = [string]$Config.ReforgerInstallPath
    if ($path -notmatch '^/[^/]') {
        throw 'Set REFORGER_INSTALL_PATH to an absolute Ubuntu directory.'
    }
    $resolved = [IO.Path]::GetFullPath($path)
    if ($resolved -eq [IO.Path]::GetPathRoot($resolved)) { throw 'Reforger requires a dedicated installation directory.' }
    $full = $resolved.TrimEnd('/')
    $root = Split-Path -Parent $PSScriptRoot
    foreach ($other in @($Config.ServerInstallPath, $Config.WorkshopStagingPath, $Config.SteamCMDPath, (Get-InstanceDataRoot $Config), $root)) {
        $protected = [IO.Path]::GetFullPath($other).TrimEnd('/')
        if ($full -ceq $protected -or $full.StartsWith($protected + '/', [StringComparison]::Ordinal) -or
            $protected.StartsWith($full + '/', [StringComparison]::Ordinal)) {
            throw 'REFORGER_INSTALL_PATH must be separate from the framework, SteamCMD, Arma 3 and instance data.'
        }
    }
    Assert-PathHasNoLinks $full
    return $full
}

function Initialize-ReforgerProfile {
    param($Profile, $Config)
    foreach ($field in @('Port','QueryPort','FPSLimit')) {
        $value = Get-OptionalValue $Profile $field
        $range = if ($field -eq 'FPSLimit') { @(1, 120) } else { @(1024, 65535) }
        if (($value -isnot [int] -and $value -isnot [long]) -or $value -lt $range[0] -or $value -gt $range[1]) {
            throw "Reforger $field must be an integer between $($range[0]) and $($range[1])."
        }
    }
    if ($Profile.Port -eq $Profile.QueryPort) { throw 'Reforger requires distinct game and query ports.' }
    $dataRoot = Get-InstanceDataRoot $Config
    $instanceDir = Assert-ChildPath (Join-Path $dataRoot $Profile.ProfileId) $dataRoot
    $runtime = Join-Path $instanceDir 'runtime/reforger'
    $install = if ($Config.ReforgerInstallPath) { Get-ReforgerInstallPath $Config } else { '' }
    Set-ObjectValue $Profile 'GameDir' $install
    Set-ObjectValue $Profile 'InstanceDir' $instanceDir
    Set-ObjectValue $Profile 'Isolated' $true
    Set-ObjectValue $Profile 'RuntimeProfileDir' $runtime
    Set-ObjectValue $Profile 'RuntimeConfigDir' (Join-Path $instanceDir 'runtime/config')
    Set-ObjectValue $Profile 'LogDir' (Join-Path $runtime 'logs')
    Set-ObjectValue $Profile 'SelectedPreset' ''
}

function Read-ReforgerJson {
    param([string]$Path, [switch]$ModList)
    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($file.PSIsContainer -or $file.Length -gt 1MB) { throw 'Reforger JSON must be a file no larger than 1 MB.' }
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    try {
        # Windows PowerShell unwraps top-level arrays. Wrap the export first
        # to preserve empty and single-item lists on every supported version.
        if ($ModList) {
            $data = ConvertFrom-Json -InputObject ('{"mods":' + $raw + '}') -ErrorAction Stop
        } else {
            $data = ConvertFrom-Json -InputObject $raw -ErrorAction Stop
        }
    } catch { throw 'Invalid Reforger JSON. Check the file syntax.' }
    if ($data -isnot [PSCustomObject]) { throw 'Expected a JSON object in the Reforger configuration.' }
    return $data
}

function Assert-ReforgerMods {
    param($Mods)
    if ($Mods -isnot [array]) { throw 'Reforger mods must be a JSON array.' }
    $ids = @{}
    for ($index = 0; $index -lt $Mods.Count; $index++) {
        $mod = $Mods[$index]
        if ($mod -isnot [PSCustomObject] -or $mod.PSObject.Properties.Name -cnotcontains 'modId' -or
            $mod.modId -isnot [string] -or $mod.modId -notmatch '\A[0-9a-f]{16}\z' -or $ids.ContainsKey($mod.modId)) {
            throw "Invalid or duplicate Reforger modId at index $index."
        }
        $ids[$mod.modId] = $true
        foreach ($name in $mod.PSObject.Properties.Name) {
            $valid = switch -CaseSensitive ($name) {
                'modId' { $true }
                'name' { $mod.name -is [string] -and $mod.name.Length -le 256 }
                'version' { $mod.version -is [string] -and $mod.version -match '\A\d{1,9}(\.\d{1,9}){2,3}\z' }
                'required' { $mod.required -is [bool] }
                default { $false }
            }
            if (-not $valid) { throw "Invalid Reforger mod field at index $index. Use modId, name, version and required." }
        }
    }
}

function Read-ReforgerServerConfig {
    param($Profile)
    $path = Join-Path $Profile.ProfileDir 'server.json'
    Assert-PathHasNoLinks $path
    $server = Read-ReforgerJson $path
    if ($server.PSObject.Properties.Name -cnotcontains 'game' -or $server.game -isnot [PSCustomObject]) {
        throw 'Reforger server.json requires a game object.'
    }
    $game = $server.game
    if ($game.PSObject.Properties.Name -cnotcontains 'scenarioId' -or $game.scenarioId -isnot [string] -or
        $game.scenarioId -notmatch '\A\{[0-9a-fA-F]{16}\}[^\x00-\x1f{}]+\.conf\z') {
        throw 'Reforger game.scenarioId must be a resource GUID followed by a .conf path.'
    }
    if ($game.PSObject.Properties.Name -cnotcontains 'mods') { throw 'Reforger server.json requires a game.mods array.' }
    Assert-ReforgerMods -Mods $game.mods
    return $server
}

function Write-ReforgerServerConfig {
    param([string]$Path, $Server)
    $tempPath = "$Path.$([Guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($tempPath, (ConvertTo-Json -InputObject $Server -Depth 100), [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tempPath, $Path, [NullString]::Value) }
        else { [IO.File]::Move($tempPath, $Path) }
    } finally {
        if ([IO.File]::Exists($tempPath)) { [IO.File]::Delete($tempPath) }
    }
}

function Start-ReforgerInstance {
    param($Profile, $Config)
    if (-not $Profile.GameDir) { throw 'Set REFORGER_INSTALL_PATH in .env before starting Reforger.' }
    $binary = Join-Path $Profile.GameDir 'ArmaReforgerServer'
    Assert-PathHasNoLinks $binary
    if (-not (Test-Path -LiteralPath $binary -PathType Leaf) -or
        (Test-Path -LiteralPath (Join-Path $Profile.GameDir '.framework-update-incomplete'))) {
        throw 'Run setup/Update-ReforgerServer.ps1 to prepare the dedicated server first.'
    }
    Assert-ProfilePortsAvailable $Profile.ProfileId (Get-InstanceUdpPorts $Profile)
    Assert-StartCapacity $Profile $Config 0
    $server = Read-ReforgerServerConfig $Profile
    Set-ObjectValue $server 'bindPort' $Profile.Port
    if ($server.PSObject.Properties.Name -cnotcontains 'publicPort') {
        Set-ObjectValue $server 'publicPort' $Profile.Port
    }
    $bindAddress = Get-OptionalValue $server 'bindAddress' '0.0.0.0'
    Set-ObjectValue $server 'a2s' ([PSCustomObject]@{ address = $bindAddress; port = $Profile.QueryPort })
    foreach ($path in @($Profile.RuntimeProfileDir, (Join-Path $Profile.RuntimeProfileDir 'addons'), $Profile.RuntimeConfigDir)) {
        Assert-PathHasNoLinks $path
        New-Item -ItemType Directory -Path $path -Force | Out-Null
    }
    $runtimeConfig = Join-Path $Profile.RuntimeConfigDir 'server.json'
    Assert-PathHasNoLinks $runtimeConfig
    Write-ReforgerServerConfig $runtimeConfig $server
    $project = Join-Path $Profile.GameDir 'addons/data/ArmaReforger.gproj'
    if (-not (Test-Path -LiteralPath $project -PathType Leaf)) { throw 'Reforger project data is missing. Run Update-ReforgerServer.ps1 -Validate.' }
    $arguments = @('-gproj', $project, '-config', $runtimeConfig, '-profile', $Profile.RuntimeProfileDir,
        '-addonDownloadDir', $Profile.RuntimeProfileDir, '-maxFPS', [string]$Profile.FPSLimit)
    $unit = Get-GameServiceName $Profile.ProfileId
    $serverPid = Start-DetachedProcess -FilePath $binary -ArgumentList $arguments -WorkingDirectory $Profile.GameDir -Unit $unit
    Start-Sleep -Seconds 2
    if (-not @(Get-InstanceProcesses $Profile | Where-Object ProcessId -eq $serverPid).Count) {
        Stop-GameService $unit
        throw 'The Reforger process exited during startup or could not be identified. Inspect the instance logs and service journal.'
    }
    Write-Log "Started Reforger '$($Profile.ProfileId)' (PID $serverPid). Workshop downloads and scenario loading continue in the server process." 'Success'
}
