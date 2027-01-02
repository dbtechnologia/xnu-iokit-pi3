// movie_test.c - plays a file with PDMovie on the build machine and checks what reaches the screen.
// The test clip's top left corner carries the picture's number in 8 black or white squares
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "PDMovie.h"

static uint8_t *px;
static int W, H, ended, commits, last = -1, back, maxNo;
static void *acquire(void *c, int w, int h, int *pitch) { px = realloc(px, w * h * 4); W = w; H = h; *pitch = w * 4; return px; }
static int number(void)
{
	int n = 0;
	for (int b = 0; b < 8; b++) {
		int x = (b * 32 + 16) * W / 640, y = 16 * H / 360;
		n |= (px[(y * W + x) * 4 + 1] > 128) << b;
	}
	return n;
}
static int commit(void *c, void *p, int w, int h)
{
	int n = number();
	commits++;
	if (n < last) back++;
	if (n > maxNo) maxNo = n;
	last = n;
	return 0;
}
static void cancel(void *c, void *p) { }
static void end(void *c) { ended = 1; }
#define CHECK(x, ...) do { if (!(x)) { printf("FAIL: " __VA_ARGS__); printf("\n"); bad = 1; } } while (0)

int main(int argc, char **argv)
{
	PDMovieOutput o = { NULL, acquire, commit, cancel, end };
	char why[200] = "";
	int bad = 0, wantHW = atoi(argv[2]), frames = atoi(argv[3]);
	unsigned long shown, dropped;
	PDMovieInfo i;
	PDMovie *m = PDMovieOpen(argv[1], &o, why, sizeof(why));
	if (!m) { printf("FAIL: open: %s\n", why); return 1; }
	PDMovieGetInfo(m, &i);
	printf("%s %dx%d %.2f fps %.2f s\n", i.codec, i.width, i.height, i.fps, i.duration);
	PDMovieSetSize(m, 854, 480);
	usleep(400000);
	CHECK(commits == 1 && last == 0, "the first picture shows while it is paused: %d shown, number %d", commits, last);
	PDMoviePlay(m);
	usleep(1000000);
	CHECK(PDMovieHardware(m) == wantHW, "hardware %d, wanted %d", PDMovieHardware(m), wantHW);
	for (int k = 0; k < 150 && !ended; k++) usleep(100000);
	PDMovieGetCounts(m, &shown, &dropped);
	printf("played: %lu shown, %lu dropped, last number %d, %d backwards\n", shown, dropped, last, back);
	CHECK(ended, "the end was not told");
	CHECK(last == frames - 1, "the last picture is %d of %d", last, frames - 1);
	CHECK(shown + dropped == (unsigned long)frames && dropped < 5, "%lu shown and %lu dropped of %d", shown, dropped, frames);
	CHECK(back == 0, "%d pictures out of order", back);
	// to 2 s, paused: that very picture
	PDMovieSeek(m, 2.0);
	usleep(700000);
	CHECK(last == (int)lround(2.0 * i.fps), "after the seek to 2 s number %d shows", last);
	CHECK(fabs(PDMovieTime(m) - 2.0) < 0.01, "time %.3f after the seek", PDMovieTime(m));
	PDMovieSetSize(m, 320, 180);
	usleep(300000);
	CHECK(W == 320 && last == (int)lround(2.0 * i.fps), "resized while paused: %d wide, number %d", W, last);
	PDMoviePlay(m);
	usleep(1500000);
	PDMoviePause(m);
	double t = PDMovieTime(m);
	usleep(200000);
	CHECK(t > 2.2 && t < 3.6 && PDMovieTime(m) == t, "after 1.5 s from 2 s the time is %.2f", t);
	CHECK(abs(last - (int)(t * i.fps)) <= 2, "number %d at %.2f s", last, t);
	for (int k = 0; k < 12; k++) { PDMovieSeek(m, k % 4); usleep(30000); }   // many in a row
	usleep(700000);
	CHECK(last == (int)lround(3 * i.fps), "after many seeks number %d", last);
	PDMovieSetLoop(m, 1);
	ended = 0;
	PDMovieSeek(m, i.duration - 0.5);
	PDMoviePlay(m);
	usleep(2500000);
	CHECK(!ended && PDMoviePlaying(m) && PDMovieTime(m) < i.duration - 0.5, "loop: ended %d, time %.2f", ended, PDMovieTime(m));
	PDMovieClose(m);
	printf(bad ? "FAILED\n" : "ok\n");
	return bad;
}
