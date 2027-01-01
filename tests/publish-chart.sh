#!/usr/bin/env bash
# Use real Helm for packaging and rendering. Only the registry operations are simulated.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export CHART_REGISTRY=oci://fixture.invalid/charts IMAGE=fixture.invalid/image
export GITHUB_REPOSITORY=fixture/test GITHUB_STEP_SUMMARY="$work/summary" TAG=v1.2.3
SOURCE_SHA=$(git rev-parse HEAD)
DIGEST="sha256:$(printf '%064d' 1)"
export SOURCE_SHA DIGEST
export PUBLISHED="$work/agent-devstation-1.2.3.tgz"

helm() {
  case "$1" in
    pull)
      [[ "$2 $3 $4 $5 $6" == "$CHART_REGISTRY/agent-devstation --version 1.2.3 --untar --untardir" ]] || return 2
      if [[ ! -f $PUBLISHED ]]; then
        echo "${LOOKUP_ERROR:-Error: failed to perform \"FetchReference\" on source: fixture.invalid/charts/agent-devstation:1.2.3: not found}" >&2
        return 1
      fi
      mkdir -p "$7"
      tar -xmzf "$PUBLISHED" -C "$7" ;;
    push)
      [[ "${2##*/}" == "${PUBLISHED##*/}" && $3 == "$CHART_REGISTRY" && ! -e $PUBLISHED ]] || return 2
      cp "$2" "$PUBLISHED" ;;
    *) command helm "$@" ;;
  esac
}
export -f helm

for error in unauthorized 'Error: credential helper: not found' 'Error: fixture.invalid/charts/agent-devstation:2.0.0: not found' \
    'Error: response status code 403: denied: fixture.invalid/charts/agent-devstation:1.2.3: not found'; do
  if LOOKUP_ERROR="$error" bash scripts/publish-chart.sh 2>"$work/error"; then exit 1; fi
  grep -Fxq "$error" "$work/error"
done
if DIGEST=sha256:bad bash scripts/publish-chart.sh; then exit 1; fi
[[ ! -e $PUBLISHED && ! -s $GITHUB_STEP_SUMMARY ]]

bash scripts/publish-chart.sh
helm show chart "$PUBLISHED" | yq -e '.version == "1.2.3" and .appVersion == strenv(TAG) and
  .annotations."org.opencontainers.image.revision" == strenv(SOURCE_SHA)' >/dev/null
helm show values "$PUBLISHED" | yq -e '.image.repository == strenv(IMAGE) and .image.tag == strenv(TAG) and
  .image.digest == strenv(DIGEST) and .codex.cleanupTimezone == ""' >/dev/null
helm template preview "$PUBLISHED" --set-string codex.cleanupTimezone=UTC | grep -F "image: \"$IMAGE@$DIGEST\""

# The fake registry rejects all overwrites, even on a matching retry.
bash scripts/publish-chart.sh
if DIGEST="sha256:$(printf '%064d' 2)" bash scripts/publish-chart.sh 2>"$work/error"; then exit 1; fi
grep -q 'Refusing to replace' "$work/error"
echo 'Chart publication tests passed'
