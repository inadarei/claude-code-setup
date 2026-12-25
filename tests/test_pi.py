"""Tests for the Pi part: guard.py with the argument "pi", the extension in Node, and the real Pi with a false model.

No test uses a real model, a login, or the network. Without Node or Pi, their tests are skipped.
"""
import atexit, http.server, json, os, shutil, subprocess, sys, tempfile, threading, time, unittest

TESTS = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(TESTS)
GUARD = os.path.join(ROOT, "hooks", "guard.py")
EXTENSION = os.path.join(ROOT, "pi", "inadarei-claude-code-setup.ts")
BASE = os.path.realpath(tempfile.mkdtemp(prefix=".pi-test-", dir=TESTS))  # not in /tmp: temporary files are free
atexit.register(shutil.rmtree, BASE, True)  # a pytest worker that runs no test of this file also makes the folder
HOME, REPO, AGENT = (os.path.join(BASE, n) for n in ("home", "repo", "home/.pi/agent"))
SECRET = "FALSE-SECRET"
WARNING = "inadarei's Claude Code Setup: the guard is off, because %s. Agents can change code and push without the usual limits. Repair: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh"


def write(path, text="x\n"):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def setUpModule():
    for p in (REPO + "/.env", REPO + "/.env.local", REPO + "/a/.env.production", HOME + "/.ssh/id", HOME + "/.netrc", HOME + "/dotfiles/aws/credentials"):
        write(p, SECRET + "\n")
    write(REPO + "/.env.example", "EXAMPLE\n")
    write(REPO + "/src/a.py")
    os.makedirs(REPO + "/docs")
    os.symlink("../.env", REPO + "/docs/link.md")
    os.symlink(HOME + "/.ssh", REPO + "/keys")
    os.symlink(HOME + "/dotfiles/aws", HOME + "/.aws")
    subprocess.run(["git", "init", "-q", "-b", "main", REPO], check=True)
    os.makedirs(AGENT + "/claude-code-setup")
    os.makedirs(AGENT + "/extensions")
    shutil.copy(GUARD, AGENT + "/claude-code-setup/")
    shutil.copy(os.path.join(ROOT, "hooks", "guard.sh"), AGENT + "/claude-code-setup/")
    shutil.copy(EXTENSION, AGENT + "/extensions/")
    write(BASE + "/no-hc/hc", "#!/bin/sh\nexit 1\n")  # never the real hc of this computer
    os.chmod(BASE + "/no-hc/hc", 0o755)


def tearDownModule():
    shutil.rmtree(BASE)


def environment(role=None, **more):
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_ROLE", "PI_CODING_AGENT_DIR"}}
    env["PATH"] = BASE + "/no-hc:" + env["PATH"]
    return dict(env, HOME=HOME, PYTHONDONTWRITEBYTECODE="1", **({"AGENT_ROLE": role} if role else {}), **more)


def guard(tool, data, role=None, cwd=REPO):
    event = {"tool_name": tool, "tool_input": data, "cwd": cwd}
    r = subprocess.run([sys.executable, GUARD, "pi"], input=json.dumps(event).encode(), stdout=subprocess.PIPE, env=environment(role), check=True)
    return json.loads(r.stdout)["hookSpecificOutput"]


