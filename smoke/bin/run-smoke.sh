#!/usr/bin/env bash
# foundry/smoke/bin/run-smoke.sh
#
# Run the @smoke Playwright specs for each app against its prod URL.
# Posts one Discord message per failing app via the configured webhook URL.
#
# Required environment:
#   DISCORD_WEBHOOK_URL   — incoming-webhook URL for the #homelab channel.
#                           Provided by /etc/foundry/smoke.env (mode 600),
#                           which is rendered from the Vaultwarden item
#                           `foundry.smoke.env` via the bw-render-template
#                           pattern in dotfiles/docs/secrets.md.
#   SMOKE_APPS            — optional, space-separated app names to run instead of
#                           the default list (e.g. SMOKE_APPS="jewellery-catalogue").
#
# Exit code: 0 if every app's @smoke passed, 1 otherwise (after posting).
#
# Cron / systemd unit lives at smoke/systemd/foundry-smoke.{service,timer}.

set -uo pipefail

DISCORD_WEBHOOK_URL="${DISCORD_WEBHOOK_URL:-}"
if [ -z "$DISCORD_WEBHOOK_URL" ]; then
  echo "[smoke] DISCORD_WEBHOOK_URL not set — refusing to run silently" >&2
  exit 2
fi

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# Each entry is a checkout directory next to foundry (../<name>) whose
# jott-config.json supplies the production baseUrl (tandra: https://app.tandra.uk).
if [ -n "${SMOKE_APPS:-}" ]; then
  read -ra APPS <<<"$SMOKE_APPS"
else
  APPS=(tandra jewellery-catalogue kivo mixtape)
fi

WORKDIR="$(mktemp -d -t foundry-smoke.XXXXXX)"
trap 'rm -rf "$WORKDIR"' EXIT

run_one() {
  local name="$1"
  local cfg="$REPO_ROOT/../$name/jott-config.json"
  if [ ! -f "$cfg" ]; then
    echo "[smoke] $name: no jott-config.json, skipping"
    printf 'skipped (no jott-config.json)\n'
    return 0
  fi

  local base_url
  base_url="$(jq -r '.environments.production.baseUrl // empty' "$cfg")"
  if [ -z "$base_url" ]; then
    echo "[smoke] $name: no environments.production.baseUrl, skipping"
    printf 'skipped (no production.baseUrl)\n'
    return 0
  fi

  local repo="$REPO_ROOT/../$name"
  local smoke_grep test_command
  smoke_grep="$(jq -r '.e2e.smokeGrep // "@smoke"' "$cfg")"
  test_command="$(jq -r 'if .e2e.configPath then .e2e.testCommand // empty else empty end' "$cfg")"
  if [ -z "$test_command" ]; then
    echo "[smoke] $name: no Playwright e2e (e2e.configPath/testCommand) in jott-config.json, skipping"
    printf 'skipped (no e2e config)\n'
    return 0
  fi

  local out="$WORKDIR/$name.json"
  local started
  started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

  # Run the app's own e2e command (it knows its runtime and config); its Playwright config reads
  # E2E_BASE_URL and skips the local stack/mock auth when it is set. CI must be unset, or configs
  # start their local webServers.
  echo "[smoke] $name: running $smoke_grep against $base_url"
  if (cd "$repo" && env -u CI E2E_BASE_URL="$base_url" bash -c "$test_command --grep '$smoke_grep' --reporter=json") \
        >"$out" 2>"$out.err"; then
    echo "[smoke] $name: OK"
    return 0
  fi

  # Failure path. Build a triage block: failing specs (Playwright JSON reporter) + last deploys.
  local failed_tests
  failed_tests="$(jq -r '[.. | objects | select(has("specs")) | .specs[] | select(.ok == false)
                          | "  - \(.title)\n    \((.tests[0].results[0].error.message // "") | split("\n")[0])"] | join("\n")' \
                   "$out" 2>/dev/null)"
  if [ -z "$failed_tests" ]; then
    failed_tests="  (no spec detail: $(head -c 300 "$out.err" | tr '\n' ' '))"
  fi
  local last_deploy
  last_deploy="$(mcp-cli --config /home/home/.mcp_servers.json \
                   call-tool dokploy-mcp:deployment.allByCompose \
                   --args "$(jq -nc --arg n "$name" '{composeName: $n, limit: 1}')" 2>/dev/null \
                 | jq -r '.[] | "  - \(.deploymentId) at \(.createdAt)"' 2>/dev/null \
                 | head -3 || true)"

  jq -nc \
    --arg app "$name" \
    --arg url "$base_url" \
    --arg started "$started" \
    --arg failed "$failed_tests" \
    --arg deploy "$last_deploy" \
    '{
       app: $app,
       url: $url,
       startedAt: $started,
       failedTests: $failed,
       lastDeploys: $deploy
     }' \
    > "$WORKDIR/$name.triage.json"

  echo "[smoke] $name: FAIL"
  return 1
}

declare -i total_fails=0
declare -a failed_apps=()

for app in "${APPS[@]}"; do
  if ! run_one "$app" "$REPO_ROOT"; then
    failed_apps+=("$app")
    ((total_fails++))
  fi
done

if [ "$total_fails" -eq 0 ]; then
  echo "[smoke] all OK"
  exit 0
fi

# Build one Discord message summarising every failing app.
content="**Nightly prod smoke: ${total_fails} app(s) failed** ($(date -u +%Y-%m-%dT%H:%M:%SZ))\n"
for app in "${failed_apps[@]}"; do
  triage="$(cat "$WORKDIR/$app.triage.json")"
  failed="$(jq -r '.failedTests // "(no detail)"' <<<"$triage")"
  last_deploy="$(jq -r '.lastDeploys // "(no deploys found)"' <<<"$triage")"
  content+="\n__${app}__ — $(jq -r '.url' <<<"$triage")\n"
  content+="Failed tests:\n\`\`\`\n${failed}\n\`\`\`\n"
  content+="Recent deploys:\n${last_deploy}\n"
done

# Discord hard-caps content at 2000 chars; truncate if needed.
if [ "${#content}" -gt 1900 ]; then
  content="${content:0:1900}\n…(truncated; full triage in \$WORKDIR/$app.triage.json)"
fi

payload="$(jq -nc --arg c "$content" '{content: $c}')"

if ! curl -fsS -X POST "$DISCORD_WEBHOOK_URL" \
        -H 'Content-Type: application/json' \
        -d "$payload"; then
  echo "[smoke] Discord POST failed" >&2
fi

# Tee the full triage for follow-up.
echo "---- triage ----"
for app in "${failed_apps[@]}"; do
  echo "=== $app ==="
  cat "$WORKDIR/$app.triage.json"
  echo
done

exit 1