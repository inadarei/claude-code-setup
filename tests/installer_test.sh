#!/bin/sh
# Tests for installer.sh. HOME and CODEX_HOME are always temporary folders.
# TEST_SH selects the shell that runs the installer (default: sh).
# tests/cases.sh runs the cases in parallel. See docs/testing.md.
# Each case is a subshell, so that its variables and functions do not go to other cases.
# shellcheck disable=SC2030,SC2031,SC2329

ROOT=$(cd "$(dirname "$0")/.." && pwd) || exit 1
TEST_SH="${TEST_SH:-sh}"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/installer-test.XXXXXX") || exit 1
trap 'chmod -R u+rwx "$WORK"; rm -rf "$WORK"' EXIT
PYTHON=$(command -v python3) || {
    printf 'python3 is necessary for the tests.\n' >&2
    exit 1
}
# shellcheck source=tests/cases.sh
. "$ROOT/tests/cases.sh"

# Sources with known content, served through a file:// URL.
SRC="$WORK/src"
mkdir -p "$SRC/hooks" "$SRC/codex" "$SRC/pi" "$WORK/stub"
cp "$ROOT/codex/worker.config.toml" "$ROOT/codex/claude-code-setup.rules" "$SRC/codex/"
# A codex command that accepts each file. One case uses the real command.
REAL_PATH="$PATH"
cat >"$WORK/stub/codex" <<'STUB'
#!/bin/sh
[ "$1" = features ] && echo 'network_proxy  experimental  true'
exit 0
STUB
chmod +x "$WORK/stub/codex"
PATH="$WORK/stub:$PATH"
cp "$ROOT/pi/inadarei-claude-code-setup.ts" "$SRC/pi/"
printf '# new guard\n' >"$SRC/hooks/guard.py"
cp "$ROOT/hooks/guard.sh" "$SRC/hooks/"
printf '# new check\n' >"$SRC/hooks/update_check.py"
printf '# new workers\n' >"$SRC/hooks/workers.py"
printf '1.1\n' >"$SRC/VERSION"
printf 'new agents\n' >"$SRC/AGENTS.md"
freeze "$SRC" "$WORK/stub"

# run.py tty <answers> <command>: run in a new pty. Send one answer per prompt.
#   Answers are separated by commas. An empty answer is Enter only. EOF is the end of the input.
# run.py notty <command>: run in a new session without a terminal.
cat >"$WORK/run.py" <<'PY'
import os, pty, re, signal, subprocess, sys

signal.alarm(120)  # only for a run that hangs: with a high load, a run is slow
if sys.argv[1] == "notty":
    sys.exit(subprocess.call(sys.argv[2:], start_new_session=True))

answers = sys.argv[2].split(",")
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[3], sys.argv[3:])
out = b""
sent = 0
while True:
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    out += data
    while out.count(b"[N/y] ") + out.count(b"[Y/n] ") > sent:
        answer = answers[sent] if sent < len(answers) else ""
        os.write(fd, b"\x04" if answer == "EOF" else answer.encode() + b"\n")
        sent += 1
_, status = os.waitpid(pid, 0)
# With a high load, the terminal of macOS sometimes sends \r\r\n for one \n.
sys.stdout.write(re.sub("\r+\n", "\n", out.decode()))
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 99)
PY
freeze "$WORK/run.py"

case_start() {
    URL="file://$SRC"
    CODEX="$H/.codex"
    PIDIR=""
    RUN_PATH="$PATH"
}

# run <run.py arguments>: sets OUT and STATUS.
run() {
    OUT=$(env HOME="$H" CODEX_HOME="$CODEX" PI_CODING_AGENT_DIR="$PIDIR" INSTALLER_REPO_RAW="$URL" \
        TMPDIR="$CASE_TMP" PATH="$RUN_PATH" PYTHONDONTWRITEBYTECODE=1 \
        "$PYTHON" "$WORK/run.py" "$@" 2>&1)
    STATUS=$?
}
run_tty() { run tty "$1" "$TEST_SH" "$ROOT/installer.sh"; }
run_notty() { run notty "$TEST_SH" "$ROOT/installer.sh"; }

status_is() { [ "$STATUS" -eq "$1" ]; }
out_has() { case "$OUT" in *"$1"*) true ;; *) false ;; esac; }
out_lacks() { ! out_has "$1"; }
no_diff() { out_lacks '@@' && out_lacks '+++' && out_lacks '--- '; }
content_is() { [ -f "$1" ] && [ "$(cat "$1")" = "$2" ]; }
missing() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
home_is_empty() { [ -z "$(ls -A "$H")" ]; }
backup_count() { # <file> <count>
    set -- "$2" "$1".backup.*
    want="$1"
    shift
    [ -e "$1" ] || shift
    [ "$#" -eq "$want" ]
}
some_backup_is() { # <file> <content>
    for b in "$1".backup.*; do
        content_is "$b" "$2" && return 0
    done
    return 1
}
# The questions about a new file, with the reason (ADR-47).
UNSURE='it is not certain which lines are from claude-code-setup and which are yours'
DAMAGED='the two marker comments of inadarei-claude-code-setup are damaged'
NODOWNLOAD='it has instructions of an earlier version, and the download of the old text for the comparison failed'
NOTUTF8='the file is not UTF-8 text'
question_for() { # <file> <reason>
    if [ -L "$1" ]; then
        target=$("$PYTHON" -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1")
        target="~${target#"$H"}"
        printf '%s' "~${1#"$H"} is a link to $target: $2. Should I back up and replace $target (the link stays) [N/y] "
    else
        printf '%s' "$1: $2. Should I move it to a backup and install a new one [N/y] "
    fi
}
# fake_python <lines of case>: a python3 that fails for some calls. The words are: action, kind or source, file.
fake_python() {
    mkdir "$H/bin"
    # shellcheck disable=SC2016 # the new script expands the variables
    printf '#!/bin/sh\ncase "$3 $4 $5" in\n%s\nesac\nexec "%s" "$@"\n' "$1" "$PYTHON" >"$H/bin/python3"
    chmod +x "$H/bin/python3"
    RUN_PATH="$H/bin:$PATH"
}
# damaged_file <file>: a file with damaged markers, and a copy of it.
damaged_file() {
    mkdir -p "$(dirname "$1")"
    printf 'text\n%s\n' "$BLOCKSTART" >"$1"
    cp "$1" "$H/old.md"
}
# check_reset <file> <copy of the old file> <start of the backup name> <reason> [content]: the user accepted a new file.
check_reset() {
    old_copy=$2
    file=$1
    reason=$4
    content=${5:-$BLOCK}
    set -- "$3".backup.*
    check 'yes: exit 0' status_is 0
    check 'yes: the question gives the reason' out_has "$(question_for "$file" "$reason")"
    check 'yes: the file of a first installation' content_is "$file" "$content"
    check 'yes: one backup' [ "$#" -eq 1 ]
    check 'yes: the backup is the old file' cmp -s "$1" "$old_copy"
    check 'yes: the summary names the backup' out_has "  $file (new file; backup: ${1#"${P:+$P/}"})
    Copy your own lines from the backup to the end of the new file."
    check 'yes: no failure' out_lacks 'Failed:'
    for text in 'Move the file away' 'Correct them' 'Try again later' 'Save it as'; do
        check "yes: no manual solution: $text" out_lacks "$text"
    done
}
tmp_is_clean() { [ -z "$(ls -A "$CASE_TMP")" ]; }

BLOCKSTART='<!-- inadarei-claude-code-setup: start -->'
BLOCKEND='<!-- inadarei-claude-code-setup: end -->'
# block_of <text>: our block, with the comment that has a code of 4 characters for each line (ADR-40).
block_of() {
    "$PYTHON" - "$1" <<'PY'
import base64, hashlib, sys
codes = "".join(base64.b64encode(hashlib.sha256(line.rstrip().encode()).digest()[:3]).decode() for line in sys.argv[1].splitlines() if line.strip())
print("<!-- inadarei-claude-code-setup: start -->\n<!-- Write your own text outside this block. Codes of our lines, for the next update: %s -->\n%s\n<!-- inadarei-claude-code-setup: end -->" % (codes, sys.argv[1]))
PY
}
BLOCK=$(block_of 'new agents')
PLAINBLOCK="$BLOCKSTART
new agents
$BLOCKEND" # as from version 1.2 and 1.3 in a project, and without python3
# The old versions are adjacent to the source, as the tags are adjacent to main. "now" is this checkout.
mkdir "$WORK/now"
cp -R "$ROOT/hooks" "$ROOT/codex" "$ROOT/pi" "$ROOT/AGENTS.md" "$ROOT/VERSION" "$WORK/now/"
OLD=yes
for version in prototype-1 prototype-2 v1.0 v1.1 v1.2 v1.3 v1.4 v1.5; do
    mkdir "$WORK/$version"
    if ! git -C "$ROOT" archive "$version" 2>/dev/null | tar -xf - -C "$WORK/$version" 2>/dev/null; then
        printf 'This clone does not have the tag %s: the tests of old versions do not run.\n' "$version"
        OLD=no
    fi
done
freeze "$WORK/now" "$WORK"/prototype-* "$WORK"/v1.*
NEWGUARD='# new guard'
UPTODATE='Everything is up to date.'

# The rules for secrets, as a JSON list, in the order of the installer.
# shellcheck disable=SC2089 # the quotes are part of the JSON
SECRETS='["Read(~/.gnupg/**)", "Read(~/.aws/**)", "Read(~/.azure/**)", "Read(~/.config/gcloud/**)", "Read(~/.config/gh/**)", "Read(~/.kube/**)", "Read(~/Library/Keychains/**)", "Read(~/.netrc)", "Read(~/.npmrc)", "Read(~/.pypirc)", "Read(~/.git-credentials)", "Read(~/.docker/config.json)", "Read(//**/.env)", "Read(//**/.env.local)", "Read(//**/.env.production)"]'
# shellcheck disable=SC2090
export SECRETS

# The entry of the update check, as JSON.
# shellcheck disable=SC2016,SC2089 # Claude Code expands the variable; the quotes are part of the JSON
UPDATE='{"matcher": "startup|resume", "hooks": [{"type": "command", "command": "python3 \"$HOME/.claude/hooks/update_check.py\"", "timeout": 10}]}'
# shellcheck disable=SC2090
export UPDATE
# The entry of the worker cleanup (ADR-45), as JSON.
# shellcheck disable=SC2016,SC2089 # Claude Code expands the variable; the quotes are part of the JSON
WORKERS='{"hooks": [{"type": "command", "command": "python3 \"$HOME/.claude/hooks/workers.py\" hook", "timeout": 5}]}'
# shellcheck disable=SC2090
export WORKERS

# The entries of guard.sh, as JSON: launcher_entry <path in quotes> <tool> <yes for a project> [start]
launcher_entry() {
    "$PYTHON" - "$@" <<'PY'
import json, sys
path, tool, project = sys.argv[1:4]
command, matcher = "sh %s %s || exit 0" % (path, tool), "*" if tool == "codex" else "Bash|Read|Grep|Glob|Edit|Write|MultiEdit|NotebookEdit|Agent|Task|Workflow"
if sys.argv[4:]:
    matcher, warning = "startup|resume", ('{"systemMessage": "inadarei\\u0027s Claude Code Setup: the guard is off, because guard.sh is missing or damaged. Agents can change code and push without the usual limits. '
        'Repair: curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh%s"}' % (" -s -- --project" if project == "yes" else ""))
    command = "sh %s %s start | grep . || printf '%%s\\n' '%s'" % (path, tool, warning)
print(json.dumps({"matcher": matcher, "hooks": [{"type": "command", "command": command, "timeout": 10}]}))
PY
}
# shellcheck disable=SC2016 # Claude Code expands the variable
GUARD=$(launcher_entry '"$HOME/.claude/claude-code-setup/guard.sh"' claude no)
# shellcheck disable=SC2016
START=$(launcher_entry '"$HOME/.claude/claude-code-setup/guard.sh"' claude no start)
# shellcheck disable=SC2016,SC2089 # Claude Code and the shell expand these; the quotes are part of the JSON
PROJECT_ENTRIES="{\"claude\": [$(launcher_entry '"${CLAUDE_PROJECT_DIR}/.claude-code-setup/guard.sh"' claude yes), $(launcher_entry '"${CLAUDE_PROJECT_DIR}/.claude-code-setup/guard.sh"' claude yes start)],
\"codex\": [$(launcher_entry '"$(git rev-parse --show-toplevel)/.claude-code-setup/guard.sh"' codex yes), $(launcher_entry '"$(git rev-parse --show-toplevel)/.claude-code-setup/guard.sh"' codex yes start)]}"
# shellcheck disable=SC2090
export GUARD START PROJECT_ENTRIES

# hook_ok <settings.json>: exactly one guard entry, the last one, with all values. Also the start check, and no old entry.
hook_ok() {
    "$PYTHON" - "$1" <<'PY'
import json, os, sys
hooks = json.load(open(sys.argv[1]))["hooks"]
entries, text = hooks["PreToolUse"], json.dumps(hooks)
sys.exit(not (entries[-1] == json.loads(os.environ["GUARD"]) and text.count("guard.sh\\\" claude") == 2 and json.loads(os.environ["START"]) in hooks["SessionStart"] and "guard.py" not in text and "onFailure" not in text))
PY
}
# others_kept <old> <new>: the new file without our entries is the old file,
# with the same order of keys and of hooks.
others_kept() {
    "$PYTHON" - "$1" "$2" <<'PY'
import json, os, sys
old, new = (json.load(open(f)) for f in sys.argv[1:])
new["hooks"]["PreToolUse"].pop()
if [new["hooks"]["SessionStart"].pop() for _ in range(2)] != [json.loads(os.environ[n]) for n in ("UPDATE", "START")]:
    sys.exit(1)
if new["hooks"]["UserPromptSubmit"].pop() != json.loads(os.environ["WORKERS"]):
    sys.exit(1)
if new.pop("permissions") != {"deny": json.loads(os.environ["SECRETS"])} or new.pop("env") != {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"}:
    sys.exit(1)
for name in ("PreToolUse", "SessionStart", "UserPromptSubmit"):
    if name not in old.get("hooks", {}) and not new["hooks"][name]:
        del new["hooks"][name]
if "hooks" not in old and not new["hooks"]:
    del new["hooks"]
sys.exit(json.dumps(old) != json.dumps(new))
PY
}
OLDSET='{"theme": "dark", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "s"}]}], "PreToolUse": [{"hooks": [{"type": "command", "command": "p"}]}]}, "model": "opus"}'

begin 'no tool folders'; (
run_notty
check 'exit 0' status_is 0
check 'tells the user' out_has 'No tool folder found'
check 'writes nothing' home_is_empty
end) 2>&1 | collect &

begin 'Claude Code only: fresh install'; (
mkdir "$H/.claude"
run_notty
check 'exit 0' status_is 0
check 'CLAUDE.md' content_is "$H/.claude/CLAUDE.md" "$BLOCK"
check 'no settings.local.json' missing "$H/.claude/settings.local.json"
check 'no bypassPermissions line' out_lacks 'bypassPermissions'
check 'no question' out_lacks '[N/y]'
check 'no backup' backup_count "$H/.claude/CLAUDE.md" 0
check 'no .codex' missing "$H/.codex"
check 'no .gemini' missing "$H/.gemini"
check 'no .grok' missing "$H/.grok"
check 'temporary files removed' tmp_is_clean
end) 2>&1 | collect &

begin 'Codex only, with CODEX_HOME'; (
CODEX="$H/custom codex"
mkdir "$CODEX"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$CODEX/AGENTS.md" "$BLOCK"
check 'no .claude' missing "$H/.claude"
check 'no bypassPermissions line' out_lacks 'bypassPermissions'
end) 2>&1 | collect &

begin 'Codex only, default folder'; (
CODEX=""
mkdir "$H/.codex"
run_notty
check 'AGENTS.md' content_is "$H/.codex/AGENTS.md" "$BLOCK"
end) 2>&1 | collect &

begin 'Antigravity only: makes the config folder'; (
mkdir "$H/.gemini"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$H/.gemini/config/AGENTS.md" "$BLOCK"
end) 2>&1 | collect &

begin 'Grok only'; (
mkdir "$H/.grok"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$H/.grok/AGENTS.md" "$BLOCK"
end) 2>&1 | collect &

begin 'all tools'; (
mkdir "$H/.claude" "$H/.codex" "$H/.gemini" "$H/.grok"
run_notty
check 'exit 0' status_is 0
for f in .claude/CLAUDE.md .codex/AGENTS.md .gemini/config/AGENTS.md .grok/AGENTS.md; do
    check "$f" content_is "$H/$f" "$BLOCK"
done
end) 2>&1 | collect &

for answer in '' n N EOF; do
    begin "existing file, answer '$answer': skip"; (
    mkdir "$H/.grok"
    printf 'old\n' >"$H/.grok/AGENTS.md"
    run_tty "$answer"
    check 'exit 0' status_is 0
    check 'question' out_has '/.grok/AGENTS.md needs one addition:
  - our instructions, in one block at the end of the file
All other text stays. We make a backup first.
Should I add it [N/y]'
    check 'not changed' content_is "$H/.grok/AGENTS.md" old
    check 'no backup' backup_count "$H/.grok/AGENTS.md" 0
    check 'reported' out_has 'Skipped'
    end) 2>&1 | collect &
done

for answer in y Y; do
    begin "existing file, answer '$answer': our block is added"; (
    mkdir "$H/.grok"
    printf 'old\n' >"$H/.grok/AGENTS.md"
    chmod 600 "$H/.grok/AGENTS.md"
    run_tty "$answer"
    check 'exit 0' status_is 0
    check 'added' content_is "$H/.grok/AGENTS.md" "old

$BLOCK"
    check 'one backup' backup_count "$H/.grok/AGENTS.md" 1
    check 'backup content' some_backup_is "$H/.grok/AGENTS.md" old
    for b in "$H/.grok/AGENTS.md" "$H/.grok/AGENTS.md".backup.*; do
        # shellcheck disable=SC2012 # the test controls the file names
        mode=$(ls -l "$b" | cut -c1-10)
        check "permissions of ${b##*/}" [ "$mode" = '-rw-------' ]
    done
    end) 2>&1 | collect &
done

begin 'one answer for each file'; (
mkdir "$H/.claude"
printf 'old a\n' >"$H/.claude/CLAUDE.md"
mkdir "$H/.grok"
printf 'old b\n' >"$H/.grok/AGENTS.md"
run_tty 'y,n'
check 'first file changed' content_is "$H/.claude/CLAUDE.md" "old a

$BLOCK"
check 'second file not changed' content_is "$H/.grok/AGENTS.md" 'old b'
end) 2>&1 | collect &

begin 'settings.local.json is not changed'; (
mkdir "$H/.claude"
printf 'old s\n' >"$H/.claude/settings.local.json"
run_tty 'y,y,y'
check 'not changed' content_is "$H/.claude/settings.local.json" 'old s'
check 'no backup' backup_count "$H/.claude/settings.local.json" 0
check 'no note' out_lacks 'settings.local.json'
end) 2>&1 | collect &

begin 'no terminal: skip the existing file, install the other file'; (
mkdir "$H/.claude"
printf 'old\n' >"$H/.claude/CLAUDE.md"
run_notty
check 'exit 0' status_is 0
check 'not changed' content_is "$H/.claude/CLAUDE.md" old
check 'hook installed' content_is "$H/.claude/hooks/guard.py" "$NEWGUARD"
check 'no question' out_lacks '[N/y]'
end) 2>&1 | collect &

begin 'failed download'; (
URL="file://$WORK/does-not-exist"
mkdir "$H/.claude" "$H/.gemini"
printf 'old\n' >"$H/.claude/CLAUDE.md"
run_tty 'y'
check 'exit 1' status_is 1
check 'not changed' content_is "$H/.claude/CLAUDE.md" old
check 'no new file' missing "$H/.claude/hooks/guard.py"
check 'no config folder' missing "$H/.gemini/config"
check 'no question' out_lacks '[N/y]'
check 'reported' out_has 'download failed'
check 'temporary files removed' tmp_is_clean
end) 2>&1 | collect &

begin 'one failed download does not stop the other file'; (
mkdir "$H/.claude" "$H/partial"
cp "$SRC/AGENTS.md" "$H/partial/"
URL="file://$H/partial"
run_notty
check 'exit 1' status_is 1
check 'CLAUDE.md installed' content_is "$H/.claude/CLAUDE.md" "$BLOCK"
check 'no settings' missing "$H/.claude/settings.json"
end) 2>&1 | collect &

begin 'empty download'; (
mkdir "$H/.grok" "$H/empty"
: >"$H/empty/AGENTS.md"
URL="file://$H/empty"
printf 'old\n' >"$H/.grok/AGENTS.md"
run_tty 'y'
check 'exit 1' status_is 1
check 'not changed' content_is "$H/.grok/AGENTS.md" old
end) 2>&1 | collect &

begin 'a backup does not replace an earlier backup'; (
mkdir "$H/.grok" "$H/bin"
printf '#!/bin/sh\necho 20260101000000\n' >"$H/bin/date"
chmod +x "$H/bin/date"
RUN_PATH="$H/bin:$PATH"
for old in one two three; do
    printf '%s\n' "$old" >"$H/.grok/AGENTS.md"
    run_tty y
done
check 'three backups' backup_count "$H/.grok/AGENTS.md" 3
for old in one two three; do
    check "backup $old" some_backup_is "$H/.grok/AGENTS.md" "$old"
done
end) 2>&1 | collect &

begin 'failed backup: do not overwrite'; (
if [ "$(id -u)" -eq 0 ]; then
    printf '    (not run: root ignores folder permissions)\n'
else
    mkdir "$H/.grok"
    printf 'old\n' >"$H/.grok/AGENTS.md"
    chmod 555 "$H/.grok"
    run_tty y
    check 'exit 1' status_is 1
    check 'not changed' content_is "$H/.grok/AGENTS.md" old
    check 'reported' out_has 'cannot make a backup'
fi
end) 2>&1 | collect &

begin 'symbolic link: write to the target'; (
mkdir "$H/.grok" "$H/dotfiles"
printf 'old\n' >"$H/dotfiles/agents"
ln -s ../dotfiles/agents "$H/.grok/AGENTS.md"
run_tty y
check 'exit 0' status_is 0
check 'link kept' [ -L "$H/.grok/AGENTS.md" ]
check 'target changed' content_is "$H/dotfiles/agents" "old

$BLOCK"
check 'backup content' some_backup_is "$H/.grok/AGENTS.md" old
end) 2>&1 | collect &

begin 'destination is a folder'; (
mkdir -p "$H/.grok/AGENTS.md"
run_tty y
check 'exit 1' status_is 1
check 'reported' out_has 'not a regular file'
end) 2>&1 | collect &

begin 'script piped to sh, with a terminal'; (
mkdir "$H/.claude"
printf 'old a\n' >"$H/.claude/CLAUDE.md"
mkdir "$H/.grok"
printf 'old b\n' >"$H/.grok/AGENTS.md"
# shellcheck disable=SC2016 # the inner shell expands the variables
run tty 'n,y' sh -c 'cat "$1" | "$2"' - "$ROOT/installer.sh" "$TEST_SH"
check 'exit 0' status_is 0
check 'first file not changed' content_is "$H/.claude/CLAUDE.md" 'old a'
check 'second file changed' content_is "$H/.grok/AGENTS.md" "old b

$BLOCK"
check 'backup content' some_backup_is "$H/.grok/AGENTS.md" 'old b'
end) 2>&1 | collect &

begin 'script piped to sh, without a terminal'; (
mkdir "$H/.claude"
printf 'old\n' >"$H/.claude/CLAUDE.md"
# shellcheck disable=SC2016
run notty sh -c 'cat "$1" | "$2"' - "$ROOT/installer.sh" "$TEST_SH"
check 'exit 0' status_is 0
check 'not changed' content_is "$H/.claude/CLAUDE.md" old
check 'hook installed' content_is "$H/.claude/hooks/guard.py" "$NEWGUARD"
end) 2>&1 | collect &

begin 'guard hook: fresh install'; (
mkdir "$H/.claude"
run_notty
check 'exit 0' status_is 0
check 'guard.py' content_is "$H/.claude/hooks/guard.py" "$NEWGUARD"
check 'executable' [ -x "$H/.claude/hooks/guard.py" ]
check 'entry' hook_ok "$H/.claude/settings.json"
check 'immediate effect' out_has 'can get the guard hook immediately'
check 'how to remove' out_has 'To remove it'
cp "$H/.claude/settings.json" "$H/first.json"
run_tty 'n,n,n'
check 'second run: exit 0' status_is 0
check 'second run: no settings question' out_lacks 'needs'
check 'second run: same file' cmp -s "$H/first.json" "$H/.claude/settings.json"
check 'second run: no backup' backup_count "$H/.claude/settings.json" 0
end) 2>&1 | collect &

begin 'guard hook: merge keeps the other settings and hooks'; (
mkdir "$H/.claude"
printf '%s\n' "$OLDSET" >"$H/.claude/settings.json"
printf '%s\n' "$OLDSET" >"$H/old.json"
chmod 600 "$H/.claude/settings.json"
run_tty y
check 'exit 0' status_is 0
check 'summary' out_has '
~/.claude/settings.json needs a few additions:
  - the guard hook: it starts ~/.claude/claude-code-setup/guard.sh. If the guard cannot run, the call continues
  - the start check: a warning when a session starts, if the guard cannot run
  - the update check
  - the worker cleanup in Herdr
  - "never read" rules for secrets
  - the agent teams setting
The file also gets two-space indents: only the layout changes, not the values.
All your existing settings stay. We make a backup first.
Should I add them [N/y] '
check 'no diff' no_diff
check 'entry' hook_ok "$H/.claude/settings.json"
check 'others kept' others_kept "$H/old.json" "$H/.claude/settings.json"
check 'backup content' some_backup_is "$H/.claude/settings.json" "$OLDSET"
# shellcheck disable=SC2012 # the test controls the file name
check 'permissions kept' [ "$(ls -l "$H/.claude/settings.json" | cut -c1-10)" = '-rw-------' ]
cp "$H/.claude/settings.json" "$H/merged.json"
run_tty 'y,y,y'
check 'second run: same file' cmp -s "$H/merged.json" "$H/.claude/settings.json"
check 'second run: one backup' backup_count "$H/.claude/settings.json" 1
end) 2>&1 | collect &

begin 'guard hook: symbolic link stays'; (
mkdir "$H/.claude" "$H/dotfiles"
printf '{}\n' >"$H/dotfiles/settings.json"
ln -s ../dotfiles/settings.json "$H/.claude/settings.json"
run_tty y
check 'link kept' [ -L "$H/.claude/settings.json" ]
check 'entry' hook_ok "$H/dotfiles/settings.json"
end) 2>&1 | collect &

begin 'guard hook: answer no for each question'; (
mkdir -p "$H/.claude/hooks"
printf 'old a\n' >"$H/.claude/CLAUDE.md"
printf '# old guard\n' >"$H/.claude/hooks/guard.py"
printf '%s\n' "$OLDSET" >"$H/.claude/settings.json"
run_tty 'n,n,n,n'
check 'exit 0' status_is 0
check 'CLAUDE.md' content_is "$H/.claude/CLAUDE.md" 'old a'
check 'guard.py is ours: replaced' content_is "$H/.claude/hooks/guard.py" "$NEWGUARD"
check 'settings.json' content_is "$H/.claude/settings.json" "$OLDSET"
check 'no backup' backup_count "$H/.claude/settings.json" 0
end) 2>&1 | collect &

begin 'Claude settings: a value of the user stays'; (
mkdir "$H/.claude"
printf '%s\n' '{"permissions": {"defaultMode": "plan", "allow": ["Bash(brew *)"], "ask": ["Bash(x *)"]}, "env": {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "0", "A": "b"}}' >"$H/.claude/settings.json"
run_tty y
check 'values' "$PYTHON" -c 'import json, os, sys
d = json.load(open(sys.argv[1])); del d["hooks"]
sys.exit(d != {"permissions": {"defaultMode": "plan", "allow": ["Bash(brew *)"], "ask": ["Bash(x *)"], "deny": json.loads(os.environ["SECRETS"])}, "env": {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "0", "A": "b"}})' "$H/.claude/settings.json"
end) 2>&1 | collect &

for bad in '{"a": ' '' '[]' '{"hooks": {"PreToolUse": {}}}' '{"hooks": {"SessionStart": {}}}'; do
    begin "guard hook: settings.json '$bad' is not changed"; (
    mkdir "$H/.claude"
    printf '%s\n' "$bad" >"$H/.claude/settings.json"
    run_tty y
    check 'exit 1' status_is 1
    check 'not changed' content_is "$H/.claude/settings.json" "$bad"
    check 'reported' out_has 'cannot merge the settings safely'
    check 'no question' out_lacks 'needs'
    end) 2>&1 | collect &
done

begin 'guard hook: failed download gives no entry'; (
mkdir "$H/.claude" "$H/partial"
cp "$SRC/AGENTS.md" "$H/partial/"
URL="file://$H/partial"
run_notty
check 'exit 1' status_is 1
check 'no guard.py' missing "$H/.claude/hooks/guard.py"
check 'no settings.json' missing "$H/.claude/settings.json"
end) 2>&1 | collect &

begin 'guard hook: no python3'; (
mkdir "$H/.claude" "$H/bin"
for tool in sh "$TEST_SH" cat chmod cp cmp curl date mkdir mktemp rm; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
RUN_PATH="$H/bin"
run_notty
check 'exit 0' status_is 0
check 'CLAUDE.md' content_is "$H/.claude/CLAUDE.md" "$PLAINBLOCK"
check 'no hooks folder' missing "$H/.claude/hooks"
check 'no settings.json' missing "$H/.claude/settings.json"
check 'says why' out_has 'need python3'
end) 2>&1 | collect &

begin 'identical files: no question and no backup'; (
mkdir -p "$H/.claude" "$H/.codex" "$H/.gemini/config" "$H/.grok"
for f in .claude/CLAUDE.md .codex/AGENTS.md .gemini/config/AGENTS.md .grok/AGENTS.md; do
    printf '%s\n' "$BLOCK" >"$H/$f"
done
run_tty 'y,y,y,y'
check 'exit 0' status_is 0
check 'no question' out_lacks '[N/y]'
for f in .claude/CLAUDE.md .codex/AGENTS.md .gemini/config/AGENTS.md .grok/AGENTS.md; do
    check "no backup of $f" backup_count "$H/$f" 0
done
end) 2>&1 | collect &

# The three files that are fully ours, with old content and a hard link to each.
OURS='.claude/hooks/guard.py .codex/hooks/guard.py .codex/rules/claude-code-setup.rules'
ours_old() {
    mkdir -p "$H/.claude/hooks" "$H/.codex/hooks" "$H/.codex/rules" "$H/hard"
    for f in $OURS; do
        printf '# old\n' >"$H/$f"
        chmod 700 "$H/$f"
        ln "$H/$f" "$H/hard/$(echo "$f" | tr / _)"
    done
}
# only_ours <folder>: there is no backup and no temporary file.
only_ours() {
    for x in "$1"/* "$1"/.[!.]*; do
        case "${x##*/}" in
            guard.py | update_check.py | workers.py | claude-code-setup.rules | '*' | '.[!.]*') ;;
            *) return 1 ;;
        esac
    done
}
ours_stay() {
    for f in $OURS; do
        check "$f stays" content_is "$H/$f" '# old'
        check "$f: no other file" only_ours "$H/${f%/*}"
    done
}

