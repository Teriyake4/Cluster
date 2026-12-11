#!/usr/bin/env bash
set -euo pipefail

operation=Backup
script_dir=$(dirname "$0")
source "$script_dir/common.sh"
[[ $# -le 1 ]] || fail "Usage: $0 [output-path]"
step="checking requirements"
command -v python3 >/dev/null || fail "Backup requires Python 3 for reliable chunk downloads"

step="preparing the output file"
archive=${1:-open-webui-backup-$(date +%Y%m%d-%H%M%S).tar.gz}
[[ $archive == /* ]] || archive="$PWD/$archive"
[[ ! -e $archive && ! -L $archive ]] || fail "Output already exists: $archive"
tmp=$(mktemp -d "$archive.tmp.XXXXXXXX")
local_archive="$tmp/archive.tar.gz"
chunk="$tmp/chunk"
mib=1048576
chunk_mib=64

retry() {
    local attempt
    for attempt in 1 2 3; do
        if "$@"; then return 0; fi
        (( attempt < 3 )) || return 1
        printf 'Kubernetes request failed; retrying (attempt %s of 3)...\n' "$((attempt + 1))" >&2
        sleep 2
    done
}

download_chunk() {
    python3 "$script_dir/download-chunk.py" "$chunk" "$2" \
        kubectl --context "$CONTEXT" --namespace "$NS" exec -i "$HELPER" -- sh -ec '
            dd if=/backup/archive.tar.gz bs="$1" skip="$2" count="$3" status=none
            IFS= read -r ack
            [ "$ack" = received ]
        ' sh "$mib" "$1" "$chunk_mib"
}

start_maintenance true
step="creating the archive in the maintenance pod"
printf 'Creating the archive in the maintenance pod...\n' >&2
retry kube exec "$HELPER" -- touch /backup/start
while :; do
    size=$(retry kube exec "$HELPER" -- sh -c 'if [ -f /backup/archive.tar.gz ]; then wc -c < /backup/archive.tar.gz; fi') || {
        kube logs "$HELPER" --tail=15 >&2 || true
        fail "Could not build the archive; check the maintenance pod logs and node disk space"
    }
    read -r total <<< "$size"
    [[ -n $total ]] && break
    sleep 5
done
[[ $total =~ ^[1-9][0-9]*$ ]] || fail "Invalid archive size: $total"

step="downloading the archive"
printf 'Downloading backup to %s (%s MiB)...\n' "$archive" "$(( (total + mib - 1) / mib ))" >&2
for ((offset=0; offset * mib < total; offset+=chunk_mib)); do
    remaining=$((total - offset * mib))
    bytes=$((remaining < chunk_mib * mib ? remaining : chunk_mib * mib))
    retry download_chunk "$offset" "$bytes" || fail "Could not download the archive chunk at $offset MiB"
    cat "$chunk" >> "$local_archive"
    printf 'Downloaded %s / %s bytes.\n' "$((offset * mib + bytes))" "$total" >&2
done
step="verifying the archive"
printf 'Verifying backup...\n' >&2
check_archive "$local_archive" || fail "Backup archive is corrupt, unreadable, or missing webui.db"
step="publishing the archive"
[[ ! -e $archive && ! -L $archive ]] || fail "Output already exists: $archive"
mv -n -- "$local_archive" "$archive"
[[ ! -e $local_archive ]] || fail "Output already exists: $archive"
result="Archive written to $archive"
