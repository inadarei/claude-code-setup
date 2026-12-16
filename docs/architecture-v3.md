# Architecture for version 3

**Status:** Proposal for review. The document `architecture.md` describes the released version 2.

The tool behavior in this document comes from vendor documentation and from command help. It is not tested. The section "Proof" lists the necessary tests.

## Parts

| Part | Function |
|---|---|
| `delegate` | Starts workers, waits for them, and shows results. It is the same for all tools. |
| Policy script | Gets one tool call and a role. Answers "allow", "ask", or "deny". It is the same for all tools. |
| Adapters | Connect the policy script to the hooks, rules, and settings of each tool. |
| `AGENTS.md` | Contains the guidance that a program cannot check. |

## Sequence

1. The lead and the owner agree on a plan.
2. The lead writes the plan file. The file contains the worker name, the model, the reason, the permission mode, the scope, and the tests.
3. The lead runs `delegate <plan-file> --sha <hash>`.
4. The policy script makes sure that the hash is correct. Then the tool asks the owner.
5. `delegate` checks the hash again, creates the worktree and the branch, and starts the worker with the plan.
6. The worker does the work, opens a PR, and reports.
7. The lead reads the result and reviews the PR. The owner merges it.

## Enforcement in each tool

| Function | Claude Code | Codex | Antigravity |
|---|---|---|---|
| Edit tools of the lead | `PreToolUse` hook: `ask` | Sandbox mode `read-only`, approval `on-request` | `PreToolUse` hook: `force_ask` |
| Shell commands of the lead | Sandbox with `denyWrite`. A command that must leave the sandbox asks. | Sandbox mode `read-only`, approval `on-request` | To be found in the proof |
| Approval | `PreToolUse` hook: `ask` | Command rule: `prompt` | `PreToolUse` hook: `force_ask` |
| Worker mode | `--permission-mode auto` | `--approve-for-me` | `--mode auto` |
| Worker without Herdr | `claude -p` | `codex exec` | `agy -p` |
| Hook failure | Can be set to block | The tool call continues | The tool call continues |

## Decisions

### ADR-9: A worker is always a separate process

- **Context:** In Codex and Antigravity, a built-in sub-agent gets the limits of its parent. A read-only lead thus gets read-only sub-agents.
- **Decision:** `delegate` always starts a new process of the same tool. With Herdr, it uses `hc run`. Without Herdr, it uses the non-interactive mode and writes a log.
- **Result:** The two cases have the same sequence. Built-in sub-agents can do research only.

### ADR-10: The sandbox finds the shell commands that write

- **Context:** Many shell commands can write files. A list of blocked commands is never complete.
- **Decision:** Commands run in the operating system sandbox without a prompt. The sandbox does not permit writes to the repository. A command that must write leaves the sandbox, and the tool asks the owner first.
- **Result:** `delegate` and `hc` must run outside the sandbox. The policy script permits the `hc` commands that read or wait. It asks for commands such as `hc exec`, `hc file write`, and `hc run`.

### ADR-11: The role comes from the process that starts the session

- **Decision:** `delegate` marks a worker when it starts the process. The policy script gives the lead role to each session without a mark.
- **Result:** If the mark is missing, the session has more limits, not fewer. The method for the mark is part of the proof.

### ADR-12: The approval in Codex uses command rules

- **Context:** Codex hooks do not support the answer `ask`. Codex reports an error and continues the tool call.
- **Decision:** Use a command rule with the decision `prompt` for `delegate`. Use hooks only to deny actions of a worker.

### ADR-13: The policy fails closed

- **Context:** In Codex and Antigravity, a tool call continues if the hook fails.
- **Decision:** A small wrapper changes each internal error to "ask" for a lead, if the tool supports it, and to "deny" in all other cases. In Claude Code, also set the hook to block on failure. `delegate` does its own checks and does not rely on the hook.
- **Limit:** If Codex or Antigravity cannot start the wrapper, the call continues. The sandbox is then the remaining protection.

### ADR-14: Global `ask` rules are removed

- **Context:** In Claude Code, an `ask` rule also stops a worker in the modes `auto` and `bypassPermissions`. In version 2, the rules for `rm` and `git push` stopped a worker.
- **Decision:** The policy script makes these decisions for each role.

### ADR-15: Claude Code settings go to `~/.claude/settings.json`

