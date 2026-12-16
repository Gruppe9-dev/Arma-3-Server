# Hetzner service layout and migration plan

## Host layout

Use `/srv` for the community workloads. Give each application an independent checkout and persistent directories. Keep the existing Arma and TeamSpeak paths because their installation and control procedures already reference them. [Ubuntu filesystem layout](https://ubuntu.com/project/docs/how-ubuntu-is-made/concepts/filesystem-hierarchy-standard/) · [Arma Ubuntu guide](../docs/ubuntu-hosting.md)

```text
/srv/
  edge-proxy/
    repo/
    config/tls/
  requiem/
    repo/
    config/
    data/
  quingcraft/
    repo/
    config/
  ideahub/
    repo/
    config/
  gruppe9-website/
    repo/
    config/
    data/
  arma/
    framework/
    arma3/
    reforger/
    steamcmd/
    workshop/
    instances/

/opt/tsserver/
  .env
  compose.yaml
  compose.override.yaml
  data/teamspeak/
  data/panel/
  secrets/

/home/amp/.ampdata/
```

`repo/` holds the Git checkout, including the Dockerfiles and versioned Compose definitions. `config/` holds live environment settings, TLS keys and a host-specific Compose override where needed. `data/` holds mutable files written by services. Create additional directories such as `data/logs/` as required by a workload. Grant each service access to its own data and only the configuration it uses.

## Workloads

| Workload | Source and persistent state |
| --- | --- |
| Nginx | `NiklasKy/Nginx` on GitHub, private, default branch `master`. Keep the versioned virtual hosts in `/srv/edge-proxy/repo/nginx/`. The current Compose file mounts `./ssl-data`. Point the host mount at `/srv/edge-proxy/config/tls` and preserve the certificate paths inside the container. |
| Requiem | `NiklasKy/Requiem_Manager` on GitHub, public, default branch `main`. Use `docker-compose.prod.yml`. Mount the same persistent `/srv/requiem/data` into `/app/data` for both the bot and API. Preserve the SQLite database and map the existing log mounts if those logs are retained. The API and frontend join `edge-proxy`. |
| QuingCraft | `NiklasKy/QuingCraft-Bot` on GitHub, public, default branch `main`. Deploy the bot with its host settings under `/srv/quingcraft/config`. The current Compose definition starts the bot and leaves the example database services commented out. Identify the actual PostgreSQL and Minecraft RCON endpoints before starting it. |
| IdeaHub | `NiklasKy/IdeaHub` on GitHub, private, default branch `main`. Preserve the Docker-managed PostgreSQL volume and restore a logical database dump. Select the production Compose files explicitly because the development override publishes the frontend and changes the `edge-proxy` network definition. |
| Gruppe 9 website | The supplied website folder is not a Git checkout. Prepare a GitHub repository for deployment. Keep SQLite and uploads together at `/srv/gruppe9-website/data` and configure the actual `DATABASE_PATH`. Route the website through Nginx once its production deployment definition is ready. |
| Arma 3 and Reforger | `Gruppe9-dev/Arma-3-Server` on GitHub, public, default branch `main`. The current Linux port and guide are local changes. Keep the checkout at `/srv/arma/framework` and the instance files at `/srv/arma/instances`. Back up the local `framework/.env`, profiles, presets, framework state, bot data and access configuration alongside the instance tree. Install the native game binaries via SteamCMD. |
| TeamSpeak 3 | The supplied project has a local Git repository on `main` with no commits or remote. Use its Compose stack and keep `/opt/tsserver` as the checkout because the privileged host-control script uses fixed paths and the Compose project name `tsserver`. Keep the database and uploads in `data/teamspeak`, panel state in `data/panel` and credentials in `secrets`. Keep the host-local `.env` and migration override with the administrator-owned Compose inputs. Evaluate the existing staged migration when the TeamSpeak cutover resumes. |
| AMP | Use the vendor-managed account and default `/home/amp/.ampdata` at first. If an instance store is needed under `/srv`, register it through AMP's datastore mechanism. Assign one lifecycle owner to each game instance before connecting AMP or the Arma Discord controls. [AMP storage](https://discourse.cubecoders.com/t/where-does-amp-store-its-data/1820) · [AMP datastores](https://discourse.cubecoders.com/t/how-do-i-change-where-amp-stores-instance-data/1821) |

## Deployment and recovery

- Clone public repositories over HTTPS. For each private repository, provision a separate read-only deploy key on the server. Keep each key and the verified GitHub host identity with the deployment account. [GitHub deploy keys](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/managing-deploy-keys)
- Review the local Nginx changes against GitHub's `master` and the Arma Linux work against GitHub's `main` before selecting deployment revisions. Record the deployed Git commit for each rollout. Keep privileged control scripts and their Compose inputs writable only by trusted administrators.
- Use explicit Compose project names for checkouts named `repo`. Keep `tsserver` for the existing TeamSpeak controls. Use explicit Compose file selection and validate the final configuration with `docker compose config -q`. An alternate `--env-file` supplies interpolation values. Service-level `env_file:` entries and bind mounts still require matching paths. Relative paths in merged files resolve from the base Compose file. [Compose project names](https://docs.docker.com/compose/how-tos/project-name/) · [Compose merge rules](https://docs.docker.com/compose/how-tos/multiple-compose-files/merge/) · [Container environment files](https://docs.docker.com/compose/how-tos/environment-variables/set-environment-variables/)
- Create the external `edge-proxy` network once. Attach public HTTP upstreams with unique names. Enable each virtual host once its upstream and certificate are ready. Keep database and management connections on their required private networks.
- Store a consistent SQLite copy, PostgreSQL dumps and any required roles, uploaded files, certificates, and host configuration in encrypted off-host backups. Retain the previous Git revision and a compatible database backup for deployments that change the schema. Restore critical data in a test instance before a cutover. [Docker volume backup and restore](https://docs.docker.com/engine/storage/volumes/#back-up-restore-or-migrate-data-volumes)

## Verification status

The Ubuntu host exposes an empty `/srv` to the inspection account. Git is present, and Docker is absent from that account's command path. The source check identified the existing manifests and local changes. GitHub metadata was checked for the five configured origins. Production ownership, credentials, data restores, and application behavior still require deployment verification.

See the [migration checklist](todo.md) for the execution order.
