#!/bin/bash
# IMPORTANT: this script must live in <project>/sbx-acp/ (the project folder is what the sandbox mounts).
# The sandbox name (also the acp.json entry name) is "<name of the project folder containing sbx-acp/acp.sh>-<agent>", with '_' and ' ' replaced by '-'.

# Agents this script can run (space separated); used by init, the readme and the dispatch below.
# To add an agent: append its name here and define a function run_<agent> (see run_claude).
SUPPORTED_AGENTS="claude"

# Sandbox name, also used as the acp.json entry name: "<project folder>-<agent>" with '_' and ' ' replaced by '-'.
# usage: sandbox_name <project-dir> <agent>
sandbox_name() {
    printf '%s-%s' "$(basename "$1" | tr '_ ' '--')" "$2"
}

# Download/update this script from GitHub into ./sbx-acp/ of a project (run by hand, not by the IDE):
#   cd /path/to/your/project && curl -fsSL https://raw.githubusercontent.com/Gepardec/agent-sandbox/main/acp.sh | bash -s self-install
#   ./sbx-acp/acp.sh self-install     (update, once downloaded)
# Installs into the current directory ($PWD). Always downloads (when piped there is no file to copy).
# Override (environment): ACP_REF  branch, tag or commit to fetch (default: main)
if [ "${1:-}" = "self-install" ]; then
    set -eu
    PROJECT="${PWD}"
    mkdir -p "${PROJECT}/sbx-acp" || exit 1
    DEST_DIR="${PROJECT}/sbx-acp"
    URL="https://raw.githubusercontent.com/Gepardec/agent-sandbox/${ACP_REF:-main}/acp.sh"
    mkdir -p "${DEST_DIR}"
    TMP="$(mktemp "${DEST_DIR}/.acp.sh.XXXXXX")"
    trap 'rm -f "${TMP}"' EXIT
    echo "Downloading ${URL}"
    curl -fsSL "${URL}" -o "${TMP}" < /dev/null
    # Sanity check before replacing a working copy: a bash script that parses.
    head -n 1 "${TMP}" | grep -q '^#!/bin/bash' || { echo "Download is not acp.sh, aborting" >&2; exit 1; }
    bash -n "${TMP}" || { echo "Downloaded acp.sh has syntax errors, aborting" >&2; exit 1; }
    chmod 755 "${TMP}"
    mv -f "${TMP}" "${DEST_DIR}/acp.sh"
    trap - EXIT
    echo "Installed ${DEST_DIR}/acp.sh"
    echo
    echo "Next: ${DEST_DIR}/acp.sh init claude"
    exit 0
fi

ACP_JSON="${HOME}/.jetbrains/acp.json"

# Run jq on ${ACP_JSON} with the given filter/args and replace the file with the result.
# usage: acp_json_edit <jq args...>
acp_json_edit() {
    local tmp
    tmp="$(mktemp "${ACP_JSON}.XXXXXX")" || return 1
    if ! jq "$@" "${ACP_JSON}" > "${tmp}"; then
        rm -f "${tmp}"
        return 1
    fi
    mv -f "${tmp}" "${ACP_JSON}"
}

# Add the entry "<NAME>" to ~/.jetbrains/acp.json (skipped if already present).
# The file and the sections default_mcp_settings / agent_servers are created if missing.
# Needs jq and a plain JSON file (no comments).
# usage: acp_json_register <name> <command> <agent>
acp_json_register() {
    local NAME="$1" ENTRY_CMD="$2" AGENT_NAME="$3"
    if ! command -v jq > /dev/null 2>&1; then
        echo "jq is required to edit ${ACP_JSON}, please install it" >&2
        return 1
    fi
    mkdir -p "$(dirname "${ACP_JSON}")" || return 1
    if [ ! -s "${ACP_JSON}" ]; then
        printf '{}\n' > "${ACP_JSON}" || return 1
    fi
    if jq -e --arg name "${NAME}" '.agent_servers[$name] != null' "${ACP_JSON}" > /dev/null 2>&1; then
        echo "${ACP_JSON} already has \"${NAME}\", skipped"
        return 0
    fi
    acp_json_edit --arg name "${NAME}" --arg cmd "${ENTRY_CMD}" --arg agent "${AGENT_NAME}" '
        .default_mcp_settings //= {use_custom_mcp: false, use_idea_mcp: false}
        | .agent_servers //= {}
        | .agent_servers[$name] = {command: $cmd, args: [$agent]}' \
        || { echo "could not patch ${ACP_JSON} (invalid JSON?), add \"${NAME}\" by hand" >&2; return 1; }
    echo "added \"${NAME}\" to ${ACP_JSON}"
}

