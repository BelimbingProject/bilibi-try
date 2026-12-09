#!/usr/bin/env bash
# Daily trial update: when the Platform or any recipe Domain has commits that
# the installed build does not contain, build, sign and deliver a new nightly.
# When the installed build already has every commit it does nothing.
#
# bilibi-try-update.timer runs this daily at 06:00 Kuala Lumpur time as the
# operator on Omar; run `systemctl --user start bilibi-try-update.service` to
# update at once.
#   1. refresh the local mirrors (a failed fetch keeps the last good mirror);
#   2. compare what a build would take now with what the installed build was
#      made of (scripts/trial/source-state.py), never with tag names, so an
#      earlier build of the same day does not stop this one;
#   3. when they differ: warm the dependencies and build a new nightly, or
#      reuse the newest ready build when it already has these sources;
#   4. deliver it through bilibi-try-nightly.service, which backs up the trial
#      database before it changes anything and rolls back on failure.
set -Eeuo pipefail
umask 077
root=$(cd "$(dirname "$0")/../.." && pwd -P)
mirrors=${BILIBI_TRIAL_MIRRORS:-$HOME/repo/BelimbingProject}
state=${BILIBI_TRIAL_BUILD_STATE:-$HOME/.local/state/bilibi-try-build}
read -r -a deliver <<< "${BILIBI_TRIAL_DELIVER:-/usr/bin/sudo -n /usr/bin/systemctl start bilibi-try-nightly.service}"
install -d -m 0700 "$state" "$state/ready"
exec 7>"$state/update.lock"
flock -n 7 || { echo 'Another trial update is running'; exit 0; }

mkdir -p "$mirrors"
flock "$mirrors/.sync.lock" python3 "$root/scripts/trial/sync-mirrors.py" "$mirrors" ||
    echo 'Some mirrors did not refresh; checking against the last fetched commits' >&2
source "$root/scripts/trial/build-history.sh"
trap 'status=$?; history_finish "$status"' EXIT
history_begin
current=$(python3 "$root/scripts/trial/source-state.py" "$root" --mirrors "$mirrors")

# installed: the tag on the trial site, then the sources it was built from.
if [[ -f $state/installed && $(sed 1d "$state/installed") == "$current" ]]; then
    echo "No new commits since $(head -n1 "$state/installed"); nothing to do"
    history_metadata outcome "$root" build skipped
    history_metadata outcome "$root" deploy skipped
    exit 0
fi
newest() {
    find "$state/ready" -mindepth 1 -maxdepth 1 -type d -name 'nightly-*' -printf '%f\n' |
        grep -E '^nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{4}$' | sort | tail -n1 || true
}

tag=$(newest)
if [[ -z $tag || ! -f $state/ready/$tag/sources || $(cat "$state/ready/$tag/sources") != "$current" ]]; then
    echo 'New commits since the installed build; building a new nightly'
    if ! history_stage warm "$root" "$root/scripts/trial/build-local-nightly.sh" warm ||
       ! history_stage build "$root" "$root/scripts/trial/build-local-nightly.sh" build; then
        history_metadata outcome "$root" build failed
        echo 'The nightly build failed; the trial keeps its installed build' >&2
        exit 1
    fi
    tag=$(newest)
    history_metadata outcome "$root" build succeeded "$tag"
else
    history_metadata outcome "$root" build reused "$tag"
fi

echo "Installing $tag on the trial site"
if ! history_stage deploy "$root" "${deliver[@]}"; then
    history_metadata outcome "$root" deploy failed "$tag"
    # bilibi-try-nightly.service raises its own alert; do not raise a second one.
    echo "Delivering $tag failed; see journalctl -u bilibi-try-nightly.service" >&2
    exit 0
fi
{ printf '%s\n' "$tag"; cat "$state/ready/$tag/sources"; } >"$state/installed.new"
mv -f "$state/installed.new" "$state/installed"
history_metadata outcome "$root" deploy succeeded "$tag"
echo "The trial site runs $tag"
