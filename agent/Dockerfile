# syntax=docker/dockerfile:1
#
# Build with the version manifest in docker-bake.hcl:
#   make build-coding-agent
# or:
#   docker buildx bake -f docker-bake.hcl coding-agent
#
# The version ARGs deliberately have no defaults. A plain `docker build`
# without the bake file fails fast instead of silently using stale versions.

ARG NODE_BASE
ARG RUST_HERDR_BASE
ARG GIT_VERSION
ARG HERDR_CORE_VERSION
ARG HERDR_CORE_SHA256_LINUX_X86_64
ARG HERDR_CORE_SHA256_LINUX_AARCH64
ARG HERDR_OPENSPEC_REF
ARG HERDR_FILE_VIEWER_REF
ARG GO_VERSION
ARG LAZYGIT_VERSION
ARG GLOW_VERSION
ARG BAT_VERSION
ARG DELTA_VERSION
ARG NVIM_VERSION
ARG FZF_VERSION
ARG FD_VERSION
ARG NPM_PKG_VER_NEOVIM
ARG NPM_PKG_VER_TREE_SITTER
ARG CLAUDE_CODE_VERSION
ARG OPENSPEC_VERSION
ARG OFFICECLI_VERSION
ARG YARN_VERSION
ARG CHROME_DEVTOOLS_MCP_VERSION
ARG OPENCODE_VERSION
ARG OPENCODE_PLUGIN_COPILOT_USAGE_VERSION
ARG CODEX_RELEASE
ARG RTK_VERSION
ARG CODEGRAPH_VERSION
ARG CODEGPT_VERSION
ARG KICKSTART_NVIM_REF
ARG OPENSTACKCLIENT_REF
ARG YQ_VERSION
ARG JQ_VERSION
ARG GH_VERSION
ARG GLAB_VERSION
ARG AGENT_BROWSER_VERSION
ARG INSTALL_GO
ARG INSTALL_PYTHON
ARG INSTALL_DOCKER_DAEMON
ARG INSTALL_NEOVIM
ARG INSTALL_CLAUDE
ARG INSTALL_OPENSPEC
ARG INSTALL_OFFICECLI
ARG INSTALL_YARN
ARG INSTALL_CHROME_DEVTOOLS_MCP
ARG INSTALL_OPENCODE
ARG INSTALL_CODEX
ARG INSTALL_HERDR
ARG INSTALL_RTK
ARG INSTALL_CODEGRAPH
ARG INSTALL_CODEGPT
ARG INSTALL_GH
ARG INSTALL_GLAB
ARG INSTALL_AGENT_BROWSER
ARG INSTALL_TREESITTER_TOOLCHAIN
ARG INSTALL_CHROMIUM

# ---------------------------------------------------------------------------
# Build stage: Git
# ---------------------------------------------------------------------------
FROM ${NODE_BASE} AS git-builder

ARG GIT_VERSION
ARG HERDR_CORE_VERSION
ARG HERDR_CORE_SHA256_LINUX_X86_64
ARG HERDR_CORE_SHA256_LINUX_AARCH64
ARG HERDR_OPENSPEC_REF
ARG HERDR_FILE_VIEWER_REF
ARG GO_VERSION
ARG LAZYGIT_VERSION
ARG GLOW_VERSION
ARG BAT_VERSION
ARG DELTA_VERSION
ARG NVIM_VERSION
ARG FZF_VERSION
ARG FD_VERSION
ARG NPM_PKG_VER_NEOVIM
ARG NPM_PKG_VER_TREE_SITTER
ARG CLAUDE_CODE_VERSION
ARG OPENSPEC_VERSION
ARG OFFICECLI_VERSION
ARG YARN_VERSION
ARG CHROME_DEVTOOLS_MCP_VERSION
ARG OPENCODE_VERSION
ARG OPENCODE_PLUGIN_COPILOT_USAGE_VERSION
ARG CODEX_RELEASE
ARG RTK_VERSION
ARG CODEGRAPH_VERSION
ARG CODEGPT_VERSION
ARG KICKSTART_NVIM_REF
ARG OPENSTACKCLIENT_REF
ARG AGENT_BROWSER_VERSION
ARG INSTALL_GO
ARG INSTALL_PYTHON
ARG INSTALL_DOCKER_DAEMON
ARG INSTALL_NEOVIM
ARG INSTALL_CLAUDE
ARG INSTALL_OPENSPEC
ARG INSTALL_OFFICECLI
ARG INSTALL_YARN
ARG INSTALL_CHROME_DEVTOOLS_MCP
ARG INSTALL_OPENCODE
ARG INSTALL_CODEX
ARG INSTALL_HERDR
ARG INSTALL_RTK
ARG INSTALL_CODEGRAPH
ARG INSTALL_CODEGPT
ARG INSTALL_GH
ARG INSTALL_GLAB
ARG INSTALL_AGENT_BROWSER
ARG INSTALL_TREESITTER_TOOLCHAIN
ARG INSTALL_CHROMIUM

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

