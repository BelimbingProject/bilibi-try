"""Proof of the daily trial update: build only when sources changed, and refuse tags not dated now.

The driver runs in a disposable tree beside fake mirror, build and delivery
commands, so each decision is exercised end to end. The tag checks run the
real build, delivery and trial VM scripts up to the point where they refuse.
"""
from datetime import datetime, timedelta
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parent.parent
TRIAL = ROOT / 'scripts/trial'
KL = ZoneInfo('Asia/Kuala_Lumpur')

FAKE_BUILD = '''#!/usr/bin/env bash
set -e
echo "build $1" >> "$MOCK_LOG"
[[ $1 == warm || ${FAIL_BUILD:-0} != 1 ]] || exit 1
if [[ $1 == build ]]; then
    n=$(find "$BILIBI_TRIAL_BUILD_STATE/ready" -mindepth 1 -maxdepth 1 | wc -l)
    dir=$BILIBI_TRIAL_BUILD_STATE/ready/nightly-2026-11-30-$(printf '%04d' $((n + 1)))
    mkdir -p "$dir"
    cp "$MOCK_SOURCES" "$dir/sources"
fi
'''
FAKE_DELIVER = '''#!/usr/bin/env bash
echo deliver >> "$MOCK_LOG"
[[ ${FAIL_DELIVER:-0} != 1 ]]
'''


def kl(minutes_from_now):
    return (datetime.now(KL) + timedelta(minutes=minutes_from_now)).strftime('nightly-%Y-%m-%d-%H%M')


class UpdateDriverTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix='trial-update-'))
        scripts = self.root / 'setup/scripts/trial'
        scripts.mkdir(parents=True)
        for name in ('update-local-nightly.sh', 'build-history.sh', 'app-maker-history.rev'):
            (scripts / name).write_bytes((TRIAL / name).read_bytes())
        (scripts / 'sync-mirrors.py').write_text('raise SystemExit(0)\n')
        (scripts / 'source-state.py').write_text(
            'import os; print(open(os.environ["MOCK_SOURCES"]).read(), end="")\n')
        for name, text in [('build-local-nightly.sh', FAKE_BUILD), ('deliver', FAKE_DELIVER)]:
            (scripts / name).write_text(text)
            (scripts / name).chmod(0o755)
        self.state = self.root / 'state'
        self.log = self.root / 'calls'
        self.sources = self.root / 'sources'
        self.set_sources('platform a\n')

    def set_sources(self, text):
        self.sources.write_text(text)

    def run_driver(self, **env):
        self.log.write_text('')
        result = subprocess.run(
            ['bash', str(self.root / 'setup/scripts/trial/update-local-nightly.sh')], text=True, capture_output=True,
            env={**os.environ, 'BILIBI_TRIAL_MIRRORS': str(self.root / 'mirrors'),
                 'BILIBI_TRIAL_BUILD_STATE': str(self.state), 'MOCK_LOG': str(self.log),
                 'MOCK_SOURCES': str(self.sources), 'BILIBI_BUILD_HISTORY': 'off',
                 'BILIBI_TRIAL_DELIVER': str(self.root / 'setup/scripts/trial/deliver'), **env})
        return result, self.log.read_text().split()

    def test_new_commits_build_and_install_then_nothing_until_the_next_change(self):
        result, calls = self.run_driver()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, ['build', 'warm', 'build', 'build', 'deliver'])
        self.assertEqual((self.state / 'installed').read_text(), 'nightly-2026-11-30-0001\nplatform a\n')

        result, calls = self.run_driver()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, [])
        self.assertIn('No new commits since nightly-2026-11-30-0001', result.stdout)

        self.set_sources('platform b\n')
        result, calls = self.run_driver()
        self.assertEqual(calls, ['build', 'warm', 'build', 'build', 'deliver'])
        self.assertEqual((self.state / 'installed').read_text().splitlines()[0], 'nightly-2026-11-30-0002')

    def test_an_earlier_build_of_the_same_day_does_not_stop_the_update(self):
        self.run_driver()
        self.set_sources('platform b\n')
        result, calls = self.run_driver()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, ['build', 'warm', 'build', 'build', 'deliver'])
        self.assertEqual((self.state / 'installed').read_text(), 'nightly-2026-11-30-0002\nplatform b\n')

    def test_a_failed_build_alerts_and_the_next_run_tries_again(self):
        result, calls = self.run_driver(FAIL_BUILD='1')
        self.assertEqual(result.returncode, 1)
        self.assertNotIn('deliver', calls)
        self.assertFalse((self.state / 'installed').exists())
        result, calls = self.run_driver()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('deliver', calls)

    def test_a_failed_delivery_reuses_the_ready_build_next_time(self):
        result, calls = self.run_driver(FAIL_DELIVER='1')
        # The trial host's own unit alerts on a failed delivery; this one stays quiet.
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.state / 'installed').exists())
        result, calls = self.run_driver()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, ['deliver'])
        self.assertEqual((self.state / 'installed').read_text().splitlines()[0], 'nightly-2026-11-30-0001')


