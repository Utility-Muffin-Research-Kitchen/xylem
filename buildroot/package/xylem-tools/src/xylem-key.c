/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * xylem-key: the keys and buttons, read from the kernel's input devices, for
 * shell scripts (USB storage mode).
 *
 *   xylem-key held CODE [MS]   true when a device that has key CODE reports it
 *                           held now (EVIOCGKEY). If no device has the key
 *                           yet (drivers probe in the background), looks
 *                           again every 10 ms for up to MS (default 300).
 *   xylem-key wait [MS]        waits up to MS (default: for good) for any key or
 *                           button to go down on any device, and prints its
 *                           code; false when the time runs out.
 *   xylem-key watch            prints the code of every key or button that goes
 *                           down, a line each, until killed: for a loop that
 *                           checks other things too, without opening and
 *                           closing the devices each time round.
 *   xylem-key press CODE       waits for good for key CODE to go down, on the
 *                           devices that have it only (so a touch or the
 *                           stick never wakes it), and exits true; false if
 *                           no device has it. A press that ends a sleep
 *                           (CLOCK_BOOTTIME gained on CLOCK_MONOTONIC since
 *                           the last look) doesn't count: the press that
 *                           woke the unit isn't one to act on.
 *
 * Releases and auto-repeats don't count as presses, so a key still held from
 * before doesn't either.
 *
 * CODE is the kernel's number (linux/input-event-codes.h): 115 Volume Up,
 * 114 Volume Down, 116 Power. By key code, not by device name, so the same
 * call works on every board: the MLP1's volume keys are "gpio-keys-vol", the
 * RG DS Plus's another gpio-keys device.
 *
 * Closing an input device waits for an RCU grace period in the kernel
 * (evdev_detach_client), about 6 ms a device on the MLP1: opening and closing
 * all five there took 30 ms. So `held`, which runs in rcS on every boot, finds
 * the devices with the key from their capabilities in sysfs, opens only
 * those, and leaves the closing to a child it forks, so the caller doesn't
 * wait for it. The child closes only once the caller has gone: the last close
 * is the one that waits, and a child that closed first left it to the
 * caller's exit (16 ms on the RG DS Plus, 2.7 ms with the child last).
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define MAX_DEVICES 32
#define BITS_PER_LONG (8 * sizeof(long))
#define NLONGS(n) (((n) + BITS_PER_LONG - 1) / BITS_PER_LONG)

static int test_bit(const unsigned long *bits, int n)
{
	return (bits[n / BITS_PER_LONG] >> (n % BITS_PER_LONG)) & 1;
}

static long now_ms(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000L + t.tv_nsec / 1000000L;
}

/*
 * Whether input device NAME (event0) has key CODE, from sysfs: its key
 * capabilities are hex words, the most significant first, each one a long.
 */
static int has_key(const char *name, int code)
{
	char path[96], line[512], *words[NLONGS(KEY_CNT)];
	int n = 0, word = code / BITS_PER_LONG;
	FILE *f;

	snprintf(path, sizeof(path), "/sys/class/input/%.32s/device/capabilities/key", name);
	if (!(f = fopen(path, "r")))
		return 0;
	if (!fgets(line, sizeof(line), f))
		line[0] = 0;
	fclose(f);
	for (char *p = strtok(line, " \n"); p && n < (int)NLONGS(KEY_CNT); p = strtok(NULL, " \n"))
		words[n++] = p;
	if (word >= n)
		return 0;
	return (strtoul(words[n - 1 - word], NULL, 16) >> (code % BITS_PER_LONG)) & 1;
}

/* 1 held, 0 not held, -1 no device has the key. Open devices go to fds. */
static int held_once(int code, int *fds, int *nfds)
{
	DIR *dir = opendir("/sys/class/input");
	struct dirent *e;
	int result = -1;

	if (!dir)
		return -1;
	while ((e = readdir(dir)) && *nfds < MAX_DEVICES) {
		unsigned long state[NLONGS(KEY_CNT)] = { 0 };
		char path[64];
		int fd;

		if (strncmp(e->d_name, "event", 5) || !has_key(e->d_name, code))
			continue;
		if (result < 0)
			result = 0;
		snprintf(path, sizeof(path), "/dev/input/%.32s", e->d_name);
		if ((fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)) < 0)
			continue;
		fds[(*nfds)++] = fd;
		if (ioctl(fd, EVIOCGKEY(sizeof(state)), state) >= 0 && test_bit(state, code))
			result = 1;
	}
	closedir(dir);
	return result;
}

static int held(int code, long ms)
{
	long deadline = now_ms() + ms;
	int fds[MAX_DEVICES], n = 0, r;

	while ((r = held_once(code, fds, &n)) < 0 && now_ms() < deadline)
		usleep(10000);
	/* The child holds the devices and closes them after the caller has gone;
	 * the answer is now */
	if (n > 0) {
		pid_t caller = getpid();

		if (fork() == 0) {
			while (getppid() == caller)
				usleep(1000);
			for (int i = 0; i < n; i++)
				close(fds[i]);
			_exit(0);
		}
	}
	_exit(r == 1 ? 0 : 1);
}

