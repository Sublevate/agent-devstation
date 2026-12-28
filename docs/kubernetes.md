# Agent Devstation on Kubernetes

Agent Devstation can run as a single-user workspace directly on Kubernetes. The chart uses a single replica with a `Recreate` deployment strategy to avoid two pods sharing the same agent state. The home and workspace mount paths match Compose, so the same product can recover SDK configuration and agent sign-ins after the pod is replaced.

The image includes kubectl, Helm, Argo CD CLI, talosctl, kustomize, yq, kubectx, kubens, full FFmpeg and [devstation](cli.md). Use `devstation status` in the terminal to check the running workstation. Kubernetes credentials are optional and must be provided separately.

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

The chart does not create cluster roles or grant API access. To run `devstation validate` or `devstation verify`, supply a scoped kubeconfig using your organization’s existing credential management. `devstation doctor` checks the cluster version endpoint only when a kubeconfig is configured.
