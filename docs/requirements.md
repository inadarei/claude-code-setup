# Requirements

This document says what the setup does today. The reasons and the technical details are in [`architecture.md`](architecture.md).

## Purpose

Agents can ignore text. This setup thus has two parts:

- `AGENTS.md` contains the guidance that a program cannot check.
- A hook, permission rules, and sandbox settings enforce the rules that a program can check.

The setup prevents mistakes by an agent. It is not a security boundary against a malicious agent.

**Main principle: the setup never stops the work of the owner.** The setup is useful, but it is not necessary. If a part of the setup is missing, damaged, or cannot run, the tool call continues and the owner gets a warning. Only a guard that operates can refuse a call or ask a question. This principle has a higher priority than each other requirement (ADR-43).

| ID | Requirement |
|---|---|
| M1 | In Claude Code, Codex, and Pi, a guard that cannot run never blocks a tool call, in the home folder and in a project. This applies to: no `python3`, a missing or damaged `guard.py` or `guard.sh`, a crash, bad output, and a timeout. A guard that operates refuses and asks as before. |
| M2 | In each case of M1, the owner gets one warning when a session starts, not one for each call. It contains the cause and the command that repairs the setup. In Pi, a guard that fails later in the session gives the warning at that time. The limit: `codex exec` does not show the text of a hook, and Codex runs no hook before the owner trusts it. |
| M3 | An update from version 1.0 to 1.5 replaces our old entries, which blocked. The uninstaller removes old and new entries. |

## Terms

- **Owner:** the human who uses the setup.
- **Lead:** the agent session that talks with the owner. It discusses, does research, and plans.
- **Worker:** an agent that does one approved task. It is a separate process with `AGENT_ROLE=worker`, or a built-in sub-agent of Claude Code or Antigravity.

## What each tool enforces

| Function | Claude Code | Codex | Pi | Antigravity | Grok |
|---|---|---|---|---|---|
| Instructions (`AGENTS.md`) | Yes | Yes | Yes | Yes | Yes |
| The lead cannot change code | Yes, refused | Yes, but the owner can approve a change | Yes, refused | Yes, refused | No |
| The owner approves the start of a worker | Yes | Yes | Yes | Yes, also each built-in sub-agent | No |
| Limits of a worker | Yes | Yes, after the owner trusts the hook | Yes | Yes | No |
| Agents do not read secrets | Yes | Yes, after the owner trusts the hook | Yes | Yes | No |
| The owner approves `sudo` and `brew` | Yes | No rule of ours (see ADR-33) | Yes | Yes | No |
| Notice about a new version | Yes | Yes, after the owner trusts the hook | Yes | Only the note of the model (ADR-44) | No |

## Lead

| ID | Requirement |
|---|---|
| L1 | Each session is a lead, unless it is started as a worker. |
| L2 | The lead can change all files in `docs/`, `tmp/`, and the temporary folders, and the file `README.md`. Outside a Git repository, these are `docs/`, `tmp/`, and `README.md` in the current folder of the session. A `cd` in a command does not change this folder. |
| L3 | In Claude Code, Pi, and Antigravity, the lead can also create and edit each Markdown file (`*.md`) in a Git repository, but not `AGENTS.md` or `CLAUDE.md`. The lead can also create and edit a Markdown file in the current folder of the session or in a subfolder of it, also if this folder is not in a Git repository. This does not apply if the real path of the current folder is equal to, in, or above an agent configuration folder: `~/.claude`, `~/.codex`, `~/.pi`, or `~/.gemini`, or the folder in `$CLAUDE_CONFIG_DIR`, `$CODEX_HOME`, or `$PI_CODING_AGENT_DIR` if the variable is set. Thus a session in `~` or `/` gets no new permission. The guard resolves the links of the file and of the current folder. The lead cannot delete or move a Markdown file outside `docs/` and the temporary folders. In Codex, such a file needs an approval. |
| L4 | The lead cannot change other files. Claude Code, Pi, and Antigravity refuse the change, and the reason tells the lead to use a worker. Codex asks the owner. This applies to the edit tools and to shell commands. |
| L4a | In Claude Code, Pi, and Antigravity, L4 also applies to usual commands that download, unpack, or copy files: `curl -o`, `wget`, `tar`, `unzip`, `rsync`, `scp`, and `awk -i inplace`. The lead can use them to write in the folders of L2, and to print to the terminal. |
| L4b | In Claude Code, Pi, and Antigravity, the lead can run a command that only shows what it would do: `git clean -n`, `git apply --check`, `--stat`, `--numstat`, or `--summary`, and a command with `--help` or `--version` as its only argument. |
| L5 | The lead can read files, run diagnostics, do research, and use the web without a prompt. A prompt for a read operation is a defect. The secret files below are an exception. |
| L6 | The owner must approve the start of each worker. The prompt shows the name and the model. If the worker starts on a different Herdr machine (`hc run --on`), the prompt also shows the machine. |
| L6a | Exception to L6, only in Claude Code: the guard does not ask if the start has a ponytail mark, and the owner typed one of the 7 ponytail commands in this session (ADR-48). The mark is `PONYTAIL_RUN=true` in the shell, or a `description` that starts with `ponytail:` for the Agent tool. A worker without the mark is the usual case, and the guard asks. There is no time limit. A start on a different machine (`--on`) or in the cloud (`claude --cloud`, `claude --environment`, or the Agent tool with `isolation: "remote"`) always asks. All refusals, and the question for `sudo` and `brew`, stay. |
| L7 | The lead can commit and push without a prompt, also to `main`. Documentation goes directly to `main`, with no branch and no PR. |
| L8 | The lead cannot merge a PR. It also cannot run or type commands in another Herdr terminal (`hc exec`, `hc keys`, `hc put`). |

## Worker

| ID | Requirement |
|---|---|
| W1 | A worker does not ask the owner for permission for its usual work. The commands `sudo` and `brew` are the only exception, and only in Claude Code, Pi, and Antigravity (see below). |
| W2 | A worker cannot push to `main` or `master`, force a push, delete a remote branch, merge a PR, or start an agent. |
| W2a | If the hook cannot read a command of a worker, it refuses the command if the text contains a push, a merge, or the name of a secret file. |
| W3 | `AGENTS.md` tells a worker to use its own branch and worktree in `.claude/worktrees/`, to run the tests, and to open a PR. No program enforces this in Claude Code, Pi, or Antigravity. |
| W4 | A worker uses the same tool as its lead. |
| W5 | Only the owner merges a PR. |
| W6 | All requirements apply with and without Herdr. With Herdr, the owner can see, attach to, and steer the worker. |
| W7 | `AGENTS.md` gives the command that starts a worker on a different Herdr machine. The task contains the full address of the lead, `<machine>/<terminal>`. |

## Other Herdr machines

