# Architecture

This document says how the setup operates and why. [`requirements.md`](requirements.md) says what it does.

## Parts

| File | Function |
|---|---|
| `AGENTS.md` | The only source of the agent instructions. The installer copies it for each tool. |
| `hooks/guard.py` | The guard hook. It gets one tool call and answers "allow", "ask", or "deny", or gives no answer. |
| `hooks/guard.sh` | The launcher of the guard, in a project (ADR-41) and in the home folder (ADR-43). Each tool starts it. It starts `guard.py`, and never blocks if the guard cannot run. |
| `hooks/update_check.py` | The update check. It runs when a Claude Code, Codex, Pi, or Antigravity session starts. One time a day, it also checks the Herdr machines in the background (ADR-43). |
| `hooks/workers.py` | The worker cleanup in Herdr (ADR-45). A hook of the lead in Claude Code starts it in the background. |
| `VERSION` | The version of the setup. |
| `scripts/release.sh` | Makes a release. `make release` starts it. |
| `codex/worker.config.toml` | The Codex settings of a worker. |
| `codex/claude-code-setup.rules` | The Codex command rules: which commands are allowed, need a prompt, or are forbidden. |
| `pi/inadarei-claude-code-setup.ts` | The Pi extension. It sends each tool call to `guard.py` and obeys the answer. It also starts the update check. |
| `installer.sh` | One POSIX `sh` script. It downloads the files from `main` and installs them. It contains a Python program that changes the settings files. With `--uninstall`, it removes them again. |
| `tests/` | The tests of the installer, the hooks, and the release script. `tests/run.py` (`make test`) runs them in parallel, away from the real files ([`testing.md`](testing.md)). |

## Sequence

1. The owner and the lead agree on a plan.
2. The lead starts a worker. With Herdr, it uses `hc run`. Without Herdr, it uses a built-in sub-agent in Claude Code and Antigravity, `codex exec` in Codex, or `pi -p` in Pi.
3. The tool asks the owner.
4. The worker does the work in its own worktree, runs the tests, opens a PR, and reports.
5. The lead reviews the PR. The owner merges it.
6. In Herdr, the worker cleanup removes the terminal of the worker after the merge (ADR-45).

## Enforcement

In Pi, `guard.py` does all of these functions.

In Antigravity, `guard.py agy` does the same functions as in Claude Code (ADR-44).

| Function | Claude Code | Codex |
|---|---|---|
| Changes by the lead | `guard.py` refuses | Sandbox profile `lead`. A write outside it needs an approval. |
| Start of a worker | `guard.py` asks | Command rule with `prompt` |
| Limits of a worker | `guard.py` refuses | `guard.py` refuses, and the sandbox profile `worker` limits the writes |
| `sudo` and `brew` | `guard.py` asks (ADR-33) | No rule. The sandbox limits the command. |
| Secrets | `permissions.deny` rules, and `guard.py` refuses shell commands (ADR-37) | `guard.py` refuses, for the lead and the workers (ADR-35) |
| Failure of the hook, also in Pi | The tool call continues, and the session starts with a warning (ADR-43) | The same |

## Decisions

Numbers that are missing here are in "Replaced decisions".

### ADR-3: The installer reads answers from the terminal

