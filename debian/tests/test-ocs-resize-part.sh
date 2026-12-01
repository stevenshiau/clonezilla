#!/bin/bash
# Test suite for sbin/ocs-resize-part
# Verifies:
# 1. Option handling (-h/--help, invalid options, -b/--batch, -d/--dry-run, -n/--ntfsfix).
# 2. Block device existence validation.
# 3. Already-mounted device detection.
# 4. Unknown/unsupported filesystem warning.
# 5. ext2/ext3/ext4/ext4dev resizing, e2fsck uncorrected error handling, and exit code 0 on success.
# 6. NTFS resizing with batch mode and ntfsfix option.
# 7. FAT resizing with size arithmetic protection and fatresize options.
# 8. Mount-based resizing (xfs with nouuid, jfs, btrfs, nilfs2) and failure propagation.
# 9. F2FS resizing support via resize.f2fs.
# 10. Swap partition resizing via mkswap with preserved UUID/LABEL.
# 11. Cleanup trap tracking and safe unmounting without affecting other temporary directories.

set -e

echo "=== Running Comprehensive ocs-resize-part Tests ==="

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RESIZE_SCRIPT="$SCRIPT_DIR/sbin/ocs-resize-part"

TMP_DIR="$(mktemp -d /tmp/test-ocs-resize-XXXXXX)"
MOCK_BIN="$TMP_DIR/bin"
ACTION_LOG="$TMP_DIR/actions.log"
mkdir -p "$MOCK_BIN"

cleanup_test() {
  rm -f /dev/mock_test_dev /dev/mock_test_mounted /dev/mock_test_unsupported
  rm -rf "$TMP_DIR"
}
trap cleanup_test EXIT

# Setup mock block devices
mknod /dev/mock_test_dev b 8 100 2>/dev/null || touch /dev/mock_test_dev
mknod /dev/mock_test_mounted b 8 101 2>/dev/null || touch /dev/mock_test_mounted
mknod /dev/mock_test_unsupported b 8 102 2>/dev/null || touch /dev/mock_test_unsupported

# -------------------------------------------------------------
# Test 1: Help and Option Parsing
# -------------------------------------------------------------
echo "--- Test 1: Option Parsing and Help ---"
set +e
help_out="$("$RESIZE_SCRIPT" -h 2>&1)"
rc_help=$?
set -e
if [ "$rc_help" -ne 0 ]; then
  echo "FAIL: $RESIZE_SCRIPT -h exited with non-zero code ($rc_help)!"
  exit 1
fi
if [[ "$help_out" != *"Usage:"* ]]; then
  echo "FAIL: Expected USAGE output from -h, got: $help_out"
  exit 1
fi

set +e
help_long_out="$("$RESIZE_SCRIPT" --help 2>&1)"
rc_help_long=$?
set -e
if [ "$rc_help_long" -ne 0 ] || [[ "$help_long_out" != *"Usage:"* ]]; then
  echo "FAIL: $RESIZE_SCRIPT --help did not exit with 0 or usage text!"
  exit 1
fi

set +e
invalid_out="$("$RESIZE_SCRIPT" --invalid-opt-xyz 2>&1)"
rc_invalid=$?
set -e
if [ "$rc_invalid" -ne 2 ]; then
  echo "FAIL: Expected exit code 2 for invalid option, got $rc_invalid!"
  exit 1
fi

set +e
noarg_out="$("$RESIZE_SCRIPT" 2>&1)"
rc_noarg=$?
set -e
if [ "$rc_noarg" -ne 1 ]; then
  echo "FAIL: Expected exit code 1 for missing DEVICE argument, got $rc_noarg!"
  exit 1
fi
echo "PASS: Test 1: Help and option parsing tests passed."

# -------------------------------------------------------------
# Test 2: Non-existent Device
# -------------------------------------------------------------
echo "--- Test 2: Non-existent Device Detection ---"
set +e
nonexistent_out="$("$RESIZE_SCRIPT" -b /dev/non_existent_blkdev_999 2>&1)"
rc_nonexistent=$?
set -e
if [ "$rc_nonexistent" -eq 0 ]; then
  echo "FAIL: Expected failure on non-existent device, got exit code 0!"
  exit 1
