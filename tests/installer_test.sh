#!/bin/sh
# Tests for installer.sh. HOME and CODEX_HOME are always temporary folders.
# TEST_SH selects the shell that runs the installer (default: sh).

ROOT=$(cd "$(dirname "$0")/.." && pwd) || exit 1
TEST_SH="${TEST_SH:-sh}"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/installer-test.XXXXXX") || exit 1
trap 'chmod -R u+rwx "$WORK"; rm -rf "$WORK"' EXIT
trap 'exit 130' INT TERM

passes=0
failures=0
case_no=0

# Sources with known content, served through a file:// URL.
SRC="$WORK/src"
mkdir -p "$SRC/.claude" "$SRC/hooks" "$WORK/tmp"
printf '# new guard\n' >"$SRC/hooks/guard.py"
printf 'new agents\n' >"$SRC/AGENTS.md"
printf '{"new": "settings"}\n' >"$SRC/.claude/settings.local.json"

# run.py tty <answers> <command>: run in a new pty. Send one answer per prompt.
#   Answers are separated by commas. An empty answer is Enter only.
# run.py notty <command>: run in a new session without a terminal.
cat >"$WORK/run.py" <<'PY'
import os, pty, signal, subprocess, sys

signal.alarm(30)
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
    while out.count(b"[N/y] ") > sent:
        answer = answers[sent] if sent < len(answers) else ""
        os.write(fd, answer.encode() + b"\n")
        sent += 1
_, status = os.waitpid(pid, 0)
sys.stdout.write(out.decode().replace("\r\n", "\n"))
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 99)
PY

begin() {
    printf '%s\n' "- $1"
    case_no=$((case_no + 1))
    H="$WORK/home$case_no"
    mkdir "$H"
    URL="file://$SRC"
    CODEX="$H/.codex"
    RUN_PATH="$PATH"
}

check() { # <description> <command...>
    what="$1"
    shift
    if "$@"; then
        passes=$((passes + 1))
    else
        failures=$((failures + 1))
        printf '    FAIL: %s\n' "$what"
        printf '%s\n' "$OUT" | sed 's/^/    | /'
    fi
}

# run <run.py arguments>: sets OUT and STATUS.
run() {
    OUT=$(env HOME="$H" CODEX_HOME="$CODEX" INSTALLER_REPO_RAW="$URL" \
        TMPDIR="$WORK/tmp" PATH="$RUN_PATH" PYTHONDONTWRITEBYTECODE=1 \
        "$PYTHON" "$WORK/run.py" "$@" 2>&1)
    STATUS=$?
}
run_tty() { run tty "$1" "$TEST_SH" "$ROOT/installer.sh"; }
run_notty() { run notty "$TEST_SH" "$ROOT/installer.sh"; }

status_is() { [ "$STATUS" -eq "$1" ]; }
out_has() { case "$OUT" in *"$1"*) true ;; *) false ;; esac; }
out_lacks() { ! out_has "$1"; }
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
tmp_is_clean() { [ -z "$(ls -A "$WORK/tmp")" ]; }

PYTHON=$(command -v python3) || {
    printf 'python3 is necessary for the tests.\n' >&2
    exit 1
}
NEW='new agents'
NEWSET='{"new": "settings"}'
NEWGUARD='# new guard'

# hook_ok <settings.json>: exactly one guard entry, the last one, with all values.
hook_ok() {
    "$PYTHON" - "$1" <<'PY'
import json, sys
entries = json.load(open(sys.argv[1]))["hooks"]["PreToolUse"]
want = {"matcher": "Bash|Edit|Write|MultiEdit|NotebookEdit|Agent|Task|Workflow",
        "hooks": [{"type": "command", "command": 'python3 "$HOME/.claude/hooks/guard.py"', "timeout": 10, "onFailure": "block"}]}
sys.exit(not (entries[-1] == want and sum("guard.py" in json.dumps(e) for e in entries) == 1))
PY
}
# others_kept <old> <new>: the new file without the guard entry is the old file,
# with the same order of keys and of hooks.
others_kept() {
    "$PYTHON" - "$1" "$2" <<'PY'
import json, sys
old, new = (json.load(open(f)) for f in sys.argv[1:])
new["hooks"]["PreToolUse"].pop()
for name in ("PreToolUse",):
    if name not in old.get("hooks", {}) and not new["hooks"][name]:
        del new["hooks"][name]
if "hooks" not in old and not new["hooks"]:
    del new["hooks"]
sys.exit(json.dumps(old) != json.dumps(new))
PY
}
OLDSET='{"theme": "dark", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "s"}]}], "PreToolUse": [{"hooks": [{"type": "command", "command": "p"}]}]}, "model": "opus"}'

