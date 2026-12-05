# Devcontainer AI Workbench

This repository provides a templates of `tmux`-based AI workbench inside the devcontainer.


## Run Devcontainer CLI in Container

```shell
cd devcontainer
docker build -t devcontainer-cli .
```
Add `scripts/devcontainer-aliases.zsh` to a shell dot file, or use the install
script described below.


## Rebuild the devcontainer

After pulling the latest `.devcontainer` changes, rebuild the container in VS Code.

## Terminal profiles

- `zsh`: normal login shell inside the devcontainer
- `tmux-ai`: starts or re-attaches the shared `tmux` session for AI coding

Open `tmux-ai` from the VS Code terminal profile menu, or run the launcher manually inside the container:

```shell
./.devcontainer/start-ai-workbench.sh
```

## tmux session layout

The launcher creates or re-attaches the `ai-workbench` session with 6 windows:

1. `work`
2. `claude`
3. `opencode`
4. `codex`
5. `gemini`
6. `ops`

Every `tmux` window and pane uses `zsh -l` by default.

The AI agent windows start their CLI once automatically. When an agent exits, the same tmux window stays open and drops back to a shell so you can run the agent again manually.

The devcontainer installs the full `less` package and sets `PAGER` and `GIT_PAGER` to `less -FRX`, so commands like `git diff` keep ANSI colors in both normal terminals and tmux windows.

## Useful tmux commands

```shell
# re-attach from a normal shell
tmux attach -t ai-workbench

# list sessions
tmux ls
```

- Prefix key: `Ctrl-a`
- Detach from the current session: `Ctrl-a d`
- Show the window list: `Ctrl-a w`
- Reload the repo-managed tmux config: `Ctrl-a r`
- Horizontal split: `Ctrl-a _`
- Vertical split: `Ctrl-a |`

If an AI CLI is not available in the container, its window stays open in `zsh` and shows a short error message instead of failing the whole session.



## Build the standalone agent image

The image uses `node:26-trixie-slim` and BuildKit cache mounts. The Dockerfile
requires the arguments in `docker-bake.hcl`; building it directly without that
file fails on purpose so a stale version cannot be used silently.

```shell
make build-coding-agent
```

Equivalent direct entry point:

```shell
docker buildx bake -f docker-bake.hcl coding-agent
```

Set `INSTALL_PYTHON=true` through Make or bake when the OpenStack client is
needed. Other optional features are controlled by the same file:

```shell
make build-coding-agent INSTALL_PYTHON=true
# or, for any documented switch:
docker buildx bake -f docker-bake.hcl \
  --var INSTALL_DOCKER_DAEMON=true \
  --var INSTALL_CODEGRAPH=false \
  coding-agent
```

### Version source and upgrades

`docker-bake.hcl` is the single source of truth for base image digests, tool
versions, installer versions, plugin refs, optional feature defaults, and the
3.0 GiB image size budget. Change a version there, then rebuild. Do not add a
second default in the Makefile or Dockerfile.

The upgrade checklist is:

1. Update the version and, for a base image, its digest in `docker-bake.hcl`.
2. Run `make check-dockerfile`.
3. Run `make build-coding-agent`.
4. Run `make check-image-size` and `make smoke-test`.
5. Open a pull request with the size and tool-version changes.

### Optional build arguments

Defaults preserve the previous feature set. Override them with `--var` or
`BAKE_ARGS`.

| Argument | Default | Effect |
| --- | --- | --- |
| `INSTALL_GO` | `true` | Install Go and expose `go`/`gofmt` on `PATH`. |
| `INSTALL_PYTHON` | `true` | Install Python, the virtualenv, and the pinned OpenStack client. |
| `INSTALL_DOCKER_DAEMON` | `false` | Add `docker-ce` and `containerd.io` for Docker-in-Docker. |
| `INSTALL_NEOVIM` | `true` | Install Neovim, its config, Mason tools, and treesitter parsers. |
| `INSTALL_CLAUDE` | `true` | Install the pinned Claude Code npm package. |
| `INSTALL_OPENCODE` | `true` | Install OpenCode and the pinned Copilot usage plugin. |
| `INSTALL_CODEX` | `true` | Install the pinned Codex release. |
| `INSTALL_HERDR` | `true` | Copy Herdr and its four bundled plugins from the builder stage. |
| `INSTALL_RTK` | `true` | Install the pinned RTK release. |
| `INSTALL_CODEGRAPH` | `true` | Install the pinned CodeGraph release. |
| `INSTALL_CODEGPT` | `true` | Install the pinned CodeGPT release and its config at `/opt/codegpt/codegpt.yaml`. |
| `INSTALL_OPENSPEC` | `true` | Install the pinned OpenSpec npm package. |
| `INSTALL_OFFICECLI` | `true` | Install the pinned OfficeCLI npm package. |
| `INSTALL_YARN` | `true` | Install the pinned Yarn npm package. |
| `INSTALL_CHROME_DEVTOOLS_MCP` | `true` | Install the pinned Chrome DevTools MCP npm package. |
| `INSTALL_TREESITTER_TOOLCHAIN` | `false` | Keep `gcc`/`make` for live parser compilation. |
| `INSTALL_CHROMIUM` | `false` | Install `chromium` and `fonts-noto-cjk`. |