# Fail before any expensive work if a build input is missing.
RUN : "${GIT_VERSION:?GIT_VERSION is required; use docker buildx bake -f docker-bake.hcl}" \
    "${HERDR_CORE_VERSION:?HERDR_CORE_VERSION is required}" \
    "${HERDR_CORE_SHA256_LINUX_X86_64:?HERDR_CORE_SHA256_LINUX_X86_64 is required}" \
    "${HERDR_CORE_SHA256_LINUX_AARCH64:?HERDR_CORE_SHA256_LINUX_AARCH64 is required}" \
    "${HERDR_OPENSPEC_REF:?HERDR_OPENSPEC_REF is required}" \
    "${HERDR_FILE_VIEWER_REF:?HERDR_FILE_VIEWER_REF is required}" \
    "${GO_VERSION:?GO_VERSION is required}" \
    "${LAZYGIT_VERSION:?LAZYGIT_VERSION is required}" \
    "${GLOW_VERSION:?GLOW_VERSION is required}" \
    "${BAT_VERSION:?BAT_VERSION is required}" \
    "${DELTA_VERSION:?DELTA_VERSION is required}" \
    "${NVIM_VERSION:?NVIM_VERSION is required}" \
    "${FZF_VERSION:?FZF_VERSION is required}" \
    "${FD_VERSION:?FD_VERSION is required}" \
    "${NPM_PKG_VER_NEOVIM:?NPM_PKG_VER_NEOVIM is required}" \
    "${NPM_PKG_VER_TREE_SITTER:?NPM_PKG_VER_TREE_SITTER is required}" \
    "${CLAUDE_CODE_VERSION:?CLAUDE_CODE_VERSION is required}" \
    "${OPENSPEC_VERSION:?OPENSPEC_VERSION is required}" \
    "${OFFICECLI_VERSION:?OFFICECLI_VERSION is required}" \
    "${YARN_VERSION:?YARN_VERSION is required}" \
    "${CHROME_DEVTOOLS_MCP_VERSION:?CHROME_DEVTOOLS_MCP_VERSION is required}" \
    "${OPENCODE_VERSION:?OPENCODE_VERSION is required}" \
    "${OPENCODE_PLUGIN_COPILOT_USAGE_VERSION:?OPENCODE_PLUGIN_COPILOT_USAGE_VERSION is required}" \
    "${CODEX_RELEASE:?CODEX_RELEASE is required}" \
    "${RTK_VERSION:?RTK_VERSION is required}" \
    "${CODEGRAPH_VERSION:?CODEGRAPH_VERSION is required}" \
    "${CODEGPT_VERSION:?CODEGPT_VERSION is required}" \
    "${KICKSTART_NVIM_REF:?KICKSTART_NVIM_REF is required}" \
    "${OPENSTACKCLIENT_REF:?OPENSTACKCLIENT_REF is required}" \
    "${INSTALL_GO:?INSTALL_GO is required}" \
    "${INSTALL_PYTHON:?INSTALL_PYTHON is required}" \
    "${INSTALL_DOCKER_DAEMON:?INSTALL_DOCKER_DAEMON is required}" \
    "${INSTALL_NEOVIM:?INSTALL_NEOVIM is required}" \
    "${INSTALL_CLAUDE:?INSTALL_CLAUDE is required}" \
    "${INSTALL_OPENSPEC:?INSTALL_OPENSPEC is required}" \
    "${INSTALL_OFFICECLI:?INSTALL_OFFICECLI is required}" \
    "${INSTALL_YARN:?INSTALL_YARN is required}" \
    "${INSTALL_CHROME_DEVTOOLS_MCP:?INSTALL_CHROME_DEVTOOLS_MCP is required}" \
    "${INSTALL_OPENCODE:?INSTALL_OPENCODE is required}" \
    "${INSTALL_CODEX:?INSTALL_CODEX is required}" \
    "${INSTALL_HERDR:?INSTALL_HERDR is required}" \
    "${INSTALL_RTK:?INSTALL_RTK is required}" \
    "${INSTALL_CODEGRAPH:?INSTALL_CODEGRAPH is required}" \
    "${INSTALL_CODEGPT:?INSTALL_CODEGPT is required}" \
    "${INSTALL_GH:?INSTALL_GH is required}" \
    "${INSTALL_GLAB:?INSTALL_GLAB is required}" \
    "${AGENT_BROWSER_VERSION:?AGENT_BROWSER_VERSION is required}" \
    "${INSTALL_AGENT_BROWSER:?INSTALL_AGENT_BROWSER is required}" \
    "${INSTALL_TREESITTER_TOOLCHAIN:?INSTALL_TREESITTER_TOOLCHAIN is required}" \
    "${INSTALL_CHROMIUM:?INSTALL_CHROMIUM is required}"

