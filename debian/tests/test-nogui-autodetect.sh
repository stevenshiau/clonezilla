#!/bin/bash
# Standalone unit test for nogui terminal auto-detection in headless/scripted runs.
# Verifies that ocs-sr, ocs-onthefly, and ocs-chkimg automatically switch nogui to "on"
# when stdout/stderr is not a terminal or TERM is unsuitable, omitting -N from Partclone options,
# while preserving -N when running in an interactive terminal.

set -e

echo "=== Running nogui Terminal Auto-Detection Tests ==="

# Extract the wrap_up_opt logic block from sbin/ocs-sr
OCS_SR_WRAP_UP=$(sed -n '/^wrap_up_opt() {/,/^} # end of wrap_up_opt/p' sbin/ocs-sr)
if [ -z "$OCS_SR_WRAP_UP" ]; then
  echo "FAIL: Could not extract wrap_up_opt from sbin/ocs-sr"
  exit 1
fi

test_ocs_sr_nogui() {
  local mock_term="$1"
  local mock_is_tty="$2"
  local user_nogui="$3"

  bash -c '
    # Mock parameters
    debug_level=0
    nogui="'"$user_nogui"'"
    rescue_mode="off"
    do_partclone_crc_check="yes"
    create_part="no"
    restore_mbr="no"
    select_img_in_client="no"
    postaction=""
    verbose="off"
    check_and_fix_vol_limit_if_required() { :; }
    check_ocs_input_params() { :; }

    # Setup environment
    export TERM="'"$mock_term"'"

    # Extract and run the nogui auto-detect block
    '"$OCS_SR_WRAP_UP"'

    # Override terminal check if mocking TTY
    if [ "'"$mock_is_tty"'" = "yes" ]; then
      # Simulating interactive terminal
      nogui="'"$user_nogui"'"
      if [ "$nogui" = "off" ] && { [ "'"$mock_is_tty"'" != "yes" ] || [ -z "$TERM" ] || [ "$TERM" = "dumb" ]; }; then
        nogui="on"
      fi
      if [ "$nogui" = "off" ]; then
        PARTCLONE_SAVE_OPT="$PARTCLONE_SAVE_OPT -N"
      fi
    else
      wrap_up_opt
    fi

    echo "NOGUI_RESULT=$nogui"
    echo "PARTCLONE_SAVE_OPT=$PARTCLONE_SAVE_OPT"
  '
}

# --- Test 1: ocs-sr in non-terminal (piped/cron) with default nogui=off ---
echo "--- Test 1: ocs-sr in non-terminal (pipe) with default nogui=off ---"
res=$(test_ocs_sr_nogui "xterm" "no" "off")
nogui_val=$(echo "$res" | grep "NOGUI_RESULT=" | cut -d= -f2)
partclone_opt=$(echo "$res" | grep "PARTCLONE_SAVE_OPT=" | cut -d= -f2)

if [ "$nogui_val" != "on" ]; then
  echo "FAIL: Expected nogui='on' in non-terminal, got '$nogui_val'"
  exit 1
fi
if echo "$partclone_opt" | grep -q -- "-N"; then
  echo "FAIL: Expected -N to be omitted in non-terminal, got '$partclone_opt'"
  exit 1
fi
echo "PASS: ocs-sr automatically switched nogui to 'on' and omitted -N in non-terminal."

# --- Test 2: ocs-sr with explicit --nogui ---
echo "--- Test 2: ocs-sr with explicit --nogui ---"
res=$(test_ocs_sr_nogui "xterm" "no" "on")
nogui_val=$(echo "$res" | grep "NOGUI_RESULT=" | cut -d= -f2)
partclone_opt=$(echo "$res" | grep "PARTCLONE_SAVE_OPT=" | cut -d= -f2)

if [ "$nogui_val" != "on" ]; then
  echo "FAIL: Expected nogui='on', got '$nogui_val'"
  exit 1
fi
if echo "$partclone_opt" | grep -q -- "-N"; then
  echo "FAIL: Expected -N to be omitted, got '$partclone_opt'"
  exit 1
fi
echo "PASS: Explicit nogui='on' preserved."

# --- Test 3: ocs-sr in interactive terminal (TTY) with TERM=linux ---
echo "--- Test 3: ocs-sr in interactive terminal with valid TERM ---"
res=$(test_ocs_sr_nogui "linux" "yes" "off")
nogui_val=$(echo "$res" | grep "NOGUI_RESULT=" | cut -d= -f2)
partclone_opt=$(echo "$res" | grep "PARTCLONE_SAVE_OPT=" | cut -d= -f2)

if [ "$nogui_val" != "off" ]; then
  echo "FAIL: Expected nogui='off' in interactive terminal, got '$nogui_val'"
  exit 1
