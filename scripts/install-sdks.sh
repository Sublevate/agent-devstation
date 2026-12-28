#!/usr/bin/env bash
set -euo pipefail

# Container writable layers are discarded on Compose recreation. A normal restart
# keeps this layer, so matching installs are reused without a network request.
sdk_root=/opt/sdk
lib=$(cd "$(dirname "$0")" && pwd)
# A project's global.json, go.mod or rust-toolchain can redirect version probes.
cd "$sdk_root"

fetch() {
  curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 "$@"
}

valid_version() {
  local name=$1 version=$2
  if [[ "$name" == java ]]; then
    [[ "$version" =~ ^[0-9]+(\.[0-9]+){0,3}$ ]]
  else
    [[ "$version" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]
  fi
}

requested_prefix() {
  printf '%s' "$1"
}

matches() {
  local actual=$1 requested
  requested=$(requested_prefix "$2")
  [[ "$actual" == "$requested" || "$actual" == "$requested".* ]]
}

installed_version() {
  local name=$1
  [[ -e "$sdk_root/$name/current" ]] || return 1
  case "$name" in
    python) [[ -x "$sdk_root/python/current/bin/python3" && -x "$sdk_root/python/current/bin/pip3" ]] || return 1
      "$sdk_root/python/current/bin/python3" -c 'import platform; print(platform.python_version())' ;;
    # Corepack is optional: official Node.js releases stopped bundling it in v25.
    node) [[ -x "$sdk_root/node/current/bin/node" && -x "$sdk_root/node/current/bin/npm" && -x "$sdk_root/node/current/bin/npx" && -x "$sdk_root/node/current/bin/pnpm" ]] || return 1
      "$sdk_root/node/current/bin/node" --version | sed 's/^v//' ;;
    dotnet) [[ -x "$sdk_root/dotnet/current/dotnet" ]] || return 1
      "$sdk_root/dotnet/current/dotnet" --version ;;
    java) [[ -x "$sdk_root/java/current/bin/java" && -x "$sdk_root/java/current/bin/javac" ]] || return 1
      "$sdk_root/java/current/bin/java" -version 2>&1 | sed -nE '1s/.*version "([0-9.]+).*/\1/p' ;;
    go) [[ -x "$sdk_root/go/current/bin/go" && -x "$sdk_root/go/current/bin/gofmt" ]] || return 1
      "$sdk_root/go/current/bin/go" version | sed -nE 's/.* go([0-9.]+) .*/\1/p' ;;
    rust) [[ -x "$sdk_root/rust/current/bin/rustc" && -x "$sdk_root/rust/current/bin/cargo" && -x "$sdk_root/rust/current/bin/rustup" ]] || return 1
      "$sdk_root/rust/current/bin/rustc" --version | awk '{print $2}' ;;
  esac
}

install_python() {
  UV_PYTHON_BIN_DIR="$scratch/devstation-python-bin" uv python install --install-dir "$sdk_root/python" "$(requested_prefix "$1")"
  local interpreter python_dir
  interpreter=$(uv python find --managed-python --system "$(requested_prefix "$1")")
  python_dir=$(dirname "$(dirname "$(readlink -f "$interpreter")")")
  ln -s "$python_dir" "$sdk_root/python/current"
  ln -sf python3 "$sdk_root/python/current/bin/python"
  # This copy is the container's selected global Python, not uv's own tool
  # environment. Permit pip in it just as with a conventional /opt install.
  rm -f "$("$sdk_root/python/current/bin/python3" -c 'import sysconfig; print(sysconfig.get_path("stdlib"))')/EXTERNALLY-MANAGED"
  "$sdk_root/python/current/bin/python3" -m ensurepip --upgrade
}

