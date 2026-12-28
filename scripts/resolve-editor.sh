#!/usr/bin/env bash
set -euo pipefail

# Select both checksums together. The optional editor itself is only
# downloaded when a container starts with the editor enabled.
if [[ ${EDITOR_B64-auto} == auto ]]; then
  release=$(mktemp)
  trap 'rm -f "$release"' EXIT
  headers=()
  if [[ -n ${GH_TOKEN:-} ]]; then headers=(-H "Authorization: Bearer $GH_TOKEN"); fi
  curl -fsSL --connect-timeout 15 --max-time 60 --retry 3 "${headers[@]}" \
    https://api.github.com/repos/coder/code-server/releases/latest -o "$release"
  jq -ec '
    select(.draft == false and .prerelease == false) |
    (.tag_name | capture("^v(?<v>[0-9]+\\.[0-9]+\\.[0-9]+)$").v) as $version |
    def checksum($arch):
      [.assets[] | select(.name == "code-server-\($version)-linux-\($arch).tar.gz") | .digest] |
      if length == 1 and (.[0] | test("^sha256:[0-9a-f]{64}$")) then .[0] | ltrimstr("sha256:")
      else error("Expected one code-server Linux \($arch) archive with SHA-256") end;
    {version:$version, sha256:{amd64:checksum("amd64"), arm64:checksum("arm64")}}
  ' "$release"
else
  printf '%s' "$EDITOR_B64" | base64 --decode
fi