| ID | Requirement |
|---|---|
| H1 | One time a day, a background check reads the version of the setup on each connected Herdr machine. It adds no delay to the start of a session. |
| H2 | A machine that is not connected or that fails is skipped, with no error. Without the command `hc`, there is no check. |
| H3 | The note at the start of a session (U9) also names the machines with no setup or an old version, and gives the install command. The version and each machine have their own date: a note about one never stops the note about another on the same day. |
| H4 | If the lead starts a worker on such a machine, the usual question appears with no other text. The model gets a separate note with the install command, at most one time a day for each machine. A machine that is in the note of H3 gets no second note on that day. |
| H5 | The check never installs or changes something on a different machine. The guard uses only the saved result. |
| H6 | The off switch of U6 also stops this check. A worker does no check. |

## Commands that need an approval: `sudo` and `brew`

These requirements apply in Claude Code, Pi, and Antigravity to the lead and to the workers.

| ID | Requirement |
|---|---|
| A1 | The owner must approve each command that really runs `sudo` or `brew`. This includes a full path, compound commands, `$(...)`, `sh -c`, `find -exec`, and starters such as `env`, `time`, and `xargs`. |
| A2 | There is no question if the words are only text, for example in a heredoc, in quotes, in a commit message, in a search pattern, or in a file name. |
| A3 | The command after `sudo` gets all other checks. A refusal is stronger than the question. |
| A4 | If the hook cannot read a command that contains one of the two words, it asks. |
| A5 | If the user has `Bash(sudo *)` or `Bash(brew *)` in `permissions.allow` in `~/.claude/settings.json`, the hook does not ask for that command. This applies also in Pi and Antigravity. Without this file, the hook always asks. |
| A6 | In print mode and JSON mode, Pi cannot ask. It then blocks the command. |

The limit: an unusual form of a command can pass without a question. Examples are a script file that contains `sudo`, and a command for a different computer (`ssh host 'sudo ...'`).

## Secret files that agents cannot read

In Claude Code, Codex, Pi, and Antigravity, the lead and the workers cannot read these files. `guard.py` contains this list and refuses the usual shell commands that read these files. For the file tools, `guard.py` does this in Codex, Pi, and Antigravity. For Claude Code, the installer adds one `deny` rule for each line to `~/.claude/settings.json`, but not for `~/.ssh`. If the hook cannot read a command that contains the name of one of these files, it refuses the command.

| Location | Blocked | Contents |
|---|---|---|
| Home folder, only the guard (no `deny` rule) | `~/.ssh/` | SSH keys |
| Home folder | `~/.gnupg/` | GPG keys |
| Home folder | `~/.aws/` | AWS credentials |
| Home folder | `~/.azure/` | Azure credentials |
| Home folder | `~/.config/gcloud/` | Google Cloud credentials |
| Home folder | `~/.kube/` | Kubernetes credentials |
| Home folder | `~/.config/gh/` | GitHub command-line login |
| Home folder | `~/.docker/config.json` | Docker registry logins |
| Home folder | `~/.git-credentials` | Git passwords |
| Home folder | `~/.netrc` | Logins for network tools |
| Home folder | `~/.npmrc` | npm tokens |
| Home folder | `~/.pypirc` | PyPI tokens |
| Home folder | `~/Library/Keychains/` | macOS Keychain |
| Each folder, at each depth | `.env` | Project secrets |
| Each folder, at each depth | `.env.local` | Project secrets |
| Each folder, at each depth | `.env.production` | Project secrets |

`.env.example` stays readable.

The folder `~/.ssh` (ADR-46):

- In Claude Code, these tools go through `guard.py`: Bash, Read, Grep, Glob, Edit, Write, MultiEdit, and NotebookEdit. In Codex, Pi, and Antigravity, all tools go through it. `guard.py` refuses all files in `~/.ssh` for these tools, also a key with an unusual name such as `~/.ssh/work`. There is no `deny` rule for `~/.ssh`.
- If the guard cannot run, the call continues. Then `~/.ssh` has no second layer.
- As a policy choice of the owner, the guard does not treat exactly `~/.ssh/config` and `~/.ssh/known_hosts` as secret. These files can contain host names and user names. Each agent can read them, and a worker can also edit them. The lead cannot edit them, because the lead can edit only Markdown files and temporary files. The name must have the same letter case: `~/.ssh/CONFIG` is refused.
- If `~/.ssh/config` is a link to a key, the guard refuses it.
- An update removes our old rule `Read(~/.ssh/**)` only if our guard hook then covers Read, Grep, and Glob, and the file does not have `"disableAllHooks": true`. If not, the rule stays, and the installer shows a warning with the reason. The installer can see only this file, not a managed policy or a later change.

Searches:

- A recursive search (`rg`, `grep -r`, the tool `grep` of Pi, the tool `grep_search` of Antigravity, or the tools Grep and Glob of Claude Code) is refused only if it starts in a secret folder such as `~/.ssh`, or inside it. For Glob, the fixed start of the pattern also counts, for example `~/.ssh/*`.
- A search of a project is permitted, also if the project contains a `.env` file.
- A search is refused if it names a `.env` file, or has a glob for such files, for example `rg -g '.env*'`. A glob for all files (`*`, `**/*`) and a glob that only excludes files (`!dist`) are permitted.
- A search that starts above a secret folder or file of the home folder is refused if its glob aims at it, for example `rg -g '.ssh/**' KEY ~`. The same glob is permitted in a project, because the project does not contain this folder.

The limits:

- The rules apply to the file tools, and to usual shell commands, such as `cat`. A script can still read the files.
- A permitted search can show lines of a secret file: `grep -r KEY .` shows lines of `.env`, and `grep -r KEY ~` shows lines of files in `~/.ssh`. In Pi, the tool `grep` excludes the `.env` files only if the model gives no glob. In Antigravity, the tool `grep_search` always excludes them. A glob that does not clearly aim at a secret folder is permitted, for example `.config/**` or `id_*` from `~` (ADR-38).
- The rules also block the tools that edit and write files. The owner must make a `.env` file.
- Programs can still use their own files. For example, `git` can use the SSH keys, and the app of the owner can read `.env`.
- In Codex, the protection operates only after the owner trusts the hook. `codex exec` gives no message if the hook is not trusted. Text that an agent types into an open shell is not examined.
- In Codex, Pi, and Antigravity, the arguments of MCP tools are not examined.
- In Pi, the owner can still give a file to the model with `@<file>` or a `!` command.

## Limits of the check of shell commands

The hook finds the usual forms of a command, not all of them. These forms pass:

- A script file, an editor such as `vim`, and code that `python3 -c` or a similar command starts in an unusual way.
- Other commands and options that write a file, for example `curl -D`, `wget -o`, and `rsync --remove-source-files`.
- The files in an archive with a full path or with `..`. The hook examines only the destination folder.
- A download or an archive with a destination that ends in an unknown variable (`curl -o "$f"`, `tar -C "$d"`), if the command runs in a free folder and the variable contains a path to a different folder.
- A `cd` in a shell function. The hook uses it also for the commands after the function.
- A command in a variable (`eval "$X"`), or a `$(...)` that contains a second `$(...)` in double quotes.

