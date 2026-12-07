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
  local docker_run_args=(docker run --rm -dit)
  local host_network=false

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

  "${docker_run_args[@]}" \
    --security-opt=seccomp=unconfined \
    --name="$container_name" \
    -v vscocde-golang-devcontainer:/root/go \
    -v opencode_setting:/root/.local \
    -v claude_setting:/root/.claude_setting \
    -v codex_setting:/root/.codex \
    -v agent_setting:/root/.agents \
    -v opencode_config:/root/.config/opencode \
    -v "$PWD":/workspaces/"$dir_name" \
    "${workspace_mounts[@]}" \
    --mount "type=bind,source=$HOME/.ssh/,target=/root/.ssh,readonly=true" \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -w /workspaces/"$dir_name" \
    -e WORKSPACE_FOLDER=/workspaces/"$dir_name" \
    -e AWS_BEARER_TOKEN_BEDROCK \
    -e AZURE_OPENAI_API_KEY \
    -e AZURE_COGNITIVE_SERVICES_RESOURCE_NAME \
    -e NCHC_VERTEX_KEY \
    -e NCHC_RAP_KEY \
    -e HOST_PROJECT_PATH="$PWD" \
    -e GIT_USER_NAME \
    -e GIT_USER_EMAIL \
    -e GIT_ACCOUNT \
    -e GIT_TOKEN \
    codeing-agent-devcontainer:standalone || return

  if (( ${#networks} > 1 )); then
    local network
    for network in "${networks[2,-1]}"; do
      docker network connect "$network" "$container_name" || {
        docker rm -f "$container_name" >/dev/null
        return 1
      }
    done
  fi

  docker attach "$container_name"
}
