#!/bin/bash
# Standalone unit test for reserved device name handling in:
# 1. is_reserved_dev_name()
# 2. is_whole_disk() and is_block_device_with_fs()
# 3. format_dev_name_with_leading_dev()
# 4. turn_off_swap_LVM2_MDRAID()
# 5. sbin/ocs-sr device pre-filtering before turn_off_swap_LVM2_MDRAID

set -e

echo "=== Running Reserved Device Name & turn_off_swap_LVM2_MDRAID Unit Tests ==="

TMP_DIR="$(mktemp -d /tmp/test-reserved-dev-XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

MOCK_BIN="$TMP_DIR/bin"
mkdir -p "$MOCK_BIN"
export ORIGINAL_PATH="$PATH"
export PATH="$MOCK_BIN:$PATH"

CALL_STATE="$TMP_DIR/call_state"
: > "$CALL_STATE"

# Source configuration and functions
. conf/drbl-ocs.conf
. scripts/sbin/ocs-functions

# Mock external binaries to record calls
cat <<'EOF' > "$MOCK_BIN/swapoff"
#!/bin/bash
echo "swapoff $*" >> "$CALL_STATE_FILE"
EOF

cat <<'EOF' > "$MOCK_BIN/lsblk"
#!/bin/bash
echo "lsblk $*" >> "$CALL_STATE_FILE"
# If queried for a non-existent device without mock, simulate failure
for arg in "$@"; do
  if [ "$arg" = "ask_user" ] || [ "$arg" = "auto" ] || [ "$arg" = "all" ]; then
    echo "lsblk: $arg: No such file or directory" >&2
    exit 32
  fi
done
EOF

cat <<'EOF' > "$MOCK_BIN/ocs-lvm2-stop"
#!/bin/bash
echo "ocs-lvm2-stop" >> "$CALL_STATE_FILE"
EOF

cat <<'EOF' > "$MOCK_BIN/ocs-mdraid-stop"
#!/bin/bash
echo "ocs-mdraid-stop $*" >> "$CALL_STATE_FILE"
EOF

chmod +x "$MOCK_BIN/swapoff" "$MOCK_BIN/lsblk" "$MOCK_BIN/ocs-lvm2-stop" "$MOCK_BIN/ocs-mdraid-stop"
export CALL_STATE_FILE="$CALL_STATE"

echo "Test 1: is_reserved_dev_name validation..."
for r_name in $ocs_reserved_dev_name; do
  if ! is_reserved_dev_name "$r_name"; then
    echo "FAIL: Expected '$r_name' to be recognized as reserved!"
    exit 1
  fi
  if ! is_reserved_dev_name "/dev/$r_name"; then
    echo "FAIL: Expected '/dev/$r_name' to be recognized as reserved!"
    exit 1
  fi
done

for valid_name in "sda" "/dev/sda" "nvme0n1" "/dev/nvme0n1p1" "sdb2" ""; do
  if is_reserved_dev_name "$valid_name"; then
    echo "FAIL: Unexpectedly recognized '$valid_name' as reserved!"
    exit 1
  fi
done
echo "PASS: is_reserved_dev_name correctly validated reserved and non-reserved device names."

echo "Test 2: is_whole_disk rejection of reserved names..."
for r_name in $ocs_reserved_dev_name; do
  if is_whole_disk "$r_name"; then
    echo "FAIL: is_whole_disk returned 0 for reserved name '$r_name'!"
    exit 1
  fi
  if is_whole_disk "/dev/$r_name"; then
    echo "FAIL: is_whole_disk returned 0 for '/dev/$r_name'!"
    exit 1
  fi
done
if is_whole_disk ""; then
  echo "FAIL: is_whole_disk returned 0 for empty string!"
  exit 1
fi
echo "PASS: is_whole_disk correctly rejects reserved names and empty strings."

echo "Test 3: is_block_device_with_fs rejection of reserved names..."
for r_name in $ocs_reserved_dev_name; do
  if is_block_device_with_fs "$r_name"; then
    echo "FAIL: is_block_device_with_fs returned 0 for reserved name '$r_name'!"
    exit 1
  fi
  if is_block_device_with_fs "/dev/$r_name"; then
    echo "FAIL: is_block_device_with_fs returned 0 for '/dev/$r_name'!"
    exit 1
  fi
done
echo "PASS: is_block_device_with_fs correctly rejects reserved names."

echo "Test 3b: is_block_device_with_fs returns 1 for partitioned disks even if fs is reported..."
cat <<'EOF' > "$MOCK_BIN/lsblk"
#!/bin/bash
if [[ "$*" == *"-o TYPE /dev/nvme0n1"* ]]; then
  echo "disk"
  echo "part"
  echo "part"
elif [[ "$*" == *"-o TYPE /dev/sda"* ]]; then
  echo "disk"
fi
EOF
chmod +x "$MOCK_BIN/lsblk"

cat <<'EOF' > "$MOCK_BIN/ocs-get-dev-info"
#!/bin/bash
echo "swap"
EOF
chmod +x "$MOCK_BIN/ocs-get-dev-info"

if is_block_device_with_fs "/dev/nvme0n1"; then
  echo "FAIL: is_block_device_with_fs returned 0 for partitioned disk /dev/nvme0n1!"
  exit 1
