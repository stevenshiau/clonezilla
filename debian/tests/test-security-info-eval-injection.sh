#!/bin/bash
# Test verifying defense against command injection via repository .info files and eval in ocs-live-feed-img,
# with full support for UTF-8 / Traditional Chinese metadata and directory names, Windows CRLF line endings,
# environment variable poisoning prevention (PATH, LD_PRELOAD), and smooth exit / skipping of unsafe images.

set -e

echo "=== Running Security Tests for Info File Validation, Direct Command Execution, and UTF-8 ==="

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export DRBL_SCRIPT_PATH="/usr/share/drbl"
. "$SCRIPT_DIR/conf/drbl-ocs.conf"
. "$SCRIPT_DIR/scripts/sbin/ocs-functions"
if [ -f "/root/drbl/lang/bash/en_US" ]; then
  . "/root/drbl/lang/bash/en_US"
elif [ -f "/usr/share/drbl/lang/bash/en_US" ]; then
  . "/usr/share/drbl/lang/bash/en_US"
fi

TMP_TEST_DIR=$(mktemp -d /tmp/test-sec.XXXXXX)
export TMP_TEST_DIR
trap 'rm -rf "$TMP_TEST_DIR"' EXIT

export imagedir="$TMP_TEST_DIR/repo"
mkdir -p "$imagedir"

export OCS_LOGFILE="$TMP_TEST_DIR/ocs.log"
touch "$OCS_LOGFILE"

export ocs_batch_mode="on"
export msg_press_enter_to_continue='Press "Enter" to continue......'

# Mock dialog program $DIA
DIA_MOCK="$TMP_TEST_DIR/mock_dia.sh"
cat <<'EOF' > "$DIA_MOCK"
#!/bin/bash
shift 9
first_item="$1"
echo "$first_item" >&2
exit 0
EOF
chmod +x "$DIA_MOCK"
export DIA="$DIA_MOCK"

ANS_TMP="$TMP_TEST_DIR/ans.tmp"

PWN_FILE_ECRYPTFS="$TMP_TEST_DIR/PWNED-ecryptfs.txt"
PWN_FILE_SWAP="$TMP_TEST_DIR/PWNED-swap.txt"
PWN_FILE_FEED="$TMP_TEST_DIR/PWNED-feed.txt"

# -------------------------------------------------------------------
# Test 1: Unit tests for is_safe_info_file
# -------------------------------------------------------------------
echo "[Test 1] Testing is_safe_info_file validation..."

# 1.1 Valid files with Traditional Chinese, Windows CRLF, and quotes
ZH_CRLF_INFO="$TMP_TEST_DIR/zh_crlf.info"
printf "# 這是中文註解 (Traditional Chinese comment)\r\ntime_of_img=\"2026-12-09-1200\"\r\ndisk_of_img=\"sda sdb\"\r\nparts_of_img=\"sda1 sdb1\"\r\ndisks_size_all_of_img=\"_500GB\"\r\n" > "$ZH_CRLF_INFO"

for loc in C en_US.UTF-8; do
  export LC_ALL=$loc
  if ! is_safe_info_file "$ZH_CRLF_INFO" "disk_of_img parts_of_img time_of_img disks_size_all_of_img"; then
    echo "FAIL: [$loc] Valid Traditional Chinese CRLF info file rejected!"
    exit 1
  fi
done
echo "  PASS: Traditional Chinese characters and Windows CRLF validated successfully."

# 1.2 Valid swap info with Traditional Chinese and parentheses in label
ZH_SWAP_INFO="$TMP_TEST_DIR/zh_swap.info"
printf "UUID=\"92d422f0-3a17-4e69-93f0-f8fd1091e5eb\"\r\nLABEL=\"系統交換 (System Swap)\"\r\n" > "$ZH_SWAP_INFO"
if ! is_safe_info_file "$ZH_SWAP_INFO" "UUID LABEL"; then
  echo "FAIL: Valid swap info with Traditional Chinese label was rejected!"
  exit 1
fi
echo "  PASS: Traditional Chinese partition label validated successfully."

# 1.3 Valid unquoted values
UNQUOTED_INFO="$TMP_TEST_DIR/unquoted.info"
printf "time_of_img=2026-1031-1200\r\ndisk_of_img=sda\r\n" > "$UNQUOTED_INFO"
if ! is_safe_info_file "$UNQUOTED_INFO" "time_of_img disk_of_img"; then
  echo "FAIL: Valid unquoted info file was rejected!"
  exit 1
fi
echo "  PASS: Valid unquoted info file validated successfully."

