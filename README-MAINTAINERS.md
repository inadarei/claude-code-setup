# For maintainers

## Install the local version

```sh
make install                      # this checkout, also changes that are not committed
make -C <worktree> install        # a worktree
```

To go back, run `make install` on `main`, or use the usual `curl` command from [`README.md`](README.md). If the branch adds a hook, a file, or a setting, first run `sh installer.sh --uninstall` in the checkout of the branch (see [Uninstall](README.md#uninstall)), because the installer does not remove them.

Two limits: the path of the folder cannot contain a space. An instructions file from version 1.3 or earlier cannot be updated this way, because the installer looks for the old texts next to the folder and not on GitHub: use the usual `curl` command.

## Make a release

Make a release only for a change that users must know about. After the push, users see the update notice in their next new session, at most about 3 hours later.

```sh
make release               # 1.0 -> 1.1
make release VERSION=2.0   # select the number
```

Run it on `main`, with no local changes and with `gh` logged in. It runs `make lint` but not the tests (run `make test` separately), shows the changes, and asks before it changes anything. If the push fails, it removes its commit and tag, and you can run it again.

`make test` runs all tests in parallel; [`docs/testing.md`](docs/testing.md) says how to run one file. It also starts the real Codex and Pi, if they are installed. They run in temporary folders with a false model, without a login or other network access, and cost nothing.
