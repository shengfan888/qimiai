# Native session history

`WorkbenchCore.NativeSessionHistory` provides explicit, local, read-only discovery and
reading of existing Claude Code and Codex sessions. It does not resume a session, send
a prompt, invoke a model, import messages, or synchronize them to the backend. It does
not read credentials or modify CLI configuration. This service has no Node/Python
runtime dependency and does not log transcript text or server error payloads.

## Swift contract

```swift
let history = NativeSessionHistory()
let page = try await history.list(tool: .codex, workspace: selectedDirectory,
                                  cursor: nil, limit: 50)
let transcript = try await history.read(source: selectedSource)
```

- `NativeSessionSource: Codable, Equatable, Sendable`: `tool: LocalCLITool`,
  `sessionID`, `workspace`, `title: String`, `updatedAt: Date?`. Its public initializer
  is available to native consumers. The returned source replaces caller-supplied title
  and modification metadata with verified metadata.
- `NativeSessionHistoryPage`: `items`, opaque `nextCursor`, optional `notice`.
  Cursors are scoped to the tool and canonical workspace. Page length can be less than
  `limit` even when `nextCursor` is non-nil; consumers must follow the cursor.
- `NativeSessionMessage`: stable `id`, `role` (`user`, `assistant`, `tool`), `text`,
  `createdAt: Date?`. Claude block IDs are the native entry UUID plus the block index;
  scalar-content entries and Codex items retain their native IDs.
- `NativeSessionRead`: verified `source`, `messages`, `complete`, optional `notice`.
  `complete` means the supported **visible transcript projection** was read to its
  end, not a lossless export or filesystem snapshot. Reasoning and subagent transcripts
  are deliberately outside this projection. Unknown or non-text content, broken
  chains, malformed lines, and observed concurrent changes produce `complete: false`.
  Size, protocol, identity, and timeout failures throw instead of returning a silently
  truncated success. A native consumer must not treat incomplete reads as full imports.

The constructor accepts `claudeConfigDirectory: URL?` for isolated file fixtures. The
default respects `CLAUDE_CONFIG_DIR`, otherwise `~/.claude`. Only internal synthetic
tests can inject a Codex executable or shorten the timeout.

The caller must obtain a workspace through its native workspace-selection boundary.
Web callers must not be allowed to supply arbitrary source paths; retain discovered
sources in native state and exchange opaque tokens. FDE project membership is unrelated
to CLI `cwd` or Codex project identifiers. No automatic cloud-sharing permission follows
from discovering or reading a session.

## Codex adapter

Compatibility target: locally installed `codex-cli 0.155.1`, using schema exported with
`codex app-server generate-json-schema --out <temporary-directory>` **without**
`--experimental`. The standard schema includes `thread/turns/list` and
`thread/items/list`; initialization sets `experimentalApi: false`.

An operation launches `codex app-server` through the existing `StructuredProcess`
lifecycle, initializes stdio JSON-RPC, and permits only these methods:

| Method | Purpose |
| --- | --- |
| `thread/list` | Exact workspace, all model providers, explicit cli/vscode/exec/appServer sources, non-archived threads, updated-time order |
| `thread/read` with `includeTurns:false` | Verify identity/workspace and obtain metadata, without resuming |
| `thread/turns/list` | Ascending pages of up to 10 turns |
| `thread/items/list` | Ascending pages of up to 50 items for paginated history |

`useStateDbOnly:true` intentionally avoids discovery's JSONL scan-and-repair behavior.
Unindexed legacy sessions and archived sessions are not listed; the page notice says
so. No private Codex database schema or rollout-file layout is used.

For legacy history, turns request `itemsView:"full"`; a summary/not-loaded response
is rejected. Paginated history requests turn metadata, then fully pages each turn's
items. This version's item cursor is a **string**, despite newer online examples that
use object cursors. Unknown history modes or unsupported methods fail explicitly.

The adapter verifies returned session IDs and canonical cwd before exposing data.
It rechecks metadata after reading; changed timestamps or active turns mark the result
incomplete. The protocol provides no atomic cross-page snapshot, so changes between
calls that leave the same timestamp cannot be ruled out. It rejects server-initiated
tool/approval requests, including ones reusing a pending request ID, and closes the
process without granting approval. It never calls `thread/resume` or `turn/start`.

## Claude compatibility adapter

Compatibility target: Claude Code `2.1.319` and the official Agent SDK's documented
`list_sessions` / `get_session_messages` filesystem semantics inspected on 2026-11-30.
The CLI help does not expose a general archived-session listing/reading command;
`claude agents` is not a full history browser. The SDK's public helpers themselves read
local files. A pure Swift implementation consequently depends on an **internal JSONL
format**, not a stable public CLI history protocol. Synthetic fixtures establish the
supported shapes; no real user transcript was inspected to claim broader compatibility.

