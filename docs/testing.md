# Tests

This document says how to run the tests, how they run in parallel, and how they stay away from the real files of the owner.

## Commands

| Command | Function |
|---|---|
| `make test` | Runs all tests. The installer tests and the Python tests run at the same time. |
| `make test-installer` | Runs only `tests/installer_test.sh`. |
| `make test-python` | Runs only the Python tests. |
| `make test-python FILES=tests/test_guard.py` | Runs one Python file. For more files, write `FILES="<file> <file>"`. |
| `JOBS=1 make test` | Runs everything one by one: first the installer cases, then the Python tests. |
| `PYTEST=0 make test` | Runs the Python tests with the standard library (`unittest`), one file after the other. |

`JOBS` is the number of cores for the full run. The default, and the maximum, is the number of cores of the computer. `JOBS` and `PYTEST` operate with all these commands.

Do not start a test file directly with `python3`. The tests then run, but without the isolation and the check of the real files.

| Exit status | Meaning |
|---|---|
| 0 | All tests passed, and nothing real changed. |
| 1 | A test failed, or a real file, the repository, or a tag changed. |
| 3 | pytest is not available. This is not a test failure, and no test started. |
| 130 | The run was stopped, for example with Ctrl-C. |

## Structure

```mermaid
flowchart TD
    M[make test] --> R[tests/run.py]
    R --> A[Record the real files, the repository, and the tags]
    A --> E[Make a temporary HOME and a clean environment]
    E --> I[tests/installer_test.sh: two thirds of the cores]
    E --> P[Python tests: one third of the cores]
    I --> D[Remove the temporary folders]
    P --> D
    D --> B[Record again and compare]
    B --> X[Exit status]
```

- `tests/run.py` needs only `python3`. It shows the output of the installer tests immediately. The output of the Python tests goes to a log file. The program prints the path at the start, and the log at the end or after Ctrl-C.
- The installer gets most of the cores, because it has most of the work. With one core, the two parts run one after the other.

## Python tests

- `uv` gets pytest 8.4.2 and pytest-xdist 3.8.0 into its cache. The project has no permanent dependency. pytest 8.4 is the last version for the `python3` of macOS (3.9). The first run needs the network.
- `run.py` gets the packages before the first test. If this fails, no test starts, and the message says it. `PYTEST=0` does not need them. Without `uv`, the tests always use `unittest`.
- A worker of pytest imports each file, but runs only some of its tests. Thus a test must not use the result of another test, and `setUpModule` must make all that `tearDownModule` removes.
- If a subtest fails, pytest does not run the subsequent subtests of that test. `PYTEST=0` runs all of them.

## Installer cases

A case has this structure. `tests/cases.sh` has the functions.

```sh
begin 'the name of the case'; (
mkdir "$H/.claude"
run_notty
check 'exit 0' status_is 0
end) 2>&1 | collect &
```

- `begin` waits until fewer than `JOBS` cases run. It counts the processes that are alive. There is no token that a stopped process can lose.
- The case runs in a subshell. Its variables, functions, traps, and current folder do not go to other cases. Thus a function that more than one case uses must be outside the cases.
- `end` writes the numbers of passed and failed checks to a temporary file, and then gives the file its name. Only two whole numbers are a result. All other contents, and a missing file, are one failure.
- `collect` keeps the output in a file. The script prints the outputs in case order. If `collect` stops without a result, this is one failure, and the other cases continue.
- A case writes only to `$H`, to `$CASE_TMP`, or to a file with `$case_no` in its name. Files that more than one case reads are complete before the first of these cases starts, and are then read-only (`freeze`). A write to them fails. `copy_of` makes a copy that a case can change.

## Ctrl-C

`run.py` and `installer_test.sh` stop the processes that they started, the descendants of these processes, and the process groups that a descendant leads. When a command has finished, `run.py` forgets its process group, because the system can use the number again. No other process is stopped, also if it uses a file of the run. They wait until the processes are gone, and only then remove the temporary folders. If this is not certain, the folder stays, and the run fails and names it. The two programs use the same function (`run.py stop`).

