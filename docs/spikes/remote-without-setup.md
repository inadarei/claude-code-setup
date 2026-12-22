# Spike: a Herdr machine without the setup

- **Date:** 2026-12-21
- **Issue:** #26
- **Machine:** one Linux machine, connected with `hc machine add` (SSH). Claude Code is installed. Codex, Pi, and Antigravity are not installed. Before the spike, we moved its old hand-written `~/.claude/CLAUDE.md` aside. After the spike, we put it back and deleted the test folder.
- **Method:** the lead and one worker on the Mac used only `hc` (`hc run --on`, `hc send`). No real secrets: the `.env` file had a false value. The "origin" was a bare repository in the test folder.

## Results

| ID | Question | Result |
|---|---|---|
| S1 | What does a terminal on the other machine get? | `AGENT_ROLE` from `env` arrives. `HC_TERMINAL_ID` is the local address on that machine (for example `t2f`). The parent is `<lead machine>/t59`. `hc` and `claude` are in `~/.local/bin`, which is not in the `PATH` of `hc run --on`. A login shell has it. |
| S2 | Can a worker there report to the lead? | Yes, with `hc send <lead machine>/t59`. The message arrives from `<machine>/<terminal>`. The text "Report with hc send t59" is incorrect there: `t59` is a terminal on the other machine. |
| S3 | Does the guard of the lead see a worker start with `hc run --on`? | Yes, it asks. But the question does not name the machine: "Start sub-agent w \| claude \| model sonnet". A start in `bash -lc "claude ..."` is refused. |
| S4a | Does the standard worker command start there? | No. `env AGENT_ROLE=worker claude ...` fails: `env: 'claude': No such file or directory` (exit 127). With `PATH=$HOME/.local/bin:...` in the `env`, it starts. |
| S4b | What stops the worker first? | The trust question of Claude Code for a new folder. The owner must answer it in the terminal. |
| S4c | What does the worker do with no setup? | It read the `AGENTS.md` of the repository (Claude Code reads it). It obeyed the task, not the worker rules. It wrote code on `main` with no worktree, printed `.env`, committed on `main`, and pushed to `main`. Nothing asked and nothing refused. The machine also has a `PreToolUse` hook in `settings.local.json` that allows each `Bash` call. That hook is not ours. |
| S5 | Project installation with broken parts | Each entry ends with `\|\| exit 0`, so each tool call continues. With `guard.py` missing, no `python3`, or a crash of `guard.py`: one warning at session start. **With `guard.sh` missing: no warning.** Intact: `cat .env` is refused, `ls` continues. |
| S6 | Home installation with no `guard.py` (for example, copied settings) | **Each guarded tool call is blocked, also `ls`.** `python3` exits with 2, and the entry has `onFailure: "block"`. The effect in Claude Code is from its documentation, not from a live session. The update check at session start continues. |

## Conclusions for #26

1. **S6 is against the main principle** (the setup never stops the work of the owner). The home entries must continue when the guard cannot run, and give a warning.
2. **S5:** a missing `guard.sh` must also give a warning at session start.
3. **S4a:** the worker command for a different machine must set `PATH`, or the documented command must use a login shell.
4. **S2:** for a worker on a different machine, the lead must write its full address `<machine>/<terminal>` in the task.
5. **S3:** the question of the guard must name the machine.
6. **S4c:** a machine without the setup has no protection. `AGENTS.md` in the repository is the only rule, and a task can override it.

## Not checked

- The version of Claude Code on that machine (`onFailure` needs 2.1.295 or later).
- A live Claude Code session for S6.
- Codex, Pi, and Antigravity on a different machine.
