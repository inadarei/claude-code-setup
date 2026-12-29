#!/usr/bin/env python3
"""PreToolUse hook for Claude Code, and for Codex with the argument "codex". It is a guard against drift, not a security boundary.

Lead (each usual session): cannot change code or merge. Asks the owner before an agent starts, but not for a ponytail command that the owner typed (ADR-48).
Worker (AGENT_ROLE=worker, or a built-in sub-agent): cannot push to main, merge, or start agents.
Both: the hook asks the owner before sudo or brew runs (ADR-33). A worker gets no other question.
Codex: the secret files, and the limits of a worker (ADR-35). For the other limits of a Codex lead, the sandbox and the command rules ask.
Pi (argument "pi"): the same limits as Claude Code, and the secret files in its file tools. Each call gets an answer (ADR-34).
Claude Code: secret files only in shell commands (ADR-37). Its permission rules protect them in the file tools.
Antigravity (argument "agy"): the same limits as Claude Code, and the secret files in its file tools. A sub-agent is a worker (ADR-44).
"""
import fnmatch, glob, json, os, re, shlex, shutil, subprocess, sys, time


def join(words):
    """shlex.join, which Python 3.6 and 3.7 do not have."""
    return " ".join(shlex.quote(word) for word in words)


CODEX, PI, AGY = sys.argv[1:] == ["codex"], sys.argv[1:] == ["pi"], sys.argv[1:] == ["agy"]
ASK_FIRST = {"sudo", "brew"}
SUDO_VALUES = {"-u", "-g", "-p", "-h", "-C", "-D", "-R", "-T", "-U", "-r", "-t", "--user", "--group"}
STARTERS = {"arch", "caffeinate", "setsid", "stdbuf", "watch"}  # only for ASK_FIRST
AGENTS = {"claude", "codex", "agy", "gemini", "grok", "pi"}
NOT_A_START = {"--version", "-v", "-h", "mcp", "plugin", "features", "config", "doctor", "update", "models", "agents"}
PI_NOT_A_START = {"--version", "-v", "-h", "--list-models", "install", "remove", "uninstall", "update", "list", "config", "mcp"}
READ_ONLY_AGENTS = {"Explore", "Plan", "web-fetch", "claude-code-guide"}
PONYTAIL = re.compile(r"(<command-message>[^<]*</command-message>\s*)?<command-name>/(ponytail:)?ponytail(-(audit|debt|gain|help|review|task-to-pr))?</command-name>")
CONFIGS = [os.path.realpath(os.path.expanduser(p)) for p in ["~/.claude", "~/.codex", "~/.pi", "~/.gemini"] + [os.environ.get(v) for v in ("CLAUDE_CONFIG_DIR", "CODEX_HOME", "PI_CODING_AGENT_DIR")] if p]
FREE = [os.path.realpath(os.path.expanduser(p)) for p in ("/tmp", "/dev", os.environ.get("TMPDIR") or "/tmp", "~/.claude/projects", "~/.claude/plans")]
WRITERS = {"rm", "rmdir", "mv", "cp", "tee", "touch", "mkdir", "ln", "chmod", "chown", "truncate", "dd", "install", "patch", "unlink"}
GIT_WRITERS = {"apply", "am", "restore", "clean", "rm", "mv", "merge", "rebase", "cherry-pick", "revert"}
WRAPPERS = {"env", "command", "nohup", "time", "timeout", "gtimeout", "nice", "exec", "sudo", "xargs", "builtin", "if", "then", "elif", "else", "while", "until", "do", "!", "{"}
SANDBOX_VALUES = {"-c", "--config", "--enable", "--disable", "-P", "--permission-profile", "-p", "--profile", "--allow-unix-socket"}
SANDBOX_FLAGS = {"--log-denials", "--include-managed-config"}
HC_VALUES = {"--name", "--cwd", "--on", "--label", "--parent", "--timeout"}
CODE_WRITES = re.compile(r"""open\([^)]*,\s*(mode=)?['"][rbt]*[wax+]|write_text|write_bytes|writeFile|appendFile|unlink|rmtree|os\.(remove|rename|replace)|shutil\.(move|copy)|File\.write""")
# For the file tools, Claude Code gets the same list from installer.sh, and a test compares the two.
SECRETS = ["~/%s/**" % p for p in (".gnupg", ".aws", ".azure", ".config/gcloud", ".config/gh", ".kube", "Library/Keychains")]
SECRETS += ["~/" + p for p in (".netrc", ".npmrc", ".pypirc", ".git-credentials", ".docker/config.json")]
SECRETS += ["//**/" + p for p in (".env", ".env.local", ".env.production")]
SECRET_NAMES = [s[5:] for s in SECRETS if s.startswith("//**/")]
SECRET_PATHS = [os.path.expanduser(s[:-3] if s.endswith("/**") else s) for s in ["~/.ssh"] + SECRETS if s.startswith("~/")]  # ~/.ssh: only the guard, no deny rule (ADR-46)
NOT_SECRET = [os.path.join(d, n) for n in ("config", "known_hosts") for d in {os.path.expanduser("~/.ssh"), os.path.realpath(os.path.expanduser("~/.ssh"))}]  # exactly, with the letter case (ADR-46)
SECRET_REFUSED = "deny", "An agent cannot read or change this secret file. Ask the owner"
READERS = {"<", "cat", "head", "tail", "less", "more", "bat", "tac", "nl", "od", "xxd", "hexdump", "strings", "base64", "cut", "sort", "uniq", "paste", "diff", "cmp", "dd"}
PATTERN_READERS = {"sed", "awk", "jq", "perl"}  # the first argument is not a file
SEARCHES = {"grep", "egrep", "fgrep", "rg"}
SEARCH_VALUES = {"--" + n for n in ("glob iglob include exclude exclude-dir exclude-from regexp file type type-not max-count after-context before-context context max-depth replace "
                                    "threads encoding color colors sort sortr engine max-filesize max-columns ignore-file").split()}