The hook also does not know if a `cd` fails.

## Limits in Pi

- The limits operate only if Pi loads our extension. With `--no-extensions`, or if the owner disables the extension, there are no limits.
- If the extension cannot ask the owner (print mode and JSON mode), it blocks each call that needs a question.
- The guard does not examine tools of other extensions and of MCP servers. Claude Code has the same limit. The built-in tools that a `codemode` script calls are examined.
- Commands that the owner enters with `!` are not examined.
- A different extension can change a tool call after our check.
- The guard refuses the `powershell` tool, because it cannot read such commands.
- If the guard cannot run, there are no limits. The session gets a warning (M2).

## Limits in Antigravity

- The guard operates in the Antigravity CLI (`agy`) 1.6.1 and later. The Antigravity app and IDE read the same files, but we did not test them.
- Each built-in sub-agent is a worker. The owner approves its start, also for a sub-agent that only does research, because the hook does not know the type of a sub-agent.
- If the hook needs more than 10 seconds, or if the guard cannot run, Antigravity permits the call (ADR-43). The model gets a warning at the start of the session, with the command that repairs the setup.
- The search tools `grep_search`, `find_by_name`, and `list_dir` are not in the documentation of Antigravity. The guard uses the names and arguments from the program `agy` 1.6.1. A different search tool of `agy`, with no argument that excludes files, is not examined (ADR-44).
- The guard does not examine MCP tools, browser tools, and tools of plugins.
- Antigravity has no line for the user at the start of a session. The model tells the owner about a new version (see U12) and about a guard that does not operate.

## Update check

When a Claude Code, Codex, or Pi session starts, the user sees one line if a newer version of this setup exists. In Codex, the line appears below the first message of the user. Antigravity has no such line (U12).

```
inadarei's Claude Code Setup 1.1 is available (you have 1.0). Update: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh
```

| ID | Requirement |
|---|---|
| U1 | The line appears in each new or resumed session until the user installs the update. After the update, it does not appear again. |
| U2 | There is no more than one request in 3 hours. After a failed request, the next one is possible after one hour. The sessions between two requests use the saved result. If the installer saves a different version, it deletes this result, and the next session can send a request. |
| U3 | The check never installs an update. |
| U4 | The check never blocks a session. In Pi, it runs in the background and does not delay the start. In Codex, it can delay the first answer. It waits for the network for a maximum of 2 seconds. An error gives no output. If an earlier check found a newer version, its line still appears. |
| U5 | **Privacy:** The request is a plain GET of the file `VERSION` on GitHub, with a generic `User-Agent`. It contains no data about the user, the project, or the installed version. As with each request, GitHub sees the IP address. |
| U6 | **Off switch:** With the environment variable `CLAUDE_CODE_SETUP_NO_UPDATE_CHECK=1`, there is no request and no line. In Pi, the same applies to `pi --offline` and `PI_OFFLINE=1`. |
| U7 | A worker (`AGENT_ROLE=worker`) does no check. Pi also does no check in print mode and JSON mode, because it cannot show the line. |
| U8 | Claude Code, Codex, Pi, and Antigravity each have their own installed version, saved result, and request limit. Each one operates without the other. |
| U9 | In an interactive Claude Code or Codex session, the model also gets a note: "Tell the owner once, at the start of your first reply: " and the text of the line. It gets this note at most one time on each local calendar day, and only at a session start at 11:00 local time or later. A session before 11:00 does not use up the day. |
| U10 | The check saves the date of the note before it gives the note. If it cannot save the date, it gives no note. A damaged date means "not told today", and it does not reset the saved result or the request limit. |
| U11 | `claude -p`, `codex exec`, `agy -p`, Pi, and workers get no note. If the check is not certain that a session is interactive, it gives no note. |
| U12 | In Antigravity, there is no line. An interactive session gets only the note of U9, with the same limits. A built-in sub-agent gets nothing. |

The file `VERSION` contains the version of the setup, for example `1.0`. We raise it only for a change that users must know about, not for each merge.

## Worker cleanup (Herdr)

In Herdr, a hook of the lead removes the terminals of finished workers. Nobody approves a removal. A session removes only its own workers. The workers of all runtimes are removed, but only a lead in Claude Code starts the cleanup: the refresh reads only the data of `hc`, not the runtime. To stop it, set `CLAUDE_CODE_SETUP_NO_WORKER_CLEANUP=1`. See ADR-45.

### Labels

| ID | Requirement |
|---|---|
| WC1 | Directly after a worker makes its worktree, it labels its terminal: `hc label $HC_TERMINAL_ID branch=<branch>`. A worker with more than one branch separates them with commas. A research worker has no branch: at the start, it sets `branch=none reviewed=0`. |
| WC2 | After the lead reads the final report of a `branch=none` worker, it sets `hc label <terminal> reviewed=1`. Before it sends a new task to that worker, it sets `reviewed=0`. If the lead forgets, the worker stays. |
| WC3 | A worker with no `branch` label stays. A label with an empty part (for example `,`, `a,,b`, or `a,`) or a branch name that Git does not accept also keeps the worker. The owner removes old workers manually. |

### When a worker is finished

| ID | Requirement |
|---|---|
| WC4 | A worker is finished only if all of these are true: its parent is exactly the `HC_TERMINAL_ID` of the lead whose hook started the refresh; its address has no `machine/` prefix; its status is `done` for 10 minutes or more. Also, one of these is true: **(a)** each branch is merged (WC5), each worktree of the branch (if one exists) has no uncommitted change and no file that Git does not track, also if the Git settings hide them, and each worktree, the local branch, and `origin/<branch>` have no commit that is not on the default branch, because a branch name can be used again; or **(b)** its labels are `branch=none` and `reviewed=1`. All other workers stay: the workers of a different lead, and each worker whose address or parent has a `machine/` prefix. The program runs `git` only on the computer of the lead. |
| WC5 | The only evidence of a merge: after `git fetch`, the history of `origin/<default>` contains `Merge pull request #<n> from <owner>/<branch>`. The branch must be exact (`own-block` is not `own-block-2`), and the owner comes from the URL of `origin`. A branch tip that the default branch contains is not sufficient. A squash merge, a rebase merge, or no network means "not merged". The default branch comes from `git symbolic-ref refs/remotes/origin/HEAD`, or is `main` if that fails. The fetch must include each branch of the worker, also if the fetch settings of the clone do not: if `git ls-remote origin refs/heads/<branch>` shows the branch, the program fetches `+refs/heads/<branch>:refs/remotes/origin/<branch>`. A branch that is not on the remote is correct. |
| WC6 | The program examines each worker in its own repository: the `cwd` from `hc get <t> --json`. That is the main repository, not the worktree, so the program finds the worktree from the branch with `git worktree list --porcelain`. If the `cwd` is not in a Git repository, the worker stays. |
| WC7 | Stranded: the merge commit is on a different remote branch, but not on the default branch. The worker stays, and the note warns: "merged into `<branch>`, not on `<default>`". |

