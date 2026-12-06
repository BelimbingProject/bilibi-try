# Try's adapter for App Maker's pinned, upstream build recorder.
# This file is also sourced in Docker, where only history_stage is used.
history_begin() {
    local pin
    read -r pin < "$root/scripts/trial/app-maker-history.rev" || return 0
    [[ $pin =~ ^[0-9a-f]{40}$ ]] || return 0
    local mirror="$mirrors/bilibi-app-maker.git"
    unset BILIBI_HISTORY_RUN_ID BILIBI_TRIAL_RECORDER
    [[ ${BILIBI_BUILD_HISTORY:-} != off ]] || return 0
    # Load only the recorder and its dependencies. No network and no mutable ref.
    if ! telemetry_tmp=$(mktemp -d "$state/history.XXXXXXXX"); then return 0; fi
    if ! git --git-dir="$mirror" archive "$pin" scripts/build_history.py scripts/build_compare.py scripts/cargo_telemetry.py |
            tar -x -C "$telemetry_tmp"; then
        echo 'Pinned App Maker recorder unavailable; continuing without telemetry' >&2
        return 0
    fi
    export BILIBI_TRIAL_RECORDER="$telemetry_tmp/scripts"
    export BILIBI_TRIAL_HISTORY_DIR="${BILIBI_TRIAL_HISTORY_DIR:-$root/.local}"
    # The bind mount below is writable by the check container; use a private history-only directory.
    if ! mkdir -p "$BILIBI_TRIAL_HISTORY_DIR"; then return 0; fi
    BILIBI_TRIAL_HISTORY_DIR=$(cd "$BILIBI_TRIAL_HISTORY_DIR" && pwd -P) || return 0
    export BILIBI_BUILD_HISTORY="$BILIBI_TRIAL_HISTORY_DIR/build-history.sqlite3"
    export BILIBI_BUILD_REPORTS="$BILIBI_TRIAL_HISTORY_DIR/build-reports"
    BILIBI_HISTORY_RUN_ID=$(python3 "$BILIBI_TRIAL_RECORDER/build_history.py" "$root" begin trial-nightly) || return 0
    export BILIBI_HISTORY_RUN_ID
}

history_stage() {
    local label=$1 stage_root=$2
    shift 2
    if [[ -n ${BILIBI_HISTORY_RUN_ID:-} && -r ${BILIBI_TRIAL_RECORDER:-/nonexistent}/build_history.py ]]; then
        python3 "$BILIBI_TRIAL_RECORDER/build_history.py" "$stage_root" stage "$label" -- "$@"
    else
        "$@"
    fi
}

history_metadata() {
    [[ -n ${BILIBI_HISTORY_RUN_ID:-} ]] || return 0
    PYTHONPATH="$BILIBI_TRIAL_RECORDER" python3 - "$@" <<'PY' || true
from pathlib import Path
import sys
import build_history as history

action, source, *args = sys.argv[1:]
root = Path(source)
if action == "snapshot":
    history.refresh_snapshot(root)
elif action == "outcome":
    phase, status, *tag = args
    history.record_outcome(root, phase, status, release_tag=tag[0] if tag else None)
PY
}

history_finish() {
    local status=$1
    if [[ -n ${BILIBI_HISTORY_RUN_ID:-} ]]; then
        python3 "$BILIBI_TRIAL_RECORDER/build_history.py" "$root" finish \
            "$BILIBI_HISTORY_RUN_ID" trial-nightly "$status" || true
    fi
    if [[ -n ${telemetry_tmp:-} ]]; then rm -rf -- "$telemetry_tmp" || true; fi
}
