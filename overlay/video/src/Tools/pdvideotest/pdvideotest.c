// pdvideotest.c - decodes an H.264 file on the CPU and through the decoder daemon, compares every picture and times both
// Copyright (c) 2026 The PureDarwin Project, SPDX-License-Identifier: MPL-2.0 OR BSD-2-Clause
//
// On a Pi 3 the VideoCore's samples are up to 1 away from FFmpeg's (0.064 % of them): it converts from a format of
// its own. So 1 is the tolerance, as in the earlier hwdec_compare; a broken transfer is off by tens. One line comes
// out, for the board's report and for tests:
//   video: chip ok pictures=90 different=0 missing=0 largest=1 layer=90 chip_fps=113.0 cpu_fps=93.0
//   video: chip absent pictures=90 cpu_fps=93.0
// The chip goes through the file twice, once for the time and once picture by picture against the processor. A third
// time the pictures go to a layer of the chip's own, under the framebuffer where nobody sees them: layer counts those.
// It exits 0 when the chip's pictures are right and all there, 2 without a daemon, 1 otherwise.
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#include <libavcodec/avcodec.h>
#include <libavcodec/bsf.h>
#include <libavformat/avformat.h>

#include "pdvideod_proto.h"
#include "pdvideod_layer.h"

enum { kMax = 4096, kTolerance = 1 };

typedef struct {
	AVCodecContext *c;
	AVFrame *f;
	int next;                       // packet to send
} Cpu;

typedef struct {
	int n;
	double spent;
	Cpu *against;                   // compare with these pictures
	int different, largest;
} Run;

