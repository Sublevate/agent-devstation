#!/usr/bin/env bash
# Simulate 03:00 twice with a stub client. Never contact a real daemon.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
worker=$work/cleanup-docker-images.sh
mkdir "$work/monitor"
cp scripts/cleanup-docker-images.sh "$worker"
sed "s|/run/agent-devstation/monitor|$work/monitor|g" scripts/cleanup-schedule.sh > "$work/cleanup-schedule.sh"
export DEVSTATION_METRICS=true marker=$work/monitor/cleanup-docker_images
export PATH="$work:$PATH" work
export DOCKER_HOST=tcp://project.invalid:2376 DOCKER_CONTEXT=unrelated
export DOCKER_TLS_VERIFY=1 DOCKER_CERT_PATH=/test-certs
export AGENT_DEVSTATION_DOCKER_CLI_ENABLED=true AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE=UTC
unset AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_DAYS

cat > "$work/date" <<'SH'
#!/bin/bash
if [[ -f "$work/now" ]]; then cat "$work/now"; else echo 10799; fi
SH
cat > "$work/sleep" <<'SH'
#!/bin/bash
due=$(($(date +%s) + $1))
[[ $(stat -c %Y "$marker-next_run") == "$due" ]] || exit 1
echo "$due" > "$work/now"
echo "$1" >> "$work/delays"
[[ $(wc -l < "$work/delays") -le 2 ]]
SH
cat > "$work/docker" <<'SH'
#!/bin/bash
set -eu
[[ -s $work/delays && -z ${DOCKER_CONTEXT-} && $DOCKER_TLS_VERIFY == 1 && $DOCKER_CERT_PATH == /test-certs ]]
[[ ! -e "$marker-next_run" && $(stat -c %Y "$marker-last_run") == "$(date +%s)" ]]
echo "$*" >> "$work/calls"
# A daemon outage on the first attempt must not stop tomorrow's cleanup.
[[ $(wc -l < "$work/calls") -gt 1 ]]
SH
chmod +x "$work/"{date,sleep,docker}
test "$(command -v docker)" = "$work/docker"
# Only the Docker CLI switch controls the worker. Old opt-outs must never
# silently change into permission to prune a daemon.
env -u AGENT_DEVSTATION_DOCKER_CLI_ENABLED -u DOCKER_HOST bash "$worker" --watch
AGENT_DEVSTATION_DOCKER_CLI_ENABLED=false bash "$worker" --watch
if AGENT_DEVSTATION_DOCKER_CLI_ENABLED=false AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED=true \
    bash "$worker" --check 2>"$work/error"; then exit 1; fi
AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED=true bash "$worker" --check
bash "$worker" --check
for endpoint in unix:///tmp/docker.sock 'tcp://[::1]:2376' tcp://docker:2376/prefix \
    ssh://builder@remote:22/run/user/1000/docker.sock; do
  DOCKER_HOST="$endpoint" bash "$worker" --check
done
for endpoint in 'tcp://?' 'tcp://@' 'tcp://#host' tcp://:2375 'tcp://[broken' tcp://host:bad \
    tcp://host:65536 tcp://host:0 tcp://host: ssh://user@ unix:////; do
  if DOCKER_HOST="$endpoint" bash "$worker" --check 2>"$work/error"; then
    echo "Accepted bad endpoint $endpoint" >&2
    exit 1
  fi
  grep -q 'requires an explicit DOCKER_HOST' "$work/error"
done
for bad in DOCKER_HOST= DOCKER_HOST=tcp:// AGENT_DEVSTATION_DOCKER_CLI_ENABLED=invalid \
    AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED=false AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED= \
    AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED=invalid AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_DAYS=0 \
    AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_DAYS=-1 AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_DAYS=10000 \
    AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE=; do
  if env "$bad" bash "$worker" --watch 2>"$work/error"; then echo "Accepted $bad" >&2; exit 1; fi
done
test ! -e "$work/delays"
test ! -e "$work/calls"
test ! -e "$marker-next_run"
test ! -e "$marker-last_run"

check_schedule() {
  AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS="$1" bash "$worker" --watch 2>"$work/log"
  grep -q 'Docker image cleanup failed' "$work/log"
  diff -u <(printf '1\n86400\n86400\n') "$work/delays"
  expected="--host $DOCKER_HOST image prune --all --force --filter until=${2}h"
  diff -u <(printf '%s\n' "$expected" "$expected") "$work/calls"
  rm "$work/delays" "$work/calls" "$work/now"
}
check_schedule 0 168
AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_DAYS=14 check_schedule 600 336
