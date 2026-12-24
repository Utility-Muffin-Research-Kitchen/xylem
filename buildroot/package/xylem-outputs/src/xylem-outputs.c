/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * xylem-outputs.so: a Weston module (weston.ini, [core] modules=) that sets
 * the panel's colour temperature for `xylem-display temperature` and shows the
 * panel's picture on a TV for `xylem-display hdmi`, live, with no restart of
 * Weston and nothing asked of its clients.
 *
 * The colour temperature. It is a whole number of kelvin, one line, in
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
 *
 * The TV. The choice is one word, off, tv (the TV alone, the panel dark) or
 * both, in /run/xylem/display/hdmi or before that file exists
 * /data/xylem/display/hdmi; no file, or anything else: tv. Only on a board
 * whose /etc/xylem/board names an HDMI connector (XYLEM_HDMI_CONNECTOR).
 *
 * The connector's status file in /sys is the switch. The kernel's command line
 * has it off, so a TV costs a boot nothing; for tv or both this writes
 * "detect" once Weston has drawn its first frame, and "off" for off. Weston's
 * front end does the rest: it makes the TV's output from weston.ini's [output]
 * when a TV is there, and takes it down when it goes. This module never makes
 * an output: the front end asserts that each one that goes was its own. A TV
 * noticed before its EDID can be read (a plug that goes in slowly) gets no
 * output, and the kernel says nothing more, so this asks again a few times.
 *
 * The front end puts the TV to the right of the panel, where it shows nothing.
 * This moves it over the panel, centred, so each window is drawn on both, 1:1
 * and with black around it on the TV. No window hears of any of this: none is
 * resized or moved, and the TV's wl_output is never announced (a program that
 * isn't reading its events while a TV comes and goes, such as Leaf's in-game
 * menu waiting to be opened, would later ask for an output Weston has already
 * forgotten, a protocol error that ends it). For tv the panel is then powered
 * off, and on again when the TV goes. kiosk-shell's home-output
 * (patches/weston/0003) keeps the windows living on the panel's output.
 *
 * What it took goes in /run/xylem/display/hdmi-applied (the choice) and
 * hdmi-active (off, or "tv 1280x720@60"). When that changes the TV's sound has
 * to follow, which is xylem-hdmi-audio's: started here, not waited for.
 *
 * The TV's picture off, for a frontend that turns its screen off: "off" in
 * /run/xylem/display/hdmi-picture, until "on" is. The TV gets no signal, and
 * no screen is turned on meanwhile: a TV that comes stays dark, and when one
 * goes (many do in standby) the panel stays as it was. With the panel off too,
 * Weston draws nothing and tells no program to go on, and they would stop
 * where they are, music included; this tells them, at the TV's pace. Not kept:
 * Weston starts with the picture on. What was taken goes in
 * hdmi-picture-applied.
 */
#define _GNU_SOURCE	/* POSIX_SPAWN_SETSID */

#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <math.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <libweston/libweston.h>
#include <wayland-server-core.h>

#define RUN_DIR "/run/xylem/display"
#define RUN_TEMPERATURE RUN_DIR "/temperature"
#define RUN_APPLIED RUN_DIR "/temperature-applied"
#define DATA_TEMPERATURE "/data/xylem/display/temperature"
#define RUN_HDMI RUN_DIR "/hdmi"
#define RUN_HDMI_APPLIED RUN_DIR "/hdmi-applied"
#define RUN_HDMI_ACTIVE RUN_DIR "/hdmi-active"
#define DATA_HDMI "/data/xylem/display/hdmi"
#define RUN_PICTURE RUN_DIR "/hdmi-picture"
#define RUN_PICTURE_APPLIED RUN_DIR "/hdmi-picture-applied"
#define BOARD_FILE "/etc/xylem/board"
#define HDMI_AUDIO "/usr/sbin/xylem-hdmi-audio"
#define HDMI_AUDIO_LOCK "/run/xylem/hdmi-audio.lock"

#define NEUTRAL_K 6500
#define MIN_K 4000
#define MAX_K 10000

/* How long before a refresh Weston starts drawing, with the panel and a TV both
 * on (its own default is 7 ms). See settle(). */
#define BOTH_REPAINT_MS 13

/* A TV with no EDID yet is asked again after 1, 2, 4, 8 and 16 s */
#define ASK_AGAIN_MS 1000
#define ASK_AGAIN_TIMES 5

enum hdmi_choice { HDMI_OFF, HDMI_TV, HDMI_BOTH };
static const char *const hdmi_names[] = { "off", "tv", "both" };