COPIERS = {"cp", "mv", "ln", "scp", "rsync", "install"}  # the last argument is not read
SPECIAL = "();<>|&\n$`'\"\\# "
MASK = {ord(c): 0xE000 + ord(c) for c in SPECIAL}  # quoted characters have no function in the shell
UNMASK = {v: k for k, v in MASK.items()}
HEREDOC = "\uE0FF"  # first character of a word that is the text of a heredoc
OPERATOR = re.compile(r"[<>]\(|&>>?|<<<|<<|<>|[<>]&|>>|>\||[<>]|&&|\|\||\|&|[|&()]|;+")
GROUPS = {"{": "}", "if": "fi", "while": "done", "until": "done", "for": "done", "case": "esac"}
TRANSFERS = {"curl", "wget", "tar", "unzip", "rsync", "scp", "awk", "gawk"}
RSYNC_VALUES = {"--" + n for n in ("exclude include filter exclude-from include-from files-from rsh rsync-path backup-dir suffix chmod chown temp-dir partial-dir compare-dest copy-dest "
                                   "link-dest log-file out-format bwlimit timeout port max-size min-size max-delete password-file info debug").split()}
MACHINES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "claude-code-setup", "machines.json")  # from update_check.py (ADR-43)
INSTALL = "curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh"
DELEGATE = "Give the work to a worker. If one is running, send it with `hc send <name>`. If not, start one."


def is_free(path, cwd, write=False, session=None):
    """True for documentation, temporary files, and Claude's own notes. write: create or edit, not delete or move. session: the folder of the session."""
    if "$" in path:
        return False
    given, path = path, os.path.realpath(os.path.join(cwd, os.path.expanduser(path)))
    if any((path + "/").startswith(f + "/") for f in FREE):
        return True
    root = os.path.dirname(path)
    while root != "/" and not os.path.exists(root + "/.git"):
        root = os.path.dirname(root)
    session = os.path.realpath(session or cwd)
    near = any(os.path.commonpath([session, c]) in (session, c) for c in CONFIGS)
    inside = root != "/" or not near and os.path.commonpath([path, session]) == session != path
    if write and inside and path.endswith(".md") and not {"agents.md", "claude.md"} & {os.path.basename(p).lower() for p in (given, path)}:
        return True
    if root == "/":
        root = session
    return path == root + "/README.md" or (path + "/").startswith((root + "/docs/", root + "/tmp/"))


def sandboxed(args):
    """Return the command inside `codex sandbox <args>`, or nothing if it is not certain."""
    while args and args[0].startswith("-"):
        if args[0] == "--":
            return args[1:]
        if args[0] not in SANDBOX_VALUES | SANDBOX_FLAGS and args[0].split("=")[0] not in {v for v in SANDBOX_VALUES if v[:2] == "--"}:
            return []
        args = args[2 if args[0] in SANDBOX_VALUES else 1:]
    return [] if args[:1] in (["uninstall"], ["help"]) else args


