#!/bin/bash
# Standalone unit test for confirm_continue_no_default_answer EOF / non-terminal handling.
# Verifies that confirmation prompts cleanly abort when standard input is not a terminal,
# is redirected from /dev/null, or reaches EOF, preventing infinite loops during batch restores.

set -e

echo "=== Running Confirm No-Terminal / EOF Tests ==="

TMP_DIR="$(mktemp -d /tmp/test-confirm-eof.XXXXXX)"
export OCS_LOGFILE="$TMP_DIR/ocs.log"
touch "$OCS_LOGFILE"

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# Mock dependencies
copy_error_log() { :; }
export -f copy_error_log
my_ocs_exit() { exit "${1:-1}"; }
export -f my_ocs_exit

# Load language file
if [ -f "/root/drbl/lang/bash/en_US" ]; then
  . /root/drbl/lang/bash/en_US
elif [ -f "/usr/share/drbl/lang/bash/en_US" ]; then
  . /usr/share/drbl/lang/bash/en_US
fi

# Extract confirm_continue_no_default_answer from drbl-functions
DRBL_FUNCS=""
if [ -f "/root/drbl/scripts/sbin/drbl-functions" ]; then
  DRBL_FUNCS="/root/drbl/scripts/sbin/drbl-functions"
elif [ -f "/usr/share/drbl/sbin/drbl-functions" ]; then
  DRBL_FUNCS="/usr/share/drbl/sbin/drbl-functions"
fi

FUNC_CODE=$(sed -n '/^confirm_continue_no_default_answer() {/,/^} # end of confirm_continue_no_default_answer/p' "$DRBL_FUNCS")
if [ -z "$FUNC_CODE" ]; then
  echo "FAIL: Could not extract confirm_continue_no_default_answer from drbl-functions"
  exit 1
fi
eval "$FUNC_CODE"

# --- Test 1: Immediate EOF on stdin (/dev/null) ---
echo "--- Test 1: Input from /dev/null (Batch with no terminal) ---"
out=$(timeout 3 bash -c '
  '"$FUNC_CODE"'
  msg_stdin_not_terminal_or_eof="'"$msg_stdin_not_terminal_or_eof"'"
  msg_program_stop="Program terminated"
  confirm_continue_no_default_answer </dev/null
' 2>&1) && rc=$? || rc=$?

if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1 on EOF, got $rc: $out"
  exit 1
fi
if ! echo "$out" | grep -q "Standard input is not a terminal or reached EOF"; then
  echo "FAIL: Did not output EOF error message. Got: $out"
  exit 1
fi
echo "PASS: /dev/null input exited immediately without infinite loop."

# --- Test 2: Input from empty pipe ---
echo "--- Test 2: Empty pipe input ---"
out=$(timeout 3 bash -c '
  '"$FUNC_CODE"'
  msg_stdin_not_terminal_or_eof="'"$msg_stdin_not_terminal_or_eof"'"
  msg_program_stop="Program terminated"
  echo -n "" | confirm_continue_no_default_answer
' 2>&1) && rc=$? || rc=$?

if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1 on empty pipe, got $rc: $out"
  exit 1
fi
if ! echo "$out" | grep -q "Standard input is not a terminal or reached EOF"; then
  echo "FAIL: Did not output EOF error message on empty pipe. Got: $out"
  exit 1
fi
echo "PASS: Empty pipe input exited immediately without infinite loop."

# --- Test 3: Invalid input followed by EOF ---
echo "--- Test 3: Invalid input followed by EOF ---"
out=$(timeout 3 bash -c '
  '"$FUNC_CODE"'
  msg_stdin_not_terminal_or_eof="'"$msg_stdin_not_terminal_or_eof"'"
  msg_you_have_to_enter_yes_or_no="You have to enter yes or no!"
  msg_program_stop="Program terminated"
  echo "invalid_choice" | confirm_continue_no_default_answer
' 2>&1) && rc=$? || rc=$?

if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1 on EOF after invalid input, got $rc: $out"
  exit 1
fi
if ! echo "$out" | grep -q "You have to enter yes or no"; then
  echo "FAIL: Did not warn about invalid choice. Got: $out"
  exit 1
fi
if ! echo "$out" | grep -q "Standard input is not a terminal or reached EOF"; then
  echo "FAIL: Did not output EOF error message after input ended. Got: $out"
  exit 1
fi
echo "PASS: Invalid input followed by EOF aborted without infinite loop."

# --- Test 4: Valid 'yes' input via pipe ---
echo "--- Test 4: Valid 'yes' piped input ---"
out=$(timeout 3 bash -c '
  '"$FUNC_CODE"'
  msg_ok_let_do_it="OK, let'\''s do it!"
  echo "yes" | confirm_continue_no_default_answer
' 2>&1) && rc=$? || rc=$?

if [ "$rc" -ne 0 ]; then
  echo "FAIL: Expected exit code 0 on 'yes', got $rc: $out"
  exit 1
fi
if ! echo "$out" | grep -q "OK, let's do it"; then
  echo "FAIL: Did not proceed on 'yes'. Got: $out"
  exit 1
fi
echo "PASS: Piped 'yes' confirmed successfully."

# --- Test 5: Valid 'no' input via pipe ---
echo "--- Test 5: Valid 'no' piped input ---"
out=$(timeout 3 bash -c '
  '"$FUNC_CODE"'
  msg_program_stop="Program terminated"
  echo "no" | confirm_continue_no_default_answer
' 2>&1) && rc=$? || rc=$?

if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1 on 'no', got $rc: $out"
  exit 1
fi
if ! echo "$out" | grep -q "Program terminated"; then
  echo "FAIL: Did not terminate on 'no'. Got: $out"
  exit 1
fi
echo "PASS: Piped 'no' rejected successfully."

# --- Test 6: Localized error message (zh_TW) ---
echo "--- Test 6: Localized error message (zh_TW) ---"
out=$(timeout 3 bash -c '
  '"$FUNC_CODE"'
  msg_stdin_not_terminal_or_eof="標準輸入非終端機或已達檔案結尾 (EOF)，無法提示確認。"
  msg_program_stop="程式終止"
  confirm_continue_no_default_answer </dev/null
' 2>&1) && rc=$? || rc=$?

if [ "$rc" -ne 1 ]; then
  echo "FAIL: Expected exit code 1 on zh_TW, got $rc: $out"
  exit 1
fi
if ! echo "$out" | grep -q "標準輸入非終端機或已達檔案結尾"; then
  echo "FAIL: Did not output localized zh_TW message. Got: $out"
  exit 1
fi
echo "PASS: Localized error message verified."

echo "=== All Confirm No-Terminal / EOF Tests Passed Successfully! ==="
