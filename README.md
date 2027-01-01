# Demmsoo

**Run any tool as a local command - without installing it on your machine.**

Demmsoo puts `php`, `node`, `npm`, `npx`, `composer` and any other tool on your PATH, pulled from Docker Hub or another registry. The tools in its registry use official images; any other image can be added as a custom tool. Every command behaves like a native executable: no host installation, no version managers, no environment conflicts.

[![Docker](https://img.shields.io/badge/docker-required-blue?logo=docker)](https://docs.docker.com/get-docker/)
[![Bash](https://img.shields.io/badge/bash-only-green?logo=gnu-bash)](https://www.gnu.org/software/bash/)
[![Platform](https://img.shields.io/badge/platform-linux-lightgrey)](#requirements)
[![CI](https://github.com/matteocastiglioni/demmsoo/actions/workflows/ci.yml/badge.svg)](https://github.com/matteocastiglioni/demmsoo/actions/workflows/ci.yml)

## Contents

- [Why Demmsoo?](#why-demmsoo)
- [How it works](#how-it-works)
- [Quick start](#quick-start)
- [For scripts and agents](#for-scripts-and-agents)
- [Requirements](#requirements)
- [Installation](#installation)
- [Uninstallation](#uninstallation)
- [Configuration](#configuration)
  - [Global configuration](#global-configuration)
  - [Project manifest (.demmsoo.ini)](#project-manifest-demmsooini)
  - [Project configuration (.demmsoo.sh)](#project-configuration-demmsoosh)
  - [Overridable fields](#overridable-fields)
- [Usage](#usage)
- [Exit codes](#exit-codes)
- [Environment variables](#environment-variables)
- [Shim options](#shim-options)
  - [Automatic server detection](#automatic-server-detection)
- [Registry tools](#registry-tools)
  - [Requesting a new tool](#requesting-a-new-tool)
  - [Running one-off commands](#running-one-off-commands)
  - [Removing a tool](#removing-a-tool)
- [Cache](#cache)
- [Container behavior](#container-behavior)
- [Security and limitations](#security-and-limitations)
- [Verification](#verification)
- [Contributing](#contributing)
- [License](#license)

## Why Demmsoo?

- **Any tool you can pull.** Anything published on Docker Hub becomes a command: `demmsoo add IMAGE:TAG` and it is on your PATH. `php` and `node` are only two examples.
- **Nothing to install on the host.** Every tool runs inside a Docker container. Your system stays clean, and you can pin versions per project or globally.
- **Zero reconfiguration.** The commands are thin shims placed in `~/.local/bin`, so every tool that looks for `php` or `node` in the `PATH` - IDEs, editors, scripts, CI hooks - finds them and works as if the executables were installed natively. No need to reconfigure VS Code, PhpStorm, or your shell profiles.
- **Same paths, same permissions.** The current directory is mounted in the container with the same path and your own UID/GID, so files created by `composer install` or `npm install` belong to you, not to root.
- **Fast and cached.** Images and package caches live on the host, so tools and dependencies are downloaded once.
- **Dev servers just work.** Common development servers (Vite, Next.js, PHP built-in server, and many more) are detected automatically: ports are mapped and listening addresses adjusted for you.

## How it works

Every tool command is a small script - a *shim* - that runs the real
executable inside a Docker container:

```mermaid
flowchart LR
    A["php --version"] --> B["shim"] --> C["docker run php:8.4-alpine"]
```

You only use the tool commands and the `demmsoo` command; the Docker logic
lives in an internal component that is never called directly.

## Quick start

Docker is the only requirement (see [Requirements](#requirements) for the
details). Install demmsoo with a single command:

```bash
curl -fsSL https://raw.githubusercontent.com/matteocastiglioni/demmsoo/main/install.sh | bash
```

Then open a new terminal (or reload your shell configuration) and add the
tools you need:

```bash
demmsoo add php node composer
php --version
node --version
composer --version

# Search for other tools available on Docker Hub
demmsoo search jq
demmsoo add jq
jq --version
```

`demmsoo search --json TERM` prints the same results as a stable JSON
document. `demmsoo search --plain TERM` prints one tab-separated line per
result (`name`, `stars`, `official`, `description`) without the table, and
`--limit N` caps the number of results.

Prefer to review the installer before running it? See
[Installation](#installation).

## For scripts and agents

Short contract for automation. Full map: [`llms.txt`](llms.txt); agent skill:
[`skills/demmsoo/SKILL.md`](skills/demmsoo/SKILL.md).

**Non-interactive commands**

| Command | Notes |
|---|---|
| `demmsoo add TOOL... [--dry-run] [--json]` | `--json` implies `--dry-run` (`demmsoo.add.v1`). |
| `demmsoo list [--all] [--json]` | Empty list prints a message on stderr; `--json` returns `tools: []`. |
| `demmsoo search [--json] [--plain] [--limit N] TERM` | `--plain` is one TSV line per result. |
| `demmsoo run --image IMAGE [--dry-run] [--json] -- CMD` | `--dry-run` prints the `docker run` command and needs no Docker. |
| `demmsoo remove TOOL... [--dry-run] [--json]` | `--json` implies `--dry-run` (`demmsoo.remove.v1`). |
| `demmsoo config [--json] [COMMAND]` | `demmsoo.config.v1`. |
| `demmsoo allow [--yes] [--json] [DIR]` | Without `--yes` and without a terminal it fails with exit 3. `--json` prints `demmsoo.allow.v1` and does not imply `--yes`. |
| `demmsoo deny [--json] [DIR]` | `--json` prints `demmsoo.deny.v1` (`removed` is `false` when there was no trust record). |
| `demmsoo lock [--check] [--json] [TOOL...]` | `--check` exits 1 when the lockfile is missing or differs. |
| `demmsoo doctor [--json]` | `demmsoo.doctor.v1`; exits 4 when Docker is unavailable. |
| `demmsoo skill install\|status\|remove` | `status --json` prints `demmsoo.skill.v1`; `status` exits 1 when missing or outdated. |
| `demmsoo --version`, `demmsoo help [SUBCOMMAND]` | Exit 0. |
| `demmsoo --quiet SUBCOMMAND` | Suppresses informational messages; errors and warnings stay. |

**Exit codes:** `0` success, `1` runtime error, `2` usage error, `3` approval
required, `4` Docker unavailable. Errors go to stderr as `demmsoo: <message>`.

**Environment variables:** `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, `NO_COLOR`,
`COLUMNS`, `DEMMSOO_REPO_SLUG`, `DEMMSOO_VERSION` (see
[Environment variables](#environment-variables)).

**Traps**

- `demmsoo allow` without `--yes` in a pipe fails with exit 3.
- `demmsoo allow` must come before `demmsoo add` for a tool defined in
  `.demmsoo.sh`: until the file is approved, its tools are not registered.
- Host environment variables are not forwarded: declare them with `env[]` in
  `.demmsoo.ini` or `.demmsoo.sh`.
- The container `HOME` is `/tmp` and the container is ephemeral: `pip install`
  without `--target`, `npm install -g` and `python -m venv` do not persist.
- `--help` and `-h` are passed to the real command, not intercepted: use
  `--demmsoo-help` or `--leh` for the shim help.
- `demmsoo run --mount` can mount any host path, including system directories.

## Requirements

- Docker Engine 24.0 or higher;
- Bash 4.3 or higher (the code uses `local -n`, `mapfile` and `declare -A`);
- `sha256sum` (GNU coreutils) or `shasum` (macOS);
- a normal user session; using `sudo` is not necessary;
- `~/.local/bin` in the `PATH`.

The project is designed primarily for Linux. On macOS the default Bash is 3.2, which is too old: install a newer Bash (for example with Homebrew) and Docker Desktop. macOS support is not tested automatically.

## Installation

The remote installer downloads demmsoo and installs it in one step. Docker is
the only requirement:

```bash
curl -fsSL https://raw.githubusercontent.com/matteocastiglioni/demmsoo/main/install.sh | bash
```

If you prefer to review the script before running it:

```bash
curl -fsSL -o /tmp/demmsoo-install.sh \
    https://raw.githubusercontent.com/matteocastiglioni/demmsoo/main/install.sh \
&& bash /tmp/demmsoo-install.sh
```

The installer supports pinning a version (`--ref v0.0.0`) and reinstalling
without confirmation (`--force`).

Alternatively, clone the repository and install from source:

1. Clone the repository and enter the directory:

```bash
git clone https://github.com/matteocastiglioni/demmsoo.git
cd demmsoo
```

2. Install Demmsoo:

```bash
./build.sh
```

For a non-interactive reinstallation:

```bash
./build.sh --force
```

The script:

- installs the `demmsoo` command in `~/.local/bin`;
- installs the license text as `~/.local/bin/.demmsoo-LICENSE`;
- installs the agent skill as `~/.local/bin/.demmsoo-skill.md`;
- adds `~/.local/bin` to the beginning of the `PATH` in your shell
  configuration;
- installs nothing else on your machine: no PHP, Node.js or Composer, no
  tool commands, no Docker images.

You decide which tools to install, one at a time, with `demmsoo add`; the
official image of each tool is downloaded automatically on first use.

After installation, open a new shell or source the configuration file indicated by the script, for example:

```bash
. ~/.bashrc
```

## Uninstallation

If you installed with the one-liner, uninstall the same way (the installer
downloads the uninstall script for you):

```bash
curl -fsSL https://raw.githubusercontent.com/matteocastiglioni/demmsoo/main/install.sh \
    | bash -s -- --uninstall
```

If you installed from source, run:

```bash
./build.sh --uninstall
```

Both remove everything demmsoo installed:

- the `demmsoo` command and its internal files in `~/.local/bin`
  (including `.demmsoo-LICENSE`);
- every command added with `demmsoo add` (files that were not installed by
  demmsoo are never touched);
- the `PATH` entry added to your shell configuration;
- caches and trust data under `~/.cache/demmsoo`;
- the images built for customized tools (`demmsoo/*`).

Optional flags (the same for both):

```bash
--uninstall --dry-run   # show what would be removed
--uninstall --images    # also remove the base tool images
--uninstall --config    # also remove ~/.config/demmsoo
--uninstall --force     # no confirmation prompt
```

Project files (`.demmsoo.ini`, `.demmsoo.sh`, `.demmsoo.lock`) are never touched.

## Configuration

demmsoo is configured with plain files. All of them are optional: without any
configuration every tool uses its default registry definition.

| File | Scope | Trust |
|---|---|---|
| `~/.config/demmsoo/config.sh` | global: every project of this user | always trusted (user-owned) |
| `.demmsoo.ini` (project directory or any parent) | single project, declarative | none needed: data, never executed |
| `.demmsoo.sh` (project directory or any parent) | single project, executable | not trusted by default: approve with `demmsoo allow` |
| `.demmsoo.lock` (project directory or any parent) | single project, images only | none needed: generated data, never executed |

Resolution order, from lower to higher priority:

1. registry definition (built-in tools);
2. global overrides (`~/.config/demmsoo/config.sh`);
3. project manifest (`.demmsoo.ini`);
4. project overrides (`.demmsoo.sh`, after `demmsoo allow`);
5. lockfile pins (`.demmsoo.lock`, image only, wins over everything).

The split mirrors Composer and npm: the common case (pin images, set env
variables, register tools) is **data** that can be committed and used in CI
without any approval; only executable code needs the trust mechanism.

`demmsoo config [COMMAND]` shows which files were found, their trust state and
how a command is resolved:

```bash
demmsoo config            # configuration files and trust state
demmsoo config php        # also the resolved image and customizations
demmsoo config --json     # the same data as a stable JSON document
```

### Global configuration

Create `~/.config/demmsoo/config.sh` to customize tools for the whole system.
The file is plain shell code, sourced by demmsoo on every run.

Each tool can be overridden with a function named `demmsoo_override_<command>`,
which runs after the registry definition and may change any `TOOL_*` field
(see [Overridable fields](#overridable-fields)):

```bash
# ~/.config/demmsoo/config.sh

# Pin the PHP version system-wide and restore the production php.ini
# (the official image ships the development one). TOOL_RUN builds the
# derived image demmsoo/php:<digest> on first use.
demmsoo_override_php() {
    TOOL_IMAGE='php:8.3-alpine'
    TOOL_RUN=('mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"')
}

# Add git to the Node image.
demmsoo_override_node() {
    TOOL_RUN=('apk add --no-cache git')
}
```

### Project manifest (.demmsoo.ini)

The manifest is the declarative, trust-free way to configure a project. It is
an INI-like file, **parsed as data and never executed**, so it is safe to
commit and to use in CI without any approval:

```ini
# .demmsoo.ini

# Pin the Python version for this project.
[python]
image = python:3.11-alpine

# Extra environment variables and mounts.
[composer]
env[] = COMPOSER_DISABLE_NETWORK=1
mounts[] = /path/to/project/shared:/shared:ro

# Run the container as root (e.g. to install packages at runtime).
[node]
user = root

# Register extra tools not present in the registry (one per line).
[project]
tools = helm
tools = terraform
```

Format rules:

- `[section]` selects the tool command it configures; the special `[project]`
  section registers extra tools;
- `key = value` sets a single-value field; `key[] = value` appends to a list
  field;
- `#` and `;` start a comment; values are taken verbatim (no quoting, no
  escapes);
- unknown keys are an error, so typos never pass silently.

Supported keys per tool section: `image`, `container_command`, `commands[]`,
`entrypoint`, `user`, `env[]`, `mounts[]`, `cache_name`, `cache_mount`,
`cache_env[]`, `server_trigger`, `server_engine`, `server_adapters[]`. The
`[project]` section supports `tools`.

Because the manifest is untrusted data, `mounts[]` in `.demmsoo.ini` and
`.demmsoo.lock` may only mount paths inside the project directory: a mount
whose host side is outside it is rejected. Use `.demmsoo.sh` (approved with
`demmsoo allow`) for any other host path.

Hooks, custom tools with hooks, and `TOOL_RUN` build instructions are
**code**, not data: they belong to `.demmsoo.sh` (see below). If you find
yourself needing them, that is the signal to switch files.

### Project configuration (.demmsoo.sh)

When the manifest is not enough - hooks, custom tool definitions, build-time
customizations - a project can use an executable configuration file named
`.demmsoo.sh`, searched from the current directory upward. The file is plain
shell code, read by demmsoo whenever a command runs, and uses the same
override functions as the global config:

```bash
# .demmsoo.sh
demmsoo_override_python() {
    TOOL_IMAGE='python:3.11-alpine'   # pin the Python version for this project
}

# Register an extra tool not present in the registry: define it with a
# demmsoo_tool_<name> function, then declare it.
demmsoo_tool_helm() {
    TOOL_NAME='helm'
    TOOL_IMAGE='alpine/helm:3.14'
    TOOL_COMMANDS=(helm)
    TOOL_CONTAINER_COMMAND=''
    TOOL_ENTRYPOINT=''
    TOOL_USER='host'
    TOOL_ENV=()
    TOOL_MOUNTS=()
    TOOL_CACHE_NAME=''
    TOOL_CACHE_MOUNT=''
    TOOL_CACHE_ENV=()
    TOOL_SERVER_TRIGGER=''
    TOOL_SERVER_ENGINE=''
    TOOL_SERVER_ADAPTERS=()
    TOOL_HOOKS=()
}
demmsoo_register_tool helm
```

A project tool appears in `demmsoo list --all` marked with `(project)` and its
shims are installed with `demmsoo add helm` like any other tool.

Note the order: until `.demmsoo.sh` is approved, its tools are not registered,
so `demmsoo allow` must come before `demmsoo add helm`:

```bash
demmsoo allow          # approve .demmsoo.sh (first time, or after every edit)
demmsoo add helm
helm version
```

#### Hooks

A tool can run custom Bash logic before `docker run` through hooks: pairs of
`command=function` in `TOOL_HOOKS`. The function must be defined in the same
configuration file, receives the command arguments and may modify the
`command_args` array in place:

```bash
# .demmsoo.sh
# Always run composer install/update without interaction.
composer_no_interaction() {
    case "${command_args[0]:-}" in
        install|update)
            case " ${command_args[*]} " in
                *" --no-interaction "*) ;;          # already present
                *) command_args+=(--no-interaction) ;;
            esac
            ;;
    esac
}

demmsoo_override_composer() {
    TOOL_HOOKS=(composer=composer_no_interaction)
}
```

Hooks are the declared escape hatch for imperative logic: prefer the
declarative `TOOL_*` fields whenever they are enough.

#### Custom server adapters

The automatic server detection recognizes a fixed set of frameworks (see
[Automatic server detection](#automatic-server-detection)). A tool with a
server not in that list can still be adapted with two pieces, both defined in
the configuration file:

1. a **hook** that recognizes the server in the arguments and sets the
   `ADAPTER` variable to a name of your choice;
2. a **`demmsoo_custom_adapter_spec <name>` function** that declares the
   host/port flags of that server, with the same contract as the built-in
   table: it sets `ADAPTER_HOST_LONG`, `ADAPTER_HOST_SHORT`,
   `ADAPTER_PORT_LONG`, `ADAPTER_PORT_SHORT` and `ADAPTER_SERVER_PORT`, and
   returns non-zero for names it does not handle.

```bash
# .demmsoo.sh
# Recognize `myserver serve` and treat it as a dev server.
detect_myserver() {
    ADAPTER=''
    [[ "${command_args[0]:-}" == serve ]] && ADAPTER='myserver'
}

demmsoo_custom_adapter_spec() {
    case "$1" in
        myserver)
            ADAPTER_HOST_LONG='--host'; ADAPTER_HOST_SHORT=''
            ADAPTER_PORT_LONG='--port'; ADAPTER_PORT_SHORT=''
            ADAPTER_SERVER_PORT=4000
            ;;
        *) return 1 ;;
    esac
}

demmsoo_override_myserver() {
    TOOL_HOOKS=(myserver=detect_myserver)
}
```

With this in place, `myserver serve` gets the same treatment as the built-in
servers: the port is published automatically and the listening address is
normalized to `0.0.0.0`. Custom specs win over the built-in table, so they
can also change the flags or the default port of a known framework.

#### Trust model

`.demmsoo.sh` is executable code that comes with the repository, so it is
**not trusted by default** (direnv-style approval). Until it is approved,
demmsoo prints a warning and ignores it:

```bash
demmsoo allow          # approve the project config found from the current directory
demmsoo deny           # revoke the approval
```

`demmsoo allow` asks for confirmation on the terminal. In scripts, CI or AI
agents, pass `--yes` (or `-y`) to approve without a prompt:

```bash
demmsoo allow --yes
```

Without `--yes`, `demmsoo allow` fails when stdin is not a terminal, so a
non-interactive caller never hangs waiting for input.

Both commands accept `--json`: `demmsoo allow --json` prints a
`demmsoo.allow.v1` document (it does not imply `--yes`, so the approval still
needs `--yes` or a terminal) and `demmsoo deny --json` prints a
`demmsoo.deny.v1` document with `removed: true|false`.

The approval stores the SHA-256 digest of the file content. Any later edit
changes the digest and requires a new `demmsoo allow`. The manifest and the
lockfile are not affected: they are data and never executed.

#### Lockfile

`demmsoo lock` writes `.demmsoo.lock` in the project directory (next to
`.demmsoo.sh` when present, otherwise in the current directory) and pins the
image of every tool (or of the listed tools only) using the local image ID
when the image is already present:

```bash
demmsoo lock           # pin all tools
demmsoo lock python    # pin a single tool
demmsoo lock --check   # exit 1 when the lockfile is missing or differs
demmsoo lock --json    # print the result as a JSON document (demmsoo.lock.v1)
```

The lockfile is data in the same INI-like format as the manifest and wins
over the image settings of `.demmsoo.ini`, `.demmsoo.sh` and the global config,
so a locked project always runs the pinned images:

```ini
# .demmsoo.lock (generated)
[python]
image = sha256:0c5b4d7d1f1e...
```

The lockfile is regenerated by `demmsoo lock`. It is parsed as data, so it
needs no approval and can be committed for reproducible CI runs. It pins
images only: `TOOL_RUN` customizations are not recorded, so a locked project
still rebuilds its derived images from the current definitions.

### Overridable fields

Every `demmsoo_override_<command>` function and every `demmsoo_tool_<name>`
definition sets the fields below. All of them are optional unless noted; the
registry provides the defaults.

| Field | Meaning |
|---|---|
| `TOOL_NAME` | Canonical tool name. |
| `TOOL_IMAGE` | Docker image (official, pulled on demand). |
| `TOOL_COMMANDS` | Array of shim command names served by this definition. (Required for new tools.) |
| `TOOL_CONTAINER_COMMAND` | Executable invoked inside the container. Defaults to the shim command actually invoked. |
| `TOOL_ENTRYPOINT` | Docker `--entrypoint` override for images shipping their own entrypoint. Empty = no override. |
| `TOOL_USER` | `host` (default) or `root` inside the container. |
| `TOOL_ENV` | Array of `KEY=VALUE` environment variables. |
| `TOOL_MOUNTS` | Array of `HOST:CONTAINER[:ro]` extra volumes. |
| `TOOL_CACHE_NAME` | Cache bucket under `~/.cache/demmsoo/`. Empty = none. |
| `TOOL_CACHE_MOUNT` | Container path where the cache bucket is mounted. |
| `TOOL_CACHE_ENV` | Environment variables required by the tool image, each pointing to the cache path inside the container (e.g. `npm_config_cache`, `PIP_CACHE_DIR`: these are the variable names the tool itself reads, not demmsoo conventions). |
| `TOOL_SERVER_TRIGGER` | Argument that triggers server adaptation (e.g. `-S`). |
| `TOOL_SERVER_ENGINE` | Engine used by the trigger: `endpoint` (TRIGGER host:port). Empty = no trigger engine. |
| `TOOL_SERVER_ADAPTERS` | Adapter names recognized by argument scanning (metadata; the specs live in the adapter tables, see [Custom server adapters](#custom-server-adapters)). |
| `TOOL_HOOKS` | Array of `command=function` pairs: opt-in hooks that run before `docker run` and may modify the arguments. The function must be defined in the same configuration file (see [Hooks](#hooks)). |
| `TOOL_RUN` | Array of Dockerfile `RUN` instructions. When set, demmsoo builds a derived image (`demmsoo/<name>:<digest>`) from `TOOL_IMAGE` plus these instructions on first use; the digest covers the base image and the instructions, so the image is rebuilt only when they change. |

Notes on `TOOL_RUN`:

- the derived image is built on the first execution and reused afterwards;
- `demmsoo config <command>` shows the base image and the applied customizations;
- `TOOL_RUN` executes arbitrary build-time code inside the container: use it
  only in configurations you trust (see [Security](#security-and-limitations)).

## Usage

`demmsoo --version` prints the installed version. `demmsoo` with no arguments
and `demmsoo help` print the main help (exit 0), and `demmsoo help SUBCOMMAND`
prints the help of one subcommand (the same as `demmsoo SUBCOMMAND --help`).

`demmsoo doctor` checks the environment: Bash version, `sha256sum`/`shasum`,
Docker and its daemon, `~/.local/bin` in `PATH`, the installed dispatcher and
registry, the cache directory and the trust state of the project config. It
exits non-zero when a check fails. `demmsoo doctor --json` prints the same
checks as a stable JSON document.

`demmsoo skill` installs the Demmsoo agent skill for an AI agent. The skill is
embedded in the installed `demmsoo`, so no network is needed:

```bash
demmsoo skill install          # .agents/skills/demmsoo/SKILL.md in the project
demmsoo skill install --user   # ~/.agents/skills/demmsoo/SKILL.md
demmsoo skill status           # exit 0 when installed and up to date
demmsoo skill remove           # refuses to delete a modified skill
```

`--dir PATH` installs into `PATH/demmsoo/SKILL.md` (for example
`--dir .claude/skills`). `demmsoo skill status --json` prints a stable JSON
document (`demmsoo.skill.v1`).

`demmsoo completion bash` and `demmsoo completion zsh` print a shell completion
script. The global `--quiet` option (before the subcommand) suppresses
informational messages while keeping errors and warnings:

```bash
demmsoo completion bash > ~/.local/share/bash-completion/completions/demmsoo
demmsoo --quiet add php   # no output on success
```

Commands are executed in the current directory, mounted in the container with the same path and with the UID/GID of the host user.

```bash
# Public commands use the shims
php --version
node --version
npm install
npx eslint .
composer install
```

Arguments are kept separate, so paths or values containing spaces are also supported:

```bash
node -e 'console.log(process.argv[1])' 'value with spaces'
```

## Exit codes

`demmsoo` and the shims use these exit codes:

| Code | Meaning |
|---|---|
| `0` | Success. |
| `1` | Runtime error (missing config, failed build, hook error, ...). |
| `2` | Usage error: unknown option, missing argument, invalid value. |
| `3` | Approval required: `demmsoo allow` needs a terminal or `--yes`. |
| `4` | Docker unavailable: `docker` not found in `PATH` (or `demmsoo doctor` found the daemon unreachable). |

Errors are printed to stderr as `demmsoo: <message>`. A tool command run
through a shim exits with the exit code of the tool inside the container.

## Environment variables

| Variable | Effect |
|---|---|
| `XDG_CONFIG_HOME` | Base directory for `demmsoo/config.sh` and `demmsoo/custom-tools.ini` (default `~/.config`). |
| `XDG_CACHE_HOME` | Base directory for the `demmsoo/` cache buckets and the trust store (default `~/.cache`). |
| `NO_COLOR` | Any non-empty value disables the colored `serving on` line. |
| `COLUMNS` | Width used by `demmsoo search` when stdout is not a terminal (default `100`). |
| `DEMMSOO_REPO_SLUG` | `install.sh` only: GitHub `owner/repo` to download from (default `matteocastiglioni/demmsoo`). |
| `DEMMSOO_VERSION` | `build.sh` only: version string embedded in the installed dispatcher (default: `git describe`, then `dev`). |

## Shim options

The shims support:

- `--demmsoo-root` or `--ler`: runs the process in the container as root;
- `--demmsoo-port PORT` or `--lep PORT`: publishes the same host/container port;
- `--demmsoo-port HOST_PORT:CONTAINER_PORT` or `--lep HOST_PORT:CONTAINER_PORT`:
  publishes different ports;
- `--demmsoo-help` or `--leh`: shows the shim options;
- `--`: ends the parsing of the shim options; the arguments after it are passed
  to the real command verbatim.

`--help` and `-h` are not intercepted by the shim and are passed to the
real command. To display the shim help use `--demmsoo-help` or
`--leh`:

```bash
php --help
node -h
php --demmsoo-help
node --leh
```

Shim options must be given immediately after the command name:

```bash
node --demmsoo-port 3000 server.js
npm --demmsoo-port 5173 run dev
php --demmsoo-root -S 127.0.0.1:8000
php --ler --lep 8000 -S 127.0.0.1:8000
node --lep 3000 --lep 9229 server.js
```

When the first argument of the real command is encountered, everything that
follows is passed to the command without reinterpretation. Shim options
cannot be inserted after that point.

Examples:

```bash
php --demmsoo-port 8000 -S 127.0.0.1:8000
node --demmsoo-port 3000 server.js --demmsoo-port 1234
npm --lep 5173 run dev
composer --demmsoo-root install
```

The `demmsoo` command is the only supported entry point: the other internal
files in `~/.local/bin` are not meant to be used directly.

Interactive mode is automatically detected when stdin and stdout
are terminals. When the command is used in a pipe, the shim avoids
forcing a TTY.

Examples:

```bash
php --demmsoo-port 8000 -S 0.0.0.0:8000
npm --demmsoo-root install
npx --demmsoo-port 5173 vite --host 127.0.0.1 --port 5173
node --version
```

Ports are not published automatically for normal CLI commands like
`php --version` or `npm install`; detected development servers publish their
port automatically (see [Automatic server detection](#automatic-server-detection)).
Published ports are available only on `127.0.0.1` of the host, not on the
other network interfaces. The server in the container must still
listen on `0.0.0.0`, as in the PHP example.

### Automatic server detection

Where possible, the shims automatically recognize the most common development
servers and add the correct port mapping and listening address.
Supported, among others:

- PHP built-in server (`-S`);
- Python `http.server` (`python -m http.server`);
- Vite and Vite Preview;
- Next.js;
- Angular CLI;
- Webpack Dev Server and Rspack;
- Parcel;
- Storybook;
- Astro, Nuxt and SvelteKit;
- Vue CLI Service and Create React App;
- Docusaurus;
- Wrangler;
- `serve`, `http-server` and `browser-sync`.

Examples that do not require explicit `--demmsoo-port`:

```bash
php -S 127.0.0.1:8000
python -m http.server 8000
npx vite --host 127.0.0.1 --port 5173
npx next dev --hostname 127.0.0.1 --port 3000
npm run dev
```

When a server is detected, the shim prints the address to open on the host
before starting the container:

```
demmsoo: serving on http://127.0.0.1:8000
```

On a terminal the line is highlighted in bold green; set `NO_COLOR=1` to
disable the color. The server inside the container listens on `0.0.0.0`, so
its own startup banner shows `0.0.0.0`; the published port is reachable only
on `127.0.0.1` of the host, which is the address printed by the shim.

For `npm run dev` the shim reads the script from the `package.json` and tries
to recognize the framework used. Detection is intentionally
conservative: if the command or framework is not recognized, use the explicit
fallback with the shim options immediately after the command:

```bash
node --demmsoo-port 3000 server.js
npm --lep 5173 run dev
```

In these cases the application must be configured on its own to
listen on `0.0.0.0`. The Docker mapping alone does not change the address the
application listens on.

Shim options must always be inserted before the first argument of the real
command, for example:

```bash
npx --demmsoo-port 5173 vite --host 127.0.0.1 --port 5173
```

## Registry tools

Every tool lives in the registry: the built-in ones (`php`, `node`, `npm`,
`npx`, `composer`) are suggested by the quick start, the others are listed
below. Nothing is installed during setup: use `demmsoo add` to add a tool only
when you need it.

The registry is curated: every entry is verified by hand (official image,
working entrypoint, host caches where they matter). Any other image published
on Docker Hub can still be added as a custom tool with
`demmsoo add NAME:IMAGE_TAG` (see below).

| Tool | Image | Commands |
|---|---|---|
| jq | ghcr.io/jqlang/jq:1.7.1 | jq |
| python | python:3.12-alpine | python, python3 |

`demmsoo list` shows the tools whose shims are installed, with their image and
commands. Add `--all` to see every registered tool, including the ones that
are not installed yet. When no tool is installed, it prints a message on
stderr instead of an empty output:

```bash
demmsoo list          # installed tools only
demmsoo list --all    # the whole registry
demmsoo list --json   # the same data as a stable JSON document
```

`demmsoo add` installs the shims for one or more tools. It refuses to overwrite
an existing file that is not a demmsoo shim. `--dry-run` prints what would be
installed without changing anything, and `--json` prints the same plan as a
JSON document (`demmsoo.add.v1`, implies `--dry-run`):

```bash
demmsoo add jq python
demmsoo add jq --dry-run   # show the plan, install nothing
demmsoo add jq --json      # the plan as JSON
jq --version
python --version
```

### Custom tools (`demmsoo add NAME:IMAGE_TAG`)

You are not limited to the registry. The same command can define a tool from
any image, without any configuration file to edit:

```bash
demmsoo add team/helmctl:1.2.3
helmctl --version
```

The command name is the last segment of the image reference (without tag:
`team/helmctl:1.2.3` defines `helmctl`). The definition is saved as data in
`~/.config/demmsoo/custom-tools.ini`, in the same INI format as the lockfile,
so it survives across shells and projects. The definition is data, never
code: no hooks, no build-time instructions - for those, use the project
configuration.

Rules of the short form:

- a **tag is mandatory** for single-segment names: `demmsoo add deno` is an
  error, while `demmsoo add deno:2.0` works. Namespaced images without a tag
  are accepted as written (`demmsoo add hashicorp/terraform`), so pin the tag
  explicitly to keep the image from floating;
- digests (`image@sha256:...`) and registry hosts with a port are not
  expressible in the short form: use the explicit form below;
- nothing is pulled until the command is used for the first time.

### Pinning an image (`demmsoo add NAME --image IMAGE`)

An already registered tool can be pinned to a specific image:

```bash
demmsoo add python --image python:3.11-alpine
```

The pin has the same reach as the custom definition: every project of the
user, until a project manifest or lockfile overrides it. Pinning again
replaces the previous definition instead of duplicating it.

Both forms install the shims immediately; the definition can be adjusted
afterwards by editing `~/.config/demmsoo/custom-tools.ini` (fields:
`image`, `container_command`, `commands[]`, `entrypoint`, `user`, `env[]`,
`mounts[]`, `cache_name`, `cache_mount`, `cache_env[]`, `server_trigger`,
`server_engine`, `server_adapters[]`). `demmsoo remove NAME` deletes the
definition together with the shims, so the tool stops being registered.

### Requesting a new tool

Because every entry is verified by hand, the list grows one tool at a time.

If a tool you need is missing, you have two options:

- **right now**: install it as a custom tool with
  `demmsoo add NAME:IMAGE_TAG` (see above), or define it yourself in the
  project manifest or configuration (see
  [Project manifest](#project-manifest-demmsooini) and
  [Project configuration](#project-configuration-demmsoosh));
- **for everyone**: open an issue on
  [GitHub](https://github.com/matteocastiglioni/demmsoo/issues) asking to add
  it to the registry. Include the tool name, the Docker image you use and the
  command it provides. Tools that fit best are official images of generic
  development tools. If you want to write the tool definition yourself, a
  pull request adding only a `tools/<name>/` directory is welcome too - see
  [CONTRIBUTING.md](CONTRIBUTING.md#adding-a-new-tool).

### Running one-off commands

`demmsoo run` executes an occasional command in an arbitrary image without
installing a permanent shim:

```bash
demmsoo run --image alpine:3.20 -- sh -c 'cat /etc/os-release'
```

Options:

- `--image IMAGE` or `-i IMAGE` (required): Docker image to use;
- `--entrypoint EXECUTABLE`: Docker `--entrypoint` override;
- `--env KEY=VALUE` or `-e KEY=VALUE`: environment variable, repeatable;
- `--mount HOST:CONTAINER[:ro]` or `-m HOST:CONTAINER[:ro]`: extra volume,
  repeatable;
- `--network MODE`: Docker `--network` mode (for example `none` or `host`);
- `--pull POLICY`: Docker `--pull` policy (`always`, `missing`, `never`);
- `--user USER[:GROUP]`: run as this user instead of the host UID/GID;
- `--workdir PATH`: working directory inside the container;
- `--read-only`: mount the container root filesystem read-only;
- `--dry-run` or `-n`: print the assembled `docker run` command instead of
  running it (does not require Docker);
- `--json`: print the same command as a JSON document (`demmsoo.run.v1`);
- `--`: separates the options from the command to run (required).

Everything after `--` is passed to the container verbatim, like the shim
commands do with their own arguments:

```bash
demmsoo run --image golang:1.22-alpine \
    --env GOFLAGS=-mod=mod \
    --mount "$PWD:/src:ro" \
    -- go version
```

The full option list is also available with `demmsoo run --help`.

### Removing a tool

`demmsoo remove` removes the shims, the derived images, the base image and the
cache bucket of one or more installed tools - useful to clean up a tool that
was installed only for testing. Shared resources are kept while any remaining
tool uses them, and project files (`.demmsoo.ini`, `.demmsoo.sh`, `.demmsoo.lock`) are never
touched:

```bash
demmsoo remove php --dry-run   # show what would be removed
demmsoo remove php --json      # the plan as JSON (demmsoo.remove.v1)
demmsoo remove php             # remove shims, images and cache of php
demmsoo remove --all           # clean up every registered tool
```

## Cache

Caches are kept on the host under:

```text
~/.cache/demmsoo/node
~/.cache/demmsoo/composer
~/.cache/demmsoo/pip
```

This avoids re-downloading npm and Composer packages every time, without putting caches or configurations in the mounted project.

## Container behavior

Each command runs in a new container. Only the project directory and the cache
directories survive the command.

- The container `HOME` is `/tmp`. Files written to `$HOME` are lost when the
  command exits.
- `pip install` without `--target`, `npm install -g` and `python -m venv` write
  to `$HOME` or to a path inside the container. They do not persist. Install
  packages into the project directory instead.
- A virtual environment created inside the container points to a container path.
  It does not work on the host.
- Host environment variables do not reach the container. Declare the variables a
  tool needs with `env[]` in `.demmsoo.ini` or `.demmsoo.sh`.
- A section in `.demmsoo.ini` matches the command name, not the tool name.
  `[python]` applies to `python`. `[python3]` applies to `python3`.
- Demmsoo starts one container per command. It has no compose support and no
  shared network. A service that needs MySQL or Redis needs a separate
  `compose.yaml`.
- The registry images contain only their default extensions. For PHP extensions
  such as `gd`, `intl`, `pdo_mysql` or `redis`, pin an image with
  `demmsoo add php --image IMAGE`.
- Xdebug is not in the default PHP image. Use a custom image that contains
  Xdebug, and set `XDEBUG_MODE` and the client host with `env[]`.

## Security and limitations

- Docker must already be installed and the daemon must be started.
- `--demmsoo-root` can create files owned by root in the project: use it only when necessary.
- The container has write access to the current directory because it must be able to create `node_modules`, `vendor` and other development artifacts.
- `demmsoo run --mount` can mount any host path into the container, including system directories: mounting `/` or `/etc` gives the container broad access to the host. demmsoo prints a warning for system paths, but the mount is allowed because it is a legitimate advanced use.
- The images use official tags from the Docker registry; for fully reproducible environments use pinned versions and digests via the project manifest and the lockfile.
- The approval of `.demmsoo.sh` is stored under `~/.cache/demmsoo/trusted`, like any per-user tool of this kind (direnv, asdf): it protects against *accidentally* running a config that was not reviewed, not against a malicious process already running in your user session.
- `demmsoo allow` approves the config of the directory passed as argument: run it only on projects you have reviewed.
- You are responsible for the third-party Docker images you run and for the host paths you mount: verify the image and the mount before running them.

## Verification

After installation:

```bash
command -v php node composer
php --version
node --version
composer --version
demmsoo doctor
```

`command -v` should show the shims under `~/.local/bin`, while the
real executables are resolved exclusively inside the containers.
`demmsoo doctor` checks Bash, `sha256sum`/`shasum`, Docker and its daemon, PATH,
the installed dispatcher and registry, the cache directory and the trust state
of the project config.

`npm` and `npx` are separate registry tools: add them with
`demmsoo add npm npx` if you need them.

## Contributing

Bug reports and tool requests go to the
[issue tracker](https://github.com/matteocastiglioni/demmsoo/issues); code and
documentation changes go through pull requests. New registry tools are
accepted as self-contained pull requests: a tool PR only adds a
`tools/<name>/` directory, nothing else. See
[CONTRIBUTING.md](CONTRIBUTING.md) for the details, the style conventions
and the test workflow.

## License

Demmsoo is free software, released under the GPL-2.0-only license. See
[LICENSE](LICENSE) for the full text and [NOTICE](NOTICE) for the copyright
notice.

The Demmsoo name and logo are trademarks of Matteo Castiglioni and are not
licensed under GPL-2.0-only; see [TRADEMARKS.md](TRADEMARKS.md).

Demmsoo is an independent project, not affiliated with or endorsed by Docker,
Inc. Docker and Docker Hub are trademarks of Docker, Inc.; all other
trademarks belong to their respective owners.
