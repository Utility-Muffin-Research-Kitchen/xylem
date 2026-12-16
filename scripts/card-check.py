#!/usr/bin/env python3
"""Reads back a card image the way the boot ROM, SPL, U-Boot and the kernel
will, and says what it finds. Supports the RG DS Plus and the MLP1 (mainline
chain).

    scripts/card-check.py CARD.img BOARD_DIR

BOARD_DIR is the board's folder (buildroot/board/BOARD): its genimage.cfg gives
the expected partition table, and its bootloader/ holds the two boot-loader files
the build put on the card. Needs mtools, lz4, debugfs and e2fsck on PATH (run via
`make BOARD=BOARD card-check`).
"""
import binascii
import os
import re
import struct
import subprocess
import sys
import tempfile
import uuid
import zlib

SECTOR = 512
MIB = 1024 * 1024
IDBLOADER_SECTOR = 64
UBOOT_OFFSET = 8 * MIB
HIDDEN = 1 << 62
NO_AUTOMOUNT = 1 << 63
FAT_TYPE = uuid.UUID("EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")
LINUX_TYPE = uuid.UUID("0FC63DAF-8483-4772-8E79-3D69D8477DE4")

failures = []


def ok(text):
    print("ok    " + text)


def bad(text):
    print("FAIL  " + text)
    failures.append(text)


def check(condition, text):
    (ok if condition else bad)(text)
    return condition


def read_at(card, offset, length):
    card.seek(offset)
    data = card.read(length)
    if len(data) != length:
        raise SystemExit("the card image ends before byte %d" % (offset + length))
    return data


def read_gpt(card, header_sector):
    """The table a GPT header at header_sector describes: (partitions, first_usable_lba)."""
    header = read_at(card, header_sector * SECTOR, SECTOR)
    if header[:8] != b"EFI PART":
        return None
    header_size, header_crc = struct.unpack("<II", header[12:20])
    if binascii.crc32(header[:16] + bytes(4) + header[20:header_size]) != header_crc:
        return None
    first_usable, _ = struct.unpack("<QQ", header[40:56])
    table_sector, entry_count, entry_size, table_crc = struct.unpack("<QIII", header[72:92])
    table = read_at(card, table_sector * SECTOR, entry_count * entry_size)
    if binascii.crc32(table) != table_crc:
        return None
    partitions = []
    for index in range(entry_count):
        entry = table[index * entry_size:(index + 1) * entry_size]
        if entry[:16] == bytes(16):
            continue
        first, last, flags = struct.unpack("<QQQ", entry[32:56])
        partitions.append({
            "number": index + 1,
            "type": uuid.UUID(bytes_le=entry[:16]),
            "uuid": uuid.UUID(bytes_le=entry[16:32]),
            "start": first * SECTOR,
            "size": (last - first + 1) * SECTOR,
            "flags": flags,
            "name": entry[56:].decode("utf-16le").rstrip("\0"),
        })
    return partitions, first_usable


def run(*command):
    return subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def fat_file(card_path, partition, name, folder):
    """A file of the FAT copied out, or None if it isn't there."""
    target = os.path.join(folder, name.lstrip("/"))
    done = run("mcopy", "-n", "-i", "%s@@%d" % (card_path, partition["start"]), "::" + name, target)
    if done.returncode != 0:
        return None
    with open(target, "rb") as stream:
        return stream.read()


def script_text(image):
    """A U-Boot script image's text, or None if its header or checksums are off."""
    if len(image) < 72:
        return None
    magic, header_crc, _, size, _, _, data_crc = struct.unpack(">IIIIIII", image[:28])
    kind = image[30]
    header = image[:4] + bytes(4) + image[8:64]
    if magic != 0x27051956 or kind != 6 or zlib.crc32(header) != header_crc:
        return None
    data = image[64:64 + size]
    if len(data) != size or zlib.crc32(data) != data_crc:
        return None
    first_length, = struct.unpack(">I", data[:4])
    return data[8:8 + first_length].decode("ascii", "replace")


