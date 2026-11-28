#!/bin/sh

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
target="${ZDOTDIR:-$HOME}/.zshrc"
start_marker="# >>> codeing-agent-devcontainer: nvim >>>"
end_marker="# <<< codeing-agent-devcontainer: nvim <<<"

usage() {
  printf 'Usage: %s [--file SHELL_RC]\n' "$0"
  printf '\nInstall or update the containerized nvim() shell helper in a zsh rc file.\n'
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --file)
      [ "$#" -ge 2 ] || { printf '%s\n' '--file requires a path' >&2; exit 2; }
      target=$2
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

output_file=$(mktemp "${TMPDIR:-/tmp}/nvim-rc.XXXXXX")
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
  source_file="$script_dir/nvim.zsh"
  [ -f "$source_file" ] || { printf 'Source file not found: %s\n' "$source_file" >&2; exit 1; }
  cat "$source_file"
  printf '\n%s\n' "$end_marker"
} >> "$output_file"

if [ -L "$target" ]; then
  # Write through the symlink so the link itself is preserved.
  cat "$output_file" > "$target"
else
  mv "$output_file" "$target"
fi
printf 'Installed nvim() in %s\n' "$target"
printf 'Run: source %s\n' "$target"
