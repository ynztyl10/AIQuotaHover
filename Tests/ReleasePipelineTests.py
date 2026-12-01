"""Exercise release failure gates without Apple credentials or network access."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent
STUB = r'''#!/usr/bin/env python3
import json,os,sys
from pathlib import Path
name=Path(sys.argv[0]).name; args=sys.argv[1:]; mode=os.environ.get('TEST_MODE','accepted')
with open(os.environ['TEST_EVENTS'],'a') as f: f.write(json.dumps([name]+args)+'\n')
if name=='codesign':
    if '-dv' in args:
        team='TEAM123extra' if mode=='wrong_team' else 'TEAM123'
        print('Authority=Developer ID Application: Test\nTeamIdentifier='+team+'\nflags=0x10000(runtime)\nTimestamp=Nov 29 2026')
        print('Identifier=' + ('other.app' if mode=='wrong_bundle' else 'com.local.ai-quota-hover'))
    if '--verify' in args and mode=='bad_archive' and args[-1]!=os.environ['TEST_APP']: sys.exit(1)
elif name=='xcrun':
    if args[:2]==['notarytool','submit']:
        print(json.dumps({'id':'test-submission','status':'Invalid' if mode=='rejected' else 'Accepted'}))
        if mode=='timeout': sys.exit(1)
    elif args[:2]==['notarytool','log']: Path(args[-1]).write_text('{}')
    elif args[:2]==['stapler','staple']:
        if mode=='staple_failure': sys.exit(1)
        (Path(args[-1])/'ticket').write_text('accepted')
    elif args[:2]==['stapler','validate']:
        if not (Path(args[-1])/'ticket').exists(): sys.exit(1)
elif name=='spctl':
    if mode=='gatekeeper_failure' or not (Path(args[-1])/'ticket').exists(): sys.exit(1)
'''


class ReleasePipelineTests(unittest.TestCase):
    def run_release(self, mode):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tools = root / 'bin'
            tools.mkdir()
            for name in ('codesign', 'xcrun', 'spctl'):
                tool = tools / name
                tool.write_text(STUB)
                tool.chmod(0o755)
            app = root / 'AIQuotaHover.app'
            (app / 'Contents').mkdir(parents=True)
            (app / 'Contents' / 'Info.plist').write_text('fixture')
            archive = root / 'AIQuotaHover-v1.2.3-macOS.zip'
            Path(str(archive) + '.sha256').write_text('stale checksum from an earlier run')
            events = root / 'events'
            key = root / 'key.p8'
            key.write_text('fixture')
            env = dict(os.environ, PATH=str(tools)+':'+os.environ['PATH'],
                       NOTARY_KEY_PATH=str(key), NOTARY_KEY_ID='fixture', NOTARY_ISSUER_ID='fixture',
                       APPLE_TEAM_ID='TEAM123', TEST_MODE=mode, TEST_EVENTS=str(events), TEST_APP=str(app))
            result = subprocess.run(['bash', str(ROOT / 'notarize-release.sh'), str(app), str(archive), str(root / 'reports')], env=env, capture_output=True, text=True)
            records = [json.loads(line) for line in events.read_text().splitlines()]
            checksum = Path(str(archive)+'.sha256')
            if mode == 'accepted':
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(checksum.read_text().split()[0], hashlib.sha256(archive.read_bytes()).hexdigest())
                self.assertEqual(len([x for x in records if x[:3] == ['xcrun', 'stapler', 'validate']]), 2)
                self.assertEqual(len([x for x in records if x[0] == 'spctl']), 2)
            else:
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(checksum.exists())
                if mode in ('wrong_team', 'wrong_bundle', 'rejected', 'timeout'):
                    self.assertFalse(any(x[:3] == ['xcrun', 'stapler', 'staple'] for x in records))

    def test_accepted_archive_includes_ticket_and_checksum(self):
        self.run_release('accepted')

    def test_rejection_timeout_signature_and_gatekeeper_fail_closed(self):
        for mode in ('wrong_team', 'wrong_bundle', 'rejected', 'timeout', 'staple_failure', 'gatekeeper_failure', 'bad_archive'):
            with self.subTest(mode=mode):
                self.run_release(mode)

    def test_release_never_falls_back_to_local_identity(self):
        for identity in ('', '-'):
            env = dict(os.environ, RELEASE_SIGNING='1', CODE_SIGN_IDENTITY=identity)
            result = subprocess.run(['bash', str(ROOT / 'sign-app.sh'), '/nonexistent.app'], env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('local fallback is forbidden', result.stderr)

    def test_ci_script_refuses_personal_machine_before_keychain_access(self):
        env = dict(os.environ, GITHUB_ACTIONS='false', RUNNER_ENVIRONMENT='self-hosted')
        result = subprocess.run(['bash', str(ROOT / 'ci-release.sh'), '1.2.3'], env=env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('ephemeral GitHub-hosted runner', result.stderr)


if __name__ == '__main__':
    unittest.main()
