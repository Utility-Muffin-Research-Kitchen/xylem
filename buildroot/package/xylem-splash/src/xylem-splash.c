/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * xylem-splash: the RG DS Plus's boot screen, with how long the boot took.
 *
 * Started by the kernel as init, ahead of busybox's init, which it then
 * becomes in the same process (see done()): the picture waits neither for
 * busybox to start nor for any of inittab. The first picture goes straight
 * into /dev/fb0, writes only (plastron's splash, which drew into the
 * framebuffer pixel by pixel, took a quarter of a second); updates are drawn
 * into ordinary memory and copied in one go. fbdev mirrors fb0 onto both
 * panels, and what's drawn there stays after this exits.
 *
 * Then it forks, so init carries on at once, and the background half fills in
 * the readout as the boot gets there:
 *
 *   picture  both panels lit. The kernel powers them up in the background
 *            (patch 0002) and logs "xylem: panels on" when the last one is
 *            done; read from /dev/kmsg. If the panels were on before this
 *            drew, the picture is when it drew.
 *   ssh up   dropbear running (its pid file exists): reachable over the cable.
 *
 * Times are on the ARM generic counter, which starts just before U-Boot (its
 * bootstage stamps are on the same counter, U-Boot proper at 7 ms), so they
 * read from U-Boot's start; the boot ROM, DDR init and SPL come before it. The
 * split uses U-Boot's start_kernel stamp from /proc/device-tree/bootstage,
 * read by the background half once init has mounted /proc.
 * The result also goes to the kernel log, as "xylem-splash: ...".
 *
 * A board whose /etc/xylem/board says XYLEM_SPLASH_TURN=1 and whose panel is
 * portrait (the MLP1's 720x960) gets the picture a quarter turn, so it reads
 * the right way up as the unit is held. Every other board, the RG DS line
 * among them, is drawn as before. (From Green Genes, 2026-12-05, where the
 * MLP1 first ran this.)
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#define BACKGROUND 0x000000	/* the framebuffer starts black: see show_first() */
#define LOGO       0x7fd18b
#define TEXT       0xb8c4bc
#define DIM        0x5f6b64

/* Seconds on the ARM generic counter */
static double counter_s(void)
{
	uint64_t count, freq;

	__asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(count));
	__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(freq));
	return (double)count / freq;
}

/* Seconds since the kernel's clock started, as the kernel log counts them */
static double kernel_s(void)
{
	struct timespec now;

	clock_gettime(CLOCK_BOOTTIME, &now);
	return now.tv_sec + now.tv_nsec / 1e9;
}

/*
 * U-Boot's start_kernel stamp, in seconds on the counter; -1 if missing. U-Boot
 * (u-boot/0018) leaves its bootstage records in the device tree as one string,
 * /bootstage/records: "name=us;" each.
 */
static double start_kernel_s(void)
{
	char records[8192], *p;
	FILE *f = fopen("/proc/device-tree/bootstage/records", "r");
	size_t n;

	if (!f)
		return -1;
	n = fread(records, 1, sizeof(records) - 1, f);
	fclose(f);
	records[n] = 0;
	for (p = records; (p = strstr(p, "start_kernel=")); p++)
		if (p == records || p[-1] == ';')
			return strtoul(p + strlen("start_kernel="), NULL, 10) / 1e6;
	return -1;
}

/*
 * A 5x7 font: each glyph is seven rows, five bits each, the leftmost column
 * in the top bit. Capitals, digits, a little punctuation, the logo's
 * lowercase, and s for seconds.
 */
