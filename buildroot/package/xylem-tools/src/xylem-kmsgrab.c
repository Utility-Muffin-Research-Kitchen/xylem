/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * xylem-kmsgrab [-c CRTC]: the picture a CRTC is showing, as a PPM on stdout.
 *
 * Takes the framebuffer on the CRTC (the first one showing something, or
 * CRTC; one that feeds an HDMI port only when no other shows anything), exports its buffer as a dma-buf and reads it, so it sees what the
 * panel shows whoever drew it (a port on KMSDRM, the boot screen), with no
 * help from the client. Says on stderr what it read: CRTC, size, format and
 * modifier. Only linear XRGB8888, ARGB8888, XBGR8888 and ABGR8888 are read;
 * anything else is refused with its format and modifier.
 *
 * Called as kmsgrab, it speaks stock LoongOS's kmsgrab, which Leaf's in-game
 * menu and screenshot hotkey call (Jawaka's scanout_capture.h): with no
 * argument it names the CRTCs showing something ("Valid crtcs: ..."); with
 * --crtc N it writes the rows as they are in memory (B, G, R, X) and says
 * "fb handle=H size=WxH(PITCH)" on stderr.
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
	size_t len, x, y;
	uint8_t *map, *row;
	int fd, opt, swap_rb, stock;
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
	switch (fb.pixel_format) {
	case DRM_FORMAT_XRGB8888:
	case DRM_FORMAT_ARGB8888:
		swap_rb = 0;
		break;
	case DRM_FORMAT_XBGR8888:
	case DRM_FORMAT_ABGR8888:
		swap_rb = 1;
		break;
	default:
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
	len = (size_t)fb.offsets[0] + (size_t)fb.pitches[0] * fb.height;
	map = mmap(NULL, len, PROT_READ, MAP_SHARED, prime.fd, 0);
	if (map == MAP_FAILED) {
		perror("xylem-kmsgrab: mmap");
		return 1;
	}
	sync.flags = DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ;
	xioctl(prime.fd, DMA_BUF_IOCTL_SYNC, &sync);

	if (stock) {
		fprintf(stderr, "fb handle=%u size=%ux%u(%u)\n", fb.handles[0], fb.width, fb.height, fb.pitches[0]);
		if (swap_rb) {
			fprintf(stderr, "xylem-kmsgrab: format not read\n");
			return 1;
		}
		fwrite(map + fb.offsets[0], fb.pitches[0], fb.height, stdout);
		goto done;
	}
	printf("P6\n%u %u\n255\n", fb.width, fb.height);
	row = malloc((size_t)fb.width * 3);
	if (!row)
		return 1;
	for (y = 0; y < fb.height; y++) {
		const uint8_t *src = map + fb.offsets[0] + y * fb.pitches[0];

		for (x = 0; x < fb.width; x++) {
			/* little-endian XRGB8888 is B, G, R, X in memory */
			row[x * 3 + 0] = src[x * 4 + (swap_rb ? 0 : 2)];
			row[x * 3 + 1] = src[x * 4 + 1];
			row[x * 3 + 2] = src[x * 4 + (swap_rb ? 2 : 0)];
		}
		fwrite(row, 3, fb.width, stdout);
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
