# Architecture

This document says how the setup operates and why. [`requirements.md`](requirements.md) says what it does.

## Parts

| File | Function |
|---|---|
| `AGENTS.md` | The only source of the agent instructions. The installer copies it for each tool. |
| `hooks/guard.py` | The guard hook. It gets one tool call and answers "allow", "ask", or "deny", or gives no answer. |
| `codex/worker.config.toml` | The Codex settings of a worker. |
| `codex/claude-code-setup.rules` | The Codex command rules: which commands are allowed, need a prompt, or are forbidden. |
| `installer.sh` | One POSIX `sh` script. It downloads the files from `main` and installs them. It contains a Python program that changes the settings files. |
| `tests/` | The tests of the installer and the hook. `make test` runs them. |

## Sequence

1. The owner and the lead agree on a plan.
2. The lead starts a worker. With Herdr, it uses `hc run`. Without Herdr, it uses a built-in sub-agent in Claude Code, or `codex exec` in Codex.
3. The tool asks the owner.
4. The worker does the work in its own worktree, runs the tests, opens a PR, and reports.
5. The lead reviews the PR. The owner merges it.

## Enforcement

| Function | Claude Code | Codex |
|---|---|---|
| Changes by the lead | `guard.py` refuses | Sandbox profile `lead`. A write outside it needs an approval. |
| Start of a worker | `guard.py` asks | Command rule with `prompt` |
| Limits of a worker | `guard.py` refuses | `guard.py` refuses, and the sandbox profile `worker` limits the writes |
| Secrets | `permissions.deny` rules | None (ADR-30) |
| Failure of the hook | The tool call is blocked (`onFailure: "block"`) | The tool call continues |

## Decisions

Numbers that are missing here are in "Replaced decisions".

### ADR-3: The installer reads answers from the terminal

- **Context:** With `curl | sh`, the standard input contains the script.
- **Decision:** Read answers from `/dev/tty`. If it is not available, skip each file that needs a question.

### ADR-5: The Antigravity destination is `~/.gemini/config/AGENTS.md`

- **Context:** Antigravity reads global instructions from more than one location.
- **Decision:** Use this file. Make the `config` folder if `~/.gemini` exists and `config` does not.

### ADR-6: All installer code is in functions

- **Context:** With `curl | sh`, the shell can start to run a script before the download is complete.
- **Decision:** Put all code in functions. Call `main` on the last line.

### ADR-7: The installer keeps links and permissions

- **Context:** A simple move operation replaces a symbolic link with a regular file and changes the permissions.
- **Decision:** Write to the target of the link and keep the permissions. Put the backup adjacent to the file, with the name `<file>.backup.<timestamp>`.

### ADR-8: The download location can change

- **Decision:** The environment variable `INSTALLER_REPO_RAW` replaces the base URL of the source files.
- **Result:** The tests use a `file://` URL and no network. The owner can install from the branch of a PR and test it before the merge.

### ADR-22: One small hook enforces the rules in Claude Code

- **Date:** 2026-12-14
- **Context:** The first design had a command `delegate`, a policy, and sandboxes. The owner wanted a small solution.
- **Decision:** One script, `hooks/guard.py`, examines the edit tools, the shell commands, and the start of agents.
- **Role:** A worker has `AGENT_ROLE=worker`, or it is a built-in sub-agent. Each other session is a lead. If the mark is missing, the session thus has more limits, not fewer.
- **Lead:** The hook refuses a code change. It asks before the start of a worker, and for a command that it cannot read.
- **Worker:** The hook never asks, because a worker must not wait for the owner.
- **File names:** The hook refuses `AGENTS.md` and `CLAUDE.md` in each letter case and through a link, but not in `docs/` or the temporary folders.
- **Limits:** There is no sandbox. The hook finds the usual shell commands that change files, but not all of them. If the hook prints nothing or text that is not JSON, Claude Code continues.

### ADR-25: Codex uses its own settings, and the hook only for workers

