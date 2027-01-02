#!/usr/bin/env bash
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: NOASSERTION
# Build the PureDarwin BCM2837 bootstrap image, then install Pi firmware and U-Boot.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PD_REPO_URL="${PD_REPO_URL:-https://github.com/PureDarwin/PureDarwin.git}"
PD_REF="${PD_REF:-main}"
PD_COMMIT="${PD_COMMIT:-bc192982c6630fb340769a385f0df447b0c4cb60}"
UBOOT_REPO_URL="${UBOOT_REPO_URL:-https://github.com/u-boot/u-boot.git}"
UBOOT_REF="${UBOOT_REF:-v2026.10}"
UBOOT_COMMIT="${UBOOT_COMMIT:-5508406582f6f7120dce0c4b3059819a41788db2}"
XNU_LOADER_REPO_URL="${XNU_LOADER_REPO_URL:-https://github.com/PureDarwin/xnu-loader.git}"
XNU_LOADER_REF="${XNU_LOADER_REF:-xnu-12377}"
XNU_LOADER_COMMIT="${XNU_LOADER_COMMIT:-19a56ca33705887a1eadf74b2a63bbb2d5c83d4e}"
FIRMWARE_COMMIT="${FIRMWARE_COMMIT:-9e4cd2592a1012a79b70e1abe6ed71953c4a0c37}"
# The Pi firmware selects one of these model-specific trees from the board revision.
FIRMWARE_DTBS=(
    bcm2710-rpi-2-b.dtb
    bcm2710-rpi-3-b.dtb
    bcm2710-rpi-3-b-plus.dtb
)
FIRMWARE_ASSETS=(bootcode.bin start.elf fixup.dat "${FIRMWARE_DTBS[@]}")
UBOOT_DTB="${UBOOT_DTB:-bcm2837-rpi-3-b}"
PD_SRC="${PD_SRC:-$ROOT/third_party/PureDarwin}"
UBOOT_SRC="${UBOOT_SRC:-$ROOT/third_party/u-boot}"
XNU_LOADER_SRC="${XNU_LOADER_SRC:-$ROOT/third_party/xnu-loader}"
OUT_DIR="${OUT_DIR:-$ROOT/build/puredarwin-2026-rpi3-boot}"
FIRMWARE_DIR="${FIRMWARE_DIR:-$ROOT/build/raspberrypi-firmware}"
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
BOOT_COMMAND='setenv kernel_addr_r 0x02000000; fatload mmc 0:1 ${kernel_addr_r} EFI/BOOT/BOOTAA64.EFI && test -n "${fdt_addr}" && bootefi ${kernel_addr_r} ${fdt_addr}'

for tool in git nix python3 make strings sgdisk sfdisk mcopy mdir fdtput curl sha256sum xz file; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "error: required tool '$tool' is not installed" >&2
        exit 1
    }
done
"${CROSS_COMPILE}gcc" --version >/dev/null 2>&1 || {
    echo "error: ${CROSS_COMPILE}gcc is required to build Raspberry Pi U-Boot" >&2
    exit 1
}

