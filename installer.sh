#!/bin/sh
# Installs AGENTS.md, the hooks, and the Claude Code, Codex, Pi, and Antigravity settings for
# the tools on this computer.
# Usage: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh
# For one Git repository, not the home folder (ADR-36): ... | sh -s -- --project
# To remove it again (ADR-39): ... | sh -s -- --uninstall, or --project --uninstall
#
# All code is in functions, and main is called on the last line. Thus, an
# incomplete download runs nothing.

# Show a message on standard error.
warn() {
    printf '%s\n' "$*" >&2
}

add_installed() { installed="$installed
  $1"; }
add_skipped() { skipped="$skipped
  $1"; }
add_failed() { failed="$failed
  $1"; }

# download <url> <file>: standard input can be the script, so do not read it.
download() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$1" -o "$2" </dev/null
    elif command -v wget >/dev/null 2>&1; then
        wget -q -O "$2" "$1" </dev/null
    else
        warn "Error: neither curl nor wget found. Install one of them and try again."
        return 1
    fi
}

# fetch <source path> <temporary file>: an empty download is a failure.
# On failure there is no temporary file, and install_file reports it.
fetch() {
    if download "$repo_raw/$1" "$2" && [ -s "$2" ]; then
        return 0
    fi
    warn "Error: cannot download $repo_raw/$1"
    rm -f "$2"
}

# confirm <question> [default]: true only if the answer is yes. Only Enter is the default: n, or y if it is given.
# After a wrong answer, ask only the last line again. The end of the input is no.
confirm() {
    [ "$have_tty" = yes ] || return 1
    choice='[N/y]'
    [ "${2:-n}" = n ] || choice='[Y/n]'
    printf '%s %s ' "$1" "$choice" >&3
    while IFS= read -r answer <&3; do
        case "${answer:-${2:-n}}" in
            y | Y) return 0 ;;
            n | N) return 1 ;;
        esac
        printf 'Please answer y or n.\n%s %s ' "${1##*"
"}" "$choice" >&3
    done
    return 1
}

# make_backup <file>: sets $backup. Never writes to a file that exists.
# In a project, $backup_dir is in the Git folder, so that nobody commits a backup.
make_backup() {
    backup_base="$1"
    if [ -n "$backup_dir" ]; then
        mkdir -p "$backup_dir" || return 1
        backup_base="$backup_dir/$(printf '%s' "$1" | tr / _)"
    fi
    backup_base="$backup_base.backup.$(date +%Y%m%d%H%M%S)"
    backup="$backup_base"
    n=0
    while [ -e "$backup" ] || [ -L "$backup" ]; do
        n=$((n + 1))
        backup="$backup_base.$n"
    done
    # noclobber (set -C) makes the shell refuse a file that appeared meanwhile.
    (umask 077 && set -C && : >"$backup") 2>/dev/null || return 1
    if cp -p "$1" "$backup" && cmp -s "$1" "$backup"; then
        return 0
    fi
    rm -f "$backup"
    return 1
}

# install_file <temporary file> <destination>: for a file of the user (ADR-28).
install_file() {
    if [ ! -s "$1" ]; then
        add_failed "$2 (download failed)"
        return 1
    fi
    if cmp -s "$1" "$2"; then
        return 0
    fi

    if [ -e "$2" ]; then
        if [ ! -f "$2" ]; then
            add_failed "$2 (not a regular file)"
            return 1
        fi
        if ! confirm "$2 exists. Should I overwrite"; then
            add_skipped "$2"
            return 1
        fi
        if ! make_backup "$2"; then
            add_failed "$2 (cannot make a backup; file not changed)"
            return 1
        fi
        # Write into the file: this keeps symbolic links and permissions.
        if ! cat "$1" >"$2"; then
            add_failed "$2 (cannot write; backup: $backup)"
            return 1
        fi
        add_installed "$2 (backup: $backup)"
        return 0
    fi

    if ! cat "$1" >"$2"; then
        # Remove an incomplete new file, but keep a symbolic link.
        [ -L "$2" ] || rm -f "$2"
        add_failed "$2 (cannot write)"
        return 1
    fi
    add_installed "$2"
}

# write_merge_script <file>: the Python program that changes the settings files.
# Use: merge.py check|write claude|codex|agy <settings file> <hook script>
#      merge.py check|write claude-project|codex-hooks|agy-project|agents|claude-md|gitignore <file> <new AGENTS.md>
#      merge.py check|write home|old <instructions file> <new AGENTS.md>: for the home folder (ADR-40)
#      merge.py remove check|write hooks|deny|ask|teams|codex|agy|agents|home|old <file> [our script...]
#      merge.py replace <new file> <destination>
#      merge.py outside <folder> <file>...: print each file that leads out of the folder
# "check" prints a summary and the question for a file that exists, and changes nothing.
# Exit 0: nothing to change, or written. Exit 10: there is a change to make.
# Exit 12, only for "check": the installer can offer a new instructions file, and the output is the question (ADR-47).
# Exit 11, only for "remove check home|old": nothing of the user is in the file.
write_merge_script() {
    cat >"$1" <<'PY'
import base64, collections, difflib, hashlib, itertools, json, os, re, shlex, stat, subprocess, sys, tempfile

MATCHER = {"claude": "Bash|Read|Grep|Glob|Edit|Write|MultiEdit|NotebookEdit|Agent|Task|Workflow", "codex": "*"}
OLD_MATCHER = "Bash|Edit|Write|MultiEdit|NotebookEdit|Agent|Task|Workflow"  # before ADR-46: an update adds Read, Grep, and Glob; a different matcher of the user stays
# One launcher starts the guard (ADR-41, ADR-43). A guard that cannot run does not block: no onFailure.
# The folder: Claude Code reads the project settings only where the session starts. Codex can start in a subfolder.
LAUNCHER = {"claude": '"${CLAUDE_PROJECT_DIR}/.claude-code-setup/guard.sh"', "codex": '"$(git rev-parse --show-toplevel)/.claude-code-setup/guard.sh"', "home": '"$HOME/.claude/claude-code-setup/guard.sh"',
            "agy": '"$(git rev-parse --show-toplevel)/.claude-code-setup/guard.sh"', "agy-home": '"$HOME/.gemini/config/claude-code-setup/guard.sh"'}
# Antigravity (ADR-44): our entries are one named hook set in hooks.json. The hook process runs in the folder of that file.
AGY_SET = "inadarei-claude-code-setup"
AGY_UPDATE = 'python3 "$HOME/.gemini/config/claude-code-setup/update_check.py" "$HOME/.gemini/config/claude-code-setup" agy'
OLD_COPIES = {"claude": ".claude/hooks/guard.py", "codex": ".codex/hooks/guard.py"}  # in a project: versions 1.2 to 1.4
START, END = "<!-- inadarei-claude-code-setup: start -->", "<!-- inadarei-claude-code-setup: end -->"
NOTE = "<!-- Write your own text outside this block. Codes of our lines, for the next update: %s -->"
WORKTREES = ".claude/worktrees/"
UPDATE = {
    "matcher": "startup|resume",
    "hooks": [{"type": "command", "command": 'python3 "$HOME/.claude/hooks/update_check.py"', "timeout": 10}],
}
WORKERS = {"hooks": [{"type": "command", "command": 'python3 "$HOME/.claude/hooks/workers.py" hook', "timeout": 5}]}  # ADR-45
TEAMS = "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS"
# Files that an agent must not read (ADR-30). Not .env.*, because .env.example must stay readable.
SECRETS = ["~/%s/**" % p for p in (".gnupg", ".aws", ".azure", ".config/gcloud", ".config/gh", ".kube", "Library/Keychains")]
SECRETS += ["~/" + p for p in (".netrc", ".npmrc", ".pypirc", ".git-credentials", ".docker/config.json")]
SECRETS += ["//**/" + p for p in (".env", ".env.local", ".env.production")]  # at each depth of the file system
OLD_SSH = "Read(~/.ssh/**)"  # our rule before ADR-46: an update removes it if our hook covers the file tools, --uninstall removes it
WARNINGS = []  # shown with the summary, on stderr
TOKEN = re.compile(r"""\"{3}(?:\\.|[^\\])*?\"{3}|'{3}.*?'{3}|"(?:\\.|[^"\\\n])*"|'[^'\n]*'|#[^\n]*|.""", re.S)
LEAD = """
# Added by claude-code-setup: the lead can write only documentation, temporary files, and caches.
[permissions.lead.filesystem]
":root" = "read"
":tmpdir" = "write"
":slash_tmp" = "write"
"~/.npm" = "write"
"~/.cache" = "write"
"~/.cargo" = "write"
"~/go/pkg" = "write"
"~/Library/Caches" = "write"
%s
[permissions.lead.filesystem.":workspace_roots"]
"." = "read"
"docs" = "write"
"tmp" = "write"
"README.md" = "write"

[permissions.lead.network]
enabled = true

[permissions.lead.network.domains]
"*" = "allow"
"""
HOOK = """
# Added by claude-code-setup: the secret files, and the limits of a worker. If the guard cannot run, the call continues.
# After a change of this entry, the hook is off until the user trusts it again (ADR-35).
[[hooks.PreToolUse]]
matcher = "*"

[[hooks.PreToolUse.hooks]]
type = "command"
command = %s
timeout = 10
"""
START_CHECK = """
# Added by claude-code-setup: a warning if the guard cannot run.
[[hooks.SessionStart]]
matcher = "startup|resume"

[[hooks.SessionStart.hooks]]
type = "command"
command = %s
timeout = 10
"""
NOTICE = """
# Added by claude-code-setup: one line if a newer version exists.
[[hooks.SessionStart]]
matcher = "startup|resume"

[[hooks.SessionStart.hooks]]
type = "command"
command = %s
timeout = 10
"""


def commands(launcher, tool, project):
    """The commands of the two entries. launcher: the path of guard.sh, in quotes for the shell.
    At the start, guard.sh always prints something. If not, it is missing or damaged, and the entry gives the warning."""
    warning = ('{"systemMessage": "inadarei\\u0027s Claude Code Setup: the guard is off, because guard.sh is missing or damaged. Agents can change code and push without the usual limits. '
               'Repair: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh%s"}' % (" -s -- --project" if project else ""))
    if tool == "agy":  # Antigravity has no line for the user: the model tells the owner (ADR-44)
        warning = '{"injectSteps": [{"systemMessage": {"systemMessage": "Tell the owner at the start of your first reply: %s}}]}' % warning[len('{"systemMessage": "'):-1]
    return "sh %s %s || exit 0" % (launcher, tool), "sh %s %s start | grep . || printf '%%s\\n' '%s'" % (launcher, tool, warning)


def guard_hooks(data, tool, project, *scripts):
    """Add the two entries that start guard.sh, and remove our old entries. Return the names of the changes. scripts: the guard.py of the old entry, and guard.sh."""
    wanted = commands(LAUNCHER[tool if project else "home"], tool, project)
    data, old = remove_hooks(json.dumps(data), *scripts, keep=wanted)
    hooks, lines = data.setdefault("hooks", {}), []
    for event, match, command, name in (("PreToolUse", MATCHER[tool], wanted[0], "the guard hook: it starts %sclaude-code-setup/guard.sh. If the guard cannot run, the call continues" % ("." if project else "~/.claude/")),
                                        ("SessionStart", "startup|resume", wanted[1], "the start check: a warning when a session starts, if the guard cannot run")):
        entries = hooks.setdefault(event, [])
        for e in entries:  # only our hook in the entry: the matcher of a hook of the user does not change (ADR-46)
            if tool == "claude" and e.get("matcher") == OLD_MATCHER and [h.get("command") for h in e.get("hooks", [])] == [command]:
                e["matcher"] = match
                lines.append("the Read, Grep, and Glob tools to the guard hook: the guard then refuses the files in ~/.ssh also for these tools")
        if not any(h.get("command") == command for e in entries for h in e.get("hooks", [])):
            entries.append({"matcher": match, "hooks": [{"type": "command", "command": command, "timeout": 10}]})
            lines.append(name)
    if any(x.startswith("the guard hook") for x in old):
        lines.append("remove our old guard hook: it blocked each tool call if the guard could not run. The new entries never block")
    if any(x.startswith("the start check") for x in old):
        lines.append("remove our old start check: it gave no warning if guard.sh was missing")
    return data, lines


def covers_files(data, project):
    """True if our guard hook entry gets the tools Read, Grep, and Glob."""
    command = commands(LAUNCHER["claude" if project else "home"], "claude", project)[0]
    return any(any(h.get("command") == command for h in e.get("hooks", [])) and (e.get("matcher") in (None, "", "*") or {"Read", "Grep", "Glob"} <= set(e["matcher"].split("|")))
               for e in data.get("hooks", {}).get("PreToolUse", []) if isinstance(e, dict))


def claude(text, update, asks, guard=None, workers=False):
    """Return the new text, the names of the missing entries, and the removed rules.
    update, workers: the script of the update check, or of the worker cleanup, is installed. asks: the new guard.py is installed. guard: its path in the home folder, or None for a project."""
    project = guard is None
    scripts = [OLD_COPIES["claude"], ".claude-code-setup/guard.sh"] if project else [guard, launcher_of(guard)]
    data, missing = guard_hooks(json.loads(text) if text is not None else {}, "claude", project, *scripts)
    entries = data["hooks"]["SessionStart"]
    if update and not any(".claude/hooks/update_check.py" in h.get("command", "") for e in entries for h in e.get("hooks", [])):
        data["hooks"]["SessionStart"] = entries + [UPDATE]
        missing.append("the update check")
    entries = data["hooks"].get("UserPromptSubmit", [])
    if not isinstance(entries, list):
        raise ValueError("UserPromptSubmit is not a list")
    if workers and not any(".claude/hooks/workers.py" in h.get("command", "") for e in entries for h in e.get("hooks", [])):
        data["hooks"]["UserPromptSubmit"] = entries + [WORKERS]
        missing.append("the worker cleanup in Herdr")
    permissions = data.get("permissions", {})
    ask = permissions.get("ask", [])
    if not isinstance(ask, list):
        raise ValueError("permissions.ask is not a list")
    names = [n for n in ("sudo", "brew") if asks and "Bash(%s *)" % n in ask]
    if names:  # rules of earlier versions (ADR-33)
        permissions["ask"] = [r for r in ask if r not in ["Bash(%s *)" % n for n in names]]
    deny = permissions.get("deny", [])
    if not isinstance(deny, list):
        raise ValueError("permissions.deny is not a list")
    old_ssh = OLD_SSH in deny
    if old_ssh and data.get("disableAllHooks") is True:  # keep our old rule: else ~/.ssh has no protection (ADR-46)
        old_ssh = False
        WARNINGS.append('the old rule Read(~/.ssh/**) stays, because "disableAllHooks" is true in this file, so the guard hook does not run')
    elif old_ssh and not covers_files(data, project):
        old_ssh = False
        WARNINGS.append("the old rule Read(~/.ssh/**) stays, because our guard hook does not get Read, Grep, and Glob (a different matcher, or other hooks in its entry). Agents thus cannot read ~/.ssh/config and ~/.ssh/known_hosts with these tools")
    if old_ssh:  # our rule before ADR-46
        deny = permissions["deny"] = [r for r in deny if r != OLD_SSH]
    paths = [p for p in SECRETS if "Read(%s)" % p not in deny]
    if paths:
        data.setdefault("permissions", {})["deny"] = deny + ["Read(%s)" % p for p in paths]
        files = ["secrets"] if paths == SECRETS else [p.replace("//**/", "").replace("/**", "") for p in paths]
        missing.append('"never read" rule%s for %s' % ("s" if paths[1:] else "", ", ".join(files)))
    if not project and TEAMS not in data.setdefault("env", {}):
        data["env"][TEAMS] = "1"
        missing.append("the agent teams setting")
    if old_ssh:  # the last line: the summary then asks for changes, not additions
        missing.append('remove the old "never read" rule for ~/.ssh/**: the guard hook gets Read, Grep, Glob, and the edit tools, and refuses all files in ~/.ssh except config and known_hosts. If the guard cannot run, ~/.ssh has no second layer')
    return json.dumps(data, indent=2, ensure_ascii=False) + "\n", missing, names


def codex_hooks(text):
    data, lines = guard_hooks(json.loads(text) if text is not None else {}, "codex", True, OLD_COPIES["codex"], ".claude-code-setup/guard.sh")
    return (json.dumps(data, indent=2, ensure_ascii=False) + "\n", lines) if lines else (text, [])


def agy_data(text):
    data = json.loads(text) if text is not None else {}
    if not isinstance(data, dict) or not isinstance(data.get(AGY_SET, {}), dict):
        raise ValueError("the file is not a JSON object of hook sets")
    return data


def agy_hooks(text, guard):
    """Add or replace only our hook set (ADR-44). guard: the installed guard.py in the home folder, or None in a project."""
    data = agy_data(text)
    command, start = commands(LAUNCHER["agy-home" if guard else "agy"], "agy", not guard)
    start = [start] + [AGY_UPDATE] * bool(guard and os.path.isfile(os.path.join(os.path.dirname(guard), "update_check.py")))
    ours = {"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": command, "timeout": 10}]}],
            "SessionStart": [{"type": "command", "command": c, "timeout": 10} for c in start]}
    if "enabled" in data.get(AGY_SET, {}):
        ours = dict({"enabled": data[AGY_SET]["enabled"]}, **ours)  # the choice of the user stays
    if data.get(AGY_SET) == ours:
        return text, []
    name = "the hook set %s: the guard hook, the start check%s" % (AGY_SET, " and the update check" if start[1:] else "")
    lines = ["the new " + name[4:], "remove our old hook set"] if AGY_SET in data else [name]
    data[AGY_SET] = ours
    return json.dumps(data, indent=2, ensure_ascii=False) + "\n", lines


