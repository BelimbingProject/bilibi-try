#!/usr/bin/env bash
# Hourly check for the trial site: when the Platform or any recipe Domain has
# new commits since the installed build, build, sign and deliver a new
# nightly. When nothing changed it does nothing.
#
# bilibi-try-update.timer runs this every hour as the operator on Omar:
#   1. refresh the local mirrors (a failed fetch keeps the last good mirror);
#   2. compare what a build would take now with what the installed build was
#      made of (scripts/trial/source-state.py);
#   3. when they differ: warm the dependencies and build a new nightly, or
#      reuse the newest ready build when it already has these sources;
#   4. deliver it through bilibi-try-nightly.service, which backs up the trial
#      database before it changes anything and rolls back on failure.
# A build or delivery that failed is not retried for the same sources on the
# same Kuala Lumpur day, so a lasting failure alerts once a day, not hourly.
set -Eeuo pipefail
umask 077
root=$(cd "$(dirname "$0")/../.." && pwd -P)
mirrors=${BILIBI_TRIAL_MIRRORS:-$HOME/repo/BelimbingProject}
state=${BILIBI_TRIAL_BUILD_STATE:-$HOME/.local/state/bilibi-try-build}
read -r -a deliver <<< "${BILIBI_TRIAL_DELIVER:-/usr/bin/sudo -n /usr/bin/systemctl start bilibi-try-nightly.service}"
today=$(TZ=Asia/Kuala_Lumpur date +%F)
install -d -m 0700 "$state" "$state/ready"
exec 7>"$state/update.lock"
flock -n 7 || { echo 'Another update check is running'; exit 0; }

mkdir -p "$mirrors"
flock "$mirrors/.sync.lock" python3 "$root/scripts/trial/sync-mirrors.py" "$mirrors" ||
    echo 'Some mirrors did not refresh; checking against the last fetched commits' >&2
current=$(python3 "$root/scripts/trial/source-state.py" "$root" --mirrors "$mirrors")

# installed: the tag, then its sources. failed: the day, then the sources that failed.
if [[ -f $state/installed && $(sed 1d "$state/installed") == "$current" ]]; then
    echo "No new commits since $(head -n1 "$state/installed"); nothing to do"
    exit 0
fi
if [[ -f $state/failed && $(head -n1 "$state/failed") == "$today" && $(sed 1d "$state/failed") == "$current" ]]; then
    echo 'These commits already failed to build or install today; trying again tomorrow or when new commits land'
    exit 0
fi
failed() {
    printf '%s\n%s\n' "$today" "$current" >"$state/failed.new"
    mv -f "$state/failed.new" "$state/failed"
}
newest() {
    find "$state/ready" -mindepth 1 -maxdepth 1 -type d -name 'nightly-*' -printf '%f\n' |
        grep -E '^nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{4}$' | sort | tail -n1 || true
}

tag=$(newest)
if [[ -z $tag || ! -f $state/ready/$tag/sources || $(cat "$state/ready/$tag/sources") != "$current" ]]; then
    echo 'New commits since the installed build; building a new nightly'
    if ! "$root/scripts/trial/build-local-nightly.sh" warm || ! "$root/scripts/trial/build-local-nightly.sh" build; then
        failed
        echo 'The nightly build failed; the trial keeps its installed build' >&2
        exit 1
    fi
    tag=$(newest)
fi

echo "Installing $tag on the trial site"
if ! "${deliver[@]}"; then
    failed
    # bilibi-try-nightly.service raises its own alert; do not raise a second one.
    echo "Delivering $tag failed; see journalctl -u bilibi-try-nightly.service" >&2
    exit 0
fi
{ printf '%s\n' "$tag"; cat "$state/ready/$tag/sources"; } >"$state/installed.new"
mv -f "$state/installed.new" "$state/installed"
rm -f "$state/failed"
echo "The trial site runs $tag"
