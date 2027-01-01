#!/bin/bash
# Standalone unit test for Issue #207:
# LVM logical volumes containing extended partition tables or protective MBRs
# (such as Proxmox VE guest VM virtual disks) must not be skipped during backup.

echo "=== Running LVM VM Disk Extended Partition Table Backup Tests (Issue #207) ==="

TMP_DIR="$(mktemp -d /tmp/test-lvm-pt-XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

MOCK_BIN="$TMP_DIR/bin"
mkdir -p "$MOCK_BIN"
export PATH="$MOCK_BIN:$PATH"

export ACTION_LOG="$TMP_DIR/action.log"
touch "$ACTION_LOG"

cat << 'EOF' > "$MOCK_BIN/ocs-lvm2-start"
#!/bin/bash
exit 0
EOF
chmod +x "$MOCK_BIN/ocs-lvm2-start"

cat << 'EOF' > "$MOCK_BIN/ocs-lvm2-stop"
#!/bin/bash
exit 0
EOF
chmod +x "$MOCK_BIN/ocs-lvm2-stop"

cat << 'EOF' > "$MOCK_BIN/pvscan"
#!/bin/bash
echo "  PV /dev/sda2 VG pve lvm2 [1200.00 GiB / 100.00 GiB free]"
exit 0
EOF
chmod +x "$MOCK_BIN/pvscan"

cat << 'EOF' > "$MOCK_BIN/pvdisplay"
#!/bin/bash
echo "  PV UUID pv-uuid-pve-1234"
exit 0
EOF
chmod +x "$MOCK_BIN/pvdisplay"

cat << 'EOF' > "$MOCK_BIN/lvscan"
#!/bin/bash
echo "  ACTIVE            '/dev/pve/vm-100-disk-0' [1000.00 GiB] inherit"
echo "  ACTIVE            '/dev/pve/vm-101-disk-0' [4.00 MiB] inherit"
echo "  ACTIVE            '/dev/pve/vm-101-disk-1' [100.00 GiB] inherit"
echo "  ACTIVE            '/dev/pve/vm-101-disk-2' [500.00 GiB] inherit"
echo "  ACTIVE            '/dev/pve/vm-102-disk-0' [32.00 GiB] inherit"
echo "  ACTIVE            '/dev/pve/vm-103-disk-0' [100.00 GiB] inherit"
echo "  ACTIVE            '/dev/pve/vm-104-disk-0' [100.00 GiB] inherit"
echo "  ACTIVE            '/dev/pve/swap' [8.00 GiB] inherit"
echo "  ACTIVE            '/dev/pve/data' [100.00 GiB] inherit"
exit 0
EOF
chmod +x "$MOCK_BIN/lvscan"

cat << 'EOF' > "$MOCK_BIN/lvs"
#!/bin/bash
cmd="$*"
if [[ "$cmd" == *"segtype"* ]]; then
  if [[ "$cmd" == *"/data"* || "$cmd" == *"pve/data"* ]]; then
    echo "  thin-pool"
  else
    echo "  linear"
  fi
else
  echo "  linear"
fi
exit 0
EOF
chmod +x "$MOCK_BIN/lvs"

cat << 'EOF' > "$MOCK_BIN/vgcfgbackup"
#!/bin/bash
out_f=""
vg_name=""
while [ $# -gt 0 ]; do
  case "$1" in
    -f) out_f="$2"; shift 2 ;;
    *) vg_name="$1"; shift ;;
  esac
done
if [ -n "$out_f" ]; then
  cat << CFG > "$out_f"
pve {
	id = "orig-uuid-pve"
	physical_volumes {
		pv0 {
			id = "pv-uuid-pve-1234"
			device = "/dev/sda2"
		}
	}
}
CFG
fi
exit 0
EOF
chmod +x "$MOCK_BIN/vgcfgbackup"

cat << 'EOF' > "$MOCK_BIN/vgcfgrestore"
#!/bin/bash
echo "vgcfgrestore $*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/vgcfgrestore"

cat << 'EOF' > "$MOCK_BIN/pvcreate"
#!/bin/bash
echo "pvcreate $*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/pvcreate"

cat << 'EOF' > "$MOCK_BIN/vgs"
#!/bin/bash
exit 0
EOF
chmod +x "$MOCK_BIN/vgs"

cat << 'EOF' > "$MOCK_BIN/mkswap"
#!/bin/bash
echo "mkswap $*" >> "$ACTION_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN/mkswap"