static const struct {
	char c;
	uint8_t rows[7];
} font[] = {
	{' ', {0, 0, 0, 0, 0, 0, 0}},
	{'.', {0, 0, 0, 0, 0, 0x0c, 0x0c}},
	{':', {0, 0x0c, 0x0c, 0, 0x0c, 0x0c, 0}},
	{'-', {0, 0, 0, 0x1f, 0, 0, 0}},
	{'0', {0x0e, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0e}},
	{'1', {0x04, 0x0c, 0x04, 0x04, 0x04, 0x04, 0x0e}},
	{'2', {0x0e, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1f}},
	{'3', {0x1f, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0e}},
	{'4', {0x02, 0x06, 0x0a, 0x12, 0x1f, 0x02, 0x02}},
	{'5', {0x1f, 0x10, 0x1e, 0x01, 0x01, 0x11, 0x0e}},
	{'6', {0x06, 0x08, 0x10, 0x1e, 0x11, 0x11, 0x0e}},
	{'7', {0x1f, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08}},
	{'8', {0x0e, 0x11, 0x11, 0x0e, 0x11, 0x11, 0x0e}},
	{'9', {0x0e, 0x11, 0x11, 0x0f, 0x01, 0x02, 0x0c}},
	{'A', {0x0e, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11}},
	{'B', {0x1e, 0x11, 0x11, 0x1e, 0x11, 0x11, 0x1e}},
	{'C', {0x0e, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0e}},
	{'D', {0x1c, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1c}},
	{'E', {0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x1f}},
	{'F', {0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x10}},
	{'G', {0x0e, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0f}},
	{'H', {0x11, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11}},
	{'I', {0x0e, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0e}},
	{'J', {0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0c}},
	{'K', {0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11}},
	{'L', {0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1f}},
	{'M', {0x11, 0x1b, 0x15, 0x15, 0x11, 0x11, 0x11}},
	{'N', {0x11, 0x11, 0x19, 0x15, 0x13, 0x11, 0x11}},
	{'O', {0x0e, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e}},
	{'P', {0x1e, 0x11, 0x11, 0x1e, 0x10, 0x10, 0x10}},
	{'Q', {0x0e, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0d}},
	{'R', {0x1e, 0x11, 0x11, 0x1e, 0x14, 0x12, 0x11}},
	{'S', {0x0f, 0x10, 0x10, 0x0e, 0x01, 0x01, 0x1e}},
	{'T', {0x1f, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04}},
	{'U', {0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e}},
	{'V', {0x11, 0x11, 0x11, 0x11, 0x11, 0x0a, 0x04}},
	{'W', {0x11, 0x11, 0x11, 0x15, 0x15, 0x15, 0x0a}},
	{'X', {0x11, 0x11, 0x0a, 0x04, 0x0a, 0x11, 0x11}},
	{'Y', {0x11, 0x11, 0x11, 0x0a, 0x04, 0x04, 0x04}},
	{'Z', {0x1f, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1f}},
	{'e', {0, 0, 0x0e, 0x11, 0x1f, 0x10, 0x0e}},
	{'l', {0x0c, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0e}},
	{'m', {0, 0, 0x1a, 0x15, 0x15, 0x11, 0x11}},
	{'s', {0, 0, 0x0e, 0x10, 0x0e, 0x01, 0x1e}},
	{'x', {0, 0, 0x11, 0x0a, 0x04, 0x0a, 0x11}},
	{'y', {0, 0, 0x11, 0x11, 0x0f, 0x01, 0x0e}},
};

static uint32_t *image;
static int width, height;	/* the picture as seen: landscape when turned */
static int turned;		/* XYLEM_SPLASH_TURN: the panel is portrait */

/* Where fill() draws, and which rows and columns it has drawn on */
#define MAX_ROWS 4096
static uint32_t *canvas;
static int canvas_stride;	/* in pixels */
static unsigned char row_drawn[MAX_ROWS];
static int drawn_left = 1 << 30, drawn_right = -1;

static void fill(int x, int y, int w, int h, uint32_t color)
{
	for (int row = y; row < y + h && row < height; row++) {
		if (row < 0)
			continue;
		for (int col = x; col < x + w && col < width; col++)
			if (col >= 0)
				canvas[row * canvas_stride + col] = color;
		if (row < MAX_ROWS)
			row_drawn[row] = 1;
	}
	if (x < drawn_left)
		drawn_left = x < 0 ? 0 : x;
	if (x + w - 1 > drawn_right)
		drawn_right = x + w - 1 < width ? x + w - 1 : width - 1;
}

static int text_width(const char *s, int scale)
{
	int n = strlen(s);

	return n ? (n * 6 - 1) * scale : 0;
}

/* One line of text, centered across the screen, its top at y */
static void text(int y, int scale, uint32_t color, const char *s)
{
	int x = (width - text_width(s, scale)) / 2;

	for (; *s; s++, x += 6 * scale) {
		const uint8_t *rows = NULL;

		for (size_t i = 0; i < sizeof(font) / sizeof(font[0]); i++)
			if (font[i].c == *s)
				rows = font[i].rows;
		if (!rows)
			continue;
		for (int r = 0; r < 7; r++)
			for (int c = 0; c < 5; c++)
				if (rows[r] & (0x10 >> c))
					fill(x + c * scale, y + r * scale, scale, scale, color);
	}
}

struct times {
	double uboot;   /* U-Boot's start_kernel stamp */
	double init;    /* when this started, right after init did */
	double picture; /* both panels lit, or -1 */
	double ssh;     /* dropbear running, or -1 */
};

static void seconds(char *out, size_t size, const char *label, double t)
{
	if (t < 0)
		snprintf(out, size, "%s ...", label);
	else
		snprintf(out, size, "%s %.2f s", label, t);
}

