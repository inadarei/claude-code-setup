"""Tests for hooks/guard.py. Each test runs the hook as Claude Code does."""
import json, os, subprocess, sys, tempfile, unittest

GUARD = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "hooks", "guard.py")
BASE = tempfile.mkdtemp(prefix=".guard-test-", dir=os.path.dirname(os.path.abspath(__file__)))  # not in /tmp: temporary files are free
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
    env = dict({k: v for k, v in os.environ.items() if k != "AGENT_ROLE"}, HOME=HOME)
    if role:
        env["AGENT_ROLE"] = role
    event = dict({"tool_name": tool, "tool_input": data, "cwd": REPO}, **extra)
    r = subprocess.run([sys.executable, GUARD, *args], input=json.dumps(event).encode(), stdout=subprocess.PIPE, env=env, check=True)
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


if __name__ == "__main__":
    unittest.main()
