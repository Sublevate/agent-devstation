#!/bin/bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin

test -f /run/agent-devstation/ready
test -f /run/agent-devstation/monitor/heartbeat
if [[ ${AGENT_DEVSTATION_DOCKER_CLI_ENABLED-false} == true ]]; then
  /usr/local/lib/agent-devstation/cleanup-docker-images.sh --running
fi
if [[ ${1:-} == --live ]]; then
  test -n "$(find /run/agent-devstation/monitor/heartbeat -mmin -3 -print -quit)"
fi
if [[ ${AGENT_DEVSTATION_VSCODE_EDITOR_ENABLED-${VSCODE_EDITOR_ENABLED-false}} == true ]]; then
  # Keep the local probe independent of user curl settings and HTTP proxies.
  curl -q --noproxy '*' --fail --silent --max-time 2 http://127.0.0.1:8080/healthz >/dev/null
fi
