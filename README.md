# Arma Server Framework

PowerShell server management for Arma 3 and Arma Reforger on Windows, with a Discord bot that
executes host operations over SSH.

Multiple communities can share **one Arma installation and one mod inventory**.
Each assigned instance has separate missions, configuration, saves, logs, ports
and Discord permissions. One bot application can serve both Discord guilds.

For provisioning, migration, restricted SFTP and the Discord access template,
start with [Shared-installation community hosting](docs/multi-community-hosting.md).
Existing profiles remain in legacy mode until explicitly migrated. The new
runtime layout requires acceptance testing with your installed Arma build before
production access is granted.

The sections below cover Arma 3. See [Reforger hosting](docs/reforger-hosting.md)
for Reforger installations, profiles, Workshop mods and Discord controls.

## Requirements

- Windows with PowerShell 5.1 or newer and NTFS for isolated instance data.
- A Steam account owning Arma 3 for Workshop downloads and the profiling branch.
- A distinct five-port UDP block for each instance, allowed by the host firewall.
- For the bot: a Linux container runtime, network access to the Windows host's
  OpenSSH server, a bot SSH key and a verified host key file.

## Host setup

Copy `.env.example` to `.env` and adjust paths and credentials. Keep game data,
instance data and Workshop staging outside version control.

```powershell
Copy-Item .env.example .env
notepad .env
```

Example host settings:

```dotenv
SERVER_INSTALL_PATH=D:\Arma3Server
SERVER_UPDATE_BRANCH=public
STEAMCMD_PATH=D:\SteamCMD
WORKSHOP_STAGING_PATH=D:\Arma3Workshop
INSTANCE_DATA_PATH=D:\Arma3Instances
MAX_RUNNING_INSTANCES=2
MAX_TOTAL_HEADLESS_CLIENTS=4
STEAM_USERNAME=your_steam_username
```

Install and update the shared engine:

```powershell
.\setup\Install-Framework.ps1
.\setup\Update-Server.ps1
.\setup\Update-Server.ps1 -Branch profiling
```

Public installs use App ID 233780 anonymously. Profiling uses App ID 107410 with
the configured Steam account. Updates record `.arma3-server-branch` in the shared
installation. All instances must match that installed branch; changing a profile
does not create another installation. Shared updates require all Arma servers
and headless clients to be stopped.

Provision an instance after configuring the host paths:

```powershell
.\setup\New-Instance.ps1 -Profile friend -Port 2402 -BotUser arma_bot
.\mods\Sync-Mods.ps1 -Profile friend
.\scripts\Start-Server.ps1 -Profile friend
.\scripts\Get-ServerStatus.ps1 -Profile friend
.\scripts\Stop-Server.ps1 -Profile friend
```

Create the bot account first or omit `-BotUser` for initial local administration.
Review the generated server passwords, mods and settings before starting.
Provisioning does not open firewall ports or grant Discord access.

## Profiles and presets

Trusted control metadata is stored in `profiles/<id>/profile.json`. SFTP users
can edit their instance's `files/mpmissions` and `files/profile` directories and
read its `runtime/profiles` tree, including logs and saves.
Uploaded missions and configuration become active on the next start/restart.
Large game data is linked and mods are loaded from the shared inventory.

| Setting | Purpose |
| --- | --- |
| `Isolated` | Use private runtime data; set by `New-Instance.ps1` |
| `Port` | Game port; reserves `Port` through `Port+4` at startup preflight |
| `Branch` | Must match the shared installation |
| `Mods`, `ServerMods` | Approved shared mod folders |
| `WorkshopIds` | Workshop IDs and their canonical `@FolderName` |
| `HeadlessClientCount` | Approved HC count; also subject to the host limit |
| `FPSLimit`, `EnableAutoInit` | Supported startup options |
| `Presets` | Owner-prepared mod/settings selections for operators |
| `ExtraArgs` | Legacy only; isolated instances reject arbitrary arguments |

`MaxPlayers` is descriptive metadata; set the actual limit in `server.cfg`.
Headless clients connect to their own server on loopback with the selected mods.
The mission must provide playable headless-client slots and transfer AI work.

