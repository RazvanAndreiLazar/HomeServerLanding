#!/usr/bin/env bats
# The daily check of the Btrfs file systems: error counters, the last scrub's result and its age.

load helpers

setup() {
    make_server
}

teardown() {
    destroy_server
}

@test "no errors, recent scrub: up, with the scrub's date" {
    run_check
    assert_status 0
    assert_line "note    $DATA: first check, its error counters are the baseline"
    assert_has "ok      $DATA: no Btrfs errors, last scrub "
    assert_has "(finished)"
}

@test "not mounted: down" {
    umount "$BACKUP"
    run_check
    assert_status 1
    assert_line "FAIL    $BACKUP is not mounted"
}

@test "new Btrfs error counts: down until accepted" {
    run_check
    set_stats "$DATA" corruption_errs 3
    run_check
    assert_status 1
    assert_line "FAIL    $DATA: Btrfs corruption_errs rose from 0 to 3"
    run_check accept
    assert_status 0
    run_check
    assert_status 0
}

@test "error counts summed over the devices of the file system" {
    run_check
    printf '[/dev/sdy1].read_io_errs 2\n[/dev/sdz1].read_io_errs 1\n' > "$FAKE_BTRFS/$(printf '%s' "$DATA" | tr / _)/stats"
    run_check
    assert_line "FAIL    $DATA: Btrfs read_io_errs rose from 0 to 3"
}

@test "the last scrub found errors: down until accepted; the next clean scrub: up" {
    started=$(date -d '-1 day' '+%a %b %e %H:%M:%S %Y')
    set_scrub "$BACKUP" "$started" finished csum_errors=2 corrected_errors=1
    run_check
    assert_status 1
    assert_line "FAIL    $BACKUP: the scrub of $started found errors: csum_errors 2, corrected_errors 1"
    run_check
    assert_status 1
    run_check accept
    assert_status 0
    set_scrub "$BACKUP" "$(date '+%a %b %e %H:%M:%S %Y')" finished
    run_check
    assert_status 0
}

@test "accepting old scrub errors doesn't hide the errors of a later scrub" {
    set_scrub "$DATA" "$(date -d '-2 days' '+%a %b %e %H:%M:%S %Y')" finished uncorrectable_errors=1
    run_check accept
    started=$(date '+%a %b %e %H:%M:%S %Y')
    set_scrub "$DATA" "$started" finished uncorrectable_errors=1
    run_check
    assert_status 1
    assert_line "FAIL    $DATA: the scrub of $started found errors: uncorrectable_errors 1"
}

@test "scrub too old: down; a running scrub: not" {
    run_check
    installed_days_ago "$DATA" 100
    set_scrub "$DATA" "$(date -d '-41 days' '+%a %b %e %H:%M:%S %Y')" finished
    run_check
    assert_status 1
    assert_line "FAIL    $DATA: no completed scrub in 41 days (is disk-scrub@$(systemd-escape -p "$DATA").timer enabled?)"
    set_scrub "$DATA" "$(date -d '-41 days' '+%a %b %e %H:%M:%S %Y')" running
    run_check
    assert_status 0
}

@test "never scrubbed: fine at first, down MAX_SCRUB_AGE_DAYS after the first check" {
    set_scrub "$BACKUP" never ""
    run_check
    assert_status 0
    assert_line "ok      $BACKUP: no Btrfs errors, last scrub never"
    installed_days_ago "$BACKUP" 41
    run_check
    assert_status 1
    assert_line "FAIL    $BACKUP: no completed scrub in 41 days (is disk-scrub@$(systemd-escape -p "$BACKUP").timer enabled?)"
}

@test "an aborted scrub is noted, and doesn't count as a completed one" {
    set_scrub "$DATA" "$(date -d '-50 days' '+%a %b %e %H:%M:%S %Y')" finished
    run_check
    installed_days_ago "$DATA" 100
    started=$(date -d '-1 day' '+%a %b %e %H:%M:%S %Y')
    set_scrub "$DATA" "$started" aborted
    run_check
    assert_status 1
    assert_line "note    $DATA: the scrub of $started is aborted"
    assert_line "FAIL    $DATA: no completed scrub in 50 days (is disk-scrub@$(systemd-escape -p "$DATA").timer enabled?)"
}
