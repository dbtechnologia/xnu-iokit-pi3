// PDMovie.h - plays a movie file: H.264 on the board's decoder where there is one, the rest on the CPU
// Copyright (c) 2026 The PureDarwin Project, SPDX-License-Identifier: MPL-2.0 OR BSD-2-Clause
#ifndef PDMOVIE_H
#define PDMOVIE_H

#include <stddef.h>

typedef struct PDMovie PDMovie;

typedef struct {
	int width, height;              // as shown: the pixels made square and the picture upright
	int codedWidth, codedHeight;
	double duration;                // seconds, 0 when the file does not say
	double fps;
	int hasVideo, hasAudio;
	char codec[32];
} PDMovieInfo;

// where the pictures go. Called on the movie's own thread
typedef struct {
	void *ctx;
	void *(*acquire)(void *ctx, int width, int height, int *pitch);         // BGRX, NULL when none is free
	int (*commit)(void *ctx, void *pixels, int width, int height);
	void (*cancel)(void *ctx, void *pixels);
	void (*ended)(void *ctx);
} PDMovieOutput;

PDMovie *PDMovieOpen(const char *path, const PDMovieOutput *out, char *why, size_t whyLen);
void PDMovieClose(PDMovie *m);
void PDMovieGetInfo(PDMovie *m, PDMovieInfo *info);
void PDMovieSetSize(PDMovie *m, int width, int height);         // the picture's size on the screen
void PDMoviePlay(PDMovie *m);
void PDMoviePause(PDMovie *m);
int PDMoviePlaying(PDMovie *m);
void PDMovieSeek(PDMovie *m, double seconds);
double PDMovieTime(PDMovie *m);
void PDMovieSetVolume(PDMovie *m, float volume);                // 0 to 1
void PDMovieSetLoop(PDMovie *m, int loop);
// full screen: the pictures go from the decoder to a layer of the chip's own, over the framebuffer, at x, y on the
// screen. Where the board or the file does not do that, they keep going to the output
void PDMovieSetLayer(PDMovie *m, int on, int x, int y);
// what floats over the pictures, BGRA premultiplied, because the layer covers the framebuffer's. NULL takes it away
void PDMovieSetBar(PDMovie *m, const void *pixels, int pitch, int x, int y, int width, int height);
int PDMovieOnLayer(PDMovie *m);                                 // 1 while the pictures go there
int PDMovieHardware(PDMovie *m);                                // 1 while the board's decoder does the work
void PDMovieGetCounts(PDMovie *m, unsigned long *shown, unsigned long *dropped);

#endif
