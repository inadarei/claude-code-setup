"""Tests for run.py and cases.sh (docs/testing.md). Each test has a new repository with copies of the two files and small test files, and a new home folder."""
import os, shutil, signal, subprocess, sys, tempfile, time, unittest

TESTS = os.path.dirname(os.path.abspath(__file__))
SHELLS = [s for s in ("/bin/sh", shutil.which("dash")) if s]
SCRIPT = """#!/bin/sh
ROOT=$(cd "$(dirname "$0")/.." && pwd) || exit 1
WORK=$(mktemp -d "$TMPDIR/cases.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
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
        self.assertEqual((os.listdir(self.tmp), [n for n in os.listdir(self.repo + "/tests") if n.startswith(".run-")]), ([], []), self.out)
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
                    "        self.assertTrue(os.environ['TMPDIR'].startswith(%r) and os.path.isdir(os.environ['TEST_BASE']))\n"
                    "        self.assertEqual([subprocess.run([n, 'ls'], stderr=subprocess.DEVNULL).returncode for n in ('hc', 'gh')], [1, 1])" % (self.tmp + "/setup-tests-"))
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

    def test_interrupt(self):
        """Processes in other sessions also stop, before the program removes the folders."""
        sleep = "%s -c \"import os, time; os.setsid(); open('%%s', 'w').close(); time.sleep(300)\" \"$TMPDIR\"" % sys.executable
        one, two = self.top + "/one", self.top + "/two"
        self.installer(GOOD + "begin 'slow'; (\n%s\nend) 2>&1 | collect &\n" % (sleep % one))
        self.python("print('it started', flush=True); subprocess.call(%r, shell=True)" % (sleep % two))
        self.commit()
        for number, status in ((signal.SIGINT, 130), (signal.SIGTERM, 130)):
            with self.subTest(number):
                p = subprocess.Popen([sys.executable, "tests/run.py", "installer", "python"], cwd=self.repo, env=self.env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                     stderr=subprocess.STDOUT, start_new_session=True)
                end = time.time() + 60
                while not (os.path.exists(one) and os.path.exists(two)):
                    self.assertLess(time.time(), end)
                    time.sleep(0.05)
                log = [os.path.join(d, "python.log") for d, _, files in os.walk(self.tmp) if "python.log" in files]
                self.assertIn("it started", read(log[0]))  # the owner can read it during the run
                p.send_signal(number)
                out = p.communicate(timeout=60)[0].decode()
                self.assertEqual(p.returncode, status, out)
                self.assertIn("- good\n", out)
                self.assertIn("it started", out)
                self.assertEqual(os.listdir(self.tmp), [])
                self.assertNotIn(self.tmp, subprocess.check_output(["ps", "-A", "-o", "command="]).decode("utf-8", "replace"))
                os.remove(one)
                os.remove(two)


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
