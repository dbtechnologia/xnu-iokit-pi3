// pdvideod_layer.h - what pdmmaldec adds to pdvideod's protocol: pictures that stay in the video chip and go to the
// screen on a layer of its own, above the framebuffer, so neither the processor nor the compositor touches them
// Copyright (c) 2026 The PureDarwin Project, SPDX-License-Identifier: MPL-2.0 OR BSD-2-Clause
#ifndef PDVIDEOD_LAYER_H
#define PDVIDEOD_LAYER_H

#include <stdint.h>

enum {
	// pdvl_create_req_t and the parameter sets. Answers as PDVD_OP_CREATE_SESSION does, another daemon says -ENOSYS.
	// In such a session a picture is its pdvd_frame_hdr_t alone: y_stride is its number, from 1 up, data_len is 0.
	// PDVD_OP_DECODE may answer -EAGAIN: nothing was taken, the same is to be asked again. The pictures in that
	// answer count all the same
	PDVL_OP_CREATE = 0x100,
	PDVL_OP_SHOW   = 0x101,         // pdvl_show_req_t. Pictures before the one shown are given back
	PDVL_OP_RESET  = 0x102,         // a new place in the file: every picture not on the screen is given back
	PDVL_OP_BAR    = 0x103,         // pdvl_bar_req_t and its pixels, above the video. Without a size it goes
	PDVL_OP_FLUSH  = 0x104,         // PDVD_OP_FLUSH in steps, in any session: -EAGAIN until the last picture is out
	PDVL_OP_DROP   = 0x105,         // uint32_t: the pictures before this number are not wanted
};

typedef struct {
	uint32_t width, height;
	uint32_t bt709;
	uint32_t extradata_len;
} pdvl_create_req_t;

enum {
	PDVL_BELOW = 1u << 0,           // under the framebuffer, where nobody sees it: for the board's own test
};

typedef struct {
	uint32_t picture;               // 0: only the place changes
	uint32_t flags;
	int32_t  x, y;                  // on the screen, pixels
	uint32_t width, height;
} pdvl_show_req_t;

typedef struct {
	int32_t  x, y;
	uint32_t width, height;         // BGRA, premultiplied, width * 4 bytes a row
} pdvl_bar_req_t;

#endif /* PDVIDEOD_LAYER_H */
