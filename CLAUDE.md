# Project instructions

## Product

This repository is exclusively **PureDarwin 2026.12.1 / Darwin 25.5.0 / XNU 12377.121.6 for Raspberry Pi 3B+ (BCM2837B0, ARM64)**. Do not implement Giannini Lab, generic ARM64 targets, or other Raspberry Pi generations as part of this target.

## Source of truth

- Integration repository: `dbtechnologia/xnu-iokit-pi3`
- Authorized working branch: `gpt/puredarwin-2026-migration`
- Preserve `master` and `main`; do not merge without explicit authorization.
- PureDarwin source, Raspberry Pi firmware, U-Boot and xnu-loader are pinned build inputs, not alternate integration repositories.
- Active image entry point: `tools/build_puredarwin2026_rpi3_boot.sh`
- Active CI: `.github/workflows/puredarwin-2026-boot.yml`
- Architecture and layer contracts: `architecture.md` and `docs/puredarwin-2026-migration.md`

## Required integration standard

Follow the standard demonstrated by XNU and IOKit: source/API/ABI compatibility; explicit build inclusion; correct symbols and dependencies; device-tree provider matching and personality registration; initialization order; interrupt, DMA and MMIO correctness; storage/filesystem/root-mount agreement; boot arguments and FDT continuity; Darwin 25 userland ABI and launchd handoff.

A source file existing or compiling alone is not proof of integration. Trace every dependency across the layers and verify the artifact actually consumed by the next stage.

## Legacy material

The XNU 7195/Darwin 20 build and boot path is retired. Historical driver sources under `iokit/`, `compat/` and related directories may be used only as porting references when the Darwin 25 API/ABI has been checked. Never vendor old objects or assume old drivers are binary/source-compatible with XNU 12377. Remove obsolete legacy build entry points rather than reviving them.

## Verification discipline

1. Confirm repository, branch and clean source pins.
2. Audit related source, build manifests, generated configuration, symbols and consumer interfaces together.
3. Make one coherent integration change.
4. Run static contract checks, then the full image build.
5. Inspect the first failing command and logs; do not classify queued/cancelled jobs as compile failures.
6. Distinguish CI/image success from QEMU and physical Raspberry Pi 3B+ boot/peripheral validation.
7. Do not claim complete support without evidence.

Never change `master` or merge the pull request unless explicitly authorized.
