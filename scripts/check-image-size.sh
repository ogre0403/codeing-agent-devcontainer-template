#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BAKE_FILE="${BAKE_FILE:-${ROOT_DIR}/docker-bake.hcl}"
IMAGE="${IMAGE:-}"

if ! command -v docker >/dev/null 2>&1; then
  echo "check-image-size: docker is required" >&2
  exit 1
fi

read_bake_var() {
  local name="$1"
  awk -v name="$name" '
    $1 == "variable" && $2 == "\"" name "\"" { found = 1; next }
    found && $1 == "default" {
      value = $0
      sub(/^[^=]*=[[:space:]]*/, "", value)
      gsub(/^"|"$/, "", value)
      print value
      exit
    }
    found && $1 == "}" { exit }
  ' "$BAKE_FILE"
}

if [ -z "$IMAGE" ]; then
  IMAGE="$(read_bake_var CODING_AGENT_IMAGE)"
fi

LIMIT="$(read_bake_var IMAGE_SIZE_LIMIT_BYTES)"
if [ -z "$LIMIT" ]; then
  echo "check-image-size: IMAGE_SIZE_LIMIT_BYTES is missing from ${BAKE_FILE}" >&2
  exit 1
fi
if ! [[ "$LIMIT" =~ ^[0-9]+$ ]]; then
  echo "check-image-size: invalid IMAGE_SIZE_LIMIT_BYTES: ${LIMIT}" >&2
  exit 1
fi

if ! SIZE="$(docker image inspect --format '{{.Size}}' "$IMAGE" 2>/dev/null)"; then
  echo "check-image-size: image not found: ${IMAGE}" >&2
  echo "Build it first with: make build-coding-agent" >&2
  exit 1
fi

if ! [[ "$SIZE" =~ ^[0-9]+$ ]]; then
  echo "check-image-size: could not read image size for ${IMAGE}: ${SIZE}" >&2
  exit 1
fi

SIZE_GIB="$(awk -v size="$SIZE" 'BEGIN { printf "%.2f", size / (1024 * 1024 * 1024) }')"
LIMIT_GIB="$(awk -v size="$LIMIT" 'BEGIN { printf "%.2f", size / (1024 * 1024 * 1024) }')"

echo "image:  ${IMAGE}"
echo "size:   ${SIZE} bytes (${SIZE_GIB} GiB)"
echo "budget: ${LIMIT} bytes (${LIMIT_GIB} GiB)"

if [ "$SIZE" -gt "$LIMIT" ]; then
  echo "check-image-size: FAILED: image exceeds the ${LIMIT_GIB} GiB budget" >&2
  exit 1
fi

echo "check-image-size: OK"
