// PDVideoScale.h - a YUV 4:2:0 picture to BGRX at the size it is shown, on the CPU
// Copyright (c) 2026 The PureDarwin Project, SPDX-License-Identifier: MPL-2.0 OR BSD-2-Clause
//
// Rows are resampled across once, as they come from the picture, then blended downwards and turned to RGB
// sixteen pixels at a time. Bands of rows are independent, so each core takes one.
#ifndef PDVIDEOSCALE_H
#define PDVIDEOSCALE_H

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#if defined(__aarch64__) || defined(__arm64__)
#include <arm_neon.h>
#define PDV_NEON 1
#endif

typedef struct {
	const uint8_t *y, *u, *v;       // for NV12 u is the pair plane and v is NULL
	int yStride, cStride;
	int width, height;
	int hd;                         // BT.709, otherwise BT.601
	int full;                       // full range, otherwise 16 to 235
} PDVPicture;

typedef struct {
	int16_t y, rv, gu, gv, bu;      // times 64
	uint8_t black;
} PDVMatrix;

static inline PDVMatrix
pdvMatrix(int hd, int full)
{
	static const PDVMatrix m[4] = {
		{ 75, 102, 25, 52, 129, 16 }, { 64, 90, 22, 46, 113, 0 },
		{ 75, 115, 14, 34, 135, 16 }, { 64, 101, 12, 30, 119, 0 },
	};
	return m[(hd ? 2 : 0) + (full ? 1 : 0)];
}

static inline uint8_t
pdvClamp(int v)
{
	return v < 0 ? 0 : v > 255 ? 255 : (uint8_t)v;
}

// one row to BGRX. u and v hold a value for every two pixels
static inline void
pdvRowRGB(uint8_t *dst, const uint8_t *y, const uint8_t *u, const uint8_t *v, int w, PDVMatrix m)
{
	int i = 0;
#ifdef PDV_NEON
	const uint8x16_t black = vdupq_n_u8(m.black), opaque = vdupq_n_u8(255);
	const uint8x8_t cy = vdup_n_u8((uint8_t)m.y), mid = vdup_n_u8(128);

	for (; i + 16 <= w; i += 16) {
		uint8x16_t yy = vqsubq_u8(vld1q_u8(y + i), black);
		int16x8_t yl = vreinterpretq_s16_u16(vmull_u8(vget_low_u8(yy), cy));
		int16x8_t yh = vreinterpretq_s16_u16(vmull_u8(vget_high_u8(yy), cy));
		int16x8_t cu = vreinterpretq_s16_u16(vsubl_u8(vld1_u8(u + i / 2), mid));
		int16x8_t cv = vreinterpretq_s16_u16(vsubl_u8(vld1_u8(v + i / 2), mid));
		int16x8_t r = vmulq_n_s16(cv, m.rv), b = vmulq_n_s16(cu, m.bu);
		int16x8_t g = vmlaq_n_s16(vmulq_n_s16(cu, m.gu), cv, m.gv);
		uint8x16x4_t out;

		out.val[0] = vcombine_u8(vqrshrun_n_s16(vqaddq_s16(yl, vzip1q_s16(b, b)), 6), vqrshrun_n_s16(vqaddq_s16(yh, vzip2q_s16(b, b)), 6));
		out.val[1] = vcombine_u8(vqrshrun_n_s16(vqsubq_s16(yl, vzip1q_s16(g, g)), 6), vqrshrun_n_s16(vqsubq_s16(yh, vzip2q_s16(g, g)), 6));
		out.val[2] = vcombine_u8(vqrshrun_n_s16(vqaddq_s16(yl, vzip1q_s16(r, r)), 6), vqrshrun_n_s16(vqaddq_s16(yh, vzip2q_s16(r, r)), 6));
		out.val[3] = opaque;
		vst4q_u8(dst + 4 * i, out);
	}
#endif
	for (; i < w; i++) {
		int yy = y[i] > m.black ? (y[i] - m.black) * m.y : 0, cu = u[i / 2] - 128, cv = v[i / 2] - 128;
		dst[4 * i] = pdvClamp((yy + m.bu * cu + 32) >> 6);
		dst[4 * i + 1] = pdvClamp((yy - m.gu * cu - m.gv * cv + 32) >> 6);
		dst[4 * i + 2] = pdvClamp((yy + m.rv * cv + 32) >> 6);
		dst[4 * i + 3] = 255;
	}
}