def launcher_of(guard):
    """The path of guard.sh in the home folder: <tool folder>/claude-code-setup/guard.sh, for <tool folder>/hooks/guard.py."""
    return os.path.join(os.path.dirname(os.path.dirname(guard)), "claude-code-setup", "guard.sh")


def read(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except (OSError, ValueError):
        return ""


def test_command():
    """The test command of the project, if it is certain."""
    if re.search(r"(?m)^test\s*:(?!=)", read("Makefile")):
        return "make test"
    try:
        script = json.loads(read("package.json"))["scripts"]["test"]
    except (ValueError, KeyError, TypeError):
        return None
    return None if "no test specified" in script else "npm test"


def codes(lines):
    """A short code for each line that is not empty (ADR-40). Spaces at the end have no effect."""
    return [base64.b64encode(hashlib.sha256(line.rstrip().encode()).digest()[:3]).decode() for line in filled(lines)]


class Replaceable(ValueError):
    """A condition of an instructions file for which the installer offers a new file (ADR-47)."""
    def __init__(self, reason, advice):
        self.reason = reason
        ValueError.__init__(self, "%s. %s" % (reason, advice))


class Unsure(Replaceable):
    """It is not certain which lines of an instructions file are ours."""
    WHY = "it is not certain which lines are from claude-code-setup and which are yours"

    def __init__(self, in_block):
        self.in_block = in_block
        Replaceable.__init__(self, self.WHY, (
            "Move your own lines out of the block between the two marker comments" if in_block else "Delete our old lines from this file") + ", and run the command again")


def own_text(text, in_block=False, installed=None):
    """The lines of the user between our lines, and True if all our lines are there (ADR-40).
    installed: the codes of the lines that we installed. Without them, compare with the closest old version."""
    if not text.strip():
        return "", False
    known, share, best, whole = [installed], 1 if installed else 0, set(), False
    if not installed:
        folder = os.path.join(os.path.dirname(sys.argv[0]), "old")
        if not os.path.isdir(folder):
            raise Replaceable("it has instructions of an earlier version, and the download of the old text for the comparison failed", "Try again later, or delete our old lines from this file")
        known = [codes(read(os.path.join(folder, name)).splitlines()) for name in sorted(os.listdir(folder))]
    lines = text.splitlines()
    rows, found = [i for i, line in enumerate(lines) if line.strip()], codes(lines)
    for ours in known:
        blocks = [b for b in difflib.SequenceMatcher(None, ours, found, False).get_matching_blocks()
                  if any(ours.count(code) == 1 for code in ours[b.a:b.a + b.size])]
        same = {i for b in blocks for i in range(b.b, b.b + b.size)}
        if len(same) > len(best):
            best, whole, share = same, len(same) == len(ours), 1 if installed else len(same) / len(ours)
    groups = [(own, list(group)) for own, group in itertools.groupby(range(len(rows)), lambda i: i not in best)]
    # All code fences are similar. It is not clear which ones are ours if a fence of the user is adjacent to one of ours, or if half of a code block remains.
    fences = [(own, [lines[rows[i]].lstrip().startswith("```") for i in group]) for own, group in groups]
    unclear = any(own and sum(group) % 2 for own, group in fences) or any(
        (b[1][0] and any(a[1])) if a[0] else (a[1][-1] and any(b[1])) for a, b in zip(fences, fences[1:]))
    if share < 2 / 3 or unclear:
        raise Unsure(in_block)
    newline = "\r\n" if "\r\n" in text else "\n"
    parts = [newline.join(lines[rows[group[0]]:rows[group[-1]] + 1]) for own, group in groups if own]
    return (newline * 2).join(parts) + newline * bool(parts), whole


def filled(lines):
    return [line for line in lines if line.strip()]


def stays(text, where=""):
    """Say which lines of the user stay."""
    lines = filled(text.splitlines())
    title = "Your own line%s stays:" % where if len(lines) == 1 else "Your own %d lines%s stay%s:" % (len(lines), where, ". The first 10" * (len(lines) > 10))
    return "  %s\n%s" % (title, "".join("      %s\n" % (line if len(line) <= 100 else line[:100] + "...") for line in lines[:10])) if lines else ""


def split_block(text):
    """The text before our block, the lines of the user in it, the text after it, the codes in it, and True if all our lines are there."""
    lines = [line.strip() for line in text.splitlines()]
    if not (text.count(START) == text.count(END) == lines.count(START) == lines.count(END) == 1 and text.index(START) < text.index(END)):
        raise Replaceable("the two marker comments of inadarei-claude-code-setup are damaged", "Correct them, or delete the block")
    before, rest = text.split(START)
    body, after = rest.split(END)
    note = re.search(re.escape(NOTE).replace("%s", "((?:[A-Za-z0-9+/]{4})+)"), body)
    installed = re.findall("....", note[1]) if note else None
    own, whole = own_text(body.replace(note[0], "") if note else body, True, installed)
    return before, own, after, installed, whole


def stays_with_block(text):
    """As stays, for a file with our block. Name the lines in the block separately."""
    before, own, after = split_block(text)[:3]
    return stays(own, " in our block") + stays(before + after, " outside our block" if own else "")


def agents(text, source, project=True):
    """Change only the block between the markers."""
    with open(source, encoding="utf-8") as f:
        ours = f.read().strip()
    block = "\n".join((START, NOTE % "".join(codes(ours.splitlines())), ours, END))
    if text is None and not project:
        return block + "\n", ["our instructions"]
    if text is None:
        test = test_command()
        about = "- Run the tests: `%s`\n" % test if test else "Write here what the project does, its structure, and its commands.\n"
        return "# AGENTS.md\n\n## About this project\n\n%s\n%s\n" % (about, block), ["our instructions"]
    newline = "\r\n" if "\r\n" in text else "\n"
    block = block.replace("\n", newline)
    if START not in text and END not in text:
        if text.strip():  # no newline at the end of the file: also none after the block. Thus remove_block can restore the file.
            block = text + newline * (1 if text.endswith("\n") else 2) + block
        return block + newline * (text.endswith("\n") or not text.strip()), ["our instructions, in one block at the end of the file"]
    before, own, after, installed, whole = split_block(text)
    current = installed == codes(ours.splitlines())
    if current and whole:
        return text, []
    changes = ["our complete instructions again" if current else "the new version of our instructions"]
    changes[0] += ", only between the two marker comments"
    if own:
        changes.append("move your own lines out of our block, directly before it")
        if before.strip() and not re.search(r"\n\r?\n\Z", before):
            before += newline
        before += own + newline
    return before + block + after, changes


def loads_agents(path):
    """True if Claude Code gets AGENTS.md from this file: a link to it, or an import outside code and comments."""
    if not os.path.exists(path):
        return False
    text = re.sub(r"(?ms)^\s*(```|~~~).*?^\s*\1|<!--.*?-->|`[^`\n]*`", "", read(path))
    imports = [os.path.join(os.path.dirname(path), os.path.expanduser(p)) for p in re.findall(r"(?<!\S)@(\S+)", text)]
    return any(os.path.exists(p) and os.path.samefile(p, "AGENTS.md") for p in [path] + imports)


def claude_md(text, name):
    if text is None or any(map(loads_agents, ("CLAUDE.md", ".claude/CLAUDE.md"))):
        return text, []
    newline = "\r\n" if "\r\n" in text else "\n"
    line = "@" + os.path.relpath("AGENTS.md", os.path.dirname(name) or ".")
    return text.rstrip() + newline * 2 * bool(text.strip()) + line + newline, ["the line %s: without it, Claude Code does not read AGENTS.md" % line]


def gitignore(text):
    text = text or ""
    if WORKTREES in text.splitlines():
        return text, []
    return text + "\n" * (text[-1:] not in ("", "\n")) + WORKTREES + "\n", ["the line %s: workers make their worktrees there" % WORKTREES]


def outside(folder, *names):
    folder = os.path.join(os.path.realpath(folder), "")
    print("".join("  %s -> %s\n" % (n, os.path.realpath(n)) for n in names if not os.path.realpath(n).startswith(folder)), end="")


def statements(text):
    """Split TOML into complete statements: [text, path of the key, value]. The texts together are the input."""
    result, table, start, depth, body, equals = [], [], 0, 0, "", None
    if text and not text.endswith("\n"):
        text += "\n"
    for m in TOKEN.finditer(text):
        t = m[0]
        if t in "[{":
            depth += 1
        elif t in "]}":
            depth -= 1
        if t == "=" and equals is None:
            equals = len(body)
        if t[0] != "#":
            body += t
        if t != "\n" or depth:
            continue
        parts = lambda s: [p.strip("\"'") for p in re.findall(r"\"[^\"]*\"|'[^']*'|[^.\s\[\]]+", s)]
        if body.strip().startswith("["):
            table = parts(body)
            path, value = table, None
        elif equals is not None:
            path, value = table + parts(body[:equals]), body[equals + 1:].strip()
        else:
            path, value = [], None
        result.append([text[start:m.end()], path, value])
        start, body, equals = m.end(), "", None
    if start != len(text):
        raise ValueError("cannot read the end of the file")
    return result


def codex(text, guard):
    text = text or ""
    folder = os.path.dirname(os.path.dirname(guard))
    check, start = commands(shlex.quote(launcher_of(guard)), "codex", False)
    items = statements(text)
    for item in items:  # our entry of version 1.0 to 1.5: change only the command, so the entry keeps its position
        if item[1] == ["hooks", "PreToolUse", "hooks", "command"] and item[2] and starts(plain(item[2]), guard):
            item[2] = json.dumps(check, ensure_ascii=False)
            item[0] = "command = %s\n" % item[2]
    values = {".".join(path): value for _, path, value in items if value is not None}
    if values.get("default_permissions", '"lead"').strip("\"'") != "lead":
        raise ValueError("it has a different default_permissions (%s)" % values["default_permissions"])
    has_lead = any(path[:2] == ["permissions", "lead"] for _, path, _ in items)
    if has_lead and "default_permissions" not in values:
        raise ValueError("it already has a different profile with the name lead")
    roots = []
    for name, value in values.items():
        if name == "sandbox_workspace_write":
            raise ValueError("sandbox_workspace_write is an inline table")
        if name == "sandbox_workspace_write.writable_roots":
            strings = [t for t in TOKEN.findall(value) if t[0] in "\"'"]
            roots = [json.loads(t) if t[0] == '"' else t[1:-1] for t in strings]
    if has_lead and roots:
        raise ValueError("it has the profile lead and also sandbox_workspace_write.writable_roots. Move the folders to the profile")
    wanted = {"default_permissions": '"lead"', "approval_policy": '"on-request"', "approvals_reviewer": '"user"'}
    out, top, features, dropped = [], 0, None, False
    for line, path, value in items:
        if path[:1] in (["sandbox_mode"], ["sandbox_workspace_write"]):
            dropped = True
            continue
        if dropped and not line.strip():
            continue  # the empty lines of a removed part
        if dropped and value is None and path and out and out[-1].strip():
            out.append("\n")
        dropped = False
        if len(path) == 1 and value is not None:
            if path[0] in wanted:
                want = wanted.pop(path[0])
                if value.strip("\"'") != want.strip('"'):
                    line = "%s = %s\n" % (path[0], want)
        if path == ["features", "network_proxy"]:
            features = "done"
            if value != "true":
                line = "network_proxy = true\n"
        out.append(line)
        if len(path) == 1 and value is not None and line.strip():
            top = len(out)
        if path == ["features"] and value is None and features is None:
            features = len(out)
    if isinstance(features, int):
        out.insert(features, "network_proxy = true\n")
    out[top:top] = ["%s = %s\n" % item for item in wanted.items()] + (["\n"] if wanted and out[top:] and out[top].strip() else [])
    if features is None:
        out.append("\n[features]\nnetwork_proxy = true\n")
    if not has_lead:
        out.append(LEAD % "".join('%s = "write"\n' % json.dumps(r, ensure_ascii=False) for r in roots if r not in {"~/.npm", "~/.cache", "~/.cargo", "~/go/pkg", "~/Library/Caches"}))
    for entry, event, script, command in (
        (HOOK, "PreToolUse", r"guard\.(py|sh)", check),
        (START_CHECK, "SessionStart", r"guard\.sh", start),
        (NOTICE, "SessionStart", r"update_check\.py", "python3 " + shlex.join([folder + "/hooks/update_check.py", folder + "/claude-code-setup"])),
    ):
        if not any(path[:1] == ["hooks"] and path[1:2] in ([], [event]) and re.search(script, value or "") for _, path, value in items):
            out.append(entry % json.dumps(command, ensure_ascii=False))
    return "".join(out)


def codex_accepts(text, ours=True):
    """Let Codex parse the new file in a temporary folder. This uses no model."""
    with tempfile.TemporaryDirectory() as home:
        with open(os.path.join(home, "config.toml"), "w", encoding="utf-8") as f:
            f.write(text)
        try:
            r = subprocess.run(["codex", "features", "list"], env=dict(os.environ, CODEX_HOME=home), cwd=home, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        except FileNotFoundError:
            raise ValueError("the codex command is missing, and it must examine the new file")
    output = r.stdout.decode("utf-8", "replace")
    if r.returncode:
        raise ValueError("Codex does not accept the new file: " + " ".join(output.split())[:400])
    if ours and not re.search(r"(?m)^network_proxy\s.*\btrue\s*$", output):
        raise ValueError("Codex does not use the merged values")


def save(path, data, mode):
    """Write a new file and rename it: the file is never partly written."""
    fd, temporary = tempfile.mkstemp(prefix=".new.", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.chmod(temporary, mode)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def mode_of(path):
    try:
        return stat.S_IMODE(os.stat(path).st_mode)
    except FileNotFoundError:
        mask = os.umask(0)
        os.umask(mask)
        return 0o666 & ~mask


def replace(source, path):
    path = os.path.realpath(path)  # keep a symbolic link: write to its target
    with open(source, "rb") as f:
        save(path, f.read(), mode_of(path))


def codex_changes(old, new):
    """Name each real difference between the settings in the two files."""
    before, after = (collections.Counter((".".join(p), v) for _, p, v in statements(t) if p) for t in (old, new))
    added, removed = dict(after - before), dict(before - after)
    short = lambda v: " ".join(v.split()) if len(v) <= 60 else "(a long value)"
    old_names, new_values = [name for name, _ in removed], dict(added.keys())
    lines = []
    for name, value in added:
        if name.startswith("permissions.lead"):
            line = "the profile lead (limits where the lead can write; network access is on)"
        elif name.startswith("hooks."):
            if not name.endswith(".command"):
                continue
            line = "the guard hook (secret files, and the limits of a worker)"
            if name in old_names:
                line = "the guard hook: a new command. It never blocks a tool call if the guard cannot run"
            elif name.startswith("hooks.SessionStart"):
                line = "the update check (a new hook)" if "update_check.py" in value else "the start check: a warning if the guard cannot run (a new hook)"
        elif value is None or name in old_names:
            continue
        else:
            line = "%s: set to %s" % (name, value)
        if line not in lines:
            lines.append(line)
    for name, value in removed:
        if name.startswith("hooks."):
            continue  # the old command
        if name in new_values:
            lines.append("%s: %s -> %s" % (name, short(value), new_values[name]))
        elif name == "sandbox_workspace_write.writable_roots" and value != "[]":
            lines.append("writable folders: moved to the profile lead")
        elif value is not None or not any(n.startswith(name + ".") for n in old_names):
            was = " (was %s)" % short(value) if value is not None else ""
            lines.append("%s: removed%s, replaced by the profile lead" % (name, was))
    return lines


def plain(v):
    """The text of a TOML string."""
    return json.loads(v) if v[:1] == '"' and v[1:2] != '"' else v.strip("\"'")


def starts(command, script):
    """True if the command starts our script. An error if the command names a script like ours in a way that is not clear."""
    home, project = os.path.expanduser("~"), not os.path.isabs(script)
    folders = [("${HOME}", home), ("$HOME", home)]
    if project:
        folders += [("${CLAUDE_PROJECT_DIR}", os.getcwd()), ("$CLAUDE_PROJECT_DIR", os.getcwd()), ("$(git rev-parse --show-toplevel)", os.getcwd())]
    text = re.sub(r"(?<![^\s\"'=])~/", lambda m: home + "/", command)
    for name, folder in folders:
        text = text.replace(name, folder)
    try:
        words = shlex.split(text)
    except ValueError:
        words = [text]
    name = os.path.basename(script)
    here = os.path.dirname(os.path.abspath(script))
    for w in words:
        folder = os.path.dirname(w)
        if os.path.basename(w) == name and (os.path.normpath(folder) == os.path.normpath(here) or os.path.isdir(folder) and os.path.isdir(here) and os.path.samefile(folder, here)):
            return True
    # An absolute path to a different folder, or a project, is not our script. All other forms are not clear.
    if any(os.path.join(os.path.basename(here), name) in w and not re.match(r"/[^\s;&|]*$|\$\{?CLAUDE_PROJECT_DIR", w) for w in words):
        raise ValueError("this command possibly starts our %s: %s. Delete its entry first" % (name, command))
    return False


LABELS = {"guard.py": "the guard hook", "guard.sh": "the guard hook", "update_check.py": "the update check", "workers.py": "the worker cleanup in Herdr"}


def label(script, event):
    return "the start check" if script.endswith("guard.sh") and event == "SessionStart" else LABELS[os.path.basename(script)]


def remove_hooks(text, *scripts, keep=()):
    """Remove the hooks that start our scripts, but not the commands in keep."""
    data, lines = json.loads(text), []
    hooks = data.get("hooks", {})
    for event, entries in list(hooks.items()):
        if not isinstance(entries, list):
            raise ValueError("%s is not a list" % event)
        new = []
        for e in entries:
            stay = []
            for h in e.get("hooks", []):
                command = h.get("command", "")
                names = [label(s, event) for s in scripts if command not in keep and starts(command, s)]
                lines += ["%s (%s)" % (n, event) for n in names]
                stay += [] if names else [h]
            if stay or stay == e.get("hooks", []):
                new.append(dict(e, hooks=stay) if "hooks" in e else e)
        if new:
            hooks[event] = new
        elif entries:
            del hooks[event]
    if lines and not hooks:
        del data["hooks"]
    return data, lines


def remove_rules(text, kind):
    """kind: "deny" for the "never read" rules, "ask" for the "ask first" rules of version 1.0."""
    data = json.loads(text)
    permissions = data.get("permissions", {})
    rules, names = permissions.get(kind, []), {"deny": ["Read(%s)" % p for p in SECRETS] + [OLD_SSH], "ask": ["Bash(sudo *)", "Bash(brew *)"]}[kind]
    ours = [r for r in rules if r in names]
    if ours:
        permissions[kind] = [r for r in rules if r not in ours]
        if not permissions[kind]:
            del permissions[kind]
        if not permissions:
            del data["permissions"]
    label = {"deny": '"never read"', "ask": '"ask first"'}[kind]
    return data, ["%d %s rule%s: %s" % (len(ours), label, "s" if ours[1:] else "", ", ".join(r[5:-1] for r in ours))] * bool(ours)


def remove_teams(text):
    data = json.loads(text)
    if data.get("env", {}).get(TEAMS) != "1":
        return data, []
    del data["env"][TEAMS]
    if not data["env"]:
        del data["env"]
    return data, ['%s = "1"' % TEAMS]


def remove_block(text):
    if START not in text and END not in text:
        return text
    newline = "\r\n" if "\r\n" in text else "\n"
    before, own, after = split_block(text)[:3]
    if before.strip() and not own and not after.strip():  # as agents() made it
        return re.sub(r"(\r?\n){1,%d}\Z" % (1 if after else 2), "", before)
    parts = [p for p in (before.rstrip(), own.strip("\r\n"), after.strip("\r\n")) if p.strip()]
    return (newline * 2).join(parts) + newline * bool(parts)


def remove_codex(text, *scripts):
    """Return the new text, the removed parts, and notes. No old value comes from a backup (ADR-39)."""
    items = statements(text)
    values = {".".join(path): value for _, path, value in items if value is not None}
    drop, lines = set(), []

    def ours(i):
        """Remove the statement i, with our comments and the empty lines before it."""
        drop.add(i)
        while i and not items[i - 1][1] and (not items[i - 1][0].strip() or re.match(r"# (Added by claude-code-setup:|After a change of this entry, the hook is off)", items[i - 1][0])):
            i -= 1
            drop.add(i)

    if plain(values.get("default_permissions", "")) == "lead":
        for i, (_, path, _) in enumerate(items):
            if path[:2] == ["permissions", "lead"]:
                ours(i)
            elif path == ["default_permissions"]:
                drop.add(i)
        lines.append('default_permissions = "lead" and the profile lead')

    # An entry is [[hooks.<event>]] with one or more [[hooks.<event>.hooks]]. Each part ends at the next header.
    headers = [i for i, (_, path, value) in enumerate(items) if path and value is None] + [len(items)]
    entry, parts = None, []  # the header of the entry, and its parts as (statements, is it ours)

    def finish():
        if any(own for _, own in parts):
            for numbers, _ in [p for p in parts if p[1]] + [(entry, True)] * all(own for _, own in parts):
                for i in numbers:
                    ours(i)

    for start, end in zip(headers, headers[1:]):
        path, numbers = items[start][1], [i for i in range(start, end) if items[i][1]]
        if path[:1] == ["hooks"] and len(path) == 2 and items[start][0].startswith("[["):
            finish()
            entry, parts = numbers, []
        elif path[:1] == ["hooks"] and len(path) == 3 and path[2] == "hooks" and entry:
            found = [plain(v) for _, p, v in items[start + 1:end] if p == path + ["command"]]
            names = [label(s, path[1]) for s in scripts if any(starts(c, s) for c in found)]
            lines += ["%s (%s)" % (n, path[1]) for n in names]
            parts.append((numbers, bool(names)))
    finish()
    for i, (_, path, value) in enumerate(items):
        if i not in drop and path[:1] == ["hooks"] and value and any(starts(plain(value), s) for s in scripts):
            raise ValueError("it has an entry for our script in a form that the uninstaller cannot change: %s" % " ".join(value.split())[:200])

    notes = []
    if any(items[i][1][:1] == ["permissions"] for i in drop):
        standard = {(".".join(p), v) for _, p, v in statements(LEAD % "")}
        own = [(p, v) for _, p, v in items if p[:2] == ["permissions", "lead"] and v is not None and (".".join(p), v) not in standard]
        folders = [p[-1] for p, v in own if p[2:3] == ["filesystem"] and plain(v) == "write"]
        others = ["%s = %s" % (".".join(p[2:]), v) for p, v in own if p[-1] not in folders]
        if folders:
            notes.append("These writable folders get lost with the profile: %s" % ", ".join(folders))
        if others:
            notes.append("These settings of the profile also get lost: %s" % ", ".join(others))
        if "sandbox_mode" in values:
            notes.append("Codex then uses your sandbox_mode = %s" % values["sandbox_mode"])
        else:
            notes.append("Codex then uses its default sandbox: an agent can then change the files of a project that you trust. If you had your own sandbox_mode or [sandbox_workspace_write], set them again: we do not read old backups")
    stay = ["%s = %s" % (n, " ".join(values[n].split())) for n in ("approval_policy", "approvals_reviewer", "features.network_proxy") if n in values]
    if lines and stay:
        notes.append("These settings stay as they are: %s" % ", ".join(stay))
    if drop and any(i not in drop and text.startswith("[[") and path[:1] == ["hooks"] for i, (text, path, _) in enumerate(items)):
        notes.append("Codex can ask again for the trust of your other hooks, because the trust depends on the position")
    if drop and any(path[:2] == ["hooks", "state"] for _, path, _ in items):
        notes.append("The records of Codex about hooks that you trusted stay ([hooks.state]). They have no effect without the entries")
    return "".join(text for i, (text, _, _) in enumerate(items) if i not in drop), lines, notes


def remove(action, kind, name, *scripts):
    """Remove our parts from a file. "check" prints them and changes nothing. The exit status is the one of merge."""
    path = os.path.realpath(name)  # keep a symbolic link: write to its target
    try:
        with open(path, encoding="utf-8", newline="") as f:
            old = f.read()
    except FileNotFoundError:
        return 0
    notes = []
    if kind == "agy":
        data = agy_data(old)
        lines = ["our hook set %s" % AGY_SET] if data.pop(AGY_SET, None) is not None else []
        new = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
        if lines and not data:
            notes.append("No other hook set stays, so the file is deleted")
    elif kind == "codex":
        new, lines, notes = remove_codex(old, *scripts)
    elif kind in ("agents", "home", "old"):
        new = own_text(old)[0] if kind == "old" else remove_block(old)
        lines = ["our instructions"] if new != old else []
    else:
        data, lines = remove_hooks(old, *scripts) if kind == "hooks" else remove_teams(old) if kind == "teams" else remove_rules(old, kind)
        new = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
        if json.dumps(json.loads(old), indent=2, ensure_ascii=False) != old.strip():
            notes.append("The file also gets two-space indents: only the layout changes, not the values")
    if not lines:
        return 0
    if kind == "codex":
        codex_accepts(new, ours=False)
    if action == "check" and kind in ("agents", "home", "old"):
        if not new.strip() and kind != "agents":
            return 11
        print("    - our instructions (%d lines)\n%s" % (
            len(filled(old.splitlines())) - len(filled(new.splitlines())), stays(new) if kind == "old" else stays_with_block(old)), end="")
        return 10
    if action == "check":
        print("".join("    - %s\n" % x for x in lines) + "".join("  %s.\n" % x for x in notes), end="")
        return 10
    if kind == "agy" and new == "{}\n" and not os.path.islink(name):
        os.unlink(path)  # the shell made the backup
        return 0
    save(path, new.encode("utf-8"), mode_of(path))
    return 0


JSON_KINDS = {"claude", "claude-project", "codex-hooks", "agy", "agy-project"}


def short(path):
    home = os.path.expanduser("~")
    return "~" + path[len(home):] if path.startswith(home + "/") else path


def reset_question(name, reason):
    if not reason:
        return ""
    if not os.path.islink(name):
        return "%s: %s. Should I move it to a backup and install a new one" % (name, reason)
    target = short(os.path.realpath(name))
    return "%s is a link to %s: %s. Should I back up and replace %s (the link stays)" % (short(name), target, reason, target)


def summary(kind, path, old, lines, removed):
    """The text before the answer. The shell adds [N/y]. removed: the names in the removed "ask first" rules."""
    path = short(path)
    if removed or any(x.startswith("remove ") for x in lines):
        lines = [x if x.startswith("remove ") else "add " + x for x in lines]
    if removed:
        lines.append('remove the "ask first" rule%s for %s: the guard hook now asks, but only if a command really runs %s, not for text' % (
            "s" if removed[1:] else "", " and ".join(removed), "them" if removed[1:] else "it"))
    one = len(lines) == 1
    if kind not in ("codex", "old") and not lines[-1].startswith("remove ") and START not in old:
        need = "one addition" if one else "a few additions"
        stay = "All your existing settings stay." if kind in JSON_KINDS else "All other text stays."
        question = "Should I add it" if one else "Should I add them"
    else:
        need, stay = "one change" if one else "a few changes", "All other %s." % ("text stays" if kind in ("agents", "home") else "settings stay")
        question = "Should I make this change" if one else "Should I make these changes"
    if kind == "old":
        stay = stays(own_text(old)[0]) or "The file has no text of yours. "
    elif START in old and split_block(old)[1]:
        stay = stays_with_block(old)
    if kind in JSON_KINDS and json.dumps(json.loads(old), indent=2, ensure_ascii=False) != old.strip():
        stay = "The file also gets two-space indents: only the layout changes, not the values.\n" + stay
    if stay[-1] not in " \n":
        stay += " "
    return "\n%s needs %s:\n%s%sWe make a backup first.\n%s" % (path, need, "".join("  - %s\n" % x for x in lines), stay, question)


def is_new(guard):
    """True if the installed script is the downloaded one, which is adjacent to this program. An old guard.py can stay after a failure."""
    try:
        with open(guard, "rb") as a, open(os.path.join(os.path.dirname(sys.argv[0]), "guard.py"), "rb") as b:
            return a.read() == b.read()
    except FileNotFoundError:
        return False


def merge(action, kind, name, guard):
    path = os.path.realpath(name)  # keep a symbolic link: write to its target
    try:
        with open(path, encoding="utf-8", newline="") as f:
            old = f.read()
    except FileNotFoundError:
        old = None
    except UnicodeDecodeError:
        if kind not in ("agents", "home", "old"):
            raise
        raise Replaceable("the file is not UTF-8 text", "Save it as UTF-8, and run the command again")
    removed = []
    if kind == "claude":
        installed = lambda script: os.path.isfile(os.path.join(os.path.dirname(guard), script))
        new, lines, removed = claude(old, installed("update_check.py"), is_new(guard), guard, installed("workers.py"))
    elif kind == "codex":
        new = codex(old, guard)
        lines = codex_changes(old or "", new)
    elif kind == "claude-project":
        new, lines, _ = claude(old, False, False)
    elif kind in ("agy", "agy-project"):
        new, lines = agy_hooks(old, guard if kind == "agy" else None)
    elif kind in ("agents", "home"):
        new, lines = agents(old, guard, kind == "agents")
    elif kind == "old":
        new = agents(own_text(old)[0], guard)[0]
        lines = ["remove our old instructions, and add the new ones in one block at the end of the file"]
    elif kind == "claude-md":
        new, lines = claude_md(old, name)
    else:
        new, lines = {"codex-hooks": codex_hooks, "gitignore": gitignore}[kind](old)
    if action == "check":
        for w in WARNINGS:
            print("Warning: %s: %s." % (name, w), file=sys.stderr)
    if new == old:
        return 0
    if not lines and not removed:
        return 0
    if kind == "codex":
        codex_accepts(new)
    if action == "check":
        if old is not None:
            print(summary(kind, name, old, lines, removed))
        return 10
    save(path, new.encode("utf-8"), mode_of(path))
    return 0


try:
    sys.exit({"replace": replace, "outside": outside, "remove": remove}.get(sys.argv[1], lambda *a: merge(sys.argv[1], *a))(*sys.argv[2:]))
except Exception as error:
    name = sys.argv[4 if sys.argv[1] == "remove" else 3]
    status = 1
    if sys.argv[1] == "check" and isinstance(error, Replaceable):
        print(reset_question(name, error.reason))
        status = 12
    if sys.argv[1] == "remove" or not isinstance(error, Unsure):
        print("Error: %s: %s" % (name, error), file=sys.stderr)
        sys.exit(status)
    text = str(error)
    if not error.in_block:  # move the target of a link, so that the link stays
        f = shlex.quote(os.path.realpath(name) if os.path.islink(name) else os.path.abspath(name))
        text = error.WHY + ". Move the file away (mv %s %s.old), run the installer again, then copy your own lines from %s.old to the end of the new file" % (f, f, f)
    print("Warning: %s: %s. The installer continues with the other parts." % (name, text), file=sys.stderr)
    sys.exit(status)
PY
}

have_python() { python3 -I -c 'import json' </dev/null >/dev/null 2>&1; }

valid_python() {
    [ -s "$1" ] && python3 -I -c 'import sys; compile(open(sys.argv[1], "rb").read(), sys.argv[1], "exec")' \
        "$1" </dev/null >/dev/null 2>&1
}

# fetch_hook <name>: a damaged script is a failed download.
fetch_hook() {
    fetch "hooks/$1" "$tmp_dir/$1"
    if [ -s "$tmp_dir/$1" ] && ! valid_python "$tmp_dir/$1"; then
        warn "Error: the downloaded hooks/$1 is not valid Python."
        rm -f "$tmp_dir/$1"
    fi
}

# replace_file <temporary file> <destination>: for a file that is fully ours.
# No question and no backup (ADR-28). After a failure, the installed file stays.
replace_file() {
    if [ ! -s "$1" ]; then
        add_failed "$2 (download failed; file not changed)"
        return 1
    fi
    if cmp -s "$1" "$2"; then
        return 0
    fi
    if [ -e "$2" ] && [ ! -f "$2" ]; then
        add_failed "$2 (not a regular file)"
        return 1
    fi
    write_merge_script "$tmp_dir/merge.py"
    if ! python3 -I "$tmp_dir/merge.py" replace "$1" "$2" </dev/null; then
        add_failed "$2 (cannot replace the file; file not changed)"
        return 1
    fi
    add_installed "$2"
}

# install_hook <destination>: true if a good script is there at the end.
# Call fetch_hook first.
install_hook() {
    hook_dir=$(dirname "$1")
    new_hook="$tmp_dir/${1##*/}"
    if [ -s "$new_hook" ] && [ ! -d "$hook_dir" ] && ! mkdir "$hook_dir"; then
        add_failed "$1 (cannot make the folder)"
    elif replace_file "$new_hook" "$1"; then
        [ -x "$1" ] || chmod +x "$1" || add_failed "$1 (cannot make it executable)"
    fi
    valid_python "$1"
}

good_launcher() { grep -q "^# Part of inadarei's Claude Code Setup. Starts guard.py" "$1" 2>/dev/null && sh -n "$1"; }

# fetch_launcher: a damaged guard.sh is a failed download.
fetch_launcher() {
    fetch hooks/guard.sh "$tmp_dir/guard.sh"
    good_launcher "$tmp_dir/guard.sh" || rm -f "$tmp_dir/guard.sh"
}

# install_launcher <destination>: true if the new guard.sh is there at the end. Call fetch_launcher first.
install_launcher() {
    if [ ! -d "$(dirname "$1")" ] && ! mkdir "$(dirname "$1")"; then
        add_failed "$1 (cannot make the folder)"
        return 1
    fi
    replace_file "$tmp_dir/guard.sh" "$1" && good_launcher "$1"
}

# instructions_kind <file>: sets $kind for merge.py (ADR-40). If the file has our text without codes, download the old texts.
# old: our text without markers (version 1.3 or earlier). The two sentences are in all these versions.
instructions_kind() {
    kind=home
    if grep -Fq -e 'inadarei-claude-code-setup: start' -e 'inadarei-claude-code-setup: end' "$1" 2>/dev/null; then
        ! grep -Fq 'Codes of our lines, for the next update: ' "$1" || return 0
    elif grep -Fq -e "$old_sentence" -e '1. **Analyze** — Read and understand what I'\''m asking.' "$1" 2>/dev/null; then
        kind=old
    else
        return 0
    fi
    fetch_old
}

# fetch_old: the old texts and the current one, one time, for the comparison. Versions 1.1 and 1.2 have the text of 1.3.
# After a failure, there is no folder, and merge.py reports it.
fetch_old() {
    [ "$old_done" = no ] || return 0
    old_done=yes
    mkdir "$tmp_dir/old" || return 0
    for f in prototype-1/.claude/CLAUDE.md prototype-2/AGENTS.md v1.0/AGENTS.md v1.3/AGENTS.md "${repo_raw##*/}/AGENTS.md"; do
        old_url="${repo_raw%/*}/$f" # the tag replaces the branch
        if ! download "$old_url" "$tmp_dir/old/${f%%/*}" || ! [ -s "$tmp_dir/old/${f%%/*}" ] || grep -q '^<' "$tmp_dir/old/${f%%/*}"; then
            warn "Error: cannot download $old_url"
            rm -rf "$tmp_dir/old"
            return 0
        fi
    done
}

# install_instructions <file>: change only our block (ADR-40).
install_instructions() {
    if [ ! -s "$agents" ]; then
        add_failed "$1 (download failed)"
    elif ! have_python; then
        { printf '<!-- inadarei-claude-code-setup: start -->\n' && cat "$agents" && printf '<!-- inadarei-claude-code-setup: end -->\n'; } >"$tmp_dir/block"
        if [ ! -e "$1" ] || cmp -s "$tmp_dir/block" "$1"; then
            install_file "$tmp_dir/block" "$1"
        else
            complete=no
            printf '\n%s is not changed: the change of an instructions file needs python3.\n' "$1"
        fi
    else
        instructions_kind "$1"
        merge_settings "$kind" "$1" "$agents"
    fi
}

# reset_instructions <kind> <file>: move it to a backup, and write the file of a first installation (ADR-47).
reset_instructions() {
    new_kind=home
    [ "$1" != agents ] || new_kind=agents
    if ! python3 -I "$merge" write "$new_kind" "$tmp_dir/new.md" "$agents" </dev/null; then
        add_failed "$2 (cannot make the new file; file not changed)"
        return 1
    fi
    if ! make_backup "$2"; then
        add_failed "$2 (cannot make a backup; file not changed)"
        return 1
    fi
    if ! python3 -I "$merge" replace "$tmp_dir/new.md" "$2" </dev/null; then
        add_failed "$2 (cannot write; file not changed; backup: $backup)"
        return 1
    fi
    [ "$1" != agents ] || new_agents=yes # for the hint in install_project
    add_installed "$2 (new file; backup: $backup)
    Copy your own lines from the backup to the end of the new file."
}

# merge_settings <kind> <file> <hook script or new AGENTS.md>: see write_merge_script for the kinds.
# Exit 0: the file was changed. Exit 2: no change is necessary. Exit 1: not changed.
merge_settings() {
    if [ -e "$2" ] && [ ! -f "$2" ]; then
        add_failed "$2 (not a regular file)"
        return 1
    fi
    what="settings changed"
    case "$1" in home | old) what=changed ;; esac
    if [ -n "$backup_dir" ] || [ "$what" = changed ]; then
        what=changed
        [ -e "$2" ] || what="new file"
    fi
    merge="$tmp_dir/merge.py"
    write_merge_script "$merge"
    summary=$(python3 -I "$merge" check "$1" "$2" "$3" </dev/null 2>"$tmp_dir/messages")
    checked=$?
    if [ "$checked" = 12 ] && [ -n "$summary" ] && confirm "$summary"; then
        reset_instructions "$1" "$2"
        return
    fi
    cat "$tmp_dir/messages" >&2
    case $checked in
        0) return 2 ;;
        10) ;;
        *)
            case "$1" in
                agents | home | old) add_failed "$2 (cannot change it safely; file not changed)" ;;
                *) add_failed "$2 (cannot merge the settings safely; file not changed)" ;;
            esac
            return 1
            ;;
    esac

    note=""
    if [ -e "$2" ]; then
        if ! confirm "$summary"; then
            add_skipped "$2"
            return 1
        fi
        if ! make_backup "$2"; then
            add_failed "$2 (cannot make a backup; file not changed)"
            return 1
        fi
        note="; backup: $backup"
    fi
    if ! python3 -I "$merge" write "$1" "$2" "$3" </dev/null; then
        add_failed "$2 (cannot write; file not changed)"
        return 1
    fi
    add_installed "$2 ($what$note)"
}

