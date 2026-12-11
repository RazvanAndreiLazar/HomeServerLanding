#!/usr/bin/env bats
# What setup.sh installs from the settings: smartd.conf (self-test schedule, alerts) and the scrub
# timers' OnCalendar. The schedules are checked against every day of a year: smartd matches its
# -s regular expression against "T/MM/DD/d/HH" each hour, systemd-analyze expands OnCalendar.

load helpers

setup() {
    make_server
}

teardown() {
    destroy_server
}

# The -s expression smartd.conf gives a disk.
schedule_of() {
    "$SCRIPT" smartd-conf | awk -v dev="$1" '$1 == dev { for (i = 2; i <= NF; i++) if ($i == "-s") print $(i + 1) }'
}

# Every hour of 2027 that the expression matches, as "T YYYY-MM-DD HH" (smartd: whole-string match).
matches() {
    local re=$1 day=2027-01-01 t h s
    while [ "$day" != 2028-01-01 ]; do
        for h in 00 03 05 09; do
            for t in S L; do
                s="$t/$(date -d "$day" +%m/%d/%u)/$h"
                grep -qxE -- "$re" <<< "$s" && echo "$t $day $h"
            done
        done
        day=$(date -d "$day + 1 day" +%F)
    done
}

# The Nth weekday WD (1 = Monday) of every month of 2027.
nth_weekdays() {
    local n=$1 wd=$2 m d
    for m in $(seq -w 1 12); do
        for d in $(seq $(( (n - 1) * 7 + 1 )) $(( n * 7 ))); do
            [ "$(date -d "2027-$m-$d" +%u)" = "$wd" ] && date -d "2027-$m-$d" +%F
        done
    done
}

@test "smartd.conf: every disk by its own name, with temperature limits; alerts to disk-health" {
    run "$SCRIPT" smartd-conf
    assert_status 0
    assert_line "DEFAULT -a -o on -S on -c i=3600 -n standby,24,q -R 5! -R 187! -R 199! -m <nomailer> -M exec /usr/local/lib/disk-health/smartd-alert"
    assert_line "$B/dev/hdd-data -W 0,50,55 -s (S/../../3/03|L/../0[1-7]/2/05)"
    assert_line "$B/dev/ssd -W 0,60,70 -s (S/../../3/03|L/../(0[89]|1[0-4])/2/05)"
    assert_line "$B/dev/hdd-backup -W 0,50,55 -s (S/../../3/03|L/../(1[5-9]|2[01])/2/05)"
    refute_has DEVICESCAN
}

@test "the real smartd reads the generated smartd.conf" {
    "$SCRIPT" smartd-conf > "$B/smartd.conf"
    run smartd -q showtests -c "$B/smartd.conf"
    # It parses, then stops at the first disk, which here is a plain file, not a disk.
    assert_has "smartd.conf parsed."
    assert_has "Unable to register device $B/dev/"
}

@test "smartd: a short test every Wednesday 03:00, a long one on the Nth Tuesday 05:00, nothing else" {
    local disk week expected
    for disk in hdd-data:1 ssd:2 hdd-backup:3; do
        week=${disk#*:}
        expected=$( { for d in $(seq 0 364); do
                          day=$(date -d "2027-01-01 + $d days" +%F)
                          [ "$(date -d "$day" +%u)" = 3 ] && echo "S $day 03"
                      done
                      nth_weekdays "$week" 2 | sed 's/.*/L & 05/'
                    } | sort)
        run matches "$(schedule_of "$B/dev/${disk%:*}")"
        [ "$(sort <<< "$output")" = "$expected" ] || {
            echo "${disk%:*}: differs from the expected schedule"; diff <(echo "$expected") <(sort <<< "$output"); return 1; }
    done
}

@test "another day and hour from the settings" {
    set_config LONG_DAY 6
    set_config LONG_HOUR 22
    set_config SHORT_HOUR 08
    run schedule_of "$B/dev/hdd-backup"
    [ "$output" = "(S/../../3/08|L/../(1[5-9]|2[01])/6/22)" ] || show_output
}

@test "scrub timers: the Nth Tuesday 05:00 of each month" {
    run "$SCRIPT" calendar
    assert_status 0
    [ "$(cut -f1 <<< "$output")" = "$(printf '%s\n' "$DATA" "$BACKUP")" ] || show_output
    local cal calendars=$output
    for fs in "$DATA:2" "$BACKUP:4"; do
        cal=$(awk -F'\t' -v p="${fs%:*}" '$1 == p { print $2 }' <<< "$calendars")
        run systemd-analyze calendar --base-time=2026-12-31 --iterations=12 "$cal"
        assert_status 0
        [ "$(grep -oE '20[0-9]{2}-[0-9]{2}-[0-9]{2} 05:00:00' <<< "$output" | cut -d' ' -f1)" = "$(nth_weekdays "${fs#*:}" 2)" ] \
            || { echo "$cal"; show_output; return 1; }
    done
}

@test "schedule: what runs when, in words" {
    run "$SCRIPT" schedule
    assert_status 0
    assert_line "Wed 03:00          short self-test of every disk (about 2 minutes)"
    assert_line "1st Tue 05:00      long self-test of the data disk"
    assert_line "2nd Tue 05:00      long self-test of the system disk, scrub of $DATA"
    assert_line "3rd Tue 05:00      long self-test of the backup disk"
    assert_line "4th Tue 05:00      scrub of $BACKUP"
}

@test "the printing commands need no root and touch no disk" {
    local dir=$CONF
    while [ "$dir" != / ]; do dir=$(dirname "$dir"); chmod o+x "$dir"; done
    chmod o+r "$CONF"
    run setpriv --reuid=65534 --regid=65534 --clear-groups "$SCRIPT" schedule
    assert_status 0
    [ ! -s "$FAKE_SMART/calls.log" ]
}

@test "smartd alert: down, naming the disk" {
    SMARTD_DEVICE=$B/dev/hdd-backup SMARTD_FAILTYPE=CurrentPendingSector \
        SMARTD_MESSAGE="Device: $B/dev/hdd-backup [SAT], 8 Currently unreadable (pending) sectors" \
        run "$SCRIPT" alert
    assert_status 0
    assert_push "/api/push/test-token|down|backup disk: Device: $B/dev/hdd-backup [SAT], 8 Currently unreadable (pending) sectors"
}

@test "smartd's test alert (-M test): up" {
    SMARTD_DEVICE=$B/dev/ssd SMARTD_FAILTYPE=EmailTest SMARTD_MESSAGE="TEST EMAIL from smartd" run "$SCRIPT" alert
    assert_status 0
    assert_push "/api/push/test-token|up|smartd test alert from the system disk: alerts reach Kuma"
}
