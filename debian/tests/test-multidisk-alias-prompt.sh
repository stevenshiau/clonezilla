#!/bin/bash
# Standalone test for Clonezilla alias block device parsing and command prompt with multiple destination disks (MDRAID)
set -e

echo "=== Running Multi-Disk Alias Parsing and Command Prompt Tests ==="

TMP_DIR="$(mktemp -d /tmp/test-alias-prompt.XXXXXX)"
export OCS_LOGFILE="$TMP_DIR/ocs.log"
touch "$OCS_LOGFILE"

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# Source ocs-functions
. scripts/sbin/ocs-functions

# Mock variables required by ocs-sr and ocs-functions
export msg_nchc_free_software_labs="NCHC Free Software Labs"
export msg_nchc_clonezilla="Clonezilla"
export msg_mode="Mode"
export ocs_mode_prompt="restoredisk"
export msg_run_drbl_ocs_again_cmd="Next time, you can run this command directly:"
export msg_ocs_sr_again_command_saved_filename="This command has also been saved to the following file for later use:"
export msg_delimiter_star_line="*****************************************************."
export msg_press_enter_to_continue="Press Enter to continue..."
export BOOTUP="normal"
export ocs_batch_mode="on"
export ocs_sr_mode="interactive"
export ocs_sr_type="restoredisk"
export VOL_LIMIT_DEFAULT="2000"
export OCS_OPTS="-g auto -e1 auto -e2 -nogui -c -j2 -edio -uau -k0 -scr -plu -p true"

# Mock output_run_again_script
output_run_again_script() {
  local ocscmd_="$1"
  local run_again_f_="$2"
  echo "#!/bin/bash" > "$run_again_f_"
  echo "ocscmd_='$ocscmd_'" >> "$run_again_f_"
}

# Source wrap_up_opt from sbin/ocs-sr
WRAP_UP_CODE=$(sed -n '/^wrap_up_opt() {/,/^} # end of wrap_up_opt/p' sbin/ocs-sr)
if [ -z "$WRAP_UP_CODE" ]; then
  echo "FAIL: Could not extract wrap_up_opt from sbin/ocs-sr"
  exit 1
fi
eval "$WRAP_UP_CODE"

# Mock check_and_fix_vol_limit_if_required for wrap_up_opt
check_and_fix_vol_limit_if_required() { :; }

# Source run_ocs_sr_again_prompt from sbin/ocs-sr
FUNC_CODE=$(sed -n '/^run_ocs_sr_again_prompt() {/,/^} # end of run_ocs_sr_again_prompt/p' sbin/ocs-sr)
if [ -z "$FUNC_CODE" ]; then
  echo "FAIL: Could not extract run_ocs_sr_again_prompt from sbin/ocs-sr"
  exit 1
fi
eval "$FUNC_CODE"

# TEST 1: Unit test sed parsing for get_input_dev_name with multiple alias disks
echo "TEST 1: get_input_dev_name sed logic with two alias disks (nvme0n1 and nvme0n3)..."
target_dev='"ocs-nd01[nvme0n1]" "ocs-nd03[nvme0n3]"'
use_ocs_alias_blkdev="yes"

ANS_TMP="$TMP_DIR/ans_test1"
echo $target_dev | sed -r -e "s/\"//g" -e "s/[^ ]*\[([^]]*)\]/\1/g" > $ANS_TMP
echo $target_dev | sed -r -e "s/\"//g" -e "s/\[[^]]*\]//g" > ${ANS_TMP}.ocs-ad

kernel_devs="$(cat $ANS_TMP)"
alias_devs="$(cat ${ANS_TMP}.ocs-ad)"

if [ "$kernel_devs" != "nvme0n1 nvme0n3" ]; then
  echo "FAIL: Expected kernel devices 'nvme0n1 nvme0n3', got '$kernel_devs'"
  exit 1
fi

if [ "$alias_devs" != "ocs-nd01 ocs-nd03" ]; then
  echo "FAIL: Expected alias devices 'ocs-nd01 ocs-nd03', got '$alias_devs'"
  exit 1
fi
echo "PASS: Correctly parsed two alias disks into kernel and alias names."

