#!/usr/bin/env bash
# Read Trivy's after.json and optional before.json in the scan's temporary directory.
set -euo pipefail
export LC_ALL=C
mode=$1 arch=$2 digest=$3

collect() {
  local category
  # A pair may appear in several targets with different severity ratings.
  # Count the pair once at its highest rating, retaining all affected versions.
  jq -s --arg arch "$arch" '
    def nonblank: type == "string" and test("\\S");
    if length != 1 or .[0].Metadata.OS.Family != "ubuntu" or
       (.[0].Results | type != "array" or
        (any(.[]; .Class == "os-pkgs" and .Type == "ubuntu" and (.Target | nonblank)) | not))
    then error("Expected one Trivy report with an Ubuntu package target") else .[0] end |
    if .Metadata.ImageConfig.architecture != $arch or .Metadata.ImageConfig.os != "linux"
    then error("Unexpected image platform in Trivy report") else . end |
    [.Results[] |
      if type != "object" or (.Vulnerabilities != null and (.Vulnerabilities | type != "array"))
      then error("Invalid Trivy result") else .Vulnerabilities[]? end |
      if (.Severity | IN("UNKNOWN", "LOW", "MEDIUM", "HIGH", "CRITICAL") | not) or
         ([.VulnerabilityID, .PkgName] | any(nonblank | not)) or
         ([.InstalledVersion, .FixedVersion] | any(. != null and type != "string"))
      then error("Invalid Trivy advisory") else . end |
      select(.Severity == "CRITICAL" or .Severity == "HIGH") |
      (if (.FixedVersion // "") != "" then "fixed"
       elif .Severity == "CRITICAL" then "unfixed" else empty end) as $category |
      {category: $category, id: .VulnerabilityID, package: .PkgName,
       severity: .Severity, installed: .InstalledVersion, fix: .FixedVersion}
    ] | group_by([.category, .id, .package]) | map(
      (max_by(.severity == "CRITICAL") | {category, id, package, severity}) +
      {installed: map(.installed), fixes: map(.fix)}
    )
  ' "$1.json" > "$1.pairs" || return 1
  for category in fixed unfixed; do
    jq -r --arg category "$category" '.[] | select(.category == $category) | [.id, .package] | @tsv' "$1.pairs" |
      sort > "$1.$category" || return 1
  done
}

fixable_packages() {
  echo '| Package | Critical | High | Installed versions | Reported fixes |'
  echo '| --- | ---: | ---: | --- | --- |'
  # Keep untrusted identifiers and version strings inside Markdown code spans.
  jq -r '
    def code: "`" + gsub("[^A-Za-z0-9._+@:/~, -]"; "?") + "`";
    def versions:
      map(select(. != null and . != "")) | unique | map(code) |
      if length == 0 then "—" else join(", ") end;
    map(select(.category == "fixed")) | group_by(.package) | map({
      package: .[0].package,
      critical: (map(select(.severity == "CRITICAL")) | length),
      high: (map(select(.severity == "HIGH")) | length),
      installed: (map(.installed[]) | versions),
      fixes: (map(.fixes[]) | versions)
    }) | sort_by(-.critical, -.high, .package)[] |
    "| \(.package | code) | \(.critical) | \(.high) | \(.installed) | \(.fixes) |"
  ' "$1.pairs"
}

changes() {
  if [[ "$mode" == compare && -n "$digest" ]]; then
    echo "Added $(comm -13 "before.$1" "after.$1" | wc -l | tr -d ' ') · Removed $(comm -23 "before.$1" "after.$1" | wc -l | tr -d ' ')"
  fi
}

collect after || { echo "Invalid linux/$arch image scan report" >&2; exit 1; }
if [[ "$mode" == compare && -n "$digest" ]] && ! collect before; then
  echo "::warning::Invalid baseline report for linux/$arch. Reporting the candidate alone." >&2
  digest=''
fi
echo "### Trivy · linux/$arch · advisories by package"
echo
if [[ "$mode" == compare ]]; then
  echo "Baseline digest: ${digest:-unavailable}"
else
  echo "Published digest: $digest"
fi
echo
jq -r '
  def count($severity): map(select(.category == "fixed" and .severity == $severity)) | length;
  "Fixable: Critical \(count("CRITICAL")) · High \(count("HIGH"))"
' after.pairs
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
if [[ -s after.fixed ]]; then
  echo
  echo '#### Fixable findings by package'
  echo
  fixable_packages after
fi
if [[ "$mode" == compare && -n "$digest" && -s before.fixed ]]; then
  echo
  echo '<details><summary>Baseline fixable findings by package</summary>'
  echo
  fixable_packages before
  echo
  echo '</details>'
fi
