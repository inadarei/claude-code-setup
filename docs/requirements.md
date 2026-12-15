# Requirements

## Purpose

This repository supplies one set of agent instructions and one Claude Code settings file. An installer copies them to the computer of the user.

## Installer requirements

| ID | Requirement |
|---|---|
| R1 | The user can start the installer with `curl -fsSL <url> \| sh`. |
| R2 | The installer installs `AGENTS.md` for each supported tool that has a configuration folder. |
| R3 | The installer installs `.claude/settings.local.json` to `~/.claude/settings.local.json` if `~/.claude` exists. |
| R4 | The installer does not create the main configuration folder of a tool. |
| R5 | If a destination file exists, the installer asks `Should I overwrite [N/y]`. The default answer is "no". |
| R6 | If the answer is "no", the installer skips the file and continues. |
| R7 | If the answer is "yes", the installer makes a backup with a timestamp before it overwrites the file. |
| R8 | If the installer cannot ask the question, it skips the existing file. |
| R9 | A failed download does not change an existing file. |
| R10 | At the end, the installer shows which files it installed, skipped, or failed to install. |

## Destinations

| Tool | Condition | Destination of `AGENTS.md` |
|---|---|---|
| Claude Code | `~/.claude` exists | `~/.claude/CLAUDE.md` |
| Codex | `$CODEX_HOME` exists (default: `~/.codex`) | `AGENTS.md` in that folder |
| Antigravity | `~/.gemini` exists | `~/.gemini/config/AGENTS.md` |
| Grok | `~/.grok` exists | `~/.grok/AGENTS.md` |

## Decisions

- **D1 (2026-12-14):** Version 2 contains only `AGENTS.md` and `.claude/settings.local.json`. The commands, hooks, and scripts of version 1 are removed. The `v1` tag keeps them.
- **D2 (2026-12-14):** The installer installs the instructions for all tools that it finds, not only for the first tool.
- **D3 (2026-12-14):** Use in CI is out of scope.
