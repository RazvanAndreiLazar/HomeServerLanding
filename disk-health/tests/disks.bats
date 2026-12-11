#!/usr/bin/env bats
# The daily check of the disks' SMART data: what counts as a problem, what is only noted, and how
# "disk-health accept" and the baseline work.

load helpers

setup() {
    make_server
}

teardown() {
    destroy_server
}

@test "healthy disks: up, and the first check takes the baseline" {
    run_check
    assert_status 0
    assert_line "note    system disk: first check, its counters are the baseline"
    assert_line "ok      data disk: health passed, 36 °C, 1000 h"
    assert_line "ok      system disk: health passed, 28 °C, 10766 h"
    assert_line "done    all ok"
    assert_push "/api/push/test-token|up|OK: 3 disks, 2 file systems"
    run_check
    assert_status 0
    refute_has "first check"
}

@test "counters already above zero on the first check are the baseline, not a problem" {
    # The system SSD came with 424 uncorrectable errors and 239 unexpected power losses.
    run_check
    assert_status 0
    [ "$(grep c_uncorrectable "$DISK_HEALTH_STATE/disks/TESTSSD1/baseline")" = "c_uncorrectable 424" ]
}

@test "overall health FAILED: down" {
    run_check
    smart hdd-backup '.smart_status.passed = false'
    run_check
    assert_status 1
    assert_line "FAIL    backup disk: SMART overall health FAILED, replace it"
    assert_push "/api/push/test-token|down|backup disk: SMART overall health FAILED, replace it"
}

@test "an attribute failing now: down" {
    run_check
    smart ssd '(.ata_smart_attributes.table[] | select(.id == 231) | .when_failed) = "now"'
    run_check
    assert_status 1
    assert_line "FAIL    system disk: SMART attribute failing now: SSD_Life_Left"
}

@test "new reallocated sectors: down until accepted, again down when more come" {
    run_check
    set_attr hdd-data 5 8
    run_check
    assert_status 1
    assert_line "FAIL    data disk: Reallocated_Sector_Ct rose from 0 to 8"
    run_check
    assert_status 1                       # stays down: it doesn't fix itself
    run_check accept
    assert_status 0
    assert_line "note    accepted the current counters and scrub results as the new normal"
    assert_push "/api/push/test-token|up|OK: 3 disks, 2 file systems"
    set_attr hdd-data 5 16
    run_check
    assert_status 1
    assert_line "FAIL    data disk: Reallocated_Sector_Ct rose from 8 to 16"
}

@test "pending, offline uncorrectable and cable errors: down, each named" {
    run_check
    set_attr hdd-backup 197 2
    set_attr hdd-backup 198 1
    set_attr hdd-data 199 5
    run_check
    assert_status 1
    assert_line "FAIL    backup disk: Current_Pending_Sector rose from 0 to 2"
    assert_line "FAIL    backup disk: Offline_Uncorrectable rose from 0 to 1"
    assert_line "FAIL    data disk: UDMA_CRC_Error_Count rose from 0 to 5"
    assert_push "/api/push/test-token|down|data disk: UDMA_CRC_Error_Count rose from 0 to 5 (and 2 more)"
}

@test "SSD: more uncorrectable errors in the device statistics: down" {
    run_check
    smart ssd '(.ata_device_statistics.pages[].table[] | select(.name == "Number of Reported Uncorrectable Errors") | .value) = 425'
    run_check
    assert_status 1
    assert_line "FAIL    system disk: Reported_Uncorrectable_Errors (device statistics) rose from 424 to 425"
}

@test "new errors in the disk's error log: down" {
    run_check
    smart hdd-data '.ata_smart_error_log.extended.count = 3'
    run_check
    assert_status 1
    assert_line "FAIL    data disk: errors in its error log rose from 0 to 3"
}

@test "SSD worn out: down from SSD_WEAR_MAX" {
    smart ssd '(.ata_device_statistics.pages[].table[] | select(.name == "Percentage Used Endurance Indicator") | .value) = 89'
    run_check
    assert_status 0
    smart ssd '(.ata_device_statistics.pages[].table[] | select(.name == "Percentage Used Endurance Indicator") | .value) = 90'
    run_check
    assert_status 1
    assert_line "FAIL    system disk: 90 % of its rated write endurance used"
}

@test "too hot: down from the HDD and SSD limits" {
    smart hdd-data '.temperature.current = 49'
    smart ssd '.temperature.current = 59'
    run_check
    assert_status 0
    smart hdd-data '.temperature.current = 50'
    smart ssd '.temperature.current = 60'
    run_check
    assert_status 1
    assert_line "FAIL    data disk: 50 °C (limit 50 °C)"
    assert_line "FAIL    system disk: 60 °C (limit 60 °C)"
}