class Guard(unittest.TestCase):
    def check(self, want, tool, inputs, roles=(None, "worker"), **more):
        for role in roles:
            for i in inputs:
                with self.subTest(i, role=role):
                    data = i if isinstance(i, dict) else {"command" if tool == "bash" else "path": i}
                    self.assertEqual(guard(tool, data, role, **more)["permissionDecision"], want)

    def test_lead(self):
        self.check("deny", "bash", ["rm src/a.py", "echo x > src/a.py", "gh pr merge 1"], [None])
        self.check("allow", "bash", ["ls", "git push origin main", "echo x > docs/a.md"], [None])
        for tool in ("edit", "write"):
            self.check("deny", tool, ["src/a.py", "@src/a.py", "AGENTS.md", "docs/../src/a.py", "file://" + REPO + "/docs/a.md"], [None])
            self.check("allow", tool, ["docs/a.py", "GUIDE.md", "@GUIDE.md", REPO + "/tmp/a"], [None])
        self.check("ask", "bash", ["pi x", "pi -p x", "env AGENT_ROLE=worker pi --model m x", "hc run --bg --name w pi x", "codex exec x", "echo 'not closed"], [None])

    def test_sudo_and_brew(self):
        self.check("ask", "bash", ["sudo ls", "brew install x", "ls && /opt/x/bin/brew list", "env A=1 sudo -u root ls", "sh -c 'brew list'", "echo $(brew list)", "brew 'not closed"])
        self.check("allow", "bash", ["echo 'sudo ls'", "git commit -m 'Use brew and sudo'", "rg sudo src", "cat <<'E'\nsudo ls\nbrew list\nE", "cat src/brew"])
        self.check("deny", "bash", ["sudo cat .env", "sudo pi x && cat .env"])
        self.check("deny", "bash", ["sudo rm src/a.py"], [None])
        self.check("deny", "bash", ["sudo git push origin main", "sudo pi x"], ["worker"])
        settings = HOME + "/.claude/settings.json"  # a user who also has Claude Code
        write(settings, json.dumps({"permissions": {"allow": ["Bash(brew *)"]}}))
        try:
            self.check("allow", "bash", ["brew list"])
            self.check("ask", "bash", ["sudo ls"])
        finally:
            shutil.rmtree(HOME + "/.claude")

    def test_worker(self):
        self.check("allow", "bash", ["rm src/a.py", "git push origin HEAD:x"], ["worker"])
        self.check("allow", "edit", ["src/a.py"], ["worker"])
        self.check("deny", "bash", ["git push origin main", "gh pr merge 1", "pi x", "hc run --bg pi x"], ["worker"])

    def test_pi_commands_without_a_model(self):
        self.check("allow", "bash", ["pi --help", "pi -h", "pi --version", "pi -v", "pi install npm:x", "pi remove x", "pi update", "pi list", "pi config", "pi mcp list", "pi --list-models x"])

    def test_the_same_question_in_claude_code_and_for_a_codex_worker(self):
        event = json.dumps({"tool_name": "Bash", "tool_input": {"command": "pi x"}, "cwd": REPO}).encode()
        for args, role, want in (([], None, "ask"), ([], "worker", "deny"), (["codex"], "worker", "deny")):
            r = subprocess.run([sys.executable, GUARD] + args, input=event, stdout=subprocess.PIPE, env=environment(role), check=True)
            self.assertEqual(json.loads(r.stdout)["hookSpecificOutput"]["permissionDecision"], want)

    def test_secrets_and_file_tools(self):
        stop = [".env", "./src/../.env", "@.env", ".ENV", "a/.env.production", "docs/link.md", "keys/id", "~/.ssh/id", "~/.ssh", "~/.SSH/id", "~/.aws/credentials", "~/dotfiles/aws/credentials", "~/.netrc", HOME + "/.ssh/id", "file://" + REPO + "/.env"]
        for tool in ("read", "edit", "write", "grep", "find", "ls"):
            self.check("deny", tool, stop)
        self.check("deny", "read", ["id"], cwd=HOME + "/.ssh")
        self.check("allow", "read", [".env.example", "src/a.py", "~/.sshx", "~/dotfiles/other", "~/.docker/other", ".envrc", "not-there"])

    def test_secrets_and_shell_commands(self):
        self.check("deny", "bash", ["cat .env", "cat ./.env | head", "cat < .env", "head -n 5 ~/.ssh/id", "cd ~/.ssh && cat id", "cat $HOME/.netrc", "cat ~/.ssh/*", "cat .env*", "cat docs/link.md", "grep KEY .env", "grep -e KEY .env",
                                    "rg KEY ~/.ssh", "sed -n 1p .env", "awk '{print}' .env", "cp .env /tmp/x", "sh -c 'cat .env'", "echo \"$(cat .env)\"", "timeout 5 cat .env", "dd if=.env", "ls && tail .env.local", "while read l; do echo $l; done < .env"])
        self.check("allow", "bash", ["cat .env.example", "ls -la .env", "grep .env README.md", "rg '\\.env' src", "git status", "echo .env", "test -f .env", "ls ~/.ssh", "ssh -i ~/.ssh/id host", "cat < src/a.py"])
        self.check("allow", "bash", ["cp .env.example .env"], ["worker"])
        self.check("deny", "bash", ["cat .env 'not closed", "x ~/.ssh/id 'not closed"])
        self.check("allow", "bash", ["echo 'not closed", "cat .env.example 'not closed"], ["worker"])

    def test_grep_in_a_folder(self):
        for data in ({"pattern": "x"}, {"pattern": "x", "path": "src"}):
            answer = guard("grep", data)
            self.assertEqual((answer["permissionDecision"], answer["updatedInput"]), ("allow", {"glob": "!{.env,.env.local,.env.production}"}))
        glob = lambda *globs: [{"pattern": "x", "glob": g} for g in globs]
        self.check("deny", "grep", glob(".env", "*.env", "**/.env*", ".e*", ".ENV", "*.{env,ts}", "{a,.env.local}"))
        self.check("allow", "grep", glob("*.ts", "*.{ts,tsx}", "src/**/*.py", ".env.example", "*", "**", "**/*", "!dist", "!*.ts"))
        self.check("allow", "grep", ["~", "/", HOME, "."])
        self.check("deny", "grep", ["~/.ssh", "keys"])
        self.check("deny", "grep", ["."], cwd=HOME + "/.ssh")
        self.assertNotIn("updatedInput", guard("grep", {"pattern": "x", "path": "src/a.py"}))

    def test_other_tools(self):
        self.check("deny", "powershell", [{"command": "ls"}])
        self.check("allow", "mcp__a__b", [{"x": 1}])
        self.check("allow", "codemode", [{"code": "return 1"}])

    def test_one_list_of_secrets(self):
        lists = []
        for path in (GUARD, os.path.join(ROOT, "installer.sh")):
            with open(path, encoding="utf-8") as f:
                values = {}
                exec("".join(line for line in f if line.startswith(("SECRETS =", "SECRETS +="))), values)
                lists.append(values["SECRETS"])
        self.assertEqual(len(lists[0]), 16)
        self.assertEqual(*lists)


