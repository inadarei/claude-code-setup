"""Runs the tests in an isolated environment (docs/testing.md).

run.py [installer] [python [<file>...]]: the two parts at the same time. JOBS is the number of cores, and PYTEST=0 selects unittest.
run.py stop <pid> [<folder>]: stop all processes that <pid> started, or that use <folder>, and wait until they are gone.
"""
import glob, hashlib, os, shutil, signal, stat, subprocess, sys, tempfile, time

TESTS = os.path.dirname(os.path.realpath(__file__))
ROOT = os.path.dirname(TESTS)
PACKAGES = ("pytest==8.4.2", "pytest-xdist==3.8.0")
# Variables of agents and tools that can lead a test to real files.
REMOVED = ("AGENT_ROLE", "AI_AGENT", "ANTHROPIC_", "CLAUDE", "CODEX_", "GEMINI_", "GIT_", "HC_", "INSTALLER_", "JOBS", "MAKE", "MFLAGS", "OPENAI_", "PI_", "PYTEST", "TEST_BASE", "XDG_")
LIBRARY = "ast, base64, fcntl, fnmatch, glob, hashlib, http.server, json, pty, re, select, shlex, shutil, subprocess, tempfile, threading, unittest, urllib.request"
KEPT = ("PYTEST_ADDOPTS", "PYTEST_PLUGINS")
OURS = ("claude-code-setup/guard.*", "claude-code-setup/version", "hooks/**")
WATCHED = {  # the settings, hooks, and instructions files. Not the state files: open sessions change them.
    ("~/.claude", "CLAUDE_CONFIG_DIR"): ("CLAUDE.md*", "settings*.json*") + OURS,
    ("~/.codex", "CODEX_HOME"): ("AGENTS*.md*", "*.config.toml*", "config.toml*", "hooks.json*", "rules/**") + OURS,
    ("~/.pi/agent", "PI_CODING_AGENT_DIR"): ("AGENTS*.md*", "settings.json*", "extensions/**") + OURS,
    ("~/.gemini", None): ("*.md*", "settings.json*", "config/*.md*", "config/hooks.json*", "config/claude-code-setup/guard.*", "config/claude-code-setup/version"),
    ("~/.grok", None): ("AGENTS*.md*",),
}


