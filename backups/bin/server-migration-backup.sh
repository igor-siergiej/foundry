#!/usr/bin/env bash
# Pre-reinstall backup of everything on the root NVMe that is not already on tank.
# Runbook: docs/server-reinstall/. Copy to ~ before running if foundry may change underneath.
# Re-runnable: run once early, then again right before poweroff to refresh.
set -uo pipefail
STAMP=20261130
NAME=server-nvme-$STAMP
DEST=/mnt/tank/shared/backups/$NAME
printf 'FROM alpine:latest\nRUN apk add --no-cache tar rsync\n' | docker build -q -t migration-backup-tools - >/dev/null || exit 1
ROOTC=(docker run --rm -v /:/host:ro -v /mnt/tank/shared/backups:/backups migration-backup-tools)
log() { printf '\n[%s] %s\n' "$(date +%T)" "$*"; }
fail=0; check() { if [ "$1" -ne 0 ]; then echo "!! FAILED: $2"; fail=1; fi; }
cid() { docker ps -qf "name=^$1" | head -1; }

"${ROOTC[@]}" sh -c "mkdir -p /backups/$NAME && chown 1000:1000 /backups/$NAME" || exit 1
mkdir -p "$DEST"/{inventory,db-dumps,docker-volumes,system} || exit 1

log "inventory"
I=$DEST/inventory
docker ps -a --format '{{.Names}}\t{{.Image}}\t{{.Status}}' > $I/containers.tsv
docker ps -aq | xargs docker inspect > $I/containers-inspect.json
docker volume ls -q | xargs docker volume inspect > $I/volumes-inspect.json
docker network ls -q | xargs docker network inspect > $I/networks-inspect.json
docker images --digests > $I/images.txt
docker service ls > $I/swarm-services.txt
docker service ls -q | xargs docker service inspect > $I/swarm-services-inspect.json
docker config ls > $I/swarm-configs.txt 2>&1; docker secret ls > $I/swarm-secrets.txt 2>&1
dpkg --get-selections > $I/dpkg-selections.txt
apt-mark showmanual > $I/apt-manual.txt
systemctl list-unit-files --state=enabled --no-pager > $I/systemd-enabled.txt
systemctl list-units --type=service --state=running --no-pager > $I/systemd-running.txt
systemctl --user list-unit-files --state=enabled --no-pager > $I/systemd-user-enabled.txt
systemctl list-timers --all --no-pager > $I/timers.txt
zpool status > $I/zpool-status.txt; zpool get all tank > $I/zpool-props.txt
zfs list -o name,used,avail,mountpoint,compression,recordsize > $I/zfs-list.txt; zfs get -s local all > $I/zfs-local-props.txt
lsblk -o NAME,SIZE,TYPE,FSTYPE,UUID,MOUNTPOINTS,MODEL,SERIAL > $I/lsblk.txt
ip -br addr > $I/ip-addr.txt; ip route > $I/ip-route.txt; ip link show enp3s0 > $I/nic.txt
crontab -l > $I/crontab-home.txt 2>&1
for d in ~/imapps/*/; do [ -e "$d/.git" ] && echo "$(basename $d) $(git -C $d remote get-url origin 2>/dev/null) $(git -C $d branch --show-current)"; done > $I/repos.txt
cp "$0" $I/

log "db dumps (logical, consistent while live)"
D=$DEST/db-dumps
docker exec "$(cid dokploy-postgres)" pg_dumpall -U dokploy | gzip > $D/dokploy-postgres.sql.gz; check $? dokploy-pg
docker exec immich-postgres pg_dumpall -U immich | gzip > $D/immich-postgres.sql.gz; check $? immich-pg
docker exec umami-db pg_dumpall -U umami | gzip > $D/umami-postgres.sql.gz; check $? umami-pg
for m in mongodb dev-mongodb; do
  docker exec $m sh -c 'mongodump --quiet --archive --gzip -u "$MONGO_INITDB_ROOT_USERNAME" -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin' > $D/$m.archive.gz; check $? $m
done
# navidrome: if stopped, its volume tar below is already consistent
if [ -n "$(cid navidrome)" ]; then
  docker exec navidrome sqlite3 /data/navidrome.db ".backup /data/navidrome-migration.db" && \
    docker cp navidrome:/data/navidrome-migration.db $D/navidrome.db && docker exec navidrome rm /data/navidrome-migration.db; check $? navidrome
fi
docker exec "$(cid dokploy-redis)" redis-cli SAVE >/dev/null

log "SSD-resident docker volumes in use (tank-bound volumes skipped: data already on tank)"
# Caches skipped: immich model-cache (re-downloads), jellyfin-cache.
USED=$(docker ps -aq | xargs docker inspect -f '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}}{{"\n"}}{{end}}{{end}}' | sort -u)
VOLS=$( (echo "$USED"; echo docker_mongo_data; echo docker_rustfs_data) | sort -u | while read v; do
  [ -n "$v" ] || continue
  dev=$(docker volume inspect -f '{{index .Options "device"}}' "$v" 2>/dev/null)
  case "$dev" in ""|"<no value>") echo "$v";; esac
done | grep -vE '_model-cache$|_jellyfin-cache$')
echo "$VOLS" > $DEST/docker-volumes/LIST.txt
for v in $VOLS; do
  if [ "$v" = gtnh-7tyaj9_gtnh-data ]; then docker exec gtnh rcon-cli save-off; docker exec gtnh rcon-cli save-all; sleep 15; fi
  "${ROOTC[@]}" tar -C /host/var/lib/docker/volumes/$v --one-file-system --numeric-owner -czf /backups/$NAME/docker-volumes/$v.tar.gz _data; check $? "vol $v"
  [ "$v" = gtnh-7tyaj9_gtnh-data ] && docker exec gtnh rcon-cli save-on
done

log "system dirs (root-owned)"
for p in etc opt root usr/local var/spool/cron home/igors var/lib/ufw var/lib/docker/swarm; do
  n=$(echo $p | tr / _)
  "${ROOTC[@]}" sh -c "[ -e /host/$p ] && tar -C /host --one-file-system --numeric-owner -czf /backups/$NAME/system/$n.tar.gz $p || echo skip $p"; check $? "sys $p"
done

log "home dir (/home/home) minus regenerable caches/build output"
"${ROOTC[@]}" sh -c "rsync -aHAXx --numeric-ids --delete \
  --exclude=/.cache/ --exclude=/.npm/ --exclude=/.bun/install/cache/ --exclude=/.gradle/ \
  --exclude=/.rustup/ --exclude=/.cargo/registry/ --exclude=/.cargo/git/ --exclude=/Android/Sdk/ --exclude=/jdk17/ \
  --exclude=/.android/avd/ --exclude=node_modules/ --exclude=/imapps/**/target/ --exclude=.next/ --exclude=.turbo/ --exclude=.svelte-kit/ \
  /host/home/home/ /backups/$NAME/home-home/"; check $? home

log "done fail=$fail"; du -sh $DEST/*
exit $fail
