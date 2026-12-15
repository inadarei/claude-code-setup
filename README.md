# Installation

```sh
curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh
```

# What This Is

A powerful and safe Claude Code setup (with support for AGY/Codex/etc as well) for experienced software engineers. 

<img width="1792" height="1008" alt="image" src="https://github.com/user-attachments/assets/9157522a-a585-4cee-b8e2-eb4297e5b605" />

## Key Principles:

1. Human is in charge, of all decisions, of the entire plan. not AI
2. All code work happens in parallel, using sub-agents, exclusively in git worktrees. Lead agent only plans and researches
3. Active, structured, rapid brainstorming between human and lead AI agent. Code cannot change without human approval
4. Full documentation, always up to date. Documentation is updated as work progresses.
5. Documentation brevity is a virtue: "Save facts that change the next action rather than the whole conversation" 
9. Implementation with [Herdr](https://herdr.dev) is treated as first-class citizen
10. CLAUDE Code is the focus, but AGENTS.md and other coding harnesses are also reasonably supported

## Files Affected

The installer writes a file only if the configuration folder of the tool exists:

| Tool | Source | Destination |
|---|---|---|
| Claude Code | `AGENTS.md` | `~/.claude/CLAUDE.md` |
| Claude Code | `hooks/guard.py` | `~/.claude/hooks/guard.py` |
| Claude Code | The hook entry, `ask` rules for `sudo` and `brew`, and the agent teams variable | Added to `~/.claude/settings.json`. All other settings stay. |
| Codex | `AGENTS.md` | `~/.codex/AGENTS.md` (or `$CODEX_HOME/AGENTS.md`) |
| Codex | `codex/worker.config.toml` | `~/.codex/worker.config.toml` |
| Codex | `codex/claude-code-setup.rules` | `~/.codex/rules/claude-code-setup.rules` |
| Codex | `hooks/guard.py` | `~/.codex/hooks/guard.py` |
| Codex | The lead profile and the hook entry | Added to `~/.codex/config.toml`. All other settings stay. |
| Antigravity | `AGENTS.md` | `~/.gemini/config/AGENTS.md` |
| Grok | `AGENTS.md` | `~/.grok/AGENTS.md` |

If a file exists, the installer asks before it overwrites the file. The default answer is "no". If you answer "y", the installer makes a backup first.

The installer does not set a permission mode. The file [`.claude/settings.local.json`](.claude/settings.local.json) sets `bypassPermissions`, but only for work in this repository. Earlier versions copied it to `~/.claude/settings.local.json`. Claude Code reads that copy only in a session that starts in the home folder. The installer does not change it. You can delete it.

## The guard hook

The hook keeps the lead agent (your usual session) away from the code:

- It refuses a code change and the merge of a PR by the lead. Workers do the changes.
- It asks you before a worker starts.
- A worker cannot push to `main`, force a push, merge a PR, or start an agent.

The hook prevents mistakes. It is not a security boundary. It needs `python3` and Claude Code 2.1.295 or later. Without `python3`, the installer does not install it. Open Claude Code sessions can get the hook immediately.

To remove the hook:

1. In `~/.claude/settings.json`, delete the `PreToolUse` entry whose command contains `guard.py`.
2. Delete `~/.claude/hooks/guard.py`.

Obey this sequence. An entry without the script blocks the tools.

## Codex

Codex uses its sandbox and command rules. The installer shows the change to `config.toml` and asks first. If you answer "no", it installs only `AGENTS.md` for Codex.

The lead (your usual session):

- It can read all files. It can write only in `docs/`, `README.md`, the temporary folders, the package caches, and the writable folders that you already had.
- For each other write, Codex must ask you. You can approve a code change. This is different from Claude Code, where the hook refuses it.
- Codex asks you before it starts a worker or an agent. The rules refuse `gh pr merge` and `hc exec`, `hc keys`, and `hc put`.

A worker starts with `-p worker` and `AGENT_ROLE=worker` (see `AGENTS.md`). It never asks. It can write only in `.git`, `.claude` (which contains its worktree), the temporary folders, and the package caches. The hook refuses the same actions as for a worker in Claude Code.

**Manual step:** Codex does not run a new hook until you trust it. Start `codex`, enter `/hooks`, and trust the `guard.py` hook. Do this again if the hook entry changes.

Two limits:

- In some prompts, Codex has the option "don't ask again". This option writes a permanent rule to `~/.codex/rules/default.rules`. Do not select it for general commands such as `python3`.
- If the hook fails or is not trusted, Codex continues without it. Use branch protection on GitHub for strong protection of `main`.

To remove the Codex part:

1. In `~/.codex/config.toml`, delete the `hooks.PreToolUse` entry with `guard.py`, `default_permissions = "lead"`, and all `permissions.lead` tables. To get your old sandbox settings, copy them from the backup `config.toml.backup.<date>`.
2. Delete `~/.codex/worker.config.toml`, `~/.codex/rules/claude-code-setup.rules`, and `~/.codex/hooks/guard.py`.

The files of version 1 are available at the [`v1` tag](https://github.com/inadarei/claude-code-setup/tree/v1).
