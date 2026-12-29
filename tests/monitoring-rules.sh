#!/usr/bin/env bash
set -euo pipefail

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# Test the deployed rules. The PrometheusRule spec is a Prometheus rules file.
helm template preview charts/agent-devstation --namespace dev-test \
  --set codex.cleanupTimezone=UTC \
  --set monitoring.enabled=true,monitoring.prometheusRule.enabled=true \
  --show-only templates/monitoring.yaml |
  sed -n '/^spec:$/,$p' | sed '1d;s/^  //' > "$work/rules.yaml"
grep -q '^groups:' "$work/rules.yaml"
# Evaluate the rendered queries as test-only recording rules. Use two minutes
# for both the selected range and the rate window (four 30-second scrapes).
printf '\n  - name: dashboard\n    rules:\n' >> "$work/rules.yaml"
helm template preview charts/agent-devstation --namespace dev-test \
  --set codex.cleanupTimezone=UTC,monitoring.enabled=true,monitoring.grafanaDashboard.enabled=true \
  --show-only templates/grafana-dashboard.yaml |
  sed -n '/^    {$/,/^    }$/p' | jq -er '
    .panels[] | select(.id >= 8 and .id <= 15) | .id as $panel | .targets[] |
    (.expr | split("$__rate_interval") | join("2m") | split("$__range") | join("2m") | tojson) as $expr |
    "      - record: test_panel_\($panel)_\(.refId)\n        expr: \($expr)"
  ' >> "$work/rules.yaml"
cp tests/monitoring-rules.yaml "$work/tests.yaml"
if command -v promtool >/dev/null; then
  (cd "$work" && promtool test rules tests.yaml)
else
  docker run --rm --network none --user "$(id -u):$(id -g)" \
    -v "$work:/rules:ro" -w /rules --entrypoint /bin/promtool \
    prom/prometheus@sha256:a6f2ddb4d32d78318cb4b13444db5bc15121785be19b74599ae1067a9a20761c \
    test rules tests.yaml
fi
