# pdvideotest.nix - compares the board's video decoder with the CPU's, and the clip it does that with
# Copyright (c) 2026 The PureDarwin Project, SPDX-License-Identifier: MPL-2.0 OR BSD-2-Clause
{
  stdenv,
  lib,
  hostFfmpeg,
  darwinCrossToolchain,
  nativeLd,
  libSystem,
  appleSdk,
  ffmpeg,
  targetTriple ? "arm64-apple-darwin20.4",
  ...
}:

stdenv.mkDerivation {
  pname = "puredarwin-pdvideotest";
  version = "0.1";
  src = ../../../src/Tools/pdvideotest;
  nativeBuildInputs = [ hostFfmpeg ];
  dontConfigure = true;
  dontFixup = true;

  buildPhase = ''
    runHook preBuild
    SDK="${appleSdk}/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    ${darwinCrossToolchain}/bin/${targetTriple}-clang -isysroot $SDK -mmacosx-version-min=26.5 -O2 -mcpu=cortex-a53 -Wall \
      -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0 -fno-stack-protector -I${libSystem}/usr/include -I${ffmpeg}/usr/include \
      -I${../../../src/Frameworks/VideoToolbox} -I${../../../src/Tools/pdmmaldec} -fuse-ld=${nativeLd}/bin/ld -nostdlib -L${libSystem}/usr/lib -L${ffmpeg}/usr/lib \
      -Wl,-dylib_file,/usr/lib/system/libdyld.dylib:${libSystem}/usr/lib/system/libdyld.dylib \
      -Wl,-platform_version,macos,26.5,26.5 pdvideotest.c -o pdvideotest -lavformat -lavcodec -lavutil -lSystem
    # 720p with pictures out of order, a moving pattern and a quiet tone. One thread: the same file from every build
    ffmpeg -nostdin -loglevel error -f lavfi -i testsrc2=size=1280x720:rate=30 -f lavfi -i sine=frequency=440:sample_rate=48000 \
      -t 3 -af volume=0.1 -c:v libx264 -threads 1 -pix_fmt yuv420p -profile:v high -bf 2 -g 45 -crf 26 -c:a aac -b:a 64k \
      -map_metadata -1 -fflags +bitexact -flags:v +bitexact -flags:a +bitexact -movflags +faststart clip.mp4
    runHook postBuild
  '';

  installPhase = ''
    install -Dm755 pdvideotest $out/usr/bin/pdvideotest
    install -Dm644 clip.mp4 $out/usr/share/pdvideotest/clip.mp4
  '';

  meta = with lib; {
    description = "Compares the hardware video decoder's pictures and speed with the CPU's";
    license = with licenses; [ mpl20 bsd2 ];
    platforms = platforms.unix;
  };
}
