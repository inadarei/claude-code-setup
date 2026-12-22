#!/usr/bin/env python3
"""Worker cleanup in Herdr for claude-code-setup (ADR-45). Only the lead in Claude Code uses it.

hook: the UserPromptSubmit hook. It reads the saved result, gives a note one time for each event, and starts a refresh
in the background if the result is old. It never starts git or hc.
refresh: examines the workers, removes the finished ones (hc kill, then hc rm), and saves the result.

Both modes give no output for errors and always exit 0.
"""
import json, os, re, sys, time

FOLDER = os.path.expanduser("~/.claude/claude-code-setup")
LOG = os.path.join(FOLDER, "workers.log")
LEAD = os.environ.get("HC_TERMINAL_ID", "")  # the refresh gets it from the hook
STATE, TOLD, LOCK = (os.path.join(FOLDER, n % LEAD) for n in ("workers-%s.json", "workers-told-%s.json", "workers-%s.lock"))  # one set for each lead
VERSION = 1
FRESH = 15 * 60  # age of a result that needs a refresh
WAITS = (15 * 60, 3600, 4 * 3600)  # after 1, 2, 3 or more failed refreshes
LOCK_AGE = 120
DONE_FOR = 10 * 60
BUDGET = 30  # seconds for a full refresh
LOG_SIZE = 100 * 1024
REMOVED = "Removed worker "
MERGE = re.compile(r"Merge pull request #[0-9]+ from ([^/]+)/(.+)$")


class Failure(Exception):
    """hc or git failed: the refresh removes nothing more."""


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except Exception:
        return None
    return data if isinstance(data, dict) and data.get("version") == VERSION else None


def saved():
    """The saved result, or None if it is missing, damaged, or of a different version."""
    s = load(STATE)
    number = (int, float)
    if s and isinstance(s.get("checked"), number) and isinstance(s.get("next"), number) and isinstance(s.get("fails"), int) \
            and isinstance(s.get("events"), list) and all(isinstance(e, str) for e in s["events"]):
        return s
    return None


def told():
    t = load(TOLD)
    return [e for e in t["told"] if isinstance(e, str)] if t and isinstance(t.get("told"), list) else []


def write(path, data):
    """One atomic step. True if written."""
    temporary = "%s.%d.tmp" % (path, os.getpid())
    try:
        os.makedirs(FOLDER, exist_ok=True)
        with open(temporary, "w", encoding="utf-8") as f:
            json.dump(dict(data, version=VERSION), f)
        os.replace(temporary, path)
        return True
    except Exception:
        try:
            os.unlink(temporary)
        except OSError:
            pass
        return False


def running(now):
    try:
        return now - os.stat(LOCK).st_mtime < LOCK_AGE
    except OSError:
        return False


def on_path(name):
    return any(os.access(os.path.join(d, name), os.X_OK) for d in os.environ.get("PATH", "").split(os.pathsep) if d)


