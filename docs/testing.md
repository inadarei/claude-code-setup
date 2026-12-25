# Tests

This document says how to run the tests and how they run in parallel.

## Commands

| Command | Function |
|---|---|
| `make test` | Runs all tests. The installer tests and the Python tests run at the same time. |
| `make test-installer` | Runs only `tests/installer_test.sh`. |
| `make test-python` | Runs only the Python tests. |
| `make test-python FILES=tests/test_guard.py` | Runs one Python file. For more files, write `FILES="<file> <file>"`. |
| `JOBS=1 make test-installer` | Runs the installer cases one by one. The default is the number of processor cores. |
| `python3 tests/test_guard.py` | Runs one Python file without `uv`, one test after the other. |

If a test fails, the command continues with the other tests, and then stops with an error.

## Structure

```mermaid
flowchart TD
    M[make test] --> I[tests/installer_test.sh]
    M --> U{Is uv installed?}
    U -- yes --> X[pytest with xdist: one worker for each core]
    U -- no --> S[unittest: one file after the other]
    I --> C[One background process for each case, at most JOBS]
    C --> B[Output of each case in a file]
    B --> P[Output in case order, and the sum of the counts]
```

## Python tests

- `uv run --with pytest --with pytest-xdist` gets pytest into the cache of `uv`. The project has no permanent dependency. The first run downloads the packages.
- The tests use the `python3` of the `PATH`, as before.
- All files run in one pytest command. One pytest for each file would start 18 workers for each of the 9 files.
- A worker of pytest imports each file, but runs only some of its tests. Thus a test must not use the result of another test.
- The output of pytest comes when all its tests are complete, so that it is not between the installer cases.
- If a subtest fails, pytest does not run the subsequent subtests of that test. `python3 <file>` runs all of them.
- The tests stay plain `unittest`. Without `uv`, each file runs with `python3`.

## Installer cases

A case has this structure:

```sh
begin 'the name of the case'; (
mkdir "$H/.claude"
run_notty
check 'exit 0' status_is 0
end) 2>&1 | collect &
```

- `begin` waits until fewer than `JOBS` cases run. Then it makes the `HOME` of the case (`$H`) and its folder for temporary files (`$CASE_TMP`).
- The case runs in a subshell. Its variables, functions, traps, and current folder do not go to other cases. Thus a function that more than one case uses must be outside the cases.
- `end` writes the numbers of passed and failed checks. If a case stops before `end`, that is one failure.
- `collect` keeps the output in a file. The script prints the outputs in case order, each as soon as all earlier cases are complete.
- A case writes only to `$H`, to `$CASE_TMP`, or to a file with `$case_no` in its name. Files that more than one case reads are complete before the first of these cases starts, and do not change after that.
