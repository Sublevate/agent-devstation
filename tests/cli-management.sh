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
if output=$(devstation tools install docker 2>&1); then
  echo 'Docker installed without a scheduled cleanup worker' >&2
  exit 1
fi
[[ "$output" == *'Docker requires daily image cleanup'* ]]
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export PATH="$work:$PATH"
mkdir -p "$work/node/bin" "$work/node/lib/node_modules/pnpm/dist"
touch "$work/node/lib/node_modules/pnpm/dist/pnpmrc"
export pnpm_config_store_dir="$work/store"
cat > "$work/node/bin/node" <<'SH'
#!/bin/bash
set -eu
case "$1" in
  --version)
    test ! -e ./project-pin
    echo v24.0.1
    [[ ${FAKE_FAIL_PROBE:-} != node ]] || exit 42 ;;
  */resolve-node-tools.cjs) jq -er '.["dist-tags"].latest' ;;
  *) exit 1 ;;
esac
SH
cat > "$work/node/bin/npm" <<'SH'
#!/bin/bash
set -eu
bin=$(dirname "$0")
# Real npm and pnpm use /usr/bin/env node, even when invoked by absolute path.
[[ $(command -v node) == "$bin/node" ]]
if [[ $1 == --version ]]; then
  package=${0##*/}
  if [[ ${FAKE_BAD_VERSION:-} == "$package" ]]; then echo invalid; exit 0; fi
  [[ $package != npx ]] || package=npm
  cat "$bin/$package.version"
  [[ ${FAKE_FAIL_PROBE:-} != "${0##*/}" ]] || exit 42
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
mkdir -p "$work/go/bin"
ln -s go "$work/go/bin/gofmt"
for version in 1.26.4 1.20; do
  printf '#!/bin/sh\necho "go version go%s linux/%s"\n' "$version" "$(dpkg --print-architecture)" > "$work/go/bin/go"
  chmod +x "$work/go/bin/go"
  tar -czf "$work/go$version.tar.gz" -C "$work" go
done
cat > "$work/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ ${FAKE_NO_NETWORK:-} != 1 ]]
while [[ $# -gt 0 ]]; do
  case $1 in
    'https://go.dev/dl/?mode=json&include=all')
      echo '[{"version":"go1.27rc1","stable":false},{"version":"go1.26.4","stable":true},{"version":"go1.20","stable":true}]'
      exit ;;
    https://go.dev/dl/go*.linux-*.tar.gz)
      archive=${1##*/}
      [[ $2 == -o ]]
      cp "$(dirname "$0")/${archive%%.linux-*}.tar.gz" "$3"
      exit ;;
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
# Major selectors skip release candidates, and older two-part releases still work.
devstation sdk install go 1
devstation sdk list | grep -E '^go +1[.]26[.]4 +selected 1$'
devstation sdk install go 1.20
devstation sdk list | grep -E '^go +1[.]20 +selected 1[.]20$'
devstation sdk reset go
if devstation sdk install node 23; then exit 1; fi
test ! -e /opt/sdk/node
mkdir "$work/shadow"
# Simulate inspecting the installation during selector persistence. It must
# still look incomplete to recovery until the settings rename succeeds.
cat > "$work/shadow/mv" <<'SH'
#!/bin/bash
set -eu
if [[ ${!#} == "$HOME/.local/state/devstation/sdk/node" ]]; then
  test ! -e /opt/sdk/node/.agent-devstation-complete
  touch "$pnpm_config_store_dir.selection-checked"
fi
if [[ ${FAKE_FAIL_MARKER:-} == 1 && ${!#} == /opt/sdk/node/.agent-devstation-complete ]]; then
  touch "$pnpm_config_store_dir.marker-failed"
  exit 35
fi
exec /usr/bin/mv "$@"
SH
printf '#!/bin/sh\nexit 99\n' > "$work/shadow/node"
chmod +x "$work/shadow/node" "$work/shadow/mv"
fail_activation() {
  if PATH="$work/shadow:$PATH" AGENT_DEVSTATION_SDK_NODE=24 FAKE_FAIL_MARKER=1 devstation sdk "$@"; then exit 1; fi
  rm "$work/store.marker-failed"  # Ensure we reached the final rename.
}
fail_activation install node 24
test ! -e "$HOME/.local/state/devstation/sdk/node"
test ! -e /opt/sdk/node
PATH="$work/shadow:$PATH" devstation sdk install node 24
test -f "$work/store.selection-checked"
test -f /opt/sdk/node/.agent-devstation-complete
pnpmrc=/opt/sdk/node/current/lib/node_modules/pnpm/dist/pnpmrc
grep -Fxq "store-dir=\${pnpm_config_store_dir}" "$pnpmrc"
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
PATH="$work/shadow:$PATH" FAKE_NO_NETWORK=1 "$installer"
FAKE_NO_INSTALL=1 FAKE_NO_ARCHIVE=1 "$installer" update
if FAKE_FAIL_INSTALL=1 FAKE_NPM=11.2.0 FAKE_PNPM=10.4.0 "$installer" update; then exit 1; fi
test "$(npm --version)" = 11.0.0
test "$(pnpm --version)" = 10.0.0
FAKE_NO_ARCHIVE=1 FAKE_NPM=11.2.0 FAKE_PNPM=10.4.0 "$installer" update
test "$(npm --version)" = 11.2.0
test "$(npx --version)" = 11.2.0
test "$(pnpm --version)" = 10.4.0
test "$(grep -c '^store-dir=' "$pnpmrc")" = 1
test -f /opt/sdk/node/current/lib/node_modules/other-package/keep
test -f /opt/sdk/node/user-installed

# A restart during backup cleanup must keep the verified tree. Conversely, an
# interrupted copy without a completion marker must restore the backup.
mkdir /opt/sdk/.node.previous
touch /opt/sdk/.node.previous/partial
FAKE_NO_NETWORK=1 "$installer"
test -f /opt/sdk/node/user-installed
test ! -e /opt/sdk/.node.previous
# The next operation after interrupted cleanup could be a failed switch
# or a repair triggered by a transient probe failure.
for failure in switch probe; do
  mkdir /opt/sdk/.node.previous
  touch /opt/sdk/.node.previous/partial
  if [[ "$failure" == switch ]]; then
    if devstation sdk install node 23; then exit 1; fi
  else
    if FAKE_NO_NETWORK=1 FAKE_FAIL_PROBE=npm "$installer"; then exit 1; fi
  fi
  test -f /opt/sdk/node/current/lib/node_modules/other-package/keep
  test "$(npm --version)" = 11.2.0
  test ! -e /opt/sdk/.node.previous
done
mv /opt/sdk/node /opt/sdk/.node.previous
mkdir /opt/sdk/node
touch /opt/sdk/node/partial
FAKE_NO_NETWORK=1 "$installer"
test -f /opt/sdk/node/user-installed
test ! -e /opt/sdk/node/partial

# Fail selection persistence both before removal and after a repair. The
# lock file already exists so changing directory permissions allows locking.
settings="$HOME/.local/state/devstation/sdk"
chmod 555 "$settings"
if devstation sdk remove node; then exit 1; fi
test -f /opt/sdk/node/user-installed
mv /opt/sdk/node/current/bin/pnpm /opt/sdk/node/current/bin/pnpm.saved
if devstation sdk install node 24.0.1; then exit 1; fi
chmod 755 "$settings"
test "$(< "$settings/node")" = 24
# A failed final rename must undo both changing and clearing a saved selector.
fail_activation install node 24.0.1
test "$(< "$settings/node")" = 24
fail_activation reset node
test "$(< "$settings/node")" = 24
test -f /opt/sdk/node/user-installed
test ! -e /opt/sdk/node/current/bin/pnpm
mv /opt/sdk/node/current/bin/pnpm.saved /opt/sdk/node/current/bin/pnpm
test ! -e /opt/sdk/.node.previous

# Failed probes can print the expected version before exiting nonzero. Neither
# that output nor a malformed version should qualify a cached or fresh install.
for command in node npm npx pnpm; do
  if FAKE_FAIL_PROBE="$command" "$installer"; then exit 1; fi
  test -f /opt/sdk/node/user-installed
  test "$(npm --version)" = 11.2.0
done
if FAKE_BAD_VERSION=pnpm "$installer"; then exit 1; fi
test -f /opt/sdk/node/user-installed

# An incomplete tree is still the rollback source. A same-version repair
# should retain third-party packages and their bin links.
bin=/opt/sdk/node/current/bin
ln -s ../lib/node_modules/other-package/keep "$bin/other-tool"
for missing in pnpm npx npm; do
  rm "$bin/$missing"
  if FAKE_FAIL_INSTALL=1 "$installer"; then exit 1; fi
  test ! -e "$bin/$missing"
  test -f "$bin/other-tool"
  test ! -e /opt/sdk/.node.previous
  PATH="$work/shadow:$PATH" "$installer"
  test -x "$bin/$missing"
  test -L "$bin/other-tool"
  test -f "$bin/other-tool"
  test ! -e /opt/sdk/.node.previous
  FAKE_NO_NETWORK=1 "$installer"
done
rm /opt/sdk/node/current
if FAKE_NO_ARCHIVE=1 "$installer"; then exit 1; fi
test -f /opt/sdk/node/24.0.1/lib/node_modules/other-package/keep
"$installer"
test -f "$bin/other-tool"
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
