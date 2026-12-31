#!/usr/bin/env bash
set -euo pipefail

# Restrict age-based removal to disposable downloads on the dedicated cache mount.
cache=/var/cache/devstation
days=${DEVSTATION_CACHE_DAYS:-14}
[[ "$days" =~ ^[1-9][0-9]{0,3}$ ]] || exit 2
mountpoint -q "$cache" || exit 0
# shellcheck source=scripts/cleanup-schedule.sh
source "$(dirname "$0")/cleanup-schedule.sh"
cd "$cache"
exec 8>>"$cache/.maintenance.lock"
while true; do
  # A manual cleanup may overlap the daily task. Keep the daily worker alive.
  if [[ ${1-} == --once ]]; then
    flock -n 8 || exit 0
  else
    flock 8
  fi
  record_cleanup_time cache last_run
  if command -v npm >/dev/null; then
    npm cache verify --cache "$cache/npm" || echo 'npm cache verification failed' >&2
  fi
  if command -v pnpm >/dev/null; then
    pnpm --store-dir "$cache/pnpm-store" store prune || echo 'pnpm cache busy' >&2
  fi
  for path in "$cache/pip/http-v2" "$cache/npm/_logs"; do
    [[ -d "$path" && $(realpath -e "$path") == "$path" ]] || continue
    find "$path" -xdev -type f -mtime "+$days" -delete || echo "Cache maintenance failed for $path" >&2
  done
  UV_CACHE_DIR="$cache/uv" uv cache prune --ci || echo 'uv cache busy or unavailable' >&2
  flock -u 8
  [[ ${1-} != --once ]] || exit 0
  wait_for_cleanup cache 86400
done
