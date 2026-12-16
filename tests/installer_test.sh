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
mkdir -p "$SRC/hooks" "$SRC/codex" "$SRC/pi" "$WORK/tmp" "$WORK/stub"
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
printf '# new check\n' >"$SRC/hooks/update_check.py"
printf '1.1\n' >"$SRC/VERSION"
printf 'new agents\n' >"$SRC/AGENTS.md"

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
    PIDIR=""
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
    OUT=$(env HOME="$H" CODEX_HOME="$CODEX" PI_CODING_AGENT_DIR="$PIDIR" INSTALLER_REPO_RAW="$URL" \
        TMPDIR="$WORK/tmp" PATH="$RUN_PATH" PYTHONDONTWRITEBYTECODE=1 \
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
tmp_is_clean() { [ -z "$(ls -A "$WORK/tmp")" ]; }

PYTHON=$(command -v python3) || {
    printf 'python3 is necessary for the tests.\n' >&2
    exit 1
}
NEW='new agents'
NEWGUARD='# new guard'
UPTODATE='Everything is up to date.'

# The rules for secrets, as a JSON list, in the order of the installer.
# shellcheck disable=SC2089 # the quotes are part of the JSON
SECRETS='["Read(~/.ssh/**)", "Read(~/.gnupg/**)", "Read(~/.aws/**)", "Read(~/.azure/**)", "Read(~/.config/gcloud/**)", "Read(~/.config/gh/**)", "Read(~/.kube/**)", "Read(~/Library/Keychains/**)", "Read(~/.netrc)", "Read(~/.npmrc)", "Read(~/.pypirc)", "Read(~/.git-credentials)", "Read(~/.docker/config.json)", "Read(//**/.env)", "Read(//**/.env.local)", "Read(//**/.env.production)"]'
# shellcheck disable=SC2090
export SECRETS

# The entry of the update check, as JSON.
# shellcheck disable=SC2016,SC2089 # Claude Code expands the variable; the quotes are part of the JSON
UPDATE='{"matcher": "startup|resume", "hooks": [{"type": "command", "command": "python3 \"$HOME/.claude/hooks/update_check.py\"", "timeout": 10}]}'
# shellcheck disable=SC2090
export UPDATE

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
# others_kept <old> <new>: the new file without our entries is the old file,
# with the same order of keys and of hooks.
others_kept() {
    "$PYTHON" - "$1" "$2" <<'PY'
import json, os, sys
old, new = (json.load(open(f)) for f in sys.argv[1:])
new["hooks"]["PreToolUse"].pop()
if new["hooks"]["SessionStart"].pop() != json.loads(os.environ["UPDATE"]):
    sys.exit(1)
if new.pop("permissions") != {"deny": json.loads(os.environ["SECRETS"])} or new.pop("env") != {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"}:
    sys.exit(1)
for name in ("PreToolUse", "SessionStart"):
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
check 'no settings.local.json' missing "$H/.claude/settings.local.json"
check 'no bypassPermissions line' out_lacks 'bypassPermissions'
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
mkdir "$H/.grok"
printf 'old b\n' >"$H/.grok/AGENTS.md"
run_tty 'y,n'
check 'first file overwritten' content_is "$H/.claude/CLAUDE.md" "$NEW"
check 'second file not changed' content_is "$H/.grok/AGENTS.md" 'old b'

begin 'settings.local.json is not changed'
mkdir "$H/.claude"
printf 'old s\n' >"$H/.claude/settings.local.json"
run_tty 'y,y,y'
check 'not changed' content_is "$H/.claude/settings.local.json" 'old s'
check 'no backup' backup_count "$H/.claude/settings.local.json" 0
check 'tells the user' out_has 'only in a session that starts in the home folder'

begin 'no terminal: skip the existing file, install the other file'
mkdir "$H/.claude"
printf 'old\n' >"$H/.claude/CLAUDE.md"
run_notty
check 'exit 0' status_is 0
check 'not changed' content_is "$H/.claude/CLAUDE.md" old
check 'hook installed' content_is "$H/.claude/hooks/guard.py" "$NEWGUARD"
check 'no question' out_lacks 'Should I overwrite'

begin 'failed download'
URL="file://$WORK/does-not-exist"
mkdir "$H/.claude" "$H/.gemini"
printf 'old\n' >"$H/.claude/CLAUDE.md"
run_tty 'y'
check 'exit 1' status_is 1
check 'not changed' content_is "$H/.claude/CLAUDE.md" old
check 'no new file' missing "$H/.claude/hooks/guard.py"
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
check 'no settings' missing "$H/.claude/settings.json"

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
mkdir "$H/.grok"
printf 'old b\n' >"$H/.grok/AGENTS.md"
# shellcheck disable=SC2016 # the inner shell expands the variables
run tty 'n,y' sh -c 'cat "$1" | "$2"' - "$ROOT/installer.sh" "$TEST_SH"
check 'exit 0' status_is 0
check 'first file not changed' content_is "$H/.claude/CLAUDE.md" 'old a'
check 'second file overwritten' content_is "$H/.grok/AGENTS.md" "$NEW"
check 'backup content' some_backup_is "$H/.grok/AGENTS.md" 'old b'

begin 'script piped to sh, without a terminal'
mkdir "$H/.claude"
printf 'old\n' >"$H/.claude/CLAUDE.md"
# shellcheck disable=SC2016
run notty sh -c 'cat "$1" | "$2"' - "$ROOT/installer.sh" "$TEST_SH"
check 'exit 0' status_is 0
check 'not changed' content_is "$H/.claude/CLAUDE.md" old
check 'hook installed' content_is "$H/.claude/hooks/guard.py" "$NEWGUARD"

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
check 'second run: no settings question' out_lacks 'needs'
check 'second run: same file' cmp -s "$H/first.json" "$H/.claude/settings.json"
check 'second run: no backup' backup_count "$H/.claude/settings.json" 0

begin 'guard hook: merge keeps the other settings and hooks'
mkdir "$H/.claude"
printf '%s\n' "$OLDSET" >"$H/.claude/settings.json"
printf '%s\n' "$OLDSET" >"$H/old.json"
chmod 600 "$H/.claude/settings.json"
run_tty y
check 'exit 0' status_is 0
check 'summary' out_has '
~/.claude/settings.json needs a few additions:
  - the guard hook
  - the update check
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
printf '# old guard\n' >"$H/.claude/hooks/guard.py"
printf '%s\n' "$OLDSET" >"$H/.claude/settings.json"
run_tty 'n,n,n,n'
check 'exit 0' status_is 0
check 'CLAUDE.md' content_is "$H/.claude/CLAUDE.md" 'old a'
check 'guard.py is ours: replaced' content_is "$H/.claude/hooks/guard.py" "$NEWGUARD"
check 'settings.json' content_is "$H/.claude/settings.json" "$OLDSET"
check 'no backup' backup_count "$H/.claude/settings.json" 0

begin 'Claude settings: a value of the user stays'
mkdir "$H/.claude"
printf '%s\n' '{"permissions": {"defaultMode": "plan", "allow": ["Bash(brew *)"], "ask": ["Bash(x *)"]}, "env": {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "0", "A": "b"}}' >"$H/.claude/settings.json"
run_tty y
check 'values' "$PYTHON" -c 'import json, os, sys
d = json.load(open(sys.argv[1])); del d["hooks"]
sys.exit(d != {"permissions": {"defaultMode": "plan", "allow": ["Bash(brew *)"], "ask": ["Bash(x *)"], "deny": json.loads(os.environ["SECRETS"])}, "env": {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "0", "A": "b"}})' "$H/.claude/settings.json"

for bad in '{"a": ' '' '[]' '{"hooks": {"PreToolUse": {}}}' '{"hooks": {"SessionStart": {}}}'; do
    begin "guard hook: settings.json '$bad' is not changed"
    mkdir "$H/.claude"
    printf '%s\n' "$bad" >"$H/.claude/settings.json"
    run_tty y
    check 'exit 1' status_is 1
    check 'not changed' content_is "$H/.claude/settings.json" "$bad"
    check 'reported' out_has 'cannot merge the settings safely'
    check 'no question' out_lacks 'needs'
done

begin 'guard hook: failed download gives no entry'
mkdir "$H/.claude" "$H/partial"
cp "$SRC/AGENTS.md" "$H/partial/"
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

begin 'identical files: no question and no backup'
mkdir -p "$H/.claude" "$H/.codex" "$H/.gemini/config" "$H/.grok"
for f in .claude/CLAUDE.md .codex/AGENTS.md .gemini/config/AGENTS.md .grok/AGENTS.md; do
    cp "$SRC/AGENTS.md" "$H/$f"
done
run_tty 'y,y,y,y'
check 'exit 0' status_is 0
check 'no question' out_lacks '[N/y]'
for f in .claude/CLAUDE.md .codex/AGENTS.md .gemini/config/AGENTS.md .grok/AGENTS.md; do
    check "no backup of $f" backup_count "$H/$f" 0
done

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
            guard.py | update_check.py | claude-code-setup.rules | '*' | '.[!.]*') ;;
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

begin 'our files: replaced with no question and no backup'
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

begin 'our files: a symbolic link stays'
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

for bad in '' '<html>error</html>' 'def broken('; do
    begin "our files: downloaded guard.py is '$bad'"
    ours_old
    cp -R "$SRC" "$H/bad"
    printf '%s' "$bad" >"$H/bad/hooks/guard.py"
    URL="file://$H/bad"
    run_tty 'y,y,y,y'
    check 'exit 1' status_is 1
    check 'reported' out_has "$H/.claude/hooks/guard.py (download failed"
    ours_stay
    check 'the installed script gets its entry' hook_ok "$H/.claude/settings.json"
    check 'no config.toml' missing "$H/.codex/config.toml"
    check 'Codex reported' out_has "$H/.codex/config.toml (not changed: a download failed)"
done

begin 'a guard.py that is not valid Python: fresh install'
mkdir "$H/.claude" "$H/.codex"
cp -R "$SRC" "$H/bad"
printf 'def broken(\n' >"$H/bad/hooks/guard.py"
URL="file://$H/bad"
run_notty
check 'exit 1' status_is 1
check 'says why' out_has 'not valid Python'
check 'no Claude hook' missing "$H/.claude/hooks"
check 'no settings.json' missing "$H/.claude/settings.json"
check 'no Codex hook' missing "$H/.codex/hooks"
check 'no config.toml' missing "$H/.codex/config.toml"

begin 'our files: the downloaded rules are empty'
ours_old
cp -R "$SRC" "$H/bad"
: >"$H/bad/codex/claude-code-setup.rules"
URL="file://$H/bad"
run_tty 'y,y,y,y'
check 'exit 1' status_is 1
check 'rules stay' content_is "$H/.codex/rules/claude-code-setup.rules" '# old'
check 'Codex guard.py stays' content_is "$H/.codex/hooks/guard.py" '# old'

begin 'our files: the folder is not writable'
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

begin 'our files: the destination is a folder'
mkdir -p "$H/.claude/hooks/guard.py"
run_notty
check 'exit 1' status_is 1
check 'reported' out_has 'not a regular file'
check 'no settings.json' missing "$H/.claude/settings.json"

begin 'worker.config.toml: a different file still gets a question'
mkdir "$H/.codex"
printf 'mine\n' >"$H/.codex/worker.config.toml"
run_tty n
check 'question' out_has "$H/.codex/worker.config.toml exists. Should I overwrite"
check 'not changed' content_is "$H/.codex/worker.config.toml" mine

# settings_with <Python statements>: a complete settings.json in our format, then changed.
settings_with() {
    mkdir -p "$H/.claude"
    "$PYTHON" - "$H/.claude/settings.json" "$1" <<'PY'
import json, os, sys
entry = {"matcher": "Bash", "hooks": [{"type": "command", "command": 'python3 "$HOME/.claude/hooks/guard.py"'}]}
d = {"model": "opus", "hooks": {"PreToolUse": [entry], "SessionStart": [json.loads(os.environ["UPDATE"])]}, "permissions": {"deny": json.loads(os.environ["SECRETS"])},
     "env": {"CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1"}}
exec(sys.argv[2])
open(sys.argv[1], "w").write(json.dumps(d, indent=2) + "\n")
PY
    cp "$H/.claude/settings.json" "$H/old.json"
}
# one_missing <Python statements> <line of the summary>: answer Enter, then y.
one_missing() {
    begin "summary: only $2 is missing"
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
}
one_missing 'd["hooks"]["PreToolUse"] = []' 'the guard hook'
one_missing 'del d["hooks"]["SessionStart"]' 'the update check'
one_missing 'del d["env"]' 'the agent teams setting'

one_missing 'del d["permissions"]["deny"]' '"never read" rules for secrets'
one_missing 'd["permissions"]["deny"].remove("Read(~/.npmrc)")' '"never read" rule for ~/.npmrc'
one_missing 'd["permissions"]["deny"] = d["permissions"]["deny"][2:-1]' '"never read" rules for ~/.ssh, ~/.gnupg, .env.production'

# permissions_are <Python dict>: the permissions are equal, also the order in the lists.
permissions_are() {
    "$PYTHON" -c 'import json, os, sys
S = json.loads(os.environ["SECRETS"])
sys.exit(json.load(open(sys.argv[1]))["permissions"] != eval(sys.argv[2]))' "$H/.claude/settings.json" "$1"
}

begin 'secrets: a new settings.json gets all rules'
mkdir "$H/.claude"
run_notty
check 'exit 0' status_is 0
check 'rules' permissions_are '{"deny": S}'
run_notty
check 'second run: up to date' out_has "$UPTODATE"

begin 'secrets: rules of the user stay, also the same rule in allow and ask'
settings_with 'd["permissions"] = {"deny": ["Read(~/mine)", "Read(~/.aws/**)", "WebFetch"], "allow": ["Read(~/.ssh/**)"], "ask": ["Bash(sudo *)", "Bash(brew *)", "Read(~/.netrc)"]}'
run_tty y
check 'exit 0' status_is 0
check 'rules' permissions_are '{"deny": ["Read(~/mine)", "Read(~/.aws/**)", "WebFetch"] + [r for r in S if ".aws" not in r], "allow": ["Read(~/.ssh/**)"], "ask": ["Read(~/.netrc)"]}'
run_tty y
check 'second run: up to date' out_has "$UPTODATE"

# one_removal <ask list> <ask list after> <end of the summary line>
one_removal() {
    begin "old ask rules: $1"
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
}
one_removal '["Bash(sudo *)", "Bash(brew *)"]' '[]' 'rules for sudo and brew: the guard hook now asks, but only if a command really runs them, not for text'
one_removal '["Bash(brew *)"]' '[]' 'rule for brew: the guard hook now asks, but only if a command really runs it, not for text'
one_removal '["Bash(brew install *)", "Bash(sudo *)", "Bash(sudo:*)", "Bash(rm *)", "Bash(sudo)"]' '["Bash(brew install *)", "Bash(sudo:*)", "Bash(rm *)", "Bash(sudo)"]' \
    'rule for sudo: the guard hook now asks, but only if a command really runs it, not for text'

begin 'old ask rules: additions and a removal'
settings_with 'd["permissions"]["ask"] = ["Bash(sudo *)", "Bash(brew *)"]; d["permissions"]["allow"] = ["Bash(brew *)"]; d["hooks"] = {}; del d["env"]'
run_tty y
check 'exit 0' status_is 0
check 'summary' out_has '
~/.claude/settings.json needs a few changes:
  - add the guard hook
  - add the update check
  - add the agent teams setting
  - remove the "ask first" rules for sudo and brew: the guard hook now asks, but only if a command really runs them, not for text
All other settings stay. We make a backup first.
Should I make these changes [N/y] '
check 'hook' hook_ok "$H/.claude/settings.json"
check 'rules' permissions_are '{"deny": S, "ask": [], "allow": ["Bash(brew *)"]}'
run_tty y
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]

begin 'old ask rules: a different layout'
settings_with 'd["permissions"]["ask"] = ["Bash(sudo *)"]'
"$PYTHON" -c 'import json, sys; d = json.load(open(sys.argv[1])); open(sys.argv[1], "w").write(json.dumps(d))' "$H/.claude/settings.json"
run_tty ''
check 'layout line' out_has 'not for text
The file also gets two-space indents: only the layout changes, not the values.
All other settings stay.'

for bad in '' 'def broken('; do
    begin "old ask rules: they stay with an old guard.py (download: '$bad')"
    settings_with 'd["permissions"]["ask"] = ["Bash(sudo *)", "Bash(brew *)"]'
    mkdir -p "$H/.claude/hooks"
    printf '# old guard\n' >"$H/.claude/hooks/guard.py"
    cp -R "$SRC" "$H/bad"
    printf '%s' "$bad" >"$H/bad/hooks/guard.py"
    URL="file://$H/bad"
    run_tty 'y,y,y'
    check 'exit 1' status_is 1
    check 'old script' content_is "$H/.claude/hooks/guard.py" '# old guard'
    check 'same settings' cmp -s "$H/old.json" "$H/.claude/settings.json"
    check 'no question' out_lacks '[N/y]'
done

begin 'old ask rules: they stay without a terminal'
settings_with 'd["permissions"]["ask"] = ["Bash(sudo *)", "Bash(brew *)"]'
run_notty
check 'exit 0' status_is 0
check 'same settings' cmp -s "$H/old.json" "$H/.claude/settings.json"
check 'reported' out_has 'Skipped'

begin 'secrets: a rule that the user removes stays away after the answer no'
settings_with 'd["permissions"]["deny"].remove("Read(~/.npmrc)")'
run_tty n
check 'question' out_has 'Should I add it [N/y]'
check 'same file' cmp -s "$H/old.json" "$H/.claude/settings.json"

begin 'secrets: deny is not a list'
settings_with 'd["permissions"]["deny"] = "x"'
run_tty y
check 'exit 1' status_is 1
check 'not changed' cmp -s "$H/old.json" "$H/.claude/settings.json"
check 'reported' out_has 'cannot merge the settings safely'

# Claude Code uses the gitignore syntax. Git thus shows which files the rules match.
# The folder $H/root has the function of the file system root, with the home folder /me.
begin 'secrets: the files that the rules match'
mkdir -p "$H/.claude" "$H/root"
run_notty
git init -q "$H/root"
"$PYTHON" -c 'import json, sys
for rule in json.load(open(sys.argv[1]))["permissions"].get("deny", []):
    path = rule[len("Read("):-1]
    print("/me" + path[1:] if path.startswith("~/") else path[1:])' "$H/.claude/settings.json" >"$H/root/.git/info/exclude"
matched() { git -C "$H/root" check-ignore -q --no-index "$1"; }
not_matched() { ! matched "$1"; }
for p in me/.ssh/id me/.ssh/a/b me/.gnupg/k me/.aws/credentials me/.azure/t me/.config/gcloud/c me/.config/gh/hosts.yml \
    me/.kube/config me/Library/Keychains/k me/.netrc me/.npmrc me/.pypirc me/.git-credentials me/.docker/config.json \
    me/.env me/code/p/.env me/code/p/a/b/.env.local work/p/.env.production; do
    check "blocked: /$p" matched "$p"
done
for p in me/code/p/.env.example me/code/p/a/.env.example me/code/p/.env.test me/code/p/env me/code/p/.npmrc \
    me/.docker/other me/.config/other me/.sshx me/code/p/.envrc; do
    check "not blocked: /$p" not_matched "$p"
done

begin 'secrets: the list in the requirements is the same'
mkdir "$H/.claude"
run_notty
# shellcheck disable=SC2016 # the backquotes are part of the Markdown table
check 'same list' "$PYTHON" -c 'import json, re, sys
rules = json.load(open(sys.argv[1]))["permissions"]["deny"]
text = open(sys.argv[2], encoding="utf-8").read().split("\n## Secret files that agents cannot read\n")[1].split("\n## ")[0]
rows = re.findall(r"(?m)^\| (Home folder|Each folder, at each depth) \| `([^`]+)` \|", text)
paths = [p + "**" if p.endswith("/") else p for p in ((p if where == "Home folder" else "//**/" + p) for where, p in rows)]
sys.exit(sorted("Read(%s)" % p for p in paths) != sorted(rules))' "$H/.claude/settings.json" "$ROOT/docs/requirements.md"

# update_entries_are <Python list>: the SessionStart entries. U is our entry.
update_entries_are() {
    "$PYTHON" -c 'import json, os, sys
U = json.loads(os.environ["UPDATE"])
sys.exit(json.load(open(sys.argv[1]))["hooks"].get("SessionStart", []) != eval(sys.argv[2]))' "$H/.claude/settings.json" "$1"
}
VERSIONFILE=.claude/claude-code-setup/version

begin 'update check: fresh install'
mkdir "$H/.claude"
run_notty
check 'exit 0' status_is 0
check 'script' content_is "$H/.claude/hooks/update_check.py" '# new check'
check 'executable' [ -x "$H/.claude/hooks/update_check.py" ]
check 'entry' update_entries_are '[U]'
check 'version' content_is "$H/$VERSIONFILE" 1.1
run_notty
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]

