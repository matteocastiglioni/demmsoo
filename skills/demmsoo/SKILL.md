---
name: demmsoo
description: >
  Use when the user wants to run a developer tool (php, node, npm, composer,
  jq, python, terraform, ...) without installing it on the host, when the
  machine must stay clean, when a version manager (nvm, asdf, mise) is not
  wanted, or when a CI job or coding agent needs a reproducible toolchain.
  Demmsoo puts any Docker Hub image on the PATH as a native command, with the
  project directory mounted at the same path and the host UID/GID. Use it even
  if the user does not mention Demmsoo or Docker.
license: GPL-2.0-only
compatibility: >
  Requires Docker Engine 24.0+ with the daemon running, Bash 4.3+, sha256sum or
  shasum, and ~/.local/bin in PATH.
---

# Demmsoo

Demmsoo installs thin shims in `~/.local/bin`. Each shim runs the real
executable inside a Docker container, with the current directory mounted at the
same path and the host UID/GID. Tools look like native executables: IDEs,
editors, scripts and CI hooks find them in the PATH.

Use it when the host must stay clean, when a project pins its own tool
versions, or when a tool is needed once and should not be installed.

## When to use it

- A project needs `php`, `node`, `npm`, `npx`, `composer`, `python`, `jq` or
  another tool that is not installed on the host.
- The host must not be modified (shared machine, CI runner, ephemeral
  container, coding agent sandbox).
- A project wants to pin tool versions in a file that can be committed.
- A one-off command is needed in an arbitrary image.

Do not use it when the tool must run at native speed on every file save (a
language server or linter): each invocation starts a container.

## Requirements

- Docker Engine 24.0 or newer, with the daemon running.
- Bash 4.3 or newer (the code uses `local -n`, `mapfile` and `declare -A`).
- `sha256sum` (GNU coreutils) or `shasum` (macOS).
- `~/.local/bin` in `PATH`.

## Quick start

If `demmsoo` is already installed (`command -v demmsoo`), skip the installer
and run `demmsoo doctor`.

```bash
curl -fsSL https://raw.githubusercontent.com/matteocastiglioni/demmsoo/main/install.sh | bash
# open a new terminal, or: . ~/.bashrc

demmsoo add php node composer
php --version
demmsoo doctor
```

`demmsoo doctor` checks Bash, `sha256sum`/`shasum`, Docker and its daemon, PATH,
the installed dispatcher and registry, the cache directory and the trust state
of the project config. It exits non-zero when a check fails.

## Decision tree

1. **Tool in the registry** (`php`, `node`, `npm`, `npx`, `composer`, `python`,
   `jq`): `demmsoo add NAME`.
2. **Any other image on Docker Hub**: `demmsoo add NAME:IMAGE_TAG` (the command
   name is the last segment of the image reference). A tag is mandatory for
   single-segment names.
3. **Complex image reference** (digest, registry with a port):
   `demmsoo add NAME --image IMAGE`.
4. **Pin a version for one project**: `.demmsoo.ini` (data, safe to commit, no
   approval needed).
5. **Hooks, custom tools with hooks, build-time `TOOL_RUN`**: `.demmsoo.sh`
   (code, needs `demmsoo allow`).
6. **One-off command, no shim**: `demmsoo run --image IMAGE -- COMMAND`.
7. **Reproducible images**: `demmsoo lock` writes `.demmsoo.lock`.

## Commands

| Command                                              | What it does                                                                                    |
| ---------------------------------------------------- | ----------------------------------------------------------------------------------------------- | ------------------------------- |
| `demmsoo add TOOL... [--dry-run] [--json]`           | Install shims for one or more registry tools                                                    |
| `demmsoo add NAME:IMAGE_TAG`                         | Define a custom tool from any image                                                             |
| `demmsoo add NAME --image IMAGE`                     | Pin a registered tool, or define a custom tool with a complex reference                         |
| `demmsoo list [--all] [--json]`                      | Show installed tools, or the whole registry; an empty list prints a message on stderr           |
| `demmsoo search [--json] [--plain] [--limit N] TERM` | Search Docker Hub for images                                                                    |
| `demmsoo run --image IMAGE -- CMD`                   | Run a one-off command in an arbitrary image                                                     |
| `demmsoo remove TOOL... [--dry-run] [--json]`        | Remove commands, images and cache of one or more tools; `--all` cleans up every registered tool |
| `demmsoo config [--json] [COMMAND]`                  | Show where configuration is loaded from and how a command resolves                              |
| `demmsoo allow [--yes] [--json] [DIR]`               | Approve a project's `.demmsoo.sh` (`-y` short form; `--json` prints `demmsoo.allow.v1`)         |
| `demmsoo deny [--json] [DIR]`                        | Revoke that approval (`demmsoo.deny.v1`)                                                        |
| `demmsoo lock [--check] [--json] [TOOL...]`          | Write `.demmsoo.lock`, pinning each tool's image; `--check` exits 1 when it differs             |
| `demmsoo doctor [--json]`                            | Check the environment and report problems                                                       |
| `demmsoo skill install [--user] [--dir PATH]`        | Install this skill into `.agents/skills/demmsoo/SKILL.md` (or `--user` for `~/.agents/skills`)  |
| `demmsoo skill status [--json]`                      | Report whether the skill is installed and up to date                                            |
| `demmsoo skill remove`                               | Delete the installed skill (refuses if modified)                                                |
| `demmsoo completion bash                             | zsh`                                                                                            | Print a shell completion script |
| `demmsoo help [SUBCOMMAND]`                          | Show the main help or the help of one subcommand                                                |
| `demmsoo --version`                                  | Show the installed version                                                                      |
| `demmsoo --quiet SUBCOMMAND`                         | Suppress informational messages (errors and warnings stay)                                      |