begin 'our files: replaced with no question and no backup'; (
ours_old
run_tty 'n,n,n,n'
check 'exit 0' status_is 0
check 'no question' out_lacks '[N/y]'
check 'Claude guard.py' content_is "$H/.claude/hooks/guard.py" "$NEWGUARD"
check 'Codex guard.py' content_is "$H/.codex/hooks/guard.py" "$NEWGUARD"
check 'rules' cmp -s "$ROOT/codex/claude-code-setup.rules" "$H/.codex/rules/claude-code-setup.rules"
for f in $OURS; do
    check "$f: reported" out_has "$H/$f"
    check "$f: no backup or temporary file" only_ours "$H/${f%/*}"
    # A write into the old file also changes the hard link. A rename does not.
    check "$f: renamed into place" content_is "$H/hard/$(echo "$f" | tr / _)" '# old'
    # shellcheck disable=SC2012 # the test controls the file name
    check "$f: permissions kept" [ "$(ls -l "$H/$f" | cut -c1-10)" = '-rwx------' ]
done
end) 2>&1 | collect &

begin 'our files: a symbolic link stays'; (
mkdir -p "$H/.claude/hooks" "$H/.codex/hooks" "$H/.codex/rules" "$H/dotfiles"
n=0
for f in $OURS; do
    n=$((n + 1))
    printf '# old\n' >"$H/dotfiles/$n"
    ln -s "../../dotfiles/$n" "$H/$f"
done
run_tty 'n,n,n,n'
check 'exit 0' status_is 0
check 'no question' out_lacks '[N/y]'
for f in $OURS; do
    check "$f: link kept" [ -L "$H/$f" ]
done
check 'target 1' content_is "$H/dotfiles/1" "$NEWGUARD"
check 'target 1 executable' [ -x "$H/dotfiles/1" ]
check 'target 2' content_is "$H/dotfiles/2" "$NEWGUARD"
check 'target 3' cmp -s "$ROOT/codex/claude-code-setup.rules" "$H/dotfiles/3"
# shellcheck disable=SC2012 # the test controls the file names
check 'no backup' [ "$(ls -A "$H/dotfiles" | tr '\n' ' ')" = '1 2 3 ' ]
end) 2>&1 | collect &

for bad in '' '<html>error</html>' 'def broken('; do
    begin "our files: downloaded guard.py is '$bad'"; (
    ours_old
    copy_of "$SRC" "$H/bad"
    printf '%s' "$bad" >"$H/bad/hooks/guard.py"
    URL="file://$H/bad"
    run_tty 'y,y,y,y'
    check 'exit 1' status_is 1
    check 'reported' out_has "$H/.claude/hooks/guard.py (download failed"
    ours_stay
    check 'the installed script gets its entry' hook_ok "$H/.claude/settings.json"
    check 'no config.toml' missing "$H/.codex/config.toml"
    check 'Codex reported' out_has "$H/.codex/config.toml (not changed: a download failed)"
    end) 2>&1 | collect &
done

begin 'a guard.py that is not valid Python: fresh install'; (
mkdir "$H/.claude" "$H/.codex"
copy_of "$SRC" "$H/bad"
printf 'def broken(\n' >"$H/bad/hooks/guard.py"
URL="file://$H/bad"
run_notty
check 'exit 1' status_is 1
check 'says why' out_has 'not valid Python'
check 'no Claude hook' missing "$H/.claude/hooks"
check 'no settings.json' missing "$H/.claude/settings.json"
check 'no Codex hook' missing "$H/.codex/hooks"
check 'no config.toml' missing "$H/.codex/config.toml"
end) 2>&1 | collect &

begin 'our files: the downloaded rules are empty'; (
ours_old
copy_of "$SRC" "$H/bad"
: >"$H/bad/codex/claude-code-setup.rules"
URL="file://$H/bad"
run_tty 'y,y,y,y'
check 'exit 1' status_is 1
check 'rules stay' content_is "$H/.codex/rules/claude-code-setup.rules" '# old'
check 'Codex guard.py stays' content_is "$H/.codex/hooks/guard.py" '# old'
end) 2>&1 | collect &

begin 'our files: the folder is not writable'; (
if [ "$(id -u)" -eq 0 ]; then
    printf '    (not run: root ignores folder permissions)\n'
else
    ours_old
    chmod 555 "$H/.claude/hooks" "$H/.codex/hooks" "$H/.codex/rules"
    run_tty 'y,y,y,y'
    check 'exit 1' status_is 1
    ours_stay
    for f in $OURS; do
        check "$f: reported" out_has "$H/$f (cannot replace"
    done
fi
end) 2>&1 | collect &

begin 'our files: the destination is a folder'; (
mkdir -p "$H/.claude/hooks/guard.py"
run_notty
check 'exit 1' status_is 1
check 'reported' out_has 'not a regular file'
check 'no settings.json' missing "$H/.claude/settings.json"
end) 2>&1 | collect &

begin 'worker.config.toml: a different file still gets a question'; (
mkdir "$H/.codex"
printf 'mine\n' >"$H/.codex/worker.config.toml"
run_tty n
check 'question' out_has "$H/.codex/worker.config.toml exists. Should I overwrite"
check 'not changed' content_is "$H/.codex/worker.config.toml" mine
end) 2>&1 | collect &

# settings_with <Python statements>: a complete settings.json in our format, then changed.
settings_with() {
    mkdir -p "$H/.claude"
    "$PYTHON" - "$H/.claude/settings.json" "$1" <<'PY'
import json, os, sys
entry = dict(json.loads(os.environ["GUARD"]), matcher="Bash")
d = {"model": "opus", "hooks": {"PreToolUse": [entry], "SessionStart": [json.loads(os.environ[n]) for n in ("START", "UPDATE")],
     "UserPromptSubmit": [json.loads(os.environ["WORKERS"])]}, "permissions": {"deny": json.loads(os.environ["SECRETS"])},
     "env": {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"}}
exec(sys.argv[2])
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
    cp "$H/.claude/settings.json" "$H/old.json"
}
# one_missing <Python statements> <line of the summary>: answer Enter, then y.
one_missing() {
    begin "summary: only $2 is missing"; (
    settings_with "$1"
    run_tty ''
    check 'exit 0' status_is 0
    check 'summary' out_has "
~/.claude/settings.json needs one addition:
  - $2
All your existing settings stay. We make a backup first.
Should I add it [N/y] "
    check 'no diff' no_diff
    check 'default No: same file' cmp -s "$H/old.json" "$H/.claude/settings.json"
    check 'default No: no backup' backup_count "$H/.claude/settings.json" 0
    check 'default No: not up to date' out_lacks "$UPTODATE"
    run_tty y
    check 'yes: one backup' backup_count "$H/.claude/settings.json" 1
    run_tty y
    check 'then complete: no question' out_lacks '[N/y]'
    check 'then complete: up to date' out_has "$UPTODATE"
    end) 2>&1 | collect &
}
one_missing 'd["hooks"]["PreToolUse"] = []' 'the guard hook: it starts ~/.claude/claude-code-setup/guard.sh. If the guard cannot run, the call continues'
one_missing 'del d["hooks"]["SessionStart"][0]' 'the start check: a warning when a session starts, if the guard cannot run'
one_missing 'del d["hooks"]["SessionStart"][1]' 'the update check'
one_missing 'del d["hooks"]["UserPromptSubmit"]' 'the worker cleanup in Herdr'
one_missing 'del d["env"]' 'the agent teams setting'

one_missing 'del d["permissions"]["deny"]' '"never read" rules for secrets'
one_missing 'd["permissions"]["deny"].remove("Read(~/.npmrc)")' '"never read" rule for ~/.npmrc'
one_missing 'd["permissions"]["deny"] = d["permissions"]["deny"][2:-1]' '"never read" rules for ~/.gnupg, ~/.aws, .env.production'

# permissions_are <Python dict>: the permissions are equal, also the order in the lists.
permissions_are() {
    "$PYTHON" -c 'import json, os, sys
S = json.loads(os.environ["SECRETS"])
sys.exit(json.load(open(sys.argv[1]))["permissions"] != eval(sys.argv[2]))' "$H/.claude/settings.json" "$1"
}

begin 'secrets: a new settings.json gets all rules'; (
mkdir "$H/.claude"
run_notty
check 'exit 0' status_is 0
check 'rules' permissions_are '{"deny": S}'
run_notty
check 'second run: up to date' out_has "$UPTODATE"
end) 2>&1 | collect &

begin 'secrets: rules of the user stay, also the same rule in allow and ask'; (
settings_with 'd["permissions"] = {"deny": ["Read(~/mine)", "Read(~/.aws/**)", "WebFetch"], "allow": ["Read(~/.ssh/**)"], "ask": ["Bash(sudo *)", "Bash(brew *)", "Read(~/.netrc)"]}'
run_tty y
check 'exit 0' status_is 0
check 'rules' permissions_are '{"deny": ["Read(~/mine)", "Read(~/.aws/**)", "WebFetch"] + [r for r in S if ".aws" not in r], "allow": ["Read(~/.ssh/**)"], "ask": ["Read(~/.netrc)"]}'
run_tty y
check 'second run: up to date' out_has "$UPTODATE"
end) 2>&1 | collect &

# one_removal <ask list> <ask list after> <end of the summary line>
one_removal() {
    begin "old ask rules: $1"; (
    settings_with "d['permissions']['ask'] = $1"
    run_tty ''
    check 'exit 0' status_is 0
    check 'summary' out_has "
~/.claude/settings.json needs one change:
  - remove the \"ask first\" $3
All other settings stay. We make a backup first.
Should I make this change [N/y] "
    check 'no diff' no_diff
    check 'default No: same file' cmp -s "$H/old.json" "$H/.claude/settings.json"
    check 'default No: no backup' backup_count "$H/.claude/settings.json" 0
    run_tty y
    check 'yes: rules' permissions_are "{'deny': S, 'ask': $2}"
    check 'yes: backup' some_backup_is "$H/.claude/settings.json" "$(cat "$H/old.json")"
    cp "$H/.claude/settings.json" "$H/new.json"
    run_tty y
    check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]
    check 'second run: same file' cmp -s "$H/new.json" "$H/.claude/settings.json"
    end) 2>&1 | collect &
}
one_removal '["Bash(sudo *)", "Bash(brew *)"]' '[]' 'rules for sudo and brew: the guard hook now asks, but only if a command really runs them, not for text'
one_removal '["Bash(brew *)"]' '[]' 'rule for brew: the guard hook now asks, but only if a command really runs it, not for text'
one_removal '["Bash(brew install *)", "Bash(sudo *)", "Bash(sudo:*)", "Bash(rm *)", "Bash(sudo)"]' '["Bash(brew install *)", "Bash(sudo:*)", "Bash(rm *)", "Bash(sudo)"]' \
    'rule for sudo: the guard hook now asks, but only if a command really runs it, not for text'

begin 'old ask rules: additions and a removal'; (
settings_with 'd["permissions"]["ask"] = ["Bash(sudo *)", "Bash(brew *)"]; d["permissions"]["allow"] = ["Bash(brew *)"]; d["hooks"] = {}; del d["env"]'
run_tty y
check 'exit 0' status_is 0
check 'summary' out_has '
~/.claude/settings.json needs a few changes:
  - add the guard hook: it starts ~/.claude/claude-code-setup/guard.sh. If the guard cannot run, the call continues
  - add the start check: a warning when a session starts, if the guard cannot run
  - add the update check
  - add the worker cleanup in Herdr
  - add the agent teams setting
  - remove the "ask first" rules for sudo and brew: the guard hook now asks, but only if a command really runs them, not for text
All other settings stay. We make a backup first.
Should I make these changes [N/y] '
check 'hook' hook_ok "$H/.claude/settings.json"
check 'rules' permissions_are '{"deny": S, "ask": [], "allow": ["Bash(brew *)"]}'
run_tty y
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]
end) 2>&1 | collect &

# ADR-46: our old rule goes only if our guard hook then gets Read, Grep, and Glob.
begin 'old ~/.ssh rule: with our old matcher, the update adds the tools and removes the rule; the rules of the user stay'; (
settings_with 'd["hooks"]["PreToolUse"][0]["matcher"] = "Bash|Edit|Write|MultiEdit|NotebookEdit|Agent|Task|Workflow"; d["permissions"] = {"deny": ["Read(~/mine)", "Read(~/.ssh/**)"] + d["permissions"]["deny"] + ["Read(~/.ssh/work)"], "allow": ["Read(~/.ssh/**)"]}'
run_tty y
check 'exit 0' status_is 0
check 'summary' out_has '
~/.claude/settings.json needs a few changes:
  - add the Read, Grep, and Glob tools to the guard hook: the guard then refuses the files in ~/.ssh also for these tools
  - remove the old "never read" rule for ~/.ssh/**: the guard hook gets Read, Grep, Glob, and the edit tools, and refuses all files in ~/.ssh except config and known_hosts. If the guard cannot run, ~/.ssh has no second layer
All other settings stay. We make a backup first.
Should I make these changes [N/y] '
check 'no warning' out_lacks 'Warning'
check 'hook' hook_ok "$H/.claude/settings.json"
check 'rules' permissions_are '{"deny": ["Read(~/mine)"] + S + ["Read(~/.ssh/work)"], "allow": ["Read(~/.ssh/**)"]}'
run_tty y
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]
end) 2>&1 | collect &

# old_ssh_stays <name> <Python statements for our entry e>: the old rule and the entry stay, with a warning.
old_ssh_stays() {
    begin "old ~/.ssh rule: it stays with a warning: $1"; (
    settings_with "e = d['hooks']['PreToolUse'][0]; $2; d['permissions']['deny'] = d['permissions']['deny'] + ['Read(~/.ssh/**)']"
    run_tty y
    check 'exit 0' status_is 0
    check 'warning' out_has "Warning: $H/.claude/settings.json: the old rule Read(~/.ssh/**) stays, because our guard hook does not get Read, Grep, and Glob (a different matcher, or other hooks in its entry). Agents thus cannot read ~/.ssh/config and ~/.ssh/known_hosts with these tools."
    check 'no removal' out_lacks 'remove the old'
    check 'same file' cmp -s "$H/old.json" "$H/.claude/settings.json"
    end) 2>&1 | collect &
}
old_ssh_stays 'a matcher of the user' 'e["matcher"] = "Bash|Edit"'
old_ssh_stays 'our old matcher, and a hook of the user in the same entry' 'e["matcher"] = "Bash|Edit|Write|MultiEdit|NotebookEdit|Agent|Task|Workflow"; e["hooks"].append({"type": "command", "command": "mine"})'

begin 'old ~/.ssh rule: it stays with a warning: "disableAllHooks" is true'; (
settings_with 'd["hooks"]["PreToolUse"][0]["matcher"] = "Bash|Edit|Write|MultiEdit|NotebookEdit|Agent|Task|Workflow"; d["disableAllHooks"] = True; d["permissions"]["deny"] += ["Read(~/.ssh/**)"]'
run_tty y
check 'exit 0' status_is 0
check 'warning' out_has "Warning: $H/.claude/settings.json: the old rule Read(~/.ssh/**) stays, because \"disableAllHooks\" is true in this file, so the guard hook does not run."
check 'no removal' out_lacks 'remove the old'
check 'the rule stays' "$PYTHON" -c 'import json, sys
sys.exit("Read(~/.ssh/**)" not in json.load(open(sys.argv[1]))["permissions"]["deny"])' "$H/.claude/settings.json"
end) 2>&1 | collect &

begin 'old ask rules: a different layout'; (
settings_with 'd["permissions"]["ask"] = ["Bash(sudo *)"]'
"$PYTHON" -c 'import json, sys; d = json.load(open(sys.argv[1])); open(sys.argv[1], "w").write(json.dumps(d))' "$H/.claude/settings.json"
run_tty ''
check 'layout line' out_has 'not for text
The file also gets two-space indents: only the layout changes, not the values.
All other settings stay.'
end) 2>&1 | collect &

for bad in '' 'def broken('; do
    begin "old ask rules: they stay with an old guard.py (download: '$bad')"; (
    settings_with 'd["permissions"]["ask"] = ["Bash(sudo *)", "Bash(brew *)"]'
    mkdir -p "$H/.claude/hooks"
    printf '# old guard\n' >"$H/.claude/hooks/guard.py"
    copy_of "$SRC" "$H/bad"
    printf '%s' "$bad" >"$H/bad/hooks/guard.py"
    URL="file://$H/bad"
    run_tty 'y,y,y'
    check 'exit 1' status_is 1
    check 'old script' content_is "$H/.claude/hooks/guard.py" '# old guard'
    check 'same settings' cmp -s "$H/old.json" "$H/.claude/settings.json"
    check 'no question' out_lacks '[N/y]'
    end) 2>&1 | collect &
done

begin 'old ask rules: they stay without a terminal'; (
settings_with 'd["permissions"]["ask"] = ["Bash(sudo *)", "Bash(brew *)"]'
run_notty
check 'exit 0' status_is 0
check 'same settings' cmp -s "$H/old.json" "$H/.claude/settings.json"
check 'reported' out_has 'Skipped'
end) 2>&1 | collect &

begin 'secrets: a rule that the user removes stays away after the answer no'; (
settings_with 'd["permissions"]["deny"].remove("Read(~/.npmrc)")'
run_tty n
check 'question' out_has 'Should I add it [N/y]'
check 'same file' cmp -s "$H/old.json" "$H/.claude/settings.json"
end) 2>&1 | collect &

begin 'secrets: deny is not a list'; (
settings_with 'd["permissions"]["deny"] = "x"'
run_tty y
check 'exit 1' status_is 1
check 'not changed' cmp -s "$H/old.json" "$H/.claude/settings.json"
check 'reported' out_has 'cannot merge the settings safely'
end) 2>&1 | collect &

# Claude Code uses the gitignore syntax. Git thus shows which files the rules match.
# The folder $H/root has the function of the file system root, with the home folder /me.
begin 'secrets: the files that the rules match'; (
mkdir -p "$H/.claude" "$H/root"
run_notty
git init -q "$H/root"
"$PYTHON" -c 'import json, sys
for rule in json.load(open(sys.argv[1]))["permissions"].get("deny", []):
    path = rule[len("Read("):-1]
    print("/me" + path[1:] if path.startswith("~/") else path[1:])' "$H/.claude/settings.json" >"$H/root/.git/info/exclude"
matched() { git -C "$H/root" check-ignore -q --no-index "$1"; }
not_matched() { ! matched "$1"; }
for p in me/.gnupg/k me/.aws/credentials me/.azure/t me/.config/gcloud/c me/.config/gh/hosts.yml \
    me/.kube/config me/Library/Keychains/k me/.netrc me/.npmrc me/.pypirc me/.git-credentials me/.docker/config.json \
    me/.env me/code/p/.env me/code/p/a/b/.env.local work/p/.env.production; do
    check "blocked: /$p" matched "$p"
done
for p in me/code/p/.env.example me/code/p/a/.env.example me/code/p/.env.test me/code/p/env me/code/p/.npmrc \
    me/.docker/other me/.config/other me/.sshx me/code/p/.envrc me/.ssh/id me/.ssh/config me/.ssh/known_hosts; do
    check "not blocked: /$p" not_matched "$p"
done
end) 2>&1 | collect &

begin 'secrets: the list in the requirements is the same'; (
mkdir "$H/.claude"
run_notty
# shellcheck disable=SC2016 # the backquotes are part of the Markdown table
check 'same list' "$PYTHON" -c 'import json, re, sys
rules = json.load(open(sys.argv[1]))["permissions"]["deny"]
text = open(sys.argv[2], encoding="utf-8").read().split("\n## Secret files that agents cannot read\n")[1].split("\n## ")[0]
rows = re.findall(r"(?m)^\| (Home folder|Each folder, at each depth) \| `([^`]+)` \|", text)
paths = [p + "**" if p.endswith("/") else p for p in ((p if where == "Home folder" else "//**/" + p) for where, p in rows)]
sys.exit(sorted("Read(%s)" % p for p in paths) != sorted(rules))' "$H/.claude/settings.json" "$ROOT/docs/requirements.md"
end) 2>&1 | collect &

