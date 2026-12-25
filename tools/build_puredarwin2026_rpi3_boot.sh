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

for tool in git nix python3 make strings; do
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
rm -f "$OUT_DIR/u-boot.bin" "$OUT_DIR/README.txt" "$OUT_DIR/config.txt" \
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

echo "+ building XNU 12377.121.6 BCM2837 kernel"
KERNEL_OUT="$(nix build --no-link --print-out-paths "$PD_SRC#legacyPackages.$SYSTEM.kernel.arm64.bcm2837.release")"
echo "+ building BCM2837 boot Kernel Collection"
KC_OUT="$(nix build --no-link --print-out-paths "$PD_SRC#legacyPackages.$SYSTEM.kc.arm64.bcm2837")"
echo "+ building PureDarwin ARM64 booti loader"
LOADER_OUT="$(nix build --no-link --print-out-paths "$PD_SRC#legacyPackages.$SYSTEM.pd.arm64.xnu-loader-bcm2837")"

KERNEL_BIN="$KERNEL_OUT/System/Library/Kernels/kernel.release.bcm2837"
KC_BIN="$KC_OUT/kernel"
LOADER_BIN="$LOADER_OUT/boot/xnu-loader.Image"
for file in "$KERNEL_BIN" "$KC_BIN" "$LOADER_BIN"; do
    [ -s "$file" ] || { echo "error: expected build artifact missing: $file" >&2; exit 1; }
done

echo "+ using U-Boot built-in standard BCM2837B0 Linux FDT (not the legacy Apple DeviceTree blob)"

STAGE="$OUT_DIR/puredarwin"
mkdir -p "$STAGE"
cp "$LOADER_BIN" "$STAGE/Image"
python3 tools/pack_puredarwin_boot_cpio.py \
    --kernel-collection "$KC_BIN" --boot-args "$BOOT_ARGS" --output "$STAGE/initrd.cpio"
python3 tools/pack_puredarwin_boot_cpio.py --verify "$STAGE/initrd.cpio"

# U-Boot's built-in control FDT is the standard BCM2837B0 Linux FDT. The
# legacy devicetrees/rpi3-realhw.dtb is Apple DeviceTree format and must not
# be passed to the Linux Image loader.
BOOT_COMMAND='setenv kernel_addr_r 0x02000000; setenv initrd_addr_r 0x08000000; setenv bootargs console=ttyS0,115200; fatload mmc 0:1 ${kernel_addr_r} puredarwin/Image && fatload mmc 0:1 ${initrd_addr_r} puredarwin/initrd.cpio && setenv initrd_size ${filesize} && booti ${kernel_addr_r} ${initrd_addr_r}:${initrd_size} ${fdtcontroladdr}'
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
    "CMD_BOOTI": "y",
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
grep -q '^CONFIG_CMD_BOOTI=y$' "$UBOOT_BUILD/.config" || { echo "error: CMD_BOOTI is not enabled" >&2; exit 1; }
make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" -j"$(getconf _NPROCESSORS_ONLN)" u-boot.bin
[ -s "$UBOOT_BUILD/u-boot.bin" ] || { echo "error: U-Boot did not produce u-boot.bin" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "xnu-loader.Image" || { echo "error: U-Boot binary lacks the PureDarwin boot command" >&2; exit 1; }
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq "booti" || { echo "error: U-Boot binary lacks booti" >&2; exit 1; }
cp "$UBOOT_BUILD/u-boot.bin" "$OUT_DIR/u-boot.bin"

# Existing Pi firmware files are reused without changing the legacy boot files.
for file in bootcode.bin start.elf fixup.dat; do
    [ -s "$ROOT/sdcard/$file" ] || { echo "error: missing sdcard/$file" >&2; exit 1; }
    cp "$ROOT/sdcard/$file" "$OUT_DIR/$file"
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

PD_COMMIT="$(git -C "$PD_SRC" rev-parse HEAD)"
UBOOT_COMMIT="$(git -C "$UBOOT_SRC" rev-parse HEAD)"

cat > "$OUT_DIR/README.txt" <<EOF
PureDarwin 2026 BCM2837 boot staging bundle
Loader: PureDarwin xnu-loader ARM64 Linux Image (U-Boot booti)
Kernel: XNU 12377.121.6 BCM2837
Kernel Collection: matching BCM2837 boot KC
Initrd: newc CPIO with EFI/BOOT/kernel and EFI/BOOT/boot-args.txt
Device tree: U-Boot built-in standard Linux FDT $UBOOT_DTB
PureDarwin source commit: $PD_COMMIT
U-Boot source commit: $UBOOT_COMMIT

Copy this directory's contents to a FAT32 boot partition. Its root contains
u-boot.bin and the puredarwin/ directory.

THIS IS BOOT STAGING, NOT A COMPLETE PUREDARWIN SD-CARD IMAGE. It does not
contain a Darwin root filesystem, migrated userland, or all Raspberry Pi
drivers. The Arasan SDHCI KEXT has not yet passed a kernel build or hardware
test in this environment. USB, Ethernet, Wi-Fi, Bluetooth, V3D/VCHIQ, audio
and a bootable root volume remain separate integration work.

Do not load devicetrees/rpi3-realhw.dtb here: it is Apple DeviceTree format for the legacy XNU-7195 path, not a Linux FDT. U-Boot passes its built-in BCM2837B0 FDT to xnu-loader.

The original XNU-7195 image builder and sdcard/u-boot.bin are untouched.
EOF

echo "PureDarwin 2026 boot staging bundle created: $OUT_DIR"
echo "Kernel: $KERNEL_BIN"
echo "Kernel Collection: $KC_BIN"
echo "Loader: $LOADER_BIN"
echo "No existing SD-card image was overwritten."
