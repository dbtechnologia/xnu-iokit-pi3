// pdmmaldec.c - the Raspberry Pi's hardware H.264 decoder behind VideoToolbox's pdvideod socket
// Copyright (c) 2026 The PureDarwin Project, SPDX-License-Identifier: MPL-2.0 OR BSD-2-Clause

#include <errno.h>
#include <grp.h>
#include <poll.h>
#include <pthread.h>
#include <pwd.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/uio.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach/mach.h>
#include <IOKit/IOKitLib.h>
#endif

#include "pdvideod_proto.h"
#include "pdvideod_layer.h"
#include "backend.h"

enum {
	kMaxW = 1920,
	kMaxH = 1088,
	kMaxClients = 16,
	kMaxSessions = 2,               // the firmware's share of the memory holds two streams of 1080p
	kMaxRequest = 8 << 20,
	kMaxExtra = 64 << 10,
	kIoMs = 5000,                   // a request or an answer that stops halfway ends the connection
	kSocketBuffer = 1 << 20,
	kFourccAVC1 = 0x61766331,
};

typedef struct {
	int fd;
	uint32_t id, nextId;
	BESession *be;
	uint8_t *extra;                 // the parameter sets from the session's creation, Annex B
	uint32_t extraLen;
	int needParams;
	int layer;
	uint32_t lastNumber;
	BEFrame *waiting, **waitingEnd; // a layer session's pictures the client knows of and has not shown
	uint64_t aus, frames, t0;
} Client;

static pthread_mutex_t sLock = PTHREAD_MUTEX_INITIALIZER;
static int sClients, sSessions, sLayers;

static void
say(const char *fmt, ...)
{
	char line[512], when[32];
	time_t now = time(NULL);
	struct tm tm;
	va_list ap;

	va_start(ap, fmt);
	vsnprintf(line, sizeof(line), fmt, ap);
	va_end(ap);
	strftime(when, sizeof(when), "%H:%M:%S", localtime_r(&now, &tm));
	fprintf(stderr, "%s pdmmaldec: %s\n", when, line);
}

static uint64_t
nowMs(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000 + (uint64_t)ts.tv_nsec / 1000000;
}

// the socket has one second timeouts, so a call that ran into one goes on until kIoMs
static int
again(uint64_t start)
{
	return errno == EINTR || ((errno == EAGAIN || errno == EWOULDBLOCK) && nowMs() - start < kIoMs);
}

static int
readFull(int fd, void *buf, size_t n)
{
	uint64_t start = nowMs();

	for (uint8_t *p = buf; n > 0;) {
		ssize_t r = read(fd, p, n);
		if (r < 0 && again(start))
			continue;
		if (r <= 0)
			return -1;
		p += r;
		n -= (size_t)r;
	}
	return 0;
}

static int
writevFull(int fd, struct iovec *iov, int n)
{
	uint64_t start = nowMs();

	while (n > 0) {
		ssize_t w = writev(fd, iov, n);
		if (w < 0 && again(start))
			continue;
		if (w <= 0)
			return -1;
		while (n > 0 && (size_t)w >= iov->iov_len) {
			w -= (ssize_t)iov->iov_len;
			iov++;
			n--;
		}
		if (n > 0) {
			iov->iov_base = (uint8_t *)iov->iov_base + w;
			iov->iov_len -= (size_t)w;
		}
	}
	return 0;
}

static int
sendResp(int fd, int32_t status, uint32_t aux, const void *payload, uint32_t len)
{
	pdvd_resp_hdr_t h = { PDVD_MAGIC, status, aux, len };
	struct iovec iov[2] = { { &h, sizeof(h) }, { (void *)payload, len } };

	return writevFull(fd, iov, len > 0 ? 2 : 1);
}

// a layer session's pictures, by their numbers alone
static int
sendNumbers(Client *c, int err)
{
	enum { kMany = 64 };
	struct {
		pdvd_resp_hdr_t h;
		pdvd_frame_hdr_t f[kMany];
	} r;
	BEFrame *f;

	memset(&r, 0, sizeof(r));
	r.h.magic = PDVD_MAGIC;
	while (r.h.aux < kMany && (f = be_take(c->be, 0)) != NULL) {
		f->number = ++c->lastNumber;
		r.f[r.h.aux++] = (pdvd_frame_hdr_t){ f->pts, f->width, f->height, f->number, 0, 0 };
		*c->waitingEnd = f;
		c->waitingEnd = &f->next;
		c->frames++;
	}
	r.h.status = be_failed(c->be) ? -EIO : -err;
	r.h.payload_len = r.h.aux * (uint32_t)sizeof(pdvd_frame_hdr_t);
	struct iovec v[2] = { { &r.h, sizeof(r.h) }, { r.f, r.h.payload_len } };
	return writevFull(c->fd, v, r.h.payload_len > 0 ? 2 : 1);
}