CXVERSION=.codex/claude-code-setup/version
CXCACHE=.codex/claude-code-setup/update-check.json
TRUST='Select "Trust all and continue"'

begin 'update check: only Codex installed'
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

begin 'update check: a failure in the Claude Code part does not stop the version of Codex'
mkdir -p "$H/.claude/claude-code-setup" "$H/.codex/claude-code-setup"
printf '1.0\n' >"$H/$VERSIONFILE"
printf '1.0\n' >"$H/$CXVERSION"
printf '[]\n' >"$H/.claude/settings.json"
run_notty
check 'exit 1' status_is 1
check 'Claude Code: the old version stays' content_is "$H/$VERSIONFILE" 1.0
check 'Codex: new version' content_is "$H/$CXVERSION" 1.1

begin 'update check: a failure in the Codex part changes only the version of Codex'
mkdir -p "$H/.claude" "$H/.codex/claude-code-setup" "$H/.codex/rules/claude-code-setup.rules" "$H/.pi/agent"
printf '1.0\n' >"$H/$CXVERSION"
run_notty
check 'exit 1' status_is 1
check 'Claude Code: new version' content_is "$H/$VERSIONFILE" 1.1
check 'Codex: the old version stays' content_is "$H/$CXVERSION" 1.0
check 'Pi: new version' content_is "$H/.pi/agent/claude-code-setup/version" 1.1

