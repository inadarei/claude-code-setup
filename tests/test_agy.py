"""Tests for Antigravity (ADR-44): guard.py agy, guard.sh agy, update_check.py agy, and the installer.
The input is the one of the live probe with agy 1.6.1. No test starts agy: there is no false model for it."""
import atexit, json, os, pty, shutil, subprocess, sys, tempfile, unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GUARD, LAUNCHER, CHECK = (os.path.join(ROOT, "hooks", n) for n in ("guard.py", "guard.sh", "update_check.py"))
BASE = tempfile.mkdtemp(prefix=".agy-test-", dir=os.path.dirname(os.path.abspath(__file__)))  # not in /tmp: temporary files are free
atexit.register(shutil.rmtree, BASE, True)  # a pytest worker that runs no test of this file also makes the folder
REPO, HOME = os.path.join(BASE, "repo"), os.path.join(BASE, "home")
SET = "inadarei-claude-code-setup"


def setUpModule():
    subprocess.run(["git", "init", "-q", "-b", "main", REPO], check=True)
    os.makedirs(REPO + "/docs")
    os.makedirs(HOME + "/.claude")


def tearDownModule():
    shutil.rmtree(BASE)


def env(role=None, **more):
    e = dict({k: v for k, v in os.environ.items() if k != "AGENT_ROLE"}, **dict({"HOME": HOME}, **more))
    if role:
        e["AGENT_ROLE"] = role
    return e


def event(tool, args, sub=False):
    return json.dumps({"conversationId": "c2" if sub else "c1", "rootConversationId": "c1", "cwd": REPO, "hookEventName": "PreToolUse",
                       "toolCall": {"id": "call_1", "name": tool, "args": args}, "workspacePaths": [REPO], "lastUserInput": "x"}).encode()


def decision(command, data, role=None, **more):
    r = subprocess.run(command, input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env(role, **more), timeout=30)
    assert r.returncode == 0, r.stderr
    if not r.stdout:
        return None
    answer = json.loads(r.stdout)
    assert set(answer) <= {"decision", "reason", "overwrite"} and answer["reason"], answer
    return answer["decision"]


def guard(tool, args, role=None, sub=False):
    return decision([sys.executable, GUARD, "agy"], event(tool, args, sub), role)


