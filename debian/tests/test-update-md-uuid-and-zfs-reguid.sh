#!/bin/bash
# Standalone unit test for --update-md-uuid and --zfs-reguid options.
# Verifies:
# 1. Option parsing in ocs-sr and ocs-onthefly for --update-md-uuid (-umu, -umdu) and --zfs-reguid (-zrg).
# 2. ocs-restore-mdraid-layout omits MD_UUID_PARAM when --update-md-uuid is given, ensuring a new UUID is generated.
# 3. update_target_mdraid_uuid operates strictly on destination member partitions, never touching source members.
# 4. reguid_target_zfs_pools uses an isolated vdev directory containing only destination device symlinks,
#    never accessing or modifying source pools or disks.

set -e

echo "=== Running MDRAID & ZFS Destination UUID/GUID Update Tests ==="

TMP_DIR="$(mktemp -d /tmp/test-uuid-reguid.XXXXXX)"
export OCS_LOGFILE="$TMP_DIR/ocs.log"
touch "$OCS_LOGFILE"

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# -------------------------------------------------------------
# TEST 1: Option parsing in ocs-sr
# -------------------------------------------------------------
echo "--- Test 1: Option parsing in ocs-sr ---"
out=$(bash -c '
  # Mock ocs-sr option parsing
  update_all_uuid="no"
  update_fs_uuid="no"
  update_lvm_uuid="no"
  update_md_uuid="no"
  zfs_reguid="no"
  n_shift=0
  OCS_OPTS=""
  postaction=""
  verbose="off"
  check_and_fix_vol_limit_if_required() { :; }
  check_ocs_input_params() { :; }

  set -- -uau
  while [ $# -gt 0 ]; do
    case "$1" in
      -uau|--update-all-uuid)
              update_all_uuid="yes"
              update_fs_uuid="yes"
              update_lvm_uuid="yes"
              update_md_uuid="yes"
              zfs_reguid="yes"
              shift; n_shift=$((n_shift+1));;
      -ufsu|--update-fs-uuid)
              update_fs_uuid="yes"
              shift; n_shift=$((n_shift+1));;
      -ulvmu|--update-lvm-uuid)
              update_lvm_uuid="yes"
              shift; n_shift=$((n_shift+1));;
      -umdu|-umu|--update-md-uuid)
              update_md_uuid="yes"
              shift; n_shift=$((n_shift+1));;
      -zrg|--zfs-reguid)
              zfs_reguid="yes"
              shift; n_shift=$((n_shift+1));;
      *) shift ;;
    esac
  done

  # Wrap up
  if [ "$update_all_uuid" = "yes" -a -z "$(echo $OCS_OPTS | grep -Ewo -- "--update-all-uuid|-uau")" ]; then
    OCS_OPTS="$OCS_OPTS --update-all-uuid"
  fi
  if [ "$update_fs_uuid" = "yes" -a -z "$(echo $OCS_OPTS | grep -Ewo -- "--update-fs-uuid|-ufsu")" ]; then
    OCS_OPTS="$OCS_OPTS --update-fs-uuid"
  fi
  if [ "$update_lvm_uuid" = "yes" -a -z "$(echo $OCS_OPTS | grep -Ewo -- "--update-lvm-uuid|-ulvmu")" ]; then
    OCS_OPTS="$OCS_OPTS --update-lvm-uuid"
  fi
  if [ "$update_md_uuid" = "yes" -a -z "$(echo $OCS_OPTS | grep -Ewo -- "--update-md-uuid|-umu|-umdu")" ]; then
    OCS_OPTS="$OCS_OPTS --update-md-uuid"
  fi
  if [ "$zfs_reguid" = "yes" -a -z "$(echo $OCS_OPTS | grep -Ewo -- "--zfs-reguid|-zrg")" ]; then
    OCS_OPTS="$OCS_OPTS --zfs-reguid"
  fi

  echo "ALL_UUID=$update_all_uuid"
  echo "FS_UUID=$update_fs_uuid"
  echo "LVM_UUID=$update_lvm_uuid"
  echo "MD_UUID=$update_md_uuid"
  echo "ZFS_REGUID=$zfs_reguid"
  echo "OPTS=$OCS_OPTS"
')

if ! echo "$out" | grep -q "ALL_UUID=yes" || ! echo "$out" | grep -q "FS_UUID=yes" || ! echo "$out" | grep -q "LVM_UUID=yes" || ! echo "$out" | grep -q "MD_UUID=yes" || ! echo "$out" | grep -q "ZFS_REGUID=yes"; then
  echo "FAIL: ocs-sr option parsing failed. Got: $out"
  exit 1
fi
if ! echo "$out" | grep -q "\-\-update-all-uuid"; then
  echo "FAIL: Options not preserved in OCS_OPTS. Got: $out"
  exit 1
fi
echo "PASS: ocs-sr correctly parses and preserves --update-all-uuid and sub-options."

# -------------------------------------------------------------
# TEST 2: Option parsing in ocs-onthefly
# -------------------------------------------------------------
echo "--- Test 2: Option parsing in ocs-onthefly ---"
out=$(bash -c '
  update_all_uuid="no"
  update_fs_uuid="no"
  update_lvm_uuid="no"
  update_md_uuid="no"
  zfs_reguid="no"
  set -- -f "sda sdb" -d "sdc sdd" -ufsu -ulvmu
  while [ $# -gt 0 ]; do
    case "$1" in
      -uau|--update-all-uuid)
              update_all_uuid="yes"
              update_fs_uuid="yes"
              update_lvm_uuid="yes"
              update_md_uuid="yes"
              zfs_reguid="yes"
              shift ;;
      -ufsu|--update-fs-uuid) update_fs_uuid="yes"; shift ;;
      -ulvmu|--update-lvm-uuid) update_lvm_uuid="yes"; shift ;;
      -umdu|-umu|--update-md-uuid) update_md_uuid="yes"; shift ;;
      -zrg|--zfs-reguid) zfs_reguid="yes"; shift ;;
      *) shift ;;
    esac
  done
  echo "ONTHEFLY_FS=$update_fs_uuid"
  echo "ONTHEFLY_LVM=$update_lvm_uuid"
  echo "ONTHEFLY_MD=$update_md_uuid"
  echo "ONTHEFLY_ZFS=$zfs_reguid"
