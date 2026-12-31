#!/usr/bin/env bash
# Two-level acceptance for the flyai setup.
#   1. flyai CLI inside the container returns parseable JSON (no model spend)
#   2. openclaw agent exec answers a travel question through the flyai skill
#
# The container must be running (./run.sh --no-follow).
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
name=${CONTAINER_NAME:-openclaw-flyai}
workspace=/home/node/.openclaw/workspace
query=${FLYAI_TEST_QUERY:-杭州三日游}
prompt=${OPENCLAW_TEST_PROMPT:-使用 flyai 技能查询杭州三日游的酒店，给出带预订链接的简短结果}
out=${TEST_OUTPUT_DIR:-$here/state/test}

mkdir -p "$out"
podman container exists "$name" >/dev/null 2>&1 || { printf 'error: %s not running; start with ./run.sh --no-follow\n' "$name" >&2; exit 1; }

printf '== 1/2 flyai CLI\n'
if ! podman exec "$name" flyai keyword-search --query "$query" > "$out/flyai.json"; then
  printf 'FAIL: flyai keyword-search exited non-zero\n' >&2
  exit 1
fi
jq -e . "$out/flyai.json" >/dev/null || { printf 'FAIL: flyai output is not JSON\n' >&2; exit 1; }
printf 'ok: %s bytes of JSON\n' "$(wc -c < "$out/flyai.json")"

printf '== 2/2 openclaw agent exec\n'
podman exec -w "$workspace" "$name" \
  node /app/dist/index.js agent exec "$prompt" --json > "$out/agent.json" || {
    printf 'FAIL: openclaw agent exec exited non-zero\n' >&2
    exit 1
  }
jq -e '.ok == true and (.final | length > 0)' "$out/agent.json" >/dev/null || {
  printf 'FAIL: agent turn did not succeed\n' >&2
  jq -r '.error.message? // empty' "$out/agent.json" >&2 || true
  exit 1
}
jq -e '.toolSummary.tools | index("exec")' "$out/agent.json" >/dev/null || {
  printf 'FAIL: agent never called exec (skill not used?)\n' >&2
  jq '.toolSummary' "$out/agent.json" >&2
  exit 1
}

printf 'ok: tools=%s\n' "$(jq -r '.toolSummary.tools | join(",")' "$out/agent.json")"
printf '\nfinal:\n%s\n' "$(jq -r '.final' "$out/agent.json")"