def split(command):
    """Return the simple commands as (name, arguments, assignments). A redirect is the command ">".

    The names "(" and ")" are the start and the end of a part that has its own folder (ADR-37).
    """
    result, current, variables = [], [], dict(os.environ)

    def quoted(m):
        t = m[0]
        if t[0] == "#":
            return ""
        if t[0] == "\\":
            return " " if t[1] == "\n" else t[1].translate(MASK)
        if t[0] == "'":
            return "'" + t[1:-1].translate(MASK) + "'"
        t = re.sub(r'\\([$`"\\])', lambda e: e[1].translate(MASK), t[1:-1])
        for a, b in re.findall(r"\$\(([^()]*)\)|`([^`]*)`", t):
            result.extend(subshell(a or b))
        return '"' + "$".join(p.translate(MASK) for p in t.split("$")) + '"'

    def subshell(text):
        return [("(", [], [])] + split(text) + [(")", [], [])]

    def enclose(start):
        result.insert(start, ("(", [], []))
        result.append((")", [], []))

    def finish(words):
        extra = []
        while words:
            if re.match(r"\w+=", words[0]):
                extra.append(words.pop(0))
            elif words[0] == "command" and words[1:2] in (["-v"], ["-V"]):
                return
            elif os.path.basename(words[0]) in WRAPPERS:
                values = {"-u", "-s", "-k", "-I"}
                if os.path.basename(words[0]) == "sudo" and not CODEX:
                    values = SUDO_VALUES
                    result.append(("sudo", words[1:], []))
                words = words[1:]
                while words and re.match(r"-|\d+[smhd]?$", words[0]):
                    words = words[2 if words[0] in values else 1:]
            else:
                break
        if not words:
            return
        name, args = os.path.basename(words[0]), words[1:]
        if name == "hc" and args[:1] == ["run"]:
            args = args[1:]
            while args and args[0].startswith("-"):
                n = 2 if args[0] in HC_VALUES else 1
                extra, args = extra + args[:n], args[n:]
            if args and not re.search(r"[ =]", args[0]) and args[0] not in AGENTS and not shutil.which(args[0]):
                result.append(("hc template", args, extra))
            elif args:
                result.extend((n, a, extra + e) for n, a, e in subshell(args[0] if len(args) == 1 else join(args)))
            return
        if name == "codex" and args[:1] == ["sandbox"] and sandboxed(args[1:]):
            return finish(sandboxed(args[1:]))
        result.append((name, args, extra))
        if name == "eval":
            result.extend(split(" ".join(a for a in args if a[:1] != HEREDOC)))
        elif name in {"sh", "bash", "zsh", "dash"}:
            for a in args:
                if " " in a:
                    result.extend(subshell(a.lstrip(HEREDOC)))

    def separate(op):
        """End the current command at the operator."""
        start = len(result)
        for w in current:
            if w in GROUPS:
                groups.append([GROUPS[w], len(result), len(result), False])
            elif w == groups[-1][0] and w != ")":
                groups.pop()
            elif w not in {"then", "do", "else", "elif", "!", "time"}:
                break
        finish(current)
        if any(g[3] for g in groups):
            for _, _, extra in result[start:]:
                extra.append("|")  # its input is a pipe
        if op == ")" and groups[-1][0] != ")":
            return  # the pattern of a case
        group = groups[-1]  # [its end, start of the list, start of this part of the pipe, is it in a pipe]
        if "(" in op:
            groups.append([")", len(result), len(result), False])
            result.append(("(", [], []))
            return
        pipe = op in {"|", "|&"}
        if pipe or group[3]:
            enclose(group[2])
        if op == "&":
            enclose(group[1])
        if op == ")":
            result.append((")", [], []))
            if len(groups) > 1:
                groups.pop()
            return
        if not pipe and op not in {"&&", "||"}:
            group[1] = len(result)
        group[2:] = len(result), pipe

    command = re.sub(r"(?ms)(?<!<)<<-?\s*(['\"]?)(\w+)\1([^\n]*)\n(.*?)^\s*\2[ \t]*$", lambda m: " '" + HEREDOC + m[4].translate(MASK) + "' " + m[3], command)
    command = re.sub(r"\$\(mktemp[^()]*\)", "/tmp/mktemp", command)
    command = re.sub(r"""(?s)\\.|'[^']*'|"(?:\\.|[^"\\])*"|(?<!\S)#[^\n]*""", quoted, command)
    command = re.sub(r"`([^`]*)`", r" ; ( \1 ) ; ", command)
    lexer = shlex.shlex(re.sub(r"[\n`]", " ; ", command), posix=True, punctuation_chars="();<>|&")
    lexer.whitespace_split, lexer.commenters = True, ""
    redirect, groups = None, [[")", len(result), len(result), False]]
    for t in list(lexer) + [";"]:
        if re.fullmatch(r"[();<>|&]+", t):
            for op in OPERATOR.findall(t):
                if re.search("[<>]", op) and "(" not in op:
                    redirect = op
                    if current and current[-1].isdigit():
                        current.pop()  # the 2 in 2>file
                else:
                    separate(op)
                    current, redirect = [], None
            continue
        t = re.sub(r"\$\{?(\w+)\}?", lambda m: variables.get(m[1], m[0]), t).translate(UNMASK)
        if redirect:
            if ">" in redirect and not redirect.endswith("&"):
                result.append((">", [t], []))
            elif redirect == "<":
                result.append(("<", [t], []))
            redirect = None
            continue
        if re.match(r"\w+=", t) and current in ([], ["export"]):
            name, variables[name] = t.split("=", 1)[0], t.split("=", 1)[1]
        current.append(t)
    return result


def runs(command):
    """Return the names in ASK_FIRST that the command really runs."""
    found = set()
    for name, args, _ in split(command):
        inner = []
        if name in ASK_FIRST:
            found.add(name)
        elif name in {"sh", "bash", "zsh", "dash"}:
            inner = [b for a, b in zip(args, args[1:]) if re.match(r"-\w*c$", a)][:1]
        elif name in STARTERS:
            while args and re.match(r"-|\d", args[0]):
                args = args[1:]
            inner = args[:1] if len(args) == 1 else [join(args)]
        elif name in {"find", "fd"}:
            starts = [i + 1 for i, a in enumerate(args) if a in {"-exec", "-execdir", "-ok", "-okdir", "-x", "-X", "--exec", "--exec-batch"}]
            inner = [join(args[i:args.index(";", i) if ";" in args[i:] else None]) for i in starts]
        if inner:
            found |= runs("\n".join(inner))
    return found