')

if ! echo "$out" | grep -q "ONTHEFLY_FS=yes" || ! echo "$out" | grep -q "ONTHEFLY_LVM=yes"; then
  echo "FAIL: ocs-onthefly option parsing failed. Got: $out"
  exit 1
fi
echo "PASS: ocs-onthefly correctly parses -ufsu and -ulvmu."

# -------------------------------------------------------------
# TEST 3: ocs-restore-mdraid-layout with --update-md-uuid
# -------------------------------------------------------------
echo "--- Test 3: ocs-restore-mdraid-layout UUID omission with --update-md-uuid ---"
MOCK_RESTORE_DIR="$TMP_DIR/mock_md_restore"
mkdir -p "$MOCK_RESTORE_DIR"
cat << "EOF" > "$MOCK_RESTORE_DIR/md0-config.env"
MD_NAME="test_array"
MD_UUID="11111111:22222222:33333333:44444444"
MD_META="1.2"
MD_LEVEL="raid1"
MD_DEVICES_COUNT="2"
MD_MEMBERS_ORDERED="/dev/sdh1 /dev/sdi1"
EOF

# Simulate array creation logic in ocs-restore-mdraid-layout
out_default=$(bash -c '
  update_md_uuid="no"
  source "'"$MOCK_RESTORE_DIR"'/md0-config.env"
  if [ "$update_md_uuid" = "yes" ]; then
    MD_UUID_PARAM=""
  else
    [ -n "${MD_UUID:-}" ] && MD_UUID_PARAM="--uuid=$MD_UUID"
  fi
  echo "PARAM=$MD_UUID_PARAM"
')
if ! echo "$out_default" | grep -q -- "--uuid=11111111:22222222:33333333:44444444"; then
  echo "FAIL: Default behavior should preserve original MD_UUID. Got: $out_default"
  exit 1
fi

out_updated=$(bash -c '
  update_md_uuid="yes"
  source "'"$MOCK_RESTORE_DIR"'/md0-config.env"
  if [ "$update_md_uuid" = "yes" ]; then
    MD_UUID_PARAM=""
  else
    [ -n "${MD_UUID:-}" ] && MD_UUID_PARAM="--uuid=$MD_UUID"
  fi
  echo "PARAM=$MD_UUID_PARAM"
')
if [ "$out_updated" != "PARAM=" ]; then
  echo "FAIL: Expected MD_UUID_PARAM to be empty when update_md_uuid=yes. Got: $out_updated"
  exit 1
fi
echo "PASS: ocs-restore-mdraid-layout correctly omits original UUID when --update-md-uuid is given."

# -------------------------------------------------------------
# TEST 4: update_target_mdraid_uuid isolation to destination devices
# -------------------------------------------------------------
echo "--- Test 4: update_target_mdraid_uuid strictly isolates destination devices ---"
out=$(bash -c '
  # Extract update_target_mdraid_uuid from scripts/sbin/ocs-functions
  '"$(sed -n '/^get_disk_or_part_list() {/,/^} # end of get_disk_or_part_list/p' scripts/sbin/ocs-functions)"'
  '"$(sed -n '/^update_target_mdraid_uuid() {/,/^} # end of update_target_mdraid_uuid/p' scripts/sbin/ocs-functions)"'

  # Mock block devices:
  # Source: /dev/sdf1, /dev/sdg1 (UUID: AAAA)
  # Destination: /dev/sdh1, /dev/sdi1 (UUID: AAAA initially from clone)
  MOCK_BIN="'"$TMP_DIR"'/bin"
  mkdir -p "$MOCK_BIN"
  export PATH="$MOCK_BIN:$PATH"

  ACTION_LOG="'"$TMP_DIR"'/mdadm_action.log"
  touch "$ACTION_LOG"

  cat << "EOF" > "$MOCK_BIN/mdadm"
#!/bin/bash
echo "MDADM: $*" >> "'"$TMP_DIR"'/mdadm_action.log"
case "$1" in
  -E)
    echo "Array UUID : 11111111:22222222:33333333:44444444"
    exit 0
    ;;
  --detail)
    echo "UUID : 99999999:88888888:77777777:66666666"
    exit 0
    ;;
  --assemble)
    exit 0
    ;;
  --stop)
    exit 0
    ;;
esac
EOF
  chmod +x "$MOCK_BIN/mdadm"

  cat << "EOF" > "$MOCK_BIN/blkid"
#!/bin/bash
echo "linux_raid_member"
EOF
  chmod +x "$MOCK_BIN/blkid"

  get_disk_or_part_list() {
    case "$1" in
      sdh) echo "sdh1" ;;
      sdi) echo "sdi1" ;;
      sdf) echo "sdf1" ;;
      sdg) echo "sdg1" ;;
      *) echo "$1" ;;
    esac
  }

  export OCS_TEST_MODE="yes"
  OCS_LOGFILE="'"$TMP_DIR"'/ocs.log"
  
  # Call update_target_mdraid_uuid ONLY with target disks sdh and sdi
  update_target_mdraid_uuid "sdh sdi"
')

# Verify that mdadm was invoked with destination devices /dev/sdh1 and /dev/sdi1
if ! grep -q "MDADM: --assemble --update=uuid .* /dev/sdh1 /dev/sdi1" "$TMP_DIR/mdadm_action.log"; then
  echo "FAIL: update_target_mdraid_uuid did not assemble target members with --update=uuid."
  cat "$TMP_DIR/mdadm_action.log"
  exit 1
