// scale_test.c - PDVideoScale.h against the same sums done in floating point
#include <math.h>
#include <stdio.h>
#include "PDVideoScale.h"

static double at(const uint8_t *p, int st, int step, int w, int h, double x, double y)
{
	if (x < 0) x = 0;
	if (y < 0) y = 0;
	if (x > w - 1) x = w - 1;
	if (y > h - 1) y = h - 1;
	int x0 = (int)x, y0 = (int)y, x1 = x0 < w - 1 ? x0 + 1 : x0, y1 = y0 < h - 1 ? y0 + 1 : y0;
	double fx = x - x0, fy = y - y0;
	return (p[y0 * st + x0 * step] * (1 - fx) + p[y0 * st + x1 * step] * fx) * (1 - fy) +
	    (p[y1 * st + x0 * step] * (1 - fx) + p[y1 * st + x1 * step] * fx) * fy;
}
static double clamp(double v) { return v < 0 ? 0 : v > 255 ? 255 : v; }

static int one(int sw, int sh, int dw, int dh, int nv12, int hd, int full)
{
	int ys = sw + 13, cw = (sw + 1) / 2, ch = (sh + 1) / 2, cs = (nv12 ? 2 * cw : cw) + 7, pitch = dw * 4 + 16;
	uint8_t *y = malloc(ys * sh), *u = malloc(cs * ch), *v = malloc(cs * ch), *d = malloc(pitch * dh);
	for (int j = 0; j < sh; j++) for (int i = 0; i < sw; i++) y[j * ys + i] = (uint8_t)(128 + 127 * sin(i * .11 + j * .07));
	for (int j = 0; j < ch; j++) for (int i = 0; i < cw; i++) {
		uint8_t a = (uint8_t)(128 + 120 * sin(i * .09 - j * .05)), b = (uint8_t)(128 + 120 * cos(i * .06 + j * .1));
		if (nv12) { u[j * cs + 2 * i] = a; u[j * cs + 2 * i + 1] = b; } else { u[j * cs + i] = a; v[j * cs + i] = b; }
	}
	PDVPicture p = { y, u, nv12 ? NULL : v, ys, cs, sw, sh, hd, full };
	PDVScaler s = { 0 };
	pdvScalerSet(&s, sw, sh, dw, dh);
	pdvConvert(&s, &p, d, pitch, 0, (dh / 2) & ~1);
	pdvConvert(&s, &p, d, pitch, (dh / 2) & ~1, dh);
	double kr = hd ? .2126 : .299, kb = hd ? .0722 : .114, kg = 1 - kr - kb, worst = 0, sum = 0;
	double ya = full ? 1 : 255 / 219., ca = full ? 1 : 255 / 224.;
	int dcw = (dw + 1) / 2, dch = (dh + 1) / 2;
	for (int j = 0; j < dh; j++) for (int i = 0; i < dw; i++) {
		double Y = at(y, ys, 1, sw, sh, (i + .5) * sw / dw - .5, (j + .5) * sh / dh - .5);
		double cx = (i / 2 + .5) * cw / dcw - .5, cy = (j / 2 + .5) * ch / dch - .5;
		double U = at(u, cs, nv12 ? 2 : 1, cw, ch, cx, cy) - 128, V = at(nv12 ? u + 1 : v, cs, nv12 ? 2 : 1, cw, ch, cx, cy) - 128;
		Y = (Y - (full ? 0 : 16)) * ya;
		if (Y < 0) Y = 0;
		U *= ca; V *= ca;
		double c[3] = { Y + 2 * (1 - kb) * U, Y - 2 * kb * (1 - kb) / kg * U - 2 * kr * (1 - kr) / kg * V, Y + 2 * (1 - kr) * V };
		for (int k = 0; k < 3; k++) {
			double e = fabs(clamp(c[k]) - d[j * pitch + i * 4 + k]);
			if (e > worst) worst = e;
			sum += e;
		}
	}
	double mean = sum / (3. * dw * dh);
	int ok = worst <= 6 && mean < 1.5;
	printf("%s %dx%d to %dx%d%s%s%s: worst %.1f, mean %.2f\n", ok ? "ok  " : "FAIL", sw, sh, dw, dh, nv12 ? " nv12" : "", hd ? " 709" : " 601",
	    full ? " full" : "", worst, mean);
	pdvScalerFree(&s);
	free(y); free(u); free(v); free(d);
	return !ok;
}

int main(void)
{
	int bad = 0;
	for (int k = 0; k < 8; k++) {
		bad += one(640, 360, 640, 360, k & 1, k >> 1 & 1, k >> 2);
		bad += one(320, 180, 853, 480, k & 1, k >> 1 & 1, k >> 2);
		bad += one(641, 361, 333, 251, k & 1, k >> 1 & 1, k >> 2);
	}
	return bad != 0;
}
