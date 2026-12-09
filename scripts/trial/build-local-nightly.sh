#!/usr/bin/env bash
# Build, check and sign one trial nightly from Omar's local mirrors.
#
#   build-local-nightly.sh [build|warm]
#
# The tag is nightly-YYYY-MM-DD-HHMM in Kuala Lumpur time, taken when the
# build starts, so several builds a day each get their own tag. A tag must
# name the current minute: one dated ahead of real time would make the next
# real build look already done (the 2026-11-30 skip).
# No upstream traffic: all Git uses file transport and all containers use an internal network.
set -Eeuo pipefail
umask 077
root=$(cd "$(dirname "$0")/../.." && pwd -P)
mirrors=${BILIBI_TRIAL_MIRRORS:-$HOME/repo/BelimbingProject}
state=${BILIBI_TRIAL_BUILD_STATE:-$HOME/.local/state/bilibi-try-build}
key=${BILIBI_TRIAL_OPERATOR_KEY:-$HOME/.config/bilibi-release/operator.pem}
repository=BelimbingProject/bilibi-try
workflow=$repository/.github/workflows/release.yml
target=x86_64-unknown-linux-gnu
mode=${1:-build}
[[ $# -le 1 && ( $mode == build || $mode == warm ) ]] || { echo 'Usage: build-local-nightly.sh [build|warm]' >&2; exit 2; }
tag=${BILIBI_TRIAL_TAG:-nightly-$(TZ=Asia/Kuala_Lumpur date +%F-%H%M)}
if [[ $mode == build ]]; then
    [[ $tag =~ ^nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{4}$ ]] ||
        { echo 'BILIBI_TRIAL_TAG must be nightly-YYYY-MM-DD-HHMM' >&2; exit 2; }
    # The tag's minute must be now (five minutes' grace for a hand-given tag), never ahead.
    t=${tag#nightly-}
    tag_time=$(TZ=Asia/Kuala_Lumpur date -d "${t:0:10} ${t:11:2}:${t:13:2}" +%s 2>/dev/null) ||
        { echo "$tag is not a real date and time" >&2; exit 2; }
    now=$(date +%s)
    (( tag_time <= now && now - tag_time < 300 )) ||
        { echo "$tag is not the current Kuala Lumpur time; refusing it" >&2; exit 2; }
fi
pg_image=postgres:18.0-bookworm@sha256:3f55f8895c4ed50603e2fbdfc72fffeeaba3173321fee5cb825bbbeb30d9d854
install -d -m 0700 "$state" "$state/ready"
exec 9>"$state/build.lock"
flock -n 9 || { echo 'Another local nightly build is running' >&2; exit 1; }
if [[ $mode == build && -d $state/ready/$tag ]]; then
    echo "Already built $tag"
    exit 0
fi
[[ -f $key && ! -L $key && $(stat -c '%a:%u' "$key") == "600:$(id -u)" ]] ||
    { echo 'Operator key must be a regular mode 0600 file owned by this user' >&2; exit 1; }
job=$(mktemp -d "$state/work.XXXXXXXX")
network=bilibi-try-${job##*.}
network_id=
pg_id=
cleanup() {
    if [[ -n $pg_id ]]; then docker rm -f "$pg_id" >/dev/null || true; fi
    if [[ -n $network_id ]]; then docker network rm "$network_id" >/dev/null || true; fi
    rm -rf -- "$job"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
unset GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
# Trailing slash preserves the repository's .git suffix. Use a URL for canonical path encoding.
local_url=$(python3 -c 'from pathlib import Path; import sys; print(Path(sys.argv[1]).resolve().as_uri()+"/")' "$mirrors")
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$local_url.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/BelimbingProject/
# The deployed, reviewed build scripts are the trusted checkout; update them explicitly.
setup_commit=$(git -C "$root" rev-parse HEAD)
git clone --quiet --no-local --no-tags "$root" "$job/setup"
git -C "$job/setup" checkout --quiet --detach "$setup_commit"
cd "$job/setup"
source scripts/trial/build-history.sh
# The warm phase only fills download caches. The actual build is the
# release gate and runs the suite before it materializes or packages sources.
if [[ $mode == build ]]; then
    python3 -m unittest discover -s tests
fi
export BILIBI_BUILD_DIR=${BILIBI_BUILD_DIR:-$state/cache}
export CARGO_TARGET_DIR=$BILIBI_BUILD_DIR/target
export BILIBI_SOURCE_DIR=$job/sources
# Snapshot source refs during materialization, against the same mirrors as the proof.
exec 8>"$mirrors/.sync.lock"
flock -s 8
python3 scripts/nightly-sources.py
history_stage materialize "$PWD" python3 scripts/recipe.py materialize
if [[ $mode == warm ]]; then
    flock -u 8
    docker pull "$pg_image"
    scripts/builder.sh python3 scripts/recipe.py record-candidate
    scripts/builder.sh bash -ec '
        cd "$BILIBI_SOURCE_DIR/platform"
        # No --target: an offline build also resolves crates that only other targets use (bumpalo).
        cargo fetch --locked
        npm ci --prefix apps/base/ui/assets --no-audit --no-fund --ignore-scripts
    '
    exit 0
fi
docker image inspect "$pg_image" >/dev/null
network_id=$(docker network create --internal "$network")
pg_id=$(docker run -d --rm --pull never --network "$network_id" --network-alias check-db \
    -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_DB=setup_check "$pg_image")
for _ in {1..60}; do
    if docker exec "$pg_id" pg_isready -h 127.0.0.1 -d setup_check >/dev/null; then break; fi
    sleep 1
done
docker exec "$pg_id" pg_isready -h 127.0.0.1 -d setup_check >/dev/null
export BILIBI_OFFLINE_NETWORK=$network_id BILIBI_CHECK_DATABASE_URL=postgresql://postgres@check-db:5432/setup_check
unset DATABASE_URL
scripts/builder.sh python3 scripts/recipe.py record-candidate
python3 scripts/recipe.py verify-remote
flock -u 8
python3 scripts/recipe.py check-record
history_metadata snapshot "$PWD"
history_metadata outcome "$PWD" build running "$tag"
git add -- setup.toml composition/manifest.txt composition/Cargo.lock
git -c user.name='Bilibi Trial Operator' -c user.email='trial-operator@bilibi.invalid' \
    -c commit.gpgsign=false commit --allow-empty -m "Record sources for $tag"
git -c tag.gpgSign=false tag "$tag"
scripts/builder.sh scripts/check.sh
history_stage package "$PWD" scripts/builder.sh python3 scripts/package.py --tag "$tag" --repository "$repository"
history_stage verify-package "$PWD" scripts/builder.sh python3 scripts/verify-package.py --tag "$tag" --repository "$repository"
proof=$BILIBI_SOURCE_DIR/platform/scripts/lib/release-proof.py
for asset in "bilibi-$tag-$target.tar.gz:setup:$target" "bilibi-server-tools.tar.gz:server-tools:server-tools"; do
    IFS=: read -r name kind arch <<< "$asset"
    history_stage sign "$PWD" python3 "$proof" sign --artifact "dist/$name" --private-key "$key" \
        --repository "$repository" --repository-id 1462459642 --workflow "$workflow" \
        --tag "$tag" --kind "$kind" --target "$arch" --output "dist/$name.proof.json"
done
# What this build is made of, for the daily update check (not delivered).
# Not "$job/sources": that is BILIBI_SOURCE_DIR, the build's source checkouts.
python3 scripts/trial/source-state.py . --setup-commit "$setup_commit" >dist/sources
mv -T dist "$state/ready/$tag"
echo "Built, checked and signed $tag"
# Keep the newest three builds; older ones are installed or superseded.
find "$state/ready" -mindepth 1 -maxdepth 1 -type d -name 'nightly-*' -printf '%f\n' | sort | head -n -3 |
    while read -r old; do rm -rf -- "${state:?}/ready/$old"; done
