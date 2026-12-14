#!/usr/bin/env python3
"""Check that every ELF binary and shared library in TARGET_DIR has all DT_NEEDED libraries."""
import os
import struct
import sys

EI_MAG = b"\x7fELF"
ELFCLASS32 = 1
ELFCLASS64 = 2
ET_EXEC = 2
ET_DYN = 3
PT_LOAD = 1
PT_DYNAMIC = 2
DT_NULL = 0
DT_NEEDED = 1
DT_STRTAB = 5
DT_STRSZ = 10
DT_RPATH = 15
DT_RUNPATH = 29

PLUGIN_DIRS = {
    "/usr/lib/weston": ["/usr/lib/weston", "/usr/lib/libweston-14"],
    "/usr/lib/libweston-14": ["/usr/lib/libweston-14"],
    "/usr/lib/pulseaudio": ["/usr/lib/pulseaudio"],
    "/usr/lib/pulseaudio/modules": ["/usr/lib/pulseaudio", "/usr/lib/pulseaudio/modules"],
    "/usr/lib32/pulseaudio": ["/usr/lib32/pulseaudio"],
    "/usr/lib/mali": ["/usr/lib/mali"],
    "/usr/lib32/mali": ["/usr/lib32/mali"],
    "/usr/libexec/coreutils": ["/usr/libexec/coreutils"],
}