# save_version <configuration folder>: the update check compares this version with the newest one (ADR-31).
save_version() {
    version_dir="$1/claude-code-setup"
    fetch VERSION "$tmp_dir/VERSION"
    version=$(cat "$tmp_dir/VERSION" 2>/dev/null)
    case "$version" in
        *[!0-9.]* | *.*.* | .* | *.) version="" ;;
        *.*) ;;
        *) version="" ;;
    esac
    if [ -z "$version" ]; then
        add_failed "$version_dir/version (no version number downloaded; file not changed)"
    elif [ -d "$version_dir" ] || mkdir "$version_dir"; then
        if ! cmp -s "$tmp_dir/VERSION" "$version_dir/version" &&
            replace_file "$tmp_dir/VERSION" "$version_dir/version"; then
            # The saved result can be higher than the new version (3.0 of the first build).
            rm -f "$version_dir/update-check.json" "$version_dir/machines.json"
        fi
    else
        add_failed "$version_dir (cannot make the folder)"
    fi
}

# Install the hook scripts, then merge the settings into settings.json.
install_claude_settings() {
    guard="$claude_dir/hooks/guard.py"
    if ! have_python; then
        complete=no
        printf '\nThe guard hook is not installed: the hook and the settings change need python3.\n'
        return 0
    fi
    fetch_hook guard.py
    fetch_launcher
    if ! install_hook "$guard" || ! install_launcher "$claude_dir/claude-code-setup/guard.sh"; then
        add_failed "$claude_dir/settings.json (hook not added: guard.py or guard.sh is missing or damaged)"
        return 1
    fi
    fetch_hook update_check.py
    install_hook "$claude_dir/hooks/update_check.py"
    fetch_hook workers.py
    install_hook "$claude_dir/hooks/workers.py"
    if merge_settings claude "$claude_dir/settings.json" "$guard"; then
        hook_added=yes
    fi
    # After a failure, the old version is correct: the notice stays and the user tries again.
    [ -n "$failed" ] || save_version "$claude_dir"
}

