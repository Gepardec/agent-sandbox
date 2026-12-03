# syntax=docker/dockerfile:1.7
# Angular CLI (which ships the MCP server, `ng mcp`) as an overlay: installed at
# build time into /out/usr/local, so nothing is downloaded when a sandbox is
# created. The launcher is a node script (#!/usr/bin/env node), so the composed
# base must provide node ^22.22.3 or ^24.15. npm and npx are installed too.
FROM node:24-slim AS build

ARG ANGULAR_CLI_VERSION=22.3.0

RUN set -eu; \
    npm install -g --prefix /out/usr/local "@angular/cli@${ANGULAR_CLI_VERSION}"; \
    reported="$(NG_CLI_ANALYTICS=false /out/usr/local/bin/ng --version 2>/dev/null | head -1 | tr -d '[:space:]')"; \
    echo "ng --version: ${reported}"; \
    [ "${reported}" = "${ANGULAR_CLI_VERSION}" ] || { \
      echo "pin mismatch: kit declares ${ANGULAR_CLI_VERSION}, ng reports '${reported}'" >&2; \
      exit 1; \
    }; \
    # npm/npx: the claude base ships node but no npm, and the MCP server is
    # started with `npx -y @angular/cli mcp`. Copy npm from the build image and
    # recreate its two launcher symlinks (same relative targets as node:24-slim).
    cp -a /usr/local/lib/node_modules/npm /out/usr/local/lib/node_modules/npm; \
    ln -s ../lib/node_modules/npm/bin/npm-cli.js /out/usr/local/bin/npm; \
    ln -s ../lib/node_modules/npm/bin/npx-cli.js /out/usr/local/bin/npx; \
    echo "npx --version: $(/out/usr/local/bin/npx --version)"; \
    chown -R 0:0 /out

FROM scratch
COPY --from=build /out /
