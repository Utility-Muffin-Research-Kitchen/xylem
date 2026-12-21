/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * xylem-outputs.so: a Weston module (weston.ini, [core] modules=) that sets
 * the panel's colour temperature for `xylem-display temperature`, live, with
 * no restart of Weston and nothing asked of its clients.
 *
 * The temperature is a whole number of kelvin, one line, in
 * /run/xylem/display/temperature (this boot's choice, which xylem-display
 * writes) or, before that file exists, /data/xylem/display/temperature (the
 * choice kept across boots). 6500, no file, or anything else: no correction.
 * It is read when Weston starts and again each time xylem-display writes the
 * first file (inotify on /run/xylem/display).
 *
 * The correction is stock Leaf's: the white of a black body at that
 * temperature (Tanner Helland's fit) as three gains, each channel a straight
 * ramp times its gain, put in the CRTC's gamma table through Weston's own
 * output hook (weston_output.set_gamma). Weston is the DRM master, so only
 * it can write the table; once the hook has been used, its atomic commits
 * leave the table as it is, through mode sets and sleep. The RK356x's VOP2
 * takes a gamma table on one CRTC at a time, so only the panel the OS draws
 * on is corrected: XYLEM_TOP_CONNECTOR in /etc/xylem/board. kmsgrab reads the
 * framebuffer, which is before the table: screenshots stay uncorrected.
 *
 * Neutral when Weston starts: nothing is written, and Weston's first commit
 * clears any table left from before. Back to neutral while Weston runs: a
 * straight ramp, which shows the same (the hook can't remove the table; the
 * next start does). After every change the value now on the panel goes in
 * /run/xylem/display/temperature-applied, which xylem-display waits for.
 *
 * Each change of a table already in use shows one uncorrected frame: the
 * VOP2 has to turn the table off to rewrite it.
 */
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/stat.h>
#include <unistd.h>

#include <libweston/libweston.h>
#include <wayland-server-core.h>

#define RUN_DIR "/run/xylem/display"
#define RUN_TEMPERATURE RUN_DIR "/temperature"
#define RUN_APPLIED RUN_DIR "/temperature-applied"
#define DATA_TEMPERATURE "/data/xylem/display/temperature"
#define BOARD_FILE "/etc/xylem/board"

#define NEUTRAL_K 6500
#define MIN_K 4000
#define MAX_K 10000

struct xylem_outputs {
	struct weston_compositor *compositor;
	char panel[32];		/* XYLEM_TOP_CONNECTOR: the head to correct */
	int kelvin;		/* the temperature asked for */
	int applied;		/* what the panel's table holds; 0: nothing written */
	int inotify_fd;
	struct wl_event_source *inotify_source;
	struct wl_listener output_created;
	struct wl_listener destroy;
};

WL_EXPORT int
wet_module_init(struct weston_compositor *compositor, int *argc, char *argv[]);

/* A temperature from a file of one line; 0 when there is none to read */
static int
read_kelvin(const char *path)
{
	char buf[16];
	ssize_t n;
	long k;
	char *end;
	int fd;

	fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return 0;
	n = read(fd, buf, sizeof(buf) - 1);
	close(fd);
	if (n <= 0)
		return 0;
	buf[n] = '\0';
	k = strtol(buf, &end, 10);
	if (end == buf || (*end != '\0' && *end != '\n'))
		return 0;
	if (k < MIN_K || k > MAX_K)
		return NEUTRAL_K;
	return (int)k;
}

/* This boot's choice, else the one kept on /data, else neutral */
static int
wanted_kelvin(void)
{
	int k = read_kelvin(RUN_TEMPERATURE);

	if (!k)
		k = read_kelvin(DATA_TEMPERATURE);
	return k ? k : NEUTRAL_K;
}

/* XYLEM_TOP_CONNECTOR's value from the board file, quotes taken off */
static void
read_panel(char *out, size_t size)
{
	static const char key[] = "XYLEM_TOP_CONNECTOR=";
	char line[128];
	FILE *f;

	out[0] = '\0';
	f = fopen(BOARD_FILE, "re");
	if (!f)
		return;
	while (fgets(line, sizeof(line), f)) {
		char *v, *e;

		if (strncmp(line, key, sizeof(key) - 1) != 0)
			continue;
		v = line + sizeof(key) - 1;
		v[strcspn(v, "\r\n")] = '\0';
		if (*v == '"') {
			v++;
			e = strchr(v, '"');
			if (e)
				*e = '\0';
		}
		if (strlen(v) < size)
			memcpy(out, v, strlen(v) + 1);
		break;
	}
	fclose(f);
}

/* Stock Leaf's kelvin-to-RGB (Tanner Helland's fit), each 0 to 1 */
static void
kelvin_gains(int kelvin, double *r, double *g, double *b)
{
	double t = kelvin / 100.0;
	double red, grn, blu;

	if (t <= 66.0) {
		red = 255.0;
		grn = 99.4708025861 * log(t) - 161.1195681661;
	} else {
		red = 329.698727446 * pow(t - 60.0, -0.1332047592);
		grn = 288.1221695283 * pow(t - 60.0, -0.0755148492);
	}
	if (t >= 66.0)
		blu = 255.0;
	else if (t <= 19.0)
		blu = 0.0;
	else
		blu = 138.5177312231 * log(t - 10.0) - 305.0447927307;

	*r = (red < 0 ? 0 : red > 255 ? 255 : red) / 255.0;
	*g = (grn < 0 ? 0 : grn > 255 ? 255 : grn) / 255.0;
	*b = (blu < 0 ? 0 : blu > 255 ? 255 : blu) / 255.0;
}

static uint16_t
ramp(uint32_t i, uint32_t n, double gain)
{
	double v = (double)i / (double)(n - 1) * gain;

	if (v < 0)
		v = 0;
	if (v > 1)
		v = 1;
	return (uint16_t)lround(v * 65535.0);
}

static bool
output_is(struct weston_output *output, const char *name)
{
	struct weston_head *head = NULL;

	while ((head = weston_output_iterate_heads(output, head)))
		if (strcmp(weston_head_get_name(head), name) == 0)
			return true;
	return false;
}

static struct weston_output *
find_panel(struct xylem_outputs *xo)
{
	struct weston_output *output;

	if (!xo->panel[0])
		return NULL;
	wl_list_for_each(output, &xo->compositor->output_list, link)
		if (output_is(output, xo->panel))
			return output;
	return NULL;
}

/* Tell xylem-display what the panel shows now */
static void
write_applied(int kelvin)
{
	char buf[16];
	int fd, len;

	len = snprintf(buf, sizeof(buf), "%d\n", kelvin);
	fd = open(RUN_APPLIED ".new", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd < 0)
		return;
	if (write(fd, buf, len) != len) {
		close(fd);
		unlink(RUN_APPLIED ".new");
		return;
	}
	close(fd);
	rename(RUN_APPLIED ".new", RUN_APPLIED);
}

/* Put xo->kelvin in the panel's table, unless the table already holds it,
 * or holds nothing and neutral is asked for */
static void
apply(struct xylem_outputs *xo, struct weston_output *output)
{
	double rg = 1.0, gg = 1.0, bg = 1.0;
	uint16_t *lut;
	uint32_t n, i;

	if (xo->kelvin == xo->applied ||
	    (xo->kelvin == NEUTRAL_K && xo->applied == 0))
		return;
	if (!output->set_gamma || output->gamma_size < 2) {
		weston_log("xylem-outputs: %s has no gamma table\n", output->name);
		return;
	}

	n = output->gamma_size;
	lut = calloc(3 * (size_t)n, sizeof(*lut));
	if (!lut)
		return;
	if (xo->kelvin != NEUTRAL_K)
		kelvin_gains(xo->kelvin, &rg, &gg, &bg);
	for (i = 0; i < n; i++) {
		lut[i] = ramp(i, n, rg);
		lut[n + i] = ramp(i, n, gg);
		lut[2 * n + i] = ramp(i, n, bg);
	}
	output->set_gamma(output, (uint16_t)n, lut, lut + n, lut + 2 * n);
	free(lut);

	xo->applied = xo->kelvin;
	weston_log("xylem-outputs: %s at %d K (gains %.3f %.3f %.3f)\n",
		   output->name, xo->kelvin, rg, gg, bg);
}

/* Apply what is asked for, and say what the panel shows */
static void
update(struct xylem_outputs *xo)
{
	struct weston_output *panel;

	xo->kelvin = wanted_kelvin();
	panel = find_panel(xo);
	if (panel)
		apply(xo, panel);
	write_applied(xo->applied ? xo->applied : NEUTRAL_K);
}

static int
on_inotify(int fd, uint32_t mask, void *data)
{
	struct xylem_outputs *xo = data;
	char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
	bool changed = false;
	ssize_t n;

	(void)mask;
	while ((n = read(fd, buf, sizeof(buf))) > 0) {
		char *p = buf;

		while (p < buf + n) {
			struct inotify_event *ev = (struct inotify_event *)p;

			if (ev->len && strcmp(ev->name, "temperature") == 0)
				changed = true;
			p += sizeof(*ev) + ev->len;
		}
	}
	if (changed)
		update(xo);
	return 0;
}

/* A panel output made after this module loaded (at start Weston has made
 * its outputs already) */
static void
on_output_created(struct wl_listener *listener, void *data)
{
	struct xylem_outputs *xo =
		wl_container_of(listener, xo, output_created);
	struct weston_output *output = data;

	if (!output_is(output, xo->panel))
		return;
	/* A new CRTC state: Weston's first commit on it clears the table */
	xo->applied = 0;
	apply(xo, output);
}

static void
on_destroy(struct wl_listener *listener, void *data)
{
	struct xylem_outputs *xo = wl_container_of(listener, xo, destroy);

	(void)data;
	wl_list_remove(&xo->destroy.link);
	wl_list_remove(&xo->output_created.link);
	if (xo->inotify_source)
		wl_event_source_remove(xo->inotify_source);
	if (xo->inotify_fd >= 0)
		close(xo->inotify_fd);
	free(xo);
}

WL_EXPORT int
wet_module_init(struct weston_compositor *compositor, int *argc, char *argv[])
{
	struct xylem_outputs *xo;
	struct weston_output *panel;
	struct wl_event_loop *loop;

	(void)argc;
	(void)argv;

	xo = calloc(1, sizeof(*xo));
	if (!xo)
		return -1;
	xo->compositor = compositor;
	xo->inotify_fd = -1;
	read_panel(xo->panel, sizeof(xo->panel));
	if (!xo->panel[0])
		weston_log("xylem-outputs: no XYLEM_TOP_CONNECTOR in %s\n", BOARD_FILE);

	/* Watch for xylem-display's writes before reading, so none is missed */
	if (mkdir(RUN_DIR, 0755) != 0 && errno != EEXIST)
		weston_log("xylem-outputs: %s: %s\n", RUN_DIR, strerror(errno));
	xo->inotify_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
	if (xo->inotify_fd >= 0 &&
	    inotify_add_watch(xo->inotify_fd, RUN_DIR, IN_CLOSE_WRITE | IN_MOVED_TO) >= 0) {
		loop = wl_display_get_event_loop(compositor->wl_display);
		xo->inotify_source = wl_event_loop_add_fd(loop, xo->inotify_fd,
							  WL_EVENT_READABLE,
							  on_inotify, xo);
	}
	if (!xo->inotify_source)
		weston_log("xylem-outputs: can't watch %s: changes need a restart\n",
			   RUN_DIR);

	xo->output_created.notify = on_output_created;
	wl_signal_add(&compositor->output_created_signal, &xo->output_created);
	xo->destroy.notify = on_destroy;
	wl_signal_add(&compositor->destroy_signal, &xo->destroy);

	/* Weston's outputs are made before its modules load; its first commit
	 * comes later, so a table written now is on the first frame */
	xo->kelvin = wanted_kelvin();
	if (xo->kelvin == NEUTRAL_K) {
		unlink(RUN_APPLIED);
		return 0;
	}
	panel = find_panel(xo);
	if (panel)
		apply(xo, panel);
	write_applied(xo->applied ? xo->applied : NEUTRAL_K);
	return 0;
}
