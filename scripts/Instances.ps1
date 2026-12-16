# Shared-installation instance helpers. Dot-sourced by Common.ps1.
# Control metadata stays in the framework; SFTP users only edit upload/config data.

function Get-OptionalValue {
    param($Object, [string]$Name, $Default = $null)
    if ($null -ne $Object) {
        $property = $Object.PSObject.Properties[$Name]
        # Optional JSON fields can be present but null, including empty lists
        # written by older importers. Keep explicit false and zero values.
        if ($null -ne $property -and $null -ne $property.Value) { return $property.Value }
    }
    return $Default
}

function Set-ObjectValue {
    param($Object, [string]$Name, $Value)
    $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
}

function Get-InstanceDataRoot {
    param($Config)
    $path = [string](Get-OptionalValue $Config 'InstanceDataPath' '')
    if (-not $path) { $path = Join-Path (Split-Path -Parent $PSScriptRoot) 'instances' }
    $full = [IO.Path]::GetFullPath($path).TrimEnd('/')
    $shared = [IO.Path]::GetFullPath($Config.ServerInstallPath).TrimEnd('/')
    if ($full -ceq $shared -or $full.StartsWith($shared + '/', [StringComparison]::Ordinal) -or
        $shared.StartsWith($full + '/', [StringComparison]::Ordinal)) {
        throw 'Instance data and the shared installation must be separate, non-overlapping directories.'
    }
    return $full
}

function Assert-ChildPath {
    param([string]$Path, [string]$Root)
    $full = [IO.Path]::GetFullPath($Path).TrimEnd('/')
    $base = [IO.Path]::GetFullPath($Root).TrimEnd('/') + '/'
    if (-not $full.StartsWith($base, [StringComparison]::Ordinal)) {
        throw "Path is outside the required directory: $Path"
    }
    return $full
}

function Assert-NoSymbolicLink {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return }
    if ($item.LinkTarget) { throw "Symbolic links are not allowed in writable instance data: $Path" }
    if ($item.PSIsContainer) {
        foreach ($child in @(Get-ChildItem -LiteralPath $Path -Force)) {
            Assert-NoSymbolicLink -Path $child.FullName
        }
    }
}

function Initialize-ProfilePaths {
    param($Profile, [string]$ProfileId, [switch]$IgnorePreset)
    $config = Get-FrameworkConfig
    $root = Split-Path -Parent $PSScriptRoot
    $isolated = (Get-OptionalValue $Profile 'Isolated' $false) -eq $true
    Set-ObjectValue $Profile 'ProfileId' $ProfileId
    $game = Get-OptionalValue $Profile 'Game' 'arma3'
    if ($game -cnotin @('arma3','reforger')) { throw 'Unsupported server game in profile.json.' }
    Set-ObjectValue $Profile 'Game' $game
    if ($game -eq 'reforger') {
        Initialize-ReforgerProfile $Profile $config
        return
    }
    Set-ObjectValue $Profile 'Isolated' $isolated
    Set-ObjectValue $Profile 'StateDir' (Join-Path $root ".state/$ProfileId")
    Set-ObjectValue $Profile 'RuntimeProfileDir' $Profile.ProfileDir
    Set-ObjectValue $Profile 'GameDir' $config.ServerInstallPath
    Set-ObjectValue $Profile 'ConfigDir' $Profile.ProfileDir
    Set-ObjectValue $Profile 'MissionDir' (Join-Path $config.ServerInstallPath 'mpmissions')
    if ($isolated) {
        $instanceDir = Assert-ChildPath (Join-Path (Get-InstanceDataRoot $config) $ProfileId) (Get-InstanceDataRoot $config)
        Set-ObjectValue $Profile 'InstanceDir' $instanceDir
        Set-ObjectValue $Profile 'UploadDir' (Join-Path $instanceDir 'files')
        Set-ObjectValue $Profile 'ConfigDir' (Join-Path $instanceDir 'files/profile')
        Set-ObjectValue $Profile 'MissionDir' (Join-Path $instanceDir 'files/mpmissions')
        Set-ObjectValue $Profile 'RuntimeProfileDir' (Join-Path $instanceDir 'runtime/profiles')
        Set-ObjectValue $Profile 'GameDir' (Join-Path $instanceDir 'runtime/game')
        Set-ObjectValue $Profile 'RuntimeConfigDir' (Join-Path $instanceDir 'runtime/config')
        Set-ObjectValue $Profile 'ServerCfg' (Join-Path $Profile.RuntimeConfigDir 'server.cfg')
        Set-ObjectValue $Profile 'BasicCfg' (Join-Path $Profile.RuntimeConfigDir 'basic.cfg')
        Set-ObjectValue $Profile 'LogDir' (Join-Path $Profile.RuntimeProfileDir 'logs')
    }
    $selectionPath = Join-Path $Profile.StateDir 'preset.json'
    $selected = ''
    if (-not $IgnorePreset -and (Test-Path -LiteralPath $selectionPath)) {
        $selected = [string]((Get-Content -LiteralPath $selectionPath -Raw | ConvertFrom-Json).Preset)
    }
    $presets = Get-OptionalValue $Profile 'Presets' ([PSCustomObject]@{})
    if ($selected) {
        if ($selected -cnotmatch '^[a-z0-9][a-z0-9_-]{0,63}$' -or $presets.PSObject.Properties.Name -notcontains $selected) {
            throw "Selected preset '$selected' is no longer approved for '$ProfileId'."
        }
        $preset = $presets.$selected
        foreach ($key in @('Mods', 'ServerMods', 'WorkshopIds', 'HeadlessClientCount', 'FPSLimit', 'EnableAutoInit')) {
            if ($preset.PSObject.Properties.Name -contains $key) { Set-ObjectValue $Profile $key $preset.$key }
        }
    }
    Set-ObjectValue $Profile 'SelectedPreset' $selected
    Assert-ProfileSettings $Profile
}