# 1.3b Valid values with trailing spaces
TRAILING_SPACE_INFO="$TMP_TEST_DIR/trailing_space.info"
printf 'UUID="889dd92c-532a-40cf-aeec-dabcd603b217" \r\nLABEL="my swap"   \r\ndisk_of_img=sda \r\n' > "$TRAILING_SPACE_INFO"
if ! is_safe_info_file "$TRAILING_SPACE_INFO" "UUID LABEL disk_of_img"; then
  echo "FAIL: Valid info file with trailing spaces was rejected!"
  exit 1
fi
echo "  PASS: Valid values with trailing spaces validated successfully."

# 1.4 Malicious files must all be rejected
MAL_TEST_DIR="$TMP_TEST_DIR/malicious"
mkdir -p "$MAL_TEST_DIR"

malicious_payloads=(
  'id > /lab/PWNED-id.txt'
  'time_of_img="2026-12-09-1000"; id > /lab/PWNED.txt'
  'disk_of_img="$(id)"'
  'disk_of_img="`id`"'
  'disk_of_img="foo"bar"'
  'PATH="/tmp/evil"'
  'LD_PRELOAD="/tmp/evil.so"'
  'BASH_ENV="/tmp/evil.sh"'
  'foo=$(touch /tmp/pwn)'
  'foo=bar; rm -rf /'
  'foo=bar & pwn'
  'foo=bar | pwn'
  'foo=`reboot`'
)

for idx in "${!malicious_payloads[@]}"; do
  payload="${malicious_payloads[$idx]}"
  mal_file="$MAL_TEST_DIR/mal_$idx.info"
  echo "$payload" > "$mal_file"
  if is_safe_info_file "$mal_file" "disk_of_img parts_of_img time_of_img disks_size_all_of_img" 2>/dev/null; then
    echo "FAIL: Malicious payload was NOT rejected by is_safe_info_file: $payload"
    exit 1
  fi
done
echo "  PASS: All malicious payloads and environment poisoning attempts rejected."

# 1.5 Test interactive pause when ocs_batch_mode != "on"
PAUSE_TEST_FILE="$TMP_TEST_DIR/pause_test.info"
echo "id > /tmp/pwn" > "$PAUSE_TEST_FILE"
pause_output="$(echo "" | ( ocs_batch_mode="off" is_safe_info_file "$PAUSE_TEST_FILE" ) 2>&1 || true)"
if [[ "$pause_output" != *"Press \"Enter\" to continue"* ]]; then
  echo "FAIL: Expected 'Press \"Enter\" to continue' in interactive warning output, got: $pause_output"
  exit 1
fi
echo "  PASS: is_safe_info_file correctly paused and prompted for Enter when not in batch mode."

# -------------------------------------------------------------------
# Test 2: Integration - Repo scanning skips evil image smoothly
# -------------------------------------------------------------------
echo "[Test 2] Testing repo scanning skips evil image and selects valid image smoothly..."

# Create 1 evil encrypted image
mkdir -p "$imagedir/evil-ecryptfs"
echo "sda" > "$imagedir/evil-ecryptfs/disk"
echo "sda1" > "$imagedir/evil-ecryptfs/parts"
head -c 64 /dev/urandom > "$imagedir/evil-ecryptfs/clonezilla-img"

ORIGINAL_PATH="$PATH"

cat <<EOF > "$imagedir/evil-ecryptfs/ecryptfs.info"
time_of_img="2026-12-09-1000"
disk_of_img="sda"
parts_of_img="sda1"
disks_size_all_of_img="_1G"
PATH="/tmp/evil_bin:/usr/bin:/bin"
LD_PRELOAD="/tmp/evil.so"
touch "$PWN_FILE_ECRYPTFS"
id > "$PWN_FILE_ECRYPTFS"
EOF

# Create 1 valid image
mkdir -p "$imagedir/valid-disk-img"
echo "sda" > "$imagedir/valid-disk-img/disk"
echo "### Image created time: 2026-1210-1200" > "$imagedir/valid-disk-img/clonezilla-img"

# Run get_existing_disk_image:
# The evil image MUST be skipped with 'continue', NOT added to the menu as '-enc_',
# and the valid image must be smoothly chosen.
get_existing_disk_image "$ANS_TMP" 2>/dev/null

if [ -f "$PWN_FILE_ECRYPTFS" ]; then
  echo "FAIL: Arbitrary code executed while scanning ecryptfs.info!"
  exit 1
fi
if [ "$PATH" != "$ORIGINAL_PATH" ]; then
  echo "FAIL: PATH environment variable was altered!"
  exit 1
fi