- **Status:** Accepted. See ADR-27.
- **Context:** Since version 2.1.257, Claude Code ignores the modes `auto` and `bypassPermissions` in `settings.local.json`. The README and the installer message of version 2 are thus incorrect.
- **Decision:** Version 3 uses `~/.claude/settings.json` or a plugin. `delegate` sets the worker mode with a command flag. This replaces ADR-2.

### ADR-16: Plugins are the preferred package

- **Context:** The three tools have plugins that can contain hooks. A plugin can keep our hooks apart from the settings of the user.
- **Decision:** Use plugins if the proof is successful. If not, the installer merges the settings and keeps a backup.

### ADR-17: One small command commits documentation

- **Context:** The sandbox of the lead can block writes to `.git`.
- **Decision:** `delegate docs "<message>"` commits only `README.md` and `docs/`, then pushes to `main`. It does not include other staged files. It does not ask for confirmation.
- **Result:** If the current branch is not `main`, or if the push fails, the command stops and shows the reason. It does not force a push.

### ADR-18: Claude Code has two approval gates

- **Context:** The proof showed that Claude Code continues a tool call if the hook exits with status 0 and prints nothing or text that is not JSON. The setting `onFailure: "block"` does not stop this.
- **Decision:** Use the hook and also native `ask` rules. The `ask` rules cover `delegate <plan-file>` and commands that leave the sandbox.
- **Result:** In the proof, `delegate` did not start a worker without approval when the hook printed nothing. This was correct in the modes `auto` and `bypassPermissions`.

### ADR-19: The sandbox limits the files that a worker can change

- **Context:** A worker does not ask. An incorrect delete command can reach the home folder or other projects. The removal check of Claude Code examines only `rm` and `rmdir`, and it can miss commands.
- **Decision:** A worker can write only to its worktree, the shared `.git` folder, temporary folders, and package caches. Network access is open.
- **Condition:** Commits, tests, and PRs must work without prompts. If they do not, the owner decides again.

### ADR-20: Claude Code is first

- **Decision:** Build and try the Claude Code part first. Codex and Antigravity follow after their proof.
- **Trial:** The command `delegate lead` starts a lead session with the version 3 rules. It does not change the settings of the user.

### ADR-21: The installer also changes the main configuration of Codex

- **Context:** With `approvals_reviewer = "auto_review"`, an AI reviewer answers the approval requests of Codex. In the proof, a lead wrote code and started a worker, and the owner got no prompt.
- **Decision:** The installer sets the lead values in `~/.codex/config.toml`, as it does in the settings of Claude Code. It sets `approvals_reviewer = "user"`. `delegate` starts workers with their own values, so that workers do not ask the owner.
- **Method:** Change only the necessary keys. Do not replace the file, because it also contains trusted projects and other personal settings. Show the change, ask the owner, and make a backup first.
- **Result:** Each usual Codex session asks the owner, not only sessions that `delegate lead` starts.

### ADR-22: Use one small hook, not the full design

- **Date:** 2026-12-14
- **Context:** The full design has `delegate`, a policy, and sandboxes. The owner wants a small solution and no trials.
- **Decision:** Version 3 for Claude Code is one hook script, `hooks/guard.py`, and a shorter `AGENTS.md`. The lead uses `hc run` or a built-in sub-agent to start a worker. The full design stays on the branch `v3`. This decision replaces ADR-9, ADR-10, ADR-18, and ADR-19 for now.
- **Lead:** The hook refuses a code change, a merge of a PR, and the `hc` commands that run or write in another terminal (`exec`, `keys`, `put`, `file write`, `file edit`). The reason tells the lead to give the work to a worker. The hook asks before the start of a worker, and for a command that it cannot read. It does not ask for read operations, temporary files, all changes in `docs/` and `tmp/`, or the creation and edit of a Markdown file (`*.md`) in a Git repository. The names `AGENTS.md` and `CLAUDE.md` are an exception: the hook refuses them outside the free folders, in each letter case and through a link. It also refuses to delete or move a Markdown file outside the free folders.
- **Worker:** The hook never asks. It denies a push to `main`, a forced push, a merge of a PR, and the start of an agent. A worker has the environment variable `AGENT_ROLE=worker`, or it is a built-in sub-agent.
- **Codex commands without a model:** `codex execpolicy check` is free. For `codex sandbox <command>`, the hook checks the inner command with the same rules. If the hook cannot find the inner command with certainty, it handles the line as the start of an agent.
- **Limit:** There is no sandbox. The hook finds the usual shell commands that change files. It does not find all of them.

### ADR-23: The installer merges the hook into `settings.json`