resolve_node_tools() {
  local tool selected
  node_tools=()
  for tool in npm pnpm; do
    selected=$(fetch --compressed -H 'Accept: application/vnd.npm.install-v1+json' "https://registry.npmjs.org/$tool" \
      | "$sdk_root/node/current/bin/node" "$lib/resolve-node-tools.cjs") || return 1
    [[ "$selected" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
    node_tools+=("$selected")
  done
}

node_tools_match() {
  local bin="$sdk_root/node/current/bin"
  [[ $("$bin/npm" --version) == "$1" && $("$bin/npx" --version) == "$1" && $("$bin/pnpm" --version) == "$2" ]]
}

install_node_tools() {
  local prefix="$sdk_root/node/current"
  echo "Installing npm $1 and pnpm $2"
  "$prefix/bin/npm" install -g --prefix "$prefix" --ignore-scripts --no-audit --no-fund "npm@$1" "pnpm@$2"
  node_tools_match "$1" "$2" || { echo "Could not verify npm $1 and pnpm $2" >&2; return 1; }
}

install_node() {
  local version=$1 arch
  arch=$(dpkg --print-architecture)
  [[ "$arch" == amd64 ]] && arch=x64
  mkdir -p "$sdk_root/node/$version"
  fetch "https://nodejs.org/dist/v${version}/node-v${version}-linux-${arch}.tar.xz" -o "$scratch/devstation-node.tar.xz"
  tar -xJf "$scratch/devstation-node.tar.xz" --strip-components=1 -C "$sdk_root/node/$version"
  rm "$scratch/devstation-node.tar.xz"
  ln -s "$version" "$sdk_root/node/current"
  resolve_node_tools
  install_node_tools "${node_tools[@]}"
}

install_dotnet() {
  local version=$1
  fetch https://dot.net/v1/dotnet-install.sh -o "$scratch/dotnet-install.sh"
  mkdir -p "$sdk_root/dotnet/current"
  if [[ "$version" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    local channel
    channel=$(requested_prefix "$version")
    [[ "$channel" == *.* ]] || channel="$channel.0"
    /bin/bash "$scratch/dotnet-install.sh" --channel "$channel" --install-dir "$sdk_root/dotnet/current" --no-path
  else
    /bin/bash "$scratch/dotnet-install.sh" --version "$version" --install-dir "$sdk_root/dotnet/current" --no-path
  fi
  rm "$scratch/dotnet-install.sh"
}

install_java() {
  local major arch link upper last
  major=${1%%.*}
  arch=$(dpkg --print-architecture)
  [[ "$arch" == amd64 ]] && arch=x64
  [[ "$arch" == arm64 ]] && arch=aarch64
  mkdir -p "$sdk_root/java/$1"
  if [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    fetch "https://api.adoptium.net/v3/binary/latest/${major}/ga/linux/${arch}/jdk/hotspot/normal/eclipse" -o "$scratch/devstation-java.tar.gz"
  else
    # The API's exact version endpoint requires a Maven-style range. Filter
    # its results because the range can also contain a four-part update.
    last=${1##*.}
    upper="${1%.*}.$((10#$last + 1))"
    link=$(fetch "https://api.adoptium.net/v3/assets/version/%5B${1}%2C${upper}%29?architecture=${arch}&image_type=jdk&os=linux&release_type=ga&vendor=eclipse&page_size=20" \
      | jq -r --arg version "$1" '[.[] | select((.version_data.openjdk_version | split("+")[0] | split("-")[0]) == $version) | .binaries[] | .package.link][0] // empty')
    [[ -n "$link" ]] || { echo "No Java release matches $1" >&2; return 1; }
    fetch "$link" -o "$scratch/devstation-java.tar.gz"
  fi
  tar -xzf "$scratch/devstation-java.tar.gz" --strip-components=1 -C "$sdk_root/java/$1"
  rm "$scratch/devstation-java.tar.gz"
  ln -s "$1" "$sdk_root/java/current"
}

install_go() {
  local version arch
  version=$(fetch 'https://go.dev/dl/?mode=json&include=all' | jq -r --arg p "$(requested_prefix "$1")" '[.[].version | ltrimstr("go") | select(. == $p or startswith($p + "."))][0] // empty')
  [[ -n "$version" ]] || { echo "No Go release matches $1" >&2; return 1; }
  arch=$(dpkg --print-architecture)
  mkdir -p "$sdk_root/go/$version"
  fetch "https://go.dev/dl/go${version}.linux-${arch}.tar.gz" -o "$scratch/devstation-go.tar.gz"
  tar -xzf "$scratch/devstation-go.tar.gz" --strip-components=1 -C "$sdk_root/go/$version"
  rm "$scratch/devstation-go.tar.gz"
  ln -s "$version" "$sdk_root/go/current"
}

install_rust() {
  local toolchain=$1
  # rustup has no major-only release channel. Its stable channel supplies the
  # current major, and the post-install version check rejects a mismatch.
  [[ "$toolchain" =~ ^[0-9]+$ ]] && toolchain=stable
  mkdir -p "$CARGO_HOME" "$RUSTUP_HOME"
  fetch https://sh.rustup.rs -o "$scratch/rustup-init.sh"
  sh "$scratch/rustup-init.sh" -y --no-modify-path --profile default --default-toolchain "$toolchain"
  rm "$scratch/rustup-init.sh"
}

declare -A requests=(
  [python]="${AGENT_DEVSTATION_SDK_PYTHON-${SDK_PYTHON-}}"
  [node]="${AGENT_DEVSTATION_SDK_NODE-${SDK_NODE-}}"
  [dotnet]="${AGENT_DEVSTATION_SDK_DOTNET-${SDK_DOTNET-}}"
  [java]="${AGENT_DEVSTATION_SDK_JAVA-${SDK_JAVA-}}"
  [go]="${AGENT_DEVSTATION_SDK_GO-${SDK_GO-}}"
  [rust]="${AGENT_DEVSTATION_SDK_RUST-${SDK_RUST-}}"
)

names=(python node dotnet java go rust)
mode=${1:-startup}
case "$mode" in
  startup|list|update) [[ $# -le 1 ]] || exit 2 ;;
  install|remove|reset)
    case ${2-} in
      python|node|dotnet|java|go|rust) names=("$2") ;;
      *) echo "Choose one of: ${names[*]}" >&2; exit 2 ;;
    esac
    if [[ "$mode" == install ]]; then
      [[ $# == 3 && -n "$3" ]] || { echo 'Usage: devstation sdk install NAME VERSION' >&2; exit 2; }
    else
      [[ $# == 2 ]] || exit 2
    fi ;;
  *) echo 'Usage: devstation sdk list|install|remove|reset' >&2; exit 2 ;;
esac

# Only the unprivileged user reads the persisted, data-only selectors.
settings=$HOME/.local/state/devstation/sdk
if (( EUID != 0 )); then
  mkdir -p "$settings"
  exec 9>>"$settings/.lock"
  flock -n 9 || { echo 'An SDK operation is already in progress' >&2; exit 1; }
fi
for name in "${names[@]}"; do
  case "$mode" in
    install) requests[$name]=$3 ;;
    remove) requests[$name]='' ;;
    reset) ;;
    *)
      if (( EUID != 0 )) && [[ -f "$settings/$name" ]]; then
        saved=$(<"$settings/$name")
        if [[ "$name" == node && -z "$saved" && ${AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED-false} == true ]]; then
          # A removal saved before Chromium was enabled must not prevent startup.
          echo 'Shared Chromium requires Node.js. Using the deployment setting until Chromium is disabled.' >&2
        else
          requests[$name]=$saved
        fi
      fi ;;
  esac
  version=${requests[$name]}
  if [[ "$mode" == list ]]; then
    current=$(installed_version "$name" || true)
    printf '%-8s %-16s selected %s\n' "$name" "${current:-off}" "${version:-off}"
    continue
  fi
  if [[ -z "$version" ]]; then
    if [[ "$name" == node && ${AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED-false} == true && "$mode" != startup ]]; then
      echo 'Disable shared Chromium before removing Node.js' >&2
      exit 2
    fi
    continue
  fi
  valid_version "$name" "$version" || { echo "Invalid AGENT_DEVSTATION_SDK_${name^^} version: $version" >&2; exit 2; }
done
[[ "$mode" != list ]] || exit 0

# Keep the previous working tree until the replacement passes verification.
# Paths in SDKs (notably Python and rustup) must point at their final location.
replace_sdk() (
  local name=$1 version=$2 current='' scratch previous previous_version
  local -a node_tools
  local target="${sdk_root:?}/${name:?}"
  scratch=$(mktemp -d)
  previous="$sdk_root/.$name.previous"
  trap 'rm -rf -- "$scratch"' EXIT
  if [[ -e "$previous" ]]; then
    rm -rf -- "$target"
    mv -- "$previous" "$target"
  fi
  if [[ -z "$version" ]]; then
    if [[ -e "$target" || -L "$target" ]]; then
      echo "Uninstalling $name (not selected)"
      rm -rf -- "$target"
    fi
    return 0
  fi
  if [[ -f "$target/.agent-devstation-complete" ]]; then
    current=$(installed_version "$name" || true)
  fi
  if [[ "$mode" != update && -n "$current" ]] && matches "$current" "$version"; then
    echo "Found $name $current; already installed"
    return 0
  fi
  if [[ "$name" == node ]]; then
    version=$(fetch https://nodejs.org/dist/index.json | jq -r --arg p "$version" '[.[].version | ltrimstr("v") | select(. == $p or startswith($p + "."))][0] // empty')
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "No Node.js release matches $2" >&2; exit 1; }
    if [[ "$version" == "$current" ]]; then
      resolve_node_tools
      if node_tools_match "${node_tools[@]}"; then
        echo "node $current, npm and pnpm already up to date"
        return 0
      fi
    fi
  fi
  if [[ -n "$current" ]]; then
    echo "Uninstalling $name $current (requested $version)"
    mv -- "$target" "$previous"
    trap 'rm -rf -- "$scratch" "$target"; mv -- "$previous" "$target"' EXIT
  else
    if [[ -e "$target" || -L "$target" ]]; then
      echo "Removing incomplete $name installation"
      rm -rf -- "$target"
    fi
    trap 'rm -rf -- "$scratch" "$target"' EXIT
  fi
  previous_version=$current
  if [[ "$name" == node && "$version" == "$previous_version" ]]; then
    # Refresh the package managers on a copy, preserving other global packages
    # and allowing the same EXIT trap to roll back any failure.
    cp -a -- "$previous" "$target"
    install_node_tools "${node_tools[@]}"
  else
    echo "Installing $name $version"
    "install_$name" "$version"
  fi
  current=$(installed_version "$name") || { echo "Could not verify $name $version" >&2; exit 1; }
  matches "$current" "$version" || { echo "$name installed $current, expected $version" >&2; exit 2; }
  # Keep global packages when an update resolved the same SDK version.
  if [[ "$mode" == update && "$name" != node && "$previous_version" == "$current" ]]; then
    echo "$name $current already up to date"
    return 0  # The EXIT trap restores the previous tree.
  fi
  touch "$target/.agent-devstation-complete"
  trap 'rm -rf -- "$scratch"' EXIT
  rm -rf -- "$previous"
  echo "$name $current ready"
)

for name in "${names[@]}"; do
  version=${requests[$name]}
  [[ "$mode" != update || -n "$version" ]] || continue
  replace_sdk "$name" "$version"
  case "$mode" in
    install|remove)
      printf '%s\n' "$version" > "$settings/$name.new"
      mv "$settings/$name.new" "$settings/$name" ;;
    reset) rm -f -- "$settings/$name" ;;
  esac
done