def ext4(card_path, partition):
    return "%s?offset=%d" % (card_path, partition["start"])


def root_has(card_path, partition, path):
    """What debugfs says of a path in an ext4 partition: its type, or None."""
    done = run("debugfs", "-R", "stat " + path, ext4(card_path, partition))
    found = re.search(r"Type: (\w+(?: \w+)?)\s+Mode:\s+(\d+)", done.stdout.decode())
    return (found.group(1), int(found.group(2), 8)) if found else None


def root_text(card_path, partition, path):
    done = run("debugfs", "-R", "cat " + path, ext4(card_path, partition))
    return done.stdout.decode("utf-8", "replace")


def parse_size(text):
    text = text.strip().strip('"')
    units = {"K": 1024, "M": 1024 ** 2, "G": 1024 ** 3}
    if text and text[-1] in units:
        return int(text[:-1]) * units[text[-1]]
    return int(text)


def expected_layout(board_dir):
    """Expected in-table partitions (with offset, size, uuid) from genimage.cfg."""
    cfg_path = os.path.join(board_dir, "genimage.cfg")
    with open(cfg_path, "r", encoding="utf-8") as stream:
        lines = stream.readlines()
    depth = 0
    top_image = None
    image_sizes = {}
    current = None
    in_table = True
    partitions = []
    for raw in lines:
        line = re.sub(r"#.*", "", raw).strip()
        if not line:
            continue
        if depth == 0:
            match = re.match(r"image\s+(\S+)\s*\{$", line)
            if match:
                top_image = match.group(1)
                depth = 1
            continue
        if top_image != "sdcard.img":
            if depth == 1:
                match = re.match(r"size\s*=\s*(\S+)$", line)
                if match:
                    image_sizes[top_image] = parse_size(match.group(1))
            depth += line.count("{") - line.count("}")
            if depth <= 0:
                top_image = None
                depth = 0
            continue
        if depth == 1:
            match = re.match(r"partition\s+(\S+)\s*\{$", line)
            if match:
                current = {"name": match.group(1)}
                in_table = True
        elif depth == 2 and current is not None:
            if re.match(r'in-partition-table\s*=\s*"?false"?\b', line):
                in_table = False
            elif match := re.match(r"offset\s*=\s*(\S+)$", line):
                current["offset"] = parse_size(match.group(1))
            elif match := re.match(r"size\s*=\s*(\S+)$", line):
                current["size"] = parse_size(match.group(1))
            elif match := re.match(r'partition-uuid\s*=\s*"([^"]+)"$', line):
                current["uuid"] = uuid.UUID(match.group(1))
            elif match := re.match(r'image\s*=\s*"([^"]+)"$', line):
                current["image"] = match.group(1)
        depth += line.count("{") - line.count("}")
        if depth == 1 and current is not None:
            if in_table:
                if "size" not in current and current.get("image") in image_sizes:
                    current["size"] = image_sizes[current["image"]]
                partitions.append(current)
            current = None
        if depth <= 0:
            top_image = None
            depth = 0
    return partitions


def rootfs_config_size(board_dir):
    board = os.path.basename(board_dir)
    cfg_path = os.path.join(board_dir, board + ".config")
    if os.path.isfile(cfg_path):
        with open(cfg_path, "r", encoding="utf-8") as stream:
            match = re.search(r'^BR2_TARGET_ROOTFS_EXT2_SIZE="([^"]+)"', stream.read(), re.M)
        if match:
            return parse_size(match.group(1))
    return 1024 * MIB