/* Every /dev/input/event* that opens, into fds; their number */
static int open_all(int *fds)
{
	DIR *dir = opendir("/dev/input");
	struct dirent *e;
	int n = 0;

	if (!dir)
		return 0;
	while ((e = readdir(dir)) && n < MAX_DEVICES) {
		int fd;

		if (strncmp(e->d_name, "event", 5))
			continue;
		fd = openat(dirfd(dir), e->d_name, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
		if (fd >= 0)
			fds[n++] = fd;
	}
	closedir(dir);
	return n;
}

/* Drop a disconnected or failed device fd so poll() stops returning for it. */
static void drop_fd(struct pollfd *p, int *n, int idx)
{
	close(p[idx].fd);
	p[idx] = p[--(*n)];
}

/* Presses on any device, each code printed on its own line: until the first
   one when once is set (false if MS runs out first), else for good */
static int presses(long ms, int once)
{
	int fds[MAX_DEVICES], n = open_all(fds);
	struct pollfd p[MAX_DEVICES];
	long deadline = ms >= 0 ? now_ms() + ms : 0;

	if (!n)
		return 1;
	for (int i = 0; i < n; i++)
		p[i] = (struct pollfd){ .fd = fds[i], .events = POLLIN };
	for (;;) {
		long left = -1;

		if (ms >= 0 && (left = deadline - now_ms()) <= 0)
			return 1;
		if (poll(p, n, (int)left) < 0 && errno != EINTR)
			return 1;
		for (int i = 0; i < n; i++) {
			int dead = (p[i].revents & (POLLHUP | POLLERR | POLLNVAL)) != 0;

			if (p[i].revents & POLLIN) {
				struct input_event ev[16];
				ssize_t got;

				while ((got = read(p[i].fd, ev, sizeof(ev))) > 0)
					for (size_t j = 0; j < (size_t)got / sizeof(ev[0]); j++) {
						char line[16];
						int len;

						if (ev[j].type != EV_KEY || ev[j].value != 1)
							continue;
						/* Straight to the file, unbuffered, for a reader polling it */
						len = snprintf(line, sizeof(line), "%u\n", ev[j].code);
						if (write(1, line, len) != len)
							return 1;
						if (once)
							return 0;
					}
				if (got == 0 || (got < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR))
					dead = 1;
			}
			if (dead) {
				drop_fd(p, &n, i--);
				if (!n)
					return 1;
			}
		}
	}
}

/* Time spent asleep since boot, in ms: CLOCK_BOOTTIME counts it, MONOTONIC not */
static long asleep_ms(void)
{
	struct timespec b, m;

	clock_gettime(CLOCK_BOOTTIME, &b);
	clock_gettime(CLOCK_MONOTONIC, &m);
	return (b.tv_sec - m.tv_sec) * 1000 + (b.tv_nsec - m.tv_nsec) / 1000000;
}

/* Key CODE going down on a device that has it, once, a sleep's waking press
   left out */
static int press(int code)
{
	DIR *dir = opendir("/sys/class/input");
	struct dirent *e;
	struct pollfd p[MAX_DEVICES];
	int n = 0;
	long slept;

	if (!dir)
		return 1;
	while ((e = readdir(dir)) && n < MAX_DEVICES) {
		char path[64];
		int fd;

		if (strncmp(e->d_name, "event", 5) || !has_key(e->d_name, code))
			continue;
		snprintf(path, sizeof(path), "/dev/input/%.32s", e->d_name);
		if ((fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)) >= 0)
			p[n++] = (struct pollfd){ .fd = fd, .events = POLLIN };
	}
	closedir(dir);
	if (!n)
		return 1;
	slept = asleep_ms();
	for (;;) {
		if (poll(p, n, -1) < 0 && errno != EINTR)
			return 1;
		for (int i = 0; i < n; i++) {
			int dead = (p[i].revents & (POLLHUP | POLLERR | POLLNVAL)) != 0;

			if (p[i].revents & POLLIN) {
				struct input_event ev[16];
				ssize_t got;

				while ((got = read(p[i].fd, ev, sizeof(ev))) > 0)
					for (size_t j = 0; j < (size_t)got / sizeof(ev[0]); j++) {
						long now;

						if (ev[j].type != EV_KEY || ev[j].code != code || ev[j].value != 1)
							continue;
						/* More than 100 ms asleep since the last look: this press
						   woke the unit */
						now = asleep_ms();
						if (now - slept > 100) {
							slept = now;
							continue;
						}
						return 0;
					}
				if (got == 0 || (got < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR))
					dead = 1;
			}
			if (dead) {
				drop_fd(p, &n, i--);
				if (!n)
					return 1;
			}
		}
	}
}

static int usage(void)
{
	fputs("usage: xylem-key held CODE [MS] | xylem-key wait [MS] | xylem-key watch | xylem-key press CODE\n", stderr);
	return 2;
}

int main(int argc, char **argv)
{
	if (argc >= 3 && !strcmp(argv[1], "held")) {
		int code = atoi(argv[2]);

		if (code <= 0 || code >= KEY_CNT)
			return usage();
		return held(code, argc >= 4 ? atol(argv[3]) : 300);
	}
	if (argc >= 2 && !strcmp(argv[1], "wait"))
		return presses(argc >= 3 ? atol(argv[2]) : -1, 1);
	if (argc == 2 && !strcmp(argv[1], "watch"))
		return presses(-1, 0);
	if (argc == 3 && !strcmp(argv[1], "press")) {
		int code = atoi(argv[2]);

		if (code <= 0 || code >= KEY_CNT)
			return usage();
		return press(code);
	}
	return usage();
}
