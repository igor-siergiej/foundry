# Server rebuild prompt — 2026-11-30 reinstall

Paste everything below the line into Claude Code running on the freshly installed server, as user `home`.
Based on the 2026-11-12 prompt (`backups/server-ssd-20261112/MIGRATION-PROMPT.md`), which worked; updated for
what changed since (forgejo, zennotes, slop-times, NVMe root, tank-bound volumes, user units).

---

You are rebuilding the home server `home` (foundry) after an OS reinstall onto a new root drive. Goal: exact
functional restore of the state as of 2026-11-30: same services, data, hostnames/IPs, Dokploy projects.
Work in phases, verify each before the next, stop and ask before anything destructive or ambiguous.

## Hard rules
- ZFS pool `tank` (mirror, `sda1`+`sdb1`, 2× 1TB) holds all bulk data and the backup. NEVER run `zpool create`,
  `zpool labelclear`, `wipefs`, `zfs destroy`, `zpool upgrade`, or touch those disks' partition tables.
  Only `zpool import tank`.
- `$B=/mnt/tank/shared/backups/server-nvme-20261130/` is read-only. Copy out of it, never modify it.
  The older `server-ssd-20261112/` is a fallback only.
- Never initialise a service with empty state when backed-up state exists. Restore state first, then start.
- Do not re-enable the NFS export of /mnt/tank/shared (removed 2026-10-18 deliberately).
- Secrets live in the backup (`/etc`, volumes, `.ssh`, `.aws`, `.config/fish/secrets.fish`). Never print them.
- `~/imapps/foundry` is a PUBLIC repo — never commit secrets or `SECURITY-AUDIT.md`.
- If a step fails, find the root cause; do not paper over it with fresh empty state.

## Backup layout (`$B`)
- `inventory/` — ground truth: `containers.tsv`, `containers-inspect.json`, `volumes-inspect.json` (bind options
  of tank-backed volumes), `networks-inspect.json`, `swarm-services-inspect.json`, `images.txt`, `apt-manual.txt`,
  `dpkg-selections.txt`, `systemd-enabled.txt`, `systemd-user-enabled.txt`, `timers.txt`, `zpool-*`, `zfs-*`,
  `lsblk.txt`, `ip-addr.txt`, `nic.txt` (MAC), `repos.txt`, and the backup script itself.
- `db-dumps/` — logical dumps: `dokploy-postgres.sql.gz`, `immich-postgres.sql.gz`, `umami-postgres.sql.gz`
  (pg_dumpall), `mongodb.archive.gz`, `dev-mongodb.archive.gz` (mongodump --archive --gzip).
- `docker-volumes/<volume>.tar.gz` — every SSD-resident volume in use (archive root `_data/`); `LIST.txt` lists
  them. Skipped as regenerable: immich `model-cache`, jellyfin `jellyfin-cache`. Tank-bound volumes are not here.
  DB volume tars (immich-pgdata, dokploy-postgres, dev_mongo_data) were copied live — prefer the dumps.
- `system/` — `etc.tar.gz` (full /etc incl. /etc/dokploy, netplan, ssh host keys, passwd/group/shadow),
  `opt`, `root` (incl. `/root/.docker` registry login), `usr_local`, `var_spool_cron`, `home_igors`, `var_lib_ufw`,
  `var_lib_docker_swarm` (reference only — we re-init swarm). Paths relative to `/`. Extract to a scratch dir and
  copy selectively; never untar over the new `/etc` wholesale.
- `home-home/` — rsync of /home/home (repos with `.git` + worktrees, dotfiles, `.ssh`, `.aws`, `.android-keys`,
  `.claude`, `.config`, `.omp`, `.local`). Caches/toolchains/build output excluded.

## Old system facts
- Hostname `home`. Ryzen 3 3200G, 28 GiB, NIC `enp3s0`, LAN `192.168.68.17/22` (Deco DHCP reservation by MAC, see
  `inventory/nic.txt`), tailnet `100.79.92.93`. Root was NVMe 238G LVM ext4 (EFI 1G, /boot 2G).