RUN sed -i.bak 's|^URIs: http://deb\.debian\.org/debian$|URIs: http://free.nchc.org.tw/debian|' /etc/apt/sources.list.d/*.sources

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        cargo \
        curl \
        file \
        libcurl4-openssl-dev \
        libexpat1-dev \
        libssl-dev \
        pkg-config \
        zlib1g-dev

RUN curl -fL "https://github.com/git/git/archive/refs/tags/v${GIT_VERSION}.tar.gz" -o /tmp/git.tar.gz && \
    mkdir -p /tmp/git && \
    tar -C /tmp/git --strip-components=1 -xzf /tmp/git.tar.gz && \
    make -C /tmp/git -j"$(nproc)" prefix=/usr/local NO_GETTEXT=YesPlease NO_TCLTK=YesPlease all && \
    make -C /tmp/git prefix=/usr/local DESTDIR=/git-install NO_GETTEXT=YesPlease NO_TCLTK=YesPlease install && \
    find /git-install -type f -exec sh -c 'file "$1" | grep -q "ELF" && strip "$1"' _ {} \; && \
    rm -rf /tmp/git /tmp/git.tar.gz

# ---------------------------------------------------------------------------
# Build stage: herdr-core (hc) and standalone TUI binaries
# ---------------------------------------------------------------------------
FROM ${RUST_HERDR_BASE} AS herdr-builder

ARG TARGETARCH
ARG INSTALL_HERDR
ARG HERDR_CORE_VERSION
ARG HERDR_CORE_SHA256_LINUX_X86_64
ARG HERDR_CORE_SHA256_LINUX_AARCH64
ARG HERDR_OPENSPEC_REF
ARG HERDR_FILE_VIEWER_REF

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

RUN : "${TARGETARCH:?TARGETARCH is required}" \
    "${INSTALL_HERDR:?INSTALL_HERDR is required}" \
    "${HERDR_CORE_VERSION:?HERDR_CORE_VERSION is required}" \
    "${HERDR_CORE_SHA256_LINUX_X86_64:?HERDR_CORE_SHA256_LINUX_X86_64 is required}" \
    "${HERDR_CORE_SHA256_LINUX_AARCH64:?HERDR_CORE_SHA256_LINUX_AARCH64 is required}" \
    "${HERDR_OPENSPEC_REF:?HERDR_OPENSPEC_REF is required}" \
    "${HERDR_FILE_VIEWER_REF:?HERDR_FILE_VIEWER_REF is required}"

RUN mkdir -p /herdr-install/usr/local/bin /herdr-install/opt

COPY config/herdr-core/config.toml /tmp/herdr-config/herdr-core.toml
COPY config/herdr/file-viewer.toml /tmp/herdr-config/file-viewer.toml

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    if [ "${INSTALL_HERDR}" = "true" ]; then \
        apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
            build-essential \
            ca-certificates \
            curl \
            file \
            git \
            pkg-config; \
    fi

RUN if [ "${INSTALL_HERDR}" = "true" ]; then \
        case "${TARGETARCH}" in \
            amd64) herdr_arch=x86_64; herdr_sha="${HERDR_CORE_SHA256_LINUX_X86_64}" ;; \
            arm64) herdr_arch=aarch64; herdr_sha="${HERDR_CORE_SHA256_LINUX_AARCH64}" ;; \
            *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
        esac && \
        curl -fL "https://releases.herdr.dev/core/${HERDR_CORE_VERSION}/herdr-core-linux-${herdr_arch}.tar.gz" -o /tmp/herdr-core.tar.gz && \
        echo "${herdr_sha}  /tmp/herdr-core.tar.gz" | sha256sum -c - && \
        mkdir -p /tmp/herdr-core-extract && \
        tar -C /tmp/herdr-core-extract -xzf /tmp/herdr-core.tar.gz herdr-core && \
        install -Dm755 /tmp/herdr-core-extract/herdr-core /herdr-install/usr/local/bin/herdr-core && \
        cp -a /herdr-install/usr/local/bin/herdr-core /tmp/herdr-core.orig && \
        if ! (strip /herdr-install/usr/local/bin/herdr-core && /herdr-install/usr/local/bin/herdr-core --version >/dev/null 2>&1); then \
            cp -a /tmp/herdr-core.orig /herdr-install/usr/local/bin/herdr-core; \
        fi && \
        /herdr-install/usr/local/bin/herdr-core --version && \
        ln -sfn herdr-core /herdr-install/usr/local/bin/hc && \
        install -d -m 0755 /herdr-install/opt/herdr-core /herdr-install/opt/herdr-file-viewer && \
        install -m 0644 /tmp/herdr-config/herdr-core.toml /herdr-install/opt/herdr-core/config.toml && \
        install -m 0644 /tmp/herdr-config/file-viewer.toml /herdr-install/opt/herdr-file-viewer/config.toml && \
        rm -rf /tmp/herdr-core.tar.gz /tmp/herdr-core-extract /tmp/herdr-core.orig; \
    fi

RUN --mount=type=cache,target=/usr/local/cargo/registry,sharing=locked \
    if [ "${INSTALL_HERDR}" = "true" ]; then \
        mkdir -p /tmp/herdr-openspec && \
        git init /tmp/herdr-openspec && \
        git -C /tmp/herdr-openspec remote add origin https://github.com/optioni/herdr-openspec.git && \
        git -C /tmp/herdr-openspec fetch --depth 1 origin "${HERDR_OPENSPEC_REF}" && \
        git -C /tmp/herdr-openspec checkout --detach FETCH_HEAD && \
        cargo build --release --locked --manifest-path /tmp/herdr-openspec/Cargo.toml && \
        install -Dm755 /tmp/herdr-openspec/target/release/herdr-openspec /herdr-install/usr/local/bin/herdr-openspec && \
        strip /herdr-install/usr/local/bin/herdr-openspec && \
        ldd /herdr-install/usr/local/bin/herdr-openspec && \
        ! ldd /herdr-install/usr/local/bin/herdr-openspec | grep -q "not found" && \
        rm -rf /tmp/herdr-openspec && \
        mkdir -p /tmp/herdr-file-viewer && \
        git init /tmp/herdr-file-viewer && \
        git -C /tmp/herdr-file-viewer remote add origin https://github.com/smarzban/herdr-file-viewer.git && \
        git -C /tmp/herdr-file-viewer fetch --depth 1 origin "${HERDR_FILE_VIEWER_REF}" && \
        git -C /tmp/herdr-file-viewer checkout --detach FETCH_HEAD && \
        cargo build --release --locked --manifest-path /tmp/herdr-file-viewer/Cargo.toml && \
        install -Dm755 /tmp/herdr-file-viewer/target/release/herdr-file-viewer /herdr-install/usr/local/bin/herdr-file-viewer && \
        strip /herdr-install/usr/local/bin/herdr-file-viewer && \
        ldd /herdr-install/usr/local/bin/herdr-file-viewer && \
        ! ldd /herdr-install/usr/local/bin/herdr-file-viewer | grep -q "not found" && \
        rm -rf /tmp/herdr-file-viewer; \
    fi && \
    rm -rf /tmp/herdr-config

# ---------------------------------------------------------------------------
# Build stage: npm global packages
# ---------------------------------------------------------------------------
FROM ${NODE_BASE} AS npm-builder

ARG NPM_PKG_VER_NEOVIM
ARG NPM_PKG_VER_TREE_SITTER
ARG CLAUDE_CODE_VERSION
ARG OPENSPEC_VERSION
ARG OFFICECLI_VERSION
ARG YARN_VERSION
ARG CHROME_DEVTOOLS_MCP_VERSION
ARG INSTALL_NEOVIM
ARG INSTALL_CLAUDE
ARG INSTALL_OPENSPEC
ARG INSTALL_OFFICECLI
ARG INSTALL_YARN
ARG INSTALL_CHROME_DEVTOOLS_MCP

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

RUN : "${NPM_PKG_VER_NEOVIM:?NPM_PKG_VER_NEOVIM is required}" \
    "${NPM_PKG_VER_TREE_SITTER:?NPM_PKG_VER_TREE_SITTER is required}" \
    "${CLAUDE_CODE_VERSION:?CLAUDE_CODE_VERSION is required}" \
    "${OPENSPEC_VERSION:?OPENSPEC_VERSION is required}" \
    "${OFFICECLI_VERSION:?OFFICECLI_VERSION is required}" \
    "${YARN_VERSION:?YARN_VERSION is required}" \
    "${CHROME_DEVTOOLS_MCP_VERSION:?CHROME_DEVTOOLS_MCP_VERSION is required}" \
    "${INSTALL_NEOVIM:?INSTALL_NEOVIM is required}" \
    "${INSTALL_CLAUDE:?INSTALL_CLAUDE is required}" \
    "${INSTALL_OPENSPEC:?INSTALL_OPENSPEC is required}" \
    "${INSTALL_OFFICECLI:?INSTALL_OFFICECLI is required}" \
    "${INSTALL_YARN:?INSTALL_YARN is required}" \
    "${INSTALL_CHROME_DEVTOOLS_MCP:?INSTALL_CHROME_DEVTOOLS_MCP is required}"

RUN --mount=type=cache,target=/root/.npm,sharing=locked \
    packages=(); \
    if [ "${INSTALL_NEOVIM}" = "true" ]; then \
        packages+=("neovim@${NPM_PKG_VER_NEOVIM}" "tree-sitter-cli@${NPM_PKG_VER_TREE_SITTER}"); \
    fi; \
    if [ "${INSTALL_CLAUDE}" = "true" ]; then packages+=("@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}"); fi; \
    if [ "${INSTALL_OPENSPEC}" = "true" ]; then packages+=("@fission-ai/openspec@${OPENSPEC_VERSION}"); fi; \
    if [ "${INSTALL_OFFICECLI}" = "true" ]; then packages+=("@officecli/officecli@${OFFICECLI_VERSION}"); fi; \
    if [ "${INSTALL_YARN}" = "true" ]; then packages+=("yarn@${YARN_VERSION}"); fi; \
    if [ "${INSTALL_CHROME_DEVTOOLS_MCP}" = "true" ]; then packages+=("chrome-devtools-mcp@${CHROME_DEVTOOLS_MCP_VERSION}"); fi; \
    mkdir -p /npm-global/bin /npm-global/lib/node_modules; \
    if [ "${#packages[@]}" -gt 0 ]; then npm install --global --prefix /npm-global "${packages[@]}"; fi; \
    find /npm-global -type d \( -name .cache -o -name tests -o -name test \) -prune -exec rm -rf {} + 2>/dev/null || true

# ---------------------------------------------------------------------------
# Runtime image
# ---------------------------------------------------------------------------
FROM ${NODE_BASE} AS runtime

ARG TARGETARCH
ARG GO_VERSION
ARG LAZYGIT_VERSION
ARG GLOW_VERSION
ARG BAT_VERSION
ARG DELTA_VERSION
ARG NVIM_VERSION
ARG FZF_VERSION
ARG FD_VERSION
ARG OPENCODE_VERSION
ARG OPENCODE_PLUGIN_COPILOT_USAGE_VERSION
ARG CODEX_RELEASE
ARG RTK_VERSION
ARG CODEGRAPH_VERSION
ARG CODEGPT_VERSION
ARG KICKSTART_NVIM_REF
ARG OPENSTACKCLIENT_REF
ARG YQ_VERSION
ARG JQ_VERSION
ARG GH_VERSION
ARG GLAB_VERSION
ARG AGENT_BROWSER_VERSION
ARG INSTALL_GO
ARG INSTALL_PYTHON
ARG INSTALL_DOCKER_DAEMON
ARG INSTALL_NEOVIM
ARG INSTALL_OPENCODE
ARG INSTALL_CODEX
ARG INSTALL_HERDR
ARG INSTALL_RTK
ARG INSTALL_CODEGRAPH
ARG INSTALL_CODEGPT
ARG INSTALL_GH
ARG INSTALL_GLAB
ARG INSTALL_AGENT_BROWSER
ARG INSTALL_TREESITTER_TOOLCHAIN
ARG INSTALL_CHROMIUM

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

RUN : "${TARGETARCH:?TARGETARCH is required}" \
    "${GO_VERSION:?GO_VERSION is required}" \
    "${LAZYGIT_VERSION:?LAZYGIT_VERSION is required}" \
    "${GLOW_VERSION:?GLOW_VERSION is required}" \
    "${BAT_VERSION:?BAT_VERSION is required}" \
    "${DELTA_VERSION:?DELTA_VERSION is required}" \
    "${NVIM_VERSION:?NVIM_VERSION is required}" \
    "${FZF_VERSION:?FZF_VERSION is required}" \
    "${FD_VERSION:?FD_VERSION is required}" \
    "${OPENCODE_VERSION:?OPENCODE_VERSION is required}" \
    "${OPENCODE_PLUGIN_COPILOT_USAGE_VERSION:?OPENCODE_PLUGIN_COPILOT_USAGE_VERSION is required}" \
    "${CODEX_RELEASE:?CODEX_RELEASE is required}" \
    "${RTK_VERSION:?RTK_VERSION is required}" \
    "${CODEGRAPH_VERSION:?CODEGRAPH_VERSION is required}" \
    "${CODEGPT_VERSION:?CODEGPT_VERSION is required}" \
    "${KICKSTART_NVIM_REF:?KICKSTART_NVIM_REF is required}" \
    "${OPENSTACKCLIENT_REF:?OPENSTACKCLIENT_REF is required}" \
    "${YQ_VERSION:?YQ_VERSION is required}" \
    "${JQ_VERSION:?JQ_VERSION is required}" \
    "${GH_VERSION:?GH_VERSION is required}" \
    "${GLAB_VERSION:?GLAB_VERSION is required}" \
    "${AGENT_BROWSER_VERSION:?AGENT_BROWSER_VERSION is required}" \
    "${INSTALL_GO:?INSTALL_GO is required}" \
    "${INSTALL_PYTHON:?INSTALL_PYTHON is required}" \
    "${INSTALL_DOCKER_DAEMON:?INSTALL_DOCKER_DAEMON is required}" \
    "${INSTALL_NEOVIM:?INSTALL_NEOVIM is required}" \
    "${INSTALL_OPENCODE:?INSTALL_OPENCODE is required}" \
    "${INSTALL_CODEX:?INSTALL_CODEX is required}" \
    "${INSTALL_HERDR:?INSTALL_HERDR is required}" \
    "${INSTALL_RTK:?INSTALL_RTK is required}" \
    "${INSTALL_CODEGRAPH:?INSTALL_CODEGRAPH is required}" \
    "${INSTALL_CODEGPT:?INSTALL_CODEGPT is required}" \
    "${INSTALL_GH:?INSTALL_GH is required}" \
    "${INSTALL_GLAB:?INSTALL_GLAB is required}" \
    "${INSTALL_AGENT_BROWSER:?INSTALL_AGENT_BROWSER is required}" \
    "${INSTALL_TREESITTER_TOOLCHAIN:?INSTALL_TREESITTER_TOOLCHAIN is required}" \
    "${INSTALL_CHROMIUM:?INSTALL_CHROMIUM is required}"

# Use a mirror for Debian package repositories.
RUN sed -i.bak 's|^URIs: http://deb\.debian\.org/debian$|URIs: http://free.nchc.org.tw/debian|' /etc/apt/sources.list.d/*.sources

# Runtime packages explicitly required by the slim base. Compilers/headers are
# only installed when the treesitter toolchain is explicitly requested; make is
# installed by default because common workflows depend on it.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        bash \
        bubblewrap \
        ca-certificates \
        curl \
        gosu \
        less \
        libcurl4t64 \
        libexpat1 \
        libicu76 \
        locales \
        make \
        openssh-client \
        perl \
        procps \
        jq \
        python3 \
        ripgrep \
        tig \
        tmux \
        tzdata \
        unzip \
        wget \
        zlib1g \
        zsh && \
    sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen && \
    locale-gen en_US.UTF-8 2>/dev/null || true && \
    update-locale LANG=en_US.UTF-8 2>/dev/null || true && \
    if [ "${INSTALL_TREESITTER_TOOLCHAIN}" = "true" ]; then \
        DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gcc libc6-dev; \
    fi

RUN tig --version && tig --help >/dev/null

# Git compiled, stripped, and reduced in the builder stage.
COPY --from=git-builder /git-install/usr/local/ /usr/local/
RUN git --version

# Docker client components only; the daemon is an explicit opt-in.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    install -m 0755 -d /etc/apt/keyrings && \
    curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc && \
    chmod a+r /etc/apt/keyrings/docker.asc && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list && \
    apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        docker-ce-cli \
        docker-buildx-plugin \
        docker-compose-plugin && \
    if [ "${INSTALL_DOCKER_DAEMON}" = "true" ]; then \
        DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends docker-ce containerd.io; \
    fi

# Download and verify release binaries in one layer.
RUN case "${TARGETARCH}" in \
        amd64) lazygit_arch=x86_64; glow_arch=x86_64; bat_arch=x86_64-unknown-linux-gnu; delta_arch=x86_64-unknown-linux-gnu; fzf_arch=linux_amd64; fd_arch=x86_64-unknown-linux-gnu ;; \
        arm64) lazygit_arch=arm64; glow_arch=arm64; bat_arch=aarch64-unknown-linux-gnu; delta_arch=aarch64-unknown-linux-gnu; fzf_arch=linux_arm64; fd_arch=aarch64-unknown-linux-gnu ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac && \
    curl -fsSL "https://github.com/jesseduffield/lazygit/releases/download/v${LAZYGIT_VERSION}/lazygit_${LAZYGIT_VERSION}_Linux_${lazygit_arch}.tar.gz" \
        | tar -xz -C /usr/local/bin lazygit && \
    curl -fsSL "https://github.com/charmbracelet/glow/releases/download/v${GLOW_VERSION}/glow_${GLOW_VERSION}_Linux_${glow_arch}.tar.gz" \
        | tar -xz -C /usr/local/bin --strip-components=1 "glow_${GLOW_VERSION}_Linux_${glow_arch}/glow" && \
    curl -fsSL "https://github.com/sharkdp/bat/releases/download/v${BAT_VERSION}/bat-v${BAT_VERSION}-${bat_arch}.tar.gz" \
        | tar -xz -C /usr/local/bin --strip-components=1 "bat-v${BAT_VERSION}-${bat_arch}/bat" && \
    curl -fsSL "https://github.com/dandavison/delta/releases/download/${DELTA_VERSION}/delta-${DELTA_VERSION}-${delta_arch}.tar.gz" \
        | tar -xz -C /usr/local/bin --strip-components=1 "delta-${DELTA_VERSION}-${delta_arch}/delta" && \
    curl -fsSL "https://github.com/junegunn/fzf/releases/download/v${FZF_VERSION}/fzf-${FZF_VERSION}-${fzf_arch}.tar.gz" \
        | tar -xz -C /usr/local/bin fzf && \
    curl -fsSL "https://github.com/sharkdp/fd/releases/download/v${FD_VERSION}/fd-v${FD_VERSION}-${fd_arch}.tar.gz" \
        | tar -xz -C /usr/local/bin --strip-components=1 "fd-v${FD_VERSION}-${fd_arch}/fd" && \
    lazygit --version && glow --version && bat --version && delta --version && fzf --version && fd --version

# jq (pinned binary) and yq
RUN case "${TARGETARCH}" in \
        amd64) yq_arch=amd64; jq_arch=amd64 ;; \
        arm64) yq_arch=arm64; jq_arch=arm64 ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac && \
    curl -fsSL "https://github.com/jqlang/jq/releases/download/jq-${JQ_VERSION}/jq-linux-${jq_arch}" -o /usr/local/bin/jq && \
    chmod 0755 /usr/local/bin/jq && \
    curl -fsSL "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_${yq_arch}" -o /usr/local/bin/yq && \
    chmod 0755 /usr/local/bin/yq && \
    jq --version && yq --version

# GitHub CLI (gh) and GitLab CLI (glab) — binaries in /opt, configs in /opt
RUN if [ "${INSTALL_GH}" = "true" ]; then \
        case "${TARGETARCH}" in \
            amd64) gh_arch=amd64 ;; \
            arm64) gh_arch=arm64 ;; \
            *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
        esac && \
        mkdir -p /opt/gh/bin && \
        curl -fsSL "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${gh_arch}.tar.gz" -o /tmp/gh.tar.gz && \
        tar -C /tmp -xzf /tmp/gh.tar.gz && \
        install -Dm755 "/tmp/gh_${GH_VERSION}_linux_${gh_arch}/bin/gh" /opt/gh/bin/gh && \
        ln -sfn /opt/gh/bin/gh /usr/local/bin/gh && \
        rm -rf "/tmp/gh_${GH_VERSION}_linux_${gh_arch}" /tmp/gh.tar.gz && \
        gh --version; \
    fi && \
    if [ "${INSTALL_GLAB}" = "true" ]; then \
        case "${TARGETARCH}" in \
            amd64) glab_arch=amd64 ;; \
            arm64) glab_arch=arm64 ;; \
            *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
        esac && \
        mkdir -p /opt/glab/bin && \
        curl -fsSL "https://gitlab.com/gitlab-org/cli/-/releases/v${GLAB_VERSION}/downloads/glab_${GLAB_VERSION}_linux_${glab_arch}.tar.gz" -o /tmp/glab.tar.gz && \
        tar -C /tmp -xzf /tmp/glab.tar.gz && \
        install -Dm755 /tmp/bin/glab /opt/glab/bin/glab && \
        ln -sfn /opt/glab/bin/glab /usr/local/bin/glab && \
        rm -rf /tmp/bin /tmp/CHANGELOG.md /tmp/LICENSE /tmp/README.md /tmp/glab.tar.gz && \
        glab --version; \
    fi && \
    mkdir -p /opt/gh /opt/glab-cli && \
    chmod 0777 /opt/gh /opt/glab-cli 2>/dev/null || true && \
    chmod -R a+rX /opt/gh /opt/glab 2>/dev/null || true

# Neovim and its config. Keep the toolchain out of the final runtime image.
RUN if [ "${INSTALL_NEOVIM}" = "true" ]; then \
        case "${TARGETARCH}" in \
            arm64) nvim_arch=linux-arm64 ;; \
            amd64) nvim_arch=linux-x86_64 ;; \
            *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
        esac; \
        curl -fL "https://github.com/neovim/neovim/releases/download/v${NVIM_VERSION}/nvim-${nvim_arch}.tar.gz" -o /tmp/nvim-linux.tar.gz; \
        rm -rf /opt/nvim-linux; \
        mkdir -p /opt/nvim-linux; \
        chmod a+rX /opt/nvim-linux; \
        tar -C /opt/nvim-linux --strip-components=1 -xzf /tmp/nvim-linux.tar.gz; \
        ln -sfn /opt/nvim-linux/bin/nvim /usr/local/bin/nvim; \
        rm -f /tmp/nvim-linux.tar.gz; \
        rm -rf /opt/nvim; \
        git init /opt/nvim; \
        git -C /opt/nvim remote add origin https://github.com/ogre0403/kickstart-modular.nvim.git; \
        git -C /opt/nvim fetch --depth 1 origin "${KICKSTART_NVIM_REF}"; \
        git -C /opt/nvim checkout --detach FETCH_HEAD; \
        rm -rf /opt/nvim/.git /opt/nvim/tests /opt/nvim/assets; \
        chmod -R a+rX /opt/nvim 2>/dev/null || true; \
    fi

COPY --from=npm-builder /npm-global/ /usr/local/

COPY config/nvim/nvim-pack-lock.json /opt/nvim/nvim-pack-lock.json

# Configure Herdr's Neovim clipboard without changing standalone tmux behavior,
# and guard treesitter auto-compilation when no C compiler is installed.
COPY patch/nvim-clipboard.lua /opt/nvim/lua/nvim-clipboard.lua
COPY patch/patch-nvim-treesitter.js /tmp/patch-nvim-treesitter.js
RUN if [ "${INSTALL_NEOVIM}" = "true" ]; then \
        grep -qx "require 'options'" /opt/nvim/init.lua && \
        sed -i '/require '\''options'\''/i require '\''nvim-clipboard'\''' /opt/nvim/init.lua && \
        node /tmp/patch-nvim-treesitter.js; \
    fi && \
    rm -f /tmp/patch-nvim-treesitter.js

# Install the language servers used by the checked-in Neovim config.
RUN if [ "${INSTALL_NEOVIM}" = "true" ]; then \
        install -d -m 0777 /opt/nvim-data /opt/nvim-state && umask 000 && \
        XDG_CONFIG_HOME=/opt XDG_DATA_HOME=/opt/nvim-data XDG_STATE_HOME=/opt/nvim-state nvim --headless +'MasonInstall lua-language-server stylua' +qall; \
        XDG_CONFIG_HOME=/opt XDG_DATA_HOME=/opt/nvim-data XDG_STATE_HOME=/opt/nvim-state nvim --headless +'MasonInstall bash-language-server shfmt' +qall; \
        XDG_CONFIG_HOME=/opt XDG_DATA_HOME=/opt/nvim-data XDG_STATE_HOME=/opt/nvim-state nvim --headless +'MasonInstall yaml-language-server' +qall; \
        rm -rf /root/.npm; \
        chmod -R 0777 /opt/nvim-data /opt/nvim-state 2>/dev/null || true; \
    fi

# Preinstall common treesitter parsers. When the toolchain is not requested,
# install gcc/libc6-dev temporarily for this layer and purge them before commit.
# make stays installed as a default runtime tool.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    if [ "${INSTALL_NEOVIM}" = "true" ]; then \
        if [ "${INSTALL_TREESITTER_TOOLCHAIN}" != "true" ]; then \
            apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gcc libc6-dev; \
        fi; \
        install -d -m 0777 /opt/nvim-data /opt/nvim-state && umask 000 && \
        XDG_CONFIG_HOME=/opt XDG_DATA_HOME=/opt/nvim-data XDG_STATE_HOME=/opt/nvim-state nvim --headless \
            "+lua local ok, ts = pcall(require, 'nvim-treesitter'); if not ok then error('nvim-treesitter is unavailable') end; local task = ts.install({ 'bash', 'c', 'diff', 'html', 'lua', 'luadoc', 'markdown', 'markdown_inline', 'query', 'vim', 'vimdoc', 'python', 'javascript', 'typescript', 'tsx', 'go', 'rust', 'json', 'yaml', 'toml', 'hcl', 'terraform', 'dockerfile', 'make', 'zsh', 'gitignore', 'gitcommit', 'css', 'sql' }); task:wait(600000)" \
            +qall; \
        test -f /opt/nvim-data/nvim/site/parser/vimdoc.so; \
        test -f /opt/nvim-data/nvim/site/parser/query.so; \
        test -f /opt/nvim-data/nvim/site/parser/html.so; \
        test -f /opt/nvim-data/nvim/site/parser/hcl.so; \
        test -f /opt/nvim-data/nvim/site/parser/dockerfile.so; \
        test -f /opt/nvim-data/nvim/site/parser/make.so; \
        chmod -R 0777 /opt/nvim-data /opt/nvim-state 2>/dev/null || true; \
        if [ "${INSTALL_TREESITTER_TOOLCHAIN}" != "true" ]; then \
            DEBIAN_FRONTEND=noninteractive apt-get purge -y --auto-remove gcc libc6-dev; \
        fi; \
    fi

# Install zsh-in-docker by downloading the pinned script first; failure is not
# hidden by a pipeline. -x avoids locales-all and other installer dependencies.
RUN curl -fsSL "https://github.com/deluan/zsh-in-docker/releases/download/v1.2.1/zsh-in-docker.sh" -o /tmp/zsh-in-docker.sh && \
    sh /tmp/zsh-in-docker.sh -x \
        -t agnoster \
        -p git \
        -p z \
        -p terraform \
        -p virtualenv \
        -p https://github.com/zsh-users/zsh-autosuggestions \
        -a 'export TERM=xterm-256color' \
        -a 'export PAGER="less -FRX"' \
        -a 'export GIT_PAGER="delta"' \
        -a 'export LESS="FRX"' \
        -a 'ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE="fg=2"' \
        -a 'AGNOSTER_CONTEXT_BG=52' \
        -a 'AGNOSTER_CONTEXT_FG=white' \
        -a 'AGNOSTER_DIR_BG=cyan' \
        -a 'AGNOSTER_DIR_FG=black' \
        -p https://github.com/zsh-users/zsh-completions && \
    rm -f /tmp/zsh-in-docker.sh

ENV TZ="Asia/Taipei" \
    DISPLAY="host.docker.internal:0"

RUN ln -sf /usr/share/zoneinfo/${TZ} /etc/localtime && \
    echo ${TZ} > /etc/timezone

# Static Git settings have a single owner: this image layer. Runtime identity
# is configured by agent/lib/common.sh from environment variables.
RUN git config --global worktree.useRelativePaths true && \
    git config --global color.ui auto && \
    git config --global core.pager delta && \
    git config --global delta.side-by-side true && \
    git config --global alias.st status && \
    git config --global alias.br branch

RUN sed -i '/## Main/i prompt_newline() { \n\
 if [[ -n $CURRENT_BG ]]; then\n\
   echo -n " %{%k%F{$CURRENT_BG}%}$SEGMENT_SEPARATOR\n\
%{%k%F{$CURRENT_BG}%}$SEGMENT_SEPARATOR"\n\
 else\n\
   echo -n " %{%k%}"\n\
 fi\n\
 echo -n " %{%f%}"\n\
 CURRENT_BG=''\n\
}' /root/.oh-my-zsh/themes/agnoster.zsh-theme && \
    sed -i 's/  prompt_hg/  prompt_hg\n  prompt_newline/' /root/.oh-my-zsh/themes/agnoster.zsh-theme

COPY patch/patch-make-completion.js /tmp/patch-make-completion.js
RUN node /tmp/patch-make-completion.js && rm /tmp/patch-make-completion.js

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    --mount=type=cache,target=/root/.cache/pip,sharing=locked \
    if [ "${INSTALL_PYTHON}" = "true" ]; then \
        apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 python3-pip python3-venv && \
        python3 -m venv /opt/venv && \
        /opt/venv/bin/pip install "git+https://opendev.org/openstack/python-openstackclient@${OPENSTACKCLIENT_REF}" && \
        cp /opt/venv/bin/openstack /usr/local/bin/openstack 2>/dev/null || ln -sfn /opt/venv/bin/openstack /usr/local/bin/openstack; \
        chmod 0755 /usr/local/bin/openstack 2>/dev/null || true; \
        chmod -R a+rX /opt/venv 2>/dev/null || true; \
        chmod 0777 /opt/venv 2>/dev/null || true; \
        ln -sfn /opt/venv /root/.venv 2>/dev/null || true; \
    fi

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    if [ "${INSTALL_CHROMIUM}" = "true" ]; then \
        apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends chromium fonts-noto-cjk; \
    fi

RUN if [ "${INSTALL_GO}" = "true" ]; then \
        case "${TARGETARCH}" in \
            amd64) go_arch=amd64 ;; \
            arm64) go_arch=arm64 ;; \
            *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
        esac; \
        curl -fsSL "https://go.dev/dl/go${GO_VERSION}.linux-${go_arch}.tar.gz" | tar -C /usr/local -xz; \
        ln -sfn /usr/local/go/bin/go /usr/local/bin/go; \
        ln -sfn /usr/local/go/bin/gofmt /usr/local/bin/gofmt; \
    fi

RUN if [ "${INSTALL_CODEX}" = "true" ]; then \
        mkdir -p /opt/codex; \
        curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_RELEASE="${CODEX_RELEASE}" CODEX_HOME=/opt/codex CODEX_INSTALL_DIR=/usr/local/bin sh; \
        if [ -f /usr/local/bin/codex ]; then strip /usr/local/bin/codex 2>/dev/null || true; fi; \
        find /opt/codex -type d -name .git -prune -exec rm -rf {} + 2>/dev/null || true; \
        find /opt/codex -type d \( -name tests -o -name test -o -name assets -o -name voice -o -name voices \) -prune -exec rm -rf {} + 2>/dev/null || true; \
        chown -R root:root /opt/codex && chmod -R u=rwX,go=rX /opt/codex; \
    fi

RUN if [ "${INSTALL_OPENCODE}" = "true" ]; then \
        curl -fsSL https://opencode.ai/v2/install | bash -s -- --no-modify-path --version "${OPENCODE_VERSION}"; \
        cp /root/.opencode/bin/opencode /usr/local/bin/opencode 2>/dev/null || ln -sfn /root/.opencode/bin/opencode /usr/local/bin/opencode; \
        chmod 0755 /usr/local/bin/opencode 2>/dev/null || true; \
    fi

RUN if [ "${INSTALL_RTK}" = "true" ]; then \
        curl -fsSL "https://raw.githubusercontent.com/rtk-ai/rtk/${RTK_VERSION}/install.sh" | RTK_VERSION="${RTK_VERSION}" RTK_INSTALL_DIR=/usr/local/bin sh; \
        if [ -f /usr/local/bin/rtk ]; then strip /usr/local/bin/rtk 2>/dev/null || true; fi; \
        rm -rf /tmp/rtk-bake /opt/rtk; \
        mkdir -p /tmp/rtk-bake/{home,config,data,state,cache,tmp,work} /opt/rtk/templates/{codex,copilot/hooks,opencode,claude}; \
        ( \
            cd /tmp/rtk-bake/work && \
            env -i \
                PATH=/usr/local/bin:/usr/bin:/bin \
                HOME=/tmp/rtk-bake/home \
                XDG_CONFIG_HOME=/tmp/rtk-bake/config \
                XDG_DATA_HOME=/tmp/rtk-bake/data \
                XDG_STATE_HOME=/tmp/rtk-bake/state \
                XDG_CACHE_HOME=/tmp/rtk-bake/cache \
                TMPDIR=/tmp/rtk-bake/tmp \
                PAGER=cat \
                LANG=C.UTF-8 \
                LC_ALL=C.UTF-8 \
                /bin/bash -euo pipefail -c ' \
                    rtk telemetry disable; \
                    rtk init -g --codex; \
                    rtk init -g --copilot; \
                    rtk init -g --opencode --auto-patch; \
                    rtk init -g --auto-patch \
                ' \
        ); \
        install -m 0644 /tmp/rtk-bake/config/rtk/config.toml /opt/rtk/config.toml; \
        install -m 0644 /tmp/rtk-bake/config/rtk/filters.toml /opt/rtk/filters.toml; \
        install -m 0644 /tmp/rtk-bake/home/.codex/RTK.md /opt/rtk/templates/codex/RTK.md; \
        install -m 0644 /tmp/rtk-bake/home/.codex/hooks.json /opt/rtk/templates/codex/hooks.json; \
        install -m 0644 /tmp/rtk-bake/home/.copilot/copilot-instructions.md /opt/rtk/templates/copilot/copilot-instructions.md; \
        install -m 0644 /tmp/rtk-bake/home/.copilot/hooks/rtk-rewrite.json /opt/rtk/templates/copilot/hooks/rtk-rewrite.json; \
        install -m 0644 /tmp/rtk-bake/home/.config/opencode/plugins/rtk.ts /opt/rtk/templates/opencode/rtk.ts; \
        install -m 0644 /tmp/rtk-bake/home/.claude/RTK.md /opt/rtk/templates/claude/RTK.md; \
        install -m 0644 /tmp/rtk-bake/home/.claude/settings.json /opt/rtk/templates/claude/settings.json; \
        [ "$(grep -c '^consent_date = "' /opt/rtk/config.toml)" = 1 ]; \
        sed -i 's/^consent_date = .*/consent_date = "1970-01-01T00:00:00Z"/' /opt/rtk/config.toml; \
        for f in config.toml filters.toml templates/codex/{RTK.md,hooks.json} templates/copilot/{copilot-instructions.md,hooks/rtk-rewrite.json} templates/opencode/rtk.ts templates/claude/{RTK.md,settings.json}; do \
            [ -s "/opt/rtk/$f" ] || { echo "missing RTK template: $f" >&2; exit 1; }; \
            case "$f" in *.json) python3 -m json.tool "/opt/rtk/$f" >/dev/null ;; esac; \
        done; \
        if grep -rnE '/tmp/rtk-bake|/root/|/home/' /opt/rtk; then echo "RTK templates leak build paths" >&2; exit 1; fi; \
        python3 -c 'import tomllib; t = tomllib.load(open("/opt/rtk/config.toml", "rb"))["telemetry"]; assert t["enabled"] is False and t["consent_date"] == "1970-01-01T00:00:00Z", t; tomllib.load(open("/opt/rtk/filters.toml", "rb"))'; \
        if [ -e /opt/nvim-data/rtk ]; then echo "/opt/nvim-data/rtk must not be baked" >&2; exit 1; fi; \
        chown -R root:root /opt/rtk && chmod -R u=rwX,go=rX /opt/rtk; \
        rm -rf /tmp/rtk-bake; \
    else \
        rm -rf /opt/rtk; \
    fi

