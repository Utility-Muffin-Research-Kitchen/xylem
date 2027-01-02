/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * xylem-kmsgrab [-c CRTC]: the picture a CRTC is showing, as a PPM on stdout.
 *
 * Takes the framebuffer on the CRTC (the first one showing something, or
 * CRTC; one that feeds an HDMI port only when no other shows anything), exports its buffer as a dma-buf and reads it, so it sees what the
 * panel shows whoever drew it (a port on KMSDRM, the boot screen), with no
 * help from the client. Says on stderr what it read: CRTC, size, format and
 * modifier. Only linear RGB buffers are read, in the formats the displays'
 * primary planes show (formats below); anything else is refused with its
 * format and modifier. A plane over that one isn't read: Weston never puts a
 * window on one (its patch 0005).
 *
 * Called as kmsgrab, it speaks stock LoongOS's kmsgrab, which Leaf's in-game
 * menu and screenshot hotkey call (Jawaka's scanout_capture.h): with no
 * argument it names the CRTCs showing something ("Valid crtcs: ..."); with
 * --crtc N it writes the rows in B, G, R, X, as they are in memory for
 * XRGB8888, and says "fb handle=H size=WxH(PITCH)" on stderr, with the pitch of
 * what it writes.
 *
 * Root only: the kernel hands out a framebuffer's buffer to the DRM master
 * or CAP_SYS_ADMIN. Like xylem-frame, it drops master at once if it got it, so
 * it never keeps a client from setting a mode. Raw ioctls, no libdrm.
 */
#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/dma-buf.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#define MAX_CRTCS 8

/* Bytes in a pixel, and the bit each colour starts at in it (little-endian) */
static const struct format {
	uint32_t fourcc;
	uint8_t bytes, r, g, b;
} formats[] = {
	{ DRM_FORMAT_XRGB8888, 4, 16, 8, 0 },
	{ DRM_FORMAT_ARGB8888, 4, 16, 8, 0 },
	{ DRM_FORMAT_XBGR8888, 4, 0, 8, 16 },
	{ DRM_FORMAT_ABGR8888, 4, 0, 8, 16 },
	{ DRM_FORMAT_RGB888, 3, 16, 8, 0 },
	{ DRM_FORMAT_BGR888, 3, 0, 8, 16 },
	{ DRM_FORMAT_RGB565, 2, 11, 5, 0 },
	{ DRM_FORMAT_BGR565, 2, 0, 5, 11 },
};

/* A row of pixels as R, G, B, or as B, G, R, X */
static void convert(const struct format *f, const uint8_t *src, uint8_t *dst, uint32_t width, int bgrx)
{
	uint32_t x, p, r, g, b;

	for (x = 0; x < width; x++, src += f->bytes) {
		p = src[0] | src[1] << 8 | (f->bytes > 2 ? src[2] << 16 : 0);
		r = p >> f->r;
		g = p >> f->g;
		b = p >> f->b;
		if (f->bytes == 2) {	/* 5, 6 and 5 bits, to 8 */
			r = (r & 31) * 255 / 31;
			g = (g & 63) * 255 / 63;
			b = (b & 31) * 255 / 31;
		}
		*dst++ = bgrx ? b : r;
		*dst++ = g;
		*dst++ = bgrx ? r : b;
		if (bgrx)
			*dst++ = 255;
	}
}

static int xioctl(int fd, unsigned long req, void *arg)
{
	int r;

	do
		r = ioctl(fd, req, arg);
	while (r < 0 && (errno == EINTR || errno == EAGAIN));
	return r;
}

/* The DRM device with CRTCs (the display, not the GPU's render node) */
static int open_display(uint32_t *crtcs, uint32_t *ncrtcs)
{
	char path[32];
	int i, fd;

	for (i = 0; i < 4; i++) {
		struct drm_mode_card_res res;

		snprintf(path, sizeof(path), "/dev/dri/card%d", i);
		fd = open(path, O_RDWR | O_CLOEXEC);
		if (fd < 0)
			continue;
		memset(&res, 0, sizeof(res));
		if (xioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) == 0 && res.count_crtcs > 0) {
			uint32_t n = res.count_crtcs > MAX_CRTCS ? MAX_CRTCS : res.count_crtcs;

			memset(&res, 0, sizeof(res));
			res.count_crtcs = n;
			res.crtc_id_ptr = (uintptr_t)crtcs;
			if (xioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) == 0) {
				*ncrtcs = n;
				ioctl(fd, DRM_IOCTL_DROP_MASTER, 0);
				return fd;
			}
		}
		close(fd);
	}
	return -1;
}

