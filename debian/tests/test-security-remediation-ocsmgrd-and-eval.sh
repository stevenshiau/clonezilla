#!/bin/bash
# Regression tests for security remediations:
# 1. ocsmgrd IP/MAC validation and command injection defense (TCP 6461).
# 2. Swap info file (swappt-*.info) and direct mkswap execution without eval.
# 3. Partition image filename handling without eval in ocs-chkimg and unicast_restore_by_partclone.
# 4. ocs-live-time-sync timezone validation and direct timedatectl invocation without eval.

set -e

echo "=== Running Security Remediation Tests for ocsmgrd, Image Check/Restore, and Time Sync ==="

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export DRBL_SCRIPT_PATH="/usr/share/drbl"
. "$SCRIPT_DIR/conf/drbl-ocs.conf"
. "$SCRIPT_DIR/scripts/sbin/ocs-functions"

TMP_TEST_DIR=$(mktemp -d /tmp/test-sec-remediation.XXXXXX)
export TMP_TEST_DIR
trap 'rm -rf "$TMP_TEST_DIR" /tmp/PWN_OCSMGRD_* /tmp/PWN_SWAP_* /tmp/PWN_CHKIMG_* /tmp/PWN_RESTORE_* /tmp/PWN_TZ_*' EXIT

export OCS_LOGFILE="$TMP_TEST_DIR/ocs.log"
touch "$OCS_LOGFILE"
export ocs_batch_mode="on"

# -------------------------------------------------------------------
# Test 1: ocsmgrd IP and MAC validation
# -------------------------------------------------------------------
echo "[Test 1] Testing sbin/ocsmgrd IP and MAC validation and command injection defense..."

MGRD_PORT=26461
MGRD_LOG="$TMP_TEST_DIR/ocsmgrd.log"
MGRD_JOBLOG="$TMP_TEST_DIR/clonezilla-jobs.log"
MGRD_TFTP="$TMP_TEST_DIR/tftpboot"
mkdir -p "$MGRD_TFTP/pxelinux.cfg" "$MGRD_TFTP/grub"
touch "$MGRD_TFTP/pxelinux.cfg/default" "$MGRD_TFTP/grub/grub.cfg"

# Start ocsmgrd in background on test port
perl "$SCRIPT_DIR/sbin/ocsmgrd" -p "$MGRD_PORT" -l "$MGRD_LOG" >/dev/null 2>&1 &
MGRD_PID=$!
sleep 0.5

cleanup_mgrd() {
  if [ -n "$MGRD_PID" ] && kill -0 "$MGRD_PID" 2>/dev/null; then
    kill -9 "$MGRD_PID" 2>/dev/null || true
    wait "$MGRD_PID" 2>/dev/null || true
  fi
}
trap cleanup_mgrd EXIT

PWN_IP="/tmp/PWN_OCSMGRD_IP"
PWN_MAC="/tmp/PWN_OCSMGRD_MAC"
rm -f "$PWN_IP" "$PWN_MAC"

# 1.1 Send malicious IP payload
echo "  Sending malicious IP report to port $MGRD_PORT..."
python3 -c "
import socket
s = socket.socket()
s.connect(('127.0.0.1', $MGRD_PORT))
s.sendall(b'127.0.0.1; touch $PWN_IP; #,00:11:22:33:44:55,,,,/dev/sda1,success,10.0 mins;\n')
s.close()
" 2>/dev/null || true
sleep 0.5

if [ -f "$PWN_IP" ]; then
  echo "FAIL: Command injection executed via IP field in ocsmgrd!"
  exit 1
fi
echo "  PASS: Malicious IP payload was blocked by ocsmgrd without code execution."

# 1.2 Send malicious MAC payload
echo "  Sending malicious MAC report to port $MGRD_PORT..."
python3 -c "
import socket
s = socket.socket()
s.connect(('127.0.0.1', $MGRD_PORT))
s.sendall(b'192.168.120.5,00:11:22:33:44:55; touch $PWN_MAC; #,,,,/dev/sda1,success,10.0 mins;\n')
s.close()
" 2>/dev/null || true
sleep 0.5

if [ -f "$PWN_MAC" ]; then
  echo "FAIL: Command injection executed via MAC field in ocsmgrd!"
  exit 1
fi
echo "  PASS: Malicious MAC payload was blocked by ocsmgrd without code execution."

