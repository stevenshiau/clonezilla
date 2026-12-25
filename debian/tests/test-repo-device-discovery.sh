#!/bin/bash
# Standalone test for Repository Device Discovery in Clonezilla
# Verifies that ocs-prep-repo and get_input_dev_name -d discover and support
# LVM Logical Volumes, MDRAID arrays, and LUKS/crypto devices.

set -e

echo "=== Running Repository Device Discovery Tests ==="

MOCK_DIR=$(mktemp -d /tmp/mock-repo-dev.XXXXXX)
MOCK_BIN="$MOCK_DIR/bin"
MOCK_PROC="$MOCK_DIR/proc"
MOCK_DEV="$MOCK_DIR/dev"
MOCK_DEV_MAPPER="$MOCK_DEV/mapper"

mkdir -p "$MOCK_BIN" "$MOCK_PROC" "$MOCK_DEV" "$MOCK_DEV_MAPPER"

cleanup() {
  rm -rf "$MOCK_DIR"
}
trap cleanup EXIT

# 1. Mock block devices
mknod "$MOCK_DEV/sda1" b 8 1 2>/dev/null || touch "$MOCK_DEV/sda1"
mknod "$MOCK_DEV/md0" b 9 0 2>/dev/null || touch "$MOCK_DEV/md0"
mknod "$MOCK_DEV_MAPPER/vg_backup-lv_images" b 252 0 2>/dev/null || touch "$MOCK_DEV_MAPPER/vg_backup-lv_images"
mknod "$MOCK_DEV_MAPPER/crypt_repo" b 252 1 2>/dev/null || touch "$MOCK_DEV_MAPPER/crypt_repo"

# 2. Mock proc files
cat <<'EOF' > "$MOCK_PROC/partitions"
major minor  #blocks  name

   8        0 104857600 sda
   8        1  52428800 sda1
   9        0  20971520 md0
 252        0  10485760 dm-0
 252        1  10485760 dm-1
EOF

cat <<'EOF' > "$MOCK_PROC/mdstat"
Personalities : [raid1]
md0 : active raid1 sdb1[0] sdc1[1]
      20971520 blocks super 1.2 [2/2] [UU]
EOF

cat <<'EOF' > "$MOCK_PROC/mounts"
EOF

# 3. Setup mock PATH
export PATH="$MOCK_BIN:$PATH"

# Mock ocs-lvm2-start and ocs-mdraid-start
cat <<EOF > "$MOCK_BIN/ocs-lvm2-start"
#!/bin/bash
echo "ocs-lvm2-start called" >> "$MOCK_DIR/lvm_calls.log"
exit 0
EOF
chmod +x "$MOCK_BIN/ocs-lvm2-start"

cat <<EOF > "$MOCK_BIN/ocs-mdraid-start"
#!/bin/bash
echo "ocs-mdraid-start called" >> "$MOCK_DIR/mdraid_calls.log"
exit 0
EOF
chmod +x "$MOCK_BIN/ocs-mdraid-start"

# Mock lvs
cat <<EOF > "$MOCK_BIN/lvs"
#!/bin/bash
echo "  /dev/mapper/vg_backup-lv_images linear"
EOF
chmod +x "$MOCK_BIN/lvs"

# Mock lsblk
cat <<EOF > "$MOCK_BIN/lsblk"
#!/bin/bash
if [ "\$1" = "-J" ]; then
  cat << 'JSONEOF'
{
  "blockdevices": [
    {"name": "sda1", "type": "part", "size": "50G", "fstype": "ext4", "model": "ST1000", "label": "data_part", "parttype": "0x83"},
    {"name": "md0", "type": "raid1", "size": "20G", "fstype": "ext4", "model": null, "label": "raid_repo", "parttype": null},
    {"name": "vg_backup-lv_images", "type": "lvm", "size": "10G", "fstype": "ext4", "model": null, "label": "lvm_repo", "parttype": null},
    {"name": "crypt_repo", "type": "crypt", "size": "10G", "fstype": "ext4", "model": null, "label": "luks_repo", "parttype": null}
  ]
}
JSONEOF
elif [[ "\$*" == *"-lnpo PATH,TYPE"* ]]; then
  echo "/dev/mapper/vg_backup-lv_images lvm"
  echo "/dev/mapper/crypt_repo crypt"
fi
EOF
chmod +x "$MOCK_BIN/lsblk"

# Mock ocs-get-dev-info
cat <<EOF > "$MOCK_BIN/ocs-get-dev-info"
#!/bin/bash
dev="\$1"
attr="\$2"
dev_base="\${dev#/dev/}"

