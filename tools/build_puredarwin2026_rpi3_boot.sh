#!/usr/bin/env bash
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: NOASSERTION
# Build a complete PureDarwin BCM2837 image, then install Pi firmware and U-Boot.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PD_REPO_URL="${PD_REPO_URL:-https://github.com/dbtechnologia/PureDarwinXmas2026.git}"
PD_REF="${PD_REF:-gpt/raspberrypi-bcm2837}"
PD_COMMIT="${PD_COMMIT:-f9381a5a1258be237b2136ab8c2f010ec8d79b4d}"
UBOOT_REPO_URL="${UBOOT_REPO_URL:-https://github.com/anurodhp/u-boot.git}"
UBOOT_COMMIT="${UBOOT_COMMIT:-e275b176b5681c6f9df65bc70d7919c7e89876e5}"
FIRMWARE_COMMIT="${FIRMWARE_COMMIT:-9e4cd2592a1012a79b70e1abe6ed71953c4a0c37}"
UBOOT_DTB="${UBOOT_DTB:-bcm2837-rpi-3-b-plus}"
PD_SRC="${PD_SRC:-$ROOT/third_party/PureDarwinXmas2026}"
UBOOT_SRC="${UBOOT_SRC:-$ROOT/third_party/u-boot}"
OUT_DIR="${OUT_DIR:-$ROOT/build/puredarwin-2026-rpi3-boot}"
FIRMWARE_DIR="${FIRMWARE_DIR:-$ROOT/build/raspberrypi-firmware}"
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
BOOT_COMMAND='setenv kernel_addr_r 0x02000000; fatload mmc 0:1 ${kernel_addr_r} EFI/BOOT/BOOTAA64.EFI && bootefi ${kernel_addr_r} ${fdtcontroladdr}'

for tool in git nix python3 make strings sgdisk sfdisk mcopy mdir curl sha256sum xz file; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "error: required tool '$tool' is not installed" >&2
        exit 1
    }
done
"${CROSS_COMPILE}gcc" --version >/dev/null 2>&1 || {
    echo "error: ${CROSS_COMPILE}gcc is required to build Raspberry Pi U-Boot" >&2
    exit 1
}

mkdir -p "$(dirname "$PD_SRC")" "$(dirname "$UBOOT_SRC")" "$OUT_DIR" "$FIRMWARE_DIR"
rm -f "$OUT_DIR/puredarwin-rpi3.img" "$OUT_DIR/puredarwin-rpi3.img.xz" \
    "$OUT_DIR/u-boot.bin" "$OUT_DIR/config.txt" "$OUT_DIR/README.txt" \
    "$OUT_DIR/RELEASE_NOTES.md" "$OUT_DIR/SHA256SUMS" \
    "$OUT_DIR/efi-partition.txt" "$OUT_DIR/efi-boot-directory.txt"
rm -rf "$OUT_DIR/u-boot-build"

clone_or_verify() {
    local url="$1" ref="$2" commit="$3" dest="$4"
    if [ ! -d "$dest/.git" ]; then
        git clone --recurse-submodules --branch "$ref" "$url" "$dest"
    else
        [ -z "$(git -C "$dest" status --porcelain)" ] || {
            echo "error: dirty source checkout: $dest" >&2
            exit 1
        }
        git -C "$dest" fetch --tags origin "$ref"
    fi
    git -C "$dest" checkout --detach "$commit"
    git -C "$dest" submodule update --init --recursive
    [ "$(git -C "$dest" rev-parse HEAD)" = "$commit" ] || {
        echo "error: source revision mismatch in $dest" >&2
        exit 1
    }
}

echo "+ checking out pinned PureDarwin source"
clone_or_verify "$PD_REPO_URL" "$PD_REF" "$PD_COMMIT" "$PD_SRC"
grep -Fq 'release = "2026.12.1";' "$PD_SRC/nix/version.nix" || {
    echo "error: PureDarwin source is not release 2026.12.1" >&2
    exit 1
}