class Guard(unittest.TestCase):
    def check(self, want, calls, **who):
        for tool, args in calls:
            with self.subTest(tool=tool, args=args, **who):
                self.assertEqual(guard(tool, args, **who), want)

    def test_lead(self):
        self.check(None, [("run_command", {"CommandLine": "ls -la", "WaitMsBeforeAsync": 5000}), ("run_command", {"CommandLine": "echo x > docs/a.md"}),
                          ("write_file", {"Path": REPO + "/docs/a.md", "Content": "x"}), ("edit_file", {"Path": REPO + "/README.md", "Target": "a", "Replacement": "b"}),
                          ("read_file", {"Path": REPO + "/src/a.py"}), ("send_message", {"Message": "x", "Recipient": "c0"}),
                          ("manage_subagents", {"Action": "list"}), ("call_mcp_tool", {"ServerName": "s", "ToolName": "t", "Arguments": {}})])
        self.check("deny", [("run_command", {"CommandLine": "rm src/a.py"}), ("run_command", {"CommandLine": "gh pr merge 1"}),
                            ("write_file", {"Path": REPO + "/src/a.py", "Content": "x"}), ("edit_file", {"Path": REPO + "/AGENTS.md", "Target": "a", "Replacement": "b"}),
                            ("write_to_file", {"TargetFile": REPO + "/src/a.py"}), ("write_file", {"Path": "src/a.py"})])
        self.check("force_ask", [("run_command", {"CommandLine": "sudo ls"}), ("run_command", {"CommandLine": "echo 'not closed"}),
                                 ("run_command", {"CommandLine": "env AGENT_ROLE=worker agy --mode auto --model flash -i 'You are a worker.'"}),
                                 ("invoke_subagent", {"Model": "flash", "Prompt": "x", "Role": "r", "TypeName": "self", "Workspace": "inherit"}),
                                 ("invoke_subagent", {"Subagents": [{"Prompt": "x", "Role": "r", "TypeName": "research"}]}),
                                 ("define_subagent", {"name": "w", "description": "d", "system_prompt": "p"})])

    def test_the_question_names_the_sub_agent(self):
        r = subprocess.run([sys.executable, GUARD, "agy"], input=event("invoke_subagent", {"Model": "flash", "Prompt": "x", "Role": "echo-runner", "TypeName": "self"}),
                           stdout=subprocess.PIPE, env=env(), check=True)
        self.assertEqual(json.loads(r.stdout)["reason"], "Start sub-agent: echo-runner | self | model flash")

    def test_worker_and_sub_agent(self):
        for who in ({"role": "worker"}, {"sub": True}):
            self.check(None, [("write_file", {"Path": REPO + "/src/a.py", "Content": "x"}), ("edit_file", {"Path": REPO + "/AGENTS.md"}),
                              ("run_command", {"CommandLine": "rm src/a.py"}), ("run_command", {"CommandLine": "git push origin my-branch"})], **who)
            self.check("deny", [("run_command", {"CommandLine": "git push origin main"}), ("run_command", {"CommandLine": "gh pr merge 1"}),
                                ("run_command", {"CommandLine": "agy -p x"}), ("invoke_subagent", {"Prompt": "x", "TypeName": "self"}),
                                ("define_subagent", {"name": "w"}), ("run_command", {"CommandLine": "echo 'x; git push origin main"})], **who)
            self.check("force_ask", [("run_command", {"CommandLine": "brew install x"})], **who)

    def test_secrets(self):
        ssh = os.path.join(HOME, ".ssh", "id_rsa")
        calls = [("read_file", {"Path": REPO + "/.env"}), ("read_file", {"Path": ".env.local"}), ("view_file", {"AbsolutePath": ssh}),
                 ("write_file", {"Path": REPO + "/docs/.env", "Content": "x"}), ("edit_file", {"Path": REPO + "/.env"}),
                 ("generate_image", {"Prompt": "x", "ImageName": "a", "ImagePaths": [REPO + "/a.png", ssh]}),
                 ("run_command", {"CommandLine": "cat .env"}), ("run_command", {"CommandLine": "echo 'x; cat ~/.ssh/id_rsa"})]
        for who in ({}, {"role": "worker"}, {"sub": True}):
            self.check("deny", calls, **who)
        self.check(None, [("read_file", {"Path": REPO + "/.env.example"})])

    def search(self, tool, args, **who):
        """Return (decision, overwrite) for a search tool."""
        r = subprocess.run([sys.executable, GUARD, "agy"], input=event(tool, args, **who), stdout=subprocess.PIPE, env=env(), check=True)
        answer = json.loads(r.stdout) if r.stdout else {}
        return answer.get("decision"), answer.get("overwrite")

    def test_searches_in_secret_folders_are_refused(self):
        ssh, home = os.path.join(HOME, ".ssh"), HOME
        os.makedirs(ssh, exist_ok=True)
        for tool, args in (("grep_search", {"SearchPath": ssh, "Query": "KEY"}), ("grep_search", {"SearchPath": ssh + "/keys", "Query": "KEY"}),
                           ("grep_search", {"SearchPath": REPO + "/.env", "Query": "KEY"}), ("grep_search", {"SearchPath": REPO, "Query": "K", "Includes": [".env*"]}),
                           ("grep_search", {"SearchPath": home, "Query": "K", "Includes": [".ssh/**"]}), ("find_by_name", {"SearchDirectory": ssh, "Pattern": "*"}),
                           ("list_dir", {"DirectoryPath": ssh})):
            for who in ({}, {"sub": True}):
                with self.subTest(tool=tool, args=args, **who):
                    self.assertEqual(self.search(tool, args, **who), ("deny", None))

    def test_a_project_search_excludes_the_env_files(self):
        excluded = ["!**/.env", "!**/.env.local", "!**/.env.production"]
        self.assertEqual(self.search("grep_search", {"SearchPath": REPO, "Query": "KEY"}), ("allow", {"Includes": excluded}))
        self.assertEqual(self.search("grep_search", {"SearchPath": REPO, "Query": "K", "Includes": ["*.py", "!dist"]}), ("allow", {"Includes": ["*.py", "!dist"] + excluded}))
        self.assertEqual(self.search("grep_search", {"SearchPath": REPO + "/README.md", "Query": "K"}), (None, None))  # one file: no glob
        self.assertEqual(self.search("find_by_name", {"SearchDirectory": REPO, "Pattern": "*"}), (None, None))  # only names
        self.assertEqual(self.search("list_dir", {"DirectoryPath": REPO}), (None, None))

    def test_damaged_input(self):
        """No toolCall, or no CommandLine: a lead gets a question, a worker gets nothing."""
        for data in (b'{"cwd": "/"}', event("run_command", {}), b"not json"):
            with self.subTest(data):
                self.assertEqual(decision([sys.executable, GUARD, "agy"], data), "force_ask")
                self.assertIsNone(decision([sys.executable, GUARD, "agy"], data, "worker"))
        self.assertIsNone(decision([sys.executable, GUARD, "agy"], event("run_command", {}, sub=True)))


