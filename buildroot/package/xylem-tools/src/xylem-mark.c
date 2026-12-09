/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * xylem-mark NAME: stamp the time into the kernel log as "xylem-mark: NAME T s".
 *
 * T is seconds on the ARM generic counter, the clock xylem's boot screen
 * reads, which starts just before U-Boot: so a stamp reads from U-Boot's
 * start, the same zero as the "xylem-splash:" readout, and
 * scripts/boots.sh collects both. NAME is one word (anything that isn't
 * a letter, digit, '-', '_' or '.' becomes '_').
 */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static double counter_s(void)
{
	uint64_t count, freq;

	__asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(count));
	__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(freq));
	return (double)count / freq;
}

int main(int argc, char **argv)
{
	char name[64], line[128];
	double t = counter_s();
	size_t i;
	int fd, n;

	if (argc != 2 || !argv[1][0]) {
		fprintf(stderr, "usage: xylem-mark NAME\n");
		return 2;
	}
	snprintf(name, sizeof(name), "%s", argv[1]);
	for (i = 0; name[i]; i++) {
		char c = name[i];
		if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		      (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.'))
			name[i] = '_';
	}
	n = snprintf(line, sizeof(line), "xylem-mark: %s %.3f s\n", name, t);
	fd = open("/dev/kmsg", O_WRONLY);
	if (fd >= 0) {
		if (write(fd, line, n) != n)
			perror("xylem-mark: /dev/kmsg");
		close(fd);
	}
	fputs(line + strlen("xylem-mark: "), stdout);
	return 0;
}
