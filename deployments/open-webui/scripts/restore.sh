#!/usr/bin/env bash
set -euo pipefail

operation=Restore
source "$(dirname "$0")/common.sh"
[[ $# -eq 1 ]] || fail "Usage: $0 <backup>"

step="checking the backup archive"
archive=$1
[[ $archive == /* ]] || archive="$PWD/$archive"
[[ -f $archive ]] || fail "Archive not found: $archive"
check_archive "$archive" || fail "Not a valid Open WebUI backup: $archive"

# Restore only trusted archives. The incoming files are checked before deletion.
start_maintenance false
step="staging and validating the backup"
printf 'Staging and validating %s...\n' "$archive" >&2
phase=staging
kube exec -i "$HELPER" -- sh -ec '
    cd /data
    rm -rf owui-staging
    mkdir owui-staging
    tar -xzf - -C owui-staging
    cd owui-staging
    [ -s webui.db ] && [ ! -L webui.db ] || exit 1
    python3 -c "$1"
' sh 'import sqlite3, sys
db = sqlite3.connect("file:webui.db?mode=ro", uri=True)
sys.exit(db.execute("PRAGMA quick_check").fetchall() != [("ok",)])' < "$archive" ||
    fail "Staging or database validation failed; existing data was not replaced"

step="replacing the live data"
printf 'Replacing Open WebUI data...\n' >&2
phase=replacing
kube exec "$HELPER" -- sh -ec '
    cd /data
    find . -mindepth 1 -maxdepth 1 ! -name owui-staging ! -name "owui-prev-*" -exec rm -rf -- {} +
    find owui-staging -mindepth 1 -maxdepth 1 -exec mv -- {} . \;
    rmdir owui-staging
'
phase=""
result="Data restored from $archive"
