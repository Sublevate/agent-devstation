#!/usr/bin/env bash
# Run as dev in a disposable, SDK-free image. No external downloads.
set -euo pipefail

[[ $(id -u) != 0 && ! -e /opt/sdk/node ]]
test "$(devstation)" = "$(devstation --help)"
for sub in sdk tools codex claude status doctor cleanup update worktree validate checkpoint resume verify retry; do
  help=$(devstation "$sub" --help)
  [[ "$help" == "devstation $sub"* ]]
  test "$help" = "$(devstation help "$sub")"
done
devstation sdk install --help | grep -F 'install NAME VERSION'
devstation tools install -h | grep -F 'install docker|ffmpeg'
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export PATH="$work:$PATH"
mkdir -p "$work/node/bin"
for tool in node npm npx pnpm; do
  printf '%s\n' '#!/bin/sh' 'echo v24.0.1' > "$work/node/bin/$tool"
  chmod +x "$work/node/bin/$tool"
done
# Simulate an SDK that fails its version probe in a project with an incompatible pin.
printf '%s\n' '#!/bin/sh' 'test ! -e ./project-pin || exit 1' 'echo v24.0.1' > "$work/node/bin/node"
tar -cJf "$work/node.tar.xz" -C "$work" node
cat > "$work/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
while [[ $# -gt 0 ]]; do
  case $1 in
    https://nodejs.org/dist/index.json)
      echo '[{"version":"v24.0.1"},{"version":"v23.0.0"}]'
      exit ;;
    https://nodejs.org/dist/v23.0.0/*) exit 22 ;;
    -o) cp "$(dirname "$0")/node.tar.xz" "$2"; exit ;;
  esac
  shift
done
exit 1
SH
chmod +x "$work/curl"
if devstation sdk install node 23; then exit 1; fi
test ! -e /opt/sdk/node
devstation sdk install node 24
touch /opt/sdk/node/user-installed
cd "$work"
touch project-pin
if devstation sdk install node 23; then exit 1; fi
test -f /opt/sdk/node/user-installed
devstation sdk list | grep -E '^node +24.0.1 +selected 24$'
cd /
test "$(node --version)" = v24.0.1
/usr/local/lib/agent-devstation/install-sdks.sh update
test -f /opt/sdk/node/user-installed
if devstation sdk remove ../node; then exit 1; fi
if AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED=true devstation sdk remove node; then exit 1; fi
devstation sdk remove node
test ! -e /opt/sdk/node
export AGENT_DEVSTATION_SDK_NODE=24 AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED=true
/usr/local/lib/agent-devstation/install-sdks.sh
devstation sdk list | grep -E '^node +24.0.1 +selected 24$'
test -x /opt/sdk/node/current/bin/npm
unset AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED
/usr/local/lib/agent-devstation/install-sdks.sh
test ! -e /opt/sdk/node
devstation sdk reset node
test ! -e "$HOME/.local/state/devstation/sdk/node"
test -x /opt/sdk/node/current/bin/node