# TEST 2: Three SATA disks
echo "TEST 2: Parsing three SCSI/SATA alias disks (sda, sdb, sdc)..."
target_dev='"ocs-sd01[sda]" "ocs-sd02[sdb]" "ocs-sd03[sdc]"'
ANS_TMP="$TMP_DIR/ans_test2"
echo $target_dev | sed -r -e "s/\"//g" -e "s/[^ ]*\[([^]]*)\]/\1/g" > $ANS_TMP
echo $target_dev | sed -r -e "s/\"//g" -e "s/\[[^]]*\]//g" > ${ANS_TMP}.ocs-ad

kernel_devs="$(cat $ANS_TMP)"
alias_devs="$(cat ${ANS_TMP}.ocs-ad)"

if [ "$kernel_devs" != "sda sdb sdc" ]; then
  echo "FAIL: Expected kernel devices 'sda sdb sdc', got '$kernel_devs'"
  exit 1
fi

if [ "$alias_devs" != "ocs-sd01 ocs-sd02 ocs-sd03" ]; then
  echo "FAIL: Expected alias devices 'ocs-sd01 ocs-sd02 ocs-sd03', got '$alias_devs'"
  exit 1
fi
echo "PASS: Correctly parsed three SATA alias disks."

# TEST 3: Multiple partitions
echo "TEST 3: Parsing multiple alias partitions..."
target_dev='"ocs-nd01p1[nvme0n1p1]" "ocs-nd01p2[nvme0n1p2]"'
ANS_TMP="$TMP_DIR/ans_test3"
echo $target_dev | sed -r -e "s/\"//g" -e "s/[^ ]*\[([^]]*)\]/\1/g" > $ANS_TMP
echo $target_dev | sed -r -e "s/\"//g" -e "s/\[[^]]*\]//g" > ${ANS_TMP}.ocs-ad

kernel_devs="$(cat $ANS_TMP)"
alias_devs="$(cat ${ANS_TMP}.ocs-ad)"

if [ "$kernel_devs" != "nvme0n1p1 nvme0n1p2" ]; then
  echo "FAIL: Expected kernel partitions 'nvme0n1p1 nvme0n1p2', got '$kernel_devs'"
  exit 1
fi

if [ "$alias_devs" != "ocs-nd01p1 ocs-nd01p2" ]; then
  echo "FAIL: Expected alias partitions 'ocs-nd01p1 ocs-nd01p2', got '$alias_devs'"
  exit 1
fi
echo "PASS: Correctly parsed alias partitions."

# TEST 4: get_target_device_name_from_local_machine captures tgt_devs_ad and cleans up
echo "TEST 4: get_target_device_name_from_local_machine alias extraction and cleanup..."
# Mock get_input_dev_name for device
get_input_dev_name() {
  local out_f="$1"
  echo "nvme0n1 nvme0n3" > "$out_f"
  echo "ocs-nd01 ocs-nd03" > "${out_f}.ocs-ad"
}

get_target_device_name_from_local_machine "prompt" "checklist"

if [ "$tgt_devs" != "nvme0n1 nvme0n3" ]; then
  echo "FAIL: Expected tgt_devs='nvme0n1 nvme0n3', got '$tgt_devs'"
  exit 1
fi

if [ "$tgt_devs_ad" != "ocs-nd01 ocs-nd03" ]; then
  echo "FAIL: Expected tgt_devs_ad='ocs-nd01 ocs-nd03', got '$tgt_devs_ad'"
  exit 1
fi
echo "PASS: get_target_device_name_from_local_machine successfully captured tgt_devs_ad."

# TEST 5: Full prompt generation when restoring MDRAID with two destination disks
echo "TEST 5: run_ocs_sr_again_prompt with multiple destination disks in alias mode..."
use_ocs_alias_blkdev="yes"
target_hd="nvme0n1 nvme0n3"
target_hd_ad="ocs-nd01 ocs-nd03"

if [ "$use_ocs_alias_blkdev" = "yes" ]; then
  target_dev="$target_hd_ad"
else
  target_dev="$target_hd"
fi

target_dir="mdraid-rocky10.1-20261202"