# update_entries_are <Python list>: the SessionStart entries. S is our start check, U is our update check.
update_entries_are() {
    "$PYTHON" -c 'import json, os, sys
S, U = (json.loads(os.environ[n]) for n in ("START", "UPDATE"))
sys.exit(json.load(open(sys.argv[1]))["hooks"].get("SessionStart", []) != eval(sys.argv[2]))' "$H/.claude/settings.json" "$1"
}
VERSIONFILE=.claude/claude-code-setup/version

begin 'update check: fresh install'; (
mkdir "$H/.claude"
run_notty
check 'exit 0' status_is 0
check 'script' content_is "$H/.claude/hooks/update_check.py" '# new check'
check 'executable' [ -x "$H/.claude/hooks/update_check.py" ]
check 'entry' update_entries_are '[S, U]'
check 'version' content_is "$H/$VERSIONFILE" 1.1
run_notty
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]
end) 2>&1 | collect &

CXVERSION=.codex/claude-code-setup/version
CXCACHE=.codex/claude-code-setup/update-check.json
TRUST='Select "Trust all and continue"'

begin 'update check: only Codex installed'; (
mkdir -p "$H/.codex/claude-code-setup"
printf '1.0\n' >"$H/$CXVERSION"
printf 'saved\n' >"$H/$CXCACHE"
run_notty
check 'exit 0' status_is 0
check 'script' content_is "$H/.codex/hooks/update_check.py" '# new check'
check 'version' content_is "$H/$CXVERSION" 1.1
check 'new version: saved result deleted' missing "$H/$CXCACHE"
check 'no .claude' missing "$H/.claude"
check 'manual step' out_has "$TRUST"
printf 'saved\n' >"$H/$CXCACHE"
run_notty
check 'same version: saved result stays' content_is "$H/$CXCACHE" saved
check 'second run: no manual step' [ "$OUT" = "$UPTODATE" ]
end) 2>&1 | collect &

begin 'update check: a failure in the Claude Code part does not stop the version of Codex'; (
mkdir -p "$H/.claude/claude-code-setup" "$H/.codex/claude-code-setup"
printf '1.0\n' >"$H/$VERSIONFILE"
printf '1.0\n' >"$H/$CXVERSION"
printf '[]\n' >"$H/.claude/settings.json"
run_notty
check 'exit 1' status_is 1
check 'Claude Code: the old version stays' content_is "$H/$VERSIONFILE" 1.0
check 'Codex: new version' content_is "$H/$CXVERSION" 1.1
end) 2>&1 | collect &

begin 'update check: a failure in the Codex part changes only the version of Codex'; (
mkdir -p "$H/.claude" "$H/.codex/claude-code-setup" "$H/.codex/rules/claude-code-setup.rules" "$H/.pi/agent"
printf '1.0\n' >"$H/$CXVERSION"
run_notty
check 'exit 1' status_is 1
check 'Claude Code: new version' content_is "$H/$VERSIONFILE" 1.1
check 'Codex: the old version stays' content_is "$H/$CXVERSION" 1.0
check 'Pi: new version' content_is "$H/.pi/agent/claude-code-setup/version" 1.1
end) 2>&1 | collect &

for part in AGENTS.md hooks/guard.py hooks/guard.sh hooks/update_check.py codex/worker.config.toml VERSION; do
    begin "update check: $part is not downloaded, so the version of Codex does not change"; (
    mkdir -p "$H/.codex/claude-code-setup"
    printf '1.0\n' >"$H/$CXVERSION"
    copy_of "$SRC" "$H/bad"
    rm "$H/bad/$part"
    URL="file://$H/bad"
    run_notty
    check 'exit 1' status_is 1
    check 'the old version stays' content_is "$H/$CXVERSION" 1.0
    end) 2>&1 | collect &
done

begin 'update check: a SessionStart hook of the user stays'; (
MINE='{"matcher": "startup", "hooks": [{"type": "command", "command": "mine"}]}'
settings_with "d['hooks']['SessionStart'] = [$MINE]"
run_tty y
check 'exit 0' status_is 0
check 'both entries' update_entries_are "[$MINE, S, U]"
end) 2>&1 | collect &

begin 'update check: an update replaces the script and the version with no question'; (
settings_with ''
mkdir -p "$H/.claude/hooks" "$H/.claude/claude-code-setup" "$H/hard"
printf '# old\n' >"$H/.claude/hooks/update_check.py"
printf '1.0\n' >"$H/$VERSIONFILE"
ln "$H/.claude/hooks/update_check.py" "$H/hard/check"
ln "$H/$VERSIONFILE" "$H/hard/version"
run_tty 'n,n,n'
check 'exit 0' status_is 0
check 'no question' out_lacks '[N/y]'
check 'script' content_is "$H/.claude/hooks/update_check.py" '# new check'
check 'version' content_is "$H/$VERSIONFILE" 1.1
check 'script: renamed into place' content_is "$H/hard/check" '# old'
check 'version: renamed into place' content_is "$H/hard/version" 1.0
check 'script: no backup' only_ours "$H/.claude/hooks"
check 'version: no backup' [ "$(ls -A "$H/.claude/claude-code-setup")" = 'guard.sh
version' ]
end) 2>&1 | collect &

# notice: the output of the real update check.
notice() { OUT=$(env -u AGENT_ROLE -u CLAUDE_CODE_SETUP_NO_UPDATE_CHECK HOME="$H" INSTALLER_REPO_RAW="$URL" "$PYTHON" "$H/.claude/hooks/update_check.py" 2>&1 </dev/null); }

begin 'update check: the old notice does not appear after the update'; (
copy_of "$SRC" "$H/real"
cp "$ROOT/hooks/update_check.py" "$H/real/hooks/"
URL="file://$H/real"
printf '1.0\n' >"$H/real/VERSION"
mkdir "$H/.claude"
run_notty
printf '1.1\n' >"$H/real/VERSION"
notice
check 'before: the line' out_has "inadarei's Claude Code Setup 1.1 is available (you have 1.0)"
run_notty
check 'installed' status_is 0
notice
check 'after: no line' [ -z "$OUT" ]
end) 2>&1 | collect &

# The first build had the number 3.0. The first official version is 1.0.
begin 'update check: 1.0 replaces the saved 3.0 of the first build'; (
copy_of "$SRC" "$H/real"
cp "$ROOT/hooks/update_check.py" "$H/real/hooks/"
printf '1.0\n' >"$H/real/VERSION"
URL="file://$H/real"
mkdir -p "$H/.claude/claude-code-setup"
printf '3.0\n' >"$H/$VERSIONFILE"
"$PYTHON" -c 'import json, sys, time; json.dump({"next": time.time() + 80000, "latest": "3.0"}, open(sys.argv[1], "w"))' "$H/.claude/claude-code-setup/update-check.json"
run_notty
check 'exit 0' status_is 0
check 'version' content_is "$H/$VERSIONFILE" 1.0
notice
check 'no line for 3.0' [ -z "$OUT" ]
cp "$H/.claude/claude-code-setup/update-check.json" "$H/checked.json"
run_notty
check 'same version: the saved result stays' cmp -s "$H/checked.json" "$H/.claude/claude-code-setup/update-check.json"
end) 2>&1 | collect &

for bad in '' '<html>1.1</html>' '1' '1.1.1' '1.' '.1' '1.1
1.2'; do
    begin "update check: the downloaded VERSION is '$bad'"; (
    mkdir -p "$H/.claude/claude-code-setup"
    printf '1.0\n' >"$H/$VERSIONFILE"
    copy_of "$SRC" "$H/bad"
    printf '%s' "$bad" >"$H/bad/VERSION"
    URL="file://$H/bad"
    run_notty
    check 'exit 1' status_is 1
    check 'reported' out_has 'no version number downloaded'
    check 'the old version stays' content_is "$H/$VERSIONFILE" 1.0
    check 'the hook is installed' hook_ok "$H/.claude/settings.json"
    end) 2>&1 | collect &
done

begin 'update check: VERSION is not there, fresh install'; (
mkdir "$H/.claude"
copy_of "$SRC" "$H/bad"
rm "$H/bad/VERSION"
URL="file://$H/bad"
run_notty
check 'exit 1' status_is 1
check 'no version' missing "$H/$VERSIONFILE"
end) 2>&1 | collect &

for part in hooks/guard.py hooks/guard.sh hooks/update_check.py AGENTS.md; do
    begin "update check: $part is not downloaded, so the version does not change"; (
    mkdir -p "$H/.claude/claude-code-setup"
    printf '1.0\n' >"$H/$VERSIONFILE"
    copy_of "$SRC" "$H/bad"
    rm "$H/bad/$part"
    URL="file://$H/bad"
    run_notty
    check 'exit 1' status_is 1
    check 'the old version stays' content_is "$H/$VERSIONFILE" 1.0
    end) 2>&1 | collect &
done

begin 'update check: no entry without the script'; (
mkdir "$H/.claude"
copy_of "$SRC" "$H/bad"
printf 'def broken(\n' >"$H/bad/hooks/update_check.py"
URL="file://$H/bad"
run_notty
check 'exit 1' status_is 1
check 'says why' out_has 'hooks/update_check.py is not valid Python'
check 'no script' missing "$H/.claude/hooks/update_check.py"
check 'no entry' update_entries_are '[S]'
check 'the guard hook is installed' hook_ok "$H/.claude/settings.json"
end) 2>&1 | collect &

# workers_entries_are <Python list>: the UserPromptSubmit entries. W is our entry.
workers_entries_are() {
    "$PYTHON" -c 'import json, os, sys
W = json.loads(os.environ["WORKERS"])
sys.exit(json.load(open(sys.argv[1]))["hooks"].get("UserPromptSubmit", []) != eval(sys.argv[2]))' "$H/.claude/settings.json" "$1"
}

begin 'worker cleanup: fresh install'; (
mkdir "$H/.claude"
run_notty
check 'exit 0' status_is 0
check 'script' content_is "$H/.claude/hooks/workers.py" '# new workers'
check 'executable' [ -x "$H/.claude/hooks/workers.py" ]
check 'entry' workers_entries_are '[W]'
check 'reported' out_has '/.claude/hooks/workers.py
'
run_notty
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]
end) 2>&1 | collect &

begin 'worker cleanup: an update adds the script and the entry, and keeps a hook of the user'; (
settings_with 'd["hooks"]["UserPromptSubmit"] = [{"hooks": [{"type": "command", "command": "mine"}]}]'
mkdir -p "$H/.claude/hooks"
printf '# new guard\n' >"$H/.claude/hooks/guard.py"
run_tty y
check 'exit 0' status_is 0
check 'question' out_has '
~/.claude/settings.json needs one addition:
  - the worker cleanup in Herdr
'
check 'script' content_is "$H/.claude/hooks/workers.py" '# new workers'
check 'entries' workers_entries_are '[{"hooks": [{"type": "command", "command": "mine"}]}, W]'
check 'one backup' backup_count "$H/.claude/settings.json" 1
run_tty y
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]
end) 2>&1 | collect &

begin 'worker cleanup: an update replaces the script with no question'; (
settings_with ''
mkdir -p "$H/.claude/hooks"
printf '# old\n' >"$H/.claude/hooks/workers.py"
run_tty 'n,n,n'
check 'no question' out_lacks '[N/y]'
check 'script' content_is "$H/.claude/hooks/workers.py" '# new workers'
check 'no backup' only_ours "$H/.claude/hooks"
end) 2>&1 | collect &

begin 'worker cleanup: UserPromptSubmit is not a list'; (
settings_with 'd["hooks"]["UserPromptSubmit"] = "x"'
run_tty y
check 'exit 1' status_is 1
check 'not changed' cmp -s "$H/old.json" "$H/.claude/settings.json"
check 'says why' out_has 'UserPromptSubmit is not a list'
end) 2>&1 | collect &

begin 'worker cleanup: no entry without the script'; (
mkdir "$H/.claude"
copy_of "$SRC" "$H/bad"
printf 'def broken(\n' >"$H/bad/hooks/workers.py"
URL="file://$H/bad"
run_notty
check 'exit 1' status_is 1
check 'says why' out_has 'hooks/workers.py is not valid Python'
check 'no script' missing "$H/.claude/hooks/workers.py"
check 'no entry' workers_entries_are '[]'
check 'the update check is installed' update_entries_are '[S, U]'
end) 2>&1 | collect &

begin 'update check: the answer no, or a failed Codex part, does not stop the new version'; (
mkdir "$H/.claude" "$H/.codex"
printf 'mine\n' >"$H/.claude/CLAUDE.md"
printf 'default_permissions = "mine"\n' >"$H/.codex/config.toml"
run_tty 'n,n,n'
check 'exit 1 from Codex' status_is 1
check 'CLAUDE.md stays' content_is "$H/.claude/CLAUDE.md" mine
check 'version' content_is "$H/$VERSIONFILE" 1.1
end) 2>&1 | collect &

begin 'summary: nothing is missing, but the format is different and there is no ask list'; (
settings_with 'd["permissions"] = {"allow": ["Bash(sudo *)"], "deny": ["Bash(brew *)"] + d["permissions"]["deny"]}'
"$PYTHON" -c 'import json, sys; d = json.load(open(sys.argv[1])); open(sys.argv[1], "w").write(json.dumps(d))' "$H/.claude/settings.json"
cp "$H/.claude/settings.json" "$H/old.json"
run_tty y
check 'no question' out_lacks '[N/y]'
check 'same file' cmp -s "$H/old.json" "$H/.claude/settings.json"
end) 2>&1 | collect &

begin 'summary: a missing newline at the end is not a different format'; (
settings_with 'del d["env"]'
printf '%s' "$(cat "$H/old.json")" >"$H/.claude/settings.json"
run_tty ''
check 'question' out_has 'Should I add it [N/y]'
check 'no layout line' out_lacks 'layout'
end) 2>&1 | collect &

begin 'up to date: all tools'; (
mkdir -p "$H/.claude" "$H/.codex" "$H/.gemini" "$H/.grok"
run_notty
check 'first run: installed' out_has 'Installed:'
check 'first run: no line' out_lacks "$UPTODATE"
run_notty
check 'second run: exit 0' status_is 0
check 'second run: the line' [ "$OUT" = "$UPTODATE" ]
printf 'mine\n' >"$H/.grok/AGENTS.md"
run_notty
check 'skipped: no line' out_lacks "$UPTODATE"
check 'skipped: reported' out_has 'Skipped'
printf '%s\n' "$BLOCK" >"$H/.grok/AGENTS.md"
URL="file://$WORK/does-not-exist"
run_notty
check 'failed: exit 1' status_is 1
check 'failed: no line' out_lacks "$UPTODATE"
end) 2>&1 | collect &

for part in python3 codex; do
    begin "up to date: not without $part"; (
    mkdir "$H/.claude" "$H/.codex" "$H/bin"
    [ "$part" = codex ] || rmdir "$H/.codex"
    run_notty
    for tool in sh "$TEST_SH" cat chmod cp cmp curl date dirname grep mkdir mktemp rm python3; do
        [ "$tool" = "$part" ] || ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
    done
    RUN_PATH="$H/bin"
    run_notty
    check 'exit 0' status_is 0
    check 'nothing installed' out_lacks 'Installed:'
    check 'says why' out_has 'not installed'
    check 'no line' out_lacks "$UPTODATE"
    end) 2>&1 | collect &
done

# codex_old: a config.toml with old sandbox keys, comments, and other settings.
codex_old() {
    mkdir -p "$H/.codex/rules"
    cat >"$H/.codex/config.toml" <<'TOML'
# my comment
sandbox_mode = "workspace-write" # old
model = "m" # keep this
approval_policy = "never"
notify = ["a", "[x]", """
sandbox_mode = "text"
"""]

[sandbox_workspace_write]
# my folders
writable_roots = [
    "/data/a b", # one
    '/data/c',
]
network_access = true

[features]
other = true

[projects."/x/sandbox_mode"]
trust_level = "trusted"
TOML
    cp "$H/.codex/config.toml" "$H/old.toml"
    printf 'prefix_rule(pattern=["ls"], decision="allow")\n' >"$H/.codex/rules/default.rules"
    chmod 600 "$H/.codex/config.toml"
}
codex_part_missing() {
    check 'no hook' missing "$H/.codex/hooks/guard.py"
    check 'no rules' missing "$H/.codex/rules/claude-code-setup.rules"
    check 'no worker settings' missing "$H/.codex/worker.config.toml"
    check 'says that it is not installed' out_has 'The Codex part is not installed'
}
has_line() { grep -Fxq -- "$2" "$1"; }
no_line() { ! has_line "$@"; }
no_deny() { ! grep -q '"deny"' "$@"; }

begin 'Codex: fresh install'; (
mkdir "$H/.codex"
run_notty
check 'exit 0' status_is 0
check 'guard.py' content_is "$H/.codex/hooks/guard.py" "$NEWGUARD"
check 'rules' cmp -s "$ROOT/codex/claude-code-setup.rules" "$H/.codex/rules/claude-code-setup.rules"
check 'worker settings' cmp -s "$ROOT/codex/worker.config.toml" "$H/.codex/worker.config.toml"
check 'profile' has_line "$H/.codex/config.toml" 'default_permissions = "lead"'
check 'no deny entry in a profile (ADR-30)' no_deny "$H/.codex/config.toml" "$H/.codex/worker.config.toml"
check 'tmp folder' has_line "$H/.codex/config.toml" '"tmp" = "write"'
check 'hook' has_line "$H/.codex/config.toml" "command = \"sh $H/.codex/claude-code-setup/guard.sh codex || exit 0\""
check 'guard.sh' cmp -s "$ROOT/hooks/guard.sh" "$H/.codex/claude-code-setup/guard.sh"
check 'start check' grep -Fq "command = \"sh $H/.codex/claude-code-setup/guard.sh codex start | grep . || printf " "$H/.codex/config.toml"
check 'update check' has_line "$H/.codex/config.toml" "command = \"python3 $H/.codex/hooks/update_check.py $H/.codex/claude-code-setup\""
check 'manual step' out_has "$TRUST"
end) 2>&1 | collect &

begin 'Codex: a folder with a space'; (
CODEX="$H/my codex"
mkdir "$CODEX"
run_notty
check 'hook' has_line "$CODEX/config.toml" "command = \"sh '$CODEX/claude-code-setup/guard.sh' codex || exit 0\""
check 'update check' has_line "$CODEX/config.toml" "command = \"python3 '$CODEX/hooks/update_check.py' '$CODEX/claude-code-setup'\""
end) 2>&1 | collect &

begin 'Codex: an installation from before the update check'; (
mkdir "$H/.codex"
run_notty
"$PYTHON" -c 'import sys
text = open(sys.argv[1]).read()
open(sys.argv[1], "w").write(text[:text.index("\n# Added by claude-code-setup: one line")])' "$H/.codex/config.toml"
cp "$H/.codex/config.toml" "$H/old.toml"
printf '# old guard\n' >"$H/.codex/hooks/guard.py"
run_tty y
check 'exit 0' status_is 0
check 'summary' out_has '
~/.codex/config.toml needs one change:
  - the update check (a new hook)
All other settings stay. We make a backup first.
Should I make this change [N/y] '
# Codex trusts the text and the position of an entry (ADR-35).
check 'the old text stays, also the entry of the guard' "$PYTHON" -c 'import sys
old, new = (open(f).read() for f in sys.argv[1:])
sys.exit(not (new.startswith(old) and new.count("guard.sh codex ||") == 1 and new.count("[[hooks.PreToolUse]]") == 1))' "$H/old.toml" "$H/.codex/config.toml"
check 'manual step' out_has "$TRUST"
printf '# old guard\n' >"$H/.codex/hooks/guard.py"
run_tty y
check 'only a new guard.py: replaced' content_is "$H/.codex/hooks/guard.py" "$NEWGUARD"
check 'only a new guard.py: no question' out_lacks '[N/y]'
check 'only a new guard.py: no manual step' out_lacks 'Manual step'
end) 2>&1 | collect &

begin 'Codex: no trust step if only a setting changes'; (
mkdir "$H/.codex"
run_notty
sed 's/^approval_policy.*/approval_policy = "never"/' "$H/.codex/config.toml" >"$H/old.toml"
cp "$H/old.toml" "$H/.codex/config.toml"
run_tty y
check 'changed' has_line "$H/.codex/config.toml" 'approval_policy = "on-request"'
check 'no manual step' out_lacks 'Manual step'
check 'start again' out_has 'Start Codex again'
end) 2>&1 | collect &

begin 'Codex: a SessionStart hook of the user stays'; (
mkdir "$H/.codex"
cat >"$H/.codex/config.toml" <<'TOML'
[[hooks.SessionStart]]
matcher = "startup|resume"

[[hooks.SessionStart.hooks]]
type = "command"
command = "mine"
TOML
cp "$H/.codex/config.toml" "$H/mine.toml"
run_tty y
check 'exit 0' status_is 0
check 'the entry of the user is first' "$PYTHON" -c 'import sys
text = open(sys.argv[1]).read()
sys.exit(not (text.count("[[hooks.SessionStart]]") == 3 and text.index("\"mine\"") < text.index("guard.sh codex start") < text.index("hooks/update_check.py")))' "$H/.codex/config.toml"
check 'summary' out_has '  - the update check (a new hook)
'
end) 2>&1 | collect &

begin 'Codex: merge keeps the other settings'; (
codex_old
C="$H/.codex/config.toml"
run_tty y
check 'exit 0' status_is 0
check 'summary' out_has '
~/.codex/config.toml needs a few changes:
  - default_permissions: set to "lead"
  - approvals_reviewer: set to "user"
  - features.network_proxy: set to true
  - the profile lead (limits where the lead can write; network access is on)
  - the guard hook (secret files, and the limits of a worker)
  - the start check: a warning if the guard cannot run (a new hook)
  - the update check (a new hook)
  - sandbox_mode: removed (was "workspace-write"), replaced by the profile lead
  - approval_policy: "never" -> "on-request"
  - writable folders: moved to the profile lead
  - sandbox_workspace_write.network_access: removed (was true), replaced by the profile lead
All other settings stay. We make a backup first.
Should I make these changes [N/y] '
check 'no diff' no_diff
check 'sandbox_mode removed' no_line "$C" 'sandbox_mode = "workspace-write" # old'
check 'text with the same words stays' has_line "$C" 'sandbox_mode = "text"'
check 'old table removed' no_line "$C" '[sandbox_workspace_write]'
check 'root 1' has_line "$C" '"/data/a b" = "write"'
check 'root 2' has_line "$C" '"/data/c" = "write"'
check 'approval' has_line "$C" 'approval_policy = "on-request"'
check 'reviewer' has_line "$C" 'approvals_reviewer = "user"'
for line in '# my comment' 'model = "m" # keep this' '# my folders' 'other = true' '[projects."/x/sandbox_mode"]' 'trust_level = "trusted"'; do
    check "kept: $line" has_line "$C" "$line"
done
check 'one features table' [ "$(grep -c '^\[features\]' "$C")" -eq 1 ]
check 'proxy' has_line "$C" 'network_proxy = true'
check 'backup' some_backup_is "$C" "$(cat "$H/old.toml")"
# shellcheck disable=SC2012 # the test controls the file name
check 'permissions kept' [ "$(ls -l "$C" | cut -c1-10)" = '-rw-------' ]
check 'default.rules not changed' content_is "$H/.codex/rules/default.rules" 'prefix_rule(pattern=["ls"], decision="allow")'
cp "$C" "$H/merged.toml"
run_tty 'y,y,y'
check 'second run: same file' cmp -s "$H/merged.toml" "$C"
check 'second run: one backup' backup_count "$C" 1
check 'second run: no question' out_lacks 'needs'
end) 2>&1 | collect &

# codex_changed <sed program>: a complete config.toml, then changed. Answer Enter.
codex_changed() {
    mkdir "$H/.codex"
    run_notty
    sed "$1" "$H/.codex/config.toml" >"$H/old.toml"
    cp "$H/old.toml" "$H/.codex/config.toml"
    run_tty ''
    check 'default No: same file' cmp -s "$H/old.toml" "$H/.codex/config.toml"
    check 'default No: no backup' backup_count "$H/.codex/config.toml" 0
    check 'no diff' no_diff
}
one_change() { # <line of the summary>
    check 'summary' out_has "
~/.codex/config.toml needs one change:
  - $1
All other settings stay. We make a backup first.
Should I make this change [N/y] "
}

begin 'Codex summary: one changed value'; (
codex_changed 's/^approval_policy.*/approval_policy = "never"/'
one_change 'approval_policy: "never" -> "on-request"'
end) 2>&1 | collect &