static double
now(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

// packets of the video stream, to a file read once so the card's speed is not in the times
static AVPacket *packets[kMax];
static int nPackets;

static AVCodecParameters *
load(const char *path)
{
	AVFormatContext *fc = NULL;
	AVPacket *pkt = av_packet_alloc();
	AVCodecParameters *par;
	int s;

	if (pkt == NULL || avformat_open_input(&fc, path, NULL, NULL) < 0 || avformat_find_stream_info(fc, NULL) < 0 ||
	    (s = av_find_best_stream(fc, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0)) < 0 || (par = avcodec_parameters_alloc()) == NULL ||
	    avcodec_parameters_copy(par, fc->streams[s]->codecpar) < 0 || par->codec_id != AV_CODEC_ID_H264)
		return NULL;
	while (nPackets < kMax && av_read_frame(fc, pkt) >= 0) {
		if (pkt->stream_index == s)
			packets[nPackets++] = av_packet_clone(pkt);
		av_packet_unref(pkt);
	}
	av_packet_free(&pkt);
	avformat_close_input(&fc);
	return par;
}

static int
cpuOpen(Cpu *u, AVCodecParameters *par)
{
	memset(u, 0, sizeof(*u));
	u->c = avcodec_alloc_context3(avcodec_find_decoder(AV_CODEC_ID_H264));
	u->f = av_frame_alloc();
	if (u->c == NULL || u->f == NULL || avcodec_parameters_to_context(u->c, par) < 0)
		return -1;
	u->c->thread_count = 0;
	return avcodec_open2(u->c, NULL, NULL);
}

// the next picture into u->f: 1, 0 at the end, -1 for an error
static int
cpuNext(Cpu *u)
{
	int rc;

	while ((rc = avcodec_receive_frame(u->c, u->f)) == AVERROR(EAGAIN)) {
		if (u->next > nPackets || avcodec_send_packet(u->c, u->next < nPackets ? packets[u->next] : NULL) < 0)
			return -1;
		u->next++;
	}
	if (rc == AVERROR_EOF)
		return 0;
	return rc < 0 || (u->f->format != AV_PIX_FMT_YUV420P && u->f->format != AV_PIX_FMT_YUVJ420P) ? -1 : 1;
}

static void
cpuClose(Cpu *u)
{
	av_frame_free(&u->f);
	avcodec_free_context(&u->c);
}

static int
largest(int most, const uint8_t *a, int as, const uint8_t *b, int bs, int w, int h)
{
	for (int y = 0; y < h; y++, a += as, b += bs)
		for (int x = 0; x < w; x++) {
			int d = abs(a[x] - b[x]);
			if (d > most)
				most = d;
		}
	return most;
}

// one picture of the chip: both decoders give theirs in display order, so the processor is taken up to the same time
static int
note(Run *r, const pdvd_frame_hdr_t *p, const uint8_t *y)
{
	const uint8_t *uv = y + (size_t)p->y_stride * p->height;
	int rc, most;

	r->n++;
	if (r->against == NULL)
		return 0;
	AVFrame *f = r->against->f;
	while ((rc = cpuNext(r->against)) == 1 && f->pts < p->pts)
		;
	if (rc < 0)
		return -1;
	if (rc == 0 || f->pts != p->pts || f->width != (int)p->width || f->height != (int)p->height) {
		r->different++;
		return 0;
	}
	most = largest(0, y, p->y_stride, f->data[0], f->linesize[0], f->width, f->height);
	for (int i = 0; i < (f->height + 1) / 2; i++)
		for (int x = 0; x < (f->width + 1) / 2; x++) {
			int u = abs(uv[i * p->uv_stride + 2 * x] - f->data[1][i * f->linesize[1] + x]);
			int v = abs(uv[i * p->uv_stride + 2 * x + 1] - f->data[2][i * f->linesize[2] + x]);
			most = u > most ? u : most;
			most = v > most ? v : most;
		}
	r->different += most > kTolerance;
	if (most > r->largest)
		r->largest = most;
	return 0;
}

static int
all(int fd, void *buf, size_t n, int writing)
{
	for (uint8_t *p = buf; n > 0;) {
		ssize_t k = writing ? write(fd, p, n) : read(fd, p, n);
		if (k < 0 && errno == EINTR)
			continue;
		if (k <= 0)
			return -1;
		p += k;
		n -= (size_t)k;
	}
	return 0;
}

static int
ask(int fd, uint32_t session, uint32_t op, const void *a, uint32_t an, const void *b, uint32_t bn, pdvd_resp_hdr_t *resp, uint8_t **data)
{
	pdvd_req_hdr_t h = { PDVD_MAGIC, op, session, an + bn };

	*data = NULL;
	if (all(fd, &h, sizeof(h), 1) < 0 || (an > 0 && all(fd, (void *)a, an, 1) < 0) || (bn > 0 && all(fd, (void *)b, bn, 1) < 0) ||
	    all(fd, resp, sizeof(*resp), 0) < 0 || resp->magic != PDVD_MAGIC || resp->payload_len > PDVD_MAX_PAYLOAD)
		return -1;
	if (resp->payload_len > 0 && ((*data = malloc(resp->payload_len)) == NULL || all(fd, *data, resp->payload_len, 0) < 0))
		return -1;
	return resp->status == 0 ? 0 : -1;
}

static int
pictures(Run *r, const uint8_t *data, uint32_t len)
{
	pdvd_frame_hdr_t f;

	while (len > 0) {
		if (len < sizeof(f))
			return -1;
		memcpy(&f, data, sizeof(f));
		data += sizeof(f);
		len -= sizeof(f);
		if (f.data_len > len || f.width == 0 || f.height == 0 || f.width > 4096 || f.height > 4096 || f.y_stride < f.width ||
		    f.uv_stride < f.width || (uint64_t)f.y_stride * f.height + (uint64_t)f.uv_stride * ((f.height + 1) / 2) > f.data_len)
			return -1;
		if (note(r, &f, data) < 0)
			return -1;
		data += f.data_len;
		len -= f.data_len;
	}
	return 0;
}

// 1 without a daemon, -1 when it is there and fails
static int
chip(AVCodecParameters *par, Run *r)
{
	const char *path = getenv("PDVIDEOD_SOCK");
	struct sockaddr_un sa = { .sun_family = AF_UNIX };
	struct timeval limit = { 10, 0 };
	AVBSFContext *bsf;
	pdvd_resp_hdr_t resp;
	uint8_t *data;
	double t;
	int fd = socket(AF_UNIX, SOCK_STREAM, 0);

	snprintf(sa.sun_path, sizeof(sa.sun_path), "%s", path != NULL ? path : PDVD_SOCKET_DEFAULT);
	if (fd < 0 || connect(fd, (struct sockaddr *)&sa, sizeof(sa)) < 0)
		return 1;
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit));
	setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof(limit));
	if (av_bsf_alloc(av_bsf_get_by_name("h264_mp4toannexb"), &bsf) < 0 || avcodec_parameters_copy(bsf->par_in, par) < 0 || av_bsf_init(bsf) < 0)
		return -1;
	pdvd_create_req_t cr = { 0x61766331u, (uint32_t)par->width, (uint32_t)par->height, (uint32_t)bsf->par_out->extradata_size };
	if (ask(fd, 0, PDVD_OP_CREATE_SESSION, &cr, sizeof(cr), bsf->par_out->extradata, cr.extradata_len, &resp, &data) < 0)
		return -1;
	free(data);
	uint32_t session = resp.aux;
	t = now();
	for (int i = 0; i <= nPackets; i++) {
		AVPacket *p = i < nPackets ? av_packet_clone(packets[i]) : NULL;
		if (av_bsf_send_packet(bsf, p) < 0)
			return -1;
		for (AVPacket *out = av_packet_alloc();; av_packet_unref(out)) {
			if (av_bsf_receive_packet(bsf, out) < 0) {
				av_packet_free(&out);
				break;
			}
			pdvd_decode_req_t dr = { out->pts, 0, (uint32_t)out->size };
			if (ask(fd, session, PDVD_OP_DECODE, &dr, sizeof(dr), out->data, (uint32_t)out->size, &resp, &data) < 0)
				return -1;
			if (pictures(r, data, resp.payload_len) < 0)
				return -1;
			free(data);
		}
		av_packet_free(&p);
	}
	if (ask(fd, session, PDVD_OP_FLUSH, NULL, 0, NULL, 0, &resp, &data) < 0 || pictures(r, data, resp.payload_len) < 0)
		return -1;
	r->spent = now() - t;
	free(data);
	ask(fd, session, PDVD_OP_DESTROY_SESSION, NULL, 0, NULL, 0, &resp, &data);
	close(fd);
	av_bsf_free(&bsf);
	return 0;
}