# Remove the entry "<NAME>" from ~/.jetbrains/acp.json.
# usage: acp_json_unregister <name>
acp_json_unregister() {
    local NAME="$1"
    [ -s "${ACP_JSON}" ] || return 0
    command -v jq > /dev/null 2>&1 || { echo "jq is required to edit ${ACP_JSON}, remove \"${NAME}\" by hand" >&2; return 1; }
    if ! jq -e --arg name "${NAME}" '.agent_servers[$name] != null' "${ACP_JSON}" > /dev/null 2>&1; then
        echo "${ACP_JSON} has no \"${NAME}\", nothing to remove"
        return 0
    fi
    acp_json_edit --arg name "${NAME}" 'del(.agent_servers[$name])' \
        || { echo "could not patch ${ACP_JSON}, remove \"${NAME}\" by hand" >&2; return 1; }
    echo "removed \"${NAME}\" from ${ACP_JSON}"
}

# Write one readme section with a command that merges an MCP server entry into <project>/.mcp.json.
# The readme lives in <project>/sbx-acp/, the .mcp.json one folder up, so the path is absolute
# and the command works from any directory.
# usage: readme_mcp_entry <project dir> <title> <server name> <entry json>
readme_mcp_entry() {
    printf '=== %s\n[source,shell]\n----\n' "$2"
    printf "M='%s/.mcp.json'\n" "$1"
    printf "[ -f \"\$M\" ] || echo '{}' > \"\$M\"\n"
    printf "jq '.mcpServers[\"%s\"] = %s' \"\$M\" > \"\$M.tmp\" && mv \"\$M.tmp\" \"\$M\"\n" "$3" "$4"
    printf -- '----\n\n'
}