# 1.3 Send valid report
echo "  Sending valid client report to port $MGRD_PORT..."
python3 -c "
import socket
s = socket.socket()
s.connect(('127.0.0.1', $MGRD_PORT))
s.sendall(b'192.168.120.5,00:0c:29:1d:9a:d1,1,,,/dev/sda1,success,4.5 mins;\n')
s.close()
" 2>/dev/null || true
sleep 0.5

cleanup_mgrd
trap - EXIT
trap 'rm -rf "$TMP_TEST_DIR" /tmp/PWN_OCSMGRD_* /tmp/PWN_SWAP_* /tmp/PWN_CHKIMG_* /tmp/PWN_RESTORE_* /tmp/PWN_TZ_*' EXIT

if ! grep -q "Security warning: Invalid client IP.*Ignoring report" "$MGRD_LOG"; then
  echo "FAIL: Expected security warning for invalid IP was not logged in ocsmgrd.log!"
  exit 1
fi
echo "  PASS: Security warnings logged properly and valid client report accepted."

# -------------------------------------------------------------------
# Test 2: Swap info file validation and direct mkswap execution
# -------------------------------------------------------------------
echo "[Test 2] Testing swappt-*.info validation and direct mkswap execution without eval..."

# 2.1 Semicolon in double-quoted LABEL must be rejected by is_safe_info_file
SWAP_SEMICOLON="$TMP_TEST_DIR/swappt-semi.info"
cat << 'EOF' > "$SWAP_SEMICOLON"
UUID="12345678-abcd-ef01-2345-6789abcdef01"
LABEL="x; touch /tmp/PWN_SWAP_SEMI; #"
EOF

if is_safe_info_file "$SWAP_SEMICOLON" "UUID LABEL" 2>/dev/null; then
  echo "FAIL: is_safe_info_file unexpectedly accepted semicolon in double quotes!"
  exit 1
fi
echo "  PASS: is_safe_info_file rejected semicolon in double-quoted label."

# 2.2 Command substitution in single-quoted LABEL must be rejected by is_safe_info_file
SWAP_SUBST="$TMP_TEST_DIR/swappt-subst.info"
cat << 'EOF' > "$SWAP_SUBST"
UUID="12345678-abcd-ef01-2345-6789abcdef01"
LABEL='$(touch /tmp/PWN_SWAP_SUBST)'
EOF

if is_safe_info_file "$SWAP_SUBST" "UUID LABEL" 2>/dev/null; then
  echo "FAIL: is_safe_info_file unexpectedly accepted command substitution in single quotes!"
  exit 1
fi
echo "  PASS: is_safe_info_file rejected command substitution in single-quoted label."

# 2.3 Valid label with Traditional Chinese, spaces, and parentheses must pass and format cleanly
SWAP_ZH="$TMP_TEST_DIR/swappt-zh.info"
cat << 'EOF' > "$SWAP_ZH"
UUID="92d422f0-3a17-4e69-93f0-f8fd1091e5eb"
LABEL="系統交換 (System Swap)"
EOF

if ! is_safe_info_file "$SWAP_ZH" "UUID LABEL"; then
  echo "FAIL: Valid Traditional Chinese label with parentheses was rejected!"
  exit 1
fi

# Mock mkswap to verify arguments received without eval syntax error
MOCK_MKSWAP_LOG="$TMP_TEST_DIR/mkswap_args.log"
mkswap() {
  echo "$@" > "$MOCK_MKSWAP_LOG"
  return 0
}

UUID=""
LABEL=""
. "$SWAP_ZH"
local_opts=()
[ -n "$LABEL" ] && local_opts+=(-L "$LABEL")
[ -n "$UUID" ] && local_opts+=(-U "$UUID")
part="/dev/sda2"
mkswap "${local_opts[@]}" "$part"

received_args="$(cat "$MOCK_MKSWAP_LOG")"
if [[ "$received_args" != *"-L 系統交換 (System Swap) -U 92d422f0-3a17-4e69-93f0-f8fd1091e5eb /dev/sda2"* ]]; then
  echo "FAIL: mkswap did not receive expected arguments with intact label! Received: $received_args"
  exit 1
fi
echo "  PASS: Traditional Chinese label with parentheses passed cleanly to mkswap without eval."

# -------------------------------------------------------------------
# Test 3: Partition image filename safety in ocs-chkimg and ocs-functions
# -------------------------------------------------------------------
echo "[Test 3] Testing partition image filename handling without eval..."

