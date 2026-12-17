"""Tests for hooks/update_check.py. Each test runs the hook as Claude Code does, with a temporary HOME and a server on this computer."""
import http.server, json, os, subprocess, sys, tempfile, threading, time, unittest

HOOK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "hooks", "update_check.py")
HOUR = 3600
LINE = "inadarei's Claude Code Setup %s is available (you have %s). Update: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh"


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.requests.append((self.requestline, dict(self.headers)))
        self.send_response(self.server.status)
        try:
            for _ in range(self.server.slow_headers):  # each read is fast, but the full answer is slow
                self.send_header("X-Slow", "1")
                self.flush_headers()
                self.server.stop.wait(0.5)
            self.end_headers()
            self.wfile.write(self.server.body)
        except OSError:
            pass  # the hook did not wait

    def log_message(self, *args):
        pass


class UpdateCheck(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = home.name
        self.folder = os.path.join(self.home, ".claude", "claude-code-setup")
        self.cache = os.path.join(self.folder, "update-check.json")
        os.makedirs(self.folder)
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.daemon_threads = True
        self.server.requests, self.server.status, self.server.slow_headers, self.server.stop = [], 200, 0, threading.Event()
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.addCleanup(self.server.stop.set)
        self.install("1.0")
        self.publish("1.1\n")

    def install(self, version):
        with open(os.path.join(self.folder, "version"), "w") as f:
            f.write(version + "\n")

    def publish(self, text):
        self.server.body = text if isinstance(text, bytes) else text.encode()

    def set_cache(self, next_request, latest):
        with open(self.cache, "w") as f:
            json.dump({"next": next_request, "latest": latest}, f)

    def read_cache(self):
        with open(self.cache) as f:
            return json.load(f)

    def run_hook(self, args=(), **extra):
        """Return the line for the user, or None. Each run must have exit 0 and no other output."""
        env = {k: v for k, v in os.environ.items() if k not in ("AGENT_ROLE", "CLAUDE_CODE_SETUP_NO_UPDATE_CHECK")}
        env.update({"HOME": self.home, "INSTALLER_REPO_RAW": "http://127.0.0.1:%d" % self.server.server_port, "no_proxy": "*"}, **extra)
        r = subprocess.run([sys.executable, HOOK, *args], input=b'{"source": "startup"}', stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, timeout=20)
        self.assertEqual((r.returncode, r.stderr), (0, b""))
        if not r.stdout:
            return None
        answer = json.loads(r.stdout)
        self.assertEqual(list(answer), ["systemMessage"])  # the user sees this field
        return answer["systemMessage"]

    def requests(self):
        return len(self.server.requests)

    def test_compares_the_numbers(self):
        for installed, latest, newer in (("1.0", "1.1", True), ("1.0", "1.0", False), ("1.1", "1.0", False),
                                         ("1.9", "1.10", True), ("1.10", "1.9", False), ("1.9", "2.0", True)):
            with self.subTest(installed=installed, latest=latest):
                self.install(installed)
                self.set_cache(0, "0.0")
                self.publish(latest)
                self.assertEqual(self.run_hook(), LINE % (latest, installed) if newer else None)

    def test_one_request_in_3_hours_and_a_line_in_each_session(self):
        before = time.time()
        for _ in range(3):
            self.assertEqual(self.run_hook(), LINE % ("1.1", "1.0"))
        self.assertEqual(self.requests(), 1)
        self.assertAlmostEqual(self.read_cache()["next"], before + 3 * HOUR, delta=20)
        self.publish("1.2")
        self.set_cache(time.time() - 1, "1.1")
        self.assertEqual(self.run_hook(), LINE % ("1.2", "1.0"))
        self.assertEqual(self.requests(), 2)

    def test_no_line_after_the_update(self):
        self.assertIsNotNone(self.run_hook())
        self.install("1.1")
        self.assertIsNone(self.run_hook())
        self.assertEqual(self.requests(), 1)

    def test_the_request_contains_no_data(self):
        self.run_hook()
        line, headers = self.server.requests[0]
        self.assertEqual(line, "GET /VERSION HTTP/1.1")
        self.assertEqual(headers, {"Accept-Encoding": "identity", "Host": "127.0.0.1:%d" % self.server.server_port,
                                   "User-Agent": "update-check", "Connection": "close"})

    def test_offline_has_the_shorter_limit(self):
        offline = {"INSTALLER_REPO_RAW": "http://127.0.0.1:1"}  # no server on this port
        before = time.time()
        self.assertIsNone(self.run_hook(**offline))
        self.assertAlmostEqual(self.read_cache()["next"], before + HOUR, delta=20)
        self.assertIsNone(self.run_hook())
        self.assertEqual(self.requests(), 0)
        self.set_cache(0, "1.1")
        self.assertEqual(self.run_hook(**offline), LINE % ("1.1", "1.0"))  # the saved result stays

    def test_404(self):
        self.server.status = 404
        self.assertIsNone(self.run_hook())
        self.assertIsNone(self.run_hook())
        self.assertEqual(self.requests(), 1)

    def test_a_slow_server(self):
        self.server.slow_headers = 30
        start = time.time()
        self.assertIsNone(self.run_hook())
        self.assertLess(time.time() - start, 6)
        self.assertIsNone(self.run_hook())
        self.assertEqual(self.requests(), 1)

    def test_bad_content_is_not_printed(self):
        for bad in ("", "<html>9.9</html>", "9.9; rm x", "9", "9.9.9", "v9.9", "9.9\n9.9", "-9.9", "9" * 70, b"\xff\xfe9.9", "\u0669.\u0669"):
            with self.subTest(bad):
                self.set_cache(0, "0.0")
                self.publish(bad)
                self.assertIsNone(self.run_hook())
                self.assertNotIn("9.9", json.dumps(self.read_cache()["latest"]))  # the saved time can contain "9.9"

    def test_a_damaged_cache(self):
        for bad in ("", "x", "[]", '{"next": 0}', '{"next": "x", "latest": "9.9"}', '{"next": 99999999999, "latest": "$(x)"}'):
            with self.subTest(bad):
                with open(self.cache, "w") as f:
                    f.write(bad)
                self.assertEqual(self.run_hook(), LINE % ("1.1", "1.0"))

    def test_a_time_far_in_the_future(self):
        for hours in (1000, 20):  # 20: saved by the first build, which had a limit of 24 hours
            self.set_cache(time.time() + hours * HOUR, "1.0")
            self.assertEqual(self.run_hook(), LINE % ("1.1", "1.0"))

    def test_no_good_installed_version(self):
        for bad in ("", "x", "3"):
            self.install(bad)
            self.assertIsNone(self.run_hook())
        os.unlink(os.path.join(self.folder, "version"))
        self.assertIsNone(self.run_hook())
        self.assertEqual(self.requests(), 0)

    @unittest.skipIf(os.getuid() == 0, "root ignores folder permissions")
    def test_a_folder_that_is_not_writable(self):
        os.chmod(self.folder, 0o555)
        self.addCleanup(os.chmod, self.folder, 0o755)
        self.assertIsNone(self.run_hook())
        self.assertEqual(self.requests(), 0)

    def test_the_folder_of_pi(self):
        folder = os.path.join(self.home, "pi folder")
        os.makedirs(folder)
        with open(folder + "/version", "w") as f:
            f.write("0.9\n")
        self.assertEqual(self.run_hook([folder]), LINE % ("1.1", "0.9"))
        self.assertEqual(sorted(os.listdir(folder)), ["update-check.json", "version"])
        self.assertEqual(os.listdir(self.folder), ["version"])  # Claude Code has its own files

    def test_off_switch_and_worker(self):
        self.set_cache(0, "1.1")
        for extra in ({"CLAUDE_CODE_SETUP_NO_UPDATE_CHECK": "1"}, {"AGENT_ROLE": "worker"}):
            self.assertIsNone(self.run_hook(**extra))
        self.assertEqual(self.requests(), 0)
        self.assertIsNotNone(self.run_hook())


if __name__ == "__main__":
    unittest.main()
