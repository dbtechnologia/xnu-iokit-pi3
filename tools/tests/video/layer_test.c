// layer_test.c - full screen over the decoder's stand-in: which pictures its layer shows, in what order, and that the
// window gets them back. The stand-in writes what it shows to $BE_SCREEN
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "PDMovie.h"

static uint8_t *px;
static int W, H;
static _Atomic int last = -1, commits, black, ended;
static void *acquire(void *c, int w, int h, int *pitch) { px = realloc(px, w * h * 4); W = w; H = h; *pitch = w * 4; return px; }
static int commit(void *c, void *p, int w, int h)
{
	int n = 0;
	size_t sum = 0;
	for (int b = 0; b < 8; b++) n |= (px[(16 * H / 360 * W + (b * 32 + 16) * W / 640) * 4 + 1] > 128) << b;
	for (int i = 0; i < w * h * 4; i += 4) sum += px[i];
	black += sum == 0;
	commits++;
	last = sum == 0 ? -1 : n;
	return 0;
}
static void cancel(void *c, void *p) { }
static void end(void *c) { ended = 1; }

typedef struct { char what[16]; int n, x, y, w, h; } Line;
static Line lines[4096];
static int nLines;
static void look(void)
{
	FILE *f = fopen(getenv("BE_SCREEN"), "r");
	nLines = 0;
	while (f && nLines < 4096 && fscanf(f, "%15s %d %d %d %d %d", lines[nLines].what, &lines[nLines].n, &lines[nLines].x, &lines[nLines].y,
	    &lines[nLines].w, &lines[nLines].h) == 6) nLines++;
	if (f) fclose(f);
}
static Line *newest(const char *what)
{
	look();
	for (int i = nLines; i-- > 0;) if (!strcmp(lines[i].what, what)) return &lines[i];
	return NULL;
}
#define CHECK(x, ...) do { if (!(x)) { printf("FAIL: " __VA_ARGS__); printf("\n"); bad = 1; } } while (0)

// layer_test clip mode: 1 the layer works, 0 it is refused or fails on the way
int main(int argc, char **argv)
{
	PDMovieOutput o = { NULL, acquire, commit, cancel, end };
	char why[200] = "";
	int bad = 0, works = atoi(argv[2]), shows = 0, back = 0, prev = -1;
	uint8_t bar[8 * 4 * 4];
	unsigned long shown, dropped;
	Line *l;
	PDMovie *m = PDMovieOpen(argv[1], &o, why, sizeof(why));
	if (!m) { printf("FAIL: open: %s\n", why); return 1; }
	memset(bar, 7, sizeof(bar));
	PDMovieSetSize(m, 640, 360);
	PDMoviePlay(m);
	usleep(500000);
	CHECK(!PDMovieOnLayer(m) && commits > 5, "in the window first: %d shown", commits);
	PDMovieSetBar(m, bar, 8 * 4, 50, 60, 8, 4);
	PDMovieSetLayer(m, 1, 10, 20);          // the key pictures are 1.5 s apart
	usleep(1700000);
	CHECK(PDMovieOnLayer(m) == works, "layer %d, wanted %d", PDMovieOnLayer(m), works);
	CHECK(PDMovieHardware(m), "the decoder is still the chip's");
	for (int k = 0; k < 60 && !ended; k++) usleep(100000);
	PDMovieGetCounts(m, &shown, &dropped);
	look();
	for (int i = 0; i < nLines; i++) {
		if (strcmp(lines[i].what, "show")) continue;
		shows++;
		if (lines[i].n < prev) back++;
		prev = lines[i].n;
		if (works && (lines[i].x != 10 || lines[i].y != 20 || lines[i].w != 640)) CHECK(0, "picture %d at %d,%d", prev, lines[i].x, lines[i].y);
	}
	printf("full screen: %lu shown, %lu dropped, %d of them on the layer, last %d\n", shown, dropped, shows, works ? prev : last);
	CHECK(ended, "the end was not told");
	CHECK(shown + dropped >= 149 && dropped < 8, "%lu shown, %lu dropped", shown, dropped);
	CHECK(back == 0, "%d out of order", back);
	if (works) {
		CHECK(shows >= 95 && prev == 149, "%d on the layer, last %d", shows, prev);
		CHECK(black == 1, "%d black pictures under it", black);
		CHECK((l = newest("bar")) && l->n == 7 && l->x == 50 && l->w == 8, "the bar over it");
		// a seek while it is paused keeps the layer
		PDMovieSeek(m, 2.0);
		usleep(600000);
		CHECK((l = newest("show")) && l->n == 60, "after the seek %d shows", l ? l->n : -1);
		CHECK(newest("gone") == NULL, "the layer went for a seek");
		for (int k = 0; k < 12; k++) { PDMovieSeek(m, k % 4); usleep(30000); }
		usleep(600000);
		CHECK((l = newest("show")) && l->n == 90, "after many seeks %d shows", l ? l->n : -1);
		PDMovieSetBar(m, NULL, 0, 0, 0, 0, 0);
		PDMovieSetLayer(m, 1, 30, 40);
		usleep(200000);
		CHECK((l = newest("bar")) && l->n == -1, "the bar stays");
		CHECK((l = newest("place")) && l->x == 30 && l->y == 40, "it did not move");
		// out of full screen, paused: the very picture, in the window, and the layer gone
		PDMovieSetLayer(m, 0, 0, 0);
		usleep(600000);
		CHECK(newest("gone") != NULL && !PDMovieOnLayer(m), "the layer stays over the window");
		CHECK(last == 90, "back in the window %d shows", last);
	} else {
		CHECK(last == 149, "the window's last is %d", last);
	}
	// at the end of the file, out of full screen
	ended = 0;
	PDMovieSetLayer(m, 1, 0, 0);
	PDMovieSeek(m, 4.5);
	PDMoviePlay(m);
	usleep(1200000);
	CHECK(ended, "the second end was not told");
	PDMovieSetLayer(m, 0, 0, 0);
	usleep(600000);
	CHECK(last == 149, "after the end the window shows %d", last);
	PDMovieClose(m);
	printf(bad ? "FAILED\n" : "ok\n");
	return bad;
}