struct xylem_outputs {
	struct weston_compositor *compositor;
	char panel[32];		/* XYLEM_TOP_CONNECTOR: the head to correct */
	char hdmi[32];		/* XYLEM_HDMI_CONNECTOR, empty: no HDMI */
	enum hdmi_choice choice;
	bool drawn;		/* Weston has drawn: the connector may be used */
	const char *switched;	/* what the connector's status was last given */
	int32_t repaint_msec;	/* Weston's own, for one screen */
	struct wl_event_source *settle_source;
	struct wl_event_source *ask_source;
	int asked;		/* how often the TV was asked again */
	bool picture_off;	/* the TV's, for now: no screen is turned on */
	char active[64];	/* what hdmi-active says; empty: not told yet */
	struct wl_event_source *pace_source;
	int64_t pace_ns;	/* when programs are next told; 0: Weston does it */
	struct wl_listener heads_changed;
	struct weston_output *frame_output; /* panel_frame listens to it */
	struct wl_listener panel_frame;
	struct wl_listener output_destroyed;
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

/* The value of key ("NAME=") from the board file, quotes taken off */
static void
read_board(const char *key, char *out, size_t size)
{
	size_t len = strlen(key);
	char line[128];
	FILE *f;

	out[0] = '\0';
	f = fopen(BOARD_FILE, "re");
	if (!f)
		return;
	while (fgets(line, sizeof(line), f)) {
		char *v, *e;

		if (strncmp(line, key, len) != 0)
			continue;
		v = line + len;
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

/* The enabled output on a connector */
static struct weston_output *
find_output(struct xylem_outputs *xo, const char *name)
{
	struct weston_output *output;

	if (!name[0])
		return NULL;
	wl_list_for_each(output, &xo->compositor->output_list, link)
		if (output_is(output, name))
			return output;
	return NULL;
}

/* One line for xylem-display, whole or not at all */
static void
write_line(const char *path, const char *line)
{
	size_t len = strlen(line);
	char tmp[96];
	int fd;

	snprintf(tmp, sizeof(tmp), "%s.new", path);
	fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd < 0)
		return;
	if (write(fd, line, len) != (ssize_t)len) {
		close(fd);
		unlink(tmp);
		return;
	}
	close(fd);
	rename(tmp, path);
}

/* Tell xylem-display what the panel shows now */
static void
write_applied(int kelvin)
{
	char buf[16];

	snprintf(buf, sizeof(buf), "%d\n", kelvin);
	write_line(RUN_APPLIED, buf);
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
	panel = find_output(xo, xo->panel);
	/* A dark panel (the TV alone) gets it when it comes back on, and that is
	 * the answer: nothing shows the old one meanwhile */
	if (panel && panel->power_state == WESTON_OUTPUT_POWER_FORCED_OFF) {
		write_applied(xo->kelvin);
		return;
	}
	if (panel)
		apply(xo, panel);
	write_applied(xo->applied ? xo->applied : NEUTRAL_K);
}

/* This boot's choice for the TV, else the one kept on /data, else the TV alone */
static enum hdmi_choice
wanted_hdmi(void)
{
	static const char *const paths[] = { RUN_HDMI, DATA_HDMI };
	char buf[16];
	size_t i, c;

	for (i = 0; i < 2; i++) {
		ssize_t n;
		int fd = open(paths[i], O_RDONLY | O_CLOEXEC);

		if (fd < 0)
			continue;
		n = read(fd, buf, sizeof(buf) - 1);
		close(fd);
		if (n <= 0)
			continue;
		buf[n] = '\0';
		buf[strcspn(buf, "\n")] = '\0';
		for (c = 0; c < 3; c++)
			if (strcmp(buf, hdmi_names[c]) == 0)
				return c;
		return HDMI_TV;
	}
	return HDMI_TV;
}

/* Let the kernel look for a TV, or have it say there is none. Either way a
 * change reaches Weston as a hotplug. Only when the port goes on or off: the
 * kernel asks a TV for its EDID at each "detect", while Weston waits */
static void
switch_connector(struct xylem_outputs *xo, const char *word)
{
	char pattern[96];
	glob_t g;
	int fd;

	if (xo->switched && strcmp(xo->switched, word) == 0)
		return;
	xo->switched = word;
	snprintf(pattern, sizeof(pattern), "/sys/class/drm/card[0-9]-%s/status",
		 xo->hdmi);
	if (glob(pattern, 0, NULL, &g) != 0) {
		weston_log("xylem-outputs: no connector %s\n", xo->hdmi);
		return;
	}
	fd = open(g.gl_pathv[0], O_WRONLY | O_CLOEXEC);
	if (fd < 0 || write(fd, word, strlen(word)) < 0)
		weston_log("xylem-outputs: %s to %s: %s\n", word,
			   g.gl_pathv[0], strerror(errno));
	if (fd >= 0)
		close(fd);
	globfree(&g);
}

/* The TV is there, but Weston could make no output of it: no EDID, no modes */
static bool
tv_is_unread(struct xylem_outputs *xo)
{
	struct weston_head *head = NULL;

	while ((head = weston_compositor_iterate_heads(xo->compositor, head)))
		if (head->name && strcmp(head->name, xo->hdmi) == 0)
			return weston_head_is_connected(head) &&
			       !weston_head_is_enabled(head);
	return false;
}

/* The plug's first contact is what the kernel reports, once. When the EDID's
 * pins come later it was read in vain: have the kernel look anew. "off" first,
 * as "detect" alone tells Weston nothing while the TV stays connected */
static int
on_ask_again(void *data)
{
	struct xylem_outputs *xo = data;

	if (!xo->drawn || xo->choice == HDMI_OFF || !tv_is_unread(xo))
		return 0;
	xo->asked++;
	weston_log("xylem-outputs: %s has no EDID, asking again (%d of %d)\n",
		   xo->hdmi, xo->asked, ASK_AGAIN_TIMES);
	switch_connector(xo, "off");
	switch_connector(xo, "detect");
	/* Weston hears of a change only, so the next round is started here */
	if (xo->asked < ASK_AGAIN_TIMES)
		wl_event_source_timer_update(xo->ask_source,
					     ASK_AGAIN_MS << xo->asked);
	return 0;
}

/* After the front end, which listens first: it has made its output, or not */
static void
on_heads_changed(struct wl_listener *listener, void *data)
{
	struct xylem_outputs *xo = wl_container_of(listener, xo, heads_changed);
	bool unread = xo->choice != HDMI_OFF && tv_is_unread(xo);

	(void)data;
	xo->asked = 0;
	wl_event_source_timer_update(xo->ask_source, unread ? ASK_AGAIN_MS : 0);
}

/* Over the panel, centred: the front end put it to the panel's right */
static void
place_tv(struct xylem_outputs *xo, struct weston_output *tv)
{
	struct weston_output *panel = find_output(xo, xo->panel);
	struct weston_coord_global pos;

	if (!panel)
		return;
	/* Whole pixels, or the picture would be filtered */
	pos.c = weston_coord((int)panel->pos.c.x + (panel->width - tv->width) / 2,
			     (int)panel->pos.c.y + (panel->height - tv->height) / 2);
	/* weston_output_move, not weston_output_set_position: it also stops
	 * libweston from closing up the outputs when the TV's goes, which
	 * would move the panel */
	weston_output_move(tv, pos);
	weston_log("xylem-outputs: %s %dx%d at %d,%d over %s\n", tv->name,
		   tv->width, tv->height, (int)pos.c.x, (int)pos.c.y, panel->name);
}

static bool
is_off(struct weston_output *output)
{
	return output->power_state == WESTON_OUTPUT_POWER_FORCED_OFF;
}

/* A program that asked to be told when to draw its next frame: now */
static void
tell_surface(struct weston_surface *surface, uint32_t msec)
{
	struct weston_subsurface *sub;
	struct wl_resource *callback, *next;

	wl_resource_for_each_safe(callback, next, &surface->frame_callback_list) {
		wl_callback_send_done(callback, msec);
		wl_resource_destroy(callback);
	}
	wl_list_for_each(sub, &surface->subsurface_list, parent_link)
		if (sub->surface != surface)
			tell_surface(sub->surface, msec);
}

/* Those that would be seen, as Weston has it: a window behind another waits */
static void
tell_programs(struct weston_compositor *compositor, uint32_t msec)
{
	struct weston_layer *layer;
	struct weston_view *view;
	pixman_region32_t covered, seen;

	pixman_region32_init(&covered);
	pixman_region32_init(&seen);
	wl_list_for_each(layer, &compositor->layer_list, link) {
		wl_list_for_each(view, &layer->view_list.link, layer_link.link) {
			weston_view_update_transform(view);
			pixman_region32_subtract(&seen, &view->transform.boundingbox,
						 &covered);
			pixman_region32_union(&covered, &covered,
					      &view->transform.opaque);
			if (pixman_region32_not_empty(&seen))
				tell_surface(view->surface, msec);
		}
	}
	pixman_region32_fini(&seen);
	pixman_region32_fini(&covered);
}

/* Each window's output is chosen when an output's power changes, but only for
 * the windows Weston has drawn. Choose again, for one opened in the dark: it
 * would wait for a screen that is off */
static void
place_windows(struct weston_compositor *compositor)
{
	struct weston_layer *layer;
	struct weston_view *view;

	wl_list_for_each(layer, &compositor->layer_list, link) {
		wl_list_for_each(view, &layer->view_list.link, layer_link.link) {
			weston_view_geometry_dirty(view);
			weston_view_update_transform(view);
		}
	}
}

/* No screen is on: a frame's time went by */
static int
on_pace(void *data)
{
	struct xylem_outputs *xo = data;
	struct weston_output *output = find_output(xo, xo->hdmi);
	struct timespec ts;
	int64_t now, frame;

	if (!output)
		output = find_output(xo, xo->panel);
	if (!xo->pace_ns || !output)
		return 0;
	clock_gettime(xo->compositor->presentation_clock, &ts);
	now = ts.tv_sec * 1000000000LL + ts.tv_nsec;
	tell_programs(xo->compositor, (uint32_t)(now / 1000000));

	/* The timer counts whole milliseconds, a frame at 60 Hz takes 16.7:
	 * from when it was due, so that they average out */
	frame = 1000000000000LL / output->current_mode->refresh;
	xo->pace_ns += frame;
	if (xo->pace_ns <= now)
		xo->pace_ns = now + frame;
	wl_event_source_timer_update(xo->pace_source,
				     (int)((xo->pace_ns - now + 999999) / 1000000));
	return 0;
}

/* Tell the programs from here while no screen is on, and only then */
static void
keep_pace(struct xylem_outputs *xo, bool wanted)
{
	if (wanted == (xo->pace_ns != 0))
		return;
	xo->pace_ns = wanted ? 1 : 0;
	wl_event_source_timer_update(xo->pace_source, wanted ? 1 : 0);
}

/* The TV's sound follows. Not waited for: Weston's own SIGCHLD handler reaps
 * it, and Weston's signals are blocked, which a child would inherit */
static void
start_hdmi_audio(void)
{
	char *argv[] = { HDMI_AUDIO, NULL };
	char *envp[] = { "PATH=/usr/sbin:/usr/bin:/sbin:/bin", NULL };
	posix_spawn_file_actions_t files;
	posix_spawnattr_t attr;
	sigset_t none;
	pid_t pid;

	if (access(HDMI_AUDIO, X_OK) != 0)
		return;
	sigemptyset(&none);
	posix_spawnattr_init(&attr);
	posix_spawnattr_setsigmask(&attr, &none);
	posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSID);
	posix_spawn_file_actions_init(&files);
	posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDWR, 0);
	posix_spawn_file_actions_adddup2(&files, 0, 1);
	posix_spawn_file_actions_adddup2(&files, 0, 2);
	if (posix_spawn(&pid, HDMI_AUDIO, &files, &attr, argv, envp) != 0)
		weston_log("xylem-outputs: couldn't start %s\n", HDMI_AUDIO);
	posix_spawn_file_actions_destroy(&files);
	posix_spawnattr_destroy(&attr);
}