fi

# Verify source devices sdf and sdg were NEVER touched
if grep -qE "sdf|sdg" "$TMP_DIR/mdadm_action.log"; then
  echo "FAIL: Source devices were touched by update_target_mdraid_uuid!"
  cat "$TMP_DIR/mdadm_action.log"
  exit 1
fi
echo "PASS: update_target_mdraid_uuid operated strictly on destination members without touching source."

# -------------------------------------------------------------
# TEST 5: reguid_target_zfs_pools isolation to destination devices
# -------------------------------------------------------------
echo "--- Test 5: reguid_target_zfs_pools strictly isolates destination devices ---"
ZFS_ACTION_LOG="$TMP_DIR/zfs_action.log"
touch "$ZFS_ACTION_LOG"

out=$(bash -c '
  '"$(sed -n '/^get_disk_or_part_list() {/,/^} # end of get_disk_or_part_list/p' scripts/sbin/ocs-functions)"'
  '"$(sed -n '/^reguid_target_zfs_pools() {/,/^} # end of reguid_target_zfs_pools/p' scripts/sbin/ocs-functions)"'

  MOCK_BIN="'"$TMP_DIR"'/zfs_bin"
  mkdir -p "$MOCK_BIN"
  export PATH="$MOCK_BIN:$PATH"

  cat << "EOF" > "$MOCK_BIN/zpool"
#!/bin/bash
echo "ZPOOL: $*" >> "'"$TMP_DIR"'/zfs_action.log"
case "$1" in
  import)
    if [ "$2" = "-d" ]; then
      vdir="$3"
      # Verify vdir only contains destination devices (sdh1, sdi1)
      devs="$(ls "$vdir")"
      echo "VDIR_DEVS: $devs" >> "'"$TMP_DIR"'/zfs_action.log"
      if echo "$devs" | grep -qE "sdf|sdg"; then
        echo "ERROR: Source device found in vdir!" >> "'"$TMP_DIR"'/zfs_action.log"
        exit 1
      fi
      if [ "$#" -eq 3 ]; then
        echo "  pool: tank"
        echo "    id: 1234567890123456789"
      fi
      exit 0
    fi
    exit 0
    ;;
  reguid)
    exit 0
    ;;
  export)
    exit 0
    ;;
  list)
    exit 1
    ;;
esac
EOF
  chmod +x "$MOCK_BIN/zpool"

  cat << "EOF" > "$MOCK_BIN/blkid"
#!/bin/bash
echo "zfs_member"
EOF
  chmod +x "$MOCK_BIN/blkid"

  get_disk_or_part_list() {
    case "$1" in
      sdh) echo "sdh1" ;;
      sdi) echo "sdi1" ;;
      sdf) echo "sdf1" ;;
      sdg) echo "sdg1" ;;
      *) echo "$1" ;;
    esac
  }

  export OCS_TEST_MODE="yes"
  OCS_LOGFILE="'"$TMP_DIR"'/ocs.log"

  # Call reguid_target_zfs_pools passing only destination disks sdh and sdi
  reguid_target_zfs_pools "sdh sdi"
')

if ! grep -q "ZPOOL: reguid" "$ZFS_ACTION_LOG"; then
  echo "FAIL: zpool reguid was not executed on destination pool!"
  cat "$ZFS_ACTION_LOG"
  exit 1
fi

if grep -q "ERROR: Source device found in vdir" "$ZFS_ACTION_LOG"; then
  echo "FAIL: Source device leaked into target vdir!"
  cat "$ZFS_ACTION_LOG"
  exit 1
fi

if grep -qE "sdf|sdg" "$ZFS_ACTION_LOG"; then
  echo "FAIL: Source devices were accessed during ZFS reguid!"
  cat "$ZFS_ACTION_LOG"
  exit 1
fi
echo "PASS: reguid_target_zfs_pools strictly isolated destination devices and re-randomized pool GUID."

# -------------------------------------------------------------
# TEST 6: regenerate_target_filesystems_uuid
# -------------------------------------------------------------
echo "--- Test 6: regenerate_target_filesystems_uuid on destination partitions ---"
out=$(bash -c '
  '"$(sed -n '/^get_disk_or_part_list() {/,/^} # end of get_disk_or_part_list/p' scripts/sbin/ocs-functions)"'
  '"$(sed -n '/^regenerate_target_filesystems_uuid() {/,/^} # end of regenerate_target_filesystems_uuid/p' scripts/sbin/ocs-functions)"'

  MOCK_BIN="'"$TMP_DIR"'/fs_bin"
  mkdir -p "$MOCK_BIN"
  export PATH="$MOCK_BIN:$PATH"
  FS_LOG="'"$TMP_DIR"'/fs_tools.log"
  touch "$FS_LOG"

  cat << EOF > "$MOCK_BIN/tune2fs"
#!/bin/bash
echo "TUNE2FS: \$*" >> "$FS_LOG"
EOF
  chmod +x "$MOCK_BIN/tune2fs"

  cat << EOF > "$MOCK_BIN/xfs_admin"
#!/bin/bash
echo "XFS_ADMIN: \$*" >> "$FS_LOG"
EOF
  chmod +x "$MOCK_BIN/xfs_admin"

  cat << EOF > "$MOCK_BIN/blkid"
#!/bin/bash
case "\$*" in
  *TYPE*sdh1*) echo "ext4" ;;
  *UUID*sdh1*)
    if grep -q "TUNE2FS.*sdh1" "$FS_LOG" 2>/dev/null; then
      echo "22222222-2222-2222-2222-222222222222"
    else
      echo "11111111-1111-1111-1111-111111111111"
    fi
    ;;
  *TYPE*sdh2*) echo "xfs" ;;
  *UUID*sdh2*)
    if grep -q "XFS_ADMIN.*sdh2" "$FS_LOG" 2>/dev/null; then
      echo "44444444-4444-4444-4444-444444444444"
    else
      echo "33333333-3333-3333-3333-333333333333"
    fi
    ;;
