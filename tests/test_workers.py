"""Tests for hooks/workers.py (ADR-45). A fake hc on PATH, real Git repositories with a bare origin, and a temporary HOME.
No test starts the real hc."""
import json, os, shutil, stat, subprocess, sys, tempfile, time, unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "hooks", "workers.py")
MIN = 60
# The fake hc: the answers come from scenario.json, and each call goes into the file "calls".
FAKE_HC = """#!%s
import json, os, sys
folder = os.environ["FAKE_HC"]
words = sys.argv[1:]
with open(os.path.join(folder, "calls")) as f:
    earlier = f.read().splitlines()
with open(os.path.join(folder, "calls"), "a") as f:
    f.write(" ".join(words) + "\\n")
with open(os.path.join(folder, "scenario.json")) as f:
    scenario = json.load(f)
if words[0] in scenario.get("fail", []):
    sys.exit(1)
if words[0] == "ls":
    print(json.dumps({"terminals": scenario["ls"], "machines": [], "hidden_finished": 0}))
elif words[0] == "get":
    answers = scenario["get"][words[1]]
    print(json.dumps(answers[min(earlier.count(" ".join(words)), len(answers) - 1)]))
""" % sys.executable


class Base(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.tmp = os.path.realpath(folder.name)
        self.home = os.path.join(self.tmp, "home")
        self.data = os.path.join(self.home, ".claude", "claude-code-setup")
        self.state, self.told, self.lock = self.files("t59")
        self.log = os.path.join(self.data, "workers.log")
        self.bin = os.path.join(self.tmp, "bin")
        self.hc = os.path.join(self.tmp, "hc")
        for d in (self.home, self.bin, self.hc):
            os.makedirs(d)
        self.script(os.path.join(self.bin, "hc"), FAKE_HC)
        open(os.path.join(self.hc, "calls"), "w").close()
        with open(os.path.join(self.home, ".gitconfig"), "w") as f:
            f.write("[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n")
        self.env = {"HOME": self.home, "PATH": self.bin + os.pathsep + os.environ["PATH"], "FAKE_HC": self.hc,
                    "GIT_CONFIG_NOSYSTEM": "1", "HC_TERMINAL_ID": "t59", "TMPDIR": self.tmp}
        self.scenario([])
        self.addCleanup(self.wait_for_refresh)

    def files(self, lead):
        """The saved result, the told list, and the lock of one lead."""
        return (os.path.join(self.data, n % lead) for n in ("workers-%s.json", "workers-told-%s.json", "workers-%s.lock"))

    def script(self, path, text):
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o755)

    def scenario(self, workers, fail=()):
        """workers: (ls entry, [hc get answers])."""
        with open(os.path.join(self.hc, "scenario.json"), "w") as f:
            json.dump({"ls": [w[0] for w in workers], "get": {w[0]["address"]: w[1] for w in workers}, "fail": list(fail)}, f)

    def calls(self):
        with open(os.path.join(self.hc, "calls")) as f:
            return f.read().splitlines()

    def worker(self, address, branch=None, cwd=None, status="done", age=11 * MIN, parent="t59", labels=None, later=None, final=None):
        labels = dict({} if branch is None else {"branch": branch}, **(labels or {}))
        info = {"address": address, "name": "w-" + address, "parent": parent, "cwd": cwd or self.tmp, "labels": labels,
                "status": {"app": "claude-code", "state": status}, "status_ms": int((time.time() - age) * 1000), "state": "live"}
        answers = [info] + ([dict(info, **later)] if later else [])
        if final:  # the third hc get, after the Git checks
            answers = [info, answers[-1], dict(info, **final)]
        return {"address": address, "name": info["name"], "parent": parent, "cwd": info["cwd"], "status": status, "state": "live"}, answers

    def git(self, folder, *words):
        return subprocess.run(["git", "-C", folder] + list(words), env=dict(os.environ, **self.env), check=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True).stdout

    def repo(self):
        """A bare origin (with the owner in its path), the main checkout, and a second clone that does the merges, as GitHub does."""
        self.origin = os.path.join(self.tmp, "inadarei", "proj.git")
        self.main = os.path.join(self.tmp, "proj")
        self.hub = os.path.join(self.tmp, "hub")
        os.makedirs(self.origin)
        self.git(self.origin, "init", "-q", "--bare", "-b", "main")
        self.git(self.tmp, "clone", "-q", self.origin, self.main)
        self.git(self.main, "commit", "-q", "--allow-empty", "-m", "start")
        self.git(self.main, "push", "-q", "origin", "main")
        self.git(self.main, "remote", "set-head", "origin", "main")
        self.git(self.tmp, "clone", "-q", self.origin, self.hub)
        self.number = 0

    def branch(self, name, merge="merge", into="main"):
        """A worktree with one commit, pushed. merge: "merge", "squash", or None."""
        tree = os.path.join(self.main, ".claude", "worktrees", name)
        self.git(self.main, "worktree", "add", "-q", "-b", name, tree)
        with open(os.path.join(tree, name + ".txt"), "w") as f:
            f.write(name)
        self.git(tree, "add", ".")
        self.git(tree, "commit", "-q", "-m", "work on " + name)
        self.git(tree, "push", "-q", "origin", name)
        if merge:
            self.number += 1
            self.git(self.hub, "fetch", "-q", "origin")
            self.git(self.hub, "checkout", "-q", "-B", into, "origin/main")
            if merge == "merge":
                self.git(self.hub, "merge", "-q", "--no-ff", "origin/" + name, "-m", "Merge pull request #%d from inadarei/%s" % (self.number, name))
            else:
                self.git(self.hub, "merge", "-q", "--squash", "origin/" + name)
                self.git(self.hub, "commit", "-q", "-m", "%s (#%d)" % (name, self.number))
            self.git(self.hub, "push", "-q", "origin", into)
        return tree

    def refresh(self):
        r = subprocess.run([sys.executable, SCRIPT, "refresh"], env=self.env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, timeout=60)
        self.assertEqual((r.returncode, r.stdout, r.stderr), (0, b"", b""))
        return self.saved()

    def hook(self, env=None):
        r = subprocess.run([sys.executable, SCRIPT, "hook"], env=dict(self.env, **(env or {})), input=b'{"prompt": "x"}',
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10)
        self.assertEqual((r.returncode, r.stderr), (0, b""))
        return json.loads(r.stdout)["hookSpecificOutput"]["additionalContext"] if r.stdout else None

    def saved(self):
        try:
            with open(self.state) as f:
                return json.load(f)
        except (OSError, ValueError):
            return None

    def save(self, data, path=None):
        path = path or self.state
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(data if isinstance(data, str) else json.dumps(data))

    def logged(self):
        try:
            with open(self.log) as f:
                return f.read()
        except OSError:
            return ""

    def removed(self, address):
        return "kill " + address in self.calls() or "rm " + address in self.calls()

    def wait_for(self, condition):
        end = time.time() + 20
        while not condition() and time.time() < end:
            time.sleep(0.05)
        self.wait_for_refresh()

    def wait_for_refresh(self):
        """A refresh that the hook started: wait until the lock of each lead is gone."""
        end = time.time() + 40
        while os.path.isdir(self.data) and any(n.endswith(".lock") for n in os.listdir(self.data)) and time.time() < end:
            time.sleep(0.05)