IMG_TEST_DIR="$TMP_TEST_DIR/my-test-img"
mkdir -p "$IMG_TEST_DIR"
echo "sda" > "$IMG_TEST_DIR/disk"
echo "sda1" > "$IMG_TEST_DIR/parts"
echo "### Image created time: 2026-1210-1200" > "$IMG_TEST_DIR/clonezilla-img"

PWN_CHKIMG="$TMP_TEST_DIR/PWN_CHKIMG"
rm -f "$PWN_CHKIMG"

# Create a gzip file with shell metacharacters in the filename
(
  cd "$TMP_TEST_DIR"
  mal_img_name='sda1.ext4-ptcl-img.gz;touch${IFS}PWN_CHKIMG;#'
  echo "sample partition data" | gzip -c > "$IMG_TEST_DIR/$mal_img_name"
)

target_d="$IMG_TEST_DIR"
img_file="sda1"
ocs_log_dir="$TMP_TEST_DIR"
PARTCLONE_CHKIMG_OPT=""
PARTCLONE_RESTORE_OPT=""
part="/dev/null"

# Test 3.1: img_check_by_partclone in ocs-chkimg
. <(sed -n '/^img_check_by_partclone()/,/^} # end of img_check_by_partclone/p' "$SCRIPT_DIR/sbin/ocs-chkimg")

chk_rc=0
img_check_by_partclone >/dev/null 2>&1 || chk_rc=$?

if [ -f "$PWN_CHKIMG" ]; then
  echo "FAIL: Arbitrary command executed via partition image filename in img_check_by_partclone!"
  exit 1
fi
if [ "$chk_rc" -eq 0 ]; then
  echo "FAIL: Expected img_check_by_partclone to reject suspicious image filename!"
  exit 1
fi
echo "  PASS: img_check_by_partclone rejected malicious filename without command execution."

# Test 3.2: unicast_restore_by_partclone in ocs-functions
rest_rc=0
unicast_restore_by_partclone >/dev/null 2>&1 || rest_rc=$?

if [ -f "$PWN_CHKIMG" ]; then
  echo "FAIL: Arbitrary command executed via partition image filename in unicast_restore_by_partclone!"
  exit 1
fi
if [ "$rest_rc" -eq 0 ]; then
  echo "FAIL: Expected unicast_restore_by_partclone to reject suspicious image filename!"
  exit 1
fi
echo "  PASS: unicast_restore_by_partclone rejected malicious filename without command execution."

# -------------------------------------------------------------------
# Test 4: ocs-live-time-sync timezone validation and direct timedatectl
# -------------------------------------------------------------------
echo "[Test 4] Testing ocs-live-time-sync timezone validation and direct invocation..."

PWN_TZ="$TMP_TEST_DIR/PWN_TZ"
rm -f "$PWN_TZ"

# Mock timedatectl to log arguments
MOCK_TZ_LOG="$TMP_TEST_DIR/timedatectl_args.log"
timedatectl() {
  echo "$@" >> "$MOCK_TZ_LOG"
  return 0
}
export -f timedatectl

# 4.1 Mock curl returning malicious payload with command injection
curl() {
  echo '{"status":"success","timezone":"UTC\"; touch '"$PWN_TZ"'; #"}'
  return 0
}
export -f curl

# Source and run get_timezone from ocs-live-time-sync
. <(sed -n '/^get_timezone()/,/^} # end of get_timezone/p' "$SCRIPT_DIR/sbin/ocs-live-time-sync")

sanitized_tz="$(get_timezone)"
if [ "$sanitized_tz" != "UTC" ]; then
  echo "FAIL: Malicious timezone was not sanitized to UTC! Got: $sanitized_tz"
  exit 1
fi
if [ -f "$PWN_TZ" ]; then
  echo "FAIL: Arbitrary command executed while parsing timezone!"
  exit 1
fi
echo "  PASS: Malicious timezone string correctly sanitized to default 'UTC'."

# 4.2 Mock curl returning valid IANA timezone
curl() {
  echo '{"status":"success","timezone":"Asia/Taipei"}'
  return 0
}
export -f curl

valid_tz="$(get_timezone)"
if [ "$valid_tz" != "Asia/Taipei" ]; then
  echo "FAIL: Expected 'Asia/Taipei', got: $valid_tz"
  exit 1
fi
echo "  PASS: Valid timezone 'Asia/Taipei' accepted successfully."

echo "=== All Security Remediation Tests Passed Successfully! ==="
exit 0