RUN if [ "${INSTALL_CODEGRAPH}" = "true" ]; then \
        curl -fsSL "https://raw.githubusercontent.com/colbymchenry/codegraph/${CODEGRAPH_VERSION}/install.sh" | CODEGRAPH_VERSION="${CODEGRAPH_VERSION}" CODEGRAPH_INSTALL_DIR=/opt/codegraph CODEGRAPH_BIN_DIR=/usr/local/bin sh; \
        chmod -R a+rX /opt/codegraph 2>/dev/null || true; \
    fi

RUN if [ "${INSTALL_CODEGPT}" = "true" ]; then \
        case "${TARGETARCH}" in \
            amd64) codegpt_arch=amd64 ;; \
            arm64) codegpt_arch=arm64 ;; \
            *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
        esac; \
        curl -fsSL "https://github.com/appleboy/CodeGPT/releases/download/v${CODEGPT_VERSION}/CodeGPT-${CODEGPT_VERSION}-linux-${codegpt_arch}" \
            -o /usr/local/bin/codegpt; \
        chmod 0755 /usr/local/bin/codegpt; \
        strip /usr/local/bin/codegpt 2>/dev/null || true; \
        codegpt version >/dev/null; \
    fi

# agent-browser — binary in /opt, symlink in /usr/local/bin
RUN if [ "${INSTALL_AGENT_BROWSER}" = "true" ]; then \
        case "${TARGETARCH}" in \
            amd64) agent_browser_arch=x64 ;; \
            arm64) agent_browser_arch=arm64 ;; \
            *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
        esac && \
        mkdir -p /opt/agent-browser/bin && \
        curl -fsSL "https://github.com/vercel-labs/agent-browser/releases/download/${AGENT_BROWSER_VERSION}/agent-browser-linux-${agent_browser_arch}" \
            -o /opt/agent-browser/bin/agent-browser && \
        chmod 0755 /opt/agent-browser/bin/agent-browser && \
        ln -sfn /opt/agent-browser/bin/agent-browser /usr/local/bin/agent-browser && \
        chmod -R a+rX /opt/agent-browser 2>/dev/null || true && \
        agent-browser --version >/dev/null; \
    fi

