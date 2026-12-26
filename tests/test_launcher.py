"""Tests for the launcher guard.sh in a project (ADR-41) and in the home folder (ADR-43): a guard that cannot run never blocks, and warns at the start.
The commands come from a real installation. Each case runs with sh and with dash. Temporary folders only."""
import json, os, re, shutil, subprocess, sys, tempfile, time, unittest

TESTS = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(TESTS)
BASE = os.path.realpath(tempfile.mkdtemp(prefix=".launcher-test-", dir=os.environ.get("TEST_BASE") or TESTS))  # not in /tmp: temporary files are free for the guard
SHELLS = [s for s in ("/bin/sh", shutil.which("dash")) if s]
TOOLS = ("dirname", "grep", "git", "cat")  # the commands that guard.sh and the entries use
GOOD = None  # the installed guard.py
REPAIR = "curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh"
FOLDERS = {"claude": ".claude", "codex": ".codex", "pi": ".pi/agent"}  # in the home folder


def setUpModule():
    os.makedirs(BASE, exist_ok=True)  # pytest can use the module again after tearDownModule


def tearDownModule():
    shutil.rmtree(BASE)


def write(path, text, mode=None):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    if mode:
        os.chmod(path, mode)


def project():
    """A new project with the installation of this checkout."""
    folder = tempfile.mkdtemp(dir=BASE) + "/a project"
    subprocess.run(["git", "init", "-q", "-b", "main", folder], check=True)
    write(folder + "/src/a.py", "a\n")
    env = {"HOME": BASE, "PATH": os.environ["PATH"], "INSTALLER_REPO_RAW": "file://" + ROOT}
    r = subprocess.run(["sh", ROOT + "/installer.sh", "--project"], cwd=folder, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    assert r.returncode == 0, r.stdout.decode()
    return folder


def home():
    """A new home folder with the installation of this checkout. A stand-in for codex accepts each file."""
    folder = tempfile.mkdtemp(dir=BASE) + "/a home"
    for name in FOLDERS.values():
        os.makedirs(os.path.join(folder, name))
    write(folder + "/bin/codex", "#!/bin/sh\necho 'network_proxy  x  true'\n", 0o755)
    env = {"HOME": folder, "PATH": folder + "/bin:" + os.environ["PATH"], "INSTALLER_REPO_RAW": "file://" + ROOT}
    r = subprocess.run(["sh", ROOT + "/installer.sh"], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    assert r.returncode == 0, r.stdout.decode()
    return folder


def path_with(shell, python):
    """A folder for PATH with the shell as sh, the tools, and python3: True (works), None (missing), or the text of a script."""
    folder = tempfile.mkdtemp(dir=BASE)
    os.symlink(shell, folder + "/sh")
    for tool in TOOLS:
        os.symlink(shutil.which(tool), folder + "/" + tool)
    if python is True:
        python = '#!/bin/sh\nexec "%s" "$@"\n' % sys.executable
    if python:
        write(folder + "/python3", python, 0o755)
    return folder


def entries(folder):
    """The commands of our entries: {(tool, start): command}."""
    found = {}
    if os.path.exists(folder + "/.pi/agent"):  # a home folder. The Codex entries have the full path of the first installation.
        with open(folder + "/.claude/settings.json") as f:
            for event, items in json.load(f)["hooks"].items():
                found.update({("claude", event == "SessionStart"): h["command"] for e in items for h in e["hooks"] if "guard" in h["command"]})
        with open(folder + "/.codex/config.toml") as f:
            commands = [json.loads(c) for c in re.findall(r'(?m)^command = (".*")$', f.read())]
        found.update({("codex", "codex start" in c): re.sub(r"'[^']*(/\.codex/[^']*)'", lambda m: "'%s%s'" % (folder, m[1]), c, count=1) for c in commands if "guard" in c})
        found.update({("pi", start): "sh '%s/.pi/agent/claude-code-setup/guard.sh' pi%s" % (folder, " start" * start) for start in (False, True)})
        return found
    for tool, name in (("claude", ".claude/settings.json"), ("codex", ".codex/hooks.json")):
        with open(os.path.join(folder, name)) as f:
            for event, items in json.load(f)["hooks"].items():
                for e in items:
                    for h in e["hooks"]:
                        found[(tool, event == "SessionStart")] = h["command"]
    found[("pi", False)], found[("pi", True)] = "sh .claude-code-setup/guard.sh pi", "sh .claude-code-setup/guard.sh pi start"  # as the extension
    return found


def call(folder, shell, path, tool, command=None, role=None, errors=False):
    """Run our entry as the tool does. Return the decision, "continue", or "warning: <reason>"."""
    start = command is None
    event = {"tool_name": "bash" if tool == "pi" else "Bash", "tool_input": {"command": command or ""}, "cwd": folder}
    env = {"HOME": folder if os.path.exists(folder + "/.pi/agent") else BASE, "PATH": path, "CLAUDE_PROJECT_DIR": folder, **({"AGENT_ROLE": role} if role else {})}
    r = subprocess.run([shell, "-c", entries(folder)[(tool, start)]], cwd=folder, input=json.dumps(event).encode(), env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
    assert (r.returncode == 0 or tool == "pi" and errors) and (errors or not r.stderr), (r.returncode, r.stderr)
    out = r.stdout.decode().strip()
    if not out or start and out == "{}":
        return "continue"
    answer = json.loads(out)
    if "systemMessage" in answer:
        assert start, answer
        assert answer["systemMessage"].endswith(" Repair: " + REPAIR + ("" if env["HOME"] == folder else " -s -- --project")), answer
        return "warning: " + answer["systemMessage"].split("because ")[1].split(". Agents")[0]
    return answer["hookSpecificOutput"]["permissionDecision"]


class Launcher(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.installed = project()
        global GOOD
        with open(cls.installed + "/.claude-code-setup/guard.py") as f:
            GOOD = f.read()

    def case(self, guard=True, launcher=True, python=True):
        """A copy of the project with a changed guard.py or guard.sh (None: missing)."""
        folder = tempfile.mkdtemp(dir=BASE) + "/a project"
        shutil.copytree(self.installed, folder, symlinks=True)
        for name, text in (("guard.py", guard), ("guard.sh", launcher)):
            target = folder + "/.claude-code-setup/" + name
            if text is None:
                os.unlink(target)
            elif text is not True:
                write(target, text)
        return folder

    def test_the_entries(self):
        end = (" start | grep . || printf '%s\\n' '{\"systemMessage\": \"inadarei\\u0027s Claude Code Setup: the guard is off, because guard.sh is missing or damaged. "
               "Agents can change code and push without the usual limits. Repair: " + REPAIR + " -s -- --project\"}'")
        self.assertEqual(entries(self.installed), {
            ("claude", False): 'sh "${CLAUDE_PROJECT_DIR}/.claude-code-setup/guard.sh" claude || exit 0',
            ("claude", True): 'sh "${CLAUDE_PROJECT_DIR}/.claude-code-setup/guard.sh" claude' + end,
            ("codex", False): 'sh "$(git rev-parse --show-toplevel)/.claude-code-setup/guard.sh" codex || exit 0',
            ("codex", True): 'sh "$(git rev-parse --show-toplevel)/.claude-code-setup/guard.sh" codex' + end,
            ("pi", False): "sh .claude-code-setup/guard.sh pi", ("pi", True): "sh .claude-code-setup/guard.sh pi start"})
        with open(self.installed + "/.claude/settings.json") as f:
            text = f.read()
        self.assertNotIn("onFailure", text)  # a timeout continues
        self.assertNotIn("python3", text + open(self.installed + "/.codex/hooks.json").read())
        for name in (".claude/settings.json", ".codex/hooks.json"):
            with open(os.path.join(self.installed, name)) as f:
                for items in json.load(f)["hooks"].values():
                    self.assertEqual([h["timeout"] for e in items for h in e["hooks"]], [10])

    def test_a_guard_that_works(self):
        for shell in SHELLS:
            path = path_with(shell, True)
            for tool in ("claude", "codex", "pi"):
                with self.subTest(shell=shell, tool=tool):
                    self.assertEqual(call(self.installed, shell, path, tool), "continue")  # no warning
                    self.assertEqual(call(self.installed, shell, path, tool, "cat .env"), "deny")
                    self.assertEqual(call(self.installed, shell, path, tool, "git push origin main", "worker"), "deny")
                    self.assertNotEqual(call(self.installed, shell, path, tool, "ls"), "deny")
                    if tool != "codex":  # a Codex lead has the limits of its sandbox, not of the hook
                        self.assertEqual(call(self.installed, shell, path, tool, "rm src/a.py"), "deny")
                        self.assertNotEqual(call(self.installed, shell, path, tool, "rm src/a.py", "worker"), "deny")

    def test_a_guard_that_cannot_run_does_not_block(self):
        cases = {
            "no python3": ({}, None, "python3 was not found (install it first)"),
            "python3 fails": ({}, "#!/bin/sh\nexit 1\n", "guard.py does not work"),
            "python3 is slow and fails": ({}, "#!/bin/sh\nsleep 1\nexit 9\n", "guard.py does not work"),
            "guard.py is missing": ({"guard": None}, True, "guard.py does not work"),
            "a merge conflict in guard.py": ({"guard": "<<<<<<< HEAD\n" + GOOD}, True, "guard.py does not work"),
            "guard.py crashes": ({"guard": "import sys\nsys.exit(3)\n"}, True, "guard.py does not work"),
            "guard.py prints text that is not JSON": ({"guard": "print('x')\n"}, True, "guard.py does not work"),
            "guard.py raises an error": ({"guard": "raise ValueError('x')\n"}, True, "guard.py does not work"),
            "guard.py is slow": ({"guard": "import time\ntime.sleep(8)\n"}, True, "guard.py does not work"),
            "guard.sh is missing": ({"launcher": None}, True, None),
            "a merge conflict in guard.sh": ({"launcher": "<<<<<<< HEAD\n" + open(ROOT + "/hooks/guard.sh").read()}, True, None),
            "guard.sh is empty": ({"launcher": ""}, True, None),
        }
        for name, (files, python, reason) in cases.items():
            folder = self.case(**files)
            for shell in SHELLS:
                path = path_with(shell, python)
                for tool in ("claude", "codex", "pi"):
                    if "slow" in name and (shell, tool) != (SHELLS[-1], "claude"):
                        continue  # one time is sufficient
                    with self.subTest(name, shell=shell, tool=tool):
                        before = time.time()
                        start = call(folder, shell, path, tool, errors=reason is None)
                        self.assertLess(time.time() - before, 8)  # the hook has 10 seconds
                        if reason:
                            self.assertEqual(start, "warning: " + reason)
                        elif tool != "pi":  # the extension starts guard.sh without "|| exit 0", and continues on an error
                            self.assertEqual(start, "warning: guard.sh is missing or damaged")  # from the entry itself
                        if tool == "pi" and reason is None:
                            continue
                        for command in ("cat .env",) if "slow" in name else ("rm src/a.py", "cat .env", "ls"):
                            self.assertEqual(call(folder, shell, path, tool, command, errors=reason is None), "continue")

    def test_a_guard_that_runs_but_does_not_refuse(self):
        folder = self.case(guard='print(\'{"hookSpecificOutput": {"permissionDecision": "allow"}}\')\n')
        for tool in ("claude", "codex", "pi"):
            with self.subTest(tool):
                self.assertEqual(call(folder, "/bin/sh", path_with("/bin/sh", True), tool), "warning: guard.py does not work")
                self.assertEqual(call(folder, "/bin/sh", path_with("/bin/sh", True), tool, "cat .env"), "allow")  # its answer goes to the tool

    def test_python_3_6_and_3_7(self):
        with open(ROOT + "/hooks/guard.py") as f:
            text = f.read()
        import ast
        ast.parse(text, feature_version=(3, 6))  # the syntax
        self.assertNotIn("shlex.join(", text)  # Python 3.8
        found = [p for p in (shutil.which("python3.6"), shutil.which("python3.7")) if p]
        if not found:
            self.skipTest("not checked: there is no python3.6 or python3.7 on this computer")
        for python in found:
            event = {"tool_name": "Bash", "tool_input": {"command": "bash -c 'rm src/a.py'"}, "cwd": self.installed}
            r = subprocess.run([python, ROOT + "/hooks/guard.py"], input=json.dumps(event).encode(), stdout=subprocess.PIPE, check=True)
            self.assertEqual(json.loads(r.stdout)["hookSpecificOutput"]["permissionDecision"], "deny")

    def test_the_warning_text(self):
        folder = self.case(guard=None)
        event = {"tool_name": "Bash", "tool_input": {"command": ""}, "cwd": folder}
        r = subprocess.run(["sh", folder + "/.claude-code-setup/guard.sh", "claude", "start"], input=json.dumps(event).encode(), stdout=subprocess.PIPE, check=True)
        self.assertEqual(json.loads(r.stdout), {"systemMessage": "inadarei's Claude Code Setup: the guard is off, because guard.py does not work. Agents can change code and push without the usual limits. Repair: " + REPAIR + " -s -- --project"})


class Home(Launcher):
    """The same tests with the installation in a home folder (ADR-43)."""
    @classmethod
    def setUpClass(cls):
        cls.installed = home()
        global GOOD
        with open(cls.installed + "/.claude/hooks/guard.py") as f:
            GOOD = f.read()

    def case(self, guard=True, launcher=True, python=True):
        folder = tempfile.mkdtemp(dir=BASE) + "/a home"
        shutil.copytree(self.installed, folder, symlinks=True)
        files = [(name + "/claude-code-setup/guard.sh", launcher) for name in FOLDERS.values()]
        files += [(".claude/hooks/guard.py", guard), (".codex/hooks/guard.py", guard), (".pi/agent/claude-code-setup/guard.py", guard)]
        for name, text in files:
            if text is None:
                os.unlink(os.path.join(folder, name))
            elif text is not True:
                write(os.path.join(folder, name), text)
        return folder

    def test_the_entries(self):
        found = entries(self.installed)
        self.assertEqual(found[("claude", False)], 'sh "$HOME/.claude/claude-code-setup/guard.sh" claude || exit 0')
        self.assertEqual(found[("codex", False)], "sh '%s/.codex/claude-code-setup/guard.sh' codex || exit 0" % self.installed)
        with open(self.installed + "/.claude/settings.json") as f:
            self.assertNotIn("onFailure", f.read())

    def test_the_warning_text(self):
        """call() examines the repair command in each case."""

    test_python_3_6_and_3_7 = None  # the same guard.py

    def test_pi_does_not_use_a_guard_of_the_hooks_folder(self):
        folder = self.case(guard=None)
        write(folder + "/.pi/agent/hooks/guard.py", GOOD)
        path = path_with("/bin/sh", True)
        self.assertEqual(call(folder, "/bin/sh", path, "pi"), "warning: guard.py does not work")
        self.assertEqual(call(folder, "/bin/sh", path, "pi", "cat .env"), "continue")

    def test_a_project_does_not_use_a_guard_of_its_own_hooks_folder(self):
        folder = project()
        os.mkdir(folder + "/hooks")
        shutil.move(folder + "/.claude-code-setup/guard.py", folder + "/hooks/guard.py")
        self.assertEqual(call(folder, "/bin/sh", path_with("/bin/sh", True), "claude"), "warning: guard.py does not work")


if __name__ == "__main__":
    unittest.main(verbosity=2)
