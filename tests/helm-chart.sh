#!/usr/bin/env bash
set -euo pipefail

chart=charts/agent-devstation
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
if helm template preview "$chart" > "$work/unset-zone.log" 2>&1; then
  echo 'Missing codex.cleanupTimezone was accepted' >&2
  exit 1
fi
grep -q 'Set codex.cleanupTimezone' "$work/unset-zone.log"
helm lint "$chart" --set codex.cleanupTimezone=UTC
helm template agent-devstation "$chart" --set codex.cleanupTimezone=UTC > "$work/headless.yaml"
grep -q 'kind: Deployment' "$work/headless.yaml"
grep -q 'replicas: 1' "$work/headless.yaml"
grep -q 'type: RuntimeDefault' "$work/headless.yaml"
grep -q 'allowPrivilegeEscalation: false' "$work/headless.yaml"
grep -Fq 'drop: [ALL]' "$work/headless.yaml"
grep -Fq 'add: [CHOWN, DAC_OVERRIDE, FOWNER, KILL, SETGID, SETUID]' "$work/headless.yaml"
grep -q 'readinessProbe:' "$work/headless.yaml"
grep -q 'livenessProbe:' "$work/headless.yaml"
grep -q 'healthcheck.sh, --live' "$work/headless.yaml"
grep -q 'sizeLimit: "10Gi"' "$work/headless.yaml"
grep -q 'sizeLimit: "1Gi"' "$work/headless.yaml"
grep -A2 '^            requests:$' "$work/headless.yaml" | grep -q 'cpu: "2"$'
grep -A2 '^            requests:$' "$work/headless.yaml" | grep -q 'memory: 4Gi$'
grep -A2 '^            limits:$' "$work/headless.yaml" | grep -q 'cpu: "8"$'
grep -A2 '^            limits:$' "$work/headless.yaml" | grep -q 'memory: 8Gi$'
grep -q 'ghcr.io/sublevate/agent-devstation:latest' "$work/headless.yaml"
test "$(grep -c 'helm.sh/resource-policy: keep' "$work/headless.yaml")" = 2
grep -q 'type: Recreate' "$work/headless.yaml"
grep -q 'storage: "20Gi"' "$work/headless.yaml"
grep -q 'storage: "30Gi"' "$work/headless.yaml"
grep -q 'automountServiceAccountToken: false' "$work/headless.yaml"
grep -A1 'name: AGENT_DEVSTATION_VSCODE_EDITOR_ENABLED' "$work/headless.yaml" | grep -q 'value: "false"'
grep -A1 'name: AGENT_DEVSTATION_VSCODE_AUTH_MODE' "$work/headless.yaml" | grep -q 'value: "password"'
if grep -Eq 'AGENT_DEVSTATION_VSCODE_PASSWORD|secretKeyRef:' "$work/headless.yaml"; then exit 1; fi
grep -A1 'name: AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE' "$work/headless.yaml" | grep -q 'value: "UTC"'
if grep -q 'AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS' "$work/headless.yaml"; then exit 1; fi
helm template custom "$chart" --set codex.cleanupTimezone=America/New_York > "$work/daily.yaml"
grep -A1 'name: AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE' "$work/daily.yaml" | grep -q 'value: "America/New_York"'
if grep -q 'AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS' "$work/daily.yaml"; then exit 1; fi
for interval in 0 600; do
  helm template custom "$chart" --set "codex.cleanupTimezone=UTC,codex.cleanupIntervalSeconds=$interval" > "$work/cleanup.yaml"
  grep -A1 'name: AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE' "$work/cleanup.yaml" | grep -q 'value: "UTC"'
  grep -A1 'name: AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS' "$work/cleanup.yaml" | grep -q "value: \"$interval\""
