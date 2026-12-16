# Architecture

This document says how the setup operates and why. [`requirements.md`](requirements.md) says what it does.

## Parts

| File | Function |
|---|---|
| `AGENTS.md` | The only source of the agent instructions. The installer copies it for each tool. |
| `hooks/guard.py` | The guard hook. It gets one tool call and answers "allow", "ask", or "deny", or gives no answer. |
| `hooks/update_check.py` | The update check. It runs when a Claude Code or Pi session starts. |
| `VERSION` | The version of the setup. |
| `scripts/release.sh` | Makes a release. `make release` starts it. |
| `codex/worker.config.toml` | The Codex settings of a worker. |
| `codex/claude-code-setup.rules` | The Codex command rules: which commands are allowed, need a prompt, or are forbidden. |
| `pi/claude-code-setup.ts` | The Pi extension. It sends each tool call to `guard.py` and obeys the answer. It also starts the update check. |
| `installer.sh` | One POSIX `sh` script. It downloads the files from `main` and installs them. It contains a Python program that changes the settings files. |
| `tests/` | The tests of the installer, the hooks, and the release script. `make test` runs them. |

## Sequence

1. The owner and the lead agree on a plan.
2. The lead starts a worker. With Herdr, it uses `hc run`. Without Herdr, it uses a built-in sub-agent in Claude Code, `codex exec` in Codex, or `pi -p` in Pi.
3. The tool asks the owner.
4. The worker does the work in its own worktree, runs the tests, opens a PR, and reports.
5. The lead reviews the PR. The owner merges it.

## Enforcement

In Pi, `guard.py` does all of these functions, and a failure blocks the tool call (ADR-34).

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
- **Our files** (`guard.py`, `update_check.py`, `claude-code-setup.rules`, `claude-code-setup.ts`, and the saved version): replace with no question and no backup. Changes by the user are lost.
- **Files of the user** (`CLAUDE.md`, `AGENTS.md`, and `worker.config.toml`): ask, make a backup, and replace.
- **Settings** (`settings.json` and `config.toml`): show a summary, ask, make a backup, and merge.
- **Safe write:** For our files and the settings, write a temporary file in the same folder, then rename it. The file is thus never partly written. A hook script that is not valid Python is a failed download.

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

### ADR-31: A `SessionStart` hook tells the user about a new version