# Set up the current directory as a project (run by hand in a terminal, not by the IDE):
#   ./sbx-acp/acp.sh init [<agent>]      (agent: one of SUPPORTED_AGENTS, default claude)
# Run it from the project root (see self-install).
# Ignores ./sbx-acp/ in ./.gitignore (created if missing, even without a git repo) and
# writes ./sbx-acp/readme.adoc and the run configuration .run/acp_watch_<agent>.run.xml.
# Also adds the acp.json entry (see acp_json_register); watch re-adds it on each project open and removes it on close.
if [ "${1:-}" = "init" ]; then
    AGENT_NAME="${2:-claude}"
    case " ${SUPPORTED_AGENTS} " in
        *" ${AGENT_NAME} "*) ;;
        *) echo "unsupported agent '${AGENT_NAME}' (${SUPPORTED_AGENTS// /, })" >&2; exit 1 ;;
    esac
    PROJECT="${PWD}"
    mkdir -p "${PROJECT}/sbx-acp" || exit 1
    if ! grep -qxE '/?sbx-acp/?' "${PROJECT}/.gitignore" 2> /dev/null; then
        printf '/sbx-acp/\n' >> "${PROJECT}/.gitignore"
        echo "added /sbx-acp/ to ${PROJECT}/.gitignore (created if missing)"
    fi
    NAME="$(sandbox_name "${PROJECT}" "${AGENT_NAME}")"
    # Cheat sheet with hard-coded sandbox names (<project folder>-<agent>) for all agent variants.
    PROJECT_SLUG="$(basename "${PROJECT}" | tr '_ ' '--')"
    {
        printf '= Sandbox cheat sheet: %s\n\n' "${PROJECT_SLUG}"
        # The Angular and Quarkus MCP servers run inside the sandbox (stdio, installed by the kits);
        # the agent finds them via .mcp.json in the project root. One section per server, each merges
        # its entry into .mcp.json (created if missing) and leaves other entries alone.
        # The IntelliJ MCP server is attached from outside by acp.sh and is not listed.
        printf '== MCP servers inside the sandbox (.mcp.json)\n\n'
        printf 'One entry per server, runnable from any directory. Each command adds or replaces only its own entry in the `.mcp.json` of the project (one folder above `sbx-acp/`, needs `jq`). The IntelliJ MCP server is attached from outside by `acp.sh`.\n\n'
        readme_mcp_entry "${PROJECT}" "Angular MCP" "angular-cli" '{"type":"stdio","command":"npx","args":["-y","@angular/cli","mcp"]}'
        readme_mcp_entry "${PROJECT}" "Quarkus MCP" "quarkus-agent" '{"type":"stdio","command":"quarkus-agent-mcp","args":[]}'
        for README_AGENT in ${SUPPORTED_AGENTS}; do
            RS="$(sandbox_name "${PROJECT}" "${README_AGENT}")"
            printf '== %s\n\n' "${README_AGENT}"
            printf '=== Bash in sandbox\n[source,shell]\n----\nsbx exec -it "%s" bash\n----\n\n' "${RS}"
            printf '=== JetBrains Air login\n[source,shell]\n----\n'
            printf "sbx exec -it '%s' bash -lc 'export PATH=\"\$HOME/.local/bin:\$PATH\"; air login && air agents add %s && air status'\n" "${RS}" "${README_AGENT}"
            printf -- '----\n\n'
            printf '=== OpenSpec init\n[source,shell]\n----\n'
            printf "sbx exec -it '%s' bash -lc 'export PATH=\"\$HOME/.local/bin:\$PATH\"; openspec init --tools %s --scope project'\n" "${RS}" "${README_AGENT}"
            printf -- '----\n\n'
            printf '=== Delete sandbox\n[source,shell]\n----\nsbx rm -f "%s"\n----\n\n' "${RS}"
        done
    } > "${PROJECT}/sbx-acp/readme.adoc"
    echo "wrote ${PROJECT}/sbx-acp/readme.adoc"
    # Run configuration "acp watch <agent>" for Settings > Tools > Startup Tasks (see watch below).
    RUNCFG_DIR="${PROJECT}/.run"
    RUNCFG="${RUNCFG_DIR}/acp_watch_${AGENT_NAME}.run.xml"
    mkdir -p "${RUNCFG_DIR}" || exit 1
    if [ -e "${RUNCFG}" ]; then
        echo "${RUNCFG} already exists, skipped"
    else
        cat > "${RUNCFG}" <<XML
<component name="ProjectRunConfigurationManager">
  <configuration default="false" name="acp watch ${AGENT_NAME}" type="ShConfigurationType">
    <option name="SCRIPT_TEXT" value="" />
    <option name="INDEPENDENT_SCRIPT_PATH" value="true" />
    <option name="SCRIPT_PATH" value="\$PROJECT_DIR\$/sbx-acp/acp.sh" />
    <option name="SCRIPT_OPTIONS" value="watch ${AGENT_NAME}" />
    <option name="INDEPENDENT_SCRIPT_WORKING_DIRECTORY" value="true" />
    <option name="SCRIPT_WORKING_DIRECTORY" value="\$PROJECT_DIR\$" />
    <option name="INDEPENDENT_INTERPRETER_PATH" value="true" />
    <option name="INTERPRETER_PATH" value="/bin/bash" />
    <option name="INTERPRETER_OPTIONS" value="" />
    <option name="EXECUTE_IN_TERMINAL" value="false" />
    <option name="EXECUTE_SCRIPT_FILE" value="true" />
    <envs />
    <method v="2" />
  </configuration>
</component>
XML
        echo "wrote ${RUNCFG}"
    fi
    acp_json_register "${NAME}" "${PROJECT}/sbx-acp/acp.sh" "${AGENT_NAME}" || exit 1
    echo "Next: add run configuration 'acp watch ${AGENT_NAME}' in Settings > Tools > Startup Tasks"
    exit 0
fi