def check_card(card_path, board_dir):
    board = os.path.basename(board_dir)
    card_size = os.path.getsize(card_path)
    with open(card_path, "rb") as card:
        print("%s: %d bytes (%.1f MiB)" % (card_path, card_size, card_size / MIB))

        # The partition table
        primary_gpt = read_gpt(card, 1)
        backup_gpt = read_gpt(card, card_size // SECTOR - 1)
        if not check(primary_gpt is not None, "the partition table at the card's start reads, with its checksums"):
            return
        primary, primary_first = primary_gpt
        check(backup_gpt is not None, "its copy at the image's end reads, with its checksums")
        if backup_gpt is not None:
            backup, backup_first = backup_gpt
            check(backup == primary, "both copies list the same partitions")
        else:
            backup_first = 0
        check(primary_first == 34 and backup_first == 34,
              "first usable LBA is 34 in both headers (primary %d, backup %d)" % (primary_first, backup_first))
        layout = expected_layout(board_dir)
        expected = [p["name"] for p in layout]
        layout_by_name = {p["name"]: p for p in layout}
        names = [p["name"] for p in primary]
        if not check(expected and names == expected,
                     "partitions: %s" % ", ".join(names) if names == expected
                     else "partitions: %s (expected %s)" % (", ".join(names), ", ".join(expected))):
            return
        by_name = {p["name"]: p for p in primary}
        if not check({"xylem-boot", "rootfs", "data"}.issubset(by_name),
                     "has xylem-boot, rootfs and data partitions"):
            return
        boot = by_name["xylem-boot"]
        root = by_name["rootfs"]
        data = by_name["data"]
        uboot = by_name.get("uboot")

        exp_boot = layout_by_name["xylem-boot"]
        exp_root = layout_by_name["rootfs"]
        exp_data = layout_by_name["data"]
        exp_boot_start = exp_boot.get("offset", 16 * MIB)
        exp_boot_size = exp_boot.get("size", 64 * MIB)
        exp_root_start = exp_root.get("offset", exp_boot_start + exp_boot_size)
        exp_root_size = exp_root.get("size") or rootfs_config_size(board_dir)
        exp_data_start = exp_data.get("offset", exp_root_start + exp_root_size)
        exp_data_size = exp_data.get("size", 256 * MIB)

        if uboot is not None:
            exp_uboot = layout_by_name["uboot"]
            uboot_num = expected.index("uboot") + 1
            exp_uboot_start = exp_uboot.get("offset", UBOOT_OFFSET)
            exp_uboot_size = exp_uboot.get("size", 8 * MIB)
            uboot_uuid_ok = "uuid" not in exp_uboot or uboot["uuid"] == exp_uboot["uuid"]
            check(uboot["number"] == uboot_num and uboot["start"] == exp_uboot_start and
                  uboot["size"] == exp_uboot_size and uboot["flags"] == 0 and uboot_uuid_ok,
                  "uboot is partition %d, at %d MiB, %d MiB, without attributes (stock's SPL reads it)" %
                  (uboot_num, exp_uboot_start // MIB, exp_uboot_size // MIB))
        boot_uuid_ok = "uuid" not in exp_boot or boot["uuid"] == exp_boot["uuid"]
        check(boot["number"] == 1 and boot["type"] == FAT_TYPE and
              boot["start"] == exp_boot_start and boot["size"] == exp_boot_size and boot_uuid_ok,
              "%s is partition 1, the one U-Boot's boot command reads, at %d MiB, %d MiB" %
              (boot["name"], boot["start"] // MIB, boot["size"] // MIB))
        root_uuid_ok = "uuid" not in exp_root or root["uuid"] == exp_root["uuid"]
        data_uuid_ok = "uuid" not in exp_data or data["uuid"] == exp_data["uuid"]
        check(root["type"] == LINUX_TYPE and root["start"] == exp_root_start and
              root["size"] == exp_root_size and root_uuid_ok and
              data["type"] == LINUX_TYPE and data["start"] == exp_data_start and
              data["size"] == exp_data_size and data_uuid_ok,
              "rootfs %d MiB at %d MiB, data %d MiB at %d MiB" %
              (root["size"] // MIB, root["start"] // MIB, data["size"] // MIB, data["start"] // MIB))
        check(all(p["flags"] & HIDDEN and p["flags"] & NO_AUTOMOUNT for p in (boot, root, data)),
              "%s, rootfs and data are hidden and not mounted by Windows" % boot["name"])
        check(data["start"] + data["size"] == max(p["start"] + p["size"] for p in primary),
              "data is the last partition: the first boot adds the games partition after it")

        # The boot loader
        for name, offset, limit, limit_name in (
                ("idbloader.img", IDBLOADER_SECTOR * SECTOR, UBOOT_OFFSET, "u-boot.itb at 8 MiB"),
                ("u-boot.itb", UBOOT_OFFSET, boot["start"], "the boot partition")):
            path = os.path.join(board_dir, "bootloader", name)
            with open(path, "rb") as stream:
                wanted = stream.read()
            check(read_at(card, offset, len(wanted)) == wanted,
                  "%s at byte %d is the board's own, byte for byte (%d bytes)" % (name, offset, len(wanted)))
            check(offset + len(wanted) <= limit, "%s ends before %s" % (name, limit_name))
            if uboot is not None and name == "u-boot.itb":
                check(offset + len(wanted) <= uboot["start"] + uboot["size"], "u-boot.itb fits in the uboot partition")
        check(read_at(card, IDBLOADER_SECTOR * SECTOR, 4) == b"RKNS", "the first stage has the boot ROM's mark (RKNS)")
        check(read_at(card, UBOOT_OFFSET, 4) == b"\xd0\x0d\xfe\xed", "u-boot.itb is a FIT")

        with tempfile.TemporaryDirectory() as folder:
            # The FAT and the boot scripts
            scripts = {}
            for name in ("/boot.scr", "/boot.good.scr"):
                image = fat_file(card_path, boot, name, folder)
                text = script_text(image) if image else None
                check(text is not None, "%s is on the FAT, its header and checksums right" % name)
                scripts[name] = (image, text)
            main_image, main_text = scripts["/boot.scr"]
            check(main_image is not None and main_image == scripts["/boot.good.scr"][0],
                  "both are the same script: a fresh card falls back to what it boots")
            if main_text is None:
                return
            with open(os.path.join(board_dir, "boot.cmd"), "r", encoding="utf-8") as stream:
                expected_cmd = stream.read()
            check(main_text.rstrip("\0") == expected_cmd,
                  "/boot.scr matches %s/boot.cmd" % board)

            # A variable's first value, as on a fresh card's first boot: boot.cmd
            # names a slot's files and root through ${sdir} and ${rootuuid}, root
            # A's until /slot-b says B.
            first = {}
            for found in re.finditer(r"^setenv (\w+) (\S+)$", main_text, re.M):
                first.setdefault(found.group(1), found.group(2))

            def expand(value):
                return re.sub(r"\$\{(\w+)\}", lambda m: first.get(m.group(1), m.group(0)), value)

            def named(variable):
                found = re.search(r"^setenv %s (\S+)$" % variable, main_text, re.M)
                return expand(found.group(1)) if found else None

            kernel_name, tree_name = named("kernel"), named("dtb")
            kernel = fat_file(card_path, boot, kernel_name, folder) if kernel_name else None
            if check(kernel is not None, "the kernel the script loads, %s, is on the FAT (%d bytes)" %
                     (kernel_name, len(kernel or b""))):
                if kernel[:4] == b"\x04\x22\x4d\x18":
                    unpacked = run("lz4", "-d", "-c", os.path.join(folder, kernel_name.lstrip("/"))).stdout
                else:
                    unpacked = kernel
                check(unpacked[56:60] == b"ARM\x64", "it's an arm64 kernel (%d bytes unpacked)" % len(unpacked))
            tree = fat_file(card_path, boot, tree_name, folder) if tree_name else None
            if check(tree is not None and tree[:4] == b"\xd0\x0d\xfe\xed",
                     "the device tree the script loads, %s, is on the FAT" % tree_name):
                model = re.search(rb"Anbernic [ -~]+|Miniloong [ -~]+", tree)
                print("      its model: %s" % (model.group(0).decode() if model else "?"))
            print("      on the FAT: %s" % ", ".join(
                run("mdir", "-b", "-i", "%s@@%d" % (card_path, boot["start"]), "::/").stdout.decode().split()))

            # The script against the card
            partuuid = re.search(r"root=PARTUUID=(\S+)", main_text)
            partuuid = expand(partuuid.group(1)) if partuuid else "?"
            check(re.fullmatch(r"[0-9a-fA-F-]{36}", partuuid) is not None and uuid.UUID(partuuid) == root["uuid"],
                  "the script's root, PARTUUID %s, is the rootfs partition" % partuuid)
            # In the commands, not the comments (which speak of init= too)
            commands = "\n".join(line for line in main_text.splitlines() if not line.lstrip().startswith("#"))
            init = re.search(r"[\" ]init=(/[^\" ]+)", commands)
            init = init.group(1) if init else "/sbin/init"

            # The root
            check(read_at(card, root["start"] + 1080, 2) == b"\x53\xef", "rootfs is an ext filesystem")
            fsck = run("e2fsck", "-f", "-n", ext4(card_path, root))
            check(fsck.returncode == 0, "e2fsck finds it clean")
            usage = re.search(r"(\d+)/(\d+) blocks", fsck.stdout.decode())
            for path in sorted({init, "/sbin/init", "/etc/inittab", "/etc/init.d/rcS"}):
                found = root_has(card_path, root, path)
                check(found is not None, "%s is in the root%s" %
                      (path, " (the init the script names)" if path == init and init != "/sbin/init" else ""))
            board_file = root_text(card_path, root, "/etc/xylem/board")
            check(re.search(r"^XYLEM_BOARD=%s$" % re.escape(board), board_file, re.M) is not None,
                  "/etc/xylem/board names this board (%s)" % board)
            os_release = root_text(card_path, root, "/usr/lib/os-release")
            pretty = re.search(r'^PRETTY_NAME="?([^"\n]*)', os_release, re.M)
            build = (re.search(r'^BUILD_ID="?([^"\n]*)', os_release, re.M) or
                     re.search(r'^VERSION_ID="?([^"\n]*)', os_release, re.M))
            print("      the root says: %s, build %s" % (pretty.group(1) if pretty else "?", build.group(1) if build else "?"))
            if usage:
                used, blocks = (int(n) for n in usage.groups())
                print("      %d MiB used of %d MiB" % (used * (root["size"] // blocks) // MIB, root["size"] // MIB))
            if root_has(card_path, root, "/etc/xylem/files") is None:
                print("      a release: no /etc/xylem/files")
                check(root_has(card_path, root, "/usr/sbin/xylem-setup") is not None,
                      "/usr/sbin/xylem-setup is in the release root")
                check(root_has(card_path, root, "/root/.ssh") is None, "no SSH key folder for root in the image")
                check(root_has(card_path, root, "/etc/init.d/S50dropbear") is None,
                      "SSH isn't started by rcS: it waits for the setup file")
            else:
                print("      a development image: /etc/xylem/files is there")

            # The data partition
            check(read_at(card, data["start"] + 1080, 2) == b"\x53\xef", "data is an ext filesystem")
            check(run("e2fsck", "-f", "-n", ext4(card_path, data)).returncode == 0, "e2fsck finds it clean")
            label = read_at(card, data["start"] + 1024 + 120, 16).rstrip(b"\0").decode()
            check(label == "data", "its label is data")


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    check_card(sys.argv[1], sys.argv[2].rstrip("/"))
    if failures:
        print("\n%d check(s) FAILED" % len(failures))
        sys.exit(1)
    print("\nevery check passed")


if __name__ == "__main__":
    main()
