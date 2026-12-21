"""The manifest check passes on what prepare_android.py makes, and catches breakage."""
import importlib.util
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('check', ROOT / 'scripts/check_android_manifest.py')
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

# The parts of Flutter 3.47's generated project that prepare_android.py edits.
MANIFEST = '''<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application
        android:label="bastion"
        android:name="${applicationName}"
        android:icon="@mipmap/ic_launcher">
        <activity
            android:name=".MainActivity"
            android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN"/>
                <category android:name="android.intent.category.LAUNCHER"/>
            </intent-filter>
        </activity>
    </application>
</manifest>
'''
GRADLE = '''android {
    compileSdk = flutter.compileSdkVersion
    compileOptions {
    }
    defaultConfig {
        applicationId = "com.bastionmesh.bastion"
    }
}

flutter {
}
'''


class ManifestCheckTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.project = Path(temp.name)
        self.main = self.project / 'android/app/src/main'
        self.manifest = self.main / 'AndroidManifest.xml'
        self.rules = self.main / 'res/xml/data_extraction_rules.xml'

    def prepare(self, *args, template=MANIFEST):
        activity = self.main / 'kotlin/com/bastionmesh/bastion/MainActivity.kt'
        activity.parent.mkdir(parents=True)
        activity.write_text('')
        self.manifest.write_text(template)
        (self.project / 'android/app/build.gradle.kts').write_text(GRADLE)
        for overlay in ('android_overlay', 'android_sms_overlay'):
            shutil.copytree(ROOT / overlay, self.project / overlay)
        subprocess.run([sys.executable, str(ROOT / 'scripts/prepare_android.py'), *args],
                       cwd=self.project, check=True, stdout=subprocess.DEVNULL)

    def edit(self, path, old, new):
        text = path.read_text()
        self.assertIn(old, text)
        path.write_text(text.replace(old, new, 1))

    def assert_problem(self, expected, sms=False):
        self.assertIn(expected, '\n'.join(check.check_source(self.project, sms)))

    def test_standard_variant(self):
        self.prepare()
        self.assertEqual(check.check_source(self.project, sms=False), [])

    def test_sms_variant(self):
        self.prepare('--sms')
        self.assertEqual(check.check_source(self.project, sms=True), [])
        self.assert_problem('unexpected permission android.permission.SEND_SMS')

    def test_standard_build_is_not_an_sms_build(self):
        self.prepare()
        self.assert_problem('missing permission android.permission.SEND_SMS', sms=True)

    def test_template_manifest_tag_change(self):
        # An extra attribute on <manifest> skips the permissions.
        self.prepare(template=MANIFEST.replace('res/android">', 'res/android" package="x">', 1))
        self.assert_problem('missing permission android.permission.BLUETOOTH_CONNECT')

    def test_template_indentation_change(self):
        self.prepare(template=MANIFEST.replace('    </application>', '  </application>'))
        self.assert_problem('RadioTileService should be exported but is missing')
        self.assert_problem('ForegroundService is missing')

    def test_template_that_turns_backup_on(self):
        self.prepare(template=MANIFEST.replace('<application', '<application\n        android:allowBackup="true"'))
        self.assert_problem("android:allowBackup is 'true'")
        self.assert_problem('android:dataExtractionRules is not set')

    def test_backup(self):
        self.prepare()
        self.edit(self.manifest, 'android:fullBackupContent="false"', '')
        self.assert_problem('android:fullBackupContent is None')

    def test_missing_rules_file(self):
        self.prepare()
        self.rules.unlink()
        self.assert_problem('expected only res/xml/data_extraction_rules.xml')

    def test_rules_must_exclude_everything_in_both_sections(self):
        self.prepare()
        original = self.rules.read_text()
        for old, new, expected in (
            ('<exclude domain="sharedpref" />', '', '<cloud-backup> does not exclude all of "sharedpref"'),
            ('<exclude domain="file" />', '<exclude domain="file" path="a" />', 'does not exclude all of "file"'),
            ('<cloud-backup>', '<cloud-backup><include domain="file" />', '<cloud-backup> includes data'),
            (original[original.index('<device-transfer>'):original.index('</data-ex')], '', 'expected one <device-transfer>, found 0'),
        ):
            with self.subTest(expected):
                self.rules.write_text(original)
                self.edit(self.rules, old, new)
                self.assert_problem(expected)

    def test_components(self):
        self.prepare()
        original = self.manifest.read_text()
        for old, new, expected in (
            ('ClipboardClearReceiver"\n            android:exported="false"', 'ClipboardClearReceiver"\n            android:exported="true"',
             'ClipboardClearReceiver is exported but is not on the allowlist'),
            ('</application>', '<provider android:name=".New" android:exported="true" /></application>',
             'com.bastionmesh.bastion.New is exported but is not on the allowlist'),
            ('android:permission="android.permission.BIND_QUICK_SETTINGS_TILE"', '', 'callers need permission None'),
            ('android:stopWithTask="true"', '', 'android:stopWithTask must be "true"'),
        ):
            with self.subTest(expected):
                self.manifest.write_text(original)
                self.edit(self.manifest, old, new)
                self.assert_problem(expected)

    def test_cleartext(self):
        self.prepare()
        self.edit(self.manifest, '<application', '<application android:usesCleartextTraffic="true"')
        self.assert_problem('android:usesCleartextTraffic is set')

    def test_permission_limits(self):
        self.prepare()
        self.edit(self.manifest, ' android:usesPermissionFlags="neverForLocation"', '')
        self.assert_problem('permission android.permission.BLUETOOTH_SCAN has limits {}')


if __name__ == '__main__':
    unittest.main()
