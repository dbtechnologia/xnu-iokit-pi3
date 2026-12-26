#!/bin/bash
# Host tests for the BCM2837 VideoCore IV command validators and queue state machine.
# These tests exercise the XNU IOKit-facing validation code without an X11,
# Mesa or Linux DRM userspace compatibility layer.
set -e
cd "$(dirname "$0")"
V=../../iokit/BCM2837V3D/validate
OUT="${TMPDIR:-/tmp}/v3d_validate_test"
mkdir -p "$OUT"

cc -std=gnu11 -I ../../iokit/BCM2837V3D -I "$V" -g -O1 \
    -fsanitize=address,undefined -fno-sanitize=alignment -fno-sanitize-recover=undefined \
    -Wall -Wno-unused-parameter -Wno-sign-compare -Wno-unused-function \
    -o "$OUT/test_validate" test_validate.c \
    "$V/vc4_validate.c" "$V/vc4_validate_shaders.c" "$V/vc4_render_cl.c" \
    "$V/v3d_exec.c" "$V/v3d_kglue.c"
"$OUT/test_validate" "$@"

c++ -std=gnu++14 -I ../../iokit/BCM2837V3D -g -O1 -fsanitize=address,undefined \
    -Wall -Wno-unused-function -o "$OUT/test_queue" test_queue.cpp
"$OUT/test_queue" 100000
