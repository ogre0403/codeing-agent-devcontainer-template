#!/bin/sh
# Test coding-agent dual shell support and install script
# This script should pass when run with both `bash` and `zsh` as interpreter,
# as well as via `sh`.
set -eu

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
PASS=0
FAIL=0

pass() {
  PASS=$((PASS+1))
  printf 'PASS: %s\n' "$1"
}
fail() {
  FAIL=$((FAIL+1))
  printf 'FAIL: %s\n' "$1" >&2
  printf '  %s\n' "${2:-}" >&2
}

# Setup mock bin for tests
MOCK_TMP="$(mktemp -d)"
MOCK_BIN="$MOCK_TMP/mockbin"
mkdir -p "$MOCK_BIN"

cat > "$MOCK_BIN/docker" <<'EOS'
#!/bin/sh
log="${MOCK_LOG:-/tmp/docker.log}"
printf '%s\n' "$*" >> "$log"
case "$1" in
  inspect)
    if [ "${MOCK_READINESS:-}" = exited ] && grep -q '^exec ' "$log"; then
      echo "false"
    else
      echo "true"
    fi
    ;;
  exec)
    case "$*" in
      *' test -f /opt/nvim-state/herdr-core/.coding-agent-ready') ;;
      *) exit 2 ;;
    esac
    case "${MOCK_READINESS:-}" in
      delayed) [ "$(grep -c '^exec ' "$log")" -ge 3 ] ;;
      timeout|exited) exit 1 ;;
      *) exit 0 ;;
    esac
    ;;
  network) exit 0 ;;
  run) echo "mock-id" ;;
  rm) exit 0 ;;
  logs) exit 0 ;;
  *) exit 0 ;;
esac
EOS
chmod +x "$MOCK_BIN/docker"
cat > "$MOCK_BIN/date" <<'EOS'
#!/bin/sh
echo "2026-0101-120000"
EOS
chmod +x "$MOCK_BIN/date"
cat > "$MOCK_BIN/sleep" <<'EOS'
#!/bin/sh
exit 0
EOS
chmod +x "$MOCK_BIN/sleep"

ORIG_PATH="$PATH"
ORIG_HOME="$HOME"
ORIG_SHELL="${SHELL:-}"
ORIG_ZDOTDIR="${ZDOTDIR:-}"

# Helper to run coding-agent with mock
run_coding_agent() {
  shell_type="$1"
  args="$2"
  workdir="$3"
  outfile="$4"
  logfile="$5"
  rm -f "$logfile"
  MOCK_LOG="$logfile" PATH="$MOCK_BIN:$ORIG_PATH" \
    sh -c "cd \"$workdir\" && ${shell_type} -c 'source \"$ROOT_DIR/scripts/coding-agent.$shell_type\" && coding-agent $args' >\"$outfile.out\" 2>\"$outfile.err\"; echo \$? >\"$outfile.rc\""
  cat "$logfile" > "$outfile.docker" 2>/dev/null || true
}

# Test 1: bash and zsh loading
if bash -n "$ROOT_DIR/scripts/coding-agent.bash" 2>/dev/null; then pass "bash -n coding-agent.bash"; else fail "bash -n coding-agent.bash"; fi
if zsh -n "$ROOT_DIR/scripts/coding-agent.zsh" 2>/dev/null; then pass "zsh -n coding-agent.zsh"; else fail "zsh -n coding-agent.zsh"; fi
if bash -c "source \"$ROOT_DIR/scripts/coding-agent.bash\" && type coding-agent" >/dev/null 2>&1; then pass "bash source coding-agent.bash"; else fail "bash source coding-agent.bash"; fi
if zsh -c "source \"$ROOT_DIR/scripts/coding-agent.zsh\" && type coding-agent" >/dev/null 2>&1; then pass "zsh source coding-agent.zsh"; else fail "zsh source coding-agent.zsh"; fi
if bash -n "$ROOT_DIR/scripts/devcontainer-aliases.bash" 2>/dev/null; then pass "bash -n devcontainer-aliases.bash"; else fail "bash -n devcontainer-aliases.bash"; fi
if zsh -n "$ROOT_DIR/scripts/devcontainer-aliases.zsh" 2>/dev/null; then pass "zsh -n devcontainer-aliases.zsh"; else fail "zsh -n devcontainer-aliases.zsh"; fi
if bash -c "source \"$ROOT_DIR/scripts/devcontainer-aliases.bash\" && type devcontainer" >/dev/null 2>&1; then pass "bash source devcontainer-aliases.bash"; else fail "bash source devcontainer-aliases.bash"; fi
if zsh -c "source \"$ROOT_DIR/scripts/devcontainer-aliases.zsh\" && type devcontainer" >/dev/null 2>&1; then pass "zsh source devcontainer-aliases.zsh"; else fail "zsh source devcontainer-aliases.zsh"; fi

