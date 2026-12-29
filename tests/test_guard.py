"""Tests for hooks/guard.py. Each test runs the hook as Claude Code does."""
import json, os, re, shutil, subprocess, sys, tempfile, time, unittest

GUARD = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "hooks", "guard.py")
BASE = tempfile.mkdtemp(prefix=".guard-test-", dir=os.environ.get("TEST_BASE") or os.path.dirname(os.path.abspath(__file__)))  # not in /tmp: temporary files are free
REPO = os.path.join(BASE, "repo")
HOME = os.path.join(BASE, "home")  # the hook reads the allow rules of the user
WORKERS = ({"role": "worker"}, {"agent_id": "a1", "agent_type": "general-purpose"})


def setUpModule():
    subprocess.run(["git", "init", "-q", "-b", "main", REPO], check=True)
    os.makedirs(REPO + "/docs")
    os.symlink("../src", REPO + "/docs/link")
    os.makedirs(HOME + "/.claude")


def tearDownModule():
    subprocess.run(["rm", "-rf", BASE])


def run(tool, data, role=None, args=(), **extra):
    return send(json.dumps(dict({"tool_name": tool, "tool_input": data, "cwd": REPO}, **extra)).encode(), role, args)


def send(event, role=None, args=(), **more):
    env = dict({k: v for k, v in os.environ.items() if k != "AGENT_ROLE"}, **dict({"HOME": HOME}, **more))
    if role:
        env["AGENT_ROLE"] = role
    r = subprocess.run([sys.executable, GUARD, *args], input=event, stdout=subprocess.PIPE, env=env, check=True)
    return json.loads(r.stdout)["hookSpecificOutput"]["permissionDecision"] if r.stdout else None


