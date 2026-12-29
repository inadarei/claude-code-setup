# For maintainers: make a release

Make a release only for a change that users must know about. After the push, users see the update notice in their next new session, at most about 3 hours later.

```sh
make release               # 1.0 -> 1.1
make release VERSION=2.0   # select the number
```

Run it on `main`, with no local changes and with `gh` logged in. It runs `make lint` but not the tests (run `make test` separately), shows the changes, and asks before it changes anything. If the push fails, it removes its commit and tag, and you can run it again.

`make test` runs all tests in parallel; [`docs/testing.md`](docs/testing.md) says how to run one file. It also starts the real Codex and Pi, if they are installed. They run in temporary folders with a false model, without a login or other network access, and cost nothing.