// gives back the waiting pictures before a number, all of them for 0
static void
giveBack(Client *c, uint32_t before)
{
	BEFrame *f;

	while ((f = c->waiting) != NULL && (before == 0 || f->number < before)) {
		c->waiting = f->next;
		be_release(c->be, f);
	}
	if (c->waiting == NULL)
		c->waitingEnd = &c->waiting;
}

static int
layerShow(Client *c, const pdvl_show_req_t *r)
{
	BERect where = { r->x, r->y, r->width, r->height };
	BEFrame *f = NULL;

	if (r->width == 0 || r->height == 0 || r->width > 8192 || r->height > 8192 || r->x < -8192 || r->x > 8192 || r->y < -8192 || r->y > 8192)
		return EINVAL;
	if (r->picture != 0) {
		giveBack(c, r->picture);
		f = c->waiting;
		if (f == NULL || f->number != r->picture)
			return ENOENT;
		c->waiting = f->next;
		if (c->waiting == NULL)
			c->waitingEnd = &c->waiting;
		f->next = NULL;
	}
	return be_show(c->be, f, &where, (r->flags & PDVL_BELOW) != 0);
}

// the pictures ready now, and the status of the request they answer. The count goes out first, so they
// are all taken before the first is sent
static int
sendList(Client *c, int err, BEFrame *head)
{
	BEFrame **tail = &head, *f;
	pdvd_resp_hdr_t h = { PDVD_MAGIC, -err, 0, 0 };
	uint64_t total = 0;
	int rc;

	while (*tail != NULL) {
		total += sizeof(pdvd_frame_hdr_t) + (uint64_t)(*tail)->stride * ((*tail)->height + ((*tail)->height + 1) / 2);
		h.aux++;
		tail = &(*tail)->next;
	}
	while ((f = be_take(c->be, 0)) != NULL) {
		uint64_t bytes = sizeof(pdvd_frame_hdr_t) + (uint64_t)f->stride * (f->height + (f->height + 1) / 2);
		*tail = f;
		tail = &f->next;
		h.aux++;
		total += bytes;
	}
	if (total > PDVD_MAX_PAYLOAD) {
		h.status = -E2BIG;
		h.aux = 0;
		total = 0;
	}
	if (h.status == 0 && be_failed(c->be))
		h.status = -EIO;
	h.payload_len = (uint32_t)total;
	struct iovec hv = { &h, sizeof(h) };
	rc = writevFull(c->fd, &hv, 1);
	while ((f = head) != NULL) {
		head = f->next;
		if (rc == 0 && total > 0) {
			uint32_t yLen = f->stride * f->height, uvLen = f->stride * ((f->height + 1) / 2);
			pdvd_frame_hdr_t fh = { f->pts, f->width, f->height, f->stride, f->stride, yLen + uvLen };
			struct iovec iov[3] = { { &fh, sizeof(fh) }, { (void *)f->y, yLen }, { f->uv, uvLen } };
			rc = writevFull(c->fd, iov, 3);
			c->frames++;
		}
		be_release(c->be, f);
	}
	return rc;
}

static int
sendFrames(Client *c, int err)
{
	return c->layer ? sendNumbers(c, err) : sendList(c, err, NULL);
}

// the whole rest in one answer, as VideoToolbox asks for it. The pictures leave the decoder's buffers, which are
// fewer than can still come
static int
flushAtOnce(Client *c)
{
	BEFrame *head = NULL, **tail = &head, *f;
	int err, kept = 0;

	do {
		err = be_drain(c->be);
		while (kept == 0 && (f = be_take(c->be, 0)) != NULL) {
			kept = be_keep(c->be, f);
			*tail = f;
			tail = &f->next;
		}
	} while (err == EAGAIN && kept == 0);
	c->needParams = 1;
	return sendList(c, kept != 0 ? kept : err, head);
}

static void
sessionClose(Client *c)
{
	if (c->be == NULL)
		return;
	uint64_t ms = nowMs() - c->t0;
	giveBack(c, 0);
	say("%s closed: %llu access units, %llu pictures, %llu ms%s", c->layer ? "layer session" : "session", (unsigned long long)c->aus, (unsigned long long)c->frames,
	    (unsigned long long)ms, be_failed(c->be) ? ", failed" : "");
	be_close(c->be);
	c->be = NULL;
	free(c->extra);
	c->extra = NULL;
	c->extraLen = 0;
	pthread_mutex_lock(&sLock);
	sSessions--;
	sLayers -= c->layer;
	pthread_mutex_unlock(&sLock);
	c->layer = 0;
}

