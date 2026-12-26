# Experimental Darwin userland staging

This directory contains optional build experiments, compatibility shims and smoke tests. It is **not** part of the production image build for PureDarwin 2026.

## Production boundary

- The production system source is the pinned official `PureDarwin/PureDarwin` input declared in `tools/build_puredarwin2026_rpi3_boot.sh`.
- The only hardware targets are Raspberry Pi 2 Model B v1.2, Raspberry Pi 3 Model B and Raspberry Pi 3 Model B+.
- No script in this directory is invoked by the production image builder or the Raspberry Pi CI workflow.
- Nothing from this directory is copied into the production image or Kernel Collection implicitly.

## Framework policy

- Foundation, Objective-C runtime and Apple AppKit must come from the official PureDarwin ARM64 stack and preserve their Darwin ABI.
- GNUstep GUI is not Apple AppKit and must not be used as its replacement in the production image.
- GNUstep and X11 build scripts in this directory remain experiments only; they are excluded from the base image until a separate, explicit integration decision.

## Promotion requirements

An experiment may become a production component only after it has:
1. A documented dependency on a Raspberry Pi 2 v1.2, Pi 3B or Pi 3B+ hardware feature or on the official Darwin userland.
2. An explicit integration path into the pinned PureDarwin build and the resulting root filesystem or Kernel Collection.
3. Correct Darwin/XNU, IOKit, launchd and AppKit contracts, as applicable.
4. Build and smoke-test evidence, followed by validation on the actual supported boards when hardware behavior is involved.

Do not treat a standalone binary, compatibility shim, QEMU-only test or successful local compile as proof of production integration.