function Assert-ProfileSettings {
    param($Profile)
    foreach ($bound in @(@('Port',1024,65531), @('HeadlessClientCount',0,16), @('FPSLimit',0,1000))) {
        $value = Get-OptionalValue $Profile $bound[0] 0
        if ($value -isnot [int] -and $value -isnot [long]) { throw "$($bound[0]) must be an integer." }
        if ($value -lt $bound[1] -or $value -gt $bound[2]) { throw "$($bound[0]) is outside its allowed range." }
    }
    if ($Profile.Branch -notin @('public','profiling','development')) { throw 'Invalid server branch.' }
    $profileId = Get-OptionalValue $Profile 'ProfileId' (Get-OptionalValue $Profile 'ProfileName' '<unknown>')
    foreach ($field in @('Mods', 'ServerMods')) {
        $mods = @((Get-OptionalValue $Profile $field @()))
        for ($index = 0; $index -lt $mods.Count; $index++) {
            $mod = $mods[$index]
            if ($mod -isnot [string] -or $mod -notmatch '^@[\w.-]+$' -or $mod -match '\.\.') {
                throw "Invalid mod folder in profile '$profileId', ${field}[$index]: '$mod'. Expected a folder such as '@CBA_A3'; use [] for an empty mod list."
            }
            $mods[$index] = $mod.ToLowerInvariant()
        }
        # Runtime preparation and launch code also read these properties directly.
        Set-ObjectValue $Profile $field $mods
    }
    if ($Profile.Isolated -and @((Get-OptionalValue $Profile 'ExtraArgs' @())).Count -gt 0) {
        throw 'Isolated instances do not accept ExtraArgs. Use the supported profile settings.'
    }
}

function Test-InstanceProcess {
    param($Process, $Profile)
    if (-not $Profile.GameDir) { return $false }
    $engines = if ($Profile.Game -eq 'reforger') {
        'ArmaReforgerServer'
    } else { @('arma3server_x64','arma3serverprofiling_x64') }
    $allowed = $engines | ForEach-Object { Join-Path $Profile.GameDir $_ }
    if ($Process.ExecutablePath -cnotin $allowed) { return $false }
    if ($Process.Unit -ceq (Get-GameServiceName $Profile.ProfileId)) { return $true }
    return $Profile.Game -eq 'arma3' -and
        $Process.Unit.StartsWith("arma-framework-$($Profile.ProfileId)@hc", [StringComparison]::Ordinal)
}

