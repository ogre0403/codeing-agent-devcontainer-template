nvim() {
  local image="codeing-agent-devcontainer:standalone"

  if [ -z "$(docker images -q "$image" 2>/dev/null)" ]; then
    printf 'nvim: image not found: %s (run '\''make build-coding-agent'\'' first)\n' "$image" >&2
    return 1
  fi

  local opencode_volumes=(
    -v "${CODING_AGENT_NVIM_DATA_VOLUME:-opencode_nvim_data}:/opt/nvim-data"
    -v "${CODING_AGENT_NVIM_STATE_VOLUME:-opencode_nvim_state}:/opt/nvim-state"
    -v "${CODING_AGENT_NVIM_CACHE_VOLUME:-opencode_nvim_cache}:/opt/nvim-cache"
  )

  if [ -z "${1:-}" ]; then
    local real_pwd
    real_pwd="$(pwd -P)" || return 1
    docker run --rm -it \
      --entrypoint /usr/local/bin/nvim-entrypoint \
      "${opencode_volumes[@]}" \
      -v "$real_pwd:/workspaces" \
      -w /workspaces \
      -e WORKSPACE_FOLDER=/workspaces \
      -e HOST_PROJECT_PATH="$real_pwd" \
      "$image"
    return $?
  fi

  local target="$1"
  local link_dir link_target
  local hops=0

  while [ -L "$target" ]; do
    hops=$((hops + 1))
    if [ "$hops" -gt 40 ]; then
      printf 'nvim: too many levels of symbolic links: %s\n' "$1" >&2
      return 1
    fi
    link_dir="$(cd -- "$(dirname -- "$target")" && pwd -P)" || return 1
    link_target="$(readlink -- "$target")" || return 1
    case "$link_target" in
      /*) target="$link_target" ;;
      *)  target="$link_dir/$link_target" ;;
    esac
  done

  if [ -d "$target" ]; then
    local real_dir
    real_dir="$(cd -- "$target" && pwd -P)" || return 1
    docker run --rm -it \
      --entrypoint /usr/local/bin/nvim-entrypoint \
      "${opencode_volumes[@]}" \
      -v "$real_dir:/workspaces" \
      -w /workspaces \
      -e WORKSPACE_FOLDER=/workspaces \
      -e HOST_PROJECT_PATH="$real_dir" \
      "$image"
    return $?
  fi

  local parent_dir file_name
  parent_dir="$(dirname -- "$target")"
  file_name="$(basename -- "$target")"
  if [ ! -d "$parent_dir" ]; then
    printf 'nvim: directory does not exist: %s\n' "$parent_dir" >&2
    return 1
  fi
  parent_dir="$(cd -- "$parent_dir" && pwd -P)" || return 1

  docker run --rm -it \
    --entrypoint /usr/local/bin/nvim-entrypoint \
    "${opencode_volumes[@]}" \
    -v "$parent_dir:/workspaces" \
    -w /workspaces \
    -e WORKSPACE_FOLDER=/workspaces \
    -e HOST_PROJECT_PATH="$parent_dir" \
    "$image" \
    "/workspaces/$file_name"
}
