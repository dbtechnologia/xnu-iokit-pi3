// backend.h - the decoder under pdmmaldec's socket: MMAL on the board, libavcodec in the host test
// Copyright (c) 2026 The PureDarwin Project, SPDX-License-Identifier: MPL-2.0 OR BSD-2-Clause
#ifndef PDMMALDEC_BACKEND_H
#define PDMMALDEC_BACKEND_H

#include <stdint.h>

// one picture, NV12: the luma stays where the decoder left it, so it is not copied on its way out
typedef struct BEFrame {
	struct BEFrame *next;
	int64_t pts;
	uint32_t width, height, stride;         // stride of both planes, bytes
	const uint8_t *y;
	uint8_t *uv;
	void *owner;                            // the backend's
	void *buffer;
	uint8_t *kept;
	uint32_t number;                        // on a layer session, where there are no planes
} BEFrame;

typedef struct {
	int32_t x, y;
	uint32_t width, height;
} BERect;

typedef struct BESession BESession;

// 0 with the decoder there, or an errno
int be_init(void (*log)(const char *fmt, ...));
const char *be_name(void);
// layer: the pictures stay in the chip and only be_show() brings them to the screen. be_decode() does
// not wait for room then, which comes from pictures the caller still holds: it returns EAGAIN with nothing taken
int be_open(BESession **out, uint32_t width, uint32_t height, int layer, int bt709);
// one access unit, Annex B. Waits for room in the decoder. 0 or an errno, after which the session is dead
int be_decode(BESession *s, const uint8_t *data, uint32_t len, int64_t pts);
// the next picture, in display order, waiting up to ms: NULL when there is none yet
BEFrame *be_take(BESession *s, int ms);
void be_release(BESession *s, BEFrame *f);
// every access unit sent so far comes out as frames on be_take(). EAGAIN: take what is there and call again. After 0
// the next access unit starts a new stream
int be_drain(BESession *s);
// a picture that is to outlive the next steps of a drain: the decoder gets its memory back
int be_keep(BESession *s, BEFrame *f);
// what is in the decoder is thrown away. The next access unit starts a new stream
int be_reset(BESession *s);
// takes the picture over. NULL changes the place of the one on the screen
int be_show(BESession *s, BEFrame *f, const BERect *where, int below);
// BGRA over the video, NULL takes it away
int be_bar(BESession *s, const uint8_t *pixels, const BERect *where);
int be_failed(BESession *s);
void be_close(BESession *s);

#endif