The [hosting guide](docs/multi-community-hosting.md#prepared-presets-and-commands)
includes the preset schema and migration procedure. `default` selects the base
profile; named presets can only be changed while that instance is stopped.

## Workshop management

```powershell
# Download missing mods for a profile and all its prepared presets
.\mods\Sync-Mods.ps1 -Profile friend

# Check metadata without deploying files
.\mods\Sync-Mods.ps1 -Profile _all -Update -CheckOnly

# Update every profile's shared mods while all instances are stopped
.\mods\Sync-Mods.ps1 -Profile _all -Update

# Stop/update/restart one profile, provided no other instance is active
.\mods\Sync-Mods.ps1 -Profile friend -Update -RestartServer
```

The first update establishes a deployment baseline. Later updates compare
Workshop timestamps and skip unchanged items. Mod replacement uses a temporary
folder and restores the previous folder on deployment failure. Updates cannot
replace shared files during another instance's session. Every Workshop ID must
use the same folder across profiles and presets; conflicting mappings are
rejected before downloading.

Pin Workshop items in `mods/update-exclusions.json`:

```json
{
  "WorkshopIds": [
    {"Id": "1234567890", "Reason": "Pinned for mission compatibility"}
  ]
}
```

Exclusions apply to update mode, including automatic updates. Normal and forced
syncs do not honor these update exclusions.

Export an HTML preset from Arma 3 Launcher and import it as the owner:

```powershell
.\mods\Import-Preset.ps1 -PresetFile "presets\MyPreset.html" -Profile friend -WhatIf
.\mods\Import-Preset.ps1 -PresetFile "presets\MyPreset.html" -Profile friend
.\mods\Import-Preset.ps1 -PresetFile "presets\MyPreset.html" -Profile friend -Merge -SyncAfter
```

Imports preserve isolation and prepared-preset metadata. Existing shared folder
names are reused. Stop the target instance and select its `default` preset before
importing. Server-only mods remain owner-managed; imports do not force Gruppe 9
extensions into another community's profile.

Discord operators configured in `operator_role_ids` or `operator_user_ids` may use
all bot commands. Instance controls, `/mods import-preset`, `/mods sync`,
`/mods update`, and `sync_after:true` apply to their assigned guild/instance.
For operators, `_all` in sync/update expands to their authorized instances in the
current guild; owners retain the existing host-wide `_all` operation. Any instance
operator in an allowed guild may run `/server update` for the shared installation
and use all Arsenal commands for Arsenal profiles configured in that guild.
Viewer roles remain read-only. Queued jobs and Arsenal mutations/publications
recheck current membership and roles before execution. No new access-policy fields
are needed.

## Discord bot

In an administrator PowerShell on the dedicated host, prepare the bot account
and pin the host's SSH key:

```powershell
.\bot\setup-ssh-key.ps1
.\setup\Export-SshHostKey.ps1
```

For an existing bot account, run `setup/Grant-BotCimAccess.ps1 -BotUser arma_bot`
as administrator to grant process/UDP namespace reads and Remote Enable for SSH
network logons. Rerun the updated script if you previously granted only local reads. This is included
in new SSH setups; see [permission details](docs/multi-community-hosting.md).

Set `DISCORD_BOT_TOKEN`, `BOT_SSH_USER`, `BOT_SCRIPTS_PATH` and the SSH/query
endpoints in `.env`. For multiple guilds, copy
[`config/access.example.json`](config/access.example.json) to `config/access.json`,
replace every placeholder ID and set `BOT_ACCESS_CONFIG=/app/config/access.json`.
Invite the same application to both Discords. Roles and instance access are
assigned independently for each guild.

With `BOT_ACCESS_CONFIG` empty, the single-guild configuration uses
`DISCORD_GUILD_ID`, `DISCORD_ADMIN_ROLE_IDS` and `DISCORD_ADMIN_USER_IDS`.
A configured but invalid access policy prevents startup.

After host provisioning and permission checks:

```powershell
docker compose up -d --build
docker compose logs -f arma-bot
```

When `BOT_ARSENAL_ENABLED=true`, every `up`/rebuild invocation must include the
Arsenal override so Compose retains the publisher-token mount and private network:

```powershell
docker compose -f docker-compose.yml -f docker-compose.arsenal.yml up -d --build arma-bot
```

Using only the base file recreates the bot without those mounts, causing Arsenal
startup to fail. See [Arsenal startup troubleshooting](docs/discord-arsenal.md#docker-startup).

| Command | Access and behavior |
| --- | --- |
| `/server list` | List assigned instances |
| `/server status profile` | Instance CPU/RAM, uptime, HC count and A2S status |
| `/server panel channel profiles` | Create/move persistent controls; comma-separated instance IDs |
| `/server start profile` | Start an assigned instance |
| `/server stop profile` | Stop only that instance's verified processes |
| `/server restart profile` | Stop and start that instance |
| `/server preset profile preset` | Select an approved preset while stopped |
| `/server update [branch]` | Operators: update the idle shared engine; optionally select Public, Profiling or Development |
| `/mods import-preset` | Operators: import for assigned instances, including `sync_after` |
| `/mods sync`, `/mods update` | Operators: assigned instances; `_all` expands to authorized instances |
| `/arsenal status`, `/arsenal diff` | View the active SD60 revision and draft |
| `/arsenal items ...`, `/arsenal kits ...` | Operators or editors: build a validated persistent draft |
| `/arsenal discard` | Operators or editors: discard an unpublished draft |
| `/arsenal publish` | Operators or publishers: confirm a new immutable revision |

Operators manage the shared engine/mod files through these bounded commands;
updates can affect all instances using the same content. Deployment remains
subject to host-side idle checks and maintenance locks. Operators cannot modify
arbitrary host paths/startup arguments or access another guild's instances.

Use `/server update branch:public` or `/server update branch:profiling` to switch
the shared installation. All instances and headless clients must be stopped.
Omitting `branch` keeps the existing selection order: `SERVER_UPDATE_BRANCH` in
the host `.env`, then the installed branch marker, then `public`. An explicit
choice applies to that update only; it does not edit `.env` or any profile.
Set each profile's `Branch` to the installed branch before starting it. To keep
future automatic or unspecified updates on that branch, also align
`SERVER_UPDATE_BRANCH` when it is configured.

Status panels and operation history are persisted
in `bot/data/jobs.sqlite3`. Jobs are serialized and permissions are checked again
before execution. Interrupted jobs are recorded without automatic replay.
Slash-command operations use one public embed, updated from queued to running to
their final outcome. Panel-button operations use a private response instead;
raw host output stays in private logs. Status panels show players, map,
RPT mission, uptime, CPU/RAM, PID, processes/HCs, preset and port. A running process
with an unavailable game query is shown separately from an offline server.
Confirmed offline panels stop polling. Without fixed controls, start/restart
creates a new status panel in the invoking channel and stops updating the previous
one. With fixed controls, it refreshes the existing control panel. Manual `/server status`
can resume an existing panel after an out-of-band start. A bot restart checks
persisted panels once and keeps polling only while running or status is unknown.
Mod job embeds include aggregate counts: available updates for check-only,
successful deployments for sync/update, current/already installed mods, failures,
exclusions, and items not processed after an early abort. These counters require
the updated host-side `mods/Sync-Mods.ps1` as well as the updated bot.

### Persistent server controls

```text
/server panel channel:#server-control profiles:main,60th
```

This creates one card per instance, with **Start**, **Stop**, and **Refresh** buttons
and the existing live stats. Only instances assigned to this Discord guild can be
published. Creation requires operator access to every selected instance and
View Channel plus Send Messages in the target channel. The bot needs
View Channel, Send Messages, and Embed Links there. Keep channel visibility scoped
to the community that should see the published stats.

Each click checks instance access; viewers can refresh, while operators can start
and stop. Roles are fetched again before host execution. Stop ends the current game
session. Repeating the command reuses the message in the same channel or moves it
to the new channel and retires the previous controls. There is one fixed panel per
instance per guild. Use a dedicated channel to keep these cards easy to find.

Message IDs and channel/profile mappings are stored in `bot/data/jobs.sqlite3`.
The existing `./bot/data:/app/data` mount preserves them during
`docker compose up -d --build arma-bot`. With Arsenal enabled, use both Compose
files as shown above. Keep that host directory when deploying; the same bot
account registers the saved buttons and refreshes the original messages
on startup. Interrupted operations are not replayed. A deleted Discord message can
be recreated with `/server panel`; temporary permission loss retains its database
record and retries. Offline cards pause polling; Start, Refresh, `/server status`,
or a bot restart trigger another check. Starts performed outside the bot require
Refresh or `/server status` to resume live updates.

Panels for the same instance share an in-flight host/A2S read and a five-second
snapshot cache. Refreshes after host actions invalidate the cache. SSH handshakes
are serialized across status, maintenance, and uploads, with at most two retries
for transient connection-setup failures. Established commands run independently;
a lost mutating command is never automatically replayed. Read-only status queries
may retry one transport failure within their overall 30-second timeout.

When a refresh fails, panels keep the last confirmed stats with the original
timestamp and an orange **Status refresh delayed** warning. These values are
explicitly historical; a failure is not evidence that Arma stopped. Start/Stop
buttons are disabled while the current status is unknown, and Refresh remains
available. A cold start without a successful snapshot still shows **Status
unavailable**. Successful queries restore the normal panel automatically. SSH
diagnostics distinguish connection-setup failures from command-execution losses.

Automatic updates are disabled by default. Set `BOT_AUTO_UPDATE_ENABLED=true`
only when unattended Steam credentials and a maintenance policy are ready.
The updater waits for an idle host, updates `SERVER_UPDATE_BRANCH`, then Workshop
content. Each phase reacquires the shared lock and checks idleness. See
`.env.example` for intervals and timeouts.
Unavailable Workshop items remain update failures unless explicitly excluded by
the owner. Other eligible mods are still processed; an incomplete run never
reports that everything is current. Bot log summaries prioritize diagnostics
and suppress repetitive `Current:` lines.

### SD60 Arsenal publishing

Arsenal publishing is disabled by default. It uses the optional
`docker-compose.arsenal.yml` override, a dedicated file-mounted token, and the
private `sd60-arsenal-admin` Docker network. The bot never receives a PostgreSQL
password or the Arma read token. Configure guild-scoped `arsenal_profiles`, then
follow [SD60 Arsenal Discord workflow](docs/discord-arsenal.md).

## SFTP and operations

Use [`setup/Configure-InstanceSFTP.ps1`](setup/Configure-InstanceSFTP.ps1) for new
instance SFTP accounts, using `-PublicKeyFile` or `-UsePassword` (hidden password
prompt). Provision one instance SFTP account per instance, because the installer
replaces its directory ACLs. Pass `-GlobalSftpUsers main_sftp` to retain access for
an existing global SFTP account. Use `-ResumeExisting` to finish a failed setup
whose framework-created account remains disabled; its password is retained.
For an already configured account, use `-UpdateExisting` instead of authentication
parameters to retain its credentials and enable the instance-root layout:

```powershell
.\setup\Configure-InstanceSFTP.ps1 -Profile 60th -SftpUser sftp_60th -BotUser arma_bot -UpdateExisting -GlobalSftpUsers main_sftp
```

Reconnect SFTP afterward. Upload paths are now `/files/mpmissions` and
`/files/profile`; `/runtime/profiles` is read-only. New accounts use this layout
automatically. The update restarts SSH and does not rebuild the bot container.
The older `Configure-SFTP.ps1` targets
the shared legacy mission folder and is unsuitable for community separation.
The [hosting guide](docs/multi-community-hosting.md#restrict-sftp) explains keys,
permissions, backups and acceptance checks.

Stop/restart terminate the game processes. Save persistent missions first;
mission-specific graceful shutdown is not implemented. Process-count limits
do not impose hard CPU/RAM/disk quotas. Shared mods, engine branches and trusted
mission scripting still require coordination by the hardware owner.

## Validation

Install `bot/requirements.txt` into a local virtual environment, then run:

```powershell
python -B -m unittest discover -s tests -v
powershell -NoProfile -File tests\Test-Instances.ps1
powershell -NoProfile -File tests\Test-SharedRuntime.ps1
powershell -NoProfile -File tests\Test-Reforger.ps1
powershell -NoProfile -File tests\Test-InstanceSFTP.ps1
```

These checks use mocks and temporary filesystem fixtures. They do not launch
Arma, SteamCMD, Discord or SFTP services. Real host acceptance remains a separate
step; the [rollout checklist](docs/multi-community-hosting.md#validation-and-rollout-acceptance)
covers concurrent sessions, access isolation and persistent saves.
