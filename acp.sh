#!/bin/bash
# IMPORTANT: this script must live in the folder that the sandbox should mount.
# A symbolic link to the script is sufficient.
# The sandbox name (also the acp.json entry name) is "<name of the project folder containing sbx-acp/acp.sh>-<agent>", with '_' and ' ' replaced by '-'.

# Agents this script can run (space separated); used by init, the readme and the dispatch below.
SUPPORTED_AGENTS="claude junie"

# Sandbox name, also used as the acp.json entry name: "<project folder>-<agent>" with '_' and ' ' replaced by '-'.
# usage: sandbox_name <project-dir> <agent>
sandbox_name() {
    printf '%s-%s' "$(basename "$1" | tr '_ ' '--')" "$2"
}

# Download/update this script from GitHub into ./sbx-acp/ of a project (run by hand, not by the IDE):
#   cd /path/to/your/project && curl -fsSL https://raw.githubusercontent.com/Gepardec/agent-sandbox/main/acp.sh | bash -s self-install
#   ./sbx-acp/acp.sh self-install [project-dir]     (update, once downloaded)
# project-dir defaults to $PWD. Always downloads (when piped there is no file to copy).
# Override (environment): ACP_REF  branch, tag or commit to fetch (default: main)
if [ "${1:-}" = "self-install" ]; then
    set -eu
    PROJECT="$(cd "${2:-$PWD}" && pwd)"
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

# Add the entry "<NAME>" to ~/.jetbrains/acp.json (skipped if already present).
# usage: acp_json_register <name> <command> <agent>
acp_json_register() {
    local NAME="$1" ENTRY_CMD="$2" AGENT_NAME="$3" TMP_JSON
    # Register the agent in the JetBrains acp.json (JSON with // comments, so no jq):
    # skipped if an entry with this name already exists; file and the sections
    # default_mcp_settings / agent_servers are created if missing.
    mkdir -p "$(dirname "${ACP_JSON}")" || return 1
    if [ ! -s "${ACP_JSON}" ]; then
        printf '{\n}\n' > "${ACP_JSON}" || return 1
    fi
    # Add a missing top-level section right after the opening "{" of the file.
    ensure_section() {
        local key="$1" block="$2" tmp
        grep -v '^[[:space:]]*//' "${ACP_JSON}" | grep -q "\"${key}\"" && return 0
        tmp="$(mktemp "${ACP_JSON}.XXXXXX")" || return 1
        awk -v block="${block}" '
            { line[NR] = $0 }
            END {
                for (i = 1; i <= NR; i++) {
                    print line[i]
                    if (!done && line[i] ~ /^[[:space:]]*\{[[:space:]]*$/) {
                        done = 1
                        nxt = ""
                        for (j = i + 1; j <= NR; j++) {
                            if (line[j] ~ /^[[:space:]]*$/ || line[j] ~ /^[[:space:]]*\/\//) continue
                            nxt = line[j]; break
                        }
                        print block ((nxt ~ /^[[:space:]]*\}/) ? "" : ",")
                    }
                }
                if (!done) exit 1
            }' "${ACP_JSON}" > "${tmp}" || { rm -f "${tmp}"; return 1; }
        mv -f "${tmp}" "${ACP_JSON}" || return 1
        echo "added \"${key}\" section to ${ACP_JSON}"
    }
    ensure_section agent_servers '  "agent_servers": {
  }' || { echo "could not patch ${ACP_JSON}, fix it by hand" >&2; return 1; }
    ensure_section default_mcp_settings '  "default_mcp_settings": {
    "use_custom_mcp": false,
    "use_idea_mcp": false
  }' || { echo "could not patch ${ACP_JSON}, fix it by hand" >&2; return 1; }
    if grep -v '^[[:space:]]*//' "${ACP_JSON}" | grep -qF "\"${NAME}\""; then
        echo "${ACP_JSON} already has \"${NAME}\", skipped"
    else
        TMP_JSON="$(mktemp "${ACP_JSON}.XXXXXX")" || return 1
        # Insert the entry right after the line opening agent_servers; add a comma
        # unless the next real line closes the object.
        awk -v name="${NAME}" -v cmd="${ENTRY_CMD}" -v agent="${AGENT_NAME}" '
            { line[NR] = $0 }
            END {
                done = 0
                for (i = 1; i <= NR; i++) {
                    print line[i]
                    if (!done && line[i] ~ /"agent_servers"/ && line[i] ~ /\{[[:space:]]*$/) {
                        done = 1
                        nxt = ""
                        for (j = i + 1; j <= NR; j++) {
                            if (line[j] ~ /^[[:space:]]*$/ || line[j] ~ /^[[:space:]]*\/\//) continue
                            nxt = line[j]; break
                        }
                        sep = (nxt ~ /^[[:space:]]*\}/) ? "" : ","
                        printf "    \"%s\": {\n      \"command\": \"%s\",\n      \"args\": [\"%s\"]\n    }%s\n", name, cmd, agent, sep
                    }
                }
                if (!done) exit 1
            }' "${ACP_JSON}" > "${TMP_JSON}" || { rm -f "${TMP_JSON}"; echo "could not patch ${ACP_JSON}, add \"${NAME}\" by hand" >&2; return 1; }
        mv -f "${TMP_JSON}" "${ACP_JSON}" || return 1
        echo "added \"${NAME}\" to ${ACP_JSON}"
    fi
    return 0
}