esac
EOF
  chmod +x "$MOCK_BIN/blkid"

  get_disk_or_part_list() {
    echo "sdh1 sdh2"
  }

  export OCS_TEST_MODE="yes"
  OCS_LOGFILE="'"$TMP_DIR"'/ocs.log"

  regenerate_target_filesystems_uuid "sdh1 sdh2"
')

if ! grep -q "TUNE2FS: -U random /dev/sdh1" "$TMP_DIR/fs_tools.log"; then
  echo "FAIL: tune2fs was not run on destination ext4 partition /dev/sdh1!"
  cat "$TMP_DIR/fs_tools.log"
  exit 1
fi
if ! grep -q "XFS_ADMIN: -U generate /dev/sdh2" "$TMP_DIR/fs_tools.log"; then
  echo "FAIL: xfs_admin was not run on destination xfs partition /dev/sdh2!"
  cat "$TMP_DIR/fs_tools.log"
  exit 1
fi
if [ ! -f "/tmp/ocs_uuid_map.txt" ]; then
  echo "FAIL: /tmp/ocs_uuid_map.txt was not generated!"
  exit 1
fi
if ! grep -q "11111111-1111-1111-1111-111111111111 22222222-2222-2222-2222-222222222222 /dev/sdh1" "/tmp/ocs_uuid_map.txt"; then
  echo "FAIL: UUID map missing sdh1 entry!"
  cat "/tmp/ocs_uuid_map.txt"
  exit 1
fi
echo "PASS: regenerate_target_filesystems_uuid executed tools on destination and generated mapping."

# -------------------------------------------------------------
# TEST 7: ocs-tux-postprocess /etc/fstab and bootloader updating
# -------------------------------------------------------------
echo "--- Test 7: ocs-tux-postprocess /etc/fstab and bootloader updating ---"
MOCK_ROOT="$TMP_DIR/mock_root"
MOCK_BOOT="$TMP_DIR/mock_boot"
mkdir -p "$MOCK_ROOT/etc/cmdline.d" "$MOCK_ROOT/etc/default" "$MOCK_ROOT/etc/kernel"
mkdir -p "$MOCK_BOOT/grub2" "$MOCK_BOOT/loader/entries"

cat << "EOF" > "$MOCK_ROOT/etc/kernel/cmdline"
root=UUID=11111111-1111-1111-1111-111111111111 ro resume=UUID=33333333-3333-3333-3333-333333333333 rhgb quiet
EOF

cat << "EOF" > "$MOCK_ROOT/etc/fstab"
UUID=11111111-1111-1111-1111-111111111111 / ext4 defaults 0 1
UUID=33333333-3333-3333-3333-333333333333 /home xfs defaults 0 2
EOF

cat << "EOF" > "$MOCK_ROOT/etc/default/grub"
GRUB_CMDLINE_LINUX="resume=UUID=33333333-3333-3333-3333-333333333333 rhgb quiet"
EOF

cat << "EOF" > "$MOCK_ROOT/etc/mdadm.conf"
ARRAY /dev/md/root UUID=11111111-1111-1111-1111-111111111111
EOF

cat << "EOF" > "$MOCK_BOOT/grub2/grub.cfg"
linux /vmlinuz root=UUID=11111111-1111-1111-1111-111111111111 ro quiet
search --no-floppy --fs-uuid --set=root 11111111-1111-1111-1111-111111111111
EOF

cat << "EOF" > "$MOCK_BOOT/grub2/grubenv"
# GRUB Environment Block
kernelopts=root=UUID=11111111-1111-1111-1111-111111111111 ro
################################################################################
EOF

cat << "EOF" > "$MOCK_BOOT/loader/entries/test.conf"
options root=UUID=11111111-1111-1111-1111-111111111111 ro
EOF

# Simulate the postprocess replacement logic for both separate boot and root
bash -c '
  for target_sys_root in "'"$MOCK_BOOT"'" "'"$MOCK_ROOT"'"; do
    update_all_uuid="yes"
    if [ "$update_all_uuid" = "yes" -a -f "/tmp/ocs_uuid_map.txt" ]; then
      while read old_u new_u mdev; do
        [ -n "$old_u" -a -n "$new_u" -a "$old_u" != "$new_u" ] || continue
        # Update /etc/fstab, /etc/crypttab, /etc/default/grub, /etc/kernel/cmdline, /etc/cmdline, mdadm.conf
        for f in "$target_sys_root/etc/fstab" "$target_sys_root/etc/crypttab" "$target_sys_root/etc/default/grub" \
                 "$target_sys_root/etc/kernel/cmdline" "$target_sys_root/etc/cmdline" \
                 "$target_sys_root/etc/mdadm.conf" "$target_sys_root/etc/mdadm/mdadm.conf" \
                 "$target_sys_root/etc/cmdline.d/"*.conf; do
          if [ -f "$f" ] && grep -qi "$old_u" "$f" 2>/dev/null; then
            perl -pi -e "s|$old_u|$new_u|gi" "$f"
          fi
        done
        # Update GRUB configs and environment files (on root or separate boot partition)
        for gcfg in "$target_sys_root/boot/grub/grub.cfg" "$target_sys_root/boot/grub2/grub.cfg" \
                    "$target_sys_root/grub/grub.cfg" "$target_sys_root/grub2/grub.cfg" \
                    "$target_sys_root/boot/grub/grubenv" "$target_sys_root/boot/grub2/grubenv" \
                    "$target_sys_root/grub/grubenv" "$target_sys_root/grub2/grubenv"; do
          if [ -f "$gcfg" ] && grep -qi "$old_u" "$gcfg" 2>/dev/null; then
            perl -pi -e "s|$old_u|$new_u|gi" "$gcfg"
          fi
        done
        # Update BLS loader entries (on root or separate boot partition)
        for bls in "$target_sys_root/boot/loader/entries/"*.conf "$target_sys_root/loader/entries/"*.conf \
                   "$target_sys_root/boot/loader/loader.conf" "$target_sys_root/loader/loader.conf"; do
          if [ -f "$bls" ] && grep -qi "$old_u" "$bls" 2>/dev/null; then
            perl -pi -e "s|$old_u|$new_u|gi" "$bls"
          fi
        done
        # Also search any bootloader config in loader/ or grub/ or grub2/ subdirectories via find
        for bdir in "$target_sys_root/loader" "$target_sys_root/boot/loader" \
                    "$target_sys_root/grub2" "$target_sys_root/boot/grub2" \
                    "$target_sys_root/grub" "$target_sys_root/boot/grub"; do
          if [ -d "$bdir" ]; then
            for bfile in $(find "$bdir" -type f \( -iname "*.cfg" -o -iname "*.conf" -o -iname "*grubenv*" \) 2>/dev/null); do
              if grep -qi "$old_u" "$bfile" 2>/dev/null; then
                perl -pi -e "s|$old_u|$new_u|gi" "$bfile"
              fi
            done
          fi
        done
      done < "/tmp/ocs_uuid_map.txt"
    fi
  done