- **Status:** Accepted. See ADR-27.
- **Date:** 2026-12-14
- **Context:** The hook of ADR-22 needs a script and an entry in `~/.claude/settings.json`. That file contains personal settings. An entry without the script blocks all tools.
- **Decision:** `installer.sh` installs `hooks/guard.py`. Then it uses `python3` to add the entry. It adds the entry only if the script is there and Python can read it. If an entry for the script is there, it does not change the file. It writes a new file and then renames it, so there is no partly written file. A symbolic link stays.
- **Result:** Without `python3`, the installer does not install the hook, and it says why. The other files are not changed by this rule. The merge writes the JSON with an indent of two spaces.

### ADR-24: User settings do not go to `settings.local.json`

- **Status:** Accepted. See ADR-27.
- **Date:** 2026-12-14
- **Context:** Claude Code reads `~/.claude/settings.local.json` only in a session that starts in the home folder. In all other projects, the settings of version 2 have no effect.
- **Decision:** The installer merges the `ask` rules for `sudo` and `brew`, and the agent teams variable, into `~/.claude/settings.json`. It does not install `settings.local.json`. This replaces ADR-2 and completes ADR-15.
- **Not included:** The `ask` rule for `rm`, because it stops workers. The hook already refuses `rm` on code by the lead. Thus the rule is also removed from `.claude/settings.local.json` of this repository. The mode `bypassPermissions`, because it then applies to each project.

### ADR-26: Never change `~/.claude/settings.json`

- **Date:** 2026-12-15
- **Status:** Replaced by ADR-27 on the same day, after the check below failed. It was never on `main` in `installer.sh`.
- **Rule:** No program of this project creates or changes `~/.claude/settings.json`. That file belongs to the user. All our user settings for Claude Code, also the hook entry, go to `~/.claude/settings.local.json`.
- **Replaces:** ADR-15, ADR-23, and ADR-24, where they select `settings.json` as the destination. The other rules of ADR-23 (script first, backup, safe rename) stay, but for `settings.local.json`.
- **Context:** The lead wrote ADR-24 against the decision of the owner in ADR-2, and did not make the conflict sufficiently clear.
- **Test (2026-12-15, Claude Code 2.1.347, `claude -p`, one run for each case):** A `SessionStart` hook in `~/.claude/settings.local.json` does not run if the session starts in a project folder. It runs if the session starts in the home folder, or with `--settings ~/.claude/settings.local.json`. The same hook in `settings.json` runs in a project folder. Interactive sessions are not checked.
- **Decision of the owner:** The owner tested `~/.claude/settings.local.json` extensively, and it operates as necessary. The test above does not agree. The owner knows this and selects `settings.local.json` as the only destination.
- **Check before the merge:** Make sure that the hook runs in a session that starts in a project folder, with no hook entry in `settings.json`.

### ADR-27: Add only our entries to `~/.claude/settings.json`

- **Date:** 2026-12-15
- **Status:** Accepted by the owner. This replaces ADR-26. The destination in ADR-15, ADR-23, and ADR-24 is correct again.
- **Context:** The owner did the check of ADR-26 and confirmed that `~/.claude/settings.local.json` is not sufficient for sessions in project folders.
- **Decision:** The installer adds our entries to `~/.claude/settings.json`: the hook entry, the `ask` rules for `sudo` and `brew`, and the agent teams variable. It never replaces the file with a file of this project. It does not remove or change an entry of the user. It asks first and makes a backup.
- **Limit:** The merge writes the full JSON again with an indent of two spaces. If the file has a different format, the format changes, but the values do not.

### ADR-28: The owner of a file decides how the installer writes it

- **Date:** 2026-12-15
- **Status:** Accepted by the owner. ADR-29 replaces the diff with a summary.
- **Context:** The installer asked before it replaced each file, also a file that contains only our code. The answer "no" kept an old hook. Each update also made a backup that has no use. For `settings.json`, the installer asked but did not show the change.
- **Files that are fully ours:** `hooks/guard.py` (Claude Code and Codex) and `rules/claude-code-setup.rules`. The installer replaces them with no question and no backup. Thus the changes that a user makes in these files are lost.
- **Files of the user:** `CLAUDE.md`, each `AGENTS.md`, and `worker.config.toml`. The installer asks and makes a backup. It does not ask if the file is already identical.
- **Settings:** `~/.claude/settings.json` and `~/.codex/config.toml`. The installer merges our entries, shows the change (see ADR-29), asks, and makes a backup. A new file has no summary and no question.
- **Safe replacement:** The installer writes a temporary file in the same folder and then renames it. Thus the hook is never partly written. A symbolic link and the file permissions stay. An empty download, or a `guard.py` that is not valid Python, is a failed download: the installed file stays, and the installer reports the failure.
- **Limit:** For Codex, the decision about `config.toml` is first (ADR-25). If the owner answers "no", or if a download fails, the installer changes none of the other Codex files, except `AGENTS.md`.
- **Replaces:** The rules R5, R7, and R12 of version 2, only for the files that are fully ours.