echo "+ checking out pinned U-Boot source"
clone_or_verify "$UBOOT_REPO_URL" master "$UBOOT_COMMIT" "$UBOOT_SRC"
[ -f "$UBOOT_SRC/configs/rpi_arm64_defconfig" ] || {
    echo "error: U-Boot is missing rpi_arm64_defconfig" >&2
    exit 1
}
[ -f "$UBOOT_SRC/arch/arm/dts/$UBOOT_DTB.dts" ] || {
    echo "error: U-Boot is missing the selected device tree: $UBOOT_DTB" >&2
    exit 1
}

SYSTEM="${NIX_SYSTEM:-$(nix eval --impure --raw --expr builtins.currentSystem)}"
[ "$SYSTEM" = "x86_64-linux" ] || {
    echo "error: this release workflow currently requires x86_64-linux, got $SYSTEM" >&2
    exit 1
}

echo "+ building the complete PureDarwin BCM2837 disk image with Nix"
NIX_BUILD_LOG="$OUT_DIR/nix-build.log"
NIX_FAILURE_LOG="$OUT_DIR/nix-build-failure.log"
rm -f "$NIX_BUILD_LOG" "$NIX_FAILURE_LOG"
if ! nix build -L --no-link --print-out-paths "$PD_SRC#packages.$SYSTEM.image-arm64-bcm2837" >"$NIX_BUILD_LOG" 2>&1; then
    cat "$NIX_BUILD_LOG"
    FAILED_DERIVATION="$(awk -F"'" '/Cannot build/ {print $2; exit}' "$NIX_BUILD_LOG")"
    if [ -n "$FAILED_DERIVATION" ]; then
        echo "+ collecting complete Nix log for failed derivation: $FAILED_DERIVATION" >&2
        nix log "$FAILED_DERIVATION" >"$NIX_FAILURE_LOG" 2>&1 || true
        if [ -s "$NIX_FAILURE_LOG" ]; then
            echo "+ complete failing derivation log follows" >&2
            cat "$NIX_FAILURE_LOG"
        else
            echo "warning: Nix did not retain a log for $FAILED_DERIVATION" >&2
        fi
    else
        echo "warning: could not identify the failed Nix derivation from the build output" >&2
    fi
    exit 1
fi
cat "$NIX_BUILD_LOG"
IMAGE_OUT="$(awk '/^\/nix\/store\// && $0 !~ /\.drv$/ { output=$0 } END { print output }' "$NIX_BUILD_LOG")"
[ -n "$IMAGE_OUT" ] || {
    echo "error: Nix completed without reporting the image output path" >&2
    exit 1
}
IMAGE_SOURCE="$IMAGE_OUT/puredarwin-rpi3.img"
[ -s "$IMAGE_SOURCE" ] || {
    echo "error: PureDarwin image derivation did not produce $IMAGE_SOURCE" >&2
    exit 1
}
IMAGE="$OUT_DIR/puredarwin-rpi3.img"
cp --reflink=auto --sparse=always "$IMAGE_SOURCE" "$IMAGE"

echo "+ building ARM64 U-Boot for the Raspberry Pi 3B+"
UBOOT_BUILD="$OUT_DIR/u-boot-build"
mkdir -p "$UBOOT_BUILD"
make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" rpi_arm64_defconfig

python3 - "$UBOOT_BUILD/.config" "$BOOT_COMMAND" "$UBOOT_DTB" <<'PYCFG'
import json
import pathlib
import re
import sys

config = pathlib.Path(sys.argv[1])
boot_command = sys.argv[2]
device_tree = sys.argv[3]
lines = config.read_text().splitlines()
values = {
    "CMD_BOOTEFI": "y",
    "EFI_LOADER": "y",
    "CMD_FAT": "y",
    "CMD_MMC": "y",
    "USE_BOOTCOMMAND": "y",
    "BOOTDELAY": "1",
    "DEFAULT_DEVICE_TREE": json.dumps(device_tree),
    "BOOTCOMMAND": json.dumps(boot_command),
}
for symbol, value in values.items():
    pattern = re.compile(rf"^(?:# )?CONFIG_{re.escape(symbol)}(?:=.*| is not set)$")
    lines = [line for line in lines if not pattern.match(line)]
    lines.append(f"CONFIG_{symbol}={value}")
