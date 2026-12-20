#!/usr/bin/env python3
"""xylem-update.json: what a release on GitHub offers, for a frontend that
looks for OS updates (XYLEM-OS-1, "The release manifest"). Run by
scripts/update-out.sh after it makes an update file.

  update-json.py OUT_DIR FILE.xup CHANNEL [MIN_LEAF_FILE]

Everything about a release comes from the update files themselves: FILE.xup,
just made, says which version, build and name the release is, and every other
.xup in OUT_DIR of the same three goes in beside it. So `make update` for each
board in turn ends with one manifest that names them all, and one of another
version or build never gets in: it is named on stderr and left out.

MIN_LEAF_FILE holds the oldest Leaf this OS runs with, when it needs one. It
is committed, so every board built from one commit says the same.
"""
import hashlib
import json
import os
import re
import sys
import tarfile

MEMBERS = ["manifest", "root.ext4.gz", "kernel", "devicetree", "boot.scr"]
CHANNELS = ("stable", "beta")
# Leaf's versions: semver, with or without a pre-release
LEAF_VERSION = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?")


def die(message):
    sys.exit("update-json: " + message)


def read_xup(path):
    """The release fields and the artifact entry of one file."""
    name = os.path.basename(path)
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    try:
        with tarfile.open(path, "r:") as tar:
            if tar.getnames() != MEMBERS:
                die(f"{name}: its members aren't an update's")
            manifest = tar.extractfile("manifest").read()
    except tarfile.TarError as e:
        die(f"{name}: not an update file ({e})")
    lines = manifest.decode("utf-8").splitlines()
    if not lines or lines[0] != "xylem-update 1":
        die(f"{name}: not format 1")
    fields = dict(line.split(" ", 1) for line in lines[1:] if not line.startswith("member "))
    for key in ("board", "chain", "version", "build"):
        if not fields.get(key):
            die(f"{name}: its manifest has no {key}")
    if name != "xylem-{board}-{chain}-{version}.xup".format(**fields):
        die(f"{name}: its manifest is for {fields['board']} {fields['chain']} {fields['version']}")
    return fields, {
        "kind": "xylem_xup",
        "name": name,
        "size": os.path.getsize(path),
        "sha256": digest.hexdigest(),
        "manifest_sha256": hashlib.sha256(manifest).hexdigest(),
    }


def min_leaf_version(path):
    if not path or not os.path.exists(path):
        return None
    with open(path, encoding="ascii") as f:
        value = f.read().strip()
    if not LEAF_VERSION.fullmatch(value):
        die(f"{path} holds '{value}', not one Leaf version such as 1.0.0")
    return value


def main(out_dir, made, channel, min_leaf_file=None):
    if channel not in CHANNELS:
        die(f"CHANNEL={channel}: {' or '.join(CHANNELS)}")
    min_leaf = min_leaf_version(min_leaf_file)
    release = [read_xup(os.path.join(out_dir, made))[0].get(k) for k in ("version", "build", "name")]
    targets = {}
    for name in sorted(os.listdir(out_dir)):
        # A name that starts with a dot is a Mac's ._ file
        if not name.endswith(".xup") or name.startswith("."):
            continue
        fields, artifact = read_xup(os.path.join(out_dir, name))
        if [fields.get(k) for k in ("version", "build", "name")] != release:
            print(f"update-json: {name} is another release's ({fields['version']}, {fields['build']}); left out",
                  file=sys.stderr)
            continue
        target = {"min_leaf_version": min_leaf} if min_leaf else {}
        target["artifact"] = artifact
        targets.setdefault(fields["board"], {})[fields["chain"]] = target

    version, build, title = release
    document = {"schema": 1, "product": "xylem", "version": version, "build": build}
    if title:
        document["name"] = title
    document["channel"] = channel
    document["targets"] = targets
    path = os.path.join(out_dir, "xylem-update.json")
    with open(path + ".part", "w", encoding="utf-8") as f:
        json.dump(document, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.replace(path + ".part", path)
    boards = ", ".join(f"{b} {c}" for b in targets for c in targets[b])
    print(f"update-json: {path}: {version} ({build}), {channel}, for {boards}")


if __name__ == "__main__":
    if len(sys.argv) not in (4, 5):
        sys.exit("usage: update-json.py OUT_DIR FILE.xup CHANNEL [MIN_LEAF_FILE]")
    main(*sys.argv[1:])
