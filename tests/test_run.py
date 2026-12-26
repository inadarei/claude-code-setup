"""Tests for run.py and cases.sh (docs/testing.md). Each test has a new repository with copies of the two files and small test files, and a new home folder."""
import os, shutil, signal, subprocess, sys, tempfile, time, unittest

TESTS = os.path.dirname(os.path.abspath(__file__))
SHELLS = [s for s in ("/bin/sh", shutil.which("dash")) if s]
SCRIPT = """#!/bin/sh
ROOT=$(cd "$(dirname "$0")/.." && pwd) || exit 1
WORK=$(mktemp -d "$TMPDIR/cases.XXXXXX") || exit 1
trap 'chmod -R u+rwx "$WORK"; rm -rf "$WORK"' EXIT
PYTHON=%s
case_start() { :; }
. "$ROOT/tests/cases.sh"
%%s
finish
""" % sys.executable
GOOD = "begin 'good'; (\ncheck 'ok' true\nend) 2>&1 | collect &\n"
PYTHON = "import os, subprocess, sys, time, unittest\nROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))\nclass T(unittest.TestCase):\n    def test_a(self):\n        %s\nif __name__ == '__main__': unittest.main()\n"


def read(path):
    with open(path) as f:
        return f.read()


class Base(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.top = os.path.realpath(folder.name)
        self.repo, self.home, self.tmp = (os.path.join(self.top, n) for n in ("repo", "home", "tmp"))
        for name in ("run.py", "cases.sh"):
            self.write("repo/tests/" + name, read(os.path.join(TESTS, name)))
        self.write("home/.claude/settings.json", "{}")
        os.mkdir(self.tmp)
        self.env = {"HOME": self.home, "TMPDIR": self.tmp, "PATH": os.environ["PATH"], "PYTHONDONTWRITEBYTECODE": "1", "PYTEST": "0", "CODEX_HOME": self.home + "/my codex"}
        self.installer(GOOD)
        self.python("pass")
        self.git("init", "-q", "-b", "main")
        self.commit()

    def write(self, name, text, mode=0o644):
        path = os.path.join(self.top, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, mode)

    def git(self, *words):
        subprocess.run(("git", "-c", "user.name=t", "-c", "user.email=t@example.invalid") + words, cwd=self.repo, env=self.env, check=True)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", "x")

    def installer(self, cases):
        self.write("repo/tests/installer_test.sh", SCRIPT % cases)

    def python(self, body):
        self.write("repo/tests/test_x.py", PYTHON % body)

    def run_py(self, *words, **env):
        r = subprocess.run([sys.executable, "tests/run.py"] + list(words or ("installer", "python")), cwd=self.repo, env=dict(self.env, **env), stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=100)
        self.out = r.stdout.decode()
        if "The output of the Python tests: " in self.out:
            self.assertFalse(os.path.exists(self.out.split("The output of the Python tests: ")[1].split("\n")[0]), self.out)
        return r.returncode


class Run(Base):
    def test_success(self):
        self.assertEqual(self.run_py(), 0, self.out)
        self.assertIn("- good\n\n1 checks passed, 0 failed\n", self.out)
        self.assertIn("test_a", self.out)
        self.assertIn("All tests passed, and no real file changed.", self.out)

    def test_a_failure_in_each_part(self):
        self.python("self.fail('x')")
        self.commit()
        self.assertEqual(self.run_py(), 1)
        self.assertIn("Failed: tests/test_x.py (exit status 1)", self.out)
        self.python("pass")
        self.installer(GOOD.replace("true", "false"))
        self.commit()
        self.assertEqual(self.run_py(), 1)
        self.assertIn("Failed: the installer tests (exit status 1)", self.out)

    def test_a_real_change_fails_the_run(self):
        """All tests pass, but one of them changes something real."""
        for change, name in (("subprocess.check_call(['git', 'tag', 'v9.9'], cwd=ROOT)", "the tag refs/tags/v9.9"),
                             ("open(%r, 'w').write('x')" % (self.home + "/.claude/settings.json"), self.home + "/.claude/settings.json"),
                             ("os.makedirs(%r)" % (self.home + "/.grok"), self.home + "/.grok"),
                             ("os.makedirs(%r); open(%r, 'w').close()" % (self.home + "/my codex/hooks", self.home + "/my codex/hooks/guard.py"), self.home + "/my codex/hooks/guard.py"),
                             ("open(ROOT + '/new', 'w').close()", "new"),
                             ("open(ROOT + '/tests/installer_test.sh', 'a').write('#')", "the changed files of this repository")):
            with self.subTest(name):
                self.python(change)
                self.commit()
                self.assertEqual(self.run_py("python"), 1, self.out)
                self.assertIn("Error: a test, or another program, changed a real file: %s\n" % name, self.out)
                self.assertNotIn("Failed:", self.out)

    def test_the_state_files_of_open_sessions_can_change(self):
        self.python("os.makedirs(%r); open(%r, 'w').close()" % (self.home + "/.claude/claude-code-setup", self.home + "/.claude/claude-code-setup/workers-t1.json"))
        self.commit()
        self.assertEqual(self.run_py("python"), 0, self.out)

    def test_the_environment_of_the_tests(self):
        self.python("names = [k for k in os.environ if k.startswith(('CODEX', 'CLAUDE', 'HC_', 'AGENT_ROLE', 'GIT_'))]\n"
                    "        self.assertEqual(names, [])\n"
                    "        self.assertFalse(os.path.exists(os.path.expanduser('~/.claude')))\n"
                    "        self.assertTrue(os.path.isdir(os.environ['TMPDIR']) and os.path.isdir(os.environ['TEST_BASE']))\n"
                    "        self.assertEqual([subprocess.run([n, 'ls'], stderr=subprocess.DEVNULL).returncode for n in ('hc', 'gh')], [1, 1])")
        self.commit()
        self.write("bin/hc", "#!/bin/sh\nexit 0\n", 0o755)
        env = {"HC_TERMINAL_ID": "t0", "CLAUDE_CONFIG_DIR": self.home + "/.claude", "AGENT_ROLE": "worker", "GIT_EDITOR": "x", "PATH": self.top + "/bin:" + self.env["PATH"]}
        self.assertEqual(self.run_py("python", **env), 0, self.out)

    def test_one_job_runs_one_by_one(self):
        """Each part writes its start and its end."""
        marks = self.top + "/marks"
        self.installer("begin 'a'; (\necho a1 >>'%s'\nsleep 1\necho a2 >>'%s'\nend) 2>&1 | collect &\nbegin 'b'; (\necho b >>'%s'\nend) 2>&1 | collect &\n" % ((marks,) * 3))
        self.python("open(%r, 'a').write('python\\n')" % marks)
        self.commit()
        self.assertEqual(self.run_py(JOBS="1"), 0, self.out)
        self.assertEqual(read(marks).split(), ["a1", "a2", "b", "python"])

    def test_jobs_must_be_a_number(self):
        for jobs in ("0", "x", "-1"):
            self.assertEqual(self.run_py(JOBS=jobs), 1)
            self.assertEqual(self.out, "JOBS must be a number from 1.\n")

    def test_uv_cannot_supply_pytest(self):
        self.write("bin/uv", "#!/bin/sh\necho no network >&2\nexit 2\n", 0o755)
        path = self.top + "/bin:" + self.env["PATH"]
        self.assertEqual(self.run_py(PATH=path, PYTEST=""), 3)
        self.assertIn("This is not a test failure: no test started.", self.out)
        self.assertNotIn("good", self.out)
        self.assertEqual(self.run_py(PATH=path), 0, self.out)  # PYTEST=0 does not need uv

    def test_no_record_no_success(self):
        """A failure of Git before the tests, and after them."""
        self.python("open(%r, 'w').close()" % (self.top + "/started"))
        self.commit()
        real = shutil.which("git")
        self.write("bin/git", "#!/bin/sh\ncase \"$*\" in *for-each-ref*) [ -n \"$LATE\" ] && [ ! -e '%s/started' ] || exit 1 ;; esac\nexec '%s' \"$@\"\n" % (self.top, real), 0o755)
        path = self.top + "/bin:" + self.env["PATH"]
        self.assertEqual(self.run_py("python", PATH=path), 1, self.out)
        self.assertIn("Error: the real files cannot be recorded, so no test started", self.out)
        self.assertFalse(os.path.exists(self.top + "/started"))
        self.assertEqual(self.run_py("python", PATH=path, LATE="1"), 1, self.out)
        self.assertIn("Failed: the real files cannot be compared", self.out)

    def test_the_record_uses_only_this_repository(self):
        subprocess.run(["git", "init", "-q", self.top + "/other"], env=self.env, check=True)
        self.python("subprocess.check_call(['git', 'tag', 'v9.9'], cwd=ROOT)")
        self.commit()
        self.assertEqual(self.run_py("python", GIT_DIR=self.top + "/other/.git"), 1, self.out)
        self.assertIn("the tag refs/tags/v9.9", self.out)
        shutil.rmtree(self.repo + "/.git")
        self.assertEqual(self.run_py("python"), 1, self.out)
        self.assertIn("cannot be recorded", self.out)

    def test_links_in_the_watched_folders(self):
        """The record has the link, and not the contents of its target. A cycle has no effect."""
        hooks = self.home + "/.claude/hooks"
        os.makedirs(hooks)
        os.symlink(hooks, hooks + "/cycle")
        os.symlink("self", hooks + "/self")
        self.write("outside/file", "1")
        os.symlink(self.top + "/outside", hooks + "/outside")
        self.python("open(%r, 'w').write('2')" % (self.top + "/outside/file"))
        self.commit()
        self.assertEqual(self.run_py("python"), 0, self.out)
        self.python("os.remove(%r); os.symlink('new', %r)" % ((hooks + "/self",) * 2))
        self.commit()
        self.assertEqual(self.run_py("python"), 1, self.out)
        self.assertIn("changed a real file: %s\n" % (hooks + "/self"), self.out)

    def test_two_runs_in_one_checkout(self):
        """A starts before B records the repository, and ends before B ends. Each run writes files."""
        self.python("open(os.environ['TEST_BASE'] + '/file', 'w').close(); open(os.environ['MARK'], 'w').close()\n"
                    "        while not os.path.exists(os.environ['MARK'] + '.end'): time.sleep(0.05)")
        self.commit()
        a = self.start("python", MARK=self.top + "/a")
        self.wait_for(self.top + "/a")
        b = self.start("python", MARK=self.top + "/b")
        self.wait_for(self.top + "/b")
        for p, mark in ((a, "/a.end"), (b, "/b.end")):
            self.write(mark[1:], "")
            out = p.communicate(timeout=60)[0].decode()
            self.assertEqual(p.returncode, 0, out)

    def start(self, *words, **env):
        p = subprocess.Popen([sys.executable, "tests/run.py"] + list(words), cwd=self.repo, env=dict(self.env, **env), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, start_new_session=True, bufsize=0)  # communicate() does not see the buffer of readline()
        self.addCleanup(self.end, p)
        return p

    def end(self, p):
        """Also after a failure: the run stops its own processes."""
        if p.poll() is None:
            p.terminate()
            p.communicate(timeout=60)

    def wait_for(self, *paths):
        end = time.time() + 60
        while not all(os.path.exists(p) for p in paths):
            self.assertLess(time.time(), end)
            time.sleep(0.05)

    def interrupt(self, words, marks, number, **env):
        """Interrupt a run when all marks exist. Return its output and its folder."""
        p = self.start(*words, **env)
        self.wait_for(*marks)
        out = ""
        while "The output of the Python tests: " not in out:
            line = p.stdout.readline().decode()
            self.assertTrue(line, out)
            out += line
        folder = os.path.dirname(line.split(": ")[1].strip())
        other = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(300)", folder + "/tmp"], start_new_session=True)  # it reads the folder, but it is not ours
        self.addCleanup(other.wait)
        self.addCleanup(other.kill)
        log = read(folder + "/python.log")  # the owner can read it during the run
        p.send_signal(number)
        out += p.communicate(timeout=60)[0].decode()
        self.assertEqual(p.returncode, 130, out)
        self.assertIsNone(other.poll())
        for mark in marks:
            with self.assertRaises(ProcessLookupError):
                os.kill(int(read(mark)), 0)
        return log, out, folder

    def slow(self):
        """Both parts start a process in a new session, which writes its number."""
        one, two = self.top + "/one", self.top + "/two"
        sleep = "%s -c \"import os, time; os.setsid(); f = open('%%s.new', 'w'); f.write(str(os.getpid())); f.close(); os.rename('%%s.new', '%%s'); time.sleep(300)\"" % sys.executable
        self.installer(GOOD + "begin 'slow'; (\n%s\nend) 2>&1 | collect &\n" % (sleep % (one, one, one)))
        self.python("print('it started', flush=True); subprocess.call(%r, shell=True)" % (sleep % (two, two, two)))
        self.commit()
        return one, two

    @unittest.skipIf((os.cpu_count() or 1) < 2, "one core: the parts do not run at the same time")
    def test_interrupt_parallel(self):
        one, two = self.slow()
        for number in (signal.SIGINT, signal.SIGTERM):
            with self.subTest(number):
                log, out, folder = self.interrupt(("installer", "python"), (one, two), number, JOBS="2")
                self.assertIn("it started", log)
                self.assertIn("it started", out)
                self.assertIn("- good\n", out)
                self.assertFalse(os.path.exists(folder))
                os.remove(one)
                os.remove(two)

    def test_interrupt_one_by_one(self):
        """First in the installer tests, then in the Python tests."""
        one, two = self.slow()
        _, out, folder = self.interrupt(("installer", "python"), (one,), signal.SIGINT, JOBS="1")
        self.assertIn("- good\n", out)
        self.assertFalse(os.path.exists(two))
        self.assertFalse(os.path.exists(folder))
        _, out, folder = self.interrupt(("python",), (two,), signal.SIGINT, JOBS="1")
        self.assertIn("it started", out)
        self.assertFalse(os.path.exists(folder))

    def test_the_group_of_a_finished_command_is_forgotten(self):
        """The system can use its number again. The first file finishes, and the second file interrupts the run."""
        self.write("repo/tests/test_y.py", "import os, signal, time\nopen(%r, 'w').write(str(os.getpgrp()))\nos.kill(os.getppid(), signal.SIGINT)\ntime.sleep(300)\n" % (self.top + "/group"))
        self.commit()
        code = ("import sys; sys.path.insert(0, 'tests'); import run; real = run.stop\n"
                "def stop(root, started=()): print('groups:', *started); return real(root, started)\n"
                "run.stop = stop; sys.exit(run.main(['python']))")
        r = subprocess.run([sys.executable, "-c", code], cwd=self.repo, env=self.env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        self.assertEqual(r.returncode, 130, r.stdout.decode())
        self.assertIn("groups: %s\n" % read(self.top + "/group"), r.stdout.decode())

    def test_the_folder_stays_if_the_end_of_the_processes_is_not_certain(self):
        self.write("bin/ps", "#!/bin/sh\nexit 1\n", 0o755)
        p = self.start("python", PATH=self.top + "/bin:" + self.env["PATH"])
        out = p.communicate(timeout=60)[0].decode()
        self.assertEqual(p.returncode, 1, out)
        folder = out.split("Their folder stays: ")[1].split("\n")[0]
        self.assertTrue(os.path.isfile(folder + "/python.log"))
        subprocess.run(["chmod", "-R", "u+w", folder], check=True)
        shutil.rmtree(folder)

    def test_the_shared_home_is_read_only(self):
        self.python("open(os.path.expanduser('~/x'), 'w')")
        self.commit()
        self.assertEqual(self.run_py("python"), 0 if os.getuid() == 0 else 1, self.out)
        self.assertIn("PermissionError", self.out)


class Cases(Base):
    def cases(self, text, jobs="4"):
        """Run the script with each shell. Return the exit statuses and the last lines."""
        self.installer(text)
        results = []
        for shell in SHELLS:
            r = subprocess.run([shell, "tests/installer_test.sh"], cwd=self.repo, env=dict(self.env, JOBS=jobs), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.out = r.stdout.decode()
            results.append((r.returncode, self.out.splitlines()[-1]))
        self.assertEqual(len(set(results)), 1, results)
        return results[0]

    def test_output_in_the_order_of_the_cases(self):
        text = "".join("begin 'case %d'; (\nsleep %s\ncheck 'ok' true\nend) 2>&1 | collect &\n" % (i, 1 if i == 1 else 0) for i in range(1, 8))
        self.assertEqual(self.cases(text), (0, "7 checks passed, 0 failed"))
        self.assertEqual([line for line in self.out.splitlines() if line.startswith("- ")], ["- case %d" % i for i in range(1, 8)])

    def test_a_result_that_is_not_valid_is_a_failure(self):
        for result in ("", "\\n", "1", "1 ", " 1", "1 0 0", "x 0", "1 x", "-1 0", "1 -1", "08 0", "1 0\\n1 0"):
            with self.subTest(result):
                bad = "begin 'bad'; (\ncheck 'x' false\nprintf '%s' >\"$WORK/count$case_no\"\n) 2>&1 | collect &\n" % result
                self.assertEqual(self.cases(bad + GOOD), (1, "1 checks passed, 1 failed"), self.out)

    def test_each_command_of_a_case_has_the_home_folder_of_the_case(self):
        case = "begin 'x'; (\ncheck 'home' [ \"$HOME\" = \"$WORK/home$case_no\" ]\ncheck 'tmp' [ \"$TMPDIR\" = \"$WORK/shell-tmp$case_no\" -a -d \"$TMPDIR\" ]\nend) 2>&1 | collect &\n"
        self.assertEqual(self.cases(case * 4), (0, "8 checks passed, 0 failed"), self.out)

    @unittest.skipIf(os.getuid() == 0, "root ignores folder permissions")
    def test_a_write_to_a_shared_file_fails(self):
        shared = "mkdir \"$WORK/shared\"\necho old >\"$WORK/shared/file\"\nfreeze \"$WORK/shared\"\n"
        case = "begin 'x'; (\ncheck 'write' sh -c 'echo new >\"$1\"' - \"$WORK/shared/%s\"\ncheck 'old' [ \"$(cat \"$WORK/shared/file\")\" = old ]\nend) 2>&1 | collect &\n"
        self.assertEqual(self.cases(shared + case % "file" + case % "new"), (1, "2 checks passed, 2 failed"), self.out)
        self.assertIn("ermission denied", self.out)
        copy = "begin 'x'; (\ncopy_of \"$WORK/shared\" \"$H/copy\"\necho new >\"$H/copy/file\"\ncheck 'copy' [ \"$(cat \"$H/copy/file\")\" = new ]\nend) 2>&1 | collect &\n"
        self.assertEqual(self.cases(shared + copy), (0, "1 checks passed, 0 failed"), self.out)

    def test_a_case_that_stops_is_a_failure(self):
        self.assertEqual(self.cases("begin 'bad'; (\nexit 0\nend) 2>&1 | collect &\n" + GOOD), (1, "1 checks passed, 1 failed"))

    def test_a_lost_collector_does_not_stop_the_other_cases(self):
        for jobs in ("1", "4"):
            with self.subTest(jobs):
                self.assertEqual(self.cases("begin 'lost'; (\nend) 2>&1 | false &\n" + GOOD * 5, jobs), (1, "5 checks passed, 1 failed"), self.out)

    def test_a_case_without_the_structure_is_a_failure(self):
        self.assertEqual(self.cases(GOOD + "begin 'old'\ncheck 'x' false\n" + GOOD, "1")[0], 1)

    def test_a_very_large_number_of_jobs(self):
        for jobs in ("9999", "99999999", "9" * 30):
            self.assertEqual(self.cases(GOOD * 3, jobs), (0, "3 checks passed, 0 failed"))


if __name__ == "__main__":
    unittest.main()
