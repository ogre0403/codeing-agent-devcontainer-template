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
| `INSTALL_HERDR` | `true` | Install pinned `herdr-core` (`hc`) plus standalone `herdr-file-viewer` and `herdr-openspec` binaries and configs from the builder stage. |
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
  -v "$PWD":/workspaces \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -w /workspaces \
  -e WORKSPACE_FOLDER=/workspaces \
  codeing-agent-devcontainer:standalone
```

## Run as a persistent herdr-core machine

The image ships with `herdr-core` (`hc`) and does not include `sshd`. External
clients connect over a raw byte stream via `hc machine add --via`, using
`docker exec -i` locally or `docker -H ssh://<host> exec -i` across hosts.

`scripts/herdr-machine.sh` manages the persistent container lifecycle. It mounts
the current directory under `/workspaces`, persists `herdr-core` state in a
dedicated machine-labeled named volume (`<name>-core-state` at
`/opt/nvim-state/herdr-core`), and shares the same agent/OpenCode/Neovim volumes
as `coding-agent()`:

```shell
./scripts/herdr-machine.sh start
```

Mount multiple workspace directories or customize the `hc` machine name:

```shell
./scripts/herdr-machine.sh start \
  --name dev-box \
  --machine-name dev-box \
  --workspace ~/projects/api \
  --workspace ~/projects/web
```

Connect from the same host (local Docker daemon) using the `--via` command
printed by `start`:

```shell
hc machine add --name herdr-machine \
  --via 'docker exec -i -e XDG_CONFIG_HOME=/opt -e XDG_STATE_HOME=/opt/nvim-state -e HC_SESSION=default -e HC_SOCKET= -e XDG_RUNTIME_DIR= herdr-machine sh -c'
```

Connect from another host over SSH Docker daemon access:

```shell
hc machine add --name herdr-machine \
  --via 'docker -H ssh://<user>@<server-host> exec -i -e XDG_CONFIG_HOME=/opt -e XDG_STATE_HOME=/opt/nvim-state -e HC_SESSION=default -e HC_SOCKET= -e XDG_RUNTIME_DIR= herdr-machine sh -c'
```

> **Note:** For cross-host connections (`docker -H ssh://<user>@<server-host>`),
> the SSH account `<user>` on `<server-host>` must have permission to access the
> target Docker daemon (for example, membership in the `docker` group or root
> access). When the container runs with `CODING_AGENT_AS_HOST_USER=true`, use
> the exact `--via` command printed by `herdr-machine.sh start` so `-u` and
> `HOME` match the core server user.

Verify the connection and initialize workspace terminals on the machine:

```shell
hc machine ls
hc ls --all
./scripts/init-workspace.sh --on herdr-machine --cwd /workspaces/<project>
```

### Shared three-tab workspace layout (`hc-tui` & `herdr-app`)

`scripts/init-workspace.sh` launches the 6 managed background terminals and synchronizes the target core's shared `herdr-app` document (plus `herdr.*` terminal labels) via CAS so both `hc-tui` (TUI) and `herdr-app` (desktop GUI) display the same three-tab layout:

1. **Tab 1 (`① agents`)**: horizontal split (`row`) — `opencode` (`2.0`) : `codex` (`1.0`).
2. **Tab 2 (`② plugins+git`)**: vertical split (`column`, `2.0:1.0`) — top horizontal row (`tree` / `herdr-file-viewer` `0.76` : `openspec` `0.24`), bottom `git` (`1.0`).
3. **Tab 3 (`③ shell`)**: single `shell` pane.

Re-running `init-workspace.sh` without `--reset` is idempotent: when terminals, layout, and labels already match, it performs zero `doc.set` and zero `hc label` writes and preserves existing client overrides. You can also run `init-workspace.sh` repeatedly with different `--cwd` paths on the same `(machine, session)`—each workspace uses deterministic per-`cwd` terminal names (`<role>-<cwd_hash16>`) and its own `SharedSpace`, so multiple project workspaces coexist independently without overwriting each other.

To rebuild only the target `--cwd` managed terminals and issue fresh `tb<32hex>` tab IDs that reset `hc-tui` tab-level split/ratio overrides (while keeping the same-`cwd` `sp<32hex>` space ID, space-level custom name, and all other `--cwd` workspaces intact), pass `--reset`:

```shell
./scripts/init-workspace.sh --on herdr-machine --cwd /workspaces/<project> --reset
```

To clear target-`cwd` identifiable damaged/duplicate records or directly colliding unmanaged `--name` conflicts before rebuilding that `--cwd` workspace (without deleting other healthy `--cwd` workspaces), pass `--reset --force`:

```shell
./scripts/init-workspace.sh --on herdr-machine --cwd /workspaces/<other-project> --reset --force
```

Use `--dry-run` for a zero-side-effect preview (no `hc` calls, lock files, or log files):

```shell
./scripts/init-workspace.sh --on herdr-machine --cwd /workspaces/<project> --dry-run
```