begin 'no tool folders'
run_notty
check 'exit 0' status_is 0
check 'tells the user' out_has 'No tool folder found'
check 'writes nothing' home_is_empty

begin 'Claude Code only: fresh install'
mkdir "$H/.claude"
run_notty
check 'exit 0' status_is 0
check 'CLAUDE.md' content_is "$H/.claude/CLAUDE.md" "$NEW"
check 'settings' content_is "$H/.claude/settings.local.json" "$NEWSET"
check 'bypassPermissions line' out_has 'bypassPermissions'
check 'no question' out_lacks 'Should I overwrite'
check 'no backup' backup_count "$H/.claude/CLAUDE.md" 0
check 'no .codex' missing "$H/.codex"
check 'no .gemini' missing "$H/.gemini"
check 'no .grok' missing "$H/.grok"
check 'temporary files removed' tmp_is_clean

begin 'Codex only, with CODEX_HOME'
CODEX="$H/custom codex"
mkdir "$CODEX"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$CODEX/AGENTS.md" "$NEW"
check 'no .claude' missing "$H/.claude"
check 'no bypassPermissions line' out_lacks 'bypassPermissions'

begin 'Codex only, default folder'
CODEX=""
mkdir "$H/.codex"
run_notty
check 'AGENTS.md' content_is "$H/.codex/AGENTS.md" "$NEW"

begin 'Antigravity only: makes the config folder'
mkdir "$H/.gemini"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$H/.gemini/config/AGENTS.md" "$NEW"

begin 'Grok only'
mkdir "$H/.grok"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$H/.grok/AGENTS.md" "$NEW"

begin 'all tools'
mkdir "$H/.claude" "$H/.codex" "$H/.gemini" "$H/.grok"
run_notty
check 'exit 0' status_is 0
for f in .claude/CLAUDE.md .codex/AGENTS.md .gemini/config/AGENTS.md .grok/AGENTS.md; do
    check "$f" content_is "$H/$f" "$NEW"
done

for answer in '' n x YES; do
    begin "existing file, answer '$answer': skip"
    mkdir "$H/.grok"
    printf 'old\n' >"$H/.grok/AGENTS.md"
    run_tty "$answer"
    check 'exit 0' status_is 0
    check 'question names the file' out_has "$H/.grok/AGENTS.md exists. Should I overwrite [N/y]"
    check 'not changed' content_is "$H/.grok/AGENTS.md" old
    check 'no backup' backup_count "$H/.grok/AGENTS.md" 0
    check 'reported' out_has 'Skipped'
done

for answer in y Y yes; do
    begin "existing file, answer '$answer': overwrite"
    mkdir "$H/.grok"
    printf 'old\n' >"$H/.grok/AGENTS.md"
    chmod 600 "$H/.grok/AGENTS.md"
    run_tty "$answer"
    check 'exit 0' status_is 0
    check 'overwritten' content_is "$H/.grok/AGENTS.md" "$NEW"
    check 'one backup' backup_count "$H/.grok/AGENTS.md" 1
    check 'backup content' some_backup_is "$H/.grok/AGENTS.md" old
    for b in "$H/.grok/AGENTS.md" "$H/.grok/AGENTS.md".backup.*; do
        # shellcheck disable=SC2012 # the test controls the file names
        mode=$(ls -l "$b" | cut -c1-10)
        check "permissions of ${b##*/}" [ "$mode" = '-rw-------' ]
    done
done

begin 'one answer for each file'
mkdir "$H/.claude"
printf 'old a\n' >"$H/.claude/CLAUDE.md"
printf 'old s\n' >"$H/.claude/settings.local.json"
run_tty 'y,n'
check 'first file overwritten' content_is "$H/.claude/CLAUDE.md" "$NEW"
check 'second file not changed' content_is "$H/.claude/settings.local.json" 'old s'
check 'no bypassPermissions line' out_lacks 'bypassPermissions'