- **Date:** 2026-12-15
- **Context:** The user installs a copy of the files, and gets no message when we change them.
- **Decision:** `hooks/update_check.py` reads `VERSION` from `main` and compares it with the installed version. It uses only the standard library of `python3`. The requirements are in [`requirements.md`](requirements.md#update-check).
- **Output:** The JSON field `systemMessage`. The Claude Code documentation says that the user sees it. Plain text from a `SessionStart` hook goes only to the model. The hook is synchronous, because Claude Code does not show the `systemMessage` of an asynchronous hook to the user.
- **When:** The matcher is `startup|resume`. Thus the line does not appear again after `/clear` or a compaction.
- **Version numbers:** The format is `<number>.<number>`. The script compares the numbers, so 1.10 is newer than 1.9. It ignores each other text, and never prints it.
- **When we raise `VERSION`:** Only for a change that users must know about, not for each merge.
- **Files:** The folder `~/.claude/claude-code-setup/` contains `version` (from the installer) and `update-check.json` (from the hook: the newest known version, and the time of the next permitted request).
- **Request limit:** The script saves the next time (one hour later) before it sends the request. After a good answer, it changes this to 3 hours. The first build used 24 hours. The script ignores a saved time that is more than 3 hours in the future. Thus an offline user does not wait in each session. If the script cannot write the file, it sends no request.
- **Time limit:** The request runs in a thread, and the script waits 2 seconds for it. The timeout of `urllib` alone is not sufficient, because it does not include the name lookup and applies to each read operation.
- **Old notice:** The script always compares the saved result with the installed version. After an update, the two are equal and there is no line. If the installer saves a different version, it also deletes the saved result. This is necessary when the new number is lower: computers that tested the first build have 3.0 as the installed version and as the saved result, and the first official version is 1.0.
- **False version:** The installer saves the version as the last step for Claude Code, and only if no step before it failed. A failure in the Codex part has no effect on this, because it can be permanent and the line would then never stop.
- **Hook entry:** The installer adds it only if the script is installed. It has no `onFailure: "block"`, because a failure must not stop a session.
- **Test location:** The script also uses `INSTALLER_REPO_RAW` (ADR-8).
- **Limit:** If `python3` does not find the TLS certificates of the system, each request fails and there is no line.
- **Pi:** The extension starts the same script with one argument: the folder that contains `version` and `update-check.json`. Without an argument, the script uses the folder of Claude Code. See ADR-34.
- **Codex:** Not included. Codex 0.177.3 has a `SessionStart` hook and shows its `systemMessage` as a warning (from the documentation and the source code, not from a live session). The owner of the computer must trust each new hook with `/hooks`.

### ADR-32: `make release` makes a release

- **Date:** 2026-12-15
- **Context:** A release has a new `VERSION`, a commit, a tag, a push, and a GitHub release. If one of them is forgotten or incorrect, all users get an incorrect notice or no notice.
- **Decision:** `scripts/release.sh` does all steps in one sequence: checks, `make lint` and `make test`, the question, the commit and the tag, the push, and the GitHub release. The requirements are in [`requirements.md`](requirements.md#releases).
- **Version from the command line:** The Makefile gives `VERSION` to the script only if its origin is the `make` command line.
- **First version:** The first official version is 1.0. The earlier tags `v1` and `v2` are prototypes, not releases. On GitHub, they have the new names `prototype-1` and `prototype-2`, but a local clone can keep the old ones. If `v2` counted as 2.0, version 1.0 would not be possible.
- **Last release:** The highest tag with the format `v<number>.<number>`. The script ignores all other tags, also `v1`, `v2`, and `prototype-*`. It uses full names such as `refs/tags/v1.0`, so Git does not confuse `v1.0` with `v1`. The fetch gets the tags of `origin`, so the check of the local tags includes them.
- **First release:** There is no last release, so the list of changes would be the full history. The script shows only the number of commits. The GitHub release has the fixed note "First official release.", because without a start tag, GitHub selects the start of the generated notes itself.
- **Question:** The script reads the answer from `/dev/tty`. A tool call of an agent usually has no terminal, and then the script stops.
- **Second check:** After the answer, the script examines the repository again, because the tests and the question take time.
- **Push:** `git push --atomic` sends `main` and the tag together, or nothing.
- **Undo:** If a step from the commit to the push fails or is interrupted, the script deletes the new tag, moves `main` back, and restores `VERSION`. It does this only if its own commit is the last one. It does not use `git reset --hard`.
- **Lost answer:** If the push reports an error, the script first asks `origin` for the tag. If it is there, the push was successful.
- **After the push:** There is no undo, because users can already have the new version.
- **Tests:** They copy the script to temporary repositories with a local `origin` and a false `gh`. The script always uses the repository that contains it, so the tests cannot make a release of this repository.

### ADR-34: In Pi, a small extension gives each tool call to `guard.py`

- **Date:** 2026-12-15. Checked with Pi 1.10.0.
- **Context:** Pi has no sandbox, no approval for each tool call, and no built-in sub-agents. An extension can block a tool call and can ask the user.
- **Decision:** `pi/claude-code-setup.ts` contains no rules. For each event `tool_call`, it starts `guard.py pi` and obeys the answer "allow", "ask", or "deny". `guard.py` changes the names of the Pi tools and uses the same functions as for Claude Code.
- **Each call gets an answer:** With the argument `pi`, `guard.py` prints "allow" and not an empty text. Thus the extension can find a guard that does not operate. If `python3` or `guard.py` is missing, fails, prints different text, or needs more than 10 seconds, the extension blocks the call and gives the reason.
- **Damaged extension:** Pi does not start, and shows the error.
- **Question:** The extension uses `ctx.ui.confirm`. "Yes" is the selected answer when the question opens, as in Claude Code. If `ctx.hasUI` is false (print mode and JSON mode), it blocks the call.
- **Tools:** `bash`, `read`, `edit`, `write`, `grep`, `find`, and `ls` are examined. The calls from a `codemode` script and the MCP tools also reach `tool_call`. The guard permits a tool that it does not know, because the hook in Claude Code also does not examine such tools.
- **Secrets:** Pi has no `deny` rules, so `guard.py` contains the list `SECRETS`. The installer needs the same list for Claude Code. A test compares the two lists. The guard compares the path, and the path after all links, without the letter case. It changes a path in the same way as Pi: Pi removes an `@` at the start. The guard refuses a `file://` path.
- **Tool `grep`:** It also reads hidden files. For a search in a folder, the guard adds a glob that excludes the `.env` files. Pi accepts only one glob. Thus, if the model gives a glob that can match a `.env` file, the guard refuses the call.
- **Location:** `guard.py` is in `claude-code-setup/` in the agent folder. Pi shows a warning if there is a folder `hooks/`.
- **Agent folder:** `~/.pi/agent`, or `$PI_CODING_AGENT_DIR`. The extension uses the same folder to find `guard.py`. The option `--agent-dir` sets this variable. The extension does not use its own location, because that is incorrect if the file is a symbolic link.
- **`pi` as an agent:** The guard asks a lead of each tool before it starts `pi`, and refuses it for a worker. Help, the version, the list of models, and the commands for packages and MCP servers start no agent. `pi auth` can print a credential, so it has no exception. In Codex, our command rule asks for each `pi` command, as for `codex` and `claude`.
- **Update check:** On `session_start` with the reason `startup` or `resume`, the extension starts `update_check.py` (ADR-31) and shows its `systemMessage` with `ctx.ui.notify`. The handler does not wait for the script, so the start of Pi has no delay. Each error is ignored, also the error that Pi gives if the session is replaced before the answer. This is the opposite of the guard, because a failed check must not stop work.
- **Saved version:** It is in `claude-code-setup/` in the agent folder. A user can have only Pi, and a failure in the Claude Code part must not change the version of the Pi part. The installer thus compares the list of failures before and after the Pi part.
- **Limits:** See [`requirements.md`](requirements.md#limits-in-pi).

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