The container runs with `--restart unless-stopped`. The entrypoint starts
`hc server`, handles `SIGTERM`/`SIGINT` with a graceful `hc server stop`, and
monitors `hc server status --json` in the foreground (with a 15-second grace
window so `hc server restart` does not tear down the container).

Useful lifecycle commands:

```shell
./scripts/herdr-machine.sh status
./scripts/herdr-machine.sh logs
./scripts/herdr-machine.sh shell
./scripts/herdr-machine.sh stop
```

Every command accepts `--name NAME` when the container was started with a
non-default name.

`--fresh` deletes only the machine's dedicated labeled `herdr-core` state volume
(`<name>-core-state`); shared OpenCode, Neovim, and agent settings volumes are
never deleted:

```shell
./scripts/herdr-machine.sh stop --fresh
./scripts/herdr-machine.sh start
```

Other `start` options:

- `--machine-name NAME` sets the `hc` machine alias shown in the `--via` command.
- `--hostname NAME` sets the container hostname (defaults to the host's hostname).
- `--network NETWORK` / `--host-network` configures container networking.
- `--no-state` runs without creating, mounting, or deleting any state volume (cannot be combined with `--fresh`).
- `--no-agent-volumes` skips the `coding-agent()` settings volumes.
- `--docker-socket` mounts `/var/run/docker.sock` so agents can use Docker.
- `--build` rebuilds the image via `make build-coding-agent` before starting.
- `--replace` gracefully stops and replaces an existing container with the same name.

## Start Neovim directly

Switch the container entrypoint to open a host-mounted file or directory with Neovim:

```shell
docker run --rm -it \
  --entrypoint /usr/local/bin/nvim-entrypoint \
  -v "$PWD":/workspaces \
  -w /workspaces \
  -e WORKSPACE_FOLDER=/workspaces \
  -e HOST_PROJECT_PATH="$PWD" \
  codeing-agent-devcontainer:standalone \
  /workspaces/README.md
```

A relative file argument also works from the mounted working directory. Without arguments,
Neovim opens `WORKSPACE_FOLDER`.


The `coding-agent()` implementation is maintained in `scripts/coding-agent.bash` (bash 3.2+ compatible, including macOS default bash) and `scripts/coding-agent.zsh` (zsh 5.9+). Both provide identical container startup, mount, network and `--via` behavior; file selection is handled by the installer.
It starts the container in background daemon mode (`--rm --init -d`, running
`herdr-remote-entrypoint` with `hc server` and an isolated tmpfs for
`/opt/nvim-state/herdr-core`), waits until `hc server` is ready, and prints the
exact `hc machine add --name <alias> --via 'docker exec -i ... sh -c'` command
for connecting from `hc`, `hc-tui`, or `herdr-app`. Stop the container with
`docker stop <container_name>` (it is automatically removed by `--rm`).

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

When updating `coding-agent`, rebuild the standalone image with `make build-coding-agent`, then rerun the shell installer and reload the target rc file. The launcher waits for a readiness signal from the updated image; pairing it with an older image fails the readiness check. Existing containers must be recreated to use the new startup behavior.

The installer auto-detects the interactive shell that will load the rc file (parent process chain up to 3 levels via `ps -o comm=`, fallback to `basename $SHELL`; parent chain takes precedence) and installs to the appropriate default file (`$HOME/.bashrc` for bash, `${ZDOTDIR:-$HOME}/.zshrc` for zsh). Running it again updates the managed block without duplicates, and a bash install overwrites a previous zsh block in the same file (and vice versa) without leaving duplicate markers.

```shell
# Auto-detect (no args) — installs to $HOME/.bashrc or ${ZDOTDIR:-$HOME}/.zshrc
./scripts/install-coding-agent.sh
source ~/.bashrc  # or source ~/.zshrc

# Explicit shell selection
./scripts/install-coding-agent.sh --shell bash
./scripts/install-coding-agent.sh --shell zsh
./scripts/install-coding-agent.sh --shell auto  # force auto-detection

# Custom file — --file and --shell are orthogonal
./scripts/install-coding-agent.sh --file ~/.config/zsh/.zshrc --shell zsh
./scripts/install-coding-agent.sh --shell bash --file /tmp/custom-rc
./scripts/install-coding-agent.sh --shell auto --file /tmp/custom-rc

# Environment variable (lowest priority; --shell overrides it)
CODING_AGENT_SHELL=bash ./scripts/install-coding-agent.sh
CODING_AGENT_SHELL=zsh ./scripts/install-coding-agent.sh --file /tmp/custom-rc
```

If auto-detection fails (neither parent chain nor `$SHELL` indicates bash/zsh), the script exits with `Unable to detect shell. Please specify --shell bash|zsh` and does not modify any file. `CODING_AGENT_SHELL` only accepts `bash` or `zsh` (`auto` is invalid and will error). All error cases (`--help` excluded) write to stderr, exit non-zero, and leave rc files untouched; `--help`/`-h` prints to stdout and exits 0.
