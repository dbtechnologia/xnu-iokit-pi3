# PureDarwin 2026 migration

## Target

- Distribution baseline: PureDarwin 2026.12.1
- Darwin kernel release: 25.5.0
- XNU source release: 12377.121.6
- Primary board: Raspberry Pi 3 Model B+
- Initial hardware family: BCM2837 / BCM2837B0
- Follow-on board targets: Raspberry Pi 3, Raspberry Pi 4 (BCM2711), and Raspberry Pi 2 where the CPU revision supports the selected kernel architecture.

The repository's active product is exclusively the PureDarwin 2026 Raspberry Pi 3B+ system. The legacy XNU 7195 build/boot path is retired; its driver source may remain only as porting reference where technically useful. Do not implement Giannini Lab or add unrelated board targets.

## Repository and branch

The implementation repository is `dbtechnologia/xnu-iokit-pi3`.
The migration work is being isolated on `gpt/puredarwin-2026-migration`; keep `master` unchanged until the migration has passed its build and boot gates.

## Audit findings (2026-12-25)

1. The former XNU 7195 / Darwin 20.3 build and boot scripts have been retired from the active project. Remaining XNU 7195 driver sources are references only and must not be compiled into the Darwin 25 kernel without a verified port.
2. The PureDarwin 2026.12.1 source/build branch is `dbtechnologia/PureDarwinXmas2026:gpt/raspberrypi-bcm2837`. This is an upstream build input for this integration repository, not the repository in which Raspberry Pi integration changes are being made. No changes are to be committed to that source repository as part of this task.
3. That PureDarwin branch exposes a complete `image-arm64-bcm2837` Nix output. Its EFI System Partition already contains the ARM64 `BOOTAA64.EFI` xnu-loader, the matching Kernel Collection at `EFI/BOOT/kernel`, and `EFI/BOOT/boot-args.txt`; the ext4 Darwin root filesystem is in the same disk image. The integration script consumes that image, adds the Pi firmware and dedicated ARM64 U-Boot, and configures U-Boot to launch the existing EFI application. It does not create or consume a CPIO initrd. `tools/pack_puredarwin_boot_cpio.py` is currently a standalone newc archive utility and its self-test is not evidence that CPIO participates in this disk-image boot chain.
4. `tools/build_xnu_latest.sh` is a separate direct-XNU experiment; it is not the source of the PureDarwin Kernel Collection or the complete boot bundle. It publishes to `build/xnu-latest-build/out/kernel.development.bcm2837-12377.unstripped`.
5. The legacy driver synchronization and Apple-family vendoring helpers (`sync_iokit_drivers.sh`, `vendor_usb_into_xnu.sh`, `vendor_iographics_into_xnu.sh`, `vendor_iohid_into_xnu.sh`, `vendor_ioaudio_into_xnu.sh`, and `vendor_netbt_into_xnu.sh`) are explicitly hard-coded to `third_party/xnu-7195`; they do not port those drivers to XNU 12377.
6. The standalone IOKit compile path, `tools/build_kexts.sh`, uses the Xcode 12 / iPhoneOS SDK vintage associated with XNU 7195. It is not evidence that those sources compile against XNU 12377.
7. The userland build and image provisioning contain assumptions about the older kernel's syscall, IOKit, storage, and boot contracts. They require a compatibility audit against Darwin 25 before the newer kernel can be treated as the system kernel.
8. The existing device-support document describes Pi 3B and 3B+ as supported in the legacy XNU-7195 path. That is the current legacy status, not the final PureDarwin 2026 board-support matrix.

## Migration gates

Do not label the PureDarwin 2026 image as production-ready until all applicable gates below are closed.

### Gate A — source and build reproducibility

