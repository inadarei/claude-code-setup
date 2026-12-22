"""Tests for hooks/update_check.py. Each test runs the hook as Claude Code does, with a temporary HOME and a server on this computer."""
import http.server, json, os, shutil, subprocess, sys, tempfile, threading, time, unittest

HOOK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "hooks", "update_check.py")
HOUR = 3600
LINE = "inadarei's Claude Code Setup %s is available (you have %s). Update: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh"
NOTE = "Tell the owner once, at the start of your first reply: " + LINE
# A fixed clock: 2026-12-16 in the time zone of the test. The hook reads time.time() and the variable TZ.
DAY, TZ = 1797379200, "UTC"  # 2026-12-16 00:00 UTC
RUN_AT = "import runpy, sys, time; now = float(sys.argv.pop(1)); time.time = lambda: now; sys.argv.pop(0); runpy.run_path(sys.argv[0], run_name='__main__')"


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


class Base(unittest.TestCase):
    """A temporary HOME with version 1.0, and a server that has 1.1."""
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
        # Never the real hc of this computer: PATH has only the tools that the hook uses, and a false hc if a test adds it.
        self.path = os.path.join(self.home, "tools")
        os.makedirs(self.path)
        for tool in ("ps", "sh", "cat", "sleep"):
            os.symlink(shutil.which(tool), os.path.join(self.path, tool))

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
        answer = self.answer(args, **extra)
        if answer is None:
            return None
        self.assertEqual(list(answer), ["systemMessage"])  # the user sees this field
        return answer["systemMessage"]

    def answer(self, args=(), parent=None, hour=None, day=0, **extra):
        """Return the JSON answer, or None. parent: the command line of the tool, for example "claude -p", that starts the hook.
        hour: the local hour on the fixed clock, on the day DAY + day. Without it, the real clock."""
        env = {k: v for k, v in os.environ.items() if k not in ("AGENT_ROLE", "CLAUDE_CODE_SETUP_NO_UPDATE_CHECK", "CLAUDE_CODE_SESSION_ATTENDED")}
        env.update({"HOME": self.home, "INSTALLER_REPO_RAW": "http://127.0.0.1:%d" % self.server.server_port, "no_proxy": "*", "TZ": TZ, "PATH": self.path}, **extra)
        command = [sys.executable, HOOK, *args]
        if hour is not None:
            command = [sys.executable, "-c", RUN_AT, str(DAY + day * 24 * HOUR + hour * HOUR), HOOK, *args]
        if parent:  # a stand-in with the name of the tool and its words. It stays the parent of the hook, as the tool does.
            name, *words = parent.split()
            tool = os.path.join(self.home, "bin", name)
            os.makedirs(os.path.dirname(tool), exist_ok=True)
            with open(tool, "w") as f:
                f.write('#!/bin/sh\nshift %d\n"$@"\n' % len(words))  # not exec
            os.chmod(tool, 0o755)
            command = [tool, *words, *command]
        r = subprocess.run(command, input=b'{"source": "startup"}', stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, timeout=20)
        self.assertEqual((r.returncode, r.stderr), (0, b""))
        return json.loads(r.stdout) if r.stdout else None

    def requests(self):
        return len(self.server.requests)



class UpdateCheck(Base):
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