mkdir -p "$(dirname "$PD_SRC")" "$(dirname "$UBOOT_SRC")" "$(dirname "$XNU_LOADER_SRC")" "$ROOT/build"
# Validate output paths before creating them: an unsafe override must not even
# create directories outside the dedicated build tree. pathlib.resolve follows
# existing symlinks and normalizes not-yet-created descendants.
BUILD_ROOT="$(cd "$ROOT/build" && pwd -P)"
OUT_DIR="$(python3 -c 'import pathlib,sys; print(pathlib.Path(sys.argv[1]).resolve())' "$OUT_DIR")"
FIRMWARE_DIR="$(python3 -c 'import pathlib,sys; print(pathlib.Path(sys.argv[1]).resolve())' "$FIRMWARE_DIR")"
case "$OUT_DIR/" in
    "$BUILD_ROOT"/*) ;;
    *)
        echo "error: OUT_DIR must be a dedicated subdirectory of $BUILD_ROOT (got $OUT_DIR)" >&2
        exit 1
        ;;
esac
case "$FIRMWARE_DIR/" in
    "$BUILD_ROOT"/*) ;;
    *)
        echo "error: FIRMWARE_DIR must be a dedicated subdirectory of $BUILD_ROOT (got $FIRMWARE_DIR)" >&2
        exit 1
        ;;
esac
case "$OUT_DIR/" in
    "$FIRMWARE_DIR/"*)
        echo "error: OUT_DIR and FIRMWARE_DIR must not overlap" >&2
        exit 1
        ;;
esac
case "$FIRMWARE_DIR/" in
    "$OUT_DIR/"*)
        echo "error: OUT_DIR and FIRMWARE_DIR must not overlap" >&2
        exit 1
        ;;
esac
mkdir -p "$OUT_DIR" "$FIRMWARE_DIR"
# Re-resolve after creation so cleanup still uses canonical, verified paths.
OUT_DIR="$(cd "$OUT_DIR" && pwd -P)"
FIRMWARE_DIR="$(cd "$FIRMWARE_DIR" && pwd -P)"
case "$OUT_DIR/" in
    "$BUILD_ROOT"/*) ;;
    *)
        echo "error: OUT_DIR must be a dedicated subdirectory of $BUILD_ROOT (got $OUT_DIR)" >&2
        exit 1
        ;;
esac
case "$FIRMWARE_DIR/" in
    "$BUILD_ROOT"/*) ;;
    *)
        echo "error: FIRMWARE_DIR must be a dedicated subdirectory of $BUILD_ROOT (got $FIRMWARE_DIR)" >&2
        exit 1
        ;;
esac
case "$OUT_DIR/" in
    "$FIRMWARE_DIR/"*)
        echo "error: OUT_DIR and FIRMWARE_DIR must not overlap" >&2
        exit 1
        ;;
esac
case "$FIRMWARE_DIR/" in
    "$OUT_DIR/"*)
        echo "error: OUT_DIR and FIRMWARE_DIR must not overlap" >&2
        exit 1
        ;;
esac
# Absolute paths keep U-Boot and the Python config check pointed at the same
# build tree, including safe CI OUT_DIR overrides.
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
        local actual_origin
        actual_origin="$(git -C "$dest" remote get-url origin)"
        [ "$actual_origin" = "$url" ] || {
            echo "error: source checkout origin mismatch in $dest (expected $url, got $actual_origin)" >&2
            exit 1
        }
        git -C "$dest" fetch --tags origin "$ref"
    fi
    local actual_origin
    actual_origin="$(git -C "$dest" remote get-url origin)"
    [ "$actual_origin" = "$url" ] || {
        echo "error: cloned source origin mismatch in $dest (expected $url, got $actual_origin)" >&2
        exit 1
    }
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

# Pin the audited loader patch base; verify the upstream flake.lock revision separately below.
# Its BCM2837 target previously emitted only an empty synthetic /arm-io node,
# skipped the firmware FDT, and marked this physical board as a VM.
clone_or_verify "$XNU_LOADER_REPO_URL" "$XNU_LOADER_REF" "$XNU_LOADER_COMMIT" "$XNU_LOADER_SRC"
XNU_LOADER_DEVTREE_BLOB="$(git -C "$XNU_LOADER_SRC" rev-parse "$XNU_LOADER_COMMIT:src/devtree.c")"
# FindXnuWindow must use is_window_memory so EFI-reserved spin-table pages stay outside physBase/memSize.
python3 - "$XNU_LOADER_SRC/src/main.c" <<'PYMEM'
import pathlib
import sys

source = pathlib.Path(sys.argv[1]).read_text()
if "FindXnuWindow" not in source:
    raise SystemExit("xnu-loader must compute the ARM64 contiguous EFI RAM window")
start = source.find("static BOOLEAN is_window_memory")
end = source.find("\n}", start)
if start < 0 or end < 0:
    raise SystemExit("xnu-loader must expose the ARM64 EFI memory-window policy")
window_policy = source[start:end]
if "ctx->bs->GetMemoryMap" not in source or "EfiConventionalMemory" not in window_policy:
    raise SystemExit("xnu-loader must derive the XNU RAM window from the EFI memory map")
if "EfiReservedMemoryType" in window_policy:
    raise SystemExit("XNU managed RAM window must exclude EFI reserved memory")
if "g_xnu_window_hi = hi;" not in source or "arm64_physical_mem_size = g_xnu_window_hi - arm64_phys_base;" not in source:
    raise SystemExit("xnu-loader must bound ARM64 physBase/memSize to the contiguous EFI RAM window")
PYMEM
echo "xnu-loader pinned src/devtree.c blob: $XNU_LOADER_DEVTREE_BLOB"
git -C "$XNU_LOADER_SRC" show "$XNU_LOADER_COMMIT:src/devtree.c" | sed -n '10,18p'
if [ "$XNU_LOADER_DEVTREE_BLOB" != "5e6f1107a0629f6604490e161ac004df235a470e" ]; then
    echo "error: xnu-loader devtree.c blob differs from the audited patch base" >&2
    exit 1
fi
if ! git -C "$XNU_LOADER_SRC" grep -Fq 'XNU_LOADER_UART0_PHANDLE 0x7ff00001' "$XNU_LOADER_COMMIT" -- src/devtree.c; then
    echo "error: pinned xnu-loader source does not contain the expected UART0 phandle anchor" >&2
    exit 1
fi
grep -Fq '"rev": "6571c6efb88341f5ddcf888654decc72352a71e8"' "$PD_SRC/flake.lock" || {
    echo "error: xnu-loader pin differs from PureDarwin's locked input" >&2
    exit 1
}
[ "$XNU_LOADER_COMMIT" = "19a56ca33705887a1eadf74b2a63bbb2d5c83d4e" ] || {
    echo "error: BCM2837 loader patch requires the audited upstream xnu-loader revision" >&2
    exit 1
}

XNU_BOARD_PATCH="$ROOT/patches/puredarwin-bcm2837-xnu-board.patch"
XNU_CPUIC_PATCH="$ROOT/patches/puredarwin-bcm2837-xnu-cpuic.patch"
XNU_LOADER_PATCH="$ROOT/patches/puredarwin-bcm2837-xnu-loader.patch"
PD_NIX_IMAGE_PATCH="$ROOT/patches/puredarwin-bcm2837-nix-image.patch"
# The desktop's programs and libraries, in this order, over the image patch.
PD_DESKTOP_PATCHES=("$ROOT/patches/puredarwin-kernel-functions.patch"
    "$ROOT/patches/puredarwin-desktop-light.patch")
PD_DESKTOP_PATCHES_APPLIED=0
PD_USB_PATCH="$ROOT/patches/puredarwin-bcm2837-xnu-usb.patch"
PD_AUDIO_PATCH="$ROOT/patches/puredarwin-bcm2837-xnu-audio.patch"
PD_AUDIO_PATCH_APPLIED=0
PD_RADIO_PATCH="$ROOT/patches/puredarwin-bcm2837-xnu-radio.patch"
PD_RADIO_PATCH_APPLIED=0
# The display: flip pair and pointer plane, direct drawing, clocks. Applied last, over all the others.
PD_VIDEO_PATCH="$ROOT/patches/puredarwin-bcm2837-video.patch"
PD_VIDEO_PATCH_APPLIED=0
BCM_DISPLAY_DIR="$PD_SRC/src/Kernel/Extensions/Graphics/BCM2837Display"
BCM2837_DISPLAY_SOURCES=(
    iokit/BCM2837Display/BCM2837Display.cpp
    iokit/BCM2837Display/BCM2837Display.h
    iokit/BCM2837Display/BCM2837DisplayMath.h
)
# Whole files the video part adds to the PureDarwin tree: the decoder service, its recipe and the player.
VIDEO_OVERLAY="$ROOT/overlay/video"
mapfile -t VIDEO_OVERLAY_FILES < <(cd "$VIDEO_OVERLAY" && find . -type f | sed 's|^\./||' | sort)
UBOOT_SCREEN_PATCH="$ROOT/patches/u-boot-boot-screen.patch"
UBOOT_RNG_PATCH="$ROOT/patches/u-boot-bcm2835-rng.patch"
UBOOT_VIDEO_PATCH="$ROOT/patches/u-boot-video.patch"
UBOOT_LOGO="$ROOT/assets/boot/hexley.bmp"
UBOOT_SCREEN_APPLIED=0
[ -s "$XNU_BOARD_PATCH" ] || {
    echo "error: missing BCM2837 XNU board patch: $XNU_BOARD_PATCH" >&2
    exit 1
}
[ -s "$XNU_LOADER_PATCH" ] || {
    echo "error: missing BCM2837 xnu-loader patch: $XNU_LOADER_PATCH" >&2
    exit 1
}
[ -s "$XNU_CPUIC_PATCH" ] || {
    echo "error: missing BCM2837 XNU CPU interrupt-controller patch: $XNU_CPUIC_PATCH" >&2
    exit 1
}
[ -s "$PD_NIX_IMAGE_PATCH" ] || {
    echo "error: missing BCM2837-only PureDarwin Nix image patch: $PD_NIX_IMAGE_PATCH" >&2
    exit 1
}
[ -s "$PD_USB_PATCH" ] || {
    echo "error: missing BCM2837 DWC2/IOUSBFamily integration patch: $PD_USB_PATCH" >&2
    exit 1
}

XNU_BOARD_PATCH_APPLIED=0
XNU_CPUIC_PATCH_APPLIED=0
XNU_LOADER_PATCH_APPLIED=0
PD_NIX_IMAGE_PATCH_APPLIED=0
PD_USB_PATCH_APPLIED=0
BCM2837_IokitCopied=0
BCM2837_USB_COPIED=0
BCM_PLATFORM_DIR="$PD_SRC/src/Kernel/Extensions/Platform/PDArmPlatformExpert"
BCM_USB_DIR="$PD_SRC/src/Kernel/Extensions/USB/BCM2837DWC2"
BCM_AUDIO_DIR="$PD_SRC/src/Kernel/Extensions/Audio/BCM2837Audio"
BCM_WIRELESS_DIR="$PD_SRC/src/Kernel/Extensions/Wireless"
BCM2837_WIFI_SOURCES=(
    iokit/BCM43430Wifi/BCM43430Wifi.cpp
    iokit/BCM43430Wifi/BCM43430Wifi.h
    iokit/BCM43430Wifi/BCM43430WifiShared.h
)
BCM2837_BLUETOOTH_SOURCES=(
    iokit/BCM43430Bluetooth/BCM43430Bluetooth.cpp
    iokit/BCM43430Bluetooth/BCM43430Bluetooth.h
)
BCM2837_AUDIO_SOURCES=(
    iokit/BCM2837DMA/BCM2837DMA.cpp
    iokit/BCM2837DMA/BCM2837DMA.h
    iokit/BCM2837PWM/BCM2837PWM.cpp
    iokit/BCM2837PWM/BCM2837PWM.h
    iokit/BCM2837PWM/BCM2837PWMMath.h
    iokit/BCM2837PWMAudio/BCM2837PWMAudio.cpp
    iokit/BCM2837PWMAudio/BCM2837PWMAudio.h
    iokit/BCM2837HDMIAudio/BCM2837HDMIAudio.cpp
    iokit/BCM2837HDMIAudio/BCM2837HDMIAudio.h
    iokit/BCM2837VCHIQ/BCM2837VCHIQ.cpp
    iokit/BCM2837VCHIQ/BCM2837VCHIQ.h
    iokit/BCM2837VCHIQ/BCM2837VCHIQUAPI.h
    iokit/BCM2837VCHIQ/BCM2837VCHIQUserClient.cpp
    iokit/BCM2837VCHIQ/BCM2837VCHIQUserClient.h
    iokit/BCM2837VCHIQ/vchiq/vchiq.h
    iokit/BCM2837VCHIQ/vchiq/vchiq_arm.c
    iokit/BCM2837VCHIQ/vchiq/vchiq_arm.h
    iokit/BCM2837VCHIQ/vchiq/vchiq_cfg.h
    iokit/BCM2837VCHIQ/vchiq/vchiq_core.c
    iokit/BCM2837VCHIQ/vchiq/vchiq_core.h
    iokit/BCM2837VCHIQ/vchiq/vchiq_debugfs.h
    iokit/BCM2837VCHIQ/vchiq/vchiq_dev.c
    iokit/BCM2837VCHIQ/vchiq/vchiq_ioctl.h
    iokit/BCM2837VCHIQ/vchiq/vchiq_pagelist.h
    iokit/BCM2837VCHIQ/vchiq/vchiq_xnu.c
    iokit/BCM2837VCHIQ/vchiq/vchiq_xnu.h
    iokit/BCM2837VCHIQ/vchiq/vchiq_xnu_platform.h
)
BCM2837_IOKIT_SOURCES=(
    iokit/BCM2837LocalIntc/BCM2837LocalIntc.cpp
    iokit/BCM2837LocalIntc/BCM2837LocalIntc.h
    iokit/BCM2837InterruptController/BCM2837InterruptController.cpp
    iokit/BCM2837InterruptController/BCM2837InterruptController.h
    iokit/BCM2837ArmIO/BCM2837ArmIO.cpp
    iokit/BCM2837ArmIO/BCM2837ArmIO.h
    iokit/BCM2837ArmIO/BCM2837GPIO.h
    iokit/BCM2837ArmIO/BCM2837DeviceTree.h
    iokit/BCM2837ArmIO/BCM2837Firmware.h
    iokit/BCM2837ArmIO/BCM2837SDCardOwner.h
    iokit/BCM2837Mailbox/BCM2837Mailbox.cpp
    iokit/BCM2837Mailbox/BCM2837Mailbox.h
    iokit/BCM2837Mailbox/BCM2837BootHeader.h
    iokit/BCM2837Clock/BCM2837Clock.cpp
    iokit/BCM2837Clock/BCM2837Clock.h
    iokit/BCM2837SDHCI/BCM2837SDHCI.cpp
    iokit/BCM2837SDHCI/BCM2837SDHCI.h
    iokit/BCM2837SDHCI/BCM2837SDHCIDivider.h
    iokit/BCM2837SDHCI/BCM2837SDIODevice.cpp
    iokit/BCM2837SDHCI/BCM2837SDIODevice.h
    iokit/BCM2837SDHost/BCM2837SDHost.cpp
    iokit/BCM2837SDHost/BCM2837SDHost.h
)
BCM2837_USB_SOURCES=(
    iokit/BCM2837DWC2/BCM2837DWC2.cpp
    iokit/BCM2837DWC2/BCM2837DWC2.h
    iokit/BCM2837DWC2/BCM2837USBEnum.cpp
    iokit/BCM2837DWC2/BCM2837USBIsoc.cpp
    iokit/BCM2837DWC2/BCM2837USBController.cpp
    iokit/BCM2837DWC2/BCM2837USBController.h
    iokit/SMSC9514Ethernet/SMSC9514Ethernet.cpp
    iokit/SMSC9514Ethernet/SMSC9514Ethernet.h
    iokit/SMSC9514Ethernet/SMSC9514USBDriver.cpp
    iokit/SMSC9514Ethernet/SMSC9514USBDriver.h
    iokit/LAN7800Ethernet/LAN7800USBDriver.cpp
    iokit/LAN7800Ethernet/LAN7800USBDriver.h
    iokit/LAN7800Ethernet/LAN7800Ethernet.cpp
    iokit/LAN7800Ethernet/LAN7800Ethernet.h
)
BCM2837_IOKIT_DESTS=()
BCM2837_USB_DESTS=()
for source in "${BCM2837_IOKIT_SOURCES[@]}"; do
    BCM2837_IOKIT_DESTS+=("$BCM_PLATFORM_DIR/${source##*/}")
done
for source in "${BCM2837_USB_SOURCES[@]}"; do
    BCM2837_USB_DESTS+=("$BCM_USB_DIR/${source##*/}")