config.write_text("\n".join(lines) + "\n")
PYCFG

make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" olddefconfig
for expected in \
    'CONFIG_CMD_BOOTEFI=y' \
    'CONFIG_EFI_LOADER=y' \
    'CONFIG_CMD_FAT=y' \
    'CONFIG_CMD_MMC=y' \
    'CONFIG_USE_BOOTCOMMAND=y' \
    "CONFIG_DEFAULT_DEVICE_TREE=\"$UBOOT_DTB\""; do
    grep -Fxq "$expected" "$UBOOT_BUILD/.config" || {
        echo "error: U-Boot configuration lost required setting: $expected" >&2
        exit 1
    }
done
grep -Fq 'BOOTAA64.EFI' "$UBOOT_BUILD/.config" || {
    echo "error: U-Boot default boot command does not reference BOOTAA64.EFI" >&2
    exit 1
}
make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" \
    -j"$(getconf _NPROCESSORS_ONLN)" u-boot.bin
[ -s "$UBOOT_BUILD/u-boot.bin" ] || {
    echo "error: U-Boot did not produce u-boot.bin" >&2
    exit 1
}
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq 'BOOTAA64.EFI' || {
    echo "error: U-Boot binary does not contain the EFI boot command" >&2
    exit 1
}
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq 'bootefi' || {
    echo "error: U-Boot binary does not contain bootefi" >&2
    exit 1
}
cp "$UBOOT_BUILD/u-boot.bin" "$OUT_DIR/u-boot.bin"

echo "+ fetching pinned Raspberry Pi firmware"
for asset in bootcode.bin start.elf fixup.dat; do
    curl --fail --location --silent --show-error \
        "https://raw.githubusercontent.com/raspberrypi/firmware/$FIRMWARE_COMMIT/boot/$asset" \
        --output "$FIRMWARE_DIR/$asset"
    [ -s "$FIRMWARE_DIR/$asset" ] || {
        echo "error: firmware asset is empty: $asset" >&2
        exit 1
    }
done

cat > "$OUT_DIR/config.txt" <<'CONFIG'
arm_64bit=1
kernel=u-boot.bin
enable_uart=1
hdmi_force_hotplug=1
disable_overscan=1
gpu_mem=128
CONFIG

echo "+ preparing Raspberry Pi bootable FAT partition"
# Raspberry Pi firmware needs a conventional FAT MBR entry. Keep GPT intact
# for xnu-loader and the Darwin root volume.
sgdisk --hybrid=1:EE "$IMAGE"
# sgdisk derives MBR type 0xEF from the GPT ESP GUID. The Pi 3 ROM expects
# FAT32-LBA type 0x0C in the first MBR slot, so correct that one type byte.
python3 - "$IMAGE" <<'PYMBR'
import pathlib
import sys

image = pathlib.Path(sys.argv[1])
with image.open("r+b") as disk:
    disk.seek(510)
    if disk.read(2) != b"\x55\xaa":
        raise SystemExit("error: hybrid MBR signature is missing")
    disk.seek(446)
    entry = bytearray(disk.read(16))
    if len(entry) != 16 or entry[4] not in (0x0B, 0x0C, 0xEF):
        raise SystemExit(f"error: unexpected first MBR partition type 0x{entry[4]:02x}")
    entry[4] = 0x0C
    disk.seek(446)
    disk.write(entry)