def user_allows():
    """Return the names in ASK_FIRST with an allow rule of the user. An answer "ask" would be stronger than this rule."""
    try:
        with open(os.path.expanduser("~/.claude/settings.json"), encoding="utf-8") as f:
            rules = json.load(f)["permissions"]["allow"]
        return {n for n in ASK_FIRST if "Bash(%s *)" % n in rules or "Bash(%s:*)" % n in rules}
    except Exception:  # no file, or no such rules
        return set()


def steps(command, cwd):
    """Yield (name, arguments, assignments, folder) for each simple command."""
    outer = []
    for name, args, extra in split(command):
        if name == "(":
            outer.append(cwd)
            continue
        if name == ")":
            cwd = outer.pop() if outer else cwd
            continue
        if name == "cd" and args and "$" not in args[0]:
            cwd = os.path.join(cwd, os.path.expanduser(args[0]))
        folder = cwd
        while name == "git" and args and args[0].startswith("-"):
            if args[0] == "-C":
                folder = os.path.join(folder, args[1])
            args = args[2 if args[0] in {"-C", "-c"} else 1:]
        yield name, args, extra, folder


def option(args, *names):
    for a, following in zip(args, args[1:] + [""]):
        if a in names:
            return following
        if a.split("=")[0] in names:
            return a.split("=", 1)[1]


def options(args, valued, long=()):
    """Return ({option: its values}, other arguments). valued and long: the options that have a value."""
    found, others, args = {}, [], list(args)
    while args:
        a = args.pop(0)
        if a == "--":
            return found, others + args
        if a.startswith("--"):
            name, equal, value = a.partition("=")
            found.setdefault(name, []).append((args or [""]).pop(0) if name in long and not equal else value)
        elif a.startswith("-") and a != "-":
            for i, c in enumerate(a[1:], 2):
                found.setdefault("-" + c, []).append((a[i:] or (args or [""]).pop(0)) if c in valued else "")
                if c in valued:
                    break
        elif a[:1] != HEREDOC:
            others.append(a)
    return found, others


def destinations(name, args):
    """Return the files or folders that a command in TRANSFERS writes. The list is empty if it only reads or prints."""
    def values(*names):
        return [v for n in names for v in given.get(n, [])]

    if name == "curl":
        given, _ = options(args, "AbCcDdEeFHKmoPQrTtUuwXxYyz", {"--output", "--output-dir"})
        files = [f for f in values("-o", "--output") if f != "-"] + ["."] * bool(values("-O", "--remote-name", "--remote-name-all"))
        return [os.path.join((values("--output-dir") or [""])[-1], f) for f in files]
    if name == "wget":
        given, urls = options(args, "aBeiloOPQtTUwADRIX", {"--output-document", "--directory-prefix", "--input-file"})
        if "--spider" in given or not urls + values("-i", "--input-file"):
            return []
        return [f for f in values("-O", "--output-document") or values("-P", "--directory-prefix") or ["."] if f != "-"]
    if name == "tar":
        valued = "bCfFgIKNsTVX"
        if args and args[0][:1] != "-":  # tar xf a.tar
            letters, args = args[0], args[1:]
            args = [w for c in letters for w in ["-" + c] + ([args.pop(0)] if c in valued and args else [])] + args
        given, _ = options(args, valued, {"--file", "--directory"})
        if {"-c", "-r", "-u", "--create", "--append", "--update"} & set(given):
            return [f for f in values("-f", "--file") if f != "-"]
        if {"-x", "--extract", "--get"} & set(given) and not {"-O", "--to-stdout"} & set(given):
            return [os.path.join("", *values("-C", "--directory")) or "."]
        return []
    if name == "unzip":
        given, files = options(args, "dP")
        return [] if not files or {"-l", "-t", "-p", "-c", "-v", "-z", "-Z", "-h"} & set(given) else values("-d") or ["."]
    if name in {"awk", "gawk"}:
        given, files = options(args, "FvfieEl", {"--file", "--include", "--source", "--assign", "--field-separator"})
        if not any("inplace" in v for v in values("-i", "--include")):
            return []
        return [f for f in files[0 if values("-f", "--file", "-e", "--source") else 1:] if not re.match(r"\w+=", f)]
    given, paths = options(args, "efBMT", RSYNC_VALUES) if name == "rsync" else options(args, "cDFiJloPSX")
    if len(paths) < 2 or name == "rsync" and {"-n", "--dry-run", "--list-only"} & set(given):
        return []
    return [p for p in paths[-1:] if not re.match("[^/]*:", p)]  # host:path is on a different computer


def plain(args):
    return [a for a in args if not a.startswith(("-", HEREDOC))]


def starts_agent(name, args):
    if name == "codex" and args[:1] == ["sandbox"]:  # a --help of the inner command does not count
        return args[1:] not in (["--help"], ["-h"])
    if name == "pi":
        return "--help" not in args and not PI_NOT_A_START & set(args[:1])
    return name == "hc template" or (name in AGENTS and "--help" not in args and not NOT_A_START & set(args[:1]) and args[:2] != ["execpolicy", "check"])


