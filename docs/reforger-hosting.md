# Arma Reforger hosting

The framework can run Reforger and Arma 3 side by side on one Ubuntu host.
They use separate game installations and mod stores. Each Reforger instance
keeps its runtime profile, saves, Workshop cache and logs under
`INSTANCE_DATA_PATH/<profile>/runtime/reforger`. The two games share the host's
`MAX_RUNNING_INSTANCES` limit and use the same Discord profile access policy.

## Install and create an instance

Set `REFORGER_INSTALL_PATH` in the host's `.env` to an independent local
directory, for example `/srv/arma/reforger`. Use the existing
`STEAMCMD_PATH`. The installation uses anonymous SteamCMD login for stable
Dedicated Server app `1874900`.

```bash
pwsh -NoProfile -File setup/Update-ReforgerServer.ps1
pwsh -NoProfile -File setup/New-ReforgerInstance.ps1 -Profile reforger-test -Port 2001 -QueryPort 17777
```

Edit `profiles/reforger-test/server.json` on the host to set the server name,
gameplay settings and `game.scenarioId`. The test template uses Conflict on
Everon and sets `game.visible` to `false`. Set `bindAddress` to `127.0.0.1` for
a local-only test. For a public instance, configure the network and open the
selected game port for UDP. Allow the Discord bot to reach the configured A2S
query port over UDP. The framework generates `bindPort` and the A2S endpoint
from `profile.json` at each launch and registers the game port as `publicPort`
by default. Both UDP ports must be unique and outside the port blocks of
other configured instances. If NAT forwards a different public game port,
set `publicPort` in `server.json`.

## Add Workshop mods

Activate the desired mods in Reforger's Mod Manager and copy the JSON export
into a file. Import it from the host with the instance stopped.

```bash
pwsh -NoProfile -File mods/Import-ReforgerMods.ps1 -Profile reforger-test -ModFile ./reforger-mods.json
pwsh -NoProfile -File scripts/Start-Server.ps1 -Profile reforger-test
pwsh -NoProfile -File scripts/Get-ServerStatus.ps1 -Profile reforger-test
```

The export is a JSON array with a `modId` per item. `name`, `version` and
`required` are optional. Importing replaces the full list and preserves
other server settings. An empty array clears the list. You can also edit
`game.mods` directly. Reforger fetches mods from the Bohemia Workshop on
startup and reuses the per-instance cache. Omit `version` to follow the latest
Workshop version. Use `required: false` for mods the server may omit if the
download fails. For a modded map or scenario, include its mod and set
`game.scenarioId` to the scenario's resource ID and `.conf` path.

Check A2S and the engine logs before treating an instance as joinable.
The systemd service can start while the engine is still downloading
mods or initializing the scenario.

## Run and maintain

Use the existing host scripts and Discord `/server start`, `stop`, `restart`,
`status`, and `panel` commands with the Reforger profile ID. For multi-guild
mode, assign the profile to the intended guild and roles in the host access
policy. The bot reads the instance's A2S port and reports query data when
available. The Ubuntu service account needs read access to the profile files,
read and execute access to the Reforger installation, and write access to
its instance runtime data.

Use `setup/Update-ReforgerServer.ps1` for Reforger game updates once all
Reforger processes are stopped. Use the JSON import on the host to change
the mod list. The Discord `/server update`, Steam Workshop sync, HTML presets
and Arma 3 SFTP provisioning apply to Arma 3. Reforger stop and restart use
the framework's process stop, which ends the active session immediately.

For rollout acceptance, launch a test instance with a known mod and check its
Workshop download and A2S status. Join from a Reforger client, verify the
scenario, restart through Discord, and check rejoin and persisted data. Run
an Arma 3 instance during the test to confirm independent lifecycle control.

See Bohemia's [Server Hosting](https://community.bistudio.com/wiki/Arma_Reforger:Server_Hosting),
[Server Config](https://community.bistudio.com/wiki/Arma_Reforger:Server_Config)
and [Startup Parameters](https://community.bistudio.com/wiki/Arma_Reforger:Startup_Parameters).