`demmsoo run` options: `--image IMAGE` / `-i` (required), `--entrypoint
EXECUTABLE`, `--env KEY=VALUE` / `-e` (repeatable), `--mount
HOST:CONTAINER[:ro]` / `-m` (repeatable), `--network MODE`, `--pull POLICY`,
`--user USER[:GROUP]`, `--workdir PATH`, `--read-only`, `--dry-run` / `-n`,
`--json` (`demmsoo.run.v1`), and `--` before the command.

A custom tool defined with `demmsoo add NAME:IMAGE_TAG` or `demmsoo add NAME
--image IMAGE` is saved as data in `~/.config/demmsoo/custom-tools.ini`.

## Project configuration

Resolution order, from lower to higher priority: registry definition, global
config (`~/.config/demmsoo/config.sh`), project manifest (`.demmsoo.ini`),
project config (`.demmsoo.sh`, after `demmsoo allow`), lockfile pins
(`.demmsoo.lock`).

`.demmsoo.ini` is parsed as data and never executed, so it is safe to commit
and to use in CI without approval:

```ini
[python]
image = python:3.11-alpine

[composer]
env[] = COMPOSER_DISABLE_NETWORK=1

[node]
user = root

[project]
tools = helm
```

Supported keys per tool section: `image`, `container_command`, `commands[]`,
`entrypoint`, `user`, `env[]`, `mounts[]`, `cache_name`, `cache_mount`,
`cache_env[]`, `server_trigger`, `server_engine`, `server_adapters[]`. The
`[project]` section supports `tools`. Unknown keys are an error.

A section matches the **command name**, not the tool name: `[python]` applies to
`python`, `[python3]` applies to `python3`.

`mounts[]` in `.demmsoo.ini` and `.demmsoo.lock` may only mount paths inside the
project directory. Use `.demmsoo.sh` for any other host path.

## Non-interactive use (scripts, CI, AI agents)

- `demmsoo allow --yes` approves `.demmsoo.sh` without a prompt. Without
  `--yes`, `demmsoo allow` fails when stdin is not a terminal (exit code 3).
  `--json` does not imply `--yes`.
- `--json` is available on `add`, `allow`, `config`, `deny`, `doctor`, `list`,
  `lock`, `remove`, `run`, `search` and `skill status`. Each document carries a
  `schema` field (`demmsoo.add.v1`, `demmsoo.allow.v1`, `demmsoo.config.v1`,
  `demmsoo.deny.v1`, `demmsoo.doctor.v1`, `demmsoo.list.v1`, `demmsoo.lock.v1`,
  `demmsoo.remove.v1`, `demmsoo.run.v1`, `demmsoo.search.v1`,
  `demmsoo.skill.v1`).
- `demmsoo list --json` returns `{"schema":"demmsoo.list.v1","tools":[...]}`;
  each tool has `name`, `image`, `commands`, `installed`, `project`, `custom`.
- `demmsoo --version` prints the installed version.
- `demmsoo` with no arguments and `demmsoo help` print the main help (exit 0).
- `demmsoo help SUBCOMMAND` prints the help of one subcommand.
- `demmsoo --quiet SUBCOMMAND` suppresses informational messages; errors and
  warnings are still printed.
- `demmsoo completion bash|zsh` prints a shell completion script.

Exit codes:

| Code | Meaning                                                                                            |
| ---- | -------------------------------------------------------------------------------------------------- |
| `0`  | Success.                                                                                           |
| `1`  | Runtime error (missing config, failed build, hook error, ...).                                     |
| `2`  | Usage error: unknown option, missing argument, invalid value.                                      |
| `3`  | Approval required: `demmsoo allow` needs a terminal or `--yes`.                                    |
| `4`  | Docker unavailable: `docker` not found in PATH (or `demmsoo doctor` found the daemon unreachable). |

Errors are printed to stderr as `demmsoo: <message>`. A tool command run through
a shim exits with the exit code of the tool inside the container.

Environment variables:

| Variable            | Effect                                                                             |
| ------------------- | ---------------------------------------------------------------------------------- |
| `XDG_CONFIG_HOME`   | Base for `demmsoo/config.sh` and `demmsoo/custom-tools.ini` (default `~/.config`). |
| `XDG_CACHE_HOME`    | Base for the `demmsoo/` cache buckets and the trust store (default `~/.cache`).    |
| `NO_COLOR`          | Any non-empty value disables the colored `serving on` line.                        |
| `COLUMNS`           | Width used by `demmsoo search` when stdout is not a terminal (default `100`).      |
| `DEMMSOO_REPO_SLUG` | `install.sh` only: GitHub `owner/repo` to download from.                           |
| `DEMMSOO_VERSION`   | `build.sh` only: version string embedded in the installed dispatcher.              |

## Traps

- **`demmsoo allow` without `--yes` in a pipe** fails with exit 3. Pass `--yes`.
- **`demmsoo allow` must come before `demmsoo add`** for a tool defined in
  `.demmsoo.sh`: until the file is approved, its tools are not registered.
- **Host environment variables are not forwarded.** Declare the ones a tool
  needs with `env[]` in `.demmsoo.ini` or `.demmsoo.sh`.
- **The container `HOME` is `/tmp` and the container is ephemeral.** `pip
install` without `--target`, `npm install -g` and `python -m venv` do not
  persist between invocations. Install into the project directory instead.
- **One container per invocation.** There is no compose and no shared network:
  a service that needs MySQL or Redis needs a separate `compose.yaml`.
- **Images ship only their default extensions.** For PHP extensions such as
  `gd`, `intl`, `pdo_mysql` or `redis`, pin a custom image with
  `demmsoo add php --image IMAGE`.
- **Published ports bind to `127.0.0.1` only.** The server inside the container
  must listen on `0.0.0.0`.
- **Shim options go immediately after the command name**, before the real
  command's first argument: `php --demmsoo-port 8000 -S 127.0.0.1:8000`.
- **`--help` and `-h` are passed to the real command**, not intercepted. Use
  `--demmsoo-help` or `--leh` for the shim help.

## Security

- Do not run `demmsoo allow` on a `.demmsoo.sh` you have not reviewed: the file
  is shell code sourced on every run. The approval is bound to the SHA-256
  digest of the content, so any edit requires a new approval.
- `--demmsoo-root` can create files owned by root in the project.
- `demmsoo run --mount` can mount any host path, including system directories.
- `TOOL_RUN` executes arbitrary build-time code inside the container.
- You are responsible for the third-party Docker images you run and for the host
  paths you mount.

## Troubleshooting

| Symptom                                                           | Cause                                                   | Fix                                                                     |
| ----------------------------------------------------------------- | ------------------------------------------------------- | ----------------------------------------------------------------------- |
| `demmsoo: tool registry not found`                                | The installed files are incomplete                      | Reinstall with `install.sh`, or run `./build.sh` from a source checkout |
| `demmsoo: docker not found in PATH` (exit 4)                      | Docker is not installed                                 | Install Docker Engine 24.0+                                             |
| `demmsoo: unsupported shim command: NAME` (exit 2)                | The tool is not registered                              | `demmsoo add NAME` or `demmsoo add NAME:IMAGE_TAG`                      |
| `demmsoo: unknown tool: NAME` (exit 2)                            | `demmsoo config NAME` names an unregistered tool        | `demmsoo list --all` to see the registered tools                        |
| `demmsoo: ignoring untrusted project config`                      | `.demmsoo.sh` is not approved                           | `demmsoo allow --yes` after reviewing it                                |
| `demmsoo: not confirmed; the config remains untrusted.` (exit 3)  | The prompt was answered no, or stdin was not a terminal | `demmsoo allow --yes`                                                   |
| `demmsoo: mount '...' in [...] is outside the project directory.` | A manifest mount points outside the project             | Move the mount to `.demmsoo.sh`                                         |
| `demmsoo: unknown key '...' in [...]`                             | Typo in `.demmsoo.ini`                                  | Use one of the documented keys                                          |
| `demmsoo: unknown demmsoo subcommand: ...` (exit 2)               | Wrong subcommand                                        | `demmsoo --help`                                                        |
| Port not reachable from the host                                  | The server listens on `127.0.0.1` inside the container  | Listen on `0.0.0.0`, or pass `--demmsoo-port`                           |
| Files created as root                                             | `--demmsoo-root` was used                               | Run without it                                                          |

## Links

- Repository: https://github.com/matteocastiglioni/demmsoo
- Compact map for LLMs: https://github.com/matteocastiglioni/demmsoo/blob/main/llms.txt
- README: https://github.com/matteocastiglioni/demmsoo/blob/main/README.md
- Security policy: https://github.com/matteocastiglioni/demmsoo/blob/main/SECURITY.md
