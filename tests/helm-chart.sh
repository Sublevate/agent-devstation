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
grep -A1 'name: pnpm_config_store_dir' "$work/headless.yaml" | grep -q '/var/cache/devstation/pnpm-store'
grep -q 'startupProbe:' "$work/headless.yaml"
if grep -Eq '^kind: (Service|ConfigMap|ServiceAccount|.*Role.*|PodMonitor|PrometheusRule)$|serviceAccountToken:|DEVSTATION_METRICS|KUBECONFIG|containerPort:' "$work/headless.yaml"; then
  echo 'Default chart unexpectedly enabled cluster access or monitoring' >&2
  exit 1
fi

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

render() {
  helm template preview "$chart" --namespace dev-test "$@"
}

reject() {
  local message=$1
  shift
  if render "$@" > "$work/invalid.log" 2>&1 || ! grep -Fq "$message" "$work/invalid.log"; then
    echo "Expected chart validation to reject $* with '$message'" >&2
    exit 1
  fi
}

render --set clusterAccess.enabled=true,gid=1800 > "$work/reader.yaml"
grep -q 'fsGroup: 1800' "$work/reader.yaml"
grep -A1 'name: AGENT_DEVSTATION_GID' "$work/reader.yaml" | grep -q 'value: "1800"'
grep -q 'defaultMode: 0440' "$work/reader.yaml"
grep -q '^kind: ServiceAccount$' "$work/reader.yaml"
grep -q '^kind: Role$' "$work/reader.yaml"
grep -q '^kind: RoleBinding$' "$work/reader.yaml"
grep -q 'serviceAccountName: preview-reader$' "$work/reader.yaml"
grep -q 'namespace: "dev-test"' "$work/reader.yaml"
test "$(grep -c 'automountServiceAccountToken: false' "$work/reader.yaml")" = 2
test "$(grep -Fc 'verbs: ["get", "list", "watch"]' "$work/reader.yaml")" = 2
grep -Fq 'resources: ["pods", "services"]' "$work/reader.yaml"
grep -Fq 'resources: ["deployments", "replicasets"]' "$work/reader.yaml"
if grep -Eq 'ClusterRole|secrets|pods/|subPath:|^kind: Secret$| token:' "$work/reader.yaml"; then exit 1; fi
grep -q 'name: KUBECONFIG' "$work/reader.yaml"
grep -q 'value: /run/agent-devstation/agent/kubeconfig' "$work/reader.yaml"
grep -A1 'mountPath: /run/agent-devstation/agent' "$work/reader.yaml" | grep -q 'readOnly: true'
grep -q 'tokenFile: /run/agent-devstation/agent/token' "$work/reader.yaml"
grep -q 'certificate-authority: /run/agent-devstation/agent/ca.crt' "$work/reader.yaml"
grep -q 'name: kube-root-ca.crt' "$work/reader.yaml"
grep -q 'serviceAccountToken:' "$work/reader.yaml"
grep -q 'expirationSeconds: 3600' "$work/reader.yaml"
render --set clusterAccess.enabled=true,serviceAccountName=existing > "$work/existing.yaml"
grep -q 'serviceAccountName: "existing"' "$work/existing.yaml"
grep -q 'serviceAccountToken:' "$work/existing.yaml"
if grep -Eq '^kind: (ServiceAccount|.*Role.*)$' "$work/existing.yaml"; then exit 1; fi
reject 'clusterAccess.enabled must be a boolean' --set-string clusterAccess.enabled=false
reject 'Remove KUBECONFIG' --set 'clusterAccess.enabled=true,extraEnv[0].name=KUBECONFIG'

render --set monitoring.enabled=true > "$work/metrics.yaml"
grep -A1 'name: DEVSTATION_METRICS' "$work/metrics.yaml" | grep -q 'value: "true"'
grep -q 'containerPort: 9090' "$work/metrics.yaml"
if grep -Eq '^kind: (Service|ConfigMap|PodMonitor|PrometheusRule)$|serviceAccountToken:' "$work/metrics.yaml"; then exit 1; fi
reject 'Monitoring enabled flags must be booleans' --set-string monitoring.enabled=false
reject 'Remove DEVSTATION_METRICS' --set 'monitoring.enabled=true,extraEnv[0].name=DEVSTATION_METRICS'
for integration in podMonitor prometheusRule grafanaDashboard; do
  reject 'Enable monitoring.enabled' --set "monitoring.$integration.enabled=true"
  render --set "monitoring.enabled=true,monitoring.$integration.enabled=true" > "$work/$integration.yaml"
  test "$(grep -Ec '^kind: (PodMonitor|PrometheusRule|ConfigMap)$' "$work/$integration.yaml")" = 1
done
grep -q '^kind: PodMonitor$' "$work/podMonitor.yaml"
grep -q 'port: metrics$' "$work/podMonitor.yaml"
grep -q 'path: /metrics$' "$work/podMonitor.yaml"
grep -q 'targetLabel: devstation_release$' "$work/podMonitor.yaml"
grep -q '^kind: PrometheusRule$' "$work/prometheusRule.yaml"
test "$(grep -c 'alert: DevStation' "$work/prometheusRule.yaml")" = 6
grep -Fq '{{ $labels.volume }}' "$work/prometheusRule.yaml"
grep -Fq 'devstation_remote_requested{ namespace="dev-test",devstation_release="preview" } == 1' "$work/prometheusRule.yaml"
grep -q 'grafana_dashboard: "1"' "$work/grafanaDashboard.yaml"
sed -n '/^    {$/,/^    }$/p' "$work/grafanaDashboard.yaml" | jq -e '
  (.panels | length) == 6 and
  all(.panels[].targets[]; .expr | contains("namespace=\"dev-test\",devstation_release=\"preview\""))
' > /dev/null

render --set editor.enabled=true,editor.existingSecret=password,clusterAccess.enabled=true \
  --set monitoring.enabled=true,monitoring.podMonitor.enabled=true,monitoring.labels.release=prom-stack \
  --set monitoring.prometheusRule.enabled=true,monitoring.grafanaDashboard.enabled=true > "$work/all.yaml"
grep -q 'containerPort: 8080' "$work/all.yaml"
grep -q 'containerPort: 9090' "$work/all.yaml"
test "$(grep -c '^kind: Service$' "$work/all.yaml")" = 1
test "$(grep -c 'release: prom-stack' "$work/all.yaml")" = 2
