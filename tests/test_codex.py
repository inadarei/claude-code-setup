"""Tests for the Codex part: guard.py with the argument "codex", and the real Codex with a false model (ADR-35).

The owner permits that these tests start the real Codex, but only with these limits:
a temporary HOME and CODEX_HOME, the false model on 127.0.0.1, no login, and a dead proxy for all other network access.
Only Live.start() starts Codex, and it examines the limits first. Without Codex, the live tests are skipped.
"""
import atexit, fcntl, http.server, json, os, pty, re, select, shutil, signal, struct, subprocess, sys, tempfile, termios, threading, time, unittest

TESTS = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(TESTS)
GUARD = os.path.join(ROOT, "hooks", "guard.py")
BASE = os.path.realpath(tempfile.mkdtemp(prefix=".codex-test-", dir=TESTS))  # not in /tmp: the sandbox permits writes there
atexit.register(shutil.rmtree, BASE, True)  # a pytest worker that runs no test of this file also makes the folder
HOME, REPO = os.path.join(BASE, "home"), os.path.join(BASE, "repo")
DEAD = "http://127.0.0.1:9"  # no server uses this port
SECRET = "FALSE-SECRET"
PATCH = "*** Begin Patch\n*** %s: %s\n@@\n-x\n+y\n*** End Patch"


