#!/usr/bin/env bash
# Sourced by the independent daily cleanup workers.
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
  local task=$1 label=$2 interval=${3-} delay
  [[ "$interval" != 0 ]] || return 0
  delay=$(daily_delay "$(date +%s)")
  while sleep "${interval:-$delay}"; do
    "$task" || echo "$label cleanup failed. Will retry at the next scheduled run." >&2
    if [[ -z "$interval" ]]; then delay=$(daily_delay "$(date +%s)"); fi
  done
}
