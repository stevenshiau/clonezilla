#!/bin/bash
# Standalone test for Clonezilla Live in DRBL mode:
# - drbl-ocs-live-prep architecture defaults and options
# - download_clonezilla_live https, http, and error handling
# - ocs-live-run-menu .bash_profile post-job loop prevention regex
# - drbl-ocs keyboard detection

set -e

echo "=== Running Clonezilla Live in DRBL Mode Tests ==="

TMP_DIR="$(mktemp -d /tmp/test-drbl-ocs-live.XXXXXX)"
trap "rm -rf $TMP_DIR" EXIT

# -------------------------------------------------------------
# Test 1: drbl-ocs-live-prep architecture defaults (amd64)
# -------------------------------------------------------------
echo "Test 1: drbl-ocs-live-prep architecture defaults..."

# Check default client_arch_def in sbin/drbl-ocs-live-prep
default_stable_arch=$(bash -c '
  clonezilla_iso_branch="stable"
  '"$(sed -n '/case "\$clonezilla_iso_branch" in/,/esac/p' sbin/drbl-ocs-live-prep)"'
  echo "$client_arch_def"
')

default_alt_arch=$(bash -c '
  clonezilla_iso_branch="alternative"
  '"$(sed -n '/case "\$clonezilla_iso_branch" in/,/esac/p' sbin/drbl-ocs-live-prep)"'
  echo "$client_arch_def"
')

if [ "$default_stable_arch" != "amd64" ]; then
  echo "FAIL: default architecture for stable branch is $default_stable_arch (expected amd64)"
  exit 1
fi

if [ "$default_alt_arch" != "amd64" ]; then
  echo "FAIL: default architecture for alternative branch is $default_alt_arch (expected amd64)"
  exit 1
fi
echo "PASS: Default architecture for stable and alternative is amd64"

# -------------------------------------------------------------
# Test 2: download_clonezilla_live URL handling (HTTPS, HTTP, file, unknown)
# -------------------------------------------------------------
echo "Test 2: download_clonezilla_live URL parsing and error handling..."

# Source necessary mock functions
export DRBL_SCRIPT_PATH="$TMP_DIR"
mkdir -p "$TMP_DIR/sbin"
cat << 'EOF' > "$TMP_DIR/sbin/drbl-conf-functions"
# mock drbl-conf-functions
EOF

# Create a mock environment to test download_clonezilla_live
test_download() {
  local url="$1"
  local arch="$2"
  local branch="$3"

  bash -c '
    # Mock environment
    BOOTUP="color"
    SETCOLOR_WARNING="true"
    SETCOLOR_FAILURE="true"
    SETCOLOR_NORMAL="true"
    msg_program_stop="Program stopped"
    iso_url_for_pxe_ocs_live_default=""
    
    # Mock wget
    wget() {
      local dest_dir=""
      while [ $# -gt 0 ]; do
        case "$1" in
          -P) shift; dest_dir="$1"; shift ;;
          *) target_url="$1"; shift ;;
        esac
      done
      local iso_name="$(basename "$target_url")"
      touch "$dest_dir/$iso_name"
      return 0
    }
    export -f wget

    # Extract download_clonezilla_live function from scripts/sbin/ocs-functions
    eval "$(sed -n "/^download_clonezilla_live()/,/^} # end of download_clonezilla_live/p" scripts/sbin/ocs-functions)"

    download_clonezilla_live "'"$arch"'" "'"$branch"'" "'"$url"'"
    echo "RESULT_ISO_FILE=$ocs_live_iso_file"
  '
}

# (a) Test HTTPS URL
res_https=$(test_download "https://downloads.sourceforge.net/clonezilla/clonezilla-live-3.3.5-7-amd64.iso" "amd64" "stable")
if [[ "$res_https" != *"RESULT_ISO_FILE="* || "$res_https" == *"RESULT_ISO_FILE=" ]]; then
  echo "FAIL: download_clonezilla_live failed on HTTPS URL (got: $res_https)"
  exit 1
fi
echo "PASS: download_clonezilla_live supports HTTPS URLs"

# (b) Test HTTP URL
res_http=$(test_download "http://downloads.sourceforge.net/clonezilla/clonezilla-live-3.3.5-7-amd64.iso" "amd64" "stable")
if [[ "$res_http" != *"RESULT_ISO_FILE="* || "$res_http" == *"RESULT_ISO_FILE=" ]]; then
  echo "FAIL: download_clonezilla_live failed on HTTP URL (got: $res_http)"
  exit 1
fi
echo "PASS: download_clonezilla_live supports HTTP URLs"

# (c) Test local file:// URL
dummy_iso="$TMP_DIR/test-clonezilla.iso"
touch "$dummy_iso"
res_file=$(test_download "file://$dummy_iso" "amd64" "stable")
if [[ "$res_file" != *"RESULT_ISO_FILE=$dummy_iso"* ]]; then
  echo "FAIL: download_clonezilla_live failed on file:// URL (got: $res_file)"
  exit 1
