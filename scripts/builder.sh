#!/usr/bin/env bash
# Run a recipe command in the recorded builder, from a fixed build path.
set -euo pipefail
cd "$(dirname "$0")/.."
image="bilibi-setup-builder:$(sha256sum builder.toml scripts/Builder.Dockerfile | sha256sum | cut -c1-16)"
network=host
extra=()
if [[ -n ${CARGO_BUILD_JOBS:-} ]]; then
  [[ $CARGO_BUILD_JOBS =~ ^[1-9][0-9]*$ ]] ||
    { echo 'CARGO_BUILD_JOBS must be a positive integer' >&2; exit 2; }
fi
if [[ -n ${BILIBI_OFFLINE_NETWORK:-} ]]; then
  network=$BILIBI_OFFLINE_NETWORK
  [[ $(docker network inspect --format '{{.Internal}}' "$network") == true ]] ||
    { echo 'The offline builder requires an internal Docker network' >&2; exit 1; }
  docker image inspect "$image" >/dev/null ||
    { echo "Cached builder image missing: $image" >&2; exit 1; }
  extra=(-e CARGO_NET_OFFLINE=true -e npm_config_offline=true -e GIT_ALLOW_PROTOCOL=file)
else
readarray -t config < <(python3 - <<'PY'
import tomllib
with open('builder.toml', 'rb') as stream:
    b = tomllib.load(stream)
for key in ('rust_image', 'node_image', 'debian_snapshot'):
    print(b[key])
PY
)
docker build --build-arg "RUST_IMAGE=${config[0]}" --build-arg "NODE_IMAGE=${config[1]}" \
  --build-arg "DEBIAN_SNAPSHOT=${config[2]}" -f scripts/Builder.Dockerfile -t "$image" .
fi
# Do not replace the image default unless the caller supplied a value.
if [[ -n ${CARGO_BUILD_JOBS:-} ]]; then
  extra+=(-e "CARGO_BUILD_JOBS=$CARGO_BUILD_JOBS")
fi
readarray -t paths < <(python3 - <<'PY_PATHS'
import os
from pathlib import Path
root = Path.cwd()
print(Path(os.environ.get('BILIBI_SOURCE_DIR', root / 'sources')).resolve())
print(Path(os.environ.get('BILIBI_BUILD_DIR', root / 'build')).resolve())
print(Path(os.environ.get('CARGO_TARGET_DIR', Path(os.environ.get('BILIBI_BUILD_DIR', root / 'build')) / 'target')).resolve())
PY_PATHS
)
sources=${paths[0]}
outputs=${paths[1]}
target=${paths[2]}
mkdir -p "$sources" "$outputs/cargo/registry" "$outputs/cargo/git" "$target" "$outputs/npm-cache"
if [[ -n ${BILIBI_HISTORY_RUN_ID:-} && -n ${BILIBI_OFFLINE_NETWORK:-} &&
      ${1:-} == scripts/check.sh && -d ${BILIBI_TRIAL_RECORDER:-} && -d ${BILIBI_TRIAL_HISTORY_DIR:-} ]]; then
  extra+=(--mount "type=bind,source=$BILIBI_TRIAL_RECORDER,target=/trial-recorder,readonly"
          --mount "type=bind,source=$BILIBI_TRIAL_HISTORY_DIR,target=/trial-history"
          -e BILIBI_TRIAL_RECORDER=/trial-recorder -e BILIBI_HISTORY_RUN_ID
          -e BILIBI_BUILD_HISTORY=/trial-history/build-history.sqlite3
          -e BILIBI_BUILD_REPORTS=/trial-history/build-reports)
fi
docker run --rm --pull never --network "$network" "${extra[@]}" --user "$(id -u):$(id -g)" \
  -v "$PWD:/workspace" \
  -v "$sources:/workspace/sources" \
  -v "$outputs:/workspace/build" \
  -v "$target:/workspace/build/target" \
  -v "$outputs/cargo/registry:/usr/local/cargo/registry" \
  -v "${outputs}/cargo/git:/usr/local/cargo/git" \
  -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*' \
  -e DATABASE_URL -e BILIBI_CHECK_DATABASE_URL -e SETUP_CI_PORT -e GITHUB_REPOSITORY -e GITHUB_SHA -e GITHUB_REF_NAME \
  -e GITHUB_RUN_ID -e GITHUB_SERVER_URL -e GITHUB_RUN_ATTEMPT \
  -e npm_config_cache=/workspace/build/npm-cache \
  -e BILIBI_SOURCE_DIR=/workspace/sources -e BILIBI_BUILD_DIR=/workspace/build \
  -e CARGO_TARGET_DIR=/workspace/build/target \
  -e 'RUSTFLAGS=--remap-path-prefix=/workspace=/bilibi --remap-path-prefix=/usr/local/cargo=/cargo' \
  "$image" "$@"
