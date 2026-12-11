#!/usr/bin/env python3
"""Mock data for the server-backup tests.

    mock_data.py server BASE                 a small server under BASE (srv/data, home, etc, root)
    mock_data.py sqlite DB [options]         an SQLite database with an `items` table
    mock_data.py app DIR DB...               an app holding DBs open with rows still in the WAL:
                                             touches DIR/ready, then waits until killed
    mock_data.py writer DIR DB               writes rows into DB until DIR/stop appears; touches
                                             DIR/ready after the first 200
    mock_data.py lock DIR DB SECONDS         holds an exclusive lock on DB for SECONDS
    mock_data.py pg-dump FILE [options]      text like pg_dumpall prints

All content is pseudo-random from fixed seeds, so every run builds the same files.
"""
import argparse
import os
import random
import sqlite3
import sys
import time

DAY = 86400 * 10**9


def write(path, data, mode=0o644, uid=0, gid=0, mtime=None):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)
    os.chown(path, uid, gid)
    os.chmod(path, mode)
    if mtime is not None:
        os.utime(path, ns=(mtime, mtime))


def mkdir(path, mode=0o755, uid=0, gid=0):
    os.makedirs(path, exist_ok=True)
    os.chown(path, uid, gid)
    os.chmod(path, mode)


def rnd(seed, size):
    return random.Random(seed).randbytes(size)


def text(seed, lines=20):
    r = random.Random(seed)
    words = ["alpha", "beta", "gamma", "delta", "photo", "server", "backup", "über", "日本", "ß"]
    return ("\n".join(" ".join(r.choice(words) for _ in range(r.randint(1, 12)))
                      for _ in range(lines)) + "\n").encode()


# --- SQLite ---------------------------------------------------------------------------------

def connect(db, journal):
    con = sqlite3.connect(db, isolation_level=None, timeout=30)
    con.execute(f"PRAGMA journal_mode={journal}")
    con.execute("PRAGMA wal_autocheckpoint=0")
    con.execute("CREATE TABLE IF NOT EXISTS items (id INTEGER PRIMARY KEY, name TEXT, data BLOB)")
    return con


def insert(con, start, count, seed):
    r = random.Random(seed + start)
    con.execute("BEGIN")
    for i in range(start, start + count):
        con.execute("INSERT INTO items (id, name, data) VALUES (?, ?, ?)",
                    (i, f"item {i} ’", r.randbytes(r.randint(1, 4000))))
    con.execute("COMMIT")


def make_db(db, rows=300, journal="wal", seed=1, uid=0, gid=0, mode=0o644):
    """A database with `rows` rows, all written into the main file (no WAL left)."""
    os.makedirs(os.path.dirname(db), exist_ok=True)
    con = connect(db, journal)
    insert(con, 1, rows, seed)
    con.close()
    os.chown(db, uid, gid)
    os.chmod(db, mode)


def cmd_sqlite(a):
    make_db(a.db, a.rows, a.journal, a.seed, a.uid, a.gid, int(a.mode, 8))
    if a.wal_rows:
        # Rows only in the WAL, as after a crash or while the app runs: exit without closing.
        con = connect(a.db, "wal")
        insert(con, a.rows + 1, a.wal_rows, a.seed)
        for suffix in ("-wal", "-shm"):
            os.chown(a.db + suffix, a.uid, a.gid)
            os.chmod(a.db + suffix, int(a.mode, 8))
        sys.stdout.flush()
        os._exit(0)


def cmd_app(a):
    cons = []
    for db in a.dbs:
        con = connect(db, "wal")
        count = con.execute("SELECT count(*) FROM items").fetchone()[0]
        insert(con, count + 1, 50, 7)
        cons.append(con)
    open(os.path.join(a.dir, "ready"), "w").close()
    while True:
        time.sleep(3600)


