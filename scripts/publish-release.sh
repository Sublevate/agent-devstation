#!/usr/bin/env bash
# The publish-image concurrency group serializes nightly and release writes.
set -euo pipefail
[[ $SOURCE_SHA =~ ^[0-9a-f]{40}$ && $TAG =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 2
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

digest_of() {
  docker buildx imagetools inspect "$1" | awk '/^Digest:/ {print $2}'
}

digest=$(digest_of "$IMAGE:nightly-$SOURCE_SHA")
[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo 'Invalid nightly image digest' >&2; exit 1; }
docker buildx imagetools inspect --raw "$IMAGE@$digest" |
  jq -e '([.manifests[].platform | select(.os == "linux") | .architecture] | sort) == ["amd64", "arm64"]' >/dev/null

# A fresh nightly run can rebuild the same commit with newer dependencies.
# Never replace a published version or sign a digest we could not verify.
tags=()
# An auth endpoint or credential helper can also return "not found".
if existing=$(digest_of "$IMAGE:$TAG" 2>"$work/error"); then
  if [[ "$existing" != "$digest" ]]; then
    echo "Refusing to replace $IMAGE:$TAG with a different build. Publish a new version." >&2
    exit 1
  fi
elif grep -Fxq -e "ERROR: $IMAGE:$TAG: not found" -e "$IMAGE:$TAG: not found" "$work/error"; then
  tags+=(--tag "$IMAGE:$TAG")
else
  cat "$work/error" >&2
  exit 1
fi

# Delayed jobs and retries may target an older full release.
latest=$(gh api "repos/$GITHUB_REPOSITORY/releases/latest" --jq .tag_name)
[[ -n "$latest" && "$latest" != null ]] || { echo 'Could not identify the latest full release' >&2; exit 1; }
if [[ "$latest" == "$TAG" ]]; then
  tags+=(--tag "$IMAGE:latest")
fi
if (( ${#tags[@]} )); then
  docker buildx imagetools create "${tags[@]}" "$IMAGE@$digest"
fi
for tag in "$TAG" latest; do
  if [[ "$tag" == latest && "$latest" != "$TAG" ]]; then continue; fi
  actual=$(digest_of "$IMAGE:$tag")
  [[ "$actual" == "$digest" ]] || { echo "Unexpected digest for $IMAGE:$tag" >&2; exit 1; }
done
echo "digest=$digest" >> "$GITHUB_OUTPUT"
