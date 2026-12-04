# syntax=docker/dockerfile:1.7
# Quarkus Agent MCP as an overlay: a JDK 25 (Temurin) + Maven, the pinned,
# checksum-verified uber-jar and a `quarkus-agent-mcp` launcher, all staged at
# build time into /out/usr/local so nothing is downloaded when a sandbox is
# created. The sandbox base ships no Java. A full JDK (not a JRE) is needed:
# Quarkus dev mode compiles the project. Maven is what `quarkus_create` uses to
# scaffold projects (the alternatives are the Quarkus CLI or JBang).
FROM maven:3-eclipse-temurin-25 AS build

ARG QUARKUS_AGENT_MCP_VERSION=1.2.16
# SHA256 of quarkus-agent-mcp-<version>-runner.jar (GitHub release asset digest).
# Must be updated together with the version.
ARG QUARKUS_AGENT_MCP_SHA256=414ab412940d1f4f8bd15fd7e334eba2889162b482478fde7127f02c51a3a9ef

RUN set -eu; \
    mkdir -p /out/usr/local/lib /out/usr/local/bin /out/usr/local/share/quarkus-agent-mcp; \
    cp -a /opt/java/openjdk /out/usr/local/lib/jdk; \
    cp -a /usr/share/maven /out/usr/local/lib/maven; \
    ln -s ../lib/jdk/bin/java /out/usr/local/bin/java; \
    ln -s ../lib/jdk/bin/javac /out/usr/local/bin/javac; \
    ln -s ../lib/maven/bin/mvn /out/usr/local/bin/mvn; \
    curl --proto '=https' --tlsv1.2 -fsSL -o /out/usr/local/share/quarkus-agent-mcp/quarkus-agent-mcp-runner.jar \
      "https://github.com/quarkusio/quarkus-agent-mcp/releases/download/${QUARKUS_AGENT_MCP_VERSION}/quarkus-agent-mcp-${QUARKUS_AGENT_MCP_VERSION}-runner.jar"; \
    echo "${QUARKUS_AGENT_MCP_SHA256}  /out/usr/local/share/quarkus-agent-mcp/quarkus-agent-mcp-runner.jar" | sha256sum -c -; \
    printf '%s\n' '#!/bin/sh' \
      'exec /usr/local/lib/jdk/bin/java -jar /usr/local/share/quarkus-agent-mcp/quarkus-agent-mcp-runner.jar "$@"' \
      > /out/usr/local/bin/quarkus-agent-mcp; \
    chmod 0755 /out/usr/local/bin/quarkus-agent-mcp; \
    # Smoke test: the JDK runs from its new location and is Java 25.
    /out/usr/local/lib/jdk/bin/java -version; \
    /out/usr/local/lib/jdk/bin/javac -version; \
    JAVA_HOME=/out/usr/local/lib/jdk /out/usr/local/bin/mvn -version | head -1; \
    chown -R 0:0 /out

FROM scratch
COPY --from=build /out /
# JAVA_HOME is what Maven, Quarkus dev mode and most tooling look for.
ENV JAVA_HOME=/usr/local/lib/jdk
