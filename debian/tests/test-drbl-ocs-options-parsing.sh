#!/bin/bash
# Standalone test for drbl-ocs options parsing to verify new options are parsed and stored in OCS_OPT.

set -e

echo "=== Running drbl-ocs Options Parsing Tests ==="

# Mock dependencies
USAGE() {
  echo "USAGE called"
}
export -f USAGE

# We will extract the variables initialization and parsing loop from sbin/drbl-ocs
# The loop starts with OCS_OPT= and ends with done (marking the end of the while loop)
PARSER_CODE=$(sed -n '/^OCS_OPT=/,/^done/p' sbin/drbl-ocs)

if [ -z "$PARSER_CODE" ]; then
  echo "FAIL: Could not extract options parser from sbin/drbl-ocs"
  exit 1
fi

test_parse() {
  local args=("$@")
  # Initialize variables like drbl-ocs does
  local OCS_OPT=""
  local nfs_restart="no"
  local always_restore="no"
  local pxe_menu_default_mode=""
  local mcast_loop="1"
  local udp_sender_extra_opt=""
  local USE_NTFSCLONE="no"
  local FORCE_TO_USE_DD="no"
  local only_access_by_owner="yes"
  local create_part="yes"
  local restore_mbr="yes"
  local restore_prebuild_mbr="no"
  local rm_win_swap_hib="no"
  local chk_img_restoreable_mod_save="yes"
  local chk_img_restoreable_mod_restore="yes"
  local chk_img_restoreable_on_srv="yes"

  # Load/evaluate the parser code with arguments
  # Set positional parameters to our args
  set -- "${args[@]}"
  eval "$PARSER_CODE"

  echo "$OCS_OPT"
}

# Test 1: Test basic direct-io option (-edio and --enable-direct-io)
echo "Testing -edio..."
res=$(test_parse -edio)
if [[ "$res" != *"-edio"* ]]; then
  echo "FAIL: -edio not added to OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse --enable-direct-io)
if [[ "$res" != *"-edio"* ]]; then
  echo "FAIL: --enable-direct-io not mapped to -edio in OCS_OPT (got: $res)"
  exit 1
fi

# Test 2: Test save mtdblock and mmcblk options
echo "Testing mtdblock/mmcblk saving options..."
res=$(test_parse -smtd -smmcb)
if [[ "$res" != *"-smtd"* || "$res" != *"-smmcb"* ]]; then
  echo "FAIL: -smtd or -smmcb not added to OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse --save-mtdblock --save-mmcblk)
if [[ "$res" != *"-smtd"* || "$res" != *"-smmcb"* ]]; then
  echo "FAIL: --save-mtdblock or --save-mmcblk not mapped properly (got: $res)"
  exit 1
fi

# Test 3: Test restore mtdblock and mmcblk options
echo "Testing mtdblock/mmcblk restoring options..."
res=$(test_parse -rmtd -rmmcb)
if [[ "$res" != *"-rmtd"* || "$res" != *"-rmmcb"* ]]; then
  echo "FAIL: -rmtd or -rmmcb not added to OCS_OPT (got: $res)"
  exit 1
fi

# Test 4: Test ocs alias blkdev option
echo "Testing -uoab..."
res=$(test_parse -uoab)
if [[ "$res" != *"-uoab"* ]]; then
  echo "FAIL: -uoab not added to OCS_OPT (got: $res)"
  exit 1
fi

# Test 5: Test decrypt bitlocker option
echo "Testing -dblk..."
res=$(test_parse -dblk yes)
if [[ "$res" != *"-dblk yes"* ]]; then
  echo "FAIL: -dblk yes not added to OCS_OPT (got: $res)"
  exit 1
fi

# Test 6: Test reencrypt luks option
echo "Testing -reluks..."
res=$(test_parse -reluks)
if [[ "$res" != *"-reluks"* ]]; then
  echo "FAIL: -reluks not added to OCS_OPT (got: $res)"
  exit 1
fi

# Test 7: Test enable luks option
echo "Testing -luks..."
res=$(test_parse -luks yes)
if [[ "$res" != *"-luks yes"* ]]; then
  echo "FAIL: -luks yes not added to OCS_OPT (got: $res)"
  exit 1
fi

# Test 8: Test gocryptfs and ecryptfs options
echo "Testing gocryptfs/ecryptfs options..."
res=$(test_parse -goc -pe mypass -pfg mypassfile)
if [[ "$res" != *"-goc"* || "$res" != *"-pe mypass"* || "$res" != *"-pfg mypassfile"* ]]; then
  echo "FAIL: -goc, -pe, or -pfg not mapped properly (got: $res)"
  exit 1
fi

# Test 9: Test zxc compression options
echo "Testing -z10p and --zxcmt-compress options..."
res=$(test_parse -z10p)
if [[ "$res" != *"-z10p"* ]]; then
  echo "FAIL: -z10p not added to OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse --zxcmt-compress)
if [[ "$res" != *"-z10p"* ]]; then
  echo "FAIL: --zxcmt-compress not mapped to -z10p in OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse --smp-zxc-compress)
if [[ "$res" != *"-z10p"* ]]; then
  echo "FAIL: --smp-zxc-compress not mapped to -z10p in OCS_OPT (got: $res)"
  exit 1
fi

