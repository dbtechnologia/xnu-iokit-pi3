# Experimental Darwin userland staging

This directory contains optional userland porting experiments, compatibility shims and smoke tests. It is **not** part of the production PureDarwin 2026 image build.

## Production boundary

- The production system source is the pinned official `PureDarwin/PureDarwin` input declared in `tools/build_puredarwin2026_rpi3_boot.sh`.
- The only hardware targets are Raspberry Pi 2 Model B v1.2, Raspberry Pi 3 Model B and Raspberry Pi 3 Model B+.
- No script in this directory is invoked by the production image builder or Raspberry Pi CI workflow.
- Nothing here is copied into the production root filesystem or Kernel Collection implicitly.

## Framework policy

- Foundation, Objective-C runtime and Apple AppKit must come from the official PureDarwin ARM64 stack and preserve the Darwin ABI.
- GNUstep GUI is not Apple AppKit and is not a production substitute.
- The obsolete GNUstep/X11 desktop path, its display manager and its QEMU/GLX test harness have been removed from this repository.
- The remaining low-level graphics and hardware experiments are not a desktop environment and are not included in the base image by default.

## Promotion requirements

An experiment may become a production component only after it has:
1. A documented dependency on one of the three supported Raspberry Pi models or on the official Darwin userland.
2. An explicit integration path into the pinned PureDarwin build and resulting root filesystem or Kernel Collection.
3. Correct Darwin/XNU, IOKit, launchd and AppKit contracts, as applicable.
4. Build and smoke-test evidence, followed by real-board validation when hardware behavior is involved.

Do not treat a standalone binary, compatibility shim, QEMU-only test or successful local compile as proof of production integration.
