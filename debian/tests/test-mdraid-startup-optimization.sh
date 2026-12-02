#!/bin/bash
# Standalone tests for MDRAID startup optimization, auto-detection, bypass, and timeouts

set -e

echo "=== Running MDRAID Startup Optimization and Bypass Tests ==="

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# Temporary directories for mocks and test data
TEST_DIR="$(mktemp -d /tmp/test-mdraid-startup.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT

MOCK_BIN="$TEST_DIR/bin"
MOCK_PROC="$TEST_DIR/proc"
MOCK_VAR="$TEST_DIR/var/lib/clonezilla"
MOCK_DRBL="$TEST_DIR/drbl"
mkdir -p "$MOCK_BIN" "$MOCK_PROC" "$MOCK_VAR" "$MOCK_DRBL/sbin"

# Copy drbl scripts and overlay repo's ocs-functions
if [ -d /usr/share/drbl/sbin ]; then
  cp -a /usr/share/drbl/sbin/* "$MOCK_DRBL/sbin/" 2>/dev/null || true
fi
cp "$SCRIPT_DIR/scripts/sbin/ocs-functions" "$MOCK_DRBL/sbin/ocs-functions"

CALL_LOG="$TEST_DIR/calls.log"

# Mock mdadm
cat <<EOF > "$MOCK_BIN/mdadm"
#!/bin/bash
echo "mdadm \$*" >> "$CALL_LOG"
case "\$1" in
  --assemble)
    exit 0
    ;;
  --readwrite)
    exit 0
    ;;
  --stop)
    exit 0
    ;;
esac
EOF
chmod +x "$MOCK_BIN/mdadm"

# Mock udevadm
cat <<EOF > "$MOCK_BIN/udevadm"
#!/bin/bash
echo "udevadm \$*" >> "$CALL_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/udevadm"

# Mock timeout
cat <<EOF > "$MOCK_BIN/timeout"
#!/bin/bash
echo "timeout \$*" >> "$CALL_LOG"
# Execute the wrapped command directly
shift 1
"\$@"
EOF
chmod +x "$MOCK_BIN/timeout"

# Mock modinfo and modprobe
cat <<EOF > "$MOCK_BIN/modinfo"
#!/bin/bash
echo "modinfo \$*" >> "$CALL_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/modinfo"

cat <<EOF > "$MOCK_BIN/modprobe"
#!/bin/bash
echo "modprobe \$*" >> "$CALL_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/modprobe"

# Base wrapper function to run ocs-mdraid-start in isolated mock environment
run_mdraid_start() {
  local extra_env=("$@")
  (
    export PATH="$MOCK_BIN:$PATH"
    export DRBL_SCRIPT_PATH="$MOCK_DRBL"
    export OCS_MDRAID_STATE_DIR="$MOCK_VAR"
    # Execute with given environment overrides
    env "${extra_env[@]}" bash "$SCRIPT_DIR/sbin/ocs-mdraid-start"
  )
}

# -----------------------------------------------------------------------------
# TEST 1: Config bypass (enable_mdraid="no")
# -----------------------------------------------------------------------------
echo "TEST 1: Testing enable_mdraid=\"no\" config bypass..."
> "$CALL_LOG"
rm -f "$MOCK_VAR/ocs-mdraid-started"

out=$(run_mdraid_start "enable_mdraid=no")
if ! echo "$out" | grep -q "Linux Software RAID (MDRAID) is disabled"; then
  echo "FAIL: Expected disabled message when enable_mdraid=no, got: $out"
  exit 1
fi

if grep -q "mdadm" "$CALL_LOG"; then
  echo "FAIL: mdadm should not have been called when enable_mdraid=no!"
  exit 1
fi
echo "PASS: enable_mdraid=\"no\" successfully bypassed MDRAID setup."

# -----------------------------------------------------------------------------
# TEST 2: Boot parameter bypass (ocs_mdraid=no, skip_mdraid, nomd, nodmraid)
# -----------------------------------------------------------------------------
echo "TEST 2: Testing boot parameter bypass flags..."

test_boot_param() {
  local cmdline_param="$1"
  local mock_proc_cmdline="$TEST_DIR/cmdline_$cmdline_param"
  echo "BOOT_IMAGE=/live/vmlinuz $cmdline_param quiet" > "$mock_proc_cmdline"

  > "$CALL_LOG"
  rm -f "$MOCK_VAR/ocs-mdraid-started"

  out=$(run_mdraid_start "cmdl_file=$mock_proc_cmdline")

  if ! echo "$out" | grep -q "Linux Software RAID (MDRAID) is disabled"; then
    echo "FAIL: Expected disabled message for parameter '$cmdline_param', got: $out"
    exit 1
  fi

  if grep -q "mdadm" "$CALL_LOG"; then
    echo "FAIL: mdadm was called despite boot parameter '$cmdline_param'!"
    exit 1
  fi
  echo "  PASS: Boot parameter '$cmdline_param' bypassed MDRAID setup."
}

test_boot_param "ocs_mdraid=no"
test_boot_param "skip_mdraid"
test_boot_param "nomd"
test_boot_param "nodmraid"

# -----------------------------------------------------------------------------
# TEST 3: Auto-detection pre-check with NO RAID members
# -----------------------------------------------------------------------------
echo "TEST 3: Testing auto-detection pre-check on non-RAID system..."
> "$CALL_LOG"
rm -f "$MOCK_VAR/ocs-mdraid-started"

# Mock blkid with no raid members
cat <<EOF > "$MOCK_BIN/blkid"
#!/bin/bash
exit 2
EOF
chmod +x "$MOCK_BIN/blkid"

# Mock lsblk with no raid members
cat <<EOF > "$MOCK_BIN/lsblk"
#!/bin/bash
echo "ext4"
echo "vfat"
exit 0
EOF
chmod +x "$MOCK_BIN/lsblk"

EMPTY_MDSTAT="$TEST_DIR/empty_mdstat"
echo "Personalities : " > "$EMPTY_MDSTAT"
DUMMY_CMDLINE="$TEST_DIR/dummy_cmdline"
echo "BOOT_IMAGE=/live/vmlinuz quiet" > "$DUMMY_CMDLINE"

out=$(run_mdraid_start "cmdl_file=$DUMMY_CMDLINE" "proc_mdstat=$EMPTY_MDSTAT")

if grep -q "mdadm --assemble" "$CALL_LOG"; then
  echo "FAIL: mdadm --assemble was invoked when NO RAID members existed!"
  exit 1
fi
echo "PASS: Non-RAID system skipped assembly with zero delay."

# -----------------------------------------------------------------------------
# TEST 4: Auto-detection assembly when RAID member is present
# -----------------------------------------------------------------------------
echo "TEST 4: Testing auto-detection when RAID member is detected..."
> "$CALL_LOG"
rm -f "$MOCK_VAR/ocs-mdraid-started"

# Mock blkid reporting linux_raid_member
cat <<EOF > "$MOCK_BIN/blkid"
#!/bin/bash
for a in "\$@"; do
  if [ "\$a" = "TYPE=linux_raid_member" ]; then
    echo "/dev/sda1: TYPE=\"linux_raid_member\""
    exit 0
  fi
done
exit 2
EOF
chmod +x "$MOCK_BIN/blkid"

out=$(run_mdraid_start "cmdl_file=$DUMMY_CMDLINE" "proc_mdstat=$EMPTY_MDSTAT")

if ! grep -q "mdadm --assemble --scan --run" "$CALL_LOG"; then
  echo "FAIL: mdadm --assemble --scan --run should have been called when RAID member detected!"
  exit 1
fi
echo "PASS: MDRAID assembly triggered when RAID member detected."

# -----------------------------------------------------------------------------
# TEST 5: Run-once state caching and ocs-mdraid-stop clearing
# -----------------------------------------------------------------------------
echo "TEST 5: Testing run-once state caching..."
> "$CALL_LOG"
# Since cache file was created in TEST 4, running again should be a no-op
out=$(run_mdraid_start "cmdl_file=$DUMMY_CMDLINE" "proc_mdstat=$EMPTY_MDSTAT")

if grep -q "mdadm" "$CALL_LOG"; then
  echo "FAIL: mdadm should not have been called on second invocation due to cache!"
  exit 1
fi
echo "PASS: Cached run was completely silent and bypassed redundant scan."

# Now test -f/--force bypasses cache
> "$CALL_LOG"
out=$(run_mdraid_start "cmdl_file=$DUMMY_CMDLINE" "proc_mdstat=$EMPTY_MDSTAT" "force_run=yes")
# Also test CLI flag -f
(
  export PATH="$MOCK_BIN:$PATH"
  export DRBL_SCRIPT_PATH="$MOCK_DRBL"
  export OCS_MDRAID_STATE_DIR="$MOCK_VAR"
  export cmdl_file="$DUMMY_CMDLINE"
  export proc_mdstat="$EMPTY_MDSTAT"
  bash "$SCRIPT_DIR/sbin/ocs-mdraid-start" -f
)

if ! grep -q "mdadm --assemble" "$CALL_LOG"; then
  echo "FAIL: ocs-mdraid-start -f should have rescanned despite cache!"
  exit 1
fi
echo "PASS: --force successfully bypassed cache."

# Now test ocs-mdraid-stop removes cache file
(
  export PATH="$MOCK_BIN:$PATH"
  export DRBL_SCRIPT_PATH="$MOCK_DRBL"
  export OCS_MDRAID_STATE_DIR="$MOCK_VAR"
  export proc_mdstat="$EMPTY_MDSTAT"
  bash "$SCRIPT_DIR/sbin/ocs-mdraid-stop"
)

if [ -f "$MOCK_VAR/ocs-mdraid-started" ]; then
  echo "FAIL: ocs-mdraid-stop should have removed the cache file!"
  exit 1
fi
echo "PASS: ocs-mdraid-stop successfully cleared cache file."

# -----------------------------------------------------------------------------
# TEST 6: Bounded timeouts
# -----------------------------------------------------------------------------
echo "TEST 6: Testing bounded timeout enforcement..."
> "$CALL_LOG"
rm -f "$MOCK_VAR/ocs-mdraid-started"

(
  export PATH="$MOCK_BIN:$PATH"
  export DRBL_SCRIPT_PATH="$MOCK_DRBL"
  export OCS_MDRAID_STATE_DIR="$MOCK_VAR"
  export cmdl_file="$DUMMY_CMDLINE"
  export proc_mdstat="$EMPTY_MDSTAT"
  export mdraid_assemble_timeout="15"
  bash "$SCRIPT_DIR/sbin/ocs-mdraid-start" -f
)

if ! grep -q "timeout 15 mdadm --assemble" "$CALL_LOG"; then
  echo "FAIL: Expected timeout wrapper around mdadm, calls were:"
  cat "$CALL_LOG"
  exit 1
fi

if ! grep -q "udevadm settle --timeout=5" "$CALL_LOG"; then
  echo "FAIL: Expected udevadm settle --timeout=5, calls were:"
  cat "$CALL_LOG"
  exit 1
fi
echo "PASS: Bounded timeouts on mdadm (15s) and udevadm settle (5s) verified."

# -----------------------------------------------------------------------------
# TEST 7: Source Device Armour protection preservation
# -----------------------------------------------------------------------------
echo "TEST 7: Testing Source Device Armour read-only protection preservation..."
> "$CALL_LOG"
rm -f "$MOCK_VAR/ocs-mdraid-started"

ACTIVE_MDSTAT="$TEST_DIR/active_mdstat"
cat <<'EOF' > "$ACTIVE_MDSTAT"
Personalities : [raid1]
md127 : active (read-only) raid1 sda1[0] sdb1[1]
      1048576 blocks [2/2] [UU]
EOF

# Set up source armour state file marking /dev/md127 as protected
SRC_RO_FILE="$TEST_DIR/src_ro_state"
echo "MD /dev/md127" > "$SRC_RO_FILE"

(
  export PATH="$MOCK_BIN:$PATH"
  export DRBL_SCRIPT_PATH="$MOCK_DRBL"
  export OCS_MDRAID_STATE_DIR="$MOCK_VAR"
  export OCS_SRC_RO_STATE_FILE="$SRC_RO_FILE"
  export cmdl_file="$DUMMY_CMDLINE"
  export proc_mdstat="$ACTIVE_MDSTAT"

  bash "$SCRIPT_DIR/sbin/ocs-mdraid-start" -f
)

if grep -q "mdadm --readwrite /dev/md127" "$CALL_LOG"; then
  echo "FAIL: ocs-mdraid-start switched protected source armour array md127 to read-write!"
  exit 1
fi
echo "PASS: Protected source armour array was preserved in read-only mode."

echo "=== All MDRAID Startup Optimization Tests Passed Successfully! ==="
exit 0
