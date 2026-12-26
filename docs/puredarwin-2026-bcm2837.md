# PureDarwin 2026 Raspberry Pi 3B+ image

This repository owns the Raspberry Pi integration and release pipeline. The
PureDarwin source/build input is
`dbtechnologia/PureDarwinXmas2026:gpt/raspberrypi-bcm2837`; the build pins
its source commit and does not modify that repository.

## Build and release

Run on an x86_64 Linux host with Nix, the AArch64 cross compiler, gdisk,
mtools, curl and xz installed:

```sh
CROSS_COMPILE=aarch64-linux-gnu- tools/build_puredarwin2026_rpi3_boot.sh
```

The script pins three inputs: PureDarwin 2026.12.1 source, the XNU-aware
ARM64 U-Boot fork, and Raspberry Pi firmware. It builds the existing Nix
flake output `packages.x86_64-linux.image-arm64-bcm2837`, which contains
the XNU 12377.121.6 BCM2837 RELEASE kernel, its Kernel Collection, the
`BOOTAA64.EFI` xnu-loader, boot arguments and the ext4 Darwin root
filesystem.

It then builds U-Boot for the Pi 3B+, adds the official `bootcode.bin`,
`start.elf` and `fixup.dat` firmware, installs `config.txt`, and
prepares the first FAT partition for the Pi 3 boot ROM. The GPT remains
available to U-Boot and xnu-loader. The first MBR entry is explicitly set
to FAT32-LBA type `0x0C`, with the protective GPT entry placed last.

Outputs are written under
`build/puredarwin-2026-rpi3-boot/`:

- `puredarwin-rpi3.img` — raw full disk image.
- `puredarwin-rpi3.img.xz` — compressed image.
- `u-boot.bin` — dedicated Pi 3B+ ARM64 U-Boot.
- `README.txt`, `RELEASE_NOTES.md`, and `SHA256SUMS`.

The GitHub Actions workflow runs static checks and the full image build for
pull requests targeting `master`, pushes to
`gpt/puredarwin-2026-migration`, and manual dispatches. Only a successful
push-triggered build on the migration branch publishes the experimental
prerelease; pull-request and manual runs upload artifacts without publishing.

## Board scope and limitations

The image targets Raspberry Pi 3 Model B+ (BCM2837B0, ARM64). Pi 3B and
Pi 2 Model B v1.2 share the BCM2837 kernel family but require separate
U-Boot device-tree selection and hardware validation. Pi 2 v1.0/v1.1 is
32-bit BCM2836/ARMv7 and is excluded. Pi 4/BCM2711 requires a separate
platform port.

The BCM2837 build uses its own `MASTER.arm64.bcm2837` XNU configuration,
derived from the existing Allwinner ARM64 profile. The XNU `doconf` generator passes the selected SoC as
`SOC_CONFIG_bcm2837` to `unifdef`; `MASTER.arm64` tests that exact selector
and leaves `CPU_COUNTERS_BASE` empty for BCM2837. this is required because `kern_kpc.c`, `kern_cpc.c`
and the ARM64 CPC sources are selected by `config_cpu_counters` in the generic
master file, not merely by the commented performance-profile examples. The XNU ARM64 KPC/CPC implementation in this source
revision assumes Apple's CPMU and is not a Cortex-A53 ARMv8 PMUv3 driver.
The target compiler flags also identify the actual Cortex-A53 CPU and machine
configuration, rather than relying on a generic AArch64 default. Native
ARMv8 PMUv3 support remains future work.

The Raspberry Pi firmware supplies the board's standard flattened device tree
(FDT). The pinned U-Boot Raspberry Pi board code exports that pointer as
`fdt_addr`; the EFI command must pass `${fdt_addr}` to `bootefi`. Passing
`${fdtcontroladdr}` instead hands xnu-loader U-Boot's internal control tree,
which may omit the firmware's board memory map and hardware nodes. The EFI
loader imports the supplied FDT and constructs the Apple device tree for XNU;
the legacy `devicetrees/rpi3-realhw.dtb` is an Apple-format tree for the older
`bootxnu` path and must not be installed as the EFI loader's `board.dtb`.

The image build is not proof of successful hardware operation. The
BCM2837 SD storage driver and the U-Boot-to-xnu-loader handoff require
physical-board validation. USB, Ethernet, Wi-Fi, Bluetooth, V3D/VCHIQ
and audio support remain incomplete or unvalidated. Do not describe this
prerelease as production-ready or as supporting every Raspberry Pi model.

The legacy XNU-7195 recovery image and `sdcard/u-boot.bin` remain
untouched.
