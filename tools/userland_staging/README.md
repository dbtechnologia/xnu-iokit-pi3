# Experimental Darwin userland staging

This directory is not part of the Raspberry Pi production image unless a component is explicitly wired into the pinned PureDarwin build.

Production target is limited to Raspberry Pi 2 Model B v1.2, Raspberry Pi 3 Model B and Raspberry Pi 3 Model B+. The production framework stack must use the official PureDarwin ARM64 Foundation, Objective-C runtime and Apple AppKit ABI. GNUstep GUI and X11 are not Apple AppKit and are not supported production substitutes; their unrelated build scripts, probes and configuration have been removed.

Do not copy files from this staging directory into the production image implicitly. Promote only components with a documented dependency on one of the three supported boards or the official Darwin userland, an explicit integration path, and build plus runtime validation.