done
cleanup_temporary_patches() {
    # first, because it was applied last
    if [ "$PD_VIDEO_PATCH_APPLIED" -eq 1 ]; then
        for source in "${BCM2837_DISPLAY_SOURCES[@]}"; do
            rm -f "$BCM_DISPLAY_DIR/${source##*/}"
        done
        (cd "$PD_SRC" && git reset --quiet -- "${VIDEO_OVERLAY_FILES[@]}" && rm -f -- "${VIDEO_OVERLAY_FILES[@]}") >/dev/null 2>&1 || true
        git -C "$PD_SRC" reset --quiet -- "$BCM_DISPLAY_DIR" >/dev/null 2>&1 || true
        git -C "$PD_SRC" apply --reverse "$PD_VIDEO_PATCH" >/dev/null 2>&1 || true
        # index as the files now are: the desktop patches are taken back with --index
        git -C "$PD_SRC" apply --numstat "$PD_VIDEO_PATCH" 2>/dev/null | cut -f3 |
            while read -r source; do git -C "$PD_SRC" add -A -f -- "$source" >/dev/null 2>&1 || true; done
    fi
    if [ "$UBOOT_SCREEN_APPLIED" -eq 1 ]; then
        git -C "$UBOOT_SRC" checkout --quiet -- drivers/video drivers/rng include/video.h include/video_console.h arch/arm/mach-bcm283x/msg.c || true
        rm -f "$UBOOT_SRC/drivers/rng/bcm2835_rng.c"
    fi
    if [ "$BCM2837_USB_COPIED" -eq 1 ]; then
        git -C "$PD_SRC" reset --quiet -- "${BCM2837_USB_DESTS[@]}" >/dev/null 2>&1 || true
        rm -f "${BCM2837_USB_DESTS[@]}"
    fi
    if [ "$BCM2837_IokitCopied" -eq 1 ]; then
        git -C "$PD_SRC" reset --quiet -- "${BCM2837_IOKIT_DESTS[@]}" >/dev/null 2>&1 || true
        rm -f "${BCM2837_IOKIT_DESTS[@]}"
    fi
    if [ "$XNU_LOADER_PATCH_APPLIED" -eq 1 ]; then
        git -C "$XNU_LOADER_SRC" apply --reverse "$XNU_LOADER_PATCH" >/dev/null 2>&1 || true
    fi
    if [ "$XNU_CPUIC_PATCH_APPLIED" -eq 1 ]; then
        python3 "$ROOT/tools/apply_puredarwin_cpuic_patch.py" --reverse "$PD_SRC" "$XNU_CPUIC_PATCH" >/dev/null 2>&1 || true
    fi
    if [ "$PD_RADIO_PATCH_APPLIED" -eq 1 ]; then
        git -C "$PD_SRC" reset --quiet -- "$BCM_WIRELESS_DIR" src/Kernel/Extensions/CMakeLists.txt >/dev/null 2>&1 || true
        for source in "${BCM2837_WIFI_SOURCES[@]}" "${BCM2837_BLUETOOTH_SOURCES[@]}"; do
            rm -f "$BCM_WIRELESS_DIR/$(basename "$(dirname "$source")")/${source##*/}"
        done
        git -C "$PD_SRC" apply --reverse "$PD_RADIO_PATCH" >/dev/null 2>&1 || true
    fi
    if [ "$PD_AUDIO_PATCH_APPLIED" -eq 1 ]; then
        git -C "$PD_SRC" reset --quiet -- "$BCM_AUDIO_DIR" src/Kernel/Extensions/CMakeLists.txt >/dev/null 2>&1 || true
        for source in "${BCM2837_AUDIO_SOURCES[@]}"; do
            rm -f "$BCM_AUDIO_DIR/${source##*/}"
        done
        git -C "$PD_SRC" apply --reverse "$PD_AUDIO_PATCH" >/dev/null 2>&1 || true
    fi
    if [ "$PD_USB_PATCH_APPLIED" -eq 1 ]; then
        git -C "$PD_SRC" apply --reverse "$PD_USB_PATCH" >/dev/null 2>&1 || true
        git -C "$PD_SRC" reset --quiet -- \
            src/Kernel/Extensions/CMakeLists.txt \
            src/Kernel/Extensions/USB/BCM2837DWC2/CMakeLists.txt \
            src/Kernel/Extensions/USB/BCM2837DWC2/Info.plist \
            src/Kernel/Extensions/USB/IOUSBFamily/include/IOKit/usb/IOUSBController.h \
            src/Kernel/Extensions/USB/IOUSBFamily/IOUSBFamily/IOUSBController.cpp >/dev/null 2>&1 || true
    fi
    if [ "$XNU_BOARD_PATCH_APPLIED" -eq 1 ]; then
        git -C "$PD_SRC" apply --reverse "$XNU_BOARD_PATCH" >/dev/null 2>&1 || true
    fi
    while [ "$PD_DESKTOP_PATCHES_APPLIED" -gt 0 ]; do
        PD_DESKTOP_PATCHES_APPLIED=$((PD_DESKTOP_PATCHES_APPLIED - 1))
        git -C "$PD_SRC" apply --reverse --index "${PD_DESKTOP_PATCHES[$PD_DESKTOP_PATCHES_APPLIED]}" >/dev/null 2>&1 || true
    done
    if [ "$PD_NIX_IMAGE_PATCH_APPLIED" -eq 1 ]; then
        git -C "$PD_SRC" apply --reverse "$PD_NIX_IMAGE_PATCH" >/dev/null 2>&1 || true
        git -C "$PD_SRC" reset --quiet -- \
            nix/arm64.nix nix/image-contents.nix nix/system/arm64.nix \
            nix/system/images.nix nix/pkgs/toolchain/kc-arm64-bcm2837.nix nix/pkgs/toolchain/pd-cache-builder.nix \
            image.nix src/Userspace/Argon/argon-session/argon-session nix/image/fs-ext4.sh nix/image/launchd.sh nix/image/pi-report.sh nix/image/shared-cache.sh >/dev/null 2>&1 || true
        # the checkout was clean when this script started, so nothing is left staged
        git -C "$PD_SRC" reset --quiet >/dev/null 2>&1 || true
    fi
}
trap cleanup_temporary_patches EXIT

# Restrict the product image to BCM2837: matching RELEASE kernel/KC, only
# the common Darwin and Raspberry-relevant KEXT set, and no VIRT/PCI/other-SoC
# drivers. Keep the upstream checkout pinned; apply this local patch temporarily.
git -C "$PD_SRC" apply --ignore-space-change --verbose --check "$PD_NIX_IMAGE_PATCH"
git -C "$PD_SRC" apply --ignore-space-change "$PD_NIX_IMAGE_PATCH"
PD_NIX_IMAGE_PATCH_APPLIED=1
git -C "$PD_SRC" add -f \
    nix/arm64.nix nix/image-contents.nix nix/system/arm64.nix \
    nix/system/images.nix nix/pkgs/toolchain/kc-arm64-bcm2837.nix nix/pkgs/toolchain/pd-cache-builder.nix \
    image.nix src/Userspace/Argon/argon-session/argon-session nix/image/fs-ext4.sh nix/image/launchd.sh nix/image/pi-report.sh nix/image/shared-cache.sh
for patch in "${PD_DESKTOP_PATCHES[@]}"; do
    git -C "$PD_SRC" apply --index "$patch"
    PD_DESKTOP_PATCHES_APPLIED=$((PD_DESKTOP_PATCHES_APPLIED + 1))
done
python3 - "$PD_SRC/nix/arm64.nix" "$PD_SRC/nix/image-contents.nix" "$PD_SRC/nix/pkgs/toolchain/kc-arm64-bcm2837.nix" <<'PY'
import pathlib
import re
import sys

arm64, image, kc = (pathlib.Path(p).read_text() for p in sys.argv[1:])
start = arm64.index("  kextsArm64Build = mkPureDarwinBuild ({")
end = arm64.index("  # ARM64 minimal mirrors", start)
kexts = arm64[start:end]
for forbidden in (
    "IOVirtIO", "RavynAHCI", "IONVME", "PDTegra",
    "PDSun50i", "PDQcom", "PDPowerVR", "PDSun60i", "PDArmPCI",
    "PDEcamPCI", "RavynHDAudio", "PDE1000", "PDFBSD",
):
    if forbidden in kexts:
        raise SystemExit(f"non-BCM2837 KEXT remains in the Pi image set: {forbidden}")
required_targets = (
    "PDArmPlatformExpert", "IOStorageFamily", "IONetworkingFamily.kext",
    "IOHIDFamily.kext", "ext4.kext", "Ext4FileSystemDriver.kext",
    "IOGraphicsFamily.kext", "IOGOPFramebuffer.kext", "IOUSBFamily",
    "BCM2837DWC2", "PDIOSurface.kext", "IOAudioFamily.kext", "BCM2837Audio.kext",
    "IO80211Family.kext", "BCM43430Wifi.kext", "PDUSBBluetooth.kext", "BCM43430Bluetooth.kext",
    "PDDiskImages2.kext", "PDLifs.kext", "hfs.kext", "apfs.kext", "cd9660.kext", "PDUSBNCM.kext",
    "PDUSBAudio.kext", "PDUSBVideo.kext",
)
for required in required_targets:
    if f'"{required}"' not in kexts:
        raise SystemExit(f"required Darwin/Pi CMake target missing from image set: {required}")

install_start = arm64.index("    installKextNames = [", start)
install_end = arm64.index("    ];", install_start)
install_names = arm64[install_start:install_end]
for required in (
    "PDArmPlatformExpert.kext", "BCM2837DWC2.kext", "IOStorageFamily.kext",
    "IONetworkingFamily.kext", "IOHIDFamily.kext",
    "ext4.kext", "Ext4FileSystemDriver.kext",
    "IOGraphicsFamily.kext", "IOGOPFramebuffer.kext", "PDIOSurface.kext",
    "BCM2837Audio.kext", "IO80211Family.kext", "BCM43430Wifi.kext", "PDUSBBluetooth.kext", "BCM43430Bluetooth.kext",
):
    if f'"{required}"' not in install_names:
        raise SystemExit(f"required Pi KEXT install name missing from image composition: {required}")
if ('extraCmakeFlags = (kextsOnlyArgs xnuHeadersArm64Build).extraCmakeFlags' not in kexts
        or '++ [ "-DPD_ENABLE_BCM2837=ON" ];' not in kexts):
    raise SystemExit("Pi KEXT build does not append the BCM2837 option after common Nix flags")
if "kernel = kernelArm64Bcm2837Build;" not in arm64:
    raise SystemExit("Pi base system does not carry the BCM2837 RELEASE kernel")
export_start = arm64.rfind("in" + chr(10) + "{")
if export_start < 0 or "splitBaseSystemArm64Bcm2837Minimal" not in arm64[export_start:]:
    raise SystemExit("BCM2837 base system is defined but not exported by nix/arm64.nix")
if "baseSystem = splitBaseSystemArm64Bcm2837Minimal;" not in image:
    raise SystemExit("Pi image is not using its BCM2837-specific base system")
loader_binding = (
    "xnuLoaderArm64Bcm2837 = makeXnuLoaderHostBuild "
    "xnu-loader.packages.${system}.arm64 pkgs.pkgsCross.aarch64-multiplatform;"
)
if loader_binding not in image:
    raise SystemExit("Pi image does not define the BCM2837-specific ARM64 xnu-loader derivation")
pi_image_start = image.index("imageArm64Bcm2837Build =")
pi_image_end = image.index("imageArm64VirtMinimalReleaseBuild", pi_image_start)
pi_image = image[pi_image_start:pi_image_end]
if "xnuLoader = xnuLoaderArm64Bcm2837;" not in pi_image:
    raise SystemExit("Pi image is not using the BCM2837-specific EFI loader")
if "xnuLoader = xnuLoaderArm64;" in pi_image:
    raise SystemExit("Pi image still uses the generic ARM64/QEMU EFI loader")
# XNU looks for the collection header at ARM64_KC_BASE. Without it arm_init skips
# every chained fixup and the kernel dies before it has a console.
if "-kc-base fffffff006000000" not in kc:
    raise SystemExit("BCM2837 boot KC must be linked at xnu's ARM64_KC_BASE")
if "${kernelSource}/src/Kernel/xnu/config/System.kext/PlugIns" not in kc:
    raise SystemExit("BCM2837 boot KC must take the codeless KPI bundles from the XNU source tree")
