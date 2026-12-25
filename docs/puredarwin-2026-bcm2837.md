# PureDarwin 2026 BCM2837 migration and boot path

This repository retains the XNU 7195 boot flow as its recovery path. The new
PureDarwin 2026 path is opt-in and uses the BCM2837 release kernel, its
matching Kernel Collection, the PureDarwin ARM64 xnu-loader Linux Image, and
a newc CPIO initrd.

## Build outputs

The PureDarwin build branch is
\`dbtechnologia/PureDarwinXmas2026:gpt/raspberrypi-bcm2837\`.

The Raspberry Pi integration branch builds:

- XNU 12377.121.6 for the BCM2837 ARM64 machine configuration.
- The matching boot Kernel Collection, including \`PDRaspberryPiSD.kext\`.
- The pinned \`xnu-loader.Image\`, configured for the BCM2837 board.
- A CPIO initrd containing \`EFI/BOOT/kernel\` and
  \`EFI/BOOT/boot-args.txt\`.
- A separate U-Boot binary whose boot command uses \`booti\`.

Run:

\`\`\`sh
tools/build_puredarwin2026_rpi3_boot.sh
\`\`\`

Optional environment settings: \`PD_SRC\`, \`PD_REF\`, \`UBOOT_SRC\`,
\`CROSS_COMPILE\`, \`PUREDARWIN_BOOT_ARGS\`, and \`OUT_DIR\`.

The script stages files under \`build/puredarwin-2026-rpi3-boot/\`. It does
not overwrite \`sdcard/u-boot.bin\`, the old XNU kernel, or an existing SD image.

## Device-tree and platform support

Pi 3B, Pi 3B+ and Pi 2 Model B v1.2 share the BCM2837 ARM64 machine target.
The device tree declares \`brcm,bcm2837\` and its peripheral base. PureDarwin
recognises the \`bcm2837-io\` peripheral container and publishes its SDHCI
child device.

Pi 2 Model B v1.0/v1.1 is a 32-bit BCM2836 board and cannot boot this ARM64
kernel. Pi 4/BCM2711 is deliberately excluded from this target: its GIC-400
and peripheral layout require an independent platform port.

## Current limits

The first peripheral port moves the Arasan SDHCI driver, VideoCore mailbox
helper, GPIO helper, and SDIO host nub support into a PureDarwin KEXT. The
boot SD card claims the SDHCI controller; the alternative SDHost arbitration
is not enabled. The SDHCI KEXT has not yet passed the XNU 12377 build or
hardware tests in this environment.

USB DWC2, LAN9514/LAN7800 Ethernet, CYW43438/CYW43455 Wi-Fi, Bluetooth,
V3D/VCHIQ, PWM/DMA audio, and a complete Darwin root/userland image remain
to be ported or integrated. This staging bundle is not a complete operating
system image and should not be treated as a release for a production SD card.

## Validation sequence

1. Run the CPIO self-test and shell syntax check in the repository CI.
2. Build the PureDarwin BCM2837 kernel, KEXT set and Kernel Collection.
3. Build the ARM64 xnu-loader and U-Boot boot path.
4. Boot an accurate BCM2837 QEMU harness if available.
5. Test Pi 3B, then Pi 3B+, then Pi 2 v1.2 on real hardware.
6. Validate SD reads/writes and root mounting before additional peripherals.
