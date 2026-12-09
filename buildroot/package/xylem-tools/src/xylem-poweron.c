/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * xylem-poweron: a unit stays off when a charger, not its power button,
 * switched it on (decided with Eric on 2026-11-16, umrk-workspace
 * plans/xylem/leds.md "Stay off on plug-in"; Green Genes' gg-poweron, which
 * beta 1's MLP1 ran).
 *
 * Runs as init (init=/usr/bin/xylem-poweron in the board's boot.cmd), before
 * the boot screen lights the panel (the kernel has no framebuffer console,
 * so nothing has drawn yet), and hands on to /usr/bin/xylem-splash, which
 * stays init as before, unless the unit should stay off.
 *
 * The RK817's power-on source, ON_SOURCE (register 0xf5 at 0x20 on
 * /dev/i2c-0, on both the RG DS Plus and the MLP1): bit 7 the power button,
 * bit 6 a charger plugged in. Neither U-Boot clears it, so on a warm reboot
 * it reads 0x02 (the MLP1) or as it was (the DS Plus). On a plug-in:
 *   - the board's hook, if it has one, shows it: /usr/libexec/xylem/
 *     poweron-led, run with the argument "charger" and waited for, 3 s at
 *     most (the MLP1's is to glow its LED ring amber);
 *   - the boot flag (0x30040000, boot.cmd) is cleared, as S99bootdone would
 *     have: this boot is over, not unfinished;
 *   - the unit powers off. The PMIC goes on charging.
 *
 *   xylem-poweron          as init (pid 1): the above
 *   xylem-poweron check    anywhere: print the sources and what init would do
 *
 * Anything that fails (no I2C, a read error) boots as usual: a unit that
 * can't tell starts. Each decision goes to the kernel log (and so to pstore).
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
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define SPLASH		"/usr/bin/xylem-splash"
#define PMIC_BUS	"/dev/i2c-0"
#define PMIC_ADDR	0x20
#define ON_SOURCE	0xf5
#define OFF_SOURCE	0xf6
#define ON_KEY		0x80
#define ON_PLUG		0x40
#define LED_HOOK	"/usr/libexec/xylem/poweron-led"
#define BOOTFLAG	0x30040000UL
#define BOOTFLAG_DT	"/sys/firmware/devicetree/base/reserved-memory/bootflag@30040000"

static int is_init;

static void say(const char *fmt, ...)
{
	char line[200];
	va_list ap;
	int fd, n;

	n = snprintf(line, sizeof(line), "xylem-poweron: ");
	va_start(ap, fmt);
	n += vsnprintf(line + n, sizeof(line) - n, fmt, ap);
	va_end(ap);
	if (n >= (int)sizeof(line) - 1)
		n = sizeof(line) - 2;
	line[n++] = '\n';
	if (!is_init) {
		fwrite(line, 1, n, stdout);
		return;
	}
	fd = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
	if (fd >= 0) {
		(void)!write(fd, line, n);
		close(fd);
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

/* One RK817 register, or -1. Forced: the RK817's own driver holds 0x20. */
static int pmic_get(int fd, uint8_t reg)
{
	uint8_t value = 0;
	struct i2c_msg msgs[2] = {
		{ .addr = PMIC_ADDR, .flags = 0, .len = 1, .buf = &reg },
		{ .addr = PMIC_ADDR, .flags = I2C_M_RD, .len = 1, .buf = &value },
	};
	struct i2c_rdwr_ioctl_data xfer = { .msgs = msgs, .nmsgs = 2 };

	return ioctl(fd, I2C_RDWR, &xfer) == 2 ? value : -1;
}

/* The board's way of showing a plug-in (its LED), if it has one: run and
   waited for, 3 s at most, then left to the power-off */
static void led_hook(void)
{
	struct timespec t = { 0, 10 * 1000 * 1000 };
	pid_t pid;
	int i, status;

	if (access(LED_HOOK, X_OK) != 0)
		return;
	pid = fork();
	if (pid == 0) {
		execl(LED_HOOK, LED_HOOK, "charger", (char *)NULL);
		_exit(127);
	}
	if (pid < 0) {
		say("can't run %s (%s)", LED_HOOK, strerror(errno));
		return;
	}
	for (i = 0; i < 300; i++) {
		if (waitpid(pid, &status, WNOHANG) == pid)
			return;
		nanosleep(&t, NULL);
	}
	say("%s still running after 3 s; powering off", LED_HOOK);
}

/* Only with a device tree that reserves the word (S99bootdone's test). As
   init, nothing is mounted but /dev: sysfs for the look, then unmounted, so
   the boot screen finds /sys as it always has should the power-off fail */
static void clear_bootflag(void)
{
	volatile uint32_t *p;
	struct stat st;
	int fd, mounted, reserved;

	mounted = is_init && mount("sysfs", "/sys", "sysfs", 0, NULL) == 0;
	reserved = stat(BOOTFLAG_DT, &st) == 0;
	if (mounted)
		umount("/sys");
	if (!reserved)
		return;
	fd = open("/dev/mem", O_RDWR | O_SYNC | O_CLOEXEC);
	if (fd < 0)
		return;
	p = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, BOOTFLAG);
	if (p != MAP_FAILED) {
		p[0] = 0;
		munmap((void *)p, 4096);
	}
	close(fd);
}

static void boot(char **argv)
{
	argv[0] = SPLASH;
	execv(SPLASH, argv);
	say("can't run %s (%s); /sbin/init instead", SPLASH, strerror(errno));
	argv[0] = "/sbin/init";
	execv("/sbin/init", argv);
}

int main(int argc, char **argv)
{
	int fd, on = -1, off = -1, check;

	is_init = getpid() == 1;
	check = argc > 1 && !strcmp(argv[1], "check");
	if (!is_init && !check) {
		fprintf(stderr, "usage: xylem-poweron check (it runs as init)\n");
		return 2;
	}

	fd = open_wait(PMIC_BUS, is_init ? 300 : 0);
	if (fd >= 0 && ioctl(fd, I2C_SLAVE_FORCE, PMIC_ADDR) == 0) {
		on = pmic_get(fd, ON_SOURCE);
		off = pmic_get(fd, OFF_SOURCE);
	}
	if (fd >= 0)
		close(fd);

	if (on < 0) {
		say("can't read the power-on source (%s); starting", strerror(errno));
	} else if ((on & ON_PLUG) && !(on & ON_KEY)) {
		say("on=0x%02x off=0x%02x: a charger switched the unit on; %s", on, off,
		     is_init ? "staying off" : "init would stay off");
		if (is_init) {
			led_hook();
			clear_bootflag();
			sync();
			reboot(RB_POWER_OFF);
			say("power-off failed (%s); starting", strerror(errno));
		}
	} else {
		say("on=0x%02x off=0x%02x: %s", on, off, is_init ? "starting" : "init would start");
	}

	if (is_init)
		boot(argv);
	return 0;
}