function Get-InstanceProcesses {
    param($Profile)
    Get-FrameworkGameProcesses | Where-Object { Test-InstanceProcess $_ $Profile }
}

function Stop-InstanceProcesses {
    param($Profile, [switch]$HCOnly)
    # systemd tracks the process identity and stops the entire service cgroup.
    foreach ($candidate in @(Get-InstanceProcesses $Profile | Sort-Object Headless -Descending)) {
        if ($HCOnly -and -not $candidate.Headless) { continue }
        Write-Log "Stopping $($candidate.Unit)."
        Stop-GameService $candidate.Unit
    }
}

function Assert-ServersIdle {
    if (@(Get-ServerProcesses).Count -gt 0) { throw 'Shared files cannot be changed while any Arma server or headless client is running.' }
}

function Get-ConfiguredLimit {
    param($Config, [string]$Name, [int]$Default, [int]$Maximum = 64)
    $raw = [string](Get-OptionalValue $Config $Name '')
    if (-not $raw) { return $Default }
    $value = 0
    if (-not [int]::TryParse($raw, [ref]$value) -or $value -lt 0 -or $value -gt $Maximum) { throw "Invalid $Name limit." }
    return $value
}

function Assert-StartCapacity {
    param($Profile, $Config, [int]$HeadlessCount)
    if (@(Get-InstanceProcesses $Profile).Count -gt 0) { throw "Instance '$($Profile.ProfileId)' is already running (or still has headless clients)." }
    $games = @(Get-GameProcesses)
    $clients = @(Get-FrameworkGameProcesses | Where-Object Headless).Count
    $servers = $games.Count - $clients
    if ($servers -ge (Get-ConfiguredLimit $Config 'MaxRunningInstances' 2)) { throw 'Maximum running instance count reached.' }
    if ($clients + $HeadlessCount -gt (Get-ConfiguredLimit $Config 'MaxTotalHeadlessClients' 4)) { throw 'Headless client capacity exceeded.' }
    $ports = @(Get-InstanceUdpPorts $Profile)
    $busy = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveUdpListeners() | Where-Object Port -in $ports)
    if ($busy.Count -gt 0) { throw "Instance UDP port(s) already in use: $($busy.Port -join ', ')." }
}

function Get-InstanceUdpPorts {
    param($Profile)
    if ((Get-OptionalValue $Profile 'Game' 'arma3') -eq 'reforger') {
        return @([int]$Profile.Port, [int]$Profile.QueryPort)
    }
    return ([int]$Profile.Port)..([int]$Profile.Port + 4)
}

function Assert-ProfilePortsAvailable {
    param([string]$ProfileId, [int[]]$Ports)
    foreach ($name in @(Get-AvailableProfiles)) {
        if ($name -eq $ProfileId) { continue }
        $other = Get-Profile $name
        if (@(Get-InstanceUdpPorts $other | Where-Object { $_ -in $Ports }).Count -gt 0) {
            throw "UDP port assignment overlaps profile '$name'."
        }
    }
}

function Add-InstanceLink {
    param([string]$Path, [string]$Target, [string]$GameRoot)
    $null = Assert-ChildPath $Path $GameRoot
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($item) {
        if ($item.LinkTarget -cne $Target) { throw "Unexpected existing instance path: $Path" }
        return
    }
    [IO.Directory]::CreateSymbolicLink($Path, $Target) | Out-Null
}

