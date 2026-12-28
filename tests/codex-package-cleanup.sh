#!/usr/bin/env bash
set -euo pipefail

work=$(mktemp -d)
pid=
trap 'if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi; rm -rf -- "$work"' EXIT
export CODEX_HOME=$work/codex
daemon=$CODEX_HOME/packages/app-server-daemon
releases=$daemon/releases
suffix=x86_64-unknown-linux-musl
cleanup=scripts/cleanup-codex-packages.sh
unset AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE

# Stop at the first sleep so the real watcher can be tested at fixed instants.
mkdir "$work/clock"
printf '%s\n' '#!/bin/sh' 'echo "$NOW"' > "$work/clock/date"
printf '%s\n' '#!/bin/sh' 'echo "$1"' 'exit 1' > "$work/clock/sleep"
chmod +x "$work/clock/"*
check_delay() {
  local now delay
  now=$(date -u -d "$1" +%s)
  delay=$(NOW="$now" PATH="$work/clock:$PATH" bash "$cleanup" --watch)
  [[ "$delay" == "$2" ]] || { echo "Expected $2 seconds at $1 UTC, got $delay" >&2; exit 1; }
}
for interval in '' 600; do
  for zone in '' Invalid/Zone; do
    if AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE="$zone" AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS="$interval" \
        PATH="$work/clock:$PATH" NOW=0 bash "$cleanup" --watch 2>"$work/invalid.log"; then exit 1; fi
    grep -q 'AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE' "$work/invalid.log"
  done
done
export AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE=Europe/Helsinki
check_delay '2026-01-15 00:59:59' 1
check_delay '2026-07-14 23:59:59' 1
check_delay '2026-01-15 01:00:01' 86399
# Helsinki skips 03:00 in March and repeats it in October.
check_delay '2026-03-29 00:59:59' 1
check_delay '2026-03-29 01:00:00' 82800
check_delay '2026-10-25 00:00:00' 90000
check_delay '2026-10-25 01:00:00' 86400
AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE=UTC check_delay '2026-01-15 00:00:00' 10800
AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS=0 check_delay '2026-01-15 00:00:00' ''
AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS=600 check_delay '2026-01-15 00:00:00' 600
AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE=Asia/Kathmandu check_delay '2026-01-14 21:14:59' 1

for version in 0.1.0 0.2.0 0.3.0 0.4.0 0.5.0 0.6.0; do
  mkdir -p "$releases/$version-$suffix/bin"
  cp /bin/sleep "$releases/$version-$suffix/bin/sleep"
  ln -s sleep "$releases/$version-$suffix/bin/codex"
done
mkdir -p "$releases/incomplete" "$releases/0.0.0-$suffix" "$CODEX_HOME/sessions"
touch "$CODEX_HOME/sessions/history" "$CODEX_HOME/auth.json"
ln -s "$releases/0.4.0-$suffix" "$daemon/current"
ln -s "$work" "$releases/0.0.1-$suffix"

# A busy installer must prevent all cleanup.
exec 8>>"$daemon/install.lock"
flock -x 8
bash "$cleanup" --once
test -d "$releases/0.1.0-$suffix"
flock -u 8
exec 8>&-

# The old release's executable remains in use even when current points elsewhere.
"$releases/0.2.0-$suffix/bin/sleep" 60 &
pid=$!
for _ in {1..100}; do
  [[ $(readlink "/proc/$pid/exe" 2>/dev/null || true) == "$releases/0.2.0-$suffix/bin/sleep" ]] && break
  sleep 0.01
done
test "$(readlink "/proc/$pid/exe")" = "$releases/0.2.0-$suffix/bin/sleep"

ln -s "$work/missing" "$daemon/selection-history"
bash "$cleanup" --once
test -d "$releases/0.1.0-$suffix"
rm "$daemon/selection-history"
echo "0.1.0-$suffix" > "$daemon/selection-history"
bash "$cleanup" --once
test -d "$releases/0.1.0-$suffix"
rm "$daemon/selection-history"
bash "$cleanup" --once
test ! -e "$releases/0.1.0-$suffix"
test ! -e "$releases/0.3.0-$suffix"
for version in 0.2.0 0.4.0 0.5.0 0.6.0; do
  test -x "$releases/$version-$suffix/bin/codex"
done
test -d "$releases/incomplete"
test -d "$releases/0.0.0-$suffix"
test -L "$releases/0.0.1-$suffix"
test -f "$CODEX_HOME/sessions/history"
test -f "$CODEX_HOME/auth.json"

kill "$pid"
wait "$pid" || true
pid=
bash "$cleanup" --once
test ! -e "$releases/0.2.0-$suffix"

# An unknown current pointer is a recoverable installer state: leave packages alone.
rm "$daemon/current"
AGENT_DEVSTATION_CODEX_KEEP_PREVIOUS=0 bash "$cleanup" --once
test -d "$releases/0.5.0-$suffix"

ln -s "$releases/0.6.0-$suffix" "$daemon/current"
AGENT_DEVSTATION_CODEX_KEEP_PREVIOUS=1 bash "$cleanup" --once
test ! -e "$releases/0.4.0-$suffix"
test -d "$releases/0.5.0-$suffix"

# Repeated runs are harmless and the watcher can be disabled or run periodically.
AGENT_DEVSTATION_CODEX_KEEP_PREVIOUS=1 bash "$cleanup" --once
AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS=0 bash "$cleanup" --watch
mkdir -p "$releases/0.3.0-$suffix/bin"
cp /bin/sleep "$releases/0.3.0-$suffix/bin/codex"
AGENT_DEVSTATION_CODEX_KEEP_PREVIOUS=1 AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS=1 bash "$cleanup" --watch &
pid=$!
for _ in {1..30}; do
  [[ ! -e "$releases/0.3.0-$suffix" ]] && break
  sleep 0.1
done
test ! -e "$releases/0.3.0-$suffix"