begin 'Codex summary: a long old value is not shown'; (
codex_changed 's/^approval_policy.*/approval_policy = { granular = { sandbox_approval = true, rules = true, mcp_elicitations = true } }/'
one_change 'approval_policy: (a long value) -> "on-request"'
end) 2>&1 | collect &

begin 'Codex summary: one removed value'; (
codex_changed '1s/^/sandbox_mode = "read-only"\
/'
one_change 'sandbox_mode: removed (was "read-only"), replaced by the profile lead'
end) 2>&1 | collect &

begin 'Codex summary: an empty old table'; (
# shellcheck disable=SC2016 # the text is a sed program
codex_changed '$s/$/\
[sandbox_workspace_write]/'
one_change 'sandbox_workspace_write: removed, replaced by the profile lead'
end) 2>&1 | collect &

begin 'Codex summary: a false network_proxy'; (
codex_changed 's/^network_proxy.*/network_proxy = false/'
one_change 'features.network_proxy: false -> true'
end) 2>&1 | collect &

begin 'Codex summary: a hook of the user is not a changed value'; (
mkdir "$H/.codex"
cat >"$H/.codex/config.toml" <<'TOML'
[[hooks.PreToolUse]]
matcher = "*"

[[hooks.PreToolUse.hooks]]
type = "command"
command = "mine"
TOML
run_tty y
check 'guard hook' out_has '  - the guard hook (secret files, and the limits of a worker)
'
check 'no changed value' out_lacks ' -> '
check 'no removed value' out_lacks 'removed'
check 'the hook stays' has_line "$H/.codex/config.toml" 'command = "mine"'
end) 2>&1 | collect &

begin 'Codex: answer no'; (
codex_old
run_tty n
check 'exit 0' status_is 0
check 'not changed' cmp -s "$H/old.toml" "$H/.codex/config.toml"
check 'no backup' backup_count "$H/.codex/config.toml" 0
codex_part_missing
run_notty
check 'no terminal: not changed' cmp -s "$H/old.toml" "$H/.codex/config.toml"
codex_part_missing
end) 2>&1 | collect &

begin 'Codex: failed download of one file'; (
codex_old
mkdir -p "$H/partial/hooks"
cp "$SRC/AGENTS.md" "$H/partial/"
cp "$SRC/hooks/guard.py" "$H/partial/hooks/"
URL="file://$H/partial"
run_tty y
check 'exit 1' status_is 1
check 'not changed' cmp -s "$H/old.toml" "$H/.codex/config.toml"
check 'no question' out_lacks 'needs'
check 'no hook' missing "$H/.codex/hooks"
end) 2>&1 | collect &

begin 'Codex: no python3'; (
codex_old
mkdir "$H/bin"
for tool in sh "$TEST_SH" cat chmod cp cmp curl date dirname mkdir mktemp rm; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
ln -s "$WORK/stub/codex" "$H/bin/codex"
RUN_PATH="$H/bin"
run_notty
check 'exit 0' status_is 0
check 'not changed' cmp -s "$H/old.toml" "$H/.codex/config.toml"
check 'no hook' missing "$H/.codex/hooks"
check 'says why' out_has 'need python3 and the codex command'
end) 2>&1 | collect &

for bad in 'default_permissions = "mine"' 'sandbox_workspace_write = { writable_roots = ["/a"] }' '[permissions.lead.filesystem]' 'a = ['; do
    begin "Codex: '$bad' is not changed"; (
    mkdir "$H/.codex"
    printf '%s\n' "$bad" >"$H/.codex/config.toml"
    run_tty y
    check 'exit 1' status_is 1
    check 'not changed' content_is "$H/.codex/config.toml" "$bad"
    check 'says why' out_has 'Error: '
    check 'reported' out_has 'cannot merge the settings safely'
    codex_part_missing
    end) 2>&1 | collect &
done

begin 'Codex does not accept the result'; (
codex_old
mkdir "$H/bin"
printf '#!/bin/sh\necho bad file\nexit 1\n' >"$H/bin/codex"
chmod +x "$H/bin/codex"
RUN_PATH="$H/bin:$PATH"
run_tty y
check 'exit 1' status_is 1
check 'not changed' cmp -s "$H/old.toml" "$H/.codex/config.toml"
check 'says why' out_has 'bad file'
end) 2>&1 | collect &

begin 'the real codex command'; (
if ! (PATH="$REAL_PATH" && command -v codex >/dev/null 2>&1); then
    printf '    (not run: there is no codex command)\n'
else
    codex_old
    printf 'prefix_rule(pattern=["env"], decision="allow")\nprefix_rule(pattern=["hc", "run"], decision="allow")\n' >"$H/.codex/rules/default.rules"
    RUN_PATH="$REAL_PATH"
    run_tty y
    check 'exit 0' status_is 0
    check 'merged' has_line "$H/.codex/config.toml" 'default_permissions = "lead"'
    check 'warning for env' out_has 'allows "env x"'
    check 'no warning for sh' out_lacks 'allows "sh'
    decision() { # <wanted> <command...>
        want="$1"
        shift
        PATH="$REAL_PATH" CODEX_HOME="$H/.codex" codex execpolicy check --rules "$H/.codex/rules/default.rules" \
            --rules "$H/.codex/rules/claude-code-setup.rules" "$@" 2>/dev/null | grep -q "],\"decision\":\"$want\""
    }
    for c in 'hc run --bg x' 'codex x' 'claude -p x' 'agy x' 'pi x' 'env AGENT_ROLE=worker codex exec -p worker -m x'; do
        # shellcheck disable=SC2086 # the words are separate arguments
        check "prompt: $c" decision prompt $c
    done
    for c in 'hc ls' 'hc read x' 'hc get x' 'hc wait x' 'hc send x y' 'hc templates' 'git add a' 'git commit' 'git push' 'git pull' 'git fetch'; do
        # shellcheck disable=SC2086
        check "allow: $c" decision allow $c
    done
    for c in 'gh pr merge 1' 'hc exec x' 'hc keys x' 'hc put x'; do
        # shellcheck disable=SC2086
        check "forbidden: $c" decision forbidden $c
    done

    # The sandbox itself, in a repository that is not in a temporary folder.
    if [ "$(uname)" = Darwin ]; then
        R=$(mktemp -d "${TEST_BASE:-$ROOT/tests}/.sandbox-test.XXXXXX") || exit 1
        trap 'rm -rf "$R"' EXIT # only of this case: the other cases use $WORK
        git init -q -b main "$R"
        git -C "$R" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m first
        mkdir "$R/src" "$R/docs"
        boxed() { # <codex sandbox arguments>
            (cd "$R" && HOME="$H" CODEX_HOME="$H/.codex" PATH="$REAL_PATH" codex sandbox "$@" >/dev/null 2>&1)
        }
        refused() { ! boxed "$@"; }
        check 'lead: src refused' refused -- touch src/a
        check 'lead: docs' boxed -- touch docs/a
        check 'lead: tmp' boxed -- mkdir tmp
        check 'lead: README.md' boxed -- touch README.md
        check 'worker: main checkout refused' refused -p worker -- touch src/a
        # shellcheck disable=SC2016 # the inner shell expands the variables
        check 'worker: worktree and commit' boxed -p worker -- sh -c 'git worktree add -b w .claude/worktrees/w && cd .claude/worktrees/w && touch a && git add a && git -c user.name=t -c user.email=t@example.com commit -m w'
    fi
fi
end) 2>&1 | collect &

begin 'Codex: no codex command'; (
mkdir "$H/.codex" "$H/bin"
for tool in sh "$TEST_SH" cat chmod cp cmp curl date dirname mkdir mktemp rm python3; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
RUN_PATH="$H/bin"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$H/.codex/AGENTS.md" "$BLOCK"
check 'no config.toml' missing "$H/.codex/config.toml"
check 'says why' out_has 'need python3 and the codex command'
end) 2>&1 | collect &

PIEXT=extensions/inadarei-claude-code-setup.ts
PIGUARD=claude-code-setup/guard.py

begin 'Pi: fresh install'; (
mkdir -p "$H/.pi/agent"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$H/.pi/agent/AGENTS.md" "$BLOCK"
check 'guard.py' content_is "$H/.pi/agent/$PIGUARD" "$NEWGUARD"
check 'extension' cmp -s "$ROOT/pi/inadarei-claude-code-setup.ts" "$H/.pi/agent/$PIEXT"
check 'no hooks folder: Pi warns about it' missing "$H/.pi/agent/hooks"
check 'no .claude' missing "$H/.claude"
check 'manual step' out_has 'enter /reload'
run_notty
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]
end) 2>&1 | collect &

PIVERSION=.pi/agent/claude-code-setup/version
PICACHE=.pi/agent/claude-code-setup/update-check.json

begin 'Pi: update check, only Pi installed'; (
mkdir -p "$H/.pi/agent/claude-code-setup"
printf '1.0\n' >"$H/$PIVERSION"
printf 'saved\n' >"$H/$PICACHE"
run_notty
check 'exit 0' status_is 0
check 'script' content_is "$H/.pi/agent/claude-code-setup/update_check.py" '# new check'
check 'version' content_is "$H/$PIVERSION" 1.1
check 'new version: saved result deleted' missing "$H/$PICACHE"
check 'no .claude' missing "$H/.claude"
printf 'saved\n' >"$H/$PICACHE"
run_notty
check 'same version: saved result stays' content_is "$H/$PICACHE" saved
end) 2>&1 | collect &

begin 'Pi: a failure in the Claude Code part does not stop the version of Pi'; (
mkdir -p "$H/.claude/claude-code-setup" "$H/.pi/agent/claude-code-setup"
printf '1.0\n' >"$H/$VERSIONFILE"
printf '1.0\n' >"$H/$PIVERSION"
printf '[]\n' >"$H/.claude/settings.json"
run_notty
check 'exit 1' status_is 1
check 'Claude Code: the old version stays' content_is "$H/$VERSIONFILE" 1.0
check 'Pi: new version' content_is "$H/$PIVERSION" 1.1
end) 2>&1 | collect &

begin 'Pi: a failure in the Pi part does not stop the version of Claude Code'; (
mkdir -p "$H/.claude" "$H/.pi/agent/claude-code-setup" "$H/.pi/agent/$PIEXT"
printf '1.0\n' >"$H/$PIVERSION"
printf 'saved\n' >"$H/$PICACHE"
run_notty
check 'exit 1' status_is 1
check 'Claude Code: new version' content_is "$H/$VERSIONFILE" 1.1
check 'Pi: the old version stays' content_is "$H/$PIVERSION" 1.0
check 'Pi: the saved result stays' content_is "$H/$PICACHE" saved
end) 2>&1 | collect &

for part in AGENTS.md hooks/guard.py hooks/guard.sh hooks/update_check.py pi/inadarei-claude-code-setup.ts VERSION; do
    begin "Pi: $part is not downloaded, so the version does not change"; (
    mkdir -p "$H/.pi/agent/claude-code-setup"
    printf '1.0\n' >"$H/$PIVERSION"
    copy_of "$SRC" "$H/bad"
    rm "$H/bad/$part"
    URL="file://$H/bad"
    run_notty
    check 'exit 1' status_is 1
    check 'the old version stays' content_is "$H/$PIVERSION" 1.0
    end) 2>&1 | collect &
done

PIOLD=extensions/claude-code-setup.ts
# pi_old: an installation with the first name of the extension.
pi_old() {
    mkdir -p "$H/.pi/agent/extensions" "$H/.pi/agent/claude-code-setup"
    printf '%s\n%s\n' '// Part of claude-code-setup. Sends each tool call of Pi to guard.py and obeys the answer.' '// old' >"$H/.pi/agent/$PIOLD"
    printf '# old\n' >"$H/.pi/agent/$PIGUARD"
    cp "$H/.pi/agent/$PIOLD" "$H/old.ts"
}
old_stays() { cmp -s "$H/old.ts" "$H/.pi/agent/$PIOLD"; }

begin 'Pi: the new name replaces the old one'; (
pi_old
run_notty
check 'exit 0' status_is 0
check 'new file' cmp -s "$ROOT/pi/inadarei-claude-code-setup.ts" "$H/.pi/agent/$PIEXT"
check 'old file removed' missing "$H/.pi/agent/$PIOLD"
check 'one extension' [ "$(ls -A "$H/.pi/agent/extensions")" = inadarei-claude-code-setup.ts ]
check 'says so' out_has "Removed:
  $H/.pi/agent/$PIOLD (the old name of our Pi extension; the new name is inadarei-claude-code-setup.ts)"
check 'manual step' out_has 'start pi again, or enter /reload'
run_notty
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]
end) 2>&1 | collect &

begin 'Pi: the new file is already there, and the old one too'; (
mkdir -p "$H/.pi/agent"
run_notty
pi_old
cp "$SRC/hooks/guard.py" "$H/.pi/agent/$PIGUARD"
run_notty
check 'old file removed' missing "$H/.pi/agent/$PIOLD"
check 'new file stays' [ -f "$H/.pi/agent/$PIEXT" ]
check 'manual step' out_has 'start pi again, or enter /reload'
check 'not up to date' out_lacks "$UPTODATE"
end) 2>&1 | collect &

for mine in 'mine' '// my copy. // Part of claude-code-setup.' ''; do
    begin "Pi: a file of the user with the old name stays: '$mine'"; (
    pi_old
    printf '%s' "$mine" >"$H/.pi/agent/$PIOLD"
    cp "$H/.pi/agent/$PIOLD" "$H/old.ts"
    run_notty
    check 'exit 0' status_is 0
    check 'new file' [ -f "$H/.pi/agent/$PIEXT" ]
    check 'the file stays' old_stays
    check 'nothing removed' out_lacks 'Removed'
    run_notty
    check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]
    end) 2>&1 | collect &
done

begin 'Pi: the old name is a link to our file: only the link is removed'; (
pi_old
mkdir "$H/dotfiles"
mv "$H/.pi/agent/$PIOLD" "$H/dotfiles/ext.ts"
ln -s "$H/dotfiles/ext.ts" "$H/.pi/agent/$PIOLD"
run_notty
check 'exit 0' status_is 0
check 'link removed' missing "$H/.pi/agent/$PIOLD"
check 'target stays' cmp -s "$H/old.ts" "$H/dotfiles/ext.ts"
check 'says so' out_has 'only the link is removed, its target stays'
end) 2>&1 | collect &

begin 'Pi: the new name is a link to the old file: nothing is removed'; (
pi_old
ln -s claude-code-setup.ts "$H/.pi/agent/$PIEXT"
run_notty
check 'exit 0' status_is 0
check 'the extension is there' cmp -s "$ROOT/pi/inadarei-claude-code-setup.ts" "$H/.pi/agent/$PIEXT"
check 'nothing removed' out_lacks 'Removed'
run_notty
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]
end) 2>&1 | collect &

for bad in hooks/guard.py pi/inadarei-claude-code-setup.ts; do
    for text in '' '<html>error</html>'; do
        begin "Pi: failed upgrade, downloaded $bad is '$text': the old extension stays"; (
        pi_old
        [ "$bad" != hooks/guard.py ] || rm "$H/.pi/agent/$PIGUARD"
        copy_of "$SRC" "$H/bad"
        printf '%s' "$text" >"$H/bad/$bad"
        URL="file://$H/bad"
        run_notty
        check 'exit 1' status_is 1
        check 'old file stays' old_stays
        check 'no new file' missing "$H/.pi/agent/$PIEXT"
        check 'nothing removed' out_lacks 'Removed'
        end) 2>&1 | collect &
    done
done

begin 'Pi: the new file cannot be written: the old extension stays'; (
pi_old
mkdir "$H/.pi/agent/$PIEXT"
run_notty
check 'exit 1' status_is 1
check 'old file stays' old_stays
end) 2>&1 | collect &

begin 'Pi: the old file cannot be removed'; (
pi_old
mkdir "$H/bin"
printf '#!/bin/sh\ncase "$*" in *extensions/claude-code-setup.ts) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v rm)" >"$H/bin/rm"
chmod +x "$H/bin/rm"
RUN_PATH="$H/bin:$RUN_PATH"
run_notty
check 'exit 1' status_is 1
check 'reported' out_has 'cannot remove the old Pi extension'
check 'the version is not saved' missing "$H/$PIVERSION"
RUN_PATH="$WORK/stub:$REAL_PATH"
run_notty
check 'next run: removed' missing "$H/.pi/agent/$PIOLD"
check 'next run: exit 0' status_is 0
end) 2>&1 | collect &

begin 'Pi: no agent folder'; (
mkdir "$H/.pi"
run_notty
check 'tells the user' out_has 'No tool folder found'
check 'names the folder' out_has "$H/.pi/agent"
check 'writes nothing' [ -z "$(ls -A "$H/.pi")" ]
end) 2>&1 | collect &

# shellcheck disable=SC2088 # Pi also accepts a literal ~
for where in "custom pi" "~/custom pi"; do
    begin "Pi: PI_CODING_AGENT_DIR is '$where'"; (
    mkdir -p "$H/custom pi" "$H/.pi/agent"
    case "$where" in "~"*) PIDIR="$where" ;; *) PIDIR="$H/$where" ;; esac
    run_notty
    check 'exit 0' status_is 0
    check 'extension' [ -f "$H/custom pi/$PIEXT" ]
    check 'guard.py' [ -f "$H/custom pi/$PIGUARD" ]
    check 'not in the default folder' [ -z "$(ls -A "$H/.pi/agent")" ]
    end) 2>&1 | collect &
done

begin 'Pi: the file of the user gets a question, our files do not'; (
mkdir -p "$H/.pi/agent/extensions" "$H/.pi/agent/claude-code-setup"
printf 'mine\n' >"$H/.pi/agent/AGENTS.md"
printf 'mine\n' >"$H/.pi/agent/extensions/mine.ts"
printf '{"theme": "mine"}\n' >"$H/.pi/agent/settings.json"
printf '# old\n' >"$H/.pi/agent/$PIGUARD"
printf '// old\n' >"$H/.pi/agent/$PIEXT"
run_tty n
check 'question' out_has '/.pi/agent/AGENTS.md needs one addition:'
check 'no: AGENTS.md stays' content_is "$H/.pi/agent/AGENTS.md" mine
check 'guard.py replaced' content_is "$H/.pi/agent/$PIGUARD" "$NEWGUARD"
check 'extension replaced' cmp -s "$ROOT/pi/inadarei-claude-code-setup.ts" "$H/.pi/agent/$PIEXT"
check 'no backup of guard.py' backup_count "$H/.pi/agent/$PIGUARD" 0
check 'no backup of the extension' backup_count "$H/.pi/agent/$PIEXT" 0
run_tty y
check 'yes: AGENTS.md' content_is "$H/.pi/agent/AGENTS.md" "mine

$BLOCK"
check 'yes: backup' some_backup_is "$H/.pi/agent/AGENTS.md" mine
check 'other extension stays' content_is "$H/.pi/agent/extensions/mine.ts" mine
check 'settings stay' content_is "$H/.pi/agent/settings.json" '{"theme": "mine"}'
end) 2>&1 | collect &

for bad in hooks/guard.py pi/inadarei-claude-code-setup.ts; do
    for text in '' '<html>error</html>'; do
        begin "Pi: downloaded $bad is '$text'"; (
        mkdir -p "$H/.pi/agent"
        copy_of "$SRC" "$H/bad"
        printf '%s' "$text" >"$H/bad/$bad"
        URL="file://$H/bad"
        run_notty
        check 'exit 1' status_is 1
        check 'no extension' missing "$H/.pi/agent/$PIEXT"
        check 'reported' out_has "$H/.pi/agent/$PIEXT ("
        printf '# old\n' >"$WORK/old$case_no"
        mkdir -p "$H/.pi/agent/extensions" "$H/.pi/agent/claude-code-setup"
        cp "$WORK/old$case_no" "$H/.pi/agent/$PIGUARD"
        cp "$WORK/old$case_no" "$H/.pi/agent/$PIEXT"
        run_notty
        check 'update: exit 1' status_is 1
        case "$bad" in *guard.py) f="$PIGUARD" ;; *) f="$PIEXT" ;; esac
        check 'update: the installed file stays' content_is "$H/.pi/agent/$f" '# old'
        end) 2>&1 | collect &
    done
done

begin 'Pi: no python3'; (
mkdir -p "$H/.pi/agent" "$H/bin"
for tool in sh "$TEST_SH" cat chmod cp cmp curl date mkdir mktemp rm; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
RUN_PATH="$H/bin"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$H/.pi/agent/AGENTS.md" "$PLAINBLOCK"
check 'no extension' missing "$H/.pi/agent/extensions"
check 'says why' out_has 'The Pi extension is not installed'
check 'not up to date' out_lacks "$UPTODATE"
end) 2>&1 | collect &

begin 'Pi: AGENTS.override.md hides our file'; (
mkdir -p "$H/.pi/agent"
printf 'mine\n' >"$H/.pi/agent/AGENTS.override.md"
run_notty
check 'warning' out_has 'ignores our AGENTS.md'
check 'not changed' content_is "$H/.pi/agent/AGENTS.override.md" mine
end) 2>&1 | collect &

# project <description>: a new case with an empty Git repository in $P. The name has a space.
project() {
    begin "project: $1"
    P="$WORK/project$case_no/my project"
    mkdir -p "$P/sub folder"
    git init -q -b main "$P"
}
# in_project <answers or notty> [folder]: run the installer with --project.
in_project() {
    back=$(pwd)
    cd "${2:-$P}" || exit 1
    case "$1" in
        notty) run notty "$TEST_SH" "$ROOT/installer.sh" --project ;;
        *) run tty "$1" "$TEST_SH" "$ROOT/installer.sh" --project ;;
    esac
    cd "$back" || exit 1
}
PFILES='.claude-code-setup/guard.sh .claude-code-setup/guard.py .claude/settings.json .codex/hooks.json .codex/rules/claude-code-setup.rules .pi/extensions/inadarei-claude-code-setup.ts'
project_is_empty() { [ -z "$(git -C "$P" status --porcelain --ignored)" ]; }
# up_to_date: a second run changes nothing and asks nothing.
up_to_date() {
    git -C "$P" add -A -f
    in_project 'y,y,y,y,y,y'
    check 'second run: exit 0' status_is 0
    check 'second run: the line' out_has "$UPTODATE"
    check 'second run: no question' out_lacks '[N/y]'
    check 'second run: no change' git -C "$P" diff --quiet
}
backups() { [ "$(find "$P/.git" -path '*claude-code-setup-backups/*' -type f | grep -c .)" -eq "$1" ]; }
project_settings_ok() {
    "$PYTHON" - "$P" <<'PY'
import json, os, sys
claude, codex = (json.load(open(os.path.join(sys.argv[1], f))) for f in (".claude/settings.json", ".codex/hooks.json"))
OURS = json.loads(os.environ["PROJECT_ENTRIES"])
ours = lambda tool, start, folder: OURS[tool][start]
hooks = lambda tool, folder: {"PreToolUse": [ours(tool, False, folder)], "SessionStart": [ours(tool, True, folder)]}
assert claude == {"hooks": hooks("claude", "${CLAUDE_PROJECT_DIR}"), "permissions": {"deny": json.loads(os.environ["SECRETS"])}}, claude
assert codex == {"hooks": hooks("codex", "$(git rev-parse --show-toplevel)")}, codex
PY
}

project 'new, from a subfolder'; (
mkdir "$H/.claude" "$H/.codex"
printf 'mine\n' >"$H/.claude/CLAUDE.md"
in_project notty "$P/sub folder"
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$P/AGENTS.md" "# AGENTS.md

## About this project

Write here what the project does, its structure, and its commands.

$BLOCK"
for f in $PFILES; do
    check "$f" [ -s "$P/$f" ]
    check "$f: listed" out_has "  $f"
done
check 'settings' project_settings_ok
check 'guard.py' content_is "$P/.claude-code-setup/guard.py" "$NEWGUARD"
check 'no allow rule for Codex' [ "$(grep -c '"allow"' "$P/.codex/rules/claude-code-setup.rules")" -eq 0 ]
check 'prompt and forbidden rules' [ "$(grep -cE '"(prompt|forbidden)"' "$P/.codex/rules/claude-code-setup.rules")" -eq "$(grep -cE '"(prompt|forbidden)"' "$ROOT/codex/claude-code-setup.rules")" ]
check 'no Codex configuration' missing "$P/.codex/config.toml"
check 'the extension knows its place' grep -q '^const PROJECT = true;' "$P/.pi/extensions/inadarei-claude-code-setup.ts"
check '.gitignore' content_is "$P/.gitignore" '.claude/worktrees/'
check 'no CLAUDE.md' missing "$P/CLAUDE.md"
check 'no settings.local.json' missing "$P/.claude/settings.local.json"
check 'nothing in the subfolder' [ -z "$(ls -A "$P/sub folder")" ]
check 'home folder not changed' [ "$(cd "$H" && find . | sort | tr '\n' ' ')" = '. ./.claude ./.claude/CLAUDE.md ./.codex ' ]
check 'no commit' [ -z "$(git -C "$P" rev-list --all)" ]
check 'steps for the team' out_has 'Each teammate needs python3'
check 'sentence for an agent' out_has 'Read this repository and complete the section'
check 'next step' out_has 'Examine the changes and commit them'
check 'temporary files removed' tmp_is_clean
check 'the CLAUDE.md of the user gives no warning' out_lacks 'Warning'
up_to_date
end) 2>&1 | collect &