class LoudNote(Base):
    """ADR-42: once a local calendar day, from 11:00, an interactive session also gets a note for the model."""
    def setUp(self):
        super().setUp()
        self.set_cache(DAY + 1000 * HOUR, "1.1")  # a newer version is known, and no request is necessary

    def note(self, **kwargs):
        """The note, or None. The line for the user is always there."""
        answer = self.answer(**dict({"parent": "claude"}, **kwargs))
        self.assertEqual(answer["systemMessage"], LINE % ("1.1", "1.0"))
        if "hookSpecificOutput" not in answer:
            return None
        self.assertEqual(answer["hookSpecificOutput"]["hookEventName"], "SessionStart")
        return answer["hookSpecificOutput"]["additionalContext"]

    def told(self):
        return self.read_cache().get("told") or None

    def test_before_11_only_the_line(self):
        self.assertIsNone(self.note(hour=10.99))
        self.assertIsNone(self.told())  # the day is not used up
        self.assertEqual(self.note(hour=11), NOTE % ("1.1", "1.0"))

    def test_at_11_one_note_a_day(self):
        self.assertEqual(self.note(hour=11), NOTE % ("1.1", "1.0"))
        self.assertEqual(self.told(), "2026-12-16")
        self.assertIsNone(self.note(hour=15))  # a second session on the same day
        self.assertIsNone(self.note(hour=23.99))
        self.assertIsNone(self.note(hour=10, day=1))  # the next day, before 11:00
        self.assertEqual(self.note(hour=11, day=1), NOTE % ("1.1", "1.0"))
        self.assertEqual(self.told(), "2026-12-17")
        self.assertEqual(self.read_cache()["latest"], "1.1")

    def test_the_local_time_zone(self):
        # 18:00 UTC is 10:00 in Los Angeles, and 21:00 UTC is 13:00 there.
        self.assertIsNone(self.note(hour=18, TZ="America/Los_Angeles"))
        self.assertEqual(self.note(hour=21, TZ="America/Los_Angeles"), NOTE % ("1.1", "1.0"))
        self.assertEqual(self.told(), "2026-12-16")
        self.assertIsNone(self.note(hour=31, TZ="America/Los_Angeles"))  # 07:00 UTC of the next day is 23:00 of the same local day

    def test_a_damaged_told_is_not_told_today(self):
        for bad in ("x", 5, None, "2026-12-16 ", ["2026-12-16"]):
            with self.subTest(bad):
                with open(self.cache, "w") as f:
                    json.dump({"next": DAY + 1000 * HOUR, "latest": "1.1", "told": bad}, f)
                self.assertEqual(self.note(hour=12), NOTE % ("1.1", "1.0"))
                self.assertEqual(self.read_cache()["latest"], "1.1")  # the other values stay

    def test_damaged_other_values_keep_told(self):
        with open(self.cache, "w") as f:
            json.dump({"next": "x", "latest": "$(x)", "told": "2026-12-16"}, f)
        self.assertIsNone(self.note(hour=12))  # a new request finds 1.1, but the note was given today
        self.assertEqual(self.told(), "2026-12-16")
        self.assertEqual(self.requests(), 1)

    @unittest.skipIf(os.getuid() == 0, "root ignores folder permissions")
    def test_no_note_if_the_date_cannot_be_saved(self):
        self.set_cache(DAY + 13 * HOUR, "1.1")  # no request at 12:00, so the first save is the date
        os.chmod(self.folder, 0o555)
        self.addCleanup(os.chmod, self.folder, 0o755)
        self.assertIsNone(self.note(hour=12))
        self.assertIsNone(self.told())
        os.chmod(self.folder, 0o755)
        self.assertEqual(self.note(hour=12), NOTE % ("1.1", "1.0"))  # the day was not used up

    def test_only_in_an_interactive_session(self):
        for parent in ("claude -p", "claude --print", "claude --output-format stream-json", "claude --input-format=stream-json", "codex exec", "codex e", "pi", "python3"):
            with self.subTest(parent):
                self.assertIsNone(self.note(hour=12, parent=parent))
        self.assertIsNone(self.told())
        self.assertEqual(list(self.answer(hour=12)), ["systemMessage"])  # no parent tool
        for parent in ("claude --model opus", "codex --no-daemon"):
            with self.subTest(parent):
                with open(self.cache, "w") as f:
                    json.dump({"next": DAY + 1000 * HOUR, "latest": "1.1"}, f)
                self.assertEqual(self.note(hour=12, parent=parent), NOTE % ("1.1", "1.0"))

    def test_claude_code_says_if_the_session_is_attended(self):
        # Claude Code sets the variable for its hooks: "1" in an interactive session, "0" with -p (live test in test_claude.py). It wins over the command line.
        self.assertIsNone(self.note(hour=12, parent="claude", CLAUDE_CODE_SESSION_ATTENDED="0"))
        self.assertIsNone(self.note(hour=12, parent="codex exec", CLAUDE_CODE_SESSION_ATTENDED="1"))  # inherited from a Claude Code shell: not for Codex
        self.assertIsNone(self.told())
        self.assertEqual(self.note(hour=12, parent="claude -p", CLAUDE_CODE_SESSION_ATTENDED="1"), NOTE % ("1.1", "1.0"))

    def test_a_failure_of_the_parent_check_gives_the_line_and_no_note(self):
        bin_folder = os.path.join(self.home, "fake-bin")
        os.makedirs(bin_folder)
        for name, text in (("ps", "#!/bin/sh\nexit 1\n"), ("ps-slow", "#!/bin/sh\n/bin/sleep 5\n"), ("ps-bad", "#!/bin/sh\necho 'x sh -c y'\n")):
            with open(os.path.join(bin_folder, name), "w") as f:
                f.write(text)
            os.chmod(os.path.join(bin_folder, name), 0o755)
        for name in ("ps", "ps-slow", "ps-bad", None):  # failing, too slow (the limit is 2 seconds), a bad parent number, no ps
            with self.subTest(name):
                folder = os.path.join(self.home, "path-" + str(name))
                os.makedirs(folder)
                if name:
                    os.symlink(os.path.join(bin_folder, name), os.path.join(folder, "ps"))
                self.assertIsNone(self.note(hour=12, PATH=folder))  # the stand-in and the hook start with full paths
        self.assertIsNone(self.told())
        self.assertEqual(self.note(hour=12), NOTE % ("1.1", "1.0"))  # with the real ps

    def test_codex_has_its_own_day(self):
        folder = os.path.join(self.home, ".codex", "claude-code-setup")
        os.makedirs(folder)
        with open(folder + "/version", "w") as f:
            f.write("1.0\n")
        with open(folder + "/update-check.json", "w") as f:
            json.dump({"next": DAY + 1000 * HOUR, "latest": "1.1"}, f)
        self.assertEqual(self.note(hour=12), NOTE % ("1.1", "1.0"))
        self.assertEqual(self.note(hour=12, parent="codex", args=[folder]), NOTE % ("1.1", "1.0"))
        self.assertIsNone(self.note(hour=13, parent="codex", args=[folder]))

    def test_worker_and_no_newer_version(self):
        self.assertIsNone(self.answer(hour=12, parent="claude", AGENT_ROLE="worker"))
        self.install("1.1")
        self.assertIsNone(self.answer(hour=12, parent="claude"))
        self.assertIsNone(self.told())
        self.install("1.0")
        self.assertEqual(self.note(hour=12), NOTE % ("1.1", "1.0"))  # the lead gets the note, also after the two sessions above