# kc-builder resolves symbols only against kexts listed earlier.
kc_order = [m.group(1) for m in re.finditer(r'-kext "\$KEXTS/([A-Za-z0-9]+)\.kext"', kc)]
for library, user in (
    ("IOStorageFamily", "PDArmPlatformExpert"), ("IOStorageFamily", "ext4"),
    ("IOStorageFamily", "Ext4FileSystemDriver"),
    ("IOUSBFamily", "BCM2837DWC2"), ("IONetworkingFamily", "BCM2837DWC2"),
    ("PDArmPlatformExpert", "BCM2837DWC2"), ("IOUSBFamily", "IOUSBHIDDriver"),
    ("IOAudioFamily", "BCM2837Audio"), ("IOAudioFamily", "PDUSBAudio"), ("IOUSBFamily", "PDUSBAudio"),
    ("IOHIDFamily", "IOUSBHIDDriver"), ("PDArmPlatformExpert", "BCM2837Audio"),
    ("IONetworkingFamily", "IO80211Family"), ("IO80211Family", "BCM43430Wifi"),
    ("PDArmPlatformExpert", "BCM43430Wifi"), ("IOUSBFamily", "PDUSBBluetooth"),
    ("IOStorageFamily", "PDDiskImages2"), ("HFSEncodings", "hfs"), ("apfs", "ApfsFileSystemDriver"),
    ("IONetworkingFamily", "PDUSBNCM"), ("IOUSBFamily", "PDUSBNCM"), ("IOUSBFamily", "PDUSBVideo"), ("ext4", "cd9660"), ("ext4", "PDLifs"),
    ("PDUSBBluetooth", "BCM43430Bluetooth"), ("PDArmPlatformExpert", "BCM43430Bluetooth"),
    # IOPCIFamily is only a library here: IOGraphicsFamily links against it.
    ("IOPCIFamily", "IOGraphicsFamily"), ("IOGraphicsFamily", "IOGOPFramebuffer"),
):
    if library not in kc_order or user not in kc_order or kc_order.index(library) > kc_order.index(user):
        raise SystemExit(f"BCM2837 boot KC must link {library} before {user}")
for required in (
    '-kext "$KEXTS/corecrypto.kext"',
    '-kext "$KEXTS/pthread.kext"',
    '-kext "$KEXTS/amfi.kext"',
    '-kext "$KEXTS/Sandbox.kext"',
    '-kext "$KEXTS/IONetworkingFamily.kext"',
    '-kext "$KEXTS/IOUSBFamily.kext"',
    '-kext "$KEXTS/IOHIDFamily.kext"',
    '-kext "$KEXTS/IOUSBCompositeDriver.kext"',
    '-kext "$KEXTS/IOUSBHIDDriver.kext"',
    '-kext "$KEXTS/AppleUSBMergeNub.kext"',
    '-kext "$KEXTS/BCM2837DWC2.kext"',
    '-kext "$KEXTS/PDIOSurface.kext"',
):
    if required not in kc:
        raise SystemExit(f"BCM2837 boot KC is missing required USB/network KEXT: {required}")
print("validated BCM2837 base kernel, KEXT set, and boot KC composition")

# The desktop is upstream's Argon session (AppKit, neuswc, launchd job), drawn
# by the CPU: the Pi image takes upstream's packages and only sets ARGON_GFX.
if "argonDesktopBcm2837Arm64Packages" not in pi_image:
    raise SystemExit("Pi image does not install the PureDarwin Argon desktop")
for required in ("argonDesktopBcm2837Arm64Packages", "argonDesktopArm64Packages",
                 "argonDesktopRootExtrasArm64", "ARGON_GFX=cpu",
                 "bluetoothArm64Build", "raspberryPiRadioFirmware", "brcmfmac43455-sdio.bin", "BCM4345C0.hcd"):
    if required not in arm64:
        raise SystemExit(f"nix/arm64.nix lacks the desktop contract: {required}")
PY
echo "+ Raspberry Pi-only PureDarwin Nix image composition applied"

expect_pinned_blob() {
    local path="$1" expected="$2" actual
    actual="$(git -C "$PD_SRC" rev-parse "HEAD:$path")"
    if [ "$actual" != "$expected" ]; then
        echo "error: pinned source blob mismatch for $path: expected $expected, got $actual" >&2
        return 1
    fi
}
expect_pinned_blob "src/Kernel/xnu/pexpert/arm/pe_serial.c" "f7b9616b953faa04fe3b31285311e6330e5766d7"
expect_pinned_blob "src/Kernel/xnu/osfmk/vm/vm_compressor.c" "e9a562ad13e2482abd92ed4c125cdf21fabe5039"
expect_pinned_blob "src/Kernel/Extensions/Platform/PDArmPlatformExpert/PDArmCPU.cpp" "0857f8b0e07d8b6dcd20f3f579d8ad5fdbc84045"
expect_pinned_blob "src/Kernel/xnu/pexpert/pexpert/arm64/BCM2837.h" "9a0eac057ac4cbbaafae53c5a632fae281f99335"
git -C "$PD_SRC" apply --ignore-space-change --verbose --check "$XNU_BOARD_PATCH"
echo "+ XNU board patch preflight passed"
git -C "$PD_SRC" apply --ignore-space-change "$XNU_BOARD_PATCH"
echo "+ XNU board patch applied"
XNU_BOARD_PATCH_APPLIED=1
git -C "$PD_SRC" apply --check "$PD_USB_PATCH"
git -C "$PD_SRC" apply "$PD_USB_PATCH"
PD_USB_PATCH_APPLIED=1
git -C "$PD_SRC" add -f \
    src/Kernel/Extensions/CMakeLists.txt \
    src/Kernel/Extensions/USB/BCM2837DWC2/CMakeLists.txt \
    src/Kernel/Extensions/USB/BCM2837DWC2/Info.plist \
    src/Kernel/Extensions/USB/IOUSBFamily/include/IOKit/usb/IOUSBController.h \
    src/Kernel/Extensions/USB/IOUSBFamily/IOUSBFamily/IOUSBController.cpp
python3 "$ROOT/tools/apply_puredarwin_cpuic_patch.py" "$PD_SRC" "$XNU_CPUIC_PATCH"
echo "+ XNU CPUIC patch applied"
XNU_CPUIC_PATCH_APPLIED=1
git -C "$XNU_LOADER_SRC" apply --unidiff-zero --ignore-whitespace --verbose --check "$XNU_LOADER_PATCH"
echo "+ xnu-loader patch preflight passed"
git -C "$XNU_LOADER_SRC" apply --unidiff-zero --ignore-whitespace "$XNU_LOADER_PATCH"
echo "+ xnu-loader patch applied"
XNU_LOADER_PATCH_APPLIED=1

# Keep the platform expert limited to the bus, interrupt, mailbox and SDHCI
# providers; USB/UIM and Ethernet live in their own dependency-ordered KEXT.
BCM2837_IokitCopied=1
for source in "${BCM2837_IOKIT_SOURCES[@]}"; do
    [ -s "$ROOT/$source" ] || { echo "error: missing BCM2837 platform source: $source" >&2; exit 1; }
    cp "$ROOT/$source" "$BCM_PLATFORM_DIR/${source##*/}"
done
mkdir -p "$BCM_USB_DIR"
BCM2837_USB_COPIED=1
for source in "${BCM2837_USB_SOURCES[@]}"; do
    [ -s "$ROOT/$source" ] || { echo "error: missing BCM2837 USB/Ethernet source: $source" >&2; exit 1; }
    cp "$ROOT/$source" "$BCM_USB_DIR/${source##*/}"
done
# The headphone jack: IOAudioFamily and coreaudiod are upstream's.
git -C "$PD_SRC" apply --check "$PD_AUDIO_PATCH"
git -C "$PD_SRC" apply "$PD_AUDIO_PATCH"
PD_AUDIO_PATCH_APPLIED=1
for source in "${BCM2837_AUDIO_SOURCES[@]}"; do
    [ -s "$ROOT/$source" ] || { echo "error: missing BCM2837 audio source: $source" >&2; exit 1; }
    cp "$ROOT/$source" "$BCM_AUDIO_DIR/${source##*/}"
done
git -C "$PD_SRC" add -f "$BCM_AUDIO_DIR"
# The radio of the 3B and 3B+: Wi-Fi on IO80211Family, Bluetooth as a
# PDUSBBluetooth, so the menus and daemons are upstream's.
git -C "$PD_SRC" apply --check "$PD_RADIO_PATCH"
git -C "$PD_SRC" apply "$PD_RADIO_PATCH"
PD_RADIO_PATCH_APPLIED=1
for source in "${BCM2837_WIFI_SOURCES[@]}" "${BCM2837_BLUETOOTH_SOURCES[@]}"; do
    [ -s "$ROOT/$source" ] || { echo "error: missing BCM2837 radio source: $source" >&2; exit 1; }
    cp "$ROOT/$source" "$BCM_WIRELESS_DIR/$(basename "$(dirname "$source")")/${source##*/}"
done
git -C "$PD_SRC" add -f "$BCM_WIRELESS_DIR" src/Kernel/Extensions/CMakeLists.txt
# The display, over everything above.
git -C "$PD_SRC" apply --check "$PD_VIDEO_PATCH"
git -C "$PD_SRC" apply "$PD_VIDEO_PATCH"
PD_VIDEO_PATCH_APPLIED=1
for source in "${BCM2837_DISPLAY_SOURCES[@]}"; do
    [ -s "$ROOT/$source" ] || { echo "error: missing BCM2837 display source: $source" >&2; exit 1; }
    cp "$ROOT/$source" "$BCM_DISPLAY_DIR/${source##*/}"
done
git -C "$PD_SRC" apply --numstat "$PD_VIDEO_PATCH" | cut -f3 | (cd "$PD_SRC" && xargs git add -f --)
git -C "$PD_SRC" add -f "$BCM_DISPLAY_DIR"
[ "${#VIDEO_OVERLAY_FILES[@]}" -gt 0 ] || { echo "error: no files in $VIDEO_OVERLAY" >&2; exit 1; }
for source in "${VIDEO_OVERLAY_FILES[@]}"; do
    # new files only: a change to one of PureDarwin's own belongs in the patch
    if git -C "$PD_SRC" cat-file -e "HEAD:$source" 2>/dev/null; then
        echo "error: PureDarwin has its own $source" >&2; exit 1
    fi
    install -Dm"$(stat -c %a "$VIDEO_OVERLAY/$source")" "$VIDEO_OVERLAY/$source" "$PD_SRC/$source"
done
git -C "$PD_SRC" add -f -- "${VIDEO_OVERLAY_FILES[@]}"
for package in pdmmaldecArm64Build ffmpegBcm2837Arm64Build videoPlayerBcm2837Arm64Build; do
    sed -n '/  argonDesktopBcm2837Arm64Packages = /,/\];/p' "$PD_SRC/nix/arm64.nix" | grep -Fq "$package" || {
        echo "error: $package is missing from the BCM2837 image" >&2; exit 1;
    }
done
grep -Fq 'BCM2837VCHIQUserClient' "$BCM_AUDIO_DIR/Info.plist" || {
    echo "error: programs cannot reach the video chip: no user client in BCM2837Audio" >&2; exit 1;
}
grep -Fq 'class BCM2837Framebuffer : public IOGOPFramebuffer' "$BCM_DISPLAY_DIR/BCM2837Display.h" || {
    echo "error: the display driver must be an IOGOPFramebuffer, so that the screen works without it" >&2; exit 1;
}
for list in buildTargets installKextNames; do
    sed -n '/  kextsArm64Build = mkPureDarwinBuild/,/# ARM64 minimal mirrors/p' "$PD_SRC/nix/arm64.nix" |
        sed -n "/$list = \[/,/\];/p" | grep -Fq '"BCM2837Display.kext"' || {
        echo "error: BCM2837Display.kext is missing from $list" >&2; exit 1;
    }
