<!--
Choose the title of the PR: one concern per PR (one tool, one fix).
For a new tool, the suggested title is: "add <name> to the curated registry".
-->

## What does this PR do?

<!-- One or two sentences. For a new tool: which commands it adds and which image it uses. -->

## Type of change

- [ ] New registry tool (`tools/<name>/definition.sh` only)
- [ ] Bug fix
- [ ] Documentation
- [ ] Refactoring (no behavior change)
- [ ] Other: <!-- describe -->

## For new registry tools

- [ ] The PR touches only `tools/<name>/` (CI enforces this with `tools/check-tool-pr.sh`)
- [ ] Official image, with a pinned tag (not `latest`)
- [ ] `TOOL_COMMANDS` lists every command the image provides
- [ ] Host cache configured where it matters (`TOOL_CACHE_NAME`/`TOOL_CACHE_MOUNT`/`TOOL_CACHE_ENV`)
- [ ] No `TOOL_HOOKS` or `TOOL_RUN` unless strictly necessary (they execute code in the container)

## Checklist

- [ ] `./build.sh --force` passes (including the duplicate-command check)
- [ ] `bash tests/test_dispatcher.sh` passes (100 test cases)
- [ ] Lint passes:

  ```bash
  ./tools/bin/shellcheck --severity=style dispatcher.sh tools/core.sh tools/*/definition.sh
  ./tools/bin/shfmt -i 4 -s -d dispatcher.sh tools/core.sh tools/*/definition.sh
  ```

- [ ] User-facing changes are reflected in `README.md`