### Removal

| ID | Requirement |
|---|---|
| WC8 | Directly before it removes a worker, the program examines it again (WC4). After these Git checks, it reads the terminal one more time. If the status, `status_ms`, the parent, the `cwd`, or the labels changed, the worker stays. Then it runs `hc kill` and `hc rm`. It never removes a worktree: the note gives `git worktree remove <path>` for each one. It never uses `gh`. If `hc` or `git` fails, it removes nothing. |

### Hook, refresh, note, and errors

| ID | Requirement |
|---|---|
| WC9 | The hook is a `UserPromptSubmit` hook of the lead. It reads only the saved result and adds less than 50 ms. The test permits 500 ms, because parallel tests load the computer; it shows that the hook does not wait for a slow `git`. It never runs `git` or `hc` and never waits for the network. It does nothing for a worker (`AGENT_ROLE=worker`), without `hc` in `PATH` or `HC_TERMINAL_ID`, or with the off switch. If the result is older than 15 minutes and no refresh runs, it starts one refresh in the background, with no input, no output, and no terminal. |
| WC10 | The refresh runs `git fetch`, `hc ls`, and the checks, removes the finished workers, and saves the result in one atomic step. It can never ask or wait for input: `GIT_TERMINAL_PROMPT=0`, SSH in batch mode with a connection time limit, a time limit for each command, and 30 seconds for the full refresh. A lock older than 2 minutes has no effect. |
| WC11 | The next prompt of the lead gets a short note (`additionalContext`): the removed workers, each with its `git worktree remove` command, and the stranded branches. Each event comes one time. The note is not a question, and the lead does not ask the owner. The reasons why workers stay go only into the log. Each lead has its own saved result, lock, list of given events, and note, so two leads never mix their notes. |
| WC12 | Errors never disturb the owner. The hook and the refresh have no error output, always exit with 0, and never put an error in the note. A failed refresh keeps the last good result and waits 15 minutes, then 1 hour, then 4 hours at most. A refresh that succeeds clears the wait. A saved result that is damaged, unreadable, or of a different version is the same as no result. A failure to write the result has no effect. |
| WC13 | The log is `~/.claude/claude-code-setup/workers.log`, at most 100 KB. The program deletes the oldest part first. There is one line for each removal, for example `removed <name> (<terminal>), branch <branch> merged into <default>`. The log contains only names, terminals, branches, and reasons: no tokens, no values of environment variables, and no file contents. The saved result (`workers-<id>.json`), the list of given events (`workers-told-<id>.json`), and the lock (`workers-<id>.lock`) are in the same folder. `<id>` is the `HC_TERMINAL_ID` of the lead. If it contains a character that is not a letter, a digit, `.`, `_`, or `-`, the hook does nothing. |

## Installer

### Destinations

The installer writes only for a tool whose configuration folder exists.

| Tool | Destination | What the installer does |
|---|---|---|
| Claude Code | `~/.claude/CLAUDE.md` | Asks, then changes only our block |
| Claude Code | `~/.claude/hooks/guard.py` | Replaces |
| Claude Code | `~/.claude/hooks/update_check.py` | Replaces |
| Claude Code | `~/.claude/claude-code-setup/guard.sh` | Replaces |
| Claude Code | `~/.claude/hooks/workers.py` | Replaces |
| Claude Code | `~/.claude/claude-code-setup/version` | Replaces |
| Claude Code | `~/.claude/settings.json` | Asks, then adds only our entries |
| Codex | `~/.codex/AGENTS.md` | Asks, then changes only our block |
| Codex | `~/.codex/worker.config.toml` | Asks, then replaces |
| Codex | `~/.codex/hooks/guard.py` | Replaces |
| Codex | `~/.codex/hooks/update_check.py` | Replaces |
| Codex | `~/.codex/claude-code-setup/guard.sh` | Replaces |
| Codex | `~/.codex/claude-code-setup/version` | Replaces |
| Codex | `~/.codex/rules/claude-code-setup.rules` | Replaces |
| Codex | `~/.codex/config.toml` | Asks, then changes only the necessary settings |
| Pi | `~/.pi/agent/AGENTS.md` | Asks, then changes only our block |
| Pi | `~/.pi/agent/claude-code-setup/guard.py` | Replaces |
| Pi | `~/.pi/agent/claude-code-setup/guard.sh` | Replaces |
| Pi | `~/.pi/agent/claude-code-setup/update_check.py` | Replaces |
| Pi | `~/.pi/agent/claude-code-setup/version` | Replaces |
| Pi | `~/.pi/agent/extensions/inadarei-claude-code-setup.ts` | Replaces |
| Antigravity | `~/.gemini/config/AGENTS.md` | Asks, then changes only our block |
| Antigravity | `~/.gemini/config/claude-code-setup/guard.sh` | Replaces |
| Antigravity | `~/.gemini/config/claude-code-setup/guard.py` | Replaces |
| Antigravity | `~/.gemini/config/claude-code-setup/update_check.py` | Replaces |
| Antigravity | `~/.gemini/config/claude-code-setup/version` | Replaces |
| Antigravity | `~/.gemini/config/hooks.json` | Asks, then adds or replaces only our hook set `inadarei-claude-code-setup` |
| Grok | `~/.grok/AGENTS.md` | Asks, then changes only our block |

- **Asks:** The default answer is "no". After "yes", the installer makes a backup first. It asks only if the file exists and is different.
- **Changes only our block:** See "Instructions in the home folder".
- **Replaces:** These files contain only our code or data. There is no question and no backup.
- If `$CODEX_HOME` is set, it replaces `~/.codex`. If `$PI_CODING_AGENT_DIR` is set, it replaces `~/.pi/agent`.

The hook set for `~/.gemini/config/hooks.json` contains the guard hook (`PreToolUse`), the start check, and the update check (`SessionStart`). If the file is not valid JSON, the installer changes nothing in it and reports it.

The entries for `~/.claude/settings.json` are: the guard hook, the start check, the update check (a `SessionStart` hook), the worker cleanup in Herdr (a `UserPromptSubmit` hook), the `deny` rules for secrets, and the variable `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS`.

The installer also removes the rules `Bash(sudo *)` and `Bash(brew *)` from `permissions.ask`, because the guard hook now does this function (ADR-33). It does this only if the new `guard.py` is installed and the hook has its entry.

### Instructions in the home folder

The user can have their own text in the same file. Our text is thus in one block between two marker comments, as in a project. The installer and the uninstaller change or remove only our text.

