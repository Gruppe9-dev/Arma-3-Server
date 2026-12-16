# Shared-installation community hosting

Arma 3 instances on Ubuntu share the installed engine, Steam Workshop
deployments and the SteamCMD maintenance lock. Each community owns its
missions, configuration, saves, logs, ports and Discord permissions.

See [Ubuntu server setup and migration](ubuntu-hosting.md) for directory
ownership, the runtime account and migration from Windows.

## Instance layout

| Directory | Contents |
| --- | --- |
| Framework `profiles/<id>/` | Operator-owned `profile.json`, approved presets and legacy source files |
| Instance `files/mpmissions/` | Editable mission PBOs |
| Instance `files/profile/` | Editable `server.cfg`, `basic.cfg`, named difficulty profile and `userconfig` |
| Instance `runtime/game/` | Working directory, relative links to shared data, deployed missions, keys, native executable and libraries |
| Instance `runtime/config/` | Active snapshots of server configuration |
| Instance `runtime/profiles/` | Runtime home, saves, console and rotated logs |
| Framework `.state/<id>/` | Selected preset and last launched PID |

Each isolated runtime uses symbolic links for common game and mod directories.
The game process only sees deployed mission and configuration snapshots.
Each server and headless client uses its own systemd service. The framework
selects those services and verifies the executable before stopping a profile.
UDP port conflicts and shared maintenance checks apply to ordinary host and
Discord commands. A saved PID is informational.

## Provision a community

Run the scripts from the checkout as the Ubuntu service account.

```bash
pwsh -NoProfile -File setup/New-Instance.ps1 -Profile friend -Port 2402
pwsh -NoProfile -File mods/Sync-Mods.ps1 -Profile friend
pwsh -NoProfile -File scripts/Start-Server.ps1 -Profile friend
pwsh -NoProfile -File scripts/Get-ServerStatus.ps1 -Profile friend
```

