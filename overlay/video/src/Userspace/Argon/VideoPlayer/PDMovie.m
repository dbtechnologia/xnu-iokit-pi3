// PDMovie.m - plays a movie file: H.264 on the board's decoder where there is one, the rest on the CPU
// Copyright (c) 2026 The PureDarwin Project, SPDX-License-Identifier: MPL-2.0 OR BSD-2-Clause
//
// Plain C (the .m is for the build's sake). One thread reads the file, one decodes the pictures, one shows
// them at their time, the audio queue's own decodes the sound. Sound leads: each buffer that ends tells
// what is heard now, and the pictures follow that clock.

#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/uio.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <AudioToolbox/AudioToolbox.h>
#endif

#include <libavcodec/avcodec.h>
#include <libavcodec/bsf.h>
#include <libavformat/avformat.h>
#include <libavutil/display.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

#include "PDMovie.h"
#include "PDVideoScale.h"
#include "pdvideod_proto.h"
#include "pdvideod_layer.h"

enum {
	kFrames = 4,                    // pictures decoded ahead
	kQueueBytes = 24 << 20,
	kQueuePackets = 600,
	kBands = 3,                     // cores a picture's conversion is spread over
	kRate = 48000,
	kAudioBuffers = 5,
	kAudioFrames = 1920,            // 40 ms
	kSocketMs = 5000,
	kNumbers = 64,                  // pictures in one answer of a layer session
};

// ---- packets on their way to a decoder

typedef struct Node {
	struct Node *next;
	AVPacket *pkt;                  // NULL: the end of the file
	int serial;
} Node;

typedef struct {
	Node *head, *tail;
	int count;
	size_t bytes;
} Queue;

typedef struct {
	int ok, serial;
	double pts;
	PDVPicture pic;
	uint8_t *mem;                   // malloc'd planes
	AVFrame *av;                    // or a decoder's own
	uint32_t layer;                 // or its number in the chip
	int sent;
} Shot;

struct PDMovie {
	PDMovieOutput out;
	PDMovieInfo info;
	AVFormatContext *fc;
	AVStream *vs, *as;
	int rotation;                   // clockwise degrees to turn a picture
	double start;                   // the file's own first time

	pthread_mutex_t lock;           // everything below, up to the threads
	pthread_cond_t cond;
	int quit, playing, loop, failed;
	int serial;                     // one more for every seek
	double seekTo;
	int seekAsked, held;            // held: the clock waits for the first picture after a seek
	int eofRead, videoDone, audioDone, endTold;
	Queue vq, aq;
	Shot shots[kFrames + 4];
	int nShots;
	double clock;                   // media time at `anchor`
	double anchor;
	int width, height, redraw;
	float volume;
	int hardware, noHardware;
	int wantLayer, noLayer, onLayer, layerX, layerY;
	uint8_t *bar;                   // over the layer
	int barX, barY, barW, barH, barChanged;
	unsigned long shown, dropped;

	pthread_t reader, decoder, shower;
	int threads;

	// the decode thread's
	AVCodecContext *vc;
	AVBSFContext *annexb;
	struct SwsContext *sws;
	int sock;
	uint32_t session;
	int layered;                    // the session's pictures stay in the chip
	int flushAtOnce;                // the daemon knows only that
	uint32_t skipped;
	pthread_mutex_t wire;           // the show thread asks a layer session too

	// the audio thread's
	AVCodecContext *ac;
	SwrContext *swr;
	int aSerial, aEnded;
	uint8_t *pcm;
	int pcmFrames, pcmPos;
	double pcmPts;
#ifdef __APPLE__
	AudioQueueRef queue;
	struct { AudioQueueBufferRef b; double pts; int serial, real; } queued[kAudioBuffers];
	int nQueued;
#endif
	Shot last;                      // on the screen now, for a redraw at another size
	PDVScaler scaler;
};