def merges_pr(name, args):
    return name == "gh" and ("pr merge" in " ".join(plain(args)[:3]) or (args[:1] == ["api"] and re.search(r"pulls/[^/ ]+/merge|mergePullRequest", " ".join(args))))


def changes_code(name, args, cwd, session):
    paths, line = plain(args), " ".join(args)
    if name == ">":
        paths = args
    elif args[name == "git":] in (["--help"], ["--version"]):  # only alone: on macOS, `rm file --help` can delete file
        return False
    elif name in TRANSFERS:
        paths = [os.path.dirname(p) if "$" in os.path.basename(p) else p for p in destinations(name, args)]  # curl -o $p.md in a loop
        if not paths:
            return False
    elif name == "git":
        verb, rest = (args or [""])[0], args[1:]
        if verb == "reset":
            return "--hard" in rest
        if verb == "stash":
            return rest[:1] not in (["list"], ["show"])
        if verb == "checkout":
            paths = [a for a in rest if not a.startswith("-") and os.path.exists(os.path.join(cwd, a))]
            return "--" in rest and not paths or not all(is_free(p, cwd, session=session) for p in paths)
        if verb not in GIT_WRITERS:
            return False
        given = set(options(rest, "e" if verb == "clean" else "pC")[0])
        if verb == "clean" and given & {"-n", "--dry-run"} or verb == "apply" and given & {"--check", "--stat", "--numstat", "--summary"} and "--apply" not in given:
            return False
        paths = paths[1:]
    elif name in {"cp", "ln", "install"}:
        paths = paths[-1:]
    elif name in {"chmod", "chown"}:
        paths = paths[1:]
    elif name in {"sed", "perl"} and any(re.match(r"-[a-zA-Z]*i|--in-place", a) for a in args):
        paths = [p for p in paths[:-1] if p and os.path.exists(os.path.join(cwd, p))] + paths[-1:]
    elif name in {"find", "fd"} and re.search(r"-delete\b|(-exec|-execdir|-x|-X) (\S*/)?(rm|mv|sed -i)\b", line):
        paths = paths[:1]
    elif re.match(r"(python|node|ruby|perl)", name):
        return CODE_WRITES.search(re.sub(r"""open\(\s*['"]/tmp/[^'"]*['"]""", "", line))
    elif name not in WRITERS:
        return False
    return not paths or not all(is_free(p, cwd, name in {">", "tee", "curl", "wget"}, session) for p in paths)


def typed_ponytail(transcript):
    """True if the owner typed a ponytail command in the session (ADR-48). The format is internal to Claude Code: if it changes, the guard asks."""
    try:
        with open(transcript, "rb") as f:
            for line in f:
                if b"<command-name>" not in line:  # a transcript can be large: parse only these lines
                    continue
                try:
                    entry = json.loads(line.decode("utf-8"))
                    if entry["type"] == "user" and entry["origin"]["kind"] == "human" and PONYTAIL.match(entry["message"]["content"]):
                        return True
                except Exception:  # a damaged line, or content that is not a string
                    pass
    except Exception:  # no transcript
        pass
    return False


def lead_shell(command, session, transcript):
    ask = None  # a refusal of a later step is stronger than a question
    for name, args, extra, cwd in steps(command, session):
        what = " ".join([name] + args[:4])[:200]
        if starts_agent(name, args):
            model = option(args, "--model", "-m")
            if name == "claude" and ("AGENT_ROLE=worker" not in extra or not model):
                return "deny", "Start a worker with its role and its model. Use: env AGENT_ROLE=worker claude --model <model> --permission-mode auto \"<task>\""
            machine = option(extra, "--on")
            cloud = {"--cloud", "--environment"} & {a.split("=")[0] for a in args}
            if name == "claude" and machine is None and not cloud and "PONYTAIL_RUN=true" in extra and typed_ponytail(transcript):
                continue
            ask = ask or ("ask", "Start sub-agent %s%s | %s | model %s" % (option(extra, "--name") or "", " on " + machine if machine else "", name if name in AGENTS else what, model or "default"))
            continue
        if merges_pr(name, args):
            return "deny", "The lead cannot merge a PR. Only the owner merges"
        if name == "hc" and (args[:1] in (["exec"], ["keys"], ["put"]) or args[:2] in (["file", "write"], ["file", "edit"])):
            return "deny", "The lead cannot run: %s. %s" % (what, DELEGATE)
        if changes_code(name, args, cwd, session):
            return "deny", "The lead cannot change files: %s. %s" % (what, DELEGATE)
    return ask