done
grep -A1 'name: pnpm_config_store_dir' "$work/headless.yaml" | grep -q '/var/cache/devstation/pnpm-store'
grep -q 'startupProbe:' "$work/headless.yaml"
if grep -Eq '^kind: (Service|ConfigMap|ServiceAccount|.*Role.*|PodMonitor|PrometheusRule)$|serviceAccountToken:|DEVSTATION_METRICS|KUBECONFIG|containerPort:' "$work/headless.yaml"; then
  echo 'Default chart unexpectedly enabled cluster access or monitoring' >&2
  exit 1
fi

helm template agent-devstation "$chart" --set codex.cleanupTimezone=UTC \
  --set editor.enabled=true --set editor.existingSecret=editor-password \
  --set storage.home.existingClaim=existing-home \
  --set storage.workspaces.existingClaim=existing-workspaces > "$work/editor.yaml"
grep -q '^kind: Service$' "$work/editor.yaml"
grep -A1 'name: AGENT_DEVSTATION_VSCODE_AUTH_MODE' "$work/editor.yaml" | grep -q 'value: "password"'
grep -A4 'name: AGENT_DEVSTATION_VSCODE_PASSWORD' "$work/editor.yaml" | grep -q 'key: "password"'
grep -q 'name: "editor-password"' "$work/editor.yaml"
grep -q 'claimName: "existing-home"' "$work/editor.yaml"
grep -q 'claimName: "existing-workspaces"' "$work/editor.yaml"
if grep -q '^kind: PersistentVolumeClaim$' "$work/editor.yaml"; then exit 1; fi

helm template sandbox "$chart" --set codex.cleanupTimezone=UTC \
  --set security.seccompProfile.type=Localhost,security.seccompProfile.localhostProfile=devstation.json \
  --set security.appArmorProfile.type=RuntimeDefault,resources.limits.cpu=2 \
  --set storage.home.existingClaim=home,storage.workspaces.size=50Gi > "$work/sandbox.yaml"
grep -q 'localhostProfile: devstation.json' "$work/sandbox.yaml"
grep -q 'appArmorProfile:' "$work/sandbox.yaml"
grep -A2 '^            limits:$' "$work/sandbox.yaml" | grep -q 'cpu: 2$'
grep -q 'storage: "50Gi"' "$work/sandbox.yaml"
test "$(grep -c '^kind: PersistentVolumeClaim$' "$work/sandbox.yaml")" = 1

render() {
  helm template preview "$chart" --set codex.cleanupTimezone=UTC --namespace dev-test "$@"
}

reject() {
  local message=$1
  shift
  if render "$@" > "$work/invalid.log" 2>&1 || ! grep -Fq "$message" "$work/invalid.log"; then
    echo "Expected chart validation to reject $* with '$message'" >&2
    exit 1
  fi
}

# An upgrade with --reuse-values can have the old chart defaults, with no authMode.
cp -R "$chart" "$work/legacy-editor"
sed '/^  authMode:/d' "$chart/values.yaml" > "$work/legacy-editor/values.yaml"
helm template preview "$work/legacy-editor" --is-upgrade --set codex.cleanupTimezone=UTC \
  --set editor.enabled=true,editor.existingSecret=legacy,editor.passwordKey=login > "$work/legacy-editor.yaml"
grep -A1 'name: AGENT_DEVSTATION_VSCODE_AUTH_MODE' "$work/legacy-editor.yaml" | grep -q 'value: "password"'
grep -A4 'name: AGENT_DEVSTATION_VSCODE_PASSWORD' "$work/legacy-editor.yaml" | grep -q 'name: "legacy"'
grep -A4 'name: AGENT_DEVSTATION_VSCODE_PASSWORD' "$work/legacy-editor.yaml" | grep -q 'key: "login"'
reject 'editor.existingSecret is required' --set editor.enabled=true
reject 'editor.existingSecret is required' --set editor.enabled=true,editor.authMode=password
reject 'editor.existingSecret is required' --set editor.enabled=true --set-string 'editor.existingSecret=  '
for key in '' '  ' null; do
  reject 'editor.passwordKey is required' --set editor.enabled=true,editor.existingSecret=legacy --set "editor.passwordKey=$key"