Discovery only visits `projects/<encoded-canonical-cwd>/*.jsonl` under the configured
Claude root. It uses the ordinary ASCII-alphanumeric path encoding, and reads at most
64 KiB from each candidate's head and tail. It verifies in-record cwd and session IDs
before returning a source. It does not search all projects, merge worktrees, or infer
ownership from a directory name. Long encoded paths (over 200 bytes) requiring a
version-specific hash are explicitly unsupported; custom project-directory overrides
are not resolved. Empty discovery in a nonstandard layout is accompanied by a notice.

Selected-file reading verifies every declared cwd/session ID. It rejects symlink
files, non-regular files, linked project directories, and non-UUID session IDs. A
missing workspace must be reselected; stale paths are not silently rebound.

The adapter reconstructs the current `parentUuid` chain, uses the latest entry for
duplicate UUIDs, filters meta/sidechain/team messages, and recovers same-response
assistant siblings and parallel tool results. Tool calls/results remain tool messages,
not user prompts. It intentionally does not follow `logicalParentUuid` across
compaction: the visible compacted summary replaces earlier context. Subagents are
not traversed. Unrecognized content is reported incomplete instead of guessed.

SDK `limit/offset` for selected messages is a slice after full transcript reconstruction,
not disk-level pagination. This adapter likewise reads only the **selected** file in
full, within the fixed bound. It never repeatedly uploads an archive or launches the
Claude CLI to browse it. File size and mtime are checked around parsing; this is a
best-effort stable read, not a filesystem lock or snapshot.

## Bounds and validation

- Default operation deadline: 8 seconds; Codex cleanup can add up to the existing
  process lifecycle's 2-second forced-termination grace. Local file work checks its
  deadline between reads and parsing/chain steps; a blocked OS filesystem operation
  itself cannot be cancelled by these cooperative checks.
- Maximum bytes: 4 MiB aggregate Codex stdout/stderr per operation, 4 MiB for a selected
  Claude file, and 4 MiB for the encoded `NativeSessionRead` result. No oversized
  transcript is reported as complete.
- At most 64 RPC requests, 10,000 transcript records/messages, and 2,000 entries in
  a Claude workspace directory. Discovery reads at most 24 candidates per page, within
  its byte budget. Requested list limits are 1–100; default 50.
- Malformed/repeated cursors, wrong source identity, and unsupported tools fail closed.
  There is no automatic fallback to a full Codex `thread/read(includeTurns:true)`.

Synthetic tests cover workspace and ID isolation, unsafe file references, listing
pagination, main-chain compaction and parallel tools, malformed/oversized history,
both Codex history modes, read-only request sequences, unexpected approvals, and
bounded output/time. They do not invoke installed CLIs, credentials, network APIs,
or models.

```sh
swiftc -frontend -parse apps/mac/Sources/WorkbenchCore/NativeSessionHistory.swift apps/mac/Tests/WorkbenchCoreTests/NativeSessionHistoryTests.swift
zsh apps/mac/Scripts/test.sh --filter NativeSessionHistoryTests
```

The implementing worker ran parsing only. The Owner's final integrated run used the
repository test script with `NativeSessionHistoryTests|ConversationSyncTests|StructuredCLITests|LocalWorkbenchTests`:
24 tests in 5 suites passed (exit 0), including the six history groups. See
`.local/architecture-history-mac-20261130.log`. The native bridge's explicit open operation
stores imports outside the legacy catalog namespace, with cloud synchronization disabled
by default; reading alone never imports. The packaged WebKit smoke does not exercise real
CLI history or real model resume.

## References and attribution

- [Codex App Server](https://developers.openai.com/codex/app-server/); installed schema
  takes precedence over examples from a newer online version.
- [Claude Agent SDK Python reference](https://code.claude.com/docs/en/agent-sdk/python)
- [Claude session semantics](https://code.claude.com/docs/en/agent-sdk/sessions)
- [Official filesystem implementation](https://github.com/anthropics/claude-agent-sdk-python/blob/main/src/claude_agent_sdk/_internal/sessions.py)

Claude's chain-reconstruction behavior is adapted from the official SDK. Its MIT
notice is retained here:

> Copyright (c) 2025 Anthropic, PBC
>
> Permission is hereby granted, free of charge, to any person obtaining a copy of this
> software and associated documentation files (the “Software”), to deal in the Software
> without restriction, including without limitation the rights to use, copy, modify,
> merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
> permit persons to whom the Software is furnished to do so, subject to the following
> conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
> INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A
> PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
> HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
> OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
> SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