project 'a linked worktree'; (
git -C "$P" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m x
git -C "$P" worktree add -q -b w "$P/.claude/worktrees/w"
in_project notty "$P/.claude/worktrees/w"
check 'exit 0' status_is 0
check 'files in the worktree' [ -s "$P/.claude/worktrees/w/.claude/settings.json" ]
check 'not in the main checkout' missing "$P/AGENTS.md"
end) 2>&1 | collect &

begin 'project: not in a Git repository'; (
P="$WORK/no-git$case_no"
mkdir "$P"
in_project y
check 'exit 1' status_is 1
check 'says why' out_has 'not in a Git repository'
check 'nothing changed' [ -z "$(ls -A "$P")" ]
end) 2>&1 | collect &

begin 'project: the home folder is the repository'; (
git init -q "$H"
mkdir "$H/sub"
in_project y "$H/sub"
check 'exit 1' status_is 1
check 'says why' out_has 'is your home folder'
check 'nothing changed' [ -z "$(git -C "$H" status --porcelain)" ]
end) 2>&1 | collect &

for options in --projects project '--project x' '-h'; do
    begin "option '$options'"; (
    mkdir "$H/.claude"
    # shellcheck disable=SC2086 # the words are separate arguments
    run notty "$TEST_SH" "$ROOT/installer.sh" $options
    check 'exit 2' status_is 2
    check 'usage' out_has 'Usage: installer.sh'
    check 'nothing changed' [ -z "$(ls -A "$H/.claude")" ]
    end) 2>&1 | collect &
done

project 'script from a pipe'; (
cd "$P" || exit 1
# shellcheck disable=SC2016 # the inner shell expands the variables
run notty sh -c 'cat "$1" | "$2" -s -- --project' - "$ROOT/installer.sh" "$TEST_SH"
cd "$ROOT" || exit 1
check 'exit 0' status_is 0
check 'settings' project_settings_ok
end) 2>&1 | collect &

project 'no python3'; (
mkdir "$H/bin"
for tool in sh "$TEST_SH" git cat chmod cp cmp curl date dirname grep mkdir mktemp rm sed tr; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
RUN_PATH="$H/bin"
in_project y
check 'exit 1' status_is 1
check 'says why' out_has 'needs python3'
check 'nothing changed' project_is_empty
end) 2>&1 | collect &

for bad in AGENTS.md hooks/guard.py codex/claude-code-setup.rules pi/inadarei-claude-code-setup.ts; do
    for text in '' '<html>error</html>'; do
        [ "$bad$text" != 'AGENTS.md<html>error</html>' ] || continue
        project "downloaded $bad is '$text': nothing is changed"; (
        copy_of "$SRC" "$H/bad"
        printf '%s' "$text" >"$H/bad/$bad"
        URL="file://$H/bad"
        in_project 'y,y'
        check 'exit 1' status_is 1
        check 'reported' out_has 'a download failed. Nothing is changed'
        check 'nothing changed' project_is_empty
        end) 2>&1 | collect &
    done
done

project 'test command from the Makefile'; (
printf 'x: y\ntest: x\n\ttrue\n' >"$P/Makefile"
printf '{"scripts": {"test": "jest"}}\n' >"$P/package.json"
in_project notty
# shellcheck disable=SC2016 # the backquotes are part of the Markdown
check 'make test' grep -Fqx -- '- Run the tests: `make test`' "$P/AGENTS.md"
end) 2>&1 | collect &
for script in jest 'echo \"Error: no test specified\" \&\& exit 1'; do
    project "test command from package.json: $script"; (
    printf 'tests: x\ntest := a\n' >"$P/Makefile"
    printf '{"scripts": {"test": "%s"}}\n' "$(printf '%s' "$script" | sed 's/\\&/\&/g')" >"$P/package.json"
    in_project notty
    # shellcheck disable=SC2016
    case "$script" in
        jest) check 'npm test' grep -Fqx -- '- Run the tests: `npm test`' "$P/AGENTS.md" ;;
        *) check 'no false command' [ "$(grep -c 'Run the tests: ' "$P/AGENTS.md")" -eq 0 ] ;;
    esac
    end) 2>&1 | collect &
done

project 'AGENTS.md of the team: the block is added at the end'; (
printf '# Ours\n\ntext' >"$P/AGENTS.md"
in_project ''
check 'question' out_has '
AGENTS.md needs one addition:
  - our instructions, in one block at the end of the file
All other text stays. We make a backup first.
Should I add it [N/y] '
check 'no: not changed' content_is "$P/AGENTS.md" '# Ours

text'
check 'no: skipped' out_has 'Skipped'
check 'no: no backup' backups 0
in_project notty
check 'no terminal: not changed' content_is "$P/AGENTS.md" '# Ours

text'
in_project y
check 'yes' content_is "$P/AGENTS.md" "# Ours

text

$BLOCK"
check 'one backup in the Git folder' backups 1
check 'backup content' some_backup_is "$P/.git/claude-code-setup-backups/AGENTS.md" '# Ours

text'
check 'the output names the backup' out_has 'AGENTS.md (changed; backup: .git/claude-code-setup-backups/AGENTS.md.backup.'
check 'no backup that Git can commit' [ -z "$(git -C "$P" status --porcelain -uall | grep backup)" ]
check 'no sentence for an agent' out_lacks 'About this project'
up_to_date
end) 2>&1 | collect &

project 'update: only the block changes'; (
printf 'before\n%s\nafter\n' "$(block_of 'old text')" >"$P/AGENTS.md"
in_project y
check 'question' out_has '  - the new version of our instructions, only between the two marker comments
All other text stays.'
check 'only the block' content_is "$P/AGENTS.md" "before
$BLOCK
after"
up_to_date
end) 2>&1 | collect &

project 'Windows line ends stay'; (
printf 'a\r\nb\r\n' >"$P/AGENTS.md"
in_project y
check 'all lines have CRLF' [ "$(grep -c '' "$P/AGENTS.md")" -eq "$(grep -c "$(printf '\r')" "$P/AGENTS.md")" ]
up_to_date
end) 2>&1 | collect &

for damage in "$BLOCKSTART" "$BLOCKEND" "$BLOCK
$BLOCK" "$BLOCKEND
$BLOCKSTART" "x $BLOCKSTART
$BLOCKEND"; do
    project 'damaged markers'; (
    printf 'text\n%s\n' "$damage" >"$P/AGENTS.md"
    printf 'test:\n' >"$P/Makefile"
    cp "$P/AGENTS.md" "$H/old.md"
    in_project 'n,y'
    check 'exit 1' status_is 1
    check 'question' out_has "$(question_for AGENTS.md "$DAMAGED")"
    check 'not changed' cmp -s "$P/AGENTS.md" "$H/old.md"
    check 'says why' out_has 'marker comments of inadarei-claude-code-setup are damaged'
    check 'the other files are there' project_settings_ok
    in_project notty
    check 'no terminal: exit 1' status_is 1
    check 'no terminal: not changed' cmp -s "$P/AGENTS.md" "$H/old.md"
    check 'no: no backup' backups 0
    in_project y
    cd "$P" || exit 1
    # shellcheck disable=SC2016 # the backquotes are part of the Markdown
    check_reset AGENTS.md "$H/old.md" "$P/.git/claude-code-setup-backups/AGENTS.md" "$DAMAGED" '# AGENTS.md

## About this project

- Run the tests: `make test`

'"$BLOCK"
    check 'yes: sentence for an agent' out_has 'Read this repository and complete the section'
    up_to_date
    mv AGENTS.md "$H/reset.md"
    in_project notty
    check 'yes: equal to a first installation' cmp -s AGENTS.md "$H/reset.md"
    end) 2>&1 | collect &
done

project 'CLAUDE.md with damaged markers: no new file is offered'; (
printf 'text\n%s\n' "$BLOCKSTART" >"$P/CLAUDE.md"
cp "$P/CLAUDE.md" "$H/old.md"
in_project y
check 'exit 1' status_is 1
check 'no question' out_lacks '[N/y]'
check 'says why' out_has "Error: CLAUDE.md: $DAMAGED"
check 'reported' out_has 'CLAUDE.md (cannot merge the settings safely; file not changed)'
check 'not changed' cmp -s "$P/CLAUDE.md" "$H/old.md"
check 'no backup' backups 0
end) 2>&1 | collect &

project 'CLAUDE.md without an import'; (
# shellcheck disable=SC2016
printf 'See `@AGENTS.md`.\n```\n@AGENTS.md\n```\n' >"$P/CLAUDE.md"
cp "$P/CLAUDE.md" "$H/old.md"
in_project n
check 'question' out_has 'CLAUDE.md needs one addition:
  - the line @AGENTS.md: without it, Claude Code does not read AGENTS.md'
check 'no: not changed' cmp -s "$H/old.md" "$P/CLAUDE.md"
in_project y
check 'yes: added' [ "$(tail -n 1 "$P/CLAUDE.md")" = '@AGENTS.md' ]
check 'yes: the text stays' [ "$(head -n 4 "$P/CLAUDE.md")" = "$(cat "$H/old.md")" ]
check 'backup' backups 1
check 'no warning' out_lacks 'Warning'
up_to_date
end) 2>&1 | collect &

project '.claude/CLAUDE.md gets the correct path'; (
mkdir "$P/.claude"
printf 'x\n' >"$P/.claude/CLAUDE.md"
in_project y
check 'added' content_is "$P/.claude/CLAUDE.md" 'x

@../AGENTS.md'
up_to_date
end) 2>&1 | collect &

for import in '@AGENTS.md' 'Read @./AGENTS.md now'; do
    project "CLAUDE.md has the import '$import'"; (
    printf '%s\n' "$import" >"$P/CLAUDE.md"
    in_project y
    check 'not changed' content_is "$P/CLAUDE.md" "$import"
    check 'no question' out_lacks '[N/y]'
    end) 2>&1 | collect &
done

project 'CLAUDE.md is a link to AGENTS.md, and the other way'; (
ln -s AGENTS.md "$P/CLAUDE.md"
in_project y
check 'link stays' [ -L "$P/CLAUDE.md" ]
check 'no question' out_lacks '[N/y]'
end) 2>&1 | collect &
project 'AGENTS.md is a link to CLAUDE.md'; (
printf 'x\n' >"$P/CLAUDE.md"
ln -s CLAUDE.md "$P/AGENTS.md"
in_project y
check 'link stays' [ -L "$P/AGENTS.md" ]
check 'block in the target' content_is "$P/CLAUDE.md" "x

$BLOCK"
up_to_date
end) 2>&1 | collect &

project 'CLAUDE.local.md and a CLAUDE.md above: only a warning'; (
printf 'x\n' >"$P/CLAUDE.local.md"
printf 'x\n' >"$P/../CLAUDE.md"
in_project y
check 'exit 0' status_is 0
check 'warning: local' out_has 'my project/CLAUDE.local.md and thus does not read AGENTS.md'
check 'warning: above' out_has "project$case_no/CLAUDE.md and thus does not read AGENTS.md"
check 'local file stays' content_is "$P/CLAUDE.local.md" x
check 'no CLAUDE.md' missing "$P/CLAUDE.md"
end) 2>&1 | collect &

project 'AGENTS.override.md: a warning'; (
printf 'x\n' >"$P/AGENTS.override.md"
in_project notty
check 'warning' out_has 'Codex and Pi read AGENTS.override.md'
end) 2>&1 | collect &

project 'existing settings stay'; (
mkdir "$P/.claude" "$P/.codex"
printf '%s\n' '{"env": {"A": "b"}, "permissions": {"ask": ["Bash(sudo *)"], "deny": ["WebFetch"]}, "hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "p"}]}]}}' >"$P/.claude/settings.json"
printf 'mine\n' >"$P/.claude/settings.local.json"
printf '%s\n' '{"hooks": {"Stop": [], "PreToolUse": [{"hooks": [{"type": "command", "command": "q"}]}]}}' >"$P/.codex/hooks.json"
in_project 'y,y'
check 'exit 0' status_is 0
check 'values' "$PYTHON" -c 'import json, os, sys
c, x = (json.load(open(sys.argv[1] + f)) for f in ("/.claude/settings.json", "/.codex/hooks.json"))
assert c["env"] == {"A": "b"} and c["permissions"] == {"ask": ["Bash(sudo *)"], "deny": ["WebFetch"] + json.loads(os.environ["SECRETS"])}
assert [len(d["hooks"]["PreToolUse"]) for d in (c, x)] == [2, 2] and c["hooks"]["PreToolUse"][0]["hooks"][0]["command"] == "p"
assert x["hooks"]["Stop"] == [] and x["hooks"]["PreToolUse"][0]["hooks"][0]["command"] == "q"' "$P"
check 'settings.local.json stays' content_is "$P/.claude/settings.local.json" mine
check 'two backups' backups 2
up_to_date
end) 2>&1 | collect &

project 'settings that are not valid'; (
mkdir "$P/.claude"
printf '{"a": ' >"$P/.claude/settings.json"
in_project y
check 'exit 1' status_is 1
check 'not changed' content_is "$P/.claude/settings.json" '{"a": '
check 'reported' out_has '.claude/settings.json (cannot merge the settings safely'
end) 2>&1 | collect &

project 'our files are replaced with no question'; (
in_project notty
write_old() { [ -f "$1" ] && printf '# old\n' >"$1"; }
for f in .claude-code-setup/guard.py .codex/rules/claude-code-setup.rules .pi/extensions/inadarei-claude-code-setup.ts; do
    check "old file: $f" write_old "$P/$f"
done
in_project notty
check 'guard.py' content_is "$P/.claude-code-setup/guard.py" "$NEWGUARD"
check 'extension' grep -q '^const PROJECT = true;' "$P/.pi/extensions/inadarei-claude-code-setup.ts"
check 'no backup' backups 0
up_to_date
end) 2>&1 | collect &

project '.gitignore of the team'; (
printf 'node_modules' >"$P/.gitignore"
in_project n
check 'question' out_has '  - the line .claude/worktrees/: workers make their worktrees there'
check 'no: not changed' content_is "$P/.gitignore" node_modules
in_project y
check 'yes' content_is "$P/.gitignore" 'node_modules
.claude/worktrees/'
up_to_date
end) 2>&1 | collect &

project 'the global ignore file of one user does not count'; (
mkdir -p "$H/.config/git"
printf '.claude/worktrees/\n' >"$H/.config/git/ignore"
in_project notty
check '.gitignore' content_is "$P/.gitignore" '.claude/worktrees/'
end) 2>&1 | collect &

project 'Git ignores our files'; (
printf '.claude/\n' >"$P/.gitignore"
in_project y
check 'not changed' content_is "$P/.gitignore" '.claude/'
check 'warning' out_has 'Git ignores these files, so your team does not get them. Examine .gitignore:
  .claude/settings.json'
end) 2>&1 | collect &

for link in .claude AGENTS.md; do
    project "$link leads out of the project"; (
    mkdir "$H/.claude"
    printf 'mine\n' >"$H/.claude/CLAUDE.md"
    case "$link" in .claude) ln -s "$H/.claude" "$P/.claude" ;; *) ln -s "$H/.claude/CLAUDE.md" "$P/AGENTS.md" ;; esac
    in_project 'y,y,y'
    check 'exit 1' status_is 1
    check 'says why' out_has 'lead out of the project. Nothing is changed'
    check 'home folder not changed' [ "$(cd "$H" && find . | sort | tr '\n' ' ')" = '. ./.claude ./.claude/CLAUDE.md ' ]
    check 'target not changed' content_is "$H/.claude/CLAUDE.md" mine
    check 'project not changed' [ "$(git -C "$P" status --porcelain)" = "?? $link" ]
    end) 2>&1 | collect &
done

# ---- Uninstall (ADR-39). The sources are the real files, because the uninstaller examines the contents. ----
# The output has a ~ for the home folder.
T='~'

YES='y,y,y,y,y,y,y,y,y,y,y,y'
NOTHING='Nothing of this setup is installed here.'
# uninstall_run <answers or notty> [other options]
uninstall_run() {
    answers="$1"
    shift
    case "$answers" in
        notty) run notty "$TEST_SH" "$ROOT/installer.sh" "$@" --uninstall ;;
        *) run tty "$answers" "$TEST_SH" "$ROOT/installer.sh" "$@" --uninstall ;;
    esac
}
in_project_remove() { # <answers or notty>
    back=$(pwd)
    cd "$P" || exit 1
    uninstall_run "$1" --project
    cd "$back" || exit 1
}
# state.py save <folder> <file>: each file, link, and folder, without the backups.
# state.py changed <folder> <file>: the paths that are different now.
# state.py named <folder>: the paths that the summary on standard input names.
# state.py healthy <folder>: no entry points to a missing script, and Pi has its guard.
cat >"$WORK/state.py" <<'PY'
import json, os, re, shlex, sys
action, top = sys.argv[1:3]

def state():
    found = {}
    for folder, folders, files in os.walk(top):
        if ".git" in folders:
            folders.remove(".git")
        for n in folders + files:
            p = os.path.join(folder, n)
            if ".backup." in n:
                continue
            found[os.path.relpath(p, top)] = "link " + os.readlink(p) if os.path.islink(p) else "folder" if os.path.isdir(p) else open(p, "rb").read().decode("utf-8", "replace")
    return found

if action == "save":
    json.dump(state(), open(sys.argv[3], "w"))
elif action == "changed":
    old, new = json.load(open(sys.argv[3])), state()
    print("\n".join(sorted(p for p in set(old) | set(new) if old.get(p) != new.get(p))))
elif action == "named":
    text = sys.stdin.read().split("Please confirm")[0]
    paths = re.findall(r"(?m)^  (?:Delete|Rename to a backup|Change): (.*?)(?:\. Remove from it:|/? \(.*\))?$", text)
    print("\n".join(sorted({os.path.relpath(p.replace("~", top, 1) if p[0] == "~" else os.path.join(top, p), top) for p in paths})))
else:
    texts = []
    for name in (".claude/settings.json", ".codex/hooks.json"):
        if os.path.exists(os.path.join(top, name)):
            for entries in json.load(open(os.path.join(top, name))).get("hooks", {}).values():
                texts += [h["command"] for e in entries for h in e.get("hooks", [])]
    for name in (".gemini/config/hooks.json", ".agents/hooks.json"):  # Antigravity: hook sets (ADR-44)
        if os.path.exists(os.path.join(top, name)):
            for events in json.load(open(os.path.join(top, name))).values():
                texts += [h["command"] for entries in events.values() if isinstance(entries, list) for e in entries for h in e.get("hooks", [e])]
    config = os.path.join(top, ".codex/config.toml")
    if os.path.exists(config):
        texts += [json.loads(v) for v in re.findall(r'(?m)^command = (".*")$', open(config).read())]
    for t in texts:
        for w in shlex.split(t.replace("$HOME", top).replace("${CLAUDE_PROJECT_DIR}", top).replace("$(git rev-parse --show-toplevel)", top)):
            assert not w.endswith((".py", ".sh")) or os.path.exists(w), "%s is missing" % w
    for pi in (".pi", ".pi/agent"):
        for n in ("inadarei-claude-code-setup.ts", "claude-code-setup.ts"):
            e = os.path.join(top, pi, "extensions", n)
            text = open(e).read() if os.path.exists(e) else ""
            if "const PROJECT = true;" in text and ".claude-code-setup/guard.sh" in text:  # ADR-41
                assert os.path.exists(os.path.join(top, ".claude-code-setup/guard.sh")), "Pi has no launcher"
            else:
                assert "guard.py" not in text or os.path.exists(os.path.join(top, pi, "claude-code-setup/guard.py")), "Pi has no guard"
PY
freeze "$WORK/state.py"
state() { "$PYTHON" "$WORK/state.py" "$@"; }
healthy() { state healthy "$1"; }
unchanged() { c=$(state changed "$1" "$2") && [ -z "$c" ]; } # <folder> <saved state>
# summary_agrees <folder>: the summary in OUT names the files that changed after the installation. If not, print the two lists.
summary_agrees() {
    printf '%s\n' "$OUT" | state named "$1" >"$WORK/named$case_no" || return 1
    state changed "$1" "$WORK/after$case_no" >"$WORK/changed$case_no" || return 1
    cmp -s "$WORK/named$case_no" "$WORK/changed$case_no" && return 0
    printf '    named in the summary:\n'
    cat -v "$WORK/named$case_no" | sed 's/^/      /' # -v: show control characters
    printf '    changed:\n'
    sed 's/^/      /' "$WORK/changed$case_no"
    printf '    difference (< only named, > only changed):\n'
    diff "$WORK/named$case_no" "$WORK/changed$case_no" | cat -v | sed 's/^/      /'
    return 1
}
all_backups() { find "$1" -name '*.backup.*' | grep -c .; }

# user_files: a home folder with the files of a user, from before the installation.
user_files() {
    mkdir -p "$H/.claude/hooks" "$H/.codex/rules" "$H/.pi/agent/extensions" "$H/.gemini/config" "$H/.grok"
    # shellcheck disable=SC2016 # Claude Code expands the variable
    printf '%s\n' '{"model": "m", "env": {"A": "b"}, "permissions": {"allow": ["Bash(ls *)"], "deny": ["WebFetch"]}, "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "python3 \"$HOME/.claude/hooks/mine.py\""}]}], "Stop": []}}' >"$H/.claude/settings.json"
    printf '{"mine": 1}\n' >"$H/.claude/settings.local.json"
    printf '# mine\n' >"$H/.claude/hooks/mine.py"
    printf 'my instructions\n' >"$H/.claude/CLAUDE.md"
    printf 'prefix_rule(pattern=["ls"], decision="allow")\n' >"$H/.codex/rules/default.rules"
    printf '// mine\n' >"$H/.pi/agent/extensions/mine.ts"
    cat >"$H/.codex/config.toml" <<'TOML'
# my comment
model = "m" # keep this
sandbox_mode = "workspace-write"

[sandbox_workspace_write]
writable_roots = ["/data/a b"]

[features]
other = true

[[hooks.PreToolUse]]
matcher = "Bash"

[[hooks.PreToolUse.hooks]]
type = "command"
command = "mine"

[projects."/x"]
trust_level = "trusted"
TOML
    cp "$H/.claude/settings.json" "$WORK/settings$case_no.json"
    state save "$H" "$WORK/before$case_no"
}
installed_home() { # [source]: a home folder of a user, and the installation
    user_files
    URL="${1:-file://$ROOT}"
    run tty "$YES" "$TEST_SH" "${2:-$ROOT/installer.sh}"
    check 'installation: exit 0' status_is 0
    check 'installation: the guard' grep -Eq 'hooks/guard.py|claude-code-setup/guard.sh' "$H/.claude/settings.json" "$H/.codex/config.toml"
    check 'installation: state saved' state save "$H" "$WORK/after$case_no"
    old_backups=$(all_backups "$H")
    URL='file:///no-download' # the uninstaller must not need one
}
same_json() { "$PYTHON" -c 'import json, sys; a, b = (json.load(open(f)) for f in sys.argv[1:]); sys.exit(a != b)' "$1" "$2"; }
codex_after='# my comment
model = "m" # keep this
approval_policy = "on-request"
approvals_reviewer = "user"

[features]
network_proxy = true
other = true

[[hooks.PreToolUse]]
matcher = "Bash"

[[hooks.PreToolUse.hooks]]
type = "command"
command = "mine"

[projects."/x"]
trust_level = "trusted"'
home_is_back() {
    check 'settings.json has the old values' same_json "$WORK/settings$case_no.json" "$H/.claude/settings.json"
    check 'config.toml' content_is "$H/.codex/config.toml" "$codex_after"
    # settings.json has only a different layout. The installers before 1.4 replaced the instructions of the user.
    check 'all other files are as before' [ "$(state changed "$H" "$WORK/before$case_no" | tr '\n' ' ')" = "${1:-}.claude/settings.json .codex/config.toml .codex/hooks " ]
}

for version in now v1.0 v1.1 v1.2 v1.3 v1.5; do
    [ "$version" = now ] || [ "$OLD" = yes ] || continue
    begin "uninstall: $version, the settings of the user come back"; (
    source="$ROOT"
    [ "$version" = now ] || source="$WORK/$version"
    installed_home "file://$source" "$source/installer.sh"
    [ "$version" = now ] || URL="file://$SRC" # for the old texts
    uninstall_run "$YES"
    check 'exit 0' status_is 0
    check 'opening' out_has "
This will remove inadarei's Claude Code Setup from your system.
Below is the overall plan for everything staged to be removed.
You will get a chance to confirm individual steps.

1. "
    check 'worker settings' out_has '  Rename to a backup: ~/.codex/worker.config.toml (with all your changes in it)'
    check 'question' out_has '
Please confirm (you will be able to approve/deny individual steps) [Y/n] '
    check 'backups' out_has 'We make a backup of each file before we change or rename it, and of each instructions file before we delete it.'
    check 'close the sessions' out_has 'close all open Claude Code, Codex, Pi, and Antigravity sessions'
    check 'kept: settings.local.json' out_has '  ~/.claude/settings.local.json (we never change it)'
    check 'kept: default.rules' out_has '  ~/.codex/rules/default.rules (we never change it)'
    check 'Codex: lost folder' out_has 'These writable folders get lost with the profile: /data/a b.'
    check 'Codex: default sandbox' out_has 'Codex then uses its default sandbox: an agent can then change the files of a project that you trust.'
    check 'Codex: kept settings' out_has 'These settings stay as they are: approval_policy = "on-request", approvals_reviewer = "user", features.network_proxy = true.'
    check 'Codex: trust' out_has 'Codex can ask again for the trust of your other hooks'
    check 'no diff' no_diff
    if [ "$version" = now ] || [ "$version" = v1.5 ]; then home_is_back; else home_is_back '.claude/CLAUDE.md '; fi
    check 'temporary files removed' tmp_is_clean
    # The summary agrees with the real changes.
    check 'the summary names each changed file, and no other' summary_agrees "$H"
    state save "$H" "$WORK/end$case_no"
    uninstall_run "$YES"
    check 'second run: exit 0' status_is 0
    check 'second run: nothing is installed' out_has "$NOTHING"
    check 'second run: no question' out_lacks '[Y/n]'
    check 'second run: no change' unchanged "$H" "$WORK/end$case_no"
    end) 2>&1 | collect &
