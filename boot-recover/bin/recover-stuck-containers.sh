#!/usr/bin/env bash
# Restarts compose containers that dockerd gave up on after a restart because their networking
# failed to come up: the swarm overlay attach timed out ("attaching to network failed ... context
# deadline exceeded"), the container started before the overlay existed ("network dokploy-network
# not found"), or a published port was not free yet ("driver failed programming external
# connectivity"). Docker's restart policy never retries these, so the container stays Exited until
# someone starts it. Only containers whose last error is one of those are touched; swarm tasks are
# left to swarm.
set -uo pipefail

dry_run=0
[ "${1:-}" = "--dry-run" ] && dry_run=1

failed=0
mapfile -t ids < <(docker ps -aq --filter status=exited --filter status=created)

for id in "${ids[@]}"; do
    read -r name policy swarm_task err < <(docker inspect "$id" --format \
        '{{.Name}} {{.HostConfig.RestartPolicy.Name}} {{index .Config.Labels "com.docker.swarm.task.id"}}_ {{.State.Error}}')
    name=${name#/}
    [ "$swarm_task" = "_" ] || continue
    case "$policy" in always|unless-stopped) ;; *) continue ;; esac
    case "$err" in
        *"attaching to network failed"* | *"network "*" not found"* | \
            *"driver failed programming external connectivity"*) ;;
        *) continue ;;
    esac

    echo "$name: networking failed at start ($err); recovering"
    [ "$dry_run" = 1 ] && continue

    while IFS=$'\t' read -r net aliases; do
        alias_args=()
        for a in $aliases; do alias_args+=(--alias "$a"); done
        docker network disconnect -f "$net" "$id" >/dev/null 2>&1
        if ! docker network connect "${alias_args[@]}" "$net" "$id"; then
            echo "$name: reconnect to $net failed"
        fi
    done < <(docker inspect "$id" --format \
        '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{"\t"}}{{join $v.Aliases " "}}{{"\n"}}{{end}}' \
        | while IFS=$'\t' read -r net aliases; do
            [ -n "$net" ] || continue
            [ "$(docker network inspect "$net" --format '{{.Driver}}' 2>/dev/null)" = overlay ] \
                && printf '%s\t%s\n' "$net" "$aliases"
        done)

    if docker start "$id" >/dev/null; then
        echo "$name: started"
    else
        echo "$name: start failed: $(docker inspect "$id" --format '{{.State.Error}}')"
        failed=1
    fi
done

exit $failed