for part in AGENTS.md hooks/guard.py hooks/update_check.py codex/worker.config.toml VERSION; do
    begin "update check: $part is not downloaded, so the version of Codex does not change"
    mkdir -p "$H/.codex/claude-code-setup"
    printf '1.0\n' >"$H/$CXVERSION"
    cp -R "$SRC" "$H/bad"
    rm "$H/bad/$part"
    URL="file://$H/bad"
    run_notty
    check 'exit 1' status_is 1
    check 'the old version stays' content_is "$H/$CXVERSION" 1.0
done

begin 'update check: a SessionStart hook of the user stays'
MINE='{"matcher": "startup", "hooks": [{"type": "command", "command": "mine"}]}'
settings_with "d['hooks']['SessionStart'] = [$MINE]"
run_tty y
check 'exit 0' status_is 0
check 'both entries' update_entries_are "[$MINE, U]"

begin 'update check: an update replaces the script and the version with no question'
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
check 'version: no backup' [ "$(ls -A "$H/.claude/claude-code-setup")" = version ]

begin 'update check: the old notice does not appear after the update'
cp -R "$SRC" "$H/real"
cp "$ROOT/hooks/update_check.py" "$H/real/hooks/"
URL="file://$H/real"
printf '1.0\n' >"$H/real/VERSION"
mkdir "$H/.claude"
run_notty
printf '1.1\n' >"$H/real/VERSION"
notice() { OUT=$(env -u AGENT_ROLE -u CLAUDE_CODE_SETUP_NO_UPDATE_CHECK HOME="$H" INSTALLER_REPO_RAW="$URL" "$PYTHON" "$H/.claude/hooks/update_check.py" 2>&1 </dev/null); }
notice
check 'before: the line' out_has "inadarei's Claude Code Setup 1.1 is available (you have 1.0)"
run_notty
check 'installed' status_is 0
notice
check 'after: no line' [ -z "$OUT" ]

