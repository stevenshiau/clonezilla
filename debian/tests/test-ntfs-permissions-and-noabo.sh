#!/bin/bash
# Standalone test for NTFS repository permissions, portable filesystem handling, and -noabo option.

set -e

echo "=== Running NTFS Permissions and -noabo Logic Tests ==="

TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT

export DRBL_SCRIPT_PATH="/usr/share/drbl"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
. "$SCRIPT_DIR/scripts/sbin/ocs-functions"

# -------------------------------------------------------------
# Test 1: get_path_fs_type detection for existing and new paths
# -------------------------------------------------------------
echo "[Test 1] Testing get_path_fs_type..."
existing_dir="$TEST_DIR/existing_dir"
mkdir -p "$existing_dir"
fs_existing="$(get_path_fs_type "$existing_dir")"
if [ -z "$fs_existing" ]; then
  echo "FAIL: get_path_fs_type returned empty for existing dir"
  exit 1
fi

non_existing_file="$existing_dir/subdir1/subdir2/file.img"
fs_non_existing="$(get_path_fs_type "$non_existing_file")"
if [ "$fs_non_existing" != "$fs_existing" ]; then
  echo "FAIL: Expected non-existing path fs to match parent ($fs_existing), got: $fs_non_existing"
  exit 1
fi
echo "  PASS: get_path_fs_type correctly identifies filesystem type ($fs_existing)."

# -------------------------------------------------------------
# Test 2: set_acess_mode_for_img with only_access_by_owner="yes"
# -------------------------------------------------------------
echo "[Test 2] Testing set_acess_mode_for_img with only_access_by_owner=yes on standard fs..."
only_access_by_owner="yes"
test_img_file="$TEST_DIR/test-part.img"
touch "$test_img_file"
chmod 644 "$test_img_file"

set_acess_mode_for_img "$test_img_file"
perm="$(stat -c "%a" "$test_img_file")"
if [ "$perm" != "600" ]; then
  echo "FAIL: Expected permission 600 with only_access_by_owner=yes, got: $perm"
  exit 1
fi
echo "  PASS: set_acess_mode_for_img successfully sets 600 when only_access_by_owner=yes."

# -------------------------------------------------------------
# Test 3: set_acess_mode_for_img with only_access_by_owner="no" (-noabo)
# -------------------------------------------------------------
echo "[Test 3] Testing set_acess_mode_for_img with only_access_by_owner=no (-noabo)..."
only_access_by_owner="no"
chmod 600 "$test_img_file"

set_acess_mode_for_img "$test_img_file"
perm="$(stat -c "%a" "$test_img_file")"
if [ "$perm" != "644" ]; then
  echo "FAIL: Expected permission 644 with only_access_by_owner=no (-noabo), got: $perm"
  exit 1
fi
echo "  PASS: set_acess_mode_for_img successfully sets 644 when -noabo is active."

# -------------------------------------------------------------
# Test 4: set_acess_mode_for_img on portable filesystem (NTFS/FAT/exFAT)
# -------------------------------------------------------------
echo "[Test 4] Testing set_acess_mode_for_img on simulated portable NTFS filesystem..."
(
  MOCK_BIN="$TEST_DIR/mock_bin_ntfs"
  mkdir -p "$MOCK_BIN"
  export PATH="$MOCK_BIN:$PATH"

  # Mock findmnt to report ntfs3
  cat <<'EOF' > "$MOCK_BIN/findmnt"
#!/bin/bash
echo "ntfs3"
exit 0
EOF
  chmod +x "$MOCK_BIN/findmnt"

  only_access_by_owner="yes"
  ntfs_mock_file="$TEST_DIR/ntfs_test.img"
  touch "$ntfs_mock_file"
  chmod 600 "$ntfs_mock_file"

  set_acess_mode_for_img "$ntfs_mock_file"
  perm="$(stat -c "%a" "$ntfs_mock_file")"
  if [ "$perm" != "644" ]; then
    echo "FAIL: Expected permission 644 on portable NTFS filesystem, got: $perm"
    exit 1
  fi
  echo "  PASS: set_acess_mode_for_img automatically uses 644 on NTFS portable media."
)

# -------------------------------------------------------------
# Test 5: set_dir_access_mode_for_img logic
# -------------------------------------------------------------
echo "[Test 5] Testing set_dir_access_mode_for_img..."
img_dir="$TEST_DIR/img_backup_dir"
mkdir -p "$img_dir"
chmod 755 "$img_dir"

