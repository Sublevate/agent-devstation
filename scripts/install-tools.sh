#!/usr/bin/env bash
set -euo pipefail

arch=$(dpkg --print-architecture)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if [[ ${KUBE_TOOLS_B64-auto} == auto ]]; then
  # Standalone docker builds have no workflow resolver.
  bash "$(dirname "$0")/resolve-tools.sh" > "$work/tools"
else
  printf '%s' "$KUBE_TOOLS_B64" | base64 --decode > "$work/tools"
fi

[[ -s "$work/tools" ]] || { echo 'Empty Kubernetes tool selection' >&2; exit 1; }
while read -r platform tool version checksum url member; do
  [[ "$platform" == "$arch" ]] || continue
  [[ "$tool" =~ ^(helm|kubectl|argocd|talosctl|yq|kubectx|kubens|kustomize)$ &&
     "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$checksum" =~ ^[0-9a-f]{64}$ &&
     "$url" == https://* && -n "$member" ]] || exit 1
  echo "Installing $tool $version for $arch"
  curl -fsSL --retry 4 --retry-all-errors --connect-timeout 15 --max-time 600 "$url" -o "$work/download"
  echo "$checksum  $work/download" | sha256sum -c -
  if [[ "$member" == - ]]; then
    install -m755 "$work/download" "/usr/local/bin/$tool"
  else
    tar -xOzf "$work/download" "$member" > "$work/tool"
    install -m755 "$work/tool" "/usr/local/bin/$tool"
  fi
  printf '%s %s %s %s\n' "$tool" "$version" "$checksum" "$url" >> "$work/installed"
done < "$work/tools"
for tool in helm kubectl argocd talosctl yq kubectx kubens kustomize; do
  [[ -x "/usr/local/bin/$tool" && $(grep -c "^$tool " "$work/installed") == 1 ]] || {
    echo "Expected exactly one verified $tool download for $arch" >&2
    exit 1
  }
done

mkdir -p /usr/local/share/devstation
jq -Rn --arg arch "$arch" \
  --arg codex "$(/opt/codex/packages/standalone/current/bin/codex --version | awk '{print $2}')" \
  --arg claude "$(dpkg-query -W -f='${Version}' claude-code)" \
  --arg gh "$(dpkg-query -W -f='${Version}' gh)" \
  --arg uv "$(uv --version | awk '{print $2}')" \
  --arg ffmpeg "$(dpkg-query -W -f='${Version}' ffmpeg)" '
    reduce (inputs | split(" ")) as [$name,$version,$sha,$url] (
      {platform: ("linux/" + $arch), versions: {$codex,$claude,$gh,$uv,$ffmpeg}, downloads: {}};
      .versions[$name] = $version | .downloads[$name] = {sha256:$sha, url:$url}
    )' "$work/installed" > /usr/local/share/devstation/build-versions.json