# The first build had the number 3.0. The first official version is 1.0.
begin 'update check: 1.0 replaces the saved 3.0 of the first build'
cp -R "$SRC" "$H/real"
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

for bad in '' '<html>1.1</html>' '1' '1.1.1' '1.' '.1' '1.1
1.2'; do
    begin "update check: the downloaded VERSION is '$bad'"
    mkdir -p "$H/.claude/claude-code-setup"
    printf '1.0\n' >"$H/$VERSIONFILE"
    cp -R "$SRC" "$H/bad"
    printf '%s' "$bad" >"$H/bad/VERSION"
    URL="file://$H/bad"
    run_notty
    check 'exit 1' status_is 1
    check 'reported' out_has 'no version number downloaded'
    check 'the old version stays' content_is "$H/$VERSIONFILE" 1.0
    check 'the hook is installed' hook_ok "$H/.claude/settings.json"
done

begin 'update check: VERSION is not there, fresh install'
mkdir "$H/.claude"
cp -R "$SRC" "$H/bad"
rm "$H/bad/VERSION"
URL="file://$H/bad"
run_notty
check 'exit 1' status_is 1
check 'no version' missing "$H/$VERSIONFILE"

for part in hooks/guard.py hooks/update_check.py AGENTS.md; do
    begin "update check: $part is not downloaded, so the version does not change"
    mkdir -p "$H/.claude/claude-code-setup"
    printf '1.0\n' >"$H/$VERSIONFILE"
    cp -R "$SRC" "$H/bad"
    rm "$H/bad/$part"
    URL="file://$H/bad"
    run_notty
    check 'exit 1' status_is 1
    check 'the old version stays' content_is "$H/$VERSIONFILE" 1.0
done

begin 'update check: no entry without the script'
mkdir "$H/.claude"
cp -R "$SRC" "$H/bad"
printf 'def broken(\n' >"$H/bad/hooks/update_check.py"
URL="file://$H/bad"
run_notty
check 'exit 1' status_is 1
check 'says why' out_has 'hooks/update_check.py is not valid Python'
check 'no script' missing "$H/.claude/hooks/update_check.py"
check 'no entry' update_entries_are '[]'
check 'the guard hook is installed' hook_ok "$H/.claude/settings.json"

begin 'update check: the answer no, or a failed Codex part, does not stop the new version'
mkdir "$H/.claude" "$H/.codex"
printf 'mine\n' >"$H/.claude/CLAUDE.md"
printf 'default_permissions = "mine"\n' >"$H/.codex/config.toml"
run_tty 'n,n,n'
check 'exit 1 from Codex' status_is 1
check 'CLAUDE.md stays' content_is "$H/.claude/CLAUDE.md" mine
check 'version' content_is "$H/$VERSIONFILE" 1.1

begin 'summary: nothing is missing, but the format is different and there is no ask list'
settings_with 'd["permissions"] = {"allow": ["Bash(sudo *)"], "deny": ["Bash(brew *)"] + d["permissions"]["deny"]}'
"$PYTHON" -c 'import json, sys; d = json.load(open(sys.argv[1])); open(sys.argv[1], "w").write(json.dumps(d))' "$H/.claude/settings.json"
cp "$H/.claude/settings.json" "$H/old.json"
run_tty y
check 'no question' out_lacks '[N/y]'
check 'same file' cmp -s "$H/old.json" "$H/.claude/settings.json"

begin 'summary: a missing newline at the end is not a different format'
settings_with 'del d["env"]'
printf '%s' "$(cat "$H/old.json")" >"$H/.claude/settings.json"
run_tty ''
check 'question' out_has 'Should I add it [N/y]'
check 'no layout line' out_lacks 'layout'

