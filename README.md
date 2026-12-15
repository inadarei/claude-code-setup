# Installation

```sh
curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh
```

# What This Is

A powerful and safe Claude Code setup (with support for AGY/Codex/etc as well) for experienced software engineers. 

<img width="1792" height="1008" alt="image" src="https://github.com/user-attachments/assets/9157522a-a585-4cee-b8e2-eb4297e5b605" />

## Key Principles / Why You Would Use It:

1. **Safety:** - Human is in charge, of all decisions, of the entire plan. AI has to ask questions, push back, and show you a concrete plan before anything changes
1. **Parallel work without chaos** - All code work happens in parallel, using sub-agents, exclusively in git worktrees. Lead agent only plans and researches.
1. **Context doesn't get lost.** Full documentation, always up to date. Documentation is updated as work progresses.
1. **Brevity in documentation is a virtue.**: "Save facts that change the next action rather than the whole conversation" 
1. **Separation of duties** The planner and the doer are separate. The main session stays focused on thinking and planning, and workers stay narrowly scoped to one task. That means less drift and fewer surprise edits.
1. **Token costs optimized**: Cheaper where it can be. Each worker gets a suggested model: Opus for hard work, Sonnet for routine
1. **Herdr integration**. Implementation with [Herdr](https://herdr.dev) is treated as first-class citizen
1. **Multi-model**. CLAUDE Code is the focus, but AGENTS.md and other coding harnesses are also reasonably supported


## Files Affected

The installer writes a file only if the configuration folder of the tool exists:

| Tool | Source | Destination |
|---|---|---|
| Claude Code | `AGENTS.md` | `~/.claude/CLAUDE.md` |
| Claude Code | `hooks/guard.py` | `~/.claude/hooks/guard.py` |
| Claude Code | The hook entry, `ask` rules for `sudo` and `brew`, and the agent teams variable | Added to `~/.claude/settings.local.json`. All other settings stay. |
| Codex | `AGENTS.md` | `~/.codex/AGENTS.md` (or `$CODEX_HOME/AGENTS.md`) |
| Codex | `codex/worker.config.toml` | `~/.codex/worker.config.toml` |
| Codex | `codex/claude-code-setup.rules` | `~/.codex/rules/claude-code-setup.rules` |
| Codex | `hooks/guard.py` | `~/.codex/hooks/guard.py` |
| Codex | The lead profile and the hook entry | Added to `~/.codex/config.toml`. All other settings stay. |
| Antigravity | `AGENTS.md` | `~/.gemini/config/AGENTS.md` |
| Grok | `AGENTS.md` | `~/.grok/AGENTS.md` |

If a file exists, the installer asks before it overwrites the file. The default answer is "no". If you answer "y", the installer makes a backup first.

The installer does not set a permission mode. The file [`.claude/settings.local.json`](.claude/settings.local.json) sets `bypassPermissions`, but only for work in this repository. Earlier versions copied it to `~/.claude/settings.local.json`. The installer adds its settings to that file and keeps all other settings in it, also a permission mode.

The installer never creates or changes `~/.claude/settings.json`. That file belongs to you.

## The guard hook

The hook keeps the lead agent (your usual session) away from the code:

- It refuses a code change and the merge of a PR by the lead. Workers do the changes. The lead can create and edit Markdown files (`*.md`) in the repository, but not `AGENTS.md` or `CLAUDE.md`. It can change files in `docs/`, `tmp/`, and the temporary folders.
- It asks you before a worker starts.
- A worker cannot push to `main`, force a push, merge a PR, or start an agent.

The hook prevents mistakes. It is not a security boundary. It needs `python3` and Claude Code 2.1.295 or later. Without `python3`, the installer does not install it. Open Claude Code sessions can get the hook immediately.

To remove the hook:

1. In `~/.claude/settings.local.json`, delete the `PreToolUse` entry whose command contains `guard.py`. If an earlier version added the same entry to `~/.claude/settings.json`, delete it there also.
2. Delete `~/.claude/hooks/guard.py`.

Obey this sequence. An entry without the script blocks the tools.

An earlier version added the hook entry, the two `ask` rules, and the variable `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS` to `~/.claude/settings.json`. The installer does not remove them. To keep the hook and remove only the old entry:

1. Run the installer, and make sure that `~/.claude/settings.local.json` contains the `guard.py` entry.
2. Make a copy of `~/.claude/settings.json`. Then delete the `PreToolUse` entry whose command contains `guard.py` from it. You can also delete the two `ask` rules and the variable.
3. Start a new session in a project folder, and make sure that the hook operates: `/hooks` must show the `guard.py` entry. If it does not, put the old entry back.

## Codex

Codex uses its sandbox and command rules. The installer shows the change to `config.toml` and asks first. If you answer "no", it installs only `AGENTS.md` for Codex.

The lead (your usual session):

- It can read all files. It can write only in `docs/`, `tmp/`, `README.md`, the temporary folders, the package caches, and the writable folders that you already had.
- For each other write, Codex must ask you. You can approve a code change. This is different from Claude Code, where the hook refuses it. Codex also asks for other Markdown files, because its profiles cannot permit `*.md`. The Claude Code hook permits them, but not `AGENTS.md` or `CLAUDE.md`.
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