- **Context:** With `curl | sh`, the standard input contains the script.
- **Decision:** Read answers from `/dev/tty`. If it is not available, skip each file that needs a question.
- **Correct answers (2026-12-16):** One function, `confirm`, asks all questions. Only Enter is the default answer. It asks again until the answer is correct. If it cannot read a line, the answer is "no", so there is no endless loop.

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
- **Lead:** The hook refuses a code change. It asks before the start of a worker, and for a command that it cannot read. If such a command contains the name of a secret file, the hook refuses it (ADR-37).
- **Worker:** The hook does not ask, because a worker must not wait for the owner. The only exception is ADR-33.
- **Markdown:** The lead can write a Markdown file in a Git repository, or in the current folder of the session (L3). For the current folder, `decide()` keeps the folder of the event, not the folder after a `cd` in the command. `decide()` gives this folder to `lead_shell()`, `changes_code()`, and `is_free()` as an argument. Outside a Git repository, `docs/`, `tmp/`, and `README.md` of L2 are also in this folder. The hook compares the real paths with `~/.claude`, `~/.codex`, `~/.pi`, `~/.gemini`, and the folders in `$CLAUDE_CONFIG_DIR`, `$CODEX_HOME`, and `$PI_CODING_AGENT_DIR` if they are set. If the current folder is equal to, in, or above one of them, this permission does not apply.
- **File names:** The hook refuses `AGENTS.md` and `CLAUDE.md` in each letter case and through a link, but not in `docs/` or the temporary folders.
- **Limits:** There is no sandbox. The hook finds the usual shell commands that change files, but not all of them (see [`requirements.md`](requirements.md#limits-of-the-check-of-shell-commands)). If the hook prints nothing or text that is not JSON, Claude Code continues.

### ADR-25: Codex uses its own settings, and the hook only for workers and secrets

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
  - The hook does not run until the owner trusts it. If it fails, Codex continues (ADR-43).
  - The owner can select "don't ask again" in a prompt. This makes a permanent rule.
  - A wide `allow` rule of the user, for example for `python3`, can defeat our rules. The installer prints a warning if it finds one.

### ADR-27: Our Claude Code settings go to `~/.claude/settings.json`

- **Date:** 2026-12-15
- **Context:** We first used `~/.claude/settings.local.json`. A test with Claude Code 2.1.347 shows that Claude Code reads that file only in a session that starts in the home folder. In a project folder, the hook is then off, and there is no message. The owner confirmed this.
- **Decision:** The installer adds our entries to `settings.json`. It never replaces the file, and it does not change or remove an entry of the user. The two `ask` rules of ADR-33 and the old rule `Read(~/.ssh/**)` of ADR-46 are the only entries that it removes. It adds the hook entries only if `guard.py` and `guard.sh` are installed and are not damaged.
- **Limit:** The installer writes the JSON with an indent of two spaces. If the file has a different format, the layout changes, but not the values.

### ADR-28: The owner of a file decides how the installer writes it

- **Date:** 2026-12-15
- **Our files** (`guard.py`, `guard.sh`, `update_check.py`, `claude-code-setup.rules`, `inadarei-claude-code-setup.ts`, and the saved version): replace with no question and no backup. Changes by the user are lost.
- **Codex settings of a worker** (`worker.config.toml`): ask, make a backup, and replace.
- **Instructions** (`CLAUDE.md` and `AGENTS.md`): change only our block (ADR-40).
- **Settings** (`settings.json` and `config.toml`): show a summary, ask, make a backup, and merge.
- **Safe write:** For our files and the settings, write a temporary file in the same folder, then rename it. The file is thus never partly written. A hook script that is not valid Python is a failed download.

### ADR-29: The installer shows a summary, not a diff

- **Date:** 2026-12-15
- **Context:** A raw diff before the question looks like an error.
- **Decision:** List the changes in plain words. The list comes from the real change. For `settings.json`, it names the missing entries, and the removed rules with the reason. For `config.toml`, it names each added, changed, moved, or removed setting, with the old and the new value if they are short.
- **Result:** If we add an entry to the installer, we must also write its text.

### ADR-30: `deny` rules protect secrets in Claude Code. Codex cannot use them

- **Date:** 2026-12-15
- **Decision:** The installer adds `Read(...)` rules to `permissions.deny` in `~/.claude/settings.json`. The full list is in [`requirements.md`](requirements.md#secret-files-that-agents-cannot-read). They apply to the lead and the workers.
- **Syntax:** `Read(~/.gnupg/**)` is for a folder in the home folder. For `~/.ssh`, see ADR-46. `Read(//**/.env)` applies at each depth of the full file system. `Read(.env)` applies only below the folder where the session starts.
- **No pattern `.env.*`:** A `deny` rule always wins, so this pattern would also block `.env.example`.
- **Live check (2026-12-15):** In a Claude Code session, the Read tool read a test file `.env` before the installation, and was refused after it. The session did not start again between the two.
- **Second layer:** Since ADR-37, the hook also refuses shell commands that read these files.
- **Codex:** One `deny` entry in the active profile stops Codex from running an `allow` command outside the sandbox. Live sessions with version 0.177.3 show this for the lead and the worker: with one `deny` entry, `git push` to a local repository and a command with the name `hc` fail with "Operation not permitted". Without the entry, they succeed. Thus Codex has no such entry. There, the hook protects the secrets (ADR-35).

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
- **Codex:** A `SessionStart` hook starts the same script with the folder of Codex as the argument. See ADR-35.
- **Note for the model:** Since ADR-42, an interactive session also gets a note for the model, one time a day.

### ADR-32: `make release` makes a release

- **Date:** 2026-12-15
- **Context:** A release has a new `VERSION`, a commit, a tag, a push, and a GitHub release. If one of them is forgotten or incorrect, all users get an incorrect notice or no notice.
- **Decision:** `scripts/release.sh` does all steps in one sequence: checks, `make lint`, the question, the commit and the tag, the push, and the GitHub release. The requirements are in [`requirements.md`](requirements.md#releases).
- **No tests:** `make release` runs only `make lint`. The owner runs the tests separately (2026-12-22).
- **Version from the command line:** The Makefile gives `VERSION` to the script only if its origin is the `make` command line.
- **First version:** The first official version is 1.0. The earlier tags `v1` and `v2` are prototypes, not releases. On GitHub, they have the new names `prototype-1` and `prototype-2`, but a local clone can keep the old ones. If `v2` counted as 2.0, version 1.0 would not be possible.
- **Last release:** The highest tag with the format `v<number>.<number>`. The script ignores all other tags, also `v1`, `v2`, and `prototype-*`. It uses full names such as `refs/tags/v1.0`, so Git does not confuse `v1.0` with `v1`. The fetch gets the tags of `origin`, so the check of the local tags includes them.
- **First release:** There is no last release, so the list of changes would be the full history. The script shows only the number of commits. The GitHub release has the fixed note "First official release.", because without a start tag, GitHub selects the start of the generated notes itself.
- **Question:** The script reads the answer from `/dev/tty`. A tool call of an agent usually has no terminal, and then the script stops.
- **Second check:** After the answer, the script examines the repository again, because `make lint` and the question take time.
- **Push:** `git push --atomic` sends `main` and the tag together, or nothing.
- **Undo:** If a step from the commit to the push fails or is interrupted, the script deletes the new tag, moves `main` back, and restores `VERSION`. It does this only if its own commit is the last one. It does not use `git reset --hard`.
- **Lost answer:** If the push reports an error, the script first asks `origin` for the tag. If it is there, the push was successful.
- **After the push:** There is no undo, because users can already have the new version.
- **Tests:** They copy the script to temporary repositories with a local `origin` and a false `gh`. The script always uses the repository that contains it, so the tests cannot make a release of this repository.

### ADR-33: The guard hook asks for `sudo` and `brew`

- **Date:** 2026-12-15
- **Context:** The rules `Bash(sudo *)` and `Bash(brew *)` in `permissions.ask` also opened a prompt when the words were only text in a command, for example in a heredoc. The owner saw false prompts, also from workers.
- **Decision:** `guard.py` already splits a command into its simple commands. It answers "ask" if one of them is `sudo` or `brew`. This applies to the lead and the workers. The installer does not add the two rules any more.
- **Starters:** The hook also looks behind `env`, `time`, `xargs`, and similar commands, and in `sh -c`, `eval`, `$(...)`, and `find -exec`.
- **After `sudo`:** The hook examines the inner command with all other checks. The options of `sudo` with a value, such as `-u root`, are thus known. A refusal is stronger than the question.
- **Not readable:** If the hook cannot read the command, it asks if the command contains one of the words. For a push or a merge by a worker, the refusal stays.
- **Rule of the user in `allow`:** The vendor documentation says that a hook can force a prompt. It does not clearly describe an `allow` rule together with the answer "ask". Thus the hook reads `permissions.allow` in `~/.claude/settings.json`. If it contains exactly `Bash(brew *)` or `Bash(brew:*)`, the hook does not ask for `brew`. The same applies to `sudo`. A wider rule, such as `Bash`, has no effect on the question.
- **Rule of the user in `deny` or `ask`:** Claude Code applies these rules after each answer of the hook. A `deny` rule thus always blocks the command.
- **Removal:** The installer removes exactly the two rules from `permissions.ask`, and only if the installed `guard.py` is equal to the downloaded one. An old `guard.py` does not ask, so the rules must stay with it. The entry of the hook is written in the same operation.
- **Pi:** `guard.py` uses the same function, so the lead and the workers get the same question (ADR-34). The hook also reads `~/.claude/settings.json` in Pi. If a user has only Pi, the file does not exist, and the hook always asks. This is the safe result, so it is not a problem. If the user also has Claude Code, an exact `allow` rule there is also in force in Pi: it is the decision of the same user about the same command. There is no separate setting for Pi.
- **Codex:** No change. Codex hooks cannot ask, and our command rules do not name `sudo` or `brew`. The commands run in the sandbox. A lead can request an approval to run them outside it, and a worker cannot.
- **Limits:** An unusual form of a command can pass without a question. Examples are a script file, a command for a different computer or a container, and a `$(...)` that contains a second `$(...)` in double quotes. If the hook is off, there is no question from us.

### ADR-34: In Pi, a small extension gives each tool call to `guard.py`

- **Date:** 2026-12-15. Checked with Pi 1.10.0.
- **Context:** Pi has no sandbox, no approval for each tool call, and no built-in sub-agents. An extension can block a tool call and can ask the user.
- **Decision:** `pi/inadarei-claude-code-setup.ts` contains no rules. For each event `tool_call`, it starts `guard.py pi` and obeys the answer "allow", "ask", or "deny". `guard.py` changes the names of the Pi tools and uses the same functions as for Claude Code.
- **Each call gets an answer:** With the argument `pi`, `guard.py` prints "allow" and not an empty text. Thus the extension can find a guard that does not operate. If the guard does not operate, the call continues and the session gets one warning. This part was different before ADR-43: the extension blocked the call.
- **Damaged extension:** Pi does not start, and shows the error.
- **Name:** Pi shows the file name of an extension to the user. The first name, `claude-code-setup.ts`, was too general. Since 2026-12-15, the name is `inadarei-claude-code-setup.ts`. The user does not see the folder `claude-code-setup/`, so it keeps its name.
- **Upgrade from the first name:** If the two files are there, Pi loads two extensions, and each tool call starts the guard two times. The installer thus removes the old file, but only after `guard.py` is good and the new file is equal to the download. After a failure, the old file stays, so Pi always has a guard. The old file is ours if its first line starts with `// Part of claude-code-setup.` All published versions have this line. A different file with the old name belongs to the user and stays.
- **Old name is a symbolic link:** If the target is our file, the installer removes only the link. The target can be in a dotfiles folder of the user, and it stays. If the two names lead to the same file, the installer removes nothing, because Pi loads such a file only one time and the new name can need the old one.
- **Question:** The extension uses `ctx.ui.confirm`. "Yes" is the selected answer when the question opens, as in Claude Code. If `ctx.hasUI` is false (print mode and JSON mode), it blocks the call. A worker gets a question only for `sudo` and `brew` (ADR-33). A worker that runs with `pi -p` thus cannot run these commands.
- **Tools:** `bash`, `read`, `edit`, `write`, `grep`, `find`, and `ls` are examined. The calls from a `codemode` script and the MCP tools also reach `tool_call`. The guard permits a tool that it does not know, because the hook in Claude Code also does not examine such tools.
- **Secrets:** Pi has no `deny` rules, so `guard.py` contains the list `SECRETS`. If the guard cannot read a command that contains the name of a secret file, it refuses the command (ADR-37). The installer needs the same list for Claude Code. A test compares the two lists. The guard compares the path, and the path after all links, without the letter case. It changes a path in the same way as Pi: Pi removes an `@` at the start. The guard refuses a `file://` path.
- **Tool `grep`:** It also reads hidden files. For a search in a folder, the guard adds a glob that excludes the `.env` files. Pi accepts only one glob. Thus, if the model gives a glob, the guard adds nothing and examines the glob (ADR-38).
- **Location:** `guard.py` is in `claude-code-setup/` in the agent folder. Pi shows a warning if there is a folder `hooks/`.
- **Agent folder:** `~/.pi/agent`, or `$PI_CODING_AGENT_DIR`. The extension uses the same folder to find `guard.py`. The option `--agent-dir` sets this variable. The extension does not use its own location, because that is incorrect if the file is a symbolic link.
- **`pi` as an agent:** The guard asks a lead of each tool before it starts `pi`, and refuses it for a worker. Help, the version, the list of models, and the commands for packages and MCP servers start no agent. `pi auth` can print a credential, so it has no exception. In Codex, our command rule asks for each `pi` command, as for `codex` and `claude`.
- **Update check:** On `session_start` with the reason `startup` or `resume`, the extension starts `update_check.py` (ADR-31) and shows its `systemMessage` with `ctx.ui.notify`. The handler does not wait for the script, so the start of Pi has no delay. If `PI_OFFLINE` is `1`, the extension does not start the script. Pi sets this value for `--offline`, and also for the values `true` and `yes`. Each error is ignored, also the error that Pi gives if the session is replaced before the answer. This is the opposite of the guard, because a failed check must not stop work.
- **Saved version:** It is in `claude-code-setup/` in the agent folder. A user can have only Pi, and a failure in the Claude Code part must not change the version of the Pi part. The installer thus compares the list of failures before and after the Pi part.
- **Limits:** See [`requirements.md`](requirements.md#limits-in-pi).

### ADR-35: In Codex, the hook also protects secrets and shows the update notice

- **Date:** 2026-12-15. All statements are from live sessions with Codex 0.177.3 and a false model, if there is no other note.
- **Context:** `deny` entries stop `git push` and `hc` (ADR-30). A refusal by a hook does not: allowed commands still run outside the sandbox.
- **Secrets:** `guard.py codex` refuses a call that reads or changes a secret file. It uses the same list and functions as for Pi. It examines shell commands, the file names in `apply_patch`, and the path in `view_image`. This applies to the lead, to the workers, and to sub-agents. For a command that needs an approval, the refusal comes first, and the owner gets no prompt.
- **Lead:** The hook gives the lead only this check. All other limits of the lead stay with the sandbox and the command rules.
- **Not readable:** Codex hooks cannot ask. If the hook cannot read a command, it refuses the command only if the text contains the name of a secret file.
- **The entry of the guard does not change:** Codex trusts the text and the position of an entry, not the content of the script. Thus an owner who already trusts the hook gets the protection with no manual step. ADR-43 changes the entry one time, and needs the trust again.
- **No `onFailure = "block"`:** Codex supports this field, but we do not use it. If the hook has a defect or needs more than 10 seconds, the tool call continues. *Replaced by ADR-43:* before, a missing `guard.py` blocked each tool call, because `python3` ended with the status 2.
- **Update notice:** The installer adds a second entry, for `SessionStart` with the matcher `startup|resume`. It starts `update_check.py` (ADR-31). The entry is the last one in the file, so it does not move an entry of the user.
- **When the line appears:** Codex runs a `SessionStart` hook with the first message of the user, not when the window opens. The line thus appears below the first message. The check can delay the first answer by a maximum of approximately 2 seconds. The owner accepts this.
- **Saved version:** It is in `claude-code-setup/` in the Codex folder. The installer compares the list of failures before and after the Codex part, as for Pi.
- **Trust:** At the next start, Codex shows "Hooks need review". The selection "Trust all and continue" is sufficient for all new entries. A worker that starts before this stops at the same question and does no work. If an entry of the user is put before our entry, our entry needs the trust again.
- **MCP tools:** The hook does not examine their arguments. Claude Code and Pi also do not do this.
- **`sudo` and `brew`:** There is no rule. A command rule with `prompt` asks the lead for the plain command, also with a full path or in a compound command. It does not find the command behind `env`, in `sh -c`, or in `$(...)`. For a worker, it is a refusal.
- **Limits:**
  - Text that the agent types into an open shell (`write_stdin`) does not reach the hook.
  - `codex exec` does not show a message if a hook is not trusted. It continues without the hook.
  - A script can still read the files, and a search of a project can show lines of a `.env` file (ADR-38).
- **Tests:** `make test` starts the real Codex, if it is installed, from `tests/test_codex.py`. The owner permitted this with these limits: a temporary `HOME` and `CODEX_HOME`, a false model on 127.0.0.1, no login, and a dead proxy for all other network access. The tests use `--no-daemon`, so that no Codex server continues after them.

### ADR-36: `--project` installs the setup into one Git repository

- **Date:** 2026-12-15. The facts about Claude Code, Codex, Antigravity, and Grok are from the vendor documentation of this date. The text says which facts are from live sessions.
- **Context:** A team wants the same instructions and the same guard for each person who clones the repository, without an installation in each home folder.
- **Decision:** `installer.sh --project` adds the files to the top folder of the Git repository. It never commits and never changes the home folder. Without the option, the installer operates as before.
- **All downloads first:** If one download fails or is damaged, the project installation changes nothing.
- **Files that lead out of the project:** If a destination is a symbolic link to a place outside the repository, the installer stops and changes nothing. If not, it could change the home folder.
- **`AGENTS.md`:** Our text is in one block between the lines `<!-- inadarei-claude-code-setup: start -->` and `<!-- inadarei-claude-code-setup: end -->`. The installer changes only this block. If the markers are not one correct pair, it changes nothing in the file and reports it.
- **`CLAUDE.md`:** Claude Code reads `AGENTS.md` only if there is no `CLAUDE.md`, `.claude/CLAUDE.md`, or `CLAUDE.local.md` in the folder or above it. If the project has one of the first two, the installer offers to add an import of `AGENTS.md`. For the other cases, it only shows a warning, because those files do not belong to the team.
- **Backups:** They are in `claude-code-setup-backups/` in the Git folder (`.git`). Git never commits this folder, so no rule about the state of the file is necessary.
- **Claude Code:** `.claude/settings.json` gets the guard hook and the `deny` rules. The command uses `${CLAUDE_PROJECT_DIR}`. Since ADR-41, the hooks start `guard.sh`. This is the folder where the session starts. Claude Code reads the project file only from this same folder. Thus a session that starts in a subfolder does not have the guard of the project.
- **Pi:** Since ADR-41, the extension starts `.claude-code-setup/guard.sh`. Before, the project had the extension and its own `guard.py` in `.pi/`. Pi reads `.pi/` only in the folder where it starts, and only after the user trusts the project. The installer writes `PROJECT = true` into the extension. Thus the extension knows its `guard.py` without its own location (ADR-34). This copy does not do the update check.
- **Codex, hook:** `.codex/hooks.json` contains the guard hook (since ADR-41, through `guard.sh`). The command finds the script from the top folder of the Git repository, as the vendor documentation recommends. Each user must trust the project and the hook. After an update of `guard.py`, no new trust is necessary.
- **Codex, command rules:** The project gets only our rules with `prompt` and `forbidden`. A rule with `allow` runs a command outside the sandbox. In the home folder, the profile `lead` limits what the agent can write. In a project without this profile, an agent could write a Git hook of the repository and then start it outside the sandbox with `git commit`.
- **Codex, no lead profile:** The values of a project have a higher priority than the file of `-p worker`. A project with `default_permissions = "lead"` would thus also limit each worker, and a worker could not write code. Codex also reads `worker.config.toml` only from the home folder. Thus a project cannot give the limits of the lead or the worker profile. We do not build a workaround. Without the installation in the home folder, `codex -p worker` starts with no error and uses the Codex settings of the user. With the default settings, the worker can write in the project and the hook limits it, but the sandbox stops `git commit`, and Codex asks for an approval. `codex exec` cannot ask, so there the commit fails (live session).
- **Antigravity:** Since ADR-44, `.agents/hooks.json` starts `guard.sh agy`.
- **Grok:** It reads `AGENTS.md` from the project. There is no enforcement.
- **Two copies of the guard:** A user can also have the installation in the home folder. Then the two guards examine each call, and the stricter answer wins. No copy switches the other one off, because one of them can be older.
  - *Claude Code:* It combines the answers of all hooks into one decision: "deny" is stronger than "ask", and "ask" is stronger than "allow". There is thus one question. This is from the documentation, not from a live session.
  - *Codex:* The hook never asks. Two refusals are one refusal (live session).
  - *Pi:* Each extension would ask. The two copies thus share a list of the calls that the owner approved, and the second copy does not ask again (live session). The second copy also accepts the glob that the first copy adds for `grep`.
  - A copy in the home folder from version 1.1 or earlier does not know this list. Until it is updated, Pi can ask two times and can refuse a `grep` search in a folder.
- **Instructions two times:** A user with both installations gets our text two times in each session. It has approximately 7,400 characters, thus approximately 1,900 more tokens (4 characters for each token). We accept this in this version.
- **No update notice:** The project does not have `update_check.py`. The team updates with the same command.
- **Alternatives:** One `guard.py` for all tools in the project would be possible. Three copies have no connection between the tools, so a team can delete the folder of a tool that it does not use. ADR-41 replaces this decision: there is now one copy.

### ADR-37: The guard follows the folder, examines `eval`, and knows more commands

- **Date:** 2026-12-15
- **Context:** A review found commands that the guard did not examine correctly, and harmless commands that it refused.
- **Input:** The guard reads bytes and decodes them as UTF-8. It replaces a bad byte. Before, a bad byte stopped the script without an answer. After such a failure, the call continues. *Replaced by ADR-43:* before, our entry for Claude Code (`onFailure: "block"`) and the Pi extension blocked it. The locale has no effect.
- **Scope of `cd`:** A `cd` in `(...)`, `$(...)`, backticks, a pipe, a background command, or `sh -c` applies only there. `split` marks the start and the end of each such part with the names `(` and `)`, and `steps` goes back to the earlier folder at the end. A `cd` in `{ ...; }` or `eval` applies also to later commands. The folder selects the destination of a file and the branch for the push check.
- **Last part of a pipe:** In `zsh`, a `cd` in the last part of a pipe applies to later commands. In `bash`, it does not. The guard uses the rule of `bash`.
- **`eval`:** `split` joins the arguments and examines them as a command. Thus all checks use the result, and there is no separate code for `sudo` and `brew`.
- **More commands that write:** `destinations` finds the files or folders that `curl`, `wget`, `tar`, `unzip`, `rsync`, `scp`, and `awk -i inplace` write. `is_free` examines them. If there is no destination, for example with `curl URL` or `tar tf`, the command passes. A small function reads the options, because `-sSLo file`, `-ofile`, and `-XPOST` need a list of the options that have a value.
- **Variable in a file name:** For these commands, if only the last part of the destination contains a variable that the guard does not know, the guard examines the folder before it. The reason: a lead often downloads pages into a temporary folder in a loop, with `curl -o $p.md`. A replay of 902 commands from earlier sessions as text showed this. For a redirect and the older commands, the guard continues to refuse an unknown variable.
- **Harmless commands:** `--help` and `--version` count only as the only argument. On macOS, `rm file --help` can delete `file`. `git clean` with `-n`, and `git apply` with `--check`, `--stat`, `--numstat`, or `--summary`, change nothing. With `--apply`, `git apply` changes files in each case, so the guard refuses it.
- **Secrets in Claude Code:** The guard uses the same check of shell commands as in Codex and Pi, for the lead and the workers. It is a second layer behind the `deny` rules (ADR-30). The effect: if the user deletes one `deny` rule, the file tools can read the file, but the guard still refuses shell commands such as `cat`.
- **Not readable:** If the guard cannot read a command that contains the name of a secret file, it refuses the command, in each tool and for each role.

### ADR-38: A recursive search is refused only in a secret folder

- **Date:** 2026-12-16
- **Context:** The guard refused some searches of a project because the project contained a `.env` file. Many projects have this file, so such refusals make the guard unusable.
- **Decision:** A recursive search is refused only if it starts in a secret folder such as `~/.ssh`, or inside it. A `.env` file is protected if a command names it, or has a glob for it, and by the `deny` rules of the host.
- **Home folder:** A search of `~` does not start in a secret folder, so it is permitted. The earlier check in Pi for folders that contain a secret folder is removed.
- **Search without a path:** `rg KEY` and `grep -r KEY` search the current folder, so the guard examines this folder. `rg` after a pipe reads the pipe and not the folder. `split` thus marks each command that gets its input from a pipe.
- **Glob in a search:** `aims_at_secret` examines the glob of the Pi tool, `-g`, `--glob`, and `--iglob` of `rg`, and `--include` of `grep`. A glob with `!` at the start only removes files, and `*`, `**`, and `**/*` are usual searches: all are permitted. A different glob that can match `.env`, `.env.local`, or `.env.production` is refused, for example `.e*` and `*.{env,ts}`. The letter case has no effect.
- **Glob for a secret folder:** A glob is also refused if it aims at a secret path of the home folder, and the search starts above this path. Example: `rg -g '.ssh/**' KEY ~`.
  - *Comparison:* The guard removes `*/` and `**/` from the start of the glob. Then it compares the glob with the secret path, part by part. The secret path is relative to the home folder or to the start of the search. Thus `gh/*` is refused in `~/.config`. Each part of the secret path must agree with a part of the glob, and a part with only `*` does not count.
  - *Project:* A project does not contain a secret path of the home folder. Thus `.npmrc`, `.docker/**`, and `.config/**` are permitted there.
  - *Symbolic links:* The guard uses the given and the real path of the home folder and of the start.
- **Limits:**
  - A permitted search can show lines of a secret file. The guard does not examine other search commands, such as `git grep`.
  - A glob that selects more than the secret path is permitted, as a search of `~` is: `.config/**`, `.docker/*`, and `Library/**` from `~`.
  - A glob that has only the last parts of a longer secret path is permitted from `~`: `config.json`, `**/*.json`, and `**/gh/**`. Such globs are usual in searches of code.
  - A glob for file names in a secret folder is permitted: `id_*` from `~`.

### ADR-39: `--uninstall` removes the setup in steps

- **Date:** 2026-12-16
- **Context:** The manual removal had many steps. In version 1.5 and earlier, a mistake in the sequence blocks all tools, because an entry without its script blocks each tool call.
- **Decision:** `installer.sh --uninstall` shows a summary of everything, asks one time, and then asks for each step. It is in `installer.sh`, because it uses the same code for settings, backups, links, and questions. It downloads nothing, with one exception in ADR-40.
- **One function for the summary and the work:** Each step is a shell function that finds its files and its changes. The summary and the work call the same functions. Thus the summary agrees with the work.
- **Dependent parts are one step:** The settings change is first and the scripts are second. In Pi, the extension is first. If one part of a step fails, the remaining parts of this step stay. A second run completes the step.
- **No backup is an input:** The owner decided this. A backup can be out of date, so the uninstaller never reads, compares, or restores one. It works only from the current files, and makes new backups. The consequence: the old sandbox settings of Codex do not come back. The summary names the settings that the user must set again.
- **Our files:** The uninstaller examines the first lines of a file. All versions since 1.0 have the same text there. A file with other text stays. For instructions, see ADR-40.
- **Our entries:** An entry is ours if its command starts the script that the step deletes. The comparison uses the full path, after it replaces `$HOME`, `${CLAUDE_PROJECT_DIR}`, and the Git command in our entries. If a different command possibly starts the script in a way that the uninstaller cannot read, the step fails and changes nothing. The same applies if `settings.local.json`, the `hooks.json` of Codex, or the `config.toml` of a project names the script, because the uninstaller does not change these files.
- **"Ask first" rules of version 1.0:** They are a separate step, and only if the installed `guard.py` is from version 1.0. With a later `guard.py`, such rules in the settings belong to the user.
- **Codex:** The program removes complete TOML statements and keeps all other text, as the installer does (ADR-25). Codex must accept the new file before it is written. `approval_policy`, `approvals_reviewer`, and `features.network_proxy` stay, because the uninstaller cannot know if the user had them before.
- **Codex, trust records:** Codex writes the trust of each hook into `config.toml` (`[hooks.state]`). These records belong to Codex, so they stay. If the user installs the same entry again at the same position, Codex can accept it without a question.
- **Codex, default sandbox:** Without our profile, Codex 0.177.3 uses `workspace-write` in a project for which the user made a trust decision (trusted or untrusted): the agent can write in the project and the temporary folders. Without such a decision, it uses `read-only`. A test with the real Codex and a false model shows this. The lead can thus change code after the removal, and the summary says it.
- **Renamed files and deleted instructions:** The uninstaller copies the file to a new backup, compares the two, and then deletes the file. For a symbolic link, it deletes only the link.
- **Alternative:** A restore of the newest backup is simple, but it loses all later changes of the user.

### ADR-40: Only our own text in an instructions file changes

- **Date:** 2026-12-16
- **Context:** The owner added text to `~/.claude/CLAUDE.md`. The uninstaller renamed the full file, so that text also stopped operating. An update replaced the full file. The question did not make this clear.
- **Decision:** In the five instructions files of the home folder, our text is in one block between the two marker comments of ADR-36. The same Python functions change the block in a project and in the home folder. This replaces the parts of ADR-28 and ADR-39 about instructions.
- **The original comes back:** The installer adds only empty lines between the text of the user and our block. If the original has no newline at the end, the block also has none. The uninstaller thus knows what to remove, and the file is equal to the original.
- **Text of the user in the block:** People and agents also add a line to one of our lists. Such a line must stay. The program thus compares the lines in the block with the lines that we installed. Each line that is not ours is a line of the user, also a line of ours that the user changed.
  - *Uninstallation:* These lines stay in the file.
  - *Update:* These lines move out of the block, directly before it. The next update then does not find them in the block.
  - *Our text is already the current one, and all its lines are there:* The installer changes nothing and does not ask, also if the block contains lines of the user. They operate there, and the next real update moves them.
  - *Our text is the current one, but a line of ours is missing or changed:* The installer asks to write our complete text again. After the answer "no", it asks again in the next run, as for all other files.
- **Codes of our lines:** The block has a comment line after the start marker. It asks the user to write outside the block, and contains a code of 4 characters for each of our lines that is not empty: the first 24 bits of its SHA-256 in Base64. Thus the block itself says which lines we installed.
  - *Reason:* This needs no network and no other file. It operates in the same way for a project and for all five tools, also for an installation from `main` between two releases. A version number does not do this, because `main` can have a different text with the same number.
  - *Cost:* Approximately 400 characters in each instructions file.
  - The start marker is the same as before. Thus version 1.3 also finds the block.
- **A block without codes:** It is from the project installation of 1.2 or 1.3, or from an installation without `python3`. The program then uses the old texts below, and also the current text.
- **Files without markers:** All files from version 1.3 and earlier have no markers, and all later ones have them. The list of old texts is thus complete and does not grow:
  - `prototype-1` installed its `.claude/CLAUDE.md`. Its `AGENTS.md` was never in a home folder.
  - `prototype-2` and `v1.0` installed `AGENTS.md`.
  - `v1.1`, `v1.2`, and `v1.3` have the same `AGENTS.md`, so the program downloads only the one of `v1.3`.
  - *Test of the Git history:* The test removes each unmarked `AGENTS.md` of the commits from `v1.0` to `v1.3` only, because later installations write a block with codes. An unmarked text of a later commit that is in no tag is the text of the user. A second test removes such a later text in a block with codes.
- **Detection:** The shell searches the file for one of two sentences that are in all old texts. Only then does it download the old texts, one time for all files. A file without markers and without these sentences has no text of ours.
- **Comparison:** The Python module `difflib` compares the codes of the lines with the codes in the block, or with each old text. The text with the most equal lines is the closest one. Only equal lines are ours. Empty lines are not compared. They stay between two lines of the user, and there is one between two separate parts.
  - A group of equal lines is ours only if one of its lines is there one time in our text. If not, a code fence of the user could look like ours.
  - All code fences are similar. If the text of the user contains a fence and is adjacent to a fence of ours, it is not clear which fence is ours. The same applies if only one half of a code block remains. The file then does not change, or the user accepts a new file (ADR-47).
- **Limit of two thirds:** It applies only without codes. We compared each text in the Git history with the four old texts. Since `v1.0`, each text is equal to a tag. From the first `AGENTS.md` (2026-12-11) to `v1.0`, 75% or more of the closest text is in the file, and at most 5 lines of ours stay. Earlier texts of `CLAUDE.md` with 41% or less are refused. A line that stays by mistake is safe. A line of the user that goes is not.
- **Address of the old texts:** The program replaces the last part of the download address with the tag: `.../claude-code-setup/main` becomes `.../claude-code-setup/v1.3`. Thus `INSTALLER_REPO_RAW` also operates for a branch, and the tests put the old texts in folders adjacent to their source. If the name of the branch contains `/`, the download fails and the file does not change.
- **The block is at the end:** After an update of a file without markers, the text of the user is before our block, also if it was in the middle of our text.
- **Exception to ADR-39:** This download is the only one of the uninstaller. No backup is an input here also.
- **Without `python3`:** The shell makes a new file with the block, without codes. It does not change a file that exists.
- **Alternatives:** Write only the version into the block, and download the text of this version: see "Codes of our lines". Put the old texts into the repository: simple, but the files stay there always, and they are already in the tags. Rename the full file with a better message: the text of the user still stops operating.

### ADR-41: In a project, one launcher starts the guard, and a guard that cannot run does not block

- **Date:** 2026-12-16
- **Context:** In a project, each teammate has a different computer. Before this decision, a guard that could not run blocked each tool call in Claude Code and Pi: no `python3`, the `python3` of a Mac without the developer tools (it only opens an installation window), a missing or damaged `guard.py`, or a merge conflict in it. The owner decided: blocking is the worst result. A guard that operates still refuses as before.
- **Decision:** The project has one folder `.claude-code-setup/` with `guard.sh` and the only copy of `guard.py`. The hooks of Claude Code and Codex, and the extension of Pi, start `guard.sh` in the same way. The configuration of a tool contains no other shell logic. This replaces the three copies of ADR-36 (`.claude/hooks/guard.py`, `.codex/hooks/guard.py`, and `.pi/claude-code-setup/guard.py`).
- **`guard.sh <tool>`:** It gets one tool call and prints the answer of `guard.py`, or nothing. It always exits with status 0. Nothing is the answer "continue".
- **`guard.sh <tool> start`:** At the start of a session, it gives `guard.py` a question with a known answer: `cat .env` must be refused. If the answer is not a refusal, it prints a `systemMessage` with the reason. Thus the teammate sees one warning, not a message for each call.
- **The Mac placeholder:** On a Mac without the developer tools, `/usr/bin/python3` exists, but only opens a window. `guard.sh` thus first asks `xcode-select -p`. If there are no developer tools, it does not start `python3`.
- **The entries:** `sh "<folder>/.claude-code-setup/guard.sh" <tool> || exit 0`, with the argument `start` for the `SessionStart` entry. The part `|| exit 0` also continues if `guard.sh` is missing or damaged. Since ADR-43, the `start` entry has a different end: it prints a warning. Claude Code has no `onFailure` in the entry, so a timeout continues. The folder is `${CLAUDE_PROJECT_DIR}` for Claude Code and `$(git rev-parse --show-toplevel)` for Codex.
- **Pi:** The project copy of the extension starts `sh .claude-code-setup/guard.sh pi` in the folder of the session. If there is no correct answer, or after the timeout of 10 seconds, the call continues. At the start of a session, it shows the warning of `guard.sh pi start`. Since ADR-43, the copy in the home folder does the same.
- **Trust in Codex:** Codex asks for the trust of a changed entry. The entries do not contain the guard, so a later change of `guard.sh` or `guard.py` needs no new trust. After this upgrade, each teammate trusts the hooks one more time.
- **Upgrade:** The installer writes the new entries, and replaces our old entries for `.claude/hooks/guard.py` and `.codex/hooks/guard.py`. Only after this does it delete our three old copies, only if they are ours, and only if no entry names them. If the user keeps an old entry, the installer updates its copy.
- **Removal:** The shared folder is a separate last step. It is removed only if no entry and no extension uses `guard.sh`.
- **Python 3.6 and 3.7:** Some computers have an old `python3`. `guard.py` does not use `shlex.join` (Python 3.8) any more.
- **No Windows:** We do not support Windows. There is no special code for it.
- **Home folder:** ADR-43 replaces the decision of this date, which was: a guard that cannot run still blocks there.
- **Alternatives:** Put the shell logic into each entry: three different texts with the same logic, and Pi has no shell entry. Keep three copies: an upgrade of one tool is then possible without the others, but a teammate can get three different versions.

### ADR-42: The model tells the owner about a new version, one time a day

- **Date:** 2026-12-16
- **Context:** The grey line of ADR-31 is easy to miss. The owner wants a louder notice, but not in each session.
- **Decision:** `update_check.py` also returns `additionalContext` in the same JSON object as `systemMessage`: "Tell the owner once, at the start of your first reply: " and the text of the line. The model then tells the owner in its first reply. The grey line does not change.
- **When:** Only if a newer version is known, at a session start at 11:00 or later in the local time zone of the computer, and only one time on each local calendar day. A session before 11:00 gets only the line, and does not use up the day. Each tool has its own `update-check.json`, so each tool has its own day.
- **The date first:** The script saves the local date as `"told"` in `update-check.json` before it prints the note. If it cannot save the date, there is no note. A damaged or missing `told` means "not told today". The script reads `next`, `latest`, and `told` separately, so a damaged value does not reset the others. If the session stops before the owner types, the note for that day is lost. The owner accepts this.
- **Only interactive sessions:** In `claude -p` and `codex exec`, the note would go into the output of a script.
  - Neither tool documents a field or variable for this. A hook has no terminal: the Claude Code documentation says that hooks run without a controlling terminal, and a Codex hook has no terminal in the TUI and in `codex exec` (live test). Codex also gives the same input and the same environment in both modes (live test).
  - The parent process of the hook says which tool it is: the parent, or the one above it if a shell starts the hook. If the script finds no `claude` or `codex` there, for example in Pi, there is no note.
  - *Claude Code:* It gives its hooks the variable `CLAUDE_CODE_SESSION_ATTENDED`: `1` in an interactive session and `0` with `-p`. The documentation does not name it. `tests/test_claude.py` shows it with the real Claude Code: the `-p` run inherited the value `1` from its shell, and the hook still got `0`. (`CLAUDE_CODE_ENTRYPOINT` was `cli` and `sdk-cli`.) The script uses this variable only if the parent is `claude`, because a Codex session that starts from a Claude Code shell also inherits it. Without the variable, for example in an older version, the command line decides: `-p`, `--print`, `--output-format`, or `--input-format` is headless.
  - *Codex:* It gives the same input and the same environment in both modes. The command line of the parent decides: the subcommand `exec` or `e` is headless. `tests/test_codex.py` shows that the parent of the hook is `codex exec ...` in `codex exec`.
  - Each error makes the answer "not interactive". A word in a Codex prompt, for example "exec", can thus stop the note, but nothing can add a note to the output of a script.
  - *Live tests:* The owner permits that `tests/test_claude.py` starts the real Claude Code, with the same limits as Codex: a temporary `HOME` and `CLAUDE_CONFIG_DIR` (thus also a different Keychain entry), a false model on 127.0.0.1, a false key, no login, and a dead proxy for all other network access. It does one run with `-p` and one in a pseudo terminal. The false model stops the test if a request contains a credential other than the false key.
- **Codex:** Its `SessionStart` hook accepts `additionalContext`. The test program shows that the note reaches the model in the TUI, and that `codex exec` gets no note and does not use up the day. The entry does not change, so the installer does not change.
- **Pi:** No change. It already shows the line in a notice window. It gets no note, because the script does not find `claude` or `codex` as its parent.
- **Workers:** No change. They get nothing.
- **Alternatives:** A note in each session: too much. A note at the first session of the day at each hour: a session at 8:00 for a quick task would use up the day.

### ADR-43: The setup never stops the work of the owner

- **Date:** 2026-12-21
- **Status:** Accepted (issue #26).
- **Context:** The owner set a main principle: the setup is useful, but not necessary. A spike on a Herdr machine without the setup ([`spikes/remote-without-setup.md`](spikes/remote-without-setup.md)) found: a home installation with no `guard.py` blocks each guarded tool call (exit 2 and `onFailure: "block"`). A project installation with no `guard.sh` gives no warning. A worker on a different machine does not start with the standard command, and it has no protection.
- **Decision:** If a part of the setup is missing, damaged, or cannot run (no file, no `python3`, a crash, a timeout), the tool call continues. The session gets one warning at its start, with the command that installs or repairs the setup. This applies to Claude Code, Codex, Pi, and Antigravity, in the home folder and in a project. Only a guard that operates refuses a call or asks a question.
- **Workers on a different machine:** The documented command sets `PATH`, and the task gives the full address of the lead (`<machine>/<terminal>`). The question of the guard for a worker start names the machine. A daily check in the background finds the machines with no setup or an old version. The lead then gets a note one time a day for each such machine, with the install command.
- **One launcher:** The home folder uses the launcher `guard.sh` of ADR-41. For Claude Code, Codex, and Pi, it is in the folder `claude-code-setup/`, which contains only our files. A user can have their own `hooks/guard.sh`. `guard.py` stays in `hooks/` for Claude Code and Codex, and `guard.sh` finds it there. For Pi, `guard.sh` uses only the `guard.py` in its own folder: a `hooks/guard.py` in the Pi folder is not our file. In a project, `guard.sh` uses only the `guard.py` in its own folder.
- **Entry for each tool call:** `sh "<folder>/guard.sh" <tool> || exit 0`, with no `onFailure`. A missing file, a crash, bad output, or a timeout is the answer "continue".
- **Entry for the start of a session:** `sh "<folder>/guard.sh" <tool> start | grep . || printf '%s\n' '<warning>'`. If the guard operates, `guard.sh` prints `{}`. If it does not operate, `guard.sh` prints the warning. If nothing comes out, `guard.sh` is missing, empty, or damaged, and the entry prints the warning. This applies to the home folder and to a project.
- **Slow guard:** The start check stops `guard.py` after 5 seconds and gives the warning. The limit of the hook is 10 seconds.
- **Text of the warning:** It gives the cause and the repair command. `guard.sh` knows from the name of its folder (`.claude-code-setup`) that it is in a project, and then adds `-s -- --project`.
- **Update from 1.0 to 1.5:** The installer replaces our old entry for `guard.py`, and in a project the old start entry. In Claude Code, it removes the old entry and adds the new ones. In Codex, it changes only the command, so the position of the entry stays. After the answer "no", the old entry and its script stay.
- **Trust in Codex:** The changed entry needs the trust one more time. The installer says this. Until then, the hook is off, and a worker stops at the question.
- **Pi:** The extension starts `guard.sh` in the home folder and in a project. If there is no correct answer, the call continues. The first failure in a session shows the warning, at the start or at a tool call. In print mode and JSON mode, the warning goes to standard error.
- **Command for a different machine:** `sh -c '...'` in single quotes. The shell on the other machine expands `$HOME`, not the shell of the lead. The guard reads the text in `sh -c`, so it finds the start of the agent.
- **Machine check:** `update_check.py` starts itself again as a separate process with no connection to the session, and does not wait for it. Thus there is no delay, and the result is for the next session.
  - It runs `hc machine ls --json`. For each machine with the state `connected`, it reads the version file with `hc exec --on <machine> --timeout 5`. It reads the file of the same tool, because a worker uses the same tool as its lead. The check needs a tool folder below the home folder. If `CODEX_HOME` or `PI_CODING_AGENT_DIR` is in a different place, there is no check.
  - A machine that is not connected, fails, or gives a different text is not in the result. There is no error.
  - An old version is lower than the installed version or than the newest known version.
  - The result is in `machines.json`, adjacent to `update-check.json`: the time of the next check, the machines that need the setup, and the date of the last note for each one. The next time is saved first, 24 hours later. Without `hc`, there is no file.
  - The off switch of the update check and the role "worker" also stop this check.
- **Note at the start of a session:** The note of ADR-42 also names the machines, also if there is no new version of this setup. The two parts are independent. The date `told` in `update-check.json` is only for the version. The dates in `machines.json` are only for the machines. Thus a new version and a new machine on the same day each get their note. If one date cannot be saved, only that part is missing.
- **Note at the start of a worker:** If the lead starts a worker on a machine in `machines.json`, the guard asks as usual. The question contains only the name of the machine. The model gets a separate note (`additionalContext`) with the install command, at most one time a day for each machine. The two notes use the same dates. The guard saves the date before it gives the note. It reads only the saved file, and never calls `hc` or the network. The owner did not want this text in the question.
  - *Pi:* The extension gives the note to the model as a message.
  - *Project:* A project has no machine check, so its guard gives no note. The guard in the home folder does it.
- **Sequence for a worker on a different machine:**

  ```mermaid
  sequenceDiagram
      participant S as Session start
      participant C as Machine check (background)
      participant F as machines.json
      participant L as Lead
      participant G as guard.py
      participant O as Owner
      S->>C: one time a day, no wait
      C->>C: hc machine ls, hc exec --on (connected machines)
      C->>F: machines with no setup or an old version
      L->>G: hc run --on idspark ... claude
      G->>F: read, and save the date of the note
      G->>O: "Start sub-agent w on idspark | claude | model sonnet"
      G-->>L: note with the install command (one time a day for each machine)
      O->>L: yes: the worker starts
  ```
- **Limit of the machine check:** After an installation on a machine, the old result stays for a maximum of 24 hours.
- **Replaces:** the fail-closed part of ADR-35 (Codex, home) and of ADR-37 (`onFailure: "block"` in Claude Code, and the Pi extension). The other parts of these ADRs stay in force.
- **Accepted risk:** A broken guard allows calls that a working guard refuses. The warning at the session start tells the owner.

### ADR-44: In Antigravity, a hook gives each tool call to `guard.py`

- **Date:** 2026-12-21. Live probe with the Antigravity CLI (`agy`) 1.6.1 on 2026-12-18 and 2026-12-21, and the vendor documentation (<https://antigravity.google/docs/hooks/>) of this date. The text says which facts are only from the documentation.
- **Context:** Before this decision, Antigravity got only the instructions. The CLI has hooks that can refuse a tool call or ask the owner.
- **Files:** `~/.gemini/config/hooks.json` (home folder) and `.agents/hooks.json` (top folder of a project). The file is an object. Each key is the name of a hook set, and its value maps events to handlers. A tool event (`PreToolUse`) has a list of `{"matcher": "*", "hooks": [<handler>]}`. Other events (`SessionStart`) have a list of handlers directly. A handler is `{"type": "command", "command": "...", "timeout": 10}`. The command runs with `sh` (live probe).
- **Our hook set:** It has the name `inadarei-claude-code-setup`. The installer adds or replaces only this key and keeps all other keys and their sequence. A value `"enabled"` of the user in our set stays. If the file is not valid JSON, or not an object, the installer changes nothing and reports it.
- **Input of the hook (live probe):** `conversationId`, `rootConversationId`, `cwd` (the folder of the agent), `hookEventName`, `toolCall` (`id`, `name`, `args`), `workspacePaths`, and `lastUserInput`. The hook process runs in the folder of its `hooks.json`, not in the folder of the agent. `guard.py` thus uses `cwd` from the input.
- **Output:** `{"decision": "deny", "reason": "..."}` refuses the call. This also applies with `--dangerously-skip-permissions` (live probe). `{"decision": "force_ask", "reason": "..."}` asks the owner, also if the owner approved such a call before (live probe). No output permits the call, and the usual permission rules of Antigravity apply. `guard.py agy` thus prints nothing for "allow".
- **Failures:** The documentation says that a hook that fails is ignored: a status that is not 0, a timeout, output that is not JSON, or an unknown decision. The call then continues. This agrees with ADR-43: a guard that cannot run never stops the work of the owner.
  - *Home folder and project:* The entries start `guard.sh agy`, with the same layout as for the other tools (ADR-43): the home copy is in `~/.gemini/config/claude-code-setup/`.
  - *Start warning:* The start entry is `sh <guard.sh> agy start | grep . || printf <warning>`, as for the other tools (ADR-43). If `guard.sh` is missing or damaged, the entry gives the warning itself. The warning has the format of Antigravity (see `SessionStart`) and contains the repair command.
- **Lead and worker:** A worker has `AGENT_ROLE=worker`. This variable of the `agy` process reaches the hook (live probe). A built-in sub-agent has a `rootConversationId` that is different from its `conversationId` (live probe). It is a worker, as a built-in sub-agent of Claude Code. A sub-agent of a worker inherits `AGENT_ROLE=worker` (live probe).
- **Read-only sub-agents:** The documentation names the built-in types `research`, `browser`, `image-generator`, and `self`, and custom types. It does not say that a type cannot write. The input of the hook in a sub-agent does not contain its type. Thus `guard.py` cannot give a read-only sub-agent the limits of the lead. Each sub-agent is a worker, and the owner approves the start of each sub-agent, also of the type `research`. Claude Code is different: there, a read-only sub-agent starts without a question.
- **Tools:**
  - `run_command` (`CommandLine`): the checks of the shell commands of Claude Code (`Bash`), with `cwd` from the input.
  - `write_file` and `edit_file` (`Path`): the checks of the file tools of Claude Code. The lead can write only the files of L2 and L3. A worker has no limit. The retired names `write_to_file` and `replace_file_content` get the same check, with the path in `TargetFile` or `Path`.
  - `read_file` (`Path`), `view_file` (retired name), and `generate_image` (`ImagePaths`): a secret file is refused.
  - `invoke_subagent` and `define_subagent`: the lead gets `force_ask`. The question shows the role, the type, and the model. A worker gets a refusal. The documentation gives `invoke_subagent` a list `Subagents`. The live probe showed one sub-agent with `Prompt`, `Role`, `TypeName`, and `Model` directly in `args`. `guard.py` reads the two forms.
  - Searches (ADR-38, as `grep` in Pi). The tools `grep_search` (`SearchPath`, `Includes`), `find_by_name` (`SearchDirectory`, `Excludes`), and `list_dir` (`DirectoryPath`) are not in the documentation. The strings in the `agy` 1.6.1 program give these names and arguments. Its notes say that these tools are no longer in the default tool set, but a custom agent can name them in `tools`. A search, a file list, or a folder list that starts in a secret folder, or at a secret file, is refused. A `grep_search` in a different folder gets three more `Includes` globs: `!**/.env`, `!**/.env.local`, and `!**/.env.production`. The hook adds them with the documented field `overwrite` (a shallow merge into `args`), and keeps the globs of the model. If a glob of the model aims at a secret file (`aims_at_secret`), the call is refused. `find_by_name` and `list_dir` show only names, so they get no glob, as `find` and `ls` in Pi.
  - All other tools are permitted, for example `send_message`, `manage_subagents`, `manage_task`, `schedule`, `search_web`, `ask_question`, and the MCP tools. Claude Code and Pi also do not examine MCP tools.
  - `sudo` and `brew` in `run_command`: `force_ask` (ADR-33), also for a worker.
- **A command that the hook cannot read:** The same rules as in Claude Code: a lead gets `force_ask`, a worker gets a refusal only for a push, a merge, or the name of a secret file.
- **Home folder:** `~/.gemini/config/claude-code-setup/` contains `guard.sh`, `guard.py`, `update_check.py`, and `version`. Antigravity has its own copy, as Pi, because a user can have only Antigravity. The installer writes these files only if `~/.gemini` exists. The entries are the guard hook, the start check, and the update check.
- **Project:** `.agents/hooks.json` contains our hook set, with the same commands as for Codex: `sh "$(git rev-parse --show-toplevel)/.claude-code-setup/guard.sh" agy || exit 0`, and the start check. The CLI loaded the project file without a question about trust (live probe). The documentation says that the Antigravity app loads it only after the owner trusts the folder.
- **`SessionStart`:** It runs one time, before the first model call of a conversation (live probe). It also runs for each sub-agent. The documentation names only one output, `injectSteps`. A `systemMessage` step goes to the model. An `errorMessage` step goes to the user, but in `agy -p` it makes the turn fail with a status that is not 0. There is no field for a line that only the user sees, as the `systemMessage` of Claude Code.
  - *Start check:* `guard.sh agy start` asks `{"toolCall": {"name": "run_command", "args": {"CommandLine": "cat .env"}}, "cwd": "/"}`. If the answer is not a refusal, it gives a `systemMessage` step: "Tell the owner at the start of your first reply: " and the warning. We do not use `errorMessage`, because it would stop `agy -p`, and a guard that cannot run must never block.
  - *Update check:* `update_check.py <folder> agy` gives only the note for the model of ADR-42, as a `systemMessage` step: in an interactive session, one time a day, from 11:00. There is no grey line. A sub-agent and `agy -p` (also `--print` and `--prompt`) get nothing. The parent process (`agy`, or the one above the `sh` of the hook) says this, as for Codex.
- **Worker start:** `AGENTS.md` gives `env AGENT_ROLE=worker agy --mode auto --model <model> -i "<task>"`. `--mode auto` does not ask for each tool call. The documentation says that it needs the terminal sandbox and a personal account. `-i` (`--prompt-interactive`) starts the task and keeps the session open, so the owner can attach in Herdr. The guard also refuses with `--dangerously-skip-permissions` (live probe), but that mode approves all other calls.
- **Removal:** The uninstaller removes only our key from `hooks.json`. If the file then contains no other key, it deletes the file after a backup (as an instructions file with only our text).
- **Limits:**
  - A timeout of the hook (10 seconds) permits the call.
  - A search tool with the arguments `pattern` and `paths` is in the program, with no argument that excludes files. Its name is not in the program strings that we could read, so the guard does not examine it. If `agy` gives it to the model, a search of a project can show lines of a `.env` file, as `grep -r` in a shell (ADR-38).
  - The guard does not examine MCP tools, browser tools, and tools of plugins.
  - A sub-agent of the type `research` needs an approval, although it possibly cannot write.
  - The owner sees no line about a new version or a guard that is off. Only the model tells the owner.
  - The note of the guard about a Herdr machine without the setup (ADR-43) is not given in Antigravity: its `PreToolUse` answer has no field for a note to the model.
  - The update check and the start check are not tested in a live session.
- **Tests:** `tests/test_agy.py` sends the input of the live probe to `guard.py agy` and to `guard.sh agy`, and runs the installer in temporary folders. No test starts `agy`, because there is no false model for it.

### ADR-45: In Herdr, a background refresh removes finished workers

- **Date:** 2026-12-21
- **Context:** The lead removed finished workers with a loop of `hc kill` and `hc rm` in `AGENTS.md`. The lead forgot it, or asked the owner each time. The loop also used only the status `done`, so it could remove a worker with work that is not merged. The requirements are WC1 to WC13 in `requirements.md`.
- **Decision:** `hooks/workers.py` has two modes. `hook` is a `UserPromptSubmit` hook of the lead in Claude Code. `refresh` does the work in a separate background process. The installer installs the script and the entry only in the home folder. Codex, Pi, and Antigravity do not get it in this version. The refresh reads only the data of `hc`, not the runtime, so it also removes the workers of a different runtime that a lead in Claude Code started.
- **Only own workers:** A session removes only its own workers. The refresh inherits `HC_TERMINAL_ID` from the hook. A terminal is a candidate only if its `parent` in `hc ls` and in `hc get` is exactly this ID. The workers of other leads stay, also if their lead stopped. A terminal with a `machine/` prefix in its address or in its parent stays: `hc ls --all` also lists the terminals of other machines, and all `git` commands run on the computer of the lead.
- **The hook:** It reads `stdin` and two small files, and starts no `git` and no `hc`. It starts a refresh only if the saved result is older than 15 minutes, the wait after a failure is over, and no lock younger than 2 minutes exists. The refresh is a new session (`start_new_session`) with `/dev/null` for input, output, and errors. The hook does not wait for it. Thus a slow `git` or no network does not delay the prompt.
- **One note for each event:** The refresh saves the events in `workers-<id>.json`: a removed worker, or a stranded branch. The text of an event is its identity. The hook adds the events that it did not give before as `additionalContext`, and writes their texts in `workers-told-<id>.json`. This file is the only file that the hook writes. A stranded branch that a later refresh finds again thus does not come again. A removed worker that the lead did not see yet stays in the next result.
- **The refresh:** It takes the lock with `O_CREAT | O_EXCL`. It runs `hc ls --all --json`. For each terminal whose parent is the lead, it gives a reason to keep it, or calls `hc get <t> --json` for the labels, the `cwd`, and the time of the last status change (`status_ms`). It runs `git fetch` one time for each repository. All checks are done first. Then each finished worker gets a second `hc get` and the full check again. The Git checks can take seconds, so a third `hc get` follows them. If the status, `status_ms`, the parent, the `cwd`, or the labels are different from the second `hc get`, the worker stays. Only then: `hc kill`, then `hc rm`. A branch label with an empty part, or a branch name that fails `git check-ref-format`, keeps the worker.
- **Merge evidence:** The subject of a merge commit in `git log origin/<default> --merges` must be exactly `Merge pull request #<n> from <owner>/<branch>`. The owner comes from the URL of `origin`, without the difference between capital and small letters. The branch must be equal. A clone can have a fetch setting for only some branches, so the program does not trust `git fetch origin` for the branch of the worker: `git ls-remote origin refs/heads/<branch>` shows whether it exists, and then `git fetch origin +refs/heads/<branch>:refs/remotes/origin/<branch>` gets it. If one of these commands fails, the refresh fails and removes nothing. A squash merge or a rebase merge has no such commit, so the worker stays and the owner removes it manually. A branch tip that the default branch contains is not evidence: a new branch with no commits is also contained.
- **Stranded:** If the merge commit is on a different remote branch but not on the default branch, the result contains the warning, and the worker stays.
- **The worktree:** The program finds the worktrees with `git worktree list --porcelain` in the repository of the terminal `cwd`. One branch can have more than one worktree (`git worktree add --force`), so the program examines each one. `git status --porcelain --untracked-files=normal --ignore-submodules=none` must be empty, also for files that Git does not track and if the Git settings hide them, and `git log HEAD --not origin/<default>` must show no commit. A worktree that is listed but no longer exists is correct. A branch name can be used again after an old merge, so `refs/heads/<branch>` and `refs/remotes/origin/<branch>` must also have no commit outside the default branch (`git log -n 1 <ref> --not origin/<default>`). A ref that does not exist is correct. The program never removes a worktree. The note gives the command.
- **Errors:** Each `hc` or `git` command has a time limit, and the full refresh has 30 seconds. `GIT_TERMINAL_PROMPT=0` and `GIT_SSH_COMMAND` with `BatchMode=yes` and `ConnectTimeout=5` prevent each question. If `hc` or `git` fails, or the time is over, before a removal, the refresh removes nothing. It keeps the last good result, and waits 15 minutes, then 1 hour, then 4 hours before the next attempt. If a `cwd` is not in a Git repository, only that worker stays. If `hc kill` or `hc rm` fails, the refresh stops there, and the result contains only the workers that it removed before.
- **Files:** `~/.claude/claude-code-setup/workers-<id>.json` (the result, with `"version": 1`), `workers-told-<id>.json`, `workers-<id>.lock`, and `workers.log`. `<id>` is the `HC_TERMINAL_ID` of the lead, so two leads never mix their results, locks, or notes. If the ID contains a character that is not a letter, a digit, `.`, `_`, or `-`, the hook does nothing. All leads write to the same log. The log has one line for each decision and is at most 100 KB. The program writes each file in one atomic step, and ignores a failure to write.
- **Python 3.6:** The script uses only the standard library and no function that is newer than Python 3.6.
- **Alternatives:** Run the checks in the hook: `git fetch` can take seconds. Use `gh` for the merge state: it needs a login and the network in the hook. Accept a branch tip that the default branch contains: a branch with no new commits is also contained. Ask the owner before each removal: the owner wants no questions.

### ADR-46: The guard does not treat `~/.ssh/config` and `~/.ssh/known_hosts` as secret

- **Date:** 2026-12-24. Changed 2026-12-25 after an adversarial review.
- **Context:** The guard and `Read(~/.ssh/**)` blocked all of `~/.ssh`. An agent thus could not read or set up the host names in `~/.ssh/config`, or fix a line in `~/.ssh/known_hosts`. These two files contain no keys. They can contain host names, user names, and details of the network of the owner.
- **Policy choice:** The owner decided that agents can use these two files. This is a choice, not a statement that the files never contain sensitive data.
- **Decision in the guard:** `is_secret` returns false for exactly `~/.ssh/config` and `~/.ssh/known_hosts`. The comparison uses the letter case: `~/.ssh/CONFIG` stays secret. The check of protected paths continues to ignore the letter case. All other paths in `~/.ssh` stay secret, also keys with unusual names such as `~/.ssh/work`.
- **Edit tools:** In Claude Code, the guard refuses Edit, Write, MultiEdit, and NotebookEdit of a secret file for each role, before the rules of the role. A worker can thus edit the two files, but not a key. The lead can edit only Markdown files and temporary files, so the lead cannot edit the two files.
- **Links:** The guard examines the given path and the real path. If one of them is secret, the file is secret. The exception applies to the folder `~/.ssh`, and to its real path if `~/.ssh` is a link. It does not apply to the real path of the file. Thus a link `~/.ssh/config` to `~/.ssh/id_ed25519` stays refused.
- **Searches and globs:** A recursive search in `~/.ssh` stays refused (ADR-38). A search that names only `~/.ssh/config` or `~/.ssh/known_hosts` is permitted.
- **Claude Code:** A `deny` rule always wins over an `allow` rule, so a rule cannot have an exception. Thus there is no `deny` rule for `~/.ssh`. The matcher of the guard hook contains `Bash`, `Read`, `Grep`, `Glob`, `Edit`, `Write`, `MultiEdit`, and `NotebookEdit`. These tools go through the guard. The guard refuses a Read of each secret file (`file_path`). It refuses a Grep or a Glob whose `path` is in a secret folder such as `~/.ssh`, or inside it, as for `rg` and `grep` in the shell. It also refuses it if the fixed start of the Glob `pattern` is in such a folder (for example `~/.ssh/*`), or if the glob aims at a secret file. The list `SECRETS` in `installer.sh` and in `guard.py` does not contain `~/.ssh`. The guard adds the folder itself.
- **Update:** The installer adds `Read`, `Grep`, and `Glob` to our guard hook entry only if the entry has exactly the old matcher and contains only our hook. It then removes our old rule `Read(~/.ssh/**)`, and says so in the summary. If our entry does not cover `Read`, `Grep`, and `Glob` after the update (a different matcher of the user, or other hooks in the same entry), the old rule and the entry stay, and the installer shows a warning. If the file has `"disableAllHooks": true`, the old rule also stays, and the warning says that the hooks are off. The installer can see only this file, not a managed policy or a later change. All other rules stay. `--uninstall` also removes the old rule.
- **Boundary:** Only the tools in the matcher go through the guard. If the guard cannot run (for example, `guard.sh` is missing or damaged), the call continues (ADR-41). Then `~/.ssh` has no second layer, and an agent can read the keys. For the other secrets, the `deny` rules stay as a second layer.
- **Limit:** A hard link to a key cannot be found.

### ADR-47: The installer offers a new instructions file if it cannot change the old one safely

- **Date:** 2026-12-27
- **Context:** If it is not certain which lines are ours, the installer changed nothing and gave `mv` commands (ADR-40). The user had to do these steps manually and start the installer again.
- **Decision:** If there is a terminal, the installer asks if it should move the file to a backup and install a new one. The question gives the real reason, for example: `<file>: the two marker comments of inadarei-claude-code-setup are damaged. Should I move it to a backup and install a new one [N/y]`. The default is "no".
- **Cases:** Only four conditions of the existing file get the question: an uncertain result, a failed download of the old texts, damaged markers, and a file that is not UTF-8. For these, `merge.py check` exits with 12 and prints the question with the short reason of the error. Each other failure, for example a crash or a bad source of our text, gives no question: the file does not change, and the installer reports it. This also applies to `CLAUDE.md` in a project, if it contains our block with damaged markers: the new file is only for our instructions. It applies to the instructions files of the home folder and to `AGENTS.md` in a project.
- **"Yes":** The installer first makes the new file in its temporary folder. If this fails, there is no backup. Then it makes a backup with `make_backup`, as for each other change, and replaces the file. If the replacement fails, the file does not change, and the summary names the backup. The new file is the same as after a first installation. In the home folder, this is only our block. In a project, it is the heading, the section "About this project" with the test command, and our block. The installer then also shows the sentence for an agent that completes this section. The summary names the backup and tells the user to copy their own lines from it. The file is not a failure, so the other parts continue as after a usual update.
- **"No", or no terminal:** The result is the same as before: a warning or an error with the manual solution, no change, and a nonzero exit status. The manual solution appears only in this case, because after "yes" it is not necessary.
- **Links:** The installer writes to the target of a symbolic link, and the link stays (ADR-7). The target can be in a different repository or serve more than one tool. Thus the question names the link and its target: `~/.claude/CLAUDE.md is a link to ~/dotfiles/agents.md: <reason>. Should I back up and replace ~/dotfiles/agents.md (the link stays)`.
- **Limit:** The owner decided that the installer is never run twice at the same time, and that it does not protect against changes to the file during the question.
- **Uninstallation:** No change. A backup is never an input (ADR-39).
- **Alternatives:** Do this without a question: the text of the user stops operating without their approval. Put the old text into the new file automatically: our old lines and the new ones are then there two times.

### ADR-48: No question for the workers of a ponytail command that the owner typed

- **Date:** 2026-12-28
- **Context:** `/ponytail-task-to-pr` starts a new review worker for each round, up to 10. The owner typed the command, so a question for each worker (L6) has no use.
- **Decision:** In Claude Code, the guard gives no question for the start of an agent if the two conditions are true:
  1. The start has a mark. In the shell, the mark is `PONYTAIL_RUN=true` adjacent to `AGENT_ROLE=worker`. Only the exact value `true` counts. For the Agent tool, the `description` starts with `ponytail:`.
  2. The owner typed one of the 7 commands in this session: `ponytail`, `ponytail-audit`, `ponytail-debt`, `ponytail-gain`, `ponytail-help`, `ponytail-review`, or `ponytail-task-to-pr`. There is no time limit.
- **No mark:** This is the usual case, and the guard asks. There is no value such as `none` or `false` to set.
- **What stays:** A start with `--on` always asks. The same applies to a start in the cloud: `--cloud` or `--environment` in the arguments of `claude`, also in the form `--cloud=x`, and `isolation: "remote"` for the Agent tool. These words in the text of a task do not count. All refusals stay, and the question for `sudo` and `brew` stays. In a compound command, each start needs its own mark. The tool `Workflow` and the agents of other runtimes (`codex`, `pi`, `agy`) always ask.
- **The transcript:** The guard reads the file in `transcript_path` of the hook input, and only if the start has a mark. A line counts only if its `type` is `user`, its `origin.kind` is `human`, and its `message.content` is a string that starts with the tags of the command, with or without the prefix `ponytail:`. Thus the same text in a tool result, in an answer of the model, or in a usual prompt does not count. A transcript can be large (39 MB seen), so the guard searches the bytes of each line first, and parses only the lines that match.
- **Limit of the transcript:** This format is internal to Claude Code (seen in 2.1.337 to 2.1.358). If it changes, or if the file is missing or damaged, the guard asks again.
- **Limit of the mark:** The mark is the word of the lead. In a session where the owner typed a ponytail command, the guard cannot find a mark on a worker for different work. `AGENTS.md` tells the lead to mark only the workers that the command needs, and not to use the mark after the command is finished. The guard prevents mistakes, and is not a security boundary.
- **The answer:** The guard gives no decision, as for a read-only agent. The answer `allow` would also approve the other parts of a compound command. The usual permissions of Claude Code then apply. A test with Claude Code 2.1.358, a false model, and no hook showed:

  | Mode | `hc run ... claude` | Agent tool |
  |---|---|---|
  | Default | Claude Code shows its own prompt | No prompt |
  | Auto | No usual prompt: the safety check on the server decides | No usual prompt: the safety check on the server decides |

  The false model cannot supply the safety check. Its decision about these starts is not checked.
- **Other tools:** Pi and Antigravity share functions with Claude Code. `decide_pi` removes `transcript_path`, and `decide_agy` does not give it to `decide`. Thus they always ask. Codex does not use these functions.
- **Alternatives:** A mark that names the command, which must be the same as the typed command: the owner selected the simpler mark. A time limit after the command: the owner rejected it. Recognize a worker by its name or by the text of its task: this is not exact. A `UserPromptExpansion` hook that saves the command in a file: it is documented, but it needs a new hook entry, a saved state, and changes in the installer.

## Replaced decisions

Do not use these solutions again without a new reason. The full text is in the Git history of `docs/`.

| ADR | Old decision | Why it is not in force |
|---|---|---|
| ADR-1 | Move the installer to the root of the repository | Done. No open decision. |
| ADR-2, ADR-26 | Put the settings in `~/.claude/settings.local.json` | Claude Code does not read it in project folders. See ADR-27. |
| ADR-4 | Replace files and never merge | Settings files are now merged. See ADR-28. |
| ADR-36 (only the three copies of `guard.py`) | One copy of the guard in each tool folder of a project | One copy and one launcher. See ADR-41. |
| ADR-28, ADR-39 (only the instructions) | Replace the full `CLAUDE.md` or `AGENTS.md`, and rename it at the removal | The text of the user also went. See ADR-40. |
| ADR-9 to ADR-13, ADR-16 to ADR-20 | A `delegate` command, a policy script, sandboxes, and plugins | Too large. ADR-22 replaces this design. The branch `v3` contains it, but only on the computer of the owner. |
| ADR-14 | Remove all global `ask` rules | The rules for `rm` and `git push` are removed. ADR-33 also replaces the rules for `sudo` and `brew`. |
| ADR-15, ADR-23, ADR-24 | Put the settings and the hook in `settings.json` | Correct, and now part of ADR-27. |
| ADR-21 | Change the main configuration of Codex | Correct, and now part of ADR-25. |