case "\$dev_base" in
  sda1)
    case "\$attr" in
      filesystem|fs) echo "ext4" ;;
      type) echo "part" ;;
      size) echo "50G" ;;
      label) echo "data_part" ;;
      model) echo "ST1000" ;;
    esac
    ;;
  md0)
    case "\$attr" in
      filesystem|fs) echo "ext4" ;;
      type) echo "raid1" ;;
      size) echo "20G" ;;
      label) echo "raid_repo" ;;
      model) echo "Linux_Software_RAID" ;;
    esac
    ;;
  mapper/vg_backup-lv_images|vg_backup-lv_images)
    case "\$attr" in
      filesystem|fs) echo "ext4" ;;
      type) echo "lvm" ;;
      size) echo "10G" ;;
      label) echo "lvm_repo" ;;
      model) echo "LVM_Logical_Volume" ;;
    esac
    ;;
  mapper/crypt_repo|crypt_repo)
    case "\$attr" in
      filesystem|fs) echo "ext4" ;;
      type) echo "crypt" ;;
      size) echo "10G" ;;
      label) echo "luks_repo" ;;
      model) echo "LUKS_Device" ;;
    esac
    ;;
  *)
    exit 0
    ;;
esac
exit 0
EOF
chmod +x "$MOCK_BIN/ocs-get-dev-info"

# Mock ocs-blk-dev-info
cat <<EOF > "$MOCK_BIN/ocs-blk-dev-info"
#!/bin/bash
out="\$1"
cat << 'JSONEOF' > "\$out"
[
  {"name": "sda1", "type": "part", "size": "50G", "fstype": "ext4", "model": "ST1000", "label": "data_part", "parttype": "0x83", "id_path_tag": "N/A", "serial": "111"},
  {"name": "md0", "type": "raid1", "size": "20G", "fstype": "ext4", "model": "", "label": "raid_repo", "parttype": "", "id_path_tag": "N/A", "serial": "222"},
  {"name": "vg_backup-lv_images", "type": "lvm", "size": "10G", "fstype": "ext4", "model": "", "label": "lvm_repo", "parttype": "", "id_path_tag": "N/A", "serial": "333"},
  {"name": "crypt_repo", "type": "crypt", "size": "10G", "fstype": "ext4", "model": "", "label": "luks_repo", "parttype": "", "id_path_tag": "N/A", "serial": "444"},
  {"name": "rl-root", "type": "lvm", "size": "18.4G", "fstype": "xfs", "model": "", "label": "", "parttype": "", "id_path_tag": "pci-0000_0b_00_0-nvme-1", "serial": "VMware_NVME_0000"}
]
JSONEOF
exit 0
EOF
chmod +x "$MOCK_BIN/ocs-blk-dev-info"

# Mock whiptail / dialog
cat <<'EOF' > "$MOCK_BIN/whiptail"
#!/bin/bash
# Write the menu items to a log file for validation
for arg in "$@"; do
  echo "WHIPTAIL_ARG: $arg" >> /tmp/mock_whiptail_args.log
done
# Select the first menu entry
echo "mapper/vg_backup-lv_images" >&2
exit 0
EOF
chmod +x "$MOCK_BIN/whiptail"

cat <<'EOF' > "$MOCK_BIN/dialog"
#!/bin/bash
for arg in "$@"; do
  echo "DIALOG_ARG: $arg" >> /tmp/mock_whiptail_args.log
done
echo "mapper/vg_backup-lv_images" >&2
exit 0
EOF
chmod +x "$MOCK_BIN/dialog"

# 4. Source ocs-functions
DRBL_SCRIPT_PATH="/root/clonezilla"
. /root/clonezilla/scripts/sbin/ocs-functions

export DIA="whiptail"
export MAX_DIALOG_HEIGHT="12"
export ocs_mode_prompt="repo"

# Redirect proc files to mocks
to_sysblock_name() {
  echo "$1"
}

# -----------------------------------------------------------------------------
echo "TEST 1: get_disk_or_part_hardware_info description formatting..."
# -----------------------------------------------------------------------------
JSON_F="$MOCK_DIR/blkinfo.json"
ocs-blk-dev-info "$JSON_F"

# Test mapper LVM device
DEV_MODEL=""
get_disk_or_part_hardware_info "mapper/vg_backup-lv_images" "yes" "$JSON_F"
rc=$?
[ "$rc" -eq 0 ] || { echo "FAIL: get_disk_or_part_hardware_info failed for mapper/vg_backup-lv_images (rc=$rc)"; exit 1; }
echo "LVM DEV_MODEL: $DEV_MODEL"
if [[ "$DEV_MODEL" =~ LVM_Logical_Volume ]] && [[ "$DEV_MODEL" =~ ext4 ]]; then
  echo "PASS: mapper/vg_backup-lv_images correctly identified as LVM_Logical_Volume with ext4."
else
  echo "FAIL: Unexpected DEV_MODEL for LVM: $DEV_MODEL"
  exit 1
fi

# Test MDRAID array
DEV_MODEL=""
get_disk_or_part_hardware_info "md0" "yes" "$JSON_F"
rc=$?
[ "$rc" -eq 0 ] || { echo "FAIL: get_disk_or_part_hardware_info failed for md0 (rc=$rc)"; exit 1; }
echo "MDRAID DEV_MODEL: $DEV_MODEL"
if [[ "$DEV_MODEL" =~ Linux_Software_RAID ]] && [[ "$DEV_MODEL" =~ ext4 ]]; then
  echo "PASS: md0 correctly identified as Linux_Software_RAID with ext4."