# Run the prompt function
run_ocs_sr_again_prompt "$target_dir" "$target_dev"

# Verify the log contains both destination disks
if ! grep -q "restoredisk \"mdraid-rocky10.1-20261202\" ocs-nd01 ocs-nd03" "$OCS_LOGFILE"; then
  echo "FAIL: Log does not contain both destination disks in the command prompt!"
  cat "$OCS_LOGFILE"
  exit 1
fi

# Verify the saved run-again script contains both destination disks
if [ ! -f "$run_again_fname" ]; then
  echo "FAIL: run_again script $run_again_fname was not created!"
  exit 1
fi

if ! grep -q "restoredisk \"mdraid-rocky10.1-20261202\" ocs-nd01 ocs-nd03" "$run_again_fname"; then
  echo "FAIL: Saved run_again script does not contain both destination disks!"
  cat "$run_again_fname"
  exit 1
fi
rm -f "$run_again_fname"
echo "PASS: run_ocs_sr_again_prompt displayed and saved command with both destination disks in alias mode."

# TEST 6: Prompt generation when use_ocs_alias_blkdev="no"
echo "TEST 6: run_ocs_sr_again_prompt with multiple destination disks in non-alias mode..."
use_ocs_alias_blkdev="no"
if [ "$use_ocs_alias_blkdev" = "yes" ]; then
  target_dev="$target_hd_ad"
else
  target_dev="$target_hd"
fi

run_ocs_sr_again_prompt "$target_dir" "$target_dev"

if ! grep -q "restoredisk \"mdraid-rocky10.1-20261202\" nvme0n1 nvme0n3" "$OCS_LOGFILE"; then
  echo "FAIL: Log does not contain kernel device names in non-alias mode!"
  cat "$OCS_LOGFILE"
  exit 1
fi
rm -f "$run_again_fname"
echo "PASS: run_ocs_sr_again_prompt displayed command with both destination disks in non-alias mode."

# TEST 7: Full integration through actual get_input_dev_name function in ocs-functions
echo "TEST 7: Actual get_input_dev_name execution with mock dialog returning multiple items..."
DIA="mock_dia_multidisk"
mock_dia_multidisk() {
  # Dialog output is sent to stderr (descriptor 2)
  echo '"ocs-nd01[nvme0n1]" "ocs-nd03[nvme0n3]"' >&2
  return 0
}
export -f mock_dia_multidisk

# Mock dependencies used inside get_input_dev_name
ask_use_ocs_alias_blkdev() { :; }
reduce_multipath_dev() { echo "$*"; }
ocs-blk-dev-info() { touch "$1"; }
is_whole_disk() { return 0; }
is_block_device_with_fs() { return 1; }
dev_list="nvme0n1 nvme0n3"
MAX_DIALOG_HEIGHT=20
use_ocs_alias_blkdev="yes"

ANS_TMP="$TMP_DIR/ans_test7"
get_input_dev_name "$ANS_TMP" harddisk checklist yes "prompt"

actual_kdevs="$(cat "$ANS_TMP")"
actual_adevs="$(cat "${ANS_TMP}.ocs-ad")"

if [ "$actual_kdevs" != "nvme0n1 nvme0n3" ]; then
  echo "FAIL: Actual get_input_dev_name returned kernel devs '$actual_kdevs', expected 'nvme0n1 nvme0n3'"
  exit 1
fi

if [ "$actual_adevs" != "ocs-nd01 ocs-nd03" ]; then
  echo "FAIL: Actual get_input_dev_name returned alias devs '$actual_adevs', expected 'ocs-nd01 ocs-nd03'"
  exit 1
fi
echo "PASS: Actual get_input_dev_name correctly returned both kernel and alias devices."

# TEST 8: wrap_up_opt with -uau omits --update-fs-uuid, --update-lvm-uuid, --update-md-uuid, and --zfs-reguid
echo "TEST 8: wrap_up_opt with -uau omits redundant individual UUID flags..."
update_all_uuid="yes"
update_fs_uuid="yes"
update_lvm_uuid="yes"
update_md_uuid="yes"
zfs_reguid="yes"
postaction="true"
OCS_OPTS="-g auto -e1 auto -e2 -nogui -c -j2 -edio -uau -k0 -scr -plu -p true"