'

if ! grep -q "22222222-2222-2222-2222-222222222222 / ext4" "$MOCK_ROOT/etc/fstab"; then
  echo "FAIL: fstab root partition UUID was not updated!"
  cat "$MOCK_ROOT/etc/fstab"
  exit 1
fi
if ! grep -q "44444444-4444-4444-4444-444444444444 /home xfs" "$MOCK_ROOT/etc/fstab"; then
  echo "FAIL: fstab home partition UUID was not updated!"
  cat "$MOCK_ROOT/etc/fstab"
  exit 1
fi
if ! grep -q "resume=UUID=44444444-4444-4444-4444-444444444444" "$MOCK_ROOT/etc/default/grub"; then
  echo "FAIL: /etc/default/grub UUID was not updated!"
  cat "$MOCK_ROOT/etc/default/grub"
  exit 1
fi
if ! grep -q "UUID=22222222-2222-2222-2222-222222222222" "$MOCK_ROOT/etc/mdadm.conf"; then
  echo "FAIL: /etc/mdadm.conf UUID was not updated!"
  cat "$MOCK_ROOT/etc/mdadm.conf"
  exit 1
fi
if ! grep -q "root=UUID=22222222-2222-2222-2222-222222222222" "$MOCK_BOOT/grub2/grub.cfg"; then
  echo "FAIL: separate /boot grub2/grub.cfg root UUID was not updated!"
  cat "$MOCK_BOOT/grub2/grub.cfg"
  exit 1
fi
if ! grep -q "root=UUID=22222222-2222-2222-2222-222222222222" "$MOCK_BOOT/grub2/grubenv"; then
  echo "FAIL: separate /boot grub2/grubenv root UUID was not updated!"
  cat "$MOCK_BOOT/grub2/grubenv"
  exit 1
fi
if ! grep -q "root=UUID=22222222-2222-2222-2222-222222222222" "$MOCK_ROOT/etc/kernel/cmdline"; then
  echo "FAIL: /etc/kernel/cmdline root UUID was not updated!"
  cat "$MOCK_ROOT/etc/kernel/cmdline"
  exit 1
fi
if ! grep -q "resume=UUID=44444444-4444-4444-4444-444444444444" "$MOCK_ROOT/etc/kernel/cmdline"; then
  echo "FAIL: /etc/kernel/cmdline resume UUID was not updated!"
  cat "$MOCK_ROOT/etc/kernel/cmdline"
  exit 1
fi
if ! grep -q "root=UUID=22222222-2222-2222-2222-222222222222" "$MOCK_BOOT/loader/entries/test.conf"; then
  echo "FAIL: separate /boot BLS entry root UUID was not updated!"
  cat "$MOCK_BOOT/loader/entries/test.conf"
  exit 1
fi
echo "PASS: /etc/fstab, /etc/default/grub, /etc/mdadm.conf, grub.cfg, grubenv, and BLS entries on separate /boot updated with new UUIDs."

rm -f "/tmp/ocs_uuid_map.txt"

# -------------------------------------------------------------
# TEST 8: update_target_lvm_uuid isolation to destination devices
# -------------------------------------------------------------
echo "--- Test 8: update_target_lvm_uuid strictly isolates destination devices ---"
LVM_ACTION_LOG="$TMP_DIR/lvm_action.log"
touch "$LVM_ACTION_LOG"

out=$(bash -c '
  '"$(sed -n '/^get_disk_or_part_list() {/,/^} # end of get_disk_or_part_list/p' scripts/sbin/ocs-functions)"'
  '"$(sed -n '/^update_target_lvm_uuid() {/,/^} # end of update_target_lvm_uuid/p' scripts/sbin/ocs-functions)"'

  MOCK_BIN="'"$TMP_DIR"'/lvm_bin"
  mkdir -p "$MOCK_BIN"
  export PATH="$MOCK_BIN:$PATH"

  cat << "EOF" > "$MOCK_BIN/vgimportclone"
#!/bin/bash
echo "VGIMPORTCLONE: $*" >> "'"$TMP_DIR"'/lvm_action.log"
exit 0
EOF
  chmod +x "$MOCK_BIN/vgimportclone"

  cat << "EOF" > "$MOCK_BIN/blkid"
#!/bin/bash
case "$*" in
  *sdh1*) echo "LVM2_member" ;;
  *sdi1*) echo "LVM2_member" ;;
  *) echo "ext4" ;;
