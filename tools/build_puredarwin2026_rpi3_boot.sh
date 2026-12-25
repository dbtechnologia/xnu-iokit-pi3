#!/usr/bin/env bash
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: NOASSERTION
# Opt-in PureDarwin 2026 BCM2837 boot staging build; legacy XNU-7195 stays intact.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
PD_REPO_URL="${PD_REPO_URL:-https://github.com/dbtechnologia/PureDarwinXmas2026.git}"
PD_REF="${PD_REF:-gpt/raspberrypi-bcm2837}"
PD_RELEASE="2026.12.1"
UBOOT_REPO_URL="${UBOOT_REPO_URL:-https://github.com/anurodhp/u-boot.git}"
UBOOT_REF="${UBOOT_REF:-master}"
UBOOT_DTB="${UBOOT_DTB:-bcm2837-rpi-3-b-plus}"
PD_SRC="${PD_SRC:-$ROOT/third_party/PureDarwinXmas2026}"
UBOOT_SRC="${UBOOT_SRC:-$ROOT/third_party/u-boot}"
OUT_DIR="${OUT_DIR:-$ROOT/build/puredarwin-2026-rpi3-boot}"
BOOT_ARGS="${PUREDARWIN_BOOT_ARGS:-cpus=4 wifi=1 -v}"
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"

for tool in git nix python3 make strings sgdisk sfdisk mcopy mdir; do
    command -v "$tool" >/dev/null 2>&1 || { echo "error: required tool '$tool' is not installed" >&2; exit 1; }
done
"${CROSS_COMPILE}gcc" --version >/dev/null 2>&1 || {
    echo "error: ${CROSS_COMPILE}gcc is required to build Raspberry Pi U-Boot" >&2
    exit 1
}

mkdir -p "$(dirname "$PD_SRC")" "$(dirname "$UBOOT_SRC")" "$OUT_DIR"
# Clear only artifacts owned by this staging script. Never touch the legacy
# sdcard directory or any existing disk image.
rm -rf "$OUT_DIR/puredarwin" "$OUT_DIR/u-boot-build"
rm -f "$OUT_DIR/u-boot.bin" "$OUT_DIR/README.txt" "$OUT_DIR/config.txt" "$OUT_DIR/puredarwin-rpi3.img" \
    "$OUT_DIR/bootcode.bin" "$OUT_DIR/start.elf" "$OUT_DIR/fixup.dat"
if [ ! -d "$PD_SRC/.git" ]; then
    echo "+ cloning PureDarwin 2026 at $PD_REF (including submodules)"
    git clone --recurse-submodules --branch "$PD_REF" "$PD_REPO_URL" "$PD_SRC"
else
    current="$(git -C "$PD_SRC" branch --show-current)"
    [ "$current" = "$PD_REF" ] || { echo "error: $PD_SRC is on '$current', expected '$PD_REF'" >&2; exit 1; }
    [ -z "$(git -C "$PD_SRC" status --porcelain)" ] || { echo "error: PureDarwin checkout has uncommitted changes: $PD_SRC" >&2; exit 1; }
    git -C "$PD_SRC" submodule update --init --recursive
fi

[ -f "$PD_SRC/nix/version.nix" ] && grep -Fq "release = \"$PD_RELEASE\";" "$PD_SRC/nix/version.nix" || {
    echo "error: expected PureDarwin release $PD_RELEASE in $PD_SRC/nix/version.nix" >&2; exit 1;
}

if [ ! -d "$UBOOT_SRC/.git" ]; then
    echo "+ cloning Raspberry Pi U-Boot fork at $UBOOT_REF"
    git clone --branch "$UBOOT_REF" "$UBOOT_REPO_URL" "$UBOOT_SRC"
else
    current="$(git -C "$UBOOT_SRC" branch --show-current)"
    [ "$current" = "$UBOOT_REF" ] || { echo "error: U-Boot checkout is on an unexpected branch" >&2; exit 1; }
    [ -z "$(git -C "$UBOOT_SRC" status --porcelain)" ] || { echo "error: U-Boot checkout has uncommitted changes: $UBOOT_SRC" >&2; exit 1; }
fi

