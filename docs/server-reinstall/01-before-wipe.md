# Foundry OS reinstall — Part 1: before wiping

Host `home` / foundry, Ubuntu 26.04, root on NVMe (`nvme0n1`, being replaced). ZFS pool `tank` (`sda1`+`sdb1`)
survives. Backup target: `/mnt/tank/shared/backups/server-nvme-20261130/` (`$B`).

Approach is the one that worked on 2026-11-12 (`backups/server-ssd-20261112/`): `server-migration-backup.sh`
does inventory, logical DB dumps, SSD-resident docker volumes, root-owned system dirs (via a docker container, so
no sudo needed) and an rsync of `/home/home`. It is re-runnable.

## Done 2026-11-30 (by Claude)

- [x] Git reviewed. Every "unpushed" branch checked against GitHub PR state + `origin/main` content:
  - All `[gone]` branches = squash-merged PRs → not needed.
  - Branches "ahead" of a merged remote (jc `feat/etsy-mock-e2e`, `feat/pwa-update-dialog`, `feat/log-domain-events`,
    `chore/api-utils-4-mongodb-7`, foundry `feat/umami`…) → content verified present on `main` → not needed.
  - Reverts on CLOSED PRs (tandra `revert/ecff486`, tandra-site `revert/efb631d`), tandra
    `fix/api-auth-test-config-leak` (CLOSED) → not needed.
  - **Pushed:** tandra `docs/better-auth-migration-plan` (unique design doc, no PR);
    jewellery-catalogue `wip/frontend-log-app-version` (uncommitted logger change from `jc-frontend-logs`).
  - Dirty trees in kivo / sentinel / content-website-template (old `.kanban-cli.json` → `jott-config.json` rename)
    and jc worktree `bun.lock` bumps: superseded by `main` → left as-is, not needed. They're in the home copy anyway.
- [x] `server-migration-backup.sh` run → `$B` (see "Verify" below).
- [x] Restore prompt written: `02-post-reinstall-restore.md` (copied into `$B` as `MIGRATION-PROMPT.md`).

## Known state at backup time

- `navidrome`, `jellyfin`, `mixtape-web` were **Exited (255)** since the 2026-11-30 boot. Pre-existing.
- Tank: ~92G free on `tank/shared` before backup.

## You do, right before shutdown

1. Stop writers so the final copy is fresh:
   ```bash
   systemctl --user stop jott-runner jott-watchdog.timer
   ```
2. Re-run the backup (incremental for home; re-dumps DBs; re-tars volumes):
   ```bash
   ~/imapps/foundry/backups/bin/server-migration-backup.sh 2>&1 | tee /tmp/migration-backup.log
   ```
   Must end with `done fail=0`.
3. Copy the guides into the backup (home is wiped):
   ```bash
   cp ~/imapps/foundry/docs/server-reinstall/02-restore-prompt.md $B/MIGRATION-PROMPT.md
   cp ~/imapps/foundry/docs/server-reinstall/01-before-wipe.md $B/PRE-REINSTALL.md
   ```
4. Optional second copy of the crown jewels off-box (tank is otherwise the only copy):
   ```bash
   B=/mnt/tank/shared/backups/server-nvme-20261130
   tar -C $B -czf /tmp/jewels.tgz db-dumps system/etc.tar.gz system/root.tar.gz \
     home-home/.ssh home-home/.android-keys home-home/.aws home-home/.config/fish/secrets.fish \
     home-home/.mcp_servers.json home-home/.config/jott-runner.env MIGRATION-PROMPT.md
   scp /tmp/jewels.tgz framework:~/foundry-jewels-20261130.tgz   # framework must be online
   ```
   Vaultwarden data is on tank (`/mnt/tank/shared/vaultwarden`), not in the jewels.
5. `sudo zpool export tank` then `sudo poweroff`.
6. Swap the drive. **Unplug the two 1TB HDDs during the install** if practical. Installer: select only the new drive.
7. After install: run Claude Code as `home` and paste `$B/MIGRATION-PROMPT.md` (after `zpool import tank`).
   Quick start if you need Claude before tank is imported: `sudo zpool import -f tank`.

## Verify (what "ready" means)

```bash
B=/mnt/tank/shared/backups/server-nvme-20261130
tail -3 /tmp/migration-backup.log                       # done fail=0
ls $B/db-dumps; gzip -t $B/db-dumps/*.gz && echo dumps-ok
wc -l < $B/docker-volumes/LIST.txt; ls $B/docker-volumes/*.tar.gz | wc -l   # LIST count = tar count
for f in $B/system/*.tar.gz; do gzip -t $f && echo "ok $f"; done
tar -tzf $B/system/etc.tar.gz | grep -c 'etc/ssh/ssh_host_'   # ≥ 6
ls $B/home-home/.ssh/id_ed25519 $B/home-home/.android-keys $B/home-home/.claude.json
```
