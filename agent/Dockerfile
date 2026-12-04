# ---------------------------------------------------------------------------
# Build stage: Git
#
# Compile Git in its own stage so the compiler and -dev packages stay out of
# the runtime image. `make install` writes the whole installation tree into
# /git-install, which is copied into the final stage below.
#
# Add other build stages here in the same way (compile + `make install` into a
# DESTDIR), then copy only the resulting tree into the runtime stage.
# ---------------------------------------------------------------------------
FROM node:26-trixie AS git-builder

ARG GIT_VERSION=2.56.1

# Use the same Debian mirror as the runtime stage.
RUN sed -i.bak 's|^URIs: http://deb\.debian\.org/debian$|URIs: http://free.nchc.org.tw/debian|' /etc/apt/sources.list.d/*.sources

RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
	build-essential \
	cargo \
	ca-certificates \
	curl \
	gettext \
	libcurl4-openssl-dev \
	libexpat1-dev \
	libssl-dev \
	pkg-config \
	zlib1g-dev && \
	curl -fL "https://github.com/git/git/archive/refs/tags/v${GIT_VERSION}.tar.gz" -o /tmp/git.tar.gz && \
	mkdir -p /tmp/git && \
	tar -C /tmp/git --strip-components=1 -xzf /tmp/git.tar.gz && \
	make -C /tmp/git prefix=/usr/local all && \
	make -C /tmp/git prefix=/usr/local DESTDIR=/git-install install && \
	rm -rf /tmp/git /tmp/git.tar.gz && \
	apt-get clean && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# Build stage: git-igitt and git-graph
#
# Both tools are Rust projects, so build them in a single Rust stage to share
# the toolchain and the cargo registry. libgit2 is compiled from source and
# linked statically via git2's `vendored-libgit2` feature, so the runtime
# image does not need a matching libgit2 package. Only the release binaries
# are copied into the runtime stage below.
#
# libgit2 must be >= 1.9.4 for worktree support. git-graph's upstream
# Cargo.lock already uses 1.9.7, but git-igitt's lockfile still pins 1.9.2;
# bump it explicitly with `cargo update --precise` before the `--locked`
# build so both tools link a vendored libgit2 >= 1.9.4.
#
# git-igitt is patched with patch/git-igitt-delta.patch, which renders the
# fullscreen Diff panel (toggled with `Tab`) using delta inside the TUI.
# ---------------------------------------------------------------------------
FROM rust:1.88-trixie AS git-tools-builder

ARG GIT_IGITT_VERSION=0.2.1
ARG GIT_GRAPH_VERSION=0.9.1
# libgit2-sys crate version; the +suffix is the bundled libgit2 version.
# 0.18.5+1.9.4 is the minimum required for worktree support.
ARG LIBGIT2_SYS_VERSION=0.18.8+1.9.7

RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
	build-essential \
	ca-certificates \
	curl \
	patch \
	pkg-config \
	zlib1g-dev && \
	apt-get clean && rm -rf /var/lib/apt/lists/*

RUN curl -fL "https://github.com/git-bahn/git-graph/archive/refs/tags/v${GIT_GRAPH_VERSION}.tar.gz" -o /tmp/git-graph.tar.gz && \
	mkdir -p /tmp/git-graph && \
	tar -C /tmp/git-graph --strip-components=1 -xzf /tmp/git-graph.tar.gz && \
	cargo build --release --locked \
		--manifest-path /tmp/git-graph/Cargo.toml \
		--features git2/vendored-libgit2 && \
	install -Dm755 /tmp/git-graph/target/release/git-graph /git-tools-install/usr/local/bin/git-graph && \
	rm -rf /tmp/git-graph /tmp/git-graph.tar.gz

# Patch git-igitt so the fullscreen Diff panel renders through delta inside the TUI.
COPY patch/git-igitt-delta.patch /tmp/git-igitt-delta.patch

RUN curl -fL "https://github.com/git-bahn/git-igitt/archive/refs/tags/v${GIT_IGITT_VERSION}.tar.gz" -o /tmp/git-igitt.tar.gz && \
	mkdir -p /tmp/git-igitt && \
	tar -C /tmp/git-igitt --strip-components=1 -xzf /tmp/git-igitt.tar.gz && \
	patch -p1 -d /tmp/git-igitt < /tmp/git-igitt-delta.patch && \
	cargo update --manifest-path /tmp/git-igitt/Cargo.toml \
		-p libgit2-sys --precise "${LIBGIT2_SYS_VERSION}" && \
	cargo build --release --locked \
		--manifest-path /tmp/git-igitt/Cargo.toml \
		--features git2/vendored-libgit2 && \
	install -Dm755 /tmp/git-igitt/target/release/git-igitt /git-tools-install/usr/local/bin/git-igitt && \
	rm -rf /tmp/git-igitt /tmp/git-igitt.tar.gz /tmp/git-igitt-delta.patch

# ---------------------------------------------------------------------------
# Build stage: herdr plugins built from source
#
# herdr-openspec and herdr-file-viewer have no prebuilt binaries for all
# target architectures (herdr-file-viewer lacks linux/aarch64), and
# `herdr plugin install` falls back to building from source. Build them in a
# Rust stage so the toolchain and cargo intermediate artifacts stay out of the
# runtime image. The resulting /opt/herdr tree (registry entries + managed
# checkouts with release binaries) is copied into the runtime stage below.
# ---------------------------------------------------------------------------
FROM rust:1.96-trixie AS herdr-plugins-builder

ARG HERDR_OPENSPEC_REF=main
ARG HERDR_FILE_VIEWER_REF=d17a068ee753daf5ba205bafd59c130b81b8c6c0

ENV PATH="/usr/local/cargo/bin:${PATH}"

RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
	ca-certificates \
	curl \
	git && \
	apt-get clean && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL https://herdr.dev/install.sh \
	| HERDR_INSTALL_DIR=/usr/local/bin sh

RUN XDG_CONFIG_HOME=/opt herdr plugin install --ref "${HERDR_OPENSPEC_REF}" optioni/herdr-openspec -y && \
	checkout="$(find /opt/herdr/plugins/github-installations -path '*herdr-openspec*/checkout/herdr-plugin.toml' -print -quit)" && \
	test -n "${checkout}" || (echo "herdr-openspec checkout not found" >&2; exit 1) && \
	checkout="${checkout%/herdr-plugin.toml}" && \
	strip "${checkout}/target/release/herdr-openspec" && \
	find "${checkout}/target" -mindepth 1 -maxdepth 1 ! -name release -exec rm -rf {} + && \
	find "${checkout}/target/release" -mindepth 1 -maxdepth 1 ! -name herdr-openspec -exec rm -rf {} +