@test "the last self-test failed: down" {
    smart hdd-backup '.ata_smart_self_test_log.extended.table |= [{"type": {"value": 2, "string": "Extended offline"},
        "status": {"value": 121, "string": "Completed: read failure", "passed": false}, "lifetime_hours": 995}] + .'
    run_check
    assert_status 1
    assert_line "FAIL    backup disk: last self-test (Extended offline) failed: Completed: read failure"
}

@test "an interrupted self-test is not a failure" {
    smart hdd-backup '.ata_smart_self_test_log.extended.table |= [{"type": {"value": 2, "string": "Extended offline"},
        "status": {"value": 32, "string": "Interrupted (host reset)"}, "lifetime_hours": 995}] + .'
    run_check
    assert_status 0
}

@test "long self-test too old: down; a running one or a fresh install: not" {
    run_check
    # Installed long ago, last long test 41 days ago
    installed_hours_ago TESTHDD1 5000
    smart hdd-data ".power_on_time.hours = $(( 990 + 41 * 24 ))"
    run_check
    assert_status 1
    assert_line "FAIL    data disk: no completed long self-test in 41 days (is smartd running?)"
    smart hdd-data '.ata_smart_data.self_test.status = {"value": 249, "string": "in progress, 90% remaining", "remaining_percent": 90}'
    run_check
    assert_status 0
    assert_line "ok      data disk: health passed, 36 °C, 1974 h, self-test running"
}

@test "never a long self-test: counts from the first check" {
    smart hdd-backup '.ata_smart_self_test_log.extended.table = []'
    run_check
    assert_status 0
    smart hdd-backup ".power_on_time.hours = $(( 1000 + 40 * 24 ))"
    run_check
    assert_status 0
    smart hdd-backup ".power_on_time.hours = $(( 1000 + 41 * 24 ))"
    run_check
    assert_status 1
    assert_line "FAIL    backup disk: no completed long self-test in 41 days (is smartd running?)"
}

@test "self-test log hours wrap at 65536" {
    run_check
    installed_hours_ago TESTHDD1 70000
    smart hdd-data '.power_on_time.hours = 70000 | .ata_smart_self_test_log.extended.table[0].lifetime_hours = (70000 - 100 - 65536)'
    run_check
    assert_status 0
}

@test "a disk loses power while the server runs: down once; after a reboot: fine" {
    run_check
    set_attr hdd-backup 12 25
    set_attr hdd-backup 192 16
    run_check
    assert_status 1
    assert_line "FAIL    backup disk: Power_Cycle_Count rose from 23 to 25 while the server was running (check its power and data cables)"
    assert_line "FAIL    backup disk: Power-Off_Retract_Count rose from 14 to 16 while the server was running (check its power and data cables)"
    run_check
    assert_status 0
    reboot_server
    set_attr hdd-backup 12 26
    set_attr hdd-backup 192 17
    run_check
    assert_status 0
}

@test "SMART can't be read, or the disk is gone: down" {
    echo 2 > "$FAKE_SMART/ssd.exit"
    rm "$B/dev/hdd-backup"
    run_check
    assert_status 1
    assert_line "FAIL    system disk: can't read its SMART data (smartctl exit code 2)"
    assert_line "FAIL    backup disk: $B/dev/hdd-backup not found"
}

@test "smartctl's warning bits (error log, past failures) don't stop the check" {
    echo 64 > "$FAKE_SMART/hdd-data.exit"
    run_check
    assert_status 0
}

@test "Kuma unreachable: noted; no push URL: no push" {
    set_config KUMA_PUSH_URL "http://127.0.0.1:9/api/push/x"
    run_check
    assert_status 0
    assert_line "note    Kuma push failed"
    set_config KUMA_PUSH_URL ""
    : > "$B/kuma/requests"
    run_check
    assert_status 0
    [ ! -s "$B/kuma/requests" ]
}

@test "a push URL copied with its query string: the query is replaced" {
    set_config KUMA_PUSH_URL "http://127.0.0.1:$(cat "$B/kuma/port")/api/push/abc?status=up\&msg=OK\&ping="
    run_check
    assert_push "/api/push/abc|up|OK: 3 disks, 2 file systems"
}

@test "a broken DISKS line: refused with what was expected" {
    set_config SHORT_DAY 8
    run_check
    assert_status 1
    assert_has "SHORT_DAY must be 1 (Monday) to 7 (Sunday)"
    set_config SHORT_DAY 3
    sed -i "s|^data    hdd  1 |data    hdd  5 |" "$CONF"
    run_check
    assert_status 1
    assert_has "DISKS in $CONF: expected"
}