[ -f "$UBOOT_SRC/configs/rpi_arm64_defconfig" ] || { echo "error: U-Boot lacks configs/rpi_arm64_defconfig" >&2; exit 1; }
[ -f "$UBOOT_SRC/arch/arm/dts/$UBOOT_DTB.dts" ] || { echo "error: U-Boot lacks arch/arm/dts/$UBOOT_DTB.dts" >&2; exit 1; }

SYSTEM="${NIX_SYSTEM:-$(nix eval --impure --raw --expr builtins.currentSystem)}"
case "$SYSTEM" in
    x86_64-linux|x86_64-darwin|aarch64-linux|aarch64-darwin) ;;
    *) echo "error: unsupported Nix host system: $SYSTEM" >&2; exit 1 ;;
esac

echo "+ building complete PureDarwin BCM2837 disk image"
IMAGE_OUT="$(nix build --no-link --print-out-paths "$PD_SRC#image-arm64-bcm2837")"
IMAGE_SOURCE="$IMAGE_OUT/puredarwin-rpi3.img"
[ -s "$IMAGE_SOURCE" ] || { echo "error: expected full disk image missing: $IMAGE_SOURCE" >&2; exit 1; }
IMAGE="$OUT_DIR/puredarwin-rpi3.img"
cp "$IMAGE_SOURCE" "$IMAGE"

# The full image already contains BOOTAA64.EFI, the XNU KC, boot arguments,
# the BCM2837 root kernel and the ext4 root filesystem. U-Boot launches it.
BOOT_COMMAND='setenv kernel_addr_r 0x02000000; fatload mmc 0:1 ${kernel_addr_r} EFI/BOOT/BOOTAA64.EFI && bootefi ${kernel_addr_r} ${fdtcontroladdr}'
UBOOT_BUILD="$OUT_DIR/u-boot-build"
mkdir -p "$UBOOT_BUILD"
make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" rpi_arm64_defconfig
# The project U-Boot fork does not ship scripts/config. Update its
# generated Kconfig file directly, then let olddefconfig normalise it.
python3 - "$UBOOT_BUILD/.config" "$BOOT_COMMAND" "$UBOOT_DTB" <<'PYCFG'
import json
import pathlib
import re
import sys

config = pathlib.Path(sys.argv[1])
boot_command = sys.argv[2]
boot_dtb = sys.argv[3]
lines = config.read_text().splitlines()
values = {
    "CMD_BOOTEFI": "y",
    "EFI_LOADER": "y",
    "CMD_FAT": "y",
    "CMD_MMC": "y",
    "PARTITIONS": "y",
    "EFI_PARTITION": "y",
    "USE_BOOTCOMMAND": "y",
    "BOOTDELAY": "1",
    "DEFAULT_DEVICE_TREE": json.dumps(boot_dtb),
    "BOOTCOMMAND": json.dumps(boot_command),
}
for symbol, value in values.items():
    pattern = re.compile(rf"^(?:# )?CONFIG_{re.escape(symbol)}(?:=.*| is not set)$")
    lines = [line for line in lines if not pattern.match(line)]
    lines.append(f"CONFIG_{symbol}={value}")