// how many pictures the chip's own layer took, the way of the Video Player in full screen. -1 without that way
static int
layer(AVCodecParameters *par)
{
	const char *path = getenv("PDVIDEOD_SOCK");
	struct sockaddr_un sa = { .sun_family = AF_UNIX };
	struct timeval limit = { 10, 0 };
	AVBSFContext *bsf = NULL;
	AVPacket *out = av_packet_alloc();
	pdvd_resp_hdr_t resp;
	uint8_t *data;
	int fd = socket(AF_UNIX, SOCK_STREAM, 0), taken = -1;
	double stop = now() + 30;

	snprintf(sa.sun_path, sizeof(sa.sun_path), "%s", path != NULL ? path : PDVD_SOCKET_DEFAULT);
	if (fd < 0 || out == NULL || connect(fd, (struct sockaddr *)&sa, sizeof(sa)) < 0)
		return -1;
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit));
	setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof(limit));
	if (av_bsf_alloc(av_bsf_get_by_name("h264_mp4toannexb"), &bsf) < 0 || avcodec_parameters_copy(bsf->par_in, par) < 0 || av_bsf_init(bsf) < 0)
		goto done;
	pdvl_create_req_t cr = { (uint32_t)par->width, (uint32_t)par->height, par->height >= 720, (uint32_t)bsf->par_out->extradata_size };
	if (ask(fd, 0, PDVL_OP_CREATE, &cr, sizeof(cr), bsf->par_out->extradata, cr.extradata_len, &resp, &data) < 0)
		goto done;
	free(data);
	uint32_t session = resp.aux;
	taken = 0;
	for (int i = 0; i <= nPackets; i++) {
		AVPacket *p = i < nPackets ? av_packet_clone(packets[i]) : NULL;
		int rc = av_bsf_send_packet(bsf, p);
		av_packet_free(&p);
		if (rc < 0)
			goto done;
		for (;;) {
			int last = av_bsf_receive_packet(bsf, out) < 0;
			if (last && i < nPackets)
				break;
			pdvd_decode_req_t dr = { last ? 0 : out->pts, 0, last ? 0 : (uint32_t)out->size };
			do {    // full: what it gave is shown, then there is room
				rc = ask(fd, session, last ? PDVL_OP_FLUSH : PDVD_OP_DECODE, &dr, last ? 0 : sizeof(dr), out->data, dr.data_len, &resp, &data);
				if (rc < 0 && (data == NULL && resp.status != -EAGAIN))
					goto done;
				uint32_t n = resp.aux, again = resp.status == -EAGAIN;
				for (uint32_t k = 0; k < n; k++) {
					pdvd_frame_hdr_t f;
					uint8_t *none;
					memcpy(&f, data + k * sizeof(f), sizeof(f));
					pdvl_show_req_t sr = { f.y_stride, PDVL_BELOW, 0, 0, f.width, f.height };
					if (ask(fd, session, PDVL_OP_SHOW, &sr, sizeof(sr), NULL, 0, &resp, &none) < 0) {
						free(data);
						goto done;
					}
					taken++;
				}
				free(data);
				rc = again;
			} while (rc && now() < stop);
			av_packet_unref(out);
			if (last || rc)
				break;
		}
	}
	ask(fd, session, PDVD_OP_DESTROY_SESSION, NULL, 0, NULL, 0, &resp, &data);
