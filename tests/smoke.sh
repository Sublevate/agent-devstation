#!/usr/bin/env bash
set -euo pipefail

image=${IMAGE:-agent-devstation:ci}
name="devstation-smoke-$$"
java_name="devstation-java-smoke-$$"
cache_volume="devstation-cache-smoke-$$"
codex_name="devstation-codex-smoke-$$"
optional_name="devstation-optional-tools-smoke-$$"
codex_volume="devstation-codex-home-smoke-$$"
workspace_volume="devstation-workspace-smoke-$$"
nested_workspace_volume="devstation-nested-workspace-smoke-$$"
nested_home_volume="devstation-nested-home-smoke-$$"
proxy_home_volume="devstation-proxy-home-smoke-$$"
trap 'docker rm -f "$name" "$java_name" "$codex_name" "$optional_name" >/dev/null 2>&1 || true; docker volume rm "$cache_volume" "$codex_volume" "$workspace_volume" "$nested_workspace_volume" "$nested_home_volume" "$proxy_home_volume" >/dev/null 2>&1 || true' EXIT
trap 'echo "Smoke test failed at line $LINENO" >&2' ERR

wait_for_editor() {
  local editor_ready=false
  for _ in $(seq 1 "${1:-180}"); do
    if docker exec -u dev "$name" curl -s --max-time 2 -o /dev/null http://127.0.0.1:8080/; then
      editor_ready=true
      break
    fi
    if [[ $(docker inspect -f '{{.State.Running}}' "$name") != true ]]; then
      docker logs "$name"
      return 1
    fi
    sleep 2
  done
  if [[ "$editor_ready" != true ]]; then
    docker logs "$name"
    return 1
  fi
}

check_metrics() {
  docker exec -u dev "$name" bash -ec '
    for _ in {1..30}; do
      if curl -fs --max-time 2 http://127.0.0.1:9090/metrics | grep -q "^devstation_remote_requested 0$"; then exit 0; fi
      sleep 1
    done
    exit 1
  '
}

check_editor_login() {
  docker exec -u dev -e http_proxy=http://127.0.0.1:1 -e no_proxy= -e NO_PROXY= "$name" \
    /usr/local/lib/agent-devstation/healthcheck.sh --live
  docker exec -i -u dev "$name" bash -s <<'SH'
  set -euo pipefail
  expected=$(jq -er '.optional["code-server"].version' /usr/local/share/devstation/build-versions.json)
  [[ $(code-server --version) == "$expected "* ]]
  editor=http://127.0.0.1:8080
  cookie=$(mktemp)
  trap 'rm -f "$cookie"' EXIT
  curl -fsS --max-time 10 -D - -o /dev/null "$editor/" | grep -Fi 'Location: ./login' >/dev/null
  password=${AGENT_DEVSTATION_VSCODE_PASSWORD-${VSCODE_PASSWORD-${PASSWORD-}}}
  curl -fsS --max-time 10 -c "$cookie" -o /dev/null --data-urlencode "password=$password" "$editor/login"
  curl -fsS --max-time 10 -b "$cookie" -D - -o /dev/null "$editor/" | grep -Fi 'Location: ./?folder=/home/dev/workspaces' >/dev/null
SH
}

check_proxy_editor() {
  check_metrics
  docker exec -u dev "$name" /usr/local/lib/agent-devstation/healthcheck.sh --live
  docker exec -i -u dev "$name" bash -s <<'SH'
  set -euo pipefail
  editor=http://127.0.0.1:8080
  work=$(mktemp -d)
  trap 'rm -rf -- "$work"' EXIT
  # A 200 on the login page is not a successful workspace load.
  final=$(curl -fsSL --max-time 30 --max-redirs 3 -D "$work/headers" -o "$work/page" \
    -w '%{response_code} %{url_effective}' "$editor/")
  [[ $final == "200 $editor/?folder=/home/dev/workspaces" ]]
  if grep -Ei '^location: .*login' "$work/headers"; then exit 1; fi
  grep -Fq 'vscode-workbench-web-configuration' "$work/page"

  # Inspect the running editor, not the environment of docker exec.
  pid=$(pgrep -f '^/opt/code-server/lib/node .*--auth none /home/dev/workspaces$')
  test "$(stat -c %u "/proc/$pid")" = "$(id -u dev)"
  test "$(id -u dev)" != 0
  tr '\0' '\n' < "/proc/$pid/environ" > "$work/env"
  if grep -Eq '^(PASSWORD|HASHED_PASSWORD|VSCODE_PASSWORD|AGENT_DEVSTATION_VSCODE_PASSWORD)=' "$work/env"; then
    echo 'Proxy editor inherited a password variable' >&2
    exit 1
  fi
SH
}

restart_with_editor() {
  local before after
  # A hard interruption can leave extraction files beside an otherwise complete
  # editor installation. Startup must clear them without downloading again.
  docker exec -u root "$name" mkdir -p /opt/.agent-devstation-code-server-staging
  before=$(docker logs "$name" 2>&1 | grep -c '^Installing ')
  echo 'Restarting with installed SDKs and editor'
  docker restart "$name" >/dev/null
  wait_for_editor
  after=$(docker logs "$name" 2>&1 | grep -c '^Installing ')
  [[ "$before" == "$after" ]] || { echo 'Restart downloaded an SDK, editor or browser again' >&2; exit 1; }
  docker exec -u dev "$name" test ! -e /opt/.agent-devstation-code-server-staging
  docker logs "$name" 2>&1 | grep '^Removing incomplete code-server download$' >/dev/null
  docker logs "$name" 2>&1 | grep '^Found code-server .*; already installed$' >/dev/null
}

