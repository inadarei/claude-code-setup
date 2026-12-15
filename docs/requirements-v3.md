# Requirements for version 3

**Status:** Proposal for review. The document `requirements.md` describes the released version 2.

## Purpose

Version 2 uses strong text in `AGENTS.md` to control agents. Agents can ignore text. Version 3 uses hooks, sandboxes, and a script to enforce the rules that a program can check. `AGENTS.md` keeps all other guidance.

Version 3 prevents mistakes by an agent. It is not a security boundary against a malicious agent.

## Terms

- **Lead:** the agent session that talks with the owner.
- **Worker:** a separate agent process that does the work in one approved plan.
- **Tool:** Claude Code, Codex, or Antigravity.

## Lead

| ID | Requirement |
|---|---|
| L1 | Each session is a lead, unless it is started as a worker. |
| L2 | The lead can create and edit Markdown files (`*.md`) in the repository, but not `AGENTS.md` or `CLAUDE.md`, and files in `docs/` and `tmp/`, without a prompt (see D17). In Codex, a Markdown file outside `docs/` and `tmp/`, other than `README.md`, needs an approval. The tool refuses each other write. |
| L3 | L2 applies to the edit tools and to shell commands. |
| L4 | The lead can read files, run diagnostics, do research, and use the web without a prompt. A prompt for a read operation is a defect. |
| L5 | The lead can start a worker only with `delegate`. |
| L6 | The limits of the lead refuse the action. The reason tells the lead to give the work to a worker. Only the start of a worker, and a command that the tool cannot check, ask the owner. |
| L7 | The lead can commit and push documentation, and only documentation, to `main` with one command and without a prompt. |

## Approval

| ID | Requirement |
|---|---|
| A1 | The tool asks the owner before each worker starts. |
| A2 | The prompt shows the plan name, the model, the branch, and the permission mode. |
| A3 | The worker gets exactly the plan that the owner approved. If the plan file changes, a new approval is necessary. |
| A4 | If a check fails or cannot run, the worker does not start. |

## Worker

| ID | Requirement |
|---|---|
| W1 | A worker has its own branch and its own worktree in `.claude/worktrees/`. |
| W2 | A worker runs in the automatic permission mode of its tool. The plan can request the bypass mode, and the prompt then shows a warning. |
| W3 | A worker cannot push to `main`, force a push, merge a PR, or start an agent. |
| W4 | A blocked action does not stop a worker without a message. The worker continues or reports the problem. |
| W5 | A worker opens a PR. If the repository has no GitHub remote, the worker keeps its work on the branch. |
| W6 | A worker uses the same tool as its lead. |
| W7 | Only the owner merges a PR. |

## Herdr

| ID | Requirement |
|---|---|
| H1 | All requirements apply with and without Herdr. |
| H2 | The lead uses the same commands in the two cases. |
| H3 | With Herdr, the owner can see, attach to, and steer the worker. |
| H4 | Without Herdr, the worker runs in the background. The owner can read its log and stop it. The owner cannot steer it. |

## Installation

| ID | Requirement |
|---|---|
| I1 | The installation keeps the existing settings and hooks of the user. |
| I2 | The user can remove version 3 fully. |
| I3 | The installer tells the user if a manual step is necessary, for example to trust hooks in Codex. |
| I4 | If a tool cannot enforce a requirement, the documentation says so. |
| I5 | For Claude Code, the installer installs the hook script and adds its entry to `~/.claude/settings.json` (see D19). It never replaces the settings file. It keeps all other settings. If the settings file exists, it lists the missing entries in plain words, asks, and makes a backup first (see D21). It replaces the hook script with no question and no backup (see D20). It adds the entry only if the script is there. |
| I6 | For Codex, the installer changes only the necessary keys in `config.toml`. It lists each added, changed, moved, or removed setting in plain words (see D21). It asks, makes a backup, and checks the result before the rename. It never changes `rules/default.rules`. It replaces its own hook script and its own rules file with no question and no backup (see D20). |
| I7 | For Claude Code, the installer adds rules that stop the lead and the workers from reading the usual secret files (see D22). It keeps all rules of the user. `.env.example` stays readable. |