class Refresh(Base):
    def setUp(self):
        super().setUp()
        self.repo()

    def test_merge_commit_removes_the_worker(self):
        tree = self.branch("feature")
        self.scenario([self.worker("t1", "feature", self.main)])
        state = self.refresh()
        calls = self.calls()
        self.assertLess(calls.index("kill t1"), calls.index("rm t1"))
        self.assertEqual(calls.count("get t1 --json"), 3)  # the second check, and the last read after the Git checks (WC8)
        self.assertEqual(state["events"], ["Removed worker w-t1 (t1): branch feature merged into main. Its worktree stays: %s. To remove it: git worktree remove %s" % (tree, tree)])
        self.assertIn("removed w-t1 (t1), branch feature merged into main", self.logged())
        self.assertTrue(os.path.isdir(tree))  # never removed (WC8)
        self.assertEqual((state["fails"], state["next"]), (0, 0))

    def test_all_branches_of_a_follow_up_must_be_merged(self):
        self.branch("one")
        self.branch("two", merge=None)
        self.scenario([self.worker("t1", "one, two", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("kept w-t1 (t1): branch two not merged into main", self.logged())
        self.branch("three")
        self.scenario([self.worker("t2", "one,three", self.main)])
        self.refresh()
        self.assertTrue(self.removed("t2"))

    def test_squash_merge_keeps_the_worker(self):
        self.branch("feature", merge="squash")
        self.scenario([self.worker("t1", "feature", self.main)])
        self.assertEqual(self.refresh()["events"], [])
        self.assertFalse(self.removed("t1"))
        self.assertIn("kept w-t1 (t1): branch feature not merged into main", self.logged())

    def test_not_merged_keeps_the_worker(self):
        self.branch("feature", merge=None)
        self.scenario([self.worker("t1", "feature", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))

    def test_a_merge_of_a_similar_branch_is_no_evidence(self):
        self.branch("x", merge=None)
        self.branch("x-2")
        self.scenario([self.worker("t1", "x", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("branch x not merged", self.logged())

    def test_a_branch_tip_on_main_is_no_evidence(self):
        self.git(self.main, "branch", "empty")
        self.git(self.main, "push", "-q", "origin", "empty")
        self.scenario([self.worker("t1", "empty", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))

    def test_a_merge_of_another_owner_is_no_evidence(self):
        self.branch("feature", merge=None)
        self.git(self.hub, "fetch", "-q", "origin")
        self.git(self.hub, "checkout", "-q", "-B", "main", "origin/main")
        self.git(self.hub, "merge", "-q", "--no-ff", "origin/feature", "-m", "Merge pull request #9 from someone/feature")
        self.git(self.hub, "push", "-q", "origin", "main")
        self.scenario([self.worker("t1", "feature", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))

    def test_uncommitted_change_keeps_the_worker(self):
        tree = self.branch("feature")
        with open(os.path.join(tree, "new.txt"), "w") as f:
            f.write("not committed")
        self.scenario([self.worker("t1", "feature", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("worktree %s has uncommitted changes" % tree, self.logged())

    def test_extra_commit_keeps_the_worker(self):
        tree = self.branch("feature")
        self.git(tree, "commit", "-q", "--allow-empty", "-m", "after the merge")
        self.scenario([self.worker("t1", "feature", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("has commits that are not on main", self.logged())

    def test_a_missing_worktree_is_correct(self):
        tree = self.branch("feature")
        shutil.rmtree(tree)
        self.scenario([self.worker("t1", "feature", self.main)])
        state = self.refresh()
        self.assertTrue(self.removed("t1"))
        self.assertEqual(state["events"], ["Removed worker w-t1 (t1): branch feature merged into main."])

    def reused(self):
        """Branch x was merged in an old PR. A new worker uses x again: new commits, no merge, and no worktree."""
        tree = self.branch("x")
        self.git(tree, "commit", "-q", "--allow-empty", "-m", "new work on x")
        return tree

    def test_reused_branch_local_commit_without_worktree(self):
        tree = self.reused()
        self.git(self.main, "worktree", "remove", "--force", tree)
        self.scenario([self.worker("t1", "x", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("kept w-t1 (t1): refs/heads/x has commits that are not on main", self.logged())

    def test_reused_branch_remote_commit_without_worktree(self):
        tree = self.reused()
        self.git(tree, "push", "-q", "origin", "x")
        self.git(self.main, "worktree", "remove", "--force", tree)
        self.git(self.main, "branch", "-q", "-D", "x")
        self.scenario([self.worker("t1", "x", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("kept w-t1 (t1): refs/remotes/origin/x has commits that are not on main", self.logged())

    def test_merged_branch_with_no_refs_left(self):
        tree = self.branch("x")
        self.git(self.main, "worktree", "remove", "--force", tree)
        self.git(self.main, "branch", "-q", "-D", "x")
        self.git(self.main, "push", "-q", "origin", "--delete", "x")
        self.scenario([self.worker("t1", "x", self.main)])
        self.refresh()
        self.assertTrue(self.removed("t1"))

    def test_stranded_branch_warns_and_keeps(self):
        self.branch("feature", merge="merge", into="release")
        self.scenario([self.worker("t1", "feature", self.main)])
        state = self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertEqual(state["events"], ["Warning: worker w-t1 (t1) stays: branch feature merged into release, not on main."])
        self.assertIn("kept w-t1 (t1): branch feature merged into release, not on main", self.logged())

    def test_research_worker_needs_reviewed(self):
        self.scenario([self.worker("t1", "none", labels={"reviewed": "0"}), self.worker("t2", "none")])
        self.refresh()
        self.assertFalse(self.removed("t1") or self.removed("t2"))
        self.assertIn("kept w-t1 (t1): research worker without reviewed=1", self.logged())
        self.scenario([self.worker("t3", "none", labels={"reviewed": "1"})])
        state = self.refresh()
        self.assertTrue(self.removed("t3"))
        self.assertEqual(state["events"], ["Removed worker w-t3 (t3): research worker, reviewed."])

    def test_reviewed_does_not_finish_a_worker_with_a_branch(self):
        self.branch("feature", merge=None)
        self.scenario([self.worker("t1", "feature", self.main, labels={"reviewed": "1"})])
        self.refresh()
        self.assertFalse(self.removed("t1"))

    def test_done_for_less_than_10_minutes(self):
        self.branch("feature")
        self.scenario([self.worker("t1", "feature", self.main, age=9 * MIN)])
        self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("done for less than 10 minutes", self.logged())

    def test_working_blocked_error_stay(self):
        self.branch("feature")
        self.scenario([self.worker("t%d" % i, "feature", self.main, status=s) for i, s in enumerate(("working", "blocked", "error", "idle"))])
        self.refresh()
        self.assertEqual([c for c in self.calls() if not c.startswith("ls")], [])
        for s in ("working", "blocked", "error"):
            self.assertIn("status " + s, self.logged())
        # hc ls says done, hc get says blocked
        self.scenario([(dict(self.worker("t9", "feature", self.main)[0]), self.worker("t9", "feature", self.main, status="blocked")[1])])
        self.refresh()
        self.assertFalse(self.removed("t9"))

    def test_no_parent_is_never_removed(self):
        self.branch("feature")
        self.scenario([self.worker("t1", "feature", self.main, parent=None)])
        self.refresh()
        self.assertEqual(self.calls(), ["ls --all --json"])

    def test_a_finished_worker_of_another_lead_stays(self):
        self.branch("feature")
        self.scenario([self.worker("t1", "feature", self.main, parent="t7")])
        self.refresh()
        self.assertEqual(self.calls(), ["ls --all --json"])
        # hc ls gives this lead, but hc get gives a different lead
        self.scenario([(self.worker("t2", "feature", self.main)[0], self.worker("t2", "feature", self.main, parent="t7")[1])])
        self.refresh()
        self.assertFalse(self.removed("t2"))
        self.assertIn("kept w-t2 (t2): parent t7 is not this lead", self.logged())

    def test_a_worker_with_a_remote_parent_stays(self):
        self.branch("feature")
        self.scenario([self.worker("t%d" % i, "feature", self.main, parent=p) for i, p in enumerate(("machine/t59", "t59/x", "t5"))])
        self.refresh()
        self.assertEqual(self.calls(), ["ls --all --json"])

    def test_no_label_stays(self):
        self.branch("feature")
        self.scenario([self.worker("t1", None, self.main), self.worker("t2", " ", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1") or self.removed("t2"))
        self.assertIn("kept w-t1 (t1): branch unknown", self.logged())

    def test_another_computer_is_never_touched(self):
        self.branch("feature")
        entry, answers = self.worker("t1", "feature", self.main)
        entry["address"] = answers[0]["address"] = "machine/t1"
        self.scenario([(entry, answers)])
        self.refresh()
        self.assertEqual(self.calls(), ["ls --all --json"])

    def test_cwd_not_a_repository(self):
        other = os.path.join(self.tmp, "plain")
        os.makedirs(other)
        self.scenario([self.worker("t1", "feature", other), self.worker("t2", "feature", os.path.join(self.tmp, "gone"))])
        state = self.refresh()
        self.assertFalse(self.removed("t1") or self.removed("t2"))
        self.assertIn("kept w-t1 (t1): cwd is not in a Git repository", self.logged())
        self.assertEqual(state["fails"], 0)

    def test_hc_fails(self):
        self.branch("feature")
        for fail in ("ls", "get", "kill"):
            self.scenario([self.worker("t1", "feature", self.main)], fail=[fail])
            state = self.refresh()
            self.assertNotIn("rm t1", self.calls())
            self.assertIn("refresh failed: hc %s: exit 1" % fail, self.logged())
            self.assertGreater(state["fails"], 0)
        self.assertEqual(state["events"], [])  # the kill failed: nothing removed

    def test_git_fails(self):
        self.branch("feature")
        self.scenario([self.worker("t1", "feature", self.main)])
        self.script(os.path.join(self.bin, "git"), "#!/bin/sh\nexit 1\n")
        state = self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertEqual(state["fails"], 1)
        self.assertIn("refresh failed: git rev-parse: exit 1", self.logged())
        # git fails later: the fetch
        os.unlink(os.path.join(self.bin, "git"))
        self.git(self.main, "remote", "set-url", "origin", os.path.join(self.tmp, "inadarei", "missing.git"))
        state = self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("refresh failed: git fetch: exit", self.logged())
        # no git at all
        self.env["PATH"] = self.bin
        state = self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("refresh failed: git rev-parse did not run", self.logged())

    def test_second_check_fails(self):
        self.branch("feature")
        self.scenario([self.worker("t1", "feature", self.main, later={"status": {"state": "working"}})])
        state = self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertEqual(self.calls().count("get t1 --json"), 2)
        self.assertIn("kept w-t1 (t1): status working (changed before the removal)", self.logged())
        self.assertEqual(state["events"], [])

    def test_worker_resumes_during_the_final_git_check(self):
        self.branch("feature")
        for change in ({"status": {"app": "claude-code", "state": "working"}}, {"status_ms": int(time.time() * 1000)},
                       {"parent": "t7"}, {"cwd": self.tmp}, {"labels": {"branch": "other"}}):
            with self.subTest(change=change):
                self.scenario([self.worker("t1", "feature", self.main, final=change)])
                self.refresh()
                self.assertFalse(self.removed("t1"))
                self.assertEqual(self.calls()[-1], "get t1 --json")
                self.assertIn("kept w-t1 (t1): the terminal changed during the checks", self.logged())

    def test_fetch_covers_the_branch_of_the_worker(self):
        """A clone that fetches only main, and a reused branch name with new commits only on the remote."""
        tree = self.branch("x")
        self.git(tree, "commit", "-q", "--allow-empty", "-m", "new work on x")
        self.git(tree, "push", "-q", "origin", "x")
        self.git(self.main, "worktree", "remove", "--force", tree)
        self.git(self.main, "branch", "-q", "-D", "x")
        self.git(self.main, "update-ref", "-d", "refs/remotes/origin/x")
        self.git(self.main, "config", "remote.origin.fetch", "+refs/heads/main:refs/remotes/origin/main")
        self.scenario([self.worker("t1", "x", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("kept w-t1 (t1): refs/remotes/origin/x has commits that are not on main", self.logged())

    def test_hidden_untracked_file_keeps_the_worker(self):
        tree = self.branch("feature")
        self.git(self.main, "config", "status.showUntrackedFiles", "no")
        with open(os.path.join(tree, "new.txt"), "w") as f:
            f.write("not committed")
        self.scenario([self.worker("t1", "feature", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("worktree %s has uncommitted changes" % tree, self.logged())

    def test_a_label_with_an_empty_part_keeps_the_worker(self):
        self.branch("a")
        self.branch("b")
        labels = (",", "a,,b", "a,", " , ")
        self.scenario([self.worker("t%d" % i, label, self.main) for i, label in enumerate(labels)])
        self.refresh()
        for i in range(len(labels)):
            self.assertFalse(self.removed("t%d" % i))
            self.assertIn("kept w-t%d (t%d): branch label has an empty part" % (i, i), self.logged())

    def test_every_worktree_of_a_branch_counts(self):
        first = self.branch("feature")
        second = os.path.join(self.tmp, "second")
        self.git(self.main, "worktree", "add", "-q", "--force", second, "feature")
        with open(os.path.join(first, "new.txt"), "w") as f:
            f.write("not committed")
        self.scenario([self.worker("t1", "feature", self.main)])
        self.refresh()
        self.assertFalse(self.removed("t1"))
        self.assertIn("worktree %s has uncommitted changes" % first, self.logged())

    def test_default_branch_from_origin_head(self):
        self.git(self.main, "remote", "set-head", "origin", "-d")
        self.branch("feature")
        self.scenario([self.worker("t1", "feature", self.main)])
        self.refresh()
        self.assertTrue(self.removed("t1"))  # main without origin/HEAD

    def test_log_has_no_secrets_and_a_limit(self):
        self.branch("feature", merge=None)
        self.env["SECRET_TOKEN"] = "sk-do-not-log"
        self.save("x" * 120 * 1024 + "\n", self.log)
        self.scenario([self.worker("t1", "feature", self.main)])
        self.refresh()
        text = self.logged()
        self.assertNotIn("sk-do-not-log", text)
        self.assertLessEqual(len(text.encode()), 100 * 1024)
        self.assertTrue(text.endswith("kept w-t1 (t1): branch feature not merged into main\n"))


class State(Base):
    def test_damaged_and_other_version_state_count_as_none(self):
        for text in ("{", json.dumps({"version": 2, "checked": time.time(), "next": 0, "fails": 0, "events": ["old"]}),
                     json.dumps({"version": 1, "checked": "x"})):
            self.save(text)
            self.assertIsNone(self.hook())
            self.wait_for(lambda: (self.saved() or {}).get("version") == 1 and self.saved().get("events") == [])
            self.assertEqual(self.saved()["events"], [])  # the hook started a refresh, which wrote a new result

    def test_failures_wait_longer_and_success_resets(self):
        self.save({"version": 1, "checked": 5, "next": 0, "fails": 0, "events": ["Removed worker a (t1): research worker, reviewed."]})
        self.scenario([], fail=["ls"])
        for fails, wait in ((1, 15), (2, 60), (3, 240), (4, 240)):
            before = time.time()
            state = self.refresh()
            self.assertEqual((state["fails"], state["checked"]), (fails, 5))
            self.assertAlmostEqual(state["next"] - before, wait * MIN, delta=5)
            self.assertEqual(state["events"], ["Removed worker a (t1): research worker, reviewed."])  # the last good result
        self.calls_before = len(self.calls())
        self.assertIsNotNone(self.hook())  # the old result, and no refresh during the wait
        time.sleep(0.5)
        self.assertEqual(len(self.calls()), self.calls_before)
        self.scenario([])
        state = self.refresh()
        self.assertEqual((state["fails"], state["next"]), (0, 0))

    def test_old_lock_has_no_effect(self):
        self.save("", self.lock)
        self.refresh()
        self.assertEqual(self.calls(), [])  # a refresh runs
        self.assertIsNone(self.hook())
        time.sleep(0.5)
        self.assertEqual(self.calls(), [])  # and the hook starts none
        os.utime(self.lock, (time.time() - 150, time.time() - 150))
        self.refresh()
        self.assertEqual(self.calls(), ["ls --all --json"])
        self.assertFalse(os.path.exists(self.lock))

    def test_two_leads_keep_separate_state_and_notes(self):
        event = "Removed worker a (t1): research worker, reviewed."
        self.save({"version": 1, "checked": time.time(), "next": 0, "fails": 0, "events": [event]})
        other_state, other_told, other_lock = self.files("t60")
        self.assertIsNone(self.hook({"HC_TERMINAL_ID": "t60"}))  # no note from the result of t59
        self.wait_for(self.calls)  # t60 has no result: its own refresh runs, also while t59 has a lock
        self.assertFalse(os.path.exists(other_told))
        with open(other_state) as f:
            self.assertEqual(json.load(f)["events"], [])
        self.assertEqual(self.saved()["events"], [event])  # the result of t59 did not change
        self.assertIn(event, self.hook())  # t59 gets its note
        self.assertFalse(os.path.exists(other_told))
        self.scenario([self.worker("t2", "none", labels={"reviewed": "1"}, parent="t60")])
        self.wait_for_refresh()
        self.save("", self.lock)  # a refresh of t59 runs
        self.env["HC_TERMINAL_ID"] = "t60"
        subprocess.run([sys.executable, SCRIPT, "refresh"], env=self.env, timeout=60)
        self.assertTrue(self.removed("t2"))
        with open(other_state) as f:
            self.assertEqual(json.load(f)["events"], ["Removed worker w-t2 (t2): research worker, reviewed."])
        self.assertEqual(self.saved()["events"], [event])
        self.assertTrue(os.path.exists(self.lock) and not os.path.exists(other_lock))
        os.unlink(self.lock)

    def test_a_bad_lead_id_does_nothing(self):
        self.scenario([self.worker("t2", "none", labels={"reviewed": "1"}, parent="../x")])
        for lead in ("../x", "a/b", "t 1", "t1\n"):
            with self.subTest(lead=lead):
                self.assertIsNone(self.hook({"HC_TERMINAL_ID": lead}))
                self.env["HC_TERMINAL_ID"] = lead
                self.refresh()
                time.sleep(0.3)
                self.assertEqual(self.calls(), [])
        del self.env["HC_TERMINAL_ID"]
        self.refresh()
        self.assertEqual(self.calls(), [])
        self.assertFalse(os.path.exists(self.data))  # no file for any lead

    def test_write_failure_has_no_effect(self):
        self.save("a file, not a folder", self.data)
        r = subprocess.run([sys.executable, SCRIPT, "refresh"], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)
        self.assertEqual((r.returncode, r.stdout, r.stderr), (0, b"", b""))


class Hook(Base):
    def fresh(self, events):
        self.save({"version": 1, "checked": time.time(), "next": 0, "fails": 0, "events": events})

    def test_note_once_for_each_event(self):
        self.fresh(["Removed worker a (t1): research worker, reviewed."])
        note = self.hook()
        self.assertEqual(note, "Worker cleanup in Herdr (information only, no action is necessary):\n- Removed worker a (t1): research worker, reviewed.")
        self.assertNotIn("?", note)
        self.assertIsNone(self.hook())
        self.fresh(["Removed worker a (t1): research worker, reviewed.", "Warning: worker b (t2) stays: branch x merged into r, not on main."])
        self.assertEqual(self.hook().splitlines()[1:], ["- Warning: worker b (t2) stays: branch x merged into r, not on main."])
        self.assertIsNone(self.hook())
        self.assertEqual(self.calls(), [])  # a fresh result: no refresh

    def test_no_note_if_the_told_list_cannot_be_saved(self):
        self.fresh(["Removed worker a (t1): research worker, reviewed."])
        os.chmod(self.data, stat.S_IRUSR | stat.S_IXUSR)
        self.addCleanup(os.chmod, self.data, stat.S_IRWXU)
        self.assertIsNone(self.hook())

    def test_refresh_carries_events_the_lead_did_not_see(self):
        self.save({"version": 1, "checked": 0, "next": 0, "fails": 0,
                   "events": ["Removed worker a (t1): research worker, reviewed.", "Warning: worker b (t2) stays: x."]})
        self.refresh()
        self.assertEqual(self.saved()["events"], ["Removed worker a (t1): research worker, reviewed."])
        self.assertIsNotNone(self.hook())
        self.wait_for(self.calls)
        self.refresh()
        self.assertEqual(self.saved()["events"], [])

    def test_old_result_starts_one_refresh(self):
        self.save({"version": 1, "checked": time.time() - 16 * MIN, "next": 0, "fails": 0, "events": []})
        self.assertIsNone(self.hook())
        self.wait_for(self.calls)
        self.assertEqual(self.calls(), ["ls --all --json"])
        self.assertGreater(self.saved()["checked"], time.time() - 60)

    def test_nothing_for_a_worker_without_herdr_or_with_the_off_switch(self):
        self.fresh(["Removed worker a (t1): research worker, reviewed."])
        os.utime(self.state, (0, 0))
        no_hc = os.path.join(self.tmp, "empty")
        os.makedirs(no_hc)
        for env in ({"AGENT_ROLE": "worker"}, {"CLAUDE_CODE_SETUP_NO_WORKER_CLEANUP": "1"}, {"HC_TERMINAL_ID": ""}, {"PATH": no_hc}):
            with self.subTest(env=env):
                self.save({"version": 1, "checked": 0, "next": 0, "fails": 0, "events": ["Removed worker a (t1): research worker, reviewed."]})
                self.assertIsNone(self.hook(env))
                time.sleep(0.3)
                self.assertEqual(self.calls(), [])
                self.assertFalse(os.path.exists(self.told))
        env = dict(self.env)
        del env["HC_TERMINAL_ID"]
        r = subprocess.run([sys.executable, SCRIPT, "hook"], env=env, input=b"{}", stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual((r.returncode, r.stdout, r.stderr), (0, b"", b""))

    def test_fast_with_a_slow_git(self):
        self.script(os.path.join(self.bin, "git"), "#!/bin/sh\nsleep 2\nexit 1\n")
        self.scenario([self.worker("t1", "feature", self.tmp)])
        times = []
        for _ in range(5):
            if os.path.exists(self.state):
                os.unlink(self.state)
            start = time.monotonic()
            self.hook()
            times.append(time.monotonic() - start)
        base = []
        for _ in range(5):
            start = time.monotonic()
            subprocess.run([sys.executable, "-c", "pass"], env=self.env)
            base.append(time.monotonic() - start)
        self.assertLess(sorted(times)[2] - sorted(base)[2], 0.5, (times, base))  # git needs 2 s; a busy computer needs more than 50 ms
        self.wait_for(self.calls)
        self.assertEqual(self.calls().count("ls --all --json"), 1)  # one refresh; the lock stopped the others

    def test_errors_give_no_output(self):
        cases = [("state is a folder", lambda: os.makedirs(self.state)),
                 ("data is a file", lambda: self.save("x", self.data)),
                 ("damaged told list", lambda: (self.fresh([]), self.save("[1", self.told))),
                 ("events of the wrong type", lambda: self.fresh([1, None]))]
        for name, make in cases:
            with self.subTest(name):
                self.wait_for_refresh()
                for path in (self.data, os.path.dirname(self.data)):
                    if os.path.isfile(path):
                        os.unlink(path)
                shutil.rmtree(self.data, ignore_errors=True)
                make()
                for stdin in (b"{}", b"not json", b""):
                    r = subprocess.run([sys.executable, SCRIPT, "hook"], env=self.env, input=stdin, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                    self.assertEqual((r.returncode, r.stdout, r.stderr), (0, b"", b""))
        r = subprocess.run([sys.executable, SCRIPT, "unknown"], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual((r.returncode, r.stdout, r.stderr), (0, b"", b""))
        r = subprocess.run([sys.executable, SCRIPT], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual((r.returncode, r.stdout, r.stderr), (0, b"", b""))


if __name__ == "__main__":
    unittest.main(verbosity=2)