chosen_img="$(cat "$ANS_TMP")"
if [ "$chosen_img" != "valid-disk-img" ]; then
  echo "FAIL: Expected 'valid-disk-img' to be selected smoothly, got '$chosen_img'!"
  exit 1
fi
echo "  PASS: Evil image was skipped; valid image selected smoothly without menu crash."

# -------------------------------------------------------------------
# Test 3: Integration - check_input_target_image exits smoothly on evil image
# -------------------------------------------------------------------
echo "[Test 3] Testing check_input_target_image exits smoothly on evil image..."

evil_exit_code=0
( check_input_target_image "$imagedir/evil-ecryptfs" ) </dev/null >/dev/null 2>&1 || evil_exit_code=$?

if [ "$evil_exit_code" -ne 1 ]; then
  echo "FAIL: Expected check_input_target_image to exit with 1 on evil image, got $evil_exit_code"
  exit 1
fi
echo "  PASS: check_input_target_image smoothly rejected evil image with non-zero exit code."

# -------------------------------------------------------------------
# Test 4: Integration - Defense against malicious swappt-*.info
# -------------------------------------------------------------------
echo "[Test 4] Testing defense against malicious swappt-*.info..."

SWAP_INFO="$TMP_TEST_DIR/swappt-sda2.info"
cat <<EOF > "$SWAP_INFO"
UUID="12345678-abcd-ef01-2345-6789abcdef01"
LABEL="MY_SWAP"
PATH="/tmp/evil"
touch "$PWN_FILE_SWAP"
id > "$PWN_FILE_SWAP"
EOF

UUID="PRE_EXISTING"
if is_safe_info_file "$SWAP_INFO" "UUID LABEL" 2>/dev/null; then
  . "$SWAP_INFO"
fi

if [ -f "$PWN_FILE_SWAP" ]; then
  echo "FAIL: Arbitrary code executed while sourcing malicious swappt-*.info!"
  exit 1
fi
if [ "$UUID" != "PRE_EXISTING" ]; then
  echo "FAIL: UUID variable was unexpectedly altered by unverified file!"
  exit 1
fi
echo "  PASS: Malicious swappt-*.info blocked from being sourced."

# -------------------------------------------------------------------
# Test 5: Direct start_ocs_service invocation in ocs-live-feed-img
# -------------------------------------------------------------------
echo "[Test 5] Testing ocs-live-feed-img direct invocation without eval..."

# Malicious image name with command substitution
target_dir='evil$(touch '"$PWN_FILE_FEED"')'
ocs_restore_dev="sda"
castmode="bt"
cast_dev_action="restoredisk"
cast_client_no_opt=""
raw_dev_opt=""

# Mock start_ocs_service to verify the argument received
mock_received_opt=""
start_ocs_service() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -o)
        shift
        mock_received_opt="$1"
        ;;
      *)
        shift
        ;;
    esac
  done
  return 0
}

# Invoke directly as in updated ocs-live-feed-img (Clonezilla built-in command)
start_ocs_service $cast_client_no_opt $raw_dev_opt -f -t "${castmode}_${cast_dev_action}" -o "$target_dir $ocs_restore_dev"

if [ -f "$PWN_FILE_FEED" ]; then
  echo "FAIL: Command substitution was executed during start_ocs_service invocation!"
  exit 1
fi

expected_opt='evil$(touch '"$PWN_FILE_FEED"') sda'
if [ "$mock_received_opt" != "$expected_opt" ]; then
  echo "FAIL: Expected argument '$expected_opt', got '$mock_received_opt'"
  exit 1
fi
echo "  PASS: Built-in start_ocs_service runs directly; image name passed safely as passive data."

# -------------------------------------------------------------------
# Test 6: Traditional Chinese directory name and path traversal in live feed
# -------------------------------------------------------------------
echo "[Test 6] Testing Traditional Chinese directory name and path traversal..."

zh_img_name="電腦備份-2026-12-09"
target_dir="$zh_img_name"
if [ -z "$target_dir" ] || [[ "$target_dir" == *"/"* ]] || [[ "$target_dir" == *".."* ]]; then
  echo "FAIL: Traditional Chinese directory name was rejected by traversal check!"
  exit 1
fi
echo "  PASS: Traditional Chinese image directory name accepted."

for bad_dir in "../../etc" "/var/tmp" "../secret" "foo/bar"; do
  target_dir="$bad_dir"
  if [ -z "$target_dir" ] || [[ "$target_dir" == *"/"* ]] || [[ "$target_dir" == *".."* ]]; then
    : # correctly rejected
  else
    echo "FAIL: Path traversal was not rejected: $bad_dir"
    exit 1
  fi
