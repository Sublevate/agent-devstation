#!/bin/bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
node_bin=/opt/sdk/node/current/bin
as_dev=(gosu dev env HOME=/home/dev "PATH=$node_bin:$PATH")

enabled=${AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED-false}
version=${AGENT_DEVSTATION_PLAYWRIGHT_VERSION-1.63.0}
root=/opt/playwright-browsers
stage=/opt/.agent-devstation-playwright-staging
package_root="$root/.agent-devstation-installer"
executables_file="$root/.agent-devstation-executables"

if [[ -e "$stage" || -L "$stage" ]]; then
  echo 'Removing incomplete Playwright download'
  rm -rf -- "$stage"
fi

if [[ "$enabled" == false ]]; then
  rm -rf -- "$root" "$stage"
  # Project-owned installs use the normal, persisted user cache. Removing
  # this link on later startups never removes the user's browser files.
  user_cache=/home/dev/.cache/ms-playwright
  gosu dev mkdir -p "$user_cache"
  ln -s "$user_cache" "$root"
  echo 'Playwright Chromium disabled; not installed'
  exit 0
fi

[[ "${PLAYWRIGHT_BROWSERS_PATH-$root}" == "$root" ]] || {
  echo 'PLAYWRIGHT_BROWSERS_PATH must be /opt/playwright-browsers when AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED=true; disable shared Chromium to manage a custom browser cache' >&2
  exit 2
}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'AGENT_DEVSTATION_PLAYWRIGHT_VERSION must be an exact three-part version' >&2; exit 2; }
[[ -x "$node_bin/npm" ]] || { echo 'Playwright Chromium requires AGENT_DEVSTATION_SDK_NODE' >&2; exit 2; }

has_browser() {
  [[ -f "$package_root/node_modules/playwright-core/browsers.json" && -s "$executables_file" ]] || return 1
  local executable
  while IFS= read -r executable; do
    [[ -x "$root/$executable" ]] || return 1
  done < "$executables_file"
}

if [[ ! -L "$root" && -f "$root/.agent-devstation-version" && "$(< "$root/.agent-devstation-version")" == "$version" ]] && has_browser; then
  echo "Found Playwright Chromium $version; already installed"
  exit 0
fi

rm -rf -- "$root" "$stage"
install -d -o dev -g dev "$root" "$stage/npm-cache"
trap 'rm -rf -- "$stage"' EXIT
echo "Installing Playwright Chromium for Playwright $version"
# Only APT needs root. Never run the user's Node, npm or package code as root.
# Keep this list in sync with Playwright's install-deps chromium on Ubuntu 26.04.
if ! dpkg --configure -a; then
  apt-get update
  apt-get install -y --fix-broken --no-remove --no-install-recommends
fi
apt-get update
apt-get install -y --no-install-recommends \
  libasound2t64 libatk-bridge2.0-0t64 libatk1.0-0t64 libatspi2.0-0t64 libcairo2 libcups2t64 \
  libdbus-1-3 libdrm2 libgbm1 libglib2.0-0t64 libnspr4 libnss3 libpango-1.0-0 libx11-6 \
  libxcb1 libxcomposite1 libxdamage1 libxext6 libxfixes3 libxkbcommon0 libxrandr2 xvfb \
  fonts-noto-color-emoji fonts-unifont libfontconfig1 libfreetype6 xfonts-cyrillic \
  xfonts-scalable fonts-liberation fonts-ipafont-gothic fonts-wqy-zenhei fonts-tlwg-loma-otf fonts-freefont-ttf
rm -rf /var/lib/apt/lists/*
# Keep the installer package at a stable, private path. Playwright registers
# it as a browser user, so another project's cleanup cannot collect these
# shared browsers. No command or package is installed globally.
cd "$root"
"${as_dev[@]}" npm install --prefix "$package_root" --ignore-scripts --no-audit --no-fund \
  --cache "$stage/npm-cache" "playwright-core@$version"
"${as_dev[@]}" PLAYWRIGHT_BROWSERS_PATH="$root" node "$package_root/node_modules/playwright-core/cli.js" install chromium
gosu dev find "$root" -path "$package_root" -prune -o -type f -executable -printf '%P\n' | gosu dev tee "$executables_file" >/dev/null
has_browser || { echo 'Playwright Chromium installation did not produce a browser executable' >&2; exit 1; }
printf '%s\n' "$version" | gosu dev tee "$root/.agent-devstation-version" >/dev/null
echo "Playwright Chromium $version ready"