def cmd_writer(a):
    con = connect(a.db, "wal")
    con.execute("PRAGMA wal_autocheckpoint=1000")
    n = con.execute("SELECT count(*) FROM items").fetchone()[0]
    insert(con, n + 1, 200, 3)
    n += 200
    open(os.path.join(a.dir, "ready"), "w").close()
    while not os.path.exists(os.path.join(a.dir, "stop")):
        insert(con, n + 1, 5, 3)
        n += 5
        time.sleep(0.002)
    con.close()
    with open(os.path.join(a.dir, "rows"), "w") as f:
        f.write(str(n))


def cmd_lock(a):
    con = sqlite3.connect(a.db, isolation_level=None)
    con.execute("BEGIN EXCLUSIVE")
    con.execute("INSERT INTO items (name, data) VALUES ('written under the lock', x'00')")
    open(os.path.join(a.dir, "locked"), "w").close()
    time.sleep(a.seconds)
    con.execute("COMMIT")
    con.close()


# --- PostgreSQL dump --------------------------------------------------------------------------

def cmd_pg_dump(a):
    r = random.Random(a.seed)
    out = ["--", "-- PostgreSQL database cluster dump", "--", "",
           "SET default_transaction_read_only = off;", "SET client_encoding = 'UTF8';", "",
           "DROP DATABASE IF EXISTS app;", "DROP ROLE IF EXISTS app;",
           "CREATE ROLE app;", "CREATE DATABASE app WITH OWNER = app;", "\\connect app", "",
           "COPY public.assets (id, path, checksum, note) FROM stdin;"]
    size, i = 0, 0
    while size < a.kb * 1024:
        i += 1
        line = f"{i}\t/photos/{r.getrandbits(64):x}.jpg\t{r.randbytes(20).hex()}\tnote ü {i}"
        out.append(line)
        size += len(line) + 1
    out.append("\\.")
    if not a.incomplete:
        out += ["", "--", "-- PostgreSQL database cluster dump complete", "--", ""]
    with open(a.file, "w") as f:
        f.write("\n".join(out) + "\n")


# --- the mock server ---------------------------------------------------------------------------