/* What the screens show now, for xylem-display and a frontend */
static void
tell_active(struct xylem_outputs *xo, const char *line)
{
	/* "off" at Weston's start matters only when the last Weston had a TV,
	 * whose sink may still be there */
	bool first = !xo->active[0];
	bool changed = strcmp(xo->active, line) != 0;

	write_line(RUN_HDMI_ACTIVE, line);
	if (!xo->drawn || !changed)
		return;
	snprintf(xo->active, sizeof(xo->active), "%s", line);
	if (first && strcmp(line, "off\n") == 0 && access(HDMI_AUDIO_LOCK, F_OK) != 0)
		return;
	start_hdmi_audio();
}

/* The screens' power and what xylem-display reads, from the choice, whether
 * a TV is there and whether its picture is off */
static void
settle(struct xylem_outputs *xo)
{
	struct weston_output *panel = find_output(xo, xo->panel);
	struct weston_output *tv = find_output(xo, xo->hdmi);
	/* Not before the panel's first frame: Weston's first commit clears every
	 * plane, so the kernel reports a flip for the panel too, and Weston
	 * asserts that it asked for each one */
	bool dark = xo->drawn && tv && xo->choice == HDMI_TV;
	bool picture = !(xo->drawn && xo->picture_off);
	char line[64];

	/* The panel's and the TV's refreshes drift past each other, in about 53 s
	 * at 60 Hz. While they are close Weston draws both in one go, 8 to 10 ms
	 * on the MLP1: started 7 ms ahead, every frame came one refresh late and
	 * games fell to 30 a second. The program on screen has as long for its
	 * frame as before; it shows 6 ms later. */
	xo->compositor->repaint_msec = tv && picture && xo->choice == HDMI_BOTH &&
				       xo->repaint_msec < BOTH_REPAINT_MS ?
				       BOTH_REPAINT_MS : xo->repaint_msec;

	if (tv && !picture && !is_off(tv)) {
		weston_output_power_off(tv);
	} else if (tv && picture && is_off(tv)) {
		weston_output_power_on(tv);
		place_windows(xo->compositor);
	}

	if (panel && dark && !is_off(panel)) {
		weston_output_power_off(panel);
	} else if (panel && !dark && picture && is_off(panel)) {
		weston_output_power_on(panel);
		place_windows(xo->compositor);
		/* A colour temperature chosen while it was dark */
		update(xo);
	}
	keep_pace(xo, panel && is_off(panel) && (!tv || is_off(tv)));

	if (tv && xo->choice != HDMI_OFF)
		snprintf(line, sizeof(line), "%s %dx%d@%d\n", hdmi_names[xo->choice],
			 tv->current_mode->width, tv->current_mode->height,
			 (tv->current_mode->refresh + 500) / 1000);
	else
		snprintf(line, sizeof(line), "off\n");
	tell_active(xo, line);
}

