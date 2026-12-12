coding-agent() {
  local dir_name="${PWD:t}"
  local container_name="${dir_name//[^a-zA-Z0-9_.-]/-}"
  if [[ "$container_name" != [a-zA-Z0-9]* ]]; then
    container_name="coding-agent-$container_name"
  fi
  container_name="${container_name}-$(date '+%Y-%m%d-%H%M%S')"
  local networks=()
  local readwrite_volumes=()
  local readonly_volumes=()
  # 使用 --init 注入 tini 作為 PID 1，負責回收 entrypoint 背景任務（如 initialize_rtk）產生的孤兒，避免 zombie
  local docker_run_args=(docker run --rm --init -dit)
  local host_network=false
  local no_default_workspace=false

  while (( $# > 0 )); do
    case "$1" in
      --network)
        if (( $# < 2 )) || [[ -z "$2" ]]; then
          print -u2 "coding-agent: --network requires a network name"
          return 2
        fi
        if [[ "$host_network" == true ]]; then
          print -u2 "coding-agent: --host-network and --network are mutually exclusive"
          return 2
        fi
        networks+=("$2")
        shift 2
        ;;
      --host-network)
        if (( ${#networks} > 0 )); then
          print -u2 "coding-agent: --host-network and --network are mutually exclusive"
          return 2
        fi
        host_network=true
        shift
        ;;
      --rw-volume|--ro-volume)
        if (( $# < 2 )) || [[ -z "$2" ]]; then
          print -u2 "coding-agent: $1 requires a directory path"
          return 2
        fi

        local host_path="${2:A}"
        local workspace_name="${host_path:t}"
        if [[ -z "$workspace_name" ]]; then
          print -u2 "coding-agent: $1 path must name a directory"
          return 2
        fi

        local existing_volume
        for existing_volume in "${readwrite_volumes[@]}"; do
          if [[ "${existing_volume##*|}" == "$workspace_name" ]]; then
            print -u2 "coding-agent: duplicate workspace directory name: $workspace_name"
            return 2
          fi
        done
        for existing_volume in "${readonly_volumes[@]}"; do
          if [[ "${existing_volume##*|}" == "$workspace_name" ]]; then
            print -u2 "coding-agent: duplicate workspace directory name: $workspace_name"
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
        print -u2 "coding-agent: unknown option: $1"
        return 2
        ;;
    esac
  done

  if [[ "$host_network" == true ]]; then
    docker_run_args+=(--network host)
  elif (( ${#networks} > 0 )); then
    docker_run_args+=(--network "${networks[1]}")
  fi

  local workspace_mounts=()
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
  local agent_home_volumes=()
  local host_env_args=()

  if [[ "$use_host_user" == true ]]; then
    host_uid=$(id -u)
    host_gid=$(id -g)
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
  local opencode_volumes=(
    -v "${CODING_AGENT_NVIM_DATA_VOLUME:-opencode_nvim_data}:/opt/nvim-data"
    -v "${CODING_AGENT_NVIM_STATE_VOLUME:-opencode_nvim_state}:/opt/nvim-state"
    -v "${CODING_AGENT_NVIM_CACHE_VOLUME:-opencode_nvim_cache}:/opt/nvim-cache"
  )

  # 共用 container 參數（attached / detached 皆適用）
  local common_run_args=(
    --security-opt=seccomp=unconfined
    --name="$container_name"
    "${agent_home_volumes[@]}"
    "${host_env_args[@]}"
    "${opencode_volumes[@]}"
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
    -e CODING_AGENT_ZOMBIE_FIX=1
  )

  if [[ "$no_default_workspace" == true ]]; then
    if (( ${#readwrite_volumes} > 0 )); then
      local first_workspace_name="${readwrite_volumes[1]##*|}"
      common_run_args+=(
        -w /workspaces/"$first_workspace_name"
        -e WORKSPACE_FOLDER=/workspaces/"$first_workspace_name"
      )
    elif (( ${#readonly_volumes} > 0 )); then
      local first_workspace_name="${readonly_volumes[1]##*|}"
      common_run_args+=(
        -w /workspaces/"$first_workspace_name"
        -e WORKSPACE_FOLDER=/workspaces/"$first_workspace_name"
      )
    else
      # 純遠端模式：沒有任何本地掛載，fallback 到 HOME
      local fallback_home
      if [[ "$use_host_user" == true ]]; then
        fallback_home="$host_home"
      else
        fallback_home="/root"
      fi
      common_run_args+=(
        -w "$fallback_home"
        -e WORKSPACE_FOLDER="$fallback_home"
      )
    fi
  else
    common_run_args+=(
      -v "$PWD":/workspaces/"$dir_name"
      -w /workspaces/"$dir_name"
      -e WORKSPACE_FOLDER=/workspaces/"$dir_name"
    )
  fi

  # 多網路情境：需先 detached 啟動，才能用 docker network connect 掛額外網路，
  # 再 attach。entrypoint 已加入 TTY 等待邏輯，避免 herdr 因 0x0 而直接退出。
  # --init 確保 entrypoint 背景化的 rtk 初始化任務（CODING_AGENT_ZOMBIE_FIX=1 時 daemon 化至 tini）能被正確回收，不殘留 zombie
  if (( ${#networks} > 1 )); then
    "${docker_run_args[@]}" \
      "${common_run_args[@]}" \
      codeing-agent-devcontainer:standalone || return

    local network
    for network in ${networks[2,-1]}; do
      docker network connect "$network" "$container_name" || {
        docker rm -f "$container_name" >/dev/null
        return 1
      }
    done

    # 若容器已因 herdr 啟動失敗而退出（--rm 會自動刪除），給予可讀的錯誤訊息
    if ! docker ps --format '{{.Names}}' | grep -qx "$container_name"; then
      # 容器可能已被 --rm 刪除，嘗試抓 logs 供除錯（若仍存在）
      print -u2 "coding-agent: container $container_name exited unexpectedly (herdr may have failed to start)"
      docker logs "$container_name" 2>&1 | head -n 50 >&2 || true
      docker inspect "$container_name" --format 'Status: {{.State.Status}} ExitCode: {{.State.ExitCode}}' 2>&1 >&2 || true
      return 1
    fi

    docker attach "$container_name"
  else
    # 單一網路 / 無網路 / host-network：直接以 attached 模式啟動，避免
    # `docker run -dit` + `docker attach` 的 TTY size race（0x0 導致 herdr 退出）。
    # 當 CODING_AGENT_AS_HOST_USER=false 時，entrypoint 會立即啟動 herdr，
    # 此時尚未 attach，TTY 為 0x0；改用 -it 可在啟動當下就拿到正確尺寸。
    # --init 同上用於 zombie 回收
    local attached_run_args=(docker run --rm --init -it)
    if [[ "$host_network" == true ]]; then
      attached_run_args+=(--network host)
    elif (( ${#networks} > 0 )); then
      attached_run_args+=(--network "${networks[1]}")
    fi
    "${attached_run_args[@]}" \
      "${common_run_args[@]}" \
      codeing-agent-devcontainer:standalone
  fi
}