done
for mode in '' none Proxy proxxy; do
  reject 'editor.authMode must be password or proxy' --set editor.enabled=true --set-string "editor.authMode=$mode"
done
reject 'editor.authMode must be password or proxy' --set editor.authMode=false
printf 'editor:\n  enabled: true\n  existingSecret: legacy\n  authMode:\n' > "$work/blank-mode.yaml"
reject 'editor.authMode must be password or proxy' -f "$work/blank-mode.yaml"
reject 'Remove AGENT_DEVSTATION_VSCODE_AUTH_MODE' --set 'extraEnv[0].name=AGENT_DEVSTATION_VSCODE_AUTH_MODE,extraEnv[0].value=proxy'

render --set editor.enabled=true --set-string editor.authMode=proxy > "$work/proxy.yaml"
test "$(grep -c 'name: AGENT_DEVSTATION_VSCODE_AUTH_MODE' "$work/proxy.yaml")" = 1
grep -A1 'name: AGENT_DEVSTATION_VSCODE_AUTH_MODE' "$work/proxy.yaml" | grep -q 'value: "proxy"'
grep -q '^kind: Service$' "$work/proxy.yaml"
grep -q 'type: ClusterIP' "$work/proxy.yaml"
grep -q 'port: 8080' "$work/proxy.yaml"
grep -q 'targetPort: http' "$work/proxy.yaml"
grep -q 'containerPort: 8080' "$work/proxy.yaml"
if grep -Eq 'PASSWORD|secretKeyRef:' "$work/proxy.yaml"; then
  echo 'Proxy editor unexpectedly received a password or Secret reference' >&2
  exit 1
fi
reject 'Remove editor.existingSecret' --set editor.enabled=true,editor.authMode=proxy,editor.existingSecret=legacy
reject 'Remove editor.passwordKey' --set editor.enabled=true,editor.authMode=proxy,editor.passwordKey=login
for var in AGENT_DEVSTATION_VSCODE_PASSWORD VSCODE_PASSWORD PASSWORD HASHED_PASSWORD; do
  reject "Remove $var" --set editor.enabled=true,editor.authMode=proxy \
    --set-string "extraEnv[0].name=$var,extraEnv[0].valueFrom.secretKeyRef.name=legacy,extraEnv[0].valueFrom.secretKeyRef.key=password"
done

# Reject ambiguous values before they can select a different image, volume or identity.
printf 'image:\n  tag: 1.10\n' > "$work/unquoted-tag.yaml"
reject 'Quote image.tag' -f "$work/unquoted-tag.yaml"
reject 'Quote image.tag' --set image.tag=20261228
reject 'nonempty string' --set-string image.tag=
reject 'image.repository' --set image.repository=false
reject 'Quote image.digest' --set image.digest=false
for key in storage.home.existingClaim storage.workspaces.existingClaim storage.className serviceAccountName; do
  reject "Quote $key" --set "$key=0"
done
render --set-string image.tag=1.10,storage.home.existingClaim=0,storage.className=001,serviceAccountName=false \
  --set clusterAccess.enabled=true > "$work/literal-names.yaml"
grep -Fq 'image: "ghcr.io/sublevate/agent-devstation:1.10"' "$work/literal-names.yaml"
grep -Fq 'claimName: "0"' "$work/literal-names.yaml"
grep -Fq 'storageClassName: "001"' "$work/literal-names.yaml"
grep -Fq 'serviceAccountName: "false"' "$work/literal-names.yaml"
test "$(grep -c '^kind: PersistentVolumeClaim$' "$work/literal-names.yaml")" = 1
digest="sha256:$(printf '%064d' 1)"
render --set image.tag=123 --set-string "image.digest=$digest" > "$work/digest.yaml"
grep -Fq "image: \"ghcr.io/sublevate/agent-devstation@$digest\"" "$work/digest.yaml"