RUN XDG_CONFIG_HOME=/opt herdr plugin install --ref "${HERDR_FILE_VIEWER_REF}" smarzban/herdr-file-viewer -y && \
	checkout="$(find /opt/herdr/plugins/github-installations -path '*herdr-file-viewer*/checkout/herdr-plugin.toml' -print -quit)" && \
	test -n "${checkout}" || (echo "herdr-file-viewer checkout not found" >&2; exit 1) && \
	checkout="${checkout%/herdr-plugin.toml}" && \
	strip "${checkout}/target/release/herdr-file-viewer" && \
	find "${checkout}/target" -mindepth 1 -maxdepth 1 ! -name release -exec rm -rf {} + && \
	find "${checkout}/target/release" -mindepth 1 -maxdepth 1 ! -name herdr-file-viewer -exec rm -rf {} +

# ---------------------------------------------------------------------------
# Runtime image
# ---------------------------------------------------------------------------
FROM node:26-trixie

ARG INSTALL_PYTHON=false
ARG GO_VERSION=1.24.5
ARG GIT_USER_NAME
ARG GIT_USER_EMAIL
ARG TARGETARCH
ARG LAZYGIT_VERSION=0.55.1
ARG GLOW_VERSION=3.1.0
ARG BAT_VERSION=0.27.0
ARG DELTA_VERSION=0.23.0
ARG NVIM_VERSION=0.12.3
ARG FZF_VERSION=0.73.1
ARG FD_VERSION=10.4.2
ARG NPM_PKG_VER_NEOVIM=5.4.0
ARG NPM_PKG_VER_TREE_SITTER=0.26.9

