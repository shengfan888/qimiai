#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
npm ci --prefix Terminal --workspaces=false --ignore-scripts --no-audit --no-fund
fde_resources=Sources/WorkbenchDesktop/Resources/Terminal
cp Terminal/node_modules/@xterm/xterm/lib/xterm.js "$fde_resources/xterm.js"
cp Terminal/node_modules/@xterm/xterm/css/xterm.css "$fde_resources/xterm.css"
cp Terminal/node_modules/@xterm/addon-fit/lib/addon-fit.js "$fde_resources/addon-fit.js"
cp Terminal/node_modules/@xterm/addon-web-links/lib/addon-web-links.js "$fde_resources/addon-web-links.js"
cp Terminal/node_modules/@xterm/xterm/LICENSE "$fde_resources/LICENSE-xterm"
cp Terminal/node_modules/@xterm/addon-fit/LICENSE "$fde_resources/LICENSE-fit"
cp Terminal/node_modules/@xterm/addon-web-links/LICENSE "$fde_resources/LICENSE-web-links"
print 'Vendored versions are pinned by Terminal/package-lock.json. No root workspace changes.'
