#!/bin/bash
# Standalone test for ocs-live-netcfg and gl-live-netcfg CMD execution
# Verifies that CMD="LC_ALL=C ip ..." is executed via eval so that LC_ALL=C
# is properly parsed as an environment assignment rather than a command name.

set -e

echo "=== Running ocs-live-netcfg CMD Execution Tests ==="

TMP_DIR="$(mktemp -d /tmp/test-netcfg-cmd.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

MOCK_BIN="$TMP_DIR/bin"
mkdir -p "$MOCK_BIN"
MOCK_LOG="$TMP_DIR/ip.log"

# Create a mock ip command to record invocations and LC_ALL environment
cat <<'EOF' > "$MOCK_BIN/ip"
#!/bin/bash
echo "LC_ALL=$LC_ALL args: $@" >> "$IP_LOG_FILE"
EOF
chmod +x "$MOCK_BIN/ip"

# Test 1: Verify static analysis of sbin/ocs-live-netcfg and gl-live-netcfg
echo "Verifying static analysis for eval \$CMD in scripts..."

for script in sbin/ocs-live-netcfg setup/files/gparted/usr/sbin/gl-live-netcfg; do
  if [ ! -f "$script" ]; then
    echo "FAIL: $script not found!"
    exit 1
  fi

  # Check that no bare $CMD lines exist immediately following CMD="LC_ALL=C ip..."
  if grep -n -A 2 'CMD="LC_ALL=C ip' "$script" | grep -E -q '^[0-9]+-[[:space:]]*\$CMD[[:space:]]*$'; then
    echo "FAIL: $script contains bare '\$CMD' after 'CMD=\"LC_ALL=C ip...' instead of 'eval \$CMD'!"
    exit 1
  fi

  # Check that eval $CMD is used
  eval_count=$(grep -c 'eval \$CMD' "$script" || true)
  if [ "$eval_count" -lt 3 ]; then
    echo "FAIL: Expected at least 3 occurrences of 'eval \$CMD' in $script, found $eval_count"
    exit 1
  fi
done
echo "PASS: Static analysis verified all CMD invocations use eval."

# Test 2: Execution verification with mock ip
echo "Verifying execution of CMD block from sbin/ocs-live-netcfg..."

run_netcfg_cmd_block() {
  local script_file="$1"
  local log_file="$TMP_DIR/run.log"
  export IP_LOG_FILE="$TMP_DIR/mock_ip.log"
  rm -f "$IP_LOG_FILE" "$log_file"

  # Extract the block where CMD is set and executed
  local snippet
  snippet=$(sed -n '/CMD="LC_ALL=C ip addr add/,/eval \$CMD/p' "$script_file")
  
  PATH="$MOCK_BIN:$PATH" IP="192.168.1.100" NM="255.255.255.0" DV="eth0" bash -c "$snippet" >"$log_file" 2>&1 || {
    echo "FAIL: Execution failed for $script_file snippet!"
    cat "$log_file"
    exit 1
  }

  # Ensure no "LC_ALL=C: command not found" appears in output
  if grep -q "command not found" "$log_file"; then
    echo "FAIL: 'command not found' detected in output:"
    cat "$log_file"
    exit 1
  fi

  # Verify mock ip was invoked with LC_ALL=C
  if ! grep -q "LC_ALL=C args: addr add 192.168.1.100/255.255.255.0 dev eth0" "$IP_LOG_FILE"; then
    echo "FAIL: Mock ip was not executed with expected arguments and LC_ALL=C!"
    cat "$IP_LOG_FILE"
    exit 1
  fi
}

run_netcfg_cmd_block "sbin/ocs-live-netcfg"
run_netcfg_cmd_block "setup/files/gparted/usr/sbin/gl-live-netcfg"

echo "PASS: ocs-live-netcfg CMD execution tests successful."
exit 0