def stop(root, folder=None):
    """Kill all processes that root started, with their process groups, also in other sessions, and all that use the folder. Wait until they are gone."""
    keep, end = {os.getpgid(root), os.getpgrp()}, time.time() + 10
    groups = set()
    while time.time() < end:
        ps = subprocess.Popen(["ps", "-A", "-o", "pid=,ppid=,pgid=,stat=,command="], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        rows = [line.split(None, 4) for line in ps.communicate()[0].decode("utf-8", "replace").splitlines()]
        rows = [(int(r[0]), int(r[1]), int(r[2]), r[4]) for r in rows if len(r) == 5 and not r[3].startswith("Z")]
        found, size = {root}, 0
        while len(found) != size:
            size = len(found)
            found |= {pid for pid, parent, _, _ in rows if parent in found}
        found |= {pid for pid, _, _, command in rows if folder and folder in command}
        groups |= {group for pid, _, group, _ in rows if pid in found} - keep
        found |= {pid for pid, _, group, _ in rows if group in groups}
        found -= {root, os.getpid(), ps.pid}
        if not found:
            return True
        for pid in found:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass  # it is already gone
        time.sleep(0.05)
    return False


def snapshot():
    """The real files that no test can change: {name: checksum}."""
    found = {}
    for (default, variable), patterns in WATCHED.items():
        for folder in {os.path.expanduser(default), os.environ.get(variable or "") or os.path.expanduser(default)}:
            found[folder] = os.path.isdir(folder)
            for path in {p for pattern in patterns for p in glob.glob(os.path.join(glob.escape(folder), pattern), recursive=True)}:
                found[path] = checksum(path)
    git = lambda *words: subprocess.run(("git",) + words, cwd=ROOT, env=dict(os.environ, GIT_OPTIONAL_LOCKS="0"), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout
    found["the commit of this repository"] = git("rev-parse", "HEAD")
    for line in git("for-each-ref", "refs/tags", "--format=%(refname) %(objectname)").decode().splitlines():
        found["the tag " + line.split()[0]] = line
    found["the changed files of this repository"] = git("diff", "HEAD", "--binary")
    for name in git("status", "--porcelain", "-z", "-uall").decode("utf-8", "surrogateescape").split("\0"):
        if name.startswith("??"):
            found[name[3:]] = checksum(os.path.join(ROOT, name[3:]))
    return found


def checksum(path):
    try:
        info = os.lstat(path)
        if stat.S_ISLNK(info.st_mode):
            return "link", os.readlink(path), checksum(os.path.realpath(path))
        if not stat.S_ISREG(info.st_mode):
            return info.st_mode
        with open(path, "rb") as f:
            return info.st_mode, hashlib.sha256(f.read()).hexdigest()
    except OSError as e:
        return e.errno


def environment(folder, base):
    env = {k: v for k, v in os.environ.items() if k in KEPT or not k.startswith(REMOVED)}
    for name in ("home", "tmp", "bin"):
        os.mkdir(os.path.join(folder, name))
    for name in ("hc", "gh"):
        path = os.path.join(folder, "bin", name)
        with open(path, "w") as f:
            f.write("#!/bin/sh\necho 'The tests do not start the real %s.' >&2\nexit 1\n" % name)
        os.chmod(path, 0o755)
    env.update({"HOME": folder + "/home", "TMPDIR": folder + "/tmp", "TEST_BASE": base, "PATH": folder + "/bin:" + env["PATH"], "PYTHONPYCACHEPREFIX": folder + "/bytecode"})
    return env


def pytest_command():
    """The command that starts pytest, or None for unittest. Get the packages before a test starts."""
    if os.environ.get("PYTEST") == "0" or not shutil.which("uv"):
        print("The Python tests use unittest: " + ("PYTEST=0." if os.environ.get("PYTEST") == "0" else "uv is not installed."))
        return None
    command = ["uv", "run", "--no-project", "--python", sys.executable] + [w for p in PACKAGES for w in ("--with", p)]
    if subprocess.run(command + ["python", "-c", "import pytest, xdist"], cwd=ROOT).returncode:
        print("Error: uv cannot supply %s. This is not a test failure: no test started.\nExamine the network, or use the standard library: PYTEST=0 make test" % " and ".join(PACKAGES))
        sys.exit(3)
    os.environ["UV_CACHE_DIR"] = subprocess.check_output(["uv", "cache", "dir"]).decode().strip()  # HOME changes
    return command[:2] + ["--offline"] + command[2:]


def remove(folder):
    for path, folders, _ in os.walk(folder):
        for name in folders:
            if not os.path.islink(os.path.join(path, name)):
                os.chmod(os.path.join(path, name), 0o700)  # some tests remove the permissions
    shutil.rmtree(folder, ignore_errors=True)


def interrupted(*_):
    raise KeyboardInterrupt


def main(words):
    parts = {"installer": "installer" in words, "python": "python" in words}
    files = [w for w in words if w not in parts] or sorted(glob.glob(TESTS + "/test_*.py"))
    cores = os.cpu_count() or 1
    jobs = os.environ.get("JOBS") or str(cores)
    if not (jobs.isdigit() and int(jobs)):
        sys.exit("JOBS must be a number from 1.")
    jobs = min(int(jobs), cores)
    both = parts["installer"] and parts["python"] and jobs > 1
    python_jobs = max(1, jobs // 3) if both else jobs
    installer_jobs = jobs - python_jobs if both else jobs

    pytest = pytest_command() if parts["python"] else None
    before = snapshot()
    folder = os.path.realpath(tempfile.mkdtemp(prefix="setup-tests-"))
    base = tempfile.mkdtemp(prefix=".run-", dir=TESTS)
    log_path, log, running, failed, status = folder + "/python.log", None, [], [], 0
    for name in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(name, interrupted)
    try:
        env = environment(folder, base)
        # The bytecode of the library, one time for all tests. The tests only read it.
        python, modules = (pytest + ["python"], LIBRARY + ", pytest, xdist.dsession, xdist.workermanage") if pytest else ([sys.executable], LIBRARY)
        subprocess.run(python + ["-c", "import " + modules], cwd=ROOT, env=env, check=True)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        queues = []  # (part, command) one after the other in each queue
        if parts["installer"]:
            queues.append([("the installer tests", ["sh", TESTS + "/installer_test.sh"])])
        if parts["python"]:
            log = open(log_path, "wb")
            print("The output of the Python tests: " + log_path, flush=True)
            if pytest:
                commands = [("the Python tests", pytest + ["pytest", "-v", "-p", "no:cacheprovider"] + (["-n", str(python_jobs)] if python_jobs > 1 else ["-p", "no:xdist"]) + files)]
            else:
                commands = [(os.path.relpath(f, ROOT), [sys.executable, f, "-v"]) for f in files]
            queues.append(commands)
        if jobs == 1:
            queues = [[c for q in queues for c in q]]
        running = [None] * len(queues)
        while any(queues) or any(running):
            for i, queue in enumerate(queues):
                if running[i] and running[i][1].poll() is not None:
                    name, process = running[i]
                    running[i] = None
                    if process.returncode:
                        failed.append("%s (exit status %d)" % (name, process.returncode))
                if not running[i] and queue:
                    name, command = queue.pop(0)
                    output = None if name == "the installer tests" else log
                    if output:
                        output.write(("%s\n" % name).encode())
                        output.flush()
                    process = subprocess.Popen(command, cwd=ROOT, env=dict(env, JOBS=str(installer_jobs)) if output is None else env, stdin=subprocess.DEVNULL,
                                               stdout=output, stderr=subprocess.STDOUT if output else None, start_new_session=True)
                    running[i] = name, process
            time.sleep(0.05)
    except KeyboardInterrupt:
        for name in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(name, signal.SIG_IGN)
        status = 130
        for name, process in filter(None, running):
            if name == "the installer tests":  # it prints its results, and removes its folder
                process.terminate()
                try:
                    process.wait(15)
                except subprocess.TimeoutExpired:
                    pass
    finally:
        if not all(stop(os.getpid(), f) for f in (folder + "/bin", folder + "/home", folder + "/tmp", base)):  # not the log: the owner can read it
            failed.append("some processes did not stop")
        if log:
            log.close()
            with open(log_path, errors="replace") as f:
                shutil.copyfileobj(f, sys.stdout)
        remove(folder)
        remove(base)
    after = snapshot()
    changed = sorted(name for name in set(before) | set(after) if before.get(name) != after.get(name))
    for name in changed:
        print("Error: a test, or another program, changed a real file: " + name)
    for name in failed:
        print("Failed: " + name)
    print("Stopped." if status else "The run failed." if failed or changed else "All tests passed, and no real file changed.")
    return status or bool(failed or changed)


if __name__ == "__main__":
    if sys.argv[1] == "stop":
        sys.exit(not stop(int(sys.argv[2]), *sys.argv[3:]))
    sys.exit(main(sys.argv[1:]))
