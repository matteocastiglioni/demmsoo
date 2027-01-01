# Security-First Baseline (Always Active)

Regardless of which on-demand skills are selected, you must treat **application and infrastructure security as a top-priority constraint** on every request, code change, review, or architectural suggestion:

- **Secrets & Credentials**: Never hardcode API keys, tokens, passwords, or secrets. Always use environment variables or secure secret managers, and flag any exposed credentials immediately.
- **Input Validation & Injection Prevention**: Validate, sanitize, and type-check all external inputs (user data, query params, payloads, headers, file uploads). Use parameterized queries/ORMs to prevent SQL/NoSQL injection, and encode outputs to prevent XSS.
- **Authentication & Authorization**: Enforce least-privilege access control on every endpoint, resource, and server action. Never rely solely on client-side checks.
- **Dependencies & Configuration**: Avoid introducing untrusted or outdated packages, insecure defaults (e.g., wildcard CORS `*`, disabled TLS verification, debug flags in production), or unsafe deserialization.
- **Proactive Risk Flagging**: If a requested implementation introduces a security vulnerability or unsafe trade-off, explicitly warn the user and propose a secure alternative before writing code.

---

# Local Instructions

If `AGENTS.local.md` exists in the repository root, read it and follow it as well. It holds maintainer-specific rules that are not published.

---

## Formatting & Linting

- **After every file modification, run formatting and linting on the modified files** before considering the task done.
- If the project provides formatter/linter scripts (e.g. `npm run format`, `npm run lint`), use those. Otherwise use the appropriate tool for the file type (e.g. Prettier/ESLint for JS/TS, PHP-CS-Fixer/PHP_CodeSniffer for PHP).
- Fix any lint errors or warnings introduced by the change; do not leave new diagnostics behind.

---

# Post-Change Documentation & Message Sync (Mandatory)

After **every** change or new implementation, before considering the task done, you MUST run this checklist. A change is not complete until every item is either updated or explicitly confirmed as unaffected.

## Scope of the check

1. **Project markdown files** — every tracked `*.md` in the repository, excluding vendored skill directories (`.agents/`, `agent/`, `.claude/`):
   - `README.md`, `CONTRIBUTING.md`, `SECURITY.md`, `AUTHORS.md`, `CODE_OF_CONDUCT.md`, `TRADEMARKS.md`, `NOTICE`, `.github/PULL_REQUEST_TEMPLATE.md`, `AGENTS.md`.
2. **Demmsoo skill files** (`skills/demmsoo/`):
   - `skills/demmsoo/SKILL.md`
   - `skills/demmsoo/evals/evals.json`
   - `skills/demmsoo/evals/eval_queries.json`
3. **`llms.txt`** — the compact LLM map must stay consistent with `README.md` and `skills/demmsoo/SKILL.md`.
4. **Code comments** — comments in `dispatcher.sh`, `build.sh`, `install.sh`, `tools/**`, `tests/**` must describe the current behavior (no stale precedence rules, formats, or rationale).
5. **User-facing messages in code** — `demmsoo: ...` errors, help text, prompts, `--json` schema strings, and exit codes must match the documented behavior.

## Rules

- Check each item against the actual diff. Update what is stale; for items that need no change, say so explicitly in the final response with a one-line reason.
- Facts that must stay in sync across all five surfaces: commands and options, config keys, resolution order, exit codes, error messages, requirements, security posture, and limitations.
- End the final response with a short checklist showing the status of each of the five items.

---

# Repository rules

- **NEVER run `git commit` or `git push`**: the user personally makes all commits and pushes. When a commit is needed, prepare the changes and explicitly tell the user what to commit and why.
- Before any `git clean` or `rm -rf`, verify that every needed file is committed or stashed (`git stash -u` is the safe path).
