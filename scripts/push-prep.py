#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The container half of scripts/push.sh: what to send, from the build.

  push-prep.py manifest OUTPUT WORK
      The build's root (OUTPUT/images/rootfs.tar, with its real owners and
      modes) and boot files, as WORK/new.manifest and WORK/new.paths (what
      the unit is asked about), plus WORK/new.files (the build's
      /etc/xylem/files), WORK/new.dtb (the device tree's name) and
      WORK/new.kernel (the built kernel's 'uname -v').

  push-prep.py plan OUTPUT WORK [--allow PATH]... [--userspace]
      Compares new.manifest with what the unit reported (WORK/device.state)
      and with the file list of the build it has (WORK/old.files). Writes
      WORK/bundle.tar for the unit: payload.tar (the changed files), the
      changed, removed and allowed lists, the build's file list and any boot
      files. Prints a summary. Exits 3, writing nothing to send, when a
      protected file would change and isn't allowed. --userspace leaves the
      kernel, device tree, modules and boot.scr as the unit has them (a card
      carrying a kernel from somewhere else).

Protected files are what keeps the unit reachable and bootable: libc, busybox,
the boot screen (it's init), dropbear, the cable network, inittab and rcS,
the SSH key. They're never sent unless named with --allow, and never removed.
A kernel or module change goes as a trial: the kernel as /Image.try, the
modules as /lib/modules/VERSION.try, kept only once the trial boot is up.
"""
import copy
import fnmatch
import hashlib
import io
import os
import re
import sys
import tarfile

PROTECTED = [
    "bin/busybox",
    "lib/ld-linux*", "lib/libc.so*", "lib/libm.so*", "lib/libpthread.so*",
    "lib/libdl.so*", "lib/librt.so*", "lib/libresolv.so*", "lib/libnss_*",
    "lib/libanl.so*", "lib/libutil.so*", "lib/libmvec.so*",
    "usr/bin/xylem-splash",
    "usr/sbin/dropbear", "etc/init.d/S50dropbear",
    "etc/init.d/S10usbgadget", "etc/udhcpd.conf",
    "etc/inittab", "etc/init.d/rcS",
    "root/.ssh/authorized_keys",
]
# Never sent, compared or removed: mount points of virtual filesystems, and
# the file list itself (installed last, on its own)
EXCLUDED = re.compile(r"^(dev|proc|sys|run|tmp)/|^etc/xylem/files$")
MODULES = re.compile(r"^lib/modules/([^/]+)/")


def protected(path):
    return any(fnmatch.fnmatchcase(path, p) for p in PROTECTED)


def norm(name):
    return name[2:] if name.startswith("./") else name.lstrip("/")


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def open_root(output):
    """The build's root as a tarball: the one image that has every file with
    its real owner and mode and can be read here without mounting anything.
    Buildroot makes it only when asked to."""
    path = os.path.join(output, "images", "rootfs.tar")
    if not os.path.isfile(path):
        sys.exit("push-prep: no %s: the push reads the root from the build's "
                 "tarball, and this build made none (it needs "
                 "BR2_TARGET_ROOTFS_TAR=y in its Buildroot config)" % path)
    return tarfile.open(path)


def read_root(output):
    """Members of the build's root tarball: path -> (TarInfo, data). The
    build's own file list is kept too, under its path, though it's never
    compared or sent as an ordinary file."""
    root = {}
    with open_root(output) as tar:
        for m in tar:
            path = norm(m.name)
            if path == "etc/xylem/files" and m.isfile():
                root[path] = (m, tar.extractfile(m).read())
                continue
            if not path or EXCLUDED.search(path):
                continue
            if m.isfile():
                root[path] = (m, tar.extractfile(m).read())
            elif m.islnk():
                # A hard link (tzdata's zones are mostly names for one
                # another): the unit gets its own copy, with the target's data
                data = tar.extractfile(m).read()
                f = copy.copy(m)
                f.type, f.linkname, f.size = tarfile.REGTYPE, "", len(data)
                root[path] = (f, data)
            elif m.issym():
                root[path] = (m, None)
    return root


def read_dirs(output):
    """Directories in the build's root: path -> mode. Sent only when the unit
    lacks one (an empty mount point has no file to carry it)."""
    dirs = {}
    with open_root(output) as tar:
        for m in tar:
            path = norm(m.name).rstrip("/")
            if m.isdir() and path and path not in ("dev", "proc", "sys", "run", "tmp") \
                    and not EXCLUDED.search(path + "/"):
                dirs[path] = m.mode & 0o7777
    return dirs


# By the boot chain the unit's card is for (push-device.sh's chain): the
# kernel on the card, its trial name, the boot script and its fallback. One
# chain so far, mainline U-Boot running the board's boot.cmd, which is where
# these names come from. A board that boots another way gets its own row
# here and its own names in push-device.sh.
CHAINS = {
    "mainline": ("Image", "Image.try", "boot.scr", "boot.good.scr"),
}


def boot_files(output, chain="mainline"):
    """The boot partition's files from the build: device name -> host path"""
    images = os.path.join(output, "images")
    dtbs = sorted(f for f in os.listdir(images) if f.endswith(".dtb"))
    if len(dtbs) != 1:
        sys.exit("push-prep: expected one .dtb in %s, found %s" % (images, dtbs))
    kernel, _, script, good = CHAINS[chain]
    files = {dtbs[0]: os.path.join(images, dtbs[0])}
    for name in (kernel, script, good):
        # /Image on the card is the LZ4-compressed kernel (the board's
        # post-image.sh and genimage.cfg)
        files[name] = os.path.join(images, "Image.lz4" if name == "Image" else name)
        # U-Boot runs the fallback script when the boot script fails. A unit
        # without one makes it from the boot script it has, before the new
        # one goes on (push-device.sh's boot); this copy, the build's own
        # boot.good.scr or else its boot script, is only for a card with no
        # boot script at all.
        if name == good and not os.path.exists(files[name]):
            files[name] = files[script]
        if not os.path.exists(files[name]):
            sys.exit("push-prep: the %s chain needs %s, which is missing from %s"
                     % (chain, os.path.basename(files[name]), images))
    return dtbs[0], files


def kernel_version(output):
    """The 'uname -v' of the built kernel, from the uncompressed Image"""
    with open(os.path.join(output, "images", "Image"), "rb") as f:
        m = re.search(rb"Linux version \S+ \([^)]*\) [^#]*(#\d+ [^\n\0]*)", f.read())
    return m.group(1).decode().strip() if m else ""


def cmd_manifest(output, work):
    root = read_root(output)
    # Every build is for the one chain there is; with a second, the build
    # says here which its card is for
    dtb, boot = boot_files(output)
    with open(os.path.join(work, "new.manifest"), "w") as man, \
         open(os.path.join(work, "new.paths"), "w") as paths:
        for path in sorted(root):
            if path == "etc/xylem/files":
                continue
            m, data = root[path]
            if m.isfile():
                man.write("f %s %s %o\n" % (path, sha256(data), m.mode & 0o7777))
                paths.write("f %s\n" % path)
            else:
                man.write("l %s %s\n" % (path, m.linkname))
                paths.write("l %s\n" % path)
        for path, mode in sorted(read_dirs(output).items()):
            man.write("d %s %o\n" % (path, mode))
            paths.write("d %s\n" % path)
        for name, host in sorted(boot.items()):
            with open(host, "rb") as f:
                man.write("b %s %s\n" % (name, sha256(f.read())))
    files = root.get("etc/xylem/files")
    with open(os.path.join(work, "new.files"), "wb") as f:
        f.write(files[1] if files else b"")
    with open(os.path.join(work, "new.dtb"), "w") as f:
        f.write(dtb + "\n")
    with open(os.path.join(work, "new.kernel"), "w") as f:
        f.write(kernel_version(output) + "\n")


def read_state(work):
    files, links, missing, modes, boot, dirs = {}, {}, set(), {}, {}, set()
    # No chain line: a mainline card
    boot["chain"] = "mainline"
    with open(os.path.join(work, "device.state")) as f:
        for line in f:
            line = line.rstrip("\n")
            parts = line.split(" ", 3)
            kind = parts[0]
            # A path may have spaces: "f PATH HASH MODE" splits from the right,
            # "D PATH" and "- PATH" take the rest of the line.
            if kind == "f":
                path, digest, mode = line[2:].rsplit(" ", 2)
                files[path] = digest
                if mode != "-":
                    modes[path] = int(mode, 8)
            elif kind in ("D", "-"):
                (dirs.add if kind == "D" else missing.add)(line[2:])
            elif kind == "l":
                links[parts[1]] = parts[2] if len(parts) > 2 else ""
            elif kind == "b":
                boot[parts[1]] = parts[2]
            elif kind == "c" and parts[1] in CHAINS:
                boot["chain"] = parts[1]
    return files, links, missing, modes, boot, dirs


def cmd_plan(output, work, allow, userspace=False):
    root = read_root(output)
    dev_files, dev_links, dev_missing, dev_modes, dev_boot, dev_dirs = read_state(work)
    chain = dev_boot.pop("chain")
    kernel_name, trial_name, script_name, good_name = CHAINS[chain]
    dtb, boot = boot_files(output, chain)
    mkdirs = ["%o %s" % (mode, d) for d, mode in sorted(read_dirs(output).items())
              if d not in dev_dirs]
    with open(os.path.join(work, "old.files")) as f:
        old = [l.strip() for l in f if l.strip()]

    changed, refused = [], []
    for path in sorted(root):
        if path == "etc/xylem/files":
            continue
        m, data = root[path]
        if m.isfile():
            same = (dev_files.get(path) == sha256(data) and
                    dev_modes.get(path, m.mode & 0o7777) == m.mode & 0o7777)
        else:
            same = path in dev_links and dev_links[path] == m.linkname
        if same:
            continue
        if protected(path) and path not in allow:
            refused.append(path)
        else:
            changed.append(path)

    boot_changed = {}
    for name, host in boot.items():
        if name == good_name:
            if dev_boot.get(name, "-") == "-":
                boot_changed[name] = host
            continue
        with open(host, "rb") as f:
            if dev_boot.get(name) != sha256(f.read()):
                boot_changed[name] = host
    module_changed = [p for p in changed if MODULES.match(p)]
    if userspace:
        if boot_changed or module_changed:
            print("push: --userspace: leaving the unit's %s as they are" %
                  ", ".join(sorted(boot_changed) + (["the modules"] if module_changed else [])))
        boot_changed, module_changed = {}, []
        changed = [p for p in changed if not MODULES.match(p)]
    kernel = kernel_name in boot_changed or dtb in boot_changed or bool(module_changed)

    if refused:
        print("push: these protected files differ from the unit's; not sending anything:")
        for p in refused:
            print("  " + p)
        print("Pass --allow PATH to replace one this once (busybox is test-run first),")
        print("or reflash the card.")
        sys.exit(3)

    allowed = [p for p in changed if protected(p) and p in allow]
    new_paths = set(root)
    removed = [p for p in old
               if p not in new_paths and not EXCLUDED.search(p)
               and not protected(p) and not MODULES.match(p)]

    # A kernel change takes every module with it, all to VERSION.try
    versions = sorted({MODULES.match(p).group(1) for p in root if MODULES.match(p)})
    send = [p for p in changed if not MODULES.match(p)]
    if kernel:
        send += [re.sub(r"^lib/modules/([^/]+)/", r"lib/modules/\1.try/", p)
                 for p in sorted(root) if MODULES.match(p)]
    origin = {}
    for p in send:
        origin[p] = re.sub(r"^lib/modules/([^/]+)\.try/", r"lib/modules/\1/", p)

    payload = io.BytesIO()
    with tarfile.open(fileobj=payload, mode="w", format=tarfile.GNU_FORMAT) as tar:
        dirs = set()
        for p in send:
            d = os.path.dirname(p)
            while d and d not in dirs:
                dirs.add(d)
                d = os.path.dirname(d)
        for d in sorted(dirs):
            info = tarfile.TarInfo(d)
            info.type, info.mode = tarfile.DIRTYPE, 0o755
            tar.addfile(info)
        for p in send:
            m, data = root[origin[p]]
            info = tarfile.TarInfo(p)
            info.mode, info.uid, info.gid, info.mtime = m.mode, m.uid, m.gid, m.mtime
            info.uname, info.gname = "", ""
            if m.isfile():
                info.size = len(data)
                tar.addfile(info, io.BytesIO(data))
            else:
                info.type, info.linkname = tarfile.SYMTYPE, m.linkname
                tar.addfile(info)

    # What the unit gets, in one tarball: the payload, the lists, boot files
    boot_send = []
    if kernel:
        boot_send.append((trial_name, boot[kernel_name]))
        if dtb in boot_changed:
            boot_send.append(("try.dtb", boot[dtb]))
    if good_name in boot_changed:
        boot_send.append((good_name, boot[good_name]))
    if script_name in boot_changed:
        boot_send.append((script_name, boot[script_name]))

    def add(tar, name, data):
        info = tarfile.TarInfo(name)
        info.size, info.mode = len(data), 0o644
        tar.addfile(info, io.BytesIO(data))

    lines = lambda items: "".join(i + "\n" for i in items).encode()
    with open(os.path.join(work, "new.files"), "rb") as f:
        new_files = f.read()
    with tarfile.open(os.path.join(work, "bundle.tar"), "w", format=tarfile.GNU_FORMAT) as tar:
        add(tar, "payload.tar", payload.getvalue())
        add(tar, "changed", lines(send))
        add(tar, "removed", lines(removed))
        add(tar, "allowed", lines(allowed))
        add(tar, "files", new_files)
        add(tar, "versions", lines(versions))
        add(tar, "mkdirs", lines(mkdirs))
        if boot_send:
            info = tarfile.TarInfo("boot")
            info.type, info.mode = tarfile.DIRTYPE, 0o755
            tar.addfile(info)
        for name, host in boot_send:
            with open(host, "rb") as f:
                add(tar, "boot/" + name, f.read())

    with open(os.path.join(work, "plan.summary"), "w") as f:
        f.write("changed=%d\nremoved=%d\nmkdirs=%d\nkernel=%d\nboot=%s\nallowed=%s\n" % (
            len(changed), len(removed), len(mkdirs), int(kernel),
            ",".join(n for n, _ in boot_send),
            ",".join(allowed)))
    print("push: %d changed (%d protected, allowed), %d to remove, %d new directories, kernel trial: %s%s" % (
        len(changed), len(allowed), len(removed), len(mkdirs),
        "yes" if kernel else "no",
        (", boot files: " + " ".join(n for n, _ in boot_send)) if boot_send else ""))
    for p in changed[:40]:
        print("  + " + p)
    if len(changed) > 40:
        print("  ... and %d more" % (len(changed) - 40))
    for p in removed:
        print("  - " + p)
    for d in mkdirs:
        print("  / " + d.split(" ", 1)[1])


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    cmd, output, work = sys.argv[1:4]
    if cmd == "manifest":
        cmd_manifest(output, work)
    elif cmd == "plan":
        allow, userspace, args = set(), False, sys.argv[4:]
        while args:
            if args[0] == "--allow" and len(args) > 1:
                allow.add(args[1].lstrip("/"))
                args = args[2:]
            elif args[0] == "--userspace":
                userspace = True
                args = args[1:]
            else:
                sys.exit("push-prep: unknown argument %s" % args[0])
        cmd_plan(output, work, allow, userspace)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
