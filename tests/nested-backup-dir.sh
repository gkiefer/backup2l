#!/bin/bash
# Regression test for rotation when the backup directory is also a source.
set -euo pipefail

test_dir=$(cd -- "$(dirname -- "$0")" && pwd)
program="$test_dir/../backup2l"
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT

source_dir="$fixture/source"
volume="$source_dir/volume"
mkdir -p "$volume" "$source_dir/other"
printf 'ordinary source file\n' > "$source_dir/control.txt"
printf 'ordinary file in the backup directory\n' > "$volume/application.dump"
printf 'same archive-like name outside the backup directory\n' > "$source_dir/other/test.1.list.gz"
cat > "$fixture/backup2l.conf" <<CONFIG
FOR_VERSION=1.5
VOLNAME=test
SRCLIST=("$source_dir")
SKIPCOND=(-name 'TMP.*' -o -name '*.lock')
BACKUP_DIR="$volume"
MAX_LEVEL=2
MAX_PER_LEVEL=8
MAX_FULL=1
GENERATIONS=1
CREATE_CHECK_FILE=1
CREATE_DRIVER=DRIVER_TAR_GZ
PRE_BACKUP () { :; }
POST_BACKUP () { :; }
AUTORUN=0
TIME_ZONE="UTC"
CONFIG

bash "$program" -c "$fixture/backup2l.conf" --backup 0 > "$fixture/first.log" 2>&1
printf 'updated source file\n' > "$source_dir/control.txt"
bash "$program" -c "$fixture/backup2l.conf" --backup 0 > "$fixture/second.log" 2>&1
grep -F 'removing <test.1>' "$fixture/second.log"

# Exit status alone cannot catch an incomplete archive on older backup2l versions.
gzip -dc "$volume/test.1.error.gz" > "$fixture/errors"
if [[ -s "$fixture/errors" ]]; then
    cat "$fixture/errors" >&2
    exit 1
fi

tar -tzf "$volume/test.1.tar.gz" | sort > "$fixture/members"
printf '%s\n' \
    "${source_dir#/}/control.txt" \
    "${source_dir#/}/other/test.1.list.gz" \
    "${volume#/}/application.dump" | sort > "$fixture/expected"
diff -u "$fixture/expected" "$fixture/members"
