# Disk health

Watches the health of every disk (the system SSD and both HDDs) so a failing disk is noticed
while its data can still be copied, and reports to an Uptime Kuma push monitor. Three tools, each
catching what the others can't:

| Tool | Finds | How often |
|---|---|---|
| **smartd** (smartmontools) | What the disk itself reports: bad and pending sectors, cable errors, temperature, SSD wear; runs the disks' built-in self-tests | reads every hour; short self-test weekly, long one monthly |
| **Btrfs scrub** | Data that changed on disk without anyone writing it (silent corruption), which SMART never sees: reads every block of `/srv/data` and `/srv/backup` and checks its checksum | monthly |
| **disk-health** (this folder) | Looks at both once a day, remembers what was normal, and reports to Kuma: *down* with the problem, *up* otherwise | daily, 09:00 |

## Schedule

Each heavy job reads a whole disk for hours, so they are spread out: at most one per disk per
week, never on the same day as the backup's Sunday read-back check, and starting after the 04:00
backup.

```
every hour     smartd reads the SMART data of every disk (doesn't wake a sleeping disk)
daily 04:00    backup (server-backup.timer)
daily 09:00    disk-health check → Kuma
Wed   03:00    short self-test, every disk                       ~2 min
1st Tue 05:00  long self-test, data disk                          ~8 h
2nd Tue 05:00  long self-test, system SSD                         ~50 min
               scrub of /srv/data                                 ~15 min now, ~11 h when full
3rd Tue 05:00  long self-test, backup disk                        ~8 h
4th Tue 05:00  scrub of /srv/backup                               same
```

`disk-health schedule` prints the schedule from the settings; `sudo smartd -q showtests` lists
smartd's next self-tests.

**Load.** A self-test runs inside the disk: when an app reads or writes, the disk serves it first
and the test waits, so apps only get slightly slower while it runs. A scrub does compete with the
apps, so it is capped at `SCRUB_LIMIT` (100 MB/s, about half of what the disk can do). It waits
while the backup runs. The disks use the `mq-deadline` I/O scheduler, which ignores the "idle"
I/O priority, so the cap is what keeps a scrub in the background.

| Piece | Where |
|---|---|
| Script, units, settings template | `disk-health/` in this repository; installed by `scripts/setup.sh` |
| Installed script | `/usr/local/sbin/disk-health`, `/usr/local/lib/disk-health/smartd-alert` |
| Settings | `/etc/disk-health/disk-health.env` |
| smartd's config | `/etc/smartd.conf`, generated from the settings (Debian's original: `/etc/smartd.conf.debian`) |
| Remembered counters | `/var/lib/disk-health/` |
| Timers | `disk-health.timer` (daily check), `disk-scrub@srv-data.timer`, `disk-scrub@srv-backup.timer` |
| Logs | `journalctl -u disk-health -u 'disk-scrub@*' -u smartmontools` |

## What counts as a problem

The first check takes each disk's counters as they are as its *baseline*: a used disk often
carries old errors that say nothing about now. After that, a counter going up is a problem until
it is looked into and accepted (`sudo disk-health accept`).

| Kuma says | Means | Clears |
|---|---|---|
| `SMART overall health FAILED` | The disk says it is failing | Replace the disk |
| `Reallocated_Sector_Ct` / `Retired_Block_Count` / `Reallocated_Event_Count` rose | Sectors (SSD: blocks) went bad and were replaced by spares | `accept`, then watch: rising again means replace |
| `Current_Pending_Sector` / `Offline_Uncorrectable` / `Reported_Uncorrect` / `Reported_Uncorrectable_Errors` rose | Sectors that couldn't be read: data on them may be lost | Run a scrub (finds the files), `accept`; more of them means replace |
| `UDMA_CRC_Error_Count` rose | Transfer errors between disk and board: almost always the SATA cable | Reseat or replace the cable, `accept` |
| `Command_Timeout`, `errors in its error log` rose | The disk didn't answer in time / logged errors | Look at `smartctl -x`, `accept` |
| `Power_Cycle_Count` / `Power-Off_Retract_Count` / `Unexpect_Power_Loss_Ct` rose *while the server was running* | The disk lost power by itself | Power cable or connector, power supply. Clears by itself the next day |
| `last self-test (...) failed` | The disk's own test found a defect | Replace the disk; clears once a newer self-test passes |
| `no completed long self-test in N days` | smartd isn't running its tests (or every test got interrupted) | `systemctl status smartmontools` |
| `NN °C (limit ...)` | Too hot | Airflow, dust. Clears when cooler |
| `NN % of its rated write endurance used` | The SSD is wearing out | Plan its replacement |
| `/srv/... : the scrub of ... found errors` | Blocks whose content doesn't match their checksum | See below; `accept` once handled |
| `/srv/... : Btrfs ... rose` | Btrfs met read/write/checksum errors in normal use | As above |
| `no completed scrub in N days` | The scrub timer isn't running, or every scrub got aborted | `systemctl list-timers 'disk-scrub@*'` |
| `... is not mounted` | The disk is missing (it is mounted with `nofail`) | Check the disk and cable |