PYMBR
sgdisk -O "$IMAGE" | tee "$OUT_DIR/mbr-partitions.txt"
grep -Eqi '0C|0c' "$OUT_DIR/mbr-partitions.txt" || {
    echo "error: first MBR partition is not FAT32-LBA type 0x0C" >&2
    exit 1
}
ESP_START="$(sgdisk -i 1 "$IMAGE" | sed -n 's/.*First sector: *\([0-9][0-9]*\).*/\1/p')"
[ -n "$ESP_START" ] || {
    echo "error: cannot determine EFI System Partition offset" >&2
    exit 1
}
ESP_OFFSET_BYTES=$((ESP_START * 512))
ESP_SPEC="$IMAGE@@$ESP_OFFSET_BYTES"

mcopy -o -i "$ESP_SPEC" "$OUT_DIR/u-boot.bin" ::/u-boot.bin
mcopy -o -i "$ESP_SPEC" "$FIRMWARE_DIR/bootcode.bin" ::/bootcode.bin
mcopy -o -i "$ESP_SPEC" "$FIRMWARE_DIR/start.elf" ::/start.elf
mcopy -o -i "$ESP_SPEC" "$FIRMWARE_DIR/fixup.dat" ::/fixup.dat
mcopy -o -i "$ESP_SPEC" "$OUT_DIR/config.txt" ::/config.txt
mdir -i "$ESP_SPEC" ::/ | tee "$OUT_DIR/efi-partition.txt"
mdir -i "$ESP_SPEC" ::/EFI/BOOT/ | tee "$OUT_DIR/efi-boot-directory.txt"

for required in u-boot.bin bootcode.bin start.elf fixup.dat config.txt; do
    grep -Fqi "$required" "$OUT_DIR/efi-partition.txt" || {
        echo "error: FAT partition is missing $required" >&2
        exit 1
    }
done
for required in BOOTAA64.EFI kernel boot-args.txt; do
    grep -Fqi "$required" "$OUT_DIR/efi-boot-directory.txt" || {
        echo "error: EFI/BOOT is missing $required" >&2
        exit 1
    }
done

sgdisk -v "$IMAGE"
file "$IMAGE" | tee "$OUT_DIR/image-file-type.txt"
PD_SOURCE_REVISION="$(git -C "$PD_SRC" rev-parse HEAD)"
UBOOT_SOURCE_REVISION="$(git -C "$UBOOT_SRC" rev-parse HEAD)"

cat > "$OUT_DIR/README.txt" <<EOF
PureDarwin 2026.12.1 — Raspberry Pi 3B+ experimental image
==========================================================
Image: puredarwin-rpi3.img
Target: Raspberry Pi 3 Model B+ (BCM2837B0, ARM64)
Kernel: XNU 12377.121.6 BCM2837 RELEASE
Kernel Collection: board-specific BCM2837 boot KC
EFI application: EFI/BOOT/BOOTAA64.EFI (PureDarwin xnu-loader)
Root filesystem: ext4, generated by the PureDarwin image derivation
Bootloader: U-Boot ARM64, configured to launch BOOTAA64.EFI
Firmware: Raspberry Pi bootcode.bin, start.elf, fixup.dat and config.txt
PureDarwin source commit: $PD_SOURCE_REVISION
U-Boot source commit: $UBOOT_SOURCE_REVISION
Raspberry Pi firmware commit: $FIRMWARE_COMMIT

The image is experimental. No physical Raspberry Pi boot test is performed
by this build workflow. The BCM2837 SD storage KEXT and board handoff need
real-hardware validation. USB, Ethernet, Wi-Fi, Bluetooth, V3D/VCHIQ and
audio remain incomplete or unvalidated.

The default image targets Pi 3B+. Pi 3B and Pi 2 Model B v1.2 require
separate boot validation. Pi 2 v1.0/v1.1 is 32-bit and excluded.
Pi 4/BCM2711 requires a separate platform port.
EOF

cat > "$OUT_DIR/RELEASE_NOTES.md" <<EOF
## PureDarwin 2026.12.1 — Raspberry Pi 3B+ (experimental)