# Register the ACP entry while the project is open (run by the IDE as Startup Task, see init):
#   acp.sh watch <agent>
# Adds the entry to ~/.jetbrains/acp.json (an existing entry is kept), then blocks. When the
# project/IDE closes, the IDE terminates this process, the entry is removed again and the sandbox is stopped (sbx stop).
# (After kill -9 or an IDE crash the entry stays; the next watch simply keeps it.)
if [ "${1:-}" = "watch" ]; then
    AGENT_NAME="${2:-claude}"
    case " ${SUPPORTED_AGENTS} " in
        *" ${AGENT_NAME} "*) ;;
        *) echo "unsupported agent '${AGENT_NAME}' (${SUPPORTED_AGENTS// /, })" >&2; exit 1 ;;
    esac
    WATCH_DIR="$(cd "$(dirname "$0")" && pwd)"
    if [ "$(basename "${WATCH_DIR}")" = "sbx-acp" ]; then
        PROJECT="$(dirname "${WATCH_DIR}")"
    else
        PROJECT="${WATCH_DIR}"
    fi
    NAME="$(sandbox_name "${PROJECT}" "${AGENT_NAME}")"
    acp_json_register "${NAME}" "${PROJECT}/sbx-acp/acp.sh" "${AGENT_NAME}" || exit 1
    SANDBOX_NAME="${NAME}"
    watch_cleanup() {
        trap - EXIT
        acp_json_unregister "${NAME}"
        if command -v sbx > /dev/null 2>&1; then
            echo "stopping sandbox ${SANDBOX_NAME}"
            sbx stop "${SANDBOX_NAME}" < /dev/null || echo "could not stop sandbox ${SANDBOX_NAME}" >&2
        fi
    }
    trap 'watch_cleanup; exit 0' TERM HUP INT
    trap watch_cleanup EXIT
    # sleep in background + wait, so the trap runs immediately on a signal.
    sleep 2147483647 &
    wait $!
    exit 0
fi

# Script directory = directory of $0 (without the script name). When called via a
# symbolic link, $0 is the link path, so everything ends up next to the link.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# Called via ./sbx-acp/acp.sh: the project root is the parent folder.
if [ "$(basename "${SCRIPT_DIR}")" = "sbx-acp" ]; then
    SCRIPT_DIR="$(dirname "${SCRIPT_DIR}")"
fi
# All files acp.sh produces (logs, generated login scripts) live in ./sbx-acp.
ACP_DIR="${SCRIPT_DIR}/sbx-acp"
LOGDIR="${ACP_DIR}/logs"
mkdir -p "${LOGDIR}"
# One log file per run: acp_yyyy-mm-dd_hh-mm-ss.log
LOGFILE="${LOGDIR}/acp_$(date '+%Y-%m-%d_%H-%M-%S').log"

# Standard log format: <ISO-8601 timestamp> [<LEVEL>] [pid <PID>] <message>
log() {
    local level="$1"
    shift
    printf '%s [%s] [pid %s] %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "${level}" "$$" "$*" >> "${LOGFILE}"
}

SANDBOX="$(sandbox_name "${SCRIPT_DIR}" "${1}")"
# Optional second arg "no-air-login": install air, but do not log in.
AIR_LOGIN=1
if [ "${2:-}" = "no-air-login" ]; then
    AIR_LOGIN=0
fi
# Meta information: arguments and working directory
log INFO "---- acp.sh start ----"
log INFO "script: $0"
log INFO "script dir: ${SCRIPT_DIR}"
log INFO "arg count: $#"
i=1
for arg in "$@"; do
    log INFO "arg ${i}: ${arg}"
    i=$((i + 1))
done
log INFO "working directory: ${PWD}"
log INFO "sandbox name: ${SANDBOX}"

# stdout is reserved for the ACP JSON protocol -> send all stderr to the log.
exec 2>> "${LOGFILE}"

# The IDE starts this script in its own cache directory, so mount the script's
# directory (the project, or wherever the symlink lives) instead of $PWD.
WORKSPACE="${SCRIPT_DIR}"
log INFO "workspace: ${WORKSPACE}"

# sbx must be installed and logged in, otherwise abort. Version goes to the log.
# (stdout is reserved for the ACP protocol, so errors only go to the log.)
check_sbx() {
    if ! command -v sbx > /dev/null 2>&1; then
        log ERROR "sbx is not installed (not found in PATH), aborting"
        exit 1
    fi
    local version
    version="$(sbx version < /dev/null 2>&1)"
    log INFO "sbx version: $(printf '%s' "${version}" | tr '\n' ' ')"
    # `sbx diagnose --json` has an "authentication" check (status pass/fail). The exit
    # code of diagnose is not usable: it is non-zero for any unrelated failed check.
    local diag
    diag="$(sbx diagnose --json --no-input < /dev/null 2>&1)"
    if ! printf '%s\n' "${diag}" | grep -A2 '"id": "authentication"' | grep -q '"status": "pass"'; then
        log ERROR "sbx is not logged in, run 'sbx login' in a terminal and restart the agent"
        exit 1
    fi
    log INFO "sbx is logged in"
}
check_sbx

