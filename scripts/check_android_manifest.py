"""Fail the build when the generated Android manifest is not what we intend.

android/ is not committed: flutter create makes it and prepare_android.py edits
it by string replacement, so a changed Flutter template could silently skip an
edit. Run this straight after prepare_android.py:

    python3 scripts/check_android_manifest.py [--sms] [--project DIR]

and again on a built release APK, because plugins add their own components:

    python3 scripts/check_android_manifest.py [--sms] --apk APK

Pass --sms for sideload builds made with prepare_android.py --sms. If a change
to the manifest is deliberate, update the lists below in the same pull request.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ANDROID = '{http://schemas.android.com/apk/res/android}'
NAMESPACE = 'com.bastionmesh.bastion'  # Kotlin package; the app ID differs.
COMPONENT_TAGS = {'activity', 'activity-alias', 'service', 'receiver', 'provider'}
FOREGROUND_SERVICE = 'com.pravera.flutter_foreground_task.service.ForegroundService'

# Exported components, with the permission a caller must hold (None = anyone).
# Anything exported can be started by other apps, so each needs a reason.
EXPORTED = {
    # The launcher starts it, and meshtastic links and NFC tags open it.
    'com.bastionmesh.bastion.MainActivity': None,
    # Home screen widget. Exported by prepare_android.py so the launcher's
    # widget host can reach it; widget providers have no bind permission.
    'com.bastionmesh.bastion.StatusWidgetProvider': None,
    # Quick Settings tile: System UI binds it, and only System UI may.
    'com.bastionmesh.bastion.RadioTileService': 'android.permission.BIND_QUICK_SETTINGS_TILE',
}
# Declared by prepare_android.py for use inside the app only.
NOT_EXPORTED = {
    FOREGROUND_SERVICE,
    'com.dexterous.flutterlocalnotifications.ActionBroadcastReceiver',
    'com.bastionmesh.bastion.ClipboardClearReceiver',
}
# Exported by plugins and libraries, so only seen in a built APK.
EXPORTED_BY_PLUGINS = {
    # flutter_foreground_task: restarts the service after a reboot. It has no
    # permission, but does nothing while our service sets stopWithTask="true",
    # which is why this script also checks that flag.
    'com.pravera.flutter_foreground_task.service.RebootReceiver': None,
    # Glance (home_widget): the system binds it to fill widget lists.
    'androidx.glance.appwidget.GlanceRemoteViewsService': 'android.permission.BIND_REMOTEVIEWS',
    # WorkManager (from Glance): the system's job scheduler binds it.
    'androidx.work.impl.background.systemjob.SystemJobService': 'android.permission.BIND_JOB_SERVICE',
    # WorkManager and ProfileInstaller: adb shell only (DUMP).
    'androidx.work.impl.diagnostics.DiagnosticsReceiver': 'android.permission.DUMP',
    'androidx.profileinstaller.ProfileInstallReceiver': 'android.permission.DUMP',
}

# Permissions prepare_android.py asks for, with their limits. The full list in
# a built APK, plugins included, is in docs/ANDROID-RELEASE-POLICY.json.
PERMISSIONS = {
    'android.permission.BLUETOOTH': {'maxSdkVersion': '30'},
    'android.permission.BLUETOOTH_ADMIN': {'maxSdkVersion': '30'},
    'android.permission.BLUETOOTH_SCAN': {'usesPermissionFlags': 'neverForLocation'},
    'android.permission.BLUETOOTH_CONNECT': {},
    'android.permission.ACCESS_FINE_LOCATION': {},
    'android.permission.ACCESS_COARSE_LOCATION': {},
    'android.permission.FOREGROUND_SERVICE': {},
    'android.permission.FOREGROUND_SERVICE_CONNECTED_DEVICE': {},
    'android.permission.FOREGROUND_SERVICE_LOCATION': {},
    'android.permission.POST_NOTIFICATIONS': {},
    'android.permission.INTERNET': {},
    'android.permission.NFC': {},
}
# Google Play restricts SMS, so only --sms (sideload) builds may have this.
SMS_PERMISSION = 'android.permission.SEND_SMS'

BACKUP_DOMAINS = {'root', 'file', 'database', 'sharedpref', 'external',
                  'device_root', 'device_file', 'device_database', 'device_sharedpref'}


def attributes(element):
    """The element's android: attributes, without the namespace."""
    return {key[len(ANDROID):]: value for key, value in element.attrib.items() if key.startswith(ANDROID)}


