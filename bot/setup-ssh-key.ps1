#Requires -Version 7.4
<# .SYNOPSIS
Generate the Discord bot's SSH client key on the Ubuntu host.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$key = Join-Path $PSScriptRoot 'ssh_key'
if (Test-Path -LiteralPath $key -PathType Leaf) {
    if (-not (Test-Path -LiteralPath "$key.pub" -PathType Leaf)) {
        $publicKey = & ssh-keygen -y -f $key
        if ($LASTEXITCODE -ne 0) { throw 'Could not derive the bot public key.' }
        Set-Content -LiteralPath "$key.pub" -Value $publicKey -Encoding ASCII
    }
    Write-Output "Using the existing bot key at $key."
    return
}
& ssh-keygen -q -t ed25519 -C 'arma-discord-bot' -N '' -f $key
if ($LASTEXITCODE -ne 0) { throw 'Could not generate the bot SSH key.' }
Write-Output "Created $key and $key.pub."
