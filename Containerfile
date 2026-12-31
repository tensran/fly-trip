# Thin wrapper around the official OpenClaw runtime image.
#
# The Gateway itself is never modified: it comes from
# docker.io/openclaw/openclaw:latest exactly as published. This layer only adds
# the two CLIs the FlyAI test needs:
#   - clawhub             installs the skill from ClawHub
#   - @fly-ai/flyai-cli   the `flyai` binary the skill shells out to
FROM docker.io/openclaw/openclaw:latest

ARG CLAWHUB_VERSION=0.27.0
ARG FLYAI_CLI_VERSION=1.0.16

USER 0
# containers.conf may inject a host-loopback proxy that is unreachable from the
# build network namespace; npm goes direct instead.
RUN env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy \
      -u ALL_PROXY -u all_proxy \
      npm install --global --no-fund --no-audit \
      "clawhub@${CLAWHUB_VERSION}" \
      "@fly-ai/flyai-cli@${FLYAI_CLI_VERSION}" \
 && npm cache clean --force

USER node
