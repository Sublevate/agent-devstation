#!/usr/bin/env bash
# Read Trivy's after.json and optional before.json in the scan's temporary directory.
set -euo pipefail
export LC_ALL=C
mode=$1 arch=$2 digest=$3

collect() {
  jq -e '(.Results | type == "array" and length > 0) and .Metadata.OS.Family == "ubuntu"' "$1.json" >/dev/null
  jq -r '.Results[].Vulnerabilities[]? |
    select(.Severity == "CRITICAL" or .Severity == "HIGH") |
    select((.FixedVersion // "") != "") |
    [.Severity,.VulnerabilityID,.PkgName] | @tsv' "$1.json" | sort -u > "$1.fixed"
  jq -r '.Results[].Vulnerabilities[]? |
    select(.Severity == "CRITICAL" and (.FixedVersion // "") == "") |
    [.VulnerabilityID,.PkgName] | @tsv' "$1.json" | sort -u > "$1.unfixed"
}

changes() {
  if [[ -f before.json ]]; then
    echo "Added $(comm -13 "before.$1" "after.$1" | wc -l | tr -d ' ') · Removed $(comm -23 "before.$1" "after.$1" | wc -l | tr -d ' ')"
  fi
}

collect after
if [[ -f before.json ]]; then collect before; fi
echo "### Trivy · linux/$arch · advisories by package"
echo
if [[ "$mode" == compare ]]; then
  echo "Baseline digest: ${digest:-unavailable}"
else
  echo "Published digest: $digest"
fi
echo
awk '{ totals[$1]++ } END {printf "Fixable: Critical %d · High %d\n",totals["CRITICAL"],totals["HIGH"]}' after.fixed
changes fixed
echo
echo "Critical without a published fix: $(awk 'END {print NR}' after.unfixed)"
changes unfixed
if [[ -s after.unfixed ]]; then
  echo
  echo '| Advisory | Package |'
  echo '| --- | --- |'
  # Escape untrusted identifiers for the Actions Markdown summary.
  awk -F '\t' '{gsub(/[^A-Za-z0-9._+@:\/\t-]/,"?"); print "| `" $1 "` | `" $2 "` |"}' after.unfixed
fi
