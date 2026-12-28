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
cat > "$work/node/bin/node" <<'SH'
#!/bin/bash
set -eu
case "$1" in
  --version) test ! -e ./project-pin && echo v24.0.1 ;;
  */resolve-node-tools.cjs) jq -er '.["dist-tags"].latest' ;;
  *) exit 1 ;;
esac
SH
cat > "$work/node/bin/npm" <<'SH'
#!/bin/bash
set -eu
bin=$(dirname "$0")
if [[ $1 == --version ]]; then
  package=${0##*/}
  [[ $package != npx ]] || package=npm
  cat "$bin/$package.version"
  exit
fi
[[ $1 == install && ${FAKE_NO_INSTALL:-} != 1 ]]
for arg in "$@"; do
  case "$arg" in
    npm@*) echo "${arg#*@}" > "$bin/npm.version" ;;
    pnpm@*) echo "${arg#*@}" > "$bin/pnpm.version" ;;
  esac
done
[[ ${FAKE_FAIL_INSTALL:-} != 1 ]]
SH
chmod +x "$work/node/bin/"{node,npm}
ln -s npm "$work/node/bin/npx"
ln -s npm "$work/node/bin/pnpm"
tar -cJf "$work/node.tar.xz" -C "$work" node
cat > "$work/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ ${FAKE_NO_NETWORK:-} != 1 ]]
while [[ $# -gt 0 ]]; do
  case $1 in
    https://nodejs.org/dist/index.json)
      echo '[{"version":"v24.0.1"},{"version":"v23.0.0"}]'
      exit ;;
    https://nodejs.org/dist/v23.0.0/*) exit 22 ;;
    https://registry.npmjs.org/npm) printf '{"dist-tags":{"latest":"%s"}}' "${FAKE_NPM:-11.0.0}"; exit ;;
    https://registry.npmjs.org/pnpm) printf '{"dist-tags":{"latest":"%s"}}' "${FAKE_PNPM:-10.0.0}"; exit ;;
    -o) [[ ${FAKE_NO_ARCHIVE:-} != 1 ]]; cp "$(dirname "$0")/node.tar.xz" "$2"; exit ;;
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
mkdir -p /opt/sdk/node/current/lib/node_modules/other-package
touch /opt/sdk/node/current/lib/node_modules/other-package/keep
cd "$work"
touch project-pin
if devstation sdk install node 23; then exit 1; fi
test -f /opt/sdk/node/user-installed
devstation sdk list | grep -E '^node +24.0.1 +selected 24$'
cd /
installer=/usr/local/lib/agent-devstation/install-sdks.sh
test "$(node --version)" = v24.0.1
test "$(npm --version)" = 11.0.0
test "$(pnpm --version)" = 10.0.0
FAKE_NO_NETWORK=1 "$installer"
FAKE_NO_INSTALL=1 FAKE_NO_ARCHIVE=1 "$installer" update
if FAKE_FAIL_INSTALL=1 FAKE_NPM=11.2.0 FAKE_PNPM=10.4.0 "$installer" update; then exit 1; fi
test "$(npm --version)" = 11.0.0
test "$(pnpm --version)" = 10.0.0
FAKE_NO_ARCHIVE=1 FAKE_NPM=11.2.0 FAKE_PNPM=10.4.0 "$installer" update
test "$(npm --version)" = 11.2.0
test "$(npx --version)" = 11.2.0
test "$(pnpm --version)" = 10.4.0
test -f /opt/sdk/node/current/lib/node_modules/other-package/keep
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
