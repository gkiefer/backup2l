#!/bin/bash
# Verify that a new lock owner can start after a terminating backup checked
# the lock file and still keep the actual filesystem mounted.
set -euo pipefail

test_script=$(cd -- "$(dirname -- "$0")" && pwd)/unmount-race.sh
if [[ "${1-}" != --inside-mount-namespace ]]; then
    exec timeout 30s unshare -Ur -m -n --propagation private \
        bash "$test_script" --inside-mount-namespace "$@"
fi
shift
program="${1:-"$(dirname -- "$test_script")/../backup2l"}"
fixture=$(mktemp -d)
first=
second=
device="$fixture/device"

cleanup () {
    local status=$?
    local pid
    for pid in "$first" "$second"; do
        if [[ -n "$pid" ]]; then
            kill -KILL -- "-$pid" 2>/dev/null || :
            wait "$pid" 2>/dev/null || :
        fi
    done
    if mountpoint -q "$device"; then /usr/bin/umount "$device"; fi
    if [[ $status -ne 0 ]]; then
        for log in "$fixture/first.log" "$fixture/second.log"; do
            if [[ -f "$log" ]]; then cat "$log" >&2; fi
        done
    fi
    rm -rf -- "$fixture"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

wait_for () {
    local deadline=$((SECONDS + 8))
    while [[ ! -e "$1" && $SECONDS -lt $deadline ]]; do sleep 0.02; done
    [[ -e "$1" ]] || { printf 'Timed out waiting for %s\n' "$1" >&2; return 1; }
}

export BACKUP2L_RACE_FIXTURE="$fixture"
export PATH="$fixture/bin:$PATH"
mkdir -p "$fixture/bin" "$fixture/source" "$device"
printf 'backup content\n' > "$fixture/source/file"

cat > "$fixture/bin/mount" <<'MOUNT'
#!/bin/bash
set -e
/usr/bin/mount -t tmpfs -o size=1m tmpfs "$1"
mkdir "$1/backup"
touch "$BACKUP2L_RACE_FIXTURE/mounted"
until [[ -e "$BACKUP2L_RACE_FIXTURE/finish-mount" ]]; do sleep 0.02; done
MOUNT
cat > "$fixture/bin/umount" <<'UMOUNT'
#!/bin/bash
set -e
touch "$BACKUP2L_RACE_FIXTURE/ready-to-unmount"
until [[ -e "$BACKUP2L_RACE_FIXTURE/finish-unmount" ]]; do sleep 0.02; done
exec /usr/bin/umount "$@"
UMOUNT
chmod +x "$fixture/bin/mount" "$fixture/bin/umount"

cat > "$fixture/backup2l.conf" <<'CONFIG'
FOR_VERSION=1.5
VOLNAME=test
SRCLIST=("$BACKUP2L_RACE_FIXTURE/source")
SKIPCOND=(-name '*.nobackup')
BACKUP_DIR="$BACKUP2L_RACE_FIXTURE/device/backup"
BACKUP_DEV="$BACKUP2L_RACE_FIXTURE/device"
MAX_LEVEL=2
MAX_PER_LEVEL=8
MAX_FULL=2
GENERATIONS=1
CREATE_CHECK_FILE=0
CREATE_DRIVER=DRIVER_TAR_GZ
PRE_BACKUP () {
    touch "$BACKUP2L_RACE_FIXTURE/second-locked"
    until [[ -e "$BACKUP2L_RACE_FIXTURE/finish-second" ]]; do sleep 0.02; done
}
POST_BACKUP () { :; }
AUTORUN=0
TIME_ZONE="UTC"
CONFIG

setsid bash "$program" -c "$fixture/backup2l.conf" --backup > "$fixture/first.log" 2>&1 &
first=$!
wait_for "$fixture/mounted"
mountpoint -q "$device"
test ! -e "$device/backup/test.lock"
kill -TERM "$first"
touch "$fixture/finish-mount"

# Stop the first process after its final PID check, just before actual umount.
wait_for "$fixture/ready-to-unmount"
setsid bash "$program" -c "$fixture/backup2l.conf" --backup > "$fixture/second.log" 2>&1 &
second=$!
wait_for "$fixture/second-locked"
test "$(cat "$device/backup/test.lock")" = "$second"
touch "$fixture/finish-unmount"
first_status=0
wait "$first" || first_status=$?
first=
test "$first_status" -eq 143

if ! mountpoint -q "$device"; then
    echo "The first process unmounted the device under a live lock owner." >&2
    exit 1
fi
test "$(cat "$device/backup/test.lock")" = "$second"
touch "$fixture/finish-second"
wait "$second"
second=
test -s "$device/backup/test.1.tar.gz"
test ! -e "$device/backup/test.lock"
mountpoint -q "$device"
printf '%s\n' 'Concurrent backup kept its mount and completed after the first exited with 143.'
