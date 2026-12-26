# PureDarwin 2026 — Raspberry Pi 3B+

## Product scope

This repository builds one system: **PureDarwin 2026.12.1 / Darwin 25.5.0 / XNU 12377.121.6 for Raspberry Pi 3B+ (BCM2837B0, ARM64)**. Other Raspberry Pi generations and SoCs are out of scope until separately engineered and validated. Giannini Lab and generic non-Raspberry targets are not part of this repository's product.

## Authoritative build path

- Entry point: `tools/build_puredarwin2026_rpi3_boot.sh`
- Image target: PureDarwin Nix `image-arm64-bcm2837`
- Firmware: pinned Raspberry Pi firmware
- Bootloader: pinned ARM64 U-Boot, board `bcm2837-rpi-3-b-plus`
- EFI application: pinned PureDarwin xnu-loader `BOOTAA64.EFI`
- Handoff: U-Boot's firmware-provided `fdt_addr` to `bootefi`
- Output: `build/puredarwin-2026-rpi3-boot/puredarwin-rpi3.img`

The workflow in `.github/workflows/puredarwin-2026-boot.yml` is the authoritative CI path. At present it produces a boot-chain/bootstrap image from upstream PureDarwin; it does **not** compile or inject this repository's local IOKit drivers into XNU 12377. A successful image build proves reproducibility and packaging, not driver integration or physical-board boot.

## Hardware integration layers

1. **Firmware and boot:** Pi 3B+ firmware, U-Boot, EFI xnu-loader, FDT, memory map and kernel collection must agree.
2. **XNU platform:** BCM2837 board configuration, Cortex-A53 flags, interrupt controller, timer, SMP policy, DMA and MMIO mappings.
3. **IOKit:** platform expert and device-tree matching must discover only hardware described by the Pi firmware tree. Drivers must be selected and compiled into the actual Darwin 25 kernel collection; standalone compilation is insufficient.
4. **Storage and root:** SDHCI/SD host, block device, partition map, filesystem, mount-root and boot arguments must form one verified path.
5. **Peripherals:** DWC2 USB, SMSC9514 Ethernet, CYW43455 Wi-Fi, Bluetooth, PWM audio, VCHIQ and V3D are BCM2837-specific integration work. Presence of source files is not proof of registration or operation.
6. **Userland:** Darwin 25 syscall/Mach ABI, dyld, libSystem, launchd PID 1, services, permissions and device nodes must match the kernel and root image.

## Engineering rules

- Keep all integration changes in this repository and the authorized migration branch.
- Pin every external source by repository, ref and immutable commit; verify origin and commit before building.
- Preserve source provenance. Do not copy XNU 7195 objects or old IOKit binaries into XNU 12377.
- For each driver, verify API/ABI, build inclusion, symbols, personality, provider matching, initialization order, interrupts/DMA and consumer interface.
- For each boot stage, verify the exact artifact passed to the next stage; do not substitute U-Boot's control FDT for firmware FDT.
- Test after a coordinated source/configuration audit. Distinguish static checks, cross-build, image build, emulator tests and physical Pi 3B+ tests.
- Never claim hardware support without physical evidence. Keep unsupported functions explicit.

## Porting references

Historical `iokit/`, `compat/`, `generated/` and selected legacy test sources may be retained where they provide implementation material for BCM2837 drivers or userland ports. XNU 7195 build scripts, old HFS+ image recipes and old boot entry points are not part of the active product and must not be used for the Darwin 25 image.
