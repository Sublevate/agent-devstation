#!/bin/bash
set -euo pipefail

# SDK bins and ~/go/bin are writable by dev, including across restarts.
# Only add them back after dropping privileges.
dev_path=$PATH
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
as_dev=(gosu dev env "PATH=$dev_path")
lib=/usr/local/lib/agent-devstation

# Fail before modifying mounted files or installing anything, even for one-off commands.
gosu dev "$lib/cleanup-codex-packages.sh" --check
gosu dev "$lib/cleanup-docker-images.sh" --check

editor_enabled=${AGENT_DEVSTATION_VSCODE_EDITOR_ENABLED-${VSCODE_EDITOR_ENABLED-false}}
editor_auth_mode=${AGENT_DEVSTATION_VSCODE_AUTH_MODE-password}
case "$editor_auth_mode" in
  password)
    editor_password=${AGENT_DEVSTATION_VSCODE_PASSWORD-${VSCODE_PASSWORD-${PASSWORD-}}}
    if [[ "$editor_enabled" == true && -z "$editor_password" ]]; then
      echo 'AGENT_DEVSTATION_VSCODE_PASSWORD is required when the editor uses password authentication' >&2
      exit 2
    fi ;;
  proxy)
    # Check each alias independently so an empty override cannot hide a credential.
    for key in AGENT_DEVSTATION_VSCODE_PASSWORD VSCODE_PASSWORD PASSWORD HASHED_PASSWORD; do
      if [[ -n ${!key-} ]]; then
        echo "Remove $key when AGENT_DEVSTATION_VSCODE_AUTH_MODE is proxy" >&2
        exit 2
      fi
      unset "$key"
    done ;;
  *) echo 'AGENT_DEVSTATION_VSCODE_AUTH_MODE must be password or proxy' >&2; exit 2 ;;
esac
docker_cli_enabled=${AGENT_DEVSTATION_DOCKER_CLI_ENABLED-false}
ffmpeg_enabled=${AGENT_DEVSTATION_FFMPEG_ENABLED-true}
playwright_chromium_enabled=${AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED-false}
dev_uid=${AGENT_DEVSTATION_UID-${DEV_UID-1000}}
dev_gid=${AGENT_DEVSTATION_GID-${DEV_GID-1000}}
cleanup_interval=${AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS-}
ready_file=/run/agent-devstation/ready
docker_cleanup_pid=/run/agent-devstation/docker-cleanup.pid
rm -f -- "$ready_file" "$docker_cleanup_pid"
if mountpoint -q /tmp; then chmod 1777 /tmp; fi
[[ ${DEVSTATION_CACHE_DAYS-14} =~ ^[1-9][0-9]{0,3}$ ]] || { echo 'DEVSTATION_CACHE_DAYS must be between 1 and 9999' >&2; exit 2; }
[[ ${DEVSTATION_METRICS-false} =~ ^(true|false)$ ]] || { echo 'DEVSTATION_METRICS must be true or false' >&2; exit 2; }

case "$editor_enabled" in
  true|false) ;;
  *) echo 'AGENT_DEVSTATION_VSCODE_EDITOR_ENABLED must be true or false' >&2; exit 2 ;;
esac
for setting in "$ffmpeg_enabled" "$playwright_chromium_enabled"; do
  case "$setting" in
    true|false) ;;
    *) echo 'AGENT_DEVSTATION_FFMPEG_ENABLED and AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED must be true or false' >&2; exit 2 ;;
  esac
done

for value in "$dev_uid" "$dev_gid"; do
  [[ "$value" =~ ^[1-9][0-9]*$ ]] || { echo 'AGENT_DEVSTATION_UID and AGENT_DEVSTATION_GID must be positive integers' >&2; exit 2; }
done

if [[ "$dev_gid" != "$(id -g dev)" ]]; then groupmod -o -g "$dev_gid" dev; fi
if [[ "$dev_uid" != "$(id -u dev)" ]]; then
  # usermod -u recursively changes files under the recorded home directory.
  # Temporarily point it elsewhere so it cannot chown mounted projects.
  usermod -o -d /.agent-devstation-uid-change -u "$dev_uid" dev
  usermod -d /home/dev dev
