// SPDX-License-Identifier: GPL-2.0-or-later
/* xylem: built into the armhf libmali-hook.so.1 (libmali-xylem.mk), whose
   hook.c is GPL-2.0+. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <link.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>
#include <unistd.h>

struct mali_image {
    uintptr_t base;
    uintptr_t page_mask;
};

static int make_mali_load_gaps_readable(struct dl_phdr_info *info, size_t size, void *data)
{
    const struct mali_image *image = data;
    uintptr_t previous_end = 0;
    (void)size;

    /* dlpi_addr is the load bias (l_addr): the same number dlinfo gave */
    if (info->dlpi_addr != image->base) {
        return 0;
    }
    for (size_t i = 0; i < info->dlpi_phnum; ++i) {
        const ElfW(Phdr) *header = &info->dlpi_phdr[i];

        if (header->p_type == PT_LOAD) {
            uintptr_t start = header->p_vaddr & ~image->page_mask;
            uintptr_t end = (header->p_vaddr + header->p_memsz + image->page_mask) & ~image->page_mask;

            if (previous_end && start > previous_end &&
                mprotect((void *)(image->base + previous_end), start - previous_end, PROT_READ) != 0) {
                perror("Leaf: libmali shader-cache segment gap");
            }
            if (end > previous_end) {
                previous_end = end;
            }
        }
    }
    return 1;
}

/* The pinned g29p1 ARM blob has a stale build-ID pointer. Its shader cache
   falls back to hashing across ELF LOAD gaps, which glibc maps PROT_NONE.
   Let it read only its own reserved gaps, without making them executable.
   The segments' addresses are the load bias (the link map's l_addr) plus
   their p_vaddr; dladdr's dli_fbase is where the first one starts, which is
   the same number only when that segment's p_vaddr is 0. */
__attribute__((constructor))
static void prepare_mali_shader_cache(void)
{
    struct link_map *map = NULL;
    long page_size = sysconf(_SC_PAGESIZE);
    void *mali = dlopen("libmali.so.1", RTLD_NOW | RTLD_NOLOAD);

    if (mali) {
        /* Only the blob this was written for: it has this symbol */
        if (page_size > 0 && dlsym(mali, "mali_build_id_note") &&
            dlinfo(mali, RTLD_DI_LINKMAP, &map) == 0 && map) {
            struct mali_image image = { (uintptr_t)map->l_addr, (uintptr_t)page_size - 1 };
            dl_iterate_phdr(make_mali_load_gaps_readable, &image);
        }
        dlclose(mali);
    }
}