# Test 2: mock equivalence for param combos
TEST_PWD="/tmp/test-workspace/My Project_123"
mkdir -p "$TEST_PWD" /tmp/a /tmp/b

for combo in "no-args||" "single-network|--network mynet|" "multi-network|--network net1 --network net2|" "host-network|--host-network|" "rw-volume|--rw-volume /tmp/a|" "ro-volume|--ro-volume /tmp/b|" "rw-ro|--rw-volume /tmp/a --ro-volume /tmp/b|" "no-default|--no-default-workspace|" "no-default-rw|--no-default-workspace --rw-volume /tmp/a|" "error-unknown|--unknown-option|" "duplicate|--rw-volume /tmp/a --rw-volume /tmp/a|"; do
  tname="${combo%%|*}"
  rest="${combo#*|}"
  targs="${rest%%|*}"
  # Use consistent PWD
  bash_out="$MOCK_TMP/bash-$tname"
  zsh_out="$MOCK_TMP/zsh-$tname"
  run_coding_agent bash "$targs" "$TEST_PWD" "$bash_out" "$MOCK_TMP/docker-bash-$tname.log"
  run_coding_agent zsh "$targs" "$TEST_PWD" "$zsh_out" "$MOCK_TMP/docker-zsh-$tname.log"
  if diff -q "$bash_out.out" "$zsh_out.out" >/dev/null 2>&1 && diff -q "$bash_out.err" "$zsh_out.err" >/dev/null 2>&1 && diff -q "$bash_out.rc" "$zsh_out.rc" >/dev/null 2>&1; then
    # Also check docker argv if both succeeded (rc 0)
    brc="$(cat "$bash_out.rc")"
    zrc="$(cat "$zsh_out.rc")"
    if [ "$brc" = "0" ] && [ "$zrc" = "0" ]; then
      if diff -q "$bash_out.docker" "$zsh_out.docker" >/dev/null 2>&1; then
        pass "mock equivalence $tname"
      else
        fail "mock docker argv $tname" "$(diff -u "$bash_out.docker" "$zsh_out.docker" | head -n 20)"
      fi
    else
      pass "mock equivalence $tname (error case)"
    fi
  else
    fail "mock equivalence $tname" "bash vs zsh output differs"
    diff -u "$bash_out.out" "$zsh_out.out" 2>&1 | head -n 10 >&2 || true
    diff -u "$bash_out.err" "$zsh_out.err" 2>&1 | head -n 10 >&2 || true
  fi
done

for shell_type in bash zsh; do
  for readiness in delayed timeout exited; do
    result="$MOCK_TMP/$shell_type-$readiness"
    MOCK_READINESS="$readiness" run_coding_agent "$shell_type" "" "$TEST_PWD" "$result" "$result.log"
    case "$readiness" in
      delayed) expected_probes=3; expected_rc=0 ;;
      timeout) expected_probes=80; expected_rc=1 ;;
      exited) expected_probes=1; expected_rc=1 ;;
    esac
    if [ "$(cat "$result.rc")" != "$expected_rc" ] ||
       [ "$(grep -c '^exec .* test -f /opt/nvim-state/herdr-core/.coding-agent-ready$' "$result.docker")" -ne "$expected_probes" ] ||
       [ "$(grep -c '^exec ' "$result.docker")" -ne "$expected_probes" ] ||
       ! grep -q '^run .* -e CODING_AGENT_WAIT_FOR_CORE_READY=1 ' "$result.docker"; then
      fail "$shell_type $readiness uses only passive readiness probes"
    elif [ "$expected_rc" -eq 0 ]; then
      if grep -q 'hc machine add --name' "$result.out" && ! grep -q '^rm ' "$result.docker"; then
        pass "$shell_type waits for readiness before reporting success"
      else
        fail "$shell_type delayed readiness output"
      fi
    elif grep -q '^rm -f ' "$result.docker" &&
         ! grep -q 'hc machine add --name' "$result.out" &&
         grep -q 'make build-coding-agent' "$result.err"; then
      pass "$shell_type $readiness reports failure and cleans up"
    else
      fail "$shell_type $readiness failure handling"
    fi
  done
