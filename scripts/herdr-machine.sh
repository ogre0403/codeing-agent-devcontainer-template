#!/usr/bin/env bash
#
# Run this image as a persistent Herdr machine that other hosts can add with
# `herdr machine add`. The container runs sshd and a headless herdr server.
#
# The image must be built with INSTALL_SSHD=true. Use --build to do that
# through the repository Makefile.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

IMAGE="${IMAGE:-codeing-agent-devcontainer:standalone}"
NAME="${HERDR_MACHINE_NAME:-herdr-machine}"
PORT="${HERDR_MACHINE_PORT:-2222}"
BIND="${HERDR_MACHINE_BIND:-0.0.0.0}"
STATE_VOLUME="${HERDR_MACHINE_STATE_VOLUME:-}"
SSH_VOLUME="${HERDR_MACHINE_SSH_VOLUME:-}"
NVIM_DATA_VOLUME="${HERDR_MACHINE_NVIM_DATA_VOLUME:-}"
NVIM_STATE_VOLUME="${HERDR_MACHINE_NVIM_STATE_VOLUME:-}"
NVIM_CACHE_VOLUME="${HERDR_MACHINE_NVIM_CACHE_VOLUME:-}"
MACHINE_HOSTNAME="${HERDR_MACHINE_HOSTNAME:-$(hostname 2>/dev/null || true)}"

# Keep in sync with coding-agent() in scripts/coding-agent.zsh so the remote
# machine reuses the same opencode/claude/codex/agent settings as local runs.
AGENT_VOLUMES=(
  "vscocde-golang-devcontainer:/root/go"
  "opencode_setting:/root/.local"
  "claude_setting:/root/.claude_setting"
  "codex_setting:/root/.codex"
  "agent_setting:/root/.agents"
  "opencode_config:/root/.config/opencode"
)

