# Ubuntu server setup and migration

The host runs the native x86-64 Arma 3 and Reforger executables. PowerShell 7
handles the framework scripts. The Discord bot runs in Docker and reaches the
host through OpenSSH. Ubuntu 24.04 LTS provides the systemd version used by
the framework.

## Prepare the host

Install [PowerShell 7.4 or newer](https://learn.microsoft.com/en-us/powershell/scripting/install/install-ubuntu),
Docker with the Compose plugin, and the SteamCMD and Arma 3 runtime packages.
Run the following as a host administrator.

```bash
sudo apt update
sudo apt install openssh-server acl ca-certificates curl lib32gcc-s1 lib32stdc++6 libavahi-client3 locales
sudo locale-gen en_US.UTF-8
sudo adduser --disabled-password --gecos "" arma
sudo loginctl enable-linger arma
sudo install -d -m 0755 /srv/arma
sudo install -d -m 0700 -o arma -g arma /srv/arma/{arma3,reforger,steamcmd,workshop,instances}
```

The [Arma 3 Linux dedicated server](https://community.bistudio.com/wiki/Arma_3:_Prof-Branch_Change_Log_v2.20)
uses the Avahi client library. Ubuntu's `libavahi-client3` package also installs
`libavahi-common3`.

Check out the repository at `/srv/arma/framework` and keep its executable
code, Compose files and parent directory administrator-owned. Copy
`.env.example` to an administrator-owned `.env` readable by the `arma` group
(mode `0640`). Edit the absolute paths and bot configuration for this host.
Give the runtime account write access to its framework data directories.

```bash
cd /srv/arma/framework
sudo chown root:arma .env
sudo chmod 0640 .env
sudo install -d -m 0700 -o arma -g arma .state presets
sudo chgrp arma profiles
sudo chmod 0775 profiles
```

Run game setup, updates and lifecycle commands as `arma`. Use a normal SSH
session for that account so OpenSSH/PAM supplies the systemd user bus. Check
it with `systemctl --user show-environment`. An administrator can also run
one-off commands with
`sudo -u arma env XDG_RUNTIME_DIR="/run/user/$(id -u arma)"`.

```bash
cd /srv/arma/framework
pwsh -NoProfile -File setup/Install-Framework.ps1
pwsh -NoProfile -File setup/New-Instance.ps1 -Profile main -Port 2302
# Set passwords and review server.cfg under instances/main/files/profile first.
pwsh -NoProfile -File mods/Sync-Mods.ps1 -Profile main
pwsh -NoProfile -File scripts/Start-Server.ps1 -Profile main -NoHC
pwsh -NoProfile -File scripts/Get-ServerStatus.ps1 -Profile main
```

For Arma 3, set `STEAM_USERNAME` to an account that owns the game. Steam can
return `No subscription` for anonymous downloads of App ID 233780. Public and
Profiling have native server depots in that app. Switch any migrated
`development` profile to one of those branches before starting it on Ubuntu.
Run SteamCMD interactively under the same runtime account for Steam Guard
before relying on unattended jobs. See the [Arma 3 server depots](https://steamdb.info/app/233780/depots/).

For a Reforger-only host, pass `-SkipServer` to the framework installer and
follow the [Reforger setup](reforger-hosting.md).

## Migrate data from Windows

Stop the source instances and take a backup of their local data before the
copy. The Windows Git branch contains repository files. Store backups of
local configuration, saves and credentials separately.

| Windows source | Ubuntu destination |
| --- | --- |
| Local `profiles/<id>/profile.json`, any Reforger `server.json`, and the other operator-owned profile files | `/srv/arma/framework/profiles/<id>/` |
| Arma 3 instance `files/profile` and `files/mpmissions` | `/srv/arma/instances/<id>/files/` with the same subdirectories |
| Arma 3 instance `runtime/profiles/Users/<id>/` | `/srv/arma/instances/<id>/runtime/profiles/.local/share/Arma 3 - Other Profiles/<id>/` |
| Reforger instance `runtime/reforger/` | `/srv/arma/instances/<id>/runtime/reforger/` |
| Preset source files and each `.state/<id>/preset.json` | The corresponding framework `presets/` and `.state/<id>/` directories |
| `config/access.json` and the stopped bot's `bot/data/` | The corresponding framework directories |

Set migrated mutable data ownership to the `arma` account and restrict read
access to configuration with passwords. Recreate `.env` from the Ubuntu
example and use a host key pinned from the Ubuntu server. For a legacy
non-isolated Arma 3 profile, copy its operator-owned files and `Users/<id>`,
then run `setup/New-Instance.ps1 -Profile <id> -MigrateExisting`. Put its
custom mission PBOs in the new instance's `files/mpmissions/`.

Install the engine and Workshop deployments on Ubuntu. Linux uses native
`.so` extensions. Check server-side mods and any mission dependencies that
previously used Windows DLLs. Workshop deployment lowercases filenames and
rejects case collisions.
Use lowercase folder names for manual mod deployments and match case in
mission paths and configuration.

## Connect the Discord bot

Generate and pin keys on the Ubuntu host. Run these commands from the framework
directory as an administrator. The key prefix disables SSH forwarding and PTY
allocation for the bot. Restrict its SSH reachability to the bot network or
host at the firewall.

```bash
sudo pwsh -NoProfile -File bot/setup-ssh-key.ps1
sudo pwsh -NoProfile -File setup/Export-SshHostKey.ps1
sudo install -d -m 0700 -o arma -g arma /home/arma/.ssh
printf 'restrict %s\n' "$(cat bot/ssh_key.pub)" | sudo tee -a /home/arma/.ssh/authorized_keys >/dev/null
sudo chown arma:arma /home/arma/.ssh/authorized_keys
sudo chmod 0600 /home/arma/.ssh/authorized_keys
sudo setfacl -m u:10001:r bot/ssh_key
sudo chmod 0755 bot/ssh
sudo chmod 0644 bot/ssh/known_hosts
sudo docker compose up -d --build
```

Use the effective `BOT_SSH_HOST` and `BOT_SSH_PORT` when exporting the host
key. Compose uses `host.docker.internal` for the local bridge gateway. Copy
`config/access.example.json` to `config/access.json` and set
`BOT_ACCESS_CONFIG=/app/config/access.json` for multi-guild access.
Check the [Arsenal override](discord-arsenal.md#docker-startup) if enabled.

Set `BOT_SSH_USER=arma` so Discord can query the user manager that owns the
game services. For each profile, `arma-framework-<profile>@server.service`
must be active and running for Discord to show the server as running.
Arma 3 headless services have their own count. Player count and map depend
on the profile's UDP A2S query port.

## Check a migrated instance

Arma 3 reserves the UDP block from the profile's port through port + 4.
Reforger has separate game and A2S UDP ports. Allow the game traffic and
grant the bot access to the relevant query endpoint. Verify the executable,
the query and an actual client join. Test a controlled restart with a saved
mission to verify that the migrated save is visible and survives the restart.

```bash
systemctl --user status arma-framework-main@server.service
journalctl --user-unit arma-framework-main@server.service --since today
```

Arma 3 engine output is written to `arma3server-console.rpt` under the runtime
profile directory. Reforger also writes logs under its runtime profile.
Transient game services survive SSH disconnects. Start the intended profiles
again after a host reboot.
