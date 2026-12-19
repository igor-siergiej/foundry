# Overlay-attach recovery

Starts compose containers that `dockerd` gave up on after a reboot or a `dockerd` restart.

## Why

Compose stacks that join the swarm overlay `dokploy-network` (forgejo, prometheus, …) need the
swarm manager to allocate a network attachment, which is a raft write on the root disk. During the
boot storm the root disk is saturated (`/proc/pressure/io` "full" > 70%), the attach times out, and
the container exits with:

```
failed to set up container networking: attaching to network failed, make sure your network options are correct and check manager logs: context deadline exceeded
```

Docker's `unless-stopped`/`always` policy never retries that, so the container stays `Exited (255)`.
On 2026-11-29 this left Forgejo down for ~1h30m after a reboot, and the jott factory could not
fetch or push (`fatal: repository 'https://git.imapps.uk/igor/jott.git/' not found`).

A plain `dockerd` restart (no reboot) fails differently: containers start before the swarm overlay
is back and exit with `network dokploy-network not found`, and a published port can still be held
(`driver failed programming external connectivity`). On 2026-12-19 that left blocky (the LAN's
DNS), Traefik, ntfy and mixtape-api down until they were started by hand.

Swarm tasks are not affected: swarm reschedules them itself. One side effect does hit them: after
the overlay is force-reattached, a swarm task such as cloudflared can keep failing to resolve
`dokploy-traefik` until it is replaced (`docker service update --force <service>`).

## What it does

`bin/recover-stuck-containers.sh` (or `--dry-run`) looks at exited and created containers. It acts
only on a container that is not a swarm task, has restart policy `always` or `unless-stopped`, and
whose last error contains `attaching to network failed`, `network ... not found` or `driver failed
programming external connectivity`. For each overlay network it is on, it
force-disconnects and reconnects, keeping the network aliases. Then it starts the container. Exits 1
if a start failed, so `systemctl --user status` shows it.

It runs from a user timer, 3 min after boot and every minute after that, so a `dockerd` restart
without a reboot (apt upgrading `docker-ce`) is covered too, and blocky is never down for long.

## Install (user units, no sudo; `home` has linger on)

```sh
mkdir -p ~/.config/systemd/user
ln -sf ~/imapps/foundry/boot-recover/systemd/foundry-boot-recover.{service,timer} ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now foundry-boot-recover.timer
journalctl --user -u foundry-boot-recover   # what it did
```

The unit runs the script from the main checkout (`~/imapps/foundry`), so it follows whatever is on
`main` there.