# Install herdr-core (hc), standalone TUI binaries, and their configs from the
# builder stage. When INSTALL_HERDR != "true", /herdr-install contains only
# empty directories so nothing leaks into any runtime layer.
COPY --from=herdr-builder /herdr-install/ /

COPY config/tmux/tmux.conf /root/.tmux.conf
COPY config/instructions/container.md /opt/coding-agent/instructions.md

# --- permission fix before small-file COPYs (cacheable) ----------------------
# 目的：chmod 不依賴 agent/config 等小檔案，避免不相關檔案一改就讓整段 chmod cache 失效。
# 做法：把目錄權限修正移到 COPY 之前，檔案權限改用 COPY --chmod 直接指定。
# 注意：重型目錄（/opt/nvim-data, /opt/nvim-state, /opt/nvim-cache, /opt/codex, /opt/codegraph）
# 已在各自創建層處理權限或由 common.sh 依需求逐一修復（避免 640M copy-up 膨脹 + 啟動 255s 延遲），此處僅保留輕量目錄創建。
RUN mkdir -p /usr/local/lib/coding-agent /opt/opencode /opt/codegpt /opt/codegraph /opt/nvim-cache /opt/gh /opt/glab /opt/glab-cli /opt/agent-browser /opt/tig /workspaces && \
    install -d -m 0755 -o root -g root /etc/codex && \
    chown root:root /opt && \
    chmod 1777 /opt && \
    chmod 0777 /workspaces 2>/dev/null || true && \
    chmod 0777 /opt/gh /opt/glab-cli 2>/dev/null || true && \
    chmod 0755 /usr/local/lib/coding-agent 2>/dev/null || true && \
    chmod 0755 /usr/local/bin/opencode /usr/local/bin/openstack 2>/dev/null || true