static void render(const struct times *t, int clear)
{
	char line[128], a[48], b[48];

	if (clear)
		fill(0, 0, width, height, BACKGROUND);
	text(240, 18, LOGO, "xylem");

	seconds(a, sizeof(a), "PICTURE", t->picture);
	seconds(b, sizeof(b), "SSH UP", t->ssh);
	snprintf(line, sizeof(line), "%s     %s", a, b);
	text(520, 4, TEXT, line);

	if (t->uboot > 0)
		snprintf(line, sizeof(line), "U-BOOT %.2f s   KERNEL %.2f s   INIT %.2f s",
			 t->uboot, t->init - t->uboot,
			 t->picture > 0 ? t->picture - t->init : 0);
	else
		snprintf(line, sizeof(line), "KERNEL AND U-BOOT %.2f s", t->init);
	text(590, 3, TEXT, line);

	text(650, 2, DIM, "SECONDS FROM U-BOOT START");
}

/*
 * XYLEM_SPLASH_TURN: the picture's columns LEFT..RIGHT and rows TOP..BOTTOM
 * into the portrait panel, a row at a time from ordinary memory. The panel's
 * row r is the picture's column width-1-r, read top to bottom, so the
 * picture's top edge runs along the panel's left.
 */
static void copy_turned(uint8_t *fb, int stride, int left, int right, int top, int bottom)
{
	static uint32_t *seg;

	if (!seg && !(seg = malloc((size_t)height * 4)))
		return;
	for (int col = left; col <= right; col++) {
		for (int row = top; row <= bottom; row++)
			seg[row - top] = image[(size_t)row * width + col];
		memcpy(fb + (size_t)(width - 1 - col) * stride + (size_t)top * 4, seg,
		       (size_t)(bottom - top + 1) * 4);
	}
}

/*
 * Updates: drawn into ordinary memory and copied to the framebuffer in one
 * go, so the readout doesn't flicker as it changes.
 */
static void show(const struct times *t, uint8_t *fb, int stride)
{
	if (!image && !(image = malloc((size_t)width * height * 4)))
		return;
	canvas = image;
	canvas_stride = width;
	render(t, 1);
	if (turned) {
		copy_turned(fb, stride, 0, width - 1, 0, height - 1);
		return;
	}
	for (int row = 0; row < height; row++)
		memcpy(fb + (size_t)row * stride, image + (size_t)row * width, (size_t)width * 4);
}

/*
 * The first picture. The kernel hands over the framebuffer zeroed, black, and
 * the background is black, so only the rows with text change: drawn into
 * ordinary memory (zeroed by the kernel too, and only the pages touched get
 * faulted in), then copied into the framebuffer, just the rows with text and
 * just the columns it spans. The framebuffer is uncached, so 45,000
 * single-pixel writes into it took 5.5 ms, and copying whole rows from the
 * logo to the last line (1.7 MB) took as long. (Drawing the whole frame into
 * memory and copying all of it, as updates do, cost about 6 ms more.)
 */
static void show_first(const struct times *t, uint8_t *fb, int stride)
{
	if (BACKGROUND != 0 || !(image = calloc((size_t)width * height, 4))) {
		show(t, fb, stride);
		return;
	}
	canvas = image;
	canvas_stride = width;
	render(t, 0);
	if (turned) {
		int top = -1, bottom = -1;

		for (int row = 0; row < height && row < MAX_ROWS; row++)
			if (row_drawn[row]) {
				if (top < 0)
					top = row;
				bottom = row;
			}
		if (top >= 0 && drawn_right >= drawn_left)
			copy_turned(fb, stride, drawn_left, drawn_right, top, bottom);
		return;
	}
	for (int row = 0; row < height && row < MAX_ROWS; row++)
		if (row_drawn[row] && drawn_right >= drawn_left)
			memcpy(fb + (size_t)row * stride + (size_t)drawn_left * 4,
			       image + (size_t)row * width + drawn_left,
			       (size_t)(drawn_right - drawn_left + 1) * 4);
}

/* The kernel log time of "xylem: panels on", or -1 if it isn't there yet */
static double panels_on(int kmsg)
{
	char record[1024];
	ssize_t n;

	while ((n = read(kmsg, record, sizeof(record) - 1)) > 0) {
		unsigned long long usec;

		record[n] = 0;
		if (strstr(record, "xylem: panels on") &&
		    sscanf(record, "%*u,%*u,%llu", &usec) == 1)
			return usec / 1e6;
	}
	return -1;
}