/* The CRTC an HDMI connector is fed from, for each that has one, as a mask
 * over crtcs. count_modes set, so the kernel answers from what it knows and
 * doesn't ask the TV */
static uint32_t hdmi_crtcs(int fd, const uint32_t *crtcs, uint32_t ncrtcs)
{
	struct drm_mode_card_res res;
	uint32_t conns[MAX_CRTCS], i, k, mask = 0;

	memset(&res, 0, sizeof(res));
	if (xioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) < 0 ||
	    res.count_connectors > MAX_CRTCS)
		return 0;
	k = res.count_connectors;
	memset(&res, 0, sizeof(res));
	res.connector_id_ptr = (uintptr_t)conns;
	res.count_connectors = k;
	if (xioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) < 0)
		return 0;
	for (i = 0; i < k; i++) {
		struct drm_mode_modeinfo mode;
		struct drm_mode_get_connector c;
		struct drm_mode_get_encoder e;
		uint32_t n;

		memset(&c, 0, sizeof(c));
		c.connector_id = conns[i];
		c.count_modes = 1;
		c.modes_ptr = (uintptr_t)&mode;
		if (xioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c) < 0 ||
		    c.connector_type != DRM_MODE_CONNECTOR_HDMIA || !c.encoder_id)
			continue;
		memset(&e, 0, sizeof(e));
		e.encoder_id = c.encoder_id;
		if (xioctl(fd, DRM_IOCTL_MODE_GETENCODER, &e) < 0)
			continue;
		for (n = 0; n < ncrtcs; n++)
			if (crtcs[n] == e.crtc_id)
				mask |= 1u << n;
	}
	return mask;
}