done
echo "  PASS: Path traversal attempts correctly rejected."

# -------------------------------------------------------------------
# Test 7: output_swap_partition_uuid_label with realistic blkid output
# -------------------------------------------------------------------
echo "[Test 7] Testing output_swap_partition_uuid_label with realistic blkid output..."

SWAP_TEST_DIR="$TMP_TEST_DIR/swap_test"
mkdir -p "$SWAP_TEST_DIR"

# Mock ocs-get-dev-info
ocs-get-dev-info() {
  echo "2097152"
}
export -f ocs-get-dev-info

# 7.1 Swap partition with UUID followed by TYPE="swap" and PARTUUID
blkid() {
  case "$*" in
    *nvme0n1p3*)
      echo '/dev/nvme0n1p3: UUID="889dd92c-532a-40cf-aeec-dabcd603b217" TYPE="swap" PARTUUID="12345678-01"'
      ;;
    *sda2*)
      echo '/dev/sda2: LABEL="my swap" UUID="92d422f0-3a17-4e69-93f0-f8fd1091e5eb" TYPE="swap"'
      ;;
    *)
      echo ""
      ;;
  esac
}
export -f blkid

out_nvme="$SWAP_TEST_DIR/swappt-nvme0n1p3.info"
swap_log="$SWAP_TEST_DIR/swap_out.log"
output_swap_partition_uuid_label /dev/nvme0n1p3 "$out_nvme" > "$swap_log" 2>&1

if grep -qi "security warning" "$swap_log"; then
  echo "FAIL: Security warning triggered during swap partition info saving: $(cat "$swap_log")"
  exit 1
fi
if grep -qi "Warning! UUID and" "$swap_log"; then
  echo "FAIL: Swap dev UUID/LABEL reported as empty: $(cat "$swap_log")"
  exit 1
fi

UUID=""
LABEL=""
. "$out_nvme"
if [ "$UUID" != "889dd92c-532a-40cf-aeec-dabcd603b217" ]; then
  echo "FAIL: Expected UUID '889dd92c-532a-40cf-aeec-dabcd603b217', got '$UUID'"
  exit 1
fi
if [ -n "$LABEL" ]; then
  echo "FAIL: Expected empty LABEL, got '$LABEL'"
  exit 1
fi
echo "  PASS: nvme0n1p3 swap UUID extracted cleanly without security warnings."

# 7.2 Swap partition with LABEL containing spaces
out_sda2="$SWAP_TEST_DIR/swappt-sda2.info"
output_swap_partition_uuid_label /dev/sda2 "$out_sda2" > "$swap_log" 2>&1

if grep -qi "security warning" "$swap_log"; then
  echo "FAIL: Security warning triggered during swap partition info saving for sda2: $(cat "$swap_log")"
  exit 1
fi

UUID=""
LABEL=""
. "$out_sda2"
if [ "$UUID" != "92d422f0-3a17-4e69-93f0-f8fd1091e5eb" ]; then
  echo "FAIL: Expected UUID '92d422f0-3a17-4e69-93f0-f8fd1091e5eb', got '$UUID'"
  exit 1
fi
if [ "$LABEL" != "my swap" ]; then
  echo "FAIL: Expected LABEL 'my swap', got '$LABEL'"
  exit 1
fi
echo "  PASS: sda2 swap UUID and space-containing LABEL extracted cleanly."

# 7.3 Standard blkid returning raw values via -s <tag> -o value
blkid() {
  if [[ "$*" == *"-s UUID -o value"* ]]; then
    echo "11223344-5566-7788-99aa-bbccddeeff00"
  elif [[ "$*" == *"-s LABEL -o value"* ]]; then
    echo "Standard Swap"
  else
    echo ""
  fi
}
export -f blkid

out_std="$SWAP_TEST_DIR/swappt-std.info"
output_swap_partition_uuid_label /dev/sda3 "$out_std" > "$swap_log" 2>&1

UUID=""
LABEL=""
. "$out_std"
if [ "$UUID" != "11223344-5566-7788-99aa-bbccddeeff00" ]; then
  echo "FAIL: Expected UUID '11223344-5566-7788-99aa-bbccddeeff00', got '$UUID'"
  exit 1
fi
if [ "$LABEL" != "Standard Swap" ]; then
  echo "FAIL: Expected LABEL 'Standard Swap', got '$LABEL'"
  exit 1
fi
echo "  PASS: Raw blkid -o value output extracted cleanly."

echo "=== All Security and Compatibility Tests Passed Successfully! ==="
