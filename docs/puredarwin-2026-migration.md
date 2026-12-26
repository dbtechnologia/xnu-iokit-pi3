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

## Audit findings (2026-12-26)

1. The active project is the PureDarwin 2026 image for Raspberry Pi 3B+ only. Former XNU 7195 build, QEMU boot and HFS+ image entry points have been retired.
2. The PureDarwin source repository `dbtechnologia/PureDarwinXmas2026`, pinned to commit `f9381a5a1258be237b2136ab8c2f010ec8d79b4d`, is an upstream build input. Raspberry Pi integration changes belong in this repository.
3. The pinned PureDarwin source exposes the `image-arm64-bcm2837` Nix output. The integration script adds the pinned Pi firmware and ARM64 U-Boot, then boots the existing EFI loader and Kernel Collection. It does not use a CPIO initrd.
4. The single supported image entry point is `tools/build_puredarwin2026_rpi3_boot.sh`. The image build, not an isolated XNU build or standalone IOKit compile, is the acceptance path.
5. Historical XNU 7195 driver sources may inform ports, but old vendor/synchronization scripts and their Xcode 12 build path were retired because they targeted the wrong kernel ABI.
6. The remaining IOKit, compatibility, generated-header and userland sources are not presumed to be Darwin 25 compatible. Each component must be reconciled with XNU 12377, included in the actual kernel collection or root image, and checked at its consumer boundary.
7. The current build script does not copy, port or compile the repository's local `iokit/` drivers into the pinned PureDarwin source. Its output is therefore a boot-chain/bootstrap image, not the completed project system. The image build has not yet passed end-to-end CI. Physical Pi 3B+ boot and peripheral operation remain unverified.

## Migration gates

Do not label the PureDarwin 2026 image as production-ready until all applicable gates below are closed.

### Gate A — source and build reproducibility

- Verify the pinned PureDarwin source repository/ref/commit and confirm the applied BCM2837 board/configuration changes are present in the generated build.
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

### Gate E — release integrity

- Verify image checksums, partition layout, firmware files, EFI loader, Kernel Collection and root filesystem all originate from the same pinned build.
- Publish only artifacts produced by the current successful build; never reuse outputs from a previous run.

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