COPY --chmod=0755 agent/entrypoint.sh /usr/local/bin/agent-entrypoint
COPY --chmod=0755 agent/herdr-entrypoint.sh /usr/local/bin/herdr-entrypoint
COPY --chmod=0755 agent/herdr-remote-entrypoint.sh /usr/local/bin/herdr-remote-entrypoint
COPY --chmod=0755 agent/nvim-entrypoint.sh /usr/local/bin/nvim-entrypoint
COPY --chmod=0755 agent/install_skills.sh /usr/local/bin/install_skills.sh
COPY --chmod=0755 scripts/init-workspace.sh /usr/local/bin/init-workspace.sh
COPY --chmod=0644 agent/lib/common.sh /usr/local/lib/coding-agent/common.sh
COPY --chmod=0755 agent/git-askpass.sh /usr/local/bin/git-askpass
COPY --chmod=0644 config/codex/requirements.toml /etc/codex/requirements.toml
COPY --chmod=0644 config/opencode/opencode.json /opt/opencode/opencode.json
COPY --chmod=0644 config/opencode/cli.json /opt/opencode/cli.json
COPY --chmod=0644 config/codegpt/codegpt.yaml /opt/codegpt/codegpt.yaml
COPY --chmod=0644 config/tig/config /opt/tig/config
RUN ln -sfn config /opt/tig/tigrc
RUN ln -sf /usr/local/bin/init-workspace.sh /usr/local/bin/init-workspace

