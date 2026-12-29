# Installation

To install on your entire system (e.g. laptop) in your $HOME:

```sh
curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh
```

For one project and its team, go to the Git repository and run:

```sh
curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh -s -- --project
```

See [Install into a project](#install-into-a-project). To remove the setup, see [Uninstall](#uninstall).

# What This Is

A powerful and safe Claude Code setup (with best-effort support for Antigravity/Codex/Pi.dev, etc. as well) for experienced software engineers. 

<img width="1792" height="1008" alt="image" src="https://github.com/user-attachments/assets/9157522a-a585-4cee-b8e2-eb4297e5b605" />

## Key Principles / Why You Would Use It:

> " When agents act across systems, trust isn’t built on blind autonomy. It’s built on system-enforced boundaries, visibility into evidence, and clear accountability." - Rachel Kobetz, Chief Experience Officer, Salesforce

or more specifically: 

1. **Safety:** - Human is in charge, of all decisions, of the entire plan. AI has to ask questions, push back, and show you a concrete plan before anything changes
1. **Parallel work without chaos** - All code work happens in parallel, using sub-agents, exclusively in git worktrees. Lead agent only plans and researches.
1. **Context doesn't get lost.** Full documentation, always up to date. Documentation is updated as work progresses.
1. **Brevity in documentation is a virtue.**: "Save facts that change the next action rather than the whole conversation"
1. **Quality and Security Controls**: Hard block on letting Claude Code [read your secrets](https://github.com/inadarei/claude-code-setup/blob/main/docs/requirements.md#secret-files-that-agents-cannot-read) by accident. Engineering standards + verification of implementation and claims as guidelines. (Credit for inspiration to [TrailOfBits](https://github.com/trailofbits/claude-code-config))
1. **Separation of duties** The planner and the doer are separate. The main session stays focused on thinking and planning, and workers stay narrowly scoped to one task. That means less drift and fewer surprise edits.
1. **Token costs optimized**: Cheaper where it can be. Each worker gets a suggested model: Opus for hard work, Sonnet for routine
1. **Herdr integration**. Implementation with [Herdr](https://herdr.dev) is treated as first-class citizen
1. **Pluggable**: this setup plugs into existing setups and doesn't unnecessarily override or invalidate any current configuration, unless they conflict with the guardrails of this setup.
1. **Multi-harness**. CLAUDE Code is the focus, but AGENTS.md is generic and multiple coding harnesses have partial support for various features. More to come
1. **Ponytail support**: Run deep, multi-round code reviews with [Ponytail](https://github.com/DietrichGebert/ponytail), for example `/ponytail-task-to-pr`, without a guard prompt for each new review worker. All other workers still need your approval.


## Files Affected

The installer writes a file only if the configuration folder of the tool exists:

| Tool | Source | Destination |
|---|---|---|
| Claude Code | `AGENTS.md` | `~/.claude/CLAUDE.md` |
| Claude Code | `hooks/guard.py` | `~/.claude/hooks/guard.py` |
| Claude Code | `hooks/guard.sh` | `~/.claude/claude-code-setup/guard.sh` |
| Claude Code | `hooks/update_check.py` | `~/.claude/hooks/update_check.py` |
| Claude Code | `hooks/workers.py` | `~/.claude/hooks/workers.py` |
| Claude Code | `VERSION` | `~/.claude/claude-code-setup/version` |
| Claude Code | The hook entries, "never read" rules for secrets, and the agent teams variable | Added to `~/.claude/settings.json`. The installer also removes two old `ask` rules (see "The guard hook"). All other settings stay. |
| Codex | `AGENTS.md` | `~/.codex/AGENTS.md` (or `$CODEX_HOME/AGENTS.md`) |
| Codex | `codex/worker.config.toml` | `~/.codex/worker.config.toml` |
| Codex | `codex/claude-code-setup.rules` | `~/.codex/rules/claude-code-setup.rules` |
| Codex | `hooks/guard.py` | `~/.codex/hooks/guard.py` |
| Codex | `hooks/guard.sh` | `~/.codex/claude-code-setup/guard.sh` |
| Codex | `hooks/update_check.py` | `~/.codex/hooks/update_check.py` |
| Codex | `VERSION` | `~/.codex/claude-code-setup/version` |
| Codex | The lead profile and the two hook entries | Added to `~/.codex/config.toml`. All other settings stay. |
| Pi | `AGENTS.md` | `~/.pi/agent/AGENTS.md` (or `$PI_CODING_AGENT_DIR/AGENTS.md`) |
| Pi | `hooks/guard.py` | `~/.pi/agent/claude-code-setup/guard.py` |
| Pi | `hooks/guard.sh` | `~/.pi/agent/claude-code-setup/guard.sh` |
| Pi | `hooks/update_check.py` | `~/.pi/agent/claude-code-setup/update_check.py` |
| Pi | `VERSION` | `~/.pi/agent/claude-code-setup/version` |
| Pi | `pi/inadarei-claude-code-setup.ts` | `~/.pi/agent/extensions/inadarei-claude-code-setup.ts` |
| Antigravity | `AGENTS.md` | `~/.gemini/config/AGENTS.md` |
| Antigravity | `hooks/guard.sh` | `~/.gemini/config/claude-code-setup/guard.sh` |
| Antigravity | `hooks/guard.py` | `~/.gemini/config/claude-code-setup/guard.py` |
| Antigravity | `hooks/update_check.py` | `~/.gemini/config/claude-code-setup/update_check.py` |
| Antigravity | `VERSION` | `~/.gemini/config/claude-code-setup/version` |
| Antigravity | The hook set `inadarei-claude-code-setup` | Added to `~/.gemini/config/hooks.json`. All other hook sets stay. |
| Grok | `AGENTS.md` | `~/.grok/AGENTS.md` |

If a file exists, the installer does this:

- **`guard.py`, `guard.sh`, `update_check.py`, `workers.py`, `claude-code-setup.rules`, `inadarei-claude-code-setup.ts`, and the saved version:** It replaces them with no question and no backup. Do not change these files, because your changes are lost. If the download is empty or damaged, the installed file stays.
- **`settings.json`, `config.toml`, and `hooks.json`:** It shows a short list of what it adds, changes, or removes, and asks first. In `settings.json`, it adds entries and removes only the two `ask` rules of earlier versions. In `config.toml`, it can also change or replace old sandbox and approval settings. All other settings stay.
- **`CLAUDE.md` and `AGENTS.md`:** Your own text always stays. Our instructions are in one block between two marker comments, and the installer changes only our lines. If you have no block, it adds one at the end of the file. If the file has our text from version 1.3 or earlier, it removes only those lines and shows which lines of yours stay. Write your text outside the block. If you write in the block, an update keeps your lines and moves them out, directly before the block. If the installer cannot change the file safely, it offers to move it to a backup and to install a new one. You then copy your own lines from the backup.
- **`worker.config.toml`:** It asks before it overwrites the file. It does not ask if the file is already identical.

Answer each question with `y` or `n`. Enter is the default answer "no". If you answer `y`, the installer makes a backup first.

The installer does not set a permission mode. The file [`.claude/settings.local.json`](.claude/settings.local.json) sets `bypassPermissions`, but only for work in this repository. Earlier versions copied it to `~/.claude/settings.local.json`. Claude Code reads that copy only in a session that starts in the home folder. The installer does not change it. You can delete it.

## Install into a project

With `--project`, the installer adds the setup to the Git repository of the current folder, and changes nothing in your home folder. Then examine the changes and commit them. Each person who clones the repository gets the instructions and the guard. Run the same command again to update.

The installer never replaces your text. In `AGENTS.md`, it writes only one block between two marker comments. It asks before it changes a file that exists, and puts the backup in `.git/claude-code-setup-backups/`, where Git cannot commit it. The full list of files is in [`docs/requirements.md`](docs/requirements.md#installation-into-a-project).

**Each teammate** needs `python3`, and does this one time:

- **Claude Code** (2.1.295 or later): start it in the top folder of the repository, and trust the folder.
- **Codex:** trust the project. Then select "Trust all and continue" below "Hooks need review".
- **Pi:** start it in the top folder of the repository, and trust the project.
- **Antigravity:** the CLI (`agy`) needs no step. The Antigravity app loads the hooks only after you trust the folder.

The guard needs `python3`. If it cannot run on a computer, it does not block the agent: the teammate sees a warning when a session starts, and the guard is off for that session. After an update from version 1.4 or earlier, each teammate trusts the Codex hooks one more time.

**What teammates see:** Their usual session is a lead. In Claude Code, Pi, and Antigravity, it cannot change code and gives the work to a worker. Tell your team about this before you commit.

**CI and cloud sessions:** They are also a lead, and thus cannot change code. If a job must write code, set the environment variable `AGENT_ROLE=worker` for it. It then cannot push to `main`.

The limits:

- **Codex:** A project cannot contain the sandbox profiles. The lead can thus change code, and a worker needs your approval for `git commit`. The protection of secrets, the question before a worker starts, and the refusals for a worker operate. For the full function, also install the setup into your home folder.
- **Subfolders:** Claude Code and Pi load the guard only if you start them in the top folder.
- **Grok:** It reads only the instructions.
- **If you also have the installation in your home folder:** You get one question, not two. Update it with the usual command: an older version can ask two times in Pi. The instructions are loaded two times, which costs approximately 1,900 tokens in each session.

To remove the setup from a project, see [Uninstall](#uninstall). You can also revert the commit.

## The guard hook

The hook keeps the lead agent (your usual session) away from the code:

- It refuses a code change and the merge of a PR by the lead. Workers do the changes. The lead can create and edit Markdown files (`*.md`) in the repository, but not `AGENTS.md` or `CLAUDE.md`. It can change files in `docs/`, `tmp/`, and the temporary folders. This also applies to downloads and archives, for example `curl -o`, `wget`, `tar`, and `unzip`.
- It asks you before a worker starts. In Claude Code, it does not ask for the workers of a ponytail command (for example `/ponytail-task-to-pr`) that you typed in the same session.
- A worker cannot push to `main`, force a push, merge a PR, or start an agent.
- It asks you before the lead or a worker runs `sudo` or `brew`. It does not ask if the words are only text, for example in a commit message or a search. An unusual form of a command can pass without a question.

Earlier versions used the rules `Bash(sudo *)` and `Bash(brew *)` in `permissions.ask` for this. They also opened a prompt for text, so the installer removes them. If you have the rule `Bash(brew *)` or `Bash(sudo *)` in `permissions.allow` in `~/.claude/settings.json`, the hook does not ask for that command.

The hook prevents mistakes. It is not a security boundary, and unusual commands can pass ([the limits](docs/requirements.md#limits-of-the-check-of-shell-commands)). It needs `python3` and Claude Code 2.1.295 or later. Without `python3`, the installer does not install it. If the guard later cannot run, it blocks nothing: you see one warning when a session starts, with the command that repairs it. Open Claude Code sessions can get the hook immediately.

To remove the hook, see [Uninstall](#uninstall). After the removal, this setup does not ask before `sudo` and `brew` any more. To get a prompt, add your own `ask` rules.

## Secrets

In Claude Code, Codex, and Pi, the lead and the workers cannot read these files with the file tools, or with usual commands such as `cat`:

- **In your home folder:** `.ssh` (but agents can use `.ssh/config` and `.ssh/known_hosts`; only the guard protects `.ssh`, so if the guard cannot run, it has no protection), `.gnupg`, `.aws`, `.azure`, `.config/gcloud`, `.config/gh`, `.kube`, `Library/Keychains`, `.netrc`, `.npmrc`, `.pypirc`, `.git-credentials`, and `.docker/config.json`.
- **In each project:** `.env`, `.env.local`, and `.env.production`. An agent can read `.env.example`.

The limits:

- The rules prevent accidents. They are not a security boundary. A script, or an unusual shell command, can still read the files.
- A search of a project, such as `rg KEY .`, works also if the project contains a `.env` file. The result can contain lines of this file. A search in a secret folder such as `~/.ssh` is refused.
- Your app can still read `.env`. Tools such as `git`, `ssh`, and `gh` can still use their own files.
- An agent also cannot change these files with its Edit and Write tools. Make your `.env` file yourself.
- A `deny` rule always wins. If you have the same rule in `allow` or `ask`, it has no effect.
- In Codex, a hook does this. It operates only after you trust it (see "Codex"). It does not examine text that an agent types into an open shell.
- In Codex and Pi, the arguments of MCP tools are not examined.

To remove one rule in Claude Code, delete its line from `permissions.deny` in `~/.claude/settings.json`, for example `Read(~/.npmrc)`. The file tools can then read the file, but the guard hook still refuses shell commands such as `cat`. If you run the installer again, it shows the rule as missing and asks. The answer "no" keeps the file as it is, but then the installer also adds no other missing entry.

## Update check

When a Claude Code, Codex, or Pi session starts, you see one line if a newer version of this setup exists. In Codex, the line appears below your first message. The line contains the command for the update. Nothing is updated automatically. One time a day, in the first interactive Claude Code or Codex session from 11:00 local time, the agent also tells you about the update at the start of its first reply.

The check reads the file [`VERSION`](VERSION) from GitHub, not more than once in 3 hours. It sends no data about you, your project, or your version. If you are offline, it does nothing. Workers do not check.

If you use Herdr with other machines, the check also reads the version of this setup on each connected machine, one time a day in the background. The agent then tells you which machines have no setup or an old version. It never installs something there.

To turn the check off, set the environment variable `CLAUDE_CODE_SETUP_NO_UPDATE_CHECK=1`, for example in `env` in `~/.claude/settings.json`. For Codex and Pi, set it in your shell profile. `pi --offline` and `PI_OFFLINE=1` also turn the check off.

To remove only the check from Claude Code:

1. In `~/.claude/settings.json`, delete the `SessionStart` entry whose command contains `update_check.py`.
2. Delete `~/.claude/hooks/update_check.py`. In `~/.claude/claude-code-setup`, delete `version`, `update-check.json`, and `machines.json`, but keep `guard.sh`: it starts the guard.

To remove only the check from Codex, delete the `hooks.SessionStart` entry with `update_check.py` from `~/.codex/config.toml`. Then delete `~/.codex/hooks/update_check.py`, and the same three files in `~/.codex/claude-code-setup`.

To remove only the check from Pi, delete `~/.pi/agent/claude-code-setup/update_check.py`. The guard continues to operate.

If you run the installer again, it installs the check again.

## Worker cleanup in Herdr

In Claude Code with Herdr, the setup removes the terminals of finished workers. A session removes only its own workers: the workers of other leads and of other machines stay. It also removes a finished worker of a different runtime, if a lead in Claude Code started it. A worker is finished if its status is `done` for 10 minutes, the default branch contains the merge commit of its pull request, and its worktree has no work that is not merged. A worker without the label `branch` stays. The lead gets a short note with the removed workers and a `git worktree remove` command for each worktree. The setup never removes a worktree. The log is `~/.claude/claude-code-setup/workers.log`.

To turn the cleanup off, set the environment variable `CLAUDE_CODE_SETUP_NO_WORKER_CLEANUP=1`, for example in `env` in `~/.claude/settings.json`.

## Codex

Codex uses its sandbox and command rules. The installer lists the changes to `config.toml` and asks first. If you answer "no", it installs only `AGENTS.md` for Codex.

The lead (your usual session):

- It can read all files, but not the secret files (see "Secrets"). It can write only in `docs/`, `tmp/`, `README.md`, the temporary folders, the package caches, and the writable folders that you already had.
- For each other write, Codex must ask you. You can approve a code change. This is different from Claude Code, where the hook refuses it. Codex also asks for other Markdown files, because its profiles cannot permit `*.md`. The Claude Code hook permits them, but not `AGENTS.md` or `CLAUDE.md`.
- Codex asks you before it starts a worker or an agent. The rules refuse `gh pr merge` and `hc exec`, `hc keys`, and `hc put`.

A worker starts with `-p worker` and `AGENT_ROLE=worker` (see `AGENTS.md`). It never asks. It can write only in `.git`, `.claude` (which contains its worktree), the temporary folders, and the package caches. The hook refuses the same actions as for a worker in Claude Code.

**Manual step:** Codex does not run a new hook until you trust it. After the installation, start `codex` one time. It shows "Hooks need review". Select "Trust all and continue". Do this before you start a worker, because a worker stops at the same question.

If you already trust our hooks, a new version of `guard.py` or `guard.sh` needs no step. A new or changed hook entry needs the trust one time. After an update from version 1.5 or earlier, trust the hooks one more time.

Three limits:

- `codex exec` gives no message if a hook is not trusted. It continues without the hook.

- In some prompts, Codex has the option "don't ask again". This option writes a permanent rule to `~/.codex/rules/default.rules`. Do not select it for general commands such as `python3`.
- If the hook fails or is not trusted, Codex continues without it. Use branch protection on GitHub for strong protection of `main`.

To remove the Codex part, see [Uninstall](#uninstall).

## Pi

[Pi](https://pi.dev) gets the same limits as Claude Code: for the lead, for the workers, for `sudo` and `brew`, and for the secrets. Pi has no permission system, so our extension sends each tool call to `guard.py`. It needs `python3`. If the guard cannot run, the call continues and you see one warning.

After the installation, start Pi again, or enter `/reload`.

The first name of the extension was `claude-code-setup.ts`. The installer removes this old file after it installs the new one. A file of your own with this name stays.

The limits:

- With `pi --no-extensions`, there are no limits.
- In print mode (`pi -p`), Pi cannot ask you. The extension then blocks each call that needs a question, for example `sudo` and `brew`.
- The rules `Bash(brew *)` and `Bash(sudo *)` in `permissions.allow` in `~/.claude/settings.json` also stop the question in Pi. If you have only Pi, the question always appears.
- The guard does not examine the tools of MCP servers and of other extensions, or the commands that you enter with `!`.
- If `~/.pi/agent/AGENTS.override.md` exists, Pi reads it and ignores our `AGENTS.md`. If you have a `CLAUDE.md` in this folder, Pi ignores it after the installation.

To remove the Pi part, see [Uninstall](#uninstall).

## Uninstall

Close your open Claude Code, Codex, and Pi sessions first. Then run this command in a terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh -s -- --uninstall
```

For a project, go to its Git repository and run:

```sh
curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh -s -- --project --uninstall
```

It shows everything that it will remove and everything that stays, and asks you to confirm. Then it asks again for each step. The default answer for a step is "no". It makes a backup of each file that it changes or renames, and never deletes a backup. From `CLAUDE.md` and `AGENTS.md`, it removes only our instructions. Your own text stays, and the summary shows it. In a project, it does not commit: examine the changes and commit them.

Some things do not come back:

- **Codex sandbox:** The uninstaller does not read old backups, because they can be out of date. After the removal, Codex uses its default sandbox: an agent can then change the files of a project that you trust. If you had your own `sandbox_mode` or `[sandbox_workspace_write]`, set them again in `~/.codex/config.toml`. `approval_policy`, `approvals_reviewer`, and `features.network_proxy` stay as they are now.
- **Instructions that an earlier version replaced:** Version 1.3 and earlier replaced your `CLAUDE.md` or `AGENTS.md`. Find your old text in the backups adjacent to the file, for example `~/.claude/CLAUDE.md.backup.<date>`. Examine its contents before you use it.
- **"Never read" rules and agent teams:** If you had some of these settings before the installation, answer "no" for this step, or add them again.

**Without `python3`,** the command cannot change the settings files. Do this manually, in this sequence, because in version 1.5 and earlier, an entry without its script blocks the tools:

1. Claude Code: in `~/.claude/settings.json`, delete the entries with `guard.sh`, `guard.py`, `update_check.py`, and `workers.py`, and the rules in `permissions.deny` that you do not want.
2. Codex: in `~/.codex/config.toml`, delete the entries with `guard.sh`, `guard.py`, and `update_check.py`, `default_permissions = "lead"`, and all `permissions.lead` tables.
3. Pi: delete `~/.pi/agent/extensions/inadarei-claude-code-setup.ts` (in an early installation, `claude-code-setup.ts`).
   Antigravity: in `~/.gemini/config/hooks.json`, delete the key `inadarei-claude-code-setup`.
4. Only then delete the scripts: `guard.py` and `update_check.py` in `~/.claude/hooks/` and `~/.codex/hooks/`, `~/.claude/hooks/workers.py`, the folder `claude-code-setup` in `~/.claude`, `~/.codex`, `~/.pi/agent`, and `~/.gemini/config`, `~/.codex/rules/claude-code-setup.rules`, and `~/.codex/worker.config.toml`.
5. Delete the instructions in `~/.claude/CLAUDE.md`, and in `AGENTS.md` in `~/.codex`, `~/.pi/agent`, `~/.gemini/config`, and `~/.grok`: the block between the two marker comments, with the markers. Keep the lines that you wrote in the block. Version 1.3 and earlier have no markers: compare the file with [our old text](https://github.com/inadarei/claude-code-setup/blob/v1.3/AGENTS.md), and keep your own lines.

In a project, do the same with `.claude/settings.json`, `.codex/hooks.json`, `.agents/hooks.json`, and `.pi/extensions/`, and then delete our scripts: the folder `.claude-code-setup` (in version 1.4 and earlier, `guard.py` in `.claude/hooks/`, `.codex/hooks/`, and `.pi/claude-code-setup/`). In `AGENTS.md`, delete the block.

## For maintainers: make a release

Make a release only for a change that users must know about. After the push, users see the update notice in their next new session, at most about 3 hours later.

```sh
make release               # 1.0 -> 1.1
make release VERSION=2.0   # select the number
```

Run it on `main`, with no local changes and with `gh` logged in. It runs `make lint` but not the tests (run `make test` separately), shows the changes, and asks before it changes anything. If the push fails, it removes its commit and tag, and you can run it again.

`make test` runs all tests in parallel; [`docs/testing.md`](docs/testing.md) says how to run one file. It also starts the real Codex and Pi, if they are installed. They run in temporary folders with a false model, without a login or other network access, and cost nothing.

An early prototype is available at the [`prototype-1` tag](https://github.com/inadarei/claude-code-setup/tree/prototype-1).