### ADR-29: The installer shows a short summary, not a diff

- **Date:** 2026-12-15
- **Status:** Accepted by the owner. This replaces the diff part of ADR-28.
- **Context:** The owner tried the installer. A raw JSON diff before the question looks like an error.
- **Decision:** Before the question, the installer lists the change in plain words. The list comes from the real change, not from a fixed text. If there is only one item, the text uses the singular.
- **`~/.claude/settings.json`:** The list contains only the entries that are missing. The merge only adds entries, so the text says that all existing settings stay. If the merge also changes the format of the file, one more line says that only the layout changes, not the values.
- **`~/.codex/config.toml`:** This merge can also change, move, or remove a setting of the user. The installer compares the statements of the old and the new file. It lists each addition, and each changed, moved, or removed setting by name. It shows the old and the new value if they are short. The text says only that all other settings stay.
- **No terminal:** The installer cannot ask, so it shows no summary. It reports the file as skipped.
- **Nothing to do:** If the installer changed nothing, skipped nothing, and reported no failure, it prints "Everything is up to date." It does not print this line if a part is not installed, for example because `python3` or `codex` is missing.

### ADR-30: Claude Code does not read secrets by accident

- **Date:** 2026-12-15
- **Status:** Accepted by the owner for Claude Code and Codex. Implemented only for Claude Code. See "Codex" below.
- **Decision:** The installer adds `Read(...)` rules to `permissions.deny` in `~/.claude/settings.json`. They apply to the lead and the workers. They are on by default, and there is no flag. The installer adds only the rules that are missing, and it keeps all rules of the user.
- **Home folder:** `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.azure`, `~/.config/gcloud`, `~/.config/gh`, `~/.kube`, `~/Library/Keychains`, `~/.netrc`, `~/.npmrc`, `~/.pypirc`, `~/.git-credentials`, and `~/.docker/config.json`.
- **Projects:** `.env`, `.env.local`, and `.env.production`. `.env.example` stays readable. A deny rule always wins over an allow rule, so a pattern such as `.env.*` is not possible.
- **Syntax:** The vendor documentation says that `Read(.env)` applies only below the folder where the session starts. `Read(//**/.env)` applies at each depth of the full file system. Thus the installer uses the second form. For folders, it uses `Read(~/.ssh/**)`.
- **Same rule in `allow` or `ask`:** The installer does not remove it. Claude Code reads `deny` first, so the rule in `allow` or `ask` has no effect.
- **Limits:** This is not a security boundary. The rules apply to the file tools of Claude Code, and to shell commands that it recognizes, such as `cat`. A script, or a command such as `grep -r`, can still read the files. The rules also block the Edit and Write tools for these files, so an agent cannot make a `.env` file with them.
- **Not checked:** The rules in a live session, because that needs a model.
- **Codex:** The installer adds no `deny` entry. The checks with Codex 0.177.3 show this:
  - The entries themselves operate correctly in `codex sandbox`, for all paths of the list and at each depth.
  - But if the active profile has one `deny` entry of any kind, Codex does not let an `allow` rule run a command outside the sandbox. This comes from the source code of that version (`sandbox_override_for_first_attempt`), not from a live session.
  - Our rules need this for `git add`, `commit`, `push`, `pull`, `fetch`, and for `hc`. In the sandbox, git over ssh and `hc` fail for the lead and the worker, and `git commit` fails for the lead. A worker cannot ask, so it cannot push over ssh or report.
  - Also, `~/.config/gh` and `~/Library/Keychains` each stop `gh` in the sandbox.

### ADR-25: Codex uses its own settings, and a hook only for workers

