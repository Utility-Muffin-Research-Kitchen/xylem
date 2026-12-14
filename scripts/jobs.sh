# Compute Buildroot parallelism defaults for build.sh and toolchain.sh.
#
# Sets:
#   JOBS        outer make -j (full CPU concurrency for ./configure, rsync, and
#               GNU Make jobserver slots, gently bounded only on low-RAM VMs)
#   MAKE_JLEVEL equals JOBS; because outer make runs with -j"$JOBS", Buildroot's
#               package/Makefile.in sees 'j' in MAKEFLAGS and omits -j from
#               $(MAKE), so sub-makes share the outer GNU Make jobserver
#               instead of multiplying PKG_JOBS * BR2_JLEVEL
#   NINJA_JOBS  per-Ninja -j cap (~3 GiB per slot) so concurrent C++ Meson/Ninja
#               builds (e.g. harfbuzz, mesa3d-xylem, pulseaudio) do not OOM
#               mid-sized Docker VMs (12.5 GiB on Mac)
#   LOAD        make/ninja -l threshold

cpu_jobs=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
mem_kb=$(awk '/^MemTotal:/ { print $2; exit }' "${XYLEM_MEMINFO:-/proc/meminfo}" 2>/dev/null || echo 0)

if [ -n "${XYLEM_JOBS:-}" ]; then
	JOBS=$XYLEM_JOBS
	NINJA_JOBS=${XYLEM_NINJA_JOBS:-$JOBS}
else
	JOBS=$cpu_jobs
	NINJA_JOBS=$cpu_jobs
	if [ "${mem_kb:-0}" -gt 0 ]; then
		# ~768 MiB floor per outer job (allows full 15-CPU Mac / 16-CPU boogje)
		mem_outer=$((mem_kb / 786432))
		[ "$mem_outer" -ge 1 ] || mem_outer=1
		[ "$mem_outer" -lt "$JOBS" ] && JOBS=$mem_outer

		# Ninja ignores GNU Make's jobserver and multiple Ninja builds can run
		# concurrently; cap per-Ninja concurrency at ~3 GiB per slot.
		mem_ninja=$((mem_kb / 3145728))
		[ "$mem_ninja" -ge 1 ] || mem_ninja=1
		[ "$mem_ninja" -lt "$NINJA_JOBS" ] && NINJA_JOBS=$mem_ninja
	fi
	[ "$NINJA_JOBS" -le "$JOBS" ] || NINJA_JOBS=$JOBS
	[ -z "${XYLEM_NINJA_JOBS:-}" ] || NINJA_JOBS=$XYLEM_NINJA_JOBS
fi

LOAD=${XYLEM_LOAD:-$JOBS}
MAKE_JLEVEL=$JOBS