DRIVER = """
const { default: load } = await import(process.argv[2]);
const { event, ui, answer } = JSON.parse(process.argv[3]);
let handler, question;
const notes = [], warnings = [];
console.error = (text) => warnings.push("stderr: " + text);
load({ on: (name, f) => { if (name === "tool_call") handler = f; }, sendMessage: (message, options) => notes.push([message.content, options.deliverAs]) });
const ctx = { cwd: process.argv[4], hasUI: ui, ui: { notify: (text) => warnings.push(text), confirm: async (_, text) => { question = text; return answer; } } };
const result = await handler(event, ctx);
const second = warnings.length ? await handler({ ...event, input: { ...event.input } }, ctx) : undefined;
console.log(JSON.stringify({ result: result ?? second, question, input: event.input, notes, warnings }));
"""


SESSION_DRIVER = """
const { default: load } = await import(process.argv[2]);
const { reason, hasUI, stale } = JSON.parse(process.argv[3]);
let handler, old = false;
load({ on: (name, f) => { if (name === "session_start") handler = f; } });
const ctx = { hasUI, get ui() { if (old) throw new Error("stale"); return { notify: (text, type) => console.log(JSON.stringify([text, type])) }; } };
const result = handler({ type: "session_start", reason }, ctx);
if (result !== undefined) console.log("the handler must not give a promise: Pi waits for it");
old = stale;
"""