# Warn if a wide allow rule of the user runs a program outside the sandbox.
check_default_rules() {
    [ -f "$codex_dir/rules/default.rules" ] || return 0
    for probe in 'env x' 'sh -c x' 'bash -lc x' 'zsh -lc x' 'python3 x' 'node x' 'hc file' 'cp x' 'mv x' 'tee x'; do
        # shellcheck disable=SC2086 # the words of the probe are separate arguments
        if codex execpolicy check --rules "$codex_dir/rules/default.rules" $probe </dev/null 2>/dev/null |
            grep -q '],"decision": *"allow"'; then
            printf '\nWarning: %s allows "%s". Such a command runs outside the sandbox without a prompt and can defeat the rules of the lead. Examine that file. The installer does not change it.\n' \
                "$codex_dir/rules/default.rules" "$probe"
        fi
    done
}

# install_codex_settings <earlier failures>. config.toml is first: the other files have no use without it.
install_codex_settings() {
    if ! have_python || ! command -v codex >/dev/null 2>&1; then
        complete=no
        printf '\nThe Codex settings are not installed: they need python3 and the codex command.\n'
        return 0
    fi
    guard="$codex_dir/hooks/guard.py"
    fetch_hook guard.py
    fetch_launcher
    fetch_hook update_check.py
    fetch codex/claude-code-setup.rules "$tmp_dir/codex.rules"
    fetch codex/worker.config.toml "$tmp_dir/worker.toml"
    if [ ! -s "$tmp_dir/guard.py" ] || [ ! -s "$tmp_dir/guard.sh" ] || [ ! -s "$tmp_dir/update_check.py" ] || [ ! -s "$tmp_dir/codex.rules" ] || [ ! -s "$tmp_dir/worker.toml" ]; then
        add_failed "$codex_dir/config.toml (not changed: a download failed)"
        return 1
    fi

    new_entry=yes # Codex asks for the trust only if we add or change a hook entry
    if grep -q '/guard\.sh.* codex ||' "$codex_dir/config.toml" 2>/dev/null &&
        grep -q '/guard\.sh.* codex start' "$codex_dir/config.toml" &&
        grep -q 'hooks/update_check\.py' "$codex_dir/config.toml"; then
        new_entry=no
    fi
    merge_settings codex "$codex_dir/config.toml" "$guard"
    case $? in
        0)
            codex_added=yes
            codex_trust="$new_entry"
            ;;
        2) ;;
        *)
            printf '\nThe Codex part is not installed, because %s is not changed. The hook, the rules, and the worker settings need that change. Codex gets only AGENTS.md.\n' \
                "$codex_dir/config.toml"
            return 1
            ;;
    esac

    install_hook "$guard" || add_failed "$guard (missing or damaged)"
    install_launcher "$codex_dir/claude-code-setup/guard.sh"
    install_hook "$codex_dir/hooks/update_check.py"
    if [ -d "$codex_dir/rules" ] || mkdir "$codex_dir/rules"; then
        replace_file "$tmp_dir/codex.rules" "$codex_dir/rules/claude-code-setup.rules"
    else
        add_failed "$codex_dir/rules (cannot make the folder)"
    fi
    install_file "$tmp_dir/worker.toml" "$codex_dir/worker.config.toml"
    # $1: the failures before the Codex part. They have no effect on the version of Codex.
    [ "$failed" != "$1" ] || save_version "$codex_dir"
    check_default_rules
}