# Remove the entry "<NAME>" (the 4 lines written by acp_json_register) from
# ~/.jetbrains/acp.json; a trailing comma left on the previous entry is fixed.
# usage: acp_json_unregister <name>
acp_json_unregister() {
    local NAME="$1" TMP_JSON
    [ -s "${ACP_JSON}" ] || return 0
    if ! grep -v '^[[:space:]]*//' "${ACP_JSON}" | grep -qF "\"${NAME}\""; then
        echo "${ACP_JSON} has no \"${NAME}\", nothing to remove"
        return 0
    fi
    TMP_JSON="$(mktemp "${ACP_JSON}.XXXXXX")" || return 1
    awk -v key="\"${NAME}\": {" '
        { line[NR] = $0 }
        END {
            s = 0; e = 0
            for (i = 1; i <= NR; i++)
                if (line[i] !~ /^[[:space:]]*\/\// && index(line[i], key)) { s = i; break }
            if (!s) { for (i = 1; i <= NR; i++) print line[i]; exit }
            for (j = s; j <= NR; j++)
                if (line[j] ~ /^[[:space:]]*\},?[[:space:]]*$/) { e = j; break }
            if (!e) exit 1
            if (line[e] !~ /,[[:space:]]*$/) {
                for (k = s - 1; k >= 1; k--) {
                    if (line[k] ~ /^[[:space:]]*$/ || line[k] ~ /^[[:space:]]*\/\//) continue
                    sub(/,[[:space:]]*$/, "", line[k]); break
                }
            }
            for (i = 1; i <= NR; i++) if (i < s || i > e) print line[i]
        }' "${ACP_JSON}" > "${TMP_JSON}" || { rm -f "${TMP_JSON}"; echo "could not patch ${ACP_JSON}, remove \"${NAME}\" by hand" >&2; return 1; }
    mv -f "${TMP_JSON}" "${ACP_JSON}" || return 1
    echo "removed \"${NAME}\" from ${ACP_JSON}"
}

# Set up a project (run by hand in a terminal, not by the IDE):
#   acp.sh init [<agent>] [project-dir]      (agent: one of SUPPORTED_AGENTS, default claude; project-dir defaults to $PWD)
# Links this script into the project as ./sbx-acp/acp.sh, ignores ./sbx-acp/ in ./.gitignore (created
# if missing, even without a git repo) and
# writes ./sbx-acp/readme.adoc and the run configuration .idea/runConfigurations/acp_watch_<agent>.xml. An existing real file ./sbx-acp/acp.sh is never overwritten.
# Also adds the acp.json entry (see acp_json_register); watch re-adds it on each project open and removes it on close.
if [ "${1:-}" = "init" ]; then
    # Resolve symbolic links portably (readlink -f is missing on older macOS).
    REAL="$0"
    while [ -L "${REAL}" ]; do
        LINK_TARGET="$(readlink "${REAL}")"
        case "${LINK_TARGET}" in
            /*) REAL="${LINK_TARGET}" ;;
            *) REAL="$(dirname "${REAL}")/${LINK_TARGET}" ;;
        esac
    done
    REAL="$(cd "$(dirname "${REAL}")" && pwd)/$(basename "${REAL}")"
    AGENT_NAME="${2:-claude}"
    case " ${SUPPORTED_AGENTS} " in
        *" ${AGENT_NAME} "*) ;;
        *) echo "unsupported agent '${AGENT_NAME}' (${SUPPORTED_AGENTS// /, })" >&2; exit 1 ;;
    esac
    PROJECT="$(cd "${3:-$PWD}" && pwd)" || exit 1
    mkdir -p "${PROJECT}/sbx-acp" || exit 1
    LINK="${PROJECT}/sbx-acp/acp.sh"
    if [ "${LINK}" != "${REAL}" ] && [ -e "${LINK}" ] && [ ! -L "${LINK}" ]; then
        echo "${LINK} is a regular file, not touching it" >&2
        exit 1
    fi
    if [ "${LINK}" != "${REAL}" ]; then
        ln -sfn "${REAL}" "${LINK}" || exit 1
    fi
    echo "linked ${LINK} -> ${REAL}"
    if ! grep -qxE '/?sbx-acp/?' "${PROJECT}/.gitignore" 2> /dev/null; then
        printf '/sbx-acp/\n' >> "${PROJECT}/.gitignore"
        echo "added /sbx-acp/ to ${PROJECT}/.gitignore (created if missing)"
    fi
    NAME="$(sandbox_name "${PROJECT}" "${AGENT_NAME}")"
    # Cheat sheet with hard-coded sandbox names (<project folder>-<agent>) for all agent variants.
    PROJECT_SLUG="$(basename "${PROJECT}" | tr '_ ' '--')"
    {
        printf '= Sandbox cheat sheet: %s\n\n' "${PROJECT_SLUG}"
        for README_AGENT in ${SUPPORTED_AGENTS}; do
            RS="$(sandbox_name "${PROJECT}" "${README_AGENT}")"
            printf '== %s\n\n' "${README_AGENT}"
            printf '=== Bash in sandbox\n[source,shell]\n----\nsbx exec -it "%s" bash\n----\n\n' "${RS}"
            printf '=== JetBrains Air login\n[source,shell]\n----\n'
            printf "sbx exec -it '%s' bash -lc 'export PATH=\"\$HOME/.local/bin:\$PATH\"; central login && central add %s && central status'\n" "${RS}" "${README_AGENT}"
            printf -- '----\n\n'
            printf '=== OpenSpec init\n[source,shell]\n----\n'
            printf "sbx exec -it '%s' bash -lc 'export PATH=\"\$HOME/.local/bin:\$PATH\"; openspec init --tools %s --scope project'\n" "${RS}" "${README_AGENT}"
            printf -- '----\n\n'
            printf '=== Delete sandbox\n[source,shell]\n----\nsbx rm -f "%s"\n----\n\n' "${RS}"
        done
    } > "${PROJECT}/sbx-acp/readme.adoc"
    echo "wrote ${PROJECT}/sbx-acp/readme.adoc"
    # Run configuration "acp watch <agent>" for Settings > Tools > Startup Tasks (see watch below).
    RUNCFG_DIR="${PROJECT}/.idea/runConfigurations"
    RUNCFG="${RUNCFG_DIR}/acp_watch_${AGENT_NAME}.xml"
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
LOGFILE="${LOGDIR}/acp.log"

# Standard log format: <ISO-8601 timestamp> [<LEVEL>] [pid <PID>] <message>
log() {
    local level="$1"
    shift
    printf '%s [%s] [pid %s] %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "${level}" "$$" "$*" >> "${LOGFILE}"
}

SANDBOX="$(sandbox_name "${SCRIPT_DIR}" "${1}")"
# Optional second arg "no-central-login": install central, but do not log in.
CENTRAL_LOGIN=1
if [ "${2:-}" = "no-central-login" ]; then
    CENTRAL_LOGIN=0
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
    if ! sbx create --no-input --static-mcp none --name "${SANDBOX}" "${image}" "$@" "${WORKSPACE}" >> "${LOGFILE}" 2>&1; then
        log ERROR "failed to create sandbox ${SANDBOX}"
        exit 1
    fi
    log INFO "sandbox ${SANDBOX} created"
}

# Default model and effort for Claude Code. Passed as environment variables, so
# they survive `central add` rewriting ~/.claude/settings.json in the sandbox.
CLAUDE_DEFAULT_MODEL="claude-sonnet-5-5"
CLAUDE_DEFAULT_EFFORT="medium"

# Kits (mixins), see kits/<name>/<name>.yaml:
#   openspec - installs the OpenSpec CLI
#   central  - installs the central CLI and allows its network hosts
#   angular-mcp - installs the Angular CLI (`ng mcp` is the Angular MCP server)
# Default: unpinned git references (follow the default branch of this repo).
# If KIT_LOCAL is set, it is taken as the directory that contains the kit
# directories (<KIT_LOCAL>/openspec, <KIT_LOCAL>/central, <KIT_LOCAL>/angular-mcp), e.g. KIT_LOCAL=~/bin/kits.
KIT_GIT_BASE="git+https://github.com/Gepardec/agent-sandbox.git#dir=kits"
if [ -n "${KIT_LOCAL:-}" ]; then
    OPENSPEC_KIT="${KIT_LOCAL%/}/openspec"
    CENTRAL_KIT="${KIT_LOCAL%/}/central"
    ANGULAR_MCP_KIT="${KIT_LOCAL%/}/angular-mcp"
else
    OPENSPEC_KIT="${KIT_GIT_BASE}/openspec"
    CENTRAL_KIT="${KIT_GIT_BASE}/central"
    ANGULAR_MCP_KIT="${KIT_GIT_BASE}/angular-mcp"
fi
log INFO "openspec kit: ${OPENSPEC_KIT}"
log INFO "central kit: ${CENTRAL_KIT}"
log INFO "angular-mcp kit: ${ANGULAR_MCP_KIT}"

# Keep Claude's session transcripts and memory (~/.claude/projects) outside the
# sandbox: ./sbx-acp/claude-projects is part of the mounted workspace, so it survives
# `sbx rm`. ~/.claude/projects in the sandbox becomes a symlink to it. An existing
# directory is copied over first. Only projects/ is moved; auth and kit config stay.
persist_claude_state() {
    local target="${ACP_DIR}/claude-projects"
    mkdir -p "${target}"
    if sbx_run "if [ -L ~/.claude/projects ]; then ln -sfn '${target}' ~/.claude/projects; elif [ -d ~/.claude/projects ]; then cp -a ~/.claude/projects/. '${target}'/ && rm -rf ~/.claude/projects && ln -s '${target}' ~/.claude/projects; else mkdir -p ~/.claude && ln -s '${target}' ~/.claude/projects; fi"; then
        log INFO "claude state persisted: ~/.claude/projects -> ${target}"
    else
        log WARN "could not link ~/.claude/projects to ${target}; sessions are lost on sandbox removal"
    fi
}

# Claude Code: run claude-agent-acp in the sandbox (ACP over stdio).
run_claude() {
    ensure_sandbox sbx/claude:latest --kit sbx/claude-acp:latest --kit "${OPENSPEC_KIT}" --kit "${CENTRAL_KIT}" --kit "${ANGULAR_MCP_KIT}"
    persist_claude_state
    ensure_central
    add_intellij_mcp
    log INFO "connecting: sbx exec -i ${SANDBOX} claude-agent-acp (model ${CLAUDE_DEFAULT_MODEL}, effort ${CLAUDE_DEFAULT_EFFORT})"
    exec sbx exec -i "${SANDBOX}" env \
        ANTHROPIC_MODEL="${CLAUDE_DEFAULT_MODEL}" \
        CLAUDE_CODE_EFFORT_LEVEL="${CLAUDE_DEFAULT_EFFORT}" \
        claude-agent-acp
}

# Junie: run junie in ACP mode in the sandbox (ACP over stdio).
run_junie() {
    ensure_sandbox sbx/junie:latest --kit "${OPENSPEC_KIT}" --kit "${CENTRAL_KIT}" --kit "${ANGULAR_MCP_KIT}"
    ensure_central
    add_intellij_mcp
    log INFO "connecting: sbx exec -i ${SANDBOX} junie --acp=true"
    exec sbx exec -i "${SANDBOX}" junie --acp=true
}

# Run a non-interactive command inside the sandbox. stdin is detached and stdout
# goes to the log, so nothing interferes with the ACP stream of the IDE.
# central installs to ~/.local/bin, which is not always on PATH for sbx exec.
sbx_run() {
    sbx exec -t "${SANDBOX}" bash -lc "export PATH=\"\$HOME/.local/bin:\$PATH\"; $*" < /dev/null >> "${LOGFILE}" 2>&1
}

# IntelliJ MCP server (built-in IDE server), added to sbx after `central add`.
INTELLIJ_MCP_NAME="intellij"
INTELLIJ_MCP_URL="http://127.0.0.1:64342/stream"

# Interactive login command with agent and sandbox name hard coded (same command as
# in the generated ./sbx-acp/readme.adoc), to be run in a terminal.
CENTRAL_LOGIN_CMD="sbx exec -it '${SANDBOX}' bash -lc 'export PATH=\"\$HOME/.local/bin:\$PATH\"; central login && central add ${AGENT} && central status'"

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
##   LOGIN REQUIRED: central is not logged in in sandbox ${SANDBOX}
##                                                                            ##
##   The agent will not work until you log in. Trigger the login by running   ##
##   this command in a terminal (also in ${ACP_DIR}/readme.adoc):
##                                                                            ##
##       ${CENTRAL_LOGIN_CMD}
##                                                                            ##
##   Then restart the agent in the IDE.                                       ##
##                                                                            ##
################################################################################
EOF
}

# Remove ANSI escape sequences (CSI, OSC) and carriage returns from stdin.
strip_ansi() {
    sed -E $'s/\x1b\\[[0-9;?]*[ -\\/]*[@-~]//g; s/\x1b\\][^\x07\x1b]*(\x07|\x1b\\\\)//g; s/\x1b[@-Z\\\\-_]//g; s/\r//g'
}

# Make sure central (installed by the central kit) is configured in the sandbox.
# Login is interactive and cannot happen here -> the user runs CENTRAL_LOGIN_CMD.
ensure_central() {
    # central itself is installed (and its network hosts allowed) by the central kit.
    # A sandbox created before the kit existed has neither -> recreate it.
    if sbx_run "command -v central"; then
        log INFO "central installed in ${SANDBOX}"
    else
        log ERROR "central not found in ${SANDBOX}: it is provided by the central kit; remove the sandbox (sbx rm ${SANDBOX}) so it is recreated with the kit"
        exit 1
    fi

    # Set analytics consent explicitly, otherwise `central login` asks for it
    # interactively on the first run (it only asks while the value is "not set").
    if sbx_run "central config set google-analytics off"; then
        log INFO "central analytics/error reports turned off"
    else
        log WARN "could not turn off central analytics in ${SANDBOX}"
    fi

    # Login and agent setup run inside the sandbox; CENTRAL_LOGIN_CMD does the
    # same interactively from a terminal.
    if [ "${CENTRAL_LOGIN}" -eq 0 ]; then
        log INFO "no-central-login given: central is installed, skipping login, add and status check"
        return 0
    fi
    sbx_run "central login && central add ${AGENT}" \
        || log WARN "central login/add failed in ${SANDBOX}"

    # Without a tty central status prints nothing to the log, so capture its
    # output into a variable and write it line by line.
    local status_out status_rc status_line
    # central emits ANSI colors and terminal queries (OSC/CSI sequences), which
    # show up as garbage in the log -> disable colors and strip what is left.
    status_out="$(sbx exec "${SANDBOX}" bash -lc 'export PATH="$HOME/.local/bin:$PATH"; NO_COLOR=1 TERM=dumb central status' < /dev/null 2>&1)"
    status_rc=$?
    status_out="$(printf '%s' "${status_out}" | strip_ansi)"
    while IFS= read -r status_line; do
        log INFO "central status: ${status_line}"
    done <<< "${status_out}"
    if [ "${status_rc}" -ne 0 ]; then
        log_login_banner
    fi
}

case "${AGENT}" in
    claude)
        run_claude
        ;;
    junie)
        run_junie
        ;;
    "")
        log ERROR "no agent given (arg 1), expected one of: ${SUPPORTED_AGENTS// /, }"
        exit 1
        ;;
    *)
        log ERROR "unsupported agent '${AGENT}', expected one of: ${SUPPORTED_AGENTS// /, }"
        exit 1
        ;;
esac