AGENT="${1}"

# Create the sandbox if it does not exist yet.
# The MCP set is static (--static-mcp none): the agent cannot load MCP servers
# itself, servers are only attached from outside via `sbx mcp load` (see add_intellij_mcp).
# usage: ensure_sandbox <image> [extra sbx create args...]
ensure_sandbox() {
    local image="$1"
    shift
    if sbx ls -q 2>> "${LOGFILE}" | grep -Fxq "${SANDBOX}"; then
        log INFO "sandbox ${SANDBOX} already exists"
        return 0
    fi
    log INFO "sandbox ${SANDBOX} not found, creating it (image: ${image} $*)"
    # The workspace goes last; .run/ is mounted additionally as read-only (":ro"),
    # so the agent cannot change the IDE run configurations.
    local ro_mounts=()
    if [ -d "${WORKSPACE}/.run" ]; then
        ro_mounts+=("${WORKSPACE}/.run:ro")
    fi
    if ! sbx create --no-input --static-mcp none --name "${SANDBOX}" "${image}" "$@" "${WORKSPACE}" ${ro_mounts[@]+"${ro_mounts[@]}"} >> "${LOGFILE}" 2>&1; then
        log ERROR "failed to create sandbox ${SANDBOX}"
        exit 1
    fi
    log INFO "sandbox ${SANDBOX} created"
}

# Default model and effort for Claude Code. Passed as environment variables, so
# they survive `air agents add` rewriting ~/.claude/settings.json in the sandbox.
CLAUDE_DEFAULT_MODEL="claude-sonnet-5-5"
CLAUDE_DEFAULT_EFFORT="medium"

# Kits (mixins), see kits/<name>/<name>.yaml:
#   openspec - installs the OpenSpec CLI
#   jetbrains-air - installs the latest JetBrains Air CLI (formerly central)
#   angular-mcp - installs the Angular CLI (`ng mcp` is the Angular MCP server)
#   quarkus-agent-mcp - installs Java 25, Maven and the Quarkus Agent MCP server (`quarkus-agent-mcp`)
# Default: unpinned git references (follow the default branch of this repo).
# If KIT_LOCAL is set, it is taken as the directory that contains the kit
# directories (<KIT_LOCAL>/openspec, <KIT_LOCAL>/jetbrains-air, <KIT_LOCAL>/angular-mcp, <KIT_LOCAL>/quarkus-agent-mcp), e.g. KIT_LOCAL=~/bin/kits.
KIT_GIT_BASE="git+https://github.com/Gepardec/agent-sandbox.git#dir=kits"
if [ -n "${KIT_LOCAL:-}" ]; then
    OPENSPEC_KIT="${KIT_LOCAL%/}/openspec"
    JETBRAINS_AIR_KIT="${KIT_LOCAL%/}/jetbrains-air"
    ANGULAR_MCP_KIT="${KIT_LOCAL%/}/angular-mcp"
    QUARKUS_AGENT_MCP_KIT="${KIT_LOCAL%/}/quarkus-agent-mcp"
else
    OPENSPEC_KIT="${KIT_GIT_BASE}/openspec"
    JETBRAINS_AIR_KIT="${KIT_GIT_BASE}/jetbrains-air"
    ANGULAR_MCP_KIT="${KIT_GIT_BASE}/angular-mcp"
    QUARKUS_AGENT_MCP_KIT="${KIT_GIT_BASE}/quarkus-agent-mcp"
fi
log INFO "openspec kit: ${OPENSPEC_KIT}"
log INFO "jetbrains-air kit: ${JETBRAINS_AIR_KIT}"
log INFO "angular-mcp kit: ${ANGULAR_MCP_KIT}"
log INFO "quarkus-agent-mcp kit: ${QUARKUS_AGENT_MCP_KIT}"