wait_for_writable_node() {
  local container_name=${1:-$name}
  for _ in $(seq 1 60); do
    # Node can work while the entrypoint is still checking other tools.
    # Wait for it to finish before breaking or repairing the next tool.
    if docker exec "$container_name" /usr/local/lib/agent-devstation/healthcheck.sh >/dev/null 2>&1 &&
       docker exec -u dev "$container_name" bash -c 'npm --version >/dev/null && npx --version >/dev/null && pnpm --version >/dev/null && test -w /opt/sdk/node/current/bin && test -w /opt/sdk/node/current/lib/node_modules' >/dev/null 2>&1; then
      return 0
    fi
    if [[ $(docker inspect -f '{{.State.Running}}' "$container_name") != true ]]; then
      docker logs "$container_name"
      return 1
    fi
    sleep 2
  done
  docker logs "$container_name"
  return 1
}

# The time zone is a required deployment choice, including when the watcher is off.
if output=$(docker run --rm -e AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS=0 "$image" true 2>&1); then
  echo 'Startup accepted a missing cleanup time zone' >&2
  exit 1
fi
[[ "$output" == *'AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE is required'* ]] || { echo "$output" >&2; exit 1; }
if output=$(docker run --rm -e AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE=Invalid/Zone "$image" true 2>&1); then
  echo 'Startup accepted an invalid cleanup time zone' >&2
  exit 1
fi
[[ "$output" == *'Invalid AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE'* ]] || { echo "$output" >&2; exit 1; }
if AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE='' docker compose config -q >/dev/null 2>&1; then
  echo 'Compose accepted an empty cleanup time zone' >&2
  exit 1
fi
export AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE=UTC
# Test the shipped default independently of the caller's shell and .env file.
python_sdk=$(env -u AGENT_DEVSTATION_SDK_PYTHON docker compose --env-file /dev/null config --format json |
  jq -er '.services["agent-devstation"].environment.AGENT_DEVSTATION_SDK_PYTHON')
[[ "$python_sdk" == 3.15 ]]
AGENT_DEVSTATION_SDK_PYTHON='' docker compose --env-file /dev/null config --format json |
  jq -e '.services["agent-devstation"].environment.AGENT_DEVSTATION_SDK_PYTHON == ""' >/dev/null
# The host that runs Compose must never become the implicit cleanup target.
DOCKER_HOST=unix:///tmp/host.sock AGENT_DEVSTATION_DOCKER_HOST='' docker compose config --format json |
  jq -e '.services["agent-devstation"].environment.DOCKER_HOST == ""' >/dev/null
AGENT_DEVSTATION_DOCKER_CLI_ENABLED=true AGENT_DEVSTATION_DOCKER_HOST=unix:///tmp/project.sock docker compose config --format json |
  jq -e '.services["agent-devstation"].environment | .DOCKER_HOST == "unix:///tmp/project.sock" and .AGENT_DEVSTATION_DOCKER_CLI_ENABLED == "true"' >/dev/null
run_workstation() {
  docker run -e AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE "$@"
}

# Match the chart's capabilities. PID 1 must be able to stop its child after
# gosu changes users, and the child must run without effective capabilities.
pod_security=(--security-opt no-new-privileges --cap-drop ALL
  --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER --cap-add KILL --cap-add SETGID --cap-add SETUID)
run_workstation -d --name "$name" --network none "${pod_security[@]}" "$image" bash -ec '
  test "$(id -un)" = dev
  grep -Eq "^CapEff:[[:space:]]+0+$" "/proc/$$/status"
  trap "echo received-TERM; exit 0" TERM
  touch /tmp/ready-for-stop
  while true; do sleep 2; done
' >/dev/null
for _ in {1..30}; do
  if docker exec "$name" test -f /tmp/ready-for-stop 2>/dev/null; then break; fi
  sleep 1
done
docker exec "$name" test -f /tmp/ready-for-stop
docker stop -t 10 "$name" >/dev/null
docker logs "$name" 2>&1 | grep -Fx received-TERM >/dev/null
test "$(docker inspect -f '{{.State.ExitCode}}' "$name")" = 0
docker rm "$name" >/dev/null

if output=$(run_workstation --rm --network none -e AGENT_DEVSTATION_DOCKER_CLI_ENABLED=true "$image" true 2>&1); then
  echo 'Image cleanup accepted an implicit Docker endpoint' >&2
  exit 1