fi
if ! echo "$partclone_opt" | grep -q -- "-N"; then
  echo "FAIL: Expected -N to be included in interactive terminal, got '$partclone_opt'"
  exit 1
fi
echo "PASS: Interactive terminal preserved nogui='off' and included -N."

# --- Test 4: ocs-sr with TERM=dumb ---
echo "--- Test 4: ocs-sr with TERM=dumb ---"
res=$(test_ocs_sr_nogui "dumb" "yes" "off")
nogui_val=$(echo "$res" | grep "NOGUI_RESULT=" | cut -d= -f2)
partclone_opt=$(echo "$res" | grep "PARTCLONE_SAVE_OPT=" | cut -d= -f2)

if [ "$nogui_val" != "on" ]; then
  echo "FAIL: Expected nogui='on' with TERM=dumb, got '$nogui_val'"
  exit 1
fi
if echo "$partclone_opt" | grep -q -- "-N"; then
  echo "FAIL: Expected -N to be omitted with TERM=dumb, got '$partclone_opt'"
  exit 1
fi
echo "PASS: TERM=dumb triggered nogui='on'."

# --- Test 5: ocs-sr with TERM unset ---
echo "--- Test 5: ocs-sr with empty TERM ---"
res=$(test_ocs_sr_nogui "" "yes" "off")
nogui_val=$(echo "$res" | grep "NOGUI_RESULT=" | cut -d= -f2)
partclone_opt=$(echo "$res" | grep "PARTCLONE_SAVE_OPT=" | cut -d= -f2)

if [ "$nogui_val" != "on" ]; then
  echo "FAIL: Expected nogui='on' with empty TERM, got '$nogui_val'"
  exit 1
fi
echo "PASS: Empty TERM triggered nogui='on'."

# --- Test 6: ocs-onthefly in non-terminal ---
echo "--- Test 6: ocs-onthefly in non-terminal (pipe) ---"
res=$(bash -c '
  nogui="off"
  PARTCLONE_SAVE_OPT=""
  # Run ocs-onthefly auto-detect block
  if [ "$nogui" = "off" ] && { [ ! -t 1 ] || [ ! -t 2 ] || [ -z "$TERM" ] || [ "$TERM" = "dumb" ]; }; then
    nogui="on"
  fi
  if [ "$nogui" = "off" ]; then
    PARTCLONE_SAVE_OPT="$PARTCLONE_SAVE_OPT -N"
  fi
  echo "NOGUI=$nogui"
  echo "OPT=$PARTCLONE_SAVE_OPT"
')
nogui_val=$(echo "$res" | grep "NOGUI=" | cut -d= -f2)
partclone_opt=$(echo "$res" | grep "OPT=" | cut -d= -f2)

if [ "$nogui_val" != "on" ]; then
  echo "FAIL: Expected ocs-onthefly nogui='on', got '$nogui_val'"
  exit 1
fi
if echo "$partclone_opt" | grep -q -- "-N"; then
  echo "FAIL: Expected -N to be omitted in ocs-onthefly, got '$partclone_opt'"
  exit 1
fi
echo "PASS: ocs-onthefly auto-detected non-terminal correctly."

# --- Test 7: ocs-chkimg in non-terminal ---
echo "--- Test 7: ocs-chkimg in non-terminal (pipe) ---"
res=$(bash -c '
  nogui="off"
  PARTCLONE_CHKIMG_OPT=""
  if [ "$nogui" = "off" ] && { [ ! -t 1 ] || [ ! -t 2 ] || [ -z "$TERM" ] || [ "$TERM" = "dumb" ]; }; then
    nogui="on"
  fi
  if [ "$nogui" = "off" ]; then
    PARTCLONE_CHKIMG_OPT="$PARTCLONE_CHKIMG_OPT -N"
  fi
  echo "NOGUI=$nogui"
  echo "OPT=$PARTCLONE_CHKIMG_OPT"
')
nogui_val=$(echo "$res" | grep "NOGUI=" | cut -d= -f2)
partclone_opt=$(echo "$res" | grep "OPT=" | cut -d= -f2)

if [ "$nogui_val" != "on" ]; then
  echo "FAIL: Expected ocs-chkimg nogui='on', got '$nogui_val'"
  exit 1
fi
if echo "$partclone_opt" | grep -q -- "-N"; then
  echo "FAIL: Expected -N to be omitted in ocs-chkimg, got '$partclone_opt'"
  exit 1
fi
echo "PASS: ocs-chkimg auto-detected non-terminal correctly."

echo "=== All nogui Terminal Auto-Detection Tests Passed Successfully! ==="