done
python3 - "$PD_SRC/nix/pkgs/toolchain/kc-arm64-bcm2837.nix" <<'PY'
import pathlib, re, sys
order = re.findall(r'-kext "\$KEXTS/([A-Za-z0-9]+)\.kext"', pathlib.Path(sys.argv[1]).read_text())
for library in ("IOGraphicsFamily", "IOGOPFramebuffer", "PDArmPlatformExpert"):
    if order.index(library) > order.index("BCM2837Display"):
        raise SystemExit(f"BCM2837 boot KC must link {library} before BCM2837Display")
PY
grep -Fq 'class BCM43430Wifi : public IO80211Controller' "$BCM_WIRELESS_DIR/BCM43430Wifi/BCM43430Wifi.h" || {
    echo "error: the Wi-Fi driver must be an IO80211Controller, what the Wi-Fi menu drives" >&2; exit 1;
}
grep -Fq 'class BCM43430Bluetooth : public PDUSBBluetooth' "$BCM_WIRELESS_DIR/BCM43430Bluetooth/BCM43430Bluetooth.h" || {
    echo "error: the Bluetooth driver must be a PDUSBBluetooth, what pdbluetoothd opens" >&2; exit 1;
}
# Nix's git flake source only includes files known to the index; stage all
# temporary copied platform and USB sources so CMake can see them.
git -C "$PD_SRC" add -f "${BCM2837_IOKIT_DESTS[@]}" "${BCM2837_USB_DESTS[@]}"

# The pinned IOUSBController is synchronous. Ensure its short-packet API patch
# is staged in the Nix git input, and that the active controller uses the
# matching base-class contract and completes the IOKit nub lifecycle.
USB_CONTROLLER_HEADER="src/Kernel/Extensions/USB/IOUSBFamily/include/IOKit/usb/IOUSBController.h"
USB_CONTROLLER_CPP="src/Kernel/Extensions/USB/IOUSBFamily/IOUSBFamily/IOUSBController.cpp"
for api_path in "$USB_CONTROLLER_HEADER" "$USB_CONTROLLER_CPP"; do
    git -C "$PD_SRC" diff --cached --name-only -- "$api_path" | grep -Fxq "$api_path" || {
        echo "error: USB UIM API patch is not staged for the Nix input: $api_path" >&2
        exit 1
    }
done
grep -Fq 'IOByteCount *actualLength' "$PD_SRC/$USB_CONTROLLER_HEADER" || {
    echo "error: IOUSBController actual-length UIM overload is missing" >&2; exit 1;
}
grep -Fq 'false, &actualLength' "$PD_SRC/$USB_CONTROLLER_CPP" || {
    echo "error: IOUSBController::Read does not propagate actual USB IN length" >&2; exit 1;
}
grep -Fq 'class BCM2837USBController : public IOUSBController' "$BCM_USB_DIR/BCM2837USBController.h" || {
    echo "error: active BCM2837 controller does not match PureDarwin's IOUSBController ABI" >&2; exit 1;
}
grep -Fq 'nub->start(this)' "$BCM_USB_DIR/BCM2837USBController.cpp" || {
    echo "error: enumerated IOUSBDevice nub is not started before registration" >&2; exit 1;
}
grep -Fq 'IOReturn transferStage(DWC2Endpoint' "$BCM_USB_DIR/BCM2837DWC2.h" || {
    echo "error: DWC2 single-stage transfer declaration is missing from the active header" >&2; exit 1;
}
if grep -Fq 'kIOUSBHighSpeedSplitError' "$BCM_USB_DIR/BCM2837DWC2.cpp"; then
    echo "error: DWC2 uses an Apple-only USB error code absent from pinned PureDarwin" >&2
    exit 1
fi
grep -Fq 'LAN7800USBDriver' "$BCM_USB_DIR/Info.plist" || {
    echo "error: LAN7800 USB personality is missing" >&2; exit 1;
}
grep -Fq '<string>SMSC9514USBDriver</string>' "$BCM_USB_DIR/Info.plist" || {
    echo "error: LAN9514 USB personality (Pi 2B, 3B) is missing" >&2; exit 1;
}
grep -Fq 'BCM2837USBController.cpp' "$BCM_USB_DIR/CMakeLists.txt" || {
    echo "error: BCM2837 synchronous USB controller is not in the KEXT target" >&2; exit 1;
}

git -C "$PD_SRC" ls-files --error-unmatch "src/Kernel/xnu/config/MASTER.arm64.bcm2837" >/dev/null
echo "+ verified upstream BCM2837 kernel profile"
grep -Fq 'BCM2837LocalIntc.cpp' "$BCM_PLATFORM_DIR/CMakeLists.txt" || { echo "error: CMakeLists missing BCM2837LocalIntc.cpp" >&2; exit 1; }
grep -Fq 'BCM2837InterruptController.cpp' "$BCM_PLATFORM_DIR/CMakeLists.txt" || { echo "error: CMakeLists missing BCM2837InterruptController.cpp" >&2; exit 1; }
grep -Fq 'BCM2837ArmIO.cpp' "$BCM_PLATFORM_DIR/CMakeLists.txt" || { echo "error: CMakeLists missing BCM2837ArmIO.cpp" >&2; exit 1; }
grep -Fq 'BCM2837Mailbox.cpp' "$BCM_PLATFORM_DIR/CMakeLists.txt" || { echo "error: CMakeLists missing BCM2837Mailbox.cpp" >&2; exit 1; }
grep -Fq 'BCM2837Clock.cpp' "$BCM_PLATFORM_DIR/CMakeLists.txt" || { echo "error: CMakeLists missing BCM2837Clock.cpp" >&2; exit 1; }
grep -Fq 'BCM2837SDHCI.cpp' "$BCM_PLATFORM_DIR/CMakeLists.txt" || { echo "error: CMakeLists missing BCM2837SDHCI.cpp" >&2; exit 1; }
grep -Fq 'BCM2837SDHost.cpp' "$BCM_PLATFORM_DIR/CMakeLists.txt" || { echo "error: CMakeLists missing BCM2837SDHost.cpp, the boot card's controller" >&2; exit 1; }
grep -Fq '<string>sdhost</string>' "$BCM_PLATFORM_DIR/Info.plist" || { echo "error: Info.plist missing the sdhost personality" >&2; exit 1; }
grep -Fq 'BCM2837SDIODevice.cpp' "$BCM_PLATFORM_DIR/CMakeLists.txt" || { echo "error: CMakeLists missing BCM2837SDIODevice.cpp" >&2; exit 1; }
grep -Fq 'IOStorageFamily/include' "$BCM_PLATFORM_DIR/CMakeLists.txt" || { echo "error: CMakeLists missing IOStorageFamily headers" >&2; exit 1; }
if grep -Eq 'BCM2837DWC2|SMSC9514|LAN7800|IOUSBFamily|IONetworkingFamily' "$BCM_PLATFORM_DIR/CMakeLists.txt" "$BCM_PLATFORM_DIR/Info.plist"; then
    echo "error: USB/network drivers must not be coupled into the platform expert KEXT" >&2
    exit 1
fi
grep -Fq 'option(PD_ENABLE_BCM2837' "$PD_SRC/src/Kernel/Extensions/CMakeLists.txt" || { echo "error: missing BCM2837-only CMake option" >&2; exit 1; }
grep -Fq 'if(PD_ENABLE_BCM2837 AND PUREDARWIN_ARM64)' "$PD_SRC/src/Kernel/Extensions/CMakeLists.txt" || { echo "error: DWC2 KEXT must be conditionally built for BCM2837 ARM64 only" >&2; exit 1; }
for usb_source in BCM2837DWC2.cpp BCM2837USBEnum.cpp BCM2837USBIsoc.cpp BCM2837USBController.cpp SMSC9514Ethernet.cpp SMSC9514USBDriver.cpp LAN7800USBDriver.cpp LAN7800Ethernet.cpp; do
    grep -Fq "$usb_source" "$BCM_USB_DIR/CMakeLists.txt" || { echo "error: dedicated BCM2837DWC2 KEXT missing source $usb_source" >&2; exit 1; }
done
grep -Fq 'class BCM2837USBController : public IOUSBController' "$BCM_USB_DIR/BCM2837USBController.h" || { echo "error: DWC2 bridge must implement the pinned synchronous IOUSBController API" >&2; exit 1; }
for uim_method in UIMOpenPipe UIMClosePipe UIMAbortPipe UIMClearPipeStall UIMDeviceRequest UIMReadWrite; do
    grep -Fq "BCM2837USBController::$uim_method" "$BCM_USB_DIR/BCM2837USBController.cpp" || { echo "error: synchronous DWC2 UIM method missing: $uim_method" >&2; exit 1; }
done
grep -Fq 'CreateAndConfigureDevice(' "$BCM_USB_DIR/BCM2837USBController.cpp" || { echo "error: DWC2 bridge must use the pinned IOUSBController device publication path" >&2; exit 1; }
grep -Fq 'IOUSBFamilyHeaders' "$BCM_USB_DIR/CMakeLists.txt" || { echo "error: DWC2 KEXT must consume IOUSBFamily headers" >&2; exit 1; }
grep -Fq 'IONetworkingFamily/shim-include' "$BCM_USB_DIR/CMakeLists.txt" || { echo "error: DWC2 KEXT missing IONetworkingFamily headers" >&2; exit 1; }
grep -Fq 'target_compile_definitions(BCM2837DWC2 PRIVATE __PRIVATE_SPI__)' "$BCM_USB_DIR/CMakeLists.txt" || { echo "error: DWC2 KEXT must use IONetworkingFamily's __PRIVATE_SPI__ vtable" >&2; exit 1; }
grep -Fq 'add_dependencies(BCM2837DWC2 IOUSBFamily IONetworkingFamily.kext PDArmPlatformExpert)' "$BCM_USB_DIR/CMakeLists.txt" || { echo "error: DWC2 KEXT dependency order is incomplete" >&2; exit 1; }
grep -Fq 'BCM2837LocalIntc' "$BCM_PLATFORM_DIR/Info.plist" || { echo "error: Info.plist missing BCM2837LocalIntc personality" >&2; exit 1; }
grep -Fq 'BCM2837InterruptController' "$BCM_PLATFORM_DIR/Info.plist" || { echo "error: Info.plist missing BCM2837InterruptController personality" >&2; exit 1; }
grep -Fq 'BCM2837ArmIO' "$BCM_PLATFORM_DIR/Info.plist" || { echo "error: Info.plist missing BCM2837ArmIO personalities" >&2; exit 1; }
grep -Fq '<string>arm-io</string>' "$BCM_PLATFORM_DIR/Info.plist" || { echo "error: Info.plist missing the synthetic arm-io bus personality" >&2; exit 1; }
if grep -Fq '<string>soc</string>' "$BCM_PLATFORM_DIR/Info.plist"; then
    echo "error: firmware simple-bus soc must be enumerated by PDArmPlatformExpert, not BCM2837ArmIO" >&2
    exit 1
