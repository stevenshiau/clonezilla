#!/bin/bash
# Standalone unit test for EFI System Partition (ESP) detection and NVRAM update skipping.
# Verifies that is_efi_system_partition_existing_on_disk accurately identifies whether a disk
# or image contains an ESP (C12A7328-F81F-11D2-BA4B-00A0C93EC93B / EF00 / esp flag),
# ensuring update-efi-nvram-boot-entry is only called for boot disks with an ESP,
# while data disks (e.g. ZFS mirrors, secondary RAID members) output an informational skip message.

set -e

echo "=== Running ESP Detection & NVRAM Update Skip Tests ==="

TMP_DIR="$(mktemp -d /tmp/test-esp-detect.XXXXXX)"
export OCS_LOGFILE="$TMP_DIR/ocs.log"
touch "$OCS_LOGFILE"

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# Mock helper functions
to_filename() {
  echo "$1" | sed -e 's|/|-|g'
}
export -f to_filename

is_gpt_partitition_table_disk() {
  return 0
}
export -f is_gpt_partitition_table_disk

# Extract is_efi_system_partition_existing_on_disk from scripts/sbin/ocs-functions
ESP_FUNC_CODE=$(sed -n '/^is_efi_system_partition_existing_on_disk() {/,/^} # end of is_efi_system_partition_existing_on_disk/p' scripts/sbin/ocs-functions)
if [ -z "$ESP_FUNC_CODE" ]; then
  echo "FAIL: Could not extract is_efi_system_partition_existing_on_disk from scripts/sbin/ocs-functions"
  exit 1
fi
eval "$ESP_FUNC_CODE"

# --- Test 1: Image metadata with ESP partition (sfdisk format) ---
echo "--- Test 1: Image with ESP (type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B in pt.sf) ---"
IMG_ESP="$TMP_DIR/img-with-esp"
mkdir -p "$IMG_ESP"
cat << "EOF" > "$IMG_ESP/nvme0n1-pt.sf"
label: gpt
label-id: 32C9A88F-10DA-4FDE-AD29-0C74501C2CD7
/dev/nvme0n1p1 : start= 2048, size= 1048576, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, uuid=80108344-53B4-4F8E-ADC1-0C21075D86D7
/dev/nvme0n1p2 : start= 1050624, size= 20971520, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, uuid=E2F1B2C3-D4E5-6F7A-8B9C-0D1E2F3A4B5C
EOF

if is_efi_system_partition_existing_on_disk "nvme0n1" "$IMG_ESP"; then
  echo "PASS: ESP successfully detected from pt.sf metadata."
else
  echo "FAIL: Expected ESP detection to succeed for nvme0n1."
  exit 1
fi

# --- Test 2: Image metadata without ESP (data/RAID/ZFS disk) ---
echo "--- Test 2: Image without ESP (secondary RAID/ZFS member in pt.sf) ---"
IMG_NO_ESP="$TMP_DIR/img-without-esp"
mkdir -p "$IMG_NO_ESP"
cat << "EOF" > "$IMG_NO_ESP/nvme0n3-pt.sf"
label: gpt
label-id: 7B5C3D1E-2F4A-5B6C-7D8E-9F0A1B2C3D4E
/dev/nvme0n3p1 : start= 2048, size= 41943040, type=A19D880F-05FC-4D3B-A006-743F0F84911E, uuid=1A2B3C4D-5E6F-7A8B-9C0D-1E2F3A4B5C6D
/dev/nvme0n3p2 : start= 41945088, size= 41943040, type=A19D880F-05FC-4D3B-A006-743F0F84911E, uuid=2B3C4D5E-6F7A-8B9C-0D1E-2F3A4B5C6D7E
EOF

if is_efi_system_partition_existing_on_disk "nvme0n3" "$IMG_NO_ESP"; then
  echo "FAIL: Expected nvme0n3 (no ESP) to return failure, but detected ESP."
  exit 1