# Keep an agent's state (session transcripts, memory, ...) outside the sandbox:
# ./sbx-acp/<name> is part of the mounted workspace, so it survives `sbx rm`. The given
# path in the sandbox becomes a symlink to it. An existing directory is copied over
# first. Only that one path is moved; auth and kit config stay.
# usage: persist_state <name> <path in the sandbox, e.g. ~/.claude/projects>
persist_state() {
    local name="$1" path="$2"
    local target="${ACP_DIR}/${name}"
    mkdir -p "${target}"
    # ${path} is left unquoted on purpose so a leading ~ expands in the sandbox.
    if sbx_run "if [ -L ${path} ]; then ln -sfn '${target}' ${path}; elif [ -d ${path} ]; then cp -a ${path}/. '${target}'/ && rm -rf ${path} && ln -s '${target}' ${path}; else mkdir -p \"\$(dirname ${path})\" && ln -s '${target}' ${path}; fi"; then
        log INFO "state persisted: ${path} -> ${target}"
    else
        log WARN "could not link ${path} to ${target}; state is lost on sandbox removal"
    fi
}

# Claude Code: run claude-agent-acp in the sandbox (ACP over stdio).
run_claude() {
    ensure_sandbox sbx/claude:latest --kit sbx/claude-acp:latest --kit "${OPENSPEC_KIT}" --kit "${JETBRAINS_AIR_KIT}" --kit "${ANGULAR_MCP_KIT}" --kit "${QUARKUS_AGENT_MCP_KIT}"
    persist_state claude-projects "~/.claude/projects"
    ensure_air
    add_intellij_mcp
    log_ready_banner "claude-agent-acp" "${CLAUDE_DEFAULT_MODEL}" "${CLAUDE_DEFAULT_EFFORT}"
    log INFO "connecting: sbx exec -i ${SANDBOX} claude-agent-acp (model ${CLAUDE_DEFAULT_MODEL}, effort ${CLAUDE_DEFAULT_EFFORT})"
    exec sbx exec -i "${SANDBOX}" env \
        ANTHROPIC_MODEL="${CLAUDE_DEFAULT_MODEL}" \
        CLAUDE_CODE_EFFORT_LEVEL="${CLAUDE_DEFAULT_EFFORT}" \
        claude-agent-acp
}

# Run a non-interactive command inside the sandbox. stdin is detached and stdout
# goes to the log, so nothing interferes with the ACP stream of the IDE.
# Tools installed into ~/.local/bin (e.g. openspec) are not always on PATH for sbx exec.
sbx_run() {
    sbx exec -t "${SANDBOX}" bash -lc "export PATH=\"\$HOME/.local/bin:\$PATH\"; $*" < /dev/null >> "${LOGFILE}" 2>&1
}

# IntelliJ MCP server (built-in IDE server), added to sbx after `air agents add`.
INTELLIJ_MCP_NAME="intellij"
INTELLIJ_MCP_URL="http://127.0.0.1:64342/stream"

# Interactive login command with agent and sandbox name hard coded (same command as
# in the generated ./sbx-acp/readme.adoc), to be run in a terminal.
AIR_LOGIN_CMD="sbx exec -it '${SANDBOX}' bash -lc 'export PATH=\"\$HOME/.local/bin:\$PATH\"; air login && air agents add ${AGENT} && air status'"

# Register the IntelliJ MCP server in sbx and load it into the sandbox.
# Failures (e.g. server already registered) are logged, not fatal.
add_intellij_mcp() {
    if sbx mcp add "${INTELLIJ_MCP_NAME}" --url "${INTELLIJ_MCP_URL}" < /dev/null >> "${LOGFILE}" 2>&1; then
        log INFO "mcp server added: ${INTELLIJ_MCP_NAME} (${INTELLIJ_MCP_URL})"
    else
        log WARN "could not add mcp server ${INTELLIJ_MCP_NAME} (maybe it already exists)"
    fi
    if sbx mcp load "${INTELLIJ_MCP_NAME}" --sandbox="${SANDBOX}" < /dev/null >> "${LOGFILE}" 2>&1; then
        log INFO "mcp server ${INTELLIJ_MCP_NAME} loaded in ${SANDBOX}"
    else
        log WARN "could not load mcp server ${INTELLIJ_MCP_NAME} in ${SANDBOX}"
    fi
}