// the VideoCore decodes 8-bit 4:2:0. The profile says so before a picture is lost to finding out
static int
profileDecodes(const uint8_t *p, uint32_t len)
{
	for (uint32_t i = 0; i + 4 < len; i++) {
		if (p[i] != 0 || p[i + 1] != 0 || p[i + 2] != 1 || (p[i + 3] & 0x1f) != 7)
			continue;
		return p[i + 4] == 66 || p[i + 4] == 77 || p[i + 4] == 88 || p[i + 4] == 100;
	}
	return 1;       // no parameter sets out of band: the stream has them
}

static int
sessionOpen(Client *c, const pdvd_create_req_t *cr, const uint8_t *extra, int layer, int bt709)
{
	int busy, rc;

	if (cr->fourcc != kFourccAVC1 || cr->width == 0 || cr->height == 0 || cr->width > kMaxW || cr->height > kMaxH ||
	    !profileDecodes(extra, cr->extradata_len))
		return ENOTSUP;
	if (cr->extradata_len > kMaxExtra)
		return EINVAL;
	if (c->be != NULL)
		return EBUSY;
	pthread_mutex_lock(&sLock);
	busy = sSessions >= kMaxSessions || (layer && sLayers > 0);     // one screen, one layer
	if (!busy) {
		sSessions++;
		sLayers += layer;
	}
	pthread_mutex_unlock(&sLock);
	if (busy)
		return EBUSY;
	if (cr->extradata_len > 0 && (c->extra = malloc(cr->extradata_len)) == NULL)
		rc = ENOMEM;
	else
		rc = be_open(&c->be, cr->width, cr->height, layer, bt709);
	if (rc != 0) {
		free(c->extra);
		c->extra = NULL;
		pthread_mutex_lock(&sLock);
		sSessions--;
		sLayers -= layer;
		pthread_mutex_unlock(&sLock);
		return rc;
	}
	if (cr->extradata_len > 0)
		memcpy(c->extra, extra, cr->extradata_len);
	c->extraLen = cr->extradata_len;
	c->needParams = 1;
	c->layer = layer;
	c->lastNumber = 0;
	c->waiting = NULL;
	c->waitingEnd = &c->waiting;
	c->aus = c->frames = 0;
	c->t0 = nowMs();
	c->id = ++c->nextId;
	say("%s: %ux%u, %u bytes of parameter sets", layer ? "layer session" : "session", cr->width, cr->height, cr->extradata_len);
	return 0;
}

static int
sessionDecode(Client *c, const uint8_t *data, uint32_t len, int64_t pts)
{
	uint8_t *joined = NULL;
	int rc;

	if (c->needParams && c->extraLen > 0) {
		if ((joined = malloc((size_t)c->extraLen + len)) == NULL)
			return ENOMEM;
		memcpy(joined, c->extra, c->extraLen);
		memcpy(joined + c->extraLen, data, len);
		data = joined;
		len += c->extraLen;
	}
	rc = be_decode(c->be, data, len, pts);
	free(joined);
	if (rc == 0) {
		c->needParams = 0;
		c->aus++;
	}
	return rc;
}

static int
sessionFlush(Client *c)
{
	int rc = be_drain(c->be);

	if (rc != EAGAIN)
		c->needParams = 1;
	return rc;
}