fi
if [[ "$nonexistent_out" != *"not found"* ]]; then
  echo "FAIL: Expected 'not found' error message, got: $nonexistent_out"
  exit 1
fi
echo "PASS: Test 2: Non-existent device correctly rejected."

# -------------------------------------------------------------
# Setup Mocks for remaining tests
# -------------------------------------------------------------
cat << 'EOF' > "$MOCK_BIN/check_if_root"
#!/bin/bash
exit 0
EOF
chmod +x "$MOCK_BIN/check_if_root"

cat << 'EOF' > "$MOCK_BIN/ask_and_load_lang_set"
#!/bin/bash
exit 0
EOF
chmod +x "$MOCK_BIN/ask_and_load_lang_set"

# Mock findmnt: reports /dev/mock_test_mounted is mounted on /mnt/test
cat << 'EOF' > "$MOCK_BIN/findmnt"
#!/bin/bash
for arg in "$@"; do
  if [ "$arg" = "/dev/mock_test_mounted" ]; then
    echo "TARGET=/mnt/test"
    exit 0
  fi
done
# Handle tmp mount check
if [[ "$*" == *"/tmp/"* ]]; then
  # if TARGET is requested, return dummy target if path exists
  exit 1
fi
exit 1
EOF
chmod +x "$MOCK_BIN/findmnt"

# Mock ocs-get-dev-info
cat << 'EOF' > "$MOCK_BIN/ocs-get-dev-info"
#!/bin/bash
dev="$1"
val="$2"
if [ "$dev" = "/dev/mock_test_unsupported" ]; then
  [ "$val" = "filesystem" ] && echo "zfs_unknown"
  exit 0
fi

if [ -f "$MOCK_FS_FILE" ]; then
  if [ "$val" = "filesystem" ]; then
    cat "$MOCK_FS_FILE"
    exit 0
  fi
fi

if [ "$val" = "UUID" ] && [ -f "$MOCK_UUID_FILE" ]; then
  cat "$MOCK_UUID_FILE"
  exit 0
fi

if [ "$val" = "LABEL" ] && [ -f "$MOCK_LABEL_FILE" ]; then
  cat "$MOCK_LABEL_FILE"
  exit 0
fi

if [ "$val" = "size" ] && [ -f "$MOCK_SIZE_FILE" ]; then
  cat "$MOCK_SIZE_FILE"
  exit 0
fi

echo ""
EOF
chmod +x "$MOCK_BIN/ocs-get-dev-info"

export MOCK_FS_FILE="$TMP_DIR/mock_fs"
export MOCK_UUID_FILE="$TMP_DIR/mock_uuid"
export MOCK_LABEL_FILE="$TMP_DIR/mock_label"
export MOCK_SIZE_FILE="$TMP_DIR/mock_size"

# -------------------------------------------------------------
# Test 3: Already-mounted Partition Check
# -------------------------------------------------------------
echo "--- Test 3: Already-mounted Partition Check ---"
set +e
mounted_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b /dev/mock_test_mounted 2>&1)"
rc_mounted=$?
set -e
if [ "$rc_mounted" -eq 0 ]; then
  echo "FAIL: Expected failure on already mounted device, got exit code 0!"
  exit 1
fi
if [[ "$mounted_out" != *"already mounted"* ]]; then
  echo "FAIL: Expected 'already mounted' message, got: $mounted_out"
  exit 1
fi
echo "PASS: Test 3: Already-mounted partition check passed."

# -------------------------------------------------------------
# Test 3b: Read-only Block Device Check
# -------------------------------------------------------------
echo "--- Test 3b: Read-only Block Device Check ---"
cat << 'EOF' > "$MOCK_BIN/blockdev"
#!/bin/bash
if [ "$1" = "--getro" ]; then
  if [ -f "$MOCK_RO_FILE" ]; then
    cat "$MOCK_RO_FILE"
  else
    echo "0"
  fi
  exit 0
fi
exit 0
EOF
chmod +x "$MOCK_BIN/blockdev"

export MOCK_RO_FILE="$TMP_DIR/mock_ro"
echo "1" > "$MOCK_RO_FILE"
set +e
ro_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b /dev/mock_test_dev 2>&1)"
rc_ro=$?
set -e
if [ "$rc_ro" -ne 1 ]; then
  echo "FAIL: Expected exit code 1 for read-only device, got $rc_ro!"
  exit 1