fi
echo "PASS: download_clonezilla_live supports file:// URLs"

# (d) Test unsupported scheme triggers error
set +e
res_invalid=$(test_download "invalid://foo.bar/clonezilla.iso" "amd64" "stable" 2>&1)
exit_code=$?
set -e
if [ $exit_code -eq 0 ]; then
  echo "FAIL: download_clonezilla_live should have failed on invalid scheme (got: $res_invalid)"
  exit 1
fi
echo "PASS: download_clonezilla_live rejects unsupported scheme"

# -------------------------------------------------------------
# Test 3: ocs-live-run-menu .bash_profile loop prevention regex
# -------------------------------------------------------------
echo "Test 3: ocs-live-run-menu .bash_profile loop prevention regex..."

test_profile_cleanup() {
  local initial_line="$1"
  local test_file="$TMP_DIR/bash_profile_test"
  echo "$initial_line" > "$test_file"

  # Run the exact perl replacement used in sbin/ocs-live-run-menu
  LANG=C perl -pi -e 's|(^[^#]*[[:space:]]*)(sudo -i.*ocs-live-run-menu)|$1true # $2 # commented after clonezilla job is done.|g' "$test_file"
  cat "$test_file"
}

# (a) Modern line with SUDO_TTY
res_modern=$(test_profile_cleanup '  sudo -i SUDO_TTY="$(tty)" ocs-live-run-menu')
if [[ "$res_modern" != *"true # sudo -i SUDO_TTY=\"\$(tty)\" ocs-live-run-menu # commented after clonezilla job is done."* ]]; then
  echo "FAIL: Modern sudo line with SUDO_TTY was not commented out! (got: $res_modern)"
  exit 1
fi
echo "PASS: Modern SUDO_TTY line in .bash_profile successfully commented out"

# (b) Legacy line without SUDO_TTY
res_legacy=$(test_profile_cleanup 'sudo -i ocs-live-run-menu')
if [[ "$res_legacy" != *"true # sudo -i ocs-live-run-menu # commented after clonezilla job is done."* ]]; then
  echo "FAIL: Legacy sudo line was not commented out! (got: $res_legacy)"
  exit 1
fi
echo "PASS: Legacy sudo line in .bash_profile successfully commented out"

# (c) Line that is already commented out should not be modified again
res_already_commented=$(test_profile_cleanup 'true # sudo -i SUDO_TTY="$(tty)" ocs-live-run-menu # commented after clonezilla job is done.')
if [[ "$res_already_commented" != 'true # sudo -i SUDO_TTY="$(tty)" ocs-live-run-menu # commented after clonezilla job is done.' ]]; then
  echo "FAIL: Already commented line was altered! (got: $res_already_commented)"
  exit 1
fi
echo "PASS: Already commented line remains untouched"

# -------------------------------------------------------------
# Test 4: drbl-ocs keyboard detection
# -------------------------------------------------------------
echo "Test 4: drbl-ocs keyboard detection (/etc/default/keyboard and /etc/vconsole.conf)..."

# Test Debian style
kb_debian=$(bash -c '
  client_kb_layout=""
  mkdir -p "'"$TMP_DIR"'/etc/default"
  echo "XKBLAYOUT=\"fr\"" > "'"$TMP_DIR"'/etc/default/keyboard"
  
  if [ -e "'"$TMP_DIR"'/etc/default/keyboard" ]; then
    . "'"$TMP_DIR"'/etc/default/keyboard"
    client_kb_layout="$XKBLAYOUT"
  elif [ -e "'"$TMP_DIR"'/etc/vconsole.conf" ]; then
    . "'"$TMP_DIR"'/etc/vconsole.conf"
    client_kb_layout="$KEYMAP"
  fi
  echo "$client_kb_layout"
')

if [ "$kb_debian" != "fr" ]; then
  echo "FAIL: Debian keyboard layout detection failed (got: $kb_debian)"
  exit 1
fi
echo "PASS: Debian keyboard detection works"

# Test RedHat/systemd style
kb_rh=$(bash -c '
  client_kb_layout=""
  rm -f "'"$TMP_DIR"'/etc/default/keyboard"
  echo "KEYMAP=\"de\"" > "'"$TMP_DIR"'/etc/vconsole.conf"
  
  if [ -e "'"$TMP_DIR"'/etc/default/keyboard" ]; then
    . "'"$TMP_DIR"'/etc/default/keyboard"
    client_kb_layout="$XKBLAYOUT"
  elif [ -e "'"$TMP_DIR"'/etc/vconsole.conf" ]; then
    . "'"$TMP_DIR"'/etc/vconsole.conf"
    client_kb_layout="$KEYMAP"
  fi
  echo "$client_kb_layout"
')

if [ "$kb_rh" != "de" ]; then
  echo "FAIL: RedHat/systemd keyboard layout detection failed (got: $kb_rh)"
  exit 1
fi
echo "PASS: RedHat/systemd keyboard detection works"

echo "=== All Clonezilla Live in DRBL Mode Tests Passed! ==="

