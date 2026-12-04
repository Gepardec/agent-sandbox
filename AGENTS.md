# AGENTS.md

Guidance for AI coding agents (Claude Code, etc.) working in this repository.

## What this repo is

Tooling that runs coding agents (currently Claude Code) inside Docker `sbx` sandboxes and connects them to JetBrains IDEs over ACP (Agent Client Protocol, stdio). There is no build system, test suite or linter. The code is one Bash script plus sandbox kit definitions. Upstream is `Gepardec/agent-sandbox`.

## `acp.sh` (the whole program)

`acp.sh` dispatches on `$1`. The subcommands run early and `exit`. Anything else is treated as an agent name and starts the ACP bridge.

- `self-install [project-dir]` downloads `acp.sh` from GitHub (`ACP_REF` selects the ref) into `<project>/sbx-acp/`. It checks the shebang and `bash -n` before replacing the old copy.
- `init [agent] [project-dir]` sets up a project. Other projects normally get a real copy at `<project>/sbx-acp/acp.sh` from `self-install`, so no link is needed. The symlink to `<project>/sbx-acp/acp.sh` only matters when `init` runs from a copy of the script outside that folder, as in this repo (root `acp.sh`). If the target is already a real file it isn't touched. `init` also adds `/sbx-acp/` to `.gitignore`, and writes `sbx-acp/readme.adoc` (a cheat sheet with hard-coded sandbox names). It also always writes a Startup Task run configuration, `.idea/runConfigurations/acp_watch_<agent>.xml`, creating `.idea/runConfigurations/` if needed. Finally it registers the agent in `~/.jetbrains/acp.json`.
- `watch <agent>` registers the `acp.json` entry, then blocks on `sleep`. When the IDE kills it, a trap removes the entry and runs `sbx stop`.
- `<agent>` (`claude`) is what the IDE runs through `acp.json`. It checks that `sbx` is installed and logged in, calls `ensure_sandbox`, then `exec`s `sbx exec -i <sandbox> claude-agent-acp`.

Things to know before editing:

- **stdout is the ACP JSON stream.** In the bridge path, never print to stdout. Everything goes through `log` into `sbx-acp/logs/acp.log`, and stderr is redirected there too. The `init` and `watch` subcommands run before that redirect and may print normally.
- **Naming convention.** `sandbox_name <project-dir> <agent>` yields `<project folder>-<agent>` with `_` and space turned into `-`. It is used for the sandbox name and the `acp.json` entry name in `init`, `watch`, the readme and the main path, so use it instead of recomputing the name.
- **The script must live in the mounted project folder.** `SCRIPT_DIR` is the project root, or the parent when invoked through `sbx-acp/`. That directory is the sandbox workspace mount, so `sbx-acp/` (logs, `claude-projects/`) is visible inside the sandbox.
- **`acp.json` editing** uses `jq` (required on the host, checked at runtime) via `acp_json_edit`. The file must be plain JSON without comments. `acp_json_register` creates the file and the `agent_servers` and `default_mcp_settings` sections if missing, and skips an existing entry. `acp_json_unregister` deletes the entry.
- **Supported agents** are listed in `SUPPORTED_AGENTS`. To add an agent, append its name there and define a function `run_<agent>` (model it on `run_claude`: `ensure_sandbox <image> --kit ...`, then `exec sbx exec -i ... <acp command>`). The dispatch at the bottom, `init`, `watch` and the readme pick it up automatically.
- **Sandbox setup.** `ensure_sandbox` creates the sandbox with `--static-mcp none`, so the agent cannot load MCP servers itself. `add_intellij_mcp` attaches the IDE's MCP server (`http://127.0.0.1:64342/stream`) from outside with `sbx mcp add` and `sbx mcp load`. `ensure_central` runs `central login && central add <agent>` non-interactively and logs a banner if the user still has to log in. Passing `no-central-login` as the second argument skips this.
- **`persist_state <name> <sandbox path>`** symlinks a path in the sandbox to `sbx-acp/<name>`, so an agent's state survives `sbx rm`. `run_claude` uses it for `~/.claude/projects` (transcripts and memory). Call it from `run_<agent>` for whatever state another agent needs.
- **Model defaults** for Claude are set in `CLAUDE_DEFAULT_MODEL` and `CLAUDE_DEFAULT_EFFORT`. They are passed as env vars on `sbx exec`, so `central add` rewriting the sandbox's `settings.json` doesn't override them.

Useful commands:

```bash
bash -n acp.sh                                  # syntax check (the only validation available)
./acp.sh init claude /path/to/project           # set up a project
KIT_LOCAL=$PWD/kits ./sbx-acp/acp.sh claude     # use local kits instead of the GitHub ones
sbx rm -f <project>-<agent>                     # recreate a sandbox, needed after kit changes
tail -f sbx-acp/logs/acp.log                    # debug the bridge
```

## Kits (`kits/<name>/`)

Each kit is an `sbx` v3 **mixin** overlay: `<name>.yaml` (manifest) and `<name>.dockerfile`. They are attached by `acp.sh` with `--kit`. By default they come from `git+https://github.com/Gepardec/agent-sandbox.git#dir=kits/<name>`, which is unpinned, so **kit changes only take effect after they are pushed**. Set `KIT_LOCAL` to test local changes.

- `openspec`: the OpenSpec CLI.
- `central`: the JetBrains Central CLI, SHA256-checked per arch. It also allows the network hosts that `central login/add/status` need.
- `angular-mcp`: the Angular CLI plus npm/npx. The MCP server runs as `npx -y @angular/cli mcp`.

Conventions:

- Tools are installed at **build time** into `/out/usr/local` in a multi-stage Dockerfile that ends in `FROM scratch`. Nothing is downloaded when a sandbox is created.
- The version is pinned in the Dockerfile (`ARG *_VERSION`) **and** in the YAML (`provides:`). The build fails on a mismatch, so bump both together. For `central`, also update both per-arch SHA256 values.
- The kit must be schema v3. `sbx` refuses to mix v3 kits (`claude`, `claude-acp`) with v1/v2 kits in one sandbox.
- Network access goes in the YAML under `capabilities` (`network-policy@1`). Keep it minimal.
- The node-based kits need node >= 22 in the composed base image, and the claude base ships it.

## Other files

- `presentation/`: an Asciidoc/Node slide deck (`package.json`, `README.adoc`). It is unrelated to the runtime and its `node_modules` is gitignored.
- `.mcp.json`: Angular CLI MCP server config for local use.
- `TODO.txt`: the author's notes, in German.
- `.agents/skills` and `.claude/skills`: OpenSpec skills. They are untracked.
