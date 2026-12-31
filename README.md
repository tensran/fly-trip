# openclaw-flyai

A rootless Podman test bench for the [FlyAI skill](https://github.com/alibaba-flyai/flyai-skill):
OpenClaw Gateway + the `flyai` CLI, with a narrow container boundary, a narrow
tool surface, and no host credentials beyond one provider key.

## Layout

| Path | What |
| --- | --- |
| `Containerfile` | `FROM openclaw/openclaw:latest` + `clawhub` + `@fly-ai/flyai-cli` |
| `image.lock` | upstream digest and built image ID, rewritten by `build.sh` |
| `config/openclaw.json` | Gateway/provider/tool policy, seeded into `./state` on first run |
| `build.sh` | pull `latest`, verify the digest, build the wrapper |
| `run.sh` | build if needed, start, install the skill on first run, follow logs |
| `stop.sh` | stop and remove the container, keep `./state` |
| `test.sh` | CLI-level and agent-level acceptance |
| `state/` | config, workspace, skills, `/tmp`, Gateway token (git-ignored) |

## Quick start

```bash
./run.sh          # first run builds, starts, installs flyai, prints the token
./test.sh         # in a second terminal: CLI + agent acceptance
```

Open `http://127.0.0.1:18791/`, paste the token, ask a travel question.
Ctrl-C stops following the logs; the container keeps running. `./stop.sh` ends it.

Reinstall or update the skill: `./run.sh --refresh-skill`.
Rebuild after an upstream release: `./run.sh --build`.

## Build

`build.sh` pulls `docker.io/openclaw/openclaw:latest`, verifies the manifest
digest against the Docker Hub API, tags it under the canonical name, then builds
the wrapper. `image.lock` records the source, the verified digest, and the built
image ID.

On a route where Docker Hub stalls, pull through a mirror and keep the digest
check:

```bash
OPENCLAW_SOURCE=docker.m.daocloud.io/openclaw/openclaw:latest ./build.sh
```

The mirror is accepted only if its digest equals the Docker Hub tag digest, so
the content is byte-identical to the official image.

`~/.config/containers/containers.conf` injects a host-loopback SOCKS proxy into
every container and build. That proxy is unreachable from the build network
namespace, so the Containerfile strips it for `npm install` (direct npm egress).

## Proxy

Runtime traffic goes through the host HTTP proxy at `http://127.0.98.96:1836`
(override with `OPENCLAW_PROXY`). Two facts force the setup:

- The proxy binds host loopback. Podman 6 defaults to pasta and passes
  `--no-map-gw`, so `host.containers.internal` / `169.254.1.2` and the host LAN
  address do not reach host loopback from a container. `run.sh` therefore uses
  `--network host` (same as `hermes/run.sh`); the Gateway binds `127.0.0.1`.
- Node's `fetch` (OpenClaw model calls, `flyai`, `clawhub`) ignores
  `HTTP(S)_PROXY` unless `NODE_USE_ENV_PROXY=1`, and does not support SOCKS
  proxies. `run.sh` sets that variable and exports `HTTP_PROXY`/`HTTPS_PROXY`
  (upper and lower case) plus `NO_PROXY=localhost,127.0.0.1,::1`.

Verified: with the proxy env overridden to `http://127.0.0.1:1`, both a model
turn (`agent exec`) and `flyai keyword-search` fail with `ECONNREFUSED`; with
the real proxy they succeed. The proxy routes application traffic; it is not a
firewall — a process that ignores the env vars could still open a direct
socket.

## Security posture

| Layer | Setting |
| --- | --- |
| Container | rootless Podman, `--read-only` rootfs, tmpfs `/run` `/home/node/.cache` `/home/node/.npm`, disk-backed `./state/tmp` for `/tmp` |
| Privileges | `--cap-drop=ALL` (effective set empty), `no-new-privileges`, no docker socket, no host `$HOME` mount |
| Identity | `--user 0` inside a rootless user namespace (host uid owns the files); image user is `node` |
| Network | `--network host`; Gateway binds `127.0.0.1:18791`; all app traffic through the HTTP proxy |
| Limits | `--pids-limit=512`, `--memory=${OPENCLAW_MEMORY:-4g}` |
| Mounts | only `./state/openclaw`, `./state/workspace`, `./state/tmp` |
| Secrets | `OPENCODE_API_KEY` via podman secret `openclaw-flyai-opencode`; Gateway token in `./state/env` (600) |
| Tools | `exec`/`process`/fs limited to the workspace; `browser`, `canvas`, `gateway`, `cron`, `message`, `sessions_*`, web search/fetch denied |
| Skills | `agents.defaults.skills = ["flyai"]` — 1 of 55 skills ready |
| Approvals | none: the container is the boundary, so `tools.exec.mode = "full"` |

## Egress

Reachable destinations (all through the proxy):

- `opencode.ai` — model API (`https://opencode.ai/zen/go/v1`)
- `flyai.open.fliggy.com` — the only backend the `flyai` CLI calls
- `clawhub.ai` — `clawhub install flyai`
- `registry.npmjs.org` — only at image build time

## Operations

```bash
podman logs -f openclaw-flyai
podman exec -it openclaw-flyai bash     # shell inside the boundary
podman exec -w /home/node/.openclaw/workspace openclaw-flyai \
  clawhub install --force flyai         # manual reinstall
```

Config edits: change `./state/openclaw/openclaw.json`, then restart the
container. Delete the file and rerun `run.sh` to reseed from `config/`.

Provider key: read from `OPENCODE_KEY_FILE` (default
`~/.config/keys/opencode-go`) into the podman secret
`openclaw-flyai-opencode` on every run, not `./state`; a running container is
restarted when its key differs from the file.

## Acceptance

`test.sh` writes raw outputs to `./state/test/`:

1. `flyai keyword-search --query "杭州三日游"` must return JSON (no model spend).
2. `openclaw agent exec "<travel prompt>" --json` must return `ok: true`, a
   non-empty answer, and an `exec` tool call — proof the skill was loaded and
   used to run the CLI.

## Known limits

- The OpenCode Go plan enforces a monthly quota. A 429 from
  `opencode.ai/zen/go/v1` means the key is exhausted, not that the bench is
  broken; check `./state/test/agent.json` for the provider error.
- `latest` moves: `image.lock` records what was actually used, but rebuilding
  is an explicit act (`./run.sh --build`).
- The Control UI listens on host loopback (`127.0.0.1:18791`, overridable via `OPENCLAW_PORT`) because of host
  networking. For remote access, tunnel the port; do not change the bind.
- `--memory` defaults to 4g: at 2g, a turn with the Telegram channel enabled
  hit the cgroup limit and was OOM-killed (`exit 137`).
- The skill renders remote images and booking links in the browser; those are
  fetched by your client, not by the container.
- The gateway logs one benign line per start: `Agent exec isolation
  unavailable: requires Delegate=yes ...` — systemd delegation does not exist
  inside the container; memory protection falls back to sampled enforcement.