static double
now(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static void
waitFor(PDMovie *m, double seconds)
{
	struct timeval tv;
	struct timespec until;
	double t;

	gettimeofday(&tv, NULL);
	t = (double)tv.tv_sec + (double)tv.tv_usec / 1e6 + seconds;
	until.tv_sec = (time_t)t;
	until.tv_nsec = (long)((t - (double)until.tv_sec) * 1e9);
	pthread_cond_timedwait(&m->cond, &m->lock, &until);
}

// the lock is held for these four

static double
clockNow(PDMovie *m)
{
	return m->playing && !m->held ? m->clock + now() - m->anchor : m->clock;
}

static void
clockSet(PDMovie *m, double t)
{
	m->clock = t;
	m->anchor = now();
}

static void
queuePut(PDMovie *m, Queue *q, AVPacket *pkt)
{
	Node *n = calloc(1, sizeof(*n));

	if (n == NULL) {
		av_packet_free(&pkt);
		return;
	}
	n->pkt = pkt;
	n->serial = m->serial;
	if (q->tail != NULL)
		q->tail->next = n;
	else
		q->head = n;
	q->tail = n;
	q->count++;
	q->bytes += pkt != NULL ? (size_t)pkt->size : 0;
	pthread_cond_broadcast(&m->cond);
}

static Node *
queueGet(PDMovie *m, Queue *q)
{
	Node *n = q->head;

	if (n == NULL)
		return NULL;
	q->head = n->next;
	if (q->head == NULL)
		q->tail = NULL;
	q->count--;
	q->bytes -= n->pkt != NULL ? (size_t)n->pkt->size : 0;
	pthread_cond_broadcast(&m->cond);
	return n;
}

static void
nodeFree(Node *n)
{
	av_packet_free(&n->pkt);
	free(n);
}

static void
queueClear(PDMovie *m, Queue *q)
{
	Node *n;

	while ((n = queueGet(m, q)) != NULL)
		nodeFree(n);
}

static void
shotFree(Shot *s)
{
	free(s->mem);
	av_frame_free(&s->av);
	memset(s, 0, sizeof(*s));
}

// ---- the board's decoder, through VideoToolbox's daemon

static int
isHD(enum AVColorSpace space, int height)
{
	if (space == AVCOL_SPC_BT709)
		return 1;
	if (space == AVCOL_SPC_BT470BG || space == AVCOL_SPC_SMPTE170M)
		return 0;
	return height >= 720;
}

static int
ioFull(int fd, void *buf, size_t n, int writing)
{
	double limit = now() + kSocketMs / 1000.0;

	for (uint8_t *p = buf; n > 0;) {
		ssize_t r = writing ? send(fd, p, n,
#ifdef MSG_NOSIGNAL
		    MSG_NOSIGNAL
#else
		    0
#endif
		    ) : recv(fd, p, n, 0);
		if (r < 0 && (errno == EINTR || ((errno == EAGAIN || errno == EWOULDBLOCK) && now() < limit)))
			continue;
		if (r <= 0)
			return -1;
		p += r;
		n -= (size_t)r;
	}
	return 0;
}

static int
request(PDMovie *m, uint32_t op, const void *a, uint32_t aLen, const void *b, uint32_t bLen, pdvd_resp_hdr_t *resp)
{
	pdvd_req_hdr_t h = { PDVD_MAGIC, op, m->session, aLen + bLen };

	if (ioFull(m->sock, &h, sizeof(h), 1) < 0 || (aLen > 0 && ioFull(m->sock, (void *)a, aLen, 1) < 0) ||
	    (bLen > 0 && ioFull(m->sock, (void *)b, bLen, 1) < 0) || ioFull(m->sock, resp, sizeof(*resp), 0) < 0)
		return -1;
	return resp->magic == PDVD_MAGIC && resp->payload_len <= PDVD_MAX_PAYLOAD ? 0 : -1;
}

// one question to a layer session and its whole answer: the decode thread and the show thread take turns
static int
exchange(PDMovie *m, uint32_t op, const void *a, uint32_t aLen, const void *b, uint32_t bLen, pdvd_resp_hdr_t *resp, pdvd_frame_hdr_t *f)
{
	int rc = -1;

	pthread_mutex_lock(&m->wire);
	if (m->sock >= 0 && m->layered && request(m, op, a, aLen, b, bLen, resp) == 0) {
		if (resp->payload_len == 0)
			rc = 0;
		else if (f != NULL && resp->aux <= kNumbers && resp->payload_len == resp->aux * sizeof(*f))
			rc = ioFull(m->sock, f, resp->payload_len, 0);
	}
	pthread_mutex_unlock(&m->wire);
	return rc;
}

static void
hardwareClose(PDMovie *m, int broken)
{
	pdvd_resp_hdr_t resp;

	pthread_mutex_lock(&m->wire);
	// a session that still answers is ended in order, so the next one finds its place free
	if (m->sock >= 0 && m->session != 0 && !broken)
		request(m, PDVD_OP_DESTROY_SESSION, NULL, 0, NULL, 0, &resp);
	if (m->sock >= 0)
		close(m->sock);
	m->sock = -1;
	m->session = 0;
	m->layered = 0;
	pthread_mutex_unlock(&m->wire);
	av_bsf_free(&m->annexb);
}

static int
hardwareOpen(PDMovie *m, int layer)
{
	AVCodecParameters *par = m->vs->codecpar;
	const char *path = getenv("PDVIDEOD_SOCK");
	const AVBitStreamFilter *f = av_bsf_get_by_name("h264_mp4toannexb");
	struct sockaddr_un sa;
	struct timeval tick = { 1, 0 };
	pdvd_resp_hdr_t resp;
	int buf = 1 << 20;

	if (par->codec_id != AV_CODEC_ID_H264 || f == NULL || par->width <= 0 || par->height <= 0)
		return -1;
	memset(&sa, 0, sizeof(sa));
	sa.sun_family = AF_UNIX;
	snprintf(sa.sun_path, sizeof(sa.sun_path), "%s", path != NULL ? path : PDVD_SOCKET_DEFAULT);
	if ((m->sock = socket(AF_UNIX, SOCK_STREAM, 0)) < 0)
		return -1;
	setsockopt(m->sock, SOL_SOCKET, SO_RCVBUF, &buf, sizeof(buf));
	setsockopt(m->sock, SOL_SOCKET, SO_RCVTIMEO, &tick, sizeof(tick));
	setsockopt(m->sock, SOL_SOCKET, SO_SNDTIMEO, &tick, sizeof(tick));
#ifdef SO_NOSIGPIPE
	int one = 1;
	setsockopt(m->sock, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
	if (connect(m->sock, (struct sockaddr *)&sa, sizeof(sa)) < 0 || av_bsf_alloc(f, &m->annexb) < 0 ||
	    avcodec_parameters_copy(m->annexb->par_in, par) < 0)
		goto fail;
	m->annexb->time_base_in = m->vs->time_base;
	if (av_bsf_init(m->annexb) < 0)
		goto fail;
	uint32_t extra = (uint32_t)m->annexb->par_out->extradata_size;
	pdvd_create_req_t cr = { 0x61766331u, (uint32_t)par->width, (uint32_t)par->height, extra };
	pdvl_create_req_t lr = { cr.width, cr.height, (uint32_t)isHD(par->color_space, par->height), extra };
	if (request(m, layer ? PDVL_OP_CREATE : PDVD_OP_CREATE_SESSION, layer ? (void *)&lr : (void *)&cr, layer ? sizeof(lr) : sizeof(cr),
	    m->annexb->par_out->extradata, extra, &resp) < 0 ||
	    resp.status != 0 || resp.aux == 0 || resp.payload_len != 0)
		goto fail;
	m->session = resp.aux;
	m->layered = layer;
	return 0;
fail:
	hardwareClose(m, 1);
	return -1;
}

// ---- pictures on their way to the screen

static double
seconds(PDMovie *m, AVStream *s, int64_t ts)
{
	return ts == AV_NOPTS_VALUE ? NAN : (double)ts * av_q2d(s->time_base) - m->start;
}

// waits for room, takes the picture over. 0 when a seek has made it useless
static int
shotPut(PDMovie *m, Shot *s)
{
	pthread_mutex_lock(&m->lock);
	while (!m->quit && s->serial == m->serial && m->nShots >= kFrames)
		pthread_cond_wait(&m->cond, &m->lock);
	int ok = !m->quit && s->serial == m->serial;
	// after a seek the file starts at the key picture before the place asked for
	if (ok && m->held && s->pts < m->clock - 0.5 / (m->info.fps > 0 ? m->info.fps : 25) && !m->videoDone)
		ok = -1;
	if (ok > 0) {
		s->ok = 1;
		m->shots[m->nShots++] = *s;
		pthread_cond_broadcast(&m->cond);
	}
	pthread_mutex_unlock(&m->lock);
	if (ok < 0)
		m->skipped = s->layer;
	if (ok <= 0)
		shotFree(s);
	return ok != 0;
}

static void
rotatePlane(uint8_t *dst, int dstStride, const uint8_t *src, int srcStride, int w, int h, int step, int angle)
{
	for (int y = 0; y < h; y++) {
		const uint8_t *p = src + (size_t)y * srcStride;
		for (int x = 0; x < w; x++, p += step) {
			int dx = angle == 90 ? h - 1 - y : angle == 180 ? w - 1 - x : y;
			int dy = angle == 90 ? x : angle == 180 ? h - 1 - y : w - 1 - x;
			dst[(size_t)dy * dstStride + dx] = *p;
		}
	}
}

static int
shotRotate(Shot *s, int angle)
{
	PDVPicture p = s->pic, r = p;
	int cw = (p.width + 1) / 2, ch = (p.height + 1) / 2, step = p.v == NULL ? 2 : 1;
	const uint8_t *v = p.v == NULL ? p.u + 1 : p.v;

	if (angle != 180) {
		r.width = p.height;
		r.height = p.width;
	}
	r.yStride = r.width;
	r.cStride = (r.width + 1) / 2;
	size_t ys = (size_t)r.yStride * r.height, cs = (size_t)r.cStride * ((r.height + 1) / 2);
	uint8_t *mem = malloc(ys + 2 * cs);
	if (mem == NULL)
		return -1;
	r.y = mem;
	r.u = mem + ys;
	r.v = mem + ys + cs;
	rotatePlane(mem, r.yStride, p.y, p.yStride, p.width, p.height, 1, angle);
	rotatePlane(mem + ys, r.cStride, p.u, p.cStride, cw, ch, step, angle);
	rotatePlane(mem + ys + cs, r.cStride, v, p.cStride, cw, ch, step, angle);
	free(s->mem);
	av_frame_free(&s->av);
	s->mem = mem;
	s->pic = r;
	return 0;
}

static int
shotSend(PDMovie *m, Shot *s)
{
	if (m->rotation != 0 && shotRotate(s, m->rotation) < 0) {
		shotFree(s);
		return 1;
	}
	return shotPut(m, s);
}

// the pictures in one of the daemon's answers. -1 when it is not usable, 0 after a seek, else 1
static int
hardwareFrames(PDMovie *m, const pdvd_resp_hdr_t *resp, int serial)
{
	uint32_t left = resp->payload_len;
	int live = 1;

	for (uint32_t i = 0; i < resp->aux; i++) {
		pdvd_frame_hdr_t fh;
		Shot s;

		if (left < sizeof(fh) || ioFull(m->sock, &fh, sizeof(fh), 0) < 0)
			return -1;
		left -= (uint32_t)sizeof(fh);
		uint64_t need = (uint64_t)fh.y_stride * fh.height + (uint64_t)fh.uv_stride * ((fh.height + 1) / 2);
		if (fh.data_len > left || need > fh.data_len || fh.width == 0 || fh.height == 0 || fh.y_stride < fh.width ||
		    fh.uv_stride < ((fh.width + 1) & ~1u))
			return -1;
		memset(&s, 0, sizeof(s));
		if ((s.mem = malloc(fh.data_len)) == NULL || ioFull(m->sock, s.mem, fh.data_len, 0) < 0) {
			free(s.mem);
			return -1;
		}
		left -= fh.data_len;
		s.serial = serial;
		s.pts = (double)fh.pts / 1e6;
		s.pic = (PDVPicture){ s.mem, s.mem + (size_t)fh.y_stride * fh.height, NULL, (int)fh.y_stride, (int)fh.uv_stride,
		    (int)fh.width, (int)fh.height, isHD(m->vs->codecpar->color_space, (int)fh.height),
		    m->vs->codecpar->color_range == AVCOL_RANGE_JPEG };
		if (live)
			live = shotSend(m, &s);
		else
			shotFree(&s);
	}
	return left == 0 && (resp->status == 0 || resp->status == -EAGAIN) ? live : -1;
}

// a layer session's pictures are numbers
static int
layerFrames(PDMovie *m, const pdvd_resp_hdr_t *resp, const pdvd_frame_hdr_t *f, int serial)
{
	int live = 1;

	m->skipped = 0;
	for (uint32_t i = 0; i < resp->aux && live; i++) {
		Shot s;

		if (f[i].y_stride == 0)
			return -1;
		memset(&s, 0, sizeof(s));
		s.serial = serial;
		s.pts = (double)f[i].pts / 1e6;
		s.layer = f[i].y_stride;
		live = shotPut(m, &s);
	}
	// before the place a seek asked for: the decoder needs the room for the ones after
	if (live && m->skipped != 0) {
		uint32_t before = m->skipped + 1;
		pdvd_resp_hdr_t r;
		if (exchange(m, PDVL_OP_DROP, &before, sizeof(before), NULL, 0, &r, NULL) < 0 || r.status != 0)
			return -1;
	}
	return resp->status == 0 || resp->status == -EAGAIN ? live : -1;
}

// asks until it is taken, the pictures go on their way meanwhile
static int
hardwareAsk(PDMovie *m, uint32_t op, const void *a, uint32_t aLen, const void *b, uint32_t bLen, int serial)
{
	pdvd_resp_hdr_t resp;
	pdvd_frame_hdr_t f[kNumbers];

	for (;;) {
		int rc = m->layered ? exchange(m, op, a, aLen, b, bLen, &resp, f) : request(m, op, a, aLen, b, bLen, &resp);

		if (rc < 0)
			return -1;
		if (op == PDVL_OP_FLUSH && resp.status == -ENOSYS && resp.payload_len == 0) {
			m->flushAtOnce = 1;
			op = PDVD_OP_FLUSH;
			continue;
		}
		rc = m->layered ? layerFrames(m, &resp, f, serial) : hardwareFrames(m, &resp, serial);
		if (rc <= 0 || resp.status != -EAGAIN)
			return rc;
		pthread_mutex_lock(&m->lock);
		if (m->layered && resp.aux == 0 && serial == m->serial && !m->quit)
			waitFor(m, 0.01);
		rc = serial == m->serial && !m->quit;
		pthread_mutex_unlock(&m->lock);
		if (!rc)
			return 0;
	}
}

static int
hardwareDecode(PDMovie *m, AVPacket *pkt, int serial)
{
	AVPacket *out;
	int rc = 1;

	if (pkt == NULL)
		return hardwareAsk(m, m->flushAtOnce ? PDVD_OP_FLUSH : PDVL_OP_FLUSH, NULL, 0, NULL, 0, serial);
	if ((out = av_packet_alloc()) == NULL || av_packet_ref(out, pkt) < 0 || av_bsf_send_packet(m->annexb, out) < 0) {
		av_packet_free(&out);
		return -1;
	}
	while (rc > 0 && av_bsf_receive_packet(m->annexb, out) == 0) {
		double t = seconds(m, m->vs, out->pts != AV_NOPTS_VALUE ? out->pts : out->dts);
		pdvd_decode_req_t dr = { isnan(t) ? 0 : (int64_t)llrint(t * 1e6), 0, (uint32_t)out->size };

		rc = hardwareAsk(m, PDVD_OP_DECODE, &dr, sizeof(dr), out->data, (uint32_t)out->size, serial);
		av_packet_unref(out);
	}
	av_packet_free(&out);
	return rc;
}

// ---- the CPU's decoder

static int
softwareOpen(PDMovie *m)
{
	const AVCodec *codec = avcodec_find_decoder(m->vs->codecpar->codec_id);

	if (m->vc != NULL)
		return 0;
	if (codec == NULL || (m->vc = avcodec_alloc_context3(codec)) == NULL)
		return -1;
	if (avcodec_parameters_to_context(m->vc, m->vs->codecpar) < 0) {
		avcodec_free_context(&m->vc);
		return -1;
	}
	m->vc->pkt_timebase = m->vs->time_base;
	m->vc->thread_count = (int)sysconf(_SC_NPROCESSORS_ONLN);
	m->vc->thread_type = FF_THREAD_FRAME | FF_THREAD_SLICE;
	if (avcodec_open2(m->vc, codec, NULL) < 0) {
		avcodec_free_context(&m->vc);
		return -1;
	}
	return 0;
}

static int
softwareShot(PDMovie *m, AVFrame *f, int serial)
{
	Shot s;
	int full = f->color_range == AVCOL_RANGE_JPEG || f->format == AV_PIX_FMT_YUVJ420P;

	memset(&s, 0, sizeof(s));
	s.serial = serial;
	s.pts = seconds(m, m->vs, f->best_effort_timestamp);
	if (isnan(s.pts))
		s.pts = 0;
	if (f->format != AV_PIX_FMT_YUV420P && f->format != AV_PIX_FMT_YUVJ420P && f->format != AV_PIX_FMT_NV12) {
		AVFrame *t = av_frame_alloc();
		if (t == NULL)
			return 1;
		t->format = AV_PIX_FMT_YUV420P;
		t->width = f->width;
		t->height = f->height;
		m->sws = sws_getCachedContext(m->sws, f->width, f->height, f->format, f->width, f->height, AV_PIX_FMT_YUV420P,
		    SWS_FAST_BILINEAR, NULL, NULL, NULL);
		if (m->sws == NULL || av_frame_get_buffer(t, 0) < 0 ||
		    sws_scale(m->sws, (const uint8_t *const *)f->data, f->linesize, 0, f->height, t->data, t->linesize) < 0) {
			av_frame_free(&t);
			return 1;
		}
		s.av = t;
		full = 0;
	} else if ((s.av = av_frame_clone(f)) == NULL) {
		return 1;
	}
	AVFrame *a = s.av;
	s.pic = (PDVPicture){ a->data[0], a->data[1], a->format == AV_PIX_FMT_NV12 ? NULL : a->data[2], a->linesize[0], a->linesize[1],
	    f->width, f->height, isHD(f->colorspace, f->height), full };
	return shotSend(m, &s);
}

static int
softwareDecode(PDMovie *m, AVPacket *pkt, int serial)
{
	AVFrame *f = av_frame_alloc();
	int rc, live = 1;

	if (f == NULL)
		return -1;
	// a CPU that falls behind first leaves out the smoothing of the pictures nothing is built on, then those pictures
	if (pkt != NULL) {
		pthread_mutex_lock(&m->lock);
		double t = seconds(m, m->vs, pkt->pts), late = m->playing && !m->held && !isnan(t) ? clockNow(m) - t : 0;
		pthread_mutex_unlock(&m->lock);
		m->vc->skip_loop_filter = late > 0.05 ? AVDISCARD_NONREF : AVDISCARD_DEFAULT;
		m->vc->skip_frame = late > 0.4 ? AVDISCARD_NONREF : AVDISCARD_DEFAULT;
	}
	do {
		rc = avcodec_send_packet(m->vc, pkt);
		int got;
		while (live && (got = avcodec_receive_frame(m->vc, f)) == 0) {
			live = softwareShot(m, f, serial);
			av_frame_unref(f);
		}
	} while (live && rc == AVERROR(EAGAIN));
	av_frame_free(&f);
	return live;
}

// ---- threads

static void *
readThread(void *arg)
{
	PDMovie *m = arg;

	pthread_mutex_lock(&m->lock);
	while (!m->quit) {
		if (m->seekAsked) {
			double to = m->seekTo;
			m->seekAsked = 0;
			pthread_mutex_unlock(&m->lock);
			int64_t ts = (int64_t)((to + m->start) * AV_TIME_BASE);
			if (avformat_seek_file(m->fc, -1, INT64_MIN, ts, ts, 0) < 0)
				av_seek_frame(m->fc, -1, ts, AVSEEK_FLAG_BACKWARD | AVSEEK_FLAG_ANY);
			pthread_mutex_lock(&m->lock);
			m->eofRead = 0;
			continue;
		}
		int full = m->vq.bytes + m->aq.bytes > kQueueBytes || m->vq.count > kQueuePackets || m->aq.count > 4 * kQueuePackets;
		if (m->eofRead || full) {
			pthread_cond_wait(&m->cond, &m->lock);
			continue;
		}
		int serial = m->serial;
		pthread_mutex_unlock(&m->lock);
		AVPacket *pkt = av_packet_alloc();
		int rc = pkt != NULL ? av_read_frame(m->fc, pkt) : AVERROR(ENOMEM);
		pthread_mutex_lock(&m->lock);
		if (serial != m->serial) {
			av_packet_free(&pkt);
		} else if (rc < 0) {
			av_packet_free(&pkt);
			if (rc == AVERROR(EAGAIN))
				continue;
			m->eofRead = 1;
			queuePut(m, &m->vq, NULL);
			queuePut(m, &m->aq, NULL);
		} else if (m->vs != NULL && pkt->stream_index == m->vs->index) {
			queuePut(m, &m->vq, pkt);
		} else if (m->as != NULL && pkt->stream_index == m->as->index) {
			queuePut(m, &m->aq, pkt);
		} else {
			av_packet_free(&pkt);
		}
	}
	pthread_mutex_unlock(&m->lock);
	return NULL;
}

static void
seekLocked(PDMovie *m, double to)
{
	if (m->info.duration > 0 && to > m->info.duration)
		to = m->info.duration;
	if (to < 0)
		to = 0;
	m->serial++;
	m->seekTo = to;
	m->seekAsked = 1;
	m->held = 1;
	m->videoDone = m->vs == NULL;
	m->audioDone = m->as == NULL;
	m->endTold = 0;
	clockSet(m, to);
	queueClear(m, &m->vq);
	queueClear(m, &m->aq);
	for (int i = 0; i < m->nShots; i++)
		shotFree(&m->shots[i]);
	m->nShots = 0;
	pthread_cond_broadcast(&m->cond);
}

// the session the movie wants now. 1 with one
static int
hardwareStart(PDMovie *m, int layer, int broken)
{
	pdvd_resp_hdr_t r;

	// the layer stays on the screen over a seek
	if (layer && m->layered && !broken && exchange(m, PDVL_OP_RESET, NULL, 0, NULL, 0, &r, NULL) == 0 && r.status == 0) {
		av_bsf_flush(m->annexb);
		return 1;
	}
	hardwareClose(m, broken);
	if (layer && hardwareOpen(m, 1) < 0) {
		pthread_mutex_lock(&m->lock);
		m->noLayer = 1;
		pthread_mutex_unlock(&m->lock);
		layer = 0;
	}
	int ok = layer || hardwareOpen(m, 0) == 0;
	pthread_mutex_lock(&m->lock);
	m->onLayer = layer;
	m->barChanged = layer && m->bar != NULL;
	pthread_mutex_unlock(&m->lock);
	return ok;
}

static void *
decodeThread(void *arg)
{
	PDMovie *m = arg;
	int serial = -1, broken = 0;

	while (m->vs != NULL) {
		pthread_mutex_lock(&m->lock);
		while (!m->quit && m->vq.head == NULL)
			pthread_cond_wait(&m->cond, &m->lock);
		if (m->quit) {
			pthread_mutex_unlock(&m->lock);
			break;
		}
		Node *n = queueGet(m, &m->vq);
		int hardware = m->hardware, tryHardware = !m->noHardware;
		int layer = m->wantLayer && !m->noLayer && m->rotation == 0;
		pthread_mutex_unlock(&m->lock);

		int rc = 1;
		if (n->serial != serial) {
			// a new place in the file: the decoder starts over
			serial = n->serial;
			if (tryHardware)
				hardware = hardwareStart(m, layer, broken);
			else {
				hardwareClose(m, broken);
				hardware = 0;
			}
			broken = 0;
			if (!hardware && softwareOpen(m) < 0)
				rc = -2;
			if (m->vc != NULL)
				avcodec_flush_buffers(m->vc);
			pthread_mutex_lock(&m->lock);
			m->hardware = hardware;
			m->onLayer = hardware && m->layered;
			pthread_mutex_unlock(&m->lock);
		} else if (hardware && layer && !m->layered && n->pkt != NULL && (n->pkt->flags & AV_PKT_FLAG_KEY) != 0) {
			// at a key picture the layer takes over without a gap
			rc = hardwareDecode(m, NULL, n->serial);
			if (rc > 0 && !hardwareStart(m, 1, 0))
				rc = -1;
		}
		if (rc > 0)
			rc = hardware ? hardwareDecode(m, n->pkt, n->serial) : softwareDecode(m, n->pkt, n->serial);
		pthread_mutex_lock(&m->lock);
		if (rc == -1 && hardware && !m->quit) {
			// the next best takes over where the picture stands: from the layer the output, from that the CPU
			fprintf(stderr, "PDMovie: the %s stopped, the %s goes on\n", m->onLayer ? "layer" : "hardware decoder", m->onLayer ? "window" : "CPU");
			broken = 1;
			if (m->onLayer) {
				m->noLayer = 1;
				m->onLayer = 0;
			} else {
				m->hardware = 0;
				m->noHardware = 1;
			}
			if (n->serial == m->serial)
				seekLocked(m, clockNow(m));
		} else if (rc == -2) {
			m->failed = 1;
			m->videoDone = 1;
			m->held = 0;
			clockSet(m, m->clock);
		} else if (n->pkt == NULL && n->serial == m->serial) {
			m->videoDone = 1;
		}
		pthread_cond_broadcast(&m->cond);
		pthread_mutex_unlock(&m->lock);
		nodeFree(n);
	}
	hardwareClose(m, broken);
	return NULL;
}

typedef struct {
	const PDVScaler *s;
	const PDVPicture *p;
	uint8_t *dst;
	int pitch, first, last;
} Band;

static void *
bandThread(void *arg)
{
	Band *b = arg;

	pdvConvert(b->s, b->p, b->dst, b->pitch, b->first, b->last);
	return NULL;
}

static int
show(PDMovie *m, const Shot *s, int w, int h)
{
	Band band[kBands];
	pthread_t t[kBands];
	int started[kBands] = { 0 }, pitch = 0;
	uint8_t *dst;

	if (w <= 0 || h <= 0 || !s->ok || s->pic.y == NULL || pdvScalerSet(&m->scaler, s->pic.width, s->pic.height, w, h) < 0 ||
	    (dst = m->out.acquire(m->out.ctx, w, h, &pitch)) == NULL)
		return -1;
	for (int i = 0; i < kBands; i++)
		band[i] = (Band){ &m->scaler, &s->pic, dst, pitch, (h * i / kBands) & ~1, i == kBands - 1 ? h : (h * (i + 1) / kBands) & ~1 };
	for (int i = 1; i < kBands; i++)
		started[i] = pthread_create(&t[i], NULL, bandThread, &band[i]) == 0;
	bandThread(&band[0]);
	for (int i = 1; i < kBands; i++) {
		if (started[i])
			pthread_join(t[i], NULL);
		else
			bandThread(&band[i]);
	}
	if (m->out.commit(m->out.ctx, dst, w, h) != 0) {
		m->out.cancel(m->out.ctx, dst);
		return -1;
	}
	return 0;
}

// what floats over the layer. -1 when the layer is of no use
static int
showBar(PDMovie *m)
{
	pdvl_bar_req_t r = { 0, 0, 0, 0 };
	pdvd_resp_hdr_t resp;
	uint8_t *copy = NULL;
	size_t n = 0;

	pthread_mutex_lock(&m->lock);
	m->barChanged = 0;
	if (m->bar != NULL) {
		n = (size_t)m->barW * m->barH * 4;
		if ((copy = malloc(n)) != NULL) {
			memcpy(copy, m->bar, n);
			r = (pdvl_bar_req_t){ m->barX, m->barY, (uint32_t)m->barW, (uint32_t)m->barH };
		}
	}
	pthread_mutex_unlock(&m->lock);
	int rc = exchange(m, PDVL_OP_BAR, &r, sizeof(r), copy, copy != NULL ? (uint32_t)n : 0, &resp, NULL);
	free(copy);
	if (rc == 0 && resp.status == -EAGAIN) {        // all its memory is in use, a little later then
		pthread_mutex_lock(&m->lock);
		m->barChanged = 1;
		pthread_mutex_unlock(&m->lock);
		return 0;
	}
	return rc == 0 && resp.status == 0 ? 0 : -1;
}

static int
showLayer(PDMovie *m, Shot *s, int first, int w, int h)
{
	pdvl_show_req_t r = { s->sent ? 0 : s->layer, 0, 0, 0, (uint32_t)w, (uint32_t)h };
	pdvd_resp_hdr_t resp;
	int pitch = 0, bar;
	uint8_t *dst;

	if (w <= 0 || h <= 0)
		return -1;
	pthread_mutex_lock(&m->lock);
	r.x = m->layerX;
	r.y = m->layerY;
	bar = m->barChanged;
	pthread_mutex_unlock(&m->lock);
	if (bar && showBar(m) < 0)
		return -1;
	if (exchange(m, PDVL_OP_SHOW, &r, sizeof(r), NULL, 0, &resp, NULL) < 0 || resp.status != 0)
		return -1;
	s->sent = 1;
	// nothing old shows when the layer goes
	if (first && (dst = m->out.acquire(m->out.ctx, w, h, &pitch)) != NULL) {
		for (int y = 0; y < h; y++)
			memset(dst + (size_t)y * pitch, 0, (size_t)w * 4);
		if (m->out.commit(m->out.ctx, dst, w, h) != 0)
			m->out.cancel(m->out.ctx, dst);
	}
	return 0;
}

static void *
showThread(void *arg)
{
	PDMovie *m = arg;
	double heldSince = 0;

	pthread_mutex_lock(&m->lock);
	while (!m->quit) {
		double wait = 0.25;
		int fresh = 0, first = 0, toLayer = 0;

		if (m->barChanged && m->onLayer && m->last.layer != 0) {
			pthread_mutex_unlock(&m->lock);
			showBar(m);
			pthread_mutex_lock(&m->lock);
			if (m->barChanged)
				waitFor(m, 0.01);
		}

		if (m->nShots > 0) {
			double t = clockNow(m), due = m->shots[0].pts - t;

			// a picture whose follower is due as well is too late to show
			while (!m->held && m->playing && m->nShots > 1 && m->shots[1].pts <= t) {
				shotFree(&m->shots[0]);
				memmove(m->shots, m->shots + 1, (size_t)--m->nShots * sizeof(Shot));
				m->dropped++;
				due = m->shots[0].pts - t;
				pthread_cond_broadcast(&m->cond);
			}
			if (m->held && m->last.serial == m->serial && m->last.ok) {
				due = 1;        // shown, and waiting for the sound to start the clock
			} else if (m->held) {
				due = 0;
				first = 1;
			}
			if (due <= 0.001 && (first || m->playing)) {
				toLayer = m->shots[0].layer != 0 && m->last.layer == 0;
				shotFree(&m->last);
				m->last = m->shots[0];
				memmove(m->shots, m->shots + 1, (size_t)--m->nShots * sizeof(Shot));
				fresh = 1;
				pthread_cond_broadcast(&m->cond);
			} else if (m->playing && !m->held && due < wait) {
				wait = due;
			}
		}
		if (m->held && m->playing) {
			int ready = (m->last.ok && m->last.serial == m->serial) || m->videoDone;
			// the sound's first buffer starts the clock. Without sound, or without its device, the picture does
			if (!ready)
				heldSince = 0;
			else if (heldSince == 0)
				heldSince = now();
			if (ready && (m->audioDone || now() - heldSince > 1.0)) {
				m->held = 0;
				clockSet(m, m->clock);
				heldSince = 0;
				continue;
			}
			if (ready)
				wait = 0.02;
		} else {
			heldSince = 0;
		}
		if (fresh || (m->redraw && m->last.ok)) {
			int w = m->width, h = m->height, onLayer = m->last.layer != 0;
			m->redraw = 0;
			pthread_mutex_unlock(&m->lock);
			int rc = onLayer ? showLayer(m, &m->last, toLayer, w, h) : show(m, &m->last, w, h);
			pthread_mutex_lock(&m->lock);
			if (rc != 0 && onLayer && w > 0 && m->onLayer && m->last.serial == m->serial) {
				fprintf(stderr, "PDMovie: the layer does not take the pictures, the window goes on\n");
				m->noLayer = 1;
				seekLocked(m, m->playing ? clockNow(m) : m->last.pts);
			}
			if (rc == 0)
				m->shown++;
			else if (fresh && w > 0)
				m->dropped++;
			continue;
		}
		if (m->playing && !m->held && m->videoDone && m->nShots == 0 && m->audioDone && m->eofRead && !m->endTold) {
			if (m->loop) {
				seekLocked(m, 0);
				continue;
			}
			m->clock = m->info.duration > 0 ? m->info.duration : clockNow(m);
			m->playing = 0;
			m->endTold = 1;
			pthread_mutex_unlock(&m->lock);
			if (m->out.ended != NULL)
				m->out.ended(m->out.ctx);
			pthread_mutex_lock(&m->lock);
			continue;
		}
		if (wait > 0)
			waitFor(m, wait);
	}
	pthread_mutex_unlock(&m->lock);
	return NULL;
}

// ---- sound

// up to n frames of 16-bit stereo, how many came. *pts is the first one's
static int
soundFill(PDMovie *m, int16_t *dst, int n, double *pts, int *serial)
{
	int got = 0;
	AVFrame *f = av_frame_alloc();

	*pts = NAN;
	while (f != NULL && got < n) {
		pthread_mutex_lock(&m->lock);
		int current = m->serial;
		double from = m->held ? m->clock : -1;
		pthread_mutex_unlock(&m->lock);
		if (current != m->aSerial) {
			m->aSerial = current;
			m->aEnded = 0;
			m->pcmFrames = m->pcmPos = 0;
			got = 0;
			avcodec_flush_buffers(m->ac);
			swr_close(m->swr);
			swr_init(m->swr);
			m->pcmPts = NAN;
		}
		if (m->pcmPos < m->pcmFrames) {
			int k = m->pcmFrames - m->pcmPos;
			double at = m->pcmPts + (double)m->pcmPos / kRate;

			if (from >= 0 && at < from) {   // before the place that was asked for
				int skip = (int)ceil((from - at) * kRate);
				m->pcmPos += skip < k ? skip : k;
				continue;
			}
			if (k > n - got)
				k = n - got;
			if (got == 0)
				*pts = at;
			memcpy(dst + 2 * got, m->pcm + (size_t)m->pcmPos * 4, (size_t)k * 4);
			m->pcmPos += k;
			got += k;
			continue;
		}
		if (avcodec_receive_frame(m->ac, f) == 0) {
			int room = swr_get_out_samples(m->swr, f->nb_samples);
			uint8_t *grown = room > 0 ? realloc(m->pcm, (size_t)room * 4) : NULL;
			double t = seconds(m, m->as, f->best_effort_timestamp);

			if (grown != NULL) {
				double next = m->pcmPts + (double)m->pcmFrames / kRate;
				m->pcm = grown;
				m->pcmFrames = swr_convert(m->swr, &m->pcm, room, (const uint8_t **)f->extended_data, f->nb_samples);
				if (m->pcmFrames < 0)
					m->pcmFrames = 0;
				m->pcmPos = 0;
				m->pcmPts = isnan(t) ? (isnan(next) ? 0 : next) : t;
			}
			av_frame_unref(f);
			continue;
		}
		if (m->aEnded)
			break;
		pthread_mutex_lock(&m->lock);
		int moved = m->serial != m->aSerial;
		Node *node = moved ? NULL : queueGet(m, &m->aq);
		pthread_mutex_unlock(&m->lock);
		if (moved)
			continue;
		if (node == NULL)
			break;
		if (node->serial == m->aSerial) {
			if (node->pkt == NULL)
				m->aEnded = 1;
			avcodec_send_packet(m->ac, node->pkt);
		}
		nodeFree(node);
	}
	av_frame_free(&f);
	*serial = m->aSerial;
	return got;
}

#ifdef __APPLE__
// a buffer has been heard, so the next one is being heard now
static void
soundCallback(void *arg, AudioQueueRef q, AudioQueueBufferRef b)
{
	PDMovie *m = arg;
	double pts;
	int serial = 0, n;

	pthread_mutex_lock(&m->lock);
	for (int i = 0; i < m->nQueued; i++) {
		if (m->queued[i].b == b) {
			memmove(m->queued + i, m->queued + i + 1, (size_t)(m->nQueued - i - 1) * sizeof(m->queued[0]));
			m->nQueued--;
			break;
		}
	}
	if (m->nQueued > 0 && m->queued[0].real && m->queued[0].serial == m->serial && m->playing) {
		double heard = m->queued[0].pts, off = heard - clockNow(m);

		if (m->held) {
			if (m->videoDone || (m->last.ok && m->last.serial == m->serial)) {
				m->held = 0;
				clockSet(m, heard);
			}
		} else {
			clockSet(m, fabs(off) > 0.08 ? heard : clockNow(m) + off / 8);
		}
		pthread_cond_broadcast(&m->cond);
	}
	// silence until there is a picture to go with
	int wait = m->held && !m->videoDone && !(m->last.ok && m->last.serial == m->serial);
	int quit = m->quit;
	pthread_mutex_unlock(&m->lock);
	if (quit)
		return;
	n = wait ? 0 : soundFill(m, b->mAudioData, kAudioFrames, &pts, &serial);
	memset((int16_t *)b->mAudioData + 2 * n, 0, (size_t)(kAudioFrames - n) * 4);
	b->mAudioDataByteSize = kAudioFrames * 4;

	pthread_mutex_lock(&m->lock);
	if (!wait && n == 0 && m->aEnded && serial == m->serial) {
		int real = 0;
		for (int i = 0; i < m->nQueued; i++)
			real |= m->queued[i].real && m->queued[i].serial == serial;
		if (!real && !m->audioDone) {
			m->audioDone = 1;
			pthread_cond_broadcast(&m->cond);
		}
	}
	if (m->nQueued < kAudioBuffers) {
		m->queued[m->nQueued].b = b;
		m->queued[m->nQueued].pts = pts;
		m->queued[m->nQueued].serial = serial;
		m->queued[m->nQueued].real = n > 0;
		m->nQueued++;
	}
	pthread_mutex_unlock(&m->lock);
	AudioQueueEnqueueBuffer(q, b, 0, NULL);
}
#endif

static int
soundOpen(PDMovie *m)
{
	const AVCodec *codec = avcodec_find_decoder(m->as->codecpar->codec_id);
	AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO;

	if (codec == NULL || (m->ac = avcodec_alloc_context3(codec)) == NULL)
		return -1;
	m->ac->pkt_timebase = m->as->time_base;
	if (avcodec_parameters_to_context(m->ac, m->as->codecpar) < 0 || avcodec_open2(m->ac, codec, NULL) < 0)
		return -1;
	if (m->ac->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC)
		av_channel_layout_default(&m->ac->ch_layout, m->ac->ch_layout.nb_channels > 0 ? m->ac->ch_layout.nb_channels : 2);
	if (swr_alloc_set_opts2(&m->swr, &stereo, AV_SAMPLE_FMT_S16, kRate, &m->ac->ch_layout, m->ac->sample_fmt, m->ac->sample_rate,
	    0, NULL) < 0 || swr_init(m->swr) < 0)
		return -1;
	m->aSerial = -1;
#ifdef __APPLE__
	AudioStreamBasicDescription f = { kRate, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
	    4, 1, 4, 2, 16, 0 };
	if (AudioQueueNewOutput(&f, soundCallback, m, NULL, NULL, 0, &m->queue) != noErr) {
		m->queue = NULL;
		return -1;
	}
	for (int i = 0; i < kAudioBuffers; i++) {
		AudioQueueBufferRef b;
		if (AudioQueueAllocateBuffer(m->queue, kAudioFrames * 4, &b) != noErr)
			return -1;
		memset(b->mAudioData, 0, kAudioFrames * 4);
		b->mAudioDataByteSize = kAudioFrames * 4;
		m->queued[m->nQueued].b = b;
		m->queued[m->nQueued].real = 0;
		m->nQueued++;
		if (AudioQueueEnqueueBuffer(m->queue, b, 0, NULL) != noErr)
			return -1;
	}
	return 0;
#else
	return -1;
#endif
}

static void
soundClose(PDMovie *m)
{
#ifdef __APPLE__
	if (m->queue != NULL) {
		AudioQueueStop(m->queue, true);
		AudioQueueDispose(m->queue, true);
		m->queue = NULL;
	}
#endif
	avcodec_free_context(&m->ac);
	swr_free(&m->swr);
	free(m->pcm);
	m->pcm = NULL;
}

// ---- the interface

PDMovie *
PDMovieOpen(const char *path, const PDMovieOutput *out, char *why, size_t whyLen)
{
	PDMovie *m = calloc(1, sizeof(*m));
	int rc, i;

	if (m == NULL)
		return NULL;
	m->out = *out;
	m->sock = -1;
	m->volume = 1;
	m->noHardware = getenv("PDMOVIE_SOFTWARE") != NULL;
	pthread_mutex_init(&m->lock, NULL);
	pthread_cond_init(&m->cond, NULL);
	pthread_mutex_init(&m->wire, NULL);
	av_log_set_level(AV_LOG_FATAL);
	if ((rc = avformat_open_input(&m->fc, path, NULL, NULL)) < 0 || (rc = avformat_find_stream_info(m->fc, NULL)) < 0) {
		av_strerror(rc, why, whyLen);
		PDMovieClose(m);
		return NULL;
	}
	if ((i = av_find_best_stream(m->fc, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0)) >= 0 &&
	    (m->fc->streams[i]->disposition & AV_DISPOSITION_ATTACHED_PIC) == 0)
		m->vs = m->fc->streams[i];
	if ((i = av_find_best_stream(m->fc, AVMEDIA_TYPE_AUDIO, -1, m->vs != NULL ? m->vs->index : -1, NULL, 0)) >= 0)
		m->as = m->fc->streams[i];
	for (unsigned k = 0; k < m->fc->nb_streams; k++)
		if (m->fc->streams[k] != m->vs && m->fc->streams[k] != m->as)
			m->fc->streams[k]->discard = AVDISCARD_ALL;
	m->start = m->fc->start_time != AV_NOPTS_VALUE ? (double)m->fc->start_time / AV_TIME_BASE : 0;
	m->info.duration = m->fc->duration != AV_NOPTS_VALUE ? (double)m->fc->duration / AV_TIME_BASE : 0;
	if (m->vs != NULL) {
		AVCodecParameters *p = m->vs->codecpar;
		AVRational sar = av_guess_sample_aspect_ratio(m->fc, m->vs, NULL), fps = av_guess_frame_rate(m->fc, m->vs, NULL);
		const AVCodecDescriptor *d = avcodec_descriptor_get(p->codec_id);
		int w = p->width, h = p->height;

		for (int k = 0; k < p->nb_coded_side_data; k++) {
			if (p->coded_side_data[k].type == AV_PKT_DATA_DISPLAYMATRIX && p->coded_side_data[k].size >= 36) {
				double a = -av_display_rotation_get((const int32_t *)p->coded_side_data[k].data);
				m->rotation = isnan(a) ? 0 : (((int)lrint(a / 90) * 90) % 360 + 360) % 360;
			}
		}
		if (sar.num > 0 && sar.den > 0)
			w = (int)av_rescale(w, sar.num, sar.den);
		m->info.codedWidth = p->width;
		m->info.codedHeight = p->height;
		m->info.width = m->rotation % 180 ? h : w;
		m->info.height = m->rotation % 180 ? w : h;
		m->info.fps = fps.den > 0 ? av_q2d(fps) : 0;
		m->info.hasVideo = 1;
		snprintf(m->info.codec, sizeof(m->info.codec), "%s", p->codec_id == AV_CODEC_ID_H264 ? "H.264" :
		    p->codec_id == AV_CODEC_ID_HEVC ? "HEVC" : d != NULL ? d->name : "?");
	}
	if (m->vs == NULL && m->as == NULL) {
		snprintf(why, whyLen, "no video or audio");
		PDMovieClose(m);
		return NULL;
	}
	if (m->as != NULL && soundOpen(m) < 0) {
		soundClose(m);          // no sound device, or no decoder: the pictures go on without
		m->as->discard = AVDISCARD_ALL;
		m->as = NULL;
	}
	m->info.hasAudio = m->as != NULL;
	m->last.serial = -1;
	seekLocked(m, 0);
	m->seekAsked = 0;
	if (pthread_create(&m->reader, NULL, readThread, m) == 0)
		m->threads |= 1;
	if (pthread_create(&m->decoder, NULL, decodeThread, m) == 0)
		m->threads |= 2;
	if (pthread_create(&m->shower, NULL, showThread, m) == 0)
		m->threads |= 4;
	if (m->threads != 7) {
		snprintf(why, whyLen, "no threads");
		PDMovieClose(m);
		return NULL;
	}
	return m;
}

void
PDMovieClose(PDMovie *m)
{
	if (m == NULL)
		return;
	pthread_mutex_lock(&m->lock);
	m->quit = 1;
	pthread_cond_broadcast(&m->cond);
	pthread_mutex_unlock(&m->lock);
	soundClose(m);
	if (m->threads & 1)
		pthread_join(m->reader, NULL);
	if (m->threads & 2)
		pthread_join(m->decoder, NULL);
	if (m->threads & 4)
		pthread_join(m->shower, NULL);
	queueClear(m, &m->vq);
	queueClear(m, &m->aq);
	for (int i = 0; i < m->nShots; i++)
		shotFree(&m->shots[i]);
	shotFree(&m->last);
	pdvScalerFree(&m->scaler);
	avcodec_free_context(&m->vc);
	sws_freeContext(m->sws);
	avformat_close_input(&m->fc);
	pthread_cond_destroy(&m->cond);
	pthread_mutex_destroy(&m->lock);
	pthread_mutex_destroy(&m->wire);
	free(m->bar);
	free(m);
}

void
PDMovieGetInfo(PDMovie *m, PDMovieInfo *info)
{
	*info = m->info;
}

void
PDMovieSetSize(PDMovie *m, int width, int height)
{
	pthread_mutex_lock(&m->lock);
	if (width != m->width || height != m->height) {
		m->width = width;
		m->height = height;
		m->redraw = 1;
		pthread_cond_broadcast(&m->cond);
	}
	pthread_mutex_unlock(&m->lock);
}

void
PDMoviePlay(PDMovie *m)
{
	pthread_mutex_lock(&m->lock);
	if (m->endTold)
		seekLocked(m, 0);
	if (!m->playing) {
		m->anchor = now();
		m->playing = 1;
	}
	pthread_cond_broadcast(&m->cond);
	pthread_mutex_unlock(&m->lock);
#ifdef __APPLE__
	if (m->queue != NULL && AudioQueueStart(m->queue, NULL) != noErr) {
		pthread_mutex_lock(&m->lock);
		m->audioDone = 1;
		pthread_cond_broadcast(&m->cond);
		pthread_mutex_unlock(&m->lock);
	}
#endif
}

void
PDMoviePause(PDMovie *m)
{
	pthread_mutex_lock(&m->lock);
	m->clock = clockNow(m);
	m->playing = 0;
	pthread_cond_broadcast(&m->cond);
	pthread_mutex_unlock(&m->lock);
#ifdef __APPLE__
	if (m->queue != NULL)
		AudioQueuePause(m->queue);
#endif
}

int
PDMoviePlaying(PDMovie *m)
{
	pthread_mutex_lock(&m->lock);
	int p = m->playing;
	pthread_mutex_unlock(&m->lock);
	return p;
}

void
PDMovieSeek(PDMovie *m, double to)
{
	pthread_mutex_lock(&m->lock);
	seekLocked(m, to);
	pthread_mutex_unlock(&m->lock);
}

double
PDMovieTime(PDMovie *m)
{
	pthread_mutex_lock(&m->lock);
	double t = clockNow(m);
	if (m->info.duration > 0 && t > m->info.duration)
		t = m->info.duration;
	pthread_mutex_unlock(&m->lock);
	return t;
}

void
PDMovieSetVolume(PDMovie *m, float volume)
{
	m->volume = volume;
#ifdef __APPLE__
	if (m->queue != NULL)
		AudioQueueSetParameter(m->queue, kAudioQueueParam_Volume, volume);
#endif
}

void
PDMovieSetLoop(PDMovie *m, int loop)
{
	pthread_mutex_lock(&m->lock);
	m->loop = loop;
	pthread_cond_broadcast(&m->cond);
	pthread_mutex_unlock(&m->lock);
}

void
PDMovieSetLayer(PDMovie *m, int on, int x, int y)
{
	pthread_mutex_lock(&m->lock);
	int was = m->wantLayer;
	m->wantLayer = on != 0;
	if (on && (x != m->layerX || y != m->layerY)) {
		m->layerX = x;
		m->layerY = y;
		m->redraw = m->onLayer;
	}
	// it comes at the next key picture, but goes at once: it would cover the other windows
	if (was && !on && m->onLayer) {
		int ended = m->endTold;
		seekLocked(m, m->playing || !m->last.ok ? clockNow(m) : m->last.pts);
		m->endTold = ended;
	}
	pthread_cond_broadcast(&m->cond);
	pthread_mutex_unlock(&m->lock);
}

void
PDMovieSetBar(PDMovie *m, const void *pixels, int pitch, int x, int y, int width, int height)
{
	uint8_t *copy = NULL;

	if (pixels != NULL && width > 0 && height > 0 && (copy = malloc((size_t)width * height * 4)) != NULL)
		for (int r = 0; r < height; r++)
			memcpy(copy + (size_t)r * width * 4, (const uint8_t *)pixels + (size_t)r * pitch, (size_t)width * 4);
	pthread_mutex_lock(&m->lock);
	m->barChanged |= copy != NULL || m->bar != NULL;
	free(m->bar);
	m->bar = copy;
	m->barX = x;
	m->barY = y;
	m->barW = width;
	m->barH = height;
	pthread_cond_broadcast(&m->cond);
	pthread_mutex_unlock(&m->lock);
}

int
PDMovieOnLayer(PDMovie *m)
{
	pthread_mutex_lock(&m->lock);
	int on = m->onLayer;
	pthread_mutex_unlock(&m->lock);
	return on;
}

int
PDMovieHardware(PDMovie *m)
{
	pthread_mutex_lock(&m->lock);
	int h = m->hardware;
	pthread_mutex_unlock(&m->lock);
	return h;
}

void
PDMovieGetCounts(PDMovie *m, unsigned long *shown, unsigned long *dropped)
{
	pthread_mutex_lock(&m->lock);
	*shown = m->shown;
	*dropped = m->dropped;
	pthread_mutex_unlock(&m->lock);
}