static void
on_settle(void *data)
{
	struct xylem_outputs *xo = data;

	xo->settle_source = NULL;
	if (xo->drawn)
		switch_connector(xo, xo->choice == HDMI_OFF ? "off" : "detect");
	settle(xo);
	/* A Weston that starts with such a TV hears of no change */
	if (xo->drawn && !xo->asked && xo->choice != HDMI_OFF && tv_is_unread(xo))
		wl_event_source_timer_update(xo->ask_source, ASK_AGAIN_MS);
}

/* Once libweston is done with the frame it is drawing, or the output it is
 * adding or removing */
static void
settle_soon(struct xylem_outputs *xo)
{
	struct wl_event_loop *loop =
		wl_display_get_event_loop(xo->compositor->wl_display);

	if (!xo->settle_source)
		xo->settle_source = wl_event_loop_add_idle(loop, on_settle, xo);
}

static void
update_hdmi(struct xylem_outputs *xo)
{
	char line[16];

	if (!xo->hdmi[0])
		return;
	xo->choice = wanted_hdmi();
	settle_soon(xo);
	snprintf(line, sizeof(line), "%s\n", hdmi_names[xo->choice]);
	write_line(RUN_HDMI_APPLIED, line);
}

/* The TV's picture, on or off for now */
static void
update_picture(struct xylem_outputs *xo)
{
	char buf[8];
	ssize_t n;
	int fd;

	if (!xo->hdmi[0])
		return;
	fd = open(RUN_PICTURE, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return;
	n = read(fd, buf, sizeof(buf));
	close(fd);
	xo->picture_off = n >= 3 && strncmp(buf, "off", 3) == 0;
	settle_soon(xo);
	write_line(RUN_PICTURE_APPLIED, xo->picture_off ? "off\n" : "on\n");
}

static void
stop_frame_listener(struct xylem_outputs *xo)
{
	if (!xo->frame_output)
		return;
	wl_list_remove(&xo->panel_frame.link);
	xo->frame_output = NULL;
}

/* The panel's first frame is out: now a TV may cost what it costs */
static void
on_panel_frame(struct wl_listener *listener, void *data)
{
	struct xylem_outputs *xo = wl_container_of(listener, xo, panel_frame);

	(void)data;
	stop_frame_listener(xo);
	xo->drawn = true;
	settle_soon(xo);
}

/* Its heads are off it already, so this can't ask whose it was */
static void
on_output_destroyed(struct wl_listener *listener, void *data)
{
	struct xylem_outputs *xo =
		wl_container_of(listener, xo, output_destroyed);

	if (data == xo->frame_output)
		stop_frame_listener(xo);
	if (xo->hdmi[0])
		settle_soon(xo);
}

static int
on_inotify(int fd, uint32_t mask, void *data)
{
	struct xylem_outputs *xo = data;
	char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
	bool changed = false, hdmi = false, picture = false;
	ssize_t n;

	(void)mask;
	while ((n = read(fd, buf, sizeof(buf))) > 0) {
		char *p = buf;

		while (p < buf + n) {
			struct inotify_event *ev = (struct inotify_event *)p;

			if (ev->len && strcmp(ev->name, "temperature") == 0)
				changed = true;
			if (ev->len && strcmp(ev->name, "hdmi") == 0)
				hdmi = true;
			if (ev->len && strcmp(ev->name, "hdmi-picture") == 0)
				picture = true;
			p += sizeof(*ev) + ev->len;
		}
	}
	if (changed)
		update(xo);
	if (hdmi)
		update_hdmi(xo);
	if (picture)
		update_picture(xo);
	return 0;
}

/* Which globals a client gets to see: all but the TV's wl_output (its data is
 * the head it belongs to, bind_output() in libweston) */
static bool
is_announced(const struct wl_client *client, const struct wl_global *global,
	     void *data)
{
	struct xylem_outputs *xo = data;
	struct weston_head *head;

	(void)client;
	if (wl_global_get_interface(global) != &wl_output_interface)
		return true;
	head = wl_global_get_user_data(global);
	return !head || !head->name || strcmp(head->name, xo->hdmi) != 0;
}

/* An output made after this module loaded: a TV's, or the panel's (at start
 * Weston has made its outputs already) */
static void
on_output_created(struct wl_listener *listener, void *data)
{
	struct xylem_outputs *xo =
		wl_container_of(listener, xo, output_created);
	struct weston_output *output = data;

	if (xo->hdmi[0] && output_is(output, xo->hdmi)) {
		place_tv(xo, output);
		settle_soon(xo);
		return;
	}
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
	if (xo->hdmi[0])
		wl_display_set_global_filter(xo->compositor->wl_display,
					     NULL, NULL);
	wl_list_remove(&xo->destroy.link);
	wl_list_remove(&xo->output_created.link);
	wl_list_remove(&xo->output_destroyed.link);
	stop_frame_listener(xo);
	if (xo->settle_source)
		wl_event_source_remove(xo->settle_source);
	if (xo->pace_source)
		wl_event_source_remove(xo->pace_source);
	if (xo->ask_source) {
		wl_event_source_remove(xo->ask_source);
		wl_list_remove(&xo->heads_changed.link);
	}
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
	xo->repaint_msec = compositor->repaint_msec;
	xo->inotify_fd = -1;
	read_board("XYLEM_TOP_CONNECTOR=", xo->panel, sizeof(xo->panel));
	read_board("XYLEM_HDMI_CONNECTOR=", xo->hdmi, sizeof(xo->hdmi));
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
	xo->output_destroyed.notify = on_output_destroyed;
	wl_signal_add(&compositor->output_destroyed_signal, &xo->output_destroyed);
	xo->destroy.notify = on_destroy;
	wl_signal_add(&compositor->destroy_signal, &xo->destroy);

	panel = find_output(xo, xo->panel);
	if (xo->hdmi[0]) {
		struct weston_output *tv = find_output(xo, xo->hdmi);

		wl_display_set_global_filter(compositor->wl_display,
					     is_announced, xo);
		loop = wl_display_get_event_loop(compositor->wl_display);
		xo->ask_source = wl_event_loop_add_timer(loop, on_ask_again, xo);
		xo->pace_source = wl_event_loop_add_timer(loop, on_pace, xo);
		/* The last Weston's */
		unlink(RUN_PICTURE);
		unlink(RUN_PICTURE_APPLIED);
		xo->heads_changed.notify = on_heads_changed;
		weston_compositor_add_heads_changed_listener(compositor,
							     &xo->heads_changed);
		/* The last Weston left the connector on: this one has the TV
		 * already */
		if (tv)
			place_tv(xo, tv);
		if (panel) {
			xo->frame_output = panel;
			xo->panel_frame.notify = on_panel_frame;
			wl_signal_add(&panel->frame_signal, &xo->panel_frame);
		}
		update_hdmi(xo);
	}

	/* Weston's outputs are made before its modules load; its first commit
	 * comes later, so a table written now is on the first frame */
	xo->kelvin = wanted_kelvin();
	if (xo->kelvin == NEUTRAL_K) {
		unlink(RUN_APPLIED);
		return 0;
	}
	if (panel)
		apply(xo, panel);
	write_applied(xo->applied ? xo->applied : NEUTRAL_K);
	return 0;
}