done:
	close(fd);
	av_packet_free(&out);
	av_bsf_free(&bsf);
	return taken;
}

int
main(int argc, char **argv)
{
	Run timed = { 0 }, compared = { 0 };
	AVCodecParameters *par;
	Cpu u;
	double t, cpuFps;
	int rc, n = 0, missing;

	av_log_set_level(AV_LOG_ERROR);
	if (argc != 2) {
		fprintf(stderr, "usage: pdvideotest file.mp4\n");
		return 64;
	}
	if ((par = load(argv[1])) == NULL || nPackets == 0 || cpuOpen(&u, par) < 0) {
		printf("video: file not decoded\n");
		return 1;
	}
	t = now();
	while ((rc = cpuNext(&u)) == 1)
		n++;
	cpuFps = n / (now() - t);
	cpuClose(&u);
	if (rc < 0 || n == 0) {
		printf("video: file not decoded\n");
		return 1;
	}
	if ((rc = chip(par, &timed)) == 1) {
		printf("video: chip absent pictures=%d cpu_fps=%.1f\n", n, cpuFps);
		return 2;
	}
	if (rc == 0) {
		if (cpuOpen(&u, par) < 0)
			return 1;
		compared.against = &u;
		rc = chip(par, &compared);
		cpuClose(&u);
	}
	int layered = rc == 0 ? layer(par) : -1;
	// the end of the file is where the VideoCore has lost pictures before
	missing = n - (timed.n < compared.n ? timed.n : compared.n);
	printf("video: chip %s pictures=%d different=%d missing=%d largest=%d layer=%d chip_fps=%.1f cpu_fps=%.1f\n",
	    rc != 0 ? "failed" : compared.different ? "wrong" : missing != 0 ? "short" : "ok", compared.n, compared.different, missing,
	    compared.largest, layered, timed.spent > 0 ? timed.n / timed.spent : 0, cpuFps);
	return rc != 0 || compared.different != 0 || missing != 0;
}