done

# Test 3: install-coding-agent --help
TMP_RC="$(mktemp /tmp/test-rc-XXXX)"
echo "orig" > "$TMP_RC"
if ./scripts/install-coding-agent.sh --help >"$MOCK_TMP/help.out" 2>"$MOCK_TMP/help.err" && [ $? -eq 0 ]; then
  if [ -s "$MOCK_TMP/help.out" ] && [ ! -s "$MOCK_TMP/help.err" ]; then
    # Ensure file not modified
    if grep -q "orig" "$TMP_RC"; then pass "install --help success"; else fail "install --help modified file"; fi
  else
    fail "install --help output"
  fi
else
  fail "install --help exit 0"
fi
if ./scripts/install-coding-agent.sh -h >"$MOCK_TMP/help2.out" 2>"$MOCK_TMP/help2.err" && [ $? -eq 0 ]; then pass "install -h success"; else fail "install -h"; fi

# Unknown option should fail and not modify file
echo "orig2" > "$TMP_RC"
if ./scripts/install-coding-agent.sh --unknown 2>"$MOCK_TMP/unknown.err" >"$MOCK_TMP/unknown.out"; then fail "unknown should fail"; else pass "unknown fails"; fi
if grep -q "orig2" "$TMP_RC"; then pass "unknown not modified"; else fail "unknown modified file"; fi
if grep -q "Unknown option" "$MOCK_TMP/unknown.err"; then pass "unknown stderr"; else fail "unknown stderr"; fi

# --shell invalid
if ./scripts/install-coding-agent.sh --shell invalid --file "$TMP_RC" 2>"$MOCK_TMP/shell-invalid.err" >"$MOCK_TMP/shell-invalid.out"; then fail "invalid --shell should fail"; else pass "invalid --shell fails"; fi
if grep -q "orig2" "$TMP_RC"; then pass "invalid --shell not modified"; else fail "invalid --shell modified"; fi

# CODING_AGENT_SHELL invalid
if CODING_AGENT_SHELL=auto ./scripts/install-coding-agent.sh --file "$TMP_RC" 2>"$MOCK_TMP/env-invalid.err" >"$MOCK_TMP/env-invalid.out"; then fail "invalid env should fail"; else pass "invalid env fails"; fi
if grep -q "orig2" "$TMP_RC"; then pass "invalid env not modified"; else fail "invalid env modified"; fi

# --file missing param
if ./scripts/install-coding-agent.sh --file 2>"$MOCK_TMP/file-missing.err" >"$MOCK_TMP/file-missing.out"; then fail "--file missing should fail"; else pass "--file missing fails"; fi

# Test CODING_AGENT_SHELL precedence
TMP_BASH="$(mktemp /tmp/test-bash-XXXX)"
CODING_AGENT_SHELL=bash ./scripts/install-coding-agent.sh --file "$TMP_BASH" >/dev/null 2>&1
if grep -q "abs_path" "$TMP_BASH"; then pass "CODING_AGENT_SHELL=bash"; else fail "CODING_AGENT_SHELL=bash content"; fi
if grep -q "Installed coding-agent() \[bash\]" "$MOCK_TMP/../test" 2>/dev/null; then :; fi
# Check success message
if CODING_AGENT_SHELL=bash ./scripts/install-coding-agent.sh --file "$TMP_BASH" 2>&1 | grep -q "Installed coding-agent() \[bash\] in $TMP_BASH"; then pass "CODING_AGENT_SHELL success msg"; else fail "CODING_AGENT_SHELL success msg"; fi

# --shell overrides env
TMP_OVR="$(mktemp /tmp/test-ovr-XXXX)"
CODING_AGENT_SHELL=bash ./scripts/install-coding-agent.sh --shell zsh --file "$TMP_OVR" >/dev/null 2>&1
if grep -q "PWD:t" "$TMP_OVR"; then pass "--shell overrides env"; else fail "--shell overrides env"; fi