# Compare the effective names, including any claim generated for this release.
reject 'Use separate persistent volume claims' --set storage.home.existingClaim=shared,storage.workspaces.existingClaim=shared
reject 'Use separate persistent volume claims' --set storage.home.existingClaim=preview-workspaces
reject 'Use separate persistent volume claims' --set storage.workspaces.existingClaim=preview-home

# Older charts lack some or all of these sections when Helm reuses prior values.
render --is-upgrade --set 'dockerImageCleanup=null,clusterAccess=null,monitoring=null' > "$work/legacy.yaml"
grep -A1 'name: AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_DAYS' "$work/legacy.yaml" | grep -q 'value: "7"'
if grep -Eq 'KUBECONFIG|DEVSTATION_METRICS|serviceAccountToken:|^kind: (PodMonitor|PrometheusRule|ConfigMap)$' "$work/legacy.yaml"; then
  echo 'Upgrade enabled optional cluster access or monitoring' >&2
  exit 1
fi
render --is-upgrade --set 'dockerImageCleanup=null,sdk.dockerCliEnabled=true' \
  --set 'extraEnv[0].name=DOCKER_HOST,extraEnv[0].value=tcp://dind:2376' \
  --set 'monitoring.enabled=true,monitoring.podMonitor=null,monitoring.prometheusRule=null,monitoring.grafanaDashboard=null' > "$work/upgrade.yaml"
grep -A1 'name: AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_DAYS' "$work/upgrade.yaml" | grep -q 'value: "7"'
grep -q 'name: DEVSTATION_METRICS' "$work/upgrade.yaml"
if grep -Eq '^kind: (PodMonitor|PrometheusRule|ConfigMap)$' "$work/upgrade.yaml"; then exit 1; fi
reject 'Set DOCKER_HOST' --is-upgrade --set 'dockerImageCleanup=null,sdk.dockerCliEnabled=true'
reject 'dockerImageCleanup must be a map' --set dockerImageCleanup=false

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
grep -q 'name: "preview-kubeconfig"$' "$work/reader.yaml"
render --set clusterAccess.enabled=true,serviceAccountName=existing > "$work/existing.yaml"
grep -q '^kind: ConfigMap$' "$work/existing.yaml"
grep -q 'serviceAccountName: "existing"' "$work/existing.yaml"
grep -q 'serviceAccountToken:' "$work/existing.yaml"
if grep -Eq '^kind: (ServiceAccount|.*Role.*)$' "$work/existing.yaml"; then exit 1; fi

# The source of the kubeconfig is independent of the identity and its permissions.
render --set clusterAccess.enabled=true,clusterAccess.existingConfigMap=team.config > "$work/external-reader.yaml"
grep -q 'serviceAccountName: preview-reader$' "$work/external-reader.yaml"
grep -q '^kind: ServiceAccount$' "$work/external-reader.yaml"
grep -q '^kind: Role$' "$work/external-reader.yaml"
grep -q '^kind: RoleBinding$' "$work/external-reader.yaml"
render --set clusterAccess.enabled=true,serviceAccountName=existing --set-string clusterAccess.existingConfigMap=123 > "$work/external-existing.yaml"
grep -q 'serviceAccountName: "existing"' "$work/external-existing.yaml"
if grep -Eq '^kind: (ServiceAccount|.*Role.*)$' "$work/external-existing.yaml"; then exit 1; fi
grep -Fq 'name: "team.config"' "$work/external-reader.yaml"
grep -Fq 'name: "123"' "$work/external-existing.yaml"
for manifest in "$work/external-reader.yaml" "$work/external-existing.yaml"; do
  if grep -Eq '^kind: ConfigMap$|preview-kubeconfig|subPath:' "$manifest"; then exit 1; fi
  grep -A1 'name: KUBECONFIG' "$manifest" | grep -q 'value: /run/agent-devstation/agent/kubeconfig'
  grep -A1 'mountPath: /run/agent-devstation/agent' "$manifest" | grep -q 'readOnly: true'
  grep -A1 'key: kubeconfig' "$manifest" | grep -q 'path: kubeconfig'
  grep -A3 'name: kube-root-ca.crt' "$manifest" | grep -q 'path: ca.crt'
  grep -A2 'serviceAccountToken:' "$manifest" | grep -q 'expirationSeconds: 3600'
