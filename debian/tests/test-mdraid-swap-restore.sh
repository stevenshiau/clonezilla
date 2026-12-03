#!/bin/bash
# Test script for MDRAID swap partition restoration and UUID preservation

set -e

echo "=== Running MDRAID Swap Device Restoration Tests ==="

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

TEST_DIR="$(mktemp -d /tmp/test-mdraid-swap.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT

MOCK_BIN="$TEST_DIR/bin"
MOCK_PROC="$TEST_DIR/proc"
MOCK_DEV="$TEST_DIR/dev"
MOCK_DRBL="$TEST_DIR/drbl"
mkdir -p "$MOCK_BIN" "$MOCK_PROC" "$MOCK_DEV" "$MOCK_DRBL/sbin"

# Copy system drbl scripts, lang, and overlay repo ocs-functions
if [ -d /usr/share/drbl ]; then
  cp -a /usr/share/drbl/* "$MOCK_DRBL/" 2>/dev/null || true
fi
cp "$SCRIPT_DIR/scripts/sbin/ocs-functions" "$MOCK_DRBL/sbin/ocs-functions"

ACTION_LOG="$TEST_DIR/actions.log"

# Mock mkswap
cat <<EOF > "$MOCK_BIN/mkswap"
#!/bin/bash
echo "MKSWAP: \$*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/mkswap"

# Mock mdadm
cat <<EOF > "$MOCK_BIN/mdadm"
#!/bin/bash
echo "MDADM: \$*" >> "$ACTION_LOG"
case "\$1" in
  --create)
    echo "CREATE-ARRAY: \$2 with \${@:3}" >> "$ACTION_LOG"
    exit 0
    ;;
esac
exit 0
EOF
chmod +x "$MOCK_BIN/mdadm"

# Mock udevadm
cat <<'EOF' > "$MOCK_BIN/udevadm"
#!/bin/bash
exit 0
EOF
chmod +x "$MOCK_BIN/udevadm"

# Mock ocs-mdraid-stop
cat <<'EOF' > "$MOCK_BIN/ocs-mdraid-stop"
#!/bin/bash
exit 0
EOF
chmod +x "$MOCK_BIN/ocs-mdraid-stop"

# Mock awk and grep for /proc/mdstat redirection
cat <<EOF > "$MOCK_BIN/awk"
#!/bin/bash
args=()
for a in "\$@"; do
  if [ "\$a" = "/proc/mdstat" ]; then
    args+=("$MOCK_PROC/mdstat")
  elif [ "\$a" = "/proc/mounts" ]; then
    args+=("$MOCK_PROC/mounts")
  else
    args+=("\$a")
  fi
done
exec /usr/bin/awk "\${args[@]}"
EOF
chmod +x "$MOCK_BIN/awk"

cat <<EOF > "$MOCK_BIN/grep"
#!/bin/bash
args=()
for a in "\$@"; do
  if [ "\$a" = "/proc/mdstat" ]; then
    args+=("$MOCK_PROC/mdstat")
  elif [ "\$a" = "/proc/mounts" ]; then
    args+=("$MOCK_PROC/mounts")
  else
    args+=("\$a")
  fi
done
exec /bin/grep "\${args[@]}"
EOF
chmod +x "$MOCK_BIN/grep"

# Mock partclone
for tool in partclone.vfat partclone.xfs partclone.ext4 partclone.dd; do
  cat <<EOF > "$MOCK_BIN/$tool"
#!/bin/bash
echo "PARTCLONE: \$*" >> "$ACTION_LOG"
exit 0
EOF
  chmod +x "$MOCK_BIN/$tool"
done

# Setup mock image directory
IMG_DIR="$TEST_DIR/img-test"
mkdir -p "$IMG_DIR"

# 1. GPT partition table for nvme0n1 (64GB)
cat <<'EOF' > "$IMG_DIR/nvme0n1-pt.parted"
Model: NVMe Device (nvme)
Disk /dev/nvme0n1: 64.0GB
Sector size (logical/physical): 512B/512B
Partition Table: gpt
Disk Flags: 

Number  Start   End     Size    File system  Name  Flags
 1      1049kB  1075MB  1074MB  fat16              boot, esp
 2      1075MB  2149MB  1074MB  xfs
 3      2149MB  6442MB  4294MB                     raid
 4      6442MB  64.0GB  57.6GB                     raid
EOF

# 2. GPT partition table for nvme0n2 (35GB)
cat <<'EOF' > "$IMG_DIR/nvme0n2-pt.parted"
Model: NVMe Device (nvme)
Disk /dev/nvme0n2: 35.0GB
Sector size (logical/physical): 512B/512B
Partition Table: gpt
Disk Flags: 

Number  Start   End     Size    File system  Name  Flags
 1      1049kB  5369MB  5368MB                     raid
 2      5369MB  35.0GB  29.6GB                     raid
EOF

# 3. MDRAID config files
cat <<'EOF' > "$IMG_DIR/md126-config.env"
MD_UUID="c126-uuid-1111"
MD_NAME="spider:swap"
MD_META="1.2"
MD_LEVEL="raid1"
MD_DEVICES_COUNT="2"
MD_CHUNK=""
MD_LAYOUT=""
MD_MEMBERS_ORDERED="/dev/nvme0n1p3 /dev/nvme0n2p1"
EOF

cat <<'EOF' > "$IMG_DIR/md127-config.env"
MD_UUID="c127-uuid-2222"
MD_NAME="spider:root"
MD_META="1.2"
MD_LEVEL="raid1"
MD_DEVICES_COUNT="2"
MD_CHUNK=""
MD_LAYOUT=""
MD_MEMBERS_ORDERED="/dev/nvme0n1p4 /dev/nvme0n2p2"
EOF

# 4. Swap info for md126 with exact Rocky Linux UUID
SWAP_UUID="0e516405-9835-4e07-9263-4b15053a8d41"
cat <<EOF > "$IMG_DIR/swappt-md126.info"
UUID="$SWAP_UUID"
LABEL=""
EOF

# 5. parts file contains only data partitions (swap is never in parts)
cat <<'EOF' > "$IMG_DIR/parts"
nvme0n1p1 nvme0n1p2 md127
EOF

cat <<'EOF' > "$IMG_DIR/disk"
nvme0n1 nvme0n2
EOF

cat <<'EOF' > "$IMG_DIR/device_name_converted.info"
orig_dev_list="sda sdb"
new_dev_list="nvme0n1 nvme0n2"
EOF

# Mock proc/partitions
cat <<'EOF' > "$MOCK_PROC/partitions"
major minor  #blocks  name
 259     0   625142448 nvme0n1
 259     1     1048576 nvme0n1p1
 259     2     1048576 nvme0n1p2
 259     3     4194304 nvme0n1p3
 259     4    56222720 nvme0n1p4
 259     5   341834240 nvme0n2
 259     6     5242880 nvme0n2p1
 259     7    28940544 nvme0n2p2
   9   126     4194304 md126
   9   127    28940544 md127
   9   200     4194304 md200
   9   201    28940544 md201
EOF

# Mock /proc/mdstat
cat <<'EOF' > "$MOCK_PROC/mdstat"
Personalities : [raid1]
md126 : active (read-only) raid1 nvme0n1p3[0] nvme0n2p1[1]
      4194304 blocks super 1.2 [2/2] [UU]
md127 : active raid1 nvme0n1p4[0] nvme0n2p2[1]
      28940544 blocks super 1.2 [2/2] [UU]
unused devices: <none>
EOF

# -----------------------------------------------------------------------------
# TEST 1: task_restoreparts recreates standalone MDRAID swap on /dev/md126
# -----------------------------------------------------------------------------
echo "TEST 1: Testing standalone MDRAID swap recreation with UUID preservation..."
> "$ACTION_LOG"

(
  export PATH="$MOCK_BIN:$PATH"
  export DRBL_SCRIPT_PATH="$MOCK_DRBL"
  export ocs_sr_type="restoredisk"
  export INTENDED_TARGET_HD="nvme0n1 nvme0n2 md126 md127"
  export target_parts="nvme0n1p1 nvme0n1p2 md127"
  export ocsroot="$TEST_DIR"
  export target_dir="img-test"
  export OCS_LOGFILE="$TEST_DIR/ocs.log"
  export create_part="no"
  export install_grub="no"
  export do_update_initrd="no"
  export resize_partition="no"
  export restore_ebr="no"
  export restore_mbr="no"
  export update_efi_nvram="no"
  export dump_mbr_in_the_end="no"
  export create_temp_img_flag="done"

  . "$MOCK_DRBL/sbin/ocs-functions"

  # Stub helper functions
  screen_not_blank() { :; }
  active_proc_partitions() { :; }
  inform_kernel_partition_table_changed() { :; }
  check_if_dev_busy() { :; }
  tune_nvme_block_queue_settings() { :; }
  rm_tmp_cnvt_img() { :; }
  check_specify_hd_exists() { return 0; }
  check_specify_part_exists() { return 0; }
  check_mbr_gpt_partition_table() { return 0; }
  countdown_or_confirm_before_restore() { return 0; }
  is_partclone_support_fs() { return 0; }
  clean_filesystem_header_in_dev() {
    echo "WIPE-HEADER: $*" >> "$ACTION_LOG"
  }
  do_unicast_stdin_restore() { return 0; }
  blockdev() { return 0; }

  gen_proc_partitions_map_file() {
    partition_table="$(mktemp /tmp/parttable-ocs.XXXXXX)"
    cp "$MOCK_PROC/partitions" "$partition_table"
  }

  task_restoreparts "$target_dir" "$target_parts"
)

# Verify clean_filesystem_header_in_dev was called for /dev/md126
if ! grep -q "WIPE-HEADER: /dev/md126" "$ACTION_LOG"; then
  echo "FAIL: Expected clean_filesystem_header_in_dev on /dev/md126 before mkswap!"
  echo "Action log:"
  cat "$ACTION_LOG"
  exit 1
fi
echo "PASS: clean_filesystem_header_in_dev wiped stale signatures on /dev/md126 before mkswap."

# Verify mkswap was called for /dev/md126 with the exact UUID
if ! grep -q "MKSWAP:.*-U $SWAP_UUID /dev/md126" "$ACTION_LOG"; then
  echo "FAIL: Expected mkswap with UUID $SWAP_UUID on /dev/md126!"
  echo "Action log:"
  cat "$ACTION_LOG"
  exit 1
fi
echo "PASS: mkswap was correctly executed on /dev/md126 with preserved UUID $SWAP_UUID."

# -----------------------------------------------------------------------------
# TEST 2: Verify MD array is set to read-write mode before mkswap
# -----------------------------------------------------------------------------
echo "TEST 2: Verifying mdadm --readwrite is invoked on /dev/md126 before mkswap..."
if ! grep -q "MDADM: --readwrite /dev/md126" "$ACTION_LOG"; then
  echo "FAIL: Expected mdadm --readwrite on /dev/md126 before mkswap!"
  exit 1
fi
echo "PASS: mdadm --readwrite was verified on /dev/md126."

# -----------------------------------------------------------------------------
# TEST 3: Shadow target mapping support (e.g. md126 -> md200 in d2d clone)
# -----------------------------------------------------------------------------
echo "TEST 3: Testing standalone swap creation with shadow mapping..."
> "$ACTION_LOG"

cat <<'EOF' > "$IMG_DIR/md_tgt_map.info"
md126 md200
md127 md201
EOF

(
  export PATH="$MOCK_BIN:$PATH"
  export DRBL_SCRIPT_PATH="$MOCK_DRBL"
  export ocs_sr_type="restoredisk"
  export INTENDED_TARGET_HD="nvme0n1 nvme0n2 md126 md127"
  export target_parts="nvme0n1p1 nvme0n1p2 md127"
  export ocsroot="$TEST_DIR"
  export target_dir="img-test"
  export OCS_LOGFILE="$TEST_DIR/ocs.log"
  export create_part="no"
  export install_grub="no"
  export do_update_initrd="no"
  export resize_partition="no"
  export restore_ebr="no"
  export restore_mbr="no"
  export update_efi_nvram="no"
  export dump_mbr_in_the_end="no"
  export create_temp_img_flag="done"

  . "$MOCK_DRBL/sbin/ocs-functions"

  screen_not_blank() { :; }
  active_proc_partitions() { :; }
  inform_kernel_partition_table_changed() { :; }
  check_if_dev_busy() { :; }
  tune_nvme_block_queue_settings() { :; }
  rm_tmp_cnvt_img() { :; }
  check_specify_hd_exists() { return 0; }
  check_specify_part_exists() { return 0; }
  check_mbr_gpt_partition_table() { return 0; }
  countdown_or_confirm_before_restore() { return 0; }
  is_partclone_support_fs() { return 0; }
  clean_filesystem_header_in_dev() { :; }
  do_unicast_stdin_restore() { return 0; }
  blockdev() { return 0; }

  gen_proc_partitions_map_file() {
    partition_table="$(mktemp /tmp/parttable-ocs.XXXXXX)"
    cp "$MOCK_PROC/partitions" "$partition_table"
  }

  task_restoreparts "$target_dir" "$target_parts"
)

if ! grep -q "MKSWAP:.*-U $SWAP_UUID /dev/md200" "$ACTION_LOG"; then
  echo "FAIL: Expected mkswap on mapped shadow device /dev/md200!"
  echo "Action log:"
  cat "$ACTION_LOG"
  exit 1
fi
echo "PASS: mkswap correctly targeted mapped shadow device /dev/md200."

# -----------------------------------------------------------------------------
# TEST 4: Standalone swap recreation when target_hd omits the swap array
# -----------------------------------------------------------------------------
echo "TEST 4: Testing standalone swap recreation when target_hd omits the swap array..."
> "$ACTION_LOG"
rm -f "$IMG_DIR/md_tgt_map.info"

(
  export PATH="$MOCK_BIN:$PATH"
  export DRBL_SCRIPT_PATH="$MOCK_DRBL"
  export ocs_sr_type="restoredisk"
  unset INTENDED_TARGET_HD
  export target_parts="nvme0n1p1 nvme0n1p2"
  export ocsroot="$TEST_DIR"
  export target_dir="img-test"
  export OCS_LOGFILE="$TEST_DIR/ocs.log"
  export create_part="no"
  export install_grub="no"
  export do_update_initrd="no"
  export resize_partition="no"
  export restore_ebr="no"
  export restore_mbr="no"
  export update_efi_nvram="no"
  export dump_mbr_in_the_end="no"
  export create_temp_img_flag="done"

  . "$MOCK_DRBL/sbin/ocs-functions"

  screen_not_blank() { :; }
  active_proc_partitions() { :; }
  inform_kernel_partition_table_changed() { :; }
  check_if_dev_busy() { :; }
  tune_nvme_block_queue_settings() { :; }
  rm_tmp_cnvt_img() { :; }
  check_specify_hd_exists() { return 0; }
  check_specify_part_exists() { return 0; }
  check_mbr_gpt_partition_table() { return 0; }
  countdown_or_confirm_before_restore() { return 0; }
  is_partclone_support_fs() { return 0; }
  clean_filesystem_header_in_dev() { :; }
  do_unicast_stdin_restore() { return 0; }
  blockdev() { return 0; }

  gen_proc_partitions_map_file() {
    partition_table="$(mktemp /tmp/parttable-ocs.XXXXXX)"
    cp "$MOCK_PROC/partitions" "$partition_table"
  }

  task_restoreparts "$target_dir" "$target_parts"
)

if ! grep -q "MKSWAP:.*-U $SWAP_UUID /dev/md126" "$ACTION_LOG"; then
  echo "FAIL: Expected standalone scan to run mkswap on /dev/md126!"
  echo "Action log:"
  cat "$ACTION_LOG"
  exit 1
fi
echo "PASS: Standalone scan successfully formatted /dev/md126 with UUID $SWAP_UUID when omitted from target_hd."

# -----------------------------------------------------------------------------
# TEST 5: Verify ocs-restore-mdraid-layout preserves original array names and UUIDs
# when device_name_converted.info is present during image restore (empty /proc/mdstat)
# -----------------------------------------------------------------------------
echo "TEST 5: Testing ocs-restore-mdraid-layout array name & UUID preservation during image restore..."
> "$ACTION_LOG"
rm -f "$IMG_DIR/md_tgt_map.info"
> "$MOCK_PROC/mdstat"

(
  export PATH="$MOCK_BIN:$PATH"
  export DRBL_SCRIPT_PATH="$MOCK_DRBL"
  "$SCRIPT_DIR/sbin/ocs-restore-mdraid-layout" -b "$IMG_DIR" nvme0n1 nvme0n2 md126 md127
)

# Ensure shadow mapping was NOT generated
if [ -f "$IMG_DIR/md_tgt_map.info" ]; then
  echo "FAIL: md_tgt_map.info should NOT be created during standard image restore!"
  cat "$IMG_DIR/md_tgt_map.info"
  exit 1
fi

# Ensure arrays were created under original names (md126, md127), not shadow devices (md200, md201)
if ! grep -q "CREATE-ARRAY: /dev/md126" "$ACTION_LOG"; then
  echo "FAIL: Expected mdadm --create on original device /dev/md126!"
  exit 1
fi

if ! grep -q "CREATE-ARRAY: /dev/md127" "$ACTION_LOG"; then
  echo "FAIL: Expected mdadm --create on original device /dev/md127!"
  exit 1
fi

# Ensure MD_UUID was preserved
if ! grep -q "CREATE-ARRAY: /dev/md126.*--uuid=c126-uuid-1111" "$ACTION_LOG"; then
  echo "FAIL: Expected --uuid=c126-uuid-1111 on /dev/md126 creation!"
  exit 1
fi

if ! grep -q "CREATE-ARRAY: /dev/md127.*--uuid=c127-uuid-2222" "$ACTION_LOG"; then
  echo "FAIL: Expected --uuid=c127-uuid-2222 on /dev/md127 creation!"
  exit 1
fi

echo "PASS: ocs-restore-mdraid-layout preserved original array names and UUIDs during converted image restore."

echo "=== All MDRAID Swap Device Restoration Tests Passed Successfully! ==="
exit 0
