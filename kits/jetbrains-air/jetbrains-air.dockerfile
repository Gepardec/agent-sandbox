# syntax=docker/dockerfile:1.7
# JetBrains Air CLI as an overlay: installed with the official installer script, always
# the latest stable release (the installer verifies the SHA-256 of the archive itself).
# The script installs to $HOME/.local/bin, so it runs with a throw-away HOME and the
# binary is then copied to /out/home/agent/.local/bin/air (the sandbox user's own
# ~/.local/bin, where `air update` expects it).
ARG BASE_IMAGE=docker/sandbox-templates:shell-docker
FROM ${BASE_IMAGE} AS build

USER root

RUN set -eu; \
    export HOME=/tmp/air-home; \
    mkdir -p "${HOME}"; \
    curl --proto '=https' --tlsv1.2 -fsSL https://download.jetbrains.com/air-cli/stable/install.sh | bash; \
    mkdir -p /out/home/agent/.local/bin; \
    install -m 0755 "${HOME}/.local/bin/air" /out/home/agent/.local/bin/air; \
    chown -R 1000:1000 /out/home/agent; \
    rm -rf "${HOME}"; \
    echo "air --version: $(/out/home/agent/.local/bin/air --version | head -1)"

FROM scratch
COPY --from=build /out /
