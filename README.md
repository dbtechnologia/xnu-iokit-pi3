# PureDarwin 2026 for Raspberry Pi 3B+

This repository's sole product target is PureDarwin 2026.12.1 / Darwin 25.5.0 / XNU 12377.121.6 on the Raspberry Pi 3B+ (BCM2837B0, ARM64).

## Build

The only supported full-image entry point is:

```sh
tools/build_puredarwin2026_rpi3_boot.sh
```

The output is written to `build/puredarwin-2026-rpi3-boot/`. The script builds the pinned upstream PureDarwin Nix image and adds the pinned Raspberry Pi firmware and ARM64 U-Boot. It does **not** yet compile or inject this repository's `iokit/` drivers into XNU 12377; the result is a boot-chain/bootstrap image, not the completed Raspberry Pi system.

## Status

The image build and static integration checks are still under validation. A successful CI image build does not establish physical-board boot or peripheral support, and does not prove that the local IOKit drivers are integrated. Consult [the migration gates](docs/puredarwin-2026-migration.md) and [the architecture](architecture.md).

## Scope

Only Raspberry Pi 3B+ / BCM2837B0 is the active hardware target. Historical XNU 7195 driver sources may be retained as porting references; its old build, boot and HFS+ image scripts are retired.