static inline void
pdvBlend(uint8_t *dst, const uint8_t *a, const uint8_t *b, int n, int f)      // f: how much of b, of 128
{
	int i = 0;
#ifdef PDV_NEON
	const uint8x8_t fb = vdup_n_u8((uint8_t)f), fa = vdup_n_u8((uint8_t)(128 - f));

	for (; i + 16 <= n; i += 16) {
		uint8x16_t va = vld1q_u8(a + i), vb = vld1q_u8(b + i);
		uint16x8_t lo = vmlal_u8(vmull_u8(vget_low_u8(va), fa), vget_low_u8(vb), fb);
		uint16x8_t hi = vmlal_u8(vmull_u8(vget_high_u8(va), fa), vget_high_u8(vb), fb);
		vst1q_u8(dst + i, vcombine_u8(vrshrn_n_u16(lo, 7), vrshrn_n_u16(hi, 7)));
	}
#endif
	for (; i < n; i++)
		dst[i] = (uint8_t)((a[i] * (128 - f) + b[i] * f + 64) >> 7);
}

// where the samples of a line of n come from in one of src: 16.16 positions of sample centres
static inline int32_t
pdvPos(int i, int n, int src, int *f)
{
	int64_t p = ((2 * (int64_t)i + 1) * src * 65536 / n - 65536) / 2;

	if (p < 0)
		p = 0;
	if (p >= (int64_t)(src - 1) << 16) {
		*f = 0;
		return src - 1;
	}
	*f = (int)((p >> 9) & 127);
	return (int32_t)(p >> 16);
}

typedef struct {
	int dstW, dstH, srcW, srcH;
	int32_t *yx, *cx;               // position << 8 | fraction
} PDVScaler;

static inline void
pdvScalerFree(PDVScaler *s)
{
	free(s->yx);
	free(s->cx);
	memset(s, 0, sizeof(*s));
}

static inline int
pdvScalerSet(PDVScaler *s, int srcW, int srcH, int dstW, int dstH)
{
	int f, cw = (dstW + 1) / 2, scw = (srcW + 1) / 2;

	if (s->dstW == dstW && s->dstH == dstH && s->srcW == srcW && s->srcH == srcH)
		return 0;
	pdvScalerFree(s);
	s->yx = malloc((size_t)dstW * sizeof(*s->yx));
	s->cx = malloc((size_t)cw * sizeof(*s->cx));
	if (s->yx == NULL || s->cx == NULL) {
		pdvScalerFree(s);
		return -1;
	}
	for (int i = 0; i < dstW; i++) {
		int32_t p = pdvPos(i, dstW, srcW, &f);
		s->yx[i] = p << 8 | f;
	}
	for (int i = 0; i < cw; i++) {
		int32_t p = pdvPos(i, cw, scw, &f);
		s->cx[i] = p << 8 | f;
	}
	s->dstW = dstW;
	s->dstH = dstH;
	s->srcW = srcW;
	s->srcH = srcH;
	return 0;
}

static inline void
pdvAcross(uint8_t *dst, const uint8_t *src, const int32_t *x, int n, int step)
{
	for (int i = 0; i < n; i++) {
		const uint8_t *p = src + (x[i] >> 8) * step;
		int f = x[i] & 127;
		dst[i] = f == 0 ? p[0] : (uint8_t)((p[0] * (128 - f) + p[step] * f + 64) >> 7);
	}
}