usage() {
  cat <<'EOF'
Usage: herdr-machine.sh <command> [options]

Commands:
  start     Create and start the SSH-accessible Herdr machine container.
  stop      Stop and remove the container (state volumes are kept).
  status    Show the container and Herdr server status.
  logs      Follow the container logs.
  shell     Open a shell inside the container.
  help      Show this help.

start options:
  --name NAME              Container name (default: herdr-machine).
  --hostname NAME          Container hostname (default: the host's hostname).
  --port PORT              Host SSH port (default: 2222).
  --bind ADDRESS           Host address to publish on (default: 0.0.0.0).
  --network NETWORK        Docker network to connect. Repeatable; first is
                           primary (passed to docker run --network), rest are
                           attached via docker network connect. Mirrors
                           coding-agent() --network.
  --host-network           Use host network (mutually exclusive with --network).
  --workspace DIR          Mount DIR under /workspaces/<basename>. Repeatable.
                           Default: the current directory.
  --authorized-key FILE    Authorize this SSH public key. Repeatable.
  --authorized-keys TEXT   Authorize literal public key text. Repeatable.
  --image IMAGE            Image to run (default: codeing-agent-devcontainer:standalone).
  --build                  Rebuild the image with INSTALL_SSHD=true first.
  --replace                Replace an existing container with the same name.
  --fresh                  Replace the container and delete its state volumes.
  --no-state               Do not persist /opt/herdr in a named volume.
  --no-agent-volumes       Do not share coding-agent()'s settings volumes.
  --docker-socket          Mount the host Docker socket into the container.

By default the machine also mounts the same named volumes as coding-agent()
so it reuses your opencode, claude, codex, and agent settings:
vscocde-golang-devcontainer, opencode_setting, claude_setting, codex_setting,
agent_setting, and opencode_config.

Without --authorized-key/--authorized-keys, the script uses the first existing
file among ~/.ssh/id_ed25519.pub, ~/.ssh/id_ecdsa.pub, and ~/.ssh/id_rsa.pub.

stop options:
  --fresh                  Also delete the state, opencode, and SSH host-key volumes.

All commands accept --name NAME to address a container other than herdr-machine.

Environment variables:
  IMAGE, HERDR_MACHINE_NAME, HERDR_MACHINE_HOSTNAME, HERDR_MACHINE_PORT,
  HERDR_MACHINE_BIND, HERDR_MACHINE_STATE_VOLUME, HERDR_MACHINE_SSH_VOLUME,
  HERDR_MACHINE_NVIM_DATA_VOLUME, HERDR_MACHINE_NVIM_STATE_VOLUME,
  HERDR_MACHINE_NVIM_CACHE_VOLUME
EOF
}

die() {
  printf 'herdr-machine: %s\n' "$*" >&2
  exit 1
}

require_docker() {
  command -v docker >/dev/null 2>&1 || die "docker is required"
}

container_exists() {
  docker inspect "$NAME" >/dev/null 2>&1
}

container_running() {
  [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null || true)" = "true" ]
}

resolve_volumes() {
  [ -n "$STATE_VOLUME" ] || STATE_VOLUME="${NAME}-state"
  [ -n "$SSH_VOLUME" ] || SSH_VOLUME="${NAME}-ssh"
  [ -n "$NVIM_DATA_VOLUME" ] || NVIM_DATA_VOLUME="opencode_nvim_data"
  [ -n "$NVIM_STATE_VOLUME" ] || NVIM_STATE_VOLUME="opencode_nvim_state"
  [ -n "$NVIM_CACHE_VOLUME" ] || NVIM_CACHE_VOLUME="opencode_nvim_cache"
}

host_hint() {
  local address=""
  if command -v ipconfig >/dev/null 2>&1; then
    address="$(ipconfig getifaddr en0 2>/dev/null || true)"
  fi
  if [ -z "$address" ] && command -v hostname >/dev/null 2>&1; then
    address="$(hostname -I 2>/dev/null | awk '{print $1}')"
  fi
  if [ -z "$address" ]; then
    address="$(hostname 2>/dev/null || printf 'localhost')"
  fi
  printf '%s' "$address"
}

start() {
  local build=false
  local replace=false
  local fresh=false
  local persist_state=true
  local agent_volumes=true
  local docker_socket=false
  local -a workspaces=()
  local -a key_files=()
  local -a key_literals=()
  local -a networks=()
  local host_network=false
  local -a run_args=()
  local -a env_names=(
    GIT_USER_NAME
    GIT_USER_EMAIL
    GIT_ACCOUNT
    GIT_TOKEN
    AWS_BEARER_TOKEN_BEDROCK
    AZURE_OPENAI_API_KEY
    AZURE_COGNITIVE_SERVICES_RESOURCE_NAME
    NCHC_VERTEX_KEY
    NCHC_RAP_KEY
  )

  # --- host user mapping (CODING_AGENT_AS_HOST_USER) ---
  # 與 scripts/coding-agent.zsh 保持一致：當 CODING_AGENT_AS_HOST_USER=true 時，
  # 容器內以 host 相同 UID/GID 執行 herdr/workspace，避免 /workspaces 下新建檔案
  # 在 host 上變成 root:root。sshd 仍以 root 執行 (PID 1)，herdr server 則 via gosu
  # 切到一般 user。
  local use_host_user=false
  case "${CODING_AGENT_AS_HOST_USER:-}" in
    true|1|yes|TRUE|YES|True|Yes) use_host_user=true ;;
  esac
  local host_user="coding-agent"
  local host_home="/home/$host_user"
  local host_uid="" host_gid="" host_docker_gid=""
  local -a host_env_args=()
  if [ "$use_host_user" = true ]; then
    host_uid=$(id -u)
    host_gid=$(id -g)
    if [ -S /var/run/docker.sock ]; then
      host_docker_gid=$(stat -c %g /var/run/docker.sock 2>/dev/null || stat -f %g /var/run/docker.sock 2>/dev/null || echo "")
    fi
    host_env_args=(
      -e CODING_AGENT_AS_HOST_USER=true
      -e HOST_UID="$host_uid"
      -e HOST_GID="$host_gid"
      -e HOST_USER="$host_user"
      -e HOST_HOME="$host_home"
      -e HOME="$host_home"
    )
    if [ -n "$host_docker_gid" ]; then
      host_env_args+=(-e HOST_DOCKER_GID="$host_docker_gid")
    fi
  fi

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die "--name requires a value"
        NAME=$2
        shift 2
        ;;
      --hostname)
        [ "$#" -ge 2 ] || die "--hostname requires a value"
        MACHINE_HOSTNAME=$2
        shift 2
        ;;
      --port)
        [ "$#" -ge 2 ] || die "--port requires a value"
        PORT=$2
        shift 2
        ;;
      --bind)
        [ "$#" -ge 2 ] || die "--bind requires a value"
        BIND=$2
        shift 2
        ;;
      --workspace)
        [ "$#" -ge 2 ] || die "--workspace requires a path"
        workspaces+=("$2")
        shift 2
        ;;
      --authorized-key)
        [ "$#" -ge 2 ] || die "--authorized-key requires a path"
        key_files+=("$2")
        shift 2
        ;;
      --authorized-keys)
        [ "$#" -ge 2 ] || die "--authorized-keys requires key text"
        key_literals+=("$2")
        shift 2
        ;;
      --image)
        [ "$#" -ge 2 ] || die "--image requires a value"
        IMAGE=$2
        shift 2
        ;;
      --build)
        build=true
        shift
        ;;
      --replace)
        replace=true
        shift
        ;;
      --fresh)
        fresh=true
        replace=true
        shift
        ;;
      --no-state)
        persist_state=false
        shift
        ;;
      --no-agent-volumes)
        agent_volumes=false
        shift
        ;;
      --docker-socket)
        docker_socket=true
        shift
        ;;
      --network)
        [ "$#" -ge 2 ] || die "--network requires a network name"
        [ -n "$2" ] || die "--network requires a network name"
        if [ "$host_network" = true ]; then
          die "--host-network and --network are mutually exclusive"
        fi
        networks+=("$2")
        shift 2
        ;;
      --host-network)
        if [ "${#networks[@]}" -gt 0 ]; then
          die "--host-network and --network are mutually exclusive"
        fi
        host_network=true
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown start option: $1"
        ;;
    esac
  done

  resolve_volumes
  require_docker

  if [ "$build" = true ]; then
    ( cd "$ROOT_DIR" && make build-coding-agent INSTALL_SSHD=true CODING_AGENT_IMAGE="$IMAGE" )
  fi

  docker image inspect "$IMAGE" >/dev/null 2>&1 \
    || die "image not found: ${IMAGE} (run with --build)"

  if ! docker run --rm --entrypoint /bin/sh "$IMAGE" -c 'command -v sshd >/dev/null 2>&1'; then
    die "image does not contain sshd: ${IMAGE} (rebuild with INSTALL_SSHD=true or use --build)"
  fi

  if [ "${#key_files[@]}" -eq 0 ] && [ "${#key_literals[@]}" -eq 0 ]; then
    local candidate
    for candidate in "$HOME/.ssh/id_ed25519.pub" "$HOME/.ssh/id_ecdsa.pub" "$HOME/.ssh/id_rsa.pub"; do
      if [ -f "$candidate" ]; then
        key_files+=("$candidate")
      fi
    done
  fi
  if [ "${#key_files[@]}" -eq 0 ] && [ "${#key_literals[@]}" -eq 0 ]; then
    die "no SSH public key found; pass --authorized-key PATH or --authorized-keys TEXT"
  fi

  local authorized_keys=""
  local key_file
  for key_file in "${key_files[@]}"; do
    [ -f "$key_file" ] || die "SSH public key not found: ${key_file}"
    authorized_keys+="$(tr -d '\r' < "$key_file")"$'\n'
  done
  local key_literal
  for key_literal in "${key_literals[@]}"; do
    authorized_keys+="${key_literal}"$'\n'
  done

  local line
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    case "$line" in
      ssh-*|ecdsa-*|sk-*) ;;
      *) die "not an SSH public key: ${line%% *}" ;;
    esac
  done <<<"$authorized_keys"

  if container_exists; then
    if [ "$replace" != true ]; then
      die "container already exists: ${NAME} (use --replace or --fresh)"
    fi
    docker rm -f "$NAME" >/dev/null
  fi
  if [ "$fresh" = true ]; then
    docker volume rm "$STATE_VOLUME" "$SSH_VOLUME" "$NVIM_DATA_VOLUME" "$NVIM_STATE_VOLUME" "$NVIM_CACHE_VOLUME" >/dev/null 2>&1 || true
  fi

  if [ "${#workspaces[@]}" -eq 0 ]; then
    workspaces=("$PWD")
  fi

  local -a workspace_mounts=()
  local first_workspace=""
  local workspace
  local -a seen_names=()
  for workspace in "${workspaces[@]}"; do
    [ -d "$workspace" ] || die "workspace directory not found: ${workspace}"
    local absolute
    absolute="$(cd "$workspace" && pwd)"
    local base
    base="$(basename "$absolute")"
    local existing
    for existing in "${seen_names[@]}"; do
      [ "$existing" != "$base" ] || die "duplicate workspace basename: ${base}"
    done
    seen_names+=("$base")
    workspace_mounts+=(-v "${absolute}:/workspaces/${base}")
    if [ -z "$first_workspace" ]; then
      first_workspace="/workspaces/${base}"
    fi
  done

  run_args=(
    docker run -d
    --init
    --name "$NAME"
    --hostname "${MACHINE_HOSTNAME:-$NAME}"
    --restart unless-stopped
    --entrypoint /usr/local/bin/herdr-remote-entrypoint
    -e "SSH_AUTHORIZED_KEYS=${authorized_keys}"
    -e "WORKSPACE_FOLDER=${first_workspace}"
    -e "HOST_PROJECT_PATH=$PWD"
    -w "$first_workspace"
  )
  # --- network handling (mirrors coding-agent() --network / --host-network) ---
  if [ "$host_network" = true ]; then
    run_args+=(--network host)
  else
    run_args+=(-p "${BIND}:${PORT}:22")
    if [ "${#networks[@]}" -gt 0 ]; then
      run_args+=(--network "${networks[0]}")
    fi
  fi
  # Append host-user env if enabled (keeps sshd root, herdr runs as host user)
  if [ "$use_host_user" = true ]; then
    run_args+=("${host_env_args[@]}")
  fi

  if [ "$persist_state" = true ]; then
    run_args+=(-v "${STATE_VOLUME}:/opt/herdr")
    run_args+=(-v "${NVIM_DATA_VOLUME}:/opt/nvim-data")
    run_args+=(-v "${NVIM_STATE_VOLUME}:/opt/nvim-state")
    run_args+=(-v "${NVIM_CACHE_VOLUME}:/opt/nvim-cache")
  fi
  run_args+=(-v "${SSH_VOLUME}:/etc/ssh")
  if [ "$agent_volumes" = true ]; then
    if [ "$use_host_user" = true ]; then
      # Mount agent volumes at HOST_HOME instead of /root, matching coding-agent.zsh
      run_args+=(
        -v "vscocde-golang-devcontainer:${host_home}/go"
        -v "opencode_setting:${host_home}/.local"
        -v "claude_setting:${host_home}/.claude_setting"
        -v "codex_setting:${host_home}/.codex"
        -v "agent_setting:${host_home}/.agents"
        -v "opencode_config:${host_home}/.config/opencode"
      )
    else
      local agent_volume
      for agent_volume in "${AGENT_VOLUMES[@]}"; do
        run_args+=(-v "$agent_volume")
      done
    fi
  fi
  run_args+=("${workspace_mounts[@]}")
  if [ "$docker_socket" = true ]; then
    run_args+=(-v /var/run/docker.sock:/var/run/docker.sock)
  fi

  local env_name
  for env_name in "${env_names[@]}"; do
    if [ -n "${!env_name:-}" ]; then
      run_args+=(-e "$env_name")
    fi
  done

  run_args+=("$IMAGE")
  "${run_args[@]}" >/dev/null

  # Attach to additional networks (docker run only accepts one --network).
  if [ "$host_network" != true ] && [ "${#networks[@]}" -gt 1 ]; then
    local extra_network
    for extra_network in "${networks[@]:1}"; do
      if ! docker network connect "$extra_network" "$NAME"; then
        docker rm -f "$NAME" >/dev/null 2>&1 || true
        die "failed to connect to network: $extra_network"
      fi
    done
  fi

  local ready=false
  local i
  for i in $(seq 1 100); do
    if docker exec "$NAME" /usr/local/bin/herdr status server --json 2>/dev/null | grep -Eq '"running"[[:space:]]*:[[:space:]]*true'; then
      ready=true
      break
    fi
    container_running || break
    sleep 0.2
  done
  if [ "$ready" != true ]; then
    docker logs "$NAME" >&2 || true
    die "herdr server did not become ready"
  fi

  local hint
  hint="$(host_hint)"
  local network_display
  if [ "$host_network" = true ]; then
    network_display="host (host network, port publish ignored)"
  elif [ "${#networks[@]}" -gt 0 ]; then
    network_display="$(printf '%s, ' "${networks[@]}")"
    network_display="${network_display%, }"
  else
    network_display="bridge (default)"
  fi
  cat <<EOF