static int
handleRequest(Client *c)
{
	pdvd_req_hdr_t req;
	uint8_t *payload = NULL;
	int rc;

	if (readFull(c->fd, &req, sizeof(req)) < 0)
		return -1;
	if (req.magic != PDVD_MAGIC || req.payload_len > kMaxRequest) {
		sendResp(c->fd, -EINVAL, 0, NULL, 0);
		return -1;
	}
	if (req.payload_len > 0 && ((payload = malloc(req.payload_len)) == NULL || readFull(c->fd, payload, req.payload_len) < 0)) {
		free(payload);
		return -1;
	}
	if (req.op == PDVD_OP_QUERY_CAPS) {
		pdvd_caps_t caps;

		memset(&caps, 0, sizeof(caps));
		caps.codec_mask = PDVD_CODEC_H264;
		caps.max_width = kMaxW;
		caps.max_height = kMaxH;
		caps.version = PDVD_VERSION;
		snprintf(caps.device_name, sizeof(caps.device_name), "%s", be_name());
		rc = sendResp(c->fd, 0, caps.codec_mask, &caps, sizeof(caps));
	} else if (req.op == PDVD_OP_CREATE_SESSION) {
		pdvd_create_req_t cr;
		int err = EINVAL;

		if (req.payload_len >= sizeof(cr)) {
			memcpy(&cr, payload, sizeof(cr));
			if (cr.extradata_len <= req.payload_len - sizeof(cr))
				err = sessionOpen(c, &cr, payload + sizeof(cr), 0, 0);
		}
		rc = sendResp(c->fd, -err, err == 0 ? c->id : 0, NULL, 0);
	} else if (req.op == PDVL_OP_CREATE) {
		pdvl_create_req_t lr;
		int err = EINVAL;

		if (req.payload_len >= sizeof(lr)) {
			memcpy(&lr, payload, sizeof(lr));
			pdvd_create_req_t cr = { kFourccAVC1, lr.width, lr.height, lr.extradata_len };
			if (lr.extradata_len <= req.payload_len - sizeof(lr))
				err = sessionOpen(c, &cr, payload + sizeof(lr), 1, lr.bt709 != 0);
		}
		rc = sendResp(c->fd, -err, err == 0 ? c->id : 0, NULL, 0);
	} else if (c->be == NULL || req.session_id != c->id) {
		rc = sendResp(c->fd, -ENOENT, 0, NULL, 0);
	} else if (req.op == PDVD_OP_DECODE) {
		pdvd_decode_req_t dr = { 0 };
		int err = EINVAL;

		if (req.payload_len >= sizeof(dr)) {
			memcpy(&dr, payload, sizeof(dr));
			if (dr.data_len <= req.payload_len - sizeof(dr)) {
				err = dr.data_len > 0 ? sessionDecode(c, payload + sizeof(dr), dr.data_len, dr.pts) : 0;
			}
		}
		rc = err == 0 && (dr.flags & PDVD_FLAG_EOS) != 0 && !c->layer ? flushAtOnce(c) : sendFrames(c, err);
	} else if (req.op == PDVD_OP_FLUSH) {
		rc = c->layer ? sendResp(c->fd, -EINVAL, 0, NULL, 0) : flushAtOnce(c);
	} else if (req.op == PDVL_OP_FLUSH) {
		rc = sendFrames(c, sessionFlush(c));
	} else if (req.op == PDVL_OP_SHOW && c->layer) {
		pdvl_show_req_t sr;
		int err = EINVAL;

		if (req.payload_len == sizeof(sr)) {
			memcpy(&sr, payload, sizeof(sr));
			err = layerShow(c, &sr);
		}
		rc = sendResp(c->fd, -err, 0, NULL, 0);
	} else if (req.op == PDVL_OP_DROP && c->layer) {
		uint32_t before = 0;

		if (req.payload_len == sizeof(before))
			memcpy(&before, payload, sizeof(before));
		if (before != 0)
			giveBack(c, before);
		rc = sendResp(c->fd, before != 0 ? 0 : -EINVAL, 0, NULL, 0);
	} else if (req.op == PDVL_OP_RESET && c->layer) {
		giveBack(c, 0);
		c->needParams = 1;
		rc = sendResp(c->fd, -be_reset(c->be), 0, NULL, 0);
	} else if (req.op == PDVL_OP_BAR && c->layer) {
		pdvl_bar_req_t br;
		int err = EINVAL;

		if (req.payload_len >= sizeof(br)) {
			memcpy(&br, payload, sizeof(br));
			BERect where = { br.x, br.y, br.width, br.height };
			if (br.width == 0 || br.height == 0)
				err = be_bar(c->be, NULL, &where);
			else if (br.width <= kMaxW * 2 && br.height <= kMaxH * 2 &&
			    (uint64_t)br.width * br.height * 4 == req.payload_len - sizeof(br))
				err = be_bar(c->be, payload + sizeof(br), &where);
		}
		rc = sendResp(c->fd, -err, 0, NULL, 0);
	} else if (req.op == PDVD_OP_DESTROY_SESSION) {
		sessionClose(c);
		rc = sendResp(c->fd, 0, 0, NULL, 0);
	} else {
		rc = sendResp(c->fd, -ENOSYS, 0, NULL, 0);
	}
	free(payload);
	return rc;
}

static void
clientFree(Client *c)
{
	sessionClose(c);
	close(c->fd);
	free(c);
	pthread_mutex_lock(&sLock);
	sClients--;
	pthread_mutex_unlock(&sLock);
}

