#!/usr/bin/env bash
set -euo pipefail
[[ $SOURCE_SHA =~ ^[0-9a-f]{40}$ && $DIGEST =~ ^sha256:[0-9a-f]{64}$ ]] || exit 2
[[ $TAG =~ ^v(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*)){2}$ ]] || exit 2
version=${TAG#v}
name=agent-devstation
ref="$CHART_REGISTRY/$name"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# On manual retries the publisher runs from main, but the chart belongs to the release commit.
git archive "$SOURCE_SHA" "charts/$name" | tar -x -C "$work"
chart="$work/charts/$name"
yq -i '.image.repository = strenv(IMAGE) | .image.tag = strenv(TAG) | .image.digest = strenv(DIGEST)' "$chart/values.yaml"
yq -i '.annotations."org.opencontainers.image.source" = ("https://github.com/" + strenv(GITHUB_REPOSITORY)) |
       .annotations."org.opencontainers.image.revision" = strenv(SOURCE_SHA)' "$chart/Chart.yaml"
helm package "$chart" --version "$version" --app-version "$TAG" --destination "$work"
package="$work/$name-$version.tgz"
rendered=$(helm template "$name" "$package" --set-string codex.cleanupTimezone=UTC --show-only templates/deployment.yaml |
  yq '.spec.template.spec.containers[] | select(.name == "agent-devstation") | .image')
[[ "$rendered" == "$IMAGE@$DIGEST" ]] || { echo "Unexpected chart image: $rendered" >&2; exit 1; }

pull_chart() {
  helm pull "$ref" --version "$version" --untar --untardir "$work/published"
}

# Only a missing version permits a write. Authentication and network errors must fail the run.
if ! pull_chart 2>"$work/error"; then
  missing="${ref#oci://}:$version: not found"
  error=$(<"$work/error")
  if [[ $error != "Error: $missing" && $error != "Error: failed to perform \"FetchReference\" on source: $missing" ]]; then
    cat "$work/error" >&2
    exit 1
  fi
  helm push "$package" "$CHART_REGISTRY"
  pull_chart
fi

# Compare files since Helm archives can have different timestamps on a retry.
tar -xmzf "$package" -C "$work"
if ! diff -qr "$work/$name" "$work/published/$name"; then
  echo "Refusing to replace $ref:$version with different contents. Publish a new version." >&2
  exit 1
fi
printf '### Published Helm chart\n\n    CHART=%s\n    VERSION=%s\n    IMAGE=%s@%s\n' \
  "$ref" "$version" "$IMAGE" "$DIGEST" >> "$GITHUB_STEP_SUMMARY"