begin 'no terminal: skip the existing file, install the other file'
mkdir "$H/.claude"
printf 'old\n' >"$H/.claude/CLAUDE.md"
run_notty
check 'exit 0' status_is 0
check 'not changed' content_is "$H/.claude/CLAUDE.md" old
check 'settings installed' content_is "$H/.claude/settings.local.json" "$NEWSET"
check 'no question' out_lacks 'Should I overwrite'

begin 'failed download'
URL="file://$WORK/does-not-exist"
mkdir "$H/.claude" "$H/.gemini"
printf 'old\n' >"$H/.claude/CLAUDE.md"
run_tty 'y'
check 'exit 1' status_is 1
check 'not changed' content_is "$H/.claude/CLAUDE.md" old
check 'no new file' missing "$H/.claude/settings.local.json"
check 'no config folder' missing "$H/.gemini/config"
check 'no question' out_lacks 'Should I overwrite'
check 'reported' out_has 'download failed'
check 'temporary files removed' tmp_is_clean

begin 'one failed download does not stop the other file'
mkdir "$H/.claude" "$H/partial"
cp "$SRC/AGENTS.md" "$H/partial/"
URL="file://$H/partial"
run_notty
check 'exit 1' status_is 1
check 'CLAUDE.md installed' content_is "$H/.claude/CLAUDE.md" "$NEW"
check 'no settings' missing "$H/.claude/settings.local.json"
check 'no bypassPermissions line' out_lacks 'bypassPermissions'

begin 'empty download'
mkdir "$H/.grok" "$H/empty"
: >"$H/empty/AGENTS.md"
URL="file://$H/empty"
printf 'old\n' >"$H/.grok/AGENTS.md"
run_tty 'y'
check 'exit 1' status_is 1
check 'not changed' content_is "$H/.grok/AGENTS.md" old

begin 'a backup does not replace an earlier backup'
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

begin 'failed backup: do not overwrite'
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

begin 'symbolic link: write to the target'
mkdir "$H/.grok" "$H/dotfiles"
printf 'old\n' >"$H/dotfiles/agents"
ln -s ../dotfiles/agents "$H/.grok/AGENTS.md"
run_tty y
check 'exit 0' status_is 0
check 'link kept' [ -L "$H/.grok/AGENTS.md" ]
check 'target changed' content_is "$H/dotfiles/agents" "$NEW"
check 'backup content' some_backup_is "$H/.grok/AGENTS.md" old

begin 'destination is a folder'
mkdir -p "$H/.grok/AGENTS.md"
run_tty y
check 'exit 1' status_is 1
check 'reported' out_has 'not a regular file'

begin 'script piped to sh, with a terminal'
mkdir "$H/.claude"
printf 'old a\n' >"$H/.claude/CLAUDE.md"
printf 'old s\n' >"$H/.claude/settings.local.json"
# shellcheck disable=SC2016 # the inner shell expands the variables
run tty 'n,y' sh -c 'cat "$1" | "$2"' - "$ROOT/installer.sh" "$TEST_SH"
check 'exit 0' status_is 0
check 'first file not changed' content_is "$H/.claude/CLAUDE.md" 'old a'
check 'second file overwritten' content_is "$H/.claude/settings.local.json" "$NEWSET"
check 'backup content' some_backup_is "$H/.claude/settings.local.json" 'old s'

begin 'script piped to sh, without a terminal'
mkdir "$H/.claude"
printf 'old\n' >"$H/.claude/CLAUDE.md"
# shellcheck disable=SC2016
run notty sh -c 'cat "$1" | "$2"' - "$ROOT/installer.sh" "$TEST_SH"
check 'exit 0' status_is 0
check 'not changed' content_is "$H/.claude/CLAUDE.md" old
check 'settings installed' content_is "$H/.claude/settings.local.json" "$NEWSET"

begin 'guard hook: fresh install'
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
check 'second run: no settings question' out_lacks 'add the guard hook'
check 'second run: same file' cmp -s "$H/first.json" "$H/.claude/settings.json"
check 'second run: no backup' backup_count "$H/.claude/settings.json" 0