int main(int argc, char **argv)
{
	uint32_t crtcs[MAX_CRTCS], ncrtcs = 0, want = 0, i, k, fb_id = 0, crtc_id = 0, tv = 0;
	struct drm_mode_fb_cmd2 fb;
	struct drm_prime_handle prime;
	struct drm_gem_close gclose;
	struct dma_buf_sync sync;
	const struct format *f = NULL;
	size_t len, y, in, out;
	uint8_t *map, *row;
	int fd, opt, stock;
	const char *name = strrchr(argv[0], '/');

	name = name ? name + 1 : argv[0];
	stock = strcmp(name, "kmsgrab") == 0;
	if (stock) {
		if (argc == 3 && strcmp(argv[1], "--crtc") == 0)
			want = strtoul(argv[2], NULL, 0);
	} else while ((opt = getopt(argc, argv, "c:")) != -1) {
		if (opt == 'c')
			want = strtoul(optarg, NULL, 0);
		else {
			fprintf(stderr, "usage: xylem-kmsgrab [-c CRTC] > picture.ppm\n");
			return 2;
		}
	}
	fd = open_display(crtcs, &ncrtcs);
	if (fd < 0) {
		fprintf(stderr, "xylem-kmsgrab: no display device\n");
		return 1;
	}
	/* The panel first: a TV beside it shows the same picture, larger */
	if (!want)
		tv = hdmi_crtcs(fd, crtcs, ncrtcs);
	for (k = 0; k < 2 * ncrtcs && !fb_id; k++) {
		struct drm_mode_crtc c;

		i = k % ncrtcs;
		if ((want && crtcs[i] != want) || !!(tv & (1u << i)) != (k >= ncrtcs))
			continue;
		memset(&c, 0, sizeof(c));
		c.crtc_id = crtcs[i];
		if (xioctl(fd, DRM_IOCTL_MODE_GETCRTC, &c) == 0 && c.mode_valid && c.fb_id) {
			fb_id = c.fb_id;
			crtc_id = c.crtc_id;
		}
	}
	if (stock && !want) {
		fprintf(stderr, fb_id ? "Valid crtcs: %u\n" : "Valid crtcs:\n", crtc_id);
		return 1;
	}
	if (!fb_id) {
		fprintf(stderr, "xylem-kmsgrab: no CRTC showing a framebuffer%s\n", want ? " (that one)" : "");
		return 1;
	}

	memset(&fb, 0, sizeof(fb));
	fb.fb_id = fb_id;
	if (xioctl(fd, DRM_IOCTL_MODE_GETFB2, &fb) < 0) {
		perror("xylem-kmsgrab: GETFB2");
		return 1;
	}
	fprintf(stderr, "xylem-kmsgrab: crtc %u fb %u %ux%u format %.4s modifier 0x%llx pitch %u offset %u\n",
		crtc_id, fb_id, fb.width, fb.height, (char *)&fb.pixel_format,
		(fb.flags & DRM_MODE_FB_MODIFIERS) ? (unsigned long long)fb.modifier[0] : 0ULL,
		fb.pitches[0], fb.offsets[0]);
	if (!fb.handles[0]) {
		fprintf(stderr, "xylem-kmsgrab: no buffer handle (needs root)\n");
		return 1;
	}
	if ((fb.flags & DRM_MODE_FB_MODIFIERS) && fb.modifier[0] != DRM_FORMAT_MOD_LINEAR) {
		fprintf(stderr, "xylem-kmsgrab: not a linear buffer; can't read it\n");
		return 1;
	}
	for (i = 0; i < sizeof(formats) / sizeof(formats[0]); i++)
		if (formats[i].fourcc == fb.pixel_format)
			f = &formats[i];
	if (!f) {
		fprintf(stderr, "xylem-kmsgrab: format not read\n");
		return 1;
	}

	memset(&prime, 0, sizeof(prime));
	prime.handle = fb.handles[0];
	prime.flags = DRM_CLOEXEC;
	if (xioctl(fd, DRM_IOCTL_PRIME_HANDLE_TO_FD, &prime) < 0) {
		perror("xylem-kmsgrab: PRIME_HANDLE_TO_FD");
		return 1;
	}
	/* The last row may end with its last pixel, without the rest of a pitch */
	in = (size_t)fb.width * f->bytes;
	if (!fb.height || fb.pitches[0] < in) {
		fprintf(stderr, "xylem-kmsgrab: a pitch shorter than a row\n");
		return 1;
	}
	len = (size_t)fb.offsets[0] + (size_t)fb.pitches[0] * (fb.height - 1) + in;
	map = mmap(NULL, len, PROT_READ, MAP_SHARED, prime.fd, 0);
	if (map == MAP_FAILED) {
		perror("xylem-kmsgrab: mmap");
		return 1;
	}
	sync.flags = DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ;
	xioctl(prime.fd, DMA_BUF_IOCTL_SYNC, &sync);

	if (stock && f->bytes == 4 && f->b == 0 && fb.pitches[0] == in) {
		fprintf(stderr, "fb handle=%u size=%ux%u(%u)\n", fb.handles[0], fb.width, fb.height, fb.pitches[0]);
		fwrite(map + fb.offsets[0], fb.pitches[0], fb.height, stdout);
		goto done;
	}
	out = (size_t)fb.width * (stock ? 4 : 3);
	/* A row is copied first: reading the buffer byte by byte is slow */
	row = malloc(out + in);
	if (!row)
		return 1;
	if (stock)
		fprintf(stderr, "fb handle=%u size=%ux%u(%zu)\n", fb.handles[0], fb.width, fb.height, out);
	else
		printf("P6\n%u %u\n255\n", fb.width, fb.height);
	for (y = 0; y < fb.height; y++) {
		memcpy(row + out, map + fb.offsets[0] + y * fb.pitches[0], in);
		convert(f, row + out, row, fb.width, stock);
		fwrite(row, 1, out, stdout);
	}
done:
	sync.flags = DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ;
	xioctl(prime.fd, DMA_BUF_IOCTL_SYNC, &sync);
	munmap(map, len);
	close(prime.fd);
	for (i = 0; i < 4; i++) {
		if (!fb.handles[i] || (i && fb.handles[i] == fb.handles[0]))
			continue;
		memset(&gclose, 0, sizeof(gclose));
		gclose.handle = fb.handles[i];
		ioctl(fd, DRM_IOCTL_GEM_CLOSE, &gclose);
	}
	close(fd);
	return 0;
}