class Machines(Base):
    """ADR-43: the daily check of the Herdr machines, with a false hc."""
    INSTALL = "Install it there: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh"

    def setUp(self):
        super().setUp()
        self.publish("1.0\n")
        self.saved = os.path.join(self.folder, "machines.json")
        self.log = os.path.join(self.home, "hc.log")

    def machines(self, delay=0, **states):
        """A false hc. states: name=(state, version file on that machine, None for no file, or a number for the exit status of hc exec)."""
        listed = json.dumps({"machines": [{"name": n, "state": s} for n, (s, _) in states.items()]})
        text = '#!/bin/sh\necho "$*" >>"%s"\nsleep %s\nif [ "$1" = machine ]; then echo \'%s\'; exit 0; fi\n' % (self.log, delay, listed)
        text += '[ "$1 $2 $4 $6" = "exec --on --timeout --" ] || exit 9\nmachine=$3\nshift 6\n'
        for name, (_, version) in states.items():
            remote = os.path.join(self.home, "remote", name)
            os.makedirs(remote + "/.claude/claude-code-setup", exist_ok=True)
            if isinstance(version, str):
                with open(remote + "/.claude/claude-code-setup/version", "w") as f:
                    f.write(version)
            text += '[ "$machine" != %s ] || %s\n' % (name, "exit %d" % version if isinstance(version, int) else "HOME='%s' exec \"$@\"" % remote)
        with open(self.path + "/hc", "w") as f:
            f.write(text)
        os.chmod(self.path + "/hc", 0o755)

    def read(self):
        with open(self.saved) as f:
            return json.load(f)

    def wait(self):
        """The check is a separate process. Wait for its result."""
        end = time.time() + 15
        while time.time() < end:
            if os.path.exists(self.saved) and "machines" in self.read() and self.read()["machines"] != {"wait": "no setup"}:
                return self.read()["machines"]
            time.sleep(0.02)
        self.fail("no result")

    def before(self):
        """A saved file from yesterday. The check replaces its machines."""
        with open(self.saved, "w") as f:
            json.dump({"next": 0, "machines": {"wait": "no setup"}, "told": {}}, f)

    def test_finds_the_machines(self):
        self.before()
        self.machines(none=("connected", None), old=("connected", "0.9\n"), same=("connected", "1.0\n"), newer=("connected", "1.10\n"), off=("disconnected", None),
                      login=("needs_login", None), fails=("connected", 7), text=("connected", "$(x)"))
        self.assertIsNone(self.run_hook())  # no output and no error
        self.assertEqual(self.wait(), {"none": "no setup", "old": "version 0.9"})
        self.assertAlmostEqual(self.read()["next"], time.time() + 24 * HOUR, delta=30)
        with open(self.log) as f:
            log = f.read()
        self.assertNotIn("exec --on off", log)
        self.assertNotIn("exec --on login", log)
        self.assertIsNone(self.run_hook())  # the same day
        time.sleep(0.5)
        with open(self.log) as f:
            self.assertEqual(f.read(), log)

    def test_compares_with_the_newest_version(self):
        self.before()
        self.publish("1.1\n")
        self.machines(same=("connected", "1.0\n"))
        self.assertEqual(self.run_hook(), LINE % ("1.1", "1.0"))
        self.assertEqual(self.wait(), {"same": "version 1.0"})

    def test_no_delay(self):
        self.before()
        self.set_cache(time.time() + HOUR, "1.0")
        self.machines(delay=3, none=("connected", None))
        start = time.time()
        self.assertIsNone(self.run_hook())
        self.assertLess(time.time() - start, 2.5)  # one call of this hc needs 3 seconds, and the check needs two
        self.assertEqual(self.wait(), {"none": "no setup"})

    def test_no_hc_and_no_check(self):
        self.assertIsNone(self.run_hook())
        self.assertFalse(os.path.exists(self.saved))
        self.machines(none=("connected", None))
        for extra in ({"CLAUDE_CODE_SETUP_NO_UPDATE_CHECK": "1"}, {"AGENT_ROLE": "worker"}):
            self.assertIsNone(self.run_hook(**extra))
        time.sleep(0.5)
        self.assertFalse(os.path.exists(self.saved) or os.path.exists(self.log))

    def test_hc_fails(self):
        for text in ("#!/bin/sh\nexit 1\n", "#!/bin/sh\necho x\n"):
            with self.subTest(text):
                self.before()
                with open(self.path + "/hc", "w") as f:
                    f.write(text)
                os.chmod(self.path + "/hc", 0o755)
                self.assertIsNone(self.run_hook())
                time.sleep(1)
                self.assertEqual(self.read()["machines"], {"wait": "no setup"})  # the last result stays

    def test_the_daily_note(self):
        def saved(**more):
            with open(self.saved, "w") as f:
                json.dump(dict({"next": DAY + 1000 * HOUR, "machines": {"vps": "version 0.9", "idspark": "no setup", "bad name;": "no setup", "x": "$(x)"}, "told": {}}, **more), f)
        saved()
        self.set_cache(DAY + 1000 * HOUR, "1.0")
        line = "The setup is missing or old on these Herdr machines: idspark (no setup), vps (version 0.9). " + self.INSTALL
        self.assertIsNone(self.answer(parent="claude", hour=10))
        self.assertIsNone(self.answer(parent="claude -p", hour=12))
        self.assertEqual(self.answer(parent="claude", hour=12), {"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": "Tell the owner once, at the start of your first reply: " + line}})
        self.assertIsNone(self.answer(parent="claude", hour=13))  # one time a day
        self.assertEqual(self.read()["told"], {"idspark": "2026-12-16", "vps": "2026-12-16"})  # the guard gives no second note
        saved(told={"idspark": "2026-12-17"})  # the guard gave a note for this one
        self.publish("1.1")
        answer = self.answer(parent="claude", hour=12, day=1)
        self.assertEqual(answer["systemMessage"], LINE % ("1.1", "1.0"))
        self.assertEqual(answer["hookSpecificOutput"]["additionalContext"], NOTE % ("1.1", "1.0") + " The setup is missing or old on these Herdr machines: vps (version 0.9). " + self.INSTALL)

    def test_the_two_notes_are_independent(self):
        """A machine note and a version note on the same day: one never stops the other."""
        def saved(*names):
            with open(self.saved, "w") as f:
                json.dump({"next": DAY + 1000 * HOUR, "machines": {n: "no setup" for n in names}, "told": {}}, f)
        note = lambda hour, day=0: (self.answer(parent="claude", hour=hour, day=day) or {}).get("hookSpecificOutput", {}).get("additionalContext")
        first = "Tell the owner once, at the start of your first reply: "
        machine = "The setup is missing or old on these Herdr machines: idspark (no setup). " + self.INSTALL
        self.set_cache(DAY + 1000 * HOUR, "1.0")
        saved("idspark")
        self.assertEqual(note(12), first + machine)
        self.publish("1.1")
        self.assertEqual(note(16), NOTE % ("1.1", "1.0"))  # after the limit for requests. The machine is not in it
        self.assertIsNone(note(17))
        saved()
        self.assertEqual(note(12, day=1), NOTE % ("1.1", "1.0"))
        saved("idspark")
        self.assertEqual(note(13, day=1), first + machine)  # the version is not in it
        self.assertIsNone(note(14, day=1))

    def test_a_damaged_file(self):
        self.set_cache(DAY + 1000 * HOUR, "1.0")
        for bad in ("", "x", "[]", '{"machines": 5, "told": 5, "next": "x"}'):
            with self.subTest(bad):
                with open(self.saved, "w") as f:
                    f.write(bad)
                self.assertIsNone(self.answer(parent="claude", hour=12))


if __name__ == "__main__":
    unittest.main()
