#!/usr/bin/env bash
set -euo pipefail

if [[ ${1-} == --running ]]; then
  # Verify the original worker, even if its process ID has been reused.
  read -r pid < /run/agent-devstation/docker-cleanup.pid
  [[ "$pid" =~ ^[1-9][0-9]*$ ]]
  exec grep -zFxq -- "$0" "/proc/$pid/cmdline"
fi

docker_enabled=${AGENT_DEVSTATION_DOCKER_CLI_ENABLED-false}
case "$docker_enabled" in
  true|false) ;;
  *) echo 'AGENT_DEVSTATION_DOCKER_CLI_ENABLED must be true or false' >&2; exit 2 ;;
esac
# Do not silently start deleting images when an older deployment opted out.
if [[ ${AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED-$docker_enabled} != "$docker_enabled" ]]; then
  echo 'Remove AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED. Image cleanup is mandatory when Docker is enabled and unavailable otherwise.' >&2
  exit 2
fi
[[ "$docker_enabled" == true ]] || exit 0

days=${AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_DAYS-7}
[[ "$days" =~ ^[1-9][0-9]{0,3}$ ]] || {
  echo 'AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_DAYS must be between 1 and 9999' >&2; exit 2
}
# Docker can normalize an empty TCP authority (e.g. tcp://?) to localhost.
# Validate the target before allowing an unattended, daemon-wide prune.
if ! /usr/bin/python3 -I - <<'PY'
import os
import sys
from urllib.parse import urlsplit

host = os.environ.get("DOCKER_HOST", "")
if any(c.isspace() or not c.isprintable() or c in "?#" for c in host):
    sys.exit(1)
try:
    url = urlsplit(host)
    if host.startswith("unix:///"):
        valid = not url.netloc and os.path.basename(url.path) not in ("", ".", "..")
    else:
        valid = (host.startswith(("tcp://", "ssh://")) and url.hostname
                 and not url.netloc.endswith(":") and url.port != 0
                 and (url.username is None or (url.scheme == "ssh" and url.username and url.password is None)))
except ValueError:
    valid = False
sys.exit(0 if valid else 1)
PY
then
  echo 'Docker image cleanup requires an explicit DOCKER_HOST for a dedicated project daemon' >&2; exit 2
fi

# Pin the deployment's endpoint, regardless of changes to the interactive context.
prune_images() {
  record_cleanup_time docker_images last_run
  echo "Removing unused Docker images created more than $days days ago" >&2
  env -u DOCKER_CONTEXT timeout -k 15s 5m docker --host "$DOCKER_HOST" image prune \
    --all --force --filter "until=$((days * 24))h"
}

# shellcheck source=scripts/cleanup-schedule.sh
source "$(dirname "$0")/cleanup-schedule.sh"
case ${1-} in
  --check) exit 0 ;;
  --watch) watch_cleanup prune_images "Docker image" docker_images ;;
  *) echo 'Usage: cleanup-docker-images.sh --check|--watch|--running' >&2; exit 2 ;;
esac