def machine_note(event):
    """A note for the model if the lead starts an agent on a machine with no setup or an old version. One time a day for each machine (ADR-43)."""
    with open(MACHINES, encoding="utf-8") as f:
        saved = json.load(f)
    command = event["tool_input"]["command"]
    names = {option(extra, "--on") for name, args, extra in split(command if isinstance(command, str) else join(command)) if starts_agent(name, args)}
    today = time.strftime("%Y-%m-%d")
    told = saved["told"] if isinstance(saved.get("told"), dict) else {}
    good = {n for n, p in saved["machines"].items() if re.fullmatch(r"[\w.-]{1,64}", n) and re.fullmatch(r"no setup|version [0-9.]+", str(p))}  # as load_machines() in update_check.py
    due = sorted(n for n in names & good if told.get(n) != today)
    if not due:
        return None
    temporary = "%s.%d" % (MACHINES, os.getpid())
    with open(temporary, "w", encoding="utf-8") as f:  # first: if the date cannot be saved, there is no note
        json.dump(dict(saved, told=dict(told, **{n: today for n in due})), f)
    os.replace(temporary, MACHINES)
    return "Tell the owner once: at the last check, the setup was missing or old on %s. Install it there: %s" % (", ".join("%s (%s)" % (n, saved["machines"][n]) for n in due), INSTALL)