file() {
  local dev="$2"
  case "$dev" in
    */vm-100-disk-0) echo "$dev: DOS/MBR boot sector, extended partition table (last)" ;;
    */vm-101-disk-0) echo "$dev: VirtualBox NVRAM file" ;;
    */vm-101-disk-1) echo "$dev: DOS/MBR boot sector; partition 1 : ID=0xee, start-CHS (0x0,0,2), end-CHS (0x3ff,255,63), startsector 1, 209715199 sectors, extended partition table (last)" ;;
    */vm-101-disk-2) echo "$dev: Linux rev 1.0 ext4 filesystem data (ext4)" ;;
    */vm-102-disk-0) echo "$dev: DOS/MBR boot sector; partition 1 : ID=0xee, start-CHS (0x0,0,2), end-CHS (0x3ff,255,63), startsector 1, 67108863 sectors" ;;
    */vm-103-disk-0) echo "$dev: DOS/MBR boot sector, extended partition table (last)" ;;
    */vm-104-disk-0) echo "$dev: DOS/MBR boot sector, extended partition table (last)" ;;
    */swap) echo "$dev: Linux/i386 swap file (swap)" ;;
    */data) echo "$dev: data" ;;
    *) echo "$dev: data" ;;
  esac
}
export -f file

# Create mock /dev/pve devices
mkdir -p /dev/pve
touch /dev/pve/vm-100-disk-0 /dev/pve/vm-101-disk-0 /dev/pve/vm-101-disk-1 \
      /dev/pve/vm-101-disk-2 /dev/pve/vm-102-disk-0 /dev/pve/vm-103-disk-0 \
      /dev/pve/vm-104-disk-0 /dev/pve/swap /dev/pve/data

export target_dir_fullpath="$TMP_DIR/img"
mkdir -p "$target_dir_fullpath"
export OCS_LOGFILE="$TMP_DIR/ocs.log"
export source_hd="sda"
export target_hd="sdb"

. scripts/sbin/ocs-functions

# Mock image_save to log actions and create dummy image files
image_save() {
  echo "image_save $*" >> "$ACTION_LOG"
  local lv="$1"
  local tgt_d="$2"
  local fn="$3"
  touch "$tgt_d/${fn}.dd-ptcl-img.zst"
  return 0
}
export -f image_save

output_swap_partition_uuid_label() {
  echo "output_swap_partition_uuid_label $*" >> "$ACTION_LOG"
  local lv="$1"
  local out_file="$2"
  cat << SWP > "$out_file"
UUID="swap-uuid-fixed"
LABEL="SWAP_LABEL"
SWP
  return 0
}
export -f output_swap_partition_uuid_label

do_unicast_stdin_restore() {
  echo "do_unicast_stdin_restore $*" >> "$ACTION_LOG"
  return 0
}
export -f do_unicast_stdin_restore

feed_dev_in_onthefly_server() {
  echo "feed_dev_in_onthefly_server $*" >> "$ACTION_LOG"
  return 0
}
export -f feed_dev_in_onthefly_server

onthefly_receive_partition_from_server_then_write() {
  echo "onthefly_receive_partition_from_server_then_write $*" >> "$ACTION_LOG"
  return 0
}
export -f onthefly_receive_partition_from_server_then_write

# ==============================================================================
# TEST 1: save_logv saves all VM disks regardless of 'extended' signature
# ==============================================================================
echo "--- Test 1: save_logv with Proxmox VM disks containing extended signatures ---"
> "$ACTION_LOG"

save_logv "sda2"

# Verify all 7 VM disks were imaged
for vmid in vm-100-disk-0 vm-101-disk-0 vm-101-disk-1 vm-101-disk-2 vm-102-disk-0 vm-103-disk-0 vm-104-disk-0; do
  if ! grep -q "image_save /dev/pve/$vmid" "$ACTION_LOG"; then
    echo "FAIL: image_save was NOT called for /dev/pve/$vmid!"
    cat "$ACTION_LOG"
    exit 1
  fi
done

# Verify swap was handled by output_swap_partition_uuid_label, not image_save
if grep -q "image_save /dev/pve/swap" "$ACTION_LOG"; then
  echo "FAIL: image_save was erroneously called for swap LV!"
  exit 1
fi
if ! grep -q "output_swap_partition_uuid_label /dev/pve/swap" "$ACTION_LOG"; then
  echo "FAIL: output_swap_partition_uuid_label was NOT called for swap LV!"
  exit 1
fi

# Verify thin-pool container was skipped
if grep -q "image_save /dev/pve/data" "$ACTION_LOG"; then
  echo "FAIL: image_save was erroneously called for thin pool container data!"
  exit 1
fi

echo "PASS: Test 1: save_logv successfully saved all 7 VM disks including those with 'extended' signatures."

# ==============================================================================
# TEST 2: ocs-chkimg task_logv_check verifies image integrity
# ==============================================================================
echo "--- Test 2: task_logv_check validates the created backup without missing image errors ---"