done
render --is-upgrade --set clusterAccess.enabled=true,clusterAccess.existingConfigMap=null > "$work/upgrade-reader.yaml"
grep -q '^kind: ConfigMap$' "$work/upgrade-reader.yaml"
grep -q 'name: "preview-kubeconfig"$' "$work/upgrade-reader.yaml"
reject 'Enable clusterAccess.enabled' --set clusterAccess.existingConfigMap=team.config
reject 'clusterAccess.existingConfigMap must be a string' --set clusterAccess.enabled=true,clusterAccess.existingConfigMap=false
reject 'valid ConfigMap name' --set clusterAccess.enabled=true,clusterAccess.existingConfigMap=team..config
reject 'conflicts with the Grafana dashboard' --set clusterAccess.enabled=true,clusterAccess.existingConfigMap=preview-dashboard \
  --set monitoring.enabled=true,monitoring.grafanaDashboard.enabled=true
render --set clusterAccess.enabled=true,clusterAccess.existingConfigMap=preview-dashboard > "$work/no-dashboard.yaml"
grep -q 'name: "preview-dashboard"' "$work/no-dashboard.yaml"
reject 'Remove AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE' --set 'extraEnv[0].name=AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE,extraEnv[0].value=UTC'
reject 'Remove AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS' --set 'codex.cleanupIntervalSeconds=0,extraEnv[0].name=AGENT_DEVSTATION_CODEX_CLEANUP_INTERVAL_SECONDS'
reject 'editor.enabled must be a boolean' --set-string editor.enabled=false --set editor.existingSecret=password
reject 'clusterAccess.enabled must be a boolean' --set-string clusterAccess.enabled=false
reject 'Remove KUBECONFIG' --set 'clusterAccess.enabled=true,extraEnv[0].name=KUBECONFIG'
for var in AGENT_DEVSTATION_VSCODE_EDITOR_ENABLED AGENT_DEVSTATION_VSCODE_PASSWORD \
    AGENT_DEVSTATION_SDK_NODE AGENT_DEVSTATION_UID DEVSTATION_CACHE_DAYS XDG_CACHE_HOME; do
  reject "Remove $var" --set editor.enabled=true,editor.existingSecret=editor-password \
    --set-string "extraEnv[0].name=$var,extraEnv[0].value=override"
done
reject 'Specify CUSTOM_VAR only once' --set 'extraEnv[0].name=CUSTOM_VAR,extraEnv[1].name=CUSTOM_VAR'
render --set-string 'extraEnv[0].name=KUBECONFIG,extraEnv[0].value=/custom/config' > "$work/custom-env.yaml"
grep -q 'value: /custom/config' "$work/custom-env.yaml"

grep -A1 'name: AGENT_DEVSTATION_DOCKER_CLI_ENABLED' "$work/headless.yaml" | grep -q 'value: "false"'
reject 'sdk.dockerCliEnabled must be a boolean' --set-string sdk.dockerCliEnabled=true
reject 'Remove dockerImageCleanup.enabled' --set dockerImageCleanup.enabled=true
reject 'Remove dockerImageCleanup.enabled' --set sdk.dockerCliEnabled=true,dockerImageCleanup.enabled=false
reject 'Set DOCKER_HOST' --set sdk.dockerCliEnabled=true
reject 'nonempty DOCKER_HOST' --set 'sdk.dockerCliEnabled=true,extraEnv[0].name=DOCKER_HOST'
reject 'either value or valueFrom' --set 'sdk.dockerCliEnabled=true,extraEnv[0].name=DOCKER_HOST,extraEnv[0].value=tcp://dind:2376,extraEnv[0].valueFrom.configMapKeyRef.name=other'
reject 'DOCKER_HOST only once' --set sdk.dockerCliEnabled=true \
  --set 'extraEnv[0].name=DOCKER_HOST,extraEnv[0].value=tcp://dind:2376,extraEnv[1].name=DOCKER_HOST'