## Isolation

`run.py` gives each test this environment:

| Resource | In the tests |
|---|---|
| `~/.claude`, `~/.codex`, `~/.pi`, `~/.gemini`, `~/.grok`, `~/.gitconfig` | `HOME` is an empty folder of this run. It is read-only, because all tests share it. A test that writes to a home folder must make its own. |
| `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `PI_CODING_AGENT_DIR`, `AGENT_ROLE`, `HC_*`, `GIT_*`, `XDG_*`, and other variables of agents and tools | Removed. |
| The real `hc` and `gh` | Programs with the same names that only fail are first in the `PATH`. |
| All files of a run | One new folder `/var/tmp/setup-tests-*`. Two runs in one checkout thus do not see each other. |
| Temporary files | `TMPDIR` is a folder in it. |
| Folders that must not be in a temporary folder | `TEST_BASE` is a different folder in it. The guard and the sandbox permit writes in `/tmp` and in `TMPDIR`, but not in `/var/tmp`. |
| This repository | The tests only read it. |
| The bytecode of the Python library | One new folder for the run. `run.py` fills it before the first test, and it is then read-only. Without it, the `python3` of macOS compiles its library again at each start in a new `HOME`. |
| The cache of `uv` | The real one. `uv` locks it, and only `uv` writes to it. The tests run offline. |

Each file also has its own isolation:

| File | Home folder and settings | Repository | Programs and network |
|---|---|---|---|
| `installer_test.sh` | `HOME` and `TMPDIR` for each case, from its first command. The installer also gets `CODEX_HOME` and `PI_CODING_AGENT_DIR` | A new one for each project case | Downloads are `file://`. Codex is a stand-in. Two cases use the real Codex, without a login or a session. |
| `test_agy.py` | New `HOME` in `TEST_BASE` | New, in `TEST_BASE` | Port 9 on this computer, which has no server. |
| `test_claude.py` | New `HOME` and `CLAUDE_CONFIG_DIR` | New, in `TEST_BASE` | The real Claude Code, with a false model on a free port, a false key, and a dead proxy. |
| `test_codex.py` | New `HOME`; new `CODEX_HOME` for each live test | New, in `TEST_BASE` | The real Codex, with a false model on a free port, no login, and a dead proxy. |
| `test_guard.py` | New `HOME` in `TEST_BASE` | New, in `TEST_BASE` | The guard only examines the commands. No command runs. |
| `test_launcher.py` | New `HOME` for each home folder | New for each project | None. Codex is a stand-in. |
| `test_pi.py` | New `HOME` with the agent folder in it | New, in `TEST_BASE` | The real Pi, offline, with a false model on a free port. `hc` is a stand-in. |
| `test_release.py` | New `HOME` for each test | A clone with a local origin for each test | `gh` is a stand-in. |
| `test_run.py` | New `HOME` for each test | New, with a copy of `run.py` and `cases.sh` | None. |
| `test_update_check.py` | New `HOME` for each test | None | A server on a free port. The `PATH` has only the necessary tools. |
| `test_workers.py` | New `HOME` for each test | New, with a local origin | `hc` is a stand-in. |

**Time limits:** each server uses port 0, so the system selects a free port. The limit of one installer run in the tests is 120 seconds, because it only finds a run that hangs. The other limits are in the test files. The common number of cores keeps the load near one process for each core.

## The check of the real files

Before and after each run, `run.py` records:

- in the real `~/.claude`, `~/.codex`, `~/.pi/agent`, `~/.gemini`, and `~/.grok` (and the folders in the variables): the settings, the hooks, the rules, the extensions, and the instructions files, with their backups
- the commit, the tags, and the changed files of this repository

The record does not follow symbolic links: it has the target name of a link, not the contents of the target. If a file cannot be read, or a Git command fails, there is no record, and the run fails.

If one of them is different after the run, the run fails and names it. The record has only checksums, and no contents go to the output. The state files of open sessions, such as `workers-*.json`, are not in the record, because these sessions change them at all times. If the owner changes a setting or edits this checkout during a run, the run also fails. Then run the tests again.
