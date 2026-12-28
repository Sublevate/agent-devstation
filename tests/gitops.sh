#!/usr/bin/env bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work"
export PATH="$work:$PATH"
run() { bash scripts/gitops.sh "$@"; }
run checkpoint example 'Review the rollout'
run resume example | jq -e '.summary=="Review the rollout"'
test -s "$HOME/.local/state/devstation/example.json"
for invalid in ../escape /absolute team/../escape team/./sample team//sample team/ ' ' $'bad\nname'; do
  if run checkpoint "$invalid" bad; then exit 1; fi
done
cat > "$work/gh" <<'SH'
#!/bin/bash
if [[ $2 == view ]]; then printf '%040d\n' 1; fi
SH
cat > "$work/kubectl" <<'SH'
#!/bin/bash
if [[ $2 == get ]]; then
  echo '{"status":{"health":{"status":"Healthy"},"sync":{"revision":"0000000000000000000000000000000000000001","status":"Synced"}}}'
fi
SH
cat > "$work/curl" <<'SH'
#!/bin/bash
echo "${HTTP_CODE:-200}"
SH
chmod +x "$work/gh" "$work/kubectl" "$work/curl"
if HTTP_CODE=503 run verify example owner/repo 42 app ns deploy https://example.org/; then exit 1; fi
run resume example | jq -e '.summary=="Checking HTTPS endpoint"'
run retry example
run resume | grep 'Verified deploy'

# Project identifiers are the checkout paths shown by devstation projects.
for project in 'Second project' team/sample .worktrees/sample/feature; do
  if HTTP_CODE=503 run verify "$project" owner/repo 42 app ns deploy https://example.org/; then exit 1; fi
  run checkpoint "$project" 'Try again'
  run resume "$project" | jq -e --arg p "$project" '.project == $p and .summary == "Try again" and .delivery[1] == "42"'
  run retry "$project"
done
test "$(run resume | grep -c 'Verified deploy')" = 4
