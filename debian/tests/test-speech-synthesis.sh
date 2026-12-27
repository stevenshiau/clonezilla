#!/bin/bash

# Standalone unit tests for S08speakup speech synthesis initialization,
# sound card detection, priority ranking, and interactive selection.

set -e

echo "=== Running Clonezilla Speech Synthesis Tests ==="

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

MOCK_BIN_DIR="$TMP_DIR/bin"
mkdir -p "$MOCK_BIN_DIR"
export PATH="$MOCK_BIN_DIR:$PATH"

# Create mock log and system calls
MOCK_LOG="$TMP_DIR/mock.log"
: > "$MOCK_LOG"

# Mock modprobe
cat > "$MOCK_BIN_DIR/modprobe" <<EOF
#!/bin/bash
echo "modprobe \$*" >> "$MOCK_LOG"
EOF
chmod +x "$MOCK_BIN_DIR/modprobe"

# Mock systemctl
cat > "$MOCK_BIN_DIR/systemctl" <<EOF
#!/bin/bash
echo "systemctl \$*" >> "$MOCK_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN_DIR/systemctl"

# Mock chvt
cat > "$MOCK_BIN_DIR/chvt" <<EOF
#!/bin/bash
echo "chvt \$*" >> "$MOCK_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN_DIR/chvt"

# Mock alsactl
cat > "$MOCK_BIN_DIR/alsactl" <<EOF
#!/bin/bash
echo "alsactl \$*" >> "$MOCK_LOG"
exit 0
EOF
chmod +x "$MOCK_BIN_DIR/alsactl"

# Test environment settings
export OCS_SPEECH_TEST_MODE="1"
export OCS_SPEECH_LOG_FILE="$TMP_DIR/espeakup-test.log"
export ESPEAKUP_DEFAULT_CONF="$TMP_DIR/espeakup.conf"
export SYSTEMD_DROPIN_DIR_OVERRIDE="1"
export SYSTEMD_DROPIN_DIR="$TMP_DIR/systemd-dropin"
MOCK_CMDLINE="$TMP_DIR/cmdline"
export PROC_CMDLINE_FILE="$MOCK_CMDLINE"
MOCK_SYS_SOUND="$TMP_DIR/sys_sound"
export SOUND_SYS_FS="$MOCK_SYS_SOUND"
MOCK_ASOUND_PCM="$TMP_DIR/asound_pcm"
export ASOUND_PCM_FILE="$MOCK_ASOUND_PCM"

SCRIPT="./setup/files/ocs/ocs-live.d/S08speakup"

# ====================================================================
# Test 1: No speech synthesis parameter in cmdline
# ====================================================================
echo "Test 1: Normal boot without speakup.synth..."
echo "BOOT_IMAGE=/live/vmlinuz boot=live union=overlay" > "$MOCK_CMDLINE"
: > "$MOCK_LOG"
rm -f "$ESPEAKUP_DEFAULT_CONF"

bash "$SCRIPT"

if grep -q "speakup" "$MOCK_LOG"; then
  echo "FAIL: modprobe or systemctl should not have been called when speakup.synth is absent!"
  exit 1
fi
echo "PASS: S08speakup gracefully exits when speech synthesis is not requested."

# ====================================================================
# Test 2: Hardware synthesizer parameter (e.g. speakup.synth=dectlk)
# ====================================================================
echo "Test 2: Hardware synthesizer (speakup.synth=dectlk)..."
echo "BOOT_IMAGE=/live/vmlinuz boot=live speakup.synth=dectlk" > "$MOCK_CMDLINE"
: > "$MOCK_LOG"
rm -f "$ESPEAKUP_DEFAULT_CONF"

bash "$SCRIPT"

if ! grep -q "modprobe speakup_dectlk" "$MOCK_LOG"; then
  echo "FAIL: Expected modprobe speakup_dectlk to be called!"
  exit 1