class Guard(unittest.TestCase):
    def shell(self, want, commands, role=None, **extra):
        for c in commands:
            with self.subTest(c):
                self.assertEqual(run("Bash", {"command": c}, role, **extra), want)

    def test_lead_reads_never_ask(self):
        self.shell(None, [
            "ls -la", "git status -sb && git log --oneline -5", "git diff HEAD~1 | head -50", "rg -n 'rm -rf' src", "rg 'a > b' .",
            "curl -fsSL https://example.com | head", "gh pr view 1 --json state", "make test 2>&1 | tail -5", "npm test", "ps aux | rg node",
            "cat a.txt 2>/dev/null", "jq '.a > 1' x.json", "python3 -c 'print(1)'", "hc read --lines 50 w1", "hc wait --children all",
            "hc send w1 'continue'", "claude --version", "git add docs && git commit -m 'Explain git push and rm'", "git fetch origin",
            "for f in *.py; do wc -l $f; done", "# don't stop\nls", "sed -n '1,5p' src/a.py", "git worktree list", "hc run cargo test", "echo $(git rev-parse HEAD)",
            "rg '>' src", "command -v rm claude", "hc run --help 2>&1 | head", "git commit -m 'Do not use `rm x` or $(rm y)'", "diff <(git show a) <(git show b)",
            "ls # don't stop", "git checkout my-branch", "git stash list", "gh pr create --body 'see /merge'", "timeout 60 npm test"])

    def test_lead_push_never_asks(self):
        self.shell(None, ["git push origin main", "git push -f origin x"])

    def test_lead_documentation_and_temporary_files_never_ask(self):
        self.shell(None, ["echo x > docs/a.md", "echo x >> README.md", "mkdir -p docs/adr", "S=/tmp/x; mkdir -p $S; cat > $S/a <<'E'\nrm -rf src > b\nE",
                          "rm -f /tmp/x", "cp src/a.py /tmp/a.py", "sed -i '' 's/a/b/' docs/a.md",
                          "rm -f /tmp/x 2>&1", "T=$(mktemp -d); echo x > $T/a", "export S=/tmp/x; touch $S/a", "cat > /tmp/a <<E\ngit push 'x\nE", "tee docs/a.md <<'E'\nrm -rf src\nE",
                          "python3 -c \"open('/tmp/a','w')\"", "git restore docs/a.md", "mkdir docs", "find /tmp/x -delete"])
        for p in ("docs/a.md", "README.md", "/tmp/a.py"):
            self.assertEqual(run("Write", {"file_path": os.path.join(REPO, p)}), "allow")

    def test_lead_changes_are_refused(self):
        self.shell("deny", [
            "echo x > src/a.py", "sed -i '' 's/a/b/' src/a.py", "rm src/a.py", "ls && rm -rf src", "sh -c 'rm src/a.py'", "FOO=1 rm src/a.py",
            "/bin/rm src/a.py", "echo $(rm src/a.py)", "cat > src/a.py <<'E'\nx\nE", "echo x | tee src/a.py", "git checkout -- src", "git reset --hard",
            "git -C . clean -fd", "cp /tmp/a.py src/a.py", "mv docs/a.md src/a.md", "echo x > docs/link/a.py", "echo x > docs/../src/a.py", "cd src && touch a.py",
            "python3 - <<'E'\nopen('src/a.py','w').write('x')\nE", "python3 -c \"open('a','w')\"", "find . -name '*.py' -delete", "gh pr merge 1", "hc exec touch a",
            "hc keys w1 enter",
            "hc put a w1:a", "hc file write w1 a", "hc file edit w1 a", "codex exec 'x' && rm src/a.py",
            "timeout 60 rm src/a.py", "fd x | xargs -0 rm", "xargs -I {} rm {}", "echo x > src/a.py; cd /tmp", "bash <<'E'\nrm src/a.py\nE", "echo \"$(rm src/a.py)\"",
            "git --no-pager restore src", "hc run touch src/a.py", "git stash"])
        for p in ("src/a.py", "docs/link/a.py", "docs/../src/a.py"):
            self.assertEqual(run("Edit", {"file_path": os.path.join(REPO, p)}), "deny")
        self.assertEqual(run("NotebookEdit", {"notebook_path": REPO + "/a.ipynb"}), "deny")
        self.shell("ask", ["echo 'not closed"])

    def test_lead_starts_agents(self):
        good = "env AGENT_ROLE=worker claude --model opus --permission-mode auto 'You are a worker. Fix it'"
        self.shell("ask", ["hc run --bg --name w1 --cwd . " + good, good, "timeout 60 " + good, "timeout -k 5 60s " + good, "nohup nice -n 5 " + good + " &", "hc run --bg timeout 60 " + good, "(cd src && " + good + ")", "codex exec 'x'", "hc run --bg codex 'x'", "hc run --bg --name r no-such-template-x 'x'"])
        self.shell("deny", ["claude -p x", "hc run --bg --name w1 claude 'x'", "hc run --bg env AGENT_ROLE=worker claude 'no model'", "sh -c 'claude -p x'"])
        self.assertEqual(run("Agent", {"subagent_type": "general-purpose"}), "ask")
        self.assertEqual(run("Agent", {}), "ask")
        for t in ("Explore", "Plan", "web-fetch"):
            self.assertIsNone(run("Agent", {"subagent_type": t}))

    def test_codex_commands_without_a_model(self):
        for role in (None, "worker"):
            self.shell(None, ["codex execpolicy check --rules a.rules claude -p x", "codex sandbox -- ls", "codex sandbox -P lead -c a=1 --log-denials sh -c 'cat a'", "codex sandbox --config=a=1 ls"], role)
        inner = ["claude -p x", "-- claude -p x", "-P lead claude -p x", "git push origin main", "sh -c 'git push origin main'", "-c a=1 -- gh pr merge 1", "env A=1 claude -p x", "codex exec x", "codex sandbox claude -p x"]
        unclear = ["", "-C src ls", "--new-option ls", "-Plead ls", "help", "-C src git push origin main --help"]
        self.shell("deny", ["codex sandbox " + c for c in inner + unclear] + ["codex execpolicy x", "codex -c a=1 sandbox ls", "codex exec sandbox"], "worker")
        self.shell("ask", ["codex sandbox " + c for c in unclear])
        self.shell("deny", ["codex sandbox " + c for c in ("rm src/a.py", "-P lead -- rm src/a.py", "sh -c 'echo x > src/a.py'", "gh pr merge 1")])

    def test_lead_markdown_and_tmp(self):
        os.makedirs(REPO + "/src", exist_ok=True)
        for link, target in (("src/link.md", "a.py"), ("src/agents-link.md", "../AGENTS.md"), ("src/AGENTS.md", "b.md"), ("src/claude-link.md", "../CLAUDE.md"), ("src/CLAUDE.md", "b.md"), ("src/out.md", "/no-repository/a.md")):
            os.symlink(target, os.path.join(REPO, link))
        for p in ("GUIDE.md", "src/new.md", "src/MY-AGENTS.md", "tmp/a.py", "docs/CLAUDE.md", "tmp/CLAUDE.md"):
            for tool in ("Edit", "Write"):
                self.assertEqual(run(tool, {"file_path": os.path.join(REPO, p)}), "allow", p)
        refused = ["AGENTS.md", "agents.md", "Agents.MD", "src/sub/AGENTS.md", "src/agents-link.md", "src/AGENTS.md", "CLAUDE.md", "claude.md", "Claude.MD", "src/sub/CLAUDE.md", "src/claude-link.md", "src/CLAUDE.md", "src/link.md", "src/out.md", "src/notes.md.py", "src/md", "src/tmp/a.py"]
        for p in [os.path.join(REPO, p) for p in refused] + ["/no-repository/a.md"]:
            self.assertEqual(run("Write", {"file_path": p}), "deny", p)
            self.shell("deny", ["echo x > " + p, "echo x | tee " + p])
        self.shell(None, ["echo x > GUIDE.md", "echo x >> src/new.md", "echo x | tee -a src/new.md", "cd src && echo x > new.md", "mkdir -p tmp/a", "echo x > tmp/a.py", "cp src/a.py tmp/a.py", "rm -rf tmp/a"])
        self.shell("deny", ["rm GUIDE.md", "mv GUIDE.md docs/a.md", "mv docs/a.md b.md", "git rm GUIDE.md", "find . -name '*.md' -delete", "cd src && echo x > AGENTS.md",
                            "cd /no-repository && echo x > a.md", "echo x | tee a.md src/a.py", "echo x > a.md && rm src/a.py", "mv tmp/a.py src/a.py"])

    def test_lead_markdown_in_session_folder(self):
        out = tempfile.mkdtemp(prefix=".guard-test-", dir=os.environ.get("TEST_BASE") or "/var/tmp")  # not in a Git repository and not a temporary folder of the guard
        self.addCleanup(shutil.rmtree, out)
        home, project = out + "/home", out + "/project"
        for d in ("/.claude/skills/x", "/.codex/x", "/.pi/agent", "/.gemini/config"):
            os.makedirs(home + d)
        os.makedirs(project + "/sub")
        os.makedirs(out + "/other")
        os.symlink(home + "/.claude", out + "/link")
        os.symlink(home + "/.claude", project + "/cfg")
        os.symlink(out + "/outside.md", project + "/escape.md")

        def send_to(cwd, tool, data, **env):
            return send(json.dumps({"tool_name": tool, "tool_input": data, "cwd": cwd}).encode(), HOME=home, **env)

        def write(cwd, path, **env):
            return send_to(cwd, "Write", {"file_path": os.path.join(cwd, path)}, **env)

        for path in ("a.md", "sub/a.md"):
            self.assertEqual(write(project, path), "allow", path)
            self.assertEqual(send_to(project, "Bash", {"command": "echo x > " + path}), None, path)
        refused = [(project, p) for p in ("AGENTS.md", "sub/claude.md", "a.py", "../a.md", "cfg/a.md", "escape.md")]
        refused += [(c, "a.md") for c in (home, out, "/", out + "/link", home + "/.claude/skills/x", home + "/.codex/x", home + "/.pi/agent", home + "/.gemini/config")]
        refused += [(home + "/" + c, "a.md") for c in (".claude", ".codex", ".pi", ".gemini")]
        for cwd, path in refused:
            self.assertEqual(write(cwd, path), "deny", (cwd, path))
        for command in ("cd " + out + " && echo x > a.md", "rm a.md", "cd ../other && echo x > docs/file.py", "cd ../other && echo x > README.md"):
            self.assertEqual(send_to(project, "Bash", {"command": command}), "deny", command)
        self.assertEqual(send_to(project, "Bash", {"command": "echo x > docs/file.py"}), None)
        for variable in ("CLAUDE_CONFIG_DIR", "CODEX_HOME", "PI_CODING_AGENT_DIR"):
            with self.subTest(variable):
                self.assertEqual(write(out + "/other", "a.md"), "allow")
                self.assertEqual(write(out + "/other", "a.md", **{variable: out + "/other"}), "deny")
                self.assertEqual(write(out, "a.md", **{variable: out + "/other"}), "deny")

    def test_codex_mode(self):
        codex = {"args": ["codex"]}
        stop = ["git push origin main", "git push -f origin x", "gh pr merge 1", "codex exec x", "hc run --bg codex x", "git push origin main 'not closed"]
        self.shell("deny", stop, "worker", **codex)
        self.shell(None, ["rm src/a.py", "git push origin HEAD:x", "echo 'not closed"], "worker", **codex)
        self.shell(None, stop + ["rm src/a.py", "echo 'not closed"], **codex)
        self.shell(None, stop, agent_id="a1", **codex)
        self.assertEqual(run("spawn_agent", {"message": "x"}, "worker", **codex), "deny")
        self.assertIsNone(run("spawn_agent", {"message": "x"}, **codex))
        for role in (None, "worker"):
            self.assertIsNone(run("apply_patch", {"command": "*** Begin Patch"}, role, **codex))

    def test_rm(self):
        self.shell("deny", ["rm src/a.py", "rm -rf src"])
        self.shell(None, ["rm docs/a.md", "rm -rf /tmp/x"])
        self.shell(None, ["rm src/a.py", "rm -rf src"], "worker")

    def test_worker_never_asks(self):
        free = ["rm -rf build", "echo x > src/a.py", "git push -u origin my-branch", "git push origin HEAD:my-branch", "gh pr create --fill", "git push origin feature/main", "git commit -F - <<'E'\ngit push origin main\nE", "echo 'git push origin main'", "git reset --hard", "echo 'not closed"]
        stop = ["git push origin main", "git push origin HEAD:main", "git push origin HEAD:refs/heads/main", "git push", "git push origin HEAD", "git push -f origin x", "git push --force-with-lease origin x",
                "git push origin +x", "git push origin :x", "cd docs && git push origin main", "git --no-pager push origin main", "timeout 60 git push origin main", "sh -c 'git push origin main'", "gh pr merge 1", "gh api -X PUT repos/a/b/pulls/1/merge",
                "claude -p x", "hc run --bg claude x", "env AGENT_ROLE=worker claude --model opus x", "git push origin main 'not closed"]
        for extra in ({"role": "worker"}, {"agent_id": "a1", "agent_type": "general-purpose"}):
            self.shell(None, free, **extra)
            self.shell("deny", stop, **extra)
            self.assertIsNone(run("Edit", {"file_path": REPO + "/src/a.py"}, **extra))
            self.assertEqual(run("Agent", {"subagent_type": "general-purpose"}, **extra), "deny")

    def test_sudo_and_brew_ask(self):
        real = ["sudo ls", "brew install jq", "brew", "/opt/homebrew/bin/brew list", "/usr/bin/sudo -n true", "\\sudo ls", "'brew' list", "B=brew; $B list",
                "env A=1 brew list", "time brew update", "timeout 60 brew update", "nohup nice -n 5 brew update &", "echo jq | xargs brew install", "echo jq | xargs -I {} brew info {}", "command sudo ls", "exec brew list",
                "cd docs && brew list", "ls; sudo ls", "ls || brew list", "echo x | sudo tee /tmp/a", "if true; then brew list; fi", "for p in a b; do brew info $p; done", "(brew list)", "{ brew list; }", "ls\nbrew list", "! brew list", "ls & brew list",
                "echo $(brew --prefix)", "echo \"$(brew --prefix)/bin\"", "P=$(brew --prefix) ls", "P=`brew --prefix`; ls", "echo \"`brew --prefix`\"", "diff <(brew list) /tmp/a",
                "sh -c 'brew list'", "bash -lc \"ls && sudo ls\"", "sh -c brew", "eval brew list", "eval 'sudo ls'", "bash <<'E'\nbrew list\nE", "zsh -c 'sh -c \"brew list\"'",
                "find /tmp -name a -exec sudo ls {} \\;", "find /tmp -execdir brew info {} +", "fd a /tmp -x brew info", "find /tmp -exec ls {} \\; -exec sh -c 'brew info $1' _ {} \\;",
                "arch -arm64 brew install jq", "caffeinate -i brew upgrade", "watch -n 5 'brew list'", "sudo -u root ls", "sudo -k", "sudo A=1 ls", "sudo brew list", "hc run --bg --name x brew list"]
        for extra in ({},) + WORKERS:
            self.shell("ask", real, **extra)

    def test_sudo_and_brew_as_text_do_not_ask(self):
        text = ["echo 'sudo rm x; brew list'", "echo run sudo or brew", "echo \"use: sudo ls && brew list\"", "git commit -m 'Ask before sudo and brew'", "git commit -m \"Fix it; brew install x (sudo ls)\"", "git log --grep 'sudo *'",
                "git commit -F - <<'E'\nsudo ls\nbrew list\nE", "git commit -m \"$(cat <<'E'\nUse sudo ls; $(brew list)\n\nIt's `brew x`\nE\n)\"", "cat > /tmp/a.sh <<'E'\n#!/bin/sh\nsudo ls && brew list\nE", "python3 - <<'E'\nprint('sudo ls')\nE",
                "rg 'sudo|brew' docs", "rg -n brew", "rg \"Bash\\(sudo \\*\\)\" .", "cat brew", "ls docs/sudo docs/brew.md", "ls /opt/homebrew/bin", "git switch -c sudo-brew-guard", "ls # sudo ls", "command -v brew", "which brew sudo", "brew.sh x",
                "A='sudo ls'; echo \"$A\"", "for p in sudo brew; do echo $p; done", "find . -name brew", "find /tmp -name sudo -exec ls {} \\;", "gh pr create --body 'run: brew list'", "hc send w1 'sudo ls'", "echo \"\\$(brew list)\"", "[ -x /opt/homebrew/bin/brew ] && ls"]
        for extra in ({},) + WORKERS:
            self.shell(None, text, **extra)

    def test_a_refusal_is_stronger_than_the_question_for_sudo(self):
        self.shell("deny", ["sudo rm src/a.py", "sudo -k rm src/a.py", "sudo -s rm src/a.py", "sudo -g wheel rm src/a.py", "sudo -u root -- rm src/a.py", "/usr/bin/sudo rm src/a.py", "brew list && rm src/a.py", "rm src/a.py; sudo ls", "sudo gh pr merge 1", "sudo claude -p x", "echo x | sudo tee src/a.py"])
        for extra in WORKERS:
            self.shell("deny", ["sudo git push origin main", "sudo -k git push origin main", "brew list; git push -f origin x", "sudo gh pr merge 1", "sudo claude -p x", "sudo 'not closed && git push origin main"], **extra)
            self.shell(None, ["rm src/a.py", "echo 'not closed"], **extra)
        self.shell("ask", ["sudo rm docs/a.md", "sudo codex exec x"])

    def test_sudo_and_brew_in_a_command_that_the_hook_cannot_read(self):
        for extra in ({},) + WORKERS:
            self.shell("ask", ["brew install 'not closed", "echo 'not closed; sudo ls"], **extra)
        with_path = {"cwd": REPO + "/sudo brew", "description": "sudo and brew"}
        self.shell(None, ["echo 'not closed", "ls homebrew sudo-x 'not closed"], "worker", **with_path)

    def test_an_allow_rule_of_the_user(self):
        path = HOME + "/.claude/settings.json"
        self.addCleanup(os.unlink, path)
        for rule, brew in (("Bash(brew *)", None), ("Bash(brew:*)", None), ("Bash(brew list *)", "ask"), ("Bash", "ask")):
            with open(path, "w") as f:
                json.dump({"permissions": {"allow": [rule]}}, f)
            for extra in ({},) + WORKERS:
                self.shell(brew, ["brew install jq", "brew 'not closed"] if extra else ["brew install jq"], **extra)
                self.shell("ask", ["sudo ls", "sudo brew list"], **extra)
        for bad in ("", "[]", '{"permissions": {"allow": 1}}'):
            with open(path, "w") as f:
                f.write(bad)
            self.shell("ask", ["brew list"])

    def test_codex_gets_no_question_for_sudo_and_brew(self):
        for role in (None, "worker"):
            self.shell(None, ["sudo ls", "brew list", "sudo rm src/a.py", "sudo 'not closed", "find . -exec brew x \\;"], role, args=["codex"])
        self.shell("deny", ["sudo git push origin main"], "worker", args=["codex"])

    def test_read_only_sub_agent_has_the_limits_of_the_lead(self):
        self.shell("deny", ["rm src/a.py"], agent_id="a1", agent_type="Explore")

    def test_input_that_is_not_utf_8(self):
        for locale in ("en_US.UTF-8", "C"):
            for tool, command, role, args, want in (("Bash", b"rm src/a.py", None, [], "deny"), ("Bash", b"git push origin main", "worker", [], "deny"), ("Bash", b"ls", None, [], None),
                                                    ("Bash", b"cat .env", None, ["codex"], "deny"), ("Bash", b"git push origin main", "worker", ["codex"], "deny"), ("Bash", b"ls", None, ["codex"], None),
                                                    ("bash", b"rm src/a.py", None, ["pi"], "deny"), ("bash", b"cat .env", "worker", ["pi"], "deny"), ("bash", b"ls", None, ["pi"], "allow")):
                with self.subTest(command, locale=locale, args=args):
                    event = b'{"tool_name":"%s","tool_input":{"command":"%s # \xff"},"cwd":"%s"}' % (tool.encode(), command, REPO.encode())
                    self.assertEqual(send(event, role, args, LC_ALL=locale), want)

    def test_cd_applies_only_in_its_own_part(self):
        self.shell("deny", ["(cd /tmp); rm src/a.py", "(cd /tmp && ls); rm src/a.py", "(cd /tmp && ls)>/tmp/o; rm src/a.py", "cd /tmp | cat; rm src/a.py", "ls | cd /tmp; rm src/a.py", "cd /tmp && ls & rm src/a.py",
                            "echo $(cd /tmp); rm src/a.py", "echo \"$(cd /tmp)\"; rm src/a.py", "echo `cd /tmp`; rm src/a.py", "sh -c 'cd /tmp && ls'; rm src/a.py", "((cd /tmp); rm src/a.py)", "(cd /tmp; (cd src)); rm src/a.py",
                            "{ cd /tmp; ls; } | cat; rm src/a.py", "for d in a; do cd /tmp; done | cat; rm src/a.py", "if cd /tmp | cat; then rm src/a.py; fi", "(case x in a) cd /tmp;; esac); rm src/a.py", "(cd /tmp); cd src && rm a.py"])
        self.shell(None, ["cd /tmp && rm a", "(cd /tmp && rm a)", "{ cd /tmp; }; rm a", "(cd /tmp; (cd /usr); rm a)", "(cd /usr; (cd /tmp && rm a))", "cd /tmp; (cd /usr | cat); rm a", "ls | (cd /tmp && tee a)", "cd /tmp && ls | cat && rm a",
                          "cd /tmp || exit; rm a", "if cd /tmp; then rm a; fi", "for d in a; do cd /tmp; done; rm a", "case x in a) cd /tmp;; esac; rm a", "cd /tmp\nls | wc\nrm a", "cd /tmp; sh -c 'cd /usr && ls'; rm a", "(cd src); rm docs/a.md"])

    def test_cd_selects_the_branch_for_the_push(self):
        other = BASE + "/other"
        subprocess.run(["git", "init", "-q", "-b", "my-branch", other], check=True)
        self.shell("deny", ["(cd %s); git push origin HEAD" % other, "cd %s | cat; git push" % other, "echo $(cd %s); git push origin HEAD" % other], "worker")
        self.shell(None, ["cd %s && git push origin HEAD" % other, "(cd %s && git push)" % other, "{ cd %s; }; git push" % other], "worker")

    def test_eval(self):
        self.shell("deny", ["eval rm src/a.py", "eval 'rm src/a.py'", "eval \"rm\" 'src/a.py'", "eval echo x '>' src/a.py", "eval eval rm src/a.py", "eval cat .env", "eval claude -p x", "eval gh pr merge 1", "eval cd src; rm a.py"])
        self.shell("ask", ["eval codex exec x", "eval brew list"])
        self.shell(None, ["eval ls", "eval rm /tmp/a", "eval cd /tmp; rm a", "eval \"$(ssh-agent -s)\"", "eval $X", "eval", "eval echo 'rm src/a.py'"])
        for extra in WORKERS:
            self.shell("deny", ["eval git push origin main", "eval 'git push origin main'", "eval claude -p x", "eval cat .env"], **extra)
            self.shell(None, ["eval rm src/a.py", "eval git push origin x"], **extra)

    def test_lead_downloads_and_archives(self):
        self.shell("deny", ["curl -o src/a.py URL", "curl -osrc/a.py URL", "curl -sSLo src/a.py URL", "curl URL --output src/a.py", "curl --output=src/a.py URL", "curl -O URL", "curl -sSLO URL", "curl --remote-name URL", "curl --output-dir src -O URL", "curl --output-dir src -o a URL", "curl -o $f URL", "curl -o /tmp/a URL -o src/a.py URL",
                            "wget URL", "wget -q URL", "wget -O src/a.py URL", "wget -qOsrc/a.py URL", "wget -P src URL", "wget -i list", "tar xf a.tar", "tar -xzf a.tar", "tar xf a.tar -C src", "tar xfC a.tar src", "tar -x --file a.tar --directory=src", "git archive HEAD | tar x", "tar czf a.tgz src", "tar -c -f a.tar src", "tar rf a.tar src",
                            "unzip a.zip", "unzip -o a.zip -d src", "rsync -a a/ src/", "rsync -a a/ src/ --exclude /tmp/x", "scp host:a src/a.py", "scp -P 22 host:a src/a.py", "awk -i inplace '{print}' src/a.py", "gawk -iinplace '{print}' src/a.py", "gawk --include=inplace -f /tmp/p.awk src/a.py", "cd /tmp && tar xf a.tar -C " + REPO])
        self.shell(None, ["curl URL", "curl -fsSL URL | sh", "curl -XPOST URL", "curl -H 'A: -o b' URL", "curl -o /dev/null -w '%{http_code}' URL", "curl -o - URL", "curl -o /tmp/x URL", "curl -sSLo /tmp/x URL", "curl --output-dir /tmp -O URL", "cd /tmp && curl -O URL", "cd /tmp && for p in a b; do curl URL/$p -o $p.md; done", "curl -o docs/$p.md URL", "curl -o GUIDE.md URL",
                          "wget -O - URL", "wget -qO- URL", "wget -O /tmp/x URL", "wget -P /tmp URL", "wget --spider URL", "wget --version", "tar tf a.tar", "tar -tzvf a.tgz", "tar xf a.tar -C /tmp/x", "tar -xzf a.tar -C docs", "tar xfC a.tar /tmp/x", "tar xOf a.tar a", "cd /tmp && tar xf a.tar", "tar czf /tmp/a.tgz src", "tar cf - src | tar xf - -C /tmp/x",
                          "unzip -l a.zip", "unzip -t a.zip", "unzip -p a.zip a", "unzip -q a.zip -d /tmp/x", "rsync -n a/ src/", "rsync -avn a/ src/", "rsync --dry-run a/ src/", "rsync -a src/ /tmp/x --exclude a", "rsync -a src/ host:b", "scp src/a.py host:b", "scp host:a /tmp/a", "awk '{print}' src/a.py", "awk -i inplace '{print}' docs/a.md"])
        self.shell(None, ["curl -o src/a.py URL", "tar xf a.tar", "unzip a.zip"], "worker")

    def test_secrets_in_shell_commands(self):
        for extra in ({},) + WORKERS:
            self.shell("deny", ["cat .env", "head -n 5 ~/.ssh/id", "grep KEY .env.local", "cp .env /tmp/x", "(cd ~/.ssh && cat id)", "echo \"$(cat .env)\"", "sudo cat .env", "cat .env 'not closed", "x ~/.ssh/id 'not closed"], **extra)
            self.shell(None, ["cat .env.example", "ls -la .env", "grep .env README.md", "rg '\\.env' src", "git commit -m 'Read .env'", "ssh -i ~/.ssh/id host", "(cd ~/.ssh); cat id"], **extra)
        self.shell(None, ["cat .env.example 'not closed"], "worker")

    def test_ssh_config_and_known_hosts_are_not_secret(self):  # ADR-46; fake files only
        ssh = HOME + "/.ssh"
        os.makedirs(ssh, exist_ok=True)
        for name in ("config", "known_hosts", "id_ed25519", "work"):
            with open(os.path.join(ssh, name), "w") as f:
                f.write("fake\n")
        self.addCleanup(lambda: [os.unlink(os.path.join(ssh, n)) for n in ("config", "known_hosts", "id_ed25519", "work")])
        free, keys = ["~/.ssh/config", "~/.ssh/known_hosts", ssh + "/config"], ["~/.ssh/id_ed25519", "~/.ssh/work", "~/.ssh/config.d/x", "~/.ssh/known_hosts.old", "~/.ssh/CONFIG", ssh + "/Known_Hosts"]
        patch = "*** Begin Patch\n*** Update File: %s\n@@\n-a\n+b\n*** End Patch\n"
        free_pi = (None, "allow")  # Pi gets "allow" if the guard has no objection

        def agy(tool, args, role):
            env = dict({k: v for k, v in os.environ.items() if k != "AGENT_ROLE"}, HOME=HOME, **({"AGENT_ROLE": role} if role else {}))
            r = subprocess.run([sys.executable, GUARD, "agy"], input=json.dumps({"toolCall": {"name": tool, "args": args}, "cwd": REPO}).encode(), stdout=subprocess.PIPE, env=env, check=True)
            return json.loads(r.stdout)["decision"] if r.stdout else None
        for role in (None, "worker"):
            for p in free:
                for c in ("cat %s", "sed -n 1p %s", "grep Host %s", "cp %s /tmp/x"):
                    with self.subTest(c % p, role=role):
                        self.assertIsNone(run("Bash", {"command": c % p}, role))
                        self.assertIsNone(run("Bash", {"command": c % p}, role, ["codex"]))
                with self.subTest("file tools: " + p, role=role):
                    self.assertIsNone(run("Read", {"file_path": p}, role))
                    self.assertIsNone(run("view_image", {"path": p}, role, ["codex"]))
                    self.assertIn(run("read", {"path": p}, role, ["pi"]), free_pi)
                    self.assertIsNone(agy("view_file", {"AbsolutePath": p}, role))
            for p in keys:
                for c in ("cat %s", "sed -n 1p %s", "cp %s /tmp/x"):
                    with self.subTest(c % p, role=role):
                        self.assertEqual(run("Bash", {"command": c % p}, role), "deny")
                        self.assertEqual(run("Bash", {"command": c % p}, role, ["codex"]), "deny")
                with self.subTest("file tools: " + p, role=role):
                    self.assertEqual(run("Read", {"file_path": p}, role), "deny")
                    self.assertEqual(run("read", {"path": p}, role, ["pi"]), "deny")
                    self.assertEqual(run("apply_patch", {"command": patch % p}, role, ["codex"]), "deny")
                    self.assertEqual(agy("view_file", {"AbsolutePath": p}, role), "deny")
            self.assertEqual(run("Bash", {"command": "rg Host ~/.ssh"}, role), "deny")
            search_stop = [("Grep", {"pattern": "KEY", "path": "~/.ssh"}, REPO), ("Grep", {"pattern": "KEY", "path": ssh}, REPO), ("Grep", {"pattern": "KEY", "path": "~/.ssh/work"}, REPO),
                    ("Grep", {"pattern": "KEY", "path": "~/.ssh/sub"}, REPO), ("Grep", {"pattern": "KEY", "path": "~", "glob": ".ssh/**"}, REPO), ("Grep", {"pattern": "KEY", "glob": ".env*"}, REPO),
                    ("Grep", {"pattern": "KEY"}, ssh), ("Glob", {"pattern": "*", "path": "~/.ssh"}, REPO), ("Glob", {"pattern": "~/.ssh/*"}, REPO), ("Glob", {"pattern": ssh + "/id_*"}, REPO),
                    ("Glob", {"pattern": ".ssh/**", "path": "~"}, REPO), ("Glob", {"pattern": "**/*"}, ssh)]
            search_free = [("Grep", {"pattern": "Host", "path": "~/.ssh/config"}, REPO), ("Grep", {"pattern": "x", "path": "~/.ssh/known_hosts"}, REPO), ("Grep", {"pattern": "KEY", "path": "src"}, REPO),
                    ("Grep", {"pattern": "KEY", "glob": "*.py"}, REPO), ("Grep", {"pattern": "KEY", "path": "~"}, REPO), ("Glob", {"pattern": "~/.ssh/config"}, REPO),
                    ("Glob", {"pattern": "known_hosts", "path": "~/.ssh"}, REPO), ("Glob", {"pattern": "**/*.py"}, REPO), ("Glob", {"pattern": "**/*", "path": "~"}, REPO)]
            for want, calls in (("deny", search_stop), (None, search_free)):  # Grep and Glob of Claude Code, as rg in the shell
                for tool, data, where in calls:
                    with self.subTest(tool, data=data, cwd=where, role=role):
                        self.assertEqual(run(tool, data, role, cwd=where), want)
            for p in ("src/a.py", ".env.example", ".env", "~/.aws/credentials"):  # the Read tool of Claude Code: only secrets
                with self.subTest("Read " + p, role=role):
                    self.assertEqual(run("Read", {"file_path": p}, role), "deny" if p in (".env", "~/.aws/credentials") else None)  # a recursive search stays refused (ADR-38)
        for p in keys:  # the edit tools of Claude Code, for each role, before the rules of the role (ADR-46)
            for role in (None, "worker"):
                for tool, data in (("Edit", {"file_path": p}), ("Write", {"file_path": p}), ("MultiEdit", {"file_path": p}), ("NotebookEdit", {"notebook_path": p})):
                    with self.subTest(tool + " " + p, role=role):
                        self.assertEqual(run(tool, data, role), "deny")
                with self.subTest("sub-agent Write " + p):
                    self.assertEqual(run("Write", {"file_path": p}, agent_id="a1", agent_type="general-purpose"), "deny")
        for p in free[:2]:  # a worker can edit them, the lead cannot (lead rule)
            with self.subTest("edit " + p):
                self.assertIsNone(run("Bash", {"command": "sed -i '' s/a/b/ %s" % p}, "worker"))
                self.assertIsNone(run("Edit", {"file_path": p}, "worker"))
                self.assertIsNone(run("Write", {"file_path": p}, "worker"))
                self.assertIsNone(run("apply_patch", {"command": patch % p}, "worker", ["codex"]))
                self.assertIn(run("edit", {"path": p}, "worker", ["pi"]), free_pi)
                self.assertIsNone(agy("write_to_file", {"TargetFile": p}, "worker"))
                self.assertEqual(run("Edit", {"file_path": p}), "deny")
                self.assertEqual(run("edit", {"path": p}, None, ["pi"]), "deny")
                self.assertEqual(run("Bash", {"command": "sed -i '' s/a/b/ %s" % p}), "deny")
        # A link with a free name to a key stays secret: the real path counts.
        os.unlink(ssh + "/config")
        os.symlink("id_ed25519", ssh + "/config")
        for role in (None, "worker"):
            with self.subTest("link config -> key", role=role):
                self.assertEqual(run("Bash", {"command": "cat ~/.ssh/config"}, role), "deny")
                self.assertEqual(run("Read", {"file_path": "~/.ssh/config"}, role), "deny")
                self.assertEqual(run("read", {"path": "~/.ssh/config"}, role, ["pi"]), "deny")
                self.assertEqual(run("view_image", {"path": "~/.ssh/config"}, role, ["codex"]), "deny")

    def test_searches(self):
        os.makedirs(HOME + "/.ssh/sub", exist_ok=True)
        with open(REPO + "/.env", "w") as f:
            f.write("KEY=false\n")
        self.addCleanup(os.unlink, REPO + "/.env")
        free = ["rg KEY", "rg KEY .", "rg --hidden KEY .", "rg -uuu KEY", "grep -rn KEY .", "grep -rn KEY", "grep -r KEY *", "grep -r KEY src", "grep -r --include='*.py' KEY .", "grep -rn --include='*' KEY .", "rg -g '!.env' KEY", "rg KEY -g '**/*'", "rg -g '*.{ts,tsx}' KEY",
                "grep -r --exclude=.env KEY .", "grep -r KEY . --exclude .env", "rg '\\.env' .", "rg .env", "rg -e .env .", "rg --sort path .env", "rg KEY ~/code", "grep -r KEY ~", "cd ~ && rg KEY", "rg -g .env.example KEY", "rg --files -g .env", "cat src/a.py | rg KEY",
                "cd ~/.ssh; ls | rg KEY", "cd ~/.ssh; ls | grep KEY", "cd ~/.ssh; ls | (rg KEY)", "cd ~/.ssh; ls | while read f; do echo $f | rg KEY; done", "(cd ~/.ssh); rg KEY", "cd ~/.ssh; rg KEY <<'E'\nKEY\nE"]
        stop = ["cat .env", "cat .e*", "grep KEY .env", "rg KEY .env", "rg -e KEY .env", "rg -A 3 KEY .env", "grep -f .env a", "grep -r KEY ~/.ssh", "rg KEY ~/.ssh/sub", "cd ~/.ssh && rg KEY", "cd ~/.ssh/sub && rg -e KEY", "cd ~/.ssh && grep -r KEY", "cd ~/.ssh && grep -d recurse KEY", "cd ~/.ssh && ls | head && rg KEY", "ls | wc; cd ~/.ssh; rg KEY",
                "rg -g '.env' KEY", "rg -g.env KEY", "rg --glob='.e*' KEY", "rg KEY --glob '**/.env*'", "rg --iglob .ENV KEY", "rg -g '*.{env,ts}' KEY", "rg -g '*.py' -g '*.env' KEY", "grep -r --include='.e*' KEY .", "grep -r --include .env.local KEY ."]
        for role in (None, "worker"):
            for tool, args, none in (("Bash", [], None), ("Bash", ["codex"], None), ("bash", ["pi"], "allow")):
                for want, commands in ((none, free), ("deny", stop)):
                    for c in commands:
                        with self.subTest(c, role=role, args=args):
                            self.assertEqual(run(tool, {"command": c}, role, args), want)
                for c in ("rg KEY", "grep -r KEY"):
                    with self.subTest(c + " in ~/.ssh/sub", role=role, args=args):
                        self.assertEqual(run(tool, {"command": c}, role, args, cwd=HOME + "/.ssh/sub"), "deny")

    def test_glob_for_a_secret_folder(self):
        link = BASE + "/link"  # a home folder behind a symbolic link
        os.symlink(HOME, link)
        self.addCleanup(os.unlink, link)
        os.makedirs(HOME + "/.config", exist_ok=True)
        aimed = [".ssh/**", "**/.ssh/**", ".ssh/id_*", ".s*/**", ".SSH/**", "{.ssh,src}/**", ".aws/*", ".config/gcloud/**", ".config/gh/*", "Library/Keychains/**", ".docker/config.json", ".netrc", "**/.npmrc"]
        usual = ["*", "**", "**/*", "*.py", "*.{ts,tsx}", "src/**", "**/*.json", "!.ssh/**", "code/**"]
        project = usual + [".github/**", ".config/**", ".docker/**", ".npmrc", ".claude/**"]
        cases = [("deny", g, s) for g in aimed for s in ("~", "/", BASE, link, os.path.realpath(HOME))] + [("deny", g, "~/.config") for g in ("gcloud/**", "gh/*")]
        cases += [(None, g, s) for g in usual for s in ("~", "/")] + [(None, g, REPO) for g in project] + [(None, g, "~") for g in (".config/**", ".docker/*", "config.json", "id_*")]
        for role in (None, "worker"):
            for args in ([], ["codex"], ["pi"]):
                def check(want, glob, text, tool="bash" if args == ["pi"] else "Bash", data=None, **more):
                    with self.subTest(text, glob=glob, role=role, args=args, more=more):
                        self.assertEqual(run(tool, data or {"command": text}, role, args, **more), want or ("allow" if args == ["pi"] else None))
                for want, glob, start in cases:
                    check(want, glob, "rg --hidden -g '%s' KEY %s" % (glob, start))
                    if start == "~":
                        check(want, glob, "cd ~ && rg KEY --glob='%s'" % glob)
                    if args == ["pi"]:
                        check(want, glob, "grep in " + start, "grep", {"pattern": "KEY", "path": start, "glob": glob})
                check("deny", ".ssh/**", "rg --iglob '.ssh/**' KEY ~")
                check("deny", ".netrc", "grep -r --include=.netrc KEY ~")
                check(None, ".npmrc", "grep -r --include=.npmrc KEY .")
                check(None, ".npmrc", "cat a | grep --include=.npmrc KEY")
                with self.subTest("HOME is a link", role=role, args=args):
                    event = {"tool_name": "bash" if args == ["pi"] else "Bash", "tool_input": {"command": "rg -g '.ssh/**' KEY"}, "cwd": os.path.realpath(HOME)}
                    self.assertEqual(send(json.dumps(event).encode(), role, args, HOME=link), "deny")

    def test_lead_harmless_forms(self):
        self.shell(None, ["rm --help", "cp --version", "mkdir --help 2>&1 | head", "git rm --help", "git stash --help", "git clean -n", "git clean -nd", "git clean -fdn", "git clean --dry-run", "git apply --check a.patch", "git apply --stat a.patch", "git apply --numstat a.patch", "git apply --summary -p1 a.patch"])
        self.shell("deny", ["rm src/a.py --help", "rm --help src/a.py", "cp a src/a.py --version", "echo x > --help", "git rm src/a.py --help", "git clean -fd", "git clean -fd -en", "git clean -f -- -n", "git apply a.patch", "git apply --stat --apply a.patch", "git apply -- --check", "git merge --abort", "git rebase --abort"])