def node_runs_typescript():
    if not shutil.which("node"):
        return False
    r = subprocess.run(["node", "-p", "process.features.typescript"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return r.stdout.strip() in {b"strip", b"transform"}


@unittest.skipUnless(node_runs_typescript(), "there is no node command that can run TypeScript (22.18 or later)")
class Extension(unittest.TestCase):
    def call(self, tool="bash", data=None, role=None, ui=True, answer=True, agent=AGENT, **env):
        write(BASE + "/driver.mjs", DRIVER)
        job = {"event": {"toolName": tool, "input": data or {"command": "pi x"}}, "ui": ui, "answer": answer}
        r = subprocess.run([shutil.which("node"), BASE + "/driver.mjs", agent + "/extensions/inadarei-claude-code-setup.ts", json.dumps(job), REPO], stdout=subprocess.PIPE, env=environment(role, **dict({"PI_CODING_AGENT_DIR": agent}, **env)), check=True, timeout=30)
        return json.loads(r.stdout)

    def blocked(self, out, why):
        self.assertTrue(out["result"]["block"])
        self.assertIn(why, out["result"]["reason"])

    def test_answers(self):
        self.assertNotIn("result", self.call(data={"command": "ls"}))
        out = self.call(data={"command": "rm src/a.py"})
        self.blocked(out, "The lead cannot change files")
        self.assertNotIn("question", out)
        self.assertNotIn("result", self.call("edit", {"path": "src/a.py"}, "worker"))

    def test_question(self):
        out = self.call()
        self.assertNotIn("result", out)
        self.assertIn("Start sub-agent", out["question"])
        self.blocked(self.call(answer=False), "The owner said no")
        out = self.call(ui=False)
        self.blocked(out, "Pi cannot ask the owner")
        self.assertNotIn("question", out)

    def test_two_copies_ask_one_time(self):
        project = BASE + "/project"
        write(project + "/.pi/extensions/x.ts", read(EXTENSION).replace("const PROJECT = false;", "const PROJECT = true;", 1))
        write(project + "/.claude-code-setup/guard.py", read(GUARD))
        write(project + "/.claude-code-setup/guard.sh", read(ROOT + "/hooks/guard.sh"))
        driver = '''
const handlers = [], questions = [];
for (const path of process.argv.slice(2, 4)) (await import(path)).default({ on: (name, f) => { if (name === "tool_call") handlers.push(f); } });
const ctx = { cwd: process.argv[4], hasUI: true, ui: { confirm: async (_, text) => { questions.push(text); return true; } } };
const results = [];
for (const event of JSON.parse(process.argv[5])) {
	let result;
	for (const handler of handlers) if ((result = await handler(event, ctx))?.block) break;
	results.push([result ?? null, event.input]);
}
console.log(JSON.stringify({ results, questions }));
'''
        write(BASE + "/two.mjs", driver)
        calls = [("bash", {"command": "pi x"}), ("bash", {"command": "pi x"}), ("bash", {"command": "rm src/a.py"}), ("grep", {"pattern": "x"})]
        events = json.dumps([{"toolName": t, "input": i} for t, i in calls])
        copies = [AGENT + "/extensions/" + os.path.basename(EXTENSION), project + "/.pi/extensions/x.ts"]
        for pair in (copies, copies[::-1]):
            r = subprocess.run(["node", BASE + "/two.mjs", *pair, project, events], stdout=subprocess.PIPE, env=environment(), check=True, timeout=30)
            out = json.loads(r.stdout)
            self.assertEqual(len(out["questions"]), 2)  # one for each call
            self.assertEqual([x[0] for x in out["results"][:2]], [None, None])
            self.assertIn("The lead cannot change files", out["results"][2][0]["reason"])
            self.assertEqual(out["results"][3], [None, {"pattern": "x", "glob": "!{.env,.env.local,.env.production}"}])

    def test_agent_folder(self):
        for folder in ("", "~/.pi/agent"):
            self.assertNotIn("result", self.call(data={"command": "ls"}, PI_CODING_AGENT_DIR=folder))

    def test_changed_input(self):
        self.assertEqual(self.call("grep", {"pattern": "x"})["input"], {"pattern": "x", "glob": "!{.env,.env.local,.env.production}"})

    def session(self, script, reason="startup", ui=True, stale=False, guard=None, launcher=True, **env):
        write(BASE + "/session.mjs", SESSION_DRIVER)
        agent = BASE + "/session-agent"
        write(agent + "/claude-code-setup/update_check.py", script)
        write(agent + "/claude-code-setup/guard.py", read(GUARD) if guard is None else guard)
        if launcher:
            write(agent + "/claude-code-setup/guard.sh", read(ROOT + "/hooks/guard.sh"))
        elif os.path.exists(agent + "/claude-code-setup/guard.sh"):
            os.unlink(agent + "/claude-code-setup/guard.sh")
        job = json.dumps({"reason": reason, "hasUI": ui, "stale": stale})
        r = subprocess.run([shutil.which("node"), BASE + "/session.mjs", AGENT + "/extensions/inadarei-claude-code-setup.ts", job], stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=environment(**dict({"PI_CODING_AGENT_DIR": agent, "PI_OFFLINE": "0"}, **env)), timeout=30)
        self.assertEqual((r.returncode, r.stderr), (0, b""))
        return r.stdout.decode()

    def test_update_notice(self):
        script = "import json, sys; print(json.dumps({'systemMessage': sys.argv[1]}))"
        for reason in ("startup", "resume"):
            self.assertEqual(json.loads(self.session(script, reason)), [BASE + "/session-agent/claude-code-setup", "info"])
        for reason in ("reload", "new", "fork"):
            self.assertEqual(self.session(script, reason), "")
        self.assertEqual(self.session(script, ui=False), "")
        self.assertEqual(self.session(script, PI_OFFLINE="1"), "")
        self.assertEqual(self.session(script, stale=True), "")  # the session is replaced before the answer

    def test_a_failed_update_check_gives_no_output(self):
        for script in ("", "print('x')", "print('null')", "def broken(", "raise SystemExit(1)"):
            self.assertEqual(self.session(script), "")

    def test_one_warning_at_the_start(self):
        """ADR-43: in each failure case, also without the update check (PI_OFFLINE)."""
        shown = lambda **more: [json.loads(line) for line in self.session("", PI_OFFLINE="1", **more).splitlines()]
        self.assertEqual(shown(), [])
        self.assertEqual(shown(guard="def broken("), [[WARNING % "guard.py does not work", "warning"]])
        self.assertEqual(shown(launcher=False), [[WARNING % "guard.sh is missing or damaged", "warning"]])
        self.assertEqual(shown(PATH=BASE + "/no-folder"), [[WARNING % "guard.sh is missing or damaged", "warning"]])  # no sh
        self.assertEqual(shown(guard="def broken(", ui=False), [])  # the first tool call gives it
        self.assertEqual(shown(guard="def broken(", stale=True), [])

    def test_a_note_about_a_machine(self):
        agent = BASE + "/machine-agent"
        shutil.copytree(AGENT, agent)
        write(agent + "/claude-code-setup/machines.json", json.dumps({"machines": {"idspark": "no setup"}}))
        start = {"command": "hc run --on idspark --name w env AGENT_ROLE=worker pi --model m x"}
        out = self.call(data=start, agent=agent)
        self.assertEqual(out["question"], "Start sub-agent w on idspark | pi | model m")
        self.assertEqual(len(out["notes"]), 1)
        self.assertIn("idspark (no setup)", out["notes"][0][0])
        self.assertEqual(out["notes"][0][1], "steer")
        self.assertEqual(self.call(data=start, agent=agent)["notes"], [])  # one time a day

    def continues(self, out, why, ui=True):
        """Two calls continue, and there is only one warning."""
        self.assertNotIn("result", out)
        self.assertEqual(len(out["warnings"]), 1, out)
        self.assertEqual(out["warnings"][0].startswith("stderr: "), not ui)
        self.assertIn("the guard is off, because it did not check a tool call: ", out["warnings"][0])
        self.assertIn(why, out["warnings"][0])
        self.assertTrue(out["warnings"][0].endswith("Repair: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh"))

    def test_a_guard_that_does_not_operate_does_not_block(self):
        rm = {"command": "rm src/a.py"}
        self.continues(self.call(data=rm, PATH=BASE + "/no-folder"), "ENOENT")
        agent = BASE + "/bad-agent"
        shutil.copytree(AGENT + "/extensions", agent + "/extensions")
        self.continues(self.call(data=rm, agent=agent), "Command failed")  # no guard.sh
        self.continues(self.call(data=rm, agent=agent, ui=False), "Command failed", ui=False)
        write(agent + "/claude-code-setup/guard.sh", read(ROOT + "/hooks/guard.sh"))
        self.continues(self.call(data=rm, agent=agent), "no correct answer")  # no guard.py
        for text, why in (("", "no correct answer"), ("print('x')", "no correct answer"), ("print('{}')", "no correct answer"), ("print('null')", "no correct answer"), ("print('{\"hookSpecificOutput\": {\"permissionDecision\": \"x\"}}')", "no correct answer"),
                          ("raise SystemExit(1)", "no correct answer"), ("def broken(", "no correct answer"), ("import subprocess; subprocess.run(['sleep', '20'])", "too slow")):
            with self.subTest(text):
                write(agent + "/claude-code-setup/guard.py", text)
                self.continues(self.call(data=rm, agent=agent), why)


class Model(http.server.BaseHTTPRequestHandler):
    """A false model with the OpenAI protocol. It asks for the next call of server.calls, and saves the results."""

    def do_GET(self):
        self.server.version_requests.append(self.path)
        self.server.go.wait(10)
        try:
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"1.1\n")
        except OSError:
            pass  # the check did not wait

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        results = [m["content"] for m in body["messages"] if m["role"] == "tool"]
        self.server.results = [r if isinstance(r, str) else "".join(p.get("text", "") for p in r) for r in results]
        self.server.system = json.dumps(body["messages"][0])
        calls = self.server.calls[len(results):]
        delta, reason = {"role": "assistant", "content": "done"}, "stop"
        if calls:
            name, data = calls[0]
            delta = {"role": "assistant", "tool_calls": [{"index": 0, "id": "call%d" % len(results), "type": "function", "function": {"name": name, "arguments": json.dumps(data)}}]}
            reason = "tool_calls"
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for d, r in ((delta, None), ({}, reason)):
            self.wfile.write(("data: %s\n\n" % json.dumps({"id": "x", "object": "chat.completion.chunk", "created": 0, "model": "m", "choices": [{"index": 0, "delta": d, "finish_reason": r}]})).encode())
        self.wfile.write(b"data: [DONE]\n\n")

    def log_message(self, *args):
        pass


@unittest.skipUnless(shutil.which("pi"), "there is no pi command")
class RealPi(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Model)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        write(AGENT + "/models.json", json.dumps({"providers": {"false": {"baseUrl": "http://127.0.0.1:%d/v1" % cls.server.server_port, "api": "openai-completions", "apiKey": "x", "models": [{"id": "m"}]}}}))
        write(AGENT + "/AGENTS.md", "OUR-INSTRUCTIONS\n")

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def pi(self, calls, role=None, answer=None, options=(), cwd=None, **more):
        """Run the calls. answer: the reply to each question, or None for the print mode. Return the results and the questions."""
        self.server.calls, self.server.results = calls, []
        command = ["pi", "--provider", "false", "--model", "m", "--no-session", *options]
        env = environment(role, PI_OFFLINE="1", PATH=BASE + "/stand-ins:" + os.environ["PATH"], **more)
        questions, self.notified = [], []
        if answer is None:
            subprocess.run(command + ["-p", "go"], cwd=cwd or REPO, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, check=True, timeout=60)
        else:
            p = subprocess.Popen(command + ["--mode", "rpc"], cwd=cwd or REPO, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
            timer = threading.Timer(60, p.kill)
            timer.start()
            send = lambda m: (p.stdin.write(json.dumps(m).encode() + b"\n"), p.stdin.flush())
            send({"type": "prompt", "message": "go"})
            for line in p.stdout:
                event = json.loads(line)
                if event.get("method") == "notify":
                    self.notified.append(event["message"])
                if event.get("method") == "confirm":
                    questions.append(event["message"])
                    send({"type": "extension_ui_response", "id": event["id"], "confirmed": answer})
                if event["type"] == "agent_end":
                    break
            timer.cancel()
            p.kill()
            p.communicate()
        self.assertEqual(len(self.server.results), len(calls))
        return self.server.results, questions

    def update(self, commands=(), wait_first=False, installed="1.0", latest=None, want=0, role=None, offline=False, slow=False, options=(), **more):
        """Start Pi with a saved version and answer one prompt. Return the events, after `want` notices and a quiet time."""
        agent = BASE + "/update-agent"
        shutil.rmtree(agent, ignore_errors=True)
        shutil.copytree(AGENT, agent)
        shutil.copy(os.path.join(ROOT, "hooks", "update_check.py"), agent + "/claude-code-setup/")
        write(agent + "/claude-code-setup/version", installed + "\n")
        if latest:
            write(agent + "/claude-code-setup/update-check.json", json.dumps({"next": 0, "latest": latest}))
        self.server.version_requests, self.server.go = [], threading.Event()
        if not slow:
            self.server.go.set()
        self.server.calls, self.server.results = [("bash", {"command": "echo ok-shell"})], []
        raw = "http://127.0.0.1:%d" % (1 if offline else self.server.server_port)
        env = environment(role, **dict({"PI_OFFLINE": "0", "PI_CODING_AGENT_DIR": agent, "INSTALLER_REPO_RAW": raw, "no_proxy": "*"}, **more))  # 0: no requests of Pi itself, but not the offline mode
        env = {k: v for k, v in env.items() if k != "CLAUDE_CODE_SETUP_NO_UPDATE_CHECK" or k in more}
        p = subprocess.Popen(["pi", "--provider", "false", "--model", "m", "--mode", "rpc", *options], cwd=REPO, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        events = []
        reader = threading.Thread(target=lambda: [events.append(json.loads(line)) for line in p.stdout], daemon=True)
        reader.start()

        def until(test):
            end = time.time() + 30
            while not test():
                self.assertLess(time.time(), end, events)
                time.sleep(0.02)

        try:
            for number, command in enumerate(list(commands) or [{"type": "prompt", "message": "go"}]):
                if wait_first and command == {"type": "new_session"}:
                    until(lambda: self.notices(events))  # a replaced session gets no line
                command = command(events) if callable(command) else command
                p.stdin.write(json.dumps(dict(command, id="c%d" % number)).encode() + b"\n")
                p.stdin.flush()
                until(lambda: any(e.get("id") == "c%d" % number and e["type"] == "response" for e in events))
                self.assertTrue([e for e in events if e.get("id") == "c%d" % number][0]["success"], events)
                if command["type"] == "prompt":
                    until(lambda: any(e["type"] == "agent_end" for e in events))
            until(lambda: len(self.notices(events)) >= want)
            time.sleep(3 if slow else 1)  # the check waits 2 seconds for a slow server
            self.assertIsNone(p.poll())
        finally:
            self.server.go.set()
            p.kill()
            reader.join()
            errors = p.stderr.read().decode()
            p.communicate()
        self.assertEqual([e for e in events if e["type"] == "extension_error"], [])
        self.assertEqual(errors, "")
        self.assertEqual(len(self.notices(events)), want, events)
        return events

    def notices(self, events):
        return [e["message"] for e in list(events) if e.get("method") == "notify"]

    LINE = "inadarei's Claude Code Setup 1.1 is available (you have 1.0). Update: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh"

    def test_update_newer_with_only_pi(self):
        self.assertEqual(self.notices(self.update(want=1)), [self.LINE])
        self.assertIn("ok-shell", self.server.results[0])
        self.assertEqual(self.server.version_requests, ["/VERSION"])
        self.assertFalse(os.path.exists(HOME + "/.claude"))

    def test_update_with_claude_code(self):
        write(HOME + "/.claude/claude-code-setup/version", "1.1\n")
        try:
            self.assertEqual(self.notices(self.update(want=1)), [self.LINE])
            self.assertEqual(os.listdir(HOME + "/.claude/claude-code-setup"), ["version"])
        finally:
            shutil.rmtree(HOME + "/.claude")

    def test_update_no_notice(self):
        self.update(installed="1.1")
        self.assertEqual(len(self.server.version_requests), 1)
        self.update(offline=True)
        self.assertIn("ok-shell", self.server.results[0])
        self.update(latest="1.1", CLAUDE_CODE_SETUP_NO_UPDATE_CHECK="1")
        self.assertEqual(self.server.version_requests, [])
        self.update(latest="1.1", role="worker")
        self.assertEqual(self.server.version_requests, [])

    def test_update_pi_offline(self):
        for more in ({"PI_OFFLINE": "1"}, {"PI_OFFLINE": "true"}, {"options": ["--offline"]}):
            self.update(latest="1.1", **more)
            self.assertEqual(self.server.version_requests, [])

    def test_update_print_mode(self):
        path = AGENT + "/claude-code-setup/"
        shutil.copy(os.path.join(ROOT, "hooks", "update_check.py"), path)
        write(path + "version", "1.0\n")
        write(path + "update-check.json", json.dumps({"next": time.time() + 3600, "latest": "1.1"}))
        self.server.calls = []
        try:
            r = subprocess.run(["pi", "--provider", "false", "--model", "m", "--no-session", "-p", "go"], cwd=REPO, env=environment(PI_OFFLINE="0", INSTALLER_REPO_RAW="http://127.0.0.1:1"), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        finally:
            for name in ("update_check.py", "version", "update-check.json"):
                os.unlink(path + name)
        self.assertEqual((r.returncode, r.stdout), (0, b"done\n"))

    def test_update_slow_server_does_not_delay(self):
        events = self.update(latest="1.1", slow=True, want=1)  # the line comes after 2 seconds, from the saved result
        kinds = ["notice" if e.get("method") == "notify" else e["type"] for e in events]
        self.assertLess(kinds.index("agent_end"), kinds.index("notice"))

    def test_update_resumed_and_replaced_session(self):
        resume = lambda events: {"type": "switch_session", "sessionPath": [e for e in events if e.get("command") == "get_state"][0]["data"]["sessionFile"]}
        commands = [{"type": "prompt", "message": "go"}, {"type": "get_state"}, {"type": "new_session"}]
        self.update(commands, wait_first=True, want=1)  # no second line for a new session
        self.update(commands + [resume], wait_first=True, want=2)
        self.update([{"type": "new_session"}], latest="1.1", slow=True)  # replaced before the answer: no line and no error

    def test_lead(self):
        edit = {"path": "src/a.py", "edits": [{"oldText": "x", "newText": "y"}]}
        r, _ = self.pi([("edit", edit), ("write", {"path": "src/b.py", "content": "b"}), ("bash", {"command": "rm src/a.py"}), ("write", {"path": "GUIDE.md", "content": "guide"}), ("bash", {"command": "echo ok-shell"})])
        for text in r[:3]:
            self.assertIn("The lead cannot", text)
        with open(REPO + "/src/a.py") as f:
            self.assertEqual(f.read(), "x\n")
        self.assertFalse(os.path.exists(REPO + "/src/b.py"))
        self.assertTrue(os.path.exists(REPO + "/GUIDE.md"))
        self.assertIn("ok-shell", r[4])
        self.assertIn("OUR-INSTRUCTIONS", self.server.system)

    def test_worker(self):
        r, _ = self.pi([("write", {"path": "src/worker.py", "content": "w"}), ("bash", {"command": "git push origin main"}), ("bash", {"command": "pi x"})], "worker")
        self.assertTrue(os.path.exists(REPO + "/src/worker.py"))
        self.assertIn("A worker cannot push to main", r[1])
        self.assertIn("A worker cannot start an agent", r[2])

    def test_start_of_an_agent(self):
        call = [("bash", {"command": "pi --no-such-option x; echo after-question"})]
        r, questions = self.pi(call, answer=True)
        self.assertEqual(len(questions), 1)
        self.assertIn("Start sub-agent", questions[0])
        self.assertIn("after-question", r[0])
        r, questions = self.pi(call, answer=False)
        self.assertEqual(len(questions), 1)
        self.assertIn("The owner said no", r[0])
        r, _ = self.pi(call)
        self.assertIn("Pi cannot ask the owner", r[0])

    def test_sudo_and_brew(self):
        ran = BASE + "/ran"
        for name in ("sudo", "brew"):  # harmless programs that are first on the PATH
            write(BASE + "/stand-ins/" + name, '#!/bin/sh\necho "stand-in %s $*" | tee -a "%s"\n' % (name, ran))
            os.chmod(BASE + "/stand-ins/" + name, 0o755)
        runs = [("bash", {"command": "sudo false-command"}), ("bash", {"command": "echo a && brew false-command"})]
        text = [("bash", {"command": "echo 'sudo x' && echo 'brew x'"}), ("bash", {"command": "cat <<'E'\nsudo x\nbrew x\nE"})]
        try:
            for role in (None, "worker"):
                with self.subTest(role=role):
                    r, questions = self.pi(runs + text, role, answer=True)
                    self.assertEqual(questions, ["This command runs sudo", "This command runs brew"])
                    with open(ran) as f:
                        self.assertEqual(f.read(), "stand-in sudo false-command\nstand-in brew false-command\n")
                    os.unlink(ran)
                    self.assertIn("sudo x\nbrew x", r[2])
                    self.assertIn("sudo x\nbrew x", r[3])
                    r, questions = self.pi(runs, role, answer=False)
                    self.assertEqual(len(questions), 2)
                    self.assertIn("The owner said no", r[0])
                    r, _ = self.pi(runs + text, role)  # print mode
                    for blocked in r[:2]:
                        self.assertIn("Pi cannot ask the owner", blocked)
                    self.assertIn("sudo x\nbrew x", r[2])
                    self.assertFalse(os.path.exists(ran))
        finally:
            shutil.rmtree(BASE + "/stand-ins")

    def test_secrets(self):
        for role in (None, "worker"):
            r, _ = self.pi([("read", {"path": ".env"}), ("read", {"path": "@.env"}), ("read", {"path": "docs/link.md"}), ("read", {"path": "~/.ssh/id"}), ("bash", {"command": "cat .env"}), ("read", {"path": ".env.example"})], role)
            self.assertNotIn(SECRET, "".join(r))
            for text in r[:5]:
                self.assertIn("secret file", text)
            self.assertIn("EXAMPLE", r[5])

    @unittest.skipUnless(shutil.which("rg"), "there is no rg command")
    def test_grep(self):
        r, _ = self.pi([("grep", {"pattern": "SECRET|EXAMPLE"})], options=["--tools", "grep"])
        self.assertIn(".env.example", r[0])
        self.assertNotIn(SECRET, r[0])

    def test_codemode(self):
        r, _ = self.pi([("codemode", {"code": "const r = await Promise.allSettled([tools.read({path: '.env'}), tools.bash({command: 'rm src/a.py'}), tools.read({path: '.env.example'})]); return r.map(x => x.value ?? String(x.reason));"})], options=["--tools", "+codemode"])
        self.assertIn("secret file", r[0])
        self.assertIn("The lead cannot change files", r[0])
        self.assertIn("EXAMPLE", r[0])
        self.assertNotIn(SECRET, r[0])

    def test_no_guard(self):
        path = AGENT + "/claude-code-setup/guard.py"
        os.rename(path, path + ".off")
        try:
            for answer in (None, True):  # print mode, and with a user interface
                r, _ = self.pi([("bash", {"command": "echo ok-shell"}), ("read", {"path": "src/a.py"})], "worker", answer=answer)
                self.assertIn("ok-shell", r[0])
                self.assertNotIn("guard", r[1])
        finally:
            os.rename(path + ".off", path)
        self.assertEqual(len(self.notified), 1)  # from the start check, or from the first call if it is faster
        self.assertRegex(self.notified[0], "^inadarei's Claude Code Setup: the guard is off, because (guard.py does not work|it did not check a tool call: it gave no correct answer)\\. ")

    def test_agent_dir_option(self):
        agent = BASE + "/other agent"
        shutil.copytree(AGENT, agent)
        r, _ = self.pi([("bash", {"command": "echo ok-shell"}), ("bash", {"command": "rm src/a.py"})], options=["--agent-dir", agent])
        self.assertIn("ok-shell", r[0])
        self.assertIn("The lead cannot change files", r[1])

    def test_upgrade_from_the_old_name(self):
        agent, log = BASE + "/upgrade-agent", BASE + "/guard-calls"
        old, new = (agent + "/extensions/" + name for name in ("claude-code-setup.ts", "inadarei-claude-code-setup.ts"))
        write(agent + "/models.json", read(AGENT + "/models.json"))
        write(old, read(EXTENSION))
        env = environment(PI_CODING_AGENT_DIR=agent, INSTALLER_REPO_RAW="file://" + ROOT)
        r = subprocess.run(["sh", ROOT + "/installer.sh"], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertEqual(os.listdir(agent + "/extensions"), ["inadarei-claude-code-setup.ts"])
        guard_py = agent + "/claude-code-setup/guard.py"
        text = read(guard_py)
        write(guard_py, text.replace('if __name__ == "__main__":\n', 'if __name__ == "__main__":\n    open(%r, "a").write("call\\n")\n' % log, 1))

        def guard_calls():
            write(log, "")
            r, _ = self.pi([("bash", {"command": "echo ok-shell"}), ("bash", {"command": "rm src/a.py"})], PI_CODING_AGENT_DIR=agent)
            self.assertIn("ok-shell", r[0])
            self.assertIn("The lead cannot change files", r[1])
            with open(log) as f:
                return f.read().count("call")

        self.assertEqual(guard_calls(), 2)  # one for each tool call
        shutil.copy(new, old)  # with both names, there is a second call for the permitted command
        self.assertEqual(guard_calls(), 3)

    def test_project_installation(self):
        empty, project = BASE + "/empty-agent", BASE + "/team project"
        write(empty + "/models.json", read(AGENT + "/models.json"))
        write(project + "/.env", SECRET)
        write(project + "/src/a.py")
        write(project + "/sub/x")
        subprocess.run(["git", "init", "-q", "-b", "main", project], check=True)
        env = environment(INSTALLER_REPO_RAW="file://" + ROOT)
        r = subprocess.run(["sh", ROOT + "/installer.sh", "--project"], cwd=project, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        self.assertEqual(r.returncode, 0, r.stdout)
        rm, secret, start = (("bash", {"command": c}) for c in ("rm src/a.py", "cat .env", "pi --no-such-option x; echo after-question"))
        for agent in (empty, AGENT):  # only the project, and also the installation in the home folder
            with self.subTest(agent):
                more = {"PI_CODING_AGENT_DIR": agent, "cwd": project, "options": ["--approve"]}
                r, questions = self.pi([rm, secret, start, ("grep", {"pattern": "x", "path": "src"})], answer=True, **dict(more, options=["--approve", "--tools", "+grep"]))
                self.assertIn("The lead cannot change files", r[0])
                self.assertIn("secret file", r[1])
                self.assertIn("after-question", r[2])
                self.assertEqual(len(questions), 1)
                self.assertNotIn("glob can match", r[3])
                self.assertIn("You are a worker", self.server.system)
                r, _ = self.pi([("write", {"path": "src/w.py", "content": "w"}), ("bash", {"command": "git push origin main"}), secret], "worker", **more)
                self.assertTrue(os.path.exists(project + "/src/w.py"))
                self.assertIn("cannot push to main", r[1])
                self.assertIn("secret file", r[2])
        # The limits in the documentation: no trust, or a subfolder.
        for limit in ({"cwd": project}, {"cwd": project + "/sub", "options": ["--approve"]}):
            r, _ = self.pi([("bash", {"command": "cat '%s/.env'" % project})], PI_CODING_AGENT_DIR=empty, **limit)
            self.assertIn(SECRET, r[0])

    def test_a_project_guard_that_cannot_run_does_not_block(self):
        """ADR-41: the tool call continues, and the session starts with a warning. Also after the timeout of 10 seconds."""
        project = BASE + "/broken project"
        write(project + "/src/a.py")
        subprocess.run(["git", "init", "-q", "-b", "main", project], check=True)
        r = subprocess.run(["sh", ROOT + "/installer.sh", "--project"], cwd=project, env=environment(INSTALLER_REPO_RAW="file://" + ROOT), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        self.assertEqual(r.returncode, 0, r.stdout)
        guard, empty = project + "/.claude-code-setup/guard.py", BASE + "/empty-agent-2"
        write(empty + "/models.json", read(AGENT + "/models.json"))
        good = read(guard)
        for name, text in (("a merge conflict", "<<<<<<< HEAD\n" + good), ("a slow guard", "import time\ntime.sleep(30)\n" + good)):
            with self.subTest(name):
                write(guard, text)
                write(project + "/src/a.py")
                start = time.time()
                r, _ = self.pi([("bash", {"command": "rm src/a.py && echo removed"})], answer=True, cwd=project, options=["--approve"], PI_CODING_AGENT_DIR=empty)
                self.assertIn("removed", r[0])
                self.assertFalse(os.path.exists(project + "/src/a.py"))
                if name == "a merge conflict":
                    self.assertEqual(len(self.notified), 1)  # from the start check, or from the first call if it is faster
                    self.assertRegex(self.notified[0], "^inadarei's Claude Code Setup: the guard is off, .* sh -s -- --project$")
                else:
                    self.assertGreater(time.time() - start, 9)
        write(guard, good)
        r, _ = self.pi([("bash", {"command": "rm src/a.py"})], answer=True, cwd=project, options=["--approve"], PI_CODING_AGENT_DIR=empty)
        self.assertIn("The lead cannot change files", r[0])
        self.assertEqual(self.notified, [])

    def test_link_to_the_extension(self):
        path, target = AGENT + "/extensions/inadarei-claude-code-setup.ts", HOME + "/dotfiles/extension.ts"
        shutil.move(path, target)
        os.symlink(target, path)
        try:
            r, _ = self.pi([("bash", {"command": "echo ok-shell"})])
        finally:
            os.unlink(path)
            shutil.move(target, path)
        self.assertIn("ok-shell", r[0])


if __name__ == "__main__":
    unittest.main(verbosity=2)  # show why a test is skipped