begin 'up to date: all tools'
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
cp "$SRC/AGENTS.md" "$H/.grok/AGENTS.md"
URL="file://$WORK/does-not-exist"
run_notty
check 'failed: exit 1' status_is 1
check 'failed: no line' out_lacks "$UPTODATE"

for part in python3 codex; do
    begin "up to date: not without $part"
    mkdir "$H/.claude" "$H/.codex" "$H/bin"
    [ "$part" = codex ] || rmdir "$H/.codex"
    run_notty
    for tool in sh "$TEST_SH" cat chmod cp cmp curl date dirname mkdir mktemp rm python3; do
        [ "$tool" = "$part" ] || ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
    done
    RUN_PATH="$H/bin"
    run_notty
    check 'exit 0' status_is 0
    check 'nothing installed' out_lacks 'Installed:'
    check 'says why' out_has 'not installed'
    check 'no line' out_lacks "$UPTODATE"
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

begin 'Codex: fresh install'
mkdir "$H/.codex"
run_notty
check 'exit 0' status_is 0
check 'guard.py' content_is "$H/.codex/hooks/guard.py" "$NEWGUARD"
check 'rules' cmp -s "$ROOT/codex/claude-code-setup.rules" "$H/.codex/rules/claude-code-setup.rules"
check 'worker settings' cmp -s "$ROOT/codex/worker.config.toml" "$H/.codex/worker.config.toml"
check 'profile' has_line "$H/.codex/config.toml" 'default_permissions = "lead"'
check 'no deny entry in a profile (ADR-30)' no_deny "$H/.codex/config.toml" "$H/.codex/worker.config.toml"
check 'tmp folder' has_line "$H/.codex/config.toml" '"tmp" = "write"'
check 'hook' has_line "$H/.codex/config.toml" "command = \"python3 $H/.codex/hooks/guard.py codex\""
check 'update check' has_line "$H/.codex/config.toml" "command = \"python3 $H/.codex/hooks/update_check.py $H/.codex/claude-code-setup\""
check 'manual step' out_has "$TRUST"

begin 'Codex: a folder with a space'
CODEX="$H/my codex"
mkdir "$CODEX"
run_notty
check 'hook' has_line "$CODEX/config.toml" "command = \"python3 '$CODEX/hooks/guard.py' codex\""
check 'update check' has_line "$CODEX/config.toml" "command = \"python3 '$CODEX/hooks/update_check.py' '$CODEX/claude-code-setup'\""

begin 'Codex: an installation from before the update check'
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
sys.exit(not (new.startswith(old) and new.count("guard.py") == 1 and new.count("[[hooks.PreToolUse]]") == 1))' "$H/old.toml" "$H/.codex/config.toml"
check 'manual step' out_has "$TRUST"
printf '# old guard\n' >"$H/.codex/hooks/guard.py"
run_tty y
check 'only a new guard.py: replaced' content_is "$H/.codex/hooks/guard.py" "$NEWGUARD"
check 'only a new guard.py: no question' out_lacks '[N/y]'
check 'only a new guard.py: no manual step' out_lacks 'Manual step'

begin 'Codex: no trust step if only a setting changes'
mkdir "$H/.codex"
run_notty
sed 's/^approval_policy.*/approval_policy = "never"/' "$H/.codex/config.toml" >"$H/old.toml"
cp "$H/old.toml" "$H/.codex/config.toml"
run_tty y
check 'changed' has_line "$H/.codex/config.toml" 'approval_policy = "on-request"'
check 'no manual step' out_lacks 'Manual step'
check 'start again' out_has 'Start Codex again'

begin 'Codex: a SessionStart hook of the user stays'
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
sys.exit(not (text.count("[[hooks.SessionStart]]") == 2 and text.index("\"mine\"") < text.index("hooks/update_check.py")))' "$H/.codex/config.toml"
check 'summary' out_has '  - the update check (a new hook)
'

begin 'Codex: merge keeps the other settings'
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

begin 'Codex summary: one changed value'
codex_changed 's/^approval_policy.*/approval_policy = "never"/'
one_change 'approval_policy: "never" -> "on-request"'

begin 'Codex summary: a long old value is not shown'
codex_changed 's/^approval_policy.*/approval_policy = { granular = { sandbox_approval = true, rules = true, mcp_elicitations = true } }/'
one_change 'approval_policy: (a long value) -> "on-request"'

begin 'Codex summary: one removed value'
codex_changed '1s/^/sandbox_mode = "read-only"\
/'
one_change 'sandbox_mode: removed (was "read-only"), replaced by the profile lead'

begin 'Codex summary: an empty old table'
# shellcheck disable=SC2016 # the text is a sed program
codex_changed '$s/$/\
[sandbox_workspace_write]/'
one_change 'sandbox_workspace_write: removed, replaced by the profile lead'

begin 'Codex summary: a false network_proxy'
codex_changed 's/^network_proxy.*/network_proxy = false/'
one_change 'features.network_proxy: false -> true'

begin 'Codex summary: a hook of the user is not a changed value'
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

begin 'Codex: answer no'
codex_old
run_tty n
check 'exit 0' status_is 0
check 'not changed' cmp -s "$H/old.toml" "$H/.codex/config.toml"
check 'no backup' backup_count "$H/.codex/config.toml" 0
codex_part_missing
run_notty
check 'no terminal: not changed' cmp -s "$H/old.toml" "$H/.codex/config.toml"
codex_part_missing

begin 'Codex: failed download of one file'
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

begin 'Codex: no python3'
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

for bad in 'default_permissions = "mine"' 'sandbox_workspace_write = { writable_roots = ["/a"] }' '[permissions.lead.filesystem]' 'a = ['; do
    begin "Codex: '$bad' is not changed"
    mkdir "$H/.codex"
    printf '%s\n' "$bad" >"$H/.codex/config.toml"
    run_tty y
    check 'exit 1' status_is 1
    check 'not changed' content_is "$H/.codex/config.toml" "$bad"
    check 'says why' out_has 'Error: '
    check 'reported' out_has 'cannot merge the settings safely'
    codex_part_missing
done

begin 'Codex does not accept the result'
codex_old
mkdir "$H/bin"
printf '#!/bin/sh\necho bad file\nexit 1\n' >"$H/bin/codex"
chmod +x "$H/bin/codex"
RUN_PATH="$H/bin:$PATH"
run_tty y
check 'exit 1' status_is 1
check 'not changed' cmp -s "$H/old.toml" "$H/.codex/config.toml"
check 'says why' out_has 'bad file'

begin 'the real codex command'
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
        R=$(mktemp -d "$ROOT/tests/.sandbox-test.XXXXXX")
        trap 'chmod -R u+rwx "$WORK"; rm -rf "$WORK" "$R"' EXIT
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

begin 'Codex: no codex command'
mkdir "$H/.codex" "$H/bin"
for tool in sh "$TEST_SH" cat chmod cp cmp curl date dirname mkdir mktemp rm python3; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
RUN_PATH="$H/bin"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$H/.codex/AGENTS.md" "$NEW"
check 'no config.toml' missing "$H/.codex/config.toml"
check 'says why' out_has 'need python3 and the codex command'