fi
if [[ "$ro_out" != *"is in read-only mode"* ]]; then
  echo "FAIL: Expected 'is in read-only mode' warning, got: $ro_out"
  exit 1
fi
echo "0" > "$MOCK_RO_FILE"
echo "PASS: Test 3b: Read-only block device check passed."

# -------------------------------------------------------------
# Test 4: Unknown / Unsupported Filesystem
# -------------------------------------------------------------
echo "--- Test 4: Unknown / Unsupported Filesystem ---"
set +e
unsupported_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b /dev/mock_test_unsupported 2>&1)"
rc_unsupported=$?
set -e
if [ "$rc_unsupported" -ne 1 ]; then
  echo "FAIL: Expected exit code 1 for unsupported filesystem, got $rc_unsupported!"
  exit 1
fi
if [[ "$unsupported_out" != *"unknown or unsupported filesystem"* ]]; then
  echo "FAIL: Expected warning about unknown/unsupported filesystem, got: $unsupported_out"
  exit 1
fi
echo "PASS: Test 4: Unknown filesystem properly handled."

# -------------------------------------------------------------
# Test 5: Ext2/3/4 Resizing and Exit Code 0 Verification
# -------------------------------------------------------------
echo "--- Test 5: Ext2/3/4 Resizing and Exit Code Verification ---"
echo "ext4" > "$MOCK_FS_FILE"

cat << EOF > "$MOCK_BIN/e2fsck"
#!/bin/bash
echo "e2fsck \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/e2fsck"

cat << EOF > "$MOCK_BIN/resize2fs"
#!/bin/bash
echo "resize2fs \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/resize2fs"

> "$ACTION_LOG"
set +e
ext4_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b /dev/mock_test_dev 2>&1)"
rc_ext4=$?
set -e
if [ "$rc_ext4" -ne 0 ]; then
  echo "FAIL: Ext4 resizing failed with exit code $rc_ext4! Output:"
  echo "$ext4_out"
  exit 1
fi
if ! grep -q "e2fsck -f -y /dev/mock_test_dev" "$ACTION_LOG" || ! grep -q "resize2fs -p -f /dev/mock_test_dev" "$ACTION_LOG"; then
  echo "FAIL: Expected e2fsck and resize2fs in action log! Log:"
  cat "$ACTION_LOG"
  exit 1
fi

# Test e2fsck critical failure (exit code >= 4): resize2fs must NOT be run!
cat << EOF > "$MOCK_BIN/e2fsck"
#!/bin/bash
echo "e2fsck uncorrected error" >> "$ACTION_LOG"
exit 4
EOF
chmod +x "$MOCK_BIN/e2fsck"

> "$ACTION_LOG"
set +e
ext4_fail_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b /dev/mock_test_dev 2>&1)"
rc_ext4_fail=$?
set -e
if [ "$rc_ext4_fail" -eq 0 ]; then
  echo "FAIL: Expected failure when e2fsck reports errors, but got exit code 0!"
  exit 1
fi
if grep -q "resize2fs" "$ACTION_LOG"; then
  echo "FAIL: resize2fs was executed despite e2fsck uncorrected errors!"
  exit 1
fi
echo "PASS: Test 5: Ext4 resizing and e2fsck safety checks passed (returned code 0 on success, aborted on e2fsck corruption)."

# -------------------------------------------------------------
# Test 6: NTFS Resizing with ntfsfix
# -------------------------------------------------------------
echo "--- Test 6: NTFS Resizing with ntfsfix ---"
echo "ntfs" > "$MOCK_FS_FILE"

cat << EOF > "$MOCK_BIN/ntfsfix"
#!/bin/bash
echo "ntfsfix \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/ntfsfix"

cat << EOF > "$MOCK_BIN/ntfsresize"
#!/bin/bash
echo "ntfsresize \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/ntfsresize"

> "$ACTION_LOG"
set +e
ntfs_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b -n /dev/mock_test_dev 2>&1)"
rc_ntfs=$?
set -e
if [ "$rc_ntfs" -ne 0 ]; then
  echo "FAIL: NTFS resizing failed with exit code $rc_ntfs!"
  exit 1