# Codex managed policy lives in /etc/codex; clean up when disabled.
RUN if [ "${INSTALL_CODEX}" != "true" ]; then \
        rm -rf /etc/codex; \
    fi

# CodeGPT ignores XDG_CONFIG_HOME, so point every invocation at the managed
# config through the `codegpt` shell alias instead of duplicating the file.
RUN if [ "${INSTALL_CODEGPT}" != "true" ]; then \
        rm -rf /opt/codegpt; \
    fi

# gh/glab configs are already under /opt via XDG_CONFIG_HOME/GH_CONFIG_DIR; clean up when disabled.
RUN if [ "${INSTALL_GH}" != "true" ]; then rm -rf /opt/gh; fi && \
    if [ "${INSTALL_GLAB}" != "true" ]; then rm -rf /opt/glab /opt/glab-cli; fi

# agent-browser binary lives in /opt; clean up when disabled.
RUN if [ "${INSTALL_AGENT_BROWSER}" != "true" ]; then rm -rf /opt/agent-browser /usr/local/bin/agent-browser; fi

ENV PATH="/root/.local/bin:${PATH}" \
    XDG_CONFIG_HOME="/opt" \
    XDG_CACHE_HOME="/opt/nvim-cache" \
    XDG_DATA_HOME="/opt/nvim-data" \
    XDG_STATE_HOME="/opt/nvim-state" \
    GH_CONFIG_DIR="/opt/gh" \
    RTK_TELEMETRY_DISABLED="1" \
    LANG="C.UTF-8" \
    LANGUAGE="C.UTF-8" \
    LC_CTYPE="C.UTF-8" \
    LC_ALL="C.UTF-8" \
    CLAUDE_CODE_USE_BEDROCK="1"

