# Agent Devstation on Kubernetes

Agent Devstation can run as a single-user workspace directly on Kubernetes. The chart uses a single replica with a `Recreate` deployment strategy to avoid two pods sharing the same agent state. The home and workspace mount paths match Compose, so the same product can recover SDK configuration and agent sign-ins after the pod is replaced.

The image includes kubectl, Helm, Argo CD CLI, talosctl, kustomize, yq, kubectx, kubens, full FFmpeg and [devstation](cli.md). Use `devstation status` in the terminal to check the running workstation. [Cluster access](#cluster-access) and [monitoring](#monitoring) are disabled by default.

## Install

Use the chart in this repository. By default it creates a 20 GiB home claim and a 30 GiB project claim using the cluster's default storage class. Set `storage.className` to select another class. A release can be pinned with `image.digest` and a private registry can be configured through `image.repository` and `imagePullSecrets`.

```sh
helm upgrade --install agent-devstation ./charts/agent-devstation \
  --namespace agent-devstation --create-namespace
kubectl -n agent-devstation rollout status deployment/agent-devstation
kubectl -n agent-devstation exec -it deployment/agent-devstation -- gosu dev bash
```

The default image is `ghcr.io/sublevate/agent-devstation:latest`. Use a build that contains the CLI and health scripts. Before the first release with these changes, load your local build into the cluster and set `image.repository`, `image.tag` and `image.pullPolicy=Never`, or point the chart at your own registry. Prefer an immutable `image.digest` for repeatable rollouts.

Customize the [default values](../charts/agent-devstation/values.yaml) in a separate file and pass it to Helm with `-f`. The pod requests half a CPU and 1 GiB RAM and defaults to limits of 4 CPUs and 8 GiB. Separate disposable volumes provide 10 GiB each for cache and temporary files and 1 GiB for shared memory. Set `resources`, `storage.cacheSize`, `storage.tmpSize` and `sharedMemorySize` to adjust them. The daily cache task uses `storage.cacheDays` for old pip HTTP files and npm logs. Startup allows 30 minutes by default for SDK and editor downloads.

```yaml
sdk:
  node: "24"
  python: "3.14"
  dotnet: "10"
  ffmpegEnabled: true
editor:
  enabled: true
  existingSecret: workstation-editor
storage:
  home:
    existingClaim: my-home
  workspaces:
    existingClaim: my-projects
```

New claims have Helm’s keep annotation. Removing the namespace still removes namespaced claims. Back them up and manage their lifecycle deliberately, including when a GitOps controller manages the resources. To use claims created by an existing installation, set `storage.home.existingClaim` and `storage.workspaces.existingClaim` to their names. Stop the previous workload before starting this one with its claims. The chart does not create claims for which an existing claim is specified.

## Browser editor

The editor is disabled by default. Create a namespace-local Secret with a `password` key (use your existing secrets manager where available), then set `editor.enabled=true` and `editor.existingSecret` to the Secret name. The chart creates a ClusterIP service on 8080. For local access, run:

```sh
kubectl -n agent-devstation port-forward service/agent-devstation 8080:8080
```

For external access, configure your cluster's authenticated ingress or Gateway API route and TLS. The chart does not create public routes. Startup, readiness and liveness probes wait for the startup installers and use code-server's unauthenticated [health endpoint](https://coder.com/docs/code-server/FAQ#what-is-the-healthz-endpoint) when the editor is enabled. Headless mode also has a startup check.

## Cluster access

Set `clusterAccess.enabled=true` to let tools inside the workstation use the Kubernetes API. This gives every program running as `dev`, including agents and project scripts, the same access. Use a dedicated namespace for the workstation.

By default this option creates a dedicated ServiceAccount named `<release>-reader` and binds a [namespaced Role](https://kubernetes.io/docs/reference/access-authn-authz/rbac/) permitting only `get`, `list` and `watch` on pods, services, deployments and replica sets in the release namespace. The Role grants no writes, Secret reads, logs, pod execution or cluster-wide access. Pod and deployment specifications can still reveal literal environment values.

To use an existing service account in the release namespace, supply both settings below. Helm then creates no account, Role or RoleBinding. Review the existing account’s grants before enabling access.

```yaml
clusterAccess:
  enabled: true
serviceAccountName: my-scoped-reader
```

In both modes, automatic token mounting stays disabled. A read-only [projected volume](https://kubernetes.io/docs/concepts/storage/projected-volumes/#serviceaccounttoken) requests a one-hour token that Kubernetes rotates. The chart sets `KUBECONFIG` to a file referencing the mounted CA and [tokenFile](https://kubernetes.io/docs/reference/config-api/kubeconfig.v1/). The token stays out of Helm values, ConfigMaps and the home claim. Use `kubectl -n` to select another namespace without editing the read-only context. If you supply your own kubeconfig through `extraEnv`, leave `clusterAccess.enabled` off.

Check the effective permissions from the workstation terminal. With only the chart’s Role, the first check should return `yes` and the second `no`.

```sh
kubectl auth can-i get pods
kubectl auth can-i get secrets
```

`devstation doctor` checks the cluster version endpoint when a kubeconfig is configured. For `devstation verify`, grant the chosen identity `get` on the intended `applications.argoproj.io` resource in `argocd` and deployment rollout read access in the target namespace. The chart leaves these extra permissions to your cluster administrator.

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

- `podMonitor` configures a scrape every 30 seconds. `prometheusRule` creates alerts. Each requires its corresponding [Prometheus Operator CRD](https://prometheus-operator.dev/docs/api-reference/api/) and a Prometheus instance configured to select its namespace and labels. `monitoring.labels` applies to both objects.
- `grafanaDashboard` creates a ConfigMap labeled `grafana_dashboard=1`. Configure your Grafana dashboard sidecar to watch this namespace and label, or import the JSON manually. Select your Prometheus data source in the dashboard. Panels show Remote Control, sandbox readiness, heartbeat age, storage usage, retries and recovery events.
- If you use your own scrape configuration, supply the target labels `namespace=<release namespace>` and `devstation_release=<Helm release name>`. The dashboard and alerts use both to isolate each workstation.

Storage alerts fire after five minutes at 75% usage (warning) or 90% (critical). The measurements reflect the filesystem visible at each mount, which may be shared for temporary volumes. The connectivity alert requires five minutes of disconnection while Remote Control is requested. Recovery alerts trigger after at least three consecutive attempts persist for a minute. Health alerts cover ten minutes of sandbox failure and five minutes of missing or stale heartbeat data (older than three minutes).

## Codex package maintenance

Codex downloads updated app-server daemon releases into its package directory. If this directory is on the home claim, its contents survive pod recreation. Agent Devstation runs its own retention policy as the `dev` user at startup and once per hour. It coordinates with the daemon installer lock and protects the selected release, rollback history, running release executables and the two newest other releases. It ignores unrecognized or incomplete package directories and never accesses the session database or login files for cleanup.

Set `codex.keepPreviousReleases` and `codex.cleanupIntervalSeconds` to customize this policy. An interval of zero disables automatic cleanup. To run it manually:

```sh
kubectl -n agent-devstation exec deployment/agent-devstation -- \
  gosu dev /usr/local/lib/agent-devstation/cleanup-codex-packages.sh --once
```

Monitor home PVC utilization with your cluster's volume monitoring. Expand the claim through its storage class when more persistent storage is needed.

## Sandbox and remote control

The pod starts as root to initialize mounted volumes and install selected tools, then runs the editor and agents as `dev`. It uses the runtime-default seccomp profile, disables privilege escalation, grants only the capabilities needed for bootstrap, and does not automatically mount a service-account token. Use `extraEnv`, `extraVolumes` and `extraVolumeMounts` for scoped integrations with your cluster.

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
