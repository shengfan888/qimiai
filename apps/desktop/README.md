# Bundled desktop workbench

`npm run build:desktop` builds relative assets in `dist/desktop`.
`npm run prepare:desktop` builds and copies them to the Swift package's
`Sources/WorkbenchDesktop/Resources/Workbench` resource directory.
The native package/build must run after that preparation.

The entry is `fde-workbench://local/index.html`. Native bootstrap supplies the
actor; JSON requests use the device-authenticated `workbench` bridge. The entry
never reads browser authentication tokens, CSRF cookies or an EventSource.
The CSP permits only bundled scripts/resources and local blob previews.

Local notes, unsent Agent drafts, personal roles and selection use native durable
storage. Global file import creates private local materials and later syncs them.
Explicit project uploads use the native upload queue with a fixed destination,
including the base version and revision for replacement. Only real uploaded
version receipts can be selected as attachments.

Cloud management uses the ordinary web build in a separate unprivileged native
surface. Its mirror flag survives organization login redirects; all routes in
that surface stay behind the browser-session administrator reauthentication gate.

`node tools/frontend/check-desktop.mjs` checks the production DOM using native/API
fixtures without model calls, recordings or external writes. Run the normal
frontend build first. This check does not establish actual WKWebView, device,
capture, binary-transfer or CLI behavior; those require native integration checks.
