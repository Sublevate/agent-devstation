#!/usr/bin/env bash
# Simulate GitHub and the registry locally. No credentials or Docker daemon required.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PATH="$work:$PATH" REGISTRY="$work" GITHUB_OUTPUT="$work/output"
export IMAGE=fixture.invalid/image GITHUB_REPOSITORY=fixture/test
export SOURCE_SHA=abcdefabcdefabcdefabcdefabcdefabcdefabcd TAG=v1.0.0 LATEST=v1.0.0
cat > "$work/gh" <<'SH'
#!/usr/bin/env bash
[[ "$*" == "api repos/$GITHUB_REPOSITORY/releases/latest --jq .tag_name" ]] || exit 1
echo "$LATEST"
SH
cat > "$work/docker" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1 $2" == 'buildx imagetools' ]] || exit 1
action=$3
shift 3
case "$action" in
  inspect)
    if [[ $1 == --raw ]]; then
      [[ "$2" == "$IMAGE@$(cat "$REGISTRY/nightly-$SOURCE_SHA")" ]] || exit 1
      echo '{"manifests":[{"platform":{"os":"linux","architecture":"amd64"}},{"platform":{"os":"linux","architecture":"arm64"}}]}'
    elif [[ -f "$REGISTRY/${1##*:}" ]]; then
      echo "Digest: $(cat "$REGISTRY/${1##*:}")"
    else
      echo "${LOOKUP_ERROR:-ERROR: $1: not found}" >&2
      exit 1
    fi ;;
  create)
    refs=()
    while [[ $1 == --tag ]]; do refs+=("$2"); shift 2; done
    [[ $# == 1 && $1 == "$IMAGE@sha256:"* ]] || exit 1
    for ref in "${refs[@]}"; do
      echo "$ref" >> "$REGISTRY/writes"
      echo "${1#*@}" > "$REGISTRY/${ref##*:}"
    done ;;
  *) exit 2 ;;
esac
SH
chmod +x "$work/gh" "$work/docker"
[[ $(command -v docker) == "$work/docker" && $(command -v gh) == "$work/gh" ]] || exit 1
first="sha256:$(printf '%064d' 1)"
second="sha256:$(printf '%064d' 2)"
echo "$first" > "$work/nightly-$SOURCE_SHA"
bash scripts/publish-release.sh
[[ $(cat "$work/$TAG") == "$first" && $(cat "$work/latest") == "$first" ]] || exit 1
grep -Fxq "digest=$first" "$GITHUB_OUTPUT"

# A retry of a prior release must leave the new latest tag alone.
export LATEST=v2.0.0
echo "$second" > "$work/latest"
: > "$work/writes"
: > "$GITHUB_OUTPUT"
bash scripts/publish-release.sh
[[ ! -s "$work/writes" && $(cat "$work/latest") == "$second" ]] || exit 1
grep -Fxq "digest=$first" "$GITHUB_OUTPUT"
TAG=v1.0.1 bash scripts/publish-release.sh
[[ $(cat "$work/writes") == "$IMAGE:v1.0.1" && $(cat "$work/latest") == "$second" ]] || exit 1

# Neither a fresh nightly for the same SHA nor a registry outage authorizes a replacement.
: > "$work/writes"
: > "$GITHUB_OUTPUT"
echo "$second" > "$work/nightly-$SOURCE_SHA"
if bash scripts/publish-release.sh 2>"$work/error"; then exit 1; fi
grep -q 'Refusing to replace' "$work/error"
for error in unauthorized 'ERROR: credential helper: not found' 'ERROR: https://ghcr.io/token: 404 Not Found' \
    "ERROR: $IMAGE:another: not found"; do
  if TAG=v2.0.0 LOOKUP_ERROR="$error" bash scripts/publish-release.sh 2>"$work/error"; then exit 1; fi
  grep -Fxq "$error" "$work/error"
done
if TAG=v2.0.0 LATEST='' bash scripts/publish-release.sh 2>"$work/error"; then exit 1; fi
grep -q 'Could not identify' "$work/error"
[[ ! -s "$work/writes" && ! -s "$GITHUB_OUTPUT" && $(cat "$work/$TAG") == "$first" ]] || exit 1
echo 'Release publication tests passed'