# remove_old_extension: the first name of the Pi extension. With both files, Pi loads two extensions.
# Call it only after the new file is good. A file of the user with the old name stays (ADR-34).
remove_old_extension() {
    old="$pi_dir/extensions/claude-code-setup.ts"
    first_line=""
    [ ! -f "$old" ] || read -r first_line <"$old"
    case "$first_line" in "// Part of claude-code-setup."*) ;; *) return 0 ;; esac
    # One file with two names: Pi loads it only once, and the new name can need the old one.
    # shellcheck disable=SC3013 # sh, bash, dash, and BusyBox have -ef
    [ ! "$old" -ef "$extension" ] || return 0
    note="the old name of our Pi extension; the new name is ${extension##*/}"
    [ ! -L "$old" ] || note="$note; only the link is removed, its target stays"
    if rm -f "$old"; then
        add_removed "$old ($note)"
        pi_added=yes
    else
        add_failed "$old (cannot remove the old Pi extension; Pi loads it and the new one)"
    fi
}

# install_pi_extension <earlier failures>. The extension is after the guard, which it starts.
install_pi_extension() {
    if ! have_python; then
        complete=no
        printf '\nThe Pi extension is not installed: it needs python3. Pi gets only AGENTS.md.\n'
        return 0
    fi
    extension="$pi_dir/extensions/inadarei-claude-code-setup.ts"
    fetch_hook guard.py
    fetch_launcher
    fetch pi/inadarei-claude-code-setup.ts "$tmp_dir/inadarei-claude-code-setup.ts"
    # An error page is a failed download. Pi does not start with a damaged extension.
    if ! grep -q 'pi\.on("tool_call"' "$tmp_dir/inadarei-claude-code-setup.ts" 2>/dev/null; then
        rm -f "$tmp_dir/inadarei-claude-code-setup.ts"
    fi
    fetch_hook update_check.py
    if ! install_hook "$pi_dir/claude-code-setup/guard.py"; then
        add_failed "$extension (not installed: guard.py is missing or damaged)"
    elif ! install_launcher "$pi_dir/claude-code-setup/guard.sh"; then
        add_failed "$extension (not installed: guard.sh is missing or damaged)"
    elif [ ! -d "$pi_dir/extensions" ] && ! mkdir "$pi_dir/extensions"; then
        add_failed "$extension (cannot make the folder)"
    elif cmp -s "$tmp_dir/inadarei-claude-code-setup.ts" "$extension"; then
        remove_old_extension
    elif replace_file "$tmp_dir/inadarei-claude-code-setup.ts" "$extension"; then
        pi_added=yes
        remove_old_extension
    fi
    install_hook "$pi_dir/claude-code-setup/update_check.py"
    # $1: the failures before the Pi part. They have no effect on the version of Pi.
    [ "$failed" != "$1" ] || save_version "$pi_dir"
}