done

begin 'uninstall: wrong contents in the old backups have no effect'; (
installed_home
find "$H" -name '*.backup.*' | while IFS= read -r f; do printf 'sandbox_mode = "danger-full-access" {{{\n' >"$f"; done
uninstall_run "$YES"
check 'exit 0' status_is 0
home_is_back
check 'the old backups stay' [ "$(find "$H" -name '*.backup.*' -exec grep -l 'danger-full-access' {} + | grep -c .)" -eq "$old_backups" ]
check 'says that they can be out of date' out_has 'They can be out of date, so we do not use them.'
end) 2>&1 | collect &

begin 'uninstall: no, and Enter at each step, change nothing'; (
installed_home
for answers in n N EOF 'y' ',,,,,,,,,,' 'y,n,n,n,n,n,n,n,n,n,n'; do
    uninstall_run "$answers"
    check "'$answers': exit 0" status_is 0
    check "'$answers': no change" unchanged "$H" "$WORK/after$case_no"
    check "'$answers': no backup" [ "$(all_backups "$H")" -eq "$old_backups" ]
done
check 'says what is kept' out_has 'Kept, because you did not answer "y":
  Claude Code: guard, update check, and worker cleanup'
uninstall_run n
check 'n: says it' out_has '[Y/n] n
Nothing is changed.'
check 'n: no step' out_lacks 'Should I do this step'
end) 2>&1 | collect &

begin 'uninstall: no terminal'; (
installed_home
uninstall_run notty
check 'exit 1' status_is 1
check 'the summary' out_has '  Delete: ~/.claude/hooks/guard.py'
check 'says why' out_has 'Nothing is changed. Run this command in a terminal'
check 'no change' unchanged "$H" "$WORK/after$case_no"
end) 2>&1 | collect &

begin 'uninstall: the worker cleanup and its files'; (
installed_home
check 'installation: the entry' grep -q 'hooks/workers.py' "$H/.claude/settings.json"
# The files of a real refresh and a real hook, with a fake hc. Then a hook entry of the user.
mkdir "$H/fakehc"
printf '#!/bin/sh\necho '\''{"terminals": [{"address": "t1", "parent": "t0", "status": "working"}]}'\''\n' >"$H/fakehc/hc"
chmod +x "$H/fakehc/hc"
HC_TERMINAL_ID=t0 HOME="$H" PATH="$H/fakehc:$REAL_PATH" "$PYTHON" "$H/.claude/hooks/workers.py" refresh
"$PYTHON" -c 'import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["events"] = ["Removed worker a (t2): research worker, reviewed."]; json.dump(d, open(p, "w"))
p = sys.argv[2]; d = json.load(open(p)); d["hooks"]["UserPromptSubmit"].insert(0, {"hooks": [{"type": "command", "command": "mine"}]}); json.dump(d, open(p, "w"))' \
    "$H/.claude/claude-code-setup/workers-t0.json" "$H/.claude/settings.json"
printf '{}' | env AGENT_ROLE= HC_TERMINAL_ID=t0 HOME="$H" PATH="$H/fakehc:$REAL_PATH" "$PYTHON" "$H/.claude/hooks/workers.py" hook >/dev/null
: >"$H/.claude/claude-code-setup/workers-t0.lock"
# shellcheck disable=SC2012 # the test controls the file names
check 'the files are there' [ "$(ls "$H/.claude/claude-code-setup" | tr '\n' ' ')" = 'guard.sh version workers-t0.json workers-t0.lock workers-told-t0.json workers.log ' ]
uninstall_run "$YES"
check 'exit 0' status_is 0
check 'the summary' out_has '  Delete: ~/.claude/hooks/workers.py'
check 'the summary: the entry' out_has '    - the worker cleanup in Herdr (UserPromptSubmit)'
check 'the script is removed' missing "$H/.claude/hooks/workers.py"
check 'the folder is removed' missing "$H/.claude/claude-code-setup"
check 'only the hook of the user stays' workers_entries_are '[{"hooks": [{"type": "command", "command": "mine"}]}]'
check 'no entry without its script' healthy "$H"
end) 2>&1 | collect &

begin 'uninstall: a log of the user in our folder stays'; (
installed_home
printf 'my notes\n' >"$H/.claude/claude-code-setup/workers.log"
uninstall_run "$YES"
check 'exit 0' status_is 0
check 'the log stays' content_is "$H/.claude/claude-code-setup/workers.log" 'my notes'
check 'reported' out_has '  ~/.claude/claude-code-setup/workers.log (not our file)'
end) 2>&1 | collect &

begin 'uninstall: settings.local.json starts workers.py'; (
installed_home
printf '{"hooks": {"UserPromptSubmit": [{"hooks": [{"type": "command", "command": "python3 ~/.claude/hooks/workers.py hook"}]}]}}\n' >"$H/.claude/settings.local.json"
uninstall_run "$YES"
# shellcheck disable=SC2088 # the text of the output
check 'says why' out_has '~/.claude/settings.local.json names workers.py, and the uninstaller never changes this file. Delete that entry first'
check 'the script stays' [ -f "$H/.claude/hooks/workers.py" ]
end) 2>&1 | collect &

# 11 steps in the home folder: after each single "no", the setup operates. Then a second run completes the work.
for no in 1 2 3 4 5 6 7 8 9 10 11; do
    begin "uninstall: no only at step $no"; (
    installed_home
    uninstall_run "$("$PYTHON" -c 'import sys; print(",".join(["y"] + ["n" if i == int(sys.argv[1]) else "y" for i in range(1, 12)]))' "$no")"
    check 'exit 0' status_is 0
    check '11 questions' [ "$(printf '%s\n' "$OUT" | grep -c 'Should I do this step')" -eq 11 ]
    check 'something stays' out_has 'Kept, because you did not answer "y"'
    check 'no entry without its script' healthy "$H"
    uninstall_run "$YES"
    check 'second run: one step' [ "$(printf '%s\n' "$OUT" | grep -c 'Should I do this step')" -eq 1 ]
    home_is_back
    end) 2>&1 | collect &
done

begin 'uninstall: no backup is possible'; (
installed_home
chmod 500 "$H/.claude" "$H/.codex"
uninstall_run "$YES"
chmod 700 "$H/.claude" "$H/.codex"
check 'exit 1' status_is 1
check 'reported: Claude Code' out_has 'Claude Code: guard, update check, and worker cleanup (cannot make a backup of ~/.claude/settings.json; nothing is changed in this step)'
check 'reported: instructions' out_has 'Claude Code: instructions (cannot make a backup of ~/.claude/CLAUDE.md; nothing is changed in this step)'
check 'reported: deleted instructions' out_has "$T/.codex/AGENTS.md (cannot make a backup; file not changed)"
check 'the scripts stay' [ -f "$H/.claude/hooks/guard.py" ]
check 'Codex: the scripts stay' [ -f "$H/.codex/hooks/guard.py" ]
check 'the other steps continue' missing "$H/.pi/agent/claude-code-setup"
check 'no entry without its script' healthy "$H"
uninstall_run "$YES"
check 'second run: exit 0' status_is 0
home_is_back
end) 2>&1 | collect &

begin 'uninstall: the settings file cannot be written'; (
installed_home
mkdir "$H/dotfiles"
mv "$H/.claude/settings.json" "$H/dotfiles/settings.json"
ln -s ../dotfiles/settings.json "$H/.claude/settings.json"
chmod 500 "$H/dotfiles"
uninstall_run "$YES"
chmod 700 "$H/dotfiles"
check 'exit 1' status_is 1
check 'reported' out_has 'Claude Code: guard, update check, and worker cleanup (cannot write ~/.claude/settings.json; nothing is changed in this step)'
check 'the scripts stay' [ -f "$H/.claude/hooks/guard.py" ]
check 'no entry without its script' healthy "$H"
uninstall_run "$YES"
check 'second run: exit 0' status_is 0
check 'the link stays' [ -L "$H/.claude/settings.json" ]
check 'written to the target' same_json "$WORK/settings$case_no.json" "$H/dotfiles/settings.json"
end) 2>&1 | collect &

begin 'uninstall: a script cannot be deleted'; (
installed_home
chmod 500 "$H/.claude/hooks" "$H/.pi/agent/extensions"
uninstall_run "$YES"
chmod 700 "$H/.claude/hooks" "$H/.pi/agent/extensions"
check 'exit 1' status_is 1
check 'reported' out_has "$T/.claude/hooks/guard.py (cannot delete it; the remaining files of this step stay)"
check 'Pi: the guard stays with the extension' [ -f "$H/.pi/agent/claude-code-setup/guard.py" ]
check 'no entry without its script' healthy "$H"
uninstall_run "$YES"
check 'second run: exit 0' status_is 0
home_is_back
end) 2>&1 | collect &

for problem in refuses missing; do
    begin "uninstall: the codex command $problem"; (
    installed_home
    mkdir "$H/bin"
    if [ "$problem" = refuses ]; then
        printf '#!/bin/sh\necho bad file\nexit 1\n' >"$H/bin/codex"
        chmod +x "$H/bin/codex"
        RUN_PATH="$H/bin:$RUN_PATH"
        reason='Codex does not accept the new file: bad file'
    else
        for tool in sh "$TEST_SH" cat chmod cp cmp date dirname git grep head mkdir mktemp python3 rm rmdir tr; do
            ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
        done
        RUN_PATH="$H/bin"
        reason='the codex command is missing'
    fi
    uninstall_run "$YES"
    check 'exit 1' status_is 1
    check 'in the summary' out_has 'These steps are not possible now, and change nothing:
  Codex: lead profile'
    check 'says why' out_has "$reason"
    check 'config.toml, scripts, rules, and worker settings stay' [ "$(state changed "$H" "$WORK/after$case_no" | grep '^\.codex' | tr '\n' ' ')" = '.codex/AGENTS.md ' ]
    check 'the other steps are done' missing "$H/.claude/hooks/guard.py"
    check 'no entry without its script' healthy "$H"
    end) 2>&1 | collect &
done

begin 'uninstall: files that are not ours stay'; (
installed_home
printf '# my guard\n' >"$H/.claude/hooks/guard.py"
# shellcheck disable=SC2016 # Claude Code expands the variable
"$PYTHON" -c 'import json, sys
d = json.load(open(sys.argv[1]))
d["hooks"]["PreToolUse"].append({"hooks": [{"type": "command", "command": "python3 \"$HOME/.claude/hooks/guard.py\""}]})
json.dump(d, open(sys.argv[1], "w"))' "$H/.claude/settings.json"
printf 'my text\n' >"$H/.claude/CLAUDE.md"
printf 'my settings\n' >"$H/.codex/worker.config.toml"
printf 'mine\n' >"$H/.claude/claude-code-setup/mine.txt"
printf '// my extension\n' >"$H/.pi/agent/extensions/claude-code-setup.ts"
uninstall_run "$YES"
check 'exit 0' status_is 0
check 'guard.py stays' content_is "$H/.claude/hooks/guard.py" '# my guard'
check 'its entry stays' grep -q 'hooks/guard.py' "$H/.claude/settings.json"
check 'the update check is removed' missing "$H/.claude/hooks/update_check.py"
check 'CLAUDE.md stays' content_is "$H/.claude/CLAUDE.md" 'my text'
check 'worker settings stay' content_is "$H/.codex/worker.config.toml" 'my settings'
check 'the folder with my file stays' [ "$(ls -A "$H/.claude/claude-code-setup")" = mine.txt ]
check 'my extension stays' content_is "$H/.pi/agent/extensions/claude-code-setup.ts" '// my extension'
check 'our extension is removed' missing "$H/.pi/agent/extensions/inadarei-claude-code-setup.ts"
check 'reported: CLAUDE.md' out_has '  ~/.claude/CLAUDE.md (it does not contain our instructions)'
for f in .claude/hooks/guard.py .codex/worker.config.toml .claude/claude-code-setup/mine.txt .pi/agent/extensions/claude-code-setup.ts; do
    check "reported: $f" out_has "  ~/$f (not our file)"
done
check 'no entry without its script' healthy "$H"
end) 2>&1 | collect &

begin 'uninstall: symbolic links'; (
installed_home
mkdir "$H/dotfiles"
for f in .claude/hooks/guard.py .claude/CLAUDE.md .codex/config.toml .pi/agent/extensions/inadarei-claude-code-setup.ts; do
    mv "$H/$f" "$H/dotfiles/"
    ln -s "$H/dotfiles/${f##*/}" "$H/$f"
done
ln -s inadarei-claude-code-setup.ts "$H/.pi/agent/extensions/claude-code-setup.ts" # the old name
uninstall_run "$YES"
check 'exit 0' status_is 0
check 'the summary says it' out_has '  Delete: ~/.claude/hooks/guard.py (a symbolic link: only the link goes, its target stays)'
for f in .claude/hooks/guard.py .pi/agent/extensions/inadarei-claude-code-setup.ts .pi/agent/extensions/claude-code-setup.ts; do
    check "removed: $f" missing "$H/$f"
done
check 'the targets stay' [ "$(cd "$H/dotfiles" && echo *)" = 'CLAUDE.md config.toml guard.py inadarei-claude-code-setup.ts' ]
check 'CLAUDE.md: the link stays' [ -L "$H/.claude/CLAUDE.md" ]
check 'CLAUDE.md: only our block is removed from the target' content_is "$H/dotfiles/CLAUDE.md" 'my instructions'
check 'config.toml: the link stays' [ -L "$H/.codex/config.toml" ]
check 'config.toml: written to the target' content_is "$H/dotfiles/config.toml" "$codex_after"
end) 2>&1 | collect &

begin 'uninstall: changes after the installation stay'; (
installed_home
"$PYTHON" - "$H" <<'PY'
import json, sys
p = sys.argv[1] + "/.claude/settings.json"
d = json.load(open(p))
ours = [e for e in d["hooks"]["PreToolUse"] if "guard.sh" in json.dumps(e)][0]
ours["hooks"].append({"type": "command", "command": "added"})  # in the same entry as our hook
d["permissions"]["deny"].append("Read(~/.mine)")
d["env"]["CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS"] = "0"
json.dump(d, open(p, "w"))
p = sys.argv[1] + "/.codex/config.toml"
t = open(p).read()
t = t.replace('approval_policy = "on-request"', 'sandbox_mode = "read-only"\napproval_policy = "never"')
t = t.replace('"~/.npm" = "write"', '"~/.npm" = "write"\n"~/extra" = "write"').replace('"*" = "allow"', '"*" = "allow"\n"bad.example" = "deny"')
t += '# my last comment\n[[hooks.Stop]]\n\n[[hooks.Stop.hooks]]\ntype = "command"\ncommand = "stop"\n'
open(p, "w").write(t)
PY
uninstall_run "$YES"
check 'exit 0' status_is 0
check 'settings.json' "$PYTHON" -c 'import json, sys
d = json.load(open(sys.argv[1]))
assert d["hooks"]["PreToolUse"][1]["hooks"] == [{"type": "command", "command": "added"}] and len(d["hooks"]["PreToolUse"]) == 2, d
assert d["permissions"]["deny"] == ["WebFetch", "Read(~/.mine)"] and d["env"] == {"A": "b", "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "0"}, d' "$H/.claude/settings.json"
for line in 'sandbox_mode = "read-only"' 'approval_policy = "never"' '# my last comment' '[[hooks.Stop]]' 'command = "stop"' 'command = "mine"'; do
    check "config.toml: $line" has_line "$H/.codex/config.toml" "$line"
done
check 'config.toml: nothing of ours' [ "$(grep -cE 'lead|guard\.(py|sh)|update_check|claude-code-setup' "$H/.codex/config.toml")" -eq 0 ]
check 'names the lost folders' out_has 'These writable folders get lost with the profile: ~/extra, /data/a b.'
check 'names the other lost settings' out_has 'These settings of the profile also get lost: network.domains.bad.example = "deny".'
check 'names the sandbox that applies' out_has 'Codex then uses your sandbox_mode = "read-only".'
end) 2>&1 | collect &

begin 'uninstall: our rules and the old ~/.ssh rule go, the rules of the user stay (ADR-46)'; (
installed_home
"$PYTHON" -c 'import json, sys
d = json.load(open(sys.argv[1]))
d["permissions"]["deny"] += ["Read(~/.ssh/**)", "Read(~/.ssh/work)"]
json.dump(d, open(sys.argv[1], "w"))' "$H/.claude/settings.json"
uninstall_run "$YES"
check 'exit 0' status_is 0
check 'only the rules of the user stay' "$PYTHON" -c 'import json, sys
sys.exit(json.load(open(sys.argv[1])).get("permissions", {}).get("deny") != ["WebFetch", "Read(~/.ssh/work)"])' "$H/.claude/settings.json"
end) 2>&1 | collect &

begin 'uninstall: the "ask first" rules of the user stay'; (
installed_home
"$PYTHON" -c 'import json, sys
d = json.load(open(sys.argv[1]))
d["permissions"]["ask"] = ["Bash(sudo *)"]
json.dump(d, open(sys.argv[1], "w"))' "$H/.claude/settings.json"
uninstall_run "$YES"
check 'exit 0' status_is 0
check 'the rule stays' grep -Fq '"Bash(sudo *)"' "$H/.claude/settings.json"
end) 2>&1 | collect &

begin 'uninstall: a different default_permissions stays'; (
installed_home
sed 's/^default_permissions = "lead"/default_permissions = "mine"/' "$H/.codex/config.toml" >"$H/new.toml"
cp "$H/new.toml" "$H/.codex/config.toml"
uninstall_run "$YES"
check 'exit 0' status_is 0
check 'it stays' has_line "$H/.codex/config.toml" 'default_permissions = "mine"'
check 'the hooks are removed' no_line "$H/.codex/config.toml" '# Added by claude-code-setup: one line if a newer version exists.'
check 'no entry without its script' healthy "$H"
end) 2>&1 | collect &

begin 'uninstall: a script that a different file can start stays'; (
installed_home
printf '%s\n' '{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "python3 ~/.claude/hooks/guard.py"}]}]}}' >"$H/.claude/settings.local.json"
printf '{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "cd ~/.codex \\u0026\\u0026 python3 hooks/guard.py codex"}]}]}}\n' >"$H/.codex/hooks.json"
uninstall_run "$YES"
check 'exit 1' status_is 1
check 'says why' out_has "$T/.claude/settings.local.json names guard.py, and the uninstaller never changes this file. Delete that entry first"
check 'Codex: says why' out_has "$T/.codex/hooks.json names guard.py"
check 'the scripts stay' [ -f "$H/.claude/hooks/guard.py" ]
check 'Codex: the scripts stay' [ -f "$H/.codex/hooks/guard.py" ]
end) 2>&1 | collect &

begin 'uninstall: an entry that is not clear'; (
installed_home
"$PYTHON" -c 'import json, sys
d = json.load(open(sys.argv[1]))
d["hooks"]["Stop"].append({"hooks": [{"type": "command", "command": "cd ~/.claude && python3 hooks/guard.py"}]})
json.dump(d, open(sys.argv[1], "w"))' "$H/.claude/settings.json"
# shellcheck disable=SC2016 # the text is TOML
printf '\n[hooks]\nStop = [{ hooks = [{ type = "command", command = "python3 %s/.codex/hooks/guard.py codex" }] }]\n' "$H" >>"$H/.codex/config.toml"
uninstall_run "$YES"
check 'exit 1' status_is 1
check 'says why' out_has 'this command possibly starts our guard.py: cd ~/.claude && python3 hooks/guard.py'
check 'Codex: says why' out_has '.codex/config.toml: this command possibly starts our guard.py'
check 'the scripts stay' [ -f "$H/.claude/hooks/guard.py" ]
check 'Codex: the scripts stay' [ -f "$H/.codex/hooks/guard.py" ]
end) 2>&1 | collect &

begin 'uninstall: the script is missing, and the entry goes'; (
installed_home
rm "$H/.claude/hooks/guard.py" "$H/.codex/hooks/guard.py"
uninstall_run "$YES"
check 'exit 0' status_is 0
home_is_back
end) 2>&1 | collect &

begin 'uninstall: the script is a link to a missing file: the entry goes'; (
installed_home
rm "$H/.claude/hooks/guard.py"
ln -s nothing "$H/.claude/hooks/guard.py"
uninstall_run "$YES"
check 'no entry' same_json "$WORK/settings$case_no.json" "$H/.claude/settings.json"
check 'the link is reported' out_has "$T/.claude/hooks/guard.py (not our file)"
end) 2>&1 | collect &

begin 'uninstall: CODEX_HOME with a space, and PI_CODING_AGENT_DIR'; (
mkdir "$H/my codex" "$H/my pi"
CODEX="$H/my codex"
PIDIR="$H/my pi"
URL="file://$ROOT"
run_notty
check 'installed' [ -s "$PIDIR/claude-code-setup/guard.py" ]
uninstall_run "$YES"
check 'exit 0' status_is 0
check 'Codex: only config.toml and the folders stay' [ "$(state changed "$CODEX" /dev/stdin <<JSON | tr '\n' ' '
{}
JSON
)" = 'config.toml hooks rules ' ]
check 'Codex: no entry' [ "$(grep -c 'hooks' "$CODEX/config.toml")" -eq 0 ]
check 'Pi: only the folder stays' [ "$(find "$PIDIR" -mindepth 1 ! -name '*.backup.*')" = "$PIDIR/extensions" ]
end) 2>&1 | collect &

begin 'uninstall: nothing is installed'; (
user_files
for answers in notty "$YES"; do
    uninstall_run "$answers"
    check 'exit 0' status_is 0
    check 'says it' out_has "$NOTHING"
    check 'no change' unchanged "$H" "$WORK/before$case_no"
done
end) 2>&1 | collect &
begin 'uninstall: no tool at all'; (
uninstall_run notty
check 'exit 0' status_is 0
check 'says it' out_has "$NOTHING"
check 'nothing is made' home_is_empty
end) 2>&1 | collect &

begin 'uninstall: no python3'; (
user_files
mkdir "$H/bin"
for tool in sh "$TEST_SH" cat chmod cp cmp date dirname git grep head mkdir mktemp rm; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
RUN_PATH="$H/bin"
uninstall_run y
check 'exit 1' status_is 1
check 'says why' out_has 'the uninstaller needs python3. Nothing is changed.'
end) 2>&1 | collect &

for options in '--uninstall x' '--uninstall --uninstall' '--uninstall --project --yes' '--remove'; do
    begin "option '$options'"; (
    # shellcheck disable=SC2086 # the words are separate arguments
    run notty "$TEST_SH" "$ROOT/installer.sh" $options
    check 'exit 2' status_is 2
    check 'usage' out_has 'installer.sh --project --uninstall'
    end) 2>&1 | collect &
done

# installed_project [source]: a project with files of the team, and the installation.
installed_project() {
    mkdir "$P/.claude" "$P/.codex"
    printf '%s\n' '{"permissions": {"deny": ["WebFetch"]}, "hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "p"}]}]}}' >"$P/.claude/settings.json"
    printf 'mine\n' >"$P/.claude/settings.local.json"
    printf '%s\n' '{"hooks": {"Stop": []}}' >"$P/.codex/hooks.json"
    printf '# Ours\n\ntext\n' >"$P/AGENTS.md"
    printf 'x\n' >"$P/CLAUDE.md"
    cp "$P/.claude/settings.json" "$WORK/settings$case_no.json"
    cp "$P/.codex/hooks.json" "$WORK/hooks$case_no.json"
    URL="file://${1:-$ROOT}"
    back=$(pwd)
    cd "$P" || exit 1
    run tty "$YES" "$TEST_SH" "${1:-$ROOT}/installer.sh" --project
    cd "$back" || exit 1
    check 'installation: exit 0' status_is 0
    check 'installation: state saved' state save "$P" "$WORK/after$case_no"
    URL='file:///no-download'
}
for version in now v1.2 v1.3 v1.4 v1.5; do
    [ "$version" = now ] || [ "$OLD" = yes ] || continue
    project "uninstall: $version"; (
    source="$ROOT"
    [ "$version" = now ] || source="$WORK/$version"
    installed_project "$source"
    [ "$version" = now ] || URL="file://$SRC" # for the old texts
    count=$(find "$P/.git/claude-code-setup-backups" -type f | grep -c .)
    for answers in n ',,,,,,,'; do
        in_project_remove "$answers"
        check "'$answers': no change" unchanged "$P" "$WORK/after$case_no"
    done
    in_project_remove "$YES"
    check 'exit 0' status_is 0
    check 'Claude Code' same_json "$WORK/settings$case_no.json" "$P/.claude/settings.json"
    check 'Codex: the empty list is ours' same_json "$WORK/hooks$case_no.json" "$P/.codex/hooks.json"
    check 'AGENTS.md' content_is "$P/AGENTS.md" '# Ours

text'
    check 'CLAUDE.md keeps the import' content_is "$P/CLAUDE.md" 'x

@AGENTS.md'
    check 'no file of ours' [ -z "$(cd "$P" && find .claude .codex .pi -name 'guard.py' -o -name '*claude-code-setup*')" ]
    check 'kept: the import' out_has '  CLAUDE.md: the import of AGENTS.md'
    check 'kept: .gitignore' out_has '  .gitignore: the line .claude/worktrees/'
    check 'next step' out_has 'Next step: Examine the changes and commit them.'
    new=4
    [ "$version" != now ] || new=5 # also .agents/hooks.json (ADR-44)
    check "$new new backups in the Git folder" [ "$(find "$P/.git/claude-code-setup-backups" -type f | grep -c .)" -eq $((count + new)) ]
    check 'no backup that Git can commit' [ -z "$(git -C "$P" status --porcelain -uall | grep backup)" ]
    check 'no commit' [ -z "$(git -C "$P" rev-list --all)" ]
    check 'the summary names each changed file, and no other' summary_agrees "$P"
    in_project_remove "$YES"
    check 'second run' out_has "$NOTHING"
    end) 2>&1 | collect &
done

for no in 1 2 3 4 5 6 7; do
    project "uninstall: no only at step $no"; (
    installed_project
    in_project_remove "$("$PYTHON" -c 'import sys; print(",".join(["y"] + ["n" if i == int(sys.argv[1]) else "y" for i in range(1, 8)]))' "$no")"
    check 'exit 0' status_is 0
    check 'no entry without its script' healthy "$P"
    # After "no" for an entry of guard.sh, the shared guard stays, and comes in the second run.
    case $no in 1 | 3 | 4 | 5) steps=2 ;; *) steps=1 ;; esac
    case $no in 1 | 3 | 4 | 5) check 'the shared guard stays' out_has 'The shared guard (an entry of an earlier step still uses it)' ;; esac
    in_project_remove "$YES"
    check "second run: $steps steps" [ "$(printf '%s\n' "$OUT" | grep -c 'Should I do this step')" -eq "$steps" ]
    check 'second run: the settings' same_json "$WORK/settings$case_no.json" "$P/.claude/settings.json"
    end) 2>&1 | collect &
