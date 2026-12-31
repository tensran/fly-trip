#!/usr/bin/env bash
# Stop and remove the container. State under ./state is kept.
set -euo pipefail
name=${CONTAINER_NAME:-openclaw-flyai}
podman rm -f "$name" 2>/dev/null || true
printf 'stopped %s\n' "$name"
