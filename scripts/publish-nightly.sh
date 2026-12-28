#!/usr/bin/env bash
# The publish-image workflow concurrency group serializes this read and write.
set -euo pipefail

[[ $SOURCE_RUN_NUMBER =~ ^[1-9][0-9]*$ ]] || exit 1
commit_ref="${IMAGE}:nightly-${SOURCE_SHA}"
annotation=io.github.sublevate.agent-devstation.publish-run-number
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

published_run() {
  local ref=$1
  # Only a missing manifest for this exact ref permits a first publication.
  if docker buildx imagetools inspect --raw "$ref" > "$work/manifest" 2> "$work/error"; then
    # Images from before the annotation was introduced sort before any numbered run.
    jq -er --arg key "$annotation" '
      select(.manifests | type == "array") |
      if (.annotations | has($key)) then .annotations[$key] else "0" end |
      select(type == "string" and test("^(0|[1-9][0-9]*)$"))' "$work/manifest" || {
      echo "Invalid publish run number on $ref" >&2
      return 1
    }
  elif grep -Fxq -e "ERROR: $ref: not found" -e "$ref: not found" "$work/error"; then
    echo 0
  else
    cat "$work/error" >&2
    return 1
  fi
}

# Releases and PR comparisons consume the commit tag. Protect it even if
# nightly already points at a different commit.
commit_run=$(published_run "$commit_ref")
if (( SOURCE_RUN_NUMBER < commit_run )); then
  echo "Skipping superseded run $SOURCE_RUN_NUMBER. $commit_ref already has run $commit_run."
  exit 0
fi
nightly_run=$(published_run "$IMAGE:nightly")
refs=("$commit_ref")
if (( SOURCE_RUN_NUMBER >= nightly_run )); then
  refs+=("$IMAGE:nightly")
fi

tags=()
for ref in "${refs[@]}"; do tags+=(--tag "$ref"); done
docker buildx imagetools create \
  --metadata-file "$work/index.json" "${tags[@]}" \
  --annotation "index:$annotation=$SOURCE_RUN_NUMBER" \
  "$IMAGE:$PLATFORM_TAG_PREFIX-amd64" "$IMAGE:$PLATFORM_TAG_PREFIX-arm64"
for ref in "${refs[@]}"; do
  docker buildx imagetools inspect --raw "$ref" |
    jq -e --arg key "$annotation" --arg run "$SOURCE_RUN_NUMBER" '
      ([.manifests[].platform | select(.os == "linux") | .architecture] | sort) == ["amd64","arm64"] and
      .annotations[$key] == $run' >/dev/null
done
digest=$(jq -er '."containerimage.descriptor".digest | select(test("^sha256:[0-9a-f]{64}$"))' "$work/index.json")
echo "digest=$digest" >> "$GITHUB_OUTPUT"