# 5a: Standard fs, only_access_by_owner=yes -> stays 755
only_access_by_owner="yes"
set_dir_access_mode_for_img "$img_dir"
perm="$(stat -c "%a" "$img_dir")"
if [ "$perm" != "755" ]; then
  echo "FAIL: Expected directory to remain 755 on standard fs with owner-only access, got: $perm"
  exit 1
fi

# 5b: Standard fs, only_access_by_owner=no -> becomes 777
only_access_by_owner="no"
set_dir_access_mode_for_img "$img_dir"
perm="$(stat -c "%a" "$img_dir")"
if [ "$perm" != "777" ]; then
  echo "FAIL: Expected directory to become 777 with -noabo, got: $perm"
  exit 1
fi

# 5c: Simulated NTFS fs -> becomes 777 even if only_access_by_owner=yes
(
  MOCK_BIN="$TEST_DIR/mock_bin_ntfs_dir"
  mkdir -p "$MOCK_BIN"
  export PATH="$MOCK_BIN:$PATH"

  cat <<'EOF' > "$MOCK_BIN/findmnt"
#!/bin/bash
echo "ntfs3"
exit 0
EOF
  chmod +x "$MOCK_BIN/findmnt"

  chmod 755 "$img_dir"
  only_access_by_owner="yes"
  set_dir_access_mode_for_img "$img_dir"
  perm="$(stat -c "%a" "$img_dir")"
  if [ "$perm" != "777" ]; then
    echo "FAIL: Expected directory to become 777 on NTFS portable fs, got: $perm"
    exit 1
  fi
  echo "  PASS: set_dir_access_mode_for_img sets 777 for -noabo and portable NTFS filesystems."
)

# -------------------------------------------------------------
# Test 6: mount_ntfs_partition with noacsrules for ntfs3
# -------------------------------------------------------------
echo "[Test 6] Testing mount_ntfs_partition with noacsrules for ntfs3..."
(
  MOCK_BIN="$TEST_DIR/mock_bin_mount"
  mkdir -p "$MOCK_BIN"
  export PATH="$MOCK_BIN:$PATH"

  export CALL_LOG="$TEST_DIR/mount_calls.log"

  cat <<'EOF' > "$MOCK_BIN/modinfo"
#!/bin/bash
if [ "$1" = "-F" ] && [ "$2" = "description" ] && [ "$3" = "ntfs" ]; then
  echo "NTFS 1.2/3.x driver"
  exit 0
elif [ "$1" = "ntfs3" ]; then
  echo "NTFS3 driver"
  exit 0
fi
exit 1
EOF
  chmod +x "$MOCK_BIN/modinfo"

  cat <<'EOF' > "$MOCK_BIN/modprobe"
#!/bin/bash
if [ "$1" = "ntfs3" ]; then
  exit 0
fi
exit 1
EOF
  chmod +x "$MOCK_BIN/modprobe"

  cat <<'EOF' > "$MOCK_BIN/mountpoint"
#!/bin/bash
exit 0
EOF
  chmod +x "$MOCK_BIN/mountpoint"

  cat <<'EOF' > "$MOCK_BIN/mktemp"
#!/bin/bash
target="$1"
file="${target%XXXXXX}123456"
touch "$file"
echo "$file"
exit 0
EOF
  chmod +x "$MOCK_BIN/mktemp"

  cat <<'EOF' > "$MOCK_BIN/mount"
#!/bin/bash
echo "mount $*" >> "$CALL_LOG"
exit 0
EOF
  chmod +x "$MOCK_BIN/mount"

  mnt_target="$TEST_DIR/mnt_target"
  mkdir -p "$mnt_target"

  out=$(mount_ntfs_partition "/dev/sdb1" "$mnt_target" "noatime")
  if ! grep -q "mount -i -t ntfs3 -o noacsrules,noatime /dev/sdb1 $mnt_target" "$CALL_LOG"; then
    echo "FAIL: Expected mount call with noacsrules, got:"
    cat "$CALL_LOG"
    exit 1
  fi
  echo "  PASS: mount_ntfs_partition correctly applies noacsrules for ntfs3 read-write mounts."
)

echo "=== All NTFS Permissions and -noabo Logic Tests Passed! ==="
exit 0