class TagIsNowTest(unittest.TestCase):
    """No script accepts a tag dated ahead of real time; the build takes only the current minute."""

    def run_script(self, name, tag, *, root_check=None, local=True):
        script = (TRIAL / name).read_text()
        if root_check:
            script = script.replace(root_check, ':')
        temp = Path(tempfile.mkdtemp(prefix='trial-tag-'))
        (temp / 'script.sh').write_text(script)
        env = {**os.environ, 'BILIBI_TRIAL_TAG': tag, 'BILIBI_TRIAL_BUILD_STATE': str(temp / 'state'),
               'BILIBI_TRIAL_STATE': str(temp / 'trial'), 'BILIBI_TRIAL_BACKUPS': str(temp / 'backups'),
               'BILIBI_TRIAL_OPERATOR_KEY': str(temp / 'no-key.pem'),
               'BILIBI_TRIAL_LOCAL_ONLY': '1' if local else '0'}
        return subprocess.run(['bash', str(temp / 'script.sh'), *(['build'] if name.startswith('build') else [tag])],
                              env=env, text=True, capture_output=True)

    def build(self, tag):
        return self.run_script('build-local-nightly.sh', tag)

    def deliver(self, tag):
        return self.run_script('deliver-local-nightly.sh', tag,
                               root_check="[[ $EUID == 0 ]] || { echo 'Run on the trial host as root' >&2; exit 1; }")

    def install(self, tag, local=True):
        return self.run_script('bilibi-try-nightly.sh', tag, local=local,
                               root_check="[[ ${EUID} == 0 ]] || { echo 'Run as root' >&2; exit 1; }")

    def test_the_build_refuses_a_tag_that_is_not_the_current_minute(self):
        for tag in (kl(60 * 24), kl(10), kl(-30), 'nightly-2026-11-30', 'nightly-2026-02-30-1000'):
            result = self.build(tag)
            self.assertEqual(result.returncode, 2, (tag, result.stderr))
        # The current minute passes the tag check and stops later, at the missing operator key.
        self.assertIn('Operator key must be', self.build(kl(0)).stderr)

    def test_delivery_and_install_refuse_a_tag_ahead_of_real_time(self):
        ahead = kl(60 * 24)
        self.assertIn('ahead of the current Kuala Lumpur time', self.deliver(ahead).stderr)
        self.assertIn('ahead of the current Kuala Lumpur time', self.install(ahead).stderr)
        tomorrow = (datetime.now(KL) + timedelta(days=1)).strftime('nightly-%Y-%m-%d')
        self.assertIn('ahead of the current Kuala Lumpur time', self.install(tomorrow, local=False).stderr)

    def test_local_installs_take_only_timed_tags(self):
        self.assertIn('Usage: bilibi-try-nightly.sh nightly-YYYY-MM-DD-HHMM', self.install('nightly-2026-11-29').stderr)
        self.assertIn('must be nightly-YYYY-MM-DD-HHMM', self.deliver('nightly-2026-11-29').stderr)
        past = self.install(kl(-60))
        self.assertNotIn('ahead of', past.stderr)
        self.assertNotIn('Usage', past.stderr)