- Ubuntu 26.04 LTS, Docker CE (docker.list repo) in single-node Swarm, ZFS from `zfsutils-linux`.
- Users: `home` (uid 1000; groups adm, cdrom, sudo, dip, plugdev, users, lxd, docker, kvm), login shell fish,
  linger enabled. `/home/igors` exists but user `igors` was already gone — restore the dir only, ask about the user.
- Host config to restore from old `/etc` (copy each, don't overwrite blindly):
  - `/etc/ssh/ssh_host_*`
  - `/etc/netplan/00-installer-config.yaml` — `dhcp4-overrides.use-dns: false`, nameservers
    `[192.168.68.17, 1.1.1.1]`, search `tail2d4575.ts.net` (see `foundry/docs/homelab.md` §4a). Apply after blocky
    is up, or keep 1.1.1.1 first until then.
  - `/etc/systemd/resolved.conf*` — stub listener disabled (blocky binds :53).
  - `/etc/docker/daemon.json` — dns `[192.168.68.17, 1.1.1.1]`, json-file log rotation 10m×3.
  - `/etc/systemd/system/docker.service.d/zfs.conf` — `After/Requires=zfs-mount.service`, `RequiresMountsFor=/mnt/tank/shared`.
  - `/etc/systemd/journald.conf.d/size.conf` (`SystemMaxUse=1G`), `/etc/sysctl.d/99-ssd-wear.conf`,
    `/etc/systemd/zram-generator.conf`, `/etc/smartd.conf`, `/etc/sudoers.d/*`, `/etc/ufw` (+ `var_lib_ufw`).
  - `/etc/fstab`: append ONLY the jott line (bind `/mnt/tank/cache/jott-cargo-target` →
    `/home/home/.local/state/jott-runner/cargo-target`, with `nofail,x-systemd.requires=zfs-mount.service`).
  - `/etc/systemd/system/gtnh-backup.{service,timer}` are symlinks into `~/imapps/foundry/backups/systemd/`.

## How services were deployed
Dokploy v0.30.10 manages almost everything. Its DB (dokploy-postgres) holds every project/app/compose, domains,
env vars, git sources; `/etc/dokploy/` holds generated compose code, traefik config, its SSH keys.

Swarm services: `dokploy`, `dokploy-postgres`, `dokploy-redis`, `infra-cloudflared-tuky7u`,
`apps-jewellerycatalogueapi-e7gjl7`, `apps-jewellerycatalogueweb-iltgmg`, `sentinel-api-vnfxap`,
`sentinel-web-jjol8g`, `kivo-api-1pae1e`, `app-hack-neural-circuit-s9qq5e` (tandra-api),
`app-navigate-cross-platform-bandwidth-5xama3` (tandra-web), `apps-slop-times-api-ax4dmv`,
`apps-slop-times-web-sawwyg` (slop-times images are built locally by Dokploy → redeploy to rebuild).
`dokploy-traefik` is a plain container created by Dokploy.

Compose projects (`/etc/dokploy/compose/<project>/code/...`):
| Project | Containers |
|---|---|
| infra-monitoring-xbyv0n | prometheus, grafana, loki, promtail, gatus, cadvisor, node-exporter, docker-socket-proxy |
| immich-app-exucge | immich-server, immich-postgres, immich-redis, immich-machine-learning |
| gtnh-7tyaj9 | gtnh (world `OmniSlop`), gtnh-tailscale |
| infra-umami-qfwpvm | umami, umami-db |
| infra-blocky-ezfowk | blocky |
| infra-forgejo-lan2qh | forgejo, forgejo-dind, forgejo-runner |
| infra-homeassistant-hpyuzo | homeassistant |
| infra-mongodb-hy0gck | mongodb |
| infra-ntfy-dolhd4 | ntfy |
| infra-opensearch-hu2hlz | opensearch |
| infra-rustfs-3v1saj | rustfs |
| infra-tailscale-fx7r6q | tailscale (host-network tailscaled for the host itself) |
| nas-jellyfin-dfityv / nas-navidrome-9qcf6b / nas-audiobookshelf-sgd9sf | jellyfin / navidrome / audiobookshelf |
| compose-reboot-virtual-monitor-bsqgog | vaultwarden |
| compose-parse-1080p-microchip-k6mk71 | mixtape-api, mixtape-web |
| compose-bypass-back-end-application-glcejz | minio-gallery |
| compose-connect-back-end-panel-3n68zg | jott |
| compose-override-solid-state-driver-jkl5vn | resilio-sync |
| (zennotes) | zennotes — data bind-mounted from `/mnt/tank/shared/zennotes` |

Note: `navidrome`, `jellyfin`, `mixtape-web` were already **Exited (255)** on the old box at backup time (since
the 2026-11-30 boot). Bring them up anyway; don't treat them as regressions.

Not Dokploy-managed:
- `dev-navidrome` — compose project `docker` in `~/imapps/utils/docker`.
- `dev-rustfs` — compose project `dev` in `~/imapps/utils/.worktrees/rustfs-dev/docker`.
- `dev-mongodb` — `docker run` `mongo:7.0`, restart `unless-stopped`, `127.0.0.1:27017:27017`, volumes
  `dev_mongo_data:/data/db` + anon `/data/configdb`, env from `containers-inspect.json`. Restore from dump.

Where data lives:
- On tank (survives as-is): vaultwarden, forgejo (`/mnt/tank/shared/forgejo`), mongodb, homeassistant, grafana,
  prometheus, loki, gatus, rustfs, umami, zennotes, immich library, jellyfin/navidrome/audiobookshelf media,
  forgejo DinD cache (`/mnt/tank/cache/forgejo-dind`), jott cargo cache. Check `volumes-inspect.json` for every
  volume with a `device` option — recreate those with the same `type=none,o=bind,device=` (or let compose do it).
- On SSD (restore from `docker-volumes/`): gtnh world (~20G), immich-pgdata, dokploy/-postgres/-redis,
  jellyfin/navidrome/audiobookshelf config, **all tailscale state volumes** (keep node identity — never re-auth as
  new nodes), ntfy cache, opensearch, jott data, resilio config, filestash state, promtail positions,
  forgejo runner-data (runner registration), dev volumes.

## Phases

### 1. Base OS
- Check `/etc/os-release`, `lsblk`: both 1TB disks untouched.
- Hostname `home`, `192.168.68.17/22` on the NIC (compare old netplan; NIC name may differ).
- Restore ssh host keys; restart ssh.
- Packages: diff `inventory/apt-manual.txt` vs new system. Must-haves: zfsutils-linux, docker-ce (+cli, containerd,
  buildx, compose plugin, from Docker's apt repo), fish, stow, git, gh, bat, eza, zoxide, lazygit, build-essential,
  smartmontools, nvme-cli, iotop-c, systemd-zram-generator, rsync, sqlite3, unzip, chrony. Ask about anything unclear.
- journald cap, sysctl, zram from old /etc.

### 2. ZFS
- `sudo zpool import tank` (`-f` only if it says last used by another system and I confirm).
- `zpool status`, `zfs list` vs `inventory/zfs-list.txt`; mountpoints `/mnt/tank/...`.
- Enable `zfs-import-cache`, `zfs-mount`; restore the docker `zfs.conf` drop-in before docker first starts.
- Append the jott fstab bind line; `sudo mount -a`.

### 3. Home directory
- `sudo rsync -aHAX $B/home-home/ /home/home/`, `chown -R home:home /home/home`, `chmod 700 ~/.ssh`.
- `chsh -s /usr/bin/fish home`; `loginctl enable-linger home`.
- `/home/igors` from `system/home_igors.tar.gz`; `/root` (registry login `/root/.docker`), `/opt`, `/usr/local`,
  crontabs as needed.
- `cd ~/dotfiles && git pull && just machine foundry && just install`.
- Reinstall excluded toolchains: rustup (stable), bun if broken, JDK 17 + Android SDK only if jott builds need them.
  Node 24 lives in `~/.local/opt` (restored). Check every binary in `~/.local/bin` runs.
- Verify repos: `inventory/repos.txt` vs `~/imapps`; `git status` per repo. Expected: no unpushed work except
  long-dead merged branches (all checked 2026-11-30).

### 4. Docker + Dokploy
- Docker CE, `home` in group `docker`, restore `daemon.json` (1.1.1.1 first until blocky runs),
  `docker swarm init --advertise-addr 192.168.68.17`.
- Install Dokploy v0.30.10 with the official installer, then `docker service scale dokploy=0`.
- Restore `/etc/dokploy/` from etc.tar.gz (keep ownership/permissions).
- Restore Dokploy state: load `db-dumps/dokploy-postgres.sql.gz` into fresh dokploy-postgres (role/password must
  match the service env); restore `dokploy` + `dokploy-redis` volumes from tars.
- Start Dokploy, log in, confirm projects/apps/composes/domains/env vars.

### 5. Docker volumes (BEFORE deploying stacks)
For each volume in `docker-volumes/LIST.txt` (ask about orphans `docker_mongo_data`, `docker_rustfs_data`):
```
docker volume create <name>
docker run --rm -v <name>:/v -v $B/docker-volumes:/b:ro alpine sh -c 'tar -C /v --strip-components=1 -xzpf /b/<name>.tar.gz'
```
Tank-bound volumes: same `device` options from `volumes-inspect.json`; verify the tank path has data.

### 6. Bring stacks up (Dokploy redeploy, in order)
1. infra-blocky → apply netplan DNS pin + `daemon.json` order (192.168.68.17 first) → restart docker.
2. infra-tailscale (must come back as existing node `100.79.92.93`), infra-cloudflared.
3. infra-mongodb, infra-umami, immich-app (see DB notes), infra-opensearch, infra-rustfs, infra-ntfy.
4. infra-forgejo (runner must reconnect with its existing registration), infra-monitoring, infra-homeassistant.
5. nas-jellyfin, nas-navidrome, nas-audiobookshelf, vaultwarden, resilio-sync, zennotes.
6. gtnh-7tyaj9 — verify world `OmniSlop` loads, then gtnh-tailscale.
7. Swarm apps (jewellery-catalogue, sentinel, kivo, tandra, slop-times), mixtape, minio-gallery, jott.
8. Dev: dev-mongodb (recreate + `mongorestore --archive --gzip`), dev-navidrome, dev-rustfs.

DB notes:
- immich: pgdata tar was live. Start immich-postgres on an EMPTY volume, load `immich-postgres.sql.gz` via psql,
  then start immich-server. Tar is fallback only.
- umami, mongodb, forgejo, vaultwarden: data on tank; just start. Dumps are fallbacks.

### 7. Host jobs & user services
- Re-link + enable `gtnh-backup.{service,timer}` from `~/imapps/foundry/backups/systemd/`; run once, confirm a new
  archive in `/mnt/tank/shared/backups/gtnh/`.
- User units (in `~/.config/systemd/user/`, restored with home): `systemctl --user daemon-reload`, then enable
  per `inventory/systemd-user-enabled.txt`: claude-remote-control, collie, herdr, jott-apk, jott-runner,
  tailnet-containers, tuios, forgejo-backup.timer, foundry-boot-recover.timer, jott-watchdog.timer.
  Run forgejo-backup once and check it.
- `claude` may need re-login for remote-control; `cloudflare-api` MCP needs browser sign-in (homelab.md §4b).
- Crontabs from `system/var_spool_cron.tar.gz` if any.

### 8. Verification (evidence for each)
- `docker ps` vs `inventory/containers.tsv`; healthchecks healthy.
- `docker service ls` vs `inventory/swarm-services.txt`: all 1/1.
- Gatus all green; Grafana dashboards + fresh prometheus/loki data.
- Public domains via cloudflared/traefik respond; `dig @192.168.68.17 imapps.uk` → `192.168.68.17`.
- Immich asset count matches; thumbnails load. Vaultwarden login. Home Assistant UI + integrations.
- Forgejo: repos present, runner online, one CI job passes.
- Jellyfin/Navidrome/Audiobookshelf: libraries + users present, no rescan from scratch.
- Minecraft: `rcon-cli list` works, world present.
- Tailscale: same names/IPs. jott-runner picks up a card. `homelab-status` skill all green.
- Reboot once: tank mounts before docker, everything returns unattended.

Finish with a table service → status → evidence, plus anything not restored and why. Then update
`foundry/docs/homelab.md` §1 with the reinstall date.