def hook():
    try:
        sys.stdin.read()
    except Exception:
        pass
    env = os.environ
    if env.get("AGENT_ROLE") == "worker" or env.get("CLAUDE_CODE_SETUP_NO_WORKER_CLEANUP") == "1" \
            or not on_path("hc"):
        return
    now, s = time.time(), saved()
    if (s is None or now - s["checked"] >= FRESH and now >= s["next"]) and not running(now):
        import subprocess
        subprocess.Popen([sys.executable, os.path.abspath(__file__), "refresh"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True, close_fds=True)
    if not s:
        return
    new = [e for e in s["events"] if e not in told()]
    if new and write(TOLD, {"told": s["events"]}):  # without the saved list, the note would come again
        note = "Worker cleanup in Herdr (information only, no action is necessary):\n" + "\n".join("- " + e for e in new)
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": note}}))


def log(lines):
    """Only names, terminals, branches, and reasons. The oldest part goes when the file is larger than LOG_SIZE."""
    try:
        os.makedirs(FOLDER, exist_ok=True)
        stamp = time.strftime("%Y-%m-%d %H:%M:%S")
        with open(LOG, "a", encoding="utf-8") as f:
            f.write("".join("%s %s\n" % (stamp, line) for line in lines))
        if os.path.getsize(LOG) > LOG_SIZE:
            with open(LOG, "rb") as f:
                f.seek(-LOG_SIZE // 2, 2)
                rest = f.read()
            with open(LOG + ".tmp", "wb") as f:
                f.write(rest[rest.find(b"\n") + 1:])
            os.replace(LOG + ".tmp", LOG)
    except Exception:
        pass


class Run:
    def __init__(self, now):  # only the workers of LEAD
        self.now, self.deadline, self.repos, self.events, self.lines = now, time.monotonic() + BUDGET, {}, [], []
        self.env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0", LC_ALL="C",
                        GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=5")

    def command(self, words, cwd=None, ok=(0,)):
        """The output of the command. A Failure if it fails, takes too long, or the time of the refresh is over."""
        import subprocess
        left = self.deadline - time.monotonic()
        if left <= 0:
            raise Failure("no time left")
        try:
            r = subprocess.run(words, cwd=cwd, env=self.env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, timeout=min(left, 20), universal_newlines=True)
        except Exception:
            raise Failure("%s %s did not run" % (words[0], words[1] if words[0] == "hc" else words[3]))
        if r.returncode not in ok:
            raise Failure("%s %s: exit %d" % (words[0], words[1] if words[0] == "hc" else words[3], r.returncode))
        return r.returncode, r.stdout

    def git(self, folder, *words, ok=(0,)):
        return self.command(["git", "-C", folder] + list(words), ok=ok)

    def get(self, address):
        info = json.loads(self.command(["hc", "get", address, "--json"])[1])
        if not isinstance(info, dict):
            raise Failure("hc get: no object")
        return info

    def repo(self, cwd):
        """The repository of the terminal, or None if the folder is not in a Git repository."""
        if not isinstance(cwd, str) or not os.path.isdir(cwd):
            return None
        code, out = self.git(cwd, "rev-parse", "--show-toplevel", ok=(0, 128))
        if code:
            return None
        top = out.strip()
        if top not in self.repos:
            self.repos[top] = Repo(self, top)
        return self.repos[top]

    def check(self, address, info):
        """None if the worker is finished (WC4). If not, the reason."""
        labels = info.get("labels") if isinstance(info.get("labels"), dict) else {}
        status = info.get("status")
        state = status.get("state") if isinstance(status, dict) else status
        if info.get("parent") != LEAD:
            return "parent %s is not this lead" % info.get("parent")
        if state != "done":
            return "status %s" % state
        if not isinstance(info.get("status_ms"), (int, float)) or self.now * 1000 - info["status_ms"] < DONE_FOR * 1000:
            return "done for less than 10 minutes"
        label = labels.get("branch")
        if not isinstance(label, str) or not label.strip():
            return "branch unknown"
        if label.strip() == "none":
            return None if labels.get("reviewed") == "1" else "research worker without reviewed=1"
        if not all(b.strip() for b in label.split(",")):
            return "branch label has an empty part"
        repo = self.repo(info.get("cwd"))
        if repo is None:
            return "cwd is not in a Git repository"
        for branch in branches(label):
            if self.git(repo.top, "check-ref-format", "refs/heads/" + branch, ok=(0, 1))[0]:
                return "branch name %s is not valid" % branch
            if (repo.owner, branch) not in repo.merges:
                into = repo.stranded(branch)
                if into:
                    event = "Warning: worker %s (%s) stays: branch %s merged into %s, not on %s." % (
                        info.get("name") or address, address, branch, into, repo.default)
                    if event not in self.events:
                        self.events.append(event)
                    return "branch %s merged into %s, not on %s" % (branch, into, repo.default)
                return "branch %s not merged into %s" % (branch, repo.default)
            repo.fetch(branch)
            for ref in ("refs/heads/" + branch, "refs/remotes/origin/" + branch):  # a name can be used again after an old merge
                if not self.git(repo.top, "rev-parse", "--verify", "--quiet", ref + "^{commit}", ok=(0, 1))[0] and \
                        self.git(repo.top, "log", "--format=%H", "-n", "1", ref, "--not", "origin/" + repo.default)[1].strip():
                    return "%s has commits that are not on %s" % (ref, repo.default)
            for tree in filter(os.path.isdir, repo.worktrees.get(branch, [])):
                if self.git(tree, "status", "--porcelain", "--untracked-files=normal", "--ignore-submodules=none")[1].strip():
                    return "worktree %s has uncommitted changes" % tree
                if self.git(tree, "log", "--format=%H", "-n", "1", "HEAD", "--not", "origin/" + repo.default)[1].strip():
                    return "worktree %s has commits that are not on %s" % (tree, repo.default)
        return None

    def work(self):
        terminals = json.loads(self.command(["hc", "ls", "--all", "--json"])[1])["terminals"]
        finished = []
        for t in terminals:
            address = t.get("address")
            if not isinstance(address, str) or "/" in address or t.get("parent") != LEAD:
                continue  # another computer, another lead, or not a worker (WC4)
            name = t.get("name") or address
            reason = "status %s" % t.get("status") if t.get("status") != "done" else self.check(address, self.get(address))
            if reason:
                self.lines.append("kept %s (%s): %s" % (name, address, reason))
            else:
                finished.append(address)
        for address in finished:  # WC8: examine it again directly before the removal
            info = self.get(address)
            name = info.get("name") or address
            reason = self.check(address, info)
            if reason:
                self.lines.append("kept %s (%s): %s (changed before the removal)" % (name, address, reason))
                continue
            last = self.get(address)  # the Git checks take time: the worker can start again
            if any(last.get(k) != info.get(k) for k in ("status", "status_ms", "parent", "cwd", "labels")):
                self.lines.append("kept %s (%s): the terminal changed during the checks" % (name, address))
                continue
            self.command(["hc", "kill", address])
            self.command(["hc", "rm", address])
            label = info["labels"]["branch"].strip()
            if label == "none":
                self.lines.append("removed %s (%s), research worker with reviewed=1" % (name, address))
                self.events.append("%s%s (%s): research worker, reviewed." % (REMOVED, name, address))
                continue
            repo = self.repo(info["cwd"])
            self.lines.append("removed %s (%s), branch %s merged into %s" % (name, address, label, repo.default))
            trees = [tree for b in branches(label) for tree in repo.worktrees.get(b, []) if os.path.isdir(tree)]
            self.events.append("%s%s (%s): branch %s merged into %s.%s" % (REMOVED, name, address, label, repo.default, "".join(
                " Its worktree stays: %s. To remove it: git worktree remove %s" % (tree, quote(tree)) for tree in trees)))


class Repo:
    """One fetch, and the merge commits and worktrees of one repository."""

    def __init__(self, run, top):
        self.run, self.top = run, top
        code, out = run.git(top, "symbolic-ref", "--short", "refs/remotes/origin/HEAD", ok=(0, 1, 128))
        self.default = out.strip()[len("origin/"):] if not code and out.strip().startswith("origin/") else "main"
        url = run.git(top, "remote", "get-url", "origin")[1].strip().rstrip("/")
        parts = re.split(r"[/:]", url[:-4] if url.endswith(".git") else url)
        self.owner = parts[-2].lower() if len(parts) > 1 else None
        run.git(top, "fetch", "--quiet", "origin")
        self.merges = {(m.group(1).lower(), m.group(2)) for m in map(MERGE.match, run.git(
            top, "log", "--merges", "--format=%s", "origin/" + self.default)[1].splitlines()) if m}
        self.worktrees, path = {}, None
        for line in run.git(top, "worktree", "list", "--porcelain")[1].splitlines():
            if line.startswith("worktree "):
                path = line[len("worktree "):]
            elif line.startswith("branch refs/heads/") and path:
                self.worktrees.setdefault(line[len("branch refs/heads/"):], []).append(path)  # --force: more than one
        self.others, self.fetched = None, set()

    def fetch(self, branch):
        """Fetch the branch also if the fetch settings of the clone do not include it. A branch that is not on the remote is correct."""
        if branch not in self.fetched:
            if self.run.git(self.top, "ls-remote", "origin", "refs/heads/" + branch)[1].strip():
                self.run.git(self.top, "fetch", "--quiet", "origin", "+refs/heads/%s:refs/remotes/origin/%s" % (branch, branch))
            self.fetched.add(branch)

    def stranded(self, branch):
        """The other remote branch that has the merge commit of the branch (WC7), or None."""
        if self.others is None:
            self.others = []
            for line in self.run.git(self.top, "log", "--merges", "--format=%H %s", "--remotes=origin", "--not",
                                     "origin/" + self.default)[1].splitlines():
                commit, _, subject = line.partition(" ")
                m = MERGE.match(subject)
                if m and m.group(1).lower() == self.owner:
                    self.others.append((m.group(2), commit))
        for name, commit in self.others:
            if name == branch:
                for ref in self.run.git(self.top, "branch", "-r", "--contains", commit, "--format=%(refname:short)")[1].split():
                    if ref.startswith("origin/") and ref != "origin/HEAD":
                        return ref[len("origin/"):]
        return None


def branches(label):
    return [b.strip() for b in label.split(",") if b.strip()]


def quote(path):
    import shlex
    return shlex.quote(path)


def take_lock(now):
    for _ in range(2):
        try:
            os.makedirs(FOLDER, exist_ok=True)
            os.close(os.open(LOCK, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
            return True
        except FileExistsError:
            if running(now):
                return False
            try:
                os.unlink(LOCK)  # older than LOCK_AGE: a refresh that stopped
            except OSError:
                return False
        except OSError:
            return False
    return False


def refresh():
    now = time.time()
    if not take_lock(now):
        return
    try:
        old = saved() or {"checked": 0, "next": 0, "fails": 0, "events": []}
        seen = told()
        carried = [e for e in old["events"] if e.startswith(REMOVED) and e not in seen]  # the lead did not see them yet
        run = Run(now)
        try:
            run.work()
        except Exception as error:
            fails = old["fails"] + 1
            reason = str(error) if isinstance(error, Failure) else type(error).__name__
            log(run.lines + ["refresh failed: %s. Next attempt in %d minutes" % (reason, WAITS[min(fails, 3) - 1] // 60)])
            removed = [e for e in run.events if e.startswith(REMOVED)]
            write(STATE, dict(old, fails=fails, next=now + WAITS[min(fails, 3) - 1], events=old["events"] + removed))
            return
        log(run.lines)
        write(STATE, {"checked": now, "next": 0, "fails": 0, "events": carried + run.events})
    finally:
        try:
            os.unlink(LOCK)
        except OSError:
            pass


if __name__ == "__main__":
    try:
        if re.fullmatch(r"[A-Za-z0-9._-]+", LEAD):
            {"hook": hook, "refresh": refresh}[sys.argv[1]]()
    except Exception:
        pass
    sys.exit(0)