else
  echo "PASS: Non-ESP data disk correctly reported as having no ESP."
fi

# --- Test 3: Image metadata with ESP in parted format (pt.parted) ---
echo "--- Test 3: Image with ESP in pt.parted (esp flag) ---"
IMG_PARTED="$TMP_DIR/img-parted-esp"
mkdir -p "$IMG_PARTED"
cat << "EOF" > "$IMG_PARTED/sda-pt.parted"
Model: ATA VBOX HARDDISK (scsi)
Disk /dev/sda: 64.4GB
Sector size (logical/physical): 512B/512B
Partition Table: gpt
Disk Flags: 

Number  Start   End     Size    File system  Name                  Flags
 1      1049kB  538MB   537MB   fat32        EFI System Partition  boot, esp
 2      538MB   64.4GB  63.9GB  ext4
EOF

if is_efi_system_partition_existing_on_disk "/dev/sda" "$IMG_PARTED"; then
  echo "PASS: ESP successfully detected from pt.parted metadata."
else
  echo "FAIL: Expected ESP detection to succeed for sda via pt.parted."
  exit 1
fi

# --- Test 4: Simulated task_restoreparts NVRAM loop skipping for non-ESP disk ---
echo "--- Test 4: NVRAM loop skipping for data disk without ESP ---"
out=$(bash -c '
  '"$ESP_FUNC_CODE"'
  to_filename() { echo "$1" | sed -e "s|/|-|g"; }
  is_gpt_partitition_table_disk() { return 0; }
  
  target_hd="nvme0n1 nvme0n3"
  target_dir_fullpath="'"$TMP_DIR"'/mock_restore"
  mkdir -p "$target_dir_fullpath"
  
  # Disk 1: has ESP
  cat << "EOF" > "$target_dir_fullpath/nvme0n1-pt.sf"
/dev/nvme0n1p1 : start= 2048, size= 1048576, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
EOF
  # Disk 2: no ESP
  cat << "EOF" > "$target_dir_fullpath/nvme0n3-pt.sf"
/dev/nvme0n3p1 : start= 2048, size= 20971520, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4
EOF

  update-efi-nvram-boot-entry() {
    echo "CALL: update-efi-nvram-boot-entry $*"
  }
  export -f update-efi-nvram-boot-entry

  update_efi_nvram="yes"
  OCS_LOGFILE="/dev/null"

  # Simulate the exact loop from task_restoreparts
  for ihd in $target_hd; do
    if [[ "$ihd" =~ ^md[0-9]+ ]]; then
      continue
    fi
    if is_gpt_partitition_table_disk /dev/$ihd; then
      if ! is_efi_system_partition_existing_on_disk "/dev/$ihd" "$target_dir_fullpath"; then
        echo "No EFI system partition found on /dev/$ihd; skipping NVRAM update."
        continue
      fi
      update-efi-nvram-boot-entry -r "$target_dir_fullpath/efi-nvram.dat" /dev/$ihd
    fi
  done
')

if ! echo "$out" | grep -q "CALL: update-efi-nvram-boot-entry .* /dev/nvme0n1"; then
  echo "FAIL: Expected nvme0n1 (with ESP) to execute update-efi-nvram-boot-entry. Got: $out"
  exit 1
fi

if echo "$out" | grep -q "CALL: update-efi-nvram-boot-entry .* /dev/nvme0n3"; then
  echo "FAIL: Expected nvme0n3 (no ESP) to NOT execute update-efi-nvram-boot-entry. Got: $out"
  exit 1
fi

if ! echo "$out" | grep -q "No EFI system partition found on /dev/nvme0n3; skipping NVRAM update."; then
  echo "FAIL: Expected informational skip message for nvme0n3. Got: $out"
  exit 1
fi

echo "PASS: Boot disk with ESP updated NVRAM, and data disk without ESP skipped cleanly with informative message."

echo "=== All ESP Detection & NVRAM Update Skip Tests Passed Successfully! ==="