PIEXT=extensions/inadarei-claude-code-setup.ts
PIGUARD=claude-code-setup/guard.py

begin 'Pi: fresh install'
mkdir -p "$H/.pi/agent"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$H/.pi/agent/AGENTS.md" "$NEW"
check 'guard.py' content_is "$H/.pi/agent/$PIGUARD" "$NEWGUARD"
check 'extension' cmp -s "$ROOT/pi/inadarei-claude-code-setup.ts" "$H/.pi/agent/$PIEXT"
check 'no hooks folder: Pi warns about it' missing "$H/.pi/agent/hooks"
check 'no .claude' missing "$H/.claude"
check 'manual step' out_has 'enter /reload'
run_notty
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]

PIVERSION=.pi/agent/claude-code-setup/version
PICACHE=.pi/agent/claude-code-setup/update-check.json

begin 'Pi: update check, only Pi installed'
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

begin 'Pi: a failure in the Claude Code part does not stop the version of Pi'
mkdir -p "$H/.claude/claude-code-setup" "$H/.pi/agent/claude-code-setup"
printf '1.0\n' >"$H/$VERSIONFILE"
printf '1.0\n' >"$H/$PIVERSION"
printf '[]\n' >"$H/.claude/settings.json"
run_notty
check 'exit 1' status_is 1
check 'Claude Code: the old version stays' content_is "$H/$VERSIONFILE" 1.0
check 'Pi: new version' content_is "$H/$PIVERSION" 1.1

begin 'Pi: a failure in the Pi part does not stop the version of Claude Code'
mkdir -p "$H/.claude" "$H/.pi/agent/claude-code-setup" "$H/.pi/agent/$PIEXT"
printf '1.0\n' >"$H/$PIVERSION"
printf 'saved\n' >"$H/$PICACHE"
run_notty
check 'exit 1' status_is 1
check 'Claude Code: new version' content_is "$H/$VERSIONFILE" 1.1
check 'Pi: the old version stays' content_is "$H/$PIVERSION" 1.0
check 'Pi: the saved result stays' content_is "$H/$PICACHE" saved

for part in AGENTS.md hooks/guard.py hooks/update_check.py pi/inadarei-claude-code-setup.ts VERSION; do
    begin "Pi: $part is not downloaded, so the version does not change"
    mkdir -p "$H/.pi/agent/claude-code-setup"
    printf '1.0\n' >"$H/$PIVERSION"
    cp -R "$SRC" "$H/bad"
    rm "$H/bad/$part"
    URL="file://$H/bad"
    run_notty
    check 'exit 1' status_is 1
    check 'the old version stays' content_is "$H/$PIVERSION" 1.0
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

begin 'Pi: the new name replaces the old one'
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

begin 'Pi: the new file is already there, and the old one too'
mkdir -p "$H/.pi/agent"
run_notty
pi_old
cp "$SRC/hooks/guard.py" "$H/.pi/agent/$PIGUARD"
run_notty
check 'old file removed' missing "$H/.pi/agent/$PIOLD"
check 'new file stays' [ -f "$H/.pi/agent/$PIEXT" ]
check 'manual step' out_has 'start pi again, or enter /reload'
check 'not up to date' out_lacks "$UPTODATE"

for mine in 'mine' '// my copy. // Part of claude-code-setup.' ''; do
    begin "Pi: a file of the user with the old name stays: '$mine'"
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
done

begin 'Pi: the old name is a link to our file: only the link is removed'
pi_old
mkdir "$H/dotfiles"
mv "$H/.pi/agent/$PIOLD" "$H/dotfiles/ext.ts"
ln -s "$H/dotfiles/ext.ts" "$H/.pi/agent/$PIOLD"
run_notty
check 'exit 0' status_is 0
check 'link removed' missing "$H/.pi/agent/$PIOLD"
check 'target stays' cmp -s "$H/old.ts" "$H/dotfiles/ext.ts"
check 'says so' out_has 'only the link is removed, its target stays'

begin 'Pi: the new name is a link to the old file: nothing is removed'
pi_old
ln -s claude-code-setup.ts "$H/.pi/agent/$PIEXT"
run_notty
check 'exit 0' status_is 0
check 'the extension is there' cmp -s "$ROOT/pi/inadarei-claude-code-setup.ts" "$H/.pi/agent/$PIEXT"
check 'nothing removed' out_lacks 'Removed'
run_notty
check 'second run: up to date' [ "$OUT" = "$UPTODATE" ]

for bad in hooks/guard.py pi/inadarei-claude-code-setup.ts; do
    for text in '' '<html>error</html>'; do
        begin "Pi: failed upgrade, downloaded $bad is '$text': the old extension stays"
        pi_old
        [ "$bad" != hooks/guard.py ] || rm "$H/.pi/agent/$PIGUARD"
        cp -R "$SRC" "$H/bad"
        printf '%s' "$text" >"$H/bad/$bad"
        URL="file://$H/bad"
        run_notty
        check 'exit 1' status_is 1
        check 'old file stays' old_stays
        check 'no new file' missing "$H/.pi/agent/$PIEXT"
        check 'nothing removed' out_lacks 'Removed'
    done
done

begin 'Pi: the new file cannot be written: the old extension stays'
pi_old
mkdir "$H/.pi/agent/$PIEXT"
run_notty
check 'exit 1' status_is 1
check 'old file stays' old_stays

begin 'Pi: the old file cannot be removed'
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

begin 'Pi: no agent folder'
mkdir "$H/.pi"
run_notty
check 'tells the user' out_has 'No tool folder found'
check 'names the folder' out_has "$H/.pi/agent"
check 'writes nothing' [ -z "$(ls -A "$H/.pi")" ]

# shellcheck disable=SC2088 # Pi also accepts a literal ~
for where in "custom pi" "~/custom pi"; do
    begin "Pi: PI_CODING_AGENT_DIR is '$where'"
    mkdir -p "$H/custom pi" "$H/.pi/agent"
    case "$where" in "~"*) PIDIR="$where" ;; *) PIDIR="$H/$where" ;; esac
    run_notty
    check 'exit 0' status_is 0
    check 'extension' [ -f "$H/custom pi/$PIEXT" ]
    check 'guard.py' [ -f "$H/custom pi/$PIGUARD" ]
    check 'not in the default folder' [ -z "$(ls -A "$H/.pi/agent")" ]
done