class Launcher(unittest.TestCase):
    """guard.sh agy in a project (ADR-41): a guard that cannot run gives no output and exit 0."""
    def setUp(self):
        self.folder = tempfile.mkdtemp(dir=BASE)
        shutil.copy(LAUNCHER, self.folder)
        shutil.copy(GUARD, self.folder)

    def run_launcher(self, *args, data=b"", path=None):
        more = {"PATH": path} if path else {}
        r = subprocess.run(["/bin/sh", os.path.join(self.folder, "guard.sh"), "agy", *args], input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env(**more), timeout=30)
        self.assertEqual(r.returncode, 0)
        return r.stdout.decode()

    def warning(self):
        out = self.run_launcher("start")
        if json.loads(out) == {}:  # the guard operates (ADR-43)
            return None
        return json.loads(out)["injectSteps"][0]["systemMessage"]["systemMessage"]

    def test_answers_pass(self):
        self.assertEqual(json.loads(self.run_launcher(data=event("read_file", {"Path": REPO + "/.env"})))["decision"], "deny")
        self.assertIn("overwrite", json.loads(self.run_launcher(data=event("grep_search", {"SearchPath": REPO, "Query": "K"}))))
        self.assertEqual(self.run_launcher(data=event("read_file", {"Path": REPO + "/a.py"})), "")
        self.assertIsNone(self.warning())

    def test_a_guard_that_cannot_run(self):
        with open(os.path.join(self.folder, "guard.py"), "w") as f:
            f.write("<<<<<<< HEAD\n")  # a merge conflict
        self.assertEqual(self.run_launcher(data=event("read_file", {"Path": REPO + "/.env"})), "")
        self.assertIn("the guard is off, because guard.py does not work", self.warning())
        self.assertIn("Repair: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh", self.warning())
        self.assertTrue(self.warning().startswith("Tell the owner at the start of your first reply: "))
        os.unlink(os.path.join(self.folder, "guard.py"))
        self.assertEqual(self.run_launcher(data=event("run_command", {"CommandLine": "rm -rf src"})), "")

    def test_no_python(self):
        empty = tempfile.mkdtemp(dir=BASE)
        for tool in ("dirname", "grep"):
            os.symlink(shutil.which(tool), os.path.join(empty, tool))
        self.assertEqual(self.run_launcher(data=event("read_file", {"Path": REPO + "/.env"}), path=empty), "")
        out = json.loads(self.run_launcher("start", path=empty))
        self.assertIn("because python3 was not found", out["injectSteps"][0]["systemMessage"]["systemMessage"])


class UpdateCheck(unittest.TestCase):
    """update_check.py <folder> agy: only the note for the model, and only in an interactive session that is not a sub-agent."""
    NOW = 1797379200 + 12 * 3600  # 2026-12-16 12:00 UTC

    def setUp(self):
        self.home = tempfile.mkdtemp(dir=BASE)
        self.folder = os.path.join(self.home, "state")
        os.makedirs(self.folder)
        with open(os.path.join(self.folder, "version"), "w") as f:
            f.write("1.0\n")
        with open(os.path.join(self.folder, "update-check.json"), "w") as f:
            json.dump({"next": self.NOW + 3600, "latest": "1.1"}, f)  # no request

    def answer(self, parent, sub=False, args=("agy",)):
        tool = os.path.join(self.home, "bin", parent.split()[0])
        os.makedirs(os.path.dirname(tool), exist_ok=True)
        with open(tool, "w") as f:
            f.write('#!/bin/sh\nshift %d\nsh -c \'"$@"\' sh "$@"\n' % (len(parent.split()) - 1))  # the tool starts the hook with sh, as agy does
        os.chmod(tool, 0o755)
        clock = "import runpy, sys, time; time.time = lambda: %d; sys.argv.pop(0); runpy.run_path(sys.argv[0], run_name='__main__')" % self.NOW
        data = json.dumps({"conversationId": "c2" if sub else "c1", "rootConversationId": "c1", "hookEventName": "SessionStart"}).encode()
        r = subprocess.run([tool, *parent.split()[1:], sys.executable, "-c", clock, CHECK, self.folder, *args], input=data, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, env=dict(env(), TZ="UTC", INSTALLER_REPO_RAW="http://127.0.0.1:9"), timeout=30)
        self.assertEqual((r.returncode, r.stderr), (0, b""))
        return json.loads(r.stdout) if r.stdout else None

    def test_note_only(self):
        self.assertIsNone(self.answer("agy -p hello"))
        self.assertIsNone(self.answer("agy", sub=True))
        out = self.answer("agy --mode auto")
        self.assertEqual(list(out), ["injectSteps"])
        self.assertTrue(out["injectSteps"][0]["systemMessage"]["systemMessage"].startswith("Tell the owner once, at the start of your first reply: inadarei's Claude Code Setup 1.1"))
        self.assertIsNone(self.answer("agy"))  # one note a day
        self.assertEqual(list(self.answer("claude", args=())), ["systemMessage"])  # Claude Code keeps its line


