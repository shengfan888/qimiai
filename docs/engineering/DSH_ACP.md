# DSH ACP native connection

Evidence checked on 2026-11-30: installed `dsh --version` reports `0.1.5-rc.2`.
The official `@deepseek-ai/dsh-acp` package also reports `0.1.5-rc.2`. Its distributed
`lib/index.js` SHA-256 is
`dcfa3790c65b58280d812e656ac439fe40303bf9b2f3b45842bdfb2345899cde`.

The official source is [DeepSeek Harness ACP](https://github.com/deepseek-ai/deepseek-harness/tree/main/packages/acp/acp).
The implementation was checked against the installed version's README and shipped
JavaScript, plus ACP's official [initialization](https://agentclientprotocol.com/protocol/v1/initialization),
[session setup](https://agentclientprotocol.com/protocol/v1/session-setup),
[tool permissions](https://agentclientprotocol.com/protocol/v1/tool-calls),
[prompt lifecycle](https://agentclientprotocol.com/protocol/v1/prompt-turn), and
[stdio transport](https://agentclientprotocol.com/protocol/v1/transports) documentation.
Current upstream documentation may describe features newer than the installed package.

## Verified installed behavior

`dsh --profile acp --help` documents an ACP stdio server. The headless profile only
prints its answer and is not the JSON event interface previously assumed by the
workbench. A direct, metadata-only ACP initialization succeeded and returned:

```json
{
  "protocolVersion": 1,
  "agentInfo": {"name": "deepseek-harness-acp", "version": "0.0.1"},
  "agentCapabilities": {
    "mcpCapabilities": {"http": true},
    "promptCapabilities": {"image": false, "audio": false, "embeddedContext": false},
    "sessionCapabilities": {"close": {}, "list": {}, "resume": {}}
  },
  "authMethods": []
}
```

The agent-reported version is separate from the installed package version.
The verification sent no prompt, created no session, made no paid model call, and
did not inspect credential files or dump the composed profile configuration.

The installed implementation supports `session/new`, `session/resume`,
`session/set_config_option`, `session/prompt`, `session/cancel`, and `session/close`.
It does **not** advertise `loadSession` and does not implement `session/load`.
Resume restores the native session but does not replay historical messages; retain
workbench history separately. It also omits session modes, client filesystem,
client terminal, and elicitation methods. The native adapter does not invent these
features or add MCP tools.

## Native integration

Keep one `DSHACPConnection` in the native session supervisor, independent of the
web view. Construction does not launch the process:

```swift
let connection = DSHACPConnection(
    executable: dshURL, directory: workspace, fullAccess: options.fullAccess,
    onEvent: { events in /* marshal to the owning native conversation */ }
)
let handshake = try await connection.initialize() // metadata only; optional
let session = try await connection.start(resumeID: existingProviderSessionID)
try await connection.send(text) // defaults inherit the actual DSH profile
await connection.cancel()      // protocol notification; keep process/session alive
await connection.close()       // account/workspace shutdown; await process cleanup
```

`initialize()` returns `DSHACPInitialization` with agent name/version and advertised
resume/load-history flags. It does not create an empty provider session for a
capabilities probe. Close the probe connection after use. `start()` reuses an
existing handshake and creates or resumes exactly one session.

`start()` and `metadata()` expose `DSHACPSessionMetadata`: `sessionID`, `canResume`,
`canLoadHistory`, `configOptions`, and `modes` (empty for this version). Each
configuration option has `id`, `name`, `currentValue`, and `choices` containing
opaque `value`/display `name`. Computed `models` and `efforts` read the `model` and
`reasoning_effort` options. A selected model can change the available effort list.
Model values are opaque and must not be reconstructed from provider or model names.

To override for a turn, pass `model:` and/or `effort:` to `send`. The adapter sends
only choices advertised by the current session and verifies the resulting complete
configuration state before prompting. Nil inherits the CLI setting. An explicitly
empty effort is accepted only if DSH advertises that exact provider-default value.
No guessed reasoning levels, global files, profile overlays, or shell wrappers are
used. Model choices can only be discovered after an actual session exists; an
initial capabilities probe should therefore present inheritance rather than a
fabricated model catalog.

Text and tools become existing `StructuredCLIEvent` values. Thought chunks are
excluded from the transcript. The prompt response's `end_turn` produces `complete`
only if no protocol problem or cancellation occurred. This means the turn settled,
not that the user's business objective passed acceptance: the installed DSH codec
maps some blocked/aborted internal outcomes to `end_turn`. Errors and other stop
reasons never produce `complete`. Transport failure does not resend a prompt.

## Permissions, bounds, and lifecycle

Without a callback, `fullAccess: true` selects only a known `allow_once` option;
false selects `reject_once`. An explicit async `permissionHandler` may select an
advertised one-shot option after user approval. Nil cancels. Unknown/persistent
approval kinds, duplicate choices, cross-session requests, and unimplemented client
methods are rejected. Outstanding approvals are cancelled on prompt cancellation,
and each has a 60-second bound. This controls only requests DSH actually sends:
it is not a sandbox, and tools already authorized by local DSH policy remain under
that policy.

The transport launches the executable directly with `--profile acp` using
`StructuredProcess`; no temporary shell script or additional execution tool is
introduced. Stderr is drained without copying environment/auth diagnostics into UI
events. Frames are limited to 1 MiB, prompts to 100,000 UTF-8 bytes, and inbound data
to 32 MiB per turn. Pending RPCs, configuration choices, tools, and approvals are
also bounded. Control requests time out after 30 seconds; session close after five
seconds, pipe writes after ten seconds, and a single prompt after one hour. Timeout
or EOF fails pending work and terminates the owned process without retrying it.

Protocol tests use an in-memory JSON-RPC transport, never a shell or paid model.
Live prompt/tool execution and native DSH history resumption were not exercised by
the metadata-only verification. Swift compilation, synthetic test execution, and
Desktop wiring are performed by the integrating task.