begin 'Pi: the file of the user gets a question, our files do not'
mkdir -p "$H/.pi/agent/extensions" "$H/.pi/agent/claude-code-setup"
printf 'mine\n' >"$H/.pi/agent/AGENTS.md"
printf 'mine\n' >"$H/.pi/agent/extensions/mine.ts"
printf '{"theme": "mine"}\n' >"$H/.pi/agent/settings.json"
printf '# old\n' >"$H/.pi/agent/$PIGUARD"
printf '// old\n' >"$H/.pi/agent/$PIEXT"
run_tty n
check 'question' out_has "$H/.pi/agent/AGENTS.md exists. Should I overwrite [N/y]"
check 'no: AGENTS.md stays' content_is "$H/.pi/agent/AGENTS.md" mine
check 'guard.py replaced' content_is "$H/.pi/agent/$PIGUARD" "$NEWGUARD"
check 'extension replaced' cmp -s "$ROOT/pi/inadarei-claude-code-setup.ts" "$H/.pi/agent/$PIEXT"
check 'no backup of guard.py' backup_count "$H/.pi/agent/$PIGUARD" 0
check 'no backup of the extension' backup_count "$H/.pi/agent/$PIEXT" 0
run_tty y
check 'yes: AGENTS.md' content_is "$H/.pi/agent/AGENTS.md" "$NEW"
check 'yes: backup' some_backup_is "$H/.pi/agent/AGENTS.md" mine
check 'other extension stays' content_is "$H/.pi/agent/extensions/mine.ts" mine
check 'settings stay' content_is "$H/.pi/agent/settings.json" '{"theme": "mine"}'

for bad in hooks/guard.py pi/inadarei-claude-code-setup.ts; do
    for text in '' '<html>error</html>'; do
        begin "Pi: downloaded $bad is '$text'"
        mkdir -p "$H/.pi/agent"
        cp -R "$SRC" "$H/bad"
        printf '%s' "$text" >"$H/bad/$bad"
        URL="file://$H/bad"
        run_notty
        check 'exit 1' status_is 1
        check 'no extension' missing "$H/.pi/agent/$PIEXT"
        check 'reported' out_has "$H/.pi/agent/$PIEXT ("
        printf '# old\n' >"$WORK/old"
        mkdir -p "$H/.pi/agent/extensions" "$H/.pi/agent/claude-code-setup"
        cp "$WORK/old" "$H/.pi/agent/$PIGUARD"
        cp "$WORK/old" "$H/.pi/agent/$PIEXT"
        run_notty
        check 'update: exit 1' status_is 1
        case "$bad" in *guard.py) f="$PIGUARD" ;; *) f="$PIEXT" ;; esac
        check 'update: the installed file stays' content_is "$H/.pi/agent/$f" '# old'
    done
done

begin 'Pi: no python3'
mkdir -p "$H/.pi/agent" "$H/bin"
for tool in sh "$TEST_SH" cat chmod cp cmp curl date mkdir mktemp rm; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
RUN_PATH="$H/bin"
run_notty
check 'exit 0' status_is 0
check 'AGENTS.md' content_is "$H/.pi/agent/AGENTS.md" "$NEW"
check 'no extension' missing "$H/.pi/agent/extensions"
check 'says why' out_has 'The Pi extension is not installed'
check 'not up to date' out_lacks "$UPTODATE"

begin 'Pi: AGENTS.override.md hides our file'
mkdir -p "$H/.pi/agent"
printf 'mine\n' >"$H/.pi/agent/AGENTS.override.md"
run_notty
check 'warning' out_has 'ignores our AGENTS.md'
check 'not changed' content_is "$H/.pi/agent/AGENTS.override.md" mine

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
BLOCKSTART='<!-- inadarei-claude-code-setup: start -->'
BLOCKEND='<!-- inadarei-claude-code-setup: end -->'
BLOCK="$BLOCKSTART
new agents
$BLOCKEND"
PFILES='.claude/hooks/guard.py .claude/settings.json .codex/hooks.json .codex/hooks/guard.py .codex/rules/claude-code-setup.rules .pi/claude-code-setup/guard.py .pi/extensions/inadarei-claude-code-setup.ts'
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
entry = {"matcher": "Bash|Edit|Write|MultiEdit|NotebookEdit|Agent|Task|Workflow",
         "hooks": [{"type": "command", "command": 'python3 "${CLAUDE_PROJECT_DIR}/.claude/hooks/guard.py"', "timeout": 10, "onFailure": "block"}]}
assert claude == {"hooks": {"PreToolUse": [entry]}, "permissions": {"deny": json.loads(os.environ["SECRETS"])}}, claude
assert codex == {"hooks": {"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": 'python3 "$(git rev-parse --show-toplevel)/.codex/hooks/guard.py" codex', "timeout": 10}]}]}}, codex
PY
}

project 'new, from a subfolder'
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
check 'guard.py' content_is "$P/.claude/hooks/guard.py" "$NEWGUARD"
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

project 'a linked worktree'
git -C "$P" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m x
git -C "$P" worktree add -q -b w "$P/.claude/worktrees/w"
in_project notty "$P/.claude/worktrees/w"
check 'exit 0' status_is 0
check 'files in the worktree' [ -s "$P/.claude/worktrees/w/.claude/settings.json" ]
check 'not in the main checkout' missing "$P/AGENTS.md"

begin 'project: not in a Git repository'
P="$WORK/no-git"
mkdir "$P"
in_project y
check 'exit 1' status_is 1
check 'says why' out_has 'not in a Git repository'
check 'nothing changed' [ -z "$(ls -A "$P")" ]

begin 'project: the home folder is the repository'
git init -q "$H"
mkdir "$H/sub"
in_project y "$H/sub"
check 'exit 1' status_is 1
check 'says why' out_has 'is your home folder'
check 'nothing changed' [ -z "$(git -C "$H" status --porcelain)" ]

for options in --projects project '--project x' '-h'; do
    begin "option '$options'"
    mkdir "$H/.claude"
    # shellcheck disable=SC2086 # the words are separate arguments
    run notty "$TEST_SH" "$ROOT/installer.sh" $options
    check 'exit 2' status_is 2
    check 'usage' out_has 'Usage: installer.sh'
    check 'nothing changed' [ -z "$(ls -A "$H/.claude")" ]
done

project 'script from a pipe'
cd "$P" || exit 1
# shellcheck disable=SC2016 # the inner shell expands the variables
run notty sh -c 'cat "$1" | "$2" -s -- --project' - "$ROOT/installer.sh" "$TEST_SH"
cd "$ROOT" || exit 1
check 'exit 0' status_is 0
check 'settings' project_settings_ok

project 'no python3'
mkdir "$H/bin"
for tool in sh "$TEST_SH" git cat chmod cp cmp curl date dirname grep mkdir mktemp rm sed tr; do
    ln -sf "$(command -v "$tool")" "$H/bin/${tool##*/}"
done
RUN_PATH="$H/bin"
in_project y
check 'exit 1' status_is 1
check 'says why' out_has 'needs python3'
check 'nothing changed' project_is_empty

for bad in AGENTS.md hooks/guard.py codex/claude-code-setup.rules pi/inadarei-claude-code-setup.ts; do
    for text in '' '<html>error</html>'; do
        [ "$bad$text" != 'AGENTS.md<html>error</html>' ] || continue
        project "downloaded $bad is '$text': nothing is changed"
        cp -R "$SRC" "$H/bad"
        printf '%s' "$text" >"$H/bad/$bad"
        URL="file://$H/bad"
        in_project 'y,y'
        check 'exit 1' status_is 1
        check 'reported' out_has 'a download failed. Nothing is changed'
        check 'nothing changed' project_is_empty
    done
done