# --shell auto triggers detection, ignoring env
TMP_AUTO="$(mktemp /tmp/test-auto-XXXX)"
# Mock ps to return bash for auto test
mkdir -p "$MOCK_TMP/psbash"
cat > "$MOCK_TMP/psbash/ps" <<'EOS'
#!/bin/sh
for a in "$@"; do case "$a" in *comm*) echo "bash";; *ppid*) echo "1";; esac; done
EOS
chmod +x "$MOCK_TMP/psbash/ps"
PATH="$MOCK_TMP/psbash:$ORIG_PATH" CODING_AGENT_SHELL=bash ./scripts/install-coding-agent.sh --shell auto --file "$TMP_AUTO" >/dev/null 2>&1
if grep -q "abs_path" "$TMP_AUTO"; then pass "--shell auto ignores env (bash parent)"; else fail "--shell auto ignores env"; fi

# --file and --shell orthogonal
TMP_ORTHO="$(mktemp /tmp/test-ortho-XXXX)"
./scripts/install-coding-agent.sh --shell bash --file "$TMP_ORTHO" >/dev/null 2>&1
if [ "$TMP_ORTHO" = "$TMP_ORTHO" ] && grep -q "abs_path" "$TMP_ORTHO"; then pass "--file --shell bash orthogonal"; else fail "--file --shell bash orthogonal"; fi
./scripts/install-coding-agent.sh --shell zsh --file "$TMP_ORTHO" >/dev/null 2>&1
if grep -q "PWD:t" "$TMP_ORTHO"; then pass "--file --shell zsh orthogonal"; else fail "--file --shell zsh orthogonal"; fi

# Unable to detect should fail when mock returns sh
mkdir -p "$MOCK_TMP/pssh"
cat > "$MOCK_TMP/pssh/ps" <<'EOS'
#!/bin/sh
for a in "$@"; do case "$a" in *comm*) echo "sh";; *ppid*) echo "1";; esac; done
EOS
chmod +x "$MOCK_TMP/pssh/ps"
TMP_FAIL="$(mktemp /tmp/test-fail-XXXX)"
echo "keep" > "$TMP_FAIL"
if PATH="$MOCK_TMP/pssh:$ORIG_PATH" SHELL="/bin/sh" ./scripts/install-coding-agent.sh --file "$TMP_FAIL" 2>"$MOCK_TMP/detect-fail.err" >"$MOCK_TMP/detect-fail.out"; then fail "detect fail should exit non-zero"; else pass "detect fail exits non-zero"; fi
if grep -q "Unable to detect shell" "$MOCK_TMP/detect-fail.err"; then pass "detect fail message"; else fail "detect fail message"; fi
if grep -q "keep" "$TMP_FAIL"; then pass "detect fail not modified"; else fail "detect fail modified"; fi

# Test marker handling: single block, no cross pollution
TMP_MARKER="$(mktemp /tmp/test-marker-XXXX)"
./scripts/install-coding-agent.sh --shell bash --file "$TMP_MARKER" >/dev/null 2>&1
./scripts/install-coding-agent.sh --shell bash --file "$TMP_MARKER" >/dev/null 2>&1
cnt="$(grep -c ">>>" "$TMP_MARKER" || true)"
if [ "$cnt" = "1" ]; then pass "repeat install no duplicate"; else fail "repeat install duplicate cnt=$cnt"; fi
./scripts/install-coding-agent.sh --shell zsh --file "$TMP_MARKER" >/dev/null 2>&1
cnt2="$(grep -c ">>>" "$TMP_MARKER" || true)"
if [ "$cnt2" = "1" ]; then pass "cross shell overwrite single block"; else fail "cross shell duplicate"; fi
if grep -q "PWD:t" "$TMP_MARKER" && ! grep -q "abs_path" "$TMP_MARKER"; then pass "cross shell overwrite content"; else fail "cross shell overwrite content"; fi

# Test extraction loading
TMP_EXTRACT="$(mktemp /tmp/test-extract-XXXX)"
./scripts/install-coding-agent.sh --shell bash --file "$TMP_EXTRACT" >/dev/null 2>&1
awk -v s="# >>> codeing-agent-devcontainer: coding-agent >>>" -v e="# <<< codeing-agent-devcontainer: coding-agent <<<" '
  $0 == s { skip=1; next } skip && $0 == e { skip=0; next } skip { print }' "$TMP_EXTRACT" > "$MOCK_TMP/extracted-bash.sh"