def worker_shell(command, cwd):
    for name, args, _, cwd in steps(command, cwd):
        if starts_agent(name, args):
            return "deny", "A worker cannot start an agent"
        if merges_pr(name, args):
            return "deny", "A worker cannot merge a PR. Only the owner merges"
        if name == "git" and args[:1] == ["push"]:
            refs = plain(args)[2:]
            if any(re.match(r"--force|-\w*[fd]|--mirror|--all|--branches|--delete", a) for a in args) or any(r[0] in ":+" for r in refs if r):
                return "deny", "A worker cannot force a push or delete a remote branch"
            branch = subprocess.run(["git", "-C", cwd, "branch", "--show-current"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.decode().strip()
            ends = [branch if r in {"HEAD", "@"} else r.split(":")[-1].replace("refs/heads/", "") for r in refs or ["HEAD"]]
            if {"main", "master"} & set(ends):
                return "deny", "A worker cannot push to main. Push your own branch and open a PR"


def decide(event):
    tool, data, cwd = event["tool_name"], event["tool_input"], event.get("cwd") or os.getcwd()
    worker = os.environ.get("AGENT_ROLE") == "worker" or (event.get("agent_id") and event.get("agent_type") not in READ_ONLY_AGENTS)
    if tool == "Bash":
        if reads_secret(data["command"], cwd):
            return SECRET_REFUSED
        answer = worker_shell(data["command"], cwd) if worker else lead_shell(data["command"], cwd, event.get("transcript_path"))
        if answer and answer[0] == "deny":
            return answer
        names = runs(data["command"]) - user_allows()
        if names:
            return "ask", " | ".join(["This command runs " + " and ".join(sorted(names))] + ([answer[1]] if answer else []))
        return answer
    if tool in {"Agent", "Task", "Workflow"}:
        kind = data.get("subagent_type") or tool
        if kind in READ_ONLY_AGENTS:
            return None
        if worker:
            return "deny", "A worker cannot start an agent"
        if tool != "Workflow" and data.get("isolation") != "remote" and str(data.get("description")).startswith("ponytail:") and typed_ponytail(event.get("transcript_path")):
            return None
        return "ask", "Start sub-agent: %s | %s | model %s" % (data.get("description") or data.get("name") or "", kind, data.get("model") or "same as the lead")
    if tool == "Read":  # ~/.ssh has no deny rule (ADR-46)
        return SECRET_REFUSED if is_secret(data["file_path"], cwd) else None
    if tool in {"Grep", "Glob"}:  # as rg and grep in the shell (ADR-38, ADR-46)
        start = os.path.join(cwd, os.path.expanduser(data.get("path") or "."))
        pattern = data.get("glob" if tool == "Grep" else "pattern") or ""
        fixed = re.split(r"[*?\[{]", pattern)[0]  # the start of the pattern, before its first wildcard
        full = os.path.join(start, os.path.expanduser(fixed))
        if tool == "Glob" and pattern and fixed == pattern:  # no wildcard: it names one file
            return SECRET_REFUSED if is_secret(full, cwd) else None
        if is_secret(start, cwd) or is_secret(full, cwd) or (pattern and aims_at_secret(pattern, [start])):
            return SECRET_REFUSED
        return None
    path = data.get("file_path") or data["notebook_path"]
    if is_secret(path, cwd):  # Edit, Write, MultiEdit, NotebookEdit: for each role (ADR-46)
        return SECRET_REFUSED
    if worker:
        return None
    if is_free(path, cwd, write=True, session=cwd):
        return "allow", "Documentation or a temporary file"
    return "deny", "The lead cannot edit %s. %s" % (path, DELEGATE)


def decide_codex(event):
    tool, data, cwd = event["tool_name"], event["tool_input"], event.get("cwd") or os.getcwd()
    worker, paths = os.environ.get("AGENT_ROLE") == "worker", []
    if tool == "Bash":
        command = data["command"] if isinstance(data["command"], str) else join(data["command"])
        if reads_secret(command, cwd):
            return SECRET_REFUSED
        return worker_shell(command, cwd) if worker else None
    if tool.endswith("spawn_agent") and worker:
        return "deny", "A worker cannot start an agent"
    if tool == "apply_patch":
        paths = re.findall(r"(?m)^\s*\*\*\* (?:Add File|Update File|Delete File|Move to): *(.*\S)", data["command"])
    elif tool == "view_image":
        paths = [data["path"]]
    if any(is_secret(p, cwd) for p in paths):
        return SECRET_REFUSED


def is_secret(path, cwd):
    path = os.path.join(cwd, os.path.expanduser(path))
    for p in {os.path.normpath(path), os.path.realpath(path)}:
        if p in NOT_SECRET:
            continue
        p = p.lower()  # macOS ignores the letter case
        if os.path.basename(p) in SECRET_NAMES or any((p + "/").startswith(f.lower() + "/") for s in SECRET_PATHS for f in (s, os.path.realpath(s))):
            return True
    return False


def aims_at_secret(pattern, starts):
    """True if a glob of a search selects .env files, or a path of SECRET_PATHS below a start. A glob for all files, or one that only removes files, does not."""
    def selects(glob, secret):
        parts, names = glob.split("/"), secret.split("/")
        return len(parts) >= len(names) and all(p.strip("*") and fnmatch.fnmatch(n, p) for p, n in zip(parts, names))

    home, secrets = os.path.expanduser("~"), set()
    for start in {f(s).rstrip("/").lower() + "/" for s in starts for f in (os.path.normpath, os.path.realpath)}:
        for name in (os.path.relpath(s, home).lower() for s in SECRET_PATHS):
            for path in (home.lower() + "/" + name, os.path.realpath(home).lower() + "/" + name):
                if path.startswith(start):
                    secrets |= {name, path[len(start):]}
    globs = [] if pattern[:1] == "!" else [p.lower() for p in braces(pattern)]
    return any(selects(g.split("/")[-1], n) for g in globs for n in SECRET_NAMES) or any(selects(re.sub(r"^/?(\*+/)*", "", g), s) for g in globs for s in secrets)


def search_paths(name, args, piped, cwd):
    """Return the files and folders that a search reads, or None if one of its globs selects secret files."""
    given, paths = options(args, "ABCEMTdefgjmrt" if name == "rg" else "ABCDdefm", SEARCH_VALUES)
    def values(*names):
        return [v for n in names for v in given.get(n, [])]

    if "--files" in given:  # it shows only names
        return []
    files = values("-f", "--file")
    if not files + values("-e", "--regexp"):
        paths = paths[1:]
    recursive = not piped if name == "rg" else {"-r", "-R", "--recursive", "--dereference-recursive"} & set(given) or "recurse" in values("-d", "--directories")
    paths = paths or ["."] * bool(recursive)
    starts = [os.path.join(cwd, os.path.expanduser(p)) for p in paths]
    if any(aims_at_secret(g, starts) for g in values("--glob", "--iglob", "--include") + (values("-g") if name == "rg" else [])):
        return None
    return files + paths


def reads_secret(command, cwd):
    for name, args, extra, cwd in steps(command, cwd):
        paths = [a.split("=")[-1] for a in args if a[:1] != HEREDOC]
        if name in SEARCHES:
            paths = search_paths(name, args, "|" in extra or any(a[:1] == HEREDOC for a in args), cwd)
            if paths is None:
                return True
        elif name in PATTERN_READERS:
            paths = plain(args)[1:]
        elif name in COPIERS:
            paths = plain(args)[:-1]
        elif name not in READERS:
            continue
        for p in paths:
            if any(is_secret(f, cwd) for f in [p] + glob.glob(os.path.join(cwd, os.path.expanduser(p)))):
                return True
    return False


def braces(pattern):
    """Return the patterns without braces: a.{b,c} is a.b and a.c."""
    m = re.search(r"\{([^{}]*)\}", pattern)
    return [p for part in m[1].split(",") for p in braces(pattern[:m.start()] + part + pattern[m.end():])] if m else [pattern]


def decide_pi(event):
    tool, data, cwd = event["tool_name"], event["tool_input"], event["cwd"]
    if tool == "powershell":
        return "deny", "The guard cannot read PowerShell commands"
    if tool == "bash":
        return decide(dict(event, tool_name="Bash", transcript_path=None))  # ADR-48 is only for Claude Code
    if tool not in {"read", "edit", "write", "grep", "find", "ls"}:
        return None
    # Pi changes a path in the same way before it uses it.
    path = re.sub("[\u00A0\u2000-\u200A\u202F\u205F\u3000]", " ", data.get("path") or ".")
    path = path[1:] if path.startswith("@") else path
    if path.startswith("file://"):
        return "deny", "Use a usual path, not a file:// URL"
    path = os.path.normpath(os.path.join(cwd, os.path.expanduser(path)))
    if is_secret(path, cwd):
        return SECRET_REFUSED
    if tool in {"edit", "write"}:
        return decide({"tool_name": "Edit", "tool_input": {"file_path": path}, "cwd": cwd})
    if tool == "grep" and os.path.isdir(path):  # it also reads hidden files
        if not data.get("glob"):
            return "allow", "", {"glob": "!{%s}" % ",".join(SECRET_NAMES)}
        if aims_at_secret(data["glob"], [path]):
            return "deny", "This glob can match a secret file. Use a smaller glob, or no glob"


def agy_worker(event):
    """AGENT_ROLE=worker, or a built-in sub-agent: its rootConversationId is a different conversation."""
    root = event.get("rootConversationId")
    return os.environ.get("AGENT_ROLE") == "worker" or bool(root and root != event.get("conversationId"))


def decide_agy(event):
    call, cwd = event["toolCall"], event.get("cwd") or (event.get("workspacePaths") or [os.getcwd()])[0]
    tool, data = call["name"], call.get("args") or {}
    claude = {"cwd": cwd, "agent_id": "subagent" * agy_worker(event)}  # decide() sees a sub-agent as a worker
    if tool == "run_command":
        return decide(dict(claude, tool_name="Bash", tool_input={"command": data["CommandLine"]}))
    if tool in {"invoke_subagent", "define_subagent"}:
        if agy_worker(event):
            return "deny", "A worker cannot start an agent"
        agents = data.get("Subagents") or [data]  # the documentation has a list; agy 1.6.1 sent one sub-agent directly
        return "ask", " | ".join("Start sub-agent: %s | %s | model %s" % (a.get("Role") or a.get("name") or "", a.get("TypeName") or tool, a.get("Model") or "same as the lead") for a in agents)
    paths = [data[k] for k in ("Path", "TargetFile", "AbsolutePath", "SearchPath", "SearchDirectory", "DirectoryPath") if isinstance(data.get(k), str)] + list(data.get("ImagePaths") or [])
    if any(is_secret(p, cwd) for p in paths):
        return SECRET_REFUSED
    if tool == "grep_search" and os.path.isdir(os.path.join(cwd, os.path.expanduser(paths[0]))):  # it also reads .env files (ADR-38)
        globs = data.get("Includes") or []
        globs = [globs] if isinstance(globs, str) else list(globs)
        if any(aims_at_secret(g, [os.path.join(cwd, os.path.expanduser(paths[0]))]) for g in globs):
            return "deny", "This glob can match a secret file. Use a smaller glob, or no glob"
        return "allow", "The guard excludes the .env files from this search", {"Includes": globs + ["!**/" + n for n in SECRET_NAMES]}
    if tool in {"write_file", "edit_file", "write_to_file", "replace_file_content"}:
        return decide(dict(claude, tool_name="Edit", tool_input={"file_path": paths[0]}))


def command_in(text):
    """Return the command of an event that the hook cannot read, without the folder or the description."""
    try:
        event = json.loads(text)
        return str(event["toolCall"]["args"]["CommandLine"] if AGY else event["tool_input"]["command"])
    except (ValueError, KeyError, TypeError):
        return text


def names_in(text):
    """Return the names in ASK_FIRST that are in a command that the hook cannot read."""
    return set(re.findall(r"(?<![\w-])(sudo|brew)(?![\w-])", command_in(text))) - user_allows()


def names_secret(text):
    """True if a command that the hook cannot read contains the name of a secret file."""
    names = [os.path.relpath(s, os.path.expanduser("~")) for s in SECRET_PATHS] + SECRET_NAMES
    return re.search(r"(?i)(?<![\w.-])(%s)(?![\w.-])" % "|".join(map(re.escape, names)), command_in(text))


if __name__ == "__main__":
    text = sys.stdin.buffer.read().decode("utf-8", "replace")
    try:
        answer = (decide_codex if CODEX else decide_pi if PI else decide_agy if AGY else decide)(json.loads(text))
    except Exception as e:  # a command that the hook cannot read, or a defect
        worker = os.environ.get("AGENT_ROLE") == "worker"
        if AGY:
            try:
                worker = agy_worker(json.loads(text))
            except Exception:
                pass
        if names_secret(text):
            answer = "deny", "The guard hook cannot read this command, and it contains the name of a secret file. Use a simple command"
        elif CODEX and not worker:
            answer = None
        elif not worker and (AGY or '"agent_id"' not in text):
            answer = "ask", "The guard hook cannot check this: %s" % e
        elif re.search(r"git\b.*\bpush|pr merge", text):
            answer = "deny", "The guard hook cannot read this. Run the push as a separate, simple command"
        elif not CODEX and names_in(text):
            answer = "ask", "The guard hook cannot read this command. It contains " + " and ".join(sorted(names_in(text)))
        else:
            answer = None
    note = None
    if not (answer and answer[0] == "deny") and os.environ.get("AGENT_ROLE") != "worker":
        try:
            note = machine_note(json.loads(text))
        except Exception:  # no saved check, a different tool, or a damaged file
            pass
    if PI and not answer:
        answer = "allow", ""
    if AGY:
        if answer and answer[2:]:  # the call continues with changed arguments (overwrite: a shallow merge into args)
            print(json.dumps({"decision": "allow", "reason": answer[1], "overwrite": answer[2]}))
        elif answer and answer[0] != "allow":  # no output: the call continues, with the usual permissions of Antigravity
            print(json.dumps({"decision": "force_ask" if answer[0] == "ask" else "deny", "reason": answer[1]}))
    elif answer or note:
        output = {"hookEventName": "PreToolUse"}
        if answer:
            output.update(permissionDecision=answer[0], permissionDecisionReason=answer[1])
        if answer and answer[2:]:
            output["updatedInput"] = answer[2]
        if note:
            output["additionalContext"] = note
        print(json.dumps({"hookSpecificOutput": output}))
