# Agent Devstation on Kubernetes

Agent Devstation can run as a single-user workspace directly on Kubernetes. The chart uses a single replica with a `Recreate` deployment strategy to avoid two pods sharing the same agent state. The home and workspace mount paths match Compose, so the same product can recover SDK configuration and agent sign-ins after the pod is replaced.

The image includes kubectl, Helm, Argo CD CLI, talosctl, kustomize, yq, kubectx, kubens, full FFmpeg and [devstation](cli.md). Use `devstation status` in the terminal to check the running workstation. [Cluster access](#cluster-access) and [monitoring](#monitoring) are disabled by default.

## Install

Use the chart in this repository. By default it creates a 20 GiB home claim and a 30 GiB project claim using the cluster's default storage class. Set `storage.className` to select another class. A release can be pinned with `image.digest` and a private registry can be configured through `image.repository` and `imagePullSecrets`.

Set `codex.cleanupTimezone` on installation and upgrades. It has no default. Replace the example time zone below with your IANA time zone. Helm rejects an empty value, and the container rejects an unknown zone before startup.

When upgrading a preview installation, `--reuse-values` can carry forward the old hourly Codex cleanup interval. To switch to daily cleanup at 03:00, set `codex.cleanupIntervalSeconds` to `null` in your values file or pass `--set codex.cleanupIntervalSeconds=null` on upgrade. Docker image cleanup always uses the daily schedule when Docker is enabled.

```sh
helm upgrade --install agent-devstation ./charts/agent-devstation \
  --namespace agent-devstation --create-namespace \
  --set-string codex.cleanupTimezone=America/New_York
kubectl -n agent-devstation rollout status deployment/agent-devstation
kubectl -n agent-devstation exec -it deployment/agent-devstation -- gosu dev bash
```

The default image is `ghcr.io/sublevate/agent-devstation:latest`. Use a build that contains the CLI and health scripts. Before the first release with these changes, load your local build into the cluster and set `image.repository`, `image.tag` and `image.pullPolicy=Never`, or point the chart at your own registry. Prefer an immutable `image.digest` for repeatable rollouts.

## Your Helm values

Keep your own values file in your GitOps repository and select it in your Argo CD Application, or pass it to Helm with `-f`. Set `codex.cleanupTimezone` and include only the [chart defaults](../charts/agent-devstation/values.yaml) you want to override.

Quote image tags and resource names that YAML could interpret as numbers or booleans. For example, use `tag: "1.10"` and `existingClaim: "001"`. On the command line, use `--set-string image.tag=1.10`. A configured `image.digest` takes precedence over the tag.

The workstation installs Python `3.15` and Node.js `24` at startup by default. Change the quoted versions under `sdk` or use `""` to disable an SDK. Full FFmpeg is on by default. Docker and shared Chromium are optional. A saved [CLI override](cli.md#sdks-and-tools) takes precedence until you run `devstation sdk reset NAME`.

For example, the following values add .NET, enable the editor and reuse two existing claims. Python and Node.js inherit the chart defaults.

```yaml
codex:
  cleanupTimezone: America/New_York
sdk:
  dotnet: "10"
editor:
  enabled: true
  existingSecret: workstation-editor
storage:
  home:
    existingClaim: my-home
  workspaces:
    existingClaim: my-projects
```

The pod requests 2 CPUs and 4 GiB of RAM by default, with limits of 8 CPUs and 8 GiB of RAM. If no eligible node can accommodate the requests, lower `resources.requests` in your values file before installing or upgrading. Set `resources.limits` to adjust the limits.

Separate disposable volumes provide 10 GiB each for cache and temporary files and 1 GiB for shared memory. Set `storage.cacheSize`, `storage.tmpSize` and `sharedMemorySize` to adjust them. The daily cache task uses `storage.cacheDays` for old pip HTTP files and npm logs. Startup allows 30 minutes by default for SDK and editor downloads.

New claims have Helm’s keep annotation. Removing the namespace still removes namespaced claims. Back them up and manage their lifecycle deliberately, including when a GitOps controller manages the resources. To use claims created by an existing installation, set `storage.home.existingClaim` and `storage.workspaces.existingClaim` to their names. Stop the previous workload before starting this one with its claims. The chart does not create claims for which an existing claim is specified.

Use separate claims for home and workspaces. The chart rejects duplicate claim names because mounting the same volume at both paths would expose home files, including agent credentials, in the project directory.

**Upgrading a preview release with a name longer than 51 characters?** Earlier chart revisions shortened the release name when generating claim names. New claims use the full release name so two workstations can share a long prefix. Before upgrading, check the current claim names and set both `existingClaim` values to keep using your data. Otherwise the new pod may start with empty volumes.

## Browser editor

The editor is disabled by default. Set `editor.enabled` to the boolean `true` to enable code-server. Both authentication modes open the same workspace as the Unix user `dev`. Everyone admitted shares that account, its shell, files and credentials.

The chart creates a ClusterIP Service on port 8080. To meet [Kubernetes naming rules](https://kubernetes.io/docs/concepts/overview/working-with-objects/names/#rfc-1035-label-names), the chart prefixes digit-leading release names with `svc-` and replaces dots with hyphens. When either change is needed, it appends an eight-character hash so releases such as `123` and `svc-123` get distinct Services. If you previously used a digit-leading release name without dots, update any routes that referenced the old Service name.

The chart creates no public routes. Startup, readiness and liveness probes use code-server's [health endpoint](https://coder.com/docs/code-server/FAQ#what-is-the-healthz-endpoint) locally after the startup installers finish. Headless mode also has a startup check.

### Password login

`editor.authMode` defaults to `password`, including for upgrades from older values. Create a namespace-local Secret and set `editor.existingSecret` to its name as in the example above. The default key is `password`. Use `editor.passwordKey` to select another key. A missing password prevents startup.

For local access with password login, run the following command.

```sh
kubectl -n agent-devstation port-forward service/agent-devstation 8080:8080
```

### Authenticated reverse proxy

**Proxy mode grants a shell to anyone who can reach the editor.** It runs code-server with `--auth none`. Other pods can normally reach a ClusterIP. Before enabling this mode, secure both the proxy and the backend.

- Terminate HTTPS at the proxy. Authenticate and authorize every path and WebSocket upgrade. Forward the public host and scheme, preserve the browser's Origin header and keep code-server's origin checks enabled. See the [code-server proxy guide](https://coder.com/docs/code-server/guide).
- Prevent direct access to both the Service and pod IP. Use an enforced [NetworkPolicy](https://kubernetes.io/docs/concepts/services-networking/network-policies/) that allows TCP 8080 only from the trusted proxy pods. Check for other policies that allow ingress and restrict Kubernetes port-forward and exec permissions.
- Test that signed-out users must log in, unauthorized users are denied and an unrelated pod cannot reach port 8080. An authorized user should be able to open a terminal without a second password prompt.

Replace the entire `editor` section in your values and remove any saved `editor.existingSecret`, custom `editor.passwordKey` and password environment overrides. The proxy handles identity and access control. The workstation needs no OIDC client or password Secret.

```yaml
editor:
  enabled: true
  authMode: proxy
```

For GitOps, use the **Verified deployment** summary of a successful main-branch nightly build containing this change. Pin the chart's Git revision to the full `REV` and set `image.digest` to the signed multi-platform `DIGEST` from that same run. Check anonymous access to the exact image separately. [GHCR package visibility](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility#configuring-visibility-of-packages-for-an-organization) can differ from repository visibility. Configure `imagePullSecrets` if the package is private.

## Cluster access

Set `clusterAccess.enabled=true` to let tools inside the workstation use the Kubernetes API. This gives every program running as `dev`, including agents and project scripts, the same access. Use a dedicated namespace for the workstation.

By default this option creates a dedicated ServiceAccount named `<release>-reader` and binds a [namespaced Role](https://kubernetes.io/docs/reference/access-authn-authz/rbac/) permitting only `get`, `list` and `watch` on pods, services, deployments and replica sets in the release namespace. The Role grants no writes, Secret reads, logs, pod execution or cluster-wide access. Pod and deployment specifications can still reveal literal environment values.

To use an existing service account in the release namespace, supply both settings below. Helm then creates no account, Role or RoleBinding. Review the existing account’s grants before enabling access.

```yaml
clusterAccess:
  enabled: true
serviceAccountName: my-scoped-reader
```

In both modes, automatic token mounting stays disabled. A read-only [projected volume](https://kubernetes.io/docs/concepts/storage/projected-volumes/#serviceaccounttoken) requests a one-hour token that Kubernetes rotates. By default the chart generates a kubeconfig referencing the mounted CA and [tokenFile](https://kubernetes.io/docs/reference/config-api/kubeconfig.v1/). The token stays out of Helm values, ConfigMaps and the home claim. Use `kubectl -n` to select another namespace without editing the read-only context. If you supply your own kubeconfig through `extraEnv`, leave `clusterAccess.enabled` off.

Check the effective permissions from the workstation terminal. With only the chart’s Role, the first check should return `yes` and the second `no`.

```sh
kubectl auth can-i get pods
kubectl auth can-i get secrets
```

`devstation doctor` checks the cluster version endpoint when a kubeconfig is configured. For `devstation verify`, grant the chosen identity `get` on the intended `applications.argoproj.io` resource in `argocd` and deployment rollout read access in the target namespace. The chart leaves these extra permissions to your cluster administrator.

### Existing kubeconfig ConfigMap

If GitOps already manages your kubeconfig, select its ConfigMap with the following values. Either service account option works. Helm skips generating the kubeconfig and keeps the same token rotation, CA mount and RBAC settings.

```yaml
clusterAccess:
  enabled: true
  existingConfigMap: workstation-config
```

Create the ConfigMap in the release namespace with a `kubeconfig` key before starting the pod. When switching from the generated ConfigMap, use a different name because Helm removes the old one on upgrade. The chart sets `KUBECONFIG=/run/agent-devstation/agent/kubeconfig`.

Only use a trusted kubeconfig for the local API server. Set its cluster's `certificate-authority` to `/run/agent-devstation/agent/ca.crt` and its user's `tokenFile` to `/run/agent-devstation/agent/token`. Keep credentials out of the ConfigMap.

## Monitoring

Set `monitoring.enabled=true` to expose Prometheus metrics at `/metrics` on pod port `9090`. This works in headless and editor mode without operator CRDs or Kubernetes credentials. The chart sets `DEVSTATION_METRICS=true` and keeps the port off the editor Service. The endpoint is unauthenticated. Restrict pod network access to trusted scrapers with a NetworkPolicy. To inspect the endpoint locally, run this command and visit [the metrics endpoint](http://127.0.0.1:9090/metrics).

```sh
kubectl -n agent-devstation port-forward deployment/agent-devstation 9090:9090
```

Enable any combination of the following integrations. Replace the example label with the selectors for your Prometheus installation.

```yaml
monitoring:
  enabled: true
  labels:
    release: kube-prometheus-stack
  podMonitor:
    enabled: true
  prometheusRule:
    enabled: true
  grafanaDashboard:
    enabled: true
```

- `podMonitor` configures a scrape every 30 seconds. `prometheusRule` creates alerts. Each requires its corresponding [Prometheus Operator CRD](https://prometheus-operator.dev/docs/api-reference/api/) and a Prometheus instance configured to select its namespace and labels. `monitoring.labels` overrides metadata labels on both objects while preserving the pod selector. Helm reserves `app.kubernetes.io/managed-by` for ownership.
- `grafanaDashboard` creates a ConfigMap labeled `grafana_dashboard=1`. Configure your Grafana dashboard sidecar to watch this namespace and label, or import the JSON manually. Select your Prometheus data source in the dashboard.
- If you use your own scrape configuration, supply the target labels `namespace=<release namespace>` and `devstation_release=<Helm release name>`. The dashboard and alerts use both to isolate each workstation.

### Workstation dashboard

The dashboard shows Remote Control, sandbox readiness, heartbeat age, storage usage, failed checks, recovery attempts and outcomes, and [cleanup times](#cleanup-times). The resource graphs show the latest and peak values over the selected time range.

| Panel | What it shows |
|---|---|
| CPU usage | Workstation CPU use in millicores. 1,000 mCPU equals one core. |
| CPU throttling | Percentage of CPU quota periods with at least one throttle. A brief throttle counts for the whole period. |
| RAM usage | The workstation container's memory working set in MiB or GiB. |
| Container uptime | Time since the current workstation container started. |
| Container restarts | Restarts of the workstation container in the current pod. Replacing the pod resets the count. |
| OOM events | Increases observed in each container's out-of-memory counter during the selected range, including previous pods. Events between the last scrape and a container exit can be missed. |
| Network traffic | Bytes received and sent per second across the pod's non-loopback interfaces. This includes sidecars. |
| Disk I/O | Bytes read and written per second across the devices reported for the workstation container. |

The restart count comes from [kube-state-metrics](https://github.com/kubernetes/kube-state-metrics/blob/main/docs/metrics/workload/pod-metrics.md). The other panels in the table use [kubelet/cAdvisor metrics](https://github.com/google/cadvisor/blob/master/docs/storage/prometheus.md). The dashboard matches these metrics to the PodMonitor's `up` series by namespace, pod and, when present, cluster. Custom scrape targets must retain matching `pod` and `cluster` labels. No Kubernetes API access from the workstation is required.

Set the Grafana Prometheus data source's scrape interval to match the kubelet scrape interval so [Grafana can calculate rates](https://grafana.com/docs/grafana/latest/datasources/prometheus/template-variables/#use-__rate_interval). Missing metrics or mismatched labels leave the affected panel empty. The throttling panel also stays empty when no quota periods were reported.

### Cleanup times

Grafana displays the following Unix timestamps in the dashboard time zone. The `cleanup` label identifies Codex packages (`codex_packages`), Docker images (`docker_images`) or the package cache (`cache`).

- **Last cleanup start** (`devstation_cleanup_last_run_timestamp_seconds`) shows the latest attempt since container startup, including manual runs. A timestamp appears even if the attempt failed or found nothing to remove.
- **Next scheduled cleanup** (`devstation_cleanup_next_run_timestamp_seconds`) appears while a worker waits for its next automatic run. Manual runs leave that schedule unchanged. Disabled jobs have no next run.

The [Codex](#codex-package-maintenance) and [Docker](#local-docker-image-cleanup) workers use `codex.cleanupTimezone` for their daily schedules. A positive `codex.cleanupIntervalSeconds` overrides only the Codex schedule. With a dedicated cache mount, cache maintenance runs at startup and waits 24 hours after each run.

### Alert behavior

- Storage usage at or above 75% for five minutes triggers `DevStationStorageWarning`. At or above 90% for five minutes, `DevStationStorageCritical` also fires. The warning stays active above 90% so crossing that threshold never resets its timer. To avoid duplicate notifications, configure Alertmanager to inhibit the warning while the critical alert fires for the same `namespace`, `devstation_release` and `volume`. Include your cluster label if Alertmanager serves multiple clusters.
- Filesystem measurements reflect the storage visible at each mount. Temporary volumes may share a filesystem. If a check fails for five minutes, `DevStationStorageProbeFailed` identifies that volume. Other mounts continue reporting.
- When Remote Control is requested, a confirmed disconnection lasting five minutes triggers `DevStationDisconnected`. An unreadable status for five minutes triggers `DevStationRemoteProbeFailed` instead. Recovery alerts trigger after at least three consecutive attempts persist for a minute.
- Health alerts cover ten minutes of sandbox failure and five minutes of missing or stale heartbeat data. A heartbeat becomes stale after three minutes. The same five-minute timer continues if a stale heartbeat disappears during a restart.

## Local Docker image cleanup

Setting `sdk.dockerCliEnabled: true` automatically schedules [daily image cleanup](guide.md#daily-docker-image-cleanup) and requires a dedicated Docker endpoint in `extraEnv`. When upgrading a Docker-enabled workstation, remove any old `dockerImageCleanup.enabled: false` setting. Helm rejects this conflict. Workstations with the Docker client disabled need no endpoint.

The job runs at **03:00** in `codex.cleanupTimezone`, even when `codex.cleanupIntervalSeconds` is zero. It removes unused pulled and locally built images across the selected daemon, including tagged images. The default cutoff is seven days from image creation. It leaves GHCR and the Kubernetes node's image store alone.

The following example assumes a separate TLS-enabled daemon and client certificates already mounted at `/certs/client`. Adjust the endpoint and certificate path to your deployment. Do not mount the node's Docker socket.

```yaml
sdk:
  dockerCliEnabled: true
dockerImageCleanup:
  days: 7
extraEnv:
  - name: DOCKER_HOST
    value: tcp://project-docker:2376
  - name: DOCKER_TLS_VERIFY
    value: "1"
  - name: DOCKER_CERT_PATH
    value: /certs/client
```

## Codex package maintenance

Codex downloads updated app-server daemon releases into its package directory. If this directory is on the home claim, its contents survive pod recreation. Daily cleanup runs at **03:00** in the time zone you set with `codex.cleanupTimezone`. Pod startup does not trigger an extra daily run. The time zone is required even if you disable automatic cleanup or set an interval.

Cleanup runs as `dev`, coordinates with the daemon installer lock and protects the selected release, rollback history, running release executables and the two newest other releases. It ignores unrecognized or incomplete package directories and never accesses the session database or login files for cleanup. Set `codex.keepPreviousReleases` to change retention.

Leave `codex.cleanupIntervalSeconds` unset or `null` for daily scheduling. Zero disables automatic package cleanup. A positive interval overrides the daily schedule and runs cleanup at startup and then every specified number of seconds. For a manual run, use this command.

```sh
kubectl -n agent-devstation exec deployment/agent-devstation -- \
  gosu dev /usr/local/lib/agent-devstation/cleanup-codex-packages.sh --once
```

Monitor home PVC utilization with your cluster's volume monitoring. Expand the claim through its storage class when more persistent storage is needed.

## Sandbox and remote control

The pod starts as root to initialize mounted volumes and install selected tools, then runs the editor and agents as `dev`. It uses the runtime-default seccomp profile, disables privilege escalation and does not automatically mount a service-account token. The container needs `KILL` so its init process, `tini`, can forward termination signals to processes running as `dev` during shutdown. The `dev` process runs without effective capabilities. Use `extraEnv`, `extraVolumes` and `extraVolumeMounts` for scoped integrations with your cluster.

Codex's Linux sandbox also needs compatible node kernel user namespace support and runtime security profiles. Test it inside the pod before using phone Remote Control:

```sh
kubectl -n agent-devstation exec deployment/agent-devstation -- \
  gosu dev codex sandbox -c 'sandbox_mode="read-only"' /bin/sh -lc 'cd "$HOME" && pwd -P'
```

If the test fails, work with the node administrator to configure a compatible, narrowly scoped seccomp or AppArmor profile. The chart exposes `security.seccompProfile` and `security.appArmorProfile`, including Kubernetes `Localhost` profiles, for this purpose. See [Kubernetes seccomp](https://kubernetes.io/docs/reference/node/seccomp/) and [AppArmor](https://kubernetes.io/docs/tutorials/security/apparmor/) for node requirements. The chart does not automatically loosen a cluster's security policies.

After the sandbox check succeeds, pair or resume Remote Control using the same Codex CLI commands described in the [Agent Devstation guide](guide.md#official-phone-remote-control). The home claim stores the pairing intent and agent state. Remote Control outages trigger [monitor recovery](guide.md#health-and-maintenance) without restarting the pod.

To use the generated policy, run `bash scripts/seccomp.sh arm64 > devstation.json` or use `amd64` for x86 nodes. Provision that file under the kubelet seccomp directory on each compatible node and label those nodes `devstation-sandbox=ready`. Then add the following values. The default chart keeps the runtime profile until this configuration is supplied.

```yaml
security:
  seccompProfile:
    type: Localhost
    localhostProfile: devstation.json
nodeSelector:
  devstation-sandbox: ready
```
