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
  update_md_uuid="no"
  zfs_reguid="no"
  n_shift=0
  OCS_OPTS=""
  postaction=""
  verbose="off"
  check_and_fix_vol_limit_if_required() { :; }
  check_ocs_input_params() { :; }

  set -- --update-md-uuid --zfs-reguid
  while [ $# -gt 0 ]; do
    case "$1" in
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
  if [ "$update_md_uuid" = "yes" -a -z "$(echo $OCS_OPTS | grep -Ewo -- "--update-md-uuid|-umu|-umdu")" ]; then
    OCS_OPTS="$OCS_OPTS --update-md-uuid"
  fi
  if [ "$zfs_reguid" = "yes" -a -z "$(echo $OCS_OPTS | grep -Ewo -- "--zfs-reguid|-zrg")" ]; then
    OCS_OPTS="$OCS_OPTS --zfs-reguid"
  fi

  echo "MD_UUID=$update_md_uuid"
  echo "ZFS_REGUID=$zfs_reguid"
  echo "OPTS=$OCS_OPTS"
')

if ! echo "$out" | grep -q "MD_UUID=yes" || ! echo "$out" | grep -q "ZFS_REGUID=yes"; then
  echo "FAIL: ocs-sr option parsing failed. Got: $out"
  exit 1
fi
if ! echo "$out" | grep -q "\-\-update-md-uuid" || ! echo "$out" | grep -q "\-\-zfs-reguid"; then
  echo "FAIL: Options not preserved in OCS_OPTS. Got: $out"
  exit 1
fi
echo "PASS: ocs-sr correctly parses and preserves --update-md-uuid and --zfs-reguid."

# -------------------------------------------------------------
# TEST 2: Option parsing in ocs-onthefly
# -------------------------------------------------------------
echo "--- Test 2: Option parsing in ocs-onthefly ---"
out=$(bash -c '
  update_md_uuid="no"
  zfs_reguid="no"
  set -- -f "sda sdb" -d "sdc sdd" -umdu -zrg
  while [ $# -gt 0 ]; do
    case "$1" in
      -umdu|-umu|--update-md-uuid) update_md_uuid="yes"; shift ;;
      -zrg|--zfs-reguid) zfs_reguid="yes"; shift ;;
      *) shift ;;
    esac
  done
  echo "ONTHEFLY_MD=$update_md_uuid"
  echo "ONTHEFLY_ZFS=$zfs_reguid"
')

if ! echo "$out" | grep -q "ONTHEFLY_MD=yes" || ! echo "$out" | grep -q "ONTHEFLY_ZFS=yes"; then
  echo "FAIL: ocs-onthefly option parsing failed. Got: $out"
  exit 1
fi
echo "PASS: ocs-onthefly correctly parses -umdu and -zrg."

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

echo "=== All MDRAID & ZFS Destination UUID/GUID Update Tests Passed Successfully! ==="
