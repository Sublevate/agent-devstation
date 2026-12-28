#!/usr/bin/env bash
# Use one Trivy database snapshot per comparison, on a runner of either architecture.
set -euo pipefail

mode=${1:?compare or published}
arch=${2:?target architecture}
image=ghcr.io/sublevate/agent-devstation
[[ "$arch" == amd64 || "$arch" == arm64 ]] || exit 2
case "$mode" in
  compare)
    candidate=${3:?local image}
    digest=${BASE_DIGEST:-}
    if [[ -z "$digest" ]]; then
      [[ ${BASE_SHA-} =~ ^[0-9a-f]{40}$ ]] || exit 2
      digest=$(docker buildx imagetools inspect "$image:nightly-$BASE_SHA" | awk '/^Digest:/ {print $2; found=1} END {exit !found}') || {
        echo "::warning::No readable base image for $BASE_SHA. Reporting the candidate alone."
        digest=''
      }
    fi ;;
  published) digest=${3:?published digest} ;;
  *) exit 2 ;;
esac
[[ -z "$digest" || "$digest" =~ ^sha256:[a-f0-9]{64}$ ]] || exit 2

case $(uname -m) in
  x86_64) platform=64bit; sha=c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6 ;;
  aarch64) platform=ARM64; sha=fd74c0251b136a68532f1cdbe38c3a52c2da1b4f11b0b81f643babfbc36ca595 ;;
  *) exit 2 ;;
esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
curl -fsSL --retry 3 --max-time 180 "https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_Linux-$platform.tar.gz" -o trivy.tar.gz
echo "$sha  trivy.tar.gz" | sha256sum --check
tar -xzf trivy.tar.gz trivy
export TRIVY_CACHE_DIR="$work/cache"
args=(--quiet --disable-telemetry --skip-version-check --timeout 15m --platform "linux/$arch" --scanners vuln)
./trivy image "${args[@]}" --download-db-only
./trivy image "${args[@]}" --download-java-db-only
scan() {
  ./trivy image "${args[@]}" --skip-db-update --skip-java-db-update --image-src "$1" \
    --severity HIGH,CRITICAL --ignore-unfixed --format json --output "$3.json" "$2"
  jq -e '(.Results | length) > 0 and (.Metadata.OS.Family == "ubuntu")' "$3.json" >/dev/null
  jq -r '.Results[].Vulnerabilities[]? | select((.FixedVersion // "") != "") |
      [.Severity,.VulnerabilityID,.PkgName] | @tsv' "$3.json" | LC_ALL=C sort -u > "$3.tsv"
}
if [[ "$mode" == published ]]; then
  scan remote "$image@$digest" after
else
  scan docker "$candidate" after
  if [[ -n "$digest" ]]; then scan remote "$image@$digest" before; fi
fi
{
  echo "### Trivy · linux/$arch · fixable advisories by package"
  echo
  if [[ "$mode" == compare ]]; then
    echo "Baseline digest: ${digest:-unavailable}"
  else
    echo "Published digest: $digest"
  fi
  awk '{ totals[$1]++ } END {printf "Critical %d · High %d\n",totals["CRITICAL"],totals["HIGH"]}' after.tsv
  if [[ -f before.tsv ]]; then
    echo "Added $(LC_ALL=C comm -13 before.tsv after.tsv | wc -l) · Removed $(LC_ALL=C comm -23 before.tsv after.tsv | wc -l)"
  fi
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