reject 'Remove AGENT_DEVSTATION_DOCKER_CLI_ENABLED' --set 'extraEnv[0].name=AGENT_DEVSTATION_DOCKER_CLI_ENABLED'
reject 'dockerImageCleanup.days must be' --set sdk.dockerCliEnabled=true,dockerImageCleanup.days=0
reject 'Remove AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED' --set 'extraEnv[0].name=AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED'
render --set sdk.dockerCliEnabled=true,dockerImageCleanup.days=14 \
  --set 'extraEnv[0].name=DOCKER_HOST,extraEnv[0].value=tcp://dind:2376' > "$work/images.yaml"
grep -A1 'name: AGENT_DEVSTATION_DOCKER_CLI_ENABLED' "$work/images.yaml" | grep -q 'value: "true"'
if grep -q 'name: AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_ENABLED' "$work/images.yaml"; then exit 1; fi
grep -A1 'name: AGENT_DEVSTATION_DOCKER_IMAGE_CLEANUP_DAYS' "$work/images.yaml" | grep -q 'value: "14"'
render --set sdk.dockerCliEnabled=true,dockerImageCleanup.enabled=true \
  --set 'extraEnv[0].name=DOCKER_HOST,extraEnv[0].valueFrom.configMapKeyRef.name=project-docker,extraEnv[0].valueFrom.configMapKeyRef.key=host' > "$work/endpoint.yaml"
grep -q 'name: project-docker' "$work/endpoint.yaml"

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
test "$(grep -c 'alert: DevStation' "$work/prometheusRule.yaml")" = 8
grep -Fq '{{ $labels.volume }}' "$work/prometheusRule.yaml"
grep -Fq 'devstation_remote_requested{ namespace="dev-test",devstation_release="preview" } == 1' "$work/prometheusRule.yaml"
grep -q 'grafana_dashboard: "1"' "$work/grafanaDashboard.yaml"
# A sidecar may collect dashboards from several namespaces in one directory.
dashboard_file() {
  helm template "$1" "$chart" --set codex.cleanupTimezone=UTC --namespace "$2" \
    --set monitoring.enabled=true,monitoring.grafanaDashboard.enabled=true \
    --show-only templates/grafana-dashboard.yaml | sed -n 's/^  \(.*\.json\): |$/\1/p'
}
first=$(dashboard_file prod team-a)
second=$(dashboard_file a-prod team)
[[ -n "$first" && -n "$second" && "$first" != "$second" ]]
sed -n '/^    {$/,/^    }$/p' "$work/grafanaDashboard.yaml" | jq -e '
  def cleanup_panel($metric; $filter):
    any(.panels[];
      .type == "stat" and .fieldConfig.defaults.unit == "dateTimeAsIso" and
      all(.targets[].expr; contains($metric) and contains($filter) and endswith("* 1000")) and
      any(.targets[].expr; contains("cleanup=\"codex_packages\"")) and
      any(.targets[].expr; contains("cleanup=\"docker_images\"")) and
      any(.targets[].expr; contains("cleanup=\"cache\"")));
  (.panels | length) == 17 and
  cleanup_panel("devstation_cleanup_last_run_timestamp_seconds"; "> 0") and
  cleanup_panel("devstation_cleanup_next_run_timestamp_seconds"; "> time()") and
  ([.panels[].id] | unique | length) == 17 and
  ([.panels[].gridPos | . as $p | range(.y; .y+.h) as $y | range($p.x; $p.x+$p.w) as $x | [$x,$y]]
    | length == (unique | length)) and
  any(.panels[]; .title == "CPU usage" and .fieldConfig.defaults.unit == "suffix: mCPU"
    and (.targets[0].expr | contains("rate(container_cpu_usage_seconds_total") and contains("[$__rate_interval]"))) and
  any(.panels[]; .title == "RAM usage" and .fieldConfig.defaults.unit == "bytes"
    and (.targets[0].expr | contains("container_memory_working_set_bytes"))) and
  any(.panels[]; .title == "CPU throttling" and .fieldConfig.defaults.unit == "percentunit") and
  any(.panels[]; .title == "Container uptime" and .fieldConfig.defaults.unit == "dtdurations") and
  any(.panels[]; .title == "Container restarts" and .type == "stat") and
  any(.panels[]; .title == "OOM events" and .type == "stat") and
  ([.panels[] | select(.fieldConfig.defaults.unit == "binBps") | .targets[].legendFormat] | sort)
    == ["Read", "Received", "Sent", "Written"] and
  all(.panels[] | select(.type == "stat") | .targets[]; .instant == true) and
  any(.panels[].targets[]; .expr | contains("devstation_remote_probe_error")) and
  any(.panels[].targets[]; .expr | contains("devstation_storage_probe_error")) and
  all(.panels[].targets[]; .expr | contains("namespace=\"dev-test\",devstation_release=\"preview\""))