- Verify the exact `third_party/xnu-latest` fork/ref resolves to XNU 12377.121.6 and contains the BCM2837 board configuration.
- Build the RELEASE ARM64 BCM2837 kernel and its matching Kernel Collection from a clean dependency state.
- Build the complete `image-arm64-bcm2837` disk image, including the XNU/KC, EFI `BOOTAA64.EFI` loader and ext4 Darwin root filesystem.
- Build pinned ARM64 U-Boot for the Pi 3B+ and configure its EFI boot command; install pinned Raspberry Pi firmware.
- Verify the hybrid MBR exposes the first FAT partition as type `0x0C`, inspect the EFI files, and run GPT consistency checks.
- Record the actual output paths, source revisions, architecture, kernel version, and build logs.
- Ensure build scripts publish only newly produced artifacts; never silently reuse stale kernels or boot bundles.

### Gate B — IOKit and platform integration

- Port/synchronize the BCM2837 platform expert, interrupt controller, SD, DMA, mailbox, USB/DWC2, Ethernet, Wi-Fi, Bluetooth, audio, VCHIQ, V3D, and framebuffer integration to the XNU 12377 tree.
- Port the Apple USB, HID, graphics, audio, networking, storage, and Bluetooth dependencies that the selected board configuration actually needs.
- Reconcile `conf/files`, per-object compiler flags, generated MIG/IIG sources, private-header compatibility, and kernel ABI changes.
- Keep source-of-truth files in this repository; generated/vendor copies must be reproducible and must not overwrite uncommitted work.

### Gate C — userland and root filesystem

- Audit the Darwin 25 syscall and Mach trap interfaces used by launchd, dyld, libSystem, networking, storage, and the shipped commands.
- Rebuild or port userland components against the Darwin 25 SDK/API vintage; do not assume a successful XNU link proves userland compatibility.
- Verify the boot filesystem, root filesystem, device nodes, launchd PID 1 hand-off, and required firmware payloads.
- Check kernel/userland version agreement and fail image creation when incompatible artifacts are mixed.

### Gate D — Pi 3B+ boot and hardware

- Validate U-Boot's BCM2837B0 device-tree handoff to the EFI xnu-loader, memory map, UART, interrupt routing, timer, SMP and SD root, then USB hub, LAN7800 Ethernet, CYW43455 Wi-Fi and BCM4345C0 Bluetooth.
- Verify the serial console and interactive shell before moving to higher-level services.
- Test on a physical Pi 3B+; QEMU success alone does not verify board-specific peripherals.

### Gate E — board expansion

- Reuse the BCM2837 platform only where the hardware contract is genuinely shared.
- Add a distinct BCM2711 platform profile and required drivers for Pi 4; do not assume BCM2837 peripherals or addresses apply.
- Evaluate Pi 2 by exact board revision and CPU architecture. Pi 2 v1.0/v1.1 is 32-bit-only; Pi 2 v1.2 is BCM2837/ARM64-capable. Do not promise one image for all Pi 2 revisions without a validated boot path.

## Raspberry Pi 3B+ image status

The build command is `tools/build_puredarwin2026_rpi3_boot.sh`. It builds the
PureDarwin Nix output `image-arm64-bcm2837`, adds pinned Pi firmware and a
dedicated ARM64 U-Boot, verifies the FAT/EFI contents and GPT, then creates
raw and xz-compressed disk images plus checksums. GitHub Actions runs static
checks and the full image build for pull requests, pushes to this migration
branch, and manual dispatches. Only a successful push-triggered build on this
branch can publish the experimental prerelease; pull-request and manual runs
upload artifacts without publishing. The image remains experimental:
Actions does not test boot on a physical Raspberry Pi, and the storage
driver and peripheral support still require hardware validation.

## Safety rules for the migration branch

- Treat XNU 7195 sources only as porting references; never invoke an old build or image path as the project deliverable.
- Never label a kernel, image, board, or peripheral as working unless the relevant build, QEMU, or physical-hardware test actually passed.
- Prefer one integrated verification pass after source and dependency audits; avoid repeating boot tests while known compile/link integration gaps remain.
- Do not merge the migration branch into `master` until the build and hardware gates are documented with evidence.