fi
workspace_dir=/home/dev/workspaces
if [[ "$(stat -c %u:%g /home/dev)" != "$(id -u dev):$(id -g dev)" ]]; then
  # Never change ownership of project files through the nested bind mount.
  chown dev:dev /home/dev
  find /home/dev -mindepth 1 -path /home/dev/workspaces -prune -o -exec chown -h dev:dev {} +
fi
if ! gosu dev test -w /home/dev || ! gosu dev test -x /home/dev; then
  echo "/home/dev is not accessible to dev (UID $(id -u dev), GID $(id -g dev); directory owner $(stat -c %u:%g /home/dev)). Fix ownership or permissions of the home volume." >&2
  exit 1
fi
if [[ "$(stat -c %u:%g /opt/codex)" != "$(id -u dev):$(id -g dev)" ]]; then
  chown -R dev:dev /opt/codex
fi
dev_can_create_workspace() {
  gosu dev test -w "$workspace_dir" && gosu dev test -x "$workspace_dir"
}
mkdir -p "$workspace_dir"
if ! mountpoint -q "$workspace_dir"; then
  if [[ "$(stat -c %u:%g "$workspace_dir")" != "$(id -u dev):$(id -g dev)" ]]; then
    chown dev:dev "$workspace_dir"
  fi
elif ! dev_can_create_workspace \
  && [[ "$(stat -c %u "$workspace_dir")" == 0 ]] \
  && contents=$(find "$workspace_dir" -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -uid 0 \) -print -quit) \
  && [[ -z "$contents" ]]; then
  # A fresh ext4 PVC may already have a root-owned recovery directory.
  # Change only the empty mount root, never its contents.
  echo "Claiming empty root-owned $workspace_dir mount for dev"
  if ! chown dev:dev "$workspace_dir"; then
    echo "Could not claim the empty $workspace_dir mount" >&2
  fi
fi
if ! dev_can_create_workspace; then
  echo "$workspace_dir is not writable by dev (UID $(id -u dev), GID $(id -g dev); directory owner $(stat -c %u:%g "$workspace_dir")). Set AGENT_DEVSTATION_UID/GID to the host owner or fix ownership of the mounted workspaces directory." >&2
  exit 1
fi
mkdir -p /home/dev/.local/state /home/dev/.codex /home/dev/.claude /home/dev/.local/share/code-server
chown dev:dev /home/dev /home/dev/.local/state /home/dev/.codex /home/dev/.claude /home/dev/.local /home/dev/.local/share
chown -R dev:dev /home/dev/.local/share/code-server

# CODEX_HOME persists. Its daemon packages may be on the home volume or linked
# into the image filesystem. A missing package needs a fresh bootstrap; on a
# normal restart only its dead process records and socket need clearing.
codex_daemon_dir=/home/dev/.codex/app-server-daemon
if [[ -d "$codex_daemon_dir" ]]; then
  if [[ ! -x /home/dev/.codex/packages/app-server-daemon/current/bin/codex ]]; then
    echo 'Clearing stale Codex daemon state'
    rm -rf -- "$codex_daemon_dir"
  else
    rm -f -- "$codex_daemon_dir"/daemon.pid "$codex_daemon_dir"/daemon-updater.pid \
      "$codex_daemon_dir"/app-server.pid "$codex_daemon_dir"/app-server-updater.pid \
      "$codex_daemon_dir"/daemon-updater.sock
  fi
fi
rm -f -- /home/dev/.codex/app-server-control/app-server-control.sock

# Start each container run with fresh timestamps, including the startup cleanup.
install -d -o dev -g dev -m 0750 /run/agent-devstation/monitor
rm -f -- /run/agent-devstation/monitor/cleanup-{codex_packages,docker_images,cache}-{last_run,next_run} || true

