#!/usr/bin/env bash
# Measure source materialization effects on the production Cargo release stage.
set -Eeuo pipefail
umask 077

if [[ $# != 3 ]]; then
    echo 'Usage: bash scripts/trial/benchmark-release.sh SCRATCH_PARENT MIRRORS DOWNLOAD_CACHE' >&2
    echo 'Creates an isolated run directory. Never signs, installs, or writes to the live cache.' >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/../.." && pwd -P)
scratch=$(realpath -e -- "$1")
mirrors=$(realpath -e -- "$2")
downloads=$(realpath -e -- "$3")
[[ -d $scratch && -d $mirrors && -d $downloads/cargo/registry &&
   -d $downloads/cargo/git && -d $downloads/npm-cache ]]
# The nightly takes this lock exclusively when refreshing mirrors.
[[ -f $mirrors/.sync.lock ]]
case "$scratch/" in
    "$downloads/"*|"$mirrors/"*) echo 'Choose scratch outside the cache and mirrors' >&2; exit 2 ;;
esac
job=$(mktemp -d "$scratch/try-release-bench.XXXXXXXX")
echo "Evidence directory: $job"
network=
trap 'if [[ -n $network ]]; then docker network rm "$network" >/dev/null || true; fi' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

unset GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
local_url=$(python3 -c 'from pathlib import Path; import sys; print(Path(sys.argv[1]).as_uri()+"/")' "$mirrors")
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$local_url.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/BelimbingProject/
setup_commit=$(git -C "$root" rev-parse HEAD)
git clone --quiet --no-local --no-tags "$root" "$job/setup"
git -C "$job/setup" checkout --quiet --detach "$setup_commit"
cd "$job/setup"

# Copy downloads only. No access by the builder to the live target or writable caches.
export BILIBI_BUILD_DIR=$job/cache CARGO_TARGET_DIR=$job/cache/target
mkdir -p "$BILIBI_BUILD_DIR/cargo"
cp -a --reflink=auto "$downloads/cargo/registry" "$downloads/cargo/git" "$BILIBI_BUILD_DIR/cargo/"
cp -a --reflink=auto "$downloads/npm-cache" "$BILIBI_BUILD_DIR/"
network=$(docker network create --internal "try-release-bench-${job##*.}")
export BILIBI_OFFLINE_NETWORK=$network
unset DATABASE_URL BILIBI_CHECK_DATABASE_URL
export BILIBI_SOURCE_DIR=$job/stable
exec 8<"$mirrors/.sync.lock"
flock -s 8
python3 scripts/nightly-sources.py
python3 scripts/recipe.py materialize
scripts/builder.sh python3 scripts/recipe.py record-candidate
flock -u 8
python3 scripts/recipe.py check-record
python3 scripts/trial/source-state.py . --setup-commit "$setup_commit" >"$job/pins.txt"

prepare() {
    scripts/builder.sh python3 scripts/recipe.py restore
    scripts/builder.sh bash -ec '
        cd "$BILIBI_SOURCE_DIR/platform"
        npm ci --prefix apps/base/ui/assets --no-audit --no-fund
        ./scripts/build-assets.sh --check
    '
}

measure() {
    local name=$1 result=0
    scripts/builder.sh bash -ec '
        cd "$BILIBI_SOURCE_DIR/platform"
        rustc --version
        cargo --version
        printf "builder_jobs=%s incremental=%s strip=%s\n" "${CARGO_BUILD_JOBS:-unset}" "${CARGO_INCREMENTAL:-unset}" "${CARGO_PROFILE_RELEASE_STRIP:-unset}"
        # Cargo 1.99 moved this module out of core; retain the older selector too.
        export CARGO_LOG=cargo::compiler::fingerprint=info,cargo::core::compiler::fingerprint=info
        TIMEFORMAT="elapsed_s=%R cpu_user_s=%U cpu_system_s=%S"
        status=0
        time cargo build --workspace --release --target x86_64-unknown-linux-gnu --locked --timings || status=$?
        if [[ -r /sys/fs/cgroup/memory.peak ]]; then
            printf "cgroup_peak_bytes="; cat /sys/fs/cgroup/memory.peak
        fi
        exit "$status"
    ' >"$job/$name.log" 2>&1 || result=$?
    du -sB1 "$CARGO_TARGET_DIR" >"$job/$name.target-bytes"
    if [[ $result != 0 ]]; then
        echo "$name failed ($result); see $job/$name.log" >&2
        return "$result"
    fi
    scripts/builder.sh python3 scripts/recipe.py status --binary \
        /workspace/build/target/x86_64-unknown-linux-gnu/release/bilibi-web >"$job/$name.status"
    cp "$CARGO_TARGET_DIR/cargo-timings/cargo-timing.html" "$job/$name.html"
    printf '%s: %s compile lines\n' "$name" "$(grep -c '^[[:space:]]*Compiling ' "$job/$name.log" || true)"
    grep -E '^elapsed_s=|^cgroup_peak_bytes=' "$job/$name.log"
}

prepare
measure seed
# Repeat the prepare steps against the stable original to see whether those steps
# invalidate anything even without checkout churn. Run this arm first; if it
# recompiles, the fresh arm starts with its newly refreshed cache, not a snapshot.
prepare
measure stable
# Keep the same container mount paths, exact pins, and compiled target.
# Let mtime advance even on a filesystem with one-second resolution.
sleep 1
export BILIBI_SOURCE_DIR=$job/fresh
flock -s 8
python3 scripts/recipe.py materialize
flock -u 8
prepare
measure fresh
echo "Recorded pins, fingerprints, build timings and resource use in $job"
