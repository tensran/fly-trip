#!/usr/bin/env bash
# Build (if needed), start the OpenClaw gateway, install the flyai skill on
# first run, print the Control UI URL + token, then follow the logs.
#
#   ./run.sh                 first run bootstraps, then follows logs
#   ./run.sh --no-follow     start and return (used by test.sh)
#   ./run.sh --refresh-skill reinstall flyai from ClawHub, then follow logs
#   ./run.sh --build         force rebuild of the wrapper image
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cd "$here"

name=${CONTAINER_NAME:-openclaw-flyai}
image=${IMAGE_TAG:-localhost/openclaw-flyai:local}
state=${STATE_DIR:-$here/state}
secret_name=${OPENCODE_SECRET:-openclaw-flyai-opencode}
key_file=${OPENCODE_KEY_FILE:-$HOME/.config/keys/opencode-go}
port=${OPENCLAW_PORT:-18791}
skill_slug=${FLYAI_SKILL:-flyai}
# All container traffic goes through the host HTTP proxy. It binds host
# loopback, so the container uses host networking. Node fetch ignores proxy
# env unless NODE_USE_ENV_PROXY=1 (and does not support socks5).
proxy_url=${OPENCLAW_PROXY:-http://127.0.98.96:1836}
no_proxy=${OPENCLAW_NO_PROXY:-localhost,127.0.0.1,::1}

follow=1
refresh_skill=0
force_build=0
for arg in "$@"; do
  case "$arg" in
    --no-follow) follow=0 ;;
    --refresh-skill) refresh_skill=1 ;;
    --build) force_build=1 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$arg" >&2; exit 2 ;;
  esac
done

config_dir=$state/openclaw
workspace=$state/workspace
env_file=$state/env
mkdir -p "$config_dir" "$workspace" "$state/tmp"
chmod 700 "$state" "$config_dir" "$workspace" "$state/tmp"

if [ ! -f "$config_dir/openclaw.json" ]; then
  install -m 600 config/openclaw.json "$config_dir/openclaw.json"
  printf 'seeded %s\n' "$config_dir/openclaw.json"
fi

if [ ! -f "$env_file" ]; then
  umask 077
  token=$(openssl rand -hex 24)
  printf 'OPENCLAW_GATEWAY_TOKEN=%s\n' "$token" > "$env_file"
fi
chmod 600 "$env_file"
# shellcheck disable=SC1090
token=$(set -a; . "$env_file"; printf '%s' "${OPENCLAW_GATEWAY_TOKEN:-}")
[ -n "$token" ] || { printf 'error: OPENCLAW_GATEWAY_TOKEN missing from %s\n' "$env_file" >&2; exit 1; }

key_value=
if [ -r "$key_file" ]; then
  key_value=$(cat "$key_file")
fi
if ! podman secret inspect "$secret_name" >/dev/null 2>&1; then
  [ -n "$key_value" ] || { printf 'error: provider key %s not readable or empty\n' "$key_file" >&2; exit 1; }
  printf '%s' "$key_value" | podman secret create "$secret_name" - >/dev/null
  printf 'created podman secret %s from %s\n' "$secret_name" "$key_file"
elif [ -n "$key_value" ]; then
  printf '%s' "$key_value" | podman secret create --replace "$secret_name" - >/dev/null
  printf 'updated podman secret %s from %s\n' "$secret_name" "$key_file"
fi

if [ "$force_build" = 1 ] || ! podman image exists "$image"; then
  ./build.sh
fi

if podman container exists "$name"; then
  if [ "$(podman inspect --format '{{.State.Running}}' "$name")" = true ]; then
    current_key=$(podman exec "$name" sh -c 'tr "\0" "\n" < /proc/1/environ' 2>/dev/null | sed -n 's/^OPENCODE_API_KEY=//p' || true)
    if [ -n "$key_value" ] && [ "$current_key" != "$key_value" ]; then
      printf 'restarting %s with updated provider key\n' "$name"
      podman restart "$name" >/dev/null
    else
      printf 'container %s is already running\n' "$name"
    fi
  else
    podman rm -f "$name" >/dev/null
  fi
fi

tz=$(timedatectl show -p Timezone --value 2>/dev/null || true)
[ -n "$tz" ] || tz=UTC

if ! podman container exists "$name"; then
  podman run -d \
    --name "$name" \
    --hostname openclaw \
    --network host \
    --user 0 \
    --cap-drop=ALL \
    --security-opt=no-new-privileges \
    --read-only \
    --tmpfs /run:rw,size=64m \
    --tmpfs /home/node/.cache:rw,size=512m \
    --tmpfs /home/node/.npm:rw,size=64m \
    --tmpfs /home/node/.local:rw,size=64m \
    --tmpfs /home/node/.config:rw,size=64m \
    --pids-limit=512 \
    --memory=${OPENCLAW_MEMORY:-4g} \
    --secret "source=$secret_name,type=env,target=OPENCODE_API_KEY" \
    --env-file "$env_file" \
    --env HOME=/home/node \
    --env TERM=xterm-256color \
    --env "TZ=$tz" \
    --env "HTTP_PROXY=$proxy_url" \
    --env "HTTPS_PROXY=$proxy_url" \
    --env "http_proxy=$proxy_url" \
    --env "https_proxy=$proxy_url" \
    --env "NO_PROXY=$no_proxy" \
    --env "no_proxy=$no_proxy" \
    --env NODE_USE_ENV_PROXY=1 \
    --env OPENCLAW_STATE_DIR=/home/node/.openclaw \
    --env OPENCLAW_CONFIG_PATH=/home/node/.openclaw/openclaw.json \
    --env OPENCLAW_CONFIG_DIR=/home/node/.openclaw \
    --env OPENCLAW_WORKSPACE_DIR=/home/node/.openclaw/workspace \
    --env OPENCLAW_GATEWAY_PORT=$port \
    --env CLAWHUB_CONFIG_PATH=/home/node/.openclaw/clawhub/config.json \
    --env CLAWHUB_WORKDIR=/home/node/.openclaw/workspace \
    -v "$config_dir:/home/node/.openclaw:rw" \
    -v "$workspace:/home/node/.openclaw/workspace:rw" \
    -v "$state/tmp:/tmp:rw" \
    "$image" \
    node dist/index.js gateway --bind loopback --port $port
fi

printf 'waiting for gateway'
for _ in $(seq 1 60); do
  if podman exec "$name" curl -fsS -o /dev/null "http://127.0.0.1:$port/" 2>/dev/null; then
    printf '\n'
    break
  fi
  printf '.'
  sleep 1
done
podman exec "$name" curl -fsS -o /dev/null "http://127.0.0.1:$port/" >/dev/null 2>&1 || {
  printf '\ngateway did not become ready; logs:\n' >&2
  podman logs --tail 60 "$name" >&2 || true
  exit 1
}

if [ "$refresh_skill" = 1 ] || [ ! -f "$workspace/skills/$skill_slug/SKILL.md" ]; then
  printf 'installing skill %s from ClawHub\n' "$skill_slug"
  if [ "$refresh_skill" = 1 ]; then
    podman exec -w /home/node/.openclaw/workspace "$name" clawhub install --force "$skill_slug"
  else
    podman exec -w /home/node/.openclaw/workspace "$name" clawhub install "$skill_slug"
  fi
fi

printf '\nControl UI: http://127.0.0.1:%s/\nToken:      %s\n' "$port" "$token"
if [ "$follow" = 1 ]; then
  exec podman logs -f "$name"
fi