fi
if grep -q "systemctl" "$MOCK_LOG"; then
  echo "FAIL: systemctl should not be called for hardware synthesizers!"
  exit 1
fi
echo "PASS: Hardware synthesizer loads kernel module without starting espeakup."

# ====================================================================
# Test 3: Software speech synthesis (speakup.synth=soft), Single card
# ====================================================================
echo "Test 3: Single audio card (laptop / VM scenario)..."
echo "BOOT_IMAGE=/live/vmlinuz boot=live speakup.synth=soft" > "$MOCK_CMDLINE"
: > "$MOCK_LOG"
rm -rf "$MOCK_SYS_SOUND"
mkdir -p "$MOCK_SYS_SOUND/card0"
echo "PCH" > "$MOCK_SYS_SOUND/card0/id"

cat > "$MOCK_ASOUND_PCM" <<EOF
00-00: ALC892 Analog : ALC892 Analog : playback 1 : capture 1
EOF

LANG=C bash "$SCRIPT"

if ! grep -q "modprobe speakup_soft" "$MOCK_LOG"; then
  echo "FAIL: modprobe speakup_soft not called!"
  exit 1
fi

if ! grep -q 'ALSA_CARD="PCH"' "$ESPEAKUP_DEFAULT_CONF"; then
  echo "FAIL: ALSA_CARD=\"PCH\" not found in $ESPEAKUP_DEFAULT_CONF!"
  cat "$ESPEAKUP_DEFAULT_CONF"
  exit 1
fi

if ! grep -q 'default_voice="en"' "$ESPEAKUP_DEFAULT_CONF"; then
  echo "FAIL: default_voice=\"en\" not found in $ESPEAKUP_DEFAULT_CONF!"
  cat "$ESPEAKUP_DEFAULT_CONF"
  exit 1
fi

if [ ! -f "$SYSTEMD_DROPIN_DIR/90-clonezilla-audio.conf" ]; then
  echo "FAIL: systemd drop-in not created!"
  exit 1
fi

if ! grep -q -- "--alsa-volume" "$SYSTEMD_DROPIN_DIR/90-clonezilla-audio.conf"; then
  echo "FAIL: --alsa-volume missing from systemd drop-in!"
  exit 1
fi
echo "PASS: Single card automatically selected and configured with ALSA_CARD and --alsa-volume."

# ====================================================================
# Test 4: Multiple cards: Card 0 = HDMI, Card 1 = Analog (AMD APU desktop)
# User confirms Candidate 1 (Analog) by pressing Enter
# ====================================================================
echo "Test 4: Multi-card priority ranking (HDMI card 0 vs Analog card 1)..."
echo "BOOT_IMAGE=/live/vmlinuz boot=live speakup.synth=soft" > "$MOCK_CMDLINE"
: > "$MOCK_LOG"
rm -rf "$MOCK_SYS_SOUND"
mkdir -p "$MOCK_SYS_SOUND/card0" "$MOCK_SYS_SOUND/card1"
echo "HDA_ATI_HDMI" > "$MOCK_SYS_SOUND/card0/id"
echo "HD_Audio_Generic" > "$MOCK_SYS_SOUND/card1/id"

cat > "$MOCK_ASOUND_PCM" <<EOF
00-03: HDMI 0 : HDMI 0 : playback 1
01-00: ALC897 Analog : ALC897 Analog : playback 1 : capture 1
EOF

# Simulate user pressing Enter on the first card prompted (Analog)
export OCS_SPEECH_PROMPT_TIMEOUT="2"
echo "" | LANG=C bash "$SCRIPT"

if ! grep -q 'ALSA_CARD="HD_Audio_Generic"' "$ESPEAKUP_DEFAULT_CONF"; then
  echo "FAIL: Expected Analog card (HD_Audio_Generic) to be prioritized and selected!"
  cat "$ESPEAKUP_DEFAULT_CONF"
  exit 1
fi
echo "PASS: Analog audio prioritized ahead of HDMI, and interactive confirmation selected it."

