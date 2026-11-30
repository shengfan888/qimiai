#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
# CLT ships Swift Testing but does not expose its framework search path to SwiftPM.
# This is a process-local setting; no Xcode selection/system setting is changed.
fde_developer_dir="$(xcode-select -p)"
fde_framework_dir="$fde_developer_dir/Library/Developer/Frameworks"
if [[ -d "$fde_framework_dir/Testing.framework" ]]; then
  exec swift test --disable-xctest \
    -Xswiftc -F -Xswiftc "$fde_framework_dir" \
    -Xlinker -F -Xlinker "$fde_framework_dir" \
    -Xlinker -rpath -Xlinker "$fde_framework_dir" \
    -Xlinker -rpath -Xlinker "$fde_developer_dir/Library/Developer/usr/lib" "$@"
fi
exec swift test --disable-xctest "$@"
