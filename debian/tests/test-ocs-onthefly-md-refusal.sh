#!/bin/bash
# Standalone unit test for MDRAID direct device refusal in ocs-onthefly.
# Verifies that ocs-onthefly refuses direct MDRAID virtual devices (e.g. md0, /dev/md0, /dev/md126, /dev/md/0)
# for both source and target, providing a clear and actionable error message directing users to use member disks,
# while allowing valid physical disks and partitions.

set -e

echo "=== Running ocs-onthefly MDRAID Direct Device Refusal Tests ==="

TMP_DIR="$(mktemp -d /tmp/test-md-refusal.XXXXXX)"
export OCS_LOGFILE="$TMP_DIR/ocs.log"
touch "$OCS_LOGFILE"

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# Load language file
if [ -f "/root/drbl/lang/bash/en_US" ]; then
  . /root/drbl/lang/bash/en_US
elif [ -f "/usr/share/drbl/lang/bash/en_US" ]; then
  . /usr/share/drbl/lang/bash/en_US
fi

# Mock dependencies
clean_tmp_dirs() { :; }
export -f clean_tmp_dirs

is_reserved_dev_name() {
  local dev_="$1"
  [ "$dev_" = "ask_user" -o "$dev_" = "/dev/ask_user" ] && return 0
  return 1
}
export -f is_reserved_dev_name

is_md_dev() {
  local dev_="${1#/dev/}"
  local RE='md[0-9]+p*[0-9]*'
  echo "$dev_" | grep -Eq "^${RE}$"
}
export -f is_md_dev

check_input_param() {
  local dev="$1"
  case "$dev" in
    *p[0-9]*|[a-z]*[0-9]*) return 5 ;; # partition
    *) return 3 ;; # disk
  esac
}
export -f check_input_param

# Extract is_md_virtual_device and check_source_and_target_type from sbin/ocs-onthefly
FUNC_CODE=$(sed -n '/^is_md_virtual_device() {/,/^} # check_source_and_target_type/p' sbin/ocs-onthefly)
if [ -z "$FUNC_CODE" ]; then
  echo "FAIL: Could not extract is_md_virtual_device and check_source_and_target_type from sbin/ocs-onthefly"
  exit 1
fi
eval "$FUNC_CODE"

run_check() {
  local test_src="$1"
  local test_tgt="$2"
  local batch_mode="$3"

  src_dev="$test_src"
  tgt_dev="$test_tgt"
  ocs_batch_mode="$batch_mode"
  source_type=""
  target_type=""

  ( check_source_and_target_type )
}