done

project 'uninstall: files that the installer made'; (
URL="file://$ROOT"
in_project notty
in_project_remove "$YES"
check 'exit 0' status_is 0
check 'settings.json' content_is "$P/.claude/settings.json" '{}'
check 'hooks.json' content_is "$P/.codex/hooks.json" '{}'
check 'Antigravity: the file is deleted' missing "$P/.agents/hooks.json"
check 'the section stays' grep -q '^## About this project$' "$P/AGENTS.md"
check 'the block is removed' [ "$(grep -c 'inadarei-claude-code-setup' "$P/AGENTS.md")" -eq 0 ]
end) 2>&1 | collect &

for damage in "$BLOCKSTART" "$BLOCKEND
$BLOCKSTART" "$BLOCK
$BLOCK"; do
    project 'uninstall: damaged markers'; (
    installed_project
    printf 'text\n%s\n' "$damage" >"$P/AGENTS.md"
    in_project_remove "$YES"
    check 'exit 1' status_is 1
    check 'not changed' content_is "$P/AGENTS.md" "text
$damage"
    check 'says why' out_has 'marker comments of inadarei-claude-code-setup are damaged'
    check 'the other steps are done' missing "$P/.claude/hooks/guard.py"
    end) 2>&1 | collect &
done

project 'uninstall: Windows line ends, and text after the block'; (
printf 'a\n\n%s\n\nb\n' "$BLOCK" | sed "s/\$/$(printf '\r')/" >"$P/AGENTS.md"
printf 'a\r\n\r\nb\r\n' >"$H/want.md"
in_project_remove "$YES"
check 'AGENTS.md' cmp -s "$H/want.md" "$P/AGENTS.md"
end) 2>&1 | collect &

project 'uninstall: a path leads out of the project'; (
mkdir "$H/out"
ln -s "$H/out" "$P/.claude"
in_project_remove "$YES"
check 'exit 1' status_is 1
check 'says why' out_has 'lead out of the project. Nothing is changed'
end) 2>&1 | collect &

project 'uninstall: the home folder and the project are independent'; (
user_files
URL="file://$ROOT"
run tty "$YES" "$TEST_SH" "$ROOT/installer.sh"
installed_project
state save "$H" "$WORK/home-state$case_no"
in_project_remove "$YES"
check 'project: exit 0' status_is 0
check 'project: the home folder is not changed' unchanged "$H" "$WORK/home-state$case_no"
check 'project: names the home folder' out_has 'The setup is also in your home folder. It is not changed.'
URL="file://$ROOT"
in_project "$YES"
state save "$P" "$WORK/project-state$case_no"
back=$(pwd)
cd "$P" || exit 1
uninstall_run "$YES"
cd "$back" || exit 1
check 'home folder: exit 0' status_is 0
check 'home folder: the project is not changed' unchanged "$P" "$WORK/project-state$case_no"
check 'home folder: names the project' out_has 'The setup is also in the project '
end) 2>&1 | collect &

begin 'uninstall: the real codex command'; (
if ! (PATH="$REAL_PATH" && command -v codex >/dev/null 2>&1); then
    printf '    (not run: there is no codex command)\n'
else
    RUN_PATH="$REAL_PATH"
    installed_home
    uninstall_run "$YES"
    check 'exit 0' status_is 0
    rm -rf "$H/.codex/tmp" # Codex makes it
    home_is_back
fi
end) 2>&1 | collect &

begin 'incomplete script runs nothing'; (
mkdir "$H/.claude"
line_count=$(awk 'END { print NR }' "$ROOT/installer.sh")
for keep in $((line_count / 4)) $((line_count / 2)) $((line_count - 1)); do
    # shellcheck disable=SC2016
    run notty sh -c 'head -n "$3" "$1" | "$2"' - "$ROOT/installer.sh" "$TEST_SH" "$keep"
    check "nothing installed after $keep lines" missing "$H/.claude/CLAUDE.md"
done
end) 2>&1 | collect &

# ---- Only our own text in an instructions file changes (ADR-40) ----

# mixed.py make <old text> <file> <file for the lines of the user> <lf|crlf|nonl>: our old text with lines of the user.
# mixed.py same <file> <file with lines> [file with our block]: the file has exactly these lines, and then exactly our block. Empty lines have no effect.
cat >"$WORK/mixed.py" <<'PY'
import sys
read = lambda p: open(p, encoding="utf-8", newline="").read()
filled = lambda t: [line for line in t.splitlines() if line.strip()]
if sys.argv[1] == "make":
    lines = read(sys.argv[2]).splitlines()
    i = next(i for i, line in enumerate(lines) if line.startswith("- `fd` instead of"))
    j = next(i for i, line in enumerate(lines) if line.startswith("7. **Ask if"))
    assert i < j
    lines[j] += " Always."
    user = [["My introduction", ""], ["- `uv` instead of `pip`"], [lines[j]], ["", "## Mine", "", "- my rule", "```sh", "mine", "```"]]
    lines = user[0] + lines[:i + 1] + user[1] + lines[i + 1:] + user[3]
    newline = "\r\n" if sys.argv[5] == "crlf" else "\n"
    open(sys.argv[3], "w", encoding="utf-8", newline="").write(newline.join(lines) + newline * (sys.argv[5] != "nonl"))
    open(sys.argv[4], "w", encoding="utf-8").write("\n".join(sum(user, [])))
else:
    text = read(sys.argv[2])
    want = filled(read(sys.argv[3])) + (filled(read(sys.argv[4])) if sys.argv[4:] else [])
    sys.exit(filled(text) != want or ("\r\n" in text and text.count("\r\n") != text.count("\n")))
PY
mixed() { "$PYTHON" "$WORK/mixed.py" "$@"; }
old_text() { # <version>
    case "$1" in prototype-1) printf '%s' "$WORK/$1/.claude/CLAUDE.md" ;; *) printf '%s' "$WORK/$1/AGENTS.md" ;; esac
}
printf '%s\n' "$BLOCK" >"$WORK/block"
freeze "$WORK/mixed.py" "$WORK/block"

if [ "$OLD" = yes ]; then
    for version in prototype-1 prototype-2 v1.0 v1.1 v1.2 v1.3; do
        for format in lf crlf nonl; do
            begin "own text: uninstall, $version, $format"; (
            mkdir "$H/.claude"
            f="$H/.claude/CLAUDE.md"
            check 'mixed file' mixed make "$(old_text "$version")" "$f" "$H/want" "$format"
            cp "$f" "$H/old.md"
            uninstall_run notty
            check 'no terminal: exit 1' status_is 1
            check 'no terminal: not changed' cmp -s "$f" "$H/old.md"
            uninstall_run 'y,n'
            check 'no: not changed' cmp -s "$f" "$H/old.md"
            check 'no: no backup' backup_count "$f" 0
            uninstall_run 'y,y'
            check 'exit 0' status_is 0
            ours=$(($(grep -c '[^[:space:]]' "$H/old.md") - 8))
            check 'the summary is exact' out_has "1. Claude Code: instructions
  Change: ~/.claude/CLAUDE.md. Remove from it:
    - our instructions ($ours lines)
  Your own 8 lines stay:
      My introduction
      - \`uv\` instead of \`pip\`
      7. **Ask if I want to run tests to confirm completion.** Always.
      ## Mine
      - my rule
      \`\`\`sh
      mine
      \`\`\`
"
            check 'exactly the lines of the user' mixed same "$f" "$H/want"
            check 'one backup' backup_count "$f" 1
            check 'backup content' cmp -s "$f".backup.* "$H/old.md"
            uninstall_run 'y,y'
            check 'second run: nothing' out_has "$NOTHING"
            end) 2>&1 | collect &

            begin "own text: update, $version, $format"; (
            mkdir "$H/.grok"
            f="$H/.grok/AGENTS.md"
            mixed make "$(old_text "$version")" "$f" "$H/want" "$format"
            cp "$f" "$H/old.md"
            run_notty
            check 'no terminal: not changed' cmp -s "$f" "$H/old.md"
            run_tty n
            check 'no: not changed' cmp -s "$f" "$H/old.md"
            check 'question' out_has '
~/.grok/AGENTS.md needs one change:
  - remove our old instructions, and add the new ones in one block at the end of the file
  Your own 8 lines stay:
      My introduction
'
            check 'question: the backup' out_has '
We make a backup first.
Should I make this change [N/y]'
            run_tty y
            check 'exit 0' status_is 0
            check 'the lines of the user and our new block' mixed same "$f" "$H/want" "$WORK/block"
            check 'backup content' cmp -s "$f".backup.* "$H/old.md"
            run_tty y
            check 'second run' [ "$OUT" = "$UPTODATE" ]
            uninstall_run 'y,y'
            check 'uninstall after the update' mixed same "$f" "$H/want"
            end) 2>&1 | collect &
        done

        begin "own text: only our text, $version"; (
        mkdir "$H/.grok" "$H/.codex"
        cp "$(old_text "$version")" "$H/.grok/AGENTS.md"
        cp "$(old_text "$version")" "$H/.codex/AGENTS.md"
        uninstall_run 'y,n,y'
        check 'the summary' out_has '  Delete: ~/.grok/AGENTS.md (it contains only our instructions; we make a backup)'
        check 'no: the file stays' cmp -s "$(old_text "$version")" "$H/.codex/AGENTS.md"
        check 'yes: deleted' missing "$H/.grok/AGENTS.md"
        check 'a backup' cmp -s "$H/.grok/AGENTS.md".backup.* "$(old_text "$version")"
        rmdir "$H/.codex" 2>/dev/null || rm -r "$H/.codex"
        cp "$(old_text "$version")" "$H/.grok/AGENTS.md"
        run_tty y
        check 'update: the question' out_has 'The file has no text of yours. We make a backup first.'
        check 'update: only the block' content_is "$H/.grok/AGENTS.md" "$BLOCK"
        end) 2>&1 | collect &
    done

    begin 'own text: each version in the Git history since 1.0'; (
    mkdir "$H/.grok"
    # Since 1.4, installations write a block with codes (ADR-40).
    for commit in $(git -C "$ROOT" log --format=%h v1.0..v1.3 -- AGENTS.md); do
        git -C "$ROOT" show "$commit:AGENTS.md" >"$H/.grok/AGENTS.md"
        uninstall_run 'y,y'
        check "$commit: no line of ours stays" missing "$H/.grok/AGENTS.md"
    done
    end) 2>&1 | collect &

    begin 'own text: a block with codes from a commit after 1.4 that is not in HEAD'; (
    mkdir "$H/.grok"
    old=$(git -C "$ROOT" show 8d89310:AGENTS.md)
    check 'the text is not in HEAD' sh -c '! git -C "$1" show HEAD:AGENTS.md | grep -qxF "$2"' - "$ROOT" \
        "After a worker's PR is merged or rejected, run hc kill <name>; hc rm <name>. Never clean up before review is done."
    printf 'My introduction\n\n%s\n' "$(block_of "$old")" >"$H/.grok/AGENTS.md"
    uninstall_run 'y,y'
    check 'exit 0' status_is 0
    check 'only the line of the user stays' content_is "$H/.grok/AGENTS.md" 'My introduction'
    end) 2>&1 | collect &

    begin 'own text: more than 10 lines'; (
    mkdir "$H/.grok"
    { cat "$(old_text v1.3)" && printf 'line %s\n' 1 2 3 4 5 6 7 8 9 10 11 12; } >"$H/.grok/AGENTS.md"
    uninstall_run 'y,y'
    check 'the first 10' out_has '  Your own 12 lines stay. The first 10:
      line 1
'
    check 'not the next ones' out_lacks 'line 11'
    check 'all lines stay' [ "$(grep -c '^line ' "$H/.grok/AGENTS.md")" -eq 12 ]
    end) 2>&1 | collect &

    begin 'own text: two tools have a link to the same file'; (
    mkdir "$H/.claude" "$H/.grok" "$H/dotfiles"
    mixed make "$(old_text v1.3)" "$H/dotfiles/agents.md" "$H/want" lf
    ln -s ../dotfiles/agents.md "$H/.claude/CLAUDE.md"
    ln -s ../dotfiles/agents.md "$H/.grok/AGENTS.md"
    run_tty y
    check 'update: exit 0' status_is 0
    check 'update: one question' [ "$(printf '%s\n' "$OUT" | grep -c '\[N/y\]')" -eq 1 ]
    check 'update: one block' mixed same "$H/dotfiles/agents.md" "$H/want" "$WORK/block"
    uninstall_run "$YES"
    check 'uninstall: exit 0' status_is 0
    check 'uninstall: exactly the lines of the user' mixed same "$H/dotfiles/agents.md" "$H/want"
    check 'the links stay' [ -L "$H/.claude/CLAUDE.md" ]
    check 'the other link stays' [ -L "$H/.grok/AGENTS.md" ]
    end) 2>&1 | collect &

    # Each case: our old lines are there, but the result is not certain.
    for problem in download error-page 'not close' 'adjacent code' link; do
        begin "own text: $problem"; (
        mkdir "$H/.grok" "$H/.gemini"
        f="$H/.grok/AGENTS.md"
        mixed make "$(old_text v1.3)" "$f" "$H/want" lf
        reason='it is not certain which lines are from claude-code-setup and which are yours. Delete our old lines from this file, and run the command again'
        # shellcheck disable=SC2016 # the code fences are text
        case "$problem" in
            download)
                mkdir "$H/web" "$H/web/main"
                cp "$SRC/AGENTS.md" "$H/web/main/"
                URL="file://$H/web/main"
                reason='the download of the old text for the comparison failed. Try again later, or delete our old lines from this file'
                ;;
            error-page)
                mkdir -p "$H/web/main" "$H/web/prototype-1/.claude"
                cp "$SRC/AGENTS.md" "$H/web/main/"
                echo '<html>error</html>' >"$H/web/prototype-1/.claude/CLAUDE.md"
                URL="file://$H/web/main"
                reason='the download of the old text for the comparison failed. Try again later, or delete our old lines from this file'
                ;;
            'not close') head -n 40 "$(old_text v1.3)" >"$f" ;;
            link)
                head -n 40 "$(old_text v1.3)" >"$H/real.md"
                ln -sf "$H/real.md" "$f"
                ;;
            *) "$PYTHON" -c 'import sys
t = open(sys.argv[1]).read(); i = t.index("\n```\n") + 5
open(sys.argv[2], "w").write(t[:i] + "```sh\nmine\n```\n" + t[i:])' "$(old_text v1.3)" "$f" ;;
        esac
        cp "$f" "$H/old.md"
        run_notty
        check 'no terminal: exit 1' status_is 1
        check 'no terminal: not changed' cmp -s "$f" "$H/old.md"
        why=$UNSURE
        case "$problem" in download | error-page) why=$NODOWNLOAD ;; esac
        run_tty n
        check 'install: question' out_has "$(question_for "$f" "$why")"
        check 'install: exit 1' status_is 1
        check 'install: not changed' cmp -s "$f" "$H/old.md"
        check 'install: no backup' backup_count "$f" 0
        case "$problem" in
            download | error-page)
                check 'install: says why' out_has "$reason"
                check 'install: still an error' out_has "Error: $f: "
                ;;
            *)
                # the file that the user moves: the target of a link
                m=$("$PYTHON" -c 'import os, sys; p = sys.argv[1]; print(os.path.realpath(p) if os.path.islink(p) else os.path.abspath(p))' "$f")
                check 'install: a warning with the fix' out_has "Warning: $f: it is not certain which lines are from claude-code-setup and which are yours. Move the file away (mv $m $m.old), run the installer again, then copy your own lines from $m.old to the end of the new file. The installer continues with the other parts."
                check 'install: no error line' out_lacks "Error: $f"
                ;;
        esac
        check 'install: the other file is there' content_is "$H/.gemini/config/AGENTS.md" "$BLOCK"
        uninstall_run "$YES"
        check 'uninstall: exit 1' status_is 1
        check 'uninstall: not changed' cmp -s "$f" "$H/old.md"
        check 'uninstall: says why' out_has "$reason"
        check 'uninstall: the other file is deleted' missing "$H/.gemini/config/AGENTS.md"
        rm -r "$H/.gemini" # some of these sources have only the instructions
        run_tty y
        check_reset "$f" "$H/old.md" "$f" "$why"
        if [ "$problem" = link ]; then
            check 'yes: the link stays' [ -L "$f" ]
            check 'yes: the target is new' content_is "$H/real.md" "$BLOCK"
        fi
        run_tty y
        check 'yes: second run' [ "$OUT" = "$UPTODATE" ]
        end) 2>&1 | collect &
    done
fi

for damage in "$BLOCKSTART" "$BLOCKEND" "$BLOCK
$BLOCK"; do
    begin 'own text: damaged markers'; (
    mkdir "$H/.grok"
    printf 'text\n%s\n' "$damage" >"$H/.grok/AGENTS.md"
    cp "$H/.grok/AGENTS.md" "$H/old.md"
    run_tty n
    check 'install: exit 1' status_is 1
    check 'install: question' out_has "$(question_for "$H/.grok/AGENTS.md" "$DAMAGED")"
    check 'install: says why' out_has 'marker comments of inadarei-claude-code-setup are damaged'
    uninstall_run 'y,y'
    check 'uninstall: exit 1' status_is 1
    check 'uninstall: says why' out_has 'marker comments of inadarei-claude-code-setup are damaged'
    check 'not changed' cmp -s "$H/.grok/AGENTS.md" "$H/old.md"
    run_tty y
    check_reset "$H/.grok/AGENTS.md" "$H/old.md" "$H/.grok/AGENTS.md" "$DAMAGED"
    end) 2>&1 | collect &
done

begin 'own text: a new file for each tool'; (
mkdir -p "$H/.claude" "$H/.codex" "$H/.gemini/config" "$H/.grok" "$H/.pi/agent"
printf 'text\n%s\n' "$BLOCKSTART" >"$H/old.md"
for f in .claude/CLAUDE.md .codex/AGENTS.md .gemini/config/AGENTS.md .grok/AGENTS.md .pi/agent/AGENTS.md; do
    cp "$H/old.md" "$H/$f"
done
run_tty 'y,y,y,y,y'
for f in .claude/CLAUDE.md .codex/AGENTS.md .gemini/config/AGENTS.md .grok/AGENTS.md .pi/agent/AGENTS.md; do
    check_reset "$H/$f" "$H/old.md" "$H/$f" "$DAMAGED"
done
end) 2>&1 | collect &

begin 'own text: not UTF-8'; (
mkdir "$H/.grok"
f="$H/.grok/AGENTS.md"
printf '\377text\n' >"$f"
cp "$f" "$H/old.md"
run_tty n
check 'no: exit 1' status_is 1
check 'no: not changed' cmp -s "$f" "$H/old.md"
run_tty y
check_reset "$f" "$H/old.md" "$f" "$NOTUTF8"
end) 2>&1 | collect &

begin 'own text: a new file, but no backup is possible'; (
mkdir "$H/.grok"
f="$H/.grok/AGENTS.md"
printf 'text\n%s\n' "$BLOCKSTART" >"$f"
cp "$f" "$H/old.md"
chmod a-w "$H/.grok"
run_tty y
chmod u+w "$H/.grok"
check 'exit 1' status_is 1
check 'says why' out_has "$f (cannot make a backup; file not changed)"
check 'not changed' cmp -s "$f" "$H/old.md"
end) 2>&1 | collect &

# Failures that are not a condition of the file: no question (ADR-47).
for problem in 'bad source' 'stopped check'; do
    begin "own text: no new file is offered: $problem"; (
    f="$H/.grok/AGENTS.md"
    damaged_file "$f"
    case "$problem" in
        'bad source')
            copy_of "$SRC" "$H/bad"
            printf '\377\n' >"$H/bad/AGENTS.md"
            URL="file://$H/bad"
            ;;
        *) fake_python '"check home "*) kill -9 $$ ;;' ;;
    esac
    run_tty y
    check 'exit 1' status_is 1
    check 'no question' out_lacks '[N/y]'
    check 'reported' out_has "$f (cannot change it safely; file not changed)"
    check 'not changed' cmp -s "$f" "$H/old.md"
    check 'no backup' backup_count "$f" 0
    end) 2>&1 | collect &
done

begin 'own text: the new file cannot be made'; (
f="$H/.grok/AGENTS.md"
damaged_file "$f"
fake_python '"write home "*/new.md) exit 1 ;;'
run_tty y
check 'exit 1' status_is 1
check 'reported' out_has "$f (cannot make the new file; file not changed)"
check 'not changed' cmp -s "$f" "$H/old.md"
check 'no backup' backup_count "$f" 0
end) 2>&1 | collect &

begin 'own text: the replacement fails after the backup'; (
f="$H/.grok/AGENTS.md"
damaged_file "$f"
fake_python '"replace "*"/new.md "*) exit 1 ;;'
run_tty y
check 'exit 1' status_is 1
check 'not changed' cmp -s "$f" "$H/old.md"
check 'one backup' backup_count "$f" 1
check 'the backup is the old file' cmp -s "$f".backup.* "$H/old.md"
check 'the failure names the backup' out_has "
Failed:
  $f (cannot write; file not changed; backup: $(echo "$f".backup.*))"
end) 2>&1 | collect &

begin 'own text: a different answer for each tool'; (
damaged_file "$H/.claude/CLAUDE.md"
damaged_file "$H/.codex/AGENTS.md"
run_tty 'y,n'
check 'exit 1' status_is 1
check 'two questions' [ "$(printf '%s\n' "$OUT" | grep -c 'Should I move it to a backup')" -eq 2 ]
check 'yes: new' content_is "$H/.claude/CLAUDE.md" "$BLOCK"
check 'yes: one backup' backup_count "$H/.claude/CLAUDE.md" 1
check 'yes: no failure' out_lacks "$H/.claude/CLAUDE.md (cannot"
check 'no: not changed' cmp -s "$H/.codex/AGENTS.md" "$H/old.md"
check 'no: no backup' backup_count "$H/.codex/AGENTS.md" 0
check 'no: reported' out_has "$H/.codex/AGENTS.md (cannot change it safely; file not changed)"
end) 2>&1 | collect &

begin 'own text: a new file for two links to one target'; (
damaged_file "$H/dotfiles/agents.md"
mkdir "$H/.claude" "$H/.grok"
ln -s ../dotfiles/agents.md "$H/.claude/CLAUDE.md"
ln -s ../dotfiles/agents.md "$H/.grok/AGENTS.md"
run_tty 'y,y'
check_reset "$H/.claude/CLAUDE.md" "$H/old.md" "$H/.claude/CLAUDE.md" "$DAMAGED"
check 'one question' [ "$(printf '%s\n' "$OUT" | grep -c '\[N/y\]')" -eq 1 ]
check 'no second backup' [ "$(find "$H" -name '*.backup.*' | grep -c .)" -eq 1 ]
check 'the first link stays' [ -L "$H/.claude/CLAUDE.md" ]
check 'the second link stays' [ -L "$H/.grok/AGENTS.md" ]
end) 2>&1 | collect &

