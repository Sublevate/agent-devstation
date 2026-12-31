#!/usr/bin/env bash
# Sourced by the independent cleanup workers.
cleanup_marker_dir=/run/agent-devstation/monitor

# Publish timestamps as mtimes. A failed metrics write must never stop cleanup.
record_cleanup_time() {
  [[ ${DEVSTATION_METRICS-} == true ]] || return 0
  local marker target=$cleanup_marker_dir/cleanup-$1-$2
  marker=$(mktemp "$cleanup_marker_dir/.cleanup.XXXXXXXX") || return 0
  if touch -d "@${3:-$(date +%s)}" "$marker"; then
    # Codex records attempts before taking the installer lock. Keep an older
    # attempt from overwriting a newer one if a manual run overlaps it.
    if [[ $1 == codex_packages && $2 == last_run && ! -L "$target" ]]; then
      flock -w 1 "$cleanup_marker_dir" mv -ufT -- "$marker" "$target" || true
    else
      mv -fT -- "$marker" "$target" && return 0
    fi
  fi
  # mv -u leaves the temporary file behind if it skips the update.
  rm -f -- "$marker" || true
}

# Only the worker that sleeps owns the schedule. Manual runs leave it alone.
wait_for_cleanup() {
  local name=$1 delay=$2 now=${3:-$EPOCHSECONDS} status=0
  record_cleanup_time "$name" next_run "$((now + delay))"
  sleep "$delay" || status=$?
  if [[ ${DEVSTATION_METRICS-} == true ]]; then
    rm -f -- "$cleanup_marker_dir/cleanup-$name-next_run" || true
  fi
  return "$status"
}

daily_delay() {
  local timezone=${AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE-}
  # Recompute after each run so clock changes don't shift the next day's job.
  [[ -n "$timezone" ]] || { echo 'AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE is required. Set it to an IANA time zone.' >&2; return 2; }
  /usr/bin/python3 -I - "$1" "$timezone" <<'PY'
import sys
from datetime import datetime, time, timedelta
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

now = int(sys.argv[1])
try:
    zone = ZoneInfo(sys.argv[2])
except (ZoneInfoNotFoundError, ValueError):
    sys.exit("Invalid AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE. Set an IANA time zone.")
today = datetime.fromtimestamp(now, zone).date()
# Run once if 03:00 repeats. Shift forward by the gap if it is skipped.
target = datetime.combine(today, time(3), zone)
if target.timestamp() <= now:
    target += timedelta(days=1)
print(int(target.timestamp()) - now)
PY
}

watch_cleanup() {
  local task=$1 label=$2 name=$3 interval=${4-} delay now
  [[ "$interval" != 0 ]] || return 0
  now=$(date +%s)
  delay=$(daily_delay "$now")
  while wait_for_cleanup "$name" "${interval:-$delay}" "$now"; do
    "$task" || echo "$label cleanup failed. Will retry at the next scheduled run." >&2
    now=$(date +%s)
    if [[ -z "$interval" ]]; then delay=$(daily_delay "$now"); fi
  done
}
