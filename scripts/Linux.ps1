# Ubuntu runtime helpers. Dot-sourced by Common.ps1.

function Get-GameProcesses {
    param([ValidateSet('arma3','reforger')][string]$Game)
    $arma3 = @('arma3server','arma3server_x64','arma3serverprofiling_x64')
    $names = switch ($Game) {
        'arma3' { $arma3 }
        'reforger' { 'ArmaReforgerServer' }
        default { $arma3; 'ArmaReforgerServer' }
    }
    # The Reforger engine renames its main thread to enfMain after exec.
    # Use the kernel executable link to identify native game processes.
    foreach ($process in Get-Process) {
        try {
            $exe = [IO.FileInfo]::new("/proc/$($process.Id)/exe").LinkTarget
            if (-not $exe) { continue }
            $exe = $exe -creplace ' \(deleted\)$', ''
            if ([IO.Path]::GetFileName($exe) -cin $names) {
                [PSCustomObject]@{
                    Id = $process.Id
                    ProcessName = [IO.Path]::GetFileName($exe)
                    CreationDate = $process.StartTime
                    ExecutablePath = $exe
                }
            }
        } catch [IO.IOException], [UnauthorizedAccessException], [InvalidOperationException] {
            continue
        }
    }
}

function Get-FrameworkGameProcesses {
    foreach ($process in @(Get-GameProcesses)) {
        try {
            $procDir = "/proc/$($process.Id)"
            $groups = [IO.File]::ReadAllText("$procDir/cgroup")
            $unit = [regex]::Match($groups, '(?m)/(arma-framework-[a-z0-9][a-z0-9_-]{0,63}@(server|hc(?:[1-9]|1[0-6]))\.service)$')
            if (-not $unit.Success) { continue }
            [PSCustomObject]@{
                ProcessId = $process.Id
                CreationDate = $process.CreationDate
                ExecutablePath = $process.ExecutablePath
                Unit = $unit.Groups[1].Value
                Headless = $unit.Groups[2].Value -ne 'server'
            }
        } catch [IO.IOException], [UnauthorizedAccessException], [InvalidOperationException] {
            # The process can exit during enumeration. The maintenance guard
            # independently checks all native game processes.
            continue
        }
    }
}

function Get-GameServiceName {
    param([string]$ProfileId, [ValidateRange(0,16)][int]$HeadlessIndex = 0)
    if ($ProfileId -cnotmatch '\A[a-z0-9][a-z0-9_-]{0,63}\z') { throw 'Invalid profile ID.' }
    $role = if ($HeadlessIndex) { "hc$HeadlessIndex" } else { 'server' }
    return "arma-framework-$ProfileId@$role.service"
}

function Get-RunningGameServices {
    $command = 'systemctl'
    $arguments = @('--user', 'show', '--no-pager', '--property=Id,ActiveState,SubState,MainPID',
        '--', 'arma-framework-*@*.service')
    if (-not $env:XDG_RUNTIME_DIR -and -not $env:DBUS_SESSION_BUS_ADDRESS) {
        # A non-interactive SSH session may lack the user bus environment.
        $uid = & id -u
        if ($LASTEXITCODE -ne 0 -or $uid -notmatch '\A[0-9]+\z') { throw 'Could not resolve the runtime user ID.' }
        $arguments = @("XDG_RUNTIME_DIR=/run/user/$uid", $command) + $arguments
        $command = 'env'
    }
    $lines = & $command @arguments
    if ($LASTEXITCODE -ne 0) { throw 'Could not query the systemd user services. Check the SSH account and its user bus.' }

    foreach ($block in (($lines -join "`n") -split '\n\n')) {
        $properties = @{}
        foreach ($line in ($block -split '\n')) {
            $key, $value = $line -split '=', 2
            if ($key) { $properties[$key] = $value }
        }
        if ($properties['ActiveState'] -cne 'active' -or $properties['SubState'] -cne 'running') { continue }
        $unit = [regex]::Match([string]$properties['Id'], '\Aarma-framework-(?<profile>[a-z0-9][a-z0-9_-]{0,63})@(?<role>server|hc(?:[1-9]|1[0-6]))\.service\z')
        if (-not $unit.Success) { continue }
        [PSCustomObject]@{
            ProfileId = $unit.Groups['profile'].Value
            ProcessId = [int]$properties['MainPID']
            Headless = $unit.Groups['role'].Value -ne 'server'
        }
    }
}

function Stop-GameService {
    param([string]$Unit)
    $loadState = & systemctl --user show --property=LoadState --value -- $Unit
    if ($loadState -eq 'not-found') { return }
    & systemctl --user stop -- $Unit
    if ($LASTEXITCODE -ne 0) { throw "Could not stop $Unit." }
}

function Start-DetachedProcess {
    param(
        [string]$FilePath,
        [string[]]$ArgumentList,
        [string]$WorkingDirectory,
        [string]$Unit,
        [string]$ProfileHome,
        [string]$ConsoleLog
    )
    $options = @('--user', '--collect', '--quiet', '--service-type=exec',
        '--expand-environment=no', "--unit=$Unit", "--description=Arma instance $Unit", "--working-directory=$WorkingDirectory",
        '--property=TimeoutStopSec=15s', '--property=UMask=0077',
        "--setenv=LD_LIBRARY_PATH=$WorkingDirectory")
    if ($ProfileHome) {
        $options += @("--setenv=HOME=$ProfileHome", "--setenv=XDG_DATA_HOME=$ProfileHome/.local/share")
    }
    if ($ConsoleLog) {
        $options += @("--property=StandardOutput=append:$ConsoleLog", '--property=StandardError=inherit')
    }
    & systemd-run @options -- $FilePath @ArgumentList
    if ($LASTEXITCODE -ne 0) { throw "Could not launch $Unit. Check the user systemd session and journal." }
    $mainPid = & systemctl --user show --property=MainPID --value -- $Unit
    if ($LASTEXITCODE -ne 0 -or $mainPid -notmatch '^[1-9][0-9]*$') {
        Stop-GameService $Unit
        throw "The process in $Unit exited during startup. Check the console log or journal."
    }
    return [int]$mainPid
}

function Get-ArmaProfileDirectory {
    param([string]$ProfileHome, [string]$Name)
    Join-Path $ProfileHome ".local/share/Arma 3 - Other Profiles/$Name"
}