def full_name(name):
    if name.startswith('.'):
        return NAMESPACE + name
    return name if '.' in name else f'{NAMESPACE}.{name}'


def check_components(application, expected, declared):
    """declared: components that must exist unexported, or None to not check."""
    problems, exported, private = [], {}, set()
    for element in application:
        if element.tag not in COMPONENT_TAGS:
            continue
        attrs = attributes(element)
        name = full_name(attrs.get('name', ''))
        if name in exported or name in private:
            problems.append(f'{name} is declared twice')
        flag = attrs.get('exported')
        if flag not in ('true', 'false', None):
            problems.append(f'{name}: android:exported is {flag!r}, expected true or false')
        if flag is None and element.find('intent-filter') is not None:
            problems.append(f'{name} has an intent filter but no android:exported')
        if flag == 'true':
            exported[name] = attrs.get('permission')
        else:
            private.add(name)
        if name == FOREGROUND_SERVICE and attrs.get('stopWithTask') != 'true':
            problems.append(f'{name}: android:stopWithTask must be "true"; '
                            "without it the plugin's exported RebootReceiver becomes active")
    for name in sorted(exported.keys() - expected.keys()):
        problems.append(f'{name} is exported but is not on the allowlist')
    for name in sorted(expected.keys() - exported.keys()):
        problems.append(f'{name} should be exported but is ' + ('not' if name in private else 'missing'))
    for name in sorted(expected.keys() & exported.keys()):
        if exported[name] != expected[name]:
            problems.append(f'{name}: callers need permission {exported[name]}, expected {expected[name]}')
    for name in sorted(declared - private):
        if name not in exported:
            problems.append(f'{name} is missing')
    return problems


def check_permissions(manifest, names):
    """names: every permission the manifest should ask for."""
    problems, found = [], {}
    for element in manifest:
        if element.tag not in ('uses-permission', 'uses-permission-sdk-23'):
            continue
        attrs = attributes(element)
        name = attrs.pop('name', '')
        if name in found:
            problems.append(f'permission {name} is declared twice')
        # A built APK holds the number for neverForLocation.
        if attrs.get('usesPermissionFlags') == '0x10000':
            attrs['usesPermissionFlags'] = 'neverForLocation'
        found[name] = attrs
    for name in sorted(found.keys() - names):
        problems.append(f'unexpected permission {name}')
    for name in sorted(names - found.keys()):
        problems.append(f'missing permission {name}')
    for name in sorted(found.keys() & PERMISSIONS.keys()):
        if found[name] != PERMISSIONS[name]:
            problems.append(f'permission {name} has limits {found[name]}, expected {PERMISSIONS[name]}')
    return problems


def check_extraction_rules(rules):
    if rules.tag != 'data-extraction-rules':
        return [f'data extraction rules: unexpected root element <{rules.tag}>']
    problems = []
    for section in ('cloud-backup', 'device-transfer'):
        elements = rules.findall(section)
        if len(elements) != 1:
            problems.append(f'data extraction rules: expected one <{section}>, found {len(elements)}')
            continue
        if elements[0].find('include') is not None:
            problems.append(f'data extraction rules: <{section}> includes data')
        # An exclude with a path only covers part of the domain.
        excluded = {e.get('domain') for e in elements[0].findall('exclude') if e.get('path') in (None, '.')}
        for domain in sorted(BACKUP_DOMAINS - excluded):
            problems.append(f'data extraction rules: <{section}> does not exclude all of "{domain}"')
    return problems


def check_manifest(manifest, exported, not_exported, permissions, load_rules):
    """load_rules turns the dataExtractionRules reference into parsed XML."""
    applications = manifest.findall('application')
    if len(applications) != 1:
        return [f'expected one <application>, found {len(applications)}']
    application, problems = applications[0], []
    attrs = attributes(application)
    # "false" is a full opt-out for fullBackupContent; no XML file is needed.
    for name in ('allowBackup', 'fullBackupContent'):
        if attrs.get(name) != 'false':
            problems.append(f'android:{name} is {attrs.get(name)!r}, expected "false"')
    if 'dataExtractionRules' not in attrs:
        problems.append('android:dataExtractionRules is not set')
    else:
        try:
            problems += check_extraction_rules(load_rules(attrs['dataExtractionRules']))
        except (ValueError, OSError, ET.ParseError) as error:
            problems.append(f'data extraction rules: {error}')
    # The app relies on Android's default (no cleartext through the platform's
    # HTTP stack). ws:// to a radio uses Dart sockets, which this does not cover.
    for name in ('usesCleartextTraffic', 'networkSecurityConfig'):
        if name in attrs:
            problems.append(f'android:{name} is set to {attrs[name]!r}; prepare_android.py does not set it')
    return problems + check_components(application, exported, not_exported) + check_permissions(manifest, permissions)