Started Herdr machine container: ${NAME}
Image:                          ${IMAGE}
Hostname:                       ${MACHINE_HOSTNAME:-$NAME}
SSH target:                     root@${hint}:${PORT} (bound to ${BIND})
Networks:                       ${network_display}
Workspace:                      ${first_workspace}
State volume:                   $( [ "$persist_state" = true ] && printf '%s' "$STATE_VOLUME" || printf 'disabled' )
Opencode volumes:               $( [ "$persist_state" = true ] && printf '%s, %s, %s' "$NVIM_DATA_VOLUME" "$NVIM_STATE_VOLUME" "$NVIM_CACHE_VOLUME" || printf 'disabled' )
SSH host-key volume:            ${SSH_VOLUME}
Shared agent volumes:           $( [ "$agent_volumes" = true ] && printf 'enabled' || printf 'disabled' )
User mapping:                   $( if [ "$use_host_user" = true ]; then printf 'host user %s (%s:%s) via gosu (sshd stays root)' "$host_user" "$host_uid" "$host_gid"; else printf 'root (CODING_AGENT_AS_HOST_USER not set)'; fi )

From another machine, add this host:
  herdr machine add ssh://root@${hint}:${PORT} --label ${NAME}

If ${hint} is not reachable from the other machine, use the host's LAN,
VPN, or Tailscale address instead. Then verify with:
  ssh -p ${PORT} root@${hint}
  herdr machine status
