# Internal parser deployment adapter

This directory adapts the existing ingestion/sandbox.py fixed Docker commands without changing
the API, worker or parser contract. The ordinary API and worker receive the client shim only.
Only the broker receives the host Docker socket. No external account, remote host or Docker
daemon is used by the local self-check.

## Image build contract

Build from the repository root with infra/preview/parser/Dockerfile:

- Target client: derive the API/worker image. It preserves the base command and UID 10001 and
  prepends /opt/fde-parser-client/bin to PATH.
- Target broker: the internal launcher. It copies the pinned Docker CLI and the two current
  parser scripts into its read-only image. It runs as root because the host socket is privileged.
- Required build argument API_IMAGE: the locally frozen application image, currently
  fde-workbench-base:20261129-b9445560b6ab.
- DOCKER_CLI_IMAGE defaults to the owner-verified amd64 manifest
  docker:28.5.1-cli@sha256:a35dae37a79d2b84ccf0100045aec5ab920e4cc8e84f9141d355da602f8af899.
  Changing architecture requires independently verifying a suitable immutable CLI manifest.

The parser image remains the existing ingestion/Dockerfile build. Configure its immutable local
image ID or repository digest, never a mutable tag. The frozen amd64 parser for this deployment is
sha256:6f37f925094623e9048453f773bd5e2f7ba73972e6e5cbfff97cd3740a7dd429.
The broker always uses its configured image with --pull=never. HTTP requests contain no image.

## Runtime contract

Broker environment:

- FDE_PARSER_IMAGE: the complete immutable parser image ID above.
- FDE_PARSER_SPOOL_HOST: /opt/fde-workbench/parser-spool.
- FDE_PARSER_BROKER_TOKEN: a random token from secrets.token_urlsafe(32). Never log or commit it.

Broker mounts:

- /var/run/docker.sock to /var/run/docker.sock, only on the broker.
- /opt/fde-workbench/parser-spool to /spool, read/write, exclusively owned by the broker.
  This must be that exact host bind mount, not an unrelated named volume: Docker resolves the
  generated input mounts on the host. The broker changes the spool root to mode 0700.
- No API configuration, database credentials, source checkout or application secrets.

Run the broker with a read-only root filesystem, cap_drop ALL, no-new-privileges, a bounded
temporary /tmp, a memory limit of at least 768 MiB and a stop grace period of at least 20 seconds.
Attach it only to a dedicated internal Docker network with API/worker consumers; expose no host
ports. It listens on 0.0.0.0:8089 inside that isolated container network. The launcher itself needs
no Internet access. Ordinary workers can additionally join their existing application network.

API/worker environment remains FDE_PARSER_MODE=docker, FDE_PARSER_TIMEOUT_SECONDS=60 and
FDE_PARSER_IMAGE set to the same immutable image ID. Do not add a Docker socket to these containers.
Their temporary directory must remain /tmp. The immutable parser script path expected by the
shim is /app/apps/api/fde/ingestion, matching the current application image.

Mount a private JSON file read-only at /run/secrets/fde-parser-client.json, mode 0400, owned by UID
10001. Exact fields:

    {
      "broker_url": "http://parser-broker:8089",
      "token": "the same random broker token",
      "parser_image": "the complete immutable parser image ID"
    }

The client accepts only an internal single-label service hostname or a private/loopback IP, an
explicit port and HTTP without redirects. The token is read from this protected file because
sandbox.py deliberately passes only PATH and PYTHONDONTWRITEBYTECODE to its subprocess.

## Closed protocol and limits

Authenticated POST /v1/run accepts exactly request_id, kind, arguments, data_base64. Kinds are
parse and pdf-render. The client request ID must match the existing fde-parser-32hex format;
the broker independently generates the actual Docker container name. No client path, script
contents, image, environment, resource flags or arbitrary Docker arguments are forwarded.

Authenticated POST /v1/cancel accepts exactly request_id and only signals that broker's active
matching job. Unknown IDs are harmless; the response does not reveal whether another job exists.
Authenticated GET /healthz reports protocol readiness, not proof that a document was parsed.

There is one admitted parse, at most four HTTP connections and a queue of four connections.
Additional parses fail immediately with 503. Limits are 50 MiB decoded input, its exact base64
envelope plus 4096 bytes, 1,000,000 parsed characters, at most 20 selected PDF pages, bounded
stdout (at most 24 MiB), 10 seconds for headers/body and 45 seconds for parser execution. The
client waits at most 55 seconds, below the existing outer 60-second sandbox timeout.

Containers preserve network none, 256 MiB memory, one CPU, 32 PIDs, read-only root/input/script,
UID/GID 65534, no capabilities, no-new-privileges and a 16 MiB noexec/nosuid temporary filesystem.
The finally block kills the Docker client when necessary, removes only its exact generated
container and deletes its own temporary spool directory. An unconfirmed cleanup stops further
admission and marks health unavailable until an operator reconciles the daemon and restarts the
broker; it never launches overlapping work while claiming successful cleanup. SIGTERM cancels
active work. If a Docker client was killed or exited nonzero, a subsequent "No such container"
reply does not acknowledge cleanup: a daemon create may still be in flight, so admission stays
closed. Only a never-started client or a successful exit code 0 permits accepting absence;
otherwise an explicit successful removal is required. Graceful shutdown waits for cleanup.
SIGKILL, host failure and unavailable Docker remain operational
failure cases requiring operator reconciliation; no stronger cleanup guarantee is claimed.

Docker stderr is never returned. Parser failure exception text is replaced by a fixed error, and
the broker emits only fixed diagnostic codes. Successful parser output still contains the actual
authorized document content, as required by the existing parser API. The HTTP network is therefore
private and must not be published or routed through the public gateway.

## Local verification

Run python3 infra/preview/parser/selfcheck.py. This single tool checks forged commands, paths,
symlinks, images, oversized input, private config permissions, real loopback HTTP construction,
bearer rejection, single admission, cancellation, bounded output and exact cleanup. Docker
execution is replaced with a controlled local child process. It is not a real parser-container,
Docker isolation, deployment or production smoke-test result.

The final owner builds the images, creates secret files, deploys the network/mounts and performs
the real parser-container smoke test. This adapter makes no remote changes itself.