class BuildRecordTest(unittest.TestCase):
    def test_the_build_records_its_sources_inside_the_ready_folder(self):
        build = (TRIAL / 'build-local-nightly.sh').read_text()
        self.assertIn('export BILIBI_SOURCE_DIR=$job/sources', build)
        # The record must not collide with the source checkouts folder.
        self.assertRegex(build, r'source-state\.py \. --setup-commit "\$setup_commit" >dist/sources\n')
        self.assertLess(build.index('>dist/sources'), build.index('mv -T dist "$state/ready/$tag"'))


class SourceStateTest(unittest.TestCase):
    def git(self, *args, cwd):
        return subprocess.run(['git', *args], cwd=cwd, check=True, text=True, capture_output=True,
                              env={**os.environ, 'GIT_CONFIG_GLOBAL': '/dev/null', 'GIT_AUTHOR_NAME': 't',
                                   'GIT_AUTHOR_EMAIL': 't@example.invalid', 'GIT_COMMITTER_NAME': 't',
                                   'GIT_COMMITTER_EMAIL': 't@example.invalid'}).stdout.strip()

    def test_a_build_and_the_mirrors_it_came_from_read_the_same(self):
        temp = Path(tempfile.mkdtemp(prefix='source-state-'))
        heads = {}
        for name in ('bilibi', 'bilibi-dom-finance'):
            work = temp / 'work' / name
            work.mkdir(parents=True)
            self.git('init', '-q', '-b', 'main', cwd=work)
            self.git('commit', '-q', '--allow-empty', '-m', name, cwd=work)
            heads[name] = self.git('rev-parse', 'HEAD', cwd=work)
            self.git('clone', '-q', '--mirror', str(work), str(temp / 'mirrors' / f'{name}.git'), cwd=temp)
        checkout = temp / 'setup'
        checkout.mkdir()
        self.git('init', '-q', '-b', 'main', cwd=checkout)
        (checkout / 'setup.toml').write_text(f'''format = 1
[platform]
url = "https://github.com/BelimbingProject/bilibi.git"
commit = "{'0' * 40}"
[[domains]]
id = "finance"
url = "https://github.com/BelimbingProject/bilibi-dom-finance.git"
commit = "{'0' * 40}"
''')
        self.git('add', 'setup.toml', cwd=checkout)
        self.git('commit', '-q', '-m', 'recipe', cwd=checkout)
        setup_commit = self.git('rev-parse', 'HEAD', cwd=checkout)
        state = [str(TRIAL / 'source-state.py'), str(checkout)]
        now = subprocess.run(['python3', *state, '--mirrors', str(temp / 'mirrors')],
                             check=True, text=True, capture_output=True).stdout
        self.assertEqual(now.splitlines(), [
            f'setup {setup_commit}',
            f"platform https://github.com/BelimbingProject/bilibi.git {heads['bilibi']}",
            f"domains/finance https://github.com/BelimbingProject/bilibi-dom-finance.git {heads['bilibi-dom-finance']}",
        ])
        # The build pins the same commits in its prepared recipe.
        text = (checkout / 'setup.toml').read_text().replace('0' * 40, heads['bilibi'], 1).replace(
            '0' * 40, heads['bilibi-dom-finance'], 1)
        (checkout / 'setup.toml').write_text(text)
        built = subprocess.run(['python3', *state, '--setup-commit', setup_commit],
                               check=True, text=True, capture_output=True).stdout
        self.assertEqual(built, now)


if __name__ == '__main__':
    unittest.main()
