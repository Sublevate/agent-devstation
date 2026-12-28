#!/usr/bin/env bash
# Simulate the registry in a temporary directory. Never publish from this test.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PATH="$work:$PATH" REGISTRY="$work" GITHUB_OUTPUT="$work/output"
export IMAGE=fixture.invalid/image SOURCE_SHA=abcdef SOURCE_RUN_NUMBER=8
export PLATFORM_TAG_PREFIX=nightly-abcdef-800
cat > "$work/docker" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1 $2" == 'buildx imagetools' ]]
action=$3
shift 3
case $action in
  inspect)
    [[ $1 == --raw ]]
    file="$REGISTRY/${2##*:}"
    if [[ -f $file ]]; then cat "$file"; else echo "${LOOKUP_ERROR:-ERROR: $2: not found}" >&2; exit 1; fi ;;
  create)
    refs=()
    while [[ $1 == --* ]]; do
      case $1 in
        --metadata-file) output=$2 ;;
        --tag) refs+=("$2") ;;
        --annotation) run=${2##*=} ;;
        *) exit 2 ;;
      esac
      shift 2
    done
    [[ "$1" == "$IMAGE:$PLATFORM_TAG_PREFIX-amd64" && "$2" == "$IMAGE:$PLATFORM_TAG_PREFIX-arm64" ]]
    echo "$run" >> "$REGISTRY/writes"
    for ref in "${refs[@]}"; do
      jq -n --arg run "$run" '{
        annotations: {"io.github.sublevate.agent-devstation.publish-run-number": $run},
        manifests: (["amd64", "arm64"] | map({platform:{os:"linux", architecture:.}}))
      }' > "$REGISTRY/${ref##*:}"
    done
    printf '{"containerimage.descriptor":{"digest":"sha256:%064d"}}\n' "$run" > "$output" ;;
  *) exit 2 ;;
esac
SH
chmod +x "$work/docker"
[[ $(command -v docker) == "$work/docker" ]]
run_number() {
  jq -r '.annotations["io.github.sublevate.agent-devstation.publish-run-number"]' "$work/$1"
}
# A failed lookup for credentials must never be treated as an absent tag.
for error in 'ERROR: https://ghcr.io/token: 404 Not Found' 'ERROR: credential helper: not found' \
    "ERROR: $IMAGE:another: not found"; do
  if LOOKUP_ERROR="$error" bash scripts/publish-nightly.sh 2>"$work/error"; then exit 1; fi
  grep -Fxq "$error" "$work/error"
  test ! -e "$work/writes"
done

# First push creates both tags and supplies a digest for signing.
bash scripts/publish-nightly.sh
test "$(run_number nightly)" = 8
test "$(run_number nightly-abcdef)" = 8
grep -qx "digest=sha256:$(printf '%064d' 8)" "$GITHUB_OUTPUT"

# A retry for an older run of that SHA must write no tags or signing output.
: > "$GITHUB_OUTPUT"
SOURCE_RUN_NUMBER=7 bash scripts/publish-nightly.sh
test ! -s "$GITHUB_OUTPUT"
test "$(cat "$work/writes")" = 8
test "$(run_number nightly-abcdef)" = 8

# An older run for a different SHA may publish its own commit tag only.
SOURCE_RUN_NUMBER=6 SOURCE_SHA=123def PLATFORM_TAG_PREFIX=nightly-123def-600 bash scripts/publish-nightly.sh
test "$(run_number nightly-123def)" = 6
test "$(run_number nightly)" = 8
grep -qx "digest=sha256:$(printf '%064d' 6)" "$GITHUB_OUTPUT"

# A newer run for the same SHA can advance both tags.
SOURCE_RUN_NUMBER=9 PLATFORM_TAG_PREFIX=nightly-abcdef-900 bash scripts/publish-nightly.sh
test "$(run_number nightly-abcdef)" = 9
test "$(run_number nightly)" = 9

# A malformed run number must fail before any write.
echo '{"manifests":[],"annotations":{"io.github.sublevate.agent-devstation.publish-run-number":"invalid"}}' > "$work/nightly-abcdef"
if SOURCE_RUN_NUMBER=10 bash scripts/publish-nightly.sh; then exit 1; fi
test "$(wc -l < "$work/writes" | tr -d ' ')" = 3
echo 'Nightly publication tests passed'