fi
if ! is_block_device_with_fs "/dev/nvme0n1p1"; then
  echo "FAIL: is_block_device_with_fs returned 1 for partition /dev/nvme0n1p1 with swap!"
  exit 1
fi
if ! is_block_device_with_fs "/dev/sda"; then
  echo "FAIL: is_block_device_with_fs returned 1 for unpartitioned disk /dev/sda with fs!"
  exit 1
fi
rm -f "$MOCK_BIN/ocs-get-dev-info"
# Restore mock lsblk
cat <<'EOF' > "$MOCK_BIN/lsblk"
#!/bin/bash
echo "lsblk $*" >> "$CALL_STATE_FILE"
for arg in "$@"; do
  if [ "$arg" = "ask_user" ] || [ "$arg" = "auto" ] || [ "$arg" = "all" ]; then
    echo "lsblk: $arg: No such file or directory" >&2
    exit 32
  fi
done
EOF
chmod +x "$MOCK_BIN/lsblk"
echo "PASS: is_block_device_with_fs correctly differentiates partitioned disks from bare disks/partitions."

echo "Test 4: format_dev_name_with_leading_dev normalization..."
formatted_out="$(format_dev_name_with_leading_dev "sda" "ask_user" "/dev/auto" "nvme0n1")"
expected_out="/dev/sda ask_user auto /dev/nvme0n1"
if [ "$formatted_out" != "$expected_out" ]; then
  echo "FAIL: format_dev_name_with_leading_dev output mismatch!"
  echo "  Expected: '$expected_out'"
  echo "  Got:      '$formatted_out'"
  exit 1
fi
echo "PASS: format_dev_name_with_leading_dev correctly handles reserved names with and without /dev/."

echo "Test 5: turn_off_swap_LVM2_MDRAID called with 'ask_user' (no stderr, fallback to swapoff -a)..."
: > "$CALL_STATE"
err_log="$TMP_DIR/err.log"
turn_off_swap_LVM2_MDRAID ask_user 2>"$err_log"

if [ -s "$err_log" ]; then
  echo "FAIL: Unexpected stderr emitted by turn_off_swap_LVM2_MDRAID ask_user:"
  cat "$err_log"
  exit 1
fi

if ! grep -q "^swapoff -a$" "$CALL_STATE"; then
  echo "FAIL: swapoff -a was not executed when only reserved words were passed!"
  cat "$CALL_STATE"
  exit 1
fi

if grep -q "lsblk.*ask_user" "$CALL_STATE"; then
  echo "FAIL: lsblk was called with ask_user!"
  cat "$CALL_STATE"
  exit 1
fi
echo "PASS: turn_off_swap_LVM2_MDRAID cleanly fell back to swapoff -a without lsblk error."

echo "Test 6: turn_off_swap_LVM2_MDRAID in restore mode with 'ask_user'..."
: > "$CALL_STATE"
ocs_sr_type="restoredisk"
turn_off_swap_LVM2_MDRAID ask_user 2>"$err_log"
if [ -s "$err_log" ]; then
  echo "FAIL: Unexpected stderr in restore mode:"
  cat "$err_log"
  exit 1
fi
if grep -q "ocs-mdraid-stop.*ask_user" "$CALL_STATE"; then
  echo "FAIL: ocs-mdraid-stop was called with ask_user!"
  cat "$CALL_STATE"
  exit 1
fi
if ! grep -q "^ocs-mdraid-stop *$" "$CALL_STATE"; then
  echo "FAIL: ocs-mdraid-stop was not called with default global stop in restore mode!"
  cat "$CALL_STATE"
  exit 1
fi
echo "PASS: ocs-mdraid-stop in restore mode called without ask_user target."

echo "Test 7: sbin/ocs-sr pre-filtering with interactive mode sentinel 'ask_user'..."
: > "$CALL_STATE"
ocs_sr_dev="ask_user"
local_turn_off_devs=""
for dev_item in $ocs_sr_dev; do
  if ! is_reserved_dev_name "$dev_item" && [[ ! "$dev_item" =~ ^(PTUUID|SERIALNO|UUID|PARTUUID)= ]]; then
    local_turn_off_devs="$local_turn_off_devs $dev_item"
  fi
done
turn_off_swap_LVM2_MDRAID $local_turn_off_devs 2>"$err_log"
if [ -s "$err_log" ]; then
  echo "FAIL: Unexpected stderr during ocs-sr simulated turn_off:"
  cat "$err_log"
  exit 1
fi
if [ -n "$local_turn_off_devs" ]; then
  echo "FAIL: local_turn_off_devs should have been empty for 'ask_user', got '$local_turn_off_devs'!"
  exit 1
fi
if ! grep -q "^swapoff -a$" "$CALL_STATE"; then
  echo "FAIL: swapoff -a was not executed in ocs-sr simulated interactive mode!"
  exit 1
fi
echo "PASS: ocs-sr pre-filtering successfully prevented 'ask_user' from being passed to turn_off_swap_LVM2_MDRAID."

echo "=== All Reserved Device Name & turn_off_swap_LVM2_MDRAID Unit Tests Passed Successfully! ==="