smartd alerts right away on the serious ones (health, pending sectors, failed self-test, critical
temperature, reallocations, cable errors); the daily check repeats them until they are fixed, so
a problem stays visible. If the daily check doesn't report within 25 h, Kuma alerts too.

**When a scrub finds errors.** Each disk holds one copy of its data, so a scrub can repair the
file system's own structures (kept twice) but not file contents. The kernel log names each
damaged file:

```bash
sudo journalctl -k | grep -i 'BTRFS.*\(checksum\|csum\|path:\)'
```

For `/srv/data`, restore those files from the backup (see [backup](../backup/README.md)). For
`/srv/backup`, the damage is in the restic repository: `sudo server-backup restic check
--read-data` names the damaged packs, `sudo server-backup restic repair packs <ids>` salvages them
and the next nightly backup stores the missing data again from `/srv/data`. Then
`sudo disk-health accept`.

## Setup

### 1. Uptime Kuma push monitor

In Kuma: Add New Monitor → **Push**, name "Disk health", Heartbeat Interval **90000** seconds
(25 h). Copy the push URL; setup asks for it (or put it into `KUMA_PUSH_URL` in
`/etc/disk-health/disk-health.env` later, the part before `?` is enough).

### 2. Install

```bash
./disk-health/scripts/setup.sh
```

On the first run it lists the disks it found and their schedule, and asks before writing the
settings: the disk under `/` is `system`, the disks under `/srv/data` and `/srv/backup` are `data`
and `backup`, each by its serial (`/dev/disk/by-id/...`, since the `sdX` letters change between
boots). Then it

1. installs `smartmontools`, `jq` and `curl` if missing,
2. writes `/etc/smartd.conf` from the settings, after `smartd` accepted it, and restarts smartd,
3. installs `disk-health` and enables the daily check and one scrub timer per file system,
4. runs the first check, which takes the current counters as the baseline.

Run it again after changing the settings, or after a `git pull`: it keeps the settings and
rewrites smartd's config and the timers from them.

### 3. Test the alerts

```bash
sudo ./disk-health/scripts/setup.sh --test-alert
```

smartd sends one test alert per disk through `disk-health`; Kuma's "Disk health" monitor shows
"smartd test alert from the ... disk" in its history (as *up*, so it doesn't page anyone).

### 4. First scrub

Neither file system has been scrubbed yet. While they are nearly empty this takes minutes:

```bash
sudo systemctl start --no-block disk-scrub@srv-data.service disk-scrub@srv-backup.service
journalctl -fu 'disk-scrub@*'
```

## Day to day

```bash
systemctl list-timers disk-health.timer 'disk-scrub@*'     # next and last runs
journalctl -u disk-health -n 30                            # last check
sudo disk-health                                           # check now (also reports to Kuma)
sudo disk-health accept                                    # after a problem was handled
sudo smartctl -x /dev/disk/by-id/ata-...                   # everything one disk reports
sudo smartctl -l selftest /dev/disk/by-id/ata-...          # its self-test history
sudo btrfs scrub status /srv/data                          # last scrub
sudo btrfs device stats /srv/data                          # Btrfs error counters
```

To run a long self-test now: `sudo smartctl -t long /dev/disk/by-id/ata-...` (it runs inside the
disk; `smartctl -c` shows how long it takes, `-l selftest` the result).

## Settings

`/etc/disk-health/disk-health.env` (template: [disk-health.env.example](disk-health.env.example)):
the disks and file systems with the week of their long test or scrub, the day and hour of the
tests, the scrub speed limit, temperature and wear limits, and how old a long test or scrub may
get. Run `setup.sh` after a change. A new disk: add its line to `DISKS` (and `FILESYSTEMS` for a
Btrfs file system on it) and run `setup.sh`; its first check takes its baseline.

## Tests

```bash
disk-health/tests/run.sh
```

They run in a throwaway container that sees only this folder: `smartctl`, `btrfs` and `systemctl`
are fakes answering from fixtures (SMART data modelled on this server's disks, with made-up
serials), Kuma is a stand-in, and one test runs a real scrub on a small Btrfs disk image. The
schedule tests check smartd's expressions and the timers against every day of a year.

## Notes

- Beszel can show the same SMART data as graphs: see
  [apps/beszel](../apps/beszel/README.md#smart-data-of-the-disks). Its only alert is a disk's
  overall health turning to failed; the alerts here don't depend on it.
- `e2scrub_all.timer` (Debian's ext4 check, enabled by default) only works on LVM volumes, so it
  does nothing for the SSD's partitions. The SSD is covered by SMART and its self-tests.
- smartd is told not to wake a sleeping disk, except after 24 skipped hourly reads (a day).
- The system SSD is an old Kingston V300 (SandForce): its SMART data is partly vendor-specific.
  The device statistics' wear indicator and uncorrectable-error count are the ones to watch.