EOF
}

stop() {
  local fresh=false
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die "--name requires a value"
        NAME=$2
        shift 2
        ;;
      --fresh)
        fresh=true
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown stop option: $1"
        ;;
    esac
  done

  resolve_volumes
  require_docker
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  if [ "$fresh" = true ]; then
    docker volume rm "$STATE_VOLUME" "$SSH_VOLUME" "$NVIM_DATA_VOLUME" "$NVIM_STATE_VOLUME" "$NVIM_CACHE_VOLUME" >/dev/null 2>&1 || true
    printf 'Removed container %s and its state volumes.\n' "$NAME"
  else
    printf 'Removed container %s (state volumes kept).\n' "$NAME"
  fi
}

status() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die "--name requires a value"
        NAME=$2
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown status option: $1"
        ;;
    esac
  done

  resolve_volumes
  require_docker
  if ! container_exists; then
    printf 'Container %s does not exist.\n' "$NAME"
    exit 1
  fi
  docker ps -a --filter "name=^/${NAME}$" \
    --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
  if container_running; then
    docker exec "$NAME" /usr/local/bin/herdr status server
  fi
}

logs() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die "--name requires a value"
        NAME=$2
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown logs option: $1"
        ;;
    esac
  done

  require_docker
  container_exists || die "container does not exist: ${NAME}"
  docker logs -f "$NAME"
}

shell() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die "--name requires a value"
        NAME=$2
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown shell option: $1"
        ;;
    esac
  done

  require_docker
  container_running || die "container is not running: ${NAME}"
  docker exec -it "$NAME" /bin/bash
}

command="${1:-}"
if [ "$#" -gt 0 ]; then
  shift
fi

case "$command" in
  start)
    start "$@"
    ;;
  stop)
    stop "$@"
    ;;
  status)
    status "$@"
    ;;
  logs)
    logs "$@"
    ;;
  shell)
    shell "$@"
    ;;
  help|-h|--help|"")
    usage
    ;;
  *)
    die "unknown command: ${command} (run with --help)"
    ;;
esac
