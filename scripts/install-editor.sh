#!/usr/bin/env bash
set -euo pipefail

# Keep the optional editor in the disposable container layer, like SDKs.
# Its bundled Node runtime stays private to code-server, outside SDK PATH.
version=4.138.0
root=/opt/code-server
editor_bin="$root/bin/code-server"
version_file="$root/.agent-devstation-version"
stage=/opt/.agent-devstation-code-server-staging

if [[ -e "$stage" || -L "$stage" ]]; then
  echo 'Removing incomplete code-server download'
  rm -rf -- "$stage"
fi

installed_version() {
  HOME=/root "$1" --version | awk '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+$/ { print $1; exit }'
}

if [[ -f "$version_file" && "$(< "$version_file")" == "$version" && -x "$editor_bin" ]] \
  && [[ "$(installed_version "$editor_bin")" == "$version" ]]; then
  ln -sfn "$editor_bin" /usr/local/bin/code-server
  echo "Found code-server $version; already installed"
  exit 0
fi

arch=$(dpkg --print-architecture)
case "$arch" in
  amd64) sha256=5d63f26c5dabc2acd29610b9b27f413b016aa67019e2cfcdf54031625e18f535 ;;
  arm64) sha256=fbebf4b18e97a5a48b7b105be0161d411e54ccfb53a1ffb1673c16518024fa30 ;;
  *) echo "Unsupported code-server architecture: $arch" >&2; exit 1 ;;
esac

mkdir "$stage"
trap 'rm -rf -- "$stage"' EXIT
echo "Installing code-server $version"
url="https://github.com/coder/code-server/releases/download/v${version}/code-server-${version}-linux-${arch}.tar.gz"
archive="$stage/code-server.tar.gz"
# Fresh curl invocations can resume a partial archive after a broken connection.
# Retry the original URL so GitHub issues a fresh redirect each time.
options=()
for attempt in {1..6}; do
  if curl -fsSL --connect-timeout 15 --speed-limit 1024 --speed-time 45 "${options[@]}" -o "$archive" "$url"; then
    if printf '%s  %s\n' "$sha256" "$archive" | sha256sum --check; then break; fi
    rm -f -- "$archive"
  else
    case $? in
      22|33|36) rm -f -- "$archive" ;; # HTTP error or server refused a range.
    esac
  fi
  (( attempt < 6 )) || { echo "Could not download and verify code-server $version" >&2; exit 1; }
  options=(--http1.1 --continue-at -)
  sleep 2
done
mkdir "$stage/release"
tar -xzf "$archive" --strip-components=1 -C "$stage/release"
[[ -x "$stage/release/bin/code-server" ]] || { echo 'code-server archive has no executable' >&2; exit 1; }
installed=$(installed_version "$stage/release/bin/code-server")
[[ "$installed" == "$version" ]] || { echo "Unexpected code-server version: $installed" >&2; exit 1; }
printf '%s\n' "$version" > "$stage/release/.agent-devstation-version"
rm -rf -- "$root"
mv "$stage/release" "$root"
ln -sfn "$editor_bin" /usr/local/bin/code-server
echo "code-server $version ready"