def check_source(project, sms):
    source = Path(project) / 'android/app/src/main'

    def load_rules(reference):
        if not reference.startswith('@xml/'):
            raise ValueError(f'unexpected reference {reference!r}')
        # A qualified folder such as xml-v33 would win over xml/ on some phones.
        name = reference[len('@xml/'):] + '.xml'
        files = list((source / 'res').glob(f'xml*/{name}'))
        if files != [source / 'res/xml' / name]:
            raise ValueError(f'expected only res/xml/{name}, found {sorted(map(str, files))}')
        return ET.parse(files[0]).getroot()

    permissions = set(PERMISSIONS) | ({SMS_PERMISSION} if sms else set())
    return check_manifest(ET.parse(source / 'AndroidManifest.xml').getroot(), EXPORTED, NOT_EXPORTED, permissions, load_rules)


def sdk_tool(name, pattern):
    sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
    if not sdk:
        raise SystemExit(f'{name} not found: set ANDROID_HOME')
    # Newest version last, and cmdline-tools/latest after any numbered one.
    tools = sorted(Path(sdk).glob(pattern), key=lambda path: (
        'latest' in path.parts, [int(n) for n in re.findall(r'\d+', str(path.relative_to(sdk)))]))
    if not tools:
        raise SystemExit(f'{name} not found in {sdk}')
    return str(tools[-1])


def check_apk(apk, sms):
    apkanalyzer = sdk_tool('apkanalyzer', 'cmdline-tools/*/bin/apkanalyzer')
    aapt2 = sdk_tool('aapt2', 'build-tools/*/aapt2')

    def run(*command):
        return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout

    def load_rules(reference):
        # The APK holds a resource ID, and release builds shorten file names.
        match = re.fullmatch(r'@ref/(0x[0-9a-f]+)', reference)
        if not match:
            raise ValueError(f'unexpected reference {reference!r}')
        entry = re.search(rf'^ *resource {match[1]} .*\n((?: +\(.*\n?)+)', run(aapt2, 'dump', 'resources', str(apk)), re.M)
        files = re.findall(r'\(file\) (\S+)', entry[1]) if entry else []
        if len(files) != 1:
            raise ValueError(f'expected one file for resource {match[1]}, found {files}')
        return ET.fromstring(run(apkanalyzer, 'resources', 'xml', '--file', files[0], str(apk)))

    policy = json.loads((Path(__file__).resolve().parents[1] / 'docs/ANDROID-RELEASE-POLICY.json').read_text())
    permissions = set(policy['permissions']) | ({SMS_PERMISSION} if sms else set())
    manifest = ET.fromstring(run(apkanalyzer, 'manifest', 'print', str(apk)))
    return check_manifest(manifest, EXPORTED | EXPORTED_BY_PLUGINS, NOT_EXPORTED, permissions, load_rules)


def main():
    parser = argparse.ArgumentParser(description='Check the generated Android manifest.')
    parser.add_argument('--sms', action='store_true', help='the build was prepared with --sms')
    target = parser.add_mutually_exclusive_group()
    target.add_argument('--project', type=Path, default=Path('.'), help='folder holding android/ (default: here)')
    target.add_argument('--apk', type=Path, help='check the merged manifest in this release APK instead')
    args = parser.parse_args()
    problems = check_apk(args.apk, args.sms) if args.apk else check_source(args.project, args.sms)
    what = f'{args.apk or args.project / "android/app/src/main/AndroidManifest.xml"} ({"SMS sideload" if args.sms else "standard"} build)'
    if problems:
        print(f'Android manifest check FAILED for {what}:', file=sys.stderr)
        for problem in problems:
            print(f'  - {problem}', file=sys.stderr)
        raise SystemExit(1)
    print(f'Android manifest check passed for {what}.')


if __name__ == '__main__':
    main()
