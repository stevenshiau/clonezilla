#!/bin/bash
# Test suite for verifying zstd decompression options in Clonezilla (Bug #448)
# Ensures that decompression commands for zstd do not include "-T0" or other thread options
# which cause "Warning: decompression does not support multithreading".

set -e

echo "=== Running Clonezilla zstd Decompression Options Tests ==="

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$SCRIPT_DIR"

TMP_DIR="$(mktemp -d /tmp/test-zstd-dc.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

# -------------------------------------------------------------
# Test 1: Verify conf/drbl-ocs.conf settings for zstd decompression
# -------------------------------------------------------------
echo "[Test 1] Verifying conf/drbl-ocs.conf variables for zstd..."

# Clear variables first
unset extra_zstd_opt extra_zstd_dc_opt extra_zstd_opt_onthefly extra_zstd_dc_opt_onthefly mcast_rawdev_unzip_std

# Source configuration
source conf/drbl-ocs.conf

if [ -n "$extra_zstd_dc_opt" ]; then
  echo "FAIL: extra_zstd_dc_opt should be empty, got '$extra_zstd_dc_opt'"
  exit 1
fi

if [ -n "$extra_zstd_dc_opt_onthefly" ]; then
  echo "FAIL: extra_zstd_dc_opt_onthefly should be empty, got '$extra_zstd_dc_opt_onthefly'"
  exit 1
fi

if [[ "$extra_zstd_opt" != *"-T0"* ]]; then
  echo "FAIL: extra_zstd_opt should still contain -T0 for compression, got '$extra_zstd_opt'"
  exit 1
fi

if [[ "$extra_zstd_opt_onthefly" != *"-T0"* ]]; then
  echo "FAIL: extra_zstd_opt_onthefly should still contain -T0 for compression, got '$extra_zstd_opt_onthefly'"
  exit 1
fi

if [[ "$mcast_rawdev_unzip_std" == *"-T"* ]]; then
  echo "FAIL: mcast_rawdev_unzip_std must not contain -T thread flags, got '$mcast_rawdev_unzip_std'"
  exit 1
fi

echo "  PASS: conf/drbl-ocs.conf decompression variables are free of -T flags."

# -------------------------------------------------------------
# Test 2: Test get_image_cat_zip_cmd for zstd format
# -------------------------------------------------------------
echo "[Test 2] Testing get_image_cat_zip_cmd with zst image filename..."

source scripts/sbin/ocs-functions

cat_prog=""
unzip_stdin_cmd=""
zip_stdin_cmd=""

get_image_cat_zip_cmd "sda1.ext4-ptcl-img.zst"

if [[ "$cat_prog" != *"zstd -dc"* ]] || [[ "$cat_prog" == *"-T"* ]]; then
  echo "FAIL: cat_prog expected to be 'zstd -dc' without -T, got '$cat_prog'"
  exit 1
fi

if [[ "$unzip_stdin_cmd" != *"zstd -dc"* ]] || [[ "$unzip_stdin_cmd" == *"-T"* ]]; then
  echo "FAIL: unzip_stdin_cmd expected to be 'zstd -dc' without -T, got '$unzip_stdin_cmd'"
  exit 1
fi

if [[ "$zip_stdin_cmd" != *"zstd -c -T0"* ]]; then
  echo "FAIL: zip_stdin_cmd expected to contain 'zstd -c -T0', got '$zip_stdin_cmd'"
  exit 1
fi

echo "  PASS: get_image_cat_zip_cmd sets 'zstd -dc' without -T flags."

# -------------------------------------------------------------
# Test 3: Test fallback get_image_cat_zip_cmd for Zstandard compressed data
# -------------------------------------------------------------
echo "[Test 3] Testing get_image_cat_zip_cmd with actual zstd file detection..."

test_data="$TMP_DIR/sample.txt"
echo "Clonezilla zstd decompression test" > "$test_data"
zstd -c "$test_data" > "$TMP_DIR/sample-img"

cat_prog=""
unzip_stdin_cmd=""
zip_stdin_cmd=""

get_image_cat_zip_cmd "$TMP_DIR/sample-img"

if [[ "$cat_prog" != *"zstd -dc"* ]] || [[ "$cat_prog" == *"-T"* ]]; then
  echo "FAIL: fallback cat_prog expected to be 'zstd -dc' without -T, got '$cat_prog'"
  exit 1
fi

if [[ "$unzip_stdin_cmd" != *"zstd -dc"* ]] || [[ "$unzip_stdin_cmd" == *"-T"* ]]; then
  echo "FAIL: fallback unzip_stdin_cmd expected to be 'zstd -dc' without -T, got '$unzip_stdin_cmd'"
  exit 1
fi

echo "  PASS: fallback file detection sets 'zstd -dc' without -T flags."

# -------------------------------------------------------------
# Test 4: Test set_onthefly_net_filter_program for zstd
# -------------------------------------------------------------
echo "[Test 4] Testing set_onthefly_net_filter_program..."

net_filter="zstd"
net_filter_comp=""
net_filter_decomp=""

set_onthefly_net_filter_program

if [[ "$net_filter_decomp" != *"zstd -dc"* ]] || [[ "$net_filter_decomp" == *"-T"* ]]; then
  echo "FAIL: net_filter_decomp expected to be 'zstd -dc' without -T, got '$net_filter_decomp'"
  exit 1
fi

if [[ "$net_filter_comp" != *"zstd -c -T0"* ]]; then
  echo "FAIL: net_filter_comp expected to contain 'zstd -c -T0', got '$net_filter_comp'"
  exit 1
fi

echo "  PASS: set_onthefly_net_filter_program sets 'zstd -dc' without -T flags."

# -------------------------------------------------------------
# Test 5: End-to-end decompression execution test (no stderr warnings)
# -------------------------------------------------------------
echo "[Test 5] Verifying no multithreading warnings during decompression..."

decomp_err="$TMP_DIR/decomp.err"
decomp_out="$TMP_DIR/decomp.out"

# Direct file argument (as used in ocs-chkimg and restore_part_by_partclone direct mode)
eval "$unzip_stdin_cmd \"$TMP_DIR/sample-img\" 2> \"$decomp_err\" > \"$decomp_out\""
if [ -s "$decomp_err" ]; then
  echo "FAIL: Decompression generated unexpected stderr output:"
  cat "$decomp_err"
  exit 1
fi

if ! cmp -s "$test_data" "$decomp_out"; then
  echo "FAIL: Decompressed data does not match original data"
  exit 1
fi

# Pipeline stdin (as used in cat mode)
eval "cat \"$TMP_DIR/sample-img\" | $unzip_stdin_cmd 2> \"$decomp_err\" > \"$decomp_out\""
if [ -s "$decomp_err" ]; then
  echo "FAIL: Pipeline decompression generated unexpected stderr output:"
  cat "$decomp_err"
  exit 1
fi

if ! cmp -s "$test_data" "$decomp_out"; then
  echo "FAIL: Pipeline decompressed data does not match original data"
  exit 1
fi

# Onthefly net filter
eval "cat \"$TMP_DIR/sample-img\" | $net_filter_decomp 2> \"$decomp_err\" > \"$decomp_out\""
if [ -s "$decomp_err" ]; then
  echo "FAIL: Net filter decompression generated unexpected stderr output:"
  cat "$decomp_err"
  exit 1
fi

if ! cmp -s "$test_data" "$decomp_out"; then
  echo "FAIL: Net filter decompressed data does not match original data"
  exit 1
fi

echo "  PASS: All zstd decompression commands executed cleanly with 0 bytes on stderr."

echo "=== All zstd Decompression Options Tests Passed Successfully! ==="
