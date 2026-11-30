#!/bin/zsh
set -euo pipefail
# Creates a signed bundle in an explicit output directory. Never installs, registers
# SMAppService, submits notarization, or writes credentials. Run only for a release.
if (( $# != 8 )); then
  print -u2 'Usage: package-agent.sh OUTPUT IDENTITY TEAM_ID AGENT_BUNDLE_ID MAIN_BUNDLE_ID APP_GROUP MACH_SERVICE SANDBOX(true|false)'
  exit 2
fi
fde_output="$1"
fde_identity="$2"
fde_team="$3"
fde_agent_bundle="$4"
fde_main_bundle="$5"
fde_app_group="$6"
fde_mach_service="$7"
fde_sandbox="$8"
[[ "$fde_output" == /* && "$fde_identity" != '-' && -n "$fde_identity" && "$fde_team" =~ '^[A-Z0-9]{10}$' && "$fde_sandbox" =~ '^(true|false)$' ]] || exit 2
[[ ! -e "$fde_output/FDEWorkbenchAgent.app" ]] || { print -u2 'Output bundle already exists'; exit 2; }
cd "${0:A:h}/.."
swift build -c release --product fde-agent
fde_binary_dir="$(swift build -c release --show-bin-path)"
mkdir -p "$fde_output/FDEWorkbenchAgent.app/Contents/MacOS" "$fde_output/FDEWorkbenchAgent.app/Contents/Resources"
cp "$fde_binary_dir/fde-agent" "$fde_output/FDEWorkbenchAgent.app/Contents/MacOS/fde-agent"
python3 - "$fde_output" "$fde_team" "$fde_agent_bundle" "$fde_main_bundle" "$fde_app_group" "$fde_mach_service" "$fde_sandbox" <<'PY'
import pathlib, plistlib, re, sys
out, team, agent, main, group, mach, sandbox = sys.argv[1:]
for value in (agent, main, group, mach):
    if not re.fullmatch(r'[A-Za-z0-9]+(?:\.[A-Za-z0-9-]+)+', value):
        raise SystemExit('Invalid bundle/group/service identifier')
root = pathlib.Path(out)
info = {'CFBundleIdentifier': agent, 'CFBundleExecutable': 'fde-agent',
        'CFBundleName': 'FDEWorkbenchAgent', 'CFBundlePackageType': 'APPL',
        'CFBundleVersion': '2', 'CFBundleShortVersionString': '0.2.0',
        'LSMinimumSystemVersion': '15.0', 'LSUIElement': True,
        'NSMicrophoneUsageDescription': 'Record only microphone sources explicitly selected by you.',
        'NSCameraUsageDescription': 'Record only the camera explicitly selected by you.'}
entitlements = {'com.apple.security.application-groups': [group],
                'keychain-access-groups': [team + '.fde-workbench'],
                'com.apple.security.device.audio-input': True,
                'com.apple.security.device.camera': True}
if sandbox == 'true':
    entitlements.update({'com.apple.security.app-sandbox': True,
                         'com.apple.security.network.client': True,
                         'com.apple.security.files.user-selected.read-write': True,
                         'com.apple.security.files.bookmarks.app-scope': True})
with (root / 'FDEWorkbenchAgent.app/Contents/Info.plist').open('wb') as stream:
    plistlib.dump(info, stream)
with (root / 'agent-entitlements.plist').open('wb') as stream:
    plistlib.dump(entitlements, stream)
# Embed this in the owning application's Contents/Library/LaunchAgents when using
# SMAppService.agent(plistName:). Mach service launch is declared, never assumed.
with (root / (agent + '.plist')).open('wb') as stream:
    plistlib.dump({'Label': agent, 'BundleProgram': 'Contents/Library/LoginItems/FDEWorkbenchAgent.app/Contents/MacOS/fde-agent',
                  'ProgramArguments': ['fde-agent', '--config', 'REPLACE_WITH_ABSOLUTE_PRIVATE_CONFIG', '--run'],
                  'MachServices': {mach: True}, 'RunAtLoad': True, 'KeepAlive': {'SuccessfulExit': False}}, stream)
PY
codesign --force --options runtime --timestamp --sign "$fde_identity" --entitlements "$fde_output/agent-entitlements.plist" "$fde_output/FDEWorkbenchAgent.app"
codesign --verify --strict --verbose=2 --test-requirement "anchor apple generic and certificate leaf[subject.OU] = \"$fde_team\" and identifier \"$fde_agent_bundle\"" "$fde_output/FDEWorkbenchAgent.app"
print 'Signed Agent bundle created. Not notarized, installed, or registered. Complete the owning app bundle and resolve the explicit configuration path before release.'
