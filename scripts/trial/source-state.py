#!/usr/bin/env python3
"""Print the sources a trial nightly is built from, one line each.

    source-state.py <setup checkout> --mirrors <dir>
        what a build would take now: the checkout's commit and the main
        commit of each source its setup.toml names, read from the mirrors
    source-state.py <setup checkout> --setup-commit <sha>
        what a build took: the given commit and the commits its prepared
        setup.toml pins

Both forms print the same lines, so the daily update compares the two
outputs as text: equal means nothing changed since that build.
"""
import argparse
import os
from pathlib import Path
import re
import subprocess
import tomllib

ORG = 'https://github.com/BelimbingProject/'
COMMIT = re.compile(r'[0-9a-f]{40}')


def entries(setup):
    yield 'platform', setup['platform']
    for layer in ('domains', 'extensions'):
        for entry in setup.get(layer, []):
            yield f"{layer}/{entry['id']}", entry


def main_commit(mirrors, url):
    match = re.fullmatch(re.escape(ORG) + r'([a-zA-Z0-9_-]+)\.git', url)
    if not match:
        raise SystemExit(f'Source is outside the local mirror allowlist: {url}')
    env = {**os.environ, 'GIT_DIR': str(mirrors / f'{match[1]}.git')}
    return subprocess.check_output(['git', 'rev-parse', '--verify', '--quiet', 'refs/heads/main^{commit}'],
                                   env=env, text=True).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('checkout', type=Path)
    chosen = parser.add_mutually_exclusive_group(required=True)
    chosen.add_argument('--mirrors', type=Path)
    chosen.add_argument('--setup-commit')
    args = parser.parse_args()
    setup = tomllib.loads((args.checkout / 'setup.toml').read_text())
    if args.mirrors:
        commit = subprocess.check_output(['git', '-C', str(args.checkout), 'rev-parse', 'HEAD'], text=True).strip()
    else:
        commit = args.setup_commit
    lines = [f'setup {commit}']
    for name, entry in entries(setup):
        pinned = main_commit(args.mirrors, entry['url']) if args.mirrors else entry['commit']
        lines.append(f"{name} {entry['url']} {pinned}")
    for line in lines:
        if not COMMIT.fullmatch(line.rsplit(' ', 1)[1]):
            raise SystemExit(f'Not a full commit ID: {line}')
    print('\n'.join(lines))


if __name__ == '__main__':
    main()
