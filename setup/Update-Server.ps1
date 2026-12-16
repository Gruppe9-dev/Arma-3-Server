#Requires -Version 7.4
<#
.SYNOPSIS
    Updates the Arma 3 Dedicated Server via SteamCMD. Supports branch switching.

.DESCRIPTION
    Updates the Linux dedicated-server package (App ID 233780) from the
    public or profiling branch using the Steam account configured in .env.
    Stops running server processes before updating if -StopFirst is specified.

.PARAMETER Branch
    Target Steam branch. Valid values: "public" or "profiling".
    Omit to use SERVER_UPDATE_BRANCH from .env, then the branch recorded by the
    last successful framework update. Defaults to public when neither exists.

.PARAMETER StopFirst
    Stop any running arma3server processes before updating.

.PARAMETER Validate
    Pass the 'validate' flag to SteamCMD (verifies all files, slower but thorough).

.EXAMPLE
    ./Update-Server.ps1
    ./Update-Server.ps1 -Branch profiling
    ./Update-Server.ps1 -Branch public -StopFirst -Validate
#>

[CmdletBinding()]
param(
    [ValidateSet("public", "profiling")]
    [string]$Branch,

    [switch]$StopFirst,
    [switch]$Validate
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ---------------------------------------------------------------------------
# Load shared utilities and framework config
# ---------------------------------------------------------------------------
$ScriptRoot    = Split-Path -Parent $MyInvocation.MyCommand.Path
$FrameworkRoot = Split-Path -Parent $ScriptRoot
$CommonScript  = Join-Path $FrameworkRoot "scripts/Common.ps1"

if (-not (Test-Path $CommonScript)) {
    Write-Error "Common.ps1 not found at '$CommonScript'."
}
. $CommonScript

$Config = Get-FrameworkConfig

$maintenanceLock = Enter-FrameworkMaintenanceLock -Config $Config -Purpose "server-update"
if (-not $maintenanceLock) { throw 'Another framework operation is running.' }
try {
$branchMarkerPath = Join-Path $Config.ServerInstallPath ".arma3-server-branch"
$validBranches = @("public", "profiling")

if ($Branch) {
    $targetBranch = $Branch
} elseif (-not [string]::IsNullOrWhiteSpace($Config.ServerUpdateBranch)) {
    $targetBranch = $Config.ServerUpdateBranch.Trim().ToLowerInvariant()
    if ($targetBranch -notin $validBranches) {
        Write-Log "Invalid SERVER_UPDATE_BRANCH '$targetBranch' in .env." "Error"
        Write-Log "Select public or profiling for Ubuntu." "Error"
        exit 1
    }
    Write-Log "Branch loaded from .env: $targetBranch" "Info"
} elseif (Test-Path -LiteralPath $branchMarkerPath) {
    $targetBranch = (Get-Content -LiteralPath $branchMarkerPath -Raw).Trim()
    if ($targetBranch -notin $validBranches) {
        Write-Log "Invalid branch marker '$targetBranch' at '$branchMarkerPath'." "Error"
        Write-Log "Run again with -Branch public or -Branch profiling." "Error"
        exit 1
    }
    Write-Log "Branch loaded from marker: $targetBranch" "Info"
} else {
    $targetBranch = "public"
    Write-Log "No branch marker found. Defaulting to public; pass -Branch explicitly to switch." "Warning"
}

# ---------------------------------------------------------------------------
# Optional: stop running server processes
# ---------------------------------------------------------------------------
if ($StopFirst) {
    Write-Log "Stopping running Arma 3 server processes..." "Info"
    Get-FrameworkGameProcesses | Where-Object { (Split-Path -Leaf $_.ExecutablePath) -like 'arma3server*' } |
        Sort-Object Headless -Descending | ForEach-Object { Stop-GameService $_.Unit }
}

# ---------------------------------------------------------------------------
# Build SteamCMD arguments
# ---------------------------------------------------------------------------
Assert-ServersIdle
$steamCmdExe = Join-Path $Config.SteamCMDPath "steamcmd.sh"
if (-not (Test-Path $steamCmdExe)) {
    Write-Log "steamcmd.sh not found at '$steamCmdExe'." "Error"
    Write-Log "Run ./setup/Install-Framework.ps1 first." "Error"
    exit 1
}

# Both native server depots are published under the dedicated-server app.
$appId = 233780
$appUpdateCmd = "app_update $appId -beta $targetBranch"

Write-Log "Branch: $targetBranch" "Info"
Write-Log "Steam App ID: $appId" "Info"

$steamUser = $Config.SteamUsername
if ([string]::IsNullOrWhiteSpace($steamUser) -or $steamUser -eq "your_steam_username") {
    throw 'Set STEAM_USERNAME in .env to a Steam account that owns Arma 3.'
}
$steamPass = Read-SteamPassword -Username $steamUser -Config $Config

if ($Validate) {
    $appUpdateCmd += " validate"
    Write-Log "Validate: enabled" "Info"
}

# ---------------------------------------------------------------------------
# Run SteamCMD via script file (handles special chars in password safely)
# ---------------------------------------------------------------------------
Write-Log "Starting server update..." "Info"
Write-Log "Target: $($Config.ServerInstallPath)" "Info"

$steamCmdParams = @{
    SteamCMDExe      = $steamCmdExe
    Username         = $steamUser
    Password         = $steamPass
    PreLoginCommands = @('@ShutdownOnFailedCommand 1', '@NoPromptForPassword 1', "force_install_dir `"$($Config.ServerInstallPath)`"")
    Commands         = @($appUpdateCmd)
}

Assert-PathHasNoLinks $Config.ServerInstallPath
New-Item -ItemType Directory -Path $Config.ServerInstallPath -Force | Out-Null
$updateMarker = Join-Path $Config.ServerInstallPath '.framework-update-incomplete'
Assert-PathHasNoLinks $updateMarker
New-Item -ItemType File -Path $updateMarker -Force | Out-Null
$exitCode = Invoke-SteamCMD @steamCmdParams

if ($exitCode -ne 0) {
    Write-Log "SteamCMD exited with code $exitCode. Check output above." "Error"
    exit 1
}

$expectedBinaryName = if ($targetBranch -eq "profiling") {
    "arma3serverprofiling_x64"
} else {
    "arma3server_x64"
}
$expectedBinaryPath = Join-Path $Config.ServerInstallPath $expectedBinaryName

if (-not (Test-Path -LiteralPath $expectedBinaryPath)) {
    Write-Log "SteamCMD completed but expected binary is missing: $expectedBinaryPath" "Error"
    exit 1
}

Set-Content -LiteralPath $branchMarkerPath -Value $targetBranch -Encoding ASCII
Set-Content -LiteralPath (Join-Path $Config.ServerInstallPath "appid") -Value $appId -Encoding ASCII
# SteamCMD installs the tool app. The running game uses the Arma 3 Steam ID.
Set-Content -LiteralPath (Join-Path $Config.ServerInstallPath "steam_appid.txt") -Value 107410 -Encoding ASCII
Remove-Item -LiteralPath $updateMarker -Force

Write-Log "Server update complete." "Success"
Write-Log "Recorded installed branch: $targetBranch" "Info"

Write-Log "Installed binary: $expectedBinaryPath"

} finally { Exit-FrameworkMaintenanceLock -Lock $maintenanceLock -Config $Config }
