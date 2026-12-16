"""Tests for the Pi part: guard.py with the argument "pi", the extension in Node, and the real Pi with a false model.

No test uses a real model, a login, or the network. Without Node or Pi, their tests are skipped.
"""
import http.server, json, os, shutil, subprocess, sys, tempfile, threading, unittest

TESTS = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(TESTS)
GUARD = os.path.join(ROOT, "hooks", "guard.py")
EXTENSION = os.path.join(ROOT, "pi", "claude-code-setup.ts")
BASE = os.path.realpath(tempfile.mkdtemp(prefix=".pi-test-", dir=TESTS))  # not in /tmp: temporary files are free
HOME, REPO, AGENT = (os.path.join(BASE, n) for n in ("home", "repo", "home/.pi/agent"))
SECRET = "FALSE-SECRET"


def write(path, text="x\n"):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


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
    shutil.copy(EXTENSION, AGENT + "/extensions/")


def tearDownModule():
    shutil.rmtree(BASE)


def environment(role=None, **more):
    env = {k: v for k, v in os.environ.items() if k not in {"AGENT_ROLE", "PI_CODING_AGENT_DIR"}}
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

    def test_grep_in_a_folder(self):
        for data in ({"pattern": "x"}, {"pattern": "x", "path": "src"}):
            answer = guard("grep", data)
            self.assertEqual((answer["permissionDecision"], answer["updatedInput"]), ("allow", {"glob": "!{.env,.env.local,.env.production}"}))
        glob = lambda *globs: [{"pattern": "x", "glob": g} for g in globs]
        self.check("deny", "grep", glob(".env", "*.env", "*", "**/.env*", "*.{env,ts}", "!*.ts", "{a,.env.local}", "**"))
        self.check("allow", "grep", glob("*.ts", "*.{ts,tsx}", "src/**/*.py", ".env.example"))
        self.check("deny", "grep", ["~", "/", HOME])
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
load({ on: (name, f) => { if (name === "tool_call") handler = f; } });
const ctx = { cwd: process.argv[4], hasUI: ui, ui: { confirm: async (_, text) => { question = text; return answer; } } };
const result = await handler(event, ctx);
console.log(JSON.stringify({ result, question, input: event.input }));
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
        r = subprocess.run([shutil.which("node"), BASE + "/driver.mjs", agent + "/extensions/claude-code-setup.ts", json.dumps(job), REPO], stdout=subprocess.PIPE, env=environment(role, **dict({"PI_CODING_AGENT_DIR": agent}, **env)), check=True, timeout=30)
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

    def test_agent_folder(self):
        for folder in ("", "~/.pi/agent"):
            self.assertNotIn("result", self.call(data={"command": "ls"}, PI_CODING_AGENT_DIR=folder))

    def test_changed_input(self):
        self.assertEqual(self.call("grep", {"pattern": "x"})["input"], {"pattern": "x", "glob": "!{.env,.env.local,.env.production}"})

    def test_a_guard_that_does_not_operate_blocks(self):
        ls = {"command": "ls"}
        self.blocked(self.call(data=ls, PATH=BASE + "/no-folder"), "ENOENT")
        agent = BASE + "/bad-agent"
        shutil.copytree(AGENT + "/extensions", agent + "/extensions")
        self.blocked(self.call(data=ls, agent=agent), "does not operate")  # no guard.py
        for text, why in (("", "no correct answer"), ("print('x')", "no correct answer"), ("print('{}')", "no correct answer"), ("print('null')", "no correct answer"), ("print('{\"hookSpecificOutput\": {\"permissionDecision\": \"x\"}}')", "no correct answer"),
                          ("raise SystemExit(1)", "does not operate"), ("def broken(", "does not operate"), ("import subprocess; subprocess.run(['sleep', '20'])", "too slow")):
            with self.subTest(text):
                write(agent + "/claude-code-setup/guard.py", text)
                self.blocked(self.call(data=ls, agent=agent), why)


class Model(http.server.BaseHTTPRequestHandler):
    """A false model with the OpenAI protocol. It asks for the next call of server.calls, and saves the results."""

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

    def pi(self, calls, role=None, answer=None, options=()):
        """Run the calls. answer: the reply to each question, or None for the print mode. Return the results and the questions."""
        self.server.calls, self.server.results = calls, []
        command = ["pi", "--provider", "false", "--model", "m", "--no-session", *options]
        env = environment(role, PI_OFFLINE="1")
        questions = []
        if answer is None:
            subprocess.run(command + ["-p", "go"], cwd=REPO, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, check=True, timeout=60)
        else:
            p = subprocess.Popen(command + ["--mode", "rpc"], cwd=REPO, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
            timer = threading.Timer(60, p.kill)
            timer.start()
            send = lambda m: (p.stdin.write(json.dumps(m).encode() + b"\n"), p.stdin.flush())
            send({"type": "prompt", "message": "go"})
            for line in p.stdout:
                event = json.loads(line)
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
            r, _ = self.pi([("bash", {"command": "echo ok-shell"}), ("read", {"path": "src/a.py"})], "worker")
        finally:
            os.rename(path + ".off", path)
        for text in r:
            self.assertIn("does not operate", text)

    def test_agent_dir_option(self):
        agent = BASE + "/other agent"
        shutil.copytree(AGENT, agent)
        r, _ = self.pi([("bash", {"command": "echo ok-shell"}), ("bash", {"command": "rm src/a.py"})], options=["--agent-dir", agent])
        self.assertIn("ok-shell", r[0])
        self.assertIn("The lead cannot change files", r[1])

    def test_link_to_the_extension(self):
        path, target = AGENT + "/extensions/claude-code-setup.ts", HOME + "/dotfiles/extension.ts"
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