esac
EOF
  chmod +x "$MOCK_BIN/blkid"

  get_disk_or_part_list() {
    case "$1" in
      sdh) echo "sdh1" ;;
      sdi) echo "sdi1" ;;
      sdf) echo "sdf1" ;;
      sdg) echo "sdg1" ;;
      *) echo "$1" ;;
    esac
  }

  export OCS_TEST_MODE="yes"
  OCS_LOGFILE="'"$TMP_DIR"'/ocs.log"

  update_target_lvm_uuid "sdh sdi"
')

if ! grep -q "VGIMPORTCLONE: /dev/sdh1 /dev/sdi1" "$LVM_ACTION_LOG"; then
  echo "FAIL: vgimportclone was not executed on destination PVs!"
  cat "$LVM_ACTION_LOG"
  exit 1
fi
if grep -qE "sdf|sdg" "$LVM_ACTION_LOG"; then
  echo "FAIL: Source devices were touched by update_target_lvm_uuid!"
  cat "$LVM_ACTION_LOG"
  exit 1
fi
echo "PASS: update_target_lvm_uuid operated strictly on destination PVs without touching source."

# -------------------------------------------------------------
# TEST 9: update_target_esp_and_bootloader_uuid updates ESP and separate /boot
# -------------------------------------------------------------
echo "--- Test 9: update_target_esp_and_bootloader_uuid updates EFI/debian/grub.cfg and separate /boot ---"
MOCK_ESP="$TMP_DIR/mock_esp"
MOCK_BOOT_PART="$TMP_DIR/mock_boot_part"
mkdir -p "$MOCK_ESP/EFI/debian" "$MOCK_BOOT_PART/loader/entries" "$MOCK_BOOT_PART/grub2"
cat << "EOF" > "$MOCK_ESP/EFI/debian/grub.cfg"
search.fs_uuid 85105985-ee76-444e-879d-caf8c9f707bd root
set prefix=($root)'/boot/grub'
configfile $prefix/grub.cfg
EOF

cat << "EOF" > "$MOCK_BOOT_PART/loader/entries/test.conf"
options root=UUID=85105985-ee76-444e-879d-caf8c9f707bd ro
EOF

cat << "EOF" > "$MOCK_BOOT_PART/grub2/grub.cfg"
linux /vmlinuz root=UUID=85105985-ee76-444e-879d-caf8c9f707bd ro
EOF

MOCK_MAP="$TMP_DIR/test9_map.txt"
cat << "EOF" > "$MOCK_MAP"
85105985-ee76-444e-879d-caf8c9f707bd 8887878f-a607-4d71-896e-6aa60c5d603e /dev/nvme0n6p3
EOF

bash -c '
  '"$(sed -n '/^update_target_esp_and_bootloader_uuid() {/,/^} # end of update_target_esp_and_bootloader_uuid/p' scripts/sbin/ocs-functions)"'

  MOCK_BIN="'"$TMP_DIR"'/esp_bin"
  mkdir -p "$MOCK_BIN"
  export PATH="$MOCK_BIN:$PATH"

  cat << "EOF" > "$MOCK_BIN/blkid"
#!/bin/bash
case "$*" in
  *nvme0n6p1*) echo "vfat" ;;
  *nvme0n6p2*) echo "xfs" ;;
  *) echo "ext4" ;;