## Decisions

All decisions have the date 2026-12-14.

- **D4:** The lead can edit documentation. Workers do all other work (see D7).
- **D5:** The approval uses the native prompt of each tool. In Claude Code, "Yes" is the selected answer when the prompt opens. The owner accepts this.
- **D6:** Version 3 supports Claude Code, Codex, and Antigravity. Grok gets `AGENTS.md` only, without enforcement.
- **D7:** The tool refuses a code change by the lead. It does not ask. The lead never writes code: a worker makes each change. Unlocked sessions are not necessary.
- **D8:** Text is removed from `AGENTS.md` only if a program enforces the same rule. See `agents-md-v3.md`.
- **D9:** Version 3 code and the new `AGENTS.md` stay off `main` until version 3 is complete, because the installer downloads from `main`. Version 3 documentation goes directly to `main`.
- **D10:** Plan files are in `.delegate/plans/`, which Git ignores. The folder `docs/` stays free of intermediate work.
- **D11:** Documentation does not use branches, worktrees, or PRs. The lead runs `delegate docs "<message>"`. The command commits `README.md` and `docs/` to `main` and pushes. It does not ask for confirmation.
- **D12:** The installer sets the lead rules in the main configuration of Claude Code and of Codex. A usual session of each tool is thus a lead.
- **D13:** The lead can push without a prompt, also to `main`.
- **D14:** Version 3 also gives the lead and worker rules to Codex. It uses the settings of Codex, and a hook only for the limits of a worker. See ADR-25.
- **D22 (2026-12-15):** Agents do not read secrets by accident. The installer adds "never read" rules for the usual secret files to Claude Code, on by default. Codex gets no such rules, because they stop `git push` and `hc` there. See ADR-30.
- **D21 (2026-12-15):** Before the question about a settings file, the installer shows a short summary in plain words, not a diff. The summary comes from the real change. If there is nothing to do, the installer prints "Everything is up to date." See ADR-29.
- **D20 (2026-12-15):** The installer replaces files that are fully ours (`guard.py` and `claude-code-setup.rules`) with no question and no backup. It asks before it replaces a file of the user, but not if the file is already identical. It merges settings, and it shows the change before the question (D21 replaces the diff). See ADR-28.
- **D19 (2026-12-15):** The installer adds only our entries to `~/.claude/settings.json`. It never replaces the file, and it keeps all entries of the user. This replaces D18. See ADR-27.
- **D18 (2026-12-15, replaced by D19):** No program of this project creates or changes `~/.claude/settings.json`. All our user settings for Claude Code go to `~/.claude/settings.local.json`. This replaces the destination in D15. See ADR-26.
- **D15:** The installer puts the user settings of Claude Code in `~/.claude/settings.json`, not in `~/.claude/settings.local.json`. It adds the `ask` rules for `sudo` and `brew` and the agent teams variable. It does not add the rule for `rm` or the bypass mode. See ADR-24.
- **D16 (2026-12-15):** `AGENTS.md` has the sections "Engineering standards" and "Honest reports" for the lead and the workers. The [Trail of Bits configuration](https://github.com/trailofbits/claude-code-config) gave the idea. Their repository has no license, so we did not copy the text. "Honest reports" is a close paraphrase of one paragraph in their `CLAUDE.md` template. The owner compared it with a more general version and kept it, because specific rules operate better.
- **D17 (2026-12-15):** The lead can create and edit each Markdown file (`*.md`) in the repository, but not a file with the name `AGENTS.md` or `CLAUDE.md`. It can also change each file in the `tmp/` folder of the repository. This changes D4 and L2. Git ignores `tmp/`. The lead cannot delete or move a Markdown file outside `docs/` and the temporary folders.