fi
[[ "$output" == *'requires an explicit DOCKER_HOST'* ]] || { echo "$output" >&2; exit 1; }
if output=$(run_workstation --rm --network none -e AGENT_DEVSTATION_DOCKER_CLI_ENABLED=true \
    -e DOCKER_HOST=unix:///tmp/test.sock -e AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED=false "$image" true 2>&1); then
  echo 'Docker accepted disabled cleanup' >&2
  exit 1
fi
[[ "$output" == *'Image cleanup is mandatory'* ]] || { echo "$output" >&2; exit 1; }

# A custom command must also get the cleanup worker. Stub only the Docker
# download in this isolated container. The full client is exercised below.
run_workstation --rm --network none --entrypoint bash \
  -e AGENT_DEVSTATION_DOCKER_CLI_ENABLED=true -e DOCKER_HOST=unix:///tmp/devstation-fixture.sock \
  "$image" -ec '
    lib=/usr/local/lib/agent-devstation
    ln -sf /bin/true "$lib/install-docker-cli.sh"
    exec "$lib/entrypoint.sh" "$lib/cleanup-docker-images.sh" --running
  '

bash tests/codex-wrapper.sh
docker run --rm -i --entrypoint bash "$image" -es <<'SH'
  jq -e --arg revision "$DEVSTATION_REVISION" --arg arch "$(dpkg --print-architecture)" \
    --arg kubectl "$(kubectl version --client -o json | jq -r .clientVersion.gitVersion)" \
    --arg helm "$(helm version --template "{{.Version}}")" \
    --arg ffmpeg "$(dpkg-query -W -f='${Version}' ffmpeg)" '
    .revision == $revision and .platform == ("linux/" + $arch) and
    (.optional["code-server"].version | test("^[0-9]+[.][0-9]+[.][0-9]+$")) and
    (.optional["code-server"].sha256 | test("^[0-9a-f]{64}$")) and
    .versions.kubectl == ($kubectl | ltrimstr("v")) and
    .versions.helm == ($helm | ltrimstr("v")) and .versions.ffmpeg == $ffmpeg and
    ([.versions.codex,.versions.claude,.versions.gh,.versions.uv] | all(length > 0)) and
    (.downloads | length == 8) and
    all(.downloads[]; (.sha256 | test("^[0-9a-f]{64}$")) and (.url | startswith("https://")))
    ' /usr/local/share/devstation/build-versions.json
SH
run_workstation --rm -i "$image" bash -s < tests/cli-management.sh
run_workstation --rm -i "$image" bash -s < tests/projects.sh
docker run --rm -i --entrypoint /opt/devstation/bin/python "$image" - /usr/local/bin/devstation < tests/monitor.py

# The simple Compose path retains Docker's default security filters. The
# optional sandboxed path needs the options below; test that path separately.
test "$(docker compose config --format json | jq -r '.services["agent-devstation"].security_opt // [] | length')" = 0
docker compose config --format json | jq -e '.services["agent-devstation"].volumes | any(.target == "/home/dev/workspaces")' >/dev/null
run_workstation --rm "$image" bash -lc 'test -x /usr/bin/bwrap'
profile=$(mktemp)
bash scripts/seccomp.sh > "$profile"
test "$(run_workstation --rm --security-opt seccomp="$profile" --security-opt apparmor=unconfined "$image" \
  codex sandbox -c 'sandbox_mode="read-only"' /bin/sh -lc 'cd "$HOME" && pwd -P')" = /home/dev
if run_workstation --rm --security-opt seccomp="$profile" --security-opt apparmor=unconfined "$image" \
  codex sandbox -c 'sandbox_mode="read-only"' /bin/sh -lc 'touch /home/dev/workspaces/codex-read-only-probe' >/dev/null 2>&1; then
  echo 'Codex read-only sandbox allowed a workspace write' >&2
  exit 1
fi

rm -f "$profile"
run_workstation --rm "$image" bash -ec 'kubectl version --client && helm version && kustomize version && argocd version --client && talosctl version --client && yq --version && for tool in kubectx kubens dig ip nc openssl envsubst file lsof strace pdfinfo tini python3; do command -v "$tool" || exit 1; done; command -v magick || command -v convert'
# Compose can create ./workspaces as an empty root-owned bind source on Linux.
# The image must make that mount writable without taking over existing files.
docker volume create "$workspace_volume" >/dev/null
docker run --rm --mount "type=volume,src=$workspace_volume,dst=/home/dev/workspaces,volume-nocopy" --entrypoint bash "$image" -lc \
  'chown root:root /home/dev/workspaces; chmod 755 /home/dev/workspaces; mkdir -m 0700 /home/dev/workspaces/lost+found'
run_workstation --rm --mount "type=volume,src=$workspace_volume,dst=/home/dev/workspaces,volume-nocopy" "$image" bash -lc \
  'test "$HOME" = /home/dev && test -w "$HOME" && test -w /home/dev/workspaces && git init -q --bare /tmp/smoke-origin.git && git clone -q /tmp/smoke-origin.git /home/dev/workspaces/Watchtower && test -d /home/dev/workspaces/Watchtower/.git'
docker run --rm --mount "type=volume,src=$workspace_volume,dst=/home/dev/workspaces,volume-nocopy" --entrypoint bash "$image" -lc \
  'chown root:root /home/dev/workspaces'
if output=$(run_workstation --rm -e AGENT_DEVSTATION_UID=1234 -e AGENT_DEVSTATION_GID=1234 \
  --mount "type=volume,src=$workspace_volume,dst=/home/dev/workspaces,volume-nocopy" "$image" true 2>&1); then
  echo 'Nonempty root-owned workspace was accepted unexpectedly' >&2
  exit 1
fi
[[ "$output" == *'/home/dev/workspaces is not writable by dev'* ]] || { echo "$output" >&2; exit 1; }
docker run --rm --mount "type=volume,src=$workspace_volume,dst=/home/dev/workspaces,volume-nocopy" --entrypoint bash "$image" -lc \
  'test "$(stat -c %u /home/dev/workspaces)" = 0 && test "$(stat -c %u /home/dev/workspaces/Watchtower)" = 1000 && test "$(stat -c %u /home/dev/workspaces/lost+found)" = 0'

# The Compose layout nests a project mount under the persisted home volume.
docker volume create "$nested_home_volume" >/dev/null
docker volume create "$nested_workspace_volume" >/dev/null
run_workstation --rm --mount "type=volume,src=$nested_home_volume,dst=/home/dev" \
  --mount "type=volume,src=$nested_workspace_volume,dst=/home/dev/workspaces,volume-nocopy" "$image" bash -lc \
  'test "$PWD" = /home/dev/workspaces && test -w "$HOME/workspaces" && test -w "$HOME/.codex"'
# Changing the dev UID must repair the home volume without taking ownership of
# existing project files in the nested workspace mount.
run_workstation --rm --mount "type=volume,src=$nested_workspace_volume,dst=/home/dev/workspaces,volume-nocopy" \
  --entrypoint bash "$image" -lc \
  'mkdir -p /home/dev/workspaces/project && touch /home/dev/workspaces/project/existing && chown -R 1000:1000 /home/dev/workspaces/project && chown 1234:1234 /home/dev/workspaces'
run_workstation --rm -e AGENT_DEVSTATION_UID=1234 -e AGENT_DEVSTATION_GID=1234 \
  --mount "type=volume,src=$nested_home_volume,dst=/home/dev" \
  --mount "type=volume,src=$nested_workspace_volume,dst=/home/dev/workspaces,volume-nocopy" "$image" bash -lc \
  'test "$(id -u):$(id -g)" = 1234:1234 && test -w "$HOME" && test -w "$HOME/workspaces" && test "$(stat -c %u:%g "$HOME/workspaces/project/existing")" = 1000:1000'

# A home volume created by an older image can contain root-owned uv cache files
# even when the cache directory itself belongs to dev.
docker volume create "$cache_volume" >/dev/null
docker run --rm -v "$cache_volume:/home/dev" --entrypoint bash "$image" -lc \
  'mkdir -p /home/dev/.cache/uv; chown dev:dev /home/dev/.cache; touch /home/dev/.cache/uv/root-owned'
run_workstation --rm -v "$cache_volume:/home/dev" "$image" bash -lc \
  'test -w /home/dev/.cache/uv/root-owned && test -f /home/dev/.cache/.agent-devstation-ownership-v1'
# A dedicated cache volume must remain writable when a deployment changes UID.
run_workstation --rm -v "$cache_volume:/var/cache/devstation" "$image" bash -ec \
  'mkdir -p /var/cache/devstation/npm/_logs && touch /var/cache/devstation/npm/_logs/file'
run_workstation --rm -e AGENT_DEVSTATION_UID=1234 -e AGENT_DEVSTATION_GID=1234 -v "$cache_volume:/var/cache/devstation" "$image" \
  test -w /var/cache/devstation/npm/_logs/file
run_workstation --rm -e AGENT_DEVSTATION_UID=1234 -e AGENT_DEVSTATION_GID=1234 "$image" bash -lc \
  'test "$(id -u):$(id -g)" = 1234:1234 && test -w /home/dev/.codex && test -w /home/dev/workspaces'
run_workstation --rm -e AGENT_DEVSTATION_UID=33 -e AGENT_DEVSTATION_GID=20 "$image" bash -lc \
  'test "$(id -u):$(id -g)" = 33:20 && test -w /home/dev/.codex && test -w /home/dev/workspaces'

run_workstation -d --name "$name" -e AGENT_DEVSTATION_VSCODE_EDITOR_ENABLED=false "$image" >/dev/null
for _ in {1..30}; do
  if docker exec "$name" /usr/local/lib/agent-devstation/healthcheck.sh; then break; fi
  sleep 1
done
docker exec "$name" /usr/local/lib/agent-devstation/healthcheck.sh
sleep 3
docker exec -u dev "$name" devstation checkpoint test "Checking rollout"
docker exec -u dev "$name" devstation resume test | jq -e '.summary=="Checking rollout"'
docker exec "$name" /usr/local/lib/agent-devstation/healthcheck.sh --live
docker exec -u dev "$name" devstation status | grep 'Workstation ready'
docker exec -u dev "$name" bash -c '! nc -z 127.0.0.1 9090'
docker exec -u dev "$name" devstation tools list | grep 'kubectl'
docker exec -u dev "$name" devstation tools install ffmpeg
docker exec -i -u dev "$name" bash -s < tests/ffmpeg-functional.sh
docker exec -u dev "$name" devstation cleanup
docker exec -u dev "$name" devstation codex status
docker exec -u dev "$name" touch -d '5 minutes ago' /run/agent-devstation/monitor/heartbeat
if docker exec "$name" /usr/local/lib/agent-devstation/healthcheck.sh --live; then exit 1; fi
docker exec -u dev "$name" touch /run/agent-devstation/monitor/heartbeat
docker exec -u dev "$name" devstation sdk list
if docker exec -u dev "$name" devstation sdk install node 24.x; then exit 1; fi
docker exec -u dev "$name" bash -lc 'codex --version && claude --version && gh --version && ! command -v code-server'
# Optional tools are absent unless selected.
docker exec -u dev "$name" bash -lc \
  '! command -v docker && ! command -v dockerd && command -v ffmpeg && command -v ffprobe && test -L /opt/playwright-browsers && test -w "$PLAYWRIGHT_BROWSERS_PATH" && touch "$PLAYWRIGHT_BROWSERS_PATH/project-cache-probe"'
docker exec -u root "$name" /usr/local/lib/agent-devstation/install-playwright-browser.sh
docker exec -u dev "$name" test -f /home/dev/.cache/ms-playwright/project-cache-probe
docker exec -u dev "$name" bash -lc '
  set -euo pipefail
  codex login --help | grep -- "--device-auth" >/dev/null
  codex login --help | grep -- "--with-api-key" >/dev/null
  codex remote-control --help | grep "pair" >/dev/null
  claude auth --help | grep "login" >/dev/null
  claude --help | grep -- "--remote-control" >/dev/null
'
docker exec -u dev "$name" bash -lc 'for sdk in python pip3 node npm npx corepack dotnet java javac go gofmt rustc cargo rustup; do if command -v "$sdk" >/dev/null; then echo "Unexpected SDK command: $sdk" >&2; exit 1; fi; done'
docker exec -u dev "$name" bash -lc '! curl -s --max-time 1 -o /dev/null http://127.0.0.1:8080/'
docker rm -f "$name" >/dev/null

# The home volume retains Codex daemon state and the user's start choice, but
# its package under /opt/codex belongs to the disposable container layer. A
# recreated container must bootstrap the package and resume Remote Control.
docker volume create "$codex_volume" >/dev/null
for generation in 1 2; do
  run_workstation -d --name "$codex_name" -v "$codex_volume:/home/dev" "$image" >/dev/null
  if [[ "$generation" == 1 ]]; then
    docker exec -u dev "$codex_name" bash -lc '
    set -euo pipefail
    status=0
    timeout 60s codex remote-control start >/tmp/codex-remote-start.log 2>&1 || status=$?
    [[ "$status" == 0 || "$status" == 1 ]] || { cat /tmp/codex-remote-start.log; exit 1; }
    test -x /home/dev/.codex/packages/app-server-daemon/current/bin/codex
    test -S /home/dev/.codex/app-server-control/app-server-control.sock
    devstation codex status | grep -E "^Remote Control (disabled|connecting|connected|errored) "
    touch /home/dev/.codex/.agent-devstation-remote-control-enabled
  '
  else
    # This polling shell exits explicitly; use a non-login shell so Ubuntu's
    # logout hook cannot replace its success status under set -e.
    docker exec -u dev "$codex_name" bash -c '
      set -euo pipefail
      for _ in $(seq 1 60); do
        test -S /home/dev/.codex/app-server-control/app-server-control.sock && exit 0
        sleep 1
      done
      exit 1
    '
    docker logs "$codex_name" 2>&1 | grep 'Resuming Codex Remote Control' >/dev/null
  fi
  docker rm -f "$codex_name" >/dev/null
done

if run_workstation --rm -e AGENT_DEVSTATION_SDK_NODE=24.x "$image" true >/dev/null 2>&1; then
  echo 'Version syntax accepted .x unexpectedly' >&2
  exit 1
fi
reject_editor() {
  local expected=$1 output
  shift
  if output=$(run_workstation --rm --network none -e AGENT_DEVSTATION_VSCODE_EDITOR_ENABLED=true \
      "$@" "$image" true 2>&1); then
    echo "Expected startup to fail with $expected" >&2
    exit 1
  fi
  [[ "$output" == *"$expected"* ]] || { echo "$output" >&2; exit 1; }
}
reject_editor 'AGENT_DEVSTATION_VSCODE_PASSWORD is required'
reject_editor 'AGENT_DEVSTATION_VSCODE_PASSWORD is required' -e AGENT_DEVSTATION_VSCODE_AUTH_MODE=password
for mode in '' none Proxy proxxy; do
  reject_editor 'AGENT_DEVSTATION_VSCODE_AUTH_MODE must be password or proxy' \
    -e "AGENT_DEVSTATION_VSCODE_AUTH_MODE=$mode" -e AGENT_DEVSTATION_VSCODE_PASSWORD=unused
done
for key in AGENT_DEVSTATION_VSCODE_PASSWORD VSCODE_PASSWORD PASSWORD HASHED_PASSWORD; do
  reject_editor "Remove $key" -e AGENT_DEVSTATION_VSCODE_AUTH_MODE=proxy \
    -e AGENT_DEVSTATION_VSCODE_PASSWORD= -e "$key=conflict"
done

# No host port is published. Start with a new home, then reuse code-server's
# saved configuration on restart. Even empty password variables must be absent.
run_workstation -d --name "$name" "${pod_security[@]}" -v "$proxy_home_volume:/home/dev" \
  -e AGENT_DEVSTATION_VSCODE_EDITOR_ENABLED=true -e AGENT_DEVSTATION_VSCODE_AUTH_MODE=proxy \
  -e AGENT_DEVSTATION_VSCODE_PASSWORD= -e VSCODE_PASSWORD= -e PASSWORD= -e HASHED_PASSWORD= \
  -e DEVSTATION_METRICS=true "$image" >/dev/null
wait_for_editor 300
check_proxy_editor
docker exec -u dev "$name" test -s /home/dev/.config/code-server/config.yaml
restart_with_editor
check_proxy_editor
docker rm -f "$name" >/dev/null
echo 'Proxy editor opened the workspace on fresh start and restart'

if output=$(run_workstation --rm -e AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED=true \
  -e PLAYWRIGHT_BROWSERS_PATH=/tmp/project-browsers "$image" true 2>&1); then
  echo 'Shared Chromium accepted a conflicting browser cache unexpectedly' >&2
  exit 1
fi
[[ "$output" == *'PLAYWRIGHT_BROWSERS_PATH must be /opt/playwright-browsers'* ]] || { echo "$output" >&2; exit 1; }

# Temurin's range API can return 21.0.12.1 when asked for 21.0.12. Verify
# that an exact selector works even with a JVM options notice before the version.
run_workstation -d --name "$java_name" -e AGENT_DEVSTATION_SDK_JAVA=21.0.12 \
  -e JAVA_TOOL_OPTIONS=-Xmx128m "$image" >/dev/null
ready=false
for _ in $(seq 1 120); do
  if docker logs "$java_name" 2>&1 | grep '^java 21.0.12 ready$' >/dev/null; then ready=true; break; fi
  if [[ $(docker inspect -f '{{.State.Running}}' "$java_name") != true ]]; then docker logs "$java_name"; exit 1; fi
  sleep 2
done
[[ "$ready" == true ]] || { docker logs "$java_name"; exit 1; }
docker exec -u dev "$java_name" bash -lc 'java -version 2>&1 | grep -q "^openjdk version \"21.0.12\""'
docker exec -u dev "$java_name" devstation sdk list | grep -E '^java +21[.]0[.]12 +selected 21[.]0[.]12$'
docker rm -f "$java_name" >/dev/null

# Exercise the default SDKs with Chromium, metrics and the authenticated editor.
echo "Checking Python $python_sdk, Node 24, Chromium and the editor together"
run_workstation -d --name "$name" --shm-size=1g "${pod_security[@]}" \
  -e DEVSTATION_METRICS=true -e AGENT_DEVSTATION_FFMPEG_ENABLED=true \
  -e AGENT_DEVSTATION_SDK_PYTHON="$python_sdk" -e AGENT_DEVSTATION_SDK_NODE=24 \
  -e AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED=true \
  -e AGENT_DEVSTATION_VSCODE_EDITOR_ENABLED=true -e AGENT_DEVSTATION_VSCODE_PASSWORD=smoke-only-password \
  "$image" >/dev/null
wait_for_editor 300
for startup in initial restart; do
  if [[ "$startup" == restart ]]; then
    restart_with_editor
    docker logs "$name" 2>&1 | grep '^Found Playwright Chromium .*; already installed$' >/dev/null
  fi
  wait_for_writable_node
  docker exec -u dev "$name" bash -ec '
    [[ $(command -v python3) == /opt/sdk/python/current/bin/python3 ]]
    [[ $(python3 --version) == "Python $AGENT_DEVSTATION_SDK_PYTHON."* ]]
    python3 -m pip --version
    [[ $(node --version) == v24.* ]]
    command -v ffmpeg
    command -v ffprobe
  '
  check_editor_login
  check_metrics
  docker exec -i -u dev "$name" bash -s < tests/playwright-functional.sh
done
docker rm -f "$name" >/dev/null

run_workstation -d --name "$name" \
  -e AGENT_DEVSTATION_SDK_PYTHON="$python_sdk" -e AGENT_DEVSTATION_SDK_NODE=24 -e AGENT_DEVSTATION_SDK_DOTNET=10 \
  -e AGENT_DEVSTATION_SDK_JAVA=21 -e AGENT_DEVSTATION_SDK_GO=1.24 -e AGENT_DEVSTATION_SDK_RUST=1.85 \
  -e VSCODE_EDITOR_ENABLED=true -e VSCODE_PASSWORD=smoke-only-password -e AGENT_DEVSTATION_VSCODE_AUTH_MODE=password \
  "$image" >/dev/null

ready=false
for _ in $(seq 1 180); do
  if docker logs "$name" 2>&1 | grep 'rust .* ready' >/dev/null; then ready=true; break; fi
  if [[ $(docker inspect -f '{{.State.Running}}' "$name") != true ]]; then docker logs "$name"; exit 1; fi
  sleep 10
done
[[ "$ready" == true ]] || { docker logs "$name"; exit 1; }

wait_for_editor

echo 'Checking SDK commands and editor login'
docker exec -u dev "$name" bash -lc 'python3 --version && pnpm --version && node --version && dotnet --version && java -version && go version && rustc --version && cargo --version && test "$JAVA_HOME" = /opt/sdk/java/current && test "$DOTNET_ROOT" = /opt/sdk/dotnet/current'
docker exec -i -u dev -e DOTNET_CLI_TELEMETRY_OPTOUT=1 "$name" bash -s < tests/sdk-functional.sh
check_editor_login
restart_with_editor

# A failed download can leave the current path without a working command. The
# next start must repair it instead of entering a permanent restart loop.
docker exec -u root "$name" mv /opt/sdk/node/current/bin/pnpm /opt/sdk/node/current/bin/pnpm.incomplete
docker restart "$name" >/dev/null
wait_for_writable_node
docker logs "$name" 2>&1 | grep '^Removing incomplete node installation$' >/dev/null

# An interrupted install can also leave a version directory before the
# current link is created. Startup must clear that partial directory.
docker exec -u root "$name" rm /opt/sdk/node/current
docker restart "$name" >/dev/null
wait_for_writable_node
repairs=$(docker logs "$name" 2>&1 | grep -c '^Removing incomplete node installation$')
[[ "$repairs" -ge 2 ]] || { echo 'Missing-current recovery did not clear the partial SDK' >&2; exit 1; }

# Go can still report its version when extraction stopped before its source
# tree was complete. Without the completion marker, startup must reinstall it.
docker exec -u root "$name" mv /opt/sdk/go/current/src /opt/sdk/go/current/src.incomplete
docker exec -u root "$name" mv /opt/sdk/go/.agent-devstation-complete /opt/sdk/go/.agent-devstation-incomplete
docker restart "$name" >/dev/null
wait_for_editor
docker exec -u dev "$name" bash -lc 'test -d /opt/sdk/go/current/src && test -f /opt/sdk/go/.agent-devstation-complete && go version'
docker logs "$name" 2>&1 | grep '^Removing incomplete go installation$' >/dev/null

# A changed selector replaces the installed version, and an empty selector
# removes it, even before a Compose recreation discards the container layer.
replacement=$(docker exec -u dev "$name" devstation sdk install node 22)
[[ "$replacement" == *'Uninstalling node '* && "$replacement" == *'Installing node 22'* ]] || { echo "$replacement" >&2; exit 1; }
docker exec -u dev "$name" bash -lc 'node --version | grep -q "^v22\."'
removal=$(docker exec -u dev "$name" devstation sdk remove node)
[[ "$removal" == *'Uninstalling node (not selected)'* ]] || { echo "$removal" >&2; exit 1; }
docker exec -u dev "$name" bash -lc '! command -v node && test ! -e /opt/sdk/node && python3 -m pip --version && dotnet --version'
docker restart "$name" >/dev/null
wait_for_editor
docker exec -u dev "$name" bash -lc '! command -v node'
docker exec -u dev "$name" devstation sdk reset node
docker exec -u dev "$name" bash -lc 'node --version | grep -q "^v24\." && pnpm --version'

docker rm -f "$name" >/dev/null
run_workstation -d --name "$name" -e DEVSTATION_METRICS=true \
  -e AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS=600 -v "$cache_volume:/var/cache/devstation" "$image" >/dev/null
check_metrics
# The cache worker may finish after the monitor's first update.
docker exec -u dev "$name" bash -ec '
  for _ in {1..45}; do
    metrics=$(curl -fs --max-time 2 http://127.0.0.1:9090/metrics)
    if [[ $(grep -Ec "^devstation_cleanup_(last|next)_run_timestamp_seconds[{]cleanup=\"(codex_packages|cache)\"[}] [1-9][0-9]*$" <<< "$metrics") == 4 ]]; then
      exit 0
    fi
    sleep 1
  done
  exit 1
'
docker exec -u dev "$name" bash -lc 'for sdk in python pip3 node npm npx corepack dotnet java javac go gofmt rustc cargo rustup code-server; do ! command -v "$sdk" || exit 1; done; test ! -e /opt/code-server'

# Selected tools install at startup and work as dev. A project-owned Playwright
# package must be able to launch the shared Chromium binary. Node 26 must start
# successfully even though its official archive no longer includes Corepack.
run_workstation -d --name "$optional_name" --shm-size=1g \
  -e AGENT_DEVSTATION_SDK_NODE=26 \
  -e AGENT_DEVSTATION_DOCKER_CLI_ENABLED=true \
  -e DOCKER_HOST=unix:///tmp/devstation-fixture.sock \
  -e AGENT_DEVSTATION_FFMPEG_ENABLED=true \
  -e AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED=true \
  "$image" >/dev/null
optional_ready=false
for _ in $(seq 1 300); do
  if docker exec "$optional_name" /usr/local/lib/agent-devstation/healthcheck.sh 2>/dev/null; then optional_ready=true; break; fi
  if [[ $(docker inspect -f '{{.State.Running}}' "$optional_name") != true ]]; then docker logs "$optional_name"; exit 1; fi
  sleep 2
done
[[ "$optional_ready" == true ]] || { docker logs "$optional_name"; exit 1; }
docker exec -u dev "$optional_name" /usr/local/lib/agent-devstation/cleanup-docker-images.sh --running
docker exec -u dev "$optional_name" devstation tools install docker
wait_for_writable_node "$optional_name"
docker exec -u dev "$optional_name" bash -lc \
  'node --version | grep -q "^v26\." && test -f /opt/sdk/node/.agent-devstation-complete'
docker exec -u dev "$optional_name" bash -lc \
  'docker --version && docker compose version && docker buildx version && ffmpeg -version && ffprobe -version && find /opt/playwright-browsers -type f -name ffmpeg-linux -executable -print -quit | grep -q . && test "$PLAYWRIGHT_BROWSERS_PATH" = /opt/playwright-browsers && ! command -v playwright && ! command -v playwright-core'
docker exec -i -u dev "$optional_name" bash -s < tests/ffmpeg-functional.sh
docker exec -i -u dev "$optional_name" bash -s < tests/playwright-functional.sh

# A restart reuses complete installations and clears interrupted downloads.
docker exec -u root "$optional_name" mkdir -p /opt/sdk/.docker-staging /opt/.agent-devstation-playwright-staging
before=$(docker logs "$optional_name" 2>&1 | grep -c '^Installing \(node\|Docker CLI\|FFmpeg\|Playwright Chromium\) ')
docker restart "$optional_name" >/dev/null
reused=false
for _ in $(seq 1 60); do
  if docker exec "$optional_name" /usr/local/lib/agent-devstation/healthcheck.sh 2>/dev/null; then reused=true; break; fi
  if [[ $(docker inspect -f '{{.State.Running}}' "$optional_name") != true ]]; then docker logs "$optional_name"; exit 1; fi
  sleep 2
done
[[ "$reused" == true ]] || { docker logs "$optional_name"; exit 1; }
after=$(docker logs "$optional_name" 2>&1 | grep -c '^Installing \(node\|Docker CLI\|FFmpeg\|Playwright Chromium\) ')
[[ "$before" == "$after" ]] || { echo 'Restart downloaded Node or optional tools again' >&2; exit 1; }
docker logs "$optional_name" 2>&1 | grep '^Found node 26\..*; already installed$' >/dev/null
docker logs "$optional_name" 2>&1 | grep '^Found FFmpeg .* with H.264/AAC MP4 support; already installed$' >/dev/null
docker exec -u dev "$optional_name" bash -lc \
  'test ! -e /opt/sdk/.docker-staging && test ! -e /opt/.agent-devstation-playwright-staging'

# Optional Corepack must not weaken validation of required Node commands.
# Losing npx still needs a fresh installation on the next startup.
docker exec -u root "$optional_name" mv /opt/sdk/node/current/bin/npx /opt/sdk/node/current/bin/npx.incomplete
docker restart "$optional_name" >/dev/null
wait_for_writable_node "$optional_name"
docker logs "$optional_name" 2>&1 | grep '^Removing incomplete node installation$' >/dev/null

# The full browser remaining must not hide a missing headless shell.
docker exec -u root "$optional_name" bash -lc '
  set -euo pipefail
  binary=$(find /opt/playwright-browsers -type f -name chrome-headless-shell -print -quit)
  test -n "$binary"
  rm -- "$binary"
  # Simulate the unfinished dpkg journal left by an interrupted dependency
  # install, and confirm that APT really refuses to proceed before recovery.
  touch /var/lib/dpkg/updates/0000
  if apt-get install -y --no-install-recommends ca-certificates > /tmp/interrupted-apt.log 2>&1; then
    echo "APT unexpectedly accepted an interrupted dpkg journal" >&2
    exit 1
  fi
  grep -q "dpkg was interrupted" /tmp/interrupted-apt.log
  HOME=/root /usr/local/lib/agent-devstation/install-playwright-browser.sh
  test ! -e /var/lib/dpkg/updates/0000
'
docker exec -i -u dev "$optional_name" bash -s < tests/playwright-functional.sh
docker exec -u root "$optional_name" mv /usr/bin/ffmpeg /usr/bin/ffmpeg.incomplete
docker exec -u root "$optional_name" /usr/local/lib/agent-devstation/install-ffmpeg.sh
docker exec -i -u dev "$optional_name" bash -s < tests/ffmpeg-functional.sh
docker exec -u dev "$optional_name" bash -lc \
  'mkdir -p /home/dev/.cache/ms-playwright && touch /home/dev/.cache/ms-playwright/project-cache-probe'
docker exec -u root -e AGENT_DEVSTATION_DOCKER_CLI_ENABLED=false "$optional_name" /usr/local/lib/agent-devstation/install-docker-cli.sh
# Disabling full FFmpeg must recover an interrupted dpkg journal before
# removing the package, while leaving Playwright's private helper intact.
docker exec -u root "$optional_name" touch /var/lib/dpkg/updates/0000
docker exec -u root -e AGENT_DEVSTATION_FFMPEG_ENABLED=false "$optional_name" /usr/local/lib/agent-devstation/install-ffmpeg.sh
docker exec -u root "$optional_name" test ! -e /var/lib/dpkg/updates/0000
docker exec -u dev "$optional_name" bash -lc \
  '! command -v ffmpeg && ! command -v ffprobe && find /opt/playwright-browsers -type f -name ffmpeg-linux -executable -print -quit | grep -q .'
docker exec -u root -e AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED=false "$optional_name" /usr/local/lib/agent-devstation/install-playwright-browser.sh
docker exec -u dev "$optional_name" bash -lc \
  '! command -v docker && ! command -v ffmpeg && ! command -v ffprobe && test ! -e /opt/sdk/docker && test -L /opt/playwright-browsers && test -w "$PLAYWRIGHT_BROWSERS_PATH" && test -f "$PLAYWRIGHT_BROWSERS_PATH/project-cache-probe" && test ! -e "$PLAYWRIGHT_BROWSERS_PATH/.agent-devstation-installer"'

docker exec -u dev "$optional_name" devstation tools install ffmpeg
docker exec -i -u dev "$optional_name" bash -s < tests/ffmpeg-functional.sh
echo 'Agent Devstation smoke suite completed successfully.'
