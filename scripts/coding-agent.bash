abs_path() {
  local _abs_input="$1"
  if command -v realpath >/dev/null 2>&1; then
    if realpath -m -- "$_abs_input" >/dev/null 2>&1; then
      realpath -m -- "$_abs_input"
      return 0
    fi
  fi
  if command -v readlink >/dev/null 2>&1; then
    if readlink -f -- "$_abs_input" >/dev/null 2>&1; then
      readlink -f -- "$_abs_input"
      return 0
    fi
  fi
  local _abs_dir
  local _abs_base
  _abs_dir="$(dirname -- "$_abs_input")"
  _abs_base="$(basename -- "$_abs_input")"
  ( CDPATH= cd -- "$_abs_dir" 2>/dev/null && printf '%s/%s\n' "$(pwd -P)" "$_abs_base" )
}

# Bound Docker CLI calls without requiring GNU timeout on the host.
_coding_agent_docker_probe() {
  local deadline="$1" pid
  shift
  (( SECONDS < deadline )) || return 124
  docker "$@" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if (( SECONDS >= deadline )); then
      kill -KILL "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      return 124
    fi
    sleep 0.05
  done
  wait "$pid"
}

coding-agent() {
  local dir_name
  dir_name="$(basename -- "$PWD")"
  local container_name="${dir_name//[^a-zA-Z0-9_.-]/-}"
  if [[ "$container_name" != [a-zA-Z0-9]* ]]; then
    container_name="coding-agent-$container_name"
  fi
  container_name="${container_name}-$(date '+%Y-%m%d-%H%M%S')"

  # 推導合法的 hc machine name（符合 ^[a-z0-9][a-z0-9_-]{0,31}$ 且非 ^t[0-9]+$）
  local machine_name
  machine_name="$(printf '%s' "$dir_name" | tr '[:upper:]' '[:lower:]')"
  machine_name="${machine_name//[^a-z0-9_-]/-}"
  while [[ -n "$machine_name" && "$machine_name" != [a-z0-9]* ]]; do
    machine_name="${machine_name#?}"
  done
  machine_name="${machine_name:0:32}"
  if [[ -z "$machine_name" ]] || [[ "$machine_name" =~ ^t[0-9]+$ ]]; then
    machine_name="dev-${machine_name:-box}"
    machine_name="${machine_name:0:32}"
  fi

  local networks
  networks=()
  local readwrite_volumes
  readwrite_volumes=()
  local readonly_volumes
  readonly_volumes=()
  # 使用 --init 注入 tini 作為 PID 1，負責回收 entrypoint 背景任務（如 initialize_rtk）產生的孤兒，避免 zombie；
  # 採背景 daemon 模式（-d）搭配 herdr-remote-entrypoint 常駐 herdr-core (hc server)，
  # 供 hc-tui / herdr-app 透過 `hc machine add --via` 接入管理。
  local docker_run_args
  docker_run_args=(docker run --rm --init -d)
  local host_network=false
  local no_default_workspace=false

  while (( $# > 0 )); do
    case "$1" in
      --network)
        if (( $# < 2 )) || [[ -z "$2" ]]; then
          printf '%s\n' "coding-agent: --network requires a network name" >&2
          return 2
        fi
        if [[ "$host_network" == true ]]; then
          printf '%s\n' "coding-agent: --host-network and --network are mutually exclusive" >&2
          return 2
        fi
        networks+=("$2")
        shift 2
        ;;
      --host-network)
        if (( ${#networks[@]} > 0 )); then
          printf '%s\n' "coding-agent: --host-network and --network are mutually exclusive" >&2
          return 2
        fi
        host_network=true
        shift
        ;;
      --rw-volume|--ro-volume)
        if (( $# < 2 )) || [[ -z "$2" ]]; then
          printf '%s\n' "coding-agent: $1 requires a directory path" >&2
          return 2
        fi

        local host_path
        host_path="$(abs_path "$2")"
        local workspace_name
        workspace_name="$(basename -- "$host_path")"
        if [[ -z "$workspace_name" ]]; then
          printf '%s\n' "coding-agent: $1 path must name a directory" >&2
          return 2
        fi

        local existing_volume
        for existing_volume in "${readwrite_volumes[@]}"; do
          if [[ "${existing_volume##*|}" == "$workspace_name" ]]; then
            printf '%s\n' "coding-agent: duplicate workspace directory name: $workspace_name" >&2
            return 2
          fi
        done
        for existing_volume in "${readonly_volumes[@]}"; do
          if [[ "${existing_volume##*|}" == "$workspace_name" ]]; then
            printf '%s\n' "coding-agent: duplicate workspace directory name: $workspace_name" >&2
            return 2
          fi
        done
        if [[ "$1" == "--rw-volume" ]]; then
          readwrite_volumes+=("$host_path|$workspace_name")
        else
          readonly_volumes+=("$host_path|$workspace_name")
        fi
        shift 2
        ;;
      --no-default-workspace|--no-workspace)
        no_default_workspace=true
        shift
        ;;
      *)
        printf '%s\n' "coding-agent: unknown option: $1" >&2
        return 2
        ;;
    esac
  done

  if [[ "$host_network" == true ]]; then
    docker_run_args+=(--network host)
  elif (( ${#networks[@]} > 0 )); then
    docker_run_args+=(--network "${networks[0]}")
  fi

  local workspace_mounts
  workspace_mounts=()
  local workspace_volume
  for workspace_volume in "${readwrite_volumes[@]}"; do
    local host_path="${workspace_volume%%|*}"
    local workspace_name="${workspace_volume##*|}"
    workspace_mounts+=(--mount "type=bind,source=$host_path,target=/workspaces/$workspace_name")
  done
  for workspace_volume in "${readonly_volumes[@]}"; do
    local host_path="${workspace_volume%%|*}"
    local workspace_name="${workspace_volume##*|}"
    workspace_mounts+=(--mount "type=bind,source=$host_path,target=/workspaces/$workspace_name,readonly=true")
  done

  # --- host user mapping (方案 2) ---
  # 當 CODING_AGENT_AS_HOST_USER=true 時，容器啟動後會在 entrypoint 動態建立
  # 與 host 相同 UID/GID 的使用者，並以該身份執行，避免 /workspaces 下新建檔案
  # 在 host 上變成 root:root。
  # 預設關閉，保持與舊版相容（容器內 root）。
  local use_host_user=false
  case "${CODING_AGENT_AS_HOST_USER:-}" in
    true|1|yes|TRUE|YES|True|Yes) use_host_user=true ;;
  esac

  local host_user="coding-agent"
  local host_home="/home/$host_user"
  local host_uid host_gid host_docker_gid
  local agent_home_volumes
  agent_home_volumes=()
  local host_env_args
  host_env_args=()

  if [[ "$use_host_user" == true ]]; then
    host_uid=$(id -u)
    host_gid=$(id -g)
    if [[ "$host_uid" == "0" || "$host_gid" == "0" ]]; then
      printf '%s\n' "coding-agent: CODING_AGENT_AS_HOST_USER=true cannot be used as root (uid=$host_uid, gid=$host_gid)" >&2
      return 1
    fi
    # docker.sock 的 GID，用於讓容器內使用者有權限存取 /var/run/docker.sock
    if [[ -S /var/run/docker.sock ]]; then
      host_docker_gid=$(stat -c %g /var/run/docker.sock 2>/dev/null || stat -f %g /var/run/docker.sock 2>/dev/null || echo "")
    else
      host_docker_gid=""
    fi

    host_env_args=(
      -e CODING_AGENT_AS_HOST_USER=true
      -e HOST_UID="$host_uid"
      -e HOST_GID="$host_gid"
      -e HOST_USER="$host_user"
      -e HOST_HOME="$host_home"
      -e HOME="$host_home"
    )
    if [[ -n "$host_docker_gid" ]]; then
      host_env_args+=(-e HOST_DOCKER_GID="$host_docker_gid")
    fi

    # 宿主設定 volumes 掛到新 HOME，保持與 root 模式相同的 volume 名稱以重用資料，
    # entrypoint 會處理舊 volume 的 chown / symlink 相容。
    agent_home_volumes=(
      -v vscocde-golang-devcontainer:"$host_home/go"
      -v opencode_setting:"$host_home/.local"
      -v claude_setting:"$host_home/.claude_setting"
      -v codex_setting:"$host_home/.codex"
      -v agent_setting:"$host_home/.agents"
      -v opencode_config:"$host_home/.config/opencode"
      --mount "type=bind,source=$HOME/.ssh/,target=$host_home/.ssh,readonly=true"
    )
  else
    agent_home_volumes=(
      -v vscocde-golang-devcontainer:/root/go
      -v opencode_setting:/root/.local
      -v claude_setting:/root/.claude_setting
      -v codex_setting:/root/.codex
      -v agent_setting:/root/.agents
      -v opencode_config:/root/.config/opencode
      --mount "type=bind,source=$HOME/.ssh/,target=/root/.ssh,readonly=true"
    )
  fi

  # opencode session 持久化：與 herdr-machine.sh 共用相同 XDG volumes，
  # 讓 herdr-machine stop/start 後 session 仍在，且 coding-agent 能接續。
  # 使用全域命名 opencode_nvim_*，兩邊掛同一個 volume 即可共享。
  # 記得不可同時在兩個容器寫同一個 opencode DB，會有 SQLite 鎖衝突。
  local opencode_volumes
  opencode_volumes=(
    -v "${CODING_AGENT_NVIM_DATA_VOLUME:-opencode_nvim_data}:/opt/nvim-data"
    -v "${CODING_AGENT_NVIM_STATE_VOLUME:-opencode_nvim_state}:/opt/nvim-state"
    -v "${CODING_AGENT_NVIM_CACHE_VOLUME:-opencode_nvim_cache}:/opt/nvim-cache"
  )

  # 主機 hostname，帶入容器內
  local host_hostname
  host_hostname="$(hostname 2>/dev/null || printf '%s' "${HOSTNAME:-}")"

  # 共用 container 參數（背景常駐 herdr-core daemon 模式）
  local common_run_args
  common_run_args=(
    --security-opt=seccomp=unconfined
    --name="$container_name"
    --entrypoint /usr/local/bin/herdr-remote-entrypoint
    "${agent_home_volumes[@]}"
    "${host_env_args[@]}"
    "${opencode_volumes[@]}"
    --mount "type=tmpfs,destination=/opt/nvim-state/herdr-core"
    "${workspace_mounts[@]}"
    -v /var/run/docker.sock:/var/run/docker.sock
    -e AWS_BEARER_TOKEN_BEDROCK
    -e AZURE_OPENAI_API_KEY
    -e AZURE_COGNITIVE_SERVICES_RESOURCE_NAME
    -e NCHC_VERTEX_KEY
    -e NCHC_RAP_KEY
    -e HOST_PROJECT_PATH="$PWD"
    -e GIT_USER_NAME
    -e GIT_USER_EMAIL
    -e GIT_ACCOUNT
    -e GIT_TOKEN
    -e GH_TOKEN
    -e GITLAB_TOKEN
    -e GITLAB_HOST
    -e XDG_CONFIG_HOME=/opt
    -e XDG_STATE_HOME=/opt/nvim-state
    -e HC_SESSION=default
    -e HC_SOCKET=
    -e XDG_RUNTIME_DIR=
    -e CODING_AGENT_ZOMBIE_FIX=1
    -e CODING_AGENT_WAIT_FOR_CORE_READY=1
  )
  # 將當前主機 hostname 帶入容器（--network host 時不適用，與 hostname 互斥）
  if [[ "$host_network" != true && -n "$host_hostname" ]]; then
    common_run_args+=(--hostname "$host_hostname")
  fi

  local target_workspace=""
  if [[ "$no_default_workspace" == true ]]; then
    if (( ${#readwrite_volumes[@]} > 0 )); then
      local first_workspace_name="${readwrite_volumes[0]##*|}"
      target_workspace="/workspaces/$first_workspace_name"
    elif (( ${#readonly_volumes[@]} > 0 )); then
      local first_workspace_name="${readonly_volumes[0]##*|}"
      target_workspace="/workspaces/$first_workspace_name"
    else
      # 純遠端模式：沒有任何本地掛載，fallback 到 HOME
      if [[ "$use_host_user" == true ]]; then
        target_workspace="$host_home"
      else
        target_workspace="/root"
      fi
    fi
    common_run_args+=(
      -w "$target_workspace"
      -e WORKSPACE_FOLDER="$target_workspace"
    )
  else
    target_workspace="/workspaces/$dir_name"
    common_run_args+=(
      -v "$PWD":/workspaces/"$dir_name"
      -w "$target_workspace"
      -e WORKSPACE_FOLDER="$target_workspace"
    )
  fi

  # 啟動背景 daemon 容器
  "${docker_run_args[@]}" \
    "${common_run_args[@]}" \
    codeing-agent-devcontainer:standalone >/dev/null || return

  # 若指定多個網路，於背景啟動後依序掛接額外網路
  if (( ${#networks[@]} > 1 )); then
    local network
    for network in "${networks[@]:1}"; do
      docker network connect "$network" "$container_name" || {
        docker rm -f "$container_name" >/dev/null 2>&1 || true
        return 1
      }
    done
  fi

  # 統一 docker exec 參數（用於就緒探測與 --via 連線範例）
  local exec_args
  exec_args=()
  if [[ "$use_host_user" == true ]]; then
    exec_args+=(-u "$host_user" -e "HOME=$host_home")
  fi
  exec_args+=(
    -e XDG_CONFIG_HOME=/opt
    -e XDG_STATE_HOME=/opt/nvim-state
    -e HC_SESSION=default
    -e HC_SOCKET=
    -e XDG_RUNTIME_DIR=
  )

  # Only the entrypoint starts hc; querying hc status here can start it early.
  local ready=false
  local attempt deadline=$((SECONDS + 20))
  for (( attempt = 1; attempt <= 80 && SECONDS < deadline; attempt++ )); do
    if [[ "$(_coding_agent_docker_probe "$deadline" inspect -f '{{.State.Running}}' "$container_name" 2>/dev/null)" != "true" ]]; then
      break
    fi
    if _coding_agent_docker_probe "$deadline" exec "${exec_args[@]}" "$container_name" test -f /opt/nvim-state/herdr-core/.coding-agent-ready >/dev/null 2>&1; then
      ready=true
      break
    fi
    sleep 0.25
  done

  if [[ "$ready" != true ]]; then
    printf '%s\n' "coding-agent: container $container_name failed to become ready; rebuild an older image with make build-coding-agent" >&2
    docker logs --tail 50 "$container_name" >&2 2>&1 || true
    docker rm -f "$container_name" >/dev/null 2>&1 || true
    return 1
  fi

  # 組合 --via 連線指令（嚴格 -i 無 TTY）
  local via_tokens
  via_tokens=(docker exec -i "${exec_args[@]}" "$container_name" sh -c)
  local via_cmd=""
  local tok
  for tok in "${via_tokens[@]}"; do
    if [[ -n "$via_cmd" ]]; then
      via_cmd+=" "
    fi
    via_cmd+="$(printf '%q' "$tok")"
  done
  local via_cmd_quoted
  via_cmd_quoted="'${via_cmd//\'/\'\\\'\'}'"

  cat <<EOF
Started coding-agent daemon container: ${container_name}
Workspace:                             ${target_workspace}
User mapping:                          $(if [[ "$use_host_user" == true ]]; then printf '%s' "host user ${host_user} (${host_uid}:${host_gid})"; else printf '%s' "root"; fi)

Add to local hc / hc-tui / herdr-app via:
  hc machine add --name ${machine_name} --via ${via_cmd_quoted}

Then verify / manage:
  hc machine ls
  hc-tui
  # or initialize 6 workspace terminals:
  ./scripts/init-workspace.sh --on ${machine_name} --cwd ${target_workspace}

Stop & remove container (auto-removed by --rm):
  docker stop ${container_name}
  hc machine rm ${machine_name}
EOF
}