Review the generated game/server passwords and mission configuration before
starting. Open this profile's UDP port block after confirming it does not
overlap any existing profile. To migrate a legacy installation, follow the
[Windows data migration](ubuntu-hosting.md#migrate-data-from-windows).

## Restrict SFTP

Use a distinct key-only account and a root-owned OpenSSH chroot for each
community. Bind mount only the intended instance data. In this example the
profile ID is `friend`, the runtime user is `arma`, and the account for
mission uploads is `friend_sftp`. Run the following as a host administrator
after provisioning the game instance. Use the user's verified public key.

```bash
sudo adduser --disabled-password --gecos "" --shell /usr/sbin/nologin friend_sftp
sudo install -d -m 0755 -o root -g root /srv/arma-sftp/friend/{mpmissions,profile}
sudo install -d -m 0755 -o root -g root /etc/ssh/arma-keys
sudo install -m 0644 -o root -g root /path/to/friend_sftp.pub /etc/ssh/arma-keys/friend_sftp
sudo setfacl -R -m u:friend_sftp:rwX /srv/arma/instances/friend/files/{mpmissions,profile}
sudo find /srv/arma/instances/friend/files/mpmissions /srv/arma/instances/friend/files/profile \
    -type d -exec setfacl -m d:u:friend_sftp:rwx,d:u:arma:rwx {} +
```

Add the mounts to `/etc/fstab` and mount them. The destination directories and
all ancestors of the chroot must be owned by root and writable only by root.

```fstab
/srv/arma/instances/friend/files/mpmissions /srv/arma-sftp/friend/mpmissions none bind,nodev,nosuid,noexec 0 0
/srv/arma/instances/friend/files/profile /srv/arma-sftp/friend/profile none bind,nodev,nosuid,noexec 0 0
```

```bash
sudo mount /srv/arma-sftp/friend/mpmissions
sudo mount /srv/arma-sftp/friend/profile
```

To expose runtime files for inspection, optionally add a read-only bind mount
of that instance's `runtime/profiles` and grant the same account read and
traverse ACLs on the mounted tree. Review the content first because the engine
can include server configuration details in its logs.

Append this block to the end of `/etc/ssh/sshd_config`, after the global
settings. Keep specific matches before any broader match that could set the
same options. Validate the effective account configuration before reloading.

```sshconfig
Match User friend_sftp
    ChrootDirectory /srv/arma-sftp/friend
    ForceCommand internal-sftp -d / -u 0007 -P symlink,hardlink
    AuthorizedKeysFile /etc/ssh/arma-keys/%u
    AuthenticationMethods publickey
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    DisableForwarding yes
    PermitTTY no
```

```bash
sudo sshd -t
sudo sshd -T -C user=friend_sftp,host=localhost,addr=127.0.0.1
sudo systemctl reload ssh
```

Upload each PBO to a temporary name such as `example.altis.pbo.part` and
rename it to the final name after transfer. Use the same pattern for config
edits before restarting the instance. Test that the account can write only
inside its intended upload mounts and that SSH commands, link creation and
cross-community access are denied.

## Connect both Discord guilds

Copy `config/access.example.json` to `config/access.json` and replace **all**
placeholder IDs. The example deliberately fails validation until completed.
Use Discord Developer Mode to copy guild, role and user IDs. Then set:

```dotenv
BOT_ACCESS_CONFIG=/app/config/access.json
```

Install the same bot application in both guilds. Keep the bot token on your own
host. Each guild's `profiles` object binds only its own instances; profile IDs
are lowercase and must match the framework folders. Operators and owners may run
shared engine maintenance in configured guilds; published instance status remains guild-bound.
Operators can start, stop, restart, select prepared presets, import Launcher HTML
presets, sync/update mods for their assigned instances and view status. This uses
the existing `operator_role_ids` / `operator_user_ids` grants. Imports require the
stopped instance's `default` preset and preserve host-controlled metadata.
`sync_after:true` is available to operators. `_all` for sync/update expands to the
operator's authorized instances in the current guild; owners can still target all
host profiles. Any instance operator in a configured guild may run `/server update`
and use all Arsenal commands for Arsenal profiles explicitly configured in that
guild. Shared-file operations still require the applicable host idle checks/locks.
Viewers can list/view only. Discord's Administrator permission is not an implicit
grant. Roles are fetched again before a queued operation executes.

An empty `BOT_ACCESS_CONFIG` preserves the previous single-guild admin role/user
configuration, strictly scoped to `DISCORD_GUILD_ID`. A missing or invalid
configured policy aborts startup instead of falling back. Policy changes require
a bot restart. Provision instance data and access rules before deploying:

```bash
docker compose up -d --build
```

Do not run this deployment command in a development checkout expecting it to
update the dedicated host. This source change does not modify live services.

## Prepared presets and commands

Add optional `Presets` to the owner-controlled `profile.json`. A named preset can
override `Mods`, `ServerMods`, `WorkshopIds`, `HeadlessClientCount`, `FPSLimit`
and `EnableAutoInit`; omitted fields inherit the base profile. `default` means
the base profile and is reserved. Example:

```json
"Presets": {
  "training": {
    "Mods": ["@CBA_A3"],
    "ServerMods": [],
    "WorkshopIds": [{"Id": "450814997", "FolderName": "@CBA_A3"}],
    "HeadlessClientCount": 0
  }
}
```

| Command | Scope |
| --- | --- |
| `/server list` | List only assigned instances |
| `/server status profile` | Instance CPU/RAM, process state, A2S and RPT fallback |
| `/server panel channel profiles` | Operators: fixed stats/buttons for assigned instances, in channels where they can post |
| `/server start profile` | Validate, deploy snapshots, start server and HCs |
| `/server stop profile` | Terminate only verified instance processes |
| `/server restart profile` | Stop/start; ends the active game session |
| `/server preset profile preset` | Select an approved preset while stopped |
| `/server update [branch]` | Operators: shared Arma update, idle-only; optional Public or Profiling branch |
| `/mods import-preset` | Operators: assigned instances, including `sync_after` |
| `/mods sync`, `/mods update` | Operators: assigned instances; `_all` expands to authorized profiles |

For example, `/server update branch:public` installs the public branch, and
`/server update branch:profiling` installs the profiling branch. This changes the
shared installation used by every instance, so all servers and headless clients
must be stopped. Each profile's `Branch` must match before that instance starts.
The command does not rewrite profiles or `SERVER_UPDATE_BRANCH` in the host
`.env`. Without `branch`, updates use `SERVER_UPDATE_BRANCH`, then the installed
branch marker, then `public`. Align the configured default as well if subsequent
automatic or unspecified updates should stay on the selected branch.

Stop/restart currently terminate game processes; persistent missions should save
first. They do not implement mission-specific graceful save/RCon shutdown.
Mod update with `restart_server` refuses if any other instance is active.
Manual sync/force sync and server updates use the same idle checks and lock as
automatic maintenance. Auto-update remains opt-in and waits for all instances.
Each maintenance phase acquires its own lock and checks idleness again.

The bot serializes jobs and persists their audit trail and status-panel IDs in
`bot/data/jobs.sqlite3`. Host locks also protect against another bot or CLI.
Panels recover after bot restart. Interrupted/unknown jobs are never blindly
replayed; check host status before retrying. Regular status messages survive
Discord's interaction-token lifetime. Grant the bot View Channel, Send Messages,
Embed Links and Read Message History in the intended management channels.

## Enable and diagnose automatic updates

After rollout acceptance, explicitly enable scheduling in the **production**
`.env`. Leaving the rollout value `false` disables both game and mod schedules:

```dotenv
BOT_AUTO_UPDATE_ENABLED=true
BOT_AUTO_UPDATE_INTERVAL_MINUTES=60
```

Recreate the bot to load the settings and then inspect its effective configuration:

```bash
docker compose up -d --force-recreate arma-bot
docker compose exec -T arma-bot python -c "import config; print('enabled=', config.AUTO_UPDATE_ENABLED, 'interval_minutes=', config.AUTO_UPDATE_INTERVAL_MINUTES, 'scripts_path=', config.SCRIPTS_PATH)"
docker compose logs --since 72h --tail 250 arma-bot
```

The log must announce that automatic updates are enabled and show periodic update
attempts. A stopped game server does not imply a completed update: leftover HCs,
an active maintenance operation, missing unattended Steam credentials or a failed
server update can prevent Workshop updates. The engine phase runs first; if it
fails, the Workshop phase is not attempted in that cycle.

`AUTO_UPDATE_RESULT=complete` confirms both host phases returned successfully.
`skipped_active` and `skipped_locked` mean no updates were applied, and `failed`
requires inspecting the preceding error. The bot records skips separately from
completed jobs. A transport timeout leaves the host outcome uncertain.

For a read-only Workshop comparison on the dedicated host:

```bash
pwsh -NoProfile -File mods/Sync-Mods.ps1 -Profile _all -Update -CheckOnly
```

This checks selected Workshop metadata; it does not download updates. Check
`mods/update-exclusions.json` if a specific mod is intentionally pinned. Do not
delete lock files or terminate unknown processes to bypass the idle checks.

## Validation and rollout acceptance

- Test on a staging profile with a separate UDP port block. Verify a client join,
  the expected loaded mission, approved mods and HC slots.
- Verify that the two guilds can see and control only their assigned profiles.
  Check the persistent status panel after restarting the bot.
- Upload a mission as the restricted SFTP account and verify that the PBO
  appears after restart. Check that the other instance still serves its own missions.
- Stop and restart only one profile while the other is running. Check each
  instance's ports, PIDs and persisted saves.
- Run a Workshop metadata check while active, then run a deployment after all
  Arma 3 processes stop. Confirm the summary and the next game launch.