# install_agy_hooks <earlier failures>: the hook set is after guard.py and guard.sh (ADR-44). A guard that cannot run never blocks (ADR-43).
install_agy_hooks() {
    if ! have_python; then
        complete=no
        printf '\nThe Antigravity hooks are not installed: they need python3. Antigravity gets only AGENTS.md.\n'
        return 0
    fi
    folder="$gemini_dir/config/claude-code-setup"
    fetch_hook guard.py
    fetch_hook update_check.py
    fetch_launcher
    if ! install_hook "$folder/guard.py" || ! install_launcher "$folder/guard.sh"; then
        add_failed "$gemini_dir/config/hooks.json (hooks not added: guard.py or guard.sh is missing or damaged)"
        return 1
    fi
    install_hook "$folder/update_check.py"
    if merge_settings agy "$gemini_dir/config/hooks.json" "$folder/guard.py"; then
        agy_added=yes
    fi
    # $1: the failures before the Antigravity part. They have no effect on the version of Antigravity.
    [ "$failed" != "$1" ] || save_version "$gemini_dir/config"
}

usage() {
    warn "Error: unknown option: $1"
    warn "Usage: installer.sh                        Install into the home folder."
    warn "       installer.sh --project              Install into the Git repository of the current folder."
    warn "       installer.sh --uninstall            Remove the setup from the home folder."
    warn "       installer.sh --project --uninstall  Remove the setup from the Git repository of the current folder."
    exit 2
}

# find_project: go to the top folder of the Git repository, or stop.
find_project() {
    top=$(git rev-parse --show-toplevel 2>/dev/null)
    if [ -z "$top" ] || ! cd "$top"; then
        warn "Error: this folder is not in a Git repository. Go to your project, or run 'git init' first. Nothing is changed."
        exit 1
    fi
    if [ "$(pwd -P)" = "$(cd "$HOME" && pwd -P)" ]; then
        warn "Error: the top folder of this Git repository is your home folder. Go to a project. Nothing is changed."
        exit 1
    fi
    if ! have_python; then
        warn "Error: the guard needs python3. Nothing is changed."
        exit 1
    fi
    backup_dir="$(git rev-parse --git-common-dir)/claude-code-setup-backups"
}

# warn_claude_md: Claude Code ignores AGENTS.md if one of these files exists and the project has no CLAUDE.md.
warn_claude_md() {
    [ ! -e CLAUDE.md ] && [ ! -e .claude/CLAUDE.md ] || return 0
    dir=$(pwd -P)
    home=$(cd "$HOME" && pwd -P)
    set -- "$dir/CLAUDE.local.md"
    while [ "$dir" != / ]; do
        dir=$(dirname "$dir")
        set -- "$@" "${dir%/}/CLAUDE.md" "${dir%/}/CLAUDE.local.md"
        [ "$dir" = "$home" ] || set -- "$@" "${dir%/}/.claude/CLAUDE.md"
    done
    for f in "$@"; do
        [ ! -e "$f" ] || printf '\nWarning: Claude Code finds %s and thus does not read AGENTS.md. To correct this, add a file CLAUDE.md with the line @AGENTS.md to the project.\n' "$f"
    done
}

# install_project: the current folder is the top folder of the project (ADR-36).
install_project() {
    extension=.pi/extensions/inadarei-claude-code-setup.ts
    rules=.codex/rules/claude-code-setup.rules
    ours=".claude-code-setup/guard.sh .claude-code-setup/guard.py $rules $extension"
    old_copies=".claude/hooks/guard.py .codex/hooks/guard.py .pi/claude-code-setup/guard.py" # versions 1.2 to 1.4
    merge="$tmp_dir/merge.py"
    write_merge_script "$merge"
    # shellcheck disable=SC2086 # our file names have no spaces
    out=$(python3 -I "$merge" outside . $ours $old_copies AGENTS.md CLAUDE.md .claude/CLAUDE.md .claude/settings.json .codex/hooks.json .agents/hooks.json .gitignore </dev/null)
    if [ -n "$out" ]; then
        warn "Error: these files lead out of the project. Nothing is changed."
        warn "$out"
        exit 1
    fi

    fetch_hook guard.py
    fetch_launcher
    fetch codex/claude-code-setup.rules "$tmp_dir/codex.rules"
    fetch pi/inadarei-claude-code-setup.ts "$tmp_dir/pi.ts"
    # An allow rule runs a command outside the sandbox. In a project, that is not safe (ADR-36).
    grep -v 'decision="allow"' "$tmp_dir/codex.rules" >"$tmp_dir/claude-code-setup.rules" 2>/dev/null
    sed 's/^const PROJECT = false;/const PROJECT = true;/' "$tmp_dir/pi.ts" >"$tmp_dir/inadarei-claude-code-setup.ts" 2>/dev/null
    if [ ! -s "$agents" ] || [ ! -s "$tmp_dir/guard.py" ] || ! grep -q 'decision="prompt"' "$tmp_dir/claude-code-setup.rules" ||
        [ ! -s "$tmp_dir/guard.sh" ] ||
        ! grep -q '^const PROJECT = true;' "$tmp_dir/inadarei-claude-code-setup.ts"; then
        warn "Error: a download failed. Nothing is changed."
        exit 1
    fi
    if ! mkdir -p .claude-code-setup .claude .codex/rules .pi/extensions .agents; then
        warn "Error: cannot make the folders in $(pwd -P)."
        exit 1
    fi

    new_agents=no
    [ -e AGENTS.md ] || new_agents=yes
    instructions_kind AGENTS.md
    merge_settings agents AGENTS.md "$agents"
    claude_md=CLAUDE.md
    [ -e CLAUDE.md ] || claude_md=.claude/CLAUDE.md
    if [ -e "$claude_md" ] && grep -q 'inadarei-claude-code-setup: start' AGENTS.md 2>/dev/null; then
        merge_settings claude-md "$claude_md" "$agents"
    fi
    # The entries need both files. Without them, the guard is off, but it does not block (ADR-41).
    codex_changed=no
    if install_launcher .claude-code-setup/guard.sh && install_hook .claude-code-setup/guard.py; then
        merge_settings claude-project .claude/settings.json "$agents"
        merge_settings codex-hooks .codex/hooks.json "$agents" && codex_changed=yes
        merge_settings agy-project .agents/hooks.json "$agents"
        replace_file "$tmp_dir/inadarei-claude-code-setup.ts" "$extension"
    fi
    replace_file "$tmp_dir/claude-code-setup.rules" "$rules"
    remove_old_copy .claude/hooks/guard.py .claude/settings.json .claude/settings.local.json
    remove_old_copy .codex/hooks/guard.py .codex/hooks.json .codex/config.toml
    remove_old_copy .pi/claude-code-setup/guard.py .pi/extensions/*.ts
    # The global ignore file of this user does not help the team.
    git -c core.excludesFile=/dev/null check-ignore -q .claude/worktrees/x || merge_settings gitignore .gitignore "$agents"

    printf 'Project: %s\n' "$(pwd -P)"
    show_results
    ignored=""
    for f in $ours AGENTS.md CLAUDE.md .claude/CLAUDE.md .claude/settings.json .codex/hooks.json .agents/hooks.json; do
        [ ! -e "$f" ] || ! git check-ignore -q "$f" || ignored="$ignored
  $f"
    done
    [ -z "$ignored" ] || printf '\nWarning: Git ignores these files, so your team does not get them. Examine .gitignore:%s\n' "$ignored"
    warn_claude_md
    [ ! -e AGENTS.override.md ] || printf '\nWarning: Codex and Pi read AGENTS.override.md and ignore AGENTS.md.\n'
    if [ -n "$installed" ]; then
        cat <<'TEXT'

Each teammate needs python3 for the guard. Without it, the guard is off, but it blocks nothing: a warning appears when a session starts.
Each teammate does this one time:
  - Claude Code: start it in the top folder of the repository, and trust the folder.
  - Codex: trust the project. Then select "Trust all and continue" below "Hooks need review".
  - Pi: start it in the top folder of the repository, and trust the project.
  - Antigravity: the CLI (agy) needs no step. The Antigravity app loads the hooks only after you trust the folder.
In Claude Code, Pi, and Antigravity, a usual session now cannot change code: it gives the work to a worker.
A CI job or a cloud session that must write code needs the environment variable AGENT_ROLE=worker.
TEXT
        if [ "$codex_changed" = yes ]; then
            printf '\nThe Codex hook entries are new or changed: each teammate trusts them one time. Later updates of guard.sh and guard.py need no new trust.\n'
        fi
        if [ "$new_agents" = yes ]; then
            printf '\nGive this sentence to an agent: "Read this repository and complete the section '\''About this project'\'' in AGENTS.md."\n'
            printf 'In Claude Code and Pi, a worker must make this change: the guard refuses AGENTS.md for your usual session.\n'
        fi
        printf '\nNext step: Examine the changes and commit them. To update later, run the same command again.\n'
    fi
    [ -z "$failed" ] || exit 1
    exit 0
}

# remove_old_copy <copy of guard.py> <files with entries...>: the copies of versions 1.2 to 1.4 (ADR-41).
# Delete a copy only if it is ours and no entry names it. If an entry still names it, update it.
remove_old_copy() {
    copy=$1
    shift
    [ -e "$copy" ] || return 0
    case "$copy" in
        .pi/*) pattern='".pi", "claude-code-setup"' ;;
        *) pattern=$copy ;;
    esac
    if grep -Fq "$pattern" "$@" 2>/dev/null; then
        install_hook "$copy"
    elif is_ours "$copy"; then
        if rm -f "$copy"; then
            add_removed "$copy (the old copy of the guard)"
            rmdir "${copy%/*}" 2>/dev/null
        else
            add_failed "$copy (cannot delete the old copy)"
        fi
    fi
}

# show_results: the lists at the end of each installation.
show_results() {
    [ -z "$installed" ] || printf '\nInstalled:%s\n' "$installed"
    [ -z "$removed" ] || printf '\nRemoved:%s\n' "$removed"
    [ -z "$skipped" ] || printf '\nSkipped (file exists, not changed):%s\n' "$skipped"
    [ -z "$failed" ] || printf '\nFailed:%s\n' "$failed" >&2
    if [ "$complete$installed$removed$skipped$failed" = yes ]; then
        printf 'Everything is up to date.\n'
    fi
}

# ---- Uninstall (ADR-39) ----
# Each step is a function that finds its files and then calls do_step. The summary (phase=plan) and the work (phase=work) use the same functions.

add_removed() { removed="$removed
  $1"; }
add_kept() { [ "$phase" = work ] || kept="$kept
  $1"; }

# short <path>: with ~ for the home folder.
short() {
    case "$1" in
        "$HOME"/*) printf '~%s' "${1#"$HOME"}" ;;
        *) printf '%s' "$1" ;;
    esac
}

# is_ours <file>: examine the contents, not only the name. These texts are in all versions since 1.0.
is_ours() {
    [ -f "$1" ] || return 1
    case "${1##*/}" in
        guard.py) sign='It is a guard against drift, not a security boundary.' ;;
        guard.sh) sign="# Part of inadarei's Claude Code Setup. Starts guard.py" ;;
        update_check.py) sign='if a newer version of claude-code-setup exists' ;;
        workers.py) sign='Worker cleanup in Herdr for claude-code-setup' ;;
        claude-code-setup.rules) sign='# Command rules of claude-code-setup.' ;;
        worker.config.toml) sign='# Codex settings for a worker of claude-code-setup.' ;;
        *.ts) sign='// Part of claude-code-setup.' ;;
        update-check.json*) sign='"latest"' ;;
        workers-told-*.json) sign='"told"' ;;
        workers-*.json) sign='"events"' ;;
        workers-*.lock)
            [ ! -s "$1" ]
            return
            ;;
        workers.log)
            head -n 1 "$1" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} (kept|removed|refresh failed)'
            return
            ;;
        machines.json*) sign='"machines"' ;;
        version)
            grep -Eqx '[0-9]+\.[0-9]+' "$1"
            return
            ;;
        *) return 1 ;;
    esac
    head -n 5 "$1" | grep -Fq -- "$sign"
}