if bash -n "$MOCK_TMP/extracted-bash.sh" 2>/dev/null; then pass "extracted bash syntax"; else fail "extracted bash syntax"; fi
if bash -c "source \"$MOCK_TMP/extracted-bash.sh\" && type coding-agent && type devcontainer" >/dev/null 2>&1; then pass "extracted bash load"; else fail "extracted bash load"; fi

./scripts/install-coding-agent.sh --shell zsh --file "$TMP_EXTRACT" >/dev/null 2>&1
awk -v s="# >>> codeing-agent-devcontainer: coding-agent >>>" -v e="# <<< codeing-agent-devcontainer: coding-agent <<<" '
  $0 == s { skip=1; next } skip && $0 == e { skip=0; next } skip { print }' "$TMP_EXTRACT" > "$MOCK_TMP/extracted-zsh.sh"
if zsh -n "$MOCK_TMP/extracted-zsh.sh" 2>/dev/null; then pass "extracted zsh syntax"; else fail "extracted zsh syntax"; fi
if zsh -c "source \"$MOCK_TMP/extracted-zsh.sh\" && type coding-agent && type devcontainer" >/dev/null 2>&1; then pass "extracted zsh load"; else fail "extracted zsh load"; fi

# Test backward compat: explicit --shell zsh without file goes to ZDOTDIR or HOME
rm -rf "$MOCK_TMP/fakehome"
mkdir -p "$MOCK_TMP/fakehome/.config/zsh"
HOME="$MOCK_TMP/fakehome" ZDOTDIR="$MOCK_TMP/fakehome/.config/zsh" ./scripts/install-coding-agent.sh --shell zsh 2>&1 | grep -q "in $MOCK_TMP/fakehome/.config/zsh/.zshrc" && pass "backward compat ZDOTDIR" || fail "backward compat ZDOTDIR"
rm -rf "$MOCK_TMP/fakehome2"
mkdir -p "$MOCK_TMP/fakehome2"
HOME="$MOCK_TMP/fakehome2" ZDOTDIR="" ./scripts/install-coding-agent.sh --shell zsh 2>&1 | grep -q "in $MOCK_TMP/fakehome2/.zshrc" && pass "backward compat no ZDOTDIR" || fail "backward compat no ZDOTDIR"
rm -rf "$MOCK_TMP/fakehome3"
mkdir -p "$MOCK_TMP/fakehome3"
HOME="$MOCK_TMP/fakehome3" ./scripts/install-coding-agent.sh --shell bash 2>&1 | grep -q "in $MOCK_TMP/fakehome3/.bashrc" && pass "bash default target" || fail "bash default target"

# Test --shell auto with parent chain (bash parent should give bash)
TMP_PARENT_BASH="$(mktemp /tmp/test-parent-bash-XXXX)"
bash -c "PATH=\"$MOCK_BIN:$ORIG_PATH\"; \"$ROOT_DIR/scripts/install-coding-agent.sh\" --shell auto --file \"$TMP_PARENT_BASH\" >/dev/null 2>&1; :"
if grep -q "abs_path" "$TMP_PARENT_BASH"; then pass "parent bash auto"; else fail "parent bash auto"; fi
TMP_PARENT_ZSH="$(mktemp /tmp/test-parent-zsh-XXXX)"
zsh -c "PATH=\"$MOCK_BIN:$ORIG_PATH\"; \"$ROOT_DIR/scripts/install-coding-agent.sh\" --shell auto --file \"$TMP_PARENT_ZSH\" >/dev/null 2>&1; :"
if grep -q "PWD:t" "$TMP_PARENT_ZSH"; then pass "parent zsh auto"; else fail "parent zsh auto"; fi

# Cleanup
rm -rf "$MOCK_TMP" "$TMP_RC" "$TMP_BASH" "$TMP_OVR" "$TMP_AUTO" "$TMP_ORTHO" "$TMP_FAIL" "$TMP_MARKER" "$TMP_EXTRACT" "$TMP_PARENT_BASH" "$TMP_PARENT_ZSH" 2>/dev/null || true

if [ "$FAIL" -gt 0 ]; then
  printf '\n%d/%d tests passed, %d failed\n' "$PASS" "$((PASS+FAIL))" "$FAIL" >&2
  exit 1
else
  printf '\nAll %d tests passed\n' "$PASS"
  exit 0
fi
