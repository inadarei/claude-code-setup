"""The real Claude Code with a false model: the note of the update check only in an interactive session (ADR-42).
The run with -p also has tool calls: the note about a machine, and a guard that cannot run (ADR-43).

The owner permits that this program starts the real claude, but only with these limits:
a temporary HOME and CLAUDE_CONFIG_DIR (so not the real ~/.claude and not its Keychain entry), ANTHROPIC_BASE_URL
to the false model on 127.0.0.1, a false key, no login, and a dead proxy for all other network access.
One run with -p and one run in a pseudo terminal. Only Live.start() starts claude, and it examines the limits first.
"""
import http.server, json, os, pty, select, shutil, signal, subprocess, sys, tempfile, threading, time, unittest

TESTS = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(TESTS)
BASE = os.path.realpath(tempfile.mkdtemp(prefix=".claude-test-", dir=os.environ.get("TEST_BASE") or TESTS))
HOME, CONFIG, REPO = (os.path.join(BASE, n) for n in ("home", "home/.claude-config", "repo"))
DEAD = "http://127.0.0.1:9"  # no server uses this port
KEY = "sk-ant-false-key-for-the-test-0000000000"
NOTE = "Tell the owner once, at the start of your first reply: inadarei's Claude Code Setup 9.9 is available (you have 1.0)."


def setUpModule():
    os.makedirs(BASE, exist_ok=True)  # pytest can use the module again after tearDownModule


def tearDownModule():
    shutil.rmtree(BASE)


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)