def installer(home, *options, answers="", cwd=None):
    """Run installer.sh in a pseudo terminal, with one answer for each question. Return (status, output)."""
    e = {"HOME": home, "PATH": os.environ["PATH"], "INSTALLER_REPO_RAW": "file://" + ROOT, "TMPDIR": BASE, "PYTHONDONTWRITEBYTECODE": "1"}
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(cwd or home)
        os.execve("/bin/sh", ["sh", os.path.join(ROOT, "installer.sh"), *options], e)
    out, sent, answers = b"", 0, answers.split(",")
    while True:
        try:
            data = os.read(fd, 4096)
        except OSError:
            break
        if not data:
            break
        out += data
        while out.count(b"[N/y] ") + out.count(b"[Y/n] ") > sent:
            os.write(fd, (answers[sent] if sent < len(answers) else "").encode() + b"\n")
            sent += 1
    os.close(fd)
    return os.waitpid(pid, 0)[1] >> 8, out.decode().replace("\r\n", "\n")


class Installer(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.mkdtemp(dir=BASE)
        self.config = os.path.join(self.home, ".gemini", "config")
        self.hooks = os.path.join(self.config, "hooks.json")

    def read(self, path=None):
        with open(path or self.hooks) as f:
            return json.load(f)

    def write(self, data, path=None):
        os.makedirs(os.path.dirname(path or self.hooks), exist_ok=True)
        with open(path or self.hooks, "w") as f:
            f.write(data if isinstance(data, str) else json.dumps(data))

    def test_new_file(self):
        os.makedirs(os.path.join(self.home, ".gemini"))
        status, out = installer(self.home)
        self.assertEqual(status, 0, out)
        ours = self.read()[SET]
        self.assertEqual(list(self.read()), [SET])
        command = ours["PreToolUse"][0]["hooks"][0]["command"]
        self.assertEqual((ours["PreToolUse"][0]["matcher"], command), ("*", 'sh "$HOME/.gemini/config/claude-code-setup/guard.sh" agy || exit 0'))
        self.assertIn("update_check.py", ours["SessionStart"][1]["command"])
        for name in ("guard.py", "update_check.py", "version"):
            self.assertTrue(os.path.isfile(os.path.join(self.config, "claude-code-setup", name)))
        self.assertTrue(os.path.isfile(os.path.join(self.config, "claude-code-setup", "guard.sh")))
        start = [h["command"] for h in ours["SessionStart"] if "start" in h["command"].split()][0]
        # ADR-43: a working guard refuses. A guard that cannot run lets the call continue, and the session gets a warning with the repair command.
        run = lambda: decision(["/bin/sh", "-c", command], event("read_file", {"Path": REPO + "/.env"}), HOME=self.home)
        warning = lambda: subprocess.run(["/bin/sh", "-c", start], stdout=subprocess.PIPE, env=env(HOME=self.home), check=True).stdout.decode()
        self.assertEqual((run(), warning()), ("deny", "{}\n"))  # a guard that operates gives {} (ADR-43)
        repair = "Repair: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh"
        for missing in ("guard.py", "guard.sh"):
            os.unlink(os.path.join(self.config, "claude-code-setup", missing))
            with self.subTest(missing=missing):
                self.assertIsNone(run())
                text = json.loads(warning())["injectSteps"][0]["systemMessage"]["systemMessage"]
                self.assertIn("the guard is off", text)
                self.assertTrue(text.endswith(repair), text)

    def test_merge_keeps_other_hook_sets(self):
        mine = {"zeta": {"PreToolUse": [{"matcher": "run_command", "hooks": [{"command": "./lint.sh"}]}]}, "alpha": {"enabled": False, "Stop": []}}
        self.write(mine)
        status, out = installer(self.home, answers="n")
        self.assertEqual((status, self.read()), (0, mine), out)
        status, out = installer(self.home, answers="y")
        self.assertEqual(status, 0, out)
        self.assertIn("the hook set %s: the guard hook, the start check and the update check" % SET, out)
        data = self.read()
        self.assertEqual(list(data), ["zeta", "alpha", SET])
        self.assertEqual({k: data[k] for k in mine}, mine)
        status, out = installer(self.home)
        self.assertEqual(status, 0, out)
        self.assertIn("Everything is up to date.", out)

    def test_invalid_json_is_not_changed(self):
        for text in ('{"a": ', "[]", '{"%s": []}' % SET):
            with self.subTest(text):
                self.write(text)
                status, out = installer(self.home, answers="y")
                self.assertEqual(status, 1, out)
                self.assertIn("hooks.json (cannot merge the settings safely; file not changed)", out)
                with open(self.hooks) as f:
                    self.assertEqual(f.read(), text)

    def test_upgrade(self):
        old = {"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "python3 old.py", "timeout": 10}]}]}
        self.write({"mine": {}, SET: dict(old, enabled=False)})
        status, out = installer(self.home, answers="y")
        self.assertEqual(status, 0, out)
        self.assertIn("add the new hook set", out)
        self.assertIn("remove our old hook set", out)
        ours = self.read()[SET]
        self.assertIs(ours["enabled"], False)  # the choice of the user stays
        self.assertIn("guard.sh", ours["PreToolUse"][0]["hooks"][0]["command"])

    def test_no_gemini_folder(self):
        os.makedirs(os.path.join(self.home, ".grok"))
        installer(self.home)
        self.assertFalse(os.path.exists(os.path.join(self.home, ".gemini")))

    def test_uninstall(self):
        for mine in ({"mine": {"Stop": []}}, {}):
            with self.subTest(mine):
                self.write(mine)
                self.assertEqual(installer(self.home, answers="y")[0], 0)
                status, out = installer(self.home, "--uninstall", answers="y,y,y,y,y,y")
                self.assertEqual(status, 0, out)
                self.assertIn("Antigravity: guard and update check", out)
                self.assertFalse(os.path.exists(os.path.join(self.config, "claude-code-setup")))
                if mine:
                    self.assertEqual(self.read(), mine)
                else:
                    self.assertIn("No other hook set stays, so the file is deleted", out)
                    self.assertFalse(os.path.exists(self.hooks))
                self.assertTrue([f for f in os.listdir(self.config) if f.startswith("hooks.json.backup.")])

    def test_project(self):
        project = os.path.join(self.home, "p")
        subprocess.run(["git", "init", "-q", project], check=True)
        hooks = os.path.join(project, ".agents", "hooks.json")
        self.write({"team": {"Stop": []}}, hooks)
        status, out = installer(self.home, "--project", answers="y,y,y,y,y", cwd=project)
        self.assertEqual(status, 0, out)
        ours = self.read(hooks)[SET]
        self.assertEqual(ours["PreToolUse"][0]["hooks"][0]["command"], 'sh "$(git rev-parse --show-toplevel)/.claude-code-setup/guard.sh" agy || exit 0')
        start = ours["SessionStart"][0]["command"]
        self.assertTrue(start.startswith('sh "$(git rev-parse --show-toplevel)/.claude-code-setup/guard.sh" agy start | grep . || printf '), start)
        # Without guard.sh, the entry gives the warning itself, with the repair command for a project.
        os.rename(os.path.join(project, ".claude-code-setup", "guard.sh"), os.path.join(project, "guard.sh.away"))
        r = subprocess.run(["/bin/sh", "-c", start], cwd=os.path.dirname(hooks), stdout=subprocess.PIPE, env=env(), check=True)
        self.assertTrue(json.loads(r.stdout)["injectSteps"][0]["systemMessage"]["systemMessage"].endswith("installer.sh | sh -s -- --project"))
        os.rename(os.path.join(project, "guard.sh.away"), os.path.join(project, ".claude-code-setup", "guard.sh"))
        # The command operates from the folder of hooks.json, where agy starts it.
        r = subprocess.run(["/bin/sh", "-c", ours["PreToolUse"][0]["hooks"][0]["command"]], cwd=os.path.dirname(hooks), input=event("read_file", {"Path": project + "/.env"}),
                           stdout=subprocess.PIPE, env=env(), check=True)
        self.assertEqual(json.loads(r.stdout)["decision"], "deny")
        status, out = installer(self.home, "--project", "--uninstall", answers="y,y,y,y,y,y,y,y", cwd=project)
        self.assertEqual(status, 0, out)
        self.assertIn("Antigravity: guard", out)
        self.assertEqual(self.read(hooks), {"team": {"Stop": []}})
        self.assertFalse(os.path.exists(os.path.join(project, ".claude-code-setup")))


if __name__ == "__main__":
    unittest.main()