def cmd_server(a):
    base = a.base
    data, home, etc, root = (os.path.join(base, p) for p in ("srv/data", "home", "etc", "root"))
    old = 978307200 * 10**9 + 123456789          # 2001-01-01, with nanoseconds

    # /srv/data (Btrfs): photos, cloud files, app data, media
    d = data
    write(f"{d}/photos/2024/IMG_0001.jpg", rnd(1, 3 << 20), mtime=old)
    write(f"{d}/photos/2024/IMG_0002.jpg", rnd(2, 1 << 20))
    write(f"{d}/photos/Vacation 2023/beach – sunset ☀.jpg", rnd(3, 200_000))
    write(f"{d}/photos/cache/thumb.jpg", rnd(4, 5000))          # "cache", but not a left-out one
    mkdir(f"{d}/opencloud/users/razvan", 0o700, 1000, 1000)
    write(f"{d}/opencloud/users/razvan/files/report.pdf", rnd(5, 70_000), 0o600, 1000, 1000)
    write(f"{d}/opencloud/users/razvan/files/big.bin", rnd(6, 12 << 20), 0o600, 1000, 1000)
    mkdir(f"{d}/vaultwarden", 0o700)
    write(f"{d}/vaultwarden/rsa_key.pem", text(7), 0o600)
    mkdir(f"{d}/vaultwarden/attachments", 0o700)
    write(f"{d}/media/series/ep01.mkv", rnd(8, 2 << 20), 0o644, 1000, 100)
    film = f"{d}/media/movies/film.mkv"
    write(film, rnd(9, 1 << 20), 0o644, 1000, 100)
    with open(film, "r+b") as f:                                 # sparse: a hole of 20 MB
        f.seek(21 << 20)
        f.write(rnd(10, 4096))
    os.link(film, f"{d}/media/movies/film (hard link).mkv")
    write(f"{d}/immich/library/upload/a.jpg", rnd(11, 50_000), 0o644, 1000, 1000)
    mkdir(f"{d}/immich/postgres", 0o700, 999, 999)               # raw PostgreSQL folder
    write(f"{d}/immich/postgres/PG_VERSION", b"16\n", 0o600, 999, 999)
    write(f"{d}/immich/postgres/base/1/1259", rnd(12, 8192), 0o600, 999, 999)
    write(f"{d}/jellyfin/config/system.xml", text(13), 0o644, 1000, 1000)
    write(f"{d}/jellyfin/cache/images/x.jpg", rnd(14, 3000))      # left out: jellyfin/cache

    m = f"{d}/misc"
    write(f"{m}/with\nnewline.txt", b"newline in the name\n")
    write(f"{m}/-leading-dash", b"dash\n")
    write(f"{m}/glob[1]*?.txt", b"glob characters\n")
    write(f"{m}/$HOME literal.txt", b"dollar\n")
    write(f"{m}/back\\slash 'quote' \"double\".txt", b"quotes\n")
    write(f"{m}/empty.txt", b"")
    mkdir(f"{m}/empty dir")
    write(f"{m}/deep/a/b/c/d/e/f/g/h/i/j/file.txt", b"deep\n")
    write(f"{m}/script.sh", b"#!/bin/sh\necho hi\n", 0o755)
    write(f"{m}/setuid", b"x", 0o4755)
    mkdir(f"{m}/shared", 0o2775, 0, 100)
    write(f"{m}/shared/doc.txt", b"group\n", 0o664, 1001, 100)
    mkdir(f"{m}/tmp", 0o1777)
    write(f"{m}/future.txt", b"future\n", mtime=4102444800 * 10**9 + 1)   # 2100
    write(f"{m}/xattr.txt", b"has extended attributes\n")
    os.setxattr(f"{m}/xattr.txt", "user.comment", "Ünïcode comment".encode())
    os.setxattr(f"{m}/xattr.txt", "user.binary", bytes(range(256)))
    os.mkfifo(f"{m}/pipe")
    os.symlink("script.sh", f"{m}/link-relative")
    os.symlink(f"{d}/photos/2024/IMG_0002.jpg", f"{m}/link-absolute")
    os.symlink("does/not/exist", f"{m}/link-dangling")
    os.symlink("../photos", f"{m}/link-to-dir")

    # Left out by excludes.txt or --exclude-caches
    write(f"{d}/.cache/thing", b"cache\n")
    write(f"{d}/.Trash-1000/files/old.txt", b"trash\n")
    write(f"{d}/lost+found/#1234", b"orphan\n")
    write(f"{d}/cachedir/CACHEDIR.TAG", b"Signature: 8a477f597d28d172789f06886806bc55\n")
    write(f"{d}/cachedir/junk.bin", rnd(15, 10_000))

    # /home (ext4): home folders, git repositories, SQLite apps, Docker's storage
    mkdir(f"{home}/razvan", 0o700, 1000, 1000)
    h = f"{home}/razvan"
    write(f"{h}/.bashrc", text(20), 0o644, 1000, 1000)
    mkdir(f"{h}/.ssh", 0o700, 1000, 1000)
    write(f"{h}/.ssh/id_ed25519", text(21), 0o600, 1000, 1000)
    write(f"{h}/Documents/notes.txt", text(22), 0o644, 1000, 1000)
    write(f"{h}/.cache/pip/wheel.whl", rnd(23, 2000), 0o644, 1000, 1000)
    write(f"{h}/.vscode-server/bin/node", rnd(24, 2000), 0o755, 1000, 1000)
    write(f"{h}/git/HomeServerLanding/.env", b"SECRET=hunter2\n", 0o600, 1000, 1000)
    write(f"{h}/git/HomeServerLanding/README.md", text(25), 0o644, 1000, 1000)
    make_db(f"{h}/git/HomeServerLanding/gateway/authelia/db.sqlite3", 120, seed=26,
            uid=1000, gid=1000, mode=0o600)
    write(f"{h}/git/tripjournal/pgdata/keep.txt", b"next to the raw folder\n", 0o644, 999, 999)
    mkdir(f"{h}/git/tripjournal/pgdata/18/docker", 0o700, 999, 999)
    write(f"{h}/git/tripjournal/pgdata/18/docker/PG_VERSION", b"18\n", 0o600, 999, 999)
    mkdir(f"{h}/mnt")
    mkdir(f"{home}/family", 0o750, 1001, 1001)
    write(f"{home}/family/Pictures/kid.jpg", rnd(27, 400_000), 0o640, 1001, 1001)

    a_ = f"{home}/srv/app_dbs"
    make_db(f"{a_}/jellyfin/data/jellyfin.db", 400, seed=30, uid=1000, gid=1000)
    make_db(f"{a_}/jellyfin/data/library.db", 250, seed=31, uid=1000, gid=1000)
    write(f"{a_}/jellyfin/config/system.xml", text(32), 0o644, 1000, 1000)
    make_db(f"{a_}/kuma/kuma.db", 150, journal="delete", seed=33, uid=1000, gid=1000, mode=0o640)
    make_db(f"{a_}/other/name with spaces.sqlite", 20, journal="delete", seed=34)
    make_db(f"{a_}/other/data.sqlitedb", 20, journal="delete", seed=35)    # not a copied name
    write(f"{a_}/other/notadb.db", b"just text, named .db\n")
    write(f"{a_}/other/empty.db", b"")

    write(f"{home}/docker/overlay2/l/abc", rnd(40, 1000))
    write(f"{home}/docker/volumes/caddy_data/_data/key", rnd(41, 100), 0o600)
    write(f"{home}/containerd/io.containerd.content.v1.content/blobs/x", rnd(42, 1000))

    # /etc and /root
    write(f"{etc}/hostname", b"home\n")
    write(f"{etc}/fstab", text(50))
    write(f"{etc}/ssh/ssh_host_ed25519_key", text(51), 0o600)
    os.makedirs(f"{etc}/systemd/system/timers.target.wants")
    os.symlink("/etc/systemd/system/server-backup.timer",
               f"{etc}/systemd/system/timers.target.wants/server-backup.timer")
    mkdir(f"{root}/.ssh", 0o700)
    write(f"{root}/.ssh/authorized_keys", text(52), 0o600)
    write(f"{root}/.bash_history", text(53), 0o600)


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(required=True)

    s = sub.add_parser("server")
    s.add_argument("base")
    s.set_defaults(func=cmd_server)

    s = sub.add_parser("sqlite")
    s.add_argument("db")
    s.add_argument("--rows", type=int, default=300)
    s.add_argument("--wal-rows", type=int, default=0)
    s.add_argument("--journal", default="wal")
    s.add_argument("--seed", type=int, default=1)
    s.add_argument("--uid", type=int, default=0)
    s.add_argument("--gid", type=int, default=0)
    s.add_argument("--mode", default="644")
    s.set_defaults(func=cmd_sqlite)

    s = sub.add_parser("app")
    s.add_argument("dir")
    s.add_argument("dbs", nargs="+")
    s.set_defaults(func=cmd_app)

    s = sub.add_parser("writer")
    s.add_argument("dir")
    s.add_argument("db")
    s.set_defaults(func=cmd_writer)

    s = sub.add_parser("lock")
    s.add_argument("dir")
    s.add_argument("db")
    s.add_argument("seconds", type=float)
    s.set_defaults(func=cmd_lock)

    s = sub.add_parser("pg-dump")
    s.add_argument("file")
    s.add_argument("--seed", type=int, default=1)
    s.add_argument("--kb", type=int, default=300)
    s.add_argument("--incomplete", action="store_true")
    s.set_defaults(func=cmd_pg_dump)

    a = p.parse_args()
    a.func(a)


if __name__ == "__main__":
    main()
