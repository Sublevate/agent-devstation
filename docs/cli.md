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
| `devstation doctor` | Checks disk usage, the Codex sandbox, GitHub sign-in, cluster tools and Kubernetes connectivity when a kubeconfig exists. |
| `devstation codex status` | Reads Remote Control state over the local Codex socket. |
| `devstation codex start` | Starts Remote Control and remembers the choice on success. |
| `devstation codex stop` | Clears automatic recovery and stops Remote Control. |
| `devstation codex restart` | Restarts Remote Control. The command leaves the editor and container running. |
| `devstation claude status` | Prints the Claude Code version and runs its native authentication check. |
| `devstation cleanup` | Runs the same Codex package retention and dedicated cache maintenance used by the background tasks. |

A failed diagnostic returns nonzero. A headless workstation can still be healthy when GitHub is signed out or the host lacks sandbox support. See [agent authentication and phone pairing](guide.md#authentication).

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

The image includes full FFmpeg and the [Kubernetes tools](kubernetes.md). The two `tools install` commands enable the Docker clients or restore the bundled FFmpeg binaries for the running container. Startup reapplies the deployment's tool settings. Configure the editor and shared Chromium at deployment time. No command starts a Docker daemon.

## Updates

- `devstation update --check` shows the image revision and the current upstream main commit without changing installed software. Local builds report `local` unless built with `--build-arg SOURCE_SHA=...`.
- `devstation update` refreshes selected SDKs within their configured version ranges, then checks the upstream revision. An exact version stays pinned. Keep project dependencies in the workspace because replacing an SDK replaces its global packages.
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

```sh
devstation worktree ~/workspaces/my-project fix/rollout
devstation checkpoint my-project "CI passed, waiting for merge"
devstation resume
devstation resume my-project
devstation validate ./chart -f values.yaml
devstation verify my-project owner/repo 42 app-name namespace deployment https://example.org/health
devstation retry my-project
```

`worktree` fetches the default branch from origin and creates a new branch under `~/workspaces/.worktrees/`. Checkpoints store a short summary and any verification parameters in `~/.local/state/devstation`. Leave secrets out of summaries and URLs. `resume` reads these records across sessions. Agent conversations remain with their respective agents.

`validate` runs Helm lint, template rendering and a strict kubectl client dry run. Kubernetes discovery may require a working kubeconfig. `verify` requires GitHub CLI access and a configured Kubernetes identity. It checks PR checks and the merge commit, waits for a single-source Argo CD application in namespace `argocd` to sync that commit or a descendant, checks rollout, then requires an HTTPS 2xx response. If the PR is awaiting merge, merge it separately and run `retry` to repeat the checks. Neither command merges or applies manifests.