| The file | Installation or update | Uninstallation |
|---|---|---|
| Does not exist | Makes it with only our block. No question. | Nothing to do |
| Has our two markers | Changes only our text in the block. Lines of the user in the block move out of it, directly before it. | Removes only our text and the markers. Lines of the user in the block stay. |
| Has no text of ours | Keeps all of it, and adds our block at the end | Stays, and the summary names it as kept |
| Has our text without markers (version 1.3 and earlier) | Removes our lines, keeps all lines of the user in their sequence, and adds our new block at the end | Removes only our lines |
| Has damaged markers, or it is not certain which lines are ours | Asks to move the file to a backup and to install a new one (I18). After "no", changes nothing and reports it. | Changes nothing and reports it |

A comment line in the block contains a code for each of our lines. The program thus knows which lines are ours. If the block has no codes (a project with version 1.2 or 1.3), or if the file has no markers, the program downloads our old texts and compares the lines with the closest one. This applies to the home folder and to `AGENTS.md` in a project:

- A line is ours only if it is equal to a line that we installed. Spaces at the end of a line have no effect. If the user changed one of our lines, the changed line stays.
- If a code block of the user is adjacent to one of ours, nothing in this file changes, because it is not certain which lines are ours. Without codes, the same applies if less than two thirds of the old text is in the file, or if a download fails. The message gives the reason and the manual solution. The other files continue. At installation or update, the installer first offers a new file (I18).
- At installation or update, if the answer to this offer is "no" or if there is no terminal, the message for an uncertain result starts with `Warning:`, not with `Error:`, and says that the installer continues with the other parts. The exit status stays nonzero (I8). For a file without our two markers, the manual solution is: move the file away (`mv <file> <file>.old`), run the installer again, then copy your own lines from `<file>.old` to the end of the new file. If `<file>` is a symbolic link, the message names its target, so that the link stays. The uninstaller and the other errors do not change.
- If our text is the current one and complete, an update changes nothing and does not ask, also if the block contains lines of the user.
- Some empty lines at the positions of our text can change.

### Requirements

| ID | Requirement |
|---|---|
| I1 | The user can start the installer with `curl -fsSL <url> \| sh`. |
| I2 | The installer keeps all other settings and hooks of the user. In Claude Code, it removes only the two `ask` rules above. In Codex, it replaces old sandbox and approval settings, and it names each one before the question. |
| I3 | Before the question about a settings file or an instructions file, the installer shows a short list of the changes in plain words, not a diff. If lines of the user are between ours, it also shows which lines of the user stay. |
| I4 | If the installer cannot ask, it skips an existing file that needs a question. |
| I5 | A failed or damaged download does not change an installed file. If the download of the installer itself stops before the end, the installer does nothing. |
| I6 | If the installer cannot make a backup, it does not change the file. A backup never replaces an earlier backup. |
| I7 | If a destination is a symbolic link, the installer writes to its target and keeps the link. |
| I8 | If one operation fails, the installer continues with the other files. At the end, it exits with a nonzero status. |
| I9 | At the end, the installer lists the installed, skipped, and failed files. If there is nothing to do, it prints "Everything is up to date." |
| I10 | The installer does not make the main configuration folder of a tool. If it finds no tool, it tells the user. |
| I11 | The installer tells the user about each manual step. It shows the step for the trust in Codex only if it added a hook entry. |
| I12 | The installer never sets a permission mode for Claude Code, and it never changes `~/.claude/settings.local.json` or `~/.codex/rules/default.rules`. The installer prints no note about `settings.local.json`. |
| I13 | The user can remove the setup with `--uninstall`. See "Uninstallation". |
| I14 | The installer saves the installed version only if the download of `VERSION` contains a version number and no operation for that tool failed. If not, the earlier saved version stays. This applies separately to Claude Code, Codex, Pi, and Antigravity. |
| I15 | The first name of the Pi extension was `claude-code-setup.ts`. The installer removes this old file only if it is ours and the new file is installed correctly. If the old file is a symbolic link, the installer removes only the link. It names the removed file at the end. |
| I16 | Without `python3`, the installer can make a new instructions file, but it does not change one that exists. It says this. |
| I17 | A question accepts only `y`, `Y`, `n`, and `N`. Only Enter is the default, which is the capital letter in the prompt: `[N/y]` or `[Y/n]`. After all other input, also `yes` and `no`, the program prints "Please answer y or n." and asks the short question again. Before a correct answer, nothing changes. The end of the input is "no". This applies to the installation, the uninstallation, and `make release`. |
| I18 | If the installer cannot change an instructions file safely, and there is a terminal, it asks if it should move the file to a backup and install a new one. The question gives the real reason, but not the manual solution. For a symbolic link, it names the link and its target. The default is "no". This applies only to an uncertain result, a failed download of the old texts, damaged markers, and a file that is not UTF-8, for each instructions file in the home folder and for `AGENTS.md` in a project. Each other failure, and each other file (for example `CLAUDE.md` in a project), gives no question. If the new file cannot be made, there is no backup. If the replacement fails, the file does not change, and the summary names the backup. After "yes", the file is the same as after a first installation: only our block in the home folder, and also the heading and the section "About this project" in a project. The summary lists it as installed, names the backup, and tells the user to copy their own lines from the backup to the end of the new file. The file is then not a failure (I8). |

The hooks need `python3` and Claude Code 2.1.295 or later. The Codex part needs `python3` and the `codex` command. The Pi part and the Antigravity hooks need `python3`.

## Installation into a project

`installer.sh --project` adds the setup to the Git repository of the current folder. The user examines and commits the files. Each person who clones the repository then gets the instructions and the guard.

| File in the project | Contents | What the installer does |
|---|---|---|
| `AGENTS.md` | Our instructions in one block. In a new file, also the section "About this project". | Asks, then changes only our block |
| `CLAUDE.md` or `.claude/CLAUDE.md` | An import of `AGENTS.md` | Only if the file exists and does not load `AGENTS.md`: asks, then adds one line |
| `.claude-code-setup/guard.sh` | The launcher of the guard, for all tools | Replaces |
| `.claude-code-setup/guard.py` | The guard, the only copy in the project | Replaces |
| `.claude/settings.json` | The guard hook, the start check, and the "never read" rules | Asks, then adds only our entries |
| `.codex/hooks.json` | The guard hook and the start check | Asks, then adds only our entries |
| `.codex/rules/claude-code-setup.rules` | Our command rules that ask or forbid | Replaces |
| `.pi/extensions/inadarei-claude-code-setup.ts` | The extension | Replaces |
| `.agents/hooks.json` | Our hook set for Antigravity: the guard hook and the start check | Asks, then adds or replaces only our hook set |
| `.gitignore` | The line `.claude/worktrees/` | Only if Git does not ignore this folder: asks, then adds the line |

The installer asks only if the file exists.

