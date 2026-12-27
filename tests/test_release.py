"""Tests for scripts/release.sh. Each test makes a release in a temporary clone with a local origin and a false gh.

The script always uses the repository that contains it. The tests start only the copy in the temporary clone.
"""
import os, pty, re, shutil, signal, subprocess, sys, tempfile, unittest

ROOT = os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
LINT_FILES = ("installer.sh", "hooks/guard.py", "hooks/guard.sh", "tests/test_launcher.py", "hooks/update_check.py", "hooks/workers.py", "tests/test_workers.py", "tests/installer_test.sh", "tests/test_guard.py", "tests/test_codex.py", "tests/test_claude.py", "tests/test_pi.py", "tests/test_update_check.py", "tests/test_release.py", "tests/test_agy.py", "tests/run.py", "tests/cases.sh", "tests/test_run.py")
GH = """#!/bin/sh
printf '%s\\n' "$*" >>"$GH_LOG"
case "$1" in auth) exit "${GH_AUTH:-0}" ;; release) exit "${GH_RELEASE:-0}" ;; esac
"""
# The stub of the tests. A VERSION in MAKEFLAGS would select the version also for the make commands in the tests.
TESTS = 'echo STUB TESTS\n'


def state(repo):
    """All that a release can change."""
    r = subprocess.run("git rev-parse HEAD; git tag; git status --porcelain; cat VERSION", shell=True, cwd=repo, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return r.stdout


class Release(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.work = os.path.realpath(work.name)
        self.repo, self.origin, self.gh_log = (os.path.join(self.work, n) for n in ("repo", "origin.git", "gh.log"))
        # A new environment: no GIT_DIR, no settings of the user, and no repository above the temporary folder.
        self.env = {"PATH": self.work + "/bin:" + os.environ["PATH"], "HOME": self.work, "TMPDIR": self.work, "GH_LOG": self.gh_log, "GIT_CONFIG_NOSYSTEM": "1",
                    "GIT_CEILING_DIRECTORIES": self.work, "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"}
        self.write("../bin/gh", GH, 0o755)
        self.write("../bin/shellcheck", '#!/bin/sh\ncase "$MAKEFLAGS" in *VERSION*) exit 1 ;; esac\necho STUB LINT\n', 0o755)
        self.write("../.gitconfig", "[user]\nname = t\nemail = t@example.com\n")
        self.git("init", "-q", "--bare", "-b", "main", self.origin, cwd=self.work)
        self.git("clone", "-q", self.origin, self.repo, cwd=self.work)
        self.git("checkout", "-q", "-B", "main")
        for name in LINT_FILES:
            self.write(name, "")
        self.write("tests/installer_test.sh", TESTS)
        os.mkdir(self.repo + "/scripts")
        shutil.copy(ROOT + "/Makefile", self.repo)
        shutil.copy(ROOT + "/scripts/release.sh", self.repo + "/scripts")
        self.version("1.0", "v1", "v2", "prototype-1", "prototype-2")  # prototypes, not releases
        self.version("1.0")

    def write(self, name, text, mode=0o644):
        path = os.path.normpath(os.path.join(self.repo, name))
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, mode)

    def git(self, *args, cwd=None):
        r = subprocess.run(["git", *args], cwd=cwd or self.repo, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.assertEqual(r.returncode, 0, r.stdout)
        return r.stdout.decode().strip()

    def version(self, text, *tags):
        """A pushed commit with this VERSION and these tags."""
        self.write("VERSION", text + "\n")
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", "Change before %s" % text)
        for t in tags:
            self.git("tag", "-a", t, "-m", t)
        self.git("push", "-q", "--tags", "origin", "main")

    def release(self, *args, answer="y", **extra):
        """Run make release in the temporary clone. answer: one line for each question, "\x04" is the end of the input, None is no terminal. Return the exit status. The output is in self.out."""
        self.assertEqual(self.git("rev-parse", "--show-toplevel"), self.repo)
        self.assertEqual(self.git("remote", "get-url", "origin"), self.origin)
        self.before, env, command = state(self.repo), dict(self.env, **extra), ["make", "release", *args]
        if answer is None:
            r = subprocess.run(command, cwd=self.repo, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True, timeout=600)
            self.out = r.stdout.decode()
            return r.returncode
        pid, fd = pty.fork()
        if pid == 0:
            signal.alarm(600)
            os.chdir(self.repo)
            os.execvpe(command[0], command, env)
        out, asked = b"", 0
        answers = None if callable(answer) else answer.split("\n")
        while True:
            try:
                data = os.read(fd, 4096)
            except OSError:
                break
            if not data:
                break
            out += data
            if out.count(b"[N/y] ") > asked:
                if callable(answer):
                    answer()
                text = answers[asked] if answers else "y"
                os.write(fd, text.encode() if text == "\x04" else text.encode() + b"\n")
                asked += 1
        os.close(fd)
        self.out = re.sub("\r+\n", "\n", out.decode())
        return os.waitpid(pid, 0)[1] >> 8

    def gh_calls(self):
        with open(self.gh_log) as f:
            return [line for line in f.read().splitlines() if line.startswith("release")]

    def released(self, version, last_tag, commit):
        """Check the local repository, origin, and the call of gh."""
        tag = "v" + version
        self.assertEqual(self.git("show", "HEAD:VERSION"), version)
        self.assertEqual(self.git("status", "--porcelain"), "")
        self.assertEqual(self.git("cat-file", "-t", tag), "tag")
        self.assertEqual(self.git("rev-parse", tag + "^{commit}"), self.git("rev-parse", "HEAD"))
        for ref in ("refs/heads/main", "refs/tags/" + tag):
            self.assertEqual(self.git("rev-parse", ref, cwd=self.origin), self.git("rev-parse", ref))
        if commit:
            self.assertEqual(self.git("log", "-1", "--format=%s"), "Release " + version)
            self.assertEqual(self.git("diff", "--name-only", "HEAD~1", "HEAD"), "VERSION")
        else:
            self.assertEqual(self.git("rev-parse", "HEAD").encode(), self.before.split(b"\n")[0])
        notes = "--generate-notes --notes-start-tag " + last_tag if last_tag else "--notes First official release."
        self.assertEqual(self.gh_calls(), ["release create %s --verify-tag --title %s %s" % (tag, tag, notes)])

    def refused(self, why, *args, **options):
        """The release stops, gives the reason, and changes nothing here or on origin."""
        origin = self.git("for-each-ref", cwd=self.origin)
        self.assertNotEqual(self.release(*args, **options), 0, self.out)
        self.assertIn(why, self.out)
        self.assertEqual(state(self.repo), self.before)
        self.assertEqual(self.git("for-each-ref", cwd=self.origin), origin)
        if os.path.exists(self.gh_log):
            self.assertEqual(self.gh_calls(), [])

    def test_first_release_has_no_commit(self):
        self.assertEqual(self.release(), 0, self.out)
        self.released("1.0", None, commit=False)
        self.assertIn("Last release: none\nCurrent VERSION: 1.0\nNew release: 1.0\n\nThis is the first release. It contains 2 commits.\n", self.out)
        self.assertNotIn("Change before", self.out)  # no history
        self.assertLess(self.out.index("STUB LINT"), self.out.index("Release 1.0? [N/y]"))

    def test_next_minor_number(self):
        self.version("1.0", "v1.0")
        self.assertEqual(self.release(), 0, self.out)
        self.released("1.1", "v1.0", commit=True)

    def test_1_9_to_1_10_to_1_11(self):
        self.version("1.9", "v1.0", "v1.9")
        self.assertEqual(self.release(), 0, self.out)
        self.released("1.10", "v1.9", commit=True)
        os.unlink(self.gh_log)
        self.assertEqual(self.release(), 0, self.out)
        self.released("1.11", "v1.10", commit=True)

    def test_given_version(self):
        self.version("1.0", "v1.0")
        self.assertEqual(self.release("VERSION=2.0"), 0, self.out)
        self.released("2.0", "v1.0", commit=True)

    def test_version_from_the_environment_does_not_count(self):
        self.version("1.0", "v1.0")
        self.assertEqual(self.release(VERSION="9.0"), 0, self.out)
        self.released("1.1", "v1.0", commit=True)

    def test_lower_version(self):
        self.version("1.10", "v1.10")
        self.refused("1.9 is not higher than the last release (1.10)", "VERSION=1.9")
        self.refused("the tag v1.10 exists", "VERSION=1.10")

    def test_lower_than_the_version_without_a_release(self):
        self.refused("0.9 is lower than the current VERSION (1.0)", "VERSION=0.9")

    def test_the_old_tags_are_not_releases_and_stay(self):
        old = {t: self.git("rev-parse", "refs/tags/" + t) for t in ("v1", "v2", "prototype-1", "prototype-2")}
        for version, last_tag in (("1.0", None), ("1.1", "v1.0"), ("2.0", "v1.1")):
            self.assertEqual(self.release(*(["VERSION=2.0"] if version == "2.0" else [])), 0, self.out)
            self.released(version, last_tag, commit=version != "1.0")
            self.assertEqual("at most about 3 hours later" in self.out, version != "1.0")
            os.unlink(self.gh_log)
        for where in (self.repo, self.origin):
            self.assertEqual({t: self.git("rev-parse", "refs/tags/" + t, cwd=where) for t in old}, old)

    def test_an_old_tag_that_is_only_local_is_not_pushed(self):
        self.git("push", "-q", "origin", ":refs/tags/v1", ":refs/tags/v2")
        self.assertEqual(self.release(), 0, self.out)
        self.released("1.0", None, commit=False)
        self.assertEqual(self.git("tag", cwd=self.origin).split(), ["prototype-1", "prototype-2", "v1.0"])

    def test_bad_version(self):
        for bad in ("", "4", "4.0.0", "v4.0", "4.", ".4", "4.01", "4.x", "-4.0", "4.0 5.0", "x;touch bad"):
            with self.subTest(bad):
                self.refused("is not a version", "VERSION=" + bad)

    def test_bad_version_file(self):
        self.version("x")
        self.refused("the file VERSION does not contain a version")

    def test_dirty_tree(self):
        self.write("untracked", "")
        self.refused("not committed, or untracked files")
        os.unlink(self.repo + "/untracked")
        self.write("installer.sh", "mine")
        self.refused("not committed, or untracked files")
        self.git("add", "-A")
        self.refused("not committed, or untracked files")

    def test_wrong_branch(self):
        self.git("checkout", "-q", "-b", "other")
        self.refused("the branch is not main")
        self.git("checkout", "-q", "--detach")
        self.refused("the branch is not main")

    def test_not_equal_to_origin(self):
        self.git("commit", "-q", "--allow-empty", "-m", "local")
        self.refused("main is not equal to origin/main")
        self.git("push", "-q", "origin", "main")
        self.git("reset", "-q", "--hard", "HEAD~1")
        self.refused("main is not equal to origin/main")

    def test_no_origin(self):
        os.rename(self.origin, self.origin + ".x")
        self.assertNotEqual(self.release(), 0)
        self.assertIn("cannot fetch", self.out)
        self.assertEqual(state(self.repo), self.before)

    def test_the_tag_is_only_on_origin(self):
        self.git("tag", "v2.0")
        self.git("push", "-q", "origin", "v2.0")
        self.git("tag", "-d", "v2.0")
        self.assertNotEqual(self.release("VERSION=2.0"), 0)
        self.assertIn("the tag v2.0 exists", self.out)
        self.assertNotIn("[N/y]", self.out)

    def test_gh_is_not_logged_in_or_not_there(self):
        self.refused("gh is not logged in", GH_AUTH="1")
        os.unlink(self.work + "/bin/gh")
        tools = self.work + "/tools"  # only the necessary commands: the computer can have a real gh
        os.mkdir(tools)
        for name in ("make", "sh", "git", "cat", "dirname", "grep"):
            os.symlink(shutil.which(name), os.path.join(tools, name))
        self.refused("gh command is not found", PATH=tools)

    def test_make_test_does_not_run(self):
        self.write("tests/installer_test.sh", TESTS + "exit 1\n")
        self.version("1.0")
        self.assertEqual(self.release(), 0, self.out)
        self.assertNotIn("STUB TESTS", self.out)

    def test_failed_lint(self):
        self.write("../bin/shellcheck", "#!/bin/sh\nexit 1\n", 0o755)
        self.refused("make lint failed")
        self.assertNotIn("[N/y]", self.out)

    def test_answer_no(self):
        for answer in ("", "n", "N", "\x04", "x\nyes\n \nn", "YES\n", "x\n\x04"):
            with self.subTest(answer):
                self.refused("stopped. Nothing is changed", answer=answer)
                questions = len(answer.split("\n"))
                self.assertEqual(self.out.count("Release 1.0? [N/y]"), questions)
                self.assertEqual(self.out.count("Please answer y or n."), questions - 1)

    def test_a_wrong_answer_and_then_yes(self):
        self.assertEqual(self.release(answer="x\ny"), 0)
        self.assertIn("Please answer y or n.\nRelease 1.0? [N/y]", self.out)

    def test_no_terminal(self):
        self.refused("no terminal", answer=None)

    def test_a_change_during_the_question(self):
        self.assertNotEqual(self.release(answer=lambda: self.write("new", "mine")), 0)
        self.assertIn("the repository changed", self.out)
        os.unlink(self.repo + "/new")
        self.assertEqual(state(self.repo), self.before)

    def reject_push(self, command="exit 1"):
        self.write("../origin.git/hooks/pre-receive", "#!/bin/sh\n%s\n" % command, 0o755)

    def test_failed_push_is_undone(self):
        self.reject_push()
        self.refused("the push failed")  # the first release: only a tag
        self.version_without_hook("1.0", "v1.0")
        self.refused("the push failed")  # a commit and a tag
        self.assertIn("The local commit and the tag are removed", self.out)
        os.unlink(self.origin + "/hooks/pre-receive")
        os.unlink(self.gh_log)
        self.assertEqual(self.release(), 0, self.out)
        self.released("1.1", "v1.0", commit=True)

    def version_without_hook(self, *args):
        os.unlink(self.origin + "/hooks/pre-receive")
        self.version(*args)
        self.reject_push()

    def test_push_is_atomic(self):
        self.version("1.0", "v1.0")
        self.write("../origin.git/hooks/update", '#!/bin/sh\n[ "$1" = refs/heads/main ]\n', 0o755)  # origin refuses only the tag
        self.refused("the push failed")

    def test_undo_keeps_other_work(self):
        self.version("1.0", "v1.0")
        repo = self.repo
        # During the push, the user changes one file and stages a second file.
        self.write(".git/hooks/pre-push", "#!/bin/sh\necho mine >installer.sh\necho mine >new\ngit add new\nexit 1\n", 0o755)
        self.assertNotEqual(self.release(), 0)
        self.assertIn("The local commit and the tag are removed", self.out)
        self.assertEqual(self.git("status", "--porcelain"), "M installer.sh\nA  new")
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("rev-parse", "origin/main"))
        with open(repo + "/VERSION") as f:
            self.assertEqual(f.read(), "1.0\n")
        self.assertEqual(self.git("tag", "-l", "v1.1"), "")

    def test_undo_keeps_a_later_commit(self):
        self.version("1.0", "v1.0")
        self.write(".git/hooks/pre-push", "#!/bin/sh\ngit commit -q --allow-empty -m mine\nexit 1\n", 0o755)
        self.assertNotEqual(self.release(), 0)
        self.assertIn("the undo is not complete", self.out)
        self.assertEqual(self.git("log", "-2", "--format=%s"), "mine\nRelease 1.1")

    def test_failed_commit_or_tag_is_undone(self):
        self.version("1.0", "v1.0")
        self.write(".git/hooks/pre-commit", "#!/bin/sh\nexit 1\n", 0o755)
        self.refused("cannot commit")
        os.unlink(self.repo + "/.git/hooks/pre-commit")
        self.git("config", "tag.gpgSign", "true")
        self.git("config", "gpg.program", "false")
        self.refused("cannot make the tag")

    def test_interrupted_push_is_undone(self):
        self.version("1.0", "v1.0")
        self.write(".git/hooks/pre-push", "#!/bin/sh\nkill -TERM $(cat ../pid)\nexit 1\n", 0o755)
        self.write("../bin/git", '#!/bin/sh\n[ "$1" = push ] && echo $PPID >"$HOME/pid"\nexec %s "$@"\n' % shutil.which("git"), 0o755)
        self.refused("The local commit and the tag are removed")
        self.assertNotIn("the push failed", self.out)

    def test_a_push_with_a_lost_answer_is_successful(self):
        self.version("1.0", "v1.0")
        self.write("../bin/git", '#!/bin/sh\n%s "$@" || exit\n[ "$1" != push ]\n' % shutil.which("git"), 0o755)
        self.assertEqual(self.release(), 0, self.out)
        self.released("1.1", "v1.0", commit=True)

    def test_failed_github_release(self):
        self.version("1.0", "v1.0")
        self.assertNotEqual(self.release(GH_RELEASE="1"), 0)
        self.released("1.1", "v1.0", commit=True)
        self.assertIn("the GitHub release failed. To complete it, run:\n  gh release create v1.1 --verify-tag --title v1.1 --generate-notes --notes-start-tag v1.0\n", self.out)

    def test_failed_first_github_release(self):
        self.assertNotEqual(self.release(GH_RELEASE="1"), 0)
        self.released("1.0", None, commit=False)
        self.assertIn("To complete it, run:\n  gh release create v1.0 --verify-tag --title v1.0 --notes 'First official release.'\n", self.out)


if __name__ == "__main__":
    tags = lambda: subprocess.run(["git", "tag", "-l", "v*.*"], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout
    real = tags()
    result = unittest.main(exit=False).result
    if tags() != real:
        sys.exit("Error: this repository has a new release tag.")  # each release makes a tag
    sys.exit(not result.wasSuccessful())