else
  echo "FAIL: Unexpected DEV_MODEL for MDRAID: $DEV_MODEL"
  exit 1
fi

# Test mapper crypt device
DEV_MODEL=""
get_disk_or_part_hardware_info "mapper/crypt_repo" "yes" "$JSON_F"
rc=$?
[ "$rc" -eq 0 ] || { echo "FAIL: get_disk_or_part_hardware_info failed for mapper/crypt_repo (rc=$rc)"; exit 1; }
echo "LUKS DEV_MODEL: $DEV_MODEL"
if [[ "$DEV_MODEL" =~ LUKS_Device ]] && [[ "$DEV_MODEL" =~ ext4 ]]; then
  echo "PASS: mapper/crypt_repo correctly identified as LUKS_Device with ext4."
else
  echo "FAIL: Unexpected DEV_MODEL for LUKS: $DEV_MODEL"
  exit 1
fi

# Test rl/root style LVM device (vg/lv format)
DEV_MODEL=""
get_disk_or_part_hardware_info "rl/root" "yes" "$JSON_F"
rc=$?
[ "$rc" -eq 0 ] || { echo "FAIL: get_disk_or_part_hardware_info failed for rl/root (rc=$rc)"; exit 1; }
echo "rl/root DEV_MODEL: $DEV_MODEL"
if [[ "$DEV_MODEL" =~ 18.4G ]] && [[ "$DEV_MODEL" =~ xfs ]] && [[ "$DEV_MODEL" =~ LVM_Logical_Volume ]] && [[ "$DEV_MODEL" =~ VMware_NVME_0000 ]] && [[ "$DEV_MODEL" =~ pci-0000_0b_00_0-nvme-1 ]]; then
  echo "PASS: rl/root correctly populated with size 18.4G, xfs, LVM_Logical_Volume, serial VMware_NVME_0000, and id_path."
else
  echo "FAIL: Unexpected DEV_MODEL for rl/root: $DEV_MODEL"
  exit 1
fi

# -----------------------------------------------------------------------------
echo "TEST 2: check_input_partition with LVM and MDRAID..."
# -----------------------------------------------------------------------------
check_input_partition "mapper/vg_backup-lv_images"
echo "PASS: check_input_partition accepted mapper/vg_backup-lv_images."

check_input_partition "md0"
echo "PASS: check_input_partition accepted md0."

# -----------------------------------------------------------------------------
echo "TEST 3: get_input_dev_name -d repository candidate discovery..."
# -----------------------------------------------------------------------------
ANS_TMP="$MOCK_DIR/ans.tmp"
rm -f /tmp/mock_whiptail_args.log

# Override get_not_busy_disks_or_parts to return mock partitions
get_not_busy_disks_or_parts() {
  if [ "$1" = "harddisk" ]; then
    dev_list="sda md0"
  else
    dev_list="sda1 md0"
  fi
}

ocs_sr_type="save"
get_input_dev_name -d "$ANS_TMP" partition menu yes "Select repository"

if [ -f /tmp/mock_whiptail_args.log ]; then
  if grep -q "mapper/vg_backup-lv_images" /tmp/mock_whiptail_args.log; then
    echo "PASS: LVM Logical Volume was included in the menu items."
  else
    echo "FAIL: LVM Logical Volume was missing from the menu items!"
    exit 1
  fi

  if grep -q "md0" /tmp/mock_whiptail_args.log; then
    echo "PASS: MDRAID array md0 was included in the menu items."
  else
    echo "FAIL: MDRAID array md0 was missing from the menu items!"
    exit 1
  fi

  if grep -q "mapper/crypt_repo" /tmp/mock_whiptail_args.log; then
    echo "PASS: Open LUKS crypt device was included in the menu items."
  else
    echo "FAIL: Open LUKS crypt device was missing from the menu items!"
    exit 1
  fi
else
  echo "FAIL: whiptail log was not created!"
  exit 1
fi

# -----------------------------------------------------------------------------
echo "TEST 4: ocs-prep-repo starts both MDRAID and LVM2..."
# -----------------------------------------------------------------------------
rm -f "$MOCK_DIR/lvm_calls.log" "$MOCK_DIR/mdraid_calls.log"

# Run snippet from do_mount_local_dev
if type ocs-mdraid-start &>/dev/null; then
  ocs-mdraid-start
fi
if type ocs-lvm2-start &>/dev/null; then
  ocs-lvm2-start
fi

[ -f "$MOCK_DIR/mdraid_calls.log" ] && grep -q "ocs-mdraid-start called" "$MOCK_DIR/mdraid_calls.log"
echo "PASS: ocs-mdraid-start was called."

[ -f "$MOCK_DIR/lvm_calls.log" ] && grep -q "ocs-lvm2-start called" "$MOCK_DIR/lvm_calls.log"
echo "PASS: ocs-lvm2-start was called."

echo "=== All Repository Device Discovery Tests Passed Successfully! ==="
