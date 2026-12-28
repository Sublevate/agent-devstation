FROM ubuntu:26.04

LABEL org.opencontainers.image.source="https://github.com/Sublevate/agent-devstation"

ENV DEBIAN_FRONTEND=noninteractive \
    HOME=/home/dev \
    CODEX_HOME=/home/dev/.codex \
    DOTNET_ROOT=/opt/sdk/dotnet/current \
    JAVA_HOME=/opt/sdk/java/current \
    GOROOT=/opt/sdk/go/current \
    GOPATH=/home/dev/go \
    CARGO_HOME=/opt/sdk/rust/current \
    RUSTUP_HOME=/opt/sdk/rust/rustup \
    UV_PYTHON_INSTALL_DIR=/opt/sdk/python \
    PLAYWRIGHT_BROWSERS_PATH=/opt/playwright-browsers \
    PATH=/opt/sdk/python/current/bin:/opt/sdk/node/current/bin:/opt/sdk/dotnet/current:/opt/sdk/java/current/bin:/opt/sdk/go/current/bin:/home/dev/go/bin:/opt/sdk/rust/current/bin:/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin

RUN apt-get update \
    && apt-get upgrade -y --with-new-pkgs --no-install-recommends \
    && apt-get install -y --no-install-recommends \
      ffmpeg python3 dnsutils iproute2 netcat-openbsd openssl gettext-base file lsof strace imagemagick poppler-utils \
      bash bubblewrap ca-certificates curl git gnupg gosu jq openssh-client procps tzdata \
      sudo passwd tar tini unzip util-linux xz-utils zstd build-essential libicu78 libssl3t64 \
    && rm -rf /var/lib/apt/lists/* \
    && if id -u ubuntu >/dev/null 2>&1; then usermod -l dev -d /home/dev -m ubuntu && groupmod -n dev ubuntu; else useradd -m -u 1000 -s /bin/bash dev; fi \
    && mkdir -p /opt/sdk /home/dev/workspaces /home/dev/.codex /home/dev/.config /home/dev/.local \
    && chown -R dev:dev /home/dev

# GitHub's signed apt repository supplies the same gh command to all projects.
ARG GH_VERSION
RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod 0644 /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && if [ -n "$GH_VERSION" ]; then apt-get install -y --no-install-recommends "gh=$GH_VERSION"; else apt-get install -y --no-install-recommends gh; fi \
    && rm -rf /var/lib/apt/lists/* \
    && { [ -z "$GH_VERSION" ] || [ "$(dpkg-query -W -f='${Version}' gh)" = "$GH_VERSION" ]; } \
    && gh --version

ARG UV_VERSION
RUN if [ -n "$UV_VERSION" ]; then url="https://astral.sh/uv/$UV_VERSION/install.sh"; else url=https://astral.sh/uv/install.sh; fi \
    && curl -fsSL "$url" -o /tmp/install-uv.sh \
    && UV_INSTALL_DIR=/usr/local/bin UV_NO_MODIFY_PATH=1 sh /tmp/install-uv.sh \
    && rm /tmp/install-uv.sh \
    && { [ -z "$UV_VERSION" ] || [ "$(uv --version | awk '{print $2}')" = "$UV_VERSION" ]; } \
    && uv --version

# Anthropic's signed stable apt repository keeps the CLI outside user SDK paths.
ARG CLAUDE_VERSION
RUN install -d -m 0755 /etc/apt/keyrings \
    && curl -fsSL https://downloads.claude.ai/keys/claude-code.asc -o /etc/apt/keyrings/claude-code.asc \
    && echo 'deb [signed-by=/etc/apt/keyrings/claude-code.asc] https://downloads.claude.ai/claude-code/apt/stable stable main' > /etc/apt/sources.list.d/claude-code.list \
    && apt-get update \
    && if [ -n "$CLAUDE_VERSION" ]; then apt-get install -y --no-install-recommends "claude-code=$CLAUDE_VERSION"; else apt-get install -y --no-install-recommends claude-code; fi \
    && rm -rf /var/lib/apt/lists/* \
    && { [ -z "$CLAUDE_VERSION" ] || [ "$(dpkg-query -W -f='${Version}' claude-code)" = "$CLAUDE_VERSION" ]; } \
    && claude --version

# Official standalone Codex release. The installer is executed only at image build time.
ARG CODEX_VERSION=latest
RUN curl -fsSL https://chatgpt.com/codex/install.sh -o /tmp/install-codex.sh \
    && HOME=/root CODEX_HOME=/opt/codex sh /tmp/install-codex.sh --release "$CODEX_VERSION" \
    && ln -s /opt/codex/packages /home/dev/.codex/packages \
    && chown -R dev:dev /opt/codex /home/dev/.codex \
    && rm /tmp/install-codex.sh \
    && installed=$(/opt/codex/packages/standalone/current/bin/codex --version) \
    && echo "$installed" \
    && { [ "$CODEX_VERSION" = latest ] || [ "$installed" = "codex-cli $CODEX_VERSION" ]; }

RUN uv venv --python /usr/bin/python3 /opt/devstation \
    && uv pip install --no-cache --python /opt/devstation/bin/python websockets==15.0.1

COPY scripts/install-tools.sh scripts/resolve-tools.sh /usr/local/lib/agent-devstation/
ARG KUBE_TOOLS_B64=auto
RUN bash /usr/local/lib/agent-devstation/install-tools.sh

RUN mkdir -p /usr/local/libexec/docker/cli-plugins \
    && ln -s /opt/sdk/docker/docker-compose /usr/local/libexec/docker/cli-plugins/docker-compose \
    && ln -s /opt/sdk/docker/docker-buildx /usr/local/libexec/docker/cli-plugins/docker-buildx
ENV PATH="${PATH}:/opt/sdk/docker:/opt/sdk/bin"
COPY scripts/entrypoint.sh scripts/install-sdks.sh scripts/resolve-node-tools.cjs \
     scripts/install-editor.sh scripts/resolve-editor.sh \
     scripts/install-docker-cli.sh scripts/install-ffmpeg.sh scripts/install-playwright-browser.sh \
     scripts/cleanup-codex-packages.sh scripts/cleanup-docker-images.sh scripts/cleanup-schedule.sh \
     scripts/healthcheck.sh scripts/gitops.sh scripts/maintenance.sh \
     /usr/local/lib/agent-devstation/
COPY scripts/codex.sh /usr/local/bin/codex
COPY scripts/devstation.py /usr/local/bin/devstation
# Do not leave build-time Codex temporary links in the read-only image layer.
RUN rm -rf /home/dev/.codex/tmp/arg0-linux /opt/codex/tmp/arg0-linux \
    && chown -R dev:dev /home/dev \
    && chmod 0755 /usr/local/bin/devstation /usr/local/bin/codex /usr/local/lib/agent-devstation/*.sh

ARG SOURCE_SHA=local
ARG EDITOR_B64=auto
ENV DEVSTATION_REVISION=$SOURCE_SHA
RUN cd /usr/local/share/devstation \
    && bash /usr/local/lib/agent-devstation/resolve-editor.sh > editor.json \
    && jq -e --arg revision "$SOURCE_SHA" --arg arch "$(dpkg --print-architecture)" --slurpfile selection editor.json ' \
      select(($selection | length) == 1) | $selection[0] as $editor | \
      select(($editor.version | test("^[0-9]+[.][0-9]+[.][0-9]+$")) and \
             ($editor.sha256[$arch] | test("^[0-9a-f]{64}$"))) | \
      {revision: $revision} + . + {optional: {"code-server": {version:$editor.version, sha256:$editor.sha256[$arch]}}} \
    ' build-versions.json > report.json \
    && rm editor.json \
    && mv report.json build-versions.json
WORKDIR /home/dev/workspaces
EXPOSE 8080
HEALTHCHECK --start-period=30m --interval=30s --timeout=5s --retries=3 CMD ["/usr/local/lib/agent-devstation/healthcheck.sh", "--live"]
ENTRYPOINT ["/usr/bin/tini", "-g", "--", "/usr/local/lib/agent-devstation/entrypoint.sh"]