static inline void
pdvSplit(uint8_t *u, uint8_t *v, const uint8_t *uv, int n)
{
	int i = 0;
#ifdef PDV_NEON
	for (; i + 16 <= n; i += 16) {
		uint8x16x2_t p = vld2q_u8(uv + 2 * i);
		vst1q_u8(u + i, p.val[0]);
		vst1q_u8(v + i, p.val[1]);
	}
#endif
	for (; i < n; i++) {
		u[i] = uv[2 * i];
		v[i] = uv[2 * i + 1];
	}
}

// the last two source rows resampled across, kept while the rows below still need them
typedef struct {
	int row[2];
	uint8_t *line[2];
} PDVLines;

static inline const uint8_t *
pdvLine(PDVLines *l, int row, int keep, const uint8_t *src, const int32_t *x, int n, int step, int same)
{
	int k;

	if (l->row[0] == row)
		return l->line[0];
	if (l->row[1] == row)
		return l->line[1];
	if (same && step == 1)
		return src;
	k = l->row[0] == keep ? 1 : 0;
	if (same) {
		for (int i = 0; i < n; i++)
			l->line[k][i] = src[i * step];
	} else {
		pdvAcross(l->line[k], src, x, n, step);
	}
	l->row[k] = row;
	return l->line[k];
}

// rows first to last (not included) of the picture at the scaler's size
static inline int
pdvConvert(const PDVScaler *s, const PDVPicture *p, uint8_t *dst, int pitch, int first, int last)
{
	const int w = s->dstW, cw = (w + 1) / 2, ch = (s->dstH + 1) / 2, sch = (s->srcH + 1) / 2;
	const int same = s->dstW == s->srcW, step = p->v == NULL ? 2 : 1;
	const PDVMatrix m = pdvMatrix(p->hd, p->full);
	const size_t line = ((size_t)w + 31) & ~(size_t)15;
	uint8_t *mem = malloc(line * 9);
	PDVLines ly = { { -1, -1 }, { mem, mem + line } }, lu = { { -1, -1 }, { mem + 2 * line, mem + 3 * line } };
	PDVLines lv = { { -1, -1 }, { mem + 4 * line, mem + 5 * line } };
	uint8_t *by = mem + 6 * line, *bu = mem + 7 * line, *bv = mem + 8 * line;
	int lastC = -1;
	const uint8_t *cu = NULL, *cv = NULL;

	if (mem == NULL)
		return -1;
	for (int r = first; r < last; r++) {
		int f, y0 = pdvPos(r, s->dstH, s->srcH, &f), c = r / 2;
		const uint8_t *a = pdvLine(&ly, y0, y0 + 1, p->y + (size_t)y0 * p->yStride, s->yx, w, 1, same), *row = a;

		if (f != 0) {
			const uint8_t *b = pdvLine(&ly, y0 + 1, y0, p->y + (size_t)(y0 + 1) * p->yStride, s->yx, w, 1, same);
			pdvBlend(by, a, b, w, f);
			row = by;
		}
		if (c != lastC) {
			int cf, c0 = pdvPos(c, ch, sch, &cf);
			const uint8_t *ub = p->u + (size_t)c0 * p->cStride, *vb = step == 2 ? ub + 1 : p->v + (size_t)c0 * p->cStride;

			if (same && step == 2 && cf == 0) {
				pdvSplit(bu, bv, ub, cw);
				cu = bu;
				cv = bv;
			} else {
				cu = pdvLine(&lu, c0, c0 + 1, ub, s->cx, cw, step, same);
				cv = pdvLine(&lv, c0, c0 + 1, vb, s->cx, cw, step, same);
				if (cf != 0) {
					const uint8_t *u1 = pdvLine(&lu, c0 + 1, c0, ub + p->cStride, s->cx, cw, step, same);
					const uint8_t *v1 = pdvLine(&lv, c0 + 1, c0, vb + p->cStride, s->cx, cw, step, same);
					pdvBlend(bu, cu, u1, cw, cf);
					pdvBlend(bv, cv, v1, cw, cf);
					cu = bu;
					cv = bv;
				}
			}
			lastC = c;
		}
		pdvRowRGB(dst + (size_t)r * pitch, row, cu, cv, w, m);
	}
	free(mem);
	return 0;
}

#endif