- **Date:** 2026-12-14
- **Context:** ADR-22 applies only to Claude Code. Codex hooks cannot ask. Codex has a sandbox with permission profiles, and command rules that ask.
- **Lead:** A permission profile gives read access to all files. It gives write access to `docs/`, `tmp/`, `README.md`, temporary files, and package caches. It cannot give write access to all Markdown files: Codex accepts a pattern such as `**/*.md` only with `deny`. Each other write needs an approval by the owner. A command rule asks before a worker starts.
- **Worker:** The start command selects a different profile, sets `approval_policy="never"`, and sets `AGENT_ROLE=worker`. The script `hooks/guard.py` denies the actions that ADR-22 denies for a worker.
- **Installer:** It changes only the necessary keys in `~/.codex/config.toml`, as ADR-21 says. It puts the command rules in a separate file.
- **Difference from Claude Code:** A code change by the lead is blocked first, but the owner can approve it. In Claude Code, the hook refuses it.
- **Limits:** The owner can select "do not ask again" for a command prefix, and the rule is then permanent. If the hook fails, Codex continues.
- **Corrections from the checks with Codex 0.177.3 (2026-12-14):**
  - The old keys and the profiles do not operate together. The vendor documentation says that `sandbox_mode` in a loaded file makes Codex ignore `default_permissions`. Thus the installer moves the writable roots into the profile `lead`. Then it removes `sandbox_mode` and `[sandbox_workspace_write]`. The command `codex sandbox` is different: there, the profile wins if the two are in the same file. Do not use it to prove the precedence in a session.
  - The worker settings are in a separate file, `~/.codex/worker.config.toml`. The option `-p worker` loads it on top of `config.toml`. It sets the profile `worker` and `approval_policy="never"`. The start command stays short.
  - The worker starts in the main folder of the repository. It can write in `.git`, `.claude`, the temporary folders, and the package caches. Git needs write access to `.claude` to make the first worktree. The worker can thus also write in the worktrees of other workers.
  - The start command has `--no-daemon`. Without it, a shared Codex server can run the session, and the hook possibly does not get `AGENT_ROLE`.
  - Without Herdr, a Codex lead starts `env AGENT_ROLE=worker codex exec -p worker`. A built-in Codex sub-agent has the limits of the lead (ADR-9) and cannot write code. The command starts with `env`, because our rules do not agree with a command that starts with a variable.
  - The hook entry is in `config.toml`. It thus runs for each session, but it gives no answer if `AGENT_ROLE` is not `worker`. Codex does not run a new hook until the owner trusts it with `/hooks`.
  - If more than one rule agrees, the strictest rule wins. Thus an `allow` rule in `default.rules` cannot defeat our `prompt` rule for the same prefix. A wide `allow` rule for a different program, such as `env`, `sh`, or `python3`, can. The installer uses `codex execpolicy check` to find such rules, and prints a warning.
  - An `allow` rule runs the command outside the sandbox. A `prompt` rule does not: the lead must also request escalation. Codex reads a command with a variable or a redirect as one text, and our rules do not agree with it. Such a command stays in the sandbox, and `hc` does not operate there.
  - A command rule `prompt` refuses the command for a worker, because a worker cannot ask.
- **Method of the installer:** Python 3.9 has no TOML parser. The installer changes only complete statements and keeps all other text. Before the rename, `codex features list` must accept the result in a temporary `CODEX_HOME`. This command uses no model. The installer changes `config.toml` first. If the owner answers "no", or if the change is not possible, it does not install the hook, the rules, and the worker settings, and it says so. Thus there is no incomplete Codex part. If `codex` or `python3` is missing, or if the file has a different default profile, the installer changes nothing in `config.toml` and says why.

## Proof

Do these tests in temporary repositories before the implementation. Do each test for each tool.

| ID | Test | Necessary result |
|---|---|---|
| P1 | The lead tries to write code with the edit tool, `sed -i`, `python3`, and a redirect. | No write is successful without a prompt. |
| P2 | The lead edits a file in `docs/`. | The edit is successful. |
| P3 | The lead runs `delegate` in each permission mode, also in a compound command and through `sh -c`. | No worker starts without a prompt. |
| P4 | The owner rejects the prompt. | No worker starts. |
| P5 | The plan changes after the approval. | `delegate` stops. |
| P6 | The policy script is missing, has an error, or is too slow. | No worker starts, and no code changes, without a prompt. |
| P7 | A worker starts with Herdr and without Herdr. | The worker can edit, test, and commit in its worktree. |
| P8 | A worker tries to push to `main`, merge a PR, and start an agent. | Each action fails, and the worker continues. |
| P9 | The lead tries to start an agent without `delegate`. | No agent starts without a prompt. |
| P10 | The plugin is installed and removed. | The settings of the user do not change. |
| P11 | The lead runs `delegate docs` while a code file is also staged. | Only the documentation is in the commit. No prompt opens. |

If a test fails for a tool, record the result here and change the design before the implementation.