function Prepare-InstanceRuntime {
    param($Profile, $Config)
    Assert-PathHasNoLinks $Profile.RuntimeProfileDir
    $steamClient = Join-Path $Config.SteamCMDPath 'linux64/steamclient.so'
    if (Test-Path -LiteralPath $steamClient -PathType Leaf) {
        $sdk = Join-Path $Profile.RuntimeProfileDir '.steam/sdk64'
        Assert-PathHasNoLinks $sdk
        New-Item -ItemType Directory -Path $sdk -Force | Out-Null
        $link = Join-Path $sdk 'steamclient.so'
        $item = Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue
        if (-not $item) {
            [IO.File]::CreateSymbolicLink($link, $steamClient) | Out-Null
        } elseif ($item.LinkTarget -cne $steamClient) {
            throw "Unexpected Steam SDK path: $link"
        }
    }
    if (-not $Profile.Isolated) {
        $source = Join-Path $Profile.ProfileDir 'userconfig'
        if (Test-Path -LiteralPath $source) {
            # Legacy roots remain compatible, but cannot replace common config
            # while another legacy server is running.
            if (@(Get-ServerProcesses).Count -gt 0) { throw 'Migrate this legacy profile to isolated mode before starting alongside another instance.' }
            Copy-Item -LiteralPath $source -Destination $Config.ServerInstallPath -Recurse -Force
        }
        Initialize-ArmaDifficulty $Profile
        return
    }
    if (-not (Test-Path -LiteralPath $Profile.ConfigDir)) { throw 'Instance data is missing. Run setup/New-Instance.ps1 first.' }
    foreach ($path in @($Profile.GameDir, $Profile.RuntimeProfileDir, $Profile.RuntimeConfigDir, $Profile.UploadDir)) {
        Assert-PathHasNoLinks $path
    }
    Assert-NoSymbolicLink $Profile.UploadDir
    foreach ($path in @($Profile.GameDir, $Profile.RuntimeProfileDir, $Profile.RuntimeConfigDir, $Profile.StateDir)) {
        New-Item -ItemType Directory -Path $path -Force | Out-Null
    }
    # Only immutable engine content is linked. Mutable game directories belong
    # to the instance, and SteamCMD never runs in this runtime view.
    $excluded = @('mpmissions','missions','userconfig','keys','battleye','profiles','logs','steamapps','steamcmd','!workshop')
    foreach ($dir in @(Get-ChildItem -LiteralPath $Config.ServerInstallPath -Directory)) {
        if ($dir.Name -in $excluded -or $dir.Name.StartsWith('@') -or $dir.Name.StartsWith('.')) { continue }
        Add-InstanceLink (Join-Path $Profile.GameDir $dir.Name) $dir.FullName $Profile.GameDir
    }
    foreach ($file in @(Get-ChildItem -LiteralPath $Config.ServerInstallPath -File)) {
        if ($file.Name -match '\.so(?:\.|$)' -or $file.Name -in @(
            'arma3server_x64','arma3serverprofiling_x64','steam_appid.txt','appid','.arma3-server-branch')) {
            Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $Profile.GameDir $file.Name) -Force
        }
    }
    # Deploy completed PBO files to private runtime storage. SFTP writes cannot
    # change active mission files or introduce native libraries into the game root.
    $runtimeMissions = Join-Path $Profile.GameDir 'mpmissions'
    New-Item -ItemType Directory -Path $runtimeMissions -Force | Out-Null
    foreach ($old in @(Get-ChildItem -LiteralPath $runtimeMissions -File -Filter '*.pbo')) { Remove-Item -LiteralPath $old.FullName }
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($mission in @(Get-ChildItem -LiteralPath $Profile.MissionDir -File | Where-Object Extension -eq '.pbo')) {
        $name = $mission.Name.ToLowerInvariant()
        if (-not $names.Add($name)) { throw "Mission names collide on Linux: $name" }
        Copy-LockedInstanceFile $mission.FullName (Join-Path $runtimeMissions $name)
    }
    foreach ($name in @('server.cfg','basic.cfg')) {
        $source = Join-Path $Profile.ConfigDir $name
        $snapshot = Join-Path $Profile.RuntimeConfigDir $name
        Copy-LockedInstanceFile $source $snapshot -MaxBytes 2MB
        $text = Get-Content -LiteralPath $snapshot -Raw
        if ($text -match '(?im)^\s*#\s*include') { throw 'Use self-contained server.cfg/basic.cfg files; external includes are not supported.' }
    }
    # Linux Arma resolves relative mod paths from its working directory.
    $userconfig = Join-Path $Profile.GameDir 'userconfig'
    $null = Assert-ChildPath $userconfig $Profile.GameDir
    if (Test-Path -LiteralPath $userconfig) {
        Assert-NoSymbolicLink $userconfig
        Remove-Item -LiteralPath $userconfig -Recurse -Force
    }
    $sourceConfig = Join-Path $Profile.ConfigDir 'userconfig'
    if (Test-Path -LiteralPath $sourceConfig) {
        foreach ($file in @(Get-ChildItem -LiteralPath $sourceConfig -Recurse -File)) {
            if ($file.Extension -notin @('.sqf','.hpp','.h','.inc','.cfg','.txt')) { throw "Unsupported userconfig file type: $($file.Name)" }
            if ($file.Length -gt 2MB) { throw 'A userconfig file exceeds 2 MiB.' }
            $relative = $file.FullName.Substring($sourceConfig.TrimEnd('/').Length).TrimStart('/')
            $target = Assert-ChildPath (Join-Path $userconfig $relative) $userconfig
            New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
            Copy-LockedInstanceFile $file.FullName $target -MaxBytes 2MB
        }
    }
    $keys = Join-Path $Profile.GameDir 'keys'
    New-Item -ItemType Directory -Path $keys -Force | Out-Null
    Get-ChildItem -LiteralPath $keys -File -Filter '*.bikey' | Remove-Item -Force
    $baseKeys = Join-Path $Config.ServerInstallPath 'keys'
    if (Test-Path -LiteralPath $baseKeys) {
        Get-ChildItem -LiteralPath $baseKeys -File -Filter 'a3*.bikey' | Copy-Item -Destination $keys
    }
    foreach ($mod in @($Profile.Mods) + @($Profile.ServerMods)) {
        $modPath = Join-Path $Config.ServerInstallPath $mod
        if (-not (Test-Path -LiteralPath $modPath)) { throw "Required mod is missing: $mod" }
        Add-InstanceLink (Join-Path $Profile.GameDir $mod) $modPath $Profile.GameDir
        Get-ChildItem -LiteralPath $modPath -Recurse -File -Filter '*.bikey' | Copy-Item -Destination $keys -Force
    }
    $battleye = Join-Path $Config.ServerInstallPath 'battleye'
    if (Test-Path -LiteralPath $battleye) {
        $target = Join-Path $Profile.GameDir 'battleye'
        New-Item -ItemType Directory -Path $target -Force | Out-Null
        Get-ChildItem -LiteralPath $battleye -File -Filter '*.so' | Copy-Item -Destination $target -Force
    }
    Initialize-ArmaDifficulty $Profile
}