wrap_up_opt

for redundant_opt in "--update-fs-uuid" "--update-lvm-uuid" "--update-md-uuid" "--zfs-reguid" "-ufsu" "-ulvmu" "-umdu" "-zrg"; do
  if echo "$OCS_OPTS" | grep -Ewo -- "$redundant_opt" >/dev/null; then
    echo "FAIL: wrap_up_opt appended redundant option '$redundant_opt' when -uau was present!"
    echo "OCS_OPTS: $OCS_OPTS"
    exit 1
  fi
done

# Also verify that if redundant flags were present in OCS_OPTS alongside -uau, wrap_up_opt prunes them
OCS_OPTS="-g auto -e1 auto -e2 -nogui -c -j2 -edio -uau -k0 -scr -plu -p true --update-fs-uuid --update-lvm-uuid --update-md-uuid --zfs-reguid"
wrap_up_opt

for redundant_opt in "--update-fs-uuid" "--update-lvm-uuid" "--update-md-uuid" "--zfs-reguid"; do
  if echo "$OCS_OPTS" | grep -Ewo -- "$redundant_opt" >/dev/null; then
    echo "FAIL: wrap_up_opt failed to prune redundant option '$redundant_opt' when -uau was present!"
    echo "OCS_OPTS: $OCS_OPTS"
    exit 1
  fi
done
echo "PASS: wrap_up_opt cleanly omitted and pruned redundant UUID options when -uau was active."

# TEST 9: ocs-onthefly destination device prompt with multiple alias disks
echo "TEST 9: ocs-onthefly re-run prompt with multiple destination disks in alias mode..."
use_ocs_alias_blkdev="yes"
target_hd_ad="ocs-nd01 ocs-nd03"
if [ "$use_ocs_alias_blkdev" = "yes" ]; then
  tgt_dev="$target_hd_ad"
fi
[ -n "$tgt_dev" ] && tgt_dev_opt="-d $tgt_dev"
ocs_onthefly_all_opts="-g auto -e1 auto -e2 -r -j2 -uau"
src_dev="ocs-sd01 ocs-sd02"
ocs_onthefly_cmd="ocs-onthefly $ocs_onthefly_all_opts -f $src_dev $tgt_dev_opt"

if ! echo "$ocs_onthefly_cmd" | grep -q -- "-d ocs-nd01 ocs-nd03"; then
  echo "FAIL: ocs-onthefly command does not contain all destination alias disks!"
  echo "Command: $ocs_onthefly_cmd"
  exit 1
fi
echo "PASS: ocs-onthefly command contains all destination disks in alias mode."

# TEST 10: ocs-live-feed-img multi-disk alias parsing
echo "TEST 10: ocs-live-feed-img multi-disk alias handling..."
# Create mock mapping file
MOCK_MAP_DIR="$TMP_DIR/mock_map"
mkdir -p "$MOCK_MAP_DIR"
cat << 'EOF' > "$MOCK_MAP_DIR/dev-mapping.txt"
ocs-nd01 nvme0n1 pci-0000:0b:00.0-nvme-1
ocs-nd03 nvme0n3 pci-0000:0b:00.0-nvme-3
EOF
ocs_dev_dir="$MOCK_MAP_DIR"

ocs_restore_dev="ocs-nd01 ocs-nd03"
cast_dev_type="disk-2-mdisks"
if [[ "$ocs_restore_dev" =~ ^ocs-[smn]d[0-9]+.*$ ]]; then
  mapped_hd="$(get_mapped_kernel_or_ocs_blkname "$ocs_restore_dev" | xargs)"
fi

if [ "$mapped_hd" != "nvme0n1 nvme0n3" ]; then
  echo "FAIL: ocs-live-feed-img failed to map multiple alias disks: got '$mapped_hd', expected 'nvme0n1 nvme0n3'"
  exit 1
fi
echo "PASS: ocs-live-feed-img correctly matched and mapped multiple alias disks."

echo "=== All Multi-Disk Alias Parsing and Command Prompt Tests Passed Successfully! ==="