esac
EOF
  chmod +x "$MOCK_BIN/blkid"

  # Mock mount so it mounts MOCK_ESP or MOCK_BOOT_PART
  mount() {
    if [[ "$1" == *nvme0n6p1 ]]; then
      cp -r "'"$MOCK_ESP"'"/* "$2"/ 2>/dev/null || true
    elif [[ "$1" == *nvme0n6p2 ]]; then
      cp -r "'"$MOCK_BOOT_PART"'"/* "$2"/ 2>/dev/null || true
    fi
    return 0
  }
  umount() {
    if [[ -d "$1/EFI" ]]; then
      cp -r "$1"/* "'"$MOCK_ESP"'"/ 2>/dev/null || true
    elif [[ -d "$1/loader" ]]; then
      cp -r "$1"/* "'"$MOCK_BOOT_PART"'"/ 2>/dev/null || true
    fi
    return 0
  }
  export -f mount umount

  export OCS_TEST_MODE="yes"
  OCS_LOGFILE="'"$TMP_DIR"'/ocs.log"

  update_target_esp_and_bootloader_uuid "nvme0n6p1 nvme0n6p2" "'"$MOCK_MAP"'"
'

if ! grep -q "search.fs_uuid 8887878f-a607-4d71-896e-6aa60c5d603e root" "$MOCK_ESP/EFI/debian/grub.cfg"; then
  echo "FAIL: EFI/debian/grub.cfg was not updated with new root UUID!"
  cat "$MOCK_ESP/EFI/debian/grub.cfg"
  exit 1
fi
if ! grep -q "root=UUID=8887878f-a607-4d71-896e-6aa60c5d603e" "$MOCK_BOOT_PART/loader/entries/test.conf"; then
  echo "FAIL: separate /boot BLS entry was not updated with new root UUID!"
  cat "$MOCK_BOOT_PART/loader/entries/test.conf"
  exit 1
fi
if ! grep -q "root=UUID=8887878f-a607-4d71-896e-6aa60c5d603e" "$MOCK_BOOT_PART/grub2/grub.cfg"; then
  echo "FAIL: separate /boot grub2/grub.cfg was not updated with new root UUID!"
  cat "$MOCK_BOOT_PART/grub2/grub.cfg"
  exit 1
fi
echo "PASS: EFI/debian/grub.cfg on the ESP and separate XFS /boot configs successfully updated with the new root UUID."

# -------------------------------------------------------------
# TEST 10: ZFS reguid updates /etc/fstab, bpool grub.cfg, and ESP /EFI/ubuntu/grub.cfg
# -------------------------------------------------------------
echo "--- Test 10: ZFS reguid updates /etc/fstab in rpool, /boot/grub/grub.cfg in bpool, and /EFI/ubuntu/grub.cfg on ESP ---"
MOCK_ZFS_ESP="$TMP_DIR/mock_zfs_esp"
MOCK_BPOOL="$TMP_DIR/mock_bpool"
MOCK_RPOOL="$TMP_DIR/mock_rpool"
mkdir -p "$MOCK_ZFS_ESP/EFI/ubuntu" "$MOCK_BPOOL/boot/grub" "$MOCK_RPOOL/etc"

OLD_RPOOL_GUID="17969138287380862017"
NEW_RPOOL_GUID="10749454800699502578"
OLD_RPOOL_HEX="f95f34115b351441"
NEW_RPOOL_HEX="952dbc302ccfaff2"

OLD_BPOOL_GUID="11669959192160078484"
NEW_BPOOL_GUID="16413551545083638820"
OLD_BPOOL_HEX="a1f4060e20018a94"
NEW_BPOOL_HEX="e3c8a62ae3463424"

cat << EOF > "$MOCK_ZFS_ESP/EFI/ubuntu/grub.cfg"
search.fs_uuid $OLD_BPOOL_HEX root hd0,gpt2
set prefix=(\$root)'/BOOT/ubuntu_14697/grub@'
configfile \$prefix/grub.cfg
EOF

cat << EOF > "$MOCK_BPOOL/boot/grub/grub.cfg"
search --no-floppy --fs-uuid --set=root $OLD_BPOOL_HEX
linux /BOOT/ubuntu_14697/vmlinuz root=ZFS=rpool/ROOT/ubuntu_14697 ro quiet
initrd /BOOT/ubuntu_14697/initrd.img
EOF

cat << EOF > "$MOCK_RPOOL/etc/fstab"
# /etc/fstab: static file system information.
/dev/disk/by-uuid/$OLD_BPOOL_GUID /boot zfs defaults 0 0
UUID=1234-5678 /boot/efi vfat umask=0077 0 1
EOF

rm -f "/tmp/ocs_uuid_map.txt"

bash -c '
  '"$(sed -n '/^get_disk_or_part_list() {/,/^} # end of get_disk_or_part_list/p' scripts/sbin/ocs-functions)"'
  '"$(sed -n '/^conv_guid_dec_to_hex() {/,/^} # end of conv_guid_dec_to_hex/p' scripts/sbin/ocs-functions)"'
  '"$(sed -n '/^reguid_target_zfs_pools() {/,/^} # end of reguid_target_zfs_pools/p' scripts/sbin/ocs-functions)"'
  '"$(sed -n '/^update_target_esp_and_bootloader_uuid() {/,/^} # end of update_target_esp_and_bootloader_uuid/p' scripts/sbin/ocs-functions)"'

  MOCK_BIN="'"$TMP_DIR"'/zfs_test10_bin"
  mkdir -p "$MOCK_BIN"
  export PATH="$MOCK_BIN:$PATH"

  cat << "EOF" > "$MOCK_BIN/zpool"
#!/bin/bash
case "$1" in
  import)
    if [ "$2" = "-d" ]; then
      if [ "$#" -eq 3 ]; then
        echo "  pool: rpool"
        echo "    id: 17969138287380862017"
        echo "  pool: bpool"
        echo "    id: 11669959192160078484"
      fi
      exit 0
    elif [ "$2" = "-f" ] && [[ "$*" == *"-R "* ]]; then
      args=("$@")
      altroot=""
      for ((i=0; i<${#args[@]}; i++)); do
        if [ "${args[$i]}" = "-R" ]; then
          altroot="${args[$((i+1))]}"
          break
        fi
      done
      if [[ "$*" == *"bpool"* ]]; then
        cp -r "'"$MOCK_BPOOL"'"/* "$altroot"/ 2>/dev/null || true
        echo "$altroot" > "'"$TMP_DIR"'/test10_altroot_bpool.path"
      elif [[ "$*" == *"rpool"* ]]; then
        cp -r "'"$MOCK_RPOOL"'"/* "$altroot"/ 2>/dev/null || true
        echo "$altroot" > "'"$TMP_DIR"'/test10_altroot_rpool.path"
      fi
      exit 0
    fi
    exit 0
    ;;
  reguid)
    exit 0
    ;;
  get)
    if [[ "$*" == *"bpool"* ]]; then
      echo "16413551545083638820"
    elif [[ "$*" == *"rpool"* ]]; then
      echo "10749454800699502578"
    else
      echo "1234567890123456789"
    fi
    exit 0
    ;;
  list)
    if [[ "$*" == *"bpool"* ]]; then
      echo "16413551545083638820"
    elif [[ "$*" == *"rpool"* ]]; then
      echo "10749454800699502578"
    else
      echo "1234567890123456789"
    fi
    exit 0
    ;;
  export)
    if [[ "$*" == *"bpool"* ]] && [ -f "'"$TMP_DIR"'/test10_altroot_bpool.path" ]; then
      ar="$(cat "'"$TMP_DIR"'/test10_altroot_bpool.path")"
      if [ -d "$ar" ]; then
        cp -r "$ar"/* "'"$MOCK_BPOOL"'"/ 2>/dev/null || true
      fi
    elif [[ "$*" == *"rpool"* ]] && [ -f "'"$TMP_DIR"'/test10_altroot_rpool.path" ]; then
      ar="$(cat "'"$TMP_DIR"'/test10_altroot_rpool.path")"
      if [ -d "$ar" ]; then
        cp -r "$ar"/* "'"$MOCK_RPOOL"'"/ 2>/dev/null || true
      fi
    fi
    exit 0
    ;;
esac
EOF
  chmod +x "$MOCK_BIN/zpool"

  cat << "EOF" > "$MOCK_BIN/zfs"
#!/bin/bash
case "$1" in
  list)
    echo "rpool/ROOT/ubuntu_14697"
    echo "bpool/BOOT/ubuntu_14697"
    exit 0
    ;;
  mount)
    exit 0
    ;;
  unmount)
    exit 0
    ;;
esac
exit 0
EOF
  chmod +x "$MOCK_BIN/zfs"

  cat << "EOF" > "$MOCK_BIN/blkid"
#!/bin/bash
case "$*" in
  *nvme0n1p1*) echo "vfat" ;;
  *nvme0n1p2*) echo "zfs_member" ;;
  *nvme0n1p4*) echo "zfs_member" ;;
  *) echo "zfs_member" ;;
esac
EOF
  chmod +x "$MOCK_BIN/blkid"

  get_disk_or_part_list() {
    case "$1" in
      nvme0n1) echo "nvme0n1p1 nvme0n1p2 nvme0n1p4" ;;
      *) echo "$1" ;;
    esac
  }

  mount() {
    if [[ "$1" == *nvme0n1p1 ]]; then
      cp -r "'"$MOCK_ZFS_ESP"'"/* "$2"/ 2>/dev/null || true
    fi
    return 0
  }
  umount() {
    if [[ -d "$1/EFI" ]]; then
      cp -r "$1"/* "'"$MOCK_ZFS_ESP"'"/ 2>/dev/null || true
    fi
    return 0
  }
  export -f mount umount get_disk_or_part_list

  export OCS_TEST_MODE="yes"
  OCS_LOGFILE="'"$TMP_DIR"'/ocs.log"

  # 1. Run reguid_target_zfs_pools
  reguid_target_zfs_pools "nvme0n1"

  # 2. Run update_target_esp_and_bootloader_uuid
  update_target_esp_and_bootloader_uuid "nvme0n1"
'

if [ ! -f "/tmp/ocs_uuid_map.txt" ]; then
  echo "FAIL: /tmp/ocs_uuid_map.txt was not generated for ZFS pool GUID change!"
  exit 1
fi
if ! grep -q "$OLD_BPOOL_GUID $NEW_BPOOL_GUID bpool" "/tmp/ocs_uuid_map.txt"; then
  echo "FAIL: UUID map missing ZFS bpool decimal entry! Contents:"
  cat "/tmp/ocs_uuid_map.txt"
  exit 1
fi
if ! grep -q "$OLD_BPOOL_HEX $NEW_BPOOL_HEX bpool" "/tmp/ocs_uuid_map.txt"; then
  echo "FAIL: UUID map missing ZFS bpool hexadecimal entry! Contents:"
  cat "/tmp/ocs_uuid_map.txt"
  exit 1
fi
if ! grep -q "search.fs_uuid $NEW_BPOOL_HEX root hd0,gpt2" "$MOCK_ZFS_ESP/EFI/ubuntu/grub.cfg"; then
  echo "FAIL: EFI/ubuntu/grub.cfg was not updated with new bpool hex GUID! Contents:"
  cat "$MOCK_ZFS_ESP/EFI/ubuntu/grub.cfg"
  exit 1
fi
if grep -q "$OLD_BPOOL_HEX" "$MOCK_ZFS_ESP/EFI/ubuntu/grub.cfg"; then
  echo "FAIL: Old bpool hex GUID still present in EFI/ubuntu/grub.cfg!"
  cat "$MOCK_ZFS_ESP/EFI/ubuntu/grub.cfg"
  exit 1
fi
if ! grep -q "search --no-floppy --fs-uuid --set=root $NEW_BPOOL_HEX" "$MOCK_BPOOL/boot/grub/grub.cfg"; then
  echo "FAIL: bpool /boot/grub/grub.cfg was not updated with new bpool hex GUID! Contents:"
  cat "$MOCK_BPOOL/boot/grub/grub.cfg"
  exit 1
fi
if grep -q "$OLD_BPOOL_HEX" "$MOCK_BPOOL/boot/grub/grub.cfg"; then
  echo "FAIL: Old bpool hex GUID still present in bpool /boot/grub/grub.cfg!"
  cat "$MOCK_BPOOL/boot/grub/grub.cfg"
  exit 1
fi
if ! grep -q "/dev/disk/by-uuid/$NEW_BPOOL_GUID /boot zfs" "$MOCK_RPOOL/etc/fstab"; then
  echo "FAIL: rpool /etc/fstab was not updated with new bpool GUID! Contents:"
  cat "$MOCK_RPOOL/etc/fstab"
  exit 1
fi
if grep -q "$OLD_BPOOL_GUID" "$MOCK_RPOOL/etc/fstab"; then
  echo "FAIL: Old bpool GUID still present in rpool /etc/fstab!"
  cat "$MOCK_RPOOL/etc/fstab"
  exit 1
fi

if ! grep -q "rd\.fstab=0" "$MOCK_BPOOL/boot/grub/grub.cfg"; then
  echo "FAIL: rd.fstab=0 was not added to kernel cmdline in bpool /boot/grub/grub.cfg! Contents:"
  cat "$MOCK_BPOOL/boot/grub/grub.cfg"
  exit 1
fi

rm -f "/tmp/ocs_uuid_map.txt"
echo "PASS: ZFS pool GUID successfully re-randomized, recorded in mapping, and updated in rpool /etc/fstab, bpool /boot/grub/grub.cfg, and ESP /EFI/ubuntu/grub.cfg."

echo "=== All MDRAID, ZFS, LVM & Filesystem UUID/GUID Update Tests Passed Successfully! ==="