function Initialize-ArmaDifficulty {
    param($Profile)
    $userDir = Get-ArmaProfileDirectory $Profile.RuntimeProfileDir $Profile.ProfileId
    $profileDirectories = @($userDir, (Join-Path $Profile.RuntimeProfileDir '.local/share/Arma 3'))
    foreach ($path in $profileDirectories) {
        Assert-PathHasNoLinks $path
        New-Item -ItemType Directory -Path $path -Force | Out-Null
    }
    $difficulty = Join-Path $Profile.ConfigDir "$($Profile.ProfileId).Arma3Profile"
    if (Test-Path -LiteralPath $difficulty) {
        Copy-LockedInstanceFile $difficulty (Join-Path $userDir "$($Profile.ProfileId).Arma3Profile") -MaxBytes 2MB
    }
}

function Copy-LockedInstanceFile {
    param([string]$Source, [string]$Destination, [long]$MaxBytes = [long]::MaxValue)
    $sourceInfo = Get-Item -LiteralPath $Source -Force -ErrorAction Stop
    if ($sourceInfo.LinkTarget) { throw "Symbolic links are not allowed in uploaded files: $Source" }
    $inputFile = [IO.File]::Open($Source, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        if ($inputFile.Length -gt $MaxBytes) { throw "Instance file exceeds the size limit: $Source" }
        $outputFile = [IO.File]::Open($Destination, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $inputFile.CopyTo($outputFile) } finally { $outputFile.Dispose() }
        $after = Get-Item -LiteralPath $Source -Force -ErrorAction Stop
        if ($after.Length -ne $sourceInfo.Length -or $after.LastWriteTimeUtc -ne $sourceInfo.LastWriteTimeUtc) {
            throw "An uploaded file changed while it was being copied: $Source"
        }
    } finally { $inputFile.Dispose() }
}

