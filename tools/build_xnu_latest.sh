#!/bin/bash
# Builds XNU from third_party/xnu-latest (real apple-oss-distributions/xnu,
# xnu-12377.121.6, matching this host's actual Xcode/SDK - unlike
# tools/build_xnu.sh's xnu-6153.11.26 tree, this one uses the REAL modern
# xcodebuild (no CoreChart workaround needed - see project memory).
set -euo pipefail
cd "$(dirname "$0")/.."
REPO_ROOT="$PWD"
BUILD_ROOT="$REPO_ROOT/build/xnu-latest-build"

unset DEVELOPER_DIR
export SDKROOT_RESOLVED="$BUILD_ROOT/sdk/MacOSX.sdk"
export CTFCONVERT="$BUILD_ROOT/dtrace/dst/usr/local/bin/ctfconvert"
export CTFMERGE="$BUILD_ROOT/dtrace/dst/usr/local/bin/ctfmerge"

cd -P third_party/xnu-latest
XNU_ROOT="$PWD"
BUILT="$XNU_ROOT/BUILD/obj/DEVELOPMENT_ARM64_BCM2837/mach.development.bcm2837.unstripped"
PUBLISHED="$BUILD_ROOT/out/kernel.development.bcm2837-12377.unstripped"

# Remove prior outputs before a build so a successful no-op or partial build
# cannot be mistaken for a fresh Darwin 25 kernel. A failed build leaves no
# published latest-kernel artifact to consume accidentally.
if [[ " $* " == *" clean "* ]]; then
	rm -f "$PUBLISHED"
else
	rm -f "$BUILT" "$PUBLISHED"
fi

make LOGCOLORS=y \
	SDKROOT=macosx \
	SDKVERSION=26.5 \
	RC_DARWIN_KERNEL_VERSION=25.5.0 \
	ARCH_CONFIGS=ARM64 \
	ARCH_STRING_FOR_CURRENT_MACHINE_CONFIG=arm64 \
	MACHINE_CONFIGS=BCM2837 \
	SUPPORTED_ARM64_MACHINE_CONFIGS="T6000 T6020 T6030 T6031 T6041 T6050 T8101 T8103 T8112 T8122 T8132 T8142 VMAPPLE BCM2837" \
	MACHINE_FLAGS_ARM64_BCM2837="-DARM64_BOARD_CONFIG_BCM2837 -mcpu=cortex-a53" \
	KERNEL_CONFIGS=DEVELOPMENT \
	BUILD_WERROR=0 \
	"$@"

# Publish only the unstripped BCM2837 DEVELOPMENT kernel that the boot and
# image scripts consume. Keep the version in the filename so an older
# 7195 image can never be mistaken for this Darwin 25.5 kernel.
if [ -f "$BUILT" ]; then
	mkdir -p "$(dirname "$PUBLISHED")"
	cp "$BUILT" "$PUBLISHED"
	file "$PUBLISHED" | grep -q "Mach-O" || {
		echo "error: built kernel is not a Mach-O executable: $PUBLISHED" >&2
		exit 1
	}
	echo "published Darwin 25.5.0 / XNU 12377.121.6 kernel -> $PUBLISHED"
elif [[ " $* " == *" clean "* ]]; then
	echo "clean requested; no kernel publication expected"
else
	echo "error: XNU build returned without producing $BUILT" >&2
	exit 1
fi