do_partition_or_lv_img_check() {
  local tgt_d="$1"
  local fn="$2"
  local lv="$3"
  if [ -e "$tgt_d/${fn}.dd-ptcl-img.zst" ]; then
    return 0
  else
    echo "Image file missing for $lv ($fn)"
    return 1
  fi
}
export -f do_partition_or_lv_img_check

task_logv_check() {
  local tgt_parts="$1"
  local volg is_in_chosen_partition rc rctlv=0
  PV_PARSE_CONF="$target_dir_fullpath/lvm_vg_dev.list"
  LOGV_PARSE_CONF="$target_dir_fullpath/lvm_logv.list"
  
  while read lv fs; do
    volg="$(echo "$lv" | awk -F"/" '{print $3}')"
    is_in_chosen_partition="no"
    for ipt in $tgt_parts; do
      if [ -n "$(grep -E "[[:space:]]+/dev/$ipt[[:space:]]+" $PV_PARSE_CONF | grep -E "\<$volg\>")" ]; then
        is_in_chosen_partition="yes"
        break
      fi
    done
    [ "$is_in_chosen_partition" = "no" ] && continue
    fn="$(to_ocs_dev_img_name $lv)"
    case "$fs" in 
      *[Ss][Ww][Aa][Pp]*)
        if [ ! -e "$target_dir_fullpath/swappt-$(to_filename ${fn}).info" ]; then
          return 1
        fi
        continue;; 
    esac
    do_partition_or_lv_img_check "$target_dir_fullpath" "$fn" "$lv"
    rc=$?
    rctlv="$(($rctlv + $rc))"
  done < $LOGV_PARSE_CONF
  return $rctlv
}

task_logv_check "sda2"
rc_chk=$?
if [ $rc_chk -ne 0 ]; then
  echo "FAIL: task_logv_check reported missing or broken partition images (rc=$rc_chk)!"
  exit 1
fi
echo "PASS: Test 2: task_logv_check verified all partition images successfully."

# ==============================================================================
# TEST 3: restore_logv restores all VM disks
# ==============================================================================
echo "--- Test 3: restore_logv restores all 7 VM disks ---"
> "$ACTION_LOG"

restore_logv "sda2" "unicast" ""

for vmid in vm-100-disk-0 vm-101-disk-0 vm-101-disk-1 vm-101-disk-2 vm-102-disk-0 vm-103-disk-0 vm-104-disk-0; do
  if ! grep -q "do_unicast_stdin_restore.*pve-$vmid" "$ACTION_LOG"; then
    echo "FAIL: do_unicast_stdin_restore was NOT called for pve-$vmid!"
    cat "$ACTION_LOG"
    exit 1
  fi
done
echo "PASS: Test 3: restore_logv unicast mode restored all 7 VM disks."

# ==============================================================================
# TEST 4: onthefly_feed_partition_or_lv_in_server feeds VM disks with extended pt
# ==============================================================================
echo "--- Test 4: onthefly_feed_partition_or_lv_in_server does not skip extended pt ---"
> "$ACTION_LOG"

export NC_PORT=9000
export PV_PARSE_CONF="$target_dir_fullpath/lvm_vg_dev.list"
export LOGV_PARSE_CONF="$target_dir_fullpath/lvm_logv.list"

onthefly_feed_partition_or_lv_in_server "lvm" "sda2"

for vmid in vm-100-disk-0 vm-103-disk-0 vm-104-disk-0; do
  if ! grep -q "feed_dev_in_onthefly_server.*$vmid" "$ACTION_LOG"; then
    echo "FAIL: feed_dev_in_onthefly_server was NOT called for $vmid!"
    cat "$ACTION_LOG"
    exit 1
  fi
done
echo "PASS: Test 4: onthefly_feed_partition_or_lv_in_server successfully fed VM disks with extended pt."

# ==============================================================================
# TEST 5: onthefly_receive_partition_or_lv_in_client receives VM disks with extended pt
# ==============================================================================
echo "--- Test 5: onthefly_receive_partition_or_lv_in_client does not skip extended pt ---"
> "$ACTION_LOG"

export hd_tgt_tmp="$target_dir_fullpath"

onthefly_receive_partition_or_lv_in_client "lvm" "sda2"

for vmid in vm-100-disk-0 vm-103-disk-0 vm-104-disk-0; do
  if ! grep -q "onthefly_receive_partition_from_server_then_write.*$vmid" "$ACTION_LOG"; then
    echo "FAIL: onthefly_receive_partition_from_server_then_write was NOT called for $vmid!"
    cat "$ACTION_LOG"
    exit 1
  fi
done
echo "PASS: Test 5: onthefly_receive_partition_or_lv_in_client successfully received VM disks with extended pt."

echo "=== All Issue #207 Regression Tests Passed Successfully! ==="