begin 'guard hook: merge keeps the other settings and hooks'
mkdir "$H/.claude"
printf '%s\n' "$OLDSET" >"$H/.claude/settings.json"
printf '%s\n' "$OLDSET" >"$H/old.json"
chmod 600 "$H/.claude/settings.json"
run_tty y
check 'exit 0' status_is 0
check 'question' out_has "$H/.claude/settings.json exists. Should I add the guard hook to it [N/y]"
check 'entry' hook_ok "$H/.claude/settings.json"
check 'others kept' others_kept "$H/old.json" "$H/.claude/settings.json"
check 'backup content' some_backup_is "$H/.claude/settings.json" "$OLDSET"
# shellcheck disable=SC2012 # the test controls the file name
check 'permissions kept' [ "$(ls -l "$H/.claude/settings.json" | cut -c1-10)" = '-rw-------' ]
cp "$H/.claude/settings.json" "$H/merged.json"
run_tty 'y,y,y'
check 'second run: same file' cmp -s "$H/merged.json" "$H/.claude/settings.json"
check 'second run: one backup' backup_count "$H/.claude/settings.json" 1

begin 'guard hook: symbolic link stays'
mkdir "$H/.claude" "$H/dotfiles"
printf '{}\n' >"$H/dotfiles/settings.json"
ln -s ../dotfiles/settings.json "$H/.claude/settings.json"
run_tty y
check 'link kept' [ -L "$H/.claude/settings.json" ]
check 'entry' hook_ok "$H/dotfiles/settings.json"

begin 'guard hook: answer no for each question'
mkdir -p "$H/.claude/hooks"
printf 'old a\n' >"$H/.claude/CLAUDE.md"
printf 'old s\n' >"$H/.claude/settings.local.json"
printf '# old guard\n' >"$H/.claude/hooks/guard.py"
printf '%s\n' "$OLDSET" >"$H/.claude/settings.json"
run_tty 'n,n,n,n'
check 'exit 0' status_is 0
check 'CLAUDE.md' content_is "$H/.claude/CLAUDE.md" 'old a'
check 'settings.local.json' content_is "$H/.claude/settings.local.json" 'old s'
check 'guard.py' content_is "$H/.claude/hooks/guard.py" '# old guard'
check 'settings.json' content_is "$H/.claude/settings.json" "$OLDSET"
check 'no backup' backup_count "$H/.claude/settings.json" 0

for bad in '{"a": ' '' '[]' '{"hooks": {"PreToolUse": {}}}'; do
    begin "guard hook: settings.json '$bad' is not changed"
    mkdir "$H/.claude"
    printf '%s\n' "$bad" >"$H/.claude/settings.json"
    run_tty y
    check 'exit 1' status_is 1
    check 'not changed' content_is "$H/.claude/settings.json" "$bad"
    check 'reported' out_has 'cannot read it as JSON settings'
    check 'no question' out_lacks 'add the guard hook'
done

begin 'guard hook: failed download gives no entry'
mkdir "$H/.claude" "$H/partial" "$H/partial/.claude"
cp "$SRC/AGENTS.md" "$H/partial/"
cp "$SRC/.claude/settings.local.json" "$H/partial/.claude/"
URL="file://$H/partial"
run_notty
check 'exit 1' status_is 1
check 'no guard.py' missing "$H/.claude/hooks/guard.py"
check 'no settings.json' missing "$H/.claude/settings.json"

begin 'guard hook: no python3'
mkdir "$H/.claude" "$H/bin"
for tool in sh "$TEST_SH" cat chmod cp cmp curl date mkdir mktemp rm; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
RUN_PATH="$H/bin"
run_notty
check 'exit 0' status_is 0
check 'CLAUDE.md' content_is "$H/.claude/CLAUDE.md" "$NEW"
check 'no hooks folder' missing "$H/.claude/hooks"
check 'no settings.json' missing "$H/.claude/settings.json"
check 'says why' out_has 'need python3'

begin 'incomplete script runs nothing'
mkdir "$H/.claude"
line_count=$(awk 'END { print NR }' "$ROOT/installer.sh")
for keep in $((line_count / 4)) $((line_count / 2)) $((line_count - 1)); do
    # shellcheck disable=SC2016
    run notty sh -c 'head -n "$3" "$1" | "$2"' - "$ROOT/installer.sh" "$TEST_SH" "$keep"
    check "nothing installed after $keep lines" missing "$H/.claude/CLAUDE.md"
done

begin 'wget if there is no curl'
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
check 'AGENTS.md' content_is "$H/.grok/AGENTS.md" "$NEW"
rm "$H/bin/wget" "$H/.grok/AGENTS.md"
run_notty
check 'neither tool: exit 1' status_is 1
check 'neither tool: reported' out_has 'neither curl nor wget'

printf '\n%s checks passed, %s failed\n' "$passes" "$failures"
[ "$failures" -eq 0 ]
