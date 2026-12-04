#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

fail=0

if grep -nE '@latest|refs/heads/(main|master)|github\.com/[^/]+/[^/]+/(archive/refs/heads/)?(main|master)' \
    agent/Dockerfile docker-bake.hcl; then
  echo "check-pinned-versions: floating tag or branch found" >&2
  fail=1
fi

if grep -nE '^ARG (NODE_BASE|RUST_[A-Z_]+|[A-Z_]+_VERSION|[A-Z_]+_REF)=' agent/Dockerfile; then
  echo "check-pinned-versions: version ARG has a Dockerfile default; define it in docker-bake.hcl" >&2
  fail=1
fi

if grep -nE 'GIT_USER_NAME|GIT_USER_EMAIL|GO_VERSION' Makefile; then
  echo "check-pinned-versions: Makefile must not carry build identity or version defaults" >&2
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "check-pinned-versions: OK"