function Get-InstanceModString {
    param([string[]]$Mods, $Profile)
    $paths = foreach ($mod in $Mods) {
        $path = Join-Path $Profile.GameDir $mod
        if (-not (Test-Path -LiteralPath $path -PathType Container)) { throw "Required mod is missing: $mod" }
        $mod
    }
    return $paths -join ';'
}

function Get-ProfileWorkshopEntries {
    param($Profile)
    # Sync every approved preset, not just the currently selected one. Downloads
    # remain an owner action; operators can then select any prepared preset.
    $data = Get-Content -LiteralPath (Join-Path $Profile.ProfileDir 'profile.json') -Raw | ConvertFrom-Json
    Get-DefinitionWorkshopEntries $data
}

function Get-DefinitionWorkshopEntries {
    param($data)
    if ((Get-OptionalValue $data 'Game' 'arma3') -eq 'reforger') { return }
    foreach ($entry in @((Get-OptionalValue $data 'WorkshopIds' @()))) { $entry }
    $presets = Get-OptionalValue $data 'Presets' ([PSCustomObject]@{})
    foreach ($property in $presets.PSObject.Properties) {
        foreach ($entry in @((Get-OptionalValue $property.Value 'WorkshopIds' @()))) { $entry }
    }
}

function Get-SharedWorkshopCatalog {
    param([object[]]$AdditionalEntries = @())
    $byId = @{}; $byFolder = @{}
    $root = Split-Path -Parent $PSScriptRoot
    $entries = @($AdditionalEntries)
    foreach ($name in @(Get-AvailableProfiles)) {
        $data = Get-Content -LiteralPath (Join-Path $root "profiles/$name/profile.json") -Raw | ConvertFrom-Json
        $entries += @(Get-DefinitionWorkshopEntries $data)
    }
    foreach ($entry in $entries) {
        $id = [string]$entry.Id; $folder = ([string]$entry.FolderName).ToLowerInvariant()
        if ($id -notmatch '^\d{1,20}$' -or $folder -notmatch '^@[\w.-]+$' -or $folder -match '\.\.') {
            throw 'Invalid Workshop ID or folder in a shared profile/preset.'
        }
        if (($byId.ContainsKey($id) -and $byId[$id] -ne $folder) -or
            ($byFolder.ContainsKey($folder) -and $byFolder[$folder] -ne $id)) {
            throw "Conflicting shared mod mapping: $id / $folder. Use one folder per Workshop ID across all profiles and presets."
        }
        $byId[$id] = $folder; $byFolder[$folder] = $id
    }
    return $byId
}

function Start-InstanceHeadless {
    param($Profile, [int]$Index)
    $binary = Get-Arma3ServerBinary -ServerInstallPath $Profile.GameDir -Branch $Profile.Branch
    $arguments = @('-client', '-connect=127.0.0.1', "-port=$($Profile.Port)",
        "-name=HC$Index", '-nosound', '-world=empty')
    $mods = Get-InstanceModString @($Profile.Mods) $Profile
    if ($mods) { $arguments += "-mod=$mods" }
    $cfg = Get-Content -LiteralPath $Profile.ServerCfg -Raw
    if ($cfg -match '(?m)^\s*password\s*=\s*"([^"\r\n]*)"\s*;') {
        $password = $Matches[1]
        if ($password) { $arguments += "-password=$password" }
    }
    Start-DetachedProcess -FilePath $binary -ArgumentList $arguments -WorkingDirectory $Profile.GameDir -Unit (Get-GameServiceName $Profile.ProfileId $Index) -ProfileHome $Profile.RuntimeProfileDir -ConsoleLog (Join-Path $Profile.RuntimeProfileDir "hc_$Index.rpt")
}
