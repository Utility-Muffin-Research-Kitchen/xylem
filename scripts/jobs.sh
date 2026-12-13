# Compute Buildroot parallelism defaults for build.sh and toolchain.sh.
# Sets JOBS (inner BR2_JLEVEL / NINJA_OPTS), LOAD (-l), and PKG_JOBS (outer -j).
#
# With BR2_PER_PACKAGE_DIRECTORIES=y, outer make -j and inner BR2_JLEVEL /
# NINJA_OPTS multiply across concurrent C++ builds (e.g. mesa3d-xylem,
# harfbuzz, openal). Cap default JOBS by ~1.5 GiB of RAM per job and keep
# outer package concurrency (PKG_JOBS) bounded so parallel builds do not OOM
# mid-sized Docker VMs, while honoring explicit XYLEM_JOBS / XYLEM_LOAD.

if [ -n "${XYLEM_JOBS:-}" ]; then
	JOBS=$XYLEM_JOBS
else
	JOBS=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
	mem_kb=$(awk '/^MemTotal:/ { print $2; exit }' "${XYLEM_MEMINFO:-/proc/meminfo}" 2>/dev/null || echo 0)
	if [ "${mem_kb:-0}" -gt 0 ]; then
		mem_jobs=$((mem_kb / 1572864))
		[ "$mem_jobs" -ge 1 ] || mem_jobs=1
		[ "$mem_jobs" -lt "$JOBS" ] && JOBS=$mem_jobs
	fi
fi

LOAD=${XYLEM_LOAD:-$JOBS}

if [ "$JOBS" -le 2 ]; then
	PKG_JOBS=$JOBS
elif [ "$JOBS" -le 8 ]; then
	PKG_JOBS=2
elif [ "$JOBS" -le 12 ]; then
	PKG_JOBS=3
else
	PKG_JOBS=4
fi