RUN tool_path="/root/.local/bin"; \
    if [ "${INSTALL_GO}" = "true" ]; then tool_path="/usr/local/go/bin:${tool_path}"; fi; \
    if [ "${INSTALL_OPENCODE}" = "true" ]; then tool_path="/root/.opencode/bin:${tool_path}"; fi; \
    for profile in /root/.profile /root/.zprofile /root/.zshrc; do \
        printf 'export PATH="%s:$PATH"\n' "$tool_path" >> "$profile"; \
        if [ "${INSTALL_NEOVIM}" = "true" ]; then \
            printf '%s\n' "alias nvim='XDG_CACHE_HOME=/opt/nvim-cache XDG_CONFIG_HOME=/opt XDG_DATA_HOME=/opt/nvim-data XDG_STATE_HOME=/opt/nvim-state /usr/local/bin/nvim'" >> "$profile"; \
        fi; \
        if [ "${INSTALL_OPENCODE}" = "true" ]; then \
            printf '%s\n' "alias opencode='XDG_CONFIG_HOME=/opt opencode'" >> "$profile"; \
            printf '%s\n' "alias oc='XDG_CONFIG_HOME=/opt opencode --auto'" >> "$profile"; \
        fi; \
        if [ "${INSTALL_CODEGPT}" = "true" ]; then \
            printf '%s\n' "alias codegpt='codegpt --config /opt/codegpt/codegpt.yaml'" >> "$profile"; \
        fi; \
        if [ "${INSTALL_PYTHON}" = "true" ]; then \
            printf '%s\n' "alias os='openstack'" >> "$profile"; \
        fi; \
    done && \
    if [ "${INSTALL_PYTHON}" = "true" ]; then \
        printf '%s\n' 'if [ -f /opt/venv/bin/activate ]; then . /opt/venv/bin/activate; fi' >> /root/.zprofile; \
    fi && \
    install -d -m 0755 /root/.oh-my-zsh/cache /root/.oh-my-zsh/cache/completions && \
    printf '%s\n' 'if [ "$(umask)" = "0000" ] || [ "$(umask)" = "000" ]; then umask 022; fi' >> /etc/zsh/zprofile && \
    printf '%s\n' 'TRAPTERM() { exit 143; }' >> /etc/zsh/zshrc

# VOLUME ["/root/.local", "/root/.claude_setting", "/root/.codex"]

ENTRYPOINT ["/usr/local/bin/herdr-entrypoint"]