fi
grep -Fq 'BCM2837SDHCI' "$BCM_PLATFORM_DIR/Info.plist" || { echo "error: Info.plist missing BCM2837SDHCI personality" >&2; exit 1; }
grep -Fq 'com.apple.iokit.IOStorageFamily' "$BCM_PLATFORM_DIR/Info.plist" || { echo "error: Info.plist missing IOStorageFamily dependency" >&2; exit 1; }
grep -Fq '<string>org.puredarwin.kext.BCM2837DWC2</string>' "$BCM_USB_DIR/Info.plist" || { echo "error: DWC2 KEXT bundle identifier is missing" >&2; exit 1; }
grep -Fq 'org.puredarwin.iokit.IOUSBFamily' "$BCM_USB_DIR/Info.plist" || { echo "error: DWC2 KEXT missing IOUSBFamily dependency" >&2; exit 1; }
grep -Fq 'com.apple.iokit.IONetworkingFamily' "$BCM_USB_DIR/Info.plist" || { echo "error: DWC2 KEXT missing IONetworkingFamily dependency" >&2; exit 1; }
grep -Fq 'org.puredarwin.kext.PDArmPlatformExpert' "$BCM_USB_DIR/Info.plist" || { echo "error: DWC2 KEXT missing platform mailbox provider dependency" >&2; exit 1; }
grep -Fq '<string>BCM2837DWC2</string>' "$BCM_USB_DIR/Info.plist" || { echo "error: DWC2 KEXT personality is missing" >&2; exit 1; }
grep -Fq '<string>LAN7800USBDriver</string>' "$BCM_USB_DIR/Info.plist" || { echo "error: DWC2 KEXT missing Pi 3B+ LAN7800 personality" >&2; exit 1; }
grep -Fq '<integer>30720</integer>' "$BCM_USB_DIR/Info.plist" || { echo "error: LAN7800 product match must be USB 0424:7800" >&2; exit 1; }
grep -Fq 'uint32_t appleHub = 0;' "$ROOT/iokit/BCM2837DWC2/BCM2837DWC2.cpp" || { echo "error: legacy AppleUSBHub boot argument compatibility check is missing" >&2; exit 1; }
grep -Fq 'fAppleHub = false;' "$ROOT/iokit/BCM2837DWC2/BCM2837DWC2.cpp" || { echo "error: DWC2 must retain sole bus-enumeration ownership while AppleUSBHub is absent" >&2; exit 1; }
grep -Fq '<string>raspberrypi,2-model-b-rev2</string>' "$BCM_PLATFORM_DIR/Info.plist" || { echo "error: Info.plist does not match Raspberry Pi 2 Model B v1.2" >&2; exit 1; }
grep -Fq '<string>raspberrypi,3-model-b</string>' "$BCM_PLATFORM_DIR/Info.plist" || { echo "error: Info.plist does not match Raspberry Pi 3 Model B" >&2; exit 1; }
grep -Fq '<string>raspberrypi,3-model-b-plus</string>' "$BCM_PLATFORM_DIR/Info.plist" || { echo "error: Info.plist does not match Raspberry Pi 3 Model B+" >&2; exit 1; }
if grep -Eq 'raspberrypi,model-zero|AppleARM|<string>ACPI</string>' "$BCM_PLATFORM_DIR/Info.plist"; then
    echo "error: non-Raspberry platform match remains in the BCM2837 product Info.plist" >&2
    exit 1
fi
grep -Fq 'BCM2837LocalIntc::sendIPI' "$BCM_PLATFORM_DIR/PDArmCPU.cpp"
grep -Fq 'pd_bcm2837_spin_table' "$BCM_PLATFORM_DIR/PDArmCPU.cpp"

# Verify the board, compiler, and kernel-config profiles agree on BCM2837.
BCM_BOARD_CONFIG="$PD_SRC/src/Kernel/xnu/pexpert/pexpert/arm64/board_config.h"
BCM_BOARD_HEADER="$PD_SRC/src/Kernel/xnu/pexpert/pexpert/arm64/BCM2837.h"
BCM_MACHINE_FLAGS="$PD_SRC/src/Kernel/xnu/cmake/MakeInc.def.in"
BCM_KERNEL_PROFILE="$PD_SRC/src/Kernel/xnu/config/MASTER.arm64.bcm2837"
BCM_ARM64_FILES="$PD_SRC/src/Kernel/xnu/osfmk/conf/files.arm64"
# Use XNU's existing ARM64 common source groups for the BCM2837 kernel.
# Do not add a separate SoC source group for code already covered by ARM64.
python3 - "$BCM_KERNEL_PROFILE" "$PD_SRC/src/Kernel/xnu/osfmk/conf/files.arm64" "$PD_SRC/src/Kernel/xnu/config/MASTER" "$PD_SRC/src/Kernel/xnu/pexpert/arm/pe_serial.c" "$PD_SRC/src/Kernel/xnu/pexpert/pexpert/arm/protos.h" "$PD_SRC/src/Kernel/xnu/osfmk/arm64/start.s" "$PD_SRC/src/Kernel/Extensions/Platform/PDArmPlatformExpert/PDArmCPU.cpp" <<'PYARM'
import pathlib
import re
import sys

profile, files, master, serial, arm_protos, start, cpu = (pathlib.Path(p).read_text() for p in sys.argv[1:])
if not re.search(r"^#\s*ARM_EXTRAS_BASE\s*=\s*\[\s*nos_arm_pmap\s+nos_arm_asm\s*\]\s*$", profile, re.M):
    raise SystemExit("BCM2837 must use the established XNU nos_arm_pmap/nos_arm_asm source groups")
required = {
    "osfmk/arm/pmap/pmap.c": "nos_arm_pmap",
    "osfmk/arm/pmap/pmap_cs.c": "nos_arm_pmap",
    "osfmk/arm/pmap/pmap_data.c": "nos_arm_pmap",
    "osfmk/arm/pmap/pmap_iommu.c": "nos_arm_pmap",
    "osfmk/arm/pmap/pmap_misc.c": "nos_arm_pmap",
    "osfmk/arm/pmap/pmap_ppl_interface.c": "nos_arm_pmap",
    "osfmk/arm64/caches_asm.s": "nos_arm_asm",
    "osfmk/arm64/locore.s": "nos_arm_asm",
    "osfmk/arm64/iofilter_asm.s": "nos_arm_asm",
    "osfmk/arm64/iofilter.c": "nos_arm_asm",
    "osfmk/arm64/gxf_exceptions.s": "nos_arm_asm",
    "osfmk/arm64/start.s": "nos_arm_asm",
    "osfmk/arm64/pinst.s": "nos_arm_asm",
    "osfmk/arm64/cswitch.s": "nos_arm_asm",
    "osfmk/arm64/machine_routines_asm.s": "nos_arm_asm",
    "osfmk/arm/machine_routines_apple.c": "nos_arm_asm",
    "osfmk/arm64/pcb.c": "nos_arm_asm",
}
for source, group in required.items():
    if not any(source in line and "optional" in line and group in line
               for line in files.splitlines()):
        raise SystemExit(f"XNU files.arm64 does not map {source} to {group}")
if "brcm,bcm2835-aux-uart" not in serial or "bcm2837_miniuart_setup" not in serial:
    raise SystemExit("BCM2837 pe_serial.c must initialize the AUX mini-UART console")
if "AUX_MU_BAUD" not in serial or "clock-frequency" not in serial or "current-speed" not in serial:
    raise SystemExit("BCM2837 mini-UART clock/baud programming is incomplete")
if "reg_size == 2 * sizeof(uint64_t)" not in serial or "reg_size == 2 * sizeof(uint32_t)" not in serial or "BCM2837_PERIPHERAL_BUS_BASE" not in serial or "aux_phys_offset" not in serial:
    raise SystemExit("BCM2837 mini-UART must accept the loader's 64-bit /arm-io reg and raw FDT 32-bit bus tuple")
if "SERIAL_BCM2837_MINIUART" not in serial or "SERIAL_BCM2837_MINIUART" not in arm_protos:
    raise SystemExit("BCM2837 mini-UART serial device ID is missing from ARM pexpert headers")
if "PD_BCM2837_ENABLE_TIMER_FIQ" not in start or "MOV64\tx10, 0x40000040" not in start:
    raise SystemExit("BCM2837 QA7 generic-timer FIQ route is missing from XNU early startup")
if not re.search(r"LEXT\(_start\)[\s\S]{0,100}PD_BCM2837_ENABLE_TIMER_FIQ", start):
    raise SystemExit("BCM2837 timer FIQ must be routed before the primary CPU enters start_first_cpu")
if not re.search(r"start_cpu:[\s\S]{0,100}PD_BCM2837_ENABLE_TIMER_FIQ", start):
    raise SystemExit("BCM2837 timer FIQ must be routed for secondary CPUs before arm_init_cpu")
if "PDArmCPUInterruptController::registerInterrupt" not in cpu or "IOCPUInterruptController::registerInterrupt" not in cpu:
    raise SystemExit("BCM2837 CPUIC must register QA7 vectors without the stock all-CPUs boot barrier")
if "pd_platform_is_bcm2837()" not in cpu or "IOUnlock(vector->interruptLock)" not in cpu:
    raise SystemExit("BCM2837 nonblocking CPUIC registration is missing its guarded vector-lock path")
if "BCM2837_ARM" in master or "optional bcm2837_arm" in files:
    raise SystemExit("remove the non-upstream BCM2837_ARM source group; use XNU's existing ARM groups")
PYARM
python3 - "$BCM_BOARD_CONFIG" "$BCM_BOARD_HEADER" <<'PYBCM'
import pathlib
import sys

board_config, board_header = (pathlib.Path(p).read_text() for p in sys.argv[1:])
start = board_config.index("#ifdef ARM64_BOARD_CONFIG_BCM2837")
end_marker = "#endif  /* ARM64_BOARD_CONFIG_BCM2837 */"
end = board_config.index(end_marker, start) + len(end_marker)
profile = board_config[start:end]
for item in (
    "#include <pexpert/arm64/BCM2837.h>",
    "#define MAX_L2_CLINE",
    "#define MAX_CPUS",
    "#define MAX_CPU_CLUSTERS",
):
    if item not in profile:
        raise SystemExit(f"upstream BCM2837 board profile is missing {item}")
for item in (
    "#undef USE_APPLEARMSMP",
    "#define BCM2837",
    "#define ARM_ARCH_TIMER",
    "#define __ARM_ARCH__",
    "#define __ARM_VMSA__",
    "#define __ARM_VFP__",
    "#define __ARM_COHERENT_CACHE__",
    "#define __ARM_DEBUG__",
):
    if item not in board_header:
        raise SystemExit(f"BCM2837 Cortex-A53 header is missing {item}")
