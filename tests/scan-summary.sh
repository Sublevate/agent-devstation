#!/usr/bin/env bash
set -euo pipefail

summarize=$PWD/scripts/summarize-scans.sh
scan=$PWD/scripts/scan-images.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
cat > after.json <<'JSON'
{"Metadata":{"OS":{"Family":"ubuntu"},"ImageConfig":{"os":"linux","architecture":"amd64"}},
 "Results":[{"Class":"os-pkgs","Type":"ubuntu","Target":"local (ubuntu 26.04)","Vulnerabilities":[
  {"Severity":"CRITICAL","VulnerabilityID":"CVE-A","PkgName":"lib-a","InstalledVersion":"0.9","FixedVersion":"1.0"},
  {"Severity":"HIGH","VulnerabilityID":"CVE-B","PkgName":"pkg","FixedVersion":"1.0"},
  {"Severity":"HIGH","VulnerabilityID":"CVE-C","PkgName":"pkg"},
  {"Severity":"CRITICAL","VulnerabilityID":"CVE-D","PkgName":"@org/package","FixedVersion":""},
  {"Severity":"CRITICAL","VulnerabilityID":"CVE-D","PkgName":"@org/package","FixedVersion":null},
  {"Severity":"CRITICAL","VulnerabilityID":"CVE-D","PkgName":"lib|unsafe"}
]},{"Class":"lang-pkgs","Type":"gobinary","Target":"/usr/bin/test","Vulnerabilities":[
  {"Severity":"HIGH","VulnerabilityID":"CVE-A","PkgName":"lib-a","InstalledVersion":"1.9","FixedVersion":"2.0"}
]}]}
JSON
bash "$summarize" published amd64 test-digest > summary
grep -Fx 'Published digest: test-digest' summary
grep -Fx 'Fixable: Critical 1 · High 1' summary
grep -Fx 'Critical without a published fix: 2' summary
grep -Fx '| `CVE-D` | `@org/package` |' summary
grep -Fx '| `CVE-D` | `lib?unsafe` |' summary
grep -Fx '| `lib-a` | 1 | 0 | `0.9`, `1.9` | `1.0`, `2.0` |' summary
grep -Fx '| `pkg` | 0 | 1 | — | `1.0` |' summary
if grep -Eq 'Added|CVE-C' summary; then exit 1; fi

# Count unique advisories per package. Keep untrusted fields inside the table.
mv after.json original.json
jq '.Results[0].Vulnerabilities += [
      (.Results[0].Vulnerabilities[0] | .Severity = "HIGH" | .VulnerabilityID = "CVE-E"),
      (.Results[0].Vulnerabilities[1] | .PkgName = "@org/lib|x" |
        .InstalledVersion = "1.0`\n<x>" | .FixedVersion = "2:3.0~rc1+4, 3.1")
    ]' original.json > after.json
bash "$summarize" compare amd64 '' > summary
grep -Fx 'Fixable: Critical 1 · High 3' summary
grep -Fx '| `lib-a` | 1 | 1 | `0.9`, `1.9` | `1.0`, `2.0` |' summary
grep -Fx '| `@org/lib?x` | 0 | 1 | `1.0???x?` | `2:3.0~rc1+4, 3.1` |' summary
jq '.Results[0].Vulnerabilities[0].InstalledVersion = []' original.json > after.json
if bash "$summarize" compare amd64 '' > summary 2> errors; then exit 1; fi
test ! -s summary
mv original.json after.json

bash "$summarize" compare amd64 '' > summary
grep -Fx 'Baseline digest: unavailable' summary
if grep -q 'Added' summary; then exit 1; fi
jq '.Results |= .[0:1] | .Results[0].Vulnerabilities |= [.[1], (.[0] | del(.FixedVersion))]' after.json > before.json
bash "$summarize" compare amd64 test-base > summary
grep -Fx 'Added 1 · Removed 0' summary
grep -Fx 'Added 2 · Removed 1' summary
grep -Fq 'Baseline fixable findings by package' summary
test "$(grep -Fc '| `pkg` | 0 | 1 |' summary)" -eq 2
test "$(grep -Fc '| `lib-a` | 1 | 0 |' summary)" -eq 1

# A change in the highest severity does not add or remove a pair.
jq '.Results[0].Vulnerabilities[0].Severity = "HIGH"' after.json > before.json
bash "$summarize" compare amd64 test-base > summary
grep -Fx 'Fixable: Critical 1 · High 1' summary
test "$(grep -Fxc 'Added 0 · Removed 0' summary)" -eq 2

check_candidate_only() {
  grep -q '^::warning::' errors
  grep -Fxq 'Baseline digest: unavailable' summary
  grep -Fxq 'Fixable: Critical 1 · High 1' summary
  grep -Fxq 'Critical without a published fix: 2' summary
  grep -Fq '| `lib-a` | 1 | 0 |' summary
  if grep -Eq 'Added|Removed|Baseline fixable' summary; then exit 1; fi
}