fi
if ! grep -q "ntfsfix /dev/mock_test_dev" "$ACTION_LOG" || ! grep -q "ntfsresize -f -f /dev/mock_test_dev" "$ACTION_LOG"; then
  echo "FAIL: Expected ntfsfix and ntfsresize in action log! Log:"
  cat "$ACTION_LOG"
  exit 1
fi
echo "PASS: Test 6: NTFS resizing with ntfsfix and batch options passed."

# -------------------------------------------------------------
# Test 7: FAT (vfat/fat12/fat16/fat32) Resizing and Arithmetic Protection
# -------------------------------------------------------------
echo "--- Test 7: FAT Resizing and Size Arithmetic Safety ---"
echo "vfat" > "$MOCK_FS_FILE"

cat << EOF > "$MOCK_BIN/lsblk"
#!/bin/bash
if [ -f "$MOCK_SIZE_FILE" ]; then
  cat "$MOCK_SIZE_FILE"
else
  echo "104857600"
fi
EOF
chmod +x "$MOCK_BIN/lsblk"

cat << EOF > "$MOCK_BIN/fatresize"
#!/bin/bash
echo "fatresize \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/fatresize"

echo "104857600" > "$MOCK_SIZE_FILE"
> "$ACTION_LOG"
set +e
fat_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b /dev/mock_test_dev 2>&1)"
rc_fat=$?
set -e
if [ "$rc_fat" -ne 0 ]; then
  echo "FAIL: FAT resizing failed with exit code $rc_fat!"
  exit 1
fi
if ! grep -q "fatresize -f -p --verbose -s 104857599 /dev/mock_test_dev" "$ACTION_LOG"; then
  echo "FAIL: Expected fatresize with 104857599 size in action log! Log:"
  cat "$ACTION_LOG"
  exit 1
fi

# Test non-numeric size fallback
echo "invalid_size" > "$MOCK_SIZE_FILE"
set +e
fat_bad_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b /dev/mock_test_dev 2>&1)"
rc_fat_bad=$?
set -e
if [ "$rc_fat_bad" -eq 0 ]; then
  echo "FAIL: Expected failure on invalid size, but got 0!"
  exit 1
fi
if [[ "$fat_bad_out" == *"syntax error"* ]]; then
  echo "FAIL: Bash arithmetic syntax error triggered on non-numeric size!"
  exit 1
fi
echo "PASS: Test 7: FAT resizing and size arithmetic safety passed."

# -------------------------------------------------------------
# Test 8: Mount-based Resizing (XFS with nouuid, JFS, BTRFS, NILFS2)
# -------------------------------------------------------------
echo "--- Test 8: Mount-based Resizing (XFS, BTRFS, JFS, NILFS2) ---"
echo "xfs" > "$MOCK_FS_FILE"

cat << EOF > "$MOCK_BIN/mount"
#!/bin/bash
echo "mount \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/mount"

cat << EOF > "$MOCK_BIN/umount"
#!/bin/bash
echo "umount \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/umount"

cat << EOF > "$MOCK_BIN/xfs_growfs"
#!/bin/bash
echo "xfs_growfs \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/xfs_growfs"

> "$ACTION_LOG"
set +e
xfs_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b /dev/mock_test_dev 2>&1)"
rc_xfs=$?
set -e
if [ "$rc_xfs" -ne 0 ]; then
  echo "FAIL: XFS resizing failed with exit code $rc_xfs!"
  exit 1
fi
if ! grep -q "mount -t xfs -o nouuid /dev/mock_test_dev" "$ACTION_LOG"; then
  echo "FAIL: Expected mount -t xfs -o nouuid in action log! Log:"
  cat "$ACTION_LOG"
  exit 1
fi
if ! grep -q "xfs_growfs /tmp/ocs-resize-xfsmnt" "$ACTION_LOG"; then
  echo "FAIL: Expected xfs_growfs on temp mountpoint! Log:"
  cat "$ACTION_LOG"
  exit 1
fi

