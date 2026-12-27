#!/bin/bash
# Test BitLocker dislocker logic, stale mount cleanup, and disclaimer messages

set -e

# Load DRBL and Clonezilla functions
DRBL_SCRIPT_PATH="${DRBL_SCRIPT_PATH:-/usr/share/drbl}"
[ -f "$DRBL_SCRIPT_PATH/sbin/drbl-conf-functions" ] && . "$DRBL_SCRIPT_PATH/sbin/drbl-conf-functions"
[ -f "/etc/drbl/drbl-ocs.conf" ] && . /etc/drbl/drbl-ocs.conf

# Load the workspace's ocs-functions under test
. ./scripts/sbin/ocs-functions

test_disclaimer_eow_from_l10n() {
  # Test that ocs-functions does not contain a hardcoded fallback default for msg_bitlocker_disclaimer_eow
  local found
  found="$(grep -c 'msg_bitlocker_disclaimer_eow:-' ./scripts/sbin/ocs-functions || true)"
  assertEquals "ocs-functions should not contain hardcoded fallback for msg_bitlocker_disclaimer_eow" "0" "$found"

  # Test that msg_bitlocker_disclaimer_eow is defined in L10n files
  found="$(grep -c 'msg_bitlocker_disclaimer_eow=' /root/drbl/lang/bash/en_US || true)"
  assertEquals "msg_bitlocker_disclaimer_eow should be defined in /root/drbl/lang/bash/en_US" "1" "$found"

  # Source en_US and verify the message contents
  local val
  val="$(bash -c '. /root/drbl/lang/bash/en_US && echo "$msg_bitlocker_disclaimer_eow"')"
  assertNotNull "msg_bitlocker_disclaimer_eow should not be null after loading en_US" "$val"
  assertTrue "msg_bitlocker_disclaimer_eow should mention Used disk space only" \
    "echo '$val' | grep -qi 'Used disk space only'"
  assertTrue "msg_bitlocker_disclaimer_eow should mention Encrypt-on-Write" \
    "echo '$val' | grep -qi 'Encrypt-on-Write'"
}

test_clean_up_stale_dislocker_mount_handles_empty_path() {
  # Test that passing an empty or invalid path returns 0 safely
  clean_up_stale_dislocker_mount ""
  assertEquals "Should return 0 on empty path" 0 $?
}

test_clean_up_stale_dislocker_mount_handles_normal_directory() {
  local tmp_dir
  tmp_dir="$(mktemp -d /tmp/test_dislocker.XXXXXX)"
  
  # A normal directory is not a stale mount, clean_up should not touch or fail on it
  clean_up_stale_dislocker_mount "$tmp_dir"
  assertTrue "Normal directory should still exist after cleanup check" "[ -d '$tmp_dir' ]"
  rmdir "$tmp_dir"
}

test_dislocker_command_contains_read_only_flag() {
  # Inspect the source of ask_to_decrypt_bitlocker_partition to ensure dislocker is invoked with -r
  local func_def
  func_def="$(declare -f ask_to_decrypt_bitlocker_partition)"
  
  assertTrue "dislocker should be invoked with -r for read-only" \
    "echo '$func_def' | grep -q 'dislocker -r '"
}

test_unmount_dislocker_function_checks_proc_mounts() {
  local func_def
  func_def="$(declare -f unmount_dislocker_mount_point_if_necessary)"
  
  assertTrue "unmount_dislocker_mount_point_if_necessary should check /proc/mounts" \
    "echo '$func_def' | grep -q '/proc/mounts'"
  assertTrue "unmount_dislocker_mount_point_if_necessary should attempt fusermount -uz" \
    "echo '$func_def' | grep -q 'fusermount -uz'"
}

. shunit2
