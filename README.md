![Two luminous agents sharing a development workspace](assets/readme-banner.png)

# Agent Devstation

A prebuilt workspace for **Codex**, **Claude Code** and GitHub CLI on Linux AMD64 and ARM64. Run it with Docker Compose or the [Kubernetes Helm chart](docs/kubernetes.md). Agents and the optional browser editor share projects under `/home/dev/workspaces`.

The image includes [full FFmpeg](docs/guide.md#ffmpeg), Kubernetes tools, ImageMagick, PDF utilities and the [devstation CLI](docs/cli.md). Select SDKs at startup or from the container terminal. [Docker client tools](docs/guide.md#docker-client-tools) and [Playwright Chromium](docs/guide.md#playwright-chromium) remain optional.

On Kubernetes, use [your own Helm values](docs/kubernetes.md#your-helm-values) to select SDKs, tools, [cluster access](docs/kubernetes.md#cluster-access) and [Prometheus metrics, alerts and a Grafana dashboard](docs/kubernetes.md#monitoring). Run `devstation doctor` to check Argo CD and Longhorn API availability and permissions.

Enabling the Docker client requires a dedicated project daemon and automatically schedules [daily image cleanup](docs/guide.md#daily-docker-image-cleanup) at 03:00. By default, cleanup removes unused pulled and locally built images created more than seven days ago.

```sh
devstation status
devstation sdk install dotnet 10
devstation tools list
devstation doctor
```

## Simple setup: terminal agents

Use this for terminal work without changing host sandbox settings. Codex runs with full access **inside the container**; its phone Remote Control is unavailable in this setup.

1. Install Docker Engine with Compose. Copy [compose.yaml](compose.yaml) into a folder on your server. In that folder, create a `.env` file and set `AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE` to your IANA time zone, for example `AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE=America/New_York`. This setting is required and has no default. Run `docker compose up -d` to pull the image and create `workspaces/`.
2. Sign in to the agent you want to use:

   ```sh
   docker compose exec -u dev agent-devstation codex login --device-auth
   docker compose exec -u dev agent-devstation claude auth login
   ```

3. Clone a project, then run either agent from it:

   ```sh
   docker compose exec -u dev agent-devstation devstation repos clone you/project
   docker compose exec -u dev -w /home/dev/workspaces/project agent-devstation codex --no-daemon --sandbox danger-full-access
   docker compose exec -u dev -w /home/dev/workspaces/project agent-devstation claude
   ```

Run `docker compose exec -u dev agent-devstation bash` for a shell. Compose and Helm select Python `3.15` and Node.js `24` by default. You can [change SDKs or enable the editor](#customize-either-setup). For Claude Code phone Remote Control with an eligible subscription, see the [full setup](#full-setup-editor-and-phone-remote-control).

### Working with multiple repositories

Each checkout gets its own folder under `/home/dev/workspaces`. From the container shell or editor terminal, clone another repository, list all checkouts with their full paths, and open a shell in the new one.

```sh
devstation repos clone you/second-project
devstation repos
devstation repos open second-project
```

Use `exit` to return to the previous shell. You can also [start an agent directly in a repository](docs/cli.md#repositories).

## Full setup: editor and phone Remote Control

This enables the browser editor and Codex's Linux sandbox so you can use **either or both agents' official phone workflows**. Codex phone pairing in a headless container is experimental and depends on your ChatGPT account and phone UI. Claude Code requires an eligible subscription account; an API key alone cannot enable its Remote Control.

1. Install Docker Engine with Compose. Save [scripts/seccomp.sh](scripts/seccomp.sh) beside your Compose file and run `bash seccomp.sh > devstation.json` on the Docker host with Bash, curl, jq and shasum installed. Save the example below as `compose.yaml` in the same folder. Choose SDK versions you need; empty values leave those SDKs off.

   ```yaml
   services:
     agent-devstation:
       image: ghcr.io/sublevate/agent-devstation:latest
       hostname: agent-devspace
       container_name: agent-devspace
       pull_policy: always
       restart: unless-stopped
       security_opt:
         - seccomp=./devstation.json
         - apparmor=unconfined
       environment:
         AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE: ${AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE:?Set an IANA time zone in .env}
         UV_CACHE_DIR: /var/cache/devstation/uv
         PIP_CACHE_DIR: /var/cache/devstation/pip
         npm_config_cache: /var/cache/devstation/npm
         pnpm_config_store_dir: /var/cache/devstation/pnpm-store
         AGENT_DEVSTATION_SDK_PYTHON: "3.15"
         AGENT_DEVSTATION_SDK_NODE: "24"
         AGENT_DEVSTATION_SDK_DOTNET: ""
         AGENT_DEVSTATION_SDK_JAVA: ""
         AGENT_DEVSTATION_SDK_GO: ""
         AGENT_DEVSTATION_SDK_RUST: ""
         AGENT_DEVSTATION_VSCODE_EDITOR_ENABLED: "true"
         AGENT_DEVSTATION_VSCODE_PASSWORD: ${AGENT_DEVSTATION_VSCODE_PASSWORD:?Set it in .env}
         AGENT_DEVSTATION_UID: "1000"
         AGENT_DEVSTATION_GID: "1000"
       volumes:
         - ./workspaces:/home/dev/workspaces
         - devstation-home:/home/dev
         - devstation-cache:/var/cache/devstation
       ports:
         - "127.0.0.1:8080:8080"

   volumes:
     devstation-home:
     devstation-cache:
   ```

2. In the same folder, set `AGENT_DEVSTATION_CODEX_CLEANUP_TIMEZONE` to your IANA time zone and `AGENT_DEVSTATION_VSCODE_PASSWORD` to a unique password on separate lines in `.env`. Keep this file private and out of Git. Run `docker compose up -d` to start the workstation and download the selected SDKs and editor. The password opens the editor's own login page; it is separate from agent accounts.
3. Sign in to **one or both** agents, then add a project. Codex phone control needs ChatGPT sign-in; Claude phone control needs an eligible subscription sign-in.

   ```sh
   docker compose exec -u dev agent-devstation codex login --device-auth
   docker compose exec -u dev agent-devstation claude auth login
   docker compose exec -u dev agent-devstation devstation repos clone you/project
   ```

   Run only the login commands you need. If you use GitHub CLI, also run `docker compose exec -u dev agent-devstation gh auth login`.

4. If you want Codex phone control, check its sandbox:

   ```sh
   docker compose exec -u dev agent-devstation codex sandbox -c 'sandbox_mode="read-only"' /bin/sh -lc 'cd "$HOME" && pwd -P'
   ```

   It should print `/home/dev`. For `bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted`, follow the [Ubuntu 24.04 or 26.04 host instructions](docs/guide.md#bwrap-loopback-error). The generated seccomp profile allows the namespace and mount operations used by bubblewrap. This example disables the container AppArmor filter for this service.

5. Run the phone commands for whichever agent you use. Codex starts its background server and pairs while signed in to the same ChatGPT account. Claude Code shows a URL or QR code; keep its command running while using it.

   ```sh
   docker compose exec -u dev agent-devstation codex remote-control start
   docker compose exec -u dev agent-devstation codex remote-control pair
   docker compose exec -u dev -w /home/dev/workspaces/project agent-devstation claude remote-control
   ```

   Codex remembers a successful start and retries disconnections until stopped or logged out. Restart Claude’s command manually after container recreation. Neither agent needs a public inbound port. [Phone details and limitations](docs/guide.md#official-phone-remote-control).

6. Open the editor at `http://localhost:8080` **on the Docker host** and enter the `.env` password. From another machine, run `ssh -L 8080:127.0.0.1:8080 user@your-server` and open `http://localhost:8080` locally. Alternatively, use your own reverse proxy with TLS, authentication, and WebSocket support. A containerized proxy must share a Docker network with Agent Devstation and target **port 8080**. Only the editor uses that port; do not publish an agent protocol port. [Editor details](docs/guide.md#browser-editor).

   You can also run Remote Control from the browser VS Code terminal. Open **Terminal → New Terminal**; it already runs inside Agent Devstation as `dev` and shares the saved agent logins. Change to your project directory, then run the commands directly for whichever agent you use:

   ```sh
   cd /home/dev/workspaces/project

   # Codex
   codex remote-control start
   codex remote-control pair

   # Claude Code
   claude remote-control
   ```

   Replace `project` with your project folder. Keep the Claude Code Remote Control terminal running while using it.

Use `docker compose exec -u dev -w /home/dev/workspaces/project agent-devstation codex` or the equivalent `claude` command for normal terminal sessions. You can move from the simple setup to this one without losing projects or logins if you keep the same mounts and volume name.

## Customize either setup

| Compose variable | Example |
| --- | --- |
| `AGENT_DEVSTATION_SDK_PYTHON` | `3.15` |
| `AGENT_DEVSTATION_SDK_NODE` | `24` |
| `AGENT_DEVSTATION_SDK_DOTNET` | `10` |
| `AGENT_DEVSTATION_SDK_JAVA` | `21` |
| `AGENT_DEVSTATION_SDK_GO` | `1.26` |
| `AGENT_DEVSTATION_SDK_RUST` | `1.85` |

Set versions in Compose (or use an ignored `.env` with the linked default Compose file). An empty value disables an SDK. A partial number selects the latest matching release at install time; an exact number such as `24.0.1` pins it. `.x` is not accepted. After editing Compose, run `docker compose up -d`: Compose recreates the container and startup installs selected SDKs and removes unselected ones. A normal restart reuses installed versions. [CLI overrides](docs/cli.md#sdks-and-tools) take precedence until you run `devstation sdk reset NAME`. [SDK details](docs/guide.md#sdk-selection).

For Docker CLI, Compose and Buildx, set `AGENT_DEVSTATION_DOCKER_CLI_ENABLED=true` and configure the [dedicated Docker endpoint](docs/guide.md#docker-client-tools). The workstation refuses to start with Docker enabled and no endpoint.

FFmpeg and FFprobe with verified H.264/AAC MP4 support are enabled by default. Set `AGENT_DEVSTATION_FFMPEG_ENABLED=false` to disable them. Set `AGENT_DEVSTATION_PLAYWRIGHT_CHROMIUM_ENABLED=true` for shared Chromium. Playwright continues to manage its own limited FFmpeg helper for browser recording when shared Chromium is enabled, regardless of the full FFmpeg setting. Set `AGENT_DEVSTATION_PLAYWRIGHT_VERSION` to the exact Playwright version used by your project. Its default is `1.63.0`.

The linked Compose file leaves the editor off. To enable it there, set `AGENT_DEVSTATION_VSCODE_EDITOR_ENABLED=true`, set `AGENT_DEVSTATION_VSCODE_PASSWORD` in `.env`, and uncomment its loopback port mapping. Disabling it removes its installation. On Linux, set `AGENT_DEVSTATION_UID` and `AGENT_DEVSTATION_GID` to match your project files if they are not owned by `1000:1000`.

[Codex and Claude API-key login](docs/guide.md#authentication) is available for terminal use. Codex phone pairing requires ChatGPT sign-in; Claude phone control requires subscription sign-in. Credentials live in the home volume, never in the image.

## Updates and security

`latest` follows full releases; `nightly` follows successful merges to `main`. Run `docker compose up -d` to pull updates, and replace your copied Compose file when its settings change. Back up both `workspaces/` and the named home volume; `docker compose down -v` deletes the home volume. Do not mount the Docker socket or expose the editor without authentication. [Troubleshooting](docs/guide.md#updates-troubleshooting-and-security).

Original project code is [Apache 2.0 licensed](LICENSE). See [Contributing](CONTRIBUTING.md), [Security](SECURITY.md), the [Code of Conduct](CODE_OF_CONDUCT.md), and [repository settings](docs/repository-settings.md).

<a href="https://www.star-history.com/?repos=Sublevate%2Fagent-devstation&type=date"><img alt="Agent Devstation star history" src="https://api.star-history.com/chart?repos=Sublevate/agent-devstation&type=date" /></a>