### Build checks

```shell
make check-dockerfile   # docker buildx bake --check
make check-image-size   # compares the image against IMAGE_SIZE_LIMIT_BYTES
make smoke-test         # runs enabled tool version queries inside the image
```

CI runs the same four steps (`.github/workflows/container-image.yml`). A size
overrun or a failed enabled-tool smoke test fails the job.

### Docker behavior

The default image contains only `docker-ce-cli`, `docker-buildx-plugin`, and
`docker-compose-plugin`; it talks to the host socket mounted at
`/var/run/docker.sock`. Docker daemon and containerd are not installed by
default. Enable them explicitly when Docker-in-Docker is required:

```shell
make build-coding-agent BAKE_ARGS="--var INSTALL_DOCKER_DAEMON=true"
```

The default image also omits `gcc` and `make`; common treesitter parsers are
installed at build time. Keep the compiler toolchain when live parser
compilation is required:

```shell
make build-coding-agent BAKE_ARGS="--var INSTALL_TREESITTER_TOOLCHAIN=true"
```

### Git identity and HTTPS credentials

Git identity is no longer a build argument and is not written into image
history. Set it when starting the container:

```shell
docker run --rm -it \
  -e GIT_USER_NAME="Your Name" \
  -e GIT_USER_EMAIL="you@example.com" \
  -e GIT_ACCOUNT="your-account" \
  -e GIT_TOKEN="your-personal-access-token" \
  ... \
  codeing-agent-devcontainer:standalone
```

The shared entrypoint applies only the variables that are provided. Static
pager and alias settings live in the image; the identity stays a runtime value.

For HTTPS remotes, export `GIT_ACCOUNT` and `GIT_TOKEN` on the host and let
`coding-agent()` forward them into the container:

```shell
export GIT_ACCOUNT="your-account"
export GIT_TOKEN="your-personal-access-token"

coding-agent
```

When `GIT_TOKEN` is set, the shared entrypoint exports
`GIT_ASKPASS=/usr/local/bin/git-askpass` and `GIT_TERMINAL_PROMPT=0`. Git then
answers its username and password prompts from the environment, so credentials
are never placed in a remote URL, on a command line, or in the image. Without
`GIT_TOKEN`, the helper is not enabled and existing Git configuration is left
untouched.

```shell
docker run --rm -it \
  --security-opt=seccomp=unconfined \
  -v opencode_setting:/root/.local \
  -v claude_setting:/root/.claude_setting \
  -v codex_setting:/root/.codex \
  -v "$PWD":/workspace \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -w /workspace \
  -e WORKSPACE_FOLDER=/workspace \
  codeing-agent-devcontainer:standalone
```

## Start Neovim directly

Switch the container entrypoint to open a host-mounted file or directory with Neovim:

```shell
docker run --rm -it \
  --entrypoint /usr/local/bin/nvim-entrypoint \
  -v "$PWD":/workspace \
  -w /workspace \
  -e WORKSPACE_FOLDER=/workspace \
  -e HOST_PROJECT_PATH="$PWD" \
  codeing-agent-devcontainer:standalone \
  /workspace/README.md
```

A relative file argument also works from the mounted working directory. Without arguments,
Neovim opens `WORKSPACE_FOLDER`.


The `coding-agent()` implementation is maintained in `scripts/coding-agent.zsh`.

不帶 `--network` 時使用 Docker 的預設 network。可重複指定 `--network` 來連接
多個 container network：

```shell
coding-agent --network backend-network
coding-agent --network backend-network --network monitoring-network
```

可使用 `--workspace-volume` 將 host 目錄掛載到容器的 `/workspaces` 下，目錄名稱
沿用 host 目錄的 basename。參數可重複指定，也接受相對路徑和絕對路徑：

```shell
coding-agent --workspace-volume ../shared-lib \
  --workspace-volume /Users/user/another-project
```

上例會分別掛載到 `/workspaces/shared-lib` 和 `/workspaces/another-project`。

### Install or update `coding-agent()`

Use the repository script to install the function into zsh. Running it again
updates the managed block instead of adding a duplicate:

```shell
./scripts/install-coding-agent.sh
source ~/.zshrc
```

To use another zsh configuration file:

```shell
./scripts/install-coding-agent.sh --file ~/.config/zsh/.zshrc
```