# Test 10: Test kanzi compression options
echo "Testing -z11p and --kanzimt-compress options..."
res=$(test_parse -z11p)
if [[ "$res" != *"-z11p"* ]]; then
  echo "FAIL: -z11p not added to OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse --kanzimt-compress)
if [[ "$res" != *"-z11p"* ]]; then
  echo "FAIL: --kanzimt-compress not mapped to -z11p in OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse --smp-kanzi-compress)
if [[ "$res" != *"-z11p"* ]]; then
  echo "FAIL: --smp-kanzi-compress not mapped to -z11p in OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse -z11)
if [[ "$res" != *"-z11"* ]]; then
  echo "FAIL: -z11 not added to OCS_OPT (got: $res)"
  exit 1
fi

# Test 8: Test source read-only protection options (-sro, --source-dev-armour, -nsro, --disable-source-dev-armour)
echo "Testing -sro, --source-dev-armour, -nsro, --disable-source-dev-armour options..."
res=$(test_parse -sro)
if [[ "$res" != *"--source-dev-armour"* ]]; then
  echo "FAIL: -sro not mapped to --source-dev-armour in OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse --source-read-only)
if [[ "$res" != *"--source-dev-armour"* ]]; then
  echo "FAIL: --source-read-only not mapped to --source-dev-armour in OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse --source-dev-armour)
if [[ "$res" != *"--source-dev-armour"* ]]; then
  echo "FAIL: --source-dev-armour not added to OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse -nsro)
if [[ "$res" != *"--disable-source-dev-armour"* ]]; then
  echo "FAIL: -nsro not mapped to --disable-source-dev-armour in OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse --no-source-read-only)
if [[ "$res" != *"--disable-source-dev-armour"* ]]; then
  echo "FAIL: --no-source-read-only not mapped to --disable-source-dev-armour in OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse --disable-source-dev-armour)
if [[ "$res" != *"--disable-source-dev-armour"* ]]; then
  echo "FAIL: --disable-source-dev-armour not added to OCS_OPT (got: $res)"
  exit 1
fi

# Test 9: Test -rvds (source), -rvdd (destination), and -irvdd/-irvd (skip destination)
echo "Testing -rvds, -rvdd, -irvdd options..."
res=$(test_parse -rvds)
if [[ "$res" != *"--rvds"* ]]; then
  echo "FAIL: -rvds not added to OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse -rvd)
if [[ "$res" != *"--rvds"* ]]; then
  echo "FAIL: -rvd legacy alias not mapped to --rvds in OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse -rvdd)
if [[ "$res" != *"--rvdd"* ]]; then
  echo "FAIL: -rvdd not added to OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse -irvdd)
if [[ "$res" != *"--irvdd"* ]]; then
  echo "FAIL: -irvdd not added to OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse -irvd)
if [[ "$res" != *"--irvdd"* ]]; then
  echo "FAIL: -irvd legacy alias not mapped to --irvdd in OCS_OPT (got: $res)"
  exit 1
fi

# Test 10: Test -noabo and --not-only-access-by-owner option
echo "Testing -noabo, --not-only-access-by-owner..."
res=$(test_parse -noabo)
if [[ "$res" != *"-noabo"* ]]; then
  echo "FAIL: -noabo not added to OCS_OPT (got: $res)"
  exit 1
fi

res=$(test_parse --not-only-access-by-owner)
if [[ "$res" != *"-noabo"* ]]; then
  echo "FAIL: --not-only-access-by-owner not added to OCS_OPT (got: $res)"
  exit 1
fi

# Test 11: Verify -rvds and -irvdd are present in drbl-functions checklist menus
echo "Testing presence of -rvds and -irvdd in drbl-functions checklist menus..."
DRBL_FUNC_PATH="/root/drbl/scripts/sbin/drbl-functions"
[ ! -f "$DRBL_FUNC_PATH" ] && DRBL_FUNC_PATH="${DRBL_SCRIPT_PATH:-/usr/share/drbl}/sbin/drbl-functions"

if ! grep -qE '"-rvds[[:space:]]+"' "$DRBL_FUNC_PATH"; then
  echo "FAIL: -rvds option missing from checklist in $DRBL_FUNC_PATH!"
  exit 1
fi

if ! grep -qE '"-irvdd"' "$DRBL_FUNC_PATH"; then
  echo "FAIL: -irvdd option missing from checklist in $DRBL_FUNC_PATH!"
  exit 1
fi

# Test 12: Verify -uau, -ufsu, -ulvmu, -umdu, and -zrg are parsed by drbl-ocs and present in drbl-functions
echo "Testing -uau, -ufsu, -ulvmu, -umdu, -zrg in drbl-ocs and drbl-functions..."
res=$(test_parse -uau -ufsu -ulvmu -umdu -zrg)
for opt in "-uau" "-ufsu" "-ulvmu" "-umdu" "-zrg"; do
  if [[ "$res" != *"$opt"* ]]; then
    echo "FAIL: $opt not added to OCS_OPT (got: $res)"
    exit 1
  fi
  if ! grep -qE "\"$opt\"" "$DRBL_FUNC_PATH"; then
    echo "FAIL: $opt option missing from checklist in $DRBL_FUNC_PATH!"
    exit 1
  fi
done

echo "PASS: All options parsed and verified successfully!"
exit 0