# ====================================================================
# Test 5: Multiple cards: Fallback when no user input (timeout)
# ====================================================================
echo "Test 5: Unattended multi-card boot (fallback to top-ranked Analog card)..."
echo "BOOT_IMAGE=/live/vmlinuz boot=live speakup.synth=soft" > "$MOCK_CMDLINE"
: > "$MOCK_LOG"
rm -rf "$MOCK_SYS_SOUND"
mkdir -p "$MOCK_SYS_SOUND/card0" "$MOCK_SYS_SOUND/card1"
echo "HDA_ATI_HDMI" > "$MOCK_SYS_SOUND/card0/id"
echo "HD_Audio_Generic" > "$MOCK_SYS_SOUND/card1/id"

cat > "$MOCK_ASOUND_PCM" <<EOF
00-03: HDMI 0 : HDMI 0 : playback 1
01-00: ALC897 Analog : ALC897 Analog : playback 1 : capture 1
EOF

# Use empty input with instant EOF so read -t fails
export OCS_SPEECH_PROMPT_TIMEOUT="0.1"
bash "$SCRIPT" </dev/null

if ! grep -q 'ALSA_CARD="HD_Audio_Generic"' "$ESPEAKUP_DEFAULT_CONF"; then
  echo "FAIL: Fallback should have chosen preferred Analog card HD_Audio_Generic, got:"
  cat "$ESPEAKUP_DEFAULT_CONF"
  exit 1
fi
echo "PASS: Unattended boot gracefully fell back to Rank 0 Analog card instead of silent HDMI."

# ====================================================================
# Test 6: Non-playback cards are filtered out
# ====================================================================
echo "Test 6: Filter out non-playback audio devices (e.g. capture-only mic)..."
echo "BOOT_IMAGE=/live/vmlinuz boot=live speakup.synth=soft" > "$MOCK_CMDLINE"
: > "$MOCK_LOG"
rm -rf "$MOCK_SYS_SOUND"
mkdir -p "$MOCK_SYS_SOUND/card0" "$MOCK_SYS_SOUND/card1"
echo "USBMic" > "$MOCK_SYS_SOUND/card0/id"
echo "RealtekAudio" > "$MOCK_SYS_SOUND/card1/id"

cat > "$MOCK_ASOUND_PCM" <<EOF
00-00: USB Mic : USB Mic : capture 1
01-00: Realtek Analog : Realtek Analog : playback 1 : capture 1
EOF

LANG=C bash "$SCRIPT"

if ! grep -q 'ALSA_CARD="RealtekAudio"' "$ESPEAKUP_DEFAULT_CONF"; then
  echo "FAIL: Expected RealtekAudio to be chosen as the only playback-capable card!"
  cat "$ESPEAKUP_DEFAULT_CONF"
  exit 1
fi
echo "PASS: Non-playback cards correctly excluded."

# ====================================================================
# Test 7: Locale and voice selection
# ====================================================================
echo "Test 7: Locale language voice selection..."
echo "BOOT_IMAGE=/live/vmlinuz boot=live speakup.synth=soft" > "$MOCK_CMDLINE"
rm -rf "$MOCK_SYS_SOUND"
mkdir -p "$MOCK_SYS_SOUND/card0"
echo "PCH" > "$MOCK_SYS_SOUND/card0/id"
cat > "$MOCK_ASOUND_PCM" <<EOF
00-00: ALC892 Analog : ALC892 Analog : playback 1 : capture 1
EOF

LANG=hr_HR.UTF-8 bash "$SCRIPT"

if ! grep -q 'default_voice="hr"' "$ESPEAKUP_DEFAULT_CONF"; then
  echo "FAIL: Expected default_voice=\"hr\", got:"
  cat "$ESPEAKUP_DEFAULT_CONF"
  exit 1
fi
echo "PASS: Locale language code correctly configured into default_voice."

echo "=== All Speech Synthesis Tests Passed Successfully! ==="