' > /dev/null

render --set editor.enabled=true,editor.existingSecret=password,clusterAccess.enabled=true \
  --set monitoring.enabled=true,monitoring.podMonitor.enabled=true,monitoring.labels.release=prom-stack \
  --set monitoring.prometheusRule.enabled=true,monitoring.grafanaDashboard.enabled=true > "$work/all.yaml"
grep -q 'containerPort: 8080' "$work/all.yaml"
grep -q 'containerPort: 9090' "$work/all.yaml"
test "$(grep -c '^kind: Service$' "$work/all.yaml")" = 1
test "$(grep -c 'release: prom-stack' "$work/all.yaml")" = 2
test "$(grep -c '^kind:' "$work/all.yaml")" = "$(grep -c '^  namespace: "dev-test"$' "$work/all.yaml")"

# A custom selector should change integration metadata only, leaving the pod selector intact.
render --set monitoring.enabled=true,monitoring.podMonitor.enabled=true,monitoring.prometheusRule.enabled=true \
  --set-string 'monitoring.labels.app\.kubernetes\.io/instance=prom' > "$work/selector.yaml"
test "$(grep -c '^    app.kubernetes.io/instance: prom$' "$work/selector.yaml")" = 2
test "$(grep -A2 '^    matchLabels:' "$work/selector.yaml" | grep -c 'app.kubernetes.io/instance: "preview"')" = 2
reject 'monitoring.labels cannot override' --set monitoring.enabled=true,monitoring.podMonitor.enabled=true \
  --set-string 'monitoring.labels.app\.kubernetes\.io/managed-by=other'

helm template 123 "$chart" --set codex.cleanupTimezone=UTC --set monitoring.enabled=true,monitoring.podMonitor.enabled=true \
  --set monitoring.prometheusRule.enabled=true,editor.enabled=true,editor.existingSecret=password \
  --set-string storage.home.existingClaim=456 > "$work/numeric.yaml"
test "$(grep -c '^  name: "123"$' "$work/numeric.yaml")" = 3
grep -Eq '^  name: "svc-123-[0-9a-f]{8}"$' "$work/numeric.yaml"
grep -q 'claimName: "456"' "$work/numeric.yaml"
helm template svc-123 "$chart" --set codex.cleanupTimezone=UTC,editor.enabled=true,editor.existingSecret=password \
  --show-only templates/service.yaml > "$work/prefixed.yaml"
