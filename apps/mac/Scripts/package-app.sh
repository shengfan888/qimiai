#!/bin/zsh
set -euo pipefail
# Build/package only. Does not install, launch, request permissions, register a
# service, access Keychain or submit notarization. Production requires Developer ID.
fde_mode="${1:-}"
fde_output="${2:-}"
[[ "$fde_mode" == development || "$fde_mode" == production ]] || { print -u2 'Usage: package-app.sh development ABSOLUTE_OUTPUT | production ABSOLUTE_OUTPUT DEVELOPER_ID TEAM MAIN_BUNDLE AGENT_BUNDLE APP_GROUP MACH_SERVICE HTTPS_WEB HTTPS_BACKEND OBJECT_HOSTS_COMMA_LIST'; exit 2; }
[[ "$fde_output" == /* && ! -e "$fde_output/FDEWorkbench.app" ]] || { print -u2 'Use an absolute output directory with no existing FDEWorkbench.app'; exit 2; }
if [[ "$fde_mode" == production ]]; then
  (( $# == 11 )) || exit 2
  [[ "$3" == 'Developer ID Application:'* && "$4" =~ '^[A-Z0-9]{10}$' ]] || { print -u2 'A Developer ID Application identity and explicit Team ID are required'; exit 2; }
else
  (( $# == 2 )) || exit 2
fi
cd "${0:A:h}/.."
[[ -f Sources/WorkbenchDesktop/Resources/Workbench/index.html ]] || { print -u2 "Bundled workbench missing: run npm run prepare:desktop at repository root before packaging."; exit 2; }
fde_build_mode=debug
[[ "$fde_mode" == production ]] && fde_build_mode=release
swift build -c "$fde_build_mode" --product FDEWorkbench
swift build -c "$fde_build_mode" --product fde-agent
fde_bin="$(swift build -c "$fde_build_mode" --show-bin-path)"
fde_bundle="$fde_output/FDEWorkbench.app"
mkdir -p "$fde_bundle/Contents/MacOS" "$fde_bundle/Contents/Resources" "$fde_bundle/Contents/Library/LoginItems/FDEWorkbenchAgent.app/Contents/MacOS" "$fde_bundle/Contents/Library/LaunchAgents"
cp "$fde_bin/FDEWorkbench" "$fde_bundle/Contents/MacOS/FDEWorkbench"
cp "$fde_bin/fde-agent" "$fde_bundle/Contents/Library/LoginItems/FDEWorkbenchAgent.app/Contents/MacOS/fde-agent"
# The native resource handler resolves this bundle inside Contents/Resources.
# Do not place resources at the .app root: that breaks production bundle sealing.
cp -R "$fde_bin/FDEWorkbenchCore_WorkbenchDesktop.bundle" "$fde_bundle/Contents/Resources/"
python3 - "$@" <<'PY'
import os, pathlib, plistlib, re, sys, urllib.parse
mode, output = sys.argv[1:3]
production = mode == 'production'
if production:
    identity, team, main, agent, group, mach, web, backend, hosts = sys.argv[3:]
    for name in (main, agent, group, mach):
        if not re.fullmatch(r'[A-Za-z0-9]+(?:\.[A-Za-z0-9-]+)+', name):
            raise SystemExit('Invalid bundle/group/service identifier')
    for value in (web, backend):
        u = urllib.parse.urlparse(value)
        if u.scheme != 'https' or not u.hostname or u.username or u.password or u.query or u.fragment or u.path not in ('', '/'):
            raise SystemExit('Production origins must be HTTPS origins')
    if not group.startswith(team + '.'):
        raise SystemExit('Developer ID app group must be Team-prefixed (this script does not embed provisioning profiles)')
    object_hosts = hosts.split(',')
    if not object_hosts or any(not re.fullmatch(r'[A-Za-z0-9.-]+', h) for h in object_hosts):
        raise SystemExit('Explicit object storage host allowlist required')
else:
    main, agent = 'ai.fde.workbench.development', 'ai.fde.workbench.development.agent'
    team = group = mach = ''
    web = os.environ.get('FDE_PACKAGE_WEB_ORIGIN', 'http://localhost:5173')
    backend = os.environ.get('FDE_PACKAGE_BACKEND_ORIGIN', 'http://127.0.0.1:8000')
    for value in (web, backend):
        parsed = urllib.parse.urlparse(value)
        local = parsed.scheme == 'http' and parsed.hostname in ('localhost', '127.0.0.1', '::1')
        if not (parsed.scheme == 'https' or local) or not parsed.hostname or parsed.username or parsed.password or parsed.query or parsed.fragment or parsed.path not in ('', '/'):
            raise SystemExit('Development origins must use HTTPS or explicit loopback HTTP')
    override_hosts = os.environ.get('FDE_PACKAGE_OBJECT_HOSTS')
    object_hosts = override_hosts.split(',') if override_hosts else sorted({urllib.parse.urlparse(backend).hostname, 'localhost', '127.0.0.1'})
    if not object_hosts or any(not re.fullmatch(r'[A-Za-z0-9.-]+', host) for host in object_hosts):
        raise SystemExit('Explicit object storage host allowlist must contain comma-separated hostnames only')
root = pathlib.Path(output) / 'FDEWorkbench.app'
info = {'CFBundleName': 'FDE Workbench', 'CFBundleDisplayName': 'FDE Workbench', 'CFBundleIdentifier': main,
        'CFBundleExecutable': 'FDEWorkbench', 'CFBundlePackageType': 'APPL', 'CFBundleVersion': '7',
        'CFBundleShortVersionString': '0.6.0', 'LSMinimumSystemVersion': '15.0', 'NSHighResolutionCapable': True,
        'CFBundleURLTypes': [{'CFBundleURLName': main + '.execution', 'CFBundleURLSchemes': ['fdewb', 'fde-workbench']}],
        'FDEDevelopment': not production, 'FDEWebOrigin': web, 'FDEBackendOrigin': backend,
        'FDEAgentBundleID': agent, 'FDEObjectHosts': object_hosts,
        'NSMicrophoneUsageDescription': 'Record the microphone you explicitly select in FDE Workbench.',
        'NSCameraUsageDescription': 'Record the camera you explicitly select in FDE Workbench.'}
agent_info = {'CFBundleName': 'FDE Workbench Agent', 'CFBundleIdentifier': agent, 'CFBundleExecutable': 'fde-agent',
              'CFBundlePackageType': 'APPL', 'CFBundleVersion': '7', 'CFBundleShortVersionString': '0.6.0',
              'LSMinimumSystemVersion': '15.0', 'LSUIElement': True,
              'NSMicrophoneUsageDescription': 'Record the microphone you explicitly select in FDE Workbench.',
              'NSCameraUsageDescription': 'Record the camera you explicitly select in FDE Workbench.'}
if production:
    info.update(FDETeamID=team, FDEAppGroup=group, FDEMachService=mach, FDEKeychainGroup=team + '.fde-workbench')
    agent_info['FDEAppGroup'] = group
    for filename, capture in [('main-entitlements.plist', True), ('agent-entitlements.plist', True)]:
        ent = {'com.apple.security.application-groups': [group], 'keychain-access-groups': [team + '.fde-workbench'], 'com.apple.security.files.bookmarks.app-scope': True, 'com.apple.security.files.user-selected.read-write': True}
        if capture:
            ent.update({'com.apple.security.device.audio-input': True, 'com.apple.security.device.camera': True})
        with (pathlib.Path(output) / filename).open('wb') as stream: plistlib.dump(ent, stream)
    launch = {'Label': agent, 'BundleProgram': 'Contents/Library/LoginItems/FDEWorkbenchAgent.app/Contents/MacOS/fde-agent',
              'ProgramArguments': ['fde-agent', '--bundled'], 'MachServices': {mach: True}, 'RunAtLoad': True,
              'KeepAlive': {'SuccessfulExit': False}}
    with (root / 'Contents/Library/LaunchAgents' / (agent + '.plist')).open('wb') as stream: plistlib.dump(launch, stream)
else:
    info['NSAppTransportSecurity'] = {'NSAllowsLocalNetworking': True}
for file, data in [(root / 'Contents/Info.plist', info), (root / 'Contents/Library/LoginItems/FDEWorkbenchAgent.app/Contents/Info.plist', agent_info)]:
    with file.open('wb') as stream: plistlib.dump(data, stream)
PY
if [[ "$fde_mode" == production ]]; then
  codesign --force --options runtime --timestamp --sign "$3" --entitlements "$fde_output/agent-entitlements.plist" "$fde_bundle/Contents/Library/LoginItems/FDEWorkbenchAgent.app"
  codesign --verify --strict --test-requirement "anchor apple generic and certificate leaf[subject.OU] = \"$4\" and identifier \"$6\"" "$fde_bundle/Contents/Library/LoginItems/FDEWorkbenchAgent.app"
  codesign --force --options runtime --timestamp --sign "$3" --entitlements "$fde_output/main-entitlements.plist" "$fde_bundle"
  codesign --verify --deep --strict --test-requirement "anchor apple generic and certificate leaf[subject.OU] = \"$4\" and identifier \"$5\"" "$fde_bundle"
fi
print "Packaged $fde_bundle ($fde_mode). Not installed, notarized or registered."