class Model(http.server.BaseHTTPRequestHandler):
    """The false model: each request gets the next command of server.commands, then the answer ALL-DONE. A request with a real login stops the test."""
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode("utf-8", "replace")
        if self.headers.get("x-api-key") != KEY or self.headers.get("authorization"):
            self.server.bad_credentials = True  # never print the header
            return self.answer(401, b"{}")
        if not self.path.startswith("/v1/messages") or "count_tokens" in self.path:
            return self.answer(404, b"{}")
        self.server.requests.append(body)
        streamed = '"stream":true' in body.replace(" ", "")
        text = [("content_block_start", {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}}),
                ("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "ALL-DONE"}})]
        reason = "end_turn"
        if streamed and self.server.commands and any(t.get("name") == "Bash" for t in json.loads(body).get("tools", [])):
            command = self.server.commands.pop(0)
            if callable(command):
                command = command()
            text = [("content_block_start", {"type": "content_block_start", "index": 0, "content_block": {"type": "tool_use", "id": "toolu_%d" % len(self.server.requests), "name": "Bash", "input": {}}}),
                    ("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "input_json_delta", "partial_json": json.dumps({"command": command, "description": "x"})}})]
            reason = "tool_use"
        events = [("message_start", {"type": "message_start", "message": {"id": "m", "type": "message", "role": "assistant", "model": "claude-x", "content": [], "stop_reason": None, "usage": {"input_tokens": 1, "output_tokens": 1}}}),
                  *text, ("content_block_stop", {"type": "content_block_stop", "index": 0}),
                  ("message_delta", {"type": "message_delta", "delta": {"stop_reason": reason}, "usage": {"output_tokens": 1}}),
                  ("message_stop", {"type": "message_stop"})]
        if streamed:
            self.answer(200, "".join("event: %s\ndata: %s\n\n" % (e, json.dumps(d)) for e, d in events).encode(), "text/event-stream")
        else:
            self.answer(200, json.dumps(dict(events[0][1]["message"], content=[{"type": "text", "text": "ALL-DONE"}], stop_reason="end_turn")).encode(), "application/json")

    def do_GET(self):
        self.answer(404, b"{}")

    def answer(self, status, data, kind="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


@unittest.skipUnless(shutil.which("claude"), "the claude command is not installed")
class Live(unittest.TestCase):
    def setUp(self):
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Model)
        self.server.daemon_threads, self.server.requests, self.server.bad_credentials = True, [], False
        self.server.commands = []
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        shutil.rmtree(BASE, ignore_errors=True)
        os.makedirs(REPO)
        subprocess.run(["git", "init", "-q", REPO], check=True)
        # The update check of this checkout, with a newer version known, and a record of the environment and the parents.
        folder = HOME + "/setup"
        write(folder + "/version", "1.0\n")
        write(folder + "/update-check.json", json.dumps({"next": time.time() + 3600, "latest": "9.9"}))
        record = ('python3 -c \'import json, os, subprocess; p = os.getppid(); chain = []\n'
                  'for _ in range(3): o = subprocess.run(["ps", "-o", "ppid=,args=", "-p", str(p)], stdout=subprocess.PIPE).stdout.decode().split(None, 1); chain.append(o[1][:120] if o[1:] else ""); p = int(o[0]) if o else 1\n'
                  'open("%s/record.jsonl", "a").write(json.dumps({"env": {k: v for k, v in os.environ.items() if k.startswith(("CLAUDE", "CI"))}, "chain": chain}) + "\\n")\'' % BASE)
        hooks = [{"type": "command", "command": record, "timeout": 10}, {"type": "command", "command": "python3 '%s/hooks/update_check.py' '%s'" % (ROOT, folder), "timeout": 10}]
        # The guard entry of the home folder, as the installer writes it.
        self.launcher = HOME + "/.claude/claude-code-setup/guard.sh"
        for name, target in (("guard.sh", self.launcher), ("guard.py", HOME + "/.claude/hooks/guard.py")):
            os.makedirs(os.path.dirname(target), exist_ok=True)
            shutil.copy(ROOT + "/hooks/" + name, target)
        write(HOME + "/.claude/claude-code-setup/machines.json", json.dumps({"machines": {"idspark": "no setup"}}))
        write(REPO + "/.env", "FALSE-SECRET\n")
        write(BASE + "/bin/hc", "#!/bin/sh\nexit 1\n")  # never the real hc of this computer
        os.chmod(BASE + "/bin/hc", 0o755)
        guard = [{"type": "command", "command": 'sh "$HOME/.claude/claude-code-setup/guard.sh" claude || exit 0', "timeout": 10}]
        write(CONFIG + "/settings.json", json.dumps({"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": guard}], "SessionStart": [{"matcher": "startup|resume", "hooks": hooks}]}}))
        write(CONFIG + "/.claude.json", json.dumps({"hasCompletedOnboarding": True, "theme": "dark", "customApiKeyResponses": {"approved": [KEY[-20:]], "rejected": []},
                                                    "projects": {REPO: {"hasTrustDialogAccepted": True, "hasCompletedProjectOnboarding": True}}}))

    def start(self, args):
        """The only place that starts claude. Return the command and its environment after a check of the limits."""
        env = {"PATH": BASE + "/bin:" + os.environ["PATH"], "HOME": HOME, "CLAUDE_CONFIG_DIR": CONFIG, "TERM": "xterm-256color", "LANG": "en_US.UTF-8",
               "ANTHROPIC_BASE_URL": "http://127.0.0.1:%d" % self.server.server_port, "ANTHROPIC_API_KEY": KEY,
               "NO_PROXY": "127.0.0.1", "no_proxy": "127.0.0.1", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1",
               "TZ": "<X>%+03d" % -((13 - time.gmtime().tm_hour) % 24 if (13 - time.gmtime().tm_hour) % 24 <= 14 else (13 - time.gmtime().tm_hour) % 24 - 24)}  # 13:00 local
        env.update({k: DEAD for n in ("http_proxy", "https_proxy", "all_proxy") for k in (n, n.upper())})
        self.assertTrue(env["HOME"].startswith(BASE) and env["CLAUDE_CONFIG_DIR"].startswith(BASE))
        self.assertTrue(env["ANTHROPIC_BASE_URL"].startswith("http://127.0.0.1:"))
        self.assertFalse(os.path.exists(CONFIG + "/.credentials.json"))
        self.assertFalse([k for k in env if k in ("ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN")])
        return [shutil.which("claude")] + args, env

    def records(self):
        with open(BASE + "/record.jsonl") as f:
            return [json.loads(line) for line in f]

    def test_the_note_only_in_an_interactive_session(self):
        # 1. claude -p, started from the shell of an interactive session: it inherits the variables of that session.
        # The hook runs, but there is no note, and the day is not used up.
        def without_the_launcher():
            os.unlink(self.launcher)
            return "cat .env"
        self.server.commands = ["hc run --on idspark --name w env AGENT_ROLE=worker claude --model m x", "cat .env", without_the_launcher]
        command, env = self.start(["-p", "go", "--allowedTools", "Bash"])
        env.update(CLAUDE_CODE_SESSION_ATTENDED="1", CLAUDE_CODE_ENTRYPOINT="cli")
        r = subprocess.run(command, cwd=REPO, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
        self.assertFalse(self.server.bad_credentials)
        self.assertIn("ALL-DONE", r.stdout.decode(), r.stdout.decode()[-2000:])
        self.assertNotIn(NOTE, "".join(self.server.requests))
        # The guard asks (no one can answer with -p), and the model gets the note about the machine. Then the guard refuses. Without guard.sh, the call continues.
        results = [m["content"] for m in json.loads(self.server.requests[-1])["messages"] if m["role"] == "user"]
        asked, refused, continued = [json.dumps(c) for content in results if isinstance(content, list) for c in content if c.get("type") == "tool_result"]
        self.assertIn("Start sub-agent w on idspark", asked)
        self.assertIn("the setup was missing or old on idspark (no setup)", self.server.requests[1])  # a separate message, also if the call does not run
        self.assertIn("cannot read or change this secret file", refused)
        self.assertIn("FALSE-SECRET", continued)
        print_mode = self.records()[-1]
        self.assertEqual(print_mode["env"]["CLAUDE_CODE_SESSION_ATTENDED"], "0")  # Claude Code sets its own value for the hook
        with open(HOME + "/setup/update-check.json") as f:
            self.assertNotIn("told", json.load(f))
        # 2. An interactive session in a pseudo terminal: the note reaches the model.
        self.server.requests[:] = []
        command, env = self.start([])
        pid, fd = pty.fork()
        if pid == 0:
            signal.alarm(120)
            os.chdir(REPO)
            os.execve(command[0], command, env)
        raw, end, sent = b"", time.time() + 90, False
        try:
            while time.time() < end and not any(NOTE in r for r in self.server.requests):
                if select.select([fd], [], [], 0.5)[0]:
                    data = os.read(fd, 65536)
                    raw += data
                    if b"\x1b[6n" in data:
                        os.write(fd, b"\x1b[1;1R")
                elif not sent and len(raw) > 2000:  # the screen is quiet: type the first prompt
                    os.write(fd, b"go\r")
                    sent = True
        except OSError:
            pass
        finally:
            os.kill(pid, signal.SIGKILL)
            os.close(fd)
            os.waitpid(pid, 0)
        self.assertFalse(self.server.bad_credentials)
        interactive = self.records()[-1]
        self.assertEqual(interactive["env"]["CLAUDE_CODE_SESSION_ATTENDED"], "1")
        self.assertTrue(any(NOTE in r for r in self.server.requests), raw.decode("utf-8", "replace")[-3000:])
        with open(HOME + "/setup/update-check.json") as f:
            self.assertRegex(json.load(f)["told"], r"^\d{4}-\d{2}-\d{2}$")


if __name__ == "__main__":
    unittest.main()