# new_step: forget the previous step.
new_step() {
    edit_kind=""
    edit_file=""
    edit_text=""
    scripts=""
    deletes=""
    renames=""
    rename_title='Rename to a backup'
    rename_note=' (with all your changes in it)'
    folder=""
    notes=""
    blocked=""
}

# take <file>: delete this file in the step, if it is there and ours.
take() {
    if is_ours "$1"; then
        deletes="$deletes$1
"
    elif [ -e "$1" ] || [ -L "$1" ]; then
        add_kept "$(short "$1") (not our file)"
        return 1
    fi
}

# take_script <script>: as take, and its entry goes too, also if the script is missing.
take_script() {
    if take "$1" || [ ! -e "$1" ]; then
        scripts="$scripts$1
"
    fi
}

# take_folder <folder>: our files in one of our claude-code-setup folders, and the folder if nothing else is in it.
take_folder() {
    [ -d "$1" ] || return 0
    folder="$1"
    for f in "$1"/* "$1"/.[!.]*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        take "$f" || folder=""
    done
    [ ! -L "$1" ] || folder=""
}

# not_changed <file> <script name>: a file that we never change must not start a script that we delete.
not_changed() {
    case "$deletes" in *"/$2"*) ;; *) return 0 ;; esac
    if grep -q "hooks/$2" "$1" 2>/dev/null; then
        blocked="$(short "$1") names $2, and the uninstaller never changes this file. Delete that entry first"
    fi
}

# edit <kind> <file>: find what to remove from a settings file. Use it after take_script.
edit() {
    edit_kind="$1"
    edit_file="$2"
    if [ -e "$2" ] && [ ! -f "$2" ]; then
        blocked="$(short "$2") is not a regular file"
        return
    fi
    edit_text=$(change check 2>&1)
    case $? in
        0) edit_text="" ;;
        10) ;;
        11)
            edit_text=""
            renames="$2"
            rename_title=Delete
            rename_note=' (it contains only our instructions; we make a backup)'
            ;;
        *)
            blocked="$edit_text"
            edit_text=""
            ;;
    esac
}

# change check|write: the Python program, for the settings file of the step.
change() {
    set -- "$1" "$edit_kind" "$edit_file"
    while IFS= read -r f; do
        [ -z "$f" ] || set -- "$@" "$f"
    done <<LIST
$scripts
LIST
    python3 -I "$tmp_dir/merge.py" remove "$@" </dev/null
}

# show_list <title> <files> [note]
show_list() {
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        link=""
        [ ! -L "$f" ] || link=" (a symbolic link: only the link goes, its target stays)"
        printf '  %s: %s%s%s\n' "$1" "$(short "$f")" "$3" "$link"
    done <<LIST
$2
LIST
}

# remove_files <files>: stop at the first failure, because the next file can be necessary for this one.
remove_files() {
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if ! rm -f "$f"; then
            add_failed "$(short "$f") (cannot delete it; the remaining files of this step stay)"
            return 1
        fi
        add_removed "$(short "$f")"
    done <<LIST
$1
LIST
}

rename_files() {
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if ! make_backup "$f"; then
            add_failed "$(short "$f") (cannot make a backup; file not changed)"
        elif ! rm -f "$f"; then
            add_failed "$(short "$f") (cannot delete it; file not changed; backup: $(short "$backup"))"
        else
            add_removed "$(short "$f") (backup: $(short "$backup"))"
        fi
    done <<LIST
$renames
LIST
}

# do_step <title>: show the step. In the second phase, also ask and do it.
do_step() {
    [ -n "$edit_text$deletes$renames$folder$blocked" ] || return 0
    if [ -n "$blocked" ]; then
        if [ "$phase" = plan ]; then
            impossible="$impossible
  $1: $blocked"
        else
            add_failed "$1 (nothing is changed in this step: $blocked)"
        fi
        return 0
    fi
    steps=$((steps + 1))
    printf '\n%s. %s\n' "$steps" "$1"
    if [ -n "$edit_text" ]; then
        printf '  Change: %s. Remove from it:\n%s\n' "$(short "$edit_file")" "$edit_text"
    fi
    show_list 'Delete' "$deletes" ''
    [ -z "$folder" ] || printf '  Delete: %s/ (the empty folder)\n' "$(short "$folder")"
    show_list "$rename_title" "$renames" "$rename_note"
    [ -z "$notes" ] || printf '  %s\n' "$notes"
    [ "$phase" = work ] || return 0

    if ! confirm "Should I do this step"; then
        skipped="$skipped
  $1"
        return 0
    fi
    # Settings first: an entry of version 1.5 or earlier without its script blocks all tools.
    if [ -n "$edit_text" ]; then
        if ! make_backup "$edit_file"; then
            add_failed "$1 (cannot make a backup of $(short "$edit_file"); nothing is changed in this step)"
            return 0
        fi
        if ! change write; then
            add_failed "$1 (cannot write $(short "$edit_file"); nothing is changed in this step)"
            return 0
        fi
        add_removed "Our parts of $(short "$edit_file") (backup: $(short "$backup"))"
    fi
    remove_files "$deletes" || return 0
    if [ -n "$folder" ]; then
        if rmdir "$folder"; then
            add_removed "$(short "$folder")/"
        else
            add_failed "$(short "$folder")/ (cannot delete the folder)"
        fi
    fi
    rename_files
}

# instructions_step <tool> <file>
instructions_step() {
    new_step
    instructions_kind "$2"
    if [ "$kind" = old ] || grep -Fq 'inadarei-claude-code-setup: ' "$2" 2>/dev/null; then
        edit "$kind" "$2"
    elif [ -e "$2" ] || [ -L "$2" ]; then
        add_kept "$(short "$2") (it does not contain our instructions)"
    fi
    if [ -n "$edit_text$renames" ]; then
        for f in "$2".backup.*; do
            [ ! -e "$f" ] || notes="Earlier backups are adjacent to it (${2##*/}.backup.*). They can be out of date, so we do not use them."
        done
    fi
    do_step "$1: instructions"
}

# rules_step <settings file>
rules_step() {
    new_step
    edit deny "$1"
    notes='You possibly had some of these rules before the installation. Then answer "no", or add them again.'
    do_step 'Claude Code: "never read" rules'
}

# pi_files <folder of the extensions> <folder of our files>: the extension is first. Without guard.py, the one of version 1.5 or earlier blocks all tools.
pi_files() {
    new_step
    for f in "$1/inadarei-claude-code-setup.ts" "$1/claude-code-setup.ts"; do
        if ! take "$f" && grep -q 'guard\.py\|guard\.sh' "$f" 2>/dev/null; then
            blocked="$(short "$f") is not our file, but it names our guard. Delete it first"
        fi
    done
    take_folder "$2"
    do_step "Pi: guard$3"
}

home_steps() {
    # Version 1.0 had two "ask first" rules, and its guard.py did not ask. With a later guard.py, such rules belong to the user.
    if [ "$phase" = plan ] && is_ours "$claude_dir/hooks/guard.py" && ! grep -q ASK_FIRST "$claude_dir/hooks/guard.py"; then
        version_1_0=yes
    fi
    new_step
    take_script "$claude_dir/hooks/guard.py"
    take_script "$claude_dir/hooks/update_check.py"
    take_script "$claude_dir/hooks/workers.py"
    scripts="$scripts$claude_dir/claude-code-setup/guard.sh
" # take_folder deletes it
    take_folder "$claude_dir/claude-code-setup"
    edit hooks "$claude_dir/settings.json"
    not_changed "$claude_dir/settings.local.json" guard.py
    not_changed "$claude_dir/settings.local.json" update_check.py
    not_changed "$claude_dir/settings.local.json" workers.py
    do_step "Claude Code: guard, update check, and worker cleanup"
    rules_step "$claude_dir/settings.json"
    new_step
    if [ "$version_1_0" = yes ]; then
        edit ask "$claude_dir/settings.json"
        notes='You possibly had these rules before the installation. Without them, Claude Code does not always ask before these commands.'
        do_step 'Claude Code: "ask first" rules of version 1.0'
    fi
    new_step
    edit teams "$claude_dir/settings.json"
    notes='You possibly had this variable before the installation. Then answer "no".'
    do_step "Claude Code: agent teams variable"
    instructions_step "Claude Code" "$claude_dir/CLAUDE.md"

    new_step
    take_script "$codex_dir/hooks/guard.py"
    take_script "$codex_dir/hooks/update_check.py"
    take "$codex_dir/rules/claude-code-setup.rules"
    scripts="$scripts$codex_dir/claude-code-setup/guard.sh
"
    take_folder "$codex_dir/claude-code-setup"
    edit codex "$codex_dir/config.toml"
    not_changed "$codex_dir/hooks.json" guard.py
    not_changed "$codex_dir/hooks.json" update_check.py
    worker="$codex_dir/worker.config.toml"
    if is_ours "$worker"; then
        renames="$worker"
    elif [ -e "$worker" ] || [ -L "$worker" ]; then
        add_kept "$(short "$worker") (not our file)"
    fi
    do_step "Codex: lead profile, guard, update check, rules, and worker settings"
    instructions_step "Codex" "$codex_dir/AGENTS.md"

    pi_files "$pi_dir/extensions" "$pi_dir/claude-code-setup" " and update check"
    instructions_step "Pi" "$pi_dir/AGENTS.md"
    # The hook set first, so no entry names a deleted script (ADR-44).
    new_step
    take_folder "$gemini_dir/config/claude-code-setup"
    edit agy "$gemini_dir/config/hooks.json"
    do_step "Antigravity: guard and update check"
    instructions_step "Antigravity" "$gemini_dir/config/AGENTS.md"
    instructions_step "Grok" "$grok_dir/AGENTS.md"
}

