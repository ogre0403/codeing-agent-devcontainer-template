#!/bin/sh

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
start_marker="# >>> codeing-agent-devcontainer: coding-agent >>>"
end_marker="# <<< codeing-agent-devcontainer: coding-agent <<<"

shell_choice=""
target_override=""

usage() {
  printf 'Usage: %s [--shell bash|zsh|auto] [--file SHELL_RC]\n' "$0"
  printf '\nInstall or update the repository shell helpers in a shell rc file.\n'
  printf '\nOptions:\n'
  printf '  --shell bash|zsh|auto   Select shell type (default: auto-detect).\n'
  printf '                          bash -> $HOME/.bashrc\n'
  printf '                          zsh  -> ${ZDOTDIR:-$HOME}/.zshrc\n'
  printf '                          auto triggers auto-detection.\n'
  printf '  --file PATH             Override target file path (orthogonal to --shell).\n'
  printf '  -h, --help              Show this help and exit.\n'
  printf '\nEnvironment:\n'
  printf '  CODING_AGENT_SHELL=bash|zsh  Explicit shell selection (lowest priority).\n'
  printf '                             --shell overrides this variable.\n'
  printf '                             auto is not a valid value for this variable.\n'
}

detect_shell() {
  _detect_pid="${PPID:-}"
  if [ -z "$_detect_pid" ]; then
    _detect_pid="$(ps -o ppid= -p "$$" 2>/dev/null | tr -d '[:space:]' || true)"
  fi
  _detect_count=0
  while [ -n "$_detect_pid" ] && [ "$_detect_pid" != "0" ] && [ "$_detect_count" -lt 3 ]; do
    _detect_comm="$(ps -o comm= -p "$_detect_pid" 2>/dev/null | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]' || true)"
    case "$_detect_comm" in
      *bash*) printf '%s' "bash"; return 0 ;;
      *zsh*) printf '%s' "zsh"; return 0 ;;
    esac
    _detect_ppid="$(ps -o ppid= -p "$_detect_pid" 2>/dev/null | tr -d '[:space:]' || true)"
    if [ -z "$_detect_ppid" ] || [ "$_detect_ppid" = "$_detect_pid" ]; then
      break
    fi
    _detect_pid="$_detect_ppid"
    _detect_count=$((_detect_count + 1))
  done
  if [ -n "${SHELL:-}" ]; then
    _detect_shell_base="$(basename -- "$SHELL" 2>/dev/null || printf '%s' "$SHELL")"
    _detect_shell_base="$(printf '%s' "$_detect_shell_base" | tr '[:upper:]' '[:lower:]')"
    case "$_detect_shell_base" in
      *bash*) printf '%s' "bash"; return 0 ;;
      *zsh*) printf '%s' "zsh"; return 0 ;;
    esac
  fi
  return 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --shell)
      [ "$#" -ge 2 ] || { printf '%s\n' '--shell requires a value (bash|zsh|auto)' >&2; exit 2; }
      shell_choice="$2"
      case "$shell_choice" in
        bash|zsh|auto) ;;
        *)
          printf 'install-coding-agent.sh: invalid --shell value: %s (expected bash|zsh|auto)\n' "$shell_choice" >&2
          usage >&2
          exit 2
          ;;
      esac
      shift 2
      ;;
    --file)
      [ "$#" -ge 2 ] || { printf '%s\n' '--file requires a path' >&2; exit 2; }
      target_override="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown option: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

# Determine effective shell
effective_shell=""

if [ -n "$shell_choice" ]; then
  case "$shell_choice" in
    bash|zsh)
      effective_shell="$shell_choice"
      ;;
    auto)
      detected_shell="$(detect_shell || true)"
      if [ -z "$detected_shell" ]; then
        printf '%s\n' 'Unable to detect shell. Please specify --shell bash|zsh' >&2
        exit 1
      fi
      effective_shell="$detected_shell"
      ;;
  esac
elif [ -n "${CODING_AGENT_SHELL:-}" ]; then
  case "$CODING_AGENT_SHELL" in
    bash|zsh)
      effective_shell="$CODING_AGENT_SHELL"
      ;;
    *)
      printf 'install-coding-agent.sh: invalid CODING_AGENT_SHELL value: %s (expected bash|zsh)\n' "$CODING_AGENT_SHELL" >&2
      usage >&2
      exit 2
      ;;
  esac
else
  detected_shell="$(detect_shell || true)"
  if [ -z "$detected_shell" ]; then
    printf '%s\n' 'Unable to detect shell. Please specify --shell bash|zsh' >&2
    exit 1
  fi
  effective_shell="$detected_shell"
fi

# Determine target
target=""
if [ -n "$target_override" ]; then
  target="$target_override"
else
  case "$effective_shell" in
    bash) target="$HOME/.bashrc" ;;
    zsh) target="${ZDOTDIR:-$HOME}/.zshrc" ;;
  esac
fi

# Determine source files
if [ "$effective_shell" = "bash" ]; then
  set -- "$script_dir/devcontainer-aliases.bash" "$script_dir/coding-agent.bash"
else
  set -- "$script_dir/devcontainer-aliases.zsh" "$script_dir/coding-agent.zsh"
fi

for source_file in "$@"; do
  [ -f "$source_file" ] || { printf 'Source file not found: %s\n' "$source_file" >&2; exit 1; }
done

output_file=$(mktemp "${TMPDIR:-/tmp}/coding-agent-rc.XXXXXX")
trap 'rm -f "$output_file"' EXIT HUP INT TERM

target_dir=$(dirname -- "$target")
mkdir -p "$target_dir"

if [ -f "$target" ]; then
  awk -v start="$start_marker" -v end="$end_marker" '
    $0 == start { skipping=1; found=1; next }
    skipping && $0 == end { skipping=0; next }
    !skipping { print }
  ' "$target" > "$output_file"
else
  : > "$output_file"
fi

{
  printf '\n%s\n' "$start_marker"
  for source_file in "$@"; do
    cat "$source_file"
    printf '\n'
  done
  printf '%s\n' "$end_marker"
} >> "$output_file"

if [ -L "$target" ]; then
  # Write through the symlink so the link itself is preserved.
  cat "$output_file" > "$target"
else
  mv "$output_file" "$target"
fi
printf 'Installed coding-agent() [%s] in %s\n' "$effective_shell" "$target"
printf 'Run: source %s\n' "$target"
