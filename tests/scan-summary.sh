#!/usr/bin/env bash
set -euo pipefail

summarize=$PWD/scripts/summarize-scans.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
cat > after.json <<'JSON'
{"Metadata":{"OS":{"Family":"ubuntu"}},"Results":[{"Vulnerabilities":[
  {"Severity":"CRITICAL","VulnerabilityID":"CVE-A","PkgName":"lib-a","FixedVersion":"1.0"},
  {"Severity":"HIGH","VulnerabilityID":"CVE-B","PkgName":"pkg","FixedVersion":"1.0"},
  {"Severity":"HIGH","VulnerabilityID":"CVE-C","PkgName":"pkg"},
  {"Severity":"CRITICAL","VulnerabilityID":"CVE-D","PkgName":"@org/package","FixedVersion":""},
  {"Severity":"CRITICAL","VulnerabilityID":"CVE-D","PkgName":"@org/package","FixedVersion":null},
  {"Severity":"CRITICAL","VulnerabilityID":"CVE-D","PkgName":"lib|unsafe"}
]}]}
JSON
bash "$summarize" published arm64 test-digest > summary
grep -Fx 'Published digest: test-digest' summary
grep -Fx 'Fixable: Critical 1 · High 1' summary
grep -Fx 'Critical without a published fix: 2' summary
grep -Fx '| `CVE-D` | `@org/package` |' summary
grep -Fx '| `CVE-D` | `lib?unsafe` |' summary
if grep -Eq 'Added|CVE-C' summary; then exit 1; fi

bash "$summarize" compare amd64 '' > summary
grep -Fx 'Baseline digest: unavailable' summary
if grep -q 'Added' summary; then exit 1; fi
jq '.Results[0].Vulnerabilities |= [.[1], (.[0] | del(.FixedVersion))]' after.json > before.json
bash "$summarize" compare amd64 test-base > summary
grep -Fx 'Added 1 · Removed 0' summary
grep -Fx 'Added 2 · Removed 1' summary
echo '{"Results":[]}' > after.json
if bash "$summarize" compare amd64 test-base; then exit 1; fi