# launcher_used <files...>: true if one of the files starts our launcher of the guard (ADR-41).
launcher_used() { grep -Fq '.claude-code-setup/guard.sh' "$@" 2>/dev/null; }

project_steps() {
    launcher=".claude-code-setup/guard.sh
" # the entries go in the steps of each tool. The launcher goes in the last step.
    new_step
    take_script .claude/hooks/guard.py # versions 1.2 to 1.4
    scripts="$scripts$launcher"
    edit hooks .claude/settings.json
    not_changed .claude/settings.local.json guard.py
    do_step "Claude Code: guard"
    rules_step .claude/settings.json
    new_step
    take_script .codex/hooks/guard.py
    scripts="$scripts$launcher"
    take .codex/rules/claude-code-setup.rules
    edit hooks .codex/hooks.json
    not_changed .codex/config.toml guard.py
    do_step "Codex: guard and rules"
    pi_files .pi/extensions .pi/claude-code-setup ""
    new_step
    edit agy .agents/hooks.json
    do_step "Antigravity: guard"
    new_step
    take_folder .claude-code-setup
    if launcher_used .claude/settings.local.json .codex/config.toml; then
        blocked=".claude/settings.local.json or .codex/config.toml starts .claude-code-setup/guard.sh, and the uninstaller never changes these files. Delete that entry first"
    elif [ "$phase" = work ] && launcher_used .claude/settings.json .codex/hooks.json .agents/hooks.json .pi/extensions/*.ts; then
        [ -z "$deletes" ] || skipped="$skipped
  The shared guard (an entry of an earlier step still uses it)"
        deletes=""
        folder=""
    fi
    do_step "The shared guard"
    new_step
    instructions_kind AGENTS.md
    edit agents AGENTS.md
    notes='The other text stays, also the section "About this project".'
    do_step "Instructions"
}

all_steps() { if [ "$project" = yes ]; then project_steps; else home_steps; fi; }

# other_place: say if the setup is also in the other place. Nothing is changed there.
other_place() {
    if [ "$project" = yes ]; then
        for f in "$claude_dir/hooks/guard.py" "$codex_dir/hooks/guard.py" "$pi_dir/claude-code-setup/guard.py" "$gemini_dir/config/claude-code-setup/guard.py"; do
            if is_ours "$f"; then
                printf '\nThe setup is also in your home folder. It is not changed. To remove it, use --uninstall without --project.\n'
                return
            fi
        done
        return
    fi
    top=$(git rev-parse --show-toplevel 2>/dev/null)
    [ -n "$top" ] && [ "$(cd "$top" && pwd -P)" != "$(cd "$HOME" && pwd -P)" ] || return 0
    for f in "$top/.claude-code-setup/guard.py" "$top/.claude/hooks/guard.py" "$top/.codex/hooks/guard.py" "$top/.pi/claude-code-setup/guard.py"; do
        if is_ours "$f"; then
            printf '\nThe setup is also in the project %s. It is not changed. To remove it, use --project --uninstall there.\n' "$top"
            return
        fi
    done
}

# always_kept: name only the things that are there.
always_kept() {
    if [ "$project" = yes ]; then
        set -- .claude/settings.local.json
        ! grep -Fqx .claude/worktrees/ .gitignore 2>/dev/null || add_kept ".gitignore: the line .claude/worktrees/"
        for f in CLAUDE.md .claude/CLAUDE.md; do
            ! grep -Eq '^@(\.\./|\./)?AGENTS\.md' "$f" 2>/dev/null || add_kept "$f: the import of AGENTS.md"
        done
    else
        set -- "$claude_dir/settings.local.json" "$codex_dir/rules/default.rules"
    fi
    for f in "$@"; do
        [ ! -e "$f" ] || add_kept "$(short "$f") (we never change it)"
    done
    add_kept "All your other settings, hooks, rules, files, and folders"
    add_kept "All backups"
}

# uninstall: does not return.
uninstall() {
    write_merge_script "$tmp_dir/merge.py"
    if [ "$project" = yes ]; then
        out=$(python3 -I "$tmp_dir/merge.py" outside . .claude-code-setup/guard.sh .claude-code-setup/guard.py .claude/hooks/guard.py .claude/settings.json .codex/hooks/guard.py .codex/hooks.json \
            .codex/rules/claude-code-setup.rules .pi/claude-code-setup/guard.py .pi/extensions/inadarei-claude-code-setup.ts .agents/hooks.json AGENTS.md </dev/null)
        if [ -n "$out" ]; then
            warn "Error: these files lead out of the project. Nothing is changed."
            warn "$out"
            exit 1
        fi
    fi
    kept=""
    impossible=""
    version_1_0=no
    steps=0
    phase=plan
    all_steps >"$tmp_dir/summary"
    [ "$project$steps" != yes0 ] || printf 'Project: %s\n' "$(pwd -P)"
    if [ "$steps$impossible" = 0 ]; then
        printf 'Nothing of this setup is installed here. Nothing is changed.\n'
        [ -z "$kept" ] || printf '\nNot changed:%s\n' "$kept"
        other_place
        exit 0
    fi
    always_kept
    from="your system."
    [ "$project" = no ] || from="this project: $(pwd -P)"
    [ "$steps" = 0 ] || printf "\nThis will remove inadarei's Claude Code Setup from %s\nBelow is the overall plan for everything staged to be removed.\nYou will get a chance to confirm individual steps.\n%s\n" "$from" "$(cat "$tmp_dir/summary")"
    [ -z "$impossible" ] || printf '\nThese steps are not possible now, and change nothing:%s\n' "$impossible"
    printf '\nThis stays:%s\n' "$kept"
    if [ "$steps" = 0 ]; then
        printf '\nNothing is changed. Correct the problems above, and run the command again.\n'
        exit 1
    fi
    printf '\nWe make a backup of each file before we change or rename it, and of each instructions file before we delete it.\n'
    printf '\nBefore you continue, close all open Claude Code, Codex, Pi, and Antigravity sessions. An open session can still call a deleted script. With an entry of version 1.5 or earlier, each tool call is then blocked.\n'
    if [ "$have_tty" = no ]; then
        warn ""
        warn "Error: there is no terminal for the questions. Nothing is changed. Run this command in a terminal."
        exit 1
    fi
    if ! confirm "
Please confirm (you will be able to approve/deny individual steps)" y; then
        printf 'Nothing is changed.\n'
        exit 0
    fi

    phase=work
    steps=0
    all_steps
    [ -z "$removed" ] || printf '\nRemoved:%s\n' "$removed"
    [ -z "$skipped" ] || printf '\nKept, because you did not answer "y":%s\n' "$skipped"
    printf '\nNot changed:%s\n' "$kept"
    [ -z "$failed" ] || printf '\nFailed:%s\n' "$failed" >&2
    if [ -n "$removed" ]; then
        if [ "$project" = yes ]; then
            printf '\nNext step: Examine the changes and commit them.\n'
        else
            printf '\nNext step: Start Claude Code, Codex, Pi, and Antigravity again.\n'
        fi
    fi
    [ -z "$failed$skipped" ] || printf '\nTo remove the remaining parts, run the same command again.\n'
    other_place
    [ -z "$failed" ] || exit 1
    exit 0
}

main() {
    project=no
    uninstall=no
    case "$#:$*" in
        0:) ;;
        1:--project) project=yes ;;
        1:--uninstall) uninstall=yes ;;
        2:--project\ --uninstall | 2:--uninstall\ --project)
            project=yes
            uninstall=yes
            ;;
        *) usage "$*" ;;
    esac
    if [ -z "${HOME:-}" ]; then
        warn "Error: HOME is not set."
        exit 1
    fi

    repo_raw="${INSTALLER_REPO_RAW:-https://raw.githubusercontent.com/inadarei/claude-code-setup/main}"
    claude_dir="$HOME/.claude"
    codex_dir="${CODEX_HOME:-$HOME/.codex}"
    gemini_dir="$HOME/.gemini"
    grok_dir="$HOME/.grok"
    pi_dir="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
    # shellcheck disable=SC2088 # Pi also accepts a literal ~ in this variable
    case "$pi_dir" in "~/"*) pi_dir="$HOME/${pi_dir#??}" ;; esac
    installed=""
    skipped=""
    failed=""
    complete=yes # no: a part is not installed, because a command is missing
    hook_added=no
    codex_added=no
    codex_trust=no
    pi_added=no
    agy_added=no
    removed=""
    backup_dir=""
    old_done=no # yes: fetch_old has tried
    old_sentence='This file provides global guidance to coding agents'

    if [ "$uninstall" = yes ] && ! have_python; then
        warn "Error: the uninstaller needs python3. Nothing is changed. The README gives the manual steps."
        exit 1
    fi
    if [ "$project" = yes ]; then
        find_project
    elif [ "$uninstall" = yes ]; then
        :
    elif [ ! -d "$claude_dir" ] && [ ! -d "$codex_dir" ] &&
        [ ! -d "$gemini_dir" ] && [ ! -d "$grok_dir" ] && [ ! -d "$pi_dir" ]; then
        printf 'No tool folder found. Nothing to install.\n'
        printf 'Looked for:\n  %s\n  %s\n  %s\n  %s\n  %s\n' \
            "$claude_dir" "$codex_dir" "$gemini_dir" "$grok_dir" "$pi_dir"
        exit 0
    fi

    tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/installer.XXXXXX") || {
        warn "Error: cannot make a temporary folder."
        exit 1
    }
    trap 'rm -rf "$tmp_dir"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    # Open the terminal to test it: /dev/tty can look readable without one.
    have_tty=no
    if (exec 3<>/dev/tty) 2>/dev/null; then
        exec 3<>/dev/tty
        have_tty=yes
    fi

    [ "$uninstall" = no ] || uninstall

    agents="$tmp_dir/AGENTS.md"
    fetch AGENTS.md "$agents"
    [ "$project" = no ] || install_project

    if [ -d "$claude_dir" ]; then
        install_instructions "$claude_dir/CLAUDE.md"
        install_claude_settings
    fi
    if [ -d "$codex_dir" ]; then
        failed_before="$failed"
        install_instructions "$codex_dir/AGENTS.md"
        install_codex_settings "$failed_before"
    fi
    if [ -d "$gemini_dir" ]; then
        if [ -d "$gemini_dir/config" ] || [ ! -s "$agents" ] ||
            mkdir "$gemini_dir/config"; then
            failed_before="$failed"
            install_instructions "$gemini_dir/config/AGENTS.md"
            install_agy_hooks "$failed_before"
        else
            add_failed "$gemini_dir/config/AGENTS.md (cannot make the folder)"
        fi
    fi
    if [ -d "$grok_dir" ]; then
        install_instructions "$grok_dir/AGENTS.md"
    fi

    if [ -d "$pi_dir" ]; then
        failed_before="$failed"
        install_instructions "$pi_dir/AGENTS.md"
        install_pi_extension "$failed_before"
    fi

    show_results
    if [ "$hook_added" = yes ]; then
        printf '\nOpen Claude Code sessions can get the guard hook immediately.\n'
        printf 'To remove it, run the installer with --uninstall.\n'
    fi
    if [ "$codex_trust" = yes ]; then
        printf '\nManual step for Codex: start codex one time. It shows "Hooks need review". Select "Trust all and continue".\n'
        printf 'Until then, the new hooks do not run, and a worker stops at this question.\n'
    fi
    if [ "$codex_added" = yes ]; then
        printf '\nStart Codex again to use the new settings. To remove them, run the installer with --uninstall.\n'
    fi
    if [ "$pi_added" = yes ]; then
        printf '\nManual step for Pi: start pi again, or enter /reload in each open session. To remove the extension, run the installer with --uninstall.\n'
    fi
    if [ "$agy_added" = yes ]; then
        printf '\nStart Antigravity again to use the hooks. To remove them, run the installer with --uninstall.\n'
    fi
    if [ -e "$pi_dir/AGENTS.override.md" ]; then
        printf '\nWarning: Pi reads %s and ignores our AGENTS.md. The installer does not change that file.\n' "$pi_dir/AGENTS.override.md"
    fi
    [ -z "$failed" ] || exit 1
    exit 0
}

main "$@"