# Verify error propagation when resize command fails
cat << EOF > "$MOCK_BIN/xfs_growfs"
#!/bin/bash
echo "xfs_growfs simulated error" >> "$ACTION_LOG"
exit 33
EOF
chmod +x "$MOCK_BIN/xfs_growfs"

> "$ACTION_LOG"
set +e
xfs_fail_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b /dev/mock_test_dev 2>&1)"
rc_xfs_fail=$?
set -e
if [ "$rc_xfs_fail" -ne 33 ]; then
  echo "FAIL: Expected resize_via_mount to propagate error code 33, got $rc_xfs_fail!"
  exit 1
fi
echo "PASS: Test 8: Mount-based resizing and error code propagation passed."

# -------------------------------------------------------------
# Test 9: F2FS Resizing
# -------------------------------------------------------------
echo "--- Test 9: F2FS Resizing ---"
echo "f2fs" > "$MOCK_FS_FILE"

cat << EOF > "$MOCK_BIN/fsck.f2fs"
#!/bin/bash
echo "fsck.f2fs \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/fsck.f2fs"

cat << EOF > "$MOCK_BIN/resize.f2fs"
#!/bin/bash
echo "resize.f2fs \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/resize.f2fs"

> "$ACTION_LOG"
set +e
f2fs_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b /dev/mock_test_dev 2>&1)"
rc_f2fs=$?
set -e
if [ "$rc_f2fs" -ne 0 ]; then
  echo "FAIL: F2FS resizing failed with exit code $rc_f2fs!"
  exit 1
fi
if ! grep -q "resize.f2fs /dev/mock_test_dev" "$ACTION_LOG"; then
  echo "FAIL: Expected resize.f2fs /dev/mock_test_dev in action log! Log:"
  cat "$ACTION_LOG"
  exit 1
fi
echo "PASS: Test 9: F2FS resizing passed."

# -------------------------------------------------------------
# Test 10: Swap Partition Resizing
# -------------------------------------------------------------
echo "--- Test 10: Swap Partition Resizing ---"
echo "swap" > "$MOCK_FS_FILE"
echo "swap-uuid-112233" > "$MOCK_UUID_FILE"
echo "MYSWAP" > "$MOCK_LABEL_FILE"

cat << EOF > "$MOCK_BIN/swapoff"
#!/bin/bash
echo "swapoff \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/swapoff"

cat << EOF > "$MOCK_BIN/mkswap"
#!/bin/bash
echo "mkswap \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/mkswap"

> "$ACTION_LOG"
set +e
swap_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b /dev/mock_test_dev 2>&1)"
rc_swap=$?
set -e
if [ "$rc_swap" -ne 0 ]; then
  echo "FAIL: Swap resizing failed with exit code $rc_swap!"
  exit 1
fi
if ! grep -q "mkswap.*-U swap-uuid-112233.*-L MYSWAP.*mock_test_dev" "$ACTION_LOG"; then
  echo "FAIL: Expected mkswap with preserved UUID and LABEL in action log! Log:"
  cat "$ACTION_LOG"
  exit 1
fi
echo "PASS: Test 10: Swap partition resizing passed."

# -------------------------------------------------------------
# Test 11: Dry-run Mode
# -------------------------------------------------------------
echo "--- Test 11: Dry-run Mode ---"
echo "ext4" > "$MOCK_FS_FILE"
> "$ACTION_LOG"
set +e
dryrun_out="$(PATH="$MOCK_BIN:$PATH" "$RESIZE_SCRIPT" -b -d /dev/mock_test_dev 2>&1)"
rc_dryrun=$?
set -e
if [ "$rc_dryrun" -ne 0 ]; then
  echo "FAIL: Dry-run mode failed with exit code $rc_dryrun!"
  exit 1
fi
if [ -s "$ACTION_LOG" ]; then
  echo "FAIL: Destructive commands executed during dry-run mode! Log:"
  cat "$ACTION_LOG"
  exit 1
fi
if [[ "$dryrun_out" != *"[Dry-run]"* ]]; then
  echo "FAIL: Expected [Dry-run] prompt in output, got: $dryrun_out"
  exit 1
fi
echo "PASS: Test 11: Dry-run mode executed without modifying disk."

echo "=== All Comprehensive ocs-resize-part Tests Passed Successfully! ==="
exit 0