# --- Test 1: Refusal of source md0 ---
echo "--- Test 1: Refusal of source md0 (-f md0 -d sdh) ---"
out=$(run_check "md0" "sdh" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1, got $rc"
  exit 1
fi
if ! echo "$out" | grep -q "Error: MDRAID virtual device cannot be cloned directly with ocs-onthefly: \"md0\""; then
  echo "FAIL: Output did not contain expected error message. Got: $out"
  exit 1
fi
if ! echo "$out" | grep -q "Please specify the underlying physical member disks instead"; then
  echo "FAIL: Output did not contain suggestion to specify member disks. Got: $out"
  exit 1
fi
echo "PASS: Source md0 refused with actionable message."

# --- Test 1b: Localized prompt testing (zh_TW) ---
echo "--- Test 1b: Localized refusal prompt (zh_TW) ---"
msg_md_virtual_device_cannot_be_cloned_directly="錯誤：MDRAID 虛擬裝置無法直接使用 ocs-onthefly 進行複製"
msg_specify_physical_member_disks_instead="請改為指定底層的實體成員磁碟 (例如：-f \"sdf sdg\" -d \"sdh sdi\")。"
out=$(run_check "md0" "sdh" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1, got $rc"
  exit 1
fi
if ! echo "$out" | grep -q "錯誤：MDRAID 虛擬裝置無法直接使用 ocs-onthefly 進行複製: \"md0\""; then
  echo "FAIL: Localized zh_TW error message not matched. Got: $out"
  exit 1
fi
if ! echo "$out" | grep -q "請改為指定底層的實體成員磁碟"; then
  echo "FAIL: Localized zh_TW hint message not matched. Got: $out"
  exit 1
fi
[ -f "/root/drbl/lang/bash/en_US" ] && . /root/drbl/lang/bash/en_US || { [ -f "/usr/share/drbl/lang/bash/en_US" ] && . /usr/share/drbl/lang/bash/en_US; }
echo "PASS: Localized zh_TW prompt verified."

# --- Test 2: Refusal of source /dev/md0 ---
echo "--- Test 2: Refusal of source /dev/md0 (-f /dev/md0 -d /dev/sdh) ---"
out=$(run_check "/dev/md0" "/dev/sdh" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1, got $rc"
  exit 1
fi
if ! echo "$out" | grep -q "Error: MDRAID virtual device cannot be cloned directly with ocs-onthefly: \"/dev/md0\""; then
  echo "FAIL: Output did not contain expected error message. Got: $out"
  exit 1
fi
echo "PASS: Source /dev/md0 refused."

# --- Test 3: Refusal of source /dev/md126 ---
echo "--- Test 3: Refusal of source /dev/md126 ---"
out=$(run_check "/dev/md126" "sda" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1, got $rc"
  exit 1
fi
if ! echo "$out" | grep -q "Error: MDRAID virtual device cannot be cloned directly with ocs-onthefly: \"/dev/md126\""; then
  echo "FAIL: Output did not contain expected error message. Got: $out"
  exit 1
fi
echo "PASS: Source /dev/md126 refused."

# --- Test 4: Refusal of source /dev/md/root or /dev/md/0 ---
echo "--- Test 4: Refusal of source named md device (/dev/md/root) ---"
out=$(run_check "/dev/md/root" "sda" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1, got $rc"
  exit 1
fi
if ! echo "$out" | grep -q "Error: MDRAID virtual device cannot be cloned directly with ocs-onthefly: \"/dev/md/root\""; then
  echo "FAIL: Output did not contain expected error message. Got: $out"
  exit 1
fi
echo "PASS: Source /dev/md/root refused."

# --- Test 5: Refusal of MD partition md126p1 ---
echo "--- Test 5: Refusal of source MD partition (md126p1) ---"
out=$(run_check "md126p1" "sda1" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1, got $rc"
  exit 1
fi
if ! echo "$out" | grep -q "Error: MDRAID virtual device cannot be cloned directly with ocs-onthefly: \"md126p1\""; then
  echo "FAIL: Output did not contain expected error message. Got: $out"
  exit 1
fi
echo "PASS: Source md126p1 refused."

# --- Test 6: Refusal when MD device is mixed with physical disk ---
echo "--- Test 6: Refusal of mixed source (\"sdf md0\") ---"
out=$(run_check "sdf md0" "sdh sdi" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1, got $rc"
  exit 1
fi
if ! echo "$out" | grep -q "Error: MDRAID virtual device cannot be cloned directly with ocs-onthefly: \"md0\""; then
  echo "FAIL: Output did not contain expected error message. Got: $out"
  exit 1
fi
echo "PASS: Mixed source containing md0 refused."

# --- Test 7: Refusal of target md0 ---
echo "--- Test 7: Refusal of target md0 (-f sdf -d md0) ---"
out=$(run_check "sdf" "md0" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1, got $rc"
  exit 1
fi
if ! echo "$out" | grep -q "Error: MDRAID virtual device cannot be used as target device with ocs-onthefly: \"md0\""; then
  echo "FAIL: Output did not contain expected error message. Got: $out"
  exit 1
fi
echo "PASS: Target md0 refused with actionable message."

# --- Test 7b: Localized target prompt testing (zh_TW) ---
echo "--- Test 7b: Localized target refusal prompt (zh_TW) ---"
msg_md_virtual_device_cannot_be_used_as_target="錯誤：MDRAID 虛擬裝置無法在 ocs-onthefly 中作為目的裝置使用"
msg_specify_physical_target_disks_instead="請改為指定底層的實體目的磁碟 (例如：-f \"sdf sdg\" -d \"sdh sdi\")。"
out=$(run_check "sdf" "md0" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1, got $rc"
  exit 1
fi
if ! echo "$out" | grep -q "錯誤：MDRAID 虛擬裝置無法在 ocs-onthefly 中作為目的裝置使用: \"md0\""; then
  echo "FAIL: Localized zh_TW target error message not matched. Got: $out"
  exit 1
fi
if ! echo "$out" | grep -q "請改為指定底層的實體目的磁碟"; then
  echo "FAIL: Localized zh_TW target hint message not matched. Got: $out"
  exit 1
fi
[ -f "/root/drbl/lang/bash/en_US" ] && . /root/drbl/lang/bash/en_US || { [ -f "/usr/share/drbl/lang/bash/en_US" ] && . /usr/share/drbl/lang/bash/en_US; }
echo "PASS: Localized zh_TW target prompt verified."

# --- Test 8: Acceptance of valid MDRAID physical member disks ---
echo "--- Test 8: Acceptance of physical member disks (\"sdf sdg\" to \"sdh sdi\") ---"
out=$(run_check "sdf sdg" "sdh sdi" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: Expected physical member disks to be accepted, but got exit code $rc: $out"
  exit 1
fi
echo "PASS: Physical member disks accepted."

# --- Test 9: Acceptance of standard physical disks and partitions ---
echo "--- Test 9: Acceptance of standard physical disks and partitions ---"
out=$(run_check "sda" "sdb" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: Expected sda -> sdb to be accepted, but got exit code $rc: $out"
  exit 1
fi
out=$(run_check "sda1" "sdb1" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: Expected sda1 -> sdb1 to be accepted, but got exit code $rc: $out"
  exit 1
fi
out=$(run_check "nvme0n1" "sda" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: Expected nvme0n1 -> sda to be accepted, but got exit code $rc: $out"
  exit 1
fi
echo "PASS: Standard physical disks and partitions accepted."

# --- Test 10: Handling of ask_user keyword ---
echo "--- Test 10: Handling of ask_user keyword ---"
out=$(run_check "ask_user" "ask_user" "on" 2>&1) && rc=$? || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: Expected ask_user to be bypassed without error, but got exit code $rc: $out"
  exit 1
fi
echo "PASS: ask_user keyword properly bypassed."

echo "=== All MDRAID Direct Device Refusal Tests Passed Successfully! ==="
