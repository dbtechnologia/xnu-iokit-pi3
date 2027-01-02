# pdmmaldec.nix - the Raspberry Pi's hardware H.264 decoder behind VideoToolbox's socket. It carries what it needs of
# Raspberry Pi's userland (VCHIQ client, MMAL) inside, nothing else on the system links those
# Copyright (c) 2026 The PureDarwin Project, SPDX-License-Identifier: MPL-2.0 OR BSD-2-Clause
{
  stdenv,
  lib,
  fetchFromGitHub,
  python3,
  darwinCrossToolchain,
  nativeLd,
  libSystem,
  appleSdk,
  iokit,
  corefoundation,
  targetTriple ? "arm64-apple-darwin20.4",
  ...
}:

stdenv.mkDerivation {
  pname = "puredarwin-pdmmaldec";
  version = "0.1";

  src = fetchFromGitHub {
    owner = "raspberrypi";
    repo = "userland";
    rev = "a54a0dbb2b8dcf9bafdddfc9a9374fb51d97e976";
    sha256 = "17jqrk8lrivb2ndi0r6kn4qapa3qifp1lk2y2k5db49jg7m1mmqi";
  };
  # VCHIQ over the BCM2837VCHIQ service, Darwin's semaphores, and MMAL's messages from a 64-bit host
  patches = [ ./rpi-userland-darwin.patch ];

  nativeBuildInputs = [ python3 ];
  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    SDK="${appleSdk}/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    CC=${darwinCrossToolchain}/bin/${targetTriple}-clang
    TOOL=${../../../src/Tools/pdmmaldec}
    CFLAGS="-isysroot $SDK -mmacosx-version-min=26.5 -O2 -mcpu=cortex-a53 -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0
      -fno-stack-protector -I${libSystem}/usr/include -I${corefoundation}/include
      -F${iokit}/System/Library/Frameworks -F${corefoundation}/System/Library/Frameworks"
    # upstream's own definitions and include directories (its CMakeLists.txt)
    INCS="-D_REENTRANT -DUSE_VCHIQ_ARM -DVCHI_BULK_ALIGN=1 -DVCHI_BULK_GRANULARITY=1 -D__VIDEOCORE4__ -D_FILE_OFFSET_BITS=64
      -I. -Iinterface/vcos/pthreads -Iinterface/vcos -Iinterface/vcos/generic -Iinterface/vmcs_host/linux -Iinterface/vmcs_host
      -Iinterface/vchiq_arm -Iinterface/mmal -Ihost_support/include"

    # the firmware reads these messages as a 32-bit ARM host lays them out: both layouts, compared
    ABI="-D_REENTRANT -DUSE_VCHIQ_ARM -I. -Iinterface/vcos/pthreads -Iinterface/vmcs_host/linux -Iinterface/vchiq_arm -Iinterface/mmal"
    $CC -target armv7-unknown-linux-gnueabihf -mcpu=cortex-a7 -isysroot / -idirafter $SDK/usr/include -D__APPLE__ -fsyntax-only -w \
      -Xclang -fdump-record-layouts-simple $ABI $TOOL/mmal_abi_check/wire_types.c > arm32.txt
    $CC $CFLAGS -fsyntax-only -w -Xclang -fdump-record-layouts-simple $ABI $TOOL/mmal_abi_check/wire_types.c > arm64.txt
    python3 $TOOL/mmal_abi_check/mmal_abi_check.py arm32.txt arm64.txt

    mkdir obj
    for f in \
      interface/vcos/pthreads/{vcos_pthreads,vcos_dlfcn,vcos_darwin_sem}.c interface/vcos/glibc/vcos_backtrace.c \
      interface/vcos/generic/{vcos_generic_event_flags,vcos_mem_from_malloc,vcos_generic_named_sem,vcos_generic_safe_string}.c \
      interface/vcos/generic/{vcos_generic_reentrant_mtx,vcos_abort,vcos_cmd,vcos_init,vcos_msgqueue,vcos_logcat,vcos_generic_blockpool}.c \
      interface/vchiq_arm/{vchiq_lib,vchiq_util,vchiq_darwin}.c \
      interface/mmal/core/mmal_{format,port,port_clock,component,buffer,queue,pool,events,logging,clock}.c \
      interface/mmal/util/mmal_{il,util,connection,graph,list,param_convert,util_params,component_wrapper,util_rational}.c \
      interface/mmal/vc/mmal_vc_{client,shm,api,opaque_alloc,msgnames,api_drm,handle}.c; do
      $CC $CFLAGS $INCS -w -Werror=implicit-function-declaration -Werror=int-conversion -c $f -o obj/$(echo ''${f%.c} | tr / _).o &
      while [ $(jobs -rp | wc -l) -ge ''${NIX_BUILD_CORES:-4} ]; do wait -n; done
    done
    wait
    $CC $CFLAGS $INCS -Wall -c $TOOL/backend_mmal.c -o obj/backend_mmal.o
    $CC $CFLAGS -Wall -I${../../../src/Frameworks/VideoToolbox} -c $TOOL/pdmmaldec.c -o obj/pdmmaldec.o
    $CC $CFLAGS -fuse-ld=${nativeLd}/bin/ld -nostdlib -L${libSystem}/usr/lib -L${corefoundation}/usr/lib \
      -Wl,-dylib_file,/usr/lib/system/libdyld.dylib:${libSystem}/usr/lib/system/libdyld.dylib \
      -Wl,-platform_version,macos,26.5,26.5 \
      obj/*.o -o pdmmaldec -framework IOKit -lCoreFoundation -lSystem
    runHook postBuild
  '';

  installPhase = ''
    install -Dm755 pdmmaldec $out/usr/sbin/pdmmaldec
    install -Dm644 ${../../../src/Tools/pdmmaldec}/org.puredarwin.pdmmaldec.plist \
      $out/System/Library/LaunchDaemons/org.puredarwin.pdmmaldec.plist
  '';

  dontFixup = true;

  meta = with lib; {
    description = "Raspberry Pi hardware H.264 decoder daemon";
    # the daemon's own licence, and Raspberry Pi's userland
    license = with licenses; [ mpl20 bsd2 bsd3 ];
    platforms = platforms.unix;
  };
}