/*
 * Started by the kernel as init (init=/usr/bin/xylem-splash on the command
 * line), this is PID 1: once the picture is up it hands over to the real
 * init, busybox, in this same process, whatever happened to the picture. A
 * PID 1 that exits panics the kernel.
 */
static int pid1;
static char **init_argv;

/*
 * The top LED: U-Boot lit it amber (red and green) at power-on, and the
 * kernel kept it so. Red off now that the picture is up: green, running.
 * Through /sys, so once init has mounted it; 1 when done.
 */
static int led_running(void)
{
	int fd = open("/sys/class/leds/red:status/brightness", O_WRONLY);
	int ok;

	if (fd < 0)
		return 0;
	ok = write(fd, "0", 1) == 1;
	close(fd);
	return ok;
}

static int done(int status)
{
	if (pid1) {
		init_argv[0] = "/sbin/init";
		execv("/sbin/init", init_argv);
		execl("/bin/sh", "sh", (char *)NULL);
	}
	return status;
}

/*
 * XYLEM_SPLASH_TURN=1 in the board file (/etc/xylem/board), read as the
 * shell reads it with `.`: the last setting counts, and 1, "1" and '1' are
 * the same, with or without a newline or blanks after.
 */
static int board_turns(void)
{
	static const char key[] = "XYLEM_SPLASH_TURN=";
	char line[128];
	FILE *f = fopen("/etc/xylem/board", "r");
	int yes = 0;

	if (!f)
		return 0;
	while (fgets(line, sizeof(line), f)) {
		char *v = line, *end;

		while (*v == ' ' || *v == '\t')
			v++;
		if (strncmp(v, key, sizeof(key) - 1) != 0)
			continue;
		v += sizeof(key) - 1;
		end = v + strlen(v);
		while (end > v && (end[-1] == '\n' || end[-1] == '\r' ||
				   end[-1] == ' ' || end[-1] == '\t'))
			*--end = '\0';
		if (end - v >= 2 && (*v == '"' || *v == '\'') && end[-1] == *v) {
			v++;
			*--end = '\0';
		}
		yes = strcmp(v, "1") == 0;
	}
	fclose(f);
	return yes;
}

int main(int argc, char **argv)
{
	struct times t = { .uboot = -1, .init = counter_s(), .picture = -1, .ssh = -1 };
	double offset = counter_s() - kernel_s();   /* kernel log time -> counter */
	struct fb_var_screeninfo var;
	struct fb_fix_screeninfo fix;
	double drawn;
	uint8_t *fb;
	int fd, kmsg, led_done = 0;

	(void)argc;
	pid1 = getpid() == 1;
	init_argv = argv;

	fd = open("/dev/fb0", O_RDWR);
	if (fd < 0 || ioctl(fd, FBIOGET_VSCREENINFO, &var) || ioctl(fd, FBIOGET_FSCREENINFO, &fix) ||
	    var.bits_per_pixel != 32)
		return done(1);
	turned = var.xres < var.yres && board_turns();
	width = turned ? var.yres : var.xres;
	height = turned ? var.xres : var.yres;
	fb = mmap(NULL, fix.smem_len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	if (fb == MAP_FAILED)
		return done(1);

	show_first(&t, fb, fix.line_length);
	drawn = counter_s();

	/* init carries on; the rest waits for the boot in the background */
	if (fork() != 0)
		return done(0);
	setsid();

	kmsg = open("/dev/kmsg", O_RDONLY | O_NONBLOCK);
	for (double deadline = counter_s() + 15; counter_s() < deadline;) {
		int changed = 0;

		if (!led_done)
			led_done = led_running();
		if (t.uboot < 0 && (t.uboot = start_kernel_s()) >= 0)
			changed = 1;
		if (t.picture < 0 && kmsg >= 0) {
			double on = panels_on(kmsg);

			if (on >= 0) {
				t.picture = on + offset > drawn ? on + offset : drawn;
				changed = 1;
			}
		}
		if (t.ssh < 0 && access("/var/run/dropbear.pid", F_OK) == 0) {
			t.ssh = counter_s();
			changed = 1;
		}
		if (changed)
			show(&t, fb, fix.line_length);
		if (t.uboot >= 0 && t.picture >= 0 && t.ssh >= 0)
			break;
		usleep(5000);
	}

	/* For the record: the same numbers in the kernel log */
	int log = open("/dev/kmsg", O_WRONLY);
	if (log >= 0) {
		dprintf(log, "xylem-splash: from U-Boot start: kernel %.3f s, init %.3f s, picture %.3f s, ssh %.3f s\n",
			t.uboot, t.init, t.picture, t.ssh);
		close(log);
	}
	return 0;
}