# Write a big, hard to miss message to the log: the user has to log in.
# (stdout is reserved for the ACP protocol, so the log is the only place.)
log_login_banner() {
    local line
    while IFS= read -r line; do
        log WARN "${line}"
    done <<EOF
################################################################################
##                                                                            ##
##   LOGIN REQUIRED: air is not logged in in sandbox ${SANDBOX}
##                                                                            ##
##   The agent will not work until you log in. Trigger the login by running   ##
##   this command in a terminal (also in ${ACP_DIR}/readme.adoc):
##                                                                            ##
##       ${AIR_LOGIN_CMD}
##                                                                            ##
##   Then restart the agent in the IDE.                                       ##
##                                                                            ##
################################################################################
EOF
}

# Write a friendly "ready" message to the log once the sandbox is set up and the
# ACP agent is about to be started.
# usage: log_ready_banner <acp command> <model> <effort>
log_ready_banner() {
    local line
    while IFS= read -r line; do
        log INFO "${line}"
    done <<EOF
================================================================================
  ✔ READY: agent '${AGENT}' is up and connecting to the IDE
--------------------------------------------------------------------------------
  sandbox    ${SANDBOX}
  workspace  ${WORKSPACE}
  command    $1
  model      $2 (effort: $3)
  mcp        ${INTELLIJ_MCP_NAME} (${INTELLIJ_MCP_URL})
  log        ${LOGFILE}
================================================================================
EOF
}

# Remove ANSI escape sequences (CSI, OSC) and carriage returns from stdin.
strip_ansi() {
    sed -E $'s/\x1b\\[[0-9;?]*[ -\\/]*[@-~]//g; s/\x1b\\][^\x07\x1b]*(\x07|\x1b\\\\)//g; s/\x1b[@-Z\\\\-_]//g; s/\r//g'
}

# Make sure air (installed by the jetbrains-air kit) is configured in the sandbox.
# Login is interactive and cannot happen here -> the user runs AIR_LOGIN_CMD.
ensure_air() {
    # air itself is installed by the jetbrains-air kit.
    # A sandbox created before the kit existed has neither -> recreate it.
    if sbx_run "command -v air"; then
        log INFO "air installed in ${SANDBOX}"
    else
        log ERROR "air not found in ${SANDBOX}: it is provided by the jetbrains-air kit; remove the sandbox (sbx rm ${SANDBOX}) so it is recreated with the kit"
        exit 1
    fi

    # Set analytics consent explicitly, otherwise `air login` asks for it
    # interactively on the first run (it only asks while the value is "not set").
    if sbx_run "air config set google-analytics off"; then
        log INFO "air analytics/error reports turned off"
    else
        log WARN "could not turn off air analytics in ${SANDBOX}"
    fi

    # Login and agent setup run inside the sandbox; AIR_LOGIN_CMD does the
    # same interactively from a terminal.
    if [ "${AIR_LOGIN}" -eq 0 ]; then
        log INFO "no-air-login given: air is installed, skipping login, add and status check"
        return 0
    fi
    sbx_run "air login && air agents add ${AGENT}" \
        || log WARN "air login/add failed in ${SANDBOX}"

    # Without a tty air status prints nothing to the log, so capture its
    # output into a variable and write it line by line.
    local status_out status_rc status_line
    # air emits ANSI colors and terminal queries (OSC/CSI sequences), which
    # show up as garbage in the log -> disable colors and strip what is left.
    status_out="$(sbx exec "${SANDBOX}" bash -lc 'export PATH="$HOME/.local/bin:$PATH"; NO_COLOR=1 TERM=dumb air status' < /dev/null 2>&1)"
    status_rc=$?
    status_out="$(printf '%s' "${status_out}" | strip_ansi)"
    while IFS= read -r status_line; do
        log INFO "air status: ${status_line}"
    done <<< "${status_out}"
    if [ "${status_rc}" -ne 0 ]; then
        log_login_banner
    fi
}

# Dispatch to run_<agent> (defined above) for any agent listed in SUPPORTED_AGENTS.
if [ -z "${AGENT}" ]; then
    log ERROR "no agent given (arg 1), expected one of: ${SUPPORTED_AGENTS// /, }"
    exit 1
fi
case " ${SUPPORTED_AGENTS} " in
    *" ${AGENT} "*) "run_${AGENT}" ;;
    *)
        log ERROR "unsupported agent '${AGENT}', expected one of: ${SUPPORTED_AGENTS// /, }"
        exit 1
        ;;
esac
