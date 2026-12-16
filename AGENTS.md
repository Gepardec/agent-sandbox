# AGENTS.md

Guidance for AI coding agents (Claude Code, etc.) working in this repository.

## What this repo is

Tooling that runs coding agents (currently Claude Code) inside Docker `sbx` sandboxes and connects them to JetBrains IDEs over ACP (Agent Client Protocol, stdio). There is no build system, test suite or linter. The code is one Bash script plus sandbox kit definitions. Upstream is `Gepardec/agent-sandbox`.

## `acp.sh` (the whole program)

`acp.sh` dispatches on `$1`. The subcommands run early and `exit`. Anything else is treated as an agent name and starts the ACP bridge.

- `self-install` downloads `acp.sh` from GitHub (`ACP_REF` selects the ref) into `$PWD/sbx-acp/`. It checks the shebang and `bash -n` before replacing the old copy.
- `init [agent]` sets up the current directory as a project. It does no linking itself, the script is expected at `./sbx-acp/acp.sh` (installed by `self-install`). In this repo `sbx-acp/acp.sh` is a committed symlink to the root `acp.sh` (added with `git add -f`, since `/sbx-acp/` is in `.gitignore`). `init` also adds `/sbx-acp/` to `.gitignore`, and writes `sbx-acp/readme.adoc` (a cheat sheet with hard-coded sandbox names). It also always writes a Startup Task run configuration, `.run/acp_watch_<agent>.run.xml`, creating `.run/` if needed. Finally it registers the agent in `~/.jetbrains/acp.json`.
- `watch <agent>` registers the `acp.json` entry, then blocks on `sleep`. When the IDE kills it, a trap removes the entry and runs `sbx stop`.
- `<agent>` (`claude`) is what the IDE runs through `acp.json`. It checks that `sbx` is installed and logged in, calls `ensure_sandbox`, then `exec`s `sbx exec -i <sandbox> claude-agent-acp`.

Things to know before editing:

- **stdout is the ACP JSON stream.** In the bridge path, never print to stdout. Everything goes through `log` into a per-run file `sbx-acp/logs/acp_<yyyy-mm-dd_hh-mm-ss>.log`, and stderr is redirected there too. The `init` and `watch` subcommands run before that redirect and may print normally.
- **Naming convention.** `sandbox_name <project-dir> <agent>` yields `<project folder>-<agent>` with `_` and space turned into `-`. It is used for the sandbox name and the `acp.json` entry name in `init`, `watch`, the readme and the main path, so use it instead of recomputing the name.
- **The script must live in the mounted project folder.** `SCRIPT_DIR` is the project root, or the parent when invoked through `sbx-acp/`. That directory is the sandbox workspace mount, so `sbx-acp/` (logs, `claude-projects/`) is visible inside the sandbox.
- **`acp.json` editing** uses `jq` (required on the host, checked at runtime) via `acp_json_edit`. The file must be plain JSON without comments. `acp_json_register` creates the file and the `agent_servers` and `default_mcp_settings` sections if missing, and skips an existing entry. `acp_json_unregister` deletes the entry.
- **Supported agents** are listed in `SUPPORTED_AGENTS`. To add an agent, append its name there and define a function `run_<agent>` (model it on `run_claude`: `ensure_sandbox <image> --kit ...`, then `exec sbx exec -i ... <acp command>`). The dispatch at the bottom, `init`, `watch` and the readme pick it up automatically.
- **Two kinds of MCP servers.** The IntelliJ server runs outside the sandbox (IDE) and is attached with `sbx mcp add`/`load`. The Angular (`ng mcp`) and Quarkus (`quarkus-agent-mcp`) servers run inside the sandbox as stdio processes started by the agent. Their kits (`angular-mcp`, `quarkus-agent-mcp`) only install the binaries (Node/npm/ng, Java 25/Maven/jar); registering them is a project `.mcp.json`, not `acp.sh`. Do not use `sbx mcp add` for them. See `readme.adoc`, section MCP servers.
- **Sandbox setup.** `ensure_sandbox` creates the sandbox with `--static-mcp none`, so the agent cannot load MCP servers itself. `add_intellij_mcp` attaches the IDE's MCP server (`http://127.0.0.1:64342/stream`) from outside with `sbx mcp add` and `sbx mcp load`. `ensure_air` runs `air login && air agents add <agent>` non-interactively and logs a banner if the user still has to log in. Passing `no-air-login` as the second argument skips this.
- **`persist_state <name> <sandbox path>`** symlinks a path in the sandbox to `sbx-acp/<name>`, so an agent's state survives `sbx rm`. `run_claude` uses it for `~/.claude/projects` (transcripts and memory). Call it from `run_<agent>` for whatever state another agent needs.
- **Model defaults** for Claude are set in `CLAUDE_DEFAULT_MODEL` and `CLAUDE_DEFAULT_EFFORT`. They are passed as env vars on `sbx exec`, so `air agents add` rewriting the sandbox's `settings.json` doesn't override them.
- **`acp.sh` must stay executable (755, also in git).** Never edit it with `sed -i` (also not `-i.bak`): in the sandbox this replaces the file with a new one with mode 600 and the executable bit is lost on the host. Use the Edit tool or write in place (e.g. Python `open(..., 'w')`), which keep the mode. Check with `stat -c '%a' acp.sh` and `git diff --summary` after changes.
- **Keep docs in sync.** When changing behavior in `acp.sh` or the kits, check and update `readme.adoc` (user-facing) and this file (`AGENTS.md`) in the same change.

Useful commands:

```bash
bash -n acp.sh                                  # syntax check (the only validation available)
./sbx-acp/acp.sh init claude                    # set up the current directory (after self-install)
KIT_LOCAL=$PWD/kits ./sbx-acp/acp.sh claude     # use local kits instead of the GitHub ones
sbx rm -f <project>-<agent>                     # recreate a sandbox, needed after kit changes
tail -f "$(ls -t sbx-acp/logs/acp_*.log | head -1)"   # debug the bridge (newest run)
```

## Kits (`kits/<name>/`)

`sbx` v3 mixins (`<name>.yaml` + `<name>.dockerfile`). For authoring and checking them, use the `docker-sandboxes-kits` skill.

- `acp.sh` pulls them from `git+https://github.com/Gepardec/agent-sandbox.git#dir=kits/<name>` (unpinned), so **changes only take effect after they are pushed**. Set `KIT_LOCAL` to test local changes. An existing sandbox keeps its old kits, so run `sbx rm` to recreate it.
- Each version (except `jetbrains-air`, see below) is set once, in the YAML `args.version` default. It feeds the Dockerfile through `buildArg`, `provides:` and the top-level `version:`, so bump the YAML only (the Dockerfile `ARG` default is just a fallback for plain `docker build`). `jetbrains-air` has no version: it runs the official JetBrains installer script (`download.jetbrains.com/air-cli/stable/install.sh`), which always installs the latest stable release and verifies the archive checksum itself. It installs `air` to `/home/agent/.local/bin` and allows the runtime hosts `oauth.account.jetbrains.com`, `api.jetbrains.cloud` and `api.jetbrains.ai`.