for item in (
    "apple_arm64_common.h",
    "APPLE_ARM64_ARCH_FAMILY",
    "__ARM_COHERENT_IO__",
    "__ARM_V8_CRYPTO_EXTENSIONS__",
    "AIC.h",
):
    if item in board_header:
        raise SystemExit(f"BCM2837 Cortex-A53 header must not advertise {item}")
PYBCM
grep -Fq 'MACHINE_FLAGS_ARM64_BCM2837 = -DARM64_BOARD_CONFIG_BCM2837 -DCURRENT_MACHINE_CONFIG_LC=$(CURRENT_MACHINE_CONFIG_LC) -mcpu=cortex-a53' "$BCM_MACHINE_FLAGS"
# Validate the upstream ARM64 source groups and profile against their actual XNU 12377 contracts.
# This profile intentionally reuses nos_arm_pmap/nos_arm_asm and does not invent
# a BCM2837-only source group or a CPU counter group absent from the upstream tree.
grep -Fq '#  ARM_EXTRAS_BASE = [ nos_arm_pmap nos_arm_asm ]' "$BCM_KERNEL_PROFILE"
grep -Fq '#  PERF_DBG_BASE =  [ mach_kdp config_serial_kdp kperf kpc ]' "$BCM_KERNEL_PROFILE"
grep -Fq 'options   NOS_ARM_PMAP' "$PD_SRC/src/Kernel/xnu/config/MASTER"
grep -Fq 'options   NOS_ARM_ASM' "$PD_SRC/src/Kernel/xnu/config/MASTER"
# XNU 12377 selects the BCM2837 board through MACHINE_FLAGS_ARM64_BCM2837;
# doconf does not use the obsolete SOC_CONFIG compiler define.
grep -Fq 'defined (BCM2837)' "$PD_SRC/src/Kernel/xnu/osfmk/arm64/proc_reg.h"

echo "+ checking out pinned U-Boot source"
clone_or_verify "$UBOOT_REPO_URL" "$UBOOT_REF" "$UBOOT_COMMIT" "$UBOOT_SRC"
UBOOT_RPI_SOURCE="$UBOOT_SRC/board/raspberrypi/rpi/rpi.c"
if ! grep -Fq '*fdtp = (void *)fw_dtb_pointer;' "$UBOOT_RPI_SOURCE"; then
    echo "error: U-Boot must hand the firmware-provided FDT to the EFI boot path" >&2
    exit 1
fi
if ! grep -Fq 'efi_add_memory_map(0, CONFIG_RPI_EFI_NR_SPIN_PAGES << EFI_PAGE_SHIFT' "$UBOOT_RPI_SOURCE"; then
    echo "error: U-Boot must reserve the firmware CPU spin-table pages in its EFI memory map" >&2
    exit 1
fi
if ! grep -Fq 'config RPI_EFI_NR_SPIN_PAGES' "$UBOOT_SRC/board/raspberrypi/rpi/Kconfig"; then
    echo "error: pinned U-Boot is missing the EFI spin-table reservation setting" >&2
    exit 1
fi
[ -f "$UBOOT_SRC/configs/rpi_arm64_defconfig" ] || {
    echo "error: U-Boot is missing rpi_arm64_defconfig" >&2
    exit 1
}
[ -f "$UBOOT_SRC/arch/arm/dts/$UBOOT_DTB.dts" ] || {
    echo "error: U-Boot is missing the selected device tree: $UBOOT_DTB" >&2
    exit 1
}
# The Raspberry Pi board code exports the firmware-provided FDT as fdt_addr.
# bootefi must receive that FDT; fdtcontroladdr is only U-Boot's internal tree.
grep -Fq 'env_set_hex("fdt_addr", (ulong)gd->fdt_blob)' "$UBOOT_SRC/board/raspberrypi/rpi/rpi.c" || {
    echo "error: pinned U-Boot does not export its firmware-backed FDT as fdt_addr" >&2
    exit 1
}
grep -Fq 'fdt_addr = hextoul(argv[fdt_arg], NULL);' "$UBOOT_SRC/cmd/bootefi.c" || {
    echo "error: pinned U-Boot bootefi does not accept the explicit FDT address argument" >&2
    exit 1
}
case "$BOOT_COMMAND" in
    *'bootefi ${kernel_addr_r} ${fdt_addr}'*) ;;
    *) echo "error: bootefi must receive the firmware-backed fdt_addr explicitly" >&2; exit 1 ;;
esac

SYSTEM="${NIX_SYSTEM:-$(nix eval --impure --raw --expr builtins.currentSystem)}"
[ "$SYSTEM" = "x86_64-linux" ] || {
    echo "error: this release workflow currently requires x86_64-linux, got $SYSTEM" >&2
    exit 1
}

echo "+ building the PureDarwin BCM2837 bootstrap disk image with Nix"
NIX_BUILD_LOG="$OUT_DIR/nix-build.log"
NIX_FAILURE_LOG="$OUT_DIR/nix-build-failure.log"
rm -f "$NIX_BUILD_LOG" "$NIX_FAILURE_LOG"
if ! nix build -L --fallback --no-link --print-out-paths --override-input xnu-loader "path:$XNU_LOADER_SRC" "$PD_SRC#packages.$SYSTEM.image-arm64-bcm2837" >"$NIX_BUILD_LOG" 2>&1; then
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
# kc-builder points an unresolved symbol at panic(): the first call to one brings
# the machine down, long after the boot. Only the upstream families' own may
# remain: IOUSBFamily declares virtual methods of IOUSBDevice and IOUSBInterface
# that it never defines and no kext here calls, a debug flag, a report nobody
# asks for, and hibernation's decompressor.
if grep 'BIND UNRESOLVED' "$NIX_BUILD_LOG" |
    grep -v -E '(__ZN11IOUSBDevice[0-9A-Z][A-Za-z0-9_]*|__ZN14IOUSBInterface[0-9A-Z][A-Za-z0-9_]*|__ZN11IOUSBPipeV29metaClassE|_gUSBStackDebugFlags|IOFramebuffer14diagnoseReport[A-Za-z0-9_]*|_lzvn_decode)$'; then
    echo "error: the kernel collection has unresolved symbols" >&2
    exit 1
fi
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
# Nix store outputs are immutable (typically mode 0444); the hybrid-MBR and
# FAT population steps below must modify this private working copy.
chmod u+w "$IMAGE"

echo "+ building ARM64 U-Boot with the shared BCM2837 Pi 3B control-DTB profile; firmware FDT selects the actual board"
# Boot screen: seven full-screen stripes, then Hexley where U-Boot had its logo.
UBOOT_SCREEN_APPLIED=1
git -C "$UBOOT_SRC" apply "$UBOOT_SCREEN_PATCH"
# The board's random number generator, for the seed the loader gives the kernel.
git -C "$UBOOT_SRC" apply "$UBOOT_RNG_PATCH"
git -C "$UBOOT_SRC" apply "$UBOOT_VIDEO_PATCH"
cp "$UBOOT_LOGO" "$UBOOT_SRC/drivers/video/u_boot_logo.bmp"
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
    "BOOTDELAY": "0",
    "DEFAULT_DEVICE_TREE": json.dumps(device_tree),
    "RPI_EFI_NR_SPIN_PAGES": "1",
    "RNG_BCM2835": "y",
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
    'CONFIG_RPI_EFI_NR_SPIN_PAGES=1' \
    'CONFIG_RNG_BCM2835=y' \
    'CONFIG_EFI_RNG_PROTOCOL=y' \
    'CONFIG_CMD_FAT=y' \
    'CONFIG_CMD_MMC=y' \
    'CONFIG_VIDEO_LOGO=y' \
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
# The Build line of the boot header, until the kernel writes its own.
make -C "$UBOOT_SRC" O="$UBOOT_BUILD" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" \
    KCFLAGS="-DPD_BUILD='\"$(git -C "$ROOT" rev-parse --short=12 HEAD)\"'" \
    -j"$(getconf _NPROCESSORS_ONLN)" u-boot.bin
# grep reads the binary itself: "strings | grep -q" fails at random under
# pipefail, when grep exits on the first match and strings takes a SIGPIPE.
[ -s "$UBOOT_BUILD/u-boot.bin" ] || {
    echo "error: U-Boot did not produce u-boot.bin" >&2
    exit 1
}
grep -aFq 'BOOTAA64.EFI' "$UBOOT_BUILD/u-boot.bin" || {
    echo "error: U-Boot binary does not contain the EFI boot command" >&2
    exit 1
}
grep -aFq 'bootefi' "$UBOOT_BUILD/u-boot.bin" || {
    echo "error: U-Boot binary does not contain bootefi" >&2
    exit 1
}
cp "$UBOOT_BUILD/u-boot.bin" "$OUT_DIR/u-boot.bin"

echo "+ fetching pinned Raspberry Pi firmware"
for asset in "${FIRMWARE_ASSETS[@]}"; do
    firmware_tmp="$FIRMWARE_DIR/.$asset.download"
    downloaded=0
    # Both URLs address the same immutable upstream firmware commit. The CDN
    # fallback avoids making a transient raw.githubusercontent.com 503 fatal.
    for firmware_url in \
        "https://raw.githubusercontent.com/raspberrypi/firmware/$FIRMWARE_COMMIT/boot/$asset" \
        "https://cdn.jsdelivr.net/gh/raspberrypi/firmware@$FIRMWARE_COMMIT/boot/$asset"; do
        rm -f "$firmware_tmp"
        if curl --fail --location --silent --show-error \
            --retry 2 --retry-all-errors --retry-delay 3 --retry-max-time 60 \
            "$firmware_url" --output "$firmware_tmp" && [ -s "$firmware_tmp" ]; then
            downloaded=1
            break
        fi
    done
    if [ "$downloaded" -ne 1 ]; then
        rm -f "$firmware_tmp"
        echo "error: unable to fetch pinned Raspberry Pi firmware asset from upstream and CDN: $asset ($FIRMWARE_COMMIT)" >&2
        exit 1
    fi
    mv "$firmware_tmp" "$FIRMWARE_DIR/$asset"
done

# The firmware must be able to select a real model-specific FDT before U-Boot.
for dtb in "${FIRMWARE_DTBS[@]}"; do
    dtb_type="$(file -b "$FIRMWARE_DIR/$dtb")"
    case "$dtb_type" in
        "Device Tree Blob"*) ;;
        *) echo "error: firmware asset is not a valid Device Tree Blob: $dtb ($dtb_type)" >&2; exit 1 ;;
    esac
done

# The firmware's trees leave the PWM off, and xnu-loader rightly drops the nodes
# that are off. Linux plays through the firmware instead (brcm,bcm2835-audio);
# here BCM2837PWM drives the block behind the headphone jack itself.
BOARD_DTB_DIR="$OUT_DIR/dtb"
rm -rf "$BOARD_DTB_DIR"
mkdir -p "$BOARD_DTB_DIR"
for dtb in "${FIRMWARE_DTBS[@]}"; do
    cp "$FIRMWARE_DIR/$dtb" "$BOARD_DTB_DIR/$dtb"
    fdtput -t s "$BOARD_DTB_DIR/$dtb" /soc/pwm@7e20c000 status okay
