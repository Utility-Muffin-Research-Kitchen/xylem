/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * poweron-led: the MLP1's LED hook for xylem-poweron (/usr/libexec/xylem/
 * poweron-led charger). Runs as a child of xylem-poweron (PID 1, with only
 * /dev mounted) when a charger switched the unit on: glows the AW20036 LED ring
 * on /dev/i2c-1 (0x3a) amber for 1.5 s, then puts it back to sleep before
 * xylem-poweron powers off.
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/i2c.h>
#include <linux/i2c-dev.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define RING_BUS	"/dev/i2c-1"
#define RING_ADDR	0x3a
#define RING_MS		1500

static void say(const char *fmt, ...)
{
	char line[200];
	va_list ap;
	int fd, n;

	n = snprintf(line, sizeof(line), "poweron-led: ");
	va_start(ap, fmt);
	n += vsnprintf(line + n, sizeof(line) - n, fmt, ap);
	va_end(ap);
	if (n >= (int)sizeof(line) - 1)
		n = sizeof(line) - 2;
	line[n++] = '\n';
	fd = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
	if (fd >= 0) {
		(void)!write(fd, line, n);
		close(fd);
	} else {
		fwrite(line, 1, n, stderr);
	}
}

/* A device node the kernel may still be registering: up to `ms` */
static int open_wait(const char *path, int ms)
{
	struct timespec t = { 0, 10 * 1000 * 1000 };
	int fd;

	for (;;) {
		fd = open(path, O_RDWR | O_CLOEXEC);
		if (fd >= 0 || ms <= 0)
			return fd;
		nanosleep(&t, NULL);
		ms -= 10;
	}
}

/* A write to the ring chip, its page selected in the same transfer */
static int ring_set(int fd, int page, uint8_t reg, const uint8_t *data, size_t len)
{
	uint8_t sel[2] = { 0xf0, (uint8_t)(0xc0 | page) };
	uint8_t buf[32];
	struct i2c_msg msgs[2] = {
		{ .addr = RING_ADDR, .flags = 0, .len = 2, .buf = sel },
		{ .addr = RING_ADDR, .flags = 0, .len = (uint16_t)(len + 1), .buf = buf },
	};
	struct i2c_rdwr_ioctl_data xfer = { .msgs = msgs, .nmsgs = 2 };

	if (len + 1 > sizeof(buf))
		return -1;
	buf[0] = reg;
	memcpy(buf + 1, data, len);
	return ioctl(fd, I2C_RDWR, &xfer) == 2 ? 0 : -1;
}

/* The whole ring amber for RING_MS, then asleep (Jawaka's recipe: reset,
   20 mA, every LED on, two rows, awake; DIM and FADE per channel, each LED
   three channels, blue first) */
static int ring_amber(void)
{
	static const uint8_t on[6] = { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff };
	static const uint8_t one = 0x01, gccr = 0x10, awake = 0x00, asleep = 0x80;
	struct timespec t = { RING_MS / 1000, (RING_MS % 1000) * 1000 * 1000 };
	struct timespec reset = { 0, 2 * 1000 * 1000 };
	uint8_t dim[24], fade[24];
	int fd, i, rc = 0;

	fd = open_wait(RING_BUS, 300);
	if (fd < 0 || ioctl(fd, I2C_SLAVE, RING_ADDR) < 0) {
		say("no ring (%s)", strerror(errno));
		if (fd >= 0)
			close(fd);
		return 1;
	}
	for (i = 0; i < 24; i++) {
		dim[i] = 40;
		/* blue, green, red */
		fade[i] = i % 3 == 0 ? 0 : i % 3 == 1 ? 90 : 255;
	}
	if (ring_set(fd, 0, 0x02, &one, 1) < 0) {
		rc = 1;
		goto out;
	}
	nanosleep(&reset, NULL);
	if (ring_set(fd, 0, 0x03, &gccr, 1) < 0 || ring_set(fd, 0, 0x31, on, 6) < 0 ||
	    ring_set(fd, 0, 0x80, &one, 1) < 0 || ring_set(fd, 0, 0x01, &awake, 1) < 0 ||
	    ring_set(fd, 1, 0x00, dim, 24) < 0 || ring_set(fd, 2, 0x00, fade, 24) < 0) {
		rc = 1;
		goto out;
	}
	nanosleep(&t, NULL);
out:
	ring_set(fd, 0, 0x01, &asleep, 1);
	close(fd);
	return rc;
}

int main(int argc, char **argv)
{
	if (argc != 2 || strcmp(argv[1], "charger") != 0) {
		fprintf(stderr, "usage: poweron-led charger\n");
		return 2;
	}
	return ring_amber();
}