for report in '{"Results":[]}' '{"Metadata":'; do
  echo "$report" > before.json
  bash "$summarize" compare amd64 test-base > summary 2> errors
  check_candidate_only
done

# A missing OS scan or unreadable finding must never masquerade as zero findings.
cp after.json original.json
for mutation in '.Results = [{}]' '.Results |= .[1:]' '.Results[0].Type = "debian"' \
    '.Results[0].Target = " "' '.Results[0].Vulnerabilities = [{}]' \
    '.Results[1].Vulnerabilities[0].Severity = "CRITICL"' \
    '.Metadata.ImageConfig.architecture = false' 'del(.Metadata.ImageConfig.os)'; do
  jq "$mutation" original.json > before.json
  bash "$summarize" compare amd64 test-base > summary 2> errors
  check_candidate_only
  cp before.json after.json
  if bash "$summarize" compare amd64 '' > summary 2> errors; then
    echo "Accepted malformed candidate: $mutation" >&2
    exit 1
  fi
  test ! -s summary
  cp original.json after.json
done

# A single-platform baseline digest may point to a different architecture.
jq '.Metadata.ImageConfig = {architecture:"arm64",os:"linux"}' after.json > before.json
bash "$summarize" compare amd64 test-base > summary 2> errors
check_candidate_only
cp before.json after.json
bash "$summarize" published arm64 test-digest > summary
grep -Fxq 'Fixable: Critical 1 · High 1' summary
if bash "$summarize" published amd64 test-digest > summary 2> errors; then exit 1; fi
test ! -s summary
jq '.Metadata.ImageConfig = {architecture:"amd64",os:"windows"}' original.json > after.json
if bash "$summarize" compare amd64 '' > summary 2> errors; then exit 1; fi
test ! -s summary

# Clean OS targets can omit the vulnerability array entirely.
jq '.Results |= .[0:1] | del(.Results[0].Vulnerabilities)' original.json > after.json
bash "$summarize" published amd64 test-digest > summary
grep -Fx 'Fixable: Critical 0 · High 0' summary
if grep -Fq 'Fixable findings by package' summary; then exit 1; fi
mv original.json after.json

# Exercise the full scan path offline. A failed scanner can leave valid JSON.
mkdir bin
cat > bin/mock <<'SH'
#!/usr/bin/env bash
set -euo pipefail
case "${0##*/}" in
  uname) echo x86_64 ;;
  curl) : ;;
  sha256sum) cat >/dev/null ;;
  tar) cp "$FIXTURES/bin/mock" trivy ;;
  docker) exit 1 ;;
  trivy)
    case " $* " in
      *' --download-'*) if [[ ${FAIL_STAGE:-} == db ]]; then exit 40; fi ;;
      *' --output after.json '*)
        cp "$FIXTURES/after.json" after.json
        if [[ ${FAIL_STAGE:-} == scan ]]; then exit 41; fi ;;
      *' --output before.json '*) cp "$FIXTURES/after.json" before.json; exit 42 ;;
      *) exit 99 ;;
    esac ;;
  *) exit 99 ;;
esac
SH
chmod +x bin/mock
for tool in uname curl sha256sum tar docker; do ln -s mock "bin/$tool"; done
valid_digest="sha256:$(printf '%064d' 1)"
for digest in invalid "$valid_digest"; do
  : > step-summary
  FIXTURES="$work" PATH="$work/bin:$PATH" BASE_DIGEST="$digest" GITHUB_STEP_SUMMARY="$work/step-summary" \
    bash "$scan" compare amd64 local-image > summary 2> errors
  check_candidate_only
  cmp summary step-summary
done
grep -q 'Baseline scan failed' errors

# A scanner failure must fail CI even if a candidate report was written.
for stage in db scan malformed; do
  : > step-summary
  if [[ "$stage" == malformed ]]; then echo '{"Results":[]}' > after.json; fi
  if FIXTURES="$work" PATH="$work/bin:$PATH" FAIL_STAGE="$stage" BASE_DIGEST="$valid_digest" \
      GITHUB_STEP_SUMMARY="$work/step-summary" bash "$scan" compare amd64 local-image > summary 2> errors; then
    echo "Unexpected success for candidate failure at $stage" >&2
    exit 1
  fi
  test ! -s step-summary
done
grep -q 'Invalid linux/amd64 image scan report' errors

echo '{"Results":[]}' > after.json
if bash "$summarize" compare amd64 test-base > summary 2> errors; then exit 1; fi
grep -q 'Invalid linux/amd64 image scan report' errors
test ! -s summary
