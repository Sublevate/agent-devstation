#!/usr/bin/env bash
set -euo pipefail

chart=charts/agent-devstation
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
helm lint "$chart"
helm template agent-devstation "$chart" > "$work/headless.yaml"
grep -q 'kind: Deployment' "$work/headless.yaml"
grep -q 'replicas: 1' "$work/headless.yaml"
grep -q 'type: RuntimeDefault' "$work/headless.yaml"
grep -q 'allowPrivilegeEscalation: false' "$work/headless.yaml"
grep -Fq 'drop: [ALL]' "$work/headless.yaml"
grep -q 'readinessProbe:' "$work/headless.yaml"
grep -q 'livenessProbe:' "$work/headless.yaml"
grep -q 'healthcheck.sh, --live' "$work/headless.yaml"
grep -q 'sizeLimit: "10Gi"' "$work/headless.yaml"
grep -q 'sizeLimit: "1Gi"' "$work/headless.yaml"
grep -q 'ghcr.io/sublevate/agent-devstation:latest' "$work/headless.yaml"
test "$(grep -c 'helm.sh/resource-policy: keep' "$work/headless.yaml")" = 2
grep -q 'type: Recreate' "$work/headless.yaml"
grep -q 'storage: "20Gi"' "$work/headless.yaml"
grep -q 'storage: "30Gi"' "$work/headless.yaml"
grep -q 'automountServiceAccountToken: false' "$work/headless.yaml"
grep -q 'startupProbe:' "$work/headless.yaml"
if grep -q '^kind: Service$' "$work/headless.yaml"; then exit 1; fi

helm template agent-devstation "$chart" \
  --set editor.enabled=true --set editor.existingSecret=editor-password \
  --set storage.home.existingClaim=existing-home \
  --set storage.workspaces.existingClaim=existing-workspaces > "$work/editor.yaml"
grep -q '^kind: Service$' "$work/editor.yaml"
grep -q 'name: "editor-password"' "$work/editor.yaml"
grep -q 'claimName: existing-home' "$work/editor.yaml"
grep -q 'claimName: existing-workspaces' "$work/editor.yaml"
if grep -q '^kind: PersistentVolumeClaim$' "$work/editor.yaml"; then exit 1; fi
if helm template agent-devstation "$chart" --set editor.enabled=true > /dev/null 2>&1; then
  echo 'The editor must require an existing password secret' >&2
  exit 1
fi

helm template sandbox "$chart" \
  --set security.seccompProfile.type=Localhost,security.seccompProfile.localhostProfile=devstation.json \
  --set security.appArmorProfile.type=RuntimeDefault,resources.limits.cpu=2 \
  --set storage.home.existingClaim=home,storage.workspaces.size=50Gi > "$work/sandbox.yaml"
grep -q 'localhostProfile: devstation.json' "$work/sandbox.yaml"
grep -q 'appArmorProfile:' "$work/sandbox.yaml"
grep -q 'storage: "50Gi"' "$work/sandbox.yaml"
test "$(grep -c '^kind: PersistentVolumeClaim$' "$work/sandbox.yaml")" = 1