project 'test command from the Makefile'
printf 'x: y\ntest: x\n\ttrue\n' >"$P/Makefile"
printf '{"scripts": {"test": "jest"}}\n' >"$P/package.json"
in_project notty
# shellcheck disable=SC2016 # the backquotes are part of the Markdown
check 'make test' grep -Fqx -- '- Run the tests: `make test`' "$P/AGENTS.md"
for script in jest 'echo \"Error: no test specified\" \&\& exit 1'; do
    project "test command from package.json: $script"
    printf 'tests: x\ntest := a\n' >"$P/Makefile"
    printf '{"scripts": {"test": "%s"}}\n' "$(printf '%s' "$script" | sed 's/\\&/\&/g')" >"$P/package.json"
    in_project notty
    # shellcheck disable=SC2016
    case "$script" in
        jest) check 'npm test' grep -Fqx -- '- Run the tests: `npm test`' "$P/AGENTS.md" ;;
        *) check 'no false command' [ "$(grep -c 'Run the tests: ' "$P/AGENTS.md")" -eq 0 ] ;;
    esac
done

project 'AGENTS.md of the team: the block is added at the end'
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

project 'update: only the block changes'
printf 'before\n%s\nold text\n%s\nafter\n' "$BLOCKSTART" "$BLOCKEND" >"$P/AGENTS.md"
in_project y
check 'question' out_has '  - the new version of our instructions, only between the two marker comments
All other text stays.'
check 'only the block' content_is "$P/AGENTS.md" "before
$BLOCK
after"
up_to_date

project 'Windows line ends stay'
printf 'a\r\nb\r\n' >"$P/AGENTS.md"
in_project y
check 'all lines have CRLF' [ "$(grep -c '' "$P/AGENTS.md")" -eq "$(grep -c "$(printf '\r')" "$P/AGENTS.md")" ]
up_to_date

for damage in "$BLOCKSTART" "$BLOCKEND" "$BLOCK
$BLOCK" "$BLOCKEND
$BLOCKSTART" "x $BLOCKSTART
$BLOCKEND"; do
    project 'damaged markers'
    printf 'text\n%s\n' "$damage" >"$P/AGENTS.md"
    in_project 'y,y'
    check 'exit 1' status_is 1
    check 'not changed' content_is "$P/AGENTS.md" "text
$damage"
    check 'says why' out_has 'marker comments of inadarei-claude-code-setup are damaged'
    check 'the other files are there' project_settings_ok
done

project 'CLAUDE.md without an import'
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

project '.claude/CLAUDE.md gets the correct path'
mkdir "$P/.claude"
printf 'x\n' >"$P/.claude/CLAUDE.md"
in_project y
check 'added' content_is "$P/.claude/CLAUDE.md" 'x

@../AGENTS.md'
up_to_date

for import in '@AGENTS.md' 'Read @./AGENTS.md now'; do
    project "CLAUDE.md has the import '$import'"
    printf '%s\n' "$import" >"$P/CLAUDE.md"
    in_project y
    check 'not changed' content_is "$P/CLAUDE.md" "$import"
    check 'no question' out_lacks '[N/y]'
done

project 'CLAUDE.md is a link to AGENTS.md, and the other way'
ln -s AGENTS.md "$P/CLAUDE.md"
in_project y
check 'link stays' [ -L "$P/CLAUDE.md" ]
check 'no question' out_lacks '[N/y]'
project 'AGENTS.md is a link to CLAUDE.md'
printf 'x\n' >"$P/CLAUDE.md"
ln -s CLAUDE.md "$P/AGENTS.md"
in_project y
check 'link stays' [ -L "$P/AGENTS.md" ]
check 'block in the target' content_is "$P/CLAUDE.md" "x

$BLOCK"
up_to_date

project 'CLAUDE.local.md and a CLAUDE.md above: only a warning'
printf 'x\n' >"$P/CLAUDE.local.md"
printf 'x\n' >"$P/../CLAUDE.md"
in_project y
check 'exit 0' status_is 0
check 'warning: local' out_has 'my project/CLAUDE.local.md and thus does not read AGENTS.md'
check 'warning: above' out_has "project$case_no/CLAUDE.md and thus does not read AGENTS.md"
check 'local file stays' content_is "$P/CLAUDE.local.md" x
check 'no CLAUDE.md' missing "$P/CLAUDE.md"

project 'AGENTS.override.md: a warning'
printf 'x\n' >"$P/AGENTS.override.md"
in_project notty
check 'warning' out_has 'Codex and Pi read AGENTS.override.md'

project 'existing settings stay'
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

project 'settings that are not valid'
mkdir "$P/.claude"
printf '{"a": ' >"$P/.claude/settings.json"
in_project y
check 'exit 1' status_is 1
check 'not changed' content_is "$P/.claude/settings.json" '{"a": '
check 'reported' out_has '.claude/settings.json (cannot merge the settings safely'

project 'our files are replaced with no question'
in_project notty
for f in .claude/hooks/guard.py .codex/rules/claude-code-setup.rules .pi/extensions/inadarei-claude-code-setup.ts; do
    printf '# old\n' >"$P/$f"
done
in_project notty
check 'guard.py' content_is "$P/.claude/hooks/guard.py" "$NEWGUARD"
check 'extension' grep -q '^const PROJECT = true;' "$P/.pi/extensions/inadarei-claude-code-setup.ts"
check 'no backup' backups 0
up_to_date

project '.gitignore of the team'
printf 'node_modules' >"$P/.gitignore"
in_project n
check 'question' out_has '  - the line .claude/worktrees/: workers make their worktrees there'
check 'no: not changed' content_is "$P/.gitignore" node_modules
in_project y
check 'yes' content_is "$P/.gitignore" 'node_modules
.claude/worktrees/'
up_to_date

project 'the global ignore file of one user does not count'
mkdir -p "$H/.config/git"
printf '.claude/worktrees/\n' >"$H/.config/git/ignore"
in_project notty
check '.gitignore' content_is "$P/.gitignore" '.claude/worktrees/'

project 'Git ignores our files'
printf '.claude/\n' >"$P/.gitignore"
in_project y
check 'not changed' content_is "$P/.gitignore" '.claude/'
check 'warning' out_has 'Git ignores these files, so your team does not get them. Examine .gitignore:
  .claude/hooks/guard.py
  .claude/settings.json'

for link in .claude AGENTS.md; do
    project "$link leads out of the project"
    mkdir "$H/.claude"
    printf 'mine\n' >"$H/.claude/CLAUDE.md"
    case "$link" in .claude) ln -s "$H/.claude" "$P/.claude" ;; *) ln -s "$H/.claude/CLAUDE.md" "$P/AGENTS.md" ;; esac
    in_project 'y,y,y'
    check 'exit 1' status_is 1
    check 'says why' out_has 'lead out of the project. Nothing is changed'
    check 'home folder not changed' [ "$(cd "$H" && find . | sort | tr '\n' ' ')" = '. ./.claude ./.claude/CLAUDE.md ' ]
    check 'target not changed' content_is "$H/.claude/CLAUDE.md" mine
    check 'project not changed' [ "$(git -C "$P" status --porcelain)" = "?? $link" ]
done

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
