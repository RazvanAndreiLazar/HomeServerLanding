#!/usr/bin/env python3
"""Lists a folder tree with everything a backup has to keep, one JSON line per entry, sorted:
type, permissions, owner, modification time, size and SHA-256 of files, link targets, user
extended attributes, hard links between files of the tree, device numbers. Two trees hold the
same data when their listings are the same, so `diff` of two listings shows what differs.

    manifest.py ROOT [--exclude REL]... [--ignore-mtime REL]...

--exclude leaves out REL (relative to ROOT) and everything under it. --ignore-mtime keeps REL but
doesn't list its modification time. Access and change times are never listed: reading a file
changes the first, restoring one the second.
"""
import argparse
import hashlib
import json
import os
import stat
import sys

KINDS = [
    (stat.S_ISREG, "file"), (stat.S_ISDIR, "dir"), (stat.S_ISLNK, "symlink"),
    (stat.S_ISFIFO, "fifo"), (stat.S_ISSOCK, "socket"), (stat.S_ISCHR, "chardev"),
    (stat.S_ISBLK, "blockdev"),
]


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("root")
    p.add_argument("--exclude", action="append", default=[])
    p.add_argument("--ignore-mtime", action="append", default=[])
    a = p.parse_args()

    root = a.root.rstrip("/") or "/"
    excluded = {e.strip("/") for e in a.exclude}
    no_mtime = {e.strip("/") or "." for e in a.ignore_mtime}
    first_link = {}
    lines = []

    def walk(rel):
        full = os.path.join(root, rel) if rel else root
        st = os.lstat(full)
        kind = next(name for test, name in KINDS if test(st.st_mode))
        e = {"path": rel or ".", "type": kind, "mode": oct(stat.S_IMODE(st.st_mode)),
             "uid": st.st_uid, "gid": st.st_gid}
        if e["path"] not in no_mtime:
            e["mtime"] = st.st_mtime_ns
        if kind == "file":
            e["size"] = st.st_size
            e["sha256"] = sha256(full)
            if st.st_nlink > 1:
                first = first_link.setdefault((st.st_dev, st.st_ino), e["path"])
                if first != e["path"]:
                    e["hardlink_of"] = first
        elif kind == "symlink":
            e["target"] = os.readlink(full)
        elif kind in ("chardev", "blockdev"):
            e["rdev"] = [os.major(st.st_rdev), os.minor(st.st_rdev)]
        xattrs = {}
        for name in sorted(os.listxattr(full, follow_symlinks=False)):
            if name.startswith("user."):
                xattrs[name] = os.getxattr(full, name, follow_symlinks=False).hex()
        if xattrs:
            e["xattrs"] = xattrs
        lines.append(json.dumps(e, sort_keys=True))
        if kind == "dir":
            for name in sorted(os.listdir(full)):
                child = f"{rel}/{name}" if rel else name
                if child not in excluded:
                    walk(child)

    if not os.path.lexists(root):
        sys.exit(f"manifest.py: {root} doesn't exist")
    walk("")
    lines.sort()
    sys.stdout.write("".join(line + "\n" for line in lines))


if __name__ == "__main__":
    main()