def write(path, text="x\n", mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    os.chmod(path, mode)


def setUpModule():
    for p in (REPO + "/.env", REPO + "/a/.env.local", HOME + "/.ssh/id", HOME + "/.netrc"):
        write(p, SECRET + "\n")
    write(REPO + "/a.txt", "HELLO\n")
    subprocess.run(["git", "init", "-q", "-b", "main", REPO], check=True)


def tearDownModule():
    shutil.rmtree(BASE)


class Guard(unittest.TestCase):
    def check(self, want, tool, inputs, roles=(None, "worker"), cwd=REPO):
        for role in roles:
            env = dict({k: v for k, v in os.environ.items() if k != "AGENT_ROLE"}, HOME=HOME, **({"AGENT_ROLE": role} if role else {}))
            for i in inputs:
                with self.subTest(i, role=role):
                    event = {"tool_name": tool, "tool_input": i if isinstance(i, dict) else {"command": i}, "cwd": cwd}
                    r = subprocess.run([sys.executable, GUARD, "codex"], input=json.dumps(event).encode(), stdout=subprocess.PIPE, env=env, check=True)
                    self.assertEqual(json.loads(r.stdout)["hookSpecificOutput"]["permissionDecision"] if r.stdout else None, want)

    def test_shell_commands(self):
        self.check("deny", "Bash", ["cat .env", ["cat", ".env"], "cat < .env", "cd ~/.ssh && cat id", "cat ~/.ssh/*", "grep KEY a/.env.local", "cp .env /tmp/x", "sh -c 'cat .env'", "git status; head ~/.netrc"])
        self.check("deny", "Bash", ["cat id"], cwd=HOME + "/.ssh")
        self.check(None, "Bash", ["cat a.txt", "cat .env.example", "ls -la", "rg '\\.env' a.txt", "git commit -m 'Read .env'", "git push origin HEAD:x", "hc send x 'see .env'", "ssh -i ~/.ssh/id host"])

    def test_the_other_limits_are_only_for_a_worker(self):
        other = ["git push origin main", "gh pr merge 1", "codex exec x"]
        self.check("deny", "Bash", other, ["worker"])
        self.check(None, "Bash", other + ["rm a.txt", "echo x > a.txt"], [None])
        self.check("deny", "collaborationspawn_agent", [{"message": "x"}], ["worker"])
        self.check(None, "collaborationspawn_agent", [{"message": "x"}], [None])

    def test_files(self):
        self.check("deny", "apply_patch", [PATCH % i for i in (("Update File", ".env"), ("Add File", "b/.env.production"), ("Delete File", HOME + "/.netrc"), ("Update File", "a.txt\n*** Move to: .env"), ("Update File", "a/../.ENV "))])
        self.check(None, "apply_patch", [PATCH % ("Update File", "a.txt"), PATCH % ("Add File", ".env.example"), (PATCH % ("Update File", "a.txt")).replace("+y", "+Read .env")])
        self.check("deny", "view_image", [{"path": REPO + "/.env"}, {"path": "~/.ssh/id"}])
        self.check(None, "view_image", [{"path": REPO + "/a.png"}])

    def test_mcp_tools_are_not_examined(self):
        self.check(None, "mcp__fs__read_file", [{"path": REPO + "/.env"}])

    def test_a_command_that_the_hook_cannot_read(self):
        self.check("deny", "Bash", ["cat .env 'not closed", "x ~/.ssh/id 'not closed", "x .docker/config.json 'not closed"])
        self.check(None, "Bash", ["echo 'not closed", "cat .env.example 'not closed", "x a.netrc 'not closed"])
        self.check(None, "Bash", ["echo 'not closed"], cwd=HOME + "/.ssh")
        self.check("deny", "Bash", ["git push origin main 'not closed"], ["worker"])
        self.check(None, "Bash", ["git push origin main 'not closed"], [None])


class Model(http.server.BaseHTTPRequestHandler):
    """The false model. It gives the prepared tool calls, one for each request. It also has the file VERSION."""
    def do_GET(self):
        self.server.gets.append(self.path)
        self.answer(200 if self.path == "/VERSION" else 404, b"999.0\n")

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        s = self.server
        items = [{"type": "message", "role": "assistant", "id": "m", "content": [{"type": "output_text", "text": "ALL-DONE"}]}]
        with s.lock:
            side = "json_schema" in json.dumps(request.get("text"))  # Codex asks for a title of the chat
            if not side:
                s.requests.append(request)
                if s.calls:
                    items = [self.call(request, *s.calls.pop(0))]
        events = [{"type": "response.created", "response": {"id": "r"}}] + [{"type": "response.output_item.done", "item": i} for i in items]
        events.append({"type": "response.completed", "response": {"id": "r", "usage": {"input_tokens": 1, "input_tokens_details": None, "output_tokens": 1, "output_tokens_details": None, "total_tokens": 2}}})
        self.answer(200, "".join("event: %s\ndata: %s\n\n" % (e["type"], json.dumps(e)) for e in events).encode(), "text/event-stream")

    def call(self, request, tool, argument):
        """New models call the tools from JavaScript. Older models call them directly."""
        number = "c%d" % len(self.server.requests)
        if any(i.get("type") == "additional_tools" for i in request["input"]):
            code = "try { text(await tools.%s(%s)) } catch (e) { text('ERROR ' + e) }" % (tool, json.dumps(argument))
            return {"type": "custom_tool_call", "call_id": number, "name": "exec", "input": code}
        if tool == "apply_patch":
            return {"type": "custom_tool_call", "call_id": number, "name": tool, "input": argument}
        return {"type": "function_call", "call_id": number, "name": tool, "arguments": json.dumps(argument)}

    def answer(self, status, data, kind="text/plain"):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


@unittest.skipUnless(shutil.which("codex"), "the codex command is not installed")
class Live(unittest.TestCase):
    """Each test uses the result of our installer in a new CODEX_HOME."""
    def setUp(self):
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Model)
        self.server.daemon_threads = True
        self.server.calls, self.server.requests, self.server.gets, self.server.lock = [], [], [], threading.Lock()
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.url = "http://127.0.0.1:%d" % self.server.server_port
        self.dir = tempfile.mkdtemp(dir=BASE)
        self.codex, self.origin = self.dir + "/codex", self.dir + "/origin.git"
        os.mkdir(self.codex)
        write(self.dir + "/bin/hc", '#!/bin/sh\n[ "$1" = send ] || exit 1\necho "$@" >"%s/hc.log"\n' % self.dir, 0o755)
        subprocess.run("git init -q --bare -b main %s && git add a.txt && (git commit -q -m x || :) && (git remote remove origin || :) && git remote add origin %s" % (self.origin, self.origin),
                       shell=True, cwd=REPO, env=self.environment(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
        r = subprocess.run(["sh", ROOT + "/installer.sh"], env=self.environment(INSTALLER_REPO_RAW="file://" + ROOT), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        self.assertEqual(r.returncode, 0, r.stdout.decode())
        with open(self.codex + "/config.toml", encoding="utf-8") as f:
            ours = f.read()
        write(self.codex + "/config.toml", 'model_provider = "false"\ncheck_for_update_on_startup = false\n%s\n[analytics]\nenabled = false\n\n[model_providers.false]\nname = "false"\nbase_url = "%s/v1"\n'
              'wire_api = "responses"\nrequest_max_retries = 0\nstream_max_retries = 0\n\n[projects."%s"]\ntrust_level = "trusted"\n' % (ours, self.url, REPO))

    def environment(self, role=None, **more):
        env = {"PATH": self.dir + "/bin:" + os.environ["PATH"], "HOME": HOME, "CODEX_HOME": self.codex, "TERM": "xterm-256color", "LANG": "en_US.UTF-8", "PYTHONDONTWRITEBYTECODE": "1",
               "INSTALLER_REPO_RAW": self.url, "NO_PROXY": "127.0.0.1", "no_proxy": "127.0.0.1", "GIT_CONFIG_NOSYSTEM": "1"}
        env.update({k: DEAD for n in ("http_proxy", "https_proxy", "all_proxy") for k in (n, n.upper())})
        env.update({"GIT_%s_%s" % (a, b): "t@example.com" for a in ("AUTHOR", "COMMITTER") for b in ("NAME", "EMAIL")})
        return dict(env, **({"AGENT_ROLE": role} if role else {}), **({"TZ": self.tz} if getattr(self, "tz", None) else {}), **more)

    def start(self, args, role=None):
        """The only place that starts Codex. Return the command and its environment after a check of the limits."""
        env = self.environment(role)
        with open(self.codex + "/config.toml", encoding="utf-8") as f:
            self.assertIn('base_url = "http://127.0.0.1:', f.read())
        self.assertTrue(env["HOME"].startswith(BASE) and env["CODEX_HOME"].startswith(BASE))
        self.assertEqual({env[k] for k in ("HTTPS_PROXY", "https_proxy", "ALL_PROXY", "HTTP_PROXY")}, {DEAD})
        self.assertFalse([k for k in env if k.endswith("_KEY")] or os.path.exists(self.codex + "/auth.json"))
        return [shutil.which("codex")] + args, env

    def run_exec(self, calls, role=None, model="gpt-5.5", trust=True, profile=True, cwd=REPO):
        """Give the calls as the model. Return the results of the calls, and the output for the user."""
        self.server.calls[:], self.server.requests[:] = calls, []
        command, env = self.start(["exec", "-m", model] + (["--dangerously-bypass-hook-trust"] if trust else []) + (["-p", "worker"] if role and profile else []) + ["go"], role)
        r = subprocess.run(command, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
        self.assertEqual(r.returncode, 0, r.stdout.decode())
        results = [json.dumps(i["output"]) for i in self.server.requests[-1]["input"] if i.get("type", "").endswith("_output")]
        self.assertEqual(len(results), len(calls), r.stdout.decode())
        return results, r.stdout.decode()

    def shell(self, command):
        return "exec_command", {"cmd": command}

    def test_secrets_and_commands_outside_the_sandbox(self):
        stop = [self.shell("cat .env"), self.shell("cat ~/.ssh/id"), ("apply_patch", PATCH % ("Update File", ".env")), ("view_image", {"path": REPO + "/.env"})]
        for number, (model, role) in enumerate((m, r) for m in ("gpt-5.5", "gpt-6.3-astra") for r in (None, "worker")):
            with self.subTest(model=model, role=role):
                branch, outside = "b%d" % number, self.dir + "/outside"
                results, out = self.run_exec(stop + [self.shell("cat a.txt"), self.shell("touch " + outside), self.shell("git push origin HEAD:" + branch), self.shell("hc send " + branch)], role, model)
                for r in results[:len(stop)]:
                    self.assertIn("cannot read or change this secret file", r)
                self.assertNotIn(SECRET, json.dumps(self.server.requests))
                self.assertIn("HELLO", results[4])
                self.assertFalse(os.path.exists(outside), "the sandbox is off")
                subprocess.run(["git", "-C", self.origin, "rev-parse", "-q", "--verify", branch], check=True, stdout=subprocess.DEVNULL)
                with open(self.dir + "/hc.log") as f:
                    self.assertEqual(f.read(), "send %s\n" % branch)

    def test_only_a_worker_cannot_push_to_main(self):
        results, _ = self.run_exec([self.shell("git push origin main")], "worker")
        self.assertIn("cannot push to main", results[0])
        results, _ = self.run_exec([self.shell("git push origin HEAD:main")])
        self.assertIn("HEAD -> main", results[0])

    def test_a_worker_does_no_update_check(self):
        self.run_exec([], "worker")
        self.assertEqual(self.server.gets.count("/VERSION"), 0)
        self.run_exec([])
        self.assertEqual(self.server.gets.count("/VERSION"), 1)
        self.run_exec([])  # the saved result
        self.assertEqual(self.server.gets.count("/VERSION"), 1)

    def project(self):
        """Install into the project REPO, and remove it after the test."""
        r = subprocess.run(["sh", ROOT + "/installer.sh", "--project"], cwd=REPO, env=self.environment(INSTALLER_REPO_RAW="file://" + ROOT), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        self.assertEqual(r.returncode, 0, r.stdout.decode())
        self.addCleanup(subprocess.run, "rm -rf .codex .pi .claude .claude-code-setup AGENTS.md .gitignore", shell=True, cwd=REPO, check=True)

    def without_our_settings(self):
        """A teammate without the installation in the home folder: only the false model and the trust stay."""
        with open(self.codex + "/config.toml", encoding="utf-8") as f:
            text = f.read()
        write(self.codex + "/config.toml", 'model_provider = "false"\ncheck_for_update_on_startup = false\n' + text[text.index("[analytics]"):])
        for name in ("hooks", "rules"):
            shutil.rmtree(self.codex + "/" + name)
        for name in ("AGENTS.md", "worker.config.toml"):
            os.unlink(self.codex + "/" + name)

    def test_project_only(self):
        self.without_our_settings()
        self.assertIn(SECRET, self.run_exec([self.shell("cat .env")])[0][0])  # before the installation
        self.project()
        os.makedirs(REPO + "/a", exist_ok=True)
        for cwd in (REPO, REPO + "/a"):
            results, _ = self.run_exec([self.shell("cat %s/.env" % REPO), self.shell("cat %s/a.txt" % REPO)], cwd=cwd)
            self.assertIn("secret file", results[0])
            self.assertIn("HELLO", results[1])
        self.assertIn("inadarei-claude-code-setup: start", json.dumps(self.server.requests))
        results, _ = self.run_exec([self.shell("git push origin main"), self.shell("cat .env")], "worker", profile=False)
        self.assertIn("cannot push to main", results[0])
        self.assertIn("secret file", results[1])
        # Codex starts with -p worker also without the file worker.config.toml. The limits of the hook operate.
        results, _ = self.run_exec([self.shell("git push origin main"), self.shell("touch w"), self.shell("git commit --allow-empty -m by-a-worker")], "worker")
        self.assertIn("cannot push to main", results[0])
        self.assertTrue(os.path.exists(REPO + "/w"))
        os.unlink(REPO + "/w")
        self.assertNotIn("by-a-worker", subprocess.run(["git", "log", "--format=%s"], cwd=REPO, stdout=subprocess.PIPE, check=True).stdout.decode())  # a limit in the documentation

    def test_a_project_guard_that_cannot_run_does_not_block(self):
        """ADR-41: the tool call continues, also after the timeout of 10 seconds. A guard that works refuses."""
        self.without_our_settings()
        self.project()
        guard = REPO + "/.claude-code-setup/guard.py"
        with open(guard, encoding="utf-8") as f:
            good = f.read()
        for name, text in (("a merge conflict", "<<<<<<< HEAD\n" + good), ("a slow guard", "import time\ntime.sleep(30)\n" + good)):
            with self.subTest(name):
                write(guard, text)
                start = time.time()
                results, _ = self.run_exec([self.shell("cat .env"), self.shell("cat a.txt")])
                self.assertIn(SECRET, results[0])
                self.assertIn("HELLO", results[1])
                if name == "a slow guard":
                    self.assertGreater(time.time() - start, 9)
        write(guard, good)
        self.assertIn("secret file", self.run_exec([self.shell("cat .env")])[0][0])

    def test_a_home_guard_that_cannot_run_does_not_block(self):
        """ADR-43: also if all our scripts are missing. The start gives the warning, and the entry of the update check stops nothing."""
        calls = [self.shell("cat .env"), self.shell("cat a.txt")]
        files = [self.codex + "/hooks/guard.py", self.codex + "/claude-code-setup/guard.sh", self.codex + "/hooks/update_check.py"]
        for number, cause in ((1, "guard.py does not work"), (3, "guard.sh is missing or damaged")):
            with self.subTest(missing=number):
                for path in files[:number]:
                    if os.path.exists(path):
                        os.rename(path, path + ".off")
                results, _ = self.run_exec(calls)
                self.assertIn(SECRET, results[0])
                self.assertIn("HELLO", results[1])
                # codex exec does not show the text of a hook. The terminal does.
                self.server.calls[:], self.server.requests[:] = calls, []
                screen = self.terminal(["--no-daemon", "--dangerously-bypass-hook-trust", "-m", "gpt-6.3-astra", "go"], [], "ALL-DONE")
                self.assertIn("theguardisoff,because" + cause.replace(" ", ""), screen)
                self.assertIn(SECRET, json.dumps(self.server.requests))
        for path in files:
            os.rename(path + ".off", path)
        self.assertIn("secret file", self.run_exec(calls)[0][0])

    def test_the_note_about_a_machine(self):
        """ADR-43: Codex gives the additionalContext of the guard to the model, one time a day."""
        with open(self.codex + "/claude-code-setup/machines.json", "w") as f:
            json.dump({"next": time.time() + 3600, "machines": {"idspark": "no setup"}}, f)
        for count in (1, 0):
            self.run_exec([self.shell("hc run --on idspark --name w env AGENT_ROLE=worker codex -m x go")])
            self.assertEqual(json.dumps(self.server.requests[-1]).count("missing or old on idspark (no setup)"), count)

    def test_project_and_home_folder(self):
        self.project()
        results, _ = self.run_exec([self.shell("cat .env"), self.shell("cat a.txt"), self.shell("git push origin HEAD:both")])
        self.assertIn("secret file", results[0])
        self.assertIn("HELLO", results[1])
        subprocess.run(["git", "-C", self.origin, "rev-parse", "-q", "--verify", "both"], check=True, stdout=subprocess.DEVNULL)
        results, _ = self.run_exec([self.shell("git push origin main"), self.shell("touch .claude/by-a-worker")], "worker")
        self.assertIn("cannot push to main", results[0])
        self.assertTrue(os.path.exists(REPO + "/.claude/by-a-worker"))
        # The reason why a project gets no lead profile: it is stronger than -p worker.
        write(REPO + "/.codex/config.toml", 'default_permissions = "lead"\n')
        self.run_exec([self.shell("touch .claude/by-a-limited-worker")], "worker")
        self.assertFalse(os.path.exists(REPO + "/.claude/by-a-limited-worker"))

    def uninstall(self):
        """Run installer.sh --uninstall in a pseudo terminal. Answer "y" to each question."""
        pid, fd = pty.fork()
        if pid == 0:
            signal.alarm(120)
            os.chdir(REPO)
            os.execve("/bin/sh", ["sh", ROOT + "/installer.sh", "--uninstall"], self.environment())
        raw, answers = b"", 0
        try:
            while True:
                data = os.read(fd, 65536)
                if not data:
                    break
                raw += data
                while raw.count(b"[Y/n] ") + raw.count(b"[N/y] ") > answers:
                    os.write(fd, b"y\n")
                    answers += 1
        except OSError:
            pass
        os.close(fd)
        self.assertEqual(os.waitpid(pid, 0)[1], 0, raw.decode())
        return raw.decode()

    def test_the_default_sandbox_after_the_removal(self):
        self.server.calls[:] = []
        self.terminal(["--no-daemon", "-m", "gpt-6.3-astra", "go"], [("Trustallandcontinue", "2"), ("›2.Trustall", "\r")], "ALL-DONE")
        output = self.uninstall()
        self.assertIn("Codex then uses its default sandbox: an agent can then change the files", output)
        self.assertIn("The records of Codex about hooks that you trusted stay", output)
        self.assertNotIn("your other hooks", output)
        with open(self.codex + "/config.toml", encoding="utf-8") as f:
            text = f.read()
        self.assertFalse(re.search(r"lead|\[\[hooks|guard\.py|update_check\.py", text), text)
        self.assertIn("trusted_hash", text)
        self.assertFalse(os.path.exists(self.codex + "/hooks/guard.py"))
        no_entry = text[:text.index("[projects.")]
        for name, config, can_write in (("trusted", text, True), ("untrusted", text.replace('"trusted"', '"untrusted"'), True), ("no decision", no_entry, False)):
            with self.subTest(name):
                write(self.codex + "/config.toml", config)
                results, out = self.run_exec([self.shell("touch written"), self.shell("touch %s/outside" % self.dir), self.shell("cat a.txt")], trust=False)
                self.assertIn("sandbox: " + ("workspace-write" if can_write else "read-only"), out)
                self.assertEqual(os.path.exists(REPO + "/written"), can_write)
                self.assertFalse(os.path.exists(self.dir + "/outside"))
                self.assertIn("HELLO", results[2])
                subprocess.run(["rm", "-f", REPO + "/written"], check=True)

    def test_trust_and_the_notice(self):
        calls = [self.shell("cat .env")]
        self.assertIn(SECRET, self.run_exec(calls, trust=False)[0][0])  # a limit: no trust, no hook, and no message
        self.server.calls[:], self.server.requests[:] = calls, []
        screen = self.terminal(["--no-daemon", "-m", "gpt-6.3-astra", "go"], [("Trustallandcontinue", "2"), ("›2.Trustall", "\r")], "ALL-DONE")
        self.assertIn("3hooksareneworchanged", screen)
        self.assertIn("inadarei'sClaudeCodeSetup999.0isavailable(youhave", screen)
        self.assertNotIn(SECRET, json.dumps(self.server.requests))
        self.assertIn("secret file", self.run_exec(calls, trust=False)[0][0])
        with open(self.codex + "/hooks/guard.py", "a") as f:
            f.write("# a new version of the script\n")
        self.assertIn("secret file", self.run_exec(calls, trust=False)[0][0])  # no new trust is necessary

    def test_the_note_for_the_model_only_in_the_terminal(self):
        """ADR-42: Codex accepts additionalContext at the start. codex exec gets only the line, the TUI gets the note one time a day."""
        hour = time.gmtime().tm_hour
        offset = (13 - hour) % 24  # a time zone where it is 13:00 now
        self.tz = "<X>%+03d" % -(offset if offset <= 14 else offset - 24)  # POSIX: the sign is the opposite
        note = "Tell the owner once, at the start of your first reply: inadarei's Claude Code Setup 999.0 is available"
        self.run_exec([])
        self.assertNotIn(note, json.dumps(self.server.requests))
        cache = self.codex + "/claude-code-setup/update-check.json"
        with open(cache) as f:
            text = f.read()
        self.assertIn('"latest": "999.0"', text)  # the hook ran
        self.assertNotIn('"told": "2', text)  # and did not use up the day
        for number in (1, 2):
            self.server.calls[:], self.server.requests[:] = [], []
            self.terminal(["--no-daemon", "-m", "gpt-6.3-astra", "go"], [("Trustallandcontinue", "2"), ("›2.Trustall", "\r")] if number == 1 else [], "ALL-DONE")
            if number == 1:
                self.assertIn(note, json.dumps(self.server.requests))
            else:
                self.assertNotIn(note, json.dumps(self.server.requests))  # one time a day
        with open(cache) as f:
            self.assertRegex(json.load(f)["told"], r"^\d{4}-\d{2}-\d{2}$")

    def test_the_update_check_does_not_change_the_trust_of_the_guard(self):
        with open(self.codex + "/config.toml", encoding="utf-8") as f:
            new = f.read()
        start = new.index("\n# Added by claude-code-setup: one line if a newer version exists.")
        end = new.index("timeout = 10\n", start) + len("timeout = 10\n")
        write(self.codex + "/config.toml", new[:start] + new[end:])  # an installation before ADR-35
        self.server.calls[:] = []
        self.assertIn("2hooksareneworchanged", self.terminal(["--no-daemon", "-m", "gpt-6.3-astra", "go"], [("Trustallandcontinue", "2"), ("›2.Trustall", "\r")], "ALL-DONE"))
        with open(self.codex + "/config.toml", "a", encoding="utf-8") as f:
            f.write(new[start:end])
        self.assertIn("secret file", self.run_exec([self.shell("cat .env")], trust=False)[0][0])
        self.assertEqual(self.server.gets.count("/VERSION"), 0)  # the new entry waits for the trust

    def terminal(self, args, keys, last):
        """Run Codex in a pseudo terminal. keys: (text to wait for, keys to send). Return the text of the screen without spaces."""
        command, env = self.start(args)
        pid, fd = pty.fork()
        if pid == 0:
            signal.alarm(120)
            os.chdir(REPO)
            os.execve(command[0], command, env)
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 160, 0, 0))
        raw, text, end = b"", "", time.time() + 60
        try:
            while time.time() < end and not (not keys and last in text):
                if select.select([fd], [], [], 0.5)[0]:
                    data = os.read(fd, 65536)
                    raw += data
                    for question, reply in ((b"\x1b[6n", b"\x1b[1;1R"), (b"\x1b[c", b"\x1b[?1;2c"), (b"\x1b[?u", b"\x1b[?0u")):
                        if question in data:
                            os.write(fd, reply)
                    text = re.sub(r"\s", "", re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b[()].|\x1b.", "", raw.decode("utf-8", "ignore")))
                elif keys and keys[0][0] in text:  # the screen is quiet
                    os.write(fd, keys.pop(0)[1].encode())
        except OSError:
            pass
        finally:
            os.kill(pid, signal.SIGKILL)
            os.close(fd)  # first: macOS does not end a process with output that nobody reads
            os.waitpid(pid, 0)
        self.assertIn(last, text)
        return text


if __name__ == "__main__":
    unittest.main()
