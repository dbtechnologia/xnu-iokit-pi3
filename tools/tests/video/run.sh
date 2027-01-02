#!/bin/bash
# The video player's engine and the decoder daemon's protocol, on the build machine: libavcodec stands in for the
# VideoCore. What only a board shows (the MMAL half, the speed) is not in here.
set -euo pipefail
cd "$(dirname "$0")"
ROOT=../../..
APP=$ROOT/overlay/video/src/Userspace/Argon/VideoPlayer
DAEMON=$ROOT/overlay/video/src/Tools/pdmmaldec
PROTO=${PDVIDEOD_PROTO_DIR:?the directory of pdvideod_proto.h (src/Frameworks/VideoToolbox of PureDarwin)}
T=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$T"' EXIT
LIBS="-lavformat -lavcodec -lswresample -lswscale -lavutil -lpthread -lm"

gcc -O2 -Wall -I$APP scale_test.c -o $T/scale -lm
$T/scale
if command -v aarch64-linux-gnu-gcc >/dev/null && command -v qemu-aarch64-static >/dev/null; then
    aarch64-linux-gnu-gcc -O2 -Wall -static -I$APP scale_test.c -o $T/scale64 -lm
    echo "NEON:"; qemu-aarch64-static $T/scale64
fi

gcc -O1 -g ${SANITIZE:+-fsanitize=$SANITIZE} -D_GNU_SOURCE -I$DAEMON -I"$PROTO" $DAEMON/pdmmaldec.c backend_lavc.c -o $T/daemon $LIBS
gcc -O1 -g ${SANITIZE:+-fsanitize=$SANITIZE} -D_GNU_SOURCE -I$APP -I"$PROTO" -I$DAEMON movie_test.c -x c $APP/PDMovie.m -o $T/movie $LIBS

gcc -O1 -g ${SANITIZE:+-fsanitize=$SANITIZE} -D_GNU_SOURCE -I$APP -I"$PROTO" -I$DAEMON layer_test.c -x c $APP/PDMovie.m -o $T/layer $LIBS
gcc -O2 -Wall -D_GNU_SOURCE -I"$PROTO" -I$DAEMON $ROOT/overlay/video/src/Tools/pdvideotest/pdvideotest.c -o $T/compare $LIBS

# 150 pictures at 30 a second, numbered, with pictures out of order in the stream
BITS=""
for b in 0 1 2 3 4 5 6 7; do
    BITS="$BITS,drawbox=x=$((b * 32)):y=0:w=32:h=32:t=fill:color=black,drawbox=x=$((b * 32)):y=0:w=32:h=32:t=fill:color=white:enable='mod(floor(n/$((1 << b))),2)'"
done
ffmpeg -nostdin -loglevel error -f lavfi -i testsrc2=size=640x360:rate=30 -frames:v 150 -vf "null$BITS" -c:v libx264 \
    -pix_fmt yuv420p -bf 2 -g 45 $T/clip.mp4
ffmpeg -nostdin -loglevel error -i $T/clip.mp4 -c:v mpeg4 -q:v 3 -bf 2 $T/clip-mpeg4.mp4

export PDVIDEOD_SOCK=$T/sock
echo "no decoder daemon: the CPU"; $T/movie $T/clip.mp4 0 150
$T/daemon $PDVIDEOD_SOCK 2>$T/log & sleep 0.5
echo "its pictures against the CPU's"; $T/compare $T/clip.mp4 | tee $T/compared
grep -q 'chip ok pictures=150 different=0 missing=0 largest=0 layer=150 ' $T/compared
echo "the daemon"; $T/movie $T/clip.mp4 1 150
echo "a codec it has not"; $T/movie $T/clip-mpeg4.mp4 0 150
kill %1; wait 2>/dev/null || true
BE_FAIL_AFTER=20 $T/daemon $PDVIDEOD_SOCK 2>>$T/log & sleep 0.5
echo "a decoder that dies"; $T/movie $T/clip.mp4 0 150
cat $T/log | tail -5
# full screen on the decoder's own layer, and without one: refused at the start, and lost on the way
layer() {
    rm -f $T/screen
    env BE_SCREEN=$T/screen $2 $T/daemon $PDVIDEOD_SOCK 2>>$T/log & local daemon=$!
    sleep 0.5
    echo "full screen $2"; BE_SCREEN=$T/screen $T/layer $T/clip.mp4 $1
    kill $daemon; wait $daemon 2>/dev/null || true
}
layer 1 ""
layer 0 BE_NO_LAYER=1
layer 0 BE_LAYER_FAILS=20
# what the comparison must say: a VideoCore is off by 1 and that is right, more is wrong, and a lost end is named
verdict() {
    env "$1" $T/daemon $PDVIDEOD_SOCK 2>>$T/log & local daemon=$!
    sleep 0.5
    $T/compare $T/clip.mp4 | tee $T/compared || true
    kill $daemon; wait $daemon 2>/dev/null || true
    grep -q "$2" $T/compared
}
echo "how it judges"
verdict BE_OFF=1 'chip ok pictures=150 different=0 missing=0 largest=1 layer=150 '
verdict BE_OFF=2 'chip wrong pictures=150 different=150 missing=0 largest=2 layer=150 '
verdict BE_KEEP=122 'chip short pictures=122 different=0 missing=28 largest=0 layer=122 '
echo "video: all ok"