def parse_elf(path):
    try:
        with open(path, "rb") as f:
            ident = f.read(16)
            if len(ident) < 16 or ident[:4] != EI_MAG:
                return None
            ei_class = ident[4]
            ei_data = ident[5]
            if ei_class not in (ELFCLASS32, ELFCLASS64) or ei_data != 1:
                return None
            endian = "<"
            if ei_class == ELFCLASS64:
                hdr_fmt = endian + "HHIQQQIHHH"
                ph_fmt = endian + "IIQQQQQQ"
                dyn_fmt = endian + "qQ"
            else:
                hdr_fmt = endian + "HHIIIIIHHH"
                ph_fmt = endian + "IIIIIIII"
                dyn_fmt = endian + "iI"

            hdr_sz = struct.calcsize(hdr_fmt)
            hdr = f.read(hdr_sz)
            if len(hdr) < hdr_sz:
                return None
            e_type, _mach, _ver, _entry, e_phoff, _shoff, _flags, _ehsize, e_phentsize, e_phnum = struct.unpack(
                hdr_fmt, hdr
            )
            if e_type not in (ET_EXEC, ET_DYN) or e_phoff == 0 or e_phnum == 0:
                return None

            loads = []
            dyn_off = dyn_sz = 0
            ph_sz = struct.calcsize(ph_fmt)
            f.seek(e_phoff)
            for _ in range(e_phnum):
                raw = f.read(e_phentsize)
                if len(raw) < ph_sz:
                    break
                fields = struct.unpack(ph_fmt, raw[:ph_sz])
                if ei_class == ELFCLASS64:
                    p_type, _flags, p_offset, p_vaddr, _paddr, p_filesz, _memsz, _align = fields
                else:
                    p_type, p_offset, p_vaddr, _paddr, p_filesz, _memsz, _flags, _align = fields
                if p_type == PT_LOAD:
                    loads.append((p_vaddr, p_filesz, p_offset))
                elif p_type == PT_DYNAMIC:
                    dyn_off, dyn_sz = p_offset, p_filesz

            if dyn_off == 0 or dyn_sz == 0:
                return None

            f.seek(dyn_off)
            dyn_raw = f.read(dyn_sz)
            d_sz = struct.calcsize(dyn_fmt)
            needed_idx = []
            rpath_idx = []
            runpath_idx = []
            strtab_va = None
            strtab_sz = 1048576
            for off in range(0, len(dyn_raw) - d_sz + 1, d_sz):
                d_tag, d_val = struct.unpack(dyn_fmt, dyn_raw[off : off + d_sz])
                if d_tag == DT_NULL:
                    break
                if d_tag == DT_NEEDED:
                    needed_idx.append(d_val)
                elif d_tag == DT_STRTAB:
                    strtab_va = d_val
                elif d_tag == DT_STRSZ:
                    strtab_sz = d_val
                elif d_tag == DT_RPATH:
                    rpath_idx.append(d_val)
                elif d_tag == DT_RUNPATH:
                    runpath_idx.append(d_val)

            if strtab_va is None or not needed_idx:
                return (ei_class, e_type, [], [])

            strtab_off = None
            for p_vaddr, p_filesz, p_offset in loads:
                if p_vaddr <= strtab_va < p_vaddr + p_filesz:
                    strtab_off = p_offset + (strtab_va - p_vaddr)
                    break
            if strtab_off is None:
                return (ei_class, e_type, [], [])

            f.seek(strtab_off)
            strtab = f.read(strtab_sz)

            def read_str(idx):
                if idx >= len(strtab):
                    return ""
                end = strtab.find(b"\x00", idx)
                if end == -1:
                    end = len(strtab)
                return strtab[idx:end].decode("utf-8", "replace")

            needed = [read_str(i) for i in needed_idx]
            rpaths = []
            for idx in runpath_idx or rpath_idx:
                s = read_str(idx)
                if s:
                    rpaths.extend(p for p in s.split(":") if p)
            return (ei_class, e_type, needed, rpaths)
    except OSError:
        return None


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: check-needed.py TARGET_DIR")
    target = os.path.abspath(sys.argv[1])
    if not os.path.isdir(target):
        sys.exit(f"check-needed: missing {target}")

    elf_class_cache = {}

    def file_elf_class(path):
        if path in elf_class_cache:
            return elf_class_cache[path]
        res = None
        try:
            with open(path, "rb") as f:
                ident = f.read(6)
                if len(ident) >= 6 and ident[:4] == EI_MAG:
                    res = ident[4]
        except OSError:
            pass
        elf_class_cache[path] = res
        return res

    missing = []
    checked = 0
    for root, dirs, files in os.walk(target):
        rel_root = "/" + os.path.relpath(root, target)
        if rel_root == "/.":
            rel_root = "/"
        if rel_root.startswith("/lib/modules") or rel_root.startswith("/usr/lib/modules"):
            dirs[:] = []
            continue
        for name in sorted(files):
            full = os.path.join(root, name)
            if os.path.islink(full):
                continue
            parsed = parse_elf(full)
            if parsed is None:
                continue
            ei_class, _e_type, needed, rpaths = parsed
            if not needed:
                continue
            checked += 1

            origin = rel_root
            search = []
            for rp in rpaths:
                rp_exp = rp.replace("${ORIGIN}", origin).replace("$ORIGIN", origin)
                search.append(os.path.normpath(rp_exp))
            for prefix, extra in PLUGIN_DIRS.items():
                if rel_root == prefix or rel_root.startswith(prefix + "/"):
                    search.extend(extra)
            if ei_class == ELFCLASS64:
                search.extend(["/lib", "/usr/lib"])
            else:
                search.extend(["/lib", "/usr/lib", "/usr/lib32"])

            for lib in needed:
                if "/" in lib:
                    cand = os.path.join(target, lib.lstrip("/"))
                    ok = os.path.exists(cand) and file_elf_class(cand) == ei_class
                else:
                    ok = False
                    for d in search:
                        cand = os.path.join(target, d.lstrip("/"), lib)
                        if os.path.exists(cand) and file_elf_class(cand) == ei_class:
                            ok = True
                            break
                if not ok:
                    missing.append((os.path.relpath(full, target), lib, ei_class))

    if missing:
        for path, lib, cls in missing:
            bits = 64 if cls == ELFCLASS64 else 32
            print(f"check-needed: {path} ({bits}-bit) needs missing {lib}", file=sys.stderr)
        sys.exit(1)
    print(f"check-needed: {checked} ELF file(s) OK")


if __name__ == "__main__":
    main()
