# PureDarwin 2026 BCM2837 migration and boot path

This repository is the Raspberry Pi integration and boot-staging repository.
The PureDarwin 2026.12.1 source/build input is
`dbtechnologia/PureDarwinXmas2026:gpt/raspberrypi-bcm2837`; it is consumed
by the staging script but is not modified by this integration work.

The established XNU 7195 / Darwin 20.3 boot path remains available as a
recovery baseline. The PureDarwin 2026 path is opt-in and uses XNU
12377.121.6 / Darwin 25.5.0, its matching Kernel Collection, the PureDarwin
ARM64 xnu-loader Linux Image, a newc CPIO initrd, and a dedicated ARM64
U-Boot binary.

## Build outputs

The integration script builds and stages:

- XNU 12377.121.6 RELEASE for the BCM2837 ARM64 machine configuration.
- The matching boot Kernel Collection, including `PDRaspberryPiSD.kext`.
- The pinned `xnu-loader.Image`.
- A CPIO initrd containing `EFI/BOOT/kernel` and
  `EFI/BOOT/boot-args.txt`.
- A dedicated ARM64 U-Boot binary with a compiled `bootcmd` that loads the
  loader and initrd, then invokes `booti`.
- Raspberry Pi firmware files and a separate `config.txt`.

Run:

```sh
tools/build_puredarwin2026_rpi3_boot.sh
```

The script uses the PureDarwin source branch
`gpt/raspberrypi-bcm2837` and the U-Boot fork
`anurodhp/u-boot` by default. Optional environment settings:
`PD_SRC`, `PD_REF`, `UBOOT_SRC`, `UBOOT_REF`, `UBOOT_DTB`,
`CROSS_COMPILE`, `NIX_SYSTEM`, `PUREDARWIN_BOOT_ARGS`, and `OUT_DIR`.
`UBOOT_DTB` defaults to `bcm2837-rpi-3-b-plus`; `bcm2837-rpi-3-b`
can be selected for a Pi 3B boot attempt. `bcm2836-rpi-2-b` is only an
experimental candidate for Pi 2 Model B v1.2 and is not hardware validated.

The script stages files under `build/puredarwin-2026-rpi3-boot/`. It does
not overwrite `sdcard/u-boot.bin`, the old XNU kernel, or an existing SD
image. The current U-Boot configuration is specifically for Raspberry Pi
3B+ and selects its built-in standard Linux FDT.

**Device-tree format matters:** `devicetrees/rpi3-realhw.dtb` is Apple's
DeviceTree format for the legacy XNU-7195 path. It is not a flattened device
tree and must never be passed to U-Boot's `booti`. The PureDarwin staging
path passes U-Boot's built-in BCM2837B0 Linux FDT to xnu-loader.

## Device-tree and platform support

The PureDarwin ARM64 platform expert recognises BCM2837-family device-tree
identities, including Pi 3B, Pi 3B+ and Pi 2 Model B v1.2. It selects the
BCM283x ARMCTRL path and publishes the `bcm2837-io` peripheral container
and its SDHCI child.

The current default boot bundle targets Pi 3B+. Pi 3B can use its own U-Boot
FDT selection; Pi 2 Model B v1.2 has an experimental `bcm2836-rpi-2-b` FDT
selection, but neither has passed separate boot validation. Pi 2 Model B
v1.0/v1.1 uses a 32-bit BCM2836/ARMv7 CPU and cannot boot this ARM64 kernel. Pi 4/BCM2711 is
deliberately excluded from this target: its GIC-400 and peripheral layout
require an independent platform port.

## Current limits

The BCM2837 storage KEXT contains both the Arasan SDHCI controller and the
Broadcom SDHOST controller, plus VideoCore mailbox and GPIO helpers. The
Pi 3B+ Linux FDT names the SDHOST node `mmc@7e202000` and the Arasan node
`sdhci@7e300000`; the IOKit personalities and SDHOST probe accept these
names. The default boot arguments include `wifi=1`, which makes SDHOST claim
the microSD card and makes SDHCI enter SDIO mode. The SDIO host nub exists,
but the CYW43455 Wi-Fi function driver is not included in this KEXT.

USB DWC2, LAN9514/LAN7800 Ethernet, CYW43438/CYW43455 Wi-Fi, Bluetooth,
V3D/VCHIQ, PWM/DMA audio, and a complete Darwin root/userland image remain
to be ported or integrated. This staging bundle is not a complete operating
system image and must not be treated as a production SD-card release.

## Validation status

The GitHub Actions workflow runs the CPIO packer self-test, Python syntax
check, shell syntax check, and a full Linux build job. The full job installs
Nix and the AArch64 cross-toolchain, then attempts the XNU kernel, boot KC,
loader and U-Boot staging build. A green static job alone is not evidence of
a successful kernel build; inspect the full-build job separately. No physical
board test is performed by Actions.

The required remaining validation sequence is:

1. Build the PureDarwin BCM2837 kernel, KEXT set and Kernel Collection.
2. Build the ARM64 xnu-loader and Pi 3B+ U-Boot boot path.
3. Verify the serial console and xnu-loader handoff.
4. Boot a Pi 3B+ and validate SD reads/writes and root mounting.
5. Port and validate the remaining peripherals before claiming a complete
   Raspberry Pi system.