- **Date:** 2026-12-14. Checked with Codex 0.177.3.
- **Context:** Codex hooks cannot ask. Codex has sandbox profiles, and command rules that ask.
- **Lead:** The profile `lead` can read all files. It can write in `docs/`, `tmp/`, `README.md`, the temporary folders, the package caches, and the writable folders that the user already had. It cannot permit `*.md`, because Codex accepts such a pattern only with `deny`.
- **Approval:** The installer sets `approvals_reviewer = "user"`. With `auto_review`, an AI answers the approval requests, and the owner gets no prompt.
- **Worker:** The option `-p worker` loads `worker.config.toml`. It sets the profile `worker` and `approval_policy = "never"`. The worker can write in `.git`, `.claude`, the temporary folders, and the package caches. It can thus also write in the worktrees of other workers.
- **Start command:** It has `--no-daemon`. Without it, a shared Codex server can run the session, and the hook possibly does not get `AGENT_ROLE`. A built-in Codex sub-agent has the limits of the lead, so it cannot write code.
- **Command rules:** An `allow` rule runs the command outside the sandbox. `git push` and `hc` need this. Codex reads a command with a variable or a redirect as one text. Our rules do not agree with it, and it stays in the sandbox.
- **Old sandbox settings:** `sandbox_mode` makes Codex ignore `default_permissions`. Thus the installer moves the writable folders into the profile `lead`, and removes `sandbox_mode` and `[sandbox_workspace_write]`.
- **Installer:** It changes `config.toml` first. If this is not possible, or if the answer is "no", it installs only `AGENTS.md`. Thus there is no incomplete Codex part. Before it writes, `codex features list` must accept the new file in a temporary folder. This uses no model.
- **Limits:**
  - The hook does not run until the owner trusts it with `/hooks`. If it fails, Codex continues.
  - The owner can select "don't ask again" in a prompt. This makes a permanent rule.
  - A wide `allow` rule of the user, for example for `python3`, can defeat our rules. The installer prints a warning if it finds one.

### ADR-27: Our Claude Code settings go to `~/.claude/settings.json`

- **Date:** 2026-12-15
- **Context:** We first used `~/.claude/settings.local.json`. A test with Claude Code 2.1.347 shows that Claude Code reads that file only in a session that starts in the home folder. In a project folder, the hook is then off, and there is no message. The owner confirmed this.
- **Decision:** The installer adds our entries to `settings.json`. It never replaces the file, and it does not change or remove an entry of the user. It adds the hook entry only if `guard.py` is installed and is valid Python, because an entry without the script blocks the tools.
- **Limit:** The installer writes the JSON with an indent of two spaces. If the file has a different format, the layout changes, but not the values.

### ADR-28: The owner of a file decides how the installer writes it

- **Date:** 2026-12-15
- **Our files** (`guard.py` and `claude-code-setup.rules`): replace with no question and no backup. Changes by the user are lost.
- **Files of the user** (`CLAUDE.md`, `AGENTS.md`, and `worker.config.toml`): ask, make a backup, and replace.
- **Settings** (`settings.json` and `config.toml`): show a summary, ask, make a backup, and merge.
- **Safe write:** For our files and the settings, write a temporary file in the same folder, then rename it. The file is thus never partly written. A `guard.py` that is not valid Python is a failed download.

### ADR-29: The installer shows a summary, not a diff

- **Date:** 2026-12-15
- **Context:** A raw diff before the question looks like an error.
- **Decision:** List the changes in plain words. The list comes from the real change. For `settings.json`, it names the missing entries. For `config.toml`, it names each added, changed, moved, or removed setting, with the old and the new value if they are short.
- **Result:** If we add an entry to the installer, we must also write its text.

### ADR-30: `deny` rules protect secrets in Claude Code, but not in Codex

- **Date:** 2026-12-15
- **Decision:** The installer adds `Read(...)` rules to `permissions.deny` in `~/.claude/settings.json`. The full list is in [`requirements.md`](requirements.md#secret-files-that-agents-cannot-read). They apply to the lead and the workers.
- **Syntax:** `Read(~/.ssh/**)` is for a folder in the home folder. `Read(//**/.env)` applies at each depth of the full file system. `Read(.env)` applies only below the folder where the session starts.
- **No pattern `.env.*`:** A `deny` rule always wins, so this pattern would also block `.env.example`.
- **Live check (2026-12-15):** In a Claude Code session, the Read tool read a test file `.env` before the installation, and was refused after it. The session did not start again between the two.
- **Codex:** One `deny` entry in the active profile stops Codex from running an `allow` command outside the sandbox. This comes from the source code of version 0.177.3, not from a live session. `git push` over SSH and `hc` fail in the sandbox, and a worker cannot ask. Thus Codex has no such entry.

## Replaced decisions

Do not use these solutions again without a new reason. The full text is in the Git history of `docs/`.

| ADR | Old decision | Why it is not in force |
|---|---|---|
| ADR-1 | Move the installer to the root of the repository | Done. No open decision. |
| ADR-2, ADR-26 | Put the settings in `~/.claude/settings.local.json` | Claude Code does not read it in project folders. See ADR-27. |
| ADR-4 | Replace files and never merge | Settings files are now merged. See ADR-28. |
| ADR-9 to ADR-13, ADR-16 to ADR-20 | A `delegate` command, a policy script, sandboxes, and plugins | Too large. ADR-22 replaces this design. The branch `v3` contains it, but only on the computer of the owner. |
| ADR-14 | Remove all global `ask` rules | Only the rules for `rm` and `git push` are removed. The rules for `sudo` and `brew` stay. |
| ADR-15, ADR-23, ADR-24 | Put the settings and the hook in `settings.json` | Correct, and now part of ADR-27. |
| ADR-21 | Change the main configuration of Codex | Correct, and now part of ADR-25. |
