# Glossary

## Container boundary

The rootless Podman container that runs the Gateway. Everything the agent may
touch lives inside it. The host is reachable only through the two bind mounts
under `./state` and the loopback port.

## Tool surface

The set of OpenClaw tools an agent run may call. Defined by `tools.allow` /
`tools.deny` in `openclaw.json`; unrelated to the container boundary.

## Egress allowlist

The set of remote hosts the container is allowed to reach. Recorded, not
enforced; enforcement would require a filtering proxy in front of the Podman
network.

## Skill package

A directory containing `SKILL.md` plus references, installed by ClawHub into a
workspace's `skills/` directory. The skill itself has no runtime; it instructs
the agent to call binaries that must already exist in the image.

## State directory

`./state` on the host: `openclaw/` holds Gateway config and secrets,
`workspace/` holds the agent workspace and installed skills, `tmp/` backs the
container's `/tmp`, `env` holds the Gateway token.

## Gateway token

The shared secret for the Control UI and the Gateway WebSocket. Generated on
first run, stored in `./state/env` with mode 600.
