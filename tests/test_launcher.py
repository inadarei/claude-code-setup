"""Tests for the launcher guard.sh in a project (ADR-41): a guard that cannot run never blocks, and warns at the start.
The commands come from a real project installation. Each case runs with sh and with dash. Temporary folders only."""
import json, os, shutil, subprocess, sys, tempfile, unittest

TESTS = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(TESTS)
BASE = os.path.realpath(tempfile.mkdtemp(prefix=".launcher-test-", dir=TESTS))  # not in /tmp: temporary files are free for the guard
SHELLS = [s for s in ("/bin/sh", shutil.which("dash")) if s]
TOOLS = ("dirname", "grep", "git", "cat")  # the commands that guard.sh and the entries use
GOOD = None  # the installed guard.py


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
    env = {"HOME": BASE, "PATH": path, "CLAUDE_PROJECT_DIR": folder, **({"AGENT_ROLE": role} if role else {})}
    r = subprocess.run([shell, "-c", entries(folder)[(tool, start)]], cwd=folder, input=json.dumps(event).encode(), env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
    assert (r.returncode == 0 or tool == "pi" and errors) and (errors or not r.stderr), (r.returncode, r.stderr)
    out = r.stdout.decode().strip()
    if not out:
        return "continue"
    answer = json.loads(out)
    if "systemMessage" in answer:
        assert start, answer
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
        claude, codex = entries(self.installed)[("claude", False)], entries(self.installed)[("codex", False)]
        self.assertEqual(entries(self.installed), {
            ("claude", False): 'sh "${CLAUDE_PROJECT_DIR}/.claude-code-setup/guard.sh" claude || exit 0',
            ("claude", True): 'sh "${CLAUDE_PROJECT_DIR}/.claude-code-setup/guard.sh" claude start || exit 0',
            ("codex", False): 'sh "$(git rev-parse --show-toplevel)/.claude-code-setup/guard.sh" codex || exit 0',
            ("codex", True): 'sh "$(git rev-parse --show-toplevel)/.claude-code-setup/guard.sh" codex start || exit 0',
            ("pi", False): "sh .claude-code-setup/guard.sh pi", ("pi", True): "sh .claude-code-setup/guard.sh pi start"})
        with open(self.installed + "/.claude/settings.json") as f:
            text = f.read()
        self.assertNotIn("onFailure", text)  # a timeout continues
        self.assertNotIn("python3", text + open(self.installed + "/.codex/hooks.json").read())
        for name in (".claude/settings.json", ".codex/hooks.json"):
            with open(os.path.join(self.installed, name)) as f:
                for items in json.load(f)["hooks"].values():
                    self.assertEqual([h["timeout"] for e in items for h in e["hooks"]], [10])
        self.assertTrue(claude and codex)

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
            "no python3": ({}, None, "python3 was not found"),
            "python3 fails": ({}, "#!/bin/sh\nexit 1\n", "guard.py does not work"),
            "python3 is slow and fails": ({}, "#!/bin/sh\nsleep 1\nexit 9\n", "guard.py does not work"),
            "guard.py is missing": ({"guard": None}, True, "guard.py does not work"),
            "a merge conflict in guard.py": ({"guard": "<<<<<<< HEAD\n" + GOOD}, True, "guard.py does not work"),
            "guard.py crashes": ({"guard": "import sys\nsys.exit(3)\n"}, True, "guard.py does not work"),
            "guard.py prints text that is not JSON": ({"guard": "print('x')\n"}, True, "guard.py does not work"),
            "guard.sh is missing": ({"launcher": None}, True, None),
            "a merge conflict in guard.sh": ({"launcher": "<<<<<<< HEAD\n" + open(ROOT + "/hooks/guard.sh").read()}, True, None),
            "guard.sh is empty": ({"launcher": ""}, True, None),
        }
        for name, (files, python, reason) in cases.items():
            folder = self.case(**files)
            for shell in SHELLS:
                path = path_with(shell, python)
                for tool in ("claude", "codex", "pi"):
                    with self.subTest(name, shell=shell, tool=tool):
                        start = call(folder, shell, path, tool, errors=reason is None)
                        if reason:
                            self.assertEqual(start, "warning: " + reason)
                        elif tool != "pi":  # the extension starts guard.sh without "|| exit 0", and continues on an error
                            self.assertEqual(start, "continue")  # without guard.sh, there is no warning
                        if tool == "pi" and reason is None:
                            continue
                        for command in ("rm src/a.py", "cat .env", "ls"):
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
        self.assertEqual(json.loads(r.stdout), {"systemMessage": "inadarei's Claude Code Setup: the guard is off, because guard.py does not work. Agents can change code and push without the usual limits."})


if __name__ == "__main__":
    unittest.main(verbosity=2)
