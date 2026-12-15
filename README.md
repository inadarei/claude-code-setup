# Installation

```sh
curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh
```

# What This Is

Effective Claude Code setup (with support for AGY/Codex/etc as well) for experienced software engineers. 

<img width="1792" height="1008" alt="image" src="https://github.com/user-attachments/assets/9157522a-a585-4cee-b8e2-eb4297e5b605" />

## Key Principles:

1. You are in charge, not AI
2. You make all of the decisions, via active brainstorming with AI, and code doesn't change without your approval
3. Brainstormings with the AI are summarized with "Save facts that change the next action rather than the whole conversation" mindset
4. All of the decisions (requirements, design, architecture, implementation, etc.) are documented. Documentation is updated as work progresses
5. Virtually all work is carried, in parallel, by sub-agents on branches/worktrees
6. Implementation with [Herdr](https://herdr.dev) is treated as first-class citizen
7. CLAUDE Code is the focus, but AGENTS.md and other coding harnesses are also reasonably supported

## Files Affected

The installer writes a file only if the configuration folder of the tool exists:

| Tool | Source | Destination |
|---|---|---|
| Claude Code | `AGENTS.md` | `~/.claude/CLAUDE.md` |
| Claude Code | `.claude/settings.local.json` | `~/.claude/settings.local.json` |
| Claude Code | `hooks/guard.py` | `~/.claude/hooks/guard.py` |
| Claude Code | The hook entry | Added to `~/.claude/settings.json`. All other settings stay. |
| Codex | `AGENTS.md` | `~/.codex/AGENTS.md` (or `$CODEX_HOME/AGENTS.md`) |
| Antigravity | `AGENTS.md` | `~/.gemini/config/AGENTS.md` |
| Grok | `AGENTS.md` | `~/.grok/AGENTS.md` |

If a file exists, the installer asks before it overwrites the file. The default answer is "no". If you answer "y", the installer makes a backup first.

> **Warning:** The settings file sets the Claude Code permission mode to `bypassPermissions`. Claude Code then does most actions without a permission prompt. Read [the file](.claude/settings.local.json) before you install it.

## The guard hook

The hook keeps the lead agent (your usual session) away from the code:

- It refuses a code change and the merge of a PR by the lead. Workers do the changes.
- It asks you before a worker starts.
- A worker cannot push to `main`, force a push, merge a PR, or start an agent.

The hook prevents mistakes. It is not a security boundary. It needs `python3`. Without `python3`, the installer does not install it. Open Claude Code sessions can get the hook immediately.

To remove the hook:

1. In `~/.claude/settings.json`, delete the `PreToolUse` entry whose command contains `guard.py`.
2. Delete `~/.claude/hooks/guard.py`.

Obey this sequence. An entry without the script blocks the tools.

The files of version 1 are available at the [`v1` tag](https://github.com/inadarei/claude-code-setup/tree/v1).