This prerelease contains a full disk image produced by the PureDarwin
\`image-arm64-bcm2837\` Nix derivation, with pinned Raspberry Pi firmware
and an ARM64 U-Boot build configured for the Pi 3B+.

### Installation
Write \`puredarwin-rpi3.img.xz\` to a microSD card (or write the raw
\`puredarwin-rpi3.img\` directly). This overwrites the target card.
Use a serial console for first-boot diagnostics.

### Validation limits
The CI build verifies the image derivation, U-Boot build, EFI files,
FAT partition contents and GPT consistency. It does not boot a physical
Raspberry Pi. Storage, board handoff and peripheral support remain
experimental; see README.txt for the current limitations.

Source revisions:
- PureDarwin: $PD_SOURCE_REVISION
- U-Boot: $UBOOT_SOURCE_REVISION
- Raspberry Pi firmware: $FIRMWARE_COMMIT
EOF

echo "+ compressing the image for the GitHub Release"
xz -T0 -z -k "$IMAGE"
sha256sum "$IMAGE" "$IMAGE.xz" "$OUT_DIR/u-boot.bin" > "$OUT_DIR/SHA256SUMS"

echo "PureDarwin 2026.12.1 Raspberry Pi 3B+ image ready:"
ls -lh "$IMAGE" "$IMAGE.xz" "$OUT_DIR/SHA256SUMS"
 "$NIX_BUILD_LOG" | tail -n 1)"
[ -n "$IMAGE_OUT" ] || {
    echo "error: Nix completed without reporting the image output path" >&2
    exit 1
}
IMAGE_SOURCE="$IMAGE_OUT/puredarwin-rpi3.img"
[ -s "$IMAGE_SOURCE" ] || {
    echo "error: PureDarwin image derivation did not produce $IMAGE_SOURCE" >&2
    exit 1
}
IMAGE="$OUT_DIR/puredarwin-rpi3.img"
cp --reflink=auto --sparse=always "$IMAGE_SOURCE" "$IMAGE"

echo "+ building ARM64 U-Boot for the Raspberry Pi 3B+"
UBOOT_BUILD="$OUT_DIR/u-boot-build"
mkdir -p "$UBOOT_BUILD"
make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" rpi_arm64_defconfig

python3 - "$UBOOT_BUILD/.config" "$BOOT_COMMAND" "$UBOOT_DTB" <<'PYCFG'
import json
import pathlib
import re
import sys

config = pathlib.Path(sys.argv[1])
boot_command = sys.argv[2]
device_tree = sys.argv[3]
lines = config.read_text().splitlines()
values = {
    "CMD_BOOTEFI": "y",
    "EFI_LOADER": "y",
    "CMD_FAT": "y",
    "CMD_MMC": "y",
    "USE_BOOTCOMMAND": "y",
    "BOOTDELAY": "1",
    "DEFAULT_DEVICE_TREE": json.dumps(device_tree),
    "BOOTCOMMAND": json.dumps(boot_command),
}
for symbol, value in values.items():
    pattern = re.compile(rf"^(?:# )?CONFIG_{re.escape(symbol)}(?:=.*| is not set)$")
    lines = [line for line in lines if not pattern.match(line)]
    lines.append(f"CONFIG_{symbol}={value}")
config.write_text("\n".join(lines) + "\n")
PYCFG

make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" olddefconfig
for expected in \
    'CONFIG_CMD_BOOTEFI=y' \
    'CONFIG_EFI_LOADER=y' \
    'CONFIG_CMD_FAT=y' \
    'CONFIG_CMD_MMC=y' \
    'CONFIG_USE_BOOTCOMMAND=y' \
    "CONFIG_DEFAULT_DEVICE_TREE=\"$UBOOT_DTB\""; do
    grep -Fxq "$expected" "$UBOOT_BUILD/.config" || {
        echo "error: U-Boot configuration lost required setting: $expected" >&2
        exit 1
    }
done
grep -Fq 'BOOTAA64.EFI' "$UBOOT_BUILD/.config" || {
    echo "error: U-Boot default boot command does not reference BOOTAA64.EFI" >&2
    exit 1
}
make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" \
    -j"$(getconf _NPROCESSORS_ONLN)" u-boot.bin
[ -s "$UBOOT_BUILD/u-boot.bin" ] || {
    echo "error: U-Boot did not produce u-boot.bin" >&2
    exit 1
}
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq 'BOOTAA64.EFI' || {
    echo "error: U-Boot binary does not contain the EFI boot command" >&2
    exit 1
}
strings "$UBOOT_BUILD/u-boot.bin" | grep -Fq 'bootefi' || {
    echo "error: U-Boot binary does not contain bootefi" >&2
    exit 1
}
cp "$UBOOT_BUILD/u-boot.bin" "$OUT_DIR/u-boot.bin"

echo "+ fetching pinned Raspberry Pi firmware"
for asset in bootcode.bin start.elf fixup.dat; do
    curl --fail --location --silent --show-error \
        "https://raw.githubusercontent.com/raspberrypi/firmware/$FIRMWARE_COMMIT/boot/$asset" \
        --output "$FIRMWARE_DIR/$asset"
    [ -s "$FIRMWARE_DIR/$asset" ] || {
        echo "error: firmware asset is empty: $asset" >&2
        exit 1
    }
done

cat > "$OUT_DIR/config.txt" <<'CONFIG'
arm_64bit=1
kernel=u-boot.bin
enable_uart=1
hdmi_force_hotplug=1
disable_overscan=1
gpu_mem=128
CONFIG

echo "+ preparing Raspberry Pi bootable FAT partition"
# Raspberry Pi firmware needs a conventional FAT MBR entry. Keep GPT intact
# for xnu-loader and the Darwin root volume.
sgdisk --hybrid=1:EE "$IMAGE"
# sgdisk derives MBR type 0xEF from the GPT ESP GUID. The Pi 3 ROM expects
# FAT32-LBA type 0x0C in the first MBR slot, so correct that one type byte.
python3 - "$IMAGE" <<'PYMBR'
import pathlib
import sys

image = pathlib.Path(sys.argv[1])
with image.open("r+b") as disk:
    disk.seek(510)
    if disk.read(2) != b"\x55\xaa":
        raise SystemExit("error: hybrid MBR signature is missing")
    disk.seek(446)
    entry = bytearray(disk.read(16))
    if len(entry) != 16 or entry[4] not in (0x0B, 0x0C, 0xEF):
        raise SystemExit(f"error: unexpected first MBR partition type 0x{entry[4]:02x}")
    entry[4] = 0x0C
    disk.seek(446)
    disk.write(entry)
PYMBR
sgdisk -O "$IMAGE" | tee "$OUT_DIR/mbr-partitions.txt"
grep -Eqi '0C|0c' "$OUT_DIR/mbr-partitions.txt" || {
    echo "error: first MBR partition is not FAT32-LBA type 0x0C" >&2
    exit 1
}
ESP_START="$(sgdisk -i 1 "$IMAGE" | sed -n 's/.*First sector: *\([0-9][0-9]*\).*/\1/p')"
[ -n "$ESP_START" ] || {
    echo "error: cannot determine EFI System Partition offset" >&2
    exit 1
}
ESP_OFFSET_BYTES=$((ESP_START * 512))
ESP_SPEC="$IMAGE@@$ESP_OFFSET_BYTES"

mcopy -o -i "$ESP_SPEC" "$OUT_DIR/u-boot.bin" ::/u-boot.bin
mcopy -o -i "$ESP_SPEC" "$FIRMWARE_DIR/bootcode.bin" ::/bootcode.bin
mcopy -o -i "$ESP_SPEC" "$FIRMWARE_DIR/start.elf" ::/start.elf
mcopy -o -i "$ESP_SPEC" "$FIRMWARE_DIR/fixup.dat" ::/fixup.dat
mcopy -o -i "$ESP_SPEC" "$OUT_DIR/config.txt" ::/config.txt
mdir -i "$ESP_SPEC" ::/ | tee "$OUT_DIR/efi-partition.txt"
mdir -i "$ESP_SPEC" ::/EFI/BOOT/ | tee "$OUT_DIR/efi-boot-directory.txt"

for required in u-boot.bin bootcode.bin start.elf fixup.dat config.txt; do
    grep -Fqi "$required" "$OUT_DIR/efi-partition.txt" || {
        echo "error: FAT partition is missing $required" >&2
        exit 1
    }
done
for required in BOOTAA64.EFI kernel boot-args.txt; do
    grep -Fqi "$required" "$OUT_DIR/efi-boot-directory.txt" || {
        echo "error: EFI/BOOT is missing $required" >&2
        exit 1
    }
done

sgdisk -v "$IMAGE"
file "$IMAGE" | tee "$OUT_DIR/image-file-type.txt"
PD_SOURCE_REVISION="$(git -C "$PD_SRC" rev-parse HEAD)"
UBOOT_SOURCE_REVISION="$(git -C "$UBOOT_SRC" rev-parse HEAD)"

cat > "$OUT_DIR/README.txt" <<EOF
PureDarwin 2026.12.1 — Raspberry Pi 3B+ experimental image
==========================================================
Image: puredarwin-rpi3.img
Target: Raspberry Pi 3 Model B+ (BCM2837B0, ARM64)
Kernel: XNU 12377.121.6 BCM2837 RELEASE
Kernel Collection: board-specific BCM2837 boot KC
EFI application: EFI/BOOT/BOOTAA64.EFI (PureDarwin xnu-loader)
Root filesystem: ext4, generated by the PureDarwin image derivation
Bootloader: U-Boot ARM64, configured to launch BOOTAA64.EFI
Firmware: Raspberry Pi bootcode.bin, start.elf, fixup.dat and config.txt
PureDarwin source commit: $PD_SOURCE_REVISION
U-Boot source commit: $UBOOT_SOURCE_REVISION
Raspberry Pi firmware commit: $FIRMWARE_COMMIT

The image is experimental. No physical Raspberry Pi boot test is performed
by this build workflow. The BCM2837 SD storage KEXT and board handoff need
real-hardware validation. USB, Ethernet, Wi-Fi, Bluetooth, V3D/VCHIQ and
audio remain incomplete or unvalidated.

The default image targets Pi 3B+. Pi 3B and Pi 2 Model B v1.2 require
separate boot validation. Pi 2 v1.0/v1.1 is 32-bit and excluded.
Pi 4/BCM2711 requires a separate platform port.
EOF

cat > "$OUT_DIR/RELEASE_NOTES.md" <<EOF
## PureDarwin 2026.12.1 — Raspberry Pi 3B+ (experimental)

This prerelease contains a full disk image produced by the PureDarwin
\`image-arm64-bcm2837\` Nix derivation, with pinned Raspberry Pi firmware
and an ARM64 U-Boot build configured for the Pi 3B+.

### Installation
Write \`puredarwin-rpi3.img.xz\` to a microSD card (or write the raw
\`puredarwin-rpi3.img\` directly). This overwrites the target card.
Use a serial console for first-boot diagnostics.

### Validation limits
The CI build verifies the image derivation, U-Boot build, EFI files,
FAT partition contents and GPT consistency. It does not boot a physical
Raspberry Pi. Storage, board handoff and peripheral support remain
experimental; see README.txt for the current limitations.

Source revisions:
- PureDarwin: $PD_SOURCE_REVISION
- U-Boot: $UBOOT_SOURCE_REVISION
- Raspberry Pi firmware: $FIRMWARE_COMMIT
EOF

echo "+ compressing the image for the GitHub Release"
xz -T0 -z -k "$IMAGE"
sha256sum "$IMAGE" "$IMAGE.xz" "$OUT_DIR/u-boot.bin" > "$OUT_DIR/SHA256SUMS"

echo "PureDarwin 2026.12.1 Raspberry Pi 3B+ image ready:"
ls -lh "$IMAGE" "$IMAGE.xz" "$OUT_DIR/SHA256SUMS"
