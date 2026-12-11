# Backup

Nightly backup of the whole server to the second disk (`/srv/backup`) with
[restic](https://restic.readthedocs.io/): versioned, deduplicated, encrypted, and able to check
itself. A systemd timer runs it at 04:00 and reports to an Uptime Kuma push monitor.

```
04:00  server-backup.timer → /usr/local/sbin/server-backup
  1. pg_dumpall of every running PostgreSQL container       → /srv/backup/staging/postgres/
  2. sqlite3 .backup of the SQLite databases on ext4       → /srv/backup/staging/sqlite/<path>
  3. read-only Btrfs snapshot of /srv/data                  → /srv/data/.snapshots/<date>
  4. restic backup: snapshot + staging + /home /etc …       → /srv/backup/restic
  5. retention (forget --prune), Sunday: read back 5 %
  6. Kuma push: up, or down with the first error
```

| Piece | Where |
|---|---|
| Backup script, units, defaults | `backup/` in this repository; installed by `scripts/setup.sh` |
| Installed script | `/usr/local/sbin/server-backup` |
| Settings, leave-outs | `/etc/server-backup/backup.env`, `/etc/server-backup/excludes.txt` |
| Repository password | `/etc/server-backup/restic-password` (**also keep it off the server**) |
| Repository | `/srv/backup/restic` |
| Log | `journalctl -u server-backup` |

## What is backed up, and how

A file copied while an app writes to it may be torn. Each kind of data gets a method that gives
a consistent copy without stopping the apps:

| Data | How | Restore from |
|---|---|---|
| `/srv/data` (photos, OpenCloud files, Vaultwarden, media, app data) | Btrfs snapshot: every file as of the same moment, like after a power cut, which SQLite handles | its own path |
| PostgreSQL (Immich, TripJournal, any running container with `PGDATA`) | `pg_dumpall`, checked for its end marker. The raw database folder is left out: a copy taken while PostgreSQL runs may not start | `staging/postgres/<container>.sql.gz` |
| SQLite on ext4 (`/srv/app_dbs`: Jellyfin, Kuma; the repository folders: Authelia) | `sqlite3 -readonly .backup` plus `PRAGMA quick_check`. The live file is left out; a crashed app's database that can't be read read-only is backed up as it is | `staging/sqlite/<original path>` |
| `/home` (family home folders, the git repositories with their `.env` files and secrets, `/srv/app_dbs`, which lives under `/home`) | as they are | their own paths |
| `/etc`, `/root`, `/var/lib/tailscale`, `/var/backups` (package list), `/var/spool/cron` | as they are | their own paths |

New apps are covered without changes, as long as their data is in one of these places. A new
PostgreSQL container is found by itself.

**Not backed up:** Docker's storage (images, containers, named volumes: Caddy's data, Immich's
model cache, the Beszel agent's key), Jellyfin's cache, `.cache` and `.vscode-server` folders,
trash folders. Anything important must live in a bind-mounted folder, not a named volume.

**Retention:** 7 daily, 4 weekly and 12 monthly versions. On top of that, `/srv/data` keeps the
last 7 nightly snapshots on its own disk for quick undo. Those are not a backup (same disk), and
space freed by deleting a file on `/srv/data` comes back only once the last snapshot holding it
is gone, after 7 days.

## Setup

### 1. Check the backup disk (once)

Both disks currently carry the Btrfs label `data`. Give the backup disk its own, so they can't be
mixed up:

```bash
sudo btrfs filesystem label /srv/backup backup
```

Both are mounted with `nofail`: if a disk is missing at boot, its folder stays empty on the
system disk. The backup checks that both are mount points and refuses to run otherwise.

### 2. Install

```bash
./backup/scripts/setup.sh
```

It asks for the Kuma push URL (step 4; press Enter to add it later in
`/etc/server-backup/backup.env`). The script

1. installs `restic` and `sqlite3` if missing,
2. creates `/etc/server-backup/backup.env` and `excludes.txt` from this folder's defaults, with
   `SQLITE_DIRS` set to `/srv/app_dbs` and the folder holding this repository,
3. creates a random password and the repository on `/srv/backup`,
4. installs the script and enables the timer.

Running it again keeps the settings, password and repository, and installs the current script and
units. Do that after every `git pull` that changes `backup/`.

### 3. Save the password off the server

```bash
sudo cat /etc/server-backup/restic-password
```

**Without this password the backup can't be read.** Keep it outside the server: on paper, and in
a password manager that doesn't run on this server. Vaultwarden alone isn't enough, since it is
on the server the backup is for.

### 4. Uptime Kuma push monitor

In Kuma: Add New Monitor → **Push**, name "Backup", Heartbeat Interval **90000** seconds (25 h).
Copy the push URL and put it into `KUMA_PUSH_URL` in `/etc/server-backup/backup.env` (the part
before `?` is enough). Every run reports *up*, or *down* with the first problem in the message;
if no run reports within 25 hours (timer stopped, server off, disk missing), Kuma alerts too.
See [monitoring](../docs/monitoring.md#uptime-kuma) for the notification channel.

### 5. First run

```bash
sudo systemctl start --no-block server-backup
journalctl -fu server-backup
```

The first run copies everything and takes a while; later runs only read what changed. Check the
log:

- one `ok      postgres` line per database container (`immich_postgres`, `tripjournal-db-1`),
- `ok      sqlite` lines for Jellyfin's, Kuma's and Authelia's databases,
- `ok      snapshot`, `ok      restic backup`, and at the end `done    all ok`,
- the Backup monitor in Kuma turns green.

## Day to day

```bash
systemctl list-timers server-backup.timer           # next and last run
journalctl -u server-backup -n 60                   # last run's log
sudo server-backup restic snapshots                 # versions in the backup
sudo server-backup restic stats --mode raw-data     # space used on the backup disk
sudo ls /srv/data/.snapshots                        # local undo snapshots
```

`server-backup restic …` runs restic with the backup's settings (repository, password, cache).

**Backup disk filling up.** Both disks are the same size, and the backup also holds old versions,
so it fills first. The run reports a problem once the disk is 90 % full. Then lower the
`KEEP_*` values, or uncomment `/srv/data/media` in `/etc/server-backup/excludes.txt`; the next
run's prune frees the space.

## Restore

Restore into a temporary folder first, look at it, then move things into place: a restore to
`/` overwrites without asking.

### A deleted or overwritten file on /srv/data (last 7 days)

```bash
sudo ls /srv/data/.snapshots/
sudo cp -a /srv/data/.snapshots/<date>/opencloud/<path> /srv/data/opencloud/<path>
```

### Files from the backup

```bash
sudo server-backup restic snapshots
sudo server-backup restic ls latest /srv/data/photos/immich/library | head
sudo server-backup restic restore latest --target /tmp/restore --include /srv/data/vaultwarden
# older version: use the snapshot ID from "snapshots" instead of latest
```

Then stop the app, copy the files into place (`cp -a` keeps owners) and start it again.

### A SQLite database (Jellyfin, Kuma, Authelia)

```bash
sudo server-backup restic restore latest --target /tmp/restore --include /srv/backup/staging/sqlite
sudo find /tmp/restore -type f                      # the copies, under their original paths
```

Stop the app, delete the live database's `-wal` and `-shm` files if present, copy the database
from `/tmp/restore/srv/backup/staging/sqlite/<original path>` over the live one with `cp -a`,
start the app. For Authelia, restarting it logs everyone out.

### A PostgreSQL database

Restore the dump, then load it into an empty database. Immich
([their guide](https://immich.app/docs/administration/backup-and-restore)):

```bash
sudo server-backup restic restore latest --target /tmp/restore --include /srv/backup/staging/postgres
cd apps/immich
sudo docker compose down
sudo mv <DB_DATA_LOCATION> <DB_DATA_LOCATION>.old    # keep the broken one until it works
sudo docker compose create
sudo docker start immich_postgres && sleep 10
gunzip --stdout /tmp/restore/srv/backup/staging/postgres/immich_postgres.sql.gz \
  | sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/g" \
  | sudo docker exec -i immich_postgres psql --dbname=postgres --username=<DB_USERNAME>
sudo docker compose up -d
```

Other PostgreSQL containers the same way, without the `sed` and with their `POSTGRES_USER`.
Errors about the role you are logged in as ("current user cannot be dropped", "role already
exists") are expected.

### The whole server

1. Install Debian, Docker and Tailscale as in [setup](../docs/setup.md); mount both disks
   (`/etc/fstab`).
2. `sudo apt install restic`, put the password into a file, and list the backup:
   `sudo restic -r /srv/backup/restic -p <password file> snapshots`.
3. Restore into `/tmp/restore` and move into place:
   - `/home` (repositories with their `.env` and secrets, `/srv/app_dbs`, home folders),
   - `/srv/data` if that disk was lost,
   - from `/etc` only what you need, by hand (fstab lines, `docker/daemon.json`, SSH host keys,
     users); don't copy it over a new install as a whole,
   - `/var/lib/tailscale` with `tailscaled` stopped: the server keeps its name, tags and
     services (only if the old machine is gone for good).
4. Put the SQLite copies over the live files, start the apps (`docker compose up -d` in each
   folder), load the PostgreSQL dumps as above.
5. `./backup/scripts/setup.sh` with the existing password file in place.

## Test a restore

Every few months, and after changing the backup:

```bash
sudo server-backup restic restore latest --target /tmp/rt \
  --include /srv/data/vaultwarden --include /srv/backup/staging
sudo sqlite3 /tmp/rt/srv/data/vaultwarden/db.sqlite3 'PRAGMA integrity_check;'    # ok
sudo find /tmp/rt/srv/backup/staging -name '*.db' -exec sqlite3 {} 'PRAGMA integrity_check;' \;
sudo sh -c 'gunzip -c /tmp/rt/srv/backup/staging/postgres/immich_postgres.sql.gz | tail -n 3'
sudo rm -rf /tmp/rt
```

Better still, once: restore Immich's dump into a throwaway PostgreSQL container and open it.

## Disk health (optional, recommended)

The backup notices a disk that is gone, not one that is slowly failing.

```bash
sudo apt install smartmontools btrfsmaintenance
```

- `smartd` watches the disks' S.M.A.R.T. values (`sudo smartctl -a /dev/sdX` to look by hand).
- `btrfsmaintenance` scrubs on a schedule: in `/etc/default/btrfsmaintenance` set
  `BTRFS_SCRUB_MOUNTPOINTS="/srv/data:/srv/backup"` and `BTRFS_SCRUB_PERIOD="monthly"`. A scrub
  reads every block and checks it against Btrfs's checksums. On a single disk it can't repair,
  but it tells you which files are damaged, and the backup still has them.

## Off-site copy (later)

The second disk sits in the same case: a power surge, theft, fire or malware running as root can
take both. For what can't be replaced (photos, OpenCloud, Vaultwarden, database dumps, the
repositories' secrets), add a copy somewhere else: a cloud storage bucket (Backblaze B2, a
Hetzner Storage Box, any S3) or a disk at a relative's place reachable over Tailscale
(`rest-server` or SFTP). restic copies its versions there as they are:

```bash
pw=/etc/server-backup/restic-password
sudo server-backup restic -r <offsite> init --from-repo /srv/backup/restic --from-password-file $pw --copy-chunker-params
sudo server-backup restic -r <offsite> copy --from-repo /srv/backup/restic --from-password-file $pw
```

`--copy-chunker-params` lets the copy deduplicate like the original, so only new data is sent.
Making it nightly is a few lines in `server-backup` after the retention step (a `copy` plus a
`forget` on the off-site repository, optionally leaving out `media`) and the destination's
credentials in `backup.env`.

## Tests

`tests/` runs the script against a mock server in a throwaway container: small Btrfs and ext4
disk images laid out like the server's disks, mock files of every kind, SQLite apps, PostgreSQL
containers (a fake `docker`) and a stand-in Kuma. The container sees only this folder, read-only,
and has no network. Nothing of the real server is visible to it.

```bash
./backup/tests/run.sh                        # all (about 5 minutes)
./backup/tests/run.sh sqlite.bats            # one file
./backup/tests/run.sh -f 'PostgreSQL'        # the tests whose name matches
```

The main check (`full-run.bats`): after a run every source file, folder and link is as before,
and a restore of the backup matches the source exactly (content, permissions, owners, times,
links, hard links, extended attributes) except for what is meant to be left out. The other files
cover each feature and failure: dumps that fail, damaged or busy databases, files changed during
the backup, retention, the read-back check, the local snapshots, the Kuma report, wrong settings.
Needs Docker. The container runs privileged, to mount the disk images.

## Not verified

- Snapshotting the top level of `/srv/data` (not a subvolume of its own) works in Btrfs and is
  what the script does (the tests do it on a Btrfs image); check the first run's
  `ok      snapshot` line.
- Kuma 2 can store its data in SQLite or in an embedded MariaDB. The first run's log shows
  whether a `kuma.db` was copied. If Kuma uses MariaDB instead, its folder is copied live and may
  not be consistent: stop Kuma for the backup or dump it.
- `btrfsmaintenance` setting names are from its documentation; check the file after installing.