REMOTE = """hc run --bg --on idspark --name w --cwd code/x sh -c 'env AGENT_ROLE=worker PATH="$HOME/.local/bin:$PATH" claude --model sonnet --permission-mode auto "You are a worker. Do x. Report with hc send mac/t59 when done or stuck."'"""


class Ponytail(unittest.TestCase):
    """ADR-48: no question for the workers of a ponytail command that the owner typed in the session."""
    COMMANDS = ["ponytail"] + ["ponytail-" + n for n in ("audit", "debt", "gain", "help", "review", "task-to-pr")]

    def typed(self, command, prefix="ponytail:", **changes):
        name = prefix + command
        content = "<command-message>%s</command-message>\n<command-name>/%s</command-name>\n<command-args>x</command-args>" % (name, name)
        return json.dumps(dict({"type": "user", "origin": {"kind": "human"}, "isSidechain": False, "message": {"role": "user", "content": content}}, **changes))

    def transcript(self, *lines):
        handle, path = tempfile.mkstemp(dir=BASE)
        with os.fdopen(handle, "wb") as f:
            f.write(b"".join((line if isinstance(line, bytes) else line.encode()) + b"\n" for line in lines))
        return path

    def start(self, mark="PONYTAIL_RUN=true", before=""):
        return "hc run --bg --name w %senv AGENT_ROLE=worker %s claude --model opus --permission-mode auto 'You are a worker. x'" % (before, mark)

    def both(self, want, path):
        """The two forms of the mark, and a start without hc."""
        for command in (self.start(), self.start().split("w ", 1)[1]):
            self.assertEqual(run("Bash", {"command": command}, transcript_path=path), want, command)
        for tool in ("Agent", "Task"):
            self.assertEqual(run(tool, {"subagent_type": "general-purpose", "description": "ponytail: x"}, transcript_path=path), want, tool)

    def test_each_command(self):
        for command in self.COMMANDS:
            for prefix in ("ponytail:", ""):
                with self.subTest(command=command, prefix=prefix):
                    self.both(None, self.transcript('{"type":"mode"}', self.typed(command, prefix), '{"type":"assistant"}'))

    def test_a_mark_without_a_typed_command_asks(self):
        for lines in ([], [self.typed("ponytail-new")], [self.typed("ponytail", "other:")], [self.typed("review", "")]):
            with self.subTest(lines):
                self.both("ask", self.transcript(*lines))

    def test_no_mark_or_a_different_mark_asks(self):
        path = self.transcript(self.typed("ponytail-review"))
        for mark in ("", "PONYTAIL_RUN=", "PONYTAIL_RUN=false", "PONYTAIL_RUN=none", "PONYTAIL_RUN=True", "PONYTAIL_RUN=1", "PONYTAIL_RUN=true1", "PONYTAIL_RUN=ponytail-review", "XPONYTAIL_RUN=true"):
            with self.subTest(mark):
                self.assertEqual(run("Bash", {"command": self.start(mark)}, transcript_path=path), "ask")
        for data in ({}, {"description": ""}, {"description": "ponytail"}, {"description": "ponytail-review: x"}, {"description": "Do ponytail: x"}, {"description": 5}):
            self.assertEqual(run("Agent", data, transcript_path=path), "ask", data)
        self.assertEqual(run("Workflow", {"description": "ponytail: x"}, transcript_path=path), "ask")

    def test_only_a_line_of_the_owner_counts(self):
        text = json.loads(self.typed("ponytail-review"))["message"]["content"]
        for changes in ({"message": {"content": [{"type": "tool_result", "content": text}]}}, {"message": {"content": [{"type": "text", "text": text}]}},
                        {"type": "assistant"}, {"origin": None}, {"origin": {"kind": "task-notification"}}, {"message": None},
                        {"message": {"content": "What is this? " + text}},
                        {"message": {"content": "<command-name>/other</command-name>\n<command-args>" + text + "</command-args>"}}):
            with self.subTest(changes):
                self.both("ask", self.transcript(self.typed("ponytail-review", **changes)))

    def test_a_missing_or_damaged_transcript(self):
        line = self.typed("ponytail-review")
        for path in (None, 5, BASE + "/missing", BASE, self.transcript(line[:-9]), self.transcript(b"\xff" + line.encode()), self.transcript("[%s]" % line)):
            with self.subTest(path):
                self.both("ask", path)
                self.assertEqual(run("Bash", {"command": self.start() + " && rm src/a.py"}, transcript_path=path), "deny")
        self.assertEqual(run("Bash", {"command": self.start()}), "ask")
        self.both(None, self.transcript(line[:-9], b"\xff" + line.encode(), "", "x</command-name>", line))

    def test_what_stays(self):
        path = self.transcript(self.typed("ponytail-review"))
        good, sudo = self.start(), "su" + "do"
        for want, commands in (
                (None, [good + " && " + good, good + "; ls", good.replace("worker. x", "worker. Explain --cloud and --environment=e")]),
                ("ask", [good + "; " + self.start(""), self.start("") + "; " + good, "PONYTAIL_RUN=true; " + self.start(""),
                         self.start(before="--on idspark "), self.start(before="--on=idspark "), sudo + " ls; " + good, good + "; " + sudo + " ls",
                         "PONYTAIL_RUN=true codex exec x"] + [good.replace("--model", o + " --model") for o in ("--cloud", "--cloud=x", "--environment e", "--environment=e")]),
                ("deny", [good + " && rm src/a.py", good + "; gh pr merge 1", good + "; claude -p x", good.replace("AGENT_ROLE=worker", ""), good.replace("--model opus", "")])):
            for command in commands:
                with self.subTest(command):
                    self.assertEqual(run("Bash", {"command": command}, transcript_path=path), want)
        for tool in ("Agent", "Task"):
            for isolation, want in (("remote", "ask"), ("worktree", None)):
                with self.subTest(tool=tool, isolation=isolation):
                    self.assertEqual(run(tool, {"description": "ponytail: x", "isolation": isolation}, transcript_path=path), want)
        for worker in WORKERS:
            self.assertEqual(run("Bash", {"command": good}, transcript_path=path, **worker), "deny")
            self.assertEqual(run("Agent", {"description": "ponytail: x"}, transcript_path=path, **worker), "deny")

    def test_pi_and_antigravity_ask(self):
        path = self.transcript(self.typed("ponytail-review"))
        self.assertEqual(run("bash", {"command": self.start()}, args=["pi"], transcript_path=path), "ask")
        for call in ({"name": "run_command", "args": {"CommandLine": self.start()}}, {"name": "invoke_subagent", "args": {"Role": "ponytail: x", "description": "ponytail: x"}}):
            event = {"toolCall": call, "cwd": REPO, "transcript_path": path, "transcriptPath": path}
            r = subprocess.run([sys.executable, GUARD, "agy"], input=json.dumps(event).encode(), stdout=subprocess.PIPE, check=True, env=dict({k: v for k, v in os.environ.items() if k != "AGENT_ROLE"}, HOME=HOME))
            self.assertEqual(json.loads(r.stdout)["decision"], "force_ask")