grep -q '^  name: "svc-123"$' "$work/prefixed.yaml"

# Service names must be single DNS labels. Pod selectors retain the release name.
long_release="$(printf '%050d' 1).ab"
for release in editor.team 001.222 "$long_release"; do
  helm template "$release" "$chart" --set codex.cleanupTimezone=UTC --set editor.enabled=true,editor.existingSecret=password > "$work/dotted.yaml"
  service=$(awk '/^kind: Service$/ {found=1} found && /^  name:/ {gsub(/"/,"",$2); print $2; exit}' "$work/dotted.yaml")
  [[ "$service" =~ ^[a-z][a-z0-9-]*-[0-9a-f]{8}$ && ${#service} -le 63 ]]
  grep -Fq "app.kubernetes.io/instance: \"$release\"" "$work/dotted.yaml"
done
for claim in home workspaces; do
  grep -Fq "  name: $long_release-$claim" "$work/dotted.yaml"
  grep -Fq "claimName: \"$long_release-$claim\"" "$work/dotted.yaml"
done

# Two valid releases in one namespace can differ only after character 51.
prefix=$(printf '%051d' 1)
for release in "$prefix-x" "$prefix-y"; do
  helm template "$release" "$chart" --set codex.cleanupTimezone=UTC > "$work/long.yaml"
  for claim in home workspaces; do
    grep -Fxq "  name: $release-$claim" "$work/long.yaml"
    grep -Fq "claimName: \"$release-$claim\"" "$work/long.yaml"
  done
done

# A user's values file can replace the SDK defaults or explicitly turn them off.
grep -A1 'name: AGENT_DEVSTATION_SDK_PYTHON' "$work/headless.yaml" | grep -Fq 'value: "3.15"'
grep -A1 'name: AGENT_DEVSTATION_SDK_NODE' "$work/headless.yaml" | grep -Fq 'value: "24"'
grep -A1 'name: AGENT_DEVSTATION_FFMPEG_ENABLED' "$work/headless.yaml" | grep -Fq 'value: "true"'
grep -A1 'name: AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED' "$work/headless.yaml" | grep -Fq 'value: "false"'
cat > "$work/overrides.yaml" <<'YAML'
sdk:
  python: "3.13"
  node: ""
  dotnet: "10"
  ffmpegEnabled: false
YAML
render -f "$work/overrides.yaml" > "$work/overridden.yaml"
grep -A1 'name: AGENT_DEVSTATION_SDK_PYTHON' "$work/overridden.yaml" | grep -Fq 'value: "3.13"'
grep -A1 'name: AGENT_DEVSTATION_SDK_NODE' "$work/overridden.yaml" | grep -Fq 'value: ""'
grep -A1 'name: AGENT_DEVSTATION_SDK_DOTNET' "$work/overridden.yaml" | grep -Fq 'value: "10"'
grep -A1 'name: AGENT_DEVSTATION_FFMPEG_ENABLED' "$work/overridden.yaml" | grep -Fq 'value: "false"'
render --set-string sdk.python= > "$work/no-python.yaml"
grep -A1 'name: AGENT_DEVSTATION_SDK_PYTHON' "$work/no-python.yaml" | grep -Fq 'value: ""'

# YAML numbers can lose trailing zeroes before Helm sees the selector.
printf 'sdk:\n  python: 3.10\n' > "$work/unquoted.yaml"
reject 'Quote sdk.python' -f "$work/unquoted.yaml"
printf 'sdk:\n  python: "3.10"\n  go: "1.20"\n  node: 22\n' > "$work/quoted.yaml"
render -f "$work/quoted.yaml" --set sdk.java=21 > "$work/versions.yaml"
for pair in PYTHON=3.10 GO=1.20 NODE=22 JAVA=21; do
  grep -A1 "name: AGENT_DEVSTATION_SDK_${pair%=*}" "$work/versions.yaml" | grep -Fq "value: \"${pair#*=}\""
done
