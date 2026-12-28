# The devstation CLI

Run `devstation` or `devstation --help` in the browser editor terminal to list the commands. For one command, use `devstation sdk --help`, `devstation help repos` or `devstation repos clone --help`.

You can also open a shell as `dev` from the host.

```sh
docker compose exec -u dev agent-devstation bash
kubectl -n agent-devstation exec -it deployment/agent-devstation -- gosu dev bash
```

To run one command directly, use `docker exec -u dev agent-devspace devstation status`.

## Workstation and agents

| Command | What it does |
| --- | --- |
| `devstation status` | Shows local readiness, editor state, agent versions, Remote Control and installed SDKs. |
| `devstation doctor` | Checks disk usage, the Codex sandbox, GitHub sign-in and installed tools. With a kubeconfig, it also checks cluster connectivity and detects the Argo CD and Longhorn APIs. |
| `devstation codex status` | Reads Remote Control state over the local Codex socket. |
| `devstation codex start` | Starts Remote Control and remembers the choice on success. |
| `devstation codex stop` | Clears automatic recovery and stops Remote Control. |
| `devstation codex restart` | Restarts Remote Control. The command leaves the editor and container running. |
| `devstation claude status` | Prints the Claude Code version and runs its native authentication check. |
| `devstation cleanup` | Runs Codex package retention and dedicated cache maintenance. [Docker image cleanup](guide.md#daily-docker-image-cleanup) runs separately on its own schedule. |

A failed required diagnostic returns nonzero. A headless workstation can still be healthy when GitHub is signed out or the host lacks sandbox support. See [agent authentication and phone pairing](guide.md#authentication).

When Kubernetes is reachable, `doctor` uses API discovery to look for Argo CD applications and Longhorn volumes. For each detected API it runs `kubectl auth can-i list` in the relevant namespace. This checks permissions without reading application or volume records. It cannot confirm that a controller is healthy. The defaults are `argocd` and `longhorn-system`. Override the diagnostic namespaces with `DEVSTATION_ARGOCD_NAMESPACE` and `DEVSTATION_LONGHORN_NAMESPACE`. Missing APIs, restricted permissions and unavailable discovery are informational and do not affect the exit code.

## Optional metrics

The background monitor tracks Codex Remote Control and recovery even when metrics are disabled. Set `DEVSTATION_METRICS=true` in the container environment to enable the unauthenticated Prometheus endpoint on port 9090. Restrict access to trusted scrapers. Check it from the container with `curl -fsS http://127.0.0.1:9090/metrics`.

For local host access with the supplied Compose file, uncomment `ports:` and the `127.0.0.1:9090:9090` mapping and run `docker compose up -d`. For Kubernetes see [monitoring with Helm](kubernetes.md#monitoring).

The endpoint reports the monitor timestamp, requested and connected states, retry counts, recovery outcomes, filesystem usage by volume and a sandbox check every ten minutes. It uses fixed labels and numeric values. Scraping the endpoint does not run commands or expose session details, project names or credentials.

If the monitor cannot determine Remote Control status, it sets `devstation_remote_probe_error` to `1` and omits `devstation_remote_connected` until the next successful check. If a filesystem check fails, `devstation_storage_probe_error` becomes `1` for that volume and its usage sample is omitted. Other volumes still report usage. See [alert behavior](kubernetes.md#alert-behavior) for the corresponding Prometheus alerts.

## SDKs and tools

```sh
devstation sdk list
devstation sdk install dotnet 10
devstation sdk install node 24
devstation sdk remove java
devstation sdk reset node
devstation tools list
devstation tools install docker
devstation tools install ffmpeg
```

Choose `python`, `node`, `dotnet`, `java`, `go` or `rust`. Select a numeric release or prefix as in [SDK selection](guide.md#sdk-selection). Node includes npm, npx and pnpm. The CLI changes one SDK at a time. Stop builds using that SDK first. A failed replacement restores the previous working installation.

An install or removal saves a per-SDK override under `~/.local/state/devstation/sdk/`. It takes precedence over Compose or Helm and survives replacement with the same home volume. Use `sdk reset NAME` to return to the deployment setting. Installed files live under `/opt/sdk` and are downloaded again on recreation. The system Python used by the CLI remains available when the Python SDK is off.

Shared Chromium requires Node.js. If you previously removed Node with the CLI, enabling shared Chromium temporarily uses the Node version configured in Compose or Helm. Disabling Chromium restores your saved removal. Run `devstation sdk reset node` to clear it permanently.

`devstation tools install docker` repairs the client tools on a Docker-enabled workstation. If Docker is disabled, first configure a dedicated Docker endpoint and enable the client in [Compose](guide.md#docker-client-tools) or [Helm](kubernetes.md#local-docker-image-cleanup). Redeploy to start the required daily image cleanup. No command starts a Docker daemon.

The image includes full FFmpeg and the [Kubernetes tools](kubernetes.md). Run `devstation tools install ffmpeg` to restore the bundled FFmpeg binaries for the running container. Startup reapplies the deployment's tool settings. Configure the editor and shared Chromium at deployment time.

## Updates

- `devstation update --check` shows the image revision and the current upstream main commit without changing installed software. Local builds report `local` unless built with `--build-arg SOURCE_SHA=...`.
- `devstation update` refreshes selected SDKs within their configured version ranges, then checks the upstream revision. An exact SDK version stays pinned. The command also refreshes npm and pnpm to compatible stable releases, preserving other global packages when Node stays at the same version. Keep project dependencies in the workspace because changing an SDK version replaces its global packages.
- To update the base image, agents, system tools or the CLI itself, run `docker compose up -d` on the host or upgrade the Helm release to a new tag or digest. The CLI has no control over the host Docker daemon or the Kubernetes deployment.

## Repositories

Each Git checkout is a project. `devstation projects` is an alias for `devstation repos`. Both discover existing checkouts under `~/workspaces` automatically, including linked worktrees. Plain folders are skipped.

```sh
devstation repos clone you/web
devstation repos clone git@github.com:you/backend.git api
devstation repos
```

```text
REPO  PATH
api   /home/dev/workspaces/api
web   /home/dev/workspaces/web
```

GitHub shorthand uses HTTPS. You can also pass a Git URL and an optional folder name. Cloning into an existing folder is refused, even if it is empty. For a private repository, configure Git authentication first, for example with `gh auth login` and `gh auth setup-git`.

Use the name from the first column, including any parent folders. `open` starts a new shell in the checkout. Type `exit` to return. Supply a command to run it there instead.

```sh
devstation repos open web
devstation repos open api codex
devstation repos open web claude
```

To switch your current shell, use `cd "$(devstation repos path api)"`. For scripts, `devstation repos --paths` prints one absolute path per line.

## Worktrees, checkpoints and delivery

Use the project name shown by `devstation projects` for `checkpoint`, `resume`, `verify` and `retry`. Include parent folders for nested checkouts and quote names with spaces, for example `devstation resume "Second project"`.

```sh
devstation worktree ~/workspaces/my-project fix/rollout
devstation checkpoint my-project "CI passed, waiting for merge"
devstation resume
devstation resume my-project
devstation validate ./chart -f values.yaml
devstation verify my-project owner/repo 42 app-name namespace deployment https://example.org/health
devstation retry my-project
```

`worktree` fetches the default branch from origin and creates a new branch. The checkout mirrors the project's path under `~/workspaces/.worktrees/`. For example, the branch `fix/rollout` for `team/my-project` goes in `~/workspaces/.worktrees/team/my-project/fix/rollout`.

Checkpoints store a short summary and any verification parameters in `~/.local/state/devstation`. Leave secrets out of summaries and URLs. `resume` reads these records across sessions. Agent conversations remain with their respective agents.

`validate` runs Helm lint, template rendering and a strict kubectl client dry run. Kubernetes discovery may require a working kubeconfig. `verify` requires GitHub CLI access and a configured Kubernetes identity. It checks PR checks and the merge commit, waits for a single-source Argo CD application in namespace `argocd` to sync that commit or a descendant, checks rollout, then requires an HTTPS 2xx response. If the PR is awaiting merge, merge it separately and run `retry` to repeat the checks. Neither command merges or applies manifests.
