/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * xylem-screen: a full screen of text on the panel, for the OS's own screens
 * when nothing else draws (USB storage mode).
 *
 *   xylem-screen [-f FOOTER] [-p PERCENT] TITLE [LINE]...
 *
 * Clears the screen to black, then draws TITLE large in the boot screen's
 * green, each LINE below it in its light grey, with -p a bar that far along
 * below them (an installer's progress), and FOOTER small and dim at
 * the bottom. Every line is centred and wrapped at spaces to fit; an empty
 * LINE leaves a gap. The picture stays after this exits, until something
 * else draws.
 *
 * Draws into /dev/fb0, as xylem's boot screen (xylem-splash) does, while no
 * compositor runs. On a portrait panel (the MLP1's 720x960) the picture is
 * turned a quarter turn, so it reads the right way up in the landscape the
 * unit is held in (the boot screen's isn't); a landscape one (the RG DS
 * Plus's) is drawn as it is. The whole frame is drawn in memory and copied
 * in one go.
 *
 * The boot screen's background half (xylem-splash's fork, not init) redraws
 * its whole frame while its readout changes, for up to 15 s, and all 15 on a
 * release card, whose SSH is off so the readout never sees it come up. So
 * first this ends it (end_splash) and draws at once, rather than each caller
 * waiting it out: the installer's screen came up 15 s into the boot
 *. The readout's line in the kernel log is lost on such
 * a boot; the screen covers the readout anyway.
 *
 * The glyphs are xylem-splash's 5x7 capitals, digits and punctuation, with
 * lowercase letters, two rows of descenders and more punctuation added here.
 * Characters it has no glyph for are left blank.
 */
#include <dirent.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#define BACKGROUND 0x000000
#define TITLE      0x7fd18b	/* xylem-splash's LOGO */
#define TEXT       0xb8c4bc
#define DIM        0x5f6b64

/*
 * Nine rows of five bits each, the leftmost column in the top bit: rows 0 to
 * 6 are the capitals' height, 7 and 8 the descenders (g j p q y ,).
 */
static const struct {
	char c;
	uint8_t rows[9];
} font[] = {
	{' ', {0, 0, 0, 0, 0, 0, 0}},
	{'.', {0, 0, 0, 0, 0, 0x0c, 0x0c}},
	{',', {0, 0, 0, 0, 0, 0, 0x0c, 0x04, 0x08}},
	{':', {0, 0x0c, 0x0c, 0, 0x0c, 0x0c, 0}},
	{'-', {0, 0, 0, 0x1f, 0, 0, 0}},
	{'\'', {0x04, 0x04, 0x04, 0, 0, 0, 0}},
	{'"', {0x0a, 0x0a, 0, 0, 0, 0, 0}},
	{'?', {0x0e, 0x11, 0x01, 0x02, 0x04, 0, 0x04}},
	{'!', {0x04, 0x04, 0x04, 0x04, 0x04, 0, 0x04}},
	{'(', {0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02}},
	{')', {0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08}},
	{'/', {0, 0x01, 0x02, 0x04, 0x08, 0x10, 0}},
	{'%', {0x18, 0x19, 0x02, 0x04, 0x08, 0x13, 0x03}},
	{'+', {0, 0x04, 0x04, 0x1f, 0x04, 0x04, 0}},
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
	{'a', {0, 0, 0x0e, 0x01, 0x0f, 0x11, 0x0f}},
	{'b', {0x10, 0x10, 0x16, 0x19, 0x11, 0x11, 0x1e}},
	{'c', {0, 0, 0x0e, 0x10, 0x10, 0x11, 0x0e}},
	{'d', {0x01, 0x01, 0x0d, 0x13, 0x11, 0x11, 0x0f}},
	{'e', {0, 0, 0x0e, 0x11, 0x1f, 0x10, 0x0e}},
	{'f', {0x06, 0x09, 0x08, 0x1c, 0x08, 0x08, 0x08}},
	{'g', {0, 0, 0x0f, 0x11, 0x11, 0x11, 0x0f, 0x01, 0x0e}},
	{'h', {0x10, 0x10, 0x16, 0x19, 0x11, 0x11, 0x11}},
	{'i', {0x04, 0, 0x0c, 0x04, 0x04, 0x04, 0x0e}},
	{'j', {0x02, 0, 0x06, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0c}},
	{'k', {0x10, 0x10, 0x12, 0x14, 0x18, 0x14, 0x12}},
	{'l', {0x0c, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0e}},
	{'m', {0, 0, 0x1a, 0x15, 0x15, 0x11, 0x11}},
	{'n', {0, 0, 0x16, 0x19, 0x11, 0x11, 0x11}},
	{'o', {0, 0, 0x0e, 0x11, 0x11, 0x11, 0x0e}},
	{'p', {0, 0, 0x1e, 0x11, 0x11, 0x11, 0x1e, 0x10, 0x10}},
	{'q', {0, 0, 0x0f, 0x11, 0x11, 0x11, 0x0f, 0x01, 0x01}},
	{'r', {0, 0, 0x16, 0x19, 0x10, 0x10, 0x10}},
	{'s', {0, 0, 0x0f, 0x10, 0x0e, 0x01, 0x1e}},
	{'t', {0x08, 0x08, 0x1c, 0x08, 0x08, 0x09, 0x06}},
	{'u', {0, 0, 0x11, 0x11, 0x11, 0x13, 0x0d}},
	{'v', {0, 0, 0x11, 0x11, 0x11, 0x0a, 0x04}},
	{'w', {0, 0, 0x11, 0x11, 0x15, 0x15, 0x0a}},
	{'x', {0, 0, 0x11, 0x0a, 0x04, 0x0a, 0x11}},
	{'y', {0, 0, 0x11, 0x11, 0x11, 0x11, 0x0f, 0x01, 0x0e}},
	{'z', {0, 0, 0x1f, 0x02, 0x04, 0x08, 0x1f}},
};

/* A glyph is 6 columns with its gap, a line 11 rows with its gap */
#define ADVANCE 6
#define LINE    11
#define MARGIN  40

/* The picture as it is seen, landscape on both boards */
static uint32_t *canvas;
static int width, height;

static const uint8_t *glyph(char c)
{
	for (size_t i = 0; i < sizeof(font) / sizeof(font[0]); i++)
		if (font[i].c == c)
			return font[i].rows;
	return NULL;
}

static void fill(int x, int y, int w, int h, uint32_t color)
{
	for (int row = y < 0 ? 0 : y; row < y + h && row < height; row++)
		for (int col = x < 0 ? 0 : x; col < x + w && col < width; col++)
			canvas[row * width + col] = color;
}

/* n characters of s, centred across the screen, their top at y */
static void text(const char *s, int n, int y, int scale, uint32_t color)
{
	int x = (width - (n * ADVANCE - 1) * scale) / 2;

	for (int i = 0; i < n; i++, x += ADVANCE * scale) {
		const uint8_t *rows = glyph(s[i]);

		if (!rows)
			continue;
		for (int r = 0; r < 9; r++)
			for (int c = 0; c < 5; c++)
				if (rows[r] & (0x10 >> c))
					fill(x + c * scale, y + r * scale, scale, scale, color);
	}
}

/*
 * One paragraph, wrapped at spaces to the screen's width less the margins
 * (a word longer than a line is cut). Draws when draw is set; returns the
 * height it takes either way.
 */
static int paragraph(const char *s, int y, int scale, uint32_t color, int draw)
{
	int fit = ((width - 2 * MARGIN) / scale + 1) / ADVANCE, top = y;

	if (!*s)
		return LINE * scale / 2;
	while (*s) {
		int n = strlen(s), end = n;

		while (*s == ' ')
			s++, n--;
		if (n > fit) {
			for (end = fit; end > 0 && s[end] != ' '; end--)
				;
			if (end == 0)
				end = fit;
		} else {
			end = n;
		}
		while (end > 0 && s[end - 1] == ' ')
			end--;
		if (draw)
			text(s, end, y, scale, color);
		y += LINE * scale;
		s += end;
	}
	return y - top;
}

/* The boot screen's background half, if it still runs: ended, and waited for
 * up to half a second so it doesn't draw over this. Never pid 1, which was
 * xylem-splash until it became init. */
static void end_splash(void)
{
	DIR *proc = opendir("/proc");
	struct dirent *e;
	pid_t found[8];
	int n = 0;

	if (!proc)
		return;
	while ((e = readdir(proc)) && n < 8) {
		char path[64], comm[32] = "";
		pid_t pid = (pid_t)atoi(e->d_name);
		FILE *f;

		if (pid <= 1 || pid == getpid())
			continue;
		snprintf(path, sizeof(path), "/proc/%d/comm", (int)pid);
		if (!(f = fopen(path, "r")))
			continue;
		if (fgets(comm, sizeof(comm), f) && strcmp(comm, "xylem-splash\n") == 0 &&
		    kill(pid, SIGTERM) == 0)
			found[n++] = pid;
		fclose(f);
	}
	closedir(proc);
	for (int wait = 0; n && wait < 50; wait++) {
		int left = 0;

		for (int i = 0; i < n; i++)
			left += kill(found[i], 0) == 0;
		if (!left)
			break;
		usleep(10000);
	}
}

int main(int argc, char **argv)
{
	const char *footer = NULL;
	int percent = -1, bar_w, bar_h = 24;
	struct fb_var_screeninfo var;
	struct fb_fix_screeninfo fix;
	int fd, turned, title_scale = 6, body_scale = 4, foot_scale = 3;
	int opt, block, y;
	uint8_t *fb;

	while ((opt = getopt(argc, argv, "f:p:")) != -1) {
		if (opt == 'f')
			footer = optarg;
		else if (opt == 'p')
			percent = atoi(optarg) < 0 ? 0 : atoi(optarg) > 100 ? 100 : atoi(optarg);
		else
			goto usage;
	}
	if (optind >= argc)
		goto usage;

	end_splash();
	fd = open("/dev/fb0", O_RDWR | O_CLOEXEC);
	if (fd < 0 || ioctl(fd, FBIOGET_VSCREENINFO, &var) || ioctl(fd, FBIOGET_FSCREENINFO, &fix) ||
	    var.bits_per_pixel != 32) {
		fputs("xylem-screen: no 32-bit /dev/fb0\n", stderr);
		return 1;
	}
	turned = var.xres < var.yres;
	width = turned ? var.yres : var.xres;
	height = turned ? var.xres : var.yres;
	canvas = malloc((size_t)width * height * 4);
	fb = mmap(NULL, fix.smem_len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	if (!canvas || fb == MAP_FAILED) {
		fputs("xylem-screen: out of memory\n", stderr);
		return 1;
	}
	fill(0, 0, width, height, BACKGROUND);

	/* Title and lines as one block, centred in what the footer leaves */
	block = paragraph(argv[optind], 0, title_scale, TITLE, 0) + LINE * body_scale;
	for (int i = optind + 1; i < argc; i++)
		block += paragraph(argv[i], 0, body_scale, TEXT, 0);
	if (percent >= 0)
		block += LINE * body_scale + bar_h;
	y = (height - (footer ? 2 * LINE * foot_scale : 0) - block) / 2;
	if (y < MARGIN)
		y = MARGIN;
	y += paragraph(argv[optind], y, title_scale, TITLE, 1) + LINE * body_scale;
	for (int i = optind + 1; i < argc; i++)
		y += paragraph(argv[i], y, body_scale, TEXT, 1);
	if (percent >= 0) {
		/* A frame in the footer's grey, filled in the title's green */
		bar_w = width * 3 / 5;
		y += LINE * body_scale;
		fill((width - bar_w) / 2, y, bar_w, bar_h, DIM);
		fill((width - bar_w) / 2 + 3, y + 3, bar_w - 6, bar_h - 6, BACKGROUND);
		fill((width - bar_w) / 2 + 6, y + 6, (bar_w - 12) * percent / 100, bar_h - 12, TITLE);
	}
	if (footer)
		paragraph(footer, height - MARGIN - LINE * foot_scale, foot_scale, DIM, 1);

	/*
	 * Into the framebuffer a row at a time. Turned: the panel's row r is
	 * the picture's column width-1-r, read top to bottom, so the picture's
	 * top edge is along the panel's left (the MLP1 held with its top to the
	 * left of the portrait panel).
	 */
	uint32_t *row = malloc((size_t)var.xres * 4);

	if (!row)
		return 1;
	for (unsigned r = 0; r < var.yres; r++) {
		if (turned)
			for (unsigned c = 0; c < var.xres; c++)
				row[c] = canvas[c * width + (width - 1 - r)];
		else
			memcpy(row, canvas + (size_t)r * width, (size_t)width * 4);
		memcpy(fb + (size_t)r * fix.line_length, row, (size_t)var.xres * 4);
	}
	return 0;

usage:
	fputs("usage: xylem-screen [-f FOOTER] [-p PERCENT] TITLE [LINE]...\n", stderr);
	return 2;
}