# Only an explicit interval retains the old startup run.
if [[ -n "$cleanup_interval" && "$cleanup_interval" != 0 ]]; then
  "${as_dev[@]}" "$lib/cleanup-codex-packages.sh" --once || echo 'Codex package cleanup failed; will retry' >&2
fi

if [[ "$editor_enabled" == false ]]; then
  # Remove the editor before SDK downloads, which may fail or take a while.
  if [[ -e /opt/code-server || -L /opt/code-server \
    || -e /opt/.agent-devstation-code-server-staging || -L /opt/.agent-devstation-code-server-staging \
    || -e /usr/local/bin/code-server || -L /usr/local/bin/code-server ]]; then
    echo 'Uninstalling code-server (editor disabled)' >&2
  else
    echo 'code-server disabled; not installed' >&2
  fi
  rm -f -- /usr/local/bin/code-server
  rm -rf -- /opt/code-server /opt/.agent-devstation-code-server-staging
fi

# SDKs and their selectors belong to dev. Never run SDK installers as root.
chown dev:dev /opt/sdk
if mountpoint -q /var/cache/devstation && [[ $(stat -c %u:%g /var/cache/devstation) != "$dev_uid:$dev_gid" ]]; then
  # A dedicated volume can outlive a change of workstation UID.
  find /var/cache/devstation -xdev -exec chown -h dev:dev {} +
fi
if [[ -d /home/dev/.cache && ! -L /home/dev/.cache && ! -e /home/dev/.cache/.agent-devstation-ownership-v1 ]]; then
  # Older images could leave root-owned files inside a dev-owned cache. Repair
  # the persisted volume once, without walking a large cache on every restart.
  chown -R dev:dev /home/dev/.cache
  touch /home/dev/.cache/.agent-devstation-ownership-v1
  chown dev:dev /home/dev/.cache/.agent-devstation-ownership-v1
fi

"${as_dev[@]}" "$lib/install-sdks.sh" >&2
"${as_dev[@]}" "$lib/install-docker-cli.sh" >&2
HOME=/root "$lib/install-ffmpeg.sh" >&2
HOME=/root "$lib/install-playwright-browser.sh" >&2
if [[ "$editor_enabled" == true ]]; then
  HOME=/root "$lib/install-editor.sh" >&2
fi

# A custom command can keep the workstation running past 03:00 too.
if [[ "$docker_cli_enabled" == true ]]; then
  mkdir -p /run/agent-devstation
  # Keep project and SDK command wrappers out of unattended image removal.
  gosu dev env "PATH=/opt/sdk/docker:$PATH" "$lib/cleanup-docker-images.sh" --watch &
  echo "$!" > "$docker_cleanup_pid"
fi

if [[ $# -gt 0 ]]; then
  exec "${as_dev[@]}" "$@"
fi

if [[ "$cleanup_interval" != 0 ]]; then
  "${as_dev[@]}" "$lib/cleanup-codex-packages.sh" --watch &
fi
"${as_dev[@]}" /usr/local/lib/agent-devstation/maintenance.sh &
if [[ -f /home/dev/.codex/.agent-devstation-remote-control-enabled ]]; then
  echo 'Resuming Codex Remote Control'
  if ! timeout -k 5 60 "${as_dev[@]}" /opt/codex/packages/standalone/current/bin/codex remote-control start; then
    echo 'Codex Remote Control did not start; check the logs and run codex remote-control start after resolving the error' >&2
  fi
fi

rm -f -- /run/agent-devstation/monitor/heartbeat
touch "$ready_file"

if [[ "$editor_enabled" == true ]]; then
  "${as_dev[@]}" /usr/local/bin/devstation monitor &
  if [[ "$editor_auth_mode" == proxy ]]; then
    exec "${as_dev[@]}" /usr/local/bin/code-server --bind-addr 0.0.0.0:8080 --auth none "$workspace_dir"
  fi
  export PASSWORD="$editor_password"
  exec "${as_dev[@]}" /usr/local/bin/code-server --bind-addr 0.0.0.0:8080 --auth password "$workspace_dir"
fi

exec "${as_dev[@]}" /usr/local/bin/devstation monitor
