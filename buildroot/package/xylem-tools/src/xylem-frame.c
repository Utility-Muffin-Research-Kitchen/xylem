/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * xylem-frame [-t SECONDS] [NAME]: stamp the first KMS frame of whatever starts
 * next, as "xylem-mark: NAME T s crtc=ID" in the kernel log (NAME defaults to
 * first-frame; T is on the same clock as xylem-mark).
 *
 * At boot the panels show the fbdev console's framebuffer, which the boot
 * screen draws into. A KMS client (Weston, SDL on KMSDRM) puts its
 * own framebuffer on the CRTC with its first commit. This notes each CRTC's
 * framebuffer id, then polls every millisecond until one changes, so the
 * stamp is when a new picture went to the display (within a millisecond and
 * a vblank).
 *
 * Run it just before the client: it returns once it's watching, and the
 * watching half carries on in the background, for SECONDS at most (60).
 *
 * The first process to open a DRM device with no master becomes its master,
 * which would keep the client from setting a mode, so this drops master at
 * once, and says whether it had it. Raw ioctls, no libdrm.
 */
#include <drm/drm.h>
#include <drm/drm_mode.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define MAX_CRTCS 8

static double counter_s(void)
{
	uint64_t count, freq;

	__asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(count));
	__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(freq));
	return (double)count / freq;
}

/* A master gets EINVAL for magic 0; anyone else EACCES */
static int is_master(int fd)
{
	struct drm_auth auth = { .magic = 0 };

	return ioctl(fd, DRM_IOCTL_AUTH_MAGIC, &auth) < 0 && errno != EACCES;
}

static int crtc_fb(int fd, uint32_t id, uint32_t *fb)
{
	struct drm_mode_crtc c;

	memset(&c, 0, sizeof(c));
	c.crtc_id = id;
	if (ioctl(fd, DRM_IOCTL_MODE_GETCRTC, &c) < 0)
		return -1;
	*fb = c.fb_id;
	return 0;
}

static void stamp(const char *name, double t, uint32_t crtc)
{
	char line[160];
	int fd, n;

	n = snprintf(line, sizeof(line), "xylem-mark: %s %.3f s crtc=%u\n", name, t, crtc);
	fd = open("/dev/kmsg", O_WRONLY);
	if (fd >= 0) {
		if (write(fd, line, n) < 0) { /* nothing to do about it */ }
		close(fd);
	}
}

int main(int argc, char **argv)
{
	struct drm_mode_card_res res;
	uint32_t crtcs[MAX_CRTCS], fbs[MAX_CRTCS], fb;
	const char *name = "first-frame";
	double limit = 60, start;
	int fd, ready[2], opt, i, was_master, n;
	struct timespec ms = { 0, 1000000 };
	char c;

	while ((opt = getopt(argc, argv, "t:")) != -1) {
		if (opt == 't')
			limit = atof(optarg);
		else {
			fprintf(stderr, "usage: xylem-frame [-t seconds] [name]\n");
			return 2;
		}
	}
	if (optind < argc)
		name = argv[optind];

	fd = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
	if (fd < 0) {
		perror("xylem-frame: /dev/dri/card0");
		return 1;
	}
	was_master = is_master(fd);
	if (was_master && ioctl(fd, DRM_IOCTL_DROP_MASTER, 0) < 0) {
		perror("xylem-frame: dropping master");
		return 1;
	}

	memset(&res, 0, sizeof(res));
	res.crtc_id_ptr = (uintptr_t)crtcs;
	res.count_crtcs = MAX_CRTCS;
	if (ioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) < 0) {
		perror("xylem-frame: GETRESOURCES");
		return 1;
	}
	n = res.count_crtcs < MAX_CRTCS ? res.count_crtcs : MAX_CRTCS;
	for (i = 0; i < n; i++)
		if (crtc_fb(fd, crtcs[i], &fbs[i]) < 0)
			fbs[i] = 0;

	printf("xylem-frame: watching %d CRTCs for %s (had master: %s, master now: %s):",
	       n, name, was_master ? "yes" : "no", is_master(fd) ? "yes" : "no");
	for (i = 0; i < n; i++)
		printf(" %u=fb%u", crtcs[i], fbs[i]);
	printf("\n");
	fflush(stdout);

	/* The parent returns once the child is watching */
	if (pipe(ready) < 0)
		return 1;
	switch (fork()) {
	case -1:
		return 1;
	case 0:
		break;
	default:
		close(ready[1]);
		return read(ready[0], &c, 1) == 1 ? 0 : 1;
	}
	close(ready[0]);
	setsid();
	if (write(ready[1], "r", 1) != 1)
		return 1;
	close(ready[1]);

	start = counter_s();
	while (counter_s() - start < limit) {
		for (i = 0; i < n; i++) {
			if (crtc_fb(fd, crtcs[i], &fb) == 0 && fb != fbs[i] && fb != 0) {
				stamp(name, counter_s(), crtcs[i]);
				return 0;
			}
		}
		nanosleep(&ms, NULL);
	}
	stamp("xylem-frame-timeout", counter_s(), 0);
	return 1;
}