static void *
clientThread(void *arg)
{
	Client *c = arg;

	for (;;) {
		struct pollfd p = { c->fd, POLLIN, 0 };
		if (poll(&p, 1, -1) < 0) {
			if (errno == EINTR)
				continue;
			break;
		}
		if (handleRequest(c) < 0)
			break;
	}
	clientFree(c);
	return NULL;
}

static void
clientStart(int fd)
{
	Client *c = NULL;
	int buf = kSocketBuffer, full;
	struct timeval tick = { 1, 0 };
	pthread_attr_t attr;
	pthread_t thread;

	pthread_mutex_lock(&sLock);
	full = sClients >= kMaxClients;
	if (!full)
		sClients++;
	pthread_mutex_unlock(&sLock);
	if (full) {
		close(fd);
		return;
	}
	if ((c = calloc(1, sizeof(*c))) == NULL) {
		close(fd);
		pthread_mutex_lock(&sLock);
		sClients--;
		pthread_mutex_unlock(&sLock);
		return;
	}
	c->fd = fd;
	setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &buf, sizeof(buf));
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tick, sizeof(tick));
	setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tick, sizeof(tick));
	pthread_attr_init(&attr);
	pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
	if (pthread_create(&thread, &attr, clientThread, c) != 0)
		clientFree(c);
	pthread_attr_destroy(&attr);
}

static int
listenOn(const char *path)
{
	struct sockaddr_un sa;
	int fd;

	memset(&sa, 0, sizeof(sa));
	sa.sun_family = AF_UNIX;
	if (strlen(path) >= sizeof(sa.sun_path))
		return -1;
	strcpy(sa.sun_path, path);
	unlink(path);
	if ((fd = socket(AF_UNIX, SOCK_STREAM, 0)) < 0)
		return -1;
	if (bind(fd, (struct sockaddr *)&sa, sizeof(sa)) < 0 || chmod(path, 0666) < 0 || listen(fd, 16) < 0) {
		say("%s: %s", path, strerror(errno));
		close(fd);
		return -1;
	}
	return fd;
}

#ifdef __APPLE__
// root opened the message queue and bound the socket, what reads the streams of others needs neither
static int
dropPrivileges(void)
{
	struct passwd *pw = getpwnam("nobody");

	if (pw == NULL) {
		say("no nobody account");
		return -1;
	}
	uid_t uid = pw->pw_uid;
	gid_t gid = pw->pw_gid;
	if (setgroups(1, &gid) < 0 || setgid(gid) < 0 || setuid(uid) < 0 || setuid(0) == 0) {
		say("cannot become nobody: %s", strerror(errno));
		return -1;
	}
	return 0;
}

// the message queue shows up once the VideoCore has answered, some time after launchd starts this. In an
// emulator it never does, there is no socket then, and VideoToolbox's callers decode on the CPU
static int
waitForVCHIQ(void)
{
	IONotificationPortRef port = IONotificationPortCreate(kIOMasterPortDefault);
	io_iterator_t it = 0;
	io_service_t service;

	if (port == NULL || IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("BCM2837VCHIQ"),
	    NULL, NULL, &it) != KERN_SUCCESS) {
		say("no notifications from IOKit");
		return -1;
	}
	while ((service = IOIteratorNext(it)) == 0) {
		struct {
			mach_msg_header_t h;
			uint8_t body[1024];
		} msg;

		mach_msg(&msg.h, MACH_RCV_MSG, 0, sizeof(msg), IONotificationPortGetMachPort(port), MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
	}
	IOObjectRelease(service);
	IOObjectRelease(it);
	IONotificationPortDestroy(port);
	return 0;
}
#endif

int
main(int argc, char **argv)
{
	const char *path = argc > 1 ? argv[1] : PDVD_SOCKET_DEFAULT;
	int srv;

	signal(SIGPIPE, SIG_IGN);
	setvbuf(stderr, NULL, _IOLBF, 0);
#ifdef __APPLE__
	unlink(path);           // one a killed daemon left would only make clients wait for a refusal
	if (waitForVCHIQ() < 0)
		return 1;
#endif
	if (be_init(say) != 0) {
		say("no hardware decoder: video is decoded on the CPU");
		return 0;
	}
	if ((srv = listenOn(path)) < 0)
		return 1;
#ifdef __APPLE__
	if (dropPrivileges() < 0)
		return 1;
#endif
	say("%s: H.264 up to %ux%u on %s", be_name(), kMaxW, kMaxH, path);
	for (;;) {
		int fd = accept(srv, NULL, NULL);
		if (fd >= 0)
			clientStart(fd);
		else if (errno != EINTR && errno != ECONNABORTED) {
			say("accept: %s", strerror(errno));
			usleep(100000);
		}
	}
}