# 1. Use a mirror for Debian package repositories.
RUN sed -i.bak 's|^URIs: http://deb\.debian\.org/debian$|URIs: http://free.nchc.org.tw/debian|' /etc/apt/sources.list.d/*.sources

# 2. Install packages provided by the Debian repositories.
#    libcurl4t64/libexpat1/zlib1g are the runtime libraries Git needs.
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
	bash \
	bubblewrap \
	ca-certificates \
#	chromium \
	curl \
#	fonts-noto-cjk \
	gcc \
	less \
	libcurl4t64 \
	libexpat1 \
	libicu-dev \
	make \
	perl \
	procps \
	ripgrep \
#	tig \
	tmux \
	tzdata \
	unzip \
	wget \
	zlib1g \
	zsh && \
	apt-get clean && rm -rf /var/lib/apt/lists/*

# Install the Git compiled in the git-builder stage.
COPY --from=git-builder /git-install/usr/local/ /usr/local/
RUN git --version

# Install git-graph and git-igitt compiled in the git-tools-builder stage.
COPY --from=git-tools-builder /git-tools-install/usr/local/bin/ /usr/local/bin/
RUN git-graph --help >/dev/null && git-igitt --help >/dev/null

# 3. Install Docker Engine and plugins from Docker's official repository.
RUN install -m 0755 -d /etc/apt/keyrings && \
	curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc && \
	chmod a+r /etc/apt/keyrings/docker.asc && \
	echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list && \
	apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
		containerd.io \
		docker-buildx-plugin \
		docker-ce \
		docker-ce-cli \
		docker-compose-plugin && \
	apt-get clean && rm -rf /var/lib/apt/lists/*

# 4. Install lazygit from its GitHub release.
RUN case "${TARGETARCH}" in \
		amd64) lazygit_arch=x86_64 ;; \
		arm64) lazygit_arch=arm64 ;; \
		*) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
	esac && \
	curl -fsSL "https://github.com/jesseduffield/lazygit/releases/download/v${LAZYGIT_VERSION}/lazygit_${LAZYGIT_VERSION}_Linux_${lazygit_arch}.tar.gz" \
		| tar -xz -C /usr/local/bin lazygit

# 4b. Install glow, a terminal Markdown renderer, from its GitHub release.
#     Official prebuilt Linux binaries exist for both supported architectures,
#     so glow is downloaded instead of compiled (no build stage needed).
RUN case "${TARGETARCH}" in \
		amd64) glow_arch=x86_64 ;; \
		arm64) glow_arch=arm64 ;; \
		*) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
	esac && \
	curl -fsSL "https://github.com/charmbracelet/glow/releases/download/v${GLOW_VERSION}/glow_${GLOW_VERSION}_Linux_${glow_arch}.tar.gz" \
		| tar -xz -C /usr/local/bin --strip-components=1 "glow_${GLOW_VERSION}_Linux_${glow_arch}/glow" && \
	glow --version

# 4c. Install bat, a cat clone with syntax highlighting, from its GitHub
#     release. Official prebuilt Linux binaries exist for both supported
#     architectures, so bat is downloaded instead of compiled (no build stage
#     needed).
RUN case "${TARGETARCH}" in \
		amd64) bat_arch=x86_64-unknown-linux-gnu ;; \
		arm64) bat_arch=aarch64-unknown-linux-gnu ;; \
		*) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
	esac && \
	curl -fsSL "https://github.com/sharkdp/bat/releases/download/v${BAT_VERSION}/bat-v${BAT_VERSION}-${bat_arch}.tar.gz" \
		| tar -xz -C /usr/local/bin --strip-components=1 "bat-v${BAT_VERSION}-${bat_arch}/bat" && \
	bat --version

# 4d. Install delta, a syntax-highlighting pager for Git diffs, from its
#     GitHub release. Official prebuilt Linux binaries exist for both
#     supported architectures, so delta is downloaded instead of compiled
#     (no build stage needed).
RUN case "${TARGETARCH}" in \
		amd64) delta_arch=x86_64-unknown-linux-gnu ;; \
		arm64) delta_arch=aarch64-unknown-linux-gnu ;; \
		*) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
	esac && \
	curl -fsSL "https://github.com/dandavison/delta/releases/download/${DELTA_VERSION}/delta-${DELTA_VERSION}-${delta_arch}.tar.gz" \
		| tar -xz -C /usr/local/bin --strip-components=1 "delta-${DELTA_VERSION}-${delta_arch}/delta" && \
	delta --version

# 5. Install Neovim, fzf, fd, plugins, tools, and Lua configuration.
RUN case "${TARGETARCH}" in \
		arm64) \
			nvim_arch=linux-arm64 \
			fzf_arch=linux_arm64 \
			fd_arch=aarch64-unknown-linux-gnu \
			;; \
		amd64) \
			nvim_arch=linux-x86_64 \
			fzf_arch=linux_amd64 \
			fd_arch=x86_64-unknown-linux-gnu \
			;; \
		*) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
	esac && \
	curl -fL "https://github.com/neovim/neovim/releases/download/v${NVIM_VERSION}/nvim-${nvim_arch}.tar.gz" -o /nvim-linux.tar.gz && \
	curl -fL "https://github.com/junegunn/fzf/releases/download/v${FZF_VERSION}/fzf-${FZF_VERSION}-${fzf_arch}.tar.gz" -o /fzf.tar.gz && \
	curl -fL "https://github.com/sharkdp/fd/releases/download/v${FD_VERSION}/fd-v${FD_VERSION}-${fd_arch}.tar.gz" -o /fd.tar.gz && \
	rm -rf /opt/nvim-linux /opt/fzf /opt/fd /opt/nvim && \
	mkdir -p /opt/nvim-linux /opt/fzf /opt/fd && \
	chmod a+rX /opt/nvim-linux /opt/fzf /opt/fd && \
	tar -C /opt/nvim-linux --strip-components=1 -xzf /nvim-linux.tar.gz && \
	ln -sfn /opt/nvim-linux/bin/nvim /usr/local/bin/nvim && \
	tar -C /opt/fzf -xzf /fzf.tar.gz && \
	ln -sfn /opt/fzf/fzf /usr/local/bin/fzf && \
	tar -C /opt/fd --strip-components=1 -xzf /fd.tar.gz && \
	ln -sfn /opt/fd/fd /usr/local/bin/fd && \
	rm -f /nvim-linux.tar.gz /fzf.tar.gz /fd.tar.gz && \
	XDG_CONFIG_HOME=/opt npm install --global \
		neovim@${NPM_PKG_VER_NEOVIM} \
		tree-sitter-cli@${NPM_PKG_VER_TREE_SITTER} && \
	git clone --depth 1 https://github.com/ogre0403/kickstart-modular.nvim.git /opt/nvim

COPY config/nvim/nvim-pack-lock.json /opt/nvim/nvim-pack-lock.json

# Configure Herdr's Neovim clipboard without changing standalone tmux behavior.
COPY patch/nvim-clipboard.lua /opt/nvim/lua/nvim-clipboard.lua
RUN grep -qx "require 'options'" /opt/nvim/init.lua && \
	sed -i '/require '\''options'\''/i require '\''nvim-clipboard'\''' /opt/nvim/init.lua

RUN XDG_CONFIG_HOME=/opt XDG_DATA_HOME=/opt/nvim-data XDG_STATE_HOME=/opt/nvim-state nvim --headless +'MasonInstall lua-language-server stylua' +qall && \
	XDG_CONFIG_HOME=/opt XDG_DATA_HOME=/opt/nvim-data XDG_STATE_HOME=/opt/nvim-state nvim --headless +'MasonInstall bash-language-server shfmt' +qall && \
	XDG_CONFIG_HOME=/opt XDG_DATA_HOME=/opt/nvim-data XDG_STATE_HOME=/opt/nvim-state nvim --headless +'MasonInstall yaml-language-server' +qall

# 6. Install zsh-in-docker and configure Oh My Zsh.
RUN sh -c "$(wget -O- https://github.com/deluan/zsh-in-docker/releases/download/v1.2.1/zsh-in-docker.sh)" -- \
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
	-p https://github.com/zsh-users/zsh-completions

ENV TZ="Asia/Taipei"

ENV DISPLAY="host.docker.internal:0"

RUN ln -sf /usr/share/zoneinfo/${TZ} /etc/localtime && \
	echo ${TZ} > /etc/timezone

RUN git config --global worktree.useRelativePaths true && \
	git config --global core.pager delta && \
	git config --global delta.side-by-side true && \
	(test -z "${GIT_USER_NAME}" || test -z "${GIT_USER_EMAIL}" || ( \
		git config --global user.name "${GIT_USER_NAME}" && \
		git config --global user.email "${GIT_USER_EMAIL}" \
	)) && \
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

# Match actual makefile names on bind mounts and retry if opening a candidate fails.
COPY patch/patch-make-completion.js /tmp/patch-make-completion.js
RUN node /tmp/patch-make-completion.js && rm /tmp/patch-make-completion.js

RUN if [ "${INSTALL_PYTHON}" = "true" ]; then \
		apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 python3-pip python3-venv && \
		python3 -m venv /root/.venv && \
		/root/.venv/bin/pip install git+https://opendev.org/openstack/python-openstackclient@stable/2026.1 && \
		apt-get clean && rm -rf /var/lib/apt/lists/*; \
	fi

RUN case "${TARGETARCH}" in \
		amd64) go_arch=amd64 ;; \
		arm64) go_arch=arm64 ;; \
		*) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
	esac && \
	curl -fsSL "https://go.dev/dl/go${GO_VERSION}.linux-${go_arch}.tar.gz" \
		| tar -C /usr/local -xz

RUN npm install --global \
		@anthropic-ai/claude-code \
		@fission-ai/openspec@latest

RUN mkdir -p /opt/codex && \
    curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_HOME=/opt/codex CODEX_INSTALL_DIR=/usr/local/bin sh

RUN	curl -fsSL https://opencode.ai/v2/install       | bash -s -- --no-modify-path

RUN npm install -g @officecli/officecli

RUN	npm install --global yarn

RUN npm i chrome-devtools-mcp@latest -g

ENV PATH="/usr/local/go/bin:/root/.opencode/bin:/root/.local/bin:${PATH}" \
	HERDR_CONFIG_PATH="/opt/herdr/config.toml" \
	LANG="C.UTF-8" \
	LANGUAGE="C.UTF-8" \
	LC_CTYPE="C.UTF-8" \
	LC_ALL="C.UTF-8" \
	CLAUDE_CODE_USE_BEDROCK="1"

RUN for profile in /root/.profile /root/.zprofile /root/.zshrc; do \
		printf '%s\n' 'export PATH="/usr/local/go/bin:/root/.opencode/bin:/root/.local/bin:$PATH"' >> "$profile"; \
		printf '%s\n' "alias nvim='XDG_CONFIG_HOME=/opt XDG_DATA_HOME=/opt/nvim-data XDG_STATE_HOME=/opt/nvim-state /usr/local/bin/nvim'" >> "$profile"; \
		printf '%s\n' "alias herdr='XDG_CONFIG_HOME=/opt /usr/local/bin/herdr'" >> "$profile"; \
		printf '%s\n' "alias opencode='XDG_CONFIG_HOME=/opt opencode'" >> "$profile"; \
		printf '%s\n' "alias oc='XDG_CONFIG_HOME=/opt opencode --auto'" >> "$profile"; \
		printf '%s\n' "alias os='openstack'" >> "$profile"; \
	done && \
	printf '%s\n' 'if [ -f /root/.venv/bin/activate ]; then . /root/.venv/bin/activate; fi' >> /root/.zprofile

RUN curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh \
	| RTK_INSTALL_DIR=/usr/local/bin sh

RUN curl -fsSL https://raw.githubusercontent.com/colbymchenry/codegraph/main/install.sh \
	| CODEGRAPH_BIN_DIR=/usr/local/bin sh

RUN curl -fsSL https://herdr.dev/install.sh \
	| HERDR_INSTALL_DIR=/usr/local/bin sh

RUN XDG_CONFIG_HOME=/opt opencode plugin add opencode-github-copilot-usage

COPY config/tmux/tmux.conf /root/.tmux.conf

COPY agent/entrypoint.sh /usr/local/bin/agent-entrypoint
COPY agent/herdr-entrypoint.sh /usr/local/bin/herdr-entrypoint
COPY agent/nvim-entrypoint.sh /usr/local/bin/nvim-entrypoint
COPY agent/install_skills.sh /usr/local/bin/install_skills.sh
COPY config/opencode/opencode.json /opt/opencode/opencode.json

# Install Herdr plugins compiled in the builder stage, including their
# registry entries and managed checkouts under /opt/herdr.
COPY --from=herdr-plugins-builder /opt/herdr /opt/herdr
RUN XDG_CONFIG_HOME=/opt herdr plugin install -y lmilojevicc/herdr-last
RUN XDG_CONFIG_HOME=/opt herdr plugin install -y imtim/herdr-pane-id


COPY config/herdr/herdr.toml       /opt/herdr/config.toml
COPY config/herdr/file-viewer.toml /opt/herdr/plugins/config/herdr-file-viewer/config.toml

RUN chmod +x /usr/local/bin/agent-entrypoint && \
	chmod +x /usr/local/bin/herdr-entrypoint && \
	chmod +x /usr/local/bin/nvim-entrypoint && \
	chmod +x /usr/local/bin/install_skills.sh

# VOLUME ["/root/.local", "/root/.claude_setting", "/root/.codex"]

ENTRYPOINT ["/usr/local/bin/herdr-entrypoint"]
CMD ["herdr"]