| ID | Requirement |
|---|---|
| P1 | The destination is the top folder of the Git repository, also from a subfolder or a linked worktree. If there is no repository, or if the top folder is the home folder, the installer stops and changes nothing. |
| P2 | The installer changes nothing in the home folder, and it never commits. |
| P3 | An unknown option stops the installer with a short usage text. |
| P4 | The installer never removes text of the project in `AGENTS.md`. If such text is in our block, an update moves it out of the block. If it cannot change the file safely (for example, our markers are damaged), it offers a new file and a backup (I18). Without a "yes", it changes nothing in this file and reports it. |
| P5 | The section "About this project" contains only facts that the installer can find with certainty: the test command from a target `test` in the `Makefile`, or from the script `test` in `package.json`. |
| P6 | If `CLAUDE.local.md` or a `CLAUDE.md` in a folder above stops Claude Code from reading `AGENTS.md`, the installer shows a warning. The same applies to `AGENTS.override.md` for Codex and Pi. |
| P7 | If a download fails, if `python3` is missing, or if a destination leads out of the project, the installer changes nothing. |
| P8 | A backup is in the Git folder, in `claude-code-setup-backups/`. Git cannot commit it. |
| P9 | If Git ignores one of the new files, the installer shows a warning, because the team does not get this file. |
| P10 | At the end, the installer lists the files, the steps that each teammate does one time, and the next step: examine the changes and commit them. A second run prints "Everything is up to date." The same command updates the project. |
| P11 | The installer does not add the agent teams variable, the update check, or the worker cleanup, and it never changes `.claude/settings.local.json`. |
| P12 | If a user also has the installation in the home folder, there is only one question for each call, and the stricter answer wins. |
| P13 | A guard that cannot run never blocks a tool call in a project. This applies to: no `python3`, the `python3` placeholder of a Mac without the developer tools, a missing or damaged `guard.py` or `guard.sh`, a merge conflict, a crash, and a timeout. The teammate gets one warning when a session starts. A guard that operates refuses as before. |
| P14 | An update of a project from version 1.2, 1.3, or 1.4 replaces our old entries and then deletes our three old copies of `guard.py`. It deletes a copy only if it is ours and no entry names it. The question says that the new entries do not block. |
| P15 | After an installation or an update with new Codex entries, the installer tells the user that each teammate must trust the Codex hooks one more time. A later change of `guard.sh` or `guard.py` needs no new trust. |
| P16 | `guard.py` operates with Python 3.6 and later. |

### What operates from a project

| Function | Claude Code | Codex | Pi | Antigravity | Grok |
|---|---|---|---|---|---|
| Instructions | Yes | Yes | Yes | Yes | Yes |
| The lead cannot change code | Yes | **No** | Yes | Yes | No |
| The owner approves the start of a worker | Yes | Yes, for a direct command | Yes | Yes | No |
| Limits of a worker | Yes | Yes, but the sandbox is the one of the user (see below) | Yes | Yes | No |
| Agents do not read secrets | Yes | Yes | Yes | Yes | No |
| The user must trust first | The folder | The project and the hook | The project | Nothing in the CLI. The app: the folder | - |
| Also from a subfolder | **No**, only the instructions | Yes | **No**, only the instructions | Not checked | Yes |

### Limits of a project installation

- **Start folder:** Start Claude Code and Pi in the top folder of the repository. In a subfolder, they read the instructions, but not the guard.
- **Trust:** Without the trust, Codex and Pi do not load the guard. `pi -p` and `codex exec` do not ask for the trust. Claude Code asks in a terminal session, and `claude -p` runs the hooks without a question.
- **Codex:** There are no sandbox profiles in a project. The lead can thus change code. A worker uses the Codex settings of the user. With the default settings, it can write code, but `git commit` needs an approval, and it fails in `codex exec`. For the full function, the teammate also installs the setup into the home folder.
- **`python3`:** Each teammate needs it for the guard. Without it, the guard is off, and the teammate sees a warning at the start of each session. No tool call is blocked.
- **Worktrees:** A worktree or a branch from before the installation does not have the files. The guard is then off in that worktree. There is no warning, because the hook entries are also missing.
- **CI and cloud sessions:** A session without `AGENT_ROLE=worker` is a lead, and cannot change code. If a CI job or a cloud session must write code, set the environment variable `AGENT_ROLE=worker` for it. It then has the limits of a worker, for example no push to `main`. In print mode, Pi also needs `--approve` to load the files of the project.
- **The two installations together:** See ADR-36. The instructions are loaded two times: approximately 1,900 more tokens in each session.

## Uninstallation

`installer.sh --uninstall` removes the setup from the home folder. `installer.sh --project --uninstall` removes it from the Git repository of the current folder. The sequence of the two options has no effect. The uninstaller is in `installer.sh`. It downloads other files only if an instructions file has our text without codes (see "Instructions in the home folder").

The user sees this sequence:

1. **Summary:** For each step, the files that will be deleted, the file that will be renamed to a backup, and a short list of what is removed from a file. For an instructions file, it gives the number of our lines and of the lines of the user, and shows the first 10 lines of the user. It shows the lines in our block separately. Empty lines are not in these numbers. Then a list of what stays, and why. Nothing is changed. The summary tells the user to close open Claude Code, Codex, and Pi sessions first: an open session can still call a deleted script, and with an entry of version 1.5 or earlier, each tool call is then blocked.
2. **First question:** `Please confirm (you will be able to approve/deny individual steps) [Y/n]`. The default is "yes". "Yes" removes nothing, it only starts the steps. "No" ends the program.
3. **Steps:** One question for each step. The default is "no".
4. **Result:** The removed, kept, and failed items, with the backups, and the next steps.

### Steps

Parts that depend on each other are one step. If the user answers "no", or if the change of the settings fails, the scripts of this step stay.

| Place | Step | What it removes |
|---|---|---|
| Home | Claude Code: guard, update check, and worker cleanup | Our hook entries in `settings.json`. Then `hooks/guard.py`, `hooks/update_check.py`, `hooks/workers.py`, and the files in `claude-code-setup/`. |
| Home | Claude Code: "never read" rules | Exactly our `Read(...)` rules in `permissions.deny` |
| Home | Claude Code: "ask first" rules | The rules `Bash(sudo *)` and `Bash(brew *)` in `permissions.ask`, only if the installed `guard.py` is from version 1.0. That version added them. |
| Home | Claude Code: agent teams | `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS`, only if its value is "1" |
| Home | Codex: lead profile, guard, update check, rules, and worker settings | In `config.toml`: our hook entries, `default_permissions = "lead"`, and the profile `lead`. Then `hooks/guard.py`, `hooks/update_check.py`, `rules/claude-code-setup.rules`, the files in `claude-code-setup/`. `worker.config.toml` is renamed to a backup, with all changes of the user in it. |
| Home | Pi: guard and update check | The extension, also with its old name. Then the files in `claude-code-setup/`. |
| Home | Antigravity: guard and update check | Our hook set in `~/.gemini/config/hooks.json`. If no other key stays, the file is deleted after a backup. Then the files in `~/.gemini/config/claude-code-setup/`. |
| Home | Instructions, one step for each tool | Only our text in `CLAUDE.md` or `AGENTS.md`. If nothing of the user is in the file, the file is deleted. |
| Project | Claude Code: guard | Our hook entries in `.claude/settings.json`. Then `.claude/hooks/guard.py` of version 1.2 to 1.4. |
| Project | Claude Code: "never read" rules | As above, in `.claude/settings.json` |
| Project | Codex: guard and rules | Our entries in `.codex/hooks.json`. Then `.codex/rules/claude-code-setup.rules`, and `.codex/hooks/guard.py` of version 1.2 to 1.4. |
| Project | Pi: guard | The extension. Then the files in `.pi/claude-code-setup/` of version 1.2 to 1.4. |
| Project | Antigravity: guard | Our hook set in `.agents/hooks.json`. If no other key stays, the file is deleted after a backup. |
| Project | The shared guard | `.claude-code-setup/guard.sh` and `guard.py`, only if no entry and no extension uses them any more |
| Project | Instructions | Only our text in `AGENTS.md`. Lines of the project in our block stay. |