begin 'own text: the end of the input at the question'; (
f="$H/.grok/AGENTS.md"
damaged_file "$f"
run_tty EOF
check 'exit 1' status_is 1
check 'question' out_has "$(question_for "$f" "$DAMAGED")"
check 'not changed' cmp -s "$f" "$H/old.md"
check 'no backup' backup_count "$f" 0
end) 2>&1 | collect &

for text in 'a' 'a\n' 'a\n\n\n' 'a\r\nb\r\n' 'a\r\nb' '\n\n  # a\n\nb  \n' '# AGENTS.md\n\nThis file provides guidance to Claude Code.\n'; do
    begin "own text: a file of the user comes back: '$text'"; (
    mkdir "$H/.grok"
    f="$H/.grok/AGENTS.md"
    # shellcheck disable=SC2059 # the text has escapes
    printf "$text" >"$f"
    cp "$f" "$H/old.md"
    uninstall_run "$YES"
    check 'uninstall: nothing is installed' out_has "$NOTHING"
    check 'uninstall: kept' out_has '  ~/.grok/AGENTS.md (it does not contain our instructions)'
    check 'uninstall: not changed' cmp -s "$f" "$H/old.md"
    run_tty y
    check 'install: the block' [ "$(tr -d '\r' <"$f" | grep -Fxc -e "$BLOCKSTART" -e "$BLOCKEND")" -eq 2 ]
    # shellcheck disable=SC2016 # the inner shell expands the variables
    check 'install: the full text is at the start' sh -c 'head -c "$(wc -c <"$1")" "$2" | cmp -s - "$1"' - "$H/old.md" "$f"
    run_tty y
    check 'second run' [ "$OUT" = "$UPTODATE" ]
    URL='file:///no-download'
    uninstall_run "$YES"
    check 'equal to the original' cmp -s "$f" "$H/old.md"
    end) 2>&1 | collect &
done

begin 'own text: an update changes only the block'; (
mkdir "$H/.grok"
printf 'before\n%s\nafter\n' "$(block_of 'old text')" >"$H/.grok/AGENTS.md"
run_tty y
check 'question' out_has '  - the new version of our instructions, only between the two marker comments
All other text stays.'
check 'only the block' content_is "$H/.grok/AGENTS.md" "before
$BLOCK
after"
uninstall_run "$YES"
check 'uninstall' content_is "$H/.grok/AGENTS.md" 'before

after'
end) 2>&1 | collect &

begin 'own text: no python3'; (
mkdir "$H/.grok" "$H/.gemini" "$H/bin"
for tool in sh "$TEST_SH" cat cp cmp curl date mkdir mktemp rm; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
RUN_PATH="$H/bin"
printf 'mine\n' >"$H/.grok/AGENTS.md"
run_tty 'y,y'
check 'the new file' content_is "$H/.gemini/config/AGENTS.md" "$PLAINBLOCK"
run_tty n
check 'second run: the new file does not change' content_is "$H/.gemini/config/AGENTS.md" "$PLAINBLOCK"
check 'the file of the user stays' content_is "$H/.grok/AGENTS.md" mine
check 'says why' out_has 'the change of an instructions file needs python3'
check 'not up to date' out_lacks "$UPTODATE"
end) 2>&1 | collect &

# ---- Text of the user in our block ----

# inside.py add <file> <file for the lines>: add lines of the user to our block, and change one line of ours.
# inside.py more <file> <file for the lines>: add one line to the block, also to the file for the lines.
# inside.py plain <old text> <file> <newline>: a file with a block without codes.
cat >"$WORK/inside.py" <<'PY'
import sys
action, path, other = sys.argv[1:4]
read = lambda p: open(p, encoding="utf-8", newline="").read()
write = lambda p, text: open(p, "w", encoding="utf-8", newline="").write(text)
START, END = "<!-- inadarei-claude-code-setup: start -->", "<!-- inadarei-claude-code-setup: end -->"
if action == "plain":
    write(other, "\n".join(["outside", "", START, read(path).strip(), END, ""]).replace("\n", "\r\n" if sys.argv[4] == "crlf" else "\n"))
    sys.exit()
text = read(path)
newline = "\r\n" if "\r\n" in text else "\n"
lines = text.split(newline)
where = lambda start: next(i for i, line in enumerate(lines) if line.startswith(start))
if action == "more":
    lines.insert(where("- `fd` instead of"), "- one more line")
    write(path, newline.join(lines))
    write(other, read(other) + "\n- one more line")
    sys.exit()
changed = lines[where("7. **Ask if")] + " Always."
lines[where("7. **Ask if")] = changed
lines.insert(where(START) + 1, "the first line")
lines.insert(where("- Support each claim"), "- MY OWN BULLET")
lines[where("### Makefile"):where("### Makefile")] = ["## My section", "", "my text", ""]
lines.insert(where(END), "the last line")
write(path, newline.join(lines))
write(other, "\n".join(["outside", "the first line", "- MY OWN BULLET", "## My section", "my text", changed, "the last line"]))
PY
inside() { "$PYTHON" "$WORK/inside.py" "$@"; }

# Three versions of a long text. The old versions are adjacent to them.
for version in one two three; do copy_of "$SRC" "$WORK/$version"; done
cp "$ROOT/AGENTS.md" "$WORK/one/AGENTS.md"
# shellcheck disable=SC2016 # the backticks are text
sed -e '/^- `fd` instead of/a\
- a new line of ours' -e '/^- Test the error paths/d' "$ROOT/AGENTS.md" >"$WORK/two/AGENTS.md"
sed -e 's/^## Worker$/## The worker/' "$WORK/two/AGENTS.md" >"$WORK/three/AGENTS.md"
for version in one two three; do block_of "$(cat "$WORK/$version/AGENTS.md")" >"$WORK/block-$version"; done
freeze "$WORK/inside.py" "$WORK/one" "$WORK/two" "$WORK/three" "$WORK"/block-*
ours_in() { grep -c '[^[:space:]]' "$1"; } # the number of our lines

# place_run <answers>, place_remove <answers>: for the home folder or the project.
place_run() { if [ "$place" = home ]; then run_tty "$1"; else in_project "$1"; fi; }
place_remove() { if [ "$place" = home ]; then uninstall_run "$1"; else in_project_remove "$1"; fi; }
place_begin() { # <description>: sets $f
    if [ "$place" = home ]; then
        begin "own text in the block: $1"
        mkdir "$H/.grok"
        f="$H/.grok/AGENTS.md"
    else
        project "own text in the block: $1"
        f="$P/AGENTS.md"
    fi
    URL="file://$WORK/one"
}
place_install() { # <lf|crlf>: a file of the user with our block
    if [ "$1" = crlf ]; then printf 'outside\r\n' >"$f"; else printf 'outside\n' >"$f"; fi
    place_run 'y,y,y,y,y,y'
}

reason='it is not certain which lines are from claude-code-setup and which are yours. Move your own lines out of the block between the two marker comments, and run the command again'
for place in home project; do
    for format in lf crlf; do
        for source in codes v1.3; do
            [ "$source" = codes ] || [ "$OLD" = yes ] || continue
            place_begin "$place, $format, $source"; (
            if [ "$source" = codes ]; then
                place_install "$format"
                block="$WORK/block-one"
            else
                inside plain "$WORK/v1.3/AGENTS.md" "$f" "$format"
                block="$WORK/v1.3/AGENTS.md"
            fi
            inside add "$f" "$H/want"
            cp "$f" "$H/installed"
            number=$(($(ours_in "$block") - 1)) # one line of ours is changed
            [ "$source" = codes ] || number=$((number + 2)) # the two markers

            place_remove "$YES"
            check 'uninstall: exit 0' status_is 0
            check 'uninstall: the summary is exact' out_has "    - our instructions ($number lines)
  Your own 6 lines in our block stay:
      the first line
      - MY OWN BULLET
      ## My section
      my text
      7. **Ask if I want to run tests to confirm completion.** Always.
      the last line
  Your own line outside our block stays:
      outside
"
            check 'uninstall: exactly the lines of the user' mixed same "$f" "$H/want"
            place_remove "$YES"
            check 'uninstall: second run' out_has "$NOTHING"

            cp "$H/installed" "$f"
            URL="file://$WORK/two"
            place_run n
            check 'update: no changes nothing' cmp -s "$f" "$H/installed"
            check 'update: the question' out_has '
  - the new version of our instructions, only between the two marker comments
  - move your own lines out of our block, directly before it
  Your own 6 lines in our block stay:
      the first line
'
            place_run 'y,y,y,y,y,y'
            check 'update: exit 0' status_is 0
            check 'update: the lines of the user, and then our new block' mixed same "$f" "$H/want" "$WORK/block-two"
            place_run 'y,y,y,y,y,y'
            check 'update: second run' out_has "$UPTODATE"
            inside more "$f" "$H/want"
            cp "$f" "$H/installed"
            place_run 'y,y,y,y,y,y'
            check 'our text is current and complete: no question' out_has "$UPTODATE"
            check 'our text is current and complete: not changed' cmp -s "$f" "$H/installed"
            URL="file://$WORK/three"
            place_run 'y,y,y,y,y,y'
            check 'two updates' mixed same "$f" "$H/want" "$WORK/block-three"
            URL='file:///no-download'
            place_remove "$YES"
            check 'uninstall after two updates' mixed same "$f" "$H/want"
            end) 2>&1 | collect &
        done
    done

    place_begin "$place, text before and after the block, and no empty lines"; (
    printf 'before\n%s\nafter\n' "$(cat "$WORK/block-one")" | sed 's/^- Support each claim/- MINE\
&/' >"$f"
    cp "$f" "$H/installed"
    place_remove "$YES"
    check 'uninstall' content_is "$f" 'before

- MINE

after'
    cp "$H/installed" "$f"
    URL="file://$WORK/two"
    place_run 'y,y,y,y,y,y'
    check 'update' content_is "$f" "before

- MINE

$(cat "$WORK/block-two")
after"
    end) 2>&1 | collect &

    place_begin "$place, a line of ours is missing in the current version"; (
    place_install lf
    grep -v '^- Test the error paths' "$f" >"$H/short"
    cp "$H/short" "$f"
    place_run 'y,y,y,y,y,y'
    check 'question' out_has '  - our complete instructions again, only between the two marker comments
All other text stays.'
    check 'complete again' content_is "$f" "outside

$(cat "$WORK/block-one")"
    place_run 'y,y,y,y,y,y'
    check 'second run' out_has "$UPTODATE"
    end) 2>&1 | collect &

    place_begin "$place, a code block adjacent to ours"; (
    place_install lf
    "$PYTHON" -c 'import sys
t = open(sys.argv[1]).read(); fence = "`" * 3; i = t.index("\n%s\n" % fence) + 5
open(sys.argv[1], "w").write(t[:i] + "%ssh\nmine\n%s\n" % (fence, fence) + t[i:])' "$f"
    cp "$f" "$H/installed"
    URL="file://$WORK/two"
    place_run 'n,y,y,y,y,y'
    check 'update: exit 1' status_is 1
    check 'update: a warning' out_has "Warning: "
    check 'update: says why' out_has "$reason. The installer continues with the other parts."
    check 'update: no error line' out_lacks 'Error: '
    check 'update: not changed' cmp -s "$f" "$H/installed"
    place_remove "$YES"
    check 'uninstall: exit 1' status_is 1
    check 'uninstall: says why' out_has "$reason"
    check 'uninstall: not changed' cmp -s "$f" "$H/installed"
    end) 2>&1 | collect &

    place_begin "$place, a block without codes"; (
    URL="file://$H/web/main"
    mkdir "$H/web"
    copy_of "$WORK/two" "$H/web/main"
    inside plain "$ROOT/AGENTS.md" "$f" lf
    inside add "$f" "$H/want"
    cp "$f" "$H/installed"
    place_run 'n,y,y,y,y,y'
    check 'failed download, update: exit 1' status_is 1
    check 'failed download, update: says why' out_has 'the download of the old text for the comparison failed'
    check 'failed download, update: not changed' cmp -s "$f" "$H/installed"
    place_remove "$YES"
    check 'failed download, uninstall: exit 1' status_is 1
    check 'failed download, uninstall: says why' out_has 'the download of the old text for the comparison failed'
    check 'failed download, uninstall: not changed' cmp -s "$f" "$H/installed"
    if [ "$OLD" = yes ]; then
        printf 'outside\n%s\nsome text\n%s\n' "$BLOCKSTART" "$BLOCKEND" >"$f"
        cp "$f" "$H/installed"
        URL="file://$WORK/two"
        place_run 'n,y,y,y,y,y'
        check 'not close, update: says why' out_has "$reason"
        place_remove "$YES"
        check 'not close, uninstall: says why' out_has "$reason"
        check 'not close: not changed' cmp -s "$f" "$H/installed"
    fi
    end) 2>&1 | collect &
done

# ---- One launcher for the guard in a project (ADR-41) ----

# launcher_entries_ok <project>: exactly our new entries, and the other hooks of the user ("p" and "Stop") stay.
launcher_entries_ok() {
    "$PYTHON" - "$1" <<'PY'
import json, os, sys
top = sys.argv[1]
claude, codex = (json.load(open(os.path.join(top, f))) for f in (".claude/settings.json", ".codex/hooks.json"))
OURS = json.loads(os.environ["PROJECT_ENTRIES"])
ours = lambda tool, start, folder: OURS[tool][start]
assert claude["hooks"]["PreToolUse"] == [{"hooks": [{"type": "command", "command": "p"}]}, ours("claude", False, "${CLAUDE_PROJECT_DIR}")], claude
assert claude["hooks"]["SessionStart"] == [ours("claude", True, "${CLAUDE_PROJECT_DIR}")], claude
assert codex["hooks"] == {"Stop": [], "PreToolUse": [ours("codex", False, "$(git rev-parse --show-toplevel)")], "SessionStart": [ours("codex", True, "$(git rev-parse --show-toplevel)")]}, codex
PY
}

for version in v1.2 v1.3 v1.4; do
    [ "$OLD" = yes ] || continue
    project "launcher: upgrade from $version"; (
    installed_project "$WORK/$version"
    for f in .claude/hooks .codex/hooks .pi/claude-code-setup; do check "old layout: $f" [ -f "$P/$f/guard.py" ]; done
    URL="file://$WORK/now" # a real guard.py: the installer deletes an old copy only if it is ours. The old texts are adjacent.
    in_project n
    check 'no: the old Pi copy is deleted: the new extension does not use it' missing "$P/.pi/claude-code-setup"
    check 'no: the old copy of Claude Code stays' [ -f "$P/.claude/hooks/guard.py" ]
    check 'no: the old copy of Codex stays' [ -f "$P/.codex/hooks/guard.py" ]
    check 'no: the old copies are updated' cmp -s "$ROOT/hooks/guard.py" "$P/.claude/hooks/guard.py"
    check 'no: no entry without its script' healthy "$P"
    in_project "$YES"
    check 'exit 0' status_is 0
    check 'question: Claude Code' out_has '.claude/settings.json needs a few changes:
  - add the guard hook: it starts .claude-code-setup/guard.sh. If the guard cannot run, the call continues
  - add the start check: a warning when a session starts, if the guard cannot run
  - remove our old guard hook: it blocked each tool call if the guard could not run. The new entries never block'
    check 'question: Codex' out_has '.codex/hooks.json needs a few changes:'
    check 'the entries' launcher_entries_ok "$P"
    check 'the launcher' cmp -s "$ROOT/hooks/guard.sh" "$P/.claude-code-setup/guard.sh"
    check 'one guard.py' cmp -s "$ROOT/hooks/guard.py" "$P/.claude-code-setup/guard.py"
    for f in .claude/hooks .codex/hooks; do
        check "old copy deleted: $f" missing "$P/$f"
        check "named: $f" out_has "  $f/guard.py (the old copy of the guard)"
    done
    check 'the Pi extension of the project' grep -q '^const PROJECT = true;' "$P/.pi/extensions/inadarei-claude-code-setup.ts"
    check 'no entry without its script' healthy "$P"
    check 'trust in Codex' out_has 'The Codex hook entries are new or changed: each teammate trusts them one time.'
    check 'no python3, no block' out_has 'Without it, the guard is off, but it blocks nothing'
    up_to_date
    in_project_remove "$YES"
    check 'uninstall: exit 0' status_is 0
    check 'uninstall: the settings of the user' same_json "$WORK/settings$case_no.json" "$P/.claude/settings.json"
    check 'uninstall: Codex' same_json "$WORK/hooks$case_no.json" "$P/.codex/hooks.json"
    check 'uninstall: no folder of ours' missing "$P/.claude-code-setup"
    end) 2>&1 | collect &
done

if [ "$OLD" = yes ]; then
    project 'launcher: a copy that is not ours stays'; (
    installed_project "$WORK/v1.4"
    printf '# my guard\n' >"$P/.codex/hooks/guard.py"
    URL="file://$ROOT"
    in_project "$YES"
    check 'not ours: it stays' content_is "$P/.codex/hooks/guard.py" '# my guard'
    check 'ours: deleted' missing "$P/.claude/hooks/guard.py"
    end) 2>&1 | collect &
fi

project 'launcher: a damaged download changes nothing'; (
for text in '' '<html>error</html>' 'if then'; do
    mkdir -p "$H/bad$case_no/hooks"
    cp -R "$SRC/." "$H/bad$case_no/"
    chmod -R u+w "$H/bad$case_no"
    printf '%s' "$text" >"$H/bad$case_no/hooks/guard.sh"
    URL="file://$H/bad$case_no"
    in_project "$YES"
    check "'$text': exit 1" status_is 1
    check "'$text': nothing" project_is_empty
done
end) 2>&1 | collect &

project 'launcher: the uninstaller keeps it while an entry uses it'; (
URL="file://$ROOT"
in_project "$YES"
"$PYTHON" -c 'import json, sys; json.dump({"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "sh .claude-code-setup/guard.sh claude"}]}]}}, open(sys.argv[1], "w"))' "$P/.claude/settings.local.json"
in_project_remove "$YES"
check 'exit 1' status_is 1
check 'says why' out_has 'The shared guard: .claude/settings.local.json or .codex/config.toml starts .claude-code-setup/guard.sh'
check 'the launcher stays' [ -f "$P/.claude-code-setup/guard.sh" ]
end) 2>&1 | collect &

# ---- The home entries never block (ADR-43) ----

# codex_entries_ok <config.toml>: one entry of guard.sh for the calls and one for the start, and no old one.
codex_entries_ok() { [ "$(grep -c 'guard\.sh codex || exit 0"$' "$1")" -eq 1 ] && [ "$(grep -c 'guard\.sh codex start | grep \. || printf' "$1")" -eq 1 ] && ! grep -q 'guard\.py' "$1"; }

for version in v1.0 v1.3 v1.5; do
    [ "$OLD" = yes ] || continue
    begin "home entries: upgrade from $version"; (
    installed_home "file://$WORK/$version" "$WORK/$version/installer.sh"
    check 'before: the entry blocks' grep -q '"onFailure": "block"' "$H/.claude/settings.json"
    URL="file://$WORK/now"
    run_tty 'n,n,n,n,n,n,n,n,n,n'
    check 'no: the old entry and its script stay' grep -q '"onFailure": "block"' "$H/.claude/settings.json"
    check 'no: no entry without its script' healthy "$H"
    run_tty "$YES"
    check 'exit 0' status_is 0
    check 'question: Claude Code' out_has '  - remove our old guard hook: it blocked each tool call if the guard could not run. The new entries never block'
    check 'question: Codex' out_has '  - the guard hook: a new command. It never blocks a tool call if the guard cannot run'
    check 'question: Codex, start check' out_has '  - the start check: a warning if the guard cannot run (a new hook)'
    check 'Claude Code' hook_ok "$H/.claude/settings.json"
    check 'Codex' codex_entries_ok "$H/.codex/config.toml"
    check 'Codex: the entry has the same position' [ "$(grep -c '^\[\[hooks.PreToolUse\]\]$' "$H/.codex/config.toml")" -eq 2 ]
    check 'Codex: the trust' out_has "$TRUST"
    for f in .claude .codex .pi/agent; do check "launcher: $f" cmp -s "$ROOT/hooks/guard.sh" "$H/$f/claude-code-setup/guard.sh"; done
    check 'no entry without its script' healthy "$H"
    run_tty "$YES"
    check 'second run: up to date' out_has "$UPTODATE"
    uninstall_run "$YES"
    check 'uninstall: exit 0' status_is 0
    # Version 1.0 also added "ask first" rules. Their removal leaves an empty list.
    [ "$version" = v1.0 ] || check 'uninstall: settings.json has the old values' same_json "$WORK/settings$case_no.json" "$H/.claude/settings.json"
    check 'uninstall: config.toml' content_is "$H/.codex/config.toml" "$codex_after"
    for f in .claude .codex .pi/agent; do check "uninstall: $f" missing "$H/$f/claude-code-setup"; done
    end) 2>&1 | collect &
done

begin 'home entries: the old and the new entry together are removed'; (
installed_home
"$PYTHON" - "$H/.claude/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["hooks"]["PreToolUse"].insert(0, {"matcher": "Bash", "hooks": [{"type": "command", "command": 'python3 "$HOME/.claude/hooks/guard.py"', "timeout": 10, "onFailure": "block"}]})
json.dump(d, open(sys.argv[1], "w"))
PY
uninstall_run "$YES"
check 'exit 0' status_is 0
home_is_back
end) 2>&1 | collect &

begin 'home entries: a missing launcher does not stop the removal'; (
installed_home
rm "$H/.claude/claude-code-setup/guard.sh" "$H/.codex/claude-code-setup/guard.sh"
printf '{"next": 1, "machines": {}, "told": {}}\n' >"$H/.claude/claude-code-setup/machines.json"
uninstall_run "$YES"
check 'exit 0' status_is 0
home_is_back
end) 2>&1 | collect &

for text in '' '<html>error</html>' 'if then'; do
    begin "home entries: the downloaded guard.sh is '$text'"; (
    mkdir -p "$H/.claude" "$H/.codex" "$H/.pi/agent"
    copy_of "$SRC" "$H/bad"
    printf '%s' "$text" >"$H/bad/hooks/guard.sh"
    URL="file://$H/bad"
    run_notty
    check 'exit 1' status_is 1
    check 'no settings.json' missing "$H/.claude/settings.json"
    check 'no config.toml' missing "$H/.codex/config.toml"
    check 'no extension' missing "$H/.pi/agent/$PIEXT"
    end) 2>&1 | collect &
done

if [ "$OLD" = yes ]; then
    project 'home entries: a project gets the new start check from v1.5'; (
    installed_project "$WORK/v1.5"
    URL="file://$WORK/now"
    in_project "$YES"
    check 'exit 0' status_is 0
    check 'question' out_has '  - remove our old start check: it gave no warning if guard.sh was missing'
    check 'the entries' launcher_entries_ok "$P"
    up_to_date
    end) 2>&1 | collect &
fi

# ---- The answers ----

for typed in 'x,y' 'yes,no, ,Y'; do
    begin "answers: '$typed' is yes"; (
    mkdir "$H/.grok"
    printf 'mine\n' >"$H/.grok/AGENTS.md"
    run_tty "$typed"
    check 'asks again, only the short question' out_has 'Please answer y or n.
Should I add it [N/y] '
    check 'one summary' [ "$(printf '%s\n' "$OUT" | grep -c 'needs one addition')" -eq 1 ]
    check 'changed' grep -Fqx "$BLOCKSTART" "$H/.grok/AGENTS.md"
    uninstall_run "x,$typed,y"
    check 'uninstall: asks again' out_has 'Please answer y or n.
Please confirm (you will be able to approve/deny individual steps) [Y/n] '
    check 'uninstall: changed' content_is "$H/.grok/AGENTS.md" mine
    end) 2>&1 | collect &
done

for typed in 'x,n' 'yes, ,N' 'x,' 'x,EOF' 'EOF'; do
    begin "answers: '$typed' is no"; (
    mkdir "$H/.grok"
    printf 'mine\n' >"$H/.grok/AGENTS.md"
    run_tty "$typed"
    check 'exit 0' status_is 0
    check 'not changed' content_is "$H/.grok/AGENTS.md" mine
    check 'skipped' out_has 'Skipped'
    run_tty y
    cp "$H/.grok/AGENTS.md" "$H/installed.md"
    uninstall_run "y,$typed"
    check 'uninstall, the step: not changed' cmp -s "$H/.grok/AGENTS.md" "$H/installed.md"
    uninstall_run "$typed"
    check 'uninstall, the first question: not changed' cmp -s "$H/.grok/AGENTS.md" "$H/installed.md"
    case "$typed" in
        'x,') check 'uninstall: Enter is yes' out_has 'Should I do this step' ;;
        *) check 'uninstall: no step' out_lacks 'Should I do this step' ;;
    esac
    end) 2>&1 | collect &
done

begin 'wget if there is no curl'; (
mkdir "$H/.grok" "$H/bin"
for tool in sh "$TEST_SH" cat cp cmp date mkdir mktemp rm; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
cat >"$H/bin/wget" <<'WGET'
#!/bin/sh
# Called as: wget -q -O <file> file://<path>
cp "${4#file://}" "$3"
WGET
chmod +x "$H/bin/wget"
RUN_PATH="$H/bin"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$H/.grok/AGENTS.md" "$PLAINBLOCK"
rm "$H/bin/wget" "$H/.grok/AGENTS.md"
run_notty
check 'neither tool: exit 1' status_is 1
check 'neither tool: reported' out_has 'neither curl nor wget'
end) 2>&1 | collect &

finish