class Machines(unittest.TestCase):
    """ADR-43: a worker on a different Herdr machine. The guard reads only the saved result of the machine check."""
    def setUp(self):
        self.top = tempfile.mkdtemp(dir=BASE)
        os.makedirs(self.top + "/hooks")
        os.makedirs(self.top + "/claude-code-setup")
        shutil.copy(GUARD, self.top + "/hooks/")
        self.saved = self.top + "/claude-code-setup/machines.json"
        os.makedirs(self.top + "/bin")
        with open(self.top + "/bin/hc", "w") as f:
            f.write("#!/bin/sh\ntouch '%s/hc-was-called'\n" % self.top)
        os.chmod(self.top + "/bin/hc", 0o755)

    def save(self, value):
        with open(self.saved, "w") as f:
            f.write(value if isinstance(value, str) else json.dumps(value))

    def ask(self, command, role=None, args=(), tool="Bash"):
        env = {k: v for k, v in os.environ.items() if k != "AGENT_ROLE"}
        env.update({"HOME": HOME, "PATH": self.top + "/bin:" + os.environ["PATH"]}, **({"AGENT_ROLE": role} if role else {}))
        event = {"tool_name": tool, "tool_input": {"command": command}, "cwd": REPO}
        r = subprocess.run([sys.executable, self.top + "/hooks/guard.py", *args], input=json.dumps(event).encode(), stdout=subprocess.PIPE, env=env, check=True)
        self.assertFalse(os.path.exists(self.top + "/hc-was-called"))
        return json.loads(r.stdout)["hookSpecificOutput"] if r.stdout else {}

    def test_the_question_names_the_machine(self):
        for command in (REMOTE, "hc run --on=idspark --bg --name w env AGENT_ROLE=worker claude --model sonnet x", "hc run --bg --name w --on idspark env AGENT_ROLE=worker PATH=/home/me/.local/bin:/usr/bin claude --model sonnet x"):
            with self.subTest(command):
                answer = self.ask(command)
                self.assertEqual((answer["permissionDecision"], answer["permissionDecisionReason"]), ("ask", "Start sub-agent w on idspark | claude | model sonnet"))
        answer = self.ask("hc run --bg --name w env AGENT_ROLE=worker claude --model sonnet x")
        self.assertEqual(answer["permissionDecisionReason"], "Start sub-agent w | claude | model sonnet")
        self.assertEqual(self.ask("hc run --on idspark claude x")["permissionDecision"], "deny")  # no role
        self.assertEqual(self.ask(REMOTE, "worker")["permissionDecision"], "deny")

    def test_the_command_in_agents_md(self):
        with open(os.path.join(os.path.dirname(GUARD), "..", "AGENTS.md"), encoding="utf-8") as f:
            command = re.search(r"(?m)^hc run --bg --on .*$", f.read())[0]
        command = command.replace("<machine>", "idspark").replace("<short-name>", "w").replace("<repo on that machine>", "code/x").replace("<model>", "sonnet")
        self.assertEqual(self.ask(command)["permissionDecisionReason"], "Start sub-agent w on idspark | claude | model sonnet")

    def test_one_note_a_day_for_each_machine(self):
        self.save({"next": 5, "machines": {"idspark": "no setup", "vps": "version 1.3"}, "told": {"vps": "2020-01-01"}})
        answer = self.ask(REMOTE)
        self.assertEqual(answer["permissionDecision"], "ask")
        self.assertEqual(answer["permissionDecisionReason"], "Start sub-agent w on idspark | claude | model sonnet")  # no other text in the question
        self.assertEqual(answer["additionalContext"], "Tell the owner once: at the last check, the setup was missing or old on idspark (no setup). Install it there: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh")
        self.assertNotIn("additionalContext", self.ask(REMOTE))
        self.assertIn("vps (version 1.3)", self.ask(REMOTE.replace("idspark", "vps"))["additionalContext"])  # its own day
        today = time.strftime("%Y-%m-%d")
        with open(self.saved) as f:
            self.assertEqual(json.load(f), {"next": 5, "machines": {"idspark": "no setup", "vps": "version 1.3"}, "told": {"vps": today, "idspark": today}})
        for args, tool in ((["codex"], "Bash"), (["pi"], "bash")):
            self.save({"machines": {"idspark": "no setup"}})
            answer = self.ask(REMOTE.replace("claude", "codex"), None, args, tool)
            self.assertIn("idspark (no setup)", answer["additionalContext"])
            self.assertEqual(answer.get("permissionDecision"), None if args == ["codex"] else "ask")  # in Codex, the command rule asks

    def test_a_bad_entry_does_not_hide_a_different_machine(self):
        for name, bad in (("vps", 5), ("vps", None), ("vps", ["no setup"]), ("vps", "$(x)"), ("bad name;", "no setup"), ("x" * 65, "no setup")):
            with self.subTest(name=name, bad=bad):
                self.save({"machines": {name: bad, "idspark": "no setup"}})
                note = self.ask(REMOTE.replace("idspark", "'%s'" % name) + "; " + REMOTE)["additionalContext"]
                self.assertIn("missing or old on idspark (no setup). Install", note)

    def test_no_note(self):
        self.save({"machines": {"idspark": "no setup"}})
        for command in ("ls", "hc run --on idspark ls", "hc run --on other env AGENT_ROLE=worker claude --model m x", "env AGENT_ROLE=worker claude --model m x", "hc run --on idspark claude x"):
            with self.subTest(command):
                self.assertNotIn("additionalContext", self.ask(command))
        self.assertNotIn("additionalContext", self.ask(REMOTE, "worker"))
        with open(self.saved) as f:
            self.assertNotIn("told", json.load(f))
        for bad in ("", "x", "[]", "{}", {"machines": []}, {"machines": {"idspark": 5}}, {"machines": {"idspark": "$(x)"}}):
            with self.subTest(bad):
                self.save(bad)
                answer = self.ask(REMOTE)
                self.assertEqual(answer["permissionDecision"], "ask")
                self.assertNotIn("additionalContext", answer)

    @unittest.skipIf(os.getuid() == 0, "root ignores folder permissions")
    def test_no_note_if_the_date_cannot_be_saved(self):
        self.save({"machines": {"idspark": "no setup"}})
        os.chmod(self.top + "/claude-code-setup", 0o555)
        self.addCleanup(os.chmod, self.top + "/claude-code-setup", 0o755)
        answer = self.ask(REMOTE)
        self.assertEqual(answer["permissionDecision"], "ask")
        self.assertNotIn("additionalContext", answer)


if __name__ == "__main__":
    unittest.main()