### Requirements

| ID | Requirement |
|---|---|
| X1 | Without a terminal, the uninstaller prints the summary, changes nothing, and exits with a nonzero status. No option skips the questions. |
| X2 | If nothing of the setup is installed, the uninstaller says this and exits with status 0. |
| X3 | The uninstaller never uses a backup as an input. A backup can be out of date. It works only from the current files. |
| X4 | Before it changes or renames a file, or deletes an instructions file, it makes a backup. Without a backup, it does not change the file. It never deletes or replaces a backup. |
| X5 | It deletes only files that are ours, and examines their contents for this. A different file with the same name stays, with its entry, and the summary names it. |
| X6 | If it deletes or renames a symbolic link, only the link goes, and the target stays. If it changes a file, it writes to the target and keeps the link. |
| X7 | It deletes a folder only if it is one of our `claude-code-setup` folders and it is empty. |
| X8 | All other settings, hooks, and rules of the user stay, also changes after the installation. It never changes `settings.local.json` or `rules/default.rules`. |
| X9 | It removes a list or an object from a JSON file only if our removal made it empty. The file itself stays. The exception is a `hooks.json` of Antigravity that contains no other hook set: it is deleted after a backup. |
| X10 | If one step fails, the other steps continue. The exit status is then nonzero. A second run completes the work. |
| X11 | After each step, also after "no" or a failure, no entry of our setup points to a missing script. |
| X12 | If a file that it does not change can start one of our scripts, for example `settings.local.json`, the scripts stay and the step fails. The message names the file. |
| X13 | In a project: it never commits, the backups go to the Git folder, and it stops if a path leads out of the project. It keeps the line in `.gitignore`, the import of `AGENTS.md`, and the section "About this project". |
| X14 | Home folder and project are independent. The result says if the other one is also installed. |
| X15 | It can remove the versions 1.0, 1.1, 1.2, and 1.3, and later ones. |
| X16 | It needs `python3`. If `config.toml` must change, it also needs the `codex` command. If an instructions file has our text without codes, it also needs the network. |
| X17 | It never removes text of the user from an instructions file. After an installation and an uninstallation, a file of the user is equal to the original. |

### What does not come back

- **Codex sandbox:** The installer replaced the old values of `sandbox_mode`, `[sandbox_workspace_write]`, `approval_policy`, and `approvals_reviewer`. The uninstaller does not restore them. `approval_policy`, `approvals_reviewer`, and `features.network_proxy` stay as they are. The summary names them, and tells the user which settings to set again. It also names the writable folders that get lost with the profile. After the removal, Codex uses its default sandbox, and an agent can then change the files of a project that the user trusts.
- **Old `ask` rules:** If a later version removed the rules `Bash(sudo *)` and `Bash(brew *)` from `permissions.ask`, they do not come back. After the removal, this setup does not ask before `sudo` and `brew`.
- **Instructions that an earlier version replaced:** Version 1.3 and earlier replaced the full instructions file after a question. That old text is only in the backup of that day. The uninstaller does not use it.
- **Rules that the user already had:** The uninstaller cannot know if the user had one of the "never read" rules, or the agent teams variable, before the installation. They are thus separate steps, and the summary says this.

## Releases

The owner makes a release with `make release`, but only for a change that users must know about. The push of the new `VERSION` starts the notices: users who have the update check see the line in their next new session, at most about 3 hours after the push. GitHub can also send the old file for about 5 minutes.

| ID | Requirement |
|---|---|
| R1 | `make release` raises the second number, for example 1.0 to 1.1 or 1.9 to 1.10. `make release VERSION=2.0` selects the number. An environment variable `VERSION` has no effect. |
| R2 | If the current `VERSION` has no tag, the default is to release it as it is. The first release is thus 1.0. |
| R3 | The new version must be higher than the last release. |
| R4 | A release starts only from a clean `main` that is equal to `origin/main`, with `gh` logged in. `make lint` must pass. The command does not run `make test`, because the owner runs the tests separately. |
| R5 | The command shows the versions and the changes, and asks. For the first release, it shows only the number of commits. The default answer is "no". Without a terminal, it stops. |
| R6 | A release is a commit that changes only `VERSION`, an annotated tag such as `v1.1`, and a GitHub release with generated notes. The first release has no such commit, and a short fixed note. |
| R7 | Before the push, each failure leaves the repository as it was. If the push fails, the command removes its own commit and tag, and no other work. It never forces a push. |
| R8 | If only the GitHub release fails, the command prints the command that completes it. |

## Out of scope

- Use in CI.
- Enforcement in Grok.

## Product decisions

These decisions are in force. Technical decisions are in [`architecture.md`](architecture.md).

