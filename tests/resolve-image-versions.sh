#!/usr/bin/env bash
set -euo pipefail

# Cache real upstream metadata, then corrupt it to test both verification
# gates without extra requests or fake signing keys.
review_dir=$(mktemp -d)
trap 'rm -rf "$review_dir"' EXIT
export RESOLVER_CURL_BIN
RESOLVER_CURL_BIN=$(command -v curl)
export RESOLVER_CACHE="$review_dir/cache"
mkdir -p "$review_dir/bin" "$RESOLVER_CACHE"
cat > "$review_dir/bin/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
url='' output=''
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[i]}" in
    https://*) url=${args[i]} ;;
    -o) output=${args[i+1]} ;;
  esac
done
[[ -n "$url" && -n "$output" ]]
if [[ ${RESOLVER_FAULT-} == fallback ]]; then
  # The test token must never reach curl or a non-GitHub URL.
  if [[ "$url" == https://api.github.com/* ]]; then
    [[ " $* " == *' -H Authorization: Bearer resolver-test-token '* ]]
  else
    [[ " $* " != *'Authorization:'* ]]
  fi
  case "$url" in
    https://releases.openai.com/codex/channels/latest) exit 22 ;;
    https://api.github.com/repos/openai/codex/releases/latest)
      echo '{"tag_name":"rust-v1.2.3"}' > "$output"
      exit 0 ;;
  esac
fi
cache_key=$(printf '%s' "$url" | sha256sum | cut -d ' ' -f 1)
if [[ -f "$RESOLVER_CACHE/$cache_key" ]]; then
  cp "$RESOLVER_CACHE/$cache_key" "$output"
else
  [[ ${RESOLVER_FAULT-} != fallback ]] || exit 1
  "$RESOLVER_CURL_BIN" "$@"
  cp "$output" "$RESOLVER_CACHE/$cache_key"
fi
case "${RESOLVER_FAULT-}" in
  uv-checksum-only)
    if [[ "$url" == https://api.github.com/repos/astral-sh/uv/releases/latest ]]; then
      jq '.assets |= map(.name += ".sha256")' "$output" > "$output.tmp"
      mv "$output.tmp" "$output"
    fi ;;
  checksum)
    [[ "$url" != "$RESOLVER_TARGET"*/Packages.gz ]] || printf 'corrupted' >> "$output"
    ;;
  signature)
    [[ "$url" != "$RESOLVER_TARGET"*/InRelease ]] || sed -i 's/^SHA256:/SHA256: corrupted/' "$output"
    ;;
  prerelease|missing-arm64)
    if [[ "$url" == https://api.github.com/repos/argoproj/argo-cd/releases/latest ]]; then
      jq --arg fault "$RESOLVER_FAULT" '
        if $fault == "prerelease" then .prerelease = true
        else .assets |= map(select(.name != "argocd-linux-arm64")) end
      ' "$output" > "$output.tmp"
      mv "$output.tmp" "$output"
    fi ;;
  editor-prerelease|editor-no-arm64|editor-bad-digest|editor-duplicate)
    if [[ "$url" == https://api.github.com/repos/coder/code-server/releases/latest ]]; then
      jq --arg fault "$RESOLVER_FAULT" '
        if $fault == "editor-prerelease" then .prerelease = true
        elif $fault == "editor-no-arm64" then .assets |= map(select(.name | endswith("-linux-arm64.tar.gz") | not))
        elif $fault == "editor-duplicate" then .assets += .assets
        else .assets[].digest = "sha256:bad" end
      ' "$output" > "$output.tmp"
      mv "$output.tmp" "$output"
    fi ;;
  bad-sha)
    [[ "$url" != https://dl.k8s.io/*/kubectl.sha256 ]] || echo invalid > "$output" ;;
esac
SH
chmod 755 "$review_dir/bin/curl"
export PATH="$review_dir/bin:$PATH"

bash scripts/resolve-image-versions.sh > "$review_dir/versions"
for package in codex claude gh uv; do
  grep -Eq "^$package=[0-9]+\.[0-9]+\.[0-9]+(-[0-9]+)?$" "$review_dir/versions"
done
sed -n 's/^editor_b64=//p' "$review_dir/versions" | base64 --decode > "$review_dir/editor"
jq -e '(.version | test("^[0-9]+[.][0-9]+[.][0-9]+$")) and
       ([.sha256.amd64, .sha256.arm64] | all(test("^[0-9a-f]{64}$")))' "$review_dir/editor" >/dev/null
for fault in editor-prerelease editor-no-arm64 editor-bad-digest editor-duplicate; do
  if RESOLVER_FAULT=$fault bash scripts/resolve-editor.sh > "$review_dir/output" 2> "$review_dir/error"; then
    echo "Editor resolver accepted $fault" >&2
    exit 1
  fi
  test ! -s "$review_dir/output"
done
sed -n 's/^kube_tools_b64=//p' "$review_dir/versions" | base64 --decode > "$review_dir/tools"
test "$(wc -l < "$review_dir/tools")" -eq 16
for arch in arm64 amd64; do
  for tool in kubectl helm argocd talosctl yq kubectx kubens kustomize; do
    grep -Eq "^$arch $tool [0-9]+\.[0-9]+\.[0-9]+ [0-9a-f]{64} https://[^ ]+ [^ ]+$" "$review_dir/tools"
  done
done
test "$(cut -d' ' -f2-3 "$review_dir/tools" | sort -u | wc -l)" -eq 8
for fault in prerelease missing-arm64 bad-sha; do
  if RESOLVER_FAULT=$fault bash scripts/resolve-tools.sh > "$review_dir/output" 2> "$review_dir/error"; then
    echo "Tool resolver accepted $fault" >&2
    exit 1
  fi
  test ! -s "$review_dir/output"
done
GH_TOKEN=resolver-test-token RESOLVER_FAULT=fallback bash scripts/resolve-image-versions.sh > "$review_dir/fallback"
grep -qx 'codex=1.2.3' "$review_dir/fallback"
if RESOLVER_FAULT=uv-checksum-only bash scripts/resolve-image-versions.sh > "$review_dir/output" 2> "$review_dir/error"; then
  echo 'Resolver accepted uv checksums without the archives' >&2
  exit 1
fi
test ! -s "$review_dir/output"
grep -q 'Latest stable uv release must provide' "$review_dir/error"
for fault in checksum signature; do
  for target in https://cli.github.com/packages https://downloads.claude.ai/claude-code/apt; do
    if RESOLVER_FAULT="$fault" RESOLVER_TARGET="$target" \
      bash scripts/resolve-image-versions.sh > "$review_dir/output" 2> "$review_dir/error"; then
      echo "Resolver accepted $fault corruption in $target" >&2
      exit 1
    fi
    test ! -s "$review_dir/output"
    if [[ "$fault" == signature ]]; then
      grep -q 'BAD signature' "$review_dir/error"
    else
      grep -q 'Checksum mismatch' "$review_dir/error"
    fi
  done
done
echo 'Signed metadata and checksum rejection checks passed' >&2
cat "$review_dir/versions"