done

# Nothing in the system asks the firmware for speed, so without force_turbo the
# cores stay at 600 MHz: it gives the board's own maximum (900 MHz on the 2B,
# 1.2 GHz on the 3B, 1.4 GHz on the 3B+) without overclocking, and the firmware
# still slows down when hot or short of power. The core clock is fixed because
# the mini-UART and the card's clock derive from it: 250 MHz on the 2B, the 400
# of the 3B and 3B+.
cat > "$OUT_DIR/config.txt" <<'CONFIG'
arm_64bit=1
kernel=u-boot.bin
enable_uart=1
force_turbo=1
[pi2]
core_freq=250
core_freq_min=250
[pi3]
core_freq=400
core_freq_min=400
[all]
hdmi_force_hotplug=1
hdmi_blanking=1
disable_overscan=1
disable_splash=1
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
for asset in "${FIRMWARE_ASSETS[@]}"; do
    mcopy -o -i "$ESP_SPEC" "$FIRMWARE_DIR/$asset" "::/$asset"
done
for dtb in "${FIRMWARE_DTBS[@]}"; do
    mcopy -o -i "$ESP_SPEC" "$BOARD_DTB_DIR/$dtb" "::/$dtb"
done
mcopy -o -i "$ESP_SPEC" "$OUT_DIR/config.txt" ::/config.txt
mdir -i "$ESP_SPEC" ::/ | tee "$OUT_DIR/efi-partition.txt"
mdir -i "$ESP_SPEC" ::/EFI/BOOT/ | tee "$OUT_DIR/efi-boot-directory.txt"

# mdir may render 8.3 aliases with a space instead of a dot (for example,
# "u-boot bin"). Verify the actual long-name entries by reading them back.
for required in u-boot.bin "${FIRMWARE_ASSETS[@]}" config.txt; do
    case "$required" in
        u-boot.bin) expected="$OUT_DIR/u-boot.bin" ;;
        config.txt) expected="$OUT_DIR/config.txt" ;;
        *.dtb) expected="$BOARD_DTB_DIR/$required" ;;
        *) expected="$FIRMWARE_DIR/$required" ;;
    esac
    verify="$OUT_DIR/.fat-verify-$required"
    mcopy -o -i "$ESP_SPEC" "::/$required" "$verify"
    cmp -s "$expected" "$verify" || {
        rm -f "$verify"
        echo "error: FAT contents differ from the expected file: $required" >&2
        exit 1
    }
    rm -f "$verify"
done
for required in BOOTAA64.EFI kernel boot-args.txt; do
    verify="$OUT_DIR/.fat-verify-$required"
    mcopy -o -i "$ESP_SPEC" "::/EFI/BOOT/$required" "$verify"
    [ -s "$verify" ] || {
        rm -f "$verify"
        echo "error: EFI/BOOT is missing or has an empty file: $required" >&2
        exit 1
    }
    rm -f "$verify"
done

sgdisk -v "$IMAGE"
file "$IMAGE" | tee "$OUT_DIR/image-file-type.txt"
PD_SOURCE_REVISION="$(git -C "$PD_SRC" rev-parse HEAD)"
UBOOT_SOURCE_REVISION="$(git -C "$UBOOT_SRC" rev-parse HEAD)"

cat > "$OUT_DIR/README.txt" <<EOF
PureDarwin 2026.12.1 — Raspberry Pi BCM2837 boot-chain image (experimental)
=======================================================================
Image: puredarwin-rpi3.img
Target family: Pi 2 Model B v1.2, Pi 3 Model B, Pi 3 Model B+ (BCM2837/BCM2837B0, ARM64)
U-Boot control-DTB profile: BCM2837 Raspberry Pi 3 Model B (shared boot profile; firmware FDT identifies the actual board)
Kernel: XNU 12377.121.6 BCM2837 RELEASE
Kernel Collection: upstream PureDarwin BCM2837 boot KC
EFI application: EFI/BOOT/BOOTAA64.EFI (PureDarwin xnu-loader)
Root filesystem: ext4, generated by the PureDarwin image derivation
Bootloader: U-Boot ARM64, configured to launch BOOTAA64.EFI
Firmware: bootcode.bin, start.elf, fixup.dat, config.txt and model-selected DTBs (Pi 2B, Pi 3B, Pi 3B+)
PureDarwin source commit: $PD_SOURCE_REVISION
U-Boot source commit: $UBOOT_SOURCE_REVISION
Raspberry Pi firmware commit: $FIRMWARE_COMMIT

IMPORTANT: this image boots to PureDarwin's Argon desktop under QEMU raspi3b
(CI runs tools/qemu_boot_test.py on it). This exact image has not been booted
on a physical Raspberry Pi; an earlier one reached a shell on a Pi 3B+.
The first login asks for a new password for "User", typed twice. It carries the BCM2837 interrupt
controllers, mailbox, SDHOST and Arasan SD drivers, the DWC2 USB host with
LAN9514 and LAN7800 Ethernet, USB keyboards and mice, configd and AppKit. The
CPU draws the desktop; there is no GPU acceleration. LAN7800 was exercised
only against an emulated chip and LAN9514 never. Wi-Fi, Bluetooth, PWM audio,
VCHIQ and V3D are not in it.

The product target is Pi 2 Model B v1.2/v1.3, Pi 3 Model B and Pi 3 Model B+. The FAT boot partition contains the Pi 2B, Pi 3B and Pi 3B+ firmware DTBs; start.elf selects the matching board tree and U-Boot passes that firmware FDT to EFI/XNU. Physical boot validation remains pending on every revision.
EOF

cat > "$OUT_DIR/RELEASE_NOTES.md" <<EOF
## PureDarwin 2026.12.1 — Raspberry Pi BCM2837 boot-chain image (experimental)

This artifact packages the pinned PureDarwin \`image-arm64-bcm2837\`
Nix output with Raspberry Pi firmware and ARM64 U-Boot. The FAT boot partition includes the Pi 2B, Pi 3B and Pi 3B+ firmware DTBs; start.elf selects the correct model-specific tree and U-Boot passes that firmware FDT to EFI/XNU. Pi 2 v1.2/v1.3, Pi 3B and Pi 3B+ each still require physical boot validation.

### Scope and limitations
Boots to the Argon desktop (AppKit, drawn by the CPU) under QEMU raspi3b,
checked by CI. Includes SD, USB host, USB keyboard and mouse, HDMI and serial
console, LAN9514/LAN7800 drivers and configd. This image was not tested on a
physical board. LAN7800 was tested against an emulated chip, LAN9514 not at
all. Wi-Fi, Bluetooth, PWM audio, VCHIQ and V3D are not included.

Source revisions:
- PureDarwin: $PD_SOURCE_REVISION
- U-Boot: $UBOOT_SOURCE_REVISION
- Raspberry Pi firmware: $FIRMWARE_COMMIT
EOF

echo "+ compressing the image for the GitHub Release"
xz -T0 -z -k "$IMAGE"

# Record the exact inputs and board-coverage boundary beside every image.
# The manifest deliberately distinguishes a successful build from physical
# validation; no hardware result is inferred from CI.
IMAGE_SHA256="$(sha256sum "$IMAGE" | awk '{print $1}')"
IMAGE_XZ_SHA256="$(sha256sum "$IMAGE.xz" | awk '{print $1}')"
UBOOT_SHA256="$(sha256sum "$OUT_DIR/u-boot.bin" | awk '{print $1}')"
cat > "$OUT_DIR/BUILD-MANIFEST.txt" <<EOF
PureDarwin Raspberry Pi build provenance
========================================
Product release: 2026.12.1
Darwin version: 25.5.0
XNU version: 12377.121.6
Architecture: ARM64
Image profile: BCM2837 / BCM2837B0 Raspberry Pi
Image: puredarwin-rpi3.img
Image SHA-256: $IMAGE_SHA256
Compressed image: puredarwin-rpi3.img.xz
Compressed image SHA-256: $IMAGE_XZ_SHA256
U-Boot binary SHA-256: $UBOOT_SHA256

Pinned source inputs
--------------------
PureDarwin repository: $PD_REPO_URL
PureDarwin ref: $PD_REF
PureDarwin commit: $PD_SOURCE_REVISION
xnu-loader repository: $XNU_LOADER_REPO_URL
xnu-loader ref: $XNU_LOADER_REF
xnu-loader commit: $XNU_LOADER_COMMIT
U-Boot repository: $UBOOT_REPO_URL
U-Boot ref: $UBOOT_REF
U-Boot commit: $UBOOT_SOURCE_REVISION
Raspberry Pi firmware commit: $FIRMWARE_COMMIT

Local integration patch SHA-256
-------------------------------
$(cd "$ROOT" && sha256sum patches/puredarwin-bcm2837-xnu-board.patch patches/puredarwin-bcm2837-xnu-cpuic.patch patches/puredarwin-bcm2837-xnu-loader.patch patches/puredarwin-bcm2837-nix-image.patch patches/puredarwin-kernel-functions.patch patches/puredarwin-desktop-light.patch patches/puredarwin-bcm2837-xnu-usb.patch patches/puredarwin-bcm2837-xnu-audio.patch patches/puredarwin-bcm2837-xnu-radio.patch patches/puredarwin-bcm2837-video.patch patches/u-boot-boot-screen.patch patches/u-boot-video.patch patches/u-boot-bcm2835-rng.patch assets/boot/hexley.bmp)

Firmware/DTB inputs
-------------------
$(cd "$FIRMWARE_DIR" && sha256sum "${FIRMWARE_ASSETS[@]}")

Hardware coverage (not inferred from build)
--------------------------------------------
Pi 2 Model B v1.1 (BCM2836/ARMv7): NOT SUPPORTED BY THIS ARM64 IMAGE; separate 32-bit port required.
Pi 2 Model B v1.2/v1.3: NOT PHYSICALLY VALIDATED.
Pi 3 Model B (BCM2837/BCM2837B0): NOT PHYSICALLY VALIDATED.
Pi 3 Model B+: NOT PHYSICALLY VALIDATED.
Boot, root mount, SMP, SD, shell and Argon desktop: tested by CI under QEMU raspi3b only.
LAN7800 Ethernet: tested by CI against an emulated chip only. LAN9514: included, NOT TESTED.
Wi-Fi, Bluetooth, audio and VCHIQ/V3D: NOT INCLUDED.
CI is not a substitute for UART logs or physical-board tests.
EOF

sha256sum "$IMAGE" "$IMAGE.xz" "$OUT_DIR/u-boot.bin" "$OUT_DIR/BUILD-MANIFEST.txt" "${FIRMWARE_ASSETS[@]/#/$FIRMWARE_DIR/}" > "$OUT_DIR/SHA256SUMS"

echo "PureDarwin 2026.12.1 Raspberry Pi BCM2837 image ready:"
ls -lh "$IMAGE" "$IMAGE.xz" "$OUT_DIR/BUILD-MANIFEST.txt" "$OUT_DIR/SHA256SUMS"