| Date | Decision |
|---|---|
| 2026-12-14 | The installer installs the instructions for all tools that it finds, not only for the first one. |
| 2026-12-14 | The lead never writes code. In Claude Code, the hook refuses and does not ask. |
| 2026-12-14 | The approval uses the native prompt of each tool. In Claude Code, "Yes" is the selected answer when the prompt opens. The owner accepts this. |
| 2026-12-14 | Each usual session is a lead. The owner does not need a special command. |
| 2026-12-14 | There is no `ask` rule for `rm` or `git push`, because such a rule also stops workers. |
| 2026-12-15 | `AGENTS.md` has the sections "Engineering standards" and "Honest reports". The [Trail of Bits configuration](https://github.com/trailofbits/claude-code-config) gave the idea. It has no license, so we did not copy the text, but "Honest reports" is a close paraphrase of one of its paragraphs. |
| 2026-12-15 | The lead can write Markdown files and `tmp/`, but not `AGENTS.md` or `CLAUDE.md`. Git ignores `tmp/` in this repository. |
| 2026-12-15 | The installer adds entries to `~/.claude/settings.json` and never replaces the file. It removes only entries that earlier versions added. |
| 2026-12-15 | The installer replaces our own files with no question. It asks for files of the user. |
| 2026-12-15 | Agents do not read secrets by accident. This is on by default. |
| 2026-12-15 | The setup tells the user about a new version, but the user installs it. This is on by default and has an off switch. |
| 2026-12-15 | The owner makes releases with one command, `make release`. |
| 2026-12-21 | The setup never stops the work of the owner. The warning about a different machine is a separate note for the model, not a part of the question. |
| 2026-12-15 | The first official version is 1.0. All earlier states are prototypes. |
| 2026-12-15 | Claude Code and Pi ask the owner only if a command really runs `sudo` or `brew`, not if the words are text. |
| 2026-12-15 | The Pi extension has the name `inadarei-claude-code-setup.ts`, because Pi shows this name to the user. |
| 2026-12-15 | The setup can be installed into one project with `--project`. There is no agent command and no skill for it. |
| 2026-12-15 | Pi also shows the update notice, with its own saved version. |
| 2026-12-15 | Pi gets the same instructions and the same limits as Claude Code. The rules stay in one place, `guard.py`. |
| 2026-12-15 | Codex also protects the secrets and shows the update notice, both with hooks. The line can appear with the first message. |
| 2026-12-15 | In Claude Code, the hook also protects the secrets in shell commands. The `deny` rules stay as the first layer. |
| 2026-12-16 | A search of a project with a `.env` file must work. The guard refuses a recursive search only in a secret folder. |
| 2026-12-16 | The uninstaller asks one time after the summary (default "yes"), and then for each step (default "no"). |
| 2026-12-16 | The uninstaller never uses a backup as an input, because a backup can be out of date. The old Codex sandbox settings thus do not come back. |
| 2026-12-16 | In the instructions files of the home folder, the installer and the uninstaller change only our own text. The text of the user always stays. |
| 2026-12-16 | Text that the user writes into our block also stays. An update moves it out of the block. |
| 2026-12-16 | The model tells the owner about a new version, one time a day, at the first session from 11:00. The grey line stays in each session. |
| 2026-12-16 | A question accepts only `y`, `Y`, `n`, `N`, and Enter for the default. Other input asks again. Before, all other input was "no" without a message. |
| 2026-12-16 | If it is not certain which lines are ours, the program changes nothing in the file and gives the manual solution. |
| 2026-12-23 | The installer prints no note about `~/.claude/settings.local.json`. The uninstaller still examines this file (X12). |
| 2026-12-23 | At installation, an uncertain result for an instructions file gives a warning, not an error, because the installer installs the other parts. |
| 2026-12-16 | In a project, a guard that cannot run never blocks. Blocking is the worst result. The teammate gets one warning when a session starts. |
| 2026-12-16 | A project has one launcher `guard.sh` and one `guard.py` for all tools. We do not support Windows. |
| 2026-12-15 | `git merge --abort` and `git rebase --abort` stay refused for the lead, because they change files. |
| 2026-12-21 | The setup never stops the work of the owner. A part that is missing or cannot run gives a warning, and the tool call continues (ADR-43). |
| 2026-12-16 | `make test` can start the real Claude Code, with the same limits as Codex: temporary folders, a false model, a false key, no login, and no other network access. |
| 2026-12-15 | `make test` can start the real Codex, but only with temporary folders, a false model, no login, and no other network access. |
| 2026-12-21 | In Herdr, the setup removes the terminals of finished workers with no question. Only a merge commit on the default branch is evidence of a merge. The program never removes a worktree. Only a lead in Claude Code starts the cleanup. |
| 2026-12-21 | A session removes only its own workers: the parent must be exactly the `HC_TERMINAL_ID` of the lead. The workers of other leads and of other machines stay. |
| 2026-12-21 | Antigravity gets the guard with a hook, as Claude Code. Each built-in sub-agent of Antigravity is a worker, and the owner approves its start. |
| 2026-12-24 | The lead can write a Markdown file in the current folder of the session, also outside a Git repository (L3). This does not apply near an agent configuration folder, because the instructions and the settings of the agents are there. Delete and move do not change. Codex continues to ask. |
| 2026-12-24 | The guard also does not give L3 near the configuration folder in `$CLAUDE_CONFIG_DIR`, `$CODEX_HOME`, or `$PI_CODING_AGENT_DIR`. Antigravity has no such variable that we could find, so only `~/.gemini` applies. Outside a Git repository, L2 uses the current folder of the session, not the folder after a `cd`. |
| 2026-12-24 | The guard does not treat `~/.ssh/config` and `~/.ssh/known_hosts` as secret files. Each agent can read them, and a worker can edit them. The guard protects all other files in `~/.ssh` for all tools. In Claude Code, the guard hook thus also gets the Read, Grep, and Glob tools. There is no `deny` rule for `~/.ssh`, and an update removes the old rule `Read(~/.ssh/**)` (ADR-46). |
| 2026-12-25 | After an adversarial review of ADR-46: the update removes `Read(~/.ssh/**)` only if our guard hook covers Read, Grep, and Glob; it changes the matcher only if our entry contains only our hook; if not, the rule stays with a warning. The guard refuses edit tools on secret files for each role. The two exceptions use the letter case. Not treating `~/.ssh/config` as secret is a policy choice. |
| 2026-12-24 | The instructions do not prefer sequence diagrams. The model selects the diagram type that best shows the flow or structure. It adds a diagram only where the diagram helps the reader. |
| 2026-12-24 | `make test` runs the tests in parallel, because one run took about 25 minutes. The Python tests use pytest and pytest-xdist through `uv`, with no permanent dependency, and plain `unittest` if `uv` is missing. Each installer case is a process with its own folders. See [`testing.md`](testing.md). |
| 2026-12-25 | `tests/run.py` starts all tests with a temporary home folder and without the variables of agents. It records the real settings, hooks, and instructions files, the repository, and the tags before and after the run. Each change fails the run. |
| 2026-12-25 | The installer tests and the Python tests share one number of cores (`JOBS`). The versions of pytest and pytest-xdist are fixed. If `uv` cannot supply them, the run stops with its own error, and `PYTEST=0` selects `unittest`. |
| 2026-12-27 | If the installer cannot change an instructions file safely, it offers to move the file to a backup and to install a new one (ADR-47). The default is "no". The uninstaller does not change, and no backup is restored automatically. |
| 2026-12-28 | The guard does not ask before the start of a worker for a ponytail command that the owner typed in the session (L6a, ADR-48). `/ponytail-task-to-pr` starts a new review worker for each round, and a question for each one has no use. The owner rejected a time limit. The mark does not name the command: the owner decided that each of the 7 commands is sufficient. |
| 2026-12-28 | `make install` installs the current checkout into the home folder: `main`, a branch, a worktree, or changes that are not committed. It uses the variable `INSTALLER_REPO_RAW` (ADR-8). Without the variable, a local `installer.sh` installs the released files from GitHub. |