config.write_text("\n".join(lines) + "\n")
PYCFG
make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" olddefconfig
grep -Fxq 'CONFIG_USE_BOOTCOMMAND=y' "$UBOOT_BUILD/.config" || { echo "error: U-Boot default boot command is not enabled" >&2; exit 1; }
grep -Fxq "CONFIG_DEFAULT_DEVICE_TREE=\"$UBOOT_DTB\"" "$UBOOT_BUILD/.config" || { echo "error: U-Boot did not select $UBOOT_DTB" >&2; exit 1; }
grep -Fq 'xnu-loader.Image' "$UBOOT_BUILD/.config" || { echo "error: U-Boot boot command was not retained by Kconfig" >&2; exit 1; }
grep -q '^CONFIG_CMD_BOOTEFI=y$' "$UBOOT_BUILD/.config" || { echo "error: CMD_BOOTEFI is not enabled" >&2; exit 1; }
grep -q '^CONFIG_EFI_LOADER=y$' "$UBOOT_BUILD/.config" || { echo "error: EFI_LOADER is not enabled" >&2; exit 1; }
grep -q '^CONFIG_CMD_FAT=y$' "$UBOOT_BUILD/.config" || { echo "error: CMD_FAT is not enabled" >&2; exit 1; }
grep -q '^CONFIG_CMD_MMC=y$' "$UBOOT_BUILD/.config" || { echo "error: CMD_MMC is not enabled" >&2; exit 1; }
make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" -j"$(getconf _NPROCESSORS_ONLN)" u-boot.bin
[ -s "$UBOOT_BUILD/u-boot.bin" ] || { echo "error: U-Boot did not produce u-boot.bin" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "bootefi" || { echo "error: U-Boot binary lacks bootefi" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "BOOTAA64.EFI" || { echo "error: U-Boot binary lacks EFI loader path" >&2; exit 1; }
 || { echo "error: U-Boot did not produce u-boot.bin" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "xnu-loader.Image" || { echo "error: U-Boot binary lacks the PureDarwin boot command" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "bootefi" || { echo "error: U-Boot binary lacks bootefi" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "BOOTAA64.EFI" || { echo "error: U-Boot binary lacks EFI loader path" >&2; exit 1; }
cp "$UBOOT_BUILD/u-boot.bin" "$OUT_DIR/u-boot.bin"

# Existing Pi firmware files are reused, then copied into the image EFI partition.
for file in bootcode.bin start.elf fixup.dat; do
    [ -s "$ROOT/sdcard/$file" ] || { echo "error: missing sdcard/$file" >&2; exit 1; }
done
cat > "$OUT_DIR/config.txt" <<'CONFIG'
arm_64bit=1
kernel=u-boot.bin
hdmi_force_hotplug=1
disable_overscan=1
enable_uart=1
core_freq=250
gpu_mem=128
force_turbo=1
CONFIG

# A hybrid MBR makes the first FAT ESP visible to older Pi firmware, while
# retaining GPT for U-Boot and xnu-loader to enumerate the ext4 root volume.
sgdisk --hybrid=1:EE "$IMAGE"
sfdisk --activate "$IMAGE" 1
ESP_START="$(sgdisk -i 1 "$IMAGE" | sed -n 's/.*First sector: *\([0-9][0-9]*\).*/\1/p')"
[ -n "$ESP_START" ] || { echo "error: cannot determine EFI System Partition offset" >&2; exit 1; }
ESP_OFFSET_BYTES=$((ESP_START * 512))
ESP_SPEC="$IMAGE@@$ESP_OFFSET_BYTES"
mcopy -i "$ESP_SPEC" -o "$UBOOT_BUILD/u-boot.bin" ::/u-boot.bin
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/bootcode.bin" ::/bootcode.bin
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/start.elf" ::/start.elf
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/fixup.dat" ::/fixup.dat
mcopy -i "$ESP_SPEC" -o "$OUT_DIR/config.txt" ::/config.txt
mdir -i "$ESP_SPEC" ::/ | tee "$OUT_DIR/efi-partition.txt"
mdir -i "$ESP_SPEC" ::/EFI/BOOT/ | tee "$OUT_DIR/efi-boot-directory.txt"
grep -qi 'u-boot.bin' "$OUT_DIR/efi-partition.txt" || { echo "error: EFI partition is missing u-boot.bin" >&2; exit 1; }
for required in BOOTAA64.EFI kernel boot-args.txt; do
    grep -qi "$required" "$OUT_DIR/efi-boot-directory.txt" || { echo "error: EFI/BOOT is missing $required" >&2; exit 1; }
done
sgdisk -v "$IMAGE"

PD_COMMIT="$(git -C "$PD_SRC" rev-parse HEAD)"
UBOOT_COMMIT="$(git -C "$UBOOT_SRC" rev-parse HEAD)"

cat > "$OUT_DIR/README.txt" <<EOF
PureDarwin 2026 Raspberry Pi 3B+ disk image
==========================================
Image: puredarwin-rpi3.img
Kernel: XNU 12377.121.6 BCM2837 RELEASE
Boot KC: matching BCM2837 Kernel Collection
EFI application: EFI/BOOT/BOOTAA64.EFI (PureDarwin xnu-loader)
Root volume: ext4, generated by the PureDarwin image builder
U-Boot: u-boot.bin, configured for bootefi and $UBOOT_DTB
Firmware: bootcode.bin, start.elf, fixup.dat, config.txt
Boot arguments: cpus=4 wifi=1 and PureDarwin BCM2837 defaults
PureDarwin source commit: $PD_COMMIT
U-Boot source commit: $UBOOT_COMMIT

The EFI partition has a hybrid MBR entry for Raspberry Pi firmware and
retains GPT metadata for U-Boot and the XNU loader. The full ext4 Darwin
root filesystem is included in the image.

This image targets Pi 3B+ by default. Pi 3B and Pi 2 Model B v1.2 need
a separately selected U-Boot FDT and hardware validation. Pi 2 v1.0/v1.1
is 32-bit and excluded. Pi 4/BCM2711 needs a separate kernel/platform port.

The BCM2837 SDHOST/SDHCI KEXT has not yet passed target compilation or a
real-board boot test. USB, Ethernet, Wi-Fi, Bluetooth, V3D/VCHIQ and audio
remain additional driver ports/validation work.

The original XNU-7195 recovery image builder and sdcard/u-boot.bin are
untouched.
EOF

echo "PureDarwin 2026 BCM2837 disk image created: $IMAGE"
echo "EFI partition sector: $ESP_START (offset $ESP_OFFSET_BYTES bytes)"
echo "U-Boot binary: $UBOOT_BUILD/u-boot.bin"
echo "Legacy XNU-7195 image builder remains unchanged."
 "$UBOOT_BUILD/.config" || { echo "error: CMD_BOOTEFI is not enabled" >&2; exit 1; }
grep -q '^CONFIG_EFI_LOADER=y
[ -s "$UBOOT_BUILD/u-boot.bin" ] || { echo "error: U-Boot did not produce u-boot.bin" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "xnu-loader.Image" || { echo "error: U-Boot binary lacks the PureDarwin boot command" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "bootefi" || { echo "error: U-Boot binary lacks bootefi" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "BOOTAA64.EFI" || { echo "error: U-Boot binary lacks EFI loader path" >&2; exit 1; }
cp "$UBOOT_BUILD/u-boot.bin" "$OUT_DIR/u-boot.bin"

# Existing Pi firmware files are reused, then copied into the image EFI partition.
for file in bootcode.bin start.elf fixup.dat; do
    [ -s "$ROOT/sdcard/$file" ] || { echo "error: missing sdcard/$file" >&2; exit 1; }
done
cat > "$OUT_DIR/config.txt" <<'CONFIG'
arm_64bit=1
kernel=u-boot.bin
hdmi_force_hotplug=1
disable_overscan=1
enable_uart=1
core_freq=250
gpu_mem=128
force_turbo=1
CONFIG

# A hybrid MBR makes the first FAT ESP visible to older Pi firmware, while
# retaining GPT for U-Boot and xnu-loader to enumerate the ext4 root volume.
sgdisk --hybrid=1:EE "$IMAGE"
sfdisk --activate "$IMAGE" 1
ESP_START="$(sgdisk -i 1 "$IMAGE" | sed -n 's/.*First sector: *\([0-9][0-9]*\).*/\1/p')"
[ -n "$ESP_START" ] || { echo "error: cannot determine EFI System Partition offset" >&2; exit 1; }
ESP_OFFSET_BYTES=$((ESP_START * 512))
ESP_SPEC="$IMAGE@@$ESP_OFFSET_BYTES"
mcopy -i "$ESP_SPEC" -o "$UBOOT_BUILD/u-boot.bin" ::/u-boot.bin
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/bootcode.bin" ::/bootcode.bin
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/start.elf" ::/start.elf
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/fixup.dat" ::/fixup.dat
mcopy -i "$ESP_SPEC" -o "$OUT_DIR/config.txt" ::/config.txt
mdir -i "$ESP_SPEC" :: | tee "$OUT_DIR/efi-partition.txt"
for required in u-boot.bin BOOTAA64.EFI kernel boot-args.txt; do
    mdir -i "$ESP_SPEC" ::/ | grep -qi "$required" || { echo "error: EFI partition missing $required" >&2; exit 1; }
done
sgdisk -v "$IMAGE"

PD_COMMIT="$(git -C "$PD_SRC" rev-parse HEAD)"
UBOOT_COMMIT="$(git -C "$UBOOT_SRC" rev-parse HEAD)"

cat > "$OUT_DIR/README.txt" <<EOF
PureDarwin 2026 Raspberry Pi 3B+ disk image
==========================================
Image: puredarwin-rpi3.img
Kernel: XNU 12377.121.6 BCM2837 RELEASE
Boot KC: matching BCM2837 Kernel Collection
EFI application: EFI/BOOT/BOOTAA64.EFI (PureDarwin xnu-loader)
Root volume: ext4, generated by the PureDarwin image builder
U-Boot: u-boot.bin, configured for bootefi and $UBOOT_DTB
Firmware: bootcode.bin, start.elf, fixup.dat, config.txt
Boot arguments: cpus=4 wifi=1 and PureDarwin BCM2837 defaults
PureDarwin source commit: $PD_COMMIT
U-Boot source commit: $UBOOT_COMMIT

The EFI partition has a hybrid MBR entry for Raspberry Pi firmware and
retains GPT metadata for U-Boot and the XNU loader. The full ext4 Darwin
root filesystem is included in the image.

This image targets Pi 3B+ by default. Pi 3B and Pi 2 Model B v1.2 need
a separately selected U-Boot FDT and hardware validation. Pi 2 v1.0/v1.1
is 32-bit and excluded. Pi 4/BCM2711 needs a separate kernel/platform port.

The BCM2837 SDHOST/SDHCI KEXT has not yet passed target compilation or a
real-board boot test. USB, Ethernet, Wi-Fi, Bluetooth, V3D/VCHIQ and audio
remain additional driver ports/validation work.

The original XNU-7195 recovery image builder and sdcard/u-boot.bin are
untouched.
EOF

echo "PureDarwin 2026 BCM2837 disk image created: $IMAGE"
echo "EFI partition sector: $ESP_START (offset $ESP_OFFSET_BYTES bytes)"
echo "U-Boot binary: $UBOOT_BUILD/u-boot.bin"
echo "Legacy XNU-7195 image builder remains unchanged."
 "$UBOOT_BUILD/.config" || { echo "error: EFI_LOADER is not enabled" >&2; exit 1; }
grep -q '^CONFIG_CMD_FAT=y
[ -s "$UBOOT_BUILD/u-boot.bin" ] || { echo "error: U-Boot did not produce u-boot.bin" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "xnu-loader.Image" || { echo "error: U-Boot binary lacks the PureDarwin boot command" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "bootefi" || { echo "error: U-Boot binary lacks bootefi" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "BOOTAA64.EFI" || { echo "error: U-Boot binary lacks EFI loader path" >&2; exit 1; }
cp "$UBOOT_BUILD/u-boot.bin" "$OUT_DIR/u-boot.bin"

# Existing Pi firmware files are reused, then copied into the image EFI partition.
for file in bootcode.bin start.elf fixup.dat; do
    [ -s "$ROOT/sdcard/$file" ] || { echo "error: missing sdcard/$file" >&2; exit 1; }
done
cat > "$OUT_DIR/config.txt" <<'CONFIG'
arm_64bit=1
kernel=u-boot.bin
hdmi_force_hotplug=1
disable_overscan=1
enable_uart=1
core_freq=250
gpu_mem=128
force_turbo=1
CONFIG

# A hybrid MBR makes the first FAT ESP visible to older Pi firmware, while
# retaining GPT for U-Boot and xnu-loader to enumerate the ext4 root volume.
sgdisk --hybrid=1:EE "$IMAGE"
sfdisk --activate "$IMAGE" 1
ESP_START="$(sgdisk -i 1 "$IMAGE" | sed -n 's/.*First sector: *\([0-9][0-9]*\).*/\1/p')"
[ -n "$ESP_START" ] || { echo "error: cannot determine EFI System Partition offset" >&2; exit 1; }
ESP_OFFSET_BYTES=$((ESP_START * 512))
ESP_SPEC="$IMAGE@@$ESP_OFFSET_BYTES"
mcopy -i "$ESP_SPEC" -o "$UBOOT_BUILD/u-boot.bin" ::/u-boot.bin
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/bootcode.bin" ::/bootcode.bin
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/start.elf" ::/start.elf
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/fixup.dat" ::/fixup.dat
mcopy -i "$ESP_SPEC" -o "$OUT_DIR/config.txt" ::/config.txt
mdir -i "$ESP_SPEC" :: | tee "$OUT_DIR/efi-partition.txt"
for required in u-boot.bin BOOTAA64.EFI kernel boot-args.txt; do
    mdir -i "$ESP_SPEC" ::/ | grep -qi "$required" || { echo "error: EFI partition missing $required" >&2; exit 1; }
done
sgdisk -v "$IMAGE"

PD_COMMIT="$(git -C "$PD_SRC" rev-parse HEAD)"
UBOOT_COMMIT="$(git -C "$UBOOT_SRC" rev-parse HEAD)"

cat > "$OUT_DIR/README.txt" <<EOF
PureDarwin 2026 Raspberry Pi 3B+ disk image
==========================================
Image: puredarwin-rpi3.img
Kernel: XNU 12377.121.6 BCM2837 RELEASE
Boot KC: matching BCM2837 Kernel Collection
EFI application: EFI/BOOT/BOOTAA64.EFI (PureDarwin xnu-loader)
Root volume: ext4, generated by the PureDarwin image builder
U-Boot: u-boot.bin, configured for bootefi and $UBOOT_DTB
Firmware: bootcode.bin, start.elf, fixup.dat, config.txt
Boot arguments: cpus=4 wifi=1 and PureDarwin BCM2837 defaults
PureDarwin source commit: $PD_COMMIT
U-Boot source commit: $UBOOT_COMMIT

The EFI partition has a hybrid MBR entry for Raspberry Pi firmware and
retains GPT metadata for U-Boot and the XNU loader. The full ext4 Darwin
root filesystem is included in the image.

This image targets Pi 3B+ by default. Pi 3B and Pi 2 Model B v1.2 need
a separately selected U-Boot FDT and hardware validation. Pi 2 v1.0/v1.1
is 32-bit and excluded. Pi 4/BCM2711 needs a separate kernel/platform port.

The BCM2837 SDHOST/SDHCI KEXT has not yet passed target compilation or a
real-board boot test. USB, Ethernet, Wi-Fi, Bluetooth, V3D/VCHIQ and audio
remain additional driver ports/validation work.

The original XNU-7195 recovery image builder and sdcard/u-boot.bin are
untouched.
EOF

echo "PureDarwin 2026 BCM2837 disk image created: $IMAGE"
echo "EFI partition sector: $ESP_START (offset $ESP_OFFSET_BYTES bytes)"
echo "U-Boot binary: $UBOOT_BUILD/u-boot.bin"
echo "Legacy XNU-7195 image builder remains unchanged."
 "$UBOOT_BUILD/.config" || { echo "error: CMD_FAT is not enabled" >&2; exit 1; }
grep -q '^CONFIG_CMD_MMC=y
[ -s "$UBOOT_BUILD/u-boot.bin" ] || { echo "error: U-Boot did not produce u-boot.bin" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "xnu-loader.Image" || { echo "error: U-Boot binary lacks the PureDarwin boot command" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "bootefi" || { echo "error: U-Boot binary lacks bootefi" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "BOOTAA64.EFI" || { echo "error: U-Boot binary lacks EFI loader path" >&2; exit 1; }
cp "$UBOOT_BUILD/u-boot.bin" "$OUT_DIR/u-boot.bin"

# Existing Pi firmware files are reused, then copied into the image EFI partition.
for file in bootcode.bin start.elf fixup.dat; do
    [ -s "$ROOT/sdcard/$file" ] || { echo "error: missing sdcard/$file" >&2; exit 1; }
done
cat > "$OUT_DIR/config.txt" <<'CONFIG'
arm_64bit=1
kernel=u-boot.bin
hdmi_force_hotplug=1
disable_overscan=1
enable_uart=1
core_freq=250
gpu_mem=128
force_turbo=1
CONFIG

# A hybrid MBR makes the first FAT ESP visible to older Pi firmware, while
# retaining GPT for U-Boot and xnu-loader to enumerate the ext4 root volume.
sgdisk --hybrid=1:EE "$IMAGE"
sfdisk --activate "$IMAGE" 1
ESP_START="$(sgdisk -i 1 "$IMAGE" | sed -n 's/.*First sector: *\([0-9][0-9]*\).*/\1/p')"
[ -n "$ESP_START" ] || { echo "error: cannot determine EFI System Partition offset" >&2; exit 1; }
ESP_OFFSET_BYTES=$((ESP_START * 512))
ESP_SPEC="$IMAGE@@$ESP_OFFSET_BYTES"
mcopy -i "$ESP_SPEC" -o "$UBOOT_BUILD/u-boot.bin" ::/u-boot.bin
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/bootcode.bin" ::/bootcode.bin
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/start.elf" ::/start.elf
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/fixup.dat" ::/fixup.dat
mcopy -i "$ESP_SPEC" -o "$OUT_DIR/config.txt" ::/config.txt
mdir -i "$ESP_SPEC" :: | tee "$OUT_DIR/efi-partition.txt"
for required in u-boot.bin BOOTAA64.EFI kernel boot-args.txt; do
    mdir -i "$ESP_SPEC" ::/ | grep -qi "$required" || { echo "error: EFI partition missing $required" >&2; exit 1; }
done
sgdisk -v "$IMAGE"

PD_COMMIT="$(git -C "$PD_SRC" rev-parse HEAD)"
UBOOT_COMMIT="$(git -C "$UBOOT_SRC" rev-parse HEAD)"

cat > "$OUT_DIR/README.txt" <<EOF
PureDarwin 2026 Raspberry Pi 3B+ disk image
==========================================
Image: puredarwin-rpi3.img
Kernel: XNU 12377.121.6 BCM2837 RELEASE
Boot KC: matching BCM2837 Kernel Collection
EFI application: EFI/BOOT/BOOTAA64.EFI (PureDarwin xnu-loader)
Root volume: ext4, generated by the PureDarwin image builder
U-Boot: u-boot.bin, configured for bootefi and $UBOOT_DTB
Firmware: bootcode.bin, start.elf, fixup.dat, config.txt
Boot arguments: cpus=4 wifi=1 and PureDarwin BCM2837 defaults
PureDarwin source commit: $PD_COMMIT
U-Boot source commit: $UBOOT_COMMIT

The EFI partition has a hybrid MBR entry for Raspberry Pi firmware and
retains GPT metadata for U-Boot and the XNU loader. The full ext4 Darwin
root filesystem is included in the image.

This image targets Pi 3B+ by default. Pi 3B and Pi 2 Model B v1.2 need
a separately selected U-Boot FDT and hardware validation. Pi 2 v1.0/v1.1
is 32-bit and excluded. Pi 4/BCM2711 needs a separate kernel/platform port.

The BCM2837 SDHOST/SDHCI KEXT has not yet passed target compilation or a
real-board boot test. USB, Ethernet, Wi-Fi, Bluetooth, V3D/VCHIQ and audio
remain additional driver ports/validation work.

The original XNU-7195 recovery image builder and sdcard/u-boot.bin are
untouched.
EOF

echo "PureDarwin 2026 BCM2837 disk image created: $IMAGE"
echo "EFI partition sector: $ESP_START (offset $ESP_OFFSET_BYTES bytes)"
echo "U-Boot binary: $UBOOT_BUILD/u-boot.bin"
echo "Legacy XNU-7195 image builder remains unchanged."
 "$UBOOT_BUILD/.config" || { echo "error: CMD_MMC is not enabled" >&2; exit 1; }
make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" -j"$(getconf _NPROCESSORS_ONLN)" u-boot.bin
[ -s "$UBOOT_BUILD/u-boot.bin" ] || { echo "error: U-Boot did not produce u-boot.bin" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "xnu-loader.Image" || { echo "error: U-Boot binary lacks the PureDarwin boot command" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "bootefi" || { echo "error: U-Boot binary lacks bootefi" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "BOOTAA64.EFI" || { echo "error: U-Boot binary lacks EFI loader path" >&2; exit 1; }
cp "$UBOOT_BUILD/u-boot.bin" "$OUT_DIR/u-boot.bin"

# Existing Pi firmware files are reused, then copied into the image EFI partition.
for file in bootcode.bin start.elf fixup.dat; do
    [ -s "$ROOT/sdcard/$file" ] || { echo "error: missing sdcard/$file" >&2; exit 1; }
done
cat > "$OUT_DIR/config.txt" <<'CONFIG'
arm_64bit=1
kernel=u-boot.bin
hdmi_force_hotplug=1
disable_overscan=1
enable_uart=1
core_freq=250
gpu_mem=128
force_turbo=1
CONFIG

# A hybrid MBR makes the first FAT ESP visible to older Pi firmware, while
# retaining GPT for U-Boot and xnu-loader to enumerate the ext4 root volume.
sgdisk --hybrid=1:EE "$IMAGE"
sfdisk --activate "$IMAGE" 1
ESP_START="$(sgdisk -i 1 "$IMAGE" | sed -n 's/.*First sector: *\([0-9][0-9]*\).*/\1/p')"
[ -n "$ESP_START" ] || { echo "error: cannot determine EFI System Partition offset" >&2; exit 1; }
ESP_OFFSET_BYTES=$((ESP_START * 512))
ESP_SPEC="$IMAGE@@$ESP_OFFSET_BYTES"
mcopy -i "$ESP_SPEC" -o "$UBOOT_BUILD/u-boot.bin" ::/u-boot.bin
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/bootcode.bin" ::/bootcode.bin
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/start.elf" ::/start.elf
mcopy -i "$ESP_SPEC" -o "$ROOT/sdcard/fixup.dat" ::/fixup.dat
mcopy -i "$ESP_SPEC" -o "$OUT_DIR/config.txt" ::/config.txt
mdir -i "$ESP_SPEC" :: | tee "$OUT_DIR/efi-partition.txt"
for required in u-boot.bin BOOTAA64.EFI kernel boot-args.txt; do
    mdir -i "$ESP_SPEC" ::/ | grep -qi "$required" || { echo "error: EFI partition missing $required" >&2; exit 1; }
done
sgdisk -v "$IMAGE"

PD_COMMIT="$(git -C "$PD_SRC" rev-parse HEAD)"
UBOOT_COMMIT="$(git -C "$UBOOT_SRC" rev-parse HEAD)"

cat > "$OUT_DIR/README.txt" <<EOF
PureDarwin 2026 Raspberry Pi 3B+ disk image
==========================================
Image: puredarwin-rpi3.img
Kernel: XNU 12377.121.6 BCM2837 RELEASE
Boot KC: matching BCM2837 Kernel Collection
EFI application: EFI/BOOT/BOOTAA64.EFI (PureDarwin xnu-loader)
Root volume: ext4, generated by the PureDarwin image builder
U-Boot: u-boot.bin, configured for bootefi and $UBOOT_DTB
Firmware: bootcode.bin, start.elf, fixup.dat, config.txt
Boot arguments: cpus=4 wifi=1 and PureDarwin BCM2837 defaults
PureDarwin source commit: $PD_COMMIT
U-Boot source commit: $UBOOT_COMMIT

The EFI partition has a hybrid MBR entry for Raspberry Pi firmware and
retains GPT metadata for U-Boot and the XNU loader. The full ext4 Darwin
root filesystem is included in the image.

This image targets Pi 3B+ by default. Pi 3B and Pi 2 Model B v1.2 need
a separately selected U-Boot FDT and hardware validation. Pi 2 v1.0/v1.1
is 32-bit and excluded. Pi 4/BCM2711 needs a separate kernel/platform port.

The BCM2837 SDHOST/SDHCI KEXT has not yet passed target compilation or a
real-board boot test. USB, Ethernet, Wi-Fi, Bluetooth, V3D/VCHIQ and audio
remain additional driver ports/validation work.

The original XNU-7195 recovery image builder and sdcard/u-boot.bin are
untouched.
EOF

echo "PureDarwin 2026 BCM2837 disk image created: $IMAGE"
echo "EFI partition sector: $ESP_START (offset $ESP_OFFSET_BYTES bytes)"
echo "U-Boot binary: $UBOOT_BUILD/u-boot.bin"
echo "Legacy XNU-7195 image builder remains unchanged."
